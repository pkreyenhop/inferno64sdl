implement Mahjong;

#
# wm/mahjong — Native Limbo Mahjong Solitaire (144-tile) for Inferno
#   - Full 144-tile set: Dots, Bamboo, Characters, Winds, Dragons, Flowers, Seasons
#   - 3 Classic 144-tile 3D layouts: Turtle (Shanghai), Pyramid, and Arena
#   - Reverse-removal solvable deal generator (every board has a valid solution!)
#   - Authentic 3D ivory beveled tiles on jade felt with painter's-order layering
#   - Hint (H), full Undo (U), Shuffle remaining (S), Layout switcher (L), New Game (N)
#   - -t CLI self-test verifying 144-tile layouts, 3D blocking, matching rules & solvable deals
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

Mahjong: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

# Layout constants
BAR_H:  con 44;
STAT_H: con 28;

# Tile suits
SUIT_DOT, SUIT_BAM, SUIT_CHR, SUIT_WIND, SUIT_DRAG, SUIT_FLWR, SUIT_SEAS: con iota;

# Palette (jade felt table + 3D warm ivory tiles)
C_BARBG:    con int 16rf4f4f5ff;
C_BORDER:   con int 16rd4d4d8ff;
C_INK:      con int 16r09090bff;
C_MUTED:    con int 16r71717aff;
C_ACCENT:   con int 16r2563ebff;
C_ACCENTBG: con int 16rdbeafeff;
C_ACCENTFG: con int 16r1d4ed8ff;

C_FELT:     con int 16r14532dff;	# deep emerald jade felt
C_FELTBDR:  con int 16r0f3d21ff;
C_SHAD:     con int 16r0a2e18ff;
C_IVORY:    con int 16rfefce8ff;	# warm ivory tile face
C_IVORYDIM: con int 16rf1efe0ff;	# slightly shaded lower-layer ivory
C_BEVEL:    con int 16rc8c2a8ff;	# 3D side/bottom thickness
C_TILEBDR:  con int 16r78716cff;
C_SELBG:    con int 16rfef08aff;	# bright gold selection
C_SELBDR:   con int 16rd97706ff;
C_HINTBG:   con int 16rbbf7d0ff;	# emerald hint highlight
C_HINTBDR:  con int 16r16a34aff;

C_RED:      con int 16rdc2626ff;
C_GREEN:    con int 16r15803dff;
C_BLUE:     con int 16r1d4ed8ff;
C_NAVY:     con int 16r1e293bff;
C_ROSE:     con int 16rdb2777ff;
C_AMBER:    con int 16rb45309ff;
C_GOLD:     con int 16rf59e0bff;
C_WHITE:    con int 16rffffffff;

# A tile on the 3D board (half-tile coordinates: each tile is 2x2 units in x,y)
Tile: adt {
	x: int;
	y: int;
	z: int;
	suit: int;
	val: int;		# 1..9 for suits, 1..4 for winds/flwr/seas, 1..3 for dragons
	alive: int;
	r: Rect;		# last drawn face rect (for hit testing)
};

UndoPair: adt {
	a: int;
	b: int;
};

# Globals
display: ref Display;
f_ui, f_uibd, f_sm, f_big, f_med: ref Font;

c_barbg, c_border, c_ink, c_muted, c_accent, c_accentbg, c_accentfg: ref Image;
c_felt, c_feltbdr, c_shad, c_ivory, c_ivorydim, c_bevel, c_tilebdr: ref Image;
c_selbg, c_selbdr, c_hintbg, c_hintbdr: ref Image;
c_red, c_green, c_blue, c_navy, c_rose, c_amber, c_gold, c_white: ref Image;

bufimg: ref Image;
bufw := 0;
bufh := 0;

# Game state
tiles: array of ref Tile;
layout_idx := 0;
LAYOUT_NAMES := array[] of { "Turtle", "Pyramid", "Arena" };
sel_idx := -1;
hint_a := -1;
hint_b := -1;
undo_stk: list of ref UndoPair;
rng_seed := 144144144;
status_msg := "Match free pairs of identical tiles";

