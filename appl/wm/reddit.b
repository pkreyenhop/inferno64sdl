implement Reddit;

#
# wm/reddit — Native Limbo Reddit Browser, Reader & Search for Inferno
#   - Uses Reddit's official OAuth2 API (https://oauth.reddit.com)
#   - Reads client_id & client_secret from /usr/inferno/lib/reddit_auth
#   - Browse any subreddit (presets: programming, linux, technology, plan9, all, or custom r/...)
#   - Sort by Hot / New / Top, plus full-text Search ('/')
#   - Split-pane UI: Post list on left, Comments / Article Reader on right
#   - Nested comment tree with colored depth bars + one-click "Open in Charon"
#   - -t CLI self-test verifying Listing JSON, nested Comment Tree, HTML decode & URL encode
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
include "encoding.m";
	base64: Encoding;
include "httpget.m";
	httpget: Httpget;

Reddit: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

# Sorts / modes
SORT_HOT, SORT_NEW, SORT_TOP, SORT_SEARCH: con iota;

# Right-pane tabs
TAB_COMMENTS, TAB_ARTICLE: con iota;

# Layout constants
BAR_H:  con 44;
SUB_H:  con 34;
STAT_H: con 28;
HDR_H:  con 82;

# Palette (Reddit orange-red + clean light theme)
C_RDORG:    con int 16rff4500ff;
C_BARBG:    con int 16rf4f4f5ff;
C_SUBBG:    con int 16rfafafaff;
C_BORDER:   con int 16rd4d4d8ff;
C_SUBBDR:   con int 16re4e4e7ff;
C_LISTBG:   con int 16rf8fafcff;
C_WHITE:    con int 16rffffffff;
C_SELBG:    con int 16rffedd5ff;
C_INK:      con int 16r09090bff;
C_BODY:     con int 16r27272aff;
C_MUTED:    con int 16r71717aff;
C_LINK:     con int 16r2563ebff;
C_ACCENTBG: con int 16rdbeafeff;
C_ACCENTFG: con int 16r1d4ed8ff;

DEPTH_COLORS := array[] of {
	int 16rff4500ff,
	int 16r2563ebff,
	int 16r16a34aff,
	int 16r9333eaff,
	int 16rd97706ff,
	int 16r0891b2ff,
};

AUTH_FILE: con "/usr/inferno/lib/reddit_auth";
USER_AGENT: con "Inferno64:wm.reddit:v1.0 (Plan9/Inferno Limbo client)";

# Data models
Post: adt {
	id: string;
	title: string;
	subreddit: string;
	author: string;
	score: int;
	comments: int;
	url: string;
	domain: string;
	permalink: string;
	selftext: string;
	is_self: int;
};

Comment: adt {
	author: string;
	score: int;
	body: string;
	depth: int;
};

DocLine: adt {
	text: string;
	kind: int;	# 0=body, 1=meta/author, 2=subheading, 3=spacer, 4=h1/h2, 5=code, 6=quote, 7=rule, 8=bullet
	depth: int;
};

FetchMsg: adt {
	seq: int;
	kind: int;	# 0=feed, 1=comments, 2=article
	posts: array of ref Post;
	comments: array of ref Comment;
	selftext: string;
	article: string;
	err: string;
};

# Globals
ctxt_g: ref Draw->Context;
display: ref Display;
f_ui, f_uibd, f_sm, f_title, f_h1, f_it, f_mono: ref Font;

c_rdorg, c_barbg, c_subbg, c_border, c_subbdr, c_listbg, c_white, c_selbg, c_codebg: ref Image;
c_ink, c_body, c_muted, c_link, c_accentbg, c_accentfg: ref Image;
c_depths: array of ref Image;

bufimg: ref Image;
bufw := 0;
bufh := 0;

# OAuth state
client_id := "";
client_secret := "";
access_token := "";
token_expiry := 0;

# App state
cur_sub := "programming";
cur_sort := SORT_HOT;
cur_tab := TAB_COMMENTS;
posts: array of ref Post;
sel_idx := -1;
comments: array of ref Comment;
cur_selftext := "";
cur_article := "";
doc_lines: array of ref DocLine;
doc_wrap_w := 0;

list_scroll := 0;
doc_scroll := 0;
list_row_h := 60;

# Text inputs: 0=none, 1=search, 2=subreddit
focus_mode := 0;
search_text := "";
sub_input := "programming";

loading_feed := 0;
loading_detail := 0;
need_auth := 0;
status_msg := "Starting Reddit...";

fetch_seq := 0;
detail_seq := 0;
tmp_counter := 0;
fetchc: chan of ref FetchMsg;

# Hit rects
r_hot, r_new, r_top, r_search, r_refresh: Rect;
r_sub_box: Rect;
r_sub_pills: array of Rect;
SUB_PRESETS := array[] of { "programming", "linux", "technology", "plan9", "all" };
r_tab_cmt, r_tab_art, r_open_ns: Rect;
split_x := 360;

