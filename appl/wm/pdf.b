implement Pdf;

#
# wm/pdf — Native Pure-Limbo PDF Reader for Inferno
#   - Full PDF object/dict/array/stream parser with /FlateDecode (Filter->INFLATEPATH)
#   - Recursive /Pages -> /Kids tree with inherited /MediaBox and /Resources
#   - Content stream interpreter: q/Q/cm graphics stack, BT/ET/Tf/Tm/Td/TD/T*/TL/Tj/TJ,
#     g/G/rg/RG colors, and m/l/re/h/S/s/f/F/B/n vector paths
#   - Neutral Modern Light UI: toggleable /doc file sidebar, page nav, zoom,
#     mouse-wheel & scrollbar scrolling, keyboard shortcuts, and -t CLI self-test
#

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Font, Image, Point, Rect, Pointer: import draw;
include "tk.m";
include "wmclient.m";
	wmclient: Wmclient;
	Window: import wmclient;
include "keyboard.m";
include "readdir.m";
	readdir: Readdir;
include "filter.m";
	inflate: Filter;
	Rq: import inflate;

Pdf: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

# Layout constants
SIDEBAR_W: con 228;
BAR_H:     con 42;
STAT_H:    con 28;
SB_W:      con 14;
SIDE_ROW:  con 26;
PAGE_PAD:  con 24;

# Palette (Neutral Modern Light)
C_DESK:     con int 16rd4d4d8ff;
C_PAPER:    con int 16rffffffff;
C_SHADOW:   con int 16ra1a1aaff;
C_BARBG:    con int 16rf4f4f5ff;
C_SIDEBG:   con int 16rf4f4f5ff;
C_BORDER:   con int 16rd4d4d8ff;
C_SUBBDR:   con int 16re4e4e7ff;
C_INK:      con int 16r09090bff;
C_MUTED:    con int 16r71717aff;
C_ACCENT:   con int 16r2563ebff;
C_ACCENTBG: con int 16rdbeafeff;
C_ACCENTFG: con int 16r1d4ed8ff;
C_SBTK:     con int 16re4e4e7ff;
C_SBTH:     con int 16ra1a1aaff;

# Font styles
FS_REG, FS_BOLD, FS_ITAL, FS_MONO: con iota;

# Document kinds
DOC_PDF, DOC_MD, DOC_TXT, DOC_MAN, DOC_CODE: con iota;

# Rich text line kinds (for MD, TXT, MAN)
DL_TEXT, DL_H1, DL_H2, DL_H3, DL_CODE, DL_HR, DL_QUOTE: con iota;

DocSpan: adt {
	text: string;
	style: int;
	col: int;
};

DocLine: adt {
	kind: int;
	indent: int;
	fsize: real;
	spans: array of ref DocSpan;
};

# PDF object representation
PdfObj: adt {
	num: int;
	dict: string;
	stream_off: int;	# -1 if no stream
	stream_len: int;
};

FontMap: adt {
	key: string;	# e.g. "R10", "F1"
	style: int;
};

PageInfo: adt {
	objnum: int;
	mbx0, mby0, mbx1, mby1: real;
	contents: array of int;	# stream object numbers
	fonts: array of ref FontMap;
};

PdfDoc: adt {
	kind: int;
	path: string;
	name: string;
	data: array of byte;
	objs: array of ref PdfObj;
	pages: array of ref PageInfo;
	tpages: array of array of ref DocLine;
};

DirEntry: adt {
	name: string;
	path: string;
	isdir: int;
	dkind: int;	# DOC_PDF, DOC_MD, DOC_TXT, DOC_MAN
};

# 2D affine matrix [a b c d e f] -> x' = a*x + c*y + e, y' = b*x + d*y + f
Mat: adt {
	a, b, c, d, e, f: real;
};

GState: adt {
	ctm: ref Mat;
	fill_col: int;
	stroke_col: int;
};

# Content stream token
CTok: adt {
	kind: int;	# 0=op, 1=num, 2=str, 3=name, 4=arr_start, 5=arr_end
	s: string;
	v: real;
};

# Global GUI state
display: ref Display;
f_ui, f_uibd: ref Font;
font_sizes := array[] of {10, 12, 14, 16, 18, 20, 24};
font_cache: array of array of ref Font;	# [style][size_idx]

c_desk, c_paper, c_shadow, c_barbg, c_sidebg, c_border, c_subbdr: ref Image;
c_ink, c_muted, c_accent, c_accentbg, c_accentfg, c_sbtk, c_sbth: ref Image;

bufimg: ref Image;
bufw := 0;
bufh := 0;

pageimg: ref Image;
page_rendered := -1;
page_rendered_zoom := -1;
page_w := 0;
page_h := 0;

# Document & navigation state
curdir := "/doc";
entries: array of ref DirEntry;
side_top := 0;
show_side := 1;

doc: ref PdfDoc;
cur_page := 0;
zoom_pct := 150;	# default 150% for comfortable HiDPI reading
scroll_x := 0;
scroll_y := 0;
status_msg := "Ready";
last_text_count := 0;
prev_ty := -9999;
prev_tx := -9999;
prev_tend := -9999;
prev_th := 0;

# Hit rects
r_btn_side, r_btn_prev, r_btn_next, r_btn_first, r_btn_last, r_btn_zout, r_btn_zin, r_btn_fit, r_btn_quit: Rect;
r_q_doc, r_q_man, r_q_appl, r_q_root: Rect;
drag_mode := 0;	# 0=none, 1=vscroll, 2=pan
pan_sx := 0;
pan_sy := 0;
pan_ox := 0;
pan_oy := 0;

init(ctxt: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	sys->pctl(Sys->NEWPGRP, nil);
	draw = load Draw Draw->PATH;
	readdir = load Readdir Readdir->PATH;
	inflate = load Filter Filter->INFLATEPATH;

	if(inflate == nil){
		sys->fprint(sys->fildes(2), "pdf: cannot load %s: %r\n", Filter->INFLATEPATH);
		raise "fail:inflate";
	}
	inflate->init();

	# Parse CLI flags (-t self-test)
	selftest := 0;
	startarg := "";
	if(argv != nil){
		for(al := tl argv; al != nil; al = tl al){
			a := hd al;
			if(a == "-t")
				selftest = 1;
			else
				startarg = a;
		}
	}

	if(selftest){
		if(startarg == "")
			startarg = "/doc/styx.pdf";
		run_selftest(startarg);
		return;
	}

	wmclient = load Wmclient Wmclient->PATH;
	if(draw == nil || wmclient == nil || readdir == nil){
		sys->fprint(sys->fildes(2), "pdf: cannot load GUI modules\n");
		raise "fail:load";
	}
	wmclient->init();
	if(ctxt == nil)
		ctxt = wmclient->makedrawcontext();
	if(ctxt == nil){
		sys->fprint(sys->fildes(2), "pdf: no draw context\n");
		raise "fail:nodraw";
	}
	display = ctxt.display;
	init_resources();

	win := wmclient->window(ctxt, "Document Viewer", Wmclient->Appl);
	sz := win.displayr.size();
	ww := sz.x * 74 / 100;
	wh := sz.y * 84 / 100;
	if(ww < 840) ww = 840;
	if(wh < 600) wh = 600;
	if(ww > sz.x - 40) ww = sz.x - 40;
	if(wh > sz.y - 80) wh = sz.y - 80;
	win.reshape(((0, 0), (ww, wh)));
	win.onscreen("place");
	win.startinput("kbd" :: "ptr" :: nil);

	startfile := "";
	if(startarg != ""){
		(ok, d) := sys->stat(startarg);
		if(ok >= 0){
			if((d.mode & Sys->DMDIR) != 0)
				curdir = cleanpath(startarg);
			else {
				startfile = cleanpath(startarg);
				curdir = dirname(startfile);
			}
		}
	}
	load_dir(curdir);
	if(startfile != "")
		open_doc(startfile);
	else if(curdir == "/doc" && sys->stat("/doc/styx.pdf").t0 >= 0)
		open_doc("/doc/styx.pdf");
	else {
		for(i := 0; i < len entries; i++){
			if(!entries[i].isdir){
				open_doc(entries[i].path);
				break;
			}
		}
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
		if(win.image != nil && (win.image != oldimg || win.image.r.dx() != bufw || win.image.r.dy() != bufh))
			redraw(win);

	p := <-win.ctxt.ptr =>
		if(win.pointer(*p))
			break;
		if(win.image == nil)
			break;
		if(p.buttons != 0 && prev_b == p.buttons){
		DrainP:
			for(;;){
				alt {
				p2 := <-win.ctxt.ptr =>
					if(p2.buttons == p.buttons)
						p = p2;
					else {
						handle_ptr(win, p, prev_b);
						prev_b = p.buttons;
						p = p2;
						break DrainP;
					}
				* =>
					break DrainP;
				}
			}
		}
		handle_ptr(win, p, prev_b);
		prev_b = p.buttons;

	k := <-win.ctxt.kbd =>
		handle_key(win, k);
	}
}

run_selftest(path: string)
{
	(d, err) := load_doc(path);
	if(err != nil){
		sys->fprint(sys->fildes(2), "pdf -t %s: FAIL: %s\n", path, err);
		raise "fail:pdf";
	}
	if(d.kind == DOC_PDF){
		tot_ops := 0;
		for(i := 0; i < len d.pages; i++){
			raw := get_page_stream(d, d.pages[i]);
			toks := tokenize_content(raw);
			tot_ops += len toks;
		}
		sys->print("pdf -t %s: OK [PDF] (%d objs, %d pages, %d content tokens)\n",
			path, len d.objs, len d.pages, tot_ops);
	} else {
		tot_lines := 0;
		for(i := 0; i < len d.tpages; i++)
			tot_lines += len d.tpages[i];
		kname := "TXT";
		if(d.kind == DOC_MD) kname = "MD";
		else if(d.kind == DOC_MAN) kname = "MAN";
		else if(d.kind == DOC_CODE) kname = "CODE";
		sys->print("pdf -t %s: OK [%s] (%d pages, %d lines)\n",
			path, kname, len d.tpages, tot_lines);
	}
}

init_resources()
{
	f_ui = Font.open(display, "/fonts/vera/vera/vera.14.font");
	if(f_ui == nil)
		f_ui = Font.open(display, "/fonts/pelm/unicode.8.font");
	f_uibd = Font.open(display, "/fonts/vera/verabd/verabd.14.font");
	if(f_uibd == nil)
		f_uibd = f_ui;

	font_cache = array[4] of array of ref Font;
	for(st := 0; st < 4; st++)
		font_cache[st] = array[len font_sizes] of ref Font;

	c_desk     = display.color(C_DESK);
	c_paper    = display.color(C_PAPER);
	c_shadow   = display.color(C_SHADOW);
	c_barbg    = display.color(C_BARBG);
	c_sidebg   = display.color(C_SIDEBG);
	c_border   = display.color(C_BORDER);
	c_subbdr   = display.color(C_SUBBDR);
	c_ink      = display.color(C_INK);
	c_muted    = display.color(C_MUTED);
	c_accent   = display.color(C_ACCENT);
	c_accentbg = display.color(C_ACCENTBG);
	c_accentfg = display.color(C_ACCENTFG);
	c_sbtk     = display.color(C_SBTK);
	c_sbth     = display.color(C_SBTH);
}

get_font(style: int, pxsize: real): ref Font
{
	if(style < 0 || style >= 4)
		style = FS_REG;
	# Pick closest available Vera size
	best := 0;
	bestd := 9999.0;
	for(i := 0; i < len font_sizes; i++){
		diff := real font_sizes[i] - pxsize;
		if(diff < 0.0) diff = -diff;
		if(diff < bestd){
			bestd = diff;
			best = i;
		}
	}
	if(font_cache[style][best] != nil)
		return font_cache[style][best];

	sz := font_sizes[best];
	fam := "vera";
	case style {
	FS_BOLD => fam = "verabd";
	FS_ITAL => fam = "verait";
	FS_MONO => fam = "veramono";
	}
	p := sys->sprint("/fonts/vera/%s/%s.%d.font", fam, fam, sz);
	f := Font.open(display, p);
	if(f == nil && sz > 20)
		f = Font.open(display, sys->sprint("/fonts/vera/%s/%s.20.font", fam, fam));
	if(f == nil)
		f = Font.open(display, sys->sprint("/fonts/vera/vera/vera.%d.font", sz));
	if(f == nil)
		f = f_ui;
	font_cache[style][best] = f;
	return f;
}

# --- Path & Directory Helpers ---

cleanpath(p: string): string
{
	if(p == nil || p == "")
		return "/";
	while(len p > 1 && p[len p - 1] == '/')
		p = p[0:len p - 1];
	return p;
}

