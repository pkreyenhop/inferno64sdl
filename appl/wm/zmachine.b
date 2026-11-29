implement ZMachine;

#
# wm/zmachine — Native Pure-Limbo Infocom Z-Machine (v3 / v4 / v5 / v8) Interpreter for Inferno
#   - Plays classic Infocom adventures (.z3, .z4, .z5, .z8: Zork, Hitchhiker's, Planetfall, etc.)
#   - Full Z-Machine CPU: 2OP/1OP/0OP/VAR/EXT opcodes, ZSCII + abbreviations, v3 & v4+ object trees
#   - Full dictionary tokenizer (sread/aread/tokenise), Save/Restore/Restart, and Infocom status bar
#   - Classic Parchment & Retro Amber CRT themes, command history (Up/Down), built-in Story Picker
#   - Ships with playable Z-Machine v3 adventure /lib/zmachine/inferno_quest.z3 + -t automated self-test
#

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Font, Image, Point, Rect, Pointer: import draw;
include "readdir.m";
	readdir: Readdir;
include "sh.m";
include "tk.m";
include "wmclient.m";
	wmclient: Wmclient;
	Window: import wmclient;
include "keyboard.m";

ZMachine: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

# Layout
BAR_H:    con 40;
STATUS_H: con 28;
INPUT_H:  con 36;

# Z-Machine run states
ZM_RUN, ZM_READ, ZM_READCHAR, ZM_HALT, ZM_ERR: con iota;

# Call stack frame
Frame: adt {
	ret_pc: int;
	store_var: int;		# -1 if discard result (call_*n)
	locals: array of int;
	nargs: int;
	base_sp: int;
};

FileEnt: adt {
	name: string;
	is_dir: int;
};

NetMsg: adt {
	kind: int;		# 0=catalog, 1=download
	zfiles: array of string;
	saved_path: string;
	err: string;
};

# Globals — UI
display: ref Display;
f_ui, f_uibd, f_sm, f_mono: ref Font;
f_monos: array of ref Font;
font_idx := 1;		# 0=12pt, 1=14pt, 2=16pt, 3=18pt, 4=20pt
c_bg, c_ink, c_muted, c_barbg, c_border, c_statbg, c_statfg: ref Image;
c_inbg, c_inbdr, c_accent, c_accentbg, c_accentfg, c_sidebg, c_subbdr: ref Image;

bufimg: ref Image;
bufw := 0;
bufh := 0;
dark_theme := 0;
show_files := 0;
side_w := 240;

# Transcript & input
transcript := "";
wrapped: array of string;
wrap_w := 0;
doc_scroll := 0;
auto_scroll := 1;
input_buf := "";
cmd_hist: array of string;
n_hist := 0;
hist_pos := 0;
status_left := "Z-Machine";
status_right := "";

# Story picker & eblong.com downloader
cur_dir := "/lib/zmachine";
file_ents: array of ref FileEnt;
side_scroll := 0;
side_mode := 0;			# 0=local files, 1=eblong.com catalog
dl_all: array of string;
dl_filt: array of string;
dl_query := "";
dl_focus := 0;
dl_loading := 0;
dl_loaded := 0;
netc: chan of ref NetMsg;

# Hit rects
r_files_btn, r_dl_btn, r_save, r_load, r_restart, r_zminus, r_zplus, r_theme: Rect;
r_q_built, r_q_zgames, r_q_root, r_dl_filter: Rect;

EBLONG_URL: con "https://eblong.com/infocom/";

# Z-Machine VM state
story_path := "";
orig_mem: array of byte;
mem: array of byte;
zver := 3;
himem := 0;
init_pc := 0;
dict_addr := 0;
obj_addr := 0;
glob_addr := 0;
stat_addr := 0;
abbr_addr := 0;

pc := 0;
estack: array of int;
esp := 0;
frames: array of ref Frame;
fsp := 0;

zm_state := ZM_HALT;
zm_err := "";
read_tbuf := 0;
read_pbuf := 0;
read_store := -1;
rng_seed := 19801984;

A0: con "abcdefghijklmnopqrstuvwxyz";
A1: con "ABCDEFGHIJKLMNOPQRSTUVWXYZ";
A2: con " \n0123456789.,!?_#'\"/\\-:()";

DEFAULT_STORY: con "/lib/zmachine/inferno_quest.z3";
ZGAMES_DIR:    con "/usr/inferno/zgames";

init(ctxt: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	readdir = load Readdir Readdir->PATH;

	estack = array[1024] of int;
	frames = array[128] of ref Frame;
	cmd_hist = array[64] of string;

	if(argv != nil && tl argv != nil && hd tl argv == "-t"){
		run_selftest();
		return;
	}

	draw = load Draw Draw->PATH;
	wmclient = load Wmclient Wmclient->PATH;
	if(draw == nil || wmclient == nil){
		sys->fprint(sys->fildes(2), "zmachine: cannot load draw/wmclient\n");
		raise "fail:load";
	}
	wmclient->init();
	if(ctxt == nil)
		ctxt = wmclient->makedrawcontext();
	if(ctxt == nil){
		sys->fprint(sys->fildes(2), "zmachine: no draw context\n");
		raise "fail:nodraw";
	}
	display = ctxt.display;
	rng_seed = sys->millisec() ^ 16r5a4f524b;
	init_fonts();
	apply_theme(0);

	wrapped = array[0] of string;
	file_ents = array[0] of ref FileEnt;
	dl_all = array[0] of string;
	dl_filt = array[0] of string;
	netc = chan of ref NetMsg;
	load_dir("/lib/zmachine");

	start_story := DEFAULT_STORY;
	if(argv != nil && tl argv != nil)
		start_story = hd tl argv;
	load_story(start_story);

	win := wmclient->window(ctxt, "Infocom Z-Machine", Wmclient->Appl);
	sz := win.displayr.size();
	ww := sz.x * 76 / 100;
	wh := sz.y * 80 / 100;
	if(ww < 740) ww = 740;
	if(wh < 540) wh = 540;
	if(ww > sz.x - 40) ww = sz.x - 40;
	if(wh > sz.y - 60) wh = sz.y - 60;
	win.reshape(((0, 0), (ww, wh)));
	win.onscreen("place");
	win.startinput("kbd" :: "ptr" :: nil);

	redraw(win);

	prev_b := 0;
	for(;;) alt {
	ctl := <-win.ctl or
	ctl = <-win.ctxt.ctl =>
		if(ctl == "exit")
			exit;
		oldimg := win.image;
		win.wmctl(ctl);
		if(win.image != nil && (win.image != oldimg || win.image.r.dx() != bufw || win.image.r.dy() != bufh)){
			wrap_w = 0;
			redraw(win);
		}

	nmsg := <-netc =>
		handle_net_msg(win, nmsg);

	p := <-win.ctxt.ptr =>
		if(win.pointer(*p))
			break;
		if(win.image == nil)
			break;
		if((p.buttons & 8) != 0){
			handle_wheel(win, p.xy, -1);
		} else if((p.buttons & 16) != 0){
			handle_wheel(win, p.xy, 1);
		} else if((p.buttons & 1) != 0 && (prev_b & 1) == 0){
			handle_click(win, p.xy);
		}
		prev_b = p.buttons;

	k := <-win.ctxt.kbd =>
		handle_key(win, k);
	}
}

open_font_fb(path: string, fb: ref Font): ref Font
{
	f := Font.open(display, path);
	if(f != nil) return f;
	return fb;
}

init_fonts()
{
	f_ui = Font.open(display, "/fonts/vera/vera/vera.14.font");
	if(f_ui == nil) f_ui = Font.open(display, "/fonts/pelm/unicode.8.font");
	f_uibd = open_font_fb("/fonts/vera/verabd/verabd.14.font", f_ui);
	f_sm = open_font_fb("/fonts/vera/vera/vera.12.font", f_ui);
	f_monos = array[] of {
		open_font_fb("/fonts/vera/veramono/veramono.12.font", f_ui),
		open_font_fb("/fonts/vera/veramono/veramono.14.font", f_ui),
		open_font_fb("/fonts/vera/veramono/veramono.16.font", f_ui),
		open_font_fb("/fonts/vera/veramono/veramono.18.font", f_ui),
		open_font_fb("/fonts/vera/veramono/veramono.20.font", f_ui),
	};
	f_mono = f_monos[font_idx];
}

apply_theme(dark: int)
{
	dark_theme = dark;
	if(!dark){
		# Classic Infocom warm parchment
		c_bg       = display.color(int 16rfaf7efff);
		c_ink      = display.color(int 16r1c1917ff);
		c_muted    = display.color(int 16r78716cff);
		c_barbg    = display.color(int 16rf4f4f5ff);
		c_border   = display.color(int 16rd4d4d8ff);
		c_statbg   = display.color(int 16r27272aff);
		c_statfg   = display.color(int 16rfafafaff);
		c_inbg     = display.color(int 16rffffffff);
		c_inbdr    = display.color(int 16r2563ebff);
		c_accent   = display.color(int 16r2563ebff);
		c_accentbg = display.color(int 16rdbeafeff);
		c_accentfg = display.color(int 16r1d4ed8ff);
		c_sidebg   = display.color(int 16rf5f3eeff);
		c_subbdr   = display.color(int 16re4e4e7ff);
	} else {
		# Retro Amber CRT terminal
		c_bg       = display.color(int 16r141418ff);
		c_ink      = display.color(int 16rf5b942ff);
		c_muted    = display.color(int 16r9c7a38ff);
		c_barbg    = display.color(int 16r1e1e24ff);
		c_border   = display.color(int 16r383842ff);
		c_statbg   = display.color(int 16rf5b942ff);
		c_statfg   = display.color(int 16r141418ff);
		c_inbg     = display.color(int 16r1c1c22ff);
		c_inbdr    = display.color(int 16rf5b942ff);
		c_accent   = display.color(int 16rf5b942ff);
		c_accentbg = display.color(int 16r3b2e14ff);
		c_accentfg = display.color(int 16rf5b942ff);
		c_sidebg   = display.color(int 16r1a1a20ff);
		c_subbdr   = display.color(int 16r2c2c34ff);
	}
}

