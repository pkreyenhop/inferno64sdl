implement HP12C;

#
# wm/hp12c — Native Limbo HP-12C Financial RPN Calculator for Inferno
#   - Iconic horizontal Voyager brushed-gold & charcoal industrial layout (10x4 keypad + tall ENTER)
#   - Dual shifts: gold 'f' (above keys) and blue 'g' (below keys)
#   - Full Time Value of Money (TVM): n, i, PV, PMT, FV, 12x, 12/, BEG/END, AMORT
#   - Cash Flows: CF0, CFj, Nj, NPV, IRR; Depreciation: SL, SOYD, DB
#   - Percentages (%, Δ%, %T), Dates (ΔDYS, DATE, M.DY/D.MY), Stats (Σ+, Σ-, x̄, s)
#   - Exact 4-level RPN stack (X, Y, Z, T) + LASTX + 20 storage registers
#   - -t CLI self-test verifying mortgage TVM, IRR/NPV, percentages, and leap-year ΔDYS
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

HP12C: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

# Shift states
SH_NONE, SH_F, SH_G: con iota;

# Prompt modes
PRM_NONE, PRM_STO, PRM_RCL: con iota;

# Classic HP-12C Voyager palette
C_GOLDTOP:  con int 16rc8ab6eff;	# brushed champagne-gold top bezel
C_GOLDBDR:  con int 16r8c7442ff;
C_BODY:     con int 16r1e1e22ff;	# matte black/charcoal Voyager deck
C_BEZEL:    con int 16r121215ff;
C_LCDBG:    con int 16rc7d2bcff;	# reflective green-gray LCD
C_LCDINK:   con int 16r182014ff;
C_LCDDIM:   con int 16r64705cff;
C_STKBG:    con int 16r28251eff;
C_STKTXT:   con int 16re4dcc6ff;
C_STKMUT:   con int 16ra89b7eff;
C_KEY:      con int 16r323238ff;
C_KEYTOP:   con int 16r42424aff;
C_KEYBDR:   con int 16r101014ff;
C_KEYTXT:   con int 16rfafafaff;
C_FKEY:     con int 16rf59e0bff;	# gold 'f' key
C_GKEY:     con int 16r38bdf8ff;	# blue 'g' key
C_FLBL:     con int 16rfbbf24ff;	# gold f-shift legend
C_GLBL:     con int 16r38bdf8ff;	# blue g-shift legend
C_ENTER:    con int 16r3a3a42ff;

# Key descriptor on 10-col x 4-row horizontal Voyager matrix
KeyDef: adt {
	row: int;
	col: int;
	rowspan: int;		# 1 normally, 2 for ENTER
	label: string;		# white primary legend
	flabel: string;		# gold f-shift legend (above key)
	glabel: string;		# blue g-shift legend (bottom of key)
	op: string;
	fop: string;
	gop: string;
	style: int;		# 0=std, 1=f-gold, 2=g-blue, 3=enter, 4=num
	r: Rect;
};

# Globals
display: ref Display;
f_lcd, f_uibd, f_ui, f_sm, f_key, f_leg: ref Font;

c_goldtop, c_goldbdr, c_body, c_bezel, c_lcdbg, c_lcdink, c_lcddim: ref Image;
c_stkbg, c_stktxt, c_stkmut, c_key, c_keytop, c_keybdr, c_keytxt: ref Image;
c_fkey, c_gkey, c_flbl, c_glbl, c_enter: ref Image;

bufimg: ref Image;
bufw := 0;
bufh := 0;

# RPN Stack
rx := 0.0;
ry := 0.0;
rz := 0.0;
rt := 0.0;
rlastx := 0.0;

# Financial TVM registers
fn_n := 0.0;
fn_i := 0.0;
fn_pv := 0.0;
fn_pmt := 0.0;
fn_fv := 0.0;
beg_mode := 0;		# 0=END, 1=BEGIN
dmy_mode := 0;		# 0=M.DY, 1=D.MY
last_was_tvm := 0;	# authentic HP-12C: pressing TVM key after TVM key solves!

# Cash flows (CF0 + up to 24 CFj with Nj repeat counts)
cf_vals: array of real;
cf_cnts: array of int;
cf_len := 0;		# 0 = none; index 0 is CF0, 1..cf_len-1 are CFj

# General storage registers R0..R19 + stats (R1..R6 convention)
regs: array of real;
stat_n := 0.0;
stat_sx := 0.0;
stat_sx2 := 0.0;
stat_sy := 0.0;
stat_sy2 := 0.0;
stat_sxy := 0.0;

# Entry & UI state
entering := 0;
entry_str := "";
stack_lift := 1;
eex_mode := 0;
shift := SH_NONE;
fix_dig := 2;
prm_mode := PRM_NONE;
sto_arith := 0;
msg_override := "";

keys: array of ref KeyDef;

init(ctxt: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	sys->pctl(Sys->NEWPGRP, nil);
	math = load Math Math->PATH;
	if(math == nil){
		sys->fprint(sys->fildes(2), "hp12c: cannot load math\n");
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
		sys->fprint(sys->fildes(2), "hp12c: cannot load draw/wmclient\n");
		raise "fail:load";
	}
	wmclient->init();
	if(ctxt == nil)
		ctxt = wmclient->makedrawcontext();
	if(ctxt == nil){
		sys->fprint(sys->fildes(2), "hp12c: no draw context\n");
		raise "fail:nodraw";
	}
	display = ctxt.display;
	init_resources();
	init_keys();

	win := wmclient->window(ctxt, "HP-12C", Wmclient->Appl);
	sz := win.displayr.size();
	ww := 700;
	wh := 390;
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
	regs = array[20] of real;
	for(i := 0; i < 20; i++) regs[i] = 0.0;
	cf_vals = array[32] of real;
	cf_cnts = array[32] of int;
	for(i = 0; i < 32; i++){ cf_vals[i] = 0.0; cf_cnts[i] = 1; }
	cf_len = 0;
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
	f_leg = Font.open(display, "/fonts/vera/verabd/verabd.10.font");
	if(f_leg == nil) f_leg = f_sm;

	c_goldtop = display.color(C_GOLDTOP);
	c_goldbdr = display.color(C_GOLDBDR);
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
	c_fkey    = display.color(C_FKEY);
	c_gkey    = display.color(C_GKEY);
	c_flbl    = display.color(C_FLBL);
	c_glbl    = display.color(C_GLBL);
	c_enter   = display.color(C_ENTER);
}

