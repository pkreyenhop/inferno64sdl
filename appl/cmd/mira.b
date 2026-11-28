implement Mira;

#
# mira — Native Miranda Lazy Functional Language Interpreter for Inferno (in Limbo)
#   - Call-by-need lazy evaluation (memoized thunks) + infinite lists ([1..])
#   - Automatic currying & partial application
#   - Pattern-matching equations (0, n, [], (x:xs), (a,b), _) & guarded equations (, if ... / , otherwise)
#   - List comprehensions: [ x*x | x <- [1..10]; x mod 2 = 0 ]
#   - Arithmetic sequences: [1..10], [1,3..15], [1..]
#   - Classic Miranda operators: :, ++, #, =, ~=, &, \/, ~, div, mod, ^
#   - REPL commands: /h (help), /f <file> (load), /show, /r (reset), /q (quit)
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;

Mira: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

# --- Tokens ---
TK_EOF, TK_INT, TK_REAL, TK_STR, TK_CHAR, TK_ID,
TK_LP, TK_RP, TK_LB, TK_RB, TK_COMMA, TK_SEMI, TK_BAR,
TK_DOTDOT, TK_LARROW, TK_COLON, TK_PLUSPLUS,
TK_EQ, TK_NE, TK_LT, TK_LE, TK_GT, TK_GE,
TK_PLUS, TK_MINUS, TK_STAR, TK_SLASH, TK_CARET,
TK_AND, TK_OR, TK_TILDE, TK_HASH: con iota;

Tok: adt {
	kind: int;
	s: string;
	iv: big;
	rv: real;
};

# --- AST ---
Pat: adt {
	pick {
	Wild =>
	Var =>
		name: string;
	Int =>
		i: big;
	Bool =>
		b: int;
	Str =>
		s: string;
	Nil =>
	Cons =>
		head: ref Pat;
		tail: ref Pat;
	Tuple =>
		elems: array of ref Pat;
	}
};

Qual: adt {
	kind: int;	# 0=generator (pat <- expr), 1=filter (expr)
	pat: ref Pat;
	expr: ref Expr;
};

Expr: adt {
	pick {
	Int =>
		i: big;
	Real =>
		r: real;
	Bool =>
		b: int;
	Str =>
		s: string;
	Var =>
		name: string;
	Nil =>
	List =>
		elems: array of ref Expr;
	Range =>
		start: ref Expr;
		step: ref Expr;		# nil if default +1
		stop: ref Expr;		# nil if infinite [1..]
	Comp =>
		body: ref Expr;
		quals: array of ref Qual;
	Tuple =>
		elems: array of ref Expr;
	App =>
		fn_: ref Expr;
		arg: ref Expr;
	Bin =>
		op: int;
		l: ref Expr;
		r: ref Expr;
	Un =>
		op: int;
		e: ref Expr;
	If =>
		c: ref Expr;
		t: ref Expr;
		f: ref Expr;
	Where =>
		body: ref Expr;
		defs: array of ref Def;
	}
};

Clause: adt {
	pats: array of ref Pat;
	guard: ref Expr;	# nil means unconditional / otherwise
	body: ref Expr;
};

Def: adt {
	name: string;
	arity: int;
	clauses: array of ref Clause;
};

# --- Runtime Values ---
Binding: adt {
	name: string;
	val: ref Val;
	next: ref Binding;
};

Env: adt {
	vars: ref Binding;
	parent: ref Env;
};

Val: adt {
	pick {
	Int =>
		i: big;
	Real =>
		r: real;
	Bool =>
		b: int;
	Str =>
		s: string;
	Nil =>
	Cons =>
		head: ref Val;
		tail: ref Val;
	Tuple =>
		elems: array of ref Val;
	Closure =>
		name: string;
		arity: int;
		args: array of ref Val;
		clauses: array of ref Clause;
		env: ref Env;
	Prim =>
		name: string;
		arity: int;
		args: array of ref Val;
		id: int;
	Thunk =>
		expr: ref Expr;
		env: ref Env;
		forced: int;
		val: ref Val;
	}
};

# Primitives
PR_HD, PR_TL, PR_NULL, PR_TAKE, PR_DROP, PR_MAP, PR_FILTER,
PR_FOLDR, PR_FOLDL, PR_ZIP, PR_REV, PR_SUM, PR_PROD, PR_LEN,
PR_ABS, PR_MIN, PR_MAX, PR_SHOW, PR_ERROR, PR_ID, PR_CONST, PR_NOT: con iota;

# Globals
v_nil: ref Val;
v_true: ref Val;
v_false: ref Val;
global_env: ref Env;
user_defs: list of ref Def;
last_def_name := "";

toks: array of ref Tok;
tpos := 0;
perr := "";
rerr := "";
quit_flag := 0;

