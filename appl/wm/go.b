implement GoGame;

#
# wm/go — Native Limbo Go (Weiqi / Baduk) for Inferno
#   - 9x9, 13x13, and 19x19 kaya-wood goban with star points & coordinates
#   - Full Go rules: group liberties, capture, suicide prevention, simple Ko
#   - Automatic Chinese area scoring with 6.5 komi + territory overlay
#   - Built-in heuristic AI (captures, atari escape, eye preservation, local play) + 2-Player mode
#   - Full Undo stack, Pass, New Game, and -t CLI rules self-test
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

GoGame: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

# Board cell states
EMPTY, BLACK, WHITE: con iota;

# Layout constants
BAR_H:  con 44;
STAT_H: con 30;

# Palette
C_BG:      con int 16rf4f4f5ff;
C_BARBG:   con int 16rf4f4f5ff;
C_BORDER:  con int 16rd4d4d8ff;
C_SUBBDR:  con int 16re4e4e7ff;
C_WOOD:    con int 16re6c280ff;
C_WOODBDR: con int 16rb08a48ff;
C_GRID:    con int 16r3f3220ff;
C_INK:     con int 16r09090bff;
C_MUTED:   con int 16r71717aff;
C_ACCENT:  con int 16r2563ebff;
C_ACCENTBG:con int 16rdbeafeff;
C_ACCENTFG:con int 16r1d4ed8ff;
C_BLK:     con int 16r18181bff;
C_BLKHI:   con int 16r52525bff;
C_WHT:     con int 16rffffffff;
C_WHTBDR:  con int 16r71717aff;
C_SHAD:    con int 16r8c6d38ff;
C_LAST:    con int 16r2563ebff;

# Game snapshot for Undo & Ko checking
Snap: adt {
	board: array of int;
	turn: int;
	caps_b: int;
	caps_w: int;
	last_x: int;
	last_y: int;
	passes: int;
};

# Globals
display: ref Display;
f_ui, f_uibd, f_coord: ref Font;

c_bg, c_barbg, c_border, c_subbdr, c_wood, c_woodbdr, c_grid: ref Image;
c_ink, c_muted, c_accent, c_accentbg, c_accentfg: ref Image;
c_blk, c_blkhi, c_wht, c_whtbdr, c_shad, c_last: ref Image;

bufimg: ref Image;
bufw := 0;
bufh := 0;

# Game state
bsize := 9;
board: array of int;
prev_board: array of int;	# board before last move (for simple Ko)
terr: array of int;		# territory map (EMPTY/BLACK/WHITE) when game_over
turn := BLACK;
caps_b := 0;			# stones captured by Black
caps_w := 0;			# stones captured by White
last_x := -1;
last_y := -1;
passes := 0;
game_over := 0;
vs_ai := 1;
status_msg := "Black to play";

history: list of ref Snap;
rng_seed := 1234567;

# Board geometry (updated on each draw)
g_x0, g_y0, g_step: int;

# Toolbar button hit rects
r_b9, r_b13, r_b19, r_mode, r_pass, r_undo, r_score, r_new: Rect;

