implement HN;

#
# wm/hn — Native Limbo Hacker News Browser, Reader & Search for Inferno
#   - Browse Top, New, Ask HN, and Show HN feeds via Algolia HN API
#   - Live full-text Search across Hacker News (click search bar or press '/')
#   - Split-pane UI: Story list on left, Comments / Article Reader on right
#   - Nested comment tree with colored depth bars & HTML entity decoding
#   - Built-in Article Reader mode + one-click "Open in Charon"
#   - Non-blocking background HTTPS fetches via /dis/os.dis (curl) + /dis/lib/json.dis
#   - -t CLI self-test verifying HTML decoding, URL encoding, live feed & search parsing
#

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Font, Image, Point, Rect, Pointer: import draw;
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "json.m";
	json: JSON;
	JValue: import json;
include "sh.m";
include "tk.m";
include "wmclient.m";
	wmclient: Wmclient;
	Window: import wmclient;
include "keyboard.m";
include "httpget.m";
	httpget: Httpget;

HN: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

# Feeds
FEED_TOP, FEED_NEW, FEED_ASK, FEED_SHOW, FEED_SEARCH: con iota;

# Right-pane tabs
TAB_COMMENTS, TAB_ARTICLE: con iota;

# Layout constants
BAR_H:  con 44;
STAT_H: con 28;
HDR_H:  con 82;

# Palette (classic HN warm cream + orange + clean Swiss typography)
C_HNORG:    con int 16rff6600ff;
C_BARBG:    con int 16rf4f4f5ff;
C_BORDER:   con int 16rd4d4d8ff;
C_SUBBDR:   con int 16re4e4e7ff;
C_CREAM:    con int 16rf6f6efff;
C_WHITE:    con int 16rffffffff;
C_SELBG:    con int 16rffedd5ff;	# soft warm orange-100 selection
C_INK:      con int 16r09090bff;
C_BODY:     con int 16r27272aff;
C_MUTED:    con int 16r71717aff;
C_LINK:     con int 16r2563ebff;
C_ACCENTBG: con int 16rdbeafeff;
C_ACCENTFG: con int 16r1d4ed8ff;
C_SRCHBG:   con int 16rffffffff;
C_SRCHACT:  con int 16rff6600ff;

DEPTH_COLORS := array[] of {
	int 16rff6600ff,
	int 16r2563ebff,
	int 16r16a34aff,
	int 16r9333eaff,
	int 16rd97706ff,
	int 16r0891b2ff,
};

# Data models
Story: adt {
	id: string;
	title: string;
	url: string;
	domain: string;
	author: string;
	points: int;
	comments: int;
	created: string;
	text: string;
};

Comment: adt {
	author: string;
	created: string;
	text: string;
	depth: int;
};

# Pre-wrapped display line for the right-pane reader/comments view
DocLine: adt {
	text: string;
	kind: int;	# 0=body, 1=meta/author, 2=subheading, 3=spacer, 4=h1/h2, 5=code, 6=quote, 7=rule, 8=bullet
	depth: int;
};

# Async fetch message back to UI loop
FetchMsg: adt {
	seq: int;
	kind: int;	# 0=feed, 1=comments, 2=article
	stories: array of ref Story;
	comments: array of ref Comment;
	story_text: string;
	article: string;
	err: string;
};

# Globals
ctxt_g: ref Draw->Context;
display: ref Display;
f_ui, f_uibd, f_sm, f_title, f_h1, f_it, f_mono: ref Font;

c_hnorg, c_barbg, c_border, c_subbdr, c_cream, c_white, c_selbg, c_codebg: ref Image;
c_ink, c_body, c_muted, c_link, c_accentbg, c_accentfg, c_srchbg, c_srchact: ref Image;
c_depths: array of ref Image;

bufimg: ref Image;
bufw := 0;
bufh := 0;

# App state
cur_feed := FEED_TOP;
cur_tab := TAB_COMMENTS;
stories: array of ref Story;
sel_idx := -1;
comments: array of ref Comment;
cur_story_text := "";
cur_article := "";
doc_lines: array of ref DocLine;
doc_wrap_w := 0;

list_scroll := 0;
doc_scroll := 0;
list_row_h := 58;

search_text := "";
search_focus := 0;
loading_feed := 0;
loading_detail := 0;
status_msg := "Loading Hacker News...";

fetch_seq := 0;
detail_seq := 0;
tmp_counter := 0;
fetchc: chan of ref FetchMsg;

# Hit rects
r_top, r_new, r_ask, r_show, r_search, r_refresh: Rect;
r_tab_cmt, r_tab_art, r_open_ns: Rect;
split_x := 360;

init(ctxt: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
	json = load JSON JSON->PATH;
	if(bufio == nil || json == nil){
		sys->fprint(sys->fildes(2), "hn: cannot load bufio/json\n");
		raise "fail:load";
	}
	json->init(bufio);

	if(argv != nil && tl argv != nil && hd tl argv == "-t"){
		run_selftest();
		return;
	}

	draw = load Draw Draw->PATH;
	wmclient = load Wmclient Wmclient->PATH;
	if(draw == nil || wmclient == nil){
		sys->fprint(sys->fildes(2), "hn: cannot load draw/wmclient\n");
		raise "fail:load";
	}
	sys->pctl(Sys->NEWPGRP, nil);
	wmclient->init();
	if(ctxt == nil)
		ctxt = wmclient->makedrawcontext();
	if(ctxt == nil){
		sys->fprint(sys->fildes(2), "hn: no draw context\n");
		raise "fail:nodraw";
	}
	ctxt_g = ctxt;
	display = ctxt.display;
	init_resources();

	win := wmclient->window(ctxt, "Hacker News", Wmclient->Appl);
	sz := win.displayr.size();
	ww := sz.x * 84 / 100;
	wh := sz.y * 82 / 100;
	if(ww < 820) ww = 820;
	if(wh < 580) wh = 580;
	if(ww > sz.x - 40) ww = sz.x - 40;
	if(wh > sz.y - 60) wh = sz.y - 60;
	win.reshape(((0, 0), (ww, wh)));
	win.onscreen("place");
	win.startinput("kbd" :: "ptr" :: nil);

	fetchc = chan of ref FetchMsg;
	stories = array[0] of ref Story;
	comments = array[0] of ref Comment;
	doc_lines = array[0] of ref DocLine;

	start_feed_fetch(FEED_TOP, "");
	redraw(win);

	prev_b := 0;
	for(;;) alt {
	ctl := <-win.ctl or
	ctl = <-win.ctxt.ctl =>
		if(ctl == "exit"){
			win.wmctl("exit");
			exit;
		}
		oldimg := win.image;
		win.wmctl(ctl);
		if(win.image != nil && (win.image != oldimg || win.image.r.dx() != bufw || win.image.r.dy() != bufh)){
			doc_wrap_w = 0;	# force re-wrap for new width
			redraw(win);
		}

	msg := <-fetchc =>
		handle_fetch_msg(win, msg);

	p := <-win.ctxt.ptr =>
		if(win.pointer(*p))
			break;
		if(win.image == nil)
			break;
		if((p.buttons & 8) != 0){
			handle_wheel(win, p.xy, -1);
		} else if((p.buttons & 16) != 0){
			handle_wheel(win, p.xy, 1);
		} else if((p.buttons & 1) != 0 && (prev_b & 1) == 0){
			handle_click(win, p.xy);
		}
		prev_b = p.buttons;

	k := <-win.ctxt.kbd =>
		handle_key(win, k);
	}
}

