implement CharonGithub;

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
include "github.m";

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

split_path(path: string): array of string
{
	# Strip query/fragment and leading/trailing slashes
	for(i := 0; i < len path; i++){
		if(path[i] == '?' || path[i] == '#'){
			path = path[0:i];
			break;
		}
	}
	(nil, l) := sys->tokenize(path, "/");
	n := len l;
	a := array[n] of string;
	for(i = 0; l != nil; l = tl l)
		a[i++] = hd l;
	return a;
}

is_reserved_top(s: string): int
{
	case s {
	"login" or "signup" or "join" or "sessions" or "settings" or "notifications"
	or "explore" or "topics" or "trending" or "collections" or "events"
	or "sponsors" or "features" or "enterprise" or "pricing" or "about"
	or "search" or "marketplace" or "codespaces" or "copilot" or "assets"
	or "site" or "security" or "customer-stories" or "readme" or "solutions" =>
		return 1;
	}
	return 0;
}

is_github_page(host, path: string): int
{
	if(host != "github.com" && host != "www.github.com")
		return 0;
	segs := split_path(path);
	n := len segs;
	if(n == 0 || is_reserved_top(segs[0]))
		return 0;
	if(n == 1)
		return 1;	# /<owner>
	if(n == 2)
		return 1;	# /<owner>/<repo>
	if(n >= 3){
		sub := segs[2];
		if(sub == "tree" || sub == "blob" || sub == "issues")
			return 1;
	}
	return 0;
}

gh_headers(): list of (string, string)
{
	return ("Accept", "application/vnd.github+json") ::
		("User-Agent", "inferno64sdl-charon/1.0") :: nil;
}

gh_get_json(url: string): (ref JValue, string)
{
	if(httpget == nil || json == nil)
		return (nil, "missing httpget/json module");
	(resp, err) := httpget->get(url, gh_headers(), 1024 * 1024);
	if(err != nil || resp == nil){
		if(err == nil) err = "empty response";
		return (nil, err);
	}
	if(resp.code >= 400)
		return (nil, sys->sprint("GitHub API HTTP %d", resp.code));
	if(bufio == nil)
		return (nil, "missing bufio module");
	b := bufio->aopen(resp.body);
	if(b == nil)
		return (nil, "bufio aopen failed");
	(jv, jerr) := json->readjson(b);
	if(jerr != nil || jv == nil)
		return (nil, "JSON parse error");
	return (jv, nil);
}

