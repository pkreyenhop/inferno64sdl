implement WmSpend;

#
# wm/spend — Westpac Bank & Credit Card CSV Transaction Classifier & FIRE Spending Analyzer
#
# Features:
#   - Auto-detects Westpac Bank (7-col, "Date") and Credit Card (8-col, "Process Date") CSVs
#   - Loads one or multiple CSVs together (e.g. Bank + CC) and persists loaded list
#   - First-match-wins JSON rule engine (/usr/inferno/lib/spend_rules.json or /lib/spend_rules.json)
#     supporting priority, amount_sign, match_any, match_all_groups, exclude_any
#   - Computes FIRE Annual & Monthly Spending (type == "expense" only), Savings Rate,
#     per-category Annualized & Last-Month spending, and filterable Transaction list
#   - 9P/Styx filesystem at /mnt/spend and loopback TCP 19950..19959 (/tmp/spend.addr):
#       /mnt/spend/annual_spend   Annualized FIRE spending (NZD)
#       /mnt/spend/monthly_spend  Monthly FIRE spending (NZD)
#       /mnt/spend/savings_rate   Savings rate (%)
#       /mnt/spend/summary        Key-value summary
#       /mnt/spend/categories     TSV per-category last-month, annual, total, pct, count
#       /mnt/spend/transactions   TSV classified transactions
#       /mnt/spend/ctl            Write: load <csv> | clear | reload | sync_improv
#       /mnt/spend/event          Blocking stream emitting "update\n"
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
include "readdir.m";
	readdir: Readdir;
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

WmSpend: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

MOUNT_PT:       con "/mnt/spend";
ADDR_FILE:      con "/tmp/spend.addr";
USER_RULES:     con "/usr/inferno/lib/spend_rules.json";
DEF_RULES:      con "/lib/spend_rules.json";
FILES_LIST:     con "/usr/inferno/lib/spend_files.txt";

# Layout
HERO_H: con 78;
TBAR_H: con 38;
HDR_H:  con 30;
ROW_H:  con 28;
STAT_H: con 28;
SB_W:   con 10;

# Palette (Neutral Modern Light)
C_BG:      con int 16rffffffff;
C_BARBG:   con int 16rf4f4f5ff;
C_HEROBG:  con int 16rf8fafcff;
C_HDRBG:   con int 16rf1f5f9ff;
C_ALTROW:  con int 16rfafafaff;
C_SELBG:   con int 16rdbeafeff;
C_BORDER:  con int 16rd4d4d8ff;
C_GRID:    con int 16re4e4e7ff;
C_TRACK:   con int 16re4e4e7ff;
C_INK:     con int 16r09090bff;
C_BODY:    con int 16r27272aff;
C_MUTED:   con int 16r71717aff;
C_BLUE:    con int 16r2563ebff;
C_BLUEBG:  con int 16rdbeafeff;
C_GREEN:   con int 16r16a34aff;
C_GREENBG: con int 16rdcfce7ff;
C_AMBER:   con int 16rd97706ff;
C_AMBERBG: con int 16rfef3c7ff;
C_RED:     con int 16rdc2626ff;
C_REDBG:   con int 16rfee2e2ff;
C_PURPLE:  con int 16r7c3aedff;

# 9P Qid paths
QROOT, QANNUAL, QMONTHLY, QSAVINGS, QSUMMARY, QCATEGORIES, QMONTHS, QCATMO, QYEARS, QTXNS, QCTL, QEVENT: con iota;
SPEND_FS_NAMES := array[] of {
	"", "annual_spend", "monthly_spend", "savings_rate",
	"summary", "categories", "monthly", "monthly_by_cat", "yearly", "transactions", "ctl", "event",
};

Rule: adt {
	priority: int;
	category: string;
	rtype: string;		# expense, income, transfer, investment, one_off, excluded
	amount_sign: string;	# "", "positive", "negative"
	match_any: array of string;
	match_groups: array of array of string;
	exclude_any: array of string;
};

Txn: adt {
	date: string;		# YYYY-MM-DD
	ym: string;		# YYYY-MM
	jdn: int;
	source: string;		# "Bank" or "CC"
	amount: real;		# negative=outflow, positive=inflow
	desc: string;		# display description
	search: string;		# combined search string
	category: string;
	rtype: string;
};

CatStat: adt {
	category: string;
	rtype: string;
	last_month_nzd: real;
	annual_nzd: real;
	total_nzd: real;
	pct: real;
	count: int;
};

PeriodStat: adt {
	period: string;		# "YYYY-MM" or "YYYY"
	income: real;
	expense: real;
	invest: real;
	oneoff: real;
	net: real;
	sav_pct: real;
	count: int;
};

FileEnt: adt {
	name: string;
	is_dir: int;
};

