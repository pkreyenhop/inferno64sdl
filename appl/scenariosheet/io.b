implement SheetIO;

include "sys.m";
	sys: Sys;
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "zip.m";
	zip: Zip;
	CDFhdr: import zip;
include "xml.m";
	xml: Xml;
	Item, Parser, Attributes: import xml;
include "model.m";
	M: Model;
	Val, Cell, Sheet, NamedRange, CellOverride, Scenario, Book: import M;
	VEMPTY, VNUM, VSTR, VNA, VERR: import M;
include "formula.m";
	F: Formula;
include "io.m";

init(m: Model, f: Formula)
{
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
	zip = load Zip Zip->PATH;
	if(zip != nil) zip->init();
	xml = load Xml Xml->PATH;
	if(xml != nil) xml->init();
	M = m;
	F = f;
}

is_native_file(name: string): int
{
	ln := M->tolower(name);
	n := len ln;
	if(n >= 4 && ln[n-4:] == ".ss9") return 1;
	if(n >= 3 && ln[n-3:] == ".s9") return 1;
	return 0;
}

is_import_file(name: string): int
{
	ln := M->tolower(name);
	n := len ln;
	if(n >= 4 && (ln[n-4:] == ".ods" || ln[n-4:] == ".csv")) return 1;
	return 0;
}

is_csv_file(name: string): int
{
	ln := M->tolower(name);
	n := len ln;
	if(n >= 4 && ln[n-4:] == ".csv") return 1;
	return 0;
}

write_all(fd: ref Sys->FD, data: array of byte): string
{
	off := 0;
	tot := len data;
	while(off < tot){
		n := sys->write(fd, data[off:], tot - off);
		if(n <= 0)
			return sys->sprint("write error: %r");
		off += n;
	}
	return nil;
}

base_of_path(p: string): string
{
	for(i := len p - 1; i >= 0; i--)
		if(p[i] == '/')
			return p[i+1:];
	return p;
}

# ---------------------------------------------------------------------------
# Flat plain-text internal format (.ss9 / .s9)
# ---------------------------------------------------------------------------

escape_flat(s: string): string
{
	out := "";
	for(i := 0; i < len s; i++){
		c := s[i];
		if(c == '\\') out += "\\\\";
		else if(c == '\n') out += "\\n";
		else if(c == '\r') out += "\\r";
		else if(c == '\t') out += "\\t";
		else out[len out] = c;
	}
	return out;
}

unescape_flat(s: string): string
{
	out := "";
	i := 0;
	n := len s;
	while(i < n){
		if(s[i] == '\\' && i + 1 < n){
			nc := s[i + 1];
			if(nc == 'n'){ out[len out] = '\n'; i += 2; continue; }
			if(nc == 'r'){ out[len out] = '\r'; i += 2; continue; }
			if(nc == 't'){ out[len out] = '\t'; i += 2; continue; }
			if(nc == '\\'){ out[len out] = '\\'; i += 2; continue; }
		}
		out[len out] = s[i];
		i++;
	}
	return out;
}

split_tabs(s: string): array of string
{
	parts: list of string;
	start := 0;
	for(i := 0; i <= len s; i++){
		if(i == len s || s[i] == '\t'){
			parts = s[start:i] :: parts;
			start = i + 1;
		}
	}
	n := len parts;
	arr := array[n] of string;
	for(i = n - 1; i >= 0; i--){
		arr[i] = hd parts;
		parts = tl parts;
	}
	return arr;
}

sheet_raw_flat(b: ref Book, sidx: int): string
{
	if(sidx < 0 || sidx >= len b.sheets)
		return "";
	sh := b.sheets[sidx];
	out := "";
	for(r := 0; r < sh.nrows && r < len sh.rows; r++){
		row := sh.rows[r];
		if(row == nil) continue;
		for(c := 0; c < len row; c++){
			cl := row[c];
			if(cl == nil) continue;
			kind := "";
			val := "";
			if(len cl.formula > 0){
				if(cl.vtype == "percentage") kind = "pfml";
				else kind = "fml";
				val = escape_flat(M->format_raw(cl));
			}else if(cl.vtype == "percentage"){
				kind = "pct";
				val = sys->sprint("%.15g", cl.raw_num);
			}else if(cl.vtype == "float"){
				kind = "num";
				val = sys->sprint("%.15g", cl.raw_num);
			}else if(len cl.raw_str > 0){
				kind = "str";
				val = escape_flat(cl.raw_str);
			}else{
				continue;
			}
			out += sys->sprint("cell\t%d!%s\t%s\t%s\n", sidx, M->celladdr(r, c), kind, val);
		}
	}
	return out;
}

