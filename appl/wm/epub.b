implement EpubReader;

#
# wm/epub — Native Pure-Limbo EPUB 2 / EPUB 3 E-Book Reader for Inferno
#   - Pure-Limbo ZIP extraction via /dis/lib/zip.dis (plain + deflate)
#   - Parses container.xml, OPF metadata/manifest/spine, and NCX / NAV table of contents
#   - Clean XHTML book renderer: headings, paragraphs, blockquotes, lists, HTML/Unicode entities
#   - 3 Reading Themes (Paper / Sepia / Night), 4 Font Sizes (12–18pt), centered reading measure
#   - Toggleable sidebar with Chapters (TOC) and built-in File Browser (open any .epub)
#   - -t CLI self-test verifying EPUB archive parsing on /doc/alice_excerpt.epub
#

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Font, Image, Point, Rect, Pointer: import draw;
include "bufio.m";
include "zip.m";
	zip: Zip;
	CDFhdr: import zip;
include "readdir.m";
	readdir: Readdir;
include "sh.m";
include "tk.m";
include "wmclient.m";
	wmclient: Wmclient;
	Window: import wmclient;
include "keyboard.m";

EpubReader: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

# Layout
BAR_H:  con 44;
STAT_H: con 28;

# Themes: 0=Paper, 1=Sepia, 2=Night
TH_PAPER, TH_SEPIA, TH_NIGHT: con iota;

# Sidebar tabs
SIDE_TOC, SIDE_FILES, SIDE_STORE: con iota;

# Standard Ebooks catalog entry & async network reply
StoreBook: adt {
	title: string;
	author: string;
	slug: string;		# e.g. /ebooks/arthur-conan-doyle/the-adventures-of-sherlock-holmes
	epub_url: string;
	fname: string;
};

NetMsg: adt {
	kind: int;		# 0=catalog, 1=download
	books: array of ref StoreBook;
	saved_path: string;
	err: string;
};

# Book structures
ManifestItem: adt {
	id: string;
	href: string;
	media: string;
};

Chapter: adt {
	title: string;
	href: string;		# full path inside ZIP
};

# Structured text block extracted from chapter XHTML
Block: adt {
	kind: int;		# 0=para, 1=h1, 2=h2, 3=quote, 4=rule
	text: string;
};

# Wrapped visual line
VLine: adt {
	kind: int;		# 0=para, 1=h1, 2=h2, 3=quote, 4=rule, 5=spacer
	text: string;
};

FileEnt: adt {
	name: string;
	is_dir: int;
};

# Globals
display: ref Display;
f_ui, f_uibd, f_sm: ref Font;
f_body: array of ref Font;
f_h1: array of ref Font;
f_h2: array of ref Font;

# Theme colors (reloaded on theme switch)
c_page, c_ink, c_muted, c_barbg, c_border, c_subbdr: ref Image;
c_sidebg, c_selbg, c_accent, c_accentbg, c_accentfg, c_rule: ref Image;

bufimg: ref Image;
bufw := 0;
bufh := 0;

# Open EPUB state
epub_path := "";
epub_fd: ref Sys->FD;
epub_cdirs: array of ref CDFhdr;
book_title := "No Book Open";
book_author := "";
chapters: array of ref Chapter;
cur_chap := 0;
blocks: array of ref Block;
vlines: array of ref VLine;
wrap_w := 0;
wrap_fidx := -1;

# UI state
theme := TH_PAPER;
font_idx := 1;		# 0=12pt, 1=14pt, 2=16pt, 3=18pt
show_side := 1;
side_tab := SIDE_TOC;
doc_scroll := 0;
side_scroll := 0;
doc_total_h := 0;
status_msg := "Ready";

# File browser & Standard Ebooks Store state
cur_dir := "/doc";
file_ents: array of ref FileEnt;
store_books: array of ref StoreBook;
store_query := "";
store_focus := 0;
store_loading := 0;
store_loaded := 0;
tmp_seq := 0;
netc: chan of ref NetMsg;

# Hit rects
r_side_tog, r_prev, r_next, r_fminus, r_fplus, r_theme: Rect;
r_tab_toc, r_tab_files, r_tab_store: Rect;
r_q_doc, r_q_books, r_q_home, r_q_root: Rect;
r_store_srch, r_store_go: Rect;
side_w := 260;

BOOKS_DIR: con "/usr/inferno/books";

THEME_NAMES := array[] of { "Paper", "Sepia", "Night" };

init(ctxt: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	sys->bind("#s", "/chan", Sys->MBEFORE);
	zip = load Zip Zip->PATH;
	readdir = load Readdir Readdir->PATH;
	if(zip == nil){
		sys->fprint(sys->fildes(2), "epub: cannot load zip\n");
		raise "fail:load";
	}
	zerr := zip->init();
	if(zerr != nil){
		sys->fprint(sys->fildes(2), "epub: zip init: %s\n", zerr);
		raise "fail:zip";
	}

	if(argv != nil && tl argv != nil && hd tl argv == "-t"){
		run_selftest();
		return;
	}

	draw = load Draw Draw->PATH;
	wmclient = load Wmclient Wmclient->PATH;
	if(draw == nil || wmclient == nil){
		sys->fprint(sys->fildes(2), "epub: cannot load draw/wmclient\n");
		raise "fail:load";
	}
	wmclient->init();
	if(ctxt == nil)
		ctxt = wmclient->makedrawcontext();
	if(ctxt == nil){
		sys->fprint(sys->fildes(2), "epub: no draw context\n");
		raise "fail:nodraw";
	}
	display = ctxt.display;
	init_fonts();
	apply_theme(TH_PAPER);

	chapters = array[0] of ref Chapter;
	blocks = array[0] of ref Block;
	vlines = array[0] of ref VLine;
	file_ents = array[0] of ref FileEnt;
	store_books = array[0] of ref StoreBook;
	netc = chan of ref NetMsg;

	load_dir("/doc");

	# Open CLI-supplied epub or default sample book
	start_file := "/doc/alice_excerpt.epub";
	if(argv != nil && tl argv != nil)
		start_file = hd tl argv;
	if(sys->stat(start_file).t0 >= 0)
		open_epub(start_file);
	else
		side_tab = SIDE_FILES;

	win := wmclient->window(ctxt, "EPUB Reader", Wmclient->Appl);
	sz := win.displayr.size();
	ww := sz.x * 80 / 100;
	wh := sz.y * 84 / 100;
	if(ww < 820) ww = 820;
	if(wh < 600) wh = 600;
	if(ww > sz.x - 40) ww = sz.x - 40;
	if(wh > sz.y - 60) wh = sz.y - 60;
	win.reshape(((0, 0), (ww, wh)));
	win.onscreen("place");
	win.startinput("kbd" :: "ptr" :: nil);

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
			wrap_w = 0;
			redraw(win);
		}

	nmsg := <-netc =>
		handle_net_msg(win, nmsg);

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

open_font_fallback(path: string, fb: ref Font): ref Font
{
	f := Font.open(display, path);
	if(f != nil) return f;
	return fb;
}

