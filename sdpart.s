;
; SDPART.PRG v2.3 - SD Card Partitioner & FAT16 Formatter for Atari STe
; 40-column layout (ST low resolution).
;
;  [A] Add a partition: enter its size in MB; placed directly after the last
;      existing partition, formatted FAT16, remounted. Others untouched.
;  [E] Create 1-4 equal partitions over the whole card (erases everything).
;  [D] Delete all partitions (wipe the MBR table).
;
; Every MBR / boot sector write is read back and verified. After remount the
; driver's result (partition count or failure stage) is shown.
;

INSTALL_MARKER	equ	$CEDBCEDB
FIRST_SECTOR	equ	128		; first partition starts here
MAX_PART_SECT	equ	4193280		; 65520 clusters x 64 sectors: 2047 MB, the FAT16 limit
MIN_PART_SECT	equ	16384		; 8 MB (keeps the volume FAT16)

	section	text

	move.l	4(a7),a0		; basepage
	lea	stack_top,a7		; own stack, before Mshrink frees the TPA top
	move.l	24(a0),a1
	adda.l	28(a0),a1
	suba.l	a0,a1
	move.l	a1,-(a7)
	move.l	a0,-(a7)
	clr.w	-(a7)
	move.w	#$4A,-(a7)		; Mshrink
	trap	#1
	lea	12(a7),a7

	clr.l	-(a7)
	move.w	#$20,-(a7)		; Super(NULL)
	trap	#1
	addq.l	#6,a7
	move.l	d0,sstack

	move.l	$472.w,a0
	cmpi.l	#INSTALL_MARKER,-10(a0)
	bne	NoDriver
	move.l	-14(a0),a1
	cmpi.l	#INSTALL_MARKER,(a1)
	bne	NoDriver
	move.l	a1,api_ptr

;----------------------------------------
; Main menu
;----------------------------------------
MainMenu:
	lea	MsgHeader,a0
	bsr	PrintMsg

	move.l	api_ptr,a0
	move.l	22(a0),a1		; SD_ReadCapacity
	jsr	(a1)
	move.l	d0,total_sectors
	bne.s	.card_ok
	lea	MsgNoCard,a0
	bsr	PrintMsg
	bra	WaitAndExit
.card_ok:
	lea	MsgCardCap,a0
	bsr	PrintMsg
	move.l	total_sectors,d0
	bsr	PrintMB
	lea	MsgCRLF,a0
	bsr	PrintMsg

	bsr	ReadMBR
	tst.l	d0
	bne	ReadError
	bsr	ParseMBR
	bsr	DisplayPartitions

	lea	MsgMenu,a0
	bsr	PrintMsg
	bsr	WaitKey
	bsr	ToUpper
	cmpi.b	#'Q',d0
	beq	ExitApp
	cmpi.b	#'A',d0
	beq	AddPartition
	cmpi.b	#'E',d0
	beq	CreateEqual
	cmpi.b	#'D',d0
	beq	DeleteAll
	bra	MainMenu

; Print message in a0, wait for a key, back to the menu
MsgAndMenu:
	bsr	PrintMsg
	lea	MsgAnyKey,a0
	bsr	PrintMsg
	bsr	WaitKey
	bra	MainMenu

;----------------------------------------
; [A] Add one partition after the last existing one
;----------------------------------------
AddPartition:
	cmpi.w	#4,part_count
	blo.s	.slot_ok
	lea	MsgTableFull,a0
	bra	MsgAndMenu
.slot_ok:
	bsr	FreeSectors
	cmpi.l	#MIN_PART_SECT,d0
	bhs.s	.space_ok
	lea	MsgNoSpace,a0
	bra	MsgAndMenu
.space_ok:
	cmpi.l	#MAX_PART_SECT,d0
	bls.s	.cap_ok
	move.l	#MAX_PART_SECT,d0