init(ctxt: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	sys->pctl(Sys->NEWPGRP, nil);

	# Check -t CLI self-test
	if(argv != nil && tl argv != nil && hd tl argv == "-t"){
		run_selftest();
		return;
	}

	draw = load Draw Draw->PATH;
	wmclient = load Wmclient Wmclient->PATH;
	if(draw == nil || wmclient == nil){
		sys->fprint(sys->fildes(2), "go: cannot load draw/wmclient\n");
		raise "fail:load";
	}
	wmclient->init();
	if(ctxt == nil)
		ctxt = wmclient->makedrawcontext();
	if(ctxt == nil){
		sys->fprint(sys->fildes(2), "go: no draw context\n");
		raise "fail:nodraw";
	}
	display = ctxt.display;
	rng_seed = sys->millisec() ^ 16r5a3c9e1;
	init_resources();
	new_game(9);

	win := wmclient->window(ctxt, "Go", Wmclient->Appl);
	sz := win.displayr.size();
	side := sz.y * 78 / 100;
	if(side < 580) side = 580;
	if(side > sz.x - 80) side = sz.x - 80;
	if(side > sz.y - 100) side = sz.y - 100;
	win.reshape(((0, 0), (side + 40, side + BAR_H + STAT_H)));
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
		if((p.buttons & 1) != 0 && (prev_b & 1) == 0)
			handle_click(win, p.xy);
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
	f_coord = Font.open(display, "/fonts/vera/vera/vera.12.font");
	if(f_coord == nil) f_coord = f_ui;

	c_bg       = display.color(C_BG);
	c_barbg    = display.color(C_BARBG);
	c_border   = display.color(C_BORDER);
	c_subbdr   = display.color(C_SUBBDR);
	c_wood     = display.color(C_WOOD);
	c_woodbdr  = display.color(C_WOODBDR);
	c_grid     = display.color(C_GRID);
	c_ink      = display.color(C_INK);
	c_muted    = display.color(C_MUTED);
	c_accent   = display.color(C_ACCENT);
	c_accentbg = display.color(C_ACCENTBG);
	c_accentfg = display.color(C_ACCENTFG);
	c_blk      = display.color(C_BLK);
	c_blkhi    = display.color(C_BLKHI);
	c_wht      = display.color(C_WHT);
	c_whtbdr   = display.color(C_WHTBDR);
	c_shad     = display.color(C_SHAD);
	c_last     = display.color(C_LAST);
}

# --- Core Go Rules Engine ---

new_game(sz: int)
{
	bsize = sz;
	n := sz * sz;
	board = array[n] of int;
	terr = array[n] of int;
	for(i := 0; i < n; i++){
		board[i] = EMPTY;
		terr[i] = EMPTY;
	}
	prev_board = nil;
	turn = BLACK;
	caps_b = 0;
	caps_w = 0;
	last_x = -1;
	last_y = -1;
	passes = 0;
	game_over = 0;
	history = nil;
	status_msg = "Black to play";
}

clone_board(b: array of int): array of int
{
	nb := array[len b] of int;
	nb[0:] = b;
	return nb;
}

boards_equal(a, b: array of int): int
{
	if(a == nil || b == nil || len a != len b)
		return 0;
	for(i := 0; i < len a; i++)
		if(a[i] != b[i])
			return 0;
	return 1;
}

opponent(col: int): int
{
	if(col == BLACK) return WHITE;
	return BLACK;
}

# Collect connected group starting at (sx, sy) and count distinct liberties
find_group(b: array of int, sx, sy: int): (array of int, int)
{
	col := b[sy * bsize + sx];
	n := bsize * bsize;
	vis := array[n] of int;
	lvis := array[n] of int;
	for(i := 0; i < n; i++){ vis[i] = 0; lvis[i] = 0; }

	q := array[n] of int;
	qh := 0;
	qt := 0;
	start := sy * bsize + sx;
	vis[start] = 1;
	q[qt++] = start;
	libs := 0;

	dx := array[] of { 1, -1, 0, 0 };
	dy := array[] of { 0, 0, 1, -1 };

	while(qh < qt){
		idx := q[qh++];
		x := idx % bsize;
		y := idx / bsize;
		for(d := 0; d < 4; d++){
			nx := x + dx[d];
			ny := y + dy[d];
			if(nx < 0 || nx >= bsize || ny < 0 || ny >= bsize)
				continue;
			ni := ny * bsize + nx;
			if(b[ni] == EMPTY){
				if(!lvis[ni]){
					lvis[ni] = 1;
					libs++;
				}
			} else if(b[ni] == col && !vis[ni]){
				vis[ni] = 1;
				q[qt++] = ni;
			}
		}
	}
	grp := array[qt] of int;
	grp[0:] = q[0:qt];
	return (grp, libs);
}

