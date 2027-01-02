implement WmVT;

#
# wm/vt — Vanguard Total World Stock ETF (VT) Graphical Price Tracker
#   - Live data from Yahoo Finance Chart API (no API key required)
#   - 8 timeframes: Day (1D), Month (1M), Quarter (3M), Year (1Y),
#     2 Year (2Y), 5 Year (5Y), 10 Year (10Y), and All Time (All)
#   - Interactive area + line chart with hover crosshair & point readout
#   - Period change, High/Low, 52-Week High/Low, and Volume summary
#   - Keys: 1-8 switch timeframe, R refresh, Q quit; -t CLI self-test
#

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Font, Image, Point, Rect, Pointer: import draw;
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "json.m";
	json: JSON;
	JValue: import json;
include "daytime.m";
	daytime: Daytime;
	Tm: import daytime;
include "styx.m";
	styx: Styx;
	Tmsg, Rmsg: import styx;
include "styxservers.m";
	styxservers: Styxservers;
	Styxserver, Fid, Navigator, Navop: import styxservers;
include "sh.m";
include "tk.m";
include "wmclient.m";
	wmclient: Wmclient;
	Window: import wmclient;
include "keyboard.m";
include "httpget.m";
	httpget: Httpget;

WmVT: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

# Layout constants
HERO_H: con 96;
TBAR_H: con 42;
STAT_H: con 28;
MOUNT_PT:        con "/mnt/vt";
VT_ADDR_FILE:    con "/tmp/vt.addr";
FX_CACHE:        con "/usr/inferno/lib/fx_rates.tsv";
TICKER_CONF:     con "/usr/inferno/lib/ticker.conf";
DEF_TICKER_CONF: con "/lib/finance/ticker.conf.example";

cfg_ticker := "VT";
cfg_name   := "Vanguard Total World Stock ETF";

# 9P Qid paths
QROOT, QPRICE, QSUMMARY, QHISTORY, QRATES, QCTL, QEVENT: con iota;
VT_FS_NAMES := array[] of { "", "price", "summary", "history", "rates", "ctl", "event" };

FxRates: adt {
	aud: real;	# 1 NZD in AUD
	usd: real;	# 1 NZD in USD
	eur: real;	# 1 NZD in EUR
	gbp: real;	# 1 NZD in GBP
	chf: real;	# 1 NZD in CHF
	date: string;
	live: int;
};

FsReq: adt {
	qpath: big;
	offset: big;
	count: int;
	data: array of byte;
	iswrite: int;
	evmsg: ref Tmsg.Read;
	rreply: chan of (array of byte, string);
	wreply: chan of (int, string);
};

# Palette (Neutral Modern Light)
C_BG:       con int 16rffffffff;
C_BARBG:    con int 16rf4f4f5ff;
C_HEROBG:   con int 16rf8fafcff;
C_BORDER:   con int 16rd4d4d8ff;
C_GRID:     con int 16re4e4e7ff;
C_INK:      con int 16r09090bff;
C_BODY:     con int 16r27272aff;
C_MUTED:    con int 16r71717aff;
C_BADGEBG:  con int 16r18181bff;
C_BLUE:     con int 16r2563ebff;
C_BLUEBG:   con int 16rdbeafeff;
C_GREEN:    con int 16r16a34aff;
C_GREENBG:  con int 16rdcfce7ff;
C_GREENFIL: con int 16recfdf5ff;
C_RED:      con int 16rdc2626ff;
C_REDBG:    con int 16rfee2e2ff;
C_REDFIL:   con int 16rfef2f2ff;
C_CROSS:    con int 16r94a3b8ff;
C_TIPBG:    con int 16r18181bff;

RangeSpec: adt {
	label: string;
	title: string;
	yrange: string;
	interval: string;
};

ChartPt: adt {
	ts: int;
	close: real;
	vol: big;
};

ChartData: adt {
	range_idx: int;
	price: real;
	prev_close: real;
	high52: real;
	low52: real;
	day_high: real;
	day_low: real;
	day_vol: big;
	gmtoff: int;
	pts: array of ChartPt;
};

FetchMsg: adt {
	seq: int;
	data: ref ChartData;
	fx: ref FxRates;
	err: string;
};

RANGES := array[] of {
	RangeSpec("1D",  "Day",      "1d",  "5m"),
	RangeSpec("1W",  "Week",     "5d",  "15m"),
	RangeSpec("1M",  "Month",    "1mo", "1d"),
	RangeSpec("3M",  "Quarter",  "3mo", "1d"),
	RangeSpec("6M",  "6 Month",  "6mo", "1d"),
	RangeSpec("YTD", "YTD",      "ytd", "1d"),
	RangeSpec("1Y",  "Year",     "1y",  "1d"),
	RangeSpec("2Y",  "2 Year",   "2y",  "1wk"),
	RangeSpec("5Y",  "5 Year",   "5y",  "1wk"),
	RangeSpec("10Y", "10 Year",  "10y", "1mo"),
	RangeSpec("All", "All Time", "max", "1mo"),
};

SHORT_MONS := array[] of {
	"Jan", "Feb", "Mar", "Apr", "May", "Jun",
	"Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
};

# Graphics resources
display: ref Display;
f_ui, f_uibd, f_sm, f_big, f_price: ref Font;
c_bg, c_barbg, c_herobg, c_border, c_grid: ref Image;
c_ink, c_body, c_muted, c_badgebg, c_blue, c_bluebg: ref Image;
c_green, c_greenbg, c_greenfil, c_red, c_redbg, c_redfil: ref Image;
c_cross, c_tipbg: ref Image;

bufimg: ref Image;
bufw := 0;
bufh := 0;

# State
cur_range := 0;		# 0 = 1D
chart: ref ChartData;
fxrates: ref FxRates;
hover_idx := -1;
loading := 0;
fetch_seq := 0;
tmp_counter := 0;
status_msg := "Loading VT...";
resc: chan of ref FetchMsg;
fetchreqc: chan of (int, int);
vtsrv: ref Styxserver;
evwaiters: list of ref Tmsg.Read;
evqueue: list of string;
vt_closing := 0;
vt_bound_addr := "";
vt_listen_donec: chan of int;
vt_listen_cfd: ref Sys->FD;
vt_tcp_cfds: list of ref Sys->FD;

