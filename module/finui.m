Finui: module
{
	PATH: con "/dis/lib/finui.dis";

	# Neutral Modern Light palette
	C_BG:      con int 16rffffffff;
	C_BARBG:   con int 16rf4f4f5ff;
	C_HEROBG:  con int 16rfafafaff;
	C_CARDBG:  con int 16rffffffff;
	C_BORDER:  con int 16re4e4e7ff;
	C_GRID:    con int 16rf1f5f9ff;
	C_INK:     con int 16r18181bff;
	C_BODY:    con int 16r3f3f46ff;
	C_MUTED:   con int 16r71717aff;
	C_BLUE:    con int 16r2563ebff;
	C_BLUEBG:  con int 16reff6ffff;
	C_GREEN:   con int 16r16a34aff;
	C_GREENBG: con int 16rdef7ecff;
	C_RED:     con int 16rdc2626ff;
	C_REDBG:   con int 16rfee2e2ff;
	C_AMBER:   con int 16rd97706ff;
	C_CROSS:   con int 16r94a3b8ff;
	C_TIPBG:   con int 16r18181bff;

	Theme: adt {
		bg:      ref Draw->Image;
		barbg:   ref Draw->Image;
		herobg:  ref Draw->Image;
		cardbg:  ref Draw->Image;
		border:  ref Draw->Image;
		grid:    ref Draw->Image;
		ink:     ref Draw->Image;
		body:    ref Draw->Image;
		muted:   ref Draw->Image;
		blue:    ref Draw->Image;
		bluebg:  ref Draw->Image;
		green:   ref Draw->Image;
		greenbg: ref Draw->Image;
		red:     ref Draw->Image;
		redbg:   ref Draw->Image;
		amber:   ref Draw->Image;
		cross:   ref Draw->Image;
		tipbg:   ref Draw->Image;

		ui:    ref Draw->Font;
		uibd:  ref Draw->Font;
		sm:    ref Draw->Font;
		smbd:  ref Draw->Font;
		hero:  ref Draw->Font;
		title: ref Draw->Font;
	};

	init:       fn();
	load_theme: fn(disp: ref Draw->Display): ref Theme;
	in_rect:    fn(x, y: int, r: Draw->Rect): int;
	clipstr:    fn(s: string, f: ref Draw->Font, maxw: int): string;
	trim:       fn(s: string): string;
	fmt_commas: fn(v: real): string;
	draw_btn:   fn(img: ref Draw->Image, th: ref Theme, x, y: int, label: string, primary: int): Draw->Rect;
};
