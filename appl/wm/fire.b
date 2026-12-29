implement WmFire;

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
include "tk.m";
	tk: Tk;
include "tkclient.m";
	tkclient: Tkclient;
include "math.m";
	math: Math;
include "styx.m";
	styx: Styx;
	Tmsg, Rmsg: import styx;
include "styxservers.m";
	styxservers: Styxservers;
	Styxserver, Fid, Navigator, Navop: import styxservers;

WmFire: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

MNT: con "/mnt/improv";
FIRE_MNT: con "/mnt/fire";
INFL_MNT: con "/mnt/inflation";
ADDR_FILE: con "/tmp/improv.addr";
FIRE_ADDR_FILE: con "/tmp/fire.addr";
INFL_ADDR_FILE: con "/tmp/inflation.addr";
INFL_CACHE: con "/usr/inferno/lib/nz_inflation.tsv";
DEF_ADDR: con "tcp!127.0.0.1!19900";
FIRE_CONF: con "/usr/inferno/lib/fire.conf";
DEF_FIRE_CONF: con "/lib/finance/fire.conf.example";

cfg_in_growth := "stock_growth";
cfg_in_infl   := "inflation";
cfg_in_wd     := "Withdrawal_rate";
cfg_in_spend  := "annual_spend";
cfg_out_p1_1   := "sheets/1/val/C20";
cfg_out_p2_1   := "sheets/1/val/E20";
cfg_out_p1_all := "sheets/1/val/C22";
cfg_out_p2_all := "sheets/1/val/E22";

load_fire_conf()
{
	txt := readfile(FIRE_CONF);
	if(txt == "") txt = readfile(DEF_FIRE_CONF);
	if(txt == "") return;
	(nil, lines) := sys->tokenize(txt, "\n\r");
	for(; lines != nil; lines = tl lines){
		ln := trim(hd lines);
		if(len ln == 0 || ln[0] == '#') continue;
		eq := -1;
		for(i := 0; i < len ln; i++)
			if(ln[i] == '='){ eq = i; break; }
		if(eq <= 0) continue;
		k := trim(ln[0:eq]);
		v := trim(ln[eq + 1:]);
		if(len v == 0) continue;
		case k {
		"input_growth"     => cfg_in_growth = v;
		"input_inflation"  => cfg_in_infl = v;
		"input_withdrawal" => cfg_in_wd = v;
		"input_spend"      => cfg_in_spend = v;
		"out_p1_1"         => cfg_out_p1_1 = v;
		"out_p2_1"         => cfg_out_p2_1 = v;
		"out_p1_all"       => cfg_out_p1_all = v;
		"out_p2_all"       => cfg_out_p2_all = v;
		}
	}
}

QROOT, QSUMMARY, QINPUTS, QOUTPUTS, QCTL, QEVENT: con iota;
FIRE_FS_NAMES := array[] of { "", "summary", "inputs", "outputs", "ctl", "event" };

EvMsg: adt {
	op:   int;	# 1=read, 2=flush, 3=clunk, 4=drop, 5=emit, 6=close
	srv:  ref Styxserver;
	msg:  ref Tmsg.Read;
	id:   int;
	line: string;
	ack:  chan of int;
};

FsReq: adt {
	qpath: big;
	offset: big;
	count: int;
	data: array of byte;
	iswrite: int;
	rreply: chan of (array of byte, string);
	wreply: chan of (int, string);
};

firesrv: ref Styxserver;
fire_evc: chan of ref EvMsg;
fire_closing := 0;
fire_bound_addr := "";
fire_listen_donec: chan of int;
fire_listen_cfd: ref Sys->FD;
fire_tcp_cfds: list of ref Sys->FD;
last_rg := "";
last_p1_1 := "";
last_p2_1 := "";
last_p1_all := "";
last_p2_all := "";

FONT_UI:   con "/fonts/vera/vera/vera.14.font";
FONT_BIG:  con "/fonts/vera/verabd/verabd.18.font";
FONT_MONO: con "/fonts/vera/veramono/veramono.14.font";

# Original values captured on connect for Reset
orig_growth := 10.0;
orig_infl   := 3.0;
orig_wr     := 4.0;
orig_spend  := 120000;

cur_growth  := 10.0;
cur_infl    := 3.0;
cur_wr      := 4.0;
cur_spend   := 120000;
connected   := 0;

trim(s: string): string
{
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r'))
		i++;
	j := len s;
	while(j > i && (s[j-1] == ' ' || s[j-1] == '\t' || s[j-1] == '\n' || s[j-1] == '\r'))
		j--;
	return s[i:j];
}

readfile(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return nil;
	buf := array[4096] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return "";
	return trim(string buf[0:n]);
}

writefile(path: string, s: string): int
{
	fd := sys->open(path, Sys->OWRITE);
	if(fd == nil)
		return -1;
	b := array of byte (s + "\n");
	if(sys->write(fd, b, len b) != len b)
		return -1;
	return 0;
}

parse_pct(s: string, defv: real): real
{
	s = trim(s);
	if(len s == 0)
		return defv;
	if(s[len s - 1] == '%')
		return real s[0:len s - 1];
	v := real s;
	if(v > 0.0 && v < 1.0)
		return v * 100.0;
	return v;
}

fmt_commas(n: int): string
{
	neg := 0;
	if(n < 0){ neg = 1; n = -n; }
	raw := string n;
	out := "";
	l := len raw;
	for(i := 0; i < l; i++){
		if(i > 0 && ((l - i) % 3) == 0)
			out[len out] = ',';
		out[len out] = raw[i];
	}
	if(neg) return "-" + out;
	return out;
}

fmt_pct(v: real): string
{
	iv := int math->rint(v);
	if(math->fabs(v - real iv) < 0.01)
		return sys->sprint("%d%%", iv);
	iv2 := int math->rint(v * 10.0);
	if(math->fabs(v * 10.0 - real iv2) < 0.05)
		return sys->sprint("%.1f%%", v);
	return sys->sprint("%.2f%%", v);
}

