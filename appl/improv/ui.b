implement UI;

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Image, Font, Point, Rect: import draw;
include "tk.m";
include "wmclient.m";
	wmclient: Wmclient;
	Window: import wmclient;
include "readdir.m";
	readdir: Readdir;
include "model.m";
	M: Model;
	Val, Cell, Sheet, NamedRange, CellOverride, Scenario, Book, CmpRow: import M;
	VEMPTY, VNUM, VSTR, VNA, VERR: import M;
include "formula.m";
include "io.m";
	IO: SheetIO;
include "ui.m";

c_bg, c_herobg, c_dimbg, c_tile, c_hdr, c_altrow, c_grid, c_border: ref Image;
c_text, c_muted, c_red, c_amber, c_sel, c_selbg, c_rngbg, c_tab, c_tabact, c_editbg, c_sb, c_thumb: ref Image;
font, uifont, hdrfont, smfont: ref Font;
bufimg: ref Image;
bufw, bufh: int;

init(m: Model, io: SheetIO)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	readdir = load Readdir Readdir->PATH;
	M = m;
	IO = io;
}

new_state(): ref State
{
	return ref State(
		0, 0, 0, "", 0, 0, 0, "", 0, 0, "", 0, "", "", 0, 0,
		0, "", "/usr/inferno", nil, 0, 0, 0,
		0, 0, 0, 0, nil,
		Rect((0,0),(0,0)), Rect((0,0),(0,0)), Rect((0,0),(0,0)), Rect((0,0),(0,0)), Rect((0,0),(0,0)), Rect((0,0),(0,0)),
		Rect((0,0),(0,0)), Rect((0,0),(0,0)), Rect((0,0),(0,0)), Rect((0,0),(0,0)), Rect((0,0),(0,0)),
		Rect((0,0),(0,0)), Rect((0,0),(0,0)), Rect((0,0),(0,0)),
		nil, nil,
		Rect((0,0),(0,0)), Rect((0,0),(0,0)), Rect((0,0),(0,0)), Rect((0,0),(0,0)), Rect((0,0),(0,0)),
		Rect((0,0),(0,0)), Rect((0,0),(0,0)), Rect((0,0),(0,0)), Rect((0,0),(0,0)),
		Rect((0,0),(0,0)), Rect((0,0),(0,0)), Rect((0,0),(0,0)), Rect((0,0),(0,0)), Rect((0,0),(0,0)), Rect((0,0),(0,0))
	);
}

initcolors(d: ref Display)
{
	c_bg     = d.white;
	c_herobg = d.color(int 16rf8fafcff);
	c_dimbg  = d.color(int 16rf1f5f9ff);
	c_tile   = d.color(int 16r1e293bff);
	c_hdr    = d.color(int 16rf1f5f9ff);
	c_altrow = d.color(int 16rfafafaff);
	c_grid   = d.color(int 16re4e4e7ff);
	c_border = d.color(int 16rcbd5e1ff);
	c_text   = d.color(int 16r09090bff);
	c_muted  = d.color(int 16r64748bff);
	c_red    = d.color(int 16rdc2626ff);
	c_amber  = d.color(int 16rd97706ff);
	c_sel    = d.color(int 16r2563ebff);
	c_selbg  = d.color(int 16rdbeafeff);
	c_rngbg  = d.color(int 16reff6ffff);
	c_tab    = d.color(int 16rf4f4f5ff);
	c_tabact = d.white;
	c_editbg = d.color(int 16rfef3c7ff);
	c_sb     = d.color(int 16rf4f4f5ff);
	c_thumb  = d.color(int 16rcbd5e1ff);
	bufimg   = nil;
	bufw = 0; bufh = 0;

	font = Font.open(d, "/fonts/vera/vera/vera.14.font");
	if(font == nil) font = Font.open(d, "/fonts/pelm/unicode.8.font");
	uifont = Font.open(d, "/fonts/vera/verabd/verabd.14.font");
	if(uifont == nil) uifont = font;
	hdrfont = Font.open(d, "/fonts/vera/verabd/verabd.12.font");
	if(hdrfont == nil) hdrfont = uifont;
	smfont = Font.open(d, "/fonts/vera/vera/vera.12.font");
	if(smfont == nil) smfont = font;
}

bufsize(): (int, int)
{
	return (bufw, bufh);
}

clipstr(s: string, maxw: int): string
{
	if(len s == 0 || maxw <= 4 || font == nil) return "";
	if(font.width(s) <= maxw) return s;
	lo := 0;
	hi := len s;
	while(lo < hi){
		mid := (lo + hi + 1) / 2;
		if(font.width(s[0:mid]) <= maxw) lo = mid;
		else hi = mid - 1;
	}
	return s[0:lo];
}

clipf(f: ref Font, s: string, maxw: int): string
{
	if(len s == 0 || maxw <= 4 || f == nil) return "";
	if(f.width(s) <= maxw) return s;
	lo := 0;
	hi := len s;
	while(lo < hi){
		mid := (lo + hi + 1) / 2;
		if(f.width(s[0:mid]) <= maxw) lo = mid;
		else hi = mid - 1;
	}
	return s[0:lo];
}

base_of_path(p: string): string
{
	for(i := len p - 1; i >= 0; i--)
		if(p[i] == '/') return p[i+1:];
	return p;
}

# ---------------------------------------------------------------------------
# Content-aware column auto-sizing
# ---------------------------------------------------------------------------

autofit_sheet(sh: ref Sheet)
{
	if(font == nil || hdrfont == nil) return;
	nc := sh.ncols;
	if(nc < 12) nc = 12;
	sh.colw = array[nc] of int;
	maxcap := 440;
	if(sh.ncols <= 1) maxcap = 1400;

	sheet_has_data := 0;
	for(c := 0; c < nc; c++){
		best := 0;
		has_data := 0;
		for(r := 0; r < sh.nrows && r < len sh.rows; r++){
			if(sh.rows[r] != nil && c < len sh.rows[r] && sh.rows[r][c] != nil){
				s := sh.rows[r][c].disp;
				if(len s > 0){
					has_data = 1;
					sheet_has_data = 1;
					w := font.width(s) + 20;
					if(w > best) best = w;
				}
			}
		}
		if(!has_data){
			sh.colw[c] = 104;
		}else{
			minw := hdrfont.width(M->colname(c)) + 28;
			if(minw < 64) minw = 64;
			if(best < minw) best = minw;
			if(best > maxcap) best = maxcap;
			sh.colw[c] = best;
		}
	}
	if(sheet_has_data && sh.ncols > 1 && sh.colw[0] == 104){
		c0_empty := 1;
		for(r := 0; r < sh.nrows && r < len sh.rows; r++){
			if(sh.rows[r] != nil && len sh.rows[r] > 0 && sh.rows[r][0] != nil && len sh.rows[r][0].disp > 0){
				c0_empty = 0;
				break;
			}
		}
		if(c0_empty) sh.colw[0] = 36;
	}
}

colwidth(sh: ref Sheet, c: int): int
{
	if(sh.colw == nil && font != nil && hdrfont != nil)
		autofit_sheet(sh);
	if(sh.colw != nil && c >= 0 && c < len sh.colw && sh.colw[c] > 0)
		return sh.colw[c];
	return 104;
}

