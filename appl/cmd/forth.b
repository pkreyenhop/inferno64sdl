implement Forth;

#
# forth — Native 64-bit Forth Interpreter for Inferno (written in Limbo)
#   - 64-bit cells (big), data stack, return stack, 65536-cell linear memory
#   - Threaded colon compiler (: ... ;) with IF/ELSE/THEN, BEGIN/UNTIL/WHILE/REPEAT/AGAIN,
#     DO/LOOP/+LOOP/I/J/LEAVE, RECURSE, EXIT, VARIABLE, CONSTANT, CREATE, ALLOT, !, @
#   - Comments ( ... ) and \ ..., ." ... ", S" ... ", TYPE, .S, WORDS, SEE, INCLUDE, BYE
#   - Inferno words: MS, TIME, CAT
#   - CLI: forth [file.fs ...] | forth -e "code" | interactive REPL (ok)
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;

Forth: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

# Opcodes for threaded colon definitions
OP_PRIM, OP_CALL, OP_LIT, OP_SLIT, OP_PRINTSTR,
OP_BRANCH, OP_0BRANCH, OP_DO, OP_LOOP, OP_PLOOP,
OP_LEAVE, OP_EXIT, OP_ADDR: con iota;

Inst: adt {
	op: int;
	ival: big;	# literal, branch target, or prim id / word idx
	sval: string;	# string literal for OP_SLIT / OP_PRINTSTR
};

# Word kinds
WK_PRIM, WK_COLON, WK_VAR, WK_CONST: con iota;

Word: adt {
	name: string;
	kind: int;
	prim: int;
	val: big;		# for WK_VAR (addr) or WK_CONST (value)
	code: array of ref Inst;
};

# Loop frame on loop stack
LoopFrame: adt {
	limit: big;
	idx: big;
	leave_ip: int;
};

# Compile-time control stack entry
CtlEntry: adt {
	kind: int;	# 1=IF, 2=ELSE, 3=BEGIN, 4=WHILE, 5=DO, 6=LEAVE
	pos: int;
};

# VM state
DMAX: con 1024;
RMAX: con 1024;
MMAX: con 65536;

dstack: array of big;
dsp := 0;

rstack: array of big;
rsp := 0;

lstack: array of ref LoopFrame;
lsp := 0;

mem: array of big;
here := 0;

# String heap for S" ... " (addressed by negative handles or string table index)
strtab: array of string;
nstr := 0;

dict: array of ref Word;
ndict := 0;

# Compiler state
compiling := 0;
cur_name := "";
cur_code: array of ref Inst;
cur_len := 0;
cstack: array of ref CtlEntry;
csp := 0;

# Input scanner state
in_src := "";
in_pos := 0;

# Abort flag (resets stacks on error)
aborted := 0;
bye_flag := 0;

# Primitive IDs
P_ADD, P_SUB, P_MUL, P_DIV, P_MOD, P_DIVMOD, P_1ADD, P_1SUB, P_2MUL, P_2DIV,
P_NEG, P_ABS, P_MIN, P_MAX, P_MULDIV,
P_DUP, P_DROP, P_SWAP, P_OVER, P_ROT, P_MROT, P_NIP, P_TUCK,
P_2DUP, P_2DROP, P_2SWAP, P_2OVER, P_QDUP, P_DEPTH, P_PICK, P_DOTS,
P_TOR, P_FROMR, P_RFETCH,
P_AND, P_OR, P_XOR, P_INVERT, P_LSHIFT, P_RSHIFT,
P_EQ, P_NE, P_LT, P_GT, P_LE, P_GE, P_ZEQ, P_ZLT, P_ZGT,
P_FETCH, P_STORE, P_PSTORE, P_HERE, P_ALLOT, P_COMMA, P_CELLS,
P_DOT, P_EMIT, P_CR, P_SPACE, P_SPACES, P_TYPE,
P_I, P_J, P_WORDS, P_BYE, P_MS, P_TIME, P_CAT: con iota;

