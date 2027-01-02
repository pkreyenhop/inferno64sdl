implement Spendrules;

#
# spendrules — Reusable JSON transaction-classification & rule-learning engine
# extracted from wm/spend for use by wm/spend and finance-init.
#

include "sys.m";
	sys: Sys;
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "json.m";
	json: JSON;
	JValue: import json;
include "spendrules.m";

init()
{
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
	json = load JSON JSON->PATH;
	json->init(bufio);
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

toupper(s: string): string
{
	out := "";
	for(i := 0; i < len s; i++){
		c := s[i];
		if(c >= 'a' && c <= 'z')
			c = c - 'a' + 'A';
		out[len out] = c;
	}
	return out;
}

contains_sub(hay, needle: string): int
{
	hn := len hay;
	nn := len needle;
	if(nn == 0) return 1;
	if(nn > hn) return 0;
	for(i := 0; i <= hn - nn; i++){
		ok := 1;
		for(j := 0; j < nn; j++){
			if(hay[i+j] != needle[j]){
				ok = 0;
				break;
			}
		}
		if(ok) return 1;
	}
	return 0;
}

str_ends_ci(s, suf: string): int
{
	if(len s < len suf) return 0;
	return toupper(s[len s - len suf:]) == toupper(suf);
}

jstr(obj: ref JValue, key: string): string
{
	if(obj == nil) return "";
	v := obj.get(key);
	if(v == nil) return "";
	pick vv := v { String => return vv.s; * => return ""; }
}

jint(obj: ref JValue, key: string): int
{
	if(obj == nil) return 0;
	v := obj.get(key);
	if(v == nil) return 0;
	pick vv := v { Int => return int vv.value; Real => return int vv.value; * => return 0; }
}

jstr_arr(obj: ref JValue, key: string, up: int): array of string
{
	if(obj == nil) return array[0] of string;
	v := obj.get(key);
	if(v == nil) return array[0] of string;
	pick va := v {
	Array =>
		out := array[len va.a] of string;
		cnt := 0;
		for(i := 0; i < len va.a; i++){
			pick el := va.a[i] {
			String =>
				if(up) out[cnt++] = toupper(el.s);
				else out[cnt++] = el.s;
			}
		}
		return out[0:cnt];
	* =>
		return array[0] of string;
	}
}

jgroups_arr(obj: ref JValue, key: string, up: int): array of array of string
{
	if(obj == nil) return array[0] of array of string;
	v := obj.get(key);
	if(v == nil) return array[0] of array of string;
	pick va := v {
	Array =>
		out := array[len va.a] of array of string;
		cnt := 0;
		for(i := 0; i < len va.a; i++){
			pick ga := va.a[i] {
			Array =>
				grp := array[len ga.a] of string;
				gc := 0;
				for(j := 0; j < len ga.a; j++){
					pick el := ga.a[j] {
					String =>
						if(up) grp[gc++] = toupper(el.s);
						else grp[gc++] = el.s;
					}
				}
				if(gc > 0) out[cnt++] = grp[0:gc];
			}
		}
		return out[0:cnt];
	* =>
		return array[0] of array of string;
	}
}

load_from(path: string): (ref RuleSet, string)
{
	if(sys == nil)
		init();
	rs := ref RuleSet(0, "Other / Misc", "expense", array[0] of ref Rule);
	ib := bufio->open(path, Bufio->OREAD);
	if(ib == nil)
		return (rs, sys->sprint("cannot open %s: %r", path));
	(jv, err) := json->readjson(ib);
	ib.close();
	if(err != nil || jv == nil)
		return (rs, sys->sprint("invalid JSON in %s: %s", path, err));

	cs := jv.get("case_sensitive");
	rs.case_sensitive = (cs != nil && cs.istrue());
	dc := jstr(jv, "default_category");
	if(dc != "") rs.default_cat = dc;
	dt := jstr(jv, "default_type");
	if(dt != "") rs.default_type = dt;

	up := !rs.case_sensitive;
	rv := jv.get("rules");
	if(rv == nil)
		return (rs, "missing \"rules\" array");
	pick ra := rv {
	Array =>
		out := array[len ra.a] of ref Rule;
		cnt := 0;
		for(i := 0; i < len ra.a; i++){
			ro := ra.a[i];
			pri := jint(ro, "priority");
			cat := jstr(ro, "category");
			rt := jstr(ro, "type");
			sgn := jstr(ro, "amount_sign");
			ma := jstr_arr(ro, "match_any", up);
			mg := jgroups_arr(ro, "match_all_groups", up);
			ex := jstr_arr(ro, "exclude_any", up);
			if(cat != "")
				out[cnt++] = ref Rule(pri, cat, rt, sgn, ma, mg, ex);
		}
		rs.rules = out[0:cnt];
		for(i = 0; i < len rs.rules; i++){
			for(j := i + 1; j < len rs.rules; j++){
				if(rs.rules[j].priority < rs.rules[i].priority){
					tmp := rs.rules[i]; rs.rules[i] = rs.rules[j]; rs.rules[j] = tmp;
				}
			}
		}
		return (rs, nil);
	* =>
		return (rs, "\"rules\" is not an array");
	}
}

RuleSet.classify(rs: self ref RuleSet, search: string, amount: real): (string, string)
{
	if(rs == nil)
		return ("Other / Misc", "expense");
	hay := search;
	if(!rs.case_sensitive)
		hay = toupper(search);

	for(i := 0; i < len rs.rules; i++){
		r := rs.rules[i];
		if(r.amount_sign == "positive" && amount <= 0.0)
			continue;
		if(r.amount_sign == "negative" && amount >= 0.0)
			continue;

		matched := 0;
		for(k := 0; k < len r.match_any; k++){
			if(contains_sub(hay, r.match_any[k])){
				matched = 1;
				break;
			}
		}
		if(!matched && len r.match_groups > 0){
			for(g := 0; g < len r.match_groups; g++){
				grp := r.match_groups[g];
				all_ok := 1;
				for(k = 0; k < len grp; k++){
					if(!contains_sub(hay, grp[k])){
						all_ok = 0;
						break;
					}
				}
				if(all_ok){
					matched = 1;
					break;
				}
			}
		}
		if(!matched)
			continue;

		excluded := 0;
		for(k = 0; k < len r.exclude_any; k++){
			if(contains_sub(hay, r.exclude_any[k])){
				excluded = 1;
				break;
			}
		}
		if(excluded)
			continue;

		return (r.category, r.rtype);
	}
	return (rs.default_cat, rs.default_type);
}

json_escape(s: string): string
{
	out := "";
	for(i := 0; i < len s; i++){
		c := s[i];
		case c {
		'"'  => out += "\\\"";
		'\\' => out += "\\\\";
		'\n' => out += "\\n";
		'\r' => out += "\\r";
		'\t' => out += "\\t";
		*    => out[len out] = c;
		}
	}
	return out;
}

format_jstr_arr(a: array of string): string
{
	out := "[";
	for(i := 0; i < len a; i++){
		if(i > 0) out += ", ";
		out += "\"" + json_escape(a[i]) + "\"";
	}
	out += "]";
	return out;
}

RuleSet.serialize(rs: self ref RuleSet): string
{
	cs_s := "false";
	if(rs.case_sensitive) cs_s = "true";
	out := "{\n";
	out += "  \"version\": 1,\n";
	out += "  \"case_sensitive\": " + cs_s + ",\n";
	out += "  \"default_category\": \"" + json_escape(rs.default_cat) + "\",\n";
	out += "  \"default_type\": \"" + json_escape(rs.default_type) + "\",\n";
	out += "  \"rules\": [\n";
	for(i := 0; i < len rs.rules; i++){
		r := rs.rules[i];
		out += "    {\n";
		out += sys->sprint("      \"priority\": %d,\n", r.priority);
		out += "      \"category\": \"" + json_escape(r.category) + "\",\n";
		out += "      \"type\": \"" + json_escape(r.rtype) + "\",\n";
		sgn := r.amount_sign;
		if(sgn == "") sgn = "any";
		out += "      \"amount_sign\": \"" + json_escape(sgn) + "\",\n";
		if(len r.exclude_any > 0)
			out += "      \"exclude_any\": " + format_jstr_arr(r.exclude_any) + ",\n";
		if(len r.match_groups > 0){
			out += "      \"match_all_groups\": [";
			for(g := 0; g < len r.match_groups; g++){
				if(g > 0) out += ", ";
				out += format_jstr_arr(r.match_groups[g]);
			}
			out += "],\n";
		}
		out += "      \"match_any\": " + format_jstr_arr(r.match_any) + "\n";
		if(i + 1 < len rs.rules)
			out += "    },\n";
		else
			out += "    }\n";
	}
	out += "  ]\n";
	out += "}\n";
	return out;
}

RuleSet.save(rs: self ref RuleSet, path: string): string
{
	fd := sys->create(path, Sys->OWRITE, 8r600);
	if(fd == nil)
		return sys->sprint("cannot write %s: %r", path);
	b := array of byte rs.serialize();
	if(sys->write(fd, b, len b) != len b)
		return sys->sprint("short write %s: %r", path);
	return nil;
}

suggest_keyword(desc: string, case_sensitive: int): string
{
	s := trim_str(desc);
	sufs := array[] of {
		" - BILL PAYMENT", " - EFTPOS TRANSACTION", " - DIRECT CREDIT",
		" - DIRECT DEBIT", " - AUTOMATIC PAYMENT", " - ONLINE BANKING",
		" - PAYMENT", " - TELLER", " - ATM",
	};
	for(i := 0; i < len sufs; i++){
		if(str_ends_ci(s, sufs[i])){
			s = trim_str(s[0:len s - len sufs[i]]);
			break;
		}
	}
	nd := 0;
	while(nd < len s && s[nd] >= '0' && s[nd] <= '9')
		nd++;
	if(nd >= 3 && nd <= 6 && nd < len s && ((s[nd] >= 'A' && s[nd] <= 'Z') || (s[nd] >= 'a' && s[nd] <= 'z')))
		s = s[nd:];
	clean := "";
	prev_sp := 0;
	for(i = 0; i < len s; i++){
		ch := s[i];
		if(ch == ' ' || ch == '\t'){
			if(!prev_sp){
				clean[len clean] = ' ';
				prev_sp = 1;
			}
		} else {
			clean[len clean] = ch;
			prev_sp = 0;
		}
	}
	s = trim_str(clean);
	ccs := array[] of { " NZL", " AUS", " USA", " GBR", " HKG", " SGP" };
	for(i = 0; i < len ccs; i++){
		if(str_ends_ci(s, ccs[i])){
			s = trim_str(s[0:len s - len ccs[i]]);
			break;
		}
	}
	if(!case_sensitive)
		s = toupper(s);
	return s;
}

arr_has_str(a: array of string, s: string): int
{
	for(i := 0; i < len a; i++)
		if(a[i] == s) return 1;
	return 0;
}

arr_add_str(a: array of string, s: string): array of string
{
	if(arr_has_str(a, s)) return a;
	na := array[len a + 1] of string;
	if(len a > 0) na[0:] = a;
	na[len a] = s;
	return na;
}

arr_rm_str(a: array of string, s: string): array of string
{
	if(!arr_has_str(a, s)) return a;
	na := array[len a] of string;
	k := 0;
	for(i := 0; i < len a; i++)
		if(a[i] != s) na[k++] = a[i];
	return na[0:k];
}

RuleSet.learn(rs: self ref RuleSet, kw: string, target_idx: int, sample_search: string, sample_amount: real, save_path: string): string
{
	q := trim_str(kw);
	if(q == "")
		return "Keyword cannot be empty";
	if(rs == nil || target_idx < 0 || target_idx >= len rs.rules)
		return "Select a target category";
	if(!rs.case_sensitive)
		q = toupper(q);

	target := rs.rules[target_idx];
	for(i := 0; i < len rs.rules; i++){
		if(i != target_idx)
			rs.rules[i].match_any = arr_rm_str(rs.rules[i].match_any, q);
	}
	target.exclude_any = arr_rm_str(target.exclude_any, q);
	target.match_any = arr_add_str(target.match_any, q);

	if(sample_search != ""){
		if(target.amount_sign == "negative" && sample_amount > 0.0)
			target.amount_sign = "any";
		else if(target.amount_sign == "positive" && sample_amount < 0.0)
			target.amount_sign = "any";
		for(pass := 0; pass < 4; pass++){
			(got_cat, nil) := rs.classify(sample_search, sample_amount);
			if(got_cat == target.category)
				break;
			did_fix := 0;
			for(j := 0; j < len rs.rules; j++){
				if(j == target_idx) continue;
				if(rs.rules[j].category == got_cat && rs.rules[j].priority <= target.priority){
					rs.rules[j].exclude_any = arr_add_str(rs.rules[j].exclude_any, q);
					did_fix = 1;
					break;
				}
			}
			if(!did_fix) break;
		}
	}

	if(save_path != "")
		return rs.save(save_path);
	return nil;
}

RuleSet.remove_kw(rs: self ref RuleSet, rule_idx: int, kw: string, save_path: string): string
{
	if(rs == nil || rule_idx < 0 || rule_idx >= len rs.rules)
		return "Invalid rule index";
	q := trim_str(kw);
	if(!rs.case_sensitive)
		q = toupper(q);
	rs.rules[rule_idx].match_any = arr_rm_str(rs.rules[rule_idx].match_any, q);
	if(save_path != "")
		return rs.save(save_path);
	return nil;
}

RuleSet.move_rule(rs: self ref RuleSet, rule_idx: int, delta: int, save_path: string): (int, string)
{
	if(rs == nil || rule_idx < 0 || rule_idx >= len rs.rules)
		return (rule_idx, "Invalid rule index");
	ni := rule_idx + delta;
	if(ni < 0 || ni >= len rs.rules)
		return (rule_idx, nil);
	a := rs.rules[rule_idx];
	b := rs.rules[ni];
	tp := a.priority;
	a.priority = b.priority;
	b.priority = tp;
	if(a.priority == b.priority){
		if(delta < 0) a.priority--;
		else b.priority--;
	}
	rs.rules[rule_idx] = b;
	rs.rules[ni] = a;
	if(save_path != ""){
		err := rs.save(save_path);
		if(err != nil) return (ni, err);
	}
	return (ni, nil);
}
