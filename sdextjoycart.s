;
; SDEXTJOY.ROM - Atari STe Cartridge Boot Driver for Extended Joystick Port A
;
; Designed to be burned onto an EPROM (27C256 32KB or 27C512 64KB) on a standard
; Atari ST 40-pin cartridge PCB.
;
; Boots automatically at power-on prior to disk boot, dynamically reserves 1 KB
; of RAM at phystop ($42E.w), hooks XBIOS vectors (hdv_bpb, hdv_rw, hdv_mediach),
; initializes the SD card via DB15 Port A, and mounts partitions to _drvbits ($4C2.w).
;
; Fully compatible with SDMOUNT.ACC and SDPART.PRG via the standard SD_API_Table ABI.
;
; Based on original driver by Orion_ [2020] (original idea by Zerosquare).
; Enhanced by Ninjabuffy [2026] (v1.9: BCB scaling, Falcon/CT60 timeouts, retries, ROM boot).
;

	org	$FA0000

;====================================================================
; Hardware & Protocol Equates
;====================================================================

JOY_ADRS_OUTPUT		equ	$FF9202
JOY_SPI_CS_HIGH		equ	%1111111111111100
JOY_SPI_CS_LOW		equ	%1111111111111000
JOY_SPI_SCK_HIGH	equ	%0000000000000010
JOY_SPI_SCK_LOW		equ	%0000000000000000
JOY_SPI_DATA_1		equ	%0000000000000001
JOY_SPI_DATA_0		equ	%0000000000000000

JOY_ADRS_INPUT_b	equ	$FF9201
JOY_SPI_MISO_BIT	equ	0

mbr_partition_offset		equ	446
mbr_partition_next		equ	16
mbr_n_partitions		equ	4

mbr_boot_type_b			equ	0
mbr_firstSector_l		equ	8
mbr_totalSectors_l		equ	12
mbr_magic_word_w		equ	510

bpb_bytesPerSector_w		equ	11
bpb_sectorsPerCluster_b		equ	13
bpb_reservedSectorCount_w	equ	14
bpb_fatCount_b			equ	16
bpb_rootDirEntryCount_w		equ	17
bpb_totalSectors16_w		equ	19
bpb_mediaType_b			equ	21
bpb_sectorsPerFat16_w		equ	22
bpb_sectorsPerTrtack_w		equ	24
bpb_headCount_w			equ	26
bpb_totalSectors32_l		equ	32
bpb_size			equ	9
bpb_size_b			equ	(bpb_size*2)

MAX_FAT16_CLUSTERS		equ	65524
MAX_FAT12_CLUSTERS		equ	4084

DATA_RES_MASK			equ	$1F
DATA_RES_ACCEPTED		equ	$05

INSTALL_MARKER			equ	$CEDBCEDB

; Logical sector scaling / BIOS BCB extension (Atari TOS 1.x/2.x >32MB support)
MAX_BCB_SIZE_1MB		equ	16384	; 4 * 16KB = 64KB (supports up to 510MB signed)
MAX_BCB_POOL_BYTES		equ	(MAX_BCB_SIZE_1MB*4)
BCB_STRUCT_SIZE			equ	20
PART_INFO_SIZE			equ	32
p_scale_w			equ	0
p_shift_w			equ	2
p_l_fat2_l			equ	4
p_l_root_l			equ	8
p_l_data_l			equ	12
p_fat1_off_w			equ	16
p_fat1_end_w			equ	18
p_fat2_off_w			equ	20
p_fat2_end_w			equ	22
p_root_off_w			equ	24
p_root_end_w			equ	26
p_data_off_l			equ	28

ERR_NONE			equ	0
ERR_CMD0			equ	1
ERR_CMD8			equ	2
ERR_ACMD41			equ	3
ERR_CMD58			equ	4
ERR_MBR_READ			equ	5
ERR_NO_FAT			equ	6
ERR_NO_PART			equ	7

;====================================================================
; RAM Workspace Offsets (relative to a6, allocated at top of RAM)
; Total size: 1024 bytes
;====================================================================

WS_API_TABLE_PTR	equ	0	; -14 from hdv_bpb: points to WS_API_TABLE(a6)
WS_INSTALL_MARKER	equ	4	; -10 from hdv_bpb: $CEDBCEDB
WS_OLD_HDV_BPB		equ	8	; jmp old_hdv_bpb (6 bytes: $4EF9 + long)
WS_HDV_BPB		equ	14	; trampoline for hdv_bpb (10 bytes)
WS_OLD_HDV_RW		equ	24	; jmp old_hdv_rw (6 bytes)
WS_HDV_RW		equ	30	; trampoline for hdv_rw (10 bytes)
WS_OLD_HDV_MEDIACH	equ	40	; jmp old_hdv_mediach (6 bytes)
WS_HDV_MEDIACH		equ	46	; trampoline for hdv_mediach (10 bytes)

WS_API_MOUNT		equ	56	; trampoline for SD_Mount (10 bytes)
WS_API_UNMOUNT		equ	66	; trampoline for SD_Unmount (10 bytes)
WS_API_READDATA		equ	76	; trampoline for SD_ReadData (10 bytes)
WS_API_WRITEDATA	equ	86	; trampoline for SD_WriteData (10 bytes)
WS_API_READCAP		equ	96	; trampoline for SD_ReadCapacity (10 bytes)

WS_API_TABLE		equ	106	; 48 bytes (SD_API_Table ABI)
WS_SPI_STATUS		equ	154	; word
WS_SD_DRIVE		equ	156	; 4 words (8 bytes)
WS_SD_FIRST_SECTOR	equ	164	; 4 longs (16 bytes)
WS_SD_GOOD_PART		equ	180	; 4 bytes
WS_SD_MEDIACH_FLAG	equ	184	; 4 bytes
WS_SD_TYPE		equ	188	; byte
WS_BOOT_VERBOSE		equ	189	; byte
WS_SD_ERR		equ	190	; byte
WS_SD_LAST_R1		equ	191	; byte
WS_CMD_BUFFER		equ	192	; 6 bytes
WS_CSD_BUF		equ	198	; 16 bytes
WS_TOS_BPB		equ	214	; 72 bytes (4 partitions * 18 bytes)
WS_DATA			equ	286	; 512 bytes (sector buffer)
WS_IS_EMUTOS		equ	798	; byte (1=EmuTOS, 0=Atari TOS)
WS_PAD_BYTE		equ	799	; byte alignment
WS_MAX_LOG_SCALE	equ	800	; word (1, 16, or 32)
WS_PART_INFO		equ	802	; 128 bytes (4 partitions * 32 bytes)
WS_BCB_POOL		equ	930	; 80 bytes (4 BCBs * 20 bytes)
; 930 + 80 = 1010 bytes total used in control block; optional BCB data sits at a6+WS_RAM_SIZE
WS_RAM_SIZE		equ	1024	; Control block size (1 KB); BCB data appended for Atari TOS

;====================================================================
; Standard Atari ST Cartridge Header (at $FA0000)
;====================================================================

CartridgeHeader:
	dc.l	$ABCDEF42			; Cartridge magic cookie
	dc.l	0				; CA_NEXT: No next application
	dc.l	$08000000+CartInit		; CA_INIT: bit 3 set = execute before disk boot!
	dc.l	CartRun				; CA_RUN: entry point if run from desktop
	dc.w	$6560				; CA_TIME: 12:43:00
	dc.w	$5D8F				; CA_DATE: 2026-12-15
	dc.l	CartCodeEnd-CartridgeHeader	; CA_SIZE: size of program in bytes
	dc.b	"SDEXTJOY.PRG",0		; CA_NAME: DOS 8.3 filename + null
	even

;====================================================================
; CartInit: Called during system startup before disk boot
; Supervisor mode already active.
;====================================================================

CartInit:
	movem.l	d1-d7/a0-a6,-(a7)

	; Check if already installed in vector table
	move.l	$472.w,a0			; hdv_bpb
	cmpi.l	#INSTALL_MARKER,-10(a0)
	beq	.already_installed

	; Ensure interrupts are unmasked so Timer C ($4BA.w) runs
	andi.w	#$F8FF,sr

	; Check if machine is STe / Mega STe / Falcon (has $FF9202)
	bsr	CheckHardwarePresence
	tst.b	d0
	bne.s	.hardware_ok

	; Not an STe / Extended Joystick Port absent!
	lea	MsgNotSTE(pc),a0
	bsr	PrintMsg
	bra	.already_installed

.hardware_ok:
	; Detect EmuTOS vs Atari TOS and size reserved RAM below _v_bas_ad
	moveq	#0,d5			; d5.b = is_emutos (0)
	moveq	#1,d6			; d6.w = max_log_scale
	move.l	#WS_RAM_SIZE,d7		; d7.l = total RAM to reserve

	movea.l	$4F2.w,a0		; _sysbase -> OSHEADER
	movea.l	8(a0),a1		; os_beg
	cmpi.l	#'ETOS',$2C(a1)
	bne.s	.atari_tos
	moveq	#1,d5
	bra.s	.size_decided
