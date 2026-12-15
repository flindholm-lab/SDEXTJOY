# SDEXTJOY Enhanced

An SD / SDHC card driver, cartridge boot ROM, FAT16 partitioner, desk accessory, and diagnostic suite for the **Atari STe / Mega STe / Falcon** Extended Joystick Port A.

## History & Credits

- **Original driver (v1.8 API, 2020):** Originally written by **Orion\_**, based on the original idea and help by **Zerosquare**.
- **Enhanced version (v1.9):** Improved and extended by **Ninjabuffy** (`flindholm-lab`) with large-partition logical sector scaling (`>32 MB` support on Atari TOS 1.x/2.x via expanded `_bufl` BCBs), `_hz_200` timer-based read/write timeouts and sector retries (Falcon/CT60/STe compatible), bootable cartridge ROM builds (`sdextjoycart*.rom`), updated `SDPART.PRG` / `SDEXTJOY.ACC` tooling, and `TESTEX.PRG` diagnostics.
- Licensed under the [GNU GPLv3](LICENSE).

---

## Hardware & How to Connect

SD cards operate at **3.3 V**, whereas the Atari STe Extended Joystick Port A (15-pin DB15, `$FF9201` / `$FF9202`) uses **5 V** power and TTL I/O levels. **Do not connect a bare 3.3 V SD card directly to the 5 V joystick port lines** — use either a 5 V-tolerant microSD SPI module (with built-in 3.3 V regulator and level shifter) or a discrete 3.3 V regulator + buffer circuit.

### Extended Joystick Port A Pinout (Atari STe / Falcon, computer side)

```text
   _______________________________
   \   5   4    3    2    1      /
    \     10   9    8    7   6  /
     \ 15  14   13  12   11    /
      \_______________________/

  Pin 2 : CS   (Chip Select)
  Pin 3 : SCK  (SPI Clock)
  Pin 4 : MOSI (Data Out)
  Pin 6 : MISO (Data In)
  Pin 7 : +5V  (Power Supply)
  Pin 9 : GND  (Ground)
```

### Text Wiring Diagram

**Option A — Using a 5 V microSD SPI breakout module (with onboard 3.3 V regulator & level shifter):**

```text
  STe DB15 (Port A)          microSD SPI Module
  -----------------          ------------------
  Pin 7 (+5V)  ------------> VCC / +5V
  Pin 9 (GND)  ------------> GND
  Pin 2 (CS)   ------------> CS
  Pin 3 (SCK)  ------------> SCK
  Pin 4 (MOSI) ------------> MOSI
  Pin 6 (MISO) <------------ MISO
```

**Option B — Discrete 3.3 V level-shifted circuit (`AMS1117-3.3` + `SN74LVC125`):**

```text
  Power (AMS1117-3.3):
    DB15 Pin 7 (+5V) --+--[100nF]-- GND
                       +--> IN (AMS1117-3.3) OUT --+--[100nF]--[10uF]-- GND
                                                   +--> +3.3V (microSD VDD & 74LVC125 VCC)
    DB15 Pin 9 (GND) -----> GND (AMS1117 GND, 74LVC125 GND & /OE1../OE4, microSD GND/SHLD)

  Signal Buffers (SN74LVC125 powered at +3.3V, all /OE pins tied to GND):
    DB15 Pin 4 (MOSI) --[3.3k]-- A1 (2)  | Y1 (3)  --------> microSD CMD   (pin 3)
    DB15 Pin 3 (SCK)  --[3.3k]-- A2 (5)  | Y2 (6)  --------> microSD CLK   (pin 5)
    DB15 Pin 2 (CS)   --[3.3k]-- A3 (9)  | Y3 (8)  --------> microSD DAT3  (pin 2, CS)
    DB15 Pin 6 (MISO) <--------- Y4 (11) | A4 (12) --[3.3k]-- microSD DAT0  (pin 7)
```

