implement Bsh;

#
# wm/bsh — Native GUI Inferno Shell with:
#   - Command history (Up / Down arrows, persisted to /usr/inferno/lib/bsh_history)
#   - Tab completion for commands (builtins + /dis + /dis/wm) and filenames/dirs
#   - Full line editing (Left/Right, Home/End, Ctrl+A/E/U/K/W/L/C/D/Q, Cmd/Alt+C/V)
#   - Live streaming output, interactive child stdin (works with limborepl!),
#     mouse-wheel & scrollbar scrollback, and Neutral Modern Light UI
#

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Font, Image, Point, Rect, Pointer: import draw;
include "tk.m";
include "wmclient.m";
	wmclient: Wmclient;
	Window: import wmclient;
include "keyboard.m";
include "readdir.m";
	readdir: Readdir;
include "workdir.m";
	workdir: Workdir;
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "sh.m";
	shell: Sh;

Bsh: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

# Layout constants
STAT_H:    con 28;
SB_W:      con 14;
LINE_H:    con 24;
PAD_X:     con 12;
PAD_Y:     con 8;
MAX_LINES: con 2000;
MAX_HIST:  con 500;
HIST_PATH: con "/usr/inferno/lib/bsh_history";

# Palette (Neutral Modern Light)
C_BG:      con int 16rffffffff;
C_BARBG:   con int 16rf4f4f5ff;
C_BORDER:  con int 16rd4d4d8ff;
C_INK:     con int 16r09090bff;
C_MUTED:   con int 16r71717aff;
C_ACCENT:  con int 16r2563ebff;
C_PROMPT:  con int 16r15803dff;
C_ERR:     con int 16rdc2626ff;
C_SBTK:    con int 16re4e4e7ff;
C_SBTH:    con int 16ra1a1aaff;

# Line styles
LS_OUT, LS_PROMPT, LS_HINT, LS_ERR: con iota;

TermLine: adt {
	text: string;
	style: int;
};

# Globals
display: ref Display;
drawctxt: ref Draw->Context;
f_mono, f_monobd, f_ui, f_uibd: ref Font;
charw := 10;

c_bg, c_barbg, c_border, c_ink, c_muted, c_accent, c_prompt, c_err, c_sbtk, c_sbth: ref Image;

bufimg: ref Image;
bufw := 0;
bufh := 0;

# Terminal scrollback buffer
lines: array of ref TermLine;
nlines := 0;
top_l := 0;
follow_tail := 1;

# Current prompt / input line
cwd := "/";
inbuf := "";
cur_c := 0;

# Command history (shell) and per-child interactive history (e.g. limborepl)
hist: array of string;
nhist := 0;
chist: array of string;
nchist := 0;
hpos := -1;	# -1 = editing current draft, 0..n-1 = browsing history
hdraft := "";

# Running child command state
running := 0;
child_pid := 0;
child_in: ref Sys->FD;

# Scrollbar drag state
drag_sb := 0;

builtins := array[] of {
	"cd", "clear", "exit", "help", "history", "pwd"
};