init_keys()
{
	# Authentic 10-column x 4-row HP-12C Voyager keypad!
	z := Rect((0, 0), (0, 0));
	keys = array[] of {
		# Row 0: n, i, PV, PMT, FV, CHS, 7, 8, 9, /
		ref KeyDef(0, 0, 1, "n",    "AMORT", "12x",   "N",     "AMORT", "12X",   0, z),
		ref KeyDef(0, 1, 1, "i",    "INT",   "12/",   "I",     "SINT",  "12/",   0, z),
		ref KeyDef(0, 2, 1, "PV",   "NPV",   "CF0",   "PV",    "NPV",   "CF0",   0, z),
		ref KeyDef(0, 3, 1, "PMT",  "RND",   "CFj",   "PMT",   "RND",   "CFJ",   0, z),
		ref KeyDef(0, 4, 1, "FV",   "IRR",   "Nj",    "FV",    "IRR",   "NJ",    0, z),
		ref KeyDef(0, 5, 1, "CHS",  "",      "DATE",  "CHS",   "",      "DATE",  0, z),
		ref KeyDef(0, 6, 1, "7",    "FIX 7", "BEG",   "7",     "FIX7",  "BEG",   4, z),
		ref KeyDef(0, 7, 1, "8",    "FIX 8", "END",   "8",     "FIX8",  "END",   4, z),
		ref KeyDef(0, 8, 1, "9",    "FIX 9", "MEM",   "9",     "FIX9",  "MEM",   4, z),
		ref KeyDef(0, 9, 1, "/",    "",      "",      "/",     "",      "",      0, z),

		# Row 1: y^x, 1/x, %T, Δ%, %, EEX, 4, 5, 6, x
		ref KeyDef(1, 0, 1, "y^x",  "SL",    "SQRT",  "Y^X",   "SL",    "SQRT",  0, z),
		ref KeyDef(1, 1, 1, "1/x",  "SOYD",  "e^x",   "1/X",   "SOYD",  "E^X",   0, z),
		ref KeyDef(1, 2, 1, "%T",   "DB",    "LN",    "%T",    "DB",    "LN",    0, z),
		ref KeyDef(1, 3, 1, "D%",   "",      "FRAC",  "D%",    "",      "FRAC",  0, z),
		ref KeyDef(1, 4, 1, "%",    "",      "INTG",  "%",     "",      "INTG",  0, z),
		ref KeyDef(1, 5, 1, "EEX",  "",      "DDYS",  "EEX",   "",      "DDYS",  0, z),
		ref KeyDef(1, 6, 1, "4",    "FIX 4", "D.MY",  "4",     "FIX4",  "DMY",   4, z),
		ref KeyDef(1, 7, 1, "5",    "FIX 5", "M.DY",  "5",     "FIX5",  "MDY",   4, z),
		ref KeyDef(1, 8, 1, "6",    "FIX 6", "x<>y",  "6",     "FIX6",  "X<>Y",  4, z),
		ref KeyDef(1, 9, 1, "x",    "",      "",      "*",     "",      "",      0, z),

		# Row 2: R/S(CLST), SST(CLCF), R↓, x<>y, CLx, ENTER(rowspan 2!), 1, 2, 3, -
		ref KeyDef(2, 0, 1, "CLST", "CLSIG", "CF?",   "CLST",  "CLSIG", "CF?",   0, z),
		ref KeyDef(2, 1, 1, "CLCF", "REG",   "n!",    "CLCF",  "CLREG", "FACT",  0, z),
		ref KeyDef(2, 2, 1, "Rdn",  "FIN",   "Rup",   "RDN",   "CLFIN", "RUP",   0, z),
		ref KeyDef(2, 3, 1, "x<>y", "ALL",   "PI",    "X<>Y",  "CLALL", "PI",    0, z),
		ref KeyDef(2, 4, 1, "CLx",  "FIX 2", "BSP",   "CLX",   "FIX2",  "BSP",   0, z),
		ref KeyDef(2, 5, 2, "ENTER","PREFIX","LSTx",  "ENTER", "",      "LASTX", 3, z),
		ref KeyDef(2, 6, 1, "1",    "FIX 1", "x-bar", "1",     "FIX1",  "MEAN",  4, z),
		ref KeyDef(2, 7, 1, "2",    "FIX 2", "y-bar", "2",     "FIX2",  "YMEAN", 4, z),
		ref KeyDef(2, 8, 1, "3",    "FIX 3", "n!",    "3",     "FIX3",  "FACT",  4, z),
		ref KeyDef(2, 9, 1, "-",    "",      "",      "-",     "",      "",      0, z),

		# Row 3: ON(AC), f, g, STO, RCL, (ENTER spans col 5), 0, ., Σ+, +
		ref KeyDef(3, 0, 1, "AC",   "",      "",      "CLALL", "",      "",      0, z),
		ref KeyDef(3, 1, 1, "f",    "",      "",      "SH_F",  "SH_F",  "SH_F",  1, z),
		ref KeyDef(3, 2, 1, "g",    "",      "",      "SH_G",  "SH_G",  "SH_G",  2, z),
		ref KeyDef(3, 3, 1, "STO",  "",      "",      "STO",   "",      "",      0, z),
		ref KeyDef(3, 4, 1, "RCL",  "",      "",      "RCL",   "",      "",      0, z),
		ref KeyDef(3, 6, 1, "0",    "FIX 0", "x-bar", "0",     "FIX0",  "MEAN",  4, z),
		ref KeyDef(3, 7, 1, ".",    "",      "s",     ".",     "",      "SDEV",  4, z),
		ref KeyDef(3, 8, 1, "S+",   "",      "S-",    "SIGMA+","",      "SIGMA-",0, z),
		ref KeyDef(3, 9, 1, "+",    "",      "",      "+",     "",      "",      0, z),
	};
}