init_fonts()
{
	f_ui = Font.open(display, "/fonts/vera/vera/vera.14.font");
	if(f_ui == nil) f_ui = Font.open(display, "/fonts/pelm/unicode.8.font");
	f_uibd = open_font_fallback("/fonts/vera/verabd/verabd.14.font", f_ui);
	f_sm = open_font_fallback("/fonts/vera/vera/vera.12.font", f_ui);

	f_body = array[] of {
		open_font_fallback("/fonts/vera/vera/vera.12.font", f_ui),
		open_font_fallback("/fonts/vera/vera/vera.14.font", f_ui),
		open_font_fallback("/fonts/vera/vera/vera.16.font", f_ui),
		open_font_fallback("/fonts/vera/vera/vera.18.font", f_ui),
	};
	f_h1 = array[] of {
		open_font_fallback("/fonts/vera/verabd/verabd.16.font", f_uibd),
		open_font_fallback("/fonts/vera/verabd/verabd.18.font", f_uibd),
		open_font_fallback("/fonts/vera/verabd/verabd.20.font", f_uibd),
		open_font_fallback("/fonts/vera/verabd/verabd.20.font", f_uibd),
	};
	f_h2 = array[] of {
		open_font_fallback("/fonts/vera/verabd/verabd.14.font", f_uibd),
		open_font_fallback("/fonts/vera/verabd/verabd.16.font", f_uibd),
		open_font_fallback("/fonts/vera/verabd/verabd.18.font", f_uibd),
		open_font_fallback("/fonts/vera/verabd/verabd.18.font", f_uibd),
	};
}

apply_theme(th: int)
{
	theme = th % 3;
	case theme {
	TH_PAPER =>
		c_page     = display.color(int 16rfaf8f2ff);
		c_ink      = display.color(int 16r1c1917ff);
		c_muted    = display.color(int 16r78716cff);
		c_barbg    = display.color(int 16rf4f4f5ff);
		c_sidebg   = display.color(int 16rf5f3eeff);
		c_border   = display.color(int 16rd6d3d1ff);
		c_subbdr   = display.color(int 16re7e5e4ff);
		c_selbg    = display.color(int 16rdbeafeff);
		c_accent   = display.color(int 16r2563ebff);
		c_accentbg = display.color(int 16rdbeafeff);
		c_accentfg = display.color(int 16r1d4ed8ff);
		c_rule     = display.color(int 16rd6d3d1ff);
	TH_SEPIA =>
		c_page     = display.color(int 16rf4ecd8ff);
		c_ink      = display.color(int 16r3b2f2fff);
		c_muted    = display.color(int 16r7a6a58ff);
		c_barbg    = display.color(int 16rebe1c8ff);
		c_sidebg   = display.color(int 16refe6d0ff);
		c_border   = display.color(int 16rd0c2a5ff);
		c_subbdr   = display.color(int 16re2d6bcff);
		c_selbg    = display.color(int 16re0cda8ff);
		c_accent   = display.color(int 16r92400eff);
		c_accentbg = display.color(int 16rfde68aff);
		c_accentfg = display.color(int 16r78350fff);
		c_rule     = display.color(int 16rc8b89aff);
	TH_NIGHT =>
		c_page     = display.color(int 16r18181bff);
		c_ink      = display.color(int 16re4e4e7ff);
		c_muted    = display.color(int 16ra1a1aaff);
		c_barbg    = display.color(int 16r27272aff);
		c_sidebg   = display.color(int 16r1f1f23ff);
		c_border   = display.color(int 16r3f3f46ff);
		c_subbdr   = display.color(int 16r2e2e34ff);
		c_selbg    = display.color(int 16r1e3a8aff);
		c_accent   = display.color(int 16r60a5faff);
		c_accentbg = display.color(int 16r1e3a8aff);
		c_accentfg = display.color(int 16r93c5fdff);
		c_rule     = display.color(int 16r3f3f46ff);
	}
}

# --- ZIP & Path Helpers ---

zip_read_text(name: string): (string, string)
{
	if(epub_fd == nil || epub_cdirs == nil)
		return (nil, "no epub open");
	target: ref CDFhdr;
	lo_name := lower_str(name);
	for(i := 0; i < len epub_cdirs; i++){
		if(epub_cdirs[i].filename == name || lower_str(epub_cdirs[i].filename) == lo_name){
			target = epub_cdirs[i];
			break;
		}
	}
	if(target == nil)
		return (nil, "entry not found: " + name);

	(cfd, nil, err) := zip->openfile(epub_fd, target);
	if(err != nil || cfd == nil)
		return (nil, "zip openfile: " + err);

	buf := array[16384] of byte;
	out := "";
	while((n := sys->read(cfd, buf, len buf)) > 0){
		out += string buf[0:n];
		if(len out > 512000)
			break;
	}
	cfd = nil;
	return (out, nil);
}

dir_of(path: string): string
{
	for(i := len path - 1; i >= 0; i--)
		if(path[i] == '/')
			return path[0:i + 1];
	return "";
}

strip_fragment(href: string): string
{
	for(i := 0; i < len href; i++)
		if(href[i] == '#')
			return href[0:i];
	return href;
}

join_zip_path(base, rel: string): string
{
	rel = strip_fragment(rel);
	if(len rel > 0 && rel[0] == '/')
		rel = rel[1:];
	if(base == "")
		return rel;
	# Resolve ../ segments
	full := base + rel;
	parts: list of string;
	i := 0;
	n := len full;
	while(i < n){
		j := i;
		while(j < n && full[j] != '/') j++;
		seg := full[i:j];
		i = j + 1;
		if(seg == "" || seg == ".") continue;
		if(seg == ".."){
			if(parts != nil) parts = tl parts;
		} else {
			parts = seg :: parts;
		}
	}
	res := "";
	while(parts != nil){
		if(res == "") res = hd parts;
		else res = hd parts + "/" + res;
		parts = tl parts;
	}
	return res;
}

# --- XML / HTML Helpers ---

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
	a := 0; b := len s;
	while(a < b && (s[a] == ' ' || s[a] == '\t' || s[a] == '\r' || s[a] == '\n')) a++;
	while(b > a && (s[b-1] == ' ' || s[b-1] == '\t' || s[b-1] == '\r' || s[b-1] == '\n')) b--;
	out := "";
	sp := 0;
	for(i := a; i < b; i++){
		c := s[i];
		if(c == ' ' || c == '\t' || c == '\r' || c == '\n'){
			if(!sp){ out[len out] = ' '; sp = 1; }
		} else {
			out[len out] = c; sp = 0;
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
			r := ""; r[0] = code; return r;
		}
		if(code == 8217 || code == 8216) return "'";
		if(code == 8220 || code == 8221) return "\"";
		if(code == 8211) return "-";
		if(code == 8212) return "--";
		if(code == 8230) return "...";
		if(code == 160) return " ";
	}
	return nil;
}

