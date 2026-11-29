implement Redactle;

#
# wm/redactle — Native Limbo Redactle for Inferno
#   - Fetches real Wikipedia articles via en.wikipedia.org/w/api.php
#   - Blacks out every content word (leaving prepositions, articles, and punctuation visible)
#   - Guess words one by one (with plural/singular matching) to reveal occurrences & deduce the title
#   - Click any redacted bar to see its letter count; click any past guess to highlight & jump to it
#   - Daily (date-seeded) & New (random) puzzles from 90+ curated Wikipedia topics, plus Give Up
#   - -t CLI self-test verifying tokenization, redaction, stemming, win detection, and live Wikipedia fetch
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
include "sh.m";
include "tk.m";
include "wmclient.m";
	wmclient: Wmclient;
	Window: import wmclient;
include "keyboard.m";

Redactle: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

# Layout
BAR_H:  con 44;
STAT_H: con 28;

# Palette
C_BG:       con int 16rfafafaff;
C_WHITE:    con int 16rffffffff;
C_BARBG:    con int 16rf4f4f5ff;
C_BORDER:   con int 16rd4d4d8ff;
C_SUBBDR:   con int 16re4e4e7ff;
C_INK:      con int 16r09090bff;
C_BODY:     con int 16r18181bff;
C_MUTED:    con int 16r71717aff;
C_REDACT:   con int 16r18181bff;	# solid black redaction block
C_HILITE:   con int 16rbbf7d0ff;	# emerald-200 highlight for active guess
C_HILITEFG: con int 16r14532dff;
C_ACCENT:   con int 16r2563ebff;
C_ACCENTBG: con int 16rdbeafeff;
C_ACCENTFG: con int 16r1d4ed8ff;
C_WINBG:    con int 16rdcfce7ff;
C_WINFG:    con int 16r15803dff;
C_HITFG:    con int 16r15803dff;

# Token kinds
TOK_WORD, TOK_PUNCT, TOK_SPACE, TOK_NL, TOK_HEAD: con iota;

Tok: adt {
	text: string;
	norm: string;		# lowercase normalized word
	kind: int;
	revealed: int;		# 1 if visible
	is_title: int;		# 1 if part of title
	hit_r: Rect;		# last drawn screen rect (for click-to-count)
};

Guess: adt {
	num: int;
	word: string;
	norm: string;
	hits: int;
};

# Pre-laid-out visual run for fast scrolling & click-testing
Run: adt {
	tok_idx: int;
	x: int;
	y: int;
	w: int;
	h: int;
	is_head: int;
	is_title: int;
};

FetchMsg: adt {
	seq: int;
	title: string;
	body: string;
	err: string;
};

# Globals
display: ref Display;
f_ui, f_uibd, f_sm, f_title, f_head: ref Font;

c_bg, c_white, c_barbg, c_border, c_subbdr, c_ink, c_body, c_muted: ref Image;
c_redact, c_hilite, c_hilitefg, c_accent, c_accentbg, c_accentfg, c_winbg, c_winfg, c_hitfg: ref Image;

bufimg: ref Image;
bufw := 0;
bufh := 0;

# Topics & common words
topics: array of string;
rng_seed := 73194285;

# Game state
art_title := "";
toks: array of ref Tok;
runs: array of ref Run;
doc_total_h := 0;
layout_w := 0;

guesses: array of ref Guess;
n_guesses := 0;
active_norm := "";		# currently highlighted guess word

guess_input := "";
doc_scroll := 0;
hist_scroll := 0;

loading := 0;
solved := 0;
gave_up := 0;
daily_mode := 0;
status_msg := "Loading Wikipedia article...";

fetch_seq := 0;
tmp_counter := 0;
fetchc: chan of ref FetchMsg;

# Hit rects
r_new, r_daily, r_giveup, r_input, r_submit: Rect;
split_x := 620;

