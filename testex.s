;
; TESTEX.PRG - SDEXTJOY Diagnostics, Rwabs Tracer & Large-File Copy Test
;
; Captures OS/TOS environment, _bufl BCB chains, SDEXTJOY API state,
; MBR + partition boot sectors, live BIOS Getbpb() + GEMDOS Dfree(),
; runs an optional 256 KB - 20 MB write/read/verify stress test while
; tracing all Rwabs calls, and saves the report to Floppy (A:\TESTEX.TXT)
; or SD Disk (X:\TESTEX.TXT) after the test finishes.
;

INSTALL_MARKER		equ	$CEDBCEDB
LOG_BUF_SIZE		equ	16384
IO_BUF_SIZE		equ	32768		; 32 KB (64 sectors) per Fwrite/Fread chunk
IO_BUF_SECTORS		equ	(IO_BUF_SIZE/512)
MAX_BCB_WALK		equ	16
MAX_FIRST_TRACE		equ	16
MAX_ERR_TRACE		equ	16
MAX_RING_TRACE		equ	64		; power of 2
TRACE_ENTRY_SIZE	equ	16		; seq.w, rwflag.w, count.w, ms.w, recno.l, ret.l

	section	text

Start:
	move.l	4(a7),a0		; basepage
	lea	stack_top,a7		; private stack before Mshrink
	move.l	24(a0),a1		; p_bbase
	adda.l	28(a0),a1		; + p_blen
	suba.l	a0,a1			; total program + bss length
	move.l	a1,-(a7)
	move.l	a0,-(a7)
	clr.w	-(a7)
	move.w	#$4A,-(a7)		; Mshrink
	trap	#1
	lea	12(a7),a7

	lea	MsgBanner,a0
	bsr	PrintMsg

	bsr	InitLog
	bsr	CollectDiagnostics
	bsr	PrintSummaryScreen

	tst.w	target_drv
	bmi.s	.no_test_drive

.ask_test:
	bsr	PrintTestMenu
	bsr	WaitKey
	bsr	ToUpper

	cmpi.b	#'S',d0
	beq.s	.save_menu
	cmpi.b	#'N',d0
	beq.s	.next_drive
	cmpi.b	#'1',d0
	beq.s	.test_256k
	cmpi.b	#'2',d0
	beq.s	.test_1m
	cmpi.b	#'3',d0
	beq.s	.test_2m
	cmpi.b	#'4',d0
	beq.s	.test_4m
	cmpi.b	#'5',d0
	beq.s	.test_20m
	bra.s	.ask_test

.next_drive:
	bsr	SelectNextDrive
	bra.s	.ask_test

.test_256k:
	move.w	#8,test_chunks		; 8 * 32 KB = 256 KB
	bra.s	.do_stress
.test_1m:
	move.w	#32,test_chunks		; 32 * 32 KB = 1 MB
	bra.s	.do_stress
.test_2m:
	move.w	#64,test_chunks		; 64 * 32 KB = 2 MB
	bra.s	.do_stress
.test_4m:
	move.w	#128,test_chunks	; 128 * 32 KB = 4 MB
	bra.s	.do_stress
.test_20m:
	move.w	#640,test_chunks	; 640 * 32 KB = 20 MB

.do_stress:
	bsr	RunStressTest
	bra.s	.save_menu

.no_test_drive:
	lea	MsgNoSDMounted,a0
	bsr	PrintMsg

.save_menu:
	bsr	SaveReportMenu

	clr.w	-(a7)			; Pterm0
	trap	#1

;====================================================================
; Phase 1: Collect Read-Only System, BCB, Driver, MBR & BPB Info
;====================================================================

CollectDiagnostics:
	movem.l	d0-d7/a0-a6,-(a7)

	lea	StrLogHdr,a0
	bsr	LogStr

	; Current drive via GEMDOS Dgetdrv
	move.w	#$19,-(a7)		; Dgetdrv
	trap	#1
	addq.l	#2,a7
	move.w	d0,cur_drv

	; Sample Supervisor low-memory system variables & driver API
	pea	SuReadSysInfo(pc)
	move.w	#38,-(a7)		; Supexec
	trap	#14
	addq.l	#6,a7

	; OS line
	lea	StrOS,a0
	bsr	LogStr
	tst.b	sys_is_emutos
	beq.s	.is_tos
	lea	StrEmuTOS,a0
	bra.s	.os_name_ok
.is_tos:
	lea	StrAtariTOS,a0
.os_name_ok:
	bsr	LogStr
	moveq	#0,d0
	move.w	sys_os_ver,d0
	bsr	LogHex16
	lea	StrRAM,a0
	bsr	LogStr
	move.l	sys_phystop,d0
	bsr	LogHex32
	lea	StrOpenParen,a0
	bsr	LogStr
	move.l	sys_phystop,d0
	lsr.l	#8,d0
	lsr.l	#2,d0			; bytes -> KB
	bsr	LogDec32
	lea	StrKBClose,a0
	bsr	LogStr
	bsr	LogCRLF

	; _drvbits + current drive
	lea	StrDrvBits,a0
	bsr	LogStr
	move.l	sys_drvbits,d0
	bsr	LogHex32
	lea	StrSpace,a0
	bsr	LogStr
	move.l	sys_drvbits,d0
	bsr	LogDrvBitsLetters
	lea	StrCurDrv,a0
	bsr	LogStr
	move.w	cur_drv,d0
	addi.b	#'A',d0
	bsr	LogChar
	move.b	#':',d0
	bsr	LogChar
	bsr	LogCRLF

	; BCB chains
	bsr	DumpBCBChains

	; Driver API info
	bsr	DumpDriverInfo

	; Initialize target_drv = -1, find active SD or fallback BIOS partitions
	move.w	#-1,target_drv
	clr.w	mounted_count
	tst.w	drv_present
	beq.s	.scan_bios_drives

	; Read MBR (sector 0) if card type != 0
	tst.b	drv_sd_type
	beq	.diag_done

	bsr	DumpMBR
	bra.s	.inspect_slots

.scan_bios_drives:
	; Populate drv_drives[0..3] from _drvbits bits 2..25 (C:..Z:) for ACSI/BIOS testing
	lea	drv_drives,a0
	move.w	#-1,(a0)+
	move.w	#-1,(a0)+
	move.w	#-1,(a0)+
	move.w	#-1,(a0)+
	lea	drv_drives,a0
	move.l	sys_drvbits,d0
	moveq	#2,d1			; start at C:
	moveq	#0,d2			; count 0..3
.bios_drv_lp:
	btst.l	d1,d0
	beq.s	.bios_drv_next
	move.w	d1,(a0)+
	addq.w	#1,d2
	cmpi.w	#4,d2
	bhs.s	.inspect_slots
.bios_drv_next:
	addq.w	#1,d1
	cmpi.w	#26,d1
	blo.s	.bios_drv_lp
	tst.w	d2
	beq	.diag_done

.inspect_slots:
	; Inspect each active partition slot 0..3
	moveq	#0,d5			; slot index 0..3
.slot_loop:
	move.w	d5,d0
	add.w	d0,d0
	lea	drv_drives,a0
	move.w	(a0,d0.w),d6		; d6.w = BIOS drive number (or -1)
	bmi.s	.next_slot

	; Record first mounted SD drive as default target
	tst.w	target_drv
	bpl.s	.have_target
	move.w	d6,target_drv
.have_target:
	addq.w	#1,mounted_count
	move.w	d5,d0
	move.w	d6,d1
	bsr	DumpPartitionInfo

.next_slot:
	addq.w	#1,d5
	cmpi.w	#4,d5
	blo.s	.slot_loop

.diag_done:
	movem.l	(a7)+,d0-d7/a0-a6
	rts

;----------------------------------------
; Supexec: Read OSHEADER, _phystop, _drvbits, _bufl, SD_API_Table
;----------------------------------------
SuReadSysInfo:
	movea.l	$4F2.w,a0		; _sysbase -> OSHEADER
	movea.l	8(a0),a1		; os_beg
	move.w	2(a1),sys_os_ver
	clr.b	sys_is_emutos
	cmpi.l	#'ETOS',$2C(a1)
	bne.s	.not_etos
	move.b	#1,sys_is_emutos
.not_etos:
	move.l	$42E.w,sys_phystop
	move.l	$4C2.w,sys_drvbits
	move.l	$4B2.w,sys_bufl0
	move.l	$4B6.w,sys_bufl1

	clr.w	drv_present
	clr.b	drv_sd_type
	clr.b	drv_sd_err
	clr.b	drv_last_r1
	clr.l	drv_capacity

	move.l	$472.w,a0		; hdv_bpb
	cmpi.l	#INSTALL_MARKER,-10(a0)
	bne	.no_drv
	move.l	-14(a0),a1		; SD_API_Table
	cmpi.l	#INSTALL_MARKER,(a1)
	bne	.no_drv

	move.w	#1,drv_present
	move.l	a1,api_ptr
	move.w	4(a1),drv_ver

	move.l	38(a1),a0		; -> sd_type
	move.b	(a0),drv_sd_type
	cmpi.w	#$0105,drv_ver
	blo.s	.skip_err
	move.l	42(a1),a0		; -> sd_err
	move.b	(a0),drv_sd_err
