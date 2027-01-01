implement WmProgress;

#
# wm/progress — Financial Progress Aggregator & Markdown Report Generator
#
# Aggregates all available Finance 9P/Styx peers (/mnt/networth, /mnt/spend, /mnt/property,
# /mnt/fire, /mnt/improv, /mnt/vt, /mnt/inflation, /mnt/currency) with seamless fallback to
# local /usr/inferno/lib/* TSV caches, computes Last Month (1M) and Last 12 Months (12M)
# nominal & inflation-adjusted (real) progress, and generates a Markdown report at:
#   /usr/inferno/reports/financial_progress_YYYY-MM.md  (and latest.md)
#
# Plan 9 / 9P Filesystem mounted at /mnt/progress (and tcp!127.0.0.1!19990..19999 via /tmp/progress.addr):
#   /mnt/progress/report.md   Latest generated Markdown progress report
#   /mnt/progress/summary     Headline 1M & 12M metrics TSV
#   /mnt/progress/ctl         Write: refresh | save [path]
#   /mnt/progress/event       Blocking change-notification stream
#
# Usage:
#   wm/progress               Launch GUI + mount /mnt/progress
#   wm/progress -o [path.md]  Headless CLI: collect data & write Markdown report
#   wm/progress -t            Run CLI self-test (real return math, deltas, MD generation)
#

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Font, Image, Point, Rect: import draw;
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "daytime.m";
	daytime: Daytime;
include "tk.m";
include "wmclient.m";
	wmclient: Wmclient;
	Window: import wmclient;
include "keyboard.m";
include "sh.m";
include "styx.m";
	styx: Styx;
	Tmsg, Rmsg: import styx;
include "styxservers.m";
	styxservers: Styxservers;
	Styxserver, Navigator, Navop: import styxservers;

WmProgress: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

# Paths & 9P config
MOUNT_PT:    con "/mnt/progress";
ADDR_FILE:   con "/tmp/progress.addr";
REPORTS_DIR: con "/usr/inferno/reports";
LATEST_MD:   con "/usr/inferno/reports/latest.md";

# Layout constants
HERO_H: con 76;
KPI_H:  con 72;
TBAR_H: con 38;
STAT_H: con 28;
SB_W:   con 12;

# Palette (Neutral Modern Light)
C_BG:      con int 16rffffffff;
C_BARBG:   con int 16rf4f4f5ff;
C_HEROBG:  con int 16rfafafaff;
C_CARDBG:  con int 16rffffffff;
C_BORDER:  con int 16re4e4e7ff;
C_GRID:    con int 16rf1f5f9ff;
C_INK:     con int 16r18181bff;
C_BODY:    con int 16r3f3f46ff;
C_MUTED:   con int 16r71717aff;
C_BLUE:    con int 16r2563ebff;
C_BLUEBG:  con int 16reff6ffff;
C_GREEN:   con int 16r16a34aff;
C_GREENBG: con int 16rdef7ecff;
C_AMBER:   con int 16rd97706ff;
C_AMBERBG: con int 16rfef3c7ff;
C_RED:     con int 16rdc2626ff;
C_REDBG:   con int 16rfee2e2ff;

# 9P Qid paths
QROOT, QREPORT, QSUMMARY, QCTL, QEVENT: con iota;
FS_NAMES := array[] of { "", "report.md", "summary", "ctl", "event" };

NwSnap: adt {
	date: string;
	inv:  real;
	prop: real;
	tot:  real;
};

CompRow: adt {
	name: string;
	amt:  real;
	cat:  string;
	pct:  real;
};

MileRow: adt {
	name:   string;
	target: real;
	cur:    real;
	gap:    real;
	status: string;
};

SpendMonth: adt {
	month:   string;
	income:  real;
	expense: real;
	net:     real;
	sav_pct: real;
	invest:  real;
	count:   int;
};

SpendCat: adt {
	cat:     string;
	rtype:   string;
	last_mo: real;
	annual:  real;
	total:   real;
	pct:     real;
};

PropRow: adt {
	key:   string;
	role:  string;
	est:   real;
	cv:    real;
	est1m: real;
	est12: real;
};

ReportData: adt {
	gen_date: string;
	gen_ym:   string;

	# Provenance ("live", "cached", "offline")
	src_nw:   string;
	src_sp:   string;
	src_prop: string;
	src_fire: string;
	src_imp:  string;
	src_vt:   string;
	src_inf:  string;
	src_fx:   string;

	# Net Worth
	nw_snaps:  array of ref NwSnap;
	nw_comps:  array of ref CompRow;
	nw_miles:  array of ref MileRow;
	nw_cur:    real;
	nw_inv:    real;
	nw_prop:   real;
	nw_1m_dt:  string;
	nw_1m_val: real;
	nw_12_dt:  string;
	nw_12_val: real;

	# Nominal & Real (inflation-adjusted) returns
	nw_1m_nom_d:  real;
	nw_1m_nom_p:  real;
	nw_1m_real_p: real;
	nw_12_nom_d:  real;
	nw_12_nom_p:  real;
	nw_12_real_d: real;
	nw_12_real_p: real;

	# Spending & Savings
	sp_last_mo:   string;
	sp_ann:       real;
	sp_mo:        real;
	sp_inc_ann:   real;
	sp_sav_pct:   real;
	sp_months:    array of ref SpendMonth;
	sp_cats:      array of ref SpendCat;

	# Property
	props:      array of ref PropRow;
	prop_total: real;

	# Inflation (NZ CPI)
	cpi_period: string;
	cpi_pct:    real;
	cpi_qoq:    real;
	cpi_5y:     real;
	cpi_10y:    real;

	# Market & FX
	vt_price:   string;
	vt_chg_pct: string;
	fx_date:    string;
	fx_aud:     real;
	fx_usd:     real;
	fx_eur:     real;
	fx_chf:     real;
	fx_gbp:     real;

	# FIRE & Improv
	fire_growth: string;
	fire_infl:   string;
	fire_real:   string;
	fire_wr:     string;
	fire_spend:  string;
	fire_b1_p1:  string;
	fire_b1_p2:  string;
	fire_ba_p1:  string;
	fire_ba_p2:  string;
	imp_scens:   string;

	# Rendered outputs
	md_text:  string;
	md_lines: array of string;
};

FsReq: adt {
	srv: ref Styxserver;
	gm:  ref Tmsg;
};

# Graphics resources
display: ref Display;
f_ui, f_uibd, f_sm, f_smbd, f_big, f_mono: ref Font;
c_bg, c_barbg, c_herobg, c_cardbg, c_border, c_grid: ref Image;
c_ink, c_body, c_muted, c_blue, c_bluebg: ref Image;
c_green, c_greenbg, c_amber, c_amberbg, c_red, c_redbg: ref Image;

bufimg: ref Image;
bufw := 0;
bufh := 0;

# App state
rep: ref ReportData;
active_tab := 0;	# 0=Overview, 1=Markdown Preview
scroll_y := 0;
collecting := 0;
saved_path := "";
status_msg := "Collecting financial data from 9P peers...";
progsrv: ref Styxserver;
repc: chan of ref ReportData;

# Interactive hit rects
r_btn_ref, r_btn_save, r_btn_view, r_btn_copy: Rect;
r_tab_ov, r_tab_md: Rect;

# 9P/Styx state
evwaiters: list of ref Tmsg.Read;
evqueue: list of string;
fs_closing := 0;
listen_cfd: ref Sys->FD;
tcp_cfds: list of ref Sys->FD;
bound_addr := "";
listen_donec: chan of int;

init(ctxt: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
	daytime = load Daytime Daytime->PATH;
	if(bufio == nil || daytime == nil){
		sys->fprint(sys->fildes(2), "wm/progress: cannot load bufio/daytime\n");
		raise "fail:load";
	}

	if(argv != nil && tl argv != nil){
		arg1 := hd tl argv;
		if(arg1 == "-t"){
			run_selftest();
			return;
		}
		if(arg1 == "-o"){
			outp := "";
			if(tl tl argv != nil)
				outp = hd tl tl argv;
			r := collect_all();
			p := save_report(r, outp);
			if(p == nil){
				sys->fprint(sys->fildes(2), "wm/progress: failed to save report: %r\n");
				raise "fail:save";
			}
			sys->print("wm/progress: wrote %s (%d bytes)\n", p, len array of byte r.md_text);
			return;
		}
	}

	sys->pctl(Sys->NEWPGRP | Sys->FORKNS, nil);

	draw = load Draw Draw->PATH;
	wmclient = load Wmclient Wmclient->PATH;
	if(draw == nil || wmclient == nil){
		sys->fprint(sys->fildes(2), "wm/progress: cannot load draw/wmclient\n");
		raise "fail:load";
	}
	wmclient->init();
	if(ctxt == nil)
		ctxt = wmclient->makedrawcontext();
	if(ctxt == nil){
		sys->fprint(sys->fildes(2), "wm/progress: no draw context\n");
		raise "fail:nodraw";
	}
	display = ctxt.display;
	init_resources();

	win := wmclient->window(ctxt, "Financial Progress Report — /mnt/progress", Wmclient->Appl);
	sz := win.displayr.size();
	ww := 940;
	wh := 680;
	if(ww > sz.x - 40) ww = sz.x - 40;
	if(wh > sz.y - 60) wh = sz.y - 60;
	if(ww < 680) ww = 680;
	if(wh < 480) wh = 480;
	win.reshape(((0, 0), (ww, wh)));
	win.onscreen("place");
	win.startinput("kbd" :: "ptr" :: nil);

	repc = chan of ref ReportData;
	redraw(win);

	(srv, reqc) := start_progfs(MOUNT_PT);
	progsrv = srv;

	collecting = 1;
	spawn collect_worker(repc);

	prev_b := 0;
	for(;;) alt {
	ctl := <-win.ctl or
	ctl = <-win.ctxt.ctl =>
		if(ctl == "exit"){
			shutdown_progfs(MOUNT_PT);
			win.wmctl(ctl);
			exit;
		}
		win.wmctl(ctl);
		redraw(win);

	req := <-reqc =>
		changed := handle_fsreq(req.srv, req.gm);
		if(changed)
			redraw(win);

	nr := <-repc =>
		collecting = 0;
		rep = nr;
		saved_path = save_report(rep, "");
		if(saved_path != nil)
			status_msg = sys->sprint("9P: /mnt/progress  |  Saved %s (%s live)", saved_path, count_live_str(rep));
		else
			status_msg = sys->sprint("9P: /mnt/progress  |  Report ready (%s live)", count_live_str(rep));
		emit_event(srv, "update\n");
		redraw(win);

	p := <-win.ctxt.ptr =>
		if(win.pointer(*p))
			continue;
		if(win.image == nil)
			continue;
		lx := p.xy.x - win.image.r.min.x;
		ly := p.xy.y - win.image.r.min.y;
		b := p.buttons;
		if(b & 8){	# wheel up
			scroll_y -= 60; clamp_scroll(win); redraw(win);
		} else if(b & 16){	# wheel down
			scroll_y += 60; clamp_scroll(win); redraw(win);
		} else if((b & 1) && !(prev_b & 1)){
			handle_click(win, ctxt, lx, ly);
		}
		prev_b = b;

	c := <-win.ctxt.kbd =>
		handle_key(win, ctxt, c);
	}
}

