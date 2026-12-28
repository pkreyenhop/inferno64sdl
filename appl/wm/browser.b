implement Browser;

#
# wm/browser — NeXTSTEP Workspace Manager (Miller Columns) File Manager for Inferno64
#   - Top NeXTSTEP-style Shelf with quick-jump wells (/, Home, Apps, appl, mnt, doc, tmp)
#   - Multi-column Miller browser: selecting a directory opens it in the next column
#   - Right-hand NeXTSTEP Inspector & live text preview for selected files / !App bundles
#   - Smart launching: !App -> wmapp, .ss9/.s9/.ods -> wm/improv, .pdf/.md -> wm/pdf,
#     .epub -> wm/epub, .b/.m -> wm/led, .z3/.z5/.z8 -> wm/zmachine, images -> wm/view
#   - Full keyboard (Arrows/HJKL, Enter, Backspace, N=New Folder, R=Rename, Del, Ctrl+Q)
#     and per-column mouse-wheel scrolling
#   - Built-in -t CLI self-test
#

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Font, Image, Point, Rect, Pointer: import draw;
include "readdir.m";
	readdir: Readdir;
include "daytime.m";
	daytime: Daytime;
	Tm: import daytime;
include "sh.m";
include "tk.m";
include "wmclient.m";
	wmclient: Wmclient;
	Window: import wmclient;
include "keyboard.m";

Browser: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

# Layout constants
SHELF_H: con 54;	# NeXTSTEP top shelf (quick-jump wells + action buttons)
PATH_H:  con 30;	# Breadcrumb path bar
COL_W:   con 224;	# Width of each Miller column
INSP_W:  con 290;	# Minimum width of Inspector/Preview pane
ROW_H:   con 26;	# Row height inside columns
STAT_H:  con 26;	# Bottom status bar
SB_W:    con 8;		# Column scrollbar width

# Neutral Modern Light palette (NeXTSTEP clarity + Inferno64 theme)
C_BG:       con int 16rFFFFFFFF;
C_SHELF:    con int 16rF4F4F5FF;
C_PATHBG:   con int 16rFAFAFAFF;
C_HDRBG:    con int 16rF4F4F5FF;
C_BORDER:   con int 16rD4D4D8FF;
C_GRID:     con int 16rE4E4E7FF;
C_INK:      con int 16r18181BFF;
C_BODY:     con int 16r3F3F46FF;
C_MUTED:    con int 16r71717AFF;
C_BLUE:     con int 16r2563EBFF;
C_BLUEBG:   con int 16rDBEAFEFF;
C_ANCBG:    con int 16rE4E4E7FF;	# Ancestor selected row in non-active column
C_GREEN:    con int 16r15803DFF;
C_GREENBG:  con int 16rDCFCE7FF;
C_AMBER:    con int 16rB45309FF;
C_AMBERBG:  con int 16rFEF3C7FF;
C_PURPLE:   con int 16r6D28D9FF;
C_PURPLEBG: con int 16rEDE9FEFF;
C_RED:      con int 16rB91C1CFF;
C_REDBG:    con int 16rFEE2E2FF;

Entry: adt {
	name: string;
	is_dir: int;
	is_app: int;
	length: big;
	mode: int;
	mtime: int;
	uid: string;
};

Column: adt {
	dir: string;
	ents: array of ref Entry;
	sel: int;		# selected index (-1 = none)
	scroll: int;	# vertical scroll offset in px
};

ShelfItem: adt {
	label: string;
	path: string;
	r: Rect;
};

# Globals
ctxt_g: ref Draw->Context;
display: ref Display;
f_ui, f_uibd, f_sm, f_smbd, f_big, f_mono: ref Font;
c_bg, c_shelf, c_pathbg, c_hdrbg, c_border, c_grid: ref Image;
c_ink, c_body, c_muted, c_blue, c_bluebg, c_ancbg: ref Image;
c_green, c_greenbg, c_amber, c_amberbg, c_purple, c_purplebg, c_red, c_redbg: ref Image;

bufimg: ref Image;
bufw := 0;
bufh := 0;

cols: array of ref Column;
active_col := 0;		# currently focused column index
first_vis_col := 0;		# horizontal column scroll offset
status_msg := "NeXTSTEP Miller Columns — click a folder or use Arrow keys";

# Inspector preview cache
insp_path := "";
insp_lines: array of string;
insp_is_text := 0;

# Double-click tracking
last_click_ms := 0;
last_click_col := -1;
last_click_idx := -1;

# Modal dialog state (0=none, 1=new folder, 2=rename, 3=delete confirm)
dlg_mode := 0;
dlg_buf := "";
dlg_target := "";
dlg_err := "";

# Hitboxes
shelf_items: array of ref ShelfItem;
r_btn_new, r_btn_ren, r_btn_del, r_btn_ref: Rect;
r_insp_open, r_insp_edit, r_insp_copy, r_insp_del: Rect;
r_dlg_box, r_dlg_ok, r_dlg_cancel: Rect;