.atari_tos:
	moveq	#16,d6			; 8KB BCBs (32KB) for 512KB machines
	move.l	#WS_RAM_SIZE+(MAX_BCB_POOL_BYTES/2),d7
	cmpi.l	#$100000,$42E.w		; phystop >= 1MB?
	bcs.s	.size_decided
	moveq	#32,d6			; 16KB BCBs (64KB) for >=1MB machines
	move.l	#WS_RAM_SIZE+MAX_BCB_POOL_BYTES,d7
.size_decided:
	; Allocate workspace (+ optional BCB buffers) via GEMDOS Malloc under ospd
	; so neither GEMDOS TPA/stacks nor screen memory ever overlap it.
	move.l	d7,-(a7)
	move.w	#$48,-(a7)		; Malloc(d7)
	trap	#1
	addq.l	#6,a7
	tst.l	d0
	beq	.already_installed
	movea.l	d0,a6			; a6 = permanent RAM workspace base!

	; Clear 1 KB RAM control block
	move.l	a6,a0
	move.w	#(WS_RAM_SIZE/4)-1,d0
.clr_ws:
	clr.l	(a0)+
	dbra	d0,.clr_ws

	move.b	d5,WS_IS_EMUTOS(a6)
	move.w	d6,WS_MAX_LOG_SCALE(a6)

	; Install vector trampolines and public API table in workspace
	bsr	InstallCartWorkspace

	; On Atari TOS, replace _bufl[0..1] with larger 8KB/16KB BCB chains at WS_RAM_SIZE(a6)
	tst.b	WS_IS_EMUTOS(a6)
	bne.s	.skip_bcb
	bsr	InstallCartBigBCBs
.skip_bcb:

	; Display boot banner
	lea	MsgInit(pc),a0
	bsr	PrintMsg

	; Mount SD card
	move.b	#1,WS_BOOT_VERBOSE(a6)
	bsr	ROM_SD_Mount
	clr.b	WS_BOOT_VERBOSE(a6)

.already_installed:
	movem.l	(a7)+,d1-d7/a0-a6
	rts

;====================================================================
; CartRun: Entry point if double-clicked from desktop cartridge window
;====================================================================

CartRun:
	clr.l	-(a7)
	move.w	#$20,-(a7)			; Super(NULL)
	trap	#1
	addq.l	#6,a7
	move.l	d0,-(a7)			; Save old ssp on stack

	lea	MsgCartRunBanner(pc),a0
	bsr	PrintMsg

	; Check if driver is active
	move.l	$472.w,a0
	cmpi.l	#INSTALL_MARKER,-10(a0)
	bne.s	.not_active

	move.l	-14(a0),a1			; API table pointer
	move.l	26(a1),a2			; Pointer to sd_drive words

	lea	MsgMountedDrives(pc),a0
	bsr	PrintMsg

	moveq	#mbr_n_partitions-1,d2
	moveq	#0,d3				; Count of active drives
.show_loop:
	move.w	(a2)+,d0
	bmi.s	.skip_d
	addq.w	#1,d3
	add.b	#'A',d0
	move.b	d0,CharDrive
	lea	MsgDriveChar(pc),a0
	bsr	PrintMsg
.skip_d:
	dbra	d2,.show_loop

	tst.w	d3
	bne.s	.wait_key
	lea	MsgNoPartActive(pc),a0
	bsr	PrintMsg
	bra.s	.wait_key

.not_active:
	lea	MsgNotActive(pc),a0
	bsr	PrintMsg

.wait_key:
	lea	MsgPressKey(pc),a0
	bsr	PrintMsg

	move.w	#$08,-(a7)			; Cnecin (wait for key, no echo)
	trap	#1
	addq.l	#2,a7

	; Restore user mode
	move.w	#$20,-(a7)
	trap	#1
	addq.l	#6,a7

	clr.w	-(a7)				; Pterm0
	trap	#1

;====================================================================
; InstallCartWorkspace: Sets up RAM workspace trampolines and hooks vectors
; Input: a6 = RAM workspace base
;====================================================================

InstallCartWorkspace:
	; 1. Copy Trampoline Template from ROM into RAM workspace
	lea	Workspace_Template(pc),a0
	move.l	a6,a1
	moveq	#(Workspace_Template_End-Workspace_Template)/2-1,d0
.copy_tmpl:
	move.w	(a0)+,(a1)+
	dbra	d0,.copy_tmpl

	; 2. Save previous BIOS vectors into RAM workspace JMP instructions
	move.l	$472.w,WS_OLD_HDV_BPB+2(a6)
	move.l	$476.w,WS_OLD_HDV_RW+2(a6)
	move.l	$47E.w,WS_OLD_HDV_MEDIACH+2(a6)

	; 3. Hook BIOS vectors in low RAM to point to our RAM trampolines
	lea	WS_HDV_BPB(a6),a0
	move.l	a0,$472.w
	lea	WS_HDV_RW(a6),a0
	move.l	a0,$476.w
	lea	WS_HDV_MEDIACH(a6),a0
	move.l	a0,$47E.w

	; 4. Initialize public SD_API_Table in RAM workspace (+0 through +46)
	move.l	#INSTALL_MARKER,WS_API_TABLE+0(a6)
	move.w	#$0109,WS_API_TABLE+4(a6)	; Driver version 1.9

	lea	WS_API_MOUNT(a6),a0
	move.l	a0,WS_API_TABLE+6(a6)		; +6: SD_Mount

	lea	WS_API_UNMOUNT(a6),a0
	move.l	a0,WS_API_TABLE+10(a6)		; +10: SD_Unmount

	lea	WS_API_READDATA(a6),a0
	move.l	a0,WS_API_TABLE+14(a6)		; +14: SD_ReadData

	lea	WS_API_WRITEDATA(a6),a0
	move.l	a0,WS_API_TABLE+18(a6)		; +18: SD_WriteData

	lea	WS_API_READCAP(a6),a0
	move.l	a0,WS_API_TABLE+22(a6)		; +22: SD_ReadCapacity

	lea	WS_SD_DRIVE(a6),a0
	move.l	a0,WS_API_TABLE+26(a6)		; +26: Pointer to sd_drive

	lea	WS_SD_FIRST_SECTOR(a6),a0
	move.l	a0,WS_API_TABLE+30(a6)		; +30: Pointer to sd_first_sector

	lea	WS_SD_GOOD_PART(a6),a0
	move.l	a0,WS_API_TABLE+34(a6)		; +34: Pointer to sd_good_partition

	lea	WS_SD_TYPE(a6),a0
	move.l	a0,WS_API_TABLE+38(a6)		; +38: Pointer to sd_type

	lea	WS_SD_ERR(a6),a0
	move.l	a0,WS_API_TABLE+42(a6)		; +42: Pointer to sd_err

	lea	WS_SD_LAST_R1(a6),a0
	move.l	a0,WS_API_TABLE+46(a6)		; +46: Pointer to sd_last_r1

	; 5. Set pointer at -14(hdv_bpb) to point to the API table
	lea	WS_API_TABLE(a6),a0
	move.l	a0,WS_API_TABLE_PTR(a6)

	; 6. Set marker at -10(hdv_bpb)
	move.l	#INSTALL_MARKER,WS_INSTALL_MARKER(a6)

	; 7. Initialize all drive slots to -1 (unassigned)
	lea	WS_SD_DRIVE(a6),a0
	move.w	#-1,(a0)+
	move.w	#-1,(a0)+
	move.w	#-1,(a0)+
	move.w	#-1,(a0)+

	; 8. Park lines high (idle)
	bsr	spi_cs_high
	rts

;----------------------------------------
; InstallCartBigBCBs: Replace Atari TOS _bufl[0..1] chains with 4 larger BCBs
; at WS_BCB_POOL(a6) pointing to buffers starting at WS_RAM_SIZE(a6).
; Preserves a6; clobbers d0-d1/a0-a2.
;----------------------------------------
InstallCartBigBCBs:
	moveq	#0,d1
	move.w	WS_MAX_LOG_SCALE(a6),d1
	moveq	#9,d0
	lsl.l	d0,d1			; d1 = bytes per logical sector buffer

	lea	WS_BCB_POOL(a6),a0
	moveq	#(4*BCB_STRUCT_SIZE/4)-1,d0
.clr_bcb:
	clr.l	(a0)+
	dbra	d0,.clr_bcb

	lea	WS_BCB_POOL(a6),a0
	lea	WS_RAM_SIZE(a6),a2	; buffer pool base
	move.l	a2,a1

	; FAT/DIR BCB #0 (+0)
	lea	BCB_STRUCT_SIZE(a0),a1
	move.l	a1,(a0)			; b_link -> FAT #1
	move.w	#-1,4(a0)
	move.l	a2,16(a0)		; b_bufr = pool + 0

	; FAT/DIR BCB #1 (+20)
	lea	BCB_STRUCT_SIZE(a0),a0
	move.w	#-1,4(a0)
	movea.l	a2,a1
	adda.l	d1,a1
	move.l	a1,16(a0)		; b_bufr = pool + 1*d1

	; DATA BCB #0 (+40)
	lea	BCB_STRUCT_SIZE(a0),a0
	lea	BCB_STRUCT_SIZE(a0),a1
	move.l	a1,(a0)			; b_link -> DATA #1
	move.w	#-1,4(a0)
	movea.l	a2,a1
	adda.l	d1,a1
	adda.l	d1,a1
	move.l	a1,16(a0)		; b_bufr = pool + 2*d1

	; DATA BCB #1 (+60)
	lea	BCB_STRUCT_SIZE(a0),a0
	move.w	#-1,4(a0)
	adda.l	d1,a1
	move.l	a1,16(a0)		; b_bufr = pool + 3*d1

	lea	WS_BCB_POOL(a6),a0
	move.l	a0,$4B2.w
	lea	(2*BCB_STRUCT_SIZE)(a0),a0
	move.l	a0,$4B6.w
	rts

