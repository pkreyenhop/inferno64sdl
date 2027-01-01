implement WmNetWorth;

#
# wm/networth — Graphical Net Worth Tracker with Plan 9 / 9P (Styx) Filesystem
#
# Components (all in NZD):
#   Investments & Liquid: Retirement 1, Retirement 2, Emergency Fund, Investments
#   (customizable via /usr/inferno/lib/networth_accounts.tsv)
#   Property:             Investment Property, Home
#
# Milestones (live ECB FX rates via /mnt/currency):
#   1M NZD, 1M AUD, 1M USD, 1M EUR, 2M NZD, 1M CHF, 1M GBP
#
# Plan 9 / 9P Filesystem mounted at /mnt/networth (and tcp!127.0.0.1!19920..19929 via /tmp/networth.addr):
#   /mnt/networth/total         Current total net worth (NZD)
#   /mnt/networth/summary       Full human/script-readable summary
#   /mnt/networth/components    TSV: component, amount_nzd, category, pct
#   /mnt/networth/distribution  TSV: investments vs property totals & percentages
#   /mnt/networth/milestones    TSV: 1M NZD/USD/EUR/GBP targets, progress %, status
#   /mnt/networth/rates         TSV: live FX rates (per 1 NZD)
#   /mnt/networth/history       TSV: full chronological history
#   /mnt/networth/ctl           Write: add, set, delete, refresh, save, reload
#   /mnt/networth/event         Blocking stream emitting "update\n" / "rates\n"
#
# Usage:
#   wm/networth        Launch GUI + mount /mnt/networth
#   wm/networth -t     Run CLI self-test (math, TSV round-trip, live 9P mount)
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
include "tk.m";
include "wmclient.m";
	wmclient: Wmclient;
	Window: import wmclient;
include "keyboard.m";

WmNetWorth: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

DATA_PATH:     con "/usr/inferno/lib/networth.tsv";
ACCT_PATH:     con "/usr/inferno/lib/networth_accounts.tsv";
DEF_ACCT_PATH: con "/lib/finance/networth_accounts.tsv.example";
FX_CACHE:      con "/usr/inferno/lib/fx_rates.tsv";
MOUNT_PT:      con "/mnt/networth";

# Layout constants
HERO_H: con 72;
MID_H:  con 236;
STAT_H: con 28;
NMILESTONES: con 7;
NCOMPS: con 8;
NDLG_FIELDS: con 9;

# Palette (Neutral Modern Light)
C_BG:       con int 16rffffffff;
C_BARBG:    con int 16rf4f4f5ff;
C_HEROBG:   con int 16rf8fafcff;
C_CARDBG:   con int 16rffffffff;
C_BORDER:   con int 16rd4d4d8ff;
C_GRID:     con int 16re4e4e7ff;
C_TRACK:    con int 16re4e4e7ff;
C_INK:      con int 16r09090bff;
C_BODY:     con int 16r27272aff;
C_MUTED:    con int 16r71717aff;
C_BLUE:     con int 16r2563ebff;
C_BLUEBG:   con int 16rdbeafeff;
C_GREEN:    con int 16r16a34aff;
C_GREENBG:  con int 16rdcfce7ff;
C_GREENFIL: con int 16recfdf5ff;
C_AMBER:    con int 16rd97706ff;
C_AMBERBG:  con int 16rfef3c7ff;
C_RED:      con int 16rdc2626ff;
C_REDBG:    con int 16rfee2e2ff;
C_PURPLE:   con int 16r7c3aedff;
C_TEAL:     con int 16r0d9488ff;
C_CROSS:    con int 16r94a3b8ff;
C_TIPBG:    con int 16r18181bff;

# 9P Qid paths
QROOT, QTOTAL, QSUMMARY, QCOMPONENTS, QDIST, QMILESTONES, QRATES, QHISTORY, QCTL, QEVENT: con iota;

FS_NAMES := array[] of {
	"", "total", "summary", "components", "distribution",
	"milestones", "rates", "history", "ctl", "event",
};

# Data models
Snapshot: adt {
	date: string;		# YYYY-MM-DD
	acct1: real;
	acct2: real;
	emergency: real;
	investments: real;
	savings: real;
	credit_card: real;
	inv_property: real;
	home: real;
};

FxRates: adt {
	aud: real;		# 1 NZD in AUD
	usd: real;		# 1 NZD in USD
	eur: real;		# 1 NZD in EUR
	gbp: real;		# 1 NZD in GBP
	chf: real;		# 1 NZD in CHF
	date: string;
	live: int;
};