.cap_ok:
	lsr.l	#8,d0
	lsr.l	#3,d0			; sectors -> MB
	move.l	d0,max_mb

	lea	MsgEnterSize,a0
	bsr	PrintMsg
	move.l	max_mb,d0
	bsr	PrintDec32
	lea	MsgEnterSize2,a0
	bsr	PrintMsg
	bsr	ReadDec			; d0 = value, d1 = digits typed
	tst.w	d1
	beq	MainMenu		; nothing typed: cancel
	cmpi.l	#8,d0
	blo.s	.bad
	cmp.l	max_mb,d0
	bhi.s	.bad
	move.l	d0,d2			; d2 = size in MB
	lsl.l	#8,d0
	lsl.l	#3,d0			; MB -> sectors
	move.l	d0,part_size_sectors
	cmpi.l	#510,d2
	bls.s	.confirm
	lea	MsgWarnTOS,a0
	bsr	PrintMsg
	bra.s	.confirm
.bad:
	lea	MsgBadSize,a0
	bra	MsgAndMenu
.confirm:
	lea	MsgConfirmAdd,a0
	bsr	PrintMsg
	bsr	WaitKey
	bsr	ToUpper
	cmpi.b	#'Y',d0
	bne	MainMenu

	lea	MsgWorking,a0
	bsr	PrintMsg
	; NOTE: no SD_Unmount here. It clears sd_type, after which the driver's
	; read/write use byte addressing - wrong for SDHC cards. SD_Mount at the
	; end re-initialises everything itself.

	; Re-read the MBR so the current table is in sector_buf
	bsr	ReadMBR
	tst.l	d0
	bne	ReadError
	tst.w	mbr_valid
	bne.s	.have_mbr
	bsr	ClearSectorBuf		; no MBR yet: start a fresh one
.have_mbr:
	move.w	part_count,d0
	lsl.w	#4,d0
	lea	sector_buf+446,a1
	adda.w	d0,a1			; a1 -> first free entry
	move.l	next_free,d4		; start sector
	bsr	FillMBREntry
	bsr	WriteMBR
	tst.l	d0
	bne	WriteError

	bsr	FormatPartition		; d4 = start, part_size_sectors = length
	tst.l	d0
	bne	WriteError

	bsr	Remount
	lea	MsgDone,a0
	bra	MsgAndMenu

;----------------------------------------
; [E] Create 1..4 equal FAT16 partitions over the whole card
;----------------------------------------
CreateEqual:
	lea	MsgHowMany,a0
	bsr	PrintMsg
	bsr	WaitKey
	cmpi.b	#'1',d0
	blo	MainMenu
	cmpi.b	#'4',d0
	bhi	MainMenu
	subi.b	#'0',d0
	andi.w	#$00FF,d0
	move.w	d0,num_parts_req

	; size = (total - FIRST_SECTOR) / n, even, capped
	move.l	total_sectors,d0
	subi.l	#FIRST_SECTOR,d0
	moveq	#0,d1
	move.w	num_parts_req,d1
	bsr	DivU32
	andi.l	#$FFFFFFFE,d0
	cmpi.l	#MAX_PART_SECT,d0
	bls.s	.size_ok
	move.l	#MAX_PART_SECT,d0
.size_ok:
	cmpi.l	#MIN_PART_SECT,d0
	bhs.s	.size_ok2
	lea	MsgNoSpace,a0
	bra	MsgAndMenu
.size_ok2:
	move.l	d0,part_size_sectors

	cmpi.l	#1044480,d0		; > 510 MB in sectors?
	bls.s	.tos_ok_eq
	lea	MsgWarnTOS,a0
	bsr	PrintMsg
.tos_ok_eq:
	lea	MsgConfirmCreate,a0
	bsr	PrintMsg
	bsr	WaitKey
	bsr	ToUpper
	cmpi.b	#'Y',d0
	bne	MainMenu

	lea	MsgWorking,a0
	bsr	PrintMsg
	; no SD_Unmount here (see AddPartition)

	bsr	ClearSectorBuf
	lea	sector_buf+446,a1
	move.l	#FIRST_SECTOR,d4
	move.w	num_parts_req,d5
	subq.w	#1,d5
.mbr_loop:
	bsr	FillMBREntry
	add.l	part_size_sectors,d4
	lea	16(a1),a1
	dbra	d5,.mbr_loop
	bsr	WriteMBR
	tst.l	d0
	bne	WriteError

	move.l	#FIRST_SECTOR,d4
	move.w	num_parts_req,d5
	subq.w	#1,d5
