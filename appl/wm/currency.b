implement WmCurrency;

#
# wm/currency — Configurable Currency Exchange Tracker with Plan 9 / 9P (Styx) Filesystem
#
# Defaults to NZD vs USD, EUR, CHF, GBP (accepts UKP as alias for GBP), configurable via
# /usr/inferno/lib/currency.conf (template: /lib/finance/currency.conf.example), CLI args,
# or live /mnt/currency/ctl commands.
#
# Fetches live & historical daily ECB rates via Frankfurter (api.frankfurter.dev),
# caches latest rates to /usr/inferno/lib/fx_rates.tsv, and serves them over 9P/Styx.
#
# Plan 9 / 9P Filesystem mounted at /mnt/currency (and tcp!127.0.0.1!19980..19989 via /tmp/currency.addr):
#   /mnt/currency/rates      TSV: # base=NZD date=YYYY-MM-DD \n BASE\t1.00000 \n USD\t...
#   /mnt/currency/summary    Key-value TSV (base, date, targets, rate_usd, inv_usd, ...)
#   /mnt/currency/history    Chronological TSV (date\trate) for the selected target currency
#   /mnt/currency/base       Base currency code (e.g. NZD)
#   /mnt/currency/targets    Comma-separated target codes (e.g. USD,EUR,CHF,GBP)
#   /mnt/currency/ctl        Write: refresh | base <CCY> | targets <C1,C2,...> | select <CCY>
#   /mnt/currency/event      Blocking change-notification stream ("rates\n")
#
# Usage:
#   wm/currency [BASE [T1,T2,...]]   Launch GUI + mount /mnt/currency
#   wm/currency -t                   Run CLI self-test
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
include "json.m";
	json: JSON;
	JValue: import json;
include "styx.m";
	styx: Styx;
	Tmsg, Rmsg: import styx;
include "styxservers.m";
	styxservers: Styxservers;
	Styxserver, Navigator, Navop: import styxservers;
include "httpget.m";
	httpget: Httpget;

WmCurrency: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

# Paths & endpoints
CONF_PATH:     con "/usr/inferno/lib/currency.conf";
DEF_CONF_PATH: con "/lib/finance/currency.conf.example";
FX_CACHE:      con "/usr/inferno/lib/fx_rates.tsv";
MOUNT_PT:      con "/mnt/currency";
ADDR_FILE:     con "/tmp/currency.addr";
API_HOST:      con "https://api.frankfurter.dev/v1";

# Layout constants
HERO_H:  con 54;
CARDS_H: con 88;
TBAR_H:  con 38;
STAT_H:  con 28;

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
C_RED:     con int 16rdc2626ff;
C_REDBG:   con int 16rfee2e2ff;
C_AMBER:   con int 16rd97706ff;
C_CROSS:   con int 16r94a3b8ff;
C_TIPBG:   con int 16r18181bff;

# 9P Qid paths
QROOT, QRATES, QSUMMARY, QHISTORY, QBASE, QTARGETS, QCTL, QEVENT: con iota;

FS_NAMES := array[] of {
	"", "rates", "summary", "history", "base", "targets", "ctl", "event",
};

FxDay: adt {
	date: string;		# YYYY-MM-DD
	vals: array of real;	# aligned with targets[]
};

FetchMsg: adt {
	seq:  int;
	yrs:  int;
	days: array of ref FxDay;
	date: string;
	err:  string;
};

FsReq: adt {
	srv: ref Styxserver;
	gm:  ref Tmsg;
};

RangeSpec: adt {
	label: string;
	days:  int;		# approximate trading days (-1 = YTD, 0 = all)
};

RANGES := array[] of {
	RangeSpec("1W",  6),
	RangeSpec("1M",  22),
	RangeSpec("3M",  65),
	RangeSpec("6M",  130),
	RangeSpec("YTD", -1),
	RangeSpec("1Y",  252),
	RangeSpec("2Y",  504),
	RangeSpec("5Y",  1260),
	RangeSpec("10Y", 2520),
	RangeSpec("All", 0),
};

# Graphics resources
display: ref Display;
f_ui, f_uibd, f_sm, f_smbd, f_big: ref Font;
c_bg, c_barbg, c_herobg, c_cardbg, c_border, c_grid: ref Image;
c_ink, c_body, c_muted, c_blue, c_bluebg: ref Image;
c_green, c_greenbg, c_red, c_redbg, c_amber, c_cross, c_tipbg: ref Image;

