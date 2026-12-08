SheetIO: module
{
	PATH: con "/dis/scenariosheet/io.dis";

	init: fn(m: Model, f: Formula);

	# Format detection helpers
	is_native_file: fn(name: string): int;
	is_import_file: fn(name: string): int;
	is_csv_file:    fn(name: string): int;

	# Flat internal format (.ss9 / .s9)
	sheet_raw_flat:  fn(b: ref Model->Book, sidx: int): string;
	book_to_flat:    fn(b: ref Model->Book): string;
	apply_flat_text: fn(b: ref Model->Book, text: string): (int, string);
	save_flat:       fn(b: ref Model->Book, path: string): string;
	load_flat:       fn(path: string): (ref Model->Book, string);

	# External formats (.ods, .csv)
	load_ods:  fn(path: string): (ref Model->Book, string);
	save_ods:  fn(b: ref Model->Book, path: string): string;
	load_csv:         fn(path: string): (ref Model->Book, string);
	save_csv:         fn(b: ref Model->Book, sidx: int, path: string): string;
	save_compare_csv: fn(b: ref Model->Book, path: string): string;

	# Auto-detecting loader (.ods / .csv / .ss9 / .s9)
	load_book: fn(path: string): (ref Model->Book, string);
};