;====================================================================
; ROM Workspace Template (copied to RAM at boot)
;====================================================================

Workspace_Template:
	dc.l	0				; WS_API_TABLE_PTR (filled at init)
	dc.l	INSTALL_MARKER			; WS_INSTALL_MARKER

	; WS_OLD_HDV_BPB (offset 8)
	dc.w	$4EF9				; jmp old_hdv_bpb
	dc.l	0

	; WS_HDV_BPB (offset 14): lea -16(pc),a6 / jmp ROM_hdv_bpb
	dc.w	$4DFA, -16
	dc.w	$4EF9
	dc.l	ROM_hdv_bpb

	; WS_OLD_HDV_RW (offset 24)
	dc.w	$4EF9				; jmp old_hdv_rw
	dc.l	0

	; WS_HDV_RW (offset 30): lea -32(pc),a6 / jmp ROM_hdv_rw
	dc.w	$4DFA, -32
	dc.w	$4EF9
	dc.l	ROM_hdv_rw

	; WS_OLD_HDV_MEDIACH (offset 40)
	dc.w	$4EF9				; jmp old_hdv_mediach
	dc.l	0

	; WS_HDV_MEDIACH (offset 46): lea -48(pc),a6 / jmp ROM_hdv_mediach
	dc.w	$4DFA, -48
	dc.w	$4EF9
	dc.l	ROM_hdv_mediach

	; WS_API_MOUNT (offset 56): lea -58(pc),a6 / jmp ROM_SD_Mount
	dc.w	$4DFA, -58
	dc.w	$4EF9
	dc.l	ROM_SD_Mount

	; WS_API_UNMOUNT (offset 66): lea -68(pc),a6 / jmp ROM_SD_Unmount
	dc.w	$4DFA, -68
	dc.w	$4EF9
	dc.l	ROM_SD_Unmount

	; WS_API_READDATA (offset 76): lea -78(pc),a6 / jmp ROM_SD_ReadData
	dc.w	$4DFA, -78
	dc.w	$4EF9
	dc.l	ROM_SD_ReadData

	; WS_API_WRITEDATA (offset 86): lea -88(pc),a6 / jmp ROM_SD_WriteData
	dc.w	$4DFA, -88
	dc.w	$4EF9
	dc.l	ROM_SD_WriteData

	; WS_API_READCAP (offset 96): lea -98(pc),a6 / jmp ROM_SD_ReadCapacity
	dc.w	$4DFA, -98
	dc.w	$4EF9
	dc.l	ROM_SD_ReadCapacity

Workspace_Template_End:

;====================================================================
; Public API Routines (called with a6 = RAM workspace base)
;====================================================================

;----------------------------------------
; ROM_SD_Unmount: Unmounts active SD partitions from _drvbits
;----------------------------------------
ROM_SD_Unmount:
	movem.l	d1-d2/a0-a2,-(a7)
	lea	WS_SD_DRIVE(a6),a0
	lea	WS_SD_GOOD_PART(a6),a1
	lea	WS_SD_MEDIACH_FLAG(a6),a2
	move.l	$4C2.w,d0			; _drvbits
	moveq	#mbr_n_partitions-1,d2
.unloop:
	clr.b	(a1)+
	move.b	#2,(a2)+			; Mark media changed
	move.w	(a0),d1
	bmi.s	.skip
	bclr.l	d1,d0				; Remove drive bit from _drvbits
	move.w	#-1,(a0)
.skip:
	addq.l	#2,a0
	dbra	d2,.unloop
	move.l	d0,$4C2.w
	clr.b	WS_SD_TYPE(a6)
	bsr	spi_cs_high			; park CS/MOSI high, SCK low
	bsr	spi_recv_byte			; 8 trailing clocks to release MISO
	movem.l	(a7)+,d1-d2/a0-a2
	moveq	#0,d0
	rts

;----------------------------------------
; ROM_SD_Mount: Scans card, parses MBR/BPBs, assigns _drvbits
; Returns d0.l = number of mounted partitions (0 if failed, see sd_err)
;----------------------------------------
ROM_SD_Mount:
	movem.l	d1-d7/a0-a5,-(a7)

	bsr	ROM_SD_Unmount			; Reset previous state
	clr.b	WS_SD_ERR(a6)

	bsr	ROM_SD_Init			; sets sd_err on failure
	tst.b	d0
	bne	.mount_fail

	tst.b	WS_BOOT_VERBOSE(a6)
	beq.s	.no_msg1
	lea	MsgOK(pc),a0
	bsr	PrintMsg
	lea	MsgMBR(pc),a0
	bsr	PrintMsg
.no_msg1:

	clr.l	WS_SD_GOOD_PART(a6)

	moveq	#0,d0
	move.l	d0,WS_SD_FIRST_SECTOR(a6)
	moveq	#1,d1
	lea	WS_DATA(a6),a0
	bsr	ROM_SD_ReadData
	tst.l	d0
	beq.s	.mbr_read_ok
	move.b	#ERR_MBR_READ,WS_SD_ERR(a6)
	bra	.mount_fail
.mbr_read_ok:

	lea	WS_DATA(a6),a1
	lea	mbr_magic_word_w(a1),a0
	bsr	LE_2_BE_W
	cmpi.w	#$AA55,d0
	bne	.MBRfail

	lea	mbr_partition_offset(a1),a1
	lea	WS_SD_FIRST_SECTOR(a6),a2
	moveq	#0,d2
	moveq	#mbr_n_partitions-1,d1
.checkPartition:
	clr.l	(a2)

	lea	mbr_totalSectors_l(a1),a0
	bsr	LE_2_BE_L
	cmpi.l	#100,d0
	blt.s	.partfail

	move.b	mbr_boot_type_b(a1),d0
	andi.b	#$7F,d0
	bne.s	.partfail

	lea	mbr_firstSector_l(a1),a0
	bsr	LE_2_BE_L
	move.l	d0,(a2)
	add.l	d0,d2

.partfail:
	addq.l	#4,a2
	lea	mbr_partition_next(a1),a1
	dbra	d1,.checkPartition

	tst.l	d2
	beq	.MBRfail

	tst.b	WS_BOOT_VERBOSE(a6)
	beq.s	.no_msg2
	lea	MsgOK(pc),a0
	bsr	PrintMsg
.no_msg2:

	lea	WS_SD_FIRST_SECTOR(a6),a3
	lea	WS_TOS_BPB(a6),a4
	lea	WS_SD_GOOD_PART(a6),a5
	moveq	#0,d6
	moveq	#mbr_n_partitions-1,d7
.readBPBs:
	move.l	(a3)+,d0
	beq.s	.nextPart
	moveq	#1,d1
	lea	WS_DATA(a6),a0
	bsr	ROM_SD_ReadData
	tst.l	d0
	bne.s	.nextPart
	bsr	CheckBPB
	add.b	d0,d6
	move.b	d0,(a5)
.nextPart:
	addq.l	#1,a5
	lea	bpb_size_b(a4),a4
	dbra	d7,.readBPBs

	tst.b	d6
	bne	.AssignDrives
	move.b	#ERR_NO_PART,WS_SD_ERR(a6)
	bra	.mount_fail

.MBRfail:
	tst.b	WS_BOOT_VERBOSE(a6)
	beq.s	.no_msg3
	lea	MsgErr(pc),a0
	bsr	PrintMsg
.no_msg3:
	lea	WS_TOS_BPB(a6),a4
	bsr	CheckBPB
	tst.b	d0
	bne.s	.superfloppy
	move.b	#ERR_NO_FAT,WS_SD_ERR(a6)
	bra	.mount_fail
.superfloppy:
	move.b	#1,WS_SD_GOOD_PART(a6)
	moveq	#1,d6

.AssignDrives:
	lea	WS_SD_DRIVE(a6),a0
	lea	WS_SD_GOOD_PART(a6),a1
	lea	WS_SD_MEDIACH_FLAG(a6),a2

	move.l	$4C2.w,d0			; _drvbits
	moveq	#2,d1				; Assign starting from C: (2)
	moveq	#mbr_n_partitions-1,d2
.next_part:
	tst.b	(a1)+
	bne.s	.next_drive
	move.w	#-1,(a0)+
	clr.b	(a2)+
	bra.s	.nxt
.next_drive:
	btst.l	d1,d0
	beq.s	.drive_available
	addq.b	#1,d1
	bra.s	.next_drive
.drive_available:
	move.w	d1,(a0)+
	bset.l	d1,d0
	move.b	#2,(a2)+			; Set MEDIAMAYBECHANGED (2)
	addq.b	#1,d1
.nxt:
	dbra	d2,.next_part

	move.l	d0,$4C2.w

	tst.b	WS_BOOT_VERBOSE(a6)
	beq.s	.done_mount
	lea	MsgHook(pc),a0
	bsr	PrintMsg
.done_mount:
	moveq	#0,d0
	move.b	d6,d0
	movem.l	(a7)+,d1-d7/a0-a5
	rts