gh_get_text(url: string): (string, string)
{
	if(httpget == nil)
		return (nil, "missing httpget");
	(resp, err) := httpget->get(url, ("User-Agent", "inferno64sdl-charon/1.0") :: nil, 1024 * 1024);
	if(err != nil || resp == nil){
		if(err == nil) err = "empty response";
		return (nil, err);
	}
	if(resp.code >= 400)
		return (nil, sys->sprint("HTTP %d", resp.code));
	return (string resp.body, nil);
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

jint(v: ref JValue, key: string): int
{
	if(v == nil) return 0;
	f := v.get(key);
	if(f == nil) return 0;
	pick x := f {
	Int => return int x.value;
	Real => return int x.value;
	}
	return 0;
}

jarr(v: ref JValue): array of ref JValue
{
	if(v == nil) return array[0] of ref JValue;
	pick x := v {
	Array => return x.a;
	}
	return array[0] of ref JValue;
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

fmt_size(sz: int): string
{
	if(sz < 1024)
		return sys->sprint("%d B", sz);
	if(sz < 1024 * 1024)
		return sys->sprint("%.1f KB", real sz / 1024.0);
	return sys->sprint("%.1f MB", real sz / (1024.0 * 1024.0));
}

has_suffix_ci(s, suf: string): int
{
	if(len s < len suf) return 0;
	off := len s - len suf;
	for(i := 0; i < len suf; i++){
		a := s[off + i];
		b := suf[i];
		if(a >= 'A' && a <= 'Z') a += 'a' - 'A';
		if(b >= 'A' && b <= 'Z') b += 'a' - 'A';
		if(a != b) return 0;
	}
	return 1;
}

join_segs(segs: array of string, from: int): string
{
	out := "";
	for(i := from; i < len segs; i++){
		if(len out > 0) out += "/";
		out += segs[i];
	}
	return out;
}

# Lightweight Markdown -> clean HTML 4.01 renderer for READMEs & Issues
md_inline(s: string): string
{
	out := "";
	i := 0;
	n := len s;
	while(i < n){
		# Inline code `...`
		if(s[i] == '`'){
			j := i + 1;
			while(j < n && s[j] != '`') j++;
			if(j < n){
				out += "<code>" + html_esc(s[i+1:j]) + "</code>";
				i = j + 1;
				continue;
			}
		}
		# Image ![alt](url) -> skip badge clutter or show alt link
		if(s[i] == '!' && i + 1 < n && s[i+1] == '['){
			cb := i + 2;
			while(cb < n && s[cb] != ']') cb++;
			if(cb + 1 < n && s[cb+1] == '('){
				cp := cb + 2;
				while(cp < n && s[cp] != ')') cp++;
				if(cp < n){
					alttext := s[i+2:cb];
					if(len alttext > 0)
						out += "<i>[" + html_esc(alttext) + "]</i>";
					i = cp + 1;
					continue;
				}
			}
		}
		# Link [text](url)
		if(s[i] == '['){
			cb := i + 1;
			while(cb < n && s[cb] != ']' && s[cb] != '\n') cb++;
			if(cb + 1 < n && s[cb] == ']' && s[cb+1] == '('){
				cp := cb + 2;
				while(cp < n && s[cp] != ')' && s[cp] != '\n') cp++;
				if(cp < n && s[cp] == ')'){
					txt := s[i+1:cb];
					href := s[cb+2:cp];
					out += "<a href=\"" + html_esc(href) + "\">" + html_esc(txt) + "</a>";
					i = cp + 1;
					continue;
				}
			}
		}
		# Bold **...**
		if(i + 1 < n && s[i] == '*' && s[i+1] == '*'){
			j := i + 2;
			while(j + 1 < n && !(s[j] == '*' && s[j+1] == '*')) j++;
			if(j + 1 < n){
				out += "<b>" + html_esc(s[i+2:j]) + "</b>";
				i = j + 2;
				continue;
			}
		}
		case s[i] {
		'&' => out += "&amp;";
		'<' => out += "&lt;";
		'>' => out += "&gt;";
		* =>   out[len out] = s[i];
		}
		i++;
	}
	return out;
}

md_to_html(md: string): string
{
	out := "";
	in_code := 0;
	in_ul := 0;
	in_p := 0;
	pos := 0;
	n := len md;
	while(pos < n){
		eol := pos;
		while(eol < n && md[eol] != '\n') eol++;
		ln := md[pos:eol];
		if(len ln > 0 && ln[len ln - 1] == '\r')
			ln = ln[0:len ln - 1];
		pos = eol + 1;

		# Fenced code block ```
		if(len ln >= 3 && ln[0:3] == "```"){
			if(in_p){ out += "</p>\n"; in_p = 0; }
			if(in_ul){ out += "</ul>\n"; in_ul = 0; }
			if(!in_code){
				out += "<pre>";
				in_code = 1;
			}else{
				out += "</pre>\n";
				in_code = 0;
			}
			continue;
		}
		if(in_code){
			out += html_esc(ln) + "\n";
			continue;
		}

		# Blank line
		t := ln;
		while(len t > 0 && (t[0] == ' ' || t[0] == '\t')) t = t[1:];
		if(len t == 0){
			if(in_p){ out += "</p>\n"; in_p = 0; }
			if(in_ul){ out += "</ul>\n"; in_ul = 0; }
			continue;
		}

		# Headings #..####
		if(t[0] == '#'){
			if(in_p){ out += "</p>\n"; in_p = 0; }
			if(in_ul){ out += "</ul>\n"; in_ul = 0; }
			lvl := 0;
			while(lvl < len t && lvl < 4 && t[lvl] == '#') lvl++;
			ht := t[lvl:];
			while(len ht > 0 && ht[0] == ' ') ht = ht[1:];
			tag := sys->sprint("h%d", lvl);
			out += "<" + tag + ">" + md_inline(ht) + "</" + tag + ">\n";
			continue;
		}

		# Horizontal rule
		if(t == "---" || t == "***" || t == "___"){
			if(in_p){ out += "</p>\n"; in_p = 0; }
			if(in_ul){ out += "</ul>\n"; in_ul = 0; }
			out += "<hr size=\"1\" noshade color=\"#e4e4e7\">\n";
			continue;
		}

		# Bullet list
		if(len t >= 2 && (t[0] == '-' || t[0] == '*') && t[1] == ' '){
			if(in_p){ out += "</p>\n"; in_p = 0; }
			if(!in_ul){ out += "<ul>\n"; in_ul = 1; }
			out += "<li>" + md_inline(t[2:]) + "</li>\n";
			continue;
		}

		# Blockquote
		if(t[0] == '>'){
			if(in_p){ out += "</p>\n"; in_p = 0; }
			if(in_ul){ out += "</ul>\n"; in_ul = 0; }
			qt := t[1:];
			if(len qt > 0 && qt[0] == ' ') qt = qt[1:];
			out += "<blockquote>" + md_inline(qt) + "</blockquote>\n";
			continue;
		}

		if(in_ul){ out += "</ul>\n"; in_ul = 0; }
		if(!in_p){
			out += "<p>" + md_inline(t);
			in_p = 1;
		}else{
			out += " " + md_inline(t);
		}
	}
	if(in_code) out += "</pre>\n";
	if(in_p) out += "</p>\n";
	if(in_ul) out += "</ul>\n";
	return out;
}

page_head(title: string): string
{
	return "<!DOCTYPE HTML PUBLIC \"-//W3C//DTD HTML 4.01 Transitional//EN\">\n" +
		"<html><head><title>" + html_esc(title) + "</title></head>\n" +
		"<body bgcolor=\"#ffffff\" text=\"#09090b\" link=\"#2563eb\" vlink=\"#6d28d9\" alink=\"#1d4ed8\">\n";
}

repo_banner(owner, repo, desc, lang, lic: string, stars, forks, issues: int, tab: string): string
{
	eo := html_esc(owner);
	er := html_esc(repo);
	h := "<table width=\"100%\" cellpadding=\"10\" cellspacing=\"0\" border=\"0\" bgcolor=\"#f8fafc\">\n<tr><td>" +
		"<font size=\"+1\"><a href=\"https://github.com/" + eo + "\">" + eo + "</a> / " +
		"<b><a href=\"https://github.com/" + eo + "/" + er + "\">" + er + "</a></b></font>";
	if(len lang > 0)
		h += "&nbsp;&nbsp;<font color=\"#71717a\">[" + html_esc(lang) + "]</font>";
	if(len lic > 0 && lic != "NOASSERTION")
		h += "&nbsp;&nbsp;<font color=\"#71717a\">" + html_esc(lic) + "</font>";
	h += "</td><td align=\"right\">";
	h += sys->sprint("<b>Stars:</b> %d &nbsp;&middot;&nbsp; <b>Forks:</b> %d", stars, forks);
	h += "</td></tr>\n<tr><td colspan=\"2\">";
	if(len desc > 0)
		h += "<font color=\"#3f3f46\">" + html_esc(desc) + "</font><br>";
	if(tab == "code")
		h += "<b>Code</b>";
	else
		h += "<a href=\"https://github.com/" + eo + "/" + er + "\">Code</a>";
	h += " &nbsp;&middot;&nbsp; ";
	if(tab == "issues")
		h += sys->sprint("<b>Issues (%d)</b>", issues);
	else
		h += sys->sprint("<a href=\"https://github.com/%s/%s/issues\">Issues (%d)</a>", eo, er, issues);
	h += "</td></tr></table>\n<hr size=\"1\" noshade color=\"#d4d4d8\">\n";
	return h;
}

render_repo(owner, repo, branch, subpath: string): (array of byte, string)
{
	(rj, rerr) := gh_get_json("https://api.github.com/repos/" + owner + "/" + repo);
	if(rerr != nil)
		return (nil, rerr);

	defbr := jstr(rj, "default_branch");
	if(defbr == "") defbr = "main";
	if(branch == "") branch = defbr;
	desc := jstr(rj, "description");
	lang := jstr(rj, "language");
	stars := jint(rj, "stargazers_count");
	forks := jint(rj, "forks_count");
	issues := jint(rj, "open_issues_count");
	lic := "";
	lv := rj.get("license");
	if(lv != nil) lic = jstr(lv, "spdx_id");

	api_c := "https://api.github.com/repos/" + owner + "/" + repo + "/contents";
	if(subpath != "") api_c += "/" + subpath;
	api_c += "?ref=" + branch;
	(cj, cerr) := gh_get_json(api_c);

	h := page_head(owner + "/" + repo);
	h += repo_banner(owner, repo, desc, lang, lic, stars, forks, issues, "code");

	if(subpath != ""){
		h += "<p><b>Path:</b> <a href=\"https://github.com/" + html_esc(owner) + "/" + html_esc(repo) + "\">" +
			html_esc(repo) + "</a> / " + html_esc(subpath) + " <font color=\"#71717a\">(" + html_esc(branch) + ")</font></p>\n";
	}

	readme_path := "";
	if(cerr == nil && cj != nil){
		items := jarr(cj);
		h += "<table width=\"100%\" cellpadding=\"5\" cellspacing=\"0\" border=\"1\" bordercolor=\"#e4e4e7\">\n";
		h += "<tr bgcolor=\"#f1f5f9\"><th align=\"left\">Name</th><th align=\"left\" width=\"80\">Type</th><th align=\"right\" width=\"100\">Size</th></tr>\n";
		# Directories first, then files
		for(pass := 0; pass < 2; pass++){
			for(i := 0; i < len items; i++){
				it := items[i];
				typ := jstr(it, "type");
				if((pass == 0 && typ != "dir") || (pass == 1 && typ == "dir"))
					continue;
				nm := jstr(it, "name");
				pth := jstr(it, "path");
				sz := jint(it, "size");
				if(pass == 1 && readme_path == "" && (has_suffix_ci(nm, "readme.md") || has_suffix_ci(nm, "readme.txt") || nm == "README"))
					readme_path = pth;
				href := "https://github.com/" + owner + "/" + repo + "/";
				if(typ == "dir") href += "tree/" + branch + "/" + pth;
				else href += "blob/" + branch + "/" + pth;
				bg := "#ffffff";
				if(i % 2 == 1) bg = "#fafafa";
				h += "<tr bgcolor=\"" + bg + "\"><td>";
				if(typ == "dir")
					h += "<b><a href=\"" + html_esc(href) + "\">" + html_esc(nm) + "/</a></b>";
				else
					h += "<a href=\"" + html_esc(href) + "\">" + html_esc(nm) + "</a>";
				h += "</td><td><font color=\"#71717a\">" + html_esc(typ) + "</font></td><td align=\"right\"><font color=\"#71717a\">";
				if(typ == "dir") h += "&mdash;";
				else h += fmt_size(sz);
				h += "</font></td></tr>\n";
			}
		}
		h += "</table>\n";
	}else if(cerr != nil){
		h += "<p><font color=\"#dc2626\">Could not load files: " + html_esc(cerr) + "</font></p>\n";
	}

	if(readme_path != ""){
		rawu := "https://raw.githubusercontent.com/" + owner + "/" + repo + "/" + branch + "/" + readme_path;
		(rmd, rmerr) := gh_get_text(rawu);
		if(rmerr == nil && len rmd > 0){
			h += "<br><table width=\"100%\" cellpadding=\"12\" cellspacing=\"0\" border=\"1\" bordercolor=\"#d4d4d8\"><tr><td bgcolor=\"#f8fafc\"><b>" +
				html_esc(readme_path) + "</b></td></tr><tr><td>\n";
			if(has_suffix_ci(readme_path, ".md"))
				h += md_to_html(rmd);
			else
				h += "<pre>" + html_esc(rmd) + "</pre>\n";
			h += "</td></tr></table>\n";
		}
	}

	h += "</body></html>\n";
	return (array of byte h, nil);
}

render_blob(owner, repo, branch, subpath: string): (array of byte, string)
{
	rawu := "https://raw.githubusercontent.com/" + owner + "/" + repo + "/" + branch + "/" + subpath;
	(txt, err) := gh_get_text(rawu);
	if(err != nil)
		return (nil, err);

	eo := html_esc(owner);
	er := html_esc(repo);
	h := page_head(subpath + " - " + owner + "/" + repo);
	h += "<table width=\"100%\" cellpadding=\"10\" cellspacing=\"0\" border=\"0\" bgcolor=\"#f8fafc\"><tr><td>" +
		"<a href=\"https://github.com/" + eo + "/" + er + "\"><b>" + eo + "/" + er + "</b></a> / " +
		html_esc(subpath) + " <font color=\"#71717a\">(" + html_esc(branch) + ")</font></td>" +
		"<td align=\"right\"><a href=\"" + html_esc(rawu) + "\">Raw</a></td></tr></table>\n" +
		"<hr size=\"1\" noshade color=\"#d4d4d8\">\n";
	if(has_suffix_ci(subpath, ".md"))
		h += "<table width=\"100%\" cellpadding=\"12\" cellspacing=\"0\" border=\"0\"><tr><td>" + md_to_html(txt) + "</td></tr></table>\n";
	else
		h += "<pre>" + html_esc(txt) + "</pre>\n";
	h += "</body></html>\n";
	return (array of byte h, nil);
}

render_issues(owner, repo, num: string): (array of byte, string)
{
	if(num != ""){
		(ij, ierr) := gh_get_json("https://api.github.com/repos/" + owner + "/" + repo + "/issues/" + num);
		if(ierr != nil)
			return (nil, ierr);
		title := jstr(ij, "title");
		state := jstr(ij, "state");
		body := jstr(ij, "body");
		user := "";
		uv := ij.get("user");
		if(uv != nil) user = jstr(uv, "login");
		h := page_head("#" + num + " " + title);
		h += "<table width=\"100%\" cellpadding=\"10\" cellspacing=\"0\" border=\"0\" bgcolor=\"#f8fafc\"><tr><td>" +
			"<a href=\"https://github.com/" + html_esc(owner) + "/" + html_esc(repo) + "/issues\"><b>&lt; Back to Issues</b></a> &nbsp;&middot;&nbsp; " +
			html_esc(owner + "/" + repo) + "</td></tr></table><hr size=\"1\" noshade color=\"#d4d4d8\">\n";
		h += "<h2>#" + html_esc(num) + " " + html_esc(title) + "</h2>\n";
		h += "<p><font color=\"#71717a\">State: <b>" + html_esc(state) + "</b> &middot; Opened by <b>" + html_esc(user) + "</b></font></p>\n";
		h += "<table width=\"100%\" cellpadding=\"10\" cellspacing=\"0\" border=\"1\" bordercolor=\"#e4e4e7\"><tr><td>" +
			md_to_html(body) + "</td></tr></table>\n";
		h += "</body></html>\n";
		return (array of byte h, nil);
	}

	(ij, ierr) := gh_get_json("https://api.github.com/repos/" + owner + "/" + repo + "/issues?state=open&per_page=30");
	if(ierr != nil)
		return (nil, ierr);
	items := jarr(ij);
	h := page_head("Issues - " + owner + "/" + repo);
	h += repo_banner(owner, repo, "", "", "", 0, 0, len items, "issues");
	h += "<table width=\"100%\" cellpadding=\"6\" cellspacing=\"0\" border=\"1\" bordercolor=\"#e4e4e7\">\n";
	h += "<tr bgcolor=\"#f1f5f9\"><th align=\"left\" width=\"60\">#</th><th align=\"left\">Title</th><th align=\"left\" width=\"140\">Author</th><th align=\"right\" width=\"80\">Comments</th></tr>\n";
	for(i := 0; i < len items; i++){
		it := items[i];
		n := jint(it, "number");
		t := jstr(it, "title");
		c := jint(it, "comments");
		u := "";
		uv := it.get("user");
		if(uv != nil) u = jstr(uv, "login");
		href := sys->sprint("https://github.com/%s/%s/issues/%d", owner, repo, n);
		h += sys->sprint("<tr><td>#%d</td><td><a href=\"%s\"><b>%s</b></a></td><td>%s</td><td align=\"right\">%d</td></tr>\n",
			n, html_esc(href), html_esc(t), html_esc(u), c);
	}
	h += "</table></body></html>\n";
	return (array of byte h, nil);
}

render_user(owner: string): (array of byte, string)
{
	(uj, uerr) := gh_get_json("https://api.github.com/users/" + owner);
	if(uerr != nil)
		return (nil, uerr);
	name := jstr(uj, "name");
	if(name == "") name = owner;
	bio := jstr(uj, "bio");
	repos := jint(uj, "public_repos");
	foll := jint(uj, "followers");

	(rj, rerr) := gh_get_json("https://api.github.com/users/" + owner + "/repos?sort=updated&per_page=30");
	h := page_head(owner + " - GitHub");
	h += "<table width=\"100%\" cellpadding=\"10\" cellspacing=\"0\" border=\"0\" bgcolor=\"#f8fafc\"><tr><td>" +
		"<font size=\"+2\"><b>" + html_esc(name) + "</b></font> <font color=\"#71717a\">@" + html_esc(owner) + "</font>";
	if(len bio > 0) h += "<br><font color=\"#3f3f46\">" + html_esc(bio) + "</font>";
	h += "</td><td align=\"right\">" + sys->sprint("<b>Repos:</b> %d &middot; <b>Followers:</b> %d", repos, foll) +
		"</td></tr></table><hr size=\"1\" noshade color=\"#d4d4d8\">\n";
	if(rerr == nil && rj != nil){
		items := jarr(rj);
		h += "<table width=\"100%\" cellpadding=\"6\" cellspacing=\"0\" border=\"1\" bordercolor=\"#e4e4e7\">\n";
		h += "<tr bgcolor=\"#f1f5f9\"><th align=\"left\">Repository</th><th align=\"left\">Description</th><th align=\"left\" width=\"100\">Lang</th><th align=\"right\" width=\"70\">Stars</th></tr>\n";
		for(i := 0; i < len items; i++){
			it := items[i];
			rn := jstr(it, "name");
			rd := jstr(it, "description");
			rl := jstr(it, "language");
			rs := jint(it, "stargazers_count");
			href := "https://github.com/" + owner + "/" + rn;
			h += "<tr><td><b><a href=\"" + html_esc(href) + "\">" + html_esc(rn) + "</a></b></td><td>" +
				html_esc(rd) + "</td><td><font color=\"#71717a\">" + html_esc(rl) + "</font></td><td align=\"right\">" +
				string rs + "</td></tr>\n";
		}
		h += "</table>\n";
	}
	h += "</body></html>\n";
	return (array of byte h, nil);
}

render(path: string): (array of byte, string)
{
	segs := split_path(path);
	n := len segs;
	if(n == 1)
		return render_user(segs[0]);
	if(n == 2)
		return render_repo(segs[0], segs[1], "", "");
	if(n >= 4 && segs[2] == "tree")
		return render_repo(segs[0], segs[1], segs[3], join_segs(segs, 4));
	if(n >= 5 && segs[2] == "blob")
		return render_blob(segs[0], segs[1], segs[3], join_segs(segs, 4));
	if(n >= 3 && segs[2] == "issues"){
		num := "";
		if(n >= 4) num = segs[3];
		return render_issues(segs[0], segs[1], num);
	}
	return render_repo(segs[0], segs[1], "", "");
}