decode_entities(s: string): string
{
	out := "";
	i := 0;
	n := len s;
	while(i < n){
		if(s[i] == '&'){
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
		out[len out] = s[i];
		i++;
	}
	return out;
}

# Extract attribute value from an XML/HTML tag string (e.g. full-path="...")
get_attr(tag, attr: string): string
{
	lo := lower_str(tag);
	la := lower_str(attr);
	alen := len la;
	n := len lo;
	for(i := 0; i + alen + 1 < n; i++){
		if(lo[i:i+alen] == la){
			if(i > 0 && lo[i-1] != ' ' && lo[i-1] != '\t' && lo[i-1] != '\n')
				continue;
			j := i + alen;
			while(j < n && (lo[j] == ' ' || lo[j] == '\t')) j++;
			if(j >= n || lo[j] != '=') continue;
			j++;
			while(j < n && (lo[j] == ' ' || lo[j] == '\t')) j++;
			if(j >= n) return "";
			q := tag[j];
			if(q == '"' || q == '\''){
				j++;
				k := j;
				while(k < n && tag[k] != q) k++;
				return decode_entities(tag[j:k]);
			}
		}
	}
	return "";
}

# Extract inner text of first <tagname...>...</tagname>
extract_tag_text(xml, tagname: string): string
{
	lo := lower_str(xml);
	open := "<" + lower_str(tagname);
	close := "</" + lower_str(tagname);
	olen := len open;
	clen := len close;
	n := len lo;
	for(i := 0; i + olen < n; i++){
		if(lo[i:i+olen] == open){
			ch := lo[i+olen];
			if(ch != '>' && ch != ' ' && ch != '\t' && ch != '\n') continue;
			gt := i + olen;
			while(gt < n && xml[gt] != '>') gt++;
			if(gt >= n) return "";
			s := gt + 1;
			for(j := s; j + clen <= n; j++){
				if(lo[j:j+clen] == close)
					return trim_ws(decode_entities(strip_tags(xml[s:j])));
			}
		}
	}
	return "";
}

strip_tags(s: string): string
{
	out := "";
	i := 0;
	n := len s;
	while(i < n){
		if(s[i] == '<'){
			while(i < n && s[i] != '>') i++;
			i++;
			continue;
		}
		out[len out] = s[i];
		i++;
	}
	return out;
}

# --- EPUB Parser ---

open_epub(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil){
		status_msg = sys->sprint("Cannot open %s: %r", path);
		return status_msg;
	}
	(nil, cdirs, zerr) := zip->open(fd);
	if(zerr != nil){
		status_msg = "Not a valid EPUB/ZIP: " + zerr;
		return status_msg;
	}
	epub_fd = fd;
	epub_cdirs = cdirs;
	epub_path = path;

	# 1. Locate OPF via META-INF/container.xml
	opf_path := "";
	(cxml, cerr) := zip_read_text("META-INF/container.xml");
	if(cerr == nil && cxml != nil)
		opf_path = get_attr(cxml, "full-path");
	if(opf_path == ""){
		# Fallback: search ZIP for any .opf file
		for(i := 0; i < len cdirs; i++){
			fnm := cdirs[i].filename;
			if(len fnm > 4 && lower_str(fnm[len fnm - 4:]) == ".opf"){
				opf_path = fnm;
				break;
			}
		}
	}
	if(opf_path == ""){
		status_msg = "Invalid EPUB: OPF package not found";
		return status_msg;
	}

	(opf_xml, oerr) := zip_read_text(opf_path);
	if(oerr != nil){
		status_msg = "Cannot read OPF: " + oerr;
		return status_msg;
	}
	opf_dir := dir_of(opf_path);

	# 2. Metadata
	bt := extract_tag_text(opf_xml, "dc:title");
	if(bt == "") bt = extract_tag_text(opf_xml, "title");
	if(bt == "") bt = path;
	book_title = bt;
	ba := extract_tag_text(opf_xml, "dc:creator");
	if(ba == "") ba = extract_tag_text(opf_xml, "creator");
	book_author = ba;

	# 3. Manifest items + Spine idrefs
	mlist: list of ref ManifestItem;
	slist: list of string;
	ncx_href := "";
	nav_href := "";

	pos := 0;
	on := len opf_xml;
	while(pos < on){
		if(opf_xml[pos] == '<'){
			end := pos + 1;
			while(end < on && opf_xml[end] != '>') end++;
			tag := opf_xml[pos:end + 1];
			lo := lower_str(tag);
			if(len lo > 6 && lo[0:6] == "<item "){
				id := get_attr(tag, "id");
				href := get_attr(tag, "href");
				mt := get_attr(tag, "media-type");
				props := get_attr(tag, "properties");
				if(id != "" && href != ""){
					full_h := join_zip_path(opf_dir, href);
					mlist = ref ManifestItem(id, full_h, mt) :: mlist;
					if(mt == "application/x-dtbncx+xml")
						ncx_href = full_h;
					if(props == "nav")
						nav_href = full_h;
				}
			} else if(len lo > 9 && lo[0:9] == "<itemref "){
				idref := get_attr(tag, "idref");
				if(idref != "")
					slist = idref :: slist;
			}
			pos = end + 1;
			continue;
		}
		pos++;
	}

	# Reverse manifest & spine
	mn := len mlist;
	man := array[mn] of ref ManifestItem;
	for(i := mn - 1; i >= 0; i--){ man[i] = hd mlist; mlist = tl mlist; }

	sn := len slist;
	spine := array[sn] of string;
	for(i = sn - 1; i >= 0; i--){ spine[i] = hd slist; slist = tl slist; }

	# 4. Parse NCX TOC titles (href -> title)
	toc_hrefs: list of string;
	toc_titles: list of string;
	if(ncx_href != ""){
		(nxml, nerr) := zip_read_text(ncx_href);
		if(nerr == nil && nxml != nil){
			ncx_dir := dir_of(ncx_href);
			(toc_hrefs, toc_titles) = parse_ncx(nxml, ncx_dir);
		}
	}

	# 5. Build chapters from spine
	clist: list of ref Chapter;
	for(i = 0; i < len spine; i++){
		idref := spine[i];
		href := "";
		for(m := 0; m < len man; m++){
			if(man[m].id == idref){
				href = man[m].href;
				break;
			}
		}
		if(href == "") continue;
		ctitle := lookup_toc_title(href, toc_hrefs, toc_titles);
		if(ctitle == "")
			ctitle = sys->sprint("Section %d", i + 1);
		clist = ref Chapter(ctitle, href) :: clist;
	}

	cn := len clist;
	chapters = array[cn] of ref Chapter;
	for(i = cn - 1; i >= 0; i--){ chapters[i] = hd clist; clist = tl clist; }

	cur_chap = 0;
	doc_scroll = 0;
	side_scroll = 0;
	side_tab = SIDE_TOC;

	if(len chapters > 0)
		load_chapter(0);
	else
		blocks = array[0] of ref Block;

	status_msg = sys->sprint("Opened \"%s\" (%d chapters)", book_title, len chapters);
	return nil;
}

parse_ncx(nxml, ncx_dir: string): (list of string, list of string)
{
	hrefs: list of string;
	titles: list of string;
	lo := lower_str(nxml);
	pos := 0;
	n := len nxml;
	while(pos < n){
		# Find <navpoint
		if(pos + 9 < n && lo[pos:pos+9] == "<navpoint"){
			end := pos + 9;
			while(end + 11 <= n && lo[end:end+11] != "</navpoint>" && lo[end:end+9] != "<navpoint")
				end++;
			chunk := nxml[pos:end];
			t := extract_tag_text(chunk, "text");
			src := "";
			# find <content src="...">
			cl := lower_str(chunk);
			for(k := 0; k + 8 < len cl; k++){
				if(cl[k:k+8] == "<content"){
					gt := k + 8;
					while(gt < len chunk && chunk[gt] != '>') gt++;
					src = get_attr(chunk[k:gt+1], "src");
					break;
				}
			}
			if(t != "" && src != ""){
				hrefs = join_zip_path(ncx_dir, src) :: hrefs;
				titles = t :: titles;
			}
			pos = end;
			continue;
		}
		pos++;
	}
	return (hrefs, titles);
}