# --- Z-Machine Memory & Primitive Helpers ---

u8(a: int): int
{
	if(a < 0 || a >= len mem) return 0;
	return int mem[a];
}

w8(a, v: int)
{
	if(a >= 0 && a < len mem)
		mem[a] = byte (v & 16rff);
}

u16(a: int): int
{
	if(a < 0 || a + 1 >= len mem) return 0;
	return (int mem[a] << 8) | int mem[a + 1];
}

w16(a, v: int)
{
	if(a >= 0 && a + 1 < len mem){
		mem[a] = byte ((v >> 8) & 16rff);
		mem[a + 1] = byte (v & 16rff);
	}
}

s16(v: int): int
{
	v &= 16rffff;
	if(v >= 32768) return v - 65536;
	return v;
}

unpack_addr(p: int): int
{
	p &= 16rffff;
	if(zver <= 3) return p * 2;
	if(zver <= 5) return p * 4;
	return p * 8;
}

push_e(v: int)
{
	if(esp < len estack)
		estack[esp++] = v & 16rffff;
}

pop_e(): int
{
	if(esp > 0){
		esp--;
		return estack[esp];
	}
	return 0;
}

get_var(v: int): int
{
	v &= 16rff;
	if(v == 0) return pop_e();
	if(v < 16){
		if(fsp > 0 && v - 1 < len frames[fsp - 1].locals)
			return frames[fsp - 1].locals[v - 1];
		return 0;
	}
	return u16(glob_addr + (v - 16) * 2);
}

set_var(v, val: int)
{
	v &= 16rff;
	val &= 16rffff;
	if(v == 0){
		push_e(val);
		return;
	}
	if(v < 16){
		if(fsp > 0 && v - 1 < len frames[fsp - 1].locals)
			frames[fsp - 1].locals[v - 1] = val;
		return;
	}
	w16(glob_addr + (v - 16) * 2, val);
}

get_var_indirect(v: int): int
{
	v &= 16rff;
	if(v == 0){
		if(esp > 0) return estack[esp - 1];
		return 0;
	}
	return get_var(v);
}

set_var_indirect(v, val: int)
{
	v &= 16rff;
	val &= 16rffff;
	if(v == 0){
		if(esp > 0) estack[esp - 1] = val;
		else push_e(val);
		return;
	}
	set_var(v, val);
}

# --- ZSCII Decoder ---

decode_zstr(addr: int): (string, int)
{
	return decode_zstr_rec(addr, 0);
}

decode_zstr_rec(addr, depth: int): (string, int)
{
	out := "";
	shift := 0;		# 0=A0, 1=A1, 2=A2
	abbr := 0;		# 1..3 if expecting abbr index
	z10_st := 0;		# 1=high5, 2=low5
	z10_hi := 0;

	p := addr;
	for(;;){
		if(p + 1 >= len mem) break;
		w := u16(p);
		p += 2;
		zc := array[] of { (w >> 10) & 31, (w >> 5) & 31, w & 31 };
		for(i := 0; i < 3; i++){
			c := zc[i];
			if(z10_st == 1){
				z10_hi = c;
				z10_st = 2;
				continue;
			}
			if(z10_st == 2){
				code := (z10_hi << 5) | c;
				if(code == 13) out[len out] = '\n';
				else if(code >= 32 && code < 127) out[len out] = code;
				z10_st = 0;
				continue;
			}
			if(abbr > 0){
				if(depth < 3 && abbr_addr != 0){
					aidx := 32 * (abbr - 1) + c;
					aaddr := u16(abbr_addr + aidx * 2) * 2;
					(as, nil) := decode_zstr_rec(aaddr, depth + 1);
					out += as;
				}
				abbr = 0;
				continue;
			}
			if(c == 0){
				out[len out] = ' ';
				shift = 0;
			} else if(c >= 1 && c <= 3){
				abbr = c;
				shift = 0;
			} else if(c == 4){
				shift = 1;
			} else if(c == 5){
				shift = 2;
			} else {
				if(shift == 0){
					if(c - 6 < len A0) out[len out] = A0[c - 6];
				} else if(shift == 1){
					if(c - 6 < len A1) out[len out] = A1[c - 6];
				} else {
					if(c == 6){
						z10_st = 1;
					} else if(c == 7){
						out[len out] = '\n';
					} else if(c - 6 < len A2){
						out[len out] = A2[c - 6];
					}
				}
				shift = 0;
			}
		}
		if((w & 16r8000) != 0)
			break;
	}
	return (out, p);
}

# --- Object Tree & Properties (v3 & v4+) ---

obj_entry_addr(obj: int): int
{
	if(obj <= 0) return 0;
	if(zver <= 3)
		return obj_addr + 62 + (obj - 1) * 9;
	return obj_addr + 126 + (obj - 1) * 14;
}

obj_get_parent(obj: int): int
{
	ea := obj_entry_addr(obj);
	if(ea == 0) return 0;
	if(zver <= 3) return u8(ea + 4);
	return u16(ea + 6);
}

obj_set_parent(obj, v: int)
{
	ea := obj_entry_addr(obj);
	if(ea == 0) return;
	if(zver <= 3) w8(ea + 4, v);
	else w16(ea + 6, v);
}

obj_get_sibling(obj: int): int
{
	ea := obj_entry_addr(obj);
	if(ea == 0) return 0;
	if(zver <= 3) return u8(ea + 5);
	return u16(ea + 8);
}

obj_set_sibling(obj, v: int)
{
	ea := obj_entry_addr(obj);
	if(ea == 0) return;
	if(zver <= 3) w8(ea + 5, v);
	else w16(ea + 8, v);
}

obj_get_child(obj: int): int
{
	ea := obj_entry_addr(obj);
	if(ea == 0) return 0;
	if(zver <= 3) return u8(ea + 6);
	return u16(ea + 10);
}

obj_set_child(obj, v: int)
{
	ea := obj_entry_addr(obj);
	if(ea == 0) return;
	if(zver <= 3) w8(ea + 6, v);
	else w16(ea + 10, v);
}

obj_prop_table(obj: int): int
{
	ea := obj_entry_addr(obj);
	if(ea == 0) return 0;
	if(zver <= 3) return u16(ea + 7);
	return u16(ea + 12);
}

obj_name(obj: int): string
{
	pt := obj_prop_table(obj);
	if(pt == 0) return "";
	nwords := u8(pt);
	if(nwords == 0) return "";
	(s, nil) := decode_zstr(pt + 1);
	return s;
}

obj_remove(obj: int)
{
	par := obj_get_parent(obj);
	if(par == 0) return;
	ch := obj_get_child(par);
	if(ch == obj){
		obj_set_child(par, obj_get_sibling(obj));
	} else {
		while(ch != 0){
			nxt := obj_get_sibling(ch);
			if(nxt == obj){
				obj_set_sibling(ch, obj_get_sibling(obj));
				break;
			}
			ch = nxt;
		}
	}
	obj_set_parent(obj, 0);
	obj_set_sibling(obj, 0);
}

obj_insert(obj, dest: int)
{
	obj_remove(obj);
	obj_set_parent(obj, dest);
	obj_set_sibling(obj, obj_get_child(dest));
	obj_set_child(dest, obj);
}

obj_test_attr(obj, attr: int): int
{
	ea := obj_entry_addr(obj);
	if(ea == 0) return 0;
	b := u8(ea + attr / 8);
	mask := 1 << (7 - (attr % 8));
	return (b & mask) != 0;
}

obj_set_attr(obj, attr, val: int)
{
	ea := obj_entry_addr(obj);
	if(ea == 0) return;
	a := ea + attr / 8;
	mask := 1 << (7 - (attr % 8));
	if(val) w8(a, u8(a) | mask);
	else w8(a, u8(a) & ~mask);
}

obj_first_prop(obj: int): int
{
	pt := obj_prop_table(obj);
	if(pt == 0) return 0;
	return pt + 1 + u8(pt) * 2;
}

prop_info(p: int): (int, int, int)
{
	# Returns (prop_num, data_addr, data_len)
	sb := u8(p);
	if(sb == 0) return (0, 0, 0);
	if(zver <= 3){
		pnum := sb & 31;
		plen := (sb >> 5) + 1;
		return (pnum, p + 1, plen);
	}
	pnum := sb & 63;
	if((sb & 16r80) != 0){
		sb2 := u8(p + 1);
		plen := sb2 & 63;
		if(plen == 0) plen = 64;
		return (pnum, p + 2, plen);
	}
	plen := 1;
	if((sb & 16r40) != 0) plen = 2;
	return (pnum, p + 1, plen);
}

