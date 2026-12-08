implement SeditPretty;

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Font, Rect: import draw;
include "tree.m";
	T: SeditTree;
	Node: import T;
	NATOM, NSTR, NLIST, NQUOTE: import T;
include "pretty.m";

init(t: SeditTree)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	T = t;
}

is_special(s: string): int
{
	case s {
	"define" or "defun" or "defmacro" or "lambda" or "fn" or
	"if" or "cond" or "let" or "let*" or "begin" or "quote" or
	"and" or "or" or "set!" or "else" =>
		return 1;
	}
	return 0;
}

is_num_atom(s: string): int
{
	if(len s == 0) return 0;
	if(s == "#t" || s == "#f" || s == "nil") return 1;
	i := 0;
	if((s[0] == '-' || s[0] == '+') && len s > 1) i = 1;
	hasd := 0;
	for(; i < len s; i++){
		c := s[i];
		if(c >= '0' && c <= '9') hasd = 1;
		else if(c != '.') return 0;
	}
	return hasd;
}

is_descendant(n, anc: ref Node): int
{
	if(n == nil || anc == nil) return 0;
	for(p := n; p != nil; p = p.parent)
		if(p == anc) return 1;
	return 0;
}

# Number of "header" forms to keep on the first line before indenting body forms by 2
body_form_hdr_count(head: string): int
{
	case head {
	"define" or "lambda" or "fn" or "let" or "let*" => return 2;
	"defun" or "defmacro" => return 3;
	"if" => return 2;
	"cond" or "begin" => return 1;
	}
	return 0;
}

flat_len(n: ref Node): int
{
	return len T->to_str(n);
}

# ---------------------------------------------------------------------------
# Pretty-print to multi-line string (used by (pp 'fn))
# ---------------------------------------------------------------------------

spaces(n: int): string
{
	s := "";
	for(i := 0; i < n; i++) s[len s] = ' ';
	return s;
}

pp_node(n: ref Node, col, max_cols: int): string
{
	if(n == nil) return "";
	if(n.kind != NLIST){
		if(n.kind == NQUOTE && n.children != nil && len n.children > 0)
			return "'" + pp_node(n.children[0], col + 1, max_cols);
		return T->to_str(n);
	}
	if(n.children == nil || len n.children == 0)
		return "()";

	# Keep short lists on a single line
	fl := flat_len(n);
	hd_name := "";
	if(n.children[0].kind == NATOM) hd_name = n.children[0].text;
	hdr_cnt := body_form_hdr_count(hd_name);
	if(col + fl <= max_cols && hdr_cnt == 0)
		return T->to_str(n);
	if(col + fl <= max_cols && len n.children <= 2 && hd_name != "cond" && hd_name != "begin")
		return T->to_str(n);

	out := "(";
	cur_col := col + 1;
	nc := len n.children;

	if(hdr_cnt > 0){
		# Special form: keep first hdr_cnt items on line 1, body forms indented by col+2
		for(i := 0; i < nc; i++){
			if(i == 0){
				s := pp_node(n.children[i], cur_col, max_cols);
				out += s;
				cur_col += len s;
			}else if(i < hdr_cnt){
				out += " ";
				cur_col++;
				s := pp_node(n.children[i], cur_col, max_cols);
				out += s;
				cur_col += len s;
			}else{
				ind := col + 2;
				out += "\n" + spaces(ind);
				out += pp_node(n.children[i], ind, max_cols);
			}
		}
		return out + ")";
	}

	# Regular call: align arguments under first argument (or col+2 if head is complex)
	s0 := pp_node(n.children[0], cur_col, max_cols);
	out += s0;
	arg_col := col + 1 + len s0 + 1;
	if(arg_col > col + 16 || n.children[0].kind == NLIST)
		arg_col = col + 2;
	for(i := 1; i < nc; i++){
		if(i == 1 && col + 1 + len s0 + 1 + flat_len(n.children[1]) <= max_cols){
			out += " " + pp_node(n.children[1], arg_col, max_cols);
		}else{
			out += "\n" + spaces(arg_col) + pp_node(n.children[i], arg_col, max_cols);
		}
	}
	return out + ")";
}

pretty_str(root: ref Node): string
{
	return pp_node(root, 0, 68);
}

# ---------------------------------------------------------------------------
# Visual Layout Engine: computes hit-testable Spans with Interlisp styling
# ---------------------------------------------------------------------------

LayCtx: adt {
	font:     ref Font;
	bfont:    ref Font;
	space_w:  int;
	x0:       int;
	y:        int;
	col:      int;
	x:        int;
	line_h:   int;
	max_cols: int;
	spans:    list of ref Span;
};

atom_style(n: ref Node): int
{
	if(n.kind == NSTR) return ST_STR;
	if(is_special(n.text)) return ST_SPECIAL;
	if(is_num_atom(n.text)) return ST_NUM;
	# Bold the function name in (define (fname ...)) or head of a list
	if(n.parent != nil && n.parent.kind == NLIST && n.parent.children != nil && len n.parent.children > 0){
		if(n.parent.children[0] == n){
			# Head of list — bold!
			return ST_BOLD;
		}
		# Second item in (defun fname ...) or (defmacro fname ...)
		if(len n.parent.children > 1 && n.parent.children[1] == n && n.parent.children[0].kind == NATOM){
			h := n.parent.children[0].text;
			if(h == "defun" || h == "defmacro" || h == "define")
				return ST_BOLD;
		}
	}
	return ST_ATOM;
}

emit_span(lc: ref LayCtx, text: string, style: int, node: ref Node, is_paren: int)
{
	f := lc.font;
	if(style == ST_BOLD || style == ST_SPECIAL) f = lc.bfont;
	w := f.width(text);
	if(w < 4) w = 4;
	sp := ref Span(Rect((lc.x, lc.y), (lc.x + w, lc.y + lc.line_h)), text, style, node, is_paren);
	lc.spans = sp :: lc.spans;
	lc.x += w;
	lc.col += len text;
}

emit_space(lc: ref LayCtx)
{
	lc.x += lc.space_w;
	lc.col++;
}

emit_newline(lc: ref LayCtx, indent_cols: int)
{
	lc.y += lc.line_h;
	lc.col = indent_cols;
	lc.x = lc.x0 + indent_cols * lc.space_w;
}

lay_node(lc: ref LayCtx, n: ref Node)
{
	if(n == nil) return;
	if(n.kind == NATOM || n.kind == NSTR){
		emit_span(lc, T->to_str(n), atom_style(n), n, 0);
		return;
	}
	if(n.kind == NQUOTE){
		emit_span(lc, "'", ST_PAREN, n, 1);
		if(n.children != nil && len n.children > 0)
			lay_node(lc, n.children[0]);
		return;
	}
	# NLIST
	start_col := lc.col;
	emit_span(lc, "(", ST_PAREN, n, 1);
	if(n.children == nil || len n.children == 0){
		emit_span(lc, ")", ST_PAREN, n, 1);
		return;
	}

	fl := flat_len(n);
	hd_name := "";
	if(n.children[0].kind == NATOM) hd_name = n.children[0].text;
	hdr_cnt := body_form_hdr_count(hd_name);
	nc := len n.children;

	inline_ok := (start_col + fl <= lc.max_cols && hdr_cnt == 0) ||
	             (start_col + fl <= lc.max_cols && nc <= 2 && hd_name != "cond" && hd_name != "begin");

	if(inline_ok){
		for(i := 0; i < nc; i++){
			if(i > 0) emit_space(lc);
			lay_node(lc, n.children[i]);
		}
		emit_span(lc, ")", ST_PAREN, n, 1);
		return;
	}

	if(hdr_cnt > 0){
		for(i := 0; i < nc; i++){
			if(i == 0){
				lay_node(lc, n.children[i]);
			}else if(i < hdr_cnt){
				emit_space(lc);
				lay_node(lc, n.children[i]);
			}else{
				emit_newline(lc, start_col + 2);
				lay_node(lc, n.children[i]);
			}
		}
		emit_span(lc, ")", ST_PAREN, n, 1);
		return;
	}

	lay_node(lc, n.children[0]);
	arg_col := lc.col + 1;
	if(arg_col > start_col + 16 || n.children[0].kind == NLIST)
		arg_col = start_col + 2;
	for(i := 1; i < nc; i++){
		if(i == 1 && lc.col + 1 + flat_len(n.children[1]) <= lc.max_cols){
			emit_space(lc);
			lay_node(lc, n.children[1]);
		}else{
			emit_newline(lc, arg_col);
			lay_node(lc, n.children[i]);
		}
	}
	emit_span(lc, ")", ST_PAREN, n, 1);
}

layout(root: ref Node, font, bfont: ref Font, x0, y0, line_h, max_cols: int): (array of ref Span, int)
{
	sw := 7;
	if(font != nil){
		w := font.width(" ");
		if(w > 0) sw = w;
	}
	lc := ref LayCtx(font, bfont, sw, x0, y0, 0, x0, line_h, max_cols, nil);
	lay_node(lc, root);
	cnt := len lc.spans;
	arr := array[cnt] of ref Span;
	for(i := cnt - 1; i >= 0; i--){
		arr[i] = hd lc.spans;
		lc.spans = tl lc.spans;
	}
	total_h := (lc.y - y0) + line_h + 16;
	return (arr, total_h);
}

hit_test(spans: array of ref Span, x, y: int): ref Node
{
	if(spans == nil) return nil;
	for(i := 0; i < len spans; i++){
		sp := spans[i];
		if(x >= sp.r.min.x && x < sp.r.max.x && y >= sp.r.min.y && y < sp.r.max.y)
			return sp.node;
	}
	return nil;
}
