# Gui implementation for running under wm (tk window manager)
implement Gui;

include "common.m";
include "tk.m";
include "tkclient.m";
include "keyboard.m";
include "httpget.m";
	httpget: Httpget;

include "dialog.m";
	dialog: Dialog;

sys: Sys;

D: Draw;
	Font,Point, Rect, Image, Screen, Display: import D;

CU: CharonUtils;

E: Events;
	Event: import E;

tk: Tk;

tkclient: Tkclient;

WINDOW, CTLS, PROG, STATUS, BORDER, EXIT: con 1 << iota;
REQD: con ~0;

FONT_UI: con "/fonts/vera/vera/vera.14.font";
FONT_SM: con "/fonts/vera/vera/vera.12.font";
BOOKMARKS_FILE: con "/usr/inferno/lib/bookmarks.html";
READER_FILE: con "/tmp/charon_reader.html";

cfg := array[] of {
	(REQD,	"entry .ctlf.url -bg #ffffff -fg #09090b -bd 1 -relief sunken -font " + FONT_UI),
	(REQD,	"button .ctlf.back -bd 1 -relief raised -bg #f4f4f5 -fg #a1a1aa -padx 7 -pady 3 -command {send gctl back} -state disabled -text {Back} -font " + FONT_UI),
	(REQD,	"button .ctlf.fwd -bd 1 -relief raised -bg #f4f4f5 -fg #a1a1aa -padx 7 -pady 3 -command {send gctl fwd} -state disabled -text {Next} -font " + FONT_UI),
	(REQD,	"button .ctlf.reload -bd 1 -relief raised -bg #ffffff -fg #09090b -activebackground #dbeafe -activeforeground #2563eb -padx 7 -pady 3 -command {send gctl reload} -text {Reload} -font " + FONT_UI),
	(REQD,	"button .ctlf.stop -bd 1 -relief raised -bg #f4f4f5 -fg #a1a1aa -padx 7 -pady 3 -command {send gctl stop} -state disabled -text {Stop} -font " + FONT_UI),
	(REQD,	"button .ctlf.home -bd 1 -relief raised -bg #ffffff -fg #09090b -activebackground #dbeafe -activeforeground #2563eb -padx 7 -pady 3 -command {send gctl home} -text {Home} -font " + FONT_UI),
	(REQD,	"button .ctlf.go -bd 1 -relief raised -bg #2563eb -fg #ffffff -activebackground #1d4ed8 -activeforeground #ffffff -padx 9 -pady 3 -command {send gctl go} -text {Go} -font " + FONT_UI),
	(REQD,	"button .ctlf.reader -bd 1 -relief raised -bg #ffffff -fg #09090b -activebackground #dbeafe -activeforeground #2563eb -padx 7 -pady 3 -command {send gctl reader} -text {Reader} -font " + FONT_UI),
	(REQD,	"button .ctlf.bm -bd 1 -relief raised -bg #ffffff -fg #09090b -activebackground #fef3c7 -activeforeground #b45309 -padx 7 -pady 3 -command {send gctl bookmark} -text {Save} -font " + FONT_UI),
	(REQD,	"button .ctlf.marks -bd 1 -relief raised -bg #ffffff -fg #09090b -activebackground #dbeafe -activeforeground #2563eb -padx 7 -pady 3 -command {send gctl marks} -text {Marks} -font " + FONT_UI),
	(REQD,	"label .status.status -bd 0 -bg #f4f4f5 -fg #71717a -font " + FONT_SM + " -padx 8 -pady 4 -anchor w"),
	(REQD,	"button .ctlf.exit -bd 1 -relief raised -bitmap exit.bit -command {send wm_title exit}"),
	(REQD,	"frame .f -bd 0 -bg #ffffff"),
	(BORDER,	".f configure -bd 0"),
	(CTLS|EXIT,	"frame .ctlf -bg #f8fafc -bd 4 -height 38"),
	(CTLS|EXIT,	"frame .ctlsep -bg #d4d4d8 -height 1"),
	(STATUS,	"frame .status -bd 0 -bg #f4f4f5 -height 28"),
	(STATUS,	"frame .statussep -bg #d4d4d8 -height 1"),
	(STATUS,	"button .status.snarf -text {Copy} -bd 1 -relief raised -bg #ffffff -fg #09090b -padx 6 -pady 2 -command {send gctl snarfstatus} -font " + FONT_SM),
	(CTLS,		"frame .findf -bg #f8fafc -bd 3 -height 34"),
	(CTLS,		"label .findf.l -text {Find:} -bg #f8fafc -fg #71717a -font " + FONT_SM + " -padx 6"),
	(CTLS,		"entry .findf.q -bg #ffffff -fg #09090b -bd 1 -relief sunken -font " + FONT_UI + " -width 220"),
	(CTLS,		"button .findf.next -text {Next} -bd 1 -relief raised -bg #2563eb -fg #ffffff -padx 8 -pady 2 -command {send gctl findnext} -font " + FONT_SM),
	(CTLS,		"button .findf.close -text {Close} -bd 1 -relief raised -bg #ffffff -fg #09090b -padx 6 -pady 2 -command {send gctl findclose} -font " + FONT_SM),
	(CTLS,		"pack .findf.l .findf.q .findf.next .findf.close -side left -padx 3 -pady 2"),
	(CTLS,		"pack propagate .findf 0"),
	(CTLS,		"bind .findf.q <Key-\n> {send gctl findnext}"),
	(CTLS,		"bind .findf.q <Key-\u001b> {send gctl findclose}"),

	(CTLS,	"bind .ctlf.url <Key-\n> {send gctl go}"),
	(CTLS,	"bind .ctlf.url <Key-\u0003> {send gctl copyurl}"),
	(CTLS,	"bind .ctlf.url <Key-\u0016> {send gctl pasteurl}"),

	(CTLS,	"pack .ctlf.back .ctlf.fwd .ctlf.reload .ctlf.stop .ctlf.home -side left -padx 2 -pady 2"),
	(CTLS,	"pack .ctlf.url -side left -padx 6 -pady 2 -fill x -expand 1"),
	(CTLS,	"pack .ctlf.go .ctlf.reader .ctlf.bm .ctlf.marks -side left -padx 2 -pady 2"),
	(EXIT,	"pack .ctlf.exit -side right -anchor e"),
	(CTLS|EXIT,	"pack .ctlf -side top -fill x"),
	(CTLS|EXIT,	"pack .ctlsep -side top -fill x"),
	(REQD,	"pack .f -side top -fill both -expand 1"),
	(STATUS,	"pack .status.snarf -side right -padx 6 -pady 2"),
	(STATUS,	"pack .status.status -side left -fill x -expand 1"),
	(STATUS,	"pack .statussep -side top -fill x"),
	(STATUS,	"pack .status -side bottom -fill x"),
	(CTLS|EXIT,	"pack propagate .ctlf 0"),
	(STATUS,	"pack propagate .status 0"),
};