dirname(p: string): string
{
	p = cleanpath(p);
	for(i := len p - 1; i >= 0; i--){
		if(p[i] == '/'){
			if(i == 0) return "/";
			return p[0:i];
		}
	}
	return ".";
}

basename(p: string): string
{
	p = cleanpath(p);
	for(i := len p - 1; i >= 0; i--)
		if(p[i] == '/')
			return p[i+1:];
	return p;
}

joinpath(d, name: string): string
{
	if(d == "/")
		return "/" + name;
	return d + "/" + name;
}

tolower_ch(c: int): int
{
	if(c >= 'A' && c <= 'Z')
		return c + 32;
	return c;
}

has_suffix_ci(s, suf: string): int
{
	if(len s < len suf)
		return 0;
	off := len s - len suf;
	for(i := 0; i < len suf; i++)
		if(tolower_ch(s[off + i]) != tolower_ch(suf[i]))
			return 0;
	return 1;
}

contains_ci(s, sub: string): int
{
	if(len sub == 0)
		return 1;
	if(len s < len sub)
		return 0;
	for(i := 0; i <= len s - len sub; i++){
		ok := 1;
		for(j := 0; j < len sub; j++){
			if(tolower_ch(s[i + j]) != tolower_ch(sub[j])){
				ok = 0;
				break;
			}
		}
		if(ok)
			return 1;
	}
	return 0;
}

is_man_path(p: string): int
{
	if(len p >= 5 && p[0:5] == "/man/")
		return 1;
	if(len p >= 3 && p[len p - 2] == '.' && p[len p - 1] >= '1' && p[len p - 1] <= '9')
		return 1;
	return 0;
}

is_mkfile_name(nm: string): int
{
	if(nm == "mkfile" || nm == "mkconfig")
		return 1;
	if(len nm >= 7 && nm[0:7] == "mkfile-")
		return 1;
	return 0;
}

is_code_file(nm: string): int
{
	return has_suffix_ci(nm, ".b") || has_suffix_ci(nm, ".m") || is_mkfile_name(nm);
}

is_readable_doc(dir, nm: string): int
{
	if(has_suffix_ci(nm, ".pdf")) return DOC_PDF;
	if(has_suffix_ci(nm, ".md") || has_suffix_ci(nm, ".markdown")) return DOC_MD;
	if(is_code_file(nm)) return DOC_CODE;
	if(has_suffix_ci(nm, ".txt") || nm == "README" || nm == "NOTICE" || nm == "LICENSE" || nm == "CHANGES")
		return DOC_TXT;
	p := joinpath(dir, nm);
	if(is_man_path(p) && nm != "INDEX")
		return DOC_MAN;
	return -1;
}

load_dir(dir: string)
{
	dir = cleanpath(dir);
	(dirs, n) := readdir->init(dir, Readdir->NAME | Readdir->COMPACT);
	if(n < 0){
		entries = array[0] of ref DirEntry;
		return;
	}
	curdir = dir;
	side_top = 0;

	dlist: list of ref DirEntry;
	flist: list of ref DirEntry;
	for(i := 0; i < n; i++){
		nm := dirs[i].name;
		if(len nm == 0 || nm[0] == '.')
			continue;
		if((dirs[i].mode & Sys->DMDIR) != 0)
			dlist = ref DirEntry(nm, joinpath(dir, nm), 1, -1) :: dlist;
		else {
			dk := is_readable_doc(dir, nm);
			if(dk >= 0)
				flist = ref DirEntry(nm, joinpath(dir, nm), 0, dk) :: flist;
		}
	}
	dlist = rev_entries(dlist);
	flist = rev_entries(flist);

	cnt := len dlist + len flist;
	if(dir != "/")
		cnt++;
	entries = array[cnt] of ref DirEntry;
	k := 0;
	if(dir != "/")
		entries[k++] = ref DirEntry("..", dirname(dir), 1, -1);
	for(; dlist != nil; dlist = tl dlist)
		entries[k++] = hd dlist;
	for(; flist != nil; flist = tl flist)
		entries[k++] = hd flist;
}

rev_entries(l: list of ref DirEntry): list of ref DirEntry
{
	r: list of ref DirEntry;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

# --- PDF Parser ---

is_ws(c: int): int
{
	return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == 12 || c == 0;
}

is_delim(c: int): int
{
	return is_ws(c) || c == '(' || c == ')' || c == '<' || c == '>' ||
	       c == '[' || c == ']' || c == '{' || c == '}' || c == '/' || c == '%';
}

is_digit(c: int): int
{
	return c >= '0' && c <= '9';
}

match_bytes(data: array of byte, pos: int, s: string): int
{
	if(pos + len s > len data)
		return 0;
	for(i := 0; i < len s; i++)
		if(int data[pos + i] != s[i])
			return 0;
	return 1;
}

find_bytes(data: array of byte, start: int, s: string): int
{
	n := len data;
	m := len s;
	if(m == 0 || start + m > n)
		return -1;
	b0 := byte s[0];
	for(i := start; i <= n - m; i++){
		if(data[i] == b0 && match_bytes(data, i, s))
			return i;
	}
	return -1;
}

read_all_file(path: string): (array of byte, string)
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return (nil, sys->sprint("cannot open %s: %r", path));
	(ok, st) := sys->fstat(fd);
	if(ok < 0)
		return (nil, sys->sprint("cannot stat %s: %r", path));
	sz := int st.length;
	if(sz <= 0 || sz > 32 * 1024 * 1024)
		return (nil, "unsupported file size");
	buf := array[sz] of byte;
	got := 0;
	while(got < sz){
		n := sys->read(fd, buf[got:], sz - got);
		if(n <= 0)
			break;
		got += n;
	}
	if(got < sz)
		buf = buf[0:got];
	return (buf, nil);
}

doc_page_count(d: ref PdfDoc): int
{
	if(d == nil)
		return 0;
	if(d.kind == DOC_PDF)
		return len d.pages;
	return len d.tpages;
}

open_doc(path: string)
{
	(d, err) := load_doc(path);
	if(err != nil){
		status_msg = "Error: " + err;
		return;
	}
	doc = d;
	cur_page = 0;
	scroll_x = 0;
	scroll_y = 0;
	page_rendered = -1;
	pageimg = nil;
	status_msg = sys->sprint("Loaded %s (%d pages)", d.name, doc_page_count(d));
}

load_doc(path: string): (ref PdfDoc, string)
{
	(data, err) := read_all_file(path);
	if(err != nil)
		return (nil, err);
	if(len data >= 5 && match_bytes(data, 0, "%PDF-"))
		return load_pdf_bytes(path, data);

	txt := string data;
	nm := basename(path);
	kind := DOC_TXT;
	if(has_suffix_ci(nm, ".md") || has_suffix_ci(nm, ".markdown"))
		kind = DOC_MD;
	else if(is_code_file(nm))
		kind = DOC_CODE;
	else if(is_man_path(path) || (len txt >= 3 && (txt[0:3] == ".TH" || txt[0:3] == ".SH")))
		kind = DOC_MAN;

	lines: array of ref DocLine;
	case kind {
	DOC_MD   => lines = parse_markdown(txt);
	DOC_MAN  => lines = parse_man(txt);
	DOC_CODE => lines = parse_code(txt, has_suffix_ci(nm, ".b") || has_suffix_ci(nm, ".m"));
	*        => lines = parse_plaintext(txt);
	}
	tpages := paginate_lines(lines);
	d := ref PdfDoc(kind, path, basename(path), data, array[0] of ref PdfObj, array[0] of ref PageInfo, tpages);
	return (d, nil);
}

# --- Plain Text, Markdown & Man Page Parsers ---

split_raw_lines(txt: string): array of string
{
	ll: list of string;
	n := len txt;
	s := 0;
	for(i := 0; i <= n; i++){
		if(i == n || txt[i] == '\n'){
			e := i;
			if(e > s && txt[e - 1] == '\r')
				e--;
			ll = txt[s:e] :: ll;
			s = i + 1;
		}
	}
	cnt := len ll;
	out := array[cnt] of string;
	for(k := cnt - 1; k >= 0; k--){
		out[k] = hd ll;
		ll = tl ll;
	}
	return out;
}

expand_tabs(s: string): string
{
	out := "";
	col := 0;
	for(i := 0; i < len s; i++){
		if(s[i] == '\t'){
			sp := 4 - (col % 4);
			for(k := 0; k < sp; k++)
				out[len out] = ' ';
			col += sp;
		} else {
			out[len out] = s[i];
			col++;
		}
	}
	return out;
}

trim_str(s: string): string
{
	a := 0;
	b := len s;
	while(a < b && (s[a] == ' ' || s[a] == '\t')) a++;
	while(b > a && (s[b - 1] == ' ' || s[b - 1] == '\t')) b--;
	return s[a:b];
}

wrap_plain(s: string, maxc: int): list of string
{
	if(len s <= maxc)
		return s :: nil;
	res: list of string;
	while(len s > maxc){
		cut := maxc;
		while(cut > maxc / 2 && s[cut] != ' ')
			cut--;
		if(s[cut] != ' ')
			cut = maxc;
		res = s[0:cut] :: res;
		while(cut < len s && s[cut] == ' ')
			cut++;
		s = s[cut:];
	}
	if(len s > 0)
		res = s :: res;
	# Reverse
	out: list of string;
	for(; res != nil; res = tl res)
		out = hd res :: out;
	return out;
}

parse_plaintext(txt: string): array of ref DocLine
{
	raw := split_raw_lines(txt);
	dl: list of ref DocLine;
	for(i := 0; i < len raw; i++){
		ln := expand_tabs(raw[i]);
		wl := wrap_plain(ln, 82);
		for(; wl != nil; wl = tl wl){
			sp := array[1] of { ref DocSpan(hd wl, FS_MONO, C_INK) };
			dl = ref DocLine(DL_TEXT, 0, 10.5, sp) :: dl;
		}
	}
	return rev_doclines(dl);
}

# --- Limbo (.b/.m) & mkfile Syntax Highlighter ---

lkw_list := array[] of {
	"adt", "alt", "array", "break", "case", "chan", "con", "continue",
	"cyclic", "do", "else", "exception", "exit", "fixed", "fn", "for",
	"hd", "if", "implement", "import", "in", "include", "iota", "len",
	"list", "load", "module", "nil", "of", "or", "pick", "raise",
	"raises", "ref", "return", "self", "spawn", "tagof", "tl", "to",
	"type", "while"
};

ltype_list := array[] of {
	"big", "byte", "int", "real", "string"
};

is_cid_start(c: int): int
{
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_';
}

is_cid_char(c: int): int
{
	return is_cid_start(c) || (c >= '0' && c <= '9');
}

is_lkw(w: string): int
{
	for(i := 0; i < len lkw_list; i++)
		if(lkw_list[i] == w) return 1;
	return 0;
}

is_ltype(w: string): int
{
	for(i := 0; i < len ltype_list; i++)
		if(ltype_list[i] == w) return 1;
	return 0;
}

highlight_limbo_line(lno_str, ln: string): array of ref DocSpan
{
	sl: list of ref DocSpan;
	sl = ref DocSpan(lno_str, FS_MONO, C_MUTED) :: sl;
	n := len ln;
	i := 0;
	while(i < n){
		c := ln[i];
		if(c == ' '){
			j := i + 1;
			while(j < n && ln[j] == ' ') j++;
			sl = ref DocSpan(ln[i:j], FS_MONO, C_INK) :: sl;
			i = j;
			continue;
		}
		if(c == '#'){
			sl = ref DocSpan(ln[i:], FS_MONO, int 16r64748bff) :: sl;
			break;
		}
		if(c == '"' || c == '\''){
			q := c;
			j := i + 1;
			while(j < n){
				if(ln[j] == '\\' && j + 1 < n) j += 2;
				else if(ln[j] == q){ j++; break; }
				else j++;
			}
			sl = ref DocSpan(ln[i:j], FS_MONO, int 16r15803dff) :: sl;
			i = j;
			continue;
		}
		if(is_digit(c)){
			j := i + 1;
			while(j < n && (is_cid_char(ln[j]) || ln[j] == '.')) j++;
			sl = ref DocSpan(ln[i:j], FS_MONO, int 16rb45309ff) :: sl;
			i = j;
			continue;
		}
		if(is_cid_start(c)){
			j := i + 1;
			while(j < n && is_cid_char(ln[j])) j++;
			w := ln[i:j];
			col := C_INK;
			if(is_lkw(w)) col = int 16r7c3aedff;
			else if(is_ltype(w)) col = int 16r0d9488ff;
			else if(c >= 'A' && c <= 'Z') col = int 16r1d4ed8ff;
			sl = ref DocSpan(w, FS_MONO, col) :: sl;
			i = j;
			continue;
		}
		j := i + 1;
		while(j < n && ln[j] != ' ' && ln[j] != '#' && ln[j] != '"' && ln[j] != '\'' && !is_cid_start(ln[j]) && !is_digit(ln[j]))
			j++;
		sl = ref DocSpan(ln[i:j], FS_MONO, int 16r475569ff) :: sl;
		i = j;
	}
	return rev_spans(sl);
}

