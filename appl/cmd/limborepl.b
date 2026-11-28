implement LimboRepl;

#
# limborepl — Interactive Compiling Limbo REPL for Inferno
#   - Compiles each input with /dis/limbo.dis and executes the Dis module immediately
#   - Pre-loads sys (Sys), math (Math), str (String)
#   - Auto-prints expression values (int, big, real, string)
#   - Persists variable bindings, top-level functions, ADTs, constants, and includes
#   - Multi-line input support (auto-continues until braces {} balance)
#   - Commands: :help, :show, :reset, :use <mod>, :quit
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "sh.m";

LimboRepl: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

# Session state
extra_incs: list of string;	# e.g. include "daytime.m";
extra_mods: list of (string, string, string);	# (var, Type, PATH)
top_decls: list of string;	# top-level fn / adt / con / type
stmts: list of string;		# persisted variable bindings & assignments

pid := 0;
seq := 0;
last_input := "";
last_fix_line := 0;
last_fix_text := "";

init(nil: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
	if(bufio == nil){
		sys->fprint(sys->fildes(2), "limborepl: cannot load bufio: %r\n");
		raise "fail:load";
	}
	pid = sys->pctl(0, nil);

	stdin := bufio->fopen(sys->fildes(0), Bufio->OREAD);
	if(stdin == nil){
		sys->fprint(sys->fildes(2), "limborepl: cannot open stdin\n");
		raise "fail:stdin";
	}

	sys->print("Limbo REPL (Inferno 64) — type :help for commands, :quit to exit\n");
	sys->print("Preloaded: sys (Sys), math (Math), str (String)\n");

	accum := "";
	depth := 0;
	for(;;){
		if(depth == 0)
			sys->print("limbo> ");
		else
			sys->print("...    ");

		line := stdin.gets('\n');
		if(line == nil){
			sys->print("\n");
			break;
		}
		if(len line > 0 && line[len line - 1] == '\n')
			line = line[0:len line - 1];
		if(len line > 0 && line[len line - 1] == '\r')
			line = line[0:len line - 1];

		if(depth == 0){
			tr := trim(line);
			if(len tr == 0)
				continue;
			if(tr[0] == ':'){
				if(handle_meta(tr))
					break;
				continue;
			}
			accum = line;
		} else {
			accum += "\n" + line;
		}

		depth = brace_balance(accum);
		if(depth > 0)
			continue;
		if(depth < 0)
			depth = 0;

		last_input = trim(accum);
		last_fix_line = 0;
		last_fix_text = "";
		eval_input(last_input);
		accum = "";
	}
}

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
	if(len s < len pre)
		return 0;
	return s[0:len pre] == pre;
}

brace_balance(s: string): int
{
	d := 0;
	in_str := 0;
	q := 0;
	in_cmt := 0;
	for(i := 0; i < len s; i++){
		c := s[i];
		if(in_cmt){
			if(c == '\n') in_cmt = 0;
			continue;
		}
		if(in_str){
			if(c == '\\' && i + 1 < len s) i++;
			else if(c == q) in_str = 0;
			continue;
		}
		if(c == '#'){ in_cmt = 1; continue; }
		if(c == '"' || c == '\''){ in_str = 1; q = c; continue; }
		if(c == '{') d++;
		else if(c == '}') d--;
	}
	return d;
}

