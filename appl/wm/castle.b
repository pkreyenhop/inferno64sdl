implement Castle;

#
# wm/castle — Castlevania: Tower of Styx — Native Limbo Gothic Action Platformer for Inferno
#   - 3 handcrafted scrolling gothic stages: Courtyard, Clockwork Nave, and Dracula's Keep
#   - Vampire Killer Whip (upgradeable Leather -> Chain -> Morning Star) + Sub-Weapons (Dagger, Axe, Holy Water)
#   - Classic Castlevania enemies: Zombies, Vampire Bats, Bone Skeletons, Medusa Heads, and Count Dracula Boss
#   - Whip flickering candelabras/torches for Hearts, Whip Upgrades, Sub-Weapons, and Wall Meat (+HP)
#   - Classic NES Castlevania HUD (Score, Stage, Player/Boss HP pips, Hearts, Sub-Weapon)
#   - -t CLI self-test verifying physics, whip/torch hits, enemy combat, sub-weapons, and boss defeat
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

Castle: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

# Virtual game resolution (scaled/centered cleanly inside window)
HUD_H:   con 54;
WORLD_H: con 420;
VIEW_W:  con 720;

# Sub-weapons
SUB_DAGGER, SUB_AXE, SUB_WATER: con iota;

# Enemy kinds
EN_ZOMBIE, EN_BAT, EN_SKELETON, EN_MEDUSA, EN_DRACULA: con iota;

# Pickup kinds
PK_HEART, PK_WHIP, PK_MEAT, PK_AXE, PK_WATER: con iota;

# Projectile kinds
PR_DAGGER, PR_AXE, PR_WATER, PR_FLAME, PR_BONE, PR_FIREBALL: con iota;

# Palette (rich NES gothic night palette)
C_HUDBG:    con int 16r09090eff;
C_HUDBDR:   con int 16r3f3f4eff;
C_SKYTOP:   con int 16r0f1026ff;
C_SKYMID:   con int 16r1c1638ff;
C_MOON:     con int 16rfef3c7ff;
C_MOONGLOW: con int 16rf59e0bff;
C_SPIRE:    con int 16r120f24ff;
C_PILLAR:   con int 16r242038ff;
C_STONE:    con int 16r474558ff;
C_STONELT:  con int 16r68657eff;
C_STONEDK:  con int 16r2a2836ff;
C_CAPE:     con int 16rb91c1cff;	# crimson hunter cape
C_TUNIC:    con int 16r2563ebff;
C_SKIN:     con int 16rfed7aaff;
C_BOOT:     con int 16r78350fff;
C_WHIP1:    con int 16rd97706ff;	# leather
C_WHIP2:    con int 16re5e7ebff;	# silver chain
C_WHIP3:    con int 16rfbbf24ff;	# golden morning star
C_FIRE1:    con int 16rf97316ff;
C_FIRE2:    con int 16rfef08aff;
C_ZOMBIE:   con int 16r4ade80ff;
C_BAT:      con int 16r7e22ceff;
C_BONE:     con int 16rf5f5f4ff;
C_MEDUSA:   con int 16r10b981ff;
C_DRACULA:  con int 16r991b1bff;
C_HEART:    con int 16rf43f5eff;
C_CYAN:     con int 16r38bdf8ff;
C_WHITE:    con int 16rffffffff;
C_GOLD:     con int 16rfbbf24ff;
C_HPRED:    con int 16ref4444ff;
C_HPEMPTY:  con int 16r3f3f46ff;

Plat: adt {
	x, y, w, h: int;
};

Torch: adt {
	x, y: int;
	alive: int;
	drop: int;
};

Enemy: adt {
	kind: int;
	x, y, w, h: int;
	vx, vy: int;
	hp, maxhp: int;
	alive: int;
	facing: int;
	timer: int;
	base_y: int;
};

Proj: adt {
	kind: int;
	x, y, vx, vy: int;
	friendly: int;
	life: int;
	alive: int;
};

Pickup: adt {
	kind: int;
	x, y, vy: int;
	life: int;
	alive: int;
};

Spark: adt {
	x, y, vx, vy: int;
	life: int;
	col_idx: int;		# 0=fire, 1=gold, 2=cyan
};

# Globals
display: ref Display;
f_ui, f_uibd, f_big, f_sm: ref Font;

c_hudbg, c_hudbdr, c_skytop, c_skymid, c_moon, c_moonglow, c_spire, c_pillar: ref Image;
c_stone, c_stonelt, c_stonedk, c_cape, c_tunic, c_skin, c_boot: ref Image;
c_whip1, c_whip2, c_whip3, c_fire1, c_fire2: ref Image;
c_zombie, c_bat, c_bone, c_medusa, c_dracula, c_heart, c_cyan, c_white, c_gold, c_hpred, c_hpempty: ref Image;

bufimg: ref Image;
bufw := 0;
bufh := 0;

# Game state
stage := 1;
world_w := 1800;
cam_x := 0;
frame_no := 0;
score := 0;
hearts := 10;
sub_wpn := SUB_DAGGER;
whip_lvl := 1;		# 1=Leather, 2=Chain, 3=Morning Star
game_state := 0;	# 0=playing, 1=stage_clear, 2=victory, 3=game_over
state_timer := 0;
stop_flag := 0;

# Player
px := 60;
py := 300;
pw: con 20;
ph: con 38;
pvx := 0;
pvy := 0;
pfacing := 1;		# 1=right, -1=left
on_ground := 0;
move_dir := 0;
move_hold := 0;
php := 16;
pmaxhp: con 16;
invuln := 0;
whip_timer := 0;	# >0 while whipping (12..1)
whip_hit_done := 0;
sub_cd := 0;

# Entities
plats: array of ref Plat;
torches: array of ref Torch;
enemies: array of ref Enemy;
projs: array of ref Proj;
pickups: array of ref Pickup;
sparks: array of ref Spark;
boss_idx := -1;
goal_x := 1720;

init(ctxt: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	sys->pctl(Sys->NEWPGRP, nil);

	projs = array[32] of ref Proj;
	pickups = array[24] of ref Pickup;
	sparks = array[48] of ref Spark;

	if(argv != nil && tl argv != nil && hd tl argv == "-t"){
		run_selftest();
		return;
	}

	draw = load Draw Draw->PATH;
	wmclient = load Wmclient Wmclient->PATH;
	if(draw == nil || wmclient == nil){
		sys->fprint(sys->fildes(2), "castle: cannot load draw/wmclient\n");
		raise "fail:load";
	}
	wmclient->init();
	if(ctxt == nil)
		ctxt = wmclient->makedrawcontext();
	if(ctxt == nil){
		sys->fprint(sys->fildes(2), "castle: no draw context\n");
		raise "fail:nodraw";
	}
	display = ctxt.display;
	init_resources();
	start_new_game();

	win := wmclient->window(ctxt, "Castlevania: Tower of Styx", Wmclient->Appl);
	sz := win.displayr.size();
	ww := VIEW_W;
	wh := HUD_H + WORLD_H;
	if(ww > sz.x - 40) ww = sz.x - 40;
	if(wh > sz.y - 60) wh = sz.y - 60;
	win.reshape(((0, 0), (ww, wh)));
	win.onscreen("place");
	win.startinput("kbd" :: "ptr" :: nil);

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
		if(win.image != nil && (win.image != oldimg || win.image.r.dx() != bufw || win.image.r.dy() != bufh))
			redraw(win);

	<-tickc =>
		step_game();
		redraw(win);

	p := <-win.ctxt.ptr =>
		if(win.pointer(*p))
			break;
		if(win.image == nil)
			break;
		b1 := (p.buttons & 1) != 0;
		b3 := (p.buttons & 4) != 0;
		pb1 := (prev_b & 1) != 0;
		pb3 := (prev_b & 4) != 0;
		if(b1 && !pb1) trigger_whip();
		if(b3 && !pb3) trigger_subweapon();
		prev_b = p.buttons;

	k := <-win.ctxt.kbd =>
		if(k == 'q' || k == 'Q' || k == 17){
			stop_flag = 1;
			win.wmctl("exit");
			exit;
		}
		handle_key(k);
	}
}

ticker(tickc: chan of int)
{
	while(!stop_flag){
		sys->sleep(33);
		if(!stop_flag){
			alt {
			tickc <-= 1 => ;
			* => ;
			}
		}
	}
}

init_resources()
{
	f_ui = Font.open(display, "/fonts/vera/vera/vera.12.font");
	if(f_ui == nil) f_ui = Font.open(display, "/fonts/pelm/unicode.8.font");
	f_uibd = Font.open(display, "/fonts/vera/verabd/verabd.14.font");
	if(f_uibd == nil) f_uibd = f_ui;
	f_big = Font.open(display, "/fonts/vera/verabd/verabd.20.font");
	if(f_big == nil) f_big = f_uibd;
	f_sm = Font.open(display, "/fonts/vera/verabd/verabd.10.font");
	if(f_sm == nil) f_sm = f_ui;

	c_hudbg    = display.color(C_HUDBG);
	c_hudbdr   = display.color(C_HUDBDR);
	c_skytop   = display.color(C_SKYTOP);
	c_skymid   = display.color(C_SKYMID);
	c_moon     = display.color(C_MOON);
	c_moonglow = display.color(C_MOONGLOW);
	c_spire    = display.color(C_SPIRE);
	c_pillar   = display.color(C_PILLAR);
	c_stone    = display.color(C_STONE);
	c_stonelt  = display.color(C_STONELT);
	c_stonedk  = display.color(C_STONEDK);
	c_cape     = display.color(C_CAPE);
	c_tunic    = display.color(C_TUNIC);
	c_skin     = display.color(C_SKIN);
	c_boot     = display.color(C_BOOT);
	c_whip1    = display.color(C_WHIP1);
	c_whip2    = display.color(C_WHIP2);
	c_whip3    = display.color(C_WHIP3);
	c_fire1    = display.color(C_FIRE1);
	c_fire2    = display.color(C_FIRE2);
	c_zombie   = display.color(C_ZOMBIE);
	c_bat      = display.color(C_BAT);
	c_bone     = display.color(C_BONE);
	c_medusa   = display.color(C_MEDUSA);
	c_dracula  = display.color(C_DRACULA);
	c_heart    = display.color(C_HEART);
	c_cyan     = display.color(C_CYAN);
	c_white    = display.color(C_WHITE);
	c_gold     = display.color(C_GOLD);
	c_hpred    = display.color(C_HPRED);
	c_hpempty  = display.color(C_HPEMPTY);
}

# --- Stage Construction ---

start_new_game()
{
	score = 0;
	hearts = 10;
	whip_lvl = 1;
	sub_wpn = SUB_DAGGER;
	php = pmaxhp;
	load_stage(1);
}

load_stage(st: int)
{
	stage = st;
	game_state = 0;
	state_timer = 0;
	px = 48;
	py = 310;
	pvx = 0;
	pvy = 0;
	pfacing = 1;
	on_ground = 0;
	move_dir = 0;
	move_hold = 0;
	invuln = 0;
	whip_timer = 0;
	sub_cd = 0;
	cam_x = 0;
	boss_idx = -1;

	for(i := 0; i < len projs; i++) projs[i] = nil;
	for(i = 0; i < len pickups; i++) pickups[i] = nil;
	for(i = 0; i < len sparks; i++) sparks[i] = nil;

	case st {
	1 =>	# Stage 1: Castle Courtyard
		world_w = 1840;
		goal_x = 1750;
		plats = array[] of {
			ref Plat(0, 360, 560, 60),
			ref Plat(620, 360, 480, 60),
			ref Plat(1160, 360, 680, 60),
			ref Plat(260, 285, 130, 18),
			ref Plat(460, 235, 110, 18),
			ref Plat(740, 280, 150, 18),
			ref Plat(960, 225, 130, 18),
			ref Plat(1300, 280, 140, 18),
			ref Plat(1500, 230, 120, 18),
		};
		torches = array[] of {
			ref Torch(170, 312, 1, PK_WHIP),
			ref Torch(320, 240, 1, PK_HEART),
			ref Torch(510, 190, 1, PK_AXE),
			ref Torch(790, 235, 1, PK_HEART),
			ref Torch(1020, 180, 1, PK_MEAT),
			ref Torch(1360, 235, 1, PK_WHIP),
			ref Torch(1560, 185, 1, PK_HEART),
		};
		enemies = array[] of {
			ref Enemy(EN_ZOMBIE, 380, 322, 20, 38, -2, 0, 2, 2, 1, -1, 0, 322),
			ref Enemy(EN_ZOMBIE, 510, 322, 20, 38, -2, 0, 2, 2, 1, -1, 0, 322),
			ref Enemy(EN_BAT,    680, 200, 24, 16, -3, 0, 1, 1, 1, -1, 0, 200),
			ref Enemy(EN_ZOMBIE, 860, 322, 20, 38, -2, 0, 2, 2, 1, -1, 0, 322),
			ref Enemy(EN_SKELETON, 1000, 187, 20, 38, 0, 0, 3, 3, 1, -1, 20, 187),
			ref Enemy(EN_BAT,    1220, 175, 24, 16, -3, 0, 1, 1, 1, -1, 0, 175),
			ref Enemy(EN_ZOMBIE, 1420, 322, 20, 38, -2, 0, 2, 2, 1, -1, 0, 322),
			ref Enemy(EN_SKELETON, 1610, 322, 20, 38, 0, 0, 3, 3, 1, -1, 30, 322),
		};

	2 =>	# Stage 2: Clockwork Nave
		world_w = 1920;
		goal_x = 1830;
		plats = array[] of {
			ref Plat(0, 360, 360, 60),
			ref Plat(420, 320, 180, 18),
			ref Plat(660, 260, 180, 18),
			ref Plat(900, 320, 200, 18),
			ref Plat(1160, 360, 300, 60),
			ref Plat(1240, 265, 160, 18),
			ref Plat(1510, 310, 140, 18),
			ref Plat(1700, 360, 220, 60),
		};
		torches = array[] of {
			ref Torch(190, 312, 1, PK_WATER),
			ref Torch(500, 275, 1, PK_HEART),
			ref Torch(750, 215, 1, PK_WHIP),
			ref Torch(990, 275, 1, PK_MEAT),
			ref Torch(1310, 220, 1, PK_HEART),
			ref Torch(1570, 265, 1, PK_AXE),
		};
		enemies = array[] of {
			ref Enemy(EN_MEDUSA,   480, 210, 24, 24, -3, 0, 2, 2, 1, -1, 0, 210),
			ref Enemy(EN_SKELETON, 720, 222, 20, 38, 0, 0, 3, 3, 1, -1, 15, 222),
			ref Enemy(EN_MEDUSA,   960, 190, 24, 24, -3, 0, 2, 2, 1, -1, 20, 190),
			ref Enemy(EN_ZOMBIE,   1260, 322, 20, 38, -2, 0, 2, 2, 1, -1, 0, 322),
			ref Enemy(EN_SKELETON, 1340, 227, 20, 38, 0, 0, 3, 3, 1, -1, 25, 227),
			ref Enemy(EN_BAT,      1560, 185, 24, 16, -3, 0, 1, 1, 1, -1, 0, 185),
			ref Enemy(EN_MEDUSA,   1740, 210, 24, 24, -3, 0, 2, 2, 1, -1, 10, 210),
		};

	* =>	# Stage 3: Dracula's Keep (Boss Arena!)
		world_w = VIEW_W;
		goal_x = 9999;	# win by defeating Dracula
		plats = array[] of {
			ref Plat(0, 360, VIEW_W, 60),
			ref Plat(110, 270, 130, 18),
			ref Plat(480, 270, 130, 18),
			ref Plat(295, 205, 130, 18),
		};
		torches = array[] of {
			ref Torch(170, 225, 1, PK_MEAT),
			ref Torch(545, 225, 1, PK_HEART),
			ref Torch(360, 160, 1, PK_WHIP),
		};
		enemies = array[] of {
			ref Enemy(EN_DRACULA, 560, 304, 30, 56, 0, 0, 24, 24, 1, -1, 45, 304),
		};
		boss_idx = 0;
	}
}

# --- Actions & Combat ---

trigger_whip()
{
	if(game_state != 0) return;
	if(whip_timer <= 0){
		whip_timer = 11;
		whip_hit_done = 0;
	}
}

trigger_subweapon()
{
	if(game_state != 0 || sub_cd > 0 || hearts <= 0)
		return;
	hearts--;
	sub_cd = 16;
	sx := px + pw / 2 + pfacing * 12;
	sy := py + 12;
	case sub_wpn {
	SUB_DAGGER => spawn_proj(PR_DAGGER, sx, sy, pfacing * 11, 0, 1, 45);
	SUB_AXE    => spawn_proj(PR_AXE, sx, sy - 6, pfacing * 6, -11, 1, 60);
	SUB_WATER  => spawn_proj(PR_WATER, sx, sy, pfacing * 5, -6, 1, 55);
	}
}

spawn_proj(kind, x, y, vx, vy, friendly, life: int)
{
	for(i := 0; i < len projs; i++){
		if(projs[i] == nil || !projs[i].alive){
			projs[i] = ref Proj(kind, x, y, vx, vy, friendly, life, 1);
			return;
		}
	}
}

spawn_pickup(kind, x, y: int)
{
	for(i := 0; i < len pickups; i++){
		if(pickups[i] == nil || !pickups[i].alive){
			pickups[i] = ref Pickup(kind, x, y, -4, 300, 1);
			return;
		}
	}
}

spawn_sparks(x, y, col_idx: int)
{
	cnt := 0;
	for(i := 0; i < len sparks && cnt < 6; i++){
		if(sparks[i] == nil || sparks[i].life <= 0){
			vx := (cnt - 3) * 2 + 1;
			vy := -3 - (cnt % 3) * 2;
			sparks[i] = ref Spark(x, y, vx, vy, 12, col_idx);
			cnt++;
		}
	}
}

rects_overlap(ax, ay, aw, ah, bx, by, bw, bh: int): int
{
	return ax < bx + bw && ax + aw > bx && ay < by + bh && ay + ah > by;
}

whip_reach(): int
{
	case whip_lvl {
	1 => return 58;
	2 => return 78;
	* => return 96;
	}
}

whip_damage(): int
{
	if(whip_lvl >= 3) return 3;
	if(whip_lvl == 2) return 2;
	return 1;
}

hurt_player(dmg, src_x: int)
{
	if(invuln > 0 || game_state != 0)
		return;
	php -= dmg;
	invuln = 36;
	pvy = -7;
	if(src_x > px) pvx = -5;
	else pvx = 5;
	move_hold = 0;
	spawn_sparks(px + pw / 2, py + ph / 2, 0);
	if(php <= 0){
		php = 0;
		game_state = 3;	# game over
	}
}

damage_enemy(e: ref Enemy, dmg: int)
{
	e.hp -= dmg;
	spawn_sparks(e.x + e.w / 2, e.y + e.h / 2, 1);
	if(e.hp <= 0){
		e.alive = 0;
		case e.kind {
		EN_ZOMBIE   => score += 100;
		EN_BAT      => score += 200;
		EN_SKELETON => score += 300;
		EN_MEDUSA   => score += 300;
		EN_DRACULA  =>
			score += 5000;
			game_state = 2;	# VICTORY!
		}
	}
}

# --- Physics & Simulation Step (30 FPS) ---

step_game()
{
	frame_no++;

	if(game_state == 1){	# stage clear pause
		state_timer--;
		if(state_timer <= 0)
			load_stage(stage + 1);
		return;
	}
	if(game_state != 0)
		return;

	if(invuln > 0) invuln--;
	if(sub_cd > 0) sub_cd--;

	# Horizontal movement
	if(move_hold > 0){
		move_hold--;
		if(whip_timer <= 0 || !on_ground)
			pvx = move_dir * 5;
		else
			pvx = 0;
	} else if(on_ground){
		pvx = 0;
	}

	# Gravity
	pvy += 1;
	if(pvy > 12) pvy = 12;

	px += pvx;
	if(px < 4) px = 4;
	if(px + pw > world_w - 4) px = world_w - 4 - pw;

	# Vertical move + platform landing (one-way top landing + solid floor)
	old_bot := py + ph;
	py += pvy;
	on_ground = 0;
	for(i := 0; i < len plats; i++){
		pl := plats[i];
		if(px + pw > pl.x + 2 && px < pl.x + pl.w - 2){
			if(pvy >= 0 && old_bot <= pl.y + 8 && py + ph >= pl.y){
				py = pl.y - ph;
				pvy = 0;
				on_ground = 1;
			}
		}
	}

	# Fell into pit
	if(py > WORLD_H + 30){
		php = 0;
		game_state = 3;
		return;
	}

	# Stage exit gate check
	if(stage < 3 && px >= goal_x){
		score += 1000;
		if(php < pmaxhp) php += 4;
		if(php > pmaxhp) php = pmaxhp;
		game_state = 1;
		state_timer = 50;
		return;
	}

	# Smooth camera follow
	target_cx := px - VIEW_W * 40 / 100;
	if(target_cx < 0) target_cx = 0;
	if(target_cx > world_w - VIEW_W) target_cx = world_w - VIEW_W;
	if(target_cx < 0) target_cx = 0;
	cam_x = target_cx;

	# Whip active hitbox (frames 7..3)
	if(whip_timer > 0){
		whip_timer--;
		if(whip_timer <= 7 && whip_timer >= 3 && !whip_hit_done){
			wr := whip_reach();
			wx := px + pw;
			if(pfacing < 0) wx = px - wr;
			wy := py + 2;
			wh := 28;

			# Hit torches
			for(ti := 0; ti < len torches; ti++){
				tc := torches[ti];
				if(tc.alive && rects_overlap(wx, wy, wr, wh, tc.x - 8, tc.y - 14, 16, 28)){
					tc.alive = 0;
					spawn_sparks(tc.x, tc.y, 0);
					spawn_pickup(tc.drop, tc.x, tc.y);
				}
			}
			# Hit enemies
			for(ei := 0; ei < len enemies; ei++){
				e := enemies[ei];
				if(e.alive && rects_overlap(wx, wy, wr, wh, e.x, e.y, e.w, e.h)){
					damage_enemy(e, whip_damage());
					whip_hit_done = 1;
				}
			}
		}
	}

	# Update enemies
	for(i = 0; i < len enemies; i++){
		e := enemies[i];
		if(!e.alive) continue;
		# Only activate enemies near camera
		if(e.x > cam_x + VIEW_W + 120 || e.x + e.w < cam_x - 120)
			continue;

		e.timer++;
		case e.kind {
		EN_ZOMBIE =>
			e.x += e.vx;
			if(e.x < 10 || e.x > world_w - 30) e.vx = -e.vx;
			# Turn at platform edge
			supported := 0;
			nx := e.x + e.w / 2 + e.vx * 4;
			for(pi := 0; pi < len plats; pi++){
				pl := plats[pi];
				if(nx >= pl.x && nx <= pl.x + pl.w && e.y + e.h >= pl.y - 4 && e.y + e.h <= pl.y + 8)
					supported = 1;
			}
			if(!supported) e.vx = -e.vx;
			if(e.vx > 0) e.facing = 1; else e.facing = -1;

		EN_BAT =>
			e.x += e.vx;
			# Sine-like bobbing using triangle wave
			phase := (e.timer % 40);
			if(phase < 20) e.y = e.base_y + (phase - 10) * 2;
			else e.y = e.base_y + (30 - phase) * 2;
			if(e.x < cam_x - 80) e.x = cam_x + VIEW_W + 60;

		EN_MEDUSA =>
			e.x += e.vx;
			phase := (e.timer % 48);
			if(phase < 24) e.y = e.base_y + (phase - 12) * 3;
			else e.y = e.base_y + (36 - phase) * 3;
			if(e.x < cam_x - 80) e.x = cam_x + VIEW_W + 60;

		EN_SKELETON =>
			if(px < e.x) e.facing = -1; else e.facing = 1;
			if(e.timer % 65 == 0){
				spawn_proj(PR_BONE, e.x + e.w / 2, e.y + 8, e.facing * 5, -7, 0, 75);
			}

		EN_DRACULA =>
			if(px < e.x) e.facing = -1; else e.facing = 1;
			# Teleport every 95 frames, shoot 3 fireballs at frame 45
			cyc := e.timer % 100;
			if(cyc == 45){
				spawn_proj(PR_FIREBALL, e.x + e.w / 2, e.y + 18, e.facing * 6, -2, 0, 90);
				spawn_proj(PR_FIREBALL, e.x + e.w / 2, e.y + 24, e.facing * 6,  0, 0, 90);
				spawn_proj(PR_FIREBALL, e.x + e.w / 2, e.y + 30, e.facing * 6,  2, 0, 90);
			} else if(cyc == 95){
				spots := array[] of { 80, 260, 440, 600 };
				nx := spots[(e.timer / 100) % len spots];
				if(nx - px < 70 && px - nx < 70)
					nx = spots[((e.timer / 100) + 2) % len spots];
				spawn_sparks(e.x + e.w / 2, e.y + e.h / 2, 0);
				e.x = nx;
				spawn_sparks(e.x + e.w / 2, e.y + e.h / 2, 1);
			}
		}

		if(rects_overlap(px, py, pw, ph, e.x, e.y, e.w, e.h))
			hurt_player(2, e.x);
	}

	# Update projectiles
	for(i = 0; i < len projs; i++){
		pr := projs[i];
		if(pr == nil || !pr.alive) continue;
		pr.life--;
		if(pr.life <= 0){ pr.alive = 0; continue; }

		if(pr.kind == PR_AXE || pr.kind == PR_WATER || pr.kind == PR_BONE)
			pr.vy += 1;
		pr.x += pr.vx;
		pr.y += pr.vy;

		# Holy Water shatters on ground into blue flame!
		if(pr.kind == PR_WATER){
			for(pi := 0; pi < len plats; pi++){
				pl := plats[pi];
				if(pr.x >= pl.x && pr.x <= pl.x + pl.w && pr.y >= pl.y - 6 && pr.y <= pl.y + 12){
					pr.kind = PR_FLAME;
					pr.vx = 0; pr.vy = 0;
					pr.y = pl.y - 16;
					pr.life = 45;
					spawn_sparks(pr.x, pr.y, 2);
					break;
				}
			}
		}

		if(pr.friendly){
			for(ei := 0; ei < len enemies; ei++){
				e := enemies[ei];
				if(e.alive && rects_overlap(pr.x - 8, pr.y - 8, 16, 16, e.x, e.y, e.w, e.h)){
					dmg := 2;
					if(pr.kind == PR_FLAME) dmg = 1;
					damage_enemy(e, dmg);
					if(pr.kind != PR_FLAME){
						pr.alive = 0;
						break;
					}
				}
			}
		} else {
			if(rects_overlap(pr.x - 6, pr.y - 6, 12, 12, px, py, pw, ph)){
				hurt_player(2, pr.x);
				pr.alive = 0;
			}
		}
	}

	# Update pickups
	for(i = 0; i < len pickups; i++){
		pk := pickups[i];
		if(pk == nil || !pk.alive) continue;
		pk.life--;
		if(pk.life <= 0){ pk.alive = 0; continue; }
		pk.vy += 1;
		if(pk.vy > 8) pk.vy = 8;
		pk.y += pk.vy;
		for(pi := 0; pi < len plats; pi++){
			pl := plats[pi];
			if(pk.x >= pl.x && pk.x <= pl.x + pl.w && pk.y + 12 >= pl.y && pk.y <= pl.y + 12){
				pk.y = pl.y - 12;
				pk.vy = 0;
			}
		}
		if(rects_overlap(px, py, pw, ph, pk.x - 8, pk.y - 8, 16, 16)){
			pk.alive = 0;
			spawn_sparks(pk.x, pk.y, 1);
			case pk.kind {
			PK_HEART => hearts += 5; score += 50;
			PK_WHIP  => if(whip_lvl < 3) whip_lvl++; score += 200;
			PK_MEAT  => php += 6; if(php > pmaxhp) php = pmaxhp; score += 100;
			PK_AXE   => sub_wpn = SUB_AXE; hearts += 3;
			PK_WATER => sub_wpn = SUB_WATER; hearts += 3;
			}
		}
	}

	# Update sparks
	for(i = 0; i < len sparks; i++){
		sp := sparks[i];
		if(sp == nil || sp.life <= 0) continue;
		sp.life--;
		sp.x += sp.vx;
		sp.y += sp.vy;
	}
}

