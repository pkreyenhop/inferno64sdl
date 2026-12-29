implement Model;

include "sys.m";
	sys: Sys;
include "math.m";
	math: Math;
include "model.m";

init()
{
	sys = load Sys Sys->PATH;
	math = load Math Math->PATH;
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

colname(c: int): string
{
	s := "";
	n := c + 1;
	while(n > 0){
		rem := (n - 1) % 26;
		ch := "";
		ch[0] = 'A' + rem;
		s = ch + s;
		n = (n - 1) / 26;
	}
	return s;
}

celladdr(r, c: int): string
{
	return colname(c) + string (r + 1);
}

parse_a1(s: string): (int, int, int)
{
	i := 0;
	n := len s;
	if(i < n && s[i] == '$') i++;
	c := 0;
	hascol := 0;
	while(i < n){
		ch := s[i];
		if(ch >= 'A' && ch <= 'Z'){
			c = c * 26 + (ch - 'A' + 1);
			hascol = 1;
			i++;
		}else if(ch >= 'a' && ch <= 'z'){
			c = c * 26 + (ch - 'a' + 1);
			hascol = 1;
			i++;
		}else{
			break;
		}
	}
	if(!hascol)
		return (0, 0, 0);
	if(i < n && s[i] == '$') i++;
	r := 0;
	hasrow := 0;
	while(i < n && s[i] >= '0' && s[i] <= '9'){
		r = r * 10 + (s[i] - '0');
		hasrow = 1;
		i++;
	}
	if(!hasrow || i != n || r <= 0)
		return (0, 0, 0);
	return (r - 1, c - 1, 1);
}

findsheet(b: ref Book, name: string): int
{
	if(b == nil || b.sheets == nil)
		return -1;
	ln := tolower(trim(name));
	for(i := 0; i < len b.sheets; i++){
		if(b.sheets[i] != nil && tolower(trim(b.sheets[i].name)) == ln)
			return i;
	}
	return -1;
}

parse_odf_addr(b: ref Book, defsheet: int, s: string): (int, int, int, int)
{
	s = trim(s);
	if(len s == 0)
		return (-1, 0, 0, 0);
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

parse_s9_addr(b: ref Book, s: string): (int, int, int, int)
{
	bang := -1;
	for(i := 0; i < len s; i++){
		if(s[i] == '!'){
			bang = i;
			break;
		}
	}
	if(bang < 0)
		return (-1, 0, 0, 0);
	sp := s[0:bang];
	ap := s[bang+1:];
	sidx := -1;
	isd := len sp > 0;
	for(i = 0; i < len sp; i++)
		if(sp[i] < '0' || sp[i] > '9') isd = 0;
	if(isd)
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

# ---------------------------------------------------------------------------
# Book & cell operations
# ---------------------------------------------------------------------------

default_scenarios(): array of ref Scenario
{
	return array[] of { ref Scenario("Base", nil) };
}

new_blank_book(dir: string): ref Book
{
	rows := array[64] of array of ref Cell;
	sh := ref Sheet("Sheet1", 50, 12, rows, nil, 0, 0, 0, 0);
	fnm := "untitled.ss9";
	if(len dir > 0)
		fnm = dir + "/untitled.ss9";
	return ref Book(fnm, array[] of { sh }, nil, default_scenarios(), 0, nil, nil);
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

replace_all_str(s, old, nw: string): string
{
	if(len old == 0 || len s < len old)
		return s;
	out := "";
	i := 0;
	n := len s;
	m := len old;
	while(i <= n - m){
		if(s[i:i + m] == old){
			out += nw;
			i += m;
		}else{
			out[len out] = s[i];
			i++;
		}
	}
	if(i < n)
		out += s[i:];
	return out;
}

needs_sheet_quote(name: string): int
{
	for(i := 0; i < len name; i++){
		c := name[i];
		if(!((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_'))
			return 1;
	}
	return 0;
}

rewrite_formula_sheet(f, oldname, newname: string): string
{
	if(len f == 0)
		return f;
	nq := newname;
	if(needs_sheet_quote(newname))
		nq = "'" + newname + "'";
	# ODF quoted & unquoted references
	f = replace_all_str(f, "[$'" + oldname + "'.", "[$" + nq + ".");
	f = replace_all_str(f, ":$'" + oldname + "'.", ":$" + nq + ".");
	if(!needs_sheet_quote(oldname)){
		f = replace_all_str(f, "[$" + oldname + ".", "[$" + nq + ".");
		f = replace_all_str(f, ":$" + oldname + ".", ":$" + nq + ".");
	}
	# Excel-style Sheet! and 'Sheet Name'! references
	f = replace_all_str(f, "'" + oldname + "'!", nq + "!");
	if(!needs_sheet_quote(oldname))
		f = replace_all_str(f, oldname + "!", nq + "!");
	return f;
}

rename_sheet(b: ref Book, sidx: int, newname: string): int
{
	nn := trim(newname);
	if(b == nil || sidx < 0 || sidx >= len b.sheets || len nn == 0)
		return 0;
	oldname := b.sheets[sidx].name;
	if(oldname == nn)
		return 1;
	b.sheets[sidx].name = nn;
	for(si := 0; si < len b.sheets; si++){
		sh := b.sheets[si];
		for(r := 0; r < sh.nrows && r < len sh.rows; r++){
			row := sh.rows[r];
			if(row == nil) continue;
			for(c := 0; c < len row; c++){
				cl := row[c];
				if(cl != nil && len cl.formula > 0)
					cl.formula = rewrite_formula_sheet(cl.formula, oldname, nn);
			}
		}
	}
	for(l := b.base_snap; l != nil; l = tl l){
		ov := hd l;
		if(len ov.raw > 0 && ov.raw[0] == '=')
			ov.raw = rewrite_formula_sheet(ov.raw, oldname, nn);
	}
	if(b.scenarios != nil){
		for(k := 1; k < len b.scenarios; k++){
			if(b.scenarios[k] == nil) continue;
			for(ol := b.scenarios[k].overrides; ol != nil; ol = tl ol){
				ov := hd ol;
				if(len ov.raw > 0 && ov.raw[0] == '=')
					ov.raw = rewrite_formula_sheet(ov.raw, oldname, nn);
			}
		}
	}
	return 1;
}

getcell(b: ref Book, sidx, r, c: int): ref Cell
{
	if(b == nil || sidx < 0 || sidx >= len b.sheets)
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

parse_numeric_str(s: string): (int, real)
{
	t := trim(s);
	if(len t == 0)
		return (0, 0.0);
	i := 0;
	n := len t;
	neg := 0;
	if(i < n && (t[i] == '-' || t[i] == '+')){
		if(t[i] == '-') neg = 1;
		i++;
	}
	# Strip optional currency prefix ($, NZ$, US$, AU$, £, €)
	if(i + 2 < n && t[i + 2] == '$'){
		p2 := tolower(t[i:i + 2]);
		if(p2 == "nz" || p2 == "us" || p2 == "au")
			i += 3;
	}else if(i < n && (t[i] == '$' || t[i] == '£' || t[i] == '€')){
		i++;
	}
	if(!neg && i < n && (t[i] == '-' || t[i] == '+')){
		if(t[i] == '-') neg = 1;
		i++;
	}
	while(i < n && t[i] == ' ')
		i++;
	if(i >= n)
		return (0, 0.0);

	clean := "";
	if(neg) clean = "-";
	hasdig := 0;
	dots := 0;
	in_exp := 0;
	exp_digs := 0;
	for(; i < n; i++){
		ch := t[i];
		if(ch >= '0' && ch <= '9'){
			if(in_exp) exp_digs = 1;
			else hasdig = 1;
			clean[len clean] = ch;
		}else if(ch == '.' && !in_exp){
			dots++;
			if(dots > 1) return (0, 0.0);
			clean[len clean] = ch;
		}else if(ch == ',' && !in_exp && dots == 0 && hasdig){
			;
		}else if((ch == 'e' || ch == 'E') && hasdig && !in_exp){
			in_exp = 1;
			clean[len clean] = ch;
			if(i + 1 < n && (t[i + 1] == '+' || t[i + 1] == '-')){
				i++;
				clean[len clean] = t[i];
			}
		}else{
			return (0, 0.0);
		}
	}
	if(!hasdig || (in_exp && !exp_digs))
		return (0, 0.0);
	return (1, real clean);
}

commit_cell_raw(b: ref Book, sidx, r, c: int, text: string)
{
	if(b == nil || sidx < 0 || sidx >= len b.sheets)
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
	}else if(len t >= 2 && t[len t - 1] == '%'){
		(pok, pnum) := parse_numeric_str(t[0:len t - 1]);
		if(pok){
			cell.vtype = "percentage";
			cell.raw_num = pnum / 100.0;
		}else{
			cell.vtype = "string";
			cell.raw_str = t;
		}
	}else{
		(nok, num) := parse_numeric_str(t);
		if(nok){
			if(cell.vtype != "percentage")
				cell.vtype = "float";
			cell.raw_num = num;
		}else{
			cell.vtype = "string";
			cell.raw_str = t;
		}
	}
}

find_name_for_cell(b: ref Book, sidx, r, c: int): string
{
	if(b == nil) return "";
	for(nl := b.names; nl != nil; nl = tl nl){
		nr := hd nl;
		if(nr.sheetidx == sidx && nr.row == r && nr.col == c)
			return nr.name;
	}
	return "";
}

cell_label_for(b: ref Book, sidx, r, c: int): string
{
	nm := find_name_for_cell(b, sidx, r, c);
	if(nm != "")
		return nm;
	sh := b.sheets[sidx];
	if(c > 0){
		cl := getcell(b, sidx, r, c - 1);
		if(cl != nil && cl.val.kind == VSTR && len cl.disp > 0){
			lbl := cl.disp;
			if(len lbl > 28) lbl = lbl[0:27] + "…";
			return lbl + " (" + celladdr(r, c) + ")";
		}
	}
	return sh.name + "!" + celladdr(r, c);
}

find_next_cell(b: ref Book, sidx: int, query: string): (int, int, int)
{
	q := tolower(trim(query));
	if(len q == 0 || b == nil || sidx < 0 || sidx >= len b.sheets)
		return (0, 0, 0);
	sh := b.sheets[sidx];
	sr := sh.cur_r;
	sc := sh.cur_c;
	for(pass := 0; pass < 2; pass++){
		rstart := sr;
		if(pass == 1) rstart = 0;
		rend := sh.nrows;
		if(pass == 1) rend = sr + 1;
		for(r := rstart; r < rend && r < len sh.rows; r++){
			row := sh.rows[r];
			if(row == nil) continue;
			cstart := 0;
			if(pass == 0 && r == sr) cstart = sc + 1;
			for(c := cstart; c < len row; c++){
				cl := row[c];
				if(cl == nil) continue;
				hay := tolower(cl.disp + " " + cl.formula);
				if(contains_str(hay, q))
					return (1, r, c);
			}
		}
	}
	return (0, 0, 0);
}

# ---------------------------------------------------------------------------
# Display formatting & Vera glyph sanitization
# ---------------------------------------------------------------------------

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
		if(c == '\t' || c == '\n' || c == '\r')
			out[len out] = ' ';
		else if(c == 16r2192)
			out += "->";
		else if(c == 16r2190)
			out += "<-";
		else if(is_vera_glyph(c))
			out[len out] = c;
	}
	if(!orig_lead_sp){
		k := 0;
		while(k < len out && out[k] == ' ')
			k++;
		if(k > 0)
			out = out[k:];
	}
	return out;
}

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
			if(math->fabs(pct - real ip) < 1e-6)
				return sys->sprint("%d%%", ip);
			p1 := math->rint(pct * 10.0) / 10.0;
			if(math->fabs(pct - p1) < 1e-4)
				return sys->sprint("%.1f%%", pct);
			return sys->sprint("%.2f%%", pct);
		}
		iv := big math->rint(v.num);
		if(math->fabs(v.num - real iv) < 1e-6){
			if(iv >= big 1900 && iv <= big 2200)
				return string iv;
			return format_int_commas(iv);
		}
		if(v.num != 0.0 && math->fabs(v.num) < 0.01)
			return sys->sprint("%.4f", v.num);
		return sys->sprint("%.2f", v.num);
	}
	return "";
}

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
			if(math->fabs(pct - real ip) < 1e-9)
				return sys->sprint("%d%%", ip);
			return sys->sprint("%.10g%%", pct);
		}
		iv := big math->rint(v.num);
		if(math->fabs(v.num - real iv) < 1e-9)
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

cell_raw_text(b: ref Book, sidx, r, c: int): string
{
	cl := getcell(b, sidx, r, c);
	if(cl == nil)
		return "";
	return format_raw(cl);
}

sheet_tsv(sh: ref Sheet): string
{
	out := "";
	for(r := 0; r < sh.nrows && r < len sh.rows; r++){
		row := sh.rows[r];
		if(row != nil){
			line := "";
			last_nonempty := -1;
			for(c := 0; c < len row; c++){
				if(row[c] != nil && len format_plain(row[c]) > 0)
					last_nonempty = c;
			}
			for(c = 0; c <= last_nonempty; c++){
				if(c > 0) line += "\t";
				if(row[c] != nil)
					line += format_plain(row[c]);
			}
			out += line;
		}
		out += "\n";
	}
	return out;
}

# ---------------------------------------------------------------------------
# Scenario Dimension Engine (Lotus Improv / Quantrix sparse overlays)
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

base_value_for_cell(b: ref Book, sidx, r, c: int): string
{
	if(b == nil) return "";
	snap := find_override(b.base_snap, sidx, r, c);
	if(snap != nil)
		return snap.raw;
	return cell_raw_text(b, sidx, r, c);
}

ensure_base_snap(b: ref Book, sidx, r, c: int)
{
	if(find_override(b.base_snap, sidx, r, c) != nil)
		return;
	cl := getcell(b, sidx, r, c);
	raw := "";
	vt := "";
	if(cl != nil){
		raw = format_raw(cl);
		vt = cl.vtype;
	}
	b.base_snap = ref CellOverride(sidx, r, c, raw, vt) :: b.base_snap;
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
		sc.overrides = ref CellOverride(sidx, r, c, raw, "") :: sc.overrides;
}

del_scen_override(b: ref Book, scen_idx, sidx, r, c: int): int
{
	if(b.scenarios == nil || scen_idx <= 0 || scen_idx >= len b.scenarios || b.scenarios[scen_idx] == nil)
		return 0;
	(nl, found) := remove_override_from(b.scenarios[scen_idx].overrides, sidx, r, c);
	b.scenarios[scen_idx].overrides = nl;
	return found;
}

apply_scenario_raw(b: ref Book, target: int): int
{
	if(b == nil || b.scenarios == nil || target < 0 || target >= len b.scenarios)
		return 0;
	if(target == b.cur_scen)
		return 1;
	for(l := b.base_snap; l != nil; l = tl l){
		ov := hd l;
		commit_cell_raw(b, ov.sidx, ov.r, ov.c, ov.raw);
		if(ov.vtype == "percentage"){
			cl := getcell(b, ov.sidx, ov.r, ov.c);
			if(cl != nil) cl.vtype = "percentage";
		}
	}
	b.base_snap = nil;
	b.cur_scen = target;
	if(target > 0 && b.scenarios[target] != nil){
		for(ol := b.scenarios[target].overrides; ol != nil; ol = tl ol){
			ov := hd ol;
			ensure_base_snap(b, ov.sidx, ov.r, ov.c);
			commit_cell_raw(b, ov.sidx, ov.r, ov.c, ov.raw);
		}
	}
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
			ovs = ref CellOverride(ov.sidx, ov.r, ov.c, ov.raw, ov.vtype) :: ovs;
		}
	}
	na := array[n + 1] of ref Scenario;
	na[0:] = b.scenarios;
	na[n] = ref Scenario(trim(name), ovs);
	b.scenarios = na;
	return n;
}

delete_scenario_raw(b: ref Book, idx: int): int
{
	if(b.scenarios == nil || idx <= 0 || idx >= len b.scenarios)
		return 0;
	if(b.cur_scen == idx)
		apply_scenario_raw(b, 0);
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

revert_cell_raw(b: ref Book, sidx, r, c: int): int
{
	if(b.cur_scen <= 0)
		return 0;
	if(!del_scen_override(b, b.cur_scen, sidx, r, c))
		return 0;
	snap := find_override(b.base_snap, sidx, r, c);
	if(snap != nil){
		commit_cell_raw(b, sidx, r, c, snap.raw);
		if(snap.vtype == "percentage"){
			cl := getcell(b, sidx, r, c);
			if(cl != nil) cl.vtype = "percentage";
		}
		(nb, nil) := remove_override_from(b.base_snap, sidx, r, c);
		b.base_snap = nb;
	}
	return 1;
}

commit_cell_scen_raw(b: ref Book, sidx, r, c: int, val: string)
{
	t := trim(val);
	if(b.cur_scen > 0){
		if(len t > 0 && t[0] == '='){
			del_scen_override(b, b.cur_scen, sidx, r, c);
			(nb, nil) := remove_override_from(b.base_snap, sidx, r, c);
			b.base_snap = nb;
			commit_cell_raw(b, sidx, r, c, val);
		}else{
			ensure_base_snap(b, sidx, r, c);
			commit_cell_raw(b, sidx, r, c, val);
			nw := cell_raw_text(b, sidx, r, c);
			set_scen_override(b, b.cur_scen, sidx, r, c, nw);
		}
	}else{
		commit_cell_raw(b, sidx, r, c, val);
	}
}

is_pinned(b: ref Book, sidx, r, c: int): int
{
	if(b == nil) return 0;
	return find_override(b.pinned, sidx, r, c) != nil;
}

toggle_pin(b: ref Book, sidx, r, c: int): int
{
	if(b == nil) return 0;
	if(find_override(b.pinned, sidx, r, c) != nil){
		(np, nil) := remove_override_from(b.pinned, sidx, r, c);
		b.pinned = np;
		return 0;
	}
	b.pinned = ref CellOverride(sidx, r, c, "", "") :: b.pinned;
	return 1;
}

format_delta(base_v, scen_v: real, is_pct: int): string
{
	diff := scen_v - base_v;
	if(math->fabs(diff) < 1e-9)
		return "0";
	sign := "+";
	ad := diff;
	if(diff < 0.0){ sign = "-"; ad = -diff; }
	if(is_pct){
		pp := ad * 100.0;
		ip := int math->rint(pp);
		if(math->fabs(pp - real ip) < 1e-4)
			return sys->sprint("%s%dpp", sign, ip);
		return sys->sprint("%s%.2fpp", sign, pp);
	}
	ds := "";
	iv := big math->rint(ad);
	if(math->fabs(ad - real iv) < 1e-4)
		ds = sign + format_int_commas(iv);
	else if(ad < 0.01)
		ds = sys->sprint("%s%.4f", sign, ad);
	else
		ds = sys->sprint("%s%.2f", sign, ad);
	if(math->fabs(base_v) > 1e-6){
		pct := (diff / math->fabs(base_v)) * 100.0;
		ps := "+";
		if(pct < 0.0){ ps = "-"; pct = -pct; }
		ds += sys->sprint(" (%s%.1f%%)", ps, pct);
	}
	return ds;
}

is_ident_char(c: int): int
{
	return (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_';
}

shift_formula(f: string, dr, dc, min_r, min_c: int): string
{
	if(len f == 0 || (dr == 0 && dc == 0))
		return f;
	out := "";
	n := len f;
	i := 0;
	inquotes := 0;
	while(i < n){
		ch := f[i];
		if(ch == '"'){
			inquotes = !inquotes;
			out[len out] = ch;
			i++;
			continue;
		}
		if(inquotes){
			out[len out] = ch;
			i++;
			continue;
		}
		# Check for start of cell ref: optional '$' + 1..3 letters + optional '$' + digits
		prev_ok := (i == 0 || !is_ident_char(f[i - 1]));
		if(prev_ok && (ch == '$' || (ch >= 'A' && ch <= 'Z') || (ch >= 'a' && ch <= 'z'))){
			j := i;
			abs_c := 0;
			if(j < n && f[j] == '$'){ abs_c = 1; j++; }
			cstart := j;
			while(j < n && ((f[j] >= 'A' && f[j] <= 'Z') || (f[j] >= 'a' && f[j] <= 'z')) && j - cstart < 3)
				j++;
			cend := j;
			abs_r := 0;
			if(j < n && f[j] == '$'){ abs_r = 1; j++; }
			rstart := j;
			while(j < n && f[j] >= '0' && f[j] <= '9')
				j++;
			rend := j;
			next_ok := (j >= n || (!is_ident_char(f[j]) && f[j] != '(' && f[j] != '!'));
			if(cend > cstart && rend > rstart && next_ok){
				(rr, cc, ok) := parse_a1(f[i:j]);
				if(ok){
					if(!abs_c && cc >= min_c){
						cc += dc;
						if(cc < 0) cc = 0;
					}
					if(!abs_r && rr >= min_r){
						rr += dr;
						if(rr < 0) rr = 0;
					}
					if(abs_c) out += "$";
					out += colname(cc);
					if(abs_r) out += "$";
					out += string (rr + 1);
					i = j;
					continue;
				}
			}
		}
		out[len out] = ch;
		i++;
	}
	return out;
}

shift_ovs_row(ovs: list of ref CellOverride, sidx, at_r, delta: int): list of ref CellOverride
{
	out: list of ref CellOverride;
	for(l := ovs; l != nil; l = tl l){
		ov := hd l;
		if(ov.sidx == sidx){
			if(delta < 0 && ov.r == at_r) continue;
			if(ov.r >= at_r) ov.r += delta;
			if(len ov.raw > 0 && ov.raw[0] == '='){
				minr := at_r;
				if(delta < 0) minr = at_r + 1;
				ov.raw = shift_formula(ov.raw, delta, 0, minr, 0);
			}
		}
		out = ov :: out;
	}
	rev: list of ref CellOverride;
	for(l = out; l != nil; l = tl l) rev = hd l :: rev;
	return rev;
}

insert_row(b: ref Book, sidx, at_r: int)
{
	if(b == nil || sidx < 0 || sidx >= len b.sheets || at_r < 0)
		return;
	orig := b.cur_scen;
	if(orig > 0) apply_scenario_raw(b, 0);

	sh := b.sheets[sidx];
	if(at_r > sh.nrows) at_r = sh.nrows;
	new_n := sh.nrows + 1;
	nr := array[new_n + 8] of array of ref Cell;
	for(r := 0; r < at_r && r < len sh.rows; r++)
		nr[r] = sh.rows[r];
	for(r = at_r; r < sh.nrows && r < len sh.rows; r++)
		nr[r + 1] = sh.rows[r];
	sh.rows = nr;
	sh.nrows = new_n;

	for(r = 0; r < sh.nrows && r < len sh.rows; r++){
		row := sh.rows[r];
		if(row == nil) continue;
		for(c := 0; c < len row; c++){
			if(row[c] != nil && len row[c].formula > 0)
				row[c].formula = shift_formula(row[c].formula, 1, 0, at_r, 0);
		}
	}
	for(nl := b.names; nl != nil; nl = tl nl){
		nrng := hd nl;
		if(nrng.sheetidx == sidx){
			if(nrng.row >= at_r) nrng.row++;
			if(nrng.row2 >= at_r) nrng.row2++;
		}
	}
	b.pinned = shift_ovs_row(b.pinned, sidx, at_r, 1);
	if(b.scenarios != nil){
		for(k := 1; k < len b.scenarios; k++)
			if(b.scenarios[k] != nil)
				b.scenarios[k].overrides = shift_ovs_row(b.scenarios[k].overrides, sidx, at_r, 1);
	}
	if(orig > 0) apply_scenario_raw(b, orig);
}

delete_row(b: ref Book, sidx, at_r: int)
{
	if(b == nil || sidx < 0 || sidx >= len b.sheets || at_r < 0)
		return;
	sh := b.sheets[sidx];
	if(at_r >= sh.nrows || sh.nrows <= 1)
		return;
	orig := b.cur_scen;
	if(orig > 0) apply_scenario_raw(b, 0);

	for(r := at_r; r + 1 < sh.nrows && r + 1 < len sh.rows; r++)
		sh.rows[r] = sh.rows[r + 1];
	if(sh.nrows - 1 < len sh.rows)
		sh.rows[sh.nrows - 1] = nil;
	sh.nrows--;

	for(r = 0; r < sh.nrows && r < len sh.rows; r++){
		row := sh.rows[r];
		if(row == nil) continue;
		for(c := 0; c < len row; c++){
			if(row[c] != nil && len row[c].formula > 0)
				row[c].formula = shift_formula(row[c].formula, -1, 0, at_r + 1, 0);
		}
	}
	for(nl := b.names; nl != nil; nl = tl nl){
		nrng := hd nl;
		if(nrng.sheetidx == sidx){
			if(nrng.row > at_r) nrng.row--;
			if(nrng.row2 > at_r) nrng.row2--;
		}
	}
	b.pinned = shift_ovs_row(b.pinned, sidx, at_r, -1);
	if(b.scenarios != nil){
		for(k := 1; k < len b.scenarios; k++)
			if(b.scenarios[k] != nil)
				b.scenarios[k].overrides = shift_ovs_row(b.scenarios[k].overrides, sidx, at_r, -1);
	}
	if(orig > 0) apply_scenario_raw(b, orig);
}

define_name(b: ref Book, name: string, sidx, r0, c0, r1, c1: int): int
{
	nm := trim(name);
	if(b == nil || sidx < 0 || sidx >= len b.sheets)
		return 0;
	if(len nm == 0){
		# Remove any name pointing at (sidx, r0, c0)
		out: list of ref NamedRange;
		rem := 0;
		for(nl := b.names; nl != nil; nl = tl nl){
			nr := hd nl;
			if(nr.sheetidx == sidx && nr.row == r0 && nr.col == c0) rem = 1;
			else out = nr :: out;
		}
		b.names = out;
		return rem;
	}
	lnm := tolower(nm);
	for(nl := b.names; nl != nil; nl = tl nl){
		nr := hd nl;
		if(tolower(nr.name) == lnm){
			nr.name = nm;
			nr.sheetidx = sidx; nr.row = r0; nr.col = c0; nr.row2 = r1; nr.col2 = c1;
			return 1;
		}
	}
	addr := sys->sprint("%d!%s", sidx, celladdr(r0, c0));
	if(r1 > r0 || c1 > c0) addr += ":" + celladdr(r1, c1);
	b.names = ref NamedRange(nm, addr, sidx, r0, c0, r1, c1) :: b.names;
	return 1;
}
