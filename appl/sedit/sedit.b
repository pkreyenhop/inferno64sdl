implement SEdit;

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Image, Font, Point, Rect: import draw;
include "keyboard.m";
include "tk.m";
include "wmclient.m";
	wmclient: Wmclient;
	Window: import wmclient;
include "tree.m";
	T: SeditTree;
	Node: import T;
	NATOM, NSTR, NLIST, NQUOTE: import T;
include "pretty.m";
	P: SeditPretty;
	Span: import P;
	ST_ATOM, ST_BOLD, ST_SPECIAL, ST_STR, ST_NUM, ST_PAREN: import P;
include "sedit.m";

TBAR_H: con 36;
ACT_H:  con 32;
TOP_H:  con 68;  # TBAR_H + ACT_H
STAT_H: con 44;
LINE_H: con 24;

UndoSnap: adt {
	root:   ref Node;
	sel_id: int;
};

# Palette (Neutral Modern Light — Interlisp SEdit edition)
c_bg, c_herobg, c_hdr, c_border, c_grid: ref Image;
c_text, c_muted, c_sel, c_selbg, c_rngbg, c_paren, c_str, c_num, c_editbg, c_amber, c_red: ref Image;
font, bfont, hdrfont, smfont: ref Font;
bufimg: ref Image;
bufw, bufh: int;
ready := 0;

setup(): string
{
	if(ready) return nil;
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	wmclient = load Wmclient Wmclient->PATH;
	T = load SeditTree SeditTree->PATH;
	P = load SeditPretty SeditPretty->PATH;
	if(T == nil || P == nil)
		return sys->sprint("sedit: failed to load /dis/sedit/{tree,pretty}.dis: %r");
	T->init();
	P->init(T);
	ready = 1;
	return nil;
}

initcolors(d: ref Display)
{
	c_bg     = d.white;
	c_herobg = d.color(int 16rf8fafcff);
	c_hdr    = d.color(int 16rf1f5f9ff);
	c_border = d.color(int 16rcbd5e1ff);
	c_grid   = d.color(int 16re2e8f0ff);
	c_text   = d.color(int 16r0f172aff);
	c_muted  = d.color(int 16r64748bff);
	c_sel    = d.color(int 16r2563ebff);
	c_selbg  = d.color(int 16rdbeafeff);
	c_rngbg  = d.color(int 16reff6ffff);
	c_paren  = d.color(int 16r94a3b8ff);
	c_str    = d.color(int 16r059669ff);
	c_num    = d.color(int 16r7c3aedff);
	c_editbg = d.color(int 16rfef3c7ff);
	c_amber  = d.color(int 16rd97706ff);
	c_red    = d.color(int 16rdc2626ff);
	bufimg   = nil;
	bufw = 0; bufh = 0;

	font = Font.open(d, "/fonts/vera/vera/vera.14.font");
	if(font == nil) font = Font.open(d, "/fonts/pelm/unicode.8.font");
	bfont = Font.open(d, "/fonts/vera/verabd/verabd.14.font");
	if(bfont == nil) bfont = font;
	hdrfont = Font.open(d, "/fonts/vera/verabd/verabd.12.font");
	if(hdrfont == nil) hdrfont = bfont;
	smfont = Font.open(d, "/fonts/vera/vera/vera.12.font");
	if(smfont == nil) smfont = font;
}

pretty_format(src: string): string
{
	if(setup() != nil) return src;
	(root, err) := T->parse(src);
	if(err != nil || root == nil) return src;
	return P->pretty_str(root);
}

# ---------------------------------------------------------------------------
# Headless Self-Test (-t)
# ---------------------------------------------------------------------------

