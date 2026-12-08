implement Improv;

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Image, Point, Rect: import draw;
include "math.m";
	math: Math;
include "keyboard.m";
include "tk.m";
include "wmclient.m";
	wmclient: Wmclient;
	Window: import wmclient;
include "styx.m";
include "styxservers.m";
	Styxserver, Navop: import Styxservers;
include "model.m";
	M: Model;
	Val, Cell, Sheet, NamedRange, CellOverride, Scenario, Book, UndoOp, CmpRow: import M;
	VEMPTY, VNUM, VSTR, VNA, VERR: import M;
include "formula.m";
	F: Formula;
include "io.m";
	IO: SheetIO;
include "styxfs.m";
	FS: StyxFS;
	FsReq, Sync9pMsg: import FS;
include "ui.m";
	U: UI;
	State, OvChip: import U;
	TBAR_H, SBAR_H, FBAR_H, BAR_H, INSP_H, TAB_H, HDR_H, ROW_H, ROWH_W, SB_W: import U;

Improv: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

DEFAULT_DIR:  con "/usr/inferno";
LAST_FILE:    con "/usr/inferno/.improv.last";
DEFAULT_MNT:  con "/mnt/improv";

undo_stk: list of ref UndoOp;
redo_stk: list of ref UndoOp;
syncc:    chan of ref Sync9pMsg;

# ---------------------------------------------------------------------------
# Path & Undo / Clipboard helpers
# ---------------------------------------------------------------------------

dir_of_path(p: string): string
{
	for(i := len p - 1; i > 0; i--)
		if(p[i] == '/') return p[0:i];
	return "/";
}

base_of_path(p: string): string
{
	for(i := len p - 1; i >= 0; i--)
		if(p[i] == '/') return p[i+1:];
	return p;
}

strip_ext(name: string): string
{
	ln := M->tolower(name);
	n := len ln;
	if(n >= 4 && (ln[n-4:] == ".ss9" || ln[n-4:] == ".ods" || ln[n-4:] == ".csv"))
		return name[0:n-4];
	if(n >= 3 && ln[n-3:] == ".s9")
		return name[0:n-3];
	return name;
}

default_native_path(cur: string): string
{
	if(cur == nil || cur == "") return DEFAULT_DIR + "/model.ss9";
	return dir_of_path(cur) + "/" + strip_ext(base_of_path(cur)) + ".ss9";
}

resolve_dlg_path(dir, name: string): string
{
	name = M->trim(name);
	if(len name == 0) return "";
	if(name[0] == '/') return name;
	if(dir == "/") return "/" + name;
	return dir + "/" + name;
}

read_last_file(): string
{
	fd := sys->open(LAST_FILE, Sys->OREAD);
	if(fd == nil) return "";
	buf := array[1024] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0) return "";
	p := M->trim(string buf[0:n]);
	if(len p == 0) return "";
	if(sys->open(p, Sys->OREAD) == nil) return "";
	return p;
}

remember_last_file(p: string)
{
	p = M->trim(p);
	if(len p == 0 || base_of_path(p) == "untitled.ss9")
		return;
	fd := sys->create(LAST_FILE, Sys->OWRITE, 8r664);
	if(fd != nil){
		b := array of byte (p + "\n");
		sys->write(fd, b, len b);
	}
}

commit_undo(b: ref Book, sidx, r, c: int, val: string, do_recalc: int, st: ref State)
{
	sc := b.cur_scen;
	was_ovd := M->is_overridden(b, sidx, r, c);
	cl := M->getcell(b, sidx, r, c);
	old_vt := "";
	if(cl != nil) old_vt = cl.vtype;
	old := M->cell_raw_text(b, sidx, r, c);
	F->commit_cell_scen(b, sidx, r, c, val, do_recalc);
	nw := M->cell_raw_text(b, sidx, r, c);
	now_ovd := M->is_overridden(b, sidx, r, c);
	if(old != nw || was_ovd != now_ovd){
		undo_stk = ref UndoOp(sc, was_ovd, old_vt, sidx, r, c, old, nw) :: undo_stk;
		redo_stk = nil;
		if(st != nil) st.dirty = 1;
	}
}

do_undo(b: ref Book, st: ref State): int
{
	if(undo_stk == nil) return -1;
	op := hd undo_stk;
	undo_stk = tl undo_stk;
	redo_stk = op :: redo_stk;
	if(op.scen_idx >= 0 && op.scen_idx < len b.scenarios && b.cur_scen != op.scen_idx)
		F->switch_scenario(b, op.scen_idx);
	if(op.scen_idx > 0 && !op.was_ovd && M->is_overridden(b, op.sidx, op.r, op.c)){
		F->revert_cell_to_base(b, op.sidx, op.r, op.c, 1);
	}else{
		F->commit_cell_scen(b, op.sidx, op.r, op.c, op.old_raw, 0);
		if(op.old_vtype == "percentage"){
			cl := M->getcell(b, op.sidx, op.r, op.c);
			if(cl != nil) cl.vtype = "percentage";
		}
		F->recalc(b);
	}
	if(op.sidx >= 0 && op.sidx < len b.sheets){
		b.sheets[op.sidx].cur_r = op.r;
		b.sheets[op.sidx].cur_c = op.c;
		st.sel_anc_r = op.r;
		st.sel_anc_c = op.c;
	}
	st.dirty = 1;
	if(st.compare_mode) st.cmp_rows = F->build_compare_matrix(b);
	st.bar_notice = "Undo " + M->celladdr(op.r, op.c);
	return op.sidx;
}

do_redo(b: ref Book, st: ref State): int
{
	if(redo_stk == nil) return -1;
	op := hd redo_stk;
	redo_stk = tl redo_stk;
	undo_stk = op :: undo_stk;
	if(op.scen_idx >= 0 && op.scen_idx < len b.scenarios && b.cur_scen != op.scen_idx)
		F->switch_scenario(b, op.scen_idx);
	F->commit_cell_scen(b, op.sidx, op.r, op.c, op.new_raw, 1);
	if(op.sidx >= 0 && op.sidx < len b.sheets){
		b.sheets[op.sidx].cur_r = op.r;
		b.sheets[op.sidx].cur_c = op.c;
		st.sel_anc_r = op.r;
		st.sel_anc_c = op.c;
	}
	st.dirty = 1;
	if(st.compare_mode) st.cmp_rows = F->build_compare_matrix(b);
	st.bar_notice = "Redo " + M->celladdr(op.r, op.c);
	return op.sidx;
}

quick_save(win: ref Window, b: ref Book, st: ref State): int
{
	if(IO->is_native_file(b.filename) && base_of_path(b.filename) != "untitled.ss9"){
		serr := IO->save_flat(b, b.filename);
		if(serr != nil){
			st.bar_notice = "Save error: " + serr;
			return 0;
		}
		st.dirty = 0;
		remember_last_file(b.filename);
		win.settitle("Improv - " + b.filename);
		st.bar_notice = "Saved " + b.filename;
		return 1;
	}
	st.dlg_mode = 2;
	st.bar_notice = "";
	dp := default_native_path(b.filename);
	st.dlg_buf = strip_ext(base_of_path(dp));
	U->load_dlg_dir(st, dir_of_path(dp));
	return 0;
}

copy_range_tsv(b: ref Book, cur_sheet: int, st: ref State): string
{
	sh := b.sheets[cur_sheet];
	(r0, c0, r1, c1) := U->sel_bounds(st, sh);
	out := "";
	for(r := r0; r <= r1; r++){
		if(r > r0) out += "\n";
		for(c := c0; c <= c1; c++){
			if(c > c0) out += "\t";
			cl := M->getcell(b, cur_sheet, r, c);
			if(cl != nil) out += M->format_plain(cl);
		}
	}
	return out;
}

paste_range_tsv(b: ref Book, cur_sheet: int, txt: string, st: ref State): int
{
	if(len txt == 0) return 0;
	sh := b.sheets[cur_sheet];
	r := sh.cur_r;
	c0 := sh.cur_c;
	n := len txt;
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
					commit_undo(b, cur_sheet, r, c, line[fstart:j], 0, st);
					count++;
					c++;
					fstart = j + 1;
				}
			}
			r++;
		}
	}
	if(count > 0) F->recalc(b);
	return count;
}

# ---------------------------------------------------------------------------
# Headless Self-Test (-t): Formulas, Scenarios, Flat .ss9, ODS & CSV Round-Trips
# ---------------------------------------------------------------------------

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
			s1 := ""; s2 := "";
			if(var1 != nil && c < len var1 && var1[c] != nil) s1 = var1[c].disp;
			if(var2 != nil && c < len var2 && var2[c] != nil) s2 = var2[c].disp;
			if(len s1 == 0 && len s2 == 0) continue;
			checked++;
			if(s1 != s2){
				bad++;
				if(bad <= 8)
					sys->print("RT MISMATCH [%s %s %s] orig=%q got=%q\n",
						label, sh1.name, M->celladdr(r, c), s1, s2);
			}
		}
	}
	return (checked, bad);
}