init(nil: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
	if(bufio == nil){
		sys->fprint(sys->fildes(2), "forth: cannot load bufio: %r\n");
		raise "fail:load";
	}

	init_vm();

	# Parse CLI arguments
	interactive := 1;
	if(argv != nil && tl argv != nil){
		al := tl argv;
		interactive = 0;
		while(al != nil){
			a := hd al;
			al = tl al;
			if(a == "-i"){
				interactive = 1;
			} else if(a == "-e" && al != nil){
				eval_line(hd al);
				al = tl al;
			} else {
				load_file(a);
			}
			if(bye_flag)
				return;
		}
	}

	if(!interactive)
		return;

	stdin := bufio->fopen(sys->fildes(0), Bufio->OREAD);
	if(stdin == nil){
		sys->fprint(sys->fildes(2), "forth: cannot open stdin\n");
		raise "fail:stdin";
	}

	sys->print("Inferno Forth (64-bit Limbo) — type WORDS for dictionary, BYE to exit\n");
	for(;;){
		if(compiling)
			sys->print("... ");
		else
			sys->print("ok> ");
		line := stdin.gets('\n');
		if(line == nil){
			sys->print("\n");
			break;
		}
		eval_line(line);
		if(bye_flag)
			break;
		if(!aborted && !compiling)
			sys->print(" ok\n");
	}
}

init_vm()
{
	dstack = array[DMAX] of big;
	rstack = array[RMAX] of big;
	lstack = array[128] of ref LoopFrame;
	mem = array[MMAX] of big;
	for(i := 0; i < MMAX; i++)
		mem[i] = big 0;
	strtab = array[1024] of string;
	dict = array[512] of ref Word;
	cur_code = array[512] of ref Inst;
	cstack = array[128] of ref CtlEntry;

	# Arithmetic
	add_prim("+", P_ADD);
	add_prim("-", P_SUB);
	add_prim("*", P_MUL);
	add_prim("/", P_DIV);
	add_prim("MOD", P_MOD);
	add_prim("/MOD", P_DIVMOD);
	add_prim("1+", P_1ADD);
	add_prim("1-", P_1SUB);
	add_prim("2*", P_2MUL);
	add_prim("2/", P_2DIV);
	add_prim("NEGATE", P_NEG);
	add_prim("ABS", P_ABS);
	add_prim("MIN", P_MIN);
	add_prim("MAX", P_MAX);
	add_prim("*/", P_MULDIV);

	# Stack
	add_prim("DUP", P_DUP);
	add_prim("DROP", P_DROP);
	add_prim("SWAP", P_SWAP);
	add_prim("OVER", P_OVER);
	add_prim("ROT", P_ROT);
	add_prim("-ROT", P_MROT);
	add_prim("NIP", P_NIP);
	add_prim("TUCK", P_TUCK);
	add_prim("2DUP", P_2DUP);
	add_prim("2DROP", P_2DROP);
	add_prim("2SWAP", P_2SWAP);
	add_prim("2OVER", P_2OVER);
	add_prim("?DUP", P_QDUP);
	add_prim("DEPTH", P_DEPTH);
	add_prim("PICK", P_PICK);
	add_prim(".S", P_DOTS);

	# Return stack
	add_prim(">R", P_TOR);
	add_prim("R>", P_FROMR);
	add_prim("R@", P_RFETCH);

	# Bitwise / Logic
	add_prim("AND", P_AND);
	add_prim("OR", P_OR);
	add_prim("XOR", P_XOR);
	add_prim("INVERT", P_INVERT);
	add_prim("LSHIFT", P_LSHIFT);
	add_prim("RSHIFT", P_RSHIFT);
	add_const("TRUE", big -1);
	add_const("FALSE", big 0);
	add_const("BL", big 32);

	# Comparisons
	add_prim("=", P_EQ);
	add_prim("<>", P_NE);
	add_prim("<", P_LT);
	add_prim(">", P_GT);
	add_prim("<=", P_LE);
	add_prim(">=", P_GE);
	add_prim("0=", P_ZEQ);
	add_prim("0<", P_ZLT);
	add_prim("0>", P_ZGT);

	# Memory
	add_prim("@", P_FETCH);
	add_prim("!", P_STORE);
	add_prim("+!", P_PSTORE);
	add_prim("C@", P_FETCH);
	add_prim("C!", P_STORE);
	add_prim("HERE", P_HERE);
	add_prim("ALLOT", P_ALLOT);
	add_prim(",", P_COMMA);
	add_prim("CELLS", P_CELLS);

	# I/O
	add_prim(".", P_DOT);
	add_prim("U.", P_DOT);
	add_prim("EMIT", P_EMIT);
	add_prim("CR", P_CR);
	add_prim("SPACE", P_SPACE);
	add_prim("SPACES", P_SPACES);
	add_prim("TYPE", P_TYPE);

	# Loops & Tools
	add_prim("I", P_I);
	add_prim("J", P_J);
	add_prim("WORDS", P_WORDS);
	add_prim("BYE", P_BYE);

	# Inferno native
	add_prim("MS", P_MS);
	add_prim("TIME", P_TIME);
	add_prim("CAT", P_CAT);
}

