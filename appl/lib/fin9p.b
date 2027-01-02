implement Fin9p;

#
# fin9p — Shared 9P/Styx server & peer-mount library for the Finance Suite.
# Encapsulates Rules 2, 3, 7, and 8 from FINANCE_APPS.md:
#   - Local pipe mount + loopback TCP listener with /tmp/<app>.addr
#   - Self-dial shutdown to unblock sys->listen cleanly (no panic: cclose)
#   - Dedicated nav_loop and non-blocking styx_loop (no close/walk deadlocks)
#   - Dedicated ev_loop for per-client blocking /mnt/<app>/event readers
#

include "sys.m";
	sys: Sys;
include "styx.m";
	styx: Styx;
	Tmsg, Rmsg: import styx;
include "styxservers.m";
	styxservers: Styxservers;
	Styxserver, Navigator, Navop: import styxservers;
include "fin9p.m";

EV_READ, EV_FLUSH, EV_CLUNK, EV_EMIT, EV_CLOSE: con iota;

EvWaiter: adt {
	srv: ref Styxserver;
	msg: ref Tmsg.Read;
};

init()
{
	sys = load Sys Sys->PATH;
	styx = load Styx Styx->PATH;
	styxservers = load Styxservers Styxservers->PATH;
	styx->init();
	styxservers->init(styx);
}

start(mountpt, addrfile: string, port0, port1: int, files: array of string, ctl_q, event_q: int): ref Server
{
	if(sys == nil)
		init();

	p := array[2] of ref Sys->FD;
	if(sys->pipe(p) < 0){
		sys->fprint(sys->fildes(2), "fin9p: pipe failed: %r\n");
		raise "fail:pipe";
	}

	s := ref Server;
	s.mountpt = mountpt;
	s.addrfile = addrfile;
	s.port0 = port0;
	s.port1 = port1;
	s.files = files;
	s.ctl_q = ctl_q;
	s.event_q = event_q;
	s.closing = 0;
	s.bound_addr = "";
	s.reqc = chan of ref FsReq;
	s.evc = chan of ref EvOp;

	navc := chan of ref Navop;
	spawn nav_loop(s, navc);
	spawn ev_loop(s.evc);

	nav := Navigator.new(navc);
	(tchan, srv) := Styxserver.new(p[0], nav, big 0);
	s.srv = srv;
	spawn styx_loop(s, tchan, srv);

	spawn mount_local(p[1], mountpt);
	spawn start_tcp_listener(s, navc);

	return s;
}

Server.emit(s: self ref Server, ev: string)
{
	if(s == nil || s.closing || s.evc == nil)
		return;
	s.evc <-= ref EvOp(EV_EMIT, nil, nil, 0, 0, ev);
}

Server.shutdown(s: self ref Server)
{
	if(s == nil)
		return;
	s.closing = 1;
	if(s.addrfile != "")
		sys->remove(s.addrfile);
	if(s.evc != nil)
		s.evc <-= ref EvOp(EV_CLOSE, nil, nil, 0, 0, "");
	if(s.bound_addr != ""){
		sys->dial(s.bound_addr, nil);
		if(s.listen_donec != nil)
			<-s.listen_donec;
		s.bound_addr = "";
	}
	if(s.listen_cfd != nil){
		sys->fprint(s.listen_cfd, "hangup");
		s.listen_cfd = nil;
	}
	for(l := s.tcp_cfds; l != nil; l = tl l)
		if(hd l != nil)
			sys->fprint(hd l, "hangup");
	s.tcp_cfds = nil;
	if(s.mountpt != "")
		sys->unmount(nil, s.mountpt);
	sys->sleep(50);
}

make_dir(s: ref Server, qid: int): ref Sys->Dir
{
	d := ref sys->zerodir;
	u := read_all("/dev/user");
	if(u == "") u = "inferno";
	d.uid = u;
	d.gid = u;
	d.qid.path = big qid;
	if(qid == 0){
		d.name = "/";
		d.qid.qtype = Sys->QTDIR;
		d.mode = Sys->DMDIR | 8r555;
	} else {
		d.name = s.files[qid];
		d.qid.qtype = Sys->QTFILE;
		if(qid == s.ctl_q)
			d.mode = 8r600;
		else
			d.mode = 8r400;
	}
	return d;
}

handle_nav(s: ref Server, nav: ref Navop)
{
	n := len s.files;
	pick op := nav {
	Stat =>
		q := int op.path;
		if(q >= 0 && q < n)
			op.reply <-= (make_dir(s, q), nil);
		else
			op.reply <-= (nil, Styxservers->Enotfound);
	Walk =>
		if(op.name == ".."){
			op.reply <-= (make_dir(s, 0), nil);
			return;
		}
		if(int op.path != 0){
			op.reply <-= (nil, Styxservers->Enotdir);
			return;
		}
		for(i := 1; i < n; i++){
			if(s.files[i] == op.name){
				op.reply <-= (make_dir(s, i), nil);
				return;
			}
		}
		op.reply <-= (nil, Styxservers->Enotfound);
	Readdir =>
		idx := op.offset + 1;
		cnt := 0;
		while(idx < n && cnt < op.count){
			op.reply <-= (make_dir(s, idx), nil);
			idx++;
			cnt++;
		}
		op.reply <-= (nil, nil);
	}
}

nav_loop(s: ref Server, navc: chan of ref Navop)
{
	while((nav := <-navc) != nil)
		handle_nav(s, nav);
}

ev_loop(evc: chan of ref EvOp)
{
	waiters: list of ref EvWaiter;
	while((op := <-evc) != nil){
		case op.kind {
		EV_READ =>
			waiters = ref EvWaiter(op.srv, op.msg) :: waiters;
		EV_FLUSH =>
			nw: list of ref EvWaiter;
			for(l := waiters; l != nil; l = tl l){
				w := hd l;
				if(w.srv == op.srv && w.msg.tag == op.tag)
					continue;
				nw = w :: nw;
			}
			waiters = nw;
		EV_CLUNK =>
			nw: list of ref EvWaiter;
			for(l := waiters; l != nil; l = tl l){
				w := hd l;
				if(w.srv == op.srv && w.msg.fid == op.fid)
					continue;
				nw = w :: nw;
			}
			waiters = nw;
		EV_EMIT =>
			b := array of byte op.data;
			for(l := waiters; l != nil; l = tl l){
				w := hd l;
				w.srv.reply(ref Rmsg.Read(w.msg.tag, b));
			}
			waiters = nil;
		EV_CLOSE =>
			for(l := waiters; l != nil; l = tl l){
				w := hd l;
				w.srv.reply(ref Rmsg.Read(w.msg.tag, array[0] of byte));
			}
			waiters = nil;
			return;
		}
	}
}

styx_loop(s: ref Server, tchan: chan of ref Tmsg, srv: ref Styxserver)
{
	while((gm := <-tchan) != nil){
		pick m := gm {
		Readerror =>
			return;
		Read =>
			if(s.closing){
				srv.reply(ref Rmsg.Error(m.tag, "shutting down"));
				continue;
			}
			c := srv.getfid(m.fid);
			if(c != nil && s.event_q > 0 && int c.path == s.event_q){
				s.evc <-= ref EvOp(EV_READ, srv, m, m.tag, m.fid, "");
				continue;
			}
			s.reqc <-= ref FsReq(srv, gm);
		Write =>
			if(s.closing){
				srv.reply(ref Rmsg.Error(m.tag, "shutting down"));
				continue;
			}
			s.reqc <-= ref FsReq(srv, gm);
		Flush =>
			if(!s.closing && s.event_q > 0)
				s.evc <-= ref EvOp(EV_FLUSH, srv, nil, m.oldtag, 0, "");
			srv.default(gm);
		Clunk =>
			if(!s.closing && s.event_q > 0)
				s.evc <-= ref EvOp(EV_CLUNK, srv, nil, 0, m.fid, "");
			srv.default(gm);
		* =>
			srv.default(gm);
		}
	}
}

mount_local(fd: ref Sys->FD, mountpt: string)
{
	sys->mount(fd, nil, mountpt, Sys->MREPL, nil);
}

start_tcp_listener(s: ref Server, navc: chan of ref Navop)
{
	c: Sys->Connection;
	addr := "";
	for(port := s.port0; port <= s.port1; port++){
		a := sys->sprint("tcp!127.0.0.1!%d", port);
		(ok, lc) := sys->announce(a);
		if(ok >= 0){
			c = lc;
			addr = a;
			break;
		}
	}
	if(addr == "")
		return;

	s.bound_addr = addr;
	s.listen_cfd = c.cfd;
	s.listen_donec = chan of int;

	if(s.addrfile != ""){
		fd := sys->create(s.addrfile, Sys->OWRITE, 8r600);
		if(fd != nil){
			b := array of byte (addr + "\n");
			sys->write(fd, b, len b);
		}
	}

	for(;;){
		(lok, nc) := sys->listen(c);
		if(lok < 0 || s.closing)
			break;
		dfd := sys->open(nc.dir + "/data", Sys->ORDWR);
		if(dfd != nil){
			if(nc.cfd != nil)
				s.tcp_cfds = nc.cfd :: s.tcp_cfds;
			(tchan, tsrv) := Styxserver.new(dfd, Navigator.new(navc), big 0);
			dfd = nil;
			spawn styx_loop(s, tchan, tsrv);
		}
	}
	s.listen_donec <-= 1;
}

trim_str(s: string): string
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

mount_peer(addrfile, mountpt: string): int
{
	if(sys == nil)
		sys = load Sys Sys->PATH;
	addr := trim_str(read_all(addrfile));
	if(addr == "")
		return 0;
	(ok, conn) := sys->dial(addr, nil);
	if(ok < 0 || conn.dfd == nil)
		return 0;
	if(sys->mount(conn.dfd, nil, mountpt, Sys->MREPL, nil) < 0)
		return 0;
	return 1;
}

read_all(path: string): string
{
	if(sys == nil)
		sys = load Sys Sys->PATH;
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return "";
	out := "";
	buf := array[8192] of byte;
	for(;;){
		n := sys->read(fd, buf, len buf);
		if(n <= 0)
			break;
		out += string buf[0:n];
	}
	return out;
}

# Allow only normalized paths under /usr/inferno/ or /tmp/ with no ".." traversal
safe_user_path(path: string): int
{
	p := trim_str(path);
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
