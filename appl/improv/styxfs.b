implement StyxFS;

include "sys.m";
	sys: Sys;
include "styx.m";
	styx: Styx;
	Tmsg, Rmsg: import styx;
include "styxservers.m";
	styxservers: Styxservers;
	Styxserver, Navigator, Navop: import styxservers;
include "model.m";
	M: Model;
	Book, Sheet, Cell, NamedRange: import M;
include "formula.m";
	F: Formula;
include "io.m";
	IO: SheetIO;
include "styxfs.m";

ADDRFILE: con "/tmp/improv.addr";

QKROOT:   con 0;
QKTOP:    con 1;
QKNAMES:  con 2;
QKNAME:   con 3;
QKSHEETS: con 4;
QKSHEET:  con 5;
QKSSUB:   con 6;
QKSVALD:  con 7;
QKSCELLD: con 8;
QKSVAL:   con 9;
QKSCELL:  con 10;

QTOP_CTL:   con 1;
QTOP_EVENT: con 2;
QTOP_INDEX: con 3;
QTOP_APPLY: con 4;
QTOP_SCEN:  con 5;

QSUB_NAME:  con 1;
QSUB_TSV:   con 2;
QSUB_RAW:   con 3;

EvMsg: adt {
	op:   int;	# 1=read, 2=flush, 3=clunk, 4=drop, 5=emit, 6=close
	srv:  ref Styxserver;
	msg:  ref Tmsg.Read;
	id:   int;
	line: string;
	ack:  chan of int;
};

evc: chan of ref EvMsg;
batch_mode := 0;
fs_closing := 0;
bound_addr := "";
listen_cfd: ref Sys->FD;
listen_donec: chan of int;
tcp_cfds: list of ref Sys->FD;

init(m: Model, f: Formula, io: SheetIO)
{
	sys = load Sys Sys->PATH;
	styx = load Styx Styx->PATH;
	if(styx != nil) styx->init();
	styxservers = load Styxservers Styxservers->PATH;
	if(styxservers != nil) styxservers->init(styx);
	M = m;
	F = f;
	IO = io;
}

mkqid(kind: int, payload: big): big
{
	return (big kind << 56) | (payload & ((big 1 << 56) - big 1));
}

qkind(q: big): int
{
	return int (q >> 56);
}

qpay(q: big): big
{
	return q & ((big 1 << 56) - big 1);
}

mkcellq(kind, sidx, r, c: int): big
{
	p := (big sidx << 36) | (big (r & 16rfffff) << 16) | big (c & 16rffff);
	return mkqid(kind, p);
}

decode_cellq(q: big): (int, int, int)
{
	p := qpay(q);
	sidx := int (p >> 36);
	r := int ((p >> 16) & big 16rfffff);
	c := int (p & big 16rffff);
	return (sidx, r, c);
}

mkdirent(q: big, name: string, mode: int, length: big): ref Sys->Dir
{
	d := ref sys->zerodir;
	d.name = name;
	d.uid = "inferno";
	d.gid = "inferno";
	d.muid = "inferno";
	qtype := Sys->QTFILE;
	if(mode & Sys->DMDIR)
		qtype = Sys->QTDIR;
	d.qid = Sys->Qid(q, 0, qtype);
	d.mode = mode;
	d.length = length;
	return d;
}

get_named_by_idx(b: ref Book, idx: int): ref NamedRange
{
	i := 0;
	for(nl := b.names; nl != nil; nl = tl nl){
		if(i == idx) return hd nl;
		i++;
	}
	return nil;
}

stat_q(b: ref Book, q: big): (ref Sys->Dir, string)
{
	k := qkind(q);
	p := qpay(q);
	case k {
	QKROOT =>
		return (mkdirent(q, "/", Sys->DMDIR | 8r555, big 0), nil);
	QKTOP =>
		case int p {
		QTOP_CTL   => return (mkdirent(q, "ctl",       8r666, big 0), nil);
		QTOP_EVENT => return (mkdirent(q, "event",     8r444, big 0), nil);
		QTOP_INDEX => return (mkdirent(q, "index",     8r444, big 0), nil);
		QTOP_APPLY => return (mkdirent(q, "apply",     8r222, big 0), nil);
		QTOP_SCEN  => return (mkdirent(q, "scenarios", 8r444, big 0), nil);
		}
	QKNAMES =>
		return (mkdirent(q, "names", Sys->DMDIR | 8r555, big 0), nil);
	QKNAME =>
		nr := get_named_by_idx(b, int p);
		if(nr != nil) return (mkdirent(q, nr.name, 8r666, big 0), nil);
	QKSHEETS =>
		return (mkdirent(q, "sheets", Sys->DMDIR | 8r555, big 0), nil);
	QKSHEET =>
		si := int p;
		if(si >= 0 && si < len b.sheets)
			return (mkdirent(q, string si, Sys->DMDIR | 8r555, big 0), nil);
	QKSSUB =>
		si := int (p >> 8);
		sub := int (p & big 16rff);
		if(si >= 0 && si < len b.sheets){
			case sub {
			QSUB_NAME => return (mkdirent(q, "name", 8r444, big 0), nil);
			QSUB_TSV  => return (mkdirent(q, "tsv",  8r444, big 0), nil);
			QSUB_RAW  => return (mkdirent(q, "raw",  8r444, big 0), nil);
			}
		}
	QKSVALD =>
		si := int p;
		if(si >= 0 && si < len b.sheets)
			return (mkdirent(q, "val", Sys->DMDIR | 8r555, big 0), nil);
	QKSCELLD =>
		si := int p;
		if(si >= 0 && si < len b.sheets)
			return (mkdirent(q, "cell", Sys->DMDIR | 8r555, big 0), nil);
	QKSVAL =>
		(si, r, c) := decode_cellq(q);
		if(si >= 0 && si < len b.sheets)
			return (mkdirent(q, M->celladdr(r, c), 8r444, big 0), nil);
	QKSCELL =>
		(si, r, c) := decode_cellq(q);
		if(si >= 0 && si < len b.sheets)
			return (mkdirent(q, M->celladdr(r, c), 8r666, big 0), nil);
	}
	return (nil, Styxservers->Enotfound);
}