# --- Dictionary Helpers ---

toupper_str(s: string): string
{
	r := s;
	for(i := 0; i < len r; i++)
		if(r[i] >= 'a' && r[i] <= 'z')
			r[i] -= 32;
	return r;
}

ensure_dict()
{
	if(ndict >= len dict){
		nd := array[len dict * 2] of ref Word;
		nd[0:] = dict;
		dict = nd;
	}
}

add_prim(name: string, id: int)
{
	ensure_dict();
	dict[ndict++] = ref Word(toupper_str(name), WK_PRIM, id, big 0, nil);
}

add_const(name: string, v: big)
{
	ensure_dict();
	dict[ndict++] = ref Word(toupper_str(name), WK_CONST, 0, v, nil);
}

add_var(name: string, addr: big)
{
	ensure_dict();
	dict[ndict++] = ref Word(toupper_str(name), WK_VAR, 0, addr, nil);
}

add_colon(name: string, code: array of ref Inst): int
{
	ensure_dict();
	idx := ndict;
	dict[ndict++] = ref Word(toupper_str(name), WK_COLON, 0, big 0, code);
	return idx;
}

find_word(name: string): int
{
	u := toupper_str(name);
	for(i := ndict - 1; i >= 0; i--)
		if(dict[i].name == u)
			return i;
	return -1;
}

# --- Stack Helpers ---

abort(msg: string)
{
	sys->print("error: %s\n", msg);
	dsp = 0;
	rsp = 0;
	lsp = 0;
	compiling = 0;
	csp = 0;
	cur_len = 0;
	aborted = 1;
}

dpush(v: big)
{
	if(dsp >= DMAX){ abort("data stack overflow"); return; }
	dstack[dsp++] = v;
}

dpop(): big
{
	if(dsp <= 0){ abort("data stack underflow"); return big 0; }
	return dstack[--dsp];
}

rpush(v: big)
{
	if(rsp >= RMAX){ abort("return stack overflow"); return; }
	rstack[rsp++] = v;
}

rpop(): big
{
	if(rsp <= 0){ abort("return stack underflow"); return big 0; }
	return rstack[--rsp];
}

alloc_str(s: string): big
{
	if(nstr >= len strtab){
		ns := array[len strtab * 2] of string;
		ns[0:] = strtab;
		strtab = ns;
	}
	id := nstr++;
	strtab[id] = s;
	return big id;
}

# --- Scanner ---

is_ws(c: int): int
{
	return c == ' ' || c == '\t' || c == '\n' || c == '\r';
}

next_word(): string
{
	n := len in_src;
	while(in_pos < n && is_ws(in_src[in_pos]))
		in_pos++;
	if(in_pos >= n)
		return "";
	s := in_pos;
	while(in_pos < n && !is_ws(in_src[in_pos]))
		in_pos++;
	return in_src[s:in_pos];
}

parse_until(delim: int): string
{
	n := len in_src;
	if(in_pos < n && in_src[in_pos] == ' ')
		in_pos++;
	s := in_pos;
	while(in_pos < n && in_src[in_pos] != delim)
		in_pos++;
	res := in_src[s:in_pos];
	if(in_pos < n && in_src[in_pos] == delim)
		in_pos++;
	return res;
}