init_resources()
{
	f_ui   = load_font("/fonts/vera/vera/vera.14.font");
	f_uibd = load_font("/fonts/vera/verabd/verabd.14.font");
	f_sm   = load_font("/fonts/vera/vera/vera.12.font");
	f_smbd = load_font("/fonts/vera/verabd/verabd.12.font");
	f_big  = load_font("/fonts/vera/verabd/verabd.18.font");
	f_mono = load_font("/fonts/vera/veramono/veramono.12.font");

	c_bg      = display.color(C_BG);
	c_barbg   = display.color(C_BARBG);
	c_herobg  = display.color(C_HEROBG);
	c_cardbg  = display.color(C_CARDBG);
	c_border  = display.color(C_BORDER);
	c_grid    = display.color(C_GRID);
	c_ink     = display.color(C_INK);
	c_body    = display.color(C_BODY);
	c_muted   = display.color(C_MUTED);
	c_blue    = display.color(C_BLUE);
	c_bluebg  = display.color(C_BLUEBG);
	c_green   = display.color(C_GREEN);
	c_greenbg = display.color(C_GREENBG);
	c_amber   = display.color(C_AMBER);
	c_amberbg = display.color(C_AMBERBG);
	c_red     = display.color(C_RED);
	c_redbg   = display.color(C_REDBG);
}

load_font(path: string): ref Font
{
	f := Font.open(display, path);
	if(f != nil) return f;
	f = Font.open(display, "/fonts/vera/vera/vera.14.font");
	if(f != nil) return f;
	return Font.open(display, "*default*");
}

# --- Helpers & Math ---

trim_str(s: string): string
{
	i := 0;
	j := len s;
	while(i < j && (s[i] == ' ' || s[i] == '\t' || s[i] == '\r' || s[i] == '\n'))
		i++;
	while(j > i && (s[j - 1] == ' ' || s[j - 1] == '\t' || s[j - 1] == '\r' || s[j - 1] == '\n'))
		j--;
	return s[i:j];
}

today_ymd(): string
{
	tm := daytime->local(daytime->now());
	return sys->sprint("%04d-%02d-%02d", tm.year + 1900, tm.mon + 1, tm.mday);
}

ymd_to_days(d: string): int
{
	if(len d < 10) return 0;
	return int d[0:4] * 365 + (int d[5:7] - 1) * 30 + int d[8:10];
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

fmt_nzd(v: real): string
{
	neg := 0;
	if(v < 0.0){ neg = 1; v = -v; }
	iv := int v;
	s := "NZ$" + fmt_commas(iv);
	if(neg) return "-" + s;
	return s;
}

fmt_signed_nzd(v: real): string
{
	if(v >= 0.0) return "+" + fmt_nzd(v);
	return fmt_nzd(v);
}

fmt_signed_pct(v: real): string
{
	if(v >= 0.0) return sys->sprint("+%.2f%%", v);
	return sys->sprint("%.2f%%", v);
}

# Real (inflation-adjusted) return: ((1 + nom) / (1 + infl) - 1) * 100
calc_real_return_pct(nom_pct, infl_pct: real): real
{
	rn := nom_pct / 100.0;
	ri := infl_pct / 100.0;
	if(1.0 + ri <= 0.01)
		return nom_pct;
	return (((1.0 + rn) / (1.0 + ri)) - 1.0) * 100.0;
}

read_text_file(path: string, maxb: int): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil) return "";
	buf := array[maxb] of byte;
	tot := 0;
	while(tot < maxb){
		n := sys->read(fd, buf[tot:], maxb - tot);
		if(n <= 0) break;
		tot += n;
	}
	if(tot <= 0) return "";
	return string buf[0:tot];
}

mount_peer(addrfile, mntpt: string): int
{
	addr := trim_str(read_text_file(addrfile, 256));
	if(addr == "") return 0;
	sys->unmount(nil, mntpt);
	(ok, c) := sys->dial(addr, nil);
	if(ok < 0) return 0;
	if(sys->mount(c.dfd, nil, mntpt, Sys->MREPL, nil) < 0)
		return 0;
	return 1;
}

split_lines(s: string): array of string
{
	acc: list of string;
	cur := "";
	for(i := 0; i < len s; i++){
		ch := s[i];
		if(ch == '\r') continue;
		if(ch == '\n'){
			acc = cur :: acc;
			cur = "";
		} else {
			cur[len cur] = ch;
		}
	}
	if(cur != "")
		acc = cur :: acc;
	n := len acc;
	arr := array[n] of string;
	for(k := n - 1; k >= 0; k--){
		arr[k] = hd acc;
		acc = tl acc;
	}
	return arr;
}

# --- Data Collection (9P Peers + Offline TSV Fallbacks) ---

collect_worker(outc: chan of ref ReportData)
{
	sys->pctl(Sys->FORKFD | Sys->FORKNS, nil);
	outc <-= collect_all();
}

collect_all(): ref ReportData
{
	r := ref ReportData;
	r.gen_date = today_ymd();
	r.gen_ym = r.gen_date[0:7];
	r.src_nw = "offline";
	r.src_sp = "offline";
	r.src_prop = "offline";
	r.src_fire = "offline";
	r.src_imp = "offline";
	r.src_vt = "offline";
	r.src_inf = "offline";
	r.src_fx = "offline";
	r.nw_snaps = array[0] of ref NwSnap;
	r.nw_comps = array[0] of ref CompRow;
	r.nw_miles = array[0] of ref MileRow;
	r.sp_months = array[0] of ref SpendMonth;
	r.sp_cats = array[0] of ref SpendCat;
	r.props = array[0] of ref PropRow;
	r.cpi_pct = 3.0;
	r.fx_aud = 0.90; r.fx_usd = 0.58; r.fx_eur = 0.53; r.fx_chf = 0.50; r.fx_gbp = 0.45;

	# 1. NZ Inflation (/mnt/inflation -> fallback /usr/inferno/lib/nz_inflation.tsv)
	if(mount_peer("/tmp/inflation.addr", "/mnt/inflation")){
		parse_inflation_summary(r, read_text_file("/mnt/inflation/summary", 8192));
		r.src_inf = "live 9P";
	} else {
		txt := read_text_file("/usr/inferno/lib/nz_inflation.tsv", 65536);
		if(txt != ""){
			parse_inflation_tsv(r, txt);
			r.src_inf = "cached TSV";
		}
	}

	# 2. Currency FX (/mnt/currency -> fallback /mnt/vt -> /usr/inferno/lib/fx_rates.tsv)
	if(mount_peer("/tmp/currency.addr", "/mnt/currency")){
		parse_fx_rates(r, read_text_file("/mnt/currency/rates", 4096));
		r.src_fx = "live 9P";
	} else {
		fxtxt := read_text_file("/usr/inferno/lib/fx_rates.tsv", 4096);
		if(fxtxt != ""){
			parse_fx_rates(r, fxtxt);
			r.src_fx = "cached TSV";
		}
	}

	# 3. Net Worth (/mnt/networth -> fallback /usr/inferno/lib/networth.tsv)
	if(mount_peer("/tmp/networth.addr", "/mnt/networth")){
		parse_nw_history(r, read_text_file("/mnt/networth/history", 65536));
		parse_nw_components(r, read_text_file("/mnt/networth/components", 8192));
		parse_nw_milestones(r, read_text_file("/mnt/networth/milestones", 8192));
		r.src_nw = "live 9P";
	} else {
		nwtxt := read_text_file("/usr/inferno/lib/networth.tsv", 65536);
		if(nwtxt != ""){
			parse_nw_history(r, nwtxt);
			r.src_nw = "cached TSV";
		}
	}
	compute_nw_deltas(r);

	# 4. Spending & Savings (/mnt/spend)
	if(mount_peer("/tmp/spend.addr", "/mnt/spend")){
		parse_spend_summary(r, read_text_file("/mnt/spend/summary", 8192));
		parse_spend_months(r, read_text_file("/mnt/spend/monthly", 32768));
		parse_spend_cats(r, read_text_file("/mnt/spend/categories", 16384));
		r.src_sp = "live 9P";
	}

	# 5. Property (/mnt/property -> fallback /usr/inferno/lib/property_history.tsv)
	if(mount_peer("/tmp/property.addr", "/mnt/property")){
		parse_prop_live(r, read_text_file("/mnt/property/summary", 8192), read_text_file("/mnt/property/history", 65536));
		r.src_prop = "live 9P";
	} else {
		phtxt := read_text_file("/usr/inferno/lib/property_history.tsv", 65536);
		if(phtxt != ""){
			parse_prop_live(r, "", phtxt);
			r.src_prop = "cached TSV";
		}
	}

	# 6. Vanguard VT (/mnt/vt)
	if(mount_peer("/tmp/vt.addr", "/mnt/vt")){
		parse_vt_summary(r, read_text_file("/mnt/vt/summary", 4096));
		r.src_vt = "live 9P";
	}

	# 7. FIRE (/mnt/fire)
	if(mount_peer("/tmp/fire.addr", "/mnt/fire")){
		parse_fire_summary(r, read_text_file("/mnt/fire/summary", 4096));
		r.src_fire = "live 9P";
	}

	# 8. Improv (/mnt/improv)
	if(mount_peer("/tmp/improv.addr", "/mnt/improv")){
		r.imp_scens = trim_str(read_text_file("/mnt/improv/scenarios", 4096));
		r.src_imp = "live 9P";
	}

	r.md_text = render_markdown(r);
	r.md_lines = split_lines(r.md_text);
	return r;
}

