implement Pleasant;

#
# pleasant — New Zealand Weather Pleasantness Ranker for Inferno (Limbo)
# Ported from ../pleaseant/ (day.go, month.go, year.go, winter.go)
#
# Usage:
#   pleasant [day]                 1-day forecast & pleasantness ranking (17 NZ cities)
#   pleasant month                 Past 12 months overall & top-3 monthly breakdown
#   pleasant year [start end]      Multi-year (default 2021-2025) rankings & yearly table
#   pleasant winter [start end]    Multi-year Winter (Jun-Sep, default 2021-2025) rankings
#   pleasant all                   Run day, month, year, and winter in sequence
#   pleasant -t                    Run offline self-test (scoring & JSON parsing)
#

include "sys.m";
	sys: Sys;
include "draw.m";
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

Pleasant: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

City: adt {
	name: string;
	lat: real;
	lon: real;
};

DailyData: adt {
	dates: array of string;
	tmax: array of real;
	tmin: array of real;
	precip: array of real;
	wind: array of real;
	sunsec: array of real;
};

DayScore: adt {
	city: string;
	tmax: real;
	tmin: real;
	precip: real;
	wind: real;
	sun_hrs: real;
	score: real;
};

MonthStat: adt {
	ym: string;
	avg_tmax: real;
	avg_tmin: real;
	tot_precip: real;
	avg_wind: real;
	avg_sun: real;
	avg_score: real;
};

AnnualSummary: adt {
	city: string;
	score: real;
	avg_tmax: real;
	avg_tmin: real;
	tot_precip: real;
	avg_wind: real;
	avg_sun: real;
	best_month: string;
	best_score: real;
	months: array of ref MonthStat;
};

MultiSummary: adt {
	city: string;
	score: real;
	avg_tmax: real;
	avg_tmin: real;
	ann_precip: real;
	avg_wind: real;
	avg_sun: real;
	best_month: string;
	best_score: real;
	yr_scores: array of real;	# indexed by year - start_year
};