# --- RPN Stack Helpers ---

push_stack(v: real)
{
	rt = rz;
	rz = ry;
	ry = rx;
	rx = v;
}

drop_stack(v: real)
{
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
	if(entry_str == "" || entry_str == "-" || entry_str == ".")
		rx = 0.0;
	else
		rx = real entry_str;
	entry_str = "";
	stack_lift = 1;
}

# --- TVM (Time Value of Money) Solver ---

tvm_eval(n, i_pct, pv, pmt, fv: real, beg: int): real
{
	r := i_pct / 100.0;
	s := 0.0;
	if(beg) s = 1.0;
	if(math->fabs(r) < 1e-12)
		return pv + pmt * n + fv;
	p := math->pow(1.0 + r, -n);
	return pv + pmt * ((1.0 - p) / r) * (1.0 + r * s) + fv * p;
}

solve_tvm(which: string)
{
	s := 0.0;
	if(beg_mode) s = 1.0;
	r := fn_i / 100.0;

	case which {
	"PV" =>
		if(math->fabs(r) < 1e-12){
			fn_pv = -(fn_pmt * fn_n + fn_fv);
		} else {
			p := math->pow(1.0 + r, -fn_n);
			fn_pv = -(fn_pmt * ((1.0 - p) / r) * (1.0 + r * s) + fn_fv * p);
		}
		rx = fn_pv;
	"FV" =>
		if(math->fabs(r) < 1e-12){
			fn_fv = -(fn_pv + fn_pmt * fn_n);
		} else {
			q := math->pow(1.0 + r, fn_n);
			fn_fv = -(fn_pv * q + fn_pmt * ((q - 1.0) / r) * (1.0 + r * s));
		}
		rx = fn_fv;
	"PMT" =>
		if(fn_n == 0.0){ msg_override = "Error 5"; return; }
		if(math->fabs(r) < 1e-12){
			fn_pmt = -(fn_pv + fn_fv) / fn_n;
		} else {
			p := math->pow(1.0 + r, -fn_n);
			denom := ((1.0 - p) / r) * (1.0 + r * s);
			if(math->fabs(denom) < 1e-15){ msg_override = "Error 5"; return; }
			fn_pmt = -(fn_pv + fn_fv * p) / denom;
		}
		rx = fn_pmt;
	"N" =>
		if(math->fabs(r) < 1e-12){
			if(fn_pmt == 0.0){ msg_override = "Error 5"; return; }
			fn_n = -(fn_pv + fn_fv) / fn_pmt;
		} else {
			c := fn_pmt * (1.0 + r * s) / r;
			num := c - fn_fv;
			den := fn_pv + c;
			if(den == 0.0 || num / den <= 0.0){ msg_override = "Error 5"; return; }
			fn_n = math->log(num / den) / math->log(1.0 + r);
		}
		rx = fn_n;
	"I" =>
		if(fn_n <= 0.0){ msg_override = "Error 5"; return; }
		# Newton-Raphson with fallback bisection on i in (-99%, 1000%)
		x := 1.0;
		ok := 0;
		for(iter := 0; iter < 80; iter++){
			f0 := tvm_eval(fn_n, x, fn_pv, fn_pmt, fn_fv, beg_mode);
			if(math->fabs(f0) < 1e-9){ ok = 1; break; }
			dx := 1e-5;
			f1 := tvm_eval(fn_n, x + dx, fn_pv, fn_pmt, fn_fv, beg_mode);
			df := (f1 - f0) / dx;
			if(math->fabs(df) < 1e-15) break;
			step := f0 / df;
			if(step > 20.0) step = 20.0;
			if(step < -20.0) step = -20.0;
			x -= step;
			if(x <= -99.0) x = -98.0;
		}
		if(!ok){
			lo := -95.0; hi := 500.0;
			flo := tvm_eval(fn_n, lo, fn_pv, fn_pmt, fn_fv, beg_mode);
			for(bi := 0; bi < 100; bi++){
				mid := (lo + hi) * 0.5;
				fm := tvm_eval(fn_n, mid, fn_pv, fn_pmt, fn_fv, beg_mode);
				if(math->fabs(fm) < 1e-9){ x = mid; ok = 1; break; }
				if((flo < 0.0) == (fm < 0.0)){ lo = mid; flo = fm; }
				else hi = mid;
				x = mid;
			}
			if(math->fabs(tvm_eval(fn_n, x, fn_pv, fn_pmt, fn_fv, beg_mode)) < 1e-4)
				ok = 1;
		}
		if(!ok){ msg_override = "Error 5"; return; }
		fn_i = x;
		rx = fn_i;
	}
	stack_lift = 1;
}

# --- Cash Flows (NPV / IRR) ---