.mount_fail:
	tst.b	WS_BOOT_VERBOSE(a6)
	beq.s	.silent_fail
	lea	MsgErr(pc),a0
	bsr	PrintMsg
.silent_fail:
	clr.b	WS_SD_TYPE(a6)
	bsr	spi_cs_high
	bsr	spi_recv_byte
	moveq	#0,d0
	movem.l	(a7)+,d1-d7/a0-a5
	rts

;----------------------------------------
; ROM_SD_ReadCapacity: Reads CSD (CMD9) -> d0.l = total sectors
;----------------------------------------
ROM_SD_ReadCapacity:
	movem.l	d1-d5/a0-a3,-(a7)
	tst.b	WS_SD_TYPE(a6)
	bne.s	.inited
	bsr	ROM_SD_Init
	tst.b	d0
	bne	.cap_fail
.inited:
	bsr	spi_wake
	lea	CMD_SEND_CSD(pc),a0
	moveq	#6,d0
	bsr	SD_cardCommand
	tst.b	d0
	bne	.cap_fail_cs

	move.l	$4BA.w,d4
	addi.l	#100,d4				; 500 ms deadline for CSD data token
.wait_chunk:
	moveq	#63,d3
.wait_token:
	bsr	spi_recv_byte
	cmpi.b	#$FE,d0
	beq.s	.got_token
	dbra	d3,.wait_token
	cmp.l	$4BA.w,d4
	bhi.s	.wait_chunk
	bra	.cap_fail_cs

.got_token:
	lea	WS_CSD_BUF(a6),a3
	moveq	#15,d3
.read_csd:
	bsr	spi_recv_byte
	move.b	d0,(a3)+
	dbra	d3,.read_csd

	bsr	spi_recv_byte			; CRC byte 1
	bsr	spi_recv_byte			; CRC byte 2
	bsr	spi_cs_high
	bsr	spi_recv_byte			; 8 release clocks

	lea	WS_CSD_BUF(a6),a0
	move.b	(a0),d0
	andi.b	#$C0,d0
	cmpi.b	#$40,d0				; CSD v2.0 (SDHC)?
	bne.s	.csd_v1

	; CSD v2: sectors = (C_SIZE + 1) * 1024
	moveq	#0,d0
	move.b	7(a0),d0
	andi.b	#$3F,d0
	swap	d0
	moveq	#0,d1
	move.b	8(a0),d1
	lsl.w	#8,d1
	move.b	9(a0),d1
	or.l	d1,d0
	addq.l	#1,d0
	lsl.l	#8,d0
	lsl.l	#2,d0
	movem.l	(a7)+,d1-d5/a0-a3
	rts

.csd_v1:
	moveq	#0,d1
	move.b	6(a0),d1
	andi.w	#$03,d1
	lsl.w	#8,d1
	lsl.w	#2,d1
	moveq	#0,d2
	move.b	7(a0),d2
	lsl.w	#2,d2
	or.w	d2,d1
	moveq	#0,d2
	move.b	8(a0),d2
	lsr.b	#6,d2
	or.w	d2,d1
	addq.l	#1,d1				; C_SIZE + 1

	moveq	#0,d2
	move.b	9(a0),d2
	andi.b	#$03,d2
	add.b	d2,d2
	move.b	10(a0),d3
	lsr.b	#7,d3
	or.b	d3,d2
	addq.b	#2,d2				; C_SIZE_MULT + 2

	move.b	5(a0),d3
	andi.b	#$0F,d3				; READ_BL_LEN
	add.b	d3,d2
	subi.b	#9,d2
	move.l	d1,d0
	lsl.l	d2,d0
	movem.l	(a7)+,d1-d5/a0-a3
	rts

.cap_fail_cs:
	bsr	spi_cs_high
	bsr	spi_recv_byte
.cap_fail:
	moveq	#0,d0
	movem.l	(a7)+,d1-d5/a0-a3
	rts

;----------------------------------------
; CheckBPB: Validates boot sector and extracts BPB
;----------------------------------------
CheckBPB:
	movem.l	d1-d7/a0-a5,-(a7)
	tst.b	WS_BOOT_VERBOSE(a6)
	beq.s	.no_bpb_msg
	lea	MsgBPB(pc),a0
	bsr	PrintMsg
.no_bpb_msg:

	lea	WS_DATA(a6),a1

	lea	mbr_magic_word_w(a1),a0
	bsr	LE_2_BE_W
	cmpi.w	#$AA55,d0
	bne	.BPBfail

	; Compute partition index 0..3 from a4 -> WS_PART_INFO(a6) pointer a3
	move.l	a4,d0
	lea	WS_TOS_BPB(a6),a3
	sub.l	a3,d0
	divu.w	#bpb_size_b,d0
	ext.l	d0
	lsl.l	#5,d0
	lea	WS_PART_INFO(a6),a3
	adda.l	d0,a3

	lea	bpb_bytesPerSector_w(a1),a0
	bsr	LE_2_BE_W
	cmpi.w	#512,d0
	bne	.BPBfail

	moveq	#0,d3
	move.b	bpb_sectorsPerCluster_b(a1),d3	; d3 = clsiz_phys
	beq	.BPBfail
	cmpi.w	#64,d3
	bhi	.BPBfail
	move.w	d3,d1
	subq.w	#1,d1
	and.w	d3,d1
	bne	.BPBfail

	moveq	#0,d0
	move.b	bpb_fatCount_b(a1),d0	; fat_count (1 or 2)
	beq	.BPBfail
	cmpi.w	#2,d0
	bhi	.BPBfail
	movea.w	d0,a5			; a5 = fat_count

	moveq	#0,d0
	lea	bpb_rootDirEntryCount_w(a1),a0
	bsr	LE_2_BE_W
	tst.w	d0
	beq	.BPBfail
	lsl.l	#5,d0
	addi.l	#511,d0
	moveq	#9,d1
	lsr.l	d1,d0
	move.w	d0,d5			; d5 = rdlen_phys

	lea	bpb_sectorsPerFat16_w(a1),a0
	bsr	LE_2_BE_W
	tst.w	d0
	beq	.BPBfail
	move.w	d0,d6			; d6 = fsiz_phys

	lea	bpb_reservedSectorCount_w(a1),a0
	bsr	LE_2_BE_W
	tst.w	d0
	beq	.BPBfail
	move.w	d0,d7			; d7 = resvd_phys

	moveq	#0,d0
	lea	bpb_totalSectors16_w(a1),a0
	bsr	LE_2_BE_W
	tst.w	d0
	bne.s	.tsect16
	lea	bpb_totalSectors32_l(a1),a0
	bsr	LE_2_BE_L
.tsect16:
	move.l	d0,d4			; d4 = total_phys

	; data_off_phys = resvd_phys + fat_count * fsiz_phys + rdlen_phys
	move.w	a5,d2
	mulu.w	d6,d2
	add.w	d7,d2
	add.w	d5,d2
	ext.l	d2
	move.l	d2,p_data_off_l(a3)

	move.l	d4,d0
	sub.l	d2,d0
	bls	.BPBfail

	move.l	d3,-(a7)
	move.w	d3,d1
	bsr	DivU32ByPowerOfTwo
	move.l	(a7)+,d3

	cmpi.l	#MAX_FAT16_CLUSTERS,d0
	ble.s	.checkFAT16

	lea	MsgF32(pc),a0
	bra	.fail

.checkFAT16:
	move.l	d0,d4			; d4 = numcl

	move.w	WS_MAX_LOG_SCALE(a6),d2
	cmp.w	d3,d2
	bls.s	.cap_ok
	move.w	d3,d2
.cap_ok:
	move.w	d2,-(a7)
	moveq	#1,d0			; S
	moveq	#0,d1			; shift

.try_scale:
	bsr	.compute_scaled_layout
	tst.b	WS_IS_EMUTOS(a6)
	bne.s	.scale_chosen
	cmpi.l	#32760,d2
	bls.s	.scale_chosen
	add.w	d0,d0
	addq.w	#1,d1
	cmp.w	(a7),d0
	bls.s	.try_scale

	lsr.w	#1,d0
	subq.w	#1,d1
	bsr	.compute_scaled_layout
	cmpi.l	#65530,d2
	bls.s	.scale_chosen
	addq.l	#2,a7
	bra	.BPBfail

.scale_chosen:
	addq.l	#2,a7
	move.w	d0,p_scale_w(a3)
	move.w	d1,p_shift_w(a3)

	cmpi.w	#1,d0
	bne.s	.build_scaled
	move.w	d7,d2
	move.w	d6,-(a7)
	move.w	d5,-(a7)
	bra.s	.fill_structs
.build_scaled:
	move.w	d0,d2
	subq.w	#1,d2
	moveq	#0,d0
	move.w	d6,d0
	add.w	d2,d0
	lsr.w	d1,d0
	move.w	d0,-(a7)
	moveq	#0,d0
	move.w	d5,d0
	add.w	d2,d0
	lsr.w	d1,d0
	move.w	d0,-(a7)
	moveq	#1,d2