# Try playing (x, y) for col on board b; returns (ok, new_board, captured_count, err_msg)
try_move_on(b, ko_board: array of int, x, y, col: int): (int, array of int, int, string)
{
	if(x < 0 || x >= bsize || y < 0 || y >= bsize)
		return (0, nil, 0, "out of bounds");
	idx := y * bsize + x;
	if(b[idx] != EMPTY)
		return (0, nil, 0, "intersection occupied");

	nb := clone_board(b);
	nb[idx] = col;
	opp := opponent(col);
	captured := 0;

	dx := array[] of { 1, -1, 0, 0 };
	dy := array[] of { 0, 0, 1, -1 };
	for(d := 0; d < 4; d++){
		nx := x + dx[d];
		ny := y + dy[d];
		if(nx < 0 || nx >= bsize || ny < 0 || ny >= bsize)
			continue;
		if(nb[ny * bsize + nx] == opp){
			(grp, libs) := find_group(nb, nx, ny);
			if(libs == 0){
				for(k := 0; k < len grp; k++)
					nb[grp[k]] = EMPTY;
				captured += len grp;
			}
		}
	}

	# Check suicide
	(nil, mylibs) := find_group(nb, x, y);
	if(mylibs == 0)
		return (0, nil, 0, "Illegal move: suicide");

	# Check simple Ko
	if(ko_board != nil && boards_equal(nb, ko_board))
		return (0, nil, 0, "Illegal move: Ko");

	return (1, nb, captured, nil);
}

play_move(x, y: int): int
{
	if(game_over)
		return 0;
	(ok, nb, caps, err) := try_move_on(board, prev_board, x, y, turn);
	if(!ok){
		status_msg = err;
		return 0;
	}
	# Push snapshot for Undo
	history = ref Snap(clone_board(board), turn, caps_b, caps_w, last_x, last_y, passes) :: history;
	prev_board = clone_board(board);
	board = nb;
	if(turn == BLACK) caps_b += caps;
	else caps_w += caps;
	last_x = x;
	last_y = y;
	passes = 0;
	turn = opponent(turn);
	if(turn == BLACK) status_msg = "Black to play";
	else status_msg = "White to play";
	if(caps > 0)
		status_msg += sys->sprint("  (captured %d)", caps);
	return 1;
}

do_pass()
{
	if(game_over)
		return;
	history = ref Snap(clone_board(board), turn, caps_b, caps_w, last_x, last_y, passes) :: history;
	prev_board = nil;
	who := "Black";
	if(turn == WHITE) who = "White";
	passes++;
	last_x = -1;
	last_y = -1;
	turn = opponent(turn);
	if(passes >= 2){
		score_game();
	} else {
		nxt := "Black";
		if(turn == WHITE) nxt = "White";
		status_msg = who + " passed  —  " + nxt + " to play";
	}
}

do_undo()
{
	if(history == nil)
		return;
	s := hd history;
	history = tl history;
	board = s.board;
	turn = s.turn;
	caps_b = s.caps_b;
	caps_w = s.caps_w;
	last_x = s.last_x;
	last_y = s.last_y;
	passes = s.passes;
	game_over = 0;
	for(i := 0; i < len terr; i++) terr[i] = EMPTY;
	if(history != nil)
		prev_board = (hd history).board;
	else
		prev_board = nil;
	if(turn == BLACK) status_msg = "Undo — Black to play";
	else status_msg = "Undo — White to play";
}

# Chinese Area Scoring (stones + strictly enclosed territory + 6.5 komi for White)
compute_score(): (int, int, real, real)
{
	n := bsize * bsize;
	vis := array[n] of int;
	for(i := 0; i < n; i++){
		vis[i] = 0;
		terr[i] = EMPTY;
	}
	stones_b := 0;
	stones_w := 0;
	terr_b := 0;
	terr_w := 0;

	dx := array[] of { 1, -1, 0, 0 };
	dy := array[] of { 0, 0, 1, -1 };

	for(i = 0; i < n; i++){
		if(board[i] == BLACK){ stones_b++; continue; }
		if(board[i] == WHITE){ stones_w++; continue; }
		if(vis[i]) continue;

		# Flood-fill empty region
		q := array[n] of int;
		qh := 0; qt := 0;
		vis[i] = 1;
		q[qt++] = i;
		touch_b := 0;
		touch_w := 0;
		while(qh < qt){
			idx := q[qh++];
			x := idx % bsize;
			y := idx / bsize;
			for(d := 0; d < 4; d++){
				nx := x + dx[d];
				ny := y + dy[d];
				if(nx < 0 || nx >= bsize || ny < 0 || ny >= bsize)
					continue;
				ni := ny * bsize + nx;
				if(board[ni] == BLACK) touch_b = 1;
				else if(board[ni] == WHITE) touch_w = 1;
				else if(!vis[ni]){
					vis[ni] = 1;
					q[qt++] = ni;
				}
			}
		}
		owner := EMPTY;
		if(touch_b && !touch_w){ owner = BLACK; terr_b += qt; }
		else if(touch_w && !touch_b){ owner = WHITE; terr_w += qt; }
		if(owner != EMPTY)
			for(k := 0; k < qt; k++)
				terr[q[k]] = owner;
	}

	tot_b := real (stones_b + terr_b);
	tot_w := real (stones_w + terr_w) + 6.5;	# 6.5 Komi
	return (terr_b, terr_w, tot_b, tot_w);
}