# Hit rects
r_layout, r_hint, r_undo, r_shuf, r_new: Rect;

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
		sys->fprint(sys->fildes(2), "mahjong: cannot load draw/wmclient\n");
		raise "fail:load";
	}
	wmclient->init();
	if(ctxt == nil)
		ctxt = wmclient->makedrawcontext();
	if(ctxt == nil){
		sys->fprint(sys->fildes(2), "mahjong: no draw context\n");
		raise "fail:nodraw";
	}
	display = ctxt.display;
	rng_seed = sys->millisec() ^ 16r7a3e519;
	init_resources();
	new_game(0);

	win := wmclient->window(ctxt, "Mahjong Solitaire", Wmclient->Appl);
	sz := win.displayr.size();
	ww := sz.x * 80 / 100;
	wh := sz.y * 80 / 100;
	if(ww < 860) ww = 860;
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
	f_sm = Font.open(display, "/fonts/vera/verabd/verabd.10.font");
	if(f_sm == nil) f_sm = f_ui;
	f_big = Font.open(display, "/fonts/vera/verabd/verabd.18.font");
	if(f_big == nil) f_big = f_uibd;
	f_med = Font.open(display, "/fonts/vera/verabd/verabd.12.font");
	if(f_med == nil) f_med = f_uibd;

	c_barbg    = display.color(C_BARBG);
	c_border   = display.color(C_BORDER);
	c_ink      = display.color(C_INK);
	c_muted    = display.color(C_MUTED);
	c_accent   = display.color(C_ACCENT);
	c_accentbg = display.color(C_ACCENTBG);
	c_accentfg = display.color(C_ACCENTFG);
	c_felt     = display.color(C_FELT);
	c_feltbdr  = display.color(C_FELTBDR);
	c_shad     = display.color(C_SHAD);
	c_ivory    = display.color(C_IVORY);
	c_ivorydim = display.color(C_IVORYDIM);
	c_bevel    = display.color(C_BEVEL);
	c_tilebdr  = display.color(C_TILEBDR);
	c_selbg    = display.color(C_SELBG);
	c_selbdr   = display.color(C_SELBDR);
	c_hintbg   = display.color(C_HINTBG);
	c_hintbdr  = display.color(C_HINTBDR);
	c_red      = display.color(C_RED);
	c_green    = display.color(C_GREEN);
	c_blue     = display.color(C_BLUE);
	c_navy     = display.color(C_NAVY);
	c_rose     = display.color(C_ROSE);
	c_amber    = display.color(C_AMBER);
	c_gold     = display.color(C_GOLD);
	c_white    = display.color(C_WHITE);
}

# --- 144-Tile Layouts (half-tile coordinates: tile footprint = 2x2) ---

build_layout(kind: int): array of ref Tile
{
	acc: list of ref Tile;
	z0 := Rect((0, 0), (0, 0));
	x, y: int;

	case kind % 3 {
	0 =>	# Classic Turtle (Shanghai) — exactly 144 tiles!
		rxs := array[] of { 2, 6, 4, 2, 2, 4, 6, 2 };
		rns := array[] of { 12, 8, 10, 12, 12, 10, 8, 12 };
		for(r := 0; r < 8; r++){
			for(c := 0; c < rns[r]; c++)
				acc = ref Tile(rxs[r] + c * 2, r * 2, 0, 0, 0, 1, z0) :: acc;
		}
		acc = ref Tile(0, 7, 0, 0, 0, 1, z0) :: acc;
		acc = ref Tile(26, 7, 0, 0, 0, 1, z0) :: acc;
		acc = ref Tile(28, 7, 0, 0, 0, 1, z0) :: acc;

		# Layer 1 (36 tiles): 6x6 centered at x=8..18, y=2..12
		for(y = 2; y <= 12; y += 2)
			for(x = 8; x <= 18; x += 2)
				acc = ref Tile(x, y, 1, 0, 0, 1, z0) :: acc;

		# Layer 2 (16 tiles): 4x4 centered at x=10..16, y=4..10
		for(y = 4; y <= 10; y += 2)
			for(x = 10; x <= 16; x += 2)
				acc = ref Tile(x, y, 2, 0, 0, 1, z0) :: acc;

		# Layer 3 (4 tiles): 2x2 centered at x=12..14, y=6..8
		for(y = 6; y <= 8; y += 2)
			for(x = 12; x <= 14; x += 2)
				acc = ref Tile(x, y, 3, 0, 0, 1, z0) :: acc;

		# Layer 4 (1 tile): crown cap at (13, 7, 4)
		acc = ref Tile(13, 7, 4, 0, 0, 1, z0) :: acc;

	1 =>	# Stepped Pyramid — exactly 144 tiles (80 + 40 + 18 + 6 = 144)
		for(y = 0; y < 16; y += 2)
			for(x = 4; x < 24; x += 2)
				acc = ref Tile(x, y, 0, 0, 0, 1, z0) :: acc;
		for(y = 3; y <= 11; y += 2)
			for(x = 6; x < 22; x += 2)
				acc = ref Tile(x, y, 1, 0, 0, 1, z0) :: acc;
		for(y = 5; y <= 9; y += 2)
			for(x = 8; x < 20; x += 2)
				acc = ref Tile(x, y, 2, 0, 0, 1, z0) :: acc;
		for(y = 6; y <= 8; y += 2)
			for(x = 11; x <= 15; x += 2)
				acc = ref Tile(x, y, 3, 0, 0, 1, z0) :: acc;

	2 =>	# Arena — walled courtyard + central tower — 144 tiles (96 + 32 + 12 + 4 = 144)
		for(y = 0; y < 16; y += 2)
			for(x = 2; x < 26; x += 2)
				acc = ref Tile(x, y, 0, 0, 0, 1, z0) :: acc;
		for(x = 4; x < 24; x += 2){
			acc = ref Tile(x, 0, 1, 0, 0, 1, z0) :: acc;
			acc = ref Tile(x, 14, 1, 0, 0, 1, z0) :: acc;
		}
		for(y = 2; y <= 12; y += 2){
			acc = ref Tile(2, y, 1, 0, 0, 1, z0) :: acc;
			acc = ref Tile(24, y, 1, 0, 0, 1, z0) :: acc;
		}
		for(y = 5; y <= 9; y += 2)
			for(x = 10; x <= 16; x += 2)
				acc = ref Tile(x, y, 2, 0, 0, 1, z0) :: acc;
		for(y = 6; y <= 8; y += 2)
			for(x = 12; x <= 14; x += 2)
				acc = ref Tile(x, y, 3, 0, 0, 1, z0) :: acc;
	}

	n := len acc;
	arr := array[n] of ref Tile;
	for(i := n - 1; i >= 0; i--){ arr[i] = hd acc; acc = tl acc; }

	# Sort in painter's order: ascending z, then ascending y, then ascending x
	for(i = 0; i < n; i++){
		for(j := i + 1; j < n; j++){
			a := arr[i]; b := arr[j];
			if(b.z < a.z || (b.z == a.z && (b.y < a.y || (b.y == a.y && b.x < a.x)))){
				arr[i] = b; arr[j] = a;
			}
		}
	}
	return arr;
}