.skip_err:
	cmpi.w	#$0106,drv_ver
	blo.s	.skip_r1
	move.l	46(a1),a0		; -> sd_last_r1
	move.b	(a0),drv_last_r1
.skip_r1:
	; Copy 4 drive words, 4 first_sector longs, 4 good_partition bytes
	move.l	26(a1),a0
	lea	drv_drives,a2
	moveq	#3,d0
.cp_drv:
	move.w	(a0)+,(a2)+
	dbra	d0,.cp_drv

	move.l	30(a1),a0
	lea	drv_first_sec,a2
	moveq	#3,d0
.cp_sec:
	move.l	(a0)+,(a2)+
	dbra	d0,.cp_sec

	move.l	34(a1),a0
	lea	drv_good_part,a2
	moveq	#3,d0
.cp_good:
	move.b	(a0)+,(a2)+
	dbra	d0,.cp_good

	; Query capacity if card mounted
	tst.b	drv_sd_type
	beq.s	.no_drv
	movem.l	d1-d7/a0-a6,-(a7)
	move.l	22(a1),a0		; SD_ReadCapacity
	jsr	(a0)
	move.l	d0,drv_capacity
	movem.l	(a7)+,d1-d7/a0-a6

.no_drv:
	rts

;----------------------------------------
; Dump _bufl[0] and _bufl[1] BCB chains (via Supexec snapshot)
;----------------------------------------
DumpBCBChains:
	lea	StrBCB0,a0
	move.l	sys_bufl0,d0
	bsr.s	.dump_one_chain
	lea	StrBCB1,a0
	move.l	sys_bufl1,d0
	bsr.s	.dump_one_chain
	rts

.dump_one_chain:
	bsr	LogStr
	tst.l	d0
	bne.s	.walk
	lea	StrNull,a0
	bsr	LogStr
	bsr	LogCRLF
	rts
.walk:
	move.l	d0,bcb_cur_ptr
	clr.w	bcb_walk_cnt
	clr.l	bcb_prev_buf
.bcb_loop:
	pea	SuReadOneBCB(pc)
	move.w	#38,-(a7)
	trap	#14
	addq.l	#6,a7

	lea	StrBCBEntry,a0
	bsr	LogStr
	moveq	#0,d0
	move.w	bcb_walk_cnt,d0
	bsr	LogDec32
	lea	StrBCBDrv,a0
	bsr	LogStr
	move.w	bcb_snap_drv,d0
	ext.l	d0
	bsr	LogDec32Signed
	lea	StrBCBRec,a0
	bsr	LogStr
	moveq	#0,d0
	move.w	bcb_snap_rec,d0
	bsr	LogDec32
	lea	StrBCBBuf,a0
	bsr	LogStr
	move.l	bcb_snap_bufr,d0
	bsr	LogHex32

	move.l	bcb_prev_buf,d1
	beq.s	.no_delta
	move.l	bcb_snap_bufr,d0
	sub.l	d1,d0
	lea	StrBCBDelta,a0
	bsr	LogStr
	bsr	LogDec32Signed
.no_delta:
	move.l	bcb_snap_bufr,bcb_prev_buf
	bsr	LogCRLF

	addq.w	#1,bcb_walk_cnt
	cmpi.w	#MAX_BCB_WALK,bcb_walk_cnt
	bhs.s	.done_chain
	move.l	bcb_snap_next,d0
	beq.s	.done_chain
	move.l	d0,bcb_cur_ptr
	bra	.bcb_loop
.done_chain:
	rts

SuReadOneBCB:
	movea.l	bcb_cur_ptr,a0
	move.l	0(a0),bcb_snap_next
	move.w	4(a0),bcb_snap_drv
	move.w	8(a0),bcb_snap_rec
	move.l	16(a0),bcb_snap_bufr
	rts

;----------------------------------------
; Dump SDEXTJOY driver API info
;----------------------------------------
DumpDriverInfo:
	lea	StrDrvHdr,a0
	bsr	LogStr
	tst.w	drv_present
	bne.s	.installed
	lea	StrNotInst,a0
	bsr	LogStr
	bsr	LogCRLF
	rts
.installed:
	lea	StrVer,a0
	bsr	LogStr
	moveq	#0,d0
	move.w	drv_ver,d0
	bsr	LogHex16
	lea	StrSDType,a0
	bsr	LogStr
	moveq	#0,d0
	move.b	drv_sd_type,d0
	bsr	LogDec32
	lea	StrSDErr,a0
	bsr	LogStr
	moveq	#0,d0
	move.b	drv_sd_err,d0
	bsr	LogDec32
	lea	StrLastR1,a0
	bsr	LogStr
	moveq	#0,d0
	move.b	drv_last_r1,d0
	bsr	LogHex8
	bsr	LogCRLF

	lea	StrCap,a0
	bsr	LogStr
	move.l	drv_capacity,d0
	bsr	LogDec32
	lea	StrSecMB,a0
	bsr	LogStr
	move.l	drv_capacity,d0
	lsr.l	#8,d0
	lsr.l	#3,d0
	bsr	LogDec32
	lea	StrMBParen,a0
	bsr	LogStr
	bsr	LogCRLF

	; Slots 0..3
	moveq	#0,d4
.sl:
	lea	StrSlot,a0
	bsr	LogStr
	move.l	d4,d0
	bsr	LogDec32
	lea	StrSlotDrv,a0
	bsr	LogStr
	move.w	d4,d0
	add.w	d0,d0
	lea	drv_drives,a0
	move.w	(a0,d0.w),d1
	bmi.s	.unassigned
	move.b	d1,d0
	addi.b	#'A',d0
	bsr	LogChar
	move.b	#':',d0
	bsr	LogChar
	bra.s	.slot_good
.unassigned:
	lea	StrDashDash,a0
	bsr	LogStr
.slot_good:
	lea	StrSlotGood,a0
	bsr	LogStr
	lea	drv_good_part,a0
	moveq	#0,d0
	move.b	(a0,d4.w),d0
	bsr	LogDec32
	lea	StrSlotStart,a0
	bsr	LogStr
	move.w	d4,d0
	lsl.w	#2,d0
	lea	drv_first_sec,a0
	move.l	(a0,d0.w),d0
	bsr	LogDec32
	bsr	LogCRLF

	addq.w	#1,d4
	cmpi.w	#4,d4
	blo	.sl
	rts

;----------------------------------------
; Read physical sector into sector_buf via SD_ReadData (API+14)
; Input: d0.l = physical LBA. Returns d0.l = 0 OK / -1 err
;----------------------------------------
ReadPhysSector:
	move.l	d0,raw_lba
	pea	SuReadPhysSector(pc)
	move.w	#38,-(a7)
	trap	#14
	addq.l	#6,a7
	move.l	raw_res,d0
	rts

SuReadPhysSector:
	movem.l	d1-d7/a0-a6,-(a7)
	move.l	api_ptr,a1
	move.l	14(a1),a1		; SD_ReadData
	move.l	raw_lba,d0
	moveq	#1,d1
	lea	sector_buf,a0
	jsr	(a1)
	move.l	d0,raw_res
	movem.l	(a7)+,d1-d7/a0-a6
	rts

;----------------------------------------
; Dump MBR sector 0
;----------------------------------------
DumpMBR:
	moveq	#0,d0
	bsr	ReadPhysSector
	tst.l	d0
	beq.s	.mbr_ok
	lea	StrMBRFail,a0
	bsr	LogStr
	bsr	LogCRLF
	rts
.mbr_ok:
	lea	StrMBRSig,a0
	bsr	LogStr
	lea	sector_buf+510,a0
	bsr	ReadLE16
	bsr	LogHex16
	bsr	LogCRLF

	lea	sector_buf+446,a3
	moveq	#0,d4
.mbr_p:
	lea	StrMBRP,a0
	bsr	LogStr
	move.l	d4,d0
	bsr	LogDec32
	lea	StrMBRBoot,a0
	bsr	LogStr
	moveq	#0,d0
	move.b	0(a3),d0
	bsr	LogHex8
	lea	StrMBRType,a0
	bsr	LogStr
	moveq	#0,d0
	move.b	4(a3),d0
	bsr	LogHex8
	lea	StrMBRStart,a0
	bsr	LogStr
	lea	8(a3),a0
	bsr	ReadLE32
	bsr	LogDec32
	lea	StrMBRLen,a0
	bsr	LogStr
	lea	12(a3),a0
	bsr	ReadLE32
	move.l	d0,d5
	bsr	LogDec32
	lea	StrOpenParen,a0
	bsr	LogStr
	move.l	d5,d0
	lsr.l	#8,d0
	lsr.l	#3,d0
	bsr	LogDec32
	lea	StrMBClose,a0
	bsr	LogStr
	bsr	LogCRLF

	lea	16(a3),a3
	addq.w	#1,d4
	cmpi.w	#4,d4
	blo	.mbr_p
	rts