HdrCol: adt {
	r: Rect;
	col: int;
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

# Graphics resources
display: ref Display;
f_ui, f_uibd, f_sm, f_smbd, f_big, f_price: ref Font;
c_bg, c_barbg, c_herobg, c_hdrbg, c_altrow, c_selbg: ref Image;
c_border, c_grid, c_track, c_ink, c_body, c_muted: ref Image;
c_blue, c_bluebg, c_green, c_greenbg, c_amber, c_amberbg: ref Image;
c_red, c_redbg, c_purple: ref Image;

bufimg: ref Image;
bufw := 0;
bufh := 0;

# Rules & Data State
rules: array of ref Rule;
case_sensitive := 0;
default_cat := "Other / Misc";
default_type := "expense";

loaded_files: array of string;
txns: array of ref Txn;
cat_stats: array of ref CatStat;
month_stats: array of ref PeriodStat;
year_stats: array of ref PeriodStat;
cat_mo_grid: array of real;	# [ci * len month_stats + mi]
cm_order: array of int;		# sorted row indices into cat_stats for By Cat/Mo

min_date := "";
max_date := "";
last_month := "";
span_days := 0;
annual_factor := 1.0;

total_expense := 0.0;
total_income := 0.0;
total_invest := 0.0;
total_oneoff := 0.0;
fire_annual_spend := 0.0;
fire_monthly_spend := 0.0;
income_annual := 0.0;
savings_rate_pct := 0.0;

# UI State
active_tab := 0;	# 0=Categories, 1=Monthly, 2=By Cat/Mo, 3=Yearly, 4=Transactions
filter_cat := "";	# ""=all categories
filter_period := "";	# ""=all periods, else "YYYY-MM" or "YYYY"
scroll_y := 0;
scroll_x := 0;		# horizontal month column offset for By Cat/Mo view

# Column sort state per tab
cat_sort_col := -1;	# -1=default, 0=Cat, 1=Type, 2=LastMo, 3=Annual, 4=%Exp, 5=Txns
cat_sort_desc := 1;
mo_sort_col := 0;	# 0=Period, 1=Inc, 2=Exp, 3=Net, 4=Sav%, 5=Inv, 6=Txns
mo_sort_desc := 1;
yr_sort_col := 0;
yr_sort_desc := 1;
cm_sort_col := -1;	# -1=default, 0=Cat, 1+mi=month_stats[mi]
cm_sort_desc := 1;
txn_sort_col := 0;	# 0=Date, 1=Src, 2=Desc, 3=Cat, 4=Amount
txn_sort_desc := 1;

status_msg := "9P: /mnt/spend  |  Click + Load CSV (or press O) to load Bank / CC exports";

# Modal CSV File Picker State
dlg_open := 0;
dlg_dir := "/usr/inferno";
dlg_ents: array of ref FileEnt;
dlg_scroll := 0;

# Modal Reclassify / Learn Rule State
rc_open := 0;
rc_txn: ref Txn;
rc_kw := "";
rc_sel_all := 0;
rc_sel_rule := 0;
rc_scroll := 0;
rc_err := "";

# Hit Rects
r_btn_load, r_btn_clear, r_btn_sync: Rect;
r_tab_cat, r_tab_mo, r_tab_cm, r_tab_yr, r_tab_txn, r_clear_flt: Rect;
r_table: Rect;
hdr_cols: array of HdrCol;
r_dlg_box, r_dlg_home, r_dlg_tmp, r_dlg_root, r_dlg_list, r_dlg_cancel: Rect;
r_rc_box, r_rc_kw, r_rc_list, r_rc_save, r_rc_cancel: Rect;
r_rc_cats: array of Rect;

# 9P/Styx State
spendsrv: ref Styxserver;
syncc: chan of string;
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
	json = load JSON JSON->PATH;
	readdir = load Readdir Readdir->PATH;
	if(bufio == nil || json == nil){
		sys->fprint(sys->fildes(2), "wm/spend: cannot load bufio/json\n");
		raise "fail:load";
	}
	json->init(bufio);

	loaded_files = array[0] of string;
	txns = array[0] of ref Txn;
	cat_stats = array[0] of ref CatStat;
	month_stats = array[0] of ref PeriodStat;
	year_stats = array[0] of ref PeriodStat;
	cat_mo_grid = array[0] of real;
	cm_order = array[0] of int;
	hdr_cols = array[0] of HdrCol;
	r_rc_cats = array[0] of Rect;
	load_rules();

	if(argv != nil && tl argv != nil && hd tl argv == "-t"){
		run_selftest();
		return;
	}

	# Rule 1: Isolate process group & namespace
	sys->pctl(Sys->NEWPGRP | Sys->FORKNS, nil);

	draw = load Draw Draw->PATH;
	wmclient = load Wmclient Wmclient->PATH;
	if(draw == nil || wmclient == nil){
		sys->fprint(sys->fildes(2), "wm/spend: cannot load draw/wmclient\n");
		raise "fail:load";
	}
	wmclient->init();
	if(ctxt == nil)
		ctxt = wmclient->makedrawcontext();
	if(ctxt == nil){
		sys->fprint(sys->fildes(2), "wm/spend: no draw context\n");
		raise "fail:nodraw";
	}
	display = ctxt.display;
	init_resources();

	# Load CSVs passed on command line, or restore saved file list
	if(argv != nil && tl argv != nil){
		for(l := tl argv; l != nil; l = tl l)
			add_csv_file(hd l, 0);
		save_files_list();
	} else {
		restore_files_list();
	}
	recompute_metrics();

	win := wmclient->window(ctxt, "Spending & Savings Classifier — /mnt/spend", Wmclient->Appl);
	sz := win.displayr.size();
	ww := 960;
	wh := 680;
	if(ww > sz.x - 40) ww = sz.x - 40;
	if(wh > sz.y - 60) wh = sz.y - 60;
	if(ww < 720) ww = 720;
	if(wh < 480) wh = 480;
	win.reshape(((0, 0), (ww, wh)));
	win.onscreen("place");
	win.startinput("kbd" :: "ptr" :: nil);

	redraw(win);

	(srv, navc, reqc) := start_spendfs(MOUNT_PT);
	spendsrv = srv;
	syncc = chan of string;

	prev_b := 0;
	for(;;) alt {
	ctl := <-win.ctl or
	ctl = <-win.ctxt.ctl =>
		if(ctl == "exit"){
			shutdown_spendfs(MOUNT_PT);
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

	smsg := <-syncc =>
		status_msg = smsg;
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
		if(b & 8){
			if(rc_open){
				rc_scroll -= 32;
				if(rc_scroll < 0) rc_scroll = 0;
			} else if(dlg_open){
				dlg_scroll -= 52;
				if(dlg_scroll < 0) dlg_scroll = 0;
			} else {
				scroll_y -= ROW_H * 3;
				clamp_scroll(win);
			}
			redraw(win);
		} else if(b & 16){
			if(rc_open){
				rc_scroll += 32;
				rows := (len rules + 1) / 2;
				maxr := rows * 30 - r_rc_list.dy();
				if(maxr < 0) maxr = 0;
				if(rc_scroll > maxr) rc_scroll = maxr;
			} else if(dlg_open){
				dlg_scroll += 52;
				maxd := len dlg_ents * 26 - r_dlg_list.dy();
				if(maxd < 0) maxd = 0;
				if(dlg_scroll > maxd) dlg_scroll = maxd;
			} else {
				scroll_y += ROW_H * 3;
				clamp_scroll(win);
			}
			redraw(win);
		} else if((b & 1) && !(prev_b & 1)){
			handle_click(win, srv, lx, ly);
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

	c_bg      = display.color(C_BG);
	c_barbg   = display.color(C_BARBG);
	c_herobg  = display.color(C_HEROBG);
	c_hdrbg   = display.color(C_HDRBG);
	c_altrow  = display.color(C_ALTROW);
	c_selbg   = display.color(C_SELBG);
	c_border  = display.color(C_BORDER);
	c_grid    = display.color(C_GRID);
	c_track   = display.color(C_TRACK);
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
	c_purple  = display.color(C_PURPLE);
}

load_font(path: string): ref Font
{
	f := Font.open(display, path);
	if(f != nil) return f;
	f = Font.open(display, "/fonts/vera/vera/vera.14.font");
	if(f != nil) return f;
	return Font.open(display, "*default*");
}

# --- String, Date & Math Helpers ---

toupper(s: string): string
{
	out := "";
	for(i := 0; i < len s; i++){
		c := s[i];
		if(c >= 'a' && c <= 'z') c = c - 'a' + 'A';
		out[len out] = c;
	}
	return out;
}

trim_str(s: string): string
{
	a := 0; b := len s;
	while(a < b && (s[a] == ' ' || s[a] == '\t' || s[a] == '\r' || s[a] == '\n')) a++;
	while(b > a && (s[b-1] == ' ' || s[b-1] == '\t' || s[b-1] == '\r' || s[b-1] == '\n')) b--;
	return s[a:b];
}

contains_sub(hay, needle: string): int
{
	nh := len hay;
	nn := len needle;
	if(nn == 0) return 1;
	if(nn > nh) return 0;
	for(i := 0; i <= nh - nn; i++){
		ok := 1;
		for(j := 0; j < nn; j++){
			if(hay[i + j] != needle[j]){
				ok = 0;
				break;
			}
		}
		if(ok) return 1;
	}
	return 0;
}

rround(x: real): real
{
	return real (big x);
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
	if(neg) return "-$" + out;
	return "$" + out;
}

fmt_nzd2(v: real): string
{
	neg := 0;
	if(v < 0.0){ neg = 1; v = -v; }
	s := sys->sprint("%.2f", v);
	if(neg) return "-$" + s;
	return "$" + s;
}

clipstr(s: string, f: ref Font, maxw: int): string
{
	if(f.width(s) <= maxw)
		return s;
	n := len s;
	while(n > 1 && f.width(s[0:n] + "..") > maxw)
		n--;
	return s[0:n] + "..";
}

# Gregorian calendar date to Julian Day Number
ymd_to_jdn(y, m, d: int): int
{
	a := (14 - m) / 12;
	yy := y + 4800 - a;
	mm := m + 12 * a - 3;
	return d + (153 * mm + 2) / 5 + 365 * yy + yy / 4 - yy / 100 + yy / 400 - 32045;
}

# Parse DD/MM/YYYY or YYYY-MM-DD -> (ymd, ym, jdn, ok)
parse_date(raw: string): (string, string, int, int)
{
	s := trim_str(raw);
	if(len s < 8) return ("", "", 0, 0);
	y := 0; m := 0; d := 0;
	if(len s >= 10 && s[4] == '-' && s[7] == '-'){
		y = int s[0:4];
		m = int s[5:7];
		d = int s[8:10];
	} else {
		# DD/MM/YYYY (or D/M/YYYY)
		(nf, fl) := sys->tokenize(s, "/");
		if(nf < 3) return ("", "", 0, 0);
		d = int hd fl;
		m = int hd tl fl;
		y = int hd tl tl fl;
		if(y < 100) y += 2000;
	}
	if(y < 1990 || y > 2100 || m < 1 || m > 12 || d < 1 || d > 31)
		return ("", "", 0, 0);
	ymd := sys->sprint("%04d-%02d-%02d", y, m, d);
	ym := sys->sprint("%04d-%02d", y, m);
	return (ymd, ym, ymd_to_jdn(y, m, d), 1);
}

# --- JSON Rule Engine ---

jstr(obj: ref JValue, key: string): string
{
	if(obj == nil) return "";
	v := obj.get(key);
	if(v == nil) return "";
	pick vv := v { String => return vv.s; * => return ""; }
}

jint(obj: ref JValue, key: string): int
{
	if(obj == nil) return 0;
	v := obj.get(key);
	if(v == nil) return 0;
	pick vv := v { Int => return int vv.value; Real => return int vv.value; * => return 0; }
}

jstr_arr(obj: ref JValue, key: string, up: int): array of string
{
	if(obj == nil) return array[0] of string;
	v := obj.get(key);
	if(v == nil) return array[0] of string;
	pick va := v {
	Array =>
		out := array[len va.a] of string;
		cnt := 0;
		for(i := 0; i < len va.a; i++){
			pick el := va.a[i] {
			String =>
				if(up) out[cnt++] = toupper(el.s);
				else out[cnt++] = el.s;
			}
		}
		return out[0:cnt];
	* =>
		return array[0] of string;
	}
}

jgroups_arr(obj: ref JValue, key: string, up: int): array of array of string
{
	if(obj == nil) return array[0] of array of string;
	v := obj.get(key);
	if(v == nil) return array[0] of array of string;
	pick va := v {
	Array =>
		out := array[len va.a] of array of string;
		cnt := 0;
		for(i := 0; i < len va.a; i++){
			pick ga := va.a[i] {
			Array =>
				grp := array[len ga.a] of string;
				gc := 0;
				for(j := 0; j < len ga.a; j++){
					pick el := ga.a[j] {
					String =>
						if(up) grp[gc++] = toupper(el.s);
						else grp[gc++] = el.s;
					}
				}
				if(gc > 0) out[cnt++] = grp[0:gc];
			}
		}
		return out[0:cnt];
	* =>
		return array[0] of array of string;
	}
}

load_rules()
{
	ib := bufio->open(USER_RULES, Bufio->OREAD);
	if(ib != nil){
		ib.close();
		load_rules_from(USER_RULES);
		return;
	}
	load_rules_from(DEF_RULES);
}

load_rules_from(path: string)
{
	ib := bufio->open(path, Bufio->OREAD);
	if(ib == nil){
		rules = array[0] of ref Rule;
		return;
	}
	(jv, err) := json->readjson(ib);
	ib.close();
	if(err != nil || jv == nil){
		rules = array[0] of ref Rule;
		return;
	}
	cs := jv.get("case_sensitive");
	case_sensitive = (cs != nil && cs.istrue());
	dc := jstr(jv, "default_category");
	if(dc != "") default_cat = dc;
	dt := jstr(jv, "default_type");
	if(dt != "") default_type = dt;

	up := !case_sensitive;
	rv := jv.get("rules");
	if(rv == nil){
		rules = array[0] of ref Rule;
		return;
	}
	pick ra := rv {
	Array =>
		out := array[len ra.a] of ref Rule;
		cnt := 0;
		for(i := 0; i < len ra.a; i++){
			ro := ra.a[i];
			pri := jint(ro, "priority");
			cat := jstr(ro, "category");
			rt := jstr(ro, "type");
			sgn := jstr(ro, "amount_sign");
			ma := jstr_arr(ro, "match_any", up);
			mg := jgroups_arr(ro, "match_all_groups", up);
			ex := jstr_arr(ro, "exclude_any", up);
			if(cat != "")
				out[cnt++] = ref Rule(pri, cat, rt, sgn, ma, mg, ex);
		}
		rules = out[0:cnt];
		# Sort ascending by priority
		for(i = 0; i < len rules; i++){
			for(j := i + 1; j < len rules; j++){
				if(rules[j].priority < rules[i].priority){
					tmp := rules[i]; rules[i] = rules[j]; rules[j] = tmp;
				}
			}
		}
	* =>
		rules = array[0] of ref Rule;
	}
}

classify(search: string, amount: real): (string, string)
{
	hay := search;
	if(!case_sensitive)
		hay = toupper(search);

	for(i := 0; i < len rules; i++){
		r := rules[i];
		# Amount sign filter
		if(r.amount_sign == "positive" && amount <= 0.0)
			continue;
		if(r.amount_sign == "negative" && amount >= 0.0)
			continue;

		# Check match_any or match_all_groups
		matched := 0;
		for(k := 0; k < len r.match_any; k++){
			if(contains_sub(hay, r.match_any[k])){
				matched = 1;
				break;
			}
		}
		if(!matched && len r.match_groups > 0){
			for(g := 0; g < len r.match_groups; g++){
				grp := r.match_groups[g];
				all_ok := 1;
				for(k = 0; k < len grp; k++){
					if(!contains_sub(hay, grp[k])){
						all_ok = 0;
						break;
					}
				}
				if(all_ok){
					matched = 1;
					break;
				}
			}
		}
		if(!matched)
			continue;

		# Check exclude_any
		excluded := 0;
		for(k = 0; k < len r.exclude_any; k++){
			if(contains_sub(hay, r.exclude_any[k])){
				excluded = 1;
				break;
			}
		}
		if(excluded)
			continue;

		return (r.category, r.rtype);
	}
	return (default_cat, default_type);
}

# --- Rule Learning & JSON Persistence ---

json_escape(s: string): string
{
	out := "";
	for(i := 0; i < len s; i++){
		c := s[i];
		case c {
		'"'  => out += "\\\"";
		'\\' => out += "\\\\";
		'\n' => out += "\\n";
		'\r' => out += "\\r";
		'\t' => out += "\\t";
		*    => out[len out] = c;
		}
	}
	return out;
}

format_jstr_arr(a: array of string): string
{
	out := "[";
	for(i := 0; i < len a; i++){
		if(i > 0) out += ", ";
		out += "\"" + json_escape(a[i]) + "\"";
	}
	out += "]";
	return out;
}

serialize_rules(): string
{
	cs_s := "false";
	if(case_sensitive) cs_s = "true";
	out := "{\n";
	out += "  \"version\": 1,\n";
	out += "  \"case_sensitive\": " + cs_s + ",\n";
	out += "  \"default_category\": \"" + json_escape(default_cat) + "\",\n";
	out += "  \"default_type\": \"" + json_escape(default_type) + "\",\n";
	out += "  \"rules\": [\n";
	for(i := 0; i < len rules; i++){
		r := rules[i];
		out += "    {\n";
		out += sys->sprint("      \"priority\": %d,\n", r.priority);
		out += "      \"category\": \"" + json_escape(r.category) + "\",\n";
		out += "      \"type\": \"" + json_escape(r.rtype) + "\",\n";
		sgn := r.amount_sign;
		if(sgn == "") sgn = "any";
		out += "      \"amount_sign\": \"" + json_escape(sgn) + "\",\n";
		if(len r.exclude_any > 0)
			out += "      \"exclude_any\": " + format_jstr_arr(r.exclude_any) + ",\n";
		if(len r.match_groups > 0){
			out += "      \"match_all_groups\": [";
			for(g := 0; g < len r.match_groups; g++){
				if(g > 0) out += ", ";
				out += format_jstr_arr(r.match_groups[g]);
			}
			out += "],\n";
		}
		out += "      \"match_any\": " + format_jstr_arr(r.match_any) + "\n";
		if(i + 1 < len rules)
			out += "    },\n";
		else
			out += "    }\n";
	}
	out += "  ]\n";
	out += "}\n";
	return out;
}

save_rules_to(path: string): string
{
	fd := sys->create(path, Sys->OWRITE, 8r664);
	if(fd == nil)
		return sys->sprint("cannot write %s: %r", path);
	b := array of byte serialize_rules();
	if(sys->write(fd, b, len b) != len b)
		return sys->sprint("short write %s: %r", path);
	return nil;
}

str_ends_ci(s, suf: string): int
{
	if(len s < len suf) return 0;
	return toupper(s[len s - len suf:]) == toupper(suf);
}

suggest_keyword(desc: string): string
{
	s := trim_str(desc);
	# Strip common bank/CC transaction suffixes
	sufs := array[] of {
		" - BILL PAYMENT", " - EFTPOS TRANSACTION", " - DIRECT CREDIT",
		" - DIRECT DEBIT", " - AUTOMATIC PAYMENT", " - ONLINE BANKING",
		" - PAYMENT", " - TELLER", " - ATM",
	};
	for(i := 0; i < len sufs; i++){
		if(str_ends_ci(s, sufs[i])){
			s = trim_str(s[0:len s - len sufs[i]]);
			break;
		}
	}
	# Strip glued leading 3..6 digit prefix when directly followed by a letter (e.g. 3711Wellington Water)
	nd := 0;
	while(nd < len s && s[nd] >= '0' && s[nd] <= '9')
		nd++;
	if(nd >= 3 && nd <= 6 && nd < len s && ((s[nd] >= 'A' && s[nd] <= 'Z') || (s[nd] >= 'a' && s[nd] <= 'z')))
		s = s[nd:];
	# Collapse repeated whitespace
	clean := "";
	prev_sp := 0;
	for(i = 0; i < len s; i++){
		ch := s[i];
		if(ch == ' ' || ch == '\t'){
			if(!prev_sp){
				clean[len clean] = ' ';
				prev_sp = 1;
			}
		} else {
			clean[len clean] = ch;
			prev_sp = 0;
		}
	}
	s = trim_str(clean);
	# Strip trailing 3-letter country codes
	ccs := array[] of { " NZL", " AUS", " USA", " GBR", " HKG", " SGP" };
	for(i = 0; i < len ccs; i++){
		if(str_ends_ci(s, ccs[i])){
			s = trim_str(s[0:len s - len ccs[i]]);
			break;
		}
	}
	if(!case_sensitive)
		s = toupper(s);
	return s;
}

arr_has_str(a: array of string, s: string): int
{
	for(i := 0; i < len a; i++)
		if(a[i] == s) return 1;
	return 0;
}

arr_add_str(a: array of string, s: string): array of string
{
	if(arr_has_str(a, s)) return a;
	na := array[len a + 1] of string;
	if(len a > 0) na[0:] = a;
	na[len a] = s;
	return na;
}

arr_rm_str(a: array of string, s: string): array of string
{
	if(!arr_has_str(a, s)) return a;
	na := array[len a] of string;
	k := 0;
	for(i := 0; i < len a; i++)
		if(a[i] != s) na[k++] = a[i];
	return na[0:k];
}

count_kw_matches(kw: string): int
{
	q := trim_str(kw);
	if(q == "") return 0;
	if(!case_sensitive) q = toupper(q);
	cnt := 0;
	for(i := 0; i < len txns; i++){
		hay := txns[i].search;
		if(!case_sensitive) hay = toupper(hay);
		if(contains_sub(hay, q)) cnt++;
	}
	return cnt;
}

learn_rule(kw: string, target_idx: int, sample: ref Txn, save_path: string): (int, string)
{
	q := trim_str(kw);
	if(q == "")
		return (0, "Keyword cannot be empty");
	if(target_idx < 0 || target_idx >= len rules)
		return (0, "Select a target category");
	if(!case_sensitive)
		q = toupper(q);

	target := rules[target_idx];
	# Remove exact keyword from any other rule so it is not shadowed
	for(i := 0; i < len rules; i++){
		if(i != target_idx)
			rules[i].match_any = arr_rm_str(rules[i].match_any, q);
	}
	target.exclude_any = arr_rm_str(target.exclude_any, q);
	target.match_any = arr_add_str(target.match_any, q);

	# Ensure sample transaction actually lands in target (add exclude_any to any higher-priority interceptor)
	if(sample != nil){
		if(target.amount_sign == "negative" && sample.amount > 0.0)
			target.amount_sign = "any";
		else if(target.amount_sign == "positive" && sample.amount < 0.0)
			target.amount_sign = "any";
		for(pass := 0; pass < 4; pass++){
			(got_cat, nil) := classify(sample.search, sample.amount);
			if(got_cat == target.category)
				break;
			did_fix := 0;
			for(j := 0; j < len rules; j++){
				if(j == target_idx) continue;
				if(rules[j].category == got_cat && rules[j].priority <= target.priority){
					rules[j].exclude_any = arr_add_str(rules[j].exclude_any, q);
					did_fix = 1;
					break;
				}
			}
			if(!did_fix) break;
		}
	}

	if(save_path != ""){
		serr := save_rules_to(save_path);
		if(serr != nil)
			return (0, serr);
	}

	changed := 0;
	for(i = 0; i < len txns; i++){
		(nc, nt) := classify(txns[i].search, txns[i].amount);
		if(txns[i].category != nc || txns[i].rtype != nt){
			txns[i].category = nc;
			txns[i].rtype = nt;
			changed++;
		}
	}
	recompute_metrics();
	return (changed, nil);
}

open_reclassify(t: ref Txn)
{
	if(t == nil || len rules == 0) return;
	rc_open = 1;
	rc_txn = t;
	rc_kw = suggest_keyword(t.desc);
	rc_sel_all = (len rc_kw > 0);
	rc_scroll = 0;
	rc_err = "";
	rc_sel_rule = 0;
	for(i := 0; i < len rules; i++){
		if(rules[i].category == t.category){
			rc_sel_rule = i;
			break;
		}
	}
	# If currently on catch-all (priority 999 / Other), default selection to first expense rule
	if(rc_sel_rule < len rules && rules[rc_sel_rule].priority >= 900){
		for(i = 0; i < len rules; i++){
			if(rules[i].rtype == "expense" && rules[i].priority < 900){
				rc_sel_rule = i;
				break;
			}
		}
	}
}

commit_reclassify(srv: ref Styxserver): int
{
	(cnt, err) := learn_rule(rc_kw, rc_sel_rule, rc_txn, USER_RULES);
	if(err != nil){
		rc_err = err;
		return 0;
	}
	cat := rules[rc_sel_rule].category;
	status_msg = sys->sprint("Learned '%s' -> %s (%d txns updated, saved to %s)",
		trim_str(rc_kw), cat, cnt, USER_RULES);
	emit_event(srv, "update\n");
	rc_open = 0;
	rc_err = "";
	return 1;
}

# --- RFC-4180 CSV Parser & Westpac Auto-Detection ---

parse_csv_line(line: string): array of string
{
	# Strip trailing CR/LF
	n := len line;
	while(n > 0 && (line[n-1] == '\n' || line[n-1] == '\r'))
		n--;
	line = line[0:n];

	acc: list of string;
	i := 0;
	for(;;){
		field := "";
		if(i < n && line[i] == '"'){
			i++;
			while(i < n){
				if(line[i] == '"'){
					if(i + 1 < n && line[i + 1] == '"'){
						field[len field] = '"';
						i += 2;
					} else {
						i++;
						break;
					}
				} else {
					field[len field] = line[i];
					i++;
				}
			}
			while(i < n && line[i] != ',')
				i++;
		} else {
			while(i < n && line[i] != ','){
				field[len field] = line[i];
				i++;
			}
		}
		acc = field :: acc;
		if(i < n && line[i] == ',')
			i++;
		else
			break;
	}
	cnt := len acc;
	out := array[cnt] of string;
	for(k := cnt - 1; k >= 0; k--){
		out[k] = hd acc;
		acc = tl acc;
	}
	return out;
}

strip_bom(s: string): string
{
	if(len s > 0 && s[0] == 16rfeff)
		return s[1:];
	return s;
}

col_get(cols: array of string, idx: int): string
{
	if(idx < 0 || idx >= len cols)
		return "";
	return cols[idx];
}

load_csv_txns(path: string): (array of ref Txn, string, string)
{
	ib := bufio->open(path, Bufio->OREAD);
	if(ib == nil)
		return (nil, "", sys->sprint("cannot open %s: %r", path));

	hdr_line := ib.gets('\n');
	if(hdr_line == nil){
		ib.close();
		return (nil, "", "empty CSV file");
	}
	hdr := parse_csv_line(strip_bom(hdr_line));
	if(len hdr < 4){
		ib.close();
		return (nil, "", "unrecognized CSV header");
	}
	h0 := toupper(trim_str(hdr[0]));
	is_cc := 0;
	src_lbl := "Bank";
	if(h0 == "PROCESS DATE"){
		is_cc = 1;
		src_lbl = "CC";
	} else if(h0 == "DATE"){
		is_cc = 0;
		src_lbl = "Bank";
	} else {
		ib.close();
		return (nil, "", "unsupported CSV header: " + hdr[0]);
	}

	acc: list of ref Txn;
	while((line := ib.gets('\n')) != nil){
		if(trim_str(line) == "")
			continue;
		cols := parse_csv_line(line);
		if(len cols < 4)
			continue;

		amt := real trim_str(col_get(cols, 1));
		other := col_get(cols, 2);
		raw_date := "";
		search := "";
		disp := "";

		if(is_cc){
			# Process Date(0), Amount(1), Other Party(2), Credit Plan Name(3), Transaction Date(4)
			plan := col_get(cols, 3);
			raw_date = trim_str(col_get(cols, 4));
			if(raw_date == "") raw_date = trim_str(col_get(cols, 0));
			search = other + " | " + plan + " ";
			disp = trim_str(other);
			if(disp == "") disp = trim_str(plan);
		} else {
			# Date(0), Amount(1), Other Party(2), Description(3), Reference(4), Particulars(5)
			desc := col_get(cols, 3);
			part := col_get(cols, 5);
			raw_date = trim_str(col_get(cols, 0));
			search = other + " | " + desc + " | " + part + " ";
			disp = trim_str(other);
			if(trim_str(desc) != ""){
				if(disp != "") disp += " - " + trim_str(desc);
				else disp = trim_str(desc);
			}
		}

		(ymd, ym, jdn, ok) := parse_date(raw_date);
		if(!ok)
			continue;

		(cat, rtype) := classify(search, amt);
		acc = ref Txn(ymd, ym, jdn, src_lbl, amt, disp, search, cat, rtype) :: acc;
	}
	ib.close();

	n := len acc;
	out := array[n] of ref Txn;
	for(i := n - 1; i >= 0; i--){
		out[i] = hd acc;
		acc = tl acc;
	}
	return (out, src_lbl, nil);
}

add_csv_file(path: string, save: int): string
{
	# Avoid loading the exact same file twice
	for(i := 0; i < len loaded_files; i++)
		if(loaded_files[i] == path)
			return "already loaded: " + path;

	(nt, src, err) := load_csv_txns(path);
	if(err != nil)
		return err;

	# Append path
	nf := len loaded_files;
	nlf := array[nf + 1] of string;
	if(nf > 0) nlf[0:] = loaded_files;
	nlf[nf] = path;
	loaded_files = nlf;

	# Append txns
	ot := len txns;
	comb := array[ot + len nt] of ref Txn;
	if(ot > 0) comb[0:] = txns;
	if(len nt > 0) comb[ot:] = nt;
	txns = comb;

	if(save)
		save_files_list();
	status_msg = sys->sprint("Loaded %d %s txns from %s", len nt, src, base_of_path(path));
	return nil;
}

save_files_list()
{
	fd := sys->create(FILES_LIST, Sys->OWRITE, 8r664);
	if(fd == nil) return;
	out := "";
	for(i := 0; i < len loaded_files; i++)
		out += loaded_files[i] + "\n";
	b := array of byte out;
	sys->write(fd, b, len b);
}

restore_files_list()
{
	ib := bufio->open(FILES_LIST, Bufio->OREAD);
	if(ib == nil) return;
	while((line := ib.gets('\n')) != nil){
		p := trim_str(line);
		if(p != "")
			add_csv_file(p, 0);
	}
	ib.close();
}

clear_all_data()
{
	loaded_files = array[0] of string;
	txns = array[0] of ref Txn;
	cat_stats = array[0] of ref CatStat;
	month_stats = array[0] of ref PeriodStat;
	year_stats = array[0] of ref PeriodStat;
	cat_mo_grid = array[0] of real;
	cm_order = array[0] of int;
	filter_cat = "";
	filter_period = "";
	scroll_y = 0;
	scroll_x = 0;
	save_files_list();
	recompute_metrics();
	status_msg = "Cleared — click + Load CSV (or press O) to load Bank / CC CSVs";
}

# --- Metrics & Category Aggregation ---

recompute_metrics()
{
	n := len txns;
	min_date = ""; max_date = ""; last_month = "";
	span_days = 0; annual_factor = 1.0;
	total_expense = 0.0; total_income = 0.0; total_invest = 0.0; total_oneoff = 0.0;
	fire_annual_spend = 0.0; fire_monthly_spend = 0.0;
	income_annual = 0.0; savings_rate_pct = 0.0;

	if(n == 0){
		cat_stats = array[0] of ref CatStat;
		return;
	}

	# Sort transactions newest-first for display
	for(i := 0; i < n; i++){
		for(j := i + 1; j < n; j++){
			if(txns[j].date > txns[i].date){
				tmp := txns[i]; txns[i] = txns[j]; txns[j] = tmp;
			}
		}
	}

	min_j := txns[0].jdn;
	max_j := txns[0].jdn;
	min_date = txns[0].date;
	max_date = txns[0].date;
	last_month = txns[0].ym;

	for(i = 0; i < n; i++){
		t := txns[i];
		if(t.jdn < min_j){ min_j = t.jdn; min_date = t.date; }
		if(t.jdn > max_j){ max_j = t.jdn; max_date = t.date; }
		if(t.ym > last_month) last_month = t.ym;
	}
	span_days = max_j - min_j + 1;
	if(span_days < 1) span_days = 1;
	annual_factor = 365.25 / real span_days;

	# Aggregate per category
	acc := array[32] of ref CatStat;
	nc := 0;

	for(i = 0; i < n; i++){
		t := txns[i];
		# Sign convention for category magnitude:
		# expenses / investments / one_off / excluded / transfer -> net outflow (-amount)
		# income -> net inflow (+amount)
		val := -t.amount;
		if(t.rtype == "income")
			val = t.amount;

		case t.rtype {
		"expense"    => total_expense += (-t.amount);
		"income"     => total_income += t.amount;
		"investment" => total_invest += (-t.amount);
		"one_off"    => total_oneoff += (-t.amount);
		}

		idx := -1;
		for(k := 0; k < nc; k++){
			if(acc[k].category == t.category){
				idx = k;
				break;
			}
		}
		if(idx < 0){
			if(nc >= len acc){
				na := array[len acc * 2] of ref CatStat;
				na[0:] = acc;
				acc = na;
			}
			idx = nc++;
			acc[idx] = ref CatStat(t.category, t.rtype, 0.0, 0.0, 0.0, 0.0, 0);
		}
		cs := acc[idx];
		cs.total_nzd += val;
		if(t.ym == last_month)
			cs.last_month_nzd += val;
		cs.count++;
	}

	fire_annual_spend = rround(total_expense * annual_factor);
	fire_monthly_spend = rround(fire_annual_spend / 12.0);
	income_annual = rround(total_income * annual_factor);
	if(total_income > 0.0)
		savings_rate_pct = ((total_income - total_expense) / total_income) * 100.0;

	for(i = 0; i < nc; i++){
		cs := acc[i];
		cs.annual_nzd = rround(cs.total_nzd * annual_factor);
		if(cs.rtype == "expense" && total_expense > 0.0)
			cs.pct = (cs.total_nzd / total_expense) * 100.0;
	}

	# Sort: expenses first (descending by annual_nzd), then income/investment/one_off/transfer/excluded
	for(i = 0; i < nc; i++){
		for(j := i + 1; j < nc; j++){
			if(cat_comes_before(acc[j], acc[i])){
				tmp := acc[i]; acc[i] = acc[j]; acc[j] = tmp;
			}
		}
	}
	cat_stats = acc[0:nc];
	sort_cat_stats();
	month_stats = build_period_stats(1);
	sort_period_stats(month_stats, mo_sort_col, mo_sort_desc);
	year_stats = build_period_stats(0);
	sort_period_stats(year_stats, yr_sort_col, yr_sort_desc);
	build_cat_mo_grid();
}

absr(x: real): real
{
	if(x < 0.0) return -x;
	return x;
}

sort_cat_stats()
{
	n := len cat_stats;
	for(i := 0; i < n; i++){
		for(j := i + 1; j < n; j++){
			a := cat_stats[j];
			b := cat_stats[i];
			before := 0;
			case cat_sort_col {
			-1 => before = cat_comes_before(a, b);
			0  => if(cat_sort_desc) before = (a.category > b.category); else before = (a.category < b.category);
			1  => if(cat_sort_desc) before = (a.rtype > b.rtype); else before = (a.rtype < b.rtype);
			2  => if(cat_sort_desc) before = (a.last_month_nzd > b.last_month_nzd); else before = (a.last_month_nzd < b.last_month_nzd);
			3  => if(cat_sort_desc) before = (a.annual_nzd > b.annual_nzd); else before = (a.annual_nzd < b.annual_nzd);
			4  => if(cat_sort_desc) before = (a.pct > b.pct); else before = (a.pct < b.pct);
			5  => if(cat_sort_desc) before = (a.count > b.count); else before = (a.count < b.count);
			}
			if(before){
				cat_stats[i] = a;
				cat_stats[j] = b;
			}
		}
	}
}

sort_period_stats(stats: array of ref PeriodStat, col, desc: int)
{
	n := len stats;
	for(i := 0; i < n; i++){
		for(j := i + 1; j < n; j++){
			a := stats[j];
			b := stats[i];
			before := 0;
			case col {
			0 => if(desc) before = (a.period > b.period); else before = (a.period < b.period);
			1 => if(desc) before = (a.income > b.income); else before = (a.income < b.income);
			2 => if(desc) before = (a.expense > b.expense); else before = (a.expense < b.expense);
			3 => if(desc) before = (a.net > b.net); else before = (a.net < b.net);
			4 => if(desc) before = (a.sav_pct > b.sav_pct); else before = (a.sav_pct < b.sav_pct);
			5 => if(desc) before = (a.invest > b.invest); else before = (a.invest < b.invest);
			6 => if(desc) before = (a.count > b.count); else before = (a.count < b.count);
			}
			if(before){
				stats[i] = a;
				stats[j] = b;
			}
		}
	}
}

sort_cm_order()
{
	nc := len cat_stats;
	nm := len month_stats;
	cm_order = array[nc] of int;
	for(i := 0; i < nc; i++)
		cm_order[i] = i;
	if(cm_sort_col < 0)
		return;
	for(i = 0; i < nc; i++){
		for(j := i + 1; j < nc; j++){
			ia := cm_order[j];
			ib := cm_order[i];
			before := 0;
			if(cm_sort_col == 0){
				if(cm_sort_desc) before = (cat_stats[ia].category > cat_stats[ib].category);
				else before = (cat_stats[ia].category < cat_stats[ib].category);
			} else {
				mi := cm_sort_col - 1;
				if(mi >= 0 && mi < nm){
					va := cat_mo_grid[ia * nm + mi];
					vb := cat_mo_grid[ib * nm + mi];
					if(cm_sort_desc) before = (va > vb);
					else before = (va < vb);
				}
			}
			if(before){
				cm_order[i] = ia;
				cm_order[j] = ib;
			}
		}
	}
}

sort_txns_arr(arr: array of ref Txn)
{
	n := len arr;
	if(n <= 1 || (txn_sort_col == 0 && txn_sort_desc))
		return;
	qsort_txns(arr, 0, n - 1);
}

txn_before(a, b: ref Txn): int
{
	case txn_sort_col {
	0 => if(txn_sort_desc) return a.jdn > b.jdn; return a.jdn < b.jdn;
	1 => if(txn_sort_desc) return a.source > b.source; return a.source < b.source;
	2 => if(txn_sort_desc) return a.desc > b.desc; return a.desc < b.desc;
	3 => if(txn_sort_desc) return a.category > b.category; return a.category < b.category;
	4 => if(txn_sort_desc) return absr(a.amount) > absr(b.amount); return absr(a.amount) < absr(b.amount);
	}
	return 0;
}

qsort_txns(a: array of ref Txn, lo, hi: int)
{
	if(lo >= hi) return;
	piv := a[(lo + hi) / 2];
	i := lo;
	j := hi;
	while(i <= j){
		while(txn_before(a[i], piv)) i++;
		while(txn_before(piv, a[j])) j--;
		if(i <= j){
			tmp := a[i]; a[i] = a[j]; a[j] = tmp;
			i++; j--;
		}
	}
	if(lo < j) qsort_txns(a, lo, j);
	if(i < hi) qsort_txns(a, i, hi);
}

build_cat_mo_grid()
{
	nc := len cat_stats;
	nm := len month_stats;
	if(nc == 0 || nm == 0){
		cat_mo_grid = array[0] of real;
		return;
	}
	cat_mo_grid = array[nc * nm] of real;
	for(i := 0; i < len cat_mo_grid; i++)
		cat_mo_grid[i] = 0.0;
	for(ti := 0; ti < len txns; ti++){
		t := txns[ti];
		ci := -1;
		for(k := 0; k < nc; k++){
			if(cat_stats[k].category == t.category){
				ci = k;
				break;
			}
		}
		if(ci < 0) continue;
		mi := -1;
		for(m := 0; m < nm; m++){
			if(month_stats[m].period == t.ym){
				mi = m;
				break;
			}
		}
		if(mi < 0) continue;
		val := -t.amount;
		if(t.rtype == "income")
			val = t.amount;
		cat_mo_grid[ci * nm + mi] += val;
	}
	sort_cm_order();
}

build_period_stats(by_month: int): array of ref PeriodStat
{
	n := len txns;
	if(n == 0)
		return array[0] of ref PeriodStat;
	acc := array[16] of ref PeriodStat;
	np := 0;
	for(i := 0; i < n; i++){
		t := txns[i];
		key := t.ym;
		if(!by_month){
			if(len t.date >= 4) key = t.date[0:4];
			else key = t.date;
		}
		if(key == "") continue;
		idx := -1;
		for(k := 0; k < np; k++){
			if(acc[k].period == key){
				idx = k;
				break;
			}
		}
		if(idx < 0){
			if(np >= len acc){
				na := array[len acc * 2] of ref PeriodStat;
				na[0:] = acc;
				acc = na;
			}
			idx = np++;
			acc[idx] = ref PeriodStat(key, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0);
		}
		ps := acc[idx];
		case t.rtype {
		"expense"    => ps.expense += (-t.amount);
		"income"     => ps.income += t.amount;
		"investment" => ps.invest += (-t.amount);
		"one_off"    => ps.oneoff += (-t.amount);
		}
		ps.count++;
	}
	for(i = 0; i < np; i++){
		ps := acc[i];
		ps.net = ps.income - ps.expense;
		if(ps.income > 0.0)
			ps.sav_pct = (ps.net / ps.income) * 100.0;
	}
	# Sort newest period first
	for(i = 0; i < np; i++){
		for(j := i + 1; j < np; j++){
			if(acc[j].period > acc[i].period){
				tmp := acc[i]; acc[i] = acc[j]; acc[j] = tmp;
			}
		}
	}
	return acc[0:np];
}

type_order(rt: string): int
{
	case rt {
	"expense"    => return 0;
	"income"     => return 1;
	"investment" => return 2;
	"one_off"    => return 3;
	"transfer"   => return 4;
	*            => return 5;
	}
}

cat_comes_before(a, b: ref CatStat): int
{
	oa := type_order(a.rtype);
	ob := type_order(b.rtype);
	if(oa != ob) return oa < ob;
	return a.annual_nzd > b.annual_nzd;
}

# --- Sync to wm/improv over 9P/Styx ---

sync_to_improv(): string
{
	if(fire_annual_spend <= 0.0)
		return "Load CSV data before syncing to Improv";
	val := fire_annual_spend;
	spawn sync_improv_worker(val, syncc);
	return "Syncing annual_spend to Improv (/mnt/improv)...";
}

sync_improv_worker(annual_val: real, outc: chan of string)
{
	sys->pctl(Sys->FORKFD | Sys->FORKNS, nil);
	addr := "";
	fd := sys->open("/tmp/improv.addr", Sys->OREAD);
	if(fd != nil){
		buf := array[128] of byte;
		n := sys->read(fd, buf, len buf);
		if(n > 0) addr = trim_str(string buf[0:n]);
	}
	if(addr == ""){
		outc <-= "Improv not running (/tmp/improv.addr not found)";
		return;
	}
	sys->unmount(nil, "/mnt/improv");
	(ok, c) := sys->dial(addr, nil);
	if(ok < 0){
		outc <-= sys->sprint("cannot dial Improv: %r");
		return;
	}
	if(sys->mount(c.dfd, nil, "/mnt/improv", Sys->MREPL, nil) < 0){
		outc <-= sys->sprint("cannot mount /mnt/improv: %r");
		return;
	}
	wfd := sys->open("/mnt/improv/names/annual_spend", Sys->OWRITE);
	if(wfd == nil){
		outc <-= "cannot open /mnt/improv/names/annual_spend";
		return;
	}
	val := sys->sprint("%.0f\n", annual_val);
	b := array of byte val;
	if(sys->write(wfd, b, len b) != len b){
		outc <-= "write to Improv failed";
		return;
	}
	outc <-= sys->sprint("Synced annual_spend = %s to Improv (/mnt/improv)", fmt_nzd(annual_val));
}

# --- 9P / Styx Filesystem (/mnt/spend + TCP 19950..19959) ---

render_file(q: int): string
{
	case q {
	QANNUAL =>
		return sys->sprint("%.0f\n", fire_annual_spend);
	QMONTHLY =>
		return sys->sprint("%.0f\n", fire_monthly_spend);
	QSAVINGS =>
		return sys->sprint("%.1f\n", savings_rate_pct);
	QSUMMARY =>
		out := sys->sprint("files\t%d\n", len loaded_files);
		out += sys->sprint("txns\t%d\n", len txns);
		out += sys->sprint("min_date\t%s\n", min_date);
		out += sys->sprint("max_date\t%s\n", max_date);
		out += sys->sprint("last_month\t%s\n", last_month);
		out += sys->sprint("span_days\t%d\n", span_days);
		out += sys->sprint("income_annual\t%.0f\n", income_annual);
		out += sys->sprint("fire_annual_spend\t%.0f\n", fire_annual_spend);
		out += sys->sprint("fire_monthly_spend\t%.0f\n", fire_monthly_spend);
		out += sys->sprint("savings_rate_pct\t%.1f\n", savings_rate_pct);
		out += sys->sprint("investments_total\t%.0f\n", total_invest);
		out += sys->sprint("one_off_total\t%.0f\n", total_oneoff);
		return out;
	QCATEGORIES =>
		out := "# category\ttype\tlast_month_nzd\tannual_nzd\ttotal_nzd\tpct\tcount\n";
		for(i := 0; i < len cat_stats; i++){
			cs := cat_stats[i];
			out += sys->sprint("%s\t%s\t%.0f\t%.0f\t%.0f\t%.1f\t%d\n",
				cs.category, cs.rtype, cs.last_month_nzd, cs.annual_nzd,
				cs.total_nzd, cs.pct, cs.count);
		}
		return out;
	QMONTHS =>
		out := "# month\tincome_nzd\texpense_nzd\tnet_saved_nzd\tsavings_pct\tinvest_nzd\tcount\n";
		for(i := 0; i < len month_stats; i++){
			ps := month_stats[i];
			out += sys->sprint("%s\t%.0f\t%.0f\t%.0f\t%.1f\t%.0f\t%d\n",
				ps.period, ps.income, ps.expense, ps.net, ps.sav_pct, ps.invest, ps.count);
		}
		return out;
	QCATMO =>
		nm := len month_stats;
		out := "# category\ttype";
		for(m := 0; m < nm; m++)
			out += "\t" + month_stats[m].period;
		out += "\n";
		for(ci := 0; ci < len cat_stats; ci++){
			out += cat_stats[ci].category + "\t" + cat_stats[ci].rtype;
			for(m = 0; m < nm; m++)
				out += sys->sprint("\t%.0f", cat_mo_grid[ci * nm + m]);
			out += "\n";
		}
		return out;
	QYEARS =>
		out := "# year\tincome_nzd\texpense_nzd\tnet_saved_nzd\tsavings_pct\tinvest_nzd\tcount\n";
		for(i := 0; i < len year_stats; i++){
			ps := year_stats[i];
			out += sys->sprint("%s\t%.0f\t%.0f\t%.0f\t%.1f\t%.0f\t%d\n",
				ps.period, ps.income, ps.expense, ps.net, ps.sav_pct, ps.invest, ps.count);
		}
		return out;
	QTXNS =>
		out := "# date\tsource\tamount\tcategory\ttype\tdescription\n";
		lim := len txns;
		if(lim > 500) lim = 500;
		for(i := 0; i < lim; i++){
			t := txns[i];
			out += sys->sprint("%s\t%s\t%.2f\t%s\t%s\t%s\n",
				t.date, t.source, t.amount, t.category, t.rtype, t.desc);
		}
		return out;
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
	d.name = SPEND_FS_NAMES[q];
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
		for(q := QANNUAL; q <= QEVENT; q++){
			if(SPEND_FS_NAMES[q] == m.name){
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
		for(i := 0; i < m.count; i++){
			q := QANNUAL + m.offset + i;
			if(q > QEVENT) break;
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
		if(q >= QANNUAL && q <= QTXNS){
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
	op := hd fl;
	fl = tl fl;
	changed := 0;
	case op {
	"load" =>
		if(fl == nil){
			req.wreply <-= (0, "usage: load <csv_path>");
			return 0;
		}
		err := add_csv_file(hd fl, 1);
		if(err != nil){
			req.wreply <-= (0, err);
			return 0;
		}
		recompute_metrics();
		emit_event(srv, "update\n");
		changed = 1;
	"clear" =>
		clear_all_data();
		emit_event(srv, "update\n");
		changed = 1;
	"reload" =>
		load_rules();
		# Re-classify existing txns with updated rules
		for(i := 0; i < len txns; i++)
			(txns[i].category, txns[i].rtype) = classify(txns[i].search, txns[i].amount);
		recompute_metrics();
		emit_event(srv, "update\n");
		changed = 1;
	"sync_improv" or "sync_sheet" =>
		status_msg = sync_to_improv();
		changed = 1;
	* =>
		req.wreply <-= (0, "unknown ctl command: " + op);
		return 0;
	}
	req.wreply <-= (len req.data, nil);
	return changed;
}

mount_spendfs(fd: ref Sys->FD, mountpt: string)
{
	if(sys->mount(fd, nil, mountpt, Sys->MREPL, nil) < 0)
		sys->fprint(sys->fildes(2), "wm/spend: mount %s failed: %r\n", mountpt);
}

listen_spendfs(navc: chan of ref Navop, reqc: chan of ref FsReq)
{
	ok := -1;
	c: Sys->Connection;
	addr := "";
	for(port := 19950; port < 19960; port++){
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
	afd := sys->create(ADDR_FILE, Sys->OWRITE, 8r664);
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

start_spendfs(mountpt: string): (ref Styxserver, chan of ref Navop, chan of ref FsReq)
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
	spawn mount_spendfs(fds[1], mountpt);
	listen_donec = chan of int;
	spawn listen_spendfs(navc, reqc);
	return (srv, navc, reqc);
}

# Rule 3: Clean self-dial shutdown
shutdown_spendfs(mountpt: string)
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

# --- Modal CSV File Picker ---

base_of_path(p: string): string
{
	for(i := len p - 1; i >= 0; i--)
		if(p[i] == '/') return p[i+1:];
	return p;
}

dir_of_path(p: string): string
{
	for(i := len p - 1; i > 0; i--)
		if(p[i] == '/') return p[0:i];
	return "/";
}

is_csv_name(name: string): int
{
	n := len name;
	if(n >= 4){
		ext := toupper(name[n-4:]);
		if(ext == ".CSV") return 1;
	}
	return 0;
}

load_dlg_dir(dir: string)
{
	if(readdir == nil) return;
	(ds, n) := readdir->init(dir, Readdir->NAME);
	if(n < 0) return;
	dlg_dir = dir;
	dlg_scroll = 0;
	acc: list of ref FileEnt;
	if(dir != "/")
		acc = ref FileEnt("..", 1) :: acc;
	for(i := 0; i < n; i++){
		d := ds[i];
		isdir := (d.mode & Sys->DMDIR) != 0;
		if(isdir)
			acc = ref FileEnt(d.name, 1) :: acc;
		else if(is_csv_name(d.name))
			acc = ref FileEnt(d.name, 0) :: acc;
	}
	cnt := len acc;
	dlg_ents = array[cnt] of ref FileEnt;
	for(i = cnt - 1; i >= 0; i--){
		dlg_ents[i] = hd acc;
		acc = tl acc;
	}
}

# --- Input Handling ---

in_rect(x, y: int, r: Rect): int
{
	return x >= r.min.x && x < r.max.x && y >= r.min.y && y < r.max.y;
}

txn_matches_filter(t: ref Txn): int
{
	if(filter_cat != "" && t.category != filter_cat)
		return 0;
	if(filter_period != ""){
		if(len filter_period == 4){
			if(len t.date < 4 || t.date[0:4] != filter_period)
				return 0;
		} else {
			if(t.ym != filter_period)
				return 0;
		}
	}
	return 1;
}

filtered_txns(): array of ref Txn
{
	out: array of ref Txn;
	if(filter_cat == "" && filter_period == ""){
		out = array[len txns] of ref Txn;
		out[0:] = txns;
	} else {
		cnt := 0;
		for(i := 0; i < len txns; i++)
			if(txn_matches_filter(txns[i])) cnt++;
		out = array[cnt] of ref Txn;
		k := 0;
		for(i = 0; i < len txns; i++)
			if(txn_matches_filter(txns[i])) out[k++] = txns[i];
	}
	sort_txns_arr(out);
	return out;
}

clamp_scroll(win: ref Window)
{
	if(win.image == nil) return;
	vh := win.image.r.dy() - (HERO_H + TBAR_H + HDR_H + STAT_H);
	if(vh < ROW_H) vh = ROW_H;
	nrows := len cat_stats;
	case active_tab {
	1 => nrows = len month_stats;
	2 => nrows = len cat_stats;
	3 => nrows = len year_stats;
	4 => nrows = len filtered_txns();
	}
	maxs := nrows * ROW_H - vh;
	if(maxs < 0) maxs = 0;
	if(scroll_y < 0) scroll_y = 0;
	if(scroll_y > maxs) scroll_y = maxs;
}

handle_click(win: ref Window, srv: ref Styxserver, lx, ly: int)
{
	if(rc_open){
		if(in_rect(lx, ly, r_rc_cancel) || !in_rect(lx, ly, r_rc_box)){
			rc_open = 0;
			rc_err = "";
			redraw(win);
			return;
		}
		if(in_rect(lx, ly, r_rc_save)){
			commit_reclassify(srv);
			redraw(win);
			return;
		}
		if(in_rect(lx, ly, r_rc_kw)){
			rc_sel_all = (len rc_kw > 0);
			redraw(win);
			return;
		}
		if(in_rect(lx, ly, r_rc_list)){
			for(i := 0; i < len r_rc_cats; i++){
				if(in_rect(lx, ly, r_rc_cats[i])){
					rc_sel_rule = i;
					rc_err = "";
					redraw(win);
					return;
				}
			}
		}
		return;
	}

	if(dlg_open){
		if(in_rect(lx, ly, r_dlg_cancel) || !in_rect(lx, ly, r_dlg_box)){
			dlg_open = 0;
			redraw(win);
			return;
		}
		if(in_rect(lx, ly, r_dlg_home)){ load_dlg_dir("/usr/inferno"); redraw(win); return; }
		if(in_rect(lx, ly, r_dlg_tmp)){  load_dlg_dir("/tmp"); redraw(win); return; }
		if(in_rect(lx, ly, r_dlg_root)){ load_dlg_dir("/"); redraw(win); return; }
		if(in_rect(lx, ly, r_dlg_list) && dlg_ents != nil){
			idx := (ly - r_dlg_list.min.y + dlg_scroll) / 26;
			if(idx >= 0 && idx < len dlg_ents){
				fe := dlg_ents[idx];
				if(fe.name == ".."){
					load_dlg_dir(dir_of_path(dlg_dir));
				} else {
					np := dlg_dir + "/" + fe.name;
					if(dlg_dir == "/") np = "/" + fe.name;
					if(fe.is_dir){
						load_dlg_dir(np);
					} else {
						err := add_csv_file(np, 1);
						if(err != nil)
							status_msg = "CSV error: " + err;
						else {
							recompute_metrics();
							emit_event(srv, "update\n");
						}
						dlg_open = 0;
					}
				}
				redraw(win);
			}
		}
		return;
	}

	if(in_rect(lx, ly, r_btn_load)){
		dlg_open = 1;
		load_dlg_dir(dlg_dir);
		redraw(win);
		return;
	}
	if(in_rect(lx, ly, r_btn_clear)){
		clear_all_data();
		emit_event(srv, "update\n");
		redraw(win);
		return;
	}
	if(in_rect(lx, ly, r_btn_sync)){
		status_msg = sync_to_improv();
		redraw(win);
		return;
	}
	if(in_rect(lx, ly, r_tab_cat)){
		active_tab = 0; scroll_y = 0; redraw(win); return;
	}
	if(in_rect(lx, ly, r_tab_mo)){
		active_tab = 1; scroll_y = 0; redraw(win); return;
	}
	if(in_rect(lx, ly, r_tab_cm)){
		active_tab = 2; scroll_y = 0; redraw(win); return;
	}
	if(in_rect(lx, ly, r_tab_yr)){
		active_tab = 3; scroll_y = 0; redraw(win); return;
	}
	if(in_rect(lx, ly, r_tab_txn)){
		active_tab = 4; scroll_y = 0; redraw(win); return;
	}
	if((filter_cat != "" || filter_period != "") && in_rect(lx, ly, r_clear_flt)){
		filter_cat = ""; filter_period = ""; scroll_y = 0; redraw(win); return;
	}
	# Click a column header -> toggle sort
	for(hi := 0; hi < len hdr_cols; hi++){
		if(in_rect(lx, ly, hdr_cols[hi].r)){
			col := hdr_cols[hi].col;
			case active_tab {
			0 =>
				if(cat_sort_col == col) cat_sort_desc = !cat_sort_desc;
				else { cat_sort_col = col; cat_sort_desc = 1; }
				sort_cat_stats();
				build_cat_mo_grid();
			1 =>
				if(mo_sort_col == col) mo_sort_desc = !mo_sort_desc;
				else { mo_sort_col = col; mo_sort_desc = 1; }
				sort_period_stats(month_stats, mo_sort_col, mo_sort_desc);
				build_cat_mo_grid();
			2 =>
				if(cm_sort_col == col) cm_sort_desc = !cm_sort_desc;
				else { cm_sort_col = col; cm_sort_desc = 1; }
				sort_cm_order();
			3 =>
				if(yr_sort_col == col) yr_sort_desc = !yr_sort_desc;
				else { yr_sort_col = col; yr_sort_desc = 1; }
				sort_period_stats(year_stats, yr_sort_col, yr_sort_desc);
			4 =>
				if(txn_sort_col == col) txn_sort_desc = !txn_sort_desc;
				else { txn_sort_col = col; txn_sort_desc = 1; }
			}
			scroll_y = 0;
			redraw(win);
			return;
		}
	}
	# Click a category / month / cat-mo cell / year row -> jump to filtered Transactions
	if(in_rect(lx, ly, r_table)){
		idx := (ly - r_table.min.y + scroll_y) / ROW_H;
		if(active_tab == 0 && idx >= 0 && idx < len cat_stats){
			filter_cat = cat_stats[idx].category;
			filter_period = "";
			active_tab = 4;
			scroll_y = 0;
			redraw(win);
		} else if(active_tab == 1 && idx >= 0 && idx < len month_stats){
			filter_period = month_stats[idx].period;
			filter_cat = "";
			active_tab = 4;
			scroll_y = 0;
			redraw(win);
		} else if(active_tab == 2 && idx >= 0 && idx < len cm_order){
			ci := cm_order[idx];
			filter_cat = cat_stats[ci].category;
			filter_period = "";
			cat_w := 186;
			col_w := 86;
			if(lx >= cat_w){
				mi := scroll_x + (lx - cat_w) / col_w;
				if(mi >= 0 && mi < len month_stats)
					filter_period = month_stats[mi].period;
			}
			active_tab = 4;
			scroll_y = 0;
			redraw(win);
		} else if(active_tab == 3 && idx >= 0 && idx < len year_stats){
			filter_period = year_stats[idx].period;
			filter_cat = "";
			active_tab = 4;
			scroll_y = 0;
			redraw(win);
		} else if(active_tab == 4){
			list_t := filtered_txns();
			if(idx >= 0 && idx < len list_t){
				open_reclassify(list_t[idx]);
				redraw(win);
			}
		}
	}
}

handle_key(win: ref Window, srv: ref Styxserver, c: int)
{
	if(rc_open){
		case c {
		Keyboard->Esc =>
			rc_open = 0;
			rc_err = "";
		'\n' or '\r' =>
			commit_reclassify(srv);
		Keyboard->Down =>
			if(len rules > 0) rc_sel_rule = (rc_sel_rule + 1) % len rules;
		Keyboard->Up =>
			if(len rules > 0) rc_sel_rule = (rc_sel_rule + len rules - 1) % len rules;
		Keyboard->Left or Keyboard->Right =>
			rc_sel_all = 0;
		(Keyboard->APP | 'a') or 1 =>
			rc_sel_all = (len rc_kw > 0);
		(Keyboard->APP | 'c') or 3 =>
			wmclient->snarfput(rc_kw);
		(Keyboard->APP | 'x') or 24 =>
			wmclient->snarfput(rc_kw);
			rc_kw = "";
			rc_sel_all = 0;
		(Keyboard->APP | 'v') or 22 =>
			sn := wmclient->snarfget();
			if(sn != nil){
				cl := trim_str(sn);
				if(cl != ""){
					if(rc_sel_all){ rc_kw = cl; rc_sel_all = 0; }
					else rc_kw += cl;
					if(len rc_kw > 64) rc_kw = rc_kw[0:64];
				}
			}
		'\b' or 127 =>
			if(rc_sel_all){ rc_kw = ""; rc_sel_all = 0; }
			else if(len rc_kw > 0) rc_kw = rc_kw[0:len rc_kw - 1];
		21 =>	# Ctrl+U
			rc_kw = "";
			rc_sel_all = 0;
		* =>
			if(c >= 32 && c < 127){
				if(rc_sel_all){ rc_kw = ""; rc_sel_all = 0; }
				if(len rc_kw < 64) rc_kw[len rc_kw] = c;
			}
		}
		redraw(win);
		return;
	}
	if(dlg_open){
		if(c == Keyboard->Esc){
			dlg_open = 0;
			redraw(win);
		}
		return;
	}
	case c {
	'q' or 'Q' or 17 =>
		shutdown_spendfs(MOUNT_PT);
		win.wmctl("exit");
		exit;
	'o' or 'O' =>
		dlg_open = 1;
		load_dlg_dir(dlg_dir);
		redraw(win);
	'c' or 'C' =>
		clear_all_data();
		emit_event(srv, "update\n");
		redraw(win);
	's' or 'S' =>
		status_msg = sync_to_improv();
		redraw(win);
	'\t' =>
		active_tab = (active_tab + 1) % 5;
		scroll_y = 0;
		redraw(win);
	'1' =>
		active_tab = 0; scroll_y = 0; redraw(win);
	'2' =>
		active_tab = 1; scroll_y = 0; redraw(win);
	'3' =>
		active_tab = 2; scroll_y = 0; redraw(win);
	'4' =>
		active_tab = 3; scroll_y = 0; redraw(win);
	'5' =>
		active_tab = 4; scroll_y = 0; redraw(win);
	Keyboard->Left or 'h' =>
		if(active_tab == 2 && scroll_x > 0){
			scroll_x--;
			redraw(win);
		}
	Keyboard->Right or 'l' =>
		if(active_tab == 2 && scroll_x + 1 < len month_stats){
			scroll_x++;
			redraw(win);
		}
	Keyboard->Up or 'k' =>
		scroll_y -= ROW_H; clamp_scroll(win); redraw(win);
	Keyboard->Down or 'j' =>
		scroll_y += ROW_H; clamp_scroll(win); redraw(win);
	Keyboard->Pgup =>
		scroll_y -= ROW_H * 10; clamp_scroll(win); redraw(win);
	Keyboard->Pgdown =>
		scroll_y += ROW_H * 10; clamp_scroll(win); redraw(win);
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
		bufw = w; bufh = h;
	}
	img := bufimg;
	img.draw(Rect((0, 0), (w, h)), c_bg, nil, (0, 0));

	draw_hero(img, w);
	draw_tabbar(img, w);
	case active_tab {
	0 => draw_categories(img, w, h);
	1 => draw_periods(img, w, h, month_stats, "Month");
	2 => draw_cat_monthly(img, w, h);
	3 => draw_periods(img, w, h, year_stats, "Year");
	* => draw_transactions(img, w, h);
	}
	draw_statusbar(img, w, h);
	if(dlg_open)
		draw_file_picker(img, w, h);
	if(rc_open)
		draw_reclassify_modal(img, w, h);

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

	# Action buttons on right
	sw := f_uibd.width("Sync Improv") + 20;
	cw := f_uibd.width("Clear") + 20;
	lw := f_uibd.width("+ Load CSV") + 20;
	r_btn_sync  = draw_btn(img, w - 12 - sw, 10, "Sync Improv", 0);
	r_btn_clear = draw_btn(img, r_btn_sync.min.x - 8 - cw, 10, "Clear", 0);
	r_btn_load  = draw_btn(img, r_btn_clear.min.x - 8 - lw, 10, "+ Load CSV", 1);

	if(len txns == 0){
		img.text((14, 14), c_ink, (0, 0), f_big, "FIRE Spending & Savings Classifier");
		img.text((14, 44), c_muted, (0, 0), f_ui, "Click + Load CSV (or press O) to load Bank & Credit Card CSV exports");
		return;
	}

	# Main FIRE Annual Spend
	astr := fmt_nzd(fire_annual_spend) + "/yr";
	img.text((14, 8), c_ink, (0, 0), f_price, astr);

	# Monthly + Savings Rate badge
	mx := 14 + f_price.width(astr) + 14;
	mstr := fmt_nzd(fire_monthly_spend) + "/mo";
	img.text((mx, 16), c_blue, (0, 0), f_big, mstr);

	sx := mx + f_big.width(mstr) + 14;
	sfg := c_green; sbg := c_greenbg;
	if(savings_rate_pct < 15.0){ sfg = c_red; sbg = c_redbg; }
	else if(savings_rate_pct < 30.0){ sfg = c_amber; sbg = c_amberbg; }
	sstr := sys->sprint("Savings Rate: %.1f%%", savings_rate_pct);
	sbw := f_uibd.width(sstr) + 16;
	if(sx + sbw < r_btn_load.min.x - 8){
		sr := Rect((sx, 12), (sx + sbw, 36));
		img.draw(sr, sbg, nil, (0, 0));
		img.border(sr, 1, sfg, (0, 0));
		img.text((sr.min.x + 8, sr.min.y + (24 - f_uibd.height) / 2), sfg, (0, 0), f_uibd, sstr);
	}

	# Second line: Income, Period, Last Month, Files
	sub := sys->sprint("Income: %s/yr   |   Period: %s to %s (%d days)   |   Last Month: %s   |   %d txns (%d files)",
		fmt_nzd(income_annual), min_date, max_date, span_days, last_month, len txns, len loaded_files);
	img.text((14, 48), c_muted, (0, 0), f_sm, clipstr(sub, f_sm, w - 28));
}

draw_tabbar(img: ref Image, w: int)
{
	y0 := HERO_H;
	y1 := y0 + TBAR_H;
	img.draw(Rect((0, y0), (w, y1)), c_barbg, nil, (0, 0));
	img.draw(Rect((0, y1 - 1), (w, y1)), c_border, nil, (0, 0));

	r_tab_cat = draw_btn(img, 12, y0 + 5, "Categories", active_tab == 0);
	r_tab_mo  = draw_btn(img, r_tab_cat.max.x + 6, y0 + 5, "Monthly", active_tab == 1);
	r_tab_cm  = draw_btn(img, r_tab_mo.max.x + 6, y0 + 5, "By Cat/Mo", active_tab == 2);
	r_tab_yr  = draw_btn(img, r_tab_cm.max.x + 6, y0 + 5, "Yearly", active_tab == 3);
	r_tab_txn = draw_btn(img, r_tab_yr.max.x + 6, y0 + 5, "Transactions", active_tab == 4);

	flt := "";
	if(filter_cat != "" && filter_period != "")
		flt = filter_cat + " @ " + filter_period;
	else if(filter_cat != "")
		flt = filter_cat;
	else if(filter_period != "")
		flt = filter_period;
	if(flt != ""){
		flbl := "Filter: " + flt + "  [x]";
		r_clear_flt = draw_btn(img, r_tab_txn.max.x + 10, y0 + 5, flbl, 1);
	} else {
		r_clear_flt = Rect((0, 0), (0, 0));
	}

	hint := "Click any category to inspect";
	case active_tab {
	1 => hint = "Click month row to inspect";
	2 => hint = "Left/Right: scroll months  |  Click cell to inspect";
	3 => hint = "Click year row to inspect";
	4 => hint = "Classified transactions (newest first)";
	}
	hw := f_sm.width(hint);
	if(w - 14 - hw > r_tab_txn.max.x + 16 && flt == "")
		img.text((w - 14 - hw, y0 + (TBAR_H - f_sm.height) / 2), c_muted, (0, 0), f_sm, hint);
}

draw_hdr_lbl(img: ref Image, x0, x1, hy0, hy1, ht, col, active_col, desc: int, lbl: string): HdrCol
{
	txt := lbl;
	fg := c_body;
	if(col == active_col){
		if(desc) txt += " v";
		else txt += " ^";
		fg = c_blue;
	}
	img.text((x0, ht), fg, (0, 0), f_smbd, txt);
	return HdrCol(Rect((x0 - 4, hy0), (x1, hy1)), col);
}

draw_cat_monthly(img: ref Image, w, h: int)
{
	hy0 := HERO_H + TBAR_H;
	hy1 := hy0 + HDR_H;
	ty1 := h - STAT_H;
	tw := w - SB_W;
	r_table = Rect((0, hy1), (tw, ty1));

	cat_w := 186;
	col_w := 86;
	nm := len month_stats;
	if(scroll_x >= nm && nm > 0) scroll_x = nm - 1;
	if(scroll_x < 0) scroll_x = 0;

	vis_cols := (tw - cat_w) / col_w;
	if(vis_cols < 1) vis_cols = 1;

	img.draw(Rect((0, hy0), (w, hy1)), c_hdrbg, nil, (0, 0));
	img.draw(Rect((0, hy1 - 1), (w, hy1)), c_border, nil, (0, 0));
	ht := hy0 + (HDR_H - f_smbd.height) / 2;

	nvis := vis_cols;
	if(scroll_x + nvis > nm) nvis = nm - scroll_x;
	if(nvis < 0) nvis = 0;
	hdr_cols = array[1 + nvis] of HdrCol;
	hdr_cols[0] = draw_hdr_lbl(img, 14, cat_w - 4, hy0, hy1, ht, 0, cm_sort_col, cm_sort_desc, "Category");
	for(c := 0; c < nvis; c++){
		cx := cat_w + c * col_w;
		mi := scroll_x + c;
		img.draw(Rect((cx - 4, hy0 + 4), (cx - 3, hy1 - 4)), c_grid, nil, (0, 0));
		hdr_cols[1 + c] = draw_hdr_lbl(img, cx + 2, cx + col_w - 4, hy0, hy1, ht, 1 + mi, cm_sort_col, cm_sort_desc, month_stats[mi].period);
	}

	oldclip := img.clipr;
	img.clipr = Rect((0, hy1), (w, ty1));

	nc := len cm_order;
	for(i := 0; i < nc; i++){
		ry0 := hy1 + i * ROW_H - scroll_y;
		ry1 := ry0 + ROW_H;
		if(ry1 <= hy1 || ry0 >= ty1) continue;

		ci := cm_order[i];
		cs := cat_stats[ci];
		rbg := c_bg;
		if(i % 2 == 1) rbg = c_altrow;
		img.draw(Rect((0, ry0), (tw, ry1)), rbg, nil, (0, 0));
		img.draw(Rect((0, ry1 - 1), (tw, ry1)), c_grid, nil, (0, 0));

		ty := ry0 + (ROW_H - f_sm.height) / 2;
		img.text((14, ty), type_color(cs.rtype), (0, 0), f_smbd, clipstr(cs.category, f_smbd, cat_w - 22));

		for(c = 0; c < nvis; c++){
			mi := scroll_x + c;
			cx := cat_w + c * col_w;
			img.draw(Rect((cx - 4, ry0), (cx - 3, ry1)), c_grid, nil, (0, 0));
			v := cat_mo_grid[ci * nm + mi];
			if(v > 0.5 || v < -0.5){
				vc := type_color(cs.rtype);
				img.text((cx + 2, ty), vc, (0, 0), f_sm, fmt_nzd(v));
			} else {
				img.text((cx + 2, ty), c_muted, (0, 0), f_sm, "—");
			}
		}
	}

	if(nc == 0 || nm == 0)
		img.text((16, hy1 + 16), c_muted, (0, 0), f_ui, "No transactions loaded yet.");

	img.clipr = oldclip;
	draw_scrollbar(img, tw, w, hy1, ty1, nc * ROW_H);
}

draw_periods(img: ref Image, w, h: int, stats: array of ref PeriodStat, col_hdr: string)
{
	hy0 := HERO_H + TBAR_H;
	hy1 := hy0 + HDR_H;
	ty1 := h - STAT_H;
	tw := w - SB_W;
	r_table = Rect((0, hy1), (tw, ty1));

	x_per := 14;
	x_inc := tw * 16 / 100;
	x_exp := tw * 30 / 100;
	x_net := tw * 44 / 100;
	x_sav := tw * 58 / 100;
	x_inv := tw * 69 / 100;
	x_cnt := tw * 81 / 100;
	x_bar := tw * 87 / 100;

	scol := mo_sort_col;
	sdesc := mo_sort_desc;
	if(active_tab == 3){ scol = yr_sort_col; sdesc = yr_sort_desc; }

	img.draw(Rect((0, hy0), (w, hy1)), c_hdrbg, nil, (0, 0));
	img.draw(Rect((0, hy1 - 1), (w, hy1)), c_border, nil, (0, 0));
	ht := hy0 + (HDR_H - f_smbd.height) / 2;
	hdr_cols = array[] of {
		draw_hdr_lbl(img, x_per, x_inc - 4, hy0, hy1, ht, 0, scol, sdesc, col_hdr),
		draw_hdr_lbl(img, x_inc, x_exp - 4, hy0, hy1, ht, 1, scol, sdesc, "Income"),
		draw_hdr_lbl(img, x_exp, x_net - 4, hy0, hy1, ht, 2, scol, sdesc, "Spending"),
		draw_hdr_lbl(img, x_net, x_sav - 4, hy0, hy1, ht, 3, scol, sdesc, "Net Saved"),
		draw_hdr_lbl(img, x_sav, x_inv - 4, hy0, hy1, ht, 4, scol, sdesc, "Savings %"),
		draw_hdr_lbl(img, x_inv, x_cnt - 4, hy0, hy1, ht, 5, scol, sdesc, "Invest"),
		draw_hdr_lbl(img, x_cnt, x_bar - 4, hy0, hy1, ht, 6, scol, sdesc, "Txns"),
	};

	oldclip := img.clipr;
	img.clipr = Rect((0, hy1), (w, ty1));

	n := len stats;
	for(i := 0; i < n; i++){
		ry0 := hy1 + i * ROW_H - scroll_y;
		ry1 := ry0 + ROW_H;
		if(ry1 <= hy1 || ry0 >= ty1) continue;

		ps := stats[i];
		rbg := c_bg;
		if(i % 2 == 1) rbg = c_altrow;
		img.draw(Rect((0, ry0), (tw, ry1)), rbg, nil, (0, 0));
		img.draw(Rect((0, ry1 - 1), (tw, ry1)), c_grid, nil, (0, 0));

		ty := ry0 + (ROW_H - f_sm.height) / 2;
		img.text((x_per, ty), c_ink, (0, 0), f_smbd, ps.period);
		img.text((x_inc, ty), c_green, (0, 0), f_sm, fmt_nzd(ps.income));
		img.text((x_exp, ty), c_ink, (0, 0), f_smbd, fmt_nzd(ps.expense));

		nc := c_green;
		if(ps.net < 0.0) nc = c_red;
		img.text((x_net, ty), nc, (0, 0), f_smbd, fmt_nzd(ps.net));

		sc := c_green;
		if(ps.sav_pct < 15.0) sc = c_red;
		else if(ps.sav_pct < 30.0) sc = c_amber;
		if(ps.income > 0.0)
			img.text((x_sav, ty), sc, (0, 0), f_smbd, sys->sprint("%.1f%%", ps.sav_pct));
		else
			img.text((x_sav, ty), c_muted, (0, 0), f_sm, "—");

		img.text((x_inv, ty), c_blue, (0, 0), f_sm, fmt_nzd(ps.invest));
		img.text((x_cnt, ty), c_muted, (0, 0), f_sm, string ps.count);

		# Mini savings rate bar
		bw := tw - x_bar - 10;
		if(bw > 18 && ps.income > 0.0){
			by := ry0 + (ROW_H - 8) / 2;
			img.draw(Rect((x_bar, by), (x_bar + bw, by + 8)), c_track, nil, (0, 0));
			pct := ps.sav_pct;
			if(pct < 0.0) pct = 0.0;
			if(pct > 100.0) pct = 100.0;
			fw := int (real bw * pct / 100.0);
			if(fw > 0)
				img.draw(Rect((x_bar, by), (x_bar + fw, by + 8)), sc, nil, (0, 0));
		}
	}

	if(n == 0)
		img.text((16, hy1 + 16), c_muted, (0, 0), f_ui, "No transactions loaded yet.");

	img.clipr = oldclip;
	draw_scrollbar(img, tw, w, hy1, ty1, n * ROW_H);
}

type_color(rt: string): ref Image
{
	case rt {
	"expense"    => return c_ink;
	"income"     => return c_green;
	"investment" => return c_blue;
	"one_off"    => return c_amber;
	"transfer"   => return c_purple;
	*            => return c_muted;
	}
}

draw_categories(img: ref Image, w, h: int)
{
	hy0 := HERO_H + TBAR_H;
	hy1 := hy0 + HDR_H;
	ty1 := h - STAT_H;
	tw := w - SB_W;
	r_table = Rect((0, hy1), (tw, ty1));

	# Column X positions
	x_cat  := 14;
	x_type := tw * 34 / 100;
	x_lm   := tw * 46 / 100;
	x_ann  := tw * 60 / 100;
	x_pct  := tw * 74 / 100;
	x_cnt  := tw * 82 / 100;
	x_bar  := tw * 88 / 100;

	img.draw(Rect((0, hy0), (w, hy1)), c_hdrbg, nil, (0, 0));
	img.draw(Rect((0, hy1 - 1), (w, hy1)), c_border, nil, (0, 0));
	ht := hy0 + (HDR_H - f_smbd.height) / 2;
	lm_hdr := "Last Month";
	if(last_month != "") lm_hdr = last_month;
	hdr_cols = array[] of {
		draw_hdr_lbl(img, x_cat,  x_type - 4, hy0, hy1, ht, 0, cat_sort_col, cat_sort_desc, "Category"),
		draw_hdr_lbl(img, x_type, x_lm - 4,   hy0, hy1, ht, 1, cat_sort_col, cat_sort_desc, "Type"),
		draw_hdr_lbl(img, x_lm,   x_ann - 4,  hy0, hy1, ht, 2, cat_sort_col, cat_sort_desc, lm_hdr),
		draw_hdr_lbl(img, x_ann,  x_pct - 4,  hy0, hy1, ht, 3, cat_sort_col, cat_sort_desc, "Per Year"),
		draw_hdr_lbl(img, x_pct,  x_cnt - 4,  hy0, hy1, ht, 4, cat_sort_col, cat_sort_desc, "% Exp"),
		draw_hdr_lbl(img, x_cnt,  x_bar - 4,  hy0, hy1, ht, 5, cat_sort_col, cat_sort_desc, "Txns"),
	};

	oldclip := img.clipr;
	img.clipr = Rect((0, hy1), (w, ty1));

	n := len cat_stats;
	for(i := 0; i < n; i++){
		ry0 := hy1 + i * ROW_H - scroll_y;
		ry1 := ry0 + ROW_H;
		if(ry1 <= hy1 || ry0 >= ty1) continue;

		cs := cat_stats[i];
		rbg := c_bg;
		if(i % 2 == 1) rbg = c_altrow;
		img.draw(Rect((0, ry0), (tw, ry1)), rbg, nil, (0, 0));
		img.draw(Rect((0, ry1 - 1), (tw, ry1)), c_grid, nil, (0, 0));

		ty := ry0 + (ROW_H - f_sm.height) / 2;
		tc := type_color(cs.rtype);
		img.text((x_cat,  ty), tc, (0, 0), f_smbd, clipstr(cs.category, f_smbd, x_type - x_cat - 8));
		img.text((x_type, ty), c_muted, (0, 0), f_sm, cs.rtype);
		img.text((x_lm,   ty), c_body, (0, 0), f_sm, fmt_nzd(cs.last_month_nzd));
		img.text((x_ann,  ty), tc, (0, 0), f_smbd, fmt_nzd(cs.annual_nzd));
		if(cs.rtype == "expense"){
			img.text((x_pct, ty), c_muted, (0, 0), f_sm, sys->sprint("%.1f%%", cs.pct));
			bw := tw - x_bar - 10;
			if(bw >= 24){
				by := ry0 + (ROW_H - 8) / 2;
				img.draw(Rect((x_bar, by), (x_bar + bw, by + 8)), c_track, nil, (0, 0));
				fw := int (real bw * (cs.pct / 100.0) * 2.5);
				if(fw > bw) fw = bw;
				if(fw > 0) img.draw(Rect((x_bar, by), (x_bar + fw, by + 8)), c_blue, nil, (0, 0));
			}
		} else {
			img.text((x_pct, ty), c_muted, (0, 0), f_sm, "-");
		}
		img.text((x_cnt, ty), c_muted, (0, 0), f_sm, string cs.count);
	}

	draw_scrollbar(img, tw, w, hy1, ty1, n * ROW_H);
	img.clipr = oldclip;
}

draw_transactions(img: ref Image, w, h: int)
{
	hy0 := HERO_H + TBAR_H;
	hy1 := hy0 + HDR_H;
	ty1 := h - STAT_H;
	tw := w - SB_W;
	r_table = Rect((0, hy1), (tw, ty1));

	x_dt  := 12;
	x_src := 102;
	x_dsc := 152;
	x_cat := tw * 58 / 100;
	x_amt := tw * 86 / 100;

	img.draw(Rect((0, hy0), (w, hy1)), c_hdrbg, nil, (0, 0));
	img.draw(Rect((0, hy1 - 1), (w, hy1)), c_border, nil, (0, 0));
	ht := hy0 + (HDR_H - f_smbd.height) / 2;
	hdr_cols = array[] of {
		draw_hdr_lbl(img, x_dt,  x_src - 4, hy0, hy1, ht, 0, txn_sort_col, txn_sort_desc, "Date"),
		draw_hdr_lbl(img, x_src, x_dsc - 4, hy0, hy1, ht, 1, txn_sort_col, txn_sort_desc, "Src"),
		draw_hdr_lbl(img, x_dsc, x_cat - 4, hy0, hy1, ht, 2, txn_sort_col, txn_sort_desc, "Merchant / Description"),
		draw_hdr_lbl(img, x_cat, x_amt - 4, hy0, hy1, ht, 3, txn_sort_col, txn_sort_desc, "Category"),
		draw_hdr_lbl(img, x_amt, tw,        hy0, hy1, ht, 4, txn_sort_col, txn_sort_desc, "Amount"),
	};

	oldclip := img.clipr;
	img.clipr = Rect((0, hy1), (w, ty1));

	list_t := filtered_txns();
	n := len list_t;
	for(i := 0; i < n; i++){
		ry0 := hy1 + i * ROW_H - scroll_y;
		ry1 := ry0 + ROW_H;
		if(ry1 <= hy1 || ry0 >= ty1) continue;

		t := list_t[i];
		rbg := c_bg;
		if(i % 2 == 1) rbg = c_altrow;
		img.draw(Rect((0, ry0), (tw, ry1)), rbg, nil, (0, 0));
		img.draw(Rect((0, ry1 - 1), (tw, ry1)), c_grid, nil, (0, 0));

		ty := ry0 + (ROW_H - f_sm.height) / 2;
		img.text((x_dt,  ty), c_muted, (0, 0), f_sm, t.date);
		img.text((x_src, ty), c_muted, (0, 0), f_sm, t.source);
		img.text((x_dsc, ty), c_ink, (0, 0), f_sm, clipstr(t.desc, f_sm, x_cat - x_dsc - 8));
		img.text((x_cat, ty), type_color(t.rtype), (0, 0), f_sm, clipstr(t.category, f_sm, x_amt - x_cat - 8));
		ac := c_body;
		if(t.amount > 0.0) ac = c_green;
		img.text((x_amt, ty), ac, (0, 0), f_smbd, fmt_nzd2(t.amount));
	}

	draw_scrollbar(img, tw, w, hy1, ty1, n * ROW_H);
	img.clipr = oldclip;
}

draw_scrollbar(img: ref Image, tw, w, y0, y1, tot_h: int)
{
	vh := y1 - y0;
	if(tot_h > vh && vh > 20){
		img.draw(Rect((tw, y0), (w, y1)), c_barbg, nil, (0, 0));
		th := vh * vh / tot_h;
		if(th < 24) th = 24;
		ty := y0 + scroll_y * (vh - th) / (tot_h - vh);
		img.draw(Rect((tw + 2, ty), (w - 2, ty + th)), c_border, nil, (0, 0));
	}
}

draw_file_picker(img: ref Image, w, h: int)
{
	pw := 520; ph := 380;
	if(pw > w - 32) pw = w - 32;
	if(ph > h - 32) ph = h - 32;
	px := (w - pw) / 2;
	py := (h - ph) / 2;
	r_dlg_box = Rect((px, py), (px + pw, py + ph));

	img.draw(Rect((px + 4, py + 4), (px + pw + 4, py + ph + 4)), c_border, nil, (0, 0));
	img.draw(r_dlg_box, c_bg, nil, (0, 0));
	img.border(r_dlg_box, 2, c_blue, (0, 0));

	img.draw(Rect((px + 2, py + 2), (px + pw - 2, py + 34)), c_blue, nil, (0, 0));
	img.text((px + 12, py + 9), c_bg, (0, 0), f_uibd, "Load Bank or Credit Card CSV");

	fy := py + 34;
	img.draw(Rect((px + 2, fy), (px + pw - 2, fy + 36)), c_hdrbg, nil, (0, 0));
	r_dlg_home = draw_btn(img, px + 8, fy + 4, "Home", dlg_dir == "/usr/inferno");
	r_dlg_tmp  = draw_btn(img, r_dlg_home.max.x + 6, fy + 4, "/tmp", dlg_dir == "/tmp");
	r_dlg_root = draw_btn(img, r_dlg_tmp.max.x + 6, fy + 4, "/", dlg_dir == "/");
	dx := r_dlg_root.max.x + 10;
	if(px + pw - dx > 60)
		img.text((dx, fy + 11), c_muted, (0, 0), f_sm, clipstr(dlg_dir, f_sm, px + pw - dx - 10));

	ly0 := fy + 38;
	ly1 := py + ph - 46;
	r_dlg_list = Rect((px + 2, ly0), (px + pw - 2, ly1));
	img.draw(r_dlg_list, c_bg, nil, (0, 0));

	oldclip := img.clipr;
	img.clipr = r_dlg_list;
	ly := ly0 - dlg_scroll;
	if(dlg_ents != nil){
		for(i := 0; i < len dlg_ents; i++){
			fe := dlg_ents[i];
			if(ly + 26 >= ly0 && ly <= ly1){
				img.draw(Rect((px + 8, ly + 25), (px + pw - 8, ly + 26)), c_grid, nil, (0, 0));
				lbl := fe.name; col := c_ink;
				if(fe.is_dir){ lbl += "/"; col = c_blue; }
				img.text((px + 14, ly + 5), col, (0, 0), f_ui, clipstr(lbl, f_ui, pw - 28));
			}
			ly += 26;
		}
	}
	img.clipr = oldclip;

	img.draw(Rect((px + 2, ly1), (px + pw - 2, py + ph - 2)), c_barbg, nil, (0, 0));
	cw := f_uibd.width("Cancel") + 20;
	r_dlg_cancel = draw_btn(img, px + pw - 12 - cw, py + ph - 37, "Cancel", 0);
	img.text((px + 12, py + ph - 30), c_muted, (0, 0), f_sm, "Click a .csv file to load (Bank & CC can both be loaded)");
}

draw_reclassify_modal(img: ref Image, w, h: int)
{
	if(rc_txn == nil) return;
	pw := 580; ph := 468;
	if(pw > w - 32) pw = w - 32;
	if(ph > h - 32) ph = h - 32;
	px := (w - pw) / 2;
	py := (h - ph) / 2;
	r_rc_box = Rect((px, py), (px + pw, py + ph));

	# Drop shadow + panel
	img.draw(Rect((px + 4, py + 4), (px + pw + 4, py + ph + 4)), c_border, nil, (0, 0));
	img.draw(r_rc_box, c_bg, nil, (0, 0));
	img.border(r_rc_box, 2, c_blue, (0, 0));

	# Title bar
	img.draw(Rect((px + 2, py + 2), (px + pw - 2, py + 34)), c_blue, nil, (0, 0));
	img.text((px + 12, py + 9), c_bg, (0, 0), f_uibd, "Reclassify Transaction — Learn Rule");

	# Transaction summary strip
	sy := py + 34;
	img.draw(Rect((px + 2, sy), (px + pw - 2, sy + 46)), c_hdrbg, nil, (0, 0));
	img.draw(Rect((px + 2, sy + 45), (px + pw - 2, sy + 46)), c_grid, nil, (0, 0));
	tline1 := sys->sprint("%s  (%s)  %s", rc_txn.date, rc_txn.source, fmt_nzd2(rc_txn.amount));
	img.text((px + 14, sy + 6), c_ink, (0, 0), f_smbd, tline1);
	cur_s := "Current: " + rc_txn.category;
	cw_cur := f_sm.width(cur_s);
	img.text((px + pw - 14 - cw_cur, sy + 6), c_muted, (0, 0), f_sm, cur_s);
	img.text((px + 14, sy + 24), c_body, (0, 0), f_sm, clipstr(rc_txn.desc, f_sm, pw - 28));

	# Match keyword input
	ky := sy + 54;
	img.text((px + 14, ky), c_ink, (0, 0), f_smbd, "Match keyword (saved to /usr/inferno/lib/spend_rules.json):");
	mc := count_kw_matches(rc_kw);
	ms := sys->sprint("Matches %d txn", mc);
	if(mc != 1) ms += "s";
	mw_m := f_smbd.width(ms);
	mcol := c_green;
	if(mc == 0) mcol = c_red;
	img.text((px + pw - 14 - mw_m, ky), mcol, (0, 0), f_smbd, ms);

	r_rc_kw = Rect((px + 14, ky + 18), (px + pw - 14, ky + 46));
	img.draw(r_rc_kw, c_bg, nil, (0, 0));
	img.border(r_rc_kw, 1, c_blue, (0, 0));
	kw_disp := rc_kw;
	if(rc_sel_all && len kw_disp > 0){
		sw := f_ui.width(kw_disp);
		if(sw > r_rc_kw.dx() - 16) sw = r_rc_kw.dx() - 16;
		img.draw(Rect((r_rc_kw.min.x + 6, r_rc_kw.min.y + 4), (r_rc_kw.min.x + 10 + sw, r_rc_kw.max.y - 4)), c_bluebg, nil, (0, 0));
		img.text((r_rc_kw.min.x + 8, r_rc_kw.min.y + 6), c_ink, (0, 0), f_ui, clipstr(kw_disp, f_ui, r_rc_kw.dx() - 16));
	} else {
		img.text((r_rc_kw.min.x + 8, r_rc_kw.min.y + 6), c_ink, (0, 0), f_ui, clipstr(kw_disp + "_", f_ui, r_rc_kw.dx() - 16));
	}

	# Category picker grid (2 columns, scrollable)
	cy_hdr := ky + 56;
	img.text((px + 14, cy_hdr), c_ink, (0, 0), f_smbd, "Assign to category:");
	ly0 := cy_hdr + 18;
	ly1 := py + ph - 52;
	r_rc_list = Rect((px + 14, ly0), (px + pw - 14, ly1));
	img.draw(r_rc_list, c_bg, nil, (0, 0));
	img.border(r_rc_list, 1, c_grid, (0, 0));

	n := len rules;
	r_rc_cats = array[n] of Rect;
	oldclip := img.clipr;
	img.clipr = r_rc_list;
	col_w := (r_rc_list.dx() - 18) / 2;
	for(i := 0; i < n; i++){
		col := i % 2;
		row := i / 2;
		cx0 := r_rc_list.min.x + 6 + col * (col_w + 6);
		cy0 := r_rc_list.min.y + 6 + row * 30 - rc_scroll;
		cr := Rect((cx0, cy0), (cx0 + col_w, cy0 + 26));
		r_rc_cats[i] = cr;
		if(cr.max.y < ly0 || cr.min.y > ly1) continue;
		bg := c_barbg; bdr := c_grid; fg := c_ink;
		if(i == rc_sel_rule){ bg = c_bluebg; bdr = c_blue; fg = c_blue; }
		img.draw(cr, bg, nil, (0, 0));
		img.border(cr, 1, bdr, (0, 0));
		dc := type_color(rules[i].rtype);
		img.draw(Rect((cx0 + 7, cy0 + 10), (cx0 + 13, cy0 + 16)), dc, nil, (0, 0));
		img.text((cx0 + 18, cy0 + 6), fg, (0, 0), f_smbd, clipstr(rules[i].category, f_smbd, col_w - 24));
	}
	img.clipr = oldclip;

	# Footer
	img.draw(Rect((px + 2, ly1 + 6), (px + pw - 2, py + ph - 2)), c_barbg, nil, (0, 0));
	if(rc_err != "")
		img.text((px + 14, py + ph - 30), c_red, (0, 0), f_smbd, rc_err);
	else
		img.text((px + 14, py + ph - 30), c_muted, (0, 0), f_sm, "Enter: Save Rule   Esc: Cancel");
	sw := f_uibd.width("Save Rule") + 22;
	cw := f_uibd.width("Cancel") + 20;
	r_rc_save   = draw_btn(img, px + pw - 14 - sw, py + ph - 38, "Save Rule", 1);
	r_rc_cancel = draw_btn(img, r_rc_save.min.x - 8 - cw, py + ph - 38, "Cancel", 0);
}

draw_statusbar(img: ref Image, w, h: int)
{
	y0 := h - STAT_H;
	img.draw(Rect((0, y0), (w, h)), c_barbg, nil, (0, 0));
	img.draw(Rect((0, y0), (w, y0 + 1)), c_border, nil, (0, 0));
	ty := y0 + (STAT_H - f_sm.height) / 2;
	img.text((12, ty), c_muted, (0, 0), f_sm, status_msg);
	hint := "O: Load CSV   Tab: View   S: Sync Improv   Q: Quit";
	hw := f_sm.width(hint);
	if(12 + f_sm.width(status_msg) + 20 + hw < w)
		img.text((w - 12 - hw, ty), c_muted, (0, 0), f_sm, hint);
}

# --- Self-Test (-t) ---

assert_cls(desc: string, amt: real, exp_cat, exp_type: string)
{
	(cat, rt) := classify(desc, amt);
	if(cat != exp_cat || rt != exp_type){
		sys->fprint(sys->fildes(2), "FAIL classify(%q, %.2f): got (%q, %q), want (%q, %q)\n",
			desc, amt, cat, rt, exp_cat, exp_type);
		raise "fail:test";
	}
}

run_selftest()
{
	# Always run self-test against the generic tracked ruleset so -t is portable
	load_rules_from(DEF_RULES);
	if(len rules < 10){
		sys->fprint(sys->fildes(2), "FAIL: expected generic rules, got %d\n", len rules);
		raise "fail:test";
	}
	assert_cls("MYRENT RENTAL PROPERTY | DD | ", -450.0, "Excluded (Rental / Non-FIRE)", "excluded");
	assert_cls("CREDIT CARD PAYMENT | PAYMENT | ", -2500.0, "CC Payment", "transfer");
	assert_cls("VANGUARD ETF | AP | ", -3000.0, "Investments", "investment");
	assert_cls("ACME CORP SALARY | DIRECT CREDIT | ", 10000.0, "Income", "income");
	assert_cls("INTERNAL TRANSFER | TRANSFER | ", -500.0, "Internal Transfer / Savings", "transfer");
	assert_cls("PAYMENT RECEIVED THANK YOU |  | ", 95.0, "CC Payment", "transfer");
	assert_cls("CITY DENTAL CLINIC | PURCHASES | ", -350.0, "Health, Pharmacy & Dental", "expense");
	assert_cls("ANTHROPIC CLAUDE SUB | PURCHASES | ", -40.0, "Subscriptions & Digital", "expense");
	assert_cls("PAK N SAVE FUEL | EFTPOS | ", -95.0, "Transport, Fuel & Vehicle", "expense");
	assert_cls("SUPERMARKET CENTRAL | EFTPOS | ", -180.0, "Groceries", "expense");
	assert_cls("UBER EATS | VISA ", -38.0, "Dining & Takeaway", "expense");
	assert_cls("UBER TRIP | VISA ", -24.0, "Transport, Fuel & Vehicle", "expense");
	assert_cls("CITY COUNCIL RATES | DD | ", -600.0, "Housing, Rates & Utilities", "expense");

	# Verify Bank & CC CSV parsing + FIRE spend + savings rate
	bcsv := "/tmp/spend_test_bank.csv";
	ccsv := "/tmp/spend_test_cc.csv";
	bfd := sys->create(bcsv, Sys->OWRITE, 8r600);
	sys->fprint(bfd, "Date,Amount,Other Party,Description,Reference,Particulars,Analysis Code\n");
	sys->fprint(bfd, "01/01/2026,10000.00,\"ACME CORP SALARY\",\"DIRECT CREDIT\",\"\",\"\",\"\"\n");
	sys->fprint(bfd, "15/06/2026,-2000.00,\"SUPERMARKET CENTRAL\",\"EFTPOS\",\"\",\"\",\"\"\n");
	sys->fprint(bfd, "31/12/2026,-1000.00,\"MYRENT RENTAL PROPERTY\",\"RATES\",\"\",\"\",\"\"\n");
	bfd = nil;
	cfd := sys->create(ccsv, Sys->OWRITE, 8r600);
	sys->fprint(cfd, "Process Date,Amount,Other Party,Credit Plan Name,Transaction Date,Foreign Details,City,Country Code\n");
	sys->fprint(cfd, "02/12/2026,-500.00,\"UBER EATS                \",\"STANDARD\",\"01/12/2026\",\"\",\"\",\"\"\n");
	sys->fprint(cfd, "03/12/2026,-500.00,\"HOTEL SAMPLE             \",\"STANDARD\",\"02/12/2026\",\"\",\"\",\"\"\n");
	cfd = nil;

	loaded_files = array[0] of string;
	txns = array[0] of ref Txn;
	e1 := add_csv_file(bcsv, 0);
	e2 := add_csv_file(ccsv, 0);
	sys->remove(bcsv);
	sys->remove(ccsv);
	if(e1 != nil || e2 != nil){
		sys->fprint(sys->fildes(2), "FAIL CSV load: %s / %s\n", e1, e2);
		raise "fail:test";
	}
	recompute_metrics();
	# Income=10000, Expense=2000+500+500=3000 (rental excluded), Savings rate=70.0%
	if(total_income != 10000.0 || total_expense != 3000.0 || savings_rate_pct < 69.9 || savings_rate_pct > 70.1){
		sys->fprint(sys->fildes(2), "FAIL metrics: inc=%.0f exp=%.0f sav=%.1f%%\n",
			total_income, total_expense, savings_rate_pct);
		raise "fail:test";
	}
	# Verify keyword suggestion, rule learning, and JSON save/reload round-trip
	kw := suggest_keyword("3711Wellington Water - BILL PAYMENT");
	if(kw != "WELLINGTON WATER"){
		sys->fprint(sys->fildes(2), "FAIL suggest_keyword: got %q, want WELLINGTON WATER\n", kw);
		raise "fail:test";
	}
	hidx := -1;
	for(ri := 0; ri < len rules; ri++)
		if(rules[ri].category == "Housing, Rates & Utilities"){ hidx = ri; break; }
	tpath := "/tmp/spend_rules_selftest.json";
	sample := ref Txn("2026-12-17", "2026-12", 0, "Bank", -637.46, "3711Wellington Water - BILL PAYMENT", "3711Wellington Water | BILL PAYMENT", "Other / Misc", "expense");
	(nil, lerr) := learn_rule("WELLINGTON WATER TEST", hidx, sample, tpath);
	if(lerr != nil){
		sys->remove(tpath);
		sys->fprint(sys->fildes(2), "FAIL learn_rule: %s\n", lerr);
		raise "fail:test";
	}
	load_rules_from(tpath);
	sys->remove(tpath);
	assert_cls("3711WELLINGTON WATER TEST | BILL PAYMENT", -637.46, "Housing, Rates & Utilities", "expense");

	sys->print("wm/spend: self-test passed (%d rules, Bank+CC CSV, inc=$10,000, exp=$3,000, savings=%.1f%%, last_month=%s, learn_rule=OK)\n",
		len rules, savings_rate_pct, last_month);
}
