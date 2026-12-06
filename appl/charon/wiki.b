implement CharonWiki;

include "sys.m";
	sys: Sys;
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "httpget.m";
	httpget: Httpget;
include "json.m";
	json: JSON;
	JValue: import json;
include "wiki.m";

init()
{
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
	httpget = load Httpget Httpget->PATH;
	if(httpget != nil)
		httpget->init();
	json = load JSON JSON->PATH;
	if(json != nil && bufio != nil)
		json->init(bufio);
}

wiki_lang(host: string): string
{
	# Match <lang>.wikipedia.org or <lang>.m.wikipedia.org
	n := len host;
	suf := ".wikipedia.org";
	if(n <= len suf || host[n - len suf:] != suf)
		return "";
	pre := host[0:n - len suf];
	if(len pre > 2 && pre[len pre - 2:] == ".m")
		pre = pre[0:len pre - 2];
	if(len pre == 0 || pre == "www" || pre == "upload" || pre == "commons" || pre == "meta")
		return "";
	# Ensure single label (no dots)
	for(i := 0; i < len pre; i++)
		if(pre[i] == '.') return "";
	return pre;
}

is_wiki_page(host, path, query: string): int
{
	if(wiki_lang(host) == "")
		return 0;
	if(len path >= 6 && path[0:6] == "/wiki/")
		return 1;
	if(path == "/" || path == "")
		return 1;
	if(path == "/w/index.php" && find_sub(query, "search=", 0) >= 0)
		return 1;
	return 0;
}

wiki_headers(): list of (string, string)
{
	return ("User-Agent", "Inferno64-Charon/1.0 (https://github.com/pkreyenhop/inferno64sdl)") ::
		("Accept", "application/json") :: nil;
}

wiki_get_json(url: string): (ref JValue, string)
{
	if(httpget == nil || json == nil || bufio == nil)
		return (nil, "missing httpget/json/bufio");
	(resp, err) := httpget->get(url, wiki_headers(), 2 * 1024 * 1024);
	if(err != nil || resp == nil){
		if(err == nil) err = "empty response";
		return (nil, err);
	}
	if(resp.code >= 400)
		return (nil, sys->sprint("Wikipedia API HTTP %d", resp.code));
	b := bufio->aopen(resp.body);
	if(b == nil)
		return (nil, "bufio aopen failed");
	(jv, jerr) := json->readjson(b);
	if(jerr != nil || jv == nil)
		return (nil, "JSON parse error");
	return (jv, nil);
}

jstr(v: ref JValue, key: string): string
{
	if(v == nil) return "";
	f := v.get(key);
	if(f == nil) return "";
	pick x := f {
	String => return x.s;
	}
	return "";
}

jarr(v: ref JValue): array of ref JValue
{
	if(v == nil) return array[0] of ref JValue;
	pick x := v {
	Array => return x.a;
	}
	return array[0] of ref JValue;
}

to_lower(s: string): string
{
	out := s;
	for(i := 0; i < len out; i++)
		if(out[i] >= 'A' && out[i] <= 'Z')
			out[i] = out[i] + ('a' - 'A');
	return out;
}

trim_s(s: string): string
{
	if(s == nil) return "";
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\r' || s[i] == '\n'))
		i++;
	j := len s;
	while(j > i && (s[j-1] == ' ' || s[j-1] == '\t' || s[j-1] == '\r' || s[j-1] == '\n'))
		j--;
	return s[i:j];
}