init(ctxt: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
	json = load JSON JSON->PATH;
	daytime = load Daytime Daytime->PATH;
	if(bufio == nil || json == nil){
		sys->fprint(sys->fildes(2), "redactle: cannot load bufio/json\n");
		raise "fail:load";
	}
	json->init(bufio);
	init_topics();

	if(argv != nil && tl argv != nil && hd tl argv == "-t"){
		run_selftest();
		return;
	}

	draw = load Draw Draw->PATH;
	wmclient = load Wmclient Wmclient->PATH;
	if(draw == nil || wmclient == nil){
		sys->fprint(sys->fildes(2), "redactle: cannot load draw/wmclient\n");
		raise "fail:load";
	}
	wmclient->init();
	if(ctxt == nil)
		ctxt = wmclient->makedrawcontext();
	if(ctxt == nil){
		sys->fprint(sys->fildes(2), "redactle: no draw context\n");
		raise "fail:nodraw";
	}
	display = ctxt.display;
	rng_seed = sys->millisec() ^ 16r3b5c7d9;
	init_resources();

	win := wmclient->window(ctxt, "Redactle", Wmclient->Appl);
	sz := win.displayr.size();
	ww := sz.x * 84 / 100;
	wh := sz.y * 82 / 100;
	if(ww < 840) ww = 840;
	if(wh < 580) wh = 580;
	if(ww > sz.x - 40) ww = sz.x - 40;
	if(wh > sz.y - 60) wh = sz.y - 60;
	win.reshape(((0, 0), (ww, wh)));
	win.onscreen("place");
	win.startinput("kbd" :: "ptr" :: nil);

	fetchc = chan of ref FetchMsg;
	toks = array[0] of ref Tok;
	runs = array[0] of ref Run;
	guesses = array[256] of ref Guess;

	start_puzzle(0);
	redraw(win);

	prev_b := 0;
	for(;;) alt {
	ctl := <-win.ctl or
	ctl = <-win.ctxt.ctl =>
		if(ctl == "exit")
			exit;
		oldimg := win.image;
		win.wmctl(ctl);
		if(win.image != nil && (win.image != oldimg || win.image.r.dx() != bufw || win.image.r.dy() != bufh)){
			layout_w = 0;
			redraw(win);
		}

	msg := <-fetchc =>
		handle_fetch_msg(win, msg);

	p := <-win.ctxt.ptr =>
		if(win.pointer(*p))
			break;
		if(win.image == nil)
			break;
		if((p.buttons & 8) != 0){
			handle_wheel(win, p.xy, -1);
		} else if((p.buttons & 16) != 0){
			handle_wheel(win, p.xy, 1);
		} else if((p.buttons & 1) != 0 && (prev_b & 1) == 0){
			handle_click(win, p.xy);
		}
		prev_b = p.buttons;

	k := <-win.ctxt.kbd =>
		handle_key(win, k);
	}
}

init_resources()
{
	f_ui = Font.open(display, "/fonts/vera/vera/vera.14.font");
	if(f_ui == nil) f_ui = Font.open(display, "/fonts/pelm/unicode.8.font");
	f_uibd = Font.open(display, "/fonts/vera/verabd/verabd.14.font");
	if(f_uibd == nil) f_uibd = f_ui;
	f_sm = Font.open(display, "/fonts/vera/vera/vera.12.font");
	if(f_sm == nil) f_sm = f_ui;
	f_title = Font.open(display, "/fonts/vera/verabd/verabd.20.font");
	if(f_title == nil) f_title = f_uibd;
	f_head = Font.open(display, "/fonts/vera/verabd/verabd.16.font");
	if(f_head == nil) f_head = f_uibd;

	c_bg       = display.color(C_BG);
	c_white    = display.color(C_WHITE);
	c_barbg    = display.color(C_BARBG);
	c_border   = display.color(C_BORDER);
	c_subbdr   = display.color(C_SUBBDR);
	c_ink      = display.color(C_INK);
	c_body     = display.color(C_BODY);
	c_muted    = display.color(C_MUTED);
	c_redact   = display.color(C_REDACT);
	c_hilite   = display.color(C_HILITE);
	c_hilitefg = display.color(C_HILITEFG);
	c_accent   = display.color(C_ACCENT);
	c_accentbg = display.color(C_ACCENTBG);
	c_accentfg = display.color(C_ACCENTFG);
	c_winbg    = display.color(C_WINBG);
	c_winfg    = display.color(C_WINFG);
	c_hitfg    = display.color(C_HITFG);
}

init_topics()
{
	topics = array[] of {
		"Photosynthesis", "Black hole", "Roman Empire", "Albert Einstein", "Coffee",
		"Solar System", "Chess", "DNA", "Mount Everest", "Printing press",
		"Turing machine", "Great Wall of China", "Quantum mechanics", "Honey bee", "Periodic table",
		"Silk Road", "Volcano", "Octopus", "Internet", "Gravity",
		"Amazon River", "Renaissance", "Moon", "Antarctica", "Penicillin",
		"Origami", "Samurai", "Compass", "Steam engine", "Electric guitar",
		"Piano", "Violin", "Leonardo da Vinci", "Marie Curie", "Isaac Newton",
		"Charles Darwin", "Galileo Galilei", "Ada Lovelace", "Alan Turing", "Nikola Tesla",
		"Ancient Egypt", "Machu Picchu", "Stonehenge", "Eiffel Tower", "Pyramids of Giza",
		"Pacific Ocean", "Sahara", "Himalayas", "Grand Canyon", "Great Barrier Reef",
		"Coral reef", "Rainforest", "Glacier", "Earthquake", "Tsunami",
		"Lightning", "Rainbow", "Aurora", "Comet", "Supernova",
		"Milky Way", "Mars", "Jupiter", "Saturn", "Earth",
		"Oxygen", "Carbon", "Gold", "Diamond", "Water",
		"Electricity", "Magnetism", "Laser", "Transistor", "Microprocessor",
		"Operating system", "Compiler", "Cryptography", "Unix", "Linux",
		"Chocolate", "Tea", "Bread", "Cheese", "Olive oil",
		"Blue whale", "Penguin", "Dolphin", "Elephant", "Cheetah",
		"Butterfly", "Mushroom", "Bamboo", "Sequoia", "Cactus",
		"Olympic Games", "Basketball", "Go (game)", "Cinema", "Photography",
	};
}