framebinds := array[] of {
	"bind .f <Key> {send gctl k %s}",
	"bind .f <FocusOut> {send gctl focusout}",
	"bind .f <ButtonPress-1> {grab set .f;send gctl b1p %X %Y}",
	"bind .f <Double-ButtonPress-1> {send gctl b1p %X %Y}",
	"bind .f <ButtonRelease-1> {grab release .f;send gctl b1r %X %Y}",
	"bind .f <Motion-Button-1> {send gctl b1d %X %Y}",
	"bind .f <ButtonPress-2> {send gctl b2p %X %Y}",
	"bind .f <Double-ButtonPress-2> {send gctl b2p %X %Y}",
	"bind .f <ButtonRelease-2> {send gctl b2r %X %Y}",
	"bind .f <Motion-Button-2> {send gctl b2d %X %Y}",
	"bind .f <ButtonPress-3> {send gctl b3p %X %Y}",
	"bind .f <Double-ButtonPress-3> {send gctl b3p %X %Y}",
	"bind .f <ButtonRelease-3> {send gctl b3r %X %Y}",
	"bind .f <Motion-Button-3> {send gctl b3d %X %Y}",
	"bind .f <Motion> {send gctl m %X %Y}",
};

tktop: ref Tk->Toplevel;
mousegrabbed := 0;
offset: Point;
ZP: con Point(0,0);
popup: ref Popup;
popuptk: ref Tk->Toplevel;
gctl: chan of string;
drawctxt: ref Draw->Context;

realwin: ref Draw->Image;
mask: ref Draw->Image;

init(ctxt: ref Draw->Context, cu: CharonUtils): ref Draw->Context
{
	sys = load Sys Sys->PATH;
	D = load Draw Draw->PATH;
	CU = cu;
	E = cu->E;
	tk = load Tk Tk->PATH;
	tkclient = load Tkclient Tkclient->PATH;
	if(tkclient == nil)
		raise sys->sprint("EXInternal: can't load module Tkclient: %r");
	tkclient->init();

	wmctl: chan of string;
	buttons := parsebuttons((CU->config).buttons);
	winopts := parsewinopts((CU->config).framework);

	(tktop, wmctl) = tkclient->toplevel(ctxt, "", (CU->config).wintitle, buttons);

	ctxt = tktop.ctxt.ctxt;
	drawctxt = ctxt;
	display = ctxt.display;

	gctl = chan of string;
	tk->namechan(tktop, gctl, "gctl");
	tk->cmd(tktop, "pack propagate . 0");
	filtertkcmds(tktop, winopts, cfg);
	tkcmds(tktop, framebinds);
	w := (CU->config).defaultwidth;
	h := (CU->config).defaultheight;
	sr := display.image.r;
	if(w > sr.dx() - 60) w = sr.dx() - 60;
	if(h > sr.dy() - 80) h = sr.dy() - 80;
	if(w < 640) w = 640;
	if(h < 420) h = 420;
	tk->cmd(tktop, ". configure -width " + string w + " -height " + string h);
	tk->cmd(tktop, "update");
	tkclient->onscreen(tktop, nil);
	tkclient->startinput(tktop, "kbd"::"ptr"::nil);
	makewins();
	mask = display.opaque;
	progress = chan of Progressmsg;
	pidc := chan of int;
	spawn progmon(pidc);
	<- pidc;
	spawn evhandle(tktop, wmctl, E->evchan);
	return ctxt;
}