connecting  := 0;
last_err    := "";

get_sheet_addr(): string
{
	a := readfile(ADDR_FILE);
	if(len a > 0)
		return a;
	return DEF_ADDR;
}

connect_worker(force: int, donec: chan of (int, string))
{
	# Also mount optional sibling 9P peers (/mnt/inflation, /mnt/networth, /mnt/vt)
	peers := array[] of {
		("/tmp/inflation.addr", INFL_MNT),
		("/tmp/networth.addr",  "/mnt/networth"),
		("/tmp/vt.addr",        "/mnt/vt"),
	};
	for(pi := 0; pi < len peers; pi++){
		(af, mp) := peers[pi];
		pa := readfile(af);
		if(len pa > 0){
			sys->unmount(nil, mp);
			(pok, pc) := sys->dial(pa, nil);
			if(pok >= 0)
				sys->mount(pc.dfd, nil, mp, Sys->MREPL, nil);
		}
	}
	if(!force && readfile(MNT + "/index") != nil){
		donec <-= (1, nil);
		return;
	}
	tries := 1;
	if(!force)
		tries = 15;
	for(i := 0; i < tries; i++){
		addr := readfile(ADDR_FILE);
		if(len addr > 0){
			sys->unmount(nil, MNT);
			(ok, c) := sys->dial(addr, nil);
			if(ok >= 0){
				if(sys->mount(c.dfd, nil, MNT, Sys->MREPL, nil) >= 0){
					if(readfile(MNT + "/index") != nil){
						donec <-= (1, nil);
						return;
					}
				}
			}
		}
		if(i + 1 < tries)
			sys->sleep(400);
	}
	donec <-= (0, "open Improv, then click Connect");
}

read_live_cpi(): real
{
	# Non-blocking: read /mnt/inflation/rate_pct if connect_worker mounted it,
	# otherwise fall back immediately to the local TSV cache.
	s := readfile(INFL_MNT + "/rate_pct");
	if(len s > 0){
		v := real s;
		if(v > 0.0)
			return v;
	}
	# Fallback to local cache (/usr/inferno/lib/nz_inflation.tsv)
	fd := sys->open(INFL_CACHE, Sys->OREAD);
	if(fd == nil)
		return 0.0;
	buf := array[8192] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return 0.0;
	(nil, lines) := sys->tokenize(string buf[0:n], "\n\r");
	last_v := 0.0;
	for(; lines != nil; lines = tl lines){
		ln := trim(hd lines);
		if(len ln == 0 || ln[0] == '#')
			continue;
		(nf, fl) := sys->tokenize(ln, "\t");
		if(nf >= 2){
			v := real trim(hd tl fl);
			if(v > 0.0)
				last_v = v;
		}
	}
	return last_v;
}

start_connect(top: ref Tk->Toplevel, force: int, connc: chan of (int, string))
{
	if(connecting)
		return;
	connecting = 1;
	cmd(top, ".st configure -text {Connecting to /mnt/improv...} -fg #2563eb");
	cmd(top, "update");
	spawn connect_worker(force, connc);
}

cmd(top: ref Tk->Toplevel, s: string): string
{
	e := tk->cmd(top, s);
	if(e != nil && e[0] == '!')
		sys->fprint(sys->fildes(2), "wm/fire: tk err on '%s': %s\n", s, e);
	return e;
}

sync_sliders(top: ref Tk->Toplevel)
{
	cmd(top, sys->sprint(".in.g.s set %d", int math->rint(cur_growth * 2.0)));
	cmd(top, sys->sprint(".in.i.s set %d", int math->rint(cur_infl * 10.0)));
	cmd(top, sys->sprint(".in.w.s set %d", int math->rint(cur_wr * 4.0)));
	cmd(top, sys->sprint(".in.sp.s set %d", cur_spend / 5000));
	cmd(top, ".in.g.v configure -text {" + fmt_pct(cur_growth) + "}");
	cmd(top, ".in.i.v configure -text {" + fmt_pct(cur_infl) + "}");
	cmd(top, ".in.w.v configure -text {" + fmt_pct(cur_wr) + "}");
	cmd(top, ".in.sp.v configure -text {$" + fmt_commas(cur_spend) + "}");
}

color_for_outcome(s: string): string
{
	if(s == "Never run out")
		return "#15803d";
	return "#dc2626";
}

refresh_outputs(top: ref Tk->Toplevel)
{
	if(!connected){
		msg := "Not connected — open Improv, then click Connect";
		cmd(top, ".st configure -text {" + msg + "} -fg #dc2626");
		cmd(top, "update");
		return;
	}
	rg := readfile(MNT + "/names/real_growth");
	p1_1 := readfile(MNT + "/" + cfg_out_p1_1);
	p2_1 := readfile(MNT + "/" + cfg_out_p2_1);
	p1_all := readfile(MNT + "/" + cfg_out_p1_all);
	p2_all := readfile(MNT + "/" + cfg_out_p2_all);
	if(rg == nil){
		connected = 0;
		cmd(top, ".st configure -text {Lost connection to /mnt/improv — click Connect} -fg #dc2626");
		cmd(top, "update");
		return;
	}

	last_rg = rg;
	last_p1_1 = p1_1;
	last_p2_1 = p2_1;
	last_p1_all = p1_all;
	last_p2_all = p2_all;

	st := "9P: /mnt/fire <-> /mnt/improv";
	nwt := readfile("/mnt/networth/total");
	if(nwt != nil && len nwt > 0)
		st += "  |  NW: NZ$" + fmt_commas(int real nwt);
	vtp := readfile("/mnt/vt/price");
	if(vtp != nil && len vtp > 0 && vtp != "0.00")
		st += "  |  VT: $" + vtp;
	cpi := readfile(INFL_MNT + "/rate_pct");
	if(cpi != nil && len cpi > 0 && real cpi > 0.0)
		st += "  |  CPI: " + cpi + "%";

	cmd(top, ".st configure -text {" + st + "} -fg #15803d");
	cmd(top, ".out.rg.v configure -text {" + rg + "}");
	cmd(top, ".out.b1.p1 configure -text {P1: " + p1_1 + "} -fg " + color_for_outcome(p1_1));
	cmd(top, ".out.b1.p2 configure -text {P2: " + p2_1 + "} -fg " + color_for_outcome(p2_1));
	cmd(top, ".out.ba.p1 configure -text {P1: " + p1_all + "} -fg " + color_for_outcome(p1_all));
	cmd(top, ".out.ba.p2 configure -text {P2: " + p2_all + "} -fg " + color_for_outcome(p2_all));
	cmd(top, "update");
	emit_fire_event(firesrv, "update\n");
}