# --- Common Words (Always Visible in Redactle) ---

is_common_word(w: string): int
{
	case w {
	"a" or "an" or "the" or
	"in" or "on" or "at" or "to" or "for" or "of" or "with" or "by" or "from" or "as" or
	"into" or "onto" or "upon" or "over" or "under" or "above" or "below" or "between" or
	"among" or "through" or "during" or "before" or "after" or "since" or "until" or
	"without" or "within" or "against" or "across" or "about" or "around" or "near" or
	"off" or "out" or "up" or "down" or "per" or "via" or
	"and" or "or" or "but" or "nor" or "so" or "yet" or
	"is" or "are" or "was" or "were" or "be" or "been" or "being" or
	"it" or "its" or "that" or "this" or "these" or "those" or "which" or "who" or "whom" or
	"not" or "no" or "if" or "then" or "than" or "also" or "such" or "there" or "here" or
	"when" or "where" or "while" or "all" or "any" or "both" or "each" or "more" or "most" or
	"other" or "some" or "only" or "can" or "will" or "may" or "has" or "have" or "had" =>
		return 1;
	}
	return 0;
}

lower_str(s: string): string
{
	out := "";
	for(i := 0; i < len s; i++){
		c := s[i];
		if(c >= 'A' && c <= 'Z')
			c = c - 'A' + 'a';
		out[i] = c;
	}
	return out;
}

is_word_ch(c: int): int
{
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9');
}

# Simple plural/singular matcher (like Redactle)
words_match(guess, tok: string): int
{
	if(guess == "" || tok == "")
		return 0;
	if(guess == tok)
		return 1;
	if(len guess < 3 || len tok < 3)
		return 0;
	# guess + "s" == tok or tok + "s" == guess
	if(guess + "s" == tok || tok + "s" == guess)
		return 1;
	if(guess + "es" == tok || tok + "es" == guess)
		return 1;
	# city <-> cities
	if(len guess >= 3 && guess[len guess - 1] == 'y' && guess[0:len guess - 1] + "ies" == tok)
		return 1;
	if(len tok >= 3 && tok[len tok - 1] == 'y' && tok[0:len tok - 1] + "ies" == guess)
		return 1;
	return 0;
}

# --- Tokenization ---

tokenize_article(title, body: string): array of ref Tok
{
	acc: list of ref Tok;

	# Tokenize title first
	acc = tokenize_text(title, 1, 0, acc);
	acc = ref Tok("\n", "", TOK_NL, 1, 1, Rect((0,0),(0,0))) :: acc;
	acc = ref Tok("\n", "", TOK_NL, 1, 1, Rect((0,0),(0,0))) :: acc;

	# Process body line by line so we recognize Wikipedia "== Heading ==" lines
	pos := 0;
	n := len body;
	while(pos < n){
		end := pos;
		while(end < n && body[end] != '\n')
			end++;
		line := body[pos:end];
		pos = end + 1;

		# Check == Heading ==
		is_hd := 0;
		if(len line >= 4 && line[0] == '=' && line[1] == '='){
			is_hd = 1;
			a := 0; b := len line;
			while(a < b && (line[a] == '=' || line[a] == ' ')) a++;
			while(b > a && (line[b-1] == '=' || line[b-1] == ' ')) b--;
			line = line[a:b];
			# Stop before References / External links / See also
			lo := lower_str(line);
			if(lo == "see also" || lo == "references" || lo == "external links" || lo == "notes" || lo == "further reading")
				break;
		}
		if(line != "")
			acc = tokenize_text(line, 0, is_hd, acc);
		acc = ref Tok("\n", "", TOK_NL, 1, 0, Rect((0,0),(0,0))) :: acc;
	}

	cnt := len acc;
	arr := array[cnt] of ref Tok;
	for(i := cnt - 1; i >= 0; i--){
		arr[i] = hd acc;
		acc = tl acc;
	}
	return arr;
}

tokenize_text(s: string, is_title, is_head: int, acc: list of ref Tok): list of ref Tok
{
	i := 0;
	n := len s;
	while(i < n){
		c := s[i];
		if(c == ' ' || c == '\t' || c == '\r'){
			while(i < n && (s[i] == ' ' || s[i] == '\t' || s[i] == '\r'))
				i++;
			acc = ref Tok(" ", "", TOK_SPACE, 1, is_title, Rect((0,0),(0,0))) :: acc;
		} else if(is_word_ch(c)){
			j := i + 1;
			while(j < n && is_word_ch(s[j]))
				j++;
			w := s[i:j];
			norm := lower_str(w);
			rev := is_common_word(norm);
			k := TOK_WORD;
			if(is_head) k = TOK_HEAD;
			acc = ref Tok(w, norm, k, rev, is_title, Rect((0,0),(0,0))) :: acc;
			i = j;
		} else {
			p := ""; p[0] = c;
			acc = ref Tok(p, "", TOK_PUNCT, 1, is_title, Rect((0,0),(0,0))) :: acc;
			i++;
		}
	}
	return acc;
}

