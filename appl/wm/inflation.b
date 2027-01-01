implement WmInflation;

#
# wm/inflation — New Zealand CPI Inflation Tracker with Plan 9 / 9P (Styx) Filesystem
#
# Fetches official quarterly NZ CPI annual (% YoY) inflation from OECD SDMX (Stats NZ data),
# caches locally to /usr/inferno/lib/nz_inflation.tsv, renders an interactive chart with
# the RBNZ 1%–3% target band, and feeds the live decimal rate into wm/improv over 9P.
#
# Plan 9 / 9P Filesystem mounted at /mnt/inflation (and tcp!127.0.0.1!19970..19979 via /tmp/inflation.addr):
#   /mnt/inflation/rate        Latest annual CPI inflation as decimal (e.g. 0.0371)
#   /mnt/inflation/rate_pct    Latest annual CPI inflation in percent (e.g. 3.71)
#   /mnt/inflation/avg5y       5-year average annual CPI as decimal
#   /mnt/inflation/avg10y      10-year average annual CPI as decimal
#   /mnt/inflation/summary     Key-value TSV (period, rate, rate_pct, qoq_delta_pp, avg_5y, avg_10y, ...)
#   /mnt/inflation/history     Chronological TSV (period, rate_pct, rate_dec)
#   /mnt/inflation/ctl         Write: refresh, push (pushes rate to /mnt/improv/names/inflation)
#   /mnt/inflation/event       Blocking change-notification stream
#
# Usage:
#   wm/inflation        Launch GUI + mount /mnt/inflation
#   wm/inflation -t     Run CLI self-test (CSV parsing, sorting, averages, TSV round-trip)
#

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Font, Image, Point, Rect: import draw;
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "tk.m";
include "wmclient.m";
	wmclient: Wmclient;
	Window: import wmclient;
include "keyboard.m";
include "styx.m";
	styx: Styx;
	Tmsg, Rmsg: import styx;
include "styxservers.m";
	styxservers: Styxservers;
	Styxserver, Navigator, Navop: import styxservers;
include "httpget.m";
	httpget: Httpget;

WmInflation: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

# Paths & endpoints
CACHE_PATH:  con "/usr/inferno/lib/nz_inflation.tsv";
MOUNT_PT:    con "/mnt/inflation";
ADDR_FILE:   con "/tmp/inflation.addr";
IMPROV_ADDR: con "/tmp/improv.addr";
FIRE_ADDR:   con "/tmp/fire.addr";
OECD_URL:    con "https://sdmx.oecd.org/public/rest/data/OECD.SDD.TPS,DSD_PRICES@DF_PRICES_ALL,1.0/NZL.Q.N.CPI.PA._T.N.GY?startPeriod=2000-Q1&format=csvfile";

# RBNZ Monetary Policy Remit target band (%)
RBNZ_LOW:  con 1.0;
RBNZ_MID:  con 2.0;
RBNZ_HIGH: con 3.0;

# Layout constants
HERO_H: con 90;
TBAR_H: con 38;
KPI_H:  con 66;
STAT_H: con 28;

# Palette (Neutral Modern Light)
C_BG:       con int 16rffffffff;
C_BARBG:    con int 16rf4f4f5ff;
C_HEROBG:   con int 16rfafafaff;
C_CARDBG:   con int 16rffffffff;
C_BORDER:   con int 16re4e4e7ff;
C_GRID:     con int 16rf1f5f9ff;
C_INK:      con int 16r18181bff;
C_BODY:     con int 16r3f3f46ff;
C_MUTED:    con int 16r71717aff;
C_BLUE:     con int 16r2563ebff;
C_BLUEBG:   con int 16reff6ffff;
C_GREEN:    con int 16r16a34aff;
C_GREENBG:  con int 16rdef7ecff;
C_BAND:     con int 16recfdf5ff;
C_AMBER:    con int 16rd97706ff;
C_AMBERBG:  con int 16rfef3c7ff;
C_RED:      con int 16rdc2626ff;
C_REDBG:    con int 16rfee2e2ff;
C_CROSS:    con int 16r94a3b8ff;
C_TIPBG:    con int 16r18181bff;

# 9P Qid paths
QROOT, QRATE, QRATEPCT, QAVG5Y, QAVG10Y, QSUMMARY, QHISTORY, QCTL, QEVENT: con iota;

FS_NAMES := array[] of {
	"", "rate", "rate_pct", "avg5y", "avg10y", "summary", "history", "ctl", "event",
};

CpiPoint: adt {
	period: string;		# e.g. "2026-Q3"
	pct:    real;		# annual % YoY, e.g. 3.7149
};

FetchMsg: adt {
	pts: array of ref CpiPoint;
	err: string;
};

PushMsg: adt {
	ok:  int;
	msg: string;
};

FsReq: adt {
	srv: ref Styxserver;
	gm:  ref Tmsg;
};

RangeSpec: adt {
	label:    string;
	quarters: int;		# 0 = all
};

RANGES := array[] of {
	RangeSpec("2Y",  8),
	RangeSpec("5Y",  20),
	RangeSpec("10Y", 40),
	RangeSpec("20Y", 80),
	RangeSpec("All", 0),
};

# Graphics resources
display: ref Display;
f_ui, f_uibd, f_sm, f_smbd, f_big, f_price: ref Font;
c_bg, c_barbg, c_herobg, c_cardbg, c_border, c_grid: ref Image;
c_ink, c_body, c_muted, c_blue, c_bluebg: ref Image;
c_green, c_greenbg, c_band, c_amber, c_amberbg: ref Image;
c_red, c_redbg, c_cross, c_tipbg: ref Image;