> Plain Atari ST / STFM machines do not have Extended Joystick Ports (`$FF9202`); the cartridge ROM checks hardware presence automatically and skips installation on plain STs.

---

## What's Included

| File | Purpose |
| :--- | :--- |
| `sdextjoy.prg` / `sdextjoy.s` | Resident BIOS driver (`hdv_bpb`, `hdv_rw`, `hdv_mediach`) for `AUTO\` or Desktop launch |
| `sdexbjoy.prg` / `sdexbjoy.s` | Experimental high-speed driver (bit-shift RX + 256-entry TX jump-table LUT + `CMD18`/`CMD25` multi-block) |
| `sdextjoy.acc` / `sdextjoyacc.s` | GEM desk accessory (**SD Card Mount**) for mounting, unmounting, and hot-swapping SD cards |
| `sdpart.prg` / `sdpart.s` | Interactive FAT16 partitioner & formatter for SD cards |
| `sdextjoycart*.rom` / `sdextjoycart.s` | Bootable Atari cartridge ROM builds (32 KB / 64 KB full and hi/lo EPROM splits) |
| `sdextjoy_enchanced.st` | 720 KB floppy image with `SDEXTJOY.PRG`, `SDEXBJOY.PRG`, `SDEXTJOY.ACC`, `SDPART.PRG`, `TESTEX.PRG`, and cartridge ROMs |
| `testex.prg` / `testex.s` / `testex.st` | Hardware/BPB diagnostics, `Rwabs` tracer, and large-file copy test (see [testex.txt](testex.txt)) |

---

## Setup & Loading the Driver

### Option 1: Floppy / `AUTO` Folder (`sdextjoy.prg`)

1. Copy `sdextjoy.prg` into an `AUTO\` folder on your boot floppy (or Gotek image), or use `sdextjoy_enchanced.st` directly.
2. Optionally copy `sdextjoy.acc` to the root of your boot drive (`A:\` or `C:\`) so you can mount/unmount cards from the GEM menu bar at any time.
3. Insert a FAT12/FAT16 SD card into the joystick-port adapter and power on your STe.

When the driver loads with a formatted SD card inserted, it initializes the card over SPI, scans the MBR and partition boot sectors, hooks the Atari BIOS vectors, and mounts up to 4 partitions starting at `C:`:

```text
SD Card on Extended Joystick Port A
Original Idea and Help by Zerosquare
Driver v1.9 API by Orion_ [2020]
Enhanced by Ninjabuffy [2026]
SD Init: OK
Reading MBR: OK
Reading BPB: FAT16
Hooking Up Xbios Vectors
```

### Option 2: Cartridge Port Boot ROM (`sdextjoycart*.rom`)

If you want to boot directly from the SD card without a floppy disk:

- Burn `sdextjoycart_64k.rom` (or the 32 KB `sdextjoycart_32k.rom` / split `*_hi.rom` & `*_lo.rom` EPROM images) onto your cartridge EPROMs.
- Plug the cartridge into the Atari STe cartridge port, insert your SD card, and power on. The driver initializes before disk boot and mounts your SD partitions automatically.

### Option 3: Experimental High-Speed Driver (`sdexbjoy.prg`)

`sdexbjoy.prg` (built from [sdexbjoy.s](sdexbjoy.s)) is an experimental speedup edition of the v1.9 driver for faster SD card reads and writes. Use it **instead of** `sdextjoy.prg` (do not place both in `AUTO\` — whichever loads first claims the driver hook).

Speedups enabled in the default `sdexbjoy.prg` build:
- **Fast bit-shift reads (`spi_addb_recv_block`):** Replaces the `ReverseByteTable` byte-reversal read loop with an unrolled modulo-256 `add.b` bit-shift accumulator (`~228` cycles/byte).
- **Direct TX jump-table lookup (`InitTxJumpTable`):** Generates a 256-entry 68000 jump table (`9,216` bytes in BSS) at startup so SPI output bytes jump directly to an unrolled TX sequence (`~190` cycles/byte).
- **Multi-block transfers (`USE_MULTIBLOCK = 1`):** Uses `CMD18`/`CMD12` for multi-sector reads and `CMD25` for multi-sector writes, with automatic fallback to single-block `CMD17`/`CMD24` retries on error.

[sdexbjoy.s](sdexbjoy.s) also includes optional compile-time switches (`BLIT_ENABLE_READ`, `BLIT_ENABLE_WRITE` for STe BLiTTER acceleration, and `CRC16_GUARD` for CCITT-16 read verification).

---

## Partitioning & Formatting an SD Card (`SDPART.PRG`)

If your SD card is blank, FAT32-formatted, or uses clusters/partitions outside Atari TOS limits, format it directly on the STe with `SDPART.PRG`:

1. Load the `SDEXTJOY` driver first (no mounted partitions are required — `SDPART.PRG` talks to the card through the driver's API table even if `SD Init` found no MBR).
2. Run `SDPART.PRG` from floppy or Desktop.
3. Choose an option:
   - **`[A]` Add partition (size in MB):** Appends a new FAT16 partition after any existing partitions.
   - **`[E]` 1-4 equal partitions (erase):** Wipes the card's MBR and formats 1–4 equal FAT16 partitions.
   - **`[D]` Delete all partitions:** Clears the MBR partition table.
   - **`[Q]` Quit**

![SD Partitioner / FAT16 Format](screenshots/sdpart.png)

Every MBR and boot sector write is read back and verified, and `SDPART` automatically remounts the partitions when finished.

---

## Hot-Swapping Cards (`SDEXTJOY.ACC`)

1. Open **SD Card Mount** from the Desk menu.
2. Click **Unmount** before pulling the SD card out.
3. Insert the new card and click **Mount** — the accessory remounts partitions and refreshes Desktop drive windows (`SH_WDRAW`). If mounting fails, the alert tells you which stage failed (`CMD0`, `CMD8`, `ACMD41`, `CMD58`, `MBR`, or `FAT`).

---

## Partition & Copy Notes

- **Partition size limits:**
  - **Atari TOS 1.x / 2.x (≥1 MB RAM):** Up to **510 MB** per partition safely (uses 16 KB logical sector scaling via 4 × 16 KB BCBs).
  - **Atari TOS 1.x / 2.x (512 KB RAM):** Up to **255 MB** per partition safely (uses 8 KB logical sector scaling via 4 × 8 KB BCBs).
  - **EmuTOS:** Up to **~2 GB** (standard FAT16 max with 512-byte sectors and `lrecno`).
- **Speed & large file copies:** Standard `sdextjoy.prg` bit-banged SPI runs around **20–26 KB/s** on an 8 MHz STe (faster on Falcon, or with experimental `sdexbjoy.prg`), and v1.9 enforces a **1.75 s** write-busy timeout per sector (`SD_waitNotBusy`) with per-sector retries (`3` attempts).
- **Troubleshooting:** If you run into mount errors or big-file copy issues, run `TESTEX.PRG` (see [testex.txt](testex.txt)) to dump your TOS/BCB/MBR/BPB geometry and trace `Rwabs` timings to `A:\TESTEX.TXT`.

---

## Building from Source

Assemble `.prg` and `.acc` binaries with `vasmm68k_mot`:

```bash
vasmm68k_mot -Ftos -m68000 -o sdextjoy.prg sdextjoy.s
vasmm68k_mot -Ftos -m68000 -o sdexbjoy.prg sdexbjoy.s
vasmm68k_mot -Ftos -m68000 -o sdextjoy.acc sdextjoyacc.s
vasmm68k_mot -Ftos -m68000 -o sdpart.prg sdpart.s
vasmm68k_mot -Ftos -m68000 -o testex.prg testex.s
```