init(ctxt: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	wmclient = load Wmclient Wmclient->PATH;
	readdir = load Readdir Readdir->PATH;
	workdir = load Workdir Workdir->PATH;
	bufio = load Bufio Bufio->PATH;
	shell = load Sh Sh->PATH;

	if(draw == nil || wmclient == nil || readdir == nil || workdir == nil || bufio == nil || shell == nil){
		sys->fprint(sys->fildes(2), "bsh: failed to load required modules\n");
		raise "fail:load";
	}
	if(argv != nil && tl argv != nil && hd tl argv == "-t"){
		lines = array[MAX_LINES] of ref TermLine;
		hist = array[MAX_HIST] of string;
		chist = array[MAX_HIST] of string;
		cwd = "/";
		push_history_mem("ls -l");
		push_history_mem("ls -l");
		push_history_mem("pwd");
		push_chist("1 + 2");
		append_line("hello", LS_OUT);
		cp := common_prefix("appl/wm/bsh.b", "appl/wm/browser.b");
		et := expand_tabs("a\tb");
		cc := complete_command("cle");
		if(nhist != 2 || nchist != 1 || nlines != 1 || cp != "appl/wm/b" || len et <= 3 || cc == nil){
			sys->fprint(sys->fildes(2), "wm/bsh: self-test failed\n");
			raise "fail:test";
		}
		sys->print("wm/bsh: self-test passed (history, tabs, prefix, completion ok)\n");
		return;
	}
	wmclient->init();
	if(ctxt == nil)
		ctxt = wmclient->makedrawcontext();
	if(ctxt == nil){
		sys->fprint(sys->fildes(2), "bsh: no draw context\n");
		raise "fail:nodraw";
	}
	drawctxt = ctxt;
	display = ctxt.display;
	init_resources();

	lines = array[MAX_LINES] of ref TermLine;
	hist = array[MAX_HIST] of string;
	chist = array[MAX_HIST] of string;
	load_history();
	cwd = workdir->init();
	if(cwd == nil || cwd == "")
		cwd = "/";

	win := wmclient->window(ctxt, "Bsh", Wmclient->Appl);
	sz := win.displayr.size();
	ww := sz.x * 58 / 100;
	wh := sz.y * 64 / 100;
	if(ww < 720) ww = 720;
	if(wh < 440) wh = 440;
	if(ww > sz.x - 40) ww = sz.x - 40;
	if(wh > sz.y - 80) wh = sz.y - 80;
	win.reshape(((0, 0), (ww, wh)));
	win.onscreen("place");
	win.startinput("kbd" :: "ptr" :: nil);

	append_line("bsh — Inferno GUI Shell (Up/Down: history, Tab: complete, Ctrl+L: clear, help)", LS_HINT);
	redraw(win);

	outc := chan of string;
	donec := chan of int;
	prev_b := 0;

	# Optional startup command: wm/bsh -c <cmd>
	if(argv != nil && tl argv != nil && hd tl argv == "-c" && tl tl argv != nil){
		inbuf = hd tl tl argv;
		cur_c = len inbuf;
		submit_line(win, outc, donec);
	}

	for(;;) alt {
	ctl := <-win.ctl or
	ctl = <-win.ctxt.ctl =>
		if(ctl == "exit"){
			kill_child();
			win.wmctl("exit");
			exit;
		}
		oldimg := win.image;
		win.wmctl(ctl);
		if(win.image != nil && (win.image != oldimg || win.image.r.dx() != bufw || win.image.r.dy() != bufh))
			redraw(win);

	s := <-outc =>
		append_stream(s);
		follow_tail = 1;
		redraw(win);

	<-donec =>
		running = 0;
		child_pid = 0;
		child_in = nil;
		nchist = 0;
		hpos = -1;
		hdraft = "";
		follow_tail = 1;
		redraw(win);

	p := <-win.ctxt.ptr =>
		if(win.pointer(*p))
			break;
		if(win.image == nil)
			break;
		handle_ptr(win, p, prev_b);
		prev_b = p.buttons;

	k := <-win.ctxt.kbd =>
		handle_key(win, k, outc, donec);
	}
}

init_resources()
{
	f_mono = Font.open(display, "/fonts/vera/veramono/veramono.16.font");
	if(f_mono == nil)
		f_mono = Font.open(display, "/fonts/pelm/unicode.8.font");
	f_monobd = Font.open(display, "/fonts/vera/veramobd/veramobd.16.font");
	if(f_monobd == nil)
		f_monobd = f_mono;
	f_ui = Font.open(display, "/fonts/vera/vera/vera.14.font");
	if(f_ui == nil)
		f_ui = f_mono;
	f_uibd = Font.open(display, "/fonts/vera/verabd/verabd.14.font");
	if(f_uibd == nil)
		f_uibd = f_ui;

	charw = f_mono.width("M");
	if(charw < 6) charw = 10;

	c_bg     = display.color(C_BG);
	c_barbg  = display.color(C_BARBG);
	c_border = display.color(C_BORDER);
	c_ink    = display.color(C_INK);
	c_muted  = display.color(C_MUTED);
	c_accent = display.color(C_ACCENT);
	c_prompt = display.color(C_PROMPT);
	c_err    = display.color(C_ERR);
	c_sbtk   = display.color(C_SBTK);
	c_sbth   = display.color(C_SBTH);
}