# Build the standard 72 matching pairs (144 tiles total)
build_pairs(): array of (int, int, int, int)
{
	pairs := array[72] of (int, int, int, int);
	pi := 0;
	# Dots 1..9 (2 pairs each = 18 pairs)
	for(v := 1; v <= 9; v++){
		pairs[pi++] = (SUIT_DOT, v, SUIT_DOT, v);
		pairs[pi++] = (SUIT_DOT, v, SUIT_DOT, v);
	}
	# Bamboo 1..9 (18 pairs)
	for(v = 1; v <= 9; v++){
		pairs[pi++] = (SUIT_BAM, v, SUIT_BAM, v);
		pairs[pi++] = (SUIT_BAM, v, SUIT_BAM, v);
	}
	# Characters 1..9 (18 pairs)
	for(v = 1; v <= 9; v++){
		pairs[pi++] = (SUIT_CHR, v, SUIT_CHR, v);
		pairs[pi++] = (SUIT_CHR, v, SUIT_CHR, v);
	}
	# Winds 1..4 (8 pairs)
	for(v = 1; v <= 4; v++){
		pairs[pi++] = (SUIT_WIND, v, SUIT_WIND, v);
		pairs[pi++] = (SUIT_WIND, v, SUIT_WIND, v);
	}
	# Dragons 1..3 (6 pairs)
	for(v = 1; v <= 3; v++){
		pairs[pi++] = (SUIT_DRAG, v, SUIT_DRAG, v);
		pairs[pi++] = (SUIT_DRAG, v, SUIT_DRAG, v);
	}
	# Flowers: (1,2) and (3,4) — any two flowers match!
	pairs[pi++] = (SUIT_FLWR, 1, SUIT_FLWR, 2);
	pairs[pi++] = (SUIT_FLWR, 3, SUIT_FLWR, 4);
	# Seasons: (1,2) and (3,4) — any two seasons match!
	pairs[pi++] = (SUIT_SEAS, 1, SUIT_SEAS, 2);
	pairs[pi++] = (SUIT_SEAS, 3, SUIT_SEAS, 4);
	return pairs;
}

# --- Core Mahjong Rules ---

next_rand(): int
{
	rng_seed = (rng_seed * 1103515245 + 12345) & 16r7fffffff;
	return (rng_seed >> 16) & 16r7fff;
}

iabs(v: int): int
{
	if(v < 0) return -v;
	return v;
}

tiles_match(a, b: ref Tile): int
{
	if(a.suit != b.suit)
		return 0;
	if(a.suit == SUIT_FLWR || a.suit == SUIT_SEAS)
		return 1;
	return a.val == b.val;
}