;----------------------------------------
; Dump Boot Sector, Getbpb, and Dfree for one active partition
; Input: d0.w = slot (0..3), d1.w = BIOS drive (0..31)
;----------------------------------------
DumpPartitionInfo:
	movem.l	d4-d7/a3,-(a7)
	move.w	d0,d4			; d4 = slot
	move.w	d1,d5			; d5 = drive

	lea	StrPartHdr,a0
	bsr	LogStr
	move.w	d5,d0
	addi.b	#'A',d0
	bsr	LogChar
	move.b	#':',d0
	bsr	LogChar
	lea	StrOpenSlot,a0
	bsr	LogStr
	moveq	#0,d0
	move.w	d4,d0
	bsr	LogDec32
	lea	StrCloseParen,a0
	bsr	LogStr
	bsr	LogCRLF

	; Read physical boot sector only when SDEXTJOY driver is installed
	tst.w	drv_present
	beq	.do_getbpb

	move.w	d4,d0
	lsl.w	#2,d0
	lea	drv_first_sec,a0
	move.l	(a0,d0.w),d0
	bsr	ReadPhysSector
	tst.l	d0
	bne	.boot_err

	lea	sector_buf,a3
	lea	StrBootBPB,a0
	bsr	LogStr

	lea	11(a3),a0
	bsr	ReadLE16		; bytesPerSec
	bsr	LogDec32
	lea	StrSPC,a0
	bsr	LogStr
	moveq	#0,d0
	move.b	13(a3),d0		; secPerClus
	move.w	d0,d6			; save for screen summary
	bsr	LogDec32
	lea	StrResvd,a0
	bsr	LogStr
	lea	14(a3),a0
	bsr	ReadLE16
	bsr	LogDec32
	lea	StrFATs,a0
	bsr	LogStr
	moveq	#0,d0
	move.b	16(a3),d0
	bsr	LogDec32
	lea	StrRootEnt,a0
	bsr	LogStr
	lea	17(a3),a0
	bsr	ReadLE16
	bsr	LogDec32
	bsr	LogCRLF

	lea	StrBootBPB2,a0
	bsr	LogStr
	lea	22(a3),a0
	bsr	ReadLE16		; secPerFat
	bsr	LogDec32
	lea	StrTotSec,a0
	bsr	LogStr
	lea	19(a3),a0
	bsr	ReadLE16
	tst.l	d0
	bne.s	.have_tot
	lea	32(a3),a0
	bsr	ReadLE32
.have_tot:
	bsr	LogDec32
	lea	StrSig,a0
	bsr	LogStr
	lea	510(a3),a0
	bsr	ReadLE16
	bsr	LogHex16
	bsr	LogCRLF
	bra.s	.do_getbpb

.boot_err:
	lea	StrBootReadErr,a0
	bsr	LogStr
	bsr	LogCRLF

.do_getbpb:
	; Call BIOS Getbpb(d5)
	move.w	d5,-(a7)
	move.w	#7,-(a7)		; Getbpb
	trap	#13
	addq.l	#4,a7
	tst.l	d0
	bne.s	.bpb_ok
	lea	StrGetbpbNull,a0
	bsr	LogStr
	bsr	LogCRLF
	bra	.do_dfree

.bpb_ok:
	move.l	d0,bpb_cur_ptr
	pea	SuReadBPB(pc)
	move.w	#38,-(a7)
	trap	#14
	addq.l	#6,a7

	lea	StrTOSBPB,a0
	bsr	LogStr
	moveq	#0,d0
	move.w	bpb_snap+0,d0		; recsiz
	move.w	d0,last_recsiz
	bsr	LogDec32
	lea	StrBPBCls,a0
	bsr	LogStr
	moveq	#0,d0
	move.w	bpb_snap+2,d0		; clsiz
	bsr	LogDec32
	lea	StrBPBClsb,a0
	bsr	LogStr
	moveq	#0,d0
	move.w	bpb_snap+4,d0		; clsizb (unsigned)
	move.w	d0,last_clsizb
	bsr	LogDec32
	lea	StrBPBRdl,a0
	bsr	LogStr
	moveq	#0,d0
	move.w	bpb_snap+6,d0		; rdlen
	bsr	LogDec32
	lea	StrBPBFsiz,a0
	bsr	LogStr
	moveq	#0,d0
	move.w	bpb_snap+8,d0		; fsiz
	bsr	LogDec32
	bsr	LogCRLF

	lea	StrTOSBPB2,a0
	bsr	LogStr
	moveq	#0,d0
	move.w	bpb_snap+10,d0		; fatrec
	bsr	LogDec32
	lea	StrBPBDat,a0
	bsr	LogStr
	moveq	#0,d0
	move.w	bpb_snap+12,d0		; datrec
	bsr	LogDec32
	lea	StrBPBNumcl,a0
	bsr	LogStr
	moveq	#0,d0
	move.w	bpb_snap+14,d0		; numcl (unsigned)
	bsr	LogDec32
	lea	StrBPBFlags,a0
	bsr	LogStr
	moveq	#0,d0
	move.w	bpb_snap+16,d0		; b_flags
	bsr	LogHex16

	; total_log = datrec + numcl * clsiz
	move.w	bpb_snap+14,d0		; numcl
	mulu.w	bpb_snap+2,d0		; * clsiz
	moveq	#0,d1
	move.w	bpb_snap+12,d1		; datrec
	add.l	d1,d0
	move.l	d0,last_tot_log
	lea	StrBPBTotLog,a0
	bsr	LogStr
	bsr	LogDec32
	bsr	LogCRLF

.do_dfree:
	; Call GEMDOS Dfree(&dfree_buf, d5 + 1)
	move.w	d5,d0
	addq.w	#1,d0
	move.w	d0,-(a7)
	pea	dfree_buf
	move.w	#$36,-(a7)		; Dfree
	trap	#1
	addq.l	#8,a7
	tst.l	d0
	beq.s	.dfree_ok
	lea	StrDfreeErr,a0
	bsr	LogStr
	bsr	LogDec32Signed
	bsr	LogCRLF
	bra.s	.part_done
.dfree_ok:
	lea	StrDfree,a0
	bsr	LogStr
	move.l	dfree_buf+0,d0		; b_free
	bsr	LogDec32
	lea	StrSlash,a0
	bsr	LogStr
	move.l	dfree_buf+4,d0		; b_total
	bsr	LogDec32
	lea	StrDFSec,a0
	bsr	LogStr
	move.l	dfree_buf+8,d0		; b_secsiz
	bsr	LogDec32
	lea	StrDFCls,a0
	bsr	LogStr
	move.l	dfree_buf+12,d0		; b_clsiz
	bsr	LogDec32
	bsr	LogCRLF

.part_done:
	movem.l	(a7)+,d4-d7/a3
	rts

SuReadBPB:
	movea.l	bpb_cur_ptr,a0
	lea	bpb_snap,a1
	moveq	#8,d0
.cp_bpb:
	move.w	(a0)+,(a1)+
	dbra	d0,.cp_bpb
	rts

;====================================================================
; Screen Summary & Menus (40 columns max)
;====================================================================

PrintSummaryScreen:
	lea	MsgSysOS,a0
	bsr	PrintMsg
	tst.b	sys_is_emutos
	beq.s	.sc_tos
	lea	StrEmuTOS,a0
	bra.s	.sc_os2
.sc_tos:
	lea	StrAtariTOS,a0
.sc_os2:
	bsr	PrintMsg
	moveq	#0,d0
	move.w	sys_os_ver,d0
	bsr	PrintHex16
	lea	MsgSpaceRAM,a0
	bsr	PrintMsg
	move.l	sys_phystop,d0
	lsr.l	#8,d0
	lsr.l	#2,d0
	bsr	PrintDec32
	lea	MsgKB,a0
	bsr	PrintMsg

	tst.w	drv_present
	bne.s	.sc_drv
	lea	MsgNoDriver,a0
	bsr	PrintMsg
	bra.s	.sc_bpb
.sc_drv:
	lea	MsgDriverOK,a0
	bsr	PrintMsg
	moveq	#0,d0
	move.w	drv_ver,d0
	bsr	PrintHex16
	lea	MsgCardType,a0
	bsr	PrintMsg
	moveq	#0,d0
	move.b	drv_sd_type,d0
	bsr	PrintDec32
	lea	MsgCapMB,a0
	bsr	PrintMsg
	move.l	drv_capacity,d0
	lsr.l	#8,d0
	lsr.l	#3,d0
	bsr	PrintDec32
	lea	MsgMBNL,a0
	bsr	PrintMsg

.sc_bpb:
	tst.w	mounted_count
	beq.s	.sc_done

	lea	MsgLastBPB,a0
	bsr	PrintMsg
	moveq	#0,d0
	move.w	last_recsiz,d0
	bsr	PrintDec32
	lea	MsgTotLog,a0
	bsr	PrintMsg
	move.l	last_tot_log,d0
	bsr	PrintDec32
	lea	MsgCRLF,a0
	bsr	PrintMsg

	cmpi.l	#32760,last_tot_log
	bls.s	.chk_clsizb
	lea	MsgWarnLogSec,a0
	bsr	PrintMsg
.chk_clsizb:
	cmpi.w	#$8000,last_clsizb
	blo.s	.sc_done
	lea	MsgWarnClsizb,a0
	bsr	PrintMsg
.sc_done:
	rts