init_resources()
{
	f_ui = Font.open(display, "/fonts/vera/vera/vera.14.font");
	if(f_ui == nil) f_ui = Font.open(display, "/fonts/pelm/unicode.8.font");
	f_uibd = Font.open(display, "/fonts/vera/verabd/verabd.14.font");
	if(f_uibd == nil) f_uibd = f_ui;
	f_sm = Font.open(display, "/fonts/vera/vera/vera.12.font");
	if(f_sm == nil) f_sm = f_ui;
	f_title = Font.open(display, "/fonts/vera/verabd/verabd.16.font");
	if(f_title == nil) f_title = f_uibd;
	f_h1 = Font.open(display, "/fonts/vera/verabd/verabd.18.font");
	if(f_h1 == nil) f_h1 = f_title;
	f_it = Font.open(display, "/fonts/vera/verait/verait.14.font");
	if(f_it == nil) f_it = f_ui;
	f_mono = Font.open(display, "/fonts/vera/veramono/veramono.12.font");
	if(f_mono == nil) f_mono = f_sm;

	c_hnorg    = display.color(C_HNORG);
	c_barbg    = display.color(C_BARBG);
	c_border   = display.color(C_BORDER);
	c_subbdr   = display.color(C_SUBBDR);
	c_cream    = display.color(C_CREAM);
	c_white    = display.color(C_WHITE);
	c_selbg    = display.color(C_SELBG);
	c_codebg   = display.color(int 16rF4F4F5FF);
	c_ink      = display.color(C_INK);
	c_body     = display.color(C_BODY);
	c_muted    = display.color(C_MUTED);
	c_link     = display.color(C_LINK);
	c_accentbg = display.color(C_ACCENTBG);
	c_accentfg = display.color(C_ACCENTFG);
	c_srchbg   = display.color(C_SRCHBG);
	c_srchact  = display.color(C_SRCHACT);

	c_depths = array[len DEPTH_COLORS] of ref Image;
	for(i := 0; i < len DEPTH_COLORS; i++)
		c_depths[i] = display.color(DEPTH_COLORS[i]);
}

# --- Networking (native Limbo Httpget via $Tls) ---

fetch_url_to_file(url: string): (string, string)
{
	if(httpget == nil){
		httpget = load Httpget Httpget->PATH;
		if(httpget == nil)
			return (nil, "cannot load " + Httpget->PATH);
		httpget->init();
	}
	tmp_counter++;
	path := sys->sprint("/tmp/hn_%d_%d.tmp", sys->pctl(0, nil), tmp_counter);
	hdrs := ("Accept", "text/html,application/xhtml+xml,application/json;q=0.9,*/*;q=0.8") :: nil;
	(nil, err) := httpget->get_file(url, path, hdrs, 2 * 1024 * 1024);
	if(err != nil){
		sys->remove(path);
		return (nil, err);
	}
	return (path, nil);
}

