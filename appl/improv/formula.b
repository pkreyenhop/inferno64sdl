implement Formula;

include "sys.m";
	sys: Sys;
include "math.m";
	math: Math;
include "model.m";
	M: Model;
	Val, Cell, Sheet, NamedRange, CellOverride, Scenario, Book, CmpRow: import M;
	VEMPTY, VNUM, VSTR, VNA, VERR: import M;
include "formula.m";

Expr: adt {
	book: ref Book;
	sidx: int;
	src:  string;
	pos:  int;
};

Range: adt {
	ok:   int;
	sidx: int;
	r0:   int;
	c0:   int;
	r1:   int;
	c1:   int;
};

init(m: Model)
{
	sys = load Sys Sys->PATH;
	math = load Math Math->PATH;
	M = m;
}

eval_cell(b: ref Book, sidx, r, c: int): Val
{
	cell := M->getcell(b, sidx, r, c);
	if(cell == nil)
		return Val(VEMPTY, 0.0, "");
	if(cell.state == 2)
		return cell.val;
	if(cell.state == 1)
		return Val(VERR, 0.0, "#CYCLE");

	cell.state = 1;
	if(len cell.formula > 0){
		f := cell.formula;
		if(len f >= 4 && f[0:4] == "of:=")
			f = f[4:];
		else if(len f >= 1 && f[0] == '=')
			f = f[1:];
		e := ref Expr(b, sidx, f, 0);
		cell.val = parse_cmp(e);
	}else if(cell.vtype == "float" || cell.vtype == "percentage"){
		cell.val = Val(VNUM, cell.raw_num, "");
	}else if(len cell.raw_str > 0){
		cell.val = Val(VSTR, 0.0, cell.raw_str);
	}else{
		cell.val = Val(VEMPTY, 0.0, "");
	}
	cell.state = 2;
	cell.disp = M->format_cell(cell);
	return cell.val;
}

recalc(b: ref Book)
{
	if(b == nil || b.sheets == nil)
		return;
	for(si := 0; si < len b.sheets; si++){
		sh := b.sheets[si];
		for(r := 0; r < sh.nrows && r < len sh.rows; r++){
			row := sh.rows[r];
			if(row == nil) continue;
			for(c := 0; c < len row; c++){
				if(row[c] != nil)
					row[c].state = 0;
			}
		}
	}
	for(si = 0; si < len b.sheets; si++){
		sh := b.sheets[si];
		for(r := 0; r < sh.nrows && r < len sh.rows; r++){
			row := sh.rows[r];
			if(row == nil) continue;
			for(c := 0; c < len row; c++){
				if(row[c] != nil && row[c].state == 0)
					eval_cell(b, si, r, c);
			}
		}
	}
}

switch_scenario(b: ref Book, target: int): int
{
	if(!M->apply_scenario_raw(b, target))
		return 0;
	recalc(b);
	return 1;
}

delete_scenario(b: ref Book, idx: int): int
{
	if(!M->delete_scenario_raw(b, idx))
		return 0;
	recalc(b);
	return 1;
}

commit_cell_scen(b: ref Book, sidx, r, c: int, val: string, do_recalc: int)
{
	M->commit_cell_scen_raw(b, sidx, r, c, val);
	if(do_recalc)
		recalc(b);
}

revert_cell_to_base(b: ref Book, sidx, r, c, do_recalc: int): int
{
	ok := M->revert_cell_raw(b, sidx, r, c);
	if(ok && do_recalc)
		recalc(b);
	return ok;
}

build_compare_matrix(b: ref Book): array of ref CmpRow
{
	if(b == nil || b.scenarios == nil)
		return nil;
	nsc := len b.scenarios;
	orig := b.cur_scen;

	# 1. Unique overridden input cells across all scenarios
	in_cells: list of (int, int, int);
	for(k := 1; k < nsc; k++){
		sc := b.scenarios[k];
		if(sc == nil) continue;
		for(ol := sc.overrides; ol != nil; ol = tl ol){
			ov := hd ol;
			dup := 0;
			for(il := in_cells; il != nil; il = tl il){
				(si, rr, cc) := hd il;
				if(si == ov.sidx && rr == ov.r && cc == ov.c){ dup = 1; break; }
			}
			if(!dup)
				in_cells = (ov.sidx, ov.r, ov.c) :: in_cells;
		}
	}

	# 2. Key Outputs: Pinned cells + Quick Look Outputs (if present) + all Named Ranges
	out_cells: list of (int, int, int, string);
	for(pl := b.pinned; pl != nil; pl = tl pl){
		pv := hd pl;
		if(pv.sidx < 0 || pv.sidx >= len b.sheets) continue;
		out_cells = (pv.sidx, pv.r, pv.c, "★ " + M->cell_label_for(b, pv.sidx, pv.r, pv.c)) :: out_cells;
	}
	isi := M->findsheet(b, "Inputs and quick look outputs");
	if(isi >= 0){
		qrows := array[] of {4, 6, 8, 12, 14, 19, 21};
		for(i := 0; i < len qrows; i++){
			r := qrows[i];
			lbl := M->format_cell(M->getcell(b, isi, r, 1));
			if(len lbl == 0) continue;
			v2 := M->getcell(b, isi, r, 4);
			if(v2 != nil && len v2.disp > 0){
				out_cells = (isi, r, 2, lbl + " (P1)") :: out_cells;
				out_cells = (isi, r, 4, lbl + " (P2)") :: out_cells;
			}else{
				out_cells = (isi, r, 2, lbl) :: out_cells;
			}
		}
	}
	for(nl := b.names; nl != nil; nl = tl nl){
		nr := hd nl;
		if(nr.sheetidx < 0 || nr.sheetidx >= len b.sheets) continue;
		dup := 0;
		for(ol := out_cells; ol != nil; ol = tl ol){
			(si, rr, cc, nil) := hd ol;
			if(si == nr.sheetidx && rr == nr.row && cc == nr.col){ dup = 1; break; }
		}
		if(!dup)
			out_cells = (nr.sheetidx, nr.row, nr.col, nr.name) :: out_cells;
	}

	rows: list of ref CmpRow;
	if(in_cells != nil){
		rows = ref CmpRow(1, 1, -1, 0, 0, 0, "INPUTS (SCENARIO OVERRIDES)", nil, nil, nil) :: rows;
		rev_in: list of (int, int, int);
		for(il := in_cells; il != nil; il = tl il) rev_in = hd il :: rev_in;
		for(il = rev_in; il != nil; il = tl il){
			(si, rr, cc) := hd il;
			rows = ref CmpRow(0, 1, si, rr, cc, 0, M->cell_label_for(b, si, rr, cc),
				array[nsc] of string, array[nsc] of real, array[nsc] of int) :: rows;
		}
	}
	if(out_cells != nil){
		rows = ref CmpRow(1, 0, -1, 0, 0, 0, "KEY OUTPUTS, PINNED & NAMED RANGES", nil, nil, nil) :: rows;
		rev_out: list of (int, int, int, string);
		for(ol := out_cells; ol != nil; ol = tl ol) rev_out = hd ol :: rev_out;
		for(ol = rev_out; ol != nil; ol = tl ol){
			(si, rr, cc, lbl) := hd ol;
			rows = ref CmpRow(0, 0, si, rr, cc, 0, lbl,
				array[nsc] of string, array[nsc] of real, array[nsc] of int) :: rows;
		}
	}

	cnt := len rows;
	arr := array[cnt] of ref CmpRow;
	for(i := cnt - 1; i >= 0; i--){
		arr[i] = hd rows;
		rows = tl rows;
	}

	# Evaluate every scenario in one pass and capture formatted & numeric values
	for(k = 0; k < nsc; k++){
		switch_scenario(b, k);
		for(i = 0; i < cnt; i++){
			cr := arr[i];
			if(cr.is_hdr) continue;
			cl := M->getcell(b, cr.sidx, cr.r, cr.c);
			if(cl != nil){
				cr.vals[k] = cl.disp;
				if(cl.vtype == "percentage") cr.is_pct = 1;
				if(cl.val.kind == VNUM){
					cr.nums[k] = cl.val.num;
					cr.has_num[k] = 1;
				}
			}else{
				cr.vals[k] = "";
			}
		}
	}
	switch_scenario(b, orig);
	return arr;
}

# ---------------------------------------------------------------------------
# Recursive-descent OpenFormula / Excel expression parser
# ---------------------------------------------------------------------------

skipws(e: ref Expr)
{
	while(e.pos < len e.src){
		ch := e.src[e.pos];
		if(ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r')
			e.pos++;
		else
			break;
	}
}

is_err(v: Val): int
{
	return v.kind == VNA || v.kind == VERR;
}

chk_num(x: real): Val
{
	if(math->isnan(x))
		return Val(VERR, 0.0, "#NUM!");
	if(!math->finite(x))
		return Val(VERR, 0.0, "#DIV/0!");
	return Val(VNUM, x, "");
}

to_num(v: Val): (real, Val)
{
	if(v.kind == VNUM) return (v.num, Val(VNUM, v.num, ""));
	if(v.kind == VEMPTY) return (0.0, Val(VNUM, 0.0, ""));
	if(is_err(v)) return (0.0, v);
	if(v.kind == VSTR){
		(ok, num) := M->parse_numeric_str(v.s);
		if(ok) return (num, Val(VNUM, num, ""));
		return (0.0, Val(VERR, 0.0, "#VALUE!"));
	}
	return (0.0, Val(VERR, 0.0, "#VALUE!"));
}

valnum(v: Val): real
{
	if(v.kind == VNUM) return v.num;
	if(v.kind == VSTR){
		(ok, num) := M->parse_numeric_str(v.s);
		if(ok) return num;
	}
	return 0.0;
}

valtruthy(v: Val): int
{
	if(v.kind == VNUM) return v.num != 0.0;
	if(v.kind == VSTR) return len v.s > 0;
	return 0;
}

parse_a1_or_range(sidx: int, tok: string): Range
{
	colon := -1;
	for(i := 0; i < len tok; i++)
		if(tok[i] == ':'){ colon = i; break; }
	if(colon >= 0){
		(r0, c0, ok0) := M->parse_a1(tok[0:colon]);
		(r1, c1, ok1) := M->parse_a1(tok[colon+1:]);
		if(ok0 && ok1){
			if(r0 > r1){ t := r0; r0 = r1; r1 = t; }
			if(c0 > c1){ t := c0; c0 = c1; c1 = t; }
			return Range(1, sidx, r0, c0, r1, c1);
		}
		return Range(0, 0, 0, 0, 0, 0);
	}
	(r0, c0, ok0) := M->parse_a1(tok);
	if(ok0)
		return Range(1, sidx, r0, c0, r0, c0);
	return Range(0, 0, 0, 0, 0, 0);
}

try_parse_range(e: ref Expr): Range
{
	skipws(e);
	save := e.pos;
	if(e.pos < len e.src && e.src[e.pos] == '['){
		e.pos++;
		start := e.pos;
		while(e.pos < len e.src && e.src[e.pos] != ']')
			e.pos++;
		if(e.pos >= len e.src){
			e.pos = save;
			return Range(0, 0, 0, 0, 0, 0);
		}
		inside := e.src[start:e.pos];
		e.pos++;
		colon := -1;
		inquote := 0;
		for(i := 0; i < len inside; i++){
			if(inside[i] == '\'') inquote = !inquote;
			else if(inside[i] == ':' && !inquote){ colon = i; break; }
		}
		if(colon >= 0){
			(s0, r0, c0, ok0) := M->parse_odf_addr(e.book, e.sidx, inside[0:colon]);
			(nil, r1, c1, ok1) := M->parse_odf_addr(e.book, s0, inside[colon+1:]);
			if(ok0 && ok1){
				if(r0 > r1){ t := r0; r0 = r1; r1 = t; }
				if(c0 > c1){ t := c0; c0 = c1; c1 = t; }
				return Range(1, s0, r0, c0, r1, c1);
			}
		}else{
			(s0, r0, c0, ok0) := M->parse_odf_addr(e.book, e.sidx, inside);
			if(ok0)
				return Range(1, s0, r0, c0, r0, c0);
		}
		e.pos = save;
		return Range(0, 0, 0, 0, 0, 0);
	}
	# Quoted Excel-style sheet reference: 'Sheet Name'!A1 or 'Sheet Name'!A1:B2
	if(e.pos < len e.src && e.src[e.pos] == '\''){
		e.pos++;
		sname := "";
		closed := 0;
		while(e.pos < len e.src){
			if(e.src[e.pos] == '\''){
				if(e.pos + 1 < len e.src && e.src[e.pos + 1] == '\''){
					sname[len sname] = '\'';
					e.pos += 2;
				}else{
					e.pos++;
					closed = 1;
					break;
				}
			}else{
				sname[len sname] = e.src[e.pos++];
			}
		}
		if(closed && e.pos < len e.src && e.src[e.pos] == '!'){
			e.pos++;
			si := M->findsheet(e.book, sname);
			if(si >= 0){
				astart := e.pos;
				while(e.pos < len e.src){
					ch := e.src[e.pos];
					if((ch >= 'A' && ch <= 'Z') || (ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9') || ch == '$' || ch == ':')
						e.pos++;
					else
						break;
				}
				rng := parse_a1_or_range(si, e.src[astart:e.pos]);
				if(rng.ok) return rng;
			}
		}
		e.pos = save;
		return Range(0, 0, 0, 0, 0, 0);
	}
	start := e.pos;
	while(e.pos < len e.src){
		ch := e.src[e.pos];
		if((ch >= 'A' && ch <= 'Z') || (ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9') || ch == '_' || ch == '$' || ch == ':')
			e.pos++;
		else
			break;
	}
	tok := e.src[start:e.pos];
	if(len tok > 0){
		# Unquoted Excel-style cross-sheet reference: Sheet2!A1 or Sheet2!A1:B2
		if(e.pos < len e.src && e.src[e.pos] == '!'){
			e.pos++;
			si := M->findsheet(e.book, tok);
			if(si >= 0){
				astart := e.pos;
				while(e.pos < len e.src){
					ch := e.src[e.pos];
					if((ch >= 'A' && ch <= 'Z') || (ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9') || ch == '$' || ch == ':')
						e.pos++;
					else
						break;
				}
				rng := parse_a1_or_range(si, e.src[astart:e.pos]);
				if(rng.ok) return rng;
			}
			e.pos = save;
			return Range(0, 0, 0, 0, 0, 0);
		}
		colon := -1;
		for(i := 0; i < len tok; i++)
			if(tok[i] == ':'){ colon = i; break; }
		if(colon >= 0){
			rng := parse_a1_or_range(e.sidx, tok);
			if(rng.ok) return rng;
		}else{
			# NamedRange (single-cell or multi-cell)
			li := M->tolower(tok);
			for(nl := e.book.names; nl != nil; nl = tl nl){
				nr := hd nl;
				if(M->tolower(nr.name) == li && nr.sheetidx >= 0){
					r0 := nr.row; c0 := nr.col;
					r1 := nr.row2; c1 := nr.col2;
					if(r1 < r0) r1 = r0;
					if(c1 < c0) c1 = c0;
					return Range(1, nr.sheetidx, r0, c0, r1, c1);
				}
			}
		}
	}
	e.pos = save;
	return Range(0, 0, 0, 0, 0, 0);
}

cmp_vals(a, b: Val, op: string): int
{
	if(a.kind == VSTR || b.kind == VSTR){
		sa := a.s; sb := b.s;
		if(a.kind == VNUM) sa = string a.num;
		if(b.kind == VNUM) sb = string b.num;
		case op {
		"="  => return sa == sb;
		"<>" => return sa != sb;
		"<"  => return sa < sb;
		"<=" => return sa <= sb;
		">"  => return sa > sb;
		">=" => return sa >= sb;
		}
		return 0;
	}
	na := valnum(a);
	nb := valnum(b);
	case op {
	"="  => return na == nb;
	"<>" => return na != nb;
	"<"  => return na < nb;
	"<=" => return na <= nb;
	">"  => return na > nb;
	">=" => return na >= nb;
	}
	return 0;
}

parse_cmp(e: ref Expr): Val
{
	v := parse_add(e);
	if(v.kind == VNA || v.kind == VERR)
		return v;
	for(;;){
		skipws(e);
		if(e.pos >= len e.src) break;
		op := "";
		if(e.pos + 1 < len e.src){
			two := e.src[e.pos:e.pos+2];
			if(two == "<=" || two == ">=" || two == "<>"){
				op = two;
				e.pos += 2;
			}
		}
		if(op == ""){
			ch := e.src[e.pos];
			if(ch == '<' || ch == '>' || ch == '='){
				op[0] = ch;
				e.pos++;
			}
		}
		if(op == "") break;
		r := parse_add(e);
		if(r.kind == VNA || r.kind == VERR) return r;
		if(cmp_vals(v, r, op)) v = Val(VNUM, 1.0, "");
		else v = Val(VNUM, 0.0, "");
	}
	return v;
}

parse_add(e: ref Expr): Val
{
	v := parse_mul(e);
	if(is_err(v)) return v;
	for(;;){
		skipws(e);
		if(e.pos >= len e.src) break;
		ch := e.src[e.pos];
		if(ch != '+' && ch != '-') break;
		e.pos++;
		r := parse_mul(e);
		if(is_err(r)) return r;
		(nv, ev) := to_num(v);
		if(is_err(ev)) return ev;
		(nr, er) := to_num(r);
		if(is_err(er)) return er;
		if(ch == '+') v = chk_num(nv + nr);
		else v = chk_num(nv - nr);
		if(is_err(v)) return v;
	}
	return v;
}

parse_mul(e: ref Expr): Val
{
	v := parse_pow(e);
	if(is_err(v)) return v;
	for(;;){
		skipws(e);
		if(e.pos >= len e.src) break;
		ch := e.src[e.pos];
		if(ch != '*' && ch != '/') break;
		e.pos++;
		r := parse_pow(e);
		if(is_err(r)) return r;
		(nv, ev) := to_num(v);
		if(is_err(ev)) return ev;
		(nr, er) := to_num(r);
		if(is_err(er)) return er;
		if(ch == '*') v = chk_num(nv * nr);
		else{
			if(nr == 0.0) return Val(VERR, 0.0, "#DIV/0!");
			v = chk_num(nv / nr);
		}
		if(is_err(v)) return v;
	}
	return v;
}

parse_pow(e: ref Expr): Val
{
	v := parse_unary(e);
	if(is_err(v)) return v;
	skipws(e);
	if(e.pos < len e.src && e.src[e.pos] == '^'){
		e.pos++;
		r := parse_pow(e);
		if(is_err(r)) return r;
		(nv, ev) := to_num(v);
		if(is_err(ev)) return ev;
		(nr, er) := to_num(r);
		if(is_err(er)) return er;
		if(nv == 0.0 && nr < 0.0) return Val(VERR, 0.0, "#DIV/0!");
		if(nv < 0.0 && nr != math->rint(nr)) return Val(VERR, 0.0, "#NUM!");
		return chk_num(math->pow(nv, nr));
	}
	return v;
}

parse_unary(e: ref Expr): Val
{
	skipws(e);
	if(e.pos < len e.src){
		if(e.src[e.pos] == '+'){
			e.pos++;
			return parse_unary(e);
		}
		if(e.src[e.pos] == '-'){
			e.pos++;
			v := parse_unary(e);
			if(is_err(v)) return v;
			(nv, ev) := to_num(v);
			if(is_err(ev)) return ev;
			return chk_num(-nv);
		}
	}
	return parse_primary(e);
}

skip_arg(e: ref Expr)
{
	depth := 0;
	inquote := 0;
	while(e.pos < len e.src){
		ch := e.src[e.pos];
		if(ch == '"') inquote = !inquote;
		else if(!inquote){
			if(ch == '(') depth++;
			else if(ch == ')'){
				if(depth == 0) return;
				depth--;
			}else if((ch == ';' || ch == ',') && depth == 0)
				return;
		}
		e.pos++;
	}
}

consume_sep(e: ref Expr): int
{
	skipws(e);
	if(e.pos < len e.src && (e.src[e.pos] == ';' || e.src[e.pos] == ',')){
		e.pos++;
		return 1;
	}
	return 0;
}

consume_rparen(e: ref Expr)
{
	skipws(e);
	if(e.pos < len e.src && e.src[e.pos] == ')')
		e.pos++;
}

parse_primary(e: ref Expr): Val
{
	skipws(e);
	if(e.pos >= len e.src)
		return Val(VEMPTY, 0.0, "");
	ch := e.src[e.pos];

	if(ch == '('){
		e.pos++;
		v := parse_cmp(e);
		consume_rparen(e);
		return v;
	}
	if(ch == '"'){
		e.pos++;
		s := "";
		while(e.pos < len e.src){
			if(e.src[e.pos] == '"'){
				if(e.pos + 1 < len e.src && e.src[e.pos+1] == '"'){
					s[len s] = '"';
					e.pos += 2;
				}else{
					e.pos++;
					break;
				}
			}else{
				s[len s] = e.src[e.pos++];
			}
		}
		return Val(VSTR, 0.0, s);
	}
	if((ch >= '0' && ch <= '9') || ch == '.'){
		start := e.pos;
		while(e.pos < len e.src && ((e.src[e.pos] >= '0' && e.src[e.pos] <= '9') || e.src[e.pos] == '.'))
			e.pos++;
		if(e.pos < len e.src && (e.src[e.pos] == 'e' || e.src[e.pos] == 'E')){
			e.pos++;
			if(e.pos < len e.src && (e.src[e.pos] == '+' || e.src[e.pos] == '-'))
				e.pos++;
			while(e.pos < len e.src && e.src[e.pos] >= '0' && e.src[e.pos] <= '9')
				e.pos++;
		}
		num := real e.src[start:e.pos];
		if(e.pos < len e.src && e.src[e.pos] == '%'){
			e.pos++;
			num /= 100.0;
		}
		return Val(VNUM, num, "");
	}
	if(ch == '[' || ch == '\''){
		rng := try_parse_range(e);
		if(rng.ok)
			return eval_cell(e.book, rng.sidx, rng.r0, rng.c0);
		return Val(VERR, 0.0, "#REF!");
	}
	if((ch >= 'A' && ch <= 'Z') || (ch >= 'a' && ch <= 'z') || ch == '_' || ch == '$'){
		start := e.pos;
		while(e.pos < len e.src){
			c := e.src[e.pos];
			if((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_' || c == '$' || c == '.')
				e.pos++;
			else
				break;
		}
		ident := e.src[start:e.pos];
		if(e.pos < len e.src && e.src[e.pos] == '!'){
			e.pos++;
			si := M->findsheet(e.book, ident);
			if(si < 0) return Val(VERR, 0.0, "#REF!");
			astart := e.pos;
			while(e.pos < len e.src){
				c := e.src[e.pos];
				if((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '$')
					e.pos++;
				else
					break;
			}
			(r, col, ok) := M->parse_a1(e.src[astart:e.pos]);
			if(ok) return eval_cell(e.book, si, r, col);
			return Val(VERR, 0.0, "#REF!");
		}
		skipws(e);
		if(e.pos < len e.src && e.src[e.pos] == '('){
			e.pos++;
			return eval_func(e, M->tolower(ident));
		}
		li := M->tolower(ident);
		for(nl := e.book.names; nl != nil; nl = tl nl){
			nr := hd nl;
			if(M->tolower(nr.name) == li && nr.sheetidx >= 0)
				return eval_cell(e.book, nr.sheetidx, nr.row, nr.col);
		}
		(r, col, ok) := M->parse_a1(ident);
		if(ok)
			return eval_cell(e.book, e.sidx, r, col);
		if(li == "true") return Val(VNUM, 1.0, "");
		if(li == "false") return Val(VNUM, 0.0, "");
		return Val(VERR, 0.0, "#NAME?");
	}
	return Val(VERR, 0.0, "#ERR!");
}

finish_func_args(e: ref Expr)
{
	while(consume_sep(e))
		skip_arg(e);
	consume_rparen(e);
}

match_criteria(v, crit: Val): int
{
	if(crit.kind == VSTR){
		s := M->trim(crit.s);
		op := "";
		rhs_s := s;
		if(len s >= 2 && (s[0:2] == "<=" || s[0:2] == ">=" || s[0:2] == "<>")){
			op = s[0:2];
			rhs_s = M->trim(s[2:]);
		}else if(len s >= 1 && (s[0] == '<' || s[0] == '>' || s[0] == '=')){
			op = s[0:1];
			rhs_s = M->trim(s[1:]);
		}
		if(op != ""){
			(nok, rnum) := M->parse_numeric_str(rhs_s);
			rhs: Val;
			if(nok) rhs = Val(VNUM, rnum, "");
			else rhs = Val(VSTR, 0.0, rhs_s);
			if(v.kind == VEMPTY) return 0;
			if(nok && v.kind != VNUM) return 0;
			return cmp_vals(v, rhs, op);
		}
		if(v.kind == VSTR)
			return M->tolower(v.s) == M->tolower(s);
		(nok, rnum) := M->parse_numeric_str(s);
		if(nok && v.kind == VNUM)
			return v.num == rnum;
		return 0;
	}
	if(v.kind == VEMPTY) return 0;
	return cmp_vals(v, crit, "=");
}

solve_irr(cfs: array of real, guess: real): Val
{
	n := len cfs;
	if(n < 2) return Val(VERR, 0.0, "#NUM!");
	has_pos := 0; has_neg := 0;
	for(i := 0; i < n; i++){
		if(cfs[i] > 0.0) has_pos = 1;
		if(cfs[i] < 0.0) has_neg = 1;
	}
	if(!has_pos || !has_neg)
		return Val(VERR, 0.0, "#NUM!");
	r := guess;
	if(r <= -0.999999) r = 0.1;
	for(it := 0; it < 100; it++){
		f := 0.0;
		df := 0.0;
		denom := 1.0;
		base := 1.0 + r;
		if(base <= 1e-9) break;
		for(i = 0; i < n; i++){
			if(i > 0) denom *= base;
			f += cfs[i] / denom;
			if(i > 0) df -= real i * cfs[i] / (denom * base);
		}
		if(math->fabs(f) < 1e-9)
			return chk_num(r);
		if(math->fabs(df) < 1e-14) break;
		nr := r - f / df;
		if(math->fabs(nr - r) < 1e-9)
			return chk_num(nr);
		if(nr <= -0.999999) nr = (r - 0.999999) * 0.5;
		r = nr;
	}
	# Bisection fallback on [-0.99, 10.0]
	lo := -0.99; hi := 10.0;
	flo := 0.0;
	dlo := 1.0;
	for(i = 0; i < n; i++){
		if(i > 0) dlo *= (1.0 + lo);
		flo += cfs[i] / dlo;
	}
	for(it = 0; it < 100; it++){
		mid := 0.5 * (lo + hi);
		fm := 0.0;
		dm := 1.0;
		for(i = 0; i < n; i++){
			if(i > 0) dm *= (1.0 + mid);
			fm += cfs[i] / dm;
		}
		if(math->fabs(fm) < 1e-8 || (hi - lo) < 1e-9)
			return chk_num(mid);
		if((flo > 0.0 && fm > 0.0) || (flo < 0.0 && fm < 0.0)){
			lo = mid; flo = fm;
		}else{
			hi = mid;
		}
	}
	return Val(VERR, 0.0, "#NUM!");
}

tvm_eval(nper, pmt, pv, fv, typ, r: real): real
{
	if(math->fabs(r) < 1e-12)
		return pv + pmt * nper + fv;
	pf := math->pow(1.0 + r, nper);
	return pv * pf + pmt * (1.0 + r * typ) * (pf - 1.0) / r + fv;
}

solve_rate(nper, pmt, pv, fv, typ, guess: real): Val
{
	if(nper <= 0.0) return Val(VERR, 0.0, "#NUM!");
	r := guess;
	if(r <= -0.999999) r = 0.1;
	for(it := 0; it < 100; it++){
		f := tvm_eval(nper, pmt, pv, fv, typ, r);
		if(math->fabs(f) < 1e-9)
			return chk_num(r);
		eps := 1e-6;
		if(math->fabs(r) > 1.0) eps = 1e-6 * math->fabs(r);
		f2 := tvm_eval(nper, pmt, pv, fv, typ, r + eps);
		df := (f2 - f) / eps;
		if(math->fabs(df) < 1e-14) break;
		nr := r - f / df;
		if(math->fabs(nr - r) < 1e-9)
			return chk_num(nr);
		if(nr <= -0.999999) nr = (r - 0.999999) * 0.5;
		r = nr;
	}
	return Val(VERR, 0.0, "#NUM!");
}

eval_func(e: ref Expr, fnname: string): Val
{
	case fnname {
	"true" =>
		consume_rparen(e);
		return Val(VNUM, 1.0, "");
	"false" =>
		consume_rparen(e);
		return Val(VNUM, 0.0, "");
	"sum" =>
		total := 0.0;
		skipws(e);
		if(e.pos < len e.src && e.src[e.pos] != ')'){
			for(;;){
				save := e.pos;
				rng := try_parse_range(e);
				skipws(e);
				if(rng.ok && (e.pos >= len e.src || e.src[e.pos] == ';' || e.src[e.pos] == ',' || e.src[e.pos] == ')')){
					for(r := rng.r0; r <= rng.r1; r++)
						for(c := rng.c0; c <= rng.c1; c++){
							v := eval_cell(e.book, rng.sidx, r, c);
							if(is_err(v)){ finish_func_args(e); return v; }
							if(v.kind == VNUM) total += v.num;
						}
				}else{
					e.pos = save;
					v := parse_cmp(e);
					if(is_err(v)){ finish_func_args(e); return v; }
					if(v.kind == VNUM) total += v.num;
					else if(v.kind == VSTR){
						(nv, ev) := to_num(v);
						if(is_err(ev)){ finish_func_args(e); return ev; }
						total += nv;
					}
				}
				if(!consume_sep(e)) break;
			}
		}
		consume_rparen(e);
		return chk_num(total);
	"max" =>
		has := 0;
		best := 0.0;
		skipws(e);
		if(e.pos < len e.src && e.src[e.pos] != ')'){
			for(;;){
				save := e.pos;
				rng := try_parse_range(e);
				skipws(e);
				if(rng.ok && (e.pos >= len e.src || e.src[e.pos] == ';' || e.src[e.pos] == ',' || e.src[e.pos] == ')')){
					for(r := rng.r0; r <= rng.r1; r++)
						for(c := rng.c0; c <= rng.c1; c++){
							v := eval_cell(e.book, rng.sidx, r, c);
							if(is_err(v)){ finish_func_args(e); return v; }
							if(v.kind == VNUM && (!has || v.num > best)){ best = v.num; has = 1; }
						}
				}else{
					e.pos = save;
					v := parse_cmp(e);
					if(is_err(v)){ finish_func_args(e); return v; }
					if(v.kind == VNUM && (!has || v.num > best)){ best = v.num; has = 1; }
				}
				if(!consume_sep(e)) break;
			}
		}
		consume_rparen(e);
		return Val(VNUM, best, "");
	"min" =>
		has := 0;
		best := 0.0;
		skipws(e);
		if(e.pos < len e.src && e.src[e.pos] != ')'){
			for(;;){
				save := e.pos;
				rng := try_parse_range(e);
				skipws(e);
				if(rng.ok && (e.pos >= len e.src || e.src[e.pos] == ';' || e.src[e.pos] == ',' || e.src[e.pos] == ')')){
					for(r := rng.r0; r <= rng.r1; r++)
						for(c := rng.c0; c <= rng.c1; c++){
							v := eval_cell(e.book, rng.sidx, r, c);
							if(is_err(v)){ finish_func_args(e); return v; }
							if(v.kind == VNUM && (!has || v.num < best)){ best = v.num; has = 1; }
						}
				}else{
					e.pos = save;
					v := parse_cmp(e);
					if(is_err(v)){ finish_func_args(e); return v; }
					if(v.kind == VNUM && (!has || v.num < best)){ best = v.num; has = 1; }
				}
				if(!consume_sep(e)) break;
			}
		}
		consume_rparen(e);
		return Val(VNUM, best, "");
	"average" or "avg" =>
		tot := 0.0;
		cnt := 0;
		skipws(e);
		if(e.pos < len e.src && e.src[e.pos] != ')'){
			for(;;){
				save := e.pos;
				rng := try_parse_range(e);
				skipws(e);
				if(rng.ok && (e.pos >= len e.src || e.src[e.pos] == ';' || e.src[e.pos] == ',' || e.src[e.pos] == ')')){
					for(r := rng.r0; r <= rng.r1; r++)
						for(c := rng.c0; c <= rng.c1; c++){
							v := eval_cell(e.book, rng.sidx, r, c);
							if(is_err(v)){ finish_func_args(e); return v; }
							if(v.kind == VNUM){ tot += v.num; cnt++; }
						}
				}else{
					e.pos = save;
					v := parse_cmp(e);
					if(is_err(v)){ finish_func_args(e); return v; }
					if(v.kind == VNUM){ tot += v.num; cnt++; }
				}
				if(!consume_sep(e)) break;
			}
		}
		consume_rparen(e);
		if(cnt == 0) return Val(VERR, 0.0, "#DIV/0!");
		return chk_num(tot / real cnt);
	"count" =>
		cnt := 0;
		skipws(e);
		if(e.pos < len e.src && e.src[e.pos] != ')'){
			for(;;){
				save := e.pos;
				rng := try_parse_range(e);
				skipws(e);
				if(rng.ok && (e.pos >= len e.src || e.src[e.pos] == ';' || e.src[e.pos] == ',' || e.src[e.pos] == ')')){
					for(r := rng.r0; r <= rng.r1; r++)
						for(c := rng.c0; c <= rng.c1; c++){
							v := eval_cell(e.book, rng.sidx, r, c);
							if(v.kind == VNUM) cnt++;
						}
				}else{
					e.pos = save;
					v := parse_cmp(e);
					if(v.kind == VNUM) cnt++;
				}
				if(!consume_sep(e)) break;
			}
		}
		consume_rparen(e);
		return Val(VNUM, real cnt, "");
	"abs" =>
		v := parse_cmp(e);
		consume_rparen(e);
		if(v.kind == VNA || v.kind == VERR) return v;
		x := valnum(v);
		if(x < 0.0) x = -x;
		return Val(VNUM, x, "");
	"round" =>
		v := parse_cmp(e);
		d := 0;
		if(consume_sep(e)){
			dv := parse_cmp(e);
			if(dv.kind == VNA || dv.kind == VERR){ consume_rparen(e); return dv; }
			d = int valnum(dv);
		}
		consume_rparen(e);
		if(v.kind == VNA || v.kind == VERR) return v;
		x := valnum(v);
		fac := math->pow(10.0, real d);
		sx := x * fac;
		rx := 0.0;
		if(sx >= 0.0) rx = math->floor(sx + 0.5);
		else rx = -math->floor(-sx + 0.5);
		return Val(VNUM, rx / fac, "");
	"and" or "or" =>
		is_and := 0;
		if(fnname == "and") is_and = 1;
		res := is_and;
		for(;;){
			skipws(e);
			if(e.pos < len e.src && e.src[e.pos] == ')') break;
			v := parse_cmp(e);
			if(v.kind == VNA || v.kind == VERR){
				while(consume_sep(e)) skip_arg(e);
				consume_rparen(e);
				return v;
			}
			bval := 0;
			if(valnum(v) != 0.0) bval = 1;
			if(is_and){ if(!bval) res = 0; }
			else{ if(bval) res = 1; }
			if(!consume_sep(e)) break;
		}
		consume_rparen(e);
		if(res) return Val(VNUM, 1.0, "");
		return Val(VNUM, 0.0, "");
	"not" =>
		v := parse_cmp(e);
		consume_rparen(e);
		if(v.kind == VNA || v.kind == VERR) return v;
		if(valnum(v) == 0.0) return Val(VNUM, 1.0, "");
		return Val(VNUM, 0.0, "");
	"isblank" =>
		rng := try_parse_range(e);
		blank := 0;
		if(rng.ok){
			cell := M->getcell(e.book, rng.sidx, rng.r0, rng.c0);
			if(cell == nil) blank = 1;
			else if(len cell.formula == 0 && cell.vtype == "" && len cell.raw_str == 0) blank = 1;
			else{
				v := eval_cell(e.book, rng.sidx, rng.r0, rng.c0);
				if(v.kind == VEMPTY) blank = 1;
			}
		}else{
			v := parse_cmp(e);
			if(v.kind == VEMPTY) blank = 1;
		}
		consume_rparen(e);
		if(blank) return Val(VNUM, 1.0, "");
		return Val(VNUM, 0.0, "");
	"if" =>
		cond := parse_cmp(e);
		if(cond.kind == VNA || cond.kind == VERR){
			skip_arg(e);
			if(consume_sep(e)) skip_arg(e);
			if(consume_sep(e)) skip_arg(e);
			consume_rparen(e);
			return cond;
		}
		res := Val(VEMPTY, 0.0, "");
		if(valtruthy(cond)){
			if(consume_sep(e)) res = parse_cmp(e);
			if(consume_sep(e)) skip_arg(e);
		}else{
			if(consume_sep(e)) skip_arg(e);
			if(consume_sep(e)) res = parse_cmp(e);
		}
		consume_rparen(e);
		return res;
	"ifna" =>
		v := parse_cmp(e);
		if(v.kind == VNA){
			if(consume_sep(e)) v = parse_cmp(e);
		}else{
			if(consume_sep(e)) skip_arg(e);
		}
		consume_rparen(e);
		return v;
	"match" =>
		lookup := parse_cmp(e);
		if(!consume_sep(e)){ consume_rparen(e); return Val(VNA, 0.0, "#N/A"); }
		rng := try_parse_range(e);
		if(!rng.ok){
			skip_arg(e);
			if(consume_sep(e)) skip_arg(e);
			consume_rparen(e);
			if(is_err(lookup)) return lookup;
			return Val(VNA, 0.0, "#N/A");
		}
		skipws(e);
		arrop := "";
		arrrhs := Val(VEMPTY, 0.0, "");
		if(e.pos < len e.src){
			if(e.pos + 1 < len e.src){
				two := e.src[e.pos:e.pos+2];
				if(two == "<=" || two == ">=" || two == "<>"){ arrop = two; e.pos += 2; }
			}
			if(arrop == ""){
				c := e.src[e.pos];
				if(c == '<' || c == '>' || c == '='){ arrop[0] = c; e.pos++; }
			}
			if(arrop != "") arrrhs = parse_add(e);
		}
		mtype := 1;
		merr := Val(VEMPTY, 0.0, "");
		if(consume_sep(e)){
			mv := parse_cmp(e);
			if(is_err(mv)) merr = mv;
			else mtype = int valnum(mv);
		}
		consume_rparen(e);
		if(is_err(lookup)) return lookup;
		if(arrop != "" && is_err(arrrhs)) return arrrhs;
		if(is_err(merr)) return merr;
		idx := 0;
		best_idx := 0;
		for(r := rng.r0; r <= rng.r1; r++){
			for(c := rng.c0; c <= rng.c1; c++){
				idx++;
				cv := eval_cell(e.book, rng.sidx, r, c);
				if(is_err(cv)) continue;
				elem: Val;
				if(arrop != ""){
					if(cv.kind == VEMPTY) elem = Val(VNUM, 0.0, "");
					else if(cmp_vals(cv, arrrhs, arrop)) elem = Val(VNUM, 1.0, "");
					else elem = Val(VNUM, 0.0, "");
				}else{
					elem = cv;
				}
				if(mtype == 0){
					if(cmp_vals(elem, lookup, "="))
						return Val(VNUM, real idx, "");
				}else if(mtype > 0){
					if(elem.kind == VEMPTY) continue;
					if(cmp_vals(elem, lookup, "<="))
						best_idx = idx;
					else if(best_idx > 0)
						return Val(VNUM, real best_idx, "");
				}else{
					if(elem.kind == VEMPTY) continue;
					if(cmp_vals(elem, lookup, ">="))
						best_idx = idx;
					else if(best_idx > 0)
						return Val(VNUM, real best_idx, "");
				}
			}
		}
		if(mtype != 0 && best_idx > 0)
			return Val(VNUM, real best_idx, "");
		return Val(VNA, 0.0, "#N/A");
	"index" =>
		rng := try_parse_range(e);
		if(!rng.ok){
			skip_arg(e);
			if(consume_sep(e)) skip_arg(e);
			consume_rparen(e);
			return Val(VNA, 0.0, "#N/A");
		}
		row_v := Val(VNUM, 1.0, "");
		if(consume_sep(e)) row_v = parse_cmp(e);
		col_v := Val(VNUM, 1.0, "");
		if(consume_sep(e)) col_v = parse_cmp(e);
		consume_rparen(e);
		if(row_v.kind == VNA || row_v.kind == VERR) return row_v;
		if(col_v.kind == VNA || col_v.kind == VERR) return col_v;
		rr := rng.r0 + int valnum(row_v) - 1;
		cc := rng.c0 + int valnum(col_v) - 1;
		if(rr < rng.r0 || rr > rng.r1 || cc < rng.c0 || cc > rng.c1)
			return Val(VNA, 0.0, "#N/A");
		return eval_cell(e.book, rng.sidx, rr, cc);
	"pmt" or "fv" or "pv" =>
		r_v := parse_cmp(e);
		n_v := Val(VNUM, 0.0, "");
		p_v := Val(VNUM, 0.0, "");
		f_v := Val(VNUM, 0.0, "");
		t_v := Val(VNUM, 0.0, "");
		if(consume_sep(e)) n_v = parse_cmp(e);
		if(consume_sep(e)) p_v = parse_cmp(e);
		if(consume_sep(e)) f_v = parse_cmp(e);
		if(consume_sep(e)) t_v = parse_cmp(e);
		consume_rparen(e);
		if(is_err(r_v)) return r_v;
		if(is_err(n_v)) return n_v;
		if(is_err(p_v)) return p_v;
		if(is_err(f_v)) return f_v;
		if(is_err(t_v)) return t_v;
		(rate, er) := to_num(r_v); if(is_err(er)) return er;
		(nper, en) := to_num(n_v); if(is_err(en)) return en;
		(arg3, ep) := to_num(p_v); if(is_err(ep)) return ep;
		(arg4, ef) := to_num(f_v); if(is_err(ef)) return ef;
		(typ,  et) := to_num(t_v); if(is_err(et)) return et;
		if(rate != 0.0 && 1.0 + rate <= 0.0 && nper != math->rint(nper))
			return Val(VERR, 0.0, "#NUM!");
		if(fnname == "pmt"){
			if(nper == 0.0) return Val(VERR, 0.0, "#DIV/0!");
			if(rate == 0.0) return chk_num(-(arg3 + arg4) / nper);
			pf := math->pow(1.0 + rate, nper);
			denom := (1.0 + rate * typ) * (pf - 1.0);
			if(denom == 0.0) return Val(VERR, 0.0, "#DIV/0!");
			return chk_num(-(rate * (arg4 + arg3 * pf)) / denom);
		}else if(fnname == "fv"){
			if(rate == 0.0) return chk_num(-(arg4 + arg3 * nper));
			pf := math->pow(1.0 + rate, nper);
			return chk_num(-(arg4 * pf + arg3 * (1.0 + rate * typ) * (pf - 1.0) / rate));
		}else{
			if(rate == 0.0) return chk_num(-(arg4 + arg3 * nper));
			pf := math->pow(1.0 + rate, nper);
			if(pf == 0.0) return Val(VERR, 0.0, "#DIV/0!");
			return chk_num(-(arg4 + arg3 * (1.0 + rate * typ) * (pf - 1.0) / rate) / pf);
		}
	"iferror" =>
		v := parse_cmp(e);
		if(is_err(v)){
			if(consume_sep(e)) v = parse_cmp(e);
		}else{
			if(consume_sep(e)) skip_arg(e);
		}
		consume_rparen(e);
		return v;
	"counta" =>
		cnt := 0;
		skipws(e);
		if(e.pos < len e.src && e.src[e.pos] != ')'){
			for(;;){
				save := e.pos;
				rng := try_parse_range(e);
				skipws(e);
				if(rng.ok && (e.pos >= len e.src || e.src[e.pos] == ';' || e.src[e.pos] == ',' || e.src[e.pos] == ')')){
					for(r := rng.r0; r <= rng.r1; r++)
						for(c := rng.c0; c <= rng.c1; c++){
							v := eval_cell(e.book, rng.sidx, r, c);
							if(v.kind != VEMPTY) cnt++;
						}
				}else{
					e.pos = save;
					v := parse_cmp(e);
					if(v.kind != VEMPTY) cnt++;
				}
				if(!consume_sep(e)) break;
			}
		}
		consume_rparen(e);
		return Val(VNUM, real cnt, "");
	"sqrt" =>
		v := parse_cmp(e);
		consume_rparen(e);
		(x, ev) := to_num(v); if(is_err(ev)) return ev;
		if(x < 0.0) return Val(VERR, 0.0, "#NUM!");
		return chk_num(math->sqrt(x));
	"ln" =>
		v := parse_cmp(e);
		consume_rparen(e);
		(x, ev) := to_num(v); if(is_err(ev)) return ev;
		if(x <= 0.0) return Val(VERR, 0.0, "#NUM!");
		return chk_num(math->log(x));
	"exp" =>
		v := parse_cmp(e);
		consume_rparen(e);
		(x, ev) := to_num(v); if(is_err(ev)) return ev;
		return chk_num(math->exp(x));
	"log" =>
		v := parse_cmp(e);
		base := 10.0;
		if(consume_sep(e)){
			bv := parse_cmp(e);
			(bx, eb) := to_num(bv);
			if(is_err(eb)){ consume_rparen(e); return eb; }
			base = bx;
		}
		consume_rparen(e);
		(x, ev) := to_num(v); if(is_err(ev)) return ev;
		if(x <= 0.0 || base <= 0.0 || base == 1.0) return Val(VERR, 0.0, "#NUM!");
		return chk_num(math->log(x) / math->log(base));
	"int" =>
		v := parse_cmp(e);
		consume_rparen(e);
		(x, ev) := to_num(v); if(is_err(ev)) return ev;
		return chk_num(math->floor(x));
	"floor" or "ceiling" =>
		v := parse_cmp(e);
		sig := 1.0;
		if(consume_sep(e)){
			sv := parse_cmp(e);
			(sx, es) := to_num(sv);
			if(is_err(es)){ consume_rparen(e); return es; }
			sig = sx;
		}
		consume_rparen(e);
		(x, ev) := to_num(v); if(is_err(ev)) return ev;
		if(sig == 0.0) return Val(VERR, 0.0, "#DIV/0!");
		if(fnname == "floor") return chk_num(math->floor(x / sig) * sig);
		return chk_num(math->ceil(x / sig) * sig);
	"mod" =>
		v1 := parse_cmp(e);
		v2 := Val(VNUM, 0.0, "");
		if(consume_sep(e)) v2 = parse_cmp(e);
		consume_rparen(e);
		(a, ea) := to_num(v1); if(is_err(ea)) return ea;
		(b, eb) := to_num(v2); if(is_err(eb)) return eb;
		if(b == 0.0) return Val(VERR, 0.0, "#DIV/0!");
		return chk_num(a - b * math->floor(a / b));
	"countif" or "sumif" =>
		rng := try_parse_range(e);
		if(!rng.ok){
			finish_func_args(e);
			return Val(VERR, 0.0, "#VALUE!");
		}
		crit := Val(VEMPTY, 0.0, "");
		if(consume_sep(e)) crit = parse_cmp(e);
		srng := rng;
		if(fnname == "sumif" && consume_sep(e)){
			tr := try_parse_range(e);
			if(tr.ok) srng = tr;
		}
		consume_rparen(e);
		if(is_err(crit)) return crit;
		tot := 0.0;
		cnt := 0;
		for(dr := 0; dr <= rng.r1 - rng.r0; dr++){
			for(dc := 0; dc <= rng.c1 - rng.c0; dc++){
				cv := eval_cell(e.book, rng.sidx, rng.r0 + dr, rng.c0 + dc);
				if(is_err(cv)) continue;
				if(match_criteria(cv, crit)){
					cnt++;
					if(fnname == "sumif"){
						sv := eval_cell(e.book, srng.sidx, srng.r0 + dr, srng.c0 + dc);
						if(is_err(sv)) return sv;
						if(sv.kind == VNUM) tot += sv.num;
					}
				}
			}
		}
		if(fnname == "countif") return Val(VNUM, real cnt, "");
		return chk_num(tot);
	"vlookup" or "hlookup" =>
		lookup := parse_cmp(e);
		if(!consume_sep(e)){ consume_rparen(e); return Val(VNA, 0.0, "#N/A"); }
		rng := try_parse_range(e);
		if(!rng.ok){
			finish_func_args(e);
			if(is_err(lookup)) return lookup;
			return Val(VNA, 0.0, "#N/A");
		}
		idx_v := Val(VNUM, 1.0, "");
		if(consume_sep(e)) idx_v = parse_cmp(e);
		approx := 1;
		if(consume_sep(e)){
			av := parse_cmp(e);
			if(is_err(av)){ consume_rparen(e); return av; }
			approx = valtruthy(av);
		}
		consume_rparen(e);
		if(is_err(lookup)) return lookup;
		(idxn, ei) := to_num(idx_v); if(is_err(ei)) return ei;
		idx := int idxn;
		if(idx < 1) return Val(VERR, 0.0, "#VALUE!");
		if(fnname == "vlookup"){
			if(rng.c0 + idx - 1 > rng.c1) return Val(VERR, 0.0, "#REF!");
			best_r := -1;
			for(r := rng.r0; r <= rng.r1; r++){
				cv := eval_cell(e.book, rng.sidx, r, rng.c0);
				if(is_err(cv)) continue;
				if(!approx){
					if(cmp_vals(cv, lookup, "="))
						return eval_cell(e.book, rng.sidx, r, rng.c0 + idx - 1);
				}else{
					if(cv.kind == VEMPTY) continue;
					if(cmp_vals(cv, lookup, "<=")) best_r = r;
					else if(best_r >= 0) return eval_cell(e.book, rng.sidx, best_r, rng.c0 + idx - 1);
				}
			}
			if(approx && best_r >= 0)
				return eval_cell(e.book, rng.sidx, best_r, rng.c0 + idx - 1);
			return Val(VNA, 0.0, "#N/A");
		}else{
			if(rng.r0 + idx - 1 > rng.r1) return Val(VERR, 0.0, "#REF!");
			best_c := -1;
			for(c := rng.c0; c <= rng.c1; c++){
				cv := eval_cell(e.book, rng.sidx, rng.r0, c);
				if(is_err(cv)) continue;
				if(!approx){
					if(cmp_vals(cv, lookup, "="))
						return eval_cell(e.book, rng.sidx, rng.r0 + idx - 1, c);
				}else{
					if(cv.kind == VEMPTY) continue;
					if(cmp_vals(cv, lookup, "<=")) best_c = c;
					else if(best_c >= 0) return eval_cell(e.book, rng.sidx, rng.r0 + idx - 1, best_c);
				}
			}
			if(approx && best_c >= 0)
				return eval_cell(e.book, rng.sidx, rng.r0 + idx - 1, best_c);
			return Val(VNA, 0.0, "#N/A");
		}
	"npv" =>
		r_v := parse_cmp(e);
		(rate, er) := to_num(r_v);
		if(is_err(er)){ finish_func_args(e); return er; }
		if(rate == -1.0){ finish_func_args(e); return Val(VERR, 0.0, "#DIV/0!"); }
		tot := 0.0;
		t := 0;
		while(consume_sep(e)){
			save := e.pos;
			rng := try_parse_range(e);
			skipws(e);
			if(rng.ok && (e.pos >= len e.src || e.src[e.pos] == ';' || e.src[e.pos] == ',' || e.src[e.pos] == ')')){
				for(r := rng.r0; r <= rng.r1; r++)
					for(c := rng.c0; c <= rng.c1; c++){
						v := eval_cell(e.book, rng.sidx, r, c);
						if(is_err(v)){ finish_func_args(e); return v; }
						if(v.kind == VNUM){
							t++;
							tot += v.num / math->pow(1.0 + rate, real t);
						}
					}
			}else{
				e.pos = save;
				v := parse_cmp(e);
				if(is_err(v)){ finish_func_args(e); return v; }
				if(v.kind == VNUM){
					t++;
					tot += v.num / math->pow(1.0 + rate, real t);
				}
			}
		}
		consume_rparen(e);
		return chk_num(tot);
	"irr" =>
		rng := try_parse_range(e);
		if(!rng.ok){ finish_func_args(e); return Val(VERR, 0.0, "#VALUE!"); }
		guess := 0.1;
		if(consume_sep(e)){
			gv := parse_cmp(e);
			(gx, eg) := to_num(gv);
			if(is_err(eg)){ consume_rparen(e); return eg; }
			guess = gx;
		}
		consume_rparen(e);
		cfl: list of real;
		for(r := rng.r0; r <= rng.r1; r++)
			for(c := rng.c0; c <= rng.c1; c++){
				v := eval_cell(e.book, rng.sidx, r, c);
				if(is_err(v)) return v;
				if(v.kind == VNUM) cfl = v.num :: cfl;
			}
		ncf := len cfl;
		cfs := array[ncf] of real;
		for(ci := ncf - 1; ci >= 0; ci--){
			cfs[ci] = hd cfl;
			cfl = tl cfl;
		}
		return solve_irr(cfs, guess);
	"nper" =>
		r_v := parse_cmp(e);
		p_v := Val(VNUM, 0.0, "");
		pv_v := Val(VNUM, 0.0, "");
		fv_v := Val(VNUM, 0.0, "");
		t_v := Val(VNUM, 0.0, "");
		if(consume_sep(e)) p_v = parse_cmp(e);
		if(consume_sep(e)) pv_v = parse_cmp(e);
		if(consume_sep(e)) fv_v = parse_cmp(e);
		if(consume_sep(e)) t_v = parse_cmp(e);
		consume_rparen(e);
		(rate, er) := to_num(r_v); if(is_err(er)) return er;
		(pmt, ep) := to_num(p_v); if(is_err(ep)) return ep;
		(pv, epv) := to_num(pv_v); if(is_err(epv)) return epv;
		(fv, efv) := to_num(fv_v); if(is_err(efv)) return efv;
		(typ, et) := to_num(t_v); if(is_err(et)) return et;
		if(rate == 0.0){
			if(pmt == 0.0) return Val(VERR, 0.0, "#DIV/0!");
			return chk_num(-(pv + fv) / pmt);
		}
		if(1.0 + rate <= 0.0) return Val(VERR, 0.0, "#NUM!");
		z := pmt * (1.0 + rate * typ) / rate;
		num := z - fv;
		den := pv + z;
		if(den == 0.0 || (num / den) <= 0.0) return Val(VERR, 0.0, "#NUM!");
		return chk_num(math->log(num / den) / math->log(1.0 + rate));
	"rate" =>
		n_v := parse_cmp(e);
		p_v := Val(VNUM, 0.0, "");
		pv_v := Val(VNUM, 0.0, "");
		fv_v := Val(VNUM, 0.0, "");
		t_v := Val(VNUM, 0.0, "");
		g_v := Val(VNUM, 0.1, "");
		if(consume_sep(e)) p_v = parse_cmp(e);
		if(consume_sep(e)) pv_v = parse_cmp(e);
		if(consume_sep(e)) fv_v = parse_cmp(e);
		if(consume_sep(e)) t_v = parse_cmp(e);
		if(consume_sep(e)) g_v = parse_cmp(e);
		consume_rparen(e);
		(nper, en) := to_num(n_v); if(is_err(en)) return en;
		(pmt, ep) := to_num(p_v); if(is_err(ep)) return ep;
		(pv, epv) := to_num(pv_v); if(is_err(epv)) return epv;
		(fv, efv) := to_num(fv_v); if(is_err(efv)) return efv;
		(typ, et) := to_num(t_v); if(is_err(et)) return et;
		(guess, eg) := to_num(g_v); if(is_err(eg)) return eg;
		return solve_rate(nper, pmt, pv, fv, typ, guess);
	}

	skip_arg(e);
	while(consume_sep(e))
		skip_arg(e);
	consume_rparen(e);
	return Val(VERR, 0.0, "#NAME?");
}