.fill_structs:
	movea.l	a4,a2

	move.w	#512,d0
	lsl.w	d1,d0
	move.w	d0,(a2)+

	move.w	d3,d0
	lsr.w	d1,d0
	move.w	d0,(a2)+

	move.w	d3,d0
	moveq	#9,d1
	lsl.w	d1,d0
	move.w	d0,(a2)+

	move.w	(a7),d0
	move.w	d0,(a2)+

	move.w	2(a7),d1
	move.w	d1,(a2)+

	cmpa.w	#2,a5
	bne.s	.one_fat_rec
	add.w	d1,d2
.one_fat_rec:
	move.w	d2,(a2)+
	moveq	#0,d0
	move.w	d2,d0
	move.l	d0,p_l_fat2_l(a3)

	add.w	d1,d2
	moveq	#0,d0
	move.w	d2,d0
	move.l	d0,p_l_root_l(a3)

	add.w	(a7),d2
	move.w	d2,(a2)+
	moveq	#0,d0
	move.w	d2,d0
	move.l	d0,p_l_data_l(a3)

	addq.l	#4,a7

	move.w	d4,(a2)+
	lea	MsgF16(pc),a0
	moveq	#1,d1
	cmpi.l	#MAX_FAT12_CLUSTERS,d4
	bgt.s	.FAT16
	lea	MsgF12(pc),a0
	moveq	#0,d1
.FAT16:
	cmpa.w	#1,a5
	bne.s	.flags_done
	ori.w	#2,d1
.flags_done:
	move.w	d1,(a2)

	move.w	d7,p_fat1_off_w(a3)
	move.w	d7,d0
	add.w	d6,d0
	move.w	d0,p_fat1_end_w(a3)
	cmpa.w	#2,a5
	beq.s	.two_fats_phys
	move.w	d7,p_fat2_off_w(a3)
	move.w	d0,p_fat2_end_w(a3)
	bra.s	.root_phys
.two_fats_phys:
	move.w	d0,p_fat2_off_w(a3)
	add.w	d6,d0
	move.w	d0,p_fat2_end_w(a3)
.root_phys:
	move.w	d0,p_root_off_w(a3)
	add.w	d5,d0
	move.w	d0,p_root_end_w(a3)

	tst.b	WS_BOOT_VERBOSE(a6)
	beq.s	.no_fmsg
	bsr	PrintMsg
.no_fmsg:
	movem.l	(a7)+,d1-d7/a0-a5
	moveq	#1,d0
	rts

.BPBfail:
	lea	MsgErr(pc),a0
.fail:
	tst.b	WS_BOOT_VERBOSE(a6)
	beq.s	.no_emsg
	bsr	PrintMsg
.no_emsg:
	movem.l	(a7)+,d1-d7/a0-a5
	moveq	#0,d0
	rts

.compute_scaled_layout:
	movem.l	d0-d1/d3,-(a7)
	cmpi.w	#1,d0
	bne.s	.csl_scaled
	move.l	p_data_off_l(a3),d2
	bra.s	.csl_data
.csl_scaled:
	move.w	d0,d3
	subq.w	#1,d3
	moveq	#0,d2
	move.w	d6,d2
	add.w	d3,d2
	lsr.w	d1,d2
	cmpa.w	#2,a5
	bne.s	.csl_onefat
	add.w	d2,d2
.csl_onefat:
	addq.w	#1,d2
	moveq	#0,d0
	move.w	d5,d0
	add.w	d3,d0
	lsr.w	d1,d0
	add.l	d0,d2
	move.l	8(a7),d3
.csl_data:
	move.w	d3,d0
	lsr.w	d1,d0
	mulu.w	d4,d0
	add.l	d0,d2
	movem.l	(a7)+,d0-d1/d3
	rts

;====================================================================
; Low-Level SPI Bit-Bang Routines
;====================================================================

spi_initialise:
spi_cs_high:
	move.w	#JOY_SPI_CS_HIGH,d0
	move.w	d0,WS_SPI_STATUS(a6)
	or.w	#JOY_SPI_SCK_LOW|JOY_SPI_DATA_1,d0
	move.w	d0,JOY_ADRS_OUTPUT
	rts

spi_lines_low:
	; Keep bus in standard SPI idle (CS=HIGH, MOSI=HIGH, SCK=LOW)
	bra.s	spi_cs_high

spi_cs_low:
	move.w	#JOY_SPI_CS_LOW,d0
	move.w	d0,WS_SPI_STATUS(a6)
	or.w	#JOY_SPI_SCK_LOW|JOY_SPI_DATA_1,d0
	move.w	d0,JOY_ADRS_OUTPUT
	rts

spi_wake:
	bsr	spi_cs_high
	bsr	spi_recv_byte
	bra	spi_cs_low

spi_send_buffer:
	subq.w	#1,d0
	bpl.s	.ok
	rts
.ok:
	move.w	d3,-(a7)
	move.w	d4,-(a7)
	lea	JOY_ADRS_OUTPUT,a1
	move.w	WS_SPI_STATUS(a6),d1
	lsr.w	#1,d1
	move.w	#JOY_SPI_SCK_HIGH,d2
.nextbyte:
	move.b	(a0)+,d4
	roxl.b	#1,d4
	REPT	8
	move.w	d1,d3
	roxl.w	#1,d3
	move.w	d3,(a1)
	or.w	d2,d3
	roxl.b	#1,d4
	move.w	d3,(a1)
	ENDR
	dbra	d0,.nextbyte

	add.w	d1,d1
	ori.w	#JOY_SPI_DATA_1,d1
	move.w	d1,(a1)

	move.w	(a7)+,d4
	move.w	(a7)+,d3
	rts

spi_recv_byte:
	moveq	#0,d0
	lea	JOY_ADRS_OUTPUT,a0
	lea	JOY_ADRS_INPUT_b,a1
	lea	ReverseByteTable(pc),a2
	move.w	WS_SPI_STATUS(a6),d1
	move.w	d1,d2
	or.w	#JOY_SPI_SCK_HIGH|JOY_SPI_DATA_1,d1
	or.w	#JOY_SPI_SCK_LOW|JOY_SPI_DATA_1,d2
	REPT	8
	move.w	d1,(a0)
	move.b	(a1),d0
	move.w	d2,(a0)
	ror.w	#1,d0
	ENDR
	lsr.w	#8,d0
	move.b	(a2,d0.w),d0
	rts

spi_fast_recv_block:
	lea	JOY_ADRS_OUTPUT,a1
	lea	JOY_ADRS_INPUT_b,a2
	lea	ReverseByteTable(pc),a3
	move.w	WS_SPI_STATUS(a6),d1
	move.w	d1,d2
	or.w	#JOY_SPI_SCK_HIGH|JOY_SPI_DATA_1,d1
	or.w	#JOY_SPI_SCK_LOW|JOY_SPI_DATA_1,d2
.nextblock:
	move.l	$4BA.w,d0
	addi.l	#100,d0				; 500 ms deadline (SDHC T_NAC max 100 ms)
.retry_chunk:
	moveq	#63,d4				; poll _hz_200 every 64 bytes
.retry:
	REPT	8
	move.w	d1,(a1)
	move.b	(a2),d3
	move.w	d2,(a1)
	ror.w	#1,d3
	ENDR
	lsr.w	#8,d3
	cmpi.b	#$FF,d3
	bne.s	.notbusy
	dbra	d4,.retry
	cmp.l	$4BA.w,d0
	bhi.s	.retry_chunk
	bra	.out
.notbusy:
	cmpi.b	#$7F,d3				; $FE reversed
	bne	.out
	move.w	#512-1,d4
.nextbyte:
	REPT	8
	move.w	d1,(a1)
	move.b	(a2),d3
	move.w	d2,(a1)
	ror.w	#1,d3
	ENDR
	lsr.w	#8,d3
	move.b	(a3,d3.w),(a0)+
	dbra	d4,.nextbyte
	REPT	8*2
	move.w	d1,(a1)
	move.w	d2,(a1)
	ENDR
	moveq	#0,d0
	rts
.out:
	moveq	#-1,d0
	rts

SD_BuildCmd:
	lea	WS_CMD_BUFFER(a6),a1
	move.b	(a0),(a1)+
	rol.l	#8,d2
	move.b	d2,(a1)+
	rol.l	#8,d2
	move.b	d2,(a1)+
	rol.l	#8,d2
	move.b	d2,(a1)+
	rol.l	#8,d2
	move.b	d2,(a1)+
	move.b	5(a0),(a1)
	lea	WS_CMD_BUFFER(a6),a0
	moveq	#6,d0
	rts

SD_waitNotBusy:
	movem.l	d0-d3/a0-a2,-(a7)
	move.l	$4BA.w,d3
	addi.l	#350,d3				; 1.75 s deadline (covers SDHC AU erase/GC stalls)
.retry:
	bsr	spi_recv_byte
	cmpi.b	#$FF,d0
	beq.s	.ok
	cmp.l	$4BA.w,d3
	bhi.s	.retry
	movem.l	(a7)+,d0-d3/a0-a2
	move.w	#0,CCR				; Z=0: still busy
	rts
.ok:
	movem.l	(a7)+,d0-d3/a0-a2
	move.w	#4,CCR				; Z=1: ready
	rts

SD_cardCommand_NoWait:
	bsr	spi_send_buffer
	move.w	#500,d3				; generous response poll (up to 500 bytes)
.retry:
	bsr	spi_recv_byte
	btst	#7,d0
	beq.s	.ok
	subq.w	#1,d3
	bne.s	.retry
