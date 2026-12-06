implement Life;

#
# wm/life — Conway's Game of Life (B3/S23) for Inferno
#   - Interactive click-and-drag cell painting/erasing
#   - Double-buffered simulation with cell age shading & optional toroidal wrap
#   - Play/Pause, Step, Speed (1x–4x), Zoom, Random soup, Clear
#   - Built-in classic presets: Gosper Glider Gun, R-Pentomino, Pulsar, Acorn, Spaceships, Diehard
#   - -t CLI self-test verifying Block, Blinker, Glider, Wrap, and Gosper Glider Gun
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

Life: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

# Layout constants
BAR_H:  con 44;
STAT_H: con 28;

# Palette (clean light chrome + dark obsidian universe with vibrant life age gradient)
C_BARBG:    con int 16rf4f4f5ff;
C_BORDER:   con int 16rd4d4d8ff;
C_SUBBDR:   con int 16re4e4e7ff;
C_INK:      con int 16r09090bff;
C_MUTED:    con int 16r71717aff;
C_ACCENT:   con int 16r2563ebff;
C_ACCENTBG: con int 16rdbeafeff;
C_ACCENTFG: con int 16r1d4ed8ff;
C_PLAYBG:   con int 16rdcfce7ff;
C_PLAYFG:   con int 16r15803dff;

C_DEAD:     con int 16r0f172aff;	# deep slate-900 background
C_GRIDLINE: con int 16r1e293bff;	# subtle slate-800 grid
C_AGE1:     con int 16r4ade80ff;	# newborn: bright emerald-400
C_AGE2:     con int 16r22d3eeff;	# young: cyan-400
C_AGE3:     con int 16r38bdf8ff;	# growing: sky-400
C_AGE4:     con int 16r60a5faff;	# mature: blue-400
C_AGE5:     con int 16r818cf8ff;	# ancient: indigo-400

# Globals
display: ref Display;
f_ui, f_uibd: ref Font;

c_barbg, c_border, c_subbdr, c_ink, c_muted: ref Image;
c_accent, c_accentbg, c_accentfg, c_playbg, c_playfg: ref Image;
c_dead, c_gridline: ref Image;
c_ages: array of ref Image;

bufimg: ref Image;
bufw := 0;
bufh := 0;

# Simulation state
grid_w := 80;
grid_h := 56;
cell_sz := 10;		# cycles 6, 10, 14
cur: array of int;	# 0 = dead, 1..255 = age in generations
nxt: array of int;
gen := 0;
pop := 0;
wrap := 1;		# toroidal wrap-around
running := 0;
speed_idx := 1;		# 0=Slow(220ms), 1=Med(90ms), 2=Fast(35ms), 3=Turbo(16ms)
preset_idx := 0;
rng_seed := 987654321;
stop_flag := 0;

# Painting state during mouse drag
dragging := 0;
paint_val := 1;
last_gx := -1;
last_gy := -1;

# Toolbar hit rects
r_play, r_step, r_spd, r_preset, r_rand, r_clear, r_wrap, r_zoom: Rect;

PRESET_NAMES := array[] of {
	"Gosper Gun",
	"R-Pentomino",
	"Pulsar",
	"Acorn",
	"Spaceships",
	"Diehard"
};

SPEED_NAMES := array[] of { "1x", "2x", "3x", "4x" };
SPEED_MS    := array[] of { 220, 90, 35, 16 };
ZOOM_SIZES  := array[] of { 6, 10, 14 };
zoom_idx := 1;