bufimg: ref Image;
bufw := 0;
bufh := 0;

# App state
pts: array of ref CpiPoint;
cur_range := 1;		# default 5Y
hover_idx := -1;
loading := 0;
syncing := 0;
tmp_counter := 0;
status_msg := "Mounted /mnt/inflation";
infsrv: ref Styxserver;
fetchc: chan of ref FetchMsg;
pushc: chan of ref PushMsg;

# Interactive hit rects
r_btn_ref, r_btn_sync: Rect;
r_ranges: array of Rect;
r_plot: Rect;

# 9P/Styx server state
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
	if(bufio == nil){
		sys->fprint(sys->fildes(2), "wm/inflation: cannot load bufio\n");
		raise "fail:load";
	}

	pts = array[0] of ref CpiPoint;

	if(argv != nil && tl argv != nil && hd tl argv == "-t"){
		run_selftest();
		return;
	}

	httpget = load Httpget Httpget->PATH;
	if(httpget == nil){
		sys->fprint(sys->fildes(2), "wm/inflation: cannot load %s: %r\n", Httpget->PATH);
		raise "fail:load";
	}
	httpget->init();

	sys->pctl(Sys->NEWPGRP | Sys->FORKNS, nil);

	draw = load Draw Draw->PATH;
	wmclient = load Wmclient Wmclient->PATH;
	if(draw == nil || wmclient == nil){
		sys->fprint(sys->fildes(2), "wm/inflation: cannot load draw/wmclient\n");
		raise "fail:load";
	}
	wmclient->init();
	if(ctxt == nil)
		ctxt = wmclient->makedrawcontext();
	if(ctxt == nil){
		sys->fprint(sys->fildes(2), "wm/inflation: no draw context\n");
		raise "fail:nodraw";
	}
	display = ctxt.display;
	init_resources();

	# Load cached history immediately so UI + 9P have data right away
	cached := load_cache(CACHE_PATH);
	if(len cached > 0){
		pts = cached;
		lp := pts[len pts - 1];
		status_msg = sys->sprint("9P: /mnt/inflation  |  Cached %s (%.2f%%) — refreshing...", lp.period, lp.pct);
	} else {
		status_msg = "9P: /mnt/inflation  |  Fetching live NZ CPI (OECD / Stats NZ)...";
	}

	win := wmclient->window(ctxt, "NZ Inflation Tracker — /mnt/inflation", Wmclient->Appl);
	sz := win.displayr.size();
	ww := 880;
	wh := 600;
	if(ww > sz.x - 40) ww = sz.x - 40;
	if(wh > sz.y - 60) wh = sz.y - 60;
	if(ww < 640) ww = 640;
	if(wh < 440) wh = 440;
	win.reshape(((0, 0), (ww, wh)));
	win.onscreen("place");
	win.startinput("kbd" :: "ptr" :: nil);

	r_ranges = array[len RANGES] of Rect;
	fetchc = chan of ref FetchMsg;
	pushc = chan of ref PushMsg;

	redraw(win);

	(srv, reqc) := start_inffs(MOUNT_PT);
	infsrv = srv;

	loading = 1;
	spawn fetch_worker();

	prev_b := 0;
	for(;;) alt {
	ctl := <-win.ctl or
	ctl = <-win.ctxt.ctl =>
		if(ctl == "exit"){
			shutdown_inffs(MOUNT_PT);
			win.wmctl(ctl);
			exit;
		}
		win.wmctl(ctl);
		redraw(win);

	req := <-reqc =>
		changed := handle_fsreq(req.srv, req.gm);
		if(changed)
			redraw(win);

	fm := <-fetchc =>
		loading = 0;
		if(fm.err != nil){
			if(len pts > 0)
				status_msg = sys->sprint("9P: /mnt/inflation  |  Refresh failed (%s) — using cache", fm.err);
			else
				status_msg = "Fetch failed: " + fm.err;
		} else if(len fm.pts > 0){
			pts = fm.pts;
			save_cache(CACHE_PATH, pts);
			emit_event(srv, "update\n");
			lp := pts[len pts - 1];
			status_msg = sys->sprint("9P: /mnt/inflation  |  Live OECD/Stats NZ (%s: %.2f%%, %d quarters)",
				lp.period, lp.pct, len pts);
			# Auto-push latest decimal rate to wm/improv if running
			if(!syncing){
				syncing = 1;
				spawn push_to_improv_worker(lp.pct / 100.0, lp.period, 1);
			}
		}
		redraw(win);

	pm := <-pushc =>
		syncing = 0;
		if(pm.msg != "")
			status_msg = pm.msg;
		redraw(win);

	p := <-win.ctxt.ptr =>
		if(win.pointer(*p))
			continue;
		if(win.image == nil)
			continue;
		lx := p.xy.x - win.image.r.min.x;
		ly := p.xy.y - win.image.r.min.y;
		b := p.buttons;
		if((b & 1) && !(prev_b & 1))
			handle_click(win, lx, ly);
		else if(b == 0)
			update_hover(win, lx, ly);
		prev_b = b;

	c := <-win.ctxt.kbd =>
		handle_key(win, c);
	}
}

init_resources()
{
	f_ui    = load_font("/fonts/vera/vera/vera.14.font");
	f_uibd  = load_font("/fonts/vera/verabd/verabd.14.font");
	f_sm    = load_font("/fonts/vera/vera/vera.12.font");
	f_smbd  = load_font("/fonts/vera/verabd/verabd.12.font");
	f_big   = load_font("/fonts/vera/verabd/verabd.18.font");
	f_price = load_font("/fonts/vera/verabd/verabd.24.font");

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
	c_band    = display.color(C_BAND);
	c_amber   = display.color(C_AMBER);
	c_amberbg = display.color(C_AMBERBG);
	c_red     = display.color(C_RED);
	c_redbg   = display.color(C_REDBG);
	c_cross   = display.color(C_CROSS);
	c_tipbg   = display.color(C_TIPBG);
}