find_sub(s, sub: string, start: int): int
{
	ns := len s;
	nsub := len sub;
	if(nsub == 0 || start < 0 || start + nsub > ns)
		return -1;
	for(i := start; i <= ns - nsub; i++)
		if(s[i] == sub[0] && s[i:i+nsub] == sub)
			return i;
	return -1;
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

strip_tags_plain(s: string): string
{
	out := "";
	in_tag := 0;
	for(i := 0; i < len s; i++){
		if(s[i] == '<') in_tag = 1;
		else if(s[i] == '>') in_tag = 0;
		else if(!in_tag) out[len out] = s[i];
	}
	return out;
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

# Extract an attribute value (href, id, etc.) from a tag inner string
get_attr(rawin, lo_in, attr: string): string
{
	pat := attr + "=";
	hi := find_sub(lo_in, pat, 0);
	if(hi < 0)
		return "";
	hv := trim_s(rawin[hi + len pat:]);
	if(len hv == 0)
		return "";
	if(hv[0] == '"' || hv[0] == '\''){
		q := hv[0];
		qi := 1;
		while(qi < len hv && hv[qi] != q) qi++;
		return hv[1:qi];
	}
	qi := 0;
	while(qi < len hv && hv[qi] != ' ' && hv[qi] != '\t' && hv[qi] != '>') qi++;
	return hv[0:qi];
}

clean_wiki_html(raw, lang: string): string
{
	lo := to_lower(raw);
	# Strip scripts, styles, SVGs, tables (infoboxes/navboxes with heavy CSS), figures/audio
	noisy := array[] of {"script", "style", "noscript", "svg", "audio", "video", "table", "figure"};
	s := raw;
	for(ni := 0; ni < len noisy; ni++)
		(s, lo) = strip_tag_block(s, lo, noisy[ni]);

	base := "https://" + lang + ".wikipedia.org";
	out := "";
	skip_edit := 0;
	i := 0;
	n := len s;
	while(i < n){
		if(s[i] == '<'){
			j := find_sub(s, ">", i);
			if(j < 0)
				break;
			rawin := trim_s(s[i+1:j]);
			inner := trim_s(lo[i+1:j]);
			if(len inner > 0 && inner[0] != '!'){
				closing := 0;
				ti := 0;
				if(inner[0] == '/'){ closing = 1; ti = 1; }
				te := ti;
				while(te < len inner && ((inner[te] >= 'a' && inner[te] <= 'z') || (inner[te] >= '0' && inner[te] <= '9')))
					te++;
				tname := inner[ti:te];

				# Skip [edit] spans
				if(tname == "span"){
					if(!closing && find_sub(inner, "mw-editsection", 0) >= 0)
						skip_edit++;
					else if(closing && skip_edit > 0)
						skip_edit--;
					else if(!closing){
						idv := get_attr(rawin, inner, "id");
						if(idv != "")
							out += "<a name=\"" + html_esc(idv) + "\"></a>";
					}
					i = j + 1;
					continue;
				}
				if(skip_edit > 0){
					i = j + 1;
					continue;
				}

				case tname {
				"h1" or "h2" or "h3" or "h4" =>
					if(closing){
						out += "</" + tname + ">\n";
					}else{
						idv := get_attr(rawin, inner, "id");
						if(idv != "")
							out += "<a name=\"" + html_esc(idv) + "\"></a>";
						out += "<" + tname + ">";
					}
				"p" or "ul" or "ol" or "li" or "dl" or "dt" or "dd" or "blockquote" or "pre" or "code" or "b" or "strong" or "i" or "em" or "sup" or "sub" or "br" or "hr" =>
					if(closing) out += "</" + tname + ">";
					else out += "<" + tname + ">";
				"a" =>
					if(closing){
						out += "</a>";
					}else{
						href := get_attr(rawin, inner, "href");
						if(len href > 0 && (len href < 11 || to_lower(href[0:11]) != "javascript:")){
							if(len href >= 2 && href[0:2] == "//")
								href = "https:" + href;
							else if(href[0] == '/')
								href = base + href;
							out += "<a href=\"" + html_esc(href) + "\">";
						}else{
							out += "<a>";
						}
					}
				}
			}
			i = j + 1;
		}else{
			if(skip_edit == 0)
				out[len out] = s[i];
			i++;
		}
	}
	return out;
}

wiki_banner(lang, title: string): string
{
	el := html_esc(lang);
	return "<!DOCTYPE HTML PUBLIC \"-//W3C//DTD HTML 4.01 Transitional//EN\">\n" +
		"<html><head><title>" + html_esc(title) + " - Wikipedia</title></head>\n" +
		"<body bgcolor=\"#ffffff\" text=\"#18181b\" link=\"#2563eb\" vlink=\"#6d28d9\" alink=\"#1d4ed8\">\n" +
		"<table width=\"100%\" cellpadding=\"8\" cellspacing=\"0\" border=\"0\" bgcolor=\"#f8fafc\"><tr>\n" +
		"<td><font size=\"+1\"><b><a href=\"https://" + el + ".wikipedia.org/wiki/Main_Page\">Wikipedia</a></b></font>" +
		" <font color=\"#71717a\">(" + el + ")</font></td>\n" +
		"<td align=\"right\"><form method=\"GET\" action=\"https://" + el + ".wikipedia.org/w/index.php\">" +
		"<input type=\"text\" name=\"search\" size=\"28\"> " +
		"<input type=\"submit\" value=\"Search\"></form></td>\n" +
		"</tr></table>\n<hr size=\"1\" noshade color=\"#d4d4d8\">\n";
}

extract_query_param(query, key: string): string
{
	pat := key + "=";
	i := find_sub(query, pat, 0);
	if(i < 0) return "";
	start := i + len pat;
	end := start;
	while(end < len query && query[end] != '&') end++;
	return query[start:end];
}

render_search(lang, qenc: string): (array of byte, string)
{
	api := "https://" + lang + ".wikipedia.org/w/api.php?action=query&list=search&srlimit=25&format=json&srsearch=" + qenc;
	(jv, err) := wiki_get_json(api);
	if(err != nil)
		return (nil, err);
	h := wiki_banner(lang, "Search");
	h += "<table width=\"820\" align=\"center\" cellpadding=\"12\" cellspacing=\"0\" border=\"0\"><tr><td>\n";
	h += "<h2>Search Results</h2>\n<ul>\n";
	qv := jv.get("query");
	if(qv != nil){
		items := jarr(qv.get("search"));
		for(i := 0; i < len items; i++){
			it := items[i];
			t := jstr(it, "title");
			snip := strip_tags_plain(jstr(it, "snippet"));
			slug := t;
			for(k := 0; k < len slug; k++)
				if(slug[k] == ' ') slug[k] = '_';
			href := "https://" + lang + ".wikipedia.org/wiki/" + slug;
			h += "<li><a href=\"" + html_esc(href) + "\"><b>" + html_esc(t) + "</b></a><br>" +
				"<font color=\"#52525b\">" + html_esc(snip) + "...</font><br><br></li>\n";
		}
	}
	h += "</ul></td></tr></table></body></html>\n";
	return (array of byte h, nil);
}

render(host, path, query: string): (array of byte, string)
{
	lang := wiki_lang(host);
	if(lang == "") lang = "en";

	if(path == "/w/index.php"){
		sq := extract_query_param(query, "search");
		if(sq != "")
			return render_search(lang, sq);
	}

	page := "Main_Page";
	if(len path > 6 && path[0:6] == "/wiki/")
		page = path[6:];
	# Strip fragment if present
	for(i := 0; i < len page; i++){
		if(page[i] == '#' || page[i] == '?'){
			page = page[0:i];
			break;
		}
	}
	if(page == "")
		page = "Main_Page";

	api := "https://" + lang + ".wikipedia.org/w/api.php?action=parse&prop=displaytitle|sections|text&format=json&redirects=1&page=" + page;
	(jv, err) := wiki_get_json(api);
	if(err != nil)
		return (nil, err);

	pv := jv.get("parse");
	if(pv == nil){
		ev := jv.get("error");
		if(ev != nil)
			return (nil, jstr(ev, "info"));
		return (nil, "Wikipedia article not found");
	}
	title := strip_tags_plain(jstr(pv, "displaytitle"));
	if(title == "") title = jstr(pv, "title");
	if(title == "") title = page;

	raw_html := "";
	tv := pv.get("text");
	if(tv != nil)
		raw_html = jstr(tv, "*");

	h := wiki_banner(lang, title);
	h += "<table width=\"820\" align=\"center\" cellpadding=\"14\" cellspacing=\"0\" border=\"0\"><tr><td>\n";
	h += "<h1>" + html_esc(title) + "</h1>\n";

	# Compact horizontal Table of Contents for top-level sections
	secs := jarr(pv.get("sections"));
	if(len secs > 0){
		toc := "";
		cnt := 0;
		for(si := 0; si < len secs && cnt < 18; si++){
			sec := secs[si];
			if(jstr(sec, "toclevel") == "1" || jstr(sec, "level") == "2"){
				line := strip_tags_plain(jstr(sec, "line"));
				anch := jstr(sec, "anchor");
				if(cnt > 0) toc += " &middot; ";
				toc += "<a href=\"#" + html_esc(anch) + "\">" + html_esc(line) + "</a>";
				cnt++;
			}
		}
		if(len toc > 0){
			h += "<table width=\"100%\" cellpadding=\"8\" cellspacing=\"0\" border=\"1\" bordercolor=\"#e4e4e7\" bgcolor=\"#f8fafc\"><tr><td>" +
				"<b>Contents:</b> " + toc + "</td></tr></table><br>\n";
		}
	}

	h += clean_wiki_html(raw_html, lang);
	h += "\n</td></tr></table></body></html>\n";
	return (array of byte h, nil);
}