.fmt_loop:
	bsr	FormatPartition
	tst.l	d0
	bne	WriteError
	add.l	part_size_sectors,d4
	dbra	d5,.fmt_loop

	bsr	Remount
	lea	MsgDone,a0
	bra	MsgAndMenu

;----------------------------------------
; [D] Delete all partitions (empty MBR table)
;----------------------------------------
DeleteAll:
	lea	MsgConfirmDel,a0
	bsr	PrintMsg
	bsr	WaitKey
	bsr	ToUpper
	cmpi.b	#'Y',d0
	bne	MainMenu

	bsr	ClearSectorBuf
	bsr	WriteMBR
	tst.l	d0
	bne	WriteError
	bsr	Unmount			; last driver call: drives disappear; the
					; menu's SD_ReadCapacity re-initialises the card
	lea	MsgDone,a0
	bra	MsgAndMenu

;----------------------------------------
; MBR handling
;----------------------------------------
; ReadMBR: sector 0 -> sector_buf. d0 = 0 ok / -1 error
ReadMBR:
	moveq	#0,d0
	moveq	#1,d1
	lea	sector_buf,a0
	bsr	CallRawRead
	rts

; WriteMBR: set signature, write sector_buf to sector 0, read back, compare.
; d0 = 0 ok / -1 error
WriteMBR:
	lea	MsgWriteMBR,a0
	bsr	PrintMsg
	lea	sector_buf,a0
	move.b	#$55,510(a0)
	move.b	#$AA,511(a0)
	moveq	#0,d0
	bsr	WriteVerify
	rts

; WriteVerify: write sector_buf to sector d0, read it back into verify_buf
; and compare. Prints OK / Verify failed. d0 = 0 ok / -1 error
WriteVerify:
	movem.l	d1-d3/a0-a1,-(a7)
	move.l	d0,d3
	moveq	#1,d1
	lea	sector_buf,a0
	bsr	CallRawWrite
	tst.l	d0
	bne.s	.err
	move.l	d3,d0
	moveq	#1,d1
	lea	verify_buf,a0
	bsr	CallRawRead
	tst.l	d0
	bne.s	.err
	lea	sector_buf,a0
	lea	verify_buf,a1
	move.w	#127,d2
.cmp:
	cmpm.l	(a0)+,(a1)+
	bne.s	.mismatch
	dbra	d2,.cmp
	lea	MsgOK,a0
	bsr	PrintMsg
	moveq	#0,d0
	bra.s	.out
.mismatch:
	lea	MsgVerifyFail,a0
	bsr	PrintMsg
.err:
	moveq	#-1,d0
.out:
	movem.l	(a7)+,d1-d3/a0-a1
	rts

; ParseMBR: fills mbr_valid, part_count, part_start[], part_len[], next_free
; from sector_buf. The list ends at the first entry with zero length.
ParseMBR:
	movem.l	d0-d3/a0-a3,-(a7)
	clr.w	part_count
	clr.w	mbr_valid
	move.l	#FIRST_SECTOR,next_free
	lea	sector_buf,a1
	cmpi.b	#$55,510(a1)
	bne.s	.align
	cmpi.b	#$AA,511(a1)
	bne.s	.align
	move.w	#1,mbr_valid
	lea	446(a1),a2
	lea	part_start,a3
	moveq	#3,d3
.loop:
	lea	12(a2),a0
	bsr	ReadLE32		; length
	tst.l	d0
	beq.s	.align
	move.l	d0,16(a3)		; part_len[i]
	move.l	d0,d2
	lea	8(a2),a0
	bsr	ReadLE32		; start
	move.l	d0,(a3)+		; part_start[i]
	add.l	d2,d0
	move.l	d0,next_free		; end of this partition
	addq.w	#1,part_count
	lea	16(a2),a2
	dbra	d3,.loop