calc_npv(rate_pct: real): real
{
	if(cf_len <= 0)
		return 0.0;
	r := rate_pct / 100.0;
	total := cf_vals[0];
	t := 0;
	for(j := 1; j < cf_len; j++){
		v := cf_vals[j];
		cnt := cf_cnts[j];
		for(k := 0; k < cnt; k++){
			t++;
			total += v / math->pow(1.0 + r, real t);
		}
	}
	return total;
}

calc_irr(): (real, string)
{
	if(cf_len < 2)
		return (0.0, "Error 5");
	x := 10.0;
	for(iter := 0; iter < 100; iter++){
		f0 := calc_npv(x);
		if(math->fabs(f0) < 1e-8)
			return (x, nil);
		dx := 1e-5;
		f1 := calc_npv(x + dx);
		df := (f1 - f0) / dx;
		if(math->fabs(df) < 1e-15)
			break;
		step := f0 / df;
		if(step > 25.0) step = 25.0;
		if(step < -25.0) step = -25.0;
		x -= step;
		if(x <= -99.0) x = -98.0;
	}
	if(math->fabs(calc_npv(x)) < 1e-3)
		return (x, nil);
	return (0.0, "Error 7");
}

# --- Date Math (Gregorian Julian Day Number) ---

parse_hp_date(v: real): (int, int, int)
{
	# M.DY: MM.DDYYYY; D.MY: DD.MMYYYY
	iv := int math->floor(v);
	frac := int math->floor((v - real iv) * 1000000.0 + 0.5);
	p2 := frac / 10000;
	yr := frac % 10000;
	if(dmy_mode)
		return (yr, p2, iv);
	return (yr, iv, p2);
}

ymd_to_jdn(y, m, d: int): int
{
	a := (14 - m) / 12;
	yy := y + 4800 - a;
	mm := m + 12 * a - 3;
	return d + (153 * mm + 2) / 5 + 365 * yy + yy / 4 - yy / 100 + yy / 400 - 32045;
}

jdn_to_ymd(jdn: int): (int, int, int)
{
	a := jdn + 32044;
	b := (4 * a + 3) / 146097;
	c := a - (146097 * b) / 4;
	d := (4 * c + 3) / 1461;
	e := c - (1461 * d) / 4;
	m := (5 * e + 2) / 153;
	day := e - (153 * m + 2) / 5 + 1;
	mon := m + 3 - 12 * (m / 10);
	yr := 100 * b + d - 4800 + m / 10;
	return (yr, mon, day);
}

format_hp_date(y, m, d: int): real
{
	if(dmy_mode)
		return real d + real m / 100.0 + real y / 1000000.0;
	return real m + real d / 100.0 + real y / 1000000.0;
}

# --- Operation Execution ---