highlight_mkfile_line(lno_str, ln: string): array of ref DocSpan
{
	sl: list of ref DocSpan;
	sl = ref DocSpan(lno_str, FS_MONO, C_MUTED) :: sl;
	n := len ln;
	# Comment line
	tr := trim_str(ln);
	if(len tr > 0 && tr[0] == '#'){
		sl = ref DocSpan(ln, FS_MONO, int 16r64748bff) :: sl;
		return rev_spans(sl);
	}
	# Include <...>
	if(len tr > 0 && tr[0] == '<'){
		sl = ref DocSpan(ln, FS_MONO, int 16r7c3aedff) :: sl;
		return rev_spans(sl);
	}
	# Highlight target: or VAR= on non-indented lines, plus $VAR and # comments
	i := 0;
	if(n > 0 && ln[0] != ' ' && ln[0] != '\t'){
		for(k := 0; k < n; k++){
			if(ln[k] == ':'){
				sl = ref DocSpan(ln[0:k+1], FS_MONO, int 16r1d4ed8ff) :: sl;
				i = k + 1;
				break;
			}
			if(ln[k] == '='){
				sl = ref DocSpan(ln[0:k+1], FS_MONO, int 16r7c3aedff) :: sl;
				i = k + 1;
				break;
			}
			if(ln[k] == '#')
				break;
		}
	}
	while(i < n){
		if(ln[i] == '#'){
			sl = ref DocSpan(ln[i:], FS_MONO, int 16r64748bff) :: sl;
			break;
		}
		if(ln[i] == '$'){
			j := i + 1;
			if(j < n && ln[j] == '{'){
				while(j < n && ln[j] != '}') j++;
				if(j < n) j++;
			} else {
				while(j < n && is_cid_char(ln[j])) j++;
			}
			sl = ref DocSpan(ln[i:j], FS_MONO, int 16r0d9488ff) :: sl;
			i = j;
			continue;
		}
		j := i + 1;
		while(j < n && ln[j] != '#' && ln[j] != '$') j++;
		sl = ref DocSpan(ln[i:j], FS_MONO, C_INK) :: sl;
		i = j;
	}
	return rev_spans(sl);
}

parse_code(txt: string, is_limbo: int): array of ref DocLine
{
	raw := split_raw_lines(txt);
	dl: list of ref DocLine;
	for(i := 0; i < len raw; i++){
		ln := expand_tabs(raw[i]);
		if(len ln > 76)
			ln = ln[0:76];
		lno := sys->sprint("%4d  ", i + 1);
		sp: array of ref DocSpan;
		if(is_limbo)
			sp = highlight_limbo_line(lno, ln);
		else
			sp = highlight_mkfile_line(lno, ln);
		dl = ref DocLine(DL_TEXT, 0, 10.0, sp) :: dl;
	}
	return rev_doclines(dl);
}

# Parse inline Markdown (**bold**, *italic*, `code`, [text](url)) into DocSpans
parse_md_inline(s: string, base_style, base_col: int): array of ref DocSpan
{
	sl: list of ref DocSpan;
	cur := "";
	n := len s;
	i := 0;
	while(i < n){
		# Bold **...**
		if(i + 1 < n && s[i] == '*' && s[i+1] == '*'){
			j := i + 2;
			while(j + 1 < n && !(s[j] == '*' && s[j+1] == '*')) j++;
			if(j + 1 < n){
				if(len cur > 0){ sl = ref DocSpan(cur, base_style, base_col) :: sl; cur = ""; }
				sl = ref DocSpan(s[i+2:j], FS_BOLD, base_col) :: sl;
				i = j + 2;
				continue;
			}
		}
		# Inline code `...`
		if(s[i] == '`'){
			j := i + 1;
			while(j < n && s[j] != '`') j++;
			if(j < n){
				if(len cur > 0){ sl = ref DocSpan(cur, base_style, base_col) :: sl; cur = ""; }
				sl = ref DocSpan(s[i+1:j], FS_MONO, C_ACCENTFG) :: sl;
				i = j + 1;
				continue;
			}
		}
		# Link [text](url)
		if(s[i] == '['){
			j := i + 1;
			while(j < n && s[j] != ']') j++;
			if(j + 1 < n && s[j+1] == '('){
				k := j + 2;
				while(k < n && s[k] != ')') k++;
				if(k < n){
					if(len cur > 0){ sl = ref DocSpan(cur, base_style, base_col) :: sl; cur = ""; }
					sl = ref DocSpan(s[i+1:j], base_style, C_ACCENT) :: sl;
					i = k + 1;
					continue;
				}
			}
		}
		# Italic *...*
		if(s[i] == '*' && (i + 1 < n && s[i+1] != ' ')){
			j := i + 1;
			while(j < n && s[j] != '*') j++;
			if(j < n){
				if(len cur > 0){ sl = ref DocSpan(cur, base_style, base_col) :: sl; cur = ""; }
				sl = ref DocSpan(s[i+1:j], FS_ITAL, base_col) :: sl;
				i = j + 1;
				continue;
			}
		}
		cur[len cur] = s[i++];
	}
	if(len cur > 0)
		sl = ref DocSpan(cur, base_style, base_col) :: sl;
	cnt := len sl;
	out := array[cnt] of ref DocSpan;
	for(k := cnt - 1; k >= 0; k--){
		out[k] = hd sl;
		sl = tl sl;
	}
	return out;
}

wrap_spans(spans: array of ref DocSpan, kind, indent: int, fsize: real, maxc: int, acc: list of ref DocLine): list of ref DocLine
{
	if(len spans == 0)
		return ref DocLine(kind, indent, fsize, array[0] of ref DocSpan) :: acc;

	cur_spans: list of ref DocSpan;
	cur_len := 0;

	for(i := 0; i < len spans; i++){
		sp := spans[i];
		# Split span into words preserving spaces
		t := sp.text;
		p := 0;
		while(p < len t){
			q := p;
			while(q < len t && t[q] != ' ') q++;
			while(q < len t && t[q] == ' ') q++;
			word := t[p:q];
			if(cur_len > 0 && cur_len + len word > maxc){
				acc = ref DocLine(kind, indent, fsize, rev_spans(cur_spans)) :: acc;
				cur_spans = nil;
				cur_len = 0;
			}
			cur_spans = ref DocSpan(word, sp.style, sp.col) :: cur_spans;
			cur_len += len word;
			p = q;
		}
	}
	if(cur_spans != nil)
		acc = ref DocLine(kind, indent, fsize, rev_spans(cur_spans)) :: acc;
	return acc;
}

rev_spans(l: list of ref DocSpan): array of ref DocSpan
{
	cnt := len l;
	out := array[cnt] of ref DocSpan;
	for(i := cnt - 1; i >= 0; i--){
		out[i] = hd l;
		l = tl l;
	}
	return out;
}

rev_doclines(l: list of ref DocLine): array of ref DocLine
{
	cnt := len l;
	out := array[cnt] of ref DocLine;
	for(i := cnt - 1; i >= 0; i--){
		out[i] = hd l;
		l = tl l;
	}
	return out;
}

parse_markdown(txt: string): array of ref DocLine
{
	raw := split_raw_lines(txt);
	dl: list of ref DocLine;
	incode := 0;
	for(i := 0; i < len raw; i++){
		ln := raw[i];
		tr := trim_str(ln);
		if(len tr >= 3 && tr[0:3] == "```"){
			incode = !incode;
			if(!incode)
				dl = ref DocLine(DL_TEXT, 0, 6.0, array[0] of ref DocSpan) :: dl;
			continue;
		}
		if(incode){
			wl := wrap_plain(expand_tabs(ln), 78);
			for(; wl != nil; wl = tl wl){
				sp := array[1] of { ref DocSpan(hd wl, FS_MONO, C_INK) };
				dl = ref DocLine(DL_CODE, 12, 10.0, sp) :: dl;
			}
			continue;
		}
		if(len tr == 0){
			dl = ref DocLine(DL_TEXT, 0, 8.0, array[0] of ref DocSpan) :: dl;
			continue;
		}
		# Horizontal rule
		if(tr == "---" || tr == "***" || tr == "___"){
			dl = ref DocLine(DL_HR, 0, 10.0, array[0] of ref DocSpan) :: dl;
			continue;
		}
		# Headings
		if(len tr >= 2 && tr[0:2] == "# "){
			dl = ref DocLine(DL_TEXT, 0, 6.0, array[0] of ref DocSpan) :: dl;
			sp := parse_md_inline(trim_str(tr[2:]), FS_BOLD, C_INK);
			dl = wrap_spans(sp, DL_H1, 0, 17.0, 48, dl);
			continue;
		}
		if(len tr >= 3 && tr[0:3] == "## "){
			dl = ref DocLine(DL_TEXT, 0, 6.0, array[0] of ref DocSpan) :: dl;
			sp := parse_md_inline(trim_str(tr[3:]), FS_BOLD, C_INK);
			dl = wrap_spans(sp, DL_H2, 0, 14.0, 58, dl);
			continue;
		}
		if(len tr >= 4 && tr[0:4] == "### "){
			dl = ref DocLine(DL_TEXT, 0, 4.0, array[0] of ref DocSpan) :: dl;
			sp := parse_md_inline(trim_str(tr[4:]), FS_BOLD, C_INK);
			dl = wrap_spans(sp, DL_H3, 0, 12.0, 68, dl);
			continue;
		}
		# Blockquote
		if(tr[0] == '>'){
			body := trim_str(tr[1:]);
			sp := parse_md_inline(body, FS_ITAL, C_MUTED);
			dl = wrap_spans(sp, DL_QUOTE, 18, 10.5, 72, dl);
			continue;
		}
		# Table line (monospace)
		if(tr[0] == '|'){
			wl := wrap_plain(tr, 80);
			for(; wl != nil; wl = tl wl){
				sp := array[1] of { ref DocSpan(hd wl, FS_MONO, C_INK) };
				dl = ref DocLine(DL_CODE, 4, 9.5, sp) :: dl;
			}
			continue;
		}
		# Bullet list
		if(len tr >= 2 && (tr[0] == '-' || tr[0] == '*') && tr[1] == ' '){
			sp := parse_md_inline("•  " + trim_str(tr[2:]), FS_REG, C_INK);
			dl = wrap_spans(sp, DL_TEXT, 16, 11.0, 74, dl);
			continue;
		}
		# Normal paragraph line
		sp := parse_md_inline(tr, FS_REG, C_INK);
		dl = wrap_spans(sp, DL_TEXT, 0, 11.0, 78, dl);
	}
	return rev_doclines(dl);
}

# --- Inferno Manual Page (troff) Parser ---

clean_troff(s: string): string
{
	out := "";
	n := len s;
	i := 0;
	while(i < n){
		if(s[i] == '\\' && i + 1 < n){
			c := s[i+1];
			if(c == '-' || c == '\\' || c == ' '){
				out[len out] = c;
				i += 2;
				continue;
			}
			if(c == '&' || c == '|'){
				i += 2;
				continue;
			}
			if(c == 'f' && i + 2 < n){
				i += 3;
				continue;
			}
			if(c == '(' && i + 3 < n){
				tok := s[i+2:i+4];
				if(tok == "em") out += "--";
				else if(tok == "en") out += "-";
				else if(tok == "bu") out += "•";
				else out += tok;
				i += 4;
				continue;
			}
			i += 2;
			continue;
		}
		out[len out] = s[i++];
	}
	return out;
}

split_man_args(s: string): array of string
{
	al: list of string;
	n := len s;
	i := 0;
	while(i < n){
		while(i < n && (s[i] == ' ' || s[i] == '\t')) i++;
		if(i >= n) break;
		if(s[i] == '"'){
			i++;
			j := i;
			while(j < n && s[j] != '"') j++;
			al = clean_troff(s[i:j]) :: al;
			i = j;
			if(i < n) i++;
		} else {
			j := i;
			while(j < n && s[j] != ' ' && s[j] != '\t') j++;
			al = clean_troff(s[i:j]) :: al;
			i = j;
		}
	}
	cnt := len al;
	out := array[cnt] of string;
	for(k := cnt - 1; k >= 0; k--){
		out[k] = hd al;
		al = tl al;
	}
	return out;
}