# --- Terminal Buffer ---

append_line(s: string, style: int)
{
	if(nlines >= MAX_LINES){
		# Drop oldest 200 lines
		drop := 200;
		for(i := drop; i < nlines; i++)
			lines[i - drop] = lines[i];
		nlines -= drop;
		if(top_l >= drop) top_l -= drop;
		else top_l = 0;
	}
	lines[nlines++] = ref TermLine(expand_tabs(s), style);
}

# Append streaming text chunk (handling partial lines without trailing \n)
partial := "";
append_stream(chunk: string)
{
	data := partial + chunk;
	partial = "";
	s := 0;
	n := len data;
	for(i := 0; i < n; i++){
		if(data[i] == '\n'){
			e := i;
			if(e > s && data[e - 1] == '\r') e--;
			append_line(data[s:e], LS_OUT);
			s = i + 1;
		}
	}
	if(s < n)
		partial = data[s:];
}

flush_partial()
{
	if(len partial > 0){
		append_line(partial, LS_OUT);
		partial = "";
	}
}

expand_tabs(s: string): string
{
	out := "";
	col := 0;
	for(i := 0; i < len s; i++){
		if(s[i] == '\t'){
			sp := 4 - (col % 4);
			for(k := 0; k < sp; k++)
				out[len out] = ' ';
			col += sp;
		} else if(s[i] >= 32){
			out[len out] = s[i];
			col++;
		}
	}
	return out;
}

# --- History Persistence ---

load_history()
{
	io := bufio->open(HIST_PATH, Bufio->OREAD);
	if(io == nil)
		return;
	while((s := io.gets('\n')) != nil){
		if(len s > 0 && s[len s - 1] == '\n') s = s[0:len s - 1];
		if(len s > 0 && s[len s - 1] == '\r') s = s[0:len s - 1];
		if(len s > 0)
			push_history_mem(s);
	}
	io.close();
}

push_history_mem(cmd: string)
{
	if(nhist > 0 && hist[nhist - 1] == cmd)
		return;
	if(nhist >= MAX_HIST){
		for(i := 1; i < nhist; i++)
			hist[i - 1] = hist[i];
		nhist--;
	}
	hist[nhist++] = cmd;
}

push_chist(cmd: string)
{
	t := trim(cmd);
	if(len t == 0)
		return;
	if(nchist > 0 && chist[nchist - 1] == t)
		return;
	if(nchist >= MAX_HIST){
		for(i := 1; i < nchist; i++)
			chist[i - 1] = chist[i];
		nchist--;
	}
	chist[nchist++] = t;
}

add_history(cmd: string)
{
	cmd = trim(cmd);
	if(len cmd == 0)
		return;
	push_history_mem(cmd);
	if(sys->stat("/usr/inferno/lib").t0 < 0)
		sys->create("/usr/inferno/lib", Sys->OREAD, Sys->DMDIR | 8r755);
	fd := sys->create(HIST_PATH, Sys->OWRITE, 8r644);
	if(fd == nil)
		return;
	io := bufio->fopen(fd, Bufio->OWRITE);
	if(io == nil)
		return;
	for(i := 0; i < nhist; i++){
		io.puts(hist[i]);
		io.putc('\n');
	}
	io.flush();
	io.close();
}

# --- String & Path Helpers ---

trim(s: string): string
{
	a := 0;
	b := len s;
	while(a < b && (s[a] == ' ' || s[a] == '\t' || s[a] == '\n' || s[a] == '\r')) a++;
	while(b > a && (s[b - 1] == ' ' || s[b - 1] == '\t' || s[b - 1] == '\n' || s[b - 1] == '\r')) b--;
	return s[a:b];
}

has_prefix(s, pre: string): int
{
	if(len s < len pre) return 0;
	return s[0:len pre] == pre;
}

has_suffix(s, suf: string): int
{
	if(len s < len suf) return 0;
	return s[len s - len suf:] == suf;
}

common_prefix(a, b: string): string
{
	n := len a;
	if(len b < n) n = len b;
	i := 0;
	while(i < n && a[i] == b[i]) i++;
	return a[0:i];
}