handle_digit(ch: int)
{
	last_was_tvm = 0;
	if(!entering){
		if(stack_lift) push_stack(0.0);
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
	if(len entry_str < 14)
		entry_str[len entry_str] = ch;
}

exec_op(op: string)
{
	msg_override = "";

	if(op == "SH_F"){
		if(shift == SH_F) shift = SH_NONE;
		else shift = SH_F;
		return;
	}
	if(op == "SH_G"){
		if(shift == SH_G) shift = SH_NONE;
		else shift = SH_G;
		return;
	}

	# Handle STO/RCL prompt
	if(prm_mode != PRM_NONE){
		if(prm_mode == PRM_STO && sto_arith == 0 && (op == "+" || op == "-" || op == "*" || op == "/")){
			sto_arith = op[0];
			return;
		}
		if(len op == 1 && op[0] >= '0' && op[0] <= '9'){
			ri := op[0] - '0';
			m := prm_mode; sa := sto_arith;
			prm_mode = PRM_NONE; sto_arith = 0;
			commit_entry();
			if(m == PRM_STO){
				case sa {
				'+' => regs[ri] += rx;
				'-' => regs[ri] -= rx;
				'*' => regs[ri] *= rx;
				'/' =>
					if(rx == 0.0){ msg_override = "Error 0"; return; }
					regs[ri] /= rx;
				*   => regs[ri] = rx;
				}
			} else {
				if(stack_lift) push_stack(regs[ri]);
				else rx = regs[ri];
			}
			stack_lift = 1;
			last_was_tvm = 0;
			return;
		}
		prm_mode = PRM_NONE;
		sto_arith = 0;
		return;
	}

	if(len op == 1 && ((op[0] >= '0' && op[0] <= '9') || op[0] == '.')){
		handle_digit(op[0]);
		return;
	}
	if(op == "EEX"){
		last_was_tvm = 0;
		if(!entering){
			if(stack_lift) push_stack(0.0);
			entering = 1; entry_str = "1e"; eex_mode = 1;
		} else if(!eex_mode){
			if(entry_str == "" || entry_str == "-") entry_str += "1";
			entry_str += "e"; eex_mode = 1;
		}
		return;
	}
	if(op == "CHS"){
		last_was_tvm = 0;
		if(entering){
			if(eex_mode){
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
				if(len entry_str > 0 && entry_str[0] == '-') entry_str = entry_str[1:];
				else entry_str = "-" + entry_str;
			}
			return;
		}
		rx = -rx;
		return;
	}
	if(op == "BSP"){
		if(entering && len entry_str > 0){
			if(entry_str[len entry_str - 1] == 'e') eex_mode = 0;
			entry_str = entry_str[0:len entry_str - 1];
			if(entry_str == ""){ entering = 0; rx = 0.0; stack_lift = 0; }
		} else {
			rx = 0.0; stack_lift = 0;
		}
		return;
	}

	was_ent := entering;
	commit_entry();

	# TVM keys: store if user entered/computed a value; solve if previous key was also TVM!
	if(op == "N" || op == "I" || op == "PV" || op == "PMT" || op == "FV"){
		if(last_was_tvm && !was_ent){
			solve_tvm(op);
		} else {
			case op {
			"N"   => fn_n = rx;
			"I"   => fn_i = rx;
			"PV"  => fn_pv = rx;
			"PMT" => fn_pmt = rx;
			"FV"  => fn_fv = rx;
			}
			stack_lift = 1;
		}
		last_was_tvm = 1;
		return;
	}

	if(op == "12X"){
		rx *= 12.0;
		fn_n = rx;
		stack_lift = 1;
		last_was_tvm = 1;
		return;
	}
	if(op == "12/"){
		rx /= 12.0;
		fn_i = rx;
		stack_lift = 1;
		last_was_tvm = 1;
		return;
	}

	last_was_tvm = 0;

	case op {
	"ENTER" =>
		push_stack(rx); stack_lift = 0;
	"CLX" =>
		rx = 0.0; stack_lift = 0;
	"CLST" =>
		rx = ry = rz = rt = 0.0; stack_lift = 0;
	"CLFIN" =>
		fn_n = fn_i = fn_pv = fn_pmt = fn_fv = 0.0;
		last_was_tvm = 1;
		msg_override = "FIN CLEARED";
	"CLREG" =>
		for(i := 0; i < len regs; i++) regs[i] = 0.0;
		fn_n = fn_i = fn_pv = fn_pmt = fn_fv = 0.0;
		stat_n = stat_sx = stat_sx2 = stat_sy = stat_sy2 = stat_sxy = 0.0;
		rx = ry = rz = rt = 0.0;
		cf_len = 0;
		msg_override = "REGS CLEARED";
	"CLALL" =>
		for(i := 0; i < len regs; i++) regs[i] = 0.0;
		fn_n = fn_i = fn_pv = fn_pmt = fn_fv = 0.0;
		stat_n = stat_sx = stat_sx2 = stat_sy = stat_sy2 = stat_sxy = 0.0;
		rx = ry = rz = rt = rlastx = 0.0;
		cf_len = 0;
		msg_override = "ALL CLEARED";
	"CLSIG" =>
		stat_n = stat_sx = stat_sx2 = stat_sy = stat_sy2 = stat_sxy = 0.0;
		msg_override = "SIGMA CLEARED";
	"CLCF" =>
		cf_len = 0;
		msg_override = "CF CLEARED";
	"X<>Y" =>
		t := rx; rx = ry; ry = t; stack_lift = 1;
	"RDN" =>
		t := rx; rx = ry; ry = rz; rz = rt; rt = t; stack_lift = 1;
	"RUP" =>
		t := rt; rt = rz; rz = ry; ry = rx; rx = t; stack_lift = 1;
	"LASTX" =>
		if(stack_lift) push_stack(rlastx);
		else rx = rlastx;
		stack_lift = 1;
	"PI" =>
		if(stack_lift) push_stack(Math->Pi);
		else rx = Math->Pi;
		stack_lift = 1;

	# Arithmetic
	"+" => rlastx = rx; drop_stack(ry + rx); stack_lift = 1;
	"-" => rlastx = rx; drop_stack(ry - rx); stack_lift = 1;
	"*" => rlastx = rx; drop_stack(ry * rx); stack_lift = 1;
	"/" =>
		if(rx == 0.0){ msg_override = "Error 0"; return; }
		rlastx = rx; drop_stack(ry / rx); stack_lift = 1;
	"Y^X" =>
		if(ry < 0.0 && real int rx != rx){ msg_override = "Error 0"; return; }
		rlastx = rx; drop_stack(math->pow(ry, rx)); stack_lift = 1;
	"1/X" =>
		if(rx == 0.0){ msg_override = "Error 0"; return; }
		rlastx = rx; rx = 1.0 / rx; stack_lift = 1;
	"SQRT" =>
		if(rx < 0.0){ msg_override = "Error 0"; return; }
		rlastx = rx; rx = math->sqrt(rx); stack_lift = 1;
	"E^X" =>
		rlastx = rx; rx = math->exp(rx); stack_lift = 1;
	"LN" =>
		if(rx <= 0.0){ msg_override = "Error 0"; return; }
		rlastx = rx; rx = math->log(rx); stack_lift = 1;
	"INTG" =>
		rlastx = rx; rx = real int rx; stack_lift = 1;
	"FRAC" =>
		rlastx = rx; rx = rx - real int rx; stack_lift = 1;
	"RND" =>
		p := math->pow(10.0, real fix_dig);
		rlastx = rx;
		if(rx >= 0.0) rx = math->floor(rx * p + 0.5) / p;
		else rx = -math->floor(-rx * p + 0.5) / p;
		stack_lift = 1;
	"FACT" =>
		k := int rx;
		if(rx < 0.0 || real k != rx || k > 170){ msg_override = "Error 0"; return; }
		f := 1.0;
		for(i := 2; i <= k; i++) f *= real i;
		rlastx = rx; rx = f; stack_lift = 1;

	# Percentages (HP-12C keeps base in Y!)
	"%" =>
		rlastx = rx; rx = ry * rx / 100.0; stack_lift = 1;
	"D%" =>
		if(ry == 0.0){ msg_override = "Error 0"; return; }
		rlastx = rx; rx = (rx - ry) / ry * 100.0; stack_lift = 1;
	"%T" =>
		if(ry == 0.0){ msg_override = "Error 0"; return; }
		rlastx = rx; rx = rx / ry * 100.0; stack_lift = 1;

	# Financial modes & functions
	"BEG" => beg_mode = 1;
	"END" => beg_mode = 0;
	"DMY" => dmy_mode = 1;
	"MDY" => dmy_mode = 0;
	"SINT" =>
		# Simple interest: 360-day in X, PV in Y, 365-day in Z
		i360 := -fn_pv * (fn_i / 100.0) * (fn_n / 360.0);
		i365 := -fn_pv * (fn_i / 100.0) * (fn_n / 365.0);
		push_stack(i365);
		push_stack(fn_pv);
		push_stack(i360);
		stack_lift = 1;
	"AMORT" =>
		np := int rx;
		if(np <= 0){ msg_override = "Error 5"; return; }
		r := fn_i / 100.0;
		bal := fn_pv;
		tot_int := 0.0;
		tot_prin := 0.0;
		for(k := 0; k < np; k++){
			ip := -bal * r;
			pp := fn_pmt - ip;
			tot_int += ip;
			tot_prin += pp;
			bal += pp;
		}
		fn_pv = bal;
		push_stack(real np);
		push_stack(tot_prin);
		push_stack(tot_int);
		stack_lift = 1;

	# Cash flows
	"CF0" =>
		cf_vals[0] = rx;
		cf_cnts[0] = 1;
		cf_len = 1;
		stack_lift = 1;
	"CFJ" =>
		if(cf_len == 0){ cf_vals[0] = 0.0; cf_cnts[0] = 1; cf_len = 1; }
		if(cf_len < len cf_vals){
			cf_vals[cf_len] = rx;
			cf_cnts[cf_len] = 1;
			cf_len++;
		}
		stack_lift = 1;
	"NJ" =>
		if(cf_len > 1){
			c := int rx;
			if(c < 1) c = 1;
			cf_cnts[cf_len - 1] = c;
		}
		stack_lift = 1;
	"CF?" =>
		msg_override = sys->sprint("CFs: %d", cf_len);
	"NPV" =>
		if(cf_len == 0){ msg_override = "Error 5"; return; }
		push_stack(calc_npv(fn_i));
		stack_lift = 1;
	"IRR" =>
		(ir, err) := calc_irr();
		if(err != nil){ msg_override = err; return; }
		fn_i = ir;
		push_stack(ir);
		stack_lift = 1;

	# Depreciation (uses PV=cost, FV=salvage, n=life, X=year, i=factor% for DB)
	"SL" =>
		yr := int rx;
		if(fn_n <= 0.0 || yr < 1 || real yr > fn_n){ msg_override = "Error 5"; return; }
		dep := (fn_pv - fn_fv) / fn_n;
		rem := fn_pv - fn_fv - dep * real yr;
		push_stack(rem);
		push_stack(dep);
		stack_lift = 1;
	"SOYD" =>
		yr := int rx;
		if(fn_n <= 0.0 || yr < 1 || real yr > fn_n){ msg_override = "Error 5"; return; }
		soyd := fn_n * (fn_n + 1.0) / 2.0;
		dep := (fn_pv - fn_fv) * (fn_n - real yr + 1.0) / soyd;
		push_stack(dep);
		stack_lift = 1;
	"DB" =>
		yr := int rx;
		if(fn_n <= 0.0 || yr < 1 || real yr > fn_n){ msg_override = "Error 5"; return; }
		rate := (fn_i / 100.0) / fn_n;
		bv := fn_pv;
		dep := 0.0;
		for(k := 1; k <= yr; k++){
			dep = bv * rate;
			if(bv - dep < fn_fv) dep = bv - fn_fv;
			if(dep < 0.0) dep = 0.0;
			bv -= dep;
		}
		push_stack(bv - fn_fv);
		push_stack(dep);
		stack_lift = 1;

	# Dates
	"DDYS" =>
		(y1, m1, d1) := parse_hp_date(ry);
		(y2, m2, d2) := parse_hp_date(rx);
		j1 := ymd_to_jdn(y1, m1, d1);
		j2 := ymd_to_jdn(y2, m2, d2);
		rlastx = rx;
		rx = real (j2 - j1);
		stack_lift = 1;
	"DATE" =>
		(y1, m1, d1) := parse_hp_date(ry);
		j := ymd_to_jdn(y1, m1, d1) + int rx;
		(y2, m2, d2) := jdn_to_ymd(j);
		rlastx = rx;
		rx = format_hp_date(y2, m2, d2);
		stack_lift = 1;

	# Statistics
	"SIGMA+" =>
		rlastx = rx;
		stat_n += 1.0; stat_sx += rx; stat_sx2 += rx * rx;
		stat_sy += ry; stat_sy2 += ry * ry; stat_sxy += rx * ry;
		rx = stat_n; stack_lift = 0;
	"SIGMA-" =>
		rlastx = rx;
		stat_n -= 1.0; stat_sx -= rx; stat_sx2 -= rx * rx;
		stat_sy -= ry; stat_sy2 -= ry * ry; stat_sxy -= rx * ry;
		rx = stat_n; stack_lift = 0;
	"MEAN" =>
		if(stat_n <= 0.0){ msg_override = "Error 2"; return; }
		push_stack(stat_sy / stat_n);
		push_stack(stat_sx / stat_n);
		stack_lift = 1;
	"YMEAN" =>
		if(stat_n <= 0.0){ msg_override = "Error 2"; return; }
		push_stack(stat_sy / stat_n);
		stack_lift = 1;
	"SDEV" =>
		if(stat_n <= 1.0){ msg_override = "Error 2"; return; }
		vx := (stat_sx2 - (stat_sx * stat_sx) / stat_n) / (stat_n - 1.0);
		vy := (stat_sy2 - (stat_sy * stat_sy) / stat_n) / (stat_n - 1.0);
		if(vx < 0.0) vx = 0.0;
		if(vy < 0.0) vy = 0.0;
		push_stack(math->sqrt(vy));
		push_stack(math->sqrt(vx));
		stack_lift = 1;

	# Storage prompts & display precision
	"STO" => prm_mode = PRM_STO; sto_arith = 0;
	"RCL" => prm_mode = PRM_RCL;
	"MEM" => msg_override = sys->sprint("R20 CF:%d", cf_len);
	"FIX0" => fix_dig = 0;
	"FIX1" => fix_dig = 1;
	"FIX2" => fix_dig = 2;
	"FIX3" => fix_dig = 3;
	"FIX4" => fix_dig = 4;
	"FIX5" => fix_dig = 5;
	"FIX6" => fix_dig = 6;
	"FIX7" => fix_dig = 7;
	"FIX8" => fix_dig = 8;
	"FIX9" => fix_dig = 9;
	}
}

# --- Formatting & Rendering ---

format_num(v: real): string
{
	av := math->fabs(v);
	if(av != 0.0 && (av >= 1e10 || av < 1e-5))
		return sys->sprint("%.*e", fix_dig, v);
	return sys->sprint("%.*f", fix_dig, v);
}

lcd_text(): string
{
	if(msg_override != "")
		return msg_override;
	if(prm_mode == PRM_STO){
		if(sto_arith != 0) return sys->sprint("STO%c _", sto_arith);
		return "STO _";
	}
	if(prm_mode == PRM_RCL)
		return "RCL _";
	if(entering)
		return entry_str + "_";
	return format_num(rx);
}

redraw(win: ref Window)
{
	if(win.image == nil)
		return;
	wr := win.image.r;
	w := wr.dx();
	h := wr.dy();
	if(w < 460 || h < 280)
		return;

	if(bufimg == nil || bufw != w || bufh != h){
		bufimg = display.newimage(Rect((0, 0), (w, h)), win.image.chans, 0, Draw->Black);
		if(bufimg == nil)
			return;
		bufw = w;
		bufh = h;
	}

	# Top brushed champagne-gold Voyager bezel (top 94px)
	top_h := 94;
	bufimg.draw(Rect((0, 0), (w, top_h)), c_goldtop, nil, (0, 0));
	bufimg.draw(Rect((0, top_h - 2), (w, top_h)), c_goldbdr, nil, (0, 0));
	# Lower charcoal keypad deck
	bufimg.draw(Rect((0, top_h), (w, h)), c_body, nil, (0, 0));

	# Recessed LCD on left of gold bezel
	lcd_w := w * 46 / 100;
	if(lcd_w < 230) lcd_w = 230;
	lcd_r := Rect((14, 12), (14 + lcd_w, top_h - 12));
	bufimg.draw(lcd_r, c_bezel, nil, (0, 0));
	in_r := Rect((18, 16), (14 + lcd_w - 4, top_h - 16));
	bufimg.draw(in_r, c_lcdbg, nil, (0, 0));

	lt := lcd_text();
	tw := f_lcd.width(lt);
	tx := in_r.max.x - 10 - tw;
	if(tx < in_r.min.x + 8) tx = in_r.min.x + 8;
	bufimg.text((tx, in_r.min.y + 8), c_lcdink, (0, 0), f_lcd, lt);

	# LCD Annunciators
	ay := in_r.max.y - f_sm.height - 3;
	ax := in_r.min.x + 8;
	if(shift == SH_F) bufimg.text((ax, ay), c_lcdink, (0, 0), f_sm, "f");
	else bufimg.text((ax, ay), c_lcddim, (0, 0), f_sm, " ");
	ax += 22;
	if(shift == SH_G) bufimg.text((ax, ay), c_lcdink, (0, 0), f_sm, "g");
	ax += 26;
	if(beg_mode) bufimg.text((ax, ay), c_lcdink, (0, 0), f_sm, "BEGIN");
	else bufimg.text((ax, ay), c_lcddim, (0, 0), f_sm, "END");
	ax += 52;
	if(dmy_mode) bufimg.text((ax, ay), c_lcdink, (0, 0), f_sm, "D.MY");
	else bufimg.text((ax, ay), c_lcddim, (0, 0), f_sm, "M.DY");
	ax += 46;
	bufimg.text((ax, ay), c_lcddim, (0, 0), f_sm, sys->sprint("FIX %d", fix_dig));

	# Right side of gold bezel: HP-12C badge + live TVM/Stack register readout
	rx0 := lcd_r.max.x + 12;
	rw := w - rx0 - 14;
	bufimg.text((rx0, 12), c_bezel, (0, 0), f_uibd, "HEWLETT-PACKARD  12C");
	sub_s := "FINANCIAL";
	bufimg.text((w - 14 - f_sm.width(sub_s), 15), c_bezel, (0, 0), f_sm, sub_s);

	reg_r := Rect((rx0, 32), (rx0 + rw, top_h - 12));
	bufimg.draw(reg_r, c_stkbg, nil, (0, 0));
	bufimg.border(reg_r, 1, c_goldbdr, (0, 0));
	r1 := sys->sprint("n:%g  i:%g%%  PV:%g", fn_n, fn_i, fn_pv);
	r2 := sys->sprint("PMT:%g  FV:%g  Y:%g", fn_pmt, fn_fv, ry);
	bufimg.text((rx0 + 8, 38), c_stktxt, (0, 0), f_sm, r1);
	bufimg.text((rx0 + 8, 56), c_stkmut, (0, 0), f_sm, r2);

	# 10-col x 4-row Voyager keypad
	kp_top := top_h + 10;
	kp_bot := h - 10;
	kp_h := kp_bot - kp_top;
	kp_w := w - 24;
	row_h := kp_h / 4;
	col_w := kp_w / 10;
	xgap := 6;
	ygap := 4;
	flbl_h := 13;

	for(i := 0; i < len keys; i++){
		kd := keys[i];
		kx := 12 + kd.col * col_w + xgap / 2;
		ky := kp_top + kd.row * row_h;
		kw := col_w - xgap;
		kh := kd.rowspan * row_h - flbl_h - ygap;
		if(kh < 24) kh = 24;

		# Gold 'f' legend above key
		if(kd.flabel != ""){
			fw := f_leg.width(kd.flabel);
			bufimg.text((kx + (kw - fw) / 2, ky + 1), c_flbl, (0, 0), f_leg, kd.flabel);
		}

		kr := Rect((kx, ky + flbl_h), (kx + kw, ky + flbl_h + kh));
		kd.r = kr;

		bg := c_key;
		fg := c_keytxt;
		case kd.style {
		1 => bg = c_fkey; fg = c_bezel;
		2 => bg = c_gkey; fg = c_bezel;
		3 => bg = c_enter;
		4 => bg = c_keytop;
		}
		bufimg.draw(kr, bg, nil, (0, 0));
		bufimg.border(kr, 1, c_keybdr, (0, 0));

		# Primary label (slightly higher if g-legend is present)
		lw := f_key.width(kd.label);
		ly := kr.min.y + (kh - f_key.height) / 2;
		if(kd.glabel != "")
			ly = kr.min.y + 4;
		bufimg.text((kx + (kw - lw) / 2, ly), fg, (0, 0), f_key, kd.label);

		# Blue 'g' legend on lower bevel of key
		if(kd.glabel != ""){
			gw := f_leg.width(kd.glabel);
			bufimg.text((kx + (kw - gw) / 2, kr.max.y - f_leg.height - 3), c_glbl, (0, 0), f_leg, kd.glabel);
		}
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
			kd := keys[i];
			op := kd.op;
			if(shift == SH_F && kd.fop != ""){
				op = kd.fop;
				shift = SH_NONE;
			} else if(shift == SH_G && kd.gop != ""){
				op = kd.gop;
				shift = SH_NONE;
			} else if(op != "SH_F" && op != "SH_G"){
				shift = SH_NONE;
			}
			exec_op(op);
			redraw(win);
			return;
		}
	}
}

