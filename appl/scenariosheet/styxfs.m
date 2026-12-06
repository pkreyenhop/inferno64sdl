StyxFS: module
{
	PATH: con "/dis/scenariosheet/styxfs.dis";

	FsReq: adt {
		q:       big;
		offset:  big;
		count:   int;
		data:    array of byte;
		iswrite: int;
		rreply:  chan of (array of byte, string);
		wreply:  chan of (int, string);
	};

	init: fn(m: Model, f: Formula, io: SheetIO);

	start:        fn(mountpt: string): (ref Styxservers->Styxserver, chan of ref Styxservers->Navop, chan of ref FsReq);
	shutdown:     fn(mountpt: string);
	emit_event:   fn(srv: ref Styxservers->Styxserver, line: string);
	handle_navop: fn(b: ref Model->Book, op: ref Styxservers->Navop);
	handle_fsreq: fn(srv: ref Styxservers->Styxserver, b: ref Model->Book, cur_sheet: int, req: ref FsReq): (ref Model->Book, int, int);
};
