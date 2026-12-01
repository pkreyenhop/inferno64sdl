#include <lib9.h>

void
setfcr(u32 fcr)
{
	unsigned short cw;
	__asm__ volatile("fnstcw %0" : "=m"(cw));
	cw = (cw & ~0x3f) | ((~fcr) & 0x3f);
	__asm__ volatile("fldcw %0" : : "m"(cw));
}

u32
getfcr(void)
{
	unsigned short cw;
	__asm__ volatile("fnstcw %0" : "=m"(cw));
	return (u32)(~cw & 0x3f);
}

u32
getfsr(void)
{
	unsigned short sw;
	__asm__ volatile("fnstsw %0" : "=am"(sw));
	return sw;
}

void
setfsr(u32 fsr)
{
	USED(fsr);
	__asm__ volatile("fnclex");
}
