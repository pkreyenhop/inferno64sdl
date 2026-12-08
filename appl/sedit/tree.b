implement SeditTree;

include "sys.m";
	sys: Sys;
include "tree.m";

next_id := 1;
psrc := "";
ppos := 0;

init()
{
	sys = load Sys Sys->PATH;
}

mknode(kind: int, text: string, children: array of ref Node, parent: ref Node): ref Node
{
	n := ref Node(next_id++, kind, text, children, parent);
	if(children != nil){
		for(i := 0; i < len children; i++)
			if(children[i] != nil)
				children[i].parent = n;
	}
	return n;
}

is_ws(c: int): int
{
	return c == ' ' || c == '\t' || c == '\n' || c == '\r';
}

is_delim(c: int): int
{
	return is_ws(c) || c == '(' || c == ')' || c == '"' || c == ';' || c == '\'';
}

skip_ws()
{
	while(ppos < len psrc){
		c := psrc[ppos];
		if(is_ws(c)){
			ppos++;
		}else if(c == ';'){
			while(ppos < len psrc && psrc[ppos] != '\n')
				ppos++;
		}else{
			break;
		}
	}
}

parse_expr(parent: ref Node): (ref Node, string)
{
	skip_ws();
	if(ppos >= len psrc)
		return (nil, "unexpected end of input");
	c := psrc[ppos];
	if(c == ')')
		return (nil, "unexpected ')'");
	if(c == '\''){
		ppos++;
		(sub, err) := parse_expr(nil);
		if(err != nil) return (nil, err);
		q := mknode(NQUOTE, "'", array[] of { sub }, parent);
		return (q, nil);
	}
	if(c == '('){
		ppos++;
		items: list of ref Node;
		for(;;){
			skip_ws();
			if(ppos >= len psrc)
				return (nil, "unterminated '('");
			if(psrc[ppos] == ')'){
				ppos++;
				break;
			}
			(ch, err) := parse_expr(nil);
			if(err != nil) return (nil, err);
			items = ch :: items;
		}
		cnt := len items;
		arr := array[cnt] of ref Node;
		for(i := cnt - 1; i >= 0; i--){
			arr[i] = hd items;
			items = tl items;
		}
		return (mknode(NLIST, "", arr, parent), nil);
	}
	if(c == '"'){
		ppos++;
		s := "";
		while(ppos < len psrc && psrc[ppos] != '"'){
			if(psrc[ppos] == '\\' && ppos + 1 < len psrc){
				ppos++;
				case psrc[ppos] {
				'n' => s[len s] = '\n';
				't' => s[len s] = '\t';
				'r' => s[len s] = '\r';
				*   => s[len s] = psrc[ppos];
				}
				ppos++;
			}else{
				s[len s] = psrc[ppos++];
			}
		}
		if(ppos >= len psrc)
			return (nil, "unterminated string");
		ppos++;
		return (mknode(NSTR, s, nil, parent), nil);
	}
	start := ppos;
	while(ppos < len psrc && !is_delim(psrc[ppos]))
		ppos++;
	tok := psrc[start:ppos];
	return (mknode(NATOM, tok, nil, parent), nil);
}

parse(src: string): (ref Node, string)
{
	psrc = src;
	ppos = 0;
	skip_ws();
	if(ppos >= len psrc)
		return (mknode(NLIST, "", array[0] of ref Node, nil), nil);
	return parse_expr(nil);
}

escape_str(s: string): string
{
	out := "\"";
	for(i := 0; i < len s; i++){
		c := s[i];
		case c {
		'"'  => out += "\\\"";
		'\\' => out += "\\\\";
		'\n' => out += "\\n";
		'\t' => out += "\\t";
		'\r' => out += "\\r";
		*    => out[len out] = c;
		}
	}
	return out + "\"";
}

to_str(n: ref Node): string
{
	if(n == nil) return "";
	case n.kind {
	NATOM =>
		return n.text;
	NSTR =>
		return escape_str(n.text);
	NQUOTE =>
		if(n.children != nil && len n.children > 0)
			return "'" + to_str(n.children[0]);
		return "'";
	NLIST =>
		out := "(";
		if(n.children != nil){
			for(i := 0; i < len n.children; i++){
				if(i > 0) out += " ";
				out += to_str(n.children[i]);
			}
		}
		return out + ")";
	}
	return "";
}

clone_tree(n: ref Node, parent: ref Node): ref Node
{
	if(n == nil) return nil;
	ch: array of ref Node;
	if(n.children != nil){
		ch = array[len n.children] of ref Node;
	}
	c := ref Node(n.id, n.kind, n.text, ch, parent);
	if(n.children != nil){
		for(i := 0; i < len n.children; i++)
			ch[i] = clone_tree(n.children[i], c);
	}
	return c;
}