parse_number(w: string): (int, big)
{
	if(len w == 0)
		return (0, big 0);
	neg := 0;
	i := 0;
	if(w[0] == '-'){ neg = 1; i = 1; }
	else if(w[0] == '+'){ i = 1; }
	if(i >= len w)
		return (0, big 0);

	base := big 10;
	if(i + 1 < len w && w[i] == '0' && (w[i+1] == 'x' || w[i+1] == 'X')){
		base = big 16;
		i += 2;
	} else if(w[i] == '$'){
		base = big 16;
		i++;
	}
	if(i >= len w)
		return (0, big 0);

	val := big 0;
	for(; i < len w; i++){
		c := w[i];
		d := -1;
		if(c >= '0' && c <= '9') d = c - '0';
		else if(base == big 16 && c >= 'a' && c <= 'f') d = c - 'a' + 10;
		else if(base == big 16 && c >= 'A' && c <= 'F') d = c - 'A' + 10;
		if(d < 0)
			return (0, big 0);
		val = val * base + big d;
	}
	if(neg)
		val = -val;
	return (1, val);
}

# --- Compiler Helpers ---

emit(op: int, ival: big, sval: string): int
{
	if(cur_len >= len cur_code){
		nc := array[len cur_code * 2] of ref Inst;
		nc[0:] = cur_code;
		cur_code = nc;
	}
	pos := cur_len++;
	cur_code[pos] = ref Inst(op, ival, sval);
	return pos;
}

cpush(kind, pos: int)
{
	if(csp >= len cstack){ abort("control stack overflow"); return; }
	cstack[csp++] = ref CtlEntry(kind, pos);
}

cpop(): ref CtlEntry
{
	if(csp <= 0){ abort("unbalanced control structure"); return nil; }
	return cstack[--csp];
}

# --- Evaluator ---

load_file(path: string)
{
	io := bufio->open(path, Bufio->OREAD);
	if(io == nil){
		abort(sys->sprint("cannot open %s: %r", path));
		return;
	}
	# Save outer scanner state so INCLUDE can be nested
	save_src := in_src;
	save_pos := in_pos;
	while((ln := io.gets('\n')) != nil){
		eval_line(ln);
		if(aborted || bye_flag)
			break;
	}
	io.close();
	in_src = save_src;
	in_pos = save_pos;
}

eval_line(line: string)
{
	aborted = 0;
	in_src = line;
	in_pos = 0;

	for(;;){
		w := next_word();
		if(w == "" || aborted || bye_flag)
			break;
		u := toupper_str(w);

		# Comments
		if(u == "\\"){
			in_pos = len in_src;
			break;
		}
		if(u == "("){
			parse_until(')');
			continue;
		}

		# Immediate / defining words
		if(u == ":"){
			if(compiling){ abort("nested ':' not allowed"); break; }
			nm := next_word();
			if(nm == ""){ abort("expected word name after ':'"); break; }
			compiling = 1;
			cur_name = toupper_str(nm);
			cur_len = 0;
			csp = 0;
			continue;
		}
		if(u == ";"){
			if(!compiling){ abort("';' outside colon definition"); break; }
			if(csp != 0){ abort("unclosed control structure before ';'"); break; }
			emit(OP_EXIT, big 0, nil);
			code := array[cur_len] of ref Inst;
			code[0:] = cur_code[0:cur_len];
			add_colon(cur_name, code);
			compiling = 0;
			cur_len = 0;
			continue;
		}
		if(u == "VARIABLE"){
			nm := next_word();
			if(nm == ""){ abort("expected name after VARIABLE"); break; }
			addr := big here;
			mem[here++] = big 0;
			add_var(nm, addr);
			continue;
		}
		if(u == "CREATE"){
			nm := next_word();
			if(nm == ""){ abort("expected name after CREATE"); break; }
			add_var(nm, big here);
			continue;
		}
		if(u == "CONSTANT"){
			nm := next_word();
			if(nm == ""){ abort("expected name after CONSTANT"); break; }
			v := dpop();
			if(aborted) break;
			add_const(nm, v);
			continue;
		}
		if(u == "INCLUDE"){
			fnm := next_word();
			if(fnm == ""){ abort("expected filename after INCLUDE"); break; }
			load_file(fnm);
			continue;
		}
		if(u == "SEE"){
			nm := next_word();
			if(nm == ""){ abort("expected word name after SEE"); break; }
			see_word(nm);
			continue;
		}
		if(u == ".\"" ){
			s := parse_until('"');
			if(compiling)
				emit(OP_PRINTSTR, big 0, s);
			else
				sys->print("%s", s);
			continue;
		}
		if(u == "S\""){
			s := parse_until('"');
			if(compiling)
				emit(OP_SLIT, big 0, s);
			else {
				h := alloc_str(s);
				dpush(h);
				dpush(big len s);
			}
			continue;
		}

		# Compile-time control flow words
		if(compiling){
			case u {
			"IF" =>
				p := emit(OP_0BRANCH, big 0, nil);
				cpush(1, p);
				continue;
			"ELSE" =>
				e := cpop();
				if(e == nil || e.kind != 1){ abort("ELSE without IF"); break; }
				p := emit(OP_BRANCH, big 0, nil);
				cur_code[e.pos].ival = big cur_len;
				cpush(2, p);
				continue;
			"THEN" =>
				e := cpop();
				if(e == nil || (e.kind != 1 && e.kind != 2)){ abort("THEN without IF/ELSE"); break; }
				cur_code[e.pos].ival = big cur_len;
				continue;
			"BEGIN" =>
				cpush(3, cur_len);
				continue;
			"UNTIL" =>
				e := cpop();
				if(e == nil || e.kind != 3){ abort("UNTIL without BEGIN"); break; }
				emit(OP_0BRANCH, big e.pos, nil);
				continue;
			"AGAIN" =>
				e := cpop();
				if(e == nil || e.kind != 3){ abort("AGAIN without BEGIN"); break; }
				emit(OP_BRANCH, big e.pos, nil);
				continue;
			"WHILE" =>
				p := emit(OP_0BRANCH, big 0, nil);
				cpush(4, p);
				continue;
			"REPEAT" =>
				ew := cpop();
				eb := cpop();
				if(ew == nil || ew.kind != 4 || eb == nil || eb.kind != 3){
					abort("REPEAT without BEGIN..WHILE");
					break;
				}
				emit(OP_BRANCH, big eb.pos, nil);
				cur_code[ew.pos].ival = big cur_len;
				continue;
			"DO" =>
				p := emit(OP_DO, big 0, nil);
				cpush(5, p);
				continue;
			"LEAVE" =>
				emit(OP_LEAVE, big 0, nil);
				continue;
			"LOOP" or "+LOOP" =>
				e := cpop();
				if(e == nil || e.kind != 5){ abort("LOOP without DO"); break; }
				op := OP_LOOP;
				if(u == "+LOOP") op = OP_PLOOP;
				emit(op, big (e.pos + 1), nil);
				cur_code[e.pos].ival = big cur_len;	# leave target
				continue;
			"RECURSE" =>
				# Patch target = ndict (the word currently being defined)
				emit(OP_CALL, big ndict, cur_name);
				continue;
			"EXIT" =>
				emit(OP_EXIT, big 0, nil);
				continue;
			}
			if(aborted)
				break;
		}

		# Dictionary lookup
		wi := find_word(w);
		if(wi >= 0){
			wd := dict[wi];
			if(compiling){
				case wd.kind {
				WK_PRIM  => emit(OP_PRIM, big wd.prim, wd.name);
				WK_COLON => emit(OP_CALL, big wi, wd.name);
				WK_VAR   => emit(OP_ADDR, wd.val, wd.name);
				WK_CONST => emit(OP_LIT, wd.val, wd.name);
				}
			} else {
				exec_word(wi);
			}
			continue;
		}

		# Number literal
		(isnum, nv) := parse_number(w);
		if(isnum){
			if(compiling)
				emit(OP_LIT, nv, nil);
			else
				dpush(nv);
			continue;
		}

		abort("unknown word: " + w);
		break;
	}
}

# --- Execution Engine ---

exec_word(wi: int)
{
	if(wi < 0 || wi >= ndict){
		abort("invalid word index");
		return;
	}
	wd := dict[wi];
	case wd.kind {
	WK_PRIM  => exec_prim(wd.prim);
	WK_VAR   => dpush(wd.val);
	WK_CONST => dpush(wd.val);
	WK_COLON => exec_colon(wd.code);
	}
}

exec_colon(code: array of ref Inst)
{
	ip := 0;
	n := len code;
	while(ip < n && !aborted && !bye_flag){
		ins := code[ip++];
		case ins.op {
		OP_PRIM =>
			exec_prim(int ins.ival);
		OP_CALL =>
			exec_word(int ins.ival);
		OP_LIT or OP_ADDR =>
			dpush(ins.ival);
		OP_SLIT =>
			h := alloc_str(ins.sval);
			dpush(h);
			dpush(big len ins.sval);
		OP_PRINTSTR =>
			sys->print("%s", ins.sval);
		OP_BRANCH =>
			ip = int ins.ival;
		OP_0BRANCH =>
			v := dpop();
			if(!aborted && v == big 0)
				ip = int ins.ival;
		OP_DO =>
			start := dpop();
			lim := dpop();
			if(!aborted){
				if(lsp >= len lstack){ abort("loop stack overflow"); return; }
				lstack[lsp++] = ref LoopFrame(lim, start, int ins.ival);
			}
		OP_LOOP =>
			if(lsp <= 0){ abort("loop stack underflow"); return; }
			lf := lstack[lsp - 1];
			lf.idx++;
			if(lf.idx < lf.limit)
				ip = int ins.ival;
			else
				lsp--;
		OP_PLOOP =>
			step := dpop();
			if(aborted) return;
			if(lsp <= 0){ abort("loop stack underflow"); return; }
			lf := lstack[lsp - 1];
			old := lf.idx;
			lf.idx += step;
			done := 0;
			if(step >= big 0 && old < lf.limit && lf.idx >= lf.limit) done = 1;
			else if(step < big 0 && old >= lf.limit && lf.idx < lf.limit) done = 1;
			if(!done)
				ip = int ins.ival;
			else
				lsp--;
		OP_LEAVE =>
			if(lsp <= 0){ abort("LEAVE outside DO..LOOP"); return; }
			lf := lstack[--lsp];
			ip = lf.leave_ip;
		OP_EXIT =>
			return;
		}
	}
}

exec_prim(id: int)
{
	a, b, c: big;
	case id {
	P_ADD => b = dpop(); a = dpop(); if(!aborted) dpush(a + b);
	P_SUB => b = dpop(); a = dpop(); if(!aborted) dpush(a - b);
	P_MUL => b = dpop(); a = dpop(); if(!aborted) dpush(a * b);
	P_DIV =>
		b = dpop(); a = dpop();
		if(!aborted){
			if(b == big 0) abort("division by zero");
			else dpush(a / b);
		}
	P_MOD =>
		b = dpop(); a = dpop();
		if(!aborted){
			if(b == big 0) abort("division by zero");
			else dpush(a % b);
		}
	P_DIVMOD =>
		b = dpop(); a = dpop();
		if(!aborted){
			if(b == big 0) abort("division by zero");
			else { dpush(a % b); dpush(a / b); }
		}
	P_1ADD => a = dpop(); if(!aborted) dpush(a + big 1);
	P_1SUB => a = dpop(); if(!aborted) dpush(a - big 1);
	P_2MUL => a = dpop(); if(!aborted) dpush(a << 1);
	P_2DIV => a = dpop(); if(!aborted) dpush(a >> 1);
	P_NEG  => a = dpop(); if(!aborted) dpush(-a);
	P_ABS  => a = dpop(); if(!aborted){ if(a < big 0) a = -a; dpush(a); }
	P_MIN  => b = dpop(); a = dpop(); if(!aborted){ if(b < a) a = b; dpush(a); }
	P_MAX  => b = dpop(); a = dpop(); if(!aborted){ if(b > a) a = b; dpush(a); }
	P_MULDIV =>
		c = dpop(); b = dpop(); a = dpop();
		if(!aborted){
			if(c == big 0) abort("division by zero");
			else dpush((a * b) / c);
		}

	P_DUP  => a = dpop(); if(!aborted){ dpush(a); dpush(a); }
	P_DROP => dpop();
	P_SWAP => b = dpop(); a = dpop(); if(!aborted){ dpush(b); dpush(a); }
	P_OVER => b = dpop(); a = dpop(); if(!aborted){ dpush(a); dpush(b); dpush(a); }
	P_ROT  => c = dpop(); b = dpop(); a = dpop(); if(!aborted){ dpush(b); dpush(c); dpush(a); }
	P_MROT => c = dpop(); b = dpop(); a = dpop(); if(!aborted){ dpush(c); dpush(a); dpush(b); }
	P_NIP  => b = dpop(); dpop(); if(!aborted) dpush(b);
	P_TUCK => b = dpop(); a = dpop(); if(!aborted){ dpush(b); dpush(a); dpush(b); }
	P_2DUP => b = dpop(); a = dpop(); if(!aborted){ dpush(a); dpush(b); dpush(a); dpush(b); }
	P_2DROP => dpop(); dpop();
	P_2SWAP =>
		d := dpop(); c = dpop(); b = dpop(); a = dpop();
		if(!aborted){ dpush(c); dpush(d); dpush(a); dpush(b); }
	P_2OVER =>
		if(dsp < 4) abort("data stack underflow");
		else { dpush(dstack[dsp - 4]); dpush(dstack[dsp - 4]); }
	P_QDUP => a = dpop(); if(!aborted){ dpush(a); if(a != big 0) dpush(a); }
	P_DEPTH => dpush(big dsp);
	P_PICK =>
		n := int dpop();
		if(!aborted){
			if(n < 0 || n >= dsp) abort("PICK out of range");
			else dpush(dstack[dsp - 1 - n]);
		}
	P_DOTS =>
		sys->print("<%d> ", dsp);
		for(i := 0; i < dsp; i++)
			sys->print("%bd ", dstack[i]);

	P_TOR    => a = dpop(); if(!aborted) rpush(a);
	P_FROMR  => a = rpop(); if(!aborted) dpush(a);
	P_RFETCH =>
		if(rsp <= 0) abort("return stack underflow");
		else dpush(rstack[rsp - 1]);

	P_AND    => b = dpop(); a = dpop(); if(!aborted) dpush(a & b);
	P_OR     => b = dpop(); a = dpop(); if(!aborted) dpush(a | b);
	P_XOR    => b = dpop(); a = dpop(); if(!aborted) dpush(a ^ b);
	P_INVERT => a = dpop(); if(!aborted) dpush(~a);
	P_LSHIFT => b = dpop(); a = dpop(); if(!aborted) dpush(a << int b);
	P_RSHIFT => b = dpop(); a = dpop(); if(!aborted) dpush(a >> int b);

	P_EQ  => b = dpop(); a = dpop(); if(!aborted) dpush(flag(a == b));
	P_NE  => b = dpop(); a = dpop(); if(!aborted) dpush(flag(a != b));
	P_LT  => b = dpop(); a = dpop(); if(!aborted) dpush(flag(a < b));
	P_GT  => b = dpop(); a = dpop(); if(!aborted) dpush(flag(a > b));
	P_LE  => b = dpop(); a = dpop(); if(!aborted) dpush(flag(a <= b));
	P_GE  => b = dpop(); a = dpop(); if(!aborted) dpush(flag(a >= b));
	P_ZEQ => a = dpop(); if(!aborted) dpush(flag(a == big 0));
	P_ZLT => a = dpop(); if(!aborted) dpush(flag(a < big 0));
	P_ZGT => a = dpop(); if(!aborted) dpush(flag(a > big 0));

	P_FETCH =>
		addr := int dpop();
		if(!aborted){
			if(addr < 0 || addr >= MMAX) abort("memory address out of range");
			else dpush(mem[addr]);
		}
	P_STORE =>
		addr := int dpop(); v := dpop();
		if(!aborted){
			if(addr < 0 || addr >= MMAX) abort("memory address out of range");
			else mem[addr] = v;
		}
	P_PSTORE =>
		addr := int dpop(); v := dpop();
		if(!aborted){
			if(addr < 0 || addr >= MMAX) abort("memory address out of range");
			else mem[addr] += v;
		}
	P_HERE => dpush(big here);
	P_ALLOT =>
		n := int dpop();
		if(!aborted){
			if(here + n < 0 || here + n >= MMAX) abort("ALLOT out of memory");
			else here += n;
		}
	P_COMMA =>
		v := dpop();
		if(!aborted){
			if(here >= MMAX) abort("out of memory");
			else mem[here++] = v;
		}
	P_CELLS => ;	# 1 cell = 1 unit in linear cell memory

	P_DOT  => a = dpop(); if(!aborted) sys->print("%bd ", a);
	P_EMIT => a = dpop(); if(!aborted) sys->print("%c", int a);
	P_CR   => sys->print("\n");
	P_SPACE => sys->print(" ");
	P_SPACES =>
		n := int dpop();
		if(!aborted)
			for(i := 0; i < n; i++) sys->print(" ");
	P_TYPE =>
		n := int dpop();
		h := int dpop();
		if(!aborted){
			if(h >= 0 && h < nstr){
				s := strtab[h];
				if(n < len s) s = s[0:n];
				sys->print("%s", s);
			}
		}

	P_I =>
		if(lsp <= 0) abort("I outside DO..LOOP");
		else dpush(lstack[lsp - 1].idx);
	P_J =>
		if(lsp < 2) abort("J outside nested DO..LOOP");
		else dpush(lstack[lsp - 2].idx);

	P_WORDS =>
		col := 0;
		for(i := ndict - 1; i >= 0; i--){
			nm := dict[i].name;
			if(col + len nm + 2 > 76){
				sys->print("\n");
				col = 0;
			}
			sys->print("%s ", nm);
			col += len nm + 1;
		}
		sys->print("\n");

	P_BYE =>
		bye_flag = 1;

	P_MS =>
		n := int dpop();
		if(!aborted && n > 0)
			sys->sleep(n);
	P_TIME =>
		dpush(big sys->millisec());
	P_CAT =>
		n := int dpop();
		h := int dpop();
		if(!aborted && h >= 0 && h < nstr){
			p := strtab[h];
			if(n < len p) p = p[0:n];
			fd := sys->open(p, Sys->OREAD);
			if(fd == nil)
				abort(sys->sprint("CAT: cannot open %s: %r", p));
			else {
				buf := array[4096] of byte;
				while((r := sys->read(fd, buf, len buf)) > 0)
					sys->print("%s", string buf[0:r]);
			}
		}
	}
}