book_to_flat(b: ref Book): string
{
	orig_scen := b.cur_scen;
	if(orig_scen > 0)
		F->switch_scenario(b, 0);

	out := "# ScenarioSheet flat format v1\n";
	for(si := 0; si < len b.sheets; si++)
		out += sys->sprint("sheet\t%d\t%s\n", si, escape_flat(b.sheets[si].name));
	out += "\n";
	for(nl := b.names; nl != nil; nl = tl nl){
		nr := hd nl;
		if(nr.sheetidx >= 0){
			addr := M->celladdr(nr.row, nr.col);
			if(nr.row2 > nr.row || nr.col2 > nr.col)
				addr += ":" + M->celladdr(nr.row2, nr.col2);
			out += sys->sprint("name\t%s\t%d!%s\n", nr.name, nr.sheetidx, addr);
		}
	}
	out += "\n";
	for(si = 0; si < len b.sheets; si++)
		out += sheet_raw_flat(b, si);

	if(b.scenarios != nil && len b.scenarios > 1){
		out += "\n";
		for(k := 1; k < len b.scenarios; k++){
			sc := b.scenarios[k];
			if(sc == nil) continue;
			out += sys->sprint("scenario\t%d\t%s\n", k, escape_flat(sc.name));
			for(ol := sc.overrides; ol != nil; ol = tl ol){
				ov := hd ol;
				out += sys->sprint("override\t%d\t%d!%s\t%s\n", k, ov.sidx, M->celladdr(ov.r, ov.c), escape_flat(ov.raw));
			}
		}
	}

	if(b.pinned != nil){
		out += "\n";
		for(pl := b.pinned; pl != nil; pl = tl pl){
			pv := hd pl;
			out += sys->sprint("pin\t%d!%s\n", pv.sidx, M->celladdr(pv.r, pv.c));
		}
	}

	if(orig_scen > 0)
		F->switch_scenario(b, orig_scen);
	return out;
}

apply_flat_text(b: ref Book, text: string): (int, string)
{
	applied := 0;
	start := 0;
	n := len text;
	for(i := 0; i <= n; i++){
		if(i < n && text[i] != '\n')
			continue;
		line := text[start:i];
		start = i + 1;
		if(len line > 0 && line[len line - 1] == '\r')
			line = line[0:len line - 1];
		tline := M->trim(line);
		if(len tline == 0 || tline[0] == '#')
			continue;
		f := split_tabs(line);
		if(len f < 2)
			continue;
		case f[0] {
		"sheet" =>
			if(len f < 3) continue;
			si := int f[1];
			if(si < 0 || si > 200) continue;
			if(si >= len b.sheets){
				ns := array[si + 1] of ref Sheet;
				if(b.sheets != nil) ns[0:] = b.sheets;
				for(k := len b.sheets; k <= si; k++)
					ns[k] = ref Sheet("Sheet" + string (k + 1), 0, 0, array[0] of array of ref Cell, nil, 0, 0, 0, 0);
				b.sheets = ns;
			}
			b.sheets[si].name = unescape_flat(f[2]);
			applied++;
		"name" =>
			if(len f < 3) continue;
			naddr := f[2];
			colon := -1;
			for(ci := 0; ci < len naddr; ci++)
				if(naddr[ci] == ':'){ colon = ci; break; }
			p1 := naddr;
			if(colon >= 0) p1 = naddr[0:colon];
			(sidx, r, c, ok) := M->parse_s9_addr(b, p1);
			if(ok){
				r2 := r; c2 := c;
				if(colon >= 0){
					(rr2, cc2, ok2) := M->parse_a1(naddr[colon + 1:]);
					if(ok2){
						if(rr2 < r){ t := r; r = rr2; rr2 = t; }
						if(cc2 < c){ t := c; c = cc2; cc2 = t; }
						r2 = rr2; c2 = cc2;
					}
				}
				found := 0;
				for(nl := b.names; nl != nil; nl = tl nl){
					nr := hd nl;
					if(M->tolower(nr.name) == M->tolower(f[1])){
						nr.sheetidx = sidx; nr.row = r; nr.col = c; nr.row2 = r2; nr.col2 = c2;
						found = 1;
						break;
					}
				}
				if(!found)
					b.names = ref NamedRange(f[1], f[2], sidx, r, c, r2, c2) :: b.names;
				applied++;
			}
		"cell" =>
			if(len f < 4) continue;
			(sidx, r, c, ok) := M->parse_s9_addr(b, f[1]);
			if(!ok) continue;
			sh := b.sheets[sidx];
			cl := M->ensurecell(sh, r, c);
			cl.formula = "";
			cl.raw_str = "";
			cl.raw_num = 0.0;
			cl.has_cached = 0;
			case f[2] {
			"num" =>
				cl.vtype = "float";
				cl.raw_num = real f[3];
			"pct" =>
				cl.vtype = "percentage";
				cl.raw_num = real f[3];
			"str" =>
				cl.vtype = "string";
				cl.raw_str = unescape_flat(f[3]);
			"fml" =>
				cl.formula = unescape_flat(f[3]);
				if(cl.vtype != "percentage") cl.vtype = "float";
			"pfml" =>
				cl.formula = unescape_flat(f[3]);
				cl.vtype = "percentage";
			"empty" =>
				cl.vtype = "";
			* =>
				M->commit_cell_raw(b, sidx, r, c, f[3]);
			}
			applied++;
		"scenario" =>
			if(len f < 3) continue;
			snum := int f[1];
			if(snum < 1 || snum > 200) continue;
			if(b.scenarios == nil) b.scenarios = M->default_scenarios();
			if(snum >= len b.scenarios){
				na := array[snum + 1] of ref Scenario;
				na[0:] = b.scenarios;
				for(k := len b.scenarios; k < snum; k++)
					na[k] = ref Scenario(sys->sprint("Scenario %d", k), nil);
				b.scenarios = na;
			}
			b.scenarios[snum] = ref Scenario(unescape_flat(f[2]), nil);
			applied++;
		"override" =>
			if(len f < 4) continue;
			snum := int f[1];
			if(b.scenarios == nil || snum < 1 || snum >= len b.scenarios || b.scenarios[snum] == nil)
				continue;
			(sidx, r, c, ok) := M->parse_s9_addr(b, f[2]);
			if(!ok) continue;
			M->set_scen_override(b, snum, sidx, r, c, unescape_flat(f[3]));
			applied++;
		"pin" =>
			if(len f < 2) continue;
			(sidx, r, c, ok) := M->parse_s9_addr(b, f[1]);
			if(!ok) continue;
			if(!M->is_pinned(b, sidx, r, c))
				M->toggle_pin(b, sidx, r, c);
			applied++;
		}
	}
	return (applied, nil);
}