run_phase1_tests(): int
{
	tb := M->new_blank_book("/tmp");
	ok := 1;

	# 1. Input parsing: currency, +, date strings, bogus %, commas in %
	M->commit_cell_raw(tb, 0, 0, 0, "$120,000");
	M->commit_cell_raw(tb, 0, 1, 0, "NZ$500.50");
	M->commit_cell_raw(tb, 0, 2, 0, "+42");
	M->commit_cell_raw(tb, 0, 3, 0, "01.04.2027");
	M->commit_cell_raw(tb, 0, 4, 0, "100% equities");
	M->commit_cell_raw(tb, 0, 5, 0, "4.25%");
	M->commit_cell_raw(tb, 0, 6, 0, "0.0041667");
	F->recalc(tb);
	if(M->getcell(tb, 0, 0, 0).val.kind != VNUM || M->getcell(tb, 0, 0, 0).val.num != 120000.0){ sys->print("P1 FAIL: currency $120,000\n"); ok = 0; }
	if(M->getcell(tb, 0, 1, 0).val.kind != VNUM || M->getcell(tb, 0, 1, 0).val.num != 500.5){ sys->print("P1 FAIL: currency NZ$500.50\n"); ok = 0; }
	if(M->getcell(tb, 0, 2, 0).val.kind != VNUM || M->getcell(tb, 0, 2, 0).val.num != 42.0){ sys->print("P1 FAIL: +42\n"); ok = 0; }
	if(M->getcell(tb, 0, 3, 0).val.kind != VSTR){ sys->print("P1 FAIL: date 01.04.2027 parsed as num\n"); ok = 0; }
	if(M->getcell(tb, 0, 4, 0).val.kind != VSTR){ sys->print("P1 FAIL: '100%% equities' parsed as pct\n"); ok = 0; }
	if(M->getcell(tb, 0, 5, 0).disp != "4.25%"){ sys->print("P1 FAIL: 4.25%% disp=%q\n", M->getcell(tb, 0, 5, 0).disp); ok = 0; }
	if(M->getcell(tb, 0, 6, 0).disp != "0.0042" || M->format_plain(M->getcell(tb, 0, 6, 0)) == "0"){ sys->print("P1 FAIL: small rate disp=%q plain=%q\n", M->getcell(tb, 0, 6, 0).disp, M->format_plain(M->getcell(tb, 0, 6, 0))); ok = 0; }

	# 2. Error propagation & strict string arithmetic & NaN/Inf trapping
	M->commit_cell_raw(tb, 0, 0, 1, "=1/0");
	M->commit_cell_raw(tb, 0, 1, 1, "=SUM(B1:B1)");
	M->commit_cell_raw(tb, 0, 2, 1, "=AVERAGE(B1:B1)");
	M->commit_cell_raw(tb, 0, 3, 1, "=MAX(B1:B1)");
	M->commit_cell_raw(tb, 0, 4, 1, "=A5+10");
	M->commit_cell_raw(tb, 0, 5, 1, "=(-1)^0.5");
	M->commit_cell_raw(tb, 0, 6, 1, "=0^-1");
	F->recalc(tb);
	if(M->getcell(tb, 0, 1, 1).val.kind != VERR){ sys->print("P1 FAIL: SUM swallowed #DIV/0!\n"); ok = 0; }
	if(M->getcell(tb, 0, 2, 1).val.kind != VERR){ sys->print("P1 FAIL: AVERAGE swallowed #DIV/0!\n"); ok = 0; }
	if(M->getcell(tb, 0, 3, 1).val.kind != VERR){ sys->print("P1 FAIL: MAX swallowed #DIV/0!\n"); ok = 0; }
	if(M->getcell(tb, 0, 4, 1).val.kind != VERR || M->getcell(tb, 0, 4, 1).val.s != "#VALUE!"){ sys->print("P1 FAIL: str+num=%q\n", M->getcell(tb, 0, 4, 1).disp); ok = 0; }
	if(M->getcell(tb, 0, 5, 1).val.kind != VERR || M->getcell(tb, 0, 5, 1).val.s != "#NUM!"){ sys->print("P1 FAIL: (-1)^0.5=%q\n", M->getcell(tb, 0, 5, 1).disp); ok = 0; }
	if(M->getcell(tb, 0, 6, 1).val.kind != VERR || M->getcell(tb, 0, 6, 1).val.s != "#DIV/0!"){ sys->print("P1 FAIL: 0^-1=%q\n", M->getcell(tb, 0, 6, 1).disp); ok = 0; }

	# 3. MATCH with match_type 1, 0, -1
	M->commit_cell_raw(tb, 0, 0, 2, "10");
	M->commit_cell_raw(tb, 0, 1, 2, "20");
	M->commit_cell_raw(tb, 0, 2, 2, "30");
	M->commit_cell_raw(tb, 0, 3, 2, "=MATCH(25,C1:C3,1)");
	M->commit_cell_raw(tb, 0, 4, 2, "=MATCH(20,C1:C3,0)");
	M->commit_cell_raw(tb, 0, 5, 2, "30");
	M->commit_cell_raw(tb, 0, 6, 2, "20");
	M->commit_cell_raw(tb, 0, 7, 2, "10");
	M->commit_cell_raw(tb, 0, 8, 2, "=MATCH(25,C6:C8,-1)");
	F->recalc(tb);
	if(M->getcell(tb, 0, 3, 2).val.num != 2.0){ sys->print("P1 FAIL: MATCH(1)=%g\n", M->getcell(tb, 0, 3, 2).val.num); ok = 0; }
	if(M->getcell(tb, 0, 4, 2).val.num != 2.0){ sys->print("P1 FAIL: MATCH(0)=%g\n", M->getcell(tb, 0, 4, 2).val.num); ok = 0; }
	if(M->getcell(tb, 0, 8, 2).val.num != 1.0){ sys->print("P1 FAIL: MATCH(-1)=%g\n", M->getcell(tb, 0, 8, 2).val.num); ok = 0; }

	# 4. Cross-sheet Excel refs & sheet rename rewriting
	s2i := M->add_new_sheet(tb);
	M->commit_cell_raw(tb, s2i, 0, 0, "777");
	M->commit_cell_raw(tb, s2i, 1, 0, "23");
	M->commit_cell_raw(tb, 0, 0, 3, "=Sheet2!A1");
	M->commit_cell_raw(tb, 0, 1, 3, "=SUM(Sheet2!A1:A2)");
	F->recalc(tb);
	if(M->getcell(tb, 0, 0, 3).val.num != 777.0 || M->getcell(tb, 0, 1, 3).val.num != 800.0){
		sys->print("P1 FAIL: cross-sheet ref\n"); ok = 0;
	}
	M->rename_sheet(tb, s2i, "Cash Flow");
	F->recalc(tb);
	if(M->getcell(tb, 0, 0, 3).val.num != 777.0 || M->getcell(tb, 0, 1, 3).val.num != 800.0){
		sys->print("P1 FAIL: rename_sheet broke cross-sheet ref (%s)\n", M->getcell(tb, 0, 0, 3).formula); ok = 0;
	}

	# 5. pfml preservation across scenario override + revert, and scenario-scoped Undo
	M->commit_cell_raw(tb, 0, 0, 4, "=0.05");
	M->getcell(tb, 0, 0, 4).vtype = "percentage";
	F->recalc(tb);
	sc1 := M->add_scenario(tb, "TestScen", 0);
	F->switch_scenario(tb, sc1);
	st := U->new_state();
	undo_stk = nil; redo_stk = nil;
	commit_undo(tb, 0, 0, 4, "0.08", 1, st);
	# Switch back to Base, then Undo -> must revert TestScen without corrupting Base!
	F->switch_scenario(tb, 0);
	if(M->getcell(tb, 0, 0, 4).vtype != "percentage"){ sys->print("P1 FAIL: pfml lost percentage vtype\n"); ok = 0; }
	do_undo(tb, st);
	if(tb.cur_scen != sc1 || M->is_overridden(tb, 0, 0, 4)){ sys->print("P1 FAIL: scenario-scoped undo\n"); ok = 0; }
	F->switch_scenario(tb, 0);
	if(M->getcell(tb, 0, 0, 4).val.num != 0.05 || M->getcell(tb, 0, 0, 4).vtype != "percentage"){
		sys->print("P1 FAIL: Base corrupted after scenario undo\n"); ok = 0;
	}
	undo_stk = nil; redo_stk = nil;

	# 6. Multi-cell NamedRange
	tb.names = ref NamedRange("Totals", "0!C1:C3", 0, 0, 2, 2, 2) :: tb.names;
	M->commit_cell_raw(tb, 0, 2, 3, "=SUM(Totals)");
	F->recalc(tb);
	if(M->getcell(tb, 0, 2, 3).val.num != 60.0){ sys->print("P1 FAIL: multi-cell NamedRange=%g\n", M->getcell(tb, 0, 2, 3).val.num); ok = 0; }

	return ok;
}

