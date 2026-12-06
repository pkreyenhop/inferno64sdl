/*
 * Plan 9 / 9front amd64 (6c) compatibility header for inferno64sdl.
 * Uses native <u.h> and <libc.h> from 9front.
 */
#include <u.h>
#include <libc.h>

#define	__LITTLE_ENDIAN	1	/* libmath/dtoa.c */

/* Fixed-width integer aliases used by inferno64sdl */
typedef	schar		s8;
typedef	schar		s8int;
typedef	uchar		u8;
typedef	uchar		u8int;
typedef	short		s16;
typedef	short		s16int;
typedef	ushort		u16;
typedef	ushort		u16int;
typedef	int		s32;
typedef	int		s32int;
typedef	uint		u32;
typedef	uint		u32int;
typedef	vlong		s64;
typedef	vlong		s64int;
typedef	uvlong		u64;
typedef	uvlong		u64int;
typedef	vlong		intptr;
typedef	uvlong		usize;

#ifndef EMU
typedef struct Proc Proc;
#endif