man_style_ch(c: int): int
{
	case c {
	'B' => return FS_BOLD;
	'I' => return FS_ITAL;
	'L' => return FS_MONO;
	}
	return FS_REG;
}

parse_man(txt: string): array of ref DocLine
{
	raw := split_raw_lines(txt);
	dl: list of ref DocLine;
	para: list of ref DocSpan;
	indent := 12;
	inex := 0;

	for(i := 0; i < len raw; i++){
		ln := raw[i];
		if(inex){
			if(len ln >= 3 && ln[0:3] == ".EE"){
				inex = 0;
				dl = ref DocLine(DL_TEXT, 0, 6.0, array[0] of ref DocSpan) :: dl;
				continue;
			}
			wl := wrap_plain(expand_tabs(clean_troff(ln)), 76);
			for(; wl != nil; wl = tl wl){
				sp := array[1] of { ref DocSpan(hd wl, FS_MONO, C_INK) };
				dl = ref DocLine(DL_CODE, 20, 10.0, sp) :: dl;
			}
			continue;
		}

		if(len ln == 0){
			if(para != nil){
				dl = wrap_spans(rev_spans(para), DL_TEXT, indent, 11.0, 76, dl);
				para = nil;
			}
			dl = ref DocLine(DL_TEXT, 0, 8.0, array[0] of ref DocSpan) :: dl;
			continue;
		}

		if(ln[0] == '.'){
			# Parse macro name
			j := 1;
			while(j < len ln && ln[j] != ' ' && ln[j] != '\t') j++;
			mac := ln[1:j];
			rest := "";
			if(j < len ln)
				rest = trim_str(ln[j:]);

			if(mac == "\\\"" || mac == "")
				continue;

			if(mac == "TH"){
				if(para != nil){
					dl = wrap_spans(rev_spans(para), DL_TEXT, indent, 11.0, 76, dl);
					para = nil;
				}
				args := split_man_args(rest);
				hdr := clean_troff(rest);
				if(len args >= 2)
					hdr = args[0] + "(" + args[1] + ")";
				sp := array[1] of { ref DocSpan(hdr, FS_BOLD, C_INK) };
				dl = ref DocLine(DL_H1, 0, 17.0, sp) :: dl;
				continue;
			}
			if(mac == "SH" || mac == "SS"){
				if(para != nil){
					dl = wrap_spans(rev_spans(para), DL_TEXT, indent, 11.0, 76, dl);
					para = nil;
				}
				dl = ref DocLine(DL_TEXT, 0, 6.0, array[0] of ref DocSpan) :: dl;
				hk := DL_H2;
				hs := 13.0;
				if(mac == "SS"){ hk = DL_H3; hs = 11.5; }
				sp := array[1] of { ref DocSpan(clean_troff(rest), FS_BOLD, C_INK) };
				dl = ref DocLine(hk, 0, hs, sp) :: dl;
				indent = 12;
				continue;
			}
			if(mac == "PP" || mac == "LP" || mac == "P" || mac == "br"){
				if(para != nil){
					dl = wrap_spans(rev_spans(para), DL_TEXT, indent, 11.0, 76, dl);
					para = nil;
				}
				if(mac != "br")
					dl = ref DocLine(DL_TEXT, 0, 7.0, array[0] of ref DocSpan) :: dl;
				indent = 12;
				continue;
			}
			if(mac == "TP" || mac == "IP"){
				if(para != nil){
					dl = wrap_spans(rev_spans(para), DL_TEXT, indent, 11.0, 76, dl);
					para = nil;
				}
				dl = ref DocLine(DL_TEXT, 0, 5.0, array[0] of ref DocSpan) :: dl;
				if(mac == "IP" && len rest > 0){
					args := split_man_args(rest);
					if(len args > 0)
						para = ref DocSpan(args[0] + "  ", FS_BOLD, C_INK) :: para;
				}
				indent = 24;
				continue;
			}
			if(mac == "EX"){
				if(para != nil){
					dl = wrap_spans(rev_spans(para), DL_TEXT, indent, 11.0, 76, dl);
					para = nil;
				}
				inex = 1;
				continue;
			}
			# Single-style font macros: .B .I .L
			if(mac == "B" || mac == "I" || mac == "L"){
				st := man_style_ch(mac[0]);
				col := C_INK;
				if(st == FS_MONO) col = C_ACCENTFG;
				t := clean_troff(rest);
				if(len t > 0)
					para = ref DocSpan(t + " ", st, col) :: para;
				continue;
			}
			# Alternating two-style font macros: .BR .RB .IR .RI .LR .RL .BI .IB .BL .LB
			if(len mac == 2 && (mac[0] == 'B' || mac[0] == 'I' || mac[0] == 'L' || mac[0] == 'R') &&
			                   (mac[1] == 'B' || mac[1] == 'I' || mac[1] == 'L' || mac[1] == 'R')){
				st0 := man_style_ch(mac[0]);
				st1 := man_style_ch(mac[1]);
				args := split_man_args(rest);
				for(a := 0; a < len args; a++){
					st := st0;
					if((a & 1) != 0) st = st1;
					col := C_INK;
					if(st == FS_MONO) col = C_ACCENTFG;
					suf := "";
					if(a + 1 == len args) suf = " ";
					para = ref DocSpan(args[a] + suf, st, col) :: para;
				}
				continue;
			}
			continue;
		}

		# Regular body text line
		t := clean_troff(ln);
		if(len t > 0)
			para = ref DocSpan(t + " ", FS_REG, C_INK) :: para;
	}
	if(para != nil)
		dl = wrap_spans(rev_spans(para), DL_TEXT, indent, 11.0, 76, dl);
	return rev_doclines(dl);
}

paginate_lines(lines: array of ref DocLine): array of array of ref DocLine
{
	# Paginate onto US Letter 612 x 792 pt sheets with 54 pt top/bottom margins (684 pt usable height)
	MAX_Y: con 684.0;
	pages: list of array of ref DocLine;
	cur: list of ref DocLine;
	y := 0.0;

	for(i := 0; i < len lines; i++){
		ln := lines[i];
		lh := ln.fsize * 1.45;
		if(ln.kind == DL_H1) lh = ln.fsize * 1.65;
		else if(ln.kind == DL_HR) lh = 14.0;
		if(y + lh > MAX_Y && cur != nil){
			pages = rev_doclines(cur) :: pages;
			cur = nil;
			y = 0.0;
		}
		cur = ln :: cur;
		y += lh;
	}
	if(cur != nil || pages == nil)
		pages = rev_doclines(cur) :: pages;

	cnt := len pages;
	out := array[cnt] of array of ref DocLine;
	for(k := cnt - 1; k >= 0; k--){
		out[k] = hd pages;
		pages = tl pages;
	}
	return out;
}

load_pdf_bytes(path: string, data: array of byte): (ref PdfDoc, string)
{
	if(len data < 8 || !match_bytes(data, 0, "%PDF-"))
		return (nil, "not a PDF file");

	# Scan all indirect objects: <num> <gen> obj ... endobj
	ol: list of ref PdfObj;
	n := len data;
	i := 0;
	while(i < n){
		# Find start of line or whitespace before digit
		if(is_digit(int data[i]) && (i == 0 || is_ws(int data[i - 1]))){
			p := i;
			num := 0;
			while(p < n && is_digit(int data[p])){
				num = num * 10 + (int data[p] - '0');
				p++;
			}
			if(p < n && is_ws(int data[p])){
				while(p < n && is_ws(int data[p])) p++;
				gp := p;
				while(p < n && is_digit(int data[p])) p++;
				if(p > gp && p < n && is_ws(int data[p])){
					while(p < n && is_ws(int data[p])) p++;
					if(match_bytes(data, p, "obj") && (p + 3 >= n || is_delim(int data[p + 3]))){
						body := p + 3;
						# Find matching endobj (skipping over stream data if present)
						eo := find_bytes(data, body, "endobj");
						if(eo < 0)
							break;
						# Check if there is a stream before endobj
						st_pos := find_bytes(data, body, "stream");
						dict_end := eo;
						soff := -1;
						slen := 0;
						if(st_pos >= 0 && st_pos < eo){
							# Verify 'stream' is preceded by whitespace or '>'
							if(st_pos == body || is_ws(int data[st_pos - 1]) || int data[st_pos - 1] == '>'){
								sp := st_pos + 6;
								if(sp < n && int data[sp] == '\r') sp++;
								if(sp < n && int data[sp] == '\n') sp++;
								es := find_bytes(data, sp, "endstream");
								if(es >= sp){
									dict_end = st_pos;
									soff = sp;
									slen = es - sp;
									# Trim trailing CR/LF before endstream
									while(slen > 0 && (int data[soff + slen - 1] == '\n' || int data[soff + slen - 1] == '\r'))
										slen--;
									eo2 := find_bytes(data, es + 9, "endobj");
									if(eo2 >= 0)
										eo = eo2;
								}
							}
						}
						dlen := dict_end - body;
						if(dlen > 65536) dlen = 65536;
						dstr := "";
						if(dlen > 0)
							dstr = string data[body:body + dlen];
						ol = ref PdfObj(num, dstr, soff, slen) :: ol;
						i = eo + 6;
						continue;
					}
				}
			}
		}
		i++;
	}

	cnt := len ol;
	objs := array[cnt] of ref PdfObj;
	for(k := cnt - 1; k >= 0; k--){
		objs[k] = hd ol;
		ol = tl ol;
	}

	d := ref PdfDoc(DOC_PDF, path, basename(path), data, objs, array[0] of ref PageInfo, array[0] of array of ref DocLine);

	# Build page list from /Type /Catalog -> /Pages, or fallback to all /Type /Page objects
	root_pages := -1;
	for(k = 0; k < len objs; k++){
		if(dict_has_type(objs[k].dict, "Catalog")){
			root_pages = dict_get_ref(objs[k].dict, "/Pages");
			if(root_pages >= 0)
				break;
		}
	}

	plist: list of ref PageInfo;
	def_fonts := array[0] of ref FontMap;
	if(root_pages >= 0)
		plist = collect_pages(d, root_pages, 0.0, 0.0, 612.0, 792.0, def_fonts, plist, 0);

	if(len plist == 0){
		# Fallback: scan all /Type /Page objects in order
		for(k = 0; k < len objs; k++){
			if(dict_has_type(objs[k].dict, "Page")){
				pi := build_page_info(d, objs[k], 0.0, 0.0, 612.0, 792.0, def_fonts);
				plist = pi :: plist;
			}
		}
	}

	pcnt := len plist;
	if(pcnt == 0)
		return (nil, "no pages found in PDF");
	d.pages = array[pcnt] of ref PageInfo;
	for(k = pcnt - 1; k >= 0; k--){
		d.pages[k] = hd plist;
		plist = tl plist;
	}
	return (d, nil);
}

find_obj(d: ref PdfDoc, num: int): ref PdfObj
{
	# Reverse scan so incremental PDF updates (later object with same num) win
	for(i := len d.objs - 1; i >= 0; i--)
		if(d.objs[i].num == num)
			return d.objs[i];
	return nil;
}

# --- Dictionary Helpers ---

find_key(dict, key: string): int
{
	n := len dict;
	m := len key;
	depth := 0;
	in_str := 0;
	for(i := 0; i <= n - m; i++){
		c := dict[i];
		if(in_str){
			if(c == '\\' && i + 1 < n) i++;
			else if(c == ')') in_str = 0;
			continue;
		}
		if(c == '('){ in_str = 1; continue; }
		if(c == '<' && i + 1 < n && dict[i+1] == '<'){ depth++; i++; continue; }
		if(c == '>' && i + 1 < n && dict[i+1] == '>'){ depth--; i++; continue; }
		if(depth <= 1 && dict[i:i+m] == key){
			after := i + m;
			if(after >= n || is_delim(dict[after]))
				return after;
		}
	}
	return -1;
}

dict_has_type(dict, tname: string): int
{
	p := find_key(dict, "/Type");
	if(p < 0)
		return 0;
	while(p < len dict && is_ws(dict[p])) p++;
	if(p >= len dict || dict[p] != '/')
		return 0;
	p++;
	q := p;
	while(q < len dict && !is_delim(dict[q])) q++;
	return dict[p:q] == tname;
}

dict_get_ref(dict, key: string): int
{
	p := find_key(dict, key);
	if(p < 0)
		return -1;
	while(p < len dict && is_ws(dict[p])) p++;
	if(p >= len dict || !is_digit(dict[p]))
		return -1;
	num := 0;
	while(p < len dict && is_digit(dict[p])){
		num = num * 10 + (dict[p] - '0');
		p++;
	}
	while(p < len dict && is_ws(dict[p])) p++;
	if(p >= len dict || !is_digit(dict[p]))
		return -1;
	while(p < len dict && is_digit(dict[p])) p++;
	while(p < len dict && is_ws(dict[p])) p++;
	if(p < len dict && dict[p] == 'R')
		return num;
	return -1;
}