load_font(path: string): ref Font
{
	f := Font.open(display, path);
	if(f != nil)
		return f;
	f = Font.open(display, "/fonts/vera/vera/vera.14.font");
	if(f != nil)
		return f;
	return Font.open(display, "*default*");
}

# --- Math & Stats ---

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

latest_pct(): real
{
	if(len pts == 0)
		return 0.0;
	return pts[len pts - 1].pct;
}

latest_period(): string
{
	if(len pts == 0)
		return "—";
	return pts[len pts - 1].period;
}

qoq_delta_pp(): real
{
	n := len pts;
	if(n < 2)
		return 0.0;
	return pts[n - 1].pct - pts[n - 2].pct;
}

avg_last_n(nq: int): real
{
	n := len pts;
	if(n == 0)
		return 0.0;
	start := n - nq;
	if(start < 0)
		start = 0;
	sum := 0.0;
	cnt := 0;
	for(i := start; i < n; i++){
		sum += pts[i].pct;
		cnt++;
	}
	if(cnt == 0)
		return 0.0;
	return sum / real cnt;
}

visible_pts(): array of ref CpiPoint
{
	n := len pts;
	if(n == 0)
		return pts;
	nq := RANGES[cur_range].quarters;
	if(nq <= 0 || nq >= n)
		return pts;
	return pts[n - nq:n];
}

# --- CSV / Cache Parsing ---

split_csv_simple(line: string): array of string
{
	flds: list of string;
	cur := "";
	in_q := 0;
	for(i := 0; i < len line; i++){
		ch := line[i];
		if(ch == '\r' || ch == '\n')
			continue;
		if(ch == '"'){
			in_q = !in_q;
		} else if(ch == ',' && !in_q){
			flds = cur :: flds;
			cur = "";
		} else {
			cur[len cur] = ch;
		}
	}
	flds = cur :: flds;
	n := len flds;
	arr := array[n] of string;
	for(k := n - 1; k >= 0; k--){
		arr[k] = hd flds;
		flds = tl flds;
	}
	return arr;
}

sort_points(a: array of ref CpiPoint)
{
	n := len a;
	for(i := 1; i < n; i++){
		key := a[i];
		j := i - 1;
		while(j >= 0 && a[j].period > key.period){
			a[j + 1] = a[j];
			j--;
		}
		a[j + 1] = key;
	}
}

parse_oecd_csv(path: string): (array of ref CpiPoint, string)
{
	ib := bufio->open(path, Bufio->OREAD);
	if(ib == nil)
		return (nil, sys->sprint("open %s: %r", path));

	hdr := ib.gets('\n');
	if(hdr == nil){
		ib.close();
		return (nil, "empty response");
	}
	hcols := split_csv_simple(hdr);
	tp_col := -1;
	val_col := -1;
	for(i := 0; i < len hcols; i++){
		cn := trim_str(hcols[i]);
		if(cn == "TIME_PERIOD") tp_col = i;
		else if(cn == "OBS_VALUE") val_col = i;
	}
	if(tp_col < 0 || val_col < 0){
		ib.close();
		return (nil, "missing TIME_PERIOD/OBS_VALUE columns");
	}

	acc: list of ref CpiPoint;
	while((line := ib.gets('\n')) != nil){
		cols := split_csv_simple(line);
		if(tp_col >= len cols || val_col >= len cols)
			continue;
		per := trim_str(cols[tp_col]);
		vs := trim_str(cols[val_col]);
		if(len per < 6 || vs == "")
			continue;
		acc = ref CpiPoint(per, real vs) :: acc;
	}
	ib.close();

	n := len acc;
	if(n == 0)
		return (nil, "no CPI observations found");

	arr := array[n] of ref CpiPoint;
	for(k := n - 1; k >= 0; k--){
		arr[k] = hd acc;
		acc = tl acc;
	}
	sort_points(arr);
	return (arr, nil);
}

save_cache(path: string, arr: array of ref CpiPoint): string
{
	fd := sys->create(path, Sys->OWRITE, 8r664);
	if(fd == nil)
		return sys->sprint("%r");
	out := "# period\trate_pct\trate_dec\n";
	for(i := 0; i < len arr; i++)
		out += sys->sprint("%s\t%.4f\t%.6f\n", arr[i].period, arr[i].pct, arr[i].pct / 100.0);
	b := array of byte out;
	if(sys->write(fd, b, len b) != len b)
		return sys->sprint("%r");
	return nil;
}

load_cache(path: string): array of ref CpiPoint
{
	ib := bufio->open(path, Bufio->OREAD);
	if(ib == nil)
		return array[0] of ref CpiPoint;
	acc: list of ref CpiPoint;
	while((line := ib.gets('\n')) != nil){
		ln := trim_str(line);
		if(len ln == 0 || ln[0] == '#')
			continue;
		(nf, fl) := sys->tokenize(ln, "\t");
		if(nf >= 2)
			acc = ref CpiPoint(trim_str(hd fl), real trim_str(hd tl fl)) :: acc;
	}
	ib.close();
	n := len acc;
	arr := array[n] of ref CpiPoint;
	for(k := n - 1; k >= 0; k--){
		arr[k] = hd acc;
		acc = tl acc;
	}
	sort_points(arr);
	return arr;
}

# --- Background Workers (FORKFD | FORKNS) ---