watch_sheet_events(evc: chan of string)
{
	fd := sys->open(MNT + "/event", Sys->OREAD);
	if(fd == nil){
		evc <-= "eof";
		return;
	}
	buf := array[256] of byte;
	for(;;){
		n := sys->read(fd, buf, len buf);
		if(n <= 0){
			evc <-= "eof";
			return;
		}
		s := string buf[0:n];
		if(len s >= 6 && (s[0:6] == "recalc" || s[0:4] == "load" || s[0:4] == "set "))
			evc <-= s;
	}
}

load_from_sheet(top: ref Tk->Toplevel, save_orig: int)
{
	if(!connected)
		return;
	cur_growth = parse_pct(readfile(MNT + "/names/" + cfg_in_growth), 10.0);
	cur_infl   = parse_pct(readfile(MNT + "/names/" + cfg_in_infl), 3.0);
	cur_wr     = parse_pct(readfile(MNT + "/names/" + cfg_in_wd), 4.0);
	sp := readfile(MNT + "/names/" + cfg_in_spend);
	if(len sp > 0)
		cur_spend = int real sp;
	if(save_orig){
		orig_growth = cur_growth;
		orig_infl   = cur_infl;
		orig_wr     = cur_wr;
		orig_spend  = cur_spend;
	}
	sync_sliders(top);
	refresh_outputs(top);
}

apply_all(top: ref Tk->Toplevel)
{
	if(!connected)
		return;
	if(writefile(MNT + "/ctl", "batch on") < 0){
		connected = 0;
		refresh_outputs(top);
		return;
	}
	writefile(MNT + "/names/" + cfg_in_growth, fmt_pct(cur_growth));
	writefile(MNT + "/names/" + cfg_in_infl, fmt_pct(cur_infl));
	writefile(MNT + "/names/" + cfg_in_wd, fmt_pct(cur_wr));
	writefile(MNT + "/names/" + cfg_in_spend, string cur_spend);
	writefile(MNT + "/ctl", "batch off");
	sync_sliders(top);
	refresh_outputs(top);
}

run_sweep_spend(top: ref Tk->Toplevel)
{
	if(!connected)
		return;
	saved := cur_spend;
	txt := "Annual Spend   | 1st Batch (P1 / P2) | All Investments (P1 / P2)\n";
	txt += "---------------+---------------------+------------------------------\n";
	for(sp := 80000; sp <= 200000; sp += 5000){
		if(writefile(MNT + "/names/" + cfg_in_spend, string sp) < 0){
			connected = 0;
			refresh_outputs(top);
			return;
		}
		p1_1 := readfile(MNT + "/" + cfg_out_p1_1);
		p2_1 := readfile(MNT + "/" + cfg_out_p2_1);
		p1_a := readfile(MNT + "/" + cfg_out_p1_all);
		p2_a := readfile(MNT + "/" + cfg_out_p2_all);
		mark := " ";
		if(sp == saved) mark = "*";
		txt += sys->sprint("%s$%-12s | %-7s / %-9s | %-13s / %s\n",
			mark, fmt_commas(sp), p1_1, p2_1, p1_a, p2_a);
	}
	writefile(MNT + "/names/" + cfg_in_spend, string saved);
	cmd(top, ".sw.t delete 1.0 end");
	cmd(top, ".sw.t insert end {" + txt + "}");
	refresh_outputs(top);
}

run_sweep_growth(top: ref Tk->Toplevel)
{
	if(!connected)
		return;
	saved := cur_growth;
	txt := "Stock Growth   | Real  | 1st Batch (P1/P2) | All Investments (P1 / P2)\n";
	txt += "---------------+-------+-------------------+------------------------------\n";
	for(g := 5; g <= 12; g++){
		if(writefile(MNT + "/names/" + cfg_in_growth, sys->sprint("%d%%", g)) < 0){
			connected = 0;
			refresh_outputs(top);
			return;
		}
		rg   := readfile(MNT + "/names/real_growth");
		p1_1 := readfile(MNT + "/" + cfg_out_p1_1);
		p2_1 := readfile(MNT + "/" + cfg_out_p2_1);
		p1_a := readfile(MNT + "/" + cfg_out_p1_all);
		p2_a := readfile(MNT + "/" + cfg_out_p2_all);
		txt += sys->sprint(" %-13s | %-5s | %-7s / %-7s | %-13s / %s\n",
			sys->sprint("%d%%", g), rg, p1_1, p2_1, p1_a, p2_a);
	}
	writefile(MNT + "/names/" + cfg_in_growth, fmt_pct(saved));
	cmd(top, ".sw.t delete 1.0 end");
	cmd(top, ".sw.t insert end {" + txt + "}");
	refresh_outputs(top);
}

run_sweep_wr(top: ref Tk->Toplevel)
{
	if(!connected)
		return;
	saved := cur_wr;
	txt := "Withdrawal     | 1st Batch (P1 / P2) | All Investments (P1 / P2)\n";
	txt += "---------------+---------------------+------------------------------\n";
	rates := array[] of {2.5, 3.0, 3.5, 4.0, 4.5, 5.0, 5.5, 6.0};
	for(i := 0; i < len rates; i++){
		rs := fmt_pct(rates[i]);
		if(writefile(MNT + "/names/Withdrawal_rate", rs) < 0){
			connected = 0;
			refresh_outputs(top);
			return;
		}
		p1_1 := readfile(MNT + "/" + cfg_out_p1_1);
		p2_1 := readfile(MNT + "/" + cfg_out_p2_1);
		p1_a := readfile(MNT + "/" + cfg_out_p1_all);
		p2_a := readfile(MNT + "/" + cfg_out_p2_all);
		txt += sys->sprint(" %-13s | %-7s / %-9s | %-13s / %s\n",
			rs, p1_1, p2_1, p1_a, p2_a);
	}
	writefile(MNT + "/names/Withdrawal_rate", fmt_pct(saved));
	cmd(top, ".sw.t delete 1.0 end");
	cmd(top, ".sw.t insert end {" + txt + "}");
	refresh_outputs(top);
}

