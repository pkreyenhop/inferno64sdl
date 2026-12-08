SeditTree: module
{
	PATH: con "/dis/sedit/tree.dis";

	NATOM:  con 0;
	NSTR:   con 1;
	NLIST:  con 2;
	NQUOTE: con 3;

	Node: adt {
		id:       int;
		kind:     int;
		text:     string;         # atom text or unquoted string text
		children: array of ref Node;
		parent:   cyclic ref Node;
	};

	init: fn();

	# Parsing & serialization
	parse:         fn(src: string): (ref Node, string);
	to_str:        fn(n: ref Node): string;
	clone_tree:    fn(n: ref Node, parent: ref Node): ref Node;
	find_by_id:    fn(root: ref Node, id: int): ref Node;
	child_index:   fn(n: ref Node): int;
	node_depth:    fn(n: ref Node): int;

	# Structural navigation
	nav_parent:    fn(n: ref Node): ref Node;
	nav_child:     fn(n: ref Node): ref Node;
	nav_next:      fn(n: ref Node): ref Node;
	nav_prev:      fn(n: ref Node): ref Node;

	# Structural editing (Interlisp SEdit operations)
	wrap_list:     fn(root, cur: ref Node, head_atom: string): (ref Node, ref Node);
	unwrap_splice: fn(root, cur: ref Node): (ref Node, ref Node);
	insert_sib:    fn(root, cur: ref Node, after: int, text: string): (ref Node, ref Node);
	insert_child:  fn(root, cur: ref Node, text: string): (ref Node, ref Node);
	delete_node:   fn(root, cur: ref Node): (ref Node, ref Node);
	swap_sib:      fn(root, cur: ref Node, dir: int): (ref Node, ref Node);
	extend_right:  fn(root, cur: ref Node): (ref Node, ref Node);
	shrink_right:  fn(root, cur: ref Node): (ref Node, ref Node);
	set_atom_text: fn(cur: ref Node, text: string): ref Node;
};