PrintTestMenu:
	lea	MsgTargetDrv,a0
	bsr	PrintMsg
	move.w	target_drv,d0
	addi.b	#'A',d0
	bsr	ConOut
	lea	MsgColonNL,a0
	bsr	PrintMsg
	lea	MsgTestMenu,a0
	bsr	PrintMsg
	cmpi.w	#1,mounted_count
	bls.s	.no_next
	lea	MsgNextDrvOpt,a0
	bsr	PrintMsg
.no_next:
	lea	MsgPrompt,a0
	bsr	PrintMsg
	rts

SelectNextDrive:
	cmpi.w	#1,mounted_count
	bls.s	.done
	move.w	target_drv,d2
	moveq	#0,d3			; current slot search
.find_cur:
	move.w	d3,d0
	add.w	d0,d0
	lea	drv_drives,a0
	cmp.w	(a0,d0.w),d2
	beq.s	.advance
	addq.w	#1,d3
	cmpi.w	#4,d3
	blo.s	.find_cur
	moveq	#0,d3
.advance:
	moveq	#3,d4
.next_try:
	addq.w	#1,d3
	andi.w	#3,d3
	move.w	d3,d0
	add.w	d0,d0
	lea	drv_drives,a0
	move.w	(a0,d0.w),d1
	bpl.s	.found
	dbra	d4,.next_try
	rts
.found:
	move.w	d1,target_drv
.done:
	rts

;====================================================================
; Phase 3: Write / Read / Verify Stress Test + Rwabs Trace
;====================================================================

RunStressTest:
	movem.l	d0-d7/a0-a6,-(a7)

	; Build X:\TESTEX.TMP path
	move.w	target_drv,d0
	addi.b	#'A',d0
	move.b	d0,TempPath

	lea	StrTestHdr,a0
	bsr	LogStr
	lea	TempPath,a0
	bsr	LogStr
	lea	StrTestSize,a0
	bsr	LogStr
	moveq	#0,d0
	move.w	test_chunks,d0
	lsl.l	#5,d0			; * 32 KB
	bsr	LogDec32
	lea	StrKB,a0
	bsr	LogStr
	bsr	LogCRLF

	; Reset trace buffers and install hdv_rw tracer
	bsr	ResetTrace
	move.w	target_drv,tr_target_dev
	pea	SuInstallTrace(pc)
	move.w	#38,-(a7)
	trap	#14
	addq.l	#6,a7

	; --- WRITE PASS ---
	lea	MsgWriting,a0
	bsr	PrintMsg

	clr.w	-(a7)			; attr 0
	pea	TempPath
	move.w	#$3C,-(a7)		; Fcreate
	trap	#1
	addq.l	#8,a7
	tst.l	d0
	bpl.s	.fcreate_ok

	move.l	d0,d7
	lea	StrFcreateErr,a0
	bsr	LogStr
	move.l	d7,d0
	bsr	LogDec32Signed
	bsr	LogCRLF
	lea	MsgFailNL,a0
	bsr	PrintMsg
	bra	.unhook_and_dump

.fcreate_ok:
	move.w	d0,file_handle
	clr.w	wr_chunks_ok
	clr.l	wr_err_code
	clr.l	wr_bytes_done
	clr.l	blk_seq

	bsr	ReadHz200
	move.l	d0,test_t0

	move.w	test_chunks,d6
.wr_loop:
	move.l	blk_seq,d0
	bsr	FillTestPattern
	addi.l	#IO_BUF_SECTORS,blk_seq

	pea	io_buf
	move.l	#IO_BUF_SIZE,-(a7)
	move.w	file_handle,-(a7)
	move.w	#$40,-(a7)		; Fwrite
	trap	#1
	lea	12(a7),a7

	cmpi.l	#IO_BUF_SIZE,d0
	bne.s	.wr_err
	add.l	d0,wr_bytes_done
	addq.w	#1,wr_chunks_ok

	moveq	#'.',d0
	bsr	ConOut

	subq.w	#1,d6
	bne.s	.wr_loop
	bra.s	.wr_close

.wr_err:
	move.l	d0,wr_err_code
	tst.l	d0
	bmi.s	.wr_close
	add.l	d0,wr_bytes_done

.wr_close:
	bsr	ReadHz200
	sub.l	test_t0,d0
	move.l	d0,wr_ticks

	move.w	file_handle,-(a7)
	move.w	#$3E,-(a7)		; Fclose
	trap	#1
	addq.l	#4,a7
	move.l	d0,wr_close_err

	lea	MsgCRLF,a0
	bsr	PrintMsg

	; Log write summary
	lea	StrWrDone,a0
	bsr	LogStr
	move.l	wr_bytes_done,d0
	bsr	LogDec32
	lea	StrErrColon,a0
	bsr	LogStr
	move.l	wr_err_code,d0
	bsr	LogDec32Signed
	lea	StrCloseErr,a0
	bsr	LogStr
	move.l	wr_close_err,d0
	bsr	LogDec32Signed
	lea	StrTimeMs,a0
	bsr	LogStr
	move.l	wr_ticks,d0
	bsr	TicksToMs
	bsr	LogDec32
	lea	StrMs,a0
	bsr	LogStr
	bsr	LogCRLF

	; --- READ & VERIFY PASS ---
	tst.w	wr_chunks_ok
	beq	.delete_temp

	lea	MsgReading,a0
	bsr	PrintMsg

	clr.w	-(a7)			; mode 0 (read-only)
	pea	TempPath
	move.w	#$3D,-(a7)		; Fopen
	trap	#1
	addq.l	#8,a7
	tst.l	d0
	bpl.s	.fopen_ok

	move.l	d0,d7
	lea	StrFopenErr,a0
	bsr	LogStr
	move.l	d7,d0
	bsr	LogDec32Signed
	bsr	LogCRLF
	lea	MsgFailNL,a0
	bsr	PrintMsg
	bra	.delete_temp

.fopen_ok:
	move.w	d0,file_handle
	clr.l	rd_bytes_done
	clr.l	rd_err_code
	clr.l	verify_errs
	move.l	#-1,first_bad_off
	clr.l	blk_seq

	bsr	ReadHz200
	move.l	d0,test_t0

	move.w	wr_chunks_ok,d6
.rd_loop:
	pea	io_buf
	move.l	#IO_BUF_SIZE,-(a7)
	move.w	file_handle,-(a7)
	move.w	#$3F,-(a7)		; Fread
	trap	#1
	lea	12(a7),a7

	cmpi.l	#IO_BUF_SIZE,d0
	bne.s	.rd_err
	add.l	d0,rd_bytes_done

	move.l	blk_seq,d0
	bsr	VerifyTestPattern
	addi.l	#IO_BUF_SECTORS,blk_seq

	moveq	#'.',d0
	bsr	ConOut

	subq.w	#1,d6
	bne.s	.rd_loop
	bra.s	.rd_close

.rd_err:
	move.l	d0,rd_err_code
	tst.l	d0
	bmi.s	.rd_close
	add.l	d0,rd_bytes_done

.rd_close:
	bsr	ReadHz200
	sub.l	test_t0,d0
	move.l	d0,rd_ticks

	move.w	file_handle,-(a7)
	move.w	#$3E,-(a7)		; Fclose
	trap	#1
	addq.l	#4,a7

	lea	MsgCRLF,a0
	bsr	PrintMsg

	lea	StrRdDone,a0
	bsr	LogStr
	move.l	rd_bytes_done,d0
	bsr	LogDec32
	lea	StrErrColon,a0
	bsr	LogStr
	move.l	rd_err_code,d0
	bsr	LogDec32Signed
	lea	StrVerifyErrs,a0
	bsr	LogStr
	move.l	verify_errs,d0
	bsr	LogDec32
	lea	StrTimeMs,a0
	bsr	LogStr
	move.l	rd_ticks,d0
	bsr	TicksToMs
	bsr	LogDec32
	lea	StrMs,a0
	bsr	LogStr
	bsr	LogCRLF

	tst.l	verify_errs
	beq.s	.delete_temp
	lea	StrFirstBad,a0
	bsr	LogStr
	move.l	first_bad_off,d0
	bsr	LogDec32
	lea	StrExpGot,a0
	bsr	LogStr
	move.l	bad_expected,d0
	bsr	LogHex32
	lea	StrSlash,a0
	bsr	LogStr
	move.l	bad_actual,d0
	bsr	LogHex32
	bsr	LogCRLF

.delete_temp:
	pea	TempPath
	move.w	#$41,-(a7)		; Fdelete
	trap	#1
	addq.l	#6,a7
	move.l	d0,d7
	lea	StrDelTmp,a0
	bsr	LogStr
	move.l	d7,d0
	bsr	LogDec32Signed
	bsr	LogCRLF

.unhook_and_dump:
	pea	SuRemoveTrace(pc)
	move.w	#38,-(a7)
	trap	#14
	addq.l	#6,a7

	bsr	DumpTraceReport
	bsr	PrintTestScreenResult

	movem.l	(a7)+,d0-d7/a0-a6
	rts