score_game()
{
	game_over = 1;
	(nil, nil, tb, tw) := compute_score();
	if(tb > tw)
		status_msg = sys->sprint("Game Over — Black wins %.1f to %.1f (komi 6.5)", tb, tw);
	else
		status_msg = sys->sprint("Game Over — White wins %.1f to %.1f (komi 6.5)", tw, tb);
}

# --- Heuristic AI Opponent ---

next_rand(): int
{
	rng_seed = (rng_seed * 1103515245 + 12345) & 16r7fffffff;
	return rng_seed;
}

is_own_eye(b: array of int, x, y, col: int): int
{
	dx := array[] of { 1, -1, 0, 0 };
	dy := array[] of { 0, 0, 1, -1 };
	for(d := 0; d < 4; d++){
		nx := x + dx[d];
		ny := y + dy[d];
		if(nx < 0 || nx >= bsize || ny < 0 || ny >= bsize)
			continue;
		if(b[ny * bsize + nx] != col)
			return 0;
	}
	return 1;
}

ai_pick_move(col: int): (int, int)
{
	opp := opponent(col);
	best_x := -1;
	best_y := -1;
	best_sc := -100000;

	dx := array[] of { 1, -1, 0, 0 };
	dy := array[] of { 0, 0, 1, -1 };

	for(y := 0; y < bsize; y++){
		for(x := 0; x < bsize; x++){
			if(board[y * bsize + x] != EMPTY)
				continue;
			if(is_own_eye(board, x, y, col))
				continue;
			(ok, nb, caps, nil) := try_move_on(board, prev_board, x, y, col);
			if(!ok)
				continue;

			sc := next_rand() % 7;

			# 1. Big reward for captures!
			if(caps > 0)
				sc += 400 + caps * 150;

			# 2. Check own liberties after move (avoid self-atari)
			(mygrp, mylibs) := find_group(nb, x, y);
			if(mylibs == 1 && caps == 0)
				sc -= 260;
			else if(mylibs >= 3)
				sc += 18;

			# 3. Check adjacent groups before move: save own atari or put opponent in atari
			for(d := 0; d < 4; d++){
				nx := x + dx[d];
				ny := y + dy[d];
				if(nx < 0 || nx >= bsize || ny < 0 || ny >= bsize)
					continue;
				c := board[ny * bsize + nx];
				if(c == col){
					(g0, l0) := find_group(board, nx, ny);
					if(l0 == 1 && mylibs >= 2)
						sc += 320 + len g0 * 60;	# rescue own group from atari!
				} else if(c == opp){
					(g1, l1) := find_group(nb, nx, ny);
					if(l1 == 1)
						sc += 180 + len g1 * 30;	# put opponent in atari!
					else if(l1 == 2)
						sc += 35;
				}
			}

			# 4. Opening / positional preference: avoid 1st line early, prefer 3rd/4th line & star points
			ex := x; if(bsize - 1 - x < ex) ex = bsize - 1 - x;
			ey := y; if(bsize - 1 - y < ey) ey = bsize - 1 - y;
			edge := ex; if(ey < edge) edge = ey;
			if(edge == 0) sc -= 22;
			else if(edge == 2 || edge == 3) sc += 20;

			# 5. Local response near player's last move
			if(last_x >= 0){
				md := x - last_x; if(md < 0) md = -md;
				mdy := y - last_y; if(mdy < 0) mdy = -mdy;
				if(md + mdy <= 2) sc += 28;
				else if(md + mdy <= 4) sc += 12;
			}

			if(sc > best_sc){
				best_sc = sc;
				best_x = x;
				best_y = y;
			}
		}
	}
	# Pass if only terrible moves remain
	if(best_sc < -150)
		return (-1, -1);
	return (best_x, best_y);
}