obj_find_prop(obj, target: int): (int, int)
{
	p := obj_first_prop(obj);
	for(;;){
		(pnum, da, plen) := prop_info(p);
		if(pnum == 0) return (0, 0);
		if(pnum == target) return (da, plen);
		if(pnum < target) return (0, 0);
		p = da + plen;
	}
}

obj_get_prop(obj, prop: int): int
{
	(da, plen) := obj_find_prop(obj, prop);
	if(da == 0){
		if(prop >= 1)
			return u16(obj_addr + (prop - 1) * 2);
		return 0;
	}
	if(plen == 1) return u8(da);
	return u16(da);
}

obj_put_prop(obj, prop, val: int)
{
	(da, plen) := obj_find_prop(obj, prop);
	if(da == 0) return;
	if(plen == 1) w8(da, val);
	else w16(da, val);
}

obj_prop_len_from_data(da: int): int
{
	if(da <= 0) return 0;
	sb := u8(da - 1);
	if(zver <= 3) return (sb >> 5) + 1;
	if((sb & 16r80) != 0){
		l := sb & 63;
		if(l == 0) l = 64;
		return l;
	}
	if((sb & 16r40) != 0) return 2;
	return 1;
}

obj_next_prop(obj, prop: int): int
{
	p := obj_first_prop(obj);
	if(prop == 0){
		(pnum, nil, nil) := prop_info(p);
		return pnum;
	}
	for(;;){
		(pnum, da, plen) := prop_info(p);
		if(pnum == 0) return 0;
		if(pnum == prop){
			(np, nil, nil) := prop_info(da + plen);
			return np;
		}
		p = da + plen;
	}
}

# --- Dictionary & Tokenizer ---

encode_dict_word(w: string): array of byte
{
	nwords := 2;
	if(zver >= 4) nwords = 3;
	need := nwords * 3;
	zc := array[need + 4] of int;
	zn := 0;
	for(i := 0; i < len w && zn < need; i++){
		c := w[i];
		if(c >= 'A' && c <= 'Z') c = c - 'A' + 'a';
		if(c >= 'a' && c <= 'z'){
			zc[zn++] = 6 + (c - 'a');
		} else {
			# Check A2
			found := -1;
			for(k := 2; k < len A2; k++)
				if(A2[k] == c){ found = k; break; }
			if(found >= 0){
				zc[zn++] = 5;
				if(zn < need) zc[zn++] = 6 + found;
			} else {
				zc[zn++] = 5;
				if(zn < need) zc[zn++] = 6;
				if(zn < need) zc[zn++] = (c >> 5) & 31;
				if(zn < need) zc[zn++] = c & 31;
			}
		}
	}
	while(zn < need)
		zc[zn++] = 5;

	out := array[nwords * 2] of byte;
	for(wi := 0; wi < nwords; wi++){
		val := (zc[wi*3] << 10) | (zc[wi*3+1] << 5) | zc[wi*3+2];
		if(wi == nwords - 1) val |= 16r8000;
		out[wi*2] = byte ((val >> 8) & 16rff);
		out[wi*2+1] = byte (val & 16rff);
	}
	return out;
}

dict_lookup(daddr: int, word: string): int
{
	if(daddr == 0) return 0;
	nsep := u8(daddr);
	elen := u8(daddr + 1 + nsep);
	ecnt := s16(u16(daddr + 2 + nsep));
	base := daddr + 4 + nsep;
	enc := encode_dict_word(word);
	clen := len enc;

	if(ecnt < 0){
		# Unsorted dictionary -> linear scan
		ecnt = -ecnt;
		for(i := 0; i < ecnt; i++){
			ea := base + i * elen;
			eq := 1;
			for(k := 0; k < clen; k++)
				if(mem[ea + k] != enc[k]){ eq = 0; break; }
			if(eq) return ea;
		}
		return 0;
	}

	lo := 0;
	hi := ecnt - 1;
	while(lo <= hi){
		mid := (lo + hi) / 2;
		ea := base + mid * elen;
		cmp := 0;
		for(k := 0; k < clen; k++){
			a := int mem[ea + k];
			b := int enc[k];
			if(a != b){ cmp = a - b; break; }
		}
		if(cmp == 0) return ea;
		if(cmp < 0) lo = mid + 1;
		else hi = mid - 1;
	}
	return 0;
}

tokenise_buf(tbuf, pbuf, daddr, flag: int)
{
	if(pbuf == 0) return;
	if(daddr == 0) daddr = dict_addr;
	max_tok := u8(pbuf);
	if(max_tok <= 0) return;

	nsep := u8(daddr);
	seps := array[nsep] of int;
	for(i := 0; i < nsep; i++) seps[i] = u8(daddr + 1 + i);

	# Extract input string from tbuf
	start_off := 1;
	tlen := 0;
	if(zver <= 4){
		start_off = 1;
		while(tbuf + start_off + tlen < len mem && u8(tbuf + start_off + tlen) != 0)
			tlen++;
	} else {
		start_off = 2;
		tlen = u8(tbuf + 1);
	}

	ntok := 0;
	pos := 0;
	while(pos < tlen && ntok < max_tok){
		c := u8(tbuf + start_off + pos);
		if(c == ' ' || c == '\t'){
			pos++;
			continue;
		}
		# Check separator
		issep := 0;
		for(k := 0; k < nsep; k++)
			if(seps[k] == c){ issep = 1; break; }

		wstart := pos;
		wstr := "";
		if(issep){
			wstr[0] = c;
			pos++;
		} else {
			while(pos < tlen){
				ch := u8(tbuf + start_off + pos);
				if(ch == ' ' || ch == '\t') break;
				sp2 := 0;
				for(k = 0; k < nsep; k++)
					if(seps[k] == ch){ sp2 = 1; break; }
				if(sp2) break;
				wstr[len wstr] = ch;
				pos++;
			}
		}
		da := dict_lookup(daddr, wstr);
		entry := pbuf + 2 + ntok * 4;
		if(da != 0 || flag == 0){
			w16(entry, da);
			w8(entry + 2, len wstr);
			w8(entry + 3, start_off + wstart);
		}
		ntok++;
	}
	w8(pbuf + 1, ntok);
}

# --- Z-Machine Execution Core ---

update_status_bar()
{
	if(zver > 3) return;
	room_obj := u16(glob_addr);
	g1 := s16(u16(glob_addr + 2));
	g2 := s16(u16(glob_addr + 4));
	nm := obj_name(room_obj);
	if(nm != "") status_left = nm;
	if((u8(1) & 2) != 0){
		# Time game (hours:mins)
		status_right = sys->sprint("Time: %d:%02d", g1, g2);
	} else {
		status_right = sys->sprint("Score: %d   Moves: %d", g1, g2);
	}
}

out_print(s: string)
{
	transcript += s;
	if(len transcript > 64000)
		transcript = transcript[len transcript - 48000:];
	wrap_w = 0;
	auto_scroll = 1;
}

do_branch(cond: int)
{
	b0 := u8(pc); pc++;
	branch_on := (b0 & 16r80) != 0;
	off := 0;
	if((b0 & 16r40) != 0){
		off = b0 & 63;
	} else {
		b1 := u8(pc); pc++;
		off = ((b0 & 63) << 8) | b1;
		if(off >= 8192) off -= 16384;
	}
	if(cond == branch_on){
		if(off == 0) do_return(0);
		else if(off == 1) do_return(1);
		else pc = pc + off - 2;
	}
}

do_call(packed_addr: int, args: array of int, nargs: int, store_var: int)
{
	if(packed_addr == 0){
		if(store_var >= 0)
			set_var(store_var, 0);
		return;
	}
	addr := unpack_addr(packed_addr);
	nloc := u8(addr);
	addr++;
	locs := array[nloc] of int;
	for(i := 0; i < nloc; i++){
		if(zver <= 4){
			locs[i] = u16(addr);
			addr += 2;
		} else {
			locs[i] = 0;
		}
	}
	for(i = 0; i < nargs && i < nloc; i++)
		locs[i] = args[i] & 16rffff;

	if(fsp >= len frames){
		zm_state = ZM_ERR;
		zm_err = "call stack overflow";
		return;
	}
	frames[fsp++] = ref Frame(pc, store_var, locs, nargs, esp);
	pc = addr;
}

do_return(val: int)
{
	if(fsp <= 0){
		zm_state = ZM_HALT;
		return;
	}
	fsp--;
	fr := frames[fsp];
	esp = fr.base_sp;
	pc = fr.ret_pc;
	if(fr.store_var >= 0)
		set_var(fr.store_var, val & 16rffff);
}

next_rand(): int
{
	rng_seed = (rng_seed * 1103515245 + 12345) & 16r7fffffff;
	return (rng_seed >> 16) & 16r7fff;
}

read_operand(otype: int): int
{
	case otype {
	0 => v := u16(pc); pc += 2; return v;
	1 => v := u8(pc); pc++; return v;
	2 => v := u8(pc); pc++; return get_var(v);
	* => return 0;
	}
}