PrintTestScreenResult:
	lea	MsgWrResult,a0
	bsr	PrintMsg
	move.l	wr_bytes_done,d0
	lsr.l	#8,d0
	lsr.l	#2,d0
	bsr	PrintDec32
	lea	MsgKBPlain,a0
	bsr	PrintMsg
	move.l	wr_err_code,d0
	bsr	PrintDec32Signed
	lea	MsgCRLF,a0
	bsr	PrintMsg

	lea	MsgRdResult,a0
	bsr	PrintMsg
	move.l	rd_bytes_done,d0
	lsr.l	#8,d0
	lsr.l	#2,d0
	bsr	PrintDec32
	lea	MsgVErrs,a0
	bsr	PrintMsg
	move.l	verify_errs,d0
	bsr	PrintDec32
	lea	MsgCRLF,a0
	bsr	PrintMsg

	lea	MsgRwSummary,a0
	bsr	PrintMsg
	move.l	tr_total_calls,d0
	bsr	PrintDec32
	lea	MsgRwErrs,a0
	bsr	PrintMsg
	move.l	tr_err_total,d0
	bsr	PrintDec32
	lea	MsgCRLF,a0
	bsr	PrintMsg
	rts

;----------------------------------------
; Pattern Fill & Verify (32 KB = 64 blocks of 512 bytes)
; Input: d0.l = starting 512-byte block index
;----------------------------------------
FillTestPattern:
	movem.l	d0-d4/a0,-(a7)
	lea	io_buf,a0
	move.l	d0,d1			; d1 = block index
	moveq	#IO_BUF_SECTORS-1,d2
.sec_lp:
	move.l	d1,d3
	not.l	d3
	move.l	d1,(a0)+		; +0: blk
	move.l	d3,(a0)+		; +4: ~blk
	move.l	d1,d4
	eor.l	#$A55A5AA5,d4
	moveq	#(504/4)-1,d0
.w_lp:
	move.l	d4,(a0)+
	addi.l	#$01010101,d4
	dbra	d0,.w_lp

	addq.l	#1,d1
	dbra	d2,.sec_lp
	movem.l	(a7)+,d0-d4/a0
	rts

VerifyTestPattern:
	movem.l	d0-d6/a0,-(a7)
	lea	io_buf,a0
	move.l	d0,d1			; expected block index
	moveq	#0,d5			; byte offset within chunk
	moveq	#IO_BUF_SECTORS-1,d2
.vsec_lp:
	move.l	d1,d3
	not.l	d3

	move.l	(a0)+,d6
	cmp.l	d1,d6
	beq.s	.hdr1_ok
	move.l	d1,d0
	move.l	d6,d4
	bsr.s	.record_bad
.hdr1_ok:
	addq.l	#4,d5
	move.l	(a0)+,d6
	cmp.l	d3,d6
	beq.s	.hdr2_ok
	move.l	d3,d0
	move.l	d6,d4
	bsr.s	.record_bad
.hdr2_ok:
	addq.l	#4,d5
	move.l	d1,d4
	eor.l	#$A55A5AA5,d4
	moveq	#(504/4)-1,d0
.vw_lp:
	move.l	(a0)+,d6
	cmp.l	d4,d6
	beq.s	.w_ok
	move.l	d0,-(a7)
	move.l	d4,d0
	move.l	d6,d4
	bsr.s	.record_bad
	move.l	d0,d4
	move.l	(a7)+,d0
.w_ok:
	addq.l	#4,d5
	addi.l	#$01010101,d4
	dbra	d0,.vw_lp

	addq.l	#1,d1
	dbra	d2,.vsec_lp
	movem.l	(a7)+,d0-d6/a0
	rts

; d0=expected, d4=actual, d1=block_idx, d5=offset_in_chunk
.record_bad:
	addq.l	#1,verify_errs
	tst.l	first_bad_off
	bpl.s	.already_bad
	move.l	blk_seq,d6
	lsl.l	#8,d6
	add.l	d6,d6			; * 512 = chunk start byte offset
	add.l	d5,d6
	move.l	d6,first_bad_off
	move.l	d0,bad_expected
	move.l	d4,bad_actual
.already_bad:
	rts

;====================================================================
; Transparent hdv_rw ($476.w) Tracer (Supervisor Mode)
;====================================================================

ResetTrace:
	clr.l	tr_total_calls
	clr.l	tr_read_calls
	clr.l	tr_write_calls
	clr.l	tr_err_total
	clr.w	tr_max_ms
	clr.w	tr_max_cnt
	clr.w	tr_first_cnt
	clr.w	tr_err_saved
	clr.w	tr_ring_idx
	clr.w	tr_ring_cnt
	rts

SuInstallTrace:
	move.l	$476.w,tr_old_hdv_rw
	move.l	#TraceHdvRw,$476.w
	rts

SuRemoveTrace:
	move.l	tr_old_hdv_rw,d0
	beq.s	.not_inst
	move.l	d0,$476.w
	clr.l	tr_old_hdv_rw
.not_inst:
	rts

; Transparent wrapper on $476.w:
; Stack on entry: [TOS_ret] [rwflag.w] [buf.l] [count.w] [recno.w] [dev.w] [lrecno.l]
TraceHdvRw:
	move.l	a0,tr_tmp_a0
	move.w	d0,tr_tmp_d0
	move.w	14(a7),d0
	cmp.w	tr_target_dev,d0
	beq.s	.trace_it

	; Not our target drive -> restore and tail-chain cleanly
	move.w	tr_tmp_d0,d0
	movea.l	tr_tmp_a0,a0
	move.l	tr_old_hdv_rw,-(a7)
	rts

.trace_it:
	; Capture call parameters before forwarding
	move.w	4(a7),tr_cur_rwflag
	move.w	10(a7),tr_cur_count
	moveq	#0,d0
	move.w	12(a7),d0
	cmpi.w	#-1,d0
	bne.s	.got_recno
	move.l	16(a7),d0
.got_recno:
	move.l	d0,tr_cur_recno
	move.l	$4BA.w,tr_cur_t0

	; Swap return address so old_hdv_rw returns to .after_rw with exact args
	move.l	(a7),tr_ret_pc
	lea	.after_rw(pc),a0
	move.l	a0,(a7)

	move.w	tr_tmp_d0,d0
	movea.l	tr_tmp_a0,a0
	move.l	tr_old_hdv_rw,-(a7)
	rts

.after_rw:
	; Stack is now [rwflag.w] ... ; d0.l = Rwabs return code
	move.l	d0,tr_cur_ret
	movem.l	d1-d3/a0,-(a7)

	move.l	$4BA.w,d1
	sub.l	tr_cur_t0,d1
	mulu.w	#5,d1			; ticks * 5 = ms
	cmpi.l	#65535,d1
	bls.s	.ms_ok
	move.l	#65535,d1
.ms_ok:
	addq.l	#1,tr_total_calls
	btst.b	#0,tr_cur_rwflag+1
	bne.s	.is_wr
	addq.l	#1,tr_read_calls
	bra.s	.stat_cnt
.is_wr:
	addq.l	#1,tr_write_calls
.stat_cnt:
	move.w	tr_cur_count,d2
	cmp.w	tr_max_cnt,d2
	bls.s	.stat_ms
	move.w	d2,tr_max_cnt
.stat_ms:
	cmp.w	tr_max_ms,d1
	bls.s	.chk_err
	move.w	d1,tr_max_ms
.chk_err:
	tst.l	tr_cur_ret
	bpl.s	.save_first
	addq.l	#1,tr_err_total
	move.w	tr_err_saved,d2
	cmpi.w	#MAX_ERR_TRACE,d2
	bhs.s	.save_first
	addq.w	#1,tr_err_saved
	lsl.w	#4,d2
	lea	tr_errs_buf,a0
	adda.w	d2,a0
	bsr.s	.fill_entry

.save_first:
	move.w	tr_first_cnt,d2
	cmpi.w	#MAX_FIRST_TRACE,d2
	bhs.s	.save_ring
	addq.w	#1,tr_first_cnt
	lsl.w	#4,d2
	lea	tr_first_buf,a0
	adda.w	d2,a0
	bsr.s	.fill_entry

.save_ring:
	move.w	tr_ring_idx,d2
	move.w	d2,d3
	addq.w	#1,d3
	andi.w	#(MAX_RING_TRACE-1),d3
	move.w	d3,tr_ring_idx
	cmpi.w	#MAX_RING_TRACE,tr_ring_cnt
	bhs.s	.ring_full
	addq.w	#1,tr_ring_cnt
.ring_full:
	lsl.w	#4,d2
	lea	tr_ring_buf,a0
	adda.w	d2,a0
	bsr.s	.fill_entry

	movem.l	(a7)+,d1-d3/a0
	move.l	tr_cur_ret,d0
	move.l	tr_ret_pc,-(a7)
	rts

; d1.w = ms, a0 -> 16-byte slot
.fill_entry:
	move.w	tr_total_calls+2,(a0)+	; seq (low 16 bits)
	move.w	tr_cur_rwflag,(a0)+
	move.w	tr_cur_count,(a0)+
	move.w	d1,(a0)+
	move.l	tr_cur_recno,(a0)+
	move.l	tr_cur_ret,(a0)+
	rts