init(ctxt: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	readdir = load Readdir Readdir->PATH;
	daytime = load Daytime Daytime->PATH;
	if(readdir == nil || daytime == nil){
		sys->fprint(sys->fildes(2), "wm/browser: cannot load readdir/daytime\n");
		raise "fail:load";
	}

	if(argv != nil && tl argv != nil && hd tl argv == "-t"){
		run_selftest();
		return;
	}

	start_dir := "/usr/inferno";
	if(argv != nil && tl argv != nil)
		start_dir = clean_path(hd tl argv);

	sys->pctl(Sys->NEWPGRP, nil);

	draw = load Draw Draw->PATH;
	wmclient = load Wmclient Wmclient->PATH;
	if(draw == nil || wmclient == nil){
		sys->fprint(sys->fildes(2), "wm/browser: cannot load draw/wmclient\n");
		raise "fail:load";
	}
	wmclient->init();
	if(ctxt == nil)
		ctxt = wmclient->makedrawcontext();
	if(ctxt == nil){
		sys->fprint(sys->fildes(2), "wm/browser: no draw context\n");
		raise "fail:nodraw";
	}
	ctxt_g = ctxt;
	display = ctxt.display;
	init_resources();
	init_shelf();
	navigate_to(start_dir);

	win := wmclient->window(ctxt, "Workspace Browser — " + current_path(), Wmclient->Appl);
	sz := win.displayr.size();
	ww := 1020; wh := 640;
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
		if(ctl == "exit"){
			win.wmctl("exit");
			exit;
		}
		oldimg := win.image;
		win.wmctl(ctl);
		if(win.image != nil && (win.image != oldimg || win.image.r.dx() != bufw || win.image.r.dy() != bufh))
			redraw(win);

	p := <-win.ctxt.ptr =>
		if(win.pointer(*p) || win.image == nil)
			continue;
		lx := p.xy.x - win.image.r.min.x;
		ly := p.xy.y - win.image.r.min.y;
		if((p.buttons & 8) != 0)
			handle_wheel(win, lx, ly, -ROW_H * 3);
		else if((p.buttons & 16) != 0)
			handle_wheel(win, lx, ly, ROW_H * 3);
		else if((p.buttons & 1) != 0 && (prev_b & 1) == 0)
			handle_click(win, lx, ly);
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
	f_smbd = Font.open(display, "/fonts/vera/verabd/verabd.12.font");
	if(f_smbd == nil) f_smbd = f_uibd;
	f_big = Font.open(display, "/fonts/vera/verabd/verabd.16.font");
	if(f_big == nil) f_big = f_uibd;
	f_mono = Font.open(display, "/fonts/vera/veramono/veramono.12.font");
	if(f_mono == nil) f_mono = f_sm;

	c_bg       = display.color(C_BG);
	c_shelf    = display.color(C_SHELF);
	c_pathbg   = display.color(C_PATHBG);
	c_hdrbg    = display.color(C_HDRBG);
	c_border   = display.color(C_BORDER);
	c_grid     = display.color(C_GRID);
	c_ink      = display.color(C_INK);
	c_body     = display.color(C_BODY);
	c_muted    = display.color(C_MUTED);
	c_blue     = display.color(C_BLUE);
	c_bluebg   = display.color(C_BLUEBG);
	c_ancbg    = display.color(C_ANCBG);
	c_green    = display.color(C_GREEN);
	c_greenbg  = display.color(C_GREENBG);
	c_amber    = display.color(C_AMBER);
	c_amberbg  = display.color(C_AMBERBG);
	c_purple   = display.color(C_PURPLE);
	c_purplebg = display.color(C_PURPLEBG);
	c_red      = display.color(C_RED);
	c_redbg    = display.color(C_REDBG);
}

init_shelf()
{
	zr := Rect((0, 0), (0, 0));
	shelf_items = array[] of {
		ref ShelfItem("/",     "/",            zr),
		ref ShelfItem("Home",  "/usr/inferno", zr),
		ref ShelfItem("Apps",  "/Apps",        zr),
		ref ShelfItem("appl",  "/appl",        zr),
		ref ShelfItem("mnt",   "/mnt",         zr),
		ref ShelfItem("doc",   "/doc",         zr),
		ref ShelfItem("tmp",   "/tmp",         zr),
	};
}

# --- Path & Filesystem Helpers ---

tolower(s: string): string
{
	out := "";
	for(i := 0; i < len s; i++){
		c := s[i];
		if(c >= 'A' && c <= 'Z') c = c - 'A' + 'a';
		out[i] = c;
	}
	return out;
}

endswith(s, suf: string): int
{
	if(len s < len suf) return 0;
	return tolower(s[len s - len suf:]) == suf;
}

clean_path(p: string): string
{
	if(p == nil || p == "")
		return "/";
	while(len p > 1 && p[len p - 1] == '/')
		p = p[0:len p - 1];
	if(p[0] != '/')
		p = "/" + p;
	return p;
}

join_path(dir, name: string): string
{
	if(dir == "/") return "/" + name;
	return dir + "/" + name;
}

is_app_bundle(dir, name: string): int
{
	if(len name < 2 || name[0] != '!')
		return 0;
	(ok, nil) := sys->stat(join_path(join_path(dir, name), "!Run"));
	return ok == 0;
}

read_column(dir: string): ref Column
{
	(ds, n) := readdir->init(dir, Readdir->NAME | Readdir->COMPACT);
	if(n <= 0 || ds == nil)
		return ref Column(dir, array[0] of ref Entry, -1, 0);

	# Sort: directories first (alphabetical), then files (alphabetical)
	dirs := array[n] of ref Entry; nd := 0;
	files := array[n] of ref Entry; nf := 0;
	for(i := 0; i < n; i++){
		d := ds[i];
		isd := (d.mode & Sys->DMDIR) != 0;
		isa := 0;
		if(isd) isa = is_app_bundle(dir, d.name);
		e := ref Entry(d.name, isd, isa, d.length, d.mode, d.mtime, d.uid);
		if(isd) dirs[nd++] = e;
		else files[nf++] = e;
	}
	all := array[nd + nf] of ref Entry;
	for(i = 0; i < nd; i++) all[i] = dirs[i];
	for(i = 0; i < nf; i++) all[nd + i] = files[i];
	return ref Column(dir, all, -1, 0);
}

# Build Miller columns from "/" down to target path
navigate_to(target: string)
{
	target = clean_path(target);
	(nil, segs) := sys->tokenize(target, "/");

	acc: list of ref Column;
	cur := "/";
	c0 := read_column("/");
	acc = c0 :: acc;

	for(l := segs; l != nil; l = tl l){
		seg := hd l;
		prev := hd acc;
		found := -1;
		for(i := 0; i < len prev.ents; i++){
			if(prev.ents[i].name == seg){
				found = i;
				break;
			}
		}
		if(found < 0)
			break;
		prev.sel = found;
		cur = join_path(cur, seg);
		if(prev.ents[found].is_dir && !prev.ents[found].is_app){
			acc = read_column(cur) :: acc;
		} else {
			break;
		}
	}

	nc := len acc;
	cols = array[nc] of ref Column;
	for(i := nc - 1; i >= 0; i--){
		cols[i] = hd acc;
		acc = tl acc;
	}
	active_col = nc - 1;
	if(active_col > 0 && len cols[active_col].ents == 0)
		active_col--;
	else if(len cols[active_col].ents > 0 && cols[active_col].sel < 0)
		cols[active_col].sel = 0;
	sync_after_selection();
}

