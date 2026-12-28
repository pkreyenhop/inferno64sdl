implement WmLauncher;

#
# wm/launcher — Omarchy-style Keyboard App Starter (Ctrl+Space)
#   - Discovers all apps from /lib/wmsetup (and /Apps/!*)
#   - Prefix matching first: typing "a" shows all apps starting with "a";
#     if "Acme" is the only match, it is selected immediately and Enter launches it.
#   - Falls back to substring matching when no prefix matches.
#   - Keys: type to filter, Up/Down/Tab move selection, Enter launch, Esc/Ctrl+Space close.
#

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Font, Image, Point, Rect: import draw;
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "readdir.m";
	readdir: Readdir;
include "sh.m";
include "tk.m";
include "wmclient.m";
	wmclient: Wmclient;
	Window: import wmclient;
include "keyboard.m";

WmLauncher: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

WMSETUP_PATH: con "/lib/wmsetup";
APPS_DIR:     con "/Apps";
LOCK_FILE:    con "/tmp/launcher.open";

# Layout
WIN_W:   con 520;
WIN_H:   con 420;
INP_H:   con 52;
ROW_H:   con 34;
STAT_H:  con 28;

# Palette (Neutral Modern Light)
C_BG:      con int 16rffffffff;
C_INPBG:   con int 16rf8fafcff;
C_BARBG:   con int 16rf4f4f5ff;
C_BORDER:  con int 16rcbd5e1ff;
C_GRID:    con int 16re4e4e7ff;
C_INK:     con int 16r09090bff;
C_MUTED:   con int 16r64748bff;
C_BLUE:    con int 16r2563ebff;
C_BLUEBG:  con int 16rdbeafeff;
C_TAGBG:   con int 16rf1f5f9ff;

AppEntry: adt {
	name:     string;
	category: string;
	cmd:      string;
	lname:    string;
	lcat:     string;
};

# Graphics
display: ref Display;
f_inp, f_ui, f_uibd, f_sm: ref Font;
c_bg, c_inpbg, c_barbg, c_border, c_grid: ref Image;
c_ink, c_muted, c_blue, c_bluebg, c_tagbg: ref Image;
bufimg: ref Image;
bufw := 0;
bufh := 0;

# State
all_apps: array of ref AppEntry;
filtered: array of ref AppEntry;
query := "";
sel := 0;
scroll := 0;

# --- String Helpers ---

tolower(s: string): string
{
	out := "";
	for(i := 0; i < len s; i++){
		c := s[i];
		if(c >= 'A' && c <= 'Z') c += 'a' - 'A';
		out[len out] = c;
	}
	return out;
}

trim(s: string): string
{
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\r' || s[i] == '\n')) i++;
	j := len s;
	while(j > i && (s[j - 1] == ' ' || s[j - 1] == '\t' || s[j - 1] == '\r' || s[j - 1] == '\n')) j--;
	return s[i:j];
}

startswith(s, pfx: string): int
{
	if(len pfx > len s) return 0;
	return s[0:len pfx] == pfx;
}

contains(hay, needle: string): int
{
	nh := len hay;
	nn := len needle;
	if(nn == 0) return 1;
	if(nn > nh) return 0;
	for(i := 0; i <= nh - nn; i++)
		if(hay[i:i + nn] == needle)
			return 1;
	return 0;
}

# --- App Discovery (/lib/wmsetup + /Apps/!*) ---

next_token(s: string, pos: int): (string, int)
{
	n := len s;
	while(pos < n && (s[pos] == ' ' || s[pos] == '\t'))
		pos++;
	if(pos >= n)
		return ("", pos);
	if(s[pos] == '\''){
		pos++;
		out := "";
		while(pos < n){
			if(s[pos] == '\''){
				if(pos + 1 < n && s[pos + 1] == '\''){
					out[len out] = '\'';
					pos += 2;
				}else{
					pos++;
					break;
				}
			}else{
				out[len out] = s[pos++];
			}
		}
		return (out, pos);
	}
	if(s[pos] == '{'){
		pos++;
		depth := 1;
		start := pos;
		while(pos < n && depth > 0){
			if(s[pos] == '{') depth++;
			else if(s[pos] == '}') depth--;
			pos++;
		}
		end := pos - 1;
		if(end < start) end = start;
		return (s[start:end], pos);
	}
	start := pos;
	while(pos < n && s[pos] != ' ' && s[pos] != '\t')
		pos++;
	return (s[start:pos], pos);
}

