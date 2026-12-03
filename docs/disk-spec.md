# P2000T floppy-disk support: hardware spec for the FPGA core

Status: research only. No RTL has been written yet. Date: 2026-12-02.

This spec is based on primary sources wherever they exist: the monitor ROM
disassembly, the JWSDOS and PDOS disassemblies, the Philips Field Service manual
and the Miniware M2200 manual. Where emulator documentation (MMulator, ifilot)
draws conclusions, this spec checks them against those primary sources. MMulator
has no licence, so it is used for facts only, and nothing below is copied from its
code or prose.

## Source abbreviations

| Tag | File |
|---|---|
| DISK / START / SYM | `refs/emulators/Prefsmaster_MMulator/docs/Monitor Documented Disassembly/{Disk,Startup,Symbols}.asm` (the 4 KB monitor ROM; it is byte-identical to `software/roms/p2000.rom`, MD5 2a9c5b22…) |
| JWS | `refs/emulators/Prefsmaster_MMulator/docs/jwsdos5.0.asm` (JWSDOS 5.0, org E000) |
| PDOS | `refs/emulators/Prefsmaster_MMulator/docs/PDOS_wip.asm` (Philips PDOS, org E000) |
| FSM | `…/docs/P2000T&M Field Service manual.docx`: §3.1 "Interrupt control" (LOCK-N), §3.3.1 "Memory extension", §3.3.2 "Floppy control" + Fig 3.14, plus the signal list |
| M2200 | `…/docs/M2200 Manual.docx` ch. 9 (FDC), §9.9 "Besturingsregister" (control register) |
| REF / FMT / HIST / ARCH | `…/docs/P2000T-reference.md`, `P2000T-disk-formats.md`, `P2000T-diskio-investigation-history.md`, `CLAUDE_machine_diskio_archive.md` (MMulator notes; facts only) |
| IFL | `refs/emulators/ifilot_p2000m-emulator/literature/P2000M_FLOPPY_CONTROLLER.md` and `src/core/p2000_fdc.cpp` (GPL-3) |
| MAME | `mamedev/mame` `src/mame/philips/p2000t.cpp` (master, fetched 2026-12-02) |
| U765 | `MiSTer-devel/Amstrad_MiSTer` `rtl/u765/u765.sv` (GPL-2+, fetched 2026-12-02) |

---

## 1. Board, chips, I/O ports

### 1.1 The board