bufimg: ref Image;
bufw := 0;
bufh := 0;

# App state
base_ccy := "NZD";
targets: array of string;
latest_vals: array of real;
latest_date := "default";
days: array of ref FxDay;
fetched_years := 5;	# 5, 10, or 99 (all since 1999)
sel_target := 0;
cur_range := 5;		# default 1Y
hover_idx := -1;
loading := 0;
fetch_seq := 0;
tmp_counter := 0;
status_msg := "Mounted /mnt/currency";
fx_srv: ref Styxserver;
fetchc: chan of ref FetchMsg;

# Interactive hit rects
r_btn_ref: Rect;
r_cards: array of Rect;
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
	daytime = load Daytime Daytime->PATH;
	json = load JSON JSON->PATH;
	if(bufio == nil || daytime == nil || json == nil){
		sys->fprint(sys->fildes(2), "wm/currency: cannot load bufio/daytime/json\n");
		raise "fail:load";
	}
	json->init(bufio);

	targets = array[] of { "AUD", "USD", "EUR", "CHF", "GBP" };
	latest_vals = array[] of { 0.90, 0.58, 0.53, 0.50, 0.45 };
	days = array[0] of ref FxDay;
	load_config();

	if(argv != nil && tl argv != nil){
		a1 := hd tl argv;
		if(a1 == "-t"){
			run_selftest();
			return;
		}
		base_ccy = norm_ccy(a1);
		if(tl tl argv != nil)
			set_targets_csv(hd tl tl argv);
	}

	httpget = load Httpget Httpget->PATH;
	if(httpget == nil){
		sys->fprint(sys->fildes(2), "wm/currency: cannot load %s: %r\n", Httpget->PATH);
		raise "fail:load";
	}
	httpget->init();

	load_fx_cache();

	sys->pctl(Sys->NEWPGRP | Sys->FORKNS, nil);

	draw = load Draw Draw->PATH;
	wmclient = load Wmclient Wmclient->PATH;
	if(draw == nil || wmclient == nil){
		sys->fprint(sys->fildes(2), "wm/currency: cannot load draw/wmclient\n");
		raise "fail:load";
	}
	wmclient->init();
	if(ctxt == nil)
		ctxt = wmclient->makedrawcontext();
	if(ctxt == nil){
		sys->fprint(sys->fildes(2), "wm/currency: no draw context\n");
		raise "fail:nodraw";
	}
	display = ctxt.display;
	init_resources();

	win := wmclient->window(ctxt, "Currency Exchange — /mnt/currency", Wmclient->Appl);
	sz := win.displayr.size();
	ww := 900;
	wh := 600;
	if(ww > sz.x - 40) ww = sz.x - 40;
	if(wh > sz.y - 60) wh = sz.y - 60;
	if(ww < 660) ww = 660;
	if(wh < 440) wh = 440;
	win.reshape(((0, 0), (ww, wh)));
	win.onscreen("place");
	win.startinput("kbd" :: "ptr" :: nil);

	r_cards = array[len targets] of Rect;
	r_ranges = array[len RANGES] of Rect;
	fetchc = chan of ref FetchMsg;

	status_msg = sys->sprint("9P: /mnt/currency  |  %s (%s) — fetching live ECB rates...", base_ccy, latest_date);
	redraw(win);

	(srv, reqc) := start_fxfs(MOUNT_PT);
	fx_srv = srv;

	trigger_fetch();

	prev_b := 0;
	for(;;) alt {
	ctl := <-win.ctl or
	ctl = <-win.ctxt.ctl =>
		if(ctl == "exit"){
			shutdown_fxfs(MOUNT_PT);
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
		if(fm.seq != fetch_seq)
			continue;
		loading = 0;
		if(fm.err != nil){
			status_msg = sys->sprint("9P: /mnt/currency  |  Fetch failed (%s) — cached %s", fm.err, latest_date);
		} else if(len fm.days > 0){
			days = fm.days;
			if(fm.yrs > fetched_years)
				fetched_years = fm.yrs;
			last := days[len days - 1];
			latest_date = fm.date;
			if(latest_date == "")
				latest_date = last.date;
			for(i := 0; i < len targets && i < len last.vals; i++)
				if(last.vals[i] > 0.0)
					latest_vals[i] = last.vals[i];
			save_fx_cache();
			emit_event(srv, "rates\n");
			status_msg = sys->sprint("9P: /mnt/currency  |  Live ECB %s (%s, %d trading days)",
				base_ccy, latest_date, len days);
		}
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
	f_ui   = load_font("/fonts/vera/vera/vera.14.font");
	f_uibd = load_font("/fonts/vera/verabd/verabd.14.font");
	f_sm   = load_font("/fonts/vera/vera/vera.12.font");
	f_smbd = load_font("/fonts/vera/verabd/verabd.12.font");
	f_big  = load_font("/fonts/vera/verabd/verabd.18.font");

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
	c_red     = display.color(C_RED);
	c_redbg   = display.color(C_REDBG);
	c_amber   = display.color(C_AMBER);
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

# --- Config & Helpers ---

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

toupper_str(s: string): string
{
	out := "";
	for(i := 0; i < len s; i++){
		ch := s[i];
		if(ch >= 'a' && ch <= 'z')
			ch = ch - 'a' + 'A';
		out[len out] = ch;
	}
	return out;
}

tolower_str(s: string): string
{
	out := "";
	for(i := 0; i < len s; i++){
		ch := s[i];
		if(ch >= 'A' && ch <= 'Z')
			ch = ch - 'A' + 'a';
		out[len out] = ch;
	}
	return out;
}

norm_ccy(s: string): string
{
	u := toupper_str(trim_str(s));
	if(u == "UKP")
		return "GBP";
	return u;
}

set_targets_csv(csv: string)
{
	(nil, fl) := sys->tokenize(csv, ", \t");
	acc: list of string;
	for(; fl != nil; fl = tl fl){
		c := norm_ccy(hd fl);
		if(len c == 3 && c != base_ccy){
			dup := 0;
			for(l := acc; l != nil; l = tl l)
				if(hd l == c) dup = 1;
			if(!dup)
				acc = c :: acc;
		}
	}
	if(acc == nil)
		return;
	n := len acc;
	if(n > 6) n = 6;
	arr := array[n] of string;
	for(k := len acc - 1; k >= 0; k--){
		if(k < n)
			arr[k] = hd acc;
		acc = tl acc;
	}
	targets = arr;
	latest_vals = array[len targets] of real;
	for(i := 0; i < len latest_vals; i++)
		latest_vals[i] = 0.0;
	if(r_cards != nil)
		r_cards = array[len targets] of Rect;
	if(sel_target >= len targets)
		sel_target = 0;
}

targets_csv(): string
{
	out := "";
	for(i := 0; i < len targets; i++){
		if(i > 0) out += ",";
		out += targets[i];
	}
	return out;
}

load_config()
{
	ib := bufio->open(CONF_PATH, Bufio->OREAD);
	if(ib == nil)
		ib = bufio->open(DEF_CONF_PATH, Bufio->OREAD);
	if(ib == nil)
		return;
	tcsv := "";
	while((line := ib.gets('\n')) != nil){
		ln := trim_str(line);
		if(len ln == 0 || ln[0] == '#')
			continue;
		eq := -1;
		for(i := 0; i < len ln; i++){
			if(ln[i] == '='){
				eq = i;
				break;
			}
		}
		if(eq <= 0) continue;
		k := tolower_str(trim_str(ln[0:eq]));
		v := trim_str(ln[eq + 1:]);
		if(k == "base" && len v >= 3)
			base_ccy = norm_ccy(v);
		else if(k == "targets" && v != "")
			tcsv = v;
	}
	ib.close();
	if(tcsv != "")
		set_targets_csv(tcsv);
}

# --- Cache (/usr/inferno/lib/fx_rates.tsv) ---

format_rates_tsv(): string
{
	out := sys->sprint("# base=%s date=%s\n", base_ccy, latest_date);
	out += sys->sprint("%s\t1.00000\n", base_ccy);
	for(i := 0; i < len targets; i++)
		if(latest_vals[i] > 0.0)
			out += sys->sprint("%s\t%.5f\n", targets[i], latest_vals[i]);
	return out;
}

save_fx_cache()
{
	fd := sys->create(FX_CACHE, Sys->OWRITE, 8r664);
	if(fd == nil)
		return;
	b := array of byte format_rates_tsv();
	sys->write(fd, b, len b);
}

load_fx_cache()
{
	ib := bufio->open(FX_CACHE, Bufio->OREAD);
	if(ib == nil)
		return;
	cbase := "";
	while((line := ib.gets('\n')) != nil){
		(nf, fl) := sys->tokenize(line, " \t\r\n");
		if(nf < 2) continue;
		k := hd fl;
		v := hd tl fl;
		if(k == "#"){
			for(l := fl; l != nil; l = tl l){
				tok := hd l;
				if(len tok > 5 && tok[0:5] == "base=")
					cbase = norm_ccy(tok[5:]);
				else if(len tok > 5 && tok[0:5] == "date=")
					latest_date = tok[5:];
			}
			continue;
		}
		if(cbase != "" && cbase != base_ccy)
			continue;
		cc := norm_ccy(k);
		rv := real v;
		for(i := 0; i < len targets; i++)
			if(targets[i] == cc && rv > 0.0)
				latest_vals[i] = rv;
	}
	ib.close();
}

# --- Frankfurter JSON Parsing & Background Fetch ---

jreal(obj: ref JValue, key: string): real
{
	if(obj == nil)
		return 0.0;
	v := obj.get(key);
	if(v == nil)
		return 0.0;
	pick x := v {
	Real => return x.value;
	Int  => return real x.value;
	}
	return 0.0;
}

qsort_days(a: array of ref FxDay, lo, hi: int)
{
	if(lo >= hi)
		return;
	piv := a[(lo + hi) / 2].date;
	i := lo;
	j := hi;
	while(i <= j){
		while(a[i].date < piv) i++;
		while(a[j].date > piv) j--;
		if(i <= j){
			tmp := a[i];
			a[i] = a[j];
			a[j] = tmp;
			i++;
			j--;
		}
	}
	if(lo < j) qsort_days(a, lo, j);
	if(i < hi) qsort_days(a, i, hi);
}

sort_days(a: array of ref FxDay)
{
	if(len a > 1)
		qsort_days(a, 0, len a - 1);
}

parse_series_json(path: string, tgts: array of string): (array of ref FxDay, string, string)
{
	ib := bufio->open(path, Bufio->OREAD);
	if(ib == nil)
		return (nil, "", sys->sprint("open %s: %r", path));
	(jv, jerr) := json->readjson(ib);
	ib.close();
	if(jerr != nil || jv == nil)
		return (nil, "", "JSON parse error");

	end_dt := "";
	ev := jv.get("end_date");
	if(ev != nil){
		pick es := ev { String => end_dt = es.s; }
	}
	rv := jv.get("rates");
	if(rv == nil)
		return (nil, "", "missing rates object");

	acc: list of ref FxDay;
	nt := len tgts;
	pick ro := rv {
	Object =>
		for(m := ro.mem; m != nil; m = tl m){
			(dt, dv) := hd m;
			vals := array[nt] of real;
			any := 0;
			for(i := 0; i < nt; i++){
				vals[i] = jreal(dv, tgts[i]);
				if(vals[i] > 0.0)
					any = 1;
			}
			if(any)
				acc = ref FxDay(dt, vals) :: acc;
		}
	* =>
		return (nil, "", "rates is not an object");
	}

	n := len acc;
	if(n == 0)
		return (nil, "", "no rate observations");
	arr := array[n] of ref FxDay;
	for(k := n - 1; k >= 0; k--){
		arr[k] = hd acc;
		acc = tl acc;
	}
	sort_days(arr);
	if(end_dt == "")
		end_dt = arr[n - 1].date;
	return (arr, end_dt, nil);
}

start_date_years(yrs: int): string
{
	if(yrs >= 50)
		return "1999-01-04";
	tm := daytime->local(daytime->now());
	yr := tm.year + 1900 - yrs;
	mo := tm.mon + 1;
	dy := tm.mday;
	if(dy > 28) dy = 28;
	return sys->sprint("%04d-%02d-%02d", yr, mo, dy);
}

needed_years_for_range(ridx: int): int
{
	if(ridx == len RANGES - 1)
		return 99;
	if(ridx == len RANGES - 2)
		return 10;
	return 5;
}

trigger_fetch()
{
	fetch_seq++;
	loading = 1;
	seq := fetch_seq;
	b := base_ccy;
	tgts := array[len targets] of string;
	tgts[0:] = targets;
	tcsv := targets_csv();
	yrs := needed_years_for_range(cur_range);
	if(yrs < fetched_years)
		yrs = fetched_years;
	sdate := start_date_years(yrs);
	spawn fetch_worker(seq, yrs, b, tgts, tcsv, sdate);
}

fetch_worker(seq, yrs: int, bccy: string, tgts: array of string, tcsv, sdate: string)
{
	sys->pctl(Sys->FORKFD | Sys->FORKNS, nil);
	tmp_counter++;
	path := sys->sprint("/tmp/wmfx_%d_%d.json", sys->pctl(0, nil), tmp_counter);
	url := sys->sprint("%s/%s..?base=%s&symbols=%s", API_HOST, sdate, bccy, tcsv);
	(nil, err) := httpget->get_file(url, path, nil, 2 * 1024 * 1024);
	if(err != nil){
		sys->remove(path);
		fetchc <-= ref FetchMsg(seq, yrs, nil, "", err);
		return;
	}
	(arr, end_dt, perr) := parse_series_json(path, tgts);
	sys->remove(path);
	fetchc <-= ref FetchMsg(seq, yrs, arr, end_dt, perr);
}

visible_days(): array of ref FxDay
{
	n := len days;
	if(n == 0)
		return days;
	nd := RANGES[cur_range].days;
	if(nd == -1){	# YTD
		yr := days[n - 1].date;
		if(len yr >= 4)
			yr = yr[0:4] + "-01-01";
		start := 0;
		for(i := n - 1; i >= 0; i--){
			if(days[i].date < yr){
				start = i + 1;
				break;
			}
		}
		if(start >= n) start = 0;
		return days[start:n];
	}
	if(nd <= 0 || nd >= n)
		return days;
	return days[n - nd:n];
}

# --- 9P / Styx Filesystem (/mnt/currency) ---

start_fxfs(mountpt: string): (ref Styxserver, chan of ref FsReq)
{
	styx = load Styx Styx->PATH;
	styxservers = load Styxservers Styxservers->PATH;
	styx->init();
	styxservers->init(styx);

	p := array[2] of ref Sys->FD;
	if(sys->pipe(p) < 0){
		sys->fprint(sys->fildes(2), "wm/currency: pipe failed: %r\n");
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
	for(port := 19980; port < 19990; port++){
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

shutdown_fxfs(mountpt: string)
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
	case qpath {
	QRATES =>
		return format_rates_tsv();
	QBASE =>
		return base_ccy + "\n";
	QTARGETS =>
		return targets_csv() + "\n";
	QSUMMARY =>
		out := sys->sprint("base\t%s\n", base_ccy);
		out += sys->sprint("date\t%s\n", latest_date);
		out += sys->sprint("targets\t%s\n", targets_csv());
		for(i := 0; i < len targets; i++){
			v := latest_vals[i];
			lk := tolower_str(targets[i]);
			out += sys->sprint("rate_%s\t%.5f\n", lk, v);
			if(v > 0.0)
				out += sys->sprint("inv_%s\t%.5f\n", lk, 1.0 / v);
		}
		return out;
	QHISTORY =>
		if(sel_target < 0 || sel_target >= len targets)
			return "";
		out := sys->sprint("# date\t%s_%s\n", base_ccy, targets[sel_target]);
		for(i := 0; i < len days; i++)
			if(sel_target < len days[i].vals && days[i].vals[sel_target] > 0.0)
				out += sys->sprint("%s\t%.5f\n", days[i].date, days[i].vals[sel_target]);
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
		(nf, fl) := sys->tokenize(cmd, " \t");
		if(nf >= 1){
			verb := tolower_str(hd fl);
			case verb {
			"refresh" =>
				trigger_fetch();
			"base" =>
				if(nf >= 2){
					nb := norm_ccy(hd tl fl);
					if(len nb == 3){
						base_ccy = nb;
						days = array[0] of ref FxDay;
						trigger_fetch();
					}
				}
			"targets" =>
				if(nf >= 2){
					set_targets_csv(hd tl fl);
					days = array[0] of ref FxDay;
					trigger_fetch();
				}
			"select" =>
				if(nf >= 2){
					sc := norm_ccy(hd tl fl);
					for(i := 0; i < len targets; i++)
						if(targets[i] == sc){
							sel_target = i;
							hover_idx = -1;
							break;
						}
				}
			}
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
		status_msg = sys->sprint("Refreshing live ECB rates for %s...", base_ccy);
		trigger_fetch();
		redraw(win);
		return;
	}
	for(i := 0; i < len r_cards; i++){
		if(in_rect(lx, ly, r_cards[i])){
			sel_target = i;
			hover_idx = -1;
			redraw(win);
			return;
		}
	}
	for(i = 0; i < len RANGES; i++){
		if(in_rect(lx, ly, r_ranges[i])){
			cur_range = i;
			hover_idx = -1;
			if(needed_years_for_range(i) > fetched_years){
				status_msg = sys->sprint("Loading %s history for %s...", RANGES[i].label, base_ccy);
				trigger_fetch();
			} else {
				status_msg = sys->sprint("9P: /mnt/currency  |  %s (%s, %d days)",
					RANGES[i].label, latest_date, len visible_days());
			}
			redraw(win);
			return;
		}
	}
}

update_hover(win: ref Window, lx, ly: int)
{
	vd := visible_days();
	n := len vd;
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
		shutdown_fxfs(MOUNT_PT);
		win.wmctl("exit");
		exit;
	'r' or 'R' =>
		if(!loading){
			status_msg = sys->sprint("Refreshing live ECB rates for %s...", base_ccy);
			trigger_fetch();
			redraw(win);
		}
	Keyboard->Left =>
		if(cur_range > 0){
			cur_range--;
			hover_idx = -1;
			redraw(win);
		}
	Keyboard->Right =>
		if(cur_range < len RANGES - 1){
			cur_range++;
			hover_idx = -1;
			if(needed_years_for_range(cur_range) > fetched_years){
				status_msg = sys->sprint("Loading %s history for %s...", RANGES[cur_range].label, base_ccy);
				trigger_fetch();
			}
			redraw(win);
		}
	* =>
		if(c >= '1' && c <= '6'){
			idx := c - '1';
			if(idx < len targets){
				sel_target = idx;
				hover_idx = -1;
				redraw(win);
			}
		}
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
	draw_cards(bufimg, w);
	draw_range_bar(bufimg, w);
	draw_chart(bufimg, w, h);
	draw_statusbar(bufimg, w, h);

	win.image.draw(win.image.r, bufimg, nil, (0, 0));
	display.image.flush(Draw->Flushnow);
}

draw_hero(img: ref Image, w: int)
{
	img.draw(Rect((0, 0), (w, HERO_H)), c_herobg, nil, (0, 0));
	img.draw(Rect((0, HERO_H - 1), (w, HERO_H)), c_border, nil, (0, 0));

	badge := "FX";
	bw := f_uibd.width(badge) + 16;
	br := Rect((14, 14), (14 + bw, 38));
	img.draw(br, c_blue, nil, (0, 0));
	img.text((br.min.x + 8, br.min.y + (24 - f_uibd.height) / 2), c_bg, (0, 0), f_uibd, badge);

	title := sys->sprint("Currency Exchange — vs %s", base_ccy);
	img.text((br.max.x + 10, 16), c_ink, (0, 0), f_big, title);

	rlbl := "Refresh";
	if(loading) rlbl = "Loading...";
	rw := f_uibd.width(rlbl) + 20;
	r_btn_ref = Rect((w - 14 - rw, 12), (w - 14, 40));
	rbg := c_bg; rbdr := c_border; rfg := c_ink;
	if(loading){ rbg = c_bluebg; rbdr = c_blue; rfg = c_blue; }
	img.draw(r_btn_ref, rbg, nil, (0, 0));
	img.border(r_btn_ref, 1, rbdr, (0, 0));
	img.text((r_btn_ref.min.x + 10, r_btn_ref.min.y + (28 - f_uibd.height) / 2), rfg, (0, 0), f_uibd, rlbl);

	dtlbl := "ECB " + latest_date;
	dw := f_sm.width(dtlbl);
	if(br.max.x + 10 + f_big.width(title) + 20 + dw < r_btn_ref.min.x - 12)
		img.text((r_btn_ref.min.x - 12 - dw, 20), c_muted, (0, 0), f_sm, dtlbl);
}

draw_cards(img: ref Image, w: int)
{
	nt := len targets;
	if(nt == 0)
		return;
	if(len r_cards != nt)
		r_cards = array[nt] of Rect;

	y0 := HERO_H + 8;
	y1 := HERO_H + CARDS_H - 6;
	pad := 14;
	gap := 10;
	cw := (w - pad * 2 - gap * (nt - 1)) / nt;
	vd := visible_days();

	for(i := 0; i < nt; i++){
		x0 := pad + i * (cw + gap);
		r := Rect((x0, y0), (x0 + cw, y1));
		r_cards[i] = r;

		bg := c_cardbg;
		bdr := c_border;
		bw := 1;
		if(i == sel_target){
			bg = c_bluebg;
			bdr = c_blue;
			bw = 2;
		}
		img.draw(r, bg, nil, (0, 0));
		img.border(r, bw, bdr, (0, 0));

		pair := sys->sprint("%s / %s", targets[i], base_ccy);
		img.text((x0 + 10, y0 + 8), c_muted, (0, 0), f_smbd, pair);

		v := latest_vals[i];
		vstr := "—";
		if(v > 0.0)
			vstr = sys->sprint("%.4f", 1.0 / v);
		img.text((x0 + 10, y0 + 26), c_ink, (0, 0), f_big, vstr);

		# Period % change pill on top-right of card (for 1 TARGET in BASE)
		if(len vd >= 2 && i < len vd[0].vals && i < len vd[len vd - 1].vals){
			v0 := vd[0].vals[i];
			v1 := vd[len vd - 1].vals[i];
			if(v0 > 0.0 && v1 > 0.0){
				inv0 := 1.0 / v0;
				inv1 := 1.0 / v1;
				pct := ((inv1 - inv0) / inv0) * 100.0;
				sign := "+";
				fg := c_green;
				pbg := c_greenbg;
				if(pct < 0.0){
					sign = "";
					fg = c_red;
					pbg = c_redbg;
				}
				pstr := sys->sprint("%s%.1f%%", sign, pct);
				pw := f_smbd.width(pstr) + 10;
				if(x0 + 10 + f_smbd.width(pair) + 6 + pw < x0 + cw - 8){
					pr := Rect((x0 + cw - 8 - pw, y0 + 6), (x0 + cw - 8, y0 + 23));
					img.draw(pr, pbg, nil, (0, 0));
					img.text((pr.min.x + 5, pr.min.y + 2), fg, (0, 0), f_smbd, pstr);
				}
			}
		}

		# Inverse rate on bottom line (1 BASE in TARGET)
		if(v > 0.0){
			inv := sys->sprint("1 %s = %.4f %s", base_ccy, v, targets[i]);
			img.text((x0 + 10, y0 + 50), c_body, (0, 0), f_sm, inv);
		}
	}
}

draw_range_bar(img: ref Image, w: int)
{
	y0 := HERO_H + CARDS_H;
	y1 := y0 + TBAR_H;
	img.draw(Rect((0, y0), (w, y1)), c_barbg, nil, (0, 0));
	img.draw(Rect((0, y0), (w, y0 + 1)), c_border, nil, (0, 0));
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

	if(sel_target >= 0 && sel_target < len targets){
		leg := sys->sprint("Selected: 1 %s in %s  (dashed: period average)", targets[sel_target], base_ccy);
		lw := f_sm.width(leg);
		if(x + 16 + lw < w - 14)
			img.text((w - 14 - lw, y0 + (TBAR_H - f_sm.height) / 2), c_muted, (0, 0), f_sm, leg);
	}
}

draw_chart(img: ref Image, w, h: int)
{
	cy0 := HERO_H + CARDS_H + TBAR_H + 6;
	cy1 := h - STAT_H - 6;
	if(cy1 - cy0 < 90)
		return;

	pl := 62;
	pr := 18;
	pt := 12;
	pb := 26;
	r_plot = Rect((pl, cy0 + pt), (w - pr, cy1 - pb));
	if(r_plot.dx() < 60 || r_plot.dy() < 40)
		return;

	vd := visible_days();
	n := len vd;
	if(n == 0 || sel_target < 0 || sel_target >= len targets){
		img.border(r_plot, 1, c_border, (0, 0));
		img.text((r_plot.min.x + 16, r_plot.min.y + 16), c_muted, (0, 0), f_ui, "Fetching historical ECB exchange rates...");
		return;
	}

	ymin := 1e18;
	ymax := -1e18;
	sum := 0.0;
	cnt := 0;
	for(i := 0; i < n; i++){
		raw := vd[i].vals[sel_target];
		if(raw <= 0.0) continue;
		v := 1.0 / raw;
		if(v < ymin) ymin = v;
		if(v > ymax) ymax = v;
		sum += v;
		cnt++;
	}
	if(cnt == 0)
		return;
	avg := sum / real cnt;
	pad := (ymax - ymin) * 0.12;
	if(pad < 0.005) pad = 0.005;
	ymin -= pad;
	ymax += pad;
	yspan := ymax - ymin;

	# Horizontal grid lines & Y axis labels
	nticks := 5;
	for(t := 0; t <= nticks; t++){
		v := ymin + (yspan * real t) / real nticks;
		gy := val_to_y(v, ymin, yspan);
		img.draw(Rect((r_plot.min.x, gy), (r_plot.max.x, gy + 1)), c_grid, nil, (0, 0));
		lbl := sys->sprint("%.4f", v);
		lw := f_sm.width(lbl);
		img.text((r_plot.min.x - 6 - lw, gy - f_sm.height / 2), c_muted, (0, 0), f_sm, lbl);
	}

	# Dashed period average line
	yavg := val_to_y(avg, ymin, yspan);
	for(dx := r_plot.min.x; dx < r_plot.max.x; dx += 10){
		x2 := dx + 5;
		if(x2 > r_plot.max.x) x2 = r_plot.max.x;
		img.draw(Rect((dx, yavg), (x2, yavg + 1)), c_amber, nil, (0, 0));
	}

	# Line plot (1 TARGET in BASE)
	ppts := array[n] of Point;
	pw := r_plot.dx();
	for(i = 0; i < n; i++){
		px := r_plot.min.x;
		if(n > 1)
			px = r_plot.min.x + (i * (pw - 1)) / (n - 1);
		pv := avg;
		if(vd[i].vals[sel_target] > 0.0)
			pv = 1.0 / vd[i].vals[sel_target];
		ppts[i] = Point(px, val_to_y(pv, ymin, yspan));
	}
	for(i = 0; i < n - 1; i++)
		img.line(ppts[i], ppts[i + 1], Draw->Enddisc, Draw->Enddisc, 1, c_blue, (0, 0));

	# Bottom border & X labels
	img.draw(Rect((r_plot.min.x, r_plot.max.y), (r_plot.max.x, r_plot.max.y + 1)), c_border, nil, (0, 0));
	nxl := 6;
	if(n < nxl) nxl = n;
	last_x := -999;
	for(k := 0; k < nxl; k++){
		pi := 0;
		if(nxl > 1) pi = (k * (n - 1)) / (nxl - 1);
		xlbl := vd[pi].date;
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

		d0 := vd[hover_idx];
		raw := d0.vals[sel_target];
		tc := targets[sel_target];
		l1 := "";
		l2 := "";
		if(raw > 0.0){
			l1 = sys->sprint("%s  —  1 %s = %.4f %s", d0.date, tc, 1.0 / raw, base_ccy);
			l2 = sys->sprint("Inverse: 1 %s = %.4f %s   (Avg: %.4f %s)", base_ccy, raw, tc, avg, base_ccy);
		}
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
	hint := "1-5: Pair   R: Refresh   Q: Quit";
	hw := f_sm.width(hint);
	if(12 + f_sm.width(status_msg) + 20 + hw < w)
		img.text((w - 12 - hw, ty), c_muted, (0, 0), f_sm, hint);
}

# --- CLI Self-Test (-t) ---

run_selftest()
{
	if(norm_ccy("ukp") != "GBP" || norm_ccy(" chf ") != "CHF"){
		sys->fprint(sys->fildes(2), "FAIL: norm_ccy failed\n");
		raise "fail:test";
	}
	base_ccy = "NZD";
	set_targets_csv("USD,EUR,CHF,UKP");
	if(len targets != 4 || targets[3] != "GBP"){
		sys->fprint(sys->fildes(2), "FAIL: set_targets_csv expected GBP, got %s\n", targets_csv());
		raise "fail:test";
	}
	jp := "/tmp/currency_selftest.json";
	fd := sys->create(jp, Sys->OWRITE, 8r664);
	sample := "{\"base\":\"NZD\",\"end_date\":\"2026-12-28\",\"rates\":{" +
		"\"2026-12-28\":{\"USD\":0.58,\"EUR\":0.53,\"CHF\":0.50,\"GBP\":0.45}," +
		"\"2026-12-27\":{\"USD\":0.57,\"EUR\":0.52,\"CHF\":0.49,\"GBP\":0.44}}}";
	sys->write(fd, array of byte sample, len array of byte sample);
	fd = nil;
	(arr, edt, err) := parse_series_json(jp, targets);
	sys->remove(jp);
	if(err != nil || len arr != 2 || arr[0].date != "2026-12-27" || arr[1].date != "2026-12-28" || edt != "2026-12-28"){
		sys->fprint(sys->fildes(2), "FAIL: parse_series_json err=%s n=%d\n", err, len arr);
		raise "fail:test";
	}
	sys->print("wm/currency: self-test passed (base=%s targets=%s latest=%s USD=%.4f GBP=%.4f)\n",
		base_ccy, targets_csv(), edt, arr[1].vals[0], arr[1].vals[3]);
}
