implement WmProperty;

#
# wm/property — Configurable Property Valuation Tracker with 9P/Styx Filesystem
#
# Loads properties from /usr/inferno/lib/properties.tsv (falling back to
# /lib/finance/properties.tsv.example). Supports any number and type of
# properties (home, rental, commercial, land) with QV / Homes.co.nz / OneRoof AVMs.
#
# Calculation Model:
#   blended_avm   = 0.40 * qv_est + 0.35 * homes_est + 0.25 * oneroof_est
#   realistic_est = round(blended_avm * (1.0 + adj_pct) + adj_fixed)
#   spread        = max((max_avm - min_avm) / 2, realistic_est * 0.035)
#   range_low     = realistic_est - spread
#   range_high    = realistic_est + spread
#
# 9P/Styx Filesystem mounted at /mnt/property and loopback TCP 19940..19949 (/tmp/property.addr):
#   /mnt/property/total     Combined realistic estimate (NZD)
#   /mnt/property/summary   Portfolio + by-type + per-property key-value summary
#   /mnt/property/<key>     Detailed key-value metrics for each configured property
#   /mnt/property/history   Longitudinal TSV history for all properties
#   /mnt/property/ctl       Write: refresh | adj <key> <pct> <fixed> | reset <key>
#   /mnt/property/event     Blocking stream emitting "update\n"
#

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Font, Image, Point, Rect, Pointer: import draw;
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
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
include "httpget.m";
	httpget: Httpget;
include "wmclient.m";
	wmclient: Wmclient;
	Window: import wmclient;
include "keyboard.m";

WmProperty: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

MOUNT_PT:         con "/mnt/property";
ADDR_FILE:        con "/tmp/property.addr";
CFG_PATH:         con "/usr/inferno/lib/properties.tsv";
EXAMPLE_CFG_PATH: con "/lib/finance/properties.tsv.example";
HIST_PATH:        con "/usr/inferno/lib/property_history.tsv";
ADJ_PATH:         con "/usr/inferno/lib/property_adj.tsv";

# Layout constants
HERO_H: con 68;
CARD_H: con 226;
STAT_H: con 28;

# Palette (Neutral Modern Light)
C_BG:       con int 16rffffffff;
C_BARBG:    con int 16rf4f4f5ff;
C_HEROBG:   con int 16rf8fafcff;
C_BORDER:   con int 16rd4d4d8ff;
C_GRID:     con int 16re4e4e7ff;
C_INK:      con int 16r09090bff;
C_BODY:     con int 16r27272aff;
C_MUTED:    con int 16r71717aff;
C_BLUE:     con int 16r2563ebff;
C_BLUEBG:   con int 16rdbeafeff;
C_GREEN:    con int 16r16a34aff;
C_GREENBG:  con int 16rdcfce7ff;
C_BANDFIL:  con int 16re0f2feff;
C_AMBER:    con int 16rd97706ff;
C_AMBERBG:  con int 16rfef3c7ff;
C_RED:      con int 16rdc2626ff;
C_TEAL:     con int 16r0d9488ff;
C_PURPLE:   con int 16r7c3aedff;
C_CROSS:    con int 16r94a3b8ff;
C_TIPBG:    con int 16r18181bff;

# 9P Qid paths (QPROP_BASE + i maps dynamically to props[i].cfg.key)
QROOT, QTOTAL, QSUMMARY, QHISTORY, QCTL, QEVENT: con iota;
QPROP_BASE: con 10;
PROP_STATIC_NAMES := array[] of {
	"", "total", "summary", "history", "ctl", "event",
};

PropConfig: adt {
	key: string;
	ptype: string;
	role: string;
	address: string;
	qv_id: string;
	qv_url: string;
	homes_url: string;
	oneroof_url: string;
	cv: real;
	cv_detail: string;
	base_qv: real;
	base_homes: real;
	base_oneroof: real;
};

PropState: adt {
	cfg: PropConfig;
	date: string;
	qv_est: real;
	homes_est: real;
	oneroof_est: real;
	blended_avm: real;
	adj_pct: real;		# e.g. -0.03 for -3%
	adj_fixed: real;	# e.g. -10000.0
	realistic_est: real;
	range_low: real;
	range_high: real;
	status: string;		# "live", "partial", "cached", "baseline"
};

HistRow: adt {
	date: string;
	key: string;
	qv_est: real;
	homes_est: real;
	oneroof_est: real;
	blended_avm: real;
	realistic_est: real;
	range_low: real;
	range_high: real;
	status: string;
};

FetchResult: adt {
	date: string;
	qv: array of real;
	homes: array of real;
	oneroof: array of real;
	timeline: list of ref HistRow;
};

RangeSpec: adt {
	label: string;
	years: int;		# 0 = All
};