tkcfg := array[] of {
	"frame .hdr -bg #f8fafc -bd 8",
	"label .hdr.t -text {FIRE Scenario Explorer} -bg #f8fafc -fg #09090b -font " + FONT_BIG,
	"pack .hdr.t -side left -padx 8",
	"button .hdr.conn -text {Connect} -bg #2563eb -fg #ffffff -bd 1 -relief raised -font " + FONT_UI + " -padx 10 -pady 4 -command {send cmd connect}",
	"button .hdr.cpi -text {Sync CPI} -bg #ffffff -fg #09090b -bd 1 -relief raised -font " + FONT_UI + " -padx 10 -pady 4 -command {send cmd sync_cpi}",
	"pack .hdr.conn .hdr.cpi -side right -padx 6",
	"pack .hdr -fill x",

	"label .st -text {Connecting to /mnt/improv...} -anchor w -font " + FONT_UI + " -bg #f4f4f5 -fg #71717a -padx 10 -pady 5",
	"pack .st -fill x",

	# Presets bar
	"frame .pre -bg #f4f4f5 -bd 6",
	"label .pre.l -text {Presets:} -bg #f4f4f5 -fg #71717a -font " + FONT_UI,
	"button .pre.b1 -text {Base} -bg #ffffff -fg #09090b -bd 1 -relief raised -font " + FONT_UI + " -padx 8 -pady 3 -command {send cmd pre_base}",
	"button .pre.b2 -text {Conservative} -bg #ffffff -fg #09090b -bd 1 -relief raised -font " + FONT_UI + " -padx 8 -pady 3 -command {send cmd pre_cons}",
	"button .pre.b3 -text {High Infl} -bg #ffffff -fg #09090b -bd 1 -relief raised -font " + FONT_UI + " -padx 8 -pady 3 -command {send cmd pre_infl}",
	"button .pre.b4 -text {Fat FIRE} -bg #ffffff -fg #09090b -bd 1 -relief raised -font " + FONT_UI + " -padx 8 -pady 3 -command {send cmd pre_fat}",
	"button .pre.b5 -text {Lean FIRE} -bg #ffffff -fg #09090b -bd 1 -relief raised -font " + FONT_UI + " -padx 8 -pady 3 -command {send cmd pre_lean}",
	"button .pre.rst -text {Reset} -bg #ffffff -fg #09090b -bd 1 -relief raised -font " + FONT_UI + " -padx 8 -pady 3 -command {send cmd reset}",
	"pack .pre.l .pre.b1 .pre.b2 .pre.b3 .pre.b4 .pre.b5 .pre.rst -side left -padx 4 -pady 2",
	"pack .pre -fill x",

	# Inputs frame
	"frame .in -bg #ffffff -bd 8",

	"frame .in.g -bg #ffffff",
	"label .in.g.l -text {Stock Growth} -width 160 -anchor w -bg #ffffff -fg #09090b -font " + FONT_UI,
	"scale .in.g.s -orient horizontal -from 8 -to 28 -showvalue 0 -length 300 -command {send cmd sg}",
	"label .in.g.v -text {10%} -width 100 -anchor e -bg #ffffff -fg #09090b -font " + FONT_UI,
	"pack .in.g.l .in.g.s .in.g.v -side left -padx 8 -pady 4",
	"pack .in.g -fill x",

	"frame .in.i -bg #ffffff",
	"label .in.i.l -text {Inflation} -width 160 -anchor w -bg #ffffff -fg #09090b -font " + FONT_UI,
	"scale .in.i.s -orient horizontal -from 0 -to 100 -showvalue 0 -length 300 -command {send cmd si}",
	"label .in.i.v -text {3%} -width 100 -anchor e -bg #ffffff -fg #09090b -font " + FONT_UI,
	"pack .in.i.l .in.i.s .in.i.v -side left -padx 8 -pady 4",
	"pack .in.i -fill x",

	"frame .in.w -bg #ffffff",
	"label .in.w.l -text {Withdrawal Rate} -width 160 -anchor w -bg #ffffff -fg #09090b -font " + FONT_UI,
	"scale .in.w.s -orient horizontal -from 10 -to 24 -showvalue 0 -length 300 -command {send cmd sw}",
	"label .in.w.v -text {4%} -width 100 -anchor e -bg #ffffff -fg #09090b -font " + FONT_UI,
	"pack .in.w.l .in.w.s .in.w.v -side left -padx 8 -pady 4",
	"pack .in.w -fill x",

	"frame .in.sp -bg #ffffff",
	"label .in.sp.l -text {Annual Spending} -width 160 -anchor w -bg #ffffff -fg #09090b -font " + FONT_UI,
	"scale .in.sp.s -orient horizontal -from 12 -to 44 -showvalue 0 -length 300 -command {send cmd ssp}",
	"label .in.sp.v -text {$120,000} -width 100 -anchor e -bg #ffffff -fg #09090b -font " + FONT_UI,
	"pack .in.sp.l .in.sp.s .in.sp.v -side left -padx 8 -pady 4",
	"pack .in.sp -fill x",

	"pack .in -fill x",

	# Live outputs card
	"frame .out -bg #f4f4f5 -bd 1 -relief groove",
	"frame .out.rg -bg #f4f4f5",
	"label .out.rg.l -text {Real Stock Market Growth:} -width 240 -anchor w -bg #f4f4f5 -fg #71717a -font " + FONT_UI,
	"label .out.rg.v -text {-} -width 160 -anchor w -bg #f4f4f5 -fg #2563eb -font " + FONT_UI,
	"pack .out.rg.l .out.rg.v -side left -padx 10 -pady 4",
	"pack .out.rg -fill x",

	"frame .out.b1 -bg #f4f4f5",
	"label .out.b1.l -text {1st Batch Runs Out:} -width 240 -anchor w -bg #f4f4f5 -fg #71717a -font " + FONT_UI,
	"label .out.b1.p1 -text {P1: -} -width 180 -anchor w -bg #f4f4f5 -font " + FONT_UI,
	"label .out.b1.p2 -text {P2: -} -width 180 -anchor w -bg #f4f4f5 -font " + FONT_UI,
	"pack .out.b1.l .out.b1.p1 .out.b1.p2 -side left -padx 10 -pady 4",
	"pack .out.b1 -fill x",

	"frame .out.ba -bg #f4f4f5",
	"label .out.ba.l -text {All Investments Run Out:} -width 240 -anchor w -bg #f4f4f5 -fg #71717a -font " + FONT_UI,
	"label .out.ba.p1 -text {P1: -} -width 180 -anchor w -bg #f4f4f5 -font " + FONT_UI,
	"label .out.ba.p2 -text {P2: -} -width 180 -anchor w -bg #f4f4f5 -font " + FONT_UI,
	"pack .out.ba.l .out.ba.p1 .out.ba.p2 -side left -padx 10 -pady 4",
	"pack .out.ba -fill x",
	"pack .out -fill x -padx 10 -pady 6",

	# Sweep buttons + output table
	"frame .swb -bg #f4f4f5 -bd 6",
	"label .swb.l -text {Sensitivity Sweep:} -bg #f4f4f5 -fg #71717a -font " + FONT_UI,
	"button .swb.sp -text {Sweep Spending} -bg #ffffff -fg #09090b -bd 1 -relief raised -font " + FONT_UI + " -padx 10 -pady 4 -command {send cmd sweep_spend}",
	"button .swb.gr -text {Sweep Growth} -bg #ffffff -fg #09090b -bd 1 -relief raised -font " + FONT_UI + " -padx 10 -pady 4 -command {send cmd sweep_growth}",
	"button .swb.wr -text {Sweep Withdrawal} -bg #ffffff -fg #09090b -bd 1 -relief raised -font " + FONT_UI + " -padx 10 -pady 4 -command {send cmd sweep_wr}",
	"pack .swb.l .swb.sp .swb.gr .swb.wr -side left -padx 5 -pady 2",
	"pack .swb -fill x",

	"frame .sw -bg #ffffff",
	"text .sw.t -width 680 -height 220 -bg #ffffff -fg #09090b -font " + FONT_MONO,
	"pack .sw.t -fill both -expand 1 -padx 10 -pady 6",
	"pack .sw -fill both -expand 1",
	"update",
};