extract_bracketed(s: string, pos: int, opench, closech: int): string
{
	n := len s;
	while(pos < n && is_ws(s[pos])) pos++;
	if(pos >= n || s[pos] != opench)
		return "";
	depth := 0;
	start := pos;
	for(i := pos; i < n; i++){
		if(s[i] == opench) depth++;
		else if(s[i] == closech){
			depth--;
			if(depth == 0)
				return s[start:i + 1];
		}
	}
	return "";
}

parse_refs_in_array(arr: string): array of int
{
	rl: list of int;
	n := len arr;
	i := 0;
	while(i < n){
		if(is_digit(arr[i])){
			p := i;
			num := 0;
			while(p < n && is_digit(arr[p])){
				num = num * 10 + (arr[p] - '0');
				p++;
			}
			while(p < n && is_ws(arr[p])) p++;
			gp := p;
			while(p < n && is_digit(arr[p])) p++;
			if(p > gp){
				while(p < n && is_ws(arr[p])) p++;
				if(p < n && arr[p] == 'R'){
					rl = num :: rl;
					i = p + 1;
					continue;
				}
			}
		}
		i++;
	}
	cnt := len rl;
	res := array[cnt] of int;
	for(k := cnt - 1; k >= 0; k--){
		res[k] = hd rl;
		rl = tl rl;
	}
	return res;
}

parse_mediabox(dict: string, x0, y0, x1, y1: real): (real, real, real, real)
{
	p := find_key(dict, "/MediaBox");
	if(p < 0)
		return (x0, y0, x1, y1);
	arr := extract_bracketed(dict, p, '[', ']');
	if(len arr < 4)
		return (x0, y0, x1, y1);
	nums := array[4] of real;
	ni := 0;
	i := 1;
	n := len arr - 1;
	while(i < n && ni < 4){
		while(i < n && is_ws(arr[i])) i++;
		if(i >= n) break;
		j := i;
		while(j < n && !is_ws(arr[j])) j++;
		nums[ni++] = real arr[i:j];
		i = j;
	}
	if(ni == 4 && nums[2] > nums[0] && nums[3] > nums[1])
		return (nums[0], nums[1], nums[2], nums[3]);
	return (x0, y0, x1, y1);
}

parse_fonts(d: ref PdfDoc, dict: string, inherited: array of ref FontMap): array of ref FontMap
{
	res_dict := "";
	rp := find_key(dict, "/Resources");
	if(rp < 0)
		return inherited;
	rref := dict_get_ref(dict, "/Resources");
	if(rref >= 0){
		ro := find_obj(d, rref);
		if(ro != nil)
			res_dict = ro.dict;
	} else {
		while(rp < len dict && is_ws(dict[rp])) rp++;
		if(rp + 1 < len dict && dict[rp] == '<' && dict[rp+1] == '<')
			res_dict = extract_dict(dict, rp);
	}
	if(res_dict == "")
		return inherited;

	fp := find_key(res_dict, "/Font");
	if(fp < 0)
		return inherited;
	fdict := "";
	fref := dict_get_ref(res_dict, "/Font");
	if(fref >= 0){
		fo := find_obj(d, fref);
		if(fo != nil)
			fdict = fo.dict;
	} else {
		while(fp < len res_dict && is_ws(res_dict[fp])) fp++;
		if(fp + 1 < len res_dict && res_dict[fp] == '<' && res_dict[fp+1] == '<')
			fdict = extract_dict(res_dict, fp);
	}
	if(fdict == "")
		return inherited;

	# Scan /Key N G R entries inside fdict
	fl: list of ref FontMap;
	for(i := 0; i < len inherited; i++)
		fl = inherited[i] :: fl;

	n := len fdict;
	i = 0;
	while(i < n){
		if(fdict[i] == '/'){
			j := i + 1;
			while(j < n && !is_delim(fdict[j])) j++;
			fkey := fdict[i+1:j];
			p := j;
			while(p < n && is_ws(fdict[p])) p++;
			if(p < n && is_digit(fdict[p])){
				num := 0;
				while(p < n && is_digit(fdict[p])){
					num = num * 10 + (fdict[p] - '0');
					p++;
				}
				while(p < n && is_ws(fdict[p])) p++;
				while(p < n && is_digit(fdict[p])) p++;
				while(p < n && is_ws(fdict[p])) p++;
				if(p < n && fdict[p] == 'R'){
					st := classify_font_obj(d, num);
					fl = ref FontMap(fkey, st) :: fl;
					i = p + 1;
					continue;
				}
			}
			i = j;
		} else
			i++;
	}

	cnt := len fl;
	out := array[cnt] of ref FontMap;
	for(k := 0; k < cnt; k++){
		out[k] = hd fl;
		fl = tl fl;
	}
	return out;
}

extract_dict(s: string, pos: int): string
{
	n := len s;
	if(pos + 1 >= n || s[pos] != '<' || s[pos+1] != '<')
		return "";
	depth := 0;
	i := pos;
	while(i + 1 < n){
		if(s[i] == '<' && s[i+1] == '<'){ depth++; i += 2; continue; }
		if(s[i] == '>' && s[i+1] == '>'){
			depth--;
			i += 2;
			if(depth == 0)
				return s[pos:i];
			continue;
		}
		i++;
	}
	return s[pos:];
}

classify_font_obj(d: ref PdfDoc, num: int): int
{
	o := find_obj(d, num);
	if(o == nil)
		return FS_REG;
	bf := o.dict;
	if(contains_ci(bf, "Courier") || contains_ci(bf, "Mono") || contains_ci(bf, "Typewriter") || contains_ci(bf, "CMTT"))
		return FS_MONO;
	if(contains_ci(bf, "Bold") || contains_ci(bf, "CMBX") || contains_ci(bf, "Heavy"))
		return FS_BOLD;
	if(contains_ci(bf, "Italic") || contains_ci(bf, "Oblique") || contains_ci(bf, "CMTI") || contains_ci(bf, "CMSL"))
		return FS_ITAL;
	return FS_REG;
}

collect_pages(d: ref PdfDoc, objnum: int, x0, y0, x1, y1: real, fonts: array of ref FontMap, acc: list of ref PageInfo, depth: int): list of ref PageInfo
{
	if(depth > 16)
		return acc;
	o := find_obj(d, objnum);
	if(o == nil)
		return acc;
	(x0, y0, x1, y1) = parse_mediabox(o.dict, x0, y0, x1, y1);
	fonts = parse_fonts(d, o.dict, fonts);
	if(dict_has_type(o.dict, "Pages")){
		kp := find_key(o.dict, "/Kids");
		if(kp >= 0){
			arr := extract_bracketed(o.dict, kp, '[', ']');
			kids := parse_refs_in_array(arr);
			for(i := 0; i < len kids; i++)
				acc = collect_pages(d, kids[i], x0, y0, x1, y1, fonts, acc, depth + 1);
		}
		return acc;
	}
	if(dict_has_type(o.dict, "Page"))
		return build_page_info(d, o, x0, y0, x1, y1, fonts) :: acc;
	return acc;
}

build_page_info(d: ref PdfDoc, o: ref PdfObj, x0, y0, x1, y1: real, fonts: array of ref FontMap): ref PageInfo
{
	(x0, y0, x1, y1) = parse_mediabox(o.dict, x0, y0, x1, y1);
	fonts = parse_fonts(d, o.dict, fonts);

	contents: array of int;
	cref := dict_get_ref(o.dict, "/Contents");
	if(cref >= 0){
		co := find_obj(d, cref);
		if(co != nil && co.stream_off >= 0){
			contents = array[1] of { cref };
		} else if(co != nil){
			arr := extract_bracketed(co.dict, 0, '[', ']');
			contents = parse_refs_in_array(arr);
		}
	} else {
		cp := find_key(o.dict, "/Contents");
		if(cp >= 0){
			arr := extract_bracketed(o.dict, cp, '[', ']');
			contents = parse_refs_in_array(arr);
		}
	}
	if(contents == nil)
		contents = array[0] of int;
	return ref PageInfo(o.num, x0, y0, x1, y1, contents, fonts);
}

# --- Stream Decompression (FlateDecode via Inferno Filter->INFLATEPATH) ---

flate_decompress(raw: array of byte): array of byte
{
	if(len raw == 0)
		return array[0] of byte;
	rqc := inflate->start("z");
	out: list of array of byte;
	tot := 0;
	pos := 0;
Decomp:
	for(;;) pick rq := <-rqc {
	Start =>
		;
	Fill =>
		rem := len raw - pos;
		if(rem <= 0){
			rq.reply <-= 0;
		} else {
			n := len rq.buf;
			if(n > rem) n = rem;
			rq.buf[0:] = raw[pos:pos + n];
			pos += n;
			rq.reply <-= n;
		}
	Result =>
		cp := array[len rq.buf] of byte;
		cp[0:] = rq.buf;
		out = cp :: out;
		tot += len cp;
		rq.reply <-= 0;
	Info =>
		;
	Finished =>
		break Decomp;
	Error =>
		break Decomp;
	}
	res := array[tot] of byte;
	# Reverse chunks and copy into res
	rev: list of array of byte;
	for(; out != nil; out = tl out)
		rev = hd out :: rev;
	off := 0;
	for(; rev != nil; rev = tl rev){
		c := hd rev;
		res[off:] = c;
		off += len c;
	}
	return res;
}

get_page_stream(d: ref PdfDoc, pg: ref PageInfo): array of byte
{
	chunks: list of array of byte;
	tot := 0;
	for(i := 0; i < len pg.contents; i++){
		o := find_obj(d, pg.contents[i]);
		if(o == nil || o.stream_off < 0 || o.stream_len <= 0)
			continue;
		raw := d.data[o.stream_off:o.stream_off + o.stream_len];
		dec: array of byte;
		if(contains_ci(o.dict, "FlateDecode"))
			dec = flate_decompress(raw);
		else
			dec = raw;
		if(len dec > 0){
			chunks = dec :: chunks;
			tot += len dec + 1;
		}
	}
	res := array[tot] of byte;
	rev: list of array of byte;
	for(; chunks != nil; chunks = tl chunks)
		rev = hd chunks :: rev;
	off := 0;
	for(; rev != nil; rev = tl rev){
		c := hd rev;
		res[off:] = c;
		off += len c;
		res[off++] = byte '\n';
	}
	return res;
}

# --- Content Stream Tokenizer ---

