implement Lisp;

#
# lisp — Native Scheme-flavored Lisp Interpreter for Inferno (written in Limbo)
#   - Lexical closures, proper tail-call optimization (TCO), defmacro, quote (')
#   - 64-bit ints (big), IEEE reals, strings, symbols, booleans, dotted pairs & lists
#   - Special forms: quote, if, cond, and, or, begin, define, set!, lambda/fn, defmacro, let, let*
#   - Built-ins: arithmetic, math, lists, map/filter/apply, strings, load, read-file/write-file
#   - CLI: lisp [file.scm ...] | lisp -e "(expr)" | interactive REPL (lisp>)
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "math.m";
	math: Math;
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "sedit.m";
	sedit: SEdit;

Lisp: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

Val: adt {
	pick {
	Nil =>
	Bool =>
		b: int;
	Int =>
		i: big;
	Real =>
		r: real;
	Str =>
		s: string;
	Sym =>
		name: string;
	Pair =>
		car: ref Val;
		cdr: ref Val;
	Prim =>
		name: string;
		id: int;
	Closure =>
		params: ref Val;
		body: ref Val;
		env: ref Env;
		ismacro: int;
	}
};

Binding: adt {
	name: string;
	val: ref Val;
	next: ref Binding;
};

Env: adt {
	vars: ref Binding;
	parent: ref Env;
};

# Primitive IDs
PR_ADD, PR_SUB, PR_MUL, PR_DIV, PR_MOD, PR_ABS, PR_MIN, PR_MAX,
PR_SQRT, PR_SIN, PR_COS,
PR_NUMEQ, PR_LT, PR_GT, PR_LE, PR_GE, PR_EQ, PR_EQUAL, PR_NOT,
PR_CONS, PR_CAR, PR_CDR, PR_LIST, PR_LEN, PR_APPEND, PR_REV,
PR_NULLP, PR_PAIRP, PR_NUMP, PR_STRP, PR_SYMP, PR_PROCP, PR_BOOLP,
PR_MAP, PR_FILTER, PR_APPLY,
PR_STRAPP, PR_STRLEN, PR_SUBSTR, PR_NUM2STR, PR_STR2NUM, PR_SYM2STR, PR_STR2SYM,
PR_DISP, PR_PRINTLN, PR_NL, PR_LOAD, PR_READFILE, PR_WRITEFILE,
PR_TIME, PR_SLEEP, PR_EXIT, PR_ENV, PR_ED, PR_PP: con iota;

# Singleton values
v_nil: ref Val;
v_true: ref Val;
v_false: ref Val;

global_env: ref Env;
draw_ctxt: ref Draw->Context;
quit_flag := 0;

# Reader state
rsrc := "";
rpos := 0;

init(ctxt: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	math = load Math Math->PATH;
	bufio = load Bufio Bufio->PATH;
	draw_ctxt = ctxt;
	if(bufio == nil || math == nil){
		sys->fprint(sys->fildes(2), "lisp: failed to load bufio/math\n");
		raise "fail:load";
	}

	v_nil = ref Val.Nil;
	v_true = ref Val.Bool(1);
	v_false = ref Val.Bool(0);
	global_env = init_env();

	# CLI args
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
				(v, err) := eval_string(hd al, global_env);
				if(err != nil)
					sys->fprint(sys->fildes(2), "error: %s\n", err);
				else if(v != nil && !is_nil_val(v))
					sys->print("%s\n", val_to_str(v, 1));
				al = tl al;
			} else {
				err := load_lisp_file(a, global_env);
				if(err != nil)
					sys->fprint(sys->fildes(2), "error: %s\n", err);
			}
			if(quit_flag)
				return;
		}
	}

	if(!interactive)
		return;

	stdin := bufio->fopen(sys->fildes(0), Bufio->OREAD);
	if(stdin == nil){
		sys->fprint(sys->fildes(2), "lisp: cannot open stdin\n");
		raise "fail:stdin";
	}

	sys->print("Inferno Lisp (Scheme-style in Limbo) — (exit) or Ctrl+D to quit\n");
	accum := "";
	depth := 0;
	for(;;){
		if(depth == 0)
			sys->print("lisp> ");
		else
			sys->print("...   ");
		line := stdin.gets('\n');
		if(line == nil){
			sys->print("\n");
			break;
		}
		if(len accum == 0)
			accum = line;
		else
			accum += line;

		depth = paren_depth(accum);
		if(depth > 0)
			continue;
		if(depth < 0){
			sys->print("error: unmatched ')'\n");
			accum = "";
			depth = 0;
			continue;
		}
		if(is_blank(accum)){
			accum = "";
			continue;
		}
		(v, err) := eval_string(accum, global_env);
		accum = "";
		if(quit_flag)
			break;
		if(err != nil)
			sys->print("error: %s\n", err);
		else if(v != nil)
			sys->print("=> %s\n", val_to_str(v, 1));
	}
}

# --- Environment ---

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

env_set(e: ref Env, name: string, v: ref Val): int
{
	for(cur := e; cur != nil; cur = cur.parent){
		for(b := cur.vars; b != nil; b = b.next){
			if(b.name == name){
				b.val = v;
				return 1;
			}
		}
	}
	return 0;
}

add_p(e: ref Env, name: string, id: int)
{
	env_define(e, name, ref Val.Prim(name, id));
}