fetch_worker()
{
	sys->pctl(Sys->FORKFD | Sys->FORKNS, nil);
	tmp_counter++;
	path := sys->sprint("/tmp/wminf_%d_%d.csv", sys->pctl(0, nil), tmp_counter);
	(nil, err) := httpget->get_file(OECD_URL, path, nil, 512 * 1024);
	if(err != nil){
		sys->remove(path);
		fetchc <-= ref FetchMsg(nil, err);
		return;
	}
	(arr, perr) := parse_oecd_csv(path);
	sys->remove(path);
	fetchc <-= ref FetchMsg(arr, perr);
}

read_small_file(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return "";
	buf := array[256] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return "";
	return trim_str(string buf[0:n]);
}

push_to_improv_worker(rate_dec: real, period: string, quiet: int)
{
	sys->pctl(Sys->FORKFD | Sys->FORKNS, nil);
	pushed_improv := 0;
	pushed_fire := 0;
	val := sys->sprint("%.4f", rate_dec);
	pct_str := sys->sprint("%.2f%%", rate_dec * 100.0);

	# 1. Push percentage rate to Improv (/mnt/improv/names/inflation)
	addr := read_small_file(IMPROV_ADDR);
	if(addr != ""){
		sys->unmount(nil, "/mnt/improv");
		(ok, c) := sys->dial(addr, nil);
		if(ok >= 0 && sys->mount(c.dfd, nil, "/mnt/improv", Sys->MREPL, nil) >= 0){
			fd := sys->open("/mnt/improv/names/inflation", Sys->OWRITE);
			if(fd != nil){
				b := array of byte pct_str;
				if(sys->write(fd, b, len b) >= 0)
					pushed_improv = 1;
			}
		}
	}

	# 2. Push percent rate to FIRE (/mnt/fire/ctl -> "inflation X.XX%")
	faddr := read_small_file(FIRE_ADDR);
	if(faddr != ""){
		sys->unmount(nil, "/mnt/fire");
		(fok, fc) := sys->dial(faddr, nil);
		if(fok >= 0 && sys->mount(fc.dfd, nil, "/mnt/fire", Sys->MREPL, nil) >= 0){
			ffd := sys->open("/mnt/fire/ctl", Sys->OWRITE);
			if(ffd != nil){
				fb := array of byte ("inflation " + pct_str + "\n");
				if(sys->write(ffd, fb, len fb) >= 0)
					pushed_fire = 1;
			}
		}
	}

	if(pushed_improv && pushed_fire)
		pushc <-= ref PushMsg(1, sys->sprint("9P: Synced %s (%s) -> Improv & FIRE", period, pct_str));
	else if(pushed_improv)
		pushc <-= ref PushMsg(1, sys->sprint("9P: Synced %s (%s -> %s) -> /mnt/improv", period, pct_str, val));
	else if(pushed_fire)
		pushc <-= ref PushMsg(1, sys->sprint("9P: Synced %s (%s) -> /mnt/fire", period, pct_str));
	else if(quiet)
		pushc <-= ref PushMsg(0, "");
	else
		pushc <-= ref PushMsg(0, "Improv and FIRE not running (start either app to sync)");
}

# --- 9P / Styx Filesystem (/mnt/inflation) ---

start_inffs(mountpt: string): (ref Styxserver, chan of ref FsReq)
{
	styx = load Styx Styx->PATH;
	styxservers = load Styxservers Styxservers->PATH;
	styx->init();
	styxservers->init(styx);

	p := array[2] of ref Sys->FD;
	if(sys->pipe(p) < 0){
		sys->fprint(sys->fildes(2), "wm/inflation: pipe failed: %r\n");
		raise "fail:pipe";
	}
	navc := chan of ref Navop;
	reqc := chan of ref FsReq;
	spawn nav_loop(navc);
	nav := Navigator.new(navc);
	(tchan, srv) := Styxserver.new(p[0], nav, big QROOT);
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
	for(port := 19970; port < 19980; port++){
		a := sys->sprint("tcp!127.0.0.1!%d", port);
		(ok, lc) := sys->announce(a);
		if(ok >= 0){
			c = lc;
			addr = a;
			break;
		}
	}
	if(addr == "")
		return;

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
		if(lok < 0 || fs_closing)
			break;
		dfd := sys->open(nc.dir + "/data", Sys->ORDWR);
		if(dfd != nil){
			if(nc.cfd != nil)
				tcp_cfds = nc.cfd :: tcp_cfds;
			(tchan, tsrv) := Styxserver.new(dfd, Navigator.new(navc), big QROOT);
			dfd = nil;
			spawn styx_loop(tchan, tsrv, reqc);
		}
	}
	listen_donec <-= 1;
}

shutdown_inffs(mountpt: string)
{
	fs_closing = 1;
	sys->remove(ADDR_FILE);
	if(bound_addr != ""){
		sys->dial(bound_addr, nil);
		if(listen_donec != nil)
			<-listen_donec;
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
		if(qpath == QCTL)
			d.mode = 8r666;
		else
			d.mode = 8r444;
	}
	return d;
}