zm_run_until_input()
{
	guard := 0;
	while(zm_state == ZM_RUN && guard < 200000){
		guard++;
		if(pc < 0 || pc >= len mem){
			zm_state = ZM_ERR;
			zm_err = sys->sprint("PC out of bounds: 0x%x", pc);
			return;
		}
		op := u8(pc); pc++;
		ops := array[8] of int;
		nops := 0;

		if(op == 16rbe && zver >= 5){
			# Extended opcode (v5+)
			eop := u8(pc); pc++;
			tb := u8(pc); pc++;
			for(s := 6; s >= 0; s -= 2){
				ot := (tb >> s) & 3;
				if(ot == 3) break;
				ops[nops++] = read_operand(ot);
			}
			exec_ext(eop, ops, nops);
		} else if(op >= 16rc0){
			# Variable form
			is_var := (op & 16r20) != 0;
			opc := op & 31;
			tb1 := u8(pc); pc++;
			tb2 := 16rff;
			if(is_var && (opc == 12 || opc == 26)){
				tb2 = u8(pc); pc++;
			}
			for(s := 6; s >= 0; s -= 2){
				ot := (tb1 >> s) & 3;
				if(ot == 3) break;
				ops[nops++] = read_operand(ot);
			}
			if(is_var && (opc == 12 || opc == 26)){
				for(s = 6; s >= 0; s -= 2){
					ot := (tb2 >> s) & 3;
					if(ot == 3) break;
					ops[nops++] = read_operand(ot);
				}
			}
			if(is_var) exec_var(opc, ops, nops);
			else exec_2op(opc, ops, nops);
		} else if(op >= 16r80){
			# Short form (1OP or 0OP)
			ot := (op >> 4) & 3;
			opc := op & 15;
			if(ot == 3){
				exec_0op(opc);
			} else {
				ops[0] = read_operand(ot);
				exec_1op(opc, ops[0]);
			}
		} else {
			# Long form (2OP)
			ot1 := 1; if((op & 16r40) != 0) ot1 = 2;
			ot2 := 1; if((op & 16r20) != 0) ot2 = 2;
			ops[0] = read_operand(ot1);
			ops[1] = read_operand(ot2);
			exec_2op(op & 31, ops, 2);
		}
	}
}

exec_2op(opc: int, ops: array of int, nops: int)
{
	a := ops[0]; b := ops[1];
	case opc {
	1 =>	# je
		eq := 0;
		for(i := 1; i < nops; i++)
			if(a == ops[i]) eq = 1;
		do_branch(eq);
	2 => do_branch(s16(a) < s16(b));			# jl
	3 => do_branch(s16(a) > s16(b));			# jg
	4 =>	# dec_chk
		v := s16(get_var_indirect(a)) - 1;
		set_var_indirect(a, v);
		do_branch(v < s16(b));
	5 =>	# inc_chk
		v := s16(get_var_indirect(a)) + 1;
		set_var_indirect(a, v);
		do_branch(v > s16(b));
	6 => do_branch(obj_get_parent(a) == b);			# jin
	7 => do_branch((a & b) == b);				# test
	8 => sv := u8(pc); pc++; set_var(sv, a | b);		# or
	9 => sv := u8(pc); pc++; set_var(sv, a & b);		# and
	10 => do_branch(obj_test_attr(a, b));			# test_attr
	11 => obj_set_attr(a, b, 1);				# set_attr
	12 => obj_set_attr(a, b, 0);				# clear_attr
	13 => set_var_indirect(a, b);				# store
	14 => obj_insert(a, b);					# insert_obj
	15 => sv := u8(pc); pc++; set_var(sv, u16((a + s16(b) * 2) & 16rffff));	# loadw
	16 => sv := u8(pc); pc++; set_var(sv, u8((a + s16(b)) & 16rffff));	# loadb
	17 => sv := u8(pc); pc++; set_var(sv, obj_get_prop(a, b));		# get_prop
	18 =>	# get_prop_addr
		sv := u8(pc); pc++;
		(da, nil) := obj_find_prop(a, b);
		set_var(sv, da);
	19 => sv := u8(pc); pc++; set_var(sv, obj_next_prop(a, b));		# get_next_prop
	20 => sv := u8(pc); pc++; set_var(sv, s16(a) + s16(b));			# add
	21 => sv := u8(pc); pc++; set_var(sv, s16(a) - s16(b));			# sub
	22 => sv := u8(pc); pc++; set_var(sv, s16(a) * s16(b));			# mul
	23 =>	# div
		sv := u8(pc); pc++;
		sb := s16(b);
		if(sb == 0) set_var(sv, 0);
		else set_var(sv, s16(a) / sb);
	24 =>	# mod
		sv := u8(pc); pc++;
		sb := s16(b);
		if(sb == 0) set_var(sv, 0);
		else set_var(sv, s16(a) % sb);
	25 =>	# call_2s
		sv := u8(pc); pc++;
		do_call(a, array[] of { b }, 1, sv);
	26 =>	# call_2n
		do_call(a, array[] of { b }, 1, -1);
	27 => ;	# set_colour (ignore)
	* =>
		zm_state = ZM_ERR;
		zm_err = sys->sprint("unimplemented 2OP %d at 0x%x", opc, pc);
	}
}

exec_1op(opc, a: int)
{
	case opc {
	0 => do_branch(a == 0);					# jz
	1 =>	# get_sibling
		sv := u8(pc); pc++;
		s := obj_get_sibling(a);
		set_var(sv, s);
		do_branch(s != 0);
	2 =>	# get_child
		sv := u8(pc); pc++;
		c := obj_get_child(a);
		set_var(sv, c);
		do_branch(c != 0);
	3 => sv := u8(pc); pc++; set_var(sv, obj_get_parent(a));		# get_parent
	4 => sv := u8(pc); pc++; set_var(sv, obj_prop_len_from_data(a));	# get_prop_len
	5 => set_var_indirect(a, s16(get_var_indirect(a)) + 1);			# inc
	6 => set_var_indirect(a, s16(get_var_indirect(a)) - 1);			# dec
	7 => (s, nil) := decode_zstr(a); out_print(s);				# print_addr
	8 => sv := u8(pc); pc++; do_call(a, array[0] of int, 0, sv);		# call_1s
	9 => obj_remove(a);							# remove_obj
	10 => out_print(obj_name(a));						# print_obj
	11 => do_return(a);							# ret
	12 => pc = pc + s16(a) - 2;						# jump
	13 => (s, nil) := decode_zstr(unpack_addr(a)); out_print(s);		# print_paddr
	14 => sv := u8(pc); pc++; set_var(sv, get_var_indirect(a));		# load
	15 =>
		if(zver <= 4){
			sv := u8(pc); pc++; set_var(sv, ~a);			# not (v1-4)
		} else {
			do_call(a, array[0] of int, 0, -1);			# call_1n (v5+)
		}
	* =>
		zm_state = ZM_ERR;
		zm_err = sys->sprint("unimplemented 1OP %d at 0x%x", opc, pc);
	}
}

exec_0op(opc: int)
{
	case opc {
	0 => do_return(1);					# rtrue
	1 => do_return(0);					# rfalse
	2 => (s, np) := decode_zstr(pc); pc = np; out_print(s);			# print
	3 => (s, np) := decode_zstr(pc); pc = np; out_print(s + "\n"); do_return(1); # print_ret
	4 => ;							# nop
	5 =>	# save
		ok := zm_save();
		if(zver <= 3) do_branch(ok);
		else { sv := u8(pc); pc++; set_var(sv, ok); }
	6 =>	# restore
		ok := zm_restore();
		if(zver <= 3) do_branch(ok);
		else { sv := u8(pc); pc++; if(!ok) set_var(sv, 0); }
	7 => zm_restart();					# restart
	8 => do_return(pop_e());				# ret_popped
	9 =>
		if(zver <= 4) pop_e();				# pop
		else { sv := u8(pc); pc++; set_var(sv, fsp); }	# catch
	10 => zm_state = ZM_HALT;				# quit
	11 => out_print("\n");					# new_line
	12 => update_status_bar();				# show_status
	13 => do_branch(1);					# verify
	15 => do_branch(1);					# piracy
	* =>
		zm_state = ZM_ERR;
		zm_err = sys->sprint("unimplemented 0OP %d at 0x%x", opc, pc);
	}
}