has_app(listp: list of ref AppEntry, lname: string): int
{
	for(l := listp; l != nil; l = tl l)
		if((hd l).lname == lname)
			return 1;
	return 0;
}

load_apps(): array of ref AppEntry
{
	acc: list of ref AppEntry;

	ib := bufio->open(WMSETUP_PATH, Bufio->OREAD);
	if(ib != nil){
		while((line := ib.gets('\n')) != nil){
			ln := trim(line);
			if(len ln < 5 || ln[0] == '#') continue;
			(kw, p) := next_token(ln, 0);
			if(kw != "menu") continue;
			(t1, p1) := next_token(ln, p);
			(t2, p2) := next_token(ln, p1);
			(t3, nil) := next_token(ln, p2);
			if(t1 == "" && t2 == "") continue;	# separator line
			cat := "";
			name := "";
			cmd := "";
			if(t3 != ""){
				cat = t1;
				name = t2;
				cmd = t3;
			}else if(t2 != ""){
				name = t1;
				cmd = t2;
			}else{
				continue;
			}
			if(name == "" || cmd == "") continue;
			lname := tolower(name);
			acc = ref AppEntry(name, cat, cmd, lname, tolower(cat)) :: acc;
		}
		ib.close();
	}

	# Also include any /Apps/!* bundles not already present in wmsetup
	if(readdir != nil){
		(ds, n) := readdir->init(APPS_DIR, Readdir->NAME);
		for(i := 0; i < n; i++){
			d := ds[i];
			if((d.mode & Sys->DMDIR) == 0 || len d.name < 2 || d.name[0] != '!')
				continue;
			nm := d.name[1:];
			lnm := tolower(nm);
			if(!has_app(acc, lnm))
				acc = ref AppEntry(nm, "Apps", "/lib/wmapp /Apps/" + d.name, lnm, "apps") :: acc;
		}
	}

	# Reverse into stable order, then sort alphabetically by name
	cnt := len acc;
	arr := array[cnt] of ref AppEntry;
	for(i := cnt - 1; i >= 0; i--){
		arr[i] = hd acc;
		acc = tl acc;
	}
	for(i = 1; i < cnt; i++){
		cur := arr[i];
		j := i - 1;
		while(j >= 0 && arr[j].lname > cur.lname){
			arr[j + 1] = arr[j];
			j--;
		}
		arr[j + 1] = cur;
	}
	return arr;
}

update_filter()
{
	q := tolower(trim(query));
	if(len q == 0){
		filtered = all_apps;
		sel = 0;
		scroll = 0;
		return;
	}

	# Pass 1: Prefix matches on app name (e.g. "a" -> all apps starting with "a")
	pfx: list of ref AppEntry;
	for(i := 0; i < len all_apps; i++){
		a := all_apps[i];
		if(startswith(a.lname, q))
			pfx = a :: pfx;
	}
	if(pfx != nil){
		n := len pfx;
		filtered = array[n] of ref AppEntry;
		for(i = n - 1; i >= 0; i--){
			filtered[i] = hd pfx;
			pfx = tl pfx;
		}
		sel = 0;
		scroll = 0;
		return;
	}

	# Pass 2: Fallback substring match on app name or category
	sub: list of ref AppEntry;
	for(i = 0; i < len all_apps; i++){
		a := all_apps[i];
		if(contains(a.lname, q) || contains(a.lcat, q))
			sub = a :: sub;
	}
	n := len sub;
	filtered = array[n] of ref AppEntry;
	for(i = n - 1; i >= 0; i--){
		filtered[i] = hd sub;
		sub = tl sub;
	}
	sel = 0;
	scroll = 0;
}

# --- Launching Selected App ---

launch_cmd(ctxt: ref Draw->Context, cmd: string)
{
	sys->pctl(Sys->NEWPGRP | Sys->FORKNS, nil);
	sh := load Sh Sh->PATH;
	if(sh == nil) return;
	script := "load std; home=/usr/^\"{cat /dev/user}; fn wmapp { /lib/wmapp $* & }; fn wmrun { $* & }; " + cmd;
	sh->run(ctxt, "/dis/sh.dis" :: "-c" :: script :: nil);
}

# --- Rendering ---

load_font(path: string): ref Font
{
	f := Font.open(display, path);
	if(f != nil) return f;
	f = Font.open(display, "/fonts/vera/vera/vera.14.font");
	if(f != nil) return f;
	return Font.open(display, "*default*");
}

init_resources()
{
	f_inp  = load_font("/fonts/vera/verabd/verabd.18.font");
	f_uibd = load_font("/fonts/vera/verabd/verabd.14.font");
	f_ui   = load_font("/fonts/vera/vera/vera.14.font");
	f_sm   = load_font("/fonts/vera/vera/vera.12.font");

	c_bg     = display.color(C_BG);
	c_inpbg  = display.color(C_INPBG);
	c_barbg  = display.color(C_BARBG);
	c_border = display.color(C_BORDER);
	c_grid   = display.color(C_GRID);
	c_ink    = display.color(C_INK);
	c_muted  = display.color(C_MUTED);
	c_blue   = display.color(C_BLUE);
	c_bluebg = display.color(C_BLUEBG);
	c_tagbg  = display.color(C_TAGBG);
}

ensure_sel_visible(h: int)
{
	list_h := h - INP_H - STAT_H;
	vis := list_h / ROW_H;
	if(vis < 1) vis = 1;
	if(sel < scroll) scroll = sel;
	if(sel >= scroll + vis) scroll = sel - vis + 1;
	if(scroll < 0) scroll = 0;
}

redraw(win: ref Window)
{
	wimg := win.image;
	if(wimg == nil) return;
	wr := wimg.r;
	w := wr.dx();
	h := wr.dy();
	if(w < 160 || h < 120) return;

	if(bufimg == nil || bufw != w || bufh != h){
		bufimg = display.newimage(Rect((0, 0), (w, h)), wimg.chans, 0, Draw->White);
		bufw = w; bufh = h;
	}
	img := bufimg;
	if(img == nil) return;

	img.draw(Rect((0, 0), (w, h)), c_bg, nil, (0, 0));

	# Search input header
	img.draw(Rect((0, 0), (w, INP_H)), c_inpbg, nil, (0, 0));
	img.draw(Rect((0, INP_H - 1), (w, INP_H)), c_border, nil, (0, 0));
	img.text((16, (INP_H - f_inp.height) / 2), c_blue, (0, 0), f_inp, ">");
	qtxt := query + "_";
	qcol := c_ink;
	if(len query == 0){
		qtxt = "Type to launch app...";
		qcol = c_muted;
	}
	img.text((38, (INP_H - f_inp.height) / 2), qcol, (0, 0), f_inp, qtxt);

	# Match count badge on right of input bar
	cnt_s := sys->sprint("%d", len filtered);
	cw := f_sm.width(cnt_s) + 14;
	cr := Rect((w - 14 - cw, (INP_H - 22) / 2), (w - 14, (INP_H + 22) / 2));
	img.draw(cr, c_tagbg, nil, (0, 0));
	img.border(cr, 1, c_border, (0, 0));
	img.text((cr.min.x + 7, cr.min.y + (22 - f_sm.height) / 2), c_muted, (0, 0), f_sm, cnt_s);

	# Filtered app rows
	ensure_sel_visible(h);
	list_y0 := INP_H;
	list_y1 := h - STAT_H;
	if(len filtered == 0){
		img.text((18, list_y0 + 18), c_muted, (0, 0), f_ui, "No matching apps");
	}else{
		y := list_y0;
		for(i := scroll; i < len filtered && y + ROW_H <= list_y1; i++){
			a := filtered[i];
			r := Rect((0, y), (w, y + ROW_H));
			if(i == sel){
				img.draw(r, c_bluebg, nil, (0, 0));
				img.draw(Rect((0, y), (4, y + ROW_H)), c_blue, nil, (0, 0));
				img.text((16, y + (ROW_H - f_uibd.height) / 2), c_blue, (0, 0), f_uibd, a.name);
			}else{
				img.text((16, y + (ROW_H - f_ui.height) / 2), c_ink, (0, 0), f_ui, a.name);
			}
			if(len a.category > 0){
				tw := f_sm.width(a.category) + 12;
				tr := Rect((w - 14 - tw, y + 7), (w - 14, y + ROW_H - 7));
				img.draw(tr, c_tagbg, nil, (0, 0));
				img.border(tr, 1, c_grid, (0, 0));
				img.text((tr.min.x + 6, tr.min.y + (tr.dy() - f_sm.height) / 2), c_muted, (0, 0), f_sm, a.category);
			}
			img.draw(Rect((12, y + ROW_H - 1), (w - 12, y + ROW_H)), c_grid, nil, (0, 0));
			y += ROW_H;
		}
	}

	# Status bar
	img.draw(Rect((0, list_y1), (w, h)), c_barbg, nil, (0, 0));
	img.draw(Rect((0, list_y1), (w, list_y1 + 1)), c_border, nil, (0, 0));
	img.text((14, list_y1 + (STAT_H - f_sm.height) / 2), c_muted, (0, 0), f_sm,
		"Enter: Launch   Up/Down: Select   Esc / Ctrl+Space: Close");

	wimg.draw(wr, img, nil, (0, 0));
	display.image.flush(Draw->Flushnow);
}