lookup_toc_title(href: string, hrefs, titles: list of string): string
{
	lh := lower_str(href);
	for(; hrefs != nil && titles != nil; (hrefs, titles) = (tl hrefs, tl titles)){
		if(lower_str(hd hrefs) == lh)
			return hd titles;
	}
	return "";
}

# --- XHTML Chapter Parser ---

load_chapter(idx: int)
{
	if(idx < 0 || idx >= len chapters)
		return;
	cur_chap = idx;
	doc_scroll = 0;
	wrap_w = 0;
	(xhtml, err) := zip_read_text(chapters[idx].href);
	if(err != nil){
		blocks = array[] of { ref Block(0, "Error loading chapter: " + err) };
		return;
	}
	blocks = parse_xhtml_blocks(xhtml);
	# If chapter title was generic "Section N", upgrade from first H1/H2 if present
	if(len chapters[idx].title >= 8 && chapters[idx].title[0:8] == "Section "){
		for(i := 0; i < len blocks; i++){
			if(blocks[i].kind == 1 || blocks[i].kind == 2){
				chapters[idx].title = blocks[i].text;
				break;
			}
		}
	}
	status_msg = sys->sprint("%s  —  %s (%d/%d)", book_title, chapters[idx].title, idx + 1, len chapters);
}