# --- Tab Completion (Commands & Filenames) ---

do_tab_complete(win: ref Window)
{
	if(running)
		return;
	# Find current token ending at cur_c
	tok_start := cur_c;
	while(tok_start > 0 && inbuf[tok_start - 1] != ' ' && inbuf[tok_start - 1] != '\t' &&
	      inbuf[tok_start - 1] != '|' && inbuf[tok_start - 1] != ';')
		tok_start--;
	tok := inbuf[tok_start:cur_c];

	# Determine if completing a command (first word or right after | or ;) vs a filename
	is_cmd := 1;
	p := tok_start - 1;
	while(p >= 0 && (inbuf[p] == ' ' || inbuf[p] == '\t')) p--;
	if(p >= 0 && inbuf[p] != '|' && inbuf[p] != ';')
		is_cmd = 0;
	# If token starts with '/' or '.' or contains '/', treat as path (unless "wm/...")
	has_slash := 0;
	for(i := 0; i < len tok; i++)
		if(tok[i] == '/'){ has_slash = 1; break; }
	if(has_slash && !has_prefix(tok, "wm/"))
		is_cmd = 0;

	matches: list of string;
	if(is_cmd)
		matches = complete_command(tok);
	else
		matches = complete_path(tok);

	if(matches == nil)
		return;

	# Compute longest common prefix
	lcp := hd matches;
	for(ml := tl matches; ml != nil; ml = tl ml)
		lcp = common_prefix(lcp, hd ml);

	if(len lcp > len tok){
		ins := lcp;
		if(len matches == 1 && !has_suffix(ins, "/"))
			ins += " ";
		inbuf = inbuf[0:tok_start] + ins + inbuf[cur_c:];
		cur_c = tok_start + len ins;
	} else if(len matches == 1){
		ins := hd matches;
		if(!has_suffix(ins, "/"))
			ins += " ";
		inbuf = inbuf[0:tok_start] + ins + inbuf[cur_c:];
		cur_c = tok_start + len ins;
	} else {
		# Multiple matches: display them cleanly in columns
		append_line(prompt_str() + inbuf, LS_PROMPT);
		row := "";
		cnt := 0;
		for(ml = matches; ml != nil && cnt < 48; ml = tl ml){
			item := hd ml;
			if(len row > 0 && len row + len item + 2 > 76){
				append_line("  " + row, LS_HINT);
				row = "";
			}
			if(len row > 0) row += "  ";
			row += item;
			cnt++;
		}
		if(len row > 0)
			append_line("  " + row, LS_HINT);
		if(len matches > 48)
			append_line(sys->sprint("  ... (%d total matches)", len matches), LS_HINT);
		follow_tail = 1;
	}
	redraw(win);
}

complete_command(tok: string): list of string
{
	ml: list of string;
	if(has_prefix(tok, "wm/")){
		sub := tok[3:];
		(dirs, n) := readdir->init("/dis/wm", Readdir->NAME | Readdir->COMPACT);
		for(i := 0; i < n; i++){
			nm := dirs[i].name;
			if(has_suffix(nm, ".dis")){
				base := nm[0:len nm - 4];
				if(has_prefix(base, sub))
					ml = ("wm/" + base) :: ml;
			}
		}
		return rev_strs(ml);
	}
	# Built-ins
	for(i := 0; i < len builtins; i++)
		if(has_prefix(builtins[i], tok))
			ml = builtins[i] :: ml;
	# /dis commands
	(dirs, n) := readdir->init("/dis", Readdir->NAME | Readdir->COMPACT);
	for(i = 0; i < n; i++){
		nm := dirs[i].name;
		if(has_suffix(nm, ".dis")){
			base := nm[0:len nm - 4];
			if(has_prefix(base, tok))
				ml = base :: ml;
		} else if((dirs[i].mode & Sys->DMDIR) != 0 && nm == "wm" && has_prefix("wm/", tok)){
			ml = "wm/" :: ml;
		}
	}
	return rev_strs(ml);
}