set_colwidth(sh: ref Sheet, c, w: int)
{
	if(c < 0) return;
	if(w < 32) w = 32;
	if(w > 2000) w = 2000;
	if(sh.colw == nil && font != nil && hdrfont != nil)
		autofit_sheet(sh);
	if(sh.colw == nil || c >= len sh.colw){
		nw := c + 16;
		a := array[nw] of int;
		if(sh.colw != nil) a[0:] = sh.colw;
		sh.colw = a;
	}
	sh.colw[c] = w;
}

autofit_col(sh: ref Sheet, c: int)
{
	if(font == nil || hdrfont == nil) return;
	best := hdrfont.width(M->colname(c)) + 28;
	if(best < 64) best = 64;
	for(r := 0; r < sh.nrows && r < len sh.rows; r++){
		if(sh.rows[r] != nil && c < len sh.rows[r] && sh.rows[r][c] != nil){
			s := sh.rows[r][c].disp;
			if(len s > 0){
				w := font.width(s) + 20;
				if(w > best) best = w;
			}
		}
	}
	if(best > 1600) best = 1600;
	set_colwidth(sh, c, best);
}

sel_bounds(st: ref State, sh: ref Sheet): (int, int, int, int)
{
	r0 := st.sel_anc_r; r1 := sh.cur_r;
	if(r0 > r1){ t := r0; r0 = r1; r1 = t; }
	c0 := st.sel_anc_c; c1 := sh.cur_c;
	if(c0 > c1){ t := c0; c0 = c1; c1 = t; }
	return (r0, c0, r1, c1);
}

in_sel(st: ref State, sh: ref Sheet, r, c: int): int
{
	(r0, c0, r1, c1) := sel_bounds(st, sh);
	return r >= r0 && r <= r1 && c >= c0 && c <= c1;
}

cell_color(cl: ref Cell): ref Image
{
	if(cl == nil) return c_text;
	if(cl.val.kind == VERR || cl.val.kind == VNA) return c_red;
	if(cl.val.kind == VNUM && cl.val.num < -1e-9) return c_red;
	return c_text;
}

load_dlg_dir(st: ref State, dir: string)
{
	if(readdir == nil) return;
	(ds, n) := readdir->init(dir, Readdir->NAME);
	if(n < 0) return;
	st.dlg_dir = dir;
	st.dlg_scroll = 0;
	acc: list of ref FileEnt;
	if(dir != "/") acc = ref FileEnt("..", 1) :: acc;
	for(i := 0; i < n; i++){
		d := ds[i];
		isdir := (d.mode & Sys->DMDIR) != 0;
		if(isdir)
			acc = ref FileEnt(d.name, 1) :: acc;
		else if((st.dlg_mode == 3 || st.dlg_mode == 4) && IO->is_import_file(d.name))
			acc = ref FileEnt(d.name, 0) :: acc;
		else if((st.dlg_mode == 1 || st.dlg_mode == 2) && IO->is_native_file(d.name))
			acc = ref FileEnt(d.name, 0) :: acc;
	}
	cnt := len acc;
	st.dlg_ents = array[cnt] of ref FileEnt;
	for(i = cnt - 1; i >= 0; i--){
		st.dlg_ents[i] = hd acc;
		acc = tl acc;
	}
}

ensure_visible(win: ref Window, sh: ref Sheet)
{
	if(win.image == nil) return;
	h := win.image.r.dy();
	grid_h := h - BAR_H - INSP_H - TAB_H - SB_W - HDR_H;
	vis_r := grid_h / ROW_H;
	if(vis_r < 1) vis_r = 1;
	if(sh.cur_r < sh.top_r) sh.top_r = sh.cur_r;
	if(sh.cur_r >= sh.top_r + vis_r) sh.top_r = sh.cur_r - vis_r + 1;
	if(sh.top_r < 0) sh.top_r = 0;

	w := win.image.r.dx() - ROWH_W - SB_W;
	if(sh.cur_c < sh.left_c) sh.left_c = sh.cur_c;
	for(;;){
		x := 0;
		for(c := sh.left_c; c <= sh.cur_c; c++)
			x += colwidth(sh, c);
		if(x <= w || sh.left_c >= sh.cur_c) break;
		sh.left_c++;
	}
}

tab_hit(b: ref Book, lx: int): int
{
	tx := 6;
	for(si := 0; si < len b.sheets; si++){
		tw := hdrfont.width(b.sheets[si].name) + 18;
		if(lx >= tx && lx < tx + tw) return si;
		tx += tw + 3;
	}
	return -1;
}

# ---------------------------------------------------------------------------
# UI Chrome: Toolbar + Improv/Quantrix Dimension Tray + Formula Bar
# ---------------------------------------------------------------------------

draw_btn(img: ref Image, x, y: int, label: string, style: int): Rect
{
	pad := 9;
	tw := hdrfont.width(label);
	bh := 24;
	bw := tw + pad * 2;
	r := Rect((x, y), (x + bw, y + bh));
	bg := c_tabact;
	bdr := c_border;
	fg := c_text;
	if(style == 2){
		bg = c_sel; bdr = c_sel; fg = c_bg;
	}else if(style == 1){
		bg = c_selbg; bdr = c_sel; fg = c_sel;
	}else if(style == 3){
		bg = c_tile; bdr = c_tile; fg = c_bg;
	}
	img.draw(r, bg, nil, (0, 0));
	img.border(r, 1, bdr, (0, 0));
	img.text((x + pad, y + (bh - hdrfont.height) / 2), fg, (0, 0), hdrfont, label);
	return r;
}