walk_q(b: ref Book, pq: big, name: string): (ref Sys->Dir, string)
{
	if(name == ".."){
		k := qkind(pq);
		p := qpay(pq);
		case k {
		QKROOT => return stat_q(b, pq);
		QKTOP or QKNAMES or QKSHEETS => return stat_q(b, mkqid(QKROOT, big 0));
		QKNAME => return stat_q(b, mkqid(QKNAMES, big 0));
		QKSHEET => return stat_q(b, mkqid(QKSHEETS, big 0));
		QKSSUB => return stat_q(b, mkqid(QKSHEET, p >> 8));
		QKSVALD or QKSCELLD => return stat_q(b, mkqid(QKSHEET, p));
		QKSVAL =>
			(si, nil, nil) := decode_cellq(pq);
			return stat_q(b, mkqid(QKSVALD, big si));
		QKSCELL =>
			(si, nil, nil) := decode_cellq(pq);
			return stat_q(b, mkqid(QKSCELLD, big si));
		}
		return stat_q(b, mkqid(QKROOT, big 0));
	}

	k := qkind(pq);
	p := qpay(pq);
	case k {
	QKROOT =>
		case name {
		"ctl"       => return stat_q(b, mkqid(QKTOP, big QTOP_CTL));
		"event"     => return stat_q(b, mkqid(QKTOP, big QTOP_EVENT));
		"index"     => return stat_q(b, mkqid(QKTOP, big QTOP_INDEX));
		"apply"     => return stat_q(b, mkqid(QKTOP, big QTOP_APPLY));
		"scenarios" => return stat_q(b, mkqid(QKTOP, big QTOP_SCEN));
		"names"     => return stat_q(b, mkqid(QKNAMES, big 0));
		"sheets"    => return stat_q(b, mkqid(QKSHEETS, big 0));
		}
	QKNAMES =>
		i := 0;
		for(nl := b.names; nl != nil; nl = tl nl){
			nr := hd nl;
			if(nr.name == name || M->tolower(nr.name) == M->tolower(name))
				return stat_q(b, mkqid(QKNAME, big i));
			i++;
		}
	QKSHEETS =>
		isd := len name > 0;
		for(i := 0; i < len name; i++)
			if(name[i] < '0' || name[i] > '9') isd = 0;
		if(isd){
			si := int name;
			if(si >= 0 && si < len b.sheets)
				return stat_q(b, mkqid(QKSHEET, big si));
		}
	QKSHEET =>
		si := int p;
		if(si >= 0 && si < len b.sheets){
			case name {
			"name" => return stat_q(b, mkqid(QKSSUB, (big si << 8) | big QSUB_NAME));
			"tsv"  => return stat_q(b, mkqid(QKSSUB, (big si << 8) | big QSUB_TSV));
			"raw"  => return stat_q(b, mkqid(QKSSUB, (big si << 8) | big QSUB_RAW));
			"val"  => return stat_q(b, mkqid(QKSVALD, big si));
			"cell" => return stat_q(b, mkqid(QKSCELLD, big si));
			}
		}
	QKSVALD =>
		si := int p;
		(r, c, ok) := M->parse_a1(name);
		if(ok && si >= 0 && si < len b.sheets)
			return stat_q(b, mkcellq(QKSVAL, si, r, c));
	QKSCELLD =>
		si := int p;
		(r, c, ok) := M->parse_a1(name);
		if(ok && si >= 0 && si < len b.sheets)
			return stat_q(b, mkcellq(QKSCELL, si, r, c));
	}
	return (nil, Styxservers->Enotfound);
}