init(ctxt: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	sys->pctl(Sys->NEWPGRP, nil);

	if(argv != nil && tl argv != nil && hd tl argv == "-t"){
		run_selftest();
		return;
	}

	draw = load Draw Draw->PATH;
	wmclient = load Wmclient Wmclient->PATH;
	if(draw == nil || wmclient == nil){
		sys->fprint(sys->fildes(2), "life: cannot load draw/wmclient\n");
		raise "fail:load";
	}
	wmclient->init();
	if(ctxt == nil)
		ctxt = wmclient->makedrawcontext();
	if(ctxt == nil){
		sys->fprint(sys->fildes(2), "life: no draw context\n");
		raise "fail:nodraw";
	}
	display = ctxt.display;
	rng_seed = sys->millisec() ^ 16r6c8e9cf5;
	init_resources();

	win := wmclient->window(ctxt, "Game of Life", Wmclient->Appl);
	sz := win.displayr.size();
	ww := sz.x * 72 / 100;
	wh := sz.y * 74 / 100;
	if(ww < 680) ww = 680;
	if(wh < 500) wh = 500;
	if(ww > sz.x - 60) ww = sz.x - 60;
	if(wh > sz.y - 80) wh = sz.y - 80;
	win.reshape(((0, 0), (ww, wh)));
	win.onscreen("place");
	win.startinput("kbd" :: "ptr" :: nil);

	resize_grid_to_window(win, 0);
	load_preset(0);
	redraw(win);

	tickc := chan of int;
	spawn ticker(tickc);

	prev_b := 0;
	for(;;) alt {
	ctl := <-win.ctl or
	ctl = <-win.ctxt.ctl =>
		if(ctl == "exit"){
			stop_flag = 1;
			win.wmctl("exit");
			exit;
		}
		oldimg := win.image;
		win.wmctl(ctl);
		if(win.image != nil && (win.image != oldimg || win.image.r.dx() != bufw || win.image.r.dy() != bufh)){
			resize_grid_to_window(win, 1);
			redraw(win);
		}

	<-tickc =>
		if(running){
			step_life();
			redraw(win);
		}

	p := <-win.ctxt.ptr =>
		if(win.pointer(*p))
			break;
		if(win.image == nil)
			break;
		b1 := (p.buttons & 1) != 0;
		b3 := (p.buttons & 4) != 0;
		pb1 := (prev_b & 1) != 0;
		pb3 := (prev_b & 4) != 0;

		if(b1 && !pb1){
			handle_press(win, p.xy, 0);
		} else if(b3 && !pb3){
			handle_press(win, p.xy, 1);
		} else if((b1 || b3) && dragging){
			handle_drag(win, p.xy);
		} else if(!b1 && !b3){
			dragging = 0;
			last_gx = -1;
			last_gy = -1;
		}
		prev_b = p.buttons;

	k := <-win.ctxt.kbd =>
		handle_key(win, k);
	}
}

ticker(tickc: chan of int)
{
	while(!stop_flag){
		if(running){
			sys->sleep(SPEED_MS[speed_idx]);
			if(running && !stop_flag){
				alt {
				tickc <-= 1 => ;
				* => ;
				}
			}
		} else {
			sys->sleep(40);
		}
	}
}

init_resources()
{
	f_ui = Font.open(display, "/fonts/vera/vera/vera.14.font");
	if(f_ui == nil) f_ui = Font.open(display, "/fonts/pelm/unicode.8.font");
	f_uibd = Font.open(display, "/fonts/vera/verabd/verabd.14.font");
	if(f_uibd == nil) f_uibd = f_ui;

	c_barbg    = display.color(C_BARBG);
	c_border   = display.color(C_BORDER);
	c_subbdr   = display.color(C_SUBBDR);
	c_ink      = display.color(C_INK);
	c_muted    = display.color(C_MUTED);
	c_accent   = display.color(C_ACCENT);
	c_accentbg = display.color(C_ACCENTBG);
	c_accentfg = display.color(C_ACCENTFG);
	c_playbg   = display.color(C_PLAYBG);
	c_playfg   = display.color(C_PLAYFG);
	c_dead     = display.color(C_DEAD);
	c_gridline = display.color(C_GRIDLINE);

	c_ages = array[] of {
		display.color(C_AGE1),
		display.color(C_AGE2),
		display.color(C_AGE3),
		display.color(C_AGE4),
		display.color(C_AGE5),
	};
}

# --- Core Simulation Engine (B3/S23) ---

alloc_grid(w, h: int)
{
	if(w < 10) w = 10;
	if(h < 10) h = 10;
	grid_w = w;
	grid_h = h;
	n := w * h;
	cur = array[n] of int;
	nxt = array[n] of int;
	for(i := 0; i < n; i++){
		cur[i] = 0;
		nxt[i] = 0;
	}
	gen = 0;
	pop = 0;
}