handle_meta(cmd: string): int
{
	(nil, flds) := sys->tokenize(cmd, " \t");
	if(flds == nil)
		return 0;
	op := hd flds;
	case op {
	":q" or ":quit" or ":exit" =>
		return 1;
	":help" or ":h" =>
		sys->print("Limbo REPL commands:\n");
		sys->print("  <expr>              Evaluate & print expression (e.g. 2 + 3 * 4, math->sqrt(2.0))\n");
		sys->print("  x := <expr>         Bind variable for subsequent inputs\n");
		sys->print("  f(n: int): int { ... }   Define a top-level Limbo function\n");
		sys->print("  :fix                Apply the suggested error fix & re-run last input\n");
		sys->print("  :fix <n> <text>     Replace line <n> of last input & re-run\n");
		sys->print("  :last / :l          Show last input & copy it to clipboard (Cmd/Alt+V)\n");
		sys->print("  :use <mod>          Include & load /module/<mod>.m (e.g. :use daytime)\n");
		sys->print("  :show               Show current session declarations & bindings\n");
		sys->print("  :reset              Clear all session definitions\n");
		sys->print("  :quit / :q          Exit REPL\n");
	":last" or ":l" =>
		if(last_input == ""){
			sys->print("No previous input.\n");
			return 0;
		}
		ls := split_lines_arr(last_input);
		for(i := 0; i < len ls; i++)
			sys->print("  %d | %s\n", i + 1, ls[i]);
		# Copy as a single line (no newlines) so Cmd/Alt+V pastes onto the prompt
		# for editing without wm/sh immediately submitting the earlier lines!
		if(put_snarf(flatten_oneline(last_input)))
			sys->print("Copied as single line (Cmd/Alt+V to paste & edit before Enter, or use :fix <line> <text>).\n");
		else
			sys->print("Use :fix <line> <new text> to edit a line and re-run.\n");
	":fix" or ":f" =>
		if(last_input == ""){
			sys->print("No previous input to fix.\n");
			return 0;
		}
		if(tl flds == nil){
			if(last_fix_line <= 0 || last_fix_text == ""){
				sys->print("No automatic fix available. Use :fix <line> <new text> (or :last to inspect).\n");
				return 0;
			}
			apply_fix_and_eval(last_fix_line, last_fix_text);
			return 0;
		}
		lno := int hd tl flds;
		# Extract everything after ":fix <n> " preserving exact spacing
		rest := trim(cmd[len op:]);
		j := 0;
		while(j < len rest && rest[j] >= '0' && rest[j] <= '9') j++;
		newtxt := trim(rest[j:]);
		if(lno <= 0 || newtxt == ""){
			sys->print("usage: :fix <line> <new text>  (e.g. :fix 2 return n + 1;)\n");
			return 0;
		}
		apply_fix_and_eval(lno, newtxt);
	":retry" or ":r" =>
		if(last_input == ""){
			sys->print("No previous input.\n");
			return 0;
		}
		eval_input(last_input);
	":reset" =>
		extra_incs = nil;
		extra_mods = nil;
		top_decls = nil;
		stmts = nil;
		sys->print("Session reset.\n");
	":show" =>
		sys->print("--- Includes ---\n");
		for(l := rev_strs(extra_incs); l != nil; l = tl l)
			sys->print("  %s\n", hd l);
		sys->print("--- Top-level declarations ---\n");
		for(l = rev_strs(top_decls); l != nil; l = tl l)
			sys->print("  %s\n", hd l);
		sys->print("--- Bindings ---\n");
		for(l = rev_strs(stmts); l != nil; l = tl l)
			sys->print("  %s\n", hd l);
	":use" =>
		if(tl flds == nil){
			sys->print("usage: :use <module>  (e.g. :use daytime)\n");
			return 0;
		}
		m := hd tl flds;
		inc := sys->sprint("include \"%s.m\";", m);
		extra_incs = inc :: extra_incs;
		# Also capitalize first letter for module type name
		cap := m;
		if(len cap > 0 && cap[0] >= 'a' && cap[0] <= 'z')
			cap[0] -= 32;
		extra_mods = (m, cap, cap + "->PATH") :: extra_mods;
		# Verify it compiles cleanly
		(ok, nil, err) := try_compile_and_run("", 0, 2);
		if(!ok){
			extra_incs = tl extra_incs;
			extra_mods = tl extra_mods;
			sys->print("error: %s\n", err);
		} else {
			sys->print("Loaded %s (%s)\n", m, cap);
		}
	* =>
		sys->print("Unknown command %s (try :help)\n", op);
	}
	return 0;
}

flatten_oneline(s: string): string
{
	ls := split_lines_arr(s);
	out := "";
	for(i := 0; i < len ls; i++){
		t := trim(ls[i]);
		if(len t == 0)
			continue;
		if(len out > 0)
			out += " ";
		out += t;
	}
	return out;
}

put_snarf(s: string): int
{
	fd := sys->open("/chan/snarf", Sys->OWRITE);
	if(fd == nil)
		return 0;
	b := array of byte s;
	sys->write(fd, b, len b);
	return 1;
}

