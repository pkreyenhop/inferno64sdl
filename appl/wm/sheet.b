implement WmSheet;

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Image, Font, Point, Rect: import draw;
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "zip.m";
	zip: Zip;
	CDFhdr: import zip;
include "xml.m";
	xml: Xml;
	Item, Parser, Attributes: import xml;
include "string.m";
	str: String;
include "math.m";
	math: Math;
include "keyboard.m";
include "tk.m";
include "wmclient.m";
	wmclient: Wmclient;
	Window: import wmclient;
include "styx.m";
	styx: Styx;
	Tmsg, Rmsg: import styx;
include "styxservers.m";
	styxservers: Styxservers;
	Styxserver, Fid, Navigator, Navop: import styxservers;
include "readdir.m";
	readdir: Readdir;

WmSheet: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

DEFAULT_DIR: con "/usr/inferno";
DEFAULT_ODS: con "/usr/inferno/Financial_Planning_as_at_06Oct26_Sell_WLG_FIRE_in_Apr27.ods";

VEMPTY, VNUM, VSTR, VNA, VERR: con iota;

Val: adt {
	kind: int;
	num:  real;
	s:    string;
};

Cell: adt {
	formula:    string;
	vtype:      string;   # "", "float", "percentage", "string"
	raw_num:    real;
	raw_str:    string;
	cached_num: real;
	cached_str: string;
	has_cached: int;
	val:        Val;
	disp:       string;   # pre-formatted display string
	state:      int;      # 0=uncomputed, 1=visiting, 2=done
};

Sheet: adt {
	name:   string;
	nrows:  int;
	ncols:  int;
	rows:   array of array of ref Cell;
	colw:   array of int;
	cur_r:  int;
	cur_c:  int;
	top_r:  int;
	left_c: int;
};

NamedRange: adt {
	name:      string;
	sheetname: string;
	sheetidx:  int;
	row:       int;
	col:       int;
};

CellOverride: adt {
	sidx: int;
	r:    int;
	c:    int;
	raw:  string;
};

Scenario: adt {
	name:      string;
	overrides: list of ref CellOverride;
};

Book: adt {
	filename:  string;
	sheets:    array of ref Sheet;
	names:     list of ref NamedRange;
	scenarios: array of ref Scenario;
	cur_scen:  int;
	base_snap: list of ref CellOverride;
};

default_scenarios(): array of ref Scenario
{
	return array[] of { ref Scenario("Base", nil) };
}

# ---------------------------------------------------------------------------
# String & cell-coordinate helpers
# ---------------------------------------------------------------------------

tolower(s: string): string
{
	out := "";
	for(i := 0; i < len s; i++){
		c := s[i];
		if(c >= 'A' && c <= 'Z')
			c = c - 'A' + 'a';
		out[len out] = c;
	}
	return out;
}

trim(s: string): string
{
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r'))
		i++;
	j := len s;
	while(j > i && (s[j-1] == ' ' || s[j-1] == '\t' || s[j-1] == '\n' || s[j-1] == '\r'))
		j--;
	return s[i:j];
}

colname(c: int): string
{
	s := "";
	n := c + 1;
	while(n > 0){
		n--;
		ch := 'A' + (n % 26);
		ns := "";
		ns[0] = ch;
		s = ns + s;
		n /= 26;
	}
	return s;
}

celladdr(r, c: int): string
{
	return colname(c) + string (r + 1);
}

# Parse A1-style ref (with optional $ signs), returns (row0, col0, ok)
parse_a1(s: string): (int, int, int)
{
	i := 0;
	n := len s;
	if(i < n && s[i] == '$')
		i++;
	col := 0;
	gotcol := 0;
	while(i < n){
		ch := s[i];
		if(ch >= 'A' && ch <= 'Z'){
			col = col * 26 + (ch - 'A' + 1);
			gotcol = 1;
			i++;
		}else if(ch >= 'a' && ch <= 'z'){
			col = col * 26 + (ch - 'a' + 1);
			gotcol = 1;
			i++;
		}else
			break;
	}
	if(!gotcol)
		return (0, 0, 0);
	if(i < n && s[i] == '$')
		i++;
	row := 0;
	gotrow := 0;
	while(i < n && s[i] >= '0' && s[i] <= '9'){
		row = row * 10 + (s[i] - '0');
		gotrow = 1;
		i++;
	}
	if(!gotrow || i != n || row <= 0)
		return (0, 0, 0);
	return (row - 1, col - 1, 1);
}

findsheet(b: ref Book, name: string): int
{
	ln := tolower(name);
	for(i := 0; i < len b.sheets; i++)
		if(tolower(b.sheets[i].name) == ln)
			return i;
	return -1;
}

# Parse an ODF address like "$'Inputs and quick look outputs'.$C$15" or "$Playground.$B4" or ".E4"
parse_odf_addr(b: ref Book, defsheet: int, s: string): (int, int, int, int)
{
	s = trim(s);
	if(len s == 0)
		return (-1, 0, 0, 0);
	# Find the dot separating sheet name and cell ref
	dot := -1;
	inquote := 0;
	for(i := 0; i < len s; i++){
		if(s[i] == '\'')
			inquote = !inquote;
		else if(s[i] == '.' && !inquote){
			dot = i;
			break;
		}
	}
	sidx := defsheet;
	cellpart := s;
	if(dot >= 0){
		shpart := s[0:dot];
		cellpart = s[dot+1:];
		if(len shpart > 0){
			if(shpart[0] == '$')
				shpart = shpart[1:];
			if(len shpart >= 2 && shpart[0] == '\'' && shpart[len shpart - 1] == '\'')
				shpart = shpart[1:len shpart - 1];
			sidx = findsheet(b, shpart);
			if(sidx < 0)
				return (-1, 0, 0, 0);
		}
	}
	(r, c, ok) := parse_a1(cellpart);
	if(!ok)
		return (-1, 0, 0, 0);
	return (sidx, r, c, 1);
}

getcell(b: ref Book, sidx, r, c: int): ref Cell
{
	if(sidx < 0 || sidx >= len b.sheets)
		return nil;
	sh := b.sheets[sidx];
	if(r < 0 || r >= sh.nrows || r >= len sh.rows || c < 0 || c >= sh.ncols)
		return nil;
	if(sh.rows[r] == nil || c >= len sh.rows[r])
		return nil;
	return sh.rows[r][c];
}

ensurecell(sh: ref Sheet, r, c: int): ref Cell
{
	if(r >= len sh.rows){
		cap := len sh.rows * 2;
		if(cap <= r) cap = r + 32;
		nr := array[cap] of array of ref Cell;
		if(sh.rows != nil)
			nr[0:] = sh.rows;
		sh.rows = nr;
	}
	if(r >= sh.nrows)
		sh.nrows = r + 1;
	if(c >= sh.ncols)
		sh.ncols = c + 1;
	if(sh.rows[r] == nil || c >= len sh.rows[r]){
		nc := array[c + 1] of ref Cell;
		if(sh.rows[r] != nil)
			nc[0:] = sh.rows[r];
		sh.rows[r] = nc;
	}
	if(sh.rows[r][c] == nil)
		sh.rows[r][c] = ref Cell("", "", 0.0, "", 0.0, "", 0, Val(VEMPTY, 0.0, ""), "", 0);
	return sh.rows[r][c];
}

# ---------------------------------------------------------------------------
# ODS Reader (ZIP + XML)
# ---------------------------------------------------------------------------

load_ods(path: string): (ref Book, string)
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return (nil, sys->sprint("cannot open %s: %r", path));

	(nil, cdirs, zerr) := zip->open(fd);
	if(zerr != nil)
		return (nil, "zip open: " + zerr);

	var_cdf: ref CDFhdr;
	for(i := 0; i < len cdirs; i++){
		if(cdirs[i].filename == "content.xml"){
			var_cdf = cdirs[i];
			break;
		}
	}
	if(var_cdf == nil)
		return (nil, "content.xml not found in ODS");

	(cfd, nil, oerr) := zip->openfile(fd, var_cdf);
	if(oerr != nil)
		return (nil, "zip openfile content.xml: " + oerr);

	tmp := sys->sprint("/tmp/sheet_%d.xml", sys->pctl(0, nil));
	tfd := sys->create(tmp, Sys->OWRITE, 8r600);
	if(tfd == nil)
		return (nil, sys->sprint("cannot create %s: %r", tmp));
	buf := array[16384] of byte;
	for(;;){
		n := sys->read(cfd, buf, len buf);
		if(n <= 0)
			break;
		sys->write(tfd, buf, n);
	}
	cfd = nil;
	tfd = nil;

	(p, xerr) := xml->open(tmp, nil, nil);
	if(p == nil || (xerr != nil && len xerr > 0)){
		sys->remove(tmp);
		return (nil, "xml->open: " + xerr);
	}

	book := ref Book(path, nil, nil, default_scenarios(), 0, nil);
	sheets_rev: list of ref Sheet;

	# Walk XML using tag depth
	for(;;){
		it := p.next();
		if(it == nil){
			if(p.readdepth > 0){
				p.up();
				continue;
			}
			break;
		}
		pick t := it {
		Tag =>
			if(t.name == "table:table"){
				sh := parse_table(p, t.attrs.get("table:name"));
				sheets_rev = sh :: sheets_rev;
			}else if(t.name == "table:named-expressions"){
				parse_named_exprs(p, book);
			}else{
				p.down();
			}
		}
	}

	# Reverse sheets list into array
	ns := len sheets_rev;
	book.sheets = array[ns] of ref Sheet;
	idx := ns - 1;
	for(l := sheets_rev; l != nil; l = tl l){
		book.sheets[idx--] = hd l;
	}

	# Resolve named ranges now that all sheets are loaded
	for(nl := book.names; nl != nil; nl = tl nl){
		nr := hd nl;
		(sidx, r, c, ok) := parse_odf_addr(book, 0, nr.sheetname);
		if(ok){
			nr.sheetidx = sidx;
			nr.row = r;
			nr.col = c;
		}
	}

	sys->remove(tmp);
	recalc(book);
	return (book, nil);
}

parse_named_exprs(p: ref Parser, book: ref Book)
{
	p.down();
	for(;;){
		it := p.next();
		if(it == nil)
			break;
		pick t := it {
		Tag =>
			if(t.name == "table:named-range"){
				nm := t.attrs.get("table:name");
				addr := t.attrs.get("table:cell-range-address");
				if(nm != nil && addr != nil){
					nr := ref NamedRange(nm, addr, -1, 0, 0);
					book.names = nr :: book.names;
				}
			}
		}
	}
	p.up();
}

parse_table(p: ref Parser, name: string): ref Sheet
{
	sh := ref Sheet(name, 0, 0, array[0] of array of ref Cell, nil, 0, 0, 0, 0);
	rows_rev: list of (int, array of ref Cell);
	cur_row := 0;
	max_row := 0;
	max_col := 0;

	p.down();
	for(;;){
		it := p.next();
		if(it == nil)
			break;
		pick t := it {
		Tag =>
			if(t.name == "table:table-row"){
				rrep_s := t.attrs.get("table:number-rows-repeated");
				rrep := 1;
				if(rrep_s != nil && int rrep_s > 0)
					rrep = int rrep_s;
				(rowcells, rowmaxcol, hasdata) := parse_row(p);
				if(hasdata){
					# Cap repeated data rows safely
					cnt := rrep;
					if(cnt > 200)
						cnt = 200;
					for(k := 0; k < cnt; k++){
						rows_rev = (cur_row + k, rowcells) :: rows_rev;
					}
					if(cur_row + cnt > max_row)
						max_row = cur_row + cnt;
					if(rowmaxcol > max_col)
						max_col = rowmaxcol;
				}
				cur_row += rrep;
			}
		}
	}
	p.up();

	if(max_row < 1) max_row = 1;
	if(max_col < 1) max_col = 1;
	sh.nrows = max_row;
	sh.ncols = max_col;
	sh.rows = array[max_row] of array of ref Cell;
	for(l := rows_rev; l != nil; l = tl l){
		(ridx, rc) := hd l;
		if(ridx >= 0 && ridx < max_row)
			sh.rows[ridx] = rc;
	}
	return sh;
}

parse_row(p: ref Parser): (array of ref Cell, int, int)
{
	cells_rev: list of (int, ref Cell);
	col := 0;
	max_col := 0;
	hasdata := 0;

	p.down();
	for(;;){
		it := p.next();
		if(it == nil)
			break;
		pick t := it {
		Tag =>
			if(t.name == "table:table-cell" || t.name == "table:covered-table-cell"){
				crep_s := t.attrs.get("table:number-columns-repeated");
				crep := 1;
				if(crep_s != nil && int crep_s > 0)
					crep = int crep_s;

				vt := t.attrs.get("office:value-type");
				f := t.attrs.get("table:formula");
				v := t.attrs.get("office:value");
				txt := read_cell_text(p);

				if(vt != nil || f != nil || len txt > 0){
					hasdata = 1;
					cnt := crep;
					if(cnt > 100)
						cnt = 100;
					for(k := 0; k < cnt; k++){
						c := ref Cell("", "", 0.0, "", 0.0, "", 0, Val(VEMPTY, 0.0, ""), "", 0);
						if(vt != nil)
							c.vtype = vt;
						if(f != nil)
							c.formula = f;
						if(v != nil){
							c.raw_num = real v;
							c.cached_num = c.raw_num;
							c.has_cached = 1;
						}
						if(len txt > 0){
							c.raw_str = txt;
							c.cached_str = txt;
						}
						cells_rev = (col + k, c) :: cells_rev;
					}
					if(col + cnt > max_col)
						max_col = col + cnt;
				}
				col += crep;
			}
		}
	}
	p.up();

	if(!hasdata || max_col == 0)
		return (nil, 0, 0);

	arr := array[max_col] of ref Cell;
	for(l := cells_rev; l != nil; l = tl l){
		(cidx, cell) := hd l;
		if(cidx >= 0 && cidx < max_col)
			arr[cidx] = cell;
	}
	return (arr, max_col, 1);
}

read_cell_text(p: ref Parser): string
{
	txt := "";
	p.down();
	for(;;){
		it := p.next();
		if(it == nil)
			break;
		pick t := it {
		Tag =>
			if(t.name == "text:p"){
				if(len txt > 0)
					txt += " ";
				txt += read_p_text(p);
			}
		}
	}
	p.up();
	return txt;
}

read_p_text(p: ref Parser): string
{
	s := "";
	p.down();
	for(;;){
		it := p.next();
		if(it == nil)
			break;
		pick t := it {
		Text =>
			s += t.ch;
		Tag =>
			if(t.name == "text:s"){
				cnt := 1;
				cs := t.attrs.get("text:c");
				if(cs != nil && int cs > 0)
					cnt = int cs;
				for(k := 0; k < cnt; k++)
					s += " ";
			}else{
				s += read_p_text(p);
			}
		}
	}
	p.up();
	return s;
}

# ---------------------------------------------------------------------------
# Formula Evaluator (OpenFormula subset needed by this ODS)
# ---------------------------------------------------------------------------

Expr: adt {
	book:  ref Book;
	sidx:  int;
	src:   string;
	pos:   int;
};

# Range descriptor for SUM, MAX, MATCH, INDEX
Range: adt {
	ok:    int;
	sidx:  int;
	r0:    int;
	c0:    int;
	r1:    int;
	c1:    int;
};

eval_cell(b: ref Book, sidx, r, c: int): Val
{
	cell := getcell(b, sidx, r, c);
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
	cell.disp = format_cell(cell);
	return cell.val;
}

recalc(b: ref Book)
{
	for(si := 0; si < len b.sheets; si++){
		sh := b.sheets[si];
		for(r := 0; r < sh.nrows; r++){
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
		for(r := 0; r < sh.nrows; r++){
			row := sh.rows[r];
			if(row == nil) continue;
			for(c := 0; c < len row; c++){
				if(row[c] != nil && row[c].state == 0)
					eval_cell(b, si, r, c);
			}
		}
	}
}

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

valnum(v: Val): real
{
	if(v.kind == VNUM)
		return v.num;
	if(v.kind == VSTR)
		return real v.s;
	return 0.0;
}

valtruthy(v: Val): int
{
	if(v.kind == VNUM)
		return v.num != 0.0;
	if(v.kind == VSTR)
		return len v.s > 0;
	return 0;
}

# Try to parse an ODF bracketed ref/range `[...]` or bare range `A1:B2`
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
		e.pos++; # consume ']'
		# Split on ':' if range
		colon := -1;
		inquote := 0;
		for(i := 0; i < len inside; i++){
			if(inside[i] == '\'') inquote = !inquote;
			else if(inside[i] == ':' && !inquote){ colon = i; break; }
		}
		if(colon >= 0){
			(s0, r0, c0, ok0) := parse_odf_addr(e.book, e.sidx, inside[0:colon]);
			(s1, r1, c1, ok1) := parse_odf_addr(e.book, s0, inside[colon+1:]);
			if(ok0 && ok1){
				if(r0 > r1){ t := r0; r0 = r1; r1 = t; }
				if(c0 > c1){ t := c0; c0 = c1; c1 = t; }
				return Range(1, s0, r0, c0, r1, c1);
			}
		}else{
			(s0, r0, c0, ok0) := parse_odf_addr(e.book, e.sidx, inside);
			if(ok0)
				return Range(1, s0, r0, c0, r0, c0);
		}
		e.pos = save;
		return Range(0, 0, 0, 0, 0, 0);
	}
	# Bare A1 or A1:B2 (for user-edited formulas)
	start := e.pos;
	while(e.pos < len e.src){
		ch := e.src[e.pos];
		if((ch >= 'A' && ch <= 'Z') || (ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9') || ch == '$' || ch == ':')
			e.pos++;
		else
			break;
	}
	tok := e.src[start:e.pos];
	if(len tok > 0){
		colon := -1;
		for(i := 0; i < len tok; i++)
			if(tok[i] == ':'){ colon = i; break; }
		if(colon >= 0){
			(r0, c0, ok0) := parse_a1(tok[0:colon]);
			(r1, c1, ok1) := parse_a1(tok[colon+1:]);
			if(ok0 && ok1){
				if(r0 > r1){ t := r0; r0 = r1; r1 = t; }
				if(c0 > c1){ t := c0; c0 = c1; c1 = t; }
				return Range(1, e.sidx, r0, c0, r1, c1);
			}
		}
	}
	e.pos = save;
	return Range(0, 0, 0, 0, 0, 0);
}

cmp_vals(a, b: Val, op: string): int
{
	if(a.kind == VSTR || b.kind == VSTR){
		sa := a.s;
		sb := b.s;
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
		if(e.pos >= len e.src)
			break;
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
		if(op == "")
			break;
		r := parse_add(e);
		if(r.kind == VNA || r.kind == VERR)
			return r;
		if(cmp_vals(v, r, op))
			v = Val(VNUM, 1.0, "");
		else
			v = Val(VNUM, 0.0, "");
	}
	return v;
}

parse_add(e: ref Expr): Val
{
	v := parse_mul(e);
	if(v.kind == VNA || v.kind == VERR)
		return v;
	for(;;){
		skipws(e);
		if(e.pos >= len e.src)
			break;
		ch := e.src[e.pos];
		if(ch != '+' && ch != '-')
			break;
		e.pos++;
		r := parse_mul(e);
		if(r.kind == VNA || r.kind == VERR)
			return r;
		if(ch == '+')
			v = Val(VNUM, valnum(v) + valnum(r), "");
		else
			v = Val(VNUM, valnum(v) - valnum(r), "");
	}
	return v;
}

parse_mul(e: ref Expr): Val
{
	v := parse_unary(e);
	if(v.kind == VNA || v.kind == VERR)
		return v;
	for(;;){
		skipws(e);
		if(e.pos >= len e.src)
			break;
		ch := e.src[e.pos];
		if(ch != '*' && ch != '/')
			break;
		e.pos++;
		r := parse_unary(e);
		if(r.kind == VNA || r.kind == VERR)
			return r;
		if(ch == '*')
			v = Val(VNUM, valnum(v) * valnum(r), "");
		else{
			d := valnum(r);
			if(d == 0.0)
				return Val(VERR, 0.0, "#DIV/0!");
			v = Val(VNUM, valnum(v) / d, "");
		}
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
			if(v.kind == VNA || v.kind == VERR)
				return v;
			return Val(VNUM, -valnum(v), "");
		}
	}
	return parse_primary(e);
}

# Skip an unevaluated expression argument (up to matching ';' or ',' or ')')
skip_arg(e: ref Expr)
{
	depth := 0;
	inquote := 0;
	while(e.pos < len e.src){
		ch := e.src[e.pos];
		if(ch == '"')
			inquote = !inquote;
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

	# Parenthesized expression
	if(ch == '('){
		e.pos++;
		v := parse_cmp(e);
		consume_rparen(e);
		return v;
	}

	# String literal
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

	# Number literal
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

	# ODF cell reference [...]
	if(ch == '['){
		rng := try_parse_range(e);
		if(rng.ok)
			return eval_cell(e.book, rng.sidx, rng.r0, rng.c0);
		return Val(VERR, 0.0, "#REF!");
	}

	# Identifier: function call, named range, or bare A1 cell ref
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
		skipws(e);
		if(e.pos < len e.src && e.src[e.pos] == '('){
			e.pos++; # consume '('
			return eval_func(e, tolower(ident));
		}

		# Named range lookup
		li := tolower(ident);
		for(nl := e.book.names; nl != nil; nl = tl nl){
			nr := hd nl;
			if(tolower(nr.name) == li && nr.sheetidx >= 0)
				return eval_cell(e.book, nr.sheetidx, nr.row, nr.col);
		}

		# Bare A1 cell reference (for user-edited formulas)
		(r, col, ok) := parse_a1(ident);
		if(ok)
			return eval_cell(e.book, e.sidx, r, col);

		if(li == "true")
			return Val(VNUM, 1.0, "");
		if(li == "false")
			return Val(VNUM, 0.0, "");

		return Val(VERR, 0.0, "#NAME?");
	}

	return Val(VERR, 0.0, "#ERR!");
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
					for(r := rng.r0; r <= rng.r1; r++){
						for(c := rng.c0; c <= rng.c1; c++){
							v := eval_cell(e.book, rng.sidx, r, c);
							if(v.kind == VNUM)
								total += v.num;
						}
					}
				}else{
					e.pos = save;
					v := parse_cmp(e);
					if(v.kind == VNUM)
						total += v.num;
				}
				if(!consume_sep(e))
					break;
			}
		}
		consume_rparen(e);
		return Val(VNUM, total, "");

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
					for(r := rng.r0; r <= rng.r1; r++){
						for(c := rng.c0; c <= rng.c1; c++){
							v := eval_cell(e.book, rng.sidx, r, c);
							if(v.kind == VNUM){
								if(!has || v.num > best){ best = v.num; has = 1; }
							}
						}
					}
				}else{
					e.pos = save;
					v := parse_cmp(e);
					if(v.kind == VNUM){
						if(!has || v.num > best){ best = v.num; has = 1; }
					}
				}
				if(!consume_sep(e))
					break;
			}
		}
		consume_rparen(e);
		return Val(VNUM, best, "");

	"isblank" =>
		rng := try_parse_range(e);
		blank := 0;
		if(rng.ok){
			cell := getcell(e.book, rng.sidx, rng.r0, rng.c0);
			if(cell == nil)
				blank = 1;
			else if(len cell.formula == 0 && cell.vtype == "" && len cell.raw_str == 0)
				blank = 1;
			else{
				v := eval_cell(e.book, rng.sidx, rng.r0, rng.c0);
				if(v.kind == VEMPTY)
					blank = 1;
			}
		}else{
			v := parse_cmp(e);
			if(v.kind == VEMPTY)
				blank = 1;
		}
		consume_rparen(e);
		if(blank)
			return Val(VNUM, 1.0, "");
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
			if(consume_sep(e))
				res = parse_cmp(e);
			if(consume_sep(e))
				skip_arg(e);
		}else{
			if(consume_sep(e))
				skip_arg(e);
			if(consume_sep(e))
				res = parse_cmp(e);
		}
		consume_rparen(e);
		return res;

	"ifna" =>
		v := parse_cmp(e);
		if(v.kind == VNA){
			if(consume_sep(e))
				v = parse_cmp(e);
		}else{
			if(consume_sep(e))
				skip_arg(e);
		}
		consume_rparen(e);
		return v;

	"match" =>
		# MATCH(lookup; range [op rhs]; match_type)
		lookup := parse_cmp(e);
		if(!consume_sep(e)){
			consume_rparen(e);
			return Val(VNA, 0.0, "#N/A");
		}
		rng := try_parse_range(e);
		if(!rng.ok){
			skip_arg(e);
			if(consume_sep(e)) skip_arg(e);
			consume_rparen(e);
			return Val(VNA, 0.0, "#N/A");
		}
		# Optional array comparison operator (e.g., [$Playground.$E4:.$E164] < 0)
		skipws(e);
		arrop := "";
		arrrhs := Val(VEMPTY, 0.0, "");
		if(e.pos < len e.src){
			if(e.pos + 1 < len e.src){
				two := e.src[e.pos:e.pos+2];
				if(two == "<=" || two == ">=" || two == "<>"){
					arrop = two;
					e.pos += 2;
				}
			}
			if(arrop == ""){
				c := e.src[e.pos];
				if(c == '<' || c == '>' || c == '='){
					arrop[0] = c;
					e.pos++;
				}
			}
			if(arrop != "")
				arrrhs = parse_add(e);
		}
		if(consume_sep(e))
			parse_cmp(e); # match_type (0 = exact)
		consume_rparen(e);

		# Scan range (1-based index)
		idx := 0;
		for(r := rng.r0; r <= rng.r1; r++){
			for(c := rng.c0; c <= rng.c1; c++){
				idx++;
				cv := eval_cell(e.book, rng.sidx, r, c);
				elem: Val;
				if(arrop != ""){
					if(cv.kind == VEMPTY)
						elem = Val(VNUM, 0.0, "");
					else if(cmp_vals(cv, arrrhs, arrop))
						elem = Val(VNUM, 1.0, "");
					else
						elem = Val(VNUM, 0.0, "");
				}else{
					elem = cv;
				}
				if(cmp_vals(elem, lookup, "="))
					return Val(VNUM, real idx, "");
			}
		}
		return Val(VNA, 0.0, "#N/A");

	"index" =>
		# INDEX(range; row_num [; col_num])
		rng := try_parse_range(e);
		if(!rng.ok){
			skip_arg(e);
			if(consume_sep(e)) skip_arg(e);
			consume_rparen(e);
			return Val(VNA, 0.0, "#N/A");
		}
		row_v := Val(VNUM, 1.0, "");
		if(consume_sep(e))
			row_v = parse_cmp(e);
		col_v := Val(VNUM, 1.0, "");
		if(consume_sep(e))
			col_v = parse_cmp(e);
		consume_rparen(e);

		if(row_v.kind == VNA || row_v.kind == VERR)
			return row_v;
		if(col_v.kind == VNA || col_v.kind == VERR)
			return col_v;

		ri := int valnum(row_v) - 1;
		ci := int valnum(col_v) - 1;
		rr := rng.r0 + ri;
		cc := rng.c0 + ci;
		if(rr < rng.r0 || rr > rng.r1 || cc < rng.c0 || cc > rng.c1)
			return Val(VNA, 0.0, "#N/A");
		return eval_cell(e.book, rng.sidx, rr, cc);
	}

	if(fnname == "min"){
		best := 0.0;
		have := 0;
		for(;;){
			skipws(e);
			if(e.pos < len e.src && e.src[e.pos] == ')')
				break;
			save := e.pos;
			rng := try_parse_range(e);
			skipws(e);
			if(rng.ok && (e.pos >= len e.src || e.src[e.pos] == ';' || e.src[e.pos] == ',' || e.src[e.pos] == ')')){
				for(rr := rng.r0; rr <= rng.r1; rr++){
					for(cc := rng.c0; cc <= rng.c1; cc++){
						v := eval_cell(e.book, rng.sidx, rr, cc);
						if(v.kind == VNUM){
							if(!have || v.num < best){ best = v.num; have = 1; }
						}
					}
				}
			}else{
				e.pos = save;
				v := parse_cmp(e);
				if(v.kind == VNA || v.kind == VERR){
					while(consume_sep(e)) skip_arg(e);
					consume_rparen(e);
					return v;
				}
				if(v.kind == VNUM || v.kind == VEMPTY){
					if(!have || v.num < best){ best = v.num; have = 1; }
				}
			}
			if(!consume_sep(e))
				break;
		}
		consume_rparen(e);
		return Val(VNUM, best, "");
	}

	if(fnname == "average" || fnname == "avg"){
		tot := 0.0;
		cnt := 0;
		for(;;){
			skipws(e);
			if(e.pos < len e.src && e.src[e.pos] == ')')
				break;
			save := e.pos;
			rng := try_parse_range(e);
			skipws(e);
			if(rng.ok && (e.pos >= len e.src || e.src[e.pos] == ';' || e.src[e.pos] == ',' || e.src[e.pos] == ')')){
				for(rr := rng.r0; rr <= rng.r1; rr++){
					for(cc := rng.c0; cc <= rng.c1; cc++){
						v := eval_cell(e.book, rng.sidx, rr, cc);
						if(v.kind == VNUM){ tot += v.num; cnt++; }
					}
				}
			}else{
				e.pos = save;
				v := parse_cmp(e);
				if(v.kind == VNA || v.kind == VERR){
					while(consume_sep(e)) skip_arg(e);
					consume_rparen(e);
					return v;
				}
				if(v.kind == VNUM){ tot += v.num; cnt++; }
			}
			if(!consume_sep(e))
				break;
		}
		consume_rparen(e);
		if(cnt == 0)
			return Val(VERR, 0.0, "#DIV/0!");
		return Val(VNUM, tot / real cnt, "");
	}

	if(fnname == "count"){
		cnt := 0;
		for(;;){
			skipws(e);
			if(e.pos < len e.src && e.src[e.pos] == ')')
				break;
			save := e.pos;
			rng := try_parse_range(e);
			skipws(e);
			if(rng.ok && (e.pos >= len e.src || e.src[e.pos] == ';' || e.src[e.pos] == ',' || e.src[e.pos] == ')')){
				for(rr := rng.r0; rr <= rng.r1; rr++){
					for(cc := rng.c0; cc <= rng.c1; cc++){
						v := eval_cell(e.book, rng.sidx, rr, cc);
						if(v.kind == VNUM) cnt++;
					}
				}
			}else{
				e.pos = save;
				v := parse_cmp(e);
				if(v.kind == VNUM) cnt++;
			}
			if(!consume_sep(e))
				break;
		}
		consume_rparen(e);
		return Val(VNUM, real cnt, "");
	}

	if(fnname == "abs"){
		v := parse_cmp(e);
		consume_rparen(e);
		if(v.kind == VNA || v.kind == VERR)
			return v;
		x := valnum(v);
		if(x < 0.0) x = -x;
		return Val(VNUM, x, "");
	}

	if(fnname == "round"){
		v := parse_cmp(e);
		d := 0;
		if(consume_sep(e)){
			dv := parse_cmp(e);
			if(dv.kind == VNA || dv.kind == VERR){
				consume_rparen(e);
				return dv;
			}
			d = int valnum(dv);
		}
		consume_rparen(e);
		if(v.kind == VNA || v.kind == VERR)
			return v;
		x := valnum(v);
		fac := math->pow(10.0, real d);
		sx := x * fac;
		rx := 0.0;
		if(sx >= 0.0)
			rx = math->floor(sx + 0.5);
		else
			rx = -math->floor(-sx + 0.5);
		return Val(VNUM, rx / fac, "");
	}

	if(fnname == "and" || fnname == "or"){
		is_and := 0;
		if(fnname == "and") is_and = 1;
		res := is_and;
		for(;;){
			skipws(e);
			if(e.pos < len e.src && e.src[e.pos] == ')')
				break;
			v := parse_cmp(e);
			if(v.kind == VNA || v.kind == VERR){
				while(consume_sep(e)) skip_arg(e);
				consume_rparen(e);
				return v;
			}
			bval := 0;
			if(valnum(v) != 0.0) bval = 1;
			if(is_and){
				if(!bval) res = 0;
			}else{
				if(bval) res = 1;
			}
			if(!consume_sep(e))
				break;
		}
		consume_rparen(e);
		if(res) return Val(VNUM, 1.0, "");
		return Val(VNUM, 0.0, "");
	}

	if(fnname == "not"){
		v := parse_cmp(e);
		consume_rparen(e);
		if(v.kind == VNA || v.kind == VERR)
			return v;
		if(valnum(v) == 0.0) return Val(VNUM, 1.0, "");
		return Val(VNUM, 0.0, "");
	}

	if(fnname == "pmt" || fnname == "fv" || fnname == "pv"){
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
		if(r_v.kind == VNA || r_v.kind == VERR) return r_v;
		if(n_v.kind == VNA || n_v.kind == VERR) return n_v;
		if(p_v.kind == VNA || p_v.kind == VERR) return p_v;
		rate := valnum(r_v);
		nper := valnum(n_v);
		arg3 := valnum(p_v);
		arg4 := valnum(f_v);
		typ := valnum(t_v);
		if(fnname == "pmt"){
			if(nper == 0.0) return Val(VERR, 0.0, "#DIV/0!");
			if(rate == 0.0) return Val(VNUM, -(arg3 + arg4) / nper, "");
			pf := math->pow(1.0 + rate, nper);
			denom := (1.0 + rate * typ) * (pf - 1.0);
			if(denom == 0.0) return Val(VERR, 0.0, "#DIV/0!");
			return Val(VNUM, -(rate * (arg4 + arg3 * pf)) / denom, "");
		}else if(fnname == "fv"){
			if(rate == 0.0) return Val(VNUM, -(arg4 + arg3 * nper), "");
			pf := math->pow(1.0 + rate, nper);
			return Val(VNUM, -(arg4 * pf + arg3 * (1.0 + rate * typ) * (pf - 1.0) / rate), "");
		}else{
			if(rate == 0.0) return Val(VNUM, -(arg4 + arg3 * nper), "");
			pf := math->pow(1.0 + rate, nper);
			if(pf == 0.0) return Val(VERR, 0.0, "#DIV/0!");
			return Val(VNUM, -(arg4 + arg3 * (1.0 + rate * typ) * (pf - 1.0) / rate) / pf, "");
		}
	}

	# Unknown function: skip args
	skip_arg(e);
	while(consume_sep(e))
		skip_arg(e);
	consume_rparen(e);
	return Val(VERR, 0.0, "#NAME?");
}

# ---------------------------------------------------------------------------
# Display formatting
# ---------------------------------------------------------------------------

format_int_commas(n: big): string
{
	neg := 0;
	if(n < big 0){
		neg = 1;
		n = -n;
	}
	raw := string n;
	out := "";
	l := len raw;
	for(i := 0; i < l; i++){
		if(i > 0 && ((l - i) % 3) == 0)
			out[len out] = ',';
		out[len out] = raw[i];
	}
	if(neg)
		return "-" + out;
	return out;
}

is_vera_glyph(c: int): int
{
	if(c >= 16r0020 && c <= 16r007e) return 1;
	if(c >= 16r00a0 && c <= 16r00ff) return 1;
	if(c == 16r0106 || c == 16r0107 || c == 16r010c || c == 16r010d ||
	   c == 16r0111 || c == 16r011e || c == 16r011f || c == 16r0130 ||
	   c == 16r0131 || c == 16r0141 || c == 16r0142 || c == 16r0152 ||
	   c == 16r0153 || (c >= 16r015e && c <= 16r0161) || c == 16r0178 ||
	   c == 16r017d || c == 16r017e || c == 16r0192 || c == 16r02c6 ||
	   c == 16r02c7 || (c >= 16r02d8 && c <= 16r02dd) || c == 16r03a9 ||
	   c == 16r03c0)
		return 1;
	if(c == 16r2013 || c == 16r2014 || (c >= 16r2018 && c <= 16r201a) ||
	   (c >= 16r201c && c <= 16r201e) || (c >= 16r2020 && c <= 16r2022) ||
	   c == 16r2026 || c == 16r2030 || c == 16r2039 || c == 16r203a ||
	   c == 16r20ac || c == 16r2122)
		return 1;
	if(c == 16r2202 || c == 16r2206 || c == 16r220f || c == 16r2211 ||
	   c == 16r2212 || c == 16r2215 || c == 16r2219 || c == 16r221a ||
	   c == 16r221e || c == 16r222b || c == 16r2248 || c == 16r2260 ||
	   c == 16r2264 || c == 16r2265 || c == 16r25ca ||
	   c == 16rfb01 || c == 16rfb02)
		return 1;
	return 0;
}

clean_glyphs(s: string): string
{
	n := len s;
	if(n == 0)
		return s;
	# Fast path: check if all chars are already clean ASCII
	dirty := 0;
	for(i := 0; i < n; i++){
		c := s[i];
		if(c < 16r0020 || c > 16r007e){
			if(!is_vera_glyph(c)){
				dirty = 1;
				break;
			}
		}
	}
	if(!dirty)
		return s;

	orig_lead_sp := (s[0] == ' ');
	out := "";
	for(i = 0; i < n; i++){
		c := s[i];
		if(c == '\t' || c == '\n' || c == '\r'){
			out[len out] = ' ';
		}else if(c == 16r2192){
			out += "->";
		}else if(c == 16r2190){
			out += "<-";
		}else if(is_vera_glyph(c)){
			out[len out] = c;
		}
		# Drop unsupported glyphs (emoji/UTFerror 0xFFFD, variation selectors, ZWJ, etc.)
	}
	# If stripping leading emoji left leading spaces, trim them
	if(!orig_lead_sp){
		k := 0;
		while(k < len out && out[k] == ' ')
			k++;
		if(k > 0)
			out = out[k:];
	}
	return out;
}

format_cell(cell: ref Cell): string
{
	if(cell == nil)
		return "";
	v := cell.val;
	case v.kind {
	VEMPTY =>
		return "";
	VSTR =>
		return clean_glyphs(v.s);
	VNA =>
		return "#N/A";
	VERR =>
		return v.s;
	VNUM =>
		if(cell.vtype == "percentage"){
			pct := v.num * 100.0;
			ip := int math->rint(pct);
			if(math->fabs(pct - real ip) < 0.005)
				return sys->sprint("%d%%", ip);
			return sys->sprint("%.1f%%", pct);
		}
		iv := big math->rint(v.num);
		if(math->fabs(v.num - real iv) < 0.005){
			# Avoid commas on 4-digit years like 2026..2100
			if(iv >= big 1900 && iv <= big 2200)
				return string iv;
			return format_int_commas(iv);
		}
		return sys->sprint("%.2f", v.num);
	}
	return "";
}

# ---------------------------------------------------------------------------
# CLI Self-Test (-t)
# ---------------------------------------------------------------------------

run_selftest(b: ref Book)
{
	checked := 0;
	mismatches := 0;
	for(si := 0; si < len b.sheets; si++){
		sh := b.sheets[si];
		for(r := 0; r < sh.nrows; r++){
			row := sh.rows[r];
			if(row == nil) continue;
			for(c := 0; c < len row; c++){
				cell := row[c];
				if(cell == nil || len cell.formula == 0)
					continue;
				if(cell.has_cached && (cell.vtype == "float" || cell.vtype == "percentage")){
					checked++;
					diff := math->fabs(cell.val.num - cell.cached_num);
					tol := 0.01 + math->fabs(cell.cached_num) * 1e-6;
					if(cell.val.kind != VNUM || diff > tol){
						mismatches++;
						if(mismatches <= 15)
							sys->print("MISMATCH [%s %s] got=%g (%d) expected=%g formula=%s\n",
								sh.name, celladdr(r, c), cell.val.num, cell.val.kind, cell.cached_num, cell.formula);
					}
				}
			}
		}
	}
	sys->print("Loaded %d sheets, verified %d numeric formulas: %d mismatches\n",
		len b.sheets, checked, mismatches);

	# Print Quick Look Outputs from 'Inputs and quick look outputs'
	isi := findsheet(b, "Inputs and quick look outputs");
	if(isi >= 0){
		sys->print("\nQuick Look Outputs:\n");
		outrows := array[] of {4, 6, 8, 12, 14, 19, 21};
		for(i := 0; i < len outrows; i++){
			r := outrows[i];
			lbl := format_cell(getcell(b, isi, r, 1));
			v1 := format_cell(getcell(b, isi, r, 2));
			v2 := format_cell(getcell(b, isi, r, 4));
			if(len v2 > 0)
				sys->print("  %-44s | P1: %-14s | P2: %s\n", lbl, v1, v2);
			else
				sys->print("  %-44s | %s\n", lbl, v1);
		}
	}

	if(mismatches > 0)
		raise "fail:selftest";
	run_roundtrip_tests(b);
}

compare_sheet_disp(sh1, sh2: ref Sheet, label: string): (int, int)
{
	checked := 0;
	bad := 0;
	maxr := sh1.nrows;
	if(sh2.nrows > maxr) maxr = sh2.nrows;
	for(r := 0; r < maxr; r++){
		var1: array of ref Cell;
		var2: array of ref Cell;
		if(r < len sh1.rows) var1 = sh1.rows[r];
		if(r < len sh2.rows) var2 = sh2.rows[r];
		if(var1 == nil && var2 == nil) continue;
		maxc := 0;
		if(var1 != nil && len var1 > maxc) maxc = len var1;
		if(var2 != nil && len var2 > maxc) maxc = len var2;
		for(c := 0; c < maxc; c++){
			s1 := "";
			s2 := "";
			if(var1 != nil && c < len var1 && var1[c] != nil) s1 = var1[c].disp;
			if(var2 != nil && c < len var2 && var2[c] != nil) s2 = var2[c].disp;
			if(len s1 == 0 && len s2 == 0) continue;
			checked++;
			if(s1 != s2){
				bad++;
				if(bad <= 10)
					sys->print("RT MISMATCH [%s %s %s] orig=%q got=%q\n",
						label, sh1.name, celladdr(r, c), s1, s2);
			}
		}
	}
	return (checked, bad);
}

run_roundtrip_tests(b: ref Book)
{
	# 1. ODS double round-trip (Export -> Import without extra recalc -> Export -> Import)
	odsp1 := "/tmp/sheet_rt1.ods";
	odsp2 := "/tmp/sheet_rt2.ods";
	err := save_ods(b, odsp1);
	if(err != nil){
		sys->fprint(sys->fildes(2), "wm/sheet: ODS export failed: %s\n", err);
		raise "fail:ods_export";
	}
	(ob1, lerr) := load_book(odsp1);
	sys->remove(odsp1);
	if(lerr != nil || ob1 == nil){
		sys->fprint(sys->fildes(2), "wm/sheet: ODS re-import failed: %s\n", lerr);
		raise "fail:ods_import";
	}
	if(len ob1.sheets != len b.sheets){
		sys->fprint(sys->fildes(2), "wm/sheet: ODS sheet count mismatch (%d vs %d)\n", len ob1.sheets, len b.sheets);
		raise "fail:ods_sheets";
	}
	ods_chk := 0;
	ods_bad := 0;
	for(si := 0; si < len b.sheets; si++){
		(c, m) := compare_sheet_disp(b.sheets[si], ob1.sheets[si], "ODS1");
		ods_chk += c;
		ods_bad += m;
	}
	# Second hop: export imported ODS again and re-import
	err = save_ods(ob1, odsp2);
	if(err != nil){
		sys->fprint(sys->fildes(2), "wm/sheet: ODS 2nd export failed: %s\n", err);
		raise "fail:ods_export2";
	}
	(ob2, lerr2) := load_book(odsp2);
	sys->remove(odsp2);
	if(lerr2 != nil || ob2 == nil){
		sys->fprint(sys->fildes(2), "wm/sheet: ODS 2nd re-import failed: %s\n", lerr2);
		raise "fail:ods_import2";
	}
	for(si = 0; si < len b.sheets; si++){
		(nil, m) := compare_sheet_disp(b.sheets[si], ob2.sheets[si], "ODS2");
		ods_bad += m;
	}
	sys->print("Round-trip ODS (2x): verified %d cells across %d sheets: %d mismatches\n",
		ods_chk, len b.sheets, ods_bad);

	# 2. CSV round-trip on first populated sheet (prefer 'Inputs and quick look outputs' if present)
	csv_si := findsheet(b, "Inputs and quick look outputs");
	if(csv_si < 0) csv_si = 0;
	csvp := "/tmp/sheet_rt.csv";
	err = save_csv(b, csv_si, csvp);
	if(err != nil){
		sys->fprint(sys->fildes(2), "wm/sheet: CSV export failed: %s\n", err);
		raise "fail:csv_export";
	}
	(cb, clerr) := load_book(csvp);
	sys->remove(csvp);
	if(clerr != nil || cb == nil || len cb.sheets == 0){
		sys->fprint(sys->fildes(2), "wm/sheet: CSV re-import failed: %s\n", clerr);
		raise "fail:csv_import";
	}
	(csv_chk, csv_bad) := compare_sheet_disp(b.sheets[csv_si], cb.sheets[0], "CSV");
	sys->print("Round-trip CSV (%s): verified %d cells: %d mismatches\n",
		b.sheets[csv_si].name, csv_chk, csv_bad);

	# 3. Native .s9 round-trip
	s9p := "/tmp/sheet_rt.s9";
	err = save_s9(b, s9p);
	if(err != nil){
		sys->fprint(sys->fildes(2), "wm/sheet: S9 save failed: %s\n", err);
		raise "fail:s9_save";
	}
	(sb, slerr) := load_book(s9p);
	sys->remove(s9p);
	if(slerr != nil || sb == nil || len sb.sheets != len b.sheets){
		sys->fprint(sys->fildes(2), "wm/sheet: S9 reload failed: %s\n", slerr);
		raise "fail:s9_load";
	}
	s9_chk := 0;
	s9_bad := 0;
	for(si = 0; si < len b.sheets; si++){
		(c, m) := compare_sheet_disp(b.sheets[si], sb.sheets[si], "S9");
		s9_chk += c;
		s9_bad += m;
	}
	sys->print("Round-trip S9: verified %d cells across %d sheets: %d mismatches\n",
		s9_chk, len b.sheets, s9_bad);

	if(ods_chk == 0 || csv_chk == 0 || s9_chk == 0 || ods_bad > 0 || csv_bad > 0 || s9_bad > 0){
		sys->fprint(sys->fildes(2), "wm/sheet: round-trip verification FAILED\n");
		raise "fail:roundtrip";
	}
}

# ---------------------------------------------------------------------------
# Interactive wmclient GUI
# ---------------------------------------------------------------------------

TBAR_H: con 36;
FBAR_H: con 32;
BAR_H:  con 68;
TAB_H:  con 30;
HDR_H:  con 26;
ROW_H:  con 26;
ROWH_W: con 48;
SB_W:   con 12;

c_bg, c_herobg, c_hdr, c_altrow, c_grid, c_border, c_text, c_muted, c_red, c_amber, c_sel, c_selbg, c_rngbg, c_tab, c_tabact, c_editbg, c_sb, c_thumb: ref Image;
cur_book: ref Book;
cur_sidx := 0;
bufimg: ref Image;
bufw, bufh: int;
prev_sheet, prev_top_r, prev_left_c, prev_cur_r, prev_cur_c: int;
font, uifont, hdrfont, smfont: ref Font;
charw: int;

# Open / Save (.s9 / .csv) toolbar & file picker state
FileEnt: adt {
	name: string;
	is_dir: int;
};
UndoOp: adt {
	sidx, r, c: int;
	old_raw, new_raw: string;
};
r_new, r_import, r_open, r_save, r_export, r_scen, r_cmp, r_syncspend, r_addsheet: Rect;
r_dlg_box, r_dlg_home, r_dlg_tmp, r_dlg_root, r_dlg_ok, r_dlg_cancel, r_dlg_list, r_dlg_ods, r_dlg_csv: Rect;
r_sc_new, r_sc_clone, r_sc_ren, r_sc_del, r_sc_cmp, r_sc_close: Rect;
dlg_mode := 0;		# 0=none, 1=open (.s9), 2=save (.s9), 3=export (.ods/.csv), 4=import (.ods/.csv), 5=scenarios
export_fmt := 0;	# 0=.ods, 1=.csv
scen_action := 0;	# 0=browse, 1=new, 2=clone, 3=rename
compare_mode := 0;
cmp_scroll := 0;
CmpRow: adt {
	is_hdr:   int;
	is_input: int;
	sidx:     int;
	r:        int;
	c:        int;
	label:    string;
	vals:     array of string;
};
cmp_rows: array of ref CmpRow;
dlg_buf := "";
dlg_dir := "/usr/inferno";
dlg_ents: array of ref FileEnt;
dlg_scroll := 0;
bar_notice := "";

# Range selection, formula cursor, undo/redo, find, tab rename, col resize
sel_anc_r := 0;
sel_anc_c := 0;
edit_cur := 0;
undo_stk: list of ref UndoOp;
redo_stk: list of ref UndoOp;
find_mode := 0;
find_buf := "";
ren_mode := 0;
ren_sheet := 0;
ren_buf := "";
last_tab_click_ms := 0;
last_tab_click_idx := -1;
last_div_click_ms := 0;
last_div_click_col := -1;
resize_col := -1;
resize_start_x := 0;
resize_orig_w := 0;

initcolors(d: ref Display)
{
	c_bg     = d.white;
	c_herobg = d.color(int 16rf8fafcff);
	c_hdr    = d.color(int 16rf1f5f9ff);
	c_altrow = d.color(int 16rfafafaff);
	c_grid   = d.color(int 16re4e4e7ff);
	c_border = d.color(int 16rd4d4d8ff);
	c_text   = d.color(int 16r09090bff);
	c_muted  = d.color(int 16r71717aff);
	c_red    = d.color(int 16rdc2626ff);
	c_amber  = d.color(int 16rd97706ff);
	c_sel    = d.color(int 16r2563ebff);
	c_selbg  = d.color(int 16rdbeafeff);
	c_rngbg  = d.color(int 16reff6ffff);
	c_tab    = d.color(int 16rf4f4f5ff);
	c_tabact = d.white;
	c_editbg = d.color(int 16rfef3c7ff);
	c_sb     = d.color(int 16rf4f4f5ff);
	c_thumb  = d.color(int 16rd4d4d8ff);
	bufimg   = nil;
	bufw     = 0;
	bufh     = 0;
	prev_sheet = -1;
	prev_top_r = -1;
	prev_left_c = -1;
	prev_cur_r = -1;
	prev_cur_c = -1;
	font     = Font.open(d, "/fonts/vera/vera/vera.14.font");
	if(font == nil)
		font = Font.open(d, "/fonts/pelm/unicode.8.font");
	uifont   = Font.open(d, "/fonts/vera/verabd/verabd.14.font");
	if(uifont == nil)
		uifont = font;
	hdrfont  = Font.open(d, "/fonts/vera/verabd/verabd.12.font");
	if(hdrfont == nil)
		hdrfont = uifont;
	smfont   = Font.open(d, "/fonts/vera/vera/vera.12.font");
	if(smfont == nil)
		smfont = font;
	charw = 8;
	if(font != nil){
		cw := font.width("0");
		if(cw > 0) charw = cw;
	}
}

autofit_sheet(sh: ref Sheet)
{
	if(font == nil || hdrfont == nil)
		return;
	nc := sh.ncols;
	if(nc < 12) nc = 12;
	sh.colw = array[nc] of int;
	maxcap := 440;
	if(sh.ncols <= 1)
		maxcap = 1400;

	sheet_has_data := 0;
	for(c := 0; c < nc; c++){
		best := 0;
		has_data := 0;
		for(r := 0; r < sh.nrows; r++){
			if(sh.rows[r] != nil && c < len sh.rows[r] && sh.rows[r][c] != nil){
				s := sh.rows[r][c].disp;
				if(len s > 0){
					has_data = 1;
					sheet_has_data = 1;
					w := font.width(s) + 20;
					if(w > best) best = w;
				}
			}
		}
		if(!has_data){
			sh.colw[c] = 104;
		}else{
			minw := hdrfont.width(colname(c)) + 28;
			if(minw < 64) minw = 64;
			if(best < minw) best = minw;
			if(best > maxcap) best = maxcap;
			sh.colw[c] = best;
		}
	}
	# Narrow left margin column only when col A is completely empty on a populated multi-column sheet
	if(sheet_has_data && sh.ncols > 1 && sh.colw[0] == 104){
		c0_empty := 1;
		for(r := 0; r < sh.nrows; r++){
			if(sh.rows[r] != nil && len sh.rows[r] > 0 && sh.rows[r][0] != nil && len sh.rows[r][0].disp > 0){
				c0_empty = 0;
				break;
			}
		}
		if(c0_empty)
			sh.colw[0] = 36;
	}
}

colwidth(sh: ref Sheet, c: int): int
{
	if(sh.colw == nil && font != nil && hdrfont != nil)
		autofit_sheet(sh);
	if(sh.colw != nil && c >= 0 && c < len sh.colw && sh.colw[c] > 0)
		return sh.colw[c];
	return 104;
}

set_colwidth(sh: ref Sheet, c, w: int)
{
	if(c < 0) return;
	if(w < 32) w = 32;
	if(w > 2000) w = 2000;
	if(sh.colw == nil && font != nil && hdrfont != nil)
		autofit_sheet(sh);
	if(sh.colw == nil || c >= len sh.colw){
		nw := c + 16;
		a := array[nw] of int;
		if(sh.colw != nil) a[0:] = sh.colw;
		sh.colw = a;
	}
	sh.colw[c] = w;
}

autofit_col(sh: ref Sheet, c: int)
{
	if(font == nil || hdrfont == nil)
		return;
	best := hdrfont.width(colname(c)) + 28;
	if(best < 64) best = 64;
	for(r := 0; r < sh.nrows; r++){
		if(sh.rows[r] != nil && c < len sh.rows[r] && sh.rows[r][c] != nil){
			s := sh.rows[r][c].disp;
			if(len s > 0){
				w := font.width(s) + 20;
				if(w > best) best = w;
			}
		}
	}
	if(best > 1600) best = 1600;
	set_colwidth(sh, c, best);
}

sel_bounds(sh: ref Sheet): (int, int, int, int)
{
	r0 := sel_anc_r; r1 := sh.cur_r;
	if(r0 > r1){ t := r0; r0 = r1; r1 = t; }
	c0 := sel_anc_c; c1 := sh.cur_c;
	if(c0 > c1){ t := c0; c0 = c1; c1 = t; }
	return (r0, c0, r1, c1);
}

in_sel(sh: ref Sheet, r, c: int): int
{
	(r0, c0, r1, c1) := sel_bounds(sh);
	return r >= r0 && r <= r1 && c >= c0 && c <= c1;
}

cell_color(cl: ref Cell): ref Image
{
	if(cl == nil) return c_text;
	if(cl.val.kind == VERR || cl.val.kind == VNA)
		return c_red;
	if(cl.val.kind == VNUM && cl.val.num < 0.0)
		return c_red;
	return c_text;
}

find_name_for_cell(b: ref Book, sidx, r, c: int): string
{
	for(nl := b.names; nl != nil; nl = tl nl){
		nr := hd nl;
		if(nr.sheetidx == sidx && nr.row == r && nr.col == c)
			return nr.name;
	}
	return "";
}

clipstr(s: string, maxw: int): string
{
	if(len s == 0 || maxw <= 0)
		return "";
	maxc := maxw / charw;
	if(maxc <= 0)
		return "";
	if(len s <= maxc)
		return s;
	return s[0:maxc];
}

draw_single_cell(img: ref Image, sh: ref Sheet, ri, ci, rows_y0, grid_y1, grid_x1: int): Rect
{
	empty := Rect((0, 0), (0, 0));
	if(ri < sh.top_r || ci < sh.left_c)
		return empty;
	y := rows_y0 + (ri - sh.top_r) * ROW_H;
	if(y >= grid_y1)
		return empty;
	y1 := y + ROW_H;
	if(y1 > grid_y1) y1 = grid_y1;

	x := ROWH_W;
	for(c := sh.left_c; c < ci && x < grid_x1; c++)
		x += colwidth(sh, c);
	if(x >= grid_x1)
		return empty;
	cw := colwidth(sh, ci);
	x1 := x + cw;
	if(x1 > grid_x1) x1 = grid_x1;

	sel := (ri == sh.cur_r && ci == sh.cur_c);
	inrng := in_sel(sh, ri, ci);
	ovd := is_overridden(cur_book, cur_sidx, ri, ci);
	if(sel)
		img.draw(Rect((x, y), (x1, y1)), c_selbg, nil, (0, 0));
	else if(inrng)
		img.draw(Rect((x, y), (x1, y1)), c_rngbg, nil, (0, 0));
	else if(ovd)
		img.draw(Rect((x, y), (x1, y1)), c_editbg, nil, (0, 0));
	else if(ri % 2 == 1)
		img.draw(Rect((x, y), (x1, y1)), c_altrow, nil, (0, 0));
	else
		img.draw(Rect((x, y), (x1, y1)), c_bg, nil, (0, 0));
	if(ovd && x1 - x > 8)
		img.draw(Rect((x1 - 5, y + 1), (x1 - 1, y + 5)), c_amber, nil, (0, 0));

	if(ri >= 0 && ri < sh.nrows){
		row := sh.rows[ri];
		if(row != nil && ci < len row && row[ci] != nil){
			cl := row[ci];
			s := cl.disp;
			if(len s > 0){
				cs := clipstr(s, (x1 - x) - 8);
				if(len cs > 0){
					fg := cell_color(cl);
					ty := y + (ROW_H - font.height) / 2;
					if(cl.val.kind == VNUM){
						tx := x1 - font.width(cs) - 6;
						if(tx < x + 5) tx = x + 5;
						img.text((tx, ty), fg, (0, 0), font, cs);
					}else{
						img.text((x + 5, ty), fg, (0, 0), font, cs);
					}
				}
			}
		}
	}

	img.draw(Rect((x, y), (x + 1, y1)), c_grid, nil, (0, 0));
	img.draw(Rect((x, y1 - 1), (x1, y1)), c_grid, nil, (0, 0));
	if(sel)
		img.border(Rect((x, y), (x1, y1)), 2, c_sel, (0, 0));
	return Rect((x, y), (x1, y1));
}

draw_row_band(img: ref Image, sh: ref Sheet, ri, y, y1, grid_x1, draw_vlines: int)
{
	(sr0, nil, sr1, nil) := sel_bounds(sh);
	row_act := (ri >= sr0 && ri <= sr1);
	# Row header
	if(row_act)
		img.draw(Rect((0, y), (ROWH_W, y1)), c_selbg, nil, (0, 0));
	else
		img.draw(Rect((0, y), (ROWH_W, y1)), c_hdr, nil, (0, 0));
	rlbl := string (ri + 1);
	rtx := ROWH_W - hdrfont.width(rlbl) - 6;
	if(rtx < 4) rtx = 4;
	rty := y + (ROW_H - hdrfont.height) / 2;
	if(row_act)
		img.text((rtx, rty), c_sel, (0, 0), hdrfont, rlbl);
	else
		img.text((rtx, rty), c_muted, (0, 0), hdrfont, rlbl);

	# Clear row cells area in one draw call (zebra striping)
	rbg := c_bg;
	if(ri % 2 == 1) rbg = c_altrow;
	img.draw(Rect((ROWH_W, y), (grid_x1, y1)), rbg, nil, (0, 0));

	row: array of ref Cell;
	if(ri >= 0 && ri < sh.nrows)
		row = sh.rows[ri];

	x := ROWH_W;
	for(c := sh.left_c; c < sh.ncols + 5 && x < grid_x1; c++){
		cw := colwidth(sh, c);
		x1 := x + cw;
		if(x1 > grid_x1) x1 = grid_x1;

		ovd := is_overridden(cur_book, cur_sidx, ri, c);
		if(ri == sh.cur_r && c == sh.cur_c)
			img.draw(Rect((x + 1, y + 1), (x1, y1)), c_selbg, nil, (0, 0));
		else if(in_sel(sh, ri, c))
			img.draw(Rect((x + 1, y + 1), (x1, y1)), c_rngbg, nil, (0, 0));
		else if(ovd)
			img.draw(Rect((x + 1, y + 1), (x1, y1)), c_editbg, nil, (0, 0));
		if(ovd && x1 - x > 8)
			img.draw(Rect((x1 - 5, y + 1), (x1 - 1, y + 5)), c_amber, nil, (0, 0));

		if(row != nil && c < len row && row[c] != nil){
			cl := row[c];
			s := cl.disp;
			if(len s > 0){
				cs := clipstr(s, (x1 - x) - 8);
				if(len cs > 0){
					fg := cell_color(cl);
					ty := y + (ROW_H - font.height) / 2;
					if(cl.val.kind == VNUM){
						tx := x1 - font.width(cs) - 6;
						if(tx < x + 5) tx = x + 5;
						img.text((tx, ty), fg, (0, 0), font, cs);
					}else{
						img.text((x + 5, ty), fg, (0, 0), font, cs);
					}
				}
			}
		}

		if(draw_vlines)
			img.draw(Rect((x, y), (x + 1, y1)), c_grid, nil, (0, 0));
		if(ri == sh.cur_r && c == sh.cur_c)
			img.border(Rect((x, y), (x1, y1)), 2, c_sel, (0, 0));

		x += cw;
	}
	img.draw(Rect((0, y1 - 1), (grid_x1, y1)), c_grid, nil, (0, 0));
}

draw_col_band(img: ref Image, sh: ref Sheet, c0, c1_excl, x_start, grid_y0, rows_y0, grid_y1, grid_x1, vis_rows: int)
{
	if(x_start >= grid_x1 || c0 >= c1_excl)
		return;
	x_end := x_start;
	for(c := c0; c < c1_excl && x_end < grid_x1; c++)
		x_end += colwidth(sh, c);
	if(x_end > grid_x1) x_end = grid_x1;

	# Clear header & cells area for this column band
	img.draw(Rect((x_start, grid_y0), (x_end, rows_y0)), c_hdr, nil, (0, 0));
	img.draw(Rect((x_start, rows_y0), (x_end, grid_y1)), c_bg, nil, (0, 0));

	(nil, sc0, nil, sc1) := sel_bounds(sh);
	# Draw column headers + cell contents
	x := x_start;
	for(c = c0; c < c1_excl && x < grid_x1; c++){
		cw := colwidth(sh, c);
		x1 := x + cw;
		if(x1 > grid_x1) x1 = grid_x1;

		col_act := (c >= sc0 && c <= sc1);
		if(col_act)
			img.draw(Rect((x + 1, grid_y0), (x1, rows_y0)), c_selbg, nil, (0, 0));
		cn := colname(c);
		tx := x + (cw - hdrfont.width(cn)) / 2;
		if(tx < x + 2) tx = x + 2;
		hty := grid_y0 + (HDR_H - hdrfont.height) / 2;
		if(col_act)
			img.text((tx, hty), c_sel, (0, 0), hdrfont, cn);
		else
			img.text((tx, hty), c_muted, (0, 0), hdrfont, cn);

		for(ri := sh.top_r; ri < sh.top_r + vis_rows; ri++){
			y := rows_y0 + (ri - sh.top_r) * ROW_H;
			if(y >= grid_y1) break;
			y1 := y + ROW_H;
			if(y1 > grid_y1) y1 = grid_y1;

			if(ri == sh.cur_r && c == sh.cur_c)
				img.draw(Rect((x + 1, y + 1), (x1, y1)), c_selbg, nil, (0, 0));
			else if(in_sel(sh, ri, c))
				img.draw(Rect((x + 1, y + 1), (x1, y1)), c_rngbg, nil, (0, 0));
			else if(ri % 2 == 1)
				img.draw(Rect((x + 1, y), (x1, y1)), c_altrow, nil, (0, 0));

			if(ri >= 0 && ri < sh.nrows){
				row := sh.rows[ri];
				if(row != nil && c < len row && row[c] != nil){
					cl := row[c];
					s := cl.disp;
					if(len s > 0){
						cs := clipstr(s, (x1 - x) - 8);
						if(len cs > 0){
							fg := cell_color(cl);
							ty := y + (ROW_H - font.height) / 2;
							if(cl.val.kind == VNUM){
								ttx := x1 - font.width(cs) - 6;
								if(ttx < x + 5) ttx = x + 5;
								img.text((ttx, ty), fg, (0, 0), font, cs);
							}else{
								img.text((x + 5, ty), fg, (0, 0), font, cs);
							}
						}
					}
				}
			}

			if(ri == sh.cur_r && c == sh.cur_c)
				img.border(Rect((x, y), (x1, y1)), 2, c_sel, (0, 0));
		}

		img.draw(Rect((x, grid_y0), (x + 1, grid_y1)), c_grid, nil, (0, 0));
		x += cw;
	}

	# Horizontal grid lines across the band
	img.draw(Rect((x_start, rows_y0 - 1), (x_end, rows_y0)), c_border, nil, (0, 0));
	for(ri := sh.top_r; ri < sh.top_r + vis_rows; ri++){
		y1 := rows_y0 + (ri - sh.top_r + 1) * ROW_H;
		if(y1 > grid_y1) break;
		img.draw(Rect((x_start, y1 - 1), (x_end, y1)), c_grid, nil, (0, 0));
	}
}

draw_scrollbars(img: ref Image, sh: ref Sheet, w, h, grid_y0, grid_y1, grid_x1, vis_rows: int)
{
	# Vertical scrollbar (right edge)
	img.draw(Rect((grid_x1, grid_y0), (w, grid_y1)), c_sb, nil, (0, 0));
	img.draw(Rect((grid_x1, grid_y0), (grid_x1 + 1, grid_y1)), c_grid, nil, (0, 0));
	tot_r := sh.nrows;
	if(tot_r < 1) tot_r = 1;
	vsb_h := grid_y1 - grid_y0;
	if(vsb_h > 20){
		th := (vis_rows * vsb_h) / tot_r;
		if(th < 24) th = 24;
		if(th > vsb_h) th = vsb_h;
		ty := grid_y0 + (sh.top_r * (vsb_h - th)) / tot_r;
		if(ty + th > grid_y1) ty = grid_y1 - th;
		img.draw(Rect((grid_x1 + 2, ty), (w - 2, ty + th)), c_thumb, nil, (0, 0));
	}

	# Horizontal scrollbar (above tab bar)
	img.draw(Rect((0, grid_y1), (w, grid_y1 + SB_W)), c_sb, nil, (0, 0));
	img.draw(Rect((0, grid_y1), (w, grid_y1 + 1)), c_grid, nil, (0, 0));
	tot_c := sh.ncols;
	if(tot_c < 1) tot_c = 1;
	hsb_w := grid_x1;
	if(hsb_w > 20){
		vis_c := (grid_x1 - ROWH_W) / 124;
		if(vis_c < 1) vis_c = 1;
		tw := (vis_c * hsb_w) / tot_c;
		if(tw < 28) tw = 28;
		if(tw > hsb_w) tw = hsb_w;
		tx := (sh.left_c * (hsb_w - tw)) / tot_c;
		if(tx + tw > grid_x1) tx = grid_x1 - tw;
		img.draw(Rect((tx, grid_y1 + 2), (tx + tw, grid_y1 + SB_W - 2)), c_thumb, nil, (0, 0));
	}
}

default_s9_path(cur: string): string
{
	if(cur == nil || cur == "")
		return "/usr/inferno/sheet.s9";
	n := len cur;
	if(n >= 3 && cur[n-3:] == ".s9")
		return cur;
	if(n >= 4 && cur[n-4:] == ".ods")
		return cur[0:n-4] + ".s9";
	return cur + ".s9";
}

dir_of_path(p: string): string
{
	for(i := len p - 1; i > 0; i--)
		if(p[i] == '/')
			return p[0:i];
	return "/";
}

is_s9_file(name: string): int
{
	ln := tolower(name);
	n := len ln;
	if(n >= 3 && ln[n-3:] == ".s9")
		return 1;
	return 0;
}

is_import_file(name: string): int
{
	ln := tolower(name);
	n := len ln;
	if(n >= 4 && (ln[n-4:] == ".ods" || ln[n-4:] == ".csv"))
		return 1;
	return 0;
}

is_csv_file(name: string): int
{
	ln := tolower(name);
	n := len ln;
	if(n >= 4 && ln[n-4:] == ".csv")
		return 1;
	return 0;
}

dlg_match_file(name: string): int
{
	if(dlg_mode == 4 || dlg_mode == 3)
		return is_import_file(name);
	return is_s9_file(name);
}

load_dlg_dir(dir: string)
{
	if(readdir == nil)
		return;
	(ds, n) := readdir->init(dir, Readdir->NAME);
	if(n < 0)
		return;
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
		else if(dlg_match_file(d.name))
			acc = ref FileEnt(d.name, 0) :: acc;
	}
	cnt := len acc;
	dlg_ents = array[cnt] of ref FileEnt;
	for(i = cnt - 1; i >= 0; i--){
		dlg_ents[i] = hd acc;
		acc = tl acc;
	}
}

draw_bar_btn(img: ref Image, x, y: int, label: string, active: int): Rect
{
	pad := 9;
	tw := hdrfont.width(label);
	bh := 24;
	bw := tw + pad * 2;
	r := Rect((x, y), (x + bw, y + bh));
	bg := c_tabact;
	bdr := c_border;
	fg := c_text;
	if(active == 2){
		bg = c_sel;
		bdr = c_sel;
		fg = c_bg;
	}else if(active == 1){
		bg = c_selbg;
		bdr = c_sel;
		fg = c_sel;
	}
	img.draw(r, bg, nil, (0, 0));
	img.border(r, 1, bdr, (0, 0));
	img.text((x + pad, y + (bh - hdrfont.height) / 2), fg, (0, 0), hdrfont, label);
	return r;
}

base_of_path(p: string): string
{
	for(i := len p - 1; i >= 0; i--)
		if(p[i] == '/')
			return p[i+1:];
	return p;
}

strip_ext(name: string): string
{
	ln := tolower(name);
	n := len ln;
	if(n >= 3 && ln[n-3:] == ".s9")
		return name[0:n-3];
	if(n >= 4 && (ln[n-4:] == ".ods" || ln[n-4:] == ".csv"))
		return name[0:n-4];
	return name;
}

strip_s9(name: string): string
{
	return strip_ext(name);
}

resolve_dlg_path(dir, name: string): string
{
	name = trim(name);
	if(len name == 0)
		return "";
	if(name[0] == '/')
		return name;
	if(dir == "/")
		return "/" + name;
	return dir + "/" + name;
}

draw_open_picker(img: ref Image, w, h: int)
{
	if(dlg_mode == 0)
		return;
	pw := 520;
	if(pw > w - 32) pw = w - 32;
	ph := 390;
	if(ph > h - BAR_H - 32) ph = h - BAR_H - 32;
	if(pw < 260 || ph < 180)
		return;
	px := (w - pw) / 2;
	py := BAR_H + ((h - BAR_H) - ph) / 2;
	if(py < BAR_H + 8) py = BAR_H + 8;

	r_dlg_box = Rect((px, py), (px + pw, py + ph));
	# Subtle drop shadow
	img.draw(Rect((px + 4, py + 4), (px + pw + 4, py + ph + 4)), c_grid, nil, (0, 0));
	img.draw(r_dlg_box, c_tabact, nil, (0, 0));
	img.border(r_dlg_box, 2, c_sel, (0, 0));

	# Title bar
	img.draw(Rect((px + 2, py + 2), (px + pw - 2, py + 34)), c_sel, nil, (0, 0));
	title := "Open Workbook (.s9)";
	if(dlg_mode == 2)
		title = "Save Workbook As (.s9)";
	else if(dlg_mode == 3)
		title = "Export Workbook (.ods / .csv)";
	else if(dlg_mode == 4)
		title = "Import Workbook (.ods / .csv)";
	img.text((px + 12, py + 10), c_tabact, (0, 0), uifont, title);

	# Folder strip with quick-jump pills
	fy := py + 34;
	img.draw(Rect((px + 2, fy), (px + pw - 2, fy + 36)), c_hdr, nil, (0, 0));
	img.draw(Rect((px + 2, fy + 35), (px + pw - 2, fy + 36)), c_grid, nil, (0, 0));
	r_dlg_home = draw_bar_btn(img, px + 8, fy + 5, "Home", dlg_dir == "/usr/inferno");
	r_dlg_tmp  = draw_bar_btn(img, r_dlg_home.max.x + 6, fy + 5, "/tmp", dlg_dir == "/tmp");
	r_dlg_root = draw_bar_btn(img, r_dlg_tmp.max.x + 6, fy + 5, "/", dlg_dir == "/");
	dir_x := r_dlg_root.max.x + 10;
	if(px + pw - dir_x > 60)
		img.text((dir_x, fy + 10), c_text, (0, 0), uifont, clipstr(dlg_dir, px + pw - dir_x - 10));

	# File list area
	ly0 := fy + 38;
	bot_panel_h := 88;
	ly1 := py + ph - bot_panel_h;
	r_dlg_list = Rect((px + 2, ly0), (px + pw - 2, ly1));
	img.draw(r_dlg_list, c_bg, nil, (0, 0));

	row_h := 26;
	ly := ly0 - dlg_scroll;
	if(dlg_ents != nil){
		for(i := 0; i < len dlg_ents; i++){
			fe := dlg_ents[i];
			if(ly >= ly0 && ly + row_h <= ly1){
				img.draw(Rect((px + 8, ly + row_h - 1), (px + pw - 8, ly + row_h)), c_hdr, nil, (0, 0));
				lbl := fe.name;
				col := c_text;
				if(fe.is_dir){ lbl += "/"; col = c_sel; }
				img.text((px + 14, ly + 5), col, (0, 0), uifont, clipstr(lbl, pw - 28));
			}
			ly += row_h;
		}
	}

	# Bottom panel: File name input + Cancel / Save(Open) buttons
	img.draw(Rect((px + 2, ly1), (px + pw - 2, py + ph - 2)), c_hdr, nil, (0, 0));
	img.draw(Rect((px + 2, ly1), (px + pw - 2, ly1 + 1)), c_grid, nil, (0, 0));

	img.text((px + 12, ly1 + 12), c_text, (0, 0), uifont, "File name:");
	in_x := px + 12 + uifont.width("File name:") + 8;
	in_x1 := px + pw - 12;
	if(dlg_mode == 2){
		ext_w := uifont.width(".s9") + 8;
		in_x1 -= ext_w;
		img.text((in_x1 + 6, ly1 + 12), c_text, (0, 0), uifont, ".s9");
	}else if(dlg_mode == 3){
		csv_w := hdrfont.width(".csv") + 18;
		ods_w := hdrfont.width(".ods") + 18;
		r_dlg_csv = draw_bar_btn(img, in_x1 - csv_w, ly1 + 9, ".csv", export_fmt == 1);
		r_dlg_ods = draw_bar_btn(img, r_dlg_csv.min.x - 4 - ods_w, ly1 + 9, ".ods", export_fmt == 0);
		in_x1 = r_dlg_ods.min.x - 8;
	}
	in_r := Rect((in_x, ly1 + 7), (in_x1, ly1 + 35));
	img.draw(in_r, c_tabact, nil, (0, 0));
	img.border(in_r, 2, c_sel, (0, 0));
	shown := dlg_buf + "_";
	# Show tail of filename if longer than input box
	in_w := in_r.dx() - 14;
	while(len shown > 1 && uifont.width(shown) > in_w)
		shown = shown[1:];
	img.text((in_r.min.x + 7, in_r.min.y + 6), c_text, (0, 0), uifont, shown);

	ok_lbl := "Open";
	if(dlg_mode == 2) ok_lbl = "Save";
	else if(dlg_mode == 3) ok_lbl = "Export";
	else if(dlg_mode == 4) ok_lbl = "Import";
	ok_w := uifont.width(ok_lbl) + 24;
	can_w := uifont.width("Cancel") + 20;
	btn_y := py + ph - 38;
	r_dlg_ok = draw_bar_btn(img, px + pw - 12 - ok_w, btn_y, ok_lbl, 1);
	r_dlg_cancel = draw_bar_btn(img, r_dlg_ok.min.x - 8 - can_w, btn_y, "Cancel", 0);

	hint := "Enter: confirm   Esc: cancel   Ctrl+U: clear";
	if(r_dlg_cancel.min.x - (px + 12) > uifont.width(hint) + 8)
		img.text((px + 12, btn_y + 6), c_text, (0, 0), uifont, hint);
}

draw_scen_modal(img: ref Image, b: ref Book, w, h: int)
{
	if(dlg_mode != 5)
		return;
	pw := 540;
	if(pw > w - 32) pw = w - 32;
	ph := 380;
	if(ph > h - BAR_H - 32) ph = h - BAR_H - 32;
	if(pw < 280 || ph < 200)
		return;
	px := (w - pw) / 2;
	py := BAR_H + ((h - BAR_H) - ph) / 2;
	if(py < BAR_H + 8) py = BAR_H + 8;

	r_dlg_box = Rect((px, py), (px + pw, py + ph));
	img.draw(Rect((px + 4, py + 4), (px + pw + 4, py + ph + 4)), c_grid, nil, (0, 0));
	img.draw(r_dlg_box, c_tabact, nil, (0, 0));
	img.border(r_dlg_box, 2, c_sel, (0, 0));

	# Title bar
	img.draw(Rect((px + 2, py + 2), (px + pw - 2, py + 34)), c_sel, nil, (0, 0));
	img.text((px + 12, py + 10), c_tabact, (0, 0), uifont, "Scenarios (Shared Formulas + Sparse Input Overlays)");

	# Action buttons strip
	fy := py + 34;
	img.draw(Rect((px + 2, fy), (px + pw - 2, fy + 36)), c_hdr, nil, (0, 0));
	img.draw(Rect((px + 2, fy + 35), (px + pw - 2, fy + 36)), c_border, nil, (0, 0));
	r_sc_new   = draw_bar_btn(img, px + 8, fy + 6, "+ New", scen_action == 1);
	r_sc_clone = draw_bar_btn(img, r_sc_new.max.x + 6, fy + 6, "Clone", scen_action == 2);
	r_sc_ren   = draw_bar_btn(img, r_sc_clone.max.x + 6, fy + 6, "Rename", scen_action == 3);
	r_sc_del   = draw_bar_btn(img, r_sc_ren.max.x + 6, fy + 6, "Delete", 0);
	r_sc_cmp   = draw_bar_btn(img, r_sc_del.max.x + 6, fy + 6, "Compare", compare_mode);
	clw := hdrfont.width("Close") + 18;
	r_sc_close = draw_bar_btn(img, px + pw - 8 - clw, fy + 6, "Close", 0);

	# Scenario list
	ly0 := fy + 38;
	bot_h := 56;
	if(scen_action != 0) bot_h = 84;
	ly1 := py + ph - bot_h;
	r_dlg_list = Rect((px + 2, ly0), (px + pw - 2, ly1));
	img.draw(r_dlg_list, c_bg, nil, (0, 0));

	row_h := 30;
	ly := ly0;
	if(b.scenarios != nil){
		for(i := 0; i < len b.scenarios; i++){
			sc := b.scenarios[i];
			if(sc == nil) continue;
			if(ly + row_h <= ly1){
				rr := Rect((px + 6, ly + 2), (px + pw - 6, ly + row_h - 2));
				if(i == b.cur_scen){
					img.draw(rr, c_selbg, nil, (0, 0));
					img.border(rr, 1, c_sel, (0, 0));
				}else{
					img.draw(Rect((px + 8, ly + row_h - 1), (px + pw - 8, ly + row_h)), c_hdr, nil, (0, 0));
				}
				tag := "";
				if(i == 0) tag = "Base model (shared formulas)";
				else tag = sys->sprint("%d override(s)", len sc.overrides);
				lbl := sys->sprint("%d. %s", i, sc.name);
				fg := c_text;
				if(i == b.cur_scen) fg = c_sel;
				img.text((px + 14, ly + (row_h - uifont.height) / 2), fg, (0, 0), uifont, clipstr(lbl, pw - 190));
				tw := smfont.width(tag);
				img.text((px + pw - 16 - tw, ly + (row_h - smfont.height) / 2), c_muted, (0, 0), smfont, tag);
			}
			ly += row_h;
		}
	}

	# Bottom panel: inline name prompt (when creating/cloning/renaming) or help hints
	img.draw(Rect((px + 2, ly1), (px + pw - 2, py + ph - 2)), c_hdr, nil, (0, 0));
	img.draw(Rect((px + 2, ly1), (px + pw - 2, ly1 + 1)), c_border, nil, (0, 0));
	if(scen_action != 0){
		plbl := "New scenario:";
		if(scen_action == 2) plbl = "Clone as:";
		else if(scen_action == 3) plbl = "Rename to:";
		img.text((px + 12, ly1 + 14), c_text, (0, 0), uifont, plbl);
		in_x := px + 12 + uifont.width(plbl) + 8;
		in_r := Rect((in_x, ly1 + 8), (px + pw - 12, ly1 + 36));
		img.draw(in_r, c_tabact, nil, (0, 0));
		img.border(in_r, 2, c_sel, (0, 0));
		shown := dlg_buf + "_";
		while(len shown > 1 && uifont.width(shown) > in_r.dx() - 14)
			shown = shown[1:];
		img.text((in_r.min.x + 7, in_r.min.y + 6), c_text, (0, 0), uifont, shown);
		img.text((px + 12, ly1 + 48), c_muted, (0, 0), smfont, "Enter: confirm   Esc: cancel   Ctrl+U: clear");
	}else{
		img.text((px + 12, ly1 + 12), c_muted, (0, 0), smfont, "Click a scenario to switch. Value edits record overrides; formula edits update Base.");
		img.text((px + 12, ly1 + 32), c_muted, (0, 0), smfont, "Shortcuts: Ctrl+P Scenarios   Ctrl+] Next scenario   Ctrl+R Revert cell to Base");
	}
}

cell_label_for(b: ref Book, sidx, r, c: int): string
{
	nm := find_name_for_cell(b, sidx, r, c);
	if(nm != "")
		return nm;
	sh := b.sheets[sidx];
	# Try left-neighbor text label on same row
	if(c > 0){
		cl := getcell(b, sidx, r, c - 1);
		if(cl != nil && cl.val.kind == VSTR && len cl.disp > 0)
			return clipstr(cl.disp, 180) + " (" + celladdr(r, c) + ")";
	}
	return sh.name + "!" + celladdr(r, c);
}

build_compare_matrix(b: ref Book)
{
	if(b == nil || b.scenarios == nil){
		cmp_rows = nil;
		return;
	}
	nsc := len b.scenarios;
	orig := b.cur_scen;

	# Collect unique overridden cells across all scenarios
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

	# Collect output rows: Named Ranges + Quick Look Outputs (if present)
	out_cells: list of (int, int, int, string);
	isi := findsheet(b, "Inputs and quick look outputs");
	if(isi >= 0){
		qrows := array[] of {4, 6, 8, 12, 14, 19, 21};
		for(i := 0; i < len qrows; i++){
			r := qrows[i];
			lbl := format_cell(getcell(b, isi, r, 1));
			if(len lbl == 0) continue;
			v2 := getcell(b, isi, r, 4);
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

	# Build row list (in natural order)
	rows: list of ref CmpRow;
	if(in_cells != nil){
		rows = ref CmpRow(1, 1, -1, 0, 0, "INPUTS (SCENARIO OVERRIDES)", nil) :: rows;
		rev_in: list of (int, int, int);
		for(il := in_cells; il != nil; il = tl il) rev_in = hd il :: rev_in;
		for(il = rev_in; il != nil; il = tl il){
			(si, rr, cc) := hd il;
			rows = ref CmpRow(0, 1, si, rr, cc, cell_label_for(b, si, rr, cc), array[nsc] of string) :: rows;
		}
	}
	if(out_cells != nil){
		rows = ref CmpRow(1, 0, -1, 0, 0, "KEY OUTPUTS & NAMED RANGES", nil) :: rows;
		rev_out: list of (int, int, int, string);
		for(ol := out_cells; ol != nil; ol = tl ol) rev_out = hd ol :: rev_out;
		for(ol = rev_out; ol != nil; ol = tl ol){
			(si, rr, cc, lbl) := hd ol;
			rows = ref CmpRow(0, 0, si, rr, cc, lbl, array[nsc] of string) :: rows;
		}
	}

	# Reverse into array
	cnt := len rows;
	cmp_rows = array[cnt] of ref CmpRow;
	for(i := cnt - 1; i >= 0; i--){
		cmp_rows[i] = hd rows;
		rows = tl rows;
	}

	# Evaluate every scenario and capture all row values
	for(k = 0; k < nsc; k++){
		switch_scenario(b, k);
		for(i = 0; i < cnt; i++){
			cr := cmp_rows[i];
			if(cr.is_hdr) continue;
			cl := getcell(b, cr.sidx, cr.r, cr.c);
			if(cl != nil) cr.vals[k] = cl.disp;
			else cr.vals[k] = "";
		}
	}
	switch_scenario(b, orig);
}

draw_compare_view(img: ref Image, b: ref Book, w, h: int)
{
	y0 := BAR_H;
	y1 := h - TAB_H;
	img.draw(Rect((0, y0), (w, y1)), c_bg, nil, (0, 0));

	nsc := 1;
	if(b.scenarios != nil) nsc = len b.scenarios;
	lbl_w := 320;
	if(lbl_w > w / 2) lbl_w = w / 2;
	col_w := (w - lbl_w - 16) / nsc;
	if(col_w < 110) col_w = 110;
	if(col_w > 240) col_w = 240;

	# Header strip
	hdr_h := 32;
	img.draw(Rect((0, y0), (w, y0 + hdr_h)), c_hdr, nil, (0, 0));
	img.draw(Rect((0, y0 + hdr_h - 1), (w, y0 + hdr_h)), c_border, nil, (0, 0));
	img.text((12, y0 + (hdr_h - hdrfont.height) / 2), c_muted, (0, 0), hdrfont, "Metric / Cell");
	for(k := 0; k < nsc; k++){
		cx := lbl_w + k * col_w;
		if(cx >= w) break;
		cx1 := cx + col_w;
		if(cx1 > w) cx1 = w;
		if(k == b.cur_scen)
			img.draw(Rect((cx + 1, y0), (cx1, y0 + hdr_h - 1)), c_selbg, nil, (0, 0));
		img.draw(Rect((cx, y0), (cx + 1, y1)), c_grid, nil, (0, 0));
		sn := "Base";
		if(b.scenarios != nil && b.scenarios[k] != nil) sn = b.scenarios[k].name;
		fg := c_text;
		if(k == b.cur_scen) fg = c_sel;
		img.text((cx + 8, y0 + (hdr_h - hdrfont.height) / 2), fg, (0, 0), hdrfont, clipstr(sn, col_w - 14));
	}

	# Rows
	ry0 := y0 + hdr_h;
	row_h := 28;
	if(cmp_rows == nil || len cmp_rows == 0){
		img.text((16, ry0 + 18), c_muted, (0, 0), font, "No scenario overrides or named outputs yet. Use Scen -> + New to create a scenario and edit inputs.");
	}else{
		y := ry0 - cmp_scroll;
		for(i := 0; i < len cmp_rows; i++){
			cr := cmp_rows[i];
			if(y + row_h > ry0 && y < y1){
				if(cr.is_hdr){
					img.draw(Rect((0, y), (w, y + row_h)), c_herobg, nil, (0, 0));
					img.draw(Rect((0, y + row_h - 1), (w, y + row_h)), c_border, nil, (0, 0));
					img.text((12, y + (row_h - hdrfont.height) / 2), c_sel, (0, 0), hdrfont, cr.label);
				}else{
					bg := c_bg;
					if(i % 2 == 1) bg = c_altrow;
					img.draw(Rect((0, y), (w, y + row_h)), bg, nil, (0, 0));
					img.text((12, y + (row_h - font.height) / 2), c_text, (0, 0), font, clipstr(cr.label, lbl_w - 20));
					base_v := "";
					if(len cr.vals > 0) base_v = cr.vals[0];
					for(k = 0; k < nsc && k < len cr.vals; k++){
						cx := lbl_w + k * col_w;
						if(cx >= w) break;
						cx1 := cx + col_w;
						if(cx1 > w) cx1 = w;
						v := cr.vals[k];
						diff := (k > 0 && v != base_v);
						if(diff)
							img.draw(Rect((cx + 1, y), (cx1, y + row_h - 1)), c_rngbg, nil, (0, 0));
						fg := c_text;
						if(diff) fg = c_sel;
						if(len v > 0 && v[0] == '-') fg = c_red;
						cs := clipstr(v, col_w - 14);
						img.text((cx + 8, y + (row_h - font.height) / 2), fg, (0, 0), font, cs);
						img.draw(Rect((cx, y), (cx + 1, y + row_h)), c_grid, nil, (0, 0));
					}
					img.draw(Rect((0, y + row_h - 1), (w, y + row_h)), c_grid, nil, (0, 0));
				}
			}
			y += row_h;
		}
	}

	# Bottom bar
	img.draw(Rect((0, y1), (w, h)), c_tab, nil, (0, 0));
	img.draw(Rect((0, y1), (w, y1 + 1)), c_border, nil, (0, 0));
	img.text((12, y1 + (TAB_H - smfont.height) / 2), c_muted, (0, 0), smfont,
		"Scenario Comparison Matrix  ·  Click any scenario column header to activate it  ·  Esc or Grid to return");
}

draw_formulabar(img: ref Image, b: ref Book, cur_sheet, w, editing: int, editbuf: string)
{
	sh := b.sheets[cur_sheet];

	# Row 1: Modern Neutral Light Toolbar (TBAR_H)
	img.draw(Rect((0, 0), (w, TBAR_H)), c_herobg, nil, (0, 0));
	img.draw(Rect((0, TBAR_H - 1), (w, TBAR_H)), c_border, nil, (0, 0));

	by := (TBAR_H - 24) / 2;
	sw := hdrfont.width("Save") + 18;
	ow := hdrfont.width("Open") + 18;
	iw := hdrfont.width("Import") + 18;
	ew := hdrfont.width("Export") + 18;
	nw := hdrfont.width("New") + 18;
	spw := hdrfont.width("Sync 9P") + 18;
	sc_lbl := "Scen: Base";
	if(b.scenarios != nil && b.cur_scen >= 0 && b.cur_scen < len b.scenarios && b.scenarios[b.cur_scen] != nil)
		sc_lbl = "Scen: " + clipstr(b.scenarios[b.cur_scen].name, 120);
	scw := hdrfont.width(sc_lbl) + 18;
	save_st := 2;
	if(dlg_mode == 2) save_st = 1;
	sc_st := 0;
	if(dlg_mode == 5 || b.cur_scen > 0) sc_st = 1;
	r_save      = draw_bar_btn(img, w - 8 - sw, by, "Save", save_st);
	r_open      = draw_bar_btn(img, r_save.min.x - 6 - ow, by, "Open", dlg_mode == 1);
	r_export    = draw_bar_btn(img, r_open.min.x - 6 - ew, by, "Export", dlg_mode == 3);
	r_import    = draw_bar_btn(img, r_export.min.x - 6 - iw, by, "Import", dlg_mode == 4);
	r_new       = draw_bar_btn(img, r_import.min.x - 6 - nw, by, "New", 0);
	r_syncspend = draw_bar_btn(img, r_new.min.x - 6 - spw, by, "Sync 9P", 0);
	r_scen      = draw_bar_btn(img, r_syncspend.min.x - 6 - scw, by, sc_lbl, sc_st);
	left_lim := r_scen.min.x;
	r_cmp = Rect((0, 0), (0, 0));
	if(compare_mode || (b.scenarios != nil && len b.scenarios > 1)){
		clbl := "Compare";
		if(compare_mode) clbl = "Grid";
		cmw := hdrfont.width(clbl) + 18;
		r_cmp = draw_bar_btn(img, r_scen.min.x - 6 - cmw, by, clbl, compare_mode);
		left_lim = r_cmp.min.x;
	}

	title := base_of_path(b.filename);
	if(title == "") title = "untitled.s9";
	max_t := left_lim - 20;
	if(max_t > 40){
		img.text((10, (TBAR_H - uifont.height) / 2), c_text, (0, 0), uifont, clipstr(title, max_t));
		if(bar_notice != ""){
			nx := 18 + uifont.width(title);
			if(nx + 40 < left_lim)
				img.text((nx, (TBAR_H - smfont.height) / 2), c_sel, (0, 0), smfont, clipstr(bar_notice, left_lim - nx - 10));
		}
	}

	# Row 2: Dedicated Formula Bar (FBAR_H)
	fy0 := TBAR_H;
	fy1 := BAR_H;
	fbg := c_bg;
	if(editing || dlg_mode != 0 || find_mode || ren_mode)
		fbg = c_editbg;
	img.draw(Rect((0, fy0), (w, fy1)), fbg, nil, (0, 0));
	img.draw(Rect((0, fy1 - 1), (w, fy1)), c_border, nil, (0, 0));

	# Left cell address / named-range badge
	addr := celladdr(sh.cur_r, sh.cur_c);
	nm := find_name_for_cell(b, cur_sheet, sh.cur_r, sh.cur_c);
	if(nm != "") addr += " · " + nm;
	bw := hdrfont.width(addr) + 18;
	if(bw < 64) bw = 64;
	if(bw > 220) bw = 220;
	br := Rect((6, fy0 + 4), (6 + bw, fy1 - 4));
	img.draw(br, c_hdr, nil, (0, 0));
	img.border(br, 1, c_border, (0, 0));
	img.text((br.min.x + 8, fy0 + (FBAR_H - hdrfont.height) / 2), c_sel, (0, 0), hdrfont, clipstr(addr, bw - 14));

	# fx badge
	fx_x := br.max.x + 8;
	img.text((fx_x, fy0 + (FBAR_H - hdrfont.height) / 2), c_muted, (0, 0), hdrfont, "fx");
	txt_x := fx_x + hdrfont.width("fx") + 10;
	max_fw := w - txt_x - 10;
	if(max_fw < 40) max_fw = 40;

	cell := getcell(b, cur_sheet, sh.cur_r, sh.cur_c);
	bartext := "";
	if(find_mode){
		bartext = "Find: " + find_buf + "|   (Enter: next, Esc: close)";
	}else if(ren_mode){
		bartext = "Rename tab: " + ren_buf + "|   (Enter: ok, Esc: cancel)";
	}else if(dlg_mode == 1){
		bartext = "Open (.s9): " + dlg_buf + "|";
	}else if(dlg_mode == 2){
		bartext = "Save (.s9): " + dlg_buf + "|.s9";
	}else if(dlg_mode == 3){
		if(export_fmt == 1) bartext = "Export (.csv): " + dlg_buf + "|.csv";
		else bartext = "Export (.ods): " + dlg_buf + "|.ods";
	}else if(dlg_mode == 4){
		bartext = "Import (.ods/.csv): " + dlg_buf + "|";
	}else if(dlg_mode == 5){
		bartext = "Scenario Manager  (Click scenario to switch, + New / Clone / Rename / Delete / Compare)";
	}else if(compare_mode){
		bartext = "Scenario Comparison Matrix  (Highlighted cells differ from Base; click a column header to switch)";
	}else if(editing){
		ec := edit_cur;
		if(ec < 0) ec = 0;
		if(ec > len editbuf) ec = len editbuf;
		bartext = editbuf[0:ec] + "|" + editbuf[ec:];
	}else{
		if(cell != nil){
			if(len cell.formula > 0)
				bartext = clean_glyphs(cell.formula);
			else
				bartext = cell.disp;
		}
	}
	img.text((txt_x, fy0 + (FBAR_H - font.height) / 2), c_text, (0, 0), font, clipstr(bartext, max_fw));
}

blit_subrect(wimg, img: ref Image, wr, sub: Rect)
{
	if(sub.dx() <= 0 || sub.dy() <= 0)
		return;
	dst := Rect((wr.min.x + sub.min.x, wr.min.y + sub.min.y),
	            (wr.min.x + sub.max.x, wr.min.y + sub.max.y));
	wimg.draw(dst, img, nil, sub.min);
}

redraw(win: ref Window, b: ref Book, cur_sheet: int, editing: int, editbuf: string, force_full: int)
{
	wimg := win.image;
	if(wimg == nil)
		return;

	wr := wimg.r;
	w := wr.dx();
	h := wr.dy();
	if(w < 100 || h < 100)
		return;

	cur_book = b;
	cur_sidx = cur_sheet;

	full := force_full;
	if(dlg_mode != 0 || compare_mode)
		full = 1;
	if(prev_sheet == cur_sheet && (prev_cur_r != b.sheets[cur_sheet].cur_r || prev_cur_c != b.sheets[cur_sheet].cur_c))
		full = 1;
	if(bufimg == nil || bufw != w || bufh != h){
		bufimg = nil;
		bufimg = win.display.newimage(Rect((0, 0), (w, h)), wimg.chans, 0, Draw->White);
		bufw = w;
		bufh = h;
		full = 1;
	}
	img := bufimg;
	if(img == nil)
		return;

	sh := b.sheets[cur_sheet];
	if(compare_mode){
		img.draw(Rect((0, 0), (w, h)), c_bg, nil, (0, 0));
		draw_formulabar(img, b, cur_sheet, w, editing, editbuf);
		draw_compare_view(img, b, w, h);
		if(dlg_mode == 5) draw_scen_modal(img, b, w, h);
		else draw_open_picker(img, w, h);
		wimg.draw(wr, img, nil, (0, 0));
		win.display.image.flush(Draw->Flushnow);
		return;
	}
	grid_y0 := BAR_H;
	grid_y1 := h - TAB_H - SB_W;
	grid_x1 := w - SB_W;
	rows_y0 := grid_y0 + HDR_H;
	vis_rows := (grid_y1 - rows_y0 + ROW_H - 1) / ROW_H;
	if(vis_rows < 1) vis_rows = 1;

	# Fast paths on same sheet: selection-only, vertical scroll, or horizontal scroll!
	if(!full && prev_sheet == cur_sheet){
		dr := sh.top_r - prev_top_r;
		dc := sh.left_c - prev_left_c;

		if(dr == 0 && dc == 0){
			# Only selection moved or formula bar changed: redraw at most 2 cells + formula bar!
			draw_formulabar(img, b, cur_sheet, w, editing, editbuf);
			blit_subrect(wimg, img, wr, Rect((0, 0), (w, BAR_H)));
			if(prev_cur_r != sh.cur_r || prev_cur_c != sh.cur_c){
				r1 := draw_single_cell(img, sh, prev_cur_r, prev_cur_c, rows_y0, grid_y1, grid_x1);
				r2 := draw_single_cell(img, sh, sh.cur_r, sh.cur_c, rows_y0, grid_y1, grid_x1);
				blit_subrect(wimg, img, wr, r1);
				blit_subrect(wimg, img, wr, r2);
			}
			prev_cur_r = sh.cur_r;
			prev_cur_c = sh.cur_c;
			win.display.image.flush(Draw->Flushnow);
			return;
		}else if(dc == 0 && dr > 0 && dr < vis_rows - 1){
			# Scrolled down by dr rows: blit overlapping rows UP, draw only bottom rows!
			draw_formulabar(img, b, cur_sheet, w, editing, editbuf);
			shift := dr * ROW_H;
			keep_h := (grid_y1 - rows_y0) - shift;
			if(keep_h > 0)
				img.draw(Rect((0, rows_y0), (grid_x1, rows_y0 + keep_h)), img, nil, (0, rows_y0 + shift));
			if(prev_cur_r != sh.cur_r || prev_cur_c != sh.cur_c)
				draw_single_cell(img, sh, prev_cur_r, prev_cur_c, rows_y0, grid_y1, grid_x1);
			first_new := sh.top_r + (keep_h / ROW_H);
			for(ri := first_new; ri < sh.top_r + vis_rows; ri++){
				y := rows_y0 + (ri - sh.top_r) * ROW_H;
				if(y >= grid_y1) break;
				y1 := y + ROW_H; if(y1 > grid_y1) y1 = grid_y1;
				draw_row_band(img, sh, ri, y, y1, grid_x1, 1);
			}
			draw_scrollbars(img, sh, w, h, grid_y0, grid_y1, grid_x1, vis_rows);
			prev_top_r = sh.top_r;
			prev_cur_r = sh.cur_r;
			prev_cur_c = sh.cur_c;
			blit_subrect(wimg, img, wr, Rect((0, 0), (w, grid_y1 + SB_W)));
			win.display.image.flush(Draw->Flushnow);
			return;
		}else if(dc == 0 && dr < 0 && -dr < vis_rows - 1){
			# Scrolled up by -dr rows: blit overlapping rows DOWN, draw only top rows!
			draw_formulabar(img, b, cur_sheet, w, editing, editbuf);
			shift := (-dr) * ROW_H;
			keep_h := (grid_y1 - rows_y0) - shift;
			if(keep_h > 0)
				img.draw(Rect((0, rows_y0 + shift), (grid_x1, rows_y0 + shift + keep_h)), img, nil, (0, rows_y0));
			if(prev_cur_r != sh.cur_r || prev_cur_c != sh.cur_c)
				draw_single_cell(img, sh, prev_cur_r, prev_cur_c, rows_y0, grid_y1, grid_x1);
			for(ri := sh.top_r; ri < sh.top_r + (-dr) && ri < sh.top_r + vis_rows; ri++){
				y := rows_y0 + (ri - sh.top_r) * ROW_H;
				if(y >= grid_y1) break;
				y1 := y + ROW_H; if(y1 > grid_y1) y1 = grid_y1;
				draw_row_band(img, sh, ri, y, y1, grid_x1, 1);
			}
			draw_scrollbars(img, sh, w, h, grid_y0, grid_y1, grid_x1, vis_rows);
			prev_top_r = sh.top_r;
			prev_cur_r = sh.cur_r;
			prev_cur_c = sh.cur_c;
			blit_subrect(wimg, img, wr, Rect((0, 0), (w, grid_y1 + SB_W)));
			win.display.image.flush(Draw->Flushnow);
			return;
		}else if(dr == 0 && dc > 0){
			# Scrolled right by dc columns: blit overlapping columns LEFT, draw only rightmost columns!
			shift := 0;
			for(c := prev_left_c; c < sh.left_c; c++)
				shift += colwidth(sh, c);
			avail_w := grid_x1 - ROWH_W;
			if(shift > 0 && shift < avail_w){
				draw_formulabar(img, b, cur_sheet, w, editing, editbuf);
				keep_w := avail_w - shift;
				img.draw(Rect((ROWH_W, grid_y0), (ROWH_W + keep_w, grid_y1)), img, nil, (ROWH_W + shift, grid_y0));
				if(prev_cur_r != sh.cur_r || prev_cur_c != sh.cur_c)
					draw_single_cell(img, sh, prev_cur_r, prev_cur_c, rows_y0, grid_y1, grid_x1);
				# Find first column that starts at or overlaps ROWH_W + keep_w
				x := ROWH_W;
				c_new := sh.left_c;
				while(c_new < sh.ncols + 5 && x + colwidth(sh, c_new) <= ROWH_W + keep_w){
					x += colwidth(sh, c_new);
					c_new++;
				}
				draw_col_band(img, sh, c_new, sh.ncols + 5, x, grid_y0, rows_y0, grid_y1, grid_x1, vis_rows);
				draw_scrollbars(img, sh, w, h, grid_y0, grid_y1, grid_x1, vis_rows);
				prev_left_c = sh.left_c;
				prev_cur_r = sh.cur_r;
				prev_cur_c = sh.cur_c;
				blit_subrect(wimg, img, wr, Rect((0, 0), (w, grid_y1 + SB_W)));
				win.display.image.flush(Draw->Flushnow);
				return;
			}
		}else if(dr == 0 && dc < 0){
			# Scrolled left by -dc columns: blit overlapping columns RIGHT, draw only leftmost columns!
			shift := 0;
			for(c := sh.left_c; c < prev_left_c; c++)
				shift += colwidth(sh, c);
			avail_w := grid_x1 - ROWH_W;
			if(shift > 0 && shift < avail_w){
				draw_formulabar(img, b, cur_sheet, w, editing, editbuf);
				keep_w := avail_w - shift;
				img.draw(Rect((ROWH_W + shift, grid_y0), (ROWH_W + shift + keep_w, grid_y1)), img, nil, (ROWH_W, grid_y0));
				if(prev_cur_r != sh.cur_r || prev_cur_c != sh.cur_c)
					draw_single_cell(img, sh, prev_cur_r, prev_cur_c, rows_y0, grid_y1, grid_x1);
				draw_col_band(img, sh, sh.left_c, prev_left_c, ROWH_W, grid_y0, rows_y0, grid_y1, grid_x1, vis_rows);
				draw_scrollbars(img, sh, w, h, grid_y0, grid_y1, grid_x1, vis_rows);
				prev_left_c = sh.left_c;
				prev_cur_r = sh.cur_r;
				prev_cur_c = sh.cur_c;
				blit_subrect(wimg, img, wr, Rect((0, 0), (w, grid_y1 + SB_W)));
				win.display.image.flush(Draw->Flushnow);
				return;
			}
		}
	}

	# Full redraw path
	img.draw(Rect((0, 0), (w, h)), c_bg, nil, (0, 0));
	draw_formulabar(img, b, cur_sheet, w, editing, editbuf);

	# Corner + column headers
	img.draw(Rect((0, grid_y0), (grid_x1, rows_y0)), c_hdr, nil, (0, 0));
	(nil, sc0, nil, sc1) := sel_bounds(sh);
	x := ROWH_W;
	for(c := sh.left_c; c < sh.ncols + 5 && x < grid_x1; c++){
		cw := colwidth(sh, c);
		x1 := x + cw;
		if(x1 > grid_x1) x1 = grid_x1;
		col_act := (c >= sc0 && c <= sc1);
		if(col_act)
			img.draw(Rect((x + 1, grid_y0), (x1, rows_y0)), c_selbg, nil, (0, 0));
		cn := colname(c);
		tx := x + (cw - hdrfont.width(cn)) / 2;
		if(tx < x + 2) tx = x + 2;
		hty := grid_y0 + (HDR_H - hdrfont.height) / 2;
		if(col_act)
			img.text((tx, hty), c_sel, (0, 0), hdrfont, cn);
		else
			img.text((tx, hty), c_muted, (0, 0), hdrfont, cn);
		x += cw;
	}
	img.draw(Rect((0, rows_y0 - 1), (grid_x1, rows_y0)), c_border, nil, (0, 0));

	# Visible rows (without per-cell vertical lines)
	y := rows_y0;
	for(ri := sh.top_r; ri < sh.nrows + 10 && y < grid_y1; ri++){
		y1 := y + ROW_H;
		if(y1 > grid_y1) y1 = grid_y1;
		draw_row_band(img, sh, ri, y, y1, grid_x1, 0);
		y += ROW_H;
	}

	# Draw vertical column grid lines once per column across full grid height
	x = ROWH_W;
	for(c = sh.left_c; c < sh.ncols + 5 && x < grid_x1; c++){
		img.draw(Rect((x, grid_y0), (x + 1, grid_y1)), c_grid, nil, (0, 0));
		x += colwidth(sh, c);
	}
	# Re-draw selection border on top of vertical grid lines if visible
	draw_single_cell(img, sh, sh.cur_r, sh.cur_c, rows_y0, grid_y1, grid_x1);

	draw_scrollbars(img, sh, w, h, grid_y0, grid_y1, grid_x1, vis_rows);

	# Sheet tabs + live range aggregate / status hints at bottom
	tab_y0 := h - TAB_H;
	img.draw(Rect((0, tab_y0), (w, h)), c_tab, nil, (0, 0));
	img.draw(Rect((0, tab_y0), (w, tab_y0 + 1)), c_border, nil, (0, 0));
	tx := 6;
	for(si := 0; si < len b.sheets; si++){
		sn := b.sheets[si].name;
		tw := hdrfont.width(sn) + 18;
		tr := Rect((tx, tab_y0 + 2), (tx + tw, h - 1));
		if(si == cur_sheet){
			img.draw(tr, c_tabact, nil, (0, 0));
			img.border(tr, 1, c_border, (0, 0));
			img.draw(Rect((tr.min.x, tr.min.y), (tr.max.x, tr.min.y + 2)), c_sel, nil, (0, 0));
			img.text((tx + 9, tab_y0 + (TAB_H - hdrfont.height) / 2 + 1), c_sel, (0, 0), hdrfont, sn);
		}else{
			img.border(tr, 1, c_grid, (0, 0));
			img.text((tx + 9, tab_y0 + (TAB_H - smfont.height) / 2 + 1), c_muted, (0, 0), smfont, sn);
		}
		tx += tw + 3;
	}
	# "+" add-sheet button
	r_addsheet = Rect((tx + 2, tab_y0 + 4), (tx + 26, h - 3));
	img.draw(r_addsheet, c_tabact, nil, (0, 0));
	img.border(r_addsheet, 1, c_border, (0, 0));
	img.text((r_addsheet.min.x + 8, tab_y0 + (TAB_H - hdrfont.height) / 2 + 1), c_text, (0, 0), hdrfont, "+");

	# Right-aligned live selection aggregate (Count / Sum / Avg) or shortcut hints
	(ar0, ac0, ar1, ac1) := sel_bounds(sh);
	stat_s := "Ctrl+F Find  Ctrl+Z Undo  Ctrl+S Save  Ctrl+Q Quit";
	if(ar1 > ar0 || ac1 > ac0){
		cnt := 0;
		sum := 0.0;
		for(rr := ar0; rr <= ar1 && rr < sh.nrows; rr++){
			for(cc := ac0; cc <= ac1; cc++){
				cl := getcell(b, cur_sheet, rr, cc);
				if(cl != nil && cl.val.kind == VNUM){
					cnt++;
					sum += cl.val.num;
				}
			}
		}
		if(cnt > 0)
			stat_s = sys->sprint("%s:%s  Count: %d  Sum: %.2f  Avg: %.2f",
				celladdr(ar0, ac0), celladdr(ar1, ac1), cnt, sum, sum / real cnt);
		else
			stat_s = sys->sprint("%s:%s", celladdr(ar0, ac0), celladdr(ar1, ac1));
	}
	sw_s := smfont.width(stat_s);
	if(r_addsheet.max.x + 16 < w - 10 - sw_s)
		img.text((w - 10 - sw_s, tab_y0 + (TAB_H - smfont.height) / 2 + 1), c_muted, (0, 0), smfont, stat_s);

	prev_sheet = cur_sheet;
	prev_top_r = sh.top_r;
	prev_left_c = sh.left_c;
	prev_cur_r = sh.cur_r;
	prev_cur_c = sh.cur_c;

	if(dlg_mode == 5)
		draw_scen_modal(img, b, w, h);
	else
		draw_open_picker(img, w, h);

	wimg.draw(wr, img, nil, (0, 0));
	win.display.image.flush(Draw->Flushnow);
}

commit_cell(b: ref Book, sidx, r, c: int, text: string, do_recalc: int)
{
	if(sidx < 0 || sidx >= len b.sheets)
		return;
	sh := b.sheets[sidx];
	cell := ensurecell(sh, r, c);
	t := trim(text);
	cell.formula = "";
	cell.raw_str = "";
	cell.raw_num = 0.0;
	cell.has_cached = 0;

	if(len t == 0){
		cell.vtype = "";
	}else if(t[0] == '='){
		cell.formula = t;
		if(cell.vtype != "percentage")
			cell.vtype = "float";
	}else if(t[len t - 1] == '%'){
		cell.vtype = "percentage";
		cell.raw_num = real t[0:len t - 1] / 100.0;
	}else{
		# Check if numeric (allow commas like 120,000)
		isnum := 1;
		hasdig := 0;
		clean := "";
		for(i := 0; i < len t; i++){
			ch := t[i];
			if(ch >= '0' && ch <= '9'){
				hasdig = 1;
				clean[len clean] = ch;
			}else if(ch == '-' && i == 0){
				clean[len clean] = ch;
			}else if(ch == '.'){
				clean[len clean] = ch;
			}else if(ch == ','){
				;
			}else{
				isnum = 0;
			}
		}
		if(isnum && hasdig){
			cell.vtype = "float";
			cell.raw_num = real clean;
		}else{
			cell.vtype = "string";
			cell.raw_str = t;
		}
	}
	if(do_recalc)
		recalc(b);
}

commit_edit(b: ref Book, cur_sheet: int, text: string)
{
	sh := b.sheets[cur_sheet];
	commit_cell(b, cur_sheet, sh.cur_r, sh.cur_c, text, 1);
}

# ---------------------------------------------------------------------------
# Plain-text .s9 interchange format & clean value formatters
# ---------------------------------------------------------------------------

format_plain(cell: ref Cell): string
{
	if(cell == nil)
		return "";
	v := cell.val;
	case v.kind {
	VEMPTY =>
		return "";
	VSTR =>
		return v.s;
	VNA =>
		return "#N/A";
	VERR =>
		return v.s;
	VNUM =>
		if(cell.vtype == "percentage"){
			pct := v.num * 100.0;
			ip := int math->rint(pct);
			if(math->fabs(pct - real ip) < 0.005)
				return sys->sprint("%d%%", ip);
			return sys->sprint("%.10g%%", pct);
		}
		iv := big math->rint(v.num);
		if(math->fabs(v.num - real iv) < 0.005)
			return string iv;
		return sys->sprint("%.15g", v.num);
	}
	return "";
}

format_raw(cell: ref Cell): string
{
	if(cell == nil)
		return "";
	if(len cell.formula > 0){
		f := cell.formula;
		if(len f >= 4 && f[0:4] == "of:=")
			return "=" + f[4:];
		return f;
	}
	if(cell.vtype == "percentage")
		return sys->sprint("%.15g%%", cell.raw_num * 100.0);
	if(cell.vtype == "float")
		return sys->sprint("%.15g", cell.raw_num);
	return cell.raw_str;
}

sheet_tsv(sh: ref Sheet): string
{
	out := "";
	for(r := 0; r < sh.nrows; r++){
		row := sh.rows[r];
		if(row != nil){
			line := "";
			last_nonempty := -1;
			for(c := 0; c < len row; c++){
				if(row[c] != nil && len format_plain(row[c]) > 0)
					last_nonempty = c;
			}
			for(c = 0; c <= last_nonempty; c++){
				if(c > 0)
					line += "\t";
				if(row[c] != nil)
					line += format_plain(row[c]);
			}
			out += line;
		}
		out += "\n";
	}
	return out;
}

escape_s9(s: string): string
{
	out := "";
	for(i := 0; i < len s; i++){
		c := s[i];
		if(c == '\\') out += "\\\\";
		else if(c == '\n') out += "\\n";
		else if(c == '\r') out += "\\r";
		else if(c == '\t') out += "\\t";
		else out[len out] = c;
	}
	return out;
}

unescape_s9(s: string): string
{
	out := "";
	i := 0;
	n := len s;
	while(i < n){
		if(s[i] == '\\' && i + 1 < n){
			nc := s[i + 1];
			if(nc == 'n'){ out[len out] = '\n'; i += 2; continue; }
			if(nc == 'r'){ out[len out] = '\r'; i += 2; continue; }
			if(nc == 't'){ out[len out] = '\t'; i += 2; continue; }
			if(nc == '\\'){ out[len out] = '\\'; i += 2; continue; }
		}
		out[len out] = s[i];
		i++;
	}
	return out;
}

sheet_raw_s9(b: ref Book, sidx: int): string
{
	if(sidx < 0 || sidx >= len b.sheets)
		return "";
	sh := b.sheets[sidx];
	out := "";
	for(r := 0; r < sh.nrows; r++){
		row := sh.rows[r];
		if(row == nil) continue;
		for(c := 0; c < len row; c++){
			cl := row[c];
			if(cl == nil) continue;
			kind := "";
			val := "";
			if(len cl.formula > 0){
				if(cl.vtype == "percentage") kind = "pfml";
				else kind = "fml";
				val = escape_s9(format_raw(cl));
			}else if(cl.vtype == "percentage"){
				kind = "pct";
				val = sys->sprint("%.15g", cl.raw_num);
			}else if(cl.vtype == "float"){
				kind = "num";
				val = sys->sprint("%.15g", cl.raw_num);
			}else if(len cl.raw_str > 0){
				kind = "str";
				val = escape_s9(cl.raw_str);
			}else{
				continue;
			}
			out += sys->sprint("cell\t%d!%s\t%s\t%s\n", sidx, celladdr(r, c), kind, val);
		}
	}
	return out;
}

book_to_s9(b: ref Book): string
{
	orig_scen := b.cur_scen;
	if(orig_scen > 0)
		switch_scenario(b, 0);

	out := "# Inferno sheet format v1\n";
	for(si := 0; si < len b.sheets; si++)
		out += sys->sprint("sheet\t%d\t%s\n", si, b.sheets[si].name);
	out += "\n";
	for(nl := b.names; nl != nil; nl = tl nl){
		nr := hd nl;
		if(nr.sheetidx >= 0)
			out += sys->sprint("name\t%s\t%d!%s\n", nr.name, nr.sheetidx, celladdr(nr.row, nr.col));
	}
	out += "\n";
	for(si = 0; si < len b.sheets; si++)
		out += sheet_raw_s9(b, si);

	if(b.scenarios != nil && len b.scenarios > 1){
		out += "\n";
		for(k := 1; k < len b.scenarios; k++){
			sc := b.scenarios[k];
			if(sc == nil) continue;
			out += sys->sprint("scenario\t%d\t%s\n", k, escape_s9(sc.name));
			for(ol := sc.overrides; ol != nil; ol = tl ol){
				ov := hd ol;
				out += sys->sprint("override\t%d\t%d!%s\t%s\n", k, ov.sidx, celladdr(ov.r, ov.c), escape_s9(ov.raw));
			}
		}
	}

	if(orig_scen > 0)
		switch_scenario(b, orig_scen);
	return out;
}

write_all(fd: ref Sys->FD, data: array of byte): string
{
	off := 0;
	tot := len data;
	while(off < tot){
		n := sys->write(fd, data[off:], tot - off);
		if(n <= 0)
			return sys->sprint("write error: %r");
		off += n;
	}
	return nil;
}

save_s9(b: ref Book, path: string): string
{
	fd := sys->create(path, Sys->OWRITE, 8r664);
	if(fd == nil)
		return sys->sprint("cannot create %s: %r", path);
	return write_all(fd, array of byte book_to_s9(b));
}

split_tabs(s: string): array of string
{
	parts: list of string;
	start := 0;
	for(i := 0; i <= len s; i++){
		if(i == len s || s[i] == '\t'){
			parts = s[start:i] :: parts;
			start = i + 1;
		}
	}
	n := len parts;
	arr := array[n] of string;
	for(k := n - 1; k >= 0; k--){
		arr[k] = hd parts;
		parts = tl parts;
	}
	return arr;
}

parse_s9_addr(b: ref Book, s: string): (int, int, int, int)
{
	bang := -1;
	for(i := 0; i < len s; i++){
		if(s[i] == '!'){
			bang = i;
			break;
		}
	}
	if(bang <= 0 || bang >= len s - 1)
		return (-1, 0, 0, 0);
	sp := s[0:bang];
	ap := s[bang + 1:];
	sidx := -1;
	isdigits := 1;
	for(i = 0; i < len sp; i++)
		if(sp[i] < '0' || sp[i] > '9')
			isdigits = 0;
	if(isdigits)
		sidx = int sp;
	else
		sidx = findsheet(b, sp);
	if(sidx < 0 || sidx >= len b.sheets)
		return (-1, 0, 0, 0);
	(r, c, ok) := parse_a1(ap);
	if(!ok)
		return (-1, 0, 0, 0);
	return (sidx, r, c, 1);
}

apply_s9_text(b: ref Book, text: string): (int, string)
{
	applied := 0;
	start := 0;
	for(i := 0; i <= len text; i++){
		if(i < len text && text[i] != '\n')
			continue;
		line := text[start:i];
		start = i + 1;
		if(len line > 0 && line[len line - 1] == '\r')
			line = line[0:len line - 1];
		tline := trim(line);
		if(len tline == 0 || tline[0] == '#')
			continue;
		f := split_tabs(line);
		if(len f < 3)
			continue;
		case f[0] {
		"sheet" =>
			idx := int f[1];
			nm := f[2];
			if(idx >= len b.sheets){
				ns := array[idx + 1] of ref Sheet;
				if(b.sheets != nil)
					ns[0:] = b.sheets;
				for(k := len b.sheets; k <= idx; k++)
					ns[k] = ref Sheet(sys->sprint("Sheet%d", k + 1), 1, 1, array[1] of array of ref Cell, nil, 0, 0, 0, 0);
				b.sheets = ns;
			}
			b.sheets[idx].name = nm;
			applied++;
		"name" =>
			(sidx, r, c, ok) := parse_s9_addr(b, f[2]);
			if(ok){
				found := 0;
				for(nl := b.names; nl != nil; nl = tl nl){
					nr := hd nl;
					if(tolower(nr.name) == tolower(f[1])){
						nr.sheetidx = sidx; nr.row = r; nr.col = c;
						found = 1;
						break;
					}
				}
				if(!found)
					b.names = ref NamedRange(f[1], f[2], sidx, r, c) :: b.names;
				applied++;
			}
		"cell" =>
			if(len f < 4)
				continue;
			(sidx, r, c, ok) := parse_s9_addr(b, f[1]);
			if(!ok)
				continue;
			sh := b.sheets[sidx];
			cl := ensurecell(sh, r, c);
			cl.formula = "";
			cl.raw_str = "";
			cl.raw_num = 0.0;
			cl.has_cached = 0;
			case f[2] {
			"num" =>
				cl.vtype = "float";
				cl.raw_num = real f[3];
			"pct" =>
				cl.vtype = "percentage";
				cl.raw_num = real f[3];
			"str" =>
				cl.vtype = "string";
				cl.raw_str = unescape_s9(f[3]);
			"fml" =>
				cl.formula = unescape_s9(f[3]);
				if(cl.vtype != "percentage")
					cl.vtype = "float";
			"pfml" =>
				cl.formula = unescape_s9(f[3]);
				cl.vtype = "percentage";
			"empty" =>
				cl.vtype = "";
			* =>
				commit_cell(b, sidx, r, c, f[3], 0);
			}
			applied++;
		"scenario" =>
			if(len f < 3)
				continue;
			snum := int f[1];
			if(snum < 1 || snum > 200)
				continue;
			if(b.scenarios == nil)
				b.scenarios = default_scenarios();
			if(snum >= len b.scenarios){
				na := array[snum + 1] of ref Scenario;
				na[0:] = b.scenarios;
				for(k := len b.scenarios; k < snum; k++)
					na[k] = ref Scenario(sys->sprint("Scenario %d", k), nil);
				b.scenarios = na;
			}
			b.scenarios[snum] = ref Scenario(unescape_s9(f[2]), nil);
			applied++;
		"override" =>
			if(len f < 4)
				continue;
			snum := int f[1];
			if(b.scenarios == nil || snum < 1 || snum >= len b.scenarios || b.scenarios[snum] == nil)
				continue;
			(sidx, r, c, ok) := parse_s9_addr(b, f[2]);
			if(!ok)
				continue;
			set_scen_override(b, snum, sidx, r, c, unescape_s9(f[3]));
			applied++;
		}
	}
	return (applied, nil);
}

load_s9(path: string): (ref Book, string)
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return (nil, sys->sprint("cannot open %s: %r", path));
	data := "";
	buf := array[16384] of byte;
	for(;;){
		n := sys->read(fd, buf, len buf);
		if(n <= 0)
			break;
		data += string buf[0:n];
	}
	book := ref Book(path, array[0] of ref Sheet, nil, default_scenarios(), 0, nil);
	(napp, err) := apply_s9_text(book, data);
	if(err != nil)
		return (nil, err);
	if(len book.sheets == 0)
		return (nil, "no sheets found in " + path);
	recalc(book);
	return (book, nil);
}

parse_csv_row(line: string): list of string
{
	fields: list of string;
	cur := "";
	inquotes := 0;
	n := len line;
	i := 0;
	while(i < n){
		c := line[i];
		if(inquotes){
			if(c == '"'){
				if(i + 1 < n && line[i + 1] == '"'){
					cur[len cur] = '"';
					i += 2;
					continue;
				}
				inquotes = 0;
			}else{
				cur[len cur] = c;
			}
		}else{
			if(c == '"'){
				inquotes = 1;
			}else if(c == ','){
				fields = cur :: fields;
				cur = "";
			}else if(c != '\r'){
				cur[len cur] = c;
			}
		}
		i++;
	}
	fields = cur :: fields;
	rev: list of string;
	for(l := fields; l != nil; l = tl l)
		rev = hd l :: rev;
	return rev;
}

load_csv(path: string): (ref Book, string)
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return (nil, sys->sprint("cannot open %s: %r", path));
	data := "";
	buf := array[16384] of byte;
	for(;;){
		n := sys->read(fd, buf, len buf);
		if(n <= 0) break;
		data += string buf[0:n];
	}
	sname := base_of_path(path);
	if(len sname >= 4 && tolower(sname[len sname - 4:]) == ".csv")
		sname = sname[0:len sname - 4];
	if(sname == "") sname = "Sheet1";

	b := ref Book(path, array[1] of ref Sheet, nil, default_scenarios(), 0, nil);
	b.sheets[0] = ref Sheet(sname, 50, 12, array[64] of array of ref Cell, nil, 0, 0, 0, 0);

	r := 0;
	start := 0;
	n := len data;
	for(i := 0; i <= n; i++){
		if(i == n || data[i] == '\n'){
			line := data[start:i];
			if(len line > 0 && line[len line - 1] == '\r')
				line = line[0:len line - 1];
			start = i + 1;
			if(i == n && len line == 0)
				break;
			fl := parse_csv_row(line);
			c := 0;
			for(l := fl; l != nil; l = tl l){
				val := hd l;
				if(len val > 0)
					commit_cell(b, 0, r, c, val, 0);
				c++;
			}
			r++;
		}
	}
	recalc(b);
	return (b, nil);
}

csv_escape(s: string): string
{
	need := 0;
	for(i := 0; i < len s; i++){
		c := s[i];
		if(c == ',' || c == '"' || c == '\n' || c == '\r'){
			need = 1;
			break;
		}
	}
	if(!need) return s;
	out := "\"";
	for(i = 0; i < len s; i++){
		if(s[i] == '"') out += "\"\"";
		else out[len out] = s[i];
	}
	return out + "\"";
}

save_csv(b: ref Book, sidx: int, path: string): string
{
	if(sidx < 0 || sidx >= len b.sheets)
		return "invalid sheet";
	sh := b.sheets[sidx];
	fd := sys->create(path, Sys->OWRITE, 8r666);
	if(fd == nil)
		return sys->sprint("cannot create %s: %r", path);
	# Find last non-empty row
	maxr := -1;
	for(r := 0; r < sh.nrows; r++){
		row := sh.rows[r];
		if(row == nil) continue;
		for(c := 0; c < len row; c++){
			if(row[c] != nil && len format_plain(row[c]) > 0)
				maxr = r;
		}
	}
	out := "";
	for(r = 0; r <= maxr; r++){
		row := sh.rows[r];
		if(row != nil){
			lastc := -1;
			for(c := 0; c < len row; c++){
				if(row[c] != nil && len format_plain(row[c]) > 0)
					lastc = c;
			}
			for(c = 0; c <= lastc; c++){
				if(c > 0) out += ",";
				if(row[c] != nil)
					out += csv_escape(format_plain(row[c]));
			}
		}
		out += "\n";
	}
	return write_all(fd, array of byte out);
}

xml_esc(s: string): string
{
	out := "";
	for(i := 0; i < len s; i++){
		c := s[i];
		case c {
		'&' => out += "&amp;";
		'<' => out += "&lt;";
		'>' => out += "&gt;";
		'"' => out += "&quot;";
		'\'' => out += "&apos;";
		* => out[len out] = c;
		}
	}
	return out;
}

xml_esc_odf_text(s: string): string
{
	out := "";
	n := len s;
	i := 0;
	while(i < n){
		c := s[i];
		if(c == ' '){
			j := i;
			while(j < n && s[j] == ' ')
				j++;
			cnt := j - i;
			if(i == 0 || j == n || cnt > 1){
				if(cnt == 1) out += "<text:s/>";
				else out += sys->sprint("<text:s text:c=\"%d\"/>", cnt);
			}else{
				out += " ";
			}
			i = j;
			continue;
		}
		case c {
		'&' => out += "&amp;";
		'<' => out += "&lt;";
		'>' => out += "&gt;";
		'"' => out += "&quot;";
		'\'' => out += "&apos;";
		* => out[len out] = c;
		}
		i++;
	}
	return out;
}

crc32_bytes(data: array of byte): int
{
	crc := int 16rffffffff;
	poly := int 16redb88320;
	for(i := 0; i < len data; i++){
		crc ^= int data[i];
		for(b := 0; b < 8; b++){
			if(crc & 1)
				crc = ((crc >> 1) & 16r7fffffff) ^ poly;
			else
				crc = (crc >> 1) & 16r7fffffff;
		}
	}
	return ~crc;
}

zip_put16(buf: array of byte, off, v: int)
{
	buf[off]   = byte (v & 16rff);
	buf[off+1] = byte ((v >> 8) & 16rff);
}

zip_put32(buf: array of byte, off, v: int)
{
	buf[off]   = byte (v & 16rff);
	buf[off+1] = byte ((v >> 8) & 16rff);
	buf[off+2] = byte ((v >> 16) & 16rff);
	buf[off+3] = byte ((v >> 24) & 16rff);
}

ods_content_xml(b: ref Book): string
{
	out := "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n";
	out += "<office:document-content xmlns:office=\"urn:oasis:names:tc:opendocument:xmlns:office:1.0\" ";
	out += "xmlns:table=\"urn:oasis:names:tc:opendocument:xmlns:table:1.0\" ";
	out += "xmlns:text=\"urn:oasis:names:tc:opendocument:xmlns:text:1.0\" ";
	out += "xmlns:of=\"urn:oasis:names:tc:opendocument:xmlns:of:1.2\" office:version=\"1.2\">\n";
	out += "<office:body><office:spreadsheet>\n";

	for(si := 0; si < len b.sheets; si++){
		sh := b.sheets[si];
		out += "<table:table table:name=\"" + xml_esc(sh.name) + "\">\n";
		maxr := -1;
		for(r := 0; r < sh.nrows && r < len sh.rows; r++){
			row := sh.rows[r];
			if(row == nil) continue;
			for(c := 0; c < len row; c++){
				cl := row[c];
				if(cl != nil && (len cl.formula > 0 || len cl.disp > 0 || cl.vtype != ""))
					maxr = r;
			}
		}
		for(r = 0; r <= maxr; r++){
			out += "<table:table-row>";
			row := sh.rows[r];
			if(row != nil){
				lastc := -1;
				for(c := 0; c < len row; c++){
					cl := row[c];
					if(cl != nil && (len cl.formula > 0 || len cl.disp > 0 || cl.vtype != ""))
						lastc = c;
				}
				empty_run := 0;
				for(c = 0; c <= lastc; c++){
					cl := row[c];
					isempty := (cl == nil || (len cl.formula == 0 && len cl.disp == 0 && cl.vtype == ""));
					if(isempty){
						empty_run++;
						continue;
					}
					if(empty_run > 0){
						if(empty_run == 1) out += "<table:table-cell/>";
						else out += sys->sprint("<table:table-cell table:number-columns-repeated=\"%d\"/>", empty_run);
						empty_run = 0;
					}
					attrs := "";
					if(len cl.formula > 0){
						f := cl.formula;
						if(len f >= 4 && f[0:4] == "of:=")
							attrs += " table:formula=\"" + xml_esc(f) + "\"";
						else if(len f >= 1 && f[0] == '=')
							attrs += " table:formula=\"of:=" + xml_esc(f[1:]) + "\"";
						else
							attrs += " table:formula=\"of:=" + xml_esc(f) + "\"";
					}
					if(cl.vtype == "percentage" && cl.val.kind == VNUM){
						attrs += sys->sprint(" office:value-type=\"percentage\" office:value=\"%.15g\"", cl.val.num);
					}else if(cl.val.kind == VNUM){
						attrs += sys->sprint(" office:value-type=\"float\" office:value=\"%.15g\"", cl.val.num);
					}else if(len cl.formula == 0 && cl.vtype == "percentage"){
						attrs += sys->sprint(" office:value-type=\"percentage\" office:value=\"%.15g\"", cl.raw_num);
					}else if(len cl.formula == 0 && cl.vtype == "float"){
						attrs += sys->sprint(" office:value-type=\"float\" office:value=\"%.15g\"", cl.raw_num);
					}else{
						attrs += " office:value-type=\"string\"";
					}
					txt := format_plain(cl);
					out += "<table:table-cell" + attrs + "><text:p>" + xml_esc_odf_text(txt) + "</text:p></table:table-cell>";
				}
			}
			out += "</table:table-row>\n";
		}
		out += "</table:table>\n";
	}

	if(b.names != nil){
		out += "<table:named-expressions>\n";
		for(nl := b.names; nl != nil; nl = tl nl){
			nr := hd nl;
			if(nr.sheetidx >= 0 && nr.sheetidx < len b.sheets){
				sn := b.sheets[nr.sheetidx].name;
				addr := sys->sprint("$'%s'.$%s$%d", sn, colname(nr.col), nr.row + 1);
				out += "<table:named-range table:name=\"" + xml_esc(nr.name) + "\" table:cell-range-address=\"" + xml_esc(addr) + "\"/>\n";
			}
		}
		out += "</table:named-expressions>\n";
	}

	out += "</office:spreadsheet></office:body>\n</office:document-content>\n";
	return out;
}

save_ods(b: ref Book, path: string): string
{
	fd := sys->create(path, Sys->OWRITE, 8r666);
	if(fd == nil)
		return sys->sprint("cannot create %s: %r", path);

	names := array[] of {
		"mimetype",
		"META-INF/manifest.xml",
		"styles.xml",
		"content.xml"
	};
	manifest := "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n" +
		"<manifest:manifest xmlns:manifest=\"urn:oasis:names:tc:opendocument:xmlns:manifest:1.0\" manifest:version=\"1.2\">\n" +
		"  <manifest:file-entry manifest:full-path=\"/\" manifest:media-type=\"application/vnd.oasis.opendocument.spreadsheet\"/>\n" +
		"  <manifest:file-entry manifest:full-path=\"content.xml\" manifest:media-type=\"text/xml\"/>\n" +
		"  <manifest:file-entry manifest:full-path=\"styles.xml\" manifest:media-type=\"text/xml\"/>\n" +
		"</manifest:manifest>\n";
	styles := "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n" +
		"<office:document-styles xmlns:office=\"urn:oasis:names:tc:opendocument:xmlns:office:1.0\" office:version=\"1.2\"/>\n";
	payloads := array[] of {
		array of byte "application/vnd.oasis.opendocument.spreadsheet",
		array of byte manifest,
		array of byte styles,
		array of byte ods_content_xml(b)
	};

	nfiles := len names;
	offsets := array[nfiles] of int;
	crcs := array[nfiles] of int;
	off := 0;

	# Write local file headers + stored payloads
	for(i := 0; i < nfiles; i++){
		nb := array of byte names[i];
		db := payloads[i];
		crc := crc32_bytes(db);
		offsets[i] = off;
		crcs[i] = crc;
		lh := array[30 + len nb] of byte;
		zip_put32(lh, 0, int 16r04034b50);	# Local file header signature
		zip_put16(lh, 4, 20);			# Version needed
		zip_put16(lh, 6, 0);			# Flags
		zip_put16(lh, 8, 0);			# Method: stored (0)
		zip_put16(lh, 10, 0);			# Mod time
		zip_put16(lh, 12, 0);			# Mod date
		zip_put32(lh, 14, crc);			# CRC-32
		zip_put32(lh, 18, len db);		# Compressed size
		zip_put32(lh, 22, len db);		# Uncompressed size
		zip_put16(lh, 26, len nb);		# Filename length
		zip_put16(lh, 28, 0);			# Extra length
		lh[30:] = nb;
		if((werr := write_all(fd, lh)) != nil)
			return werr;
		if(len db > 0 && (werr = write_all(fd, db)) != nil)
			return werr;
		off += len lh + len db;
	}

	# Write Central Directory
	cd_start := off;
	cd_size := 0;
	for(i = 0; i < nfiles; i++){
		nb := array of byte names[i];
		db := payloads[i];
		ch := array[46 + len nb] of byte;
		zip_put32(ch, 0, int 16r02014b50);	# Central dir header signature
		zip_put16(ch, 4, 20);			# Version made by
		zip_put16(ch, 6, 20);			# Version needed
		zip_put16(ch, 8, 0);			# Flags
		zip_put16(ch, 10, 0);			# Method: stored
		zip_put16(ch, 12, 0);			# Mod time
		zip_put16(ch, 14, 0);			# Mod date
		zip_put32(ch, 16, crcs[i]);		# CRC-32
		zip_put32(ch, 20, len db);		# Compressed size
		zip_put32(ch, 24, len db);		# Uncompressed size
		zip_put16(ch, 28, len nb);		# Filename length
		zip_put16(ch, 30, 0);			# Extra length
		zip_put16(ch, 32, 0);			# Comment length
		zip_put16(ch, 34, 0);			# Disk number
		zip_put16(ch, 36, 0);			# Internal attrs
		zip_put32(ch, 38, 0);			# External attrs
		zip_put32(ch, 42, offsets[i]);		# Local header offset
		ch[46:] = nb;
		if((werr := write_all(fd, ch)) != nil)
			return werr;
		cd_size += len ch;
	}

	# Write End of Central Directory (EOCD)
	eocd := array[22] of byte;
	zip_put32(eocd, 0, int 16r06054b50);		# EOCD signature
	zip_put16(eocd, 4, 0);				# Disk number
	zip_put16(eocd, 6, 0);				# CD start disk
	zip_put16(eocd, 8, nfiles);			# Entries on disk
	zip_put16(eocd, 10, nfiles);			# Total entries
	zip_put32(eocd, 12, cd_size);			# CD size
	zip_put32(eocd, 16, cd_start);			# CD offset
	zip_put16(eocd, 20, 0);				# Comment length
	return write_all(fd, eocd);
}

load_book(path: string): (ref Book, string)
{
	lp := tolower(path);
	if(len lp >= 4 && lp[len lp - 4:] == ".csv")
		return load_csv(path);
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return (nil, sys->sprint("cannot open %s: %r", path));
	hdr := array[4] of byte;
	n := sys->read(fd, hdr, len hdr);
	fd = nil;
	if(n >= 2 && hdr[0] == byte 'P' && hdr[1] == byte 'K')
		return load_ods(path);
	return load_s9(path);
}

cell_raw_text(b: ref Book, sidx, r, c: int): string
{
	cl := getcell(b, sidx, r, c);
	if(cl == nil)
		return "";
	return format_raw(cl);
}

push_undo(op: ref UndoOp)
{
	undo_stk = op :: undo_stk;
	redo_stk = nil;
}

# ---------------------------------------------------------------------------
# Scenario Dimension Engine (Lotus Improv / Quantrix-style sparse overlays)
# ---------------------------------------------------------------------------

find_override(ovs: list of ref CellOverride, sidx, r, c: int): ref CellOverride
{
	for(l := ovs; l != nil; l = tl l){
		ov := hd l;
		if(ov.sidx == sidx && ov.r == r && ov.c == c)
			return ov;
	}
	return nil;
}

is_overridden(b: ref Book, sidx, r, c: int): int
{
	if(b == nil || b.cur_scen <= 0 || b.scenarios == nil || b.cur_scen >= len b.scenarios)
		return 0;
	sc := b.scenarios[b.cur_scen];
	if(sc == nil) return 0;
	return find_override(sc.overrides, sidx, r, c) != nil;
}

ensure_base_snap(b: ref Book, sidx, r, c: int)
{
	if(find_override(b.base_snap, sidx, r, c) != nil)
		return;
	raw := cell_raw_text(b, sidx, r, c);
	b.base_snap = ref CellOverride(sidx, r, c, raw) :: b.base_snap;
}

remove_override_from(ovs: list of ref CellOverride, sidx, r, c: int): (list of ref CellOverride, int)
{
	out: list of ref CellOverride;
	found := 0;
	for(l := ovs; l != nil; l = tl l){
		ov := hd l;
		if(ov.sidx == sidx && ov.r == r && ov.c == c)
			found = 1;
		else
			out = ov :: out;
	}
	rev: list of ref CellOverride;
	for(l = out; l != nil; l = tl l)
		rev = hd l :: rev;
	return (rev, found);
}

set_scen_override(b: ref Book, scen_idx, sidx, r, c: int, raw: string)
{
	if(b.scenarios == nil || scen_idx <= 0 || scen_idx >= len b.scenarios || b.scenarios[scen_idx] == nil)
		return;
	sc := b.scenarios[scen_idx];
	ov := find_override(sc.overrides, sidx, r, c);
	if(ov != nil)
		ov.raw = raw;
	else
		sc.overrides = ref CellOverride(sidx, r, c, raw) :: sc.overrides;
}

del_scen_override(b: ref Book, scen_idx, sidx, r, c: int): int
{
	if(b.scenarios == nil || scen_idx <= 0 || scen_idx >= len b.scenarios || b.scenarios[scen_idx] == nil)
		return 0;
	(nl, found) := remove_override_from(b.scenarios[scen_idx].overrides, sidx, r, c);
	b.scenarios[scen_idx].overrides = nl;
	return found;
}

switch_scenario(b: ref Book, target: int): int
{
	if(b == nil || b.scenarios == nil || target < 0 || target >= len b.scenarios)
		return 0;
	if(target == b.cur_scen)
		return 1;
	# Restore Base values from snapshot
	for(l := b.base_snap; l != nil; l = tl l){
		ov := hd l;
		commit_cell(b, ov.sidx, ov.r, ov.c, ov.raw, 0);
	}
	b.base_snap = nil;
	b.cur_scen = target;
	# Apply target scenario overrides on top of Base
	if(target > 0 && b.scenarios[target] != nil){
		for(ol := b.scenarios[target].overrides; ol != nil; ol = tl ol){
			ov := hd ol;
			ensure_base_snap(b, ov.sidx, ov.r, ov.c);
			commit_cell(b, ov.sidx, ov.r, ov.c, ov.raw, 0);
		}
	}
	recalc(b);
	return 1;
}

add_scenario(b: ref Book, name: string, clone_cur: int): int
{
	if(b.scenarios == nil)
		b.scenarios = default_scenarios();
	n := len b.scenarios;
	if(trim(name) == "")
		name = sys->sprint("Scenario %d", n);
	ovs: list of ref CellOverride;
	if(clone_cur && b.cur_scen > 0 && b.cur_scen < n && b.scenarios[b.cur_scen] != nil){
		for(l := b.scenarios[b.cur_scen].overrides; l != nil; l = tl l){
			ov := hd l;
			ovs = ref CellOverride(ov.sidx, ov.r, ov.c, ov.raw) :: ovs;
		}
	}
	na := array[n + 1] of ref Scenario;
	na[0:] = b.scenarios;
	na[n] = ref Scenario(trim(name), ovs);
	b.scenarios = na;
	return n;
}

delete_scenario(b: ref Book, idx: int): int
{
	if(b.scenarios == nil || idx <= 0 || idx >= len b.scenarios)
		return 0;
	if(b.cur_scen == idx)
		switch_scenario(b, 0);
	else if(b.cur_scen > idx)
		b.cur_scen--;
	n := len b.scenarios;
	na := array[n - 1] of ref Scenario;
	k := 0;
	for(i := 0; i < n; i++){
		if(i != idx)
			na[k++] = b.scenarios[i];
	}
	b.scenarios = na;
	return 1;
}

find_scenario(b: ref Book, name: string): int
{
	if(b == nil || b.scenarios == nil)
		return -1;
	ln := tolower(trim(name));
	for(i := 0; i < len b.scenarios; i++){
		if(b.scenarios[i] != nil && tolower(trim(b.scenarios[i].name)) == ln)
			return i;
	}
	return -1;
}

revert_cell_to_base(b: ref Book, sidx, r, c, do_recalc: int): int
{
	if(b.cur_scen <= 0)
		return 0;
	if(!del_scen_override(b, b.cur_scen, sidx, r, c))
		return 0;
	snap := find_override(b.base_snap, sidx, r, c);
	if(snap != nil){
		commit_cell(b, sidx, r, c, snap.raw, 0);
		(nb, nil) := remove_override_from(b.base_snap, sidx, r, c);
		b.base_snap = nb;
	}
	if(do_recalc)
		recalc(b);
	return 1;
}

commit_cell_scen(b: ref Book, sidx, r, c: int, val: string, do_recalc: int)
{
	t := trim(val);
	if(b.cur_scen > 0){
		if(len t > 0 && t[0] == '='){
			# Shared formula edit: update Base formula and remove any scenario override on this cell
			del_scen_override(b, b.cur_scen, sidx, r, c);
			(nb, nil) := remove_override_from(b.base_snap, sidx, r, c);
			b.base_snap = nb;
			commit_cell(b, sidx, r, c, val, do_recalc);
		}else{
			# Scenario value override: snapshot Base value first, then record override
			ensure_base_snap(b, sidx, r, c);
			commit_cell(b, sidx, r, c, val, do_recalc);
			nw := cell_raw_text(b, sidx, r, c);
			set_scen_override(b, b.cur_scen, sidx, r, c, nw);
		}
	}else{
		commit_cell(b, sidx, r, c, val, do_recalc);
	}
}

commit_cell_undo(b: ref Book, sidx, r, c: int, val: string, do_recalc: int)
{
	old := cell_raw_text(b, sidx, r, c);
	commit_cell_scen(b, sidx, r, c, val, do_recalc);
	nw := cell_raw_text(b, sidx, r, c);
	if(old != nw)
		push_undo(ref UndoOp(sidx, r, c, old, nw));
}

do_undo(b: ref Book): int
{
	if(undo_stk == nil)
		return -1;
	op := hd undo_stk;
	undo_stk = tl undo_stk;
	redo_stk = op :: redo_stk;
	commit_cell_scen(b, op.sidx, op.r, op.c, op.old_raw, 1);
	if(op.sidx >= 0 && op.sidx < len b.sheets){
		b.sheets[op.sidx].cur_r = op.r;
		b.sheets[op.sidx].cur_c = op.c;
		sel_anc_r = op.r;
		sel_anc_c = op.c;
	}
	bar_notice = "Undo " + celladdr(op.r, op.c);
	return op.sidx;
}

do_redo(b: ref Book): int
{
	if(redo_stk == nil)
		return -1;
	op := hd redo_stk;
	redo_stk = tl redo_stk;
	undo_stk = op :: undo_stk;
	commit_cell_scen(b, op.sidx, op.r, op.c, op.new_raw, 1);
	if(op.sidx >= 0 && op.sidx < len b.sheets){
		b.sheets[op.sidx].cur_r = op.r;
		b.sheets[op.sidx].cur_c = op.c;
		sel_anc_r = op.r;
		sel_anc_c = op.c;
	}
	bar_notice = "Redo " + celladdr(op.r, op.c);
	return op.sidx;
}

copy_range_tsv(b: ref Book, sidx: int): string
{
	sh := b.sheets[sidx];
	(r0, c0, r1, c1) := sel_bounds(sh);
	out := "";
	for(r := r0; r <= r1; r++){
		if(r > r0) out += "\n";
		for(c := c0; c <= c1; c++){
			if(c > c0) out += "\t";
			cl := getcell(b, sidx, r, c);
			if(cl != nil)
				out += format_plain(cl);
		}
	}
	return out;
}

paste_range_tsv(b: ref Book, sidx: int, txt: string): int
{
	if(len txt == 0)
		return 0;
	sh := b.sheets[sidx];
	r := sh.cur_r;
	c0 := sh.cur_c;
	n := len txt;
	# Strip single trailing newline so copying a single row doesn't blank the row below
	if(n > 0 && txt[n - 1] == '\n') n--;
	if(n > 0 && txt[n - 1] == '\r') n--;
	start := 0;
	count := 0;
	for(i := 0; i <= n; i++){
		if(i == n || txt[i] == '\n'){
			line := txt[start:i];
			if(len line > 0 && line[len line - 1] == '\r')
				line = line[0:len line - 1];
			start = i + 1;
			c := c0;
			fstart := 0;
			ln := len line;
			for(j := 0; j <= ln; j++){
				if(j == ln || line[j] == '\t'){
					cellv := line[fstart:j];
					commit_cell_undo(b, sidx, r, c, cellv, 0);
					count++;
					c++;
					fstart = j + 1;
				}
			}
			r++;
		}
	}
	if(count > 0)
		recalc(b);
	return count;
}

find_next_cell(b: ref Book, sidx: int, query: string): int
{
	q := tolower(trim(query));
	if(len q == 0)
		return 0;
	sh := b.sheets[sidx];
	sr := sh.cur_r;
	sc := sh.cur_c;
	for(pass := 0; pass < 2; pass++){
		rstart := sr;
		if(pass == 1) rstart = 0;
		rend := sh.nrows;
		if(pass == 1) rend = sr + 1;
		for(r := rstart; r < rend && r < sh.nrows; r++){
			row := sh.rows[r];
			if(row == nil) continue;
			cstart := 0;
			if(pass == 0 && r == sr) cstart = sc + 1;
			for(c := cstart; c < len row; c++){
				cl := row[c];
				if(cl == nil) continue;
				hay := tolower(cl.disp + " " + cl.formula);
				if(contains_str(hay, q)){
					sh.cur_r = r;
					sh.cur_c = c;
					sel_anc_r = r;
					sel_anc_c = c;
					return 1;
				}
			}
		}
	}
	return 0;
}

contains_str(hay, needle: string): int
{
	hl := len hay;
	nl := len needle;
	if(nl == 0 || nl > hl) return 0;
	for(i := 0; i <= hl - nl; i++){
		if(hay[i:i+nl] == needle)
			return 1;
	}
	return 0;
}

add_new_sheet(b: ref Book): int
{
	idx := len b.sheets;
	sname := sys->sprint("Sheet%d", idx + 1);
	na := array[idx + 1] of ref Sheet;
	na[0:] = b.sheets;
	na[idx] = ref Sheet(sname, 50, 12, array[64] of array of ref Cell, nil, 0, 0, 0, 0);
	b.sheets = na;
	return idx;
}

# ---------------------------------------------------------------------------
# Live Synthetic 9P/Styx Filesystem (/mnt/sheet)
# ---------------------------------------------------------------------------

QKROOT:   con 0;
QKTOP:    con 1;  # 1=ctl, 2=event, 3=index, 4=apply
QKNAMES:  con 2;
QKNAME:   con 3;  # payload = index in book.names
QKSHEETS: con 4;
QKSHEET:  con 5;  # payload = sidx
QKSSUB:   con 6;  # payload = (sidx << 8) | sub (1=name, 2=tsv, 3=raw)
QKSVALD:  con 7;  # payload = sidx
QKSCELLD: con 8;  # payload = sidx
QKSVAL:   con 9;  # payload = (sidx << 36) | (r << 16) | c
QKSCELL:  con 10; # payload = (sidx << 36) | (r << 16) | c

QTOP_CTL:   con 1;
QTOP_EVENT: con 2;
QTOP_INDEX: con 3;
QTOP_APPLY: con 4;
QTOP_SCEN:  con 5;

QSUB_NAME:  con 1;
QSUB_TSV:   con 2;
QSUB_RAW:   con 3;

EvMsg: adt {
	op:   int;	# 1=read, 2=flush, 3=clunk, 4=drop, 5=emit, 6=close
	srv:  ref Styxserver;
	msg:  ref Tmsg.Read;
	id:   int;
	line: string;
	ack:  chan of int;
};

FsReq: adt {
	q:       big;
	offset:  big;
	count:   int;
	data:    array of byte;
	iswrite: int;
	rreply:  chan of (array of byte, string);
	wreply:  chan of (int, string);
};

evc: chan of ref EvMsg;

mkqid(kind: int, payload: big): big
{
	return (big kind << 56) | (payload & ((big 1 << 56) - big 1));
}

qkind(q: big): int
{
	return int (q >> 56);
}

qpay(q: big): big
{
	return q & ((big 1 << 56) - big 1);
}

mkcellq(kind, sidx, r, c: int): big
{
	p := (big sidx << 36) | (big (r & 16rfffff) << 16) | big (c & 16rffff);
	return mkqid(kind, p);
}

decode_cellq(q: big): (int, int, int)
{
	p := qpay(q);
	sidx := int (p >> 36);
	r := int ((p >> 16) & big 16rfffff);
	c := int (p & big 16rffff);
	return (sidx, r, c);
}

mkdirent(q: big, name: string, mode: int, length: big): ref Sys->Dir
{
	d := ref sys->zerodir;
	d.name = name;
	d.uid = "inferno";
	d.gid = "inferno";
	d.muid = "inferno";
	qtype := Sys->QTFILE;
	if(mode & Sys->DMDIR)
		qtype = Sys->QTDIR;
	d.qid = Sys->Qid(q, 0, qtype);
	d.mode = mode;
	d.length = length;
	return d;
}

get_named_by_idx(b: ref Book, idx: int): ref NamedRange
{
	i := 0;
	for(nl := b.names; nl != nil; nl = tl nl){
		if(i == idx)
			return hd nl;
		i++;
	}
	return nil;
}

stat_q(b: ref Book, q: big): (ref Sys->Dir, string)
{
	k := qkind(q);
	p := qpay(q);
	case k {
	QKROOT =>
		return (mkdirent(q, "/", Sys->DMDIR | 8r555, big 0), nil);
	QKTOP =>
		case int p {
		QTOP_CTL =>   return (mkdirent(q, "ctl",   8r666, big 0), nil);
		QTOP_EVENT => return (mkdirent(q, "event", 8r444, big 0), nil);
		QTOP_INDEX => return (mkdirent(q, "index", 8r444, big 0), nil);
		QTOP_APPLY => return (mkdirent(q, "apply", 8r222, big 0), nil);
		QTOP_SCEN =>  return (mkdirent(q, "scenarios", 8r444, big 0), nil);
		}
	QKNAMES =>
		return (mkdirent(q, "names", Sys->DMDIR | 8r555, big 0), nil);
	QKNAME =>
		nr := get_named_by_idx(b, int p);
		if(nr != nil)
			return (mkdirent(q, nr.name, 8r666, big 0), nil);
	QKSHEETS =>
		return (mkdirent(q, "sheets", Sys->DMDIR | 8r555, big 0), nil);
	QKSHEET =>
		si := int p;
		if(si >= 0 && si < len b.sheets)
			return (mkdirent(q, string si, Sys->DMDIR | 8r555, big 0), nil);
	QKSSUB =>
		si := int (p >> 8);
		sub := int (p & big 16rff);
		if(si >= 0 && si < len b.sheets){
			case sub {
			QSUB_NAME => return (mkdirent(q, "name", 8r444, big 0), nil);
			QSUB_TSV  => return (mkdirent(q, "tsv",  8r444, big 0), nil);
			QSUB_RAW  => return (mkdirent(q, "raw",  8r444, big 0), nil);
			}
		}
	QKSVALD =>
		si := int p;
		if(si >= 0 && si < len b.sheets)
			return (mkdirent(q, "val", Sys->DMDIR | 8r555, big 0), nil);
	QKSCELLD =>
		si := int p;
		if(si >= 0 && si < len b.sheets)
			return (mkdirent(q, "cell", Sys->DMDIR | 8r555, big 0), nil);
	QKSVAL =>
		(si, r, c) := decode_cellq(q);
		if(si >= 0 && si < len b.sheets)
			return (mkdirent(q, celladdr(r, c), 8r444, big 0), nil);
	QKSCELL =>
		(si, r, c) := decode_cellq(q);
		if(si >= 0 && si < len b.sheets)
			return (mkdirent(q, celladdr(r, c), 8r666, big 0), nil);
	}
	return (nil, Styxservers->Enotfound);
}

walk_q(b: ref Book, pq: big, name: string): (ref Sys->Dir, string)
{
	if(name == ".."){
		k := qkind(pq);
		p := qpay(pq);
		case k {
		QKROOT =>   return stat_q(b, pq);
		QKTOP or QKNAMES or QKSHEETS =>
			return stat_q(b, mkqid(QKROOT, big 0));
		QKNAME =>
			return stat_q(b, mkqid(QKNAMES, big 0));
		QKSHEET =>
			return stat_q(b, mkqid(QKSHEETS, big 0));
		QKSSUB =>
			return stat_q(b, mkqid(QKSHEET, p >> 8));
		QKSVALD or QKSCELLD =>
			return stat_q(b, mkqid(QKSHEET, p));
		QKSVAL =>
			(si, nil, nil) := decode_cellq(pq);
			return stat_q(b, mkqid(QKSVALD, big si));
		QKSCELL =>
			(si, nil, nil) := decode_cellq(pq);
			return stat_q(b, mkqid(QKSCELLD, big si));
		}
		return stat_q(b, mkqid(QKROOT, big 0));
	}

	k := qkind(pq);
	p := qpay(pq);
	case k {
	QKROOT =>
		case name {
		"ctl"       => return stat_q(b, mkqid(QKTOP, big QTOP_CTL));
		"event"     => return stat_q(b, mkqid(QKTOP, big QTOP_EVENT));
		"index"     => return stat_q(b, mkqid(QKTOP, big QTOP_INDEX));
		"apply"     => return stat_q(b, mkqid(QKTOP, big QTOP_APPLY));
		"scenarios" => return stat_q(b, mkqid(QKTOP, big QTOP_SCEN));
		"names"     => return stat_q(b, mkqid(QKNAMES, big 0));
		"sheets"    => return stat_q(b, mkqid(QKSHEETS, big 0));
		}
	QKNAMES =>
		i := 0;
		for(nl := b.names; nl != nil; nl = tl nl){
			nr := hd nl;
			if(nr.name == name || tolower(nr.name) == tolower(name))
				return stat_q(b, mkqid(QKNAME, big i));
			i++;
		}
	QKSHEETS =>
		isd := len name > 0;
		for(i := 0; i < len name; i++)
			if(name[i] < '0' || name[i] > '9')
				isd = 0;
		if(isd){
			si := int name;
			if(si >= 0 && si < len b.sheets)
				return stat_q(b, mkqid(QKSHEET, big si));
		}
	QKSHEET =>
		si := int p;
		if(si >= 0 && si < len b.sheets){
			case name {
			"name" => return stat_q(b, mkqid(QKSSUB, (big si << 8) | big QSUB_NAME));
			"tsv"  => return stat_q(b, mkqid(QKSSUB, (big si << 8) | big QSUB_TSV));
			"raw"  => return stat_q(b, mkqid(QKSSUB, (big si << 8) | big QSUB_RAW));
			"val"  => return stat_q(b, mkqid(QKSVALD, big si));
			"cell" => return stat_q(b, mkqid(QKSCELLD, big si));
			}
		}
	QKSVALD =>
		si := int p;
		(r, c, ok) := parse_a1(name);
		if(ok && si >= 0 && si < len b.sheets)
			return stat_q(b, mkcellq(QKSVAL, si, r, c));
	QKSCELLD =>
		si := int p;
		(r, c, ok) := parse_a1(name);
		if(ok && si >= 0 && si < len b.sheets)
			return stat_q(b, mkcellq(QKSCELL, si, r, c));
	}
	return (nil, Styxservers->Enotfound);
}

readdir_q(b: ref Book, q: big, offset, count: int, reply: chan of (ref Sys->Dir, string))
{
	k := qkind(q);
	p := qpay(q);
	ents: list of ref Sys->Dir;

	case k {
	QKROOT =>
		ents = mkdirent(mkqid(QKSHEETS, big 0), "sheets", Sys->DMDIR | 8r555, big 0) ::
		       mkdirent(mkqid(QKNAMES, big 0),  "names",  Sys->DMDIR | 8r555, big 0) ::
		       mkdirent(mkqid(QKTOP, big QTOP_SCEN),  "scenarios", 8r444, big 0) ::
		       mkdirent(mkqid(QKTOP, big QTOP_APPLY), "apply", 8r222, big 0) ::
		       mkdirent(mkqid(QKTOP, big QTOP_INDEX), "index", 8r444, big 0) ::
		       mkdirent(mkqid(QKTOP, big QTOP_EVENT), "event", 8r444, big 0) ::
		       mkdirent(mkqid(QKTOP, big QTOP_CTL),   "ctl",   8r666, big 0) :: nil;
	QKNAMES =>
		i := 0;
		for(nl := b.names; nl != nil; nl = tl nl){
			nr := hd nl;
			ents = mkdirent(mkqid(QKNAME, big i), nr.name, 8r666, big 0) :: ents;
			i++;
		}
	QKSHEETS =>
		for(si := len b.sheets - 1; si >= 0; si--)
			ents = mkdirent(mkqid(QKSHEET, big si), string si, Sys->DMDIR | 8r555, big 0) :: ents;
	QKSHEET =>
		si := int p;
		if(si >= 0 && si < len b.sheets){
			ents = mkdirent(mkqid(QKSCELLD, big si), "cell", Sys->DMDIR | 8r555, big 0) ::
			       mkdirent(mkqid(QKSVALD,  big si), "val",  Sys->DMDIR | 8r555, big 0) ::
			       mkdirent(mkqid(QKSSUB, (big si << 8) | big QSUB_RAW),  "raw",  8r444, big 0) ::
			       mkdirent(mkqid(QKSSUB, (big si << 8) | big QSUB_TSV),  "tsv",  8r444, big 0) ::
			       mkdirent(mkqid(QKSSUB, (big si << 8) | big QSUB_NAME), "name", 8r444, big 0) :: nil;
		}
	QKSVALD or QKSCELLD =>
		si := int p;
		if(si >= 0 && si < len b.sheets){
			sh := b.sheets[si];
			ck := QKSVAL;
			mode := 8r444;
			if(k == QKSCELLD){
				ck = QKSCELL;
				mode = 8r666;
			}
			idx := 0;
			sent := 0;
			for(r := 0; r < sh.nrows && sent < count; r++){
				row := sh.rows[r];
				if(row == nil) continue;
				for(c := 0; c < len row && sent < count; c++){
					if(row[c] == nil) continue;
					if(len row[c].formula == 0 && len row[c].disp == 0) continue;
					if(idx >= offset){
						reply <-= (mkdirent(mkcellq(ck, si, r, c), celladdr(r, c), mode, big 0), nil);
						sent++;
					}
					idx++;
				}
			}
			reply <-= (nil, nil);
			return;
		}
	}

	# Reverse non-cell list so order is natural, then skip offset and emit count
	rev: list of ref Sys->Dir;
	for(l := ents; l != nil; l = tl l)
		rev = hd l :: rev;
	idx := 0;
	sent := 0;
	for(l = rev; l != nil && sent < count; l = tl l){
		if(idx >= offset){
			reply <-= (hd l, nil);
			sent++;
		}
		idx++;
	}
	reply <-= (nil, nil);
}

handle_navop(b: ref Book, op: ref Navop)
{
	pick m := op {
	Stat =>
		m.reply <-= stat_q(b, m.path);
	Walk =>
		m.reply <-= walk_q(b, m.path, m.name);
	Readdir =>
		readdir_q(b, m.path, m.offset, m.count, m.reply);
	}
}

styx_loop(tchan: chan of ref Tmsg, srv: ref Styxserver, reqc: chan of ref FsReq)
{
	while((gm := <-tchan) != nil){
		pick m := gm {
		Readerror =>
			break;
		Flush =>
			if(evc != nil){
				ack := chan of int;
				evc <-= ref EvMsg(2, srv, nil, m.oldtag, nil, ack);
				<-ack;
			}
			srv.default(gm);
		Clunk =>
			if(evc != nil){
				ack := chan of int;
				evc <-= ref EvMsg(3, srv, nil, m.fid, nil, ack);
				<-ack;
			}
			srv.default(gm);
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
			if(qkind(c.path) == QKTOP && int qpay(c.path) == QTOP_EVENT){
				if(evc != nil)
					evc <-= ref EvMsg(1, srv, m, 0, nil, nil);
				else
					srv.reply(ref Rmsg.Read(m.tag, array[0] of byte));
				continue;
			}
			rc := chan of (array of byte, string);
			reqc <-= ref FsReq(c.path, m.offset, m.count, nil, 0, rc, nil);
			(data, rerr) := <-rc;
			if(rerr != nil)
				srv.reply(ref Rmsg.Error(m.tag, rerr));
			else
				srv.reply(styxservers->readbytes(m, data));
		Write =>
			(c, err) := srv.canwrite(m);
			if(c == nil){
				srv.reply(ref Rmsg.Error(m.tag, err));
				continue;
			}
			wc := chan of (int, string);
			reqc <-= ref FsReq(c.path, m.offset, len m.data, m.data, 1, nil, wc);
			(nw, werr) := <-wc;
			if(werr != nil)
				srv.reply(ref Rmsg.Error(m.tag, werr));
			else
				srv.reply(ref Rmsg.Write(m.tag, nw));
		* =>
			srv.default(gm);
		}
	}
	if(evc != nil)
		evc <-= ref EvMsg(4, srv, nil, 0, nil, nil);
}

batch_mode := 0;

ev_loop(ch: chan of ref EvMsg)
{
	waiters: list of (ref Styxserver, ref Tmsg.Read);
	queue: list of string;
	closed := 0;
	for(;;){
		em := <-ch;
		if(em == nil)
			return;
		case em.op {
		1 =>	# read /mnt/sheet/event
			if(closed || em.srv == nil || em.msg == nil)
				break;
			if(queue != nil){
				# FIFO pop
				rev: list of string;
				for(l := queue; l != nil; l = tl l) rev = hd l :: rev;
				ev := hd rev;
				queue = nil;
				for(l = tl rev; l != nil; l = tl l) queue = hd l :: queue;
				d := array of byte ev;
				if(len d > em.msg.count) d = d[0:em.msg.count];
				em.srv.reply(ref Rmsg.Read(em.msg.tag, d));
			}else{
				waiters = (em.srv, em.msg) :: waiters;
			}
		2 or 3 or 4 =>	# flush / clunk / drop
			kept: list of (ref Styxserver, ref Tmsg.Read);
			for(l := waiters; l != nil; l = tl l){
				(ws, wm) := hd l;
				drop := 0;
				if(ws == em.srv){
					if(em.op == 4) drop = 1;
					else if(em.op == 2 && wm.tag == em.id) drop = 1;
					else if(em.op == 3 && wm.fid == em.id) drop = 1;
				}
				if(!drop) kept = (ws, wm) :: kept;
			}
			waiters = kept;
			if(em.ack != nil) em.ack <-= 1;
		5 =>	# emit
			if(closed)
				break;
			if(waiters != nil){
				data := array of byte em.line;
				for(l := waiters; l != nil; l = tl l){
					(ws, wm) := hd l;
					d := data;
					if(len d > wm.count) d = d[0:wm.count];
					ws.reply(ref Rmsg.Read(wm.tag, d));
				}
				waiters = nil;
			}else if(len queue < 32){
				queue = em.line :: queue;
			}
		6 =>	# close
			closed = 1;
			waiters = nil;
			queue = nil;
			if(em.ack != nil) em.ack <-= 1;
		}
	}
}

emit_event(srv: ref Styxserver, line: string)
{
	if(srv == nil || fs_closing || evc == nil)
		return;
	evc <-= ref EvMsg(5, nil, nil, 0, line, nil);
}

handle_fsreq(srv: ref Styxserver, b: ref Book, cur_sheet: int, req: ref FsReq): (ref Book, int, int)
{
	k := qkind(req.q);
	p := qpay(req.q);

	if(!req.iswrite){
		s := "";
		case k {
		QKTOP =>
			case int p {
			QTOP_CTL =>
				s = sys->sprint("batch %d\nsheet %d\nscenario %d\n", batch_mode, cur_sheet, b.cur_scen);
			QTOP_INDEX =>
				for(si := 0; si < len b.sheets; si++){
					sh := b.sheets[si];
					s += sys->sprint("%d\t%d\t%d\t%s\n", si, sh.nrows, sh.ncols, sh.name);
				}
			QTOP_SCEN =>
				if(b.scenarios != nil){
					for(k := 0; k < len b.scenarios; k++){
						sc := b.scenarios[k];
						if(sc == nil) continue;
						mk := " ";
						if(k == b.cur_scen) mk = "*";
						s += sys->sprint("%d\t%s\t%d\t%s\n", k, mk, len sc.overrides, sc.name);
					}
				}
			}
		QKNAME =>
			nr := get_named_by_idx(b, int p);
			if(nr == nil){
				req.rreply <-= (nil, Styxservers->Enotfound);
				return (b, cur_sheet, 0);
			}
			s = format_plain(getcell(b, nr.sheetidx, nr.row, nr.col)) + "\n";
		QKSSUB =>
			si := int (p >> 8);
			sub := int (p & big 16rff);
			if(si < 0 || si >= len b.sheets){
				req.rreply <-= (nil, Styxservers->Enotfound);
				return (b, cur_sheet, 0);
			}
			case sub {
			QSUB_NAME => s = b.sheets[si].name + "\n";
			QSUB_TSV  => s = sheet_tsv(b.sheets[si]);
			QSUB_RAW  => s = sheet_raw_s9(b, si);
			}
		QKSVAL =>
			(si, r, c) := decode_cellq(req.q);
			s = format_plain(getcell(b, si, r, c)) + "\n";
		QKSCELL =>
			(si, r, c) := decode_cellq(req.q);
			s = format_raw(getcell(b, si, r, c)) + "\n";
		* =>
			req.rreply <-= (nil, Styxservers->Enotfound);
			return (b, cur_sheet, 0);
		}
		req.rreply <-= (array of byte s, nil);
		return (b, cur_sheet, 0);
	}

	# Write request
	txt := string req.data;
	nw := len req.data;
	dirty := 0;

	case k {
	QKTOP =>
		case int p {
		QTOP_CTL =>
			cmd := trim(txt);
			(nargs, args) := sys->tokenize(cmd, " \t\n\r");
			if(nargs == 0){
				req.wreply <-= (nw, nil);
				return (b, cur_sheet, 0);
			}
			op := hd args;
			case op {
			"recalc" =>
				recalc(b);
				emit_event(srv, "recalc\n");
				dirty = 1;
			"batch" =>
				if(tl args != nil && hd tl args == "on"){
					batch_mode = 1;
				}else{
					batch_mode = 0;
					recalc(b);
					emit_event(srv, "recalc\n");
					dirty = 1;
				}
			"sheet" =>
				if(tl args != nil){
					targ := trim(cmd[len "sheet":]);
					si := findsheet(b, targ);
					if(si < 0){
						isd := len targ > 0;
						for(i := 0; i < len targ; i++)
							if(targ[i] < '0' || targ[i] > '9') isd = 0;
						if(isd && int targ >= 0 && int targ < len b.sheets)
							si = int targ;
					}
					if(si >= 0){
						cur_sheet = si;
						dirty = 1;
					}else{
						req.wreply <-= (0, "unknown sheet");
						return (b, cur_sheet, 0);
					}
				}
			"save" =>
				if(tl args == nil){
					req.wreply <-= (0, "usage: save path");
					return (b, cur_sheet, 0);
				}
				serr := save_s9(b, trim(cmd[len "save":]));
				if(serr != nil){
					req.wreply <-= (0, serr);
					return (b, cur_sheet, 0);
				}
			"load" =>
				if(tl args == nil){
					req.wreply <-= (0, "usage: load path");
					return (b, cur_sheet, 0);
				}
				(nb, lerr) := load_book(trim(cmd[len "load":]));
				if(lerr != nil){
					req.wreply <-= (0, lerr);
					return (b, cur_sheet, 0);
				}
				b = nb;
				recalc(b);
				if(cur_sheet >= len b.sheets)
					cur_sheet = 0;
				emit_event(srv, "load\n");
				dirty = 1;
			"sync" =>
				if(syncc != nil)
					spawn sync_9p_worker(0, syncc);
			"scenario" =>
				if(tl args != nil){
					targ := trim(cmd[len "scenario":]);
					idx := find_scenario(b, targ);
					if(idx < 0){
						isd := len targ > 0;
						for(i := 0; i < len targ; i++)
							if(targ[i] < '0' || targ[i] > '9') isd = 0;
						if(isd && b.scenarios != nil && int targ >= 0 && int targ < len b.scenarios)
							idx = int targ;
					}
					if(idx >= 0 && switch_scenario(b, idx)){
						emit_event(srv, "recalc\n");
						dirty = 1;
					}else{
						req.wreply <-= (0, "unknown scenario");
						return (b, cur_sheet, 0);
					}
				}
			* =>
				req.wreply <-= (0, "unknown ctl command");
				return (b, cur_sheet, 0);
			}
			req.wreply <-= (nw, nil);
			return (b, cur_sheet, dirty);
		QTOP_APPLY =>
			(nil, aerr) := apply_s9_text(b, txt);
			if(aerr != nil){
				req.wreply <-= (0, aerr);
				return (b, cur_sheet, 0);
			}
			if(!batch_mode){
				recalc(b);
				emit_event(srv, "recalc\n");
				dirty = 1;
			}
			req.wreply <-= (nw, nil);
			return (b, cur_sheet, dirty);
		* =>
			req.wreply <-= (0, Styxservers->Eperm);
			return (b, cur_sheet, 0);
		}
	QKNAME =>
		nr := get_named_by_idx(b, int p);
		if(nr == nil || nr.sheetidx < 0){
			req.wreply <-= (0, Styxservers->Enotfound);
			return (b, cur_sheet, 0);
		}
		commit_cell(b, nr.sheetidx, nr.row, nr.col, txt, !batch_mode);
		if(!batch_mode){
			cl := getcell(b, nr.sheetidx, nr.row, nr.col);
			emit_event(srv, sys->sprint("set %d %s %s\n", nr.sheetidx, celladdr(nr.row, nr.col), format_plain(cl)));
			dirty = 1;
		}
		req.wreply <-= (nw, nil);
		return (b, cur_sheet, dirty);
	QKSCELL =>
		(si, r, c) := decode_cellq(req.q);
		if(si < 0 || si >= len b.sheets){
			req.wreply <-= (0, Styxservers->Enotfound);
			return (b, cur_sheet, 0);
		}
		commit_cell(b, si, r, c, txt, !batch_mode);
		if(!batch_mode){
			cl := getcell(b, si, r, c);
			emit_event(srv, sys->sprint("set %d %s %s\n", si, celladdr(r, c), format_plain(cl)));
			dirty = 1;
		}
		req.wreply <-= (nw, nil);
		return (b, cur_sheet, dirty);
	}

	req.wreply <-= (0, Styxservers->Eperm);
	return (b, cur_sheet, 0);
}

SHEET_ADDR_FILE: con "/tmp/sheet.addr";

listen_cfd: ref Sys->FD;
tcp_cfds: list of ref Sys->FD;
fs_closing := 0;
sheet_bound_addr := "";
listen_donec: chan of int;

listen_sheetfs(navc: chan of ref Navop, reqc: chan of ref FsReq)
{
	ok := -1;
	c: Sys->Connection;
	bound_addr := "";
	for(port := 19900; port < 19910; port++){
		addr := sys->sprint("tcp!127.0.0.1!%d", port);
		(ok, c) = sys->announce(addr);
		if(ok >= 0){
			bound_addr = addr;
			break;
		}
	}
	if(ok < 0){
		if(listen_donec != nil) listen_donec <-= 1;
		return;
	}
	sheet_bound_addr = bound_addr;
	afd := sys->create(SHEET_ADDR_FILE, Sys->OWRITE, 8r664);
	if(afd != nil)
		sys->fprint(afd, "%s\n", bound_addr);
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
			if(nc.cfd != nil)
				sys->fprint(nc.cfd, "hangup");
			dfd = nil;
			if(listen_donec != nil) listen_donec <-= 1;
			return;
		}
		if(nc.cfd != nil)
			tcp_cfds = nc.cfd :: tcp_cfds;
		(tchan, srv) := Styxserver.new(dfd, Navigator.new(navc), mkqid(QKROOT, big 0));
		dfd = nil;
		spawn styx_loop(tchan, srv, reqc);
	}
}

shutdown_sheetfs(mountpt: string)
{
	fs_closing = 1;
	if(evc != nil){
		ack := chan of int;
		evc <-= ref EvMsg(6, nil, nil, 0, nil, ack);
		<-ack;
	}
	sys->remove(SHEET_ADDR_FILE);
	if(sheet_bound_addr != ""){
		sys->dial(sheet_bound_addr, nil);
		if(listen_donec != nil)
			<-listen_donec;
		sheet_bound_addr = "";
	}
	if(listen_cfd != nil){
		sys->fprint(listen_cfd, "hangup");
		listen_cfd = nil;
	}
	for(l := tcp_cfds; l != nil; l = tl l){
		cfd := hd l;
		if(cfd != nil)
			sys->fprint(cfd, "hangup");
	}
	tcp_cfds = nil;
	sys->unmount(nil, mountpt);
}

mount_sheetfs(fd: ref Sys->FD, mountpt: string)
{
	if(sys->mount(fd, nil, mountpt, Sys->MREPL, nil) < 0)
		sys->fprint(sys->fildes(2), "wm/sheet: mount %s failed: %r\n", mountpt);
}

start_sheetfs(mountpt: string): (ref Styxserver, chan of ref Navop, chan of ref FsReq)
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
	evc = chan of ref EvMsg;
	spawn ev_loop(evc);
	(tchan, srv) := Styxserver.new(fds[0], Navigator.new(navc), mkqid(QKROOT, big 0));
	fds[0] = nil;
	spawn styx_loop(tchan, srv, reqc);
	# Mount asynchronously so the main alt loop can service Tattach's Navop.Stat
	spawn mount_sheetfs(fds[1], mountpt);
	listen_donec = chan of int;
	spawn listen_sheetfs(navc, reqc);
	return (srv, navc, reqc);
}

Sync9pMsg: adt {
	have_nw: int;
	inv: string;
	ks_p: string;
	ks_b: string;
	nw_src: string;
	have_prop: int;
	home_val: string;
	prop_src: string;
	have_sp: int;
	spend: string;
};

syncc: chan of ref Sync9pMsg;

read_small_file(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return "";
	buf := array[4096] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return "";
	return string buf[0:n];
}

parse_nw_components(txt: string): (int, string, string, string)
{
	inv := ""; ks_p := ""; ks_b := "";
	(nil, lines) := sys->tokenize(txt, "\n\r");
	for(; lines != nil; lines = tl lines){
		ln := trim(hd lines);
		if(len ln == 0 || ln[0] == '#')
			continue;
		(nf, flds) := sys->tokenize(ln, "\t");
		if(nf >= 2){
			k := tolower(trim(hd flds));
			v := trim(hd tl flds);
			if(k == "investments") inv = v;
			else if(k == "retirement 1") ks_p = v;
			else if(k == "retirement 2") ks_b = v;
		}
	}
	if(inv != "" && ks_p != "" && ks_b != "")
		return (1, inv, ks_p, ks_b);
	return (0, "", "", "");
}

parse_nw_tsv_fallback(path: string): (int, string, string, string)
{
	txt := read_small_file(path);
	if(txt == "")
		return (0, "", "", "");
	last := "";
	(nil, lines) := sys->tokenize(txt, "\n\r");
	for(; lines != nil; lines = tl lines){
		ln := trim(hd lines);
		if(len ln > 0 && ln[0] != '#')
			last = ln;
	}
	if(last == "")
		return (0, "", "", "");
	# date\tretirement_1\tretirement_2\temergency\tinvestments\tinv_property\thome\ttotal
	(nf, flds) := sys->tokenize(last, "\t");
	if(nf < 5)
		return (0, "", "", "");
	flds = tl flds; # skip date
	ks_p := trim(hd flds); flds = tl flds;
	ks_b := trim(hd flds); flds = tl flds;
	flds = tl flds; # skip emergency
	inv := trim(hd flds);
	if(inv != "" && ks_p != "" && ks_b != "")
		return (1, inv, ks_p, ks_b);
	return (0, "", "", "");
}

parse_prop_summary(txt: string): (int, string)
{
	(nil, lines) := sys->tokenize(txt, "\n\r");
	for(; lines != nil; lines = tl lines){
		ln := trim(hd lines);
		if(len ln == 0 || ln[0] == '#')
			continue;
		(nf, flds) := sys->tokenize(ln, "\t");
		if(nf >= 2 && tolower(trim(hd flds)) == "home_realistic"){
			v := trim(hd tl flds);
			if(v != "" && real v > 0.0)
				return (1, v);
		}
	}
	return (0, "");
}

parse_prop_history_fallback(path: string): (int, string)
{
	txt := read_small_file(path);
	if(txt == "")
		return (0, "");
	val := "";
	(nil, lines) := sys->tokenize(txt, "\n\r");
	for(; lines != nil; lines = tl lines){
		ln := trim(hd lines);
		if(len ln == 0 || ln[0] == '#')
			continue;
		# date\tkey\tqv_est\thomes_est\toneroof_est\tblended_avm\trealistic_est\t...
		(nf, flds) := sys->tokenize(ln, "\t");
		if(nf >= 7){
			flds = tl flds; # skip date
			key := tolower(trim(hd flds)); flds = tl flds;
			if(key == "karori"){
				flds = tl tl tl tl flds; # skip qv, homes, oneroof, blended
				val = trim(hd flds);
			}
		}
	}
	if(val != "" && real val > 0.0)
		return (1, val);
	return (0, "");
}

sync_9p_worker(delay_ms: int, outc: chan of ref Sync9pMsg)
{
	if(delay_ms > 0)
		sys->sleep(delay_ms);

	have_nw := 0; inv := ""; ks_p := ""; ks_b := ""; nw_src := "";
	nwaddr := trim(read_small_file("/tmp/networth.addr"));
	if(nwaddr != ""){
		sys->unmount(nil, "/mnt/networth");
		(ok, c) := sys->dial(nwaddr, nil);
		if(ok >= 0 && sys->mount(c.dfd, nil, "/mnt/networth", Sys->MREPL, nil) >= 0){
			(have_nw, inv, ks_p, ks_b) = parse_nw_components(read_small_file("/mnt/networth/components"));
			if(have_nw) nw_src = "/mnt/networth";
		}
	}
	if(!have_nw){
		(have_nw, inv, ks_p, ks_b) = parse_nw_tsv_fallback("/usr/inferno/lib/networth.tsv");
		if(have_nw) nw_src = "networth.tsv";
	}

	have_prop := 0; home_val := ""; prop_src := "";
	paddr := trim(read_small_file("/tmp/property.addr"));
	if(paddr != ""){
		sys->unmount(nil, "/mnt/property");
		(okp, cp) := sys->dial(paddr, nil);
		if(okp >= 0 && sys->mount(cp.dfd, nil, "/mnt/property", Sys->MREPL, nil) >= 0){
			(have_prop, home_val) = parse_prop_summary(read_small_file("/mnt/property/summary"));
			if(have_prop) prop_src = "/mnt/property";
		}
	}
	if(!have_prop){
		(have_prop, home_val) = parse_prop_history_fallback("/usr/inferno/lib/property_history.tsv");
		if(have_prop) prop_src = "property_history.tsv";
	}

	have_sp := 0; spend := "";
	spaddr := trim(read_small_file("/tmp/spend.addr"));
	if(spaddr != ""){
		sys->unmount(nil, "/mnt/spend");
		(ok2, c2) := sys->dial(spaddr, nil);
		if(ok2 >= 0 && sys->mount(c2.dfd, nil, "/mnt/spend", Sys->MREPL, nil) >= 0){
			val := trim(read_small_file("/mnt/spend/annual_spend"));
			if(val != "" && real val > 0.0){
				have_sp = 1;
				spend = val;
			}
		}
	}

	outc <-= ref Sync9pMsg(have_nw, inv, ks_p, ks_b, nw_src, have_prop, home_val, prop_src, have_sp, spend);
}

apply_9p_sync(b: ref Book, srv: ref Styxserver, msg: ref Sync9pMsg): (int, string)
{
	changed := 0;
	parts := "";
	psi := -1;
	for(i := 0; i < len b.sheets; i++){
		if(tolower(trim(b.sheets[i].name)) == "playground"){
			psi = i;
			break;
		}
	}
	if(msg.have_nw && psi >= 0){
		# E4 = Investments, F4 = Retirement 1, G4 = Retirement 2
		commit_cell(b, psi, 3, 4, msg.inv, 0);
		commit_cell(b, psi, 3, 5, msg.ks_p, 0);
		commit_cell(b, psi, 3, 6, msg.ks_b, 0);
		changed = 1;
		parts = sys->sprint("E4:G4 ($%s/$%s/$%s)", msg.inv, msg.ks_p, msg.ks_b);
	}
	if(msg.have_prop && psi >= 0){
		# K5 (row 4, col 10) = Home realistic valuation from /mnt/property
		commit_cell(b, psi, 4, 10, msg.home_val, 0);
		changed = 1;
		if(parts != "") parts += " + ";
		parts += "K5=$" + msg.home_val;
	}
	if(msg.have_sp){
		for(l := b.names; l != nil; l = tl l){
			nr := hd l;
			if(nr.name == "annual_spend" && nr.sheetidx >= 0){
				commit_cell(b, nr.sheetidx, nr.row, nr.col, msg.spend, 0);
				changed = 1;
				if(parts != "") parts += " + ";
				parts += "spend=$" + msg.spend;
				break;
			}
		}
	}
	if(changed){
		recalc(b);
		emit_event(srv, "recalc\n");
		return (1, "Synced " + parts);
	}
	return (0, "No 9P peers ready (start Net Worth, Property, or Spending)");
}

ensure_visible(win: ref Window, sh: ref Sheet)
{
	if(win.image == nil)
		return;
	vis_rows := (win.image.r.dy() - BAR_H - TAB_H - SB_W - HDR_H) / ROW_H;
	if(vis_rows < 1) vis_rows = 1;
	if(sh.cur_r < sh.top_r)
		sh.top_r = sh.cur_r;
	else if(sh.cur_r >= sh.top_r + vis_rows)
		sh.top_r = sh.cur_r - vis_rows + 1;

	if(sh.cur_c < sh.left_c)
		sh.left_c = sh.cur_c;
	else{
		# Ensure cur_c fits in visible width
		avail := win.image.r.dx() - ROWH_W - SB_W;
		wsum := 0;
		for(c := sh.left_c; c <= sh.cur_c; c++)
			wsum += colwidth(sh, c);
		while(wsum > avail && sh.left_c < sh.cur_c){
			wsum -= colwidth(sh, sh.left_c);
			sh.left_c++;
		}
	}
}

endswith(s, suf: string): int
{
	if(len s < len suf)
		return 0;
	return tolower(s[len s - len suf:]) == suf;
}

new_blank_book(): ref Book
{
	rows := array[50] of array of ref Cell;
	sh := ref Sheet("Sheet1", 50, 12, rows, nil, 0, 0, 0, 0);
	return ref Book(DEFAULT_DIR + "/untitled.s9", array[] of { sh }, nil, default_scenarios(), 0, nil);
}

find_default_ods(): string
{
	(ok, nil) := sys->stat(DEFAULT_ODS);
	if(ok == 0)
		return DEFAULT_ODS;
	fd := sys->open(DEFAULT_DIR, Sys->OREAD);
	if(fd == nil)
		return "";
	best_ods := "";
	best_ods_mt := 0;
	best_s9 := "";
	best_s9_mt := 0;
	for(;;){
		(n, dirs) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < n; i++){
			if((dirs[i].mode & Sys->DMDIR) != 0)
				continue;
			name := dirs[i].name;
			if(endswith(name, ".ods")){
				if(best_ods == "" || dirs[i].mtime > best_ods_mt || (dirs[i].mtime == best_ods_mt && name < best_ods)){
					best_ods = name;
					best_ods_mt = dirs[i].mtime;
				}
			}else if(endswith(name, ".s9")){
				if(best_s9 == "" || dirs[i].mtime > best_s9_mt || (dirs[i].mtime == best_s9_mt && name < best_s9)){
					best_s9 = name;
					best_s9_mt = dirs[i].mtime;
				}
			}
		}
	}
	if(best_ods != "")
		return DEFAULT_DIR + "/" + best_ods;
	if(best_s9 != "")
		return DEFAULT_DIR + "/" + best_s9;
	return "";
}

init(ctxt: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	bufio = load Bufio Bufio->PATH;
	zip = load Zip Zip->PATH;
	xml = load Xml Xml->PATH;
	str = load String String->PATH;
	math = load Math Math->PATH;
	wmclient = load Wmclient Wmclient->PATH;
	readdir = load Readdir Readdir->PATH;

	if(bufio == nil) { sys->fprint(sys->fildes(2), "wm/sheet: cannot load bufio: %r\n"); raise "fail:load"; }
	if(zip == nil) { sys->fprint(sys->fildes(2), "wm/sheet: cannot load zip: %r\n"); raise "fail:load"; }
	if(xml == nil) { sys->fprint(sys->fildes(2), "wm/sheet: cannot load xml: %r\n"); raise "fail:load"; }
	if(math == nil) { sys->fprint(sys->fildes(2), "wm/sheet: cannot load math: %r\n"); raise "fail:load"; }

	zinit := zip->init();
	if(zinit != nil) { sys->fprint(sys->fildes(2), "wm/sheet: zip->init: %s\n", zinit); raise "fail:load"; }
	xinit := xml->init();
	if(xinit != nil) { sys->fprint(sys->fildes(2), "wm/sheet: xml->init: %s\n", xinit); raise "fail:load"; }
	sys->bind("#s", "/chan", Sys->MBEFORE);

	testmode := 0;
	servemode := 0;
	mountpt := "/mnt/sheet";
	path := "";
	if(argv != nil){
		for(a := tl argv; a != nil; a = tl a){
			arg := hd a;
			if(arg == "-t")
				testmode = 1;
			else if(arg == "-s")
				servemode = 1;
			else if(arg == "-m" && tl a != nil){
				a = tl a;
				mountpt = hd a;
			}else
				path = arg;
		}
	}
	explicit_path := (path != "");
	if(path == "")
		path = find_default_ods();

	book: ref Book;
	err: string;
	if(path != "")
		(book, err) = load_book(path);
	if(book == nil){
		if(explicit_path){
			if(err == nil) err = "cannot open " + path;
			sys->fprint(sys->fildes(2), "wm/sheet: %s\n", err);
			raise "fail:load";
		}
		book = new_blank_book();
		bar_notice = "New blank sheet (use Open or Save)";
	}
	recalc(book);

	if(testmode){
		if(path == "" || err != nil){
			# Built-in formula verification when no .ods file is present
			apply_s9_text(book, "cell\t0!A1\tnum\t10\ncell\t0!A2\tnum\t25\ncell\t0!A3\tnum\t15\ncell\t0!B1\tfml\t=SUM(A1:A3)\ncell\t0!B2\tfml\t=MAX(A1:A3)\ncell\t0!B3\tfml\t=IF(B1>40;100;0)\n");
			recalc(book);
			commit_cell(book, 0, 0, 0, "10", 0);
			commit_cell(book, 0, 1, 0, "25", 0);
			commit_cell(book, 0, 2, 0, "15", 0);
			commit_cell(book, 0, 0, 1, "=SUM(A1:A3)", 0);
			commit_cell(book, 0, 1, 1, "=MAX(A1:A3)", 0);
			commit_cell(book, 0, 2, 1, "=IF(B1>40,100,0)", 0);
			commit_cell(book, 0, 3, 1, "=AVERAGE(A1:A3)", 0);
			commit_cell(book, 0, 4, 1, "=MIN(A1:A3)", 0);
			commit_cell(book, 0, 5, 1, "=COUNT(A1:A3)", 0);
			commit_cell(book, 0, 6, 1, "=ROUND(ABS(-12.346),2)", 0);
			commit_cell(book, 0, 7, 1, "=AND(1,OR(0,NOT(0)))", 0);
			commit_cell(book, 0, 8, 1, "=ROUND(PMT(0.05/12,360,100000),2)", 0);
			commit_cell(book, 0, 9, 1, "=ROUND(FV(0.06,10,0,-1000),2)", 0);
			commit_cell(book, 0, 10, 1, "=ROUND(PV(0.06,10,0,-1790.85),2)", 0);
			recalc(book);
			c1 := getcell(book, 0, 0, 1);
			c2 := getcell(book, 0, 1, 1);
			c3 := getcell(book, 0, 2, 1);
			c4 := getcell(book, 0, 3, 1);
			c5 := getcell(book, 0, 4, 1);
			c6 := getcell(book, 0, 5, 1);
			c7 := getcell(book, 0, 6, 1);
			c8 := getcell(book, 0, 7, 1);
			c9 := getcell(book, 0, 8, 1);
			c10 := getcell(book, 0, 9, 1);
			c11 := getcell(book, 0, 10, 1);
			ok := (c1 != nil && c1.val.num == 50.0) &&
			      (c2 != nil && c2.val.num == 25.0) &&
			      (c3 != nil && c3.val.num == 100.0) &&
			      (c4 != nil && math->fabs(c4.val.num - (50.0/3.0)) < 1e-6) &&
			      (c5 != nil && c5.val.num == 10.0) &&
			      (c6 != nil && c6.val.num == 3.0) &&
			      (c7 != nil && math->fabs(c7.val.num - 12.35) < 1e-6) &&
			      (c8 != nil && c8.val.num == 1.0) &&
			      (c9 != nil && math->fabs(c9.val.num - (-536.82)) < 0.02) &&
			      (c10 != nil && math->fabs(c10.val.num - 1790.85) < 0.02) &&
			      (c11 != nil && math->fabs(c11.val.num - 1000.0) < 0.05);
			# Also verify CSV and ODS export + reload round-trips
			csvp := "/tmp/sheet_selftest.csv";
			cerr := save_csv(book, 0, csvp);
			if(cerr != nil) ok = 0;
			(cb, clerr) := load_csv(csvp);
			if(clerr != nil || cb == nil) ok = 0;
			else{
				cc0 := getcell(cb, 0, 0, 0);
				cc1 := getcell(cb, 0, 0, 1);
				if(cc0 == nil || cc0.val.num != 10.0 || cc1 == nil || cc1.val.num != 50.0)
					ok = 0;
			}
			sys->remove(csvp);
			odsp := "/tmp/sheet_selftest.ods";
			oerr := save_ods(book, odsp);
			if(oerr != nil) ok = 0;
			(ob, olerr) := load_ods(odsp);
			if(olerr != nil || ob == nil) ok = 0;
			else{
				recalc(ob);
				oc0 := getcell(ob, 0, 0, 0);
				oc1 := getcell(ob, 0, 0, 1);
				oc9 := getcell(ob, 0, 8, 1);
				if(oc0 == nil || oc0.val.num != 10.0 || oc1 == nil || oc1.val.num != 50.0 ||
				   oc9 == nil || math->fabs(oc9.val.num - (-536.82)) >= 0.02)
					ok = 0;
			}
			sys->remove(odsp);
			if(!ok) sys->fprint(sys->fildes(2), "FAIL before scenarios\n");
			# Also verify Scenario dimension (overrides, shared formula update, .s9 round-trip, compare matrix)
			s1 := add_scenario(book, "Sell WLG First", 0);
			s2 := add_scenario(book, "Sell Dunedin First", 0);
			switch_scenario(book, s1);
			commit_cell_scen(book, 0, 0, 0, "100", 1); # A1=100 -> SUM(A1:A3)=140
			if(getcell(book, 0, 0, 1).val.num != 140.0){ sys->fprint(sys->fildes(2), "FAIL s1=%g\n", getcell(book, 0, 0, 1).val.num); ok = 0; }
			switch_scenario(book, s2);
			if(getcell(book, 0, 0, 0).val.num != 10.0){ sys->fprint(sys->fildes(2), "FAIL s2base=%g\n", getcell(book, 0, 0, 0).val.num); ok = 0; }
			commit_cell_scen(book, 0, 0, 0, "200", 1); # A1=200 -> SUM(A1:A3)=240
			if(getcell(book, 0, 0, 1).val.num != 240.0){ sys->fprint(sys->fildes(2), "FAIL s2=%g\n", getcell(book, 0, 0, 1).val.num); ok = 0; }
			# Edit shared formula in B1 while inside Scenario 2 -> propagates to all scenarios!
			commit_cell_scen(book, 0, 0, 1, "=SUM(A1:A3)+1", 1);
			if(getcell(book, 0, 0, 1).val.num != 241.0){ sys->fprint(sys->fildes(2), "FAIL s2f=%g\n", getcell(book, 0, 0, 1).val.num); ok = 0; }
			switch_scenario(book, s1);
			if(getcell(book, 0, 0, 1).val.num != 141.0){ sys->fprint(sys->fildes(2), "FAIL s1f=%g\n", getcell(book, 0, 0, 1).val.num); ok = 0; }
			switch_scenario(book, 0);
			if(getcell(book, 0, 0, 1).val.num != 51.0){ sys->fprint(sys->fildes(2), "FAIL basef=%g\n", getcell(book, 0, 0, 1).val.num); ok = 0; }
			# Save/reload .s9 while viewing Scenario 1 and verify Base + both scenarios survive!
			switch_scenario(book, s1);
			s9sc := "/tmp/sheet_scen_test.s9";
			if(save_s9(book, s9sc) != nil){ sys->fprint(sys->fildes(2), "FAIL save_s9\n"); ok = 0; }
			(sb, sberr) := load_s9(s9sc);
			sys->remove(s9sc);
			if(sberr != nil || sb == nil || sb.scenarios == nil || len sb.scenarios != 3){ sys->fprint(sys->fildes(2), "FAIL load_s9 err=%s n=%d\n", sberr, len sb.scenarios); ok = 0; }
			else{
				if(getcell(sb, 0, 0, 1).val.num != 51.0){ sys->fprint(sys->fildes(2), "FAIL sb0=%g\n", getcell(sb, 0, 0, 1).val.num); ok = 0; }
				switch_scenario(sb, 1);
				if(getcell(sb, 0, 0, 1).val.num != 141.0){ sys->fprint(sys->fildes(2), "FAIL sb1=%g\n", getcell(sb, 0, 0, 1).val.num); ok = 0; }
				switch_scenario(sb, 2);
				if(getcell(sb, 0, 0, 1).val.num != 241.0){ sys->fprint(sys->fildes(2), "FAIL sb2=%g\n", getcell(sb, 0, 0, 1).val.num); ok = 0; }
				build_compare_matrix(sb);
				if(cmp_rows == nil || len cmp_rows < 2){ sys->fprint(sys->fildes(2), "FAIL cmp=%d\n", len cmp_rows); ok = 0; }
			}
			if(!ok){
				sys->fprint(sys->fildes(2), "wm/sheet: blank-book self-test failed\n");
				raise "fail:test";
			}
			sys->print("wm/sheet: self-test passed (blank workbook + 11 formulas + CSV/ODS + Scenarios verified)\n");
			return;
		}
		run_selftest(book);
		return;
	}

	sys->pctl(Sys->NEWPGRP, nil);

	# Start on 'Inputs and quick look outputs' if present, else sheet 0
	cur_sheet := findsheet(book, "Inputs and quick look outputs");
	if(cur_sheet < 0)
		cur_sheet = 0;

	(srv, navc, reqc) := start_sheetfs(mountpt);
	if(navc == nil)
		navc = chan of ref Navop;
	if(reqc == nil)
		reqc = chan of ref FsReq;

	if(servemode){
		if(srv == nil){
			sys->fprint(sys->fildes(2), "wm/sheet: failed to mount %s\n", mountpt);
			raise "fail:mount";
		}
		for(;;) alt{
		op := <-navc =>
			handle_navop(book, op);
		req := <-reqc =>
			(book, cur_sheet, nil) = handle_fsreq(srv, book, cur_sheet, req);
		}
	}

	wmclient->init();
	if(ctxt == nil)
		ctxt = wmclient->makedrawcontext();
	if(ctxt == nil){
		sys->fprint(sys->fildes(2), "wm/sheet: cannot make draw context: %r\n");
		raise "fail:no context";
	}

	win := wmclient->window(ctxt, "Sheet - " + path, Wmclient->Appl);
	initcolors(win.display);
	win.reshape(Rect((0, 0), (1100, 720)));
	win.onscreen("place");
	win.startinput("kbd" :: "ptr" :: nil);

	editing := 0;
	editbuf := "";
	lastb := 0;
	drag_mode := 0; # 0=none, 1=vscroll, 2=hscroll

	redraw(win, book, cur_sheet, editing, editbuf, 1);

	syncc = chan of ref Sync9pMsg;
	spawn sync_9p_worker(1500, syncc);

	for(;;) alt{
	sm := <-syncc =>
		(ch, notice) := apply_9p_sync(book, srv, sm);
		if(ch){
			bar_notice = notice;
			redraw(win, book, cur_sheet, editing, editbuf, 1);
		}

	op := <-navc =>
		handle_navop(book, op);

	req := <-reqc =>
		dirty := 0;
		oldfn := book.filename;
		(book, cur_sheet, dirty) = handle_fsreq(srv, book, cur_sheet, req);
		if(dirty){
			if(book.filename != oldfn)
				win.settitle("Sheet - " + book.filename);
			redraw(win, book, cur_sheet, editing, editbuf, 1);
		}

	ctl := <-win.ctl or
	ctl = <-win.ctxt.ctl =>
		if(ctl == "exit"){
			shutdown_sheetfs(mountpt);
			win.wmctl("exit");
			exit;
		}
		oldimg := win.image;
		win.wmctl(ctl);
		if(win.image != nil && (win.image != oldimg || win.image.r.dx() != bufw || win.image.r.dy() != bufh))
			redraw(win, book, cur_sheet, editing, editbuf, 1);

	p := <-win.ctxt.ptr =>
		if(!win.pointer(*p) && win.image != nil){
			r := win.image.r;
			sh := book.sheets[cur_sheet];
			mx := p.xy.x;
			my := p.xy.y;
			grid_y0 := r.min.y + BAR_H;
			grid_y1 := r.max.y - TAB_H - SB_W;
			grid_x1 := r.max.x - SB_W;
			tab_y0  := r.max.y - TAB_H;

			# Coalesce rapid mouse-wheel bursts into a single redraw
			if(((p.buttons & 8) && !(lastb & 8)) || ((p.buttons & 16) && !(lastb & 16))){
				delta := 0;
				if(p.buttons & 8) delta -= 3;
				if(p.buttons & 16) delta += 3;
				lastb = p.buttons;
			DrainW:
				for(;;){
					alt{
					p2 := <-win.ctxt.ptr =>
						if((p2.buttons & 8) && !(lastb & 8)) delta -= 3;
						else if((p2.buttons & 16) && !(lastb & 16)) delta += 3;
						lastb = p2.buttons;
					* =>
						break DrainW;
					}
				}
				lx := mx - r.min.x;
				ly := my - r.min.y;
				if(dlg_mode != 0 && lx >= r_dlg_box.min.x && lx < r_dlg_box.max.x && ly >= r_dlg_box.min.y && ly < r_dlg_box.max.y){
					dlg_scroll += delta * 18;
					if(dlg_scroll < 0) dlg_scroll = 0;
					redraw(win, book, cur_sheet, editing, editbuf, 1);
				}else if(compare_mode){
					cmp_scroll += delta * 18;
					if(cmp_scroll < 0) cmp_scroll = 0;
					redraw(win, book, cur_sheet, editing, editbuf, 1);
				}else{
					sh.top_r += delta;
					if(sh.top_r < 0) sh.top_r = 0;
					if(sh.top_r >= sh.nrows) sh.top_r = sh.nrows - 1;
					redraw(win, book, cur_sheet, editing, editbuf, 0);
				}
			}else if(p.buttons & 1){
				# Capture scrollbar / column-divider / cell-range drag on initial button press
				if(!(lastb & 1)){
					if(dlg_mode == 0 && !compare_mode && my >= grid_y0 && my < grid_y1 && mx >= grid_x1)
						drag_mode = 1;
					else if(dlg_mode == 0 && !compare_mode && my >= grid_y1 && my < tab_y0 && mx < grid_x1)
						drag_mode = 2;
					else if(dlg_mode == 0 && !compare_mode && my >= grid_y0 && my < grid_y0 + HDR_H && mx >= r.min.x + ROWH_W && mx < grid_x1){
						# Check if within 5px of a column header right border
						drag_mode = 0;
						x := r.min.x + ROWH_W;
						for(c := sh.left_c; c < sh.ncols + 5 && x < grid_x1; c++){
							cw := colwidth(sh, c);
							if(mx >= x + cw - 5 && mx <= x + cw + 5){
								now := sys->millisec();
								if(last_div_click_col == c && now - last_div_click_ms < 400){
									autofit_col(sh, c);
									last_div_click_col = -1;
									redraw(win, book, cur_sheet, editing, editbuf, 1);
								}else{
									drag_mode = 3;
									resize_col = c;
									resize_start_x = mx;
									resize_orig_w = cw;
									last_div_click_col = c;
									last_div_click_ms = now;
								}
								break;
							}
							x += cw;
						}
					}else if(dlg_mode == 0 && !compare_mode && my >= grid_y0 + HDR_H && my < grid_y1 && mx >= r.min.x + ROWH_W && mx < grid_x1){
						if(editing){
							commit_cell_undo(book, cur_sheet, sh.cur_r, sh.cur_c, editbuf, 1);
							editing = 0;
						}
						find_mode = 0;
						ren_mode = 0;
						nr := sh.top_r + (my - (grid_y0 + HDR_H)) / ROW_H;
						x := r.min.x + ROWH_W;
						nc := sh.left_c;
						while(nc < sh.ncols + 5){
							cw := colwidth(sh, nc);
							if(mx < x + cw) break;
							x += cw;
							nc++;
						}
						if(nr >= 0) sh.cur_r = nr;
						if(nc >= 0) sh.cur_c = nc;
						sel_anc_r = sh.cur_r;
						sel_anc_c = sh.cur_c;
						drag_mode = 4;
						redraw(win, book, cur_sheet, editing, editbuf, 1);
					}else{
						drag_mode = 0;
					}
				}
				# Coalesce drag pointer events to the latest position
				released := 0;
			DrainD:
				for(;;){
					alt{
					p2 := <-win.ctxt.ptr =>
						if(p2.buttons & 1){
							mx = p2.xy.x;
							my = p2.xy.y;
							p = p2;
						}else{
							released = 1;
							lastb = p2.buttons;
							break DrainD;
						}
					* =>
						break DrainD;
					}
				}
				if(drag_mode == 1){
					frac := (my - grid_y0) * sh.nrows / (grid_y1 - grid_y0);
					if(frac < 0) frac = 0;
					if(frac >= sh.nrows) frac = sh.nrows - 1;
					if(frac != sh.top_r){
						sh.top_r = frac;
						redraw(win, book, cur_sheet, editing, editbuf, 0);
					}
				}else if(drag_mode == 2){
					frac := (mx - r.min.x) * sh.ncols / (grid_x1 - r.min.x);
					if(frac < 0) frac = 0;
					if(frac >= sh.ncols) frac = sh.ncols - 1;
					if(frac != sh.left_c){
						sh.left_c = frac;
						redraw(win, book, cur_sheet, editing, editbuf, 0);
					}
				}else if(drag_mode == 3 && resize_col >= 0){
					nw := resize_orig_w + (mx - resize_start_x);
					set_colwidth(sh, resize_col, nw);
					redraw(win, book, cur_sheet, editing, editbuf, 1);
				}else if(drag_mode == 4){
					nr := sh.top_r + (my - (grid_y0 + HDR_H)) / ROW_H;
					if(nr < 0) nr = 0;
					x := r.min.x + ROWH_W;
					nc := sh.left_c;
					while(nc < sh.ncols + 5){
						cw := colwidth(sh, nc);
						if(mx < x + cw) break;
						x += cw;
						nc++;
					}
					if(nc < 0) nc = 0;
					if(nr != sh.cur_r || nc != sh.cur_c){
						sh.cur_r = nr;
						sh.cur_c = nc;
						redraw(win, book, cur_sheet, editing, editbuf, 1);
					}
				}else if(!(lastb & 1)){
					lx := mx - r.min.x;
					ly := my - r.min.y;
					# Check Toolbar row (ly < TBAR_H) buttons first
					if(ly < TBAR_H){
						if(r_cmp.dx() > 0 && lx >= r_cmp.min.x && lx < r_cmp.max.x){
							if(editing){ commit_cell_undo(book, cur_sheet, sh.cur_r, sh.cur_c, editbuf, 1); editing = 0; }
							dlg_mode = 0;
							compare_mode = !compare_mode;
							cmp_scroll = 0;
							if(compare_mode)
								build_compare_matrix(book);
							redraw(win, book, cur_sheet, editing, editbuf, 1);
						}else if(lx >= r_scen.min.x && lx < r_scen.max.x){
							if(editing){ commit_cell_undo(book, cur_sheet, sh.cur_r, sh.cur_c, editbuf, 1); editing = 0; }
							if(dlg_mode == 5){
								dlg_mode = 0;
								scen_action = 0;
							}else{
								dlg_mode = 5;
								scen_action = 0;
								dlg_buf = "";
								bar_notice = "";
							}
							redraw(win, book, cur_sheet, editing, editbuf, 1);
						}else if(lx >= r_syncspend.min.x && lx < r_syncspend.max.x){
							if(editing){ commit_cell_undo(book, cur_sheet, sh.cur_r, sh.cur_c, editbuf, 1); editing = 0; }
							dlg_mode = 0;
							bar_notice = "Syncing from /mnt/networth & /mnt/spend...";
							redraw(win, book, cur_sheet, editing, editbuf, 1);
							spawn sync_9p_worker(0, syncc);
						}else if(lx >= r_export.min.x && lx < r_export.max.x){
							if(editing){ commit_cell_undo(book, cur_sheet, sh.cur_r, sh.cur_c, editbuf, 1); editing = 0; }
							if(dlg_mode == 3){
								dlg_mode = 0;
							}else{
								dlg_mode = 3;
								bar_notice = "";
								dp := default_s9_path(book.filename);
								dlg_buf = strip_s9(base_of_path(dp));
								load_dlg_dir(dir_of_path(dp));
							}
							redraw(win, book, cur_sheet, editing, editbuf, 1);
						}else if(lx >= r_new.min.x && lx < r_new.max.x){
							if(editing){ commit_cell_undo(book, cur_sheet, sh.cur_r, sh.cur_c, editbuf, 1); editing = 0; }
							dlg_mode = 0;
							find_mode = 0;
							ren_mode = 0;
							compare_mode = 0;
							book = new_blank_book();
							cur_sheet = 0;
							sel_anc_r = 0;
							sel_anc_c = 0;
							undo_stk = nil;
							redo_stk = nil;
							win.settitle("Sheet - untitled.s9");
							bar_notice = "New blank workbook";
							emit_event(srv, "load\n");
							redraw(win, book, cur_sheet, editing, editbuf, 1);
						}else if(lx >= r_import.min.x && lx < r_import.max.x){
							if(editing){ commit_cell_undo(book, cur_sheet, sh.cur_r, sh.cur_c, editbuf, 1); editing = 0; }
							if(dlg_mode == 4){
								dlg_mode = 0;
							}else{
								dlg_mode = 4;
								bar_notice = "";
								dp := default_s9_path(book.filename);
								dlg_buf = "";
								load_dlg_dir(dir_of_path(dp));
							}
							redraw(win, book, cur_sheet, editing, editbuf, 1);
						}else if(lx >= r_open.min.x && lx < r_open.max.x){
							if(editing){ commit_cell_undo(book, cur_sheet, sh.cur_r, sh.cur_c, editbuf, 1); editing = 0; }
							if(dlg_mode == 1){
								dlg_mode = 0;
							}else{
								dlg_mode = 1;
								bar_notice = "";
								dp := default_s9_path(book.filename);
								dlg_buf = base_of_path(dp);
								load_dlg_dir(dir_of_path(dp));
							}
							redraw(win, book, cur_sheet, editing, editbuf, 1);
						}else if(lx >= r_save.min.x && lx < r_save.max.x){
							if(editing){ commit_cell_undo(book, cur_sheet, sh.cur_r, sh.cur_c, editbuf, 1); editing = 0; }
							if(dlg_mode == 2){
								dlg_mode = 0;
							}else{
								dlg_mode = 2;
								bar_notice = "";
								dp := default_s9_path(book.filename);
								dlg_buf = strip_s9(base_of_path(dp));
								load_dlg_dir(dir_of_path(dp));
							}
							redraw(win, book, cur_sheet, editing, editbuf, 1);
						}
					}else if(dlg_mode == 5 && lx >= r_dlg_box.min.x && lx < r_dlg_box.max.x && ly >= r_dlg_box.min.y && ly < r_dlg_box.max.y){
						if(lx >= r_sc_close.min.x && lx < r_sc_close.max.x && ly >= r_sc_close.min.y && ly < r_sc_close.max.y){
							dlg_mode = 0;
							scen_action = 0;
						}else if(lx >= r_sc_new.min.x && lx < r_sc_new.max.x && ly >= r_sc_new.min.y && ly < r_sc_new.max.y){
							scen_action = 1;
							dlg_buf = "";
						}else if(lx >= r_sc_clone.min.x && lx < r_sc_clone.max.x && ly >= r_sc_clone.min.y && ly < r_sc_clone.max.y){
							scen_action = 2;
							dlg_buf = "";
						}else if(lx >= r_sc_ren.min.x && lx < r_sc_ren.max.x && ly >= r_sc_ren.min.y && ly < r_sc_ren.max.y){
							if(book.cur_scen > 0){
								scen_action = 3;
								dlg_buf = book.scenarios[book.cur_scen].name;
							}else{
								bar_notice = "Cannot rename Base scenario";
							}
						}else if(lx >= r_sc_del.min.x && lx < r_sc_del.max.x && ly >= r_sc_del.min.y && ly < r_sc_del.max.y){
							if(book.cur_scen > 0){
								nm := book.scenarios[book.cur_scen].name;
								delete_scenario(book, book.cur_scen);
								bar_notice = "Deleted scenario: " + nm;
								emit_event(srv, "recalc\n");
							}else{
								bar_notice = "Cannot delete Base scenario";
							}
						}else if(lx >= r_sc_cmp.min.x && lx < r_sc_cmp.max.x && ly >= r_sc_cmp.min.y && ly < r_sc_cmp.max.y){
							dlg_mode = 0;
							scen_action = 0;
							compare_mode = 1;
							cmp_scroll = 0;
							build_compare_matrix(book);
						}else if(ly >= r_dlg_list.min.y && ly < r_dlg_list.max.y && book.scenarios != nil){
							idx := (ly - r_dlg_list.min.y) / 30;
							if(idx >= 0 && idx < len book.scenarios){
								switch_scenario(book, idx);
								bar_notice = "Scenario: " + book.scenarios[idx].name;
								emit_event(srv, "recalc\n");
								if(compare_mode) build_compare_matrix(book);
							}
						}
						redraw(win, book, cur_sheet, editing, editbuf, 1);
					}else if(dlg_mode != 0 && lx >= r_dlg_box.min.x && lx < r_dlg_box.max.x && ly >= r_dlg_box.min.y && ly < r_dlg_box.max.y){
						if(dlg_mode == 3 && lx >= r_dlg_ods.min.x && lx < r_dlg_ods.max.x && ly >= r_dlg_ods.min.y && ly < r_dlg_ods.max.y){
							export_fmt = 0;
							redraw(win, book, cur_sheet, editing, editbuf, 1);
						}else if(dlg_mode == 3 && lx >= r_dlg_csv.min.x && lx < r_dlg_csv.max.x && ly >= r_dlg_csv.min.y && ly < r_dlg_csv.max.y){
							export_fmt = 1;
							redraw(win, book, cur_sheet, editing, editbuf, 1);
						}else if(lx >= r_dlg_cancel.min.x && lx < r_dlg_cancel.max.x && ly >= r_dlg_cancel.min.y && ly < r_dlg_cancel.max.y){
							dlg_mode = 0;
							redraw(win, book, cur_sheet, editing, editbuf, 1);
						}else if(lx >= r_dlg_ok.min.x && lx < r_dlg_ok.max.x && ly >= r_dlg_ok.min.y && ly < r_dlg_ok.max.y){
							p := resolve_dlg_path(dlg_dir, dlg_buf);
							if(dlg_mode == 2 && len p > 0){
								if(len p < 3 || tolower(p[len p - 3:]) != ".s9") p += ".s9";
								serr := save_s9(book, p);
								if(serr != nil) bar_notice = "Save error: " + serr;
								else{ book.filename = p; win.settitle("Sheet - " + p); bar_notice = "Saved " + p; }
							}else if(dlg_mode == 3 && len p > 0){
								lp := tolower(p);
								as_csv := (export_fmt == 1);
								if(len lp >= 4 && lp[len lp - 4:] == ".csv") as_csv = 1;
								else if(len lp >= 4 && lp[len lp - 4:] == ".ods") as_csv = 0;
								if(as_csv){
									if(len lp < 4 || lp[len lp - 4:] != ".csv") p += ".csv";
									cerr := save_csv(book, cur_sheet, p);
									if(cerr != nil) bar_notice = "Export error: " + cerr;
									else bar_notice = "Exported " + p;
								}else{
									if(len lp < 4 || lp[len lp - 4:] != ".ods") p += ".ods";
									oerr := save_ods(book, p);
									if(oerr != nil) bar_notice = "Export error: " + oerr;
									else bar_notice = "Exported " + p;
								}
							}else if(dlg_mode == 1 && len p > 0){
								if(!is_s9_file(p)){
									bar_notice = "Open supports .s9 files (use Import for .ods/.csv)";
								}else{
									(nb, lerr) := load_s9(p);
									if(lerr != nil) bar_notice = "Open error: " + lerr;
									else{
										book = nb; cur_sheet = 0;
										sel_anc_r = 0; sel_anc_c = 0;
										undo_stk = nil; redo_stk = nil;
										win.settitle("Sheet - " + p);
										bar_notice = "Opened " + p;
										emit_event(srv, "load\n");
									}
								}
							}else if(dlg_mode == 4 && len p > 0){
								if(!is_import_file(p)){
									bar_notice = "Import supports .ods and .csv files";
								}else{
									(nb, lerr) := load_book(p);
									if(lerr != nil) bar_notice = "Import error: " + lerr;
									else{
										book = nb; cur_sheet = 0;
										sel_anc_r = 0; sel_anc_c = 0;
										undo_stk = nil; redo_stk = nil;
										win.settitle("Sheet - " + p);
										bar_notice = "Imported " + p;
										emit_event(srv, "load\n");
									}
								}
							}
							dlg_mode = 0;
							redraw(win, book, cur_sheet, editing, editbuf, 1);
						}else if(ly >= r_dlg_home.min.y && ly < r_dlg_home.max.y){
							if(lx >= r_dlg_home.min.x && lx < r_dlg_home.max.x) load_dlg_dir("/usr/inferno");
							else if(lx >= r_dlg_tmp.min.x && lx < r_dlg_tmp.max.x) load_dlg_dir("/tmp");
							else if(lx >= r_dlg_root.min.x && lx < r_dlg_root.max.x) load_dlg_dir("/");
							redraw(win, book, cur_sheet, editing, editbuf, 1);
						}else if(ly >= r_dlg_list.min.y && ly < r_dlg_list.max.y && dlg_ents != nil){
							idx := (ly - r_dlg_list.min.y + dlg_scroll) / 26;
							if(idx >= 0 && idx < len dlg_ents){
								fe := dlg_ents[idx];
								if(fe.name == ".."){
									load_dlg_dir(dir_of_path(dlg_dir));
								}else{
									np := dlg_dir + "/" + fe.name;
									if(dlg_dir == "/") np = "/" + fe.name;
									if(fe.is_dir){
										load_dlg_dir(np);
									}else if(dlg_mode == 2 || dlg_mode == 3){
										dlg_buf = strip_s9(fe.name);
										if(dlg_mode == 3){
											if(is_csv_file(fe.name)) export_fmt = 1;
											else export_fmt = 0;
										}
									}else{
										(nb, lerr) := load_book(np);
										if(lerr != nil){
											if(dlg_mode == 4) bar_notice = "Import error: " + lerr;
											else bar_notice = "Open error: " + lerr;
										}else{
											book = nb;
											cur_sheet = 0;
											sel_anc_r = 0; sel_anc_c = 0;
											undo_stk = nil; redo_stk = nil;
											win.settitle("Sheet - " + np);
											if(dlg_mode == 4) bar_notice = "Imported " + np;
											else bar_notice = "Opened " + np;
											emit_event(srv, "load\n");
										}
										dlg_mode = 0;
									}
								}
								redraw(win, book, cur_sheet, editing, editbuf, 1);
							}
						}
					}else if(dlg_mode != 0 && ly >= TBAR_H){
						dlg_mode = 0;
						scen_action = 0;
						redraw(win, book, cur_sheet, editing, editbuf, 1);
					}else if(compare_mode && ly >= BAR_H && ly < BAR_H + 32 && book.scenarios != nil){
						nsc := len book.scenarios;
						lbl_w := 320;
						if(lbl_w > r.dx() / 2) lbl_w = r.dx() / 2;
						col_w := (r.dx() - lbl_w - 16) / nsc;
						if(col_w < 110) col_w = 110;
						if(col_w > 240) col_w = 240;
						if(lx >= lbl_w){
							k := (lx - lbl_w) / col_w;
							if(k >= 0 && k < nsc){
								switch_scenario(book, k);
								compare_mode = 0;
								bar_notice = "Scenario: " + book.scenarios[k].name;
								emit_event(srv, "recalc\n");
								redraw(win, book, cur_sheet, editing, editbuf, 1);
							}
						}
					}else if(!compare_mode && my >= tab_y0){
						if(lx >= r_addsheet.min.x && lx < r_addsheet.max.x && ly >= r_addsheet.min.y && ly < r_addsheet.max.y){
							if(editing){ commit_cell_undo(book, cur_sheet, sh.cur_r, sh.cur_c, editbuf, 1); editing = 0; }
							cur_sheet = add_new_sheet(book);
							sel_anc_r = 0; sel_anc_c = 0;
							bar_notice = "Added " + book.sheets[cur_sheet].name;
							redraw(win, book, cur_sheet, editing, editbuf, 1);
						}else{
							tx := r.min.x + 8;
							for(si := 0; si < len book.sheets; si++){
								tw := hdrfont.width(book.sheets[si].name) + 18;
								if(mx >= tx && mx < tx + tw){
									if(editing){
										commit_cell_undo(book, cur_sheet, sh.cur_r, sh.cur_c, editbuf, 1);
										editing = 0;
									}
									now := sys->millisec();
									if(last_tab_click_idx == si && now - last_tab_click_ms < 400){
										ren_mode = 1;
										ren_sheet = si;
										ren_buf = book.sheets[si].name;
										last_tab_click_idx = -1;
									}else{
										last_tab_click_idx = si;
										last_tab_click_ms = now;
									}
									cur_sheet = si;
									sel_anc_r = book.sheets[si].cur_r;
									sel_anc_c = book.sheets[si].cur_c;
									redraw(win, book, cur_sheet, editing, editbuf, 1);
									break;
								}
								tx += tw + 4;
							}
						}
					}else if(ly >= TBAR_H && ly < BAR_H){
						if(!editing){
							editing = 1;
							find_mode = 0;
							ren_mode = 0;
							cl := getcell(book, cur_sheet, sh.cur_r, sh.cur_c);
							if(cl != nil && len cl.formula > 0){
								f := cl.formula;
								if(len f >= 4 && f[0:4] == "of:=")
									f = "=" + f[4:];
								editbuf = f;
							}else if(cl != nil)
								editbuf = cl.disp;
							else
								editbuf = "";
							edit_cur = len editbuf;
							redraw(win, book, cur_sheet, editing, editbuf, 0);
						}
					}
				}
				if(released){
					drag_mode = 0;
					resize_col = -1;
				}else
					lastb = p.buttons;
			}else{
				drag_mode = 0;
				resize_col = -1;
				lastb = p.buttons;
			}
		}

	c := <-win.ctxt.kbd =>
		sh := book.sheets[cur_sheet];
		if(dlg_mode == 5){
			case c {
			'\n' or '\r' =>
				if(scen_action == 1 || scen_action == 2){
					ns := add_scenario(book, dlg_buf, scen_action == 2);
					switch_scenario(book, ns);
					bar_notice = "Created scenario: " + book.scenarios[ns].name;
					emit_event(srv, "recalc\n");
					scen_action = 0;
					dlg_buf = "";
				}else if(scen_action == 3){
					nn := trim(dlg_buf);
					if(len nn > 0 && book.cur_scen > 0 && book.cur_scen < len book.scenarios){
						book.scenarios[book.cur_scen].name = nn;
						bar_notice = "Renamed scenario to: " + nn;
					}
					scen_action = 0;
					dlg_buf = "";
				}else{
					dlg_mode = 0;
				}
				redraw(win, book, cur_sheet, editing, editbuf, 1);
			Keyboard->Esc =>
				if(scen_action != 0){
					scen_action = 0;
					dlg_buf = "";
				}else{
					dlg_mode = 0;
				}
				redraw(win, book, cur_sheet, editing, editbuf, 1);
			'\b' or 127 =>
				if(scen_action != 0 && len dlg_buf > 0)
					dlg_buf = dlg_buf[0:len dlg_buf - 1];
				redraw(win, book, cur_sheet, editing, editbuf, 1);
			21 =>	# Ctrl+U
				if(scen_action != 0) dlg_buf = "";
				redraw(win, book, cur_sheet, editing, editbuf, 1);
			* =>
				if(scen_action != 0 && c >= 32 && c < 127){
					dlg_buf[len dlg_buf] = c;
					redraw(win, book, cur_sheet, editing, editbuf, 1);
				}
			}
		}else if(dlg_mode != 0){
			case c {
			'\n' or '\r' =>
				p := resolve_dlg_path(dlg_dir, dlg_buf);
				if(dlg_mode == 2){
					if(len p > 0){
						if(len p < 3 || tolower(p[len p - 3:]) != ".s9")
							p += ".s9";
						serr := save_s9(book, p);
						if(serr != nil)
							bar_notice = "Save error: " + serr;
						else{
							book.filename = p;
							win.settitle("Sheet - " + p);
							bar_notice = "Saved " + p;
						}
					}
				}else if(dlg_mode == 3){
					if(len p > 0){
						lp := tolower(p);
						as_csv := (export_fmt == 1);
						if(len lp >= 4 && lp[len lp - 4:] == ".csv") as_csv = 1;
						else if(len lp >= 4 && lp[len lp - 4:] == ".ods") as_csv = 0;
						if(as_csv){
							if(len lp < 4 || lp[len lp - 4:] != ".csv") p += ".csv";
							cerr := save_csv(book, cur_sheet, p);
							if(cerr != nil) bar_notice = "Export error: " + cerr;
							else bar_notice = "Exported " + p;
						}else{
							if(len lp < 4 || lp[len lp - 4:] != ".ods") p += ".ods";
							oerr := save_ods(book, p);
							if(oerr != nil) bar_notice = "Export error: " + oerr;
							else bar_notice = "Exported " + p;
						}
					}
				}else if(dlg_mode == 1){
					if(len p > 0){
						if(!is_s9_file(p)){
							bar_notice = "Open supports .s9 files (use Import for .ods/.csv)";
						}else{
							(nb, lerr) := load_s9(p);
							if(lerr != nil)
								bar_notice = "Open error: " + lerr;
							else{
								book = nb;
								cur_sheet = 0;
								sel_anc_r = 0; sel_anc_c = 0;
								undo_stk = nil; redo_stk = nil;
								win.settitle("Sheet - " + p);
								bar_notice = "Opened " + p;
								emit_event(srv, "load\n");
							}
						}
					}
				}else if(dlg_mode == 4){
					if(len p > 0){
						if(!is_import_file(p)){
							bar_notice = "Import supports .ods and .csv files";
						}else{
							(nb, lerr) := load_book(p);
							if(lerr != nil)
								bar_notice = "Import error: " + lerr;
							else{
								book = nb;
								cur_sheet = 0;
								sel_anc_r = 0; sel_anc_c = 0;
								undo_stk = nil; redo_stk = nil;
								win.settitle("Sheet - " + p);
								bar_notice = "Imported " + p;
								emit_event(srv, "load\n");
							}
						}
					}
				}
				dlg_mode = 0;
				redraw(win, book, cur_sheet, editing, editbuf, 1);
			Keyboard->Esc =>
				dlg_mode = 0;
				redraw(win, book, cur_sheet, editing, editbuf, 1);
			'\b' or 127 =>
				if(len dlg_buf > 0)
					dlg_buf = dlg_buf[0:len dlg_buf - 1];
				redraw(win, book, cur_sheet, editing, editbuf, 1);
			21 =>	# Ctrl+U
				dlg_buf = "";
				redraw(win, book, cur_sheet, editing, editbuf, 1);
			Keyboard->APP | 'v' =>
				sn := trim(wmclient->snarfget());
				if(len sn > 0) dlg_buf += sn;
				redraw(win, book, cur_sheet, editing, editbuf, 1);
			* =>
				if(c >= 32 && c < 127){
					dlg_buf[len dlg_buf] = c;
					redraw(win, book, cur_sheet, editing, editbuf, 1);
				}
			}
		}else if(find_mode){
			case c {
			'\n' or '\r' =>
				if(find_next_cell(book, cur_sheet, find_buf)){
					ensure_visible(win, book.sheets[cur_sheet]);
					bar_notice = "Found at " + celladdr(book.sheets[cur_sheet].cur_r, book.sheets[cur_sheet].cur_c);
				}else{
					bar_notice = "Not found: " + find_buf;
				}
				redraw(win, book, cur_sheet, editing, editbuf, 1);
			Keyboard->Esc =>
				find_mode = 0;
				redraw(win, book, cur_sheet, editing, editbuf, 1);
			'\b' or 127 =>
				if(len find_buf > 0)
					find_buf = find_buf[0:len find_buf - 1];
				redraw(win, book, cur_sheet, editing, editbuf, 0);
			21 =>	# Ctrl+U
				find_buf = "";
				redraw(win, book, cur_sheet, editing, editbuf, 0);
			* =>
				if(c >= 32 && c < 127){
					find_buf[len find_buf] = c;
					redraw(win, book, cur_sheet, editing, editbuf, 0);
				}
			}
		}else if(ren_mode){
			case c {
			'\n' or '\r' =>
				nn := trim(ren_buf);
				if(len nn > 0 && ren_sheet >= 0 && ren_sheet < len book.sheets){
					book.sheets[ren_sheet].name = nn;
					bar_notice = "Renamed sheet to " + nn;
				}
				ren_mode = 0;
				redraw(win, book, cur_sheet, editing, editbuf, 1);
			Keyboard->Esc =>
				ren_mode = 0;
				redraw(win, book, cur_sheet, editing, editbuf, 1);
			'\b' or 127 =>
				if(len ren_buf > 0)
					ren_buf = ren_buf[0:len ren_buf - 1];
				redraw(win, book, cur_sheet, editing, editbuf, 0);
			21 =>	# Ctrl+U
				ren_buf = "";
				redraw(win, book, cur_sheet, editing, editbuf, 0);
			* =>
				if(c >= 32 && c < 127){
					ren_buf[len ren_buf] = c;
					redraw(win, book, cur_sheet, editing, editbuf, 0);
				}
			}
		}else if(editing){
			force := 0;
			if(edit_cur < 0) edit_cur = 0;
			if(edit_cur > len editbuf) edit_cur = len editbuf;
			case c {
			'\n' or '\r' =>
				commit_cell_undo(book, cur_sheet, sh.cur_r, sh.cur_c, editbuf, 1);
				editing = 0;
				sh.cur_r++;
				sel_anc_r = sh.cur_r;
				sel_anc_c = sh.cur_c;
				ensure_visible(win, sh);
				force = 1;
			Keyboard->Esc =>
				editing = 0;
			Keyboard->Left =>
				if(edit_cur > 0) edit_cur--;
			Keyboard->Right =>
				if(edit_cur < len editbuf) edit_cur++;
			Keyboard->Home =>
				edit_cur = 0;
			Keyboard->End =>
				edit_cur = len editbuf;
			'\b' =>
				if(edit_cur > 0){
					editbuf = editbuf[0:edit_cur - 1] + editbuf[edit_cur:];
					edit_cur--;
				}
			Keyboard->Del =>
				if(edit_cur < len editbuf)
					editbuf = editbuf[0:edit_cur] + editbuf[edit_cur + 1:];
			Keyboard->APP | 'c' =>
				wmclient->snarfput(editbuf);
			Keyboard->APP | 'v' =>
				sn := trim(wmclient->snarfget());
				if(len sn > 0){
					editbuf = editbuf[0:edit_cur] + sn + editbuf[edit_cur:];
					edit_cur += len sn;
				}
			* =>
				if(c >= 32 && c < 127){
					ch := "";
					ch[0] = c;
					editbuf = editbuf[0:edit_cur] + ch + editbuf[edit_cur:];
					edit_cur++;
				}
			}
			redraw(win, book, cur_sheet, editing, editbuf, force);
		}else{
			bar_notice = "";
			force := 0;
			# Process this key plus any immediately queued navigation repeats
		KbdLoop:
			for(;;){
				case c {
				6 =>	# Ctrl+F -> Find
					find_mode = 1;
					force = 0;
					break KbdLoop;
				15 =>	# Ctrl+O -> Open (.s9/.csv/.ods)
					dlg_mode = 1;
					dp := default_s9_path(book.filename);
					dlg_buf = base_of_path(dp);
					load_dlg_dir(dir_of_path(dp));
					force = 1;
					break KbdLoop;
				16 =>	# Ctrl+P -> Scenario Manager
					dlg_mode = 5;
					scen_action = 0;
					dlg_buf = "";
					force = 1;
					break KbdLoop;
				18 =>	# Ctrl+R -> Revert selected cell(s) to Base scenario
					if(book.cur_scen > 0){
						(r0, c0, r1, c1) := sel_bounds(sh);
						cnt := 0;
						for(rr := r0; rr <= r1; rr++)
							for(cc := c0; cc <= c1; cc++)
								cnt += revert_cell_to_base(book, cur_sheet, rr, cc, 0);
						if(cnt > 0){
							recalc(book);
							emit_event(srv, "recalc\n");
							bar_notice = sys->sprint("Reverted %d cell(s) to Base", cnt);
							force = 1;
						}
					}
					break KbdLoop;
				29 =>	# Ctrl+] -> Cycle to next scenario
					if(book.scenarios != nil && len book.scenarios > 1){
						nxt := (book.cur_scen + 1) % len book.scenarios;
						switch_scenario(book, nxt);
						bar_notice = "Scenario: " + book.scenarios[nxt].name;
						emit_event(srv, "recalc\n");
						if(compare_mode) build_compare_matrix(book);
						force = 1;
					}
					break KbdLoop;
				Keyboard->Esc =>
					if(compare_mode){
						compare_mode = 0;
						force = 1;
					}
					break KbdLoop;
				17 =>	# Ctrl+Q -> Quit
					shutdown_sheetfs(mountpt);
					win.wmctl("exit");
					exit;
				19 =>	# Ctrl+S -> Save As (.s9)
					dlg_mode = 2;
					dp := default_s9_path(book.filename);
					dlg_buf = strip_s9(base_of_path(dp));
					load_dlg_dir(dir_of_path(dp));
					force = 1;
					break KbdLoop;
				25 =>	# Ctrl+Y -> Redo
					ns := do_redo(book);
					if(ns >= 0 && ns < len book.sheets){
						cur_sheet = ns;
						ensure_visible(win, book.sheets[cur_sheet]);
						force = 1;
					}
					break KbdLoop;
				26 =>	# Ctrl+Z -> Undo
					ns := do_undo(book);
					if(ns >= 0 && ns < len book.sheets){
						cur_sheet = ns;
						ensure_visible(win, book.sheets[cur_sheet]);
						force = 1;
					}
					break KbdLoop;
				Keyboard->Up =>
					if(sh.cur_r > 0) sh.cur_r--;
					sel_anc_r = sh.cur_r; sel_anc_c = sh.cur_c;
					ensure_visible(win, sh);
				Keyboard->Down =>
					sh.cur_r++;
					sel_anc_r = sh.cur_r; sel_anc_c = sh.cur_c;
					ensure_visible(win, sh);
				Keyboard->Left =>
					if(sh.cur_c > 0) sh.cur_c--;
					sel_anc_r = sh.cur_r; sel_anc_c = sh.cur_c;
					ensure_visible(win, sh);
				Keyboard->Right or '\t' =>
					sh.cur_c++;
					sel_anc_r = sh.cur_r; sel_anc_c = sh.cur_c;
					ensure_visible(win, sh);
				Keyboard->Pgup =>
					sh.cur_r -= 15;
					if(sh.cur_r < 0) sh.cur_r = 0;
					sel_anc_r = sh.cur_r; sel_anc_c = sh.cur_c;
					ensure_visible(win, sh);
				Keyboard->Pgdown =>
					sh.cur_r += 15;
					sel_anc_r = sh.cur_r; sel_anc_c = sh.cur_c;
					ensure_visible(win, sh);
				Keyboard->Home =>
					sh.cur_r = 0; sh.cur_c = 0; sh.top_r = 0; sh.left_c = 0;
					sel_anc_r = 0; sel_anc_c = 0;
				'\n' or '\r' =>
					editing = 1;
					cl := getcell(book, cur_sheet, sh.cur_r, sh.cur_c);
					if(cl != nil && len cl.formula > 0){
						f := cl.formula;
						if(len f >= 4 && f[0:4] == "of:=")
							f = "=" + f[4:];
						editbuf = f;
					}else if(cl != nil)
						editbuf = cl.disp;
					else
						editbuf = "";
					edit_cur = len editbuf;
					break KbdLoop;
				Keyboard->Del or '\b' =>
					(r0, c0, r1, c1) := sel_bounds(sh);
					for(rr := r0; rr <= r1; rr++)
						for(cc := c0; cc <= c1; cc++)
							commit_cell_undo(book, cur_sheet, rr, cc, "", 0);
					recalc(book);
					force = 1;
					break KbdLoop;
				Keyboard->APP | 'c' =>
					wmclient->snarfput(copy_range_tsv(book, cur_sheet));
					bar_notice = "Copied selection";
					break KbdLoop;
				Keyboard->APP | 'v' =>
					sn := wmclient->snarfget();
					if(paste_range_tsv(book, cur_sheet, sn) > 0){
						bar_notice = "Pasted";
						force = 1;
					}
					break KbdLoop;
				* =>
					if(c >= 32 && c < 127){
						editing = 1;
						editbuf = "";
						editbuf[0] = c;
						edit_cur = 1;
					}
					break KbdLoop;
				}
				alt{
				c = <-win.ctxt.kbd =>
					;
				* =>
					break KbdLoop;
				}
			}
			redraw(win, book, cur_sheet, editing, editbuf, force);
		}
	}
}
