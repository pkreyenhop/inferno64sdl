StyxFS: module
{
	PATH: con "/dis/improv/styxfs.dis";

	FsReq: adt {
		q:       big;
		offset:  big;
		count:   int;
		data:    array of byte;
		iswrite: int;
		rreply:  chan of (array of byte, string);
		wreply:  chan of (int, string);
	};

	Sync9pMsg: adt {
		have_nw:   int;
		inv:       string;
		ks_p:      string;
		ks_b:      string;
		nw_src:    string;
		have_prop: int;
		home_val:  string;
		prop_src:  string;
		have_sp:   int;
		spend:     string;
	};

	init: fn(m: Model, f: Formula, io: SheetIO);

	start:          fn(mountpt: string): (ref Styxservers->Styxserver, chan of ref Styxservers->Navop, chan of ref FsReq);
	shutdown:       fn(mountpt: string);
	emit_event:     fn(srv: ref Styxservers->Styxserver, line: string);
	handle_navop:   fn(b: ref Model->Book, op: ref Styxservers->Navop);
	handle_fsreq:   fn(srv: ref Styxservers->Styxserver, b: ref Model->Book, cur_sheet: int, req: ref FsReq): (ref Model->Book, int, int);
	sync_9p_worker: fn(delay_ms: int, outc: chan of ref Sync9pMsg);
	apply_9p_sync:  fn(b: ref Model->Book, srv: ref Styxservers->Styxserver, msg: ref Sync9pMsg): (int, string);
};