init(nil: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
	if(bufio == nil){
		sys->fprint(sys->fildes(2), "mira: cannot load bufio: %r\n");
		raise "fail:load";
	}

	v_nil = ref Val.Nil;
	v_true = ref Val.Bool(1);
	v_false = ref Val.Bool(0);
	init_prelude();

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
				run_line(hd al, 1);
				al = tl al;
			} else {
				load_script(a);
			}
			if(quit_flag)
				return;
		}
	}

	if(!interactive)
		return;

	stdin := bufio->fopen(sys->fildes(0), Bufio->OREAD);
	if(stdin == nil){
		sys->fprint(sys->fildes(2), "mira: cannot open stdin\n");
		raise "fail:stdin";
	}

	sys->print("Inferno Miranda (Lazy Functional Interpreter in Limbo) — /h for help, /q to quit\n");
	for(;;){
		sys->print("Miranda> ");
		line := stdin.gets('\n');
		if(line == nil){
			sys->print("\n");
			break;
		}
		tr := trim(line);
		if(len tr == 0)
			continue;
		if(tr[0] == '/'){
			handle_cmd(tr);
			if(quit_flag)
				break;
			continue;
		}
		run_line(tr, 1);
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

# --- Environment & Prelude ---

env_define(e: ref Env, name: string, v: ref Val)
{
	for(b := e.vars; b != nil; b = b.next){
		if(b.name == name){
			b.val = v;
			return;
		}
	}
	e.vars = ref Binding(name, v, e.vars);
}

env_lookup(e: ref Env, name: string): (ref Val, int)
{
	for(cur := e; cur != nil; cur = cur.parent){
		for(b := cur.vars; b != nil; b = b.next)
			if(b.name == name)
				return (b.val, 1);
	}
	return (nil, 0);
}

add_prim(e: ref Env, name: string, arity, id: int)
{
	env_define(e, name, ref Val.Prim(name, arity, array[0] of ref Val, id));
}

init_prelude()
{
	global_env = ref Env(nil, nil);
	user_defs = nil;
	last_def_name = "";

	env_define(global_env, "True", v_true);
	env_define(global_env, "False", v_false);
	env_define(global_env, "otherwise", v_true);
	env_define(global_env, "pi", ref Val.Real(3.141592653589793));

	add_prim(global_env, "hd", 1, PR_HD);
	add_prim(global_env, "tl", 1, PR_TL);
	add_prim(global_env, "null", 1, PR_NULL);
	add_prim(global_env, "take", 2, PR_TAKE);
	add_prim(global_env, "drop", 2, PR_DROP);
	add_prim(global_env, "map", 2, PR_MAP);
	add_prim(global_env, "filter", 2, PR_FILTER);
	add_prim(global_env, "foldr", 3, PR_FOLDR);
	add_prim(global_env, "foldl", 3, PR_FOLDL);
	add_prim(global_env, "zip", 2, PR_ZIP);
	add_prim(global_env, "reverse", 1, PR_REV);
	add_prim(global_env, "sum", 1, PR_SUM);
	add_prim(global_env, "product", 1, PR_PROD);
	add_prim(global_env, "length", 1, PR_LEN);
	add_prim(global_env, "abs", 1, PR_ABS);
	add_prim(global_env, "min2", 2, PR_MIN);
	add_prim(global_env, "max2", 2, PR_MAX);
	add_prim(global_env, "show", 1, PR_SHOW);
	add_prim(global_env, "error", 1, PR_ERROR);
	add_prim(global_env, "id", 1, PR_ID);
	add_prim(global_env, "const", 2, PR_CONST);
	add_prim(global_env, "not", 1, PR_NOT);
}

# --- REPL Commands ---

handle_cmd(cmd: string)
{
	(nil, flds) := sys->tokenize(cmd, " \t");
	if(flds == nil) return;
	op := hd flds;
	case op {
	"/q" or "/quit" =>
		quit_flag = 1;
	"/h" or "/help" =>
		sys->print("Miranda REPL commands & examples:\n");
		sys->print("  fact 0 = 1                    Pattern-matching definitions\n");
		sys->print("  fact n = n * fact (n - 1)\n");
		sys->print("  [x*x | x <- [1..10]; x mod 2 = 0]   List comprehensions\n");
		sys->print("  take 10 [1..]                 Lazy infinite lists\n");
		sys->print("  add x y = x + y               Currying: map (add 10) [1..5]\n");
		sys->print("  /f <file>                     Load a Miranda script file\n");
		sys->print("  /show                         List defined functions\n");
		sys->print("  /r                            Reset definitions\n");
		sys->print("  /q                            Quit\n");
	"/r" or "/reset" =>
		init_prelude();
		sys->print("Reset.\n");
	"/show" or "/e" =>
		for(l := user_defs; l != nil; l = tl l){
			d := hd l;
			sys->print("  %s (arity %d, %d clause(s))\n", d.name, d.arity, len d.clauses);
		}
	"/f" =>
		if(tl flds == nil){
			sys->print("usage: /f <filename>\n");
			return;
		}
		load_script(hd tl flds);
	* =>
		sys->print("unknown command %s (try /h)\n", op);
	}
}

load_script(path: string)
{
	io := bufio->open(path, Bufio->OREAD);
	if(io == nil){
		sys->print("error: cannot open %s: %r\n", path);
		return;
	}
	while((ln := io.gets('\n')) != nil){
		tr := trim(ln);
		if(len tr == 0) continue;
		if(len tr >= 2 && tr[0] == '|' && tr[1] == '|') continue;
		run_line(tr, 0);
	}
	io.close();
}

# --- Lexer ---

is_alpha(c: int): int
{
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_';
}

is_digit(c: int): int
{
	return c >= '0' && c <= '9';
}

is_idchar(c: int): int
{
	return is_alpha(c) || is_digit(c) || c == '\'';
}

lex(s: string): array of ref Tok
{
	tlst: list of ref Tok;
	n := len s;
	i := 0;
	while(i < n){
		c := s[i];
		if(c == ' ' || c == '\t' || c == '\n' || c == '\r'){ i++; continue; }
		# Comment ||
		if(c == '|' && i + 1 < n && s[i+1] == '|')
			break;
		# Two-char tokens
		if(c == '.' && i + 1 < n && s[i+1] == '.'){ tlst = ref Tok(TK_DOTDOT, "..", big 0, 0.0) :: tlst; i += 2; continue; }
		if(c == '<' && i + 1 < n && s[i+1] == '-'){ tlst = ref Tok(TK_LARROW, "<-", big 0, 0.0) :: tlst; i += 2; continue; }
		if(c == '<' && i + 1 < n && s[i+1] == '='){ tlst = ref Tok(TK_LE, "<=", big 0, 0.0) :: tlst; i += 2; continue; }
		if(c == '>' && i + 1 < n && s[i+1] == '='){ tlst = ref Tok(TK_GE, ">=", big 0, 0.0) :: tlst; i += 2; continue; }
		if(c == '~' && i + 1 < n && s[i+1] == '='){ tlst = ref Tok(TK_NE, "~=", big 0, 0.0) :: tlst; i += 2; continue; }
		if(c == '+' && i + 1 < n && s[i+1] == '+'){ tlst = ref Tok(TK_PLUSPLUS, "++", big 0, 0.0) :: tlst; i += 2; continue; }
		if(c == '\\' && i + 1 < n && s[i+1] == '/'){ tlst = ref Tok(TK_OR, "\\/", big 0, 0.0) :: tlst; i += 2; continue; }

		# Single-char tokens
		case c {
		'(' => tlst = ref Tok(TK_LP, "(", big 0, 0.0) :: tlst; i++; continue;
		')' => tlst = ref Tok(TK_RP, ")", big 0, 0.0) :: tlst; i++; continue;
		'[' => tlst = ref Tok(TK_LB, "[", big 0, 0.0) :: tlst; i++; continue;
		']' => tlst = ref Tok(TK_RB, "]", big 0, 0.0) :: tlst; i++; continue;
		',' => tlst = ref Tok(TK_COMMA, ",", big 0, 0.0) :: tlst; i++; continue;
		';' => tlst = ref Tok(TK_SEMI, ";", big 0, 0.0) :: tlst; i++; continue;
		'|' => tlst = ref Tok(TK_BAR, "|", big 0, 0.0) :: tlst; i++; continue;
		':' => tlst = ref Tok(TK_COLON, ":", big 0, 0.0) :: tlst; i++; continue;
		'=' => tlst = ref Tok(TK_EQ, "=", big 0, 0.0) :: tlst; i++; continue;
		'<' => tlst = ref Tok(TK_LT, "<", big 0, 0.0) :: tlst; i++; continue;
		'>' => tlst = ref Tok(TK_GT, ">", big 0, 0.0) :: tlst; i++; continue;
		'+' => tlst = ref Tok(TK_PLUS, "+", big 0, 0.0) :: tlst; i++; continue;
		'-' => tlst = ref Tok(TK_MINUS, "-", big 0, 0.0) :: tlst; i++; continue;
		'*' => tlst = ref Tok(TK_STAR, "*", big 0, 0.0) :: tlst; i++; continue;
		'/' => tlst = ref Tok(TK_SLASH, "/", big 0, 0.0) :: tlst; i++; continue;
		'^' => tlst = ref Tok(TK_CARET, "^", big 0, 0.0) :: tlst; i++; continue;
		'&' => tlst = ref Tok(TK_AND, "&", big 0, 0.0) :: tlst; i++; continue;
		'~' => tlst = ref Tok(TK_TILDE, "~", big 0, 0.0) :: tlst; i++; continue;
		'#' => tlst = ref Tok(TK_HASH, "#", big 0, 0.0) :: tlst; i++; continue;
		}

		# String literal
		if(c == '"'){
			i++;
			out := "";
			while(i < n && s[i] != '"'){
				if(s[i] == '\\' && i + 1 < n){
					i++;
					case s[i] {
					'n' => out[len out] = '\n';
					't' => out[len out] = '\t';
					'"' => out[len out] = '"';
					'\\' => out[len out] = '\\';
					* => out[len out] = s[i];
					}
					i++;
				} else
					out[len out] = s[i++];
			}
			if(i < n) i++;
			tlst = ref Tok(TK_STR, out, big 0, 0.0) :: tlst;
			continue;
		}

		# Number
		if(is_digit(c)){
			j := i;
			is_r := 0;
			while(j < n && is_digit(s[j])) j++;
			if(j + 1 < n && s[j] == '.' && is_digit(s[j+1])){
				is_r = 1;
				j++;
				while(j < n && is_digit(s[j])) j++;
			}
			w := s[i:j];
			if(is_r)
				tlst = ref Tok(TK_REAL, w, big 0, real w) :: tlst;
			else
				tlst = ref Tok(TK_INT, w, big w, 0.0) :: tlst;
			i = j;
			continue;
		}

		# Identifier
		if(is_alpha(c)){
			j := i + 1;
			while(j < n && is_idchar(s[j])) j++;
			tlst = ref Tok(TK_ID, s[i:j], big 0, 0.0) :: tlst;
			i = j;
			continue;
		}
		i++;
	}
	tlst = ref Tok(TK_EOF, "", big 0, 0.0) :: tlst;

	cnt := len tlst;
	arr := array[cnt] of ref Tok;
	for(k := cnt - 1; k >= 0; k--){
		arr[k] = hd tlst;
		tlst = tl tlst;
	}
	return arr;
}

peek(): ref Tok
{
	if(tpos >= len toks)
		return toks[len toks - 1];
	return toks[tpos];
}

next(): ref Tok
{
	t := peek();
	if(tpos < len toks - 1)
		tpos++;
	return t;
}

expect(k: int, msg: string): int
{
	if(peek().kind == k){
		next();
		return 1;
	}
	if(perr == "")
		perr = msg + " (got '" + peek().s + "')";
	return 0;
}

# --- Parser ---

# Check if top-level tokens look like a definition: "id pat* = expr" or "= expr" (guarded continuation)
is_def_line(): int
{
	if(len toks < 3) return 0;
	if(toks[0].kind == TK_EQ && last_def_name != "")
		return 2;	# guarded continuation "= rhs, if ..."
	if(toks[0].kind != TK_ID)
		return 0;
	# Scan at bracket depth 0 for '=' before any binary op that can't be in a pattern
	depth := 0;
	for(i := 1; i < len toks - 1; i++){
		k := toks[i].kind;
		if(k == TK_LP || k == TK_LB) depth++;
		else if(k == TK_RP || k == TK_RB) depth--;
		else if(depth == 0){
			if(k == TK_EQ) return 1;
			if(k == TK_PLUS || k == TK_MINUS || k == TK_STAR || k == TK_SLASH ||
			   k == TK_LT || k == TK_LE || k == TK_GT || k == TK_GE || k == TK_NE ||
			   k == TK_AND || k == TK_OR || k == TK_PLUSPLUS || k == TK_CARET)
				return 0;
			if(k == TK_ID && (toks[i].s == "div" || toks[i].s == "mod"))
				return 0;
		}
	}
	return 0;
}

parse_pat(): ref Pat
{
	p := parse_pat_atom();
	if(p == nil) return nil;
	if(peek().kind == TK_COLON){
		next();
		p2 := parse_pat();
		if(p2 == nil) return nil;
		return ref Pat.Cons(p, p2);
	}
	return p;
}

parse_pat_atom(): ref Pat
{
	t := peek();
	case t.kind {
	TK_INT =>
		next();
		return ref Pat.Int(t.iv);
	TK_STR =>
		next();
		return ref Pat.Str(t.s);
	TK_ID =>
		next();
		if(t.s == "_") return ref Pat.Wild;
		if(t.s == "True") return ref Pat.Bool(1);
		if(t.s == "False") return ref Pat.Bool(0);
		return ref Pat.Var(t.s);
	TK_LB =>
		next();
		if(peek().kind == TK_RB){
			next();
			return ref Pat.Nil;
		}
		perr = "only [] or (x:xs) list patterns supported";
		return nil;
	TK_LP =>
		next();
		p1 := parse_pat();
		if(p1 == nil) return nil;
		if(peek().kind == TK_COMMA){
			pl: list of ref Pat = p1 :: nil;
			while(peek().kind == TK_COMMA){
				next();
				pn := parse_pat();
				if(pn == nil) return nil;
				pl = pn :: pl;
			}
			expect(TK_RP, "expected ')' in tuple pattern");
			arr := array[len pl] of ref Pat;
			for(i := len arr - 1; i >= 0; i--){ arr[i] = hd pl; pl = tl pl; }
			return ref Pat.Tuple(arr);
		}
		expect(TK_RP, "expected ')' in pattern");
		return p1;
	}
	perr = "unexpected token in pattern: '" + t.s + "'";
	return nil;
}

# Expression grammar (lowest to highest precedence)
parse_expr(): ref Expr
{
	e := parse_or();
	if(e == nil) return nil;
	# Optional "where id = expr"
	if(peek().kind == TK_ID && peek().s == "where"){
		next();
		dl: list of ref Def;
		for(;;){
			d := parse_local_def();
			if(d == nil) break;
			dl = d :: dl;
			if(peek().kind == TK_SEMI) next();
			else break;
		}
		arr := array[len dl] of ref Def;
		for(i := len arr - 1; i >= 0; i--){ arr[i] = hd dl; dl = tl dl; }
		return ref Expr.Where(e, arr);
	}
	return e;
}

parse_local_def(): ref Def
{
	if(peek().kind != TK_ID) return nil;
	nm := next().s;
	pl: list of ref Pat;
	while(peek().kind != TK_EQ && peek().kind != TK_EOF){
		p := parse_pat_atom();
		if(p == nil) return nil;
		pl = p :: pl;
	}
	if(!expect(TK_EQ, "expected '=' in where definition")) return nil;
	body := parse_or();
	if(body == nil) return nil;
	pats := array[len pl] of ref Pat;
	for(i := len pats - 1; i >= 0; i--){ pats[i] = hd pl; pl = tl pl; }
	cl := array[1] of { ref Clause(pats, nil, body) };
	return ref Def(nm, len pats, cl);
}

parse_or(): ref Expr
{
	e := parse_and();
	while(e != nil && peek().kind == TK_OR){
		op := next().kind;
		r := parse_and();
		e = ref Expr.Bin(op, e, r);
	}
	return e;
}

parse_and(): ref Expr
{
	e := parse_cmp();
	while(e != nil && peek().kind == TK_AND){
		op := next().kind;
		r := parse_cmp();
		e = ref Expr.Bin(op, e, r);
	}
	return e;
}

parse_cmp(): ref Expr
{
	e := parse_cons();
	if(e == nil) return nil;
	k := peek().kind;
	if(k == TK_EQ || k == TK_NE || k == TK_LT || k == TK_LE || k == TK_GT || k == TK_GE){
		next();
		r := parse_cons();
		return ref Expr.Bin(k, e, r);
	}
	return e;
}

parse_cons(): ref Expr
{
	e := parse_add();
	if(e == nil) return nil;
	k := peek().kind;
	if(k == TK_COLON || k == TK_PLUSPLUS){
		next();
		r := parse_cons();	# right-associative
		return ref Expr.Bin(k, e, r);
	}
	return e;
}

parse_add(): ref Expr
{
	e := parse_mul();
	while(e != nil && (peek().kind == TK_PLUS || peek().kind == TK_MINUS)){
		op := next().kind;
		r := parse_mul();
		e = ref Expr.Bin(op, e, r);
	}
	return e;
}

parse_mul(): ref Expr
{
	e := parse_pow();
	while(e != nil){
		k := peek().kind;
		if(k == TK_STAR || k == TK_SLASH){
			next();
			r := parse_pow();
			e = ref Expr.Bin(k, e, r);
		} else if(k == TK_ID && (peek().s == "div" || peek().s == "mod")){
			op := TK_SLASH;
			if(next().s == "mod") op = TK_SEMI;	# internal tag for mod
			else op = TK_DOTDOT;	# internal tag for div
			r := parse_pow();
			e = ref Expr.Bin(op, e, r);
		} else
			break;
	}
	return e;
}

parse_pow(): ref Expr
{
	e := parse_unary();
	if(e != nil && peek().kind == TK_CARET){
		next();
		r := parse_pow();
		return ref Expr.Bin(TK_CARET, e, r);
	}
	return e;
}

parse_unary(): ref Expr
{
	k := peek().kind;
	if(k == TK_MINUS || k == TK_TILDE || k == TK_HASH){
		next();
		e := parse_unary();
		return ref Expr.Un(k, e);
	}
	return parse_app();
}

can_start_atom(t: ref Tok): int
{
	case t.kind {
	TK_INT or TK_REAL or TK_STR or TK_LP or TK_LB => return 1;
	TK_ID =>
		if(t.s == "if" || t.s == "then" || t.s == "else" || t.s == "where" ||
		   t.s == "div" || t.s == "mod" || t.s == "otherwise")
			return 0;
		return 1;
	}
	return 0;
}

parse_app(): ref Expr
{
	e := parse_atom();
	while(e != nil && can_start_atom(peek())){
		arg := parse_atom();
		if(arg == nil) break;
		e = ref Expr.App(e, arg);
	}
	return e;
}

parse_atom(): ref Expr
{
	t := peek();
	case t.kind {
	TK_INT =>
		next();
		return ref Expr.Int(t.iv);
	TK_REAL =>
		next();
		return ref Expr.Real(t.rv);
	TK_STR =>
		next();
		return ref Expr.Str(t.s);
	TK_ID =>
		next();
		if(t.s == "True") return ref Expr.Bool(1);
		if(t.s == "False") return ref Expr.Bool(0);
		return ref Expr.Var(t.s);
	TK_LP =>
		next();
		e1 := parse_expr();
		if(e1 == nil) return nil;
		if(peek().kind == TK_COMMA){
			el: list of ref Expr = e1 :: nil;
			while(peek().kind == TK_COMMA){
				next();
				en := parse_expr();
				if(en == nil) return nil;
				el = en :: el;
			}
			expect(TK_RP, "expected ')' in tuple");
			arr := array[len el] of ref Expr;
			for(i := len arr - 1; i >= 0; i--){ arr[i] = hd el; el = tl el; }
			return ref Expr.Tuple(arr);
		}
		expect(TK_RP, "expected ')'");
		return e1;
	TK_LB =>
		return parse_list_expr();
	}
	perr = "unexpected token '" + t.s + "'";
	return nil;
}

parse_list_expr(): ref Expr
{
	next();	# '['
	if(peek().kind == TK_RB){
		next();
		return ref Expr.Nil;
	}
	e1 := parse_expr();
	if(e1 == nil) return nil;

	# List comprehension: [ body | qual ; qual ... ]
	if(peek().kind == TK_BAR){
		next();
		ql: list of ref Qual;
		for(;;){
			# Check if generator: pat <- expr
			save := tpos;
			is_gen := 0;
			depth := 0;
			for(i := tpos; i < len toks - 1; i++){
				k := toks[i].kind;
				if(k == TK_LP || k == TK_LB) depth++;
				else if(k == TK_RP || k == TK_RB){
					if(depth == 0) break;
					depth--;
				} else if(depth == 0){
					if(k == TK_LARROW){ is_gen = 1; break; }
					if(k == TK_SEMI) break;
				}
			}
			if(is_gen){
				p := parse_pat();
				expect(TK_LARROW, "expected '<-' in list comprehension");
				src := parse_expr();
				ql = ref Qual(0, p, src) :: ql;
			} else {
				tpos = save;
				cond := parse_expr();
				ql = ref Qual(1, nil, cond) :: ql;
			}
			if(peek().kind == TK_SEMI) next();
			else break;
		}
		expect(TK_RB, "expected ']' after list comprehension");
		qarr := array[len ql] of ref Qual;
		for(i := len qarr - 1; i >= 0; i--){ qarr[i] = hd ql; ql = tl ql; }
		return ref Expr.Comp(e1, qarr);
	}

	# Range: [e1 ..] or [e1 .. e2]
	if(peek().kind == TK_DOTDOT){
		next();
		stop: ref Expr = nil;
		if(peek().kind != TK_RB)
			stop = parse_expr();
		expect(TK_RB, "expected ']' after range");
		return ref Expr.Range(e1, nil, stop);
	}

	# Comma-separated list or stepped range [e1, e2 .. e3]
	if(peek().kind == TK_COMMA){
		next();
		e2 := parse_expr();
		if(e2 == nil) return nil;
		if(peek().kind == TK_DOTDOT){
			next();
			stop: ref Expr = nil;
			if(peek().kind != TK_RB)
				stop = parse_expr();
			expect(TK_RB, "expected ']' after stepped range");
			return ref Expr.Range(e1, e2, stop);
		}
		el: list of ref Expr = e2 :: e1 :: nil;
		while(peek().kind == TK_COMMA){
			next();
			en := parse_expr();
			if(en == nil) return nil;
			el = en :: el;
		}
		expect(TK_RB, "expected ']' in list");
		arr := array[len el] of ref Expr;
		for(i := len arr - 1; i >= 0; i--){ arr[i] = hd el; el = tl el; }
		return ref Expr.List(arr);
	}

	expect(TK_RB, "expected ']'");
	return ref Expr.List(array[1] of { e1 });
}

# --- Line Execution (Definition or Expression) ---

run_line(line: string, print_res: int)
{
	toks = lex(line);
	tpos = 0;
	perr = "";
	rerr = "";
	if(peek().kind == TK_EOF)
		return;

	dk := is_def_line();
	if(dk > 0){
		nm := last_def_name;
		pats := array[0] of ref Pat;
		if(dk == 1){
			nm = next().s;
			pl: list of ref Pat;
			while(peek().kind != TK_EQ && peek().kind != TK_EOF){
				p := parse_pat_atom();
				if(p == nil) break;
				pl = p :: pl;
			}
			pats = array[len pl] of ref Pat;
			for(i := len pats - 1; i >= 0; i--){ pats[i] = hd pl; pl = tl pl; }
		}
		expect(TK_EQ, "expected '=' in definition");
		body := parse_expr();
		guard: ref Expr = nil;
		if(perr == "" && peek().kind == TK_COMMA){
			next();
			if(peek().kind == TK_ID && peek().s == "if"){
				next();
				guard = parse_expr();
			} else if(peek().kind == TK_ID && peek().s == "otherwise"){
				next();
				guard = nil;
			}
		}
		if(perr != ""){
			sys->print("syntax error: %s\n", perr);
			return;
		}
		# If guarded continuation (= rhs, if ...), reuse pats from previous clause of last_def_name
		if(dk == 2){
			prev := find_user_def(nm);
			if(prev != nil && len prev.clauses > 0)
				pats = prev.clauses[len prev.clauses - 1].pats;
		}
		add_user_clause(nm, ref Clause(pats, guard, body));
		last_def_name = nm;
		return;
	}

	e := parse_expr();
	if(perr != ""){
		sys->print("syntax error: %s\n", perr);
		return;
	}
	v := eval(e, global_env);
	if(rerr != ""){
		sys->print("error: %s\n", rerr);
		return;
	}
	if(print_res){
		s := show_val(v, 0);
		if(rerr != "")
			sys->print("error: %s\n", rerr);
		else
			sys->print("%s\n", s);
	}
}

find_user_def(name: string): ref Def
{
	for(l := user_defs; l != nil; l = tl l)
		if((hd l).name == name)
			return hd l;
	return nil;
}

add_user_clause(name: string, cl: ref Clause)
{
	d := find_user_def(name);
	if(d != nil && d.arity == len cl.pats && len cl.pats > 0){
		nc := array[len d.clauses + 1] of ref Clause;
		nc[0:] = d.clauses;
		nc[len d.clauses] = cl;
		d.clauses = nc;
	} else {
		# New definition (or replacing a 0-arity value / changed arity)
		d = ref Def(name, len cl.pats, array[1] of { cl });
		nl: list of ref Def;
		for(l := user_defs; l != nil; l = tl l)
			if((hd l).name != name)
				nl = hd l :: nl;
		user_defs = d :: nl;
	}

	if(d.arity == 0){
		# 0-arity value: store as lazy thunk!
		env_define(global_env, name, ref Val.Thunk(cl.body, global_env, 0, nil));
	} else {
		env_define(global_env, name, ref Val.Closure(name, d.arity, array[0] of ref Val, d.clauses, global_env));
	}
}

# --- Lazy Evaluator ---

force(v: ref Val): ref Val
{
	if(v == nil || rerr != "")
		return v;
	for(;;){
		pick t := v {
		Thunk =>
			if(t.forced)
				return t.val;
			res := eval(t.expr, t.env);
			res = force(res);
			t.val = res;
			t.forced = 1;
			return res;
		* =>
			return v;
		}
	}
}

eval(e: ref Expr, env: ref Env): ref Val
{
	if(e == nil || rerr != "")
		return v_nil;
	pick x := e {
	Int  => return ref Val.Int(x.i);
	Real => return ref Val.Real(x.r);
	Bool =>
		if(x.b) return v_true;
		return v_false;
	Str  => return ref Val.Str(x.s);
	Nil  => return v_nil;
	Var =>
		(v, ok) := env_lookup(env, x.name);
		if(!ok){
			rerr = "undefined identifier: " + x.name;
			return v_nil;
		}
		return force(v);
	List =>
		res: ref Val = v_nil;
		for(i := len x.elems - 1; i >= 0; i--)
			res = ref Val.Cons(ref Val.Thunk(x.elems[i], env, 0, nil), res);
		return res;
	Range =>
		a := as_int(force(eval(x.start, env)));
		if(rerr != "") return v_nil;
		step := big 1;
		if(x.step != nil){
			b := as_int(force(eval(x.step, env)));
			if(rerr != "") return v_nil;
			step = b - a;
		}
		has_stop := 0;
		stop := big 0;
		if(x.stop != nil){
			stop = as_int(force(eval(x.stop, env)));
			if(rerr != "") return v_nil;
			has_stop = 1;
		}
		return make_range(a, step, has_stop, stop);
	Comp =>
		return eval_comp(x.body, x.quals, 0, env);
	Tuple =>
		arr := array[len x.elems] of ref Val;
		for(i := 0; i < len x.elems; i++)
			arr[i] = ref Val.Thunk(x.elems[i], env, 0, nil);
		return ref Val.Tuple(arr);
	App =>
		fnv := force(eval(x.fn_, env));
		if(rerr != "") return v_nil;
		argv := ref Val.Thunk(x.arg, env, 0, nil);
		return apply1(fnv, argv);
	Un =>
		v := force(eval(x.e, env));
		if(rerr != "") return v_nil;
		case x.op {
		TK_MINUS =>
			pick n := v {
			Int  => return ref Val.Int(-n.i);
			Real => return ref Val.Real(-n.r);
			*    => rerr = "unary '-' expects number"; return v_nil;
			}
		TK_TILDE =>
			if(is_true(v)) return v_false;
			return v_true;
		TK_HASH =>
			return ref Val.Int(big list_len(v));
		}
	Bin =>
		return eval_bin(x.op, x.l, x.r, env);
	If =>
		c := force(eval(x.c, env));
		if(rerr != "") return v_nil;
		if(is_true(c)) return eval(x.t, env);
		return eval(x.f, env);
	Where =>
		ne := ref Env(nil, env);
		for(i := 0; i < len x.defs; i++){
			d := x.defs[i];
			if(d.arity == 0)
				env_define(ne, d.name, ref Val.Thunk(d.clauses[0].body, ne, 0, nil));
			else
				env_define(ne, d.name, ref Val.Closure(d.name, d.arity, array[0] of ref Val, d.clauses, ne));
		}
		return eval(x.body, ne);
	}
	return v_nil;
}

make_range(cur, step: big, has_stop: int, stop: big): ref Val
{
	if(has_stop){
		if(step >= big 0 && cur > stop) return v_nil;
		if(step < big 0 && cur < stop) return v_nil;
	}
	# Build lazy tail thunk via synthetic Range expression
	ne := ref Env(nil, global_env);
	next_e := ref Expr.Range(ref Expr.Int(cur + step),
		ref Expr.Int(cur + step + step),
		nil);
	if(has_stop)
		next_e = ref Expr.Range(ref Expr.Int(cur + step),
			ref Expr.Int(cur + step + step),
			ref Expr.Int(stop));
	return ref Val.Cons(ref Val.Int(cur), ref Val.Thunk(next_e, ne, 0, nil));
}

eval_comp(body: ref Expr, quals: array of ref Qual, qi: int, env: ref Env): ref Val
{
	if(rerr != "") return v_nil;
	if(qi >= len quals)
		return ref Val.Cons(ref Val.Thunk(body, env, 0, nil), v_nil);
	q := quals[qi];
	if(q.kind == 1){
		# Filter guard
		c := force(eval(q.expr, env));
		if(rerr != "") return v_nil;
		if(is_true(c))
			return eval_comp(body, quals, qi + 1, env);
		return v_nil;
	}
	# Generator: pat <- src
	src := force(eval(q.expr, env));
	if(rerr != "") return v_nil;
	return comp_iter(body, quals, qi, q.pat, src, env);
}

comp_iter(body: ref Expr, quals: array of ref Qual, qi: int, pat: ref Pat, src: ref Val, env: ref Env): ref Val
{
	src = force(src);
	if(rerr != "") return v_nil;
	pick s := src {
	Nil => return v_nil;
	Cons =>
		ne := ref Env(nil, env);
		if(match_pat(pat, s.head, ne)){
			head_res := eval_comp(body, quals, qi + 1, ne);
			tail_res := comp_iter(body, quals, qi, pat, s.tail, env);
			return lazy_append(head_res, tail_res);
		}
		return comp_iter(body, quals, qi, pat, s.tail, env);
	* =>
		rerr = "generator in list comprehension expects a list";
		return v_nil;
	}
}

lazy_append(a, b: ref Val): ref Val
{
	a = force(a);
	if(rerr != "") return v_nil;
	pick x := a {
	Nil  => return b;
	Cons => return ref Val.Cons(x.head, lazy_append(x.tail, b));
	*    => rerr = "'++' expects lists"; return v_nil;
	}
}

eval_bin(op: int, le, re: ref Expr, env: ref Env): ref Val
{
	# Lazy cons!
	if(op == TK_COLON)
		return ref Val.Cons(ref Val.Thunk(le, env, 0, nil), ref Val.Thunk(re, env, 0, nil));

	# Short-circuit boolean operators
	if(op == TK_AND){
		lv := force(eval(le, env));
		if(rerr != "" || !is_true(lv)) return v_false;
		rv := force(eval(re, env));
		if(is_true(rv)) return v_true;
		return v_false;
	}
	if(op == TK_OR){
		lv := force(eval(le, env));
		if(rerr != "") return v_false;
		if(is_true(lv)) return v_true;
		rv := force(eval(re, env));
		if(is_true(rv)) return v_true;
		return v_false;
	}

	lv := force(eval(le, env));
	if(rerr != "") return v_nil;
	if(op == TK_PLUSPLUS){
		pick x := lv {
		Str =>
			rv := force(eval(re, env));
			pick y := rv {
			Str => return ref Val.Str(x.s + y.s);
			*   => rerr = "'++' type mismatch"; return v_nil;
			}
		* =>
			return lazy_append(lv, ref Val.Thunk(re, env, 0, nil));
		}
	}

	rv := force(eval(re, env));
	if(rerr != "") return v_nil;

	if(op == TK_EQ) return mkbool(val_eq(lv, rv));
	if(op == TK_NE) return mkbool(!val_eq(lv, rv));

	# Numeric operations
	(ok1, r1, i1, f1) := as_num(lv);
	(ok2, r2, i2, f2) := as_num(rv);
	if(!ok1 || !ok2){
		rerr = "numeric operator expects numbers";
		return v_nil;
	}
	isr := r1 || r2;
	case op {
	TK_PLUS =>
		if(isr) return ref Val.Real(f1 + f2);
		return ref Val.Int(i1 + i2);
	TK_MINUS =>
		if(isr) return ref Val.Real(f1 - f2);
		return ref Val.Int(i1 - i2);
	TK_STAR =>
		if(isr) return ref Val.Real(f1 * f2);
		return ref Val.Int(i1 * i2);
	TK_SLASH =>
		if(f2 == 0.0){ rerr = "division by zero"; return v_nil; }
		return ref Val.Real(f1 / f2);
	TK_DOTDOT =>	# div
		if(i2 == big 0){ rerr = "division by zero"; return v_nil; }
		return ref Val.Int(i1 / i2);
	TK_SEMI =>	# mod
		if(i2 == big 0){ rerr = "division by zero"; return v_nil; }
		return ref Val.Int(i1 % i2);
	TK_CARET =>
		res := big 1;
		for(k := big 0; k < i2; k++)
			res *= i1;
		return ref Val.Int(res);
	TK_LT => return mkbool(f1 < f2);
	TK_LE => return mkbool(f1 <= f2);
	TK_GT => return mkbool(f1 > f2);
	TK_GE => return mkbool(f1 >= f2);
	}
	return v_nil;
}

# --- Pattern Matching & Function Application ---

match_pat(p: ref Pat, v: ref Val, env: ref Env): int
{
	pick x := p {
	Wild => return 1;
	Var =>
		env_define(env, x.name, v);	# keep lazy!
		return 1;
	Int =>
		fv := force(v);
		pick y := fv { Int => return y.i == x.i; * => return 0; }
	Bool =>
		fv := force(v);
		pick y := fv { Bool => return y.b == x.b; * => return 0; }
	Str =>
		fv := force(v);
		pick y := fv { Str => return y.s == x.s; * => return 0; }
	Nil =>
		fv := force(v);
		pick y := fv { Nil => return 1; * => return 0; }
	Cons =>
		fv := force(v);
		pick y := fv {
		Cons =>
			return match_pat(x.head, y.head, env) && match_pat(x.tail, y.tail, env);
		* => return 0;
		}
	Tuple =>
		fv := force(v);
		pick y := fv {
		Tuple =>
			if(len y.elems != len x.elems) return 0;
			for(i := 0; i < len x.elems; i++)
				if(!match_pat(x.elems[i], y.elems[i], env))
					return 0;
			return 1;
		* => return 0;
		}
	}
}

apply1(fnv, arg: ref Val): ref Val
{
	fnv = force(fnv);
	if(rerr != "") return v_nil;
	pick f := fnv {
	Closure =>
		n := len f.args;
		na := array[n + 1] of ref Val;
		if(n > 0) na[0:] = f.args;
		na[n] = arg;
		if(len na < f.arity)
			return ref Val.Closure(f.name, f.arity, na, f.clauses, f.env);
		# Saturated call: try each clause in order
		for(i := 0; i < len f.clauses; i++){
			cl := f.clauses[i];
			ne := ref Env(nil, f.env);
			ok := 1;
			for(j := 0; j < len cl.pats; j++){
				if(!match_pat(cl.pats[j], na[j], ne)){
					ok = 0;
					break;
				}
			}
			if(ok && cl.guard != nil){
				gv := force(eval(cl.guard, ne));
				if(rerr != "") return v_nil;
				if(!is_true(gv)) ok = 0;
			}
			if(ok)
				return eval(cl.body, ne);
		}
		rerr = "non-exhaustive patterns in function '" + f.name + "'";
		return v_nil;

	Prim =>
		n := len f.args;
		na := array[n + 1] of ref Val;
		if(n > 0) na[0:] = f.args;
		na[n] = arg;
		if(len na < f.arity)
			return ref Val.Prim(f.name, f.arity, na, f.id);
		return exec_prim(f.id, na);

	* =>
		rerr = "cannot apply non-function value: " + show_val(fnv, 0);
		return v_nil;
	}
}

exec_prim(id: int, args: array of ref Val): ref Val
{
	case id {
	PR_ID    => return force(args[0]);
	PR_CONST => return force(args[0]);
	PR_NOT   => return mkbool(!is_true(force(args[0])));
	PR_HD =>
		v := force(args[0]);
		pick x := v { Cons => return force(x.head); * => rerr = "hd of empty/non-list"; return v_nil; }
	PR_TL =>
		v := force(args[0]);
		pick x := v { Cons => return force(x.tail); * => rerr = "tl of empty/non-list"; return v_nil; }
	PR_NULL =>
		v := force(args[0]);
		pick x := v { Nil => return v_true; * => return v_false; }
	PR_TAKE =>
		n := as_int(force(args[0]));
		if(rerr != "" || n <= big 0) return v_nil;
		return prim_take(int n, args[1]);
	PR_DROP =>
		n := int as_int(force(args[0]));
		cur := force(args[1]);
		while(n > 0 && rerr == ""){
			pick x := cur {
			Cons => cur = force(x.tail); n--;
			Nil  => return v_nil;
			*    => rerr = "drop expects a list"; return v_nil;
			}
		}
		return cur;
	PR_MAP =>
		return prim_map(force(args[0]), args[1]);
	PR_FILTER =>
		return prim_filter(force(args[0]), args[1]);
	PR_FOLDR =>
		return prim_foldr(force(args[0]), args[1], args[2]);
	PR_FOLDL =>
		fnv := force(args[0]);
		acc := force(args[1]);
		cur := force(args[2]);
		for(;;){
			if(rerr != "") return v_nil;
			pick x := cur {
			Nil  => return acc;
			Cons =>
				acc = force(apply1(apply1(fnv, acc), x.head));
				cur = force(x.tail);
			* => rerr = "foldl expects a list"; return v_nil;
			}
		}
	PR_ZIP =>
		return prim_zip(args[0], args[1]);
	PR_REV =>
		cur := force(args[0]);
		res: ref Val = v_nil;
		for(;;){
			if(rerr != "") return v_nil;
			pick x := cur {
			Nil  => return res;
			Cons => res = ref Val.Cons(x.head, res); cur = force(x.tail);
			*    => rerr = "reverse expects a list"; return v_nil;
			}
		}
	PR_SUM =>
		cur := force(args[0]);
		s := big 0;
		for(;;){
			if(rerr != "") return v_nil;
			pick x := cur {
			Nil  => return ref Val.Int(s);
			Cons => s += as_int(force(x.head)); cur = force(x.tail);
			*    => rerr = "sum expects a list"; return v_nil;
			}
		}
	PR_PROD =>
		cur := force(args[0]);
		p := big 1;
		for(;;){
			if(rerr != "") return v_nil;
			pick x := cur {
			Nil  => return ref Val.Int(p);
			Cons => p *= as_int(force(x.head)); cur = force(x.tail);
			*    => rerr = "product expects a list"; return v_nil;
			}
		}
	PR_LEN =>
		return ref Val.Int(big list_len(force(args[0])));
	PR_ABS =>
		v := force(args[0]);
		pick x := v {
		Int  => if(x.i < big 0) return ref Val.Int(-x.i); return v;
		Real => if(x.r < 0.0) return ref Val.Real(-x.r); return v;
		*    => rerr = "abs expects a number"; return v_nil;
		}
	PR_MIN or PR_MAX =>
		a := force(args[0]); b := force(args[1]);
		(ok1, nil, nil, f1) := as_num(a);
		(ok2, nil, nil, f2) := as_num(b);
		if(!ok1 || !ok2){ rerr = "min2/max2 expects numbers"; return v_nil; }
		if((id == PR_MIN && f1 <= f2) || (id == PR_MAX && f1 >= f2)) return a;
		return b;
	PR_SHOW =>
		return ref Val.Str(show_val(args[0], 0));
	PR_ERROR =>
		rerr = show_val(args[0], 0);
		return v_nil;
	}
	return v_nil;
}

prim_take(n: int, xs: ref Val): ref Val
{
	if(n <= 0 || rerr != "") return v_nil;
	v := force(xs);
	pick x := v {
	Nil  => return v_nil;
	Cons => return ref Val.Cons(x.head, prim_take(n - 1, x.tail));
	*    => rerr = "take expects a list"; return v_nil;
	}
}

prim_map(fnv, xs: ref Val): ref Val
{
	v := force(xs);
	if(rerr != "") return v_nil;
	pick x := v {
	Nil  => return v_nil;
	Cons => return ref Val.Cons(apply1(fnv, x.head), prim_map(fnv, x.tail));
	*    => rerr = "map expects a list"; return v_nil;
	}
}

prim_filter(fnv, xs: ref Val): ref Val
{
	v := force(xs);
	if(rerr != "") return v_nil;
	pick x := v {
	Nil  => return v_nil;
	Cons =>
		if(is_true(force(apply1(fnv, x.head))))
			return ref Val.Cons(x.head, prim_filter(fnv, x.tail));
		return prim_filter(fnv, x.tail);
	* => rerr = "filter expects a list"; return v_nil;
	}
}

prim_foldr(fnv, z, xs: ref Val): ref Val
{
	v := force(xs);
	if(rerr != "") return v_nil;
	pick x := v {
	Nil  => return force(z);
	Cons => return apply1(apply1(fnv, x.head), prim_foldr(fnv, z, x.tail));
	*    => rerr = "foldr expects a list"; return v_nil;
	}
}

prim_zip(xs, ys: ref Val): ref Val
{
	vx := force(xs);
	vy := force(ys);
	if(rerr != "") return v_nil;
	pick a := vx {
	Cons =>
		pick b := vy {
		Cons =>
			tup := ref Val.Tuple(array[2] of { a.head, b.head });
			return ref Val.Cons(tup, prim_zip(a.tail, b.tail));
		* => return v_nil;
		}
	* => return v_nil;
	}
}

# --- Helpers & Value Printer ---

mkbool(b: int): ref Val
{
	if(b) return v_true;
	return v_false;
}

is_true(v: ref Val): int
{
	pick x := v {
	Bool => return x.b;
	*    => return 0;
	}
}

as_int(v: ref Val): big
{
	pick x := v {
	Int => return x.i;
	*   => rerr = "expected integer"; return big 0;
	}
}

as_num(v: ref Val): (int, int, big, real)
{
	pick x := v {
	Int  => return (1, 0, x.i, real x.i);
	Real => return (1, 1, big x.r, x.r);
	*    => return (0, 0, big 0, 0.0);
	}
}

list_len(v: ref Val): int
{
	n := 0;
	cur := force(v);
	for(;;){
		if(rerr != "") return 0;
		pick x := cur {
		Nil  => return n;
		Cons => n++; cur = force(x.tail);
		Str  => return len x.s;
		*    => rerr = "expected list or string"; return 0;
		}
	}
}

val_eq(a, b: ref Val): int
{
	a = force(a); b = force(b);
	pick x := a {
	Int  => pick y := b { Int  => return x.i == y.i; Real => return real x.i == y.r; * => return 0; }
	Real => pick y := b { Real => return x.r == y.r; Int  => return x.r == real y.i; * => return 0; }
	Bool => pick y := b { Bool => return x.b == y.b; * => return 0; }
	Str  => pick y := b { Str  => return x.s == y.s; * => return 0; }
	Nil  => pick y := b { Nil  => return 1; * => return 0; }
	Cons => pick y := b { Cons => return val_eq(x.head, y.head) && val_eq(x.tail, y.tail); * => return 0; }
	Tuple => pick y := b {
		Tuple =>
			if(len x.elems != len y.elems) return 0;
			for(i := 0; i < len x.elems; i++)
				if(!val_eq(x.elems[i], y.elems[i])) return 0;
			return 1;
		* => return 0;
		}
	* => return 0;
	}
}

show_val(v: ref Val, depth: int): string
{
	if(depth > 64) return "...";
	v = force(v);
	if(v == nil || rerr != "") return "";
	pick x := v {
	Int  => return sys->sprint("%bd", x.i);
	Real => return sys->sprint("%g", x.r);
	Bool =>
		if(x.b) return "True";
		return "False";
	Str  => return "\"" + x.s + "\"";
	Nil  => return "[]";
	Closure => return "<function " + x.name + ">";
	Prim    => return "<builtin " + x.name + ">";
	Tuple =>
		s := "(";
		for(i := 0; i < len x.elems; i++){
			if(i > 0) s += ", ";
			s += show_val(x.elems[i], depth + 1);
		}
		return s + ")";
	Cons =>
		s := "[";
		cur: ref Val = v;
		cnt := 0;
	ShowL:
		for(;;){
			cur = force(cur);
			if(rerr != "") break ShowL;
			pick p := cur {
			Nil => break ShowL;
			Cons =>
				if(cnt > 0) s += ", ";
				if(cnt >= 100){
					s += "...";
					break ShowL;
				}
				s += show_val(p.head, depth + 1);
				cnt++;
				cur = p.tail;
			* => break ShowL;
			}
		}
		return s + "]";
	}
	return "";
}