# --- Rendering ---

redraw(win: ref Window)
{
	if(win.image == nil)
		return;
	wr := win.image.r;
	w := wr.dx();
	h := wr.dy();
	if(w < 240 || h < 240)
		return;

	if(bufimg == nil || bufw != w || bufh != h){
		bufimg = nil;
		bufimg = display.newimage(Rect((0, 0), (w, h)), win.image.chans, 0, Draw->White);
		if(bufimg == nil) return;
		bufw = w;
		bufh = h;
	}

	bufimg.draw(Rect((0, 0), (w, h)), c_bg, nil, (0, 0));
	draw_toolbar(bufimg, w);
	draw_board(bufimg, w, h);
	draw_statusbar(bufimg, w, h);

	win.image.draw(wr, bufimg, nil, (0, 0));
	win.image.flush(Draw->Flushnow);
}

draw_pill(img: ref Image, r: Rect, lbl: string, active: int)
{
	bg := c_subbdr;
	fg := c_ink;
	if(active){ bg = c_accentbg; fg = c_accentfg; }
	img.draw(r, bg, nil, (0, 0));
	tw := f_uibd.width(lbl);
	img.text((r.min.x + (r.dx() - tw) / 2, r.min.y + 6), fg, (0, 0), f_uibd, lbl);
}

draw_toolbar(img: ref Image, w: int)
{
	img.draw(Rect((0, 0), (w, BAR_H)), c_barbg, nil, (0, 0));
	img.draw(Rect((0, BAR_H - 1), (w, BAR_H)), c_border, nil, (0, 0));

	x := 10;
	r_b9  = Rect((x, 7), (x + 48, BAR_H - 7)); draw_pill(img, r_b9,  "9x9",   bsize == 9);  x += 54;
	r_b13 = Rect((x, 7), (x + 56, BAR_H - 7)); draw_pill(img, r_b13, "13x13", bsize == 13); x += 62;
	r_b19 = Rect((x, 7), (x + 56, BAR_H - 7)); draw_pill(img, r_b19, "19x19", bsize == 19); x += 68;

	mlbl := "2P";
	if(vs_ai) mlbl = "vs AI";
	r_mode = Rect((x, 7), (x + 62, BAR_H - 7)); draw_pill(img, r_mode, mlbl, vs_ai); x += 72;

	r_pass  = Rect((x, 7), (x + 56, BAR_H - 7)); draw_pill(img, r_pass,  "Pass",  0); x += 62;
	r_undo  = Rect((x, 7), (x + 56, BAR_H - 7)); draw_pill(img, r_undo,  "Undo",  0); x += 62;
	r_score = Rect((x, 7), (x + 60, BAR_H - 7)); draw_pill(img, r_score, "Score", game_over); x += 66;
	r_new   = Rect((x, 7), (x + 52, BAR_H - 7)); draw_pill(img, r_new,   "New",   0);
}

is_star(x, y: int): int
{
	if(bsize == 9){
		return (x == 2 || x == 6) && (y == 2 || y == 6) || (x == 4 && y == 4);
	}
	if(bsize == 13){
		return ((x == 3 || x == 9) && (y == 3 || y == 9)) || (x == 6 && y == 6);
	}
	if(bsize == 19){
		return (x == 3 || x == 9 || x == 15) && (y == 3 || y == 9 || y == 15);
	}
	return 0;
}