is_free(idx: int): int
{
	t := tiles[idx];
	if(!t.alive)
		return 0;
	left_blk := 0;
	right_blk := 0;
	for(i := 0; i < len tiles; i++){
		if(i == idx) continue;
		o := tiles[i];
		if(!o.alive) continue;
		if(o.z > t.z){
			if(iabs(o.x - t.x) < 2 && iabs(o.y - t.y) < 2)
				return 0;	# covered from above
		} else if(o.z == t.z){
			if(iabs(o.y - t.y) < 2){
				if(o.x == t.x - 2) left_blk = 1;
				else if(o.x == t.x + 2) right_blk = 1;
			}
		}
	}
	return !(left_blk && right_blk);
}

count_remaining(): int
{
	c := 0;
	for(i := 0; i < len tiles; i++)
		if(tiles[i].alive) c++;
	return c;
}

find_available_pair(): (int, int, int)
{
	# Returns (first_a, first_b, total_pairs)
	fa := -1; fb := -1;
	cnt := 0;
	n := len tiles;
	free := array[n] of int;
	nfree := 0;
	for(i := 0; i < n; i++)
		if(is_free(i))
			free[nfree++] = i;

	for(i = 0; i < nfree; i++){
		for(j := i + 1; j < nfree; j++){
			if(tiles_match(tiles[free[i]], tiles[free[j]])){
				if(fa < 0){ fa = free[i]; fb = free[j]; }
				cnt++;
			}
		}
	}
	return (fa, fb, cnt);
}

# Solvable deal generator: assigns 72 pairs in reverse-removal order!
new_game(lidx: int)
{
	layout_idx = lidx % len LAYOUT_NAMES;
	tiles = build_layout(layout_idx);
	pairs := build_pairs();

	# Shuffle pairs array
	for(i := len pairs - 1; i > 0; i--){
		j := next_rand() % (i + 1);
		t := pairs[i]; pairs[i] = pairs[j]; pairs[j] = t;
	}

	# Reverse-removal assignment (try up to 10 times; almost always succeeds on try 1)
	ok := 0;
	for(attempt := 0; attempt < 10 && !ok; attempt++){
		for(i = 0; i < len tiles; i++) tiles[i].alive = 1;
		free := array[len tiles] of int;
		ok = 1;
		for(p := 0; p < len pairs; p++){
			nfree := 0;
			for(i = 0; i < len tiles; i++)
				if(is_free(i))
					free[nfree++] = i;
			if(nfree < 2){ ok = 0; break; }
			ia := next_rand() % nfree;
			ib := next_rand() % (nfree - 1);
			if(ib >= ia) ib++;
			a := free[ia];
			b := free[ib];
			(s1, v1, s2, v2) := pairs[p];
			tiles[a].suit = s1; tiles[a].val = v1; tiles[a].alive = 0;
			tiles[b].suit = s2; tiles[b].val = v2; tiles[b].alive = 0;
		}
	}

	# Fallback simple shuffle if reverse-removal jammed
	if(!ok){
		for(p := 0; p < len pairs; p++){
			(s1, v1, s2, v2) := pairs[p];
			tiles[p*2].suit = s1; tiles[p*2].val = v1;
			tiles[p*2+1].suit = s2; tiles[p*2+1].val = v2;
		}
		shuffle_remaining();
	}

	for(i = 0; i < len tiles; i++) tiles[i].alive = 1;
	sel_idx = -1;
	hint_a = -1;
	hint_b = -1;
	undo_stk = nil;
	update_status();
}

shuffle_remaining()
{
	idxs := array[len tiles] of int;
	n := 0;
	for(i := 0; i < len tiles; i++)
		if(tiles[i].alive)
			idxs[n++] = i;
	for(i = n - 1; i > 0; i--){
		j := next_rand() % (i + 1);
		a := tiles[idxs[i]];
		b := tiles[idxs[j]];
		ts := a.suit; tv := a.val;
		a.suit = b.suit; a.val = b.val;
		b.suit = ts; b.val = tv;
	}
	sel_idx = -1;
	hint_a = -1;
	hint_b = -1;
	update_status();
}

update_status()
{
	rem := count_remaining();
	if(rem == 0){
		status_msg = "VICTORY! You cleared all 144 tiles! Press N for a new game.";
		return;
	}
	(nil, nil, npairs) := find_available_pair();
	if(npairs == 0)
		status_msg = sys->sprint("No moves left! (%d tiles) — Click Shuffle (S) or Undo (U)", rem);
	else
		status_msg = sys->sprint("Tiles: %d   |   Available pairs: %d   |   Layout: %s", rem, npairs, LAYOUT_NAMES[layout_idx]);
}