exec_var(opc: int, ops: array of int, nops: int)
{
	case opc {
	0 or 12 =>	# call / call_vs / call_vs2
		sv := u8(pc); pc++;
		args := array[nops - 1] of int;
		for(i := 1; i < nops; i++) args[i - 1] = ops[i];
		do_call(ops[0], args, nops - 1, sv);
	1 => w16((ops[0] + s16(ops[1]) * 2) & 16rffff, ops[2]);		# storew
	2 => w8((ops[0] + s16(ops[1])) & 16rffff, ops[2]);		# storeb
	3 => obj_put_prop(ops[0], ops[1], ops[2]);			# put_prop
	4 =>	# sread / aread
		update_status_bar();
		read_tbuf = ops[0];
		read_pbuf = 0;
		if(nops >= 2) read_pbuf = ops[1];
		read_store = -1;
		if(zver >= 5){
			read_store = u8(pc); pc++;
		}
		zm_state = ZM_READ;
	5 =>	# print_char
		c := ops[0];
		if(c == 13) out_print("\n");
		else if(c >= 32 && c < 127){ s := ""; s[0] = c; out_print(s); }
	6 => out_print(sys->sprint("%d", s16(ops[0])));			# print_num
	7 =>	# random
		sv := u8(pc); pc++;
		r := s16(ops[0]);
		if(r <= 0){ rng_seed = -r + 1; set_var(sv, 0); }
		else set_var(sv, (next_rand() % r) + 1);
	8 => push_e(ops[0]);						# push
	9 => set_var_indirect(ops[0], pop_e());				# pull
	10 or 11 or 13 or 15 or 17 or 18 or 19 or 20 or 21 => ;		# window/cursor/style/stream/sound
	22 =>	# read_char
		read_store = u8(pc); pc++;
		zm_state = ZM_READCHAR;
	23 =>	# scan_table
		sv := u8(pc); pc++;
		x := ops[0]; tab := ops[1]; n := ops[2];
		form := 16r82;
		if(nops >= 4) form = ops[3];
		is_word := (form & 16r80) != 0;
		step := form & 16r7f;
		found := 0;
		for(i := 0; i < n; i++){
			a := tab + i * step;
			v := u8(a);
			if(is_word) v = u16(a);
			if(v == x){ found = a; break; }
		}
		set_var(sv, found);
		do_branch(found != 0);
	24 => sv := u8(pc); pc++; set_var(sv, ~ops[0]);			# not (v5+)
	25 or 26 =>	# call_vn / call_vn2
		args := array[nops - 1] of int;
		for(i := 1; i < nops; i++) args[i - 1] = ops[i];
		do_call(ops[0], args, nops - 1, -1);
	27 =>	# tokenise
		da := 0; fl := 0;
		if(nops >= 3) da = ops[2];
		if(nops >= 4) fl = ops[3];
		tokenise_buf(ops[0], ops[1], da, fl);
	29 =>	# copy_table
		first := ops[0]; second := ops[1]; sz := s16(ops[2]);
		if(second == 0){
			for(i := 0; i < sz; i++) w8(first + i, 0);
		} else if(sz < 0){
			sz = -sz;
			for(i := 0; i < sz; i++) w8(second + i, u8(first + i));
		} else if(first < second){
			for(i := sz - 1; i >= 0; i--) w8(second + i, u8(first + i));
		} else {
			for(i := 0; i < sz; i++) w8(second + i, u8(first + i));
		}
	31 =>	# check_arg_count
		na := 0;
		if(fsp > 0) na = frames[fsp - 1].nargs;
		do_branch(ops[0] <= na);
	* =>
		zm_state = ZM_ERR;
		zm_err = sys->sprint("unimplemented VAR %d at 0x%x", opc, pc);
	}
}

exec_ext(eop: int, ops: array of int, nil: int)
{
	case eop {
	2 =>	# log_shift
		sv := u8(pc); pc++;
		pl := s16(ops[1]);
		if(pl >= 0) set_var(sv, (ops[0] << pl) & 16rffff);
		else set_var(sv, (ops[0] & 16rffff) >> (-pl));
	3 =>	# art_shift
		sv := u8(pc); pc++;
		pl := s16(ops[1]);
		if(pl >= 0) set_var(sv, (ops[0] << pl) & 16rffff);
		else set_var(sv, s16(ops[0]) >> (-pl));
	4 => sv := u8(pc); pc++; set_var(sv, 1);			# set_font
	9 => sv := u8(pc); pc++; set_var(sv, -1);			# save_undo (unsupported)
	* => ;
	}
}

deliver_line(line: string)
{
	if(zm_state != ZM_READ) return;
	out_print(line + "\n");
	# Lowercase and write to read_tbuf
	lo := "";
	for(i := 0; i < len line; i++){
		c := line[i];
		if(c >= 'A' && c <= 'Z') c = c - 'A' + 'a';
		lo[i] = c;
	}
	maxc := u8(read_tbuf);
	if(len lo > maxc) lo = lo[0:maxc];
	if(zver <= 4){
		for(i = 0; i < len lo; i++)
			w8(read_tbuf + 1 + i, lo[i]);
		w8(read_tbuf + 1 + len lo, 0);
	} else {
		w8(read_tbuf + 1, len lo);
		for(i = 0; i < len lo; i++)
			w8(read_tbuf + 2 + i, lo[i]);
	}
	if(read_pbuf != 0)
		tokenise_buf(read_tbuf, read_pbuf, 0, 0);
	if(read_store >= 0)
		set_var(read_store, 13);
	zm_state = ZM_RUN;
	zm_run_until_input();
	update_status_bar();
}

# --- Story Loading, Restart, Save/Restore ---

load_story(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil){
		zm_state = ZM_ERR;
		zm_err = sys->sprint("Cannot open %s: %r", path);
		out_print(zm_err + "\n");
		return zm_err;
	}
	(ok, d) := sys->fstat(fd);
	if(ok < 0 || int d.length < 64){
		zm_state = ZM_ERR;
		zm_err = "Invalid story file: " + path;
		out_print(zm_err + "\n");
		return zm_err;
	}
	sz := int d.length;
	orig_mem = array[sz] of byte;
	got := 0;
	while(got < sz){
		n := sys->read(fd, orig_mem[got:], sz - got);
		if(n <= 0) break;
		got += n;
	}
	fd = nil;
	story_path = path;
	zm_restart();
	return nil;
}

zm_restart()
{
	if(orig_mem == nil) return;
	mem = array[len orig_mem] of byte;
	mem[0:] = orig_mem;

	zver      = u8(0);
	himem     = u16(16r04);
	init_pc   = u16(16r06);
	dict_addr = u16(16r08);
	obj_addr  = u16(16r0a);
	glob_addr = u16(16r0c);
	stat_addr = u16(16r0e);
	abbr_addr = u16(16r18);

	# Set standard interpreter capabilities in header
	w8(16r20, 25);	# screen height (lines)
	w8(16r21, 80);	# screen width (chars)

	pc = init_pc;
	esp = 0;
	fsp = 0;
	transcript = "";
	wrap_w = 0;
	doc_scroll = 0;
	status_left = story_path;
	status_right = sys->sprint("Z-Machine v%d", zver);
	zm_err = "";
	zm_state = ZM_RUN;
	zm_run_until_input();
	update_status_bar();
}

sav_path(): string
{
	# Derive filename from story_path
	base := story_path;
	for(i := len base - 1; i >= 0; i--)
		if(base[i] == '/'){ base = base[i+1:]; break; }
	if(sys->stat(ZGAMES_DIR).t0 < 0)
		sys->create(ZGAMES_DIR, Sys->OREAD, Sys->DMDIR | 8r755);
	return ZGAMES_DIR + "/" + base + ".sav";
}

read_sav_line(fd: ref Sys->FD): string
{
	b := array[1] of byte;
	s := "";
	while(sys->read(fd, b, 1) > 0){
		if(b[0] == byte '\n') break;
		s[len s] = int b[0];
	}
	return s;
}

zm_save(): int
{
	if(mem == nil || stat_addr <= 0) return 0;
	sp := sav_path();
	fd := sys->create(sp, Sys->OWRITE, 8r644);
	if(fd == nil){
		out_print("[Save failed: cannot create " + sp + "]\n");
		return 0;
	}
	# Line 1: magic + core VM registers
	hdr := sys->sprint("ZMSAV2 %d %d %d %d %d %d %d %d\n",
		pc, zm_state, read_tbuf, read_pbuf, read_store, esp, fsp, stat_addr);
	sys->write(fd, array of byte hdr, len hdr);

	# Line 2: evaluation stack entries
	es := "";
	for(i := 0; i < esp; i++){
		if(i > 0) es += " ";
		es += sys->sprint("%d", estack[i]);
	}
	es += "\n";
	sys->write(fd, array of byte es, len es);

	# Lines 3..3+fsp-1: call frames
	for(i = 0; i < fsp; i++){
		fr := frames[i];
		fl := sys->sprint("%d %d %d %d %d", fr.ret_pc, fr.store_var, fr.nargs, fr.base_sp, len fr.locals);
		for(k := 0; k < len fr.locals; k++)
			fl += sys->sprint(" %d", fr.locals[k]);
		fl += "\n";
		sys->write(fd, array of byte fl, len fl);
	}

	# Raw dynamic memory
	sys->write(fd, mem[0:stat_addr], stat_addr);
	out_print("[Progress saved to " + sp + "]\n");
	return 1;
}