parsebuttons(s: string): int
{
	b := 0;
	(nil, toks) := sys->tokenize(s, ",");
	for (;toks != nil; toks = tl toks) {
		case hd toks {
		"help" =>
			b |= Tkclient->Help;
		"resize" =>
			b |= Tkclient->Resize;
		"hide" =>
			b |= Tkclient->Hide;
		"plain" =>
			b = Tkclient->Plain;
		}
	}
	return b | Tkclient->Help;
}

parsewinopts(s: string): int
{
	b := WINDOW;
	(nil, toks) := sys->tokenize(s, ",");
	for (;toks != nil; toks = tl toks) {
		case hd toks {
		"status" =>
			b |= STATUS;
		"controls" or "ctls" =>
			b |= CTLS;
		"progress" or "prog" =>
			b |= PROG;
		"border" =>
			b |= BORDER;
		"exit" =>
			b |= EXIT;
		"all" =>
			# note: "all" doesn't include 'EXIT' !
			b |= WINDOW | STATUS | CTLS | PROG | BORDER;
		}
	}
	return b;
}

filtertkcmds(top: ref Tk->Toplevel, filter: int, cmds: array of (int, string))
{
	for (i := 0; i < len cmds; i++) {
		(val, cmd) := cmds[i];
		if (val & filter) {
			if ((e := tk->cmd(top, cmd)) != nil && e[0] == '!')
				sys->print("tk error on '%s': %s\n", cmd, e);
		}
	}
}

tkcmds(top: ref Tk->Toplevel, cmds: array of string)
{
	for (i := 0; i < len cmds; i++)
		if ((e := tk->cmd(top, cmds[i])) != nil && e[0] == '!')
			sys->print("tk error on '%s': %s\n", cmds[i], e);
}

clientr(t: ref Tk->Toplevel, wname: string): Rect
{
	bd := int tk->cmd(t, wname + " cget -borderwidth");
	x := bd + int tk->cmd(t, wname + " cget -actx");
	y := bd + int tk->cmd(t, wname + " cget -acty");
	w := int tk->cmd(t, wname + " cget -actwidth");
	h := int tk->cmd(t, wname + " cget -actheight");
	return Rect((x,y),(x+w,y+h));
}

progmon(pidc: chan of int)
{
	pidc <-= sys->pctl(0, nil);
	for (;;) {
		msg := <- progress;
#prprog(msg);
		# just handle stop button for now
		if (msg.bsid == -1) {
			case (msg.state) {
			Pstart =>	stopbutton(1);
			* =>		stopbutton(0);
			}
		}
	}
}

st2s := array [] of {
	Punused => "unused",
	Pstart => "start",
	Pconnected => "connected",
	Psslconnected => "sslconnected",
	Phavehdr => "havehdr",
	Phavedata => "havedata",
	Pdone => "done",
	Perr => "error",
	Paborted => "aborted",
};

prprog(m:Progressmsg)
{
	sys->print("%d %s %d%% %s\n", m.bsid, st2s[m.state], m.pcnt, m.s);
}


r2s(r: Rect): string
{
	return sys->sprint("%d %d %d %d", r.min.x, r.min.y, r.max.x, r.max.y);
}

winpos(t: ref Tk->Toplevel): Point
{
	return (int tk->cmd(t, ". cget -actx"), int tk->cmd(t, ". cget -acty"));
}