save_flat(b: ref Book, path: string): string
{
	fd := sys->create(path, Sys->OWRITE, 8r664);
	if(fd == nil)
		return sys->sprint("cannot create %s: %r", path);
	return write_all(fd, array of byte book_to_flat(b));
}

load_flat(path: string): (ref Book, string)
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return (nil, sys->sprint("cannot open %s: %r", path));
	data := "";
	buf := array[16384] of byte;
	for(;;){
		n := sys->read(fd, buf, len buf);
		if(n <= 0) break;
		data += string buf[0:n];
	}
	book := ref Book(path, array[0] of ref Sheet, nil, M->default_scenarios(), 0, nil, nil);
	(nil, err) := apply_flat_text(book, data);
	if(err != nil)
		return (nil, err);
	if(len book.sheets == 0)
		return (nil, "no sheets found in " + path);
	F->recalc(book);
	return (book, nil);
}

# ---------------------------------------------------------------------------
# ODS (OpenDocument Spreadsheet) Importer & Exporter
# ---------------------------------------------------------------------------

load_ods(path: string): (ref Book, string)
{
	if(zip == nil || xml == nil)
		return (nil, "zip or xml module unavailable");
	sys->bind("#s", "/chan", Sys->MBEFORE);

	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return (nil, sys->sprint("cannot open %s: %r", path));
	(nil, cdf, err) := zip->open(fd);
	if(err != nil)
		return (nil, "zip->open: " + err);

	cf: ref CDFhdr;
	for(i := 0; i < len cdf; i++){
		if(cdf[i].filename == "content.xml"){
			cf = cdf[i];
			break;
		}
	}
	if(cf == nil)
		return (nil, "content.xml not found in " + path);

	(zfd, nil, zerr) := zip->openfile(fd, cf);
	if(zerr != nil)
		return (nil, "zip->openfile: " + zerr);

	tmp := sys->sprint("/tmp/ssheet_%d.xml", sys->pctl(0, nil));
	tfd := sys->create(tmp, Sys->OWRITE, 8r600);
	if(tfd == nil)
		return (nil, sys->sprint("cannot create %s: %r", tmp));
	buf := array[16384] of byte;
	for(;;){
		n := sys->read(zfd, buf, len buf);
		if(n <= 0) break;
		if((werr := write_all(tfd, buf[0:n])) != nil){
			tfd = nil;
			sys->remove(tmp);
			return (nil, werr);
		}
	}
	tfd = nil;
	zfd = nil;
	fd = nil;

	(p, xerr) := xml->open(tmp, nil, "");
	if(xerr != nil){
		sys->remove(tmp);
		return (nil, "xml->open: " + xerr);
	}

	book := ref Book(path, nil, nil, M->default_scenarios(), 0, nil, nil);
	sheets_rev: list of ref Sheet;

	for(;;){
		it := p.next();
		if(it == nil){
			if(p.readdepth > 0){
				p.up();
				continue;
			}
			break;
		}
		pick t := it {
		Tag =>
			if(t.name == "table:table"){
				sh := parse_table(p, t.attrs.get("table:name"));
				sheets_rev = sh :: sheets_rev;
			}else if(t.name == "table:named-expressions"){
				parse_named_exprs(p, book);
			}else{
				p.down();
			}
		}
	}

	ns := len sheets_rev;
	book.sheets = array[ns] of ref Sheet;
	idx := ns - 1;
	for(l := sheets_rev; l != nil; l = tl l)
		book.sheets[idx--] = hd l;

	for(nl := book.names; nl != nil; nl = tl nl){
		nr := hd nl;
		colon := -1;
		inquote := 0;
		for(ci := 0; ci < len nr.sheetname; ci++){
			if(nr.sheetname[ci] == '\'') inquote = !inquote;
			else if(nr.sheetname[ci] == ':' && !inquote){ colon = ci; break; }
		}
		p1 := nr.sheetname;
		if(colon >= 0) p1 = nr.sheetname[0:colon];
		(sidx, r, c, ok) := M->parse_odf_addr(book, 0, p1);
		if(ok){
			r2 := r; c2 := c;
			if(colon >= 0){
				(nil, rr2, cc2, ok2) := M->parse_odf_addr(book, sidx, nr.sheetname[colon + 1:]);
				if(ok2){
					if(rr2 < r){ t := r; r = rr2; rr2 = t; }
					if(cc2 < c){ t := c; c = cc2; cc2 = t; }
					r2 = rr2; c2 = cc2;
				}
			}
			nr.sheetidx = sidx;
			nr.row = r;
			nr.col = c;
			nr.row2 = r2;
			nr.col2 = c2;
		}
	}

	sys->remove(tmp);
	F->recalc(book);
	return (book, nil);
}