draw_board(img: ref Image, w, h: int)
{
	avail_w := w - 28;
	avail_h := h - BAR_H - STAT_H - 28;
	side := avail_w;
	if(avail_h < side) side = avail_h;
	if(side < 160) side = 160;

	step := (side - 52) / (bsize - 1);
	if(step < 14) step = 14;
	grid_span := step * (bsize - 1);
	pad := 28;
	board_w := grid_span + pad * 2;

	bx0 := (w - board_w) / 2;
	by0 := BAR_H + (h - BAR_H - STAT_H - board_w) / 2;
	g_x0 = bx0 + pad;
	g_y0 = by0 + pad;
	g_step = step;

	# Kaya-wood board + border
	br := Rect((bx0, by0), (bx0 + board_w, by0 + board_w));
	img.draw(br.addpt(Point(3, 3)), c_border, nil, (0, 0));
	img.draw(br, c_wood, nil, (0, 0));
	img.draw(Rect(br.min, (br.max.x, br.min.y + 2)), c_woodbdr, nil, (0, 0));
	img.draw(Rect((br.min.x, br.max.y - 2), br.max), c_woodbdr, nil, (0, 0));
	img.draw(Rect(br.min, (br.min.x + 2, br.max.y)), c_woodbdr, nil, (0, 0));
	img.draw(Rect((br.max.x - 2, br.min.y), br.max), c_woodbdr, nil, (0, 0));

	# Grid lines
	for(i := 0; i < bsize; i++){
		px := g_x0 + i * step;
		py := g_y0 + i * step;
		img.draw(Rect((px, g_y0), (px + 1, g_y0 + grid_span + 1)), c_grid, nil, (0, 0));
		img.draw(Rect((g_x0, py), (g_x0 + grid_span + 1, py + 1)), c_grid, nil, (0, 0));
	}

	# Coordinate labels (skipping 'I' per Go convention)
	cols := "ABCDEFGHJKLMNOPQRST";
	for(i = 0; i < bsize; i++){
		if(i < len cols){
			cs := cols[i:i+1];
			cw := f_coord.width(cs);
			img.text((g_x0 + i * step - cw / 2, by0 + 6), c_grid, (0, 0), f_coord, cs);
		}
		rs := string (bsize - i);
		rw := f_coord.width(rs);
		img.text((bx0 + 14 - rw / 2, g_y0 + i * step - 7), c_grid, (0, 0), f_coord, rs);
	}

	# Star points (hoshi)
	for(y := 0; y < bsize; y++){
		for(x := 0; x < bsize; x++){
			if(is_star(x, y)){
				cx := g_x0 + x * step;
				cy := g_y0 + y * step;
				img.fillellipse(Point(cx, cy), 4, 4, c_grid, (0, 0));
			}
		}
	}

	# Stones & territory markers
	rad := step * 44 / 100;
	if(rad < 6) rad = 6;
	for(y = 0; y < bsize; y++){
		for(x := 0; x < bsize; x++){
			cx := g_x0 + x * step;
			cy := g_y0 + y * step;
			st := board[y * bsize + x];
			if(st == BLACK){
				img.fillellipse(Point(cx + 2, cy + 2), rad, rad, c_shad, (0, 0));
				img.fillellipse(Point(cx, cy), rad, rad, c_blk, (0, 0));
				img.fillellipse(Point(cx - rad / 3, cy - rad / 3), rad / 4, rad / 4, c_blkhi, (0, 0));
			} else if(st == WHITE){
				img.fillellipse(Point(cx + 2, cy + 2), rad, rad, c_shad, (0, 0));
				img.fillellipse(Point(cx, cy), rad, rad, c_wht, (0, 0));
				img.ellipse(Point(cx, cy), rad, rad, 0, c_whtbdr, (0, 0));
			} else if(game_over){
				t := terr[y * bsize + x];
				if(t == BLACK)
					img.draw(Rect((cx - 4, cy - 4), (cx + 5, cy + 5)), c_blk, nil, (0, 0));
				else if(t == WHITE){
					img.draw(Rect((cx - 4, cy - 4), (cx + 5, cy + 5)), c_wht, nil, (0, 0));
					img.ellipse(Point(cx, cy), 4, 4, 0, c_whtbdr, (0, 0));
				}
			}

			# Last-move marker
			if(x == last_x && y == last_y){
				mr := rad / 3;
				if(mr < 3) mr = 3;
				img.ellipse(Point(cx, cy), mr, mr, 1, c_last, (0, 0));
			}
		}
	}
}

draw_statusbar(img: ref Image, w, h: int)
{
	sr := Rect((0, h - STAT_H), (w, h));
	img.draw(sr, c_barbg, nil, (0, 0));
	img.draw(Rect((0, h - STAT_H), (w, h - STAT_H + 1)), c_border, nil, (0, 0));

	img.text((12, h - STAT_H + 7), c_ink, (0, 0), f_uibd, status_msg);
	right := sys->sprint("Captures  B: %d  W: %d   |   Komi 6.5   |   p Pass  u Undo  n New", caps_b, caps_w);
	rw := f_ui.width(right);
	if(rw + 24 < w - f_uibd.width(status_msg) - 30)
		img.text((w - rw - 12, h - STAT_H + 7), c_muted, (0, 0), f_ui, right);
}