selftest(): string
{
	if((err := setup()) != nil) return err;

	# 1. Parse & pretty-print
	src := "(define (fact n) (if (= n 0) 1 (* n (fact (- n 1)))))";
	(root, perr) := T->parse(src);
	if(perr != nil || root == nil) return "parse failed: " + perr;
	if(T->to_str(root) != src) return "roundtrip mismatch: " + T->to_str(root);
	pp := P->pretty_str(root);
	if(len pp < len src) return "pretty_str too short";

	# 2. Structural navigation: root -> child 2 (if ...) -> child 2 (1)
	ifn := root.children[2];
	if(ifn.kind != NLIST || ifn.children[0].text != "if") return "nav if failed";
	one := ifn.children[2];
	if(one.text != "1") return "nav 1 failed";

	# 3. Wrap '1' in (+ 1) -> insert sibling '0' after '1' -> (+ 1 0)
	cur: ref Node;
	(root, cur) = T->wrap_list(root, one, "+");
	if(cur.text != "+") return "wrap head failed";
	cur = T->nav_next(cur); # '1'
	(root, cur) = T->insert_sib(root, cur, 1, "0");
	if(T->to_str(cur.parent) != "(+ 1 0)") return "insert_sib failed: " + T->to_str(cur.parent);

	# 4. Swap '0' left -> (+ 0 1)
	(root, cur) = T->swap_sib(root, cur, -1);
	if(T->to_str(cur.parent) != "(+ 0 1)") return "swap_sib failed: " + T->to_str(cur.parent);

	# 5. Delete '0' -> (+ 1), delete '+' -> (1), unwrap -> 1
	(root, cur) = T->delete_node(root, cur);
	if(T->to_str(cur.parent) != "(+ 1)") return "delete 0 failed: " + T->to_str(cur.parent);
	(root, cur) = T->delete_node(root, cur.parent.children[0]); # delete '+'
	(root, cur) = T->unwrap_splice(root, cur.parent);
	if(T->to_str(root) != src) return "unwrap restore failed: " + T->to_str(root);

	# 6. Extend & Shrink list boundaries
	(r2, e2) := T->parse("(a (b c) d e)");
	if(e2 != nil) return "parse extend failed";
	(r2, nil) = T->extend_right(r2, r2.children[1]);
	if(T->to_str(r2) != "(a (b c d) e)") return "extend_right failed: " + T->to_str(r2);
	(r2, nil) = T->shrink_right(r2, r2.children[1]);
	if(T->to_str(r2) != "(a (b c) d e)") return "shrink_right failed: " + T->to_str(r2);

	return nil;
}

# ---------------------------------------------------------------------------
# GUI Helpers
# ---------------------------------------------------------------------------

draw_btn(img: ref Image, x, y: int, label: string, style: int): Rect
{
	pad := 8;
	tw := hdrfont.width(label);
	bh := 24;
	bw := tw + pad * 2;
	r := Rect((x, y), (x + bw, y + bh));
	bg := c_bg;
	bdr := c_border;
	fg := c_text;
	if(style == 2){ bg = c_sel; bdr = c_sel; fg = c_bg; }
	else if(style == 1){ bg = c_selbg; bdr = c_sel; fg = c_sel; }
	else if(style == 3){ bg = c_editbg; bdr = c_amber; fg = c_amber; }
	img.draw(r, bg, nil, (0, 0));
	img.border(r, 1, bdr, (0, 0));
	img.text((x + pad, y + (bh - hdrfont.height) / 2), fg, (0, 0), hdrfont, label);
	return r;
}

pt_in(r: Rect, x, y: int): int
{
	return r.dx() > 0 && x >= r.min.x && x < r.max.x && y >= r.min.y && y < r.max.y;
}

clipf(f: ref Font, s: string, maxw: int): string
{
	if(len s == 0 || maxw <= 4 || f == nil) return "";
	if(f.width(s) <= maxw) return s;
	lo := 0; hi := len s;
	while(lo < hi){
		mid := (lo + hi + 1) / 2;
		if(f.width(s[0:mid]) <= maxw) lo = mid;
		else hi = mid - 1;
	}
	return s[0:lo];
}

EdUI: adt {
	title:      string;
	root:       ref Node;
	cur:        ref Node;
	spans:      array of ref Span;
	total_h:    int;
	scroll_y:   int;
	editing:    int;
	editbuf:    string;
	edit_cur:   int;
	notice:     string;
	undo_stk:   list of ref UndoSnap;
	redo_stk:   list of ref UndoSnap;
	defs:       array of ref DefItem;
	picker:     int;     # 1 = showing Definitions Picker overlay
	pick_scrl:  int;
	new_mode:   int;     # 1 = typing new function name in picker
	new_buf:    string;

	# Hit-test rects
	r_done, r_abort, r_defs, r_undo: Rect;
	r_wrap, r_unwrap, r_insb, r_insa, r_swl, r_swr, r_extend, r_shrink, r_del: Rect;
	r_pbox, r_pnew, r_pclose, r_plist: Rect;
};

push_undo(eu: ref EdUI)
{
	sid := 0;
	if(eu.cur != nil) sid = eu.cur.id;
	eu.undo_stk = ref UndoSnap(T->clone_tree(eu.root, nil), sid) :: eu.undo_stk;
	eu.redo_stk = nil;
}

do_undo(eu: ref EdUI)
{
	if(eu.undo_stk == nil){ eu.notice = "Nothing to undo"; return; }
	sid := 0;
	if(eu.cur != nil) sid = eu.cur.id;
	eu.redo_stk = ref UndoSnap(T->clone_tree(eu.root, nil), sid) :: eu.redo_stk;
	snap := hd eu.undo_stk;
	eu.undo_stk = tl eu.undo_stk;
	eu.root = snap.root;
	eu.cur = T->find_by_id(eu.root, snap.sel_id);
	if(eu.cur == nil) eu.cur = eu.root;
	eu.notice = "Undo";
}

do_redo(eu: ref EdUI)
{
	if(eu.redo_stk == nil){ eu.notice = "Nothing to redo"; return; }
	sid := 0;
	if(eu.cur != nil) sid = eu.cur.id;
	eu.undo_stk = ref UndoSnap(T->clone_tree(eu.root, nil), sid) :: eu.undo_stk;
	snap := hd eu.redo_stk;
	eu.redo_stk = tl eu.redo_stk;
	eu.root = snap.root;
	eu.cur = T->find_by_id(eu.root, snap.sel_id);
	if(eu.cur == nil) eu.cur = eu.root;
	eu.notice = "Redo";
}

span_color(sp: ref Span, in_sel: int): ref Image
{
	if(sp.is_paren){
		if(in_sel) return c_sel;
		return c_paren;
	}
	case sp.style {
	ST_SPECIAL => return c_sel;
	ST_STR     => return c_str;
	ST_NUM     => return c_num;
	*          => return c_text;
	}
}

redraw(win: ref Window, eu: ref EdUI)
{
	wimg := win.image;
	if(wimg == nil) return;
	wr := wimg.r;
	w := wr.dx();
	h := wr.dy();
	if(w < 160 || h < 140) return;

	if(bufimg == nil || bufw != w || bufh != h){
		bufimg = nil;
		bufimg = win.display.newimage(Rect((0, 0), (w, h)), wimg.chans, 0, Draw->White);
		bufw = w; bufh = h;
	}
	img := bufimg;
	if(img == nil) return;

	img.draw(Rect((0, 0), (w, h)), c_bg, nil, (0, 0));

	# Row 1: SEdit Title + Primary Actions (Done / Defs / Undo / Abort)
	img.draw(Rect((0, 0), (w, TBAR_H)), c_herobg, nil, (0, 0));
	img.draw(Rect((0, TBAR_H - 1), (w, TBAR_H)), c_border, nil, (0, 0));
	by := (TBAR_H - 24) / 2;

	dw := hdrfont.width("Done") + 16;
	aw := hdrfont.width("Abort") + 16;
	uw := hdrfont.width("Undo") + 16;
	eu.r_done  = draw_btn(img, w - 8 - dw, by, "Done", 2);
	eu.r_abort = draw_btn(img, eu.r_done.min.x - 6 - aw, by, "Abort", 0);
	eu.r_undo  = draw_btn(img, eu.r_abort.min.x - 6 - uw, by, "Undo", 0);
	left_lim := eu.r_undo.min.x;
	eu.r_defs = Rect((0,0),(0,0));
	if(eu.defs != nil){
		fw := hdrfont.width("Defs") + 16;
		eu.r_defs = draw_btn(img, eu.r_undo.min.x - 6 - fw, by, "Defs", eu.picker);
		left_lim = eu.r_defs.min.x;
	}

	tlbl := "SEdit — " + eu.title;
	img.text((10, (TBAR_H - bfont.height) / 2), c_text, (0, 0), bfont, clipf(bfont, tlbl, left_lim - 20));
	if(eu.notice != ""){
		nx := 18 + bfont.width(tlbl);
		if(nx + 40 < left_lim)
			img.text((nx, (TBAR_H - smfont.height) / 2), c_sel, (0, 0), smfont, clipf(smfont, eu.notice, left_lim - nx - 10));
	}

	# Row 2: Structural Editing Action Bar (Interlisp SEdit commands)
	img.draw(Rect((0, TBAR_H), (w, TOP_H)), c_hdr, nil, (0, 0));
	img.draw(Rect((0, TOP_H - 1), (w, TOP_H)), c_border, nil, (0, 0));
	ay := TBAR_H + (ACT_H - 24) / 2;
	ax := 8;
	eu.r_wrap   = draw_btn(img, ax, ay, "Wrap (", 0);       ax = eu.r_wrap.max.x + 5;
	eu.r_unwrap = draw_btn(img, ax, ay, "Unwrap", 0);       ax = eu.r_unwrap.max.x + 5;
	eu.r_insb   = draw_btn(img, ax, ay, "Ins Before", 0);   ax = eu.r_insb.max.x + 5;
	eu.r_insa   = draw_btn(img, ax, ay, "Ins After", 0);    ax = eu.r_insa.max.x + 5;
	eu.r_swl    = draw_btn(img, ax, ay, "Swap <", 0);       ax = eu.r_swl.max.x + 5;
	eu.r_swr    = draw_btn(img, ax, ay, "Swap >", 0);       ax = eu.r_swr.max.x + 5;
	eu.r_extend = draw_btn(img, ax, ay, "Extend >", 0);     ax = eu.r_extend.max.x + 5;
	eu.r_shrink = draw_btn(img, ax, ay, "Shrink <", 0);     ax = eu.r_shrink.max.x + 5;
	eu.r_del    = draw_btn(img, ax, ay, "Delete", 0);

	# Main Pretty-Printed S-Expression Canvas
	cy0 := TOP_H;
	cy1 := h - STAT_H;
	max_cols := (w - 32) / 8;
	if(max_cols < 40) max_cols = 40;
	if(max_cols > 88) max_cols = 88;
	(eu.spans, eu.total_h) = P->layout(eu.root, font, bfont, 16, cy0 + 12 - eu.scroll_y, LINE_H, max_cols);

	# Highlight selected subtree spans first
	if(eu.spans != nil){
		for(i := 0; i < len eu.spans; i++){
			sp := eu.spans[i];
			if(sp.r.max.y <= cy0 || sp.r.min.y >= cy1) continue;
			in_sel := P->is_descendant(sp.node, eu.cur);
			if(in_sel){
				bg := c_selbg;
				if(eu.editing && sp.node == eu.cur) bg = c_editbg;
				img.draw(Rect((sp.r.min.x - 1, sp.r.min.y + 1), (sp.r.max.x + 1, sp.r.max.y - 1)), bg, nil, (0, 0));
			}
			# Draw text (or inline edit buffer for active atom)
			f := font;
			if(sp.style == ST_BOLD || sp.style == ST_SPECIAL || (sp.is_paren && in_sel))
				f = bfont;
			ty := sp.r.min.y + (LINE_H - f.height) / 2;
			if(eu.editing && sp.node == eu.cur && !sp.is_paren){
				ec := eu.edit_cur;
				if(ec < 0) ec = 0;
				if(ec > len eu.editbuf) ec = len eu.editbuf;
				shown := eu.editbuf[0:ec] + "|" + eu.editbuf[ec:];
				ew := f.width(shown) + 10;
				er := Rect((sp.r.min.x - 2, sp.r.min.y + 1), (sp.r.min.x + ew, sp.r.max.y - 1));
				img.draw(er, c_editbg, nil, (0, 0));
				img.border(er, 1, c_amber, (0, 0));
				img.text((sp.r.min.x + 2, ty), c_text, (0, 0), f, shown);
			}else{
				img.text((sp.r.min.x, ty), span_color(sp, in_sel), (0, 0), f, sp.text);
			}
			if(sp.node == eu.cur && !sp.is_paren && !eu.editing)
				img.border(Rect((sp.r.min.x - 2, sp.r.min.y + 1), (sp.r.max.x + 2, sp.r.max.y - 1)), 1, c_sel, (0, 0));
		}
	}

	# Bottom Status & Keymap Bar (STAT_H)
	img.draw(Rect((0, cy1), (w, h)), c_herobg, nil, (0, 0));
	img.draw(Rect((0, cy1), (w, cy1 + 1)), c_border, nil, (0, 0));

	kind_s := "Atom";
	if(eu.cur != nil){
		case eu.cur.kind {
		NLIST  => kind_s = sys->sprint("List (%d)", len eu.cur.children);
		NSTR   => kind_s = "String";
		NQUOTE => kind_s = "Quote";
		}
	}
	sel_info := sys->sprint("%s · depth %d · %s", kind_s, T->node_depth(eu.cur), T->to_str(eu.cur));
	img.text((10, cy1 + 5), c_sel, (0, 0), hdrfont, clipf(hdrfont, sel_info, w - 20));
	hints := "Arrows: navigate tree   Enter: edit atom   (: wrap   u: unwrap   a/i: insert after/before   d: delete   ]/[: extend/shrink   Ctrl+Z: undo   Ctrl+S: done";
	img.text((10, cy1 + 24), c_muted, (0, 0), smfont, clipf(smfont, hints, w - 20));

	# Definitions Picker Modal (when invoked via (ed) or clicking Defs)
	if(eu.picker){
		pw := 460;
		if(pw > w - 32) pw = w - 32;
		ph := 360;
		if(ph > h - TOP_H - 32) ph = h - TOP_H - 32;
		px := (w - pw) / 2;
		py := TOP_H + ((h - TOP_H) - ph) / 2;
		eu.r_pbox = Rect((px, py), (px + pw, py + ph));
		img.draw(Rect((px + 4, py + 4), (px + pw + 4, py + ph + 4)), c_grid, nil, (0, 0));
		img.draw(eu.r_pbox, c_bg, nil, (0, 0));
		img.border(eu.r_pbox, 2, c_sel, (0, 0));

		img.draw(Rect((px + 2, py + 2), (px + pw - 2, py + 34)), c_sel, nil, (0, 0));
		img.text((px + 12, py + 10), c_bg, (0, 0), bfont, "SEdit — Select Function / Definition");

		fy := py + 34;
		img.draw(Rect((px + 2, fy), (px + pw - 2, fy + 36)), c_hdr, nil, (0, 0));
		img.draw(Rect((px + 2, fy + 35), (px + pw - 2, fy + 36)), c_border, nil, (0, 0));
		eu.r_pnew = draw_btn(img, px + 8, fy + 6, "+ New Function", eu.new_mode);
		cw := hdrfont.width("Close") + 16;
		eu.r_pclose = draw_btn(img, px + pw - 8 - cw, fy + 6, "Close", 0);

		ly0 := fy + 38;
		bot_h := 36;
		if(eu.new_mode) bot_h = 72;
		ly1 := py + ph - bot_h;
		eu.r_plist = Rect((px + 2, ly0), (px + pw - 2, ly1));
		img.draw(eu.r_plist, c_bg, nil, (0, 0));

		rh := 28;
		ly := ly0 - eu.pick_scrl;
		if(eu.defs == nil || len eu.defs == 0){
			img.text((px + 14, ly0 + 12), c_muted, (0, 0), font, "No user definitions yet. Click '+ New Function' to create one.");
		}else{
			for(i := 0; i < len eu.defs; i++){
				if(ly >= ly0 && ly + rh <= ly1){
					img.draw(Rect((px + 8, ly + rh - 1), (px + pw - 8, ly + rh)), c_hdr, nil, (0, 0));
					img.text((px + 14, ly + 6), c_sel, (0, 0), bfont, clipf(bfont, eu.defs[i].name, 150));
					img.text((px + 170, ly + 6), c_muted, (0, 0), smfont, clipf(smfont, eu.defs[i].src, pw - 182));
				}
				ly += rh;
			}
		}

		img.draw(Rect((px + 2, ly1), (px + pw - 2, py + ph - 2)), c_hdr, nil, (0, 0));
		img.draw(Rect((px + 2, ly1), (px + pw - 2, ly1 + 1)), c_border, nil, (0, 0));
		if(eu.new_mode){
			img.text((px + 12, ly1 + 12), c_text, (0, 0), bfont, "Name:");
			ix := px + 12 + bfont.width("Name:") + 8;
			ir := Rect((ix, ly1 + 6), (px + pw - 12, ly1 + 34));
			img.draw(ir, c_bg, nil, (0, 0));
			img.border(ir, 2, c_sel, (0, 0));
			img.text((ix + 6, ly1 + 12), c_text, (0, 0), font, eu.new_buf + "|");
			img.text((px + 12, ly1 + 44), c_muted, (0, 0), smfont, "Enter: create (define (name ) )   Esc: cancel");
		}else{
			img.text((px + 12, ly1 + 10), c_muted, (0, 0), smfont, "Click any definition to edit it structurally in SEdit.");
		}
	}

	wimg.draw(wr, img, nil, (0, 0));
	win.display.image.flush(Draw->Flushnow);
}

start_edit_atom(eu: ref EdUI, initial: string)
{
	if(eu.cur == nil) return;
	if(eu.cur.kind == NLIST || eu.cur.kind == NQUOTE){
		# Editing a list inserts a new child atom inside it
		push_undo(eu);
		(eu.root, eu.cur) = T->insert_child(eu.root, eu.cur, initial);
	}
	eu.editing = 1;
	if(len initial > 0) eu.editbuf = initial;
	else eu.editbuf = T->to_str(eu.cur);
	eu.edit_cur = len eu.editbuf;
}

commit_edit_atom(eu: ref EdUI)
{
	if(!eu.editing) return;
	eu.editing = 0;
	t := eu.editbuf;
	if(len t == 0) return;
	push_undo(eu);
	# If user typed a compound S-expression like (+ 1 2), parse it and splice!
	if(t[0] == '(' || t[0] == '\''){
		(nn, err) := T->parse(t);
		if(err == nil && nn != nil){
			if(eu.cur == eu.root){
				eu.root = nn; eu.cur = nn;
			}else if(eu.cur.parent != nil){
				idx := T->child_index(eu.cur);
				if(idx >= 0){
					eu.cur.parent.children[idx] = nn;
					nn.parent = eu.cur.parent;
					eu.cur = nn;
				}
			}
			return;
		}
	}
	T->set_atom_text(eu.cur, t);
}