.align:
	move.l	next_free,d0
	addq.l	#1,d0
	andi.l	#$FFFFFFFE,d0		; even sector
	cmpi.l	#FIRST_SECTOR,d0
	bhs.s	.ok
	move.l	#FIRST_SECTOR,d0
.ok:
	move.l	d0,next_free
	movem.l	(a7)+,d0-d3/a0-a3
	rts

; FreeSectors: d0 = sectors after the last partition (0 if none)
FreeSectors:
	move.l	total_sectors,d0
	sub.l	next_free,d0
	bhi.s	.ok
	moveq	#0,d0
.ok:
	rts

; FillMBREntry: a1 -> 16-byte entry, d4 = start, part_size_sectors = length
FillMBREntry:
	movem.l	d0/a0,-(a7)
	clr.b	0(a1)			; boot indicator
	move.b	#$01,1(a1)		; dummy start CHS
	move.b	#$01,2(a1)
	clr.b	3(a1)
	move.b	#$06,4(a1)		; type $06: FAT16 >= 32 MB
	cmpi.l	#65536,part_size_sectors
	bhs.s	.type_set
	move.b	#$04,4(a1)		; type $04: FAT16 < 32 MB
.type_set:
	move.b	#$FE,5(a1)		; dummy end CHS
	move.b	#$3F,6(a1)
	move.b	#$01,7(a1)
	move.l	d4,d0
	lea	8(a1),a0
	bsr	WriteLE32		; LBA start
	move.l	part_size_sectors,d0
	lea	12(a1),a0
	bsr	WriteLE32		; LBA length
	movem.l	(a7)+,d0/a0
	rts

;----------------------------------------
; FormatPartition: FAT16 format at sector d4, length part_size_sectors
; 512-byte sectors, cluster size chosen so clusters <= 65520 (PC style).
; d0 = 0 ok / -1 error
;----------------------------------------
FormatPartition:
	movem.l	d1-d7/a0-a3,-(a7)

	lea	MsgFormatting,a0
	bsr	PrintMsg
	move.l	d4,d0
	bsr	PrintDec32
	lea	MsgCRLF,a0
	bsr	PrintMsg

	; sectorsPerCluster (d6) and shift (d7) so clusters <= 32760
	; Keeps clusters <= 32767 to avoid signed 16-bit Dfree overflow in Atari TOS 1.x
	move.l	part_size_sectors,d0
	moveq	#2,d6
	moveq	#1,d7
.spc_loop:
	move.l	d0,d1
	lsr.l	d7,d1
	cmpi.l	#32760,d1
	bls.s	.spc_ok
	add.w	d6,d6
	addq.w	#1,d7
	cmpi.w	#64,d6
	blo.s	.spc_loop
.spc_ok:
	; sectorsPerFat (d3) = ((clusters + 2) * 2 + 511) / 512
	addq.l	#2,d1
	add.l	d1,d1
	addi.l	#511,d1
	lsr.l	#8,d1
	lsr.l	#1,d1
	move.w	d1,d3

	; Boot sector
	bsr	ClearSectorBuf
	lea	sector_buf,a0
	move.b	#$EB,0(a0)
	move.b	#$3C,1(a0)
	move.b	#$90,2(a0)
	move.b	#'T',3(a0)
	move.b	#'O',4(a0)
	move.b	#'S',5(a0)
	move.b	#'F',6(a0)
	move.b	#'A',7(a0)
	move.b	#'T',8(a0)
	move.b	#'1',9(a0)
	move.b	#'6',10(a0)
	clr.b	11(a0)			; bytesPerSector = 512
	move.b	#$02,12(a0)
	move.b	d6,13(a0)		; sectorsPerCluster
	move.b	#$01,14(a0)		; reservedSectorCount = 1
	clr.b	15(a0)
	move.b	#$02,16(a0)		; fatCount = 2
	clr.b	17(a0)			; rootDirEntryCount = 512
	move.b	#$02,18(a0)

	move.l	part_size_sectors,d0
	cmpi.l	#65536,d0
	bhs.s	.use_tot32
	move.b	d0,19(a0)		; totalSectors16
	lsr.w	#8,d0
	move.b	d0,20(a0)
	bra.s	.tot_set