tokenize_content(raw: array of byte): array of ref CTok
{
	tlst: list of ref CTok;
	n := len raw;
	i := 0;
	while(i < n){
		c := int raw[i];
		if(is_ws(c)){ i++; continue; }
		# Comment
		if(c == '%'){
			while(i < n && int raw[i] != '\n' && int raw[i] != '\r') i++;
			continue;
		}
		# Literal string (...)
		if(c == '('){
			i++;
			depth := 1;
			s := "";
			while(i < n && depth > 0){
				ch := int raw[i++];
				if(ch == '\\' && i < n){
					esc := int raw[i++];
					case esc {
					'n' => s[len s] = '\n';
					'r' => s[len s] = '\r';
					't' => s[len s] = '\t';
					'b' => s[len s] = '\b';
					'f' => s[len s] = 12;
					'(' or ')' or '\\' => s[len s] = esc;
					'\r' =>
						if(i < n && int raw[i] == '\n') i++;
					'\n' => ;
					* =>
						if(esc >= '0' && esc <= '7'){
							oct := esc - '0';
							if(i < n && int raw[i] >= '0' && int raw[i] <= '7'){
								oct = oct * 8 + (int raw[i++] - '0');
								if(i < n && int raw[i] >= '0' && int raw[i] <= '7')
									oct = oct * 8 + (int raw[i++] - '0');
							}
							if(oct >= 32 && oct < 127)
								s[len s] = oct;
							else
								s[len s] = ' ';
						} else
							s[len s] = esc;
					}
				} else if(ch == '('){
					depth++;
					s[len s] = '(';
				} else if(ch == ')'){
					depth--;
					if(depth > 0)
						s[len s] = ')';
				} else {
					if(ch >= 32 && ch < 127)
						s[len s] = ch;
					else if(ch == 16r96 || ch == 16r97)
						s[len s] = '-';
					else if(ch == 16r91 || ch == 16r92)
						s[len s] = '\'';
					else if(ch == 16r93 || ch == 16r94)
						s[len s] = '"';
					else if(ch >= 160)
						s[len s] = ch;
					else
						s[len s] = ' ';
				}
			}
			tlst = ref CTok(2, s, 0.0) :: tlst;
			continue;
		}
		# Hex string <...> or dict <<...>>
		if(c == '<'){
			if(i + 1 < n && int raw[i + 1] == '<'){
				# Skip inline dict
				i += 2;
				depth := 1;
				while(i + 1 < n && depth > 0){
					if(int raw[i] == '<' && int raw[i+1] == '<'){ depth++; i += 2; }
					else if(int raw[i] == '>' && int raw[i+1] == '>'){ depth--; i += 2; }
					else i++;
				}
				continue;
			}
			i++;
			s := "";
			hi := -1;
			while(i < n && int raw[i] != '>'){
				ch := int raw[i++];
				hv := hexval(ch);
				if(hv >= 0){
					if(hi < 0)
						hi = hv;
					else {
						b := (hi << 4) | hv;
						if(b >= 32 && b < 127)
							s[len s] = b;
						else
							s[len s] = ' ';
						hi = -1;
					}
				}
			}
			if(i < n && int raw[i] == '>') i++;
			tlst = ref CTok(2, s, 0.0) :: tlst;
			continue;
		}
		if(c == '['){
			tlst = ref CTok(4, "[", 0.0) :: tlst;
			i++;
			continue;
		}
		if(c == ']'){
			tlst = ref CTok(5, "]", 0.0) :: tlst;
			i++;
			continue;
		}
		# Name /Foo
		if(c == '/'){
			j := i + 1;
			while(j < n && !is_delim(int raw[j])) j++;
			tlst = ref CTok(3, string raw[i+1:j], 0.0) :: tlst;
			i = j;
			continue;
		}
		# Number or Operator
		j := i;
		while(j < n && !is_delim(int raw[j])) j++;
		if(j == i){
			i++;
			continue;
		}
		w := string raw[i:j];
		if(is_num_str(w))
			tlst = ref CTok(1, w, real w) :: tlst;
		else
			tlst = ref CTok(0, w, 0.0) :: tlst;
		i = j;
	}

	cnt := len tlst;
	out := array[cnt] of ref CTok;
	for(k := cnt - 1; k >= 0; k--){
		out[k] = hd tlst;
		tlst = tl tlst;
	}
	return out;
}

hexval(c: int): int
{
	if(c >= '0' && c <= '9') return c - '0';
	if(c >= 'a' && c <= 'f') return c - 'a' + 10;
	if(c >= 'A' && c <= 'F') return c - 'A' + 10;
	return -1;
}

is_num_str(s: string): int
{
	if(len s == 0)
		return 0;
	i := 0;
	if(s[0] == '+' || s[0] == '-')
		i = 1;
	if(i >= len s)
		return 0;
	hasd := 0;
	dots := 0;
	for(; i < len s; i++){
		c := s[i];
		if(is_digit(c)) hasd = 1;
		else if(c == '.' && dots == 0) dots++;
		else return 0;
	}
	return hasd;
}

# --- 2D Matrix Math & Page Renderer ---

mat_id(): ref Mat
{
	return ref Mat(1.0, 0.0, 0.0, 1.0, 0.0, 0.0);
}

mat_mul(m1, m2: ref Mat): ref Mat
{
	# Result applies m1 then m2
	return ref Mat(
		m1.a * m2.a + m1.b * m2.c,
		m1.a * m2.b + m1.b * m2.d,
		m1.c * m2.a + m1.d * m2.c,
		m1.c * m2.b + m1.d * m2.d,
		m1.e * m2.a + m1.f * m2.c + m2.e,
		m1.e * m2.b + m1.f * m2.d + m2.f
	);
}

mat_pt(m: ref Mat, x, y: real): (real, real)
{
	return (m.a * x + m.c * y + m.e, m.b * x + m.d * y + m.f);
}

lookup_font_style(pg: ref PageInfo, key: string): int
{
	for(i := 0; i < len pg.fonts; i++)
		if(pg.fonts[i].key == key)
			return pg.fonts[i].style;
	return FS_REG;
}

rgb_rgba(r, g, b: real): int
{
	ri := int (r * 255.0);
	gi := int (g * 255.0);
	bi := int (b * 255.0);
	if(ri < 0) ri = 0; if(ri > 255) ri = 255;
	if(gi < 0) gi = 0; if(gi > 255) gi = 255;
	if(bi < 0) bi = 0; if(bi > 255) bi = 255;
	return (ri << 24) | (gi << 16) | (bi << 8) | 16rff;
}

render_text_page(d: ref PdfDoc, pno: int, zoom: int)
{
	if(d == nil || pno < 0 || pno >= len d.tpages)
		return;
	scale := real zoom / 100.0;
	pw := int (612.0 * scale);
	ph := int (792.0 * scale);
	if(pw < 100) pw = 100;
	if(ph < 100) ph = 100;

	pageimg = nil;
	pageimg = display.newimage(Rect((0, 0), (pw, ph)), display.image.chans, 0, Draw->White);
	if(pageimg == nil)
		return;
	page_w = pw;
	page_h = ph;
	page_rendered = pno;
	page_rendered_zoom = zoom;

	margin_x := int (48.0 * scale);
	y := int (48.0 * scale);
	lines := d.tpages[pno];
	for(i := 0; i < len lines; i++){
		ln := lines[i];
		lh := int (ln.fsize * 1.45 * scale);
		if(ln.kind == DL_H1) lh = int (ln.fsize * 1.65 * scale);
		else if(ln.kind == DL_HR) lh = int (14.0 * scale);

		if(ln.kind == DL_HR){
			ry := y + lh / 2;
			pageimg.draw(Rect((margin_x, ry), (pw - margin_x, ry + 1)), c_border, nil, (0, 0));
			y += lh;
			continue;
		}
		if(ln.kind == DL_CODE){
			pageimg.draw(Rect((margin_x, y - 1), (pw - margin_x, y + lh)), c_sidebg, nil, (0, 0));
		} else if(ln.kind == DL_QUOTE){
			qx := margin_x + int (6.0 * scale);
			pageimg.draw(Rect((qx, y), (qx + 3, y + lh)), c_accent, nil, (0, 0));
		}

		x := margin_x + int (real ln.indent * scale);
		eff_h := ln.fsize * scale * 0.90;
		if(eff_h < 10.0) eff_h = 10.0;
		if(eff_h > 28.0) eff_h = 28.0;

		for(j := 0; j < len ln.spans; j++){
			sp := ln.spans[j];
			if(len sp.text == 0)
				continue;
			f := get_font(sp.style, eff_h);
			col := display.color(sp.col);
			pageimg.text((x, y), col, (0, 0), f, sp.text);
			x += f.width(sp.text);
		}
		if(ln.kind == DL_H1){
			ry := y + lh - int (4.0 * scale);
			pageimg.draw(Rect((margin_x, ry), (pw - margin_x, ry + 1)), c_subbdr, nil, (0, 0));
		}
		y += lh;
	}
}

render_page(d: ref PdfDoc, pno: int, zoom: int)
{
	if(d == nil)
		return;
	if(d.kind != DOC_PDF){
		render_text_page(d, pno, zoom);
		return;
	}
	if(pno < 0 || pno >= len d.pages)
		return;
	pg := d.pages[pno];
	scale := real zoom / 100.0;
	pw := int ((pg.mbx1 - pg.mbx0) * scale);
	ph := int ((pg.mby1 - pg.mby0) * scale);
	if(pw < 100) pw = 100;
	if(ph < 100) ph = 100;

	pageimg = nil;
	pageimg = display.newimage(Rect((0, 0), (pw, ph)), display.image.chans, 0, Draw->White);
	if(pageimg == nil)
		return;
	page_w = pw;
	page_h = ph;
	page_rendered = pno;
	page_rendered_zoom = zoom;

	raw := get_page_stream(d, pg);
	toks := tokenize_content(raw);

	# Graphics state stack
	gstack := array[32] of ref GState;
	gsp := 0;
	gs := ref GState(mat_id(), int 16r09090bff, int 16r09090bff);

	# Text state
	tm := mat_id();
	tlm := mat_id();
	t_lead := 12.0;
	t_fstyle := FS_REG;
	t_fsize := 11.0;
	last_text_count = 0;
	prev_ty = -9999;
	prev_tx = -9999;
	prev_tend = -9999;
	prev_th = 0;

	# Current vector path
	path_pts := array[64] of Point;
	path_n := 0;
	path_rects := array[32] of Rect;
	path_rn := 0;

	# Operand stack
	ostack := array[64] of ref CTok;
	osp := 0;

	n := len toks;
	i := 0;
	while(i < n){
		tk := toks[i++];
		if(tk.kind != 0){
			if(osp < len ostack)
				ostack[osp++] = tk;
			continue;
		}
		op := tk.s;
		case op {
		"q" =>
			if(gsp < len gstack){
				cm := ref Mat(gs.ctm.a, gs.ctm.b, gs.ctm.c, gs.ctm.d, gs.ctm.e, gs.ctm.f);
				gstack[gsp++] = ref GState(cm, gs.fill_col, gs.stroke_col);
			}
		"Q" =>
			if(gsp > 0)
				gs = gstack[--gsp];
		"cm" =>
			if(osp >= 6){
				m := ref Mat(ostack[osp-6].v, ostack[osp-5].v, ostack[osp-4].v,
				             ostack[osp-3].v, ostack[osp-2].v, ostack[osp-1].v);
				gs.ctm = mat_mul(m, gs.ctm);
			}
		"g" =>
			if(osp >= 1)
				gs.fill_col = rgb_rgba(ostack[osp-1].v, ostack[osp-1].v, ostack[osp-1].v);
		"G" =>
			if(osp >= 1)
				gs.stroke_col = rgb_rgba(ostack[osp-1].v, ostack[osp-1].v, ostack[osp-1].v);
		"rg" =>
			if(osp >= 3)
				gs.fill_col = rgb_rgba(ostack[osp-3].v, ostack[osp-2].v, ostack[osp-1].v);
		"RG" =>
			if(osp >= 3)
				gs.stroke_col = rgb_rgba(ostack[osp-3].v, ostack[osp-2].v, ostack[osp-1].v);

		"BT" =>
			tm = mat_id();
			tlm = mat_id();
		"ET" =>
			;
		"Tf" =>
			if(osp >= 2){
				t_fstyle = lookup_font_style(pg, ostack[osp-2].s);
				t_fsize = ostack[osp-1].v;
				if(t_fsize < 1.0) t_fsize = 10.0;
			}
		"TL" =>
			if(osp >= 1)
				t_lead = ostack[osp-1].v;
		"Tm" =>
			if(osp >= 6){
				tm = ref Mat(ostack[osp-6].v, ostack[osp-5].v, ostack[osp-4].v,
				             ostack[osp-3].v, ostack[osp-2].v, ostack[osp-1].v);
				tlm = ref Mat(tm.a, tm.b, tm.c, tm.d, tm.e, tm.f);
			}
		"Td" or "TD" =>
			if(osp >= 2){
				tx := ostack[osp-2].v;
				ty := ostack[osp-1].v;
				if(op == "TD")
					t_lead = -ty;
				tlm = mat_mul(ref Mat(1.0, 0.0, 0.0, 1.0, tx, ty), tlm);
				tm = ref Mat(tlm.a, tlm.b, tlm.c, tlm.d, tlm.e, tlm.f);
			}
		"T*" =>
			tlm = mat_mul(ref Mat(1.0, 0.0, 0.0, 1.0, 0.0, -t_lead), tlm);
			tm = ref Mat(tlm.a, tlm.b, tlm.c, tlm.d, tlm.e, tlm.f);
		"Tj" or "'" or "\"" =>
			if(op == "'" || op == "\""){
				tlm = mat_mul(ref Mat(1.0, 0.0, 0.0, 1.0, 0.0, -t_lead), tlm);
				tm = ref Mat(tlm.a, tlm.b, tlm.c, tlm.d, tlm.e, tlm.f);
			}
			if(osp >= 1 && ostack[osp-1].kind == 2){
				txt := ostack[osp-1].s;
				draw_pdf_text(pg, gs, tm, t_fstyle, t_fsize, scale, txt);
				last_text_count++;
			}
		"TJ" =>
			# Find matching '[' on ostack
			start := osp - 1;
			while(start >= 0 && ostack[start].kind != 4)
				start--;
			if(start >= 0){
				cur_xoff := 0.0;
				for(j := start + 1; j < osp; j++){
					et := ostack[j];
					if(et.kind == 2){
						tm2 := mat_mul(ref Mat(1.0, 0.0, 0.0, 1.0, cur_xoff, 0.0), tm);
						w_px := draw_pdf_text(pg, gs, tm2, t_fstyle, t_fsize, scale, et.s);
						# Advance in text units
						eff := t_fsize * abs_real(tm.a * gs.ctm.a + tm.b * gs.ctm.c) * scale;
						if(eff > 0.1)
							cur_xoff += real w_px / (abs_real(tm.a * gs.ctm.a + tm.b * gs.ctm.c) * scale);
						last_text_count++;
					} else if(et.kind == 1){
						cur_xoff -= (et.v / 1000.0) * t_fsize;
					}
				}
			}

		# Vector paths
		"m" =>
			if(osp >= 2){
				(ux, uy) := mat_pt(gs.ctm, ostack[osp-2].v, ostack[osp-1].v);
				pt := pdf_to_px(pg, ux, uy, scale);
				path_n = 0;
				path_pts[path_n++] = pt;
			}
		"l" =>
			if(osp >= 2 && path_n < len path_pts){
				(ux, uy) := mat_pt(gs.ctm, ostack[osp-2].v, ostack[osp-1].v);
				path_pts[path_n++] = pdf_to_px(pg, ux, uy, scale);
			}
		"re" =>
			if(osp >= 4 && path_rn < len path_rects){
				rx := ostack[osp-4].v;
				ry := ostack[osp-3].v;
				rw := ostack[osp-2].v;
				rh := ostack[osp-1].v;
				(x0, y0) := mat_pt(gs.ctm, rx, ry);
				(x1, y1) := mat_pt(gs.ctm, rx + rw, ry + rh);
				p0 := pdf_to_px(pg, x0, y0, scale);
				p1 := pdf_to_px(pg, x1, y1, scale);
				path_rects[path_rn++] = Rect(p0, p1).canon();
			}
		"h" =>
			if(path_n >= 2 && path_n < len path_pts)
				path_pts[path_n++] = path_pts[0];
		"S" or "s" =>
			col := display.color(gs.stroke_col);
			if(op == "s" && path_n >= 2 && path_n < len path_pts)
				path_pts[path_n++] = path_pts[0];
			for(j := 0; j + 1 < path_n; j++)
				pageimg.line(path_pts[j], path_pts[j+1], Draw->Endsquare, Draw->Endsquare, 0, col, (0, 0));
			for(j = 0; j < path_rn; j++)
				stroke_rect(pageimg, path_rects[j], col);
			path_n = 0;
			path_rn = 0;
		"f" or "F" or "f*" or "B" or "B*" =>
			fcol := display.color(gs.fill_col);
			for(j := 0; j < path_rn; j++)
				pageimg.draw(path_rects[j], fcol, nil, (0, 0));
			if(op == "B" || op == "B*"){
				scol := display.color(gs.stroke_col);
				for(j = 0; j + 1 < path_n; j++)
					pageimg.line(path_pts[j], path_pts[j+1], Draw->Endsquare, Draw->Endsquare, 0, scol, (0, 0));
				for(j = 0; j < path_rn; j++)
					stroke_rect(pageimg, path_rects[j], scol);
			}
			path_n = 0;
			path_rn = 0;
		"n" =>
			path_n = 0;
			path_rn = 0;
		}
		osp = 0;
	}
}