# Rebuild downstream columns + Inspector preview whenever selection changes
sync_after_selection()
{
	if(len cols == 0) return;
	if(active_col < 0) active_col = 0;
	if(active_col >= len cols) active_col = len cols - 1;

	c := cols[active_col];
	# Truncate columns after active_col
	nc := active_col + 1;
	if(c.sel >= 0 && c.sel < len c.ents){
		e := c.ents[c.sel];
		epath := join_path(c.dir, e.name);
		if(e.is_dir && !e.is_app){
			sub := read_column(epath);
			nc = active_col + 2;
			ncols := array[nc] of ref Column;
			for(i := 0; i <= active_col; i++) ncols[i] = cols[i];
			ncols[active_col + 1] = sub;
			cols = ncols;
			load_inspector(epath, e);
			return;
		}
		ncols := array[nc] of ref Column;
		for(i := 0; i <= active_col; i++) ncols[i] = cols[i];
		cols = ncols;
		load_inspector(epath, e);
		return;
	}
	ncols := array[nc] of ref Column;
	for(i := 0; i <= active_col; i++) ncols[i] = cols[i];
	cols = ncols;
	insp_path = "";
	insp_lines = nil;
	insp_is_text = 0;
}

current_path(): string
{
	if(len cols == 0) return "/";
	c := cols[active_col];
	if(c.sel >= 0 && c.sel < len c.ents)
		return join_path(c.dir, c.ents[c.sel].name);
	return c.dir;
}

current_dir(): string
{
	if(len cols == 0) return "/";
	return cols[active_col].dir;
}

selected_entry(): (ref Entry, string)
{
	if(len cols == 0 || active_col < 0 || active_col >= len cols)
		return (nil, "");
	c := cols[active_col];
	if(c.sel < 0 || c.sel >= len c.ents)
		return (nil, "");
	e := c.ents[c.sel];
	return (e, join_path(c.dir, e.name));
}

# --- Inspector Preview & Smart Launcher ---

file_kind(e: ref Entry): string
{
	if(e.is_app) return "!App";
	if(e.is_dir) return "Folder";
	n := e.name;
	if(endswith(n, ".b") || endswith(n, ".m")) return "Limbo";
	if(endswith(n, ".ods") || endswith(n, ".s9")) return "Sheet";
	if(endswith(n, ".pdf")) return "PDF";
	if(endswith(n, ".epub")) return "EPUB";
	if(endswith(n, ".md") || endswith(n, ".txt")) return "Text";
	if(endswith(n, ".csv") || endswith(n, ".tsv")) return "Data";
	if(endswith(n, ".json")) return "JSON";
	if(endswith(n, ".dis")) return "Dis";
	if(endswith(n, ".c") || endswith(n, ".h") || endswith(n, ".s")) return "C/Asm";
	if(endswith(n, ".sh") || endswith(n, ".rc")) return "Script";
	if(endswith(n, ".png") || endswith(n, ".jpg") || endswith(n, ".gif") || endswith(n, ".bit")) return "Image";
	if(endswith(n, ".z3") || endswith(n, ".z5") || endswith(n, ".z8")) return "Z-Game";
	return "File";
}

load_inspector(path: string, e: ref Entry)
{
	if(path == insp_path)
		return;
	insp_path = path;
	insp_lines = nil;
	insp_is_text = 0;
	if(e == nil || e.is_dir)
		return;

	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return;
	buf := array[4096] of byte;
	n := sys->read(fd, buf, len buf);
	fd = nil;
	if(n <= 0)
		return;

	# Detect binary files (NUL bytes or high control-char ratio)
	bad := 0;
	for(i := 0; i < n; i++){
		b := int buf[i];
		if(b == 0){ bad = n; break; }
		if(b < 9 || (b > 13 && b < 32)) bad++;
	}
	if(bad * 10 > n)
		return;

	insp_is_text = 1;
	s := string buf[0:n];
	acc: list of string;
	p := 0; sn := len s; cnt := 0;
	while(p < sn && cnt < 26){
		e0 := p;
		while(e0 < sn && s[e0] != '\n') e0++;
		ln := s[p:e0];
		if(len ln > 0 && ln[len ln - 1] == '\r')
			ln = ln[0:len ln - 1];
		# Expand tabs to 4 spaces
		ex := "";
		for(k := 0; k < len ln; k++){
			if(ln[k] == '\t') ex += "    ";
			else ex[len ex] = ln[k];
		}
		acc = ex :: acc;
		cnt++;
		p = e0 + 1;
	}
	insp_lines = array[cnt] of string;
	for(j := cnt - 1; j >= 0; j--){
		insp_lines[j] = hd acc;
		acc = tl acc;
	}
}

open_entry(win: ref Window, e: ref Entry, path: string)
{
	if(e == nil) return;
	if(e.is_app){
		status_msg = "Launching " + e.name + "...";
		spawn launch_app(path);
		redraw(win);
		return;
	}
	if(e.is_dir){
		# Step into next column
		if(active_col + 1 < len cols){
			active_col++;
			if(len cols[active_col].ents > 0)
				cols[active_col].sel = 0;
			sync_after_selection();
			win.settitle("Workspace Browser — " + current_path());
			redraw(win);
		}
		return;
	}

	mod := "/dis/wm/led.dis";
	cmdname := "wm/led";
	if(endswith(path, ".ods") || endswith(path, ".s9") || endswith(path, ".ss9")){
		mod = "/dis/wm/improv.dis"; cmdname = "wm/improv";
	} else if(endswith(path, ".pdf") || endswith(path, ".md")){
		mod = "/dis/wm/pdf.dis"; cmdname = "wm/pdf";
	} else if(endswith(path, ".epub")){
		mod = "/dis/wm/epub.dis"; cmdname = "wm/epub";
	} else if(endswith(path, ".z3") || endswith(path, ".z5") || endswith(path, ".z8")){
		mod = "/dis/wm/zmachine.dis"; cmdname = "wm/zmachine";
	} else if(endswith(path, ".png") || endswith(path, ".jpg") || endswith(path, ".gif") || endswith(path, ".bit")){
		mod = "/dis/wm/view.dis"; cmdname = "wm/view";
	} else if(endswith(path, ".dis")){
		mod = path; cmdname = e.name;
	}

	status_msg = "Opening " + e.name + " in " + cmdname + "...";
	spawn launch_cmd(mod, cmdname, path);
	redraw(win);
}