.use_tot32:
	lea	32(a0),a0
	bsr	WriteLE32		; totalSectors32
	lea	sector_buf,a0
.tot_set:
	move.b	#$F8,21(a0)		; media descriptor
	move.w	d3,d0
	move.b	d0,22(a0)		; sectorsPerFat16
	lsr.w	#8,d0
	move.b	d0,23(a0)
	move.b	#32,24(a0)		; sectorsPerTrack
	move.b	#64,26(a0)		; headCount
	move.l	d4,d0
	lea	28(a0),a0
	bsr	WriteLE32		; hiddenSectors = partition start
	lea	sector_buf,a0
	move.b	#$80,36(a0)		; drive number
	move.b	#$29,38(a0)		; extended boot signature
	move.b	#$12,39(a0)		; volume serial
	move.b	#$34,40(a0)
	move.b	#$56,41(a0)
	move.b	#$78,42(a0)
	lea	43(a0),a1
	lea	StrLabel,a0
	bsr	CopyBytes		; "SDCARD     " (11 bytes)
	lea	StrFSType,a0
	bsr	CopyBytes		; "FAT16   " (8 bytes)
	lea	sector_buf,a0
	move.b	#$55,510(a0)
	move.b	#$AA,511(a0)

	lea	MsgWriteBoot,a0
	bsr	PrintMsg
	move.l	d4,d0
	bsr	WriteVerify
	tst.l	d0
	bne	.fmt_err

	; FAT1 and FAT2 head sectors: F8 FF FF FF
	bsr	ClearSectorBuf
	lea	sector_buf,a0
	move.b	#$F8,0(a0)
	move.b	#$FF,1(a0)
	move.b	#$FF,2(a0)
	move.b	#$FF,3(a0)

	lea	MsgWriteFAT,a0
	bsr	PrintMsg
	move.l	d4,d0
	addq.l	#1,d0			; FAT1 = start + 1
	moveq	#1,d1
	lea	sector_buf,a0
	bsr	CallRawWrite
	tst.l	d0
	bne	.fmt_err

	move.l	d4,d0
	addq.l	#1,d0
	moveq	#0,d2
	move.w	d3,d2
	add.l	d2,d0			; FAT2 = start + 1 + sectorsPerFat
	moveq	#1,d1
	lea	sector_buf,a0
	bsr	CallRawWrite
	tst.l	d0
	bne	.fmt_err

	; Zero the rest of FAT1
	bsr	ClearSectorBuf
	move.l	d4,d5
	addq.l	#2,d5
	move.w	d3,d6
	subq.w	#2,d6
	bmi.s	.fat1_done
.zfat1:
	move.l	d5,d0
	moveq	#1,d1
	lea	sector_buf,a0
	bsr	CallRawWrite
	tst.l	d0
	bne.s	.fmt_err
	addq.l	#1,d5
	dbra	d6,.zfat1
.fat1_done:

	; Zero the rest of FAT2 + 32 root directory sectors
	move.l	d4,d5
	addq.l	#2,d5
	moveq	#0,d2
	move.w	d3,d2
	add.l	d2,d5
	move.w	d3,d6
	addi.w	#32-2,d6
.zfat2_root:
	move.l	d5,d0
	moveq	#1,d1
	lea	sector_buf,a0
	bsr	CallRawWrite
	tst.l	d0
	bne.s	.fmt_err
	addq.l	#1,d5
	dbra	d6,.zfat2_root

	lea	MsgOK,a0
	bsr	PrintMsg
	moveq	#0,d0
.fmt_err:
	movem.l	(a7)+,d1-d7/a0-a3
	rts

; CopyBytes: copy 0-terminated string at a0 to a1 (no terminator copied)
CopyBytes:
	move.b	(a0)+,d0
	beq.s	.done
	move.b	d0,(a1)+
	bra.s	CopyBytes
.done:
	rts

;----------------------------------------
; Display parsed partition table and free space (40 columns)
;----------------------------------------
DisplayPartitions:
	movem.l	d0-d3/a0-a3,-(a7)
	tst.w	mbr_valid
	bne.s	.valid
	lea	MsgNoMBR,a0
	bsr	PrintMsg
	bra	.free