init(ctxt: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
	json = load JSON JSON->PATH;
	if(bufio == nil || json == nil){
		sys->fprint(sys->fildes(2), "reddit: cannot load bufio/json\n");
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
		sys->fprint(sys->fildes(2), "reddit: cannot load draw/wmclient\n");
		raise "fail:load";
	}
	sys->pctl(Sys->NEWPGRP, nil);
	wmclient->init();
	if(ctxt == nil)
		ctxt = wmclient->makedrawcontext();
	if(ctxt == nil){
		sys->fprint(sys->fildes(2), "reddit: no draw context\n");
		raise "fail:nodraw";
	}
	ctxt_g = ctxt;
	display = ctxt.display;
	init_resources();

	win := wmclient->window(ctxt, "Reddit", Wmclient->Appl);
	sz := win.displayr.size();
	ww := sz.x * 84 / 100;
	wh := sz.y * 82 / 100;
	if(ww < 840) ww = 840;
	if(wh < 580) wh = 580;
	if(ww > sz.x - 40) ww = sz.x - 40;
	if(wh > sz.y - 60) wh = sz.y - 60;
	win.reshape(((0, 0), (ww, wh)));
	win.onscreen("place");
	win.startinput("kbd" :: "ptr" :: nil);

	fetchc = chan of ref FetchMsg;
	posts = array[0] of ref Post;
	comments = array[0] of ref Comment;
	doc_lines = array[0] of ref DocLine;
	r_sub_pills = array[len SUB_PRESETS] of Rect;

	load_auth();
	if(client_id == "" || client_secret == ""){
		need_auth = 1;
		status_msg = "Reddit OAuth credentials required — see setup instructions";
	} else {
		start_feed_fetch(cur_sub, SORT_HOT, "");
	}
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
			doc_wrap_w = 0;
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

	c_rdorg    = display.color(C_RDORG);
	c_barbg    = display.color(C_BARBG);
	c_subbg    = display.color(C_SUBBG);
	c_border   = display.color(C_BORDER);
	c_subbdr   = display.color(C_SUBBDR);
	c_listbg   = display.color(C_LISTBG);
	c_white    = display.color(C_WHITE);
	c_selbg    = display.color(C_SELBG);
	c_codebg   = display.color(int 16rF4F4F5FF);
	c_ink      = display.color(C_INK);
	c_body     = display.color(C_BODY);
	c_muted    = display.color(C_MUTED);
	c_link     = display.color(C_LINK);
	c_accentbg = display.color(C_ACCENTBG);
	c_accentfg = display.color(C_ACCENTFG);

	c_depths = array[len DEPTH_COLORS] of ref Image;
	for(i := 0; i < len DEPTH_COLORS; i++)
		c_depths[i] = display.color(DEPTH_COLORS[i]);
}

# --- Auth Configuration ---

load_auth()
{
	client_id = "";
	client_secret = "";
	ib := bufio->open(AUTH_FILE, Bufio->OREAD);
	if(ib == nil)
		return;
	while((line := ib.gets('\n')) != nil){
		line = trim_ws(strip_nl(line));
		if(line == "" || line[0] == '#')
			continue;
		eq := -1;
		for(i := 0; i < len line; i++)
			if(line[i] == '='){
				eq = i;
				break;
			}
		if(eq <= 0) continue;
		k := trim_ws(line[0:eq]);
		v := trim_ws(line[eq+1:]);
		if(k == "client_id") client_id = v;
		else if(k == "client_secret") client_secret = v;
	}
	ib.close();
}

strip_nl(s: string): string
{
	while(len s > 0 && (s[len s - 1] == '\n' || s[len s - 1] == '\r'))
		s = s[0:len s - 1];
	return s;
}

# --- Networking via native Limbo Httpget ($Tls) ---

ensure_httpget(): string
{
	if(httpget == nil){
		httpget = load Httpget Httpget->PATH;
		if(httpget == nil)
			return "cannot load " + Httpget->PATH;
		httpget->init();
	}
	return nil;
}

ensure_oauth_token(): string
{
	now_s := sys->millisec() / 1000;
	if(access_token != "" && now_s < token_expiry - 60)
		return nil;
	if(client_id == "" || client_secret == "")
		return "Missing Reddit OAuth credentials in " + AUTH_FILE;
	if((herr := ensure_httpget()) != nil)
		return herr;
	if(base64 == nil)
		base64 = load Encoding Encoding->BASE64PATH;
	if(base64 == nil)
		return "cannot load base64 encoding module";

	auth_b64 := base64->enc(array of byte (client_id + ":" + client_secret));
	hdrs := ("Authorization", "Basic " + auth_b64) ::
		("User-Agent", USER_AGENT) ::
		("Content-Type", "application/x-www-form-urlencoded") :: nil;
	(resp, err) := httpget->post("https://www.reddit.com/api/v1/access_token", hdrs, array of byte "grant_type=client_credentials", 65536);
	if(err != nil || resp == nil)
		return "OAuth token request failed: " + err;

	tmp_counter++;
	path := sys->sprint("/tmp/rd_tok_%d_%d.tmp", sys->pctl(0, nil), tmp_counter);
	fd := sys->create(path, Sys->OWRITE, 8r600);
	if(fd == nil)
		return "Cannot create OAuth temp file";
	sys->write(fd, resp.body, len resp.body);
	fd = nil;

	ib := bufio->open(path, Bufio->OREAD);
	if(ib == nil){
		sys->remove(path);
		return "Cannot read OAuth token response";
	}
	(jv, jerr) := json->readjson(ib);
	ib.close();
	sys->remove(path);
	if(jerr != nil || jv == nil)
		return "Invalid OAuth JSON response (check client_id/client_secret)";

	tok := jstr(jv, "access_token");
	if(tok == ""){
		e := jstr(jv, "error");
		if(e == "") e = "authentication rejected";
		return "Reddit OAuth error: " + e;
	}
	exp := jint(jv, "expires_in");
	if(exp <= 0) exp = 3600;
	access_token = tok;
	token_expiry = (sys->millisec() / 1000) + exp;
	return nil;
}

fetch_reddit_api(url: string): (string, string)
{
	terr := ensure_oauth_token();
	if(terr != nil)
		return (nil, terr);
	tmp_counter++;
	path := sys->sprint("/tmp/rd_%d_%d.tmp", sys->pctl(0, nil), tmp_counter);
	hdrs := ("Authorization", "bearer " + access_token) :: ("User-Agent", USER_AGENT) :: nil;
	(nil, err) := httpget->get_file(url, path, hdrs, 2 * 1024 * 1024);
	if(err != nil){
		sys->remove(path);
		return (nil, err);
	}
	return (path, nil);
}

fetch_plain_url(url: string): (string, string)
{
	if((herr := ensure_httpget()) != nil)
		return (nil, herr);
	tmp_counter++;
	path := sys->sprint("/tmp/rd_%d_%d.tmp", sys->pctl(0, nil), tmp_counter);
	hdrs := ("Accept", "text/html,application/xhtml+xml,application/json;q=0.9,*/*;q=0.8") :: nil;
	(nil, err) := httpget->get_file(url, path, hdrs, 2 * 1024 * 1024);
	if(err != nil){
		sys->remove(path);
		return (nil, err);
	}
	return (path, nil);
}

# --- URL / String / HTML Helpers ---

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