launch_app(appdir: string)
{
	sys->pctl(Sys->NEWPGRP | Sys->FORKENV, nil);
	sh := load Command "/dis/sh.dis";
	if(sh != nil)
		sh->init(ctxt_g, "sh" :: "/lib/wmapp" :: appdir :: nil);
}

launch_cmd(modpath, cmdname, arg: string)
{
	sys->pctl(Sys->NEWPGRP | Sys->FORKENV, nil);
	cmd := load Command modpath;
	if(cmd != nil){
		if(modpath == arg)
			cmd->init(ctxt_g, cmdname :: nil);
		else
			cmd->init(ctxt_g, cmdname :: arg :: nil);
	}
}

copy_to_snarf(text: string)
{
	fd := sys->open("/dev/snarf", Sys->OWRITE | Sys->OTRUNC);
	if(fd != nil){
		b := array of byte text;
		sys->write(fd, b, len b);
	}
}

# --- File Operations (New Folder, Rename, Delete) ---

do_mkdir(dir, name: string): string
{
	if(name == "" || name == "." || name == "..")
		return "Invalid folder name";
	p := join_path(dir, name);
	fd := sys->create(p, Sys->OREAD, Sys->DMDIR | 8r755);
	if(fd == nil)
		return sys->sprint("mkdir failed: %r");
	return nil;
}

do_rename(oldpath, newname: string): string
{
	if(newname == "" || newname == "." || newname == "..")
		return "Invalid name";
	d := sys->nulldir;
	d.name = newname;
	if(sys->wstat(oldpath, d) < 0)
		return sys->sprint("rename failed: %r");
	return nil;
}

do_delete(path: string): string
{
	if(sys->remove(path) < 0)
		return sys->sprint("delete failed: %r");
	return nil;
}

refresh_all(win: ref Window)
{
	cur := current_path();
	insp_path = "";
	navigate_to(cur);
	status_msg = "Refreshed " + current_dir();
	win.settitle("Workspace Browser — " + current_path());
	redraw(win);
}

# --- Input Handling ---

in_rect(x, y: int, r: Rect): int
{
	return x >= r.min.x && x < r.max.x && y >= r.min.y && y < r.max.y;
}

ensure_row_visible(col: ref Column, vis_h: int)
{
	if(col.sel < 0) return;
	top := col.sel * ROW_H;
	bot := top + ROW_H;
	if(top < col.scroll) col.scroll = top;
	else if(bot > col.scroll + vis_h) col.scroll = bot - vis_h;
	if(col.scroll < 0) col.scroll = 0;
}

ensure_col_visible(win_w: int)
{
	avail := win_w - INSP_W;
	if(avail < COL_W) avail = COL_W;
	vis_cols := avail / COL_W;
	if(vis_cols < 1) vis_cols = 1;
	nc := len cols;
	if(nc <= vis_cols){
		first_vis_col = 0;
		return;
	}
	if(active_col < first_vis_col)
		first_vis_col = active_col;
	if(nc - 1 >= first_vis_col + vis_cols)
		first_vis_col = nc - vis_cols;
	if(first_vis_col < 0) first_vis_col = 0;
}

handle_wheel(win: ref Window, lx, ly, delta: int)
{
	if(dlg_mode != 0 || win.image == nil) return;
	y0 := SHELF_H + PATH_H;
	y1 := win.image.r.dy() - STAT_H;
	if(ly < y0 || ly >= y1) return;
	vis_h := y1 - y0;
	ci := first_vis_col + lx / COL_W;
	if(ci >= 0 && ci < len cols){
		col := cols[ci];
		col.scroll += delta;
		maxs := len col.ents * ROW_H - vis_h;
		if(maxs < 0) maxs = 0;
		if(col.scroll < 0) col.scroll = 0;
		if(col.scroll > maxs) col.scroll = maxs;
		redraw(win);
	}
}