FxSyncMsg: adt {
	fx: ref FxRates;
	fx_src: string;
	vt_price: string;
	prop_home: real;
	prop_rental: real;
	prop_ok: int;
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

COMP_LABELS := array[] of {
	"Retirement 1",
	"Retirement 2",
	"Emergency Fund",
	"Investments",
	"Savings Account",
	"Credit Card",
	"Investment Property",
	"Home",
};

COMP_KEYS := array[] of {
	"retirement_1",
	"retirement_2",
	"emergency",
	"investments",
	"savings",
	"credit_card",
	"inv_property",
	"home",
};

# Graphics resources
display: ref Display;
f_ui, f_uibd, f_sm, f_smbd, f_big, f_price: ref Font;
c_bg, c_barbg, c_herobg, c_cardbg, c_border, c_grid, c_track: ref Image;
c_ink, c_body, c_muted, c_blue, c_bluebg: ref Image;
c_green, c_greenbg, c_greenfil, c_amber, c_amberbg: ref Image;
c_red, c_redbg, c_purple, c_teal, c_cross, c_tipbg: ref Image;

bufimg: ref Image;
bufw := 0;
bufh := 0;

# App state
snaps: array of ref Snapshot;
rates: ref FxRates;
sel_idx := -1;		# selected snapshot index (-1 = latest)
hover_idx := -1;
vt_price_str := "";
status_msg := "Mounted /mnt/networth";
nwsrv: ref Styxserver;
fxsyncc: chan of ref FxSyncMsg;

# Modal dialog state (Add / Edit Entry)
dlg_open := 0;		# 0=closed, 1=add, 2=edit
dlg_edit_idx := -1;
dlg_focus := 0;		# 0=date, 1..6=components
dlg_sel_all := 0;	# 1 when full field value is selected for overwrite
dlg_fields: array of string;
dlg_err := "";

# Interactive hit rects
r_btn_add, r_btn_edit, r_btn_fx: Rect;
r_plot: Rect;
r_dlg_box, r_dlg_save, r_dlg_cancel, r_dlg_del: Rect;
r_dlg_inputs: array of Rect;

# 9P/Styx server state
evwaiters: list of ref Tmsg.Read;
evqueue: list of string;
fs_closing := 0;

init(ctxt: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
	daytime = load Daytime Daytime->PATH;
	if(bufio == nil || daytime == nil){
		sys->fprint(sys->fildes(2), "wm/networth: cannot load bufio/daytime\n");
		raise "fail:load";
	}

	rates = ref FxRates(0.90, 0.58, 0.53, 0.45, 0.50, "default", 0);
	snaps = array[0] of ref Snapshot;
	load_accounts_cfg();

	if(argv != nil && tl argv != nil && hd tl argv == "-t"){
		run_selftest();
		return;
	}

	sys->pctl(Sys->NEWPGRP | Sys->FORKNS, nil);

	draw = load Draw Draw->PATH;
	wmclient = load Wmclient Wmclient->PATH;
	if(draw == nil || wmclient == nil){
		sys->fprint(sys->fildes(2), "wm/networth: cannot load draw/wmclient\n");
		raise "fail:load";
	}
	wmclient->init();
	if(ctxt == nil)
		ctxt = wmclient->makedrawcontext();
	if(ctxt == nil){
		sys->fprint(sys->fildes(2), "wm/networth: no draw context\n");
		raise "fail:nodraw";
	}
	display = ctxt.display;
	init_resources();

	load_or_seed_data();
	if(len snaps > 0)
		sel_idx = len snaps - 1;

	win := wmclient->window(ctxt, "Net Worth Tracker — /mnt/networth", Wmclient->Appl);
	sz := win.displayr.size();
	ww := 960;
	wh := 680;
	if(ww > sz.x - 40) ww = sz.x - 40;
	if(wh > sz.y - 60) wh = sz.y - 60;
	if(ww < 720) ww = 720;
	if(wh < 500) wh = 500;
	win.reshape(((0, 0), (ww, wh)));
	win.onscreen("place");
	win.startinput("kbd" :: "ptr" :: nil);

	dlg_fields = array[NDLG_FIELDS] of string;
	r_dlg_inputs = array[NDLG_FIELDS] of Rect;
	fxsyncc = chan of ref FxSyncMsg;

	# Load cached FX immediately (local disk, non-blocking) and draw first frame right away
	cached := parse_rates_file(FX_CACHE, 0);
	if(cached != nil){
		rates = cached;
		status_msg = sys->sprint("9P: /mnt/networth  |  FX cached (%s) — syncing /mnt/vt/rates...", rates.date);
	} else {
		status_msg = "9P: /mnt/networth  |  Syncing /mnt/vt/rates...";
	}
	redraw(win);

	(srv, navc, reqc) := start_nwfs(MOUNT_PT);
	nwsrv = srv;
	spawn sync_fx_worker(400);

	prev_b := 0;
	for(;;) alt {
	ctl := <-win.ctl or
	ctl = <-win.ctxt.ctl =>
		if(ctl == "exit"){
			shutdown_nwfs(MOUNT_PT);
			sys->sleep(50);
			win.wmctl(ctl);
			exit;
		}
		win.wmctl(ctl);
		redraw(win);

	nav := <-navc =>
		handle_nav(nav);

	req := <-reqc =>
		changed := handle_fsreq(srv, req);
		if(changed)
			redraw(win);

	fxm := <-fxsyncc =>
		apply_fx_sync(srv, fxm);
		redraw(win);

	p := <-win.ctxt.ptr =>
		if(win.pointer(*p))
			continue;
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

init_resources()
{
	f_ui    = load_font("/fonts/vera/vera/vera.14.font");
	f_uibd  = load_font("/fonts/vera/verabd/verabd.14.font");
	f_sm    = load_font("/fonts/vera/vera/vera.12.font");
	f_smbd  = load_font("/fonts/vera/verabd/verabd.12.font");
	f_big   = load_font("/fonts/vera/verabd/verabd.18.font");
	f_price = load_font("/fonts/vera/verabd/verabd.24.font");

	c_bg       = display.color(C_BG);
	c_barbg    = display.color(C_BARBG);
	c_herobg   = display.color(C_HEROBG);
	c_cardbg   = display.color(C_CARDBG);
	c_border   = display.color(C_BORDER);
	c_grid     = display.color(C_GRID);
	c_track    = display.color(C_TRACK);
	c_ink      = display.color(C_INK);
	c_body     = display.color(C_BODY);
	c_muted    = display.color(C_MUTED);
	c_blue     = display.color(C_BLUE);
	c_bluebg   = display.color(C_BLUEBG);
	c_green    = display.color(C_GREEN);
	c_greenbg  = display.color(C_GREENBG);
	c_greenfil = display.color(C_GREENFIL);
	c_amber    = display.color(C_AMBER);
	c_amberbg  = display.color(C_AMBERBG);
	c_red      = display.color(C_RED);
	c_redbg    = display.color(C_REDBG);
	c_purple   = display.color(C_PURPLE);
	c_teal     = display.color(C_TEAL);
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

# --- Math & Calculations ---

load_accounts_cfg()
{
	bio := bufio->open(ACCT_PATH, Bufio->OREAD);
	if(bio == nil)
		bio = bufio->open(DEF_ACCT_PATH, Bufio->OREAD);
	if(bio == nil)
		return;
	keys := array[NCOMPS] of string;
	lbls := array[NCOMPS] of string;
	idx := 0;
	while((line := bio.gets('\n')) != nil && idx < NCOMPS){
		ln := trim_str(line);
		if(len ln == 0 || ln[0] == '#') continue;
		(nf, flds) := sys->tokenize(ln, "\t");
		if(nf >= 2){
			keys[idx] = trim_str(hd flds);
			lbls[idx] = trim_str(hd tl flds);
			idx++;
		}
	}
	bio.close();
	if(idx == NCOMPS){
		for(i := 0; i < NCOMPS; i++){
			COMP_KEYS[i] = keys[i];
			COMP_LABELS[i] = lbls[i];
		}
	} else if(idx == 6){
		# Backward compatibility with legacy 6-account config
		for(i := 0; i < 4; i++){
			COMP_KEYS[i] = keys[i];
			COMP_LABELS[i] = lbls[i];
		}
		COMP_KEYS[6] = keys[4];
		COMP_LABELS[6] = lbls[4];
		COMP_KEYS[7] = keys[5];
		COMP_LABELS[7] = lbls[5];
	}
}

snap_investments(s: ref Snapshot): real
{
	return s.acct1 + s.acct2 + s.emergency + s.investments + s.savings + s.credit_card;
}

snap_property(s: ref Snapshot): real
{
	return s.inv_property + s.home;
}

snap_total(s: ref Snapshot): real
{
	return snap_investments(s) + snap_property(s);
}

snap_comp(s: ref Snapshot, idx: int): real
{
	case idx {
	0 => return s.acct1;
	1 => return s.acct2;
	2 => return s.emergency;
	3 => return s.investments;
	4 => return s.savings;
	5 => return s.credit_card;
	6 => return s.inv_property;
	7 => return s.home;
	* => return 0.0;
	}
}

set_snap_comp(s: ref Snapshot, idx: int, val: real)
{
	case idx {
	0 => s.acct1 = val;
	1 => s.acct2 = val;
	2 => s.emergency = val;
	3 => s.investments = val;
	4 => s.savings = val;
	5 => s.credit_card = val;
	6 => s.inv_property = val;
	7 => s.home = val;
	}
}

milestone_nzd(idx: int): (string, real)
{
	case idx {
	0 => return ("1M NZD", 1000000.0);
	1 =>
		r := rates.aud;
		if(r <= 0.0) r = 0.90;
		return ("1M AUD", 1000000.0 / r);
	2 =>
		r := rates.usd;
		if(r <= 0.0) r = 0.58;
		return ("1M USD", 1000000.0 / r);
	3 =>
		r := rates.eur;
		if(r <= 0.0) r = 0.53;
		return ("1M EUR", 1000000.0 / r);
	4 => return ("2M NZD", 2000000.0);
	5 =>
		r := rates.chf;
		if(r <= 0.0) r = 0.50;
		return ("1M CHF", 1000000.0 / r);
	* =>
		r := rates.gbp;
		if(r <= 0.0) r = 0.45;
		return ("1M GBP", 1000000.0 / r);
	}
}

fmt_nzd(v: real): string
{
	neg := 0;
	if(v < 0.0){
		neg = 1;
		v = -v;
	}
	iv := big v;
	s := sys->sprint("%bd", iv);
	n := len s;
	out := "";
	for(i := 0; i < n; i++){
		if(i > 0 && (n - i) % 3 == 0)
			out[len out] = ',';
		out[len out] = s[i];
	}
	if(neg)
		return "-NZ$" + out;
	return "NZ$" + out;
}

fmt_short_nzd(v: real): string
{
	neg := 0;
	if(v < 0.0){
		neg = 1;
		v = -v;
	}
	s: string;
	if(v >= 1000000.0)
		s = sys->sprint("$%.2fM", v / 1000000.0);
	else if(v >= 1000.0)
		s = sys->sprint("$%.0fK", v / 1000.0);
	else
		s = sys->sprint("$%.0f", v);
	if(neg)
		return "-" + s;
	return s;
}

today_ymd(): string
{
	tm := daytime->local(daytime->now());
	return sys->sprint("%04d-%02d-%02d", tm.year + 1900, tm.mon + 1, tm.mday);
}

trim_str(s: string): string
{
	a := 0;
	b := len s;
	while(a < b && (s[a] == ' ' || s[a] == '\t' || s[a] == '\r' || s[a] == '\n'))
		a++;
	while(b > a && (s[b-1] == ' ' || s[b-1] == '\t' || s[b-1] == '\r' || s[b-1] == '\n'))
		b--;
	return s[a:b];
}

parse_amount(s: string): real
{
	clean := "";
	for(i := 0; i < len s; i++){
		c := s[i];
		if((c >= '0' && c <= '9') || c == '.' || c == '-')
			clean[len clean] = c;
	}
	if(clean == "")
		return 0.0;
	return real clean;
}

# --- Persistence (TSV) ---

sort_snaps()
{
	n := len snaps;
	for(i := 0; i < n; i++){
		for(j := i + 1; j < n; j++){
			if(snaps[j].date < snaps[i].date){
				tmp := snaps[i]; snaps[i] = snaps[j]; snaps[j] = tmp;
			}
		}
	}
}

upsert_snap(s: ref Snapshot)
{
	for(i := 0; i < len snaps; i++){
		if(snaps[i].date == s.date){
			snaps[i] = s;
			sort_snaps();
			return;
		}
	}
	n := len snaps;
	ns := array[n + 1] of ref Snapshot;
	if(n > 0)
		ns[0:] = snaps;
	ns[n] = s;
	snaps = ns;
	sort_snaps();
}

delete_snap_by_date(dt: string): int
{
	idx := -1;
	for(i := 0; i < len snaps; i++){
		if(snaps[i].date == dt){
			idx = i;
			break;
		}
	}
	if(idx < 0)
		return 0;
	n := len snaps;
	ns := array[n - 1] of ref Snapshot;
	k := 0;
	for(i = 0; i < n; i++){
		if(i != idx)
			ns[k++] = snaps[i];
	}
	snaps = ns;
	if(sel_idx >= len snaps)
		sel_idx = len snaps - 1;
	return 1;
}

serialize_history(): string
{
	out := sys->sprint("# date\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\ttotal\n",
		COMP_KEYS[0], COMP_KEYS[1], COMP_KEYS[2], COMP_KEYS[3],
		COMP_KEYS[4], COMP_KEYS[5], COMP_KEYS[6], COMP_KEYS[7]);
	for(i := 0; i < len snaps; i++){
		s := snaps[i];
		out += sys->sprint("%s\t%.0f\t%.0f\t%.0f\t%.0f\t%.0f\t%.0f\t%.0f\t%.0f\t%.0f\n",
			s.date, s.acct1, s.acct2, s.emergency, s.investments,
			s.savings, s.credit_card, s.inv_property, s.home, snap_total(s));
	}
	return out;
}

save_data(path: string): string
{
	fd := sys->create(path, Sys->OWRITE, 8r664);
	if(fd == nil)
		return sys->sprint("cannot write %s: %r", path);
	txt := serialize_history();
	b := array of byte txt;
	if(sys->write(fd, b, len b) != len b)
		return sys->sprint("short write to %s: %r", path);
	return nil;
}

load_data(path: string): int
{
	ib := bufio->open(path, Bufio->OREAD);
	if(ib == nil)
		return 0;
	acc: list of ref Snapshot;
	while((line := ib.gets('\n')) != nil){
		line = trim_str(line);
		if(line == "" || line[0] == '#')
			continue;
		(nf, fl) := sys->tokenize(line, "\t ");
		if(nf < 7)
			continue;
		fa := array[nf] of string;
		for(i := 0; i < nf; i++){
			fa[i] = hd fl;
			fl = tl fl;
		}
		if(nf >= 9){
			acc = ref Snapshot(
				fa[0],
				real fa[1], real fa[2], real fa[3], real fa[4],
				real fa[5], real fa[6], real fa[7], real fa[8]) :: acc;
		} else {
			# Legacy 6-component format (before savings & credit_card)
			acc = ref Snapshot(
				fa[0],
				real fa[1], real fa[2], real fa[3], real fa[4],
				0.0, 0.0, real fa[5], real fa[6]) :: acc;
		}
	}
	ib.close();
	n := len acc;
	if(n == 0)
		return 0;
	snaps = array[n] of ref Snapshot;
	for(i := n - 1; i >= 0; i--){
		snaps[i] = hd acc;
		acc = tl acc;
	}
	sort_snaps();
	return 1;
}

load_or_seed_data()
{
	if(load_data(DATA_PATH))
		return;
	# Seed initial sample timeline so chart & milestones are immediately useful
	snaps = array[] of {
		ref Snapshot("2024-06-01",  92000.0, 128000.0, 30000.0, 210000.0, 15000.0, -2000.0, 560000.0, 760000.0),
		ref Snapshot("2024-12-01", 104000.0, 141000.0, 35000.0, 265000.0, 18000.0, -1500.0, 580000.0, 780000.0),
		ref Snapshot("2025-06-01", 116000.0, 155000.0, 40000.0, 320000.0, 22000.0, -1800.0, 600000.0, 800000.0),
		ref Snapshot("2025-12-01", 127000.0, 169000.0, 45000.0, 360000.0, 25000.0, -2200.0, 620000.0, 820000.0),
		ref Snapshot("2026-06-01", 139000.0, 184000.0, 50000.0, 420000.0, 28000.0, -1600.0, 635000.0, 845000.0),
		ref Snapshot("2026-12-01", 152000.0, 198000.0, 55000.0, 485000.0, 32000.0, -1200.0, 650000.0, 865000.0),
	};
	save_data(DATA_PATH);
}

# --- FX Rates via 9P (/mnt/vt/rates) with Persistent Cache Fallback ---

parse_rates_file(path: string, is_live: int): ref FxRates
{
	ib := bufio->open(path, Bufio->OREAD);
	if(ib == nil)
		return nil;
	aud := 0.0;
	usd := 0.0;
	eur := 0.0;
	gbp := 0.0;
	chf := 0.0;
	dt := "cached";
	while((line := ib.gets('\n')) != nil){
		(nf, fl) := sys->tokenize(line, " \t\r\n");
		if(nf < 2) continue;
		k := hd fl;
		v := hd tl fl;
		if(k == "#"){
			for(l := fl; l != nil; l = tl l){
				tok := hd l;
				if(len tok > 5 && tok[0:5] == "date=")
					dt = tok[5:];
			}
			continue;
		}
		case k {
		"AUD" => aud = real v;
		"USD" => usd = real v;
		"EUR" => eur = real v;
		"GBP" => gbp = real v;
		"CHF" => chf = real v;
		}
	}
	ib.close();
	if(usd <= 0.0 || eur <= 0.0 || gbp <= 0.0)
		return nil;
	if(aud <= 0.0)
		aud = 0.90;
	if(chf <= 0.0)
		chf = 0.50;
	return ref FxRates(aud, usd, eur, gbp, chf, dt, is_live);
}

save_fx_cache(fx: ref FxRates)
{
	fd := sys->create(FX_CACHE, Sys->OWRITE, 8r664);
	if(fd == nil)
		return;
	out := sys->sprint("# base=NZD date=%s\n", fx.date);
	out += "NZD\t1.00000\n";
	out += sys->sprint("AUD\t%.5f\n", fx.aud);
	out += sys->sprint("USD\t%.5f\n", fx.usd);
	out += sys->sprint("EUR\t%.5f\n", fx.eur);
	out += sys->sprint("GBP\t%.5f\n", fx.gbp);
	out += sys->sprint("CHF\t%.5f\n", fx.chf);
	b := array of byte out;
	sys->write(fd, b, len b);
}

parse_property_summary(path: string): (real, real, int)
{
	ib := bufio->open(path, Bufio->OREAD);
	if(ib == nil)
		return (0.0, 0.0, 0);
	hm := 0.0;
	rn := 0.0;
	while((line := ib.gets('\n')) != nil){
		(nf, fl) := sys->tokenize(line, " \t\r\n");
		if(nf < 2) continue;
		k := hd fl;
		v := hd tl fl;
		case k {
		"home_realistic"   => hm = real v;
		"rental_realistic" => rn = real v;
		}
	}
	ib.close();
	if(hm <= 0.0 || rn <= 0.0)
		return (0.0, 0.0, 0);
	return (hm, rn, 1);
}

sync_fx_worker(delay_ms: int)
{
	sys->pctl(Sys->FORKFD | Sys->FORKNS, nil);
	if(delay_ms > 0)
		sys->sleep(delay_ms);
	# 1. Prefer dedicated Currency daemon (/mnt/currency/rates via /tmp/currency.addr)
	fx_src := "";
	live: ref FxRates;
	if(read_9p_line("/mnt/currency/rates") == ""){
		caddr := read_9p_line("/tmp/currency.addr");
		if(caddr != ""){
			sys->unmount(nil, "/mnt/currency");
			(cok, cc) := sys->dial(caddr, nil);
			if(cok >= 0)
				sys->mount(cc.dfd, nil, "/mnt/currency", Sys->MREPL, nil);
		}
	}
	live = parse_rates_file("/mnt/currency/rates", 1);
	if(live != nil)
		fx_src = "/mnt/currency";

	# 2. Mount /mnt/vt from /tmp/vt.addr for VT price (and FX fallback)
	if(read_9p_line("/mnt/vt/rates") == ""){
		addr := read_9p_line("/tmp/vt.addr");
		if(addr != ""){
			sys->unmount(nil, "/mnt/vt");
			(ok, c) := sys->dial(addr, nil);
			if(ok >= 0)
				sys->mount(c.dfd, nil, "/mnt/vt", Sys->MREPL, nil);
		}
	}
	vtp := read_9p_line("/mnt/vt/price");
	if(vtp == "0.00")
		vtp = "";
	if(live == nil){
		live = parse_rates_file("/mnt/vt/rates", 1);
		if(live != nil)
			fx_src = "/mnt/vt";
	}

	# 3. Mount /mnt/property from /tmp/property.addr if not mounted in our private namespace
	if(read_9p_line("/mnt/property/total") == ""){
		paddr := read_9p_line("/tmp/property.addr");
		if(paddr != ""){
			sys->unmount(nil, "/mnt/property");
			(pok, pc) := sys->dial(paddr, nil);
			if(pok >= 0)
				sys->mount(pc.dfd, nil, "/mnt/property", Sys->MREPL, nil);
		}
	}
	(phome, prent, pok2) := parse_property_summary("/mnt/property/summary");

	fxsyncc <-= ref FxSyncMsg(live, fx_src, vtp, phome, prent, pok2);
}

apply_fx_sync(srv: ref Styxserver, msg: ref FxSyncMsg)
{
	if(msg.vt_price != "")
		vt_price_str = msg.vt_price;

	prop_synced := 0;
	if(msg.prop_ok && len snaps > 0){
		ls := snaps[len snaps - 1];
		if(ls.home != msg.prop_home || ls.inv_property != msg.prop_rental){
			td := today_ymd();
			ns := ref Snapshot(td, ls.acct1, ls.acct2, ls.emergency, ls.investments, ls.savings, ls.credit_card, msg.prop_rental, msg.prop_home);
			upsert_snap(ns);
			save_data(DATA_PATH);
			emit_event(srv, "update\n");
		}
		prop_synced = 1;
	}

	psuf := "";
	if(prop_synced)
		psuf = sys->sprint("  |  Property synced (Home %s, Rental %s)",
			fmt_short_nzd(msg.prop_home), fmt_short_nzd(msg.prop_rental));

	if(msg.fx != nil){
		rates = msg.fx;
		save_fx_cache(rates);
		src := msg.fx_src;
		if(src == "") src = "/mnt/currency";
		status_msg = sys->sprint("9P: /mnt/networth <- %s (%s)%s", src, rates.date, psuf);
		emit_event(srv, "rates\n");
		return;
	}
	cached := parse_rates_file(FX_CACHE, 0);
	if(cached != nil){
		rates = cached;
		status_msg = sys->sprint("9P: /mnt/networth  |  FX cached (%s)%s", rates.date, psuf);
		return;
	}
	status_msg = "9P: /mnt/networth" + psuf;
}

sync_fx_rates(nil: ref Styxserver)
{
	spawn sync_fx_worker(0);
}

read_9p_line(path: string): string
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

poll_peer_9p()
{
	p := read_9p_line("/mnt/vt/price");
	if(p != "" && p != "0.00")
		vt_price_str = p;
	else
		vt_price_str = "";
}

# --- Plan 9 / 9P (Styx) Filesystem (/mnt/networth) ---

latest_snap(): ref Snapshot
{
	if(len snaps == 0)
		return ref Snapshot(today_ymd(), 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0);
	return snaps[len snaps - 1];
}

render_file(q: int): string
{
	s := latest_snap();
	tot := snap_total(s);
	inv := snap_investments(s);
	prop := snap_property(s);
	inv_pct := 0.0;
	prop_pct := 0.0;
	if(tot > 0.0){
		inv_pct = (inv / tot) * 100.0;
		prop_pct = (prop / tot) * 100.0;
	}

	case q {
	QTOTAL =>
		return sys->sprint("%.0f\n", tot);
	QSUMMARY =>
		out := sys->sprint("date\t%s\n", s.date);
		out += sys->sprint("total_nzd\t%.0f\n", tot);
		out += sys->sprint("total_aud\t%.0f\n", tot * rates.aud);
		out += sys->sprint("total_usd\t%.0f\n", tot * rates.usd);
		out += sys->sprint("total_eur\t%.0f\n", tot * rates.eur);
		out += sys->sprint("total_gbp\t%.0f\n", tot * rates.gbp);
		out += sys->sprint("total_chf\t%.0f\n", tot * rates.chf);
		out += sys->sprint("investments_nzd\t%.0f\n", inv);
		out += sys->sprint("investments_pct\t%.1f\n", inv_pct);
		out += sys->sprint("property_nzd\t%.0f\n", prop);
		out += sys->sprint("property_pct\t%.1f\n", prop_pct);
		for(i := 0; i < NCOMPS; i++)
			out += sys->sprint("%s\t%.0f\n", COMP_KEYS[i], snap_comp(s, i));
		if(vt_price_str != "")
			out += "vt_price_usd\t" + vt_price_str + "\n";
		return out;
	QCOMPONENTS =>
		out := "# component\tamount_nzd\tcategory\tpct\n";
		for(i := 0; i < NCOMPS; i++){
			v := snap_comp(s, i);
			cat := "investments";
			if(i >= 6) cat = "property";
			pct := 0.0;
			if(tot > 0.0) pct = (v / tot) * 100.0;
			out += sys->sprint("%s\t%.0f\t%s\t%.1f\t%s\n", COMP_LABELS[i], v, cat, pct, COMP_KEYS[i]);
		}
		return out;
	QDIST =>
		out := "# category\tamount_nzd\tpct\n";
		out += sys->sprint("investments\t%.0f\t%.1f\n", inv, inv_pct);
		out += sys->sprint("property\t%.0f\t%.1f\n", prop, prop_pct);
		return out;
	QMILESTONES =>
		out := "# milestone\ttarget_nzd\tcurrent_nzd\tgap_nzd\tstatus\n";
		for(i := 0; i < NMILESTONES; i++){
			(mname, mtgt) := milestone_nzd(i);
			gap := mtgt - tot;
			st := "in_progress";
			if(tot >= mtgt) st = "achieved";
			out += sys->sprint("%s\t%.0f\t%.0f\t%.0f\t%s\n", mname, mtgt, tot, gap, st);
		}
		return out;
	QRATES =>
		out := sys->sprint("# base=NZD date=%s\n", rates.date);
		out += "NZD\t1.00000\n";
		out += sys->sprint("AUD\t%.5f\n", rates.aud);
		out += sys->sprint("USD\t%.5f\n", rates.usd);
		out += sys->sprint("EUR\t%.5f\n", rates.eur);
		out += sys->sprint("GBP\t%.5f\n", rates.gbp);
		out += sys->sprint("CHF\t%.5f\n", rates.chf);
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
	d.name = FS_NAMES[q];
	d.qid = Sys->Qid(big q, 0, Sys->QTFILE);
	d.uid = "inferno";
	d.gid = "inferno";
	if(q == QCTL)
		d.mode = 8r666;
	else
		d.mode = 8r444;
	if(q != QCTL && q != QEVENT)
		d.length = big len array of byte render_file(q);
	return d;
}

handle_nav(nav: ref Navop)
{
	pick m := nav {
	Stat =>
		q := int m.path;
		if(q >= QROOT && q <= QEVENT)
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
			if(FS_NAMES[q] == m.name){
				m.reply <-= (mk_dir(q), nil);
				return;
			}
		}
		m.reply <-= (nil, Styxservers->Enotfound);
	Readdir =>
		if(int m.path != QROOT){
			m.reply <-= (nil, Styxservers->Enotdir);
			return;
		}
		first := m.offset;
		cnt := m.count;
		for(i := 0; i < cnt; i++){
			q := QTOTAL + first + i;
			if(q > QEVENT)
				break;
			m.reply <-= (mk_dir(q), nil);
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
			if(rerr != nil)
				srv.reply(ref Rmsg.Error(m.tag, rerr));
			else
				srv.reply(styxservers->readbytes(m, data));
		Write =>
			(c, err) := srv.canwrite(m);
			if(c == nil){
				srv.reply(ref Rmsg.Error(m.tag, err));
				continue;
			}
			wc := chan of (int, string);
			reqc <-= ref FsReq(c.path, m.offset, len m.data, m.data, 1, nil, nil, wc);
			(nw, werr) := <-wc;
			if(werr != nil)
				srv.reply(ref Rmsg.Error(m.tag, werr));
			else
				srv.reply(ref Rmsg.Write(m.tag, nw));
		* =>
			srv.default(gm);
		}
	}
}

emit_event(srv: ref Styxserver, line: string)
{
	if(srv == nil)
		return;
	if(evwaiters != nil){
		data := array of byte line;
		for(l := evwaiters; l != nil; l = tl l){
			m := hd l;
			d := data;
			if(len d > m.count)
				d = d[0:m.count];
			srv.reply(ref Rmsg.Read(m.tag, d));
		}
		evwaiters = nil;
		return;
	}
	if(len evqueue < 32)
		evqueue = line :: evqueue;
}

pop_evqueue(): string
{
	if(evqueue == nil)
		return nil;
	# FIFO: take oldest
	if(tl evqueue == nil){
		s := hd evqueue;
		evqueue = nil;
		return s;
	}
	rev: list of string;
	for(l := evqueue; l != nil; l = tl l)
		rev = hd l :: rev;
	s := hd rev;
	rev = tl rev;
	evqueue = nil;
	for(l = rev; l != nil; l = tl l)
		evqueue = hd l :: evqueue;
	return s;
}

handle_fsreq(srv: ref Styxserver, req: ref FsReq): int
{
	q := int req.qpath;
	if(!req.iswrite){
		if(q == QEVENT && req.evmsg != nil){
			ev := pop_evqueue();
			if(ev != nil){
				d := array of byte ev;
				if(len d > req.evmsg.count)
					d = d[0:req.evmsg.count];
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

	cmd_str := trim_str(string req.data);
	(nf, fl) := sys->tokenize(cmd_str, " \t\r\n");
	if(nf == 0){
		req.wreply <-= (len req.data, nil);
		return 0;
	}
	fa := array[nf] of string;
	for(i := 0; i < nf; i++){
		fa[i] = hd fl;
		fl = tl fl;
	}

	changed := 0;
	case fa[0] {
	"add" =>
		if(nf < 8){
			req.wreply <-= (0, "usage: add YYYY-MM-DD acct1 acct2 emergency investments [savings credit_card] inv_property home");
			return 0;
		}
		ns: ref Snapshot;
		if(nf >= 10)
			ns = ref Snapshot(fa[1],
				parse_amount(fa[2]), parse_amount(fa[3]), parse_amount(fa[4]), parse_amount(fa[5]),
				parse_amount(fa[6]), parse_amount(fa[7]), parse_amount(fa[8]), parse_amount(fa[9]));
		else
			ns = ref Snapshot(fa[1],
				parse_amount(fa[2]), parse_amount(fa[3]), parse_amount(fa[4]), parse_amount(fa[5]),
				0.0, 0.0, parse_amount(fa[6]), parse_amount(fa[7]));
		upsert_snap(ns);
		sel_idx = len snaps - 1;
		save_data(DATA_PATH);
		emit_event(srv, "update\n");
		changed = 1;
	"set" =>
		if(nf < 3){
			req.wreply <-= (0, "usage: set <account_key> <value>");
			return 0;
		}
		ci := -1;
		for(k := 0; k < NCOMPS; k++){
			if(COMP_KEYS[k] == fa[1]){
				ci = k;
				break;
			}
		}
		if(ci < 0){
			req.wreply <-= (0, "unknown component: " + fa[1]);
			return 0;
		}
		if(len snaps == 0)
			upsert_snap(ref Snapshot(today_ymd(), 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0));
		set_snap_comp(snaps[len snaps - 1], ci, parse_amount(fa[2]));
		save_data(DATA_PATH);
		emit_event(srv, "update\n");
		changed = 1;
	"delete" =>
		if(nf < 2){
			req.wreply <-= (0, "usage: delete YYYY-MM-DD");
			return 0;
		}
		if(!delete_snap_by_date(fa[1])){
			req.wreply <-= (0, "date not found: " + fa[1]);
			return 0;
		}
		save_data(DATA_PATH);
		emit_event(srv, "update\n");
		changed = 1;
	"refresh" =>
		sync_fx_rates(srv);
		changed = 1;
	"save" =>
		save_data(DATA_PATH);
	"reload" =>
		load_data(DATA_PATH);
		if(len snaps > 0) sel_idx = len snaps - 1;
		emit_event(srv, "update\n");
		changed = 1;
	* =>
		req.wreply <-= (0, "unknown ctl command: " + fa[0]);
		return 0;
	}
	req.wreply <-= (len req.data, nil);
	return changed;
}

mount_nwfs(fd: ref Sys->FD, mountpt: string)
{
	if(sys->mount(fd, nil, mountpt, Sys->MREPL, nil) < 0)
		sys->fprint(sys->fildes(2), "wm/networth: mount %s failed: %r\n", mountpt);
}

NW_ADDR_FILE: con "/tmp/networth.addr";
listen_cfd: ref Sys->FD;
tcp_cfds: list of ref Sys->FD;
bound_addr := "";
listen_donec: chan of int;

listen_nwfs(navc: chan of ref Navop, reqc: chan of ref FsReq)
{
	ac: Sys->Connection;
	ok := -1;
	addr := "";
	for(port := 19920; port < 19930; port++){
		addr = sys->sprint("tcp!127.0.0.1!%d", port);
		(ok, ac) = sys->announce(addr);
		if(ok >= 0)
			break;
	}
	if(ok < 0){
		if(listen_donec != nil) listen_donec <-= 1;
		return;
	}
	bound_addr = addr;
	listen_cfd = ac.cfd;
	afd := sys->create(NW_ADDR_FILE, Sys->OWRITE, 8r666);
	if(afd != nil){
		sys->fprint(afd, "%s\n", addr);
		afd = nil;
	}
	for(;;){
		(lok, nc) := sys->listen(ac);
		if(lok < 0 || fs_closing){
			if(listen_donec != nil) listen_donec <-= 1;
			return;
		}
		dfd := sys->open(nc.dir + "/data", Sys->ORDWR);
		if(dfd == nil)
			continue;
		if(nc.cfd != nil)
			tcp_cfds = nc.cfd :: tcp_cfds;
		(tchan, srv) := Styxserver.new(dfd, Navigator.new(navc), big QROOT);
		dfd = nil;
		spawn styx_loop(tchan, srv, reqc);
	}
}

start_nwfs(mountpt: string): (ref Styxserver, chan of ref Navop, chan of ref FsReq)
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
	spawn mount_nwfs(fds[1], mountpt);
	listen_donec = chan of int;
	spawn listen_nwfs(navc, reqc);
	return (srv, navc, reqc);
}

shutdown_nwfs(mountpt: string)
{
	fs_closing = 1;
	sys->remove(NW_ADDR_FILE);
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

# --- Modal Dialog (Add / Edit Snapshot) ---

open_add_dlg()
{
	dlg_open = 1;
	dlg_edit_idx = -1;
	dlg_focus = 0;
	dlg_sel_all = 1;
	dlg_err = "";
	dlg_fields[0] = today_ymd();
	base := latest_snap();
	for(i := 0; i < NCOMPS; i++)
		dlg_fields[i + 1] = sys->sprint("%.0f", snap_comp(base, i));
}

open_edit_dlg(idx: int)
{
	if(idx < 0 || idx >= len snaps)
		idx = len snaps - 1;
	if(idx < 0){
		open_add_dlg();
		return;
	}
	dlg_open = 2;
	dlg_edit_idx = idx;
	dlg_focus = 1;
	dlg_sel_all = 1;
	dlg_err = "";
	s := snaps[idx];
	dlg_fields[0] = s.date;
	for(i := 0; i < NCOMPS; i++)
		dlg_fields[i + 1] = sys->sprint("%.0f", snap_comp(s, i));
}

commit_dlg(srv: ref Styxserver): int
{
	dt := trim_str(dlg_fields[0]);
	if(len dt != 10 || dt[4] != '-' || dt[7] != '-'){
		dlg_err = "Date must be YYYY-MM-DD";
		return 0;
	}
	if(dlg_open == 2 && dlg_edit_idx >= 0 && dlg_edit_idx < len snaps){
		old_dt := snaps[dlg_edit_idx].date;
		if(old_dt != dt)
			delete_snap_by_date(old_dt);
	}
	ns := ref Snapshot(dt,
		parse_amount(dlg_fields[1]), parse_amount(dlg_fields[2]),
		parse_amount(dlg_fields[3]), parse_amount(dlg_fields[4]),
		parse_amount(dlg_fields[5]), parse_amount(dlg_fields[6]),
		parse_amount(dlg_fields[7]), parse_amount(dlg_fields[8]));
	upsert_snap(ns);
	for(i := 0; i < len snaps; i++){
		if(snaps[i].date == dt){
			sel_idx = i;
			break;
		}
	}
	save_data(DATA_PATH);
	emit_event(srv, "update\n");
	dlg_open = 0;
	dlg_err = "";
	return 1;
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
			commit_dlg(srv);
			redraw(win);
			return;
		}
		if(dlg_open == 2 && len snaps > 1 && in_rect(lx, ly, r_dlg_del)){
			if(dlg_edit_idx >= 0 && dlg_edit_idx < len snaps){
				delete_snap_by_date(snaps[dlg_edit_idx].date);
				save_data(DATA_PATH);
				emit_event(srv, "update\n");
			}
			dlg_open = 0;
			redraw(win);
			return;
		}
		for(i := 0; i < NDLG_FIELDS; i++){
			if(in_rect(lx, ly, r_dlg_inputs[i])){
				dlg_focus = i;
				dlg_sel_all = (len dlg_fields[i] > 0);
				redraw(win);
				return;
			}
		}
		return;
	}

	if(in_rect(lx, ly, r_btn_add)){
		open_add_dlg();
		redraw(win);
		return;
	}
	if(in_rect(lx, ly, r_btn_edit)){
		open_edit_dlg(sel_idx);
		redraw(win);
		return;
	}
	if(in_rect(lx, ly, r_btn_fx)){
		sync_fx_rates(srv);
		redraw(win);
		return;
	}
	if(in_rect(lx, ly, r_plot) && len snaps > 0){
		idx := plot_x_to_idx(lx);
		if(idx >= 0 && idx < len snaps){
			sel_idx = idx;
			redraw(win);
		}
	}
}

plot_x_to_idx(lx: int): int
{
	n := len snaps;
	if(n <= 1)
		return 0;
	pw := r_plot.dx();
	if(pw <= 1)
		return 0;
	idx := ((lx - r_plot.min.x) * (n - 1) + pw / 2) / pw;
	if(idx < 0) idx = 0;
	if(idx >= n) idx = n - 1;
	return idx;
}

update_hover(win: ref Window, lx, ly: int)
{
	nh := -1;
	if(len snaps > 0 && in_rect(lx, ly, r_plot))
		nh = plot_x_to_idx(lx);
	if(nh != hover_idx){
		hover_idx = nh;
		redraw(win);
	}
}

sanitize_dlg_paste(s: string, is_date: int): string
{
	out := "";
	maxl := 14;
	if(is_date)
		maxl = 10;
	for(i := 0; i < len s && len out < maxl; i++){
		ch := s[i];
		if(ch == '\n' || ch == '\r')
			break;
		if(is_date){
			if((ch >= '0' && ch <= '9') || ch == '-')
				out[len out] = ch;
		} else {
			if((ch >= '0' && ch <= '9') || ch == '.' || ch == ',' || ch == '-')
				out[len out] = ch;
		}
	}
	return out;
}

handle_key(win: ref Window, srv: ref Styxserver, c: int)
{
	if(dlg_open){
		case c {
		Keyboard->Esc =>
			dlg_open = 0;
			dlg_sel_all = 0;
		'\n' or '\r' =>
			commit_dlg(srv);
		'\t' or Keyboard->Down =>
			dlg_focus = (dlg_focus + 1) % NDLG_FIELDS;
			dlg_sel_all = (len dlg_fields[dlg_focus] > 0);
		Keyboard->Up =>
			dlg_focus = (dlg_focus + NDLG_FIELDS - 1) % NDLG_FIELDS;
			dlg_sel_all = (len dlg_fields[dlg_focus] > 0);
		Keyboard->Left or Keyboard->Right =>
			dlg_sel_all = 0;
		(Keyboard->APP | 'a') or 1 =>	# Cmd+A / Ctrl+A select all
			dlg_sel_all = (len dlg_fields[dlg_focus] > 0);
		(Keyboard->APP | 'c') or 3 =>	# Cmd+C / Ctrl+C copy
			wmclient->snarfput(dlg_fields[dlg_focus]);
		(Keyboard->APP | 'x') or 24 =>	# Cmd+X / Ctrl+X cut
			wmclient->snarfput(dlg_fields[dlg_focus]);
			dlg_fields[dlg_focus] = "";
			dlg_sel_all = 0;
		(Keyboard->APP | 'v') or 22 =>	# Cmd+V / Ctrl+V paste
			sn := wmclient->snarfget();
			if(sn != nil){
				cl := sanitize_dlg_paste(sn, dlg_focus == 0);
				if(cl != ""){
					if(dlg_sel_all){
						dlg_fields[dlg_focus] = cl;
						dlg_sel_all = 0;
					} else {
						maxl := 14;
						if(dlg_focus == 0)
							maxl = 10;
						comb := dlg_fields[dlg_focus] + cl;
						if(len comb > maxl)
							comb = comb[0:maxl];
						dlg_fields[dlg_focus] = comb;
					}
				}
			}
		'\b' or 127 =>
			if(dlg_sel_all){
				dlg_fields[dlg_focus] = "";
				dlg_sel_all = 0;
			} else {
				s := dlg_fields[dlg_focus];
				if(len s > 0)
					dlg_fields[dlg_focus] = s[0:len s - 1];
			}
		21 =>	# Ctrl+U clear field
			dlg_fields[dlg_focus] = "";
			dlg_sel_all = 0;
		* =>
			if(c >= 32 && c < 127){
				if(dlg_focus == 0){
					if((c >= '0' && c <= '9') || c == '-'){
						if(dlg_sel_all){
							dlg_fields[0] = "";
							dlg_sel_all = 0;
						}
						if(len dlg_fields[0] < 10)
							dlg_fields[0][len dlg_fields[0]] = c;
					}
				} else {
					if((c >= '0' && c <= '9') || c == '.' || c == ',' || c == '-'){
						if(dlg_sel_all){
							dlg_fields[dlg_focus] = "";
							dlg_sel_all = 0;
						}
						if(len dlg_fields[dlg_focus] < 14)
							dlg_fields[dlg_focus][len dlg_fields[dlg_focus]] = c;
					}
				}
			}
		}
		redraw(win);
		return;
	}

	case c {
	'q' or 'Q' or 17 =>
		shutdown_nwfs(MOUNT_PT);
		sys->sleep(50);
		win.wmctl("exit");
		exit;
	'n' or 'N' =>
		open_add_dlg();
		redraw(win);
	'e' or 'E' =>
		open_edit_dlg(sel_idx);
		redraw(win);
	'r' or 'R' =>
		sync_fx_rates(srv);
		redraw(win);
	Keyboard->Left =>
		if(sel_idx > 0){
			sel_idx--;
			redraw(win);
		}
	Keyboard->Right =>
		if(sel_idx < len snaps - 1){
			sel_idx++;
			redraw(win);
		}
	}
}

# --- Drawing ---

active_snap(): ref Snapshot
{
	if(len snaps == 0)
		return ref Snapshot(today_ymd(), 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0);
	idx := sel_idx;
	if(hover_idx >= 0 && hover_idx < len snaps)
		idx = hover_idx;
	if(idx < 0 || idx >= len snaps)
		idx = len snaps - 1;
	return snaps[idx];
}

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
	img := bufimg;
	img.draw(Rect((0, 0), (w, h)), c_bg, nil, (0, 0));

	draw_hero(img, w);
	draw_middle_cards(img, w);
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
	if(primary){
		bg = c_bluebg;
		bdr = c_blue;
		fg = c_blue;
	}
	img.draw(r, bg, nil, (0, 0));
	img.border(r, 1, bdr, (0, 0));
	img.text((x + 10, y + (bh - f_uibd.height) / 2), fg, (0, 0), f_uibd, lbl);
	return r;
}

draw_hero(img: ref Image, w: int)
{
	img.draw(Rect((0, 0), (w, HERO_H)), c_herobg, nil, (0, 0));
	img.draw(Rect((0, HERO_H - 1), (w, HERO_H)), c_border, nil, (0, 0));

	s := active_snap();
	tot := snap_total(s);

	# Action buttons on right
	fx_lbl := "Sync 9P";
	fw := f_uibd.width(fx_lbl) + 20;
	ew := f_uibd.width("Edit") + 20;
	aw := f_uibd.width("+ Entry") + 20;
	by := 10;
	r_btn_fx   = draw_btn(img, w - 12 - fw, by, fx_lbl, 0);
	r_btn_edit = draw_btn(img, r_btn_fx.min.x - 8 - ew, by, "Edit", 0);
	r_btn_add  = draw_btn(img, r_btn_edit.min.x - 8 - aw, by, "+ Entry", 1);

	# Main total
	tstr := fmt_nzd(tot);
	img.text((14, 8), c_ink, (0, 0), f_price, tstr);

	# Change vs first or previous snapshot
	tx := 14 + f_price.width(tstr) + 12;
	if(len snaps >= 2){
		first_tot := snap_total(snaps[0]);
		diff := tot - first_tot;
		pct := 0.0;
		if(first_tot > 0.0) pct = (diff / first_tot) * 100.0;
		sign := "+"; fg := c_green; bg := c_greenbg;
		if(diff < 0.0){ sign = ""; fg = c_red; bg = c_redbg; }
		cstr := sys->sprint("%s%s (%s%.1f%%)  [%s]", sign, fmt_nzd(diff), sign, pct, s.date);
		cw := f_smbd.width(cstr) + 14;
		if(tx + cw < r_btn_add.min.x - 8){
			cr := Rect((tx, 13), (tx + cw, 35));
			img.draw(cr, bg, nil, (0, 0));
			img.border(cr, 1, fg, (0, 0));
			img.text((cr.min.x + 7, cr.min.y + (22 - f_smbd.height) / 2), fg, (0, 0), f_smbd, cstr);
		}
	}

	# Multi-currency equivalents line
	eq := sys->sprint("AUD $%.0fK  |  USD $%.0fK  |  EUR %.0fK  |  CHF %.0fK  |  GBP %.0fK  (%s)",
		(tot * rates.aud) / 1000.0,
		(tot * rates.usd) / 1000.0,
		(tot * rates.eur) / 1000.0,
		(tot * rates.chf) / 1000.0,
		(tot * rates.gbp) / 1000.0,
		s.date);
	if(vt_price_str != "")
		eq += "   |   VT $" + vt_price_str;
	img.text((14, 45), c_muted, (0, 0), f_ui, eq);
}

draw_middle_cards(img: ref Image, w: int)
{
	y0 := HERO_H + 10;
	y1 := HERO_H + MID_H - 6;
	gap := 12;
	pad := 12;
	lw := (w - pad * 2 - gap) * 52 / 100;
	lr := Rect((pad, y0), (pad + lw, y1));
	rr := Rect((lr.max.x + gap, y0), (w - pad, y1));

	draw_dist_card(img, lr);
	draw_milestones_card(img, rr);
}

draw_dist_card(img: ref Image, r: Rect)
{
	img.draw(r, c_cardbg, nil, (0, 0));
	img.border(r, 1, c_border, (0, 0));

	s := active_snap();
	tot := snap_total(s);
	inv := snap_investments(s);
	prop := snap_property(s);
	inv_pct := 0.0;
	prop_pct := 0.0;
	if(tot > 0.0){
		inv_pct = (inv / tot) * 100.0;
		prop_pct = (prop / tot) * 100.0;
	}

	img.text((r.min.x + 12, r.min.y + 8), c_ink, (0, 0), f_uibd, "Investments vs Property");

	# Stacked distribution bar
	bx := r.min.x + 12;
	by := r.min.y + 30;
	bw := r.dx() - 24;
	bh := 18;
	img.draw(Rect((bx, by), (bx + bw, by + bh)), c_track, nil, (0, 0));
	if(tot > 0.0){
		iw := int (real bw * (inv / tot));
		if(iw > bw) iw = bw;
		if(iw > 0)
			img.draw(Rect((bx, by), (bx + iw, by + bh)), c_blue, nil, (0, 0));
		if(iw < bw)
			img.draw(Rect((bx + iw, by), (bx + bw, by + bh)), c_amber, nil, (0, 0));
	}

	# Distribution legend line
	ly := by + bh + 6;
	img.draw(Rect((bx, ly + 3), (bx + 9, ly + 12)), c_blue, nil, (0, 0));
	ilbl := sys->sprint("Investments %.1f%% (%s)", inv_pct, fmt_short_nzd(inv));
	img.text((bx + 14, ly), c_blue, (0, 0), f_smbd, ilbl);

	plbl := sys->sprint("Property %.1f%% (%s)", prop_pct, fmt_short_nzd(prop));
	pw := f_smbd.width(plbl);
	px := r.max.x - 12 - pw;
	if(px > bx + 14 + f_smbd.width(ilbl) + 18){
		img.draw(Rect((px - 14, ly + 3), (px - 5, ly + 12)), c_amber, nil, (0, 0));
		img.text((px, ly), c_amber, (0, 0), f_smbd, plbl);
	}

	# 8 individual components in a neat 2-column x 4-row breakdown
	gy := ly + 22;
	img.draw(Rect((bx, gy - 4), (r.max.x - 12, gy - 3)), c_grid, nil, (0, 0));
	cw := (bw - 12) / 2;
	for(i := 0; i < NCOMPS; i++){
		col := i / 4;
		row := i % 4;
		cx := bx + col * (cw + 12);
		cy := gy + row * 20;
		val := snap_comp(s, i);
		dot_c := c_blue;
		val_c := c_ink;
		if(i >= 6) dot_c = c_amber;
		else if(val < 0.0){ dot_c = c_red; val_c = c_red; }
		img.draw(Rect((cx, cy + 4), (cx + 6, cy + 10)), dot_c, nil, (0, 0));
		img.text((cx + 11, cy), c_body, (0, 0), f_sm, COMP_LABELS[i]);
		vs := fmt_short_nzd(val);
		vw := f_smbd.width(vs);
		img.text((cx + cw - vw, cy), val_c, (0, 0), f_smbd, vs);
	}
}

draw_milestones_card(img: ref Image, r: Rect)
{
	img.draw(r, c_cardbg, nil, (0, 0));
	img.border(r, 1, c_border, (0, 0));

	img.text((r.min.x + 12, r.min.y + 8), c_ink, (0, 0), f_uibd, "Milestones (NZD / AUD / USD / EUR / CHF / GBP)");

	tot := snap_total(active_snap());
	bx := r.min.x + 12;
	bw := r.dx() - 24;
	y := r.min.y + 30;
	step := 26;

	for(i := 0; i < NMILESTONES; i++){
		(mname, mtgt) := milestone_nzd(i);
		gap := mtgt - tot;
		done := (tot >= mtgt);

		# Left label: milestone + target in NZD
		mlbl := sys->sprint("%s (%s)", mname, fmt_short_nzd(mtgt));
		img.text((bx, y), c_ink, (0, 0), f_smbd, mlbl);

		# Right label: NZD gap to goal (or surplus if achieved)
		rlbl := fmt_nzd(gap) + " to go";
		rcol := c_blue;
		if(done){
			rlbl = "ACHIEVED (+" + fmt_nzd(tot - mtgt) + ")";
			rcol = c_green;
		}
		rw := f_smbd.width(rlbl);
		img.text((r.max.x - 12 - rw, y), rcol, (0, 0), f_smbd, rlbl);

		# Progress bar
		bar_y := y + 16;
		bar_h := 8;
		img.draw(Rect((bx, bar_y), (bx + bw, bar_y + bar_h)), c_track, nil, (0, 0));
		frac := tot / mtgt;
		if(frac > 1.0) frac = 1.0;
		if(frac < 0.0) frac = 0.0;
		fw := int (real bw * frac);
		bcol := c_blue;
		if(done) bcol = c_green;
		if(fw > 0)
			img.draw(Rect((bx, bar_y), (bx + fw, bar_y + bar_h)), bcol, nil, (0, 0));

		y += step;
	}
}

draw_chart(img: ref Image, w, h: int)
{
	cy0 := HERO_H + MID_H;
	cy1 := h - STAT_H;
	if(cy1 - cy0 < 90)
		return;

	# Header strip above chart
	img.text((14, cy0 + 4), c_ink, (0, 0), f_uibd, "Net Worth Over Time (NZD)");
	# Legend on right of chart title
	lx := w - 260;
	if(lx > 240){
		img.draw(Rect((lx, cy0 + 10), (lx + 12, cy0 + 13)), c_green, nil, (0, 0));
		img.text((lx + 16, cy0 + 4), c_muted, (0, 0), f_sm, "Total");
		img.draw(Rect((lx + 64, cy0 + 10), (lx + 76, cy0 + 13)), c_blue, nil, (0, 0));
		img.text((lx + 80, cy0 + 4), c_muted, (0, 0), f_sm, "Investments");
		img.draw(Rect((lx + 164, cy0 + 10), (lx + 176, cy0 + 13)), c_amber, nil, (0, 0));
		img.text((lx + 180, cy0 + 4), c_muted, (0, 0), f_sm, "Property");
	}

	pad_l := 16;
	pad_r := 82;
	pad_t := 26;
	pad_b := 26;
	r_plot = Rect((pad_l, cy0 + pad_t), (w - pad_r, cy1 - pad_b));
	if(r_plot.dx() < 80 || r_plot.dy() < 50)
		return;

	n := len snaps;
	if(n == 0){
		img.text((r_plot.min.x + 20, r_plot.min.y + 30), c_muted, (0, 0), f_ui, "No snapshots yet — click + Entry to add one.");
		return;
	}

	# Determine Y range (0 to max of total net worth or next milestone)
	ymax := 1000000.0;
	for(i := 0; i < n; i++){
		t := snap_total(snaps[i]);
		if(t > ymax) ymax = t;
	}
	# Include highest milestone target on y-axis
	for(m0 := 0; m0 < NMILESTONES; m0++){
		(nil, mt0) := milestone_nzd(m0);
		if(mt0 > ymax)
			ymax = mt0;
	}
	ymax *= 1.08;
	ymin := 0.0;
	yspan := ymax - ymin;

	pw := r_plot.dx();
	ph := r_plot.dy();

	# Y-axis gridlines
	nticks := 4;
	for(t := 0; t <= nticks; t++){
		gy := r_plot.min.y + (ph * t) / nticks;
		img.draw(Rect((r_plot.min.x, gy), (r_plot.max.x, gy + 1)), c_grid, nil, (0, 0));
		val := ymax - (yspan * real t) / real nticks;
		img.text((r_plot.max.x + 8, gy - f_sm.height / 2), c_muted, (0, 0), f_sm, fmt_short_nzd(val));
	}

	# Compute series screen points
	tpts := array[n] of Point;
	ipts := array[n] of Point;
	ppts := array[n] of Point;
	for(i = 0; i < n; i++){
		sx := r_plot.min.x;
		if(n > 1)
			sx = r_plot.min.x + (i * (pw - 1)) / (n - 1);
		else
			sx = r_plot.min.x + pw / 2;
		tpts[i] = Point(sx, val_to_y(snap_total(snaps[i]), ymin, yspan));
		ipts[i] = Point(sx, val_to_y(snap_investments(snaps[i]), ymin, yspan));
		ppts[i] = Point(sx, val_to_y(snap_property(snaps[i]), ymin, yspan));
	}

	# Soft fill under Total Net Worth curve
	for(i = 0; i < n - 1; i++){
		x0 := tpts[i].x; y0 := tpts[i].y;
		x1 := tpts[i + 1].x; y1 := tpts[i + 1].y;
		dx := x1 - x0;
		if(dx <= 0) continue;
		for(xx := x0; xx <= x1; xx++){
			yy := y0 + ((y1 - y0) * (xx - x0)) / dx;
			if(yy < r_plot.max.y)
				img.draw(Rect((xx, yy), (xx + 1, r_plot.max.y)), c_greenfil, nil, (0, 0));
		}
	}

	# Dashed milestone horizontal lines on chart (skip 2M NZD — too close to 1M EUR)
	mcols := array[] of { c_teal, c_green, c_blue, c_purple, c_green, c_red, c_amber };
	for(m := 0; m < NMILESTONES; m++){
		if(m == 4)
			continue;
		(mname, mtgt) := milestone_nzd(m);
		if(mtgt < ymin || mtgt > ymax)
			continue;
		my := val_to_y(mtgt, ymin, yspan);
		for(dx := r_plot.min.x; dx < r_plot.max.x; dx += 12){
			x2 := dx + 6;
			if(x2 > r_plot.max.x) x2 = r_plot.max.x;
			img.draw(Rect((dx, my), (x2, my + 1)), mcols[m], nil, (0, 0));
		}
		img.text((r_plot.min.x + 6, my - f_sm.height - 1), mcols[m], (0, 0), f_smbd, mname);
	}

	# Draw Property, Investments, and Total curves
	for(i = 0; i < n - 1; i++){
		img.line(ppts[i], ppts[i + 1], Draw->Enddisc, Draw->Enddisc, 0, c_amber, (0, 0));
		img.line(ipts[i], ipts[i + 1], Draw->Enddisc, Draw->Enddisc, 0, c_blue, (0, 0));
		img.line(tpts[i], tpts[i + 1], Draw->Enddisc, Draw->Enddisc, 1, c_green, (0, 0));
	}
	for(i = 0; i < n; i++){
		img.fillellipse(tpts[i], 3, 3, c_green, (0, 0));
		if(i == sel_idx){
			img.fillellipse(tpts[i], 5, 5, c_ink, (0, 0));
			img.fillellipse(tpts[i], 2, 2, c_bg, (0, 0));
		}
	}

	# Bottom axis border & date ticks
	img.draw(Rect((r_plot.min.x, r_plot.max.y), (r_plot.max.x, r_plot.max.y + 1)), c_border, nil, (0, 0));
	nxl := 6;
	if(n < nxl) nxl = n;
	last_x := -999;
	for(k := 0; k < nxl; k++){
		pi := 0;
		if(nxl > 1) pi = (k * (n - 1)) / (nxl - 1);
		xlbl := snaps[pi].date;
		lw := f_sm.width(xlbl);
		lx2 := tpts[pi].x - lw / 2;
		if(lx2 < r_plot.min.x) lx2 = r_plot.min.x;
		if(lx2 + lw > r_plot.max.x) lx2 = r_plot.max.x - lw;
		if(lx2 > last_x + 10){
			img.text((lx2, r_plot.max.y + 6), c_muted, (0, 0), f_sm, xlbl);
			last_x = lx2 + lw;
		}
	}

	# Hover crosshair + tooltip
	if(hover_idx >= 0 && hover_idx < n){
		hp := tpts[hover_idx];
		img.draw(Rect((hp.x, r_plot.min.y), (hp.x + 1, r_plot.max.y)), c_cross, nil, (0, 0));
		img.fillellipse(hp, 5, 5, c_green, (0, 0));
		img.fillellipse(hp, 2, 2, c_bg, (0, 0));

		s := snaps[hover_idx];
		l1 := sys->sprint("%s  —  Total %s", s.date, fmt_nzd(snap_total(s)));
		l2 := sys->sprint("Inv %s  |  Prop %s", fmt_short_nzd(snap_investments(s)), fmt_short_nzd(snap_property(s)));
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

draw_modal(img: ref Image, w, h: int)
{
	mw := 440;
	mh := 406;
	if(mw > w - 32) mw = w - 32;
	if(mh > h - 32) mh = h - 32;
	mx := (w - mw) / 2;
	my := (h - mh) / 2;
	r_dlg_box = Rect((mx, my), (mx + mw, my + mh));

	# Drop shadow + modal panel
	img.draw(Rect((mx + 4, my + 4), (mx + mw + 4, my + mh + 4)), c_border, nil, (0, 0));
	img.draw(r_dlg_box, c_bg, nil, (0, 0));
	img.border(r_dlg_box, 2, c_blue, (0, 0));

	# Title bar
	img.draw(Rect((mx + 2, my + 2), (mx + mw - 2, my + 34)), c_blue, nil, (0, 0));
	title := "Add Net Worth Snapshot";
	if(dlg_open == 2) title = "Edit Net Worth Snapshot";
	img.text((mx + 12, my + 9), c_bg, (0, 0), f_uibd, title);

	# 9 input rows (Date + 8 components)
	labels := array[] of {
		"Date (YYYY-MM-DD)", COMP_LABELS[0], COMP_LABELS[1],
		COMP_LABELS[2], COMP_LABELS[3], COMP_LABELS[4], COMP_LABELS[5],
		COMP_LABELS[6], COMP_LABELS[7],
	};
	y := my + 44;
	lx := mx + 14;
	ix := mx + 178;
	iw := mw - 192;
	for(i := 0; i < NDLG_FIELDS; i++){
		img.text((lx, y + 6), c_body, (0, 0), f_ui, labels[i]);
		ir := Rect((ix, y), (ix + iw, y + 28));
		r_dlg_inputs[i] = ir;
		bdr := c_border;
		bg := c_barbg;
		if(i == dlg_focus){
			bdr = c_blue;
			bg = c_bg;
		}
		img.draw(ir, bg, nil, (0, 0));
		img.border(ir, 1, bdr, (0, 0));
		val := dlg_fields[i];
		if(i == dlg_focus && dlg_sel_all && len val > 0){
			sw := f_ui.width(val);
			if(sw > ir.dx() - 16) sw = ir.dx() - 16;
			img.draw(Rect((ir.min.x + 6, ir.min.y + 4), (ir.min.x + 10 + sw, ir.max.y - 4)), c_bluebg, nil, (0, 0));
			img.text((ir.min.x + 8, ir.min.y + 6), c_ink, (0, 0), f_ui, val);
		} else {
			if(i == dlg_focus) val += "_";
			img.text((ir.min.x + 8, ir.min.y + 6), c_ink, (0, 0), f_ui, val);
		}
		y += 34;
	}

	if(dlg_err != "")
		img.text((mx + 14, y + 2), c_red, (0, 0), f_smbd, dlg_err);

	# Bottom buttons
	by := my + mh - 38;
	sw := f_uibd.width("Save") + 24;
	cw := f_uibd.width("Cancel") + 20;
	r_dlg_save   = draw_btn(img, mx + mw - 14 - sw, by, "Save", 1);
	r_dlg_cancel = draw_btn(img, r_dlg_save.min.x - 8 - cw, by, "Cancel", 0);
	if(dlg_open == 2 && len snaps > 1){
		dw := f_uibd.width("Delete") + 20;
		r_dlg_del = Rect((mx + 14, by), (mx + 14 + dw, by + 28));
		img.draw(r_dlg_del, c_redbg, nil, (0, 0));
		img.border(r_dlg_del, 1, c_red, (0, 0));
		img.text((r_dlg_del.min.x + 10, by + (28 - f_uibd.height) / 2), c_red, (0, 0), f_uibd, "Delete");
	} else {
		r_dlg_del = Rect((0, 0), (0, 0));
	}
}

draw_statusbar(img: ref Image, w, h: int)
{
	y0 := h - STAT_H;
	img.draw(Rect((0, y0), (w, h)), c_barbg, nil, (0, 0));
	img.draw(Rect((0, y0), (w, y0 + 1)), c_border, nil, (0, 0));

	ty := y0 + (STAT_H - f_sm.height) / 2;
	img.text((12, ty), c_muted, (0, 0), f_sm, status_msg);
	hint := "N: New   E: Edit   R: FX   Q: Quit";
	hw := f_sm.width(hint);
	if(12 + f_sm.width(status_msg) + 20 + hw < w)
		img.text((w - 12 - hw, ty), c_muted, (0, 0), f_sm, hint);
}

# --- CLI Self-Test (-t) ---

run_selftest()
{
	rates = ref FxRates(0.80, 0.50, 0.40, 0.40, 0.50, "test", 0);
	s := ref Snapshot("2026-12-01", 100000.0, 200000.0, 50000.0, 440000.0, 12000.0, -2000.0, 500000.0, 700000.0);
	snaps = array[] of { s };

	inv := snap_investments(s);
	prop := snap_property(s);
	tot := snap_total(s);
	if(inv != 800000.0 || prop != 1200000.0 || tot != 2000000.0){
		sys->fprint(sys->fildes(2), "FAIL: totals inv=%.0f prop=%.0f tot=%.0f\n", inv, prop, tot);
		raise "fail:test";
	}
	(m1, t1) := milestone_nzd(1);
	(m2, t2) := milestone_nzd(2);
	(m4, t4) := milestone_nzd(4);
	(m5, t5) := milestone_nzd(5);
	if(m1 != "1M AUD" || t1 != 1250000.0 || m2 != "1M USD" || t2 != 2000000.0 || m4 != "2M NZD" || t4 != 2000000.0 || m5 != "1M CHF" || t5 != 2000000.0){
		sys->fprint(sys->fildes(2), "FAIL: milestones got %s=%.0f %s=%.0f %s=%.0f %s=%.0f\n", m1, t1, m2, t2, m4, t4, m5, t5);
		raise "fail:test";
	}
	# Verify TSV round-trip
	tpath := "/tmp/networth_selftest.tsv";
	serr := save_data(tpath);
	if(serr != nil){
		sys->fprint(sys->fildes(2), "FAIL: save_data: %s\n", serr);
		raise "fail:test";
	}
	snaps = array[0] of ref Snapshot;
	if(!load_data(tpath) || len snaps != 1 || snap_total(snaps[0]) != 2000000.0){
		sys->remove(tpath);
		sys->fprint(sys->fildes(2), "FAIL: load_data round-trip\n");
		raise "fail:test";
	}
	sys->remove(tpath);
	sys->print("wm/networth: self-test passed (tot=%s, inv=%.0f%%, prop=%.0f%%, 1M AUD=%s, 1M USD=%s)\n",
		fmt_nzd(tot), (inv / tot) * 100.0, (prop / tot) * 100.0, fmt_nzd(t1), fmt_nzd(t2));
}