The P2000T's disk system is the **Philips extension board** in the internal
slot. It carries the RAM extension and the floppy interface on one card
(FSM §3.3, "The extension board adds two extensions: memory extension, floppy
controller").

- **FDC:** NEC **µPD765**, clocked at **4 MHz** instead of the usual 8 MHz. It
  runs in **MFM** and uses **"semi-DMA"**: there is no DMA controller, so the CPU
  polls DRQ and acknowledges each byte (FSM §3.3.2; M2200 §9 intro, "4 MHz klok
  i.p.v. 8 MHz").
  - Because the clock is 4 MHz, every Specify time doubles (see §3.4).
  - The data rate is 250 kbit/s, which is **32 µs per byte**.
  - M2200 §9 lists both the MFM and FM rates; FSM §3.3.2 says "designed for MFM".
  - The opcodes the ROM sends (0x42 and 0x45) have MF set.
- **CTC:** one **Z80-CTC** (Z8430). It is the board's interrupt controller.
- **Drives:** 5.25", single- or double-sided, 300 rpm.
  - The FSM decodes US0/US1 to DRISEL1/2 (2 drives).
  - The T&M manual and M2200 say up to 4 drives (REF:3714-3728; M2200 §9 "Max 4 drives").
- **M2200** (Miniware multifunction board) is a third-party superset with the
  same FDC/CTC/94h ports. It adds an RTC, a RAM disk at 95-97h, an SIO and a
  second CTC at 80-83h. It is not needed for the T.
- **No MAME support:** MAME has neither FDC nor CTC. Its own TODO list says
  "Floppy drive (uPD765, from expansion slot)" and "CTC", and the port map has
  `// map(0x88,0x8b) CTC` and `// map(0x8c,0x90) FDC` commented out
  (MAME:8-11, 478-479). The unmerged MAME PR #7577 is not used here.

### 1.2 I/O map

Every extension-board port has A7=1 (`IOE`) (FSM §3.3.1).

| Port | R/W | Function | Source |
|---|---|---|---|
| 80-83 | – | Unused on the Philips board (`SIOSEL`, reserved); M2200 puts CTC2 here. Read FF. | REF:3613-3616 |
| 84-87 | – | Unused (`USAS`, reserved); M2200 puts an SIO here. Read FF. | same |
| **88** | R/W | CTC ch0: FDC interrupt (`FCINT` → CLK/TRG0), highest priority. Also takes the vector-base write. | SYM:173; FSM §3.3.2; START:346-352 |
| **89** | R/W | CTC ch1: floppy not ready (`/FNR` → CLK/TRG1, falling edge) | SYM:174; FSM §3.3.2; DISK:108 |
| **8A** | R/W | CTC ch2: comms. Not used by the disk software; tie CLK/TRG2 inactive. | SYM:175 |
| **8B** | R/W | CTC ch3: 50 Hz keyboard/system tick (`DEW` field pulse → CLK/TRG3) | START:132-149; REF §5e |
| **8C** | R | µPD765 **Main Status Register** (A0=0) | DISK:206-213; FSM §3.3.2 |
| **8D** | R/W | µPD765 **data register** (A0=1). In the execution phase, with port 90 bit 0 set, an access is **DACK** (one data byte, no CS). | FSM §3.3.2; DISK:120-126 |
| 8E/8F | R/W | Aliases of 8C/8D (FDCSEL decodes 8C-8F; A0 selects) | FSM device table; IFL:57-60 |
| **90** | W | Floppy control latch, 4 bits (§1.3) | FSM Fig 3.14 |
| **90** | R | **bit 0 = DRQ** (`FCDR`). FSM: "Only BIT 0 is used". Return 0 for bits 7-1; all software only does `RRA`/`BIT 0`. | FSM §3.3.2; DISK:121-123; START:855-866 |
| 91-93 | | Aliases of 90 (T&M App. B "90-93 flexible disk controller"; M2200 "WRP 90-93") | REF:3606-3608 |
| **94** | W | RAMSW bank flip-flop (§6) | FSM §3.3.1 |
| 95-97 | W | Philips board: aliases of 94. M2200 (new) uses them for the RAM disk. | M2200-implementation.md §2.2 |

There is **no real DMA controller**. DRQ is polled through port 90 bit 0, and the
answer is an `INI` or `OUTI` on port 8D (FSM §3.3.2: "The signal DRQ is scanned
… via a read of port 90H … answered with a DMA-acknowledge … read or write
action to the controller with signal FCDK active").

When the board is **absent**, every port must read **FF**. The ROM's presence
probe needs `IN 8C` to read something other than exactly 80 (START:588-595). The
CTC probe needs no interrupt to occur (REF §5e).

### 1.3 Port 90 output latch (FDC control)

| Bit | Name | 1 means | 0 means |
|---|---|---|---|
| 0 | FCE / data select | Execution-phase data transfer: an 8D access is a **DACK** | 8C/8D are command/status/result (CS) accesses |
| 1 | FCTC | **Terminal Count** to the µPD765 | – |
| 2 | /FRES | **Controller enabled** | **µPD765 held in RESET** |
| 3 | MOTON | Drive motor on. The drive-select decoder is also only active with the motor on (M2200 §9 Sense Drive Status). | Motor off |
| 4-7 | – | Ignored. Bit 4 `SELDIS` is said to exist only on the "P2C2" board, and nothing uses it. | |

Sources: FSM Fig 3.14 ("Bit 0 selects data transfer or command/status transfers
(0 = command/status, 1 = data transfer) … Bit 2 … (1 = enable, 0 = reset)").
The M2200 §9.9 examples agree: `0x00` gives "Reset" and `0x05` gives "haal reset
weg" (remove reset).

**Polarity warning:**
- The community disassembly comments call bit 2 "RESET (1 = reset)" (SYM:199-207).
- MMulator follows those comments, which forced it into an "only resets when idle" hack (REF:3732-3739).
- The FSM polarity (bit 2 = 1 means enabled) is consistent with every write the
  software makes, and needs no hack:

| Value | Meaning | Written by |
|---|---|---|
| 0x00 | Reset, motor off | DISK:45; JWS:1334-1339 |
| 0x04 | Enabled, idle (presence probe; PDOS "motor off") | START:588; PDOS:119-121 |
| 0x0C | Enabled + motor; command/result access | DISK:175, 186 |
| 0x0D | Same, plus data/DACK select | DISK:114; JWS:1387; PDOS:1378 |
| 0x0E | Same, plus TC (D0=0) | JWS:1375-1377; PDOS:1416-1420, 1622-1624 |

**Power-up:** the latch is 00. The FDC is held in reset until software writes a
value with bit 2 set.

### 1.4 µPD765 register behaviour required

**MSR (port 8C):**

| State | MSR value |
|---|---|
| Held in reset (bit 2 = 0) | 00 (as IFL; nothing depends on it) |
| Idle | **exactly 0x80**. The ROM probe does `CP 80h` (START:593-595). |
| Command phase, after the first byte | 0x90 |
| Result phase | 0xD0 |
| Execution phase, DMA mode | 0x10 or 0x50: CB=1 (DIO = direction), **RQM=0**, EXM=0 |

- Add D0B-D3B during a seek or recalibrate.
- The M2200 manual gives the standard MSR bit meanings (§9 "Main Status Register").

**DMA mode:** Specify sends `03 60 34`. Its ND bit (bit 0 of 0x34) is 0, which
means **DMA mode**. So:
- INT is raised only on entry to the result phase, never per byte.
- DRQ is used for every byte.
- No known software uses ND=1.

**INT** is active-high and goes to CTC ch0 CLK/TRG. Ch0 counts its **rising
edge** (control word D5, DISK:222). INT drops:
- when the first result byte is read, or
- for Seek, Recalibrate and the post-reset polling interrupt, when Sense Interrupt Status is executed.

**/FNR** feeds CTC ch1, which counts on the **falling edge** (C5, DISK:108;
JWS:1383; PDOS:1365). FSM: "The READY CONTROL circuitry generates a not ready
interrupt (FNR) if no index pulses are detected after activation of the
floppy-drive (HDL)". In practice it fires when there is no disk, the door is
open, or the motor is off. **It is mandatory** (see §2.3).

**Unit mapping:** the US1:US0 field of the command maps to the drives like this
(DISK:258, 270, 276; JWS:2737-2738; FDC-implementation.md:167-171; FSM "DRISEL 1,2"):

| US field | Drive |
|---|---|
| **1** | **Drive 1**. The ROM boot always uses this; JWSDOS `system_drive` defaults to 1. |
| 2 | Drive 2 |
| 3 | Drive 3 (4-drive variant only) |
| 0 | Drive "4" (4-drive variant only) |

Recommended mapping:

| MiSTer image slot | US value |
|---|---|
| 0 | 1 |
| 1 | 2 |
| none | 0 and 3: not ready |

---

## 2. Booting from disk

### 2.1 What is needed

| Item | Needed? | In repo? |
|---|---|---|
| Monitor ROM: contains the disk bootstrap `getdos` at 0E90 and the helpers `readdisk` 000B, `writedisk` 0013, `cpm_start` 0005 | **Yes, already loaded** | `software/roms/p2000.rom` (identical to MMulator `P2000ROM.rom` and M2000 `P2000ROM.bin`). Disk code at file offset 0E90-0FFF, verified with `xxd`. |
| A SLOT1 cartridge whose header byte at 1000h has **bit 0 = 0 and bit 1 = 1** ("needs DOS") | **Yes** | `software/roms/cartridges/`: headers = 0x5E are `Basic-24.bin` (P2306 "24K disk BASIC", PDOS), `JWSBasic.bin`, **`BASICNL1.1.bin` = the core's default `basic.rom`**, BASICNL1.0/EN1.0/1.1A2, BIS, Viewdata Editor, BILDSCHIRMTEXT. Headers 0x5C, 0x58 or anything else do not boot from disk (MAME:52-58 header layout). |
| Extension RAM reaching `memsize == 3`: both E000 banks 0 and 1 respond | **Yes** | The core's 80 KB setting (§6) |
| A separate disk ROM | **No.** The DOS (PDOS or JWSDOS) is loaded from disk into bank 1. | – |
| CP/M | Optional | `CPM Nater.bin` + `Seeters.bin` systemtracks, `MCPM.bin` + `MCPM-system.bin`, UCSD Pascal, NeboCalc, BIS. These are cartridge + "system track" dumps, not disk images; untested. |

### 2.2 Exact boot sequence (monitor ROM, cold start)

**Gate checks (START:468-598):**

1. Write `OUT 88..8B,01` (all CTC channels: control word, interrupts off) (START:468-473).
2. Test RAM:
   - 6000-9FFF, then A000-DFFF (memsize = 2).
   - E000-FFFF with `OUT 94,00`, then again with `OUT 94,01` (memsize = 3) (START:531-572).
   - If memsize ≠ 3, skip the disk.
3. Check the cartridge: `(1000h)` bit 0 must be 0 (cartridge present) and bit 1 must be 1 (needs DOS). Otherwise skip (START:580-584).
4. **Presence probe:** `OUT 90,04` (release FDC reset), then `DJNZ` ×256 (~1.3 ms). Then `IN 8C`, and only if the result is **exactly 0x80**, `CALL getdos` (START:588-595).
5. `OUT 90,00` (START:597-598). The boot then continues normally into the cartridge.

**`getdos` (DISK:5-50, 56-70; constants DISK:251-282, copied to RAM 6070-6086, SYM:108-129):**

| Step | CPU action | FDC/CTC must do |
|---|---|---|
| a | `DI`, set `sysdisk_status = 1`, copy the command templates | – |
| b | `IM 2`; `OUT 90,04`; 342 ms busy delay; `RETI` | The FDC has been out of reset since step 4, so the **reset/polling INT is pending** |
| c | Sense Interrupt Status `08`, read **2** bytes | ST0 = C0+US (ready changed), PCN = 0. This clears INT. With nothing pending, return 80 (invalid) as one byte. |
| d | `I = 60h`; `OUT 88,20` (vector base); `OUT 88,D5` then `OUT 88,01` (ch0 counter, rising edge, TC=1, INT on); vectors 6020 = `empty_handler`, 6022 = `disk_interrupts_off`; `EI` | – |
| e | Specify `03 60 34` | DMA mode (ND=0) |
| f | Recalibrate `07 01`, then **`HALT`** | INT after the step time. It **must arrive after the HALT** (≥ ~50 µs; realistic is ≥ 1 step). Ch0 then gives an IM2 interrupt through the vector at 6020. |
| g | Sense Interrupt Status: 2 bytes | ST0 = 20+US (SE), PCN = 0 |
| h | `OUT 90,0C`; 342 ms | Motor on |
| i | **Read track:** `42 01 01 00 01 01 10 0E 00` (READ TRACK, MF, US=1, C=1, H=0, R=1, N=1 (256 B), EOT=16, GPL=0E, DTL=0) | Enter execution, assert DRQ per byte |
| j | `OUT 89,C5`, `OUT 89,01` (ch1 armed for /FNR); `OUT 90,0D`; `OUT 94,01`; loop: `IN A,(90) / RRA / JP NC / INI / JP` (C = 8D, HL = E000) | Hand out 16×256 bytes. The loop **only ends via the INT**: ch0 → `disk_IO_interrupt`, which replaces the return address, then `read_IO_status` turns ch1 off and reads **7 result bytes** (DISK:139-151). |
| k | Seek `0F 01 01` (physical cylinder 1), `HALT`, Sense Interrupt Status; C byte in the template becomes 2; read again into F000 | – |
| l | If `(E000) == F3`, `sysdisk_status` stays 1 (Philips PDOS signature); otherwise it becomes 0 (DISK:33-39) | – |
| m | `DI`; `OUT 88,03`; `OUT 90,00` (FDC reset, motor off); `OUT 94,00`; `RET` | – |

**Result:** physical cylinders 0 and 1, head 0, are now in **bank 1** at
E000-FFFF (8 KB). Afterwards:
- PDOS (Basic-24) or JWSDOS is entered by the cartridge through monitor
  `cpm_start` at 0005, which selects bank 1 and calls E000 (START:837-848).
- For JWSDOS with an ordinary BASIC cartridge, type `DEFUSR=5:?USR(0)` (REF:4178-4205).
- No key press is needed for the load itself. It happens automatically at power-on or reset.

### 2.3 Required failure behaviour

**No disk inserted (or no drive):**
- Recalibrate still completes (the track-0 sensor works without a disk).
- The read never sees an index pulse, so the board's **/FNR falls** and CTC ch1 interrupts to vector 6022 = `disk_interrupts_off`.
- That routine restores SP and returns from `getdos`, and the machine boots into the cartridge (DISK:41-50, 102-111, 228-229).
- **Without /FNR the boot hangs forever** in the DRQ loop. This matters because the
  core's default BASIC 1.1 (header 5E) triggers `getdos` whenever the board is
  enabled.
- Recommendation: if a data command (read/write/format/read-id) is executing on a unit with no image, pull /FNR low ~500 ms after head load and keep it low until the FDC is reset.

---

## 3. FDC command subset actually used

### 3.1 Commands

| Command | Bytes as sent | Used by | Result |
|---|---|---|---|
| Specify | `03 60 34` | ROM (DISK:279-282), PDOS (PDOS:3268-3272) | none |
| Recalibrate | `07 0u` | ROM (DISK:274-276), JWSDOS (JWS:1237), PDOS | none, then INT |
| Seek | `0F 0u NCN` | ROM (DISK:268-271), JWSDOS, PDOS (PDOS:3247-3253) | none, then INT |
| Sense Interrupt Status | `08` | ROM (DISK:237-243), PDOS (PDOS:1679-1685) | ST0, PCN |
| **Read Track** | `42 …` | ROM boot only (DISK:255-265) | 7 bytes |
| **Read Data** | `46 hu C H R 01 10 0E 00` (JWSDOS `FDC_mode_read`; PDOS `RW_cmd_action`) | JWS:136-137, 1099-1104; PDOS:1354-1356, 3230-3245 | 7 bytes |
| **Write Data** | `45 hu C H R 01 10 0E 00` | ROM template comment, JWS:136, PDOS | 7 bytes |
| Sense Drive Status | `04 0u` | JWSDOS `check_write_enable`: tests ST3 bit 6 = WP (JWS:1320-1332); JWSFormat | ST3 |
| Format Track | `4D hu 01 10 32 00`; 4 bytes C,H,R,N per sector via DRQ | JWSFormat.bin only (FDC-implementation.md:88-127) | 7 bytes |
| Read ID | `4A 0u` | Unreferenced data in JWSDOS only | – |
| MT bit | – | Never set by JWSDOS (`res 7,a` only masks it, JWS:1352-1354). Supporting it is cheap. | – |

**Notes:**
- `hu` = HD<<2 | US. JWSDOS sets head 1 with `xor 4` on the drive byte **and** H = 1 (JWS:1426-1433).
- **C (the ID cylinder) is physical + 1 on P2000 disks.** Evidence:
  - The IMD cylinder map gives ID C = 1..35 for physical 0..34 (§4).
  - The ROM sends C=1 and then C=2 (DISK:25-29 increments `disk_track_num` = byte 6075 of the template, SYM:113).
  - JWSDOS and PDOS seek to `trk-1` (JWS:2688-2689; PDOS:1103-1107).
  - JWSFormat writes C = track+1.
  - Because raw images have no ID fields, **address by the physical head position and do not check C** (log a mismatch at most).
- R is varied per call by PDOS (interleave 1,7,13,3,…), with EOT always 16, so a command can be asked to read many sectors when only one is wanted (ARCH:60-90).

### 3.2 Data transfer: semi-DMA, polled

**Read:** `IN A,(90)` → bit 0 (DRQ) → `INI` from 8D (latch bit 0 = 1 makes it DACK).
- ROM loop (DISK:120-126): 11+4+10+16+10 = **51 T = 20.4 µs** per byte at 2.5 MHz.
- `readdisk`/`writedisk` (START:855-881) and the PDOS copies (PDOS:1596-1621) also use `JP NZ`, so they run about as fast.

**Timing:**
- Real byte period: **32 µs** (250 kbit/s).
- The M2200 manual states the overrun limit as "13 µs MFM", which is an 8 MHz figure (≈26 µs at 4 MHz).
- The CPU is always fast enough. The FPGA FDC should hold each DRQ until DACK, raise the next DRQ ≥ 32 µs after the previous one (or sooner in a "fast" mode), and **never report overrun**.

**Termination:**

| How the transfer ends | What happens | Used by |
|---|---|---|
| Natural end: last byte of sector EOT read, no TC | IC=01 (abnormal), ST1.EN=1. ROM ignores the result. | ROM Read Track (16 sectors, EOT=16) |
| **TC**: `OUT 90,0E`, written right after the last byte of the last wanted sector, then `OUT 90,0C`/`0D` | The µPD765 finishes the current sector (CRC), enters the result phase with **IC=00 normal termination**, and raises INT | JWSDOS (JWS:1347-1378), PDOS (PDOS:1622-1624; also from its ISR PDOS:1416-1420) |

- JWSDOS may read only **B < 256 bytes** of the last sector before TC (partial-sector loads, JWS:1360-1369). The FDC must accept TC mid-sector: stop DRQ, finish the sector internally, and report normal termination.
- **PDOS checks that ST0 == drive number exactly** (`sub_e937h`, PDOS:1430-1446). If it does not match, it retries ×15 and then reports "Disk I/O error". So TC-terminated commands **must give ST0 = 00|HD|US**, ST1 = ST2 = 00.
- Result C,H,R,N follow the datasheet: TC after sector R (with R < EOT) gives R+1. At EOT without MT it gives C+1 and R=1.

**INT timing (critical):**
- INT must be raised **no earlier than ≈2 byte times (≥ 64 µs ≈ 160 CPU T-states) after the last DACK** in both cases.
- On real hardware this is the CRC read, and it is the window in which TC arrives.
- **If TC arrives inside that window after the EOT sector, report normal termination, not EN.** PDOS reads exactly one sector at R = EOT = 16, and writes TC ~17 µs after the last `INI`.
- MMulator hung exactly here while its INT was synchronous with the last byte. It fixed this with a ≥ 200 T delay (ARCH:20-110). Use about 64-100 µs.

**Seek/Recalibrate:**
- INT is raised when the seek completes. The ROM and PDOS both `HALT` right after the last command byte (DISK:84-88, 154-161; PDOS:1115-1121), so INT must come **after** the CPU reaches HALT. A minimum of 1 ms in fast mode is safe.
- Authentic step time is **20 ms/step**: SRT=6 gives (16-6) ms at 8 MHz, ×2 at 4 MHz; M2200 Specify text gives SRT in 2 ms units.
- INT stays high until Sense Interrupt Status. ST0 = 20|HD|US. With no image or an invalid unit, give ST0 = 68|US (abnormal + SE + NR) or 48|US (IFL style).

### 3.3 Sense Interrupt Status usage

Sense Interrupt Status is used in three places:
1. Once after reset (step c in §2.2).
2. After every Seek or Recalibrate.
3. By PDOS at init (`Sense_int_and_Specify`, PDOS:1094-1101).

With no interrupt pending it returns 80 (one byte). The ROM always reads 2
bytes: the second read happens in the idle phase, where MSR=80, so it just reads
a junk byte. That is harmless.

### 3.4 Specify 03 60 34 (4 MHz clock)

| Field | Value | Meaning |
|---|---|---|
| SRT | 6 | 20 ms per step |
| HUT | 0 | Maximum (512 ms) |
| HLT | 0x1A | 104 ms (PDOS comment: "HLT … = 104 ms", PDOS:3272) |
| ND | 0 | **DMA mode** |

---

## 4. Disk geometry and the images in the repo

### 4.1 Physical format

- **16 sectors × 256 bytes per track, MFM**, sectors numbered 1-16.
- ID cylinder = physical + 1, ID head = side.
- Supported geometries: 35 tracks SS (the official 140 KB disk); JWSDOS also uses 40 or 80 tracks, SS or DS.
- T&M Ch.2 says 35 tr / 16 sec / 256 B = 140 KB (REF:3714-3728; FMT:37-91).

### 4.2 Image files

All the `.dsk` files are **raw sector dumps with no header**: not CPC DSK and not
EDSK. The byte offset of a sector is:

`((cyl × sides) + head) × 4096 + (R − 1) × 256`

This is **cylinder-major, head-minor**. It was verified against the JWS binary
(REF:4355-4370), and I checked it myself by comparing the bytes.

| File | Size | Geometry | Contents | Boot |
|---|---|---|---|---|
| `assets/Disks/diskbasic_1.6uk.dsk` | 143 360 | 35 × 1 | PDOS + Philips Disk BASIC 1.6 UK. First byte **F3** (PDOS signature). Cylinders 3-4 equal `Basic-24 systemtracks.bin` bytes 4K-12K; cylinder 2 is close to its first 4K (only the first 64 bytes were verified to match). | **Yes**, with `Basic-24.bin`. Screen: "Philips Disk BASIC, release 1.6 UK … 27568 bytes free" (HIST:25-27). |
| `assets/P2KM24KB.IMD` | 23 388 | ImageDisk 1.20, 35 cyl × 1 head, 16 × 256, mode 4 (MFM, read at 300 kbps in an HD drive), **cylinder map 1..35** | "Philips P2000M 24K disk basic". Decoded to raw, it equals diskbasic_1.6uk.dsk except cylinders 2 and 7. | Yes, after converting to raw |
| `assets/Disks/volorg.dsk` (also `software/downloads/p2000t_software/disks/diskbasic/`) | 143 360 | 35 × 1 | PDOS **data** disk; its directory starts at offset 0 (VOLORG.BAS, VOLINFO.BAS) | No (it is the drive 2 test disk) |
| `jws-sytem.dsk`, `Spel1.dsk`, `hires_demo.dsk`, `empty-jws.dsk` (assets/Disks and software/downloads/p2000t_software/disks) | 327 680 | 40 × 2 | JWSDOS 5.0 boot code at 0000 (first byte 0x20) and at 0x2000 (cylinder 1 head 0). Label at 0FBF reads "JWS DISK SYSTEM (c)-1986 versie 5.0 NL … DS 40Tr drive". Directories at 0x2800 (side 0) and 0x3000 (side 1) (FMT:93-125). | **Yes**, with any 0x5E BASIC (e.g. the core's BASIC NL 1.1), then `DEFUSR=5:?USR(0)` → "JWS DISK SYSTEM (c)-1986 / versie 5.0 NL" (JWS:2719-2729) |
| `JWS sys disk 5.0NL.cas` | 7 680 | tape | The "JWS Systeem Disk" utility, which writes the JWSDOS system tracks onto a formatted disk | n/a |

**Size → geometry rule (the OSD can override it):**

| Size (bytes) | Geometry |
|---|---|
| 143 360 | 35 SS |
| 163 840 | 40 SS |
| 286 720 | 35 DS |
| 327 680 | **40 DS** (an 80 SS disk has the same size; JWS images are 40 DS) |
| 655 360 | 80 DS |

A raw image has no metadata, so the size is all there is (FMT:506-520).

---

## 5. CTC behaviour needed

**Standard Z8430**, ports 88-8B, clocked from the **2.5 MHz CPU clock**.

**Channel wiring (FSM §3.3.2, REF §5e):**

| Channel | CLK/TRG input |
|---|---|
| ch0 | FDC INT (FCINT) |
| ch1 | /FNR |
| ch2 | Comms; leave inactive |
| ch3 | DEW 50 Hz field pulse (the same pulse the core's `vid_irq` uses) |

Neither the ROM nor JWSDOS/PDOS uses the ZC/TO outputs.

**Control words observed in the software:**

| Channel | Word + time constant | Mode | Purpose / source |
|---|---|---|---|
| all | `01` | ctrl, INT off | Cold start START:468-473; JWS:1310-1315 |
| ch0 | `20` (bit 0 = 0) | Vector base | I=60 → vectors 6020/6022/6024/6026 (START:346-352; DISK:215-220) |
| ch3 | `85` + `01` | **Timer** ÷16, INT | CTC presence probe; must interrupt within ~16 T (START:291-309) |
| ch3 | `D5` + `01` | Counter, rising edge, INT | Keyboard/clock tick every field (START:141-149) |
| ch3 | `01` | INT off | `CTC_disable` (START:136-139) |
| ch0 | `D5` + `01` | Counter, rising edge, INT | FDC completion (DISK:222-225; PDOS:1557-1570) |
| ch1 | `C5` + `01` | Counter, **falling** edge, INT | /FNR during transfers (DISK:108-111; JWS:1382-1385; PDOS:1365-1368) |
| ch1 | `A5` + `FF` | **Timer ÷256**, TC 255 (≈ 26 ms) | PDOS motor-off timeout: its ISR counts about 1020 ticks ≈ 27 s, then `OUT 90,04` (PDOS:439-447, 1635-1660) |
| ch0/ch1 | `03` | Reset | Many places |

**Required features:**
- Timer mode with ÷16 and ÷256 prescalers.
- Counter mode with edge select.
- TC-follows, software reset, and TC=0 meaning 256.
- **IM2 vector** = (base & F8) | ch<<1, put on the bus during M1+IORQ.
- Internal daisy-chain priority ch0 > ch1 > ch2 > ch3, with an interrupt-pending and an in-service latch per channel.
- **RETI (`ED 4D`) snooping** on opcode fetches to clear in-service. The ROM issues RETI even outside interrupts to reset the chain (DISK:62-64).
- Reading a channel returns its down-counter. Nobody reads it (REF:3758-3764).

**Interrupt routing (LOCK-N):**
- When the extension board is fitted, it forces **LOCK-N** low. That disables the CPU board's own interrupt logic (FSM §3.1: "the interrupt control circuitry on the CPU-board is disabled and the interrupts are generated on the extension board").
- So with the board enabled, **/INT = CTC INT only**. The 50 Hz tick reaches the CPU only through ch3, in IM2.
- The monitor's `initkey` detects the CTC and moves the keyboard from IM1/RST 38 to IM2 through 6026. The `keyscan` routine is the same.
- With the board disabled, keep today's IM1 `int_ff` path and FF reads.

---

## 6. Interplay with the existing memory map

The Philips board's RAM (FSM §3.3.1):

| Bank | Address | Size |
|---|---|---|
| BANK0 | A000-DFFF | 16 KB |
| BANK1 | E000-FFFF | 16 KB, seen through an 8 KB window. The **RAMSW flip-flop** (port 94 D0) picks the upper half (1) or lower half (0). |

That gives 48 KB in total. **The extension board is the same thing as the RAM
expansion**. The T&M manual says that with disks, both extensions must be fitted
"since the disk controller software is stored in here" (REF:2232-2236).

| Item | Philips board | Current core | Consequence |
|---|---|---|---|
| A000-DFFF | BANK0 | `xram` (≥ 32 KB setting) | Same |
| E000-FFFF, port 94 | D0 only: 2 × 8 KB | 3-bit bank number 0-5 (80 KB setting; M2200/ifilot-style) | **Compatible**: all disk software writes only 00 and 01 (START:551-572, 837-881; DISK:48-49, 117-118; PDOS:1584-1660) |
| Bank use | Bank 0 = user data, **bank 1 = DOS** (PDOS/JWSDOS code and directory buffers F000-FFFF) | – | The DOS overwrites bank 1 |
| Required size | memsize==3 | 80 KB | **Disk support requires the 80 KB setting.** With 40 KB, banks 0 and 1 alias each other, so the RAM test still passes but the DOS then corrupts user RAM. Recommendation: the OSD "Disk: on" option forces or requires 80 KB. |
| 95-97 | Aliases of 94 on the Philips board | 94 only | Optional. JWSDOS's M2200 RAM-disk probe writes 95-97. On a board that aliases them to 94 (inferred from M2200-implementation.md §2.2), those writes would switch the bank. MMulator decodes 94 only, and JWS boots there. Recommendation: decode 94 only, as M2200-new does, so 95-97 are no-ops and read FF. |
| Port 70 (DISA) | PDOS writes FF/00 around transfers (PDOS:1374, 1436-1437) | Ignored | No effect on the T. Fine. |

---

## 7. Recommendation: u765 vs a purpose-built FDC

**What `u765.sv` (Amstrad/Spectrum +3, GPL-2+) provides (U765:33-57, 410-460):**
- Image formats: CPC "MV - CPC" DSK and "EXTENDED" EDSK only. The header's first byte must be 'M' or 'E', otherwise the image is rejected.
- Two drives.
- Polled non-DMA MSR protocol (EXM/RQM).
- Ports: `a0/nRD/nWR/din/dout`, `ready/motor/available`, and the MiSTer `sd_lba/sd_rd/sd_wr/sd_buff_*` interface.

**What it lacks for the P2000:**
- **No INT output, no TC input, no DRQ/DACK.** All three are essential here: INT for the HALT and the boot-loop exit, TC for every JWSDOS/PDOS sector read, DRQ for every byte.
- No /FNR.
- No 4-unit mapping.
- Raw images would need offline or on-the-fly conversion to EDSK.
- It models a real track layout (gaps, sync, weak sectors), which the P2000 does not need.

Adding TC and INT means editing deep inside its 1 500-line command state machine.
DMA-mode MSR and result semantics would also have to be retrofitted.

**Recommendation: write a small purpose-built `p2000_fdc.sv`** (estimated 600-800
lines), using u765 only as a reference for the SD buffering pattern.
- Raw-image addressing is a single multiply-add.
- It needs about 9 commands.
- Its timing is set by a few counters (byte period, post-transfer INT delay, seek delay, /FNR timeout).
- The core is GPL-2, so u765 snippets (GPL-2+) could be reused legally if they help.

---

## 8. Minimal implementation plan

**1. `p2000_ctc.sv`: Z80 CTC** (§5)
- IM2 vector on `~m1_n & ~iorq_n`, and RETI snoop on M1 opcode reads.
- In `p2000t.sv`, `d_to_cpu` must return the CTC vector during interrupt acknowledge. Today it returns FF because `io` requires `m1_n`.

**2. `p2000_fdc.sv`: the µPD765 subset**
- Phases: Idle → Command → Exec → Result.
- Commands: Specify, Recalibrate, Seek, Sense Interrupt Status, Sense Drive Status, Read Data (06, MT/MF/SK tolerated), Read Track (02), Write Data (05), Format (0D), Read ID (0A, returns C = pcn+1, R = 1, N = 1). Anything else is invalid and returns 80.
- MSR values as in §1.4.
- DMA-mode DRQ/DACK, TC handling, and INT timing as in §3.2.
- Reset/polling INT on reset release (§2.2 c). **Dropped (2026-12-02):** the drive motors are off at the reset, so READY does not change; MCPM enables the controller, programs CTC ch0 more than 1 ms later and waits for its Recalibrate's INT edge, which a pending polling INT hides. The monitor takes Sense Interrupt = 80 (nothing pending) as well; ifilot's emulator raises no polling INT either.
- /FNR generation (§2.3).
- Per-drive PCN (physical cylinder).
- Write-protect: ST3 bit 6, and ST1 NW on writes.
- The ST3 two-side bit (TS) comes from the image geometry.

**3. Disk-image backend**
- MiSTer `img_mounted` slots 1-2 (the tape already uses one SD slot).
- **One 4 KB track buffer per drive** (dpram).
- On a data command, if the (cylinder, head) differs from the buffered one, flush any dirty 512-byte blocks, then read 8 SD blocks: LBA = ((cyl × sides + head) × 4096) / 512.
- Hold DRQ until the buffer is valid. That is also the "rotational latency".
- An access beyond the image size gives ND/MA (IC=01, ST1=04 or 01).
- Writes mark blocks dirty and are written back at track change and at motor-off.

**4. Glue in `p2000t.sv`**
- Decode for ports 88-8B, 8C-8F, 90-93.
- Port 90 latch with power-on value 00.
- `irq_n = disk_en ? ~ctc_int : ~int_ff` (LOCK-N).
- `vid_irq` pulse goes to CTC CLK/TRG3.
- Port 94 unchanged; force mem_size = 3 when the disk is enabled.
- **With the disk disabled, ports 80-9F must still read FF**, so tape-only behaviour is unchanged.

**5. OSD options**
- "Disk controller: off/on". Changing it requires a reset.
- Mount Drive 1 / Drive 2 (`.dsk`).
- Write-protect toggle.
- Geometry override (auto / 35SS / 40SS / 40DS / 80DS).
- "Disk speed: authentic/fast". Fast still keeps the ≥ 64 µs INT guard and the ≥ 1 ms seek INT.

**6. Optional later:**
- 4 drives.
- 95-97 aliasing.
- An IMD → raw converter script, run offline in Python, for `P2KM24KB.IMD`.

## 9. Test plan

All tests run in Verilator (`verilator/p2000t_sim.sv`) first, then on mister126.

| # | Setup | Expected |
|---|---|---|
| 1 | Disk off, BASIC NL 1.1, 80 KB | Exactly today's behaviour (IM1 tick, keyboard works, tape works). Regression check. |
| 2 | Disk on, **no image**, BASIC NL 1.1 | Probe passes → `getdos` → recalibrate → read → **/FNR → ch1 ISR → `getdos` returns** → normal BASIC screen. The keyboard now works through CTC ch3 (IM2, vector 6026). Check in the trace: `IN 8C` = 80; ch3 probe `85/01` interrupts. |
| 3 | Disk on, `Basic-24.bin` + `diskbasic_1.6uk.dsk` in drive 1 | Trace: SPECIFY `03 60 34`, `07 01`, `42 01 01 00 01 01 10 0E 00` ×2, then 8 KB in bank 1 with E000 = F3. Screen: **"Philips Disk BASIC, release 1.6 UK", "27568 bytes free"** (HIST:25-27). |
| 4 | Same as 3, plus `volorg.dsk` in drive 2: `SYSTEM B`, `FILES`, `RUN"VOLORG"` | Directory listing, then VOLORG runs. This exercises Read Data 46 with varying R, EOT=16, one sector + TC, and the R=16 last-sector INT timing (ARCH:20-110). |
| 5 | Disk on, BASIC NL 1.1 + `jws-sytem.dsk` (40 DS) | Boot loads cylinders 0 and 1, head 0 into bank 1 (E000 = 0x20, F000 = image 0x2000). `DEFUSR=5:?USR(0)` → cyan double-height **"JWS DISK SYSTEM (c)-1986 / versie 5.0 NL"**. Directory commands then read side 0 at 0x2800 and side 1 at 0x3000 (head 1 via `xor 4`). |
| 6 | JWSDOS SAVE to `empty-jws.dsk` with write-protect off, then on | The file appears. With write-protect on: "disk beveiligd" (ST3 bit 6, JWS:1320-1332). |
| 7 | Remove the disk mid-session (JWSDOS) | "controleer disk" through ch1 /FNR (JWS:1923-1925) |

**Test-bench hooks worth adding:**
- A trace of every FDC command and result byte, plus CTC vector delivery.
- A check that no INT edge arrives before the CPU's HALT after a seek or recalibrate.