# --- Game Logic ---

check_solved(): int
{
	any_title := 0;
	for(i := 0; i < len toks; i++){
		t := toks[i];
		if(t.is_title && (t.kind == TOK_WORD || t.kind == TOK_HEAD)){
			any_title = 1;
			if(!t.revealed)
				return 0;
		}
	}
	return any_title;
}

reveal_all()
{
	for(i := 0; i < len toks; i++)
		toks[i].revealed = 1;
}

submit_guess(raw: string): int
{
	if(solved || loading || len toks == 0)
		return 0;
	# Strip non-word chars
	w := "";
	for(i := 0; i < len raw; i++)
		if(is_word_ch(raw[i]))
			w[len w] = raw[i];
	if(w == "")
		return 0;
	norm := lower_str(w);

	if(is_common_word(norm)){
		status_msg = "\"" + norm + "\" is already revealed (common word)";
		return 0;
	}

	# Check if already guessed -> just highlight it
	for(i = 0; i < n_guesses; i++){
		if(guesses[i].norm == norm){
			active_norm = norm;
			status_msg = sys->sprint("Already guessed \"%s\" (%d hits)", norm, guesses[i].hits);
			return 1;
		}
	}

	hits := 0;
	for(i = 0; i < len toks; i++){
		t := toks[i];
		if(t.kind == TOK_WORD || t.kind == TOK_HEAD){
			if(words_match(norm, t.norm)){
				t.revealed = 1;
				hits++;
			}
		}
	}

	if(n_guesses >= len guesses){
		ng := array[len guesses * 2] of ref Guess;
		ng[0:] = guesses;
		guesses = ng;
	}
	guesses[n_guesses] = ref Guess(n_guesses + 1, w, norm, hits);
	n_guesses++;
	active_norm = norm;

	if(check_solved()){
		solved = 1;
		reveal_all();
		acc_pct := calc_accuracy();
		status_msg = sys->sprint("SOLVED \"%s\" in %d guesses (%d%% accuracy)!", art_title, n_guesses, acc_pct);
	} else if(hits > 0){
		status_msg = sys->sprint("\"%s\" revealed %d occurrence(s)!", norm, hits);
	} else {
		status_msg = sys->sprint("\"%s\" — 0 matches", norm);
	}
	return 1;
}

calc_accuracy(): int
{
	if(n_guesses == 0) return 0;
	good := 0;
	for(i := 0; i < n_guesses; i++)
		if(guesses[i].hits > 0)
			good++;
	return good * 100 / n_guesses;
}

# --- Wikipedia Networking ---

