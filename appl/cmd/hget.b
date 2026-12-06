implement Hget;

#
# hget — Native Plan 9-style HTTP/HTTPS fetcher written in pure Limbo ($Tls)
#
# Usage:
#   hget [-v] [-o file] [-H 'Key: Value'] [-p body] url
#   hget -t   (test live HTTPS endpoints used by Inferno64 apps)
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "httpget.m";
	httpget: Httpget;

Hget: module
{
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	httpget = load Httpget Httpget->PATH;
	if(httpget == nil){
		sys->fprint(sys->fildes(2), "hget: cannot load %s: %r\n", Httpget->PATH);
		raise "fail:load";
	}
	httpget->init();

	if(args != nil) args = tl args;

	outpath := "";
	postbody := "";
	has_post := 0;
	verbose := 0;
	headers: list of (string, string);
	url := "";

	while(args != nil){
		a := hd args;
		args = tl args;
		if(a == "-t"){
			run_selftest();
			return;
		} else if(a == "-v"){
			verbose = 1;
		} else if(a == "-o" && args != nil){
			outpath = hd args;
			args = tl args;
		} else if(a == "-p" && args != nil){
			postbody = hd args;
			has_post = 1;
			args = tl args;
		} else if(a == "-H" && args != nil){
			hv := hd args;
			args = tl args;
			ci := -1;
			for(i := 0; i < len hv; i++){
				if(hv[i] == ':'){ ci = i; break; }
			}
			if(ci > 0){
				k := hv[0:ci];
				v := hv[ci+1:];
				while(len v > 0 && (v[0] == ' ' || v[0] == '\t')) v = v[1:];
				headers = (k, v) :: headers;
			}
		} else {
			url = a;
		}
	}

	if(url == ""){
		sys->fprint(sys->fildes(2), "usage: hget [-v] [-o file] [-H 'Key: Value'] [-p body] url\n");
		raise "fail:usage";
	}

	resp: ref Httpget->Resp;
	err: string;
	if(has_post)
		(resp, err) = httpget->post(url, headers, array of byte postbody, 8 * 1024 * 1024);
	else
		(resp, err) = httpget->get(url, headers, 8 * 1024 * 1024);

	if(err != nil){
		sys->fprint(sys->fildes(2), "hget: %s\n", err);
		raise "fail:http";
	}
	if(verbose)
		sys->fprint(sys->fildes(2), "%s (%d bytes, %s)\n", resp.status, len resp.body, resp.final_url);

	if(outpath != ""){
		fd := sys->create(outpath, Sys->OWRITE, 8r644);
		if(fd == nil){
			sys->fprint(sys->fildes(2), "hget: create %s: %r\n", outpath);
			raise "fail:write";
		}
		write_all(fd, resp.body);
	} else {
		write_all(sys->fildes(1), resp.body);
	}
}

write_all(fd: ref Sys->FD, data: array of byte)
{
	off := 0;
	n := len data;
	while(off < n){
		chunk := n - off;
		if(chunk > 32768) chunk = 32768;
		w := sys->write(fd, data[off:off+chunk], chunk);
		if(w <= 0) break;
		off += w;
	}
}

run_selftest()
{
	urls := array[] of {
		("HN Algolia",    "https://hn.algolia.com/api/v1/search?tags=front_page&hitsPerPage=1"),
		("Yahoo VT",      "https://query1.finance.yahoo.com/v8/finance/chart/VT?range=1d&interval=5m"),
		("ECB FX",        "https://api.frankfurter.app/latest?from=NZD&to=USD,EUR,GBP"),
		("Open-Meteo",    "https://api.open-meteo.com/v1/forecast?latitude=-41.29&longitude=174.78&current=temperature_2m"),
		("QV Karori",     "https://www.qv.co.nz/property-search/property-details/000000/"),
		("Homes Karori",  "https://homes.co.nz/address/wellington/karori/example/123-example-road/abc"),
		("OneRoof",       "https://www.oneroof.co.nz/estimate/example-road"),
		("Wikipedia",     "https://en.wikipedia.org/api/rest_v1/page/summary/Inferno_(operating_system)"),
		("Std Ebooks",    "https://standardebooks.org/ebooks"),
	};

	for(i := 0; i < len urls; i++){
		(name, u) := urls[i];
		(resp, err) := httpget->get(u, nil, 1500000);
		if(err != nil)
			sys->print("FAIL %-14s : %s\n", name, err);
		else
			sys->print("OK   %-14s : HTTP %d (%d bytes)\n", name, resp.code, len resp.body);
	}
}