handle_click(win: ref Window, lx, ly: int)
{
	if(dlg_mode != 0){
		if(in_rect(lx, ly, r_dlg_cancel) || !in_rect(lx, ly, r_dlg_box)){
			dlg_mode = 0; dlg_err = "";
			redraw(win);
			return;
		}
		if(in_rect(lx, ly, r_dlg_ok)){
			commit_dialog(win);
			return;
		}
		return;
	}

	# Shelf quick-jump buttons
	for(i := 0; i < len shelf_items; i++){
		if(in_rect(lx, ly, shelf_items[i].r)){
			navigate_to(shelf_items[i].path);
			status_msg = "Jumped to " + shelf_items[i].path;
			win.settitle("Workspace Browser — " + current_path());
			redraw(win);
			return;
		}
	}

	# Top action buttons
	if(in_rect(lx, ly, r_btn_new)){
		dlg_mode = 1; dlg_buf = ""; dlg_target = current_dir(); dlg_err = "";
		redraw(win); return;
	}
	if(in_rect(lx, ly, r_btn_ren)){
		(e, ep) := selected_entry();
		if(e != nil){
			dlg_mode = 2; dlg_buf = e.name; dlg_target = ep; dlg_err = "";
			redraw(win);
		}
		return;
	}
	if(in_rect(lx, ly, r_btn_del)){
		(e, ep) := selected_entry();
		if(e != nil){
			dlg_mode = 3; dlg_buf = e.name; dlg_target = ep; dlg_err = "";
			redraw(win);
		}
		return;
	}
	if(in_rect(lx, ly, r_btn_ref)){
		refresh_all(win); return;
	}

	# Inspector action buttons
	(se, sep) := selected_entry();
	if(se != nil){
		if(in_rect(lx, ly, r_insp_open)){ open_entry(win, se, sep); return; }
		if(in_rect(lx, ly, r_insp_edit) && !se.is_dir){
			status_msg = "Editing " + se.name + " in wm/led...";
			spawn launch_cmd("/dis/wm/led.dis", "wm/led", sep);
			redraw(win); return;
		}
		if(in_rect(lx, ly, r_insp_copy)){
			copy_to_snarf(sep);
			status_msg = "Copied path: " + sep;
			redraw(win); return;
		}
		if(in_rect(lx, ly, r_insp_del)){
			dlg_mode = 3; dlg_buf = se.name; dlg_target = sep; dlg_err = "";
			redraw(win); return;
		}
	}

	# Column row click
	y0 := SHELF_H + PATH_H;
	y1 := win.image.r.dy() - STAT_H;
	w := win.image.r.dx();
	col_area_w := w - INSP_W;
	if(col_area_w < COL_W) col_area_w = COL_W;
	if(ly >= y0 && ly < y1 && lx < col_area_w){
		ci := first_vis_col + lx / COL_W;
		if(ci >= 0 && ci < len cols){
			col := cols[ci];
			idx := (ly - y0 + col.scroll) / ROW_H;
			if(idx >= 0 && idx < len col.ents){
				now := sys->millisec();
				is_dbl := (ci == last_click_col && idx == last_click_idx && now - last_click_ms < 420);
				last_click_ms = now;
				last_click_col = ci;
				last_click_idx = idx;

				active_col = ci;
				col.sel = idx;
				sync_after_selection();
				win.settitle("Workspace Browser — " + current_path());
				if(is_dbl)
					open_entry(win, col.ents[idx], join_path(col.dir, col.ents[idx].name));
				else
					redraw(win);
			}
		}
	}
}

commit_dialog(win: ref Window)
{
	err: string;
	if(dlg_mode == 1){
		err = do_mkdir(dlg_target, dlg_buf);
		if(err == nil){
			np := join_path(dlg_target, dlg_buf);
			dlg_mode = 0; dlg_err = "";
			navigate_to(np);
			status_msg = "Created folder " + np;
			win.settitle("Workspace Browser — " + current_path());
			redraw(win);
			return;
		}
	} else if(dlg_mode == 2){
		err = do_rename(dlg_target, dlg_buf);
		if(err == nil){
			dlg_mode = 0; dlg_err = "";
			refresh_all(win);
			status_msg = "Renamed to " + dlg_buf;
			redraw(win);
			return;
		}
	} else if(dlg_mode == 3){
		err = do_delete(dlg_target);
		if(err == nil){
			dir := current_dir();
			dlg_mode = 0; dlg_err = "";
			insp_path = "";
			navigate_to(dir);
			status_msg = "Deleted " + dlg_target;
			win.settitle("Workspace Browser — " + current_path());
			redraw(win);
			return;
		}
	}
	dlg_err = err;
	redraw(win);
}

handle_key(win: ref Window, k: int)
{
	if(dlg_mode != 0){
		if(k == Keyboard->Esc){
			dlg_mode = 0; dlg_err = ""; redraw(win); return;
		}
		if(k == '\n' || k == '\r'){
			commit_dialog(win); return;
		}
		if(dlg_mode == 1 || dlg_mode == 2){
			if(k == '\b' || k == 127){
				if(len dlg_buf > 0) dlg_buf = dlg_buf[0:len dlg_buf - 1];
			} else if(k == (Keyboard->APP | 'c') || k == 3){
				wmclient->snarfput(dlg_buf);
			} else if(k == (Keyboard->APP | 'v') || k == 22){
				sn := wmclient->snarfget();
				for(i := 0; i < len sn && len dlg_buf < 80; i++){
					ch := sn[i];
					if(ch == '\n' || ch == '\r') break;
					if(ch >= 32 && ch < 127 && ch != '/')
						dlg_buf[len dlg_buf] = ch;
				}
			} else if(k == 21){
				dlg_buf = "";
			} else if(k >= 32 && k < 127 && k != '/' && len dlg_buf < 80){
				dlg_buf[len dlg_buf] = k;
			}
			redraw(win);
		}
		return;
	}

	if(k == 17 || k == 'q' || k == 'Q'){	# Ctrl+Q or Q
		win.wmctl("exit");
		exit;
	}

	vis_h := 400;
	if(win.image != nil)
		vis_h = win.image.r.dy() - (SHELF_H + PATH_H + STAT_H);

	col := cols[active_col];
	case k {
	Keyboard->Up or 'k' =>
		if(len col.ents > 0){
			if(col.sel > 0) col.sel--;
			else col.sel = 0;
			ensure_row_visible(col, vis_h);
			sync_after_selection();
			win.settitle("Workspace Browser — " + current_path());
			redraw(win);
		}
	Keyboard->Down or 'j' =>
		if(len col.ents > 0){
			if(col.sel < len col.ents - 1) col.sel++;
			ensure_row_visible(col, vis_h);
			sync_after_selection();
			win.settitle("Workspace Browser — " + current_path());
			redraw(win);
		}
	Keyboard->Right or 'l' =>
		if(active_col + 1 < len cols && len cols[active_col + 1].ents > 0){
			active_col++;
			if(cols[active_col].sel < 0) cols[active_col].sel = 0;
			sync_after_selection();
			win.settitle("Workspace Browser — " + current_path());
			redraw(win);
		}
	Keyboard->Left or 'h' or '\b' =>
		if(active_col > 0){
			active_col--;
			sync_after_selection();
			win.settitle("Workspace Browser — " + current_path());
			redraw(win);
		}
	'\n' or '\r' =>
		(e, ep) := selected_entry();
		if(e != nil) open_entry(win, e, ep);
	'n' or 'N' =>
		dlg_mode = 1; dlg_buf = ""; dlg_target = current_dir(); dlg_err = "";
		redraw(win);
	'r' or 'R' =>
		refresh_all(win);
	}
}

# --- Drawing Helpers ---