zm_restore(): int
{
	if(mem == nil || stat_addr <= 0) return 0;
	sp := sav_path();
	fd := sys->open(sp, Sys->OREAD);
	if(fd == nil){
		out_print("[No saved game found at " + sp + "]\n");
		return 0;
	}
	line := read_sav_line(fd);
	(nf, flds) := sys->tokenize(line, " ");
	if(nf < 9 || hd flds != "ZMSAV2"){
		out_print("[Incompatible save file]\n");
		return 0;
	}
	flds = tl flds;
	npc := int hd flds; flds = tl flds;
	nst := int hd flds; flds = tl flds;
	ntb := int hd flds; flds = tl flds;
	npb := int hd flds; flds = tl flds;
	nrs := int hd flds; flds = tl flds;
	nesp := int hd flds; flds = tl flds;
	nfsp := int hd flds; flds = tl flds;
	nsz := int hd flds;
	if(nsz != stat_addr || nesp < 0 || nesp > len estack || nfsp < 0 || nfsp > len frames){
		out_print("[Save file does not match this story]\n");
		return 0;
	}

	# Read eval stack
	eline := read_sav_line(fd);
	(en, eflds) := sys->tokenize(eline, " ");
	if(en < nesp) return 0;
	for(i := 0; i < nesp; i++){
		estack[i] = int hd eflds;
		eflds = tl eflds;
	}

	# Read call frames
	for(i = 0; i < nfsp; i++){
		fline := read_sav_line(fd);
		(fnm, ff) := sys->tokenize(fline, " ");
		if(fnm < 5) return 0;
		rpc := int hd ff; ff = tl ff;
		sv  := int hd ff; ff = tl ff;
		na  := int hd ff; ff = tl ff;
		bsp := int hd ff; ff = tl ff;
		nl  := int hd ff; ff = tl ff;
		locs := array[nl] of int;
		for(k := 0; k < nl && ff != nil; k++){
			locs[k] = int hd ff;
			ff = tl ff;
		}
		frames[i] = ref Frame(rpc, sv, locs, na, bsp);
	}

	# Read dynamic memory
	got := 0;
	while(got < nsz){
		r := sys->read(fd, mem[got:nsz], nsz - got);
		if(r <= 0) break;
		got += r;
	}
	if(got < nsz) return 0;

	pc = npc;
	zm_state = nst;
	read_tbuf = ntb;
	read_pbuf = npb;
	read_store = nrs;
	esp = nesp;
	fsp = nfsp;
	update_status_bar();
	out_print("[Progress restored from " + sp + "]\n");
	return 1;
}

# --- Story Picker ---

is_zfile(name: string): int
{
	n := len name;
	if(n < 4) return 0;
	ext := name[n-3:];
	return ext == ".z3" || ext == ".z4" || ext == ".z5" || ext == ".z8" ||
	       ext == ".Z3" || ext == ".Z5" || ext == ".Z8" ||
	       (n >= 5 && (name[n-4:] == ".dat" || name[n-4:] == ".DAT"));
}

load_dir(dir: string)
{
	if(readdir == nil) return;
	(ds, n) := readdir->init(dir, Readdir->NAME);
	if(n < 0) return;
	cur_dir = dir;
	side_scroll = 0;
	acc: list of ref FileEnt;
	if(dir != "/")
		acc = ref FileEnt("..", 1) :: acc;
	for(i := 0; i < n; i++){
		d := ds[i];
		isdir := (d.mode & Sys->DMDIR) != 0;
		if(isdir) acc = ref FileEnt(d.name, 1) :: acc;
		else if(is_zfile(d.name)) acc = ref FileEnt(d.name, 0) :: acc;
	}
	cnt := len acc;
	file_ents = array[cnt] of ref FileEnt;
	for(i = cnt - 1; i >= 0; i--){ file_ents[i] = hd acc; acc = tl acc; }
}

parent_dir(dir: string): string
{
	if(dir == "/" || dir == "") return "/";
	for(i := len dir - 1; i > 0; i--)
		if(dir[i] == '/') return dir[0:i];
	return "/";
}

# --- eblong.com/infocom/ .z3 Downloader ---

lower_str(s: string): string
{
	out := "";
	for(i := 0; i < len s; i++){
		c := s[i];
		if(c >= 'A' && c <= 'Z') c = c - 'A' + 'a';
		out[i] = c;
	}
	return out;
}

str_contains(hay, needle: string): int
{
	if(needle == "") return 1;
	hl := len hay;
	nl := len needle;
	if(nl > hl) return 0;
	for(i := 0; i <= hl - nl; i++)
		if(hay[i:i+nl] == needle)
			return 1;
	return 0;
}

curl_to_file(url, dest: string): string
{
	fd := sys->create(dest, Sys->OWRITE, 8r644);
	if(fd == nil)
		return sys->sprint("cannot create %s: %r", dest);
	donec := chan of string;
	spawn exec_curl(url, fd, donec);
	err := <-donec;
	fd = nil;
	if(err != nil){
		sys->remove(dest);
		return err;
	}
	return nil;
}

exec_curl(url: string, outfd: ref Sys->FD, donec: chan of string)
{
	sys->pctl(Sys->FORKFD, nil);
	sys->dup(outfd.fd, 1);
	nullfd := sys->open("/dev/null", Sys->OWRITE);
	if(nullfd != nil)
		sys->dup(nullfd.fd, 2);

	oscmd := load Command "/dis/os.dis";
	if(oscmd == nil){
		donec <-= "cannot load /dis/os.dis";
		return;
	}
	args := "os" :: "curl" :: "-sSL" :: "--max-time" :: "25" :: "-A" :: "Inferno64-ZMachine/1.0" :: url :: nil;
	{
		oscmd->init(nil, args);
		donec <-= nil;
	} exception e {
	"fail:*" =>
		donec <-= e;
	}
}

parse_eblong_z3(html: string): array of string
{
	# Extract unique href="gamefiles/*.z3" filenames
	acc: list of string;
	lo := lower_str(html);
	prefix := "href=\"gamefiles/";
	plen := len prefix;
	n := len html;
	pos := 0;
	while(pos + plen < n){
		if(lo[pos:pos+plen] == prefix){
			s := pos + plen;
			e := s;
			while(e < n && html[e] != '"') e++;
			fnm := html[s:e];
			if(len fnm > 3 && lower_str(fnm[len fnm - 3:]) == ".z3"){
				# Deduplicate
				dup := 0;
				for(l := acc; l != nil; l = tl l)
					if(hd l == fnm){ dup = 1; break; }
				if(!dup)
					acc = fnm :: acc;
			}
			pos = e + 1;
			continue;
		}
		pos++;
	}
	cnt := len acc;
	res := array[cnt] of string;
	for(i := cnt - 1; i >= 0; i--){ res[i] = hd acc; acc = tl acc; }
	return res;
}

apply_dl_filter()
{
	q := lower_str(dl_query);
	acc: list of string;
	for(i := 0; i < len dl_all; i++){
		if(str_contains(lower_str(dl_all[i]), q))
			acc = dl_all[i] :: acc;
	}
	cnt := len acc;
	dl_filt = array[cnt] of string;
	for(i = cnt - 1; i >= 0; i--){ dl_filt[i] = hd acc; acc = tl acc; }
	side_scroll = 0;
}

start_eblong_catalog()
{
	dl_loading = 1;
	status_right = "Fetching eblong.com...";
	spawn eblong_catalog_worker();
}

eblong_catalog_worker()
{
	tmp := sys->sprint("/tmp/zm_eblong_%d.html", sys->pctl(0, nil));
	err := curl_to_file(EBLONG_URL, tmp);
	if(err != nil){
		netc <-= ref NetMsg(0, nil, "", err);
		return;
	}
	fd := sys->open(tmp, Sys->OREAD);
	raw := "";
	if(fd != nil){
		buf := array[16384] of byte;
		while((n := sys->read(fd, buf, len buf)) > 0){
			raw += string buf[0:n];
			if(len raw > 250000) break;
		}
		fd = nil;
	}
	sys->remove(tmp);
	zfs := parse_eblong_z3(raw);
	netc <-= ref NetMsg(0, zfs, "", nil);
}

start_eblong_download(fnm: string)
{
	if(dl_loading) return;
	dl_loading = 1;
	status_right = "Downloading " + fnm + "...";
	spawn eblong_download_worker(fnm);
}

eblong_download_worker(fnm: string)
{
	if(sys->stat(ZGAMES_DIR).t0 < 0)
		sys->create(ZGAMES_DIR, Sys->OREAD, Sys->DMDIR | 8r755);
	dest := ZGAMES_DIR + "/" + fnm;
	url := EBLONG_URL + "gamefiles/" + fnm;
	err := curl_to_file(url, dest);
	if(err != nil){
		netc <-= ref NetMsg(1, nil, "", err);
		return;
	}
	netc <-= ref NetMsg(1, nil, dest, nil);
}

handle_net_msg(win: ref Window, msg: ref NetMsg)
{
	dl_loading = 0;
	if(msg.err != nil){
		out_print("[Download error: " + msg.err + "]\n");
		update_status_bar();
		redraw(win);
		return;
	}
	if(msg.kind == 0){
		dl_all = msg.zfiles;
		dl_loaded = 1;
		apply_dl_filter();
		status_right = sys->sprint("%d .z3 files on eblong.com", len dl_all);
		redraw(win);
		return;
	}
	if(msg.kind == 1 && msg.saved_path != ""){
		show_files = 0;
		dl_focus = 0;
		wrap_w = 0;
		load_story(msg.saved_path);
		redraw(win);
	}
}

# --- Word Wrap & Rendering ---

rewrap(maxw: int)
{
	wrap_w = maxw;
	if(maxw < 120) maxw = 120;
	acc: list of string;
	pos := 0;
	n := len transcript;
	while(pos <= n){
		end := pos;
		while(end < n && transcript[end] != '\n') end++;
		para := transcript[pos:end];
		pos = end + 1;

		if(para == ""){
			acc = "" :: acc;
			continue;
		}
		cur := "";
		p := 0;
		pn := len para;
		while(p < pn){
			while(p < pn && para[p] == ' ') p++;
			ws := p;
			while(p < pn && para[p] != ' ') p++;
			word := para[ws:p];
			if(word == "") continue;
			cand := word;
			if(cur != "") cand = cur + " " + word;
			if(f_mono.width(cand) <= maxw){
				cur = cand;
			} else {
				if(cur != "") acc = cur :: acc;
				cur = word;
			}
		}
		if(cur != "") acc = cur :: acc;
	}
	cnt := len acc;
	wrapped = array[cnt] of string;
	for(i := cnt - 1; i >= 0; i--){ wrapped[i] = hd acc; acc = tl acc; }
}

draw_pill(dst: ref Image, x, y: int, label: string, active: int): Rect
{
	pad := 10;
	tw := f_uibd.width(label);
	h := 24;
	w := tw + pad * 2;
	r := Rect((x, y), (x + w, y + h));
	bg := c_barbg;
	fg := c_ink;
	bdr := c_border;
	if(active){ bg = c_accentbg; fg = c_accentfg; bdr = c_accent; }
	dst.draw(r, bg, nil, (0, 0));
	dst.border(r, 1, bdr, (0, 0));
	dst.text((x + pad, y + (h - f_uibd.height) / 2), fg, (0, 0), f_uibd, label);
	return r;
}

clip_text(f: ref Font, s: string, maxw: int): string
{
	if(f.width(s) <= maxw) return s;
	while(len s > 3 && f.width(s + "...") > maxw)
		s = s[0:len s - 1];
	return s + "...";
}

redraw(win: ref Window)
{
	if(win.image == nil) return;
	wr := win.image.r;
	w := wr.dx();
	h := wr.dy();
	if(w < 300 || h < 240) return;

	if(bufimg == nil || bufw != w || bufh != h){
		bufimg = display.newimage(Rect((0, 0), (w, h)), win.image.chans, 0, Draw->White);
		if(bufimg == nil) return;
		bufw = w; bufh = h;
	}

	# Toolbar
	bufimg.draw(Rect((0, 0), (w, BAR_H)), c_barbg, nil, (0, 0));
	bufimg.draw(Rect((0, BAR_H - 1), (w, BAR_H)), c_border, nil, (0, 0));
	by := (BAR_H - 24) / 2;
	r_files_btn = draw_pill(bufimg, 10, by, "Stories", show_files && side_mode == 0);
	r_dl_btn    = draw_pill(bufimg, r_files_btn.max.x + 6, by, "Download", show_files && side_mode == 1);
	r_save      = draw_pill(bufimg, r_dl_btn.max.x + 8, by, "Save", 0);
	r_load      = draw_pill(bufimg, r_save.max.x + 5, by, "Load", 0);
	r_restart   = draw_pill(bufimg, r_load.max.x + 5, by, "Restart", 0);

	th_lbl := "Amber CRT";
	if(dark_theme) th_lbl = "Parchment";
	tw_th := f_uibd.width(th_lbl) + 20;
	tw_zp := f_uibd.width("+") + 20;
	tw_zm := f_uibd.width("-") + 20;
	r_theme  = draw_pill(bufimg, w - 10 - tw_th, by, th_lbl, 0);
	r_zplus  = draw_pill(bufimg, r_theme.min.x - 6 - tw_zp, by, "+", 0);
	r_zminus = draw_pill(bufimg, r_zplus.min.x - 4 - tw_zm, by, "-", 0);

	hdr := sys->sprint("v%d", zver);
	if(r_zminus.min.x - r_restart.max.x > f_uibd.width(hdr) + 18)
		bufimg.text((r_restart.max.x + 10, (BAR_H - f_uibd.height) / 2), c_muted, (0, 0), f_uibd, hdr);

	# Classic Infocom Reverse-Video Status Line
	sty := BAR_H;
	bufimg.draw(Rect((0, sty), (w, sty + STATUS_H)), c_statbg, nil, (0, 0));
	bufimg.text((14, sty + (STATUS_H - f_uibd.height) / 2), c_statfg, (0, 0), f_uibd, status_left);
	srw := f_uibd.width(status_right);
	bufimg.text((w - srw - 14, sty + (STATUS_H - f_uibd.height) / 2), c_statfg, (0, 0), f_uibd, status_right);

	top_y := BAR_H + STATUS_H;
	bot_y := h - INPUT_H;
	main_x0 := 0;

	r_q_built = Rect((0,0),(0,0));
	r_q_zgames = Rect((0,0),(0,0));
	r_q_root = Rect((0,0),(0,0));
	r_dl_filter = Rect((0,0),(0,0));

	if(show_files){
		side_w = 260;
		main_x0 = side_w;
		bufimg.draw(Rect((0, top_y), (side_w, h)), c_sidebg, nil, (0, 0));
		bufimg.draw(Rect((side_w - 1, top_y), (side_w, h)), c_border, nil, (0, 0));

		qy := top_y + 8;
		if(side_mode == 0){
			r_q_built  = draw_pill(bufimg, 8, qy, "Built-in", cur_dir == "/lib/zmachine");
			r_q_zgames = draw_pill(bufimg, r_q_built.max.x + 4, qy, "zgames", cur_dir == ZGAMES_DIR);
			r_q_root   = draw_pill(bufimg, r_q_zgames.max.x + 4, qy, "/", cur_dir == "/");

			ly0 := qy + 32;
			bufimg.draw(Rect((0, ly0 - 2), (side_w - 1, ly0 - 1)), c_border, nil, (0, 0));
			ly := ly0 - side_scroll;
			for(i := 0; i < len file_ents; i++){
				fe := file_ents[i];
				if(ly >= ly0 && ly + 26 <= h){
					bufimg.draw(Rect((8, ly + 25), (side_w - 8, ly + 26)), c_subbdr, nil, (0, 0));
					lbl := fe.name;
					fg := c_ink;
					if(fe.is_dir){ lbl += "/"; fg = c_accent; }
					bufimg.text((10, ly + 5), fg, (0, 0), f_sm, clip_text(f_sm, lbl, side_w - 20));
				}
				ly += 26;
			}
		} else {
			r_dl_filter = Rect((8, qy), (side_w - 10, qy + 24));
			bufimg.draw(r_dl_filter, c_inbg, nil, (0, 0));
			fbdr := c_border;
			if(dl_focus) fbdr = c_accent;
			bufimg.border(r_dl_filter, 1, fbdr, (0, 0));
			ft := dl_query;
			ffg := c_ink;
			if(ft == "" && !dl_focus){ ft = "Filter eblong.com .z3..."; ffg = c_muted; }
			else if(dl_focus){ ft += "|"; }
			bufimg.text((14, qy + (24 - f_sm.height) / 2), ffg, (0, 0), f_sm, clip_text(f_sm, ft, r_dl_filter.dx() - 10));

			ly0 := qy + 32;
			bufimg.draw(Rect((0, ly0 - 2), (side_w - 1, ly0 - 1)), c_border, nil, (0, 0));
			if(dl_loading && len dl_filt == 0){
				bufimg.text((10, ly0 + 10), c_muted, (0, 0), f_sm, "Loading eblong.com/infocom/...");
			} else {
				ly := ly0 - side_scroll;
				for(i := 0; i < len dl_filt; i++){
					if(ly >= ly0 && ly + 26 <= h){
						bufimg.draw(Rect((8, ly + 25), (side_w - 8, ly + 26)), c_subbdr, nil, (0, 0));
						bufimg.text((10, ly + 5), c_ink, (0, 0), f_sm, clip_text(f_sm, dl_filt[i], side_w - 20));
					}
					ly += 26;
				}
			}
		}
	}

	# Transcript area
	bufimg.draw(Rect((main_x0, top_y), (w, bot_y)), c_bg, nil, (0, 0));
	pane_w := w - main_x0 - 32;
	if(wrap_w != pane_w)
		rewrap(pane_w);

	lh := f_mono.height + 5;
	total_h := len wrapped * lh + 20;
	vis_h := bot_y - top_y;
	max_s := total_h - vis_h;
	if(max_s < 0) max_s = 0;
	if(auto_scroll){ doc_scroll = max_s; auto_scroll = 0; }
	if(doc_scroll > max_s) doc_scroll = max_s;
	if(doc_scroll < 0) doc_scroll = 0;

	dy := top_y + 10 - doc_scroll;
	for(i := 0; i < len wrapped; i++){
		if(dy >= top_y && dy + lh <= bot_y)
			bufimg.text((main_x0 + 16, dy), c_ink, (0, 0), f_mono, wrapped[i]);
		dy += lh;
	}

	# Input prompt bar at bottom
	bufimg.draw(Rect((main_x0, bot_y), (w, h)), c_inbg, nil, (0, 0));
	bufimg.draw(Rect((main_x0, bot_y), (w, bot_y + 2)), c_inbdr, nil, (0, 0));
	prompt := "> " + input_buf + "_";
	if(zm_state == ZM_HALT) prompt = "[Story ended — click Restart or Stories]";
	else if(zm_state == ZM_ERR) prompt = "[VM Error: " + zm_err + "]";
	bufimg.text((main_x0 + 14, bot_y + (INPUT_H - f_mono.height) / 2), c_ink, (0, 0), f_mono, prompt);

	win.image.draw(wr, bufimg, nil, (0, 0));
	display.image.flush(Draw->Flushnow);
}

# --- Input Handling ---

in_rect(p: Point, r: Rect): int
{
	return p.x >= r.min.x && p.x < r.max.x && p.y >= r.min.y && p.y < r.max.y;
}

handle_click(win: ref Window, screen_pt: Point)
{
	local := screen_pt.sub(win.image.r.min);
	if(local.y < BAR_H){
		dl_focus = 0;
		if(in_rect(local, r_files_btn)){
			if(show_files && side_mode == 0) show_files = 0;
			else { show_files = 1; side_mode = 0; side_scroll = 0; }
			wrap_w = 0; redraw(win); return;
		}
		if(in_rect(local, r_dl_btn)){
			if(show_files && side_mode == 1) show_files = 0;
			else {
				show_files = 1; side_mode = 1; side_scroll = 0;
				if(!dl_loaded && !dl_loading) start_eblong_catalog();
			}
			wrap_w = 0; redraw(win); return;
		}
		if(in_rect(local, r_save)){ zm_save(); redraw(win); return; }
		if(in_rect(local, r_load)){ zm_restore(); redraw(win); return; }
		if(in_rect(local, r_restart)){ zm_restart(); redraw(win); return; }
		if(in_rect(local, r_zminus)){
			if(font_idx > 0){ font_idx--; f_mono = f_monos[font_idx]; wrap_w = 0; auto_scroll = 1; redraw(win); }
			return;
		}
		if(in_rect(local, r_zplus)){
			if(font_idx < len f_monos - 1){ font_idx++; f_mono = f_monos[font_idx]; wrap_w = 0; auto_scroll = 1; redraw(win); }
			return;
		}
		if(in_rect(local, r_theme)){ apply_theme(!dark_theme); redraw(win); return; }
		return;
	}
	if(show_files && local.x < side_w){
		if(side_mode == 0){
			dl_focus = 0;
			if(in_rect(local, r_q_built)){ load_dir("/lib/zmachine"); redraw(win); return; }
			if(in_rect(local, r_q_zgames)){
				if(sys->stat(ZGAMES_DIR).t0 < 0)
					sys->create(ZGAMES_DIR, Sys->OREAD, Sys->DMDIR | 8r755);
				load_dir(ZGAMES_DIR); redraw(win); return;
			}
			if(in_rect(local, r_q_root)){ load_dir("/"); redraw(win); return; }
			ly0 := BAR_H + STATUS_H + 8 + 32;
			if(local.y >= ly0){
				idx := (local.y - ly0 + side_scroll) / 26;
				if(idx >= 0 && idx < len file_ents){
					fe := file_ents[idx];
					if(fe.name == ".."){
						load_dir(parent_dir(cur_dir));
					} else {
						np := cur_dir + "/" + fe.name;
						if(cur_dir == "/") np = "/" + fe.name;
						if(fe.is_dir) load_dir(np);
						else { load_story(np); show_files = 0; wrap_w = 0; }
					}
					redraw(win);
				}
			}
		} else {
			if(in_rect(local, r_dl_filter)){
				dl_focus = 1; redraw(win); return;
			}
			dl_focus = 0;
			ly0 := BAR_H + STATUS_H + 8 + 32;
			if(local.y >= ly0){
				idx := (local.y - ly0 + side_scroll) / 26;
				if(idx >= 0 && idx < len dl_filt){
					start_eblong_download(dl_filt[idx]);
					redraw(win);
				}
			}
		}
	} else {
		dl_focus = 0;
		redraw(win);
	}
}

handle_wheel(win: ref Window, screen_pt: Point, dir: int)
{
	local := screen_pt.sub(win.image.r.min);
	if(show_files && local.x < side_w){
		side_scroll += dir * 52;
		if(side_scroll < 0) side_scroll = 0;
	} else {
		doc_scroll += dir * 72;
		if(doc_scroll < 0) doc_scroll = 0;
	}
	redraw(win);
}

handle_key(win: ref Window, k: int)
{
	if(k == 17) exit;	# Ctrl+Q

	if(dl_focus){
		if(k == Keyboard->Esc || k == '\n' || k == '\r'){
			dl_focus = 0; redraw(win); return;
		}
		if(k == 8 || k == 127){
			if(len dl_query > 0){ dl_query = dl_query[0:len dl_query - 1]; apply_dl_filter(); }
			redraw(win); return;
		}
		if(k == 21){ dl_query = ""; apply_dl_filter(); redraw(win); return; }
		if(k >= 32 && k < 127 && len dl_query < 30){
			dl_query[len dl_query] = k;
			apply_dl_filter();
			redraw(win);
		}
		return;
	}

	if(zm_state == ZM_READCHAR){
		if(read_store >= 0) set_var(read_store, k & 16rff);
		zm_state = ZM_RUN;
		zm_run_until_input();
		update_status_bar();
		redraw(win);
		return;
	}

	if(k == Keyboard->Pgup){ doc_scroll -= 240; if(doc_scroll < 0) doc_scroll = 0; redraw(win); return; }
	if(k == Keyboard->Pgdown){ doc_scroll += 240; redraw(win); return; }

	if(k == Keyboard->Up){
		if(hist_pos > 0){ hist_pos--; input_buf = cmd_hist[hist_pos]; redraw(win); }
		return;
	}
	if(k == Keyboard->Down){
		if(hist_pos < n_hist - 1){ hist_pos++; input_buf = cmd_hist[hist_pos]; }
		else { hist_pos = n_hist; input_buf = ""; }
		redraw(win);
		return;
	}
	if(k == '\n' || k == '\r'){
		cmd := input_buf;
		input_buf = "";
		if(cmd != ""){
			if(n_hist < len cmd_hist){ cmd_hist[n_hist++] = cmd; }
			else {
				for(i := 1; i < len cmd_hist; i++) cmd_hist[i-1] = cmd_hist[i];
				cmd_hist[len cmd_hist - 1] = cmd;
			}
			hist_pos = n_hist;
		}
		deliver_line(cmd);
		redraw(win);
		return;
	}
	if(k == 8 || k == 127){
		if(len input_buf > 0) input_buf = input_buf[0:len input_buf - 1];
		redraw(win);
		return;
	}
	if(k == 21){ input_buf = ""; redraw(win); return; }
	if(k >= 32 && k < 127 && len input_buf < 80){
		input_buf[len input_buf] = k;
		redraw(win);
	}
}

# --- CLI Self-Test (-t) ---

run_selftest()
{
	err := load_story(DEFAULT_STORY);
	if(err != nil || zm_state != ZM_READ){
		sys->fprint(sys->fildes(2), "FAIL load_story: %s (state=%d)\n", err, zm_state);
		raise "fail:test";
	}
	deliver_line("help");		# verify parentheses/A2 ZSCII decoding
	deliver_line("take");		# takes brass lantern (+10)
	if(!zm_save()){
		sys->fprint(sys->fildes(2), "FAIL zm_save\n");
		raise "fail:test";
	}
	deliver_line("go east");	# moves to Great Hall
	deliver_line("north");		# moves to Archive Vault
	deliver_line("take");		# takes silver key (+10)
	deliver_line("score");		# score should be 20
	if(zm_state != ZM_READ || u16(glob_addr + 2) != 20 || obj_get_parent(5) != 8 || obj_get_parent(6) != 8){
		sys->fprint(sys->fildes(2), "FAIL playthrough: state=%d err=%s score=%d obj5=%d obj6=%d\n",
			zm_state, zm_err, u16(glob_addr + 2), obj_get_parent(5), obj_get_parent(6));
		raise "fail:test";
	}
	# Restore back to score=10, West of Tower (room=1, obj6 still in room 3)
	if(!zm_restore() || u16(glob_addr) != 1 || u16(glob_addr + 2) != 10 || obj_get_parent(6) != 3){
		sys->fprint(sys->fildes(2), "FAIL zm_restore: room=%d score=%d obj6=%d\n",
			u16(glob_addr), u16(glob_addr + 2), obj_get_parent(6));
		raise "fail:test";
	}
	sys->remove(sav_path());
	deliver_line("quit");
	if(zm_state != ZM_HALT){
		sys->fprint(sys->fildes(2), "FAIL quit did not halt (state=%d)\n", zm_state);
		raise "fail:test";
	}

	# Verify live eblong.com/infocom/ .z3 catalog parsing
	tmp := "/tmp/zm_eblong_test.html";
	cerr := curl_to_file(EBLONG_URL, tmp);
	if(cerr != nil){
		sys->fprint(sys->fildes(2), "FAIL eblong fetch: %s\n", cerr);
		raise "fail:test";
	}
	fd := sys->open(tmp, Sys->OREAD);
	raw := "";
	if(fd != nil){
		buf := array[16384] of byte;
		while((n := sys->read(fd, buf, len buf)) > 0){
			raw += string buf[0:n];
			if(len raw > 250000) break;
		}
		fd = nil;
	}
	sys->remove(tmp);
	zfs := parse_eblong_z3(raw);
	if(len zfs < 50){
		sys->fprint(sys->fildes(2), "FAIL eblong parse: got %d .z3 files\n", len zfs);
		raise "fail:test";
	}

	sys->print("wm/zmachine -t: OK (Z-Machine v3 playthrough [score=20] + eblong.com live catalog [%d .z3 files] verified)\n", len zfs);
}