# ---------------------------------------------------------------------------
# Public Interactive Editor Entry Point
# ---------------------------------------------------------------------------

edit(ctxt: ref Draw->Context, title, src: string, defs: array of ref DefItem): (int, string, string)
{
	if((err := setup()) != nil)
		return (0, "", err);
	rc := chan of (int, string, string);
	spawn edit_proc(ctxt, title, src, defs, rc);
	return <-rc;
}

edit_proc(ctxt: ref Draw->Context, title, src: string, defs: array of ref DefItem, rc: chan of (int, string, string))
{
	# Isolate SEdit in its own process group so win.wmctl("exit") never kills the host Lisp REPL!
	sys->pctl(Sys->NEWPGRP, nil);

	wmclient->init();
	if(ctxt == nil) ctxt = wmclient->makedrawcontext();
	if(ctxt == nil){
		rc <-= (0, "", sys->sprint("sedit: cannot make draw context: %r"));
		return;
	}

	open_picker := 0;
	if(src == ""){
		open_picker = 1;
		src = "(define (my-fn x)\n  x)";
		if(title == "") title = "Scratch";
	}
	(root, perr) := T->parse(src);
	if(perr != nil || root == nil){
		rc <-= (0, "", "sedit: parse error: " + perr);
		return;
	}

	win := wmclient->window(ctxt, "SEdit — " + title, Wmclient->Appl);
	initcolors(win.display);
	win.reshape(Rect((0, 0), (860, 560)));
	win.onscreen("place");
	win.startinput("kbd" :: "ptr" :: nil);

	eu := ref EdUI(
		title, root, root, nil, 0, 0,
		0, "", 0, "", nil, nil,
		defs, open_picker, 0, 0, "",
		Rect((0,0),(0,0)), Rect((0,0),(0,0)), Rect((0,0),(0,0)), Rect((0,0),(0,0)),
		Rect((0,0),(0,0)), Rect((0,0),(0,0)), Rect((0,0),(0,0)), Rect((0,0),(0,0)),
		Rect((0,0),(0,0)), Rect((0,0),(0,0)), Rect((0,0),(0,0)), Rect((0,0),(0,0)), Rect((0,0),(0,0)),
		Rect((0,0),(0,0)), Rect((0,0),(0,0)), Rect((0,0),(0,0)), Rect((0,0),(0,0))
	);
	redraw(win, eu);

	lastb := 0;
	last_click_ms := 0;
	last_click_id := -1;

	for(;;) alt{
	ctl := <-win.ctl or
	ctl = <-win.ctxt.ctl =>
		if(ctl == "exit"){
			rc <-= (0, "", nil);
			win.wmctl("exit");
			exit;
		}
		oldimg := win.image;
		win.wmctl(ctl);
		if(win.image != nil && (win.image != oldimg || win.image.r.dx() != bufw || win.image.r.dy() != bufh))
			redraw(win, eu);

	p := <-win.ctxt.ptr =>
		if(!win.pointer(*p) && win.image != nil){
			r := win.image.r;
			lx := p.xy.x - r.min.x;
			ly := p.xy.y - r.min.y;

			if(((p.buttons & 8) && !(lastb & 8)) || ((p.buttons & 16) && !(lastb & 16))){
				delta := 0;
				if(p.buttons & 8) delta -= 36;
				if(p.buttons & 16) delta += 36;
				if(eu.picker){
					eu.pick_scrl += delta;
					if(eu.pick_scrl < 0) eu.pick_scrl = 0;
				}else{
					eu.scroll_y += delta;
					if(eu.scroll_y < 0) eu.scroll_y = 0;
				}
				redraw(win, eu);
			}else if((p.buttons & 1) && !(lastb & 1)){
				eu.notice = "";
				if(eu.picker){
					if(!pt_in(eu.r_pbox, lx, ly) || pt_in(eu.r_pclose, lx, ly)){
						eu.picker = 0; eu.new_mode = 0;
					}else if(pt_in(eu.r_pnew, lx, ly)){
						eu.new_mode = 1; eu.new_buf = "";
					}else if(pt_in(eu.r_plist, lx, ly) && eu.defs != nil){
						idx := (ly - eu.r_plist.min.y + eu.pick_scrl) / 28;
						if(idx >= 0 && idx < len eu.defs){
							(nr, ne) := T->parse(eu.defs[idx].src);
							if(ne == nil && nr != nil){
								eu.title = eu.defs[idx].name;
								eu.root = nr; eu.cur = nr;
								eu.undo_stk = nil; eu.redo_stk = nil;
								eu.scroll_y = 0; eu.picker = 0; eu.new_mode = 0;
								win.settitle("SEdit — " + eu.title);
							}
						}
					}
					redraw(win, eu);
				}else if(ly < TBAR_H){
					if(eu.editing) commit_edit_atom(eu);
					if(pt_in(eu.r_done, lx, ly)){
						out := T->to_str(eu.root);
						rc <-= (1, out, nil);
						win.wmctl("exit");
						exit;
					}else if(pt_in(eu.r_abort, lx, ly)){
						rc <-= (0, "", nil);
						win.wmctl("exit");
						exit;
					}else if(pt_in(eu.r_undo, lx, ly)){
						do_undo(eu);
					}else if(pt_in(eu.r_defs, lx, ly)){
						eu.picker = !eu.picker; eu.new_mode = 0;
					}
					redraw(win, eu);
				}else if(ly < TOP_H){
					if(eu.editing) commit_edit_atom(eu);
					if(pt_in(eu.r_wrap, lx, ly)){
						push_undo(eu);
						(eu.root, eu.cur) = T->wrap_list(eu.root, eu.cur, "fn");
						start_edit_atom(eu, "");
					}else if(pt_in(eu.r_unwrap, lx, ly)){
						push_undo(eu);
						(eu.root, eu.cur) = T->unwrap_splice(eu.root, eu.cur);
					}else if(pt_in(eu.r_insb, lx, ly)){
						push_undo(eu);
						(eu.root, eu.cur) = T->insert_sib(eu.root, eu.cur, 0, "x");
						start_edit_atom(eu, "");
					}else if(pt_in(eu.r_insa, lx, ly)){
						push_undo(eu);
						(eu.root, eu.cur) = T->insert_sib(eu.root, eu.cur, 1, "x");
						start_edit_atom(eu, "");
					}else if(pt_in(eu.r_swl, lx, ly)){
						push_undo(eu);
						(eu.root, eu.cur) = T->swap_sib(eu.root, eu.cur, -1);
					}else if(pt_in(eu.r_swr, lx, ly)){
						push_undo(eu);
						(eu.root, eu.cur) = T->swap_sib(eu.root, eu.cur, 1);
					}else if(pt_in(eu.r_extend, lx, ly)){
						push_undo(eu);
						(eu.root, eu.cur) = T->extend_right(eu.root, eu.cur);
					}else if(pt_in(eu.r_shrink, lx, ly)){
						push_undo(eu);
						(eu.root, eu.cur) = T->shrink_right(eu.root, eu.cur);
					}else if(pt_in(eu.r_del, lx, ly)){
						push_undo(eu);
						(eu.root, eu.cur) = T->delete_node(eu.root, eu.cur);
					}
					redraw(win, eu);
				}else if(ly < r.dy() - STAT_H){
					if(eu.editing) commit_edit_atom(eu);
					hit := P->hit_test(eu.spans, lx, ly);
					if(hit != nil){
						now := sys->millisec();
						if(last_click_id == hit.id && now - last_click_ms < 400 && (hit.kind == NATOM || hit.kind == NSTR)){
							eu.cur = hit;
							start_edit_atom(eu, "");
							last_click_id = -1;
						}else{
							eu.cur = hit;
							last_click_id = hit.id;
							last_click_ms = now;
						}
						redraw(win, eu);
					}
				}
			}
			lastb = p.buttons;
		}

	c := <-win.ctxt.kbd =>
		if(eu.picker){
			if(eu.new_mode){
				case c {
				'\n' or '\r' =>
					nm := eu.new_buf;
					if(len nm > 0){
						(nr, ne) := T->parse("(define (" + nm + " x) x)");
						if(ne == nil && nr != nil){
							eu.title = nm; eu.root = nr; eu.cur = nr;
							eu.undo_stk = nil; eu.redo_stk = nil;
							win.settitle("SEdit — " + nm);
						}
					}
					eu.new_mode = 0; eu.picker = 0;
				Keyboard->Esc => eu.new_mode = 0;
				'\b' or 127 => if(len eu.new_buf > 0) eu.new_buf = eu.new_buf[0:len eu.new_buf - 1];
				* => if(c >= 33 && c < 127) eu.new_buf[len eu.new_buf] = c;
				}
			}else if(c == Keyboard->Esc){
				eu.picker = 0;
			}
			redraw(win, eu);
		}else if(eu.editing){
			if(eu.edit_cur < 0) eu.edit_cur = 0;
			if(eu.edit_cur > len eu.editbuf) eu.edit_cur = len eu.editbuf;
			case c {
			'\n' or '\r' => commit_edit_atom(eu);
			Keyboard->Esc => eu.editing = 0;
			Keyboard->Left => if(eu.edit_cur > 0) eu.edit_cur--;
			Keyboard->Right => if(eu.edit_cur < len eu.editbuf) eu.edit_cur++;
			Keyboard->Home => eu.edit_cur = 0;
			Keyboard->End => eu.edit_cur = len eu.editbuf;
			'\b' =>
				if(eu.edit_cur > 0){
					eu.editbuf = eu.editbuf[0:eu.edit_cur - 1] + eu.editbuf[eu.edit_cur:];
					eu.edit_cur--;
				}
			Keyboard->Del =>
				if(eu.edit_cur < len eu.editbuf)
					eu.editbuf = eu.editbuf[0:eu.edit_cur] + eu.editbuf[eu.edit_cur + 1:];
			* =>
				if(c >= 32 && c < 127){
					ch := ""; ch[0] = c;
					eu.editbuf = eu.editbuf[0:eu.edit_cur] + ch + eu.editbuf[eu.edit_cur:];
					eu.edit_cur++;
				}
			}
			redraw(win, eu);
		}else{
			eu.notice = "";
			case c {
			17 => # Ctrl+Q -> Abort
				rc <-= (0, "", nil);
				win.wmctl("exit");
				exit;
			19 => # Ctrl+S -> Done & install
				out := T->to_str(eu.root);
				rc <-= (1, out, nil);
				win.wmctl("exit");
				exit;
			26 => do_undo(eu);
			25 => do_redo(eu);
			Keyboard->Up    => eu.cur = T->nav_parent(eu.cur);
			Keyboard->Down  => eu.cur = T->nav_child(eu.cur);
			Keyboard->Left  => eu.cur = T->nav_prev(eu.cur);
			Keyboard->Right => eu.cur = T->nav_next(eu.cur);
			'\n' or '\r'    => start_edit_atom(eu, "");
			'(' =>
				push_undo(eu);
				(eu.root, eu.cur) = T->wrap_list(eu.root, eu.cur, "fn");
				start_edit_atom(eu, "");
			'u' =>
				push_undo(eu);
				(eu.root, eu.cur) = T->unwrap_splice(eu.root, eu.cur);
			'a' =>
				push_undo(eu);
				(eu.root, eu.cur) = T->insert_sib(eu.root, eu.cur, 1, "x");
				start_edit_atom(eu, "");
			'i' =>
				push_undo(eu);
				(eu.root, eu.cur) = T->insert_sib(eu.root, eu.cur, 0, "x");
				start_edit_atom(eu, "");
			'd' or Keyboard->Del or '\b' =>
				push_undo(eu);
				(eu.root, eu.cur) = T->delete_node(eu.root, eu.cur);
			'<' =>
				push_undo(eu);
				(eu.root, eu.cur) = T->swap_sib(eu.root, eu.cur, -1);
			'>' =>
				push_undo(eu);
				(eu.root, eu.cur) = T->swap_sib(eu.root, eu.cur, 1);
			']' =>
				push_undo(eu);
				(eu.root, eu.cur) = T->extend_right(eu.root, eu.cur);
			'[' =>
				push_undo(eu);
				(eu.root, eu.cur) = T->shrink_right(eu.root, eu.cur);
			Keyboard->APP | 'c' =>
				wmclient->snarfput(T->to_str(eu.cur));
				eu.notice = "Copied S-expression";
			Keyboard->APP | 'v' =>
				sn := wmclient->snarfget();
				(nn, pe) := T->parse(sn);
				if(pe == nil && nn != nil){
					push_undo(eu);
					if(eu.cur == eu.root){ eu.root = nn; eu.cur = nn; }
					else if(eu.cur.parent != nil){
						idx := T->child_index(eu.cur);
						if(idx >= 0){
							eu.cur.parent.children[idx] = nn;
							nn.parent = eu.cur.parent;
							eu.cur = nn;
						}
					}
					eu.notice = "Pasted S-expression";
				}
			}
			redraw(win, eu);
		}
	}
}