clip_str(s: string, f: ref Font, maxw: int): string
{
	if(f.width(s) <= maxw) return s;
	if(maxw < 20) return "";
	ew := f.width("...");
	lo := 0; hi := len s;
	while(lo < hi){
		mid := (lo + hi + 1) / 2;
		if(f.width(s[0:mid]) + ew <= maxw) lo = mid;
		else hi = mid - 1;
	}
	return s[0:lo] + "...";
}

fmt_size(sz: big): string
{
	if(sz < big 1024) return sys->sprint("%bd B", sz);
	if(sz < big (1024 * 1024)) return sys->sprint("%.1f KB", real sz / 1024.0);
	return sys->sprint("%.1f MB", real sz / (1024.0 * 1024.0));
}

fmt_mode(m: int): string
{
	out := "";
	if((m & Sys->DMDIR) != 0) out += "d"; else out += "-";
	bits := array[] of { 8r400, 8r200, 8r100, 8r40, 8r20, 8r10, 8r4, 8r2, 8r1 };
	chrs := "rwxrwxrwx";
	for(i := 0; i < 9; i++){
		if((m & bits[i]) != 0) out[len out] = chrs[i];
		else out[len out] = '-';
	}
	return out;
}

fmt_date(t: int): string
{
	tm := daytime->local(t);
	if(tm == nil) return "-";
	return sys->sprint("%04d-%02d-%02d %02d:%02d", tm.year + 1900, tm.mon + 1, tm.mday, tm.hour, tm.min);
}

draw_btn(img: ref Image, x, y, h: int, lbl: string, primary, danger: int): Rect
{
	bw := f_smbd.width(lbl) + 18;
	r := Rect((x, y), (x + bw, y + h));
	bg := c_bg; bdr := c_border; fg := c_ink;
	if(primary){ bg = c_bluebg; bdr = c_blue; fg = c_blue; }
	else if(danger){ bg = c_redbg; bdr = c_red; fg = c_red; }
	img.draw(r, bg, nil, (0, 0));
	img.border(r, 1, bdr, (0, 0));
	img.text((x + 9, y + (h - f_smbd.height) / 2), fg, (0, 0), f_smbd, lbl);
	return r;
}

# --- Main Redraw ---

redraw(win: ref Window)
{
	if(win.image == nil) return;
	w := win.image.r.dx();
	h := win.image.r.dy();
	if(w < 320 || h < 240) return;

	if(bufimg == nil || bufw != w || bufh != h){
		bufimg = display.newimage(Rect((0, 0), (w, h)), win.image.chans, 0, Draw->White);
		bufw = w; bufh = h;
	}
	img := bufimg;
	img.draw(Rect((0, 0), (w, h)), c_bg, nil, (0, 0));

	ensure_col_visible(w);
	draw_shelf(img, w);
	draw_pathbar(img, w);
	draw_columns_and_inspector(img, w, h);
	draw_statusbar(img, w, h);
	if(dlg_mode != 0)
		draw_dialog(img, w, h);

	win.image.draw(win.image.r, img, nil, (0, 0));
	display.image.flush(Draw->Flushnow);
}

draw_shelf(img: ref Image, w: int)
{
	img.draw(Rect((0, 0), (w, SHELF_H)), c_shelf, nil, (0, 0));
	img.draw(Rect((0, SHELF_H - 1), (w, SHELF_H)), c_border, nil, (0, 0));

	# Action buttons on right
	ry := 13; bh := 28;
	rw := f_smbd.width("Refresh") + 18;
	dw := f_smbd.width("Delete") + 18;
	rnw := f_smbd.width("Rename") + 18;
	nw := f_smbd.width("+ Folder") + 18;
	r_btn_ref = draw_btn(img, w - 10 - rw, ry, bh, "Refresh", 0, 0);
	r_btn_del = draw_btn(img, r_btn_ref.min.x - 6 - dw, ry, bh, "Delete", 0, 1);
	r_btn_ren = draw_btn(img, r_btn_del.min.x - 6 - rnw, ry, bh, "Rename", 0, 0);
	r_btn_new = draw_btn(img, r_btn_ren.min.x - 6 - nw, ry, bh, "+ Folder", 1, 0);

	# NeXTSTEP Shelf wells on left
	curp := current_path();
	x := 10;
	for(i := 0; i < len shelf_items; i++){
		si := shelf_items[i];
		sw := f_smbd.width(si.label) + 22;
		if(sw < 48) sw = 48;
		if(x + sw > r_btn_new.min.x - 10){
			si.r = Rect((0, 0), (0, 0));
			continue;
		}
		r := Rect((x, 8), (x + sw, SHELF_H - 8));
		si.r = r;
		act := (curp == si.path) || (si.path != "/" && len curp > len si.path && curp[0:len si.path] == si.path && curp[len si.path] == '/');
		bg := c_bg; bdr := c_border; fg := c_ink;
		if(act){ bg = c_bluebg; bdr = c_blue; fg = c_blue; }
		img.draw(r, bg, nil, (0, 0));
		img.border(r, 1, bdr, (0, 0));
		tx := x + (sw - f_smbd.width(si.label)) / 2;
		img.text((tx, r.min.y + (r.dy() - f_smbd.height) / 2), fg, (0, 0), f_smbd, si.label);
		x += sw + 6;
	}
}

draw_pathbar(img: ref Image, w: int)
{
	y0 := SHELF_H; y1 := y0 + PATH_H;
	img.draw(Rect((0, y0), (w, y1)), c_pathbg, nil, (0, 0));
	img.draw(Rect((0, y1 - 1), (w, y1)), c_border, nil, (0, 0));
	p := current_path();
	img.text((12, y0 + (PATH_H - f_smbd.height) / 2), c_ink, (0, 0), f_smbd, clip_str(p, f_smbd, w - 24));
}