init_env(): ref Env
{
	e := ref Env(nil, nil);
	env_define(e, "nil", v_nil);
	env_define(e, "true", v_true);
	env_define(e, "false", v_false);
	env_define(e, "pi", ref Val.Real(3.141592653589793));

	add_p(e, "+", PR_ADD);
	add_p(e, "-", PR_SUB);
	add_p(e, "*", PR_MUL);
	add_p(e, "/", PR_DIV);
	add_p(e, "mod", PR_MOD);
	add_p(e, "abs", PR_ABS);
	add_p(e, "min", PR_MIN);
	add_p(e, "max", PR_MAX);
	add_p(e, "sqrt", PR_SQRT);
	add_p(e, "sin", PR_SIN);
	add_p(e, "cos", PR_COS);

	add_p(e, "=", PR_NUMEQ);
	add_p(e, "<", PR_LT);
	add_p(e, ">", PR_GT);
	add_p(e, "<=", PR_LE);
	add_p(e, ">=", PR_GE);
	add_p(e, "eq?", PR_EQ);
	add_p(e, "equal?", PR_EQUAL);
	add_p(e, "not", PR_NOT);

	add_p(e, "cons", PR_CONS);
	add_p(e, "car", PR_CAR);
	add_p(e, "cdr", PR_CDR);
	add_p(e, "list", PR_LIST);
	add_p(e, "length", PR_LEN);
	add_p(e, "append", PR_APPEND);
	add_p(e, "reverse", PR_REV);
	add_p(e, "null?", PR_NULLP);
	add_p(e, "pair?", PR_PAIRP);
	add_p(e, "number?", PR_NUMP);
	add_p(e, "string?", PR_STRP);
	add_p(e, "symbol?", PR_SYMP);
	add_p(e, "procedure?", PR_PROCP);
	add_p(e, "boolean?", PR_BOOLP);

	add_p(e, "map", PR_MAP);
	add_p(e, "filter", PR_FILTER);
	add_p(e, "apply", PR_APPLY);

	add_p(e, "string-append", PR_STRAPP);
	add_p(e, "string-length", PR_STRLEN);
	add_p(e, "substring", PR_SUBSTR);
	add_p(e, "number->string", PR_NUM2STR);
	add_p(e, "string->number", PR_STR2NUM);
	add_p(e, "symbol->string", PR_SYM2STR);
	add_p(e, "string->symbol", PR_STR2SYM);

	add_p(e, "display", PR_DISP);
	add_p(e, "println", PR_PRINTLN);
	add_p(e, "newline", PR_NL);
	add_p(e, "load", PR_LOAD);
	add_p(e, "read-file", PR_READFILE);
	add_p(e, "write-file", PR_WRITEFILE);
	add_p(e, "time", PR_TIME);
	add_p(e, "sleep", PR_SLEEP);
	add_p(e, "exit", PR_EXIT);
	add_p(e, "quit", PR_EXIT);
	add_p(e, "env", PR_ENV);
	add_p(e, "ed", PR_ED);
	add_p(e, "sedit", PR_ED);
	add_p(e, "pp", PR_PP);

	# Standard library helpers written in Lisp itself!
	eval_string(
		"(define (cadr x) (car (cdr x)))" +
		"(define (caddr x) (car (cdr (cdr x))))" +
		"(define (caar x) (car (car x)))" +
		"(define (cddr x) (cdr (cdr x)))" +
		"(define (zero? x) (= x 0))" +
		"(define (even? n) (= (mod n 2) 0))" +
		"(define (odd? n) (not (even? n)))" +
		"(define (foldl f acc xs) (if (null? xs) acc (foldl f (f acc (car xs)) (cdr xs))))" +
		"(define (range a b) (if (>= a b) '() (cons a (range (+ a 1) b))))",
		e);
	return e;
}

# --- Reader (S-Expression Parser) ---

is_ws(c: int): int
{
	return c == ' ' || c == '\t' || c == '\n' || c == '\r';
}

is_delim(c: int): int
{
	return is_ws(c) || c == '(' || c == ')' || c == '"' || c == ';' || c == '\'';
}

is_blank(s: string): int
{
	for(i := 0; i < len s; i++){
		if(s[i] == ';'){
			while(i < len s && s[i] != '\n') i++;
			continue;
		}
		if(!is_ws(s[i]))
			return 0;
	}
	return 1;
}

paren_depth(s: string): int
{
	d := 0;
	in_str := 0;
	in_cmt := 0;
	for(i := 0; i < len s; i++){
		c := s[i];
		if(in_cmt){
			if(c == '\n') in_cmt = 0;
			continue;
		}
		if(in_str){
			if(c == '\\' && i + 1 < len s) i++;
			else if(c == '"') in_str = 0;
			continue;
		}
		if(c == ';'){ in_cmt = 1; continue; }
		if(c == '"'){ in_str = 1; continue; }
		if(c == '(') d++;
		else if(c == ')') d--;
	}
	return d;
}

skip_ws()
{
	n := len rsrc;
	while(rpos < n){
		c := rsrc[rpos];
		if(is_ws(c)){ rpos++; continue; }
		if(c == ';'){
			while(rpos < n && rsrc[rpos] != '\n') rpos++;
			continue;
		}
		break;
	}
}

read_expr(): (ref Val, int, string)
{
	skip_ws();
	if(rpos >= len rsrc)
		return (nil, 0, nil);

	c := rsrc[rpos];
	if(c == ')')
		return (nil, 0, "unexpected ')'");

	# Quote shorthand 'expr -> (quote expr)
	if(c == '\''){
		rpos++;
		(v, ok, err) := read_expr();
		if(err != nil) return (nil, 0, err);
		if(!ok) return (nil, 0, "unexpected EOF after quote");
		q := ref Val.Pair(ref Val.Sym("quote"), ref Val.Pair(v, v_nil));
		return (q, 1, nil);
	}

	# String literal
	if(c == '"'){
		rpos++;
		s := "";
		n := len rsrc;
		while(rpos < n && rsrc[rpos] != '"'){
			ch := rsrc[rpos++];
			if(ch == '\\' && rpos < n){
				esc := rsrc[rpos++];
				case esc {
				'n' => s[len s] = '\n';
				'r' => s[len s] = '\r';
				't' => s[len s] = '\t';
				'"' => s[len s] = '"';
				'\\' => s[len s] = '\\';
				* => s[len s] = esc;
				}
			} else
				s[len s] = ch;
		}
		if(rpos >= n)
			return (nil, 0, "unterminated string literal");
		rpos++;
		return (ref Val.Str(s), 1, nil);
	}

	# List / dotted pair
	if(c == '('){
		rpos++;
		return read_list();
	}

	# Atom (number, boolean, symbol)
	s := rpos;
	while(rpos < len rsrc && !is_delim(rsrc[rpos]))
		rpos++;
	tok := rsrc[s:rpos];
	if(tok == "#t") return (v_true, 1, nil);
	if(tok == "#f") return (v_false, 1, nil);
	(isint, iv) := try_int(tok);
	if(isint) return (ref Val.Int(iv), 1, nil);
	(isreal, rv) := try_real(tok);
	if(isreal) return (ref Val.Real(rv), 1, nil);
	return (ref Val.Sym(tok), 1, nil);
}