parse_inflation_summary(r: ref ReportData, txt: string)
{
	lines := split_lines(txt);
	for(i := 0; i < len lines; i++){
		(nf, fl) := sys->tokenize(lines[i], "\t");
		if(nf < 2) continue;
		k := trim_str(hd fl);
		v := trim_str(hd tl fl);
		case k {
		"period"       => r.cpi_period = v;
		"rate_pct"     => r.cpi_pct = real v;
		"qoq_delta_pp" => r.cpi_qoq = real v;
		"avg_5y_pct"   => r.cpi_5y = real v;
		"avg_10y_pct"  => r.cpi_10y = real v;
		}
	}
}

parse_inflation_tsv(r: ref ReportData, txt: string)
{
	lines := split_lines(txt);
	vals: list of real;
	last_p := "";
	prev_v := 0.0;
	last_v := 0.0;
	for(i := 0; i < len lines; i++){
		ln := trim_str(lines[i]);
		if(ln == "" || ln[0] == '#') continue;
		(nf, fl) := sys->tokenize(ln, "\t");
		if(nf >= 2){
			prev_v = last_v;
			last_p = trim_str(hd fl);
			last_v = real trim_str(hd tl fl);
			vals = last_v :: vals;
		}
	}
	if(last_p != ""){
		r.cpi_period = last_p;
		r.cpi_pct = last_v;
		if(prev_v > 0.0)
			r.cpi_qoq = last_v - prev_v;
		s5 := 0.0; c5 := 0;
		s10 := 0.0; c10 := 0;
		for(l := vals; l != nil; l = tl l){
			if(c5 < 20){ s5 += hd l; c5++; }
			if(c10 < 40){ s10 += hd l; c10++; }
		}
		if(c5 > 0) r.cpi_5y = s5 / real c5;
		if(c10 > 0) r.cpi_10y = s10 / real c10;
	}
}

parse_fx_rates(r: ref ReportData, txt: string)
{
	lines := split_lines(txt);
	for(i := 0; i < len lines; i++){
		(nf, fl) := sys->tokenize(lines[i], " \t");
		if(nf < 2) continue;
		k := hd fl;
		v := hd tl fl;
		if(k == "#"){
			for(l := fl; l != nil; l = tl l){
				tok := hd l;
				if(len tok > 5 && tok[0:5] == "date=")
					r.fx_date = tok[5:];
			}
			continue;
		}
		case k {
		"AUD" => r.fx_aud = real v;
		"USD" => r.fx_usd = real v;
		"EUR" => r.fx_eur = real v;
		"CHF" => r.fx_chf = real v;
		"GBP" => r.fx_gbp = real v;
		}
	}
}

parse_nw_history(r: ref ReportData, txt: string)
{
	lines := split_lines(txt);
	acc: list of ref NwSnap;
	for(i := 0; i < len lines; i++){
		ln := trim_str(lines[i]);
		if(ln == "" || ln[0] == '#') continue;
		(nf, fl) := sys->tokenize(ln, "\t");
		if(nf < 7) continue;
		fa := array[nf] of string;
		for(k := 0; k < nf; k++){ fa[k] = hd fl; fl = tl fl; }
		inv := 0.0; prop := 0.0;
		if(nf >= 9){
			inv = real fa[1] + real fa[2] + real fa[3] + real fa[4] + real fa[5] + real fa[6];
			prop = real fa[7] + real fa[8];
		} else {
			inv = real fa[1] + real fa[2] + real fa[3] + real fa[4];
			prop = real fa[5] + real fa[6];
		}
		acc = ref NwSnap(fa[0], inv, prop, inv + prop) :: acc;
	}
	n := len acc;
	arr := array[n] of ref NwSnap;
	for(k := n - 1; k >= 0; k--){
		arr[k] = hd acc;
		acc = tl acc;
	}
	r.nw_snaps = arr;
}

parse_nw_components(r: ref ReportData, txt: string)
{
	lines := split_lines(txt);
	acc: list of ref CompRow;
	for(i := 0; i < len lines; i++){
		ln := trim_str(lines[i]);
		if(ln == "" || ln[0] == '#') continue;
		(nf, fl) := sys->tokenize(ln, "\t");
		if(nf < 4) continue;
		fa := array[nf] of string;
		for(k := 0; k < nf; k++){ fa[k] = hd fl; fl = tl fl; }
		acc = ref CompRow(fa[0], real fa[1], fa[2], real fa[3]) :: acc;
	}
	n := len acc;
	arr := array[n] of ref CompRow;
	for(k := n - 1; k >= 0; k--){
		arr[k] = hd acc;
		acc = tl acc;
	}
	r.nw_comps = arr;
}

parse_nw_milestones(r: ref ReportData, txt: string)
{
	lines := split_lines(txt);
	acc: list of ref MileRow;
	for(i := 0; i < len lines; i++){
		ln := trim_str(lines[i]);
		if(ln == "" || ln[0] == '#') continue;
		(nf, fl) := sys->tokenize(ln, "\t");
		if(nf < 5) continue;
		fa := array[nf] of string;
		for(k := 0; k < nf; k++){ fa[k] = hd fl; fl = tl fl; }
		acc = ref MileRow(fa[0], real fa[1], real fa[2], real fa[3], fa[4]) :: acc;
	}
	n := len acc;
	arr := array[n] of ref MileRow;
	for(k := n - 1; k >= 0; k--){
		arr[k] = hd acc;
		acc = tl acc;
	}
	r.nw_miles = arr;
}

find_snap_days_ago(snaps: array of ref NwSnap, target_days: int): ref NwSnap
{
	n := len snaps;
	if(n == 0) return nil;
	if(n == 1) return snaps[0];
	latest_d := ymd_to_days(snaps[n - 1].date);
	want := latest_d - target_days;
	best := snaps[0];
	best_diff := 999999;
	for(i := 0; i < n - 1; i++){
		d := ymd_to_days(snaps[i].date) - want;
		if(d < 0) d = -d;
		if(d < best_diff){
			best_diff = d;
			best = snaps[i];
		}
	}
	return best;
}

compute_nw_deltas(r: ref ReportData)
{
	n := len r.nw_snaps;
	if(n == 0) return;
	cur := r.nw_snaps[n - 1];
	r.nw_cur = cur.tot;
	r.nw_inv = cur.inv;
	r.nw_prop = cur.prop;

	s1m := find_snap_days_ago(r.nw_snaps, 30);
	if(s1m != nil){
		r.nw_1m_dt = s1m.date;
		r.nw_1m_val = s1m.tot;
		r.nw_1m_nom_d = cur.tot - s1m.tot;
		if(s1m.tot > 0.0){
			r.nw_1m_nom_p = (r.nw_1m_nom_d / s1m.tot) * 100.0;
			r.nw_1m_real_p = calc_real_return_pct(r.nw_1m_nom_p, r.cpi_pct / 12.0);
		}
	}

	s12 := find_snap_days_ago(r.nw_snaps, 365);
	if(s12 != nil){
		r.nw_12_dt = s12.date;
		r.nw_12_val = s12.tot;
		r.nw_12_nom_d = cur.tot - s12.tot;
		if(s12.tot > 0.0){
			r.nw_12_nom_p = (r.nw_12_nom_d / s12.tot) * 100.0;
			r.nw_12_real_p = calc_real_return_pct(r.nw_12_nom_p, r.cpi_pct);
			r.nw_12_real_d = s12.tot * (r.nw_12_real_p / 100.0);
		}
	}
}

parse_spend_summary(r: ref ReportData, txt: string)
{
	lines := split_lines(txt);
	for(i := 0; i < len lines; i++){
		(nf, fl) := sys->tokenize(lines[i], "\t");
		if(nf < 2) continue;
		k := trim_str(hd fl);
		v := trim_str(hd tl fl);
		case k {
		"last_month"        => r.sp_last_mo = v;
		"fire_annual_spend" => r.sp_ann = real v;
		"fire_monthly_spend"=> r.sp_mo = real v;
		"income_annual"     => r.sp_inc_ann = real v;
		"savings_rate_pct"  => r.sp_sav_pct = real v;
		}
	}
}