draw_columns_and_inspector(img: ref Image, w, h: int)
{
	y0 := SHELF_H + PATH_H;
	y1 := h - STAT_H;
	vh := y1 - y0;

	col_area_w := w - INSP_W;
	if(col_area_w < COL_W) col_area_w = COL_W;
	vis_cols := col_area_w / COL_W;
	if(vis_cols < 1) vis_cols = 1;
	actual_col_w := vis_cols * COL_W;

	# Draw Miller columns
	for(vi := 0; vi < vis_cols; vi++){
		ci := first_vis_col + vi;
		x0 := vi * COL_W;
		x1 := x0 + COL_W;
		img.draw(Rect((x0, y0), (x1, y1)), c_bg, nil, (0, 0));
		img.draw(Rect((x1 - 1, y0), (x1, y1)), c_border, nil, (0, 0));
		if(ci >= len cols)
			continue;

		col := cols[ci];
		oldclip := img.clipr;
		img.clipr = Rect((x0, y0), (x1 - 1, y1));

		if(len col.ents == 0){
			img.text((x0 + 12, y0 + 14), c_muted, (0, 0), f_sm, "(empty folder)");
		} else {
			for(ri := 0; ri < len col.ents; ri++){
				ry0 := y0 + ri * ROW_H - col.scroll;
				ry1 := ry0 + ROW_H;
				if(ry1 <= y0 || ry0 >= y1) continue;

				e := col.ents[ri];
				is_sel := (ri == col.sel);
				fg := c_ink;
				chv_fg := c_muted;
				if(is_sel){
					if(ci == active_col){
						img.draw(Rect((x0, ry0), (x1 - SB_W - 1, ry1)), c_blue, nil, (0, 0));
						fg = c_bg; chv_fg = c_bg;
					} else {
						img.draw(Rect((x0, ry0), (x1 - SB_W - 1, ry1)), c_ancbg, nil, (0, 0));
						fg = c_ink; chv_fg = c_body;
					}
				} else if(e.is_app){
					fg = c_purple;
				} else if(e.is_dir){
					fg = c_ink;
				} else {
					fg = c_body;
				}

				# Small NeXTSTEP folder/app/file glyph
				gx := x0 + 8;
				gy := ry0 + 6;
				if(e.is_app){
					img.draw(Rect((gx, gy), (gx + 12, gy + 12)), c_purplebg, nil, (0, 0));
					img.border(Rect((gx, gy), (gx + 12, gy + 12)), 1, c_purple, (0, 0));
				} else if(e.is_dir){
					img.draw(Rect((gx, gy + 2), (gx + 12, gy + 12)), c_bluebg, nil, (0, 0));
					img.border(Rect((gx, gy + 2), (gx + 12, gy + 12)), 1, c_blue, (0, 0));
					img.draw(Rect((gx, gy), (gx + 6, gy + 3)), c_blue, nil, (0, 0));
				} else {
					img.draw(Rect((gx + 1, gy), (gx + 11, gy + 13)), c_pathbg, nil, (0, 0));
					img.border(Rect((gx + 1, gy), (gx + 11, gy + 13)), 1, c_border, (0, 0));
				}

				tx := x0 + 26;
				maxtw := COL_W - 48;
				f := f_ui;
				if(e.is_dir || e.is_app) f = f_uibd;
				ty := ry0 + (ROW_H - f.height) / 2;
				img.text((tx, ty), fg, (0, 0), f, clip_str(e.name, f, maxtw));

				if(e.is_dir && !e.is_app)
					img.text((x1 - SB_W - 14, ry0 + (ROW_H - f_smbd.height) / 2), chv_fg, (0, 0), f_smbd, ">");
			}

			# Column scrollbar
			tot_h := len col.ents * ROW_H;
			if(tot_h > vh && vh > 20){
				sbx := x1 - SB_W - 1;
				img.draw(Rect((sbx, y0), (x1 - 1, y1)), c_pathbg, nil, (0, 0));
				th := vh * vh / tot_h;
				if(th < 20) th = 20;
				sy := y0 + col.scroll * (vh - th) / (tot_h - vh);
				img.draw(Rect((sbx + 1, sy), (x1 - 2, sy + th)), c_border, nil, (0, 0));
			}
		}
		img.clipr = oldclip;
	}

	# Draw Inspector / Preview Pane on right
	ix0 := actual_col_w;
	iw := w - ix0;
	draw_inspector(img, ix0, y0, iw, vh);
}