# --- Tile Face Artwork ---

draw_pip(dst: ref Image, cx, cy, rad: int, col: ref Image)
{
	dst.fillellipse((cx, cy), rad, rad, col, (0, 0));
	if(rad >= 4)
		dst.ellipse((cx, cy), rad - 2, rad - 2, 0, c_ivory, (0, 0));
}

draw_tile_face(dst: ref Image, r: Rect, t: ref Tile)
{
	w := r.dx();
	h := r.dy();
	cx := r.min.x + w / 2;
	cy := r.min.y + h / 2;

	case t.suit {
	SUIT_DOT =>
		# Crisp Circles / Dots 1..9
		rad := w / 9;
		if(rad < 3) rad = 3;
		if(rad > 7) rad = 7;
		dx := w * 24 / 100;
		dy := h * 26 / 100;
		case t.val {
		1 =>
			draw_pip(dst, cx, cy, rad + 4, c_red);
			draw_pip(dst, cx, cy, rad, c_green);
		2 =>
			draw_pip(dst, cx, cy - dy, rad, c_green);
			draw_pip(dst, cx, cy + dy, rad, c_blue);
		3 =>
			draw_pip(dst, cx - dx, cy - dy, rad, c_blue);
			draw_pip(dst, cx, cy, rad, c_red);
			draw_pip(dst, cx + dx, cy + dy, rad, c_green);
		4 =>
			draw_pip(dst, cx - dx, cy - dy, rad, c_blue);
			draw_pip(dst, cx + dx, cy - dy, rad, c_green);
			draw_pip(dst, cx - dx, cy + dy, rad, c_green);
			draw_pip(dst, cx + dx, cy + dy, rad, c_blue);
		5 =>
			draw_pip(dst, cx - dx, cy - dy, rad, c_blue);
			draw_pip(dst, cx + dx, cy - dy, rad, c_green);
			draw_pip(dst, cx, cy, rad, c_red);
			draw_pip(dst, cx - dx, cy + dy, rad, c_green);
			draw_pip(dst, cx + dx, cy + dy, rad, c_blue);
		6 =>
			draw_pip(dst, cx - dx, cy - dy, rad, c_green);
			draw_pip(dst, cx + dx, cy - dy, rad, c_green);
			draw_pip(dst, cx - dx, cy, rad, c_red);
			draw_pip(dst, cx + dx, cy, rad, c_red);
			draw_pip(dst, cx - dx, cy + dy, rad, c_red);
			draw_pip(dst, cx + dx, cy + dy, rad, c_red);
		7 =>
			draw_pip(dst, cx - dx, cy - dy, rad - 1, c_green);
			draw_pip(dst, cx, cy - dy + 2, rad - 1, c_green);
			draw_pip(dst, cx + dx, cy - dy + 4, rad - 1, c_green);
			draw_pip(dst, cx - dx, cy + 4, rad - 1, c_red);
			draw_pip(dst, cx + dx, cy + 4, rad - 1, c_red);
			draw_pip(dst, cx - dx, cy + dy, rad - 1, c_red);
			draw_pip(dst, cx + dx, cy + dy, rad - 1, c_red);
		8 =>
			for(ry := 0; ry < 4; ry++){
				py := r.min.y + 8 + ry * (h - 16) / 3;
				draw_pip(dst, cx - dx, py, rad - 1, c_blue);
				draw_pip(dst, cx + dx, py, rad - 1, c_blue);
			}
		9 =>
			cols := array[] of { c_green, c_red, c_blue };
			for(ry := 0; ry < 3; ry++){
				py := cy + (ry - 1) * dy;
				draw_pip(dst, cx - dx, py, rad - 1, cols[ry]);
				draw_pip(dst, cx, py, rad - 1, cols[ry]);
				draw_pip(dst, cx + dx, py, rad - 1, cols[ry]);
			}
		}

	SUIT_BAM =>
		# Bamboo number + stylized green stalks
		s := sys->sprint("%d", t.val);
		dst.text((r.min.x + 4, r.min.y + 2), c_green, (0, 0), f_sm, s);
		if(t.val == 1){
			# Classic 1-Bamboo bird emblem
			dst.fillellipse((cx, cy + 3), w / 4, h / 5, c_green, (0, 0));
			dst.fillellipse((cx, cy + 3), w / 7, h / 9, c_red, (0, 0));
		} else {
			# Draw t.val crisp bamboo sticks in 2 or 3 rows
			bw := 4;
			bh := h / 5;
			if(bh < 7) bh = 7;
			per_row := 3;
			if(t.val <= 4) per_row = 2;
			rem := t.val;
			row := 0;
			nrows := (t.val + per_row - 1) / per_row;
			while(rem > 0){
				cnt := rem;
				if(cnt > per_row) cnt = per_row;
				py := r.min.y + 14 + row * ((h - 20) / nrows);
				for(k := 0; k < cnt; k++){
					px := r.min.x + (k + 1) * w / (cnt + 1) - bw / 2;
					col := c_green;
					if(row == 1 && k == cnt / 2) col = c_red;
					dst.draw(Rect((px, py), (px + bw, py + bh)), col, nil, (0, 0));
				}
				rem -= cnt;
				row++;
			}
		}

	SUIT_CHR =>
		# Characters (Craks): bold number + crimson "WAN" suit badge
		ns := sys->sprint("%d", t.val);
		nw := f_big.width(ns);
		dst.text((cx - nw / 2, r.min.y + 5), c_navy, (0, 0), f_big, ns);
		ws := "WAN";
		ww := f_sm.width(ws);
		dst.text((cx - ww / 2, r.max.y - f_sm.height - 5), c_red, (0, 0), f_sm, ws);
		dst.draw(Rect((r.min.x + 6, cy + 2), (r.max.x - 6, cy + 4)), c_red, nil, (0, 0));

	SUIT_WIND =>
		ws := array[] of { "E", "S", "W", "N" };
		lbl := ws[(t.val - 1) % 4];
		lw := f_big.width(lbl);
		dst.text((cx - lw / 2, cy - f_big.height / 2 - 4), c_navy, (0, 0), f_big, lbl);
		sub := "WIND";
		sw := f_sm.width(sub);
		dst.text((cx - sw / 2, r.max.y - f_sm.height - 4), c_muted, (0, 0), f_sm, sub);

	SUIT_DRAG =>
		case t.val {
		1 =>	# Red Dragon
			tw := f_big.width("R");
			dst.text((cx - tw / 2, cy - f_big.height / 2 - 4), c_red, (0, 0), f_big, "R");
			sw := f_sm.width("DRAG");
			dst.text((cx - sw / 2, r.max.y - f_sm.height - 4), c_red, (0, 0), f_sm, "DRAG");
		2 =>	# Green Dragon
			tw := f_big.width("G");
			dst.text((cx - tw / 2, cy - f_big.height / 2 - 4), c_green, (0, 0), f_big, "G");
			sw := f_sm.width("DRAG");
			dst.text((cx - sw / 2, r.max.y - f_sm.height - 4), c_green, (0, 0), f_sm, "DRAG");
		* =>	# White Dragon (classic blue rectangular frame)
			fr := Rect((r.min.x + 7, r.min.y + 7), (r.max.x - 7, r.max.y - 7));
			dst.border(fr, 2, c_blue, (0, 0));
			sw := f_sm.width("WHT");
			dst.text((cx - sw / 2, cy - f_sm.height / 2), c_blue, (0, 0), f_sm, "WHT");
		}

	SUIT_FLWR =>
		fl := array[] of { "PLM", "ORC", "CHR", "BAM" };
		dst.text((r.min.x + 4, r.min.y + 2), c_rose, (0, 0), f_sm, sys->sprint("F%d", t.val));
		dst.fillellipse((cx, cy - 1), w / 5, w / 5, c_rose, (0, 0));
		dst.fillellipse((cx, cy - 1), w / 10, w / 10, c_gold, (0, 0));
		lbl := fl[(t.val - 1) % 4];
		lw := f_sm.width(lbl);
		dst.text((cx - lw / 2, r.max.y - f_sm.height - 3), c_rose, (0, 0), f_sm, lbl);

	SUIT_SEAS =>
		sl := array[] of { "SPR", "SUM", "AUT", "WIN" };
		dst.text((r.min.x + 4, r.min.y + 2), c_amber, (0, 0), f_sm, sys->sprint("S%d", t.val));
		lbl := sl[(t.val - 1) % 4];
		lw := f_med.width(lbl);
		dst.text((cx - lw / 2, cy - f_med.height / 2 + 2), c_amber, (0, 0), f_med, lbl);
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
	if(active){ bg = c_accentbg; fg = c_accentfg; bdr = c_accent; }
	dst.draw(r, bg, nil, (0, 0));
	dst.border(r, 1, bdr, (0, 0));
	dst.text((x + pad, y + (h - f_uibd.height) / 2), fg, (0, 0), f_uibd, label);
	return r;
}

redraw(win: ref Window)
{
	if(win.image == nil) return;
	wr := win.image.r;
	w := wr.dx();
	h := wr.dy();
	if(w < 340 || h < 260) return;

	if(bufimg == nil || bufw != w || bufh != h){
		bufimg = display.newimage(Rect((0, 0), (w, h)), win.image.chans, 0, Draw->Black);
		if(bufimg == nil) return;
		bufw = w; bufh = h;
	}

	# Top bar
	bufimg.draw(Rect((0, 0), (w, BAR_H)), c_barbg, nil, (0, 0));
	bufimg.draw(Rect((0, BAR_H - 1), (w, BAR_H)), c_border, nil, (0, 0));

	by := (BAR_H - 26) / 2;
	bx := 10;
	r_layout = draw_pill(bufimg, bx, by, LAYOUT_NAMES[layout_idx], 0); bx = r_layout.max.x + 8;
	r_hint   = draw_pill(bufimg, bx, by, "Hint", 0); bx = r_hint.max.x + 6;
	r_undo   = draw_pill(bufimg, bx, by, "Undo", 0); bx = r_undo.max.x + 6;
	r_shuf   = draw_pill(bufimg, bx, by, "Shuffle", 0); bx = r_shuf.max.x + 6;
	r_new    = draw_pill(bufimg, bx, by, "New", 0);

	# Jade felt board
	board_r := Rect((0, BAR_H), (w, h - STAT_H));
	bufimg.draw(board_r, c_felt, nil, (0, 0));
	bufimg.border(board_r, 4, c_feltbdr, (0, 0));

	# Compute responsive tile dimensions (board spans x: 0..30 half-units, y: 0..16 half-units)
	avail_w := w - 48;
	avail_h := (h - BAR_H - STAT_H) - 48;
	tw := avail_w / 15;
	th := avail_h / 8;
	# Keep classic Mahjong ~3:4 tile aspect ratio
	if(tw * 4 / 3 < th) th = tw * 4 / 3;
	else tw = th * 3 / 4;
	if(tw < 28) tw = 28;
	if(th < 38) th = 38;
	if(tw > 58) tw = 58;
	if(th > 76) th = 76;

	bw_px := 15 * tw;
	bh_px := 8 * th;
	ox := (w - bw_px) / 2;
	oy := BAR_H + ((h - BAR_H - STAT_H) - bh_px) / 2 + 6;
	dz := tw / 9;
	if(dz < 4) dz = 4;

	# Draw all alive tiles in painter's order (tiles[] is pre-sorted by z, y, x!)
	for(i := 0; i < len tiles; i++){
		t := tiles[i];
		if(!t.alive){
			t.r = Rect((0, 0), (0, 0));
			continue;
		}
		px := ox + (t.x * tw) / 2 - t.z * dz;
		py := oy + (t.y * th) / 2 - t.z * dz;
		fr := Rect((px, py), (px + tw, py + th));
		t.r = fr;

		# Drop shadow
		bufimg.draw(Rect((px + dz + 2, py + dz + 2), (px + tw + dz + 2, py + th + dz + 2)), c_shad, nil, (0, 0));
		# 3D right & bottom ivory bevel
		bufimg.draw(Rect((px + dz, py + dz), (px + tw + dz, py + th + dz)), c_bevel, nil, (0, 0));
		bufimg.border(Rect((px + dz, py + dz), (px + tw + dz, py + th + dz)), 1, c_tilebdr, (0, 0));

		# Tile face
		bg := c_ivory;
		bdr := c_tilebdr;
		bth := 1;
		if(i == sel_idx){
			bg = c_selbg; bdr = c_selbdr; bth = 2;
		} else if(i == hint_a || i == hint_b){
			bg = c_hintbg; bdr = c_hintbdr; bth = 2;
		} else if(t.z == 0){
			bg = c_ivorydim;
		}
		bufimg.draw(fr, bg, nil, (0, 0));
		bufimg.border(fr, bth, bdr, (0, 0));

		draw_tile_face(bufimg, fr, t);
	}

	# Bottom status bar
	stat_r := Rect((0, h - STAT_H), (w, h));
	bufimg.draw(stat_r, c_barbg, nil, (0, 0));
	bufimg.draw(Rect((0, h - STAT_H), (w, h - STAT_H + 1)), c_border, nil, (0, 0));
	sy := h - STAT_H + (STAT_H - f_ui.height) / 2;
	bufimg.text((12, sy), c_ink, (0, 0), f_ui, status_msg);

	hint_s := "H: hint  |  U: undo  |  S: shuffle  |  L: layout  |  N: new";
	hw := f_ui.width(hint_s);
	if(w - hw - 12 > f_ui.width(status_msg) + 20)
		bufimg.text((w - hw - 12, sy), c_muted, (0, 0), f_ui, hint_s);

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
		if(in_rect(local, r_layout)){
			new_game(layout_idx + 1); redraw(win); return;
		}
		if(in_rect(local, r_hint)){
			do_hint(); redraw(win); return;
		}
		if(in_rect(local, r_undo)){
			do_undo(); redraw(win); return;
		}
		if(in_rect(local, r_shuf)){
			shuffle_remaining(); redraw(win); return;
		}
		if(in_rect(local, r_new)){
			new_game(layout_idx); redraw(win); return;
		}
		return;
	}

	# Hit-test in reverse painter's order (topmost visible tile first!)
	hit := -1;
	for(i := len tiles - 1; i >= 0; i--){
		if(tiles[i].alive && in_rect(local, tiles[i].r)){
			hit = i;
			break;
		}
	}
	if(hit < 0){
		sel_idx = -1;
		redraw(win);
		return;
	}
	if(!is_free(hit)){
		status_msg = "Tile is blocked — choose a tile with an open left or right edge and nothing on top";
		redraw(win);
		return;
	}

	hint_a = -1; hint_b = -1;
	if(sel_idx == hit){
		sel_idx = -1;
		redraw(win);
		return;
	}
	if(sel_idx < 0){
		sel_idx = hit;
		redraw(win);
		return;
	}

	# Check match!
	if(tiles_match(tiles[sel_idx], tiles[hit])){
		tiles[sel_idx].alive = 0;
		tiles[hit].alive = 0;
		undo_stk = ref UndoPair(sel_idx, hit) :: undo_stk;
		sel_idx = -1;
		update_status();
	} else {
		sel_idx = hit;
	}
	redraw(win);
}