;----------------------------------------
; Format Trace Summary & Tables into log_buf
;----------------------------------------
DumpTraceReport:
	lea	StrTrSummary,a0
	bsr	LogStr
	move.l	tr_total_calls,d0
	bsr	LogDec32
	lea	StrTrReads,a0
	bsr	LogStr
	move.l	tr_read_calls,d0
	bsr	LogDec32
	lea	StrTrWrites,a0
	bsr	LogStr
	move.l	tr_write_calls,d0
	bsr	LogDec32
	lea	StrTrErrs,a0
	bsr	LogStr
	move.l	tr_err_total,d0
	bsr	LogDec32
	lea	StrTrMaxCnt,a0
	bsr	LogStr
	moveq	#0,d0
	move.w	tr_max_cnt,d0
	bsr	LogDec32
	lea	StrTrMaxMs,a0
	bsr	LogStr
	moveq	#0,d0
	move.w	tr_max_ms,d0
	bsr	LogDec32
	bsr	LogCRLF

	; Pinned error entries
	tst.w	tr_err_saved
	beq.s	.dump_first
	lea	StrTrErrHdr,a0
	bsr	LogStr
	lea	tr_errs_buf,a3
	move.w	tr_err_saved,d4
.err_lp:
	move.l	a3,a0
	bsr	LogTraceEntry
	lea	TRACE_ENTRY_SIZE(a3),a3
	subq.w	#1,d4
	bne.s	.err_lp

.dump_first:
	tst.w	tr_first_cnt
	beq.s	.dump_ring
	lea	StrTrFirstHdr,a0
	bsr	LogStr
	lea	tr_first_buf,a3
	move.w	tr_first_cnt,d4
.fst_lp:
	move.l	a3,a0
	bsr	LogTraceEntry
	lea	TRACE_ENTRY_SIZE(a3),a3
	subq.w	#1,d4
	bne.s	.fst_lp

.dump_ring:
	move.w	tr_ring_cnt,d4
	beq.s	.tr_done
	lea	StrTrRingHdr,a0
	bsr	LogStr
	moveq	#0,d5
	cmpi.w	#MAX_RING_TRACE,d4
	blo.s	.ring_lp
	move.w	tr_ring_idx,d5		; oldest entry when wrapped
.ring_lp:
	move.w	d5,d0
	lsl.w	#4,d0
	lea	tr_ring_buf,a0
	adda.w	d0,a0
	bsr	LogTraceEntry
	addq.w	#1,d5
	andi.w	#(MAX_RING_TRACE-1),d5
	subq.w	#1,d4
	bne.s	.ring_lp

.tr_done:
	rts

; a0 -> 16-byte trace entry
LogTraceEntry:
	movem.l	d0/a3,-(a7)
	move.l	a0,a3
	lea	StrTrSeq,a0
	bsr	LogStr
	moveq	#0,d0
	move.w	0(a3),d0		; seq
	bsr	LogDec32
	lea	StrTrRW,a0
	bsr	LogStr
	moveq	#0,d0
	move.w	2(a3),d0		; rwflag
	bsr	LogHex16
	lea	StrTrCnt,a0
	bsr	LogStr
	moveq	#0,d0
	move.w	4(a3),d0		; count
	bsr	LogDec32
	lea	StrTrRec,a0
	bsr	LogStr
	move.l	8(a3),d0		; recno
	bsr	LogDec32
	lea	StrTrMs,a0
	bsr	LogStr
	moveq	#0,d0
	move.w	6(a3),d0		; ms
	bsr	LogDec32
	lea	StrTrRet,a0
	bsr	LogStr
	move.l	12(a3),d0		; ret
	bsr	LogDec32Signed
	bsr	LogCRLF
	movem.l	(a7)+,d0/a3
	rts

;====================================================================
; Phase 4: Save Report Menu (Floppy A:\ vs SD Disk X:\)
;====================================================================

SaveReportMenu:
	; Prepare SD disk path letter if mounted
	tst.w	target_drv
	bmi.s	.menu_loop
	move.w	target_drv,d0
	addi.b	#'A',d0
	move.b	d0,DiskReportPath

.menu_loop:
	lea	MsgSaveHdr,a0
	bsr	PrintMsg
	lea	MsgSaveFloppy,a0
	bsr	PrintMsg
	tst.w	target_drv
	bmi.s	.no_disk_opt
	lea	MsgSaveDisk1,a0
	bsr	PrintMsg
	move.w	target_drv,d0
	addi.b	#'A',d0
	bsr	ConOut
	lea	MsgSaveDisk2,a0
	bsr	PrintMsg
.no_disk_opt:
	lea	MsgSaveQuit,a0
	bsr	PrintMsg

.wait_save:
	bsr	WaitKey
	bsr	ToUpper
	cmpi.b	#'Q',d0
	beq.s	.quit_save
	cmpi.b	#'F',d0
	beq.s	.save_floppy
	cmpi.b	#'D',d0
	bne.s	.wait_save
	tst.w	target_drv
	bmi.s	.wait_save

	lea	DiskReportPath,a0
	bsr.s	WriteReportFile
	bra.s	.menu_loop

.save_floppy:
	lea	FloppyReportPath,a0
	bsr.s	WriteReportFile
	bra.s	.menu_loop

.quit_save:
	rts

; Input: a0 -> null-terminated path
WriteReportFile:
	movem.l	d0-d7/a0-a3,-(a7)
	move.l	a0,a3

	lea	MsgSavingTo,a0
	bsr	PrintMsg
	move.l	a3,a0
	bsr	PrintMsg
	lea	MsgDots,a0
	bsr	PrintMsg

	clr.w	-(a7)
	move.l	a3,-(a7)
	move.w	#$3C,-(a7)		; Fcreate
	trap	#1
	addq.l	#8,a7
	tst.l	d0
	bmi.s	.save_err
	move.w	d0,d6			; file handle

	move.l	log_ptr,d7
	subi.l	#log_buf,d7		; bytes to write
	pea	log_buf
	move.l	d7,-(a7)
	move.w	d6,-(a7)
	move.w	#$40,-(a7)		; Fwrite
	trap	#1
	lea	12(a7),a7
	move.l	d0,d5

	move.w	d6,-(a7)
	move.w	#$3E,-(a7)		; Fclose
	trap	#1
	addq.l	#4,a7

	tst.l	d5
	bmi.s	.save_err_d5
	cmp.l	d7,d5
	bne.s	.save_short

	lea	MsgSavedOK,a0
	bsr	PrintMsg
	move.l	d5,d0
	bsr	PrintDec32
	lea	MsgBytesNL,a0
	bsr	PrintMsg
	movem.l	(a7)+,d0-d7/a0-a3
	rts

.save_err_d5:
	move.l	d5,d0
.save_err:
	move.l	d0,d5
	lea	MsgSaveErr,a0
	bsr	PrintMsg
	move.l	d5,d0
	bsr	PrintDec32Signed
	lea	MsgCRLF,a0
	bsr	PrintMsg
	movem.l	(a7)+,d0-d7/a0-a3
	rts

.save_short:
	lea	MsgSaveShort,a0
	bsr	PrintMsg
	movem.l	(a7)+,d0-d7/a0-a3
	rts

;====================================================================
; Timing, Little-Endian & Logging Helpers
;====================================================================

ReadHz200:
	pea	SuReadHz200(pc)
	move.w	#38,-(a7)
	trap	#14
	addq.l	#6,a7
	rts

SuReadHz200:
	move.l	$4BA.w,d0
	rts

; Convert 200Hz ticks in d0.l -> ms (d0.l * 5)
TicksToMs:
	move.l	d1,-(a7)
	move.l	d0,d1
	lsl.l	#2,d0
	add.l	d1,d0
	move.l	(a7)+,d1
	rts

ReadLE16:
	moveq	#0,d0
	move.b	1(a0),d0
	lsl.w	#8,d0
	move.b	0(a0),d0
	rts

ReadLE32:
	moveq	#0,d0
	move.b	3(a0),d0
	lsl.w	#8,d0
	move.b	2(a0),d0
	swap	d0
	move.b	1(a0),d0
	lsl.w	#8,d0
	move.b	0(a0),d0
	rts

InitLog:
	move.l	#log_buf,log_ptr
	clr.b	log_buf
	rts

LogChar:
	move.l	a0,-(a7)
	movea.l	log_ptr,a0
	cmpa.l	#(log_buf+LOG_BUF_SIZE-1),a0
	bhs.s	.full
	move.b	d0,(a0)+
	clr.b	(a0)
	move.l	a0,log_ptr
.full:
	move.l	(a7)+,a0
	rts

LogStr:
	movem.l	d0/a0-a1,-(a7)
	move.l	a0,a1
.lp:
	move.b	(a1)+,d0
	beq.s	.done
	bsr.s	LogChar
	bra.s	.lp
.done:
	movem.l	(a7)+,d0/a0-a1
	rts

LogCRLF:
	move.l	d0,-(a7)
	moveq	#$0D,d0
	bsr.s	LogChar
	moveq	#$0A,d0
	bsr.s	LogChar
	move.l	(a7)+,d0
	rts

LogHex8:
	movem.l	d0-d1,-(a7)
	move.b	d0,d1
	lsr.b	#4,d0
	bsr.s	.nib
	move.b	d1,d0
	bsr.s	.nib
	movem.l	(a7)+,d0-d1
	rts