read_list(): (ref Val, int, string)
{
	skip_ws();
	if(rpos >= len rsrc)
		return (nil, 0, "unterminated list '('");
	if(rsrc[rpos] == ')'){
		rpos++;
		return (v_nil, 1, nil);
	}

	elems: list of ref Val;
	tail: ref Val = v_nil;
	for(;;){
		skip_ws();
		if(rpos >= len rsrc)
			return (nil, 0, "unterminated list '('");
		if(rsrc[rpos] == ')'){
			rpos++;
			break;
		}
		# Dotted pair check: ". expr )"
		if(rsrc[rpos] == '.' && (rpos + 1 >= len rsrc || is_delim(rsrc[rpos + 1]))){
			rpos++;
			(tv, ok, err) := read_expr();
			if(err != nil) return (nil, 0, err);
			if(!ok) return (nil, 0, "expected expression after '.'");
			tail = tv;
			skip_ws();
			if(rpos >= len rsrc || rsrc[rpos] != ')')
				return (nil, 0, "expected ')' after dotted tail");
			rpos++;
			break;
		}
		(v, ok, err) := read_expr();
		if(err != nil) return (nil, 0, err);
		if(!ok) return (nil, 0, "unterminated list '('");
		elems = v :: elems;
	}

	res := tail;
	for(; elems != nil; elems = tl elems)
		res = ref Val.Pair(hd elems, res);
	return (res, 1, nil);
}

try_int(s: string): (int, big)
{
	if(len s == 0) return (0, big 0);
	i := 0;
	neg := 0;
	if(s[0] == '-'){ neg = 1; i = 1; }
	else if(s[0] == '+'){ i = 1; }
	if(i >= len s) return (0, big 0);
	v := big 0;
	for(; i < len s; i++){
		if(s[i] < '0' || s[i] > '9') return (0, big 0);
		v = v * big 10 + big (s[i] - '0');
	}
	if(neg) v = -v;
	return (1, v);
}

try_real(s: string): (int, real)
{
	if(len s == 0) return (0, 0.0);
	i := 0;
	if(s[0] == '-' || s[0] == '+') i = 1;
	if(i >= len s) return (0, 0.0);
	dots := 0;
	digs := 0;
	for(; i < len s; i++){
		if(s[i] >= '0' && s[i] <= '9') digs++;
		else if(s[i] == '.' && dots == 0) dots++;
		else return (0, 0.0);
	}
	if(digs == 0 || dots == 0) return (0, 0.0);
	return (1, real s);
}

# --- Printer ---

is_nil_val(v: ref Val): int
{
	pick x := v {
	Nil => return 1;
	*   => return 0;
	}
}

is_truthy(v: ref Val): int
{
	pick x := v {
	Bool => return x.b;
	Nil  => return 0;
	*    => return 1;
	}
}

val_to_str(v: ref Val, quoted: int): string
{
	if(v == nil) return "()";
	pick x := v {
	Nil  => return "()";
	Bool =>
		if(x.b) return "#t";
		return "#f";
	Int  => return sys->sprint("%bd", x.i);
	Real => return sys->sprint("%g", x.r);
	Str  =>
		if(!quoted) return x.s;
		return "\"" + x.s + "\"";
	Sym  => return x.name;
	Prim => return "#<prim:" + x.name + ">";
	Closure =>
		if(x.ismacro) return "#<macro>";
		return "#<lambda>";
	Pair =>
		s := "(";
		cur: ref Val = v;
		first := 1;
	PrLoop:
		for(;;){
			pick p := cur {
			Pair =>
				if(!first) s += " ";
				s += val_to_str(p.car, quoted);
				first = 0;
				cur = p.cdr;
			Nil =>
				break PrLoop;
			* =>
				s += " . " + val_to_str(cur, quoted);
				break PrLoop;
			}
		}
		return s + ")";
	}
}

# --- Evaluator (with Tail-Call Optimization) ---

eval_string(src: string, e: ref Env): (ref Val, string)
{
	save_src := rsrc;
	save_pos := rpos;
	rsrc = src;
	rpos = 0;

	last: ref Val = nil;
	for(;;){
		(expr, ok, rerr) := read_expr();
		if(rerr != nil){
			rsrc = save_src; rpos = save_pos;
			return (nil, rerr);
		}
		if(!ok)
			break;
		(v, eerr) := eval(expr, e);
		if(eerr != nil){
			rsrc = save_src; rpos = save_pos;
			return (nil, eerr);
		}
		last = v;
		if(quit_flag)
			break;
	}
	rsrc = save_src;
	rpos = save_pos;
	return (last, nil);
}

load_lisp_file(path: string, e: ref Env): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return sys->sprint("cannot open %s: %r", path);
	buf := array[4096] of byte;
	src := "";
	while((n := sys->read(fd, buf, len buf)) > 0)
		src += string buf[0:n];
	(nil, err) := eval_string(src, e);
	return err;
}

list_to_arr(v: ref Val): (array of ref Val, string)
{
	ll: list of ref Val;
	cur := v;
ArrLoop:
	for(;;){
		pick p := cur {
		Nil  => break ArrLoop;
		Pair => ll = p.car :: ll; cur = p.cdr;
		*    => return (nil, "expected proper list");
		}
	}
	n := len ll;
	out := array[n] of ref Val;
	for(i := n - 1; i >= 0; i--){
		out[i] = hd ll;
		ll = tl ll;
	}
	return (out, nil);
}