parse_named_exprs(p: ref Parser, book: ref Book)
{
	p.down();
	for(;;){
		it := p.next();
		if(it == nil) break;
		pick t := it {
		Tag =>
			if(t.name == "table:named-range"){
				nm := t.attrs.get("table:name");
				addr := t.attrs.get("table:cell-range-address");
				if(nm != nil && addr != nil){
					nr := ref NamedRange(nm, addr, -1, 0, 0, 0, 0);
					book.names = nr :: book.names;
				}
			}
		}
	}
	p.up();
}

parse_table(p: ref Parser, name: string): ref Sheet
{
	sh := ref Sheet(name, 0, 0, array[0] of array of ref Cell, nil, 0, 0, 0, 0);
	rows_rev: list of (int, array of ref Cell);
	cur_row := 0;
	max_row := 0;
	max_col := 0;

	p.down();
	for(;;){
		it := p.next();
		if(it == nil) break;
		pick t := it {
		Tag =>
			if(t.name == "table:table-row"){
				rrep_s := t.attrs.get("table:number-rows-repeated");
				rrep := 1;
				if(rrep_s != nil && int rrep_s > 0) rrep = int rrep_s;
				(rowcells, rowmaxcol, hasdata) := parse_row(p);
				if(hasdata){
					cnt := rrep;
					if(cnt > 200) cnt = 200;
					for(k := 0; k < cnt; k++){
						rc := rowcells;
						if(k > 0 && rowcells != nil){
							rc = array[len rowcells] of ref Cell;
							for(ci := 0; ci < len rowcells; ci++){
								oc := rowcells[ci];
								if(oc != nil)
									rc[ci] = ref Cell(oc.formula, oc.vtype, oc.raw_num, oc.raw_str, oc.cached_num, oc.cached_str, oc.has_cached, oc.val, oc.disp, oc.state);
							}
						}
						rows_rev = (cur_row + k, rc) :: rows_rev;
					}
					if(cur_row + cnt > max_row) max_row = cur_row + cnt;
					if(rowmaxcol > max_col) max_col = rowmaxcol;
				}
				cur_row += rrep;
			}
		}
	}
	p.up();

	sh.nrows = max_row;
	sh.ncols = max_col;
	sh.rows = array[max_row] of array of ref Cell;
	for(l := rows_rev; l != nil; l = tl l){
		(ridx, rc) := hd l;
		if(ridx >= 0 && ridx < max_row)
			sh.rows[ridx] = rc;
	}
	return sh;
}