evhandle(t: ref Tk->Toplevel, wmctl: chan of string, evchan: chan of ref Event)
{
	lastb := 0;
	readerc := chan of (string, string, string);	# (fileurl, title, err)
	reader_src := "";
	for(;;) {
		ev: ref Event = nil;
		dismisspopup := 1;
		alt {
		(rurl, rtitle, rerr) := <-readerc =>
			tk->cmd(tktop, ".ctlf.reader configure -text {Reader} -bg #ffffff -fg #09090b; update");
			if(rerr != nil){
				setstatus("Reader error: " + rerr);
			}else{
				setstatus("Reader: " + rtitle);
				ev = ref Event.Ego(rurl, nil, 0, E->EGnormal);
			}
		s := <-gctl =>
			(nil, l) := sys->tokenize(s, " ");
			case hd l {
			"focusout" =>
				ev = ref Event.Elostfocus;
			"b1p" or "b1r" or "b1d" or 
			"b2p" or "b2r" or "b2d" or 
			"b3p" or "b3r" or "b3d" or 
			"m" =>
				l = tl l;
				pt := Point(int hd l, int hd tl l);
				pt = pt.sub(offset);
				mtype := s2mtype(s);
				dismisspopup = 0;
				if(mtype == E->Mlbuttondown) {
					tk->cmd(t, "focus .f");
					pu := popup;
					if (pu != nil && !pu.r.contains(pt))
						dismisspopup = 1;
					pu = nil;
				}
				ev = ref Event.Emouse(pt, mtype);
			"k" =>
				dismisspopup = 0;
				k := int hd tl l;
				if(k != 0)
					ev = ref Event.Ekey(k);
			"back" =>
				ev = ref Event.Eback;
			"stop" =>
				ev = ref Event.Estop;
			"fwd" =>
				ev = ref Event.Efwd;
			"reload" =>
				ev = ref Event.Ego(nil, nil, 0, E->EGreload);
			"home" =>
				ev = ref Event.Ego((CU->config).homeurl, nil, 0, E->EGnormal);
			"marks" =>
				ensure_bookmarks();
				ev = ref Event.Ego("file:" + BOOKMARKS_FILE, nil, 0, E->EGnormal);
			"bookmark" =>
				url := trim_s(tk->cmd(tktop, ".ctlf.url get"));
				if(url == "file:" + READER_FILE && reader_src != "")
					url = reader_src;
				if(url != ""){
					berr := save_bookmark(url);
					if(berr != nil)
						setstatus("Bookmark error: " + berr);
					else
						setstatus("Bookmarked: " + url);
				}
			"reader" =>
				url := trim_s(tk->cmd(tktop, ".ctlf.url get"));
				if(url == "file:" + READER_FILE && reader_src != ""){
					ev = ref Event.Ego(reader_src, nil, 0, E->EGnormal);
					reader_src = "";
				}else if(url != ""){
					nurl := normalize_url(url);
					if(len nurl >= 4 && nurl[0:4] == "http"){
						reader_src = nurl;
						tk->cmd(tktop, ".ctlf.reader configure -text {Reading...} -bg #dbeafe -fg #2563eb; update");
						setstatus("Reader: fetching " + nurl + "...");
						spawn reader_worker(nurl, readerc);
					}else{
						setstatus("Reader works on http:// and https:// URLs");
					}
				}
			"go" =>
				url := normalize_url(tk->cmd(tktop, ".ctlf.url get"));
				if (url != nil && url != "")
					ev = ref Event.Ego(url, nil, 0, E->EGnormal);
			"findnext" =>
				q := trim_s(tk->cmd(tktop, ".findf.q get"));
				if(q != "")
					ev = ref Event.Ego("find:" + q, nil, 0, E->EGnormal);
			"findclose" =>
				tk->cmd(tktop, "pack forget .findf; focus .f; update");
				if(realwin != nil && mainwin != nil)
					flush(mainwin.r);
			"copyurl" =>
				url := tk->cmd(tktop, ".ctlf.url get");
				snarfput(url);
			"pasteurl" =>
				url := tk->quote(tkclient->snarfget());
				tk->cmd(tktop, ".ctlf.url delete 0 end");
				tk->cmd(tktop, ".ctlf.url insert end " + url);
				tk->cmd(tktop, "update");
			"snarfstatus" =>
				url := tk->cmd(tktop, ".status.status cget -text");
				tkclient->snarfput(url);
			}
		s := <-t.ctxt.ctl or
		s = <-t.wreq or
		s = <-wmctl =>
			case s {
			"exit" =>
				hidewins();
				ev = ref Event.Equit(0);
			"task" =>
				if (cancelpopup())
					evchan <-= ref Event.Edismisspopup;
				tkclient->wmctl(t, s);
				if(tktop.image == nil)
					realwin = nil;
			"help" =>
				ev = ref Event.Ego((CU->config).helpurl, nil, 0, E->EGnormal);
			* =>
				if (s[0] == '!' && cancelpopup())
					evchan <-= ref Event.Edismisspopup;
				oldimg := t.image;
				e := tkclient->wmctl(t, s);
				if(s[0] == '!' && e == nil){
					if(t.image != oldimg){
						oldimg = nil;
						makewins();
						ev = ref Event.Ereshape(mainwin.r);
					}
					offset = tk->rect(tktop, ".f", 0).min;
				}
			}
		s := <-t.ctxt.kbd =>
			if(s == 17){	# Ctrl+Q: Quit
				hidewins();
				ev = ref Event.Equit(0);
			}else if(s == 6){	# Ctrl+F: Find in page
				tk->cmd(t, "pack .findf -side bottom -before .status -fill x; focus .findf.q; .findf.q selection range 0 end; update");
				if(realwin != nil && mainwin != nil)
					flush(mainwin.r);
			}else if(s == 12){	# Ctrl+L: Focus URL bar
				tk->cmd(t, "focus .ctlf.url; .ctlf.url selection range 0 end; update");
			}else if(s == 18){	# Ctrl+R: Reload
				ev = ref Event.Ego(nil, nil, 0, E->EGreload);
			}else if(s == (Keyboard->APP | Keyboard->Left)){
				ev = ref Event.Eback;
			}else if(s == (Keyboard->APP | Keyboard->Right)){
				ev = ref Event.Efwd;
			}else if(s == (Keyboard->APP | 'c')){	# Cmd/Alt+C: Copy URL
				url := tk->cmd(tktop, ".ctlf.url get");
				snarfput(url);
			}else if(s == (Keyboard->APP | 'v')){	# Cmd/Alt+V: Paste URL
				url := tk->quote(tkclient->snarfget());
				tk->cmd(tktop, ".ctlf.url delete 0 end");
				tk->cmd(tktop, ".ctlf.url insert end " + url);
				tk->cmd(tktop, "focus .ctlf.url; update");
			}else{
				tk->keyboard(t, s);
			}
		s := <-t.ctxt.ptr =>
			if((s.buttons & 8) && !(lastb & 8)){
				for(wi := 0; wi < 3; wi++)
					evchan <-= ref Event.Ekey(E->Kaup);
			}else if((s.buttons & 16) && !(lastb & 16)){
				for(wi := 0; wi < 3; wi++)
					evchan <-= ref Event.Ekey(E->Kadown);
			}else{
				tk->pointer(t, *s);
			}
			lastb = s.buttons;
		}
		if (dismisspopup) {
			if (cancelpopup()) {
				evchan <-= ref Event.Edismisspopup;
			}
		}
		if (ev != nil)
			evchan <-= ev;
	}
}

s2mtype(s: string): int
{
	mtype := E->Mmove;
	if(s[0] == 'm')
		mtype = E->Mmove;
	else {
		case s[1] {
		'1' =>
			case s[2] {
			'p' => mtype = E->Mlbuttondown;
			'r' => mtype = E->Mlbuttonup;
			'd' => mtype = E->Mldrag;
			}
		'2' =>
			case s[2] {
			'p' => mtype = E->Mmbuttondown;
			'r' => mtype = E->Mmbuttonup;
			'd' => mtype = E->Mmdrag;
			}
		'3' =>
			case s[2] {
			'p' => mtype = E->Mrbuttondown;
			'r' => mtype = E->Mrbuttonup;
			'd' => mtype = E->Mrdrag;
			}
		}
	}
	return mtype;
}

makewins()
{
	if(tktop.image == nil)
		return;
	screen := Screen.allocate(tktop.image, display.transparent, 0);
	offset = tk->rect(tktop, ".f", 0).min;
	r := tk->rect(tktop, ".f", Tk->Local);
	realwin = screen.newwindow(r, D->Refnone, D->White);
	realwin.origin(ZP, r.min);
	if(realwin == nil)
		raise sys->sprint("EXFatal: can't initialize windows: %r");

	mainwin = display.newimage(realwin.r, realwin.chans, 0, D->White);
	if(mainwin == nil)
		raise sys->sprint("EXFatal: can't initialize windows: %r");
}

hidewins()
{
	tk->cmd(tktop, ". unmap");
}

snarfput(s: string)
{
	tkclient->snarfput(s);
}

setstatus(s: string)
{
	tk->cmd(tktop, ".status.status configure -text " + tk->quote(s));
	tk->cmd(tktop, "update");
	if(realwin != nil && mainwin != nil)
		flush(mainwin.r);
}

seturl(s: string)
{
	tk->cmd(tktop, ".ctlf.url delete 0 end");
	tk->cmd(tktop, ".ctlf.url insert 0 " + tk->quote(s));
	tk->cmd(tktop, "update");
	if(realwin != nil && mainwin != nil)
		flush(mainwin.r);
}

auth(realm: string): (int, string, string)
{
	user := prompt(realm + " username?", nil).t1;
	passwd := prompt("password?", nil).t1;
	if(user == nil)
		return (0, nil, nil);
	return (1, user, passwd);
}

alert(msg: string)
{
sys->print("ALERT:%s\n", msg);
	return;
}

confirm(msg: string): int
{
sys->print("CONFIRM:%s\n", msg);
	return -1;
}