bind_params(e: ref Env, params: ref Val, args: array of ref Val): string
{
	i := 0;
	cur := params;
	for(;;){
		pick p := cur {
		Nil =>
			if(i != len args)
				return sys->sprint("arity mismatch: expected %d arg(s), got %d", i, len args);
			return nil;
		Sym =>
			# Rest parameter collects remaining args as a list
			rest: ref Val = v_nil;
			for(j := len args - 1; j >= i; j--)
				rest = ref Val.Pair(args[j], rest);
			env_define(e, p.name, rest);
			return nil;
		Pair =>
			if(i >= len args)
				return sys->sprint("too few arguments (expected at least %d, got %d)", i + 1, len args);
			pick nm := p.car {
			Sym => env_define(e, nm.name, args[i++]);
			*   => return "parameter name must be a symbol";
			}
			cur = p.cdr;
		* =>
			return "invalid parameter list";
		}
	}
}

eval(expr: ref Val, e: ref Env): (ref Val, string)
{
	# Tail-call loop
	for(;;){
		if(expr == nil)
			return (v_nil, nil);
		pick x := expr {
		Sym =>
			(v, ok) := env_lookup(e, x.name);
			if(!ok)
				return (nil, "unbound symbol: " + x.name);
			return (v, nil);
		Pair =>
			# Check special forms when car is a symbol
			pick h := x.car {
			Sym =>
				case h.name {
				"quote" =>
					(args, err) := list_to_arr(x.cdr);
					if(err != nil || len args != 1)
						return (nil, "quote expects 1 argument");
					return (args[0], nil);

				"if" =>
					(args, err) := list_to_arr(x.cdr);
					if(err != nil || (len args != 2 && len args != 3))
						return (nil, "if expects 2 or 3 arguments");
					(cond, cerr) := eval(args[0], e);
					if(cerr != nil) return (nil, cerr);
					if(is_truthy(cond))
						expr = args[1];
					else if(len args == 3)
						expr = args[2];
					else
						return (v_nil, nil);
					continue;

				"cond" =>
					(clauses, err) := list_to_arr(x.cdr);
					if(err != nil) return (nil, err);
					matched := 0;
					for(i := 0; i < len clauses; i++){
						(cl, cerr) := list_to_arr(clauses[i]);
						if(cerr != nil || len cl < 2)
							return (nil, "cond clause must be (test expr ...)");
						is_else := 0;
						pick t := cl[0] {
						Sym => if(t.name == "else") is_else = 1;
						}
						take := is_else;
						if(!take){
							(tv, terr) := eval(cl[0], e);
							if(terr != nil) return (nil, terr);
							take = is_truthy(tv);
						}
						if(take){
							for(j := 1; j < len cl - 1; j++){
								(nil, berr) := eval(cl[j], e);
								if(berr != nil) return (nil, berr);
							}
							expr = cl[len cl - 1];
							matched = 1;
							break;
						}
					}
					if(matched) continue;
					return (v_nil, nil);

				"and" =>
					(args, err) := list_to_arr(x.cdr);
					if(err != nil) return (nil, err);
					if(len args == 0) return (v_true, nil);
					for(i := 0; i < len args - 1; i++){
						(v, verr) := eval(args[i], e);
						if(verr != nil) return (nil, verr);
						if(!is_truthy(v)) return (v, nil);
					}
					expr = args[len args - 1];
					continue;

				"or" =>
					(args, err) := list_to_arr(x.cdr);
					if(err != nil) return (nil, err);
					if(len args == 0) return (v_false, nil);
					for(i := 0; i < len args - 1; i++){
						(v, verr) := eval(args[i], e);
						if(verr != nil) return (nil, verr);
						if(is_truthy(v)) return (v, nil);
					}
					expr = args[len args - 1];
					continue;

				"begin" =>
					(args, err) := list_to_arr(x.cdr);
					if(err != nil) return (nil, err);
					if(len args == 0) return (v_nil, nil);
					for(i := 0; i < len args - 1; i++){
						(nil, verr) := eval(args[i], e);
						if(verr != nil) return (nil, verr);
					}
					expr = args[len args - 1];
					continue;

				"define" =>
					(args, err) := list_to_arr(x.cdr);
					if(err != nil || len args < 2)
						return (nil, "define expects (define name val) or (define (f args...) body...)");
					pick target := args[0] {
					Sym =>
						(v, verr) := eval(args[1], e);
						if(verr != nil) return (nil, verr);
						env_define(e, target.name, v);
						return (v, nil);
					Pair =>
						# Shorthand (define (f a b) body...)
						pick fnm := target.car {
						Sym =>
							body := make_begin(args[1:]);
							cl := ref Val.Closure(target.cdr, body, e, 0);
							env_define(e, fnm.name, cl);
							return (cl, nil);
						* => return (nil, "define: function name must be a symbol");
						}
					* =>
						return (nil, "define: invalid target");
					}

				"defun" =>
					(args, err) := list_to_arr(x.cdr);
					if(err != nil || len args < 3)
						return (nil, "defun expects (defun name (params...) body...)");
					pick fnm := args[0] {
					Sym =>
						body := make_begin(args[2:]);
						cl := ref Val.Closure(args[1], body, e, 0);
						env_define(e, fnm.name, cl);
						return (cl, nil);
					* => return (nil, "defun: function name must be a symbol");
					}

				"set!" =>
					(args, err) := list_to_arr(x.cdr);
					if(err != nil || len args != 2)
						return (nil, "set! expects 2 arguments");
					pick target := args[0] {
					Sym =>
						(v, verr) := eval(args[1], e);
						if(verr != nil) return (nil, verr);
						if(!env_set(e, target.name, v))
							return (nil, "set!: unbound symbol: " + target.name);
						return (v, nil);
					* => return (nil, "set!: target must be a symbol");
					}

				"lambda" or "fn" =>
					(args, err) := list_to_arr(x.cdr);
					if(err != nil || len args < 2)
						return (nil, "lambda expects (lambda (params...) body...)");
					return (ref Val.Closure(args[0], make_begin(args[1:]), e, 0), nil);

				"defmacro" =>
					(args, err) := list_to_arr(x.cdr);
					if(err != nil || len args < 3)
						return (nil, "defmacro expects (defmacro name (params...) body...)");
					pick nm := args[0] {
					Sym =>
						m := ref Val.Closure(args[1], make_begin(args[2:]), e, 1);
						env_define(e, nm.name, m);
						return (m, nil);
					* => return (nil, "defmacro: name must be a symbol");
					}

				"let" or "let*" =>
					(args, err) := list_to_arr(x.cdr);
					if(err != nil || len args < 2)
						return (nil, h.name + " expects (" + h.name + " ((var val)...) body...)");
					(binds, berr) := list_to_arr(args[0]);
					if(berr != nil) return (nil, h.name + ": bindings must be a list");
					ne := ref Env(nil, e);
					for(i := 0; i < len binds; i++){
						(bp, perr) := list_to_arr(binds[i]);
						if(perr != nil || len bp != 2)
							return (nil, h.name + ": each binding must be (var val)");
						pick bn := bp[0] {
						Sym =>
							ee := e;
							if(h.name == "let*") ee = ne;
							(bv, verr) := eval(bp[1], ee);
							if(verr != nil) return (nil, verr);
							env_define(ne, bn.name, bv);
						* => return (nil, h.name + ": binding name must be a symbol");
						}
					}
					for(i = 1; i < len args - 1; i++){
						(nil, verr) := eval(args[i], ne);
						if(verr != nil) return (nil, verr);
					}
					expr = args[len args - 1];
					e = ne;
					continue;
				}
			}

			# Procedure / Macro application
			(fnv, ferr) := eval(x.car, e);
			if(ferr != nil) return (nil, ferr);
			(raw_args, aerr) := list_to_arr(x.cdr);
			if(aerr != nil) return (nil, aerr);

			pick f := fnv {
			Closure =>
				if(f.ismacro){
					# Macro: pass unevaluated args, evaluate body to get expansion, then TCO-eval expansion in caller env
					me := ref Env(nil, f.env);
					berr := bind_params(me, f.params, raw_args);
					if(berr != nil) return (nil, berr);
					(exp, eerr) := eval(f.body, me);
					if(eerr != nil) return (nil, eerr);
					expr = exp;
					continue;
				}
				# Evaluate arguments
				ev := array[len raw_args] of ref Val;
				for(i := 0; i < len raw_args; i++){
					(av, verr) := eval(raw_args[i], e);
					if(verr != nil) return (nil, verr);
					ev[i] = av;
				}
				ne := ref Env(nil, f.env);
				berr := bind_params(ne, f.params, ev);
				if(berr != nil) return (nil, berr);
				# Proper tail call!
				expr = f.body;
				e = ne;
				continue;

			Prim =>
				ev := array[len raw_args] of ref Val;
				for(i := 0; i < len raw_args; i++){
					(av, verr) := eval(raw_args[i], e);
					if(verr != nil) return (nil, verr);
					ev[i] = av;
				}
				return apply_prim(f.id, ev, e);

			* =>
				return (nil, "not a procedure: " + val_to_str(fnv, 1));
			}
		* =>
			return (expr, nil);
		}
	}
}