parse_row(p: ref Parser): (array of ref Cell, int, int)
{
	cells_rev: list of (int, ref Cell);
	col := 0;
	max_col := 0;
	hasdata := 0;

	p.down();
	for(;;){
		it := p.next();
		if(it == nil) break;
		pick t := it {
		Tag =>
			if(t.name == "table:table-cell" || t.name == "table:covered-table-cell"){
				crep_s := t.attrs.get("table:number-columns-repeated");
				crep := 1;
				if(crep_s != nil && int crep_s > 0) crep = int crep_s;

				vt := t.attrs.get("office:value-type");
				f := t.attrs.get("table:formula");
				v := t.attrs.get("office:value");
				txt := read_cell_text(p);

				if(vt != nil || f != nil || len txt > 0){
					hasdata = 1;
					cnt := crep;
					if(cnt > 100) cnt = 100;
					for(k := 0; k < cnt; k++){
						c := ref Cell("", "", 0.0, "", 0.0, "", 0, Val(VEMPTY, 0.0, ""), "", 0);
						if(vt != nil) c.vtype = vt;
						if(f != nil) c.formula = f;
						if(v != nil){
							c.raw_num = real v;
							c.cached_num = c.raw_num;
							c.has_cached = 1;
						}
						if(len txt > 0){
							c.raw_str = txt;
							c.cached_str = txt;
						}
						cells_rev = (col + k, c) :: cells_rev;
					}
					if(col + cnt > max_col) max_col = col + cnt;
				}
				col += crep;
			}
		}
	}
	p.up();

	if(!hasdata || max_col == 0)
		return (nil, 0, 0);

	arr := array[max_col] of ref Cell;
	for(l := cells_rev; l != nil; l = tl l){
		(cidx, cell) := hd l;
		if(cidx >= 0 && cidx < max_col)
			arr[cidx] = cell;
	}
	return (arr, max_col, 1);
}

read_cell_text(p: ref Parser): string
{
	txt := "";
	p.down();
	for(;;){
		it := p.next();
		if(it == nil) break;
		pick t := it {
		Tag =>
			if(t.name == "text:p"){
				if(len txt > 0) txt += " ";
				txt += read_p_text(p);
			}
		}
	}
	p.up();
	return txt;
}

read_p_text(p: ref Parser): string
{
	s := "";
	p.down();
	for(;;){
		it := p.next();
		if(it == nil) break;
		pick t := it {
		Text =>
			s += t.ch;
		Tag =>
			if(t.name == "text:s"){
				cs := t.attrs.get("text:c");
				cnt := 1;
				if(cs != nil && int cs > 0) cnt = int cs;
				for(k := 0; k < cnt; k++) s += " ";
			}else{
				s += read_p_text(p);
			}
		}
	}
	p.up();
	return s;
}

xml_esc(s: string): string
{
	out := "";
	for(i := 0; i < len s; i++){
		c := s[i];
		case c {
		'&' => out += "&amp;";
		'<' => out += "&lt;";
		'>' => out += "&gt;";
		'"' => out += "&quot;";
		'\'' => out += "&apos;";
		* => out[len out] = c;
		}
	}
	return out;
}

xml_esc_odf_text(s: string): string
{
	out := "";
	n := len s;
	i := 0;
	while(i < n){
		c := s[i];
		if(c == ' '){
			j := i;
			while(j < n && s[j] == ' ') j++;
			cnt := j - i;
			if(i == 0 || j == n || cnt > 1){
				if(cnt == 1) out += "<text:s/>";
				else out += sys->sprint("<text:s text:c=\"%d\"/>", cnt);
			}else{
				out += " ";
			}
			i = j;
			continue;
		}
		case c {
		'&' => out += "&amp;";
		'<' => out += "&lt;";
		'>' => out += "&gt;";
		'"' => out += "&quot;";
		'\'' => out += "&apos;";
		* => out[len out] = c;
		}
		i++;
	}
	return out;
}

crc32_bytes(data: array of byte): int
{
	crc := int 16rffffffff;
	poly := int 16redb88320;
	for(i := 0; i < len data; i++){
		crc ^= int data[i];
		for(b := 0; b < 8; b++){
			if(crc & 1) crc = ((crc >> 1) & 16r7fffffff) ^ poly;
			else crc = (crc >> 1) & 16r7fffffff;
		}
	}
	return ~crc;
}

zip_put16(buf: array of byte, off, v: int)
{
	buf[off]   = byte (v & 16rff);
	buf[off+1] = byte ((v >> 8) & 16rff);
}

zip_put32(buf: array of byte, off, v: int)
{
	buf[off]   = byte (v & 16rff);
	buf[off+1] = byte ((v >> 8) & 16rff);
	buf[off+2] = byte ((v >> 16) & 16rff);
	buf[off+3] = byte ((v >> 24) & 16rff);
}