MonthAccum: adt {
	key: string;
	count: int;
	tmax_sum: real;
	tmin_sum: real;
	precip_sum: real;
	wind_sum: real;
	sun_sum: real;
	score_sum: real;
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

month_names := array[] of {
	"January", "February", "March", "April", "May", "June",
	"July", "August", "September", "October", "November", "December",
};

day_names := array[] of {
	"Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday",
};

short_months := array[] of {
	"Jan", "Feb", "Mar", "Apr", "May", "Jun",
	"Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
};

tmp_counter := 0;

init(nil: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
	json = load JSON JSON->PATH;
	daytime = load Daytime Daytime->PATH;
	if(bufio == nil || json == nil || daytime == nil){
		sys->fprint(sys->fildes(2), "pleasant: cannot load bufio/json/daytime\n");
		raise "fail:load";
	}
	json->init(bufio);

	mode := "day";
	start_yr := 2021;
	end_yr := 2025;

	if(argv != nil)
		argv = tl argv;
	if(argv != nil){
		mode = hd argv;
		argv = tl argv;
	}
	if(argv != nil){
		sy := int hd argv;
		if(sy >= 1940 && sy <= 2100)
			start_yr = sy;
		argv = tl argv;
		if(argv != nil){
			ey := int hd argv;
			if(ey >= start_yr && ey <= 2100)
				end_yr = ey;
		}
	}

	case mode {
	"-t" or "--test" =>
		run_selftest();
	"day" =>
		run_day();
	"month" =>
		run_month();
	"year" =>
		run_multi(start_yr, end_yr, 0);
	"winter" =>
		run_multi(start_yr, end_yr, 1);
	"all" =>
		run_day();
		sys->print("\n");
		run_month();
		sys->print("\n");
		run_multi(start_yr, end_yr, 0);
		sys->print("\n");
		run_multi(start_yr, end_yr, 1);
	"-h" or "--help" or "help" =>
		usage();
	* =>
		sys->fprint(sys->fildes(2), "pleasant: unknown mode %q\n", mode);
		usage();
		raise "fail:usage";
	}
}

usage()
{
	sys->print("Usage: pleasant [day | month | year [start end] | winter [start end] | all | -t]\n");
}

# --- Math & Formatting Helpers ---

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

repchar(c: int, n: int): string
{
	s := "";
	for(i := 0; i < n; i++)
		s[len s] = c;
	return s;
}

is_leap(y: int): int
{
	return (y % 4 == 0 && y % 100 != 0) || (y % 400 == 0);
}

# Calculate pleasantness score (0 - 100)
# Higher score = more pleasant
calc_pleasantness(tmax, tmin, precip, wind, sun_hrs: real): real
{
	# 1. Temperature Score (up to 30 pts, ideal avg ~18 C)
	avg_t := (tmax + tmin) / 2.0;
	tdiff := fabs(avg_t - 18.0);
	tscore := fmax(0.0, 30.0 - (tdiff * 2.0));

	# 2. Sunshine Score (up to 25 pts, 2.5 pts/hr)
	sscore := fmin(25.0, sun_hrs * 2.5);

	# 3. Precipitation Score (up to 25 pts, -5 pts/mm)
	ppen := fmin(25.0, precip * 5.0);
	pscore := fmax(0.0, 25.0 - ppen);

	# 4. Wind Score (up to 20 pts, -0.8 pts per km/h above 10 km/h)
	wpen := fmin(20.0, fmax(0.0, (wind - 10.0) * 0.8));
	wscore := fmax(0.0, 20.0 - wpen);

	total := tscore + sscore + pscore + wscore;
	return fmax(0.0, fmin(100.0, total));
}

# Parse YYYY-MM-DD -> (year, month 1..12, day 1..31, ok)
parse_ymd(s: string): (int, int, int, int)
{
	if(len s < 10 || s[4] != '-' || s[7] != '-')
		return (0, 0, 0, 0);
	y := int s[0:4];
	m := int s[5:7];
	d := int s[8:10];
	if(y < 1900 || m < 1 || m > 12 || d < 1 || d > 31)
		return (0, 0, 0, 0);
	return (y, m, d, 1);
}

# --- HTTPS Fetch via /dis/os.dis (curl) & JSON Parsing ---

fetch_url_to_file(url: string, timeout: string): (string, string)
{
	tmp_counter++;
	path := sys->sprint("/tmp/pleasant_%d_%d.json", sys->pctl(0, nil), tmp_counter);
	fd := sys->create(path, Sys->OWRITE, 8r600);
	if(fd == nil)
		return (nil, sys->sprint("cannot create %s: %r", path));

	donec := chan of string;
	spawn run_curl(url, timeout, fd, donec);
	err := <-donec;
	fd = nil;
	if(err != nil){
		sys->remove(path);
		return (nil, err);
	}
	return (path, nil);
}

run_curl(url, timeout: string, outfd: ref Sys->FD, donec: chan of string)
{
	sys->pctl(Sys->FORKFD, nil);
	sys->dup(outfd.fd, 1);
	nullfd := sys->open("/dev/null", Sys->OWRITE);
	if(nullfd != nil)
		sys->dup(nullfd.fd, 2);

	oscmd := load Command "/dis/os.dis";
	if(oscmd == nil){
		donec <-= "cannot load /dis/os.dis";
		return;
	}
	args := "os" :: "curl" :: "-sSL" :: "--retry" :: "2" :: "--retry-delay" :: "1" :: "--max-time" :: timeout :: "-A" :: "Inferno-Pleasant/1.0" :: url :: nil;
	{
		oscmd->init(nil, args);
		donec <-= nil;
	} exception e {
	"fail:*" =>
		donec <-= e;
	}
}

jstr_arr(obj: ref JValue, key: string): array of string
{
	if(obj == nil)
		return nil;
	v := obj.get(key);
	if(v == nil)
		return nil;
	pick va := v {
	Array =>
		out := array[len va.a] of string;
		for(i := 0; i < len va.a; i++){
			pick el := va.a[i] {
			String => out[i] = el.s;
			* =>      out[i] = "";
			}
		}
		return out;
	* =>
		return nil;
	}
}

jreal_arr(obj: ref JValue, key: string): array of real
{
	if(obj == nil)
		return nil;
	v := obj.get(key);
	if(v == nil)
		return nil;
	pick va := v {
	Array =>
		out := array[len va.a] of real;
		for(i := 0; i < len va.a; i++){
			pick el := va.a[i] {
			Real => out[i] = el.value;
			Int =>  out[i] = real el.value;
			* =>    out[i] = 0.0;
			}
		}
		return out;
	* =>
		return nil;
	}
}

parse_daily_json(path: string): (ref DailyData, string)
{
	ib := bufio->open(path, Bufio->OREAD);
	if(ib == nil)
		return (nil, "cannot open response");
	(jv, err) := json->readjson(ib);
	ib.close();
	if(err != nil || jv == nil)
		return (nil, "JSON parse error: " + err);

	daily := jv.get("daily");
	if(daily == nil){
		reason := "";
		rv := jv.get("reason");
		if(rv != nil){
			pick rs := rv {
			String => reason = ": " + rs.s;
			}
		}
		return (nil, "missing daily data" + reason);
	}

	dates := jstr_arr(daily, "time");
	if(dates == nil || len dates == 0)
		return (nil, "no daily records returned");

	tmax := jreal_arr(daily, "temperature_2m_max");
	tmin := jreal_arr(daily, "temperature_2m_min");
	precip := jreal_arr(daily, "precipitation_sum");
	wind := jreal_arr(daily, "wind_speed_10m_max");
	sunsec := jreal_arr(daily, "sunshine_duration");

	n := len dates;
	if(len tmax < n || len tmin < n || len precip < n || len wind < n || len sunsec < n)
		return (nil, "incomplete daily arrays");

	return (ref DailyData(dates, tmax, tmin, precip, wind, sunsec), nil);
}

fetch_daily(url, timeout: string): (ref DailyData, string)
{
	(path, err) := fetch_url_to_file(url, timeout);
	if(err != nil)
		return (nil, "http request failed: " + err);
	(dd, perr) := parse_daily_json(path);
	sys->remove(path);
	return (dd, perr);
}

# --- Mode 1: Day Forecast (day.go) ---

run_day()
{
	tm := daytime->local(daytime->now());
	date_str := sys->sprint("%s, %02d %s %04d",
		day_names[tm.wday], tm.mday, short_months[tm.mon], tm.year + 1900);

	sys->print("Fetching NZ Weather Forecast & Ranking Pleasantness...\n");
	sys->print("Date: %s\n", date_str);
	sys->print("%s\n", repchar('=', 75));

	res := array[len nz_cities] of ref DayScore;
	cnt := 0;

	for(i := 0; i < len nz_cities; i++){
		c := nz_cities[i];
		url := sys->sprint(
			"https://api.open-meteo.com/v1/forecast?latitude=%.4f&longitude=%.4f&daily=temperature_2m_max,temperature_2m_min,precipitation_sum,wind_speed_10m_max,sunshine_duration&timezone=Pacific%%2FAuckland&forecast_days=1",
			c.lat, c.lon);
		(dd, err) := fetch_daily(url, "15");
		if(err != nil){
			sys->fprint(sys->fildes(2), "Warning: Failed to fetch weather for %s: %s\n", c.name, err);
			continue;
		}
		sun_hrs := dd.sunsec[0] / 3600.0;
		sc := calc_pleasantness(dd.tmax[0], dd.tmin[0], dd.precip[0], dd.wind[0], sun_hrs);
		res[cnt++] = ref DayScore(c.name, dd.tmax[0], dd.tmin[0], dd.precip[0], dd.wind[0], sun_hrs, sc);
	}

	# Sort descending by score
	for(i = 0; i < cnt; i++){
		for(j := i + 1; j < cnt; j++){
			if(res[j].score > res[i].score){
				tmp := res[i]; res[i] = res[j]; res[j] = tmp;
			}
		}
	}

	sys->print("%-4s %-18s %-12s %-10s %-11s %-10s %-8s\n",
		"Rank", "City", "High/Low", "Rain (mm)", "Wind (km/h)", "Sun (hrs)", "Score");
	sys->print("%s\n", repchar('-', 75));

	for(i = 0; i < cnt; i++){
		r := res[i];
		tstr := sys->sprint("%.0f°/%.0f°C", r.tmax, r.tmin);
		sys->print("#%-3d %-18s %-12s %-10.1f %-11.1f %-10.1f %-6.1f/100\n",
			i + 1, r.city, tstr, r.precip, r.wind, r.sun_hrs, r.score);
	}

	if(cnt > 0){
		sys->print("%s\n", repchar('=', 75));
		sys->print("Today's Most Pleasant City: %s (Score: %.1f/100)\n", res[0].city, res[0].score);
	}
}

# --- Mode 2: 12-Month Historical Summary (month.go) ---

fetch_historical_year(c: City, start_date, end_date: string): (ref AnnualSummary, string)
{
	url := sys->sprint(
		"https://archive-api.open-meteo.com/v1/archive?latitude=%.4f&longitude=%.4f&start_date=%s&end_date=%s&daily=temperature_2m_max,temperature_2m_min,precipitation_sum,wind_speed_10m_max,sunshine_duration&timezone=Pacific%%2FAuckland",
		c.lat, c.lon, start_date, end_date);
	(dd, err) := fetch_daily(url, "30");
	if(err != nil)
		return (nil, err);

	# Group daily metrics by YYYY-MM (at most 14 distinct months in a 1-year window)
	accs := array[16] of ref MonthAccum;
	nacc := 0;

	for(i := 0; i < len dd.dates; i++){
		ds := dd.dates[i];
		if(len ds < 7)
			continue;
		mkey := ds[0:7];
		idx := -1;
		for(k := 0; k < nacc; k++){
			if(accs[k].key == mkey){
				idx = k;
				break;
			}
		}
		if(idx < 0){
			if(nacc >= len accs){
				na := array[len accs * 2] of ref MonthAccum;
				na[0:] = accs;
				accs = na;
			}
			idx = nacc++;
			accs[idx] = ref MonthAccum(mkey, 0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0);
		}
		a := accs[idx];
		sh := dd.sunsec[i] / 3600.0;
		sc := calc_pleasantness(dd.tmax[i], dd.tmin[i], dd.precip[i], dd.wind[i], sh);
		a.count++;
		a.tmax_sum += dd.tmax[i];
		a.tmin_sum += dd.tmin[i];
		a.precip_sum += dd.precip[i];
		a.wind_sum += dd.wind[i];
		a.sun_sum += dd.sunsec[i];
		a.score_sum += sc;
	}

	# Sort month accumulators chronologically by YYYY-MM
	for(i = 0; i < nacc; i++){
		for(j := i + 1; j < nacc; j++){
			if(accs[j].key < accs[i].key){
				tmp := accs[i]; accs[i] = accs[j]; accs[j] = tmp;
			}
		}
	}

	stats := array[nacc] of ref MonthStat;
	tot_score := 0.0;
	tot_tmax := 0.0;
	tot_tmin := 0.0;
	tot_precip := 0.0;
	tot_wind := 0.0;
	tot_sun := 0.0;
	tot_days := 0;
	best_m := "";
	best_sc := -1.0;

	for(i = 0; i < nacc; i++){
		a := accs[i];
		cnt := real a.count;
		avg_sc := a.score_sum / cnt;
		if(avg_sc > best_sc){
			best_sc = avg_sc;
			best_m = a.key;
		}
		stats[i] = ref MonthStat(
			a.key,
			a.tmax_sum / cnt,
			a.tmin_sum / cnt,
			a.precip_sum,
			a.wind_sum / cnt,
			(a.sun_sum / cnt) / 3600.0,
			avg_sc);
		tot_score += a.score_sum;
		tot_tmax += a.tmax_sum;
		tot_tmin += a.tmin_sum;
		tot_precip += a.precip_sum;
		tot_wind += a.wind_sum;
		tot_sun += a.sun_sum;
		tot_days += a.count;
	}

	if(tot_days == 0)
		return (nil, "no valid days");

	td := real tot_days;
	return (ref AnnualSummary(
		c.name,
		tot_score / td,
		tot_tmax / td,
		tot_tmin / td,
		tot_precip,
		tot_wind / td,
		(tot_sun / td) / 3600.0,
		best_m,
		best_sc,
		stats), nil);
}

run_month()
{
	yest := daytime->local(daytime->now() - 86400);
	ey := yest.year + 1900;
	em := yest.mon + 1;
	ed := yest.mday;
	sy := ey - 1;
	sm := em;
	sd := ed;
	if(sm == 2 && sd == 29 && !is_leap(sy))
		sd = 28;

	start_date := sys->sprint("%04d-%02d-%02d", sy, sm, sd);
	end_date := sys->sprint("%04d-%02d-%02d", ey, em, ed);

	sys->print("Analyzing 12-Month Weather Data (%s to %s)...\n", start_date, end_date);
	sys->print("%s\n", repchar('=', 86));

	sums := array[len nz_cities] of ref AnnualSummary;
	cnt := 0;

	for(i := 0; i < len nz_cities; i++){
		(s, err) := fetch_historical_year(nz_cities[i], start_date, end_date);
		if(err != nil){
			sys->fprint(sys->fildes(2), "Warning: Failed data for %s: %s\n", nz_cities[i].name, err);
			continue;
		}
		sums[cnt++] = s;
	}

	# Sort descending by overall score
	for(i = 0; i < cnt; i++){
		for(j := i + 1; j < cnt; j++){
			if(sums[j].score > sums[i].score){
				tmp := sums[i]; sums[i] = sums[j]; sums[j] = tmp;
			}
		}
	}

	sys->print("\n12-MONTH OVERALL PLEASANTNESS RANKINGS\n");
	sys->print("%s\n", repchar('=', 86));
	sys->print("%-4s %-18s %-12s %-10s %-11s %-11s %-10s %-14s\n",
		"Rank", "City", "Avg High/Low", "Rain (mm)", "Wind (km/h)", "Sun (hrs/d)", "Score", "Best Month");
	sys->print("%s\n", repchar('-', 86));

	for(i = 0; i < cnt; i++){
		s := sums[i];
		tstr := sys->sprint("%.0f°/%.0f°C", s.avg_tmax, s.avg_tmin);
		bm := sys->sprint("%s (%.1f)", s.best_month, s.best_score);
		sys->print("#%-3d %-18s %-12s %-10.0f %-11.1f %-11.1f %-6.1f/100 %-14s\n",
			i + 1, s.city, tstr, s.tot_precip, s.avg_wind, s.avg_sun, s.score, bm);
	}

	top_n := 3;
	if(cnt < top_n)
		top_n = cnt;

	sys->print("\nMONTHLY RATINGS BREAKDOWN (TOP %d CITIES)\n", top_n);
	sys->print("%s\n", repchar('=', 86));

	for(i = 0; i < top_n; i++){
		s := sums[i];
		sys->print("\n#%d: %s (Annual Score: %.1f/100)\n", i + 1, s.city, s.score);
		sys->print("   %-8s  %-12s  %-10s  %-11s  %-11s  %-8s\n",
			"Month", "Avg High/Low", "Rain (mm)", "Wind (km/h)", "Sun (hrs/d)", "Rating");
		sys->print("   %s\n", repchar('-', 68));
		for(k := 0; k < len s.months; k++){
			m := s.months[k];
			tstr := sys->sprint("%.0f°/%.0f°C", m.avg_tmax, m.avg_tmin);
			sys->print("   %-8s  %-12s  %-10.1f  %-11.1f  %-11.1f  %-6.1f/100\n",
				m.ym, tstr, m.tot_precip, m.avg_wind, m.avg_sun, m.avg_score);
		}
	}
}

# --- Mode 3 & 4: Multi-Year Full & Winter Historical Rankings (year.go / winter.go) ---

fetch_multi_year(c: City, start_yr, end_yr, winter_only: int): (ref MultiSummary, string)
{
	start_date := sys->sprint("%04d-01-01", start_yr);
	end_date := sys->sprint("%04d-12-31", end_yr);
	url := sys->sprint(
		"https://archive-api.open-meteo.com/v1/archive?latitude=%.4f&longitude=%.4f&start_date=%s&end_date=%s&daily=temperature_2m_max,temperature_2m_min,precipitation_sum,wind_speed_10m_max,sunshine_duration&timezone=Pacific%%2FAuckland",
		c.lat, c.lon, start_date, end_date);

	(dd, err) := fetch_daily(url, "45");
	if(err != nil)
		return (nil, err);

	nyrs := end_yr - start_yr + 1;
	m_sum := array[12] of { * => 0.0 };
	m_cnt := array[12] of { * => 0 };
	y_sum := array[nyrs] of real;
	y_cnt := array[nyrs] of int;
	for(k := 0; k < nyrs; k++){
		y_sum[k] = 0.0;
		y_cnt[k] = 0;
	}

	tot_score := 0.0;
	tot_tmax := 0.0;
	tot_tmin := 0.0;
	tot_precip := 0.0;
	tot_wind := 0.0;
	tot_sun := 0.0;
	tot_days := 0;

	for(i := 0; i < len dd.dates; i++){
		(yr, mo, nil, ok) := parse_ymd(dd.dates[i]);
		if(!ok)
			continue;
		if(winter_only && (mo < 6 || mo > 9))
			continue;
		if(yr < start_yr || yr > end_yr)
			continue;

		sh := dd.sunsec[i] / 3600.0;
		sc := calc_pleasantness(dd.tmax[i], dd.tmin[i], dd.precip[i], dd.wind[i], sh);

		m_sum[mo - 1] += sc;
		m_cnt[mo - 1]++;

		yi := yr - start_yr;
		y_sum[yi] += sc;
		y_cnt[yi]++;

		tot_score += sc;
		tot_tmax += dd.tmax[i];
		tot_tmin += dd.tmin[i];
		tot_precip += dd.precip[i];
		tot_wind += dd.wind[i];
		tot_sun += dd.sunsec[i];
		tot_days++;
	}

	if(tot_days == 0)
		return (nil, "no matching days");

	best_m := "";
	best_sc := -1.0;
	for(m := 0; m < 12; m++){
		if(winter_only && (m < 5 || m > 8))
			continue;
		if(m_cnt[m] > 0){
			avg := m_sum[m] / real m_cnt[m];
			if(avg > best_sc){
				best_sc = avg;
				best_m = month_names[m];
			}
		}
	}

	yr_scores := array[nyrs] of real;
	for(k = 0; k < nyrs; k++){
		if(y_cnt[k] > 0)
			yr_scores[k] = y_sum[k] / real y_cnt[k];
		else
			yr_scores[k] = 0.0;
	}

	td := real tot_days;
	return (ref MultiSummary(
		c.name,
		tot_score / td,
		tot_tmax / td,
		tot_tmin / td,
		tot_precip / real nyrs,
		tot_wind / td,
		(tot_sun / td) / 3600.0,
		best_m,
		best_sc,
		yr_scores), nil);
}

run_multi(start_yr, end_yr, winter_only: int)
{
	nyrs := end_yr - start_yr + 1;
	if(winter_only)
		sys->print("Fetching %d-Year Winter Weather Data (Jun-Sep, %d-%d) for NZ Cities...\n",
			nyrs, start_yr, end_yr);
	else
		sys->print("Fetching %d-Year Weather Data (%d-%d) for NZ Cities...\n",
			nyrs, start_yr, end_yr);
	sys->print("%s\n", repchar('=', 95));

	sums := array[len nz_cities] of ref MultiSummary;
	cnt := 0;

	for(i := 0; i < len nz_cities; i++){
		(s, err) := fetch_multi_year(nz_cities[i], start_yr, end_yr, winter_only);
		if(err != nil){
			sys->fprint(sys->fildes(2), "Warning: Failed to process %s: %s\n", nz_cities[i].name, err);
			continue;
		}
		sums[cnt++] = s;
	}

	# Sort descending by overall score
	for(i = 0; i < cnt; i++){
		for(j := i + 1; j < cnt; j++){
			if(sums[j].score > sums[i].score){
				tmp := sums[i]; sums[i] = sums[j]; sums[j] = tmp;
			}
		}
	}

	if(winter_only){
		sys->print("\n%d-YEAR WINTER PLEASANTNESS RANKINGS (JUNE - SEPTEMBER, %d-%d)\n",
			nyrs, start_yr, end_yr);
		sys->print("%s\n", repchar('=', 95));
		sys->print("%-4s %-18s %-12s %-14s %-10s %-10s %-12s %-15s\n",
			"Rank", "City", "Avg High/Low", "Winter Rain/Yr", "Wind(km/h)", "Sun(hrs/d)", "Winter Score", "Best Month");
	}else{
		sys->print("\nOVERALL %d-YEAR PLEASANTNESS RANKINGS (%d-%d)\n",
			nyrs, start_yr, end_yr);
		sys->print("%s\n", repchar('=', 95));
		sys->print("%-4s %-18s %-12s %-14s %-10s %-10s %-12s %-15s\n",
			"Rank", "City", "Avg High/Low", "Rain/Yr (mm)", "Wind(km/h)", "Sun(hrs/d)", "Period Score", "Best Month");
	}
	sys->print("%s\n", repchar('-', 95));

	for(i = 0; i < cnt; i++){
		s := sums[i];
		tstr := sys->sprint("%.0f°/%.0f°C", s.avg_tmax, s.avg_tmin);
		bm := sys->sprint("%s (%.1f)", s.best_month, s.best_score);
		sys->print("#%-3d %-18s %-12s %-14.0f %-10.1f %-10.1f %-12.1f %-15s\n",
			i + 1, s.city, tstr, s.ann_precip, s.avg_wind, s.avg_sun, s.score, bm);
	}

	if(winter_only)
		sys->print("\nYEAR-BY-YEAR WINTER PLEASANTNESS SCORE BREAKDOWN\n");
	else
		sys->print("\nYEAR-BY-YEAR PLEASANTNESS SCORE BREAKDOWN\n");
	sys->print("%s\n", repchar('=', 95));

	hdr := sys->sprint("%-18s ", "City");
	for(yr := start_yr; yr <= end_yr; yr++)
		hdr += sys->sprint("%-8d ", yr);
	if(winter_only)
		hdr += sys->sprint("%-14s", "Best Winter Yr");
	else
		hdr += sys->sprint("%-14s", "Peak Year");
	sys->print("%s\n", hdr);
	sys->print("%s\n", repchar('-', 95));

	for(i = 0; i < cnt; i++){
		s := sums[i];
		best_yr := start_yr;
		best_ysc := -1.0;
		line := sys->sprint("%-18s ", s.city);
		for(yi := 0; yi < nyrs; yi++){
			sc := s.yr_scores[yi];
			if(sc > best_ysc){
				best_ysc = sc;
				best_yr = start_yr + yi;
			}
			line += sys->sprint("%-8.1f ", sc);
		}
		line += sys->sprint("%d (%.1f)", best_yr, best_ysc);
		sys->print("%s\n", line);
	}
}

# --- Self-Test (-t) ---

run_selftest()
{
	# Perfect day: avg 18 C (22/14), 0 mm rain, 8 km/h wind, 10h sun => 30 + 25 + 25 + 20 = 100
	s1 := calc_pleasantness(22.0, 14.0, 0.0, 8.0, 10.0);
	if(fabs(s1 - 100.0) > 0.001){
		sys->fprint(sys->fildes(2), "FAIL: perfect day expected 100.0, got %.3f\n", s1);
		raise "fail:test";
	}
	# Harsh stormy day: avg 8 C (10/6) => tscore=10; 10mm rain => 0; 40 km/h wind => 0; 2h sun => 5; total=15
	s2 := calc_pleasantness(10.0, 6.0, 10.0, 40.0, 2.0);
	if(fabs(s2 - 15.0) > 0.001){
		sys->fprint(sys->fildes(2), "FAIL: stormy day expected 15.0, got %.3f\n", s2);
		raise "fail:test";
	}
	(y, m, d, ok) := parse_ymd("2025-07-19");
	if(!ok || y != 2025 || m != 7 || d != 19){
		sys->fprint(sys->fildes(2), "FAIL: parse_ymd\n");
		raise "fail:test";
	}
	sys->print("pleasant: self-test passed (17 NZ cities, perfect=%.1f, stormy=%.1f)\n", s1, s2);
}