.nib:
	andi.b	#$0F,d0
	cmpi.b	#10,d0
	blo.s	.dig
	addq.b	#7,d0
.dig:
	addi.b	#'0',d0
	bra.s	LogChar

LogHex16:
	move.l	d0,-(a7)
	lsr.w	#8,d0
	bsr.s	LogHex8
	move.l	(a7),d0
	bsr.s	LogHex8
	move.l	(a7)+,d0
	rts

LogHex32:
	move.l	d0,-(a7)
	swap	d0
	bsr.s	LogHex16
	move.l	(a7),d0
	bsr.s	LogHex16
	move.l	(a7)+,d0
	rts

LogDec32Signed:
	move.l	d0,-(a7)
	tst.l	d0
	bpl.s	.pos
	moveq	#'-',d0
	bsr	LogChar
	move.l	(a7),d0
	neg.l	d0
.pos:
	bsr.s	LogDec32
	move.l	(a7)+,d0
	rts

LogDec32:
	movem.l	d0-d4/a0-a1,-(a7)
	lea	num_str+11,a1
	clr.b	-(a1)
	tst.l	d0
	bne.s	.div_lp
	move.b	#'0',-(a1)
	bra.s	.out
.div_lp:
	tst.l	d0
	beq.s	.out
	move.l	d0,d1
	clr.w	d1
	swap	d1
	divu.w	#10,d1
	move.w	d1,d2
	move.w	d0,d1
	divu.w	#10,d1
	move.w	d2,d0
	swap	d0
	move.w	d1,d0
	swap	d1
	addi.b	#'0',d1
	move.b	d1,-(a1)
	bra.s	.div_lp
.out:
	move.l	a1,a0
	bsr	LogStr
	movem.l	(a7)+,d0-d4/a0-a1
	rts

LogDrvBitsLetters:
	movem.l	d0-d2,-(a7)
	move.l	d0,d2
	moveq	#0,d1
.lp:
	btst.l	d1,d2
	beq.s	.nxt
	move.b	d1,d0
	addi.b	#'A',d0
	bsr	LogChar
.nxt:
	addq.w	#1,d1
	cmpi.w	#26,d1
	blo.s	.lp
	movem.l	(a7)+,d0-d2
	rts

;====================================================================
; Console Output / Input Helpers
;====================================================================

PrintMsg:
	movem.l	d0-d7/a0-a6,-(a7)
	move.l	a0,-(a7)
	move.w	#$09,-(a7)		; Cconws
	trap	#1
	addq.l	#6,a7
	movem.l	(a7)+,d0-d7/a0-a6
	rts

ConOut:
	movem.l	d0-d7/a0-a6,-(a7)
	andi.w	#$00FF,d0
	move.w	d0,-(a7)
	move.w	#$02,-(a7)		; Cconout
	trap	#1
	addq.l	#4,a7
	movem.l	(a7)+,d0-d7/a0-a6
	rts

WaitKey:
	movem.l	d1-d7/a0-a6,-(a7)
	move.w	#$07,-(a7)		; Crawcin
	trap	#1
	addq.l	#2,a7
	movem.l	(a7)+,d1-d7/a0-a6
	rts

ToUpper:
	cmpi.b	#'a',d0
	blo.s	.done
	cmpi.b	#'z',d0
	bhi.s	.done
	subi.b	#$20,d0
.done:
	rts

PrintHex8:
	movem.l	d0-d1,-(a7)
	move.b	d0,d1
	lsr.b	#4,d0
	bsr.s	.nib
	move.b	d1,d0
	bsr.s	.nib
	movem.l	(a7)+,d0-d1
	rts
.nib:
	andi.b	#$0F,d0
	cmpi.b	#10,d0
	blo.s	.dig
	addq.b	#7,d0
.dig:
	addi.b	#'0',d0
	bra.s	ConOut

PrintHex16:
	move.l	d0,-(a7)
	lsr.w	#8,d0
	bsr.s	PrintHex8
	move.l	(a7),d0
	bsr.s	PrintHex8
	move.l	(a7)+,d0
	rts

PrintDec32Signed:
	move.l	d0,-(a7)
	tst.l	d0
	bpl.s	.pos
	moveq	#'-',d0
	bsr	ConOut
	move.l	(a7),d0
	neg.l	d0
.pos:
	bsr.s	PrintDec32
	move.l	(a7)+,d0
	rts

PrintDec32:
	movem.l	d0-d4/a0-a1,-(a7)
	lea	num_str+11,a1
	clr.b	-(a1)
	tst.l	d0
	bne.s	.div_lp
	move.b	#'0',-(a1)
	bra.s	.out
.div_lp:
	tst.l	d0
	beq.s	.out
	move.l	d0,d1
	clr.w	d1
	swap	d1
	divu.w	#10,d1
	move.w	d1,d2
	move.w	d0,d1
	divu.w	#10,d1
	move.w	d2,d0
	swap	d0
	move.w	d1,d0
	swap	d1
	addi.b	#'0',d1
	move.b	d1,-(a1)
	bra.s	.div_lp
.out:
	move.l	a1,a0
	bsr	PrintMsg
	movem.l	(a7)+,d0-d4/a0-a1
	rts

;====================================================================

	section	data
	even

; Screen strings (<= 40 columns)
MsgBanner:
	dc.b	$1B,"E",$1B,"p"
	dc.b	" SDEXTJOY Debug & Copy Test v1.0 "
	dc.b	$1B,"q",$0D,$0A,$0D,$0A,0

MsgSysOS:	dc.b	"OS: ",0
MsgSpaceRAM:	dc.b	"  RAM: ",0
MsgKB:		dc.b	" KB",$0D,$0A,0
MsgNoDriver:	dc.b	"Driver: NOT INSTALLED",$0D,$0A,0
MsgDriverOK:	dc.b	"Driver v",0
MsgCardType:	dc.b	"  SDtype=",0
MsgCapMB:	dc.b	"  Cap=",0
MsgMBNL:	dc.b	" MB",$0D,$0A,0
MsgLastBPB:	dc.b	"BPB recsiz=",0
MsgTotLog:	dc.b	" tot_log=",0
MsgWarnLogSec:	dc.b	"WARN: tot_log>32760 (TOS 1.x risk!)",$0D,$0A,0
MsgWarnClsizb:	dc.b	"WARN: clsizb>=32768 (TOS 1.x risk!)",$0D,$0A,0
MsgNoSDMounted:	dc.b	"No hard/SD drives mounted (skip test).",$0D,$0A,0

MsgTargetDrv:	dc.b	$0D,$0A,"Test drive: ",0
MsgColonNL:	dc.b	":",$0D,$0A,0
MsgTestMenu:
	dc.b	"[1] 256 KB write/read test",$0D,$0A
	dc.b	"[2] 1 MB   write/read test",$0D,$0A
	dc.b	"[3] 2 MB   write/read test",$0D,$0A
	dc.b	"[4] 4 MB   write/read test",$0D,$0A
	dc.b	"[5] 20 MB  write/read test",$0D,$0A
	dc.b	"[S] Skip write test (diag only)",$0D,$0A,0
MsgNextDrvOpt:	dc.b	"[N] Select next drive",$0D,$0A,0
MsgPrompt:	dc.b	"> ",0

MsgWriting:	dc.b	$0D,$0A,"Writing ",0
MsgReading:	dc.b	"Reading ",0
MsgFailNL:	dc.b	"FAILED!",$0D,$0A,0
MsgWrResult:	dc.b	"Write: ",0
MsgRdResult:	dc.b	"Read:  ",0
MsgKBPlain:	dc.b	" KB  err=",0
MsgVErrs:	dc.b	" KB  verify_err=",0
MsgRwSummary:	dc.b	"Rwabs calls=",0
MsgRwErrs:	dc.b	"  errors=",0

MsgSaveHdr:	dc.b	$0D,$0A,"Save debug report:",$0D,$0A,0
MsgSaveFloppy:	dc.b	"[F] Floppy (A:\TESTEX.TXT)",$0D,$0A,0
MsgSaveDisk1:	dc.b	"[D] Disk (",0
MsgSaveDisk2:	dc.b	":\TESTEX.TXT)",$0D,$0A,0
MsgSaveQuit:	dc.b	"[Q] Quit",$0D,$0A,"> ",0
MsgSavingTo:	dc.b	$0D,$0A,"Saving ",0
MsgDots:	dc.b	"... ",0
MsgSavedOK:	dc.b	"OK (",0
MsgBytesNL:	dc.b	" bytes)",$0D,$0A,0
MsgSaveErr:	dc.b	"ERROR d0=",0
MsgSaveShort:	dc.b	"ERROR short write",$0D,$0A,0
MsgCRLF:	dc.b	$0D,$0A,0

; Log file strings
StrLogHdr:	dc.b	"=== SDEXTJOY Debug Report (TESTEX v1.0) ===",$0D,$0A,0
StrOS:		dc.b	"OS: ",0
StrAtariTOS:	dc.b	"Atari TOS $",0
StrEmuTOS:	dc.b	"EmuTOS $",0
StrRAM:		dc.b	"  phystop=$",0
StrOpenParen:	dc.b	" (",0
StrKBClose:	dc.b	" KB)",0
StrMBClose:	dc.b	" MB)",0
StrDrvBits:	dc.b	"_drvbits=$",0
StrSpace:	dc.b	" ",0
StrCurDrv:	dc.b	"  cur_drv=",0