draw_top_chrome(img: ref Image, b: ref Book, cur_sheet, w: int, st: ref State)
{
	sh := b.sheets[cur_sheet];

	# Row 1: Main Toolbar (TBAR_H)
	img.draw(Rect((0, 0), (w, TBAR_H)), c_herobg, nil, (0, 0));
	img.draw(Rect((0, TBAR_H - 1), (w, TBAR_H)), c_border, nil, (0, 0));

	by := (TBAR_H - 24) / 2;
	sw := hdrfont.width("Save") + 18;
	ow := hdrfont.width("Open") + 18;
	ew := hdrfont.width("Export") + 18;
	iw := hdrfont.width("Import") + 18;
	nw := hdrfont.width("New") + 18;
	syw := hdrfont.width("Sync 9P") + 18;
	save_st := 2;
	if(st.dlg_mode == 2) save_st = 1;
	st.r_save   = draw_btn(img, w - 8 - sw, by, "Save", save_st);
	st.r_open   = draw_btn(img, st.r_save.min.x - 6 - ow, by, "Open", st.dlg_mode == 1);
	st.r_export = draw_btn(img, st.r_open.min.x - 6 - ew, by, "Export", st.dlg_mode == 3);
	st.r_import = draw_btn(img, st.r_export.min.x - 6 - iw, by, "Import", st.dlg_mode == 4);
	st.r_new    = draw_btn(img, st.r_import.min.x - 6 - nw, by, "New", 0);
	st.r_sync   = draw_btn(img, st.r_new.min.x - 6 - syw, by, "Sync 9P", 1);

	title := base_of_path(b.filename);
	if(title == "") title = "untitled.ss9";
	if(st.dirty) title += " *";
	max_t := st.r_sync.min.x - 20;
	if(max_t > 40){
		img.text((10, (TBAR_H - uifont.height) / 2), c_text, (0, 0), uifont, clipf(uifont, title, max_t));
		if(st.bar_notice != ""){
			nx := 18 + uifont.width(title);
			if(nx + 40 < st.r_sync.min.x)
				img.text((nx, (TBAR_H - smfont.height) / 2), c_sel, (0, 0), smfont, clipf(smfont, st.bar_notice, st.r_sync.min.x - nx - 10));
		}
	}

	# Row 2: Lotus Improv / Quantrix Dimension Tray & Scenario Strip (SBAR_H)
	sy0 := TBAR_H;
	sy1 := TBAR_H + SBAR_H;
	img.draw(Rect((0, sy0), (w, sy1)), c_dimbg, nil, (0, 0));
	img.draw(Rect((0, sy1 - 1), (w, sy1)), c_border, nil, (0, 0));

	sby := sy0 + (SBAR_H - 24) / 2;
	# Right-side scenario action buttons
	cmplbl := "Compare";
	if(st.compare_mode) cmplbl = "Back to Grid";
	cmpw := hdrfont.width(cmplbl) + 18;
	mgrw := hdrfont.width("Manage") + 18;
	clnw := hdrfont.width("Clone") + 18;
	addw := hdrfont.width("+ New") + 18;
	cmp_st := 1;
	if(st.compare_mode) cmp_st = 2;
	st.r_cmp    = draw_btn(img, w - 8 - cmpw, sby, cmplbl, cmp_st);
	st.r_sc_mgr = draw_btn(img, st.r_cmp.min.x - 6 - mgrw, sby, "Manage", st.dlg_mode == 5);
	st.r_sc_cln = draw_btn(img, st.r_sc_mgr.min.x - 6 - clnw, sby, "Clone", 0);
	st.r_sc_add = draw_btn(img, st.r_sc_cln.min.x - 6 - addw, sby, "+ New", 0);

	# Left dimension category tile ("SCENARIOS") + clickable scenario pills
	tr := draw_btn(img, 8, sby, "SCENARIOS", 3);
	px := tr.max.x + 8;
	max_px := st.r_sc_add.min.x - 8;
	nsc := 0;
	if(b.scenarios != nil) nsc = len b.scenarios;
	st.r_scen_pills = array[nsc] of Rect;
	hidden_sc := 0;
	for(k := 0; k < nsc; k++){
		sc := b.scenarios[k];
		if(sc == nil) continue;
		lbl := sc.name;
		if(k > 0 && len sc.overrides > 0)
			lbl = sys->sprint("%s (%d)", sc.name, len sc.overrides);
		pw := hdrfont.width(lbl) + 18;
		if(px + pw > max_px - 54 && k < nsc - 1){
			hidden_sc = nsc - k;
			break;
		}
		if(px + pw > max_px){
			hidden_sc = nsc - k;
			break;
		}
		pst := 0;
		if(k == b.cur_scen) pst = 2;
		st.r_scen_pills[k] = draw_btn(img, px, sby, lbl, pst);
		px = st.r_scen_pills[k].max.x + 5;
	}
	if(hidden_sc > 0 && px + 36 < max_px){
		mlbl := sys->sprint("+%d more", hidden_sc);
		img.text((px + 2, sby + (24 - smfont.height) / 2), c_muted, (0, 0), smfont, mlbl);
	}

	# Row 3: Formula Bar (FBAR_H)
	fy0 := sy1;
	fy1 := BAR_H;
	fbg := c_bg;
	if(st.editing || st.dlg_mode != 0 || st.find_mode || st.ren_mode || st.name_mode || st.confirm_action != 0)
		fbg = c_editbg;
	img.draw(Rect((0, fy0), (w, fy1)), fbg, nil, (0, 0));
	img.draw(Rect((0, fy1 - 1), (w, fy1)), c_border, nil, (0, 0));

	addr := M->celladdr(sh.cur_r, sh.cur_c);
	nm := M->find_name_for_cell(b, cur_sheet, sh.cur_r, sh.cur_c);
	if(nm != "") addr += " · " + nm;
	bw := hdrfont.width(addr) + 18;
	if(bw < 64) bw = 64;
	if(bw > 220) bw = 220;
	br := Rect((6, fy0 + 3), (6 + bw, fy1 - 3));
	img.draw(br, c_hdr, nil, (0, 0));
	img.border(br, 1, c_border, (0, 0));
	img.text((br.min.x + 8, fy0 + (FBAR_H - hdrfont.height) / 2), c_sel, (0, 0), hdrfont, clipf(hdrfont, addr, bw - 14));

	# Right-side Pin Output + override status pills in formula bar
	right_lim := w - 10;
	st.r_pin = Rect((0,0),(0,0));
	if(!st.compare_mode){
		pinned := M->is_pinned(b, cur_sheet, sh.cur_r, sh.cur_c);
		plbl := "Pin KPI";
		if(pinned) plbl = "* Pinned";
		pw2 := smfont.width(plbl) + 14;
		st.r_pin = Rect((right_lim - pw2, fy0 + 4), (right_lim, fy1 - 4));
		pbg := c_hdr; pbdr := c_border; pfg := c_muted;
		if(pinned){ pbg = c_selbg; pbdr = c_sel; pfg = c_sel; }
		img.draw(st.r_pin, pbg, nil, (0, 0));
		img.border(st.r_pin, 1, pbdr, (0, 0));
		img.text((st.r_pin.min.x + 7, fy0 + (FBAR_H - smfont.height) / 2), pfg, (0, 0), smfont, plbl);
		right_lim = st.r_pin.min.x - 6;
	}
	if(!st.compare_mode && b.cur_scen > 0 && M->is_overridden(b, cur_sheet, sh.cur_r, sh.cur_c)){
		ov_lbl := "Override (Ctrl+R revert)";
		ow2 := smfont.width(ov_lbl) + 14;
		orr := Rect((right_lim - ow2, fy0 + 4), (right_lim, fy1 - 4));
		img.draw(orr, c_editbg, nil, (0, 0));
		img.border(orr, 1, c_amber, (0, 0));
		img.text((orr.min.x + 7, fy0 + (FBAR_H - smfont.height) / 2), c_amber, (0, 0), smfont, ov_lbl);
		right_lim = orr.min.x - 8;
	}

	fx_x := br.max.x + 8;
	img.text((fx_x, fy0 + (FBAR_H - hdrfont.height) / 2), c_muted, (0, 0), hdrfont, "fx");
	txt_x := fx_x + hdrfont.width("fx") + 10;
	max_fw := right_lim - txt_x;
	if(max_fw < 40) max_fw = 40;

	cell := M->getcell(b, cur_sheet, sh.cur_r, sh.cur_c);
	bartext := "";
	if(st.confirm_action != 0){
		act := "discard changes";
		case st.confirm_action {
		1 => act = "create a new workbook";
		2 => act = "open another workbook";
		3 => act = "import a file";
		4 => act = "quit";
		}
		bartext = "Unsaved changes! Press Y to " + act + ", S to save, or Esc to cancel";
	}else if(st.find_mode){
		bartext = "Find: " + st.find_buf + "|   (Enter: next, Esc: close)";
	}else if(st.ren_mode){
		bartext = "Rename tab: " + st.ren_buf + "|   (Enter: ok, Esc: cancel)";
	}else if(st.name_mode){
		bartext = "Define Name (" + M->celladdr(sh.cur_r, sh.cur_c) + "): " + st.name_buf + "|   (Enter: save, empty: remove, Esc: cancel)";
	}else if(st.dlg_mode == 1){
		bartext = "Open (.ss9/.s9): " + st.dlg_buf + "|";
	}else if(st.dlg_mode == 2){
		bartext = "Save (.ss9): " + st.dlg_buf + "|.ss9";
	}else if(st.dlg_mode == 3){
		if(st.export_fmt == 1) bartext = "Export (.csv): " + st.dlg_buf + "|.csv";
		else bartext = "Export (.ods): " + st.dlg_buf + "|.ods";
	}else if(st.dlg_mode == 4){
		bartext = "Import (.ods/.csv): " + st.dlg_buf + "|";
	}else if(st.dlg_mode == 5){
		bartext = "Scenario Manager  (Click to switch, + New / Clone / Rename / Delete / Compare)";
	}else if(st.compare_mode){
		bartext = "Quantrix Scenario Comparison Matrix  (Click any scenario column header to activate it)";
	}else if(st.editing){
		if(st.edit_sel_all && len st.editbuf > 0){
			shown := clipstr(st.editbuf, max_fw);
			selw := font.width(shown);
			img.draw(Rect((txt_x - 2, fy0 + 4), (txt_x + selw + 3, fy1 - 4)), c_selbg, nil, (0, 0));
			img.text((txt_x, fy0 + (FBAR_H - font.height) / 2), c_sel, (0, 0), font, shown);
			return;
		}
		ec := st.edit_cur;
		if(ec < 0) ec = 0;
		if(ec > len st.editbuf) ec = len st.editbuf;
		bartext = st.editbuf[0:ec] + "|" + st.editbuf[ec:];
	}else if(cell != nil){
		if(len cell.formula > 0) bartext = M->clean_glyphs(cell.formula);
		else bartext = cell.disp;
	}
	img.text((txt_x, fy0 + (FBAR_H - font.height) / 2), c_text, (0, 0), font, clipstr(bartext, max_fw));
}