handle_key(win: ref Window, k: int)
{
	if(k == 17){
		win.wmctl("exit");
		exit;
	}
	if(k == Keyboard->Esc){
		shift = SH_NONE; prm_mode = PRM_NONE; msg_override = "";
		redraw(win); return;
	}
	if(k >= '0' && k <= '9'){
		s := ""; s[0] = k;
		if(shift == SH_F){
			shift = SH_NONE;
			exec_op("FIX" + s);
		} else {
			exec_op(s);
		}
		redraw(win); return;
	}
	case k {
	'.' => exec_op(".");
	'+' => exec_op("+");
	'-' => exec_op("-");
	'*' => exec_op("*");
	'/' => exec_op("/");
	'\n' or '\r' => exec_op("ENTER");
	8 or 127 => exec_op("BSP");
	'c' or 'C' => exec_op("CLX");
	'n' or 'N' => exec_op("N");
	'i' or 'I' => exec_op("I");
	'p' or 'P' => exec_op("PV");
	'm' or 'M' => exec_op("PMT");
	'v' or 'V' => exec_op("FV");
	'f' or 'F' => exec_op("SH_F");
	'g' or 'G' => exec_op("SH_G");
	's' or 'S' => exec_op("STO");
	'r' or 'R' => exec_op("RCL");
	'e' or 'E' => exec_op("EEX");
	'w' or 'W' => exec_op("X<>Y");
	'd' or 'D' => exec_op("RDN");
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
	# 1. Classic 30-year $500,000 mortgage at 6% APR -> PMT = -$2,997.75
	exec_op("CLFIN");
	exec_op("3"); exec_op("0"); exec_op("12X");
	exec_op("6"); exec_op("12/");
	exec_op("5"); exec_op("0"); exec_op("0"); exec_op("0"); exec_op("0"); exec_op("0"); exec_op("PV");
	exec_op("0"); exec_op("FV");
	exec_op("PMT");
	assert_near("30y 500k 6% PMT", rx, -2997.7526, 0.01);

	# 2. Solve back for interest rate i -> 0.5% monthly (6% APR)
	fn_i = 0.0;
	last_was_tvm = 1;
	exec_op("I");
	assert_near("Solve i (0.5%/mo)", rx, 0.5, 1e-4);

	# 3. Cash flows: CF0=-1000, CF1=400 (N=3) at i=10% -> NPV=-5.26, IRR=9.70%
	exec_op("CLALL");
	exec_op("1"); exec_op("0"); exec_op("I");
	exec_op("1"); exec_op("0"); exec_op("0"); exec_op("0"); exec_op("CHS"); exec_op("CF0");
	exec_op("4"); exec_op("0"); exec_op("0"); exec_op("CFJ");
	exec_op("3"); exec_op("NJ");
	exec_op("NPV");
	assert_near("NPV", rx, -5.2592, 0.01);
	exec_op("IRR");
	assert_near("IRR", rx, 9.7010, 0.02);

	# 4. Percentages: 200 -> 250 is +25% (Δ%)
	exec_op("CLST");
	exec_op("2"); exec_op("0"); exec_op("0"); exec_op("ENTER");
	exec_op("2"); exec_op("5"); exec_op("0"); exec_op("D%");
	assert_near("Delta %", rx, 25.0, 1e-9);

	# 5. Leap-year Date ΔDYS: 1.012024 to 1.012025 = 366 days
	exec_op("MDY");
	rx = 1.012024; push_stack(1.012025);
	exec_op("DDYS");
	assert_near("Leap year DDYS", rx, 366.0, 1e-9);

	sys->print("wm/hp12c -t: OK (TVM mortgage & i-solver, NPV/IRR, Delta%%, and leap-year DDYS verified)\n");
}