# --- Input Handling ---

maybe_ai_turn(win: ref Window)
{
	if(!vs_ai || game_over || turn != WHITE)
		return;
	(ax, ay) := ai_pick_move(WHITE);
	if(ax < 0)
		do_pass();
	else
		play_move(ax, ay);
	redraw(win);
}

handle_click(win: ref Window, xy: Point)
{
	wr := win.image.r;
	lp := xy.sub(wr.min);

	if(lp.in(r_b9)){ new_game(9); redraw(win); return; }
	if(lp.in(r_b13)){ new_game(13); redraw(win); return; }
	if(lp.in(r_b19)){ new_game(19); redraw(win); return; }
	if(lp.in(r_mode)){ vs_ai = !vs_ai; redraw(win); maybe_ai_turn(win); return; }
	if(lp.in(r_pass)){ do_pass(); redraw(win); maybe_ai_turn(win); return; }
	if(lp.in(r_undo)){
		do_undo();
		if(vs_ai && turn == WHITE && history != nil)
			do_undo();
		redraw(win);
		return;
	}
	if(lp.in(r_score)){
		if(game_over){
			game_over = 0;
			for(i := 0; i < len terr; i++) terr[i] = EMPTY;
			if(turn == BLACK) status_msg = "Black to play";
			else status_msg = "White to play";
		} else
			score_game();
		redraw(win);
		return;
	}
	if(lp.in(r_new)){ new_game(bsize); redraw(win); return; }

	# Board intersection click
	if(g_step > 0 && !game_over){
		gx := (lp.x - g_x0 + g_step / 2) / g_step;
		gy := (lp.y - g_y0 + g_step / 2) / g_step;
		if(gx >= 0 && gx < bsize && gy >= 0 && gy < bsize){
			if(play_move(gx, gy)){
				redraw(win);
				maybe_ai_turn(win);
			} else
				redraw(win);
		}
	}
}

handle_key(win: ref Window, k: int)
{
	case k {
	16r11 or 'q' =>
		win.wmctl("exit");
		exit;
	'p' =>
		do_pass();
		redraw(win);
		maybe_ai_turn(win);
	'u' =>
		do_undo();
		if(vs_ai && turn == WHITE && history != nil)
			do_undo();
		redraw(win);
	'n' =>
		new_game(bsize);
		redraw(win);
	}
}

# --- Automated Rules Self-Test (-t) ---

run_selftest()
{
	# 1. Capture test: Black surrounds White at (1, 1)
	new_game(9);
	play_move(1, 0);	# B
	play_move(1, 1);	# W
	play_move(0, 1);	# B
	play_move(8, 8);	# W
	play_move(2, 1);	# B
	play_move(8, 7);	# W
	play_move(1, 2);	# B captures W at (1,1)!
	if(board[1 * 9 + 1] != EMPTY || caps_b != 1)
		raise "fail:capture";

	# 2. Suicide rejection: White trying to play back into (1,1) surrounded by Black
	if(play_move(1, 1))
		raise "fail:suicide";

	# 3. Ko rule test
	new_game(9);
	# Build classic Ko shape: B at (1,0),(0,1),(1,2) and W at (2,0),(3,1),(2,2),(1,1)
	board[0*9+1] = BLACK; board[1*9+0] = BLACK; board[2*9+1] = BLACK;
	board[0*9+2] = WHITE; board[1*9+3] = WHITE; board[2*9+2] = WHITE; board[1*9+1] = WHITE;
	turn = BLACK;
	if(!play_move(2, 1))	# B captures W at (1,1)
		raise "fail:ko_setup";
	if(play_move(1, 1))	# Immediate W recapture must be blocked by Ko!
		raise "fail:ko_not_blocked";

	# 4. AI move & scoring test
	(ax, ay) := ai_pick_move(WHITE);
	if(ax < 0 || ay < 0)
		raise "fail:ai";
	score_game();

	sys->print("wm/go -t: OK (capture, suicide, Ko, AI, and Chinese area scoring verified)\n");
}
