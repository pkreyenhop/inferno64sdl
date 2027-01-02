implement FinanceInit;

#
# finance-init — One-command Finance Suite onboarding, config validator, and 9P mesh checker
#
# Usage:
#   finance-init          Scaffold missing /usr/inferno/lib/* templates, validate configs, check 9P peers
#   finance-init -c       Check-only mode (do not create or copy any files)
#   finance-init -f       Force-overwrite existing configs with /lib/finance/*.example templates
#   finance-init -t       Run headless self-test in /tmp
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "spendrules.m";
	spendrules: Spendrules;

FinanceInit: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

TplSpec: adt {
	src:      string;
	dst_name: string;
	kind:     string;	# "json", "tsv", "kv"
	min_cols: int;
};

PeerSpec: adt {
	name:     string;
	addrfile: string;
	mountpt:  string;
};

TEMPLATES := array[] of {
	TplSpec("/lib/finance/currency.conf.example",         "currency.conf",         "kv",   0),
	TplSpec("/lib/finance/fire.conf.example",             "fire.conf",             "kv",   0),
	TplSpec("/lib/finance/improv_sync.tsv.example",       "improv_sync.tsv",       "tsv",  4),
	TplSpec("/lib/finance/networth_accounts.tsv.example", "networth_accounts.tsv", "tsv",  3),
	TplSpec("/lib/finance/properties.tsv.example",        "properties.tsv",        "tsv",  3),
	TplSpec("/lib/finance/spend_rules.json.example",      "spend_rules.json",      "json", 0),
	TplSpec("/lib/finance/ticker.conf.example",           "ticker.conf",           "kv",   0),
};

PEERS := array[] of {
	PeerSpec("improv",    "/tmp/improv.addr",    "/mnt/improv"),
	PeerSpec("currency",  "/tmp/currency.addr",  "/mnt/currency"),
	PeerSpec("vtstock",   "/tmp/vt.addr",        "/mnt/vt"),
	PeerSpec("inflation", "/tmp/inflation.addr", "/mnt/inflation"),
	PeerSpec("networth",  "/tmp/networth.addr",  "/mnt/networth"),
	PeerSpec("fire",      "/tmp/fire.addr",      "/mnt/fire"),
	PeerSpec("property",  "/tmp/property.addr",  "/mnt/property"),
	PeerSpec("spend",     "/tmp/spend.addr",     "/mnt/spend"),
	PeerSpec("progress",  "/tmp/progress.addr",  "/mnt/progress"),
};

init(nil: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
	spendrules = load Spendrules Spendrules->PATH;
	if(bufio == nil || spendrules == nil){
		sys->fprint(sys->fildes(2), "finance-init: cannot load bufio/spendrules\n");
		raise "fail:load";
	}
	spendrules->init();

	check_only := 0;
	force := 0;
	selftest := 0;
	if(argv != nil){
		for(al := tl argv; al != nil; al = tl al){
			a := hd al;
			case a {
			"-c" => check_only = 1;
			"-f" => force = 1;
			"-t" => selftest = 1;
			"-h" or "--help" =>
				sys->print("usage: finance-init [-c] [-f] [-t]\n");
				return;
			}
		}
	}

	if(selftest){
		run_selftest();
		return;
	}

	base_dir := "/usr/inferno/lib";
	rep_dir := "/usr/inferno/reports";
	if(!check_only){
		ensure_dir("/usr/inferno");
		ensure_dir(base_dir);
		ensure_dir(rep_dir);
	}

	errs := run_setup(base_dir, check_only, force, 1);
	check_peers();
	if(errs > 0){
		sys->fprint(sys->fildes(2), "finance-init: %d validation error(s)\n", errs);
		raise "fail:validate";
	}
}

ensure_dir(path: string)
{
	(ok, nil) := sys->stat(path);
	if(ok < 0)
		sys->create(path, Sys->OREAD, Sys->DMDIR | 8r775);
}

file_exists(path: string): int
{
	(ok, nil) := sys->stat(path);
	return ok >= 0;
}

copy_file(src, dst: string): string
{
	in := sys->open(src, Sys->OREAD);
	if(in == nil)
		return sys->sprint("cannot open %s: %r", src);
	out := sys->create(dst, Sys->OWRITE, 8r664);
	if(out == nil)
		return sys->sprint("cannot create %s: %r", dst);
	buf := array[8192] of byte;
	for(;;){
		n := sys->read(in, buf, len buf);
		if(n < 0)
			return sys->sprint("read error %s: %r", src);
		if(n == 0)
			break;
		if(sys->write(out, buf, n) != n)
			return sys->sprint("write error %s: %r", dst);
	}
	return nil;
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

validate_config(path, kind: string, min_cols: int): (int, string)
{
	if(!file_exists(path))
		return (0, "missing");
	if(kind == "json"){
		(rs, err) := spendrules->load_from(path);
		if(err != nil)
			return (0, err);
		return (1, sys->sprint("valid JSON (%d rules)", len rs.rules));
	}
	ib := bufio->open(path, Bufio->OREAD);
	if(ib == nil)
		return (0, sys->sprint("cannot open: %r"));
	rows := 0;
	bad := 0;
	lno := 0;
	while((line := ib.gets('\n')) != nil){
		lno++;
		ln := trim_str(line);
		if(ln == "" || ln[0] == '#')
			continue;
		rows++;
		if(kind == "tsv"){
			(nf, nil) := sys->tokenize(ln, "\t");
			if(nf < min_cols)
				bad++;
		} else if(kind == "kv"){
			has_eq := 0;
			for(i := 0; i < len ln; i++)
				if(ln[i] == '='){ has_eq = 1; break; }
			if(!has_eq)
				bad++;
		}
	}
	ib.close();
	if(bad > 0)
		return (0, sys->sprint("%d malformed row(s)", bad));
	return (1, sys->sprint("ok (%d entries)", rows));
}

run_setup(base_dir: string, check_only, force, verbose: int): int
{
	if(verbose)
		sys->print("Finance Suite Config (%s):\n", base_dir);
	errs := 0;
	for(i := 0; i < len TEMPLATES; i++){
		t := TEMPLATES[i];
		dst := base_dir + "/" + t.dst_name;
		action := "exists";
		if(!check_only && (force || !file_exists(dst))){
			cerr := copy_file(t.src, dst);
			if(cerr != nil){
				if(verbose)
					sys->print("  [ERR]  %-24s copy failed: %s\n", t.dst_name, cerr);
				errs++;
				continue;
			}
			action = "created";
		}
		(ok, msg) := validate_config(dst, t.kind, t.min_cols);
		if(ok){
			if(verbose)
				sys->print("  [OK]   %-24s (%s) %s\n", t.dst_name, action, msg);
		} else {
			if(verbose)
				sys->print("  [ERR]  %-24s (%s) %s\n", t.dst_name, action, msg);
			errs++;
		}
	}
	return errs;
}

check_peers()
{
	sys->print("\nFinance 9P/Styx Mesh Status:\n");
	live := 0;
	for(i := 0; i < len PEERS; i++){
		p := PEERS[i];
		fd := sys->open(p.addrfile, Sys->OREAD);
		if(fd == nil){
			sys->print("  [OFF]  %-10s (%s not running)\n", p.name, p.mountpt);
			continue;
		}
		buf := array[256] of byte;
		n := sys->read(fd, buf, len buf);
		addr := "";
		if(n > 0)
			addr = trim_str(string buf[0:n]);
		if(addr == ""){
			sys->print("  [OFF]  %-10s (empty %s)\n", p.name, p.addrfile);
			continue;
		}
		(ok, conn) := sys->dial(addr, nil);
		if(ok >= 0 && conn.dfd != nil){
			live++;
			sys->print("  [LIVE] %-10s %s -> %s\n", p.name, p.mountpt, addr);
		} else {
			sys->print("  [STALE]%-10s %s unreachable (%s)\n", p.name, addr, p.addrfile);
		}
	}
	sys->print("\nSummary: %d/%d Finance 9P peers live.\n", live, len PEERS);
}

run_selftest()
{
	tdir := "/tmp/fininit_selftest";
	ensure_dir(tdir);
	errs := run_setup(tdir, 0, 1, 0);
	for(i := 0; i < len TEMPLATES; i++)
		sys->remove(tdir + "/" + TEMPLATES[i].dst_name);
	sys->remove(tdir);
	if(errs != 0){
		sys->fprint(sys->fildes(2), "finance-init: self-test failed (%d errors)\n", errs);
		raise "fail:test";
	}
	sys->print("finance-init: self-test passed (%d templates scaffolded & validated)\n", len TEMPLATES);
}