ods_content_xml(b: ref Book): string
{
	out := "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n";
	out += "<office:document-content xmlns:office=\"urn:oasis:names:tc:opendocument:xmlns:office:1.0\" ";
	out += "xmlns:table=\"urn:oasis:names:tc:opendocument:xmlns:table:1.0\" ";
	out += "xmlns:text=\"urn:oasis:names:tc:opendocument:xmlns:text:1.0\" ";
	out += "xmlns:of=\"urn:oasis:names:tc:opendocument:xmlns:of:1.2\" office:version=\"1.2\">\n";
	out += "<office:body><office:spreadsheet>\n";

	for(si := 0; si < len b.sheets; si++){
		sh := b.sheets[si];
		out += "<table:table table:name=\"" + xml_esc(sh.name) + "\">\n";
		maxr := -1;
		for(r := 0; r < sh.nrows && r < len sh.rows; r++){
			row := sh.rows[r];
			if(row == nil) continue;
			for(c := 0; c < len row; c++){
				cl := row[c];
				if(cl != nil && (len cl.formula > 0 || len cl.disp > 0 || cl.vtype != ""))
					maxr = r;
			}
		}
		for(r = 0; r <= maxr; r++){
			out += "<table:table-row>";
			row := sh.rows[r];
			if(row != nil){
				lastc := -1;
				for(c := 0; c < len row; c++){
					cl := row[c];
					if(cl != nil && (len cl.formula > 0 || len cl.disp > 0 || cl.vtype != ""))
						lastc = c;
				}
				empty_run := 0;
				for(c = 0; c <= lastc; c++){
					cl := row[c];
					isempty := (cl == nil || (len cl.formula == 0 && len cl.disp == 0 && cl.vtype == ""));
					if(isempty){ empty_run++; continue; }
					if(empty_run > 0){
						if(empty_run == 1) out += "<table:table-cell/>";
						else out += sys->sprint("<table:table-cell table:number-columns-repeated=\"%d\"/>", empty_run);
						empty_run = 0;
					}
					attrs := "";
					if(len cl.formula > 0){
						f := cl.formula;
						if(len f >= 4 && f[0:4] == "of:=")
							attrs += " table:formula=\"" + xml_esc(f) + "\"";
						else if(len f >= 1 && f[0] == '=')
							attrs += " table:formula=\"of:=" + xml_esc(f[1:]) + "\"";
						else
							attrs += " table:formula=\"of:=" + xml_esc(f) + "\"";
					}
					if(cl.vtype == "percentage" && cl.val.kind == VNUM){
						attrs += sys->sprint(" office:value-type=\"percentage\" office:value=\"%.15g\"", cl.val.num);
					}else if(cl.val.kind == VNUM){
						attrs += sys->sprint(" office:value-type=\"float\" office:value=\"%.15g\"", cl.val.num);
					}else if(len cl.formula == 0 && cl.vtype == "percentage"){
						attrs += sys->sprint(" office:value-type=\"percentage\" office:value=\"%.15g\"", cl.raw_num);
					}else if(len cl.formula == 0 && cl.vtype == "float"){
						attrs += sys->sprint(" office:value-type=\"float\" office:value=\"%.15g\"", cl.raw_num);
					}else{
						attrs += " office:value-type=\"string\"";
					}
					txt := M->format_plain(cl);
					out += "<table:table-cell" + attrs + "><text:p>" + xml_esc_odf_text(txt) + "</text:p></table:table-cell>";
				}
			}
			out += "</table:table-row>\n";
		}
		out += "</table:table>\n";
	}

	if(b.names != nil){
		out += "<table:named-expressions>\n";
		for(nl := b.names; nl != nil; nl = tl nl){
			nr := hd nl;
			if(nr.sheetidx >= 0 && nr.sheetidx < len b.sheets){
				sn := b.sheets[nr.sheetidx].name;
				addr := sys->sprint("$'%s'.$%s$%d", sn, M->colname(nr.col), nr.row + 1);
				if(nr.row2 > nr.row || nr.col2 > nr.col)
					addr += sys->sprint(":$'%s'.$%s$%d", sn, M->colname(nr.col2), nr.row2 + 1);
				out += "<table:named-range table:name=\"" + xml_esc(nr.name) + "\" table:cell-range-address=\"" + xml_esc(addr) + "\"/>\n";
			}
		}
		out += "</table:named-expressions>\n";
	}

	out += "</office:spreadsheet></office:body>\n</office:document-content>\n";
	return out;
}