StrBCB0:	dc.b	"_bufl[0] (FAT/DIR): ",0
StrBCB1:	dc.b	"_bufl[1] (DATA):    ",0
StrNull:	dc.b	"NULL",0
StrBCBEntry:	dc.b	"  BCB#",0
StrBCBDrv:	dc.b	" drv=",0
StrBCBRec:	dc.b	" rec=",0
StrBCBBuf:	dc.b	" bufr=$",0
StrBCBDelta:	dc.b	" delta=",0

StrDrvHdr:	dc.b	"--- SDEXTJOY Driver ---",$0D,$0A,0
StrNotInst:	dc.b	"NOT INSTALLED",0
StrVer:		dc.b	"API ver=$",0
StrSDType:	dc.b	" sd_type=",0
StrSDErr:	dc.b	" sd_err=",0
StrLastR1:	dc.b	" last_r1=$",0
StrCap:		dc.b	"Capacity: ",0
StrSecMB:	dc.b	" sectors (",0
StrMBParen:	dc.b	" MB)",0
StrSlot:	dc.b	"  Slot ",0
StrSlotDrv:	dc.b	": drv=",0
StrDashDash:	dc.b	"--",0
StrSlotGood:	dc.b	" good=",0
StrSlotStart:	dc.b	" start_lba=",0

StrMBRFail:	dc.b	"MBR read failed",0
StrMBRSig:	dc.b	"--- MBR Sector 0 sig=$",0
StrMBRP:	dc.b	"  MBR P",0
StrMBRBoot:	dc.b	": boot=$",0
StrMBRType:	dc.b	" type=$",0
StrMBRStart:	dc.b	" start=",0
StrMBRLen:	dc.b	" len=",0

StrPartHdr:	dc.b	"--- Partition ",0
StrOpenSlot:	dc.b	" (slot ",0
StrCloseParen:	dc.b	") ---",0
StrBootReadErr:	dc.b	"  Boot sector read error",0
StrBootBPB:	dc.b	"  Boot: bps=",0
StrSPC:		dc.b	" spc=",0
StrResvd:	dc.b	" resvd=",0
StrFATs:	dc.b	" fats=",0
StrRootEnt:	dc.b	" rootEnt=",0
StrBootBPB2:	dc.b	"  Boot: spf=",0
StrTotSec:	dc.b	" totSec=",0
StrSig:		dc.b	" sig=$",0

StrGetbpbNull:	dc.b	"  Getbpb() returned NULL",0
StrTOSBPB:	dc.b	"  TOS BPB: recsiz=",0
StrBPBCls:	dc.b	" clsiz=",0
StrBPBClsb:	dc.b	" clsizb=",0
StrBPBRdl:	dc.b	" rdlen=",0
StrBPBFsiz:	dc.b	" fsiz=",0
StrTOSBPB2:	dc.b	"  TOS BPB: fatrec=",0
StrBPBDat:	dc.b	" datrec=",0
StrBPBNumcl:	dc.b	" numcl=",0
StrBPBFlags:	dc.b	" flags=$",0
StrBPBTotLog:	dc.b	" tot_log=",0

StrDfreeErr:	dc.b	"  Dfree() err=",0
StrDfree:	dc.b	"  Dfree: free_clus=",0
StrSlash:	dc.b	"/",0
StrDFSec:	dc.b	" secsiz=",0
StrDFCls:	dc.b	" clsiz=",0

StrTestHdr:	dc.b	"--- Stress Test: ",0
StrTestSize:	dc.b	" size=",0
StrKB:		dc.b	" KB",0
StrFcreateErr:	dc.b	"  Fcreate err=",0
StrFopenErr:	dc.b	"  Fopen err=",0
StrWrDone:	dc.b	"  Write bytes=",0
StrRdDone:	dc.b	"  Read  bytes=",0
StrErrColon:	dc.b	" err=",0
StrCloseErr:	dc.b	" close=",0
StrVerifyErrs:	dc.b	" verify_errs=",0
StrTimeMs:	dc.b	" time=",0
StrMs:		dc.b	"ms",0
StrFirstBad:	dc.b	"  First mismatch off=",0
StrExpGot:	dc.b	" exp/got=$",0
StrDelTmp:	dc.b	"  Fdelete temp ret=",0

StrTrSummary:	dc.b	"--- Rwabs Trace: calls=",0
StrTrReads:	dc.b	" rd=",0
StrTrWrites:	dc.b	" wr=",0
StrTrErrs:	dc.b	" errs=",0
StrTrMaxCnt:	dc.b	" max_cnt=",0
StrTrMaxMs:	dc.b	" max_ms=",0
StrTrErrHdr:	dc.b	"  [Pinned Rwabs Errors]",$0D,$0A,0
StrTrFirstHdr:	dc.b	"  [First Rwabs Calls]",$0D,$0A,0
StrTrRingHdr:	dc.b	"  [Last Rwabs Calls]",$0D,$0A,0
StrTrSeq:	dc.b	"    #",0
StrTrRW:	dc.b	" rw=$",0
StrTrCnt:	dc.b	" cnt=",0
StrTrRec:	dc.b	" rec=",0
StrTrMs:	dc.b	" ms=",0
StrTrRet:	dc.b	" ret=",0

FloppyReportPath:	dc.b	"A:\TESTEX.TXT",0
DiskReportPath:		dc.b	"C:\TESTEX.TXT",0
TempPath:		dc.b	"C:\TESTEX.TMP",0
	even

	section	bss
	even

api_ptr:	ds.l	1
sys_os_ver:	ds.w	1
sys_is_emutos:	ds.b	1
	even
sys_phystop:	ds.l	1
sys_drvbits:	ds.l	1
sys_bufl0:	ds.l	1
sys_bufl1:	ds.l	1

drv_present:	ds.w	1
drv_ver:	ds.w	1
drv_sd_type:	ds.b	1
drv_sd_err:	ds.b	1
drv_last_r1:	ds.b	1
	even
drv_capacity:	ds.l	1
drv_drives:	ds.w	4
drv_first_sec:	ds.l	4
drv_good_part:	ds.b	4
	even

cur_drv:	ds.w	1
target_drv:	ds.w	1
mounted_count:	ds.w	1
last_recsiz:	ds.w	1
last_clsizb:	ds.w	1
last_tot_log:	ds.l	1

bcb_cur_ptr:	ds.l	1
bcb_prev_buf:	ds.l	1
bcb_walk_cnt:	ds.w	1
bcb_snap_next:	ds.l	1
bcb_snap_drv:	ds.w	1
bcb_snap_rec:	ds.w	1
bcb_snap_bufr:	ds.l	1

raw_lba:	ds.l	1
raw_res:	ds.l	1
bpb_cur_ptr:	ds.l	1
bpb_snap:	ds.w	9
dfree_buf:	ds.l	4

test_chunks:	ds.w	1
file_handle:	ds.w	1
wr_chunks_ok:	ds.w	1
wr_err_code:	ds.l	1
wr_close_err:	ds.l	1
wr_bytes_done:	ds.l	1
wr_ticks:	ds.l	1
rd_err_code:	ds.l	1
rd_bytes_done:	ds.l	1
rd_ticks:	ds.l	1
verify_errs:	ds.l	1
first_bad_off:	ds.l	1
bad_expected:	ds.l	1
bad_actual:	ds.l	1
blk_seq:	ds.l	1
test_t0:	ds.l	1

; Rwabs tracer state
tr_old_hdv_rw:	ds.l	1
tr_ret_pc:	ds.l	1
tr_tmp_a0:	ds.l	1
tr_tmp_d0:	ds.w	1
tr_target_dev:	ds.w	1
tr_cur_rwflag:	ds.w	1
tr_cur_count:	ds.w	1
tr_cur_recno:	ds.l	1
tr_cur_t0:	ds.l	1
tr_cur_ret:	ds.l	1

tr_total_calls:	ds.l	1
tr_read_calls:	ds.l	1
tr_write_calls:	ds.l	1
tr_err_total:	ds.l	1
tr_max_ms:	ds.w	1
tr_max_cnt:	ds.w	1
tr_first_cnt:	ds.w	1
tr_err_saved:	ds.w	1
tr_ring_idx:	ds.w	1
tr_ring_cnt:	ds.w	1

tr_first_buf:	ds.b	(MAX_FIRST_TRACE*TRACE_ENTRY_SIZE)
tr_errs_buf:	ds.b	(MAX_ERR_TRACE*TRACE_ENTRY_SIZE)
tr_ring_buf:	ds.b	(MAX_RING_TRACE*TRACE_ENTRY_SIZE)

log_ptr:	ds.l	1
num_str:	ds.b	12
	even
sector_buf:	ds.b	512
log_buf:	ds.b	LOG_BUF_SIZE
io_buf:		ds.b	IO_BUF_SIZE
	even
stack:		ds.l	512
stack_top:
