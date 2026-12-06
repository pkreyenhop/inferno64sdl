implement HP41CV;

#
# wm/hp41cv — Native Limbo HP-41CV RPN Programmable Scientific Calculator for Inferno
#   - Authentic 4-level RPN stack (X, Y, Z, T) + LASTX with exact HP-41 stack-lift & T-replication
#   - 100 numbered storage registers (R00..R99) with STO/RCL/STO+/STO-/STO*/STO/
#   - Full scientific suite: trig (DEG/RAD/GRAD), log/exp, y^x, sqrt, 1/x, %, ->P/->R, HMS, FACT, Sigma+/MEAN/SDEV
#   - Display formats: FIX 0..9, SCI 0..9, ENG 0..9 + live stack preview strip
#   - XEQ alpha command runner + PRGM keystroke programmability (LBL, GTO, XEQ, RTN, conditionals, SST/BST, R/S)
#   - Classic HP-41CV charcoal & gold faceplate with green LCD annunciators
#   - -t CLI self-test verifying RPN stack, trig, registers, stats, and PRGM execution
#

include "sys.m";
	sys: Sys;
include "math.m";
	math: Math;
include "draw.m";
	draw: Draw;
	Display, Font, Image, Point, Rect, Pointer: import draw;
include "tk.m";
include "wmclient.m";
	wmclient: Wmclient;
	Window: import wmclient;
include "keyboard.m";

HP41CV: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

# Angle modes
ANG_DEG, ANG_RAD, ANG_GRAD: con iota;

# Display formats
FMT_FIX, FMT_SCI, FMT_ENG: con iota;

# Prompt modes
PRM_NONE, PRM_STO, PRM_RCL, PRM_FIX, PRM_SCI, PRM_ENG, PRM_XEQ, PRM_LBL, PRM_GTO: con iota;

# Palette (classic HP-41CV charcoal, brushed bezel, green LCD, gold shift)
C_BODY:     con int 16r242428ff;
C_BEZEL:    con int 16r141418ff;
C_LCDBG:    con int 16rc8d6b8ff;	# classic reflective green-tinted LCD
C_LCDINK:   con int 16r182214ff;	# crisp dark LCD segments
C_LCDDIM:   con int 16r5a6952ff;
C_STKBG:    con int 16r1c1c20ff;
C_STKTXT:   con int 16rd4d4d8ff;
C_STKMUT:   con int 16r8a8a96ff;
C_KEY:      con int 16r38383eff;
C_KEYTOP:   con int 16r4a4a52ff;
C_KEYBDR:   con int 16r121216ff;
C_KEYTXT:   con int 16rfafafaff;
C_GOLD:     con int 16rf59e0bff;	# HP gold shift
C_GOLDDK:   con int 16rb45309ff;
C_BLUE:     con int 16r38bdf8ff;	# alpha / secondary accent
C_ENTER:    con int 16r3f3f46ff;
C_DARKKEY:  con int 16r2c2c32ff;
C_RED:      con int 16ref4444ff;

# Key descriptor
KeyDef: adt {
	row: int;
	col: int;
	span: int;		# 1 normally, 2 for ENTER
	label: string;		# primary white label
	slabel: string;		# gold shifted label above key
	op: string;		# primary op code
	sop: string;		# shifted op code
	style: int;		# 0=normal, 1=gold, 2=enter, 3=num, 4=dark
	r: Rect;
};

# Program step
Step: adt {
	op: string;
	arg: string;
};

# Globals
display: ref Display;
f_lcd, f_ui, f_uibd, f_sm, f_key, f_gold: ref Font;

c_body, c_bezel, c_lcdbg, c_lcdink, c_lcddim, c_stkbg, c_stktxt, c_stkmut: ref Image;
c_key, c_keytop, c_keybdr, c_keytxt, c_gold, c_golddk, c_blue, c_enter, c_darkkey, c_red: ref Image;

bufimg: ref Image;
bufw := 0;
bufh := 0;

# Calculator state
rx := 0.0;
ry := 0.0;
rz := 0.0;
rt := 0.0;
rlastx := 0.0;
regs: array of real;		# R00..R99

# Entry buffer
entering := 0;
entry_str := "";
stack_lift := 1;
eex_mode := 0;

# Modes
shifted := 0;
ang_mode := ANG_DEG;
fmt_mode := FMT_FIX;
fmt_dig := 4;
prgm_mode := 0;

# Prompt state
prm_mode := PRM_NONE;
prm_buf := "";
sto_arith := 0;			# 0=plain, '+', '-', '*', '/'
msg_override := "";

# Program memory
prog: array of ref Step;
prog_len := 0;
pc := 0;			# current step index (0 = before step 1)

keys: array of ref KeyDef;

init(ctxt: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	sys->pctl(Sys->NEWPGRP, nil);
	math = load Math Math->PATH;
	if(math == nil){
		sys->fprint(sys->fildes(2), "hp41cv: cannot load math\n");
		raise "fail:load";
	}

	init_calc();

	if(argv != nil && tl argv != nil && hd tl argv == "-t"){
		run_selftest();
		return;
	}

	draw = load Draw Draw->PATH;
	wmclient = load Wmclient Wmclient->PATH;
	if(draw == nil || wmclient == nil){
		sys->fprint(sys->fildes(2), "hp41cv: cannot load draw/wmclient\n");
		raise "fail:load";
	}
	wmclient->init();
	if(ctxt == nil)
		ctxt = wmclient->makedrawcontext();
	if(ctxt == nil){
		sys->fprint(sys->fildes(2), "hp41cv: no draw context\n");
		raise "fail:nodraw";
	}
	display = ctxt.display;
	init_resources();
	init_keys();

	win := wmclient->window(ctxt, "HP-41CV", Wmclient->Appl);
	sz := win.displayr.size();
	ww := 380;
	wh := 660;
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

init_calc()
{
	regs = array[100] of real;
	for(i := 0; i < 100; i++)
		regs[i] = 0.0;
	prog = array[256] of ref Step;
	prog_len = 0;
	pc = 0;
	# Preload classic Circle Area demo program: LBL C -> X^2 -> PI -> * -> RTN
	prog_append("LBL", "C");
	prog_append("X^2", "");
	prog_append("PI", "");
	prog_append("*", "");
	prog_append("RTN", "");
	# Hypotenuse demo: LBL H -> X^2 -> X<>Y -> X^2 -> + -> SQRT -> RTN
	prog_append("LBL", "H");
	prog_append("X^2", "");
	prog_append("X<>Y", "");
	prog_append("X^2", "");
	prog_append("+", "");
	prog_append("SQRT", "");
	prog_append("RTN", "");
	pc = 0;
}

init_resources()
{
	f_lcd = Font.open(display, "/fonts/vera/verabd/verabd.20.font");
	if(f_lcd == nil) f_lcd = Font.open(display, "/fonts/pelm/unicode.8.font");
	f_uibd = Font.open(display, "/fonts/vera/verabd/verabd.14.font");
	if(f_uibd == nil) f_uibd = f_lcd;
	f_ui = Font.open(display, "/fonts/vera/vera/vera.12.font");
	if(f_ui == nil) f_ui = f_uibd;
	f_sm = Font.open(display, "/fonts/vera/vera/vera.10.font");
	if(f_sm == nil) f_sm = f_ui;
	f_key = Font.open(display, "/fonts/vera/verabd/verabd.12.font");
	if(f_key == nil) f_key = f_uibd;
	f_gold = Font.open(display, "/fonts/vera/verabd/verabd.10.font");
	if(f_gold == nil) f_gold = f_sm;

	c_body    = display.color(C_BODY);
	c_bezel   = display.color(C_BEZEL);
	c_lcdbg   = display.color(C_LCDBG);
	c_lcdink  = display.color(C_LCDINK);
	c_lcddim  = display.color(C_LCDDIM);
	c_stkbg   = display.color(C_STKBG);
	c_stktxt  = display.color(C_STKTXT);
	c_stkmut  = display.color(C_STKMUT);
	c_key     = display.color(C_KEY);
	c_keytop  = display.color(C_KEYTOP);
	c_keybdr  = display.color(C_KEYBDR);
	c_keytxt  = display.color(C_KEYTXT);
	c_gold    = display.color(C_GOLD);
	c_golddk  = display.color(C_GOLDDK);
	c_blue    = display.color(C_BLUE);
	c_enter   = display.color(C_ENTER);
	c_darkkey = display.color(C_DARKKEY);
	c_red     = display.color(C_RED);
}

init_keys()
{
	# Authentic HP-41CV 5-column top rows + 4-column lower numeric rows
	# Modeled cleanly on a 5-column x 8-row matrix (rows 0..7)
	z := Rect((0, 0), (0, 0));
	keys = array[] of {
		# Row 0: Σ+, 1/x, √x, LOG, LN
		ref KeyDef(0, 0, 1, "S+",   "S-",    "SIGMA+", "SIGMA-", 0, z),
		ref KeyDef(0, 1, 1, "1/x",  "y^x",   "1/X",    "Y^X",    0, z),
		ref KeyDef(0, 2, 1, "SQRT", "x^2",   "SQRT",   "X^2",    0, z),
		ref KeyDef(0, 3, 1, "LOG",  "10^x",  "LOG",    "10^X",   0, z),
		ref KeyDef(0, 4, 1, "LN",   "e^x",   "LN",     "E^X",    0, z),

		# Row 1: X<>Y, R↓, SIN, COS, TAN
		ref KeyDef(1, 0, 1, "X<>Y", "CLRG",  "X<>Y",   "CLRG",   0, z),
		ref KeyDef(1, 1, 1, "Rdn",  "%",     "RDN",    "%",      0, z),
		ref KeyDef(1, 2, 1, "SIN",  "ASIN",  "SIN",    "ASIN",   0, z),
		ref KeyDef(1, 3, 1, "COS",  "ACOS",  "COS",    "ACOS",   0, z),
		ref KeyDef(1, 4, 1, "TAN",  "ATAN",  "TAN",    "ATAN",   0, z),

		# Row 2: SHIFT (gold), XEQ, STO, RCL, SST
		ref KeyDef(2, 0, 1, "SHIFT","",      "SHIFT",  "SHIFT",  1, z),
		ref KeyDef(2, 1, 1, "XEQ",  "DEG/R", "XEQ",    "ANG",    4, z),
		ref KeyDef(2, 2, 1, "STO",  "FIX",   "STO",    "FIX",    4, z),
		ref KeyDef(2, 3, 1, "RCL",  "SCI",   "RCL",    "SCI",    4, z),
		ref KeyDef(2, 4, 1, "SST",  "BST",   "SST",    "BST",    4, z),

		# Row 3: ENTER↑ (span 2), CHS, EEX, <-
		ref KeyDef(3, 0, 2, "ENTER","PRGM",  "ENTER",  "PRGM",   2, z),
		ref KeyDef(3, 2, 1, "CHS",  "PI",    "CHS",    "PI",     0, z),
		ref KeyDef(3, 3, 1, "EEX",  "LASTX", "EEX",    "LASTX",  0, z),
		ref KeyDef(3, 4, 1, "<-",   "CLX",   "BSP",    "CLX",    4, z),

		# Row 4: -, 7, 8, 9, R/S
		ref KeyDef(4, 0, 1, "-",    "X=Y?",  "-",      "X=Y?",   4, z),
		ref KeyDef(4, 1, 1, "7",    "MEAN",  "7",      "MEAN",   3, z),
		ref KeyDef(4, 2, 1, "8",    "SDEV",  "8",      "SDEV",   3, z),
		ref KeyDef(4, 3, 1, "9",    "FACT",  "9",      "FACT",   3, z),
		ref KeyDef(4, 4, 1, "R/S",  "LBL",   "R/S",    "LBL",    4, z),

		# Row 5: +, 4, 5, 6, GTO
		ref KeyDef(5, 0, 1, "+",    "X=0?",  "+",      "X=0?",   4, z),
		ref KeyDef(5, 1, 1, "4",    "->P",   "4",      "->P",    3, z),
		ref KeyDef(5, 2, 1, "5",    "->R",   "5",      "->R",    3, z),
		ref KeyDef(5, 3, 1, "6",    "MOD",   "6",      "MOD",    3, z),
		ref KeyDef(5, 4, 1, "GTO",  "RTN",   "GTO",    "RTN",    4, z),

		# Row 6: *, 1, 2, 3, INT
		ref KeyDef(6, 0, 1, "x",    "X<Y?",  "*",      "X<Y?",   4, z),
		ref KeyDef(6, 1, 1, "1",    "D->R",  "1",      "D->R",   3, z),
		ref KeyDef(6, 2, 1, "2",    "R->D",  "2",      "R->D",   3, z),
		ref KeyDef(6, 3, 1, "3",    "ABS",   "3",      "ABS",    3, z),
		ref KeyDef(6, 4, 1, "INT",  "FRC",   "INT",    "FRC",    0, z),

		# Row 7: /, 0, ., R↑, CLST
		ref KeyDef(7, 0, 1, "/",    "X>Y?",  "/",      "X>Y?",   4, z),
		ref KeyDef(7, 1, 1, "0",    "HMS->", "0",      "HMS->",  3, z),
		ref KeyDef(7, 2, 1, ".",    "->HMS", ".",      "->HMS",  3, z),
		ref KeyDef(7, 3, 1, "Rup",  "ENG",   "RUP",    "ENG",    0, z),
		ref KeyDef(7, 4, 1, "CLST", "CLPRG", "CLST",   "CLPRG",  4, z),
	};
}

# --- Stack & Math Engine ---

push_stack(v: real)
{
	rt = rz;
	rz = ry;
	ry = rx;
	rx = v;
}

drop_stack(v: real)
{
	# Binary op result: X = v, Y = Z, Z = T, T = T (replicated!)
	rx = v;
	ry = rz;
	rz = rt;
}

commit_entry()
{
	if(!entering)
		return;
	entering = 0;
	eex_mode = 0;
	if(entry_str == "" || entry_str == "-" || entry_str == "."){
		rx = 0.0;
	} else {
		rx = real entry_str;
	}
	entry_str = "";
	stack_lift = 1;
}

ang_to_rad(a: real): real
{
	case ang_mode {
	ANG_DEG  => return a * Math->Pi / 180.0;
	ANG_GRAD => return a * Math->Pi / 200.0;
	*        => return a;
	}
}

rad_to_ang(r: real): real
{
	case ang_mode {
	ANG_DEG  => return r * 180.0 / Math->Pi;
	ANG_GRAD => return r * 200.0 / Math->Pi;
	*        => return r;
	}
}

factorial(n: real): (real, string)
{
	k := int n;
	if(n < 0.0 || real k != n || k > 170)
		return (0.0, "DATA ERROR");
	res := 1.0;
	for(i := 2; i <= k; i++)
		res *= real i;
	return (res, nil);
}

# Execute an HP-41 operation; returns 1 if conditional was FALSE (skip next step in PRGM), else 0
exec_op(op, arg: string): int
{
	msg_override = "";

	# Digit / entry ops
	if(len op == 1 && ((op[0] >= '0' && op[0] <= '9') || op[0] == '.')){
		handle_digit(op[0]);
		return 0;
	}
	if(op == "EEX"){
		if(!entering){
			if(stack_lift) push_stack(0.0);
			entering = 1;
			entry_str = "1e";
			eex_mode = 1;
		} else if(!eex_mode){
			if(entry_str == "" || entry_str == "-") entry_str += "1";
			entry_str += "e";
			eex_mode = 1;
		}
		return 0;
	}
	if(op == "CHS"){
		if(entering){
			if(eex_mode){
				# Toggle exponent sign after 'e'
				ei := -1;
				for(i := 0; i < len entry_str; i++)
					if(entry_str[i] == 'e') ei = i;
				if(ei >= 0){
					if(ei + 1 < len entry_str && entry_str[ei+1] == '-')
						entry_str = entry_str[0:ei+1] + entry_str[ei+2:];
					else
						entry_str = entry_str[0:ei+1] + "-" + entry_str[ei+1:];
				}
			} else {
				if(len entry_str > 0 && entry_str[0] == '-')
					entry_str = entry_str[1:];
				else
					entry_str = "-" + entry_str;
			}
			return 0;
		}
		rx = -rx;
		return 0;
	}
	if(op == "BSP"){
		if(entering){
			if(len entry_str > 0){
				if(entry_str[len entry_str - 1] == 'e')
					eex_mode = 0;
				entry_str = entry_str[0:len entry_str - 1];
				if(entry_str == ""){
					entering = 0;
					rx = 0.0;
					stack_lift = 0;
				}
			}
		} else {
			rx = 0.0;
			stack_lift = 0;
		}
		return 0;
	}

	commit_entry();

	case op {
	"ENTER" =>
		push_stack(rx);
		stack_lift = 0;
	"CLX" =>
		rx = 0.0;
		stack_lift = 0;
	"CLST" =>
		rx = ry = rz = rt = 0.0;
		stack_lift = 0;
	"CLRG" =>
		for(i := 0; i < len regs; i++) regs[i] = 0.0;
		msg_override = "REGS CLEARED";
	"X<>Y" =>
		t := rx; rx = ry; ry = t;
		stack_lift = 1;
	"RDN" =>
		t := rx; rx = ry; ry = rz; rz = rt; rt = t;
		stack_lift = 1;
	"RUP" =>
		t := rt; rt = rz; rz = ry; ry = rx; rx = t;
		stack_lift = 1;
	"LASTX" =>
		if(stack_lift) push_stack(rlastx);
		else rx = rlastx;
		stack_lift = 1;
	"PI" =>
		if(stack_lift) push_stack(Math->Pi);
		else rx = Math->Pi;
		stack_lift = 1;

	# Binary arithmetic
	"+" =>
		rlastx = rx; drop_stack(ry + rx); stack_lift = 1;
	"-" =>
		rlastx = rx; drop_stack(ry - rx); stack_lift = 1;
	"*" =>
		rlastx = rx; drop_stack(ry * rx); stack_lift = 1;
	"/" =>
		if(rx == 0.0){ msg_override = "DATA ERROR"; return 0; }
		rlastx = rx; drop_stack(ry / rx); stack_lift = 1;
	"Y^X" =>
		if(ry < 0.0 && real int rx != rx){ msg_override = "DATA ERROR"; return 0; }
		rlastx = rx; drop_stack(math->pow(ry, rx)); stack_lift = 1;
	"MOD" =>
		if(rx == 0.0){ msg_override = "DATA ERROR"; return 0; }
		rlastx = rx;
		m := math->fmod(ry, rx);
		if(m != 0.0 && ((m < 0.0) != (rx < 0.0))) m += rx;
		drop_stack(m); stack_lift = 1;
	"%" =>
		rlastx = rx; rx = ry * rx / 100.0; stack_lift = 1;
	"%CH" =>
		if(ry == 0.0){ msg_override = "DATA ERROR"; return 0; }
		rlastx = rx; rx = (rx - ry) / ry * 100.0; stack_lift = 1;

	# Unary scientific
	"1/X" =>
		if(rx == 0.0){ msg_override = "DATA ERROR"; return 0; }
		rlastx = rx; rx = 1.0 / rx; stack_lift = 1;
	"SQRT" =>
		if(rx < 0.0){ msg_override = "DATA ERROR"; return 0; }
		rlastx = rx; rx = math->sqrt(rx); stack_lift = 1;
	"X^2" =>
		rlastx = rx; rx = rx * rx; stack_lift = 1;
	"LN" =>
		if(rx <= 0.0){ msg_override = "DATA ERROR"; return 0; }
		rlastx = rx; rx = math->log(rx); stack_lift = 1;
	"E^X" =>
		rlastx = rx; rx = math->exp(rx); stack_lift = 1;
	"LOG" =>
		if(rx <= 0.0){ msg_override = "DATA ERROR"; return 0; }
		rlastx = rx; rx = math->log10(rx); stack_lift = 1;
	"10^X" =>
		rlastx = rx; rx = math->pow(10.0, rx); stack_lift = 1;
	"SIN" =>
		rlastx = rx; rx = math->sin(ang_to_rad(rx)); stack_lift = 1;
	"COS" =>
		rlastx = rx; rx = math->cos(ang_to_rad(rx)); stack_lift = 1;
	"TAN" =>
		rlastx = rx; rx = math->tan(ang_to_rad(rx)); stack_lift = 1;
	"ASIN" =>
		if(rx < -1.0 || rx > 1.0){ msg_override = "DATA ERROR"; return 0; }
		rlastx = rx; rx = rad_to_ang(math->asin(rx)); stack_lift = 1;
	"ACOS" =>
		if(rx < -1.0 || rx > 1.0){ msg_override = "DATA ERROR"; return 0; }
		rlastx = rx; rx = rad_to_ang(math->acos(rx)); stack_lift = 1;
	"ATAN" =>
		rlastx = rx; rx = rad_to_ang(math->atan(rx)); stack_lift = 1;
	"ABS" =>
		rlastx = rx; rx = math->fabs(rx); stack_lift = 1;
	"INT" =>
		rlastx = rx; rx = real int rx; stack_lift = 1;
	"FRC" =>
		rlastx = rx; rx = rx - real int rx; stack_lift = 1;
	"FACT" or "N!" =>
		(f, err) := factorial(rx);
		if(err != nil){ msg_override = err; return 0; }
		rlastx = rx; rx = f; stack_lift = 1;
	"D->R" =>
		rlastx = rx; rx = rx * Math->Pi / 180.0; stack_lift = 1;
	"R->D" =>
		rlastx = rx; rx = rx * 180.0 / Math->Pi; stack_lift = 1;
	"->P" =>
		rlastx = rx;
		r := math->sqrt(rx * rx + ry * ry);
		th := rad_to_ang(math->atan2(ry, rx));
		rx = r; ry = th; stack_lift = 1;
	"->R" =>
		rlastx = rx;
		r := rx; th := ang_to_rad(ry);
		rx = r * math->cos(th); ry = r * math->sin(th); stack_lift = 1;
	"HMS->" =>
		rlastx = rx;
		sgn := 1.0; v := rx;
		if(v < 0.0){ sgn = -1.0; v = -v; }
		hh := real int v;
		rem := (v - hh) * 100.0;
		mm := real int (rem + 1e-9);
		ss := (rem - mm) * 100.0;
		rx = sgn * (hh + mm / 60.0 + ss / 3600.0);
		stack_lift = 1;
	"->HMS" =>
		rlastx = rx;
		sgn := 1.0; v := rx;
		if(v < 0.0){ sgn = -1.0; v = -v; }
		hh := real int v;
		rem := (v - hh) * 60.0;
		mm := real int rem;
		ss := (rem - mm) * 60.0;
		rx = sgn * (hh + mm / 100.0 + ss / 10000.0);
		stack_lift = 1;

	# Statistics (HP-41 standard registers R11..R16)
	"SIGMA+" =>
		rlastx = rx;
		regs[11] += rx;
		regs[12] += rx * rx;
		regs[13] += ry;
		regs[14] += ry * ry;
		regs[15] += rx * ry;
		regs[16] += 1.0;
		rx = regs[16];
		stack_lift = 0;
	"SIGMA-" =>
		rlastx = rx;
		regs[11] -= rx;
		regs[12] -= rx * rx;
		regs[13] -= ry;
		regs[14] -= ry * ry;
		regs[15] -= rx * ry;
		regs[16] -= 1.0;
		rx = regs[16];
		stack_lift = 0;
	"CLSIGMA" =>
		for(i := 11; i <= 16; i++) regs[i] = 0.0;
		msg_override = "SIGMA CLEARED";
	"MEAN" =>
		if(regs[16] <= 0.0){ msg_override = "DATA ERROR"; return 0; }
		mx := regs[11] / regs[16];
		my := regs[13] / regs[16];
		push_stack(my);
		push_stack(mx);
		stack_lift = 1;
	"SDEV" =>
		n := regs[16];
		if(n <= 1.0){ msg_override = "DATA ERROR"; return 0; }
		vx := (regs[12] - (regs[11] * regs[11]) / n) / (n - 1.0);
		vy := (regs[14] - (regs[13] * regs[13]) / n) / (n - 1.0);
		if(vx < 0.0) vx = 0.0;
		if(vy < 0.0) vy = 0.0;
		push_stack(math->sqrt(vy));
		push_stack(math->sqrt(vx));
		stack_lift = 1;

	# Modes
	"ANG" =>
		ang_mode = (ang_mode + 1) % 3;
	"DEG" =>
		ang_mode = ANG_DEG;
	"RAD" =>
		ang_mode = ANG_RAD;
	"GRAD" =>
		ang_mode = ANG_GRAD;

	# Storage with arg
	"STO" =>
		ri := int arg;
		if(ri >= 0 && ri < len regs) regs[ri] = rx;
		stack_lift = 1;
	"STO+" =>
		ri := int arg;
		if(ri >= 0 && ri < len regs) regs[ri] += rx;
		stack_lift = 1;
	"STO-" =>
		ri := int arg;
		if(ri >= 0 && ri < len regs) regs[ri] -= rx;
		stack_lift = 1;
	"STO*" =>
		ri := int arg;
		if(ri >= 0 && ri < len regs) regs[ri] *= rx;
		stack_lift = 1;
	"STO/" =>
		ri := int arg;
		if(rx == 0.0){ msg_override = "DATA ERROR"; return 0; }
		if(ri >= 0 && ri < len regs) regs[ri] /= rx;
		stack_lift = 1;
	"RCL" =>
		ri := int arg;
		if(ri >= 0 && ri < len regs){
			if(stack_lift) push_stack(regs[ri]);
			else rx = regs[ri];
			stack_lift = 1;
		}
	"FIX" =>
		d := int arg; if(d < 0) d = 0; if(d > 9) d = 9;
		fmt_mode = FMT_FIX; fmt_dig = d;
	"SCI" =>
		d := int arg; if(d < 0) d = 0; if(d > 9) d = 9;
		fmt_mode = FMT_SCI; fmt_dig = d;
	"ENG" =>
		d := int arg; if(d < 0) d = 0; if(d > 9) d = 9;
		fmt_mode = FMT_ENG; fmt_dig = d;

	# Conditionals (HP-41 "do if true": return 1 to skip next step if FALSE)
	"X=0?" => if(!(rx == 0.0)) return 1;
	"X#0?" => if(!(rx != 0.0)) return 1;
	"X<0?" => if(!(rx < 0.0))  return 1;
	"X>0?" => if(!(rx > 0.0))  return 1;
	"X=Y?" => if(!(rx == ry))  return 1;
	"X<Y?" => if(!(rx < ry))   return 1;
	"X>Y?" => if(!(rx > ry))   return 1;
	"NUM" =>
		v := real arg;
		if(stack_lift) push_stack(v);
		else rx = v;
		stack_lift = 1;
	* =>
		msg_override = "NONEXISTENT";
	}
	return 0;
}

handle_digit(ch: int)
{
	if(!entering){
		if(stack_lift)
			push_stack(0.0);
		entering = 1;
		eex_mode = 0;
		if(ch == '.') entry_str = "0.";
		else { entry_str = ""; entry_str[0] = ch; }
		return;
	}
	if(ch == '.'){
		if(eex_mode) return;
		for(i := 0; i < len entry_str; i++)
			if(entry_str[i] == '.') return;
	}
	if(len entry_str < 15)
		entry_str[len entry_str] = ch;
}

# --- Program Memory & Execution ---

prog_append(op, arg: string)
{
	if(prog_len >= len prog){
		np := array[len prog * 2] of ref Step;
		np[0:] = prog;
		prog = np;
	}
	# Insert at pc (after current step)
	for(i := prog_len; i > pc; i--)
		prog[i] = prog[i - 1];
	prog[pc] = ref Step(op, arg);
	prog_len++;
	pc++;
}

prog_delete_at_pc()
{
	if(pc <= 0 || pc > prog_len)
		return;
	idx := pc - 1;
	for(i := idx; i < prog_len - 1; i++)
		prog[i] = prog[i + 1];
	prog_len--;
	pc--;
}

find_label(lbl: string): int
{
	ul := upper_str(lbl);
	for(i := 0; i < prog_len; i++){
		if(prog[i].op == "LBL" && upper_str(prog[i].arg) == ul)
			return i + 1;	# step right after LBL
	}
	return -1;
}

run_program(start_pc: int)
{
	commit_entry();
	cur_pc := start_pc;
	ret_stk := array[16] of int;
	ret_sp := 0;
	guard := 0;

	while(cur_pc >= 0 && cur_pc < prog_len && guard < 10000){
		guard++;
		st := prog[cur_pc];
		cur_pc++;

		if(st.op == "LBL")
			continue;
		if(st.op == "RTN"){
			if(ret_sp > 0){
				ret_sp--;
				cur_pc = ret_stk[ret_sp];
				continue;
			}
			break;
		}
		if(st.op == "STOP"){
			pc = cur_pc;
			return;
		}
		if(st.op == "GTO"){
			tgt := find_label(st.arg);
			if(tgt < 0){ msg_override = "NONEXISTENT"; break; }
			cur_pc = tgt;
			continue;
		}
		if(st.op == "XEQ"){
			tgt := find_label(st.arg);
			if(tgt >= 0){
				if(ret_sp < len ret_stk)
					ret_stk[ret_sp++] = cur_pc;
				cur_pc = tgt;
				continue;
			}
			exec_op(upper_str(st.arg), "");
			continue;
		}

		skip := exec_op(st.op, st.arg);
		if(msg_override != "")
			break;
		if(skip && cur_pc < prog_len)
			cur_pc++;
	}
	pc = cur_pc;
	if(pc > prog_len) pc = prog_len;
}

upper_str(s: string): string
{
	out := "";
	for(i := 0; i < len s; i++){
		c := s[i];
		if(c >= 'a' && c <= 'z')
			c = c - 'a' + 'A';
		out[i] = c;
	}
	return out;
}

# --- Number Formatting ---

format_num(v: real): string
{
	if(fmt_mode == FMT_SCI)
		return sys->sprint("%.*e", fmt_dig, v);
	if(fmt_mode == FMT_ENG){
		if(v == 0.0)
			return sys->sprint("%.*f", fmt_dig, 0.0);
		sgn := "";
		av := v;
		if(av < 0.0){ sgn = "-"; av = -av; }
		exp := int math->floor(math->log10(av));
		e3 := (exp / 3) * 3;
		if(exp < 0 && exp % 3 != 0) e3 -= 3;
		mant := av / math->pow(10.0, real e3);
		return sys->sprint("%s%.*fE%d", sgn, fmt_dig, mant, e3);
	}
	# FIX mode: fall back to scientific for very huge/tiny numbers
	av := math->fabs(v);
	if(av != 0.0 && (av >= 1e10 || av < 1e-5))
		return sys->sprint("%.*e", fmt_dig, v);
	return sys->sprint("%.*f", fmt_dig, v);
}

lcd_text(): string
{
	if(msg_override != "")
		return msg_override;
	if(prm_mode != PRM_NONE){
		case prm_mode {
		PRM_STO =>
			op_s := "STO ";
			if(sto_arith != 0) op_s = sys->sprint("STO%c ", sto_arith);
			return op_s + prm_buf + "_";
		PRM_RCL => return "RCL " + prm_buf + "_";
		PRM_FIX => return "FIX _";
		PRM_SCI => return "SCI _";
		PRM_ENG => return "ENG _";
		PRM_XEQ => return "XEQ " + prm_buf + "_";
		PRM_LBL => return "LBL " + prm_buf + "_";
		PRM_GTO => return "GTO " + prm_buf + "_";
		}
	}
	if(prgm_mode){
		if(pc <= 0)
			return sys->sprint("00 REG %d", prog_len);
		st := prog[pc - 1];
		if(st.arg != "")
			return sys->sprint("%02d %s %s", pc, st.op, st.arg);
		return sys->sprint("%02d %s", pc, st.op);
	}
	if(entering)
		return entry_str + "_";
	return format_num(rx);
}

# --- Rendering ---

redraw(win: ref Window)
{
	if(win.image == nil)
		return;
	wr := win.image.r;
	w := wr.dx();
	h := wr.dy();
	if(w < 260 || h < 420)
		return;

	if(bufimg == nil || bufw != w || bufh != h){
		bufimg = display.newimage(Rect((0, 0), (w, h)), win.image.chans, 0, Draw->Black);
		if(bufimg == nil)
			return;
		bufw = w;
		bufh = h;
	}

	# Charcoal calculator body
	bufimg.draw(Rect((0, 0), (w, h)), c_body, nil, (0, 0));

	# Brand header strip
	bufimg.text((16, 10), c_stktxt, (0, 0), f_uibd, "HEWLETT-PACKARD");
	m_lbl := "HP-41CV";
	mw := f_uibd.width(m_lbl);
	bufimg.text((w - mw - 16, 10), c_gold, (0, 0), f_uibd, m_lbl);

	# Recessed LCD bezel
	lcd_r := Rect((14, 34), (w - 14, 104));
	bufimg.draw(lcd_r, c_bezel, nil, (0, 0));
	in_r := Rect((18, 38), (w - 18, 100));
	bufimg.draw(in_r, c_lcdbg, nil, (0, 0));

	# Main LCD text (right-aligned for numbers, left-aligned for PRGM/prompts)
	lt := lcd_text();
	if(prgm_mode || prm_mode != PRM_NONE || msg_override != ""){
		bufimg.text((in_r.min.x + 10, in_r.min.y + 10), c_lcdink, (0, 0), f_lcd, lt);
	} else {
		tw := f_lcd.width(lt);
		tx := in_r.max.x - 10 - tw;
		if(tx < in_r.min.x + 8) tx = in_r.min.x + 8;
		bufimg.text((tx, in_r.min.y + 10), c_lcdink, (0, 0), f_lcd, lt);
	}

	# LCD annunciator strip at bottom of LCD
	ay := in_r.max.y - f_sm.height - 4;
	ax := in_r.min.x + 10;
	if(shifted) bufimg.text((ax, ay), c_lcdink, (0, 0), f_sm, "SHIFT");
	ax += 48;
	if(ang_mode == ANG_RAD) bufimg.text((ax, ay), c_lcdink, (0, 0), f_sm, "RAD");
	else if(ang_mode == ANG_GRAD) bufimg.text((ax, ay), c_lcdink, (0, 0), f_sm, "GRAD");
	else bufimg.text((ax, ay), c_lcddim, (0, 0), f_sm, "DEG");
	ax += 44;
	if(prgm_mode) bufimg.text((ax, ay), c_lcdink, (0, 0), f_sm, "PRGM");
	ax += 48;
	fmts := "FIX";
	if(fmt_mode == FMT_SCI) fmts = "SCI";
	else if(fmt_mode == FMT_ENG) fmts = "ENG";
	bufimg.text((ax, ay), c_lcddim, (0, 0), f_sm, sys->sprint("%s %d", fmts, fmt_dig));

	# Live RPN Stack preview strip (T, Z, Y, LASTX)
	stk_r := Rect((14, 110), (w - 14, 152));
	bufimg.draw(stk_r, c_stkbg, nil, (0, 0));
	bufimg.border(stk_r, 1, c_keybdr, (0, 0));
	s1 := sys->sprint("T: %s   Z: %s", format_num(rt), format_num(rz));
	s2 := sys->sprint("Y: %s   L: %s", format_num(ry), format_num(rlastx));
	bufimg.text((22, 115), c_stkmut, (0, 0), f_sm, s1);
	bufimg.text((22, 132), c_stktxt, (0, 0), f_sm, s2);

	# Keypad grid (8 rows x 5 cols)
	kp_top := 164;
	kp_bot := h - 14;
	kp_h := kp_bot - kp_top;
	kp_w := w - 28;
	row_h := kp_h / 8;
	col_w := kp_w / 5;
	xgap := 6;
	ygap := 4;
	lbl_h := 13;	# gold shifted label band above each key

	for(i := 0; i < len keys; i++){
		kd := keys[i];
		kx := 14 + kd.col * col_w + xgap / 2;
		ky := kp_top + kd.row * row_h;
		kw := kd.span * col_w - xgap;
		kh := row_h - lbl_h - ygap;
		if(kh < 20) kh = 20;

		# Gold shifted label above key
		if(kd.slabel != ""){
			sw := f_gold.width(kd.slabel);
			bufimg.text((kx + (kw - sw) / 2, ky + 1), c_gold, (0, 0), f_gold, kd.slabel);
		}

		kr := Rect((kx, ky + lbl_h), (kx + kw, ky + lbl_h + kh));
		kd.r = kr;

		bg := c_key;
		fg := c_keytxt;
		case kd.style {
		1 => bg = c_gold; fg = c_bezel;
		2 => bg = c_enter;
		3 => bg = c_keytop;
		4 => bg = c_darkkey;
		}
		bufimg.draw(kr, bg, nil, (0, 0));
		# Subtle top bevel
		bufimg.draw(Rect((kr.min.x + 1, kr.min.y + 1), (kr.max.x - 1, kr.min.y + 3)), c_keytop, nil, (0, 0));
		bufimg.border(kr, 1, c_keybdr, (0, 0));

		lw := f_key.width(kd.label);
		bufimg.text((kx + (kw - lw) / 2, kr.min.y + (kh - f_key.height) / 2), fg, (0, 0), f_key, kd.label);
	}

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
	for(i := 0; i < len keys; i++){
		if(in_rect(local, keys[i].r)){
			dispatch_keydef(keys[i]);
			redraw(win);
			return;
		}
	}
}

dispatch_keydef(kd: ref KeyDef)
{
	op := kd.op;
	if(shifted && kd.sop != ""){
		op = kd.sop;
		shifted = 0;
	}
	dispatch_op(op);
}

dispatch_op(op: string)
{
	# Handle active prompt inputs first
	if(prm_mode != PRM_NONE){
		if(op == "BSP"){
			if(len prm_buf > 0) prm_buf = prm_buf[0:len prm_buf - 1];
			else prm_mode = PRM_NONE;
			return;
		}
		if(prm_mode == PRM_STO && len prm_buf == 0 && (op == "+" || op == "-" || op == "*" || op == "/")){
			sto_arith = op[0];
			return;
		}
		if(len op == 1 && op[0] >= '0' && op[0] <= '9'){
			prm_buf += op;
			if(prm_mode == PRM_FIX || prm_mode == PRM_SCI || prm_mode == PRM_ENG){
				m := prm_mode; b := prm_buf;
				prm_mode = PRM_NONE; prm_buf = "";
				if(m == PRM_FIX) exec_op("FIX", b);
				else if(m == PRM_SCI) exec_op("SCI", b);
				else exec_op("ENG", b);
				return;
			}
			if((prm_mode == PRM_STO || prm_mode == PRM_RCL) && len prm_buf == 2){
				m := prm_mode; b := prm_buf; sa := sto_arith;
				prm_mode = PRM_NONE; prm_buf = ""; sto_arith = 0;
				sop := "RCL";
				if(m == PRM_STO){
					sop = "STO";
					if(sa != 0) sop = sys->sprint("STO%c", sa);
				}
				if(prgm_mode) prog_append(sop, b);
				else exec_op(sop, b);
				return;
			}
			return;
		}
		if(op == "ENTER"){
			finish_alpha_prompt();
			return;
		}
		return;
	}

	if(op == "SHIFT"){
		shifted = !shifted;
		return;
	}
	if(op == "PRGM"){
		commit_entry();
		prgm_mode = !prgm_mode;
		return;
	}
	if(op == "CLPRG"){
		prog_len = 0;
		pc = 0;
		msg_override = "PRGM CLEARED";
		return;
	}
	if(op == "SST"){
		if(prgm_mode){
			if(pc < prog_len) pc++;
		} else if(pc < prog_len){
			st := prog[pc];
			pc++;
			if(st.op != "LBL" && st.op != "RTN" && st.op != "STOP")
				exec_op(st.op, st.arg);
		}
		return;
	}
	if(op == "BST"){
		if(pc > 0) pc--;
		return;
	}
	if(op == "R/S"){
		if(prgm_mode){
			prog_append("STOP", "");
		} else {
			run_program(pc);
		}
		return;
	}

	# Prompts
	if(op == "STO"){ prm_mode = PRM_STO; prm_buf = ""; sto_arith = 0; return; }
	if(op == "RCL"){ prm_mode = PRM_RCL; prm_buf = ""; return; }
	if(op == "FIX"){ prm_mode = PRM_FIX; prm_buf = ""; return; }
	if(op == "SCI"){ prm_mode = PRM_SCI; prm_buf = ""; return; }
	if(op == "ENG"){ prm_mode = PRM_ENG; prm_buf = ""; return; }
	if(op == "XEQ"){ prm_mode = PRM_XEQ; prm_buf = ""; return; }
	if(op == "LBL"){ prm_mode = PRM_LBL; prm_buf = ""; return; }
	if(op == "GTO"){ prm_mode = PRM_GTO; prm_buf = ""; return; }

	if(prgm_mode){
		if(op == "BSP"){
			prog_delete_at_pc();
			return;
		}
		if(op == "RTN"){
			prog_append("RTN", "");
			return;
		}
		prog_append(op, "");
		return;
	}

	exec_op(op, "");
}

finish_alpha_prompt()
{
	m := prm_mode;
	b := upper_str(prm_buf);
	prm_mode = PRM_NONE;
	prm_buf = "";
	if(b == "")
		return;

	if(m == PRM_LBL){
		prog_append("LBL", b);
		return;
	}
	if(m == PRM_GTO){
		if(prgm_mode){
			prog_append("GTO", b);
		} else {
			tgt := find_label(b);
			if(tgt >= 0) pc = tgt;
			else msg_override = "NONEXISTENT";
		}
		return;
	}
	if(m == PRM_XEQ){
		if(prgm_mode){
			prog_append("XEQ", b);
			return;
		}
		tgt := find_label(b);
		if(tgt >= 0){
			run_program(tgt);
		} else {
			exec_op(b, "");
		}
	}
}

handle_key(win: ref Window, k: int)
{
	if(k == 17){	# Ctrl+Q
		win.wmctl("exit");
		exit;
	}

	# Alpha prompt typing (XEQ / LBL / GTO)
	if(prm_mode == PRM_XEQ || prm_mode == PRM_LBL || prm_mode == PRM_GTO){
		if(k == Keyboard->Esc){
			prm_mode = PRM_NONE; prm_buf = "";
			redraw(win); return;
		}
		if(k == '\n' || k == '\r'){
			finish_alpha_prompt();
			redraw(win); return;
		}
		if(k == 8 || k == 127){
			if(len prm_buf > 0) prm_buf = prm_buf[0:len prm_buf - 1];
			else prm_mode = PRM_NONE;
			redraw(win); return;
		}
		if(k >= 32 && k < 127 && len prm_buf < 10){
			prm_buf[len prm_buf] = k;
			redraw(win);
		}
		return;
	}

	if(k == Keyboard->Esc){
		prm_mode = PRM_NONE; prm_buf = ""; shifted = 0; msg_override = "";
		redraw(win); return;
	}

	if(k >= '0' && k <= '9'){
		s := ""; s[0] = k;
		dispatch_op(s); redraw(win); return;
	}
	case k {
	'.' => dispatch_op(".");
	'+' => dispatch_op("+");
	'-' => dispatch_op("-");
	'*' => dispatch_op("*");
	'/' => dispatch_op("/");
	'\n' or '\r' => dispatch_op("ENTER");
	8 or 127 => dispatch_op("BSP");
	'c' or 'C' => dispatch_op("CLX");
	'n' or 'N' => dispatch_op("CHS");
	'e' or 'E' => dispatch_op("EEX");
	's' or 'S' => dispatch_op("STO");
	'r' or 'R' => dispatch_op("RCL");
	'w' or 'W' => dispatch_op("X<>Y");
	'd' or 'D' => dispatch_op("RDN");
	'p' or 'P' => dispatch_op("PI");
	'g' or 'G' => dispatch_op("SHIFT");
	'x' or 'X' => dispatch_op("XEQ");
	'q' or 'Q' =>
		win.wmctl("exit");
		exit;
	}
	redraw(win);
}

# --- CLI Self-Test (-t) ---

assert_near(label: string, got, want, tol: real)
{
	if(math->fabs(got - want) > tol){
		sys->fprint(sys->fildes(2), "FAIL %s: got %g, want %g\n", label, got, want);
		raise "fail:test";
	}
}

run_selftest()
{
	# 1. RPN arithmetic: (3 + 4) * 5 = 35
	exec_op("3", ""); exec_op("ENTER", "");
	exec_op("4", ""); exec_op("+", "");
	exec_op("5", ""); exec_op("*", "");
	assert_near("RPN (3+4)*5", rx, 35.0, 1e-9);
	assert_near("LASTX", rlastx, 5.0, 1e-9);

	# 2. Trig in DEG and RAD
	exec_op("DEG", "");
	exec_op("3", ""); exec_op("0", ""); exec_op("SIN", "");
	assert_near("SIN(30 deg)", rx, 0.5, 1e-9);
	exec_op("RAD", "");
	exec_op("PI", ""); exec_op("COS", "");
	assert_near("COS(pi)", rx, -1.0, 1e-9);

	# 3. Registers STO / STO+ / RCL
	exec_op("CLST", "");
	exec_op("4", ""); exec_op("2", ""); exec_op("STO", "01");
	exec_op("8", ""); exec_op("STO+", "01");
	exec_op("RCL", "01");
	assert_near("R01 = 50", rx, 50.0, 1e-9);

	# 4. Stats: 10, 20, 30 -> MEAN=20, SDEV=10
	exec_op("CLSIGMA", "");
	exec_op("1", ""); exec_op("0", ""); exec_op("SIGMA+", "");
	exec_op("2", ""); exec_op("0", ""); exec_op("SIGMA+", "");
	exec_op("3", ""); exec_op("0", ""); exec_op("SIGMA+", "");
	exec_op("MEAN", "");
	assert_near("MEAN(10,20,30)", rx, 20.0, 1e-9);
	exec_op("SDEV", "");
	assert_near("SDEV(10,20,30)", rx, 10.0, 1e-9);

	# 5. Built-in PRGM execution: LBL C (Circle Area = pi * r^2) with r = 5
	exec_op("CLST", "");
	exec_op("5", "");
	run_program(find_label("C"));
	assert_near("PRGM LBL C (r=5)", rx, Math->Pi * 25.0, 1e-9);

	# 6. Built-in PRGM execution: LBL H (Hypotenuse 3, 4 -> 5)
	exec_op("CLST", "");
	exec_op("3", ""); exec_op("ENTER", ""); exec_op("4", "");
	run_program(find_label("H"));
	assert_near("PRGM LBL H (3,4)", rx, 5.0, 1e-9);

	sys->print("wm/hp41cv -t: OK (RPN stack, LASTX, trig, R00-R99 registers, stats, and PRGM execution verified)\n");
}
