implement HN;

#
# wm/hn — Native Limbo Hacker News Browser, Reader & Search for Inferno
#   - Browse Top, New, Ask HN, and Show HN feeds via Algolia HN API
#   - Live full-text Search across Hacker News (click search bar or press '/')
#   - Split-pane UI: Story list on left, Comments / Article Reader on right
#   - Nested comment tree with colored depth bars & HTML entity decoding
#   - Built-in Article Reader mode + one-click "Open in NetSurf"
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
	kind: int;	# 0=body, 1=meta/author, 2=heading, 3=spacer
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
f_ui, f_uibd, f_sm, f_title: ref Font;

c_hnorg, c_barbg, c_border, c_subbdr, c_cream, c_white, c_selbg: ref Image;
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
		if(ctl == "exit")
			exit;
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

	c_hnorg    = display.color(C_HNORG);
	c_barbg    = display.color(C_BARBG);
	c_border   = display.color(C_BORDER);
	c_subbdr   = display.color(C_SUBBDR);
	c_cream    = display.color(C_CREAM);
	c_white    = display.color(C_WHITE);
	c_selbg    = display.color(C_SELBG);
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

# --- Networking (via /dis/os.dis + curl) ---

fetch_url_to_file(url: string): (string, string)
{
	tmp_counter++;
	path := sys->sprint("/tmp/hn_%d_%d.tmp", sys->pctl(0, nil), tmp_counter);
	fd := sys->create(path, Sys->OWRITE, 8r600);
	if(fd == nil)
		return (nil, sys->sprint("cannot create %s: %r", path));

	donec := chan of string;
	spawn run_curl(url, fd, donec);
	err := <-donec;
	fd = nil;
	if(err != nil){
		sys->remove(path);
		return (nil, err);
	}
	return (path, nil);
}

run_curl(url: string, outfd: ref Sys->FD, donec: chan of string)
{
	sys->pctl(Sys->FORKFD, nil);
	sys->dup(outfd.fd, 1);
	nullfd := sys->open("/dev/null", Sys->OWRITE);
	if(nullfd != nil)
		sys->dup(nullfd.fd, 2);

	oscmd := load Command "/dis/os.dis";
	if(oscmd == nil){
		donec <-= "cannot load /dis/os.dis";
		return;
	}
	args := "os" :: "curl" :: "-sSL" :: "--max-time" :: "15" :: "-A" :: "Inferno-HN/1.0" :: url :: nil;
	{
		oscmd->init(nil, args);
		donec <-= nil;
	} exception e {
	"fail:*" =>
		donec <-= e;
	}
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

# Strip <script>, <style>, <nav>, <head> blocks and convert HTML webpage to readable plain text
extract_article_text(html: string): string
{
	if(html == nil || html == "")
		return "(Empty response)";
	# First pass: drop script/style/head/noscript/svg blocks
	clean := "";
	i := 0;
	n := len html;
	if(n > 180000) n = 180000;	# cap huge pages for speed
	while(i < n){
		if(html[i] == '<'){
			skip := match_skip_block(html, i, n);
			if(skip > i){
				i = skip;
				continue;
			}
		}
		clean[len clean] = html[i];
		i++;
	}
	raw := decode_html(clean);

	# Collapse excessive blank lines & trim leading/trailing spaces per line
	out := "";
	blanks := 0;
	pos := 0;
	rn := len raw;
	while(pos < rn){
		end := pos;
		while(end < rn && raw[end] != '\n')
			end++;
		line := trim_ws(raw[pos:end]);
		pos = end + 1;
		if(line == ""){
			blanks++;
			if(blanks <= 1 && len out > 0)
				out += "\n";
		} else {
			blanks = 0;
			out += line + "\n";
		}
	}
	if(out == "")
		return "(Could not extract readable text — try opening in NetSurf)";
	return out;
}

match_skip_block(s: string, pos, n: int): int
{
	tags := array[] of { "script", "style", "head", "noscript", "svg" };
	for(t := 0; t < len tags; t++){
		tg := tags[t];
		tglen := len tg;
		if(pos + 1 + tglen < n && lower_str(s[pos+1:pos+1+tglen]) == tg){
			ch := s[pos + 1 + tglen];
			if(ch == '>' || ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r'){
				# Find closing </tag>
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
			acc = wrap_paragraph(cur_article, f_ui, usable, 0, 0, acc);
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
			r_open_ns = draw_pill(bufimg, r_tab_art.max.x + 8, tby, "Open in NetSurf", 0, 1);

		# Rebuild wrapped lines if width changed or invalidated
		if(doc_wrap_w != rw)
			rebuild_doc_lines(rw);

		# Draw document lines
		top_y := BAR_H + HDR_H;
		bot_y := h - STAT_H;
		line_h := f_ui.height + 5;
		dy := top_y + 10 - doc_scroll;

		for(i := 0; i < len doc_lines; i++){
			dl := doc_lines[i];
			h_this := line_h;
			if(dl.kind == 3) h_this = 8;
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

				if(dl.text != "" && dy >= top_y && dy + f_ui.height <= bot_y){
					case dl.kind {
					1 => bufimg.text((lx, dy), c_hnorg, (0, 0), f_sm, dl.text);
					2 => bufimg.text((lx, dy), c_ink, (0, 0), f_uibd, dl.text);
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

	hint := "/: search  |  1-4: feeds  |  J/K: select  |  C: comments  |  A: article  |  O: NetSurf";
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

open_in_netsurf(url: string)
{
	if(url == "")
		return;
	spawn launch_netsurf(url);
}

launch_netsurf(url: string)
{
	ns := load Command "/dis/wm/netsurf.dis";
	if(ns != nil)
		ns->init(ctxt_g, "wm/netsurf" :: url :: nil);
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
			status_msg = "Opening in NetSurf: " + st.domain;
			open_in_netsurf(st.url);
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
	if(k == 17)	# Ctrl+Q
		exit;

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
			status_msg = "Opening in NetSurf: " + stories[sel_idx].domain;
			open_in_netsurf(stories[sel_idx].url);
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