.ok:
	rts

SD_cardCommand:
	bsr	SD_waitNotBusy
	bne.s	.busy
	bra.s	SD_cardCommand_NoWait
.busy:
	moveq	#-1,d0
	rts

SD_InitCmd:
	movem.l	d0/a0,-(a7)
	bsr	spi_cs_high
	bsr	spi_recv_byte
	bsr	spi_cs_low
	movem.l	(a7)+,d0/a0
	bra.s	SD_cardCommand

;----------------------------------------
; ROM_SD_ReadData: Reads d1.w sectors starting at d0.l into a0
;----------------------------------------
ROM_SD_ReadData:
	tst.b	WS_SD_TYPE(a6)
	beq.s	.read_unmounted
	tst.w	d1
	bgt.s	.do_read
	moveq	#0,d0
	rts
.read_unmounted:
	moveq	#-1,d0
	rts
.do_read:
	movem.l	d3-d7/a2-a4,-(a7)
	move.l	a0,a4
	move.w	d1,d5
	move.l	d0,d6
.nextblockk:
	moveq	#2,d7				; up to 3 attempts per sector
.read_retry:
	bsr	spi_wake
	move.l	d6,d2
	cmpi.b	#3,WS_SD_TYPE(a6)
	beq.s	.is_sdhc
	lsl.l	#8,d2
	add.l	d2,d2
.is_sdhc:
	lea	CMD_READ_SINGLE_BLOCK(pc),a0
	bsr	SD_BuildCmd
	bsr	SD_cardCommand
	tst.b	d0
	bne.s	.read_err
	move.l	a4,a0
	bsr	spi_fast_recv_block
	tst.l	d0
	beq.s	.read_ok
.read_err:
	bsr	spi_cs_high
	bsr	spi_recv_byte
	dbra	d7,.read_retry
	bra.s	.fail
.read_ok:
	lea	512(a4),a4
	addq.l	#1,d6
	subq.w	#1,d5
	bne.s	.nextblockk
	bsr	spi_cs_high
	bsr	spi_recv_byte
	moveq	#0,d0
	movem.l	(a7)+,d3-d7/a2-a4
	rts
.fail:
	bsr	spi_cs_high
	bsr	spi_recv_byte
	moveq	#-1,d0
	movem.l	(a7)+,d3-d7/a2-a4
	rts

;----------------------------------------
; ROM_SD_WriteData: Writes d1.w sectors starting at d0.l from a0
;----------------------------------------
ROM_SD_WriteData:
	tst.b	WS_SD_TYPE(a6)
	beq.s	.write_unmounted
	tst.w	d1
	bgt.s	.do_write
	moveq	#0,d0
	rts
.write_unmounted:
	moveq	#-1,d0
	rts
.do_write:
	movem.l	d3-d7/a2-a4,-(a7)
	move.l	a0,a4
	move.w	d1,d5
	move.l	d0,d6
.nextblockk:
	moveq	#2,d7				; up to 3 attempts per sector
.write_retry:
	bsr	spi_wake
	move.l	d6,d2
	cmpi.b	#3,WS_SD_TYPE(a6)
	beq.s	.is_sdhc
	lsl.l	#8,d2
	add.l	d2,d2
.is_sdhc:
	lea	CMD_WRITE_BLOCK(pc),a0
	bsr	SD_BuildCmd
	bsr	SD_cardCommand
	tst.b	d0
	bne.s	.write_err
	bsr	spi_recv_byte
	lea	WRITE_DATA_START(pc),a0
	moveq	#1,d0
	bsr	spi_send_buffer
	move.l	a4,a0
	move.w	#512,d0
	bsr	spi_send_buffer
	lea	CMD_INIT(pc),a0
	moveq	#2,d0
	bsr	spi_send_buffer
	bsr	spi_recv_byte
	andi.b	#DATA_RES_MASK,d0
	cmpi.b	#DATA_RES_ACCEPTED,d0
	bne.s	.write_err
	bsr	SD_waitNotBusy
	beq.s	.write_ok
.write_err:
	bsr	spi_cs_high
	bsr	spi_recv_byte
	dbra	d7,.write_retry
	bra.s	.fail
.write_ok:
	lea	512(a4),a4
	addq.l	#1,d6
	subq.w	#1,d5
	bne.s	.nextblockk
	bsr	spi_cs_high
	bsr	spi_recv_byte
	moveq	#0,d0
	movem.l	(a7)+,d3-d7/a2-a4
	rts
.fail:
	bsr	spi_cs_high
	bsr	spi_recv_byte
	moveq	#-1,d0
	movem.l	(a7)+,d3-d7/a2-a4
	rts

;----------------------------------------
; ROM_SD_Init: Hardware SPI initialization sequence
;----------------------------------------
ROM_SD_Init:
	movem.l	d3-d5/a2,-(a7)

	; 1. Power stabilization & pin settle (standard SPI idle per SD spec)
	bsr	spi_cs_high
	moveq	#50,d0				; 250 ms power-up settle per SD spec
	bsr	Delay

	; 3. Send 160 init clocks with CS high
	lea	CMD_INIT(pc),a0
	moveq	#10,d0				; 80 clocks
	bsr	spi_send_buffer
	lea	CMD_INIT(pc),a0
	moveq	#10,d0				; 80 clocks (160 total)
	bsr	spi_send_buffer
	moveq	#2,d0				; 10 ms settle
	bsr	Delay

	; 4. CMD0 Phase: Switch card into SPI mode
	moveq	#9,d3				; up to 10 outer passes
.cmd0_outer:
	bsr	spi_cs_high
	moveq	#2,d0
	lea	CMD_INIT(pc),a0
	bsr	spi_send_buffer			; 16 clocks with CS high

	bsr	spi_cs_low			; Assert CS LOW
	moveq	#2,d0
	lea	CMD_INIT(pc),a0
	bsr	spi_send_buffer			; 16 clocks with CS LOW before CMD0

	; Inner loop: send CMD0 with CS held continuously LOW
	moveq	#31,d4				; 32 inner attempts
.cmd0_inner:
	moveq	#6,d0
	lea	CMD_GO_IDLE_STATE(pc),a0
	bsr	SD_cardCommand_NoWait
	move.b	d0,WS_SD_LAST_R1(a6)
	cmpi.b	#1,d0				; R1_IDLE_STATE?
	beq.s	.cmd0_ok

	bsr	spi_recv_byte			; 8 clocks with CS LOW before retry
	dbra	d4,.cmd0_inner

	bsr	spi_cs_high
	bsr	spi_recv_byte
	moveq	#2,d0				; 10 ms settle
	bsr	Delay
	dbra	d3,.cmd0_outer

	; All CMD0 attempts failed
	move.b	#ERR_CMD0,WS_SD_ERR(a6)
	bra	.error

.cmd0_ok:
	bsr	spi_cs_high
	bsr	spi_recv_byte

	; 5. CMD8 Phase: Check voltage and card version
	move.b	#1,WS_SD_TYPE(a6)		; Assume SD1 until CMD8 says otherwise
	moveq	#0,d5				; ACMD41 arg for SD1 ($00000000)
	moveq	#6,d0
	lea	CMD_SEND_IF_COND(pc),a0
	bsr	SD_InitCmd
	tst.b	d0
	bpl.s	.r1_ok
	move.b	#ERR_CMD8,WS_SD_ERR(a6)
	bra	.error
.r1_ok:
	btst	#2,d0				; R1_ILLEGAL_COMMAND -> SD1
	bne.s	.sd_type

	move.b	#2,WS_SD_TYPE(a6)		; SD2
	move.l	#$40000000,d5			; ACMD41 arg with HCS
	bsr	spi_recv_byte
	bsr	spi_recv_byte
	bsr	spi_recv_byte
	bsr	spi_recv_byte
	cmpi.b	#$AA,d0				; Check pattern
	beq.s	.sd_type
	move.b	#ERR_CMD8,WS_SD_ERR(a6)
	bra	.error

.sd_type:
	bsr	spi_cs_high
	bsr	spi_recv_byte

	; 6. ACMD41 Phase: Initialize card & wait until ready
	move.l	$4BA.w,d3
	addi.l	#400,d3				; 2.0 second deadline
.acmd41_loop:
	moveq	#6,d0
	lea	CMD_APP_CMD(pc),a0
	bsr	SD_InitCmd
	cmpi.b	#1,d0
	bgt.s	.acmd41_err

	move.l	d5,d2
	lea	ACMD_SD_SEND_OP_COND(pc),a0
	bsr	SD_BuildCmd
	bsr	SD_cardCommand
	tst.b	d0
	beq.s	.acmd41_ok
	cmpi.b	#1,d0
	bne.s	.acmd41_err

	moveq	#2,d0				; 10 ms
	bsr	Delay
	cmp.l	$4BA.w,d3
	bhi.s	.acmd41_loop

.acmd41_err:
	move.b	#ERR_ACMD41,WS_SD_ERR(a6)
	bra.s	.error

.acmd41_ok:
	cmpi.b	#2,WS_SD_TYPE(a6)
	bne.s	.noOCR

	; 7. CMD58 Phase: Read OCR to determine if SDHC
	moveq	#0,d2
	lea	CMD_READ_OCR(pc),a0
	bsr	SD_BuildCmd
	bsr	SD_InitCmd
	tst.b	d0
	beq.s	.ocr_ok
	move.b	#ERR_CMD58,WS_SD_ERR(a6)
	bra.s	.error