find_by_id(root: ref Node, id: int): ref Node
{
	if(root == nil) return nil;
	if(root.id == id) return root;
	if(root.children != nil){
		for(i := 0; i < len root.children; i++){
			r := find_by_id(root.children[i], id);
			if(r != nil) return r;
		}
	}
	return nil;
}

child_index(n: ref Node): int
{
	if(n == nil || n.parent == nil || n.parent.children == nil)
		return -1;
	ch := n.parent.children;
	for(i := 0; i < len ch; i++)
		if(ch[i] == n) return i;
	return -1;
}

node_depth(n: ref Node): int
{
	d := 0;
	for(p := n; p != nil && p.parent != nil; p = p.parent)
		d++;
	return d;
}

# ---------------------------------------------------------------------------
# Structural navigation
# ---------------------------------------------------------------------------

nav_parent(n: ref Node): ref Node
{
	if(n != nil && n.parent != nil) return n.parent;
	return n;
}

nav_child(n: ref Node): ref Node
{
	if(n != nil && n.children != nil && len n.children > 0)
		return n.children[0];
	return n;
}

nav_next(n: ref Node): ref Node
{
	if(n == nil || n.parent == nil) return n;
	idx := child_index(n);
	if(idx >= 0 && idx + 1 < len n.parent.children)
		return n.parent.children[idx + 1];
	return n;
}

nav_prev(n: ref Node): ref Node
{
	if(n == nil || n.parent == nil) return n;
	idx := child_index(n);
	if(idx > 0)
		return n.parent.children[idx - 1];
	return n;
}

# ---------------------------------------------------------------------------
# Interlisp SEdit Structural Operations
# ---------------------------------------------------------------------------

replace_in_parent(root, oldn, newn: ref Node): ref Node
{
	if(oldn == root || oldn.parent == nil){
		newn.parent = nil;
		return newn;
	}
	p := oldn.parent;
	idx := child_index(oldn);
	if(idx >= 0){
		p.children[idx] = newn;
		newn.parent = p;
	}
	return root;
}

wrap_list(root, cur: ref Node, head_atom: string): (ref Node, ref Node)
{
	if(cur == nil) return (root, cur);
	arr: array of ref Node;
	sel: ref Node;
	if(len head_atom > 0){
		hdn := mknode(NATOM, head_atom, nil, nil);
		arr = array[] of { hdn, cur };
		sel = hdn;
	}else{
		arr = array[] of { cur };
	}
	p := cur.parent;
	lst := mknode(NLIST, "", arr, p);
	if(sel == nil) sel = lst;
	if(cur == root || p == nil){
		lst.parent = nil;
		return (lst, sel);
	}
	idx := -1;
	for(i := 0; i < len p.children; i++)
		if(p.children[i] == cur){ idx = i; break; }
	if(idx >= 0) p.children[idx] = lst;
	return (root, sel);
}

unwrap_splice(root, cur: ref Node): (ref Node, ref Node)
{
	if(cur == nil || (cur.kind != NLIST && cur.kind != NQUOTE))
		return (root, cur);
	if(cur.children == nil || len cur.children == 0)
		return (root, cur);
	# If root, unwrap only if single child
	if(cur == root || cur.parent == nil){
		if(len cur.children == 1){
			ch := cur.children[0];
			ch.parent = nil;
			return (ch, ch);
		}
		return (root, cur);
	}
	p := cur.parent;
	if(p.kind != NLIST)
		return (root, cur);
	idx := child_index(cur);
	if(idx < 0) return (root, cur);
	m := len cur.children;
	n := len p.children;
	na := array[n - 1 + m] of ref Node;
	for(i := 0; i < idx; i++) na[i] = p.children[i];
	for(i = 0; i < m; i++){
		na[idx + i] = cur.children[i];
		cur.children[i].parent = p;
	}
	for(i = idx + 1; i < n; i++) na[i - 1 + m] = p.children[i];
	p.children = na;
	return (root, cur.children[0]);
}

insert_sib(root, cur: ref Node, after: int, text: string): (ref Node, ref Node)
{
	if(cur == nil) return (root, cur);
	if(cur.parent == nil || cur.parent.kind != NLIST){
		# Insert inside cur if cur is a list
		if(cur.kind == NLIST)
			return insert_child(root, cur, text);
		return (root, cur);
	}
	p := cur.parent;
	idx := child_index(cur);
	if(idx < 0) return (root, cur);
	pos := idx;
	if(after) pos = idx + 1;
	nn := mknode(NATOM, text, nil, p);
	n := len p.children;
	na := array[n + 1] of ref Node;
	for(i := 0; i < pos; i++) na[i] = p.children[i];
	na[pos] = nn;
	for(i = pos; i < n; i++) na[i + 1] = p.children[i];
	p.children = na;
	return (root, nn);
}