handle_nav(nav: ref Navop)
{
	pick m := nav {
	Stat =>
		q := int m.path;
		if(q >= 0 && q < len FS_NAMES)
			m.reply <-= (mk_dir(q), nil);
		else
			m.reply <-= (nil, Styxservers->Enotfound);
	Walk =>
		if(int m.path != QROOT){
			m.reply <-= (nil, Styxservers->Enotfound);
			return;
		}
		if(m.name == ".."){
			m.reply <-= (mk_dir(QROOT), nil);
			return;
		}
		for(i := 1; i < len FS_NAMES; i++){
			if(FS_NAMES[i] == m.name){
				m.reply <-= (mk_dir(i), nil);
				return;
			}
		}
		m.reply <-= (nil, Styxservers->Enotfound);
	Readdir =>
		if(int m.path != QROOT){
			m.reply <-= (nil, nil);
			return;
		}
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
	lp := latest_pct();
	per := latest_period();
	a5 := avg_last_n(20);
	a10 := avg_last_n(40);
	qoq := qoq_delta_pp();

	case qpath {
	QRATE =>
		return sys->sprint("%.4f\n", lp / 100.0);
	QRATEPCT =>
		return sys->sprint("%.2f\n", lp);
	QAVG5Y =>
		return sys->sprint("%.4f\n", a5 / 100.0);
	QAVG10Y =>
		return sys->sprint("%.4f\n", a10 / 100.0);
	QSUMMARY =>
		out := sys->sprint("period\t%s\n", per);
		out += sys->sprint("rate\t%.4f\n", lp / 100.0);
		out += sys->sprint("rate_pct\t%.2f\n", lp);
		out += sys->sprint("qoq_delta_pp\t%.2f\n", qoq);
		out += sys->sprint("avg_5y\t%.4f\n", a5 / 100.0);
		out += sys->sprint("avg_5y_pct\t%.2f\n", a5);
		out += sys->sprint("avg_10y\t%.4f\n", a10 / 100.0);
		out += sys->sprint("avg_10y_pct\t%.2f\n", a10);
		out += sys->sprint("rbnz_target_low\t%.4f\n", RBNZ_LOW / 100.0);
		out += sys->sprint("rbnz_target_mid\t%.4f\n", RBNZ_MID / 100.0);
		out += sys->sprint("rbnz_target_high\t%.4f\n", RBNZ_HIGH / 100.0);
		out += "source\tOECD / Stats NZ CPI YoY\n";
		return out;
	QHISTORY =>
		out := "# period\trate_pct\trate_dec\n";
		for(i := 0; i < len pts; i++)
			out += sys->sprint("%s\t%.4f\t%.6f\n", pts[i].period, pts[i].pct, pts[i].pct / 100.0);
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
	if(l == nil)
		return s :: nil;
	return hd l :: evqueue_append(tl l, s);
}

handle_fsreq(srv: ref Styxserver, gm: ref Tmsg): int
{
	if(gm == nil)
		return 0;
	pick m := gm {
	Read =>
		c := srv.getfid(m.fid);
		if(c == nil){
			srv.reply(ref Rmsg.Error(m.tag, Styxservers->Ebadfid));
			return 0;
		}
		if(c.qtype & Sys->QTDIR){
			srv.default(gm);
			return 0;
		}
		q := int c.path;
		if(q == QEVENT){
			if(evqueue != nil){
				ev := hd evqueue;
				evqueue = tl evqueue;
				srv.reply(ref Rmsg.Read(m.tag, array of byte ev));
			} else {
				evwaiters = m :: evwaiters;
			}
			return 0;
		}
		data := array of byte format_file(q);
		srv.reply(styxservers->readbytes(m, data));
		return 0;
	Write =>
		c := srv.getfid(m.fid);
		if(c == nil){
			srv.reply(ref Rmsg.Error(m.tag, Styxservers->Ebadfid));
			return 0;
		}
		if(int c.path != QCTL){
			srv.reply(ref Rmsg.Error(m.tag, Styxservers->Eperm));
			return 0;
		}
		cmd := trim_str(string m.data);
		if(cmd == "refresh" && !loading){
			loading = 1;
			status_msg = "Refreshing NZ CPI...";
			spawn fetch_worker();
		} else if(cmd == "push" && len pts > 0 && !syncing){
			syncing = 1;
			spawn push_to_improv_worker(latest_pct() / 100.0, latest_period(), 0);
		}
		srv.reply(ref Rmsg.Write(m.tag, len m.data));
		return 1;
	* =>
		srv.default(gm);
		return 0;
	}
}

# --- Input Handling ---

in_rect(x, y: int, r: Rect): int
{
	return x >= r.min.x && x < r.max.x && y >= r.min.y && y < r.max.y;
}

handle_click(win: ref Window, lx, ly: int)
{
	if(in_rect(lx, ly, r_btn_ref) && !loading){
		loading = 1;
		status_msg = "Refreshing live NZ CPI from OECD / Stats NZ...";
		spawn fetch_worker();
		redraw(win);
		return;
	}
	if(in_rect(lx, ly, r_btn_sync) && len pts > 0 && !syncing){
		syncing = 1;
		status_msg = "Pushing NZ inflation rate to /mnt/improv...";
		spawn push_to_improv_worker(latest_pct() / 100.0, latest_period(), 0);
		redraw(win);
		return;
	}
	for(i := 0; i < len RANGES; i++){
		if(in_rect(lx, ly, r_ranges[i])){
			cur_range = i;
			hover_idx = -1;
			redraw(win);
			return;
		}
	}
}

update_hover(win: ref Window, lx, ly: int)
{
	vp := visible_pts();
	n := len vp;
	nh := -1;
	if(n > 0 && in_rect(lx, ly, r_plot)){
		pw := r_plot.dx();
		if(n == 1)
			nh = 0;
		else if(pw > 1){
			nh = ((lx - r_plot.min.x) * (n - 1) + pw / 2) / pw;
			if(nh < 0) nh = 0;
			if(nh >= n) nh = n - 1;
		}
	}
	if(nh != hover_idx){
		hover_idx = nh;
		redraw(win);
	}
}

handle_key(win: ref Window, c: int)
{
	case c {
	'q' or 'Q' or 17 =>
		shutdown_inffs(MOUNT_PT);
		win.wmctl("exit");
		exit;
	'r' or 'R' =>
		if(!loading){
			loading = 1;
			status_msg = "Refreshing live NZ CPI from OECD / Stats NZ...";
			spawn fetch_worker();
			redraw(win);
		}
	's' or 'S' =>
		if(len pts > 0 && !syncing){
			syncing = 1;
			status_msg = "Pushing NZ inflation rate to /mnt/improv...";
			spawn push_to_improv_worker(latest_pct() / 100.0, latest_period(), 0);
			redraw(win);
		}
	'1' => cur_range = 0; hover_idx = -1; redraw(win);
	'2' => cur_range = 1; hover_idx = -1; redraw(win);
	'3' => cur_range = 2; hover_idx = -1; redraw(win);
	'4' => cur_range = 3; hover_idx = -1; redraw(win);
	'5' => cur_range = 4; hover_idx = -1; redraw(win);
	}
}

# --- Drawing ---

redraw(win: ref Window)
{
	if(win.image == nil)
		return;
	w := win.image.r.dx();
	h := win.image.r.dy();
	if(w < 200 || h < 200)
		return;

	if(bufimg == nil || bufw != w || bufh != h){
		bufimg = display.newimage(Rect((0, 0), (w, h)), win.image.chans, 0, Draw->White);
		bufw = w;
		bufh = h;
	}
	if(bufimg == nil)
		return;

	bufimg.draw(bufimg.r, c_bg, nil, (0, 0));
	draw_hero(bufimg, w);
	draw_range_bar(bufimg, w);
	draw_kpis(bufimg, w);
	draw_chart(bufimg, w, h);
	draw_statusbar(bufimg, w, h);

	win.image.draw(win.image.r, bufimg, nil, (0, 0));
	display.image.flush(Draw->Flushnow);
}

draw_btn(img: ref Image, x, y: int, label: string, primary: int): Rect
{
	bw := f_uibd.width(label) + 20;
	r := Rect((x, y), (x + bw, y + 28));
	bg := c_bg;
	bdr := c_border;
	fg := c_ink;
	if(primary){
		bg = c_blue;
		bdr = c_blue;
		fg = c_bg;
	}
	img.draw(r, bg, nil, (0, 0));
	img.border(r, 1, bdr, (0, 0));
	img.text((x + 10, y + (28 - f_uibd.height) / 2), fg, (0, 0), f_uibd, label);
	return r;
}

draw_hero(img: ref Image, w: int)
{
	img.draw(Rect((0, 0), (w, HERO_H)), c_herobg, nil, (0, 0));
	img.draw(Rect((0, HERO_H - 1), (w, HERO_H)), c_border, nil, (0, 0));

	# Badge + title
	badge := "NZ CPI";
	bw := f_uibd.width(badge) + 16;
	br := Rect((14, 12), (14 + bw, 36));
	img.draw(br, c_blue, nil, (0, 0));
	img.text((br.min.x + 8, br.min.y + (24 - f_uibd.height) / 2), c_bg, (0, 0), f_uibd, badge);
	img.text((br.max.x + 10, 14), c_ink, (0, 0), f_big, "New Zealand Inflation (Annual CPI YoY)");

	# Top-right buttons
	rlbl := "Refresh";
	if(loading) rlbl = "Loading...";
	rw := f_uibd.width(rlbl) + 20;
	r_btn_ref = draw_btn(img, w - 14 - rw, 10, rlbl, 0);

	slbl := "Sync -> Improv/FIRE";
	if(syncing) slbl = "Syncing...";
	sw := f_uibd.width(slbl) + 20;
	r_btn_sync = draw_btn(img, r_btn_ref.min.x - 8 - sw, 10, slbl, 1);

	if(len pts == 0){
		img.text((14, 52), c_muted, (0, 0), f_ui, "Fetching quarterly CPI data from OECD / Stats NZ...");
		return;
	}

	lp := latest_pct();
	per := latest_period();
	qoq := qoq_delta_pp();

	pstr := sys->sprint("%.2f%%", lp);
	img.text((14, 46), c_ink, (0, 0), f_price, pstr);
	px := 14 + f_price.width(pstr) + 12;

	# Period + RBNZ band status pill
	fg := c_green;
	bg := c_greenbg;
	band_txt := "Inside RBNZ 1-3%";
	if(lp > RBNZ_HIGH){
		fg = c_red;
		bg = c_redbg;
		band_txt = "Above RBNZ 1-3%";
	} else if(lp < RBNZ_LOW){
		fg = c_amber;
		bg = c_amberbg;
		band_txt = "Below RBNZ 1-3%";
	}
	sign := "+";
	if(qoq < 0.0) sign = "";
	cstr := sys->sprint("%s  |  %s%.2f pp QoQ  |  %s", per, sign, qoq, band_txt);
	cw := f_smbd.width(cstr) + 16;
	cr := Rect((px, 50), (px + cw, 74));
	img.draw(cr, bg, nil, (0, 0));
	img.border(cr, 1, fg, (0, 0));
	img.text((cr.min.x + 8, cr.min.y + (24 - f_smbd.height) / 2), fg, (0, 0), f_smbd, cstr);
}

draw_range_bar(img: ref Image, w: int)
{
	y0 := HERO_H;
	y1 := y0 + TBAR_H;
	img.draw(Rect((0, y0), (w, y1)), c_barbg, nil, (0, 0));
	img.draw(Rect((0, y1 - 1), (w, y1)), c_border, nil, (0, 0));

	x := 14;
	by := y0 + 6;
	for(i := 0; i < len RANGES; i++){
		lbl := RANGES[i].label;
		pw := f_uibd.width(lbl) + 18;
		r := Rect((x, by), (x + pw, by + 26));
		r_ranges[i] = r;
		if(i == cur_range){
			img.draw(r, c_blue, nil, (0, 0));
			img.text((x + 9, by + (26 - f_uibd.height) / 2), c_bg, (0, 0), f_uibd, lbl);
		} else {
			img.draw(r, c_bg, nil, (0, 0));
			img.border(r, 1, c_border, (0, 0));
			img.text((x + 9, by + (26 - f_uibd.height) / 2), c_body, (0, 0), f_ui, lbl);
		}
		x += pw + 6;
	}

	# Legend on right
	leg := "Shaded green: RBNZ 1%-3% Target Band (2% midpoint)";
	lw := f_sm.width(leg);
	if(x + 16 + lw < w - 14)
		img.text((w - 14 - lw, y0 + (TBAR_H - f_sm.height) / 2), c_muted, (0, 0), f_sm, leg);
}

draw_kpis(img: ref Image, w: int)
{
	y0 := HERO_H + TBAR_H + 8;
	y1 := y0 + KPI_H - 12;
	pad := 14;
	gap := 10;
	cw := (w - pad * 2 - gap * 3) / 4;

	lp := latest_pct();
	a5 := avg_last_n(20);
	a10 := avg_last_n(40);

	titles := array[] of { "Latest Annual CPI", "5-Year Average", "10-Year Average", "Improv 9P Value" };
	vals := array[] of {
		sys->sprint("%.2f%% (%s)", lp, latest_period()),
		sys->sprint("%.2f%%", a5),
		sys->sprint("%.2f%%", a10),
		sys->sprint("%.4f", lp / 100.0),
	};
	cols := array[] of { c_ink, c_blue, c_blue, c_green };

	for(i := 0; i < 4; i++){
		x0 := pad + i * (cw + gap);
		r := Rect((x0, y0), (x0 + cw, y1));
		img.draw(r, c_cardbg, nil, (0, 0));
		img.border(r, 1, c_border, (0, 0));
		img.text((x0 + 10, y0 + 7), c_muted, (0, 0), f_sm, titles[i]);
		img.text((x0 + 10, y0 + 25), cols[i], (0, 0), f_uibd, vals[i]);
	}
}

draw_chart(img: ref Image, w, h: int)
{
	cy0 := HERO_H + TBAR_H + KPI_H + 6;
	cy1 := h - STAT_H - 6;
	if(cy1 - cy0 < 90)
		return;

	vp := visible_pts();
	n := len vp;

	pl := 52;
	pr := 18;
	pt := 12;
	pb := 26;
	r_plot = Rect((pl, cy0 + pt), (w - pr, cy1 - pb));
	if(r_plot.dx() < 60 || r_plot.dy() < 40)
		return;

	if(n == 0){
		img.border(r_plot, 1, c_border, (0, 0));
		img.text((r_plot.min.x + 16, r_plot.min.y + 16), c_muted, (0, 0), f_ui, "No CPI observations loaded yet.");
		return;
	}

	# Determine Y range (always include 0% and 4% so RBNZ 1-3% band is clearly visible)
	ymin := 0.0;
	ymax := 4.5;
	for(i := 0; i < n; i++){
		if(vp[i].pct < ymin) ymin = vp[i].pct;
		if(vp[i].pct > ymax) ymax = vp[i].pct;
	}
	if(ymin < 0.0) ymin -= 0.5;
	ymax += 0.6;
	yspan := ymax - ymin;
	if(yspan < 1.0) yspan = 1.0;

	# Shaded RBNZ 1% - 3% target band
	y_hi := val_to_y(RBNZ_HIGH, ymin, yspan);
	y_lo := val_to_y(RBNZ_LOW, ymin, yspan);
	img.draw(Rect((r_plot.min.x, y_hi), (r_plot.max.x, y_lo)), c_band, nil, (0, 0));

	# Horizontal grid lines & Y axis labels
	nticks := 5;
	for(t := 0; t <= nticks; t++){
		v := ymin + (yspan * real t) / real nticks;
		gy := val_to_y(v, ymin, yspan);
		img.draw(Rect((r_plot.min.x, gy), (r_plot.max.x, gy + 1)), c_grid, nil, (0, 0));
		lbl := sys->sprint("%.1f%%", v);
		lw := f_sm.width(lbl);
		img.text((r_plot.min.x - 6 - lw, gy - f_sm.height / 2), c_muted, (0, 0), f_sm, lbl);
	}

	# Dashed 2.0% RBNZ midpoint line
	ymid := val_to_y(RBNZ_MID, ymin, yspan);
	for(dx := r_plot.min.x; dx < r_plot.max.x; dx += 10){
		x2 := dx + 5;
		if(x2 > r_plot.max.x) x2 = r_plot.max.x;
		img.draw(Rect((dx, ymid), (x2, ymid + 1)), c_green, nil, (0, 0));
	}

	# Plot points
	ppts := array[n] of Point;
	pw := r_plot.dx();
	for(i = 0; i < n; i++){
		px := r_plot.min.x;
		if(n > 1)
			px = r_plot.min.x + (i * (pw - 1)) / (n - 1);
		ppts[i] = Point(px, val_to_y(vp[i].pct, ymin, yspan));
	}

	for(i = 0; i < n - 1; i++)
		img.line(ppts[i], ppts[i + 1], Draw->Enddisc, Draw->Enddisc, 1, c_blue, (0, 0));

	if(n <= 48){
		for(i = 0; i < n; i++)
			img.fillellipse(ppts[i], 3, 3, c_blue, (0, 0));
	}

	# Bottom border & X labels
	img.draw(Rect((r_plot.min.x, r_plot.max.y), (r_plot.max.x, r_plot.max.y + 1)), c_border, nil, (0, 0));
	nxl := 6;
	if(n < nxl) nxl = n;
	last_x := -999;
	for(k := 0; k < nxl; k++){
		pi := 0;
		if(nxl > 1) pi = (k * (n - 1)) / (nxl - 1);
		xlbl := vp[pi].period;
		lw := f_sm.width(xlbl);
		lx2 := ppts[pi].x - lw / 2;
		if(lx2 < r_plot.min.x) lx2 = r_plot.min.x;
		if(lx2 + lw > r_plot.max.x) lx2 = r_plot.max.x - lw;
		if(lx2 > last_x + 10){
			img.text((lx2, r_plot.max.y + 6), c_muted, (0, 0), f_sm, xlbl);
			last_x = lx2 + lw;
		}
	}

	# Hover crosshair + tooltip
	if(hover_idx >= 0 && hover_idx < n){
		hp := ppts[hover_idx];
		img.draw(Rect((hp.x, r_plot.min.y), (hp.x + 1, r_plot.max.y)), c_cross, nil, (0, 0));
		img.fillellipse(hp, 5, 5, c_blue, (0, 0));
		img.fillellipse(hp, 2, 2, c_bg, (0, 0));

		pt0 := vp[hover_idx];
		l1 := sys->sprint("%s  —  %.2f%% YoY", pt0.period, pt0.pct);
		l2 := sys->sprint("Decimal: %.4f   (RBNZ target: 1%%-3%%)", pt0.pct / 100.0);
		tw1 := f_smbd.width(l1);
		tw2 := f_sm.width(l2);
		tip_w := tw1;
		if(tw2 > tip_w) tip_w = tw2;
		tip_w += 20;
		tip_h := 44;
		tx := hp.x + 12;
		if(tx + tip_w > r_plot.max.x) tx = hp.x - 12 - tip_w;
		if(tx < r_plot.min.x) tx = r_plot.min.x;
		ty := hp.y - tip_h - 8;
		if(ty < r_plot.min.y) ty = hp.y + 12;
		if(ty + tip_h > r_plot.max.y) ty = r_plot.max.y - tip_h;

		img.draw(Rect((tx, ty), (tx + tip_w, ty + tip_h)), c_tipbg, nil, (0, 0));
		img.text((tx + 10, ty + 6), c_bg, (0, 0), f_smbd, l1);
		img.text((tx + 10, ty + 23), c_grid, (0, 0), f_sm, l2);
	}
}

val_to_y(v, ymin, yspan: real): int
{
	ph := r_plot.dy();
	y := r_plot.max.y - int (real (ph - 1) * ((v - ymin) / yspan));
	if(y < r_plot.min.y) y = r_plot.min.y;
	if(y > r_plot.max.y) y = r_plot.max.y;
	return y;
}

draw_statusbar(img: ref Image, w, h: int)
{
	y0 := h - STAT_H;
	img.draw(Rect((0, y0), (w, h)), c_barbg, nil, (0, 0));
	img.draw(Rect((0, y0), (w, y0 + 1)), c_border, nil, (0, 0));

	ty := y0 + (STAT_H - f_sm.height) / 2;
	img.text((12, ty), c_muted, (0, 0), f_sm, status_msg);
	hint := "R: Refresh   S: Sync Improv   1-5: Range   Q: Quit";
	hw := f_sm.width(hint);
	if(12 + f_sm.width(status_msg) + 20 + hw < w)
		img.text((w - 12 - hw, ty), c_muted, (0, 0), f_sm, hint);
}

# --- CLI Self-Test (-t) ---

run_selftest()
{
	csv_path := "/tmp/inflation_selftest.csv";
	fd := sys->create(csv_path, Sys->OWRITE, 8r664);
	if(fd == nil){
		sys->fprint(sys->fildes(2), "FAIL: cannot create %s\n", csv_path);
		raise "fail:test";
	}
	sample := "DATAFLOW,REF_AREA,TIME_PERIOD,OBS_VALUE\n" +
		"DF,NZL,2026-Q3,3.7149\n" +
		"DF,NZL,2026-Q1,3.0793\n" +
		"DF,NZL,2026-Q2,4.0582\n";
	sys->write(fd, array of byte sample, len array of byte sample);
	fd = nil;

	(arr, err) := parse_oecd_csv(csv_path);
	sys->remove(csv_path);
	if(err != nil || len arr != 3){
		sys->fprint(sys->fildes(2), "FAIL: parse_oecd_csv err=%s n=%d\n", err, len arr);
		raise "fail:test";
	}
	if(arr[0].period != "2026-Q1" || arr[1].period != "2026-Q2" || arr[2].period != "2026-Q3"){
		sys->fprint(sys->fildes(2), "FAIL: sort order wrong (%s, %s, %s)\n", arr[0].period, arr[1].period, arr[2].period);
		raise "fail:test";
	}
	pts = arr;
	tsv_path := "/tmp/inflation_selftest.tsv";
	save_cache(tsv_path, pts);
	reloaded := load_cache(tsv_path);
	sys->remove(tsv_path);
	if(len reloaded != 3 || reloaded[2].period != "2026-Q3"){
		sys->fprint(sys->fildes(2), "FAIL: TSV round-trip failed\n");
		raise "fail:test";
	}
	sys->print("wm/inflation: self-test passed (latest=%s %.2f%%, dec=%.4f, avg=%.2f%%)\n",
		latest_period(), latest_pct(), latest_pct() / 100.0, avg_last_n(20));
}