complete_path(tok: string): list of string
{
	# Split tok into dir_prefix and base_prefix
	slash := -1;
	for(i := len tok - 1; i >= 0; i--)
		if(tok[i] == '/'){ slash = i; break; }

	dir_pre := "";
	base_pre := tok;
	scan_dir := cwd;
	if(slash >= 0){
		dir_pre = tok[0:slash + 1];
		base_pre = tok[slash + 1:];
		if(tok[0] == '/'){
			if(slash == 0) scan_dir = "/";
			else scan_dir = tok[0:slash];
		} else {
			if(cwd == "/") scan_dir = "/" + tok[0:slash];
			else scan_dir = cwd + "/" + tok[0:slash];
		}
	}

	(dirs, n) := readdir->init(scan_dir, Readdir->NAME | Readdir->COMPACT);
	if(n < 0)
		return nil;
	ml: list of string;
	for(i = 0; i < n; i++){
		nm := dirs[i].name;
		if(len base_pre == 0 && len nm > 0 && nm[0] == '.')
			continue;
		if(has_prefix(nm, base_pre)){
			cand := dir_pre + nm;
			if((dirs[i].mode & Sys->DMDIR) != 0)
				cand += "/";
			ml = cand :: ml;
		}
	}
	return rev_strs(ml);
}