draw_inspector(img: ref Image, x0, y0, iw, ih: int)
{
	r_insp_open = Rect((0, 0), (0, 0));
	r_insp_edit = Rect((0, 0), (0, 0));
	r_insp_copy = Rect((0, 0), (0, 0));
	r_insp_del  = Rect((0, 0), (0, 0));

	img.draw(Rect((x0, y0), (x0 + iw, y0 + ih)), c_pathbg, nil, (0, 0));
	(e, path) := selected_entry();
	if(e == nil){
		img.text((x0 + 16, y0 + 20), c_muted, (0, 0), f_ui, "No selection");
		return;
	}

	oldclip := img.clipr;
	img.clipr = Rect((x0, y0), (x0 + iw, y0 + ih));

	# Large type badge + filename
	kind := file_kind(e);
	bbg := c_bluebg; bfg := c_blue;
	if(e.is_app){ bbg = c_purplebg; bfg = c_purple; }
	else if(kind == "Sheet" || kind == "Data"){ bbg = c_greenbg; bfg = c_green; }
	else if(kind == "PDF" || kind == "EPUB"){ bbg = c_amberbg; bfg = c_amber; }

	bw := f_smbd.width(kind) + 18;
	br := Rect((x0 + 14, y0 + 14), (x0 + 14 + bw, y0 + 38));
	img.draw(br, bbg, nil, (0, 0));
	img.border(br, 1, bfg, (0, 0));
	img.text((br.min.x + 9, br.min.y + (24 - f_smbd.height) / 2), bfg, (0, 0), f_smbd, kind);

	img.text((x0 + 14, y0 + 48), c_ink, (0, 0), f_big, clip_str(e.name, f_big, iw - 28));

	# Metadata table
	my := y0 + 76;
	meta := array[] of {
		("Size",  fmt_size(e.length)),
		("Mode",  fmt_mode(e.mode)),
		("Date",  fmt_date(e.mtime)),
		("Owner", e.uid),
	};
	if(e.is_dir) meta[0] = ("Type", kind);
	for(i := 0; i < len meta; i++){
		(mk, mv) := meta[i];
		img.text((x0 + 14, my), c_muted, (0, 0), f_sm, mk);
		img.text((x0 + 70, my), c_ink, (0, 0), f_sm, clip_str(mv, f_sm, iw - 84));
		my += 20;
	}

	# Action buttons
	by := my + 8;
	olbl := "Open";
	if(e.is_app) olbl = "Launch";
	r_insp_open = draw_btn(img, x0 + 14, by, 26, olbl, 1, 0);
	nx := r_insp_open.max.x + 6;
	if(!e.is_dir){
		r_insp_edit = draw_btn(img, nx, by, 26, "Edit", 0, 0);
		nx = r_insp_edit.max.x + 6;
	}
	r_insp_copy = draw_btn(img, nx, by, 26, "Copy Path", 0, 0);

	# Text Preview box
	py0 := by + 38;
	py1 := y0 + ih - 12;
	if(insp_is_text && insp_lines != nil && py1 - py0 > 40){
		img.draw(Rect((x0 + 14, py0), (x0 + iw - 14, py1)), c_bg, nil, (0, 0));
		img.border(Rect((x0 + 14, py0), (x0 + iw - 14, py1)), 1, c_border, (0, 0));
		ly := py0 + 8;
		lh := f_mono.height + 3;
		for(k := 0; k < len insp_lines && ly + f_mono.height < py1 - 4; k++){
			img.text((x0 + 22, ly), c_body, (0, 0), f_mono, clip_str(insp_lines[k], f_mono, iw - 44));
			ly += lh;
		}
	} else if(e.is_dir && !e.is_app){
		img.text((x0 + 14, py0), c_muted, (0, 0), f_sm, "Press Right or click next column to browse.");
	} else if(!e.is_dir && !insp_is_text){
		img.text((x0 + 14, py0), c_muted, (0, 0), f_sm, "Binary file — click Open to launch.");
	}
	img.clipr = oldclip;
}

draw_statusbar(img: ref Image, w, h: int)
{
	y0 := h - STAT_H;
	img.draw(Rect((0, y0), (w, h)), c_shelf, nil, (0, 0));
	img.draw(Rect((0, y0), (w, y0 + 1)), c_border, nil, (0, 0));
	ty := y0 + (STAT_H - f_sm.height) / 2;
	img.text((12, ty), c_muted, (0, 0), f_sm, clip_str(status_msg, f_sm, w / 2));
	hint := "Arrows: Navigate   Enter: Open   N: New Folder   R: Refresh   Q: Quit";
	hw := f_sm.width(hint);
	if(w - 12 - hw > w / 2 + 12)
		img.text((w - 12 - hw, ty), c_muted, (0, 0), f_sm, hint);
}

draw_dialog(img: ref Image, w, h: int)
{
	pw := 420; ph := 156;
	px := (w - pw) / 2; py := (h - ph) / 2;
	r_dlg_box = Rect((px, py), (px + pw, py + ph));
	img.draw(Rect((px + 4, py + 4), (px + pw + 4, py + ph + 4)), c_border, nil, (0, 0));
	img.draw(r_dlg_box, c_bg, nil, (0, 0));
	img.border(r_dlg_box, 2, c_blue, (0, 0));

	title := "New Folder";
	oklbl := "Create";
	is_del := 0;
	if(dlg_mode == 2){ title = "Rename"; oklbl = "Rename"; }
	else if(dlg_mode == 3){ title = "Delete"; oklbl = "Delete"; is_del = 1; }

	img.draw(Rect((px + 2, py + 2), (px + pw - 2, py + 32)), c_blue, nil, (0, 0));
	img.text((px + 12, py + 8), c_bg, (0, 0), f_uibd, title);

	if(dlg_mode == 3){
		msg := "Delete \"" + dlg_buf + "\"?";
		img.text((px + 14, py + 52), c_ink, (0, 0), f_ui, clip_str(msg, f_ui, pw - 28));
	} else {
		er := Rect((px + 14, py + 48), (px + pw - 14, py + 78));
		img.draw(er, c_pathbg, nil, (0, 0));
		img.border(er, 1, c_blue, (0, 0));
		img.text((er.min.x + 8, er.min.y + 6), c_ink, (0, 0), f_ui, dlg_buf + "_");
	}
	if(dlg_err != "")
		img.text((px + 14, py + 86), c_red, (0, 0), f_sm, clip_str(dlg_err, f_sm, pw - 28));

	cw := f_smbd.width("Cancel") + 18;
	ow := f_smbd.width(oklbl) + 18;
	r_dlg_ok = draw_btn(img, px + pw - 14 - ow, py + ph - 38, 28, oklbl, !is_del, is_del);
	r_dlg_cancel = draw_btn(img, r_dlg_ok.min.x - 8 - cw, py + ph - 38, 28, "Cancel", 0, 0);
}

# --- CLI Self-Test (-t) ---

run_selftest()
{
	navigate_to("/appl/wm");
	if(len cols < 3){
		sys->fprint(sys->fildes(2), "FAIL navigate_to(/appl/wm): got %d cols\n", len cols);
		raise "fail:test";
	}
	if(current_dir() != "/appl/wm" && current_path() != "/appl/wm"){
		sys->fprint(sys->fildes(2), "FAIL path: dir=%q path=%q\n", current_dir(), current_path());
		raise "fail:test";
	}
	e1 := ref Entry("sheet.b", 0, 0, big 100, 8r644, 0, "inferno");
	e2 := ref Entry("!Sheet", 1, 1, big 0, Sys->DMDIR|8r755, 0, "inferno");
	if(file_kind(e1) != "Limbo" || file_kind(e2) != "!App"){
		sys->fprint(sys->fildes(2), "FAIL file_kind: %q / %q\n", file_kind(e1), file_kind(e2));
		raise "fail:test";
	}
	sys->print("wm/browser: self-test passed (%d Miller cols for /appl/wm, %d entries)\n",
		len cols, len cols[len cols - 1].ents);
}