# ---------------------------------------------------------------------------
# Bottom Split: Improv / Quantrix Formula & Override Inspector
# ---------------------------------------------------------------------------

draw_inspector(img: ref Image, b: ref Book, cur_sheet, w, y0: int, st: ref State)
{
	y1 := y0 + INSP_H;
	img.draw(Rect((0, y0), (w, y1)), c_herobg, nil, (0, 0));
	img.draw(Rect((0, y0), (w, y0 + 2)), c_border, nil, (0, 0));

	mid := w / 2;
	if(mid < 260) mid = 260;
	if(mid > w - 160) mid = w - 160;
	img.draw(Rect((mid, y0 + 6), (mid + 1, y1 - 6)), c_border, nil, (0, 0));

	sh := b.sheets[cur_sheet];
	cl := M->getcell(b, cur_sheet, sh.cur_r, sh.cur_c);

	# Left pane: Shared Formula / Base value
	img.text((10, y0 + 7), c_muted, (0, 0), hdrfont, "SHARED MODEL / FORMULA");
	fstr := "(empty cell)";
	if(cl != nil){
		if(len cl.formula > 0)
			fstr = M->clean_glyphs(cl.formula);
		else if(b.cur_scen > 0 && M->is_overridden(b, cur_sheet, sh.cur_r, sh.cur_c))
			fstr = sys->sprint("Override: %s   (Base: %s)", cl.disp, M->base_value_for_cell(b, cur_sheet, sh.cur_r, sh.cur_c));
		else if(len cl.disp > 0)
			fstr = "Value: " + cl.disp;
	}
	img.text((10, y0 + 28), c_text, (0, 0), font, clipstr(fstr, mid - 20));
	if(b.cur_scen > 0)
		img.text((10, y0 + 48), c_muted, (0, 0), smfont, "Value edits override this scenario; '=' formula edits update Base for all scenarios.");
	else
		img.text((10, y0 + 48), c_muted, (0, 0), smfont, "Editing Base model. Click '+ New' above to branch a scenario with shared formulas.");

	# Right pane: Active Scenario Overrides (clickable chips!)
	rx := mid + 12;
	sname := "Base";
	var_ovs: list of ref CellOverride;
	if(b.scenarios != nil && b.cur_scen >= 0 && b.cur_scen < len b.scenarios && b.scenarios[b.cur_scen] != nil){
		sname = b.scenarios[b.cur_scen].name;
		var_ovs = b.scenarios[b.cur_scen].overrides;
	}
	hdr := sys->sprint("ACTIVE OVERRIDES · %s (%d)", sname, len var_ovs);
	img.text((rx, y0 + 7), c_muted, (0, 0), hdrfont, clipf(hdrfont, hdr, w - rx - 10));

	chips: list of ref OvChip;
	if(b.cur_scen == 0){
		img.text((rx, y0 + 30), c_muted, (0, 0), smfont, "Base scenario has no overrides. Switch to a scenario to inspect or click overrides.");
	}else if(var_ovs == nil){
		img.text((rx, y0 + 30), c_muted, (0, 0), smfont, "No overrides yet in this scenario. Edit any input cell to override it.");
	}else{
		cx := rx;
		cy := y0 + 26;
		shown_ov := 0;
		tot_ov := len var_ovs;
		for(l := var_ovs; l != nil; l = tl l){
			ov := hd l;
			lbl := sys->sprint("%s!%s=%s", b.sheets[ov.sidx].name, M->celladdr(ov.r, ov.c), ov.raw);
			if(len lbl > 26) lbl = lbl[0:25] + "…";
			cw := smfont.width(lbl) + 14;
			if(cx + cw > w - 10){
				cx = rx;
				cy += 20;
				if(cy + 18 > y1){
					rem := tot_ov - shown_ov;
					if(rem > 0)
						img.text((w - 64, y0 + 7), c_amber, (0, 0), smfont, sys->sprint("+%d more", rem));
					break;
				}
			}
			cr := Rect((cx, cy), (cx + cw, cy + 18));
			img.draw(cr, c_editbg, nil, (0, 0));
			img.border(cr, 1, c_amber, (0, 0));
			img.text((cx + 6, cy + (18 - smfont.height) / 2), c_text, (0, 0), smfont, lbl);
			chips = ref OvChip(cr, ov.sidx, ov.r, ov.c) :: chips;
			shown_ov++;
			cx += cw + 5;
		}
	}
	nc := len chips;
	st.ov_chips = array[nc] of ref OvChip;
	for(i := nc - 1; i >= 0; i--){
		st.ov_chips[i] = hd chips;
		chips = tl chips;
	}
}

# ---------------------------------------------------------------------------
# Grid & Scrollbars
# ---------------------------------------------------------------------------

draw_scrollbars(img: ref Image, sh: ref Sheet, w, grid_y0, grid_y1, grid_x1, vis_rows: int)
{
	img.draw(Rect((grid_x1, grid_y0), (w, grid_y1)), c_sb, nil, (0, 0));
	img.draw(Rect((grid_x1, grid_y0), (grid_x1 + 1, grid_y1)), c_grid, nil, (0, 0));
	tot_r := sh.nrows;
	if(tot_r < 1) tot_r = 1;
	vsb_h := grid_y1 - grid_y0;
	if(vsb_h > 20){
		th := (vis_rows * vsb_h) / tot_r;
		if(th < 24) th = 24;
		if(th > vsb_h) th = vsb_h;
		ty := grid_y0 + (sh.top_r * (vsb_h - th)) / tot_r;
		if(ty + th > grid_y1) ty = grid_y1 - th;
		img.draw(Rect((grid_x1 + 2, ty), (w - 2, ty + th)), c_thumb, nil, (0, 0));
	}

	img.draw(Rect((0, grid_y1), (w, grid_y1 + SB_W)), c_sb, nil, (0, 0));
	img.draw(Rect((0, grid_y1), (w, grid_y1 + 1)), c_grid, nil, (0, 0));
	tot_c := sh.ncols;
	if(tot_c < 1) tot_c = 1;
	hsb_w := grid_x1;
	if(hsb_w > 20){
		vis_c := (grid_x1 - ROWH_W) / 110;
		if(vis_c < 1) vis_c = 1;
		tw := (vis_c * hsb_w) / tot_c;
		if(tw < 28) tw = 28;
		if(tw > hsb_w) tw = hsb_w;
		tx := (sh.left_c * (hsb_w - tw)) / tot_c;
		if(tx + tw > grid_x1) tx = grid_x1 - tw;
		img.draw(Rect((tx, grid_y1 + 2), (tx + tw, grid_y1 + SB_W - 2)), c_thumb, nil, (0, 0));
	}
}

draw_grid(img: ref Image, b: ref Book, cur_sheet, w, h: int, st: ref State)
{
	sh := b.sheets[cur_sheet];
	grid_y0 := BAR_H;
	insp_y0 := h - TAB_H - INSP_H;
	grid_y1 := insp_y0 - SB_W;
	grid_x1 := w - SB_W;
	rows_y0 := grid_y0 + HDR_H;
	vis_rows := (grid_y1 - rows_y0 + ROW_H - 1) / ROW_H;
	if(vis_rows < 1) vis_rows = 1;

	# Column headers
	img.draw(Rect((0, grid_y0), (grid_x1, rows_y0)), c_hdr, nil, (0, 0));
	(sr0, sc0, sr1, sc1) := sel_bounds(st, sh);
	x := ROWH_W;
	for(c := sh.left_c; c < sh.ncols + 5 && x < grid_x1; c++){
		cw := colwidth(sh, c);
		x1 := x + cw;
		if(x1 > grid_x1) x1 = grid_x1;
		col_act := (c >= sc0 && c <= sc1);
		if(col_act) img.draw(Rect((x + 1, grid_y0), (x1, rows_y0)), c_selbg, nil, (0, 0));
		cn := M->colname(c);
		tx := x + (cw - hdrfont.width(cn)) / 2;
		if(tx < x + 2) tx = x + 2;
		hty := grid_y0 + (HDR_H - hdrfont.height) / 2;
		if(col_act) img.text((tx, hty), c_sel, (0, 0), hdrfont, cn);
		else img.text((tx, hty), c_muted, (0, 0), hdrfont, cn);
		x += cw;
	}
	img.draw(Rect((0, rows_y0 - 1), (grid_x1, rows_y0)), c_border, nil, (0, 0));

	# Visible rows
	y := rows_y0;
	for(ri := sh.top_r; ri < sh.nrows + 10 && y < grid_y1; ri++){
		y1 := y + ROW_H;
		if(y1 > grid_y1) y1 = grid_y1;
		row_act := (ri >= sr0 && ri <= sr1);
		if(row_act) img.draw(Rect((0, y), (ROWH_W, y1)), c_selbg, nil, (0, 0));
		else img.draw(Rect((0, y), (ROWH_W, y1)), c_hdr, nil, (0, 0));
		rlbl := string (ri + 1);
		rtx := ROWH_W - hdrfont.width(rlbl) - 6;
		if(rtx < 4) rtx = 4;
		rty := y + (ROW_H - hdrfont.height) / 2;
		if(row_act) img.text((rtx, rty), c_sel, (0, 0), hdrfont, rlbl);
		else img.text((rtx, rty), c_muted, (0, 0), hdrfont, rlbl);

		rbg := c_bg;
		if(ri % 2 == 1) rbg = c_altrow;
		img.draw(Rect((ROWH_W, y), (grid_x1, y1)), rbg, nil, (0, 0));

		row: array of ref Cell;
		if(ri >= 0 && ri < sh.nrows && ri < len sh.rows)
			row = sh.rows[ri];

		x = ROWH_W;
		for(c = sh.left_c; c < sh.ncols + 5 && x < grid_x1; c++){
			cw := colwidth(sh, c);
			x1 := x + cw;
			if(x1 > grid_x1) x1 = grid_x1;

			ovd := M->is_overridden(b, cur_sheet, ri, c);
			pnd := M->is_pinned(b, cur_sheet, ri, c);
			if(ri == sh.cur_r && c == sh.cur_c)
				img.draw(Rect((x + 1, y + 1), (x1, y1)), c_selbg, nil, (0, 0));
			else if(in_sel(st, sh, ri, c))
				img.draw(Rect((x + 1, y + 1), (x1, y1)), c_rngbg, nil, (0, 0));
			else if(ovd)
				img.draw(Rect((x + 1, y + 1), (x1, y1)), c_editbg, nil, (0, 0));
			if(ovd && x1 - x > 8)
				img.draw(Rect((x1 - 5, y + 1), (x1 - 1, y + 5)), c_amber, nil, (0, 0));
			if(pnd && x1 - x > 8)
				img.draw(Rect((x + 2, y + 2), (x + 6, y + 6)), c_sel, nil, (0, 0));

			if(row != nil && c < len row && row[c] != nil){
				cl := row[c];
				s := cl.disp;
				if(len s > 0){
					cs := clipstr(s, (x1 - x) - 8);
					if(len cs > 0){
						fg := cell_color(cl);
						ty := y + (ROW_H - font.height) / 2;
						if(cl.val.kind == VNUM){
							tx := x1 - font.width(cs) - 6;
							if(tx < x + 5) tx = x + 5;
							img.text((tx, ty), fg, (0, 0), font, cs);
						}else{
							img.text((x + 5, ty), fg, (0, 0), font, cs);
						}
					}
				}
			}
			x += cw;
		}
		img.draw(Rect((0, y1 - 1), (grid_x1, y1)), c_grid, nil, (0, 0));
		y += ROW_H;
	}

	# Vertical grid lines
	x = ROWH_W;
	for(c = sh.left_c; c < sh.ncols + 5 && x < grid_x1; c++){
		img.draw(Rect((x, grid_y0), (x + 1, grid_y1)), c_grid, nil, (0, 0));
		x += colwidth(sh, c);
	}

	# Selection border on top of grid lines
	if(sh.cur_r >= sh.top_r && sh.cur_r < sh.top_r + vis_rows && sh.cur_c >= sh.left_c){
		sx := ROWH_W;
		for(c = sh.left_c; c < sh.cur_c; c++) sx += colwidth(sh, c);
		sx1 := sx + colwidth(sh, sh.cur_c);
		if(sx < grid_x1){
			if(sx1 > grid_x1) sx1 = grid_x1;
			sy := rows_y0 + (sh.cur_r - sh.top_r) * ROW_H;
			sy1 := sy + ROW_H;
			if(sy1 > grid_y1) sy1 = grid_y1;
			img.border(Rect((sx, sy), (sx1, sy1)), 2, c_sel, (0, 0));
		}
	}

	draw_scrollbars(img, sh, w, grid_y0, grid_y1, grid_x1, vis_rows);
	draw_inspector(img, b, cur_sheet, w, insp_y0, st);

	# Bottom sheet tabs + selection stats
	tab_y0 := h - TAB_H;
	img.draw(Rect((0, tab_y0), (w, h)), c_tab, nil, (0, 0));
	img.draw(Rect((0, tab_y0), (w, tab_y0 + 1)), c_border, nil, (0, 0));
	tx := 6;
	for(si := 0; si < len b.sheets; si++){
		sn := b.sheets[si].name;
		tw := hdrfont.width(sn) + 18;
		tr := Rect((tx, tab_y0 + 2), (tx + tw, h - 1));
		if(si == cur_sheet){
			img.draw(tr, c_tabact, nil, (0, 0));
			img.border(tr, 1, c_border, (0, 0));
			img.draw(Rect((tr.min.x, tr.min.y), (tr.max.x, tr.min.y + 2)), c_sel, nil, (0, 0));
			img.text((tx + 9, tab_y0 + (TAB_H - hdrfont.height) / 2 + 1), c_sel, (0, 0), hdrfont, sn);
		}else{
			img.border(tr, 1, c_grid, (0, 0));
			img.text((tx + 9, tab_y0 + (TAB_H - smfont.height) / 2 + 1), c_muted, (0, 0), smfont, sn);
		}
		tx += tw + 3;
	}
	st.r_addsheet = Rect((tx + 2, tab_y0 + 4), (tx + 26, h - 3));
	img.draw(st.r_addsheet, c_tabact, nil, (0, 0));
	img.border(st.r_addsheet, 1, c_border, (0, 0));
	img.text((st.r_addsheet.min.x + 8, tab_y0 + (TAB_H - hdrfont.height) / 2 + 1), c_text, (0, 0), hdrfont, "+");

	stat_s := "Ctrl+K Pin KPI  Ctrl+P Scenarios  Ctrl+] Next  Ctrl+R Revert  Ctrl+Z Undo  Ctrl+S Save";
	if(sr1 > sr0 || sc1 > sc0){
		cnt := 0; sum := 0.0;
		for(rr := sr0; rr <= sr1 && rr < sh.nrows; rr++)
			for(cc := sc0; cc <= sc1; cc++){
				cl := M->getcell(b, cur_sheet, rr, cc);
				if(cl != nil && cl.val.kind == VNUM){ cnt++; sum += cl.val.num; }
			}
		if(cnt > 0)
			stat_s = sys->sprint("%s:%s  Count: %d  Sum: %.2f  Avg: %.2f",
				M->celladdr(sr0, sc0), M->celladdr(sr1, sc1), cnt, sum, sum / real cnt);
		else
			stat_s = sys->sprint("%s:%s", M->celladdr(sr0, sc0), M->celladdr(sr1, sc1));
	}
	sw_s := smfont.width(stat_s);
	if(st.r_addsheet.max.x + 16 < w - 10 - sw_s)
		img.text((w - 10 - sw_s, tab_y0 + (TAB_H - smfont.height) / 2 + 1), c_muted, (0, 0), smfont, stat_s);
}

# ---------------------------------------------------------------------------
# Quantrix-Style Side-by-Side Comparison Matrix
# ---------------------------------------------------------------------------

draw_compare_view(img: ref Image, b: ref Book, w, h: int, st: ref State)
{
	y0 := BAR_H;
	y1 := h - TAB_H;
	img.draw(Rect((0, y0), (w, y1)), c_bg, nil, (0, 0));

	nsc := 1;
	if(b.scenarios != nil) nsc = len b.scenarios;
	if(st.cmp_col_off < 0) st.cmp_col_off = 0;
	if(nsc > 1 && st.cmp_col_off >= nsc - 1) st.cmp_col_off = nsc - 2;
	if(st.cmp_col_off < 0) st.cmp_col_off = 0;

	lbl_w := 340;
	if(lbl_w > w / 2) lbl_w = w / 2;
	vis_nsc := nsc - st.cmp_col_off;
	if(vis_nsc < 1) vis_nsc = 1;
	col_w := (w - lbl_w - 16) / vis_nsc;
	if(col_w < 130) col_w = 130;
	if(col_w > 240) col_w = 240;

	hdr_h := 32;
	img.draw(Rect((0, y0), (w, y0 + hdr_h)), c_hdr, nil, (0, 0));
	img.draw(Rect((0, y0 + hdr_h - 1), (w, y0 + hdr_h)), c_border, nil, (0, 0));

	# Metric header + Delta toggle + Export CSV buttons
	expw := hdrfont.width("CSV") + 18;
	dlbl := "Delta";
	if(st.cmp_delta) dlbl = "Values";
	dlw := hdrfont.width(dlbl) + 18;
	st.r_cmp_export = draw_btn(img, lbl_w - 6 - expw, y0 + 4, "CSV", 0);
	st.r_cmp_delta  = draw_btn(img, st.r_cmp_export.min.x - 4 - dlw, y0 + 4, dlbl, st.cmp_delta);
	img.text((12, y0 + (hdr_h - hdrfont.height) / 2), c_muted, (0, 0), hdrfont,
		clipf(hdrfont, "Metric / Cell", st.r_cmp_delta.min.x - 18));

	# Always pin Base as slot 0, then scenarios starting from 1 + cmp_col_off
	slot := 0;
	for(k := 0; k < nsc; k++){
		if(k > 0 && k < 1 + st.cmp_col_off) continue;
		cx := lbl_w + slot * col_w;
		if(cx >= w) break;
		cx1 := cx + col_w;
		if(cx1 > w) cx1 = w;
		if(k == b.cur_scen)
			img.draw(Rect((cx + 1, y0), (cx1, y0 + hdr_h - 1)), c_selbg, nil, (0, 0));
		img.draw(Rect((cx, y0), (cx + 1, y1)), c_grid, nil, (0, 0));
		sn := "Base";
		if(b.scenarios != nil && b.scenarios[k] != nil) sn = b.scenarios[k].name;
		if(st.cmp_delta && k > 0) sn += " (d)";
		fg := c_text;
		if(k == b.cur_scen) fg = c_sel;
		img.text((cx + 8, y0 + (hdr_h - hdrfont.height) / 2), fg, (0, 0), hdrfont, clipf(hdrfont, sn, col_w - 14));
		slot++;
	}

	ry0 := y0 + hdr_h;
	row_h := 28;
	if(st.cmp_rows == nil || len st.cmp_rows == 0){
		img.text((16, ry0 + 18), c_muted, (0, 0), font, "No scenario overrides or pinned outputs yet. Press Ctrl+K on any KPI cell or click '+ New' scenario.");
	}else{
		y := ry0 - st.cmp_scroll;
		for(i := 0; i < len st.cmp_rows; i++){
			cr := st.cmp_rows[i];
			if(y + row_h > ry0 && y < y1){
				if(cr.is_hdr){
					img.draw(Rect((0, y), (w, y + row_h)), c_herobg, nil, (0, 0));
					img.draw(Rect((0, y + row_h - 1), (w, y + row_h)), c_border, nil, (0, 0));
					img.text((12, y + (row_h - hdrfont.height) / 2), c_sel, (0, 0), hdrfont, cr.label);
				}else{
					bg := c_bg;
					if(i % 2 == 1) bg = c_altrow;
					img.draw(Rect((0, y), (w, y + row_h)), bg, nil, (0, 0));
					img.text((12, y + (row_h - font.height) / 2), c_text, (0, 0), font, clipstr(cr.label, lbl_w - 20));
					base_v := "";
					if(len cr.vals > 0) base_v = cr.vals[0];
					slot = 0;
					for(k = 0; k < nsc && k < len cr.vals; k++){
						if(k > 0 && k < 1 + st.cmp_col_off) continue;
						cx := lbl_w + slot * col_w;
						if(cx >= w) break;
						cx1 := cx + col_w;
						if(cx1 > w) cx1 = w;
						v := cr.vals[k];
						diff := (k > 0 && v != base_v);
						if(st.cmp_delta && k > 0 && cr.has_num != nil && cr.has_num[0] && cr.has_num[k])
							v = M->format_delta(cr.nums[0], cr.nums[k], cr.is_pct);
						if(diff) img.draw(Rect((cx + 1, y), (cx1, y + row_h - 1)), c_rngbg, nil, (0, 0));
						fg := c_text;
						if(diff) fg = c_sel;
						if(len v > 0 && v[0] == '-') fg = c_red;
						img.text((cx + 8, y + (row_h - font.height) / 2), fg, (0, 0), font, clipstr(v, col_w - 14));
						img.draw(Rect((cx, y), (cx + 1, y + row_h)), c_grid, nil, (0, 0));
						slot++;
					}
					img.draw(Rect((0, y + row_h - 1), (w, y + row_h)), c_grid, nil, (0, 0));
				}
			}
			y += row_h;
		}
	}

	img.draw(Rect((0, y1), (w, h)), c_tab, nil, (0, 0));
	img.draw(Rect((0, y1), (w, y1 + 1)), c_border, nil, (0, 0));
	img.text((12, y1 + (TAB_H - smfont.height) / 2), c_muted, (0, 0), smfont,
		"Compare Matrix  ·  Click row to jump to cell  ·  Click header to activate  ·  Left/Right scroll columns  ·  Esc to return");
}

# ---------------------------------------------------------------------------
# Modals: File Picker (Open/Save/Import/Export) & Scenario Manager
# ---------------------------------------------------------------------------

draw_file_modal(img: ref Image, w, h: int, st: ref State)
{
	if(st.dlg_mode < 1 || st.dlg_mode > 4) return;
	pw := 520;
	if(pw > w - 32) pw = w - 32;
	ph := 390;
	if(ph > h - BAR_H - 32) ph = h - BAR_H - 32;
	if(pw < 260 || ph < 180) return;
	px := (w - pw) / 2;
	py := BAR_H + ((h - BAR_H) - ph) / 2;
	if(py < BAR_H + 8) py = BAR_H + 8;

	st.r_dlg_box = Rect((px, py), (px + pw, py + ph));
	img.draw(Rect((px + 4, py + 4), (px + pw + 4, py + ph + 4)), c_grid, nil, (0, 0));
	img.draw(st.r_dlg_box, c_tabact, nil, (0, 0));
	img.border(st.r_dlg_box, 2, c_sel, (0, 0));

	img.draw(Rect((px + 2, py + 2), (px + pw - 2, py + 34)), c_sel, nil, (0, 0));
	title := "Open Workbook (.ss9 / .s9)";
	if(st.dlg_mode == 2) title = "Save Workbook As (.ss9)";
	else if(st.dlg_mode == 3) title = "Export Workbook (.ods / .csv)";
	else if(st.dlg_mode == 4) title = "Import Workbook (.ods / .csv)";
	img.text((px + 12, py + 10), c_tabact, (0, 0), uifont, title);

	fy := py + 34;
	img.draw(Rect((px + 2, fy), (px + pw - 2, fy + 36)), c_hdr, nil, (0, 0));
	img.draw(Rect((px + 2, fy + 35), (px + pw - 2, fy + 36)), c_border, nil, (0, 0));
	st.r_dlg_home = draw_btn(img, px + 8, fy + 6, "Home", st.dlg_dir == "/usr/inferno");
	st.r_dlg_tmp  = draw_btn(img, st.r_dlg_home.max.x + 6, fy + 6, "/tmp", st.dlg_dir == "/tmp");
	st.r_dlg_root = draw_btn(img, st.r_dlg_tmp.max.x + 6, fy + 6, "/", st.dlg_dir == "/");
	dir_x := st.r_dlg_root.max.x + 10;
	if(px + pw - dir_x > 60)
		img.text((dir_x, fy + 10), c_text, (0, 0), uifont, clipf(uifont, st.dlg_dir, px + pw - dir_x - 10));

	ly0 := fy + 38;
	ly1 := py + ph - 88;
	st.r_dlg_list = Rect((px + 2, ly0), (px + pw - 2, ly1));
	img.draw(st.r_dlg_list, c_bg, nil, (0, 0));

	row_h := 26;
	ly := ly0 - st.dlg_scroll;
	if(st.dlg_ents != nil){
		for(i := 0; i < len st.dlg_ents; i++){
			fe := st.dlg_ents[i];
			if(ly >= ly0 && ly + row_h <= ly1){
				img.draw(Rect((px + 8, ly + row_h - 1), (px + pw - 8, ly + row_h)), c_hdr, nil, (0, 0));
				lbl := fe.name;
				col := c_text;
				if(fe.is_dir){ lbl += "/"; col = c_sel; }
				img.text((px + 14, ly + 5), col, (0, 0), uifont, clipf(uifont, lbl, pw - 28));
			}
			ly += row_h;
		}
	}

	img.draw(Rect((px + 2, ly1), (px + pw - 2, py + ph - 2)), c_hdr, nil, (0, 0));
	img.draw(Rect((px + 2, ly1), (px + pw - 2, ly1 + 1)), c_border, nil, (0, 0));
	img.text((px + 12, ly1 + 12), c_text, (0, 0), uifont, "File name:");
	in_x := px + 12 + uifont.width("File name:") + 8;
	in_x1 := px + pw - 12;
	if(st.dlg_mode == 2){
		ext_w := uifont.width(".ss9") + 8;
		in_x1 -= ext_w;
		img.text((in_x1 + 6, ly1 + 12), c_text, (0, 0), uifont, ".ss9");
	}else if(st.dlg_mode == 3){
		csv_w := hdrfont.width(".csv") + 18;
		ods_w := hdrfont.width(".ods") + 18;
		st.r_dlg_csv = draw_btn(img, in_x1 - csv_w, ly1 + 9, ".csv", st.export_fmt == 1);
		st.r_dlg_ods = draw_btn(img, st.r_dlg_csv.min.x - 4 - ods_w, ly1 + 9, ".ods", st.export_fmt == 0);
		in_x1 = st.r_dlg_ods.min.x - 8;
	}
	in_r := Rect((in_x, ly1 + 7), (in_x1, ly1 + 35));
	img.draw(in_r, c_tabact, nil, (0, 0));
	img.border(in_r, 2, c_sel, (0, 0));
	shown := st.dlg_buf + "_";
	while(len shown > 1 && uifont.width(shown) > in_r.dx() - 14)
		shown = shown[1:];
	img.text((in_r.min.x + 7, in_r.min.y + 6), c_text, (0, 0), uifont, shown);

	ok_lbl := "Open";
	if(st.dlg_mode == 2) ok_lbl = "Save";
	else if(st.dlg_mode == 3) ok_lbl = "Export";
	else if(st.dlg_mode == 4) ok_lbl = "Import";
	ok_w := hdrfont.width(ok_lbl) + 20;
	can_w := hdrfont.width("Cancel") + 18;
	btn_y := py + ph - 36;
	st.r_dlg_ok = draw_btn(img, px + pw - 12 - ok_w, btn_y, ok_lbl, 2);
	st.r_dlg_cancel = draw_btn(img, st.r_dlg_ok.min.x - 8 - can_w, btn_y, "Cancel", 0);
	img.text((px + 12, btn_y + 5), c_muted, (0, 0), smfont, "Enter: confirm   Esc: cancel   Ctrl+U: clear");
}

draw_scen_modal(img: ref Image, b: ref Book, w, h: int, st: ref State)
{
	if(st.dlg_mode != 5) return;
	pw := 540;
	if(pw > w - 32) pw = w - 32;
	ph := 380;
	if(ph > h - BAR_H - 32) ph = h - BAR_H - 32;
	if(pw < 280 || ph < 200) return;
	px := (w - pw) / 2;
	py := BAR_H + ((h - BAR_H) - ph) / 2;
	if(py < BAR_H + 8) py = BAR_H + 8;

	st.r_dlg_box = Rect((px, py), (px + pw, py + ph));
	img.draw(Rect((px + 4, py + 4), (px + pw + 4, py + ph + 4)), c_grid, nil, (0, 0));
	img.draw(st.r_dlg_box, c_tabact, nil, (0, 0));
	img.border(st.r_dlg_box, 2, c_sel, (0, 0));

	img.draw(Rect((px + 2, py + 2), (px + pw - 2, py + 34)), c_tile, nil, (0, 0));
	img.text((px + 12, py + 10), c_tabact, (0, 0), uifont, "Scenario Manager — Shared Formulas + Sparse Overlays");

	fy := py + 34;
	img.draw(Rect((px + 2, fy), (px + pw - 2, fy + 36)), c_hdr, nil, (0, 0));
	img.draw(Rect((px + 2, fy + 35), (px + pw - 2, fy + 36)), c_border, nil, (0, 0));
	st.r_m_new   = draw_btn(img, px + 8, fy + 6, "+ New", st.scen_action == 1);
	st.r_m_clone = draw_btn(img, st.r_m_new.max.x + 6, fy + 6, "Clone", st.scen_action == 2);
	st.r_m_ren   = draw_btn(img, st.r_m_clone.max.x + 6, fy + 6, "Rename", st.scen_action == 3);
	st.r_m_del   = draw_btn(img, st.r_m_ren.max.x + 6, fy + 6, "Delete", 0);
	st.r_m_cmp   = draw_btn(img, st.r_m_del.max.x + 6, fy + 6, "Compare", st.compare_mode);
	clw := hdrfont.width("Close") + 18;
	st.r_m_close = draw_btn(img, px + pw - 8 - clw, fy + 6, "Close", 0);

	ly0 := fy + 38;
	bot_h := 56;
	if(st.scen_action != 0) bot_h = 84;
	ly1 := py + ph - bot_h;
	st.r_dlg_list = Rect((px + 2, ly0), (px + pw - 2, ly1));
	img.draw(st.r_dlg_list, c_bg, nil, (0, 0));

	row_h := 30;
	ly := ly0 - st.dlg_scroll;
	if(b.scenarios != nil){
		for(i := 0; i < len b.scenarios; i++){
			sc := b.scenarios[i];
			if(sc == nil) continue;
			if(ly >= ly0 && ly + row_h <= ly1){
				rr := Rect((px + 6, ly + 2), (px + pw - 6, ly + row_h - 2));
				if(i == b.cur_scen){
					img.draw(rr, c_selbg, nil, (0, 0));
					img.border(rr, 1, c_sel, (0, 0));
				}else{
					img.draw(Rect((px + 8, ly + row_h - 1), (px + pw - 8, ly + row_h)), c_hdr, nil, (0, 0));
				}
				tag := "Base model (shared formulas)";
				if(i > 0) tag = sys->sprint("%d override(s)", len sc.overrides);
				lbl := sys->sprint("%d. %s", i, sc.name);
				fg := c_text;
				if(i == b.cur_scen) fg = c_sel;
				img.text((px + 14, ly + (row_h - uifont.height) / 2), fg, (0, 0), uifont, clipf(uifont, lbl, pw - 190));
				tw := smfont.width(tag);
				img.text((px + pw - 16 - tw, ly + (row_h - smfont.height) / 2), c_muted, (0, 0), smfont, tag);
			}
			ly += row_h;
		}
	}

	img.draw(Rect((px + 2, ly1), (px + pw - 2, py + ph - 2)), c_hdr, nil, (0, 0));
	img.draw(Rect((px + 2, ly1), (px + pw - 2, ly1 + 1)), c_border, nil, (0, 0));
	if(st.scen_action != 0){
		plbl := "New scenario:";
		if(st.scen_action == 2) plbl = "Clone as:";
		else if(st.scen_action == 3) plbl = "Rename to:";
		img.text((px + 12, ly1 + 14), c_text, (0, 0), uifont, plbl);
		in_x := px + 12 + uifont.width(plbl) + 8;
		in_r := Rect((in_x, ly1 + 8), (px + pw - 12, ly1 + 36));
		img.draw(in_r, c_tabact, nil, (0, 0));
		img.border(in_r, 2, c_sel, (0, 0));
		shown := st.dlg_buf + "_";
		while(len shown > 1 && uifont.width(shown) > in_r.dx() - 14)
			shown = shown[1:];
		img.text((in_r.min.x + 7, in_r.min.y + 6), c_text, (0, 0), uifont, shown);
		img.text((px + 12, ly1 + 48), c_muted, (0, 0), smfont, "Enter: confirm   Esc: cancel   Ctrl+U: clear");
	}else{
		img.text((px + 12, ly1 + 12), c_muted, (0, 0), smfont, "Click a scenario to switch. Value edits record overrides; formula edits update Base.");
		img.text((px + 12, ly1 + 32), c_muted, (0, 0), smfont, "Shortcuts: Ctrl+P Scenarios   Ctrl+] Next scenario   Ctrl+R Revert cell to Base");
	}
}

redraw(win: ref Window, b: ref Book, cur_sheet: int, st: ref State)
{
	wimg := win.image;
	if(wimg == nil) return;
	wr := wimg.r;
	w := wr.dx();
	h := wr.dy();
	if(w < 120 || h < 120) return;

	if(bufimg == nil || bufw != w || bufh != h){
		bufimg = nil;
		bufimg = win.display.newimage(Rect((0, 0), (w, h)), wimg.chans, 0, Draw->White);
		bufw = w; bufh = h;
	}
	img := bufimg;
	if(img == nil) return;

	img.draw(Rect((0, 0), (w, h)), c_bg, nil, (0, 0));
	draw_top_chrome(img, b, cur_sheet, w, st);
	if(st.compare_mode)
		draw_compare_view(img, b, w, h, st);
	else
		draw_grid(img, b, cur_sheet, w, h, st);

	if(st.dlg_mode == 5) draw_scen_modal(img, b, w, h, st);
	else if(st.dlg_mode != 0) draw_file_modal(img, w, h, st);

	wimg.draw(wr, img, nil, (0, 0));
	win.display.image.flush(Draw->Flushnow);
}