save_ods(b: ref Book, path: string): string
{
	fd := sys->create(path, Sys->OWRITE, 8r666);
	if(fd == nil)
		return sys->sprint("cannot create %s: %r", path);

	names := array[] of { "mimetype", "META-INF/manifest.xml", "styles.xml", "content.xml" };
	manifest := "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n" +
		"<manifest:manifest xmlns:manifest=\"urn:oasis:names:tc:opendocument:xmlns:manifest:1.0\" manifest:version=\"1.2\">\n" +
		"  <manifest:file-entry manifest:full-path=\"/\" manifest:media-type=\"application/vnd.oasis.opendocument.spreadsheet\"/>\n" +
		"  <manifest:file-entry manifest:full-path=\"content.xml\" manifest:media-type=\"text/xml\"/>\n" +
		"  <manifest:file-entry manifest:full-path=\"styles.xml\" manifest:media-type=\"text/xml\"/>\n" +
		"</manifest:manifest>\n";
	styles := "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n" +
		"<office:document-styles xmlns:office=\"urn:oasis:names:tc:opendocument:xmlns:office:1.0\" office:version=\"1.2\"/>\n";
	payloads := array[] of {
		array of byte "application/vnd.oasis.opendocument.spreadsheet",
		array of byte manifest,
		array of byte styles,
		array of byte ods_content_xml(b)
	};

	nfiles := len names;
	offsets := array[nfiles] of int;
	crcs := array[nfiles] of int;
	off := 0;

	for(i := 0; i < nfiles; i++){
		nb := array of byte names[i];
		db := payloads[i];
		crc := crc32_bytes(db);
		offsets[i] = off;
		crcs[i] = crc;
		lh := array[30 + len nb] of byte;
		zip_put32(lh, 0, int 16r04034b50);
		zip_put16(lh, 4, 20);
		zip_put16(lh, 6, 0);
		zip_put16(lh, 8, 0);
		zip_put16(lh, 10, 0);
		zip_put16(lh, 12, 0);
		zip_put32(lh, 14, crc);
		zip_put32(lh, 18, len db);
		zip_put32(lh, 22, len db);
		zip_put16(lh, 26, len nb);
		zip_put16(lh, 28, 0);
		lh[30:] = nb;
		if((werr := write_all(fd, lh)) != nil) return werr;
		if(len db > 0 && (werr = write_all(fd, db)) != nil) return werr;
		off += len lh + len db;
	}

	cd_start := off;
	cd_size := 0;
	for(i = 0; i < nfiles; i++){
		nb := array of byte names[i];
		db := payloads[i];
		ch := array[46 + len nb] of byte;
		zip_put32(ch, 0, int 16r02014b50);
		zip_put16(ch, 4, 20);
		zip_put16(ch, 6, 20);
		zip_put16(ch, 8, 0);
		zip_put16(ch, 10, 0);
		zip_put16(ch, 12, 0);
		zip_put16(ch, 14, 0);
		zip_put32(ch, 16, crcs[i]);
		zip_put32(ch, 20, len db);
		zip_put32(ch, 24, len db);
		zip_put16(ch, 28, len nb);
		zip_put16(ch, 30, 0);
		zip_put16(ch, 32, 0);
		zip_put16(ch, 34, 0);
		zip_put16(ch, 36, 0);
		zip_put32(ch, 38, 0);
		zip_put32(ch, 42, offsets[i]);
		ch[46:] = nb;
		if((werr := write_all(fd, ch)) != nil) return werr;
		cd_size += len ch;
	}

	eocd := array[22] of byte;
	zip_put32(eocd, 0, int 16r06054b50);
	zip_put16(eocd, 4, 0);
	zip_put16(eocd, 6, 0);
	zip_put16(eocd, 8, nfiles);
	zip_put16(eocd, 10, nfiles);
	zip_put32(eocd, 12, cd_size);
	zip_put32(eocd, 16, cd_start);
	zip_put16(eocd, 20, 0);
	return write_all(fd, eocd);
}

# ---------------------------------------------------------------------------
# CSV Importer & Exporter
# ---------------------------------------------------------------------------

parse_csv_row(line: string): list of string
{
	fields: list of string;
	cur := "";
	inquotes := 0;
	n := len line;
	i := 0;
	while(i < n){
		c := line[i];
		if(inquotes){
			if(c == '"'){
				if(i + 1 < n && line[i + 1] == '"'){
					cur[len cur] = '"';
					i += 2;
					continue;
				}
				inquotes = 0;
			}else{
				cur[len cur] = c;
			}
		}else{
			if(c == '"') inquotes = 1;
			else if(c == ','){ fields = cur :: fields; cur = ""; }
			else if(c != '\r') cur[len cur] = c;
		}
		i++;
	}
	fields = cur :: fields;
	rev: list of string;
	for(l := fields; l != nil; l = tl l) rev = hd l :: rev;
	return rev;
}

