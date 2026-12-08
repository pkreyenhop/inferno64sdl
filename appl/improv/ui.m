UI: module
{
	PATH: con "/dis/improv/ui.dis";

	TBAR_H: con 36;
	SBAR_H: con 36;
	FBAR_H: con 30;
	BAR_H:  con 102; # TBAR_H + SBAR_H + FBAR_H
	INSP_H: con 66;  # Improv/Quantrix bottom Formula & Override Inspector
	TAB_H:  con 28;
	HDR_H:  con 26;
	ROW_H:  con 26;
	ROWH_W: con 48;
	SB_W:   con 12;

	FileEnt: adt {
		name:   string;
		is_dir: int;
	};

	OvChip: adt {
		r:    Draw->Rect;
		sidx: int;
		row:  int;
		col:  int;
	};

	State: adt {
		# Selection, edit, find, tab-rename state
		sel_anc_r:    int;
		sel_anc_c:    int;
		editing:      int;
		editbuf:      string;
		edit_cur:     int;
		edit_sel_all: int;
		find_mode:    int;
		find_buf:     string;
		ren_mode:     int;
		ren_sheet:    int;
		ren_buf:      string;
		name_mode:    int;
		name_buf:     string;
		bar_notice:   string;
		dirty:        int;
		confirm_action: int; # 0=none, 1=new, 2=open, 3=import, 4=quit

		# Modal / dialog state
		dlg_mode:     int;  # 0=none, 1=open (.ss9/.s9), 2=save (.ss9), 3=export (.ods/.csv), 4=import (.ods/.csv), 5=scenarios
		dlg_buf:      string;
		dlg_dir:      string;
		dlg_ents:     array of ref FileEnt;
		dlg_scroll:   int;
		export_fmt:   int;  # 0=.ods, 1=.csv
		scen_action:  int;  # 0=browse, 1=new, 2=clone, 3=rename

		# Compare view state
		compare_mode: int;
		cmp_scroll:   int;
		cmp_delta:    int;
		cmp_col_off:  int;
		cmp_rows:     array of ref Model->CmpRow;

		# Hit-test rectangles updated by redraw()
		r_new, r_import, r_export, r_open, r_save, r_sync: Draw->Rect;
		r_sc_add, r_sc_cln, r_sc_mgr, r_cmp, r_addsheet: Draw->Rect;
		r_pin, r_cmp_delta, r_cmp_export: Draw->Rect;
		r_scen_pills: array of Draw->Rect;
		ov_chips:     array of ref OvChip;
		r_dlg_box, r_dlg_home, r_dlg_tmp, r_dlg_root, r_dlg_ok, r_dlg_cancel, r_dlg_list, r_dlg_ods, r_dlg_csv: Draw->Rect;
		r_m_new, r_m_clone, r_m_ren, r_m_del, r_m_cmp, r_m_close: Draw->Rect;
	};

	init:           fn(m: Model, io: SheetIO);
	new_state:      fn(): ref State;
	initcolors:     fn(d: ref Draw->Display);
	colwidth:       fn(sh: ref Model->Sheet, c: int): int;
	set_colwidth:   fn(sh: ref Model->Sheet, c, w: int);
	autofit_col:    fn(sh: ref Model->Sheet, c: int);
	sel_bounds:     fn(st: ref State, sh: ref Model->Sheet): (int, int, int, int);
	load_dlg_dir:   fn(st: ref State, dir: string);
	ensure_visible: fn(win: ref Wmclient->Window, sh: ref Model->Sheet);
	redraw:         fn(win: ref Wmclient->Window, b: ref Model->Book, cur_sheet: int, st: ref State);
	tab_hit:        fn(b: ref Model->Book, lx: int): int;
	bufsize:        fn(): (int, int);
};