parse_spend_months(r: ref ReportData, txt: string)
{
	lines := split_lines(txt);
	acc: list of ref SpendMonth;
	for(i := 0; i < len lines; i++){
		ln := trim_str(lines[i]);
		if(ln == "" || ln[0] == '#') continue;
		(nf, fl) := sys->tokenize(ln, "\t");
		if(nf < 7) continue;
		fa := array[nf] of string;
		for(k := 0; k < nf; k++){ fa[k] = hd fl; fl = tl fl; }
		acc = ref SpendMonth(fa[0], real fa[1], real fa[2], real fa[3], real fa[4], real fa[5], int fa[6]) :: acc;
	}
	n := len acc;
	arr := array[n] of ref SpendMonth;
	for(k := n - 1; k >= 0; k--){
		arr[k] = hd acc;
		acc = tl acc;
	}
	r.sp_months = arr;
}

parse_spend_cats(r: ref ReportData, txt: string)
{
	lines := split_lines(txt);
	acc: list of ref SpendCat;
	for(i := 0; i < len lines; i++){
		ln := trim_str(lines[i]);
		if(ln == "" || ln[0] == '#') continue;
		(nf, fl) := sys->tokenize(ln, "\t");
		if(nf < 6) continue;
		fa := array[nf] of string;
		for(k := 0; k < nf; k++){ fa[k] = hd fl; fl = tl fl; }
		acc = ref SpendCat(fa[0], fa[1], real fa[2], real fa[3], real fa[4], real fa[5]) :: acc;
	}
	n := len acc;
	arr := array[n] of ref SpendCat;
	for(k := n - 1; k >= 0; k--){
		arr[k] = hd acc;
		acc = tl acc;
	}
	r.sp_cats = arr;
}

parse_prop_live(r: ref ReportData, sumtxt, histtxt: string)
{
	# Extract unique property keys & latest / 1M / 12M estimates from history TSV
	lines := split_lines(histtxt);
	keys: list of string;
	for(i := 0; i < len lines; i++){
		ln := trim_str(lines[i]);
		if(ln == "" || ln[0] == '#') continue;
		(nf, fl) := sys->tokenize(ln, "\t");
		if(nf < 7) continue;
		k := hd tl fl;
		dup := 0;
		for(l := keys; l != nil; l = tl l)
			if(hd l == k) dup = 1;
		if(!dup) keys = k :: keys;
	}
	np := len keys;
	arr := array[np] of ref PropRow;
	idx := np - 1;
	for(l := keys; l != nil; l = tl l){
		pk := hd l;
		latest_v := 0.0;
		latest_d := 0;
		for(i = 0; i < len lines; i++){
			ln := trim_str(lines[i]);
			if(ln == "" || ln[0] == '#') continue;
			(nf, fl) := sys->tokenize(ln, "\t");
			if(nf < 7) continue;
			fa := array[nf] of string;
			for(j := 0; j < nf; j++){ fa[j] = hd fl; fl = tl fl; }
			if(fa[1] != pk) continue;
			d := ymd_to_days(fa[0]);
			v := real fa[6];
			if(d >= latest_d && v > 0.0){
				latest_d = d;
				latest_v = v;
			}
		}
		v1m := latest_v; best1m := 999999;
		v12 := latest_v; best12 := 999999;
		for(i = 0; i < len lines; i++){
			ln := trim_str(lines[i]);
			if(ln == "" || ln[0] == '#') continue;
			(nf, fl) := sys->tokenize(ln, "\t");
			if(nf < 7) continue;
			fa := array[nf] of string;
			for(j := 0; j < nf; j++){ fa[j] = hd fl; fl = tl fl; }
			if(fa[1] != pk) continue;
			d := ymd_to_days(fa[0]);
			v := real fa[6];
			if(v <= 0.0) continue;
			d1m := d - (latest_d - 30); if(d1m < 0) d1m = -d1m;
			if(d1m < best1m){ best1m = d1m; v1m = v; }
			d12 := d - (latest_d - 365); if(d12 < 0) d12 = -d12;
			if(d12 < best12){ best12 = d12; v12 = v; }
		}
		arr[idx--] = ref PropRow(pk, pk, latest_v, 0.0, v1m, v12);
		r.prop_total += latest_v;
	}
	# Override total from /mnt/property/summary if present
	slines := split_lines(sumtxt);
	for(i = 0; i < len slines; i++){
		(nf, fl) := sys->tokenize(slines[i], "\t");
		if(nf >= 2 && hd fl == "total_realistic")
			r.prop_total = real hd tl fl;
	}
	r.props = arr;
}

parse_vt_summary(r: ref ReportData, txt: string)
{
	lines := split_lines(txt);
	for(i := 0; i < len lines; i++){
		(nf, fl) := sys->tokenize(lines[i], "\t");
		if(nf < 2) continue;
		k := trim_str(hd fl);
		v := trim_str(hd tl fl);
		if(k == "price") r.vt_price = v;
		else if(k == "change_pct") r.vt_chg_pct = v;
	}
}

parse_fire_summary(r: ref ReportData, txt: string)
{
	lines := split_lines(txt);
	for(i := 0; i < len lines; i++){
		(nf, fl) := sys->tokenize(lines[i], "\t");
		if(nf < 2) continue;
		k := trim_str(hd fl);
		v := trim_str(hd tl fl);
		case k {
		"stock_growth"    => r.fire_growth = v;
		"inflation"       => r.fire_infl = v;
		"real_growth"     => r.fire_real = v;
		"withdrawal_rate" => r.fire_wr = v;
		"annual_spend"    => r.fire_spend = v;
		"p1_first_batch"     => r.fire_b1_p1 = v;
		"p2_first_batch"     => r.fire_b1_p2 = v;
		"p1_all_investments" => r.fire_ba_p1 = v;
		"p2_all_investments" => r.fire_ba_p2 = v;
		}
	}
}

count_live_str(r: ref ReportData): string
{
	live := 0;
	srcs := array[] of { r.src_nw, r.src_sp, r.src_prop, r.src_fire, r.src_imp, r.src_vt, r.src_inf, r.src_fx };
	for(i := 0; i < len srcs; i++)
		if(srcs[i] == "live 9P") live++;
	return sys->sprint("%d/8 peers", live);
}

# --- Markdown Report Generator ---