# Hit rects
r_range_btns: array of Rect;
r_refresh: Rect;
r_plot: Rect;

init(ctxt: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
	json = load JSON JSON->PATH;
	daytime = load Daytime Daytime->PATH;
	httpget = load Httpget Httpget->PATH;
	if(bufio == nil || json == nil || daytime == nil || httpget == nil){
		sys->fprint(sys->fildes(2), "wm/vt: cannot load bufio/json/daytime/httpget\n");
		raise "fail:load";
	}
	json->init(bufio);
	httpget->init();
	load_ticker_conf();
	if(argv != nil && tl argv != nil){
		a := hd tl argv;
		if(a == "-t"){
			run_selftest();
			return;
		}
		if(len a > 0 && a[0] != '-'){
			cfg_ticker = a;
			cfg_name = a;
		}
	}
	status_msg = "Loading " + cfg_ticker + "...";
	fxrates = load_fx_cache();

	sys->pctl(Sys->NEWPGRP | Sys->FORKNS, nil);

	# Isolated curl daemon BEFORE wm/styx FDs so curl never shares styx/wm channels
	resc = chan of ref FetchMsg;
	fetchreqc = chan of (int, int);
	fready := chan of int;
	spawn fetch_daemon(fready);
	<-fready;

	draw = load Draw Draw->PATH;
	wmclient = load Wmclient Wmclient->PATH;
	if(draw == nil || wmclient == nil){
		sys->fprint(sys->fildes(2), "wm/vt: cannot load draw/wmclient\n");
		raise "fail:load";
	}
	wmclient->init();
	if(ctxt == nil)
		ctxt = wmclient->makedrawcontext();
	if(ctxt == nil){
		sys->fprint(sys->fildes(2), "wm/vt: no draw context\n");
		raise "fail:nodraw";
	}
	display = ctxt.display;
	init_resources();

	win := wmclient->window(ctxt, "Vanguard VT — Total World Stock ETF", Wmclient->Appl);
	sz := win.displayr.size();
	ww := 860;
	wh := 580;
	if(ww > sz.x - 40) ww = sz.x - 40;
	if(wh > sz.y - 60) wh = sz.y - 60;
	if(ww < 640) ww = 640;
	if(wh < 420) wh = 420;
	win.reshape(((0, 0), (ww, wh)));
	win.onscreen("place");
	win.startinput("kbd" :: "ptr" :: nil);

	r_range_btns = array[len RANGES] of Rect;

	(srv, navc, reqc) := start_vtfs(MOUNT_PT);
	vtsrv = srv;

	start_fetch(cur_range);
	redraw(win);

	prev_b := 0;
	for(;;) alt {
	ctl := <-win.ctl or
	ctl = <-win.ctxt.ctl =>
		if(ctl == "exit"){
			shutdown_vtfs(MOUNT_PT);
			sys->sleep(50);
			win.wmctl(ctl);
			exit;
		}
		win.wmctl(ctl);
		redraw(win);

	nav := <-navc =>
		handle_nav(nav);

	req := <-reqc =>
		if(handle_fsreq(srv, req))
			redraw(win);

	msg := <-resc =>
		handle_fetch_msg(win, msg);

	p := <-win.ctxt.ptr =>
		if(win.pointer(*p))
			continue;
		if(win.image == nil)
			continue;
		lx := p.xy.x - win.image.r.min.x;
		ly := p.xy.y - win.image.r.min.y;
		b := p.buttons;
		if((b & 1) && !(prev_b & 1)){
			handle_click(win, lx, ly);
		} else if(b == 0){
			update_hover(win, lx, ly);
		}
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
	f_big   = load_font("/fonts/vera/verabd/verabd.18.font");
	f_price = load_font("/fonts/vera/verabd/verabd.24.font");

	c_bg       = display.color(C_BG);
	c_barbg    = display.color(C_BARBG);
	c_herobg   = display.color(C_HEROBG);
	c_border   = display.color(C_BORDER);
	c_grid     = display.color(C_GRID);
	c_ink      = display.color(C_INK);
	c_body     = display.color(C_BODY);
	c_muted    = display.color(C_MUTED);
	c_badgebg  = display.color(C_BADGEBG);
	c_blue     = display.color(C_BLUE);
	c_bluebg   = display.color(C_BLUEBG);
	c_green    = display.color(C_GREEN);
	c_greenbg  = display.color(C_GREENBG);
	c_greenfil = display.color(C_GREENFIL);
	c_red      = display.color(C_RED);
	c_redbg    = display.color(C_REDBG);
	c_redfil   = display.color(C_REDFIL);
	c_cross    = display.color(C_CROSS);
	c_tipbg    = display.color(C_TIPBG);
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

# --- Yahoo Finance API Fetching ---

load_ticker_conf()
{
	bio := bufio->open(TICKER_CONF, Bufio->OREAD);
	if(bio == nil) bio = bufio->open(DEF_TICKER_CONF, Bufio->OREAD);
	if(bio == nil) return;
	while((line := bio.gets('\n')) != nil){
		ln := trim_str(line);
		if(len ln == 0 || ln[0] == '#') continue;
		eq := -1;
		for(i := 0; i < len ln; i++)
			if(ln[i] == '='){ eq = i; break; }
		if(eq <= 0) continue;
		k := trim_str(ln[0:eq]);
		v := trim_str(ln[eq + 1:]);
		if(len v == 0) continue;
		if(k == "ticker") cfg_ticker = v;
		else if(k == "name") cfg_name = v;
	}
	bio.close();
}

trim_str(s: string): string
{
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\r' || s[i] == '\n')) i++;
	j := len s;
	while(j > i && (s[j - 1] == ' ' || s[j - 1] == '\t' || s[j - 1] == '\r' || s[j - 1] == '\n')) j--;
	return s[i:j];
}

range_url(idx: int): string
{
	rs := RANGES[idx];
	return "https://query1.finance.yahoo.com/v8/finance/chart/" + cfg_ticker + "?range=" +
		rs.yrange + "&interval=" + rs.interval;
}

start_fetch(idx: int)
{
	cur_range = idx;
	fetch_seq++;
	seq := fetch_seq;
	loading = 1;
	hover_idx = -1;
	status_msg = "Fetching VT (" + RANGES[idx].title + ")...";
	if(fetchreqc != nil)
		fetchreqc <-= (seq, idx);
}

fetch_daemon(ready: chan of int)
{
	sys->pctl(Sys->FORKFD | Sys->FORKNS, nil);
	ready <-= 1;
	for(;;){
		(seq, idx) := <-fetchreqc;
		fetch_worker(seq, idx);
	}
}

fetch_worker(seq, idx: int)
{
	url := range_url(idx);
	tmp_counter++;
	path := sys->sprint("/tmp/wmvt_%d_%d.json", sys->pctl(0, nil), tmp_counter);
	(nil, err) := httpget->get_file(url, path, nil, 2 * 1024 * 1024);
	if(err != nil){
		sys->remove(path);
		resc <-= ref FetchMsg(seq, nil, nil, "HTTP error: " + err);
		return;
	}

	(cd, perr) := parse_chart_file(path, idx);
	sys->remove(path);

	# Also fetch live NZD -> USD, EUR, GBP rates via Frankfurter (ECB)
	fx := fetch_fx_rates();
	if(fx != nil)
		save_fx_cache(fx);

	resc <-= ref FetchMsg(seq, cd, fx, perr);
}

fetch_fx_rates(): ref FxRates
{
	url := "https://api.frankfurter.dev/v1/latest?base=NZD&symbols=AUD,USD,EUR,GBP,CHF";
	tmp_counter++;
	path := sys->sprint("/tmp/wmvt_fx_%d_%d.json", sys->pctl(0, nil), tmp_counter);
	(nil, err) := httpget->get_file(url, path, nil, 65536);
	if(err != nil){
		sys->remove(path);
		return nil;
	}
	ib := bufio->open(path, Bufio->OREAD);
	if(ib == nil){
		sys->remove(path);
		return nil;
	}
	(jv, jerr) := json->readjson(ib);
	ib.close();
	sys->remove(path);
	if(jerr != nil || jv == nil)
		return nil;
	rv := jv.get("rates");
	if(rv == nil)
		return nil;
	aud := jreal(rv, "AUD");
	if(aud <= 0.0)
		aud = 0.90;
	usd := jreal(rv, "USD");
	eur := jreal(rv, "EUR");
	gbp := jreal(rv, "GBP");
	chf := jreal(rv, "CHF");
	if(chf <= 0.0)
		chf = 0.50;
	dt := "";
	dv := jv.get("date");
	if(dv != nil){
		pick ds := dv { String => dt = ds.s; }
	}
	if(usd <= 0.0 || eur <= 0.0 || gbp <= 0.0)
		return nil;
	return ref FxRates(aud, usd, eur, gbp, chf, dt, 1);
}

format_rates_tsv(fx: ref FxRates): string
{
	out := sys->sprint("# base=NZD date=%s\n", fx.date);
	out += "NZD\t1.00000\n";
	out += sys->sprint("AUD\t%.5f\n", fx.aud);
	out += sys->sprint("USD\t%.5f\n", fx.usd);
	out += sys->sprint("EUR\t%.5f\n", fx.eur);
	out += sys->sprint("GBP\t%.5f\n", fx.gbp);
	out += sys->sprint("CHF\t%.5f\n", fx.chf);
	return out;
}

save_fx_cache(fx: ref FxRates)
{
	fd := sys->create(FX_CACHE, Sys->OWRITE, 8r664);
	if(fd == nil)
		return;
	b := array of byte format_rates_tsv(fx);
	sys->write(fd, b, len b);
}

load_fx_cache(): ref FxRates
{
	fx := ref FxRates(0.90, 0.58, 0.53, 0.45, 0.50, "default", 0);
	ib := bufio->open(FX_CACHE, Bufio->OREAD);
	if(ib == nil)
		return fx;
	while((line := ib.gets('\n')) != nil){
		(nf, fl) := sys->tokenize(line, " \t\r\n");
		if(nf < 2) continue;
		k := hd fl;
		v := hd tl fl;
		if(k == "#"){
			for(l := fl; l != nil; l = tl l){
				tok := hd l;
				if(len tok > 5 && tok[0:5] == "date=")
					fx.date = tok[5:];
			}
			continue;
		}
		case k {
		"AUD" => fx.aud = real v;
		"USD" => fx.usd = real v;
		"EUR" => fx.eur = real v;
		"GBP" => fx.gbp = real v;
		"CHF" => fx.chf = real v;
		}
	}
	ib.close();
	return fx;
}

jreal(obj: ref JValue, key: string): real
{
	if(obj == nil)
		return 0.0;
	v := obj.get(key);
	if(v == nil)
		return 0.0;
	pick vv := v {
	Real => return vv.value;
	Int =>  return real vv.value;
	* =>    return 0.0;
	}
}

jbig(obj: ref JValue, key: string): big
{
	if(obj == nil)
		return big 0;
	v := obj.get(key);
	if(v == nil)
		return big 0;
	pick vv := v {
	Int =>  return vv.value;
	Real => return big vv.value;
	* =>    return big 0;
	}
}

parse_chart_file(path: string, idx: int): (ref ChartData, string)
{
	ib := bufio->open(path, Bufio->OREAD);
	if(ib == nil)
		return (nil, "cannot open response");
	(jv, err) := json->readjson(ib);
	ib.close();
	if(err != nil || jv == nil)
		return (nil, "JSON parse error: " + err);

	ch := jv.get("chart");
	if(ch == nil)
		return (nil, "missing chart object");
	rv := ch.get("result");
	if(rv == nil)
		return (nil, "no chart result");

	res0: ref JValue;
	pick ra := rv {
	Array =>
		if(len ra.a == 0)
			return (nil, "empty chart result");
		res0 = ra.a[0];
	* =>
		return (nil, "unexpected chart result");
	}

	meta := res0.get("meta");
	price := jreal(meta, "regularMarketPrice");
	prev_close := jreal(meta, "chartPreviousClose");
	high52 := jreal(meta, "fiftyTwoWeekHigh");
	low52 := jreal(meta, "fiftyTwoWeekLow");
	day_high := jreal(meta, "regularMarketDayHigh");
	day_low := jreal(meta, "regularMarketDayLow");
	day_vol := jbig(meta, "regularMarketVolume");
	gmtoff := int jbig(meta, "gmtoffset");

	tsv := res0.get("timestamp");
	ind := res0.get("indicators");
	if(tsv == nil || ind == nil)
		return (nil, "missing series data");
	qv := ind.get("quote");
	if(qv == nil)
		return (nil, "missing quote array");

	q0: ref JValue;
	pick qa := qv {
	Array =>
		if(len qa.a == 0)
			return (nil, "empty quote array");
		q0 = qa.a[0];
	* =>
		return (nil, "unexpected quote array");
	}

	clv := q0.get("close");
	volv := q0.get("volume");
	if(clv == nil)
		return (nil, "missing close prices");

	ts_arr: array of ref JValue;
	cl_arr: array of ref JValue;
	vol_arr: array of ref JValue;

	pick ta := tsv { Array => ts_arr = ta.a; }
	pick ca := clv { Array => cl_arr = ca.a; }
	if(volv != nil){
		pick va := volv { Array => vol_arr = va.a; }
	}
	if(ts_arr == nil || cl_arr == nil)
		return (nil, "invalid series arrays");

	n := len ts_arr;
	if(len cl_arr < n)
		n = len cl_arr;

	pts := array[n] of ChartPt;
	cnt := 0;
	for(i := 0; i < n; i++){
		cval := -1.0;
		pick ce := cl_arr[i] {
		Real => cval = ce.value;
		Int =>  cval = real ce.value;
		}
		if(cval <= 0.0)
			continue;
		ts := 0;
		pick te := ts_arr[i] {
		Int =>  ts = int te.value;
		Real => ts = int te.value;
		}
		vv := big 0;
		if(vol_arr != nil && i < len vol_arr){
			pick ve := vol_arr[i] {
			Int =>  vv = ve.value;
			Real => vv = big ve.value;
			}
		}
		pts[cnt++] = ChartPt(ts, cval, vv);
	}
	if(cnt == 0)
		return (nil, "no valid price points");

	if(price <= 0.0)
		price = pts[cnt - 1].close;

	return (ref ChartData(idx, price, prev_close, high52, low52, day_high, day_low, day_vol, gmtoff, pts[0:cnt]), nil);
}

handle_fetch_msg(win: ref Window, msg: ref FetchMsg)
{
	if(msg.seq != fetch_seq)
		return;
	loading = 0;
	if(msg.fx != nil)
		fxrates = msg.fx;
	if(msg.err != nil || msg.data == nil){
		status_msg = "Error: " + msg.err;
	} else {
		chart = msg.data;
		hover_idx = -1;
		status_msg = sys->sprint("9P: /mnt/vt  |  %d pts (%s)  |  NZD: %.4f AUD / %.4f USD / %.4f EUR / %.4f CHF / %.4f GBP",
			len chart.pts, RANGES[chart.range_idx].title,
			fxrates.aud, fxrates.usd, fxrates.eur, fxrates.chf, fxrates.gbp);
		emit_event(vtsrv, "update\n");
	}
	redraw(win);
}

# --- Input Handling ---

in_rect(x, y: int, r: Rect): int
{
	return x >= r.min.x && x < r.max.x && y >= r.min.y && y < r.max.y;
}

handle_click(win: ref Window, lx, ly: int)
{
	if(in_rect(lx, ly, r_refresh)){
		start_fetch(cur_range);
		redraw(win);
		return;
	}
	for(i := 0; i < len r_range_btns; i++){
		if(in_rect(lx, ly, r_range_btns[i])){
			if(i != cur_range || chart == nil){
				start_fetch(i);
				redraw(win);
			}
			return;
		}
	}
}

update_hover(win: ref Window, lx, ly: int)
{
	if(chart == nil || len chart.pts < 2){
		if(hover_idx != -1){
			hover_idx = -1;
			redraw(win);
		}
		return;
	}
	nh := -1;
	if(in_rect(lx, ly, r_plot)){
		pw := r_plot.dx();
		if(pw > 1){
			n := len chart.pts;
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
		shutdown_vtfs(MOUNT_PT);
		sys->sleep(50);
		win.wmctl("exit");
		exit;
	'r' or 'R' =>
		start_fetch(cur_range);
		redraw(win);
	'1' to '9' =>
		idx := c - '1';
		if(idx >= 0 && idx < len RANGES){
			start_fetch(idx);
			redraw(win);
		}
	Keyboard->Left =>
		if(cur_range > 0){
			start_fetch(cur_range - 1);
			redraw(win);
		}
	Keyboard->Right =>
		if(cur_range < len RANGES - 1){
			start_fetch(cur_range + 1);
			redraw(win);
		}
	}
}

# --- Formatting Helpers ---

fmt_vol(v: big): string
{
	if(v >= big 1000000)
		return sys->sprint("%.2fM", real v / 1000000.0);
	if(v >= big 1000)
		return sys->sprint("%.1fK", real v / 1000.0);
	return sys->sprint("%bd", v);
}

fmt_ts(ts, gmtoff, ridx: int): string
{
	tm := daytime->gmt(ts + gmtoff);
	if(ridx == 0)
		return sys->sprint("%02d:%02d", tm.hour, tm.min);
	if(ridx <= 6)
		return sys->sprint("%s %02d", SHORT_MONS[tm.mon], tm.mday);
	if(ridx == 7)
		return sys->sprint("%s %02d", SHORT_MONS[tm.mon], (tm.year + 1900) % 100);
	return sys->sprint("%04d", tm.year + 1900);
}

fmt_ts_full(ts, gmtoff, ridx: int): string
{
	tm := daytime->gmt(ts + gmtoff);
	if(ridx <= 1)
		return sys->sprint("%s %02d, %02d:%02d EST", SHORT_MONS[tm.mon], tm.mday, tm.hour, tm.min);
	return sys->sprint("%s %02d, %04d", SHORT_MONS[tm.mon], tm.mday, tm.year + 1900);
}

# --- Drawing ---

redraw(win: ref Window)
{
	if(win.image == nil)
		return;
	w := win.image.r.dx();
	h := win.image.r.dy();
	if(w < 120 || h < 120)
		return;

	if(bufimg == nil || bufw != w || bufh != h){
		bufimg = display.newimage(Rect((0, 0), (w, h)), win.image.chans, 0, Draw->White);
		bufw = w;
		bufh = h;
	}
	img := bufimg;
	img.draw(Rect((0, 0), (w, h)), c_bg, nil, (0, 0));

	draw_hero(img, w);
	draw_range_bar(img, w);
	draw_chart(img, w, h);
	draw_statusbar(img, w, h);

	win.image.draw(win.image.r, img, nil, (0, 0));
	display.image.flush(Draw->Flushnow);
}

period_baseline(cd: ref ChartData): real
{
	if(cd.range_idx == 0 && cd.prev_close > 0.0)
		return cd.prev_close;
	if(len cd.pts > 0)
		return cd.pts[0].close;
	return cd.price;
}

draw_hero(img: ref Image, w: int)
{
	img.draw(Rect((0, 0), (w, HERO_H)), c_herobg, nil, (0, 0));
	img.draw(Rect((0, HERO_H - 1), (w, HERO_H)), c_border, nil, (0, 0));

	# Ticker badge
	tw := f_uibd.width(cfg_ticker) + 16;
	br := Rect((14, 12), (14 + tw, 36));
	img.draw(br, c_badgebg, nil, (0, 0));
	img.text((br.min.x + 8, br.min.y + (24 - f_uibd.height) / 2), c_bg, (0, 0), f_uibd, cfg_ticker);

	img.text((br.max.x + 10, 14), c_ink, (0, 0), f_big, cfg_name);
	ex_x := br.max.x + 10 + f_big.width(cfg_name) + 12;
	if(ex_x + 110 < w - 110)
		img.text((ex_x, 18), c_muted, (0, 0), f_sm, "NYSEArca  USD");

	# Refresh button top right
	rlbl := "Refresh";
	if(loading)
		rlbl = "Loading...";
	rw := f_uibd.width(rlbl) + 20;
	r_refresh = Rect((w - 14 - rw, 10), (w - 14, 38));
	rbg := c_bg; rbdr := c_border; rfg := c_ink;
	if(loading){ rbg = c_bluebg; rbdr = c_blue; rfg = c_blue; }
	img.draw(r_refresh, rbg, nil, (0, 0));
	img.border(r_refresh, 1, rbdr, (0, 0));
	img.text((r_refresh.min.x + 10, r_refresh.min.y + (28 - f_uibd.height) / 2), rfg, (0, 0), f_uibd, rlbl);

	if(chart == nil){
		msg := "Fetching live VT market data...";
		if(!loading)
			msg = status_msg;
		img.text((14, 52), c_muted, (0, 0), f_ui, msg);
		return;
	}

	# Price + period change pill
	base := period_baseline(chart);
	disp_p := chart.price;
	if(hover_idx >= 0 && hover_idx < len chart.pts)
		disp_p = chart.pts[hover_idx].close;

	chg := disp_p - base;
	pct := 0.0;
	if(base > 0.0)
		pct = (chg / base) * 100.0;

	pstr := sys->sprint("$%.2f", disp_p);
	img.text((14, 48), c_ink, (0, 0), f_price, pstr);

	px := 14 + f_price.width(pstr) + 14;
	sign := "+";
	fg := c_green;
	bg := c_greenbg;
	if(chg < 0.0){
		sign = "";
		fg = c_red;
		bg = c_redbg;
	}
	cstr := sys->sprint("%s%.2f (%s%.2f%%)  %s", sign, chg, sign, pct, RANGES[chart.range_idx].title);
	cw := f_uibd.width(cstr) + 18;
	cr := Rect((px, 51), (px + cw, 77));
	img.draw(cr, bg, nil, (0, 0));
	img.border(cr, 1, fg, (0, 0));
	img.text((cr.min.x + 9, cr.min.y + (26 - f_uibd.height) / 2), fg, (0, 0), f_uibd, cstr);

	# Right-aligned 52W / Day stats
	stats := sys->sprint("52W: $%.2f - $%.2f   Vol: %s", chart.low52, chart.high52, fmt_vol(chart.day_vol));
	sw := f_sm.width(stats);
	if(cr.max.x + 16 + sw < w - 14)
		img.text((w - 14 - sw, 58), c_muted, (0, 0), f_sm, stats);
}

draw_range_bar(img: ref Image, w: int)
{
	y0 := HERO_H;
	y1 := y0 + TBAR_H;
	img.draw(Rect((0, y0), (w, y1)), c_barbg, nil, (0, 0));
	img.draw(Rect((0, y1 - 1), (w, y1)), c_border, nil, (0, 0));

	x := 14;
	by := y0 + 7;
	bh := 28;
	for(i := 0; i < len RANGES; i++){
		lbl := RANGES[i].label;
		bw := f_uibd.width(lbl) + 22;
		if(bw < 48) bw = 48;
		r := Rect((x, by), (x + bw, by + bh));
		r_range_btns[i] = r;
		bg := c_bg; bdr := c_border; fg := c_body;
		if(i == cur_range){
			bg = c_bluebg;
			bdr = c_blue;
			fg = c_blue;
		}
		img.draw(r, bg, nil, (0, 0));
		img.border(r, 1, bdr, (0, 0));
		tw := f_uibd.width(lbl);
		img.text((x + (bw - tw) / 2, by + (bh - f_uibd.height) / 2), fg, (0, 0), f_uibd, lbl);
		x += bw + 6;
	}

	# Period high/low on right side of range bar
	if(chart != nil && len chart.pts > 0){
		pmin := chart.pts[0].close;
		pmax := chart.pts[0].close;
		for(k := 1; k < len chart.pts; k++){
			v := chart.pts[k].close;
			if(v < pmin) pmin = v;
			if(v > pmax) pmax = v;
		}
		hl := sys->sprint("Range: $%.2f - $%.2f", pmin, pmax);
		hw := f_sm.width(hl);
		if(x + 14 + hw < w - 14)
			img.text((w - 14 - hw, y0 + (TBAR_H - f_sm.height) / 2), c_muted, (0, 0), f_sm, hl);
	}
}

draw_chart(img: ref Image, w, h: int)
{
	cy0 := HERO_H + TBAR_H;
	cy1 := h - STAT_H;
	if(cy1 - cy0 < 80)
		return;

	pad_l := 18;
	pad_r := 76;	# room for Y-axis price labels
	pad_t := 22;
	pad_b := 30;	# room for X-axis date labels
	r_plot = Rect((pad_l, cy0 + pad_t), (w - pad_r, cy1 - pad_b));
	if(r_plot.dx() < 60 || r_plot.dy() < 40)
		return;

	if(chart == nil || len chart.pts < 2){
		msg := "Loading chart...";
		if(!loading)
			msg = "No chart data available. Press R to retry.";
		mw := f_ui.width(msg);
		img.text((r_plot.min.x + (r_plot.dx() - mw) / 2, r_plot.min.y + r_plot.dy() / 2),
			c_muted, (0, 0), f_ui, msg);
		return;
	}

	pts := chart.pts;
	n := len pts;
	base := period_baseline(chart);

	# Min / Max with small vertical padding
	pmin := pts[0].close;
	pmax := pts[0].close;
	for(i := 1; i < n; i++){
		v := pts[i].close;
		if(v < pmin) pmin = v;
		if(v > pmax) pmax = v;
	}
	if(chart.range_idx == 0 && base > 0.0){
		if(base < pmin) pmin = base;
		if(base > pmax) pmax = base;
	}
	span := pmax - pmin;
	if(span < 0.01) span = 1.0;
	ymin := pmin - span * 0.08;
	ymax := pmax + span * 0.08;
	yspan := ymax - ymin;

	# Up or down color for the whole period
	is_up := (pts[n - 1].close >= base);
	line_c := c_green;
	fill_c := c_greenfil;
	if(!is_up){
		line_c = c_red;
		fill_c = c_redfil;
	}

	pw := r_plot.dx();
	ph := r_plot.dy();

	# Horizontal gridlines & Y-axis labels (5 ticks)
	nticks := 5;
	for(t := 0; t <= nticks; t++){
		gy := r_plot.min.y + (ph * t) / nticks;
		img.draw(Rect((r_plot.min.x, gy), (r_plot.max.x, gy + 1)), c_grid, nil, (0, 0));
		val := ymax - (yspan * real t) / real nticks;
		ylbl := sys->sprint("$%.2f", val);
		img.text((r_plot.max.x + 8, gy - f_sm.height / 2), c_muted, (0, 0), f_sm, ylbl);
	}

	# Compute screen points
	spts := array[n] of Point;
	for(i = 0; i < n; i++){
		sx := r_plot.min.x + (i * (pw - 1)) / (n - 1);
		sy := r_plot.max.y - int (real (ph - 1) * ((pts[i].close - ymin) / yspan));
		if(sy < r_plot.min.y) sy = r_plot.min.y;
		if(sy > r_plot.max.y) sy = r_plot.max.y;
		spts[i] = Point(sx, sy);
	}

	# Soft area fill under the curve (trapezoidal vertical strips)
	for(i = 0; i < n - 1; i++){
		x0 := spts[i].x;
		y0 := spts[i].y;
		x1 := spts[i + 1].x;
		y1 := spts[i + 1].y;
		dx := x1 - x0;
		if(dx <= 0){
			img.draw(Rect((x0, y0), (x0 + 1, r_plot.max.y)), fill_c, nil, (0, 0));
			continue;
		}
		for(xx := x0; xx <= x1; xx++){
			yy := y0 + ((y1 - y0) * (xx - x0)) / dx;
			if(yy < r_plot.max.y)
				img.draw(Rect((xx, yy), (xx + 1, r_plot.max.y)), fill_c, nil, (0, 0));
		}
	}

	# Re-draw faint gridlines on top of fill for crisp readability
	for(t = 0; t <= nticks; t++){
		gy := r_plot.min.y + (ph * t) / nticks;
		img.draw(Rect((r_plot.min.x, gy), (r_plot.max.x, gy + 1)), c_grid, nil, (0, 0));
	}

	# Dashed reference baseline (previous close for 1D, start price for longer)
	if(base >= ymin && base <= ymax){
		by := r_plot.max.y - int (real (ph - 1) * ((base - ymin) / yspan));
		for(dx := r_plot.min.x; dx < r_plot.max.x; dx += 10){
			x2 := dx + 5;
			if(x2 > r_plot.max.x) x2 = r_plot.max.x;
			img.draw(Rect((dx, by), (x2, by + 1)), c_cross, nil, (0, 0));
		}
	}

	# Crisp 2px price polyline
	for(i = 0; i < n - 1; i++)
		img.line(spts[i], spts[i + 1], Draw->Enddisc, Draw->Enddisc, 1, line_c, (0, 0));

	# Plot border bottom/left
	img.draw(Rect((r_plot.min.x, r_plot.max.y), (r_plot.max.x, r_plot.max.y + 1)), c_border, nil, (0, 0));

	# X-axis labels (up to 6 evenly spaced)
	nxl := 6;
	if(pw < 480) nxl = 4;
	last_x := -999;
	for(k := 0; k < nxl; k++){
		pi := (k * (n - 1)) / (nxl - 1);
		xlbl := fmt_ts(pts[pi].ts, chart.gmtoff, chart.range_idx);
		lw := f_sm.width(xlbl);
		lx := spts[pi].x - lw / 2;
		if(lx < r_plot.min.x) lx = r_plot.min.x;
		if(lx + lw > r_plot.max.x) lx = r_plot.max.x - lw;
		if(lx > last_x + 12){
			img.text((lx, r_plot.max.y + 8), c_muted, (0, 0), f_sm, xlbl);
			last_x = lx + lw;
		}
	}

	# Hover crosshair + floating tooltip
	if(hover_idx >= 0 && hover_idx < n){
		hp := spts[hover_idx];
		img.draw(Rect((hp.x, r_plot.min.y), (hp.x + 1, r_plot.max.y)), c_cross, nil, (0, 0));
		img.fillellipse(hp, 5, 5, line_c, (0, 0));
		img.fillellipse(hp, 2, 2, c_bg, (0, 0));

		pt := pts[hover_idx];
		t1 := fmt_ts_full(pt.ts, chart.gmtoff, chart.range_idx);
		t2 := sys->sprint("$%.2f", pt.close);
		if(pt.vol > big 0)
			t2 += "  Vol " + fmt_vol(pt.vol);
		tw1 := f_sm.width(t1);
		tw2 := f_uibd.width(t2);
		tip_w := tw1;
		if(tw2 > tip_w) tip_w = tw2;
		tip_w += 20;
		tip_h := 44;
		tx := hp.x + 12;
		if(tx + tip_w > r_plot.max.x)
			tx = hp.x - 12 - tip_w;
		if(tx < r_plot.min.x)
			tx = r_plot.min.x;
		ty := hp.y - tip_h - 8;
		if(ty < r_plot.min.y)
			ty = hp.y + 12;
		if(ty + tip_h > r_plot.max.y)
			ty = r_plot.max.y - tip_h;

		tr := Rect((tx, ty), (tx + tip_w, ty + tip_h));
		img.draw(tr, c_tipbg, nil, (0, 0));
		img.text((tx + 10, ty + 6), c_grid, (0, 0), f_sm, t1);
		img.text((tx + 10, ty + 22), c_bg, (0, 0), f_uibd, t2);
	}
}

draw_statusbar(img: ref Image, w, h: int)
{
	y0 := h - STAT_H;
	img.draw(Rect((0, y0), (w, h)), c_barbg, nil, (0, 0));
	img.draw(Rect((0, y0), (w, y0 + 1)), c_border, nil, (0, 0));

	ty := y0 + (STAT_H - f_sm.height) / 2;
	img.text((12, ty), c_muted, (0, 0), f_sm, status_msg);
	hint := "1-8: Timeframe   R: Refresh   Q: Quit";
	hw := f_sm.width(hint);
	if(12 + f_sm.width(status_msg) + 20 + hw < w)
		img.text((w - 12 - hw, ty), c_muted, (0, 0), f_sm, hint);
}

# --- 9P / Styx Filesystem (/mnt/vt) ---

render_vt_file(q: int): string
{
	if(chart == nil){
		if(q == QPRICE) return "0.00\n";
		if(q == QSUMMARY) return "symbol\tVT\nstatus\tloading\n";
		if(q == QRATES) return format_rates_tsv(fxrates);
		return "";
	}
	base := period_baseline(chart);
	chg := chart.price - base;
	pct := 0.0;
	if(base > 0.0) pct = (chg / base) * 100.0;
	case q {
	QPRICE =>
		return sys->sprint("%.2f\n", chart.price);
	QSUMMARY =>
		out := "symbol\tVT\n";
		out += "name\tVanguard Total World Stock ETF\n";
		out += "currency\tUSD\n";
		out += sys->sprint("price\t%.2f\n", chart.price);
		out += sys->sprint("prev_close\t%.2f\n", chart.prev_close);
		out += sys->sprint("change\t%.2f\n", chg);
		out += sys->sprint("change_pct\t%.2f\n", pct);
		out += sys->sprint("range\t%s\n", RANGES[chart.range_idx].label);
		out += sys->sprint("high52\t%.2f\n", chart.high52);
		out += sys->sprint("low52\t%.2f\n", chart.low52);
		out += sys->sprint("volume\t%bd\n", chart.day_vol);
		return out;
	QHISTORY =>
		out := "# timestamp\tclose\tvolume\n";
		for(i := 0; i < len chart.pts; i++)
			out += sys->sprint("%d\t%.2f\t%bd\n", chart.pts[i].ts, chart.pts[i].close, chart.pts[i].vol);
		return out;
	QRATES =>
		return format_rates_tsv(fxrates);
	* =>
		return "";
	}
}

mk_vt_dir(q: int): ref Sys->Dir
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
	d.name = VT_FS_NAMES[q];
	d.qid = Sys->Qid(big q, 0, Sys->QTFILE);
	d.uid = "inferno";
	d.gid = "inferno";
	if(q == QCTL) d.mode = 8r666;
	else d.mode = 8r444;
	if(q != QCTL && q != QEVENT)
		d.length = big len array of byte render_vt_file(q);
	return d;
}

handle_nav(nav: ref Navop)
{
	pick m := nav {
	Stat =>
		q := int m.path;
		if(q >= QROOT && q <= QEVENT)
			m.reply <-= (mk_vt_dir(q), nil);
		else
			m.reply <-= (nil, Styxservers->Enotfound);
	Walk =>
		if(int m.path != QROOT){
			m.reply <-= (nil, Styxservers->Enotdir);
			return;
		}
		if(m.name == ".."){
			m.reply <-= (mk_vt_dir(QROOT), nil);
			return;
		}
		for(q := QPRICE; q <= QEVENT; q++){
			if(VT_FS_NAMES[q] == m.name){
				m.reply <-= (mk_vt_dir(q), nil);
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
			q := QPRICE + m.offset + i;
			if(q > QEVENT) break;
			m.reply <-= (mk_vt_dir(q), nil);
		}
		m.reply <-= (nil, nil);
	}
}

styx_loop(tchan: chan of ref Tmsg, srv: ref Styxserver, reqc: chan of ref FsReq)
{
	while((gm := <-tchan) != nil){
		pick m := gm {
		Readerror =>
			return;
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
				reqc <-= ref FsReq(c.path, m.offset, m.count, nil, 0, m, nil, nil);
				continue;
			}
			rc := chan of (array of byte, string);
			reqc <-= ref FsReq(c.path, m.offset, m.count, nil, 0, nil, rc, nil);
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
			reqc <-= ref FsReq(c.path, m.offset, len m.data, m.data, 1, nil, nil, wc);
			(nw, werr) := <-wc;
			if(werr != nil) srv.reply(ref Rmsg.Error(m.tag, werr));
			else srv.reply(ref Rmsg.Write(m.tag, nw));
		* =>
			srv.default(gm);
		}
	}
}

emit_event(srv: ref Styxserver, line: string)
{
	if(srv == nil) return;
	if(evwaiters != nil){
		data := array of byte line;
		for(l := evwaiters; l != nil; l = tl l){
			m := hd l;
			d := data;
			if(len d > m.count) d = d[0:m.count];
			srv.reply(ref Rmsg.Read(m.tag, d));
		}
		evwaiters = nil;
		return;
	}
	if(len evqueue < 32)
		evqueue = line :: evqueue;
}

handle_fsreq(srv: ref Styxserver, req: ref FsReq): int
{
	q := int req.qpath;
	if(!req.iswrite){
		if(q == QEVENT && req.evmsg != nil){
			if(evqueue != nil){
				ev := hd evqueue; evqueue = tl evqueue;
				d := array of byte ev;
				if(len d > req.evmsg.count) d = d[0:req.evmsg.count];
				srv.reply(ref Rmsg.Read(req.evmsg.tag, d));
			} else {
				evwaiters = req.evmsg :: evwaiters;
			}
			return 0;
		}
		if(q >= QPRICE && q <= QRATES){
			req.rreply <-= (array of byte render_vt_file(q), nil);
			return 0;
		}
		req.rreply <-= (nil, Styxservers->Eperm);
		return 0;
	}
	if(q != QCTL){
		req.wreply <-= (0, Styxservers->Eperm);
		return 0;
	}
	(nf, fl) := sys->tokenize(string req.data, " \t\r\n");
	if(nf == 0){
		req.wreply <-= (len req.data, nil);
		return 0;
	}
	op := hd fl;
	fl = tl fl;
	changed := 0;
	case op {
	"refresh" =>
		start_fetch(cur_range);
		changed = 1;
	"range" =>
		if(fl == nil){
			req.wreply <-= (0, "usage: range 1D|1M|3M|1Y|2Y|5Y|10Y|All");
			return 0;
		}
		arg := hd fl;
		found := -1;
		for(i := 0; i < len RANGES; i++){
			if(RANGES[i].label == arg || RANGES[i].yrange == arg){
				found = i;
				break;
			}
		}
		if(found < 0){
			req.wreply <-= (0, "unknown range: " + arg);
			return 0;
		}
		start_fetch(found);
		changed = 1;
	* =>
		req.wreply <-= (0, "unknown ctl command: " + op);
		return 0;
	}
	req.wreply <-= (len req.data, nil);
	return changed;
}

mount_vtfs(fd: ref Sys->FD, mountpt: string)
{
	if(sys->mount(fd, nil, mountpt, Sys->MREPL, nil) < 0)
		sys->fprint(sys->fildes(2), "wm/vtstock: mount %s failed: %r\n", mountpt);
}

listen_vtfs(navc: chan of ref Navop, reqc: chan of ref FsReq)
{
	ok := -1;
	c: Sys->Connection;
	bound := "";
	for(port := 19910; port < 19920; port++){
		addr := sys->sprint("tcp!127.0.0.1!%d", port);
		(ok, c) = sys->announce(addr);
		if(ok >= 0){
			bound = addr;
			break;
		}
	}
	if(ok < 0){
		if(vt_listen_donec != nil) vt_listen_donec <-= 1;
		return;
	}
	vt_bound_addr = bound;
	afd := sys->create(VT_ADDR_FILE, Sys->OWRITE, 8r600);
	if(afd != nil)
		sys->fprint(afd, "%s\n", bound);
	vt_listen_cfd = c.cfd;
	for(;;){
		(lok, nc) := sys->listen(c);
		if(lok < 0 || vt_closing){
			if(vt_listen_donec != nil) vt_listen_donec <-= 1;
			return;
		}
		dfd := sys->open(nc.dir + "/data", Sys->ORDWR);
		if(dfd == nil)
			continue;
		if(vt_closing){
			if(nc.cfd != nil) sys->fprint(nc.cfd, "hangup");
			dfd = nil;
			if(vt_listen_donec != nil) vt_listen_donec <-= 1;
			return;
		}
		if(nc.cfd != nil)
			vt_tcp_cfds = nc.cfd :: vt_tcp_cfds;
		(tchan, srv) := Styxserver.new(dfd, Navigator.new(navc), big QROOT);
		dfd = nil;
		spawn styx_loop(tchan, srv, reqc);
	}
}

shutdown_vtfs(mountpt: string)
{
	vt_closing = 1;
	sys->remove(VT_ADDR_FILE);
	if(vt_bound_addr != ""){
		sys->dial(vt_bound_addr, nil);
		if(vt_listen_donec != nil)
			<-vt_listen_donec;
		vt_bound_addr = "";
	}
	if(vt_listen_cfd != nil){
		sys->fprint(vt_listen_cfd, "hangup");
		vt_listen_cfd = nil;
	}
	for(l := vt_tcp_cfds; l != nil; l = tl l){
		cfd := hd l;
		if(cfd != nil) sys->fprint(cfd, "hangup");
	}
	vt_tcp_cfds = nil;
	sys->unmount(nil, mountpt);
}

start_vtfs(mountpt: string): (ref Styxserver, chan of ref Navop, chan of ref FsReq)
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
	(tchan, srv) := Styxserver.new(fds[0], Navigator.new(navc), big QROOT);
	fds[0] = nil;
	spawn styx_loop(tchan, srv, reqc);
	spawn mount_vtfs(fds[1], mountpt);
	vt_listen_donec = chan of int;
	spawn listen_vtfs(navc, reqc);
	return (srv, navc, reqc);
}

# --- Self-Test (-t) ---

run_selftest()
{
	if(len RANGES != 11){
		sys->fprint(sys->fildes(2), "FAIL: expected 11 ranges\n");
		raise "fail:test";
	}
	u0 := range_url(0);
	u7 := range_url(7);
	if(u0 == "" || u7 == ""){
		sys->fprint(sys->fildes(2), "FAIL: empty URL\n");
		raise "fail:test";
	}
	fv := fmt_vol(big 2481623);
	if(fv != "2.48M"){
		sys->fprint(sys->fildes(2), "FAIL: fmt_vol expected 2.48M, got %s\n", fv);
		raise "fail:test";
	}
	sys->print("wm/vt: self-test passed (%d ranges: 1D..All, vol=%s)\n", len RANGES, fv);
}
