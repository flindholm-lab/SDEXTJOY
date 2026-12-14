;
; SDMOUNT.ACC - GEM Desk Accessory to Mount & Unmount SD Cards
; Supports 1-4 partitions dynamically and sends SH_WDRAW to refresh GEM Desktop.
; With driver v1.5+ the failure alert names the stage at which mounting failed.
;

INSTALL_MARKER	equ	$CEDBCEDB
AC_OPEN		equ	40
SH_WDRAW	equ	72

	section	text

Start:
	; Desk Accessories start with no basepage on stack; set our own internal stack
	lea	acc_stack_top,a7

	; Build the AES parameter block at runtime so the data section holds no
	; relocations (works around TOS-output relocation problems in old vasm)
	lea	aes_pb,a0
	move.l	#control,(a0)+
	move.l	#global,(a0)+
	move.l	#int_in,(a0)+
	move.l	#int_out,(a0)+
	move.l	#addr_in,(a0)+
	move.l	#addr_out,(a0)

	; 1. appl_init()
	move.w	#10,control
	clr.w	control+2
	move.w	#1,control+4
	clr.w	control+6
	clr.w	control+8
	bsr	aes_call
	move.w	int_out,ap_id

	; 2. menu_register(ap_id, "  SD Card Mount")
	move.w	#35,control
	move.w	#1,control+2
	move.w	#1,control+4
	move.w	#1,control+6
	clr.w	control+8
	move.w	ap_id,int_in
	move.l	#MenuTitle,addr_in
	bsr	aes_call
	move.w	int_out,menu_id

EventLoop:
	; 3. evnt_mesag(msg_buf)
	move.w	#23,control
	clr.w	control+2
	move.w	#1,control+4
	move.w	#1,control+6
	clr.w	control+8
	move.l	#msg_buf,addr_in
	bsr	aes_call

	cmpi.w	#AC_OPEN,msg_buf
	bne.s	EventLoop

	; Check if SD driver is installed via Supexec
	pea	SuCheckDriver(pc)
	move.w	#38,-(a7)		; Supexec
	trap	#14
	addq.l	#6,a7
	tst.l	d0
	bne.s	.driver_ok

	lea	AlertNoDriver,a0
	moveq	#1,d0
	bsr	form_alert
	bra.s	EventLoop

.driver_ok:
	bsr	BuildStatusAlert
	lea	AlertMainBuf,a0
	moveq	#1,d0
	bsr	form_alert

	cmpi.w	#1,d0			; Button 1: [Mount]
	beq.s	.do_mount
	cmpi.w	#2,d0			; Button 2: [Unmount]
	beq.s	.do_unmount
	bra.s	EventLoop		; Button 3: [Cancel]

.do_mount:
	pea	SuMount(pc)
	move.w	#38,-(a7)
	trap	#14
	addq.l	#6,a7
	tst.l	d0
	beq.s	.mount_err

	bsr	NotifyDesktopRefresh
	bsr	BuildMountedAlert
	lea	AlertMainBuf,a0
	moveq	#1,d0
	bsr	form_alert
	bra	EventLoop

.mount_err:
	bsr	BuildFailAlert
	lea	AlertMainBuf,a0
	moveq	#1,d0
	bsr	form_alert
	bra	EventLoop

.do_unmount:
	pea	SuUnmount(pc)
	move.w	#38,-(a7)
	trap	#14
	addq.l	#6,a7

	bsr	NotifyDesktopRefresh
	lea	AlertUnmounted,a0
	moveq	#1,d0
	bsr	form_alert
	bra	EventLoop

;----------------------------------------
; Supervisor Helper Routines (via XBIOS Supexec)
;----------------------------------------
SuCheckDriver:
	move.l	$472.w,a0
	cmpi.l	#INSTALL_MARKER,-10(a0)
	bne.s	.no_drv
	move.l	-14(a0),a1
	cmpi.l	#INSTALL_MARKER,(a1)
	bne.s	.no_drv
	move.l	a1,api_ptr
	moveq	#1,d0
	rts
.no_drv:
	moveq	#0,d0
	rts

SuMount:
	move.l	api_ptr,a0
	move.l	6(a0),a1		; SD_Mount
	jsr	(a1)
	rts