render_markdown(r: ref ReportData): string
{
	md := sys->sprint("# Financial Progress Report — %s\n\n", r.gen_ym);
	md += sys->sprint("*Generated on %s via Inferno64 Finance 9P Mesh (Real returns adjusted for NZ CPI %.2f%% YoY)*\n\n",
		r.gen_date, r.cpi_pct);

	# 1. Executive Snapshot
	md += "## 1. Executive Snapshot (Nominal & Real)\n\n";
	md += "| Metric | Current | Last Month (1M) | Last 12 Months (12M) |\n";
	md += "| :--- | ---: | ---: | ---: |\n";
	if(r.nw_cur > 0.0){
		md += sys->sprint("| **Total Net Worth (Nominal)** | **%s** | %s (%s) | %s (%s) |\n",
			fmt_nzd(r.nw_cur),
			fmt_signed_nzd(r.nw_1m_nom_d), fmt_signed_pct(r.nw_1m_nom_p),
			fmt_signed_nzd(r.nw_12_nom_d), fmt_signed_pct(r.nw_12_nom_p));
		md += sys->sprint("| **Total Net Worth (Real, CPI-adj)** | **%s** | %s real | **%s (%s real)** |\n",
			fmt_nzd(r.nw_cur),
			fmt_signed_pct(r.nw_1m_real_p),
			fmt_signed_nzd(r.nw_12_real_d), fmt_signed_pct(r.nw_12_real_p));
		inv_p := 0.0; prop_p := 0.0;
		if(r.nw_cur > 0.0){
			inv_p = (r.nw_inv / r.nw_cur) * 100.0;
			prop_p = (r.nw_prop / r.nw_cur) * 100.0;
		}
		md += sys->sprint("| Investments & Liquid | %s (%.1f%%) | — | — |\n", fmt_nzd(r.nw_inv), inv_p);
		md += sys->sprint("| Property Equity | %s (%.1f%%) | — | — |\n", fmt_nzd(r.nw_prop), prop_p);
	}
	if(r.sp_ann > 0.0){
		lm_exp := "—";
		lm_sav := "—";
		if(len r.sp_months > 0){
			lm := r.sp_months[0];
			lm_exp = fmt_nzd(lm.expense);
			lm_sav = sys->sprint("%.1f%%", lm.sav_pct);
		}
		md += sys->sprint("| FIRE Spending | %s/mo | %s (%s) | %s/yr |\n",
			fmt_nzd(r.sp_mo), lm_exp, r.sp_last_mo, fmt_nzd(r.sp_ann));
		md += sys->sprint("| Savings Rate | %.1f%% | %s | %.1f%% avg |\n",
			r.sp_sav_pct, lm_sav, r.sp_sav_pct);
	}
	md += sys->sprint("| NZ CPI Inflation (YoY) | %.2f%% (%s) | %+.2f pp QoQ | 5Y avg %.2f%% |\n",
		r.cpi_pct, r.cpi_period, r.cpi_qoq, r.cpi_5y);
	if(r.fire_real != "")
		md += sys->sprint("| FIRE Real Growth / Runway | %s | P1: %s | All: %s |\n",
			r.fire_real, r.fire_b1_p1, r.fire_ba_p1);
	md += "\n";

	# 2. Last Month Deep Dive
	md += "## 2. Last Month Progress\n\n";
	if(r.nw_cur > 0.0 && r.nw_1m_dt != ""){
		md += sys->sprint("- **Net Worth (%s -> latest)**: %s (%s nominal, **%s real** after monthly CPI).\n",
			r.nw_1m_dt, fmt_signed_nzd(r.nw_1m_nom_d), fmt_signed_pct(r.nw_1m_nom_p), fmt_signed_pct(r.nw_1m_real_p));
	}
	if(len r.sp_months > 0){
		lm := r.sp_months[0];
		md += sys->sprint("- **Cashflow (%s)**: Income %s | FIRE Spend %s | Net Saved %s (**%.1f%% savings rate**) | Invested %s.\n",
			lm.month, fmt_nzd(lm.income), fmt_nzd(lm.expense), fmt_nzd(lm.net), lm.sav_pct, fmt_nzd(lm.invest));
	}
	if(len r.sp_cats > 0){
		md += "\n### Top Expense Categories (Last Month vs Monthly Average)\n\n";
		md += "| Category | Last Month | 12M Monthly Avg | Annualized | % of Spend |\n";
		md += "| :--- | ---: | ---: | ---: | ---: |\n";
		shown := 0;
		for(i := 0; i < len r.sp_cats && shown < 10; i++){
			c := r.sp_cats[i];
			if(c.rtype != "expense") continue;
			md += sys->sprint("| %s | %s | %s | %s | %.1f%% |\n",
				c.cat, fmt_nzd(c.last_mo), fmt_nzd(c.annual / 12.0), fmt_nzd(c.annual), c.pct);
			shown++;
		}
		md += "\n";
	} else {
		md += "\n*Start `wm/spend` with loaded CSVs to include monthly category spending.*\n\n";
	}

	# 3. Last 12 Months Trend
	md += "## 3. Last 12 Months Progress (Real Return Adjusted)\n\n";
	if(r.nw_cur > 0.0 && r.nw_12_dt != ""){
		md += sys->sprint("- **12M Nominal Gain (%s -> latest)**: %s (%s)\n",
			r.nw_12_dt, fmt_signed_nzd(r.nw_12_nom_d), fmt_signed_pct(r.nw_12_nom_p));
		md += sys->sprint("- **12M Real Gain (adjusted for %.2f%% NZ CPI)**: **%s (%s)**\n\n",
			r.cpi_pct, fmt_signed_nzd(r.nw_12_real_d), fmt_signed_pct(r.nw_12_real_p));
	}
	if(len r.sp_months > 0){
		md += "### Month-by-Month Cashflow (Trailing 12 Months)\n\n";
		md += "| Month | Income | FIRE Spending | Net Saved | Savings % | Invested |\n";
		md += "| :--- | ---: | ---: | ---: | ---: | ---: |\n";
		lim := len r.sp_months;
		if(lim > 12) lim = 12;
		tot_inc := 0.0; tot_exp := 0.0; tot_net := 0.0; tot_inv := 0.0;
		for(i := 0; i < lim; i++){
			m := r.sp_months[i];
			tot_inc += m.income; tot_exp += m.expense; tot_net += m.net; tot_inv += m.invest;
			md += sys->sprint("| %s | %s | %s | %s | %.1f%% | %s |\n",
				m.month, fmt_nzd(m.income), fmt_nzd(m.expense), fmt_nzd(m.net), m.sav_pct, fmt_nzd(m.invest));
		}
		avg_sav := 0.0;
		if(tot_inc > 0.0) avg_sav = (tot_net / tot_inc) * 100.0;
		md += sys->sprint("| **%dM Total** | **%s** | **%s** | **%s** | **%.1f%%** | **%s** |\n\n",
			lim, fmt_nzd(tot_inc), fmt_nzd(tot_exp), fmt_nzd(tot_net), avg_sav, fmt_nzd(tot_inv));
	}

	# 4. Milestones
	if(len r.nw_miles > 0){
		md += "## 4. Milestones & Multi-Currency Progress\n\n";
		md += "| Milestone | Target (NZD) | Progress | Gap / Surplus | Status |\n";
		md += "| :--- | ---: | ---: | ---: | :--- |\n";
		for(i := 0; i < len r.nw_miles; i++){
			m := r.nw_miles[i];
			pct := 0.0;
			if(m.target > 0.0) pct = (m.cur / m.target) * 100.0;
			gs := fmt_nzd(m.gap) + " to go";
			if(m.gap <= 0.0) gs = "+" + fmt_nzd(-m.gap) + " surplus";
			md += sys->sprint("| %s | %s | %.1f%% | %s | %s |\n",
				m.name, fmt_nzd(m.target), pct, gs, m.status);
		}
		md += "\n";
	}

	# 5. Property & Macro Context
	md += "## 5. Property, Market & Macro Context\n\n";
	if(len r.props > 0){
		md += "| Property | Current Est | 1M Change | 12M Change |\n";
		md += "| :--- | ---: | ---: | ---: |\n";
		for(i := 0; i < len r.props; i++){
			pr := r.props[i];
			md += sys->sprint("| %s | %s | %s | %s |\n",
				pr.key, fmt_nzd(pr.est), fmt_signed_nzd(pr.est - pr.est1m), fmt_signed_nzd(pr.est - pr.est12));
		}
		md += "\n";
	}
	md += sys->sprint("- **NZ CPI**: %.2f%% YoY (%s, 5Y avg %.2f%%, 10Y avg %.2f%%, RBNZ target 1%%–3%%)\n",
		r.cpi_pct, r.cpi_period, r.cpi_5y, r.cpi_10y);
	if(r.fx_usd > 0.0)
		md += sys->sprint("- **ECB FX (%s)**: 1 AUD = %.4f NZD | 1 USD = %.4f NZD | 1 EUR = %.4f NZD | 1 CHF = %.4f NZD | 1 GBP = %.4f NZD\n",
			r.fx_date, 1.0 / r.fx_aud, 1.0 / r.fx_usd, 1.0 / r.fx_eur, 1.0 / r.fx_chf, 1.0 / r.fx_gbp);
	if(r.vt_price != "")
		md += sys->sprint("- **Vanguard VT**: $%s USD (%s%%)\n", r.vt_price, r.vt_chg_pct);
	md += "\n";

	# 6. FIRE & Improv Outlook
	if(r.fire_growth != "" || r.imp_scens != ""){
		md += "## 6. FIRE & Improv Model Outlook\n\n";
		if(r.fire_growth != ""){
			sp_s := r.fire_spend;
			if(real sp_s > 0.0) sp_s = fmt_nzd(real sp_s) + "/yr";
			md += sys->sprint("- **Assumptions**: Stock Growth %s | Inflation %s | Real Growth **%s** | Withdrawal %s | Annual Spend %s\n",
				r.fire_growth, r.fire_infl, r.fire_real, r.fire_wr, sp_s);
		}
		if(r.fire_b1_p1 != "")
			md += sys->sprint("- **Runway**: 1st Batch (P1: %s, P2: %s) | All Investments (P1: %s, P2: %s)\n",
				r.fire_b1_p1, r.fire_b1_p2, r.fire_ba_p1, r.fire_ba_p2);
		md += "\n";
	}

	# 7. Data Provenance
	md += "## 7. Data Sources\n\n";
	md += sys->sprint("- Net Worth: `%s` | Spending: `%s` | Property: `%s` | FIRE: `%s` | Improv: `%s` | VT: `%s` | NZ CPI: `%s` | FX: `%s`\n",
		r.src_nw, r.src_sp, r.src_prop, r.src_fire, r.src_imp, r.src_vt, r.src_inf, r.src_fx);

	return md;
}

save_report(r: ref ReportData, custom_path: string): string
{
	if(r == nil || r.md_text == "")
		return nil;
	if(sys->stat(REPORTS_DIR).t0 < 0)
		sys->create(REPORTS_DIR, Sys->OREAD, Sys->DMDIR | 8r755);

	path := custom_path;
	if(path == "")
		path = sys->sprint("%s/financial_progress_%s.md", REPORTS_DIR, r.gen_ym);

	fd := sys->create(path, Sys->OWRITE, 8r664);
	if(fd == nil)
		return nil;
	b := array of byte r.md_text;
	if(sys->write(fd, b, len b) != len b)
		return nil;
	fd = nil;

	# Also update latest.md for quick access
	if(custom_path == ""){
		lfd := sys->create(LATEST_MD, Sys->OWRITE, 8r664);
		if(lfd != nil)
			sys->write(lfd, b, len b);
	}
	return path;
}

open_in_viewer(ctxt: ref Draw->Context, path: string)
{
	sys->pctl(Sys->NEWPGRP, nil);
	sh := load Sh Sh->PATH;
	if(sh != nil)
		sh->run(ctxt, "wm/pdf" :: path :: nil);
}

# --- 9P / Styx Filesystem (/mnt/progress + TCP 19990..19999) ---

start_progfs(mountpt: string): (ref Styxserver, chan of ref FsReq)
{
	styx = load Styx Styx->PATH;
	styxservers = load Styxservers Styxservers->PATH;
	styx->init();
	styxservers->init(styx);

	p := array[2] of ref Sys->FD;
	if(sys->pipe(p) < 0)
		raise "fail:pipe";
	navc := chan of ref Navop;
	reqc := chan of ref FsReq;
	spawn nav_loop(navc);
	(tchan, srv) := Styxserver.new(p[0], Navigator.new(navc), big QROOT);
	spawn styx_loop(tchan, srv, reqc);
	spawn mount_local(p[1], mountpt);
	spawn start_tcp_listener(navc, reqc);
	return (srv, reqc);
}

nav_loop(navc: chan of ref Navop)
{
	while((nav := <-navc) != nil)
		handle_nav(nav);
}

