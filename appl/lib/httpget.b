implement Httpget;

#
# appl/lib/httpget.b — Native pure-Limbo HTTP/1.1 + HTTPS (TLS 1.3 via $Tls) client
#
# Replaces external host curl (/dis/os.dis) across Inferno64 apps so networking
# works identically on macOS, Linux, and Plan 9 / 9front without FORKFD issues.
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "sh.m";
include "dial.m";
	dial: Dial;
include "tls.m";
	tls: Tls;
include "filter.m";
	inflate: Filter;
include "httpget.m";

DEF_UA: con "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";
DEF_MAXBYTES: con 4 * 1024 * 1024;
MAX_REDIRECTS: con 8;

init()
{
	sys = load Sys Sys->PATH;
	dial = load Dial Dial->PATH;
	tls = load Tls Tls->PATH;
	inflate = load Filter Filter->INFLATEPATH;
	# Ensure /net/cs and /dev/tls (#a) are available even in headless CLI mode
	(ok, nil) := sys->stat("/net/cs");
	if(ok < 0){
		csready := chan of int;
		spawn start_cs(csready);
		<-csready;
	}
	(tok, nil) := sys->stat("/dev/tls");
	if(tok < 0)
		sys->bind("#T", "/dev", Sys->MAFTER);
}

start_cs(done: chan of int)
{
	sys->pctl(Sys->NEWPGRP | Sys->NEWFD, 0 :: 1 :: 2 :: nil);
	cs := load Command "/dis/ndb/cs.dis";
	if(cs != nil)
		cs->init(nil, "ndb/cs" :: nil);
	done <-= 1;
}

tolower(s: string): string
{
	out := "";
	for(i := 0; i < len s; i++){
		c := s[i];
		if(c >= 'A' && c <= 'Z')
			c = c - 'A' + 'a';
		out[i] = c;
	}
	return out;
}

trim(s: string): string
{
	a := 0; b := len s;
	while(a < b && (s[a] == ' ' || s[a] == '\t' || s[a] == '\r' || s[a] == '\n')) a++;
	while(b > a && (s[b-1] == ' ' || s[b-1] == '\t' || s[b-1] == '\r' || s[b-1] == '\n')) b--;
	return s[a:b];
}

str_index(hay, needle: string): int
{
	nh := len hay; nn := len needle;
	if(nn == 0) return 0;
	for(i := 0; i + nn <= nh; i++)
		if(hay[i:i+nn] == needle)
			return i;
	return -1;
}

has_ctl_chars(s: string): int
{
	for(i := 0; i < len s; i++){
		c := s[i];
		if(c == '\r' || c == '\n' || c == 0)
			return 1;
	}
	return 0;
}

valid_hdr_name(k: string): int
{
	if(len k == 0)
		return 0;
	for(i := 0; i < len k; i++){
		c := k[i];
		if(c <= 32 || c >= 127 || c == ':')
			return 0;
	}
	return 1;
}

# Parse http(s)://host[:port][/path] -> (scheme, host, port, path, err)
parse_url(url: string): (string, string, string, string, string)
{
	if(has_ctl_chars(url))
		return (nil, nil, nil, nil, "invalid control character in URL");
	scheme := "";
	rest := "";
	if(len url >= 8 && tolower(url[0:8]) == "https://"){
		scheme = "https";
		rest = url[8:];
	} else if(len url >= 7 && tolower(url[0:7]) == "http://"){
		scheme = "http";
		rest = url[7:];
	} else {
		return (nil, nil, nil, nil, "unsupported URL scheme: " + url);
	}

	# Strip fragment #...
	hi := str_index(rest, "#");
	if(hi >= 0) rest = rest[0:hi];

	slash := str_index(rest, "/");
	qmark := str_index(rest, "?");
	hostport := rest;
	path := "/";
	if(slash >= 0 && (qmark < 0 || slash < qmark)){
		hostport = rest[0:slash];
		path = rest[slash:];
	} else if(qmark >= 0){
		hostport = rest[0:qmark];
		path = "/" + rest[qmark:];
	}

	host := hostport;
	port := "80";
	if(scheme == "https") port = "443";
	colon := str_index(hostport, ":");
	if(colon >= 0){
		host = hostport[0:colon];
		port = hostport[colon+1:];
	}
	if(host == "")
		return (nil, nil, nil, nil, "empty host in URL: " + url);
	return (scheme, host, port, path, nil);
}

resolve_redirect(cur_url, loc: string): string
{
	loc = trim(loc);
	if(loc == "") return "";
	if(len loc >= 8 && tolower(loc[0:8]) == "https://") return loc;
	if(len loc >= 7 && tolower(loc[0:7]) == "http://") return loc;
	(scheme, host, port, cur_path, err) := parse_url(cur_url);
	if(err != nil) return loc;
	if(len loc >= 2 && loc[0:2] == "//")
		return scheme + ":" + loc;
	hp := host;
	if((scheme == "https" && port != "443") || (scheme == "http" && port != "80"))
		hp += ":" + port;
	if(loc[0] == '/')
		return scheme + "://" + hp + loc;
	# Relative to current directory
	dir := "/";
	for(i := len cur_path - 1; i >= 0; i--){
		if(cur_path[i] == '/'){
			dir = cur_path[0:i+1];
			break;
		}
	}
	return scheme + "://" + hp + dir + loc;
}

has_header(headers: list of (string, string), name: string): int
{
	ln := tolower(name);
	for(l := headers; l != nil; l = tl l){
		(k, nil) := hd l;
		if(tolower(k) == ln)
			return 1;
	}
	return 0;
}

strip_sensitive_headers(headers: list of (string, string)): list of (string, string)
{
	out: list of (string, string);
	for(l := headers; l != nil; l = tl l){
		(k, v) := hd l;
		lk := tolower(k);
		if(lk == "authorization" || lk == "cookie" || lk == "proxy-authorization")
			continue;
		out = (k, v) :: out;
	}
	# Preserve original order
	rev: list of (string, string);
	for(l = out; l != nil; l = tl l)
		rev = hd l :: rev;
	return rev;
}

append_bytes(buf: array of byte, n: int, src: array of byte, sn: int, maxb: int): (array of byte, int)
{
	if(sn <= 0) return (buf, n);
	if(maxb > 0 && n + sn > maxb)
		sn = maxb - n;
	if(sn <= 0) return (buf, n);
	if(n + sn > len buf){
		ncap := len buf * 2;
		if(ncap < 8192) ncap = 8192;
		while(ncap < n + sn) ncap *= 2;
		if(maxb > 0 && ncap > maxb) ncap = maxb;
		nb := array[ncap] of byte;
		if(n > 0) nb[0:] = buf[0:n];
		buf = nb;
	}
	buf[n:] = src[0:sn];
	return (buf, n + sn);
}

# Decode HTTP/1.1 Transfer-Encoding: chunked
decode_chunked(raw: array of byte): array of byte
{
	out := array[len raw] of byte;
	on := 0;
	i := 0;
	n := len raw;
	while(i < n){
		# Read hex chunk size line
		le := i;
		while(le < n && raw[le] != byte '\n')
			le++;
		line := trim(string raw[i:le]);
		# Strip optional ;chunk-ext
		sc := str_index(line, ";");
		if(sc >= 0) line = trim(line[0:sc]);
		if(le < n) i = le + 1;
		else break;
		if(line == "") continue;
		csz := 0;
		for(k := 0; k < len line; k++){
			c := line[k];
			v := -1;
			if(c >= '0' && c <= '9') v = c - '0';
			else if(c >= 'a' && c <= 'f') v = 10 + c - 'a';
			else if(c >= 'A' && c <= 'F') v = 10 + c - 'A';
			if(v < 0) break;
			csz = csz * 16 + v;
		}
		if(csz <= 0) break;
		if(i + csz > n) csz = n - i;
		out[on:] = raw[i:i+csz];
		on += csz;
		i += csz;
		# Skip trailing CRLF after chunk payload
		if(i < n && raw[i] == byte '\r') i++;
		if(i < n && raw[i] == byte '\n') i++;
	}
	res := array[on] of byte;
	if(on > 0) res[0:] = out[0:on];
	return res;
}

# Decompress gzip body using Inferno's built-in Filter->INFLATE
gunzip(raw: array of byte, maxb: int): array of byte
{
	if(inflate == nil || len raw < 10)
		return raw;
	if(raw[0] != byte 16r1f || raw[1] != byte 16r8b || raw[2] != byte 8)
		return raw;
	flg := int raw[3];
	pos := 10;
	if(flg & 4){	# FEXTRA
		if(pos + 2 > len raw) return raw;
		xlen := int raw[pos] | (int raw[pos+1] << 8);
		pos += 2 + xlen;
	}
	if(flg & 8){	# FNAME
		while(pos < len raw && raw[pos] != byte 0) pos++;
		pos++;
	}
	if(flg & 16){	# FCOMMENT
		while(pos < len raw && raw[pos] != byte 0) pos++;
		pos++;
	}
	if(flg & 2)	# FHCRC
		pos += 2;
	if(pos >= len raw)
		return raw;

	inflate->init();
	rq := inflate->start("");	# raw deflate stream after gzip header
	if(rq == nil)
		return raw;
	out := array[8192] of byte;
	on := 0;
Inflate:
	for(;;){
		pick m := <-rq {
		Fill =>
			if(pos >= len raw){
				m.reply <-= 0;
			} else {
				avail := len raw - pos;
				if(avail > len m.buf) avail = len m.buf;
				m.buf[0:] = raw[pos:pos+avail];
				pos += avail;
				m.reply <-= avail;
			}
		Result =>
			(out, on) = append_bytes(out, on, m.buf, len m.buf, maxb);
			m.reply <-= 0;
		Finished =>
			break Inflate;
		Error =>
			return raw;
		}
	}
	res := array[on] of byte;
	if(on > 0) res[0:] = out[0:on];
	return res;
}

do_request(method, url: string, headers: list of (string, string), reqbody: array of byte, maxbytes: int): (ref Resp, string)
{
	if(sys == nil) init();
	if(maxbytes <= 0) maxbytes = DEF_MAXBYTES;
	if(has_ctl_chars(method) || !valid_hdr_name(method))
		return (nil, "invalid HTTP method");
	for(hl0 := headers; hl0 != nil; hl0 = tl hl0){
		(hk, hv) := hd hl0;
		if(!valid_hdr_name(hk) || has_ctl_chars(hv))
			return (nil, "invalid HTTP header: " + hk);
	}

	cur_url := url;
	cur_method := method;
	cur_body := reqbody;
	cur_headers := headers;

	for(hop := 0; hop <= MAX_REDIRECTS; hop++){
		(scheme, host, port, path, perr) := parse_url(cur_url);
		if(perr != nil)
			return (nil, perr);

		conn := dial->dial(dial->netmkaddr(host, "tcp", port), nil);
		if(conn == nil)
			return (nil, sys->sprint("dial %s:%s: %r", host, port));

		fd := conn.dfd;
		if(scheme == "https"){
			if(tls == nil)
				return (nil, "cannot load $Tls module");
			(tfd, terr) := tls->tlsclient(fd, host);
			if(terr != nil || tfd == nil)
				return (nil, "tls " + host + ": " + terr);
			fd = tfd;
		}

		# Build HTTP/1.1 request
		hosthdr := host;
		if((scheme == "https" && port != "443") || (scheme == "http" && port != "80"))
			hosthdr += ":" + port;

		req := cur_method + " " + path + " HTTP/1.1\r\n";
		req += "Host: " + hosthdr + "\r\n";
		if(!has_header(cur_headers, "User-Agent"))
			req += "User-Agent: " + DEF_UA + "\r\n";
		if(!has_header(cur_headers, "Accept"))
			req += "Accept: */*\r\n";
		if(!has_header(cur_headers, "Accept-Encoding")){
			if(inflate != nil)
				req += "Accept-Encoding: gzip\r\n";
			else
				req += "Accept-Encoding: identity\r\n";
		}
		req += "Connection: close\r\n";
		for(l := cur_headers; l != nil; l = tl l){
			(k, v) := hd l;
			req += k + ": " + v + "\r\n";
		}
		if(cur_body != nil && len cur_body > 0){
			if(!has_header(cur_headers, "Content-Length"))
				req += sys->sprint("Content-Length: %d\r\n", len cur_body);
		}
		req += "\r\n";

		rb := array of byte req;
		if(sys->write(fd, rb, len rb) != len rb)
			return (nil, sys->sprint("write request to %s: %r", host));
		if(cur_body != nil && len cur_body > 0){
			if(sys->write(fd, cur_body, len cur_body) != len cur_body)
				return (nil, sys->sprint("write body to %s: %r", host));
		}

		# Read response with early-stop once Content-Length or chunked EOF (0\r\n\r\n) arrives
		raw := array[32768] of byte;
		rn := 0;
		tmp := array[65536] of byte;
		lim := maxbytes + 32768;
		hend := -1;
		bstart := -1;
		code := 0;
		stline := "";
		location := "";
		ctype := "";
		chunked := 0;
		is_gzip := 0;
		clen := -1;

		while(rn < lim){
			nr := sys->read(fd, tmp, len tmp);
			if(nr <= 0)
				break;
			(raw, rn) = append_bytes(raw, rn, tmp, nr, lim);

			# Parse headers as soon as \r\n\r\n (or \n\n) arrives
			if(hend < 0){
				for(i := 0; i + 3 < rn; i++){
					if(raw[i] == byte '\r' && raw[i+1] == byte '\n' && raw[i+2] == byte '\r' && raw[i+3] == byte '\n'){
						hend = i; bstart = i + 4; break;
					}
				}
				if(hend < 0){
					for(j := 0; j + 1 < rn; j++){
						if(raw[j] == byte '\n' && raw[j+1] == byte '\n'){
							hend = j; bstart = j + 2; break;
						}
					}
				}
				if(hend >= 0){
					hdr_str := string raw[0:hend];
					(nil, hlines) := sys->tokenize(hdr_str, "\r\n");
					if(hlines != nil){
						stline = hd hlines;
						(nf, sflds) := sys->tokenize(stline, " \t");
						if(nf >= 2)
							code = int hd tl sflds;
						for(hl := tl hlines; hl != nil; hl = tl hl){
							ln := hd hl;
							ci := str_index(ln, ":");
							if(ci <= 0) continue;
							k := tolower(trim(ln[0:ci]));
							v := trim(ln[ci+1:]);
							case k {
							"location" => location = v;
							"content-type" => ctype = v;
							"content-length" => clen = int v;
							"transfer-encoding" =>
								if(str_index(tolower(v), "chunked") >= 0) chunked = 1;
							"content-encoding" =>
								if(str_index(tolower(v), "gzip") >= 0) is_gzip = 1;
							}
						}
					}
					# Don't wait for body on redirects
					if((code == 301 || code == 302 || code == 303 || code == 307 || code == 308) && location != "")
						break;
				}
			}

			# Stop immediately once full body has been received (no waiting for TCP FIN!)
			if(hend >= 0){
				got := rn - bstart;
				if(clen >= 0 && got >= clen)
					break;
				if(chunked && got >= 5){
					if(raw[rn-5] == byte '0' && raw[rn-4] == byte '\r' && raw[rn-3] == byte '\n' && raw[rn-2] == byte '\r' && raw[rn-1] == byte '\n'){
						if(got == 5 || (got >= 7 && raw[rn-7] == byte '\r' && raw[rn-6] == byte '\n'))
							break;
					}
				}
			}
		}
		fd = nil;
		if(rn == 0)
			return (nil, "empty response from " + host);
		if(hend < 0)
			return (nil, "malformed HTTP response from " + host);
		if(stline == "")
			return (nil, "missing HTTP status line from " + host);

		# Handle redirects (block HTTPS -> HTTP downgrade & strip credentials cross-origin)
		if((code == 301 || code == 302 || code == 303 || code == 307 || code == 308) && location != ""){
			next_url := resolve_redirect(cur_url, location);
			if(next_url == "")
				return (nil, "invalid redirect from " + cur_url);
			(nscheme, nhost, nport, nil, nerr) := parse_url(next_url);
			if(nerr != nil)
				return (nil, "invalid redirect target: " + nerr);
			if(scheme == "https" && nscheme != "https")
				return (nil, "refused insecure redirect downgrade from https to " + nscheme);
			if(nscheme != scheme || tolower(nhost) != tolower(host) || nport != port)
				cur_headers = strip_sensitive_headers(cur_headers);
			cur_url = next_url;
			if(code == 303 || ((code == 301 || code == 302) && cur_method == "POST")){
				cur_method = "GET";
				cur_body = nil;
			}
			continue;
		}

		blen := rn - bstart;
		if(clen >= 0 && blen > clen)
			blen = clen;
		body := array[blen] of byte;
		if(blen > 0) body[0:] = raw[bstart:bstart+blen];
		if(chunked)
			body = decode_chunked(body);
		if(is_gzip)
			body = gunzip(body, maxbytes);

		return (ref Resp(code, stline, ctype, cur_url, body), nil);
	}
	return (nil, "too many redirects for " + url);
}

get(url: string, headers: list of (string, string), maxbytes: int): (ref Resp, string)
{
	return do_request("GET", url, headers, nil, maxbytes);
}

post(url: string, headers: list of (string, string), body: array of byte, maxbytes: int): (ref Resp, string)
{
	return do_request("POST", url, headers, body, maxbytes);
}

get_file(url, outpath: string, headers: list of (string, string), maxbytes: int): (int, string)
{
	(resp, err) := get(url, headers, maxbytes);
	if(err != nil)
		return (0, err);
	if(resp.code < 200 || resp.code >= 300)
		return (resp.code, sys->sprint("HTTP %d (%s)", resp.code, resp.status));
	fd := sys->create(outpath, Sys->OWRITE, 8r600);
	if(fd == nil)
		return (resp.code, sys->sprint("create %s: %r", outpath));
	off := 0;
	n := len resp.body;
	while(off < n){
		chunk := n - off;
		if(chunk > 32768) chunk = 32768;
		w := sys->write(fd, resp.body[off:off+chunk], chunk);
		if(w != chunk)
			return (resp.code, sys->sprint("write %s: %r", outpath));
		off += w;
	}
	return (resp.code, nil);
}
