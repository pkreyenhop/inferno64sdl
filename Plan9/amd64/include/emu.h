/*
 * Plan 9 / 9front amd64 machine-specific declarations for emu.
 * Must agree with emu/Plan9/asm-amd64.s and emu/Plan9/os.c.
 */

typedef struct FPU FPU;
struct FPU
{
	uchar	env[32];
};

extern	Proc**	Xup;
#define	up	(*Xup)

typedef	jmp_buf	osjmpbuf;
#define	ossetjmp(buf)	setjmp(buf)