init(ctxt: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	tk = load Tk Tk->PATH;
	tkclient = load Tkclient Tkclient->PATH;
	math = load Math Math->PATH;

	if(argv != nil && tl argv != nil && hd tl argv == "-t"){
		if(fmt_pct(10.0) != "10%" || fmt_pct(3.5) != "3.5%" || parse_pct("4.25%", 0.0) < 4.24){
			sys->fprint(sys->fildes(2), "wm/fire: self-test failed\n");
			raise "fail:test";
		}
		sys->print("wm/fire: self-test passed (fmt_pct/parse_pct ok)\n");
		return;
	}

	load_fire_conf();
	sys->pctl(Sys->NEWPGRP | Sys->FORKNS, nil);
	tkclient->init();
	if(ctxt == nil)
		ctxt = tkclient->makedrawcontext();
	if(ctxt == nil){
		sys->fprint(sys->fildes(2), "wm/fire: no draw context\n");
		raise "fail:no context";
	}

	(top, titlectl) := tkclient->toplevel(ctxt, "", "FIRE Explorer", Tkclient->Appl);
	cmdc := chan of string;
	tk->namechan(top, cmdc, "cmd");

	for(i := 0; i < len tkcfg; i++)
		cmd(top, tkcfg[i]);

	tkclient->onscreen(top, nil);
	tkclient->startinput(top, "kbd" :: "ptr" :: nil);

	(srv, navc, reqc) := start_firefs(FIRE_MNT);
	firesrv = srv;

	connc := chan of (int, string);
	sheet_evc := chan of string;
	ev_watching := 0;
	start_connect(top, 0, connc);

	for(;;) alt{
	nav := <-navc =>
		handle_fire_nav(nav);
	req := <-reqc =>
		handle_fire_fsreq(srv, top, connc, req);
	(ok, cerr) := <-connc =>
		connecting = 0;
		connected = ok;
		last_err = cerr;
		if(connected){
			load_from_sheet(top, 1);
			cpi0 := read_live_cpi();
			if(cpi0 > 0.0 && math->fabs(cpi0 - cur_infl) > 0.01){
				cur_infl = cpi0;
				orig_infl = cpi0;
				writefile(MNT + "/names/" + cfg_in_infl, fmt_pct(cur_infl));
				sync_sliders(top);
				refresh_outputs(top);
			}
			if(!ev_watching){
				ev_watching = 1;
				spawn watch_sheet_events(sheet_evc);
			}
		}else{
			refresh_outputs(top);
		}
	ev := <-sheet_evc =>
		if(ev == "eof"){
			ev_watching = 0;
		}else if(connected){
		DrainEv:
			for(;;) alt{
			e2 := <-sheet_evc =>
				if(e2 == "eof"){ ev_watching = 0; break DrainEv; }
			* =>
				break DrainEv;
			}
			load_from_sheet(top, 0);
		}
	s := <-top.ctxt.kbd =>
		if(s == 17 || s == 'q' || s == 'Q'){	# Ctrl+Q or q
			shutdown_firefs();
			tkclient->wmctl(top, "exit");
		}
		tk->keyboard(top, s);
	s := <-top.ctxt.ptr =>
		tk->pointer(top, *s);
	s := <-top.ctxt.ctl or
	s = <-top.wreq or
	s = <-titlectl =>
		if(s == "exit")
			shutdown_firefs();
		tkclient->wmctl(top, s);

	msg := <-cmdc =>
		# Coalesce rapid slider drags so only the latest value hits /mnt/improv
	Drain:
		for(;;){
			alt{
			m2 := <-cmdc =>
				msg = m2;
			* =>
				break Drain;
			}
		}
		(n, flds) := sys->tokenize(msg, " \t");
		if(n == 0)
			continue;
		op := hd flds;
		case op {
		"connect" =>
			start_connect(top, 1, connc);
		"sync_cpi" =>
			cpi := read_live_cpi();
			if(cpi > 0.0){
				cur_infl = cpi;
				sync_sliders(top);
				if(connected){
					writefile(MNT + "/names/" + cfg_in_infl, fmt_pct(cur_infl));
					refresh_outputs(top);
				}
			}
		"sg" =>
			if(tl flds != nil){
				nv := real (int hd tl flds) / 2.0;
				if(math->fabs(nv - cur_growth) > 0.01){
					cur_growth = nv;
					cmd(top, ".in.g.v configure -text {" + fmt_pct(cur_growth) + "}");
					if(connected){
						writefile(MNT + "/names/" + cfg_in_growth, fmt_pct(cur_growth));
						refresh_outputs(top);
					}
				}
			}
		"si" =>
			if(tl flds != nil){
				nv := real (int hd tl flds) / 10.0;
				if(math->fabs(nv - cur_infl) > 0.05){
					cur_infl = nv;
					cmd(top, ".in.i.v configure -text {" + fmt_pct(cur_infl) + "}");
					if(connected){
						writefile(MNT + "/names/" + cfg_in_infl, fmt_pct(cur_infl));
						refresh_outputs(top);
					}
				}
			}
		"sw" =>
			if(tl flds != nil){
				nv := real (int hd tl flds) / 4.0;
				if(math->fabs(nv - cur_wr) > 0.01){
					cur_wr = nv;
					cmd(top, ".in.w.v configure -text {" + fmt_pct(cur_wr) + "}");
					if(connected){
						writefile(MNT + "/names/Withdrawal_rate", fmt_pct(cur_wr));
						refresh_outputs(top);
					}
				}
			}
		"ssp" =>
			if(tl flds != nil){
				nv := int hd tl flds * 5000;
				if(nv != cur_spend){
					cur_spend = nv;
					cmd(top, ".in.sp.v configure -text {$" + fmt_commas(cur_spend) + "}");
					if(connected){
						writefile(MNT + "/names/annual_spend", string cur_spend);
						refresh_outputs(top);
					}
				}
			}
		"pre_base" =>
			cur_growth = 10.0; cur_infl = 3.0; cur_wr = 4.0; cur_spend = 120000;
			apply_all(top);
		"pre_cons" =>
			cur_growth = 7.0; cur_infl = 3.5; cur_wr = 3.5; cur_spend = 120000;
			apply_all(top);
		"pre_infl" =>
			cur_growth = 8.0; cur_infl = 5.0; cur_wr = 4.0; cur_spend = 130000;
			apply_all(top);
		"pre_fat" =>
			cur_growth = 10.0; cur_infl = 3.0; cur_wr = 4.0; cur_spend = 160000;
			apply_all(top);
		"pre_lean" =>
			cur_growth = 9.0; cur_infl = 3.0; cur_wr = 3.5; cur_spend = 90000;
			apply_all(top);
		"reset" =>
			cur_growth = orig_growth; cur_infl = orig_infl;
			cur_wr = orig_wr; cur_spend = orig_spend;
			apply_all(top);
		"sweep_spend" =>
			run_sweep_spend(top);
		"sweep_growth" =>
			run_sweep_growth(top);
		"sweep_wr" =>
			run_sweep_wr(top);
		}
	}
}