# --- Self-Test (-t) ---

run_selftest()
{
	all_apps = load_apps();
	if(len all_apps < 10){
		sys->fprint(sys->fildes(2), "wm/launcher: expected >=10 apps from /lib/wmsetup, got %d\n", len all_apps);
		raise "fail:test";
	}
	query = "ac";
	update_filter();
	if(len filtered != 1 || filtered[0].name != "Acme"){
		sys->fprint(sys->fildes(2), "wm/launcher: expected 'ac' -> Acme, got %d matches\n", len filtered);
		raise "fail:test";
	}
	query = "a";
	update_filter();
	if(len filtered < 1 || !startswith(filtered[0].lname, "a")){
		sys->fprint(sys->fildes(2), "wm/launcher: prefix 'a' failed\n");
		raise "fail:test";
	}
	query = "imp";
	update_filter();
	if(len filtered != 1 || filtered[0].name != "Improv"){
		sys->fprint(sys->fildes(2), "wm/launcher: expected 'imp' -> Improv\n");
		raise "fail:test";
	}
	sys->print("wm/launcher: self-test passed (%d apps discovered, prefix 'a'/'ac'/'imp' verified)\n", len all_apps);
}

# --- Entry Point ---

init(ctxt: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
	readdir = load Readdir Readdir->PATH;
	if(bufio == nil){
		sys->fprint(sys->fildes(2), "wm/launcher: cannot load bufio\n");
		raise "fail:load";
	}

	if(argv != nil && tl argv != nil && hd tl argv == "-t"){
		run_selftest();
		return;
	}

	sys->pctl(Sys->NEWPGRP | Sys->FORKNS, nil);

	draw = load Draw Draw->PATH;
	wmclient = load Wmclient Wmclient->PATH;
	if(draw == nil || wmclient == nil){
		sys->fprint(sys->fildes(2), "wm/launcher: cannot load draw/wmclient\n");
		raise "fail:load";
	}
	wmclient->init();
	if(ctxt == nil)
		ctxt = wmclient->makedrawcontext();
	if(ctxt == nil){
		sys->fprint(sys->fildes(2), "wm/launcher: no draw context\n");
		raise "fail:nodraw";
	}
	display = ctxt.display;
	init_resources();

	all_apps = load_apps();
	update_filter();

	win := wmclient->window(ctxt, "Launcher", Wmclient->Appl);
	sz := win.displayr.size();
	ww := WIN_W;
	wh := WIN_H;
	if(ww > sz.x - 40) ww = sz.x - 40;
	if(wh > sz.y - 60) wh = sz.y - 60;
	x0 := (sz.x - ww) / 2;
	y0 := (sz.y - wh) / 3;
	if(x0 < 0) x0 = 0;
	if(y0 < 0) y0 = 0;
	win.reshape(Rect((x0, y0), (x0 + ww, y0 + wh)));
	win.onscreen("exact");
	win.startinput("kbd" :: "ptr" :: nil);

	lfd := sys->create(LOCK_FILE, Sys->OWRITE, 8r666);
	lfd = nil;

	redraw(win);

	prev_b := 0;
	for(;;) alt{
	ctl := <-win.ctl or
	ctl = <-win.ctxt.ctl =>
		if(ctl == "exit"){
			sys->remove(LOCK_FILE);
			win.wmctl("exit");
			exit;
		}
		oldimg := win.image;
		win.wmctl(ctl);
		if(win.image != nil && (win.image != oldimg || win.image.r.dx() != bufw || win.image.r.dy() != bufh))
			redraw(win);

	p := <-win.ctxt.ptr =>
		if(!win.pointer(*p) && win.image != nil){
			r := win.image.r;
			ly := p.xy.y - r.min.y;
			if((p.buttons & 1) && !(prev_b & 1)){
				if(ly >= INP_H && ly < r.dy() - STAT_H){
					idx := scroll + (ly - INP_H) / ROW_H;
					if(idx >= 0 && idx < len filtered){
						cmd := filtered[idx].cmd;
						sys->remove(LOCK_FILE);
						spawn launch_cmd(ctxt, cmd);
						sys->sleep(50);
						win.wmctl("exit");
						exit;
					}
				}
			}else if(((p.buttons & 8) && !(prev_b & 8)) || ((p.buttons & 16) && !(prev_b & 16))){
				if(p.buttons & 8){ if(scroll > 0) scroll--; }
				else if(scroll + 1 < len filtered) scroll++;
				redraw(win);
			}
			prev_b = p.buttons;
		}

	c := <-win.ctxt.kbd =>
		case c {
		Keyboard->Esc or (Keyboard->APP | ' ') or 0 =>
			sys->remove(LOCK_FILE);
			win.wmctl("exit");
			exit;
		'\n' or '\r' =>
			if(len filtered > 0 && sel >= 0 && sel < len filtered){
				cmd := filtered[sel].cmd;
				sys->remove(LOCK_FILE);
				spawn launch_cmd(ctxt, cmd);
				sys->sleep(50);
				win.wmctl("exit");
				exit;
			}
		Keyboard->Up or 16 =>
			if(sel > 0){ sel--; redraw(win); }
		Keyboard->Down or 14 or '\t' =>
			if(sel + 1 < len filtered){ sel++; redraw(win); }
		'\b' or 127 =>
			if(len query > 0){
				query = query[0:len query - 1];
				update_filter();
				redraw(win);
			}
		Keyboard->APP | 'c' =>
			wmclient->snarfput(query);
		(Keyboard->APP | 'v') or 22 =>
			sn := wmclient->snarfget();
			if(sn != nil){
				for(i := 0; i < len sn; i++){
					ch := sn[i];
					if(ch == '\n' || ch == '\r') break;
					if(ch >= 32 && ch < 127)
						query[len query] = ch;
				}
				update_filter();
				redraw(win);
			}
		21 =>
			query = "";
			update_filter();
			redraw(win);
		* =>
			if(c >= 32 && c < 127){
				query[len query] = c;
				update_filter();
				redraw(win);
			}
		}
	}
}
