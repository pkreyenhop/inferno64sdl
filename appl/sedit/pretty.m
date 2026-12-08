SeditPretty: module
{
	PATH: con "/dis/sedit/pretty.dis";

	ST_ATOM:    con 0;
	ST_BOLD:    con 1; # function name / list head
	ST_SPECIAL: con 2; # define, defun, lambda, if, cond, let, etc.
	ST_STR:     con 3;
	ST_NUM:     con 4;
	ST_PAREN:   con 5;

	Span: adt {
		r:        Draw->Rect;
		text:     string;
		style:    int;
		node:     ref SeditTree->Node;
		is_paren: int;
	};

	init:          fn(t: SeditTree);
	is_special:    fn(s: string): int;
	is_descendant: fn(n, anc: ref SeditTree->Node): int;
	pretty_str:    fn(root: ref SeditTree->Node): string;
	layout:        fn(root: ref SeditTree->Node, font, bfont: ref Draw->Font, x0, y0, line_h, max_cols: int): (array of ref Span, int);
	hit_test:      fn(spans: array of ref Span, x, y: int): ref SeditTree->Node;
};