insert_child(root, cur: ref Node, text: string): (ref Node, ref Node)
{
	if(cur == nil || cur.kind != NLIST) return (root, cur);
	nn := mknode(NATOM, text, nil, cur);
	n := 0;
	if(cur.children != nil) n = len cur.children;
	na := array[n + 1] of ref Node;
	if(cur.children != nil) na[0:] = cur.children;
	na[n] = nn;
	cur.children = na;
	return (root, nn);
}

delete_node(root, cur: ref Node): (ref Node, ref Node)
{
	if(cur == nil || cur == root || cur.parent == nil)
		return (root, cur);
	p := cur.parent;
	if(p.kind == NQUOTE){
		# Deleting inside a quote removes the quote wrapper too
		return delete_node(root, p);
	}
	idx := child_index(cur);
	if(idx < 0) return (root, cur);
	n := len p.children;
	na := array[n - 1] of ref Node;
	k := 0;
	for(i := 0; i < n; i++)
		if(i != idx) na[k++] = p.children[i];
	p.children = na;
	if(len na == 0) return (root, p);
	if(idx < len na) return (root, na[idx]);
	return (root, na[len na - 1]);
}

swap_sib(root, cur: ref Node, dir: int): (ref Node, ref Node)
{
	if(cur == nil || cur.parent == nil || cur.parent.kind != NLIST)
		return (root, cur);
	p := cur.parent;
	idx := child_index(cur);
	ni := idx + dir;
	if(idx < 0 || ni < 0 || ni >= len p.children)
		return (root, cur);
	t := p.children[idx];
	p.children[idx] = p.children[ni];
	p.children[ni] = t;
	return (root, cur);
}

# Pull the next sibling right after list `cur` into the end of `cur`
extend_right(root, cur: ref Node): (ref Node, ref Node)
{
	if(cur == nil) return (root, cur);
	lst := cur;
	if(lst.kind != NLIST && lst.parent != nil && lst.parent.kind == NLIST)
		lst = lst.parent;
	if(lst.kind != NLIST || lst.parent == nil || lst.parent.kind != NLIST)
		return (root, cur);
	p := lst.parent;
	idx := child_index(lst);
	if(idx < 0 || idx + 1 >= len p.children)
		return (root, cur);
	victim := p.children[idx + 1];
	# Remove victim from parent
	pn := len p.children;
	pa := array[pn - 1] of ref Node;
	k := 0;
	for(i := 0; i < pn; i++)
		if(i != idx + 1) pa[k++] = p.children[i];
	p.children = pa;
	# Append victim to lst
	ln := len lst.children;
	la := array[ln + 1] of ref Node;
	la[0:] = lst.children;
	la[ln] = victim;
	victim.parent = lst;
	lst.children = la;
	return (root, cur);
}

# Push the last child of list `cur` out to become the next sibling after `cur`
shrink_right(root, cur: ref Node): (ref Node, ref Node)
{
	if(cur == nil) return (root, cur);
	lst := cur;
	if(lst.kind != NLIST && lst.parent != nil && lst.parent.kind == NLIST)
		lst = lst.parent;
	if(lst.kind != NLIST || lst.parent == nil || lst.parent.kind != NLIST)
		return (root, cur);
	if(len lst.children == 0)
		return (root, cur);
	p := lst.parent;
	idx := child_index(lst);
	if(idx < 0) return (root, cur);
	ln := len lst.children;
	ejected := lst.children[ln - 1];
	la := array[ln - 1] of ref Node;
	for(i := 0; i < ln - 1; i++) la[i] = lst.children[i];
	lst.children = la;
	# Insert ejected right after lst in parent
	pn := len p.children;
	pa := array[pn + 1] of ref Node;
	for(i = 0; i <= idx; i++) pa[i] = p.children[i];
	pa[idx + 1] = ejected;
	ejected.parent = p;
	for(i = idx + 1; i < pn; i++) pa[i + 1] = p.children[i];
	p.children = pa;
	return (root, cur);
}

set_atom_text(cur: ref Node, text: string): ref Node
{
	if(cur == nil) return nil;
	if(len text >= 2 && text[0] == '"' && text[len text - 1] == '"'){
		cur.kind = NSTR;
		cur.text = text[1:len text - 1];
	}else{
		cur.kind = NATOM;
		cur.text = text;
	}
	return cur;
}