abs_real(x: real): real
{
	if(x < 0.0) return -x;
	return x;
}

pdf_to_px(pg: ref PageInfo, ux, uy, scale: real): Point
{
	px := int ((ux - pg.mbx0) * scale);
	py := int ((pg.mby1 - uy) * scale);
	return Point(px, py);
}

stroke_rect(img: ref Image, r: Rect, col: ref Image)
{
	if(r.dx() <= 0 || r.dy() <= 0)
		return;
	img.draw(Rect(r.min, (r.max.x, r.min.y + 1)), col, nil, (0, 0));
	img.draw(Rect((r.min.x, r.max.y - 1), r.max), col, nil, (0, 0));
	img.draw(Rect(r.min, (r.min.x + 1, r.max.y)), col, nil, (0, 0));
	img.draw(Rect((r.max.x - 1, r.min.y), r.max), col, nil, (0, 0));
}

is_tight_punct(c: int): int
{
	return c == '.' || c == ',' || c == ';' || c == ':' || c == ')' || c == ']' || c == '!' || c == '?' || c == '\'' || c == '"';
}

draw_pdf_text(pg: ref PageInfo, gs: ref GState, tm: ref Mat, style: int, fsize, scale: real, txt: string): int
{
	if(len txt == 0)
		return 0;
	m := mat_mul(tm, gs.ctm);
	# Vera Sans is ~18% wider than Times/Computer Modern at the same point size;
	# scaling font height by 0.82 aligns glyph metrics with PDF word positions.
	eff_h := fsize * abs_real(m.d) * scale * 0.82;
	if(eff_h < 9.0) eff_h = 9.0;
	if(eff_h > 32.0) eff_h = 32.0;
	f := get_font(style, eff_h);
	pt := pdf_to_px(pg, m.e, m.f, scale);
	# PDF y is text baseline; Inferno Draw text y is top-left of glyph box
	base_y := pt.y;
	pt.y -= f.ascent;

	# Prevent horizontal overlap on the same baseline when Vera glyphs run slightly wider
	dy := base_y - prev_ty;
	if(dy < 0) dy = -dy;
	if(prev_ty != -9999 && dy <= f.height / 2 && pt.x >= prev_tx - 4){
		gap := f.width(" ");
		if(gap < 3) gap = 3;
		if(is_tight_punct(txt[0]) || txt[0] == ' ')
			gap = 1;
		if(pt.x < prev_tend + gap)
			pt.x = prev_tend + gap;
	}

	col := display.color(gs.fill_col);
	pageimg.text(pt, col, (0, 0), f, txt);
	w := f.width(txt);
	prev_ty = base_y;
	prev_tx = pt.x;
	prev_tend = pt.x + w;
	prev_th = f.height;
	return w;
}

# --- GUI Rendering ---

get_view_rect(w, h: int): Rect
{
	sx := SB_W;
	if(show_side)
		sx = SIDEBAR_W + SB_W;
	return Rect((sx, BAR_H), (w, h - STAT_H));
}

get_sb_rect(h: int): Rect
{
	sx := 0;
	if(show_side)
		sx = SIDEBAR_W;
	return Rect((sx, BAR_H), (sx + SB_W, h - STAT_H));
}

clamp_scroll(w, h: int)
{
	vr := get_view_rect(w, h);
	maxy := page_h + PAGE_PAD * 2 - vr.dy();
	if(maxy < 0) maxy = 0;
	if(scroll_y < 0) scroll_y = 0;
	if(scroll_y > maxy) scroll_y = maxy;

	maxx := page_w + PAGE_PAD * 2 - vr.dx();
	if(maxx < 0) maxx = 0;
	if(scroll_x < 0) scroll_x = 0;
	if(scroll_x > maxx) scroll_x = maxx;
}

redraw(win: ref Window)
{
	if(win.image == nil)
		return;
	wr := win.image.r;
	w := wr.dx();
	h := wr.dy();
	if(w < 200 || h < 120)
		return;

	if(bufimg == nil || bufw != w || bufh != h){
		bufimg = nil;
		bufimg = display.newimage(Rect((0, 0), (w, h)), win.image.chans, 0, Draw->White);
		if(bufimg == nil)
			return;
		bufw = w;
		bufh = h;
	}

	if(doc != nil && (pageimg == nil || page_rendered != cur_page || page_rendered_zoom != zoom_pct))
		render_page(doc, cur_page, zoom_pct);

	clamp_scroll(w, h);

	bufimg.draw(Rect((0, 0), (w, h)), c_desk, nil, (0, 0));
	draw_toolbar(bufimg, w);
	if(show_side)
		draw_sidebar(bufimg, h);
	draw_viewport(bufimg, w, h);
	draw_statusbar(bufimg, w, h);

	win.image.draw(wr, bufimg, nil, (0, 0));
	win.image.flush(Draw->Flushnow);
}

draw_toolbar(img: ref Image, w: int)
{
	# Xerox Cedar / Tioga flat menu bar
	img.draw(Rect((0, 0), (w, BAR_H)), c_barbg, nil, (0, 0));
	img.draw(Rect((0, BAR_H - 1), (w, BAR_H)), c_ink, nil, (0, 0));

	x := 8;
	# Files sidebar toggle
	r_btn_side = Rect((x, 6), (x + 62, BAR_H - 6));
	sbg := c_barbg;
	sfg := c_ink;
	if(show_side){ sbg = c_accentbg; sfg = c_accentfg; }
	img.draw(r_btn_side, sbg, nil, (0, 0));
	img.text((x + 12, 13), sfg, (0, 0), f_uibd, "Files");
	x += 66;
	img.draw(Rect((x, 10), (x + 1, BAR_H - 10)), c_border, nil, (0, 0));
	x += 8;

	# Tioga-style flat navigation verbs: First  Prev  Page N/M  Next  Last
	r_btn_first = Rect((x, 6), (x + 50, BAR_H - 6));
	img.text((x + 8, 13), c_ink, (0, 0), f_uibd, "First");
	x += 54;

	r_btn_prev = Rect((x, 6), (x + 48, BAR_H - 6));
	img.text((x + 8, 13), c_ink, (0, 0), f_uibd, "Prev");
	x += 52;

	pg_lbl := "0 / 0";
	if(doc != nil)
		pg_lbl = sys->sprint("%d / %d", cur_page + 1, doc_page_count(doc));
	pw := f_uibd.width(pg_lbl);
	img.draw(Rect((x, 7), (x + pw + 16, BAR_H - 7)), c_paper, nil, (0, 0));
	stroke_rect(img, Rect((x, 7), (x + pw + 16, BAR_H - 7)), c_border);
	img.text((x + 8, 13), c_ink, (0, 0), f_uibd, pg_lbl);
	x += pw + 22;

	r_btn_next = Rect((x, 6), (x + 48, BAR_H - 6));
	img.text((x + 8, 13), c_ink, (0, 0), f_uibd, "Next");
	x += 52;

	r_btn_last = Rect((x, 6), (x + 46, BAR_H - 6));
	img.text((x + 8, 13), c_ink, (0, 0), f_uibd, "Last");
	x += 50;

	img.draw(Rect((x, 10), (x + 1, BAR_H - 10)), c_border, nil, (0, 0));
	x += 8;

	# Zoom controls: Zoom-  135%  Zoom+  Fit
	r_btn_zout = Rect((x, 6), (x + 30, BAR_H - 6));
	img.text((x + 10, 13), c_ink, (0, 0), f_uibd, "-");
	x += 32;

	zlbl := sys->sprint("%d%%", zoom_pct);
	zw := f_ui.width(zlbl);
	img.text((x + 4, 13), c_ink, (0, 0), f_ui, zlbl);
	x += zw + 10;

	r_btn_zin = Rect((x, 6), (x + 30, BAR_H - 6));
	img.text((x + 9, 13), c_ink, (0, 0), f_uibd, "+");
	x += 34;

	r_btn_fit = Rect((x, 6), (x + 36, BAR_H - 6));
	img.text((x + 8, 13), c_ink, (0, 0), f_uibd, "Fit");
	x += 40;

	# Right-aligned Quit button & document path
	r_btn_quit = Rect((w - 56, 6), (w - 8, BAR_H - 6));
	img.text((w - 46, 13), c_muted, (0, 0), f_uibd, "Quit");

	if(doc != nil){
		nm := doc.path;
		avail := w - 68 - x - 12;
		if(avail > 80){
			while(len nm > 12 && f_ui.width(nm) > avail)
				nm = "..." + nm[4:];
			img.text((w - 68 - f_ui.width(nm), 13), c_muted, (0, 0), f_ui, nm);
		}
	}
}