.ocr_ok:
	bsr	spi_recv_byte			; OCR byte 1: busy|CCS
	andi.b	#$C0,d0
	cmpi.b	#$C0,d0				; Both Busy and CCS bits set?
	bne.s	.noSDHC
	move.b	#3,WS_SD_TYPE(a6)		; SDHC (block-addressed)
.noSDHC:
	bsr	spi_recv_byte
	bsr	spi_recv_byte
	bsr	spi_recv_byte
.noOCR:
	bsr	spi_cs_high
	bsr	spi_recv_byte
	moveq	#0,d0				; OK
	movem.l	(a7)+,d3-d5/a2
	rts

.error:
	bsr	spi_cs_high
	bsr	spi_recv_byte
	clr.b	WS_SD_TYPE(a6)
	moveq	#1,d0				; Error
	movem.l	(a7)+,d3-d5/a2
	rts

;====================================================================
; BIOS Vector Handlers (called with a6 = RAM workspace base)
;====================================================================

ROM_hdv_bpb:
	cmp.w	#0,4(a7)			; Floppy A:?
	beq.s	.chain
	cmp.w	#1,4(a7)			; Floppy B:?
	beq.s	.chain

	lea	WS_SD_DRIVE(a6),a0
	lea	WS_TOS_BPB(a6),a1
	lea	WS_SD_MEDIACH_FLAG(a6),a2
	moveq	#mbr_n_partitions-1,d1
.next:
	move.w	(a0)+,d0
	cmp.w	4(a7),d0
	beq.s	.ok
	lea	bpb_size_b(a1),a1
	addq.l	#1,a2
	dbra	d1,.next

.chain:
	jmp	WS_OLD_HDV_BPB(a6)

.ok:
	clr.b	(a2)
	move.l	a1,d0
	rts

ROM_hdv_rw:
	cmp.w	#0,14(a7)			; Floppy A:?
	beq.s	.chain
	cmp.w	#1,14(a7)			; Floppy B:?
	beq.s	.chain

	lea	WS_SD_DRIVE(a6),a0
	lea	WS_SD_FIRST_SECTOR(a6),a1
	lea	WS_PART_INFO(a6),a2
	moveq	#0,d1				; slot index 0..3 (preserve caller a3)
.next:
	move.w	(a0)+,d0
	cmp.w	14(a7),d0
	beq.s	.DevOK
	addq.l	#4,a1
	adda.w	#PART_INFO_SIZE,a2
	addq.w	#1,d1
	cmpi.w	#mbr_n_partitions,d1
	blo.s	.next

.chain:
	jmp	WS_OLD_HDV_RW(a6)

.DevOK:
	lea	WS_SD_MEDIACH_FLAG(a6),a0
	tst.l	6(a7)
	bne.s	.has_buf
	move.b	11(a7),(a0,d1.w)
	bra.w	.mediach_noop
.has_buf:
	btst.b	#1,5(a7)
	bne.s	.chk_ok
	tst.b	(a0,d1.w)
	beq.s	.chk_ok
	moveq	#-14,d0				; E_CHNG
	rts
.chk_ok:
	move.l	6(a7),a0
	move.w	10(a7),d1
	ble.w	.mediach_noop
	moveq	#0,d0
	move.w	12(a7),d0
	cmpi.w	#-1,d0
	bne.s	.ok
	move.l	16(a7),d0
.ok:
	cmpi.w	#1,p_scale_w(a2)
	bne.s	.scaled_rw
	add.l	(a1),d0
	btst.b	#0,5(a7)
	bne.s	.write
	bsr	ROM_SD_ReadData
	tst.l	d0
	beq.s	.done
	moveq	#-11,d0				; EREADF
	rts
.write:
	bsr	ROM_SD_WriteData
	tst.l	d0
	beq.s	.done
	moveq	#-10,d0				; EWRITF
.done:
	rts

.scaled_rw:
	movem.l	d3-d7/a3-a5,-(a7)
	btst.b	#0,5+32(a7)
	sne	d4
	move.w	d1,d5
	move.l	d0,d7
	movea.l	(a1),a3
	movea.l	a0,a4
	move.w	p_shift_w(a2),d2
	move.l	#512,d6
	lsl.l	d2,d6

.srw_loop:
	cmp.l	p_l_data_l(a2),d7
	bcs.s	.srw_meta

.srw_bulk_loop:
	move.l	d7,d0
	sub.l	p_l_data_l(a2),d0
	move.w	p_shift_w(a2),d2
	lsl.l	d2,d0
	add.l	p_data_off_l(a2),d0
	add.l	a3,d0
	move.w	d5,d3
	cmpi.w	#256,d3
	bls.s	.bulk_cnt_ok
	move.w	#256,d3
.bulk_cnt_ok:
	move.w	d3,d1
	lsl.w	d2,d1
	movea.l	a4,a0
	tst.b	d4
	bne.s	.srw_bulk_wr
	bsr	ROM_SD_ReadData
	tst.l	d0
	bne	.srw_read_err
	bra.s	.srw_bulk_next
.srw_bulk_wr:
	bsr	ROM_SD_WriteData
	tst.l	d0
	bne	.srw_write_err
.srw_bulk_next:
	sub.w	d3,d5
	beq	.srw_ok
	moveq	#0,d0
	move.w	d3,d0
	add.l	d0,d7
	move.w	p_shift_w(a2),d2
	addi.w	#9,d2
	lsl.l	d2,d0
	adda.l	d0,a4
	bra.s	.srw_bulk_loop

.srw_meta:
	move.w	p_shift_w(a2),d2
	tst.l	d7
	bne.s	.not_boot
	moveq	#0,d0
	moveq	#0,d1
	move.w	p_fat1_off_w(a2),d1
	bra.s	.meta_xfer
.not_boot:
	cmp.l	p_l_fat2_l(a2),d7
	bcc.s	.not_fat1
	move.l	d7,d0
	subq.l	#1,d0
	lsl.l	d2,d0
	moveq	#0,d1
	move.w	p_fat1_off_w(a2),d1
	add.l	d1,d0
	move.w	p_fat1_end_w(a2),d1
	bra.s	.meta_xfer
.not_fat1:
	cmp.l	p_l_root_l(a2),d7
	bcc.s	.is_root
	move.l	d7,d0
	sub.l	p_l_fat2_l(a2),d0
	lsl.l	d2,d0
	moveq	#0,d1
	move.w	p_fat2_off_w(a2),d1
	add.l	d1,d0
	move.w	p_fat2_end_w(a2),d1
	bra.s	.meta_xfer
.is_root:
	move.l	d7,d0
	sub.l	p_l_root_l(a2),d0
	lsl.l	d2,d0
	moveq	#0,d1
	move.w	p_root_off_w(a2),d1
	add.l	d1,d0
	move.w	p_root_end_w(a2),d1

.meta_xfer:
	sub.l	d0,d1
	bgt.s	.avail_pos
	moveq	#0,d1
.avail_pos:
	moveq	#0,d3
	move.w	p_scale_w(a2),d3
	cmp.l	d3,d1
	bls.s	.cnt_clamped
	move.l	d3,d1
.cnt_clamped:
	add.l	a3,d0
	movea.l	a4,a0
	tst.b	d4
	bne.s	.meta_write

	tst.w	d1
	beq.s	.meta_pad
	movem.l	d1/d3/d7,-(a7)
	bsr	ROM_SD_ReadData
	movem.l	(a7)+,d1/d3/d7
	tst.l	d0
	bne.s	.srw_read_err
.meta_pad:
	sub.w	d1,d3
	beq.s	.meta_next
	moveq	#9,d0
	lsl.l	d0,d1
	movea.l	a4,a0
	adda.l	d1,a0
	lsl.w	d0,d3
	subq.w	#1,d3
.pad_clr:
	clr.b	(a0)+
	dbra	d3,.pad_clr
	bra.s	.meta_next

.meta_write:
	tst.w	d1
	beq.s	.meta_next
	move.l	d7,-(a7)
	bsr	ROM_SD_WriteData
	move.l	(a7)+,d7
	tst.l	d0
	bne.s	.srw_write_err

.meta_next:
	adda.l	d6,a4
	addq.l	#1,d7
	subq.w	#1,d5
	bne	.srw_loop

.srw_ok:
	moveq	#0,d0
	movem.l	(a7)+,d3-d7/a3-a5
	rts
.srw_read_err:
	moveq	#-11,d0				; EREADF
	movem.l	(a7)+,d3-d7/a3-a5
	rts
.srw_write_err:
	moveq	#-10,d0				; EWRITF
	movem.l	(a7)+,d3-d7/a3-a5
	rts
.mediach_noop:
	moveq	#0,d0
	rts

ROM_hdv_mediach:
	cmp.w	#0,4(a7)			; Floppy A:?
	beq.s	.chain
	cmp.w	#1,4(a7)			; Floppy B:?
	beq.s	.chain

	lea	WS_SD_DRIVE(a6),a0
	lea	WS_SD_MEDIACH_FLAG(a6),a1
	moveq	#mbr_n_partitions-1,d1