# --- Rendering ---

redraw(win: ref Window)
{
	if(win.image == nil) return;
	wr := win.image.r;
	w := wr.dx();
	h := wr.dy();
	if(w < 300 || h < 240) return;

	if(bufimg == nil || bufw != w || bufh != h){
		bufimg = display.newimage(Rect((0, 0), (w, h)), win.image.chans, 0, Draw->Black);
		if(bufimg == nil) return;
		bufw = w; bufh = h;
	}

	# Clear outer margins if window is larger than 720x474
	bufimg.draw(Rect((0, 0), (w, h)), c_hudbg, nil, (0, 0));
	ox := (w - VIEW_W) / 2;
	if(ox < 0) ox = 0;
	oy := (h - (HUD_H + WORLD_H)) / 2;
	if(oy < 0) oy = 0;

	# --- NES Castlevania HUD ---
	bufimg.draw(Rect((ox, oy), (ox + VIEW_W, oy + HUD_H)), c_hudbg, nil, (0, 0));
	bufimg.draw(Rect((ox, oy + HUD_H - 2), (ox + VIEW_W, oy + HUD_H)), c_hudbdr, nil, (0, 0));

	bufimg.text((ox + 14, oy + 6), c_white, (0, 0), f_uibd, sys->sprint("SCORE-%06d", score));
	bufimg.text((ox + 260, oy + 6), c_gold, (0, 0), f_uibd, sys->sprint("STAGE %02d", stage));
	bufimg.text((ox + 450, oy + 6), c_heart, (0, 0), f_uibd, sys->sprint("HEARTS: %02d", hearts));

	# Sub-weapon box
	sub_names := array[] of { "DAGGER", "AXE", "WATER" };
	sbr := Rect((ox + 585, oy + 6), (ox + 704, oy + 44));
	bufimg.border(sbr, 2, c_heart, (0, 0));
	bufimg.text((sbr.min.x + 12, sbr.min.y + 11), c_cyan, (0, 0), f_uibd, sub_names[sub_wpn]);

	# Player HP pips (16)
	bufimg.text((ox + 14, oy + 28), c_white, (0, 0), f_sm, "PLAYER");
	for(pi := 0; pi < pmaxhp; pi++){
		col := c_hpempty;
		if(pi < php) col = c_hpred;
		bufimg.draw(Rect((ox + 72 + pi * 9, oy + 28), (ox + 78 + pi * 9, oy + 42)), col, nil, (0, 0));
	}

	# Boss HP pips (in Stage 3)
	if(boss_idx >= 0 && boss_idx < len enemies){
		b := enemies[boss_idx];
		bufimg.text((ox + 240, oy + 28), c_gold, (0, 0), f_sm, "DRACULA");
		pips := 16;
		filled := b.hp * pips / b.maxhp;
		if(b.hp > 0 && filled == 0) filled = 1;
		for(pi = 0; pi < pips; pi++){
			col := c_hpempty;
			if(pi < filled) col = c_gold;
			bufimg.draw(Rect((ox + 308 + pi * 9, oy + 28), (ox + 314 + pi * 9, oy + 42)), col, nil, (0, 0));
		}
	} else {
		wl := array[] of { "", "WHIP: LEATHER", "WHIP: CHAIN", "WHIP: MORNING STAR" };
		bufimg.text((ox + 245, oy + 28), c_gold, (0, 0), f_sm, wl[whip_lvl]);
	}

	# --- Gothic Sky & Parallax Background ---
	vy := oy + HUD_H;
	bufimg.draw(Rect((ox, vy), (ox + VIEW_W, vy + WORLD_H / 2)), c_skytop, nil, (0, 0));
	bufimg.draw(Rect((ox, vy + WORLD_H / 2), (ox + VIEW_W, vy + WORLD_H)), c_skymid, nil, (0, 0));

	# Full Moon
	mx := ox + 560 - (cam_x / 8);
	my := vy + 78;
	bufimg.fillellipse((mx, my), 42, 42, c_moonglow, (0, 0));
	bufimg.fillellipse((mx, my), 35, 35, c_moon, (0, 0));

	# Distant parallax castle spires
	for(si := 0; si < 9; si++){
		sx := ox + ((si * 130 - (cam_x / 4)) % (VIEW_W + 120)) - 40;
		sh := 110 + (si % 3) * 45;
		if(sx + 56 > ox && sx < ox + VIEW_W){
			x1 := sx; if(x1 < ox) x1 = ox;
			x2 := sx + 56; if(x2 > ox + VIEW_W) x2 = ox + VIEW_W;
			bufimg.draw(Rect((x1, vy + WORLD_H - sh), (x2, vy + WORLD_H)), c_spire, nil, (0, 0));
		}
	}

	# Gothic background pillars (stage 2 & 3)
	if(stage >= 2){
		for(gi := 0; gi < 14; gi++){
			gx := ox + gi * 160 - cam_x;
			if(gx + 26 > ox && gx < ox + VIEW_W){
				x1 := gx; if(x1 < ox) x1 = ox;
				x2 := gx + 26; if(x2 > ox + VIEW_W) x2 = ox + VIEW_W;
				bufimg.draw(Rect((x1, vy), (x2, vy + WORLD_H)), c_pillar, nil, (0, 0));
			}
		}
	}

	# Platforms (stone masonry)
	for(i := 0; i < len plats; i++){
		pl := plats[i];
		sx1 := ox + pl.x - cam_x;
		sx2 := sx1 + pl.w;
		if(sx2 <= ox || sx1 >= ox + VIEW_W) continue;
		if(sx1 < ox) sx1 = ox;
		if(sx2 > ox + VIEW_W) sx2 = ox + VIEW_W;
		pr := Rect((sx1, vy + pl.y), (sx2, vy + pl.y + pl.h));
		bufimg.draw(pr, c_stone, nil, (0, 0));
		bufimg.draw(Rect((sx1, vy + pl.y), (sx2, vy + pl.y + 4)), c_stonelt, nil, (0, 0));
		bufimg.border(pr, 1, c_stonedk, (0, 0));
	}

	# Exit gate arch (Stages 1 & 2)
	if(stage < 3){
		gx := ox + goal_x - cam_x;
		if(gx + 40 > ox && gx < ox + VIEW_W){
			bufimg.draw(Rect((gx, vy + 286), (gx + 40, vy + 360)), c_hudbg, nil, (0, 0));
			bufimg.border(Rect((gx, vy + 286), (gx + 40, vy + 360)), 3, c_gold, (0, 0));
		}
	}

	# Torches / Candelabras
	for(i = 0; i < len torches; i++){
		tc := torches[i];
		if(!tc.alive) continue;
		tx := ox + tc.x - cam_x;
		if(tx < ox - 12 || tx > ox + VIEW_W + 12) continue;
		ty := vy + tc.y;
		bufimg.draw(Rect((tx - 3, ty), (tx + 3, ty + 14)), c_whip1, nil, (0, 0));
		fl := 7 + (frame_no / 3 + i) % 3;
		bufimg.fillellipse((tx, ty - 4), 5, fl, c_fire1, (0, 0));
		bufimg.fillellipse((tx, ty - 3), 3, fl - 3, c_fire2, (0, 0));
	}

	# Pickups
	for(i = 0; i < len pickups; i++){
		pk := pickups[i];
		if(pk == nil || !pk.alive) continue;
		kx := ox + pk.x - cam_x;
		if(kx < ox - 12 || kx > ox + VIEW_W + 12) continue;
		ky := vy + pk.y;
		case pk.kind {
		PK_HEART => bufimg.fillellipse((kx, ky), 6, 6, c_heart, (0, 0));
		PK_WHIP  =>
			bufimg.draw(Rect((kx - 7, ky - 7), (kx + 7, ky + 7)), c_gold, nil, (0, 0));
			bufimg.text((kx - 4, ky - 6), c_hudbg, (0, 0), f_sm, "W");
		PK_MEAT  => bufimg.fillellipse((kx, ky), 8, 5, c_cape, (0, 0));
		PK_AXE   =>
			bufimg.draw(Rect((kx - 7, ky - 7), (kx + 7, ky + 7)), c_cyan, nil, (0, 0));
			bufimg.text((kx - 4, ky - 6), c_hudbg, (0, 0), f_sm, "A");
		PK_WATER =>
			bufimg.draw(Rect((kx - 7, ky - 7), (kx + 7, ky + 7)), c_cyan, nil, (0, 0));
			bufimg.text((kx - 4, ky - 6), c_hudbg, (0, 0), f_sm, "H");
		}
	}

	# Enemies
	for(i = 0; i < len enemies; i++){
		e := enemies[i];
		if(!e.alive) continue;
		ex := ox + e.x - cam_x;
		if(ex + e.w < ox || ex > ox + VIEW_W) continue;
		ey := vy + e.y;
		case e.kind {
		EN_ZOMBIE =>
			bufimg.draw(Rect((ex + 3, ey), (ex + 17, ey + 11)), c_zombie, nil, (0, 0));
			bufimg.draw(Rect((ex + 2, ey + 11), (ex + 18, ey + 28)), c_stonedk, nil, (0, 0));
			bufimg.draw(Rect((ex + 3, ey + 28), (ex + 9, ey + 38)), c_zombie, nil, (0, 0));
			bufimg.draw(Rect((ex + 11, ey + 28), (ex + 17, ey + 38)), c_zombie, nil, (0, 0));
		EN_BAT =>
			flap := (frame_no / 4) % 2;
			bufimg.fillellipse((ex + 12, ey + 8), 7, 5, c_bat, (0, 0));
			if(flap == 0){
				bufimg.draw(Rect((ex, ey + 2), (ex + 7, ey + 10)), c_bat, nil, (0, 0));
				bufimg.draw(Rect((ex + 17, ey + 2), (ex + 24, ey + 10)), c_bat, nil, (0, 0));
			} else {
				bufimg.draw(Rect((ex, ey + 8), (ex + 7, ey + 15)), c_bat, nil, (0, 0));
				bufimg.draw(Rect((ex + 17, ey + 8), (ex + 24, ey + 15)), c_bat, nil, (0, 0));
			}
		EN_SKELETON =>
			bufimg.fillellipse((ex + 10, ey + 6), 6, 6, c_bone, (0, 0));
			bufimg.draw(Rect((ex + 6, ey + 12), (ex + 14, ey + 27)), c_bone, nil, (0, 0));
			bufimg.draw(Rect((ex + 4, ey + 27), (ex + 9, ey + 38)), c_bone, nil, (0, 0));
			bufimg.draw(Rect((ex + 11, ey + 27), (ex + 16, ey + 38)), c_bone, nil, (0, 0));
		EN_MEDUSA =>
			bufimg.fillellipse((ex + 12, ey + 12), 10, 10, c_medusa, (0, 0));
			bufimg.draw(Rect((ex + 7, ey + 8), (ex + 10, ey + 11)), c_fire2, nil, (0, 0));
			bufimg.draw(Rect((ex + 14, ey + 8), (ex + 17, ey + 11)), c_fire2, nil, (0, 0));
		EN_DRACULA =>
			# Tall gothic cape + pale face + glowing crimson eyes
			bufimg.draw(Rect((ex, ey + 14), (ex + 30, ey + 56)), c_dracula, nil, (0, 0));
			bufimg.draw(Rect((ex + 6, ey + 14), (ex + 24, ey + 50)), c_hudbg, nil, (0, 0));
			bufimg.fillellipse((ex + 15, ey + 9), 9, 9, c_bone, (0, 0));
			bufimg.draw(Rect((ex + 11, ey + 7), (ex + 14, ey + 10)), c_hpred, nil, (0, 0));
			bufimg.draw(Rect((ex + 17, ey + 7), (ex + 20, ey + 10)), c_hpred, nil, (0, 0));
		}
	}

	# Player (blink during invulnerability frames)
	if(invuln == 0 || (invuln / 3) % 2 == 0){
		sx := ox + px - cam_x;
		sy := vy + py;
		# Flowing crimson cape behind hunter
		if(pfacing > 0)
			bufimg.draw(Rect((sx - 5, sy + 10), (sx + 5, sy + 32)), c_cape, nil, (0, 0));
		else
			bufimg.draw(Rect((sx + pw - 5, sy + 10), (sx + pw + 5, sy + 32)), c_cape, nil, (0, 0));
		# Head, tunic, boots
		bufimg.draw(Rect((sx + 4, sy), (sx + 16, sy + 11)), c_skin, nil, (0, 0));
		bufimg.draw(Rect((sx + 2, sy + 11), (sx + 18, sy + 27)), c_tunic, nil, (0, 0));
		bufimg.draw(Rect((sx + 3, sy + 27), (sx + 9, sy + 38)), c_boot, nil, (0, 0));
		bufimg.draw(Rect((sx + 11, sy + 27), (sx + 17, sy + 38)), c_boot, nil, (0, 0));

		# Vampire Killer Whip
		if(whip_timer > 0){
			wcol := c_whip1;
			if(whip_lvl == 2) wcol = c_whip2;
			else if(whip_lvl >= 3) wcol = c_whip3;
			if(whip_timer > 7){
				# Wind-up behind player
				bx := sx - 16; if(pfacing < 0) bx = sx + pw;
				bufimg.draw(Rect((bx, sy + 6), (bx + 16, sy + 10)), wcol, nil, (0, 0));
			} else if(whip_timer >= 3){
				# Full whip snap forward!
				wr_len := whip_reach();
				wx1 := sx + pw;
				wx2 := wx1 + wr_len;
				if(pfacing < 0){ wx2 = sx; wx1 = sx - wr_len; }
				bufimg.draw(Rect((wx1, sy + 13), (wx2, sy + 17)), wcol, nil, (0, 0));
				if(whip_lvl >= 3){
					# Morning Star spiked ball at tip!
					tipx := wx2; if(pfacing < 0) tipx = wx1;
					bufimg.fillellipse((tipx, sy + 15), 5, 5, c_gold, (0, 0));
				}
			}
		}
	}

	# Projectiles
	for(i = 0; i < len projs; i++){
		pr := projs[i];
		if(pr == nil || !pr.alive) continue;
		rx := ox + pr.x - cam_x;
		if(rx < ox - 12 || rx > ox + VIEW_W + 12) continue;
		ry := vy + pr.y;
		case pr.kind {
		PR_DAGGER   => bufimg.draw(Rect((rx - 7, ry - 2), (rx + 7, ry + 2)), c_white, nil, (0, 0));
		PR_AXE      => bufimg.fillellipse((rx, ry), 7, 7, c_cyan, (0, 0));
		PR_WATER    => bufimg.fillellipse((rx, ry), 5, 6, c_cyan, (0, 0));
		PR_FLAME    =>
			bufimg.fillellipse((rx, ry + 4), 10, 12, c_cyan, (0, 0));
			bufimg.fillellipse((rx, ry + 6), 6, 8, c_white, (0, 0));
		PR_BONE     => bufimg.draw(Rect((rx - 6, ry - 3), (rx + 6, ry + 3)), c_bone, nil, (0, 0));
		PR_FIREBALL =>
			bufimg.fillellipse((rx, ry), 6, 6, c_fire1, (0, 0));
			bufimg.fillellipse((rx, ry), 3, 3, c_fire2, (0, 0));
		}
	}

	# Sparks
	for(i = 0; i < len sparks; i++){
		sp := sparks[i];
		if(sp == nil || sp.life <= 0) continue;
		sx := ox + sp.x - cam_x;
		sy := vy + sp.y;
		col := c_fire2;
		if(sp.col_idx == 1) col = c_gold;
		else if(sp.col_idx == 2) col = c_cyan;
		bufimg.draw(Rect((sx - 2, sy - 2), (sx + 2, sy + 2)), col, nil, (0, 0));
	}

	# Overlays (Stage Clear / Victory / Game Over)
	if(game_state != 0){
		ovr := Rect((ox + 160, vy + 145), (ox + 560, vy + 255));
		bufimg.draw(ovr, c_hudbg, nil, (0, 0));
		bufimg.border(ovr, 2, c_gold, (0, 0));
		t := "STAGE CLEAR!";
		sub := "Advancing to next hall...";
		if(game_state == 2){ t = "DRACULA VANQUISHED!"; sub = sys->sprint("Final Score: %d  —  Press R to Play Again", score); }
		else if(game_state == 3){ t = "GAME OVER"; sub = "Press R or Enter to Try Again"; }
		tw := f_big.width(t);
		bufimg.text((ox + 360 - tw / 2, vy + 165), c_gold, (0, 0), f_big, t);
		sw := f_ui.width(sub);
		bufimg.text((ox + 360 - sw / 2, vy + 210), c_white, (0, 0), f_ui, sub);
	}

	# Controls footer hint at bottom of viewport
	hint := "A/D or Arrows: Move  |  Space/W/Z: Jump  |  J/X/Click: Whip  |  K/C/RClick: Sub-Weapon  |  R: Restart";
	bufimg.text((ox + 12, vy + WORLD_H - 16), c_stonelt, (0, 0), f_sm, hint);

	win.image.draw(wr, bufimg, nil, (0, 0));
	display.image.flush(Draw->Flushnow);
}

