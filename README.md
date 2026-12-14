# SDEXTJOY Enhanced

An SD / SDHC card driver, cartridge boot ROM, FAT16 partitioner, desk accessory, and diagnostic suite for the **Atari STe / Mega STe / Falcon** Extended Joystick Port A.

> Original idea by Zerosquare, driver v1.8 API by Orion\_ [2020], enhanced with logical sector scaling (`>32 MB` partitions on Atari TOS 1.x/2.x), cartridge ROM boot support, hot-swap mounting, and diagnostics. Licensed under the [GNU GPLv3](LICENSE).

---

## Hardware & Wiring

SDEXTJOY connects a standard 3.3V SPI microSD breakout module (or SD slot with level/voltage conditioning — see [schematic.GIF](schematic.GIF)) directly to **Extended Joystick Port A** (15-pin DB15, `$FF9201` / `$FF9202`):

| DB15 Pin (Computer Side) | Signal |
| :---: | :--- |
| `4` | MOSI |
| `3` | SCK |
| `2` | CS |
| `6` | MISO |
| `7` | VCC (+5V) |
| `9` | GND |

![SDEXTJOY Schematic](schematic.GIF)

> Plain Atari ST / STFM machines do not have the Extended Joystick Ports (`$FF9202`); the cartridge ROM checks hardware presence automatically and skips installation on plain STs.

---

## What's Included

| File | Purpose |
| :--- | :--- |
| `sdextjoy.prg` / `sdextjoy.s` | Resident BIOS driver (`hdv_bpb`, `hdv_rw`, `hdv_mediach`) for `AUTO\` or Desktop launch |
| `sdextjoy.acc` / `sdextjoyacc.s` | GEM desk accessory (**SD Card Mount**) for mounting, unmounting, and hot-swapping SD cards |
| `sdpart.prg` / `sdpart.s` | Interactive FAT16 partitioner & formatter for SD cards |
| `sdextjoycart*.rom` / `sdextjoycart.s` | Bootable Atari cartridge ROM builds (32 KB / 64 KB full and hi/lo EPROM splits) |
| `sdextjoy_enchanced.st` | 720 KB floppy image with `SDEXTJOY.PRG`, `SDEXTJOY.ACC`, `SDPART.PRG`, and cartridge ROMs |
| `testex.prg` / `testex.s` / `testex.st` | Hardware/BPB diagnostics, `Rwabs` tracer, and large-file copy test (see [testex.txt](testex.txt)) |

---

## Setup & Loading the Driver

### Option 1: Floppy / `AUTO` Folder (`sdextjoy.prg`)

1. Copy `sdextjoy.prg` into an `AUTO\` folder on your boot floppy (or Gotek image), or use `sdextjoy_enchanced.st` directly.
2. Optionally copy `sdextjoy.acc` to the root of your boot drive (`A:\` or `C:\`) so you can mount/unmount cards from the GEM menu bar at any time.
3. Insert a FAT12/FAT16 SD card into the joystick-port adapter and power on your STe.

When the driver loads, it initializes the SD card over SPI, scans the MBR / FAT16 boot sectors, hooks the Atari XBIOS/BIOS disk vectors, and mounts up to 4 partitions starting at `C:`.

![Loading SDEXTJOY Driver](screenshots/driver_load.png)

*(Captured in Hatari without physical joystick-port SD hardware attached, so `SD Init:` ends with `Error`; on an STe with a formatted SD card inserted it prints `OK`, `Reading MBR: OK`, `Reading BPB: FAT16`, and `Hooking Up Xbios Vectors`.)*

### Option 2: Cartridge Port Boot ROM (`sdextjoycart*.rom`)

If you want to boot directly from the SD card without a floppy disk:

- Burn `sdextjoycart_64k.rom` (or the 32 KB `sdextjoycart_32k.rom` / split `*_hi.rom` & `*_lo.rom` EPROM images) onto your cartridge EPROMs.
- Plug the cartridge into the Atari STe cartridge port, insert your SD card, and power on. The driver initializes before disk boot and mounts your SD partitions automatically.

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
- **Speed & large file copies:** Because SPI is CPU bit-banged over the joystick port, sustained throughput is roughly **20–26 KB/s**. Large files take time to copy, and `SD_WriteData` enforces a **500 ms** write-busy timeout per 512-byte sector (`SD_waitNotBusy`).
- **Troubleshooting:** If you run into mount errors or big-file copy issues, run `TESTEX.PRG` (see [testex.txt](testex.txt)) to dump your TOS/BCB/MBR/BPB geometry and trace `Rwabs` timings to `A:\TESTEX.TXT`.

---

## Building from Source

Assemble `.prg`, `.acc`, and `.tos` tools with `vasmm68k_mot`:

```bash
vasmm68k_mot -Ftos -m68000 -o sdextjoy.prg sdextjoy.s
vasmm68k_mot -Ftos -m68000 -o sdextjoy.acc sdextjoyacc.s
vasmm68k_mot -Ftos -m68000 -o sdpart.prg sdpart.s
vasmm68k_mot -Ftos -m68000 -o testex.prg testex.s
```