SuUnmount:
	move.l	api_ptr,a0
	move.l	10(a0),a1		; SD_Unmount
	jsr	(a1)
	rts

;----------------------------------------
; Build dynamic alert string showing currently mounted drives
;----------------------------------------
BuildStatusAlert:
	lea	AlertMainBuf,a0
	lea	StrPrefix,a1
	bsr	CopyStr

	move.l	api_ptr,a2
	move.l	26(a2),a2		; sd_drive array (4 words)
	moveq	#0,d3			; active count
	moveq	#3,d2
.drv_loop:
	move.w	(a2)+,d0
	bmi.s	.next_drv
	addq.w	#1,d3
	addi.b	#'A',d0
	move.b	d0,(a0)+
	move.b	#':',(a0)+
	move.b	#' ',(a0)+
.next_drv:
	dbra	d2,.drv_loop

	tst.w	d3
	bne.s	.has_drives
	lea	StrNone,a1
	bsr	CopyStr
.has_drives:
	lea	StrSuffix,a1
	bsr	CopyStr
	clr.b	(a0)
	rts

;----------------------------------------
; Build dynamic alert string showing mounted drives confirmation
;----------------------------------------
BuildMountedAlert:
	lea	AlertMainBuf,a0
	lea	StrMountPrefix,a1
	bsr	CopyStr

	move.l	api_ptr,a2
	move.l	26(a2),a2		; sd_drive array (4 words)
	moveq	#0,d3			; active count
	moveq	#3,d2
.drv_loop:
	move.w	(a2)+,d0
	bmi.s	.next_drv
	addq.w	#1,d3
	addi.b	#'A',d0
	move.b	d0,(a0)+
	move.b	#':',(a0)+
	move.b	#' ',(a0)+
.next_drv:
	dbra	d2,.drv_loop

	tst.w	d3
	bne.s	.has_drives
	lea	StrNone,a1
	bsr	CopyStr
.has_drives:
	lea	StrMountSuffix,a1
	bsr	CopyStr
	clr.b	(a0)
	rts

;----------------------------------------
; Build mount-failure alert. Driver v1.5+ exposes a pointer to the last
; error byte at API +42; older drivers get the generic text.
;----------------------------------------
BuildFailAlert:
	lea	AlertMainBuf,a0
	lea	StrFailPrefix,a1
	bsr	CopyStr

	move.l	api_ptr,a2
	cmpi.w	#$0105,4(a2)		; API version
	blo.s	.generic
	move.l	42(a2),a2		; -> sd_err
	moveq	#0,d0
	move.b	(a2),d0
	cmpi.w	#7,d0
	bhi.s	.generic
	move.w	d0,d4			; save error code in d4
	add.w	d0,d0
	lea	FailTable,a1
	move.w	(a1,d0.w),d0		; offset of message from StrFail0
	lea	StrFail0,a1
	adda.w	d0,a1
	bsr	CopyStr
	move.l	api_ptr,a2
	cmpi.w	#$0106,4(a2)		; v1.6+: show last CMD0 response byte
	blo.s	.suffix
	cmpi.w	#1,d4			; only show Last CMD0 reply if Stage 1 (CMD0 error)
	bne.s	.suffix
	lea	StrLastR1,a1
	bsr	CopyStr
	move.l	46(a2),a2
	move.b	(a2),d0
	bsr	PutHexByte
	bra.s	.suffix
.generic:
	lea	StrFailGeneric,a1
	bsr	CopyStr
.suffix:
	lea	StrFailSuffix,a1
	bsr	CopyStr
	clr.b	(a0)
	rts

; PutHexByte: d0.b -> two hex digits at (a0)+
PutHexByte:
	move.b	d0,d1
	lsr.b	#4,d1
	bsr.s	.nib
	move.b	d0,d1
	andi.b	#$0F,d1
.nib:
	cmpi.b	#10,d1
	blo.s	.digit
	addq.b	#7,d1
.digit:
	addi.b	#'0',d1
	move.b	d1,(a0)+
	rts

CopyStr:
	move.b	(a1)+,d0
	beq.s	.done
	move.b	d0,(a0)+
	bra.s	CopyStr