.valid:
	move.w	part_count,d3
	bne.s	.list
	lea	MsgNoParts,a0
	bsr	PrintMsg
	bra	.free
.list:
	lea	part_start,a3
	moveq	#1,d2
.loop:
	lea	MsgPartNum,a0
	bsr	PrintMsg
	move.l	d2,d0
	bsr	PrintDec32
	lea	MsgColon,a0
	bsr	PrintMsg
	move.l	16(a3),d0		; length
	bsr	PrintMB
	lea	MsgAtSector,a0
	bsr	PrintMsg
	move.l	(a3)+,d0		; start
	bsr	PrintDec32
	lea	MsgCRLF,a0
	bsr	PrintMsg
	addq.w	#1,d2
	subq.w	#1,d3
	bne.s	.loop
.free:
	lea	MsgFree,a0
	bsr	PrintMsg
	bsr	FreeSectors
	bsr	PrintMB
	lea	MsgCRLF,a0
	bsr	PrintMsg
	movem.l	(a7)+,d0-d3/a0-a3
	rts

;----------------------------------------
; Driver calls
;----------------------------------------
Unmount:
	movem.l	d0-d2/a0-a2,-(a7)
	move.l	api_ptr,a0
	move.l	10(a0),a1		; SD_Unmount
	jsr	(a1)
	movem.l	(a7)+,d0-d2/a0-a2
	rts

; Remount: calls SD_Mount and reports its result
Remount:
	movem.l	d0-d2/a0-a2,-(a7)
	lea	MsgRemount,a0
	bsr	PrintMsg
	move.l	api_ptr,a0
	move.l	6(a0),a1		; SD_Mount -> d0 = partitions mounted
	jsr	(a1)
	tst.l	d0
	beq.s	.failed
	bsr	PrintDec32
	lea	MsgMounted,a0
	bsr	PrintMsg
	bra.s	.out
.failed:
	lea	MsgMountFail,a0
	bsr	PrintMsg
	move.l	api_ptr,a0
	cmpi.w	#$0105,4(a0)		; v1.5+: sd_err available
	blo.s	.out
	move.l	42(a0),a0
	moveq	#0,d0
	move.b	(a0),d0
	bsr	PrintDec32
	lea	MsgCRLF,a0
	bsr	PrintMsg
.out:
	movem.l	(a7)+,d0-d2/a0-a2
	rts

CallRawRead:
	movem.l	d2-d7/a2-a6,-(a7)
	move.l	api_ptr,a1
	move.l	14(a1),a1		; SD_ReadData
	jsr	(a1)
	movem.l	(a7)+,d2-d7/a2-a6
	rts

CallRawWrite:
	movem.l	d2-d7/a2-a6,-(a7)
	move.l	api_ptr,a1
	move.l	18(a1),a1		; SD_WriteData
	jsr	(a1)
	movem.l	(a7)+,d2-d7/a2-a6
	rts

;----------------------------------------
; Helpers
;----------------------------------------
; DivU32: d0.l = d0.l / d1.l (unsigned, d1 > 0)
DivU32:
	movem.l	d2-d4,-(a7)
	moveq	#0,d2			; quotient
	moveq	#0,d3			; remainder
	moveq	#31,d4
.dloop:
	add.l	d0,d0
	addx.l	d3,d3
	add.l	d2,d2
	cmp.l	d1,d3
	bcs.s	.no_sub
	sub.l	d1,d3
	addq.l	#1,d2
.no_sub:
	dbra	d4,.dloop
	move.l	d2,d0
	movem.l	(a7)+,d2-d4
	rts

ClearSectorBuf:
	movem.l	d0/a0,-(a7)
	lea	sector_buf,a0
	moveq	#127,d0
.cl:
	clr.l	(a0)+
	dbra	d0,.cl
	movem.l	(a7)+,d0/a0
	rts

WriteLE32:
	move.b	d0,(a0)+
	lsr.l	#8,d0
	move.b	d0,(a0)+
	lsr.l	#8,d0
	move.b	d0,(a0)+
	lsr.l	#8,d0
	move.b	d0,(a0)+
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

