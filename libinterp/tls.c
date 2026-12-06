#include "lib9.h"
#include "kernel.h"
#include <isa.h>
#include "interp.h"
#include "runt.h"
#include "tlsmod.h"
#include <libsec.h>
#include "raise.h"

extern Sys_FD*	mkfd(int fd);

void
Tls_tlsclient(void *fp)
{
	F_Tls_tlsclient *f;
	int sfd, infd;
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
	if(f->servername != H){
		snprint(snamebuf, sizeof snamebuf, "%s", string2c(f->servername));
		conn.serverName = snamebuf;
	}

	release();
	sfd = tlsClient(infd, &conn);
	if(sfd < 0)
		kgerrstr(ebuf, sizeof ebuf);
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