# Standalone CLI entry point: sedit -t | sedit [file.scm]
init(ctxt: ref Draw->Context, argv: list of string)
{
	if((err := setup()) != nil){
		sys->fprint(sys->fildes(2), "%s\n", err);
		raise "fail:setup";
	}
	args := tl argv;
	if(args != nil && hd args == "-t"){
		terr := selftest();
		if(terr != nil){
			sys->fprint(sys->fildes(2), "sedit: self-test FAILED: %s\n", terr);
			raise "fail:test";
		}
		sys->print("sedit: self-test passed (parse, pretty-print, wrap/unwrap, insert/delete, swap, extend/shrink)\n");
		return;
	}
	src := "(define (fact n) (if (= n 0) 1 (* n (fact (- n 1)))))";
	title := "Scratch";
	if(args != nil){
		title = hd args;
		fd := sys->open(title, Sys->OREAD);
		if(fd != nil){
			buf := array[16384] of byte;
			s := "";
			while((n := sys->read(fd, buf, len buf)) > 0) s += string buf[0:n];
			if(len s > 0) src = s;
		}
	}
	(saved, out, eerr) := edit(ctxt, title, src, nil);
	if(eerr != nil)
		sys->fprint(sys->fildes(2), "%s\n", eerr);
	else if(saved)
		sys->print("%s\n", pretty_format(out));
}