readdir_q(b: ref Book, q: big, offset, count: int, reply: chan of (ref Sys->Dir, string))
{
	k := qkind(q);
	p := qpay(q);
	ents: list of ref Sys->Dir;

	case k {
	QKROOT =>
		ents = mkdirent(mkqid(QKSHEETS, big 0), "sheets", Sys->DMDIR | 8r555, big 0) ::
		       mkdirent(mkqid(QKNAMES, big 0),  "names",  Sys->DMDIR | 8r555, big 0) ::
		       mkdirent(mkqid(QKTOP, big QTOP_SCEN),  "scenarios", 8r444, big 0) ::
		       mkdirent(mkqid(QKTOP, big QTOP_APPLY), "apply", 8r222, big 0) ::
		       mkdirent(mkqid(QKTOP, big QTOP_INDEX), "index", 8r444, big 0) ::
		       mkdirent(mkqid(QKTOP, big QTOP_EVENT), "event", 8r444, big 0) ::
		       mkdirent(mkqid(QKTOP, big QTOP_CTL),   "ctl",   8r666, big 0) :: nil;
	QKNAMES =>
		i := 0;
		for(nl := b.names; nl != nil; nl = tl nl){
			nr := hd nl;
			ents = mkdirent(mkqid(QKNAME, big i), nr.name, 8r666, big 0) :: ents;
			i++;
		}
	QKSHEETS =>
		for(si := len b.sheets - 1; si >= 0; si--)
			ents = mkdirent(mkqid(QKSHEET, big si), string si, Sys->DMDIR | 8r555, big 0) :: ents;
	QKSHEET =>
		si := int p;
		if(si >= 0 && si < len b.sheets){
			ents = mkdirent(mkqid(QKSCELLD, big si), "cell", Sys->DMDIR | 8r555, big 0) ::
			       mkdirent(mkqid(QKSVALD,  big si), "val",  Sys->DMDIR | 8r555, big 0) ::
			       mkdirent(mkqid(QKSSUB, (big si << 8) | big QSUB_RAW),  "raw",  8r444, big 0) ::
			       mkdirent(mkqid(QKSSUB, (big si << 8) | big QSUB_TSV),  "tsv",  8r444, big 0) ::
			       mkdirent(mkqid(QKSSUB, (big si << 8) | big QSUB_NAME), "name", 8r444, big 0) :: nil;
		}
	QKSVALD or QKSCELLD =>
		si := int p;
		if(si >= 0 && si < len b.sheets){
			sh := b.sheets[si];
			ck := QKSVAL;
			mode := 8r444;
			if(k == QKSCELLD){ ck = QKSCELL; mode = 8r666; }
			idx := 0;
			sent := 0;
			for(r := 0; r < sh.nrows && r < len sh.rows && sent < count; r++){
				row := sh.rows[r];
				if(row == nil) continue;
				for(c := 0; c < len row && sent < count; c++){
					if(row[c] == nil) continue;
					if(len row[c].formula == 0 && len row[c].disp == 0) continue;
					if(idx >= offset){
						reply <-= (mkdirent(mkcellq(ck, si, r, c), M->celladdr(r, c), mode, big 0), nil);
						sent++;
					}
					idx++;
				}
			}
			reply <-= (nil, nil);
			return;
		}
	}

	rev: list of ref Sys->Dir;
	for(l := ents; l != nil; l = tl l) rev = hd l :: rev;
	idx := 0;
	sent := 0;
	for(l = rev; l != nil && sent < count; l = tl l){
		if(idx >= offset){ reply <-= (hd l, nil); sent++; }
		idx++;
	}
	reply <-= (nil, nil);
}

handle_navop(b: ref Book, op: ref Navop)
{
	pick m := op {
	Stat => m.reply <-= stat_q(b, m.path);
	Walk => m.reply <-= walk_q(b, m.path, m.name);
	Readdir => readdir_q(b, m.path, m.offset, m.count, m.reply);
	}
}

ev_loop(ch: chan of ref EvMsg)
{
	waiters: list of (ref Styxserver, ref Tmsg.Read);
	queue: list of string;
	closed := 0;
	for(;;){
		em := <-ch;
		if(em == nil) return;
		case em.op {
		1 =>
			if(closed || em.srv == nil || em.msg == nil) break;
			if(queue != nil){
				rev: list of string;
				for(l := queue; l != nil; l = tl l) rev = hd l :: rev;
				ev := hd rev;
				queue = nil;
				for(l = tl rev; l != nil; l = tl l) queue = hd l :: queue;
				d := array of byte ev;
				if(len d > em.msg.count) d = d[0:em.msg.count];
				em.srv.reply(ref Rmsg.Read(em.msg.tag, d));
			}else{
				waiters = (em.srv, em.msg) :: waiters;
			}
		2 =>
			nw: list of (ref Styxserver, ref Tmsg.Read);
			for(l := waiters; l != nil; l = tl l){
				(ws, wm) := hd l;
				if(!(ws == em.srv && wm.tag == em.id))
					nw = (ws, wm) :: nw;
			}
			waiters = nw;
			if(em.ack != nil) em.ack <-= 1;
		3 =>
			nw: list of (ref Styxserver, ref Tmsg.Read);
			for(l := waiters; l != nil; l = tl l){
				(ws, wm) := hd l;
				if(!(ws == em.srv && wm.fid == em.id))
					nw = (ws, wm) :: nw;
			}
			waiters = nw;
			if(em.ack != nil) em.ack <-= 1;
		4 =>
			nw: list of (ref Styxserver, ref Tmsg.Read);
			for(l := waiters; l != nil; l = tl l){
				(ws, wm) := hd l;
				if(ws != em.srv)
					nw = (ws, wm) :: nw;
			}
			waiters = nw;
		5 =>
			if(closed) break;
			if(waiters != nil){
				for(l := waiters; l != nil; l = tl l){
					(ws, wm) := hd l;
					d := array of byte em.line;
					if(len d > wm.count) d = d[0:wm.count];
					ws.reply(ref Rmsg.Read(wm.tag, d));
				}
				waiters = nil;
			}else{
				queue = em.line :: queue;
				if(len queue > 64){
					nq: list of string;
					i := 0;
					for(l := queue; l != nil && i < 64; l = tl l){
						nq = hd l :: nq;
						i++;
					}
					queue = nil;
					for(l = nq; l != nil; l = tl l) queue = hd l :: queue;
				}
			}
		6 =>
			closed = 1;
			for(l := waiters; l != nil; l = tl l){
				(ws, wm) := hd l;
				ws.reply(ref Rmsg.Read(wm.tag, array[0] of byte));
			}
			waiters = nil;
			queue = nil;
			if(em.ack != nil) em.ack <-= 1;
			return;
		}
	}
}

emit_event(nil: ref Styxserver, line: string)
{
	if(evc != nil)
		evc <-= ref EvMsg(5, nil, nil, 0, line, nil);
}

styx_loop(tchan: chan of ref Tmsg, srv: ref Styxserver, reqc: chan of ref FsReq)
{
	while((gm := <-tchan) != nil){
		pick m := gm {
		Readerror => break;
		Flush =>
			if(evc != nil){
				ack := chan of int;
				evc <-= ref EvMsg(2, srv, nil, m.oldtag, nil, ack);
				<-ack;
			}
			srv.default(gm);
		Clunk =>
			if(evc != nil){
				ack := chan of int;
				evc <-= ref EvMsg(3, srv, nil, m.fid, nil, ack);
				<-ack;
			}
			srv.default(gm);
		Read =>
			(c, err) := srv.canread(m);
			if(c == nil){ srv.reply(ref Rmsg.Error(m.tag, err)); continue; }
			if(c.qtype & Sys->QTDIR){ srv.read(m); continue; }
			if(qkind(c.path) == QKTOP && int qpay(c.path) == QTOP_EVENT){
				if(evc != nil) evc <-= ref EvMsg(1, srv, m, 0, nil, nil);
				else srv.reply(ref Rmsg.Read(m.tag, array[0] of byte));
				continue;
			}
			rc := chan of (array of byte, string);
			reqc <-= ref FsReq(c.path, m.offset, m.count, nil, 0, rc, nil);
			(data, rerr) := <-rc;
			if(rerr != nil) srv.reply(ref Rmsg.Error(m.tag, rerr));
			else srv.reply(styxservers->readbytes(m, data));
		Write =>
			(c, err) := srv.canwrite(m);
			if(c == nil){ srv.reply(ref Rmsg.Error(m.tag, err)); continue; }
			wc := chan of (int, string);
			reqc <-= ref FsReq(c.path, m.offset, len m.data, m.data, 1, nil, wc);
			(nw, werr) := <-wc;
			if(werr != nil) srv.reply(ref Rmsg.Error(m.tag, werr));
			else srv.reply(ref Rmsg.Write(m.tag, nw));
		* =>
			srv.default(gm);
		}
	}
	if(evc != nil)
		evc <-= ref EvMsg(4, srv, nil, 0, nil, nil);
}

tcp_listener(ac: Sys->Connection, navc: chan of ref Navop, reqc: chan of ref FsReq)
{
	listen_cfd = ac.cfd;
	for(;;){
		(ok, c) := sys->listen(ac);
		if(ok < 0 || fs_closing){
			if(listen_donec != nil) listen_donec <-= 1;
			return;
		}
		dfd := sys->open(c.dir + "/data", Sys->ORDWR);
		if(dfd == nil) continue;
		if(fs_closing){
			if(c.cfd != nil) sys->fprint(c.cfd, "hangup");
			dfd = nil;
			if(listen_donec != nil) listen_donec <-= 1;
			return;
		}
		if(c.cfd != nil)
			tcp_cfds = c.cfd :: tcp_cfds;
		(tc, csrv) := Styxserver.new(dfd, Navigator.new(navc), mkqid(QKROOT, big 0));
		dfd = nil;
		spawn styx_loop(tc, csrv, reqc);
	}
}

mount_bg(fd: ref Sys->FD, mountpt: string)
{
	if(sys->mount(fd, nil, mountpt, Sys->MREPL | Sys->MCREATE, nil) < 0){
		sys->create(mountpt, Sys->OREAD, Sys->DMDIR | 8r755);
		sys->mount(fd, nil, mountpt, Sys->MREPL | Sys->MCREATE, nil);
	}
}

start(mountpt: string): (ref Styxserver, chan of ref Navop, chan of ref FsReq)
{
	if(styx == nil || styxservers == nil)
		return (nil, nil, nil);
	fds := array[2] of ref Sys->FD;
	if(sys->pipe(fds) < 0)
		return (nil, nil, nil);

	fs_closing = 0;
	bound_addr = "";
	listen_cfd = nil;
	listen_donec = nil;
	tcp_cfds = nil;

	navc := chan of ref Navop;
	reqc := chan of ref FsReq;
	evc = chan of ref EvMsg;
	spawn ev_loop(evc);

	nav := Navigator.new(navc);
	(tchan, srv) := Styxserver.new(fds[0], nav, mkqid(QKROOT, big 0));
	fds[0] = nil;
	spawn styx_loop(tchan, srv, reqc);
	spawn mount_bg(fds[1], mountpt);
	fds[1] = nil;

	for(port := 19900; port < 19910; port++){
		addr := sys->sprint("tcp!127.0.0.1!%d", port);
		(ok, ac) := sys->announce(addr);
		if(ok >= 0){
			bound_addr = addr;
			listen_donec = chan of int;
			afd := sys->create(ADDRFILE, Sys->OWRITE, 8r600);
			if(afd != nil){
				b := array of byte (addr + "\n");
				sys->write(afd, b, len b);
			}
			spawn tcp_listener(ac, navc, reqc);
			break;
		}
	}
	return (srv, navc, reqc);
}

shutdown(mountpt: string)
{
	fs_closing = 1;
	if(evc != nil){
		ack := chan of int;
		evc <-= ref EvMsg(6, nil, nil, 0, nil, ack);
		<-ack;
		evc = nil;
	}
	sys->remove(ADDRFILE);
	if(bound_addr != ""){
		sys->dial(bound_addr, nil);
		if(listen_donec != nil)
			<-listen_donec;
		bound_addr = "";
		listen_donec = nil;
	}
	if(listen_cfd != nil){
		sys->fprint(listen_cfd, "hangup");
		listen_cfd = nil;
	}
	for(l := tcp_cfds; l != nil; l = tl l){
		cfd := hd l;
		if(cfd != nil)
			sys->fprint(cfd, "hangup");
	}
	tcp_cfds = nil;
	sys->unmount(nil, mountpt);
	sys->sleep(50);
}

handle_fsreq(srv: ref Styxserver, b: ref Book, cur_sheet: int, req: ref FsReq): (ref Book, int, int)
{
	k := qkind(req.q);
	p := qpay(req.q);

	if(!req.iswrite){
		s := "";
		case k {
		QKTOP =>
			case int p {
			QTOP_CTL =>
				s = sys->sprint("batch %d\nsheet %d\nscenario %d\n", batch_mode, cur_sheet, b.cur_scen);
			QTOP_INDEX =>
				for(si := 0; si < len b.sheets; si++){
					sh := b.sheets[si];
					s += sys->sprint("%d\t%d\t%d\t%s\n", si, sh.nrows, sh.ncols, sh.name);
				}
			QTOP_SCEN =>
				if(b.scenarios != nil){
					for(sc_i := 0; sc_i < len b.scenarios; sc_i++){
						sc := b.scenarios[sc_i];
						if(sc == nil) continue;
						mk := " ";
						if(sc_i == b.cur_scen) mk = "*";
						s += sys->sprint("%d\t%s\t%d\t%s\n", sc_i, mk, len sc.overrides, sc.name);
					}
				}
			}
		QKNAME =>
			nr := get_named_by_idx(b, int p);
			if(nr == nil){ req.rreply <-= (nil, Styxservers->Enotfound); return (b, cur_sheet, 0); }
			s = M->format_plain(M->getcell(b, nr.sheetidx, nr.row, nr.col)) + "\n";
		QKSSUB =>
			si := int (p >> 8);
			sub := int (p & big 16rff);
			if(si < 0 || si >= len b.sheets){ req.rreply <-= (nil, Styxservers->Enotfound); return (b, cur_sheet, 0); }
			case sub {
			QSUB_NAME => s = b.sheets[si].name + "\n";
			QSUB_TSV  => s = M->sheet_tsv(b.sheets[si]);
			QSUB_RAW  => s = IO->sheet_raw_flat(b, si);
			}
		QKSVAL =>
			(si, r, c) := decode_cellq(req.q);
			s = M->format_plain(M->getcell(b, si, r, c)) + "\n";
		QKSCELL =>
			(si, r, c) := decode_cellq(req.q);
			s = M->format_raw(M->getcell(b, si, r, c)) + "\n";
		* =>
			req.rreply <-= (nil, Styxservers->Enotfound);
			return (b, cur_sheet, 0);
		}
		req.rreply <-= (array of byte s, nil);
		return (b, cur_sheet, 0);
	}

	txt := string req.data;
	nw := len req.data;
	dirty := 0;

	case k {
	QKTOP =>
		case int p {
		QTOP_CTL =>
			cmd := M->trim(txt);
			(nargs, args) := sys->tokenize(cmd, " \t\n\r");
			if(nargs == 0){ req.wreply <-= (nw, nil); return (b, cur_sheet, 0); }
			op := hd args;
			case op {
			"recalc" =>
				F->recalc(b);
				emit_event(srv, "recalc\n");
				dirty = 1;
			"batch" =>
				if(tl args != nil && hd tl args == "on"){
					batch_mode = 1;
				}else{
					batch_mode = 0;
					F->recalc(b);
					emit_event(srv, "recalc\n");
					dirty = 1;
				}
			"sheet" =>
				if(tl args != nil){
					targ := M->trim(cmd[len "sheet":]);
					si := M->findsheet(b, targ);
					if(si < 0){
						isd := len targ > 0;
						for(i := 0; i < len targ; i++)
							if(targ[i] < '0' || targ[i] > '9') isd = 0;
						if(isd && int targ >= 0 && int targ < len b.sheets) si = int targ;
					}
					if(si >= 0){ cur_sheet = si; dirty = 1; }
					else{ req.wreply <-= (0, "unknown sheet"); return (b, cur_sheet, 0); }
				}
			"scenario" =>
				if(tl args != nil){
					targ := M->trim(cmd[len "scenario":]);
					idx := M->find_scenario(b, targ);
					if(idx < 0){
						isd := len targ > 0;
						for(i := 0; i < len targ; i++)
							if(targ[i] < '0' || targ[i] > '9') isd = 0;
						if(isd && b.scenarios != nil && int targ >= 0 && int targ < len b.scenarios)
							idx = int targ;
					}
					if(idx >= 0 && F->switch_scenario(b, idx)){
						emit_event(srv, "recalc\n");
						dirty = 1;
					}else{
						req.wreply <-= (0, "unknown scenario");
						return (b, cur_sheet, 0);
					}
				}
			"newscenario" =>
				nm := M->trim(cmd[len "newscenario":]);
				idx := M->add_scenario(b, nm, 0);
				F->switch_scenario(b, idx);
				emit_event(srv, "recalc\n");
				dirty = 1;
			"clone" =>
				nm := M->trim(cmd[len "clone":]);
				idx := M->add_scenario(b, nm, 1);
				F->switch_scenario(b, idx);
				emit_event(srv, "recalc\n");
				dirty = 1;
			"save" =>
				if(tl args == nil){ req.wreply <-= (0, "usage: save path"); return (b, cur_sheet, 0); }
				sp := M->trim(cmd[len "save":]);
				if(!safe_ctl_path(sp)){ req.wreply <-= (0, "save path must be under /usr/inferno/ or /tmp/"); return (b, cur_sheet, 0); }
				serr := IO->save_flat(b, sp);
				if(serr != nil){ req.wreply <-= (0, serr); return (b, cur_sheet, 0); }
			"load" =>
				if(tl args == nil){ req.wreply <-= (0, "usage: load path"); return (b, cur_sheet, 0); }
				(nb, lerr) := IO->load_book(M->trim(cmd[len "load":]));
				if(lerr != nil){ req.wreply <-= (0, lerr); return (b, cur_sheet, 0); }
				b = nb;
				if(cur_sheet >= len b.sheets) cur_sheet = 0;
				emit_event(srv, "load\n");
				dirty = 1;
			* =>
				req.wreply <-= (0, "unknown ctl command");
				return (b, cur_sheet, 0);
			}
			req.wreply <-= (nw, nil);
			return (b, cur_sheet, dirty);
		QTOP_APPLY =>
			prev_scen := b.cur_scen;
			if(prev_scen > 0)
				M->apply_scenario_raw(b, 0);
			(nil, aerr) := IO->apply_flat_text(b, txt);
			if(prev_scen > 0 && b.scenarios != nil && prev_scen < len b.scenarios)
				M->apply_scenario_raw(b, prev_scen);
			if(aerr != nil){ req.wreply <-= (0, aerr); return (b, cur_sheet, 0); }
			if(!batch_mode){
				F->recalc(b);
				emit_event(srv, "recalc\n");
				dirty = 1;
			}
			req.wreply <-= (nw, nil);
			return (b, cur_sheet, dirty);
		* =>
			req.wreply <-= (0, Styxservers->Eperm);
			return (b, cur_sheet, 0);
		}
	QKNAME =>
		nr := get_named_by_idx(b, int p);
		if(nr == nil || nr.sheetidx < 0){ req.wreply <-= (0, Styxservers->Enotfound); return (b, cur_sheet, 0); }
		F->commit_cell_scen(b, nr.sheetidx, nr.row, nr.col, txt, !batch_mode);
		if(!batch_mode){
			cl := M->getcell(b, nr.sheetidx, nr.row, nr.col);
			emit_event(srv, sys->sprint("set %d %s %s\n", nr.sheetidx, M->celladdr(nr.row, nr.col), M->format_plain(cl)));
			dirty = 1;
		}
		req.wreply <-= (nw, nil);
		return (b, cur_sheet, dirty);
	QKSCELL =>
		(si, r, c) := decode_cellq(req.q);
		if(si < 0 || si >= len b.sheets){ req.wreply <-= (0, Styxservers->Enotfound); return (b, cur_sheet, 0); }
		F->commit_cell_scen(b, si, r, c, txt, !batch_mode);
		if(!batch_mode){
			cl := M->getcell(b, si, r, c);
			emit_event(srv, sys->sprint("set %d %s %s\n", si, M->celladdr(r, c), M->format_plain(cl)));
			dirty = 1;
		}
		req.wreply <-= (nw, nil);
		return (b, cur_sheet, dirty);
	}

	req.wreply <-= (0, Styxservers->Eperm);
	return (b, cur_sheet, 0);
}

# ---------------------------------------------------------------------------
# Config-Driven 9P Sync (/usr/inferno/lib/improv_sync.tsv)
# ---------------------------------------------------------------------------

SYNC_CFG_PATH:     con "/usr/inferno/lib/improv_sync.tsv";
SYNC_EXAMPLE_PATH: con "/lib/finance/improv_sync.tsv.example";

SyncRule: adt {
	src:    string;
	field:  string;
	sheet:  string;
	target: string;
};

read_small_file(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil) return "";
	buf := array[8192] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0) return "";
	return string buf[0:n];
}

load_sync_rules(): list of ref SyncRule
{
	txt := read_small_file(SYNC_CFG_PATH);
	if(txt == "") txt = read_small_file(SYNC_EXAMPLE_PATH);
	if(txt == "") return nil;
	out: list of ref SyncRule;
	(nil, lines) := sys->tokenize(txt, "\n\r");
	for(; lines != nil; lines = tl lines){
		ln := M->trim(hd lines);
		if(len ln == 0 || ln[0] == '#') continue;
		(nf, flds) := sys->tokenize(ln, "\t");
		if(nf >= 4){
			s := M->tolower(M->trim(hd flds)); flds = tl flds;
			fl := M->tolower(M->trim(hd flds)); flds = tl flds;
			sh := M->trim(hd flds); flds = tl flds;
			tg := M->trim(hd flds);
			out = ref SyncRule(s, fl, sh, tg) :: out;
		}
	}
	rev: list of ref SyncRule;
	for(l := out; l != nil; l = tl l) rev = hd l :: rev;
	return rev;
}

collect_nw_components(txt: string, acc: list of ref SyncKV): (int, list of ref SyncKV)
{
	got := 0;
	(nil, lines) := sys->tokenize(txt, "\n\r");
	for(; lines != nil; lines = tl lines){
		ln := M->trim(hd lines);
		if(len ln == 0 || ln[0] == '#') continue;
		(nf, flds) := sys->tokenize(ln, "\t");
		if(nf >= 2){
			lbl := M->tolower(M->trim(hd flds)); flds = tl flds;
			val := M->trim(hd flds); flds = tl flds;
			acc = ref SyncKV("networth", lbl, val) :: acc;
			got = 1;
			if(nf >= 5){
				flds = tl tl flds;
				key := M->tolower(M->trim(hd flds));
				if(key != "" && key != lbl)
					acc = ref SyncKV("networth", key, val) :: acc;
			}
		}
	}
	return (got, acc);
}

collect_nw_tsv_fallback(path: string, acc: list of ref SyncKV): (int, list of ref SyncKV)
{
	txt := read_small_file(path);
	if(txt == "") return (0, acc);
	hdr := "";
	last := "";
	(nil, lines) := sys->tokenize(txt, "\n\r");
	for(; lines != nil; lines = tl lines){
		ln := M->trim(hd lines);
		if(len ln == 0) continue;
		if(ln[0] == '#'){
			if(hdr == "") hdr = M->trim(ln[1:]);
		}else{
			last = ln;
		}
	}
	if(hdr == "" || last == "") return (0, acc);
	(nil, hfl) := sys->tokenize(hdr, "\t");
	(nil, vfl) := sys->tokenize(last, "\t");
	got := 0;
	for(; hfl != nil && vfl != nil; (hfl, vfl) = (tl hfl, tl vfl)){
		k := M->tolower(M->trim(hd hfl));
		v := M->trim(hd vfl);
		if(k != "date" && v != ""){
			acc = ref SyncKV("networth", k, v) :: acc;
			got = 1;
		}
	}
	return (got, acc);
}

collect_prop_summary(txt: string, acc: list of ref SyncKV): (int, list of ref SyncKV)
{
	got := 0;
	(nil, lines) := sys->tokenize(txt, "\n\r");
	for(; lines != nil; lines = tl lines){
		ln := M->trim(hd lines);
		if(len ln == 0 || ln[0] == '#') continue;
		(nf, flds) := sys->tokenize(ln, "\t");
		if(nf >= 2){
			k := M->tolower(M->trim(hd flds));
			v := M->trim(hd tl flds);
			if(v != "" && real v > 0.0){
				acc = ref SyncKV("property", k, v) :: acc;
				got = 1;
			}
		}
	}
	return (got, acc);
}

collect_inflation_summary(txt: string, acc: list of ref SyncKV): (int, list of ref SyncKV)
{
	got := 0;
	(nil, lines) := sys->tokenize(txt, "\n\r");
	for(; lines != nil; lines = tl lines){
		ln := M->trim(hd lines);
		if(len ln == 0 || ln[0] == '#') continue;
		(nf, flds) := sys->tokenize(ln, "\t");
		if(nf >= 2){
			k := M->tolower(M->trim(hd flds));
			v := M->trim(hd tl flds);
			if(k == "rate" || k == "rate_pct" || k == "avg_5y" || k == "avg_5y_pct" || k == "avg_10y" || k == "avg_10y_pct"){
				if(v != "" && real v > 0.0){
					acc = ref SyncKV("inflation", k, v) :: acc;
					got = 1;
				}
			}
		}
	}
	return (got, acc);
}

collect_inflation_tsv_fallback(path: string, acc: list of ref SyncKV): (int, list of ref SyncKV)
{
	txt := read_small_file(path);
	if(txt == "") return (0, acc);
	(nil, lines) := sys->tokenize(txt, "\n\r");
	last_pct := "";
	last_dec := "";
	for(; lines != nil; lines = tl lines){
		ln := M->trim(hd lines);
		if(len ln == 0 || ln[0] == '#') continue;
		(nf, flds) := sys->tokenize(ln, "\t");
		if(nf >= 3){
			last_pct = M->trim(hd tl flds);
			last_dec = M->trim(hd tl tl flds);
		}
	}
	if(last_dec != "" && real last_dec > 0.0){
		acc = ref SyncKV("inflation", "rate", last_dec) :: acc;
		if(last_pct != "")
			acc = ref SyncKV("inflation", "rate_pct", last_pct) :: acc;
		return (1, acc);
	}
	return (0, acc);
}

collect_currency_rates(txt: string, acc: list of ref SyncKV): (int, list of ref SyncKV)
{
	got := 0;
	(nil, lines) := sys->tokenize(txt, "\n\r");
	for(; lines != nil; lines = tl lines){
		ln := M->trim(hd lines);
		if(len ln == 0 || ln[0] == '#') continue;
		(nf, flds) := sys->tokenize(ln, "\t");
		if(nf >= 2){
			k := M->tolower(M->trim(hd flds));
			v := M->trim(hd tl flds);
			if(v != "" && real v > 0.0){
				acc = ref SyncKV("currency", k, v) :: acc;
				got = 1;
			}
		}
	}
	return (got, acc);
}

sync_9p_worker(delay_ms: int, outc: chan of ref Sync9pMsg)
{
	sys->pctl(Sys->FORKFD | Sys->FORKNS, nil);
	if(delay_ms > 0)
		sys->sleep(delay_ms);

	items: list of ref SyncKV;

	have_nw := 0;
	nwaddr := M->trim(read_small_file("/tmp/networth.addr"));
	if(nwaddr != ""){
		sys->unmount(nil, "/mnt/networth");
		(ok, c) := sys->dial(nwaddr, nil);
		if(ok >= 0 && sys->mount(c.dfd, nil, "/mnt/networth", Sys->MREPL, nil) >= 0)
			(have_nw, items) = collect_nw_components(read_small_file("/mnt/networth/components"), items);
	}
	if(!have_nw)
		(have_nw, items) = collect_nw_tsv_fallback("/usr/inferno/lib/networth.tsv", items);

	paddr := M->trim(read_small_file("/tmp/property.addr"));
	if(paddr != ""){
		sys->unmount(nil, "/mnt/property");
		(okp, cp) := sys->dial(paddr, nil);
		if(okp >= 0 && sys->mount(cp.dfd, nil, "/mnt/property", Sys->MREPL, nil) >= 0)
			(nil, items) = collect_prop_summary(read_small_file("/mnt/property/summary"), items);
	}

	spaddr := M->trim(read_small_file("/tmp/spend.addr"));
	if(spaddr != ""){
		sys->unmount(nil, "/mnt/spend");
		(ok2, c2) := sys->dial(spaddr, nil);
		if(ok2 >= 0 && sys->mount(c2.dfd, nil, "/mnt/spend", Sys->MREPL, nil) >= 0){
			val := M->trim(read_small_file("/mnt/spend/annual_spend"));
			if(val != "" && real val > 0.0)
				items = ref SyncKV("spend", "annual_spend", val) :: items;
		}
	}

	have_inf := 0;
	infaddr := M->trim(read_small_file("/tmp/inflation.addr"));
	if(infaddr != ""){
		sys->unmount(nil, "/mnt/inflation");
		(ok3, c3) := sys->dial(infaddr, nil);
		if(ok3 >= 0 && sys->mount(c3.dfd, nil, "/mnt/inflation", Sys->MREPL, nil) >= 0)
			(have_inf, items) = collect_inflation_summary(read_small_file("/mnt/inflation/summary"), items);
	}
	if(!have_inf)
		(have_inf, items) = collect_inflation_tsv_fallback("/usr/inferno/lib/nz_inflation.tsv", items);

	have_fx := 0;
	fxaddr := M->trim(read_small_file("/tmp/currency.addr"));
	if(fxaddr != ""){
		sys->unmount(nil, "/mnt/currency");
		(ok4, c4) := sys->dial(fxaddr, nil);
		if(ok4 >= 0 && sys->mount(c4.dfd, nil, "/mnt/currency", Sys->MREPL, nil) >= 0)
			(have_fx, items) = collect_currency_rates(read_small_file("/mnt/currency/rates"), items);
	}
	if(!have_fx)
		(have_fx, items) = collect_currency_rates(read_small_file("/usr/inferno/lib/fx_rates.tsv"), items);

	outc <-= ref Sync9pMsg(items);
}

lookup_sync_kv(items: list of ref SyncKV, src, key: string): (int, string)
{
	for(l := items; l != nil; l = tl l){
		kv := hd l;
		if(kv.src == src && kv.key == key)
			return (1, kv.val);
	}
	return (0, "");
}

apply_9p_sync(b: ref Book, srv: ref Styxserver, msg: ref Sync9pMsg): (int, string)
{
	if(b == nil || msg == nil || msg.items == nil)
		return (0, "No 9P peers ready (start Net Worth, Property, Spending, or Inflation)");
	rules := load_sync_rules();
	if(rules == nil)
		return (0, "Configure /usr/inferno/lib/improv_sync.tsv for 9P sync");

	orig_scen := b.cur_scen;
	if(orig_scen > 0)
		M->apply_scenario_raw(b, 0);

	changed := 0;
	parts := "";
	for(rl := rules; rl != nil; rl = tl rl){
		r := hd rl;
		(ok, val) := lookup_sync_kv(msg.items, r.src, r.field);
		if(!ok) continue;
		if(r.sheet == "*"){
			for(nl := b.names; nl != nil; nl = tl nl){
				nr := hd nl;
				if(M->tolower(nr.name) == M->tolower(r.target) && nr.sheetidx >= 0){
					M->commit_cell_raw(b, nr.sheetidx, nr.row, nr.col, val);
					changed++;
					if(parts != "") parts += ", ";
					parts += nr.name + "=" + val;
					break;
				}
			}
		}else{
			si := M->findsheet(b, r.sheet);
			(row, col, aok) := M->parse_a1(r.target);
			if(si >= 0 && aok){
				M->commit_cell_raw(b, si, row, col, val);
				changed++;
				if(parts != "") parts += ", ";
				parts += r.target + "=" + val;
			}
		}
	}

	if(orig_scen > 0 && b.scenarios != nil && orig_scen < len b.scenarios)
		M->apply_scenario_raw(b, orig_scen);

	if(changed > 0){
		F->recalc(b);
		emit_event(srv, "recalc\n");
		return (1, "Synced " + parts);
	}
	return (0, "No matching 9P sync targets in workbook");
}

safe_ctl_path(path: string): int
{
	p := M->trim(path);
	if(len p == 0)
		return 0;
	ok_pref := 0;
	if(len p > 13 && p[0:13] == "/usr/inferno/")
		ok_pref = 1;
	else if(len p > 5 && p[0:5] == "/tmp/")
		ok_pref = 1;
	if(!ok_pref)
		return 0;
	(nil, segs) := sys->tokenize(p, "/");
	for(l := segs; l != nil; l = tl l)
		if(hd l == "..")
			return 0;
	return 1;
}