resize_grid_to_window(win: ref Window, preserve: int)
{
	if(win.image == nil)
		return;
	cw := win.image.r.dx();
	ch := win.image.r.dy() - BAR_H - STAT_H;
	if(ch < 40) ch = 40;
	nw := cw / cell_sz;
	nh := ch / cell_sz;
	if(nw < 16) nw = 16;
	if(nh < 12) nh = 12;
	if(preserve && cur != nil && nw == grid_w && nh == grid_h)
		return;

	old_cur := cur;
	old_w := grid_w;
	old_h := grid_h;
	old_gen := gen;

	alloc_grid(nw, nh);
	if(preserve && old_cur != nil){
		ox := (nw - old_w) / 2;
		oy := (nh - old_h) / 2;
		cnt := 0;
		for(y := 0; y < old_h; y++){
			ny := y + oy;
			if(ny < 0 || ny >= nh) continue;
			for(x := 0; x < old_w; x++){
				nx := x + ox;
				if(nx < 0 || nx >= nw) continue;
				v := old_cur[y * old_w + x];
				if(v > 0){
					cur[ny * nw + nx] = v;
					cnt++;
				}
			}
		}
		pop = cnt;
		gen = old_gen;
	}
}

clear_grid()
{
	n := grid_w * grid_h;
	for(i := 0; i < n; i++)
		cur[i] = 0;
	gen = 0;
	pop = 0;
}

recount_pop()
{
	cnt := 0;
	n := grid_w * grid_h;
	for(i := 0; i < n; i++)
		if(cur[i] > 0)
			cnt++;
	pop = cnt;
}

step_life()
{
	w := grid_w;
	h := grid_h;
	cnt := 0;

	if(wrap){
		for(y := 0; y < h; y++){
			ym := y - 1; if(ym < 0) ym = h - 1;
			yp := y + 1; if(yp >= h) yp = 0;
			row_m := ym * w;
			row_0 := y * w;
			row_p := yp * w;
			for(x := 0; x < w; x++){
				xm := x - 1; if(xm < 0) xm = w - 1;
				xp := x + 1; if(xp >= w) xp = 0;
				n := 0;
				if(cur[row_m + xm] > 0) n++;
				if(cur[row_m + x]  > 0) n++;
				if(cur[row_m + xp] > 0) n++;
				if(cur[row_0 + xm] > 0) n++;
				if(cur[row_0 + xp] > 0) n++;
				if(cur[row_p + xm] > 0) n++;
				if(cur[row_p + x]  > 0) n++;
				if(cur[row_p + xp] > 0) n++;

				idx := row_0 + x;
				alive := cur[idx];
				if(alive > 0){
					if(n == 2 || n == 3){
						age := alive + 1;
						if(age > 255) age = 255;
						nxt[idx] = age;
						cnt++;
					} else {
						nxt[idx] = 0;
					}
				} else {
					if(n == 3){
						nxt[idx] = 1;
						cnt++;
					} else {
						nxt[idx] = 0;
					}
				}
			}
		}
	} else {
		for(y := 0; y < h; y++){
			row_0 := y * w;
			for(x := 0; x < w; x++){
				n := 0;
				for(dy := -1; dy <= 1; dy++){
					ny := y + dy;
					if(ny < 0 || ny >= h) continue;
					rny := ny * w;
					for(dx := -1; dx <= 1; dx++){
						if(dx == 0 && dy == 0) continue;
						nx := x + dx;
						if(nx < 0 || nx >= w) continue;
						if(cur[rny + nx] > 0) n++;
					}
				}
				idx := row_0 + x;
				alive := cur[idx];
				if(alive > 0){
					if(n == 2 || n == 3){
						age := alive + 1;
						if(age > 255) age = 255;
						nxt[idx] = age;
						cnt++;
					} else {
						nxt[idx] = 0;
					}
				} else {
					if(n == 3){
						nxt[idx] = 1;
						cnt++;
					} else {
						nxt[idx] = 0;
					}
				}
			}
		}
	}

	tmp := cur;
	cur = nxt;
	nxt = tmp;
	gen++;
	pop = cnt;
}