url_encode(s: string): string
{
	out := "";
	hex := "0123456789ABCDEF";
	for(i := 0; i < len s; i++){
		c := s[i];
		if((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
		   (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.' || c == '~'){
			out[len out] = c;
		} else if(c == ' '){
			out[len out] = '_';
		} else {
			out += sys->sprint("%%%c%c", hex[(c >> 4) & 15], hex[c & 15]);
		}
	}
	return out;
}

jstr(obj: ref JValue, key: string): string
{
	if(obj == nil) return "";
	v := obj.get(key);
	if(v == nil) return "";
	pick x := v {
	String => return x.s;
	*      => return "";
	}
}

fetch_url_to_file(url: string): (string, string)
{
	tmp_counter++;
	path := sys->sprint("/tmp/red_%d_%d.tmp", sys->pctl(0, nil), tmp_counter);
	fd := sys->create(path, Sys->OWRITE, 8r600);
	if(fd == nil)
		return (nil, sys->sprint("cannot create %s: %r", path));

	donec := chan of string;
	spawn run_curl(url, fd, donec);
	err := <-donec;
	fd = nil;
	if(err != nil){
		sys->remove(path);
		return (nil, err);
	}
	return (path, nil);
}

run_curl(url: string, outfd: ref Sys->FD, donec: chan of string)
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
	args := "os" :: "curl" :: "-sSL" :: "--max-time" :: "15" :: "-A" :: "Inferno64-Redactle/1.0" :: url :: nil;
	{
		oscmd->init(nil, args);
		donec <-= nil;
	} exception e {
	"fail:*" =>
		donec <-= e;
	}
}

fetch_wikipedia_article(topic: string): (string, string, string)
{
	url := "https://en.wikipedia.org/w/api.php?action=query&prop=extracts&explaintext=1&redirects=1&titles=" +
		url_encode(topic) + "&format=json&formatversion=2";
	(path, err) := fetch_url_to_file(url);
	if(err != nil)
		return ("", "", err);

	ib := bufio->open(path, Bufio->OREAD);
	if(ib == nil){
		sys->remove(path);
		return ("", "", "cannot open response");
	}
	(jv, jerr) := json->readjson(ib);
	ib.close();
	sys->remove(path);
	if(jerr != nil || jv == nil)
		return ("", "", "JSON parse error: " + jerr);

	q := jv.get("query");
	if(q == nil)
		return ("", "", "missing query");
	pages := q.get("pages");
	if(pages == nil)
		return ("", "", "missing pages");
	pick pa := pages {
	Array =>
		if(len pa.a == 0)
			return ("", "", "no pages returned");
		p0 := pa.a[0];
		title := jstr(p0, "title");
		body := jstr(p0, "extract");
		if(title == "" || body == "")
			return ("", "", "empty article extract");
		if(len body > 16000)
			body = body[0:16000];
		return (title, body, nil);
	* =>
		return ("", "", "unexpected pages format");
	}
}

next_rand(): int
{
	rng_seed = (rng_seed * 1103515245 + 12345) & 16r7fffffff;
	return (rng_seed >> 16) & 16r7fff;
}

start_puzzle(daily: int)
{
	daily_mode = daily;
	fetch_seq++;
	seq := fetch_seq;
	loading = 1;
	solved = 0;
	gave_up = 0;
	n_guesses = 0;
	active_norm = "";
	guess_input = "";
	doc_scroll = 0;
	hist_scroll = 0;
	toks = array[0] of ref Tok;
	runs = array[0] of ref Run;
	layout_w = 0;

	topic := "";
	if(daily && daytime != nil){
		tm := daytime->local(daytime->now());
		seed := (tm.year * 1009 + tm.yday * 37 + 13) & 16r7fffffff;
		topic = topics[seed % len topics];
		status_msg = sys->sprint("Loading Daily Redactle #%d...", tm.yday + 1);
	} else {
		topic = topics[next_rand() % len topics];
		status_msg = "Loading new Wikipedia article...";
	}
	spawn puzzle_worker(seq, topic);
}

puzzle_worker(seq: int, topic: string)
{
	(t, b, err) := fetch_wikipedia_article(topic);
	fetchc <-= ref FetchMsg(seq, t, b, err);
}

handle_fetch_msg(win: ref Window, msg: ref FetchMsg)
{
	if(msg.seq != fetch_seq)
		return;
	loading = 0;
	if(msg.err != nil){
		status_msg = "Fetch error: " + msg.err + " (try New)";
	} else {
		art_title = msg.title;
		toks = tokenize_article(msg.title, msg.body);
		layout_w = 0;
		doc_scroll = 0;
		status_msg = "Type a word and press Enter — click any black bar for its letter count";
	}
	redraw(win);
}

# --- Layout & Rendering ---

rebuild_layout(pane_w: int)
{
	layout_w = pane_w;
	max_x := pane_w - 28;
	if(max_x < 160) max_x = 160;

	acc: list of ref Run;
	x := 18;
	y := 14;
	cur_lh := f_title.height + 8;

	for(i := 0; i < len toks; i++){
		t := toks[i];
		if(t.kind == TOK_NL){
			x = 18;
			y += cur_lh;
			cur_lh = f_ui.height + 7;
			continue;
		}
		f := f_ui;
		is_h := 0;
		if(t.is_title){
			f = f_title;
			cur_lh = f_title.height + 10;
		} else if(t.kind == TOK_HEAD){
			f = f_head;
			is_h = 1;
			cur_lh = f_head.height + 10;
		}

		tw := f.width(t.text);
		if(t.kind == TOK_WORD || t.kind == TOK_HEAD){
			if(tw < 14) tw = 14;
		}

		if(t.kind != TOK_SPACE && x > 18 && x + tw > max_x){
			x = 18;
			y += cur_lh;
		}
		if(t.kind == TOK_SPACE && x == 18)
			continue;

		acc = ref Run(i, x, y, tw, f.height, is_h, t.is_title) :: acc;
		x += tw;
	}
	doc_total_h = y + cur_lh + 30;

	n := len acc;
	runs = array[n] of ref Run;
	for(i = n - 1; i >= 0; i--){
		runs[i] = hd acc;
		acc = tl acc;
	}
}

draw_pill(dst: ref Image, x, y: int, label: string, active: int): Rect
{
	pad := 10;
	tw := f_uibd.width(label);
	h := 26;
	w := tw + pad * 2;
	r := Rect((x, y), (x + w, y + h));
	bg := c_barbg;
	fg := c_ink;
	bdr := c_border;
	if(active){
		bg = c_accentbg;
		fg = c_accentfg;
		bdr = c_accent;
	}
	dst.draw(r, bg, nil, (0, 0));
	dst.border(r, 1, bdr, (0, 0));
	ty := y + (h - f_uibd.height) / 2;
	dst.text((x + pad, ty), fg, (0, 0), f_uibd, label);
	return r;
}

clip_text(f: ref Font, s: string, maxw: int): string
{
	if(f.width(s) <= maxw)
		return s;
	while(len s > 3 && f.width(s + "...") > maxw)
		s = s[0:len s - 1];
	return s + "...";
}

redraw(win: ref Window)
{
	if(win.image == nil)
		return;
	wr := win.image.r;
	w := wr.dx();
	h := wr.dy();
	if(w < 340 || h < 260)
		return;

	if(bufimg == nil || bufw != w || bufh != h){
		bufimg = display.newimage(Rect((0, 0), (w, h)), win.image.chans, 0, Draw->White);
		if(bufimg == nil)
			return;
		bufw = w;
		bufh = h;
	}

	side_w := w * 28 / 100;
	if(side_w < 220) side_w = 220;
	if(side_w > 300) side_w = 300;
	split_x = w - side_w;

	# Top bar
	bufimg.draw(Rect((0, 0), (w, BAR_H)), c_barbg, nil, (0, 0));
	bufimg.draw(Rect((0, BAR_H - 1), (w, BAR_H)), c_border, nil, (0, 0));

	by := (BAR_H - 26) / 2;
	# Redactle badge
	bufimg.draw(Rect((12, by), (34, by + 26)), c_redact, nil, (0, 0));
	bufimg.text((17, by + (26 - f_uibd.height) / 2), c_white, (0, 0), f_uibd, "R");
	bufimg.text((42, (BAR_H - f_head.height) / 2), c_ink, (0, 0), f_head, "REDACTLE");

	gw := f_uibd.width("Give Up") + 20;
	dw := f_uibd.width("Daily") + 20;
	nw := f_uibd.width("New") + 20;
	r_giveup = draw_pill(bufimg, w - 12 - gw, by, "Give Up", 0);
	r_daily  = draw_pill(bufimg, r_giveup.min.x - 6 - dw, by, "Daily", daily_mode);
	r_new    = draw_pill(bufimg, r_daily.min.x - 6 - nw, by, "New", 0);

	# Left/Main Pane: Redacted Article
	bufimg.draw(Rect((0, BAR_H), (split_x, h - STAT_H)), c_white, nil, (0, 0));
	bufimg.draw(Rect((split_x - 1, BAR_H), (split_x, h - STAT_H)), c_border, nil, (0, 0));

	top_y := BAR_H;
	bot_y := h - STAT_H;

	if(solved){
		# Green victory banner strip at top of article
		bufimg.draw(Rect((0, top_y), (split_x - 1, top_y + 34)), c_winbg, nil, (0, 0));
		bufimg.draw(Rect((0, top_y + 33), (split_x - 1, top_y + 34)), c_border, nil, (0, 0));
		vmsg := sys->sprint("Solved: %s  (%d guesses, %d%% accuracy)", art_title, n_guesses, calc_accuracy());
		if(gave_up) vmsg = sys->sprint("Revealed: %s  (%d guesses)", art_title, n_guesses);
		bufimg.text((16, top_y + (34 - f_uibd.height) / 2), c_winfg, (0, 0), f_uibd, clip_text(f_uibd, vmsg, split_x - 32));
		top_y += 34;
	}

	if(loading){
		bufimg.text((20, top_y + 24), c_muted, (0, 0), f_ui, "Fetching Wikipedia article...");
	} else {
		if(layout_w != split_x)
			rebuild_layout(split_x);

		# Reset hit rects before drawing visible runs
		for(i := 0; i < len toks; i++)
			toks[i].hit_r = Rect((0, 0), (0, 0));

		for(i = 0; i < len runs; i++){
			rn := runs[i];
			sy := top_y + rn.y - doc_scroll;
			if(sy + rn.h < top_y || sy > bot_y)
				continue;
			if(sy < top_y || sy + rn.h > bot_y)
				continue;

			t := toks[rn.tok_idx];
			rr := Rect((rn.x, sy), (rn.x + rn.w, sy + rn.h));
			t.hit_r = rr;

			f := f_ui;
			if(rn.is_title) f = f_title;
			else if(rn.is_head) f = f_head;

			if(!t.revealed){
				# Solid black redaction bar (slightly inset vertically)
				br := Rect((rn.x, sy + 2), (rn.x + rn.w, sy + rn.h - 1));
				bufimg.draw(br, c_redact, nil, (0, 0));
			} else {
				hi := 0;
				if(active_norm != "" && (t.kind == TOK_WORD || t.kind == TOK_HEAD) && words_match(active_norm, t.norm))
					hi = 1;
				if(hi){
					bufimg.draw(Rect((rn.x - 1, sy), (rn.x + rn.w + 1, sy + rn.h)), c_hilite, nil, (0, 0));
					bufimg.text((rn.x, sy), c_hilitefg, (0, 0), f, t.text);
				} else {
					bufimg.text((rn.x, sy), c_body, (0, 0), f, t.text);
				}
			}
		}
	}

	# Right Sidebar: Guess Input + Stats + Guess History
	bufimg.draw(Rect((split_x, BAR_H), (w, h - STAT_H)), c_bg, nil, (0, 0));
	sx := split_x + 10;
	sw := w - split_x - 20;

	# Input box + Go button
	iy := BAR_H + 10;
	go_w := 44;
	r_input = Rect((sx, iy), (sx + sw - go_w - 6, iy + 28));
	r_submit = Rect((r_input.max.x + 6, iy), (sx + sw, iy + 28));
	bufimg.draw(r_input, c_white, nil, (0, 0));
	bufimg.border(r_input, 1, c_accent, (0, 0));
	itxt := guess_input + "|";
	if(guess_input == "")
		bufimg.text((sx + 8, iy + (28 - f_ui.height) / 2), c_muted, (0, 0), f_ui, "Guess word...");
	else
		bufimg.text((sx + 8, iy + (28 - f_ui.height) / 2), c_ink, (0, 0), f_ui, clip_text(f_ui, itxt, r_input.dx() - 14));

	bufimg.draw(r_submit, c_accent, nil, (0, 0));
	gtw := f_uibd.width("Go");
	bufimg.text((r_submit.min.x + (go_w - gtw) / 2, iy + (28 - f_uibd.height) / 2), c_white, (0, 0), f_uibd, "Go");

	# Stats strip
	st_y := iy + 36;
	stat_s := sys->sprint("Guesses: %d   Acc: %d%%", n_guesses, calc_accuracy());
	bufimg.text((sx, st_y), c_muted, (0, 0), f_sm, stat_s);
	bufimg.draw(Rect((sx, st_y + 18), (sx + sw, st_y + 19)), c_border, nil, (0, 0));

	# Guess history list (newest first)
	hy0 := st_y + 24;
	row_h := 24;
	hy := hy0 - hist_scroll;
	for(gi := n_guesses - 1; gi >= 0; gi--){
		g := guesses[gi];
		if(hy >= hy0 && hy + row_h <= h - STAT_H){
			gr := Rect((sx, hy), (sx + sw, hy + row_h - 1));
			if(active_norm == g.norm)
				bufimg.draw(gr, c_hilite, nil, (0, 0));
			else
				bufimg.draw(gr, c_white, nil, (0, 0));
			bufimg.draw(Rect((sx, hy + row_h - 1), (sx + sw, hy + row_h)), c_subbdr, nil, (0, 0));

			fg := c_muted;
			if(g.hits > 0) fg = c_hitfg;
			lbl := sys->sprint("#%d  %s", g.num, g.word);
			bufimg.text((sx + 6, hy + 4), fg, (0, 0), f_sm, clip_text(f_sm, lbl, sw - 48));
			hs := sys->sprint("%d", g.hits);
			hw := f_uibd.width(hs);
			bufimg.text((sx + sw - hw - 8, hy + 4), fg, (0, 0), f_sm, hs);
		}
		hy += row_h;
	}

	# Bottom status bar
	stat_r := Rect((0, h - STAT_H), (w, h));
	bufimg.draw(stat_r, c_barbg, nil, (0, 0));
	bufimg.draw(Rect((0, h - STAT_H), (w, h - STAT_H + 1)), c_border, nil, (0, 0));
	bsy := h - STAT_H + (STAT_H - f_sm.height) / 2;
	bufimg.text((12, bsy), c_ink, (0, 0), f_sm, clip_text(f_sm, status_msg, w - 24));

	win.image.draw(wr, bufimg, nil, (0, 0));
	display.image.flush(Draw->Flushnow);
}

# --- Input Handling ---

in_rect(p: Point, r: Rect): int
{
	return p.x >= r.min.x && p.x < r.max.x && p.y >= r.min.y && p.y < r.max.y;
}

jump_to_first_match(norm: string)
{
	for(i := 0; i < len runs; i++){
		rn := runs[i];
		t := toks[rn.tok_idx];
		if(t.revealed && (t.kind == TOK_WORD || t.kind == TOK_HEAD) && words_match(norm, t.norm)){
			doc_scroll = rn.y - 60;
			if(doc_scroll < 0) doc_scroll = 0;
			return;
		}
	}
}

handle_click(win: ref Window, screen_pt: Point)
{
	local := screen_pt.sub(win.image.r.min);

	if(local.y < BAR_H){
		if(in_rect(local, r_new)){
			start_puzzle(0);
			redraw(win);
			return;
		}
		if(in_rect(local, r_daily)){
			start_puzzle(1);
			redraw(win);
			return;
		}
		if(in_rect(local, r_giveup)){
			if(!solved && !loading && len toks > 0){
				solved = 1;
				gave_up = 1;
				reveal_all();
				status_msg = "Revealed: " + art_title;
				redraw(win);
			}
			return;
		}
		return;
	}

	if(in_rect(local, r_submit)){
		if(submit_guess(guess_input))
			guess_input = "";
		redraw(win);
		return;
	}

	# Click inside article pane: check if user clicked a blacked-out bar for letter count!
	if(local.x < split_x && local.y >= BAR_H && local.y < win.image.r.dy() - STAT_H){
		for(i := 0; i < len toks; i++){
			t := toks[i];
			if(!t.revealed && in_rect(local, t.hit_r)){
				status_msg = sys->sprint("Redacted word: %d letters", len t.text);
				redraw(win);
				return;
			}
		}
		return;
	}

	# Click inside right sidebar guess history: highlight & jump to matches
	hy0 := BAR_H + 10 + 36 + 24;
	if(local.x >= split_x && local.y >= hy0 && local.y < win.image.r.dy() - STAT_H){
		row_idx := (local.y - hy0 + hist_scroll) / 24;
		gi := n_guesses - 1 - row_idx;
		if(gi >= 0 && gi < n_guesses){
			active_norm = guesses[gi].norm;
			if(guesses[gi].hits > 0)
				jump_to_first_match(active_norm);
			status_msg = sys->sprint("Highlighting \"%s\" (%d hits)", guesses[gi].word, guesses[gi].hits);
			redraw(win);
		}
	}
}

handle_wheel(win: ref Window, screen_pt: Point, dir: int)
{
	local := screen_pt.sub(win.image.r.min);
	h := win.image.r.dy();
	if(local.x < split_x){
		doc_scroll += dir * 72;
		max_s := doc_total_h - (h - BAR_H - STAT_H);
		if(max_s < 0) max_s = 0;
		if(doc_scroll < 0) doc_scroll = 0;
		if(doc_scroll > max_s) doc_scroll = max_s;
	} else {
		hist_scroll += dir * 48;
		max_h := n_guesses * 24 - (h - BAR_H - STAT_H - 80);
		if(max_h < 0) max_h = 0;
		if(hist_scroll < 0) hist_scroll = 0;
		if(hist_scroll > max_h) hist_scroll = max_h;
	}
	redraw(win);
}

handle_key(win: ref Window, k: int)
{
	if(k == 17)	# Ctrl+Q
		exit;

	if(k == Keyboard->Pgdown){
		doc_scroll += 260;
		redraw(win);
		return;
	}
	if(k == Keyboard->Pgup){
		doc_scroll -= 260;
		if(doc_scroll < 0) doc_scroll = 0;
		redraw(win);
		return;
	}
	if(k == Keyboard->Down){
		doc_scroll += 72;
		redraw(win);
		return;
	}
	if(k == Keyboard->Up){
		doc_scroll -= 72;
		if(doc_scroll < 0) doc_scroll = 0;
		redraw(win);
		return;
	}
	if(k == '\n' || k == '\r'){
		if(submit_guess(guess_input))
			guess_input = "";
		redraw(win);
		return;
	}
	if(k == 8 || k == 127){
		if(len guess_input > 0)
			guess_input = guess_input[0:len guess_input - 1];
		redraw(win);
		return;
	}
	if(k == 21){	# Ctrl+U
		guess_input = "";
		redraw(win);
		return;
	}
	if(k == Keyboard->Esc){
		guess_input = "";
		active_norm = "";
		redraw(win);
		return;
	}
	if(is_word_ch(k) && len guess_input < 28){
		guess_input[len guess_input] = k;
		redraw(win);
	}
}

# --- CLI Self-Test (-t) ---

run_selftest()
{
	# 1. Tokenization, common-word visibility, and content-word redaction
	art_title = "Black hole";
	toks = tokenize_article("Black hole", "A black hole is a region of spacetime where gravity is strong. Black holes form from stars.");
	guesses = array[32] of ref Guess;
	n_guesses = 0;
	solved = 0;
	loading = 0;

	if(check_solved()){
		sys->fprint(sys->fildes(2), "FAIL should not be solved initially\n");
		raise "fail:test";
	}

	# Guessing "black" should reveal "Black" and "black"
	submit_guess("black");
	if(guesses[0].hits != 3){
		sys->fprint(sys->fildes(2), "FAIL 'black' hits: got %d, want 3\n", guesses[0].hits);
		raise "fail:test";
	}
	if(check_solved()){
		sys->fprint(sys->fildes(2), "FAIL should not be solved yet\n");
		raise "fail:test";
	}

	# Guessing "hole" should also match plural "holes" and solve the title!
	submit_guess("hole");
	if(guesses[1].hits != 3 || !solved){
		sys->fprint(sys->fildes(2), "FAIL 'hole' hits=%d solved=%d\n", guesses[1].hits, solved);
		raise "fail:test";
	}

	# 2. Stemming test: city <-> cities
	if(!words_match("city", "cities") || !words_match("planet", "planets")){
		sys->fprint(sys->fildes(2), "FAIL plural stemming\n");
		raise "fail:test";
	}

	# 3. Live Wikipedia API fetch & JSON parse
	(wt, wb, err) := fetch_wikipedia_article("Plan 9 from Bell Labs");
	if(err != nil || wt == "" || len wb < 200){
		sys->fprint(sys->fildes(2), "FAIL live Wikipedia fetch: %s\n", err);
		raise "fail:test";
	}

	sys->print("wm/redactle -t: OK (redaction, plural stemming, win detection, and live Wikipedia [%s, %d chars] verified)\n", wt, len wb);
}