ToUpper:
	cmpi.b	#'a',d0
	blo.s	.done
	cmpi.b	#'z',d0
	bhi.s	.done
	subi.b	#$20,d0
.done:
	rts

; PrintMB: d0 = sectors -> prints "<n> MB" (d0 preserved)
PrintMB:
	move.l	d0,-(a7)
	lsr.l	#8,d0
	lsr.l	#3,d0
	bsr	PrintDec32
	lea	MsgMB,a0
	bsr	PrintMsg
	move.l	(a7)+,d0
	rts

; PrintDec32: print d0.l as unsigned decimal
PrintDec32:
	movem.l	d0-d4/a0-a2,-(a7)
	lea	num_str+11,a1
	clr.b	-(a1)
	tst.l	d0
	bne.s	.div_loop
	move.b	#'0',-(a1)
	bra.s	.print_it
.div_loop:
	tst.l	d0
	beq.s	.print_it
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
	bra.s	.div_loop
.print_it:
	move.l	a1,a0
	bsr	PrintMsg
	movem.l	(a7)+,d0-d4/a0-a2
	rts

; ReadDec: decimal input (max 5 digits), echo, backspace, Enter ends.
; Returns d0.l = value, d1.w = digits typed (0 = nothing entered)
ReadDec:
	movem.l	d2-d3/a0,-(a7)
	moveq	#0,d2			; value
	moveq	#0,d3			; digits
.loop:
	bsr	ConIn
	cmpi.b	#$0D,d0
	beq.s	.done
	cmpi.b	#$08,d0
	beq.s	.bs
	cmpi.b	#'0',d0
	blo.s	.loop
	cmpi.b	#'9',d0
	bhi.s	.loop
	cmpi.w	#5,d3
	bhs.s	.loop
	bsr	ConOut
	subi.b	#'0',d0
	andi.l	#$0F,d0
	move.l	d2,d1
	lsl.l	#3,d2
	add.l	d1,d1
	add.l	d1,d2			; value * 10
	add.l	d0,d2
	addq.w	#1,d3
	bra.s	.loop
.bs:
	tst.w	d3
	beq.s	.loop
	subq.w	#1,d3
	move.l	d2,d0
	moveq	#10,d1
	bsr	DivU32
	move.l	d0,d2
	lea	StrBS,a0
	bsr	PrintMsg
	bra.s	.loop
.done:
	lea	MsgCRLF,a0
	bsr	PrintMsg
	move.l	d2,d0
	move.w	d3,d1
	movem.l	(a7)+,d2-d3/a0
	rts

PrintMsg:
	movem.l	d0-d7/a0-a6,-(a7)
	move.l	a0,-(a7)
	move.w	#$09,-(a7)		; Cconws
	trap	#1
	addq.l	#6,a7
	movem.l	(a7)+,d0-d7/a0-a6
	rts

ConIn:
	movem.l	d1-d7/a0-a6,-(a7)
	move.w	#$08,-(a7)		; Cnecin
	trap	#1
	addq.l	#2,a7
	movem.l	(a7)+,d1-d7/a0-a6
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

NoDriver:
	lea	MsgNoDrv,a0
	bsr	PrintMsg
	bra.s	WaitAndExit
ReadError:
	lea	MsgRdErr,a0
	bsr	PrintMsg
	bra.s	WaitAndExit
WriteError:
	lea	MsgWrErr,a0
	bsr	PrintMsg
	bsr	Remount			; bring back whatever is still valid
WaitAndExit:
	lea	MsgAnyKey,a0
	bsr	PrintMsg
	bsr	WaitKey
ExitApp:
	move.l	sstack,-(a7)
	move.w	#$20,-(a7)		; Super(old ssp)
	trap	#1
	addq.l	#6,a7
	clr.w	-(a7)			; Pterm0
	trap	#1
	even

	section	data
	even

; All lines are kept under 40 characters for ST low resolution.
MsgHeader:
	dc.b	$1B,"E",$1B,"p"
	dc.b	"  SD Partitioner / FAT16 Format v2.3  "
	dc.b	$1B,"q",$0D,$0A,$0D,$0A,0