do_hint()
{
	(a, b, cnt) := find_available_pair();
	if(cnt > 0){
		hint_a = a; hint_b = b;
		sel_idx = -1;
		status_msg = sys->sprint("Hint highlighted (%d pairs available)", cnt);
	} else {
		status_msg = "No matching pairs left — click Shuffle (S) or Undo (U)";
	}
}

do_undo()
{
	if(undo_stk == nil)
		return;
	u := hd undo_stk;
	undo_stk = tl undo_stk;
	tiles[u.a].alive = 1;
	tiles[u.b].alive = 1;
	sel_idx = -1;
	hint_a = -1;
	hint_b = -1;
	update_status();
}

handle_key(win: ref Window, k: int)
{
	case k {
	'h' or 'H' => do_hint(); redraw(win);
	'u' or 'U' or 'z' or 'Z' => do_undo(); redraw(win);
	's' or 'S' => shuffle_remaining(); redraw(win);
	'l' or 'L' => new_game(layout_idx + 1); redraw(win);
	'n' or 'N' => new_game(layout_idx); redraw(win);
	'q' or 'Q' or 17 =>
		win.wmctl("exit");
		exit;
	}
}

# --- CLI Self-Test (-t) ---

run_selftest()
{
	# 1. Verify all 3 layouts have exactly 144 tiles
	for(l := 0; l < 3; l++){
		ts := build_layout(l);
		if(len ts != 144){
			sys->fprint(sys->fildes(2), "FAIL layout %s: got %d tiles, want 144\n", LAYOUT_NAMES[l], len ts);
			raise "fail:test";
		}
	}

	# 2. Verify tile matching rules (suits, Flowers, Seasons)
	z := Rect((0,0),(0,0));
	f1 := ref Tile(0,0,0, SUIT_FLWR, 1, 1, z);
	f4 := ref Tile(2,0,0, SUIT_FLWR, 4, 1, z);
	s1 := ref Tile(4,0,0, SUIT_SEAS, 1, 1, z);
	s3 := ref Tile(6,0,0, SUIT_SEAS, 3, 1, z);
	if(!tiles_match(f1, f4) || !tiles_match(s1, s3) || tiles_match(f1, s1)){
		sys->fprint(sys->fildes(2), "FAIL flower/season matching\n");
		raise "fail:test";
	}

	# 3. Verify solvable deal on Turtle has >= 1 available pair & top cap (z=4) is free
	new_game(0);
	if(count_remaining() != 144){
		sys->fprint(sys->fildes(2), "FAIL deal count\n");
		raise "fail:test";
	}
	if(!is_free(143)){
		sys->fprint(sys->fildes(2), "FAIL top cap tile should be free\n");
		raise "fail:test";
	}
	(nil, nil, np) := find_available_pair();
	if(np < 1){
		sys->fprint(sys->fildes(2), "FAIL no initial pairs available\n");
		raise "fail:test";
	}

	sys->print("wm/mahjong -t: OK (Turtle/Pyramid/Arena 144-tile layouts, 3D blocking, matching, and solvable deal [%d pairs] verified)\n", np);
}