url_encode(s: string): string
{
	out := "";
	hex := "0123456789ABCDEF";
	for(i := 0; i < len s; i++){
		c := s[i];
		if((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
		   (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.' || c == '~'){
			out[len out] = c;
		} else {
			out += sys->sprint("%%%c%c", hex[(c >> 4) & 15], hex[c & 15]);
		}
	}
	return out;
}

extract_domain(url: string): string
{
	if(url == nil || url == "")
		return "news.ycombinator.com";
	start := 0;
	for(i := 0; i + 2 < len url; i++){
		if(url[i] == ':' && url[i+1] == '/' && url[i+2] == '/'){
			start = i + 3;
			break;
		}
	}
	end := len url;
	for(i = start; i < len url; i++){
		if(url[i] == '/' || url[i] == '?' || url[i] == '#'){
			end = i;
			break;
		}
	}
	dom := url[start:end];
	if(len dom > 4 && dom[0:4] == "www.")
		dom = dom[4:];
	return dom;
}

# --- JSON Helpers ---

jstr(obj: ref JValue, key: string): string
{
	if(obj == nil) return "";
	v := obj.get(key);
	if(v == nil) return "";
	pick x := v {
	String => return x.s;
	Int    => return string x.value;
	*      => return "";
	}
}

jint(obj: ref JValue, key: string): int
{
	if(obj == nil) return 0;
	v := obj.get(key);
	if(v == nil) return 0;
	pick x := v {
	Int  => return int x.value;
	Real => return int x.value;
	*    => return 0;
	}
}

short_date(iso: string): string
{
	if(len iso >= 16)
		return iso[0:10] + " " + iso[11:16];
	return iso;
}

# --- HTML Entity & Tag Decoding ---

decode_html(s: string): string
{
	if(s == nil || s == "")
		return "";
	out := "";
	i := 0;
	n := len s;
	while(i < n){
		c := s[i];
		if(c == '<'){
			# Check tag name
			j := i + 1;
			while(j < n && s[j] != '>')
				j++;
			tag := "";
			if(j <= n)
				tag = lower_str(s[i+1:j]);
			if(tag == "p" || tag == "/p" || tag == "br" || tag == "br/" || tag == "br /" ||
			   tag == "/div" || tag == "/li" || tag == "/h1" || tag == "/h2" || tag == "/h3" ||
			   tag == "/blockquote" || tag == "/pre"){
				if(len out > 0 && out[len out - 1] != '\n')
					out[len out] = '\n';
				if(tag == "p" || tag == "/p")
					out[len out] = '\n';
			} else if(tag == "li"){
				out += "\n- ";
			}
			i = j + 1;
			continue;
		}
		if(c == '&'){
			j := i + 1;
			while(j < n && j - i < 10 && s[j] != ';' && s[j] != ' ' && s[j] != '<')
				j++;
			if(j < n && s[j] == ';'){
				ent := s[i+1:j];
				rep := decode_entity(ent);
				if(rep != nil){
					out += rep;
					i = j + 1;
					continue;
				}
			}
		}
		out[len out] = c;
		i++;
	}
	return out;
}

decode_entity(ent: string): string
{
	case ent {
	"amp"   => return "&";
	"lt"    => return "<";
	"gt"    => return ">";
	"quot"  => return "\"";
	"apos"  => return "'";
	"nbsp"  => return " ";
	"ndash" => return "-";
	"mdash" => return "--";
	"hellip"=> return "...";
	"lsquo" or "rsquo" => return "'";
	"ldquo" or "rdquo" => return "\"";
	"bull"  => return "*";
	"copy"  => return "(c)";
	"trade" => return "(TM)";
	"rarr"  => return "->";
	"larr"  => return "<-";
	"times" => return "x";
	}
	if(len ent >= 2 && ent[0] == '#'){
		code := 0;
		if(len ent >= 3 && (ent[1] == 'x' || ent[1] == 'X')){
			for(k := 2; k < len ent; k++){
				d := ent[k];
				v := -1;
				if(d >= '0' && d <= '9') v = d - '0';
				else if(d >= 'a' && d <= 'f') v = 10 + d - 'a';
				else if(d >= 'A' && d <= 'F') v = 10 + d - 'A';
				if(v < 0) return nil;
				code = code * 16 + v;
			}
		} else {
			for(k := 1; k < len ent; k++){
				d := ent[k];
				if(d < '0' || d > '9') return nil;
				code = code * 10 + (d - '0');
			}
		}
		if(code >= 32 && code < 127){
			r := ""; r[0] = code;
			return r;
		}
		if(code == 8217 || code == 8216) return "'";
		if(code == 8220 || code == 8221) return "\"";
		if(code == 8211) return "-";
		if(code == 8212) return "--";
		if(code == 8226) return "*";
		if(code == 8230) return "...";
		if(code == 160) return " ";
	}
	return nil;
}

lower_str(s: string): string
{
	out := "";
	for(i := 0; i < len s; i++){
		c := s[i];
		if(c >= 'A' && c <= 'Z')
			c = c - 'A' + 'a';
		out[i] = c;
	}
	return out;
}

# Find largest <tag ...>...</tag> slice (case-insensitive) for main-content targeting
extract_tag_region(html, tag: string): string
{
	n := len html;
	open_pat := "<" + tag;
	close_pat := "</" + tag;
	ol := len open_pat;
	cl := len close_pat;
	best := "";
	i := 0;
	while(i + ol < n){
		if(html[i] == '<' && lower_str(html[i:i+ol]) == open_pat){
			ch := html[i + ol];
			if(ch == '>' || ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r'){
				# Advance past opening '>'
				start := i + ol;
				while(start < n && html[start] != '>')
					start++;
				start++;
				# Track nesting depth for same tag
				depth := 1;
				k := start;
				while(k < n && depth > 0){
					if(html[k] == '<'){
						if(k + cl < n && html[k+1] == '/' && lower_str(html[k:k+cl]) == close_pat){
							depth--;
							if(depth == 0){
								cand := html[start:k];
								if(len cand > len best)
									best = cand;
								break;
							}
						} else if(k + ol < n && lower_str(html[k:k+ol]) == open_pat){
							ch2 := html[k + ol];
							if(ch2 == '>' || ch2 == ' ' || ch2 == '\t' || ch2 == '\n' || ch2 == '\r')
								depth++;
						}
					}
					k++;
				}
				if(depth > 0 && n - start > len best)
					best = html[start:n];
				i = k + 1;
				continue;
			}
		}
		i++;
	}
	return best;
}

# Extract <meta name="description" content="..."> or og:description as SPA fallback
extract_meta_desc(html: string): string
{
	n := len html;
	if(n > 40000) n = 40000;
	i := 0;
	while(i + 5 < n){
		if(html[i] == '<' && lower_str(html[i:i+5]) == "<meta"){
			j := i + 5;
			while(j < n && html[j] != '>')
				j++;
			tag := html[i:j];
			lt := lower_str(tag);
			if(str_contains(lt, "description") && str_contains(lt, "content=")){
				# Extract content="..." or content='...'
				ci := str_index(lt, "content=");
				if(ci >= 0 && ci + 9 < len tag){
					q := tag[ci + 8];
					if(q == '"' || q == '\''){
						s0 := ci + 9;
						s1 := s0;
						while(s1 < len tag && tag[s1] != q)
							s1++;
						if(s1 > s0)
							return decode_html(tag[s0:s1]);
					}
				}
			}
			i = j + 1;
			continue;
		}
		i++;
	}
	return "";
}

str_index(hay, needle: string): int
{
	nh := len hay;
	nn := len needle;
	if(nn == 0) return 0;
	for(i := 0; i + nn <= nh; i++)
		if(hay[i:i+nn] == needle)
			return i;
	return -1;
}

str_contains(hay, needle: string): int
{
	return str_index(hay, needle) >= 0;
}

# Convert an HTML slice to structured reader lines (@1 H1/H2, @2 H3/H4, @Q quote, @C code, @B bullet, @R rule)
html_to_reader_blocks(src: string, drop_header: int): (string, int)
{
	out := "";
	cur := "";
	words := 0;
	in_pre := 0;
	in_quote := 0;
	in_h1 := 0;
	in_h2 := 0;
	in_li := 0;
	blanks := 0;

	i := 0;
	n := len src;
	while(i < n){
		c := src[i];
		if(c == '<'){
			# Skip HTML comments <!-- ... -->
			if(i + 3 < n && src[i+1] == '!' && src[i+2] == '-' && src[i+3] == '-'){
				k := i + 4;
				while(k + 2 < n && !(src[k] == '-' && src[k+1] == '-' && src[k+2] == '>'))
					k++;
				i = k + 3;
				continue;
			}
			skip := match_skip_block(src, i, n, drop_header);
			if(skip > i){
				i = skip;
				continue;
			}
			j := i + 1;
			while(j < n && src[j] != '>')
				j++;
			rawtag := src[i+1:j];
			# Extract tag name (strip leading / and attributes)
			is_close := 0;
			t0 := 0;
			if(len rawtag > 0 && rawtag[0] == '/'){ is_close = 1; t0 = 1; }
			while(t0 < len rawtag && (rawtag[t0] == ' ' || rawtag[t0] == '\t')) t0++;
			t1 := t0;
			while(t1 < len rawtag && rawtag[t1] != ' ' && rawtag[t1] != '\t' && rawtag[t1] != '\n' && rawtag[t1] != '\r' && rawtag[t1] != '/')
				t1++;
			tg := lower_str(rawtag[t0:t1]);

			flush := 0;
			add_blank := 0;
			emit_rule := 0;

			case tg {
			"h1" or "h2" or "h3" or "h4" or "h5" or "h6" or "pre" or "blockquote" or "ul" or "ol" or "table" =>
				flush = 1;
				add_blank = 1;
			"li" or "br" or "div" or "tr" or "dt" or "dd" or "figcaption" =>
				flush = 1;
			"p" or "section" or "article" =>
				flush = 1;
				add_blank = 1;
			"hr" =>
				flush = 1;
				emit_rule = 1;
			"td" or "th" =>
				if(!is_close && len cur > 0)
					cur += "  |  ";
			}

			if(flush){
				(out, words, blanks) = flush_reader_line(out, cur, in_pre, in_h1, in_h2, in_quote, in_li, words, blanks);
				cur = "";
			}
			# Update block state AFTER flushing previous content
			case tg {
			"h1" or "h2" =>
				if(!is_close) in_h1 = 1; else in_h1 = 0;
			"h3" or "h4" or "h5" or "h6" =>
				if(!is_close) in_h2 = 1; else in_h2 = 0;
			"pre" =>
				if(!is_close) in_pre = 1; else in_pre = 0;
			"blockquote" =>
				if(!is_close) in_quote = 1; else in_quote = 0;
			"li" =>
				if(!is_close) in_li = 1; else in_li = 0;
			"p" or "br" =>
				if(in_li) in_li = 0;
			}
			if(emit_rule && len out > 0){
				out += "@R\n";
				blanks = 0;
			} else if(add_blank && blanks == 0 && len out > 0){
				out += "\n";
				blanks = 1;
			}
			i = j + 1;
			continue;
		}
		if(c == '&'){
			j := i + 1;
			while(j < n && j - i < 10 && src[j] != ';' && src[j] != ' ' && src[j] != '<')
				j++;
			if(j < n && src[j] == ';'){
				rep := decode_entity(src[i+1:j]);
				if(rep != nil){
					cur += rep;
					i = j + 1;
					continue;
				}
			}
		}
		if(c == '\n' && in_pre){
			(out, words, blanks) = flush_reader_line(out, cur, 1, 0, 0, 0, 0, words, blanks);
			cur = "";
			i++;
			continue;
		}
		if(c == '\n' || c == '\r' || c == '\t'){
			if(in_pre){
				if(c == '\t') cur += "    ";
			} else {
				cur[len cur] = ' ';
			}
			i++;
			continue;
		}
		cur[len cur] = c;
		i++;
	}
	(out, words, blanks) = flush_reader_line(out, cur, in_pre, in_h1, in_h2, in_quote, in_li, words, blanks);
	return (out, words);
}

flush_reader_line(out, cur: string, in_pre, in_h1, in_h2, in_quote, in_li, words, blanks: int): (string, int, int)
{
	if(in_pre){
		# Preserve leading indentation, strip trailing CR/spaces
		b := len cur;
		while(b > 0 && (cur[b-1] == ' ' || cur[b-1] == '\r'))
			b--;
		line := cur[0:b];
		if(line == "")
			return (out, words, blanks);
		words += count_words(line);
		return (out + "@C " + line + "\n", words, 0);
	}
	line := trim_ws(cur);
	if(line == "")
		return (out, words, blanks);
	words += count_words(line);
	pfx := "";
	if(in_h1) pfx = "@1 ";
	else if(in_h2) pfx = "@2 ";
	else if(in_quote) pfx = "@Q ";
	else if(in_li) pfx = "@B ";
	return (out + pfx + line + "\n", words, 0);
}

count_words(s: string): int
{
	w := 0;
	inw := 0;
	for(i := 0; i < len s; i++){
		c := s[i];
		if(c == ' ' || c == '\t' || c == '\n' || c == '\r')
			inw = 0;
		else if(!inw){
			w++;
			inw = 1;
		}
	}
	return w;
}

# Strip boilerplate blocks, target <article>/<main>, and convert HTML webpage to structured reader text
extract_article_text(html: string): string
{
	if(html == nil || html == "")
		return "(Empty response)";
	n := len html;
	if(n > 800000) html = html[0:800000];

	# Prefer <article>, then <main>, then full document
	out := "";
	words := 0;
	region := extract_tag_region(html, "article");
	if(len region > 200)
		(out, words) = html_to_reader_blocks(region, 0);
	if(words < 40){
		mreg := extract_tag_region(html, "main");
		if(len mreg > 200){
			(mout, mw) := html_to_reader_blocks(mreg, 0);
			if(mw > words){ out = mout; words = mw; }
		}
	}
	if(words < 40){
		(bout, bw) := html_to_reader_blocks(html, 1);
		if(bw > words){ out = bout; words = bw; }
	}

	if(words < 15){
		desc := trim_ws(extract_meta_desc(html));
		if(desc != ""){
			out = "@2 Summary (JavaScript-rendered page)\n\n" + desc + "\n";
			words = count_words(desc);
		}
	}
	if(out == "")
		return "(Could not extract readable text — try opening in Charon)";

	mins := (words + 199) / 200;
	if(mins < 1) mins = 1;
	meta := sys->sprint("@M ~%d min read  |  %d words\n@R\n", mins, words);
	return meta + out;
}

match_skip_block(s: string, pos, n, drop_header: int): int
{
	tags := array[] of {
		"script", "style", "head", "noscript", "svg",
		"nav", "aside", "footer", "form", "button",
		"select", "dialog", "template", "iframe", "menu",
		"header"
	};
	lim := len tags;
	if(!drop_header) lim--;
	for(t := 0; t < lim; t++){
		tg := tags[t];
		tglen := len tg;
		if(pos + 1 + tglen < n && lower_str(s[pos+1:pos+1+tglen]) == tg){
			ch := s[pos + 1 + tglen];
			if(ch == '>' || ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r'){
				close := "</" + tg;
				cl := len close;
				k := pos + 1 + tglen;
				while(k + cl < n){
					if(s[k] == '<' && s[k+1] == '/' && lower_str(s[k:k+cl]) == close){
						while(k < n && s[k] != '>')
							k++;
						return k + 1;
					}
					k++;
				}
				return n;
			}
		}
	}
	return pos;
}

trim_ws(s: string): string
{
	a := 0;
	b := len s;
	while(a < b && (s[a] == ' ' || s[a] == '\t' || s[a] == '\r'))
		a++;
	while(b > a && (s[b-1] == ' ' || s[b-1] == '\t' || s[b-1] == '\r'))
		b--;
	# Collapse internal runs of whitespace
	out := "";
	prev_sp := 0;
	for(i := a; i < b; i++){
		c := s[i];
		if(c == ' ' || c == '\t' || c == '\r'){
			if(!prev_sp){
				out[len out] = ' ';
				prev_sp = 1;
			}
		} else {
			out[len out] = c;
			prev_sp = 0;
		}
	}
	return out;
}

# --- Algolia HN API Parsing ---

feed_url(feed: int, query: string): string
{
	case feed {
	FEED_TOP    => return "https://hn.algolia.com/api/v1/search?tags=front_page&hitsPerPage=30";
	FEED_NEW    => return "https://hn.algolia.com/api/v1/search_by_date?tags=story&hitsPerPage=30";
	FEED_ASK    => return "https://hn.algolia.com/api/v1/search?tags=ask_hn&hitsPerPage=30";
	FEED_SHOW   => return "https://hn.algolia.com/api/v1/search?tags=show_hn&hitsPerPage=30";
	FEED_SEARCH => return "https://hn.algolia.com/api/v1/search?query=" + url_encode(query) + "&tags=story&hitsPerPage=30";
	*           => return "https://hn.algolia.com/api/v1/search?tags=front_page&hitsPerPage=30";
	}
}

parse_feed_file(path: string): (array of ref Story, string)
{
	ib := bufio->open(path, Bufio->OREAD);
	if(ib == nil)
		return (nil, "cannot open response");
	(jv, err) := json->readjson(ib);
	ib.close();
	if(err != nil || jv == nil)
		return (nil, "JSON parse error: " + err);

	hits := jv.get("hits");
	if(hits == nil)
		return (array[0] of ref Story, nil);

	pick ha := hits {
	Array =>
		res := array[len ha.a] of ref Story;
		cnt := 0;
		for(i := 0; i < len ha.a; i++){
			h := ha.a[i];
			title := jstr(h, "title");
			if(title == "") title = jstr(h, "story_title");
			if(title == "") continue;
			id := jstr(h, "objectID");
			url := jstr(h, "url");
			author := jstr(h, "author");
			pts := jint(h, "points");
			cmts := jint(h, "num_comments");
			cr := short_date(jstr(h, "created_at"));
			txt := decode_html(jstr(h, "story_text"));
			res[cnt++] = ref Story(id, title, url, extract_domain(url), author, pts, cmts, cr, txt);
		}
		return (res[0:cnt], nil);
	* =>
		return (nil, "unexpected hits format");
	}
}

collect_comments(node: ref JValue, depth: int, acc: list of ref Comment, max_n: int): list of ref Comment
{
	if(node == nil || depth > 8)
		return acc;
	kids := node.get("children");
	if(kids == nil)
		return acc;
	pick ka := kids {
	Array =>
		for(i := 0; i < len ka.a; i++){
			if(len acc >= max_n)
				break;
			ch := ka.a[i];
			txt := decode_html(jstr(ch, "text"));
			auth := jstr(ch, "author");
			cr := short_date(jstr(ch, "created_at"));
			if(txt != "" && auth != ""){
				acc = ref Comment(auth, cr, txt, depth) :: acc;
			}
			acc = collect_comments(ch, depth + 1, acc, max_n);
		}
	}
	return acc;
}

parse_item_file(path: string): (string, array of ref Comment, string)
{
	ib := bufio->open(path, Bufio->OREAD);
	if(ib == nil)
		return ("", nil, "cannot open item response");
	(jv, err) := json->readjson(ib);
	ib.close();
	if(err != nil || jv == nil)
		return ("", nil, "JSON parse error: " + err);

	stxt := decode_html(jstr(jv, "text"));
	acc := collect_comments(jv, 0, nil, 180);
	n := len acc;
	arr := array[n] of ref Comment;
	for(i := n - 1; i >= 0; i--){
		arr[i] = hd acc;
		acc = tl acc;
	}
	return (stxt, arr, nil);
}

# --- Background Fetch Workers ---

start_feed_fetch(feed: int, query: string)
{
	cur_feed = feed;
	fetch_seq++;
	seq := fetch_seq;
	loading_feed = 1;
	if(feed == FEED_SEARCH)
		status_msg = "Searching HN for \"" + query + "\"...";
	else
		status_msg = "Loading stories...";
	url := feed_url(feed, query);
	spawn feed_worker(seq, url);
}

feed_worker(seq: int, url: string)
{
	(path, err) := fetch_url_to_file(url);
	if(err != nil){
		fetchc <-= ref FetchMsg(seq, 0, nil, nil, "", "", err);
		return;
	}
	(sts, perr) := parse_feed_file(path);
	sys->remove(path);
	fetchc <-= ref FetchMsg(seq, 0, sts, nil, "", "", perr);
}

start_comments_fetch(st: ref Story)
{
	detail_seq++;
	seq := detail_seq;
	loading_detail = 1;
	comments = array[0] of ref Comment;
	cur_story_text = st.text;
	doc_scroll = 0;
	doc_wrap_w = 0;
	status_msg = "Loading comments for \"" + st.title + "\"...";
	url := "https://hn.algolia.com/api/v1/items/" + st.id;
	spawn comments_worker(seq, url);
}

comments_worker(seq: int, url: string)
{
	(path, err) := fetch_url_to_file(url);
	if(err != nil){
		fetchc <-= ref FetchMsg(seq, 1, nil, nil, "", "", err);
		return;
	}
	(stxt, cmts, perr) := parse_item_file(path);
	sys->remove(path);
	fetchc <-= ref FetchMsg(seq, 1, nil, cmts, stxt, "", perr);
}

start_article_fetch(st: ref Story)
{
	detail_seq++;
	seq := detail_seq;
	loading_detail = 1;
	cur_article = "";
	doc_scroll = 0;
	doc_wrap_w = 0;
	if(st.url == ""){
		loading_detail = 0;
		cur_article = st.text;
		if(cur_article == "")
			cur_article = "(No external URL — see Comments tab)";
		return;
	}
	status_msg = "Fetching " + st.domain + "...";
	spawn article_worker(seq, st.url);
}

article_worker(seq: int, url: string)
{
	(path, err) := fetch_url_to_file(url);
	if(err != nil){
		fetchc <-= ref FetchMsg(seq, 2, nil, nil, "", "", err);
		return;
	}
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil){
		sys->remove(path);
		fetchc <-= ref FetchMsg(seq, 2, nil, nil, "", "", "cannot read article");
		return;
	}
	buf := array[16384] of byte;
	raw := "";
	while((n := sys->read(fd, buf, len buf)) > 0){
		raw += string buf[0:n];
		if(len raw > 180000)
			break;
	}
	fd = nil;
	sys->remove(path);
	txt := extract_article_text(raw);
	fetchc <-= ref FetchMsg(seq, 2, nil, nil, "", txt, nil);
}

handle_fetch_msg(win: ref Window, msg: ref FetchMsg)
{
	if(msg.kind == 0){
		if(msg.seq != fetch_seq)
			return;
		loading_feed = 0;
		if(msg.err != nil){
			status_msg = "Error: " + msg.err;
		} else {
			stories = msg.stories;
			list_scroll = 0;
			sel_idx = -1;
			comments = array[0] of ref Comment;
			cur_article = "";
			doc_lines = array[0] of ref DocLine;
			doc_scroll = 0;
			status_msg = sys->sprint("Loaded %d stories", len stories);
			if(len stories > 0){
				sel_idx = 0;
				cur_tab = TAB_COMMENTS;
				start_comments_fetch(stories[0]);
			}
		}
		redraw(win);
		return;
	}

	if(msg.seq != detail_seq)
		return;
	loading_detail = 0;
	if(msg.err != nil){
		status_msg = "Error: " + msg.err;
	} else if(msg.kind == 1){
		if(msg.story_text != "")
			cur_story_text = msg.story_text;
		comments = msg.comments;
		doc_wrap_w = 0;
		status_msg = sys->sprint("Loaded %d comments", len comments);
	} else if(msg.kind == 2){
		cur_article = msg.article;
		doc_wrap_w = 0;
		status_msg = "Article ready (Reader Mode)";
	}
	redraw(win);
}

# --- Text Wrapping for Right Pane ---

wrap_paragraph(text: string, f: ref Font, maxw: int, kind, depth: int, acc: list of ref DocLine): list of ref DocLine
{
	if(maxw < 80) maxw = 80;
	pos := 0;
	n := len text;
	while(pos < n){
		end := pos;
		while(end < n && text[end] != '\n')
			end++;
		para := text[pos:end];
		pos = end + 1;

		if(trim_ws(para) == ""){
			acc = ref DocLine("", 3, depth) :: acc;
			continue;
		}

		# Word wrap para
		cur := "";
		p := 0;
		pn := len para;
		while(p < pn){
			while(p < pn && para[p] == ' ') p++;
			wstart := p;
			while(p < pn && para[p] != ' ') p++;
			word := para[wstart:p];
			if(word == "") continue;

			cand := word;
			if(cur != "") cand = cur + " " + word;
			if(f.width(cand) <= maxw){
				cur = cand;
			} else {
				if(cur != "")
					acc = ref DocLine(cur, kind, depth) :: acc;
				# Hard-break very long URLs/tokens
				while(f.width(word) > maxw && len word > 8){
					cut := len word * maxw / f.width(word);
					if(cut < 4) cut = 4;
					if(cut >= len word) cut = len word - 1;
					acc = ref DocLine(word[0:cut], kind, depth) :: acc;
					word = word[cut:];
				}
				cur = word;
			}
		}
		if(cur != "")
			acc = ref DocLine(cur, kind, depth) :: acc;
	}
	return acc;
}

wrap_article_blocks(text: string, maxw: int, acc: list of ref DocLine): list of ref DocLine
{
	if(text == nil || text == "")
		return acc;
	# Cap reading measure for comfortable typography on wide displays
	rmax := maxw;
	if(rmax > 760) rmax = 760;

	i := 0;
	n := len text;
	while(i < n){
		end := i;
		while(end < n && text[end] != '\n')
			end++;
		line := text[i:end];
		i = end + 1;
		if(line == ""){
			acc = ref DocLine("", 3, 0) :: acc;
			continue;
		}
		if(line == "@R"){
			acc = ref DocLine("", 7, 0) :: acc;
			continue;
		}
		if(len line >= 3 && line[0] == '@' && line[2] == ' '){
			tag := line[1];
			body := line[3:];
			case tag {
			'M' =>
				acc = wrap_paragraph(body, f_sm, rmax, 1, 0, acc);
			'1' =>
				acc = wrap_paragraph(body, f_h1, rmax, 4, 0, acc);
			'2' =>
				acc = wrap_paragraph(body, f_uibd, rmax, 2, 0, acc);
			'Q' =>
				acc = wrap_paragraph(body, f_it, rmax - 24, 6, 0, acc);
			'B' =>
				acc = wrap_paragraph("* " + body, f_ui, rmax - 16, 8, 0, acc);
			'C' =>
				# Preserve code indentation; hard-wrap only if wider than box
				cmax := rmax - 24;
				if(cmax < 100) cmax = 100;
				while(f_mono.width(body) > cmax && len body > 16){
					cut := len body * cmax / f_mono.width(body);
					if(cut < 8) cut = 8;
					if(cut >= len body) cut = len body - 1;
					acc = ref DocLine(body[0:cut], 5, 0) :: acc;
					body = body[cut:];
				}
				acc = ref DocLine(body, 5, 0) :: acc;
			* =>
				acc = wrap_paragraph(body, f_ui, rmax, 0, 0, acc);
			}
			continue;
		}
		acc = wrap_paragraph(line, f_ui, rmax, 0, 0, acc);
	}
	return acc;
}

rebuild_doc_lines(pane_w: int)
{
	doc_wrap_w = pane_w;
	acc: list of ref DocLine;
	if(sel_idx < 0 || sel_idx >= len stories){
		doc_lines = array[0] of ref DocLine;
		return;
	}
	st := stories[sel_idx];
	usable := pane_w - 32;
	if(usable < 120) usable = 120;

	if(cur_tab == TAB_ARTICLE){
		if(loading_detail){
			acc = ref DocLine("Fetching article...", 1, 0) :: acc;
		} else {
			acc = wrap_article_blocks(cur_article, usable, acc);
		}
	} else {
		if(cur_story_text != ""){
			acc = ref DocLine("Story Text:", 2, 0) :: acc;
			acc = wrap_paragraph(cur_story_text, f_ui, usable, 0, 0, acc);
			acc = ref DocLine("", 3, 0) :: acc;
		}
		if(loading_detail){
			acc = ref DocLine("Loading discussion...", 1, 0) :: acc;
		} else if(len comments == 0){
			acc = ref DocLine("No comments yet.", 1, 0) :: acc;
		} else {
			for(i := 0; i < len comments; i++){
				cm := comments[i];
				indent := cm.depth * 14;
				if(indent > 84) indent = 84;
				hdr := cm.author + "  " + cm.created;
				acc = ref DocLine(hdr, 1, cm.depth) :: acc;
				acc = wrap_paragraph(cm.text, f_ui, usable - indent, 0, cm.depth, acc);
				acc = ref DocLine("", 3, cm.depth) :: acc;
			}
		}
	}

	n := len acc;
	doc_lines = array[n] of ref DocLine;
	for(i := n - 1; i >= 0; i--){
		doc_lines[i] = hd acc;
		acc = tl acc;
	}
}

# --- Rendering ---

draw_pill(dst: ref Image, x, y: int, label: string, active, orange: int): Rect
{
	pad := 10;
	tw := f_uibd.width(label);
	h := 26;
	w := tw + pad * 2;
	r := Rect((x, y), (x + w, y + h));
	bg := c_barbg;
	fg := c_ink;
	bdr := c_border;
	if(active){
		if(orange){
			bg = c_hnorg;
			fg = c_white;
			bdr = c_hnorg;
		} else {
			bg = c_accentbg;
			fg = c_accentfg;
			bdr = c_link;
		}
	}
	dst.draw(r, bg, nil, (0, 0));
	dst.border(r, 1, bdr, (0, 0));
	ty := y + (h - f_uibd.height) / 2;
	dst.text((x + pad, ty), fg, (0, 0), f_uibd, label);
	return r;
}

clip_text(f: ref Font, s: string, maxw: int): string
{
	if(f.width(s) <= maxw)
		return s;
	while(len s > 3 && f.width(s + "...") > maxw)
		s = s[0:len s - 1];
	return s + "...";
}

redraw(win: ref Window)
{
	if(win.image == nil)
		return;
	wr := win.image.r;
	w := wr.dx();
	h := wr.dy();
	if(w < 300 || h < 240)
		return;

	if(bufimg == nil || bufw != w || bufh != h){
		bufimg = display.newimage(Rect((0, 0), (w, h)), win.image.chans, 0, Draw->White);
		if(bufimg == nil)
			return;
		bufw = w;
		bufh = h;
	}

	split_x = w * 40 / 100;
	if(split_x < 280) split_x = 280;
	if(split_x > 460) split_x = 460;
	if(split_x > w - 240) split_x = w / 2;

	# Top toolbar
	bufimg.draw(Rect((0, 0), (w, BAR_H)), c_barbg, nil, (0, 0));
	bufimg.draw(Rect((0, BAR_H - 1), (w, BAR_H)), c_border, nil, (0, 0));

	# [Y] HN badge
	by := (BAR_H - 26) / 2;
	yr := Rect((10, by), (36, by + 26));
	bufimg.draw(yr, c_hnorg, nil, (0, 0));
	yw := f_uibd.width("Y");
	bufimg.text((10 + (26 - yw) / 2, by + (26 - f_uibd.height) / 2), c_white, (0, 0), f_uibd, "Y");

	bx := 44;
	r_top  = draw_pill(bufimg, bx, by, "Top",  cur_feed == FEED_TOP, 1);  bx = r_top.max.x + 6;
	r_new  = draw_pill(bufimg, bx, by, "New",  cur_feed == FEED_NEW, 1);  bx = r_new.max.x + 6;
	r_ask  = draw_pill(bufimg, bx, by, "Ask",  cur_feed == FEED_ASK, 1);  bx = r_ask.max.x + 6;
	r_show = draw_pill(bufimg, bx, by, "Show", cur_feed == FEED_SHOW, 1); bx = r_show.max.x + 12;

	# Refresh pill on far right
	rfw := f_uibd.width("Refresh") + 20;
	r_refresh = draw_pill(bufimg, w - 10 - rfw, by, "Refresh", 0, 0);

	# Search box between Show and Refresh
	sx1 := bx;
	sx2 := r_refresh.min.x - 10;
	if(sx2 - sx1 < 100) sx2 = sx1 + 100;
	r_search = Rect((sx1, by), (sx2, by + 26));
	bufimg.draw(r_search, c_srchbg, nil, (0, 0));
	sbdr := c_border;
	if(search_focus) sbdr = c_srchact;
	bufimg.border(r_search, 1, sbdr, (0, 0));

	stxt := search_text;
	sfg := c_ink;
	if(stxt == "" && !search_focus){
		stxt = "Search HN (/)...";
		sfg = c_muted;
	} else if(search_focus){
		stxt += "|";
	}
	stxt = clip_text(f_ui, stxt, (sx2 - sx1) - 14);
	bufimg.text((sx1 + 8, by + (26 - f_ui.height) / 2), sfg, (0, 0), f_ui, stxt);

	# Left pane: Story list
	list_r := Rect((0, BAR_H), (split_x, h - STAT_H));
	bufimg.draw(list_r, c_cream, nil, (0, 0));
	bufimg.draw(Rect((split_x - 1, BAR_H), (split_x, h - STAT_H)), c_border, nil, (0, 0));

	if(loading_feed && len stories == 0){
		bufimg.text((16, BAR_H + 20), c_muted, (0, 0), f_ui, "Loading stories...");
	} else {
		ly := BAR_H - list_scroll;
		for(i := 0; i < len stories; i++){
			if(ly + list_row_h > BAR_H && ly < h - STAT_H){
				st := stories[i];
				rr := Rect((0, ly), (split_x - 1, ly + list_row_h));
				if(i == sel_idx)
					bufimg.draw(rr, c_selbg, nil, (0, 0));
				bufimg.draw(Rect((8, ly + list_row_h - 1), (split_x - 8, ly + list_row_h)), c_subbdr, nil, (0, 0));

				# Rank + title (clip if needed)
				tline := sys->sprint("%d. %s", i + 1, st.title);
				tline = clip_text(f_uibd, tline, split_x - 24);
				if(ly + 8 >= BAR_H && ly + 8 + f_uibd.height <= h - STAT_H)
					bufimg.text((10, ly + 8), c_ink, (0, 0), f_uibd, tline);

				# Metadata line
				meta := sys->sprint("%d pts  |  %d cmts  |  %s  |  %s", st.points, st.comments, st.author, st.domain);
				meta = clip_text(f_sm, meta, split_x - 24);
				if(ly + 32 >= BAR_H && ly + 32 + f_sm.height <= h - STAT_H)
					bufimg.text((10, ly + 32), c_muted, (0, 0), f_sm, meta);
			}
			ly += list_row_h;
		}
	}

	# Right pane: Header + Reader/Comments
	rx0 := split_x;
	rw := w - rx0;
	bufimg.draw(Rect((rx0, BAR_H), (w, h - STAT_H)), c_white, nil, (0, 0));

	r_tab_cmt = Rect((0, 0), (0, 0));
	r_tab_art = Rect((0, 0), (0, 0));
	r_open_ns = Rect((0, 0), (0, 0));

	if(sel_idx >= 0 && sel_idx < len stories){
		st := stories[sel_idx];
		# Detail header
		bufimg.draw(Rect((rx0, BAR_H), (w, BAR_H + HDR_H)), c_cream, nil, (0, 0));
		bufimg.draw(Rect((rx0, BAR_H + HDR_H - 1), (w, BAR_H + HDR_H)), c_border, nil, (0, 0));

		ht := clip_text(f_title, st.title, rw - 28);
		bufimg.text((rx0 + 14, BAR_H + 8), c_ink, (0, 0), f_title, ht);

		hm := sys->sprint("%d points by %s  |  %d comments  |  %s", st.points, st.author, st.comments, st.domain);
		hm = clip_text(f_sm, hm, rw - 28);
		bufimg.text((rx0 + 14, BAR_H + 30), c_muted, (0, 0), f_sm, hm);

		tby := BAR_H + 50;
		r_tab_cmt = draw_pill(bufimg, rx0 + 14, tby, sys->sprint("Comments (%d)", st.comments), cur_tab == TAB_COMMENTS, 0);
		r_tab_art = draw_pill(bufimg, r_tab_cmt.max.x + 8, tby, "Article Reader", cur_tab == TAB_ARTICLE, 0);
		if(st.url != "")
			r_open_ns = draw_pill(bufimg, r_tab_art.max.x + 8, tby, "Open in Charon", 0, 1);

		# Rebuild wrapped lines if width changed or invalidated
		if(doc_wrap_w != rw)
			rebuild_doc_lines(rw);

		# Draw document lines
		top_y := BAR_H + HDR_H;
		bot_y := h - STAT_H;
		line_h := f_ui.height + 6;
		dy := top_y + 10 - doc_scroll;
		code_w := rw - 28;
		if(code_w > 776) code_w = 776;

		for(i := 0; i < len doc_lines; i++){
			dl := doc_lines[i];
			h_this := line_h;
			case dl.kind {
			3 => h_this = 9;
			4 => h_this = f_h1.height + 8;
			5 => h_this = f_mono.height + 4;
			7 => h_this = 14;
			}
			if(dy + h_this > top_y && dy < bot_y){
				indent := dl.depth * 14;
				if(indent > 84) indent = 84;
				lx := rx0 + 14 + indent;

				# Draw colored depth bar for comments
				if(cur_tab == TAB_COMMENTS && dl.kind != 3 && dl.kind != 2){
					dc := c_depths[dl.depth % len c_depths];
					by1 := dy; if(by1 < top_y) by1 = top_y;
					by2 := dy + h_this; if(by2 > bot_y) by2 = bot_y;
					bufimg.draw(Rect((lx - 6, by1), (lx - 4, by2)), dc, nil, (0, 0));
				}

				if(dl.kind == 7){
					ry := dy + 6;
					if(ry >= top_y && ry + 1 <= bot_y)
						bufimg.draw(Rect((rx0 + 14, ry), (rx0 + 14 + code_w, ry + 1)), c_border, nil, (0, 0));
				} else if(dl.kind == 5){
					by1 := dy; if(by1 < top_y) by1 = top_y;
					by2 := dy + h_this; if(by2 > bot_y) by2 = bot_y;
					bufimg.draw(Rect((rx0 + 14, by1), (rx0 + 14 + code_w, by2)), c_codebg, nil, (0, 0));
					bufimg.draw(Rect((rx0 + 14, by1), (rx0 + 17, by2)), c_border, nil, (0, 0));
					if(dl.text != "" && dy >= top_y && dy + f_mono.height <= bot_y)
						bufimg.text((rx0 + 24, dy + 2), c_ink, (0, 0), f_mono, dl.text);
				} else if(dl.kind == 6){
					by1 := dy; if(by1 < top_y) by1 = top_y;
					by2 := dy + h_this; if(by2 > bot_y) by2 = bot_y;
					bufimg.draw(Rect((rx0 + 18, by1), (rx0 + 21, by2)), c_hnorg, nil, (0, 0));
					if(dl.text != "" && dy >= top_y && dy + f_it.height <= bot_y)
						bufimg.text((rx0 + 30, dy), c_muted, (0, 0), f_it, dl.text);
				} else if(dl.text != "" && dy >= top_y && dy + f_ui.height <= bot_y){
					case dl.kind {
					1 => bufimg.text((lx, dy), c_hnorg, (0, 0), f_sm, dl.text);
					2 => bufimg.text((lx, dy), c_ink, (0, 0), f_uibd, dl.text);
					4 => if(dy + f_h1.height <= bot_y) bufimg.text((lx, dy + 2), c_ink, (0, 0), f_h1, dl.text);
					8 => bufimg.text((lx + 12, dy), c_body, (0, 0), f_ui, dl.text);
					* => bufimg.text((lx, dy), c_body, (0, 0), f_ui, dl.text);
					}
				}
			}
			dy += h_this;
		}
	} else {
		bufimg.text((rx0 + 20, BAR_H + 24), c_muted, (0, 0), f_ui, "Select a story on the left to read.");
	}

	# Bottom status bar
	stat_r := Rect((0, h - STAT_H), (w, h));
	bufimg.draw(stat_r, c_barbg, nil, (0, 0));
	bufimg.draw(Rect((0, h - STAT_H), (w, h - STAT_H + 1)), c_border, nil, (0, 0));
	sy := h - STAT_H + (STAT_H - f_sm.height) / 2;
	bufimg.text((12, sy), c_ink, (0, 0), f_sm, clip_text(f_sm, status_msg, w / 2));

	hint := "/: search  |  1-4: feeds  |  J/K: select  |  C: comments  |  A: article  |  O: Charon";
	hw := f_sm.width(hint);
	if(w - hw - 12 > w / 2 + 10)
		bufimg.text((w - hw - 12, sy), c_muted, (0, 0), f_sm, hint);

	win.image.draw(wr, bufimg, nil, (0, 0));
	display.image.flush(Draw->Flushnow);
}

# --- Input Handling ---

in_rect(p: Point, r: Rect): int
{
	return p.x >= r.min.x && p.x < r.max.x && p.y >= r.min.y && p.y < r.max.y;
}

select_story(win: ref Window, idx: int)
{
	if(idx < 0 || idx >= len stories)
		return;
	sel_idx = idx;
	cur_tab = TAB_COMMENTS;
	start_comments_fetch(stories[idx]);
	redraw(win);
}

open_in_browser(url: string)
{
	if(url == "")
		return;
	spawn launch_browser(url);
}

launch_browser(url: string)
{
	# Reuse existing Charon instance over 9P (/tmp/charon.addr) if running
	afd := sys->open("/tmp/charon.addr", Sys->OREAD);
	if(afd != nil){
		abuf := array[128] of byte;
		an := sys->read(afd, abuf, len abuf);
		if(an > 0){
			addr := string abuf[0:an];
			while(len addr > 0 && (addr[len addr - 1] == '\n' || addr[len addr - 1] == '\r' || addr[len addr - 1] == ' '))
				addr = addr[0:len addr - 1];
			if(len addr > 0){
				sys->pctl(Sys->FORKNS, nil);
				(ok, c) := sys->dial(addr, nil);
				if(ok >= 0 && sys->mount(c.dfd, nil, "/mnt/charon", Sys->MREPL, nil) >= 0){
					cfd := sys->open("/mnt/charon/ctl", Sys->OWRITE);
					if(cfd != nil){
						msg := array of byte ("go " + url + "\n");
						wn := sys->write(cfd, msg, len msg);
						cfd = nil;
						sys->unmount(nil, "/mnt/charon");
						if(wn > 0)
							return;
					}
					sys->unmount(nil, "/mnt/charon");
				}
			}
		}
	}
	ch := load Command "/dis/charon.dis";
	if(ch != nil)
		ch->init(ctxt_g, "charon" :: url :: nil);
}

handle_click(win: ref Window, screen_pt: Point)
{
	local := screen_pt.sub(win.image.r.min);

	# Toolbar
	if(local.y < BAR_H){
		if(in_rect(local, r_search)){
			search_focus = 1;
			redraw(win);
			return;
		}
		search_focus = 0;
		if(in_rect(local, r_top)){
			start_feed_fetch(FEED_TOP, "");
			redraw(win);
			return;
		}
		if(in_rect(local, r_new)){
			start_feed_fetch(FEED_NEW, "");
			redraw(win);
			return;
		}
		if(in_rect(local, r_ask)){
			start_feed_fetch(FEED_ASK, "");
			redraw(win);
			return;
		}
		if(in_rect(local, r_show)){
			start_feed_fetch(FEED_SHOW, "");
			redraw(win);
			return;
		}
		if(in_rect(local, r_refresh)){
			start_feed_fetch(cur_feed, search_text);
			redraw(win);
			return;
		}
		return;
	}

	search_focus = 0;

	# Left pane story click
	if(local.x < split_x && local.y >= BAR_H && local.y < win.image.r.dy() - STAT_H){
		idx := (local.y - BAR_H + list_scroll) / list_row_h;
		if(idx >= 0 && idx < len stories)
			select_story(win, idx);
		return;
	}

	# Right pane header buttons
	if(sel_idx >= 0 && sel_idx < len stories){
		st := stories[sel_idx];
		if(in_rect(local, r_tab_cmt)){
			cur_tab = TAB_COMMENTS;
			doc_scroll = 0;
			doc_wrap_w = 0;
			if(len comments == 0 && !loading_detail)
				start_comments_fetch(st);
			redraw(win);
			return;
		}
		if(in_rect(local, r_tab_art)){
			cur_tab = TAB_ARTICLE;
			doc_scroll = 0;
			doc_wrap_w = 0;
			start_article_fetch(st);
			redraw(win);
			return;
		}
		if(in_rect(local, r_open_ns)){
			status_msg = "Opening in Charon: " + st.domain;
			open_in_browser(st.url);
			redraw(win);
			return;
		}
	}
}

handle_wheel(win: ref Window, screen_pt: Point, dir: int)
{
	local := screen_pt.sub(win.image.r.min);
	h := win.image.r.dy();
	if(local.x < split_x){
		list_scroll += dir * 64;
		max_s := len stories * list_row_h - (h - BAR_H - STAT_H);
		if(max_s < 0) max_s = 0;
		if(list_scroll < 0) list_scroll = 0;
		if(list_scroll > max_s) list_scroll = max_s;
	} else {
		doc_scroll += dir * 72;
		if(doc_scroll < 0) doc_scroll = 0;
	}
	redraw(win);
}

handle_key(win: ref Window, k: int)
{
	if(k == 17){	# Ctrl+Q
		win.wmctl("exit");
		exit;
	}

	if(search_focus){
		if(k == Keyboard->Esc){
			search_focus = 0;
			redraw(win);
			return;
		}
		if(k == '\n' || k == '\r'){
			search_focus = 0;
			if(trim_ws(search_text) != "")
				start_feed_fetch(FEED_SEARCH, trim_ws(search_text));
			redraw(win);
			return;
		}
		if(k == 8 || k == 127){
			if(len search_text > 0)
				search_text = search_text[0:len search_text - 1];
			redraw(win);
			return;
		}
		if(k == (Keyboard->APP | 'c') || k == 3){
			wmclient->snarfput(search_text);
			return;
		}
		if(k == (Keyboard->APP | 'v') || k == 22){
			sn := wmclient->snarfget();
			for(i := 0; i < len sn; i++){
				ch := sn[i];
				if(ch == '\n' || ch == '\r') break;
				if(ch >= 32 && ch < 127)
					search_text[len search_text] = ch;
			}
			redraw(win);
			return;
		}
		if(k == 21){	# Ctrl+U
			search_text = "";
			redraw(win);
			return;
		}
		if(k >= 32 && k < 127){
			search_text[len search_text] = k;
			redraw(win);
		}
		return;
	}

	case k {
	'/' =>
		search_focus = 1;
		redraw(win);
	'1' =>
		start_feed_fetch(FEED_TOP, "");
		redraw(win);
	'2' =>
		start_feed_fetch(FEED_NEW, "");
		redraw(win);
	'3' =>
		start_feed_fetch(FEED_ASK, "");
		redraw(win);
	'4' =>
		start_feed_fetch(FEED_SHOW, "");
		redraw(win);
	'r' or 'R' =>
		start_feed_fetch(cur_feed, search_text);
		redraw(win);
	'j' or 'J' or Keyboard->Down =>
		if(sel_idx + 1 < len stories){
			select_story(win, sel_idx + 1);
			ensure_sel_visible(win);
		}
	'k' or 'K' or Keyboard->Up =>
		if(sel_idx > 0){
			select_story(win, sel_idx - 1);
			ensure_sel_visible(win);
		}
	' ' or Keyboard->Pgdown =>
		doc_scroll += 240;
		redraw(win);
	Keyboard->Pgup =>
		doc_scroll -= 240;
		if(doc_scroll < 0) doc_scroll = 0;
		redraw(win);
	'c' or 'C' =>
		if(sel_idx >= 0 && sel_idx < len stories){
			cur_tab = TAB_COMMENTS;
			doc_scroll = 0;
			doc_wrap_w = 0;
			redraw(win);
		}
	'a' or 'A' =>
		if(sel_idx >= 0 && sel_idx < len stories){
			cur_tab = TAB_ARTICLE;
			doc_scroll = 0;
			doc_wrap_w = 0;
			start_article_fetch(stories[sel_idx]);
			redraw(win);
		}
	'o' or 'O' =>
		if(sel_idx >= 0 && sel_idx < len stories && stories[sel_idx].url != ""){
			status_msg = "Opening in Charon: " + stories[sel_idx].domain;
			open_in_browser(stories[sel_idx].url);
			redraw(win);
		}
	}
}

ensure_sel_visible(win: ref Window)
{
	if(win.image == nil || sel_idx < 0)
		return;
	vis_h := win.image.r.dy() - BAR_H - STAT_H;
	top := sel_idx * list_row_h;
	bot := top + list_row_h;
	if(top < list_scroll)
		list_scroll = top;
	else if(bot > list_scroll + vis_h)
		list_scroll = bot - vis_h;
	redraw(win);
}

# --- CLI Self-Test (-t) ---

run_selftest()
{
	# 1. HTML decoding
	d := decode_html("Hello &amp; &lt;world&gt; &#x27;Limbo&#x27;<p>Next para");
	if(d != "Hello & <world> 'Limbo'\n\nNext para"){
		sys->fprint(sys->fildes(2), "FAIL decode_html: got %q\n", d);
		raise "fail:test";
	}

	# 2. URL encoding
	u := url_encode("plan 9 & inferno");
	if(u != "plan%209%20%26%20inferno"){
		sys->fprint(sys->fildes(2), "FAIL url_encode: got %q\n", u);
		raise "fail:test";
	}

	# 2b. Structured Article Reader extraction (<article> targeting, nav stripping, headings/quotes/code/bullets)
	sample := "<html><head><title>T</title><script>var x=1;</script></head><body>" +
		"<nav>Menu Home Login</nav>" +
		"<article><h1>Main Title</h1><!-- hidden comment --><p>First paragraph with enough words to pass the threshold easily and verify clean extraction of body prose.</p>" +
		"<h3>Subheading</h3><blockquote>A notable quote here.</blockquote>" +
		"<pre>  fn main() {\n    print();\n  }</pre>" +
		"<ul><li>Bullet one</li><li>Bullet two</li></ul><hr>" +
		"<p>More body text so the article region exceeds forty words and proves that nav boilerplate is completely dropped from reader output while headings and code blocks are preserved.</p></article>" +
		"<footer>Copyright 2026</footer></body></html>";
	art := extract_article_text(sample);
	if(!str_contains(art, "@M ") || !str_contains(art, "@1 Main Title") || !str_contains(art, "@2 Subheading") ||
	   !str_contains(art, "@Q A notable quote here.") || !str_contains(art, "@C   fn main() {") ||
	   !str_contains(art, "@B Bullet one") || !str_contains(art, "@R") ||
	   str_contains(art, "Menu Home Login") || str_contains(art, "Copyright 2026")){
		sys->fprint(sys->fildes(2), "FAIL extract_article_text:\n%s\n", art);
		raise "fail:test";
	}

	# 3. Live front_page fetch & JSON parse
	(path, err) := fetch_url_to_file("https://hn.algolia.com/api/v1/search?tags=front_page&hitsPerPage=3");
	if(err != nil){
		sys->fprint(sys->fildes(2), "FAIL live feed fetch: %s\n", err);
		raise "fail:test";
	}
	(sts, perr) := parse_feed_file(path);
	sys->remove(path);
	if(perr != nil || len sts == 0){
		sys->fprint(sys->fildes(2), "FAIL parse feed: %s (n=%d)\n", perr, len sts);
		raise "fail:test";
	}

	# 4. Live search fetch
	(spath, serr) := fetch_url_to_file("https://hn.algolia.com/api/v1/search?query=inferno&tags=story&hitsPerPage=2");
	if(serr != nil){
		sys->fprint(sys->fildes(2), "FAIL live search fetch: %s\n", serr);
		raise "fail:test";
	}
	(ssts, sperr) := parse_feed_file(spath);
	sys->remove(spath);
	if(sperr != nil || len ssts == 0){
		sys->fprint(sys->fildes(2), "FAIL parse search: %s (n=%d)\n", sperr, len ssts);
		raise "fail:test";
	}

	sys->print("wm/hn -t: OK (HTML decode, URL encode, live Top feed [%d] & Search [%d] verified)\n", len sts, len ssts);
}