rev_strs(l: list of string): list of string
{
	r: list of string;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

# --- Command Execution ---

prompt_str(): string
{
	if(running)
		return partial;
	d := cwd;
	if(len d > 28)
		d = "..." + d[len d - 25:];
	return d + " % ";
}

submit_line(win: ref Window, outc: chan of string, donec: chan of int)
{
	cmd := inbuf;
	inbuf = "";
	cur_c = 0;
	hpos = -1;
	hdraft = "";
	follow_tail = 1;

	# If a child command is running, forward the line to its stdin and save to child history
	if(running){
		line := partial + cmd;
		partial = "";
		append_line(line, LS_PROMPT);
		push_chist(cmd);
		if(child_in != nil){
			b := array of byte (cmd + "\n");
			sys->write(child_in, b, len b);
		}
		redraw(win);
		return;
	}

	append_line(prompt_str() + cmd, LS_PROMPT);
	tr := trim(cmd);
	if(len tr == 0){
		redraw(win);
		return;
	}
	add_history(tr);

	# Handle built-in commands
	(nil, flds) := sys->tokenize(tr, " \t");
	if(flds != nil){
		op := hd flds;
		case op {
		"exit" or "quit" =>
			win.wmctl("exit");
			exit;
		"clear" =>
			nlines = 0;
			top_l = 0;
			partial = "";
			redraw(win);
			return;
		"pwd" =>
			append_line(cwd, LS_OUT);
			redraw(win);
			return;
		"cd" =>
			target := "/usr/inferno";
			if(tl flds != nil)
				target = hd tl flds;
			if(sys->chdir(target) < 0)
				append_line(sys->sprint("cd: %s: %r", target), LS_ERR);
			else {
				cwd = workdir->init();
				if(cwd == nil || cwd == "") cwd = "/";
			}
			redraw(win);
			return;
		"history" =>
			start := 0;
			if(nhist > 40) start = nhist - 40;
			for(i := start; i < nhist; i++)
				append_line(sys->sprint("%4d  %s", i + 1, hist[i]), LS_OUT);
			redraw(win);
			return;
		"help" =>
			append_line("bsh shortcuts & built-ins:", LS_HINT);
			append_line("  Up / Down       Browse command history (saved in /usr/inferno/lib/bsh_history)", LS_OUT);
			append_line("  Tab             Complete commands (builtins, /dis, /dis/wm) & filenames", LS_OUT);
			append_line("  Left/Right      Move cursor  |  Home/Ctrl+A, End/Ctrl+E  Line start/end", LS_OUT);
			append_line("  Ctrl+U / Ctrl+K Clear line / kill to end  |  Ctrl+W  Delete word", LS_OUT);
			append_line("  Ctrl+L          Clear screen  |  Ctrl+C  Interrupt running command", LS_OUT);
			append_line("  Cmd/Alt+C / V   Copy / Paste  |  Ctrl+Q  Quit bsh", LS_OUT);
			append_line("  Built-ins:      cd, pwd, clear, history, help, exit", LS_OUT);
			redraw(win);
			return;
		}
	}

	# Launch external command via Inferno sh with piped stdin & stdout/stderr
	inpipe := array[2] of ref Sys->FD;
	outpipe := array[2] of ref Sys->FD;
	if(sys->pipe(inpipe) < 0 || sys->pipe(outpipe) < 0){
		append_line("bsh: pipe failed", LS_ERR);
		redraw(win);
		return;
	}
	running = 1;
	child_in = inpipe[1];
	pidc := chan of int;
	spawn run_sh_child(tr, inpipe[0], outpipe[1], pidc, donec);
	child_pid = <-pidc;
	inpipe[0] = nil;
	outpipe[1] = nil;
	spawn read_child_out(outpipe[0], outc);
	redraw(win);
}

run_sh_child(cmd: string, rfd, wfd: ref Sys->FD, pidc, donec: chan of int)
{
	p := sys->pctl(Sys->NEWPGRP | Sys->NEWFD | Sys->FORKENV, list of {rfd.fd, wfd.fd});
	sys->dup(rfd.fd, 0);
	sys->dup(wfd.fd, 1);
	sys->dup(wfd.fd, 2);
	rfd = nil;
	wfd = nil;
	pidc <-= p;

	{
		shell->run(drawctxt, "sh" :: "-c" :: ("load std; " + cmd) :: nil);
	} exception e {
	"*" =>
		if(e != "fail:error" && !has_prefix(e, "fail:"))
			sys->fprint(sys->fildes(2), "bsh: %s\n", e);
	}
	sys->pctl(Sys->NEWFD, nil);
	donec <-= 1;
}

read_child_out(rfd: ref Sys->FD, outc: chan of string)
{
	buf := array[2048] of byte;
	while((n := sys->read(rfd, buf, len buf)) > 0)
		outc <-= string buf[0:n];
}

kill_child()
{
	if(running && child_pid > 0){
		fd := sys->open("/prog/" + string child_pid + "/ctl", Sys->OWRITE);
		if(fd != nil)
			sys->fprint(fd, "killgrp");
	}
}

# --- Rendering ---

redraw(win: ref Window)
{
	if(win.image == nil)
		return;
	wr := win.image.r;
	w := wr.dx();
	h := wr.dy();
	if(w < 180 || h < 100)
		return;

	if(bufimg == nil || bufw != w || bufh != h){
		bufimg = nil;
		bufimg = display.newimage(Rect((0, 0), (w, h)), win.image.chans, 0, Draw->White);
		if(bufimg == nil)
			return;
		bufw = w;
		bufh = h;
	}

	bufimg.draw(Rect((0, 0), (w, h)), c_bg, nil, (0, 0));

	view_h := h - STAT_H;
	vis := (view_h - PAD_Y * 2) / LINE_H;
	if(vis < 1) vis = 1;
	tot := nlines + 1;	# +1 for active prompt line

	if(follow_tail){
		top_l = tot - vis;
		if(top_l < 0) top_l = 0;
	} else {
		max_top := tot - vis;
		if(max_top < 0) max_top = 0;
		if(top_l > max_top) top_l = max_top;
		if(top_l < 0) top_l = 0;
	}

	# Draw terminal lines
	maxchars := (w - SB_W - PAD_X * 2) / charw;
	if(maxchars < 10) maxchars = 10;

	y := PAD_Y;
	for(i := top_l; i < tot && y + LINE_H <= view_h; i++){
		if(i < nlines){
			tln := lines[i];
			txt := tln.text;
			if(len txt > maxchars)
				txt = txt[0:maxchars];
			col := c_ink;
			f := f_mono;
			case tln.style {
			LS_PROMPT => f = f_monobd; col = c_ink;
			LS_HINT   => col = c_muted;
			LS_ERR    => col = c_err;
			}
			bufimg.text((PAD_X, y + 3), col, (0, 0), f, txt);
		} else {
			# Active prompt + input line + cursor
			pstr := prompt_str();
			pw := f_monobd.width(pstr);
			pcol := c_prompt;
			if(running) pcol = c_ink;
			bufimg.text((PAD_X, y + 3), pcol, (0, 0), f_monobd, pstr);

			ix0 := PAD_X + pw;
			avail_c := (w - SB_W - PAD_X - ix0) / charw;
			if(avail_c < 4) avail_c = 4;
			# Scroll input horizontally if longer than window width
			off := 0;
			if(cur_c >= avail_c)
				off = cur_c - avail_c + 2;
			vis_in := inbuf[off:];
			if(len vis_in > avail_c)
				vis_in = vis_in[0:avail_c];
			bufimg.text((ix0, y + 3), c_ink, (0, 0), f_mono, vis_in);

			# Crisp blue cursor bar
			cx := ix0 + (cur_c - off) * charw;
			if(cx >= ix0 && cx < w - SB_W - 2)
				bufimg.draw(Rect((cx, y + 2), (cx + 2, y + LINE_H - 2)), c_accent, nil, (0, 0));
		}
		y += LINE_H;
	}

	# Vertical scrollbar
	sbr := Rect((w - SB_W, 0), (w, view_h));
	bufimg.draw(sbr, c_sbtk, nil, (0, 0));
	if(tot > vis){
		th := sbr.dy() * vis / tot;
		if(th < 24) th = 24;
		max_top := tot - vis;
		ty := (sbr.dy() - th) * top_l / max_top;
		bufimg.draw(Rect((sbr.min.x + 2, ty), (sbr.max.x - 2, ty + th)), c_sbth, nil, (0, 0));
	}

	# Status bar
	sr := Rect((0, h - STAT_H), (w, h));
	bufimg.draw(sr, c_barbg, nil, (0, 0));
	bufimg.draw(Rect((0, h - STAT_H), (w, h - STAT_H + 1)), c_border, nil, (0, 0));

	st := "ready";
	if(running) st = "running (Ctrl+C to stop)";
	left := sys->sprint("bsh   %s   [%s]   history: %d", cwd, st, nhist);
	bufimg.text((12, h - STAT_H + 6), c_ink, (0, 0), f_ui, left);

	right := "Up/Down History   Tab Complete   Ctrl+L Clear   Ctrl+Q Quit";
	rw := f_ui.width(right);
	if(rw + 24 < w - f_ui.width(left) - 30)
		bufimg.text((w - rw - 12, h - STAT_H + 6), c_muted, (0, 0), f_ui, right);

	win.image.draw(wr, bufimg, nil, (0, 0));
	win.image.flush(Draw->Flushnow);
}

# --- Input Handlers ---

handle_ptr(win: ref Window, p: ref Pointer, prev_b: int)
{
	wr := win.image.r;
	w := wr.dx();
	h := wr.dy();
	lx := p.xy.x - wr.min.x;
	ly := p.xy.y - wr.min.y;
	view_h := h - STAT_H;
	vis := (view_h - PAD_Y * 2) / LINE_H;
	if(vis < 1) vis = 1;
	tot := nlines + 1;
	max_top := tot - vis;
	if(max_top < 0) max_top = 0;

	# Mouse wheel
	if((p.buttons & 8) != 0 && (prev_b & 8) == 0){
		follow_tail = 0;
		top_l -= 4;
		if(top_l < 0) top_l = 0;
		redraw(win);
		return;
	}
	if((p.buttons & 16) != 0 && (prev_b & 16) == 0){
		top_l += 4;
		if(top_l >= max_top){
			top_l = max_top;
			follow_tail = 1;
		}
		redraw(win);
		return;
	}

	if((p.buttons & 1) == 0){
		drag_sb = 0;
		return;
	}

	if(drag_sb || (lx >= w - SB_W && ly < view_h && (prev_b & 1) == 0)){
		drag_sb = 1;
		if(max_top > 0){
			top_l = ly * max_top / view_h;
			if(top_l < 0) top_l = 0;
			if(top_l >= max_top){ top_l = max_top; follow_tail = 1; }
			else follow_tail = 0;
			redraw(win);
		}
	}
}

handle_key(win: ref Window, k: int, outc: chan of string, donec: chan of int)
{
	case k {
	16r11 =>	# Ctrl+Q: Quit
		kill_child();
		win.wmctl("exit");
		exit;
	16r03 =>	# Ctrl+C: Interrupt child or clear current input
		if(running){
			kill_child();
			append_line("^C", LS_ERR);
		} else {
			append_line(prompt_str() + inbuf + "^C", LS_PROMPT);
			inbuf = "";
			cur_c = 0;
			hpos = -1;
		}
		follow_tail = 1;
	16r04 =>	# Ctrl+D: EOF to child, or exit if empty prompt
		if(running){
			child_in = nil;
		} else if(len inbuf == 0){
			win.wmctl("exit");
			exit;
		}
	16r0c =>	# Ctrl+L: Clear screen
		nlines = 0;
		top_l = 0;
		follow_tail = 1;
	16r01 or Keyboard->Home =>	# Ctrl+A / Home
		cur_c = 0;
	16r05 or Keyboard->End =>	# Ctrl+E / End
		cur_c = len inbuf;
	16r15 =>	# Ctrl+U: Clear input line
		inbuf = "";
		cur_c = 0;
	16r0b =>	# Ctrl+K: Kill to end of line
		inbuf = inbuf[0:cur_c];
	16r17 =>	# Ctrl+W: Delete previous word
		p := cur_c;
		while(p > 0 && inbuf[p - 1] == ' ') p--;
		while(p > 0 && inbuf[p - 1] != ' ') p--;
		inbuf = inbuf[0:p] + inbuf[cur_c:];
		cur_c = p;
	Keyboard->APP | 'c' =>	# Cmd/Alt+C: Copy current input (or last output line)
		if(len inbuf > 0)
			wmclient->snarfput(inbuf);
		else if(nlines > 0)
			wmclient->snarfput(lines[nlines - 1].text);
		return;
	Keyboard->APP | 'v' =>	# Cmd/Alt+V: Paste from clipboard
		sn := wmclient->snarfget();
		if(len sn > 0){
			# Strip embedded newlines so pasted text stays editable on the prompt
			clean := "";
			for(i := 0; i < len sn; i++){
				if(sn[i] == '\r') continue;
				if(sn[i] == '\n') clean[len clean] = ' ';
				else clean[len clean] = sn[i];
			}
			inbuf = inbuf[0:cur_c] + clean + inbuf[cur_c:];
			cur_c += len clean;
		}
	Keyboard->Up =>
		harr := hist;
		hn := nhist;
		if(running){ harr = chist; hn = nchist; }
		if(hn > 0){
			if(hpos < 0){
				hdraft = inbuf;
				hpos = hn - 1;
			} else if(hpos > 0){
				hpos--;
			}
			inbuf = harr[hpos];
			cur_c = len inbuf;
			follow_tail = 1;
		}
	Keyboard->Down =>
		harr := hist;
		hn := nhist;
		if(running){ harr = chist; hn = nchist; }
		if(hpos >= 0){
			if(hpos + 1 < hn){
				hpos++;
				inbuf = harr[hpos];
			} else {
				hpos = -1;
				inbuf = hdraft;
			}
			cur_c = len inbuf;
			follow_tail = 1;
		}
	Keyboard->Left =>
		if(cur_c > 0) cur_c--;
	Keyboard->Right =>
		if(cur_c < len inbuf) cur_c++;
	Keyboard->Pgup =>
		follow_tail = 0;
		top_l -= 12;
		if(top_l < 0) top_l = 0;
	Keyboard->Pgdown =>
		top_l += 12;
	'\t' =>
		do_tab_complete(win);
		return;
	'\n' or '\r' =>
		submit_line(win, outc, donec);
		return;
	'\b' =>
		if(cur_c > 0){
			inbuf = inbuf[0:cur_c - 1] + inbuf[cur_c:];
			cur_c--;
		}
	Keyboard->Del =>
		if(cur_c < len inbuf)
			inbuf = inbuf[0:cur_c] + inbuf[cur_c + 1:];
	* =>
		if(k >= 32 && k < 127){
			s := "";
			s[0] = k;
			inbuf = inbuf[0:cur_c] + s + inbuf[cur_c:];
			cur_c++;
			follow_tail = 1;
		} else
			return;
	}
	redraw(win);
}