make_begin(exprs: array of ref Val): ref Val
{
	if(len exprs == 1)
		return exprs[0];
	l: ref Val = v_nil;
	for(i := len exprs - 1; i >= 0; i--)
		l = ref Val.Pair(exprs[i], l);
	return ref Val.Pair(ref Val.Sym("begin"), l);
}

apply_fn(fnv: ref Val, args: array of ref Val, e: ref Env): (ref Val, string)
{
	pick f := fnv {
	Prim =>
		return apply_prim(f.id, args, e);
	Closure =>
		ne := ref Env(nil, f.env);
		berr := bind_params(ne, f.params, args);
		if(berr != nil) return (nil, berr);
		return eval(f.body, ne);
	* =>
		return (nil, "not a procedure: " + val_to_str(fnv, 1));
	}
}

# --- Primitives ---

as_num(v: ref Val): (int, int, big, real)
{
	# Returns (ok, is_real, big_val, real_val)
	pick x := v {
	Int  => return (1, 0, x.i, real x.i);
	Real => return (1, 1, big x.r, x.r);
	*    => return (0, 0, big 0, 0.0);
	}
}

vals_equal(a, b: ref Val): int
{
	if(a == b) return 1;
	pick x := a {
	Nil  => pick y := b { Nil  => return 1; * => return 0; }
	Bool => pick y := b { Bool => return x.b == y.b; * => return 0; }
	Int  => pick y := b { Int  => return x.i == y.i; Real => return real x.i == y.r; * => return 0; }
	Real => pick y := b { Real => return x.r == y.r; Int  => return x.r == real y.i; * => return 0; }
	Str  => pick y := b { Str  => return x.s == y.s; * => return 0; }
	Sym  => pick y := b { Sym  => return x.name == y.name; * => return 0; }
	Pair => pick y := b { Pair => return vals_equal(x.car, y.car) && vals_equal(x.cdr, y.cdr); * => return 0; }
	*    => return 0;
	}
}

apply_prim(id: int, args: array of ref Val, e: ref Env): (ref Val, string)
{
	n := len args;
	case id {
	PR_ADD =>
		isr := 0; bi := big 0; rf := 0.0;
		for(i := 0; i < n; i++){
			(ok, r, iv, rv) := as_num(args[i]);
			if(!ok) return (nil, "+ expects numbers");
			if(r){ isr = 1; rf += rv; }
			else { bi += iv; rf += rv; }
		}
		if(isr) return (ref Val.Real(rf), nil);
		return (ref Val.Int(bi), nil);

	PR_MUL =>
		isr := 0; bi := big 1; rf := 1.0;
		for(i := 0; i < n; i++){
			(ok, r, iv, rv) := as_num(args[i]);
			if(!ok) return (nil, "* expects numbers");
			if(r){ isr = 1; rf *= rv; }
			else { bi *= iv; rf *= rv; }
		}
		if(isr) return (ref Val.Real(rf), nil);
		return (ref Val.Int(bi), nil);

	PR_SUB =>
		if(n == 0) return (nil, "- expects at least 1 argument");
		(ok0, r0, bi, rf) := as_num(args[0]);
		if(!ok0) return (nil, "- expects numbers");
		if(n == 1){
			if(r0) return (ref Val.Real(-rf), nil);
			return (ref Val.Int(-bi), nil);
		}
		isr := r0;
		for(i := 1; i < n; i++){
			(ok, r, iv, rv) := as_num(args[i]);
			if(!ok) return (nil, "- expects numbers");
			if(r) isr = 1;
			bi -= iv; rf -= rv;
		}
		if(isr) return (ref Val.Real(rf), nil);
		return (ref Val.Int(bi), nil);

	PR_DIV =>
		if(n < 2) return (nil, "/ expects at least 2 arguments");
		(ok0, r0, bi, rf) := as_num(args[0]);
		if(!ok0) return (nil, "/ expects numbers");
		isr := r0;
		for(i := 1; i < n; i++){
			(ok, r, iv, rv) := as_num(args[i]);
			if(!ok) return (nil, "/ expects numbers");
			if(rv == 0.0) return (nil, "division by zero");
			if(r) isr = 1;
			if(!isr && bi % iv == big 0){ bi /= iv; rf /= rv; }
			else { isr = 1; rf /= rv; }
		}
		if(isr) return (ref Val.Real(rf), nil);
		return (ref Val.Int(bi), nil);

	PR_MOD =>
		if(n != 2) return (nil, "mod expects 2 arguments");
		(ok0, nil, a, nil) := as_num(args[0]);
		(ok1, nil, b, nil) := as_num(args[1]);
		if(!ok0 || !ok1) return (nil, "mod expects integers");
		if(b == big 0) return (nil, "division by zero");
		return (ref Val.Int(a % b), nil);

	PR_ABS =>
		if(n != 1) return (nil, "abs expects 1 argument");
		(ok, r, iv, rv) := as_num(args[0]);
		if(!ok) return (nil, "abs expects a number");
		if(r){ if(rv < 0.0) rv = -rv; return (ref Val.Real(rv), nil); }
		if(iv < big 0) iv = -iv;
		return (ref Val.Int(iv), nil);

	PR_MIN or PR_MAX =>
		if(n == 0) return (nil, "min/max expects at least 1 argument");
		best := args[0];
		(ok0, nil, nil, br) := as_num(best);
		if(!ok0) return (nil, "min/max expects numbers");
		for(i := 1; i < n; i++){
			(ok, nil, nil, rv) := as_num(args[i]);
			if(!ok) return (nil, "min/max expects numbers");
			if((id == PR_MIN && rv < br) || (id == PR_MAX && rv > br)){
				best = args[i]; br = rv;
			}
		}
		return (best, nil);

	PR_SQRT or PR_SIN or PR_COS =>
		if(n != 1) return (nil, "math fn expects 1 argument");
		(ok, nil, nil, rv) := as_num(args[0]);
		if(!ok) return (nil, "math fn expects a number");
		if(id == PR_SQRT) return (ref Val.Real(math->sqrt(rv)), nil);
		if(id == PR_SIN)  return (ref Val.Real(math->sin(rv)), nil);
		return (ref Val.Real(math->cos(rv)), nil);

	PR_NUMEQ or PR_LT or PR_GT or PR_LE or PR_GE =>
		if(n < 2) return (nil, "comparison expects at least 2 arguments");
		(ok0, nil, nil, prev) := as_num(args[0]);
		if(!ok0) return (nil, "comparison expects numbers");
		for(i := 1; i < n; i++){
			(ok, nil, nil, cur) := as_num(args[i]);
			if(!ok) return (nil, "comparison expects numbers");
			pass := 0;
			case id {
			PR_NUMEQ => pass = (prev == cur);
			PR_LT    => pass = (prev < cur);
			PR_GT    => pass = (prev > cur);
			PR_LE    => pass = (prev <= cur);
			PR_GE    => pass = (prev >= cur);
			}
			if(!pass) return (v_false, nil);
			prev = cur;
		}
		return (v_true, nil);

	PR_EQ or PR_EQUAL =>
		if(n != 2) return (nil, "eq?/equal? expects 2 arguments");
		if(vals_equal(args[0], args[1])) return (v_true, nil);
		return (v_false, nil);

	PR_NOT =>
		if(n != 1) return (nil, "not expects 1 argument");
		if(is_truthy(args[0])) return (v_false, nil);
		return (v_true, nil);

	PR_CONS =>
		if(n != 2) return (nil, "cons expects 2 arguments");
		return (ref Val.Pair(args[0], args[1]), nil);

	PR_CAR =>
		if(n != 1) return (nil, "car expects 1 argument");
		pick p := args[0] {
		Pair => return (p.car, nil);
		*    => return (nil, "car expects a pair");
		}

	PR_CDR =>
		if(n != 1) return (nil, "cdr expects 1 argument");
		pick p := args[0] {
		Pair => return (p.cdr, nil);
		*    => return (nil, "cdr expects a pair");
		}

	PR_LIST =>
		res: ref Val = v_nil;
		for(i := n - 1; i >= 0; i--)
			res = ref Val.Pair(args[i], res);
		return (res, nil);

	PR_LEN =>
		if(n != 1) return (nil, "length expects 1 argument");
		(arr, err) := list_to_arr(args[0]);
		if(err != nil) return (nil, err);
		return (ref Val.Int(big len arr), nil);

	PR_APPEND =>
		ll: list of ref Val;
		for(i := 0; i < n; i++){
			(arr, err) := list_to_arr(args[i]);
			if(err != nil) return (nil, "append expects lists");
			for(j := 0; j < len arr; j++)
				ll = arr[j] :: ll;
		}
		res: ref Val = v_nil;
		for(; ll != nil; ll = tl ll)
			res = ref Val.Pair(hd ll, res);
		return (res, nil);

	PR_REV =>
		if(n != 1) return (nil, "reverse expects 1 argument");
		(arr, err) := list_to_arr(args[0]);
		if(err != nil) return (nil, err);
		res: ref Val = v_nil;
		for(i := 0; i < len arr; i++)
			res = ref Val.Pair(arr[i], res);
		return (res, nil);

	PR_NULLP =>
		if(n != 1) return (nil, "null? expects 1 argument");
		if(is_nil_val(args[0])) return (v_true, nil);
		return (v_false, nil);
	PR_PAIRP =>
		if(n != 1) return (nil, "pair? expects 1 argument");
		pick x := args[0] { Pair => return (v_true, nil); * => return (v_false, nil); }
	PR_NUMP =>
		if(n != 1) return (nil, "number? expects 1 argument");
		pick x := args[0] { Int => return (v_true, nil); Real => return (v_true, nil); * => return (v_false, nil); }
	PR_STRP =>
		if(n != 1) return (nil, "string? expects 1 argument");
		pick x := args[0] { Str => return (v_true, nil); * => return (v_false, nil); }
	PR_SYMP =>
		if(n != 1) return (nil, "symbol? expects 1 argument");
		pick x := args[0] { Sym => return (v_true, nil); * => return (v_false, nil); }
	PR_PROCP =>
		if(n != 1) return (nil, "procedure? expects 1 argument");
		pick x := args[0] { Prim => return (v_true, nil); Closure => return (v_true, nil); * => return (v_false, nil); }
	PR_BOOLP =>
		if(n != 1) return (nil, "boolean? expects 1 argument");
		pick x := args[0] { Bool => return (v_true, nil); * => return (v_false, nil); }

	PR_MAP =>
		if(n != 2) return (nil, "map expects (map fn list)");
		(arr, err) := list_to_arr(args[1]);
		if(err != nil) return (nil, err);
		res_arr := array[len arr] of ref Val;
		for(i := 0; i < len arr; i++){
			(v, verr) := apply_fn(args[0], array[1] of { arr[i] }, e);
			if(verr != nil) return (nil, verr);
			res_arr[i] = v;
		}
		res: ref Val = v_nil;
		for(i = len res_arr - 1; i >= 0; i--)
			res = ref Val.Pair(res_arr[i], res);
		return (res, nil);

	PR_FILTER =>
		if(n != 2) return (nil, "filter expects (filter pred list)");
		(arr, err) := list_to_arr(args[1]);
		if(err != nil) return (nil, err);
		kept: list of ref Val;
		for(i := 0; i < len arr; i++){
			(v, verr) := apply_fn(args[0], array[1] of { arr[i] }, e);
			if(verr != nil) return (nil, verr);
			if(is_truthy(v))
				kept = arr[i] :: kept;
		}
		res: ref Val = v_nil;
		for(; kept != nil; kept = tl kept)
			res = ref Val.Pair(hd kept, res);
		return (res, nil);

	PR_APPLY =>
		if(n != 2) return (nil, "apply expects (apply fn arglist)");
		(arr, err) := list_to_arr(args[1]);
		if(err != nil) return (nil, err);
		return apply_fn(args[0], arr, e);

	PR_STRAPP =>
		out := "";
		for(i := 0; i < n; i++){
			pick s := args[i] {
			Str => out += s.s;
			*   => return (nil, "string-append expects strings");
			}
		}
		return (ref Val.Str(out), nil);

	PR_STRLEN =>
		if(n != 1) return (nil, "string-length expects 1 argument");
		pick s := args[0] {
		Str => return (ref Val.Int(big len s.s), nil);
		*   => return (nil, "string-length expects a string");
		}

	PR_SUBSTR =>
		if(n != 3) return (nil, "substring expects (substring s start end)");
		pick s := args[0] {
		Str =>
			(ok1, nil, a, nil) := as_num(args[1]);
			(ok2, nil, b, nil) := as_num(args[2]);
			if(!ok1 || !ok2) return (nil, "substring indices must be integers");
			ia := int a; ib := int b;
			if(ia < 0) ia = 0;
			if(ib > len s.s) ib = len s.s;
			if(ia > ib) ia = ib;
			return (ref Val.Str(s.s[ia:ib]), nil);
		* => return (nil, "substring expects a string");
		}

	PR_NUM2STR =>
		if(n != 1) return (nil, "number->string expects 1 argument");
		return (ref Val.Str(val_to_str(args[0], 0)), nil);

	PR_STR2NUM =>
		if(n != 1) return (nil, "string->number expects 1 argument");
		pick s := args[0] {
		Str =>
			(ok1, iv) := try_int(s.s);
			if(ok1) return (ref Val.Int(iv), nil);
			(ok2, rv) := try_real(s.s);
			if(ok2) return (ref Val.Real(rv), nil);
			return (v_false, nil);
		* => return (nil, "string->number expects a string");
		}

	PR_SYM2STR =>
		if(n != 1) return (nil, "symbol->string expects 1 argument");
		pick s := args[0] {
		Sym => return (ref Val.Str(s.name), nil);
		*   => return (nil, "symbol->string expects a symbol");
		}

	PR_STR2SYM =>
		if(n != 1) return (nil, "string->symbol expects 1 argument");
		pick s := args[0] {
		Str => return (ref Val.Sym(s.s), nil);
		*   => return (nil, "string->symbol expects a string");
		}

	PR_DISP =>
		for(i := 0; i < n; i++)
			sys->print("%s", val_to_str(args[i], 0));
		return (v_nil, nil);

	PR_PRINTLN =>
		for(i := 0; i < n; i++){
			if(i > 0) sys->print(" ");
			sys->print("%s", val_to_str(args[i], 0));
		}
		sys->print("\n");
		return (v_nil, nil);

	PR_NL =>
		sys->print("\n");
		return (v_nil, nil);

	PR_LOAD =>
		if(n != 1) return (nil, "load expects 1 filename");
		pick s := args[0] {
		Str =>
			err := load_lisp_file(s.s, e);
			if(err != nil) return (nil, err);
			return (v_true, nil);
		* => return (nil, "load expects a string path");
		}

	PR_READFILE =>
		if(n != 1) return (nil, "read-file expects 1 path");
		pick s := args[0] {
		Str =>
			fd := sys->open(s.s, Sys->OREAD);
			if(fd == nil) return (nil, sys->sprint("read-file %s: %r", s.s));
			buf := array[4096] of byte;
			out := "";
			while((r := sys->read(fd, buf, len buf)) > 0)
				out += string buf[0:r];
			return (ref Val.Str(out), nil);
		* => return (nil, "read-file expects a string path");
		}

	PR_WRITEFILE =>
		if(n != 2) return (nil, "write-file expects (write-file path content)");
		pick p := args[0] {
		Str =>
			fd := sys->create(p.s, Sys->OWRITE, 8r644);
			if(fd == nil) return (nil, sys->sprint("write-file %s: %r", p.s));
			b := array of byte val_to_str(args[1], 0);
			sys->write(fd, b, len b);
			return (v_true, nil);
		* => return (nil, "write-file expects a string path");
		}

	PR_TIME =>
		return (ref Val.Int(big sys->millisec()), nil);

	PR_SLEEP =>
		if(n != 1) return (nil, "sleep expects milliseconds");
		(ok, nil, ms, nil) := as_num(args[0]);
		if(!ok) return (nil, "sleep expects a number");
		if(ms > big 0) sys->sleep(int ms);
		return (v_nil, nil);

	PR_EXIT =>
		quit_flag = 1;
		return (v_nil, nil);

	PR_ENV =>
		col := 0;
		for(b := global_env.vars; b != nil; b = b.next){
			if(col + len b.name + 2 > 76){
				sys->print("\n");
				col = 0;
			}
			sys->print("%s ", b.name);
			col += len b.name + 1;
		}
		sys->print("\n");
		return (v_nil, nil);

	PR_PP =>
		if(n != 1) return (nil, "pp expects (pp 'name)");
		nm := "";
		pick s := args[0] {
		Sym => nm = s.name;
		Str => nm = s.s;
		* => return (nil, "pp expects a symbol name");
		}
		(v, ok) := env_lookup(global_env, nm);
		if(!ok) return (nil, "pp: unbound symbol: " + nm);
		src := def_to_src(nm, v);
		if(sedit == nil) sedit = load SEdit SEdit->PATH;
		if(sedit != nil) sys->print("%s\n", sedit->pretty_format(src));
		else sys->print("%s\n", src);
		return (v_nil, nil);

	PR_ED =>
		if(n > 1) return (nil, "ed expects (ed) or (ed 'name)");
		if(sedit == nil) sedit = load SEdit SEdit->PATH;
		if(sedit == nil) return (nil, sys->sprint("ed: cannot load %s: %r", SEdit->PATH));

		title := "";
		src := "";
		if(n == 1){
			pick s := args[0] {
			Sym => title = s.name;
			Str => title = s.s;
			* => return (nil, "ed expects a symbol name, e.g. (ed 'fact)");
			}
			(v, ok) := env_lookup(global_env, title);
			if(ok)
				src = def_to_src(title, v);
			else
				src = "(define (" + title + " x) x)";
		}
		defs := collect_user_defs();
		(saved, out, eerr) := sedit->edit(draw_ctxt, title, src, defs);
		if(eerr != nil)
			return (nil, eerr);
		if(!saved)
			return (v_nil, nil);
		(rv, rerr) := eval_string(out, global_env);
		if(rerr != nil)
			return (nil, "ed eval error: " + rerr);
		if(len title > 0)
			return (ref Val.Sym(title), nil);
		return (rv, nil);
	}
	return (nil, "unknown primitive");
}

body_to_str(body: ref Val): string
{
	if(body == nil) return "";
	pick p := body {
	Pair =>
		pick h := p.car {
		Sym =>
			if(h.name == "begin"){
				(arr, err) := list_to_arr(p.cdr);
				if(err == nil && len arr > 0){
					out := "";
					for(i := 0; i < len arr; i++){
						if(i > 0) out += " ";
						out += val_to_str(arr[i], 1);
					}
					return out;
				}
			}
		}
	}
	return val_to_str(body, 1);
}

def_to_src(name: string, v: ref Val): string
{
	if(v == nil) return "(define (" + name + " x) x)";
	pick c := v {
	Closure =>
		bstr := body_to_str(c.body);
		if(c.ismacro)
			return "(defmacro " + name + " " + val_to_str(c.params, 1) + " " + bstr + ")";
		# Format as (define (name params...) body...) when params is a proper list
		(parr, perr) := list_to_arr(c.params);
		if(perr == nil){
			hdr := "(" + name;
			for(i := 0; i < len parr; i++)
				hdr += " " + val_to_str(parr[i], 1);
			hdr += ")";
			return "(define " + hdr + " " + bstr + ")";
		}
		return "(define " + name + " (lambda " + val_to_str(c.params, 1) + " " + bstr + "))";
	* =>
		return "(define " + name + " " + val_to_str(v, 1) + ")";
	}
}

collect_user_defs(): array of ref SEdit->DefItem
{
	acc: list of ref SEdit->DefItem;
	for(b := global_env.vars; b != nil; b = b.next){
		if(b.val == nil) continue;
		pick v := b.val {
		Prim =>
			continue;
		Closure =>
			acc = ref SEdit->DefItem(b.name, def_to_src(b.name, b.val)) :: acc;
		* =>
			if(b.name != "nil" && b.name != "true" && b.name != "false" && b.name != "pi")
				acc = ref SEdit->DefItem(b.name, def_to_src(b.name, b.val)) :: acc;
		}
	}
	n := len acc;
	arr := array[n] of ref SEdit->DefItem;
	for(i := n - 1; i >= 0; i--){
		arr[i] = hd acc;
		acc = tl acc;
	}
	return arr;
}