# --- 9P / Styx Filesystem (/mnt/fire) ---

render_fire_file(q: int): string
{
	case q {
	QINPUTS =>
		out := sys->sprint("stock_growth\t%s\n", fmt_pct(cur_growth));
		out += sys->sprint("inflation\t%s\n", fmt_pct(cur_infl));
		out += sys->sprint("withdrawal_rate\t%s\n", fmt_pct(cur_wr));
		out += sys->sprint("annual_spend\t%d\n", cur_spend);
		return out;
	QOUTPUTS =>
		out := sys->sprint("connected\t%d\n", connected);
		out += sys->sprint("real_growth\t%s\n", last_rg);
		out += sys->sprint("p1_first_batch\t%s\n", last_p1_1);
		out += sys->sprint("p2_first_batch\t%s\n", last_p2_1);
		out += sys->sprint("p1_all_investments\t%s\n", last_p1_all);
		out += sys->sprint("p2_all_investments\t%s\n", last_p2_all);
		return out;
	QSUMMARY =>
		out := render_fire_file(QINPUTS) + render_fire_file(QOUTPUTS);
		nwt := readfile("/mnt/networth/total");
		if(nwt != nil && len nwt > 0)
			out += "networth_nzd\t" + nwt + "\n";
		vtp := readfile("/mnt/vt/price");
		if(vtp != nil && len vtp > 0 && vtp != "0.00")
			out += "vt_price_usd\t" + vtp + "\n";
		return out;
	* =>
		return "";
	}
}

mk_fire_dir(q: int): ref Sys->Dir
{
	d := ref sys->zerodir;
	if(q == QROOT){
		d.name = ".";
		d.qid = Sys->Qid(big QROOT, 0, Sys->QTDIR);
		d.mode = Sys->DMDIR | 8r555;
		d.uid = "inferno";
		d.gid = "inferno";
		return d;
	}
	d.name = FIRE_FS_NAMES[q];
	d.qid = Sys->Qid(big q, 0, Sys->QTFILE);
	d.uid = "inferno";
	d.gid = "inferno";
	if(q == QCTL) d.mode = 8r666;
	else d.mode = 8r444;
	if(q != QCTL && q != QEVENT)
		d.length = big len array of byte render_fire_file(q);
	return d;
}