MsgCardCap:	dc.b	"Card: ",0
MsgMB:		dc.b	" MB",0
MsgCRLF:	dc.b	$0D,$0A,0
MsgPartNum:	dc.b	" P",0
MsgColon:	dc.b	": ",0
MsgAtSector:	dc.b	" at sector ",0
MsgNoParts:	dc.b	" No partitions.",$0D,$0A,0
MsgNoMBR:	dc.b	" No valid MBR on card.",$0D,$0A,0
MsgFree:	dc.b	" Free after last: ",0

MsgMenu:
	dc.b	$0D,$0A
	dc.b	"[A] Add partition (size in MB)",$0D,$0A
	dc.b	"[E] 1-4 equal partitions (erase)",$0D,$0A
	dc.b	"[D] Delete all partitions",$0D,$0A
	dc.b	"[Q] Quit",$0D,$0A,0

MsgEnterSize:	dc.b	$0D,$0A,"Size in MB (8-",0
MsgEnterSize2:	dc.b	"), Enter=cancel",$0D,$0A,"> ",0
MsgHowMany:	dc.b	$0D,$0A,"Equal partitions (1-4): ",0
MsgWarnTOS:	dc.b	$0D,$0A,"WARNING: >510MB not TOS 1.x compatible!",$0D,$0A,0
MsgConfirmAdd:	dc.b	"Add and format? (Y/N): ",0
MsgConfirmCreate:
	dc.b	$0D,$0A,"WARNING: erases ALL data!",$0D,$0A
	dc.b	"Proceed? (Y/N): ",0
MsgConfirmDel:
	dc.b	$0D,$0A,"Delete all partitions? (Y/N): ",0
MsgWorking:	dc.b	$0D,$0A,"Working...",$0D,$0A,0
MsgWriteMBR:	dc.b	"Write MBR... ",0
MsgFormatting:	dc.b	"Format partition at ",0
MsgWriteBoot:	dc.b	" Boot sector... ",0
MsgWriteFAT:	dc.b	" FATs + root dir... ",0
MsgOK:		dc.b	"OK",$0D,$0A,0
MsgVerifyFail:	dc.b	"VERIFY FAILED",$0D,$0A,0
MsgRemount:	dc.b	"Remount: ",0
MsgMounted:	dc.b	" partition(s) mounted",$0D,$0A,0
MsgMountFail:	dc.b	"driver failed, stage ",0
MsgDone:	dc.b	"Done.",$0D,$0A,0
MsgAnyKey:	dc.b	"Press any key...",$0D,$0A,0
MsgTableFull:	dc.b	$0D,$0A,"Table full (4 partitions).",$0D,$0A,0
MsgNoSpace:	dc.b	$0D,$0A,"Not enough free space (8 MB min).",$0D,$0A,0
MsgBadSize:	dc.b	"Invalid size.",$0D,$0A,0
StrBS:		dc.b	$08," ",$08,0
StrLabel:	dc.b	"SDCARD     ",0
StrFSType:	dc.b	"FAT16   ",0

MsgNoDrv:	dc.b	"SDEXTJOY driver not installed!",$0D,$0A,0
MsgNoCard:	dc.b	"Cannot read card capacity!",$0D,$0A,0
MsgRdErr:	dc.b	"Read error!",$0D,$0A,0
MsgWrErr:	dc.b	"Write error!",$0D,$0A,0
	even

	section	bss
	even

sstack:			ds.l	1
api_ptr:		ds.l	1
total_sectors:		ds.l	1
part_size_sectors:	ds.l	1
next_free:		ds.l	1
max_mb:			ds.l	1
part_start:		ds.l	4		; parsed MBR: start sectors
part_len:		ds.l	4		; parsed MBR: lengths (must follow part_start)
num_parts_req:		ds.w	1
part_count:		ds.w	1
mbr_valid:		ds.w	1
num_str:		ds.b	12
	even
sector_buf:		ds.b	512
verify_buf:		ds.b	512
	even
stack:			ds.l	512		; 2 KB private stack
stack_top: