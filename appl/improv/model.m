Model: module
{
	PATH: con "/dis/improv/model.dis";

	# Value kinds
	VEMPTY: con 0;
	VNUM:   con 1;
	VSTR:   con 2;
	VNA:    con 3;
	VERR:   con 4;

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
		row2:      int;
		col2:      int;
	};

	CellOverride: adt {
		sidx:  int;
		r:     int;
		c:     int;
		raw:   string;
		vtype: string;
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
		pinned:    list of ref CellOverride;
	};

	UndoOp: adt {
		scen_idx:   int;
		was_ovd:    int;
		old_vtype:  string;
		sidx, r, c: int;
		old_raw, new_raw: string;
	};

	CmpRow: adt {
		is_hdr:   int;
		is_input: int;
		sidx:     int;
		r:        int;
		c:        int;
		is_pct:   int;
		label:    string;
		vals:     array of string;
		nums:     array of real;
		has_num:  array of int;
	};

	init: fn();

	# String & coordinate helpers
	tolower:        fn(s: string): string;
	trim:           fn(s: string): string;
	contains_str:   fn(hay, needle: string): int;
	colname:        fn(c: int): string;
	celladdr:       fn(r, c: int): string;
	parse_a1:       fn(s: string): (int, int, int);
	findsheet:      fn(b: ref Book, name: string): int;
	parse_odf_addr: fn(b: ref Book, defsheet: int, s: string): (int, int, int, int);
	parse_s9_addr:  fn(b: ref Book, s: string): (int, int, int, int);

	# Book & cell operations
	default_scenarios: fn(): array of ref Scenario;
	new_blank_book:    fn(dir: string): ref Book;
	add_new_sheet:     fn(b: ref Book): int;
	rename_sheet:      fn(b: ref Book, sidx: int, newname: string): int;
	getcell:           fn(b: ref Book, sidx, r, c: int): ref Cell;
	ensurecell:        fn(sh: ref Sheet, r, c: int): ref Cell;
	parse_numeric_str: fn(s: string): (int, real);
	commit_cell_raw:   fn(b: ref Book, sidx, r, c: int, text: string);
	find_name_for_cell: fn(b: ref Book, sidx, r, c: int): string;
	cell_label_for:    fn(b: ref Book, sidx, r, c: int): string;
	find_next_cell:    fn(b: ref Book, sidx: int, query: string): (int, int, int);

	# Formatting & glyph sanitization
	is_vera_glyph:    fn(c: int): int;
	clean_glyphs:     fn(s: string): string;
	format_int_commas: fn(n: big): string;
	format_cell:      fn(cell: ref Cell): string;
	format_plain:     fn(cell: ref Cell): string;
	format_raw:       fn(cell: ref Cell): string;
	cell_raw_text:    fn(b: ref Book, sidx, r, c: int): string;
	sheet_tsv:        fn(sh: ref Sheet): string;

	# Scenario dimension engine (Improv/Quantrix sparse overlays)
	find_override:       fn(ovs: list of ref CellOverride, sidx, r, c: int): ref CellOverride;
	is_overridden:       fn(b: ref Book, sidx, r, c: int): int;
	base_value_for_cell: fn(b: ref Book, sidx, r, c: int): string;
	set_scen_override:   fn(b: ref Book, scen_idx, sidx, r, c: int, raw: string);
	del_scen_override:   fn(b: ref Book, scen_idx, sidx, r, c: int): int;
	apply_scenario_raw:  fn(b: ref Book, target: int): int;
	add_scenario:        fn(b: ref Book, name: string, clone_cur: int): int;
	delete_scenario_raw: fn(b: ref Book, idx: int): int;
	find_scenario:       fn(b: ref Book, name: string): int;
	revert_cell_raw:     fn(b: ref Book, sidx, r, c: int): int;
	commit_cell_scen_raw: fn(b: ref Book, sidx, r, c: int, val: string);
	is_pinned:           fn(b: ref Book, sidx, r, c: int): int;
	toggle_pin:          fn(b: ref Book, sidx, r, c: int): int;
	format_delta:        fn(base_v, scen_v: real, is_pct: int): string;
	shift_formula:       fn(f: string, dr, dc, min_r, min_c: int): string;
	insert_row:          fn(b: ref Book, sidx, at_r: int);
	delete_row:          fn(b: ref Book, sidx, at_r: int);
	define_name:         fn(b: ref Book, name: string, sidx, r0, c0, r1, c1: int): int;
};
