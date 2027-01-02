implement Finui;

#
# finui — Shared Neutral Modern Light UI palette, fonts, and formatting helpers
# for the inferno64sdl Finance Suite.
#

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Font, Image, Point, Rect: import draw;
include "finui.m";

init()
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
}

open_font(disp: ref Display, path: string, fallback: ref Font): ref Font
{
	f := Font.open(disp, path);
	if(f != nil)
		return f;
	return fallback;
}

load_theme(disp: ref Display): ref Theme
{
	if(sys == nil)
		init();
	th := ref Theme;
	th.bg      = disp.color(C_BG);
	th.barbg   = disp.color(C_BARBG);
	th.herobg  = disp.color(C_HEROBG);
	th.cardbg  = disp.color(C_CARDBG);
	th.border  = disp.color(C_BORDER);
	th.grid    = disp.color(C_GRID);
	th.ink     = disp.color(C_INK);
	th.body    = disp.color(C_BODY);
	th.muted   = disp.color(C_MUTED);
	th.blue    = disp.color(C_BLUE);
	th.bluebg  = disp.color(C_BLUEBG);
	th.green   = disp.color(C_GREEN);
	th.greenbg = disp.color(C_GREENBG);
	th.red     = disp.color(C_RED);
	th.redbg   = disp.color(C_REDBG);
	th.amber   = disp.color(C_AMBER);
	th.cross   = disp.color(C_CROSS);
	th.tipbg   = disp.color(C_TIPBG);

	def := Font.open(disp, "*default*");
	th.ui    = open_font(disp, "/fonts/vera/Vera/Vera.12.font", def);
	th.uibd  = open_font(disp, "/fonts/vera/VeraBd/VeraBd.12.font", th.ui);
	th.sm    = open_font(disp, "/fonts/vera/Vera/Vera.10.font", th.ui);
	th.smbd  = open_font(disp, "/fonts/vera/VeraBd/VeraBd.10.font", th.uibd);
	th.hero  = open_font(disp, "/fonts/vera/VeraBd/VeraBd.16.font", th.uibd);
	th.title = open_font(disp, "/fonts/vera/VeraBd/VeraBd.14.font", th.uibd);
	return th;
}

in_rect(x, y: int, r: Rect): int
{
	return x >= r.min.x && x < r.max.x && y >= r.min.y && y < r.max.y;
}

clipstr(s: string, f: ref Font, maxw: int): string
{
	if(f == nil || maxw <= 0)
		return "";
	if(f.width(s) <= maxw)
		return s;
	ew := f.width("...");
	if(maxw <= ew)
		return "";
	n := len s;
	while(n > 0 && f.width(s[0:n]) + ew > maxw)
		n--;
	return s[0:n] + "...";
}

trim(s: string): string
{
	i := 0;
	n := len s;
	while(i < n && (s[i] == ' ' || s[i] == '\t' || s[i] == '\r' || s[i] == '\n'))
		i++;
	j := n;
	while(j > i && (s[j-1] == ' ' || s[j-1] == '\t' || s[j-1] == '\r' || s[j-1] == '\n'))
		j--;
	return s[i:j];
}

fmt_commas(v: real): string
{
	neg := 0;
	if(v < 0.0){
		neg = 1;
		v = -v;
	}
	iv := big (v + 0.5);
	s := sys->sprint("%bd", iv);
	out := "";
	n := len s;
	for(i := 0; i < n; i++){
		if(i > 0 && (n - i) % 3 == 0)
			out[len out] = ',';
		out[len out] = s[i];
	}
	if(neg)
		return "-" + out;
	return out;
}

draw_btn(img: ref Image, th: ref Theme, x, y: int, label: string, primary: int): Rect
{
	tw := th.smbd.width(label);
	bw := tw + 18;
	bh := 24;
	r := Rect((x, y), (x + bw, y + bh));
	if(primary){
		img.draw(r, th.blue, nil, (0, 0));
		img.text((x + 9, y + 5), th.bg, (0, 0), th.smbd, label);
	} else {
		img.draw(r, th.bg, nil, (0, 0));
		img.border(r, 1, th.border, (0, 0));
		img.text((x + 9, y + 5), th.ink, (0, 0), th.smbd, label);
	}
	return r;
}
