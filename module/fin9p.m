Fin9p: module
{
	PATH: con "/dis/lib/fin9p.dis";

	FsReq: adt {
		srv: ref Styxservers->Styxserver;
		gm:  ref Styx->Tmsg;
	};

	Server: adt {
		mountpt:      string;
		addrfile:     string;
		port0:        int;
		port1:        int;
		files:        array of string;
		ctl_q:        int;
		event_q:      int;
		closing:      int;
		bound_addr:   string;
		listen_cfd:   ref Sys->FD;
		listen_donec: chan of int;
		tcp_cfds:     list of ref Sys->FD;
		srv:          ref Styxservers->Styxserver;
		reqc:         chan of ref FsReq;
		evc:          chan of ref EvOp;

		emit:     fn(s: self ref Server, ev: string);
		shutdown: fn(s: self ref Server);
	};

	EvOp: adt {
		kind: int;
		srv:  ref Styxservers->Styxserver;
		msg:  ref Styx->Tmsg.Read;
		tag:  int;
		fid:  int;
		data: string;
	};

	init:           fn();
	start:          fn(mountpt, addrfile: string, port0, port1: int, files: array of string, ctl_q, event_q: int): ref Server;
	mount_peer:     fn(addrfile, mountpt: string): int;
	read_all:       fn(path: string): string;
	safe_user_path: fn(path: string): int;
};
