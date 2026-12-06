Formula: module
{
	PATH: con "/dis/scenariosheet/formula.dis";

	init: fn(m: Model);

	eval_cell:           fn(b: ref Model->Book, sidx, r, c: int): Model->Val;
	recalc:              fn(b: ref Model->Book);
	switch_scenario:     fn(b: ref Model->Book, target: int): int;
	delete_scenario:     fn(b: ref Model->Book, idx: int): int;
	commit_cell_scen:    fn(b: ref Model->Book, sidx, r, c: int, val: string, do_recalc: int);
	revert_cell_to_base: fn(b: ref Model->Book, sidx, r, c, do_recalc: int): int;
	build_compare_matrix: fn(b: ref Model->Book): array of ref Model->CmpRow;
};