.done:
	rts

;----------------------------------------
; Broadcast SH_WDRAW (72) to Desktop (App ID 0) to refresh drive icons/windows
;----------------------------------------
NotifyDesktopRefresh:
	move.w	#12,control		; appl_write(0, 16, wdraw_msg)
	move.w	#2,control+2
	move.w	#1,control+4
	move.w	#1,control+6
	clr.w	control+8

	clr.w	int_in			; Dest App ID = 0 (Desktop / Shell)
	move.w	#16,int_in+2		; 16-byte message

	move.w	#SH_WDRAW,wdraw_msg
	move.w	ap_id,wdraw_msg+2
	clr.w	wdraw_msg+4
	move.w	#-1,wdraw_msg+6		; -1 = Refresh all drives
	clr.l	wdraw_msg+8
	clr.l	wdraw_msg+12

	move.l	#wdraw_msg,addr_in
	bsr	aes_call
	rts

;----------------------------------------
; AES Wrapper
;----------------------------------------
form_alert:				; a0 = string, d0 = default button
	move.w	#52,control
	move.w	#1,control+2
	move.w	#1,control+4
	move.w	#1,control+6
	clr.w	control+8
	move.w	d0,int_in
	move.l	a0,addr_in
	bsr	aes_call
	move.w	int_out,d0
	rts

aes_call:
	move.l	#aes_pb,d1
	move.w	#200,d0
	trap	#2
	rts
	even				; TEXT segment length must be even (GEMDOS loader)

	section	data
	even

MenuTitle:	dc.b	"  SD Card Mount",0
AlertNoDriver:	dc.b	"[3][SD Card Driver not loaded!|Run SDEXTJOY.PRG first.][Cancel]",0
AlertUnmounted:	dc.b	"[1][SD Card Unmounted.|Safe to remove card.][OK]",0

StrPrefix:	dc.b	"[1][SD Card Manager|Active Drives: ",0
StrNone:	dc.b	"None",0
StrSuffix:	dc.b	"|Select action:][Mount|Unmount|Cancel]",0

StrMountPrefix:	dc.b	"[1][SD Card Mounted!|Active Drives: ",0
StrMountSuffix:	dc.b	"][OK]",0

StrFailPrefix:	dc.b	"[3][SD Card Mount Failed!|",0
StrFailSuffix:	dc.b	"][OK]",0
StrFailGeneric:	dc.b	"Check card & FAT16 MBR.",0
StrLastR1:	dc.b	"|Last CMD0 reply: $",0

	even
FailTable:				; word offsets from StrFail0 (no relocations)
	dc.w	StrFail0-StrFail0,StrFail1-StrFail0,StrFail2-StrFail0,StrFail3-StrFail0
	dc.w	StrFail4-StrFail0,StrFail5-StrFail0,StrFail6-StrFail0,StrFail7-StrFail0

StrFail0:	dc.b	"Unknown error.",0
StrFail1:	dc.b	"Stage 1: no reply to CMD0.|Card absent, no power or bad contact.",0
StrFail2:	dc.b	"Stage 2: bad CMD8 reply.|Card not responding cleanly.",0
StrFail3:	dc.b	"Stage 3: ACMD41 timeout.|Card never left idle state.",0
StrFail4:	dc.b	"Stage 4: READ_OCR (CMD58) failed.",0
StrFail5:	dc.b	"Stage 5: could not read sector 0.|Card init OK, read failed.",0
StrFail6:	dc.b	"Stage 6: no MBR and no FAT boot sector.",0
StrFail7:	dc.b	"Stage 7: MBR found, no FAT12/16 partition.",0
	even				; DATA segment length must be even (GEMDOS loader)

	section	bss
	even

aes_pb:		ds.l	6
api_ptr:	ds.l	1
ap_id:		ds.w	1
menu_id:	ds.w	1

control:	ds.w	5
global:		ds.w	15
int_in:		ds.w	16
int_out:	ds.w	7
addr_in:	ds.l	3
addr_out:	ds.l	1

msg_buf:	ds.w	8
wdraw_msg:	ds.w	8
AlertMainBuf:	ds.b	256

		ds.b	2048
acc_stack_top:
	even