next_rand(): int
{
	rng_seed = (rng_seed * 1103515245 + 12345) & 16r7fffffff;
	return (rng_seed >> 16) & 16r7fff;
}

seed_random()
{
	clear_grid();
	n := grid_w * grid_h;
	cnt := 0;
	for(i := 0; i < n; i++){
		if((next_rand() % 100) < 28){
			cur[i] = 1;
			cnt++;
		}
	}
	pop = cnt;
}

# --- Classic Pattern Presets ---

stamp_pattern(pat: array of string)
{
	clear_grid();
	ph := len pat;
	pw := 0;
	for(i := 0; i < ph; i++)
		if(len pat[i] > pw)
			pw = len pat[i];
	ox := (grid_w - pw) / 2;
	oy := (grid_h - ph) / 2;
	cnt := 0;
	for(y := 0; y < ph; y++){
		row := pat[y];
		ny := oy + y;
		if(ny < 0 || ny >= grid_h) continue;
		for(x := 0; x < len row; x++){
			nx := ox + x;
			if(nx < 0 || nx >= grid_w) continue;
			if(row[x] == 'O' || row[x] == '#' || row[x] == '*'){
				cur[ny * grid_w + nx] = 1;
				cnt++;
			}
		}
	}
	pop = cnt;
}

load_preset(idx: int)
{
	preset_idx = idx % len PRESET_NAMES;
	case preset_idx {
	0 =>	# Gosper Glider Gun
		stamp_pattern(array[] of {
			"........................O...........",
			"......................O.O...........",
			"............OO......OO............OO",
			"...........O...O....OO............OO",
			"OO........O.....O...OO..............",
			"OO........O...O.OO....O.O...........",
			"..........O.....O.......O...........",
			"...........O...O....................",
			"............OO......................",
		});
	1 =>	# R-Pentomino
		stamp_pattern(array[] of {
			".OO",
			"OO.",
			".O.",
		});
	2 =>	# Pulsar (period 3)
		stamp_pattern(array[] of {
			"..OOO...OOO..",
			".............",
			"O....O.O....O",
			"O....O.O....O",
			"O....O.O....O",
			"..OOO...OOO..",
			".............",
			"..OOO...OOO..",
			"O....O.O....O",
			"O....O.O....O",
			"O....O.O....O",
			".............",
			"..OOO...OOO..",
		});
	3 =>	# Acorn
		stamp_pattern(array[] of {
			".O.....",
			"...O...",
			"OO..OOO",
		});
	4 =>	# Spaceship fleet (LWSS + MWSS + HWSS + Gliders)
		stamp_pattern(array[] of {
			".O..O..........",
			"O..............",
			"O...O......O...",
			"OOOO........O..",
			"..........OOO..",
			"...............",
			"...O...........",
			".O...O.........",
			"O..............",
			"O....O.........",
			"OOOOO..........",
			"...............",
			"...OO..........",
			".O....O........",
			"O..............",
			"O.....O........",
			"OOOOOO.........",
		});
	5 =>	# Diehard
		stamp_pattern(array[] of {
			"......O.",
			"OO......",
			".O...OOO",
		});
	}
}

# --- Rendering ---

draw_pill(dst: ref Image, x, y: int, label: string, active, green: int): Rect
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
		if(green){
			bg = c_playbg;
			fg = c_playfg;
			bdr = c_playfg;
		} else {
			bg = c_accentbg;
			fg = c_accentfg;
			bdr = c_accent;
		}
	}
	dst.draw(r, bg, nil, (0, 0));
	dst.border(r, 1, bdr, (0, 0));
	ty := y + (h - f_uibd.height) / 2;
	dst.text((x + pad, ty), fg, (0, 0), f_uibd, label);
	return r;
}

redraw(win: ref Window)
{
	if(win.image == nil)
		return;
	wr := win.image.r;
	w := wr.dx();
	h := wr.dy();
	if(w < 100 || h < 100)
		return;

	if(bufimg == nil || bufw != w || bufh != h){
		bufimg = display.newimage(Rect((0, 0), (w, h)), win.image.chans, 0, Draw->Black);
		if(bufimg == nil)
			return;
		bufw = w;
		bufh = h;
	}

	# Top toolbar
	bufimg.draw(Rect((0, 0), (w, BAR_H)), c_barbg, nil, (0, 0));
	bufimg.draw(Rect((0, BAR_H - 1), (w, BAR_H)), c_border, nil, (0, 0));

	bx := 10;
	by := (BAR_H - 26) / 2;
	play_lbl := "Play";
	if(running) play_lbl = "Pause";
	r_play = draw_pill(bufimg, bx, by, play_lbl, running, 1);
	bx = r_play.max.x + 6;
	r_step = draw_pill(bufimg, bx, by, "Step", 0, 0);
	bx = r_step.max.x + 6;
	r_spd = draw_pill(bufimg, bx, by, SPEED_NAMES[speed_idx], speed_idx > 1, 0);
	bx = r_spd.max.x + 12;

	r_preset = draw_pill(bufimg, bx, by, PRESET_NAMES[preset_idx], 0, 0);
	bx = r_preset.max.x + 6;
	r_rand = draw_pill(bufimg, bx, by, "Random", 0, 0);
	bx = r_rand.max.x + 6;
	r_clear = draw_pill(bufimg, bx, by, "Clear", 0, 0);
	bx = r_clear.max.x + 12;

	wrap_lbl := "Wrap";
	r_wrap = draw_pill(bufimg, bx, by, wrap_lbl, wrap, 0);
	bx = r_wrap.max.x + 6;
	r_zoom = draw_pill(bufimg, bx, by, sys->sprint("%dpx", cell_sz), 0, 0);

	# Universe canvas
	canvas_r := Rect((0, BAR_H), (w, h - STAT_H));
	bufimg.draw(canvas_r, c_dead, nil, (0, 0));

	ox := (w - grid_w * cell_sz) / 2;
	oy := BAR_H + ((h - BAR_H - STAT_H) - grid_h * cell_sz) / 2;
	if(ox < 0) ox = 0;
	if(oy < BAR_H) oy = BAR_H;

	# Subtle grid lines when zoomed in enough
	if(cell_sz >= 8){
		gw_px := grid_w * cell_sz;
		gh_px := grid_h * cell_sz;
		for(x := 0; x <= grid_w; x++){
			px := ox + x * cell_sz;
			bufimg.draw(Rect((px, oy), (px + 1, oy + gh_px)), c_gridline, nil, (0, 0));
		}
		for(y := 0; y <= grid_h; y++){
			py := oy + y * cell_sz;
			bufimg.draw(Rect((ox, py), (ox + gw_px, py + 1)), c_gridline, nil, (0, 0));
		}
	}

	# Draw live cells colored by age
	pad := 1;
	if(cell_sz < 8) pad = 0;
	for(y := 0; y < grid_h; y++){
		row := y * grid_w;
		py := oy + y * cell_sz + pad;
		py2 := oy + (y + 1) * cell_sz;
		if(py2 > h - STAT_H) py2 = h - STAT_H;
		for(x := 0; x < grid_w; x++){
			age := cur[row + x];
			if(age <= 0) continue;
			ci := 0;
			if(age >= 20) ci = 4;
			else if(age >= 10) ci = 3;
			else if(age >= 5) ci = 2;
			else if(age >= 2) ci = 1;
			px := ox + x * cell_sz + pad;
			px2 := ox + (x + 1) * cell_sz;
			if(px2 > w) px2 = w;
			bufimg.draw(Rect((px, py), (px2, py2)), c_ages[ci], nil, (0, 0));
		}
	}

	# Bottom status bar
	stat_r := Rect((0, h - STAT_H), (w, h));
	bufimg.draw(stat_r, c_barbg, nil, (0, 0));
	bufimg.draw(Rect((0, h - STAT_H), (w, h - STAT_H + 1)), c_subbdr, nil, (0, 0));
	sy := h - STAT_H + (STAT_H - f_ui.height) / 2;

	state_s := "Paused";
	if(running) state_s = "Running";
	left_s := sys->sprint("%s  |  Gen: %d  |  Pop: %d  |  Grid: %dx%d",
		state_s, gen, pop, grid_w, grid_h);
	bufimg.text((12, sy), c_ink, (0, 0), f_ui, left_s);

	right_s := "Drag: paint  Space: play  S: step  R: random  P: preset  C: clear";
	rw := f_ui.width(right_s);
	if(w - rw - 12 > f_ui.width(left_s) + 20)
		bufimg.text((w - rw - 12, sy), c_muted, (0, 0), f_ui, right_s);

	win.image.draw(wr, bufimg, nil, (0, 0));
	display.image.flush(Draw->Flushnow);
}

# --- Input Handling ---

in_rect(p: Point, r: Rect): int
{
	return p.x >= r.min.x && p.x < r.max.x && p.y >= r.min.y && p.y < r.max.y;
}

point_to_cell(win: ref Window, local: Point): (int, int)
{
	w := win.image.r.dx();
	h := win.image.r.dy();
	if(local.y < BAR_H || local.y >= h - STAT_H)
		return (-1, -1);
	ox := (w - grid_w * cell_sz) / 2;
	oy := BAR_H + ((h - BAR_H - STAT_H) - grid_h * cell_sz) / 2;
	if(ox < 0) ox = 0;
	if(oy < BAR_H) oy = BAR_H;
	gx := (local.x - ox) / cell_sz;
	gy := (local.y - oy) / cell_sz;
	if(local.x < ox || local.y < oy || gx < 0 || gx >= grid_w || gy < 0 || gy >= grid_h)
		return (-1, -1);
	return (gx, gy);
}

handle_press(win: ref Window, screen_pt: Point, erase_only: int)
{
	local := screen_pt.sub(win.image.r.min);

	# Toolbar clicks
	if(local.y < BAR_H){
		if(in_rect(local, r_play)){
			running = !running;
			redraw(win);
			return;
		}
		if(in_rect(local, r_step)){
			running = 0;
			step_life();
			redraw(win);
			return;
		}
		if(in_rect(local, r_spd)){
			speed_idx = (speed_idx + 1) % len SPEED_MS;
			redraw(win);
			return;
		}
		if(in_rect(local, r_preset)){
			running = 0;
			load_preset(preset_idx + 1);
			redraw(win);
			return;
		}
		if(in_rect(local, r_rand)){
			seed_random();
			redraw(win);
			return;
		}
		if(in_rect(local, r_clear)){
			running = 0;
			clear_grid();
			redraw(win);
			return;
		}
		if(in_rect(local, r_wrap)){
			wrap = !wrap;
			redraw(win);
			return;
		}
		if(in_rect(local, r_zoom)){
			zoom_idx = (zoom_idx + 1) % len ZOOM_SIZES;
			cell_sz = ZOOM_SIZES[zoom_idx];
			resize_grid_to_window(win, 1);
			redraw(win);
			return;
		}
		return;
	}

	# Canvas cell click
	(gx, gy) := point_to_cell(win, local);
	if(gx < 0)
		return;
	idx := gy * grid_w + gx;
	if(erase_only)
		paint_val = 0;
	else if(cur[idx] > 0)
		paint_val = 0;
	else
		paint_val = 1;

	dragging = 1;
	last_gx = gx;
	last_gy = gy;
	set_cell(gx, gy, paint_val);
	redraw(win);
}

handle_drag(win: ref Window, screen_pt: Point)
{
	local := screen_pt.sub(win.image.r.min);
	(gx, gy) := point_to_cell(win, local);
	if(gx < 0 || (gx == last_gx && gy == last_gy))
		return;
	last_gx = gx;
	last_gy = gy;
	set_cell(gx, gy, paint_val);
	redraw(win);
}

set_cell(gx, gy, val: int)
{
	idx := gy * grid_w + gx;
	old := cur[idx];
	if(val > 0 && old == 0){
		cur[idx] = 1;
		pop++;
	} else if(val == 0 && old > 0){
		cur[idx] = 0;
		pop--;
	}
}