handle_fire_nav(nav: ref Navop)
{
	pick m := nav {
	Stat =>
		q := int m.path;
		if(q >= QROOT && q <= QEVENT)
			m.reply <-= (mk_fire_dir(q), nil);
		else
			m.reply <-= (nil, Styxservers->Enotfound);
	Walk =>
		if(int m.path != QROOT){
			m.reply <-= (nil, Styxservers->Enotdir);
			return;
		}
		if(m.name == ".."){
			m.reply <-= (mk_fire_dir(QROOT), nil);
			return;
		}
		for(q := QSUMMARY; q <= QEVENT; q++){
			if(FIRE_FS_NAMES[q] == m.name){
				m.reply <-= (mk_fire_dir(q), nil);
				return;
			}
		}
		m.reply <-= (nil, Styxservers->Enotfound);
	Readdir =>
		if(int m.path != QROOT){
			m.reply <-= (nil, Styxservers->Enotdir);
			return;
		}
		for(i := 0; i < m.count; i++){
			q := QSUMMARY + m.offset + i;
			if(q > QEVENT) break;
			m.reply <-= (mk_fire_dir(q), nil);
		}
		m.reply <-= (nil, nil);
	}
}

styx_fire_loop(tchan: chan of ref Tmsg, srv: ref Styxserver, reqc: chan of ref FsReq)
{
	while((gm := <-tchan) != nil){
		pick m := gm {
		Readerror =>
			break;
		Flush =>
			if(fire_evc != nil){
				ack := chan of int;
				fire_evc <-= ref EvMsg(2, srv, nil, m.oldtag, nil, ack);
				<-ack;
			}
			srv.default(gm);
		Clunk =>
			if(fire_evc != nil){
				ack := chan of int;
				fire_evc <-= ref EvMsg(3, srv, nil, m.fid, nil, ack);
				<-ack;
			}
			srv.default(gm);
		Read =>
			(c, err) := srv.canread(m);
			if(c == nil){
				srv.reply(ref Rmsg.Error(m.tag, err));
				continue;
			}
			if(c.qtype & Sys->QTDIR){
				srv.read(m);
				continue;
			}
			if(int c.path == QEVENT){
				if(fire_evc != nil)
					fire_evc <-= ref EvMsg(1, srv, m, 0, nil, nil);
				else
					srv.reply(ref Rmsg.Read(m.tag, array[0] of byte));
				continue;
			}
			rc := chan of (array of byte, string);
			reqc <-= ref FsReq(c.path, m.offset, m.count, nil, 0, rc, nil);
			(data, rerr) := <-rc;
			if(rerr != nil) srv.reply(ref Rmsg.Error(m.tag, rerr));
			else srv.reply(styxservers->readbytes(m, data));
		Write =>
			(c, err) := srv.canwrite(m);
			if(c == nil){
				srv.reply(ref Rmsg.Error(m.tag, err));
				continue;
			}
			wc := chan of (int, string);
			reqc <-= ref FsReq(c.path, m.offset, len m.data, m.data, 1, nil, wc);
			(nw, werr) := <-wc;
			if(werr != nil) srv.reply(ref Rmsg.Error(m.tag, werr));
			else srv.reply(ref Rmsg.Write(m.tag, nw));
		* =>
			srv.default(gm);
		}
	}
	if(fire_evc != nil)
		fire_evc <-= ref EvMsg(4, srv, nil, 0, nil, nil);
}

fire_ev_loop(ch: chan of ref EvMsg)
{
	waiters: list of (ref Styxserver, ref Tmsg.Read);
	queue: list of string;
	closed := 0;
	for(;;){
		em := <-ch;
		if(em == nil) return;
		case em.op {
		1 =>
			if(closed || em.srv == nil || em.msg == nil) break;
			if(queue != nil){
				ev := hd queue; queue = tl queue;
				d := array of byte ev;
				if(len d > em.msg.count) d = d[0:em.msg.count];
				em.srv.reply(ref Rmsg.Read(em.msg.tag, d));
			}else{
				waiters = (em.srv, em.msg) :: waiters;
			}
		2 or 3 or 4 =>
			kept: list of (ref Styxserver, ref Tmsg.Read);
			for(l := waiters; l != nil; l = tl l){
				(ws, wm) := hd l;
				drop := 0;
				if(ws == em.srv){
					if(em.op == 4) drop = 1;
					else if(em.op == 2 && wm.tag == em.id) drop = 1;
					else if(em.op == 3 && wm.fid == em.id) drop = 1;
				}
				if(!drop) kept = (ws, wm) :: kept;
			}
			waiters = kept;
			if(em.ack != nil) em.ack <-= 1;
		5 =>
			if(closed) break;
			if(waiters != nil){
				data := array of byte em.line;
				for(l := waiters; l != nil; l = tl l){
					(ws, wm) := hd l;
					d := data;
					if(len d > wm.count) d = d[0:wm.count];
					ws.reply(ref Rmsg.Read(wm.tag, d));
				}
				waiters = nil;
			}else if(len queue < 32){
				queue = em.line :: queue;
			}
		6 =>
			closed = 1;
			waiters = nil;
			queue = nil;
			if(em.ack != nil) em.ack <-= 1;
		}
	}
}

emit_fire_event(srv: ref Styxserver, line: string)
{
	if(srv == nil || fire_closing || fire_evc == nil) return;
	fire_evc <-= ref EvMsg(5, nil, nil, 0, line, nil);
}

