TESTEX.PRG v1.0 - SDEXTJOY Diagnostics & Large-File Copy Test
================================================================

Files included in testex.zip:
  testex.prg  - Atari ST/STe diagnostic & copy-test program
  README.TXT  - This readme file
  testex.st   - 720 KB Atari ST floppy image containing TESTEX.PRG
                and README.TXT (for Gotek / floppy / Hatari)


1. What TESTEX.PRG does
-----------------------
On startup (read-only), TESTEX.PRG inspects and logs:
  - OS type and version (Atari TOS or EmuTOS) and RAM size (_phystop)
  - Active drive mask (_drvbits) and _bufl[0..1] BIOS cache BCB chains
  - SDEXTJOY driver API table (version, sd_type, sd_err, last_r1,
    card capacity in sectors/MB, and mounted partition slots)
  - Raw MBR sector 0 and each SD partition's physical boot sector
  - Live BIOS Getbpb() geometry (recsiz, clsiz, clsizb, tot_log) and
    GEMDOS Dfree() cluster counts
  - Warnings if Atari TOS 1.x signed-16-bit limits are exceeded
    (tot_log > 32760 or clsizb >= 32768)

If SDEXTJOY is not installed at hdv_bpb ($472), TESTEX.PRG falls back
to scanning drives C:-Z: from _drvbits so you can also test menus and
copy tracing on an ACSI/IDE drive (e.g. in Hatari).


2. Stress test & Rwabs tracer
-----------------------------
If at least one hard/SD drive is mounted, you can choose:
  [1] 256 KB write/read/verify test
  [2] 1 MB   write/read/verify test
  [3] 2 MB   write/read/verify test
  [4] 4 MB   write/read/verify test
  [N] Select next drive (shown if multiple partitions are mounted)
  [S] Skip write test (diagnostics only)

During the write/read test, TESTEX.PRG:
  - Temporarily hooks hdv_rw ($476) in RAM
  - Writes <X>:\TESTEX.TMP in 32 KB chunks with sector-tagged data
  - Reads the file back, checks every 512-byte sector, and deletes
    <X>:\TESTEX.TMP when finished
  - Records total Rwabs calls, reads, writes, error codes, max count,
    slowest call (ms), up to 16 pinned error calls, the first 16
    calls, and the last 64 calls


3. Saving the debug report
--------------------------
After the test finishes (or if skipped), choose where to save:
  [F] Floppy (A:\TESTEX.TXT)   <- Recommended if SD writes are failing
  [D] Disk   (<X>:\TESTEX.TXT) <- Saves to the selected SD/hard drive
  [Q] Quit

If saving to one destination fails (for example, write-protected
floppy or SD write error), TESTEX.PRG prints the GEMDOS error code and
returns to the save menu so you can try the other drive without losing
the captured report.


4. How to run on an Atari STe
-----------------------------
  1. Boot your STe with the SDEXTJOY driver loaded (PRG in AUTO or
     cartridge ROM) and the SD card inserted.
  2. Run TESTEX.PRG (from floppy/Gotek using testex.st, or directly).
  3. Pick a test size (e.g. [2] 1 MB or [3] 2 MB), or [S] to inspect
     only the partition/BPB layout.
  4. Press [F] to save A:\TESTEX.TXT (or [D] to save to the SD drive),
     then [Q] to exit.