handle_key(win: ref Window, k: int)
{
	case k {
	' ' =>
		running = !running;
		redraw(win);
	's' or 'S' or '.' =>
		running = 0;
		step_life();
		redraw(win);
	'r' or 'R' =>
		seed_random();
		redraw(win);
	'c' or 'C' =>
		running = 0;
		clear_grid();
		redraw(win);
	'p' or 'P' =>
		running = 0;
		load_preset(preset_idx + 1);
		redraw(win);
	'w' or 'W' =>
		wrap = !wrap;
		redraw(win);
	'z' or 'Z' =>
		zoom_idx = (zoom_idx + 1) % len ZOOM_SIZES;
		cell_sz = ZOOM_SIZES[zoom_idx];
		resize_grid_to_window(win, 1);
		redraw(win);
	'+' or '=' =>
		if(speed_idx < len SPEED_MS - 1) speed_idx++;
		redraw(win);
	'-' or '_' =>
		if(speed_idx > 0) speed_idx--;
		redraw(win);
	'q' or 'Q' or 17 =>	# q or Ctrl+Q
		stop_flag = 1;
		win.wmctl("exit");
		exit;
	}
}

# --- CLI Self-Test (-t) ---

assert_eq(label: string, got, want: int)
{
	if(got != want){
		sys->fprint(sys->fildes(2), "FAIL %s: got %d, want %d\n", label, got, want);
		raise "fail:test";
	}
}

run_selftest()
{
	# 1. Block (2x2 still life)
	wrap = 0;
	alloc_grid(10, 10);
	cur[4*10 + 4] = 1; cur[4*10 + 5] = 1;
	cur[5*10 + 4] = 1; cur[5*10 + 5] = 1;
	recount_pop();
	step_life();
	assert_eq("block pop", pop, 4);
	assert_eq("block cell (4,4) aged", cur[4*10 + 4], 2);

	# 2. Blinker (period-2 oscillator)
	alloc_grid(10, 10);
	cur[5*10 + 4] = 1; cur[5*10 + 5] = 1; cur[5*10 + 6] = 1;
	recount_pop();
	step_life();
	assert_eq("blinker gen1 pop", pop, 3);
	assert_eq("blinker vertical top", cur[4*10 + 5] > 0, 1);
	assert_eq("blinker vertical bot", cur[6*10 + 5] > 0, 1);
	assert_eq("blinker left cleared", cur[5*10 + 4], 0);
	step_life();
	assert_eq("blinker gen2 restored", cur[5*10 + 4] > 0, 1);

	# 3. Glider translates (+1, +1) every 4 generations
	alloc_grid(20, 20);
	# Standard glider at (1,0), (2,1), (0,2), (1,2), (2,2)
	cur[0*20 + 1] = 1;
	cur[1*20 + 2] = 1;
	cur[2*20 + 0] = 1; cur[2*20 + 1] = 1; cur[2*20 + 2] = 1;
	recount_pop();
	for(i := 0; i < 4; i++)
		step_life();
	assert_eq("glider pop after 4", pop, 5);
	assert_eq("glider shifted (2,1)", cur[1*20 + 2] > 0, 1);
	assert_eq("glider shifted (3,2)", cur[2*20 + 3] > 0, 1);
	assert_eq("glider shifted (3,3)", cur[3*20 + 3] > 0, 1);

	# 4. Toroidal wrap preserves glider over 40 gens on a 12x12 grid
	wrap = 1;
	alloc_grid(12, 12);
	cur[0*12 + 1] = 1;
	cur[1*12 + 2] = 1;
	cur[2*12 + 0] = 1; cur[2*12 + 1] = 1; cur[2*12 + 2] = 1;
	recount_pop();
	for(i = 0; i < 40; i++)
		step_life();
	assert_eq("wrapped glider pop after 40", pop, 5);

	# 5. Gosper Glider Gun emits gliders (36 -> >36 after 40 gens)
	wrap = 0;
	alloc_grid(60, 40);
	load_preset(0);
	assert_eq("gosper initial pop", pop, 36);
	for(i = 0; i < 40; i++)
		step_life();
	if(pop <= 36){
		sys->fprint(sys->fildes(2), "FAIL gosper gun: pop %d <= 36 after 40 gens\n", pop);
		raise "fail:test";
	}

	sys->print("wm/life -t: OK (Block, Blinker, Glider, toroidal wrap, and Gosper Gun verified)\n");
}
