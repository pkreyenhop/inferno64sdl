/*
 * Plan 9 / 9front amd64 (6a) assembly helpers for emu/Plan9.
 *
 * 6c calling convention on amd64:
 *   1st argument is passed in AX (RARG); subsequent args at 8(FP), 16(FP), ...
 */

TEXT	tramp(SB), 1, $0
	MOVQ	AX, BX			/* nsp (new stack top) */
	MOVQ	fn+8(FP), CX		/* func to exec */
	MOVQ	arg+16(FP), DX		/* arg for func */

	ANDQ	$-16, BX		/* 16-byte align stack */
	LEAQ	-16(BX), SP		/* switch to new stack */

	MOVQ	DX, AX			/* 1st arg in RARG (AX) */
	MOVQ	DX, 0(SP)		/* home slot */
	CALL	*CX

	MOVQ	$0, AX
	MOVQ	$0, 0(SP)
	CALL	_exits(SB)
	RET

TEXT	vstack(SB), 1, $0
	MOVQ	ustack(SB), SP		/* switch to unshared stack */
	ANDQ	$-16, SP
	SUBQ	$16, SP
	MOVQ	AX, 0(SP)		/* arg already in AX (RARG) */
	CALL	exectramp(SB)
	RET

TEXT	FPsave(SB), 1, $0
	FSTENV	0(AX)			/* fpu ptr in AX (RARG) */
	RET

TEXT	FPrestore(SB), 1, $0
	FLDENV	0(AX)			/* fpu ptr in AX (RARG) */
	RET