load_csv(path: string): (ref Book, string)
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return (nil, sys->sprint("cannot open %s: %r", path));
	data := "";
	buf := array[16384] of byte;
	for(;;){
		n := sys->read(fd, buf, len buf);
		if(n <= 0) break;
		data += string buf[0:n];
	}
	sname := base_of_path(path);
	if(len sname >= 4 && M->tolower(sname[len sname - 4:]) == ".csv")
		sname = sname[0:len sname - 4];
	if(sname == "") sname = "Sheet1";

	b := ref Book(path, array[1] of ref Sheet, nil, M->default_scenarios(), 0, nil, nil);
	b.sheets[0] = ref Sheet(sname, 50, 12, array[64] of array of ref Cell, nil, 0, 0, 0, 0);

	r := 0;
	start := 0;
	n := len data;
	for(i := 0; i <= n; i++){
		if(i == n || data[i] == '\n'){
			line := data[start:i];
			if(len line > 0 && line[len line - 1] == '\r')
				line = line[0:len line - 1];
			start = i + 1;
			if(i == n && len line == 0) break;
			fl := parse_csv_row(line);
			c := 0;
			for(l := fl; l != nil; l = tl l){
				val := hd l;
				if(len val > 0) M->commit_cell_raw(b, 0, r, c, val);
				c++;
			}
			r++;
		}
	}
	F->recalc(b);
	return (b, nil);
}

csv_escape(s: string): string
{
	need := 0;
	for(i := 0; i < len s; i++){
		c := s[i];
		if(c == ',' || c == '"' || c == '\n' || c == '\r'){ need = 1; break; }
	}
	if(!need) return s;
	out := "\"";
	for(i = 0; i < len s; i++){
		if(s[i] == '"') out += "\"\"";
		else out[len out] = s[i];
	}
	return out + "\"";
}

save_csv(b: ref Book, sidx: int, path: string): string
{
	if(sidx < 0 || sidx >= len b.sheets)
		return "invalid sheet";
	sh := b.sheets[sidx];
	fd := sys->create(path, Sys->OWRITE, 8r666);
	if(fd == nil)
		return sys->sprint("cannot create %s: %r", path);
	maxr := -1;
	for(r := 0; r < sh.nrows && r < len sh.rows; r++){
		row := sh.rows[r];
		if(row == nil) continue;
		for(c := 0; c < len row; c++){
			if(row[c] != nil && len M->format_plain(row[c]) > 0)
				maxr = r;
		}
	}
	out := "";
	for(r = 0; r <= maxr; r++){
		row := sh.rows[r];
		if(row != nil){
			lastc := -1;
			for(c := 0; c < len row; c++){
				if(row[c] != nil && len M->format_plain(row[c]) > 0)
					lastc = c;
			}
			for(c = 0; c <= lastc; c++){
				if(c > 0) out += ",";
				if(row[c] != nil)
					out += csv_escape(M->format_plain(row[c]));
			}
		}
		out += "\n";
	}
	return write_all(fd, array of byte out);
}

save_compare_csv(b: ref Book, path: string): string
{
	if(b == nil || b.scenarios == nil)
		return "no scenarios";
	rows := F->build_compare_matrix(b);
	fd := sys->create(path, Sys->OWRITE, 8r666);
	if(fd == nil)
		return sys->sprint("cannot create %s: %r", path);
	nsc := len b.scenarios;
	out := "Metric / Cell";
	for(k := 0; k < nsc; k++){
		sn := "Base";
		if(b.scenarios[k] != nil) sn = b.scenarios[k].name;
		out += "," + csv_escape(sn);
		if(k > 0) out += "," + csv_escape(sn + " (Delta vs Base)");
	}
	out += "\n";
	if(rows != nil){
		for(i := 0; i < len rows; i++){
			cr := rows[i];
			if(cr.is_hdr){
				out += csv_escape(cr.label) + "\n";
				continue;
			}
			out += csv_escape(cr.label);
			for(k = 0; k < nsc && k < len cr.vals; k++){
				out += "," + csv_escape(cr.vals[k]);
				if(k > 0){
					ds := "";
					if(cr.has_num != nil && cr.has_num[0] && cr.has_num[k])
						ds = M->format_delta(cr.nums[0], cr.nums[k], cr.is_pct);
					out += "," + csv_escape(ds);
				}
			}
			out += "\n";
		}
	}
	return write_all(fd, array of byte out);
}

load_book(path: string): (ref Book, string)
{
	lp := M->tolower(path);
	if(len lp >= 4 && lp[len lp - 4:] == ".csv")
		return load_csv(path);
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return (nil, sys->sprint("cannot open %s: %r", path));
	hdr := array[4] of byte;
	n := sys->read(fd, hdr, len hdr);
	fd = nil;
	if(n >= 2 && hdr[0] == byte 'P' && hdr[1] == byte 'K')
		return load_ods(path);
	return load_flat(path);
}