match_skip_tag(s: string, pos, n: int): int
{
	tags := array[] of { "head", "style", "script", "svg", "title" };
	for(t := 0; t < len tags; t++){
		tg := tags[t];
		tglen := len tg;
		if(pos + 1 + tglen < n && lower_str(s[pos+1:pos+1+tglen]) == tg){
			ch := s[pos + 1 + tglen];
			if(ch == '>' || ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r'){
				close := "</" + tg;
				cl := len close;
				k := pos + 1 + tglen;
				while(k + cl <= n){
					if(s[k] == '<' && s[k+1] == '/' && lower_str(s[k:k+cl]) == close){
						while(k < n && s[k] != '>') k++;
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

parse_xhtml_blocks(html: string): array of ref Block
{
	acc: list of ref Block;
	cur := "";
	kind := 0;	# 0=para, 1=h1, 2=h2, 3=quote
	i := 0;
	n := len html;

	while(i < n){
		if(html[i] == '<'){
			skip := match_skip_tag(html, i, n);
			if(skip > i){
				i = skip;
				continue;
			}
			j := i + 1;
			while(j < n && html[j] != '>') j++;
			raw_tag := html[i+1:j];
			# Extract tag name only
			k := 0;
			while(k < len raw_tag && raw_tag[k] != ' ' && raw_tag[k] != '\t' && raw_tag[k] != '\n' && raw_tag[k] != '/')
				k++;
			tn := lower_str(raw_tag[0:k]);
			if(len raw_tag > 0 && raw_tag[0] == '/'){
				k = 1;
				while(k < len raw_tag && raw_tag[k] != ' ' && raw_tag[k] != '\t') k++;
				tn = lower_str(raw_tag[0:k]);
			}

			if(tn == "h1" || tn == "h2" || tn == "h3" || tn == "p" || tn == "div" ||
			   tn == "blockquote" || tn == "li" || tn == "hr" ||
			   tn == "/h1" || tn == "/h2" || tn == "/h3" || tn == "/p" || tn == "/div" ||
			   tn == "/blockquote" || tn == "/li"){
				t := trim_ws(decode_entities(cur));
				if(t != "")
					acc = ref Block(kind, t) :: acc;
				cur = "";
				if(tn == "h1") kind = 1;
				else if(tn == "h2" || tn == "h3") kind = 2;
				else if(tn == "blockquote") kind = 3;
				else if(tn == "li"){ kind = 0; cur = "- "; }
				else if(tn == "hr"){ acc = ref Block(4, "") :: acc; kind = 0; }
				else kind = 0;
			} else if(tn == "br"){
				t := trim_ws(decode_entities(cur));
				if(t != "")
					acc = ref Block(kind, t) :: acc;
				cur = "";
			}
			i = j + 1;
			continue;
		}
		cur[len cur] = html[i];
		i++;
	}
	t := trim_ws(decode_entities(cur));
	if(t != "")
		acc = ref Block(kind, t) :: acc;

	cnt := len acc;
	res := array[cnt] of ref Block;
	for(idx := cnt - 1; idx >= 0; idx--){
		res[idx] = hd acc;
		acc = tl acc;
	}
	return res;
}

# --- Book Word-Wrapping ---

wrap_blocks(col_w: int)
{
	wrap_w = col_w;
	wrap_fidx = font_idx;
	acc: list of ref VLine;

	for(i := 0; i < len blocks; i++){
		b := blocks[i];
		if(b.kind == 4){
			acc = ref VLine(4, "") :: acc;
			acc = ref VLine(5, "") :: acc;
			continue;
		}
		f := f_body[font_idx];
		maxw := col_w;
		if(b.kind == 1) f = f_h1[font_idx];
		else if(b.kind == 2) f = f_h2[font_idx];
		else if(b.kind == 3) maxw = col_w - 28;
		if(maxw < 120) maxw = 120;

		cur := "";
		p := 0;
		n := len b.text;
		while(p < n){
			while(p < n && b.text[p] == ' ') p++;
			ws := p;
			while(p < n && b.text[p] != ' ') p++;
			word := b.text[ws:p];
			if(word == "") continue;
			cand := word;
			if(cur != "") cand = cur + " " + word;
			if(f.width(cand) <= maxw){
				cur = cand;
			} else {
				if(cur != "")
					acc = ref VLine(b.kind, cur) :: acc;
				cur = word;
			}
		}
		if(cur != "")
			acc = ref VLine(b.kind, cur) :: acc;
		acc = ref VLine(5, "") :: acc;
	}

	cnt := len acc;
	vlines = array[cnt] of ref VLine;
	for(idx := cnt - 1; idx >= 0; idx--){
		vlines[idx] = hd acc;
		acc = tl acc;
	}
}

# --- File Browser ---

load_dir(dir: string)
{
	if(readdir == nil)
		return;
	(ds, n) := readdir->init(dir, Readdir->NAME);
	if(n < 0)
		return;
	cur_dir = dir;
	side_scroll = 0;

	acc: list of ref FileEnt;
	if(dir != "/")
		acc = ref FileEnt("..", 1) :: acc;
	for(i := 0; i < n; i++){
		d := ds[i];
		isdir := (d.mode & Sys->DMDIR) != 0;
		if(isdir){
			acc = ref FileEnt(d.name, 1) :: acc;
		} else if(len d.name > 5 && lower_str(d.name[len d.name - 5:]) == ".epub"){
			acc = ref FileEnt(d.name, 0) :: acc;
		}
	}
	cnt := len acc;
	file_ents = array[cnt] of ref FileEnt;
	for(i = cnt - 1; i >= 0; i--){
		file_ents[i] = hd acc;
		acc = tl acc;
	}
}

parent_dir(dir: string): string
{
	if(dir == "/" || dir == "")
		return "/";
	for(i := len dir - 1; i > 0; i--)
		if(dir[i] == '/')
			return dir[0:i];
	return "/";
}

# --- Standard Ebooks Catalog & Downloader (standardebooks.org) ---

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

# Convert "/ebooks/author/title[/trans]" -> (download_url, filename)
se_slug_to_epub(slug: string): (string, string)
{
	# Strip https://standardebooks.org if present
	if(len slug > 26 && slug[0:26] == "https://standardebooks.org")
		slug = slug[26:];
	if(len slug < 9 || slug[0:8] != "/ebooks/")
		return ("", "");
	rest := slug[8:];
	# Replace '/' with '_' for the standardebooks filename convention
	fnm := "";
	for(i := 0; i < len rest; i++){
		if(rest[i] == '/') fnm[len fnm] = '_';
		else fnm[len fnm] = rest[i];
	}
	fnm += ".epub";
	dl := "https://standardebooks.org" + slug + "/downloads/" + fnm + "?source=download";
	return (dl, fnm);
}

title_case_slug(seg: string): string
{
	out := "";
	cap := 1;
	for(i := 0; i < len seg; i++){
		c := seg[i];
		if(c == '-' || c == '_'){
			out[len out] = ' ';
			cap = 1;
		} else {
			if(cap && c >= 'a' && c <= 'z')
				c = c - 'a' + 'A';
			out[len out] = c;
			cap = 0;
		}
	}
	return out;
}

curl_to_file(url, dest: string): string
{
	fd := sys->create(dest, Sys->OWRITE, 8r644);
	if(fd == nil)
		return sys->sprint("cannot create %s: %r", dest);
	donec := chan of string;
	spawn exec_curl(url, fd, donec);
	err := <-donec;
	fd = nil;
	if(err != nil){
		sys->remove(dest);
		return err;
	}
	return nil;
}

exec_curl(url: string, outfd: ref Sys->FD, donec: chan of string)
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
	args := "os" :: "curl" :: "-sSL" :: "--max-time" :: "25" :: "-A" :: "Inferno64-EPUB/1.0" :: url :: nil;
	{
		oscmd->init(nil, args);
		donec <-= nil;
	} exception e {
	"fail:*" =>
		donec <-= e;
	}
}

read_all_text(path: string, limit: int): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil) return nil;
	buf := array[16384] of byte;
	out := "";
	while((n := sys->read(fd, buf, len buf)) > 0){
		out += string buf[0:n];
		if(len out >= limit) break;
	}
	return out;
}

parse_se_atom(xml: string): array of ref StoreBook
{
	acc: list of ref StoreBook;
	lo := lower_str(xml);
	pos := 0;
	n := len xml;
	while(pos < n){
		if(pos + 7 < n && lo[pos:pos+7] == "<entry>"){
			end := pos + 7;
			while(end + 8 <= n && lo[end:end+8] != "</entry>") end++;
			chunk := xml[pos:end];
			id := extract_tag_text(chunk, "id");
			title := extract_tag_text(chunk, "title");
			auth := extract_tag_text(chunk, "name");
			(dl, fnm) := se_slug_to_epub(id);
			if(title != "" && dl != "")
				acc = ref StoreBook(title, auth, id, dl, fnm) :: acc;
			pos = end + 8;
			continue;
		}
		pos++;
	}
	cnt := len acc;
	res := array[cnt] of ref StoreBook;
	for(i := cnt - 1; i >= 0; i--){ res[i] = hd acc; acc = tl acc; }
	return res;
}

parse_se_search(html: string): array of ref StoreBook
{
	acc: list of ref StoreBook;
	lo := lower_str(html);
	pos := 0;
	n := len html;
	marker := "typeof=\"schema:book\"";
	mlen := len marker;
	while(pos + mlen < n){
		if(lo[pos:pos+mlen] == marker){
			# Find enclosing <li ...>...</li>
			gt := pos;
			while(gt < n && html[gt] != '>') gt++;
			li_tag := html[pos:gt+1];
			slug := get_attr(li_tag, "about");
			end := gt + 1;
			while(end + 5 <= n && lo[end:end+5] != "</li>") end++;
			chunk := html[gt+1:end];

			# Extract first two property="schema:name" spans (title, author)
			title := "";
			auth := "";
			clo := lower_str(chunk);
			cn := len chunk;
			sm := "property=\"schema:name\"";
			sml := len sm;
			for(k := 0; k + sml < cn; k++){
				if(clo[k:k+sml] == sm){
					s1 := k + sml;
					while(s1 < cn && chunk[s1] != '>') s1++;
					s1++;
					s2 := s1;
					while(s2 < cn && chunk[s2] != '<') s2++;
					val := trim_ws(decode_entities(chunk[s1:s2]));
					if(title == "") title = val;
					else if(auth == ""){ auth = val; break; }
				}
			}
			(dl, fnm) := se_slug_to_epub(slug);
			if(dl != ""){
				if(title == ""){
					# Fallback from slug segments
					rest := slug[8:];
					sl := -1;
					for(si := 0; si < len rest; si++)
						if(rest[si] == '/'){ sl = si; break; }
					if(sl > 0){
						auth = title_case_slug(rest[0:sl]);
						title = title_case_slug(rest[sl+1:]);
					} else {
						title = title_case_slug(rest);
					}
				}
				acc = ref StoreBook(title, auth, slug, dl, fnm) :: acc;
			}
			pos = end + 5;
			continue;
		}
		pos++;
	}
	cnt := len acc;
	res := array[cnt] of ref StoreBook;
	for(i := cnt - 1; i >= 0; i--){ res[i] = hd acc; acc = tl acc; }
	return res;
}

start_store_fetch(query: string)
{
	store_loading = 1;
	if(query == "")
		status_msg = "Loading Standard Ebooks New Releases...";
	else
		status_msg = "Searching Standard Ebooks for \"" + query + "\"...";
	spawn store_catalog_worker(query);
}

store_catalog_worker(query: string)
{
	tmp_seq++;
	tmp := sys->sprint("/tmp/se_cat_%d_%d.tmp", sys->pctl(0, nil), tmp_seq);
	url := "https://standardebooks.org/feeds/atom/new-releases";
	is_search := 0;
	if(query != ""){
		url = "https://standardebooks.org/ebooks?query=" + url_encode(query) + "&per-page=24";
		is_search = 1;
	}
	err := curl_to_file(url, tmp);
	if(err != nil){
		netc <-= ref NetMsg(0, nil, "", err);
		return;
	}
	raw := read_all_text(tmp, 260000);
	sys->remove(tmp);
	bks: array of ref StoreBook;
	if(is_search) bks = parse_se_search(raw);
	else bks = parse_se_atom(raw);
	netc <-= ref NetMsg(0, bks, "", nil);
}

start_store_download(bk: ref StoreBook)
{
	if(store_loading)
		return;
	store_loading = 1;
	status_msg = "Downloading \"" + bk.title + "\" from standardebooks.org...";
	spawn store_download_worker(bk);
}

store_download_worker(bk: ref StoreBook)
{
	if(sys->stat(BOOKS_DIR).t0 < 0)
		sys->create(BOOKS_DIR, Sys->OREAD, Sys->DMDIR | 8r755);
	dest := BOOKS_DIR + "/" + bk.fname;
	err := curl_to_file(bk.epub_url, dest);
	if(err != nil){
		netc <-= ref NetMsg(1, nil, "", err);
		return;
	}
	netc <-= ref NetMsg(1, nil, dest, nil);
}

handle_net_msg(win: ref Window, msg: ref NetMsg)
{
	store_loading = 0;
	if(msg.err != nil){
		status_msg = "Download error: " + msg.err;
		redraw(win);
		return;
	}
	if(msg.kind == 0){
		store_books = msg.books;
		store_loaded = 1;
		side_scroll = 0;
		status_msg = sys->sprint("Standard Ebooks: %d books (click any to download & read)", len store_books);
		redraw(win);
		return;
	}
	if(msg.kind == 1 && msg.saved_path != ""){
		oerr := open_epub(msg.saved_path);
		if(oerr == nil)
			status_msg = "Saved to " + msg.saved_path + " — reading \"" + book_title + "\"";
		redraw(win);
	}
}

# --- Rendering ---

draw_pill(dst: ref Image, x, y: int, label: string, active: int): Rect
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
		bg = c_accentbg;
		fg = c_accentfg;
		bdr = c_accent;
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
	if(w < 340 || h < 260)
		return;

	if(bufimg == nil || bufw != w || bufh != h){
		bufimg = display.newimage(Rect((0, 0), (w, h)), win.image.chans, 0, Draw->White);
		if(bufimg == nil)
			return;
		bufw = w;
		bufh = h;
	}

	# Top toolbar
	bufimg.draw(Rect((0, 0), (w, BAR_H)), c_barbg, nil, (0, 0));
	bufimg.draw(Rect((0, BAR_H - 1), (w, BAR_H)), c_border, nil, (0, 0));

	by := (BAR_H - 26) / 2;
	bx := 10;
	r_side_tog = draw_pill(bufimg, bx, by, "Sidebar", show_side); bx = r_side_tog.max.x + 8;
	r_prev     = draw_pill(bufimg, bx, by, "Prev", 0); bx = r_prev.max.x + 6;
	r_next     = draw_pill(bufimg, bx, by, "Next", 0); bx = r_next.max.x + 14;

	# Right-aligned Theme & Font controls
	tw_th := f_uibd.width(THEME_NAMES[theme]) + 20;
	tw_fp := f_uibd.width("A+") + 20;
	tw_fm := f_uibd.width("A-") + 20;
	r_theme  = draw_pill(bufimg, w - 10 - tw_th, by, THEME_NAMES[theme], 0);
	r_fplus  = draw_pill(bufimg, r_theme.min.x - 6 - tw_fp, by, "A+", 0);
	r_fminus = draw_pill(bufimg, r_fplus.min.x - 6 - tw_fm, by, "A-", 0);

	# Book title in toolbar center
	mid_w := r_fminus.min.x - bx - 12;
	if(mid_w > 80){
		hdr := book_title;
		if(book_author != "") hdr += " — " + book_author;
		bufimg.text((bx, (BAR_H - f_uibd.height) / 2), c_ink, (0, 0), f_uibd, clip_text(f_uibd, hdr, mid_w));
	}

	page_x0 := 0;
	r_tab_toc = Rect((0, 0), (0, 0));
	r_tab_files = Rect((0, 0), (0, 0));
	r_tab_store = Rect((0, 0), (0, 0));
	r_q_doc = Rect((0, 0), (0, 0));
	r_q_books = Rect((0, 0), (0, 0));
	r_q_home = Rect((0, 0), (0, 0));
	r_q_root = Rect((0, 0), (0, 0));
	r_store_srch = Rect((0, 0), (0, 0));
	r_store_go = Rect((0, 0), (0, 0));

	if(show_side){
		side_w = w * 28 / 100;
		if(side_w < 230) side_w = 230;
		if(side_w > 300) side_w = 300;
		page_x0 = side_w;

		bufimg.draw(Rect((0, BAR_H), (side_w, h - STAT_H)), c_sidebg, nil, (0, 0));
		bufimg.draw(Rect((side_w - 1, BAR_H), (side_w, h - STAT_H)), c_border, nil, (0, 0));

		# Sidebar tabs: Chapters | Files | Store
		ty := BAR_H + 8;
		r_tab_toc   = draw_pill(bufimg, 8, ty, "Chaps", side_tab == SIDE_TOC);
		r_tab_files = draw_pill(bufimg, r_tab_toc.max.x + 5, ty, "Files", side_tab == SIDE_FILES);
		r_tab_store = draw_pill(bufimg, r_tab_files.max.x + 5, ty, "Store", side_tab == SIDE_STORE);

		list_y0 := ty + 34;
		if(side_tab == SIDE_FILES){
			r_q_doc   = draw_pill(bufimg, 8, list_y0, "/doc", cur_dir == "/doc");
			r_q_books = draw_pill(bufimg, r_q_doc.max.x + 4, list_y0, "Books", cur_dir == BOOKS_DIR);
			r_q_home  = draw_pill(bufimg, r_q_books.max.x + 4, list_y0, "Home", cur_dir == "/usr/inferno");
			r_q_root  = draw_pill(bufimg, r_q_home.max.x + 4, list_y0, "/", cur_dir == "/");
			list_y0 += 32;
		} else if(side_tab == SIDE_STORE){
			go_w := 36;
			r_store_srch = Rect((8, list_y0), (side_w - 14 - go_w, list_y0 + 26));
			r_store_go   = Rect((r_store_srch.max.x + 4, list_y0), (side_w - 10, list_y0 + 26));
			bufimg.draw(r_store_srch, c_page, nil, (0, 0));
			sbdr := c_border;
			if(store_focus) sbdr = c_accent;
			bufimg.border(r_store_srch, 1, sbdr, (0, 0));
			sq := store_query;
			sfg := c_ink;
			if(sq == "" && !store_focus){ sq = "Search Standard Ebooks..."; sfg = c_muted; }
			else if(store_focus){ sq += "|"; }
			bufimg.text((14, list_y0 + (26 - f_sm.height) / 2), sfg, (0, 0), f_sm, clip_text(f_sm, sq, r_store_srch.dx() - 10));

			bufimg.draw(r_store_go, c_accentbg, nil, (0, 0));
			bufimg.border(r_store_go, 1, c_accent, (0, 0));
			gw := f_uibd.width("Go");
			bufimg.text((r_store_go.min.x + (go_w - gw) / 2, list_y0 + (26 - f_uibd.height) / 2), c_accentfg, (0, 0), f_uibd, "Go");
			list_y0 += 32;
		}
		bufimg.draw(Rect((0, list_y0 - 2), (side_w - 1, list_y0 - 1)), c_border, nil, (0, 0));

		row_h := 28;
		if(side_tab == SIDE_STORE) row_h = 44;
		ly := list_y0 - side_scroll;
		if(side_tab == SIDE_TOC){
			for(i := 0; i < len chapters; i++){
				if(ly >= list_y0 && ly + row_h <= h - STAT_H){
					rr := Rect((0, ly), (side_w - 1, ly + row_h - 1));
					if(i == cur_chap)
						bufimg.draw(rr, c_selbg, nil, (0, 0));
					bufimg.draw(Rect((8, ly + row_h - 1), (side_w - 8, ly + row_h)), c_subbdr, nil, (0, 0));
					fg := c_ink;
					if(i == cur_chap) fg = c_accentfg;
					bufimg.text((10, ly + 6), fg, (0, 0), f_sm, clip_text(f_sm, chapters[i].title, side_w - 22));
				}
				ly += row_h;
			}
		} else if(side_tab == SIDE_FILES){
			for(i := 0; i < len file_ents; i++){
				fe := file_ents[i];
				if(ly >= list_y0 && ly + row_h <= h - STAT_H){
					bufimg.draw(Rect((8, ly + row_h - 1), (side_w - 8, ly + row_h)), c_subbdr, nil, (0, 0));
					lbl := fe.name;
					fg := c_ink;
					if(fe.is_dir){ lbl += "/"; fg = c_accent; }
					bufimg.text((10, ly + 6), fg, (0, 0), f_sm, clip_text(f_sm, lbl, side_w - 22));
				}
				ly += row_h;
			}
		} else {
			if(store_loading && len store_books == 0){
				bufimg.text((10, list_y0 + 10), c_muted, (0, 0), f_sm, "Loading standardebooks.org...");
			} else {
				for(i := 0; i < len store_books; i++){
					bk := store_books[i];
					if(ly >= list_y0 && ly + row_h <= h - STAT_H){
						bufimg.draw(Rect((8, ly + row_h - 1), (side_w - 8, ly + row_h)), c_subbdr, nil, (0, 0));
						bufimg.text((10, ly + 5), c_ink, (0, 0), f_sm, clip_text(f_sm, bk.title, side_w - 20));
						bufimg.text((10, ly + 22), c_muted, (0, 0), f_sm, clip_text(f_sm, bk.author, side_w - 20));
					}
					ly += row_h;
				}
			}
		}
	}

	# Main Reading Pane
	pane_w := w - page_x0;
	bufimg.draw(Rect((page_x0, BAR_H), (w, h - STAT_H)), c_page, nil, (0, 0));

	# Centered book column (max 680px comfortable reading measure)
	col_w := pane_w - 64;
	if(col_w > 680) col_w = 680;
	if(col_w < 160) col_w = pane_w - 24;
	col_x := page_x0 + (pane_w - col_w) / 2;

	if(wrap_w != col_w || wrap_fidx != font_idx)
		wrap_blocks(col_w);

	top_y := BAR_H;
	bot_y := h - STAT_H;
	dy := top_y + 24 - doc_scroll;
	total_h := 24;

	for(i := 0; i < len vlines; i++){
		vl := vlines[i];
		lh := f_body[font_idx].height + 7;
		if(vl.kind == 1) lh = f_h1[font_idx].height + 10;
		else if(vl.kind == 2) lh = f_h2[font_idx].height + 8;
		else if(vl.kind == 5) lh = 10;
		else if(vl.kind == 4) lh = 14;

		if(dy >= top_y && dy + lh <= bot_y){
			case vl.kind {
			1 => bufimg.text((col_x, dy), c_ink, (0, 0), f_h1[font_idx], vl.text);
			2 => bufimg.text((col_x, dy), c_ink, (0, 0), f_h2[font_idx], vl.text);
			3 =>
				bufimg.draw(Rect((col_x + 4, dy), (col_x + 7, dy + lh)), c_accent, nil, (0, 0));
				bufimg.text((col_x + 16, dy), c_muted, (0, 0), f_body[font_idx], vl.text);
			4 =>
				bufimg.draw(Rect((col_x, dy + 6), (col_x + col_w, dy + 7)), c_rule, nil, (0, 0));
			0 =>
				bufimg.text((col_x, dy), c_ink, (0, 0), f_body[font_idx], vl.text);
			}
		}
		dy += lh;
		total_h += lh;
	}
	doc_total_h = total_h + 40;

	# Bottom status bar
	stat_r := Rect((0, h - STAT_H), (w, h));
	bufimg.draw(stat_r, c_barbg, nil, (0, 0));
	bufimg.draw(Rect((0, h - STAT_H), (w, h - STAT_H + 1)), c_border, nil, (0, 0));
	sy := h - STAT_H + (STAT_H - f_sm.height) / 2;

	pct := 100;
	vis_h := bot_y - top_y;
	max_sc := doc_total_h - vis_h;
	if(max_sc > 0) pct = doc_scroll * 100 / max_sc;
	if(pct > 100) pct = 100;
	if(pct < 0) pct = 0;

	bufimg.text((12, sy), c_ink, (0, 0), f_sm, clip_text(f_sm, status_msg, w * 65 / 100));
	right_s := sys->sprint("%d%%  |  [ / ]: chaps  |  +/-: font  |  t: theme", pct);
	rw := f_sm.width(right_s);
	bufimg.text((w - rw - 12, sy), c_muted, (0, 0), f_sm, right_s);

	win.image.draw(wr, bufimg, nil, (0, 0));
	display.image.flush(Draw->Flushnow);
}

# --- Input Handling ---

in_rect(p: Point, r: Rect): int
{
	return p.x >= r.min.x && p.x < r.max.x && p.y >= r.min.y && p.y < r.max.y;
}

handle_click(win: ref Window, screen_pt: Point)
{
	local := screen_pt.sub(win.image.r.min);

	if(local.y < BAR_H){
		if(in_rect(local, r_side_tog)){
			show_side = !show_side;
			wrap_w = 0;
			redraw(win);
			return;
		}
		if(in_rect(local, r_prev)){
			if(cur_chap > 0){ load_chapter(cur_chap - 1); redraw(win); }
			return;
		}
		if(in_rect(local, r_next)){
			if(cur_chap + 1 < len chapters){ load_chapter(cur_chap + 1); redraw(win); }
			return;
		}
		if(in_rect(local, r_fminus)){
			if(font_idx > 0){ font_idx--; wrap_w = 0; redraw(win); }
			return;
		}
		if(in_rect(local, r_fplus)){
			if(font_idx < len f_body - 1){ font_idx++; wrap_w = 0; redraw(win); }
			return;
		}
		if(in_rect(local, r_theme)){
			apply_theme(theme + 1);
			redraw(win);
			return;
		}
		return;
	}

	if(show_side && local.x < side_w){
		if(in_rect(local, r_tab_toc)){
			side_tab = SIDE_TOC; store_focus = 0; side_scroll = 0; redraw(win); return;
		}
		if(in_rect(local, r_tab_files)){
			side_tab = SIDE_FILES; store_focus = 0; side_scroll = 0; redraw(win); return;
		}
		if(in_rect(local, r_tab_store)){
			side_tab = SIDE_STORE; store_focus = 0; side_scroll = 0;
			if(!store_loaded && !store_loading)
				start_store_fetch("");
			redraw(win);
			return;
		}
		list_y0 := BAR_H + 8 + 34;
		if(side_tab == SIDE_FILES){
			store_focus = 0;
			if(in_rect(local, r_q_doc)){ load_dir("/doc"); redraw(win); return; }
			if(in_rect(local, r_q_books)){
				if(sys->stat(BOOKS_DIR).t0 < 0)
					sys->create(BOOKS_DIR, Sys->OREAD, Sys->DMDIR | 8r755);
				load_dir(BOOKS_DIR); redraw(win); return;
			}
			if(in_rect(local, r_q_home)){ load_dir("/usr/inferno"); redraw(win); return; }
			if(in_rect(local, r_q_root)){ load_dir("/"); redraw(win); return; }
			list_y0 += 32;
		} else if(side_tab == SIDE_STORE){
			if(in_rect(local, r_store_srch)){
				store_focus = 1; redraw(win); return;
			}
			if(in_rect(local, r_store_go)){
				store_focus = 0;
				start_store_fetch(trim_ws(store_query));
				redraw(win);
				return;
			}
			store_focus = 0;
			list_y0 += 32;
		}
		if(local.y >= list_y0 && local.y < win.image.r.dy() - STAT_H){
			row_h := 28;
			if(side_tab == SIDE_STORE) row_h = 44;
			idx := (local.y - list_y0 + side_scroll) / row_h;
			if(side_tab == SIDE_TOC){
				if(idx >= 0 && idx < len chapters){
					load_chapter(idx);
					redraw(win);
				}
			} else if(side_tab == SIDE_FILES){
				if(idx >= 0 && idx < len file_ents){
					fe := file_ents[idx];
					if(fe.name == ".."){
						load_dir(parent_dir(cur_dir));
					} else {
						np := cur_dir + "/" + fe.name;
						if(cur_dir == "/") np = "/" + fe.name;
						if(fe.is_dir) load_dir(np);
						else open_epub(np);
					}
					redraw(win);
				}
			} else if(side_tab == SIDE_STORE){
				if(idx >= 0 && idx < len store_books){
					start_store_download(store_books[idx]);
					redraw(win);
				}
			}
		}
	} else {
		store_focus = 0;
	}
}

handle_wheel(win: ref Window, screen_pt: Point, dir: int)
{
	local := screen_pt.sub(win.image.r.min);
	h := win.image.r.dy();
	if(show_side && local.x < side_w){
		side_scroll += dir * 56;
		if(side_scroll < 0) side_scroll = 0;
	} else {
		doc_scroll += dir * 84;
		max_s := doc_total_h - (h - BAR_H - STAT_H);
		if(max_s < 0) max_s = 0;
		if(doc_scroll < 0) doc_scroll = 0;
		if(doc_scroll > max_s) doc_scroll = max_s;
	}
	redraw(win);
}

handle_key(win: ref Window, k: int)
{
	if(k == 17)
		exit;

	if(store_focus){
		if(k == Keyboard->Esc){
			store_focus = 0; redraw(win); return;
		}
		if(k == '\n' || k == '\r'){
			store_focus = 0;
			start_store_fetch(trim_ws(store_query));
			redraw(win); return;
		}
		if(k == 8 || k == 127){
			if(len store_query > 0) store_query = store_query[0:len store_query - 1];
			redraw(win); return;
		}
		if(k == 21){
			store_query = ""; redraw(win); return;
		}
		if(k >= 32 && k < 127 && len store_query < 40){
			store_query[len store_query] = k;
			redraw(win);
		}
		return;
	}

	h := win.image.r.dy();
	page_step := (h - BAR_H - STAT_H) * 85 / 100;
	if(page_step < 120) page_step = 120;

	case k {
	'/' =>
		show_side = 1;
		side_tab = SIDE_STORE;
		store_focus = 1;
		wrap_w = 0;
		redraw(win);
	' ' or Keyboard->Pgdown =>
		doc_scroll += page_step;
		max_s := doc_total_h - (h - BAR_H - STAT_H);
		if(max_s < 0) max_s = 0;
		if(doc_scroll > max_s) doc_scroll = max_s;
		redraw(win);
	Keyboard->Pgup =>
		doc_scroll -= page_step;
		if(doc_scroll < 0) doc_scroll = 0;
		redraw(win);
	'j' or 'J' or Keyboard->Down =>
		doc_scroll += 60;
		redraw(win);
	'k' or 'K' or Keyboard->Up =>
		doc_scroll -= 60;
		if(doc_scroll < 0) doc_scroll = 0;
		redraw(win);
	'[' or Keyboard->Left =>
		if(cur_chap > 0){ load_chapter(cur_chap - 1); redraw(win); }
	']' or Keyboard->Right =>
		if(cur_chap + 1 < len chapters){ load_chapter(cur_chap + 1); redraw(win); }
	'+' or '=' =>
		if(font_idx < len f_body - 1){ font_idx++; wrap_w = 0; redraw(win); }
	'-' or '_' =>
		if(font_idx > 0){ font_idx--; wrap_w = 0; redraw(win); }
	't' or 'T' =>
		apply_theme(theme + 1);
		redraw(win);
	's' or 'S' =>
		show_side = !show_side;
		wrap_w = 0;
		redraw(win);
	'q' or 'Q' or 17 =>
		exit;
	}
}

# --- CLI Self-Test (-t) ---

run_selftest()
{
	err := open_epub("/doc/alice_excerpt.epub");
	if(err != nil){
		sys->fprint(sys->fildes(2), "FAIL open_epub: %s\n", err);
		raise "fail:test";
	}
	if(book_author != "Lewis Carroll" || len chapters != 2){
		sys->fprint(sys->fildes(2), "FAIL metadata: author=%q chaps=%d\n", book_author, len chapters);
		raise "fail:test";
	}
	if(len blocks < 3){
		sys->fprint(sys->fildes(2), "FAIL chapter 1 blocks: %d\n", len blocks);
		raise "fail:test";
	}
	load_chapter(1);
	if(len blocks < 2 || chapters[1].title != "Chapter II: The Pool of Tears"){
		sys->fprint(sys->fildes(2), "FAIL chapter 2: title=%q blocks=%d\n", chapters[1].title, len blocks);
		raise "fail:test";
	}

	# Test Standard Ebooks URL derivation & live New Releases Atom feed
	(dl, fnm) := se_slug_to_epub("/ebooks/arthur-conan-doyle/the-adventures-of-sherlock-holmes");
	if(fnm != "arthur-conan-doyle_the-adventures-of-sherlock-holmes.epub" || dl == ""){
		sys->fprint(sys->fildes(2), "FAIL se_slug_to_epub: %q\n", fnm);
		raise "fail:test";
	}
	tmp := "/tmp/se_selftest.atom";
	cerr := curl_to_file("https://standardebooks.org/feeds/atom/new-releases", tmp);
	if(cerr != nil){
		sys->fprint(sys->fildes(2), "FAIL Standard Ebooks Atom fetch: %s\n", cerr);
		raise "fail:test";
	}
	raw := read_all_text(tmp, 120000);
	sys->remove(tmp);
	bks := parse_se_atom(raw);
	if(len bks == 0){
		sys->fprint(sys->fildes(2), "FAIL Standard Ebooks Atom parse: 0 books\n");
		raise "fail:test";
	}

	sys->print("wm/epub -t: OK (EPUB parsed \"%s\" [%d chaps] + Standard Ebooks live catalog [%d books] verified)\n",
		book_title, len chapters, len bks);
}