styx_loop(tchan: chan of ref Tmsg, srv: ref Styxserver, reqc: chan of ref FsReq)
{
	while((gm := <-tchan) != nil){
		pick m := gm {
		Readerror =>
			return;
		Read =>
			if(fs_closing){
				srv.reply(ref Rmsg.Error(m.tag, "shutting down"));
				continue;
			}
			reqc <-= ref FsReq(srv, gm);
		Write =>
			if(fs_closing){
				srv.reply(ref Rmsg.Error(m.tag, "shutting down"));
				continue;
			}
			reqc <-= ref FsReq(srv, gm);
		* =>
			srv.default(gm);
		}
	}
}

mount_local(fd: ref Sys->FD, mountpt: string)
{
	sys->mount(fd, nil, mountpt, Sys->MREPL, nil);
}

start_tcp_listener(navc: chan of ref Navop, reqc: chan of ref FsReq)
{
	c: Sys->Connection;
	addr := "";
	for(port := 19990; port < 20000; port++){
		a := sys->sprint("tcp!127.0.0.1!%d", port);
		(ok, lc) := sys->announce(a);
		if(ok >= 0){
			c = lc;
			addr = a;
			break;
		}
	}
	if(addr == "") return;
	bound_addr = addr;
	listen_cfd = c.cfd;
	listen_donec = chan of int;
	fd := sys->create(ADDR_FILE, Sys->OWRITE, 8r664);
	if(fd != nil){
		b := array of byte (addr + "\n");
		sys->write(fd, b, len b);
	}
	for(;;){
		(lok, nc) := sys->listen(c);
		if(lok < 0 || fs_closing) break;
		dfd := sys->open(nc.dir + "/data", Sys->ORDWR);
		if(dfd != nil){
			if(nc.cfd != nil) tcp_cfds = nc.cfd :: tcp_cfds;
			(tchan, tsrv) := Styxserver.new(dfd, Navigator.new(navc), big QROOT);
			dfd = nil;
			spawn styx_loop(tchan, tsrv, reqc);
		}
	}
	listen_donec <-= 1;
}

shutdown_progfs(mountpt: string)
{
	fs_closing = 1;
	sys->remove(ADDR_FILE);
	if(bound_addr != ""){
		sys->dial(bound_addr, nil);
		if(listen_donec != nil) <-listen_donec;
		bound_addr = "";
	}
	if(listen_cfd != nil){
		sys->fprint(listen_cfd, "hangup");
		listen_cfd = nil;
	}
	for(l := tcp_cfds; l != nil; l = tl l)
		if(hd l != nil) sys->fprint(hd l, "hangup");
	tcp_cfds = nil;
	sys->unmount(nil, mountpt);
	sys->sleep(50);
}

mk_dir(qpath: int): ref Sys->Dir
{
	d := ref Sys->zerodir;
	d.uid = "inferno";
	d.gid = "inferno";
	if(qpath == QROOT){
		d.name = ".";
		d.qid = Sys->Qid(big QROOT, 0, Sys->QTDIR);
		d.mode = Sys->DMDIR | 8r555;
	} else {
		d.name = FS_NAMES[qpath];
		d.qid = Sys->Qid(big qpath, 0, Sys->QTFILE);
		if(qpath == QCTL) d.mode = 8r666;
		else d.mode = 8r444;
	}
	return d;
}

handle_nav(nav: ref Navop)
{
	pick m := nav {
	Stat =>
		q := int m.path;
		if(q >= 0 && q < len FS_NAMES) m.reply <-= (mk_dir(q), nil);
		else m.reply <-= (nil, Styxservers->Enotfound);
	Walk =>
		if(int m.path != QROOT){ m.reply <-= (nil, Styxservers->Enotfound); return; }
		if(m.name == ".."){ m.reply <-= (mk_dir(QROOT), nil); return; }
		for(i := 1; i < len FS_NAMES; i++)
			if(FS_NAMES[i] == m.name){ m.reply <-= (mk_dir(i), nil); return; }
		m.reply <-= (nil, Styxservers->Enotfound);
	Readdir =>
		if(int m.path != QROOT){ m.reply <-= (nil, nil); return; }
		start := m.offset;
		cnt := m.count;
		for(i := start; i < len FS_NAMES - 1 && cnt > 0; i++){
			m.reply <-= (mk_dir(i + 1), nil);
			cnt--;
		}
		m.reply <-= (nil, nil);
	}
}

format_file(qpath: int): string
{
	if(rep == nil) return "";
	case qpath {
	QREPORT =>
		return rep.md_text;
	QSUMMARY =>
		out := sys->sprint("date\t%s\n", rep.gen_date);
		out += sys->sprint("networth_nzd\t%.0f\n", rep.nw_cur);
		out += sys->sprint("nw_1m_nom_pct\t%.2f\n", rep.nw_1m_nom_p);
		out += sys->sprint("nw_1m_real_pct\t%.2f\n", rep.nw_1m_real_p);
		out += sys->sprint("nw_12m_nom_pct\t%.2f\n", rep.nw_12_nom_p);
		out += sys->sprint("nw_12m_real_pct\t%.2f\n", rep.nw_12_real_p);
		out += sys->sprint("nw_12m_real_nzd\t%.0f\n", rep.nw_12_real_d);
		out += sys->sprint("cpi_pct\t%.2f\n", rep.cpi_pct);
		out += sys->sprint("savings_rate_pct\t%.1f\n", rep.sp_sav_pct);
		out += sys->sprint("report_path\t%s\n", saved_path);
		return out;
	* =>
		return "";
	}
}

emit_event(srv: ref Styxserver, msg: string)
{
	if(evwaiters != nil){
		r := hd evwaiters;
		evwaiters = tl evwaiters;
		srv.reply(ref Rmsg.Read(r.tag, array of byte msg));
		return;
	}
	evqueue = evqueue_append(evqueue, msg);
}

evqueue_append(l: list of string, s: string): list of string
{
	if(l == nil) return s :: nil;
	return hd l :: evqueue_append(tl l, s);
}

handle_fsreq(srv: ref Styxserver, gm: ref Tmsg): int
{
	if(gm == nil) return 0;
	pick m := gm {
	Read =>
		c := srv.getfid(m.fid);
		if(c == nil){ srv.reply(ref Rmsg.Error(m.tag, Styxservers->Ebadfid)); return 0; }
		if(c.qtype & Sys->QTDIR){ srv.default(gm); return 0; }
		q := int c.path;
		if(q == QEVENT){
			if(evqueue != nil){
				ev := hd evqueue; evqueue = tl evqueue;
				srv.reply(ref Rmsg.Read(m.tag, array of byte ev));
			} else {
				evwaiters = m :: evwaiters;
			}
			return 0;
		}
		srv.reply(styxservers->readbytes(m, array of byte format_file(q)));
		return 0;
	Write =>
		c := srv.getfid(m.fid);
		if(c == nil){ srv.reply(ref Rmsg.Error(m.tag, Styxservers->Ebadfid)); return 0; }
		if(int c.path != QCTL){ srv.reply(ref Rmsg.Error(m.tag, Styxservers->Eperm)); return 0; }
		(nf, fl) := sys->tokenize(trim_str(string m.data), " \t");
		if(nf >= 1){
			verb := hd fl;
			if(verb == "refresh" && !collecting){
				collecting = 1;
				status_msg = "Refreshing financial progress data...";
				spawn collect_worker(repc);
			} else if(verb == "save" && rep != nil){
				p := "";
				if(nf >= 2) p = hd tl fl;
				sp := save_report(rep, p);
				if(sp != nil){ saved_path = sp; status_msg = "Saved " + sp; }
			}
		}
		srv.reply(ref Rmsg.Write(m.tag, len m.data));
		return 1;
	* =>
		srv.default(gm);
		return 0;
	}
}

# --- Input & UI ---

in_rect(x, y: int, r: Rect): int
{
	return x >= r.min.x && x < r.max.x && y >= r.min.y && y < r.max.y;
}

clamp_scroll(win: ref Window)
{
	if(win.image == nil || rep == nil) return;
	vh := win.image.r.dy() - (HERO_H + KPI_H + TBAR_H + STAT_H);
	if(vh < 60) vh = 60;
	tot_h := len rep.md_lines * 18 + 24;
	if(active_tab == 0) tot_h = 520;
	maxs := tot_h - vh;
	if(maxs < 0) maxs = 0;
	if(scroll_y < 0) scroll_y = 0;
	if(scroll_y > maxs) scroll_y = maxs;
}

handle_click(win: ref Window, ctxt: ref Draw->Context, lx, ly: int)
{
	if(in_rect(lx, ly, r_btn_ref) && !collecting){
		collecting = 1;
		status_msg = "Refreshing all Finance 9P peers...";
		spawn collect_worker(repc);
		redraw(win);
		return;
	}
	if(in_rect(lx, ly, r_btn_save) && rep != nil){
		sp := save_report(rep, "");
		if(sp != nil){
			saved_path = sp;
			status_msg = "Saved " + sp + " (and latest.md)";
		}
		redraw(win);
		return;
	}
	if(in_rect(lx, ly, r_btn_view) && rep != nil){
		p := saved_path;
		if(p == "") p = save_report(rep, "");
		if(p != nil){
			saved_path = p;
			spawn open_in_viewer(ctxt, p);
			status_msg = "Opened " + p + " in wm/pdf";
		}
		redraw(win);
		return;
	}
	if(in_rect(lx, ly, r_btn_copy) && rep != nil){
		wmclient->snarfput(rep.md_text);
		status_msg = sys->sprint("Copied Markdown report (%d bytes) to clipboard", len rep.md_text);
		redraw(win);
		return;
	}
	if(in_rect(lx, ly, r_tab_ov)){
		active_tab = 0; scroll_y = 0; redraw(win); return;
	}
	if(in_rect(lx, ly, r_tab_md)){
		active_tab = 1; scroll_y = 0; redraw(win); return;
	}
}

handle_key(win: ref Window, ctxt: ref Draw->Context, c: int)
{
	case c {
	'q' or 'Q' or 17 =>
		shutdown_progfs(MOUNT_PT);
		win.wmctl("exit");
		exit;
	'r' or 'R' =>
		if(!collecting){
			collecting = 1;
			status_msg = "Refreshing all Finance 9P peers...";
			spawn collect_worker(repc);
			redraw(win);
		}
	's' or 'S' =>
		if(rep != nil){
			sp := save_report(rep, "");
			if(sp != nil){ saved_path = sp; status_msg = "Saved " + sp; }
			redraw(win);
		}
	'v' or 'V' =>
		if(rep != nil){
			p := saved_path;
			if(p == "") p = save_report(rep, "");
			if(p != nil){ saved_path = p; spawn open_in_viewer(ctxt, p); status_msg = "Opened " + p + " in wm/pdf"; }
			redraw(win);
		}
	(Keyboard->APP | 'c') or 3 =>
		if(rep != nil){
			wmclient->snarfput(rep.md_text);
			status_msg = "Copied Markdown report to clipboard";
			redraw(win);
		}
	'1' => active_tab = 0; scroll_y = 0; redraw(win);
	'2' => active_tab = 1; scroll_y = 0; redraw(win);
	'\t' => active_tab = 1 - active_tab; scroll_y = 0; redraw(win);
	Keyboard->Up or 'k' => scroll_y -= 36; clamp_scroll(win); redraw(win);
	Keyboard->Down or 'j' => scroll_y += 36; clamp_scroll(win); redraw(win);
	Keyboard->Pgup => scroll_y -= 240; clamp_scroll(win); redraw(win);
	Keyboard->Pgdown => scroll_y += 240; clamp_scroll(win); redraw(win);
	}
}

draw_btn(img: ref Image, x, y: int, lbl: string, primary: int): Rect
{
	bw := f_uibd.width(lbl) + 18;
	r := Rect((x, y), (x + bw, y + 28));
	bg := c_bg; bdr := c_border; fg := c_ink;
	if(primary){ bg = c_blue; bdr = c_blue; fg = c_bg; }
	img.draw(r, bg, nil, (0, 0));
	img.border(r, 1, bdr, (0, 0));
	img.text((x + 9, y + (28 - f_uibd.height) / 2), fg, (0, 0), f_uibd, lbl);
	return r;
}

redraw(win: ref Window)
{
	if(win.image == nil) return;
	w := win.image.r.dx();
	h := win.image.r.dy();
	if(w < 200 || h < 200) return;

	if(bufimg == nil || bufw != w || bufh != h){
		bufimg = display.newimage(Rect((0, 0), (w, h)), win.image.chans, 0, Draw->White);
		bufw = w; bufh = h;
	}
	if(bufimg == nil) return;

	bufimg.draw(bufimg.r, c_bg, nil, (0, 0));
	draw_hero(bufimg, w);
	draw_kpis(bufimg, w);
	draw_tabbar(bufimg, w);
	if(active_tab == 0)
		draw_overview(bufimg, w, h);
	else
		draw_md_preview(bufimg, w, h);
	draw_statusbar(bufimg, w, h);

	win.image.draw(win.image.r, bufimg, nil, (0, 0));
	display.image.flush(Draw->Flushnow);
}

draw_hero(img: ref Image, w: int)
{
	img.draw(Rect((0, 0), (w, HERO_H)), c_herobg, nil, (0, 0));
	img.draw(Rect((0, HERO_H - 1), (w, HERO_H)), c_border, nil, (0, 0));

	img.text((14, 12), c_ink, (0, 0), f_big, "Financial Progress Report");
	sub := "Last Month & Last 12 Months (Inflation-Adjusted Real Returns)";
	if(rep != nil)
		sub = sys->sprint("Period: %s  |  NZ CPI %.2f%% YoY  |  %s", rep.gen_ym, rep.cpi_pct, count_live_str(rep));
	img.text((14, 42), c_muted, (0, 0), f_ui, sub);

	rlbl := "Refresh";
	if(collecting) rlbl = "Loading...";
	rw := f_uibd.width(rlbl) + 18;
	cw := f_uibd.width("Copy MD") + 18;
	vw := f_uibd.width("Open Viewer") + 18;
	sw := f_uibd.width("Save MD") + 18;
	r_btn_ref  = draw_btn(img, w - 14 - rw, 12, rlbl, 0);
	r_btn_copy = draw_btn(img, r_btn_ref.min.x - 6 - cw, 12, "Copy MD", 0);
	r_btn_view = draw_btn(img, r_btn_copy.min.x - 6 - vw, 12, "Open Viewer", 0);
	r_btn_save = draw_btn(img, r_btn_view.min.x - 6 - sw, 12, "Save MD", 1);
}

draw_kpis(img: ref Image, w: int)
{
	y0 := HERO_H + 8;
	y1 := HERO_H + KPI_H - 6;
	pad := 14;
	gap := 10;
	cw := (w - pad * 2 - gap * 3) / 4;

	t1 := "Net Worth"; v1 := "—"; s1 := ""; c1 := c_ink;
	t2 := "12M Real Return"; v2 := "—"; s2 := ""; c2 := c_green;
	t3 := "1M Real Return"; v3 := "—"; s3 := ""; c3 := c_blue;
	t4 := "Savings Rate (12M)"; v4 := "—"; s4 := ""; c4 := c_green;

	if(rep != nil){
		if(rep.nw_cur > 0.0){
			v1 = fmt_nzd(rep.nw_cur);
			s1 = sys->sprint("Inv %s | Prop %s", fmt_nzd(rep.nw_inv), fmt_nzd(rep.nw_prop));
			v2 = fmt_signed_pct(rep.nw_12_real_p);
			s2 = sys->sprint("%s real (%s nom)", fmt_signed_nzd(rep.nw_12_real_d), fmt_signed_pct(rep.nw_12_nom_p));
			if(rep.nw_12_real_p < 0.0) c2 = c_red;
			v3 = fmt_signed_pct(rep.nw_1m_real_p);
			s3 = sys->sprint("%s (%s nom)", fmt_signed_nzd(rep.nw_1m_nom_d), fmt_signed_pct(rep.nw_1m_nom_p));
			if(rep.nw_1m_real_p < 0.0) c3 = c_red;
		}
		if(rep.sp_ann > 0.0){
			v4 = sys->sprint("%.1f%%", rep.sp_sav_pct);
			s4 = sys->sprint("Spend %s/yr", fmt_nzd(rep.sp_ann));
			if(rep.sp_sav_pct < 15.0) c4 = c_red;
			else if(rep.sp_sav_pct < 30.0) c4 = c_amber;
		}
	}

	titles := array[] of { t1, t2, t3, t4 };
	vals   := array[] of { v1, v2, v3, v4 };
	subs   := array[] of { s1, s2, s3, s4 };
	cols   := array[] of { c1, c2, c3, c4 };

	for(i := 0; i < 4; i++){
		x0 := pad + i * (cw + gap);
		r := Rect((x0, y0), (x0 + cw, y1));
		img.draw(r, c_cardbg, nil, (0, 0));
		img.border(r, 1, c_border, (0, 0));
		img.text((x0 + 10, y0 + 6), c_muted, (0, 0), f_sm, titles[i]);
		img.text((x0 + 10, y0 + 22), cols[i], (0, 0), f_uibd, vals[i]);
		if(subs[i] != "")
			img.text((x0 + 10, y0 + 41), c_muted, (0, 0), f_sm, subs[i]);
	}
}

draw_tabbar(img: ref Image, w: int)
{
	y0 := HERO_H + KPI_H;
	y1 := y0 + TBAR_H;
	img.draw(Rect((0, y0), (w, y1)), c_barbg, nil, (0, 0));
	img.draw(Rect((0, y0), (w, y0 + 1)), c_border, nil, (0, 0));
	img.draw(Rect((0, y1 - 1), (w, y1)), c_border, nil, (0, 0));

	r_tab_ov = draw_btn(img, 14, y0 + 5, "Overview", active_tab == 0);
	r_tab_md = draw_btn(img, r_tab_ov.max.x + 8, y0 + 5, "Markdown Preview", active_tab == 1);

	if(saved_path != ""){
		lbl := "File: " + saved_path;
		lw := f_sm.width(lbl);
		if(w - 14 - lw > r_tab_md.max.x + 16)
			img.text((w - 14 - lw, y0 + (TBAR_H - f_sm.height) / 2), c_muted, (0, 0), f_sm, lbl);
	}
}

draw_overview(img: ref Image, w, h: int)
{
	y0 := HERO_H + KPI_H + TBAR_H + 10;
	y1 := h - STAT_H - 6;
	if(y1 - y0 < 60) return;

	if(rep == nil){
		img.text((16, y0 + 12), c_muted, (0, 0), f_ui, "Collecting financial data from 9P peers...");
		return;
	}

	pad := 14;
	gap := 12;
	cw := (w - pad * 2 - gap) / 2;
	lr := Rect((pad, y0), (pad + cw, y1));
	rr := Rect((lr.max.x + gap, y0), (w - pad, y1));

	# Left card: Last Month & 12M Real Return Summary
	img.draw(lr, c_cardbg, nil, (0, 0));
	img.border(lr, 1, c_border, (0, 0));
	img.text((lr.min.x + 12, lr.min.y + 10), c_ink, (0, 0), f_uibd, "Last Month vs Last 12 Months (Real)");
	ly := lr.min.y + 34;
	lh := 22;
	draw_kv_line(img, lr, ly, "1M Nominal NW Delta", fmt_signed_nzd(rep.nw_1m_nom_d) + " (" + fmt_signed_pct(rep.nw_1m_nom_p) + ")", c_ink); ly += lh;
	draw_kv_line(img, lr, ly, "1M Real Return (CPI-adj)", fmt_signed_pct(rep.nw_1m_real_p), c_blue); ly += lh;
	draw_kv_line(img, lr, ly, "12M Nominal NW Delta", fmt_signed_nzd(rep.nw_12_nom_d) + " (" + fmt_signed_pct(rep.nw_12_nom_p) + ")", c_ink); ly += lh;
	draw_kv_line(img, lr, ly, "12M Real Return (CPI-adj)", fmt_signed_nzd(rep.nw_12_real_d) + " (" + fmt_signed_pct(rep.nw_12_real_p) + ")", c_green); ly += lh + 6;

	img.draw(Rect((lr.min.x + 12, ly), (lr.max.x - 12, ly + 1)), c_grid, nil, (0, 0)); ly += 10;
	if(len rep.sp_months > 0){
		lm := rep.sp_months[0];
		draw_kv_line(img, lr, ly, "Last Month (" + lm.month + ") Spend", fmt_nzd(lm.expense), c_ink); ly += lh;
		draw_kv_line(img, lr, ly, "Last Month Savings Rate", sys->sprint("%.1f%% (%s saved)", lm.sav_pct, fmt_nzd(lm.net)), c_green); ly += lh;
	}
	if(rep.sp_ann > 0.0){
		draw_kv_line(img, lr, ly, "12M Annualized Spend", fmt_nzd(rep.sp_ann) + "/yr", c_ink); ly += lh;
		draw_kv_line(img, lr, ly, "12M Annualized Income", fmt_nzd(rep.sp_inc_ann) + "/yr", c_green); ly += lh;
	}
	if(rep.fire_real != ""){
		ly += 6;
		img.draw(Rect((lr.min.x + 12, ly), (lr.max.x - 12, ly + 1)), c_grid, nil, (0, 0)); ly += 10;
		draw_kv_line(img, lr, ly, "FIRE Real Stock Growth", rep.fire_real, c_blue); ly += lh;
		draw_kv_line(img, lr, ly, "FIRE Runway (P1 / P2)", rep.fire_ba_p1 + " / " + rep.fire_ba_p2, c_green);
	}

	# Right card: Milestones & Peer Provenance
	img.draw(rr, c_cardbg, nil, (0, 0));
	img.border(rr, 1, c_border, (0, 0));
	img.text((rr.min.x + 12, rr.min.y + 10), c_ink, (0, 0), f_uibd, "Milestones & Connected 9P Peers");
	ry := rr.min.y + 34;
	for(i := 0; i < len rep.nw_miles && ry + 20 < rr.max.y - 110; i++){
		m := rep.nw_miles[i];
		st := fmt_nzd(m.gap) + " to go";
		col := c_blue;
		if(m.gap <= 0.0){ st = "ACHIEVED (+" + fmt_nzd(-m.gap) + ")"; col = c_green; }
		draw_kv_line(img, rr, ry, m.name, st, col);
		ry += 20;
	}
	ry += 8;
	img.draw(Rect((rr.min.x + 12, ry), (rr.max.x - 12, ry + 1)), c_grid, nil, (0, 0)); ry += 10;
	draw_kv_line(img, rr, ry, "Net Worth / Spending", rep.src_nw + "  |  " + rep.src_sp, c_muted); ry += 18;
	draw_kv_line(img, rr, ry, "Property / FIRE / Improv", rep.src_prop + "  |  " + rep.src_fire + "  |  " + rep.src_imp, c_muted); ry += 18;
	draw_kv_line(img, rr, ry, "VT / NZ CPI / FX", rep.src_vt + "  |  " + rep.src_inf + "  |  " + rep.src_fx, c_muted);
}

draw_kv_line(img: ref Image, r: Rect, y: int, k, v: string, vcol: ref Image)
{
	if(y + f_sm.height > r.max.y - 6) return;
	img.text((r.min.x + 12, y), c_muted, (0, 0), f_sm, k);
	vw := f_smbd.width(v);
	vx := r.max.x - 12 - vw;
	if(vx < r.min.x + 140) vx = r.min.x + 140;
	img.text((vx, y), vcol, (0, 0), f_smbd, v);
}

draw_md_preview(img: ref Image, w, h: int)
{
	y0 := HERO_H + KPI_H + TBAR_H;
	y1 := h - STAT_H;
	if(y1 - y0 < 40) return;

	oldclip := img.clipr;
	img.clipr = Rect((0, y0), (w - SB_W, y1));

	if(rep == nil || len rep.md_lines == 0){
		img.text((16, y0 + 16), c_muted, (0, 0), f_ui, "No Markdown report generated yet.");
		img.clipr = oldclip;
		return;
	}

	lh := 18;
	n := len rep.md_lines;
	for(i := 0; i < n; i++){
		ry := y0 + 10 + i * lh - scroll_y;
		if(ry + lh < y0 || ry > y1) continue;
		ln := rep.md_lines[i];
		col := c_body;
		fnt := f_mono;
		if(len ln > 0 && ln[0] == '#'){
			col = c_blue;
			fnt = f_uibd;
		} else if(len ln > 0 && ln[0] == '|'){
			col = c_ink;
		}
		img.text((14, ry), col, (0, 0), fnt, ln);
	}
	img.clipr = oldclip;

	# Scrollbar
	tot_h := n * lh + 24;
	vh := y1 - y0;
	if(tot_h > vh && vh > 20){
		img.draw(Rect((w - SB_W, y0), (w, y1)), c_barbg, nil, (0, 0));
		th := vh * vh / tot_h;
		if(th < 24) th = 24;
		ty := y0 + scroll_y * (vh - th) / (tot_h - vh);
		img.draw(Rect((w - SB_W + 2, ty), (w - 2, ty + th)), c_border, nil, (0, 0));
	}
}

draw_statusbar(img: ref Image, w, h: int)
{
	y0 := h - STAT_H;
	img.draw(Rect((0, y0), (w, h)), c_barbg, nil, (0, 0));
	img.draw(Rect((0, y0), (w, y0 + 1)), c_border, nil, (0, 0));

	ty := y0 + (STAT_H - f_sm.height) / 2;
	img.text((12, ty), c_muted, (0, 0), f_sm, status_msg);
	hint := "R: Refresh   S: Save MD   V: Viewer   1/2: Tab   Q: Quit";
	hw := f_sm.width(hint);
	if(12 + f_sm.width(status_msg) + 20 + hw < w)
		img.text((w - 12 - hw, ty), c_muted, (0, 0), f_sm, hint);
}

# --- Self-Test (-t) ---

run_selftest()
{
	# Verify Fisher real return formula: (1.10 / 1.04 - 1) * 100 = 5.7692%
	rr := calc_real_return_pct(10.0, 4.0);
	if(rr < 5.76 || rr > 5.78){
		sys->fprint(sys->fildes(2), "FAIL: calc_real_return_pct(10, 4) expected 5.77, got %.4f\n", rr);
		raise "fail:test";
	}
	r := ref ReportData;
	r.gen_date = "2026-12-29";
	r.gen_ym = "2026-12";
	r.cpi_pct = 3.71;
	r.cpi_period = "2026-Q3";
	r.cpi_5y = 4.58;
	r.cpi_10y = 3.25;
	r.fx_date = "2026-12-28";
	r.fx_aud = 0.90; r.fx_usd = 0.58; r.fx_eur = 0.53; r.fx_chf = 0.50; r.fx_gbp = 0.45;
	r.nw_snaps = array[] of {
		ref NwSnap("2025-12-29", 500000.0, 500000.0, 1000000.0),
		ref NwSnap("2026-11-29", 580000.0, 500000.0, 1080000.0),
		ref NwSnap("2026-12-29", 600000.0, 500000.0, 1100000.0),
	};
	r.nw_comps = array[0] of ref CompRow;
	r.nw_miles = array[0] of ref MileRow;
	r.sp_months = array[0] of ref SpendMonth;
	r.sp_cats = array[0] of ref SpendCat;
	r.props = array[0] of ref PropRow;
	r.src_nw = "cached TSV"; r.src_sp = "offline"; r.src_prop = "offline";
	r.src_fire = "offline"; r.src_imp = "offline"; r.src_vt = "offline";
	r.src_inf = "cached TSV"; r.src_fx = "cached TSV";
	compute_nw_deltas(r);
	r.md_text = render_markdown(r);
	if(len r.md_text < 200 || r.nw_12_real_p < 6.0 || r.nw_12_real_p > 6.1){
		sys->fprint(sys->fildes(2), "FAIL: 12M real return expected ~6.06%%, got %.2f%%\n", r.nw_12_real_p);
		raise "fail:test";
	}
	tp := "/tmp/progress_selftest.md";
	sp := save_report(r, tp);
	sys->remove(tp);
	if(sp != tp){
		sys->fprint(sys->fildes(2), "FAIL: save_report failed\n");
		raise "fail:test";
	}
	sys->print("wm/progress: self-test passed (12M nom=+%.2f%%, 12M real=+%.2f%% @ %.2f%% CPI, md=%d bytes)\n",
		r.nw_12_nom_p, r.nw_12_real_p, r.cpi_pct, len r.md_text);
}