prompt(msg, dflt: string): (int, string)
{
	if(dialog == nil){
		dialog = load Dialog Dialog->PATH;
		dialog->init();
	}
	return (1, dialog->getstring(drawctxt, mainwin, msg));
	# return (-1, "");
}

stopbutton(enable: int)
{
	if (enable) {
		tk->cmd(tktop, ".ctlf.stop configure -bg #fee2e2 -fg #dc2626 -activebackground #dc2626 -activeforeground #ffffff -state normal;update");
	} else {
		tk->cmd(tktop, ".ctlf.stop configure -bg #f4f4f5 -fg #a1a1aa -state disabled;update");
	}
	if(realwin != nil && mainwin != nil)
		flush(mainwin.r);
}

backbutton(enable: int)
{
	if (enable) {
		tk->cmd(tktop, ".ctlf.back configure -bg #ffffff -fg #09090b -activebackground #dbeafe -activeforeground #2563eb -state normal;update");
	} else {
		tk->cmd(tktop, ".ctlf.back configure -bg #f4f4f5 -fg #a1a1aa -state disabled;update");
	}
	if(realwin != nil && mainwin != nil)
		flush(mainwin.r);
}

fwdbutton(enable: int)
{
	if (enable) {
		tk->cmd(tktop, ".ctlf.fwd configure -bg #ffffff -fg #09090b -activebackground #dbeafe -activeforeground #2563eb -state normal;update");
	} else {
		tk->cmd(tktop, ".ctlf.fwd configure -bg #f4f4f5 -fg #a1a1aa -state disabled;update");
	}
	if(realwin != nil && mainwin != nil)
		flush(mainwin.r);
}

flush(r: Rect)
{
	if(realwin != nil) {
		oclipr := mainwin.clipr;
		mainwin.clipr = r;
		realwin.draw(r, mainwin, nil, r.min);
		mainwin.clipr = oclipr;
		display.image.flush(D->Flushnow);
	}
}

clientfocus()
{
	tk->cmd(tktop, "focus .f");
	tk->cmd(tktop, "update");
}

exitcharon()
{
	hidewins();
	E->evchan <-= ref Event.Equit(0);
}

getpopup(r: Rect): ref Popup
{
	return nil;
#	cancelpopup();
##	img := screen.newwindow(r, D->White);
#	img := display.newimage(r, screen.image.chans, 0, D->White);
#	if (img == nil)
#		return nil;
#	winr := r.addpt(offset);	# race for offset
#
#	pos := "-x " + string winr.min.x + " -y " + string winr.min.y;
#	(top, nil) := tkclient->toplevel(drawctxt, pos, nil, Tkclient->Plain);
#	tk->namechan(top, gctl, "gctl");
#	tk->cmd(top, "frame .f -bd 0 -bg white -width " + string r.dx() + " -height " + string r.dy());
#	tkcmds(top, framebinds);
#	tk->cmd(top, "pack .f; update");
#	tkclient->onscreen(tktop, "onscreen");
#	tkclient->startinput(tktop, "kbd"::"ptr"::nil);
#	win := screen.newwindow(winr, D->Refbackup, D->White);
#	if (win == nil)
#		return nil;
#	win.origin(r.min, winr.min);
#
#	popuptk = top;
#	popup = ref Popup(r, img, win);
## XXXX need to start a thread to feed mouse/kbd events from popup,
## but we need to know when to tear it down.
#	return popup;
}

cancelpopup(): int
{
	popuptk = nil;
	pu := popup;
	if (pu == nil)
		return 0;
	pu.image = nil;
	pu.window = nil;
	pu = nil;
	popup = nil;
	return 1;
}

Popup.flush(p: self ref Popup, r: Rect)
{
	win := p.window;
	img := p.image;
	if (win != nil && img != nil)
		win.draw(r, img, nil, r.min);
}

# --- Smart Omnibox, Bookmarks & Reader Mode ---

trim_s(s: string): string
{
	if(s == nil)
		return "";
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\r' || s[i] == '\n'))
		i++;
	j := len s;
	while(j > i && (s[j-1] == ' ' || s[j-1] == '\t' || s[j-1] == '\r' || s[j-1] == '\n'))
		j--;
	return s[i:j];
}

url_encode(s: string): string
{
	out := "";
	b := array of byte s;
	for(i := 0; i < len b; i++){
		c := int b[i];
		if((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.' || c == '~')
			out[len out] = c;
		else if(c == ' ')
			out[len out] = '+';
		else
			out += sys->sprint("%%%02X", c);
	}
	return out;
}

normalize_url(raw: string): string
{
	s := trim_s(raw);
	if(s == "")
		return "";
	# Already has scheme (http:, https:, gemini:, file:, ftp:, about:)
	for(i := 0; i < len s; i++){
		c := s[i];
		if(c == ':' && i > 0)
			return s;
		if(!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '+' || c == '-' || c == '.'))
			break;
	}
	if(s[0] == '/')
		return "file:" + s;
	# Check for spaces or dot (domain vs search query)
	has_space := 0;
	has_dot := 0;
	for(i = 0; i < len s; i++){
		if(s[i] == ' ' || s[i] == '\t') has_space = 1;
		if(s[i] == '.') has_dot = 1;
	}
	if(!has_space && (has_dot || (len s >= 9 && s[0:9] == "localhost")))
		return "https://" + s;
	return "https://lite.duckduckgo.com/lite/?q=" + url_encode(s);
}

html_esc(s: string): string
{
	out := "";
	for(i := 0; i < len s; i++){
		case s[i] {
		'&' => out += "&amp;";
		'<' => out += "&lt;";
		'>' => out += "&gt;";
		'"' => out += "&quot;";
		* =>   out[len out] = s[i];
		}
	}
	return out;
}

ensure_bookmarks()
{
	(ok, nil) := sys->stat(BOOKMARKS_FILE);
	if(ok >= 0)
		return;
	fd := sys->create(BOOKMARKS_FILE, Sys->OWRITE, 8r664);
	if(fd == nil)
		return;
	hdr := "<!DOCTYPE HTML PUBLIC \"-//W3C//DTD HTML 4.01 Transitional//EN\">\n" +
		"<html><head><title>Charon Bookmarks</title></head>\n" +
		"<body bgcolor=\"#ffffff\" text=\"#09090b\" link=\"#2563eb\">\n" +
		"<h2>Charon Bookmarks</h2>\n" +
		"<p><a href=\"file:/services/webget/start.html\">Back to Start Page</a></p>\n" +
		"<hr size=\"1\" noshade color=\"#d4d4d8\">\n<ul>\n";
	d := array of byte hdr;
	sys->write(fd, d, len d);
}

save_bookmark(url: string): string
{
	ensure_bookmarks();
	fd := sys->open(BOOKMARKS_FILE, Sys->OWRITE);
	if(fd == nil)
		return sys->sprint("%r");
	sys->seek(fd, big 0, Sys->SEEKEND);
	eu := html_esc(url);
	line := "<li><a href=\"" + eu + "\">" + eu + "</a></li>\n";
	d := array of byte line;
	if(sys->write(fd, d, len d) < 0)
		return sys->sprint("%r");
	return nil;
}

to_lower(s: string): string
{
	out := s;
	for(i := 0; i < len out; i++){
		if(out[i] >= 'A' && out[i] <= 'Z')
			out[i] = out[i] + ('a' - 'A');
	}
	return out;
}

find_sub(s, sub: string, start: int): int
{
	ns := len s;
	nsub := len sub;
	if(nsub == 0 || start < 0 || start + nsub > ns)
		return -1;
	for(i := start; i <= ns - nsub; i++){
		if(s[i] == sub[0] && s[i:i+nsub] == sub)
			return i;
	}
	return -1;
}

strip_tag_block(s, lo, tag: string): (string, string)
{
	open := "<" + tag;
	close := "</" + tag + ">";
	out := "";
	outlo := "";
	pos := 0;
	while(pos < len s){
		i := find_sub(lo, open, pos);
		if(i < 0){
			out += s[pos:];
			outlo += lo[pos:];
			break;
		}
		# Ensure tag boundary
		nc := ' ';
		if(i + len open < len lo)
			nc = lo[i + len open];
		if(nc != '>' && nc != ' ' && nc != '\t' && nc != '\n' && nc != '\r' && nc != '/'){
			out += s[pos:i+1];
			outlo += lo[pos:i+1];
			pos = i + 1;
			continue;
		}
		out += s[pos:i];
		outlo += lo[pos:i];
		j := find_sub(lo, close, i);
		if(j < 0)
			break;
		pos = j + len close;
	}
	return (out, outlo);
}

extract_reader_html(raw, url: string): (string, string)
{
	lo := to_lower(raw);
	# Extract <title>
	title := url;
	t0 := find_sub(lo, "<title", 0);
	if(t0 >= 0){
		gt := find_sub(lo, ">", t0);
		t1 := find_sub(lo, "</title>", gt);
		if(gt >= 0 && t1 > gt)
			title = trim_s(raw[gt+1:t1]);
	}

	# Prefer <article> or <main> if substantial
	body := raw;
	blo := lo;
	for(k := 0; k < 2; k++){
		tag := "<article";
		ctag := "</article>";
		if(k == 1){ tag = "<main"; ctag = "</main>"; }
		a0 := find_sub(blo, tag, 0);
		if(a0 >= 0){
			agt := find_sub(blo, ">", a0);
			a1 := find_sub(blo, ctag, agt);
			if(agt >= 0 && a1 > agt + 200){
				body = body[agt+1:a1];
				blo = blo[agt+1:a1];
				break;
			}
		}
	}
	if(len body == len raw){
		b0 := find_sub(blo, "<body", 0);
		if(b0 >= 0){
			bgt := find_sub(blo, ">", b0);
			b1 := find_sub(blo, "</body>", bgt);
			if(bgt >= 0 && b1 > bgt){
				body = body[bgt+1:b1];
				blo = blo[bgt+1:b1];
			}
		}
	}

	# Strip noisy blocks
	noisy := array[] of {"script", "style", "noscript", "svg", "nav", "header", "footer", "aside", "form", "iframe"};
	for(ni := 0; ni < len noisy; ni++)
		(body, blo) = strip_tag_block(body, blo, noisy[ni]);

	# Emit clean HTML keeping only safe structural & formatting tags
	clean := "";
	i := 0;
	n := len body;
	while(i < n){
		if(body[i] == '<'){
			j := find_sub(body, ">", i);
			if(j < 0)
				break;
			inner := trim_s(blo[i+1:j]);
			rawin := trim_s(body[i+1:j]);
			if(len inner > 0 && inner[0] != '!'){
				closing := 0;
				ti := 0;
				if(inner[0] == '/'){ closing = 1; ti = 1; }
				te := ti;
				while(te < len inner && ((inner[te] >= 'a' && inner[te] <= 'z') || (inner[te] >= '0' && inner[te] <= '9')))
					te++;
				tname := inner[ti:te];
				case tname {
				"h1" or "h2" or "h3" or "h4" or "p" or "ul" or "ol" or "li" or "blockquote" or "pre" or "code" or "b" or "strong" or "i" or "em" or "hr" or "br" =>
					if(closing) clean += "</" + tname + ">";
					else clean += "<" + tname + ">";
				"a" =>
					if(closing){
						clean += "</a>";
					}else{
						hi := find_sub(inner, "href=", te);
						if(hi >= 0){
							hv := trim_s(rawin[hi+5:]);
							href := "";
							if(len hv > 0 && (hv[0] == '"' || hv[0] == '\'')){
								q := hv[0];
								qi := 1;
								while(qi < len hv && hv[qi] != q) qi++;
								href = hv[1:qi];
							}else{
								qi := 0;
								while(qi < len hv && hv[qi] != ' ' && hv[qi] != '\t' && hv[qi] != '>') qi++;
								href = hv[0:qi];
							}
							if(len href > 0 && (len href < 11 || to_lower(href[0:11]) != "javascript:"))
								clean += "<a href=\"" + html_esc(href) + "\">";
							else
								clean += "<a>";
						}
					}
				}
			}
			i = j + 1;
		}else{
			clean[len clean] = body[i];
			i++;
		}
	}

	eu := html_esc(url);
	et := html_esc(title);
	doc := "<!DOCTYPE HTML PUBLIC \"-//W3C//DTD HTML 4.01 Transitional//EN\">\n" +
		"<html><head><title>Reader: " + et + "</title></head>\n" +
		"<body bgcolor=\"#ffffff\" text=\"#18181b\" link=\"#2563eb\" vlink=\"#6d28d9\">\n" +
		"<table width=\"100%\" cellpadding=\"10\" cellspacing=\"0\" border=\"0\" bgcolor=\"#f8fafc\"><tr><td>" +
		"<b>Reader Mode</b> &middot; <a href=\"" + eu + "\">View Original</a></td></tr></table>\n" +
		"<hr size=\"1\" noshade color=\"#d4d4d8\">\n" +
		"<table width=\"760\" align=\"center\" cellpadding=\"16\" cellspacing=\"0\" border=\"0\"><tr><td>\n" +
		"<h1>" + et + "</h1>\n" +
		clean +
		"\n</td></tr></table></body></html>\n";
	return (title, doc);
}

reader_worker(url: string, donec: chan of (string, string, string))
{
	if(httpget == nil){
		httpget = load Httpget Httpget->PATH;
		if(httpget == nil){
			donec <-= (nil, nil, "cannot load httpget");
			return;
		}
		httpget->init();
	}
	(resp, err) := httpget->get(url, nil, 1024 * 1024);
	if(err != nil || resp == nil){
		if(err == nil) err = "empty response";
		donec <-= (nil, nil, err);
		return;
	}
	(title, doc) := extract_reader_html(string resp.body, resp.final_url);
	fd := sys->create(READER_FILE, Sys->OWRITE, 8r664);
	if(fd == nil){
		donec <-= (nil, nil, sys->sprint("write %s: %r", READER_FILE));
		return;
	}
	b := array of byte doc;
	sys->write(fd, b, len b);
	donec <-= ("file:" + READER_FILE, title, nil);
}