.next:
	move.w	(a0)+,d0
	cmp.w	4(a7),d0
	beq.s	.ok
	addq.l	#1,a1
	dbra	d1,.next

.chain:
	jmp	WS_OLD_HDV_MEDIACH(a6)

.ok:
	moveq	#0,d0
	move.b	(a1),d0
	rts

;====================================================================
; Utilities
;====================================================================

PrintMsg:
	move.l	a0,-(a7)
	move.w	#$09,-(a7)			; Cconws
	trap	#1
	addq.l	#6,a7
	rts

Delay:
	move.w	sr,-(a7)
	andi.w	#$F8FF,sr			; Ensure interrupts unmasked (IPL=0)
	add.l	$4BA.w,d0
.w:	cmp.l	$4BA.w,d0
	bhi.s	.w
	move.w	(a7)+,sr
	rts

LE_2_BE_W:
	move.b	1(a0),d0
	lsl.w	#8,d0
	move.b	(a0),d0
	rts

LE_2_BE_L:
	addq.l	#4,a0
	move.b	-(a0),d0
	lsl.w	#8,d0
	move.b	-(a0),d0
	swap	d0
	move.b	-(a0),d0
	lsl.w	#8,d0
	move.b	-(a0),d0
	rts

DivU32ByPowerOfTwo:
	moveq	#0,d2
	moveq	#1,d3
.again:
	cmp.w	d1,d3
	bge.s	.found
	addq.w	#1,d2
	add.w	d3,d3
	bne.s	.again
.found:
	lsr.l	d2,d0
	rts

;----------------------------------------
; CheckHardwarePresence:
; Tests if Extended Joystick Port A ($FF9202) exists without causing a crash.
; Returns d0 = 1 if present (STe/Mega STe/Falcon), 0 if absent (plain ST).
;----------------------------------------
CheckHardwarePresence:
	; 1. Check Cookie Jar (_MCH cookie)
	move.l	$5A0.w,d0
	beq.s	.probe_bus		; No cookie jar? Fallback to bus error probe
	move.l	d0,a0
.cookie_loop:
	move.l	(a0)+,d0		; Cookie ID
	beq.s	.probe_bus		; End of jar (0) -> fallback to probe
	move.l	(a0)+,d1		; Cookie Value
	cmpi.l	#"_MCH",d0
	bne.s	.cookie_loop

	; Found _MCH cookie! Upper word defines machine family:
	; 0=ST, 1=STE/Mega STE, 2=TT, 3=Falcon
	swap	d1
	tst.w	d1
	bne.s	.has_hw			; >0 is STE, Mega STE, TT, Falcon!
	moveq	#0,d0			; Plain ST (no extended joystick ports)
	rts

.probe_bus:
	; 2. Safe bus error probe for TOS without cookie jar
	; Hook bus error vector ($0008.w) temporarily using d6/d7 to preserve registers
	move.l	sp,d7			; Save SP across exception
	move.l	$0008.w,d6		; Save previous bus error vector
	move.l	#.probe_bus_err,$0008.w
	tst.w	JOY_ADRS_OUTPUT		; Test access to $FF9202
	move.l	d6,$0008.w		; Restore bus error vector
.has_hw:
	moveq	#1,d0			; Hardware present!
	rts

.probe_bus_err:
	move.l	d6,$0008.w		; Restore bus error vector
	move.l	d7,sp			; Discard bus error exception stack frame
	moveq	#0,d0			; Hardware absent!
	rts

;====================================================================
; Constant Lookup Tables & Command Templates (Stored in ROM)
;====================================================================

ReverseByteTable:
	dc.b	$00,$80,$40,$C0,$20,$A0,$60,$E0,$10,$90,$50,$D0,$30,$B0,$70,$F0
	dc.b	$08,$88,$48,$C8,$28,$A8,$68,$E8,$18,$98,$58,$D8,$38,$B8,$78,$F8
	dc.b	$04,$84,$44,$C4,$24,$A4,$64,$E4,$14,$94,$54,$D4,$34,$B4,$74,$F4
	dc.b	$0C,$8C,$4C,$CC,$2C,$AC,$6C,$EC,$1C,$9C,$5C,$DC,$3C,$BC,$7C,$FC
	dc.b	$02,$82,$42,$C2,$22,$A2,$62,$E2,$12,$92,$52,$D2,$32,$B2,$72,$F2
	dc.b	$0A,$8A,$4A,$CA,$2A,$AA,$6A,$EA,$1A,$9A,$5A,$DA,$3A,$BA,$7A,$FA
	dc.b	$06,$86,$46,$C6,$26,$A6,$66,$E6,$16,$96,$56,$D6,$36,$B6,$76,$F6
	dc.b	$0E,$8E,$4E,$CE,$2E,$AE,$6E,$EE,$1E,$9E,$5E,$DE,$3E,$BE,$7E,$FE
	dc.b	$01,$81,$41,$C1,$21,$A1,$61,$E1,$11,$91,$51,$D1,$31,$B1,$71,$F1
	dc.b	$09,$89,$49,$C9,$29,$A9,$69,$E9,$19,$99,$59,$D9,$39,$B9,$79,$F9
	dc.b	$05,$85,$45,$C5,$25,$A5,$65,$E5,$15,$95,$55,$D5,$35,$B5,$75,$F5
	dc.b	$0D,$8D,$4D,$CD,$2D,$AD,$6D,$ED,$1D,$9D,$5D,$DD,$3D,$BD,$7D,$FD
	dc.b	$03,$83,$43,$C3,$23,$A3,$63,$E3,$13,$93,$53,$D3,$33,$B3,$73,$F3
	dc.b	$0B,$8B,$4B,$CB,$2B,$AB,$6B,$EB,$1B,$9B,$5B,$DB,$3B,$BB,$7B,$FB
	dc.b	$07,$87,$47,$C7,$27,$A7,$67,$E7,$17,$97,$57,$D7,$37,$B7,$77,$F7
	dc.b	$0F,$8F,$4F,$CF,$2F,$AF,$6F,$EF,$1F,$9F,$5F,$DF,$3F,$BF,$7F,$FF

CMD_INIT:			dc.b	$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF
CMD_GO_IDLE_STATE:		dc.b	$40,$00,$00,$00,$00,$95
CMD_SEND_IF_COND:		dc.b	$48,$00,$00,$01,$AA,$87
CMD_SEND_CSD:			dc.b	$49,$00,$00,$00,$00,$FF
CMD_APP_CMD:			dc.b	$77,$00,$00,$00,$00,$FF
ACMD_SD_SEND_OP_COND:		dc.b	$69,$40,$00,$00,$00,$FF
CMD_READ_OCR:			dc.b	$7A,$00,$00,$00,$00,$FF
CMD_READ_SINGLE_BLOCK:		dc.b	$51,$00,$00,$00,$00,$FF
CMD_WRITE_BLOCK:		dc.b	$58,$00,$00,$00,$00,$FF
WRITE_DATA_START:		dc.b	$FE

;====================================================================
; Strings & Messages (Stored in ROM)
;====================================================================

MsgInit:
	dc.b	$0D,$0A,$1B,$70
	dc.b	"SDEXTJOY Boot Cartridge v1.9 (ROM)"
	dc.b	$0D,$0A,$1B,$71
	dc.b	"Original by Orion_ / Zerosquare",$0D,$0A
	dc.b	"Enhanced by Ninjabuffy [2026]",$0D,$0A
	dc.b	"SD Init: ",0

MsgOK:		dc.b	"OK",0
MsgErr:		dc.b	"Error",0
MsgMBR:		dc.b	"Reading MBR: ",0
MsgBPB:		dc.b	"Reading BPB: ",0
MsgF32:		dc.b	"Error: Not "
MsgF16:		dc.b	"FAT16",$0D,$0A,0
MsgF12:		dc.b	"FAT12",$0D,$0A,0
MsgHook:	dc.b	"Hooked BIOS Vectors",$0D,$0A,0

MsgCartRunBanner:
	dc.b	$1B,$45				; Clear screen
	dc.b	"========================================",$0D,$0A
	dc.b	"  SDEXTJOY Cartridge Boot Driver v1.9   ",$0D,$0A
	dc.b	"  Original by Orion_ / Zerosquare       ",$0D,$0A
	dc.b	"  Enhanced by Ninjabuffy [2026]         ",$0D,$0A
	dc.b	"========================================",$0D,$0A,$0D,$0A,0

MsgMountedDrives:
	dc.b	"Active Mounted Partitions: ",0

MsgDriveChar:
CharDrive:
	dc.b	"X: ",0

MsgNoPartActive:
	dc.b	"None (insert card and use SDMOUNT.ACC)",$0D,$0A,0

MsgNotActive:
	dc.b	"Driver not active or vectors unhooked.",$0D,$0A,0

MsgPressKey:
	dc.b	$0D,$0A,$0D,$0A,"Press any key to return to Desktop...",0

MsgNotSTE:
	dc.b	$0D,$0A,$1B,$70
	dc.b	"SDEXTJOY: Hardware Not Supported!"
	dc.b	$0D,$0A,$1B,$71
	dc.b	"Extended Joystick Port ($FF9202) not found.",$0D,$0A
	dc.b	"Driver requires Atari STe, Mega STe, or Falcon.",$0D,$0A,0

	even
CartCodeEnd:

