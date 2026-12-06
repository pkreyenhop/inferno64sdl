implement Game2048;

#
# wm/2048 — Native Limbo 2048 for Inferno
#   - Classic 4x4 slide-and-merge rules (single merge per tile per move, 90% 2 / 10% 4 spawn)
#   - Arrow keys, WASD, HJKL, and mouse-drag swipe controls
#   - Full Undo stack, persistent Best Score (/usr/inferno/lib/2048_best)
#   - 2048 victory banner with Keep Going endless mode & Game Over detection
#   - -t CLI self-test verifying slide, merge, no double-merge, and game-over rules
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

Game2048: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

# Layout
BAR_H:  con 56;
STAT_H: con 28;

# Classic 2048 warm palette
C_BG:      con int 16rfaf8efff;
C_BOARD:   con int 16rbbada0ff;
C_EMPTY:   con int 16rcdc1b4ff;
C_INKDARK: con int 16r776e65ff;
C_INKLT:   con int 16rf9f6f2ff;
C_BARBG:   con int 16rf4f0e6ff;
C_BORDER:  con int 16rd8cfc0ff;
C_BADGE:   con int 16rbbada0ff;
C_BTN:     con int 16r8f7a66ff;
C_NEWBDR:  con int 16r2563ebff;
C_WINBG:   con int 16redc22eff;
C_LOSEBG:  con int 16r3c3a32ff;

# Tile colors: index 0=empty, 1=2, 2=4, 3=8, ..., 11=2048, 12=4096+
TILE_COLORS := array[] of {
	int 16rcdc1b4ff,	# 0 (empty)
	int 16reee4daff,	# 2
	int 16rede0c8ff,	# 4
	int 16rf2b179ff,	# 8
	int 16rf59563ff,	# 16
	int 16rf67c5fff,	# 32
	int 16rf65e3bff,	# 64
	int 16redcf72ff,	# 128
	int 16redcc61ff,	# 256
	int 16redc850ff,	# 512
	int 16redc53fff,	# 1024
	int 16redc22eff,	# 2048
	int 16r3c3a32ff,	# 4096+
};

# Directions
DIR_LEFT, DIR_RIGHT, DIR_UP, DIR_DOWN: con iota;

Snap: adt {
	grid: array of int;
	score: int;
};

# Globals
display: ref Display;
f_ui, f_uibd, f_big, f_med, f_sm: ref Font;

c_bg, c_board, c_inkdark, c_inklt, c_barbg, c_border, c_badge, c_btn, c_newbdr: ref Image;
c_winbg, c_losebg: ref Image;
c_tiles: array of ref Image;

bufimg: ref Image;
bufw := 0;
bufh := 0;

# Game state
grid: array of int;	# 16 cells (row-major 4x4)
score := 0;
best := 0;
won := 0;
keep_going := 0;
game_over := 0;
show_help := 0;
new_idx := -1;
history: list of ref Snap;
rng_seed := 24681357;

# Mouse swipe tracking
swipe_active := 0;
swipe_start: Point;

# Hit rects
r_undo, r_new, r_help, r_keep, r_help_close: Rect;

BEST_FILE: con "/usr/inferno/lib/2048_best";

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
		sys->fprint(sys->fildes(2), "2048: cannot load draw/wmclient\n");
		raise "fail:load";
	}
	wmclient->init();
	if(ctxt == nil)
		ctxt = wmclient->makedrawcontext();
	if(ctxt == nil){
		sys->fprint(sys->fildes(2), "2048: no draw context\n");
		raise "fail:nodraw";
	}
	display = ctxt.display;
	rng_seed = sys->millisec() ^ 16r49a2c71;
	init_resources();
	load_best();
	new_game();

	win := wmclient->window(ctxt, "2048", Wmclient->Appl);
	sz := win.displayr.size();
	side := 490;
	if(side > sz.x - 40) side = sz.x - 40;
	if(side > sz.y - 120) side = sz.y - 120;
	win.reshape(((0, 0), (side, side + BAR_H + STAT_H)));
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
		if(win.pointer(*p))
			break;
		if(win.image == nil)
			break;
		b1 := (p.buttons & 1) != 0;
		pb1 := (prev_b & 1) != 0;
		if(b1 && !pb1){
			handle_press(win, p.xy);
		} else if(!b1 && pb1 && swipe_active){
			swipe_active = 0;
			handle_swipe(win, p.xy);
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
	f_big = Font.open(display, "/fonts/vera/verabd/verabd.20.font");
	if(f_big == nil) f_big = f_uibd;
	f_med = Font.open(display, "/fonts/vera/verabd/verabd.16.font");
	if(f_med == nil) f_med = f_uibd;
	f_sm = Font.open(display, "/fonts/vera/verabd/verabd.12.font");
	if(f_sm == nil) f_sm = f_ui;

	c_bg      = display.color(C_BG);
	c_board   = display.color(C_BOARD);
	c_inkdark = display.color(C_INKDARK);
	c_inklt   = display.color(C_INKLT);
	c_barbg   = display.color(C_BARBG);
	c_border  = display.color(C_BORDER);
	c_badge   = display.color(C_BADGE);
	c_btn     = display.color(C_BTN);
	c_newbdr  = display.color(C_NEWBDR);
	c_winbg   = display.color(C_WINBG);
	c_losebg  = display.color(C_LOSEBG);

	c_tiles = array[len TILE_COLORS] of ref Image;
	for(i := 0; i < len TILE_COLORS; i++)
		c_tiles[i] = display.color(TILE_COLORS[i]);
}

# --- Persistence ---

load_best()
{
	fd := sys->open(BEST_FILE, Sys->OREAD);
	if(fd == nil)
		return;
	buf := array[32] of byte;
	n := sys->read(fd, buf, len buf);
	if(n > 0)
		best = int string buf[0:n];
}

save_best()
{
	if(sys->stat("/usr/inferno/lib").t0 < 0)
		return;
	fd := sys->create(BEST_FILE, Sys->OWRITE, 8r644);
	if(fd == nil)
		return;
	s := sys->sprint("%d\n", best);
	sys->write(fd, array of byte s, len s);
}

# --- Core 2048 Engine ---

next_rand(): int
{
	rng_seed = (rng_seed * 1103515245 + 12345) & 16r7fffffff;
	return (rng_seed >> 16) & 16r7fff;
}

new_game()
{
	grid = array[16] of int;
	for(i := 0; i < 16; i++)
		grid[i] = 0;
	score = 0;
	won = 0;
	keep_going = 0;
	game_over = 0;
	new_idx = -1;
	history = nil;
	spawn_tile();
	spawn_tile();
}

spawn_tile(): int
{
	empties := array[16] of int;
	n := 0;
	for(i := 0; i < 16; i++)
		if(grid[i] == 0)
			empties[n++] = i;
	if(n == 0)
		return 0;
	pick_i := empties[next_rand() % n];
	val := 2;
	if((next_rand() % 10) == 0)
		val = 4;
	grid[pick_i] = val;
	new_idx = pick_i;
	return 1;
}

# Slide and merge a 4-element line toward index 0; returns (new_line, points, moved)
slide_line(line: array of int): (array of int, int, int)
{
	# Compact non-zero values
	comp := array[4] of int;
	cn := 0;
	for(i := 0; i < 4; i++){
		comp[i] = 0;
		if(line[i] != 0)
			comp[cn++] = line[i];
	}

	out := array[4] of int;
	for(i = 0; i < 4; i++) out[i] = 0;
	oi := 0;
	pts := 0;
	i = 0;
	while(i < cn){
		if(i + 1 < cn && comp[i] == comp[i + 1]){
			m := comp[i] * 2;
			out[oi++] = m;
			pts += m;
			i += 2;
		} else {
			out[oi++] = comp[i];
			i++;
		}
	}

	moved := 0;
	for(i = 0; i < 4; i++)
		if(out[i] != line[i])
			moved = 1;
	return (out, pts, moved);
}

apply_move_raw(dir: int): (int, int)
{
	moved := 0;
	pts := 0;
	line := array[4] of int;

	for(i := 0; i < 4; i++){
		for(j := 0; j < 4; j++){
			case dir {
			DIR_LEFT  => line[j] = grid[i * 4 + j];
			DIR_RIGHT => line[j] = grid[i * 4 + (3 - j)];
			DIR_UP    => line[j] = grid[j * 4 + i];
			DIR_DOWN  => line[j] = grid[(3 - j) * 4 + i];
			}
		}
		(out, p, m) := slide_line(line);
		if(m) moved = 1;
		pts += p;
		for(j = 0; j < 4; j++){
			case dir {
			DIR_LEFT  => grid[i * 4 + j] = out[j];
			DIR_RIGHT => grid[i * 4 + (3 - j)] = out[j];
			DIR_UP    => grid[j * 4 + i] = out[j];
			DIR_DOWN  => grid[(3 - j) * 4 + i] = out[j];
			}
		}
	}
	return (moved, pts);
}

can_move(): int
{
	for(r := 0; r < 4; r++){
		for(c := 0; c < 4; c++){
			v := grid[r * 4 + c];
			if(v == 0)
				return 1;
			if(c < 3 && grid[r * 4 + c + 1] == v)
				return 1;
			if(r < 3 && grid[(r + 1) * 4 + c] == v)
				return 1;
		}
	}
	return 0;
}

do_move(dir: int): int
{
	if(game_over || (won && !keep_going))
		return 0;

	snap := array[16] of int;
	snap[0:] = grid;
	old_score := score;

	(moved, pts) := apply_move_raw(dir);
	if(!moved)
		return 0;

	history = ref Snap(snap, old_score) :: history;
	score += pts;
	if(score > best){
		best = score;
		save_best();
	}

	spawn_tile();

	if(!won){
		for(i := 0; i < 16; i++)
			if(grid[i] >= 2048)
				won = 1;
	}
	if(!can_move())
		game_over = 1;
	return 1;
}

do_undo(): int
{
	if(history == nil)
		return 0;
	s := hd history;
	history = tl history;
	grid[0:] = s.grid;
	score = s.score;
	game_over = 0;
	new_idx = -1;
	return 1;
}

# --- Rendering ---

tile_color_idx(v: int): int
{
	if(v <= 0) return 0;
	idx := 0;
	t := v;
	while(t > 1){
		t >>= 1;
		idx++;
	}
	if(idx >= len c_tiles)
		idx = len c_tiles - 1;
	return idx;
}

draw_btn(dst: ref Image, x, y: int, label: string, bg: ref Image): Rect
{
	pad := 10;
	tw := f_uibd.width(label);
	h := 30;
	w := tw + pad * 2;
	r := Rect((x, y), (x + w, y + h));
	dst.draw(r, bg, nil, (0, 0));
	ty := y + (h - f_uibd.height) / 2;
	dst.text((x + pad, ty), c_inklt, (0, 0), f_uibd, label);
	return r;
}

draw_badge(dst: ref Image, x, y, w, h: int, label, val: string)
{
	r := Rect((x, y), (x + w, y + h));
	dst.draw(r, c_badge, nil, (0, 0));
	lw := f_sm.width(label);
	dst.text((x + (w - lw) / 2, y + 3), c_inklt, (0, 0), f_sm, label);
	vw := f_uibd.width(val);
	dst.text((x + (w - vw) / 2, y + 17), c_inklt, (0, 0), f_uibd, val);
}

redraw(win: ref Window)
{
	if(win.image == nil)
		return;
	wr := win.image.r;
	w := wr.dx();
	h := wr.dy();
	if(w < 220 || h < 280)
		return;

	if(bufimg == nil || bufw != w || bufh != h){
		bufimg = display.newimage(Rect((0, 0), (w, h)), win.image.chans, 0, Draw->White);
		if(bufimg == nil)
			return;
		bufw = w;
		bufh = h;
	}

	# Full background
	bufimg.draw(Rect((0, 0), (w, h)), c_bg, nil, (0, 0));

	# Top bar
	bufimg.draw(Rect((0, 0), (w, BAR_H)), c_barbg, nil, (0, 0));
	bufimg.draw(Rect((0, BAR_H - 1), (w, BAR_H)), c_border, nil, (0, 0));

	bufimg.text((14, (BAR_H - f_big.height) / 2), c_inkdark, (0, 0), f_big, "2048");

	# Right-aligned ?, New & Undo buttons + Score & Best badges
	by := (BAR_H - 30) / 2;
	hw := f_uibd.width("?") + 18;
	nw := f_uibd.width("New") + 18;
	uw := f_uibd.width("Undo") + 18;
	hbg := c_btn;
	if(show_help) hbg = c_newbdr;
	r_help = draw_btn(bufimg, w - 12 - hw, by, "?", hbg);
	r_new  = draw_btn(bufimg, r_help.min.x - 6 - nw, by, "New", c_btn);
	r_undo = draw_btn(bufimg, r_new.min.x - 6 - uw, by, "Undo", c_btn);

	bw := 68;
	bh := 38;
	bgy := (BAR_H - bh) / 2;
	draw_badge(bufimg, r_undo.min.x - 10 - bw, bgy, bw, bh, "BEST", sys->sprint("%d", best));
	draw_badge(bufimg, r_undo.min.x - 10 - bw * 2 - 6, bgy, bw, bh, "SCORE", sys->sprint("%d", score));

	# Board geometry (centered square)
	avail_w := w - 24;
	avail_h := h - BAR_H - STAT_H - 24;
	bside := avail_w;
	if(avail_h < bside) bside = avail_h;
	if(bside < 180) bside = 180;
	bx0 := (w - bside) / 2;
	by0 := BAR_H + (h - BAR_H - STAT_H - bside) / 2;

	board_r := Rect((bx0, by0), (bx0 + bside, by0 + bside));
	bufimg.draw(board_r, c_board, nil, (0, 0));

	gap := bside / 34;
	if(gap < 6) gap = 6;
	ts := (bside - 5 * gap) / 4;
	# Re-center inner grid inside board_r
	inner := 4 * ts + 3 * gap;
	ix0 := bx0 + (bside - inner) / 2;
	iy0 := by0 + (bside - inner) / 2;

	for(r := 0; r < 4; r++){
		for(c := 0; c < 4; c++){
			idx := r * 4 + c;
			v := grid[idx];
			tx := ix0 + c * (ts + gap);
			ty := iy0 + r * (ts + gap);
			tr := Rect((tx, ty), (tx + ts, ty + ts));

			ci := tile_color_idx(v);
			bufimg.draw(tr, c_tiles[ci], nil, (0, 0));
			if(idx == new_idx && v > 0)
				bufimg.border(tr, 2, c_newbdr, (0, 0));

			if(v > 0){
				s := sys->sprint("%d", v);
				f := f_big;
				if(v >= 1000) f = f_med;
				if(v >= 10000) f = f_uibd;
				fg := c_inklt;
				if(v <= 4) fg = c_inkdark;
				tw := f.width(s);
				bufimg.text((tx + (ts - tw) / 2, ty + (ts - f.height) / 2), fg, (0, 0), f, s);
			}
		}
	}

	# Help screen overlay (takes priority over victory/game-over banner)
	r_keep = Rect((0, 0), (0, 0));
	r_help_close = Rect((0, 0), (0, 0));
	if(show_help){
		ow := bside - 16;
		if(ow < 260) ow = w - 24;
		oh := 336;
		if(oh > bside - 8) oh = bside - 8;
		ox := bx0 + (bside - ow) / 2;
		oy := by0 + (bside - oh) / 2;
		hr := Rect((ox, oy), (ox + ow, oy + oh));
		bufimg.draw(hr, c_bg, nil, (0, 0));
		bufimg.border(hr, 2, c_btn, (0, 0));

		# Header strip
		bufimg.draw(Rect((ox + 2, oy + 2), (ox + ow - 2, oy + 40)), c_barbg, nil, (0, 0));
		bufimg.draw(Rect((ox + 2, oy + 40), (ox + ow - 2, oy + 41)), c_border, nil, (0, 0));
		htitle := "HOW TO PLAY 2048";
		htw := f_med.width(htitle);
		bufimg.text((ox + (ow - htw) / 2, oy + 12), c_inkdark, (0, 0), f_med, htitle);

		lines := array[] of {
			"Goal: Slide tiles to merge matching numbers",
			"and reach the 2048 tile (or keep going!).",
			"",
			"Rules:",
			"  - Each move slides all tiles in one direction.",
			"  - Equal neighbors merge once per move.",
			"  - A new 2 (90%) or 4 (10%) spawns (blue).",
			"  - Game ends when no moves remain.",
			"",
			"Controls:",
			"  Arrows / WASD / HJKL / Swipe : Slide tiles",
			"  U / Z : Undo     N : New     ? : Help     Q : Quit",
		};
		ly := oy + 52;
		lh := f_ui.height + 4;
		for(li := 0; li < len lines; li++){
			s := lines[li];
			if(s == ""){
				ly += lh / 2;
				continue;
			}
			f := f_ui;
			if(s == "Rules:" || s == "Controls:")
				f = f_uibd;
			if(ly + lh < oy + oh - 46)
				bufimg.text((ox + 16, ly), c_inkdark, (0, 0), f, s);
			ly += lh;
		}

		cw := f_uibd.width("Got it") + 28;
		r_help_close = draw_btn(bufimg, ox + (ow - cw) / 2, oy + oh - 42, "Got it", c_btn);
	} else if(game_over || (won && !keep_going)){
		oh := 104;
		ow := bside - 32;
		ox := bx0 + (bside - ow) / 2;
		oy := by0 + (bside - oh) / 2;
		ovr := Rect((ox, oy), (ox + ow, oy + oh));
		bg := c_losebg;
		title := "Game Over!";
		if(won && !keep_going){
			bg = c_winbg;
			title = "You reached 2048!";
		}
		bufimg.draw(ovr, bg, nil, (0, 0));
		bufimg.border(ovr, 2, c_inklt, (0, 0));
		tw := f_big.width(title);
		bufimg.text((ox + (ow - tw) / 2, oy + 16), c_inklt, (0, 0), f_big, title);

		if(won && !keep_going){
			kw := f_uibd.width("Keep Going") + 20;
			r_keep = draw_btn(bufimg, ox + (ow - kw) / 2, oy + 56, "Keep Going", c_btn);
		} else {
			sub := "Press N for New Game or U to Undo";
			sw := f_ui.width(sub);
			bufimg.text((ox + (ow - sw) / 2, oy + 60), c_inklt, (0, 0), f_ui, sub);
		}
	}

	# Bottom status bar
	stat_r := Rect((0, h - STAT_H), (w, h));
	bufimg.draw(stat_r, c_barbg, nil, (0, 0));
	bufimg.draw(Rect((0, h - STAT_H), (w, h - STAT_H + 1)), c_border, nil, (0, 0));
	sy := h - STAT_H + (STAT_H - f_ui.height) / 2;
	hint := "Arrows/WASD/Swipe: slide  |  U: undo  |  N: new  |  ?: help";
	bufimg.text((12, sy), c_inkdark, (0, 0), f_ui, hint);

	win.image.draw(wr, bufimg, nil, (0, 0));
	display.image.flush(Draw->Flushnow);
}

# --- Input Handling ---

in_rect(p: Point, r: Rect): int
{
	return p.x >= r.min.x && p.x < r.max.x && p.y >= r.min.y && p.y < r.max.y;
}

handle_press(win: ref Window, screen_pt: Point)
{
	local := screen_pt.sub(win.image.r.min);

	if(in_rect(local, r_help)){
		show_help = !show_help;
		redraw(win);
		return;
	}
	if(show_help){
		show_help = 0;
		redraw(win);
		return;
	}
	if(in_rect(local, r_new)){
		new_game();
		redraw(win);
		return;
	}
	if(in_rect(local, r_undo)){
		if(do_undo())
			redraw(win);
		return;
	}
	if(won && !keep_going && in_rect(local, r_keep)){
		keep_going = 1;
		redraw(win);
		return;
	}

	if(local.y >= BAR_H){
		swipe_active = 1;
		swipe_start = local;
	}
}

handle_swipe(win: ref Window, screen_pt: Point)
{
	if(show_help)
		return;
	local := screen_pt.sub(win.image.r.min);
	dx := local.x - swipe_start.x;
	dy := local.y - swipe_start.y;
	adx := dx; if(adx < 0) adx = -adx;
	ady := dy; if(ady < 0) ady = -ady;
	if(adx < 24 && ady < 24)
		return;
	dir := DIR_LEFT;
	if(adx >= ady){
		if(dx > 0) dir = DIR_RIGHT;
		else dir = DIR_LEFT;
	} else {
		if(dy > 0) dir = DIR_DOWN;
		else dir = DIR_UP;
	}
	if(do_move(dir))
		redraw(win);
}

handle_key(win: ref Window, k: int)
{
	if(k == '?' || k == (Keyboard->KF|1)){
		show_help = !show_help;
		redraw(win);
		return;
	}
	if(show_help){
		if(k == Keyboard->Esc || k == ' ' || k == '\n' || k == '\r'){
			show_help = 0;
			redraw(win);
		} else if(k == 'q' || k == 'Q' || k == 17){
			win.wmctl("exit");
			exit;
		}
		return;
	}
	case k {
	Keyboard->Left or 'a' or 'A' or 'h' or 'H' =>
		if(do_move(DIR_LEFT)) redraw(win);
	Keyboard->Right or 'd' or 'D' or 'l' or 'L' =>
		if(do_move(DIR_RIGHT)) redraw(win);
	Keyboard->Up or 'w' or 'W' or 'k' or 'K' =>
		if(do_move(DIR_UP)) redraw(win);
	Keyboard->Down or 's' or 'S' or 'j' or 'J' =>
		if(do_move(DIR_DOWN)) redraw(win);
	'u' or 'U' or 'z' or 'Z' =>
		if(do_undo()) redraw(win);
	'n' or 'N' =>
		new_game();
		redraw(win);
	' ' or '\n' or '\r' =>
		if(won && !keep_going){
			keep_going = 1;
			redraw(win);
		}
	'q' or 'Q' or 17 =>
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
	# 1. [2, 2, 2, 2] -> [4, 4, 0, 0], pts=8
	(l1, p1, m1) := slide_line(array[] of { 2, 2, 2, 2 });
	assert_eq("2222 moved", m1, 1);
	assert_eq("2222 pts", p1, 8);
	assert_eq("2222[0]", l1[0], 4);
	assert_eq("2222[1]", l1[1], 4);
	assert_eq("2222[2]", l1[2], 0);
	assert_eq("2222[3]", l1[3], 0);

	# 2. No double merge in one move: [4, 2, 2, 0] -> [4, 4, 0, 0]
	(l2, p2, m2) := slide_line(array[] of { 4, 2, 2, 0 });
	assert_eq("4220 moved", m2, 1);
	assert_eq("4220 pts", p2, 4);
	assert_eq("4220[0]", l2[0], 4);
	assert_eq("4220[1]", l2[1], 4);
	assert_eq("4220[2]", l2[2], 0);

	# 3. No-op slide: [4, 2, 8, 0] -> moved=0
	(l3, p3, m3) := slide_line(array[] of { 4, 2, 8, 0 });
	assert_eq("noop moved", m3, 0);
	assert_eq("noop pts", p3, 0);
	assert_eq("noop[2]", l3[2], 8);

	# 4. Full board directional slide (Right and Down)
	grid = array[] of {
		2, 0, 2, 4,
		0, 0, 0, 0,
		0, 0, 0, 0,
		0, 0, 0, 0,
	};
	(mr, pr) := apply_move_raw(DIR_RIGHT);
	assert_eq("right moved", mr, 1);
	assert_eq("right pts", pr, 4);
	assert_eq("right[2]", grid[2], 4);
	assert_eq("right[3]", grid[3], 4);

	(md, pd) := apply_move_raw(DIR_DOWN);
	assert_eq("down moved", md, 1);
	assert_eq("down pts", pd, 0);
	assert_eq("down[14]", grid[14], 4);
	assert_eq("down[15]", grid[15], 4);

	# 5. Game over detection
	grid = array[] of {
		2, 4, 2, 4,
		4, 2, 4, 2,
		2, 4, 2, 4,
		4, 2, 4, 2,
	};
	assert_eq("checkerboard locked", can_move(), 0);
	grid[15] = 4;	# now (3,2)=4 and (3,3)=4 can merge
	assert_eq("adjacent equal playable", can_move(), 1);

	sys->print("wm/2048 -t: OK (slide, merge, no double-merge, directional moves, and game-over verified)\n");
}
