#include "lib9.h"
#include "kernel.h"
#include <isa.h>
#include "interp.h"
#include "runt.h"
#include "tlsmod.h"
#include <libsec.h>
#include "raise.h"

extern Sys_FD*	mkfd(int fd);

/* --- Portable ASN.1 DER X.509 Validity & RFC 6125 Hostname Verification --- */

typedef struct DerSlice DerSlice;
struct DerSlice {
	const uchar *p;
	int len;
};

static int
der_next(DerSlice *s, int *tag, DerSlice *val)
{
	int t, n, i;
	ulong l;

	if(s->len < 2)
		return 0;
	t = s->p[0];
	s->p++;
	s->len--;
	n = s->p[0];
	s->p++;
	s->len--;
	if((n & 0x80) == 0){
		l = n;
	}else{
		n &= 0x7f;
		if(n == 0 || n > 4 || s->len < n)
			return 0;
		l = 0;
		for(i = 0; i < n; i++){
			l = (l << 8) | s->p[0];
			s->p++;
			s->len--;
		}
	}
	if(l > (ulong)s->len)
		return 0;
	*tag = t;
	val->p = s->p;
	val->len = (int)l;
	s->p += l;
	s->len -= (int)l;
	return 1;
}

static int
parse_2d(const uchar *p)
{
	if(p[0] < '0' || p[0] > '9' || p[1] < '0' || p[1] > '9')
		return -1;
	return (p[0] - '0') * 10 + (p[1] - '0');
}

/* Convert UTC civil date/time to Unix epoch seconds (Howard Hinnant algorithm) */
static vlong
civil_to_epoch(int y, int m, int d, int hh, int mm, int ss)
{
	vlong era, yoe, doy, doe, days;

	if(m <= 2)
		y--;
	era = (y >= 0 ? y : y - 399) / 400;
	yoe = y - era * 400;
	doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1;
	doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
	days = era * 146097 + doe - 719468;
	return days * 86400 + hh * 3600 + mm * 60 + ss;
}

static int
parse_x509_time(int tag, DerSlice v, vlong *out)
{
	int y, mo, d, hh, mm, ss, off;

	if(tag == 0x17){
		/* UTCTime: YYMMDDHHMMSSZ */
		if(v.len < 13 || v.p[12] != 'Z')
			return 0;
		y = parse_2d(v.p);
		if(y < 0)
			return 0;
		y += (y >= 50) ? 1900 : 2000;
		off = 2;
	}else if(tag == 0x18){
		/* GeneralizedTime: YYYYMMDDHHMMSSZ */
		int hi, lo;
		if(v.len < 15 || v.p[14] != 'Z')
			return 0;
		hi = parse_2d(v.p);
		lo = parse_2d(v.p + 2);
		if(hi < 0 || lo < 0)
			return 0;
		y = hi * 100 + lo;
		off = 4;
	}else{
		return 0;
	}
	mo = parse_2d(v.p + off);
	d  = parse_2d(v.p + off + 2);
	hh = parse_2d(v.p + off + 4);
	mm = parse_2d(v.p + off + 6);
	ss = parse_2d(v.p + off + 8);
	if(mo < 1 || mo > 12 || d < 1 || d > 31 || hh < 0 || hh > 23 || mm < 0 || mm > 59 || ss < 0 || ss > 60)
		return 0;
	*out = civil_to_epoch(y, mo, d, hh, mm, ss);
	return 1;
}

static int
ascii_tolower(int c)
{
	if(c >= 'A' && c <= 'Z')
		return c - 'A' + 'a';
	return c;
}

/* RFC 6125 case-insensitive hostname / single-label wildcard match */
static int
dns_match(const char *host, const uchar *pat, int patlen)
{
	int hlen, i;
	const char *dot;

	if(host == nil || pat == nil || patlen <= 0)
		return 0;
	for(i = 0; i < patlen; i++)
		if(pat[i] == 0)
			return 0;
	hlen = strlen(host);
	if(hlen > 0 && host[hlen - 1] == '.')
		hlen--;
	if(patlen > 0 && pat[patlen - 1] == '.')
		patlen--;

	/* Exact match */
	if(hlen == patlen){
		for(i = 0; i < hlen; i++)
			if(ascii_tolower((uchar)host[i]) != ascii_tolower(pat[i]))
				break;
		if(i == hlen)
			return 1;
	}

	/* Left-most single-label wildcard: *.example.com */
	if(patlen > 2 && pat[0] == '*' && pat[1] == '.'){
		int slen = patlen - 2;
		const uchar *suf = pat + 2;
		/* Must contain at least one dot in suffix (refuse *.com) */
		int hasdot = 0;
		for(i = 0; i < slen; i++)
			if(suf[i] == '.')
				hasdot = 1;
		if(!hasdot)
			return 0;
		dot = memchr(host, '.', hlen);
		if(dot == nil || dot == host)
			return 0;
		if((host + hlen) - (dot + 1) != slen)
			return 0;
		for(i = 0; i < slen; i++)
			if(ascii_tolower((uchar)dot[1 + i]) != ascii_tolower(suf[i]))
				return 0;
		return 1;
	}
	return 0;
}

static int
parse_ipv4(const char *s, uchar out[4])
{
	int i, val, digits;

	for(i = 0; i < 4; i++){
		val = 0;
		digits = 0;
		while(*s >= '0' && *s <= '9'){
			val = val * 10 + (*s - '0');
			if(val > 255)
				return 0;
			digits++;
			s++;
		}
		if(digits == 0)
			return 0;
		out[i] = (uchar)val;
		if(i < 3){
			if(*s != '.')
				return 0;
			s++;
		}
	}
	return *s == '\0';
}

/* Verify leaf X.509 DER cert validity window and SAN/CN hostname match */
static int
verify_leaf_cert(const uchar *der, int derlen, const char *host, char *ebuf, int elen)
{
	static const uchar OID_CN[3]  = { 0x55, 0x04, 0x03 }; /* 2.5.4.3 */
	static const uchar OID_SAN[3] = { 0x55, 0x1d, 0x11 }; /* 2.5.29.17 */
	DerSlice top, cert, tbs, field, validity, t1, t2, subject, exts;
	int tag, t1tag, t2tag;
	vlong not_before, not_after, now;
	int have_san = 0, san_matched = 0, cn_matched = 0;
	uchar host_ip[4];
	int is_ipv4;

	if(der == nil || derlen <= 0){
		snprint(ebuf, elen, "tls: missing server certificate");
		return -1;
	}

	top.p = der;
	top.len = derlen;
	if(!der_next(&top, &tag, &cert) || tag != 0x30){
		snprint(ebuf, elen, "tls: malformed X.509 certificate");
		return -1;
	}
	if(!der_next(&cert, &tag, &tbs) || tag != 0x30){
		snprint(ebuf, elen, "tls: malformed TBSCertificate");
		return -1;
	}

	/* Optional [0] version */
	if(!der_next(&tbs, &tag, &field))
		goto bad;
	if(tag == 0xa0){
		if(!der_next(&tbs, &tag, &field)) /* serialNumber */
			goto bad;
	}
	if(!der_next(&tbs, &tag, &field)) /* signature */
		goto bad;
	if(!der_next(&tbs, &tag, &field)) /* issuer */
		goto bad;
	if(!der_next(&tbs, &tag, &validity) || tag != 0x30) /* validity */
		goto bad;
	if(!der_next(&tbs, &tag, &subject) || tag != 0x30) /* subject */
		goto bad;

	/* Check NotBefore <= now <= NotAfter */
	if(!der_next(&validity, &t1tag, &t1) || !der_next(&validity, &t2tag, &t2))
		goto bad;
	if(!parse_x509_time(t1tag, t1, &not_before) || !parse_x509_time(t2tag, t2, &not_after))
		goto bad;
	now = (vlong)osusectime() / 1000000;
	if(now > 1000000000){
		if(now < not_before){
			snprint(ebuf, elen, "tls: server certificate is not yet valid");
			return -1;
		}
		if(now > not_after){
			snprint(ebuf, elen, "tls: server certificate has expired");
			return -1;
		}
	}

	if(host == nil || host[0] == '\0')
		return 0;

	is_ipv4 = parse_ipv4(host, host_ip);

	/* Walk remaining TBSCertificate fields for [3] extensions */
	while(der_next(&tbs, &tag, &field)){
		if(tag != 0xa3)
			continue;
		if(!der_next(&field, &tag, &exts) || tag != 0x30)
			break;
		while(der_next(&exts, &tag, &field)){
			DerSlice ext, oid, extval, sanseq, gname;
			int etag;
			if(tag != 0x30)
				continue;
			ext = field;
			if(!der_next(&ext, &etag, &oid) || etag != 0x06)
				continue;
			if(oid.len != sizeof OID_SAN || memcmp(oid.p, OID_SAN, sizeof OID_SAN) != 0)
				continue;
			if(!der_next(&ext, &etag, &extval))
				continue;
			if(etag == 0x01){ /* optional critical BOOLEAN */
				if(!der_next(&ext, &etag, &extval))
					continue;
			}
			if(etag != 0x04) /* OCTET STRING */
				continue;
			if(!der_next(&extval, &etag, &sanseq) || etag != 0x30)
				continue;
			while(der_next(&sanseq, &etag, &gname)){
				if(etag == 0x82){ /* dNSName */
					have_san = 1;
					if(!is_ipv4 && dns_match(host, gname.p, gname.len))
						san_matched = 1;
				}else if(etag == 0x87 && gname.len == 4){ /* iPAddress v4 */
					have_san = 1;
					if(is_ipv4 && memcmp(host_ip, gname.p, 4) == 0)
						san_matched = 1;
				}
			}
		}
	}

	if(have_san){
		if(san_matched)
			return 0;
		snprint(ebuf, elen, "tls: certificate SAN mismatch for %s", host);
		return -1;
	}

	/* Fallback to Subject Common Name (CN) only when no SAN extension is present */
	while(der_next(&subject, &tag, &field)){
		DerSlice rdn, atv, oid, val;
		int rtag;
		if(tag != 0x31)
			continue;
		rdn = field;
		while(der_next(&rdn, &rtag, &atv)){
			if(rtag != 0x30)
				continue;
			if(!der_next(&atv, &rtag, &oid) || rtag != 0x06)
				continue;
			if(oid.len != sizeof OID_CN || memcmp(oid.p, OID_CN, sizeof OID_CN) != 0)
				continue;
			if(!der_next(&atv, &rtag, &val))
				continue;
			if(dns_match(host, val.p, val.len))
				cn_matched = 1;
		}
	}
	if(cn_matched)
		return 0;

	snprint(ebuf, elen, "tls: certificate hostname mismatch for %s", host);
	return -1;

bad:
	snprint(ebuf, elen, "tls: invalid X.509 certificate structure");
	return -1;
}

void
Tls_tlsclient(void *fp)
{
	F_Tls_tlsclient *f;
	int sfd, infd, vok;
	TLSconn conn;
	char snamebuf[256];
	char ebuf[ERRMAX];
	void *r0, *r1;

	f = fp;
	r0 = f->ret->t0;
	f->ret->t0 = H;
	destroy(r0);
	r1 = f->ret->t1;
	f->ret->t1 = H;
	destroy(r1);

	if(f->fd == H){
		f->ret->t1 = c2string("nil fd", 6);
		return;
	}
	infd = f->fd->fd;

	memset(&conn, 0, sizeof conn);
	snamebuf[0] = '\0';
	if(f->servername != H){
		snprint(snamebuf, sizeof snamebuf, "%s", string2c(f->servername));
		conn.serverName = snamebuf;
	}

	release();
	sfd = tlsClient(infd, &conn);
	if(sfd < 0){
		kgerrstr(ebuf, sizeof ebuf);
		vok = -1;
	}else{
		vok = 0;
		if(snamebuf[0] != '\0')
			vok = verify_leaf_cert(conn.cert, conn.certlen, snamebuf, ebuf, sizeof ebuf);
		if(vok < 0){
			kclose(sfd);
			sfd = -1;
		}
	}
	free(conn.cert);
	conn.cert = nil;
	acquire();

	if(sfd < 0){
		f->ret->t0 = H;
		f->ret->t1 = c2string(ebuf, strlen(ebuf));
		return;
	}
	f->ret->t0 = mkfd(sfd);
	f->ret->t1 = H;
}

void
Tls_tlsserver(void *fp)
{
	F_Tls_tlsserver *f;
	int sfd, infd;
	TLSconn conn;
	char ebuf[ERRMAX];
	void *r0, *r1;

	f = fp;
	r0 = f->ret->t0;
	f->ret->t0 = H;
	destroy(r0);
	r1 = f->ret->t1;
	f->ret->t1 = H;
	destroy(r1);

	if(f->fd == H){
		f->ret->t1 = c2string("nil fd", 6);
		return;
	}
	infd = f->fd->fd;

	memset(&conn, 0, sizeof conn);

	release();
	sfd = tlsServer(infd, &conn);
	if(sfd < 0)
		kgerrstr(ebuf, sizeof ebuf);
	free(conn.cert);
	conn.cert = nil;
	acquire();

	if(sfd < 0){
		f->ret->t0 = H;
		f->ret->t1 = c2string(ebuf, strlen(ebuf));
		return;
	}
	f->ret->t0 = mkfd(sfd);
	f->ret->t1 = H;
}

void
tlsmodinit(void)
{
	builtinmod("$Tls", Tlsmodtab, Tlsmodlen);
}