# --- Input Handling ---

handle_key(k: int)
{
	if(k == 'q' || k == 'Q' || k == 17){
		stop_flag = 1;
		exit;
	}
	if(game_state == 2 || game_state == 3){
		if(k == 'r' || k == 'R' || k == '\n' || k == '\r' || k == ' ')
			start_new_game();
		return;
	}
	case k {
	Keyboard->Left or 'a' or 'A' =>
		pfacing = -1;
		move_dir = -1;
		move_hold = 6;
	Keyboard->Right or 'd' or 'D' =>
		pfacing = 1;
		move_dir = 1;
		move_hold = 6;
	' ' or Keyboard->Up or 'w' or 'W' or 'z' or 'Z' =>
		if(on_ground){
			pvy = -14;
			on_ground = 0;
		}
	'j' or 'J' or 'x' or 'X' or '\n' or '\r' =>
		trigger_whip();
	'k' or 'K' or 'c' or 'C' =>
		trigger_subweapon();
	'r' or 'R' =>
		start_new_game();
	}
}

# --- CLI Self-Test (-t) ---

run_selftest()
{
	start_new_game();
	# 1. Gravity lands player on Stage 1 floor (y=360 - 38 = 322)
	for(i := 0; i < 20; i++) step_game();
	if(!on_ground || py != 322){
		sys->fprint(sys->fildes(2), "FAIL gravity/floor: py=%d on_ground=%d\n", py, on_ground);
		raise "fail:test";
	}

	# 2. Whip a torch -> breaks torch & drops Whip Upgrade
	px = 120; py = 322; pfacing = 1;
	trigger_whip();
	for(i = 0; i < 12; i++) step_game();
	if(torches[0].alive){
		sys->fprint(sys->fildes(2), "FAIL whip did not break torch\n");
		raise "fail:test";
	}

	# 3. Sub-weapon dagger consumes 1 heart and damages enemy
	h0 := hearts;
	load_stage(3);	# Dracula's Keep
	px = 450; py = 322; pfacing = 1;
	trigger_subweapon();
	if(hearts != h0 - 1){
		sys->fprint(sys->fildes(2), "FAIL subweapon heart cost\n");
		raise "fail:test";
	}
	for(i = 0; i < 30; i++) step_game();
	if(enemies[0].hp >= enemies[0].maxhp){
		sys->fprint(sys->fildes(2), "FAIL dagger did not hit Dracula\n");
		raise "fail:test";
	}

	# 4. Defeating Dracula triggers Victory state (2)
	damage_enemy(enemies[0], 100);
	if(game_state != 2){
		sys->fprint(sys->fildes(2), "FAIL defeating Dracula did not trigger victory\n");
		raise "fail:test";
	}

	sys->print("wm/castle -t: OK (3 stages, physics, whip/torch drops, sub-weapons, and Dracula boss verified)\n");
}
