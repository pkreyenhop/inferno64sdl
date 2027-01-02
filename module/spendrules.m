Spendrules: module
{
	PATH: con "/dis/lib/spendrules.dis";

	Rule: adt {
		priority:     int;
		category:     string;
		rtype:        string;	# "income", "expense", "transfer"
		amount_sign:  string;	# "positive", "negative", "any"
		match_any:    array of string;
		match_groups: array of array of string;
		exclude_any:  array of string;
	};

	RuleSet: adt {
		case_sensitive: int;
		default_cat:    string;
		default_type:   string;
		rules:          array of ref Rule;

		classify:   fn(rs: self ref RuleSet, search: string, amount: real): (string, string);
		serialize:  fn(rs: self ref RuleSet): string;
		save:       fn(rs: self ref RuleSet, path: string): string;
		learn:      fn(rs: self ref RuleSet, kw: string, target_idx: int, sample_search: string, sample_amount: real, save_path: string): string;
		remove_kw:  fn(rs: self ref RuleSet, rule_idx: int, kw: string, save_path: string): string;
		move_rule:  fn(rs: self ref RuleSet, rule_idx: int, delta: int, save_path: string): (int, string);
	};

	init:            fn();
	load_from:       fn(path: string): (ref RuleSet, string);
	suggest_keyword: fn(desc: string, case_sensitive: int): string;
};