apply_fix_and_eval(lno: int, newtxt: string)
{
	ls := split_lines_arr(last_input);
	if(lno < 1 || lno > len ls){
		sys->print("Line %d out of range (last input has %d line(s)).\n", lno, len ls);
		return;
	}
	ls[lno - 1] = newtxt;
	rebuilt := "";
	for(i := 0; i < len ls; i++){
		if(i > 0) rebuilt += "\n";
		rebuilt += ls[i];
	}
	last_input = rebuilt;
	last_fix_line = 0;
	last_fix_text = "";
	sys->print("Re-running:\n");
	for(i = 0; i < len ls; i++)
		sys->print("  %d | %s\n", i + 1, ls[i]);
	eval_input(last_input);
}

rev_strs(l: list of string): list of string
{
	r: list of string;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

# Detect if input is a top-level declaration (include, adt, con, type, or function def)
is_top_decl(s: string): (int, string)
{
	if(has_prefix(s, "include "))
		return (2, ensure_semi(s));
	# Allow optional leading "fn " before function definition
	if(has_prefix(s, "fn "))
		return (1, trim(s[3:]));
	# Check for "name(args): ret { ... }" or "name(args) { ... }"
	has_brace := 0;
	for(i := 0; i < len s; i++)
		if(s[i] == '{'){ has_brace = 1; break; }
	if(has_brace && !has_prefix(s, "if") && !has_prefix(s, "for") && !has_prefix(s, "while") &&
	   !has_prefix(s, "do") && !has_prefix(s, "case") && !has_prefix(s, "alt") && !has_prefix(s, "pick") && s[0] != '{'){
		# Check for ": adt" or "name(" before '{'
		for(j := 0; j < len s && s[j] != '{'; j++){
			if(s[j] == '(')
				return (1, s);
			if(j + 4 <= len s && s[j:j+4] == "adt ")
				return (1, ensure_semi(s));
		}
	}
	# Check for "NAME: con ..." or "Name: type ..."
	for(j := 0; j < len s; j++){
		if(s[j] == ':' && j + 1 < len s && s[j+1] != '='){
			rest := trim(s[j+1:]);
			if(has_prefix(rest, "con ") || has_prefix(rest, "type ") || has_prefix(rest, "adt "))
				return (1, ensure_semi(s));
			break;
		}
	}
	return (0, s);
}

# Detect if statement is a variable binding (x := expr) or assignment (x = expr)
is_binding(s: string): (int, string)
{
	# Ignore control structures
	if(has_prefix(s, "if") || has_prefix(s, "for") || has_prefix(s, "while") ||
	   has_prefix(s, "case") || has_prefix(s, "alt") || has_prefix(s, "sys->print"))
		return (0, "");
	# Scan for top-level ":=" or "=" (not "==" or "!=" or "<=" or ">=")
	in_str := 0;
	q := 0;
	pdepth := 0;
	for(i := 0; i < len s; i++){
		c := s[i];
		if(in_str){
			if(c == '\\' && i + 1 < len s) i++;
			else if(c == q) in_str = 0;
			continue;
		}
		if(c == '"' || c == '\''){ in_str = 1; q = c; continue; }
		if(c == '(' || c == '[') pdepth++;
		else if(c == ')' || c == ']') pdepth--;
		if(pdepth == 0){
			if(c == ':' && i + 1 < len s && s[i+1] == '='){
				lhs := trim(s[0:i]);
				return (1, lhs);
			}
			if(c == '=' && i > 0 && s[i-1] != '!' && s[i-1] != '<' && s[i-1] != '>' &&
			   (i + 1 >= len s || s[i+1] != '=')){
				lhs := trim(s[0:i]);
				return (2, lhs);
			}
		}
	}
	return (0, "");
}

ensure_semi(s: string): string
{
	s = trim(s);
	if(len s == 0)
		return s;
	last := s[len s - 1];
	if(last != ';' && last != '}')
		s += ";";
	return s;
}

strip_trailing_semi(s: string): string
{
	s = trim(s);
	while(len s > 0 && s[len s - 1] == ';')
		s = trim(s[0:len s - 1]);
	return s;
}

is_simple_ident(s: string): int
{
	if(len s == 0)
		return 0;
	c := s[0];
	if(!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_'))
		return 0;
	for(i := 1; i < len s; i++){
		ch := s[i];
		if(!((ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') || ch == '_'))
			return 0;
	}
	return 1;
}

decl_name(s: string): string
{
	s = trim(s);
	i := 0;
	while(i < len s && ((s[i] >= 'a' && s[i] <= 'z') || (s[i] >= 'A' && s[i] <= 'Z') ||
	                    (s[i] >= '0' && s[i] <= '9') || s[i] == '_'))
		i++;
	if(i == 0)
		return "";
	return s[0:i];
}

remove_decl_by_name(dl: list of string, name: string): list of string
{
	if(name == "")
		return dl;
	out: list of string;
	for(l := dl; l != nil; l = tl l)
		if(decl_name(hd l) != name)
			out = hd l :: out;
	return rev_strs(out);
}

eval_input(s: string)
{
	# 1. Top-level declaration (include, fn, adt, con, type)
	(tkind, norm) := is_top_decl(s);
	if(tkind == 2){
		extra_incs = norm :: extra_incs;
		(ok, eline, err) := try_compile_and_run("", 0, 2);
		if(!ok){
			extra_incs = tl extra_incs;
			print_error(s, eline, err);
		}
		return;
	}
	if(tkind == 1){
		old_decls := top_decls;
		nm := decl_name(norm);
		top_decls = norm :: remove_decl_by_name(top_decls, nm);
		(ok, eline, err) := try_compile_and_run("", 0, 1);
		if(!ok){
			top_decls = old_decls;
			print_error(s, eline, err);
		}
		return;
	}

	# 2. Variable binding / assignment
	(bkind, lhs) := is_binding(s);
	if(bkind > 0){
		stmt := ensure_semi(s);
		# Try printing the bound variable if lhs is a simple identifier
		epilogue := "";
		if(is_simple_ident(lhs))
			epilogue = sys->sprint("\tsys->print(\"%s = %%s\\n\", string (%s));\n", lhs, lhs);
		stmts = stmt :: stmts;
		(ok, eline, err) := try_compile_and_run(epilogue, 1, 3);
		if(!ok && epilogue != ""){
			# Variable might be a non-printable type (array, list, ref, chan); retry without print
			(ok, eline, err) = try_compile_and_run("", 1, 3);
		}
		if(!ok){
			stmts = tl stmts;
			print_error(s, eline, err);
		}
		return;
	}

	# 3. Try as a printable expression: sys->print("=> %s\n", string (<expr>));
	expr := strip_trailing_semi(s);
	if(len expr > 0){
		code := sys->sprint("\tsys->print(\"=> %%s\\n\", string (%s));\n", expr);
		(ok, eline, err) := try_compile_and_run(code, 1, 4);
		if(ok)
			return;
		# 4. Fallback: run as a raw statement (e.g. sys->print(...), for(...), etc.)
		stmt := ensure_semi(s);
		(ok2, eline2, err2) := try_compile_and_run("\t" + stmt + "\n", 1, 4);
		if(!ok2){
			if(len err2 > 0)
				print_error(s, eline2, err2);
			else
				print_error(s, eline, err);
		}
	}
}

count_newlines(s: string): int
{
	n := 0;
	for(i := 0; i < len s; i++)
		if(s[i] == '\n') n++;
	return n;
}

# loc: 1=last top_decl, 2=last extra_inc, 3=last stmt, 4=epilogue
build_source(epilogue: string, loc: int): (string, int)
{
	src := "implement ReplRun;\n";
	src += "include \"sys.m\";\n\tsys: Sys;\n";
	src += "include \"draw.m\";\n";
	src += "include \"math.m\";\n\tmath: Math;\n";
	src += "include \"string.m\";\n\tstr: String;\n";
	startline := 1;
	for(l := rev_strs(extra_incs); l != nil; l = tl l){
		if(loc == 2 && tl l == nil)
			startline = count_newlines(src) + 1;
		src += hd l + "\n";
	}
	# Reverse extra_mods
	rm: list of (string, string, string);
	for(ml := extra_mods; ml != nil; ml = tl ml)
		rm = hd ml :: rm;
	for(ml = rm; ml != nil; ml = tl ml){
		(v, t, nil) := hd ml;
		src += sys->sprint("\t%s: %s;\n", v, t);
	}
	src += "ReplRun: module {\n\tinit: fn(ctxt: ref Draw->Context, argv: list of string);\n};\n";
	for(l = rev_strs(top_decls); l != nil; l = tl l){
		if(loc == 1 && tl l == nil)
			startline = count_newlines(src) + 1;
		src += hd l + "\n";
	}

	src += "init(nil: ref Draw->Context, nil: list of string)\n{\n";
	src += "\tsys = load Sys Sys->PATH;\n";
	src += "\tmath = load Math Math->PATH;\n";
	src += "\tstr = load String String->PATH;\n";
	for(ml = rm; ml != nil; ml = tl ml){
		(v, t, p) := hd ml;
		src += sys->sprint("\t%s = load %s %s;\n", v, t, p);
	}
	for(l = rev_strs(stmts); l != nil; l = tl l){
		if(loc == 3 && tl l == nil)
			startline = count_newlines(src) + 1;
		src += "\t" + hd l + "\n";
	}
	if(loc == 4)
		startline = count_newlines(src) + 1;
	src += epilogue;
	src += "}\n";
	return (src, startline);
}

try_compile_and_run(epilogue: string, runit: int, loc: int): (int, int, string)
{
	seq++;
	bpath := sys->sprint("/tmp/repl_%d_%d.b", pid, seq);
	dpath := sys->sprint("/tmp/repl_%d_%d.dis", pid, seq);

	(src, startline) := build_source(epilogue, loc);
	fd := sys->create(bpath, Sys->OWRITE, 8r644);
	if(fd == nil)
		return (0, 1, sys->sprint("cannot create %s: %r", bpath));
	b := array of byte src;
	sys->write(fd, b, len b);
	fd = nil;

	(ok, eline, err) := compile_file(bpath, dpath, startline);
	sys->remove(bpath);
	if(!ok){
		sys->remove(dpath);
		return (0, eline, err);
	}

	if(runit){
		cmd := load Command dpath;
		if(cmd == nil){
			e := sys->sprint("load failed: %r");
			sys->remove(dpath);
			return (0, 1, e);
		}
		{
			cmd->init(nil, "repl" :: nil);
		} exception e {
		"*" =>
			sys->print("runtime exception: %s\n", e);
		}
	}
	sys->remove(dpath);
	return (1, 0, nil);
}

compile_file(src, outpath: string, startline: int): (int, int, string)
{
	epath := outpath + ".err";
	donec := chan of int;
	spawn run_limbo_proc(epath, src, outpath, donec);
	ok := <-donec;

	raw := "";
	fd := sys->open(epath, Sys->OREAD);
	if(fd != nil){
		buf := array[4096] of byte;
		while((n := sys->read(fd, buf, len buf)) > 0)
			raw += string buf[0:n];
		fd = nil;
	}
	sys->remove(epath);

	if(ok && len trim(raw) == 0)
		return (1, 0, nil);
	(eline, msg) := clean_err(raw, src, startline);
	return (0, eline, msg);
}

run_limbo_proc(epath, src, outpath: string, donec: chan of int)
{
	sys->pctl(Sys->NEWFD, list of {0, 1, 2});
	efd := sys->create(epath, Sys->OWRITE, 8r644);
	if(efd != nil){
		sys->dup(efd.fd, 1);
		sys->dup(efd.fd, 2);
		efd = nil;
	}
	cmd := load Command "/dis/limbo.dis";
	if(cmd == nil){
		sys->fprint(sys->fildes(2), "cannot load /dis/limbo.dis: %r\n");
		donec <-= 0;
		return;
	}
	ok := 1;
	{
		cmd->init(nil, "limbo" :: "-I" :: "/module" :: "-o" :: outpath :: src :: nil);
	} exception {
	"fail:*" =>
		ok = 0;
	}
	donec <-= ok;
}

contains(s, sub: string): int
{
	if(len sub == 0) return 1;
	if(len s < len sub) return 0;
	for(i := 0; i <= len s - len sub; i++)
		if(s[i:i + len sub] == sub)
			return 1;
	return 0;
}

find_str(s, sub: string): int
{
	if(len sub == 0 || len s < len sub) return -1;
	for(i := 0; i <= len s - len sub; i++)
		if(s[i:i + len sub] == sub)
			return i;
	return -1;
}

clean_err(raw, bpath: string, startline: int): (int, string)
{
	# Strip "/tmp/repl_...b:NN: " prefix from every line and compute 1-based user line number
	(nil, lines) := sys->tokenize(raw, "\n");
	out := "";
	first_line := 1;
	got_line := 0;
	pre := bpath + ":";
	for(; lines != nil; lines = tl lines){
		ln := trim(hd lines);
		if(len ln == 0)
			continue;
		if(has_prefix(ln, pre)){
			i := len pre;
			j := i;
			while(j < len ln && ln[j] >= '0' && ln[j] <= '9') j++;
			if(!got_line && j > i){
				rel := int ln[i:j] - startline + 1;
				if(rel < 1) rel = 1;
				first_line = rel;
				got_line = 1;
			}
			if(j < len ln && ln[j] == ':') j++;
			ln = trim(ln[j:]);
		}
		if(len out > 0)
			out += "\n";
		out += ln;
	}
	return (first_line, out);
}

split_lines_arr(s: string): array of string
{
	ll: list of string;
	st := 0;
	for(i := 0; i <= len s; i++){
		if(i == len s || s[i] == '\n'){
			ll = s[st:i] :: ll;
			st = i + 1;
		}
	}
	cnt := len ll;
	out := array[cnt] of string;
	for(k := cnt - 1; k >= 0; k--){
		out[k] = hd ll;
		ll = tl ll;
	}
	return out;
}

paren_balance(s: string): int
{
	d := 0;
	in_str := 0;
	q := 0;
	for(i := 0; i < len s; i++){
		c := s[i];
		if(in_str){
			if(c == '\\' && i + 1 < len s) i++;
			else if(c == q) in_str = 0;
			continue;
		}
		if(c == '"' || c == '\''){ in_str = 1; q = c; continue; }
		if(c == '(') d++;
		else if(c == ')') d--;
	}
	return d;
}

extract_near_tok(err: string): string
{
	p := find_str(err, "near `");
	if(p < 0)
		return "";
	p += 6;
	q := p;
	while(q < len err && err[q] != '`') q++;
	if(q <= p)
		return "";
	return trim(err[p:q]);
}

check_cond_parens(src_line: string): (string, string)
{
	st := trim(src_line);
	kw := "";
	rest := "";
	if(has_prefix(st, "else if ")){ kw = "else if"; rest = trim(st[8:]); }
	else if(has_prefix(st, "if ")){ kw = "if"; rest = trim(st[3:]); }
	else if(has_prefix(st, "while ")){ kw = "while"; rest = trim(st[6:]); }
	else if(has_prefix(st, "for ")){ kw = "for"; rest = trim(st[4:]); }
	if(kw == "" || len rest == 0 || rest[0] == '(')
		return ("", "");
	# Split condition before '{' if present to show exact fix
	bp := find_str(rest, "{");
	fix := "";
	if(bp > 0)
		fix = kw + " (" + trim(rest[0:bp]) + ") " + rest[bp:];
	else
		fix = kw + " (" + rest + ")";
	return (kw, fix);
}

print_error(input: string, eline: int, err: string)
{
	(nil, elines) := sys->tokenize(err, "\n");
	first := "";
	if(elines != nil)
		first = trim(hd elines);

	in_lines := split_lines_arr(input);
	if(eline < 1) eline = 1;
	if(eline > len in_lines) eline = len in_lines;
	src_line := in_lines[eline - 1];

	# Detect Go/Rust-style 'if cond { ... }' / 'while cond' / 'for ...' missing parentheses
	if(contains(first, "syntax error")){
		(ckw, cfix) := check_cond_parens(src_line);
		if(ckw != ""){
			last_fix_line = eline;
			last_fix_text = cfix;
			sys->print("error (line %d): '%s' condition must be in parentheses ()\n", eline, ckw);
			sys->print("  %d | %s\n", eline, src_line);
			sys->print("  hint: Limbo requires parentheses around '%s' conditions -> %s\n", ckw, cfix);
			sys->print("  (type :fix to apply, :fix <line> <text> to edit, or :last to copy)\n");
			return;
		}
	}

	# Detect missing semicolon right before '}' on the same line (e.g. "return (n+1)}")
	tok := extract_near_tok(first);
	if(contains(first, "syntax error") && tok == "}"){
		bpos := find_str(src_line, "}");
		if(bpos > 0){
			before := trim(src_line[0:bpos]);
			if(len before > 0){
				bl := before[len before - 1];
				if(bl != ';' && bl != '{' && bl != '}' && bl != ':' && bl != ','){
					fix := before + ";" + src_line[bpos:];
					last_fix_line = eline;
					last_fix_text = fix;
					sys->print("error (line %d): missing ';' before '}'\n", eline);
					sys->print("  %d | %s\n", eline, src_line);
					sys->print("  hint: Add ';' before '}' -> %s\n", fix);
					sys->print("  (type :fix to apply, :fix <line> <text> to edit, or :last to copy)\n");
					return;
				}
			}
		}
	}
	# Detect missing semicolon on previous line when parser fails on '}' or next statement
	if(contains(first, "syntax error") && eline > 1){
		pl := eline - 2;
		while(pl >= 0 && len trim(in_lines[pl]) == 0)
			pl--;
		if(pl >= 0){
			pt := trim(in_lines[pl]);
			last := pt[len pt - 1];
			if(last != ';' && last != '{' && last != '}' && last != ':' && last != ',' && last != '\\'){
				pnum := pl + 1;
				fix := pt + ";";
				last_fix_line = pnum;
				last_fix_text = fix;
				sys->print("error (line %d): missing ';' at end of statement\n", pnum);
				pref := sys->sprint("  %d | ", pnum);
				sys->print("%s%s\n", pref, in_lines[pl]);
				sys->print("  hint: Add ';' at the end of line %d -> %s\n", pnum, fix);
				sys->print("  (type :fix to apply, :fix <line> <text> to edit, or :last to copy)\n");
				return;
			}
		}
	}

	# Print primary error (skip noisy cascading syntax errors after the first)
	if(len in_lines > 1)
		sys->print("error (line %d): %s\n", eline, first);
	else
		sys->print("error: %s\n", first);

	# Show exact offending line with caret pointer under the token
	prefix := "  ";
	if(len in_lines > 1)
		prefix = sys->sprint("  %d | ", eline);
	if(len tok > 0){
		pos := find_str(src_line, tok);
		if(pos >= 0){
			sys->print("%s%s\n", prefix, src_line);
			pad := "";
			for(i := 0; i < len prefix + pos; i++)
				pad += " ";
			sys->print("%s^\n", pad);
		}
	}

	# Specific, actionable Limbo hints
	pb := paren_balance(src_line);
	hint := "";
	if(pb < 0)
		hint = "Unmatched ')' on this line — remove the extra ')' (and end the statement with ';').";
	else if(pb > 0)
		hint = "Unclosed '(' on this line — add a matching ')'.";
	else if(has_prefix(input, "fn ") && find_str(in_lines[0], "(") < 0 && find_str(in_lines[0], "{") >= 0)
		hint = "Limbo function parameters use parentheses (), not braces {} — e.g. fn add1(n: int): int { return n + 1; }";
	else if(contains(err, "no return") || contains(err, "return value") ||
	        (has_prefix(input, "fn ") && !contains(input, "return")))
		hint = "Limbo functions with a return type require an explicit 'return <expr>;' statement (no implicit return).";
	else if(contains(err, "not declared"))
		hint = "Declare variables with ':=' (e.g. x := 42), or load a module with ':use <mod>' (preloaded: sys, math, str).";
	else if(contains(err, "incompatible type") || contains(err, "type clash") || contains(err, "cannot convert"))
		hint = "Limbo has no implicit numeric conversions — use an explicit cast like 'real x', 'int x', or 'string x'.";
	else if(contains(err, "not a function") || contains(err, "cannot call"))
		hint = "Call module functions with '->' in Limbo (e.g. math->sqrt(2.0), str->toupper(\"hi\"), sys->print(\"%d\\n\", x)).";
	else if(contains(err, "syntax error"))
		hint = "Check parentheses (), braces {}, and semicolons ';' at the end of statements inside blocks.";

	if(hint != "")
		sys->print("  hint: %s\n", hint);
	sys->print("  (type :fix <line> <text> to edit a line, or :last to copy)\n");
}