RANGES := array[] of {
	RangeSpec("1Y",  1),
	RangeSpec("2Y",  2),
	RangeSpec("5Y",  5),
	RangeSpec("10Y", 10),
	RangeSpec("20Y", 20),
	RangeSpec("All", 0),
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

PROPS_CFG: array of PropConfig;
using_example_cfg := 0;

# Graphics resources
display: ref Display;
f_ui, f_uibd, f_sm, f_smbd, f_big, f_price: ref Font;
c_bg, c_barbg, c_herobg, c_border, c_grid: ref Image;
c_ink, c_body, c_muted, c_blue, c_bluebg: ref Image;
c_green, c_greenbg, c_bandfil, c_amber, c_amberbg, c_red, c_teal, c_purple: ref Image;
c_cross, c_tipbg: ref Image;

bufimg: ref Image;
bufw := 0;
bufh := 0;

# App state
props: array of ref PropState;
history: array of ref HistRow;
sel_prop := 0;
cur_range := 5;		# default All (full 20Y+ history)
hover_idx := -1;
fetching := 0;
status_msg := "9P: /mnt/property";
tmp_counter := 0;

# Channels
fetchreqc: chan of int;
fetchresc: chan of ref FetchResult;
tickc: chan of int;

# Modal adjustment dialog
dlg_open := 0;
dlg_focus := 0;		# 0=adj_pct (%), 1=adj_fixed (NZD)
dlg_fields: array of string;

# Hit rects
r_btn_adj, r_btn_ref: Rect;
r_cards: array of Rect;
r_ranges: array of Rect;
r_plot: Rect;
r_dlg_box, r_dlg_save, r_dlg_cancel, r_dlg_reset: Rect;
r_dlg_inputs: array of Rect;

# 9P/Styx state
propsrv: ref Styxserver;
evwaiters: list of ref Tmsg.Read;
evqueue: list of string;
fs_closing := 0;
bound_addr := "";
listen_donec: chan of int;
listen_cfd: ref Sys->FD;
tcp_cfds: list of ref Sys->FD;

init(ctxt: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
	daytime = load Daytime Daytime->PATH;
	httpget = load Httpget Httpget->PATH;
	if(bufio == nil || daytime == nil || httpget == nil){
		sys->fprint(sys->fildes(2), "wm/property: cannot load bufio/daytime/httpget\n");
		raise "fail:load";
	}
	httpget->init();

	init_props_state();

	if(argv != nil && tl argv != nil && hd tl argv == "-t"){
		run_selftest();
		return;
	}

	# Rule 1: Isolate process group & namespace
	sys->pctl(Sys->NEWPGRP | Sys->FORKNS, nil);

	# Rule 4: Start isolated curl fetch_daemon BEFORE wmclient/styx FDs
	fetchreqc = chan of int;
	fetchresc = chan of ref FetchResult;
	fready := chan of int;
	spawn fetch_daemon(fready);
	<-fready;

	draw = load Draw Draw->PATH;
	wmclient = load Wmclient Wmclient->PATH;
	if(draw == nil || wmclient == nil){
		sys->fprint(sys->fildes(2), "wm/property: cannot load draw/wmclient\n");
		raise "fail:load";
	}
	wmclient->init();
	if(ctxt == nil)
		ctxt = wmclient->makedrawcontext();
	if(ctxt == nil){
		sys->fprint(sys->fildes(2), "wm/property: no draw context\n");
		raise "fail:nodraw";
	}
	display = ctxt.display;
	init_resources();

	# Rule 5: Load local persisted history & adjustments immediately
	load_adjustments(ADJ_PATH);
	load_or_seed_history(HIST_PATH);
	recompute_all();

	win := wmclient->window(ctxt, "NZ Property Tracker — /mnt/property", Wmclient->Appl);
	sz := win.displayr.size();
	ww := 920;
	wh := 660;
	if(ww > sz.x - 40) ww = sz.x - 40;
	if(wh > sz.y - 60) wh = sz.y - 60;
	if(ww < 700) ww = 700;
	if(wh < 480) wh = 480;
	win.reshape(((0, 0), (ww, wh)));
	win.onscreen("place");
	win.startinput("kbd" :: "ptr" :: nil);

	r_cards = array[len props] of Rect;
	r_ranges = array[len RANGES] of Rect;
	r_dlg_inputs = array[2] of Rect;
	dlg_fields = array[2] of string;

	# Draw first frame immediately before async fetch
	status_msg = "9P: /mnt/property  |  Fetching live QV, Homes.co.nz & OneRoof estimates...";
	redraw(win);

	(srv, navc, reqc) := start_propfs(MOUNT_PT);
	propsrv = srv;

	# Trigger initial async fetch + periodic 6-hour refresh ticker
	trigger_fetch();
	tickc = chan of int;
	spawn periodic_ticker(tickc);

	prev_b := 0;
	for(;;) alt {
	ctl := <-win.ctl or
	ctl = <-win.ctxt.ctl =>
		if(ctl == "exit"){
			shutdown_propfs(MOUNT_PT);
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

	res := <-fetchresc =>
		apply_fetch_result(srv, res);
		redraw(win);

	<-tickc =>
		trigger_fetch();
		redraw(win);

	p := <-win.ctxt.ptr =>
		if(win.pointer(*p))
			continue;
		# Rule 6: Guard win.image == nil
		if(win.image == nil)
			continue;
		lx := p.xy.x - win.image.r.min.x;
		ly := p.xy.y - win.image.r.min.y;
		b := p.buttons;
		if((b & 1) && !(prev_b & 1)){
			handle_click(win, srv, lx, ly);
		} else if(b == 0 && !dlg_open){
			update_hover(win, lx, ly);
		}
		prev_b = b;

	c := <-win.ctxt.kbd =>
		handle_key(win, srv, c);
	}
}

tolower_str(s: string): string
{
	out := "";
	for(i := 0; i < len s; i++){
		c := s[i];
		if(c >= 'A' && c <= 'Z') c += 'a' - 'A';
		out[len out] = c;
	}
	return out;
}

load_props_cfg_file(path: string): array of PropConfig
{
	bio := bufio->open(path, Bufio->OREAD);
	if(bio == nil) return nil;
	acc: list of PropConfig;
	while((line := bio.gets('\n')) != nil){
		ln := trim_str(line);
		if(len ln == 0 || ln[0] == '#') continue;
		f := split_tabs(ln);
		if(len f < 4) continue;
		key := trim_str(f[0]);
		ptype := tolower_str(trim_str(f[1]));
		role := trim_str(f[2]);
		addr := trim_str(f[3]);
		qvid := ""; if(len f > 4) qvid = trim_str(f[4]);
		qvurl := ""; if(len f > 5) qvurl = trim_str(f[5]);
		hmurl := ""; if(len f > 6) hmurl = trim_str(f[6]);
		orurl := ""; if(len f > 7) orurl = trim_str(f[7]);
		cv := 0.0; if(len f > 8) cv = real trim_str(f[8]);
		cvd := ""; if(len f > 9) cvd = trim_str(f[9]);
		bqv := 0.0; if(len f > 10) bqv = real trim_str(f[10]);
		bhm := 0.0; if(len f > 11) bhm = real trim_str(f[11]);
		bor := 0.0; if(len f > 12) bor = real trim_str(f[12]);
		if(len key > 0)
			acc = PropConfig(key, ptype, role, addr, qvid, qvurl, hmurl, orurl, cv, cvd, bqv, bhm, bor) :: acc;
	}
	bio.close();
	n := len acc;
	if(n == 0) return nil;
	arr := array[n] of PropConfig;
	for(i := n - 1; i >= 0; i--){
		arr[i] = hd acc;
		acc = tl acc;
	}
	return arr;
}

split_tabs(s: string): array of string
{
	parts: list of string;
	start := 0;
	for(i := 0; i <= len s; i++){
		if(i == len s || s[i] == '\t'){
			parts = s[start:i] :: parts;
			start = i + 1;
		}
	}
	n := len parts;
	arr := array[n] of string;
	for(i = n - 1; i >= 0; i--){
		arr[i] = hd parts;
		parts = tl parts;
	}
	return arr;
}

init_props_state()
{
	using_example_cfg = 0;
	PROPS_CFG = load_props_cfg_file(CFG_PATH);
	if(PROPS_CFG == nil || len PROPS_CFG == 0){
		PROPS_CFG = load_props_cfg_file(EXAMPLE_CFG_PATH);
		using_example_cfg = 1;
	}
	if(PROPS_CFG == nil || len PROPS_CFG == 0){
		PROPS_CFG = array[] of {
			PropConfig("home", "home", "Home", "Configure /usr/inferno/lib/properties.tsv", "", "", "", "", 0.0, "", 0.0, 0.0, 0.0)
		};
		using_example_cfg = 1;
	}
	n := len PROPS_CFG;
	props = array[n] of ref PropState;
	for(i := 0; i < n; i++){
		c := PROPS_CFG[i];
		props[i] = ref PropState(c, "2026-12-01", c.base_qv, c.base_homes, c.base_oneroof,
			0.0, 0.0, 0.0, 0.0, 0.0, 0.0, "baseline");
		recompute_prop(props[i]);
	}
	if(sel_prop >= n) sel_prop = 0;
	history = array[0] of ref HistRow;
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
	c_border  = display.color(C_BORDER);
	c_grid    = display.color(C_GRID);
	c_ink     = display.color(C_INK);
	c_body    = display.color(C_BODY);
	c_muted   = display.color(C_MUTED);
	c_blue    = display.color(C_BLUE);
	c_bluebg  = display.color(C_BLUEBG);
	c_green   = display.color(C_GREEN);
	c_greenbg = display.color(C_GREENBG);
	c_bandfil = display.color(C_BANDFIL);
	c_amber   = display.color(C_AMBER);
	c_amberbg = display.color(C_AMBERBG);
	c_red     = display.color(C_RED);
	c_teal    = display.color(C_TEAL);
	c_purple  = display.color(C_PURPLE);
	c_cross   = display.color(C_CROSS);
	c_tipbg   = display.color(C_TIPBG);
}

load_font(path: string): ref Font
{
	f := Font.open(display, path);
	if(f != nil) return f;
	f = Font.open(display, "/fonts/vera/vera/vera.14.font");
	if(f != nil) return f;
	return Font.open(display, "*default*");
}

# --- Valuation Calculation Model ---

fabs(x: real): real
{
	if(x < 0.0) return -x;
	return x;
}

fmax(a, b: real): real
{
	if(a > b) return a;
	return b;
}

rround(x: real): real
{
	return real (big x);
}

recompute_prop(p: ref PropState)
{
	q := p.qv_est;
	h := p.homes_est;
	o := p.oneroof_est;
	if(q > 0.0 && h > 0.0 && o > 0.0)
		p.blended_avm = 0.40 * q + 0.35 * h + 0.25 * o;
	else if(q > 0.0 && h > 0.0)
		p.blended_avm = 0.50 * q + 0.50 * h;
	else if(q > 0.0 && o > 0.0)
		p.blended_avm = 0.55 * q + 0.45 * o;
	else if(h > 0.0 && o > 0.0)
		p.blended_avm = 0.55 * h + 0.45 * o;
	else if(q > 0.0)
		p.blended_avm = q;
	else if(h > 0.0)
		p.blended_avm = h;
	else if(o > 0.0)
		p.blended_avm = o;
	else
		p.blended_avm = p.cfg.cv;

	p.realistic_est = rround(p.blended_avm * (1.0 + p.adj_pct) + p.adj_fixed);
	if(p.realistic_est < 0.0)
		p.realistic_est = 0.0;

	pmin := 0.0; pmax := 0.0;
	vals := array[] of { q, h, o };
	for(i := 0; i < len vals; i++){
		if(vals[i] > 0.0){
			if(pmin == 0.0 || vals[i] < pmin) pmin = vals[i];
			if(vals[i] > pmax) pmax = vals[i];
		}
	}
	portal_half := 0.0;
	if(pmin > 0.0 && pmax > pmin)
		portal_half = (pmax - pmin) / 2.0;
	spread := fmax(portal_half, p.realistic_est * 0.035);
	p.range_low = rround(p.realistic_est - spread);
	p.range_high = rround(p.realistic_est + spread);
	if(p.range_low < 0.0) p.range_low = 0.0;
}

recompute_all()
{
	for(i := 0; i < len props; i++)
		recompute_prop(props[i]);
}

total_realistic(): real
{
	t := 0.0;
	for(i := 0; i < len props; i++)
		t += props[i].realistic_est;
	return t;
}

total_cv(): real
{
	t := 0.0;
	for(i := 0; i < len props; i++)
		t += props[i].cfg.cv;
	return t;
}

# --- Formatting & Parsing Helpers ---

today_ymd(): string
{
	tm := daytime->local(daytime->now());
	return sys->sprint("%04d-%02d-%02d", tm.year + 1900, tm.mon + 1, tm.mday);
}

trim_str(s: string): string
{
	a := 0; b := len s;
	while(a < b && (s[a] == ' ' || s[a] == '\t' || s[a] == '\r' || s[a] == '\n')) a++;
	while(b > a && (s[b-1] == ' ' || s[b-1] == '\t' || s[b-1] == '\r' || s[b-1] == '\n')) b--;
	return s[a:b];
}

fmt_nzd(v: real): string
{
	neg := 0;
	if(v < 0.0){ neg = 1; v = -v; }
	s := sys->sprint("%bd", big v);
	n := len s;
	out := "";
	for(i := 0; i < n; i++){
		if(i > 0 && (n - i) % 3 == 0) out[len out] = ',';
		out[len out] = s[i];
	}
	if(neg) return "-NZ$" + out;
	return "NZ$" + out;
}

fmt_short(v: real): string
{
	if(v >= 1000000.0)
		return sys->sprint("$%.2fM", v / 1000000.0);
	if(v >= 1000.0)
		return sys->sprint("$%.0fK", v / 1000.0);
	return sys->sprint("$%.0f", v);
}

find_substr(s, pat: string, start: int): int
{
	ns := len s;
	np := len pat;
	if(np == 0 || start + np > ns)
		return -1;
	for(i := start; i <= ns - np; i++){
		ok := 1;
		for(j := 0; j < np; j++){
			if(s[i + j] != pat[j]){
				ok = 0;
				break;
			}
		}
		if(ok) return i;
	}
	return -1;
}

# Extract "QV: $870,000" from QV HTML
parse_qv_html(html: string): real
{
	pos := find_substr(html, "QV: $", 0);
	if(pos < 0)
		pos = find_substr(html, "QV:$", 0);
	if(pos < 0)
		return 0.0;
	i := pos;
	while(i < len html && html[i] != '$')
		i++;
	if(i >= len html)
		return 0.0;
	i++;
	digits := "";
	while(i < len html){
		c := html[i];
		if(c >= '0' && c <= '9')
			digits[len digits] = c;
		else if(c == ',')
			;
		else
			break;
		i++;
	}
	if(len digits < 5)
		return 0.0;
	v := real digits;
	if(v < 50000.0 || v > 20000000.0)
		return 0.0;
	return v;
}

# Extract "display_price":null,"price":985000 (or "price":405000) from Homes.co.nz HTML
parse_homes_html(html: string): real
{
	pos := find_substr(html, "\"display_price\":", 0);
	if(pos >= 0)
		pos = find_substr(html, "\"price\":", pos);
	else
		pos = find_substr(html, "\"price\":", 0);
	if(pos < 0)
		return 0.0;
	i := pos + 8;
	while(i < len html && (html[i] == ' ' || html[i] == '"'))
		i++;
	digits := "";
	while(i < len html){
		c := html[i];
		if(c >= '0' && c <= '9')
			digits[len digits] = c;
		else
			break;
		i++;
	}
	if(len digits < 5)
		return 0.0;
	v := real digits;
	if(v < 50000.0 || v > 20000000.0)
		return 0.0;
	return v;
}

# Extract OneRoof AVM: \"avm\":\"$$860,000\" or "avm":"$860,000" (skips short RSC refs like "$48")
parse_oneroof_html(html: string): real
{
	start := 0;
	n := len html;
	while(start < n){
		pos := find_substr(html, "avm\\\":\\\"", start);
		step := 8;
		if(pos < 0){
			pos = find_substr(html, "\"avm\":\"", start);
			step = 7;
		}
		if(pos < 0)
			break;
		i := pos + step;
		while(i < n && html[i] == '$')
			i++;
		digits := "";
		while(i < n){
			c := html[i];
			if(c >= '0' && c <= '9')
				digits[len digits] = c;
			else if(c == ',')
				;
			else
				break;
			i++;
		}
		if(len digits >= 5){
			v := real digits;
			if(v >= 50000.0 && v <= 20000000.0)
				return v;
		}
		start = pos + step;
	}
	return 0.0;
}

# --- Persistence (TSV in /usr/inferno/lib/) ---

save_adjustments(path: string)
{
	fd := sys->create(path, Sys->OWRITE, 8r600);
	if(fd == nil) return;
	out := "# key\tadj_pct\tadj_fixed\n";
	for(i := 0; i < len props; i++)
		out += sys->sprint("%s\t%.4f\t%.0f\n", props[i].cfg.key, props[i].adj_pct, props[i].adj_fixed);
	b := array of byte out;
	sys->write(fd, b, len b);
}

load_adjustments(path: string)
{
	ib := bufio->open(path, Bufio->OREAD);
	if(ib == nil) return;
	while((line := ib.gets('\n')) != nil){
		line = trim_str(line);
		if(line == "" || line[0] == '#') continue;
		(nf, fl) := sys->tokenize(line, "\t ");
		if(nf < 3) continue;
		k := hd fl;
		ap := real hd tl fl;
		af := real hd tl tl fl;
		for(i := 0; i < len props; i++){
			if(props[i].cfg.key == k){
				props[i].adj_pct = ap;
				props[i].adj_fixed = af;
			}
		}
	}
	ib.close();
}

serialize_history(): string
{
	out := "# date\tkey\tqv_est\thomes_est\toneroof_est\tblended_avm\trealistic_est\trange_low\trange_high\tstatus\n";
	for(i := 0; i < len history; i++){
		h := history[i];
		out += sys->sprint("%s\t%s\t%.0f\t%.0f\t%.0f\t%.0f\t%.0f\t%.0f\t%.0f\t%s\n",
			h.date, h.key, h.qv_est, h.homes_est, h.oneroof_est, h.blended_avm,
			h.realistic_est, h.range_low, h.range_high, h.status);
	}
	return out;
}

save_history(path: string)
{
	fd := sys->create(path, Sys->OWRITE, 8r600);
	if(fd == nil) return;
	b := array of byte serialize_history();
	sys->write(fd, b, len b);
}

upsert_history(row: ref HistRow)
{
	for(i := 0; i < len history; i++){
		if(history[i].date == row.date && history[i].key == row.key){
			history[i] = row;
			return;
		}
	}
	n := len history;
	nh := array[n + 1] of ref HistRow;
	if(n > 0) nh[0:] = history;
	nh[n] = row;
	history = nh;
	# Sort by date then key
	for(i = 0; i < len history; i++){
		for(j := i + 1; j < len history; j++){
			if(history[j].date < history[i].date ||
			   (history[j].date == history[i].date && history[j].key < history[i].key)){
				tmp := history[i]; history[i] = history[j]; history[j] = tmp;
			}
		}
	}
}

load_or_seed_history(path: string)
{
	ib := bufio->open(path, Bufio->OREAD);
	if(ib != nil){
		acc: list of ref HistRow;
		while((line := ib.gets('\n')) != nil){
			line = trim_str(line);
			if(line == "" || line[0] == '#') continue;
			(nf, fl) := sys->tokenize(line, "\t ");
			if(nf < 9) continue;
			fa := array[nf] of string;
			for(i := 0; i < nf; i++){ fa[i] = hd fl; fl = tl fl; }
			if(nf >= 10){
				if(fa[9] == "baseline") continue;
				acc = ref HistRow(fa[0], fa[1], real fa[2], real fa[3], real fa[4],
					real fa[5], real fa[6], real fa[7], real fa[8], fa[9]) :: acc;
			} else {
				if(fa[8] == "baseline") continue;
				acc = ref HistRow(fa[0], fa[1], real fa[2], real fa[3], 0.0,
					real fa[4], real fa[5], real fa[6], real fa[7], fa[8]) :: acc;
			}
		}
		ib.close();
		n := len acc;
		if(n > 0){
			history = array[n] of ref HistRow;
			for(i := n - 1; i >= 0; i--){
				history[i] = hd acc;
				acc = tl acc;
			}
			# Populate latest state per property from live/cached AVM history (skip historical cv/sale rows)
			for(i = 0; i < len history; i++){
				h := history[i];
				if(h.status == "cv" || h.status == "sale")
					continue;
				for(k := 0; k < len props; k++){
					if(props[k].cfg.key == h.key){
						props[k].date = h.date;
						props[k].qv_est = h.qv_est;
						props[k].homes_est = h.homes_est;
						if(h.oneroof_est > 0.0)
							props[k].oneroof_est = h.oneroof_est;
						props[k].status = "cached";
					}
				}
			}
			return;
		}
	}
	# Keep in-memory fallback until the first live fetch records a real datapoint
	for(i := 0; i < len props; i++)
		recompute_prop(props[i]);
}

# --- Isolated Background Portal Fetcher (Rule 4) ---

periodic_ticker(tc: chan of int)
{
	for(;;){
		# Refresh every 6 hours (6 * 3600 * 1000 ms)
		sys->sleep(6 * 3600 * 1000);
		tc <-= 1;
	}
}

trigger_fetch()
{
	if(fetching || fetchreqc == nil)
		return;
	fetching = 1;
	status_msg = "9P: /mnt/property  |  Fetching live QV & Homes.co.nz estimates...";
	fetchreqc <-= 1;
}

fetch_daemon(ready: chan of int)
{
	sys->pctl(Sys->FORKFD | Sys->FORKNS, nil);
	ready <-= 1;
	for(;;){
		<-fetchreqc;
		do_portal_fetch();
	}
}

parse_homes_pid(html: string): string
{
	pat := "\"property_id\":\"";
	pos := find_substr(html, pat, 0);
	if(pos < 0)
		return "";
	s := pos + len pat;
	if(s + 36 > len html)
		return "";
	pid := html[s:s + 36];
	# Verify UUID-like shape (8-4-4-4-12)
	if(pid[8] != '-' || pid[13] != '-' || pid[18] != '-' || pid[23] != '-')
		return "";
	return pid;
}

parse_json_str_after(s, key: string, start, lim: int): string
{
	p := find_substr(s, key, start);
	if(p < 0 || p >= lim)
		return "";
	i := p + len key;
	while(i < lim && (s[i] == ' ' || s[i] == ':' || s[i] == '\t'))
		i++;
	if(i >= lim || s[i] != '"')
		return "";
	i++;
	j := i;
	while(j < lim && s[j] != '"')
		j++;
	return s[i:j];
}

parse_json_num_after(s, key: string, start, lim: int): real
{
	p := find_substr(s, key, start);
	if(p < 0 || p >= lim)
		return 0.0;
	i := p + len key;
	while(i < lim && (s[i] == ' ' || s[i] == ':' || s[i] == '\t'))
		i++;
	j := i;
	while(j < lim && ((s[j] >= '0' && s[j] <= '9') || s[j] == '.'))
		j++;
	if(j <= i)
		return 0.0;
	return real s[i:j];
}

parse_homes_timeline(jtxt, prop_key: string): list of ref HistRow
{
	out: list of ref HistRow;
	if(jtxt == "")
		return nil;
	pos := 0;
	n := len jtxt;
	while(pos < n){
		kp := find_substr(jtxt, "\"key\":\"", pos);
		if(kp < 0)
			break;
		nxt := find_substr(jtxt, "\"source\":", kp + 7);
		if(nxt < 0) nxt = n;

		evkey := parse_json_str_after(jtxt, "\"key\"", kp, nxt);
		dt := parse_json_str_after(jtxt, "\"date\"", kp, nxt);
		if(len dt >= 10)
			dt = dt[0:10];
		if(len dt == 10 && dt[4] == '-' && dt[7] == '-'){
			if(evkey == "valuation"){
				cv := parse_json_num_after(jtxt, "\"capital_value\"", kp, nxt);
				if(cv >= 50000.0 && cv <= 20000000.0)
					out = ref HistRow(dt, prop_key, 0.0, 0.0, 0.0, cv, cv, cv, cv, "cv") :: out;
			} else if(evkey == "property_sale"){
				pr := parse_json_num_after(jtxt, "\"price\"", kp, nxt);
				if(pr >= 50000.0 && pr <= 20000000.0)
					out = ref HistRow(dt, prop_key, 0.0, 0.0, 0.0, pr, pr, pr, pr, "sale") :: out;
			}
		}
		pos = nxt;
	}
	return out;
}

do_portal_fetch()
{
	n := len PROPS_CFG;
	qv := array[n] of { * => 0.0 };
	hm := array[n] of { * => 0.0 };
	orv := array[n] of { * => 0.0 };
	tl_all: list of ref HistRow;
	for(i := 0; i < n; i++){
		if(len PROPS_CFG[i].qv_url > 0){
			qhtml := fetch_url_text(PROPS_CFG[i].qv_url);
			if(qhtml != "") qv[i] = parse_qv_html(qhtml);
			qhtml = nil;
		}
		if(len PROPS_CFG[i].homes_url > 0){
			hhtml := fetch_url_text(PROPS_CFG[i].homes_url);
			if(hhtml != ""){
				hm[i] = parse_homes_html(hhtml);
				pid := parse_homes_pid(hhtml);
				hhtml = nil;
				if(pid != ""){
					tljson := fetch_url_text("https://gateway.homes.co.nz/property/" + pid + "/timeline");
					evs := parse_homes_timeline(tljson, PROPS_CFG[i].key);
					tljson = nil;
					for(; evs != nil; evs = tl evs)
						tl_all = hd evs :: tl_all;
				}
			}
		}
		if(len PROPS_CFG[i].oneroof_url > 0){
			ohtml := fetch_url_text(PROPS_CFG[i].oneroof_url);
			if(ohtml != "") orv[i] = parse_oneroof_html(ohtml);
			ohtml = nil;
		}
	}
	fetchresc <-= ref FetchResult(today_ymd(), qv, hm, orv, tl_all);
}

fetch_url_text(url: string): string
{
	(resp, err) := httpget->get(url, nil, 1500000);
	if(err != nil || resp == nil || resp.code < 200 || resp.code >= 300)
		return "";
	return string resp.body;
}

apply_fetch_result(srv: ref Styxserver, res: ref FetchResult)
{
	fetching = 0;
	live_cnt := 0;
	for(i := 0; i < len props && i < len res.qv; i++){
		p := props[i];
		got_q := (res.qv[i] > 0.0);
		got_h := (res.homes[i] > 0.0);
		got_o := (res.oneroof[i] > 0.0);
		if(got_q) p.qv_est = res.qv[i];
		if(got_h) p.homes_est = res.homes[i];
		if(got_o) p.oneroof_est = res.oneroof[i];
		if(got_q && got_h && got_o){
			p.status = "live";
			p.date = res.date;
			live_cnt++;
		} else if(got_q || got_h || got_o){
			p.status = "partial";
			p.date = res.date;
			live_cnt++;
		} else {
			p.status = "cached";
		}
		recompute_prop(p);
		if(got_q || got_h || got_o){
			upsert_history(ref HistRow(p.date, p.cfg.key, p.qv_est, p.homes_est, p.oneroof_est,
				p.blended_avm, p.realistic_est, p.range_low, p.range_high, p.status));
		}
	}
	# Merge historical Homes.co.nz CV/Sale timeline rows (without overwriting live AVM rows)
	tl_added := 0;
	for(tlst := res.timeline; tlst != nil; tlst = tl tlst){
		hr := hd tlst;
		has_live := 0;
		for(hi := 0; hi < len history; hi++){
			if(history[hi].date == hr.date && history[hi].key == hr.key &&
			   history[hi].status != "cv" && history[hi].status != "sale"){
				has_live = 1;
				break;
			}
		}
		if(!has_live){
			upsert_history(hr);
			tl_added++;
		}
	}
	if(live_cnt > 0 || tl_added > 0){
		save_history(HIST_PATH);
		parts := "";
		for(i = 0; i < len props; i++){
			if(i > 0) parts += ", ";
			parts += props[i].cfg.role + " " + fmt_short(props[i].realistic_est);
		}
		status_msg = sys->sprint("9P: /mnt/property  |  Updated %s (%s)", res.date, parts);
		emit_event(srv, "update\n");
	} else if(using_example_cfg){
		status_msg = "Example config — copy /lib/finance/properties.tsv.example to /usr/inferno/lib/properties.tsv";
	} else {
		status_msg = "9P: /mnt/property  |  Portals unreachable (using cached history)";
	}
}

# --- 9P / Styx Filesystem (/mnt/property + TCP 19940..19949) ---

render_prop_kv(p: ref PropState): string
{
	out := sys->sprint("key\t%s\n", p.cfg.key);
	out += sys->sprint("role\t%s\n", p.cfg.role);
	out += sys->sprint("address\t%s\n", p.cfg.address);
	out += sys->sprint("date\t%s\n", p.date);
	out += sys->sprint("status\t%s\n", p.status);
	out += sys->sprint("council_cv\t%.0f\n", p.cfg.cv);
	out += sys->sprint("qv_est\t%.0f\n", p.qv_est);
	out += sys->sprint("homes_est\t%.0f\n", p.homes_est);
	out += sys->sprint("oneroof_est\t%.0f\n", p.oneroof_est);
	out += sys->sprint("blended_avm\t%.0f\n", p.blended_avm);
	out += sys->sprint("adj_pct\t%.4f\n", p.adj_pct);
	out += sys->sprint("adj_fixed\t%.0f\n", p.adj_fixed);
	out += sys->sprint("realistic_est\t%.0f\n", p.realistic_est);
	out += sys->sprint("range_low\t%.0f\n", p.range_low);
	out += sys->sprint("range_high\t%.0f\n", p.range_high);
	return out;
}

render_file(q: int): string
{
	if(q >= QPROP_BASE && q < QPROP_BASE + len props)
		return render_prop_kv(props[q - QPROP_BASE]);
	case q {
	QTOTAL =>
		return sys->sprint("%.0f\n", total_realistic());
	QSUMMARY =>
		out := sys->sprint("total_realistic\t%.0f\n", total_realistic());
		out += sys->sprint("total_cv\t%.0f\n", total_cv());
		h_est := 0.0; h_lo := 0.0; h_hi := 0.0; h_st := "none";
		r_est := 0.0; r_lo := 0.0; r_hi := 0.0; r_st := "none";
		for(i := 0; i < len props; i++){
			p := props[i];
			if(p.cfg.ptype == "home"){
				h_est += p.realistic_est; h_lo += p.range_low; h_hi += p.range_high; h_st = p.status;
			}else if(p.cfg.ptype == "rental"){
				r_est += p.realistic_est; r_lo += p.range_low; r_hi += p.range_high; r_st = p.status;
			}
		}
		out += sys->sprint("home_realistic\t%.0f\n", h_est);
		out += sys->sprint("home_range_low\t%.0f\n", h_lo);
		out += sys->sprint("home_range_high\t%.0f\n", h_hi);
		out += sys->sprint("home_status\t%s\n", h_st);
		out += sys->sprint("rental_realistic\t%.0f\n", r_est);
		out += sys->sprint("rental_range_low\t%.0f\n", r_lo);
		out += sys->sprint("rental_range_high\t%.0f\n", r_hi);
		out += sys->sprint("rental_status\t%s\n", r_st);
		for(i = 0; i < len props; i++)
			out += sys->sprint("%s_realistic\t%.0f\n", props[i].cfg.key, props[i].realistic_est);
		return out;
	QHISTORY =>
		return serialize_history();
	* =>
		return "";
	}
}

mk_dir(q: int): ref Sys->Dir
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
	if(q >= QPROP_BASE && q < QPROP_BASE + len props)
		d.name = props[q - QPROP_BASE].cfg.key;
	else
		d.name = PROP_STATIC_NAMES[q];
	d.qid = Sys->Qid(big q, 0, Sys->QTFILE);
	d.uid = "inferno";
	d.gid = "inferno";
	if(q == QCTL) d.mode = 8r666;
	else d.mode = 8r444;
	if(q != QCTL && q != QEVENT)
		d.length = big len array of byte render_file(q);
	return d;
}

handle_nav(nav: ref Navop)
{
	pick m := nav {
	Stat =>
		q := int m.path;
		if((q >= QROOT && q <= QEVENT) || (q >= QPROP_BASE && q < QPROP_BASE + len props))
			m.reply <-= (mk_dir(q), nil);
		else
			m.reply <-= (nil, Styxservers->Enotfound);
	Walk =>
		if(int m.path != QROOT){
			m.reply <-= (nil, Styxservers->Enotdir);
			return;
		}
		if(m.name == ".."){
			m.reply <-= (mk_dir(QROOT), nil);
			return;
		}
		for(q := QTOTAL; q <= QEVENT; q++){
			if(PROP_STATIC_NAMES[q] == m.name){
				m.reply <-= (mk_dir(q), nil);
				return;
			}
		}
		for(i := 0; i < len props; i++){
			if(props[i].cfg.key == m.name){
				m.reply <-= (mk_dir(QPROP_BASE + i), nil);
				return;
			}
		}
		m.reply <-= (nil, Styxservers->Enotfound);
	Readdir =>
		if(int m.path != QROOT){
			m.reply <-= (nil, Styxservers->Enotdir);
			return;
		}
		tot := (QEVENT - QTOTAL + 1) + len props;
		for(i := 0; i < m.count; i++){
			idx := m.offset + i;
			if(idx >= tot) break;
			if(idx < (QEVENT - QTOTAL + 1))
				m.reply <-= (mk_dir(QTOTAL + idx), nil);
			else
				m.reply <-= (mk_dir(QPROP_BASE + (idx - (QEVENT - QTOTAL + 1))), nil);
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
		if(q >= QTOTAL && q <= QHISTORY){
			req.rreply <-= (array of byte render_file(q), nil);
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
	fa := array[nf] of string;
	for(i := 0; i < nf; i++){ fa[i] = hd fl; fl = tl fl; }

	changed := 0;
	case fa[0] {
	"refresh" =>
		trigger_fetch();
		changed = 1;
	"adj" =>
		if(nf < 4){
			req.wreply <-= (0, "usage: adj <key> <adj_pct> <adj_fixed>");
			return 0;
		}
		pi := prop_idx_by_key(fa[1]);
		if(pi < 0){
			req.wreply <-= (0, "unknown property: " + fa[1]);
			return 0;
		}
		props[pi].adj_pct = real fa[2];
		props[pi].adj_fixed = real fa[3];
		recompute_prop(props[pi]);
		save_adjustments(ADJ_PATH);
		upsert_history(ref HistRow(props[pi].date, props[pi].cfg.key,
			props[pi].qv_est, props[pi].homes_est, props[pi].oneroof_est, props[pi].blended_avm,
			props[pi].realistic_est, props[pi].range_low, props[pi].range_high, props[pi].status));
		save_history(HIST_PATH);
		emit_event(srv, "update\n");
		changed = 1;
	"reset" =>
		if(nf < 2){
			req.wreply <-= (0, "usage: reset <key>");
			return 0;
		}
		pi := prop_idx_by_key(fa[1]);
		if(pi < 0){
			req.wreply <-= (0, "unknown property: " + fa[1]);
			return 0;
		}
		props[pi].adj_pct = 0.0;
		props[pi].adj_fixed = 0.0;
		recompute_prop(props[pi]);
		save_adjustments(ADJ_PATH);
		emit_event(srv, "update\n");
		changed = 1;
	* =>
		req.wreply <-= (0, "unknown ctl command: " + fa[0]);
		return 0;
	}
	req.wreply <-= (len req.data, nil);
	return changed;
}

prop_idx_by_key(k: string): int
{
	for(i := 0; i < len props; i++)
		if(props[i].cfg.key == k)
			return i;
	return -1;
}

mount_propfs(fd: ref Sys->FD, mountpt: string)
{
	if(sys->mount(fd, nil, mountpt, Sys->MREPL, nil) < 0)
		sys->fprint(sys->fildes(2), "wm/property: mount %s failed: %r\n", mountpt);
}

listen_propfs(navc: chan of ref Navop, reqc: chan of ref FsReq)
{
	ok := -1;
	c: Sys->Connection;
	addr := "";
	for(port := 19940; port < 19950; port++){
		a := sys->sprint("tcp!127.0.0.1!%d", port);
		(ok, c) = sys->announce(a);
		if(ok >= 0){
			addr = a;
			break;
		}
	}
	if(ok < 0){
		if(listen_donec != nil) listen_donec <-= 1;
		return;
	}
	bound_addr = addr;
	afd := sys->create(ADDR_FILE, Sys->OWRITE, 8r600);
	if(afd != nil)
		sys->fprint(afd, "%s\n", addr);
	listen_cfd = c.cfd;
	for(;;){
		(lok, nc) := sys->listen(c);
		if(lok < 0 || fs_closing){
			if(listen_donec != nil) listen_donec <-= 1;
			return;
		}
		dfd := sys->open(nc.dir + "/data", Sys->ORDWR);
		if(dfd == nil)
			continue;
		if(fs_closing){
			if(nc.cfd != nil) sys->fprint(nc.cfd, "hangup");
			dfd = nil;
			if(listen_donec != nil) listen_donec <-= 1;
			return;
		}
		if(nc.cfd != nil)
			tcp_cfds = nc.cfd :: tcp_cfds;
		(tchan, srv) := Styxserver.new(dfd, Navigator.new(navc), big QROOT);
		dfd = nil;
		spawn styx_loop(tchan, srv, reqc);
	}
}

start_propfs(mountpt: string): (ref Styxserver, chan of ref Navop, chan of ref FsReq)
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
	spawn mount_propfs(fds[1], mountpt);
	listen_donec = chan of int;
	spawn listen_propfs(navc, reqc);
	return (srv, navc, reqc);
}

# Rule 3: Self-dial shutdown to unblock sys->listen(c) cleanly
shutdown_propfs(mountpt: string)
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

# --- Modal Adjustment Dialog ---

open_adj_dlg()
{
	dlg_open = 1;
	dlg_focus = 0;
	p := props[sel_prop];
	dlg_fields[0] = sys->sprint("%.1f", p.adj_pct * 100.0);
	dlg_fields[1] = sys->sprint("%.0f", p.adj_fixed);
}

commit_adj_dlg(srv: ref Styxserver)
{
	p := props[sel_prop];
	p.adj_pct = (real trim_str(dlg_fields[0])) / 100.0;
	p.adj_fixed = real trim_str(dlg_fields[1]);
	recompute_prop(p);
	save_adjustments(ADJ_PATH);
	upsert_history(ref HistRow(p.date, p.cfg.key, p.qv_est, p.homes_est, p.oneroof_est,
		p.blended_avm, p.realistic_est, p.range_low, p.range_high, p.status));
	save_history(HIST_PATH);
	emit_event(srv, "update\n");
	dlg_open = 0;
}

# --- Input Handling ---

in_rect(x, y: int, r: Rect): int
{
	return x >= r.min.x && x < r.max.x && y >= r.min.y && y < r.max.y;
}

handle_click(win: ref Window, srv: ref Styxserver, lx, ly: int)
{
	if(dlg_open){
		if(in_rect(lx, ly, r_dlg_cancel) || !in_rect(lx, ly, r_dlg_box)){
			dlg_open = 0;
			redraw(win);
			return;
		}
		if(in_rect(lx, ly, r_dlg_save)){
			commit_adj_dlg(srv);
			redraw(win);
			return;
		}
		if(in_rect(lx, ly, r_dlg_reset)){
			dlg_fields[0] = "0.0";
			dlg_fields[1] = "0";
			redraw(win);
			return;
		}
		for(i := 0; i < 2; i++){
			if(in_rect(lx, ly, r_dlg_inputs[i])){
				dlg_focus = i;
				redraw(win);
				return;
			}
		}
		return;
	}

	if(in_rect(lx, ly, r_btn_ref)){
		trigger_fetch();
		redraw(win);
		return;
	}
	if(in_rect(lx, ly, r_btn_adj)){
		open_adj_dlg();
		redraw(win);
		return;
	}
	for(i := 0; i < len r_cards && i < len props; i++){
		if(in_rect(lx, ly, r_cards[i])){
			if(sel_prop != i){
				sel_prop = i;
				hover_idx = -1;
				redraw(win);
			}
			return;
		}
	}
	for(i = 0; i < len r_ranges && i < len RANGES; i++){
		if(in_rect(lx, ly, r_ranges[i])){
			cur_range = i;
			hover_idx = -1;
			redraw(win);
			return;
		}
	}
}

ymd_to_days(d: string): int
{
	if(len d < 10) return 0;
	y := int d[0:4];
	m := int d[5:7];
	day := int d[8:10];
	return y * 365 + (m - 1) * 30 + day;
}

prop_history(key: string): array of ref HistRow
{
	cnt := 0;
	for(i := 0; i < len history; i++)
		if(history[i].key == key) cnt++;
	all := array[cnt] of ref HistRow;
	k := 0;
	for(i = 0; i < len history; i++)
		if(history[i].key == key) all[k++] = history[i];
	if(cnt == 0 || cur_range < 0 || cur_range >= len RANGES || RANGES[cur_range].years <= 0)
		return all;

	yrs := RANGES[cur_range].years;
	ref_dt := today_ymd();
	if(len all > 0 && all[len all - 1].date > ref_dt)
		ref_dt = all[len all - 1].date;
	cut_yr := int ref_dt[0:4] - yrs;
	cutoff := sys->sprint("%04d%s", cut_yr, ref_dt[4:10]);

	fc := 0;
	for(i = 0; i < len all; i++)
		if(all[i].date >= cutoff) fc++;
	if(fc == 0)
		return all[len all - 1:len all];
	out := array[fc] of ref HistRow;
	k = 0;
	for(i = 0; i < len all; i++)
		if(all[i].date >= cutoff) out[k++] = all[i];
	return out;
}

update_hover(win: ref Window, lx, ly: int)
{
	ph := prop_history(props[sel_prop].cfg.key);
	n := len ph;
	nh := -1;
	if(n > 0 && in_rect(lx, ly, r_plot)){
		pw := r_plot.dx();
		if(n == 1){
			nh = 0;
		} else if(pw > 1){
			d0 := ymd_to_days(ph[0].date);
			d1 := ymd_to_days(ph[n - 1].date);
			best_dist := 999999;
			for(i := 0; i < n; i++){
				sx := r_plot.min.x + (i * (pw - 1)) / (n - 1);
				if(d1 > d0)
					sx = r_plot.min.x + ((ymd_to_days(ph[i].date) - d0) * (pw - 1)) / (d1 - d0);
				dist := lx - sx;
				if(dist < 0) dist = -dist;
				if(dist < best_dist){
					best_dist = dist;
					nh = i;
				}
			}
		}
	}
	if(nh != hover_idx){
		hover_idx = nh;
		redraw(win);
	}
}

handle_key(win: ref Window, srv: ref Styxserver, c: int)
{
	if(dlg_open){
		case c {
		Keyboard->Esc =>
			dlg_open = 0;
		'\n' or '\r' =>
			commit_adj_dlg(srv);
		'\t' or Keyboard->Down or Keyboard->Up =>
			dlg_focus = 1 - dlg_focus;
		'\b' or 127 =>
			s := dlg_fields[dlg_focus];
			if(len s > 0) dlg_fields[dlg_focus] = s[0:len s - 1];
		(Keyboard->APP | 'c') or 3 =>
			wmclient->snarfput(dlg_fields[dlg_focus]);
		(Keyboard->APP | 'x') or 24 =>
			wmclient->snarfput(dlg_fields[dlg_focus]);
			dlg_fields[dlg_focus] = "";
		(Keyboard->APP | 'v') or 22 =>
			sn := wmclient->snarfget();
			if(sn != nil){
				out := "";
				for(i := 0; i < len sn && len out < 12; i++){
					ch := sn[i];
					if(ch == '\n' || ch == '\r')
						break;
					if((ch >= '0' && ch <= '9') || ch == '.' || ch == '-')
						out[len out] = ch;
				}
				if(out != "")
					dlg_fields[dlg_focus] = out;
			}
		21 =>
			dlg_fields[dlg_focus] = "";
		* =>
			if((c >= '0' && c <= '9') || c == '.' || c == '-'){
				if(len dlg_fields[dlg_focus] < 12)
					dlg_fields[dlg_focus][len dlg_fields[dlg_focus]] = c;
			}
		}
		redraw(win);
		return;
	}

	case c {
	'q' or 'Q' or 17 =>
		shutdown_propfs(MOUNT_PT);
		win.wmctl("exit");
		exit;
	'r' or 'R' =>
		trigger_fetch();
		redraw(win);
	'e' or 'E' or 'a' or 'A' =>
		open_adj_dlg();
		redraw(win);
	'1' to '9' =>
		pi := c - '1';
		if(pi >= 0 && pi < len props){
			sel_prop = pi;
			hover_idx = -1;
			redraw(win);
		}
	Keyboard->Left =>
		if(cur_range > 0){ cur_range--; hover_idx = -1; redraw(win); }
	Keyboard->Right =>
		if(cur_range + 1 < len RANGES){ cur_range++; hover_idx = -1; redraw(win); }
	}
}

# --- Drawing ---

redraw(win: ref Window)
{
	if(win.image == nil) return;
	w := win.image.r.dx();
	h := win.image.r.dy();
	if(w < 200 || h < 200) return;

	if(bufimg == nil || bufw != w || bufh != h){
		bufimg = display.newimage(Rect((0, 0), (w, h)), win.image.chans, 0, Draw->White);
		bufw = w;
		bufh = h;
	}
	img := bufimg;
	img.draw(Rect((0, 0), (w, h)), c_bg, nil, (0, 0));

	draw_hero(img, w);
	draw_cards(img, w);
	draw_chart(img, w, h);
	draw_statusbar(img, w, h);
	if(dlg_open)
		draw_modal(img, w, h);

	win.image.draw(win.image.r, img, nil, (0, 0));
	display.image.flush(Draw->Flushnow);
}

draw_btn(img: ref Image, x, y: int, lbl: string, primary: int): Rect
{
	bw := f_uibd.width(lbl) + 20;
	bh := 28;
	r := Rect((x, y), (x + bw, y + bh));
	bg := c_bg; bdr := c_border; fg := c_ink;
	if(primary){ bg = c_bluebg; bdr = c_blue; fg = c_blue; }
	img.draw(r, bg, nil, (0, 0));
	img.border(r, 1, bdr, (0, 0));
	img.text((x + 10, y + (bh - f_uibd.height) / 2), fg, (0, 0), f_uibd, lbl);
	return r;
}

draw_hero(img: ref Image, w: int)
{
	img.draw(Rect((0, 0), (w, HERO_H)), c_herobg, nil, (0, 0));
	img.draw(Rect((0, HERO_H - 1), (w, HERO_H)), c_border, nil, (0, 0));

	rlbl := "Refresh";
	if(fetching) rlbl = "Fetching...";
	rw := f_uibd.width(rlbl) + 20;
	aw := f_uibd.width("Adjust") + 20;
	r_btn_ref = draw_btn(img, w - 14 - rw, 10, rlbl, fetching);
	r_btn_adj = draw_btn(img, r_btn_ref.min.x - 8 - aw, 10, "Adjust", 0);

	tot := total_realistic();
	cv := total_cv();
	tstr := fmt_nzd(tot);
	img.text((14, 8), c_ink, (0, 0), f_price, tstr);

	diff := tot - cv;
	sign := "+"; fg := c_green; bg := c_greenbg;
	if(diff < 0.0){ sign = ""; fg = c_red; bg = c_amberbg; }
	cstr := sys->sprint("%s%s vs CV (%s)", sign, fmt_nzd(diff), fmt_short(cv));
	tx := 14 + f_price.width(tstr) + 12;
	cw := f_smbd.width(cstr) + 14;
	if(tx + cw < r_btn_adj.min.x - 10){
		cr := Rect((tx, 13), (tx + cw, 35));
		img.draw(cr, bg, nil, (0, 0));
		img.border(cr, 1, fg, (0, 0));
		img.text((cr.min.x + 7, cr.min.y + (22 - f_smbd.height) / 2), fg, (0, 0), f_smbd, cstr);
	}

	sub := "";
	for(i := 0; i < len props; i++){
		if(i > 0) sub += "   |   ";
		sub += sys->sprint("%s (%s): %s", props[i].cfg.role, props[i].cfg.key, fmt_nzd(props[i].realistic_est));
	}
	img.text((14, 44), c_muted, (0, 0), f_ui, sub);
}

draw_cards(img: ref Image, w: int)
{
	n := len props;
	if(n == 0) return;
	if(len r_cards != n) r_cards = array[n] of Rect;
	y0 := HERO_H + 10;
	y1 := HERO_H + CARD_H - 6;
	pad := 12;
	gap := 12;
	cw := (w - pad * 2 - gap * (n - 1)) / n;
	if(cw < 180) cw = 180;
	for(i := 0; i < n; i++){
		x0 := pad + i * (cw + gap);
		x1 := x0 + cw;
		if(i == n - 1 && x1 < w - pad) x1 = w - pad;
		r_cards[i] = Rect((x0, y0), (x1, y1));
		draw_prop_card(img, r_cards[i], props[i], i == sel_prop);
	}
}

draw_prop_card(img: ref Image, r: Rect, p: ref PropState, active: int)
{
	bg := c_bg;
	bdr := c_border;
	bw := 1;
	if(active){
		bdr = c_blue;
		bw = 2;
	}
	img.draw(r, bg, nil, (0, 0));
	img.border(r, bw, bdr, (0, 0));

	# Role + status badge
	hdr := p.cfg.role + " (" + p.cfg.key + ")";
	img.text((r.min.x + 12, r.min.y + 8), c_ink, (0, 0), f_uibd, hdr);

	st_fg := c_amber; st_bg := c_amberbg;
	if(p.status == "live"){ st_fg = c_green; st_bg = c_greenbg; }
	sw := f_smbd.width(p.status) + 12;
	sr := Rect((r.max.x - 10 - sw, r.min.y + 7), (r.max.x - 10, r.min.y + 25));
	img.draw(sr, st_bg, nil, (0, 0));
	img.border(sr, 1, st_fg, (0, 0));
	img.text((sr.min.x + 6, sr.min.y + (18 - f_smbd.height) / 2), st_fg, (0, 0), f_smbd, p.status);

	# Address
	img.text((r.min.x + 12, r.min.y + 28), c_muted, (0, 0), f_sm, p.cfg.address);

	# Big Realistic Estimate + Range
	est_s := fmt_nzd(p.realistic_est);
	img.text((r.min.x + 12, r.min.y + 46), c_blue, (0, 0), f_big, est_s);
	rng_s := sys->sprint("Range: %s - %s", fmt_short(p.range_low), fmt_short(p.range_high));
	img.text((r.min.x + 12 + f_big.width(est_s) + 10, r.min.y + 50), c_muted, (0, 0), f_sm, rng_s);

	# Divider
	img.draw(Rect((r.min.x + 12, r.min.y + 74), (r.max.x - 12, r.min.y + 75)), c_grid, nil, (0, 0));

	# Portal & CV rows
	y := r.min.y + 82;
	row_kv(img, r, y,      "QV Estimate", fmt_nzd(p.qv_est), c_teal);
	row_kv(img, r, y + 19, "Homes.co.nz", fmt_nzd(p.homes_est), c_amber);
	row_kv(img, r, y + 38, "OneRoof AVM", fmt_nzd(p.oneroof_est), c_purple);
	row_kv(img, r, y + 57, "Blended AVM", fmt_nzd(p.blended_avm), c_ink);
	row_kv(img, r, y + 76, "Council CV",  fmt_nzd(p.cfg.cv) + "  " + p.cfg.cv_detail, c_muted);

	adj_s := format_adj(p.adj_pct, p.adj_fixed);
	row_kv(img, r, y + 96, "Adjustment", adj_s, c_body);
}

format_adj(apct, afix: real): string
{
	has_p := (fabs(apct) >= 0.0001);
	has_f := (fabs(afix) >= 0.5);
	if(!has_p && !has_f)
		return "None (E to adjust)";
	out := "";
	if(has_p){
		if(apct > 0.0) out += "+";
		out += sys->sprint("%.1f%%", apct * 100.0);
	}
	if(has_f){
		if(out != "") out += "  ";
		if(afix > 0.0) out += "+";
		out += fmt_nzd(afix);
	}
	return out;
}

row_kv(img: ref Image, r: Rect, y: int, k, v: string, vcol: ref Image)
{
	img.text((r.min.x + 12, y), c_muted, (0, 0), f_sm, k);
	vw := f_smbd.width(v);
	vx := r.max.x - 12 - vw;
	if(vx < r.min.x + 110) vx = r.min.x + 110;
	img.text((vx, y), vcol, (0, 0), f_smbd, v);
}

draw_chart(img: ref Image, w, h: int)
{
	cy0 := HERO_H + CARD_H;
	cy1 := h - STAT_H;
	if(cy1 - cy0 < 100) return;

	p := props[sel_prop];
	title := sys->sprint("Valuation History — %s", p.cfg.role);
	img.text((14, cy0 + 5), c_ink, (0, 0), f_uibd, title);

	# Range selector pills (1Y / 2Y / 5Y / 10Y / 20Y / All)
	rx := 14 + f_uibd.width(title) + 14;
	ry := cy0 + 2;
	for(ri := 0; ri < len RANGES; ri++){
		rlbl := RANGES[ri].label;
		rw := f_smbd.width(rlbl) + 14;
		rr := Rect((rx, ry), (rx + rw, ry + 22));
		r_ranges[ri] = rr;
		if(ri == cur_range){
			img.draw(rr, c_blue, nil, (0, 0));
			img.text((rx + 7, ry + (22 - f_smbd.height) / 2), c_bg, (0, 0), f_smbd, rlbl);
		} else {
			img.draw(rr, c_bg, nil, (0, 0));
			img.border(rr, 1, c_border, (0, 0));
			img.text((rx + 7, ry + (22 - f_sm.height) / 2), c_body, (0, 0), f_sm, rlbl);
		}
		rx += rw + 4;
	}

	# Legend on right if space permits
	lx := w - 340;
	if(lx > rx + 12){
		img.draw(Rect((lx, cy0 + 10), (lx + 10, cy0 + 13)), c_blue, nil, (0, 0));
		img.text((lx + 14, cy0 + 5), c_muted, (0, 0), f_sm, "Est");
		img.draw(Rect((lx + 46, cy0 + 10), (lx + 56, cy0 + 13)), c_green, nil, (0, 0));
		img.text((lx + 60, cy0 + 5), c_muted, (0, 0), f_sm, "Sale");
		img.draw(Rect((lx + 96, cy0 + 10), (lx + 106, cy0 + 13)), c_cross, nil, (0, 0));
		img.text((lx + 110, cy0 + 5), c_muted, (0, 0), f_sm, "CV");
		img.draw(Rect((lx + 138, cy0 + 10), (lx + 148, cy0 + 13)), c_teal, nil, (0, 0));
		img.text((lx + 152, cy0 + 5), c_muted, (0, 0), f_sm, "QV");
		img.draw(Rect((lx + 180, cy0 + 10), (lx + 190, cy0 + 13)), c_amber, nil, (0, 0));
		img.text((lx + 194, cy0 + 5), c_muted, (0, 0), f_sm, "Homes");
		img.draw(Rect((lx + 244, cy0 + 10), (lx + 254, cy0 + 13)), c_purple, nil, (0, 0));
		img.text((lx + 258, cy0 + 5), c_muted, (0, 0), f_sm, "OneRoof");
	}

	r_plot = Rect((16, cy0 + 30), (w - 82, cy1 - 26));
	if(r_plot.dx() < 80 || r_plot.dy() < 50) return;

	ph := prop_history(p.cfg.key);
	n := len ph;
	if(n == 0) return;

	ymin := ph[0].realistic_est;
	ymax := ph[0].realistic_est;
	if(p.cfg.cv > 0.0){
		if(p.cfg.cv < ymin) ymin = p.cfg.cv;
		if(p.cfg.cv > ymax) ymax = p.cfg.cv;
	}
	for(i := 0; i < n; i++){
		hr := ph[i];
		if(hr.range_low > 0.0 && hr.range_low < ymin) ymin = hr.range_low;
		if(hr.range_high > ymax) ymax = hr.range_high;
		if(hr.realistic_est > 0.0 && hr.realistic_est < ymin) ymin = hr.realistic_est;
		if(hr.realistic_est > ymax) ymax = hr.realistic_est;
		if(hr.qv_est > 0.0 && hr.qv_est < ymin) ymin = hr.qv_est;
		if(hr.qv_est > ymax) ymax = hr.qv_est;
		if(hr.homes_est > 0.0 && hr.homes_est < ymin) ymin = hr.homes_est;
		if(hr.homes_est > ymax) ymax = hr.homes_est;
		if(hr.oneroof_est > 0.0 && hr.oneroof_est < ymin) ymin = hr.oneroof_est;
		if(hr.oneroof_est > ymax) ymax = hr.oneroof_est;
	}
	span := ymax - ymin;
	if(span < 20000.0) span = 100000.0;
	ymin -= span * 0.12;
	ymax += span * 0.12;
	if(ymin < 0.0) ymin = 0.0;
	yspan := ymax - ymin;

	pw := r_plot.dx();
	plh := r_plot.dy();

	# Gridlines
	for(t := 0; t <= 4; t++){
		gy := r_plot.min.y + (plh * t) / 4;
		img.draw(Rect((r_plot.min.x, gy), (r_plot.max.x, gy + 1)), c_grid, nil, (0, 0));
		val := ymax - (yspan * real t) / 4.0;
		img.text((r_plot.max.x + 8, gy - f_sm.height / 2), c_muted, (0, 0), f_sm, fmt_short(val));
	}

	# Dashed current CV baseline
	cvy := val_to_y(p.cfg.cv, ymin, yspan);
	for(dx := r_plot.min.x; dx < r_plot.max.x; dx += 12){
		x2 := dx + 6; if(x2 > r_plot.max.x) x2 = r_plot.max.x;
		img.draw(Rect((dx, cvy), (x2, cvy + 1)), c_cross, nil, (0, 0));
	}
	img.text((r_plot.min.x + 6, cvy - f_sm.height - 1), c_muted, (0, 0), f_sm, "CV " + fmt_short(p.cfg.cv));

	# Time-proportional X coordinates
	d0 := ymd_to_days(ph[0].date);
	d1 := ymd_to_days(ph[n - 1].date);

	rpts := array[n] of Point;
	lpts := array[n] of Point;
	hpts := array[n] of Point;
	qpts := array[n] of Point;
	mpts := array[n] of Point;
	opts := array[n] of Point;
	for(i = 0; i < n; i++){
		sx := r_plot.min.x + pw / 2;
		if(n > 1){
			if(d1 > d0)
				sx = r_plot.min.x + ((ymd_to_days(ph[i].date) - d0) * (pw - 1)) / (d1 - d0);
			else
				sx = r_plot.min.x + (i * (pw - 1)) / (n - 1);
		}
		rpts[i] = Point(sx, val_to_y(ph[i].realistic_est, ymin, yspan));
		lpts[i] = Point(sx, val_to_y(ph[i].range_low, ymin, yspan));
		hpts[i] = Point(sx, val_to_y(ph[i].range_high, ymin, yspan));
		qpts[i] = Point(sx, val_to_y(ph[i].qv_est, ymin, yspan));
		mpts[i] = Point(sx, val_to_y(ph[i].homes_est, ymin, yspan));
		opts[i] = Point(sx, val_to_y(ph[i].oneroof_est, ymin, yspan));
	}

	# Confidence band fill (between AVM points only)
	for(i = 0; i < n - 1; i++){
		if(ph[i].status == "cv" || ph[i].status == "sale" || ph[i + 1].status == "cv" || ph[i + 1].status == "sale")
			continue;
		x0 := rpts[i].x; x1 := rpts[i + 1].x;
		spanx := x1 - x0;
		if(spanx <= 0) continue;
		for(xx := x0; xx <= x1; xx++){
			yt := hpts[i].y + ((hpts[i + 1].y - hpts[i].y) * (xx - x0)) / spanx;
			yb := lpts[i].y + ((lpts[i + 1].y - lpts[i].y) * (xx - x0)) / spanx;
			if(yb > yt)
				img.draw(Rect((xx, yt), (xx + 1, yb)), c_bandfil, nil, (0, 0));
		}
	}

	# Lines & dots
	for(i = 0; i < n - 1; i++){
		if(ph[i].qv_est > 0.0 && ph[i + 1].qv_est > 0.0)
			img.line(qpts[i], qpts[i + 1], Draw->Enddisc, Draw->Enddisc, 0, c_teal, (0, 0));
		if(ph[i].homes_est > 0.0 && ph[i + 1].homes_est > 0.0)
			img.line(mpts[i], mpts[i + 1], Draw->Enddisc, Draw->Enddisc, 0, c_amber, (0, 0));
		if(ph[i].oneroof_est > 0.0 && ph[i + 1].oneroof_est > 0.0)
			img.line(opts[i], opts[i + 1], Draw->Enddisc, Draw->Enddisc, 0, c_purple, (0, 0));
		img.line(rpts[i], rpts[i + 1], Draw->Enddisc, Draw->Enddisc, 1, c_blue, (0, 0));
	}
	for(i = 0; i < n; i++){
		if(ph[i].status == "sale"){
			img.fillellipse(rpts[i], 5, 5, c_green, (0, 0));
			img.fillellipse(rpts[i], 2, 2, c_bg, (0, 0));
		} else if(ph[i].status == "cv"){
			img.fillellipse(rpts[i], 4, 4, c_cross, (0, 0));
			img.fillellipse(rpts[i], 2, 2, c_bg, (0, 0));
		} else {
			if(n == 1)
				img.draw(Rect((rpts[i].x - 14, hpts[i].y), (rpts[i].x + 14, lpts[i].y)), c_bandfil, nil, (0, 0));
			if(ph[i].qv_est > 0.0)
				img.fillellipse(qpts[i], 3, 3, c_teal, (0, 0));
			if(ph[i].homes_est > 0.0)
				img.fillellipse(mpts[i], 3, 3, c_amber, (0, 0));
			if(ph[i].oneroof_est > 0.0)
				img.fillellipse(opts[i], 3, 3, c_purple, (0, 0));
			img.fillellipse(rpts[i], 4, 4, c_blue, (0, 0));
		}
	}

	img.draw(Rect((r_plot.min.x, r_plot.max.y), (r_plot.max.x, r_plot.max.y + 1)), c_border, nil, (0, 0));

	# X-axis dates
	nxl := 6;
	if(n < nxl) nxl = n;
	last_x := -999;
	for(k := 0; k < nxl; k++){
		pi := 0;
		if(nxl > 1) pi = (k * (n - 1)) / (nxl - 1);
		xlbl := ph[pi].date;
		lw := f_sm.width(xlbl);
		lx2 := rpts[pi].x - lw / 2;
		if(lx2 < r_plot.min.x) lx2 = r_plot.min.x;
		if(lx2 + lw > r_plot.max.x) lx2 = r_plot.max.x - lw;
		if(lx2 > last_x + 10){
			img.text((lx2, r_plot.max.y + 6), c_muted, (0, 0), f_sm, xlbl);
			last_x = lx2 + lw;
		}
	}

	# Hover tooltip
	if(hover_idx >= 0 && hover_idx < n){
		hp := rpts[hover_idx];
		hr := ph[hover_idx];
		img.draw(Rect((hp.x, r_plot.min.y), (hp.x + 1, r_plot.max.y)), c_cross, nil, (0, 0));
		l1 := "";
		l2 := "";
		if(hr.status == "sale"){
			l1 = sys->sprint("%s  —  Confirmed Sale %s", hr.date, fmt_nzd(hr.realistic_est));
			l2 = "Source: Homes.co.nz / Council Sales History";
		} else if(hr.status == "cv"){
			l1 = sys->sprint("%s  —  Council Valuation (CV) %s", hr.date, fmt_nzd(hr.realistic_est));
			l2 = "Source: Homes.co.nz / Council Rating Valuation";
		} else {
			l1 = sys->sprint("%s  —  Realistic %s (%s - %s)", hr.date,
				fmt_nzd(hr.realistic_est), fmt_short(hr.range_low), fmt_short(hr.range_high));
			l2 = sys->sprint("QV %s  |  Homes %s  |  OneRoof %s",
				fmt_short(hr.qv_est), fmt_short(hr.homes_est), fmt_short(hr.oneroof_est));
		}
		tw := f_smbd.width(l1);
		if(f_sm.width(l2) > tw) tw = f_sm.width(l2);
		tw += 20;
		th := 44;
		tx := hp.x + 12;
		if(tx + tw > r_plot.max.x) tx = hp.x - 12 - tw;
		if(tx < r_plot.min.x) tx = r_plot.min.x;
		ty := hp.y - th - 8;
		if(ty < r_plot.min.y) ty = hp.y + 12;
		if(ty + th > r_plot.max.y) ty = r_plot.max.y - th;
		img.draw(Rect((tx, ty), (tx + tw, ty + th)), c_tipbg, nil, (0, 0));
		img.text((tx + 10, ty + 6), c_bg, (0, 0), f_smbd, l1);
		img.text((tx + 10, ty + 23), c_grid, (0, 0), f_sm, l2);
	}
}

val_to_y(v, ymin, yspan: real): int
{
	plh := r_plot.dy();
	y := r_plot.max.y - int (real (plh - 1) * ((v - ymin) / yspan));
	if(y < r_plot.min.y) y = r_plot.min.y;
	if(y > r_plot.max.y) y = r_plot.max.y;
	return y;
}

draw_modal(img: ref Image, w, h: int)
{
	mw := 420; mh := 206;
	mx := (w - mw) / 2; my := (h - mh) / 2;
	r_dlg_box = Rect((mx, my), (mx + mw, my + mh));

	img.draw(Rect((mx + 4, my + 4), (mx + mw + 4, my + mh + 4)), c_border, nil, (0, 0));
	img.draw(r_dlg_box, c_bg, nil, (0, 0));
	img.border(r_dlg_box, 2, c_blue, (0, 0));

	p := props[sel_prop];
	img.draw(Rect((mx + 2, my + 2), (mx + mw - 2, my + 34)), c_blue, nil, (0, 0));
	img.text((mx + 12, my + 9), c_bg, (0, 0), f_uibd, "Condition & Market Adjustment — " + p.cfg.role);

	lbls := array[] of { "Adjustment (%)", "Fixed Adj (NZD)" };
	y := my + 48;
	for(i := 0; i < 2; i++){
		img.text((mx + 14, y + 6), c_body, (0, 0), f_ui, lbls[i]);
		ir := Rect((mx + 170, y), (mx + mw - 14, y + 28));
		r_dlg_inputs[i] = ir;
		bdr := c_border; bg := c_barbg;
		if(i == dlg_focus){ bdr = c_blue; bg = c_bg; }
		img.draw(ir, bg, nil, (0, 0));
		img.border(ir, 1, bdr, (0, 0));
		val := dlg_fields[i];
		if(i == dlg_focus) val += "_";
		img.text((ir.min.x + 8, ir.min.y + 6), c_ink, (0, 0), f_ui, val);
		y += 38;
	}

	# Live preview
	pv_pct := (real trim_str(dlg_fields[0])) / 100.0;
	pv_fix := real trim_str(dlg_fields[1]);
	pv_est := rround(p.blended_avm * (1.0 + pv_pct) + pv_fix);
	img.text((mx + 14, y + 4), c_blue, (0, 0), f_smbd,
		sys->sprint("Preview: %s (Blended %s)", fmt_nzd(pv_est), fmt_nzd(p.blended_avm)));

	by := my + mh - 38;
	sw := f_uibd.width("Save") + 24;
	cw := f_uibd.width("Cancel") + 20;
	r_dlg_save   = draw_btn(img, mx + mw - 14 - sw, by, "Save", 1);
	r_dlg_cancel = draw_btn(img, r_dlg_save.min.x - 8 - cw, by, "Cancel", 0);
	r_dlg_reset  = draw_btn(img, mx + 14, by, "Reset", 0);
}

draw_statusbar(img: ref Image, w, h: int)
{
	y0 := h - STAT_H;
	img.draw(Rect((0, y0), (w, h)), c_barbg, nil, (0, 0));
	img.draw(Rect((0, y0), (w, y0 + 1)), c_border, nil, (0, 0));

	ty := y0 + (STAT_H - f_sm.height) / 2;
	img.text((12, ty), c_muted, (0, 0), f_sm, status_msg);
	hint := "1/2: Property   E: Adjust   R: Refresh   Q: Quit";
	hw := f_sm.width(hint);
	if(12 + f_sm.width(status_msg) + 20 + hw < w)
		img.text((w - 12 - hw, ty), c_muted, (0, 0), f_sm, hint);
}

# --- Self-Test (-t) ---

run_selftest()
{
	# Test QV, Homes & OneRoof HTML parsers
	qv1 := parse_qv_html("<div class=\"t-copy_xxl\">QV: $870,000</div>");
	hm1 := parse_homes_html("{\"display_price\":null,\"price\":985000,\"date\":\"2006-06-06\"}");
	or1 := parse_oneroof_html("46:{\\\"avm\\\":\\\"$$860,000\\\",\\\"high\\\":\\\"$$960,000\\\"}");
	if(qv1 != 870000.0 || hm1 != 985000.0 || or1 != 860000.0){
		sys->fprint(sys->fildes(2), "FAIL: parsers qv=%.0f hm=%.0f or=%.0f\n", qv1, hm1, or1);
		raise "fail:test";
	}
	# Test 3-anchor calculation model (0.40 QV + 0.35 Homes + 0.25 OneRoof)
	p := props[0];
	p.qv_est = 870000.0; p.homes_est = 985000.0; p.oneroof_est = 860000.0;
	p.adj_pct = 0.0; p.adj_fixed = 0.0;
	recompute_prop(p);
	exp_blend := 0.40 * 870000.0 + 0.35 * 985000.0 + 0.25 * 860000.0;
	if(fabs(p.blended_avm - exp_blend) > 1.0){
		sys->fprint(sys->fildes(2), "FAIL: 3-anchor blend=%.0f exp=%.0f\n", p.blended_avm, exp_blend);
		raise "fail:test";
	}
	sys->print("wm/property: self-test passed (QV=%.0f, Homes=%.0f, OneRoof=%.0f, blended=%s)\n",
		qv1, hm1, or1, fmt_nzd(p.blended_avm));
}
