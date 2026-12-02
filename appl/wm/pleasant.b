implement WmPleasant;

#
# wm/pleasant — Native Limbo GUI for NZ Weather Pleasantness (Today's Forecast)
#   - Fetches today's Open-Meteo forecast for all 17 major New Zealand cities
#   - 4 concurrent Limbo worker processes stream results live into the ranked table
#   - Hero card shows the #1 (or selected) city with 4-factor score breakdown bars
#   - Click column headers to sort by Score, City, Temp, Rain, Wind, or Sun
#   - Click any city row or use Up/Down arrows to inspect its score breakdown
#   - Press R (or click Refresh) to reload; Q to quit; -t for CLI self-test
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
include "sh.m";
include "tk.m";
include "wmclient.m";
	wmclient: Wmclient;
	Window: import wmclient;
include "keyboard.m";

WmPleasant: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

# Layout constants
BAR_H:  con 46;
HERO_H: con 104;
HDR_H:  con 32;
ROW_H:  con 32;
STAT_H: con 28;
SB_W:   con 10;

# Sort keys
SORT_SCORE, SORT_CITY, SORT_TEMP, SORT_RAIN, SORT_WIND, SORT_SUN: con iota;

# Palette (Neutral Modern Light matching Inferno64 desktop)
C_BG:       con int 16rffffffff;
C_BARBG:    con int 16rf4f4f5ff;
C_HEROBG:   con int 16rf8fafcff;
C_HDRBG:    con int 16rf1f5f9ff;
C_ALTROW:   con int 16rfafafaff;
C_SELBG:    con int 16rdbeafeff;
C_BORDER:   con int 16rd4d4d8ff;
C_SUBBDR:   con int 16re4e4e7ff;
C_INK:      con int 16r09090bff;
C_BODY:     con int 16r27272aff;
C_MUTED:    con int 16r71717aff;
C_BLUE:     con int 16r2563ebff;
C_GREEN:    con int 16r16a34aff;
C_GREENBG:  con int 16rdcfce7ff;
C_AMBER:    con int 16rd97706ff;
C_AMBERBG:  con int 16rfef3c7ff;
C_RED:      con int 16rdc2626ff;
C_REDBG:    con int 16rfee2e2ff;
C_TEAL:     con int 16r0d9488ff;
C_INDIGO:   con int 16r4f46e5ff;
C_TRACK:    con int 16re4e4e7ff;

City: adt {
	name: string;
	lat: real;
	lon: real;
};

CityRow: adt {
	name: string;
	tmax: real;
	tmin: real;
	precip: real;
	wind: real;
	sun_hrs: real;
	tscore: real;
	sscore: real;
	pscore: real;
	wscore: real;
	score: real;
	rank: int;
};

FetchMsg: adt {
	seq: int;
	city: string;
	row: ref CityRow;
	err: string;
};

nz_cities := array[] of {
	City("Auckland",         -36.8485, 174.7633),
	City("Wellington",       -41.2865, 174.7762),
	City("Christchurch",     -43.5321, 172.6362),
	City("Dunedin",          -45.8788, 170.5028),
	City("Hamilton",         -37.7870, 175.2793),
	City("Tauranga",         -37.6878, 176.1651),
	City("Napier-Hastings",  -39.4928, 176.9120),
	City("Nelson",           -41.2706, 173.2840),
	City("Palmerston North", -40.3523, 175.6082),
	City("New Plymouth",     -39.0556, 174.0752),
	City("Invercargill",     -46.4132, 168.3538),
	City("Queenstown",       -45.0312, 168.6626),
	City("Blenheim",         -41.5134, 173.9612),
	City("Alexandra",        -45.2492, 169.3776),
	City("Whanganui",        -39.9300, 175.0500),
	City("Masterton",        -40.9597, 175.6575),
	City("Martinborough",    -41.2190, 175.4600),
};

day_names := array[] of {
	"Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday",
};

short_months := array[] of {
	"Jan", "Feb", "Mar", "Apr", "May", "Jun",
	"Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
};

# Graphics resources
display: ref Display;
f_ui, f_uibd, f_sm, f_big: ref Font;
c_bg, c_barbg, c_herobg, c_hdrbg, c_altrow, c_selbg: ref Image;
c_border, c_subbdr, c_ink, c_body, c_muted, c_blue: ref Image;
c_green, c_greenbg, c_amber, c_amberbg, c_red, c_redbg: ref Image;
c_teal, c_indigo, c_track: ref Image;

bufimg: ref Image;
bufw := 0;
bufh := 0;

# App state
rows: array of ref CityRow;
sel_name := "";
sort_col := SORT_SCORE;
sort_desc := 1;
scroll_y := 0;
fetch_seq := 0;
fetch_done := 0;
fetch_errs := 0;
loading := 0;
date_label := "";
status_msg := "Starting...";
tmp_counter := 0;
resc: chan of ref FetchMsg;

# Interactive hit rects
r_refresh: Rect;
r_hdr_cols: array of Rect;
r_table: Rect;

init(ctxt: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
	json = load JSON JSON->PATH;
	daytime = load Daytime Daytime->PATH;
	if(bufio == nil || json == nil || daytime == nil){
		sys->fprint(sys->fildes(2), "wm/pleasant: cannot load bufio/json/daytime\n");
		raise "fail:load";
	}
	json->init(bufio);

	if(argv != nil && tl argv != nil && hd tl argv == "-t"){
		run_selftest();
		return;
	}

	sys->pctl(Sys->NEWPGRP, nil);

	draw = load Draw Draw->PATH;
	wmclient = load Wmclient Wmclient->PATH;
	if(draw == nil || wmclient == nil){
		sys->fprint(sys->fildes(2), "wm/pleasant: cannot load draw/wmclient\n");
		raise "fail:load";
	}
	wmclient->init();
	if(ctxt == nil)
		ctxt = wmclient->makedrawcontext();
	if(ctxt == nil){
		sys->fprint(sys->fildes(2), "wm/pleasant: no draw context\n");
		raise "fail:nodraw";
	}
	display = ctxt.display;
	init_resources();

	win := wmclient->window(ctxt, "NZ Weather Pleasantness", Wmclient->Appl);
	sz := win.displayr.size();
	ww := 820;
	wh := 720;
	if(ww > sz.x - 40) ww = sz.x - 40;
	if(wh > sz.y - 60) wh = sz.y - 60;
	if(ww < 600) ww = 600;
	if(wh < 440) wh = 440;
	win.reshape(((0, 0), (ww, wh)));
	win.onscreen("place");
	win.startinput("kbd" :: "ptr" :: nil);

	resc = chan of ref FetchMsg;
	rows = array[0] of ref CityRow;
	r_hdr_cols = array[6] of Rect;
	update_date_label();
	start_fetch();
	redraw(win);

	prev_b := 0;
	for(;;) alt {
	ctl := <-win.ctl or
	ctl = <-win.ctxt.ctl =>
		win.wmctl(ctl);
		if(ctl == "exit")
			exit;
		redraw(win);

	msg := <-resc =>
		handle_fetch_msg(win, msg);

	p := <-win.ctxt.ptr =>
		if(win.pointer(*p))
			continue;
		b := p.buttons;
		# Mouse wheel scroll
		if(b & 8){
			scroll_y -= ROW_H * 2;
			clamp_scroll(win);
			redraw(win);
		} else if(b & 16){
			scroll_y += ROW_H * 2;
			clamp_scroll(win);
			redraw(win);
		} else if((b & 1) && !(prev_b & 1)){
			lx := p.xy.x - win.image.r.min.x;
			ly := p.xy.y - win.image.r.min.y;
			handle_click(win, lx, ly);
		}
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
	f_big  = load_font("/fonts/vera/verabd/verabd.18.font");

	c_bg      = display.color(C_BG);
	c_barbg   = display.color(C_BARBG);
	c_herobg  = display.color(C_HEROBG);
	c_hdrbg   = display.color(C_HDRBG);
	c_altrow  = display.color(C_ALTROW);
	c_selbg   = display.color(C_SELBG);
	c_border  = display.color(C_BORDER);
	c_subbdr  = display.color(C_SUBBDR);
	c_ink     = display.color(C_INK);
	c_body    = display.color(C_BODY);
	c_muted   = display.color(C_MUTED);
	c_blue    = display.color(C_BLUE);
	c_green   = display.color(C_GREEN);
	c_greenbg = display.color(C_GREENBG);
	c_amber   = display.color(C_AMBER);
	c_amberbg = display.color(C_AMBERBG);
	c_red     = display.color(C_RED);
	c_redbg   = display.color(C_REDBG);
	c_teal    = display.color(C_TEAL);
	c_indigo  = display.color(C_INDIGO);
	c_track   = display.color(C_TRACK);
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

update_date_label()
{
	tm := daytime->local(daytime->now());
	date_label = sys->sprint("%s, %02d %s %04d",
		day_names[tm.wday], tm.mday, short_months[tm.mon], tm.year + 1900);
}

# --- Math & Scoring ---

fabs(x: real): real
{
	if(x < 0.0)
		return -x;
	return x;
}

fmin(a, b: real): real
{
	if(a < b)
		return a;
	return b;
}

fmax(a, b: real): real
{
	if(a > b)
		return a;
	return b;
}

score_city(name: string, tmax, tmin, precip, wind, sun_hrs: real): ref CityRow
{
	avg_t := (tmax + tmin) / 2.0;
	tdiff := fabs(avg_t - 18.0);
	tscore := fmax(0.0, 30.0 - (tdiff * 2.0));
	sscore := fmin(25.0, sun_hrs * 2.5);
	ppen := fmin(25.0, precip * 5.0);
	pscore := fmax(0.0, 25.0 - ppen);
	wpen := fmin(20.0, fmax(0.0, (wind - 10.0) * 0.8));
	wscore := fmax(0.0, 20.0 - wpen);
	total := fmax(0.0, fmin(100.0, tscore + sscore + pscore + wscore));
	return ref CityRow(name, tmax, tmin, precip, wind, sun_hrs, tscore, sscore, pscore, wscore, total, 0);
}

# --- Concurrent Background Fetching ---

start_fetch()
{
	fetch_seq++;
	seq := fetch_seq;
	fetch_done = 0;
	fetch_errs = 0;
	loading = 1;
	rows = array[0] of ref CityRow;
	sel_name = "";
	scroll_y = 0;
	update_date_label();
	status_msg = sys->sprint("Fetching today's forecast (0/%d cities)...", len nz_cities);
	spawn dispatch_workers(seq);
}

dispatch_workers(seq: int)
{
	jobc := chan of int;
	nworkers := 4;
	for(w := 0; w < nworkers; w++)
		spawn fetch_worker(seq, jobc);
	for(i := 0; i < len nz_cities; i++)
		jobc <-= i;
	for(w = 0; w < nworkers; w++)
		jobc <-= -1;
}

fetch_worker(seq: int, jobc: chan of int)
{
	for(;;){
		idx := <-jobc;
		if(idx < 0)
			return;
		c := nz_cities[idx];
		(row, err) := fetch_city_day(c, idx);
		resc <-= ref FetchMsg(seq, c.name, row, err);
	}
}

fetch_city_day(c: City, idx: int): (ref CityRow, string)
{
	url := sys->sprint(
		"https://api.open-meteo.com/v1/forecast?latitude=%.4f&longitude=%.4f&daily=temperature_2m_max,temperature_2m_min,precipitation_sum,wind_speed_10m_max,sunshine_duration&timezone=Pacific%%2FAuckland&forecast_days=1",
		c.lat, c.lon);
	path := sys->sprint("/tmp/wmpleasant_%d_%d_%d.json", sys->pctl(0, nil), fetch_seq, idx);
	fd := sys->create(path, Sys->OWRITE, 8r600);
	if(fd == nil)
		return (nil, sys->sprint("cannot create temp file: %r"));

	donec := chan of string;
	spawn run_curl(url, fd, donec);
	err := <-donec;
	fd = nil;
	if(err != nil){
		sys->remove(path);
		return (nil, err);
	}

	ib := bufio->open(path, Bufio->OREAD);
	if(ib == nil){
		sys->remove(path);
		return (nil, "cannot open response");
	}
	(jv, jerr) := json->readjson(ib);
	ib.close();
	sys->remove(path);
	if(jerr != nil || jv == nil)
		return (nil, "JSON parse error");

	daily := jv.get("daily");
	if(daily == nil)
		return (nil, "missing daily data");

	(tmax, ok1) := jreal0(daily, "temperature_2m_max");
	(tmin, ok2) := jreal0(daily, "temperature_2m_min");
	(precip, ok3) := jreal0(daily, "precipitation_sum");
	(wind, ok4) := jreal0(daily, "wind_speed_10m_max");
	(sunsec, ok5) := jreal0(daily, "sunshine_duration");
	if(!ok1 || !ok2 || !ok3 || !ok4 || !ok5)
		return (nil, "incomplete forecast fields");

	return (score_city(c.name, tmax, tmin, precip, wind, sunsec / 3600.0), nil);
}

run_curl(url: string, outfd: ref Sys->FD, donec: chan of string)
{
	sys->pctl(Sys->NEWFD, outfd.fd :: nil);
	sys->dup(outfd.fd, 1);
	nullin := sys->open("/dev/null", Sys->OREAD);
	if(nullin != nil)
		sys->dup(nullin.fd, 0);
	nullfd := sys->open("/dev/null", Sys->OWRITE);
	if(nullfd != nil)
		sys->dup(nullfd.fd, 2);

	oscmd := load Command "/dis/os.dis";
	if(oscmd == nil){
		donec <-= "cannot load /dis/os.dis";
		return;
	}
	args := "os" :: "curl" :: "-sSL" :: "--retry" :: "2" :: "--retry-delay" :: "1" :: "--max-time" :: "15" :: "-A" :: "Inferno-WmPleasant/1.0" :: url :: nil;
	{
		oscmd->init(nil, args);
		donec <-= nil;
	} exception e {
	"fail:*" =>
		donec <-= e;
	}
}

jreal0(obj: ref JValue, key: string): (real, int)
{
	v := obj.get(key);
	if(v == nil)
		return (0.0, 0);
	pick va := v {
	Array =>
		if(len va.a == 0)
			return (0.0, 0);
		pick el := va.a[0] {
		Real => return (el.value, 1);
		Int =>  return (real el.value, 1);
		* =>    return (0.0, 1);
		}
	* =>
		return (0.0, 0);
	}
}

handle_fetch_msg(win: ref Window, msg: ref FetchMsg)
{
	if(msg.seq != fetch_seq)
		return;
	fetch_done++;
	if(msg.err != nil || msg.row == nil){
		fetch_errs++;
	} else {
		n := len rows;
		nr := array[n + 1] of ref CityRow;
		if(n > 0)
			nr[0:] = rows;
		nr[n] = msg.row;
		rows = nr;
		assign_ranks_and_sort();
		if(sel_name == "" && len rows > 0)
			sel_name = rows[0].name;
	}

	total := len nz_cities;
	if(fetch_done >= total){
		loading = 0;
		if(fetch_errs > 0)
			status_msg = sys->sprint("Loaded %d/%d cities (%d failed) — Click a city for breakdown", len rows, total, fetch_errs);
		else
			status_msg = sys->sprint("Loaded %d/%d NZ cities — Click a city for breakdown, click headers to sort", len rows, total);
	} else {
		status_msg = sys->sprint("Fetching today's forecast (%d/%d): %s...", fetch_done, total, msg.city);
	}
	redraw(win);
}

assign_ranks_and_sort()
{
	n := len rows;
	if(n == 0)
		return;
	# First rank by score descending
	for(i := 0; i < n; i++){
		for(j := i + 1; j < n; j++){
			if(rows[j].score > rows[i].score){
				tmp := rows[i]; rows[i] = rows[j]; rows[j] = tmp;
			}
		}
	}
	for(i = 0; i < n; i++)
		rows[i].rank = i + 1;

	# Then apply active column sort
	if(sort_col == SORT_SCORE && sort_desc)
		return;
	for(i = 0; i < n; i++){
		for(j := i + 1; j < n; j++){
			if(row_comes_before(rows[j], rows[i])){
				tmp := rows[i]; rows[i] = rows[j]; rows[j] = tmp;
			}
		}
	}
}

row_comes_before(a, b: ref CityRow): int
{
	cmp := 0;
	case sort_col {
	SORT_SCORE =>
		if(a.score < b.score) cmp = -1;
		else if(a.score > b.score) cmp = 1;
	SORT_CITY =>
		if(a.name < b.name) cmp = -1;
		else if(a.name > b.name) cmp = 1;
	SORT_TEMP =>
		at := (a.tmax + a.tmin) / 2.0;
		bt := (b.tmax + b.tmin) / 2.0;
		if(at < bt) cmp = -1;
		else if(at > bt) cmp = 1;
	SORT_RAIN =>
		if(a.precip < b.precip) cmp = -1;
		else if(a.precip > b.precip) cmp = 1;
	SORT_WIND =>
		if(a.wind < b.wind) cmp = -1;
		else if(a.wind > b.wind) cmp = 1;
	SORT_SUN =>
		if(a.sun_hrs < b.sun_hrs) cmp = -1;
		else if(a.sun_hrs > b.sun_hrs) cmp = 1;
	}
	if(sort_desc)
		return cmp > 0;
	return cmp < 0;
}

# --- Input Handling ---

in_rect(x, y: int, r: Rect): int
{
	return x >= r.min.x && x < r.max.x && y >= r.min.y && y < r.max.y;
}

handle_click(win: ref Window, lx, ly: int)
{
	if(in_rect(lx, ly, r_refresh)){
		start_fetch();
		redraw(win);
		return;
	}
	# Column header click -> sort
	for(k := 0; k < len r_hdr_cols; k++){
		if(in_rect(lx, ly, r_hdr_cols[k])){
			col := header_to_sort(k);
			if(sort_col == col)
				sort_desc = !sort_desc;
			else {
				sort_col = col;
				if(col == SORT_CITY || col == SORT_RAIN || col == SORT_WIND)
					sort_desc = 0;
				else
					sort_desc = 1;
			}
			assign_ranks_and_sort();
			redraw(win);
			return;
		}
	}
	# Table row click -> select city
	if(in_rect(lx, ly, r_table)){
		idx := (ly - r_table.min.y + scroll_y) / ROW_H;
		if(idx >= 0 && idx < len rows){
			sel_name = rows[idx].name;
			redraw(win);
		}
	}
}

header_to_sort(k: int): int
{
	case k {
	0 => return SORT_CITY;
	1 => return SORT_TEMP;
	2 => return SORT_RAIN;
	3 => return SORT_WIND;
	4 => return SORT_SUN;
	* => return SORT_SCORE;
	}
}

handle_key(win: ref Window, c: int)
{
	case c {
	'q' or 'Q' =>
		win.wmctl("exit");
	'r' or 'R' =>
		start_fetch();
		redraw(win);
	Keyboard->Up or 'k' =>
		move_sel(win, -1);
	Keyboard->Down or 'j' =>
		move_sel(win, 1);
	Keyboard->Pgup =>
		scroll_y -= ROW_H * 6;
		clamp_scroll(win);
		redraw(win);
	Keyboard->Pgdown =>
		scroll_y += ROW_H * 6;
		clamp_scroll(win);
		redraw(win);
	Keyboard->Home =>
		scroll_y = 0;
		if(len rows > 0) sel_name = rows[0].name;
		redraw(win);
	Keyboard->End =>
		if(len rows > 0) sel_name = rows[len rows - 1].name;
		scroll_y = len rows * ROW_H;
		clamp_scroll(win);
		redraw(win);
	}
}

move_sel(win: ref Window, delta: int)
{
	n := len rows;
	if(n == 0)
		return;
	cur := 0;
	for(i := 0; i < n; i++){
		if(rows[i].name == sel_name){
			cur = i;
			break;
		}
	}
	nxt := cur + delta;
	if(nxt < 0) nxt = 0;
	if(nxt >= n) nxt = n - 1;
	sel_name = rows[nxt].name;
	# Ensure visible
	ry0 := nxt * ROW_H;
	ry1 := ry0 + ROW_H;
	vh := r_table.dy();
	if(ry0 < scroll_y)
		scroll_y = ry0;
	else if(ry1 > scroll_y + vh)
		scroll_y = ry1 - vh;
	clamp_scroll(win);
	redraw(win);
}

clamp_scroll(win: ref Window)
{
	if(win.image == nil)
		return;
	vh := win.image.r.dy() - (BAR_H + HERO_H + HDR_H + STAT_H);
	if(vh < ROW_H) vh = ROW_H;
	max_s := len rows * ROW_H - vh;
	if(max_s < 0) max_s = 0;
	if(scroll_y < 0) scroll_y = 0;
	if(scroll_y > max_s) scroll_y = max_s;
}

# --- Drawing ---

score_colors(sc: real): (ref Image, ref Image)
{
	if(sc >= 75.0)
		return (c_green, c_greenbg);
	if(sc >= 55.0)
		return (c_amber, c_amberbg);
	return (c_red, c_redbg);
}

find_selected(): ref CityRow
{
	if(len rows == 0)
		return nil;
	for(i := 0; i < len rows; i++){
		if(rows[i].name == sel_name)
			return rows[i];
	}
	return rows[0];
}

redraw(win: ref Window)
{
	if(win.image == nil)
		return;
	w := win.image.r.dx();
	h := win.image.r.dy();
	if(w < 100 || h < 100)
		return;

	if(bufimg == nil || bufw != w || bufh != h){
		bufimg = display.newimage(Rect((0, 0), (w, h)), win.image.chans, 0, Draw->White);
		bufw = w;
		bufh = h;
	}
	img := bufimg;
	img.draw(Rect((0, 0), (w, h)), c_bg, nil, (0, 0));

	draw_toolbar(img, w);
	draw_hero(img, w);
	draw_table(img, w, h);
	draw_statusbar(img, w, h);

	win.image.draw(win.image.r, img, nil, (0, 0));
	display.image.flush(Draw->Flushnow);
}

draw_toolbar(img: ref Image, w: int)
{
	img.draw(Rect((0, 0), (w, BAR_H)), c_barbg, nil, (0, 0));
	img.draw(Rect((0, BAR_H - 1), (w, BAR_H)), c_border, nil, (0, 0));

	title := "NZ Weather Pleasantness";
	img.text((14, (BAR_H - f_big.height) / 2), c_ink, (0, 0), f_big, title);
	tx := 14 + f_big.width(title) + 14;
	if(tx + f_ui.width(date_label) + 120 < w)
		img.text((tx, (BAR_H - f_ui.height) / 2 + 1), c_muted, (0, 0), f_ui, date_label);

	lbl := "Refresh";
	if(loading)
		lbl = "Reloading...";
	bw := f_uibd.width(lbl) + 22;
	bh := 28;
	bx := w - 14 - bw;
	by := (BAR_H - bh) / 2;
	r_refresh = Rect((bx, by), (bx + bw, by + bh));
	bg := c_bg;
	bdr := c_border;
	fg := c_ink;
	if(loading){
		bg = c_selbg;
		bdr = c_blue;
		fg = c_blue;
	}
	img.draw(r_refresh, bg, nil, (0, 0));
	img.border(r_refresh, 1, bdr, (0, 0));
	img.text((bx + 11, by + (bh - f_uibd.height) / 2), fg, (0, 0), f_uibd, lbl);
}

draw_hero(img: ref Image, w: int)
{
	y0 := BAR_H;
	y1 := y0 + HERO_H;
	img.draw(Rect((0, y0), (w, y1)), c_herobg, nil, (0, 0));
	img.draw(Rect((0, y1 - 1), (w, y1)), c_border, nil, (0, 0));

	sel := find_selected();
	if(sel == nil){
		msg := "Loading Open-Meteo forecasts for 17 New Zealand cities...";
		if(!loading)
			msg = "No weather data loaded. Click Refresh to try again.";
		img.text((16, y0 + (HERO_H - f_ui.height) / 2), c_muted, (0, 0), f_ui, msg);
		return;
	}

	(sfg, sbg) := score_colors(sel.score);

	# Rank badge
	rk := sys->sprint("#%d", sel.rank);
	rw := f_uibd.width(rk) + 16;
	rr := Rect((14, y0 + 12), (14 + rw, y0 + 38));
	img.draw(rr, sbg, nil, (0, 0));
	img.border(rr, 1, sfg, (0, 0));
	img.text((rr.min.x + 8, rr.min.y + (26 - f_uibd.height) / 2), sfg, (0, 0), f_uibd, rk);

	# City name + subtitle
	cx := rr.max.x + 10;
	img.text((cx, y0 + 12), c_ink, (0, 0), f_big, sel.name);
	sub := sys->sprint("%.0f° / %.0f°C   |   Rain %.1f mm   |   Wind %.1f km/h   |   Sun %.1f hrs",
		sel.tmax, sel.tmin, sel.precip, sel.wind, sel.sun_hrs);
	img.text((14, y0 + 44), c_body, (0, 0), f_ui, sub);

	# Big score badge on right
	sc_str := sys->sprint("%.1f / 100", sel.score);
	sw := f_big.width(sc_str) + 24;
	sr := Rect((w - 14 - sw, y0 + 12), (w - 14, y0 + 48));
	img.draw(sr, sbg, nil, (0, 0));
	img.border(sr, 2, sfg, (0, 0));
	img.text((sr.min.x + 12, sr.min.y + (36 - f_big.height) / 2), sfg, (0, 0), f_big, sc_str);

	# 4-factor score breakdown bars along bottom of hero
	by := y0 + 70;
	gap := 14;
	pad := 14;
	bw := (w - pad * 2 - gap * 3) / 4;
	if(bw < 90)
		return;
	draw_factor(img, pad + (bw + gap) * 0, by, bw, "Temp", sel.tscore, 30.0, c_blue);
	draw_factor(img, pad + (bw + gap) * 1, by, bw, "Sun",  sel.sscore, 25.0, c_amber);
	draw_factor(img, pad + (bw + gap) * 2, by, bw, "Rain", sel.pscore, 25.0, c_teal);
	draw_factor(img, pad + (bw + gap) * 3, by, bw, "Wind", sel.wscore, 20.0, c_indigo);
}

draw_factor(img: ref Image, x, y, bw: int, name: string, val, maxv: real, col: ref Image)
{
	lbl := sys->sprint("%s %.1f/%.0f", name, val, maxv);
	img.text((x, y), c_muted, (0, 0), f_sm, lbl);
	bar_y := y + f_sm.height + 3;
	bar_h := 7;
	img.draw(Rect((x, bar_y), (x + bw, bar_y + bar_h)), c_track, nil, (0, 0));
	fw := int (real bw * (val / maxv));
	if(fw > bw) fw = bw;
	if(fw > 0)
		img.draw(Rect((x, bar_y), (x + fw, bar_y + bar_h)), col, nil, (0, 0));
}

sort_suffix(col: int): string
{
	if(sort_col != col)
		return "";
	if(sort_desc)
		return " v";
	return " ^";
}

draw_table(img: ref Image, w, h: int)
{
	hy0 := BAR_H + HERO_H;
	hy1 := hy0 + HDR_H;
	ty1 := h - STAT_H;
	r_table = Rect((0, hy1), (w - SB_W, ty1));

	# Column X positions (responsive to window width)
	tw := w - SB_W;
	x_rk   := 12;
	x_city := 58;
	x_temp := tw * 33 / 100;
	if(x_temp < 210) x_temp = 210;
	x_rain := x_temp + 106;
	x_wind := x_rain + 90;
	x_sun  := x_wind + 96;
	x_sc   := x_sun + 86;
	if(x_sc > tw - 110) x_sc = tw - 110;

	# Header bar
	img.draw(Rect((0, hy0), (w, hy1)), c_hdrbg, nil, (0, 0));
	img.draw(Rect((0, hy1 - 1), (w, hy1)), c_border, nil, (0, 0));

	r_hdr_cols[0] = Rect((x_city, hy0), (x_temp, hy1));
	r_hdr_cols[1] = Rect((x_temp, hy0), (x_rain, hy1));
	r_hdr_cols[2] = Rect((x_rain, hy0), (x_wind, hy1));
	r_hdr_cols[3] = Rect((x_wind, hy0), (x_sun, hy1));
	r_hdr_cols[4] = Rect((x_sun,  hy0), (x_sc, hy1));
	r_hdr_cols[5] = Rect((x_sc,   hy0), (tw, hy1));

	hy_txt := hy0 + (HDR_H - f_uibd.height) / 2;
	img.text((x_rk,   hy_txt), c_muted, (0, 0), f_uibd, "#");
	img.text((x_city, hy_txt), hdr_col(SORT_CITY),  (0, 0), f_uibd, "City" + sort_suffix(SORT_CITY));
	img.text((x_temp, hy_txt), hdr_col(SORT_TEMP),  (0, 0), f_uibd, "High/Low" + sort_suffix(SORT_TEMP));
	img.text((x_rain, hy_txt), hdr_col(SORT_RAIN),  (0, 0), f_uibd, "Rain" + sort_suffix(SORT_RAIN));
	img.text((x_wind, hy_txt), hdr_col(SORT_WIND),  (0, 0), f_uibd, "Wind" + sort_suffix(SORT_WIND));
	img.text((x_sun,  hy_txt), hdr_col(SORT_SUN),   (0, 0), f_uibd, "Sun" + sort_suffix(SORT_SUN));
	img.text((x_sc,   hy_txt), hdr_col(SORT_SCORE), (0, 0), f_uibd, "Score" + sort_suffix(SORT_SCORE));

	# Rows
	oldclip := img.clipr;
	img.clipr = Rect((0, hy1), (w, ty1));

	n := len rows;
	for(i := 0; i < n; i++){
		ry0 := hy1 + i * ROW_H - scroll_y;
		ry1 := ry0 + ROW_H;
		if(ry1 <= hy1 || ry0 >= ty1)
			continue;

		r := rows[i];
		is_sel := (r.name == sel_name);
		rbg := c_bg;
		if(is_sel)
			rbg = c_selbg;
		else if(i % 2 == 1)
			rbg = c_altrow;
		img.draw(Rect((0, ry0), (tw, ry1)), rbg, nil, (0, 0));
		img.draw(Rect((0, ry1 - 1), (tw, ry1)), c_subbdr, nil, (0, 0));

		ty := ry0 + (ROW_H - f_ui.height) / 2;
		cf := f_ui;
		if(is_sel || r.rank == 1)
			cf = f_uibd;

		img.text((x_rk, ty), c_muted, (0, 0), f_uibd, sys->sprint("#%d", r.rank));
		img.text((x_city, ty), c_ink, (0, 0), cf, r.name);
		img.text((x_temp, ty), c_body, (0, 0), f_ui, sys->sprint("%.0f° / %.0f°C", r.tmax, r.tmin));
		img.text((x_rain, ty), c_body, (0, 0), f_ui, sys->sprint("%.1f mm", r.precip));
		img.text((x_wind, ty), c_body, (0, 0), f_ui, sys->sprint("%.1f km/h", r.wind));
		img.text((x_sun,  ty), c_body, (0, 0), f_ui, sys->sprint("%.1f h", r.sun_hrs));

		# Score bar + value
		(sfg, nil) := score_colors(r.score);
		sc_lbl := sys->sprint("%.1f", r.score);
		img.text((x_sc, ty), sfg, (0, 0), f_uibd, sc_lbl);
		bar_x := x_sc + 44;
		bar_w := tw - bar_x - 12;
		if(bar_w >= 24){
			bar_y := ry0 + (ROW_H - 10) / 2;
			img.draw(Rect((bar_x, bar_y), (bar_x + bar_w, bar_y + 10)), c_track, nil, (0, 0));
			fw := int (real bar_w * (r.score / 100.0));
			if(fw > bar_w) fw = bar_w;
			if(fw > 0)
				img.draw(Rect((bar_x, bar_y), (bar_x + fw, bar_y + 10)), sfg, nil, (0, 0));
		}
	}

	# Scrollbar if needed
	vh := ty1 - hy1;
	tot_h := n * ROW_H;
	if(tot_h > vh && vh > 20){
		img.draw(Rect((tw, hy1), (w, ty1)), c_barbg, nil, (0, 0));
		th := vh * vh / tot_h;
		if(th < 24) th = 24;
		ty := hy1 + scroll_y * (vh - th) / (tot_h - vh);
		img.draw(Rect((tw + 2, ty), (w - 2, ty + th)), c_border, nil, (0, 0));
	}

	img.clipr = oldclip;
}

hdr_col(col: int): ref Image
{
	if(sort_col == col)
		return c_blue;
	return c_body;
}

draw_statusbar(img: ref Image, w, h: int)
{
	y0 := h - STAT_H;
	img.draw(Rect((0, y0), (w, h)), c_barbg, nil, (0, 0));
	img.draw(Rect((0, y0), (w, y0 + 1)), c_border, nil, (0, 0));

	ty := y0 + (STAT_H - f_sm.height) / 2;
	img.text((12, ty), c_muted, (0, 0), f_sm, status_msg);
	hint := "R: Refresh   Up/Down: Select   Q: Quit";
	hw := f_sm.width(hint);
	if(12 + f_sm.width(status_msg) + 20 + hw < w)
		img.text((w - 12 - hw, ty), c_muted, (0, 0), f_sm, hint);
}

# --- Self-Test (-t) ---

run_selftest()
{
	r1 := score_city("Nelson", 22.0, 14.0, 0.0, 8.0, 10.0);
	if(fabs(r1.score - 100.0) > 0.001 || fabs(r1.tscore - 30.0) > 0.001 ||
	   fabs(r1.sscore - 25.0) > 0.001 || fabs(r1.pscore - 25.0) > 0.001 ||
	   fabs(r1.wscore - 20.0) > 0.001){
		sys->fprint(sys->fildes(2), "FAIL: perfect day breakdown\n");
		raise "fail:test";
	}
	r2 := score_city("Invercargill", 10.0, 6.0, 10.0, 40.0, 2.0);
	if(fabs(r2.score - 15.0) > 0.001){
		sys->fprint(sys->fildes(2), "FAIL: stormy day expected 15.0, got %.2f\n", r2.score);
		raise "fail:test";
	}
	sys->print("wm/pleasant: self-test passed (17 NZ cities, perfect=%.1f, stormy=%.1f)\n", r1.score, r2.score);
}
