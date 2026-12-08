SEdit: module
{
	PATH: con "/dis/sedit/sedit.dis";

	DefItem: adt {
		name: string;
		src:  string;
	};

	init:          fn(ctxt: ref Draw->Context, argv: list of string);
	setup:         fn(): string;
	pretty_format: fn(src: string): string;
	edit:          fn(ctxt: ref Draw->Context, title, src: string, defs: array of ref DefItem): (int, string, string);
	selftest:      fn(): string;
};