clean_sub_name(s: string): string
{
	s = trim_ws(s);
	if(len s >= 2 && (s[0] == 'r' || s[0] == 'R') && s[1] == '/')
		s = s[2:];
	if(len s >= 3 && s[0] == '/' && (s[1] == 'r' || s[1] == 'R') && s[2] == '/')
		s = s[3:];
	out := "";
	for(i := 0; i < len s; i++){
		c := s[i];
		if((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
		   (c >= '0' && c <= '9') || c == '_' || c == '+')
			out[len out] = c;
	}
	if(out == "") return "programming";
	return out;
}

extract_domain(url: string): string
{
	if(url == nil || url == "")
		return "reddit.com";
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

jbool(obj: ref JValue, key: string): int
{
	if(obj == nil) return 0;
	v := obj.get(key);
	if(v == nil) return 0;
	pick x := v {
	True => return 1;
	*    => return 0;
	}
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

trim_ws(s: string): string
{
	a := 0;
	b := len s;
	while(a < b && (s[a] == ' ' || s[a] == '\t' || s[a] == '\r'))
		a++;
	while(b > a && (s[b-1] == ' ' || s[b-1] == '\t' || s[b-1] == '\r'))
		b--;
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
			j := i + 1;
			while(j < n && s[j] != '>')
				j++;
			tag := "";
			if(j <= n)
				tag = lower_str(s[i+1:j]);
			if(tag == "p" || tag == "/p" || tag == "br" || tag == "br/" || tag == "br /" ||
			   tag == "/div" || tag == "/li" || tag == "/h1" || tag == "/h2" || tag == "/h3"){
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
				rep := decode_entity(s[i+1:j]);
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
				start := i + ol;
				while(start < n && html[start] != '>')
					start++;
				start++;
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

flush_reader_line(out, cur: string, in_pre, in_h1, in_h2, in_quote, in_li, words, blanks: int): (string, int, int)
{
	if(in_pre){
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

html_to_reader_blocks(src: string, drop_header: int): (string, int)
{
	out := ""; cur := ""; words := 0;
	in_pre := 0; in_quote := 0; in_h1 := 0; in_h2 := 0; in_li := 0; blanks := 0;
	i := 0; n := len src;
	while(i < n){
		c := src[i];
		if(c == '<'){
			if(i + 3 < n && src[i+1] == '!' && src[i+2] == '-' && src[i+3] == '-'){
				k := i + 4;
				while(k + 2 < n && !(src[k] == '-' && src[k+1] == '-' && src[k+2] == '>'))
					k++;
				i = k + 3;
				continue;
			}
			skip := match_skip_block(src, i, n, drop_header);
			if(skip > i){ i = skip; continue; }
			j := i + 1;
			while(j < n && src[j] != '>') j++;
			rawtag := src[i+1:j];
			is_close := 0; t0 := 0;
			if(len rawtag > 0 && rawtag[0] == '/'){ is_close = 1; t0 = 1; }
			while(t0 < len rawtag && (rawtag[t0] == ' ' || rawtag[t0] == '\t')) t0++;
			t1 := t0;
			while(t1 < len rawtag && rawtag[t1] != ' ' && rawtag[t1] != '\t' && rawtag[t1] != '\n' && rawtag[t1] != '\r' && rawtag[t1] != '/')
				t1++;
			tg := lower_str(rawtag[t0:t1]);
			flush := 0; add_blank := 0; emit_rule := 0;
			case tg {
			"h1" or "h2" or "h3" or "h4" or "h5" or "h6" or "pre" or "blockquote" or "ul" or "ol" or "table" =>
				flush = 1; add_blank = 1;
			"li" or "br" or "div" or "tr" or "dt" or "dd" or "figcaption" =>
				flush = 1;
			"p" or "section" or "article" =>
				flush = 1; add_blank = 1;
			"hr" =>
				flush = 1; emit_rule = 1;
			"td" or "th" =>
				if(!is_close && len cur > 0) cur += "  |  ";
			}
			if(flush){
				(out, words, blanks) = flush_reader_line(out, cur, in_pre, in_h1, in_h2, in_quote, in_li, words, blanks);
				cur = "";
			}
			case tg {
			"h1" or "h2" => if(!is_close) in_h1 = 1; else in_h1 = 0;
			"h3" or "h4" or "h5" or "h6" => if(!is_close) in_h2 = 1; else in_h2 = 0;
			"pre" => if(!is_close) in_pre = 1; else in_pre = 0;
			"blockquote" => if(!is_close) in_quote = 1; else in_quote = 0;
			"li" => if(!is_close) in_li = 1; else in_li = 0;
			"p" or "br" => if(in_li) in_li = 0;
			}
			if(emit_rule && len out > 0){ out += "@R\n"; blanks = 0; }
			else if(add_blank && blanks == 0 && len out > 0){ out += "\n"; blanks = 1; }
			i = j + 1;
			continue;
		}
		if(c == '&'){
			j := i + 1;
			while(j < n && j - i < 10 && src[j] != ';' && src[j] != ' ' && src[j] != '<') j++;
			if(j < n && src[j] == ';'){
				rep := decode_entity(src[i+1:j]);
				if(rep != nil){ cur += rep; i = j + 1; continue; }
			}
		}
		if(c == '\n' && in_pre){
			(out, words, blanks) = flush_reader_line(out, cur, 1, 0, 0, 0, 0, words, blanks);
			cur = ""; i++; continue;
		}
		if(c == '\n' || c == '\r' || c == '\t'){
			if(in_pre){ if(c == '\t') cur += "    "; }
			else cur[len cur] = ' ';
			i++; continue;
		}
		cur[len cur] = c;
		i++;
	}
	(out, words, blanks) = flush_reader_line(out, cur, in_pre, in_h1, in_h2, in_quote, in_li, words, blanks);
	return (out, words);
}

extract_article_text(html: string): string
{
	if(html == nil || html == "")
		return "(Empty response)";
	if(len html > 800000) html = html[0:800000];
	out := ""; words := 0;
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
	return sys->sprint("@M ~%d min read  |  %d words\n@R\n", mins, words) + out;
}

# --- Reddit JSON Parsing ---

parse_listing_jv(jv: ref JValue): (array of ref Post, string)
{
	if(jv == nil)
		return (nil, "empty JSON");
	data := jv.get("data");
	if(data == nil){
		msg := jstr(jv, "message");
		if(msg != "")
			return (nil, "Reddit API: " + msg);
		return (nil, "missing data field");
	}
	kids := data.get("children");
	if(kids == nil)
		return (array[0] of ref Post, nil);

	pick ka := kids {
	Array =>
		res := array[len ka.a] of ref Post;
		cnt := 0;
		for(i := 0; i < len ka.a; i++){
			d := ka.a[i].get("data");
			if(d == nil) continue;
			title := jstr(d, "title");
			if(title == "") continue;
			id := jstr(d, "id");
			sub := jstr(d, "subreddit");
			auth := jstr(d, "author");
			sc := jint(d, "score");
			nc := jint(d, "num_comments");
			url := jstr(d, "url");
			dom := jstr(d, "domain");
			if(dom == "") dom = extract_domain(url);
			perm := jstr(d, "permalink");
			stxt := jstr(d, "selftext");
			iss := jbool(d, "is_self");
			res[cnt++] = ref Post(id, title, sub, auth, sc, nc, url, dom, perm, stxt, iss);
		}
		return (res[0:cnt], nil);
	* =>
		return (nil, "unexpected children format");
	}
}

parse_listing_file(path: string): (array of ref Post, string)
{
	ib := bufio->open(path, Bufio->OREAD);
	if(ib == nil)
		return (nil, "cannot open response");
	(jv, err) := json->readjson(ib);
	ib.close();
	if(err != nil || jv == nil)
		return (nil, "JSON parse error: " + err);
	return parse_listing_jv(jv);
}

collect_reddit_comments(listing: ref JValue, depth: int, acc: list of ref Comment, max_n: int): list of ref Comment
{
	if(listing == nil || depth > 8)
		return acc;
	data := listing.get("data");
	if(data == nil)
		return acc;
	kids := data.get("children");
	if(kids == nil)
		return acc;
	pick ka := kids {
	Array =>
		for(i := 0; i < len ka.a; i++){
			if(len acc >= max_n)
				break;
			item := ka.a[i];
			if(jstr(item, "kind") != "t1")
				continue;
			d := item.get("data");
			if(d == nil) continue;
			auth := jstr(d, "author");
			body := jstr(d, "body");
			sc := jint(d, "score");
			if(body != "" && auth != ""){
				acc = ref Comment(auth, sc, body, depth) :: acc;
			}
			rep := d.get("replies");
			if(rep != nil && rep.isobject())
				acc = collect_reddit_comments(rep, depth + 1, acc, max_n);
		}
	}
	return acc;
}

parse_thread_jv(jv: ref JValue): (string, array of ref Comment, string)
{
	if(jv == nil)
		return ("", nil, "empty thread JSON");
	pick arr := jv {
	Array =>
		stxt := "";
		if(len arr.a >= 1){
			(ps, nil) := parse_listing_jv(arr.a[0]);
			if(ps != nil && len ps > 0)
				stxt = ps[0].selftext;
		}
		acc: list of ref Comment;
		if(len arr.a >= 2)
			acc = collect_reddit_comments(arr.a[1], 0, nil, 180);
		n := len acc;
		cmts := array[n] of ref Comment;
		for(i := n - 1; i >= 0; i--){
			cmts[i] = hd acc;
			acc = tl acc;
		}
		return (stxt, cmts, nil);
	* =>
		return ("", nil, "unexpected thread format");
	}
}

parse_thread_file(path: string): (string, array of ref Comment, string)
{
	ib := bufio->open(path, Bufio->OREAD);
	if(ib == nil)
		return ("", nil, "cannot open thread response");
	(jv, err) := json->readjson(ib);
	ib.close();
	if(err != nil || jv == nil)
		return ("", nil, "JSON parse error: " + err);
	return parse_thread_jv(jv);
}

# --- Background Fetch Workers ---

feed_url(sub: string, sort: int, query: string): string
{
	case sort {
	SORT_HOT    => return "https://oauth.reddit.com/r/" + sub + "/hot?limit=25&raw_json=1";
	SORT_NEW    => return "https://oauth.reddit.com/r/" + sub + "/new?limit=25&raw_json=1";
	SORT_TOP    => return "https://oauth.reddit.com/r/" + sub + "/top?t=day&limit=25&raw_json=1";
	SORT_SEARCH => return "https://oauth.reddit.com/search?q=" + url_encode(query) + "&limit=25&raw_json=1";
	*           => return "https://oauth.reddit.com/r/" + sub + "/hot?limit=25&raw_json=1";
	}
}

start_feed_fetch(sub: string, sort: int, query: string)
{
	load_auth();
	if(client_id == "" || client_secret == ""){
		need_auth = 1;
		status_msg = "Add client_id & client_secret to " + AUTH_FILE;
		return;
	}
	need_auth = 0;
	cur_sub = clean_sub_name(sub);
	sub_input = cur_sub;
	cur_sort = sort;
	fetch_seq++;
	seq := fetch_seq;
	loading_feed = 1;
	if(sort == SORT_SEARCH)
		status_msg = "Searching Reddit for \"" + query + "\"...";
	else
		status_msg = "Loading r/" + cur_sub + "...";
	url := feed_url(cur_sub, sort, query);
	spawn feed_worker(seq, url);
}

feed_worker(seq: int, url: string)
{
	(path, err) := fetch_reddit_api(url);
	if(err != nil){
		fetchc <-= ref FetchMsg(seq, 0, nil, nil, "", "", err);
		return;
	}
	(ps, perr) := parse_listing_file(path);
	sys->remove(path);
	fetchc <-= ref FetchMsg(seq, 0, ps, nil, "", "", perr);
}

start_comments_fetch(p: ref Post)
{
	detail_seq++;
	seq := detail_seq;
	loading_detail = 1;
	comments = array[0] of ref Comment;
	cur_selftext = p.selftext;
	doc_scroll = 0;
	doc_wrap_w = 0;
	status_msg = "Loading comments...";
	url := "https://oauth.reddit.com" + p.permalink + "?limit=60&raw_json=1";
	spawn comments_worker(seq, url);
}

comments_worker(seq: int, url: string)
{
	(path, err) := fetch_reddit_api(url);
	if(err != nil){
		fetchc <-= ref FetchMsg(seq, 1, nil, nil, "", "", err);
		return;
	}
	(stxt, cmts, perr) := parse_thread_file(path);
	sys->remove(path);
	fetchc <-= ref FetchMsg(seq, 1, nil, cmts, stxt, "", perr);
}

start_article_fetch(p: ref Post)
{
	detail_seq++;
	seq := detail_seq;
	loading_detail = 1;
	cur_article = "";
	doc_scroll = 0;
	doc_wrap_w = 0;
	if(p.is_self || p.url == ""){
		loading_detail = 0;
		cur_article = p.selftext;
		if(cur_article == "")
			cur_article = "(Self-post — see Comments tab)";
		return;
	}
	status_msg = "Fetching " + p.domain + "...";
	spawn article_worker(seq, p.url);
}

article_worker(seq: int, url: string)
{
	(path, err) := fetch_plain_url(url);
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
			posts = msg.posts;
			list_scroll = 0;
			sel_idx = -1;
			comments = array[0] of ref Comment;
			cur_article = "";
			doc_lines = array[0] of ref DocLine;
			doc_scroll = 0;
			status_msg = sys->sprint("Loaded %d posts from r/%s", len posts, cur_sub);
			if(len posts > 0){
				sel_idx = 0;
				cur_tab = TAB_COMMENTS;
				start_comments_fetch(posts[0]);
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
		if(msg.selftext != "")
			cur_selftext = msg.selftext;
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

# --- Wrapping for Right Pane ---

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
	rmax := maxw;
	if(rmax > 760) rmax = 760;
	i := 0; n := len text;
	while(i < n){
		end := i;
		while(end < n && text[end] != '\n') end++;
		line := text[i:end];
		i = end + 1;
		if(line == ""){ acc = ref DocLine("", 3, 0) :: acc; continue; }
		if(line == "@R"){ acc = ref DocLine("", 7, 0) :: acc; continue; }
		if(len line >= 3 && line[0] == '@' && line[2] == ' '){
			tag := line[1];
			body := line[3:];
			case tag {
			'M' => acc = wrap_paragraph(body, f_sm, rmax, 1, 0, acc);
			'1' => acc = wrap_paragraph(body, f_h1, rmax, 4, 0, acc);
			'2' => acc = wrap_paragraph(body, f_uibd, rmax, 2, 0, acc);
			'Q' => acc = wrap_paragraph(body, f_it, rmax - 24, 6, 0, acc);
			'B' => acc = wrap_paragraph("* " + body, f_ui, rmax - 16, 8, 0, acc);
			'C' =>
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
			* => acc = wrap_paragraph(body, f_ui, rmax, 0, 0, acc);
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
	usable := pane_w - 32;
	if(usable < 120) usable = 120;

	if(need_auth){
		setup :=
			"Reddit requires official OAuth2 credentials to browse, read, and search via oauth.reddit.com.\n\n" +
			"One-time setup (free):\n" +
			"1. Visit https://www.reddit.com/prefs/apps and click 'create another app...'.\n" +
			"2. Choose type 'script', set redirect uri to http://localhost:8080, and create.\n" +
			"3. Save your client_id (under the app name) and secret to /usr/inferno/lib/reddit_auth:\n\n" +
			"    client_id=YOUR_CLIENT_ID\n" +
			"    client_secret=YOUR_CLIENT_SECRET\n\n" +
			"4. Click Refresh (or press R) in wm/reddit to connect immediately.";
		acc = ref DocLine("Reddit OAuth2 Setup", 2, 0) :: acc;
		acc = ref DocLine("", 3, 0) :: acc;
		acc = wrap_paragraph(setup, f_ui, usable, 0, 0, acc);
	} else if(sel_idx < 0 || sel_idx >= len posts){
		doc_lines = array[0] of ref DocLine;
		return;
	} else if(cur_tab == TAB_ARTICLE){
		if(loading_detail)
			acc = ref DocLine("Fetching article...", 1, 0) :: acc;
		else
			acc = wrap_article_blocks(cur_article, usable, acc);
	} else {
		if(cur_selftext != ""){
			acc = ref DocLine("Post Text:", 2, 0) :: acc;
			acc = wrap_paragraph(cur_selftext, f_ui, usable, 0, 0, acc);
			acc = ref DocLine("", 3, 0) :: acc;
		}
		if(loading_detail){
			acc = ref DocLine("Loading comments...", 1, 0) :: acc;
		} else if(len comments == 0){
			acc = ref DocLine("No comments yet.", 1, 0) :: acc;
		} else {
			for(i := 0; i < len comments; i++){
				cm := comments[i];
				indent := cm.depth * 14;
				if(indent > 84) indent = 84;
				hdr := sys->sprint("u/%s  (%d pts)", cm.author, cm.score);
				acc = ref DocLine(hdr, 1, cm.depth) :: acc;
				acc = wrap_paragraph(cm.body, f_ui, usable - indent, 0, cm.depth, acc);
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

draw_pill(dst: ref Image, x, y: int, label: string, active, accent_red: int): Rect
{
	pad := 9;
	tw := f_uibd.width(label);
	h := 24;
	w := tw + pad * 2;
	r := Rect((x, y), (x + w, y + h));
	bg := c_barbg;
	fg := c_ink;
	bdr := c_border;
	if(active){
		if(accent_red){
			bg = c_rdorg;
			fg = c_white;
			bdr = c_rdorg;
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
	if(w < 320 || h < 260)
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

	by := (BAR_H - 24) / 2;
	# [r/] badge
	rr := Rect((10, by), (38, by + 24));
	bufimg.draw(rr, c_rdorg, nil, (0, 0));
	rw0 := f_uibd.width("r/");
	bufimg.text((10 + (28 - rw0) / 2, by + (24 - f_uibd.height) / 2), c_white, (0, 0), f_uibd, "r/");

	bx := 46;
	r_hot = draw_pill(bufimg, bx, by, "Hot", cur_sort == SORT_HOT, 1); bx = r_hot.max.x + 6;
	r_new = draw_pill(bufimg, bx, by, "New", cur_sort == SORT_NEW, 1); bx = r_new.max.x + 6;
	r_top = draw_pill(bufimg, bx, by, "Top", cur_sort == SORT_TOP, 1); bx = r_top.max.x + 12;

	rfw := f_uibd.width("Refresh") + 18;
	r_refresh = draw_pill(bufimg, w - 10 - rfw, by, "Refresh", 0, 0);

	sx1 := bx;
	sx2 := r_refresh.min.x - 10;
	if(sx2 - sx1 < 100) sx2 = sx1 + 100;
	r_search = Rect((sx1, by), (sx2, by + 24));
	bufimg.draw(r_search, c_white, nil, (0, 0));
	sbdr := c_border;
	if(focus_mode == 1) sbdr = c_rdorg;
	bufimg.border(r_search, 1, sbdr, (0, 0));

	stxt := search_text;
	sfg := c_ink;
	if(stxt == "" && focus_mode != 1){
		stxt = "Search Reddit (/)...";
		sfg = c_muted;
	} else if(focus_mode == 1){
		stxt += "|";
	}
	stxt = clip_text(f_ui, stxt, (sx2 - sx1) - 14);
	bufimg.text((sx1 + 8, by + (24 - f_ui.height) / 2), sfg, (0, 0), f_ui, stxt);

	# Subreddit strip
	bufimg.draw(Rect((0, BAR_H), (w, BAR_H + SUB_H)), c_subbg, nil, (0, 0));
	bufimg.draw(Rect((0, BAR_H + SUB_H - 1), (w, BAR_H + SUB_H)), c_border, nil, (0, 0));

	sby := BAR_H + (SUB_H - 24) / 2;
	r_sub_box = Rect((10, sby), (170, sby + 24));
	bufimg.draw(r_sub_box, c_white, nil, (0, 0));
	subbdr := c_border;
	if(focus_mode == 2) subbdr = c_rdorg;
	bufimg.border(r_sub_box, 1, subbdr, (0, 0));
	sd := "r/" + sub_input;
	if(focus_mode == 2) sd += "|";
	bufimg.text((16, sby + (24 - f_ui.height) / 2), c_ink, (0, 0), f_ui, clip_text(f_ui, sd, 146));

	px := 180;
	for(pi := 0; pi < len SUB_PRESETS; pi++){
		lbl := "r/" + SUB_PRESETS[pi];
		if(px + f_uibd.width(lbl) + 24 < w){
			r_sub_pills[pi] = draw_pill(bufimg, px, sby, lbl, cur_sub == SUB_PRESETS[pi] && cur_sort != SORT_SEARCH, 0);
			px = r_sub_pills[pi].max.x + 6;
		} else {
			r_sub_pills[pi] = Rect((0, 0), (0, 0));
		}
	}

	top_body := BAR_H + SUB_H;

	# Left pane: Post list
	bufimg.draw(Rect((0, top_body), (split_x, h - STAT_H)), c_listbg, nil, (0, 0));
	bufimg.draw(Rect((split_x - 1, top_body), (split_x, h - STAT_H)), c_border, nil, (0, 0));

	if(need_auth){
		bufimg.text((14, top_body + 18), c_muted, (0, 0), f_ui, "OAuth credentials needed.");
		bufimg.text((14, top_body + 38), c_muted, (0, 0), f_sm, "See setup guide on the right.");
	} else if(loading_feed && len posts == 0){
		bufimg.text((14, top_body + 18), c_muted, (0, 0), f_ui, "Loading posts...");
	} else {
		ly := top_body - list_scroll;
		for(i := 0; i < len posts; i++){
			if(ly + list_row_h > top_body && ly < h - STAT_H){
				pt := posts[i];
				pr := Rect((0, ly), (split_x - 1, ly + list_row_h));
				if(i == sel_idx)
					bufimg.draw(pr, c_selbg, nil, (0, 0));
				bufimg.draw(Rect((8, ly + list_row_h - 1), (split_x - 8, ly + list_row_h)), c_subbdr, nil, (0, 0));

				tline := sys->sprint("%d. %s", i + 1, pt.title);
				tline = clip_text(f_uibd, tline, split_x - 22);
				if(ly + 8 >= top_body && ly + 8 + f_uibd.height <= h - STAT_H)
					bufimg.text((10, ly + 8), c_ink, (0, 0), f_uibd, tline);

				meta := sys->sprint("r/%s  |  %d pts  |  %d cmts  |  u/%s", pt.subreddit, pt.score, pt.comments, pt.author);
				meta = clip_text(f_sm, meta, split_x - 22);
				if(ly + 34 >= top_body && ly + 34 + f_sm.height <= h - STAT_H)
					bufimg.text((10, ly + 34), c_muted, (0, 0), f_sm, meta);
			}
			ly += list_row_h;
		}
	}

	# Right pane: Header + Comments / Article / Setup guide
	rx0 := split_x;
	rw := w - rx0;
	bufimg.draw(Rect((rx0, top_body), (w, h - STAT_H)), c_white, nil, (0, 0));

	r_tab_cmt = Rect((0, 0), (0, 0));
	r_tab_art = Rect((0, 0), (0, 0));
	r_open_ns = Rect((0, 0), (0, 0));

	doc_top := top_body;
	if(!need_auth && sel_idx >= 0 && sel_idx < len posts){
		pt := posts[sel_idx];
		bufimg.draw(Rect((rx0, top_body), (w, top_body + HDR_H)), c_subbg, nil, (0, 0));
		bufimg.draw(Rect((rx0, top_body + HDR_H - 1), (w, top_body + HDR_H)), c_border, nil, (0, 0));

		ht := clip_text(f_title, pt.title, rw - 28);
		bufimg.text((rx0 + 14, top_body + 8), c_ink, (0, 0), f_title, ht);

		hm := sys->sprint("r/%s  |  u/%s  |  %d pts  |  %s", pt.subreddit, pt.author, pt.score, pt.domain);
		hm = clip_text(f_sm, hm, rw - 28);
		bufimg.text((rx0 + 14, top_body + 30), c_muted, (0, 0), f_sm, hm);

		tby := top_body + 50;
		r_tab_cmt = draw_pill(bufimg, rx0 + 14, tby, sys->sprint("Comments (%d)", pt.comments), cur_tab == TAB_COMMENTS, 0);
		r_tab_art = draw_pill(bufimg, r_tab_cmt.max.x + 8, tby, "Article Reader", cur_tab == TAB_ARTICLE, 0);
		if(pt.url != "")
			r_open_ns = draw_pill(bufimg, r_tab_art.max.x + 8, tby, "Open in Charon", 0, 1);

		doc_top = top_body + HDR_H;
	}

	if(need_auth || (sel_idx >= 0 && sel_idx < len posts)){
		if(doc_wrap_w != rw)
			rebuild_doc_lines(rw);

		bot_y := h - STAT_H;
		line_h := f_ui.height + 6;
		dy := doc_top + 10 - doc_scroll;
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
			if(dy + h_this > doc_top && dy < bot_y){
				indent := dl.depth * 14;
				if(indent > 84) indent = 84;
				lx := rx0 + 14 + indent;

				if(!need_auth && cur_tab == TAB_COMMENTS && dl.kind != 3 && dl.kind != 2){
					dc := c_depths[dl.depth % len c_depths];
					by1 := dy; if(by1 < doc_top) by1 = doc_top;
					by2 := dy + h_this; if(by2 > bot_y) by2 = bot_y;
					bufimg.draw(Rect((lx - 6, by1), (lx - 4, by2)), dc, nil, (0, 0));
				}

				if(dl.kind == 7){
					ry := dy + 6;
					if(ry >= doc_top && ry + 1 <= bot_y)
						bufimg.draw(Rect((rx0 + 14, ry), (rx0 + 14 + code_w, ry + 1)), c_border, nil, (0, 0));
				} else if(dl.kind == 5){
					by1 := dy; if(by1 < doc_top) by1 = doc_top;
					by2 := dy + h_this; if(by2 > bot_y) by2 = bot_y;
					bufimg.draw(Rect((rx0 + 14, by1), (rx0 + 14 + code_w, by2)), c_codebg, nil, (0, 0));
					bufimg.draw(Rect((rx0 + 14, by1), (rx0 + 17, by2)), c_border, nil, (0, 0));
					if(dl.text != "" && dy >= doc_top && dy + f_mono.height <= bot_y)
						bufimg.text((rx0 + 24, dy + 2), c_ink, (0, 0), f_mono, dl.text);
				} else if(dl.kind == 6){
					by1 := dy; if(by1 < doc_top) by1 = doc_top;
					by2 := dy + h_this; if(by2 > bot_y) by2 = bot_y;
					bufimg.draw(Rect((rx0 + 18, by1), (rx0 + 21, by2)), c_rdorg, nil, (0, 0));
					if(dl.text != "" && dy >= doc_top && dy + f_it.height <= bot_y)
						bufimg.text((rx0 + 30, dy), c_muted, (0, 0), f_it, dl.text);
				} else if(dl.text != "" && dy >= doc_top && dy + f_ui.height <= bot_y){
					case dl.kind {
					1 => bufimg.text((lx, dy), c_rdorg, (0, 0), f_sm, dl.text);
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
		bufimg.text((rx0 + 20, top_body + 24), c_muted, (0, 0), f_ui, "Select a post on the left to read.");
	}

	# Bottom status bar
	stat_r := Rect((0, h - STAT_H), (w, h));
	bufimg.draw(stat_r, c_barbg, nil, (0, 0));
	bufimg.draw(Rect((0, h - STAT_H), (w, h - STAT_H + 1)), c_border, nil, (0, 0));
	sy := h - STAT_H + (STAT_H - f_sm.height) / 2;
	bufimg.text((12, sy), c_ink, (0, 0), f_sm, clip_text(f_sm, status_msg, w / 2));

	hint := "/: search  |  g: r/sub  |  1-3: Hot/New/Top  |  J/K: select  |  O: Charon";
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

select_post(win: ref Window, idx: int)
{
	if(idx < 0 || idx >= len posts)
		return;
	sel_idx = idx;
	cur_tab = TAB_COMMENTS;
	start_comments_fetch(posts[idx]);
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

	if(local.y < BAR_H){
		if(in_rect(local, r_search)){
			focus_mode = 1;
			redraw(win);
			return;
		}
		focus_mode = 0;
		if(in_rect(local, r_hot)){
			start_feed_fetch(cur_sub, SORT_HOT, "");
			redraw(win);
			return;
		}
		if(in_rect(local, r_new)){
			start_feed_fetch(cur_sub, SORT_NEW, "");
			redraw(win);
			return;
		}
		if(in_rect(local, r_top)){
			start_feed_fetch(cur_sub, SORT_TOP, "");
			redraw(win);
			return;
		}
		if(in_rect(local, r_refresh)){
			start_feed_fetch(cur_sub, cur_sort, search_text);
			redraw(win);
			return;
		}
		return;
	}

	if(local.y < BAR_H + SUB_H){
		if(in_rect(local, r_sub_box)){
			focus_mode = 2;
			redraw(win);
			return;
		}
		focus_mode = 0;
		for(pi := 0; pi < len SUB_PRESETS; pi++){
			if(in_rect(local, r_sub_pills[pi])){
				start_feed_fetch(SUB_PRESETS[pi], SORT_HOT, "");
				redraw(win);
				return;
			}
		}
		return;
	}

	focus_mode = 0;
	top_body := BAR_H + SUB_H;

	if(local.x < split_x && local.y >= top_body && local.y < win.image.r.dy() - STAT_H){
		idx := (local.y - top_body + list_scroll) / list_row_h;
		if(idx >= 0 && idx < len posts)
			select_post(win, idx);
		return;
	}

	if(!need_auth && sel_idx >= 0 && sel_idx < len posts){
		pt := posts[sel_idx];
		if(in_rect(local, r_tab_cmt)){
			cur_tab = TAB_COMMENTS;
			doc_scroll = 0;
			doc_wrap_w = 0;
			if(len comments == 0 && !loading_detail)
				start_comments_fetch(pt);
			redraw(win);
			return;
		}
		if(in_rect(local, r_tab_art)){
			cur_tab = TAB_ARTICLE;
			doc_scroll = 0;
			doc_wrap_w = 0;
			start_article_fetch(pt);
			redraw(win);
			return;
		}
		if(in_rect(local, r_open_ns)){
			status_msg = "Opening in Charon: " + pt.domain;
			open_in_browser(pt.url);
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
		max_s := len posts * list_row_h - (h - BAR_H - SUB_H - STAT_H);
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

	if(focus_mode == 1){
		if(k == Keyboard->Esc){
			focus_mode = 0;
			redraw(win);
			return;
		}
		if(k == '\n' || k == '\r'){
			focus_mode = 0;
			if(trim_ws(search_text) != "")
				start_feed_fetch(cur_sub, SORT_SEARCH, trim_ws(search_text));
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
		if(k == 21){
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

	if(focus_mode == 2){
		if(k == Keyboard->Esc){
			focus_mode = 0;
			sub_input = cur_sub;
			redraw(win);
			return;
		}
		if(k == '\n' || k == '\r'){
			focus_mode = 0;
			start_feed_fetch(sub_input, SORT_HOT, "");
			redraw(win);
			return;
		}
		if(k == 8 || k == 127){
			if(len sub_input > 0)
				sub_input = sub_input[0:len sub_input - 1];
			redraw(win);
			return;
		}
		if(k == (Keyboard->APP | 'c') || k == 3){
			wmclient->snarfput(sub_input);
			return;
		}
		if(k == (Keyboard->APP | 'v') || k == 22){
			sn := wmclient->snarfget();
			for(i := 0; i < len sn; i++){
				ch := sn[i];
				if(ch == '\n' || ch == '\r') break;
				if(ch >= 32 && ch < 127)
					sub_input[len sub_input] = ch;
			}
			redraw(win);
			return;
		}
		if(k == 21){
			sub_input = "";
			redraw(win);
			return;
		}
		if(k >= 32 && k < 127){
			sub_input[len sub_input] = k;
			redraw(win);
		}
		return;
	}

	case k {
	'/' =>
		focus_mode = 1;
		redraw(win);
	'g' or 'G' =>
		focus_mode = 2;
		redraw(win);
	'1' =>
		start_feed_fetch(cur_sub, SORT_HOT, "");
		redraw(win);
	'2' =>
		start_feed_fetch(cur_sub, SORT_NEW, "");
		redraw(win);
	'3' =>
		start_feed_fetch(cur_sub, SORT_TOP, "");
		redraw(win);
	'r' or 'R' =>
		start_feed_fetch(cur_sub, cur_sort, search_text);
		redraw(win);
	'j' or 'J' or Keyboard->Down =>
		if(sel_idx + 1 < len posts){
			select_post(win, sel_idx + 1);
			ensure_sel_visible(win);
		}
	'k' or 'K' or Keyboard->Up =>
		if(sel_idx > 0){
			select_post(win, sel_idx - 1);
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
		if(sel_idx >= 0 && sel_idx < len posts){
			cur_tab = TAB_COMMENTS;
			doc_scroll = 0;
			doc_wrap_w = 0;
			redraw(win);
		}
	'a' or 'A' =>
		if(sel_idx >= 0 && sel_idx < len posts){
			cur_tab = TAB_ARTICLE;
			doc_scroll = 0;
			doc_wrap_w = 0;
			start_article_fetch(posts[sel_idx]);
			redraw(win);
		}
	'o' or 'O' =>
		if(sel_idx >= 0 && sel_idx < len posts && posts[sel_idx].url != ""){
			status_msg = "Opening in Charon: " + posts[sel_idx].domain;
			open_in_browser(posts[sel_idx].url);
			redraw(win);
		}
	}
}

ensure_sel_visible(win: ref Window)
{
	if(win.image == nil || sel_idx < 0)
		return;
	vis_h := win.image.r.dy() - BAR_H - SUB_H - STAT_H;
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
	# 1. Subreddit normalization & URL encoding
	if(clean_sub_name(" /r/Plan9 ") != "Plan9"){
		sys->fprint(sys->fildes(2), "FAIL clean_sub_name\n");
		raise "fail:test";
	}
	if(url_encode("limbo & 9p") != "limbo%20%26%209p"){
		sys->fprint(sys->fildes(2), "FAIL url_encode\n");
		raise "fail:test";
	}

	# 2. Parse Reddit Listing JSON
	sample_list := "{\"kind\":\"Listing\",\"data\":{\"children\":[{\"kind\":\"t3\",\"data\":{\"id\":\"abc123\",\"title\":\"Inferno 64 on SDL3\",\"subreddit\":\"plan9\",\"author\":\"rob\",\"score\":420,\"num_comments\":17,\"url\":\"https://example.com/inferno\",\"domain\":\"example.com\",\"permalink\":\"/r/plan9/comments/abc123/inferno/\",\"selftext\":\"Hello Inferno\",\"is_self\":false}}]}}";
	p1 := "/tmp/rd_st_list.json";
	fd1 := sys->create(p1, Sys->OWRITE, 8r600);
	sys->write(fd1, array of byte sample_list, len sample_list);
	fd1 = nil;
	(ps, e1) := parse_listing_file(p1);
	sys->remove(p1);
	if(e1 != nil || len ps != 1 || ps[0].title != "Inferno 64 on SDL3" || ps[0].score != 420){
		sys->fprint(sys->fildes(2), "FAIL parse_listing: %s\n", e1);
		raise "fail:test";
	}

	# 3. Parse nested Reddit Comment Thread JSON
	sample_thr := "[{\"kind\":\"Listing\",\"data\":{\"children\":[{\"kind\":\"t3\",\"data\":{\"id\":\"abc123\",\"title\":\"T\",\"subreddit\":\"plan9\",\"author\":\"rob\",\"score\":1,\"num_comments\":2,\"url\":\"\",\"domain\":\"self.plan9\",\"permalink\":\"/r/plan9/comments/abc123/\",\"selftext\":\"Body text\",\"is_self\":true}}]}},{\"kind\":\"Listing\",\"data\":{\"children\":[{\"kind\":\"t1\",\"data\":{\"author\":\"ken\",\"score\":99,\"body\":\"Top comment\",\"replies\":{\"kind\":\"Listing\",\"data\":{\"children\":[{\"kind\":\"t1\",\"data\":{\"author\":\"dmr\",\"score\":50,\"body\":\"Nested reply\",\"replies\":\"\"}}]}}}}]}}]";
	p2 := "/tmp/rd_st_thr.json";
	fd2 := sys->create(p2, Sys->OWRITE, 8r600);
	sys->write(fd2, array of byte sample_thr, len sample_thr);
	fd2 = nil;
	(stxt, cmts, e2) := parse_thread_file(p2);
	sys->remove(p2);
	if(e2 != nil || stxt != "Body text" || len cmts != 2 || cmts[0].depth != 0 || cmts[1].depth != 1 || cmts[1].author != "dmr"){
		sys->fprint(sys->fildes(2), "FAIL parse_thread: %s (n=%d)\n", e2, len cmts);
		raise "fail:test";
	}

	sys->print("wm/reddit -t: OK (Listing JSON, nested comment tree, subreddit & URL encoding verified)\n");
}