draw_sidebar(img: ref Image, h: int)
{
	sr := Rect((0, BAR_H), (SIDEBAR_W, h - STAT_H));
	img.draw(sr, c_sidebg, nil, (0, 0));
	img.draw(Rect((SIDEBAR_W - 1, BAR_H), (SIDEBAR_W, h - STAT_H)), c_border, nil, (0, 0));

	img.text((12, BAR_H + 8), c_muted, (0, 0), f_uibd, "DOCUMENTS");

	# Quick-jump pills: [/doc] [/man] [/appl] [/]
	qy := BAR_H + 28;
	r_q_doc  = Rect((8, qy), (58, qy + 22));
	r_q_man  = Rect((62, qy), (116, qy + 22));
	r_q_appl = Rect((120, qy), (178, qy + 22));
	r_q_root = Rect((182, qy), (218, qy + 22));
	draw_qpill(img, r_q_doc,  "/doc",  curdir == "/doc");
	draw_qpill(img, r_q_man,  "/man",  len curdir >= 4 && curdir[0:4] == "/man");
	draw_qpill(img, r_q_appl, "/appl", len curdir >= 5 && curdir[0:5] == "/appl");
	draw_qpill(img, r_q_root, "/",     curdir == "/");

	dp := curdir;
	if(len dp > 24)
		dp = "..." + dp[len dp - 21:];
	img.text((12, BAR_H + 56), c_ink, (0, 0), f_ui, dp);
	img.draw(Rect((0, BAR_H + 76), (SIDEBAR_W - 1, BAR_H + 77)), c_subbdr, nil, (0, 0));

	act := "";
	if(doc != nil)
		act = doc.path;

	y := BAR_H + 82;
	maxy := h - STAT_H - 4;
	for(i := side_top; i < len entries && y + SIDE_ROW <= maxy; i++){
		e := entries[i];
		isact := (!e.isdir && e.path == act);
		if(isact){
			img.draw(Rect((6, y), (SIDEBAR_W - 7, y + SIDE_ROW - 2)), c_accentbg, nil, (0, 0));
			img.draw(Rect((6, y), (9, y + SIDE_ROW - 2)), c_accent, nil, (0, 0));
		}
		if(e.isdir){
			lbl := "> " + e.name + "/";
			if(e.name == "..") lbl = "^ ..";
			if(len lbl > 23) lbl = lbl[0:21] + "..";
			img.text((14, y + 4), c_ink, (0, 0), f_uibd, lbl);
		} else {
			dotc := c_accent;
			case e.dkind {
			DOC_PDF  => dotc = display.color(int 16rdc2626ff);
			DOC_MD   => dotc = c_accent;
			DOC_TXT  => dotc = display.color(int 16r0d9488ff);
			DOC_MAN  => dotc = display.color(int 16r7c3aedff);
			DOC_CODE => dotc = display.color(int 16rb45309ff);
			}
			img.draw(Rect((14, y + 8), (20, y + 16)), dotc, nil, (0, 0));
			lbl := e.name;
			if(len lbl > 22) lbl = lbl[0:20] + "..";
			fg := c_ink;
			if(isact) fg = c_accentfg;
			img.text((26, y + 4), fg, (0, 0), f_ui, lbl);
		}
		y += SIDE_ROW;
	}
}

draw_qpill(img: ref Image, r: Rect, lbl: string, active: int)
{
	bg := c_subbdr;
	fg := c_ink;
	if(active){ bg = c_accentbg; fg = c_accentfg; }
	img.draw(r, bg, nil, (0, 0));
	img.text((r.min.x + 8, r.min.y + 3), fg, (0, 0), f_uibd, lbl);
}

draw_viewport(img: ref Image, w, h: int)
{
	vr := get_view_rect(w, h);
	img.draw(vr, c_desk, nil, (0, 0));

	# Tioga-style left scrollbar gutter on the document pane
	sbr := get_sb_rect(h);
	img.draw(sbr, c_sbtk, nil, (0, 0));
	img.draw(Rect((sbr.max.x - 1, sbr.min.y), sbr.max), c_border, nil, (0, 0));

	if(pageimg == nil){
		msg := "Select a PDF from the Files sidebar (e.g. /doc/styx.pdf)";
		mw := f_ui.width(msg);
		img.text((vr.min.x + (vr.dx() - mw) / 2, vr.min.y + vr.dy() / 2), c_muted, (0, 0), f_ui, msg);
		return;
	}

	# Center page horizontally if narrower than viewport
	px := vr.min.x + PAGE_PAD - scroll_x;
	if(page_w + PAGE_PAD * 2 < vr.dx())
		px = vr.min.x + (vr.dx() - page_w) / 2;
	py := vr.min.y + PAGE_PAD - scroll_y;

	pr := Rect((px, py), (px + page_w, py + page_h));
	# Subtle drop shadow
	sh := pr.addpt(Point(3, 3));
	(shc, ok1) := sh.clip(vr);
	if(ok1)
		img.draw(shc, c_shadow, nil, (0, 0));

	# Blit visible portion of rendered PDF page
	(vis, ok2) := pr.clip(vr);
	if(ok2){
		srcp := vis.min.sub(pr.min);
		img.draw(vis, pageimg, nil, srcp);
		# Crisp 1px paper border
		stroke_rect(img, vis, c_shadow);
	}

	# Scrollbar thumb
	toth := page_h + PAGE_PAD * 2;
	if(toth > vr.dy()){
		th := sbr.dy() * vr.dy() / toth;
		if(th < 24) th = 24;
		maxy := toth - vr.dy();
		ty := sbr.min.y + (sbr.dy() - th) * scroll_y / maxy;
		img.draw(Rect((sbr.min.x + 2, ty), (sbr.max.x - 2, ty + th)), c_sbth, nil, (0, 0));
	}
}

draw_statusbar(img: ref Image, w, h: int)
{
	sr := Rect((0, h - STAT_H), (w, h));
	img.draw(sr, c_barbg, nil, (0, 0));
	img.draw(Rect((0, h - STAT_H), (w, h - STAT_H + 1)), c_border, nil, (0, 0));

	img.text((14, h - STAT_H + 6), c_ink, (0, 0), f_ui, status_msg);

	right := "Left/Right Page   Up/Down Scroll   +/- Zoom   Ctrl+B Files   Ctrl+Q Quit";
	rw := f_ui.width(right);
	if(rw + 24 < w - f_ui.width(status_msg) - 40)
		img.text((w - rw - 14, h - STAT_H + 6), c_muted, (0, 0), f_ui, right);
}

# --- Input Handlers ---

change_page(win: ref Window, np: int)
{
	pc := doc_page_count(doc);
	if(doc == nil || pc == 0)
		return;
	if(np < 0) np = 0;
	if(np >= pc) np = pc - 1;
	if(np == cur_page)
		return;
	cur_page = np;
	scroll_y = 0;
	page_rendered = -1;
	status_msg = sys->sprint("%s  —  Page %d of %d", doc.name, cur_page + 1, pc);
	redraw(win);
}

change_zoom(win: ref Window, delta: int)
{
	nz := zoom_pct + delta;
	if(nz < 60) nz = 60;
	if(nz > 250) nz = 250;
	if(nz == zoom_pct)
		return;
	zoom_pct = nz;
	page_rendered_zoom = -1;
	redraw(win);
}

fit_width(win: ref Window)
{
	if(doc == nil || win.image == nil)
		return;
	vr := get_view_rect(win.image.r.dx(), win.image.r.dy());
	avail := vr.dx() - PAGE_PAD * 2;
	pgw := 612.0;
	if(doc.kind == DOC_PDF && cur_page >= 0 && cur_page < len doc.pages)
		pgw = doc.pages[cur_page].mbx1 - doc.pages[cur_page].mbx0;
	if(avail > 100 && pgw > 10.0){
		nz := int (real avail * 100.0 / pgw);
		if(nz < 60) nz = 60;
		if(nz > 250) nz = 250;
		zoom_pct = nz;
		page_rendered_zoom = -1;
		scroll_x = 0;
		redraw(win);
	}
}

handle_ptr(win: ref Window, p: ref Pointer, prev_b: int)
{
	wr := win.image.r;
	w := wr.dx();
	h := wr.dy();
	lx := p.xy.x - wr.min.x;
	ly := p.xy.y - wr.min.y;
	lp := Point(lx, ly);
	vr := get_view_rect(w, h);

	# Mouse wheel
	if((p.buttons & 8) != 0 && (prev_b & 8) == 0){
		if(show_side && lx < SIDEBAR_W){
			side_top -= 3;
			if(side_top < 0) side_top = 0;
		} else {
			scroll_y -= 72;
			if(scroll_y < 0){
				if(cur_page > 0){
					change_page(win, cur_page - 1);
					return;
				}
				scroll_y = 0;
			}
		}
		redraw(win);
		return;
	}
	if((p.buttons & 16) != 0 && (prev_b & 16) == 0){
		if(show_side && lx < SIDEBAR_W){
			side_top += 3;
			if(side_top > len entries - 1) side_top = len entries - 1;
			if(side_top < 0) side_top = 0;
		} else {
			maxy := page_h + PAGE_PAD * 2 - vr.dy();
			if(maxy < 0) maxy = 0;
			if(scroll_y >= maxy && doc != nil && cur_page + 1 < doc_page_count(doc)){
				change_page(win, cur_page + 1);
				return;
			}
			scroll_y += 72;
		}
		redraw(win);
		return;
	}

	if((p.buttons & 1) == 0){
		drag_mode = 0;
		return;
	}

	if((prev_b & 1) != 0){
		if(drag_mode == 1){
			toth := page_h + PAGE_PAD * 2;
			if(toth > vr.dy()){
				maxy := toth - vr.dy();
				scroll_y = (ly - vr.min.y) * maxy / vr.dy();
				redraw(win);
			}
		} else if(drag_mode == 2){
			scroll_x = pan_ox - (lx - pan_sx);
			scroll_y = pan_oy - (ly - pan_sy);
			redraw(win);
		}
		return;
	}

	# Fresh Button-1 click
	if(lp.in(r_btn_side)){
		show_side = !show_side;
		redraw(win);
		return;
	}
	if(lp.in(r_btn_first)){
		change_page(win, 0);
		return;
	}
	if(lp.in(r_btn_prev)){
		change_page(win, cur_page - 1);
		return;
	}
	if(lp.in(r_btn_next)){
		change_page(win, cur_page + 1);
		return;
	}
	if(lp.in(r_btn_last)){
		if(doc != nil)
			change_page(win, doc_page_count(doc) - 1);
		return;
	}
	if(lp.in(r_btn_zout)){
		change_zoom(win, -15);
		return;
	}
	if(lp.in(r_btn_zin)){
		change_zoom(win, 15);
		return;
	}
	if(lp.in(r_btn_fit)){
		fit_width(win);
		return;
	}
	if(lp.in(r_btn_quit)){
		win.wmctl("exit");
		exit;
	}

	# Sidebar quick-jump pills
	if(show_side && lp.in(r_q_doc)){
		load_dir("/doc");
		redraw(win);
		return;
	}
	if(show_side && lp.in(r_q_man)){
		load_dir("/man/1");
		redraw(win);
		return;
	}
	if(show_side && lp.in(r_q_appl)){
		load_dir("/appl/wm");
		redraw(win);
		return;
	}
	if(show_side && lp.in(r_q_root)){
		load_dir("/");
		redraw(win);
		return;
	}

	# Sidebar click
	if(show_side && lx < SIDEBAR_W && ly >= BAR_H + 82 && ly < h - STAT_H){
		idx := side_top + (ly - BAR_H - 82) / SIDE_ROW;
		if(idx >= 0 && idx < len entries){
			e := entries[idx];
			if(e.isdir)
				load_dir(e.path);
			else
				open_doc(e.path);
			redraw(win);
		}
		return;
	}

	# Tioga left scrollbar click/drag
	sbr := get_sb_rect(h);
	if(lp.in(sbr)){
		drag_mode = 1;
		toth := page_h + PAGE_PAD * 2;
		if(toth > vr.dy()){
			maxy := toth - vr.dy();
			scroll_y = (ly - vr.min.y) * maxy / vr.dy();
			redraw(win);
		}
		return;
	}

	# Drag-to-pan on page viewport
	if(lp.in(vr)){
		drag_mode = 2;
		pan_sx = lx; pan_sy = ly;
		pan_ox = scroll_x; pan_oy = scroll_y;
	}
}

handle_key(win: ref Window, k: int)
{
	case k {
	16r11 or 'q' =>	# Ctrl+Q or q: Quit
		win.wmctl("exit");
		exit;
	16r02 =>	# Ctrl+B: Toggle sidebar
		show_side = !show_side;
		redraw(win);
	Keyboard->Left or Keyboard->Pgup or 'p' or 'k' =>
		change_page(win, cur_page - 1);
	Keyboard->Right or Keyboard->Pgdown or ' ' or 'n' or 'j' =>
		change_page(win, cur_page + 1);
	Keyboard->Up =>
		scroll_y -= 64;
		redraw(win);
	Keyboard->Down =>
		scroll_y += 64;
		redraw(win);
	Keyboard->Home =>
		change_page(win, 0);
	Keyboard->End =>
		if(doc != nil)
			change_page(win, doc_page_count(doc) - 1);
	'+' or '=' =>
		change_zoom(win, 15);
	'-' or '_' =>
		change_zoom(win, -15);
	'0' =>
		zoom_pct = 135;
		page_rendered_zoom = -1;
		redraw(win);
	'f' =>
		fit_width(win);
	}
}