flag(b: int): big
{
	if(b) return big -1;
	return big 0;
}

see_word(name: string)
{
	wi := find_word(name);
	if(wi < 0){
		sys->print("unknown word: %s\n", name);
		return;
	}
	wd := dict[wi];
	case wd.kind {
	WK_PRIM  => sys->print("(primitive %s)\n", wd.name);
	WK_CONST => sys->print("%bd CONSTANT %s\n", wd.val, wd.name);
	WK_VAR   => sys->print("VARIABLE %s  (addr %bd, val %bd)\n", wd.name, wd.val, mem[int wd.val]);
	WK_COLON =>
		sys->print(": %s ", wd.name);
		for(i := 0; i < len wd.code; i++){
			ins := wd.code[i];
			case ins.op {
			OP_PRIM or OP_CALL or OP_ADDR => sys->print("%s ", ins.sval);
			OP_LIT      => sys->print("%bd ", ins.ival);
			OP_SLIT     => sys->print("S\" %s\" ", ins.sval);
			OP_PRINTSTR => sys->print(".\" %s\" ", ins.sval);
			OP_BRANCH   => sys->print("[branch->%bd] ", ins.ival);
			OP_0BRANCH  => sys->print("[0branch->%bd] ", ins.ival);
			OP_DO       => sys->print("DO ");
			OP_LOOP     => sys->print("LOOP ");
			OP_PLOOP    => sys->print("+LOOP ");
			OP_LEAVE    => sys->print("LEAVE ");
			OP_EXIT     => if(i + 1 < len wd.code) sys->print("EXIT ");
			}
		}
		sys->print(";\n");
	}
}