handle_fire_fsreq(nil: ref Styxserver, top: ref Tk->Toplevel, connc: chan of (int, string), req: ref FsReq)
{
	q := int req.qpath;
	if(!req.iswrite){
		if(q >= QSUMMARY && q <= QOUTPUTS){
			req.rreply <-= (array of byte render_fire_file(q), nil);
			return;
		}
		req.rreply <-= (nil, Styxservers->Eperm);
		return;
	}
	if(q != QCTL){
		req.wreply <-= (0, Styxservers->Eperm);
		return;
	}
	(nf, fl) := sys->tokenize(string req.data, " \t\r\n");
	if(nf == 0){
		req.wreply <-= (len req.data, nil);
		return;
	}
	op := hd fl;
	fl = tl fl;
	case op {
	"connect" =>
		start_connect(top, 1, connc);
	"reset" =>
		cur_growth = orig_growth; cur_infl = orig_infl;
		cur_wr = orig_wr; cur_spend = orig_spend;
		apply_all(top);
	"spend" =>
		if(fl != nil){ cur_spend = int real hd fl; apply_all(top); }
	"growth" =>
		if(fl != nil){ cur_growth = parse_pct(hd fl, cur_growth); apply_all(top); }
	"inflation" =>
		if(fl != nil){ cur_infl = parse_pct(hd fl, cur_infl); apply_all(top); }
	"sync_cpi" =>
		cpi := read_live_cpi();
		if(cpi > 0.0){ cur_infl = cpi; apply_all(top); }
	"wr" =>
		if(fl != nil){ cur_wr = parse_pct(hd fl, cur_wr); apply_all(top); }
	"preset" =>
		if(fl != nil){
			case hd fl {
			"base" => cur_growth = 10.0; cur_infl = 3.0; cur_wr = 4.0; cur_spend = 120000; apply_all(top);
			"cons" => cur_growth = 7.0;  cur_infl = 3.5; cur_wr = 3.5; cur_spend = 120000; apply_all(top);
			"infl" => cur_growth = 8.0;  cur_infl = 5.0; cur_wr = 4.0; cur_spend = 130000; apply_all(top);
			"fat"  => cur_growth = 10.0; cur_infl = 3.0; cur_wr = 4.0; cur_spend = 160000; apply_all(top);
			"lean" => cur_growth = 9.0;  cur_infl = 3.0; cur_wr = 3.5; cur_spend = 90000;  apply_all(top);
			}
		}
	* =>
		req.wreply <-= (0, "unknown ctl command: " + op);
		return;
	}
	req.wreply <-= (len req.data, nil);
}

mount_firefs(fd: ref Sys->FD, mountpt: string)
{
	if(sys->mount(fd, nil, mountpt, Sys->MREPL, nil) < 0)
		sys->fprint(sys->fildes(2), "wm/fire: mount %s failed: %r\n", mountpt);
}

listen_firefs(navc: chan of ref Navop, reqc: chan of ref FsReq)
{
	c: Sys->Connection;
	addr := "";
	for(port := 19930; port < 19940; port++){
		a := sys->sprint("tcp!127.0.0.1!%d", port);
		(ok, lc) := sys->announce(a);
		if(ok >= 0){
			c = lc;
			addr = a;
			break;
		}
	}
	if(addr == ""){
		if(fire_listen_donec != nil) fire_listen_donec <-= 1;
		return;
	}
	fire_bound_addr = addr;
	fire_listen_cfd = c.cfd;
	fd := sys->create(FIRE_ADDR_FILE, Sys->OWRITE, 8r664);
	if(fd != nil){
		b := array of byte (addr + "\n");
		sys->write(fd, b, len b);
	}
	for(;;){
		(lok, nc) := sys->listen(c);
		if(lok < 0 || fire_closing){
			if(fire_listen_donec != nil) fire_listen_donec <-= 1;
			return;
		}
		dfd := sys->open(nc.dir + "/data", Sys->ORDWR);
		if(dfd != nil){
			if(nc.cfd != nil)
				fire_tcp_cfds = nc.cfd :: fire_tcp_cfds;
			(tchan, tsrv) := Styxserver.new(dfd, Navigator.new(navc), big QROOT);
			dfd = nil;
			spawn styx_fire_loop(tchan, tsrv, reqc);
		}
	}
}

shutdown_firefs()
{
	fire_closing = 1;
	sys->remove(FIRE_ADDR_FILE);
	if(fire_bound_addr != ""){
		sys->dial(fire_bound_addr, nil);
		if(fire_listen_donec != nil)
			<-fire_listen_donec;
		fire_bound_addr = "";
	}
	if(fire_listen_cfd != nil){
		sys->fprint(fire_listen_cfd, "hangup");
		fire_listen_cfd = nil;
	}
	for(l := fire_tcp_cfds; l != nil; l = tl l)
		if(hd l != nil) sys->fprint(hd l, "hangup");
	fire_tcp_cfds = nil;
	if(fire_evc != nil){
		ack := chan of int;
		fire_evc <-= ref EvMsg(6, nil, nil, 0, nil, ack);
		<-ack;
	}
	sys->unmount(nil, MNT);
	sys->unmount(nil, INFL_MNT);
	sys->unmount(nil, "/mnt/networth");
	sys->unmount(nil, "/mnt/vt");
	sys->unmount(nil, FIRE_MNT);
	sys->sleep(50);
}

start_firefs(mountpt: string): (ref Styxserver, chan of ref Navop, chan of ref FsReq)
{
	styx = load Styx Styx->PATH;
	styxservers = load Styxservers Styxservers->PATH;
	if(styx == nil || styxservers == nil)
		return (nil, nil, nil);
	styx->init();
	styxservers->init(styx);
	fds := array[2] of ref Sys->FD;
	if(sys->pipe(fds) < 0)
		return (nil, nil, nil);
	navc := chan of ref Navop;
	reqc := chan of ref FsReq;
	fire_evc = chan of ref EvMsg;
	fire_listen_donec = chan of int;
	spawn fire_ev_loop(fire_evc);
	(tchan, srv) := Styxserver.new(fds[0], Navigator.new(navc), big QROOT);
	fds[0] = nil;
	spawn styx_fire_loop(tchan, srv, reqc);
	spawn mount_firefs(fds[1], mountpt);
	spawn listen_firefs(navc, reqc);
	return (srv, navc, reqc);
}