run_phase2_tests(): int
{
	tb := M->new_blank_book("/tmp");
	ok := 1;

	# 1. IFERROR, SQRT, LN, EXP, LOG, INT, FLOOR, CEILING, MOD, COUNTA
	M->commit_cell_raw(tb, 0, 0, 0, "=IFERROR(1/0, 99)");
	M->commit_cell_raw(tb, 0, 1, 0, "=IFERROR(42, 99)");
	M->commit_cell_raw(tb, 0, 2, 0, "=SQRT(16)");
	M->commit_cell_raw(tb, 0, 3, 0, "=LN(EXP(2))");
	M->commit_cell_raw(tb, 0, 4, 0, "=LOG(1000)");
	M->commit_cell_raw(tb, 0, 5, 0, "=LOG(8, 2)");
	M->commit_cell_raw(tb, 0, 6, 0, "=FLOOR(17, 5)");
	M->commit_cell_raw(tb, 0, 7, 0, "=CEILING(17, 5)");
	M->commit_cell_raw(tb, 0, 8, 0, "=MOD(17, 5)");
	M->commit_cell_raw(tb, 0, 9, 0, "hello");
	M->commit_cell_raw(tb, 0, 10, 0, "=COUNTA(A1:A10)");
	F->recalc(tb);
	if(M->getcell(tb, 0, 0, 0).val.num != 99.0 || M->getcell(tb, 0, 1, 0).val.num != 42.0){ sys->print("P2 FAIL: IFERROR\n"); ok = 0; }
	if(M->getcell(tb, 0, 2, 0).val.num != 4.0){ sys->print("P2 FAIL: SQRT\n"); ok = 0; }
	if(math->fabs(M->getcell(tb, 0, 3, 0).val.num - 2.0) > 1e-6){ sys->print("P2 FAIL: LN/EXP\n"); ok = 0; }
	if(math->fabs(M->getcell(tb, 0, 4, 0).val.num - 3.0) > 1e-6 || math->fabs(M->getcell(tb, 0, 5, 0).val.num - 3.0) > 1e-6){ sys->print("P2 FAIL: LOG\n"); ok = 0; }
	if(M->getcell(tb, 0, 6, 0).val.num != 15.0 || M->getcell(tb, 0, 7, 0).val.num != 20.0 || M->getcell(tb, 0, 8, 0).val.num != 2.0){ sys->print("P2 FAIL: FLOOR/CEIL/MOD\n"); ok = 0; }
	if(M->getcell(tb, 0, 10, 0).val.num != 10.0){ sys->print("P2 FAIL: COUNTA\n"); ok = 0; }

	# 2. SUMIF, COUNTIF, VLOOKUP, HLOOKUP
	M->commit_cell_raw(tb, 0, 0, 1, "WLG");  M->commit_cell_raw(tb, 0, 0, 2, "850000");
	M->commit_cell_raw(tb, 0, 1, 1, "DUD");  M->commit_cell_raw(tb, 0, 1, 2, "620000");
	M->commit_cell_raw(tb, 0, 2, 1, "WLG");  M->commit_cell_raw(tb, 0, 2, 2, "150000");
	M->commit_cell_raw(tb, 0, 3, 1, "=SUMIF(B1:B3,\"WLG\",C1:C3)");
	M->commit_cell_raw(tb, 0, 4, 1, "=COUNTIF(C1:C3,\">500000\")");
	M->commit_cell_raw(tb, 0, 5, 1, "=VLOOKUP(\"DUD\",B1:C3,2,0)");
	M->commit_cell_raw(tb, 0, 6, 1, "=HLOOKUP(\"WLG\",B1:C3,2,0)");
	F->recalc(tb);
	if(M->getcell(tb, 0, 3, 1).val.num != 1000000.0){ sys->print("P2 FAIL: SUMIF=%g\n", M->getcell(tb, 0, 3, 1).val.num); ok = 0; }
	if(M->getcell(tb, 0, 4, 1).val.num != 2.0){ sys->print("P2 FAIL: COUNTIF=%g\n", M->getcell(tb, 0, 4, 1).val.num); ok = 0; }
	if(M->getcell(tb, 0, 5, 1).val.num != 620000.0){ sys->print("P2 FAIL: VLOOKUP=%g\n", M->getcell(tb, 0, 5, 1).val.num); ok = 0; }
	if(M->getcell(tb, 0, 6, 1).val.s != "DUD"){ sys->print("P2 FAIL: HLOOKUP=%q\n", M->getcell(tb, 0, 6, 1).val.s); ok = 0; }

	# 3. NPV, IRR, NPER, RATE
	M->commit_cell_raw(tb, 0, 0, 3, "-100");
	M->commit_cell_raw(tb, 0, 1, 3, "60");
	M->commit_cell_raw(tb, 0, 2, 3, "60");
	M->commit_cell_raw(tb, 0, 3, 3, "=NPV(0.1, D2:D3) + D1");
	M->commit_cell_raw(tb, 0, 4, 3, "=IRR(D1:D3)");
	M->commit_cell_raw(tb, 0, 5, 3, "=NPER(0.05/12, -536.8216, 100000)");
	M->commit_cell_raw(tb, 0, 6, 3, "=RATE(360, -536.8216, 100000) * 12");
	F->recalc(tb);
	if(math->fabs(M->getcell(tb, 0, 3, 3).val.num - 4.13223) > 0.01){ sys->print("P2 FAIL: NPV=%g\n", M->getcell(tb, 0, 3, 3).val.num); ok = 0; }
	if(math->fabs(M->getcell(tb, 0, 4, 3).val.num - 0.130662) > 0.001){ sys->print("P2 FAIL: IRR=%g\n", M->getcell(tb, 0, 4, 3).val.num); ok = 0; }
	if(math->fabs(M->getcell(tb, 0, 5, 3).val.num - 360.0) > 0.05){ sys->print("P2 FAIL: NPER=%g\n", M->getcell(tb, 0, 5, 3).val.num); ok = 0; }
	if(math->fabs(M->getcell(tb, 0, 6, 3).val.num - 0.05) > 0.0005){ sys->print("P2 FAIL: RATE=%g\n", M->getcell(tb, 0, 6, 3).val.num); ok = 0; }

	# 4. Pin Output + .ss9 persistence + Delta vs Base + Compare CSV export
	M->toggle_pin(tb, 0, 3, 1);
	sc1 := M->add_scenario(tb, "Higher WLG", 0);
	F->switch_scenario(tb, sc1);
	F->commit_cell_scen(tb, 0, 0, 2, "950000", 1);
	fp := "/tmp/improv_p2_pin.ss9";
	if(IO->save_flat(tb, fp) != nil) ok = 0;
	(fb, ferr) := IO->load_flat(fp);
	sys->remove(fp);
	if(ferr != nil || fb == nil || !M->is_pinned(fb, 0, 3, 1)){ sys->print("P2 FAIL: pin round-trip\n"); ok = 0; }
	rows := F->build_compare_matrix(fb);
	found_pin := 0;
	for(ri := 0; ri < len rows; ri++){
		if(!rows[ri].is_hdr && rows[ri].r == 3 && rows[ri].c == 1 && rows[ri].has_num[0] && rows[ri].has_num[1]){
			ds := M->format_delta(rows[ri].nums[0], rows[ri].nums[1], 0);
			if(ds == "+100,000 (+10.0%)") found_pin = 1;
		}
	}
	if(!found_pin){ sys->print("P2 FAIL: pinned KPI delta\n"); ok = 0; }
	cp := "/tmp/improv_p2_cmp.csv";
	if(IO->save_compare_csv(fb, cp) != nil){ sys->print("P2 FAIL: save_compare_csv\n"); ok = 0; }
	sys->remove(cp);

	# 5. Fill-Down / Fill-Right formula shifting, Insert/Delete Row, Define Name
	M->commit_cell_raw(tb, 0, 0, 5, "10");
	M->commit_cell_raw(tb, 0, 1, 5, "20");
	M->commit_cell_raw(tb, 0, 0, 6, "=F1*2");
	shf := M->shift_formula("=F1*2+$F$1", 1, 0, 0, 0);
	if(shf != "=F2*2+$F$1"){ sys->print("P2 FAIL: shift_formula=%q\n", shf); ok = 0; }
	M->commit_cell_raw(tb, 0, 1, 6, M->shift_formula("=F1*2", 1, 0, 0, 0));
	M->insert_row(tb, 0, 1);
	F->recalc(tb);
	# Old row 1 (F2=20, G2==F2*2) moved to row 2 (F3=20, G3==F3*2 -> 40)
	if(M->getcell(tb, 0, 2, 6).val.num != 40.0){ sys->print("P2 FAIL: insert_row shifted G3=%g\n", M->getcell(tb, 0, 2, 6).val.num); ok = 0; }
	M->delete_row(tb, 0, 1);
	F->recalc(tb);
	if(M->getcell(tb, 0, 1, 6).val.num != 40.0){ sys->print("P2 FAIL: delete_row shifted G2=%g\n", M->getcell(tb, 0, 1, 6).val.num); ok = 0; }
	M->define_name(tb, "MyKPI", 0, 1, 6, 1, 6);
	M->commit_cell_raw(tb, 0, 2, 6, "=MyKPI+5");
	F->recalc(tb);
	if(M->getcell(tb, 0, 2, 6).val.num != 45.0){ sys->print("P2 FAIL: define_name=%g\n", M->getcell(tb, 0, 2, 6).val.num); ok = 0; }

	return ok;
}

run_selftest(b: ref Book, is_blank: int)
{
	if(!run_phase1_tests()){
		sys->fprint(sys->fildes(2), "wm/improv: Phase 1 regression tests FAILED\n");
		raise "fail:phase1";
	}
	sys->print("Improv: Phase 1 regression tests passed (parsing, errors, NaN/Inf, MATCH, cross-sheet, rename, pfml, undo, ranges)\n");
	if(!run_phase2_tests()){
		sys->fprint(sys->fildes(2), "wm/improv: Phase 2 regression tests FAILED\n");
		raise "fail:phase2";
	}
	sys->print("Improv: Phase 2 regression tests passed (IFERROR, NPV/IRR/NPER/RATE, SUMIF/VLOOKUP, Pin KPI, Delta, Compare CSV)\n");
	if(is_blank){
		M->commit_cell_raw(b, 0, 0, 0, "10");
		M->commit_cell_raw(b, 0, 1, 0, "25");
		M->commit_cell_raw(b, 0, 2, 0, "15");
		M->commit_cell_raw(b, 0, 0, 1, "=SUM(A1:A3)");
		M->commit_cell_raw(b, 0, 1, 1, "=AVERAGE(A1:A3)");
		M->commit_cell_raw(b, 0, 2, 1, "=ROUND(PMT(0.05/12,360,100000),2)");
		F->recalc(b);
		ok := (M->getcell(b, 0, 0, 1).val.num == 50.0) &&
		      (math->fabs(M->getcell(b, 0, 1, 1).val.num - (50.0/3.0)) < 1e-6) &&
		      (math->fabs(M->getcell(b, 0, 2, 1).val.num - (-536.82)) < 0.02);

		# Multi-scenario dimension test
		s1 := M->add_scenario(b, "Sell WLG First", 0);
		s2 := M->add_scenario(b, "Sell Dunedin First", 0);
		s3 := M->add_scenario(b, "Invest +1 Yr", 0);
		F->switch_scenario(b, s1);
		F->commit_cell_scen(b, 0, 0, 0, "100", 1);
		if(M->getcell(b, 0, 0, 1).val.num != 140.0) ok = 0;
		F->switch_scenario(b, s2);
		if(M->getcell(b, 0, 0, 0).val.num != 10.0) ok = 0;
		F->commit_cell_scen(b, 0, 0, 0, "200", 1);
		if(M->getcell(b, 0, 0, 1).val.num != 240.0) ok = 0;
		F->switch_scenario(b, s3);
		F->commit_cell_scen(b, 0, 0, 0, "300", 1);
		# Shared formula edit while inside Scenario 3 propagates to all scenarios!
		F->commit_cell_scen(b, 0, 0, 1, "=SUM(A1:A3)+5", 1);
		if(M->getcell(b, 0, 0, 1).val.num != 345.0) ok = 0;
		F->switch_scenario(b, s1);
		if(M->getcell(b, 0, 0, 1).val.num != 145.0) ok = 0;
		F->switch_scenario(b, 0);
		if(M->getcell(b, 0, 0, 1).val.num != 55.0) ok = 0;

		# Flat .ss9 round-trip while viewing Scenario 1
		F->switch_scenario(b, s1);
		fp := "/tmp/improv_blank_rt.ss9";
		if(IO->save_flat(b, fp) != nil) ok = 0;
		(fb, ferr) := IO->load_flat(fp);
		sys->remove(fp);
		if(ferr != nil || fb == nil || len fb.scenarios != 4) ok = 0;
		else{
			if(M->getcell(fb, 0, 0, 1).val.num != 55.0) ok = 0;
			F->switch_scenario(fb, 1);
			if(M->getcell(fb, 0, 0, 1).val.num != 145.0) ok = 0;
			F->switch_scenario(fb, 2);
			if(M->getcell(fb, 0, 0, 1).val.num != 245.0) ok = 0;
			rows := F->build_compare_matrix(fb);
			if(rows == nil || len rows < 2) ok = 0;
		}
		if(!ok){
			sys->fprint(sys->fildes(2), "wm/improv: blank-book self-test FAILED\n");
			raise "fail:test";
		}
		sys->print("wm/improv: self-test passed (blank model + 4 scenarios + shared formulas + flat .ss9 + Compare matrix)\n");
		return;
	}

	# Verify all cached numeric formulas
	checked := 0;
	mismatches := 0;
	for(si := 0; si < len b.sheets; si++){
		sh := b.sheets[si];
		for(r := 0; r < sh.nrows && r < len sh.rows; r++){
			row := sh.rows[r];
			if(row == nil) continue;
			for(c := 0; c < len row; c++){
				cell := row[c];
				if(cell == nil || len cell.formula == 0) continue;
				if(cell.has_cached && (cell.vtype == "float" || cell.vtype == "percentage")){
					checked++;
					diff := math->fabs(cell.val.num - cell.cached_num);
					tol := 0.01 + math->fabs(cell.cached_num) * 1e-6;
					if(cell.val.kind != VNUM || diff > tol){
						mismatches++;
						if(mismatches <= 10)
							sys->print("MISMATCH [%s %s] got=%g expected=%g\n",
								sh.name, M->celladdr(r, c), cell.val.num, cell.cached_num);
					}
				}
			}
		}
	}
	sys->print("Improv: loaded %d sheets, verified %d numeric formulas: %d mismatches\n",
		len b.sheets, checked, mismatches);

	# Verify flat .ss9 round-trip with multi-scenario overlay on top of imported ODS
	s1 := M->add_scenario(b, "Sell WLG First", 0);
	s2 := M->add_scenario(b, "Stop Earning Now", 0);
	isi := M->findsheet(b, "Inputs and quick look outputs");
	if(isi >= 0){
		F->switch_scenario(b, s1);
		F->commit_cell_scen(b, isi, 14, 2, "95000", 1);
		F->switch_scenario(b, s2);
		F->commit_cell_scen(b, isi, 14, 2, "140000", 1);
		F->switch_scenario(b, 0);
	}
	fp := "/tmp/improv_ods_rt.ss9";
	if(IO->save_flat(b, fp) != nil) raise "fail:save_flat";
	(fb, ferr) := IO->load_flat(fp);
	sys->remove(fp);
	if(ferr != nil || fb == nil || len fb.sheets != len b.sheets || len fb.scenarios != len b.scenarios)
		raise "fail:load_flat";
	rt_chk := 0; rt_bad := 0;
	for(si = 0; si < len b.sheets; si++){
		(c, m) := compare_sheet_disp(b.sheets[si], fb.sheets[si], "SS9");
		rt_chk += c; rt_bad += m;
	}
	rows := F->build_compare_matrix(fb);
	sys->print("Improv: flat .ss9 round-trip verified %d cells (%d scenarios, %d compare rows): %d mismatches\n",
		rt_chk, len fb.scenarios, len rows, rt_bad);

	# Verify ODS export -> re-import round-trip
	odsp := "/tmp/improv_ods_rt.ods";
	if(IO->save_ods(b, odsp) != nil) raise "fail:save_ods";
	(ob, oerr) := IO->load_book(odsp);
	sys->remove(odsp);
	if(oerr != nil || ob == nil || len ob.sheets != len b.sheets) raise "fail:load_ods";
	ods_chk := 0; ods_bad := 0;
	for(si = 0; si < len b.sheets; si++){
		(c, m) := compare_sheet_disp(b.sheets[si], ob.sheets[si], "ODS");
		ods_chk += c; ods_bad += m;
	}
	sys->print("Improv: ODS round-trip verified %d cells across %d sheets: %d mismatches\n",
		ods_chk, len b.sheets, ods_bad);

	if(mismatches > 0 || rt_bad > 0 || ods_bad > 0)
		raise "fail:selftest";
}

# ---------------------------------------------------------------------------
# Modular GUI Event Handlers (keeps init() clean and compact)
# ---------------------------------------------------------------------------

pt_in(r: Rect, x, y: int): int
{
	return r.dx() > 0 && x >= r.min.x && x < r.max.x && y >= r.min.y && y < r.max.y;
}

confirm_file_dlg(win: ref Window, srv: ref Styxserver, b: ref Book, cur_sheet: int, st: ref State): (ref Book, int)
{
	p := resolve_dlg_path(st.dlg_dir, st.dlg_buf);
	if(len p == 0){ st.dlg_mode = 0; return (b, cur_sheet); }
	if(st.dlg_mode == 2){
		lp := M->tolower(p);
		if(len lp < 4 || (lp[len lp - 4:] != ".ss9" && (len lp < 3 || lp[len lp - 3:] != ".s9")))
			p += ".ss9";
		serr := IO->save_flat(b, p);
		if(serr != nil) st.bar_notice = "Save error: " + serr;
		else{ b.filename = p; st.dirty = 0; remember_last_file(p); win.settitle("Improv - " + p); st.bar_notice = "Saved " + p; }
	}else if(st.dlg_mode == 3){
		lp := M->tolower(p);
		as_csv := (st.export_fmt == 1);
		if(len lp >= 4 && lp[len lp - 4:] == ".csv") as_csv = 1;
		else if(len lp >= 4 && lp[len lp - 4:] == ".ods") as_csv = 0;
		if(as_csv){
			if(len lp < 4 || lp[len lp - 4:] != ".csv") p += ".csv";
			cerr := IO->save_csv(b, cur_sheet, p);
			if(cerr != nil) st.bar_notice = "Export error: " + cerr;
			else st.bar_notice = "Exported " + p;
		}else{
			if(len lp < 4 || lp[len lp - 4:] != ".ods") p += ".ods";
			oerr := IO->save_ods(b, p);
			if(oerr != nil) st.bar_notice = "Export error: " + oerr;
			else st.bar_notice = "Exported " + p;
		}
	}else if(st.dlg_mode == 1){
		if(!IO->is_native_file(p)){
			st.bar_notice = "Open supports .ss9/.s9 (use Import for .ods/.csv)";
		}else{
			(nb, lerr) := IO->load_flat(p);
			if(lerr != nil) st.bar_notice = "Open error: " + lerr;
			else{
				b = nb; cur_sheet = 0; st.sel_anc_r = 0; st.sel_anc_c = 0;
				st.compare_mode = 0; st.dirty = 0; st.confirm_action = 0;
				undo_stk = nil; redo_stk = nil;
				remember_last_file(p);
				win.settitle("Improv - " + p);
				st.bar_notice = "Opened " + p;
				FS->emit_event(srv, "load\n");
			}
		}
	}else if(st.dlg_mode == 4){
		if(!IO->is_import_file(p)){
			st.bar_notice = "Import supports .ods and .csv files";
		}else{
			(nb, lerr) := IO->load_book(p);
			if(lerr != nil) st.bar_notice = "Import error: " + lerr;
			else{
				b = nb;
				cur_sheet = M->findsheet(b, "Inputs and quick look outputs");
				if(cur_sheet < 0) cur_sheet = 0;
				st.sel_anc_r = 0; st.sel_anc_c = 0;
				st.compare_mode = 0; st.dirty = 0; st.confirm_action = 0;
				undo_stk = nil; redo_stk = nil;
				remember_last_file(p);
				win.settitle("Improv - " + p);
				st.bar_notice = "Imported " + p;
				FS->emit_event(srv, "load\n");
			}
		}
	}
	st.dlg_mode = 0;
	return (b, cur_sheet);
}

handle_top_click(win: ref Window, srv: ref Styxserver, b: ref Book, cur_sheet, lx, ly: int, st: ref State): (ref Book, int, int)
{
	sh := b.sheets[cur_sheet];
	if(ly < TBAR_H){
		if(st.editing){ commit_undo(b, cur_sheet, sh.cur_r, sh.cur_c, st.editbuf, 1, st); st.editing = 0; }
		st.confirm_action = 0;
		if(pt_in(st.r_sync, lx, ly)){
			st.bar_notice = "Syncing from /mnt/networth, /mnt/property & /mnt/spend...";
			if(syncc != nil) spawn FS->sync_9p_worker(0, syncc);
			return (b, cur_sheet, 1);
		}
		if(pt_in(st.r_new, lx, ly)){
			if(st.dirty){ st.confirm_action = 1; return (b, cur_sheet, 1); }
			st.dlg_mode = 0; st.find_mode = 0; st.ren_mode = 0; st.compare_mode = 0; st.dirty = 0;
			b = M->new_blank_book(DEFAULT_DIR); cur_sheet = 0;
			st.sel_anc_r = 0; st.sel_anc_c = 0; undo_stk = nil; redo_stk = nil;
			win.settitle("Improv - untitled.ss9");
			st.bar_notice = "New blank model";
			FS->emit_event(srv, "load\n");
			return (b, cur_sheet, 1);
		}
		if(pt_in(st.r_open, lx, ly)){
			if(st.dlg_mode == 1) st.dlg_mode = 0;
			else if(st.dirty){ st.confirm_action = 2; return (b, cur_sheet, 1); }
			else{
				st.dlg_mode = 1; st.bar_notice = "";
				dp := default_native_path(b.filename);
				st.dlg_buf = base_of_path(dp);
				U->load_dlg_dir(st, dir_of_path(dp));
			}
			return (b, cur_sheet, 1);
		}
		if(pt_in(st.r_save, lx, ly)){
			if(st.dlg_mode == 2) st.dlg_mode = 0;
			else{
				st.dlg_mode = 2; st.bar_notice = "";
				dp := default_native_path(b.filename);
				st.dlg_buf = strip_ext(base_of_path(dp));
				U->load_dlg_dir(st, dir_of_path(dp));
			}
			return (b, cur_sheet, 1);
		}
		if(pt_in(st.r_export, lx, ly)){
			if(st.dlg_mode == 3) st.dlg_mode = 0;
			else{
				st.dlg_mode = 3; st.bar_notice = "";
				dp := default_native_path(b.filename);
				st.dlg_buf = strip_ext(base_of_path(dp));
				U->load_dlg_dir(st, dir_of_path(dp));
			}
			return (b, cur_sheet, 1);
		}
		if(pt_in(st.r_import, lx, ly)){
			if(st.dlg_mode == 4) st.dlg_mode = 0;
			else if(st.dirty){ st.confirm_action = 3; return (b, cur_sheet, 1); }
			else{
				st.dlg_mode = 4; st.bar_notice = ""; st.dlg_buf = "";
				U->load_dlg_dir(st, dir_of_path(default_native_path(b.filename)));
			}
			return (b, cur_sheet, 1);
		}
		return (b, cur_sheet, 0);
	}

	# Row 2: Improv/Quantrix Dimension Tray & Scenario Strip
	if(ly < TBAR_H + SBAR_H){
		if(st.editing){ commit_undo(b, cur_sheet, sh.cur_r, sh.cur_c, st.editbuf, 1, st); st.editing = 0; }
		if(pt_in(st.r_cmp, lx, ly)){
			st.dlg_mode = 0;
			st.compare_mode = !st.compare_mode;
			st.cmp_scroll = 0;
			if(st.compare_mode) st.cmp_rows = F->build_compare_matrix(b);
			return (b, cur_sheet, 1);
		}
		if(pt_in(st.r_sc_mgr, lx, ly)){
			if(st.dlg_mode == 5){ st.dlg_mode = 0; st.scen_action = 0; }
			else{ st.dlg_mode = 5; st.scen_action = 0; st.dlg_buf = ""; }
			return (b, cur_sheet, 1);
		}
		if(pt_in(st.r_sc_add, lx, ly)){
			st.dlg_mode = 5; st.scen_action = 1; st.dlg_buf = "";
			return (b, cur_sheet, 1);
		}
		if(pt_in(st.r_sc_cln, lx, ly)){
			st.dlg_mode = 5; st.scen_action = 2; st.dlg_buf = "";
			return (b, cur_sheet, 1);
		}
		if(st.r_scen_pills != nil){
			for(k := 0; k < len st.r_scen_pills; k++){
				if(pt_in(st.r_scen_pills[k], lx, ly)){
					st.dlg_mode = 0;
					F->switch_scenario(b, k);
					st.bar_notice = "Scenario: " + b.scenarios[k].name;
					FS->emit_event(srv, "recalc\n");
					if(st.compare_mode) st.cmp_rows = F->build_compare_matrix(b);
					return (b, cur_sheet, 1);
				}
			}
		}
		return (b, cur_sheet, 0);
	}

	# Row 3: Formula Bar click (Pin KPI button or start editing)
	if(ly < BAR_H && !st.compare_mode && st.dlg_mode == 0){
		if(pt_in(st.r_pin, lx, ly)){
			on := M->toggle_pin(b, cur_sheet, sh.cur_r, sh.cur_c);
			st.dirty = 1;
			if(on) st.bar_notice = "Pinned " + M->celladdr(sh.cur_r, sh.cur_c) + " to Compare Matrix";
			else st.bar_notice = "Unpinned " + M->celladdr(sh.cur_r, sh.cur_c);
			return (b, cur_sheet, 1);
		}
		if(!st.editing){
			st.editing = 1; st.find_mode = 0; st.ren_mode = 0;
			cl := M->getcell(b, cur_sheet, sh.cur_r, sh.cur_c);
			if(cl != nil) st.editbuf = M->format_raw(cl);
			else st.editbuf = "";
			st.edit_cur = len st.editbuf;
			st.edit_sel_all = (len st.editbuf > 0);
			return (b, cur_sheet, 1);
		}
	}
	return (b, cur_sheet, 0);
}

handle_modal_click(win: ref Window, srv: ref Styxserver, b: ref Book, cur_sheet, lx, ly: int, st: ref State): (ref Book, int)
{
	if(!pt_in(st.r_dlg_box, lx, ly)){
		st.dlg_mode = 0;
		st.scen_action = 0;
		return (b, cur_sheet);
	}
	if(st.dlg_mode == 5){
		if(pt_in(st.r_m_close, lx, ly)){ st.dlg_mode = 0; st.scen_action = 0; }
		else if(pt_in(st.r_m_new, lx, ly)){ st.scen_action = 1; st.dlg_buf = ""; }
		else if(pt_in(st.r_m_clone, lx, ly)){ st.scen_action = 2; st.dlg_buf = ""; }
		else if(pt_in(st.r_m_ren, lx, ly)){
			if(b.cur_scen > 0){ st.scen_action = 3; st.dlg_buf = b.scenarios[b.cur_scen].name; }
			else st.bar_notice = "Cannot rename Base";
		}else if(pt_in(st.r_m_del, lx, ly)){
			if(b.cur_scen > 0){
				nm := b.scenarios[b.cur_scen].name;
				F->delete_scenario(b, b.cur_scen);
				st.dirty = 1;
				st.bar_notice = "Deleted scenario: " + nm;
				FS->emit_event(srv, "recalc\n");
				if(st.compare_mode) st.cmp_rows = F->build_compare_matrix(b);
			}else st.bar_notice = "Cannot delete Base";
		}else if(pt_in(st.r_m_cmp, lx, ly)){
			st.dlg_mode = 0; st.scen_action = 0;
			st.compare_mode = 1; st.cmp_scroll = 0;
			st.cmp_rows = F->build_compare_matrix(b);
		}else if(pt_in(st.r_dlg_list, lx, ly) && b.scenarios != nil){
			idx := (ly - st.r_dlg_list.min.y + st.dlg_scroll) / 30;
			if(idx >= 0 && idx < len b.scenarios){
				F->switch_scenario(b, idx);
				st.bar_notice = "Scenario: " + b.scenarios[idx].name;
				FS->emit_event(srv, "recalc\n");
				if(st.compare_mode) st.cmp_rows = F->build_compare_matrix(b);
			}
		}
		return (b, cur_sheet);
	}

	if(st.dlg_mode == 3 && pt_in(st.r_dlg_ods, lx, ly)){ st.export_fmt = 0; return (b, cur_sheet); }
	if(st.dlg_mode == 3 && pt_in(st.r_dlg_csv, lx, ly)){ st.export_fmt = 1; return (b, cur_sheet); }
	if(pt_in(st.r_dlg_cancel, lx, ly)){ st.dlg_mode = 0; return (b, cur_sheet); }
	if(pt_in(st.r_dlg_ok, lx, ly)) return confirm_file_dlg(win, srv, b, cur_sheet, st);
	if(pt_in(st.r_dlg_home, lx, ly)){ U->load_dlg_dir(st, DEFAULT_DIR); return (b, cur_sheet); }
	if(pt_in(st.r_dlg_tmp, lx, ly)){ U->load_dlg_dir(st, "/tmp"); return (b, cur_sheet); }
	if(pt_in(st.r_dlg_root, lx, ly)){ U->load_dlg_dir(st, "/"); return (b, cur_sheet); }

	if(pt_in(st.r_dlg_list, lx, ly) && st.dlg_ents != nil){
		idx := (ly - st.r_dlg_list.min.y + st.dlg_scroll) / 26;
		if(idx >= 0 && idx < len st.dlg_ents){
			fe := st.dlg_ents[idx];
			if(fe.name == ".."){ U->load_dlg_dir(st, dir_of_path(st.dlg_dir)); return (b, cur_sheet); }
			np := st.dlg_dir + "/" + fe.name;
			if(st.dlg_dir == "/") np = "/" + fe.name;
			if(fe.is_dir){ U->load_dlg_dir(st, np); return (b, cur_sheet); }
			if(st.dlg_mode == 2 || st.dlg_mode == 3){
				st.dlg_buf = strip_ext(fe.name);
				if(st.dlg_mode == 3){
					if(IO->is_csv_file(fe.name)) st.export_fmt = 1;
					else st.export_fmt = 0;
				}
				return (b, cur_sheet);
			}
			st.dlg_buf = np;
			return confirm_file_dlg(win, srv, b, cur_sheet, st);
		}
	}
	return (b, cur_sheet);
}

# ---------------------------------------------------------------------------
# Entry Point
# ---------------------------------------------------------------------------

init(ctxt: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	math = load Math Math->PATH;
	wmclient = load Wmclient Wmclient->PATH;

	M = load Model Model->PATH;
	F = load Formula Formula->PATH;
	IO = load SheetIO SheetIO->PATH;
	FS = load StyxFS StyxFS->PATH;
	U = load UI UI->PATH;
	if(M == nil || F == nil || IO == nil || FS == nil || U == nil){
		sys->fprint(sys->fildes(2), "wm/improv: failed to load modules from /dis/improv/: %r\n");
		raise "fail:load";
	}
	M->init();
	F->init(M);
	IO->init(M, F);
	FS->init(M, F, IO);
	U->init(M, IO);

	testmode := 0;
	servemode := 0;
	mountpt := DEFAULT_MNT;
	path := "";
	explicit := 0;

	args := tl argv;
	while(args != nil){
		a := hd args;
		args = tl args;
		if(a == "-t") testmode = 1;
		else if(a == "-s") servemode = 1;
		else if(a == "-m" && args != nil){ mountpt = hd args; args = tl args; }
		else{ path = a; explicit = 1; }
	}

	if(!explicit)
		path = read_last_file();

	book: ref Book;
	err: string;
	is_blank := 0;
	if(path != "")
		(book, err) = IO->load_book(path);
	if(book == nil){
		if(explicit){
			if(err == nil) err = "cannot open " + path;
			sys->fprint(sys->fildes(2), "wm/improv: %s\n", err);
			raise "fail:load";
		}
		book = M->new_blank_book(DEFAULT_DIR);
		is_blank = 1;
	}else if(explicit && !testmode){
		remember_last_file(path);
	}
	F->recalc(book);

	if(testmode){
		run_selftest(book, is_blank);
		return;
	}

	sys->pctl(Sys->NEWPGRP | Sys->FORKNS | Sys->FORKFD, nil);

	cur_sheet := M->findsheet(book, "Inputs and quick look outputs");
	if(cur_sheet < 0) cur_sheet = 0;

	(srv, navc, reqc) := FS->start(mountpt);
	if(navc == nil) navc = chan of ref Navop;
	if(reqc == nil) reqc = chan of ref FsReq;

	if(servemode){
		if(srv == nil){
			sys->fprint(sys->fildes(2), "wm/improv: failed to mount %s\n", mountpt);
			raise "fail:mount";
		}
		for(;;) alt{
		op := <-navc => FS->handle_navop(book, op);
		req := <-reqc => (book, cur_sheet, nil) = FS->handle_fsreq(srv, book, cur_sheet, req);
		}
	}

	wmclient->init();
	if(ctxt == nil) ctxt = wmclient->makedrawcontext();
	if(ctxt == nil){
		sys->fprint(sys->fildes(2), "wm/improv: cannot make draw context: %r\n");
		raise "fail:no context";
	}

	win := wmclient->window(ctxt, "Improv - " + book.filename, Wmclient->Appl);
	U->initcolors(win.display);
	win.reshape(Rect((0, 0), (1180, 760)));
	win.onscreen("place");
	win.startinput("kbd" :: "ptr" :: nil);

	st := U->new_state();
	if(is_blank) st.bar_notice = "New blank model — Import .ods or click + New scenario";

	lastb := 0;
	drag_mode := 0; # 0=none, 1=vscroll, 2=hscroll, 3=colresize, 4=range
	resize_col := -1;
	resize_start_x := 0;
	resize_orig_w := 0;
	last_div_ms := 0;
	last_div_col := -1;
	last_tab_ms := 0;
	last_tab_idx := -1;

	syncc = chan of ref Sync9pMsg;
	spawn FS->sync_9p_worker(600, syncc);

	U->redraw(win, book, cur_sheet, st);

	for(;;) alt{
	smsg := <-syncc =>
		(chgd, msg) := FS->apply_9p_sync(book, srv, smsg);
		if(msg != "") st.bar_notice = msg;
		if(chgd){
			if(st.compare_mode) st.cmp_rows = F->build_compare_matrix(book);
			U->redraw(win, book, cur_sheet, st);
		}else if(msg != ""){
			U->redraw(win, book, cur_sheet, st);
		}

	op := <-navc =>
		FS->handle_navop(book, op);

	req := <-reqc =>
		dirty := 0;
		oldfn := book.filename;
		(book, cur_sheet, dirty) = FS->handle_fsreq(srv, book, cur_sheet, req);
		if(dirty){
			st.dirty = 1;
			if(book.filename != oldfn){ st.dirty = 0; remember_last_file(book.filename); win.settitle("Improv - " + book.filename); }
			if(st.compare_mode) st.cmp_rows = F->build_compare_matrix(book);
			U->redraw(win, book, cur_sheet, st);
		}

	ctl := <-win.ctl or
	ctl = <-win.ctxt.ctl =>
		if(ctl == "exit"){
			if(st.dirty && st.confirm_action != 4){
				st.confirm_action = 4;
				U->redraw(win, book, cur_sheet, st);
				continue;
			}
			FS->shutdown(mountpt);
			win.wmctl("exit");
			exit;
		}
		oldimg := win.image;
		win.wmctl(ctl);
		(bw, bh) := U->bufsize();
		if(win.image != nil && (win.image != oldimg || win.image.r.dx() != bw || win.image.r.dy() != bh))
			U->redraw(win, book, cur_sheet, st);

	p := <-win.ctxt.ptr =>
		if(!win.pointer(*p) && win.image != nil){
			r := win.image.r;
			sh := book.sheets[cur_sheet];
			mx := p.xy.x;
			my := p.xy.y;
			lx := mx - r.min.x;
			ly := my - r.min.y;
			grid_y0 := r.min.y + BAR_H;
			insp_y0 := r.max.y - TAB_H - INSP_H;
			grid_y1 := insp_y0 - SB_W;
			grid_x1 := r.max.x - SB_W;
			tab_y0  := r.max.y - TAB_H;

			# Mouse wheel
			if(((p.buttons & 8) && !(lastb & 8)) || ((p.buttons & 16) && !(lastb & 16))){
				delta := 0;
				if(p.buttons & 8) delta -= 3;
				if(p.buttons & 16) delta += 3;
				lastb = p.buttons;
			DrainW:
				for(;;) alt{
				p2 := <-win.ctxt.ptr =>
					if((p2.buttons & 8) && !(lastb & 8)) delta -= 3;
					else if((p2.buttons & 16) && !(lastb & 16)) delta += 3;
					lastb = p2.buttons;
				* => break DrainW;
				}
				if(st.dlg_mode != 0 && pt_in(st.r_dlg_box, lx, ly)){
					st.dlg_scroll += delta * 18;
					if(st.dlg_scroll < 0) st.dlg_scroll = 0;
				}else if(st.compare_mode){
					st.cmp_scroll += delta * 18;
					if(st.cmp_scroll < 0) st.cmp_scroll = 0;
				}else{
					sh.top_r += delta;
					if(sh.top_r < 0) sh.top_r = 0;
					if(sh.top_r >= sh.nrows) sh.top_r = sh.nrows - 1;
				}
				U->redraw(win, book, cur_sheet, st);
			}else if(p.buttons & 1){
				if(!(lastb & 1)){
					drag_mode = 0;
					if(st.dlg_mode == 0 && !st.compare_mode){
						if(my >= grid_y0 && my < grid_y1 && mx >= grid_x1)
							drag_mode = 1;
						else if(my >= grid_y1 && my < insp_y0 && mx < grid_x1)
							drag_mode = 2;
						else if(my >= grid_y0 && my < grid_y0 + HDR_H && mx >= r.min.x + ROWH_W && mx < grid_x1){
							x := r.min.x + ROWH_W;
							for(c := sh.left_c; c < sh.ncols + 5 && x < grid_x1; c++){
								cw := U->colwidth(sh, c);
								if(mx >= x + cw - 5 && mx <= x + cw + 5){
									now := sys->millisec();
									if(last_div_col == c && now - last_div_ms < 400){
										U->autofit_col(sh, c);
										last_div_col = -1;
										U->redraw(win, book, cur_sheet, st);
									}else{
										drag_mode = 3; resize_col = c;
										resize_start_x = mx; resize_orig_w = cw;
										last_div_col = c; last_div_ms = now;
									}
									break;
								}
								x += cw;
							}
						}else if(my >= grid_y0 + HDR_H && my < grid_y1 && mx >= r.min.x + ROWH_W && mx < grid_x1){
							if(st.editing){ commit_undo(book, cur_sheet, sh.cur_r, sh.cur_c, st.editbuf, 1, st); st.editing = 0; }
							st.find_mode = 0; st.ren_mode = 0;
							nr := sh.top_r + (my - (grid_y0 + HDR_H)) / ROW_H;
							x := r.min.x + ROWH_W;
							nc := sh.left_c;
							while(nc < sh.ncols + 5){
								cw := U->colwidth(sh, nc);
								if(mx < x + cw) break;
								x += cw; nc++;
							}
							if(nr >= 0) sh.cur_r = nr;
							if(nc >= 0) sh.cur_c = nc;
							st.sel_anc_r = sh.cur_r; st.sel_anc_c = sh.cur_c;
							drag_mode = 4;
							U->redraw(win, book, cur_sheet, st);
						}
					}
				}
				released := 0;
			DrainD:
				for(;;) alt{
				p2 := <-win.ctxt.ptr =>
					if(p2.buttons & 1){ mx = p2.xy.x; my = p2.xy.y; p = p2; }
					else{ released = 1; lastb = p2.buttons; break DrainD; }
				* => break DrainD;
				}
				lx = mx - r.min.x;
				ly = my - r.min.y;
				if(drag_mode == 1){
					frac := (my - grid_y0) * sh.nrows / (grid_y1 - grid_y0);
					if(frac < 0) frac = 0;
					if(frac >= sh.nrows) frac = sh.nrows - 1;
					if(frac != sh.top_r){ sh.top_r = frac; U->redraw(win, book, cur_sheet, st); }
				}else if(drag_mode == 2){
					frac := (mx - r.min.x) * sh.ncols / (grid_x1 - r.min.x);
					if(frac < 0) frac = 0;
					if(frac >= sh.ncols) frac = sh.ncols - 1;
					if(frac != sh.left_c){ sh.left_c = frac; U->redraw(win, book, cur_sheet, st); }
				}else if(drag_mode == 3 && resize_col >= 0){
					U->set_colwidth(sh, resize_col, resize_orig_w + (mx - resize_start_x));
					U->redraw(win, book, cur_sheet, st);
				}else if(drag_mode == 4){
					nr := sh.top_r + (my - (grid_y0 + HDR_H)) / ROW_H;
					if(nr < 0) nr = 0;
					x := r.min.x + ROWH_W;
					nc := sh.left_c;
					while(nc < sh.ncols + 5){
						cw := U->colwidth(sh, nc);
						if(mx < x + cw) break;
						x += cw; nc++;
					}
					if(nc < 0) nc = 0;
					if(nr != sh.cur_r || nc != sh.cur_c){
						sh.cur_r = nr; sh.cur_c = nc;
						U->redraw(win, book, cur_sheet, st);
					}
				}else if(!(lastb & 1)){
					hit := 0;
					if(ly < BAR_H){
						(book, cur_sheet, hit) = handle_top_click(win, srv, book, cur_sheet, lx, ly, st);
					}else if(st.dlg_mode != 0){
						(book, cur_sheet) = handle_modal_click(win, srv, book, cur_sheet, lx, ly, st);
						hit = 1;
					}else if(st.compare_mode && ly >= BAR_H && ly < BAR_H + 32 && book.scenarios != nil){
						if(pt_in(st.r_cmp_delta, lx, ly)){
							st.cmp_delta = !st.cmp_delta;
							hit = 1;
						}else if(pt_in(st.r_cmp_export, lx, ly)){
							cp := dir_of_path(default_native_path(book.filename)) + "/" + strip_ext(base_of_path(default_native_path(book.filename))) + "_compare.csv";
							cerr := IO->save_compare_csv(book, cp);
							if(cerr != nil) st.bar_notice = "Compare CSV error: " + cerr;
							else st.bar_notice = "Exported " + cp;
							hit = 1;
						}else{
							nsc := len book.scenarios;
							lbl_w := 340;
							if(lbl_w > r.dx() / 2) lbl_w = r.dx() / 2;
							vis_nsc := nsc - st.cmp_col_off;
							if(vis_nsc < 1) vis_nsc = 1;
							col_w := (r.dx() - lbl_w - 16) / vis_nsc;
							if(col_w < 130) col_w = 130;
							if(col_w > 240) col_w = 240;
							if(lx >= lbl_w){
								slot := (lx - lbl_w) / col_w;
								k := 0;
								if(slot > 0) k = st.cmp_col_off + slot;
								if(k >= 0 && k < nsc){
									F->switch_scenario(book, k);
									st.compare_mode = 0;
									st.bar_notice = "Scenario: " + book.scenarios[k].name;
									FS->emit_event(srv, "recalc\n");
									hit = 1;
								}
							}
						}
					}else if(st.compare_mode && ly >= BAR_H + 32 && my < tab_y0 && st.cmp_rows != nil){
						ri := (ly - (BAR_H + 32) + st.cmp_scroll) / 28;
						if(ri >= 0 && ri < len st.cmp_rows){
							cr := st.cmp_rows[ri];
							if(!cr.is_hdr && cr.sidx >= 0 && cr.sidx < len book.sheets){
								cur_sheet = cr.sidx;
								book.sheets[cur_sheet].cur_r = cr.r;
								book.sheets[cur_sheet].cur_c = cr.c;
								st.sel_anc_r = cr.r; st.sel_anc_c = cr.c;
								st.compare_mode = 0;
								U->ensure_visible(win, book.sheets[cur_sheet]);
								hit = 1;
							}
						}
					}else if(!st.compare_mode && my >= insp_y0 && my < tab_y0 && st.ov_chips != nil){
						# Click an override chip in the Formula/Override Inspector to jump to that cell!
						for(i := 0; i < len st.ov_chips; i++){
							chp := st.ov_chips[i];
							if(pt_in(chp.r, lx, ly)){
								cur_sheet = chp.sidx;
								book.sheets[cur_sheet].cur_r = chp.row;
								book.sheets[cur_sheet].cur_c = chp.col;
								st.sel_anc_r = chp.row; st.sel_anc_c = chp.col;
								U->ensure_visible(win, book.sheets[cur_sheet]);
								hit = 1;
								break;
							}
						}
					}else if(!st.compare_mode && my >= tab_y0){
						if(pt_in(st.r_addsheet, lx, ly)){
							if(st.editing){ commit_undo(book, cur_sheet, sh.cur_r, sh.cur_c, st.editbuf, 1, st); st.editing = 0; }
							cur_sheet = M->add_new_sheet(book);
							st.sel_anc_r = 0; st.sel_anc_c = 0;
							st.dirty = 1;
							st.bar_notice = "Added " + book.sheets[cur_sheet].name;
							hit = 1;
						}else{
							si := U->tab_hit(book, lx);
							if(si >= 0){
								if(st.editing){ commit_undo(book, cur_sheet, sh.cur_r, sh.cur_c, st.editbuf, 1, st); st.editing = 0; }
								now := sys->millisec();
								if(last_tab_idx == si && now - last_tab_ms < 400){
									st.ren_mode = 1; st.ren_sheet = si; st.ren_buf = book.sheets[si].name;
									last_tab_idx = -1;
								}else{
									last_tab_idx = si; last_tab_ms = now;
								}
								cur_sheet = si;
								st.sel_anc_r = book.sheets[si].cur_r; st.sel_anc_c = book.sheets[si].cur_c;
								hit = 1;
							}
						}
					}
					if(hit) U->redraw(win, book, cur_sheet, st);
				}
				if(released){ drag_mode = 0; resize_col = -1; }
				else lastb = p.buttons;
			}else{
				drag_mode = 0; resize_col = -1; lastb = p.buttons;
			}
		}

	c := <-win.ctxt.kbd =>
		sh := book.sheets[cur_sheet];
		if(st.confirm_action != 0){
			act := st.confirm_action;
			st.confirm_action = 0;
			case c {
			'y' or 'Y' =>
				if(act == 1){
					st.dlg_mode = 0; st.find_mode = 0; st.ren_mode = 0; st.compare_mode = 0; st.dirty = 0;
					book = M->new_blank_book(DEFAULT_DIR); cur_sheet = 0;
					st.sel_anc_r = 0; st.sel_anc_c = 0; undo_stk = nil; redo_stk = nil;
					win.settitle("Improv - untitled.ss9");
					st.bar_notice = "New blank model";
					FS->emit_event(srv, "load\n");
				}else if(act == 2){
					st.dlg_mode = 1; st.bar_notice = "";
					dp := default_native_path(book.filename);
					st.dlg_buf = base_of_path(dp);
					U->load_dlg_dir(st, dir_of_path(dp));
				}else if(act == 3){
					st.dlg_mode = 4; st.bar_notice = ""; st.dlg_buf = "";
					U->load_dlg_dir(st, dir_of_path(default_native_path(book.filename)));
				}else if(act == 4){
					FS->shutdown(mountpt);
					win.wmctl("exit");
					exit;
				}
			's' or 'S' =>
				quick_save(win, book, st);
			* =>
				st.bar_notice = "Cancelled";
			}
			U->redraw(win, book, cur_sheet, st);
		}else if(st.dlg_mode == 5){
			case c {
			'\n' or '\r' =>
				if(st.scen_action == 1 || st.scen_action == 2){
					ns := M->add_scenario(book, st.dlg_buf, st.scen_action == 2);
					F->switch_scenario(book, ns);
					st.dirty = 1;
					st.bar_notice = "Created scenario: " + book.scenarios[ns].name;
					FS->emit_event(srv, "recalc\n");
					if(st.compare_mode) st.cmp_rows = F->build_compare_matrix(book);
					st.scen_action = 0; st.dlg_buf = "";
				}else if(st.scen_action == 3){
					nn := M->trim(st.dlg_buf);
					if(len nn > 0 && book.cur_scen > 0 && book.cur_scen < len book.scenarios){
						book.scenarios[book.cur_scen].name = nn;
						st.dirty = 1;
						st.bar_notice = "Renamed scenario to: " + nn;
						if(st.compare_mode) st.cmp_rows = F->build_compare_matrix(book);
					}
					st.scen_action = 0; st.dlg_buf = "";
				}else st.dlg_mode = 0;
			Keyboard->Esc =>
				if(st.scen_action != 0){ st.scen_action = 0; st.dlg_buf = ""; }
				else st.dlg_mode = 0;
			'\b' or 127 =>
				if(st.scen_action != 0 && len st.dlg_buf > 0)
					st.dlg_buf = st.dlg_buf[0:len st.dlg_buf - 1];
			21 =>
				if(st.scen_action != 0) st.dlg_buf = "";
			* =>
				if(st.scen_action != 0 && c >= 32 && c < 127)
					st.dlg_buf[len st.dlg_buf] = c;
			}
			U->redraw(win, book, cur_sheet, st);
		}else if(st.dlg_mode != 0){
			case c {
			'\n' or '\r' => (book, cur_sheet) = confirm_file_dlg(win, srv, book, cur_sheet, st);
			Keyboard->Esc => st.dlg_mode = 0;
			'\b' or 127 => if(len st.dlg_buf > 0) st.dlg_buf = st.dlg_buf[0:len st.dlg_buf - 1];
			21 => st.dlg_buf = "";
			Keyboard->APP | 'v' =>
				sn := M->trim(wmclient->snarfget());
				if(len sn > 0) st.dlg_buf += sn;
			* => if(c >= 32 && c < 127) st.dlg_buf[len st.dlg_buf] = c;
			}
			U->redraw(win, book, cur_sheet, st);
		}else if(st.find_mode){
			case c {
			'\n' or '\r' =>
				(ok, fr, fc) := M->find_next_cell(book, cur_sheet, st.find_buf);
				if(ok){
					sh.cur_r = fr; sh.cur_c = fc; st.sel_anc_r = fr; st.sel_anc_c = fc;
					U->ensure_visible(win, sh);
					st.bar_notice = "Found at " + M->celladdr(fr, fc);
				}else st.bar_notice = "Not found: " + st.find_buf;
			Keyboard->Esc => st.find_mode = 0;
			'\b' or 127 => if(len st.find_buf > 0) st.find_buf = st.find_buf[0:len st.find_buf - 1];
			21 => st.find_buf = "";
			* => if(c >= 32 && c < 127) st.find_buf[len st.find_buf] = c;
			}
			U->redraw(win, book, cur_sheet, st);
		}else if(st.ren_mode){
			case c {
			'\n' or '\r' =>
				nn := M->trim(st.ren_buf);
				if(len nn > 0 && st.ren_sheet >= 0 && st.ren_sheet < len book.sheets){
					M->rename_sheet(book, st.ren_sheet, nn);
					F->recalc(book);
					st.dirty = 1;
					st.bar_notice = "Renamed sheet to " + nn;
					FS->emit_event(srv, "recalc\n");
				}
				st.ren_mode = 0;
			Keyboard->Esc => st.ren_mode = 0;
			'\b' or 127 => if(len st.ren_buf > 0) st.ren_buf = st.ren_buf[0:len st.ren_buf - 1];
			21 => st.ren_buf = "";
			* => if(c >= 32 && c < 127) st.ren_buf[len st.ren_buf] = c;
			}
			U->redraw(win, book, cur_sheet, st);
		}else if(st.name_mode){
			case c {
			'\n' or '\r' =>
				(r0, c0, r1, c1) := U->sel_bounds(st, sh);
				M->define_name(book, st.name_buf, cur_sheet, r0, c0, r1, c1);
				st.dirty = 1;
				if(len M->trim(st.name_buf) > 0)
					st.bar_notice = "Defined name: " + M->trim(st.name_buf);
				else
					st.bar_notice = "Removed name for " + M->celladdr(r0, c0);
				st.name_mode = 0;
			Keyboard->Esc => st.name_mode = 0;
			'\b' or 127 => if(len st.name_buf > 0) st.name_buf = st.name_buf[0:len st.name_buf - 1];
			21 => st.name_buf = "";
			* => if(c >= 32 && c < 127) st.name_buf[len st.name_buf] = c;
			}
			U->redraw(win, book, cur_sheet, st);
		}else if(st.editing){
			if(st.edit_cur < 0) st.edit_cur = 0;
			if(st.edit_cur > len st.editbuf) st.edit_cur = len st.editbuf;
			case c {
			'\n' or '\r' =>
				commit_undo(book, cur_sheet, sh.cur_r, sh.cur_c, st.editbuf, 1, st);
				FS->emit_event(srv, "recalc\n");
				st.editing = 0;
				st.edit_sel_all = 0;
				sh.cur_r++;
				st.sel_anc_r = sh.cur_r; st.sel_anc_c = sh.cur_c;
				U->ensure_visible(win, sh);
			Keyboard->Esc =>
				st.editing = 0;
				st.edit_sel_all = 0;
			1 =>
				st.edit_sel_all = (len st.editbuf > 0);
			21 =>
				st.editbuf = "";
				st.edit_cur = 0;
				st.edit_sel_all = 0;
			Keyboard->Left =>
				if(st.edit_sel_all){ st.edit_sel_all = 0; st.edit_cur = 0; }
				else if(st.edit_cur > 0) st.edit_cur--;
			Keyboard->Right =>
				if(st.edit_sel_all){ st.edit_sel_all = 0; st.edit_cur = len st.editbuf; }
				else if(st.edit_cur < len st.editbuf) st.edit_cur++;
			Keyboard->Home =>
				st.edit_sel_all = 0;
				st.edit_cur = 0;
			Keyboard->End =>
				st.edit_sel_all = 0;
				st.edit_cur = len st.editbuf;
			'\b' =>
				if(st.edit_sel_all){
					st.editbuf = "";
					st.edit_cur = 0;
					st.edit_sel_all = 0;
				}else if(st.edit_cur > 0){
					st.editbuf = st.editbuf[0:st.edit_cur - 1] + st.editbuf[st.edit_cur:];
					st.edit_cur--;
				}
			Keyboard->Del =>
				if(st.edit_sel_all){
					st.editbuf = "";
					st.edit_cur = 0;
					st.edit_sel_all = 0;
				}else if(st.edit_cur < len st.editbuf){
					st.editbuf = st.editbuf[0:st.edit_cur] + st.editbuf[st.edit_cur + 1:];
				}
			Keyboard->APP | 'c' => wmclient->snarfput(st.editbuf);
			Keyboard->APP | 'v' =>
				sn := M->trim(wmclient->snarfget());
				if(len sn > 0){
					if(st.edit_sel_all){
						st.editbuf = sn;
						st.edit_cur = len sn;
						st.edit_sel_all = 0;
					}else{
						st.editbuf = st.editbuf[0:st.edit_cur] + sn + st.editbuf[st.edit_cur:];
						st.edit_cur += len sn;
					}
				}
			* =>
				if(c >= 32 && c < 127){
					ch := ""; ch[0] = c;
					if(st.edit_sel_all){
						st.editbuf = ch;
						st.edit_cur = 1;
						st.edit_sel_all = 0;
					}else{
						st.editbuf = st.editbuf[0:st.edit_cur] + ch + st.editbuf[st.edit_cur:];
						st.edit_cur++;
					}
				}
			}
			U->redraw(win, book, cur_sheet, st);
		}else{
			st.bar_notice = "";
			case c {
			4 =>
				# Ctrl+D: Fill Down (with relative formula shifting)
				if(!st.compare_mode){
					(r0, c0, r1, c1) := U->sel_bounds(st, sh);
					src_r := r0;
					dst_r0 := r0 + 1;
					if(r1 == r0 && r0 > 0){ src_r = r0 - 1; dst_r0 = r0; r1 = r0; }
					cnt := 0;
					for(cc := c0; cc <= c1; cc++){
						src := M->cell_raw_text(book, cur_sheet, src_r, cc);
						for(rr := dst_r0; rr <= r1; rr++){
							v := src;
							if(len v > 0 && v[0] == '=')
								v = M->shift_formula(v, rr - src_r, 0, 0, 0);
							commit_undo(book, cur_sheet, rr, cc, v, 0, st);
							cnt++;
						}
					}
					if(cnt > 0){
						F->recalc(book);
						FS->emit_event(srv, "recalc\n");
						st.bar_notice = sys->sprint("Filled down %d cell(s)", cnt);
					}
				}
			5 =>
				# Ctrl+E: Fill Right (with relative formula shifting)
				if(!st.compare_mode){
					(r0, c0, r1, c1) := U->sel_bounds(st, sh);
					src_c := c0;
					dst_c0 := c0 + 1;
					if(c1 == c0 && c0 > 0){ src_c = c0 - 1; dst_c0 = c0; c1 = c0; }
					cnt := 0;
					for(rr := r0; rr <= r1; rr++){
						src := M->cell_raw_text(book, cur_sheet, rr, src_c);
						for(cc := dst_c0; cc <= c1; cc++){
							v := src;
							if(len v > 0 && v[0] == '=')
								v = M->shift_formula(v, 0, cc - src_c, 0, 0);
							commit_undo(book, cur_sheet, rr, cc, v, 0, st);
							cnt++;
						}
					}
					if(cnt > 0){
						F->recalc(book);
						FS->emit_event(srv, "recalc\n");
						st.bar_notice = sys->sprint("Filled right %d cell(s)", cnt);
					}
				}
			6 => st.find_mode = 1;
			11 =>
				if(!st.compare_mode){
					on := M->toggle_pin(book, cur_sheet, sh.cur_r, sh.cur_c);
					st.dirty = 1;
					if(on) st.bar_notice = "Pinned " + M->celladdr(sh.cur_r, sh.cur_c) + " to Compare Matrix";
					else st.bar_notice = "Unpinned " + M->celladdr(sh.cur_r, sh.cur_c);
				}
			12 =>
				# Ctrl+L: Insert Row at cursor (shifts formulas & overrides)
				if(!st.compare_mode){
					M->insert_row(book, cur_sheet, sh.cur_r);
					F->recalc(book);
					st.dirty = 1;
					FS->emit_event(srv, "recalc\n");
					st.bar_notice = sys->sprint("Inserted row %d", sh.cur_r + 1);
				}
			14 =>
				# Ctrl+N: Define / Edit Named Range for selection
				if(!st.compare_mode){
					st.name_mode = 1;
					st.name_buf = M->find_name_for_cell(book, cur_sheet, sh.cur_r, sh.cur_c);
				}
			15 =>
				if(st.dirty){ st.confirm_action = 2; }
				else{
					st.dlg_mode = 1;
					dp := default_native_path(book.filename);
					st.dlg_buf = base_of_path(dp);
					U->load_dlg_dir(st, dir_of_path(dp));
				}
			16 =>
				st.dlg_mode = 5; st.scen_action = 0; st.dlg_buf = "";
			17 =>
				if(st.dirty){ st.confirm_action = 4; }
				else{
					FS->shutdown(mountpt);
					win.wmctl("exit");
					exit;
				}
			18 =>
				if(book.cur_scen > 0){
					(r0, c0, r1, c1) := U->sel_bounds(st, sh);
					cnt := 0;
					for(rr := r0; rr <= r1; rr++)
						for(cc := c0; cc <= c1; cc++)
							cnt += F->revert_cell_to_base(book, cur_sheet, rr, cc, 0);
					if(cnt > 0){
						F->recalc(book);
						st.dirty = 1;
						FS->emit_event(srv, "recalc\n");
						st.bar_notice = sys->sprint("Reverted %d cell(s) to Base", cnt);
					}
				}
			19 =>
				quick_save(win, book, st);
			23 =>
				# Ctrl+W: Delete current row (shifts formulas & overrides)
				if(!st.compare_mode){
					M->delete_row(book, cur_sheet, sh.cur_r);
					F->recalc(book);
					st.dirty = 1;
					FS->emit_event(srv, "recalc\n");
					st.bar_notice = sys->sprint("Deleted row %d", sh.cur_r + 1);
				}
			25 =>
				ns := do_redo(book, st);
				if(ns >= 0 && ns < len book.sheets){ cur_sheet = ns; U->ensure_visible(win, book.sheets[cur_sheet]); }
			26 =>
				ns := do_undo(book, st);
				if(ns >= 0 && ns < len book.sheets){ cur_sheet = ns; U->ensure_visible(win, book.sheets[cur_sheet]); }
			29 =>
				if(book.scenarios != nil && len book.scenarios > 1){
					nxt := (book.cur_scen + 1) % len book.scenarios;
					F->switch_scenario(book, nxt);
					st.bar_notice = "Scenario: " + book.scenarios[nxt].name;
					FS->emit_event(srv, "recalc\n");
					if(st.compare_mode) st.cmp_rows = F->build_compare_matrix(book);
				}
			Keyboard->Esc =>
				if(st.compare_mode) st.compare_mode = 0;
			Keyboard->Up =>
				if(!st.compare_mode && sh.cur_r > 0){ sh.cur_r--; st.sel_anc_r = sh.cur_r; st.sel_anc_c = sh.cur_c; U->ensure_visible(win, sh); }
			Keyboard->Down =>
				if(!st.compare_mode){ sh.cur_r++; st.sel_anc_r = sh.cur_r; st.sel_anc_c = sh.cur_c; U->ensure_visible(win, sh); }
			Keyboard->Left =>
				if(st.compare_mode){
					if(st.cmp_col_off > 0) st.cmp_col_off--;
				}else if(sh.cur_c > 0){
					sh.cur_c--; st.sel_anc_r = sh.cur_r; st.sel_anc_c = sh.cur_c; U->ensure_visible(win, sh);
				}
			Keyboard->Right or '\t' =>
				if(st.compare_mode){
					if(book.scenarios != nil && st.cmp_col_off + 2 < len book.scenarios) st.cmp_col_off++;
				}else{
					sh.cur_c++; st.sel_anc_r = sh.cur_r; st.sel_anc_c = sh.cur_c; U->ensure_visible(win, sh);
				}
			Keyboard->Pgup =>
				if(!st.compare_mode){ sh.cur_r -= 15; if(sh.cur_r < 0) sh.cur_r = 0; st.sel_anc_r = sh.cur_r; st.sel_anc_c = sh.cur_c; U->ensure_visible(win, sh); }
			Keyboard->Pgdown =>
				if(!st.compare_mode){ sh.cur_r += 15; st.sel_anc_r = sh.cur_r; st.sel_anc_c = sh.cur_c; U->ensure_visible(win, sh); }
			Keyboard->Home =>
				if(!st.compare_mode){ sh.cur_r = 0; sh.cur_c = 0; sh.top_r = 0; sh.left_c = 0; st.sel_anc_r = 0; st.sel_anc_c = 0; }
			'\n' or '\r' or (Keyboard->KF | 2) =>
				if(!st.compare_mode){
					st.editing = 1;
					cl := M->getcell(book, cur_sheet, sh.cur_r, sh.cur_c);
					if(cl != nil) st.editbuf = M->format_raw(cl);
					else st.editbuf = "";
					st.edit_cur = len st.editbuf;
					st.edit_sel_all = (len st.editbuf > 0);
				}
			Keyboard->Del or '\b' =>
				if(!st.compare_mode){
					(r0, c0, r1, c1) := U->sel_bounds(st, sh);
					skipped_fml := 0;
					cleared := 0;
					for(rr := r0; rr <= r1; rr++)
						for(cc := c0; cc <= c1; cc++){
							cl := M->getcell(book, cur_sheet, rr, cc);
							if(book.cur_scen > 0 && cl != nil && len cl.formula > 0 && !M->is_overridden(book, cur_sheet, rr, cc)){
								skipped_fml++;
								continue;
							}
							commit_undo(book, cur_sheet, rr, cc, "", 0, st);
							cleared++;
						}
					if(cleared > 0){
						F->recalc(book);
						FS->emit_event(srv, "recalc\n");
					}
					if(skipped_fml > 0)
						st.bar_notice = "Protected shared formula cell(s) — switch to Base to delete formulas";
				}
			Keyboard->APP | 'c' =>
				if(!st.compare_mode){
					wmclient->snarfput(copy_range_tsv(book, cur_sheet, st));
					st.bar_notice = "Copied selection";
				}
			Keyboard->APP | 'v' =>
				if(!st.compare_mode && paste_range_tsv(book, cur_sheet, wmclient->snarfget(), st) > 0){
					st.bar_notice = "Pasted";
					FS->emit_event(srv, "recalc\n");
				}
			* =>
				if(!st.compare_mode && c >= 32 && c < 127){
					st.editing = 1;
					st.editbuf = "";
					st.editbuf[0] = c;
					st.edit_cur = 1;
					st.edit_sel_all = 0;
				}
			}
			U->redraw(win, book, cur_sheet, st);
		}
	}
}
