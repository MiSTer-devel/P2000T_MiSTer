# P2000M model: implementation spec (everything except the floppy controller)

Status: research spec, 2026-12-02. No RTL has been changed. The floppy controller
(uPD765, ports 8C-90), its CTC (88-8B) and the MultiWare ports (95-97) are
specified separately. They come up here only where they meet the rest of the
machine.

Source abbreviations used below:

| Tag | Path |
|---|---|
| FSM | `refs/docs/service/FieldSupportManual.txt` (OCR of the P2000 Field Support Manual, the same document as ifilot `literature/P2000MT_Field_Support_Manual.pdf`) |
| FSM-docx | `refs/emulators/Prefsmaster_MMulator/docs/P2000T&M Field Service manual.docx` (retyped; section numbers given) |
| IF | `refs/emulators/ifilot_p2000m-emulator/` (GPL-3) |
| VGA | `refs/fpga/ifilot_p2000m-video-to-vga-adapter/` (GPL-3 / CC-BY-4.0 README) |
| SIG | `refs/fpga/ifilot_p2000m-video-signal-analysis/` (scope capture `data/SDS00001.bin`, CH1 HSYNC / CH2 VIDEO / CH3 VSYNC, 250 MS/s) |
| MAME | `mamedev/mame` master `src/mame/philips/p2000t.cpp` (fetched 2026-12-02; line numbers are for that copy) |
| MON | `refs/emulators/Prefsmaster_MMulator/docs/Monitor Documented Disassembly/` (facts only, no code copied) |
| PM | `refs/emulators/Prefsmaster_MMulator/docs/P2000T-reference.md` (no licence: facts only) |

---

## 1. P2000T vs P2000M: what differs

The M is the T's CPU board in a "basic cabinet" with a separate video board that
replaces the T's SAA5050 video section. It drives a monochrome monitor in a second
cabinet, which also holds up to two floppy drives. FSM-docx §1.1 says: "The basic
cabinet includes the same functions as the T-version". FSM:164-165 and FSM-docx
§2.5.2 say the main difference is the video generation.

| Item | P2000T (current core) | P2000M | Source |
|---|---|---|---|
| CPU | Z80 2.5 MHz, IM 1 | **Same**, 2.5 MHz | MAME:663 (the M inherits `p2000t()`, MAME:698-701); IF `p2000_machine.cpp:283` (2 500 000/50 cycles per frame) |
| Monitor ROM | `p2000.rom` 4 KB, CRC32 `650784a3`, SHA1 `4dbb28ad…`; already in `software/roms/p2000.rom` | **Same file**. The monitor detects the model itself | MAME:720,725; IF `assets/roms/README.md` ("common to the P2000T and P2000M"); MON `Startup.asm:507-529` |
| Character generator | SAA5050 (teletext, 6x10 in a 12x20 cell, colour) | **New 8x12 mono ROM**, 256 glyphs, in two parts: `p2000m_charrom_upper.bin` 2048 B, CRC32 `431fd38b` (lines 0-7), and `p2000m_charrom_lower.bin` 1024 B, CRC32 `3a3c79ab` (lines 8-11) | IF `assets/charrom/`; FSM §3.2.4 ("one for the upper 8 scan lines … one for the lower 4"). MAME's `p2000.chr` (CRC `78c17e3e`, MAME:728) is marked BAD_DUMP and is a 6x10 guess. Do not use it |
| Text | 40x24 visible from 80-byte rows, scroll register picks the window | **80x24**, all 80 bytes of each row shown, no scroll | FSM-docx §2.5.2; IF `technical-notes.md:66` |
| 5000-57FF | 2 KB char RAM, bit 7 = cursor (inverts the cell) | **Same address and layout** (row r at 5000+80r, 1920 bytes used). Bit 7 is still the cursor, but it is drawn as a blinking underline | FSM-docx §3.2.3; MAME:463 |
| 5800-5FFF | Nothing; reads FF | **2 KB x 4-bit attribute RAM**, one nibble per character cell, same offset as the character | FSM:164-165, FSM-docx §3.1.1 table ("Attributes(M): 5800h-5FFFh (bits 0-3)"); MAME:464; IF `p2000_machine.cpp:526-529` |
| RAM | 16/32/40/80 KB options (core) | Same decode. The monitor counts 16/32/48 KB, where 48 KB = 6000-DFFF plus **two** 8 KB banks at E000 via port 94. The IF emulator uses exactly 48 KB (32 KB + 2x8 KB) | FSM-docx §4 ("user RAM can be 16, 32 or 48k"); MON `Startup.asm:531-573`; IF `p2000_machine.h:109-112`, `.cpp:397-399` |
| Port 30-3F (out) | Scroll register, bit 7 = video off | **Not used** (the M video board has no scroll register). Ignore writes | FSM-docx §3.1.2 port table ("Scroll register (T-version)") |
| Port 70-7F (out) | Ignored | **DISAS**: D1 = 1 gives the CPU priority on video RAM. The monitor writes FF before tape transfers and 00 after | FSM:860-873; MAME:419-434; MON `Cassette.asm:372-429` (`off_M`/`on_M`); PM §5 "Port 0x70 has a SECOND… user" |
| Video RAM wait | None | **/WAIT** while the CPU accesses 5000-5FFF during **line 11 of any character row**, unless DISAS = 1 | FSM:1103-1106, FSM-docx §3.2.1 |
| Keyboard | 10x8 matrix, ports 00-09 | **Same matrix and same ports** (same basic cabinet). IF's key map is the T map | IF `display_widget.cpp:76-100`; MAME uses the `p2000t` input ports for both (MAME:733) |
| Interrupt | SAA5020 DEW edge every 20 ms, latched while port 10 bit 6 (KBIEN) is 1; IM 1 | **Same latch**. The source is the video board's `R2425` (rows 24-25) signal, still 20 ms | FSM:680 ("DEW or R2425-N for T- and M-version respectively"); FSM:1189-1191 |
| CTC 88-8B | Absent | Absent on a bare M. It is on the floppy/extension board. When present, the monitor switches to IM 2 and the 20 ms tick clocks CTC channel 3 | MON `Startup.asm:132-149, 292-316`; IF `p2000_machine.cpp:281` |
| Beeper | Port 50 bit 0 to TV audio | Same port. It drives a beeper on the CPU board | FSM-docx §3.1.2 |
| Cassette (MDCR) | Present | **Disputed.** MAME keeps the MDCR on the M (MAME:698-701 inherits it). IF reports "no cassette" (port 20 reads F7, IF `p2000_machine.cpp:352-353`). One owner of a real P2000M says it has no MDCR (PM §3a "Model selector"). The FSM says the basic cabinet has the same functions as the T. Recommendation: **keep the MDCR available on M** (harmless, useful) | as cited |
| Printer/serial | Port 10 bit 7 / port 20 bits 0-1 | Same | FSM-docx §3.1.2 |
| Video output | PAL TV/RGB, 50 Hz | Separate TTL **VIDEO + HSYNC + VSYNC** on a DIN-5 to the internal monitor, 12 MHz dots, 50.1 Hz | VGA `README.md` "Video capture"; FSM §3.2.2 |

How the monitor detects the model (MON `Startup.asm:507-529`): it tests 5800 with
the mask `0F`. A failure at the first byte means T. Otherwise it writes `05`, reads
it back and masks with `0F`. A match sets bit 0 of `type_T_M`. On an M, the
start-up message is then shifted 20 columns right (`Startup.asm:807-833`), and the
status characters at 500E+n get attribute `F5` (blink + graphic, `Startup.asm:359-372`).
**A failure after the first byte prints `CALL SERVICE`**, so the attribute RAM
must hold every 4-bit value.

---

## 2. Video hardware (FSM §3.2.2-3.2.4, measured by SIG/VGA)

### 2.1 Raster timing

| Parameter | Value | Source |
|---|---|---|
| Dot clock | **12 MHz** crystal (V12M). Measured 768 dots / 63.98 us = 12.004 MHz | FSM:1158ff; my measurement of SIG `SDS00001.bin` |
| Character | 8 dots (the glyph's 8 bits, no extra spacing column) | FSM §3.2.2 ("8 dots … including the spacing") |
| Line | **96 characters = 768 dots = 64.0 us** (measured 63.98 us = 15.63 kHz) | FSM:1163-1165; SIG |
| Active (DE) | Characters **C06-C85** = dots 48-687 (640 px, 53.3 us) | FSM:1167 ("C0686"); MAME:706 `set_raw(12M, 768, 48, 688, …)` |
| HSYNC (HOSY) | C92 to C00 **or** C92 to C16 (strap). Measured **13.34 us = 20 chars**, so the C92-C16 strap; positive pulse at the DIN | FSM:1171-1173; SIG `render_timing_diagram.py:166-170`; my measurement (high 13.34 us, low 50.64 us). The VGA PIO treats the signals as active-low *after* its inverting Schmitt buffer, so they are active-high at the DIN (VGA `p2000m_capture.pio:7-10`, `README.md` table) |
| Scanlines per row | 12 (L0-L11; L11 = refresh-fetch line; L9 = underline line) | FSM:1180-1185 |
| Rows per frame | **26 rows = 312 lines**, non-interlaced | FSM:1187-1189; MAME:706 |
| Frame | 312 x 63.98 us = 19.96 ms = **50.096 Hz** (VGA quotes 50.095 Hz) | SIG; VGA `README.md` |
| Visible rows | Hardware rows **R01-R24** = lines 12-299 (288 lines). Video-memory row n is shown in hardware row n+1 | FSM:1236-1244 (counter reset at row 24, so ROW1 data is fetched in line 11 of row 0); VGA "P2000M source timing"; MAME:706 (`vbstart 12, vbend 300`) |
| VSYNC (VESY) | One character row (12 lines), during **hardware row 24**, positive at the DIN. Its trailing edge starts row 25. It starts about 2.8 us after an HSYNC leading edge | FSM:1192-1197; VGA `p2000m_capture.pio:26-39`; my measurement (VS high 12.00 lines, period 312 lines) |
| Interrupt R2425 | Active for rows 24-25; one per frame (20 ms) | FSM:1187-1191 |
| Native frame | **640 x 288** | IF `display_widget.cpp:22-23`; VGA README |

Note: the hardware HSYNC (C92-C16) overlaps the first 10 active characters, and VSYNC
overlaps the last visible row. The internal monitor is happy with this, but a
MiSTer scaler or analog output is not. Keep the authentic DE window and move the
sync pulses into blanking (section 5.3).

### 2.2 Memory, fetch and attributes

| Item | Detail | Source |
|---|---|---|
| Char RAM byte | bits 6-0 = character code; **bit 7 = cursor (DCUR/RCUR)**, not sent to the character ROM | FSM §3.2.3-3.2.4 (FSM-docx lines "PAGE MEMORY VIDEO … last bit contains the cursor information") |
| Attribute nibble | **bit 0 = graphic (DGRA), bit 1 = underline (DU), bit 2 = blink (DBLI), bit 3 = inverse (DINV)**. Bits 7-4 are not stored | FSM:1228-1229 + Fig 3.12; FSM-docx §3.2.3 ("loaded … from data bit DU0-3 respectively"); IF `display_widget.cpp:381-395`; MAME:276-305 |
| Refresh | The CPU-board-side row buffer is loaded in line 11 of each row (C04-C90), 80 consecutive addresses for char + attr together (a 12-bit-wide read) | FSM:1097-1106, 1246-1248 |
| Char ROM address | {GRA, code[6:0], LC[3:0]}. The FSM notes that one 4Kx8 ROM can replace the two | FSM-docx §3.2.4 ("can also be found by one ROM circuit of 4K8") |
| IF file layout | **Scanline-major**: `upper[line*256 + code]` for lines 0-7, `lower[(line-8)*256 + code]` for lines 8-11, where code = {attr.bit0, char[6:0]}. MSB = leftmost dot | IF `display_widget.cpp:112-138, 430-441`; checked by dumping glyphs (`A`=41h has rows 1-7, `g`=67h has a descender to row 10, FFh is solid) |
| Glyph set | 00-7F = alphanumerics (00-1F and 20 are blank). 80-FF = the graphics bank: A1-BF and E0-FF are **2x3 mosaics**, each block 4 dots wide by 4 lines high, filling the 8x12 cell. C3, C4, CC, D0 and D4 are symbols (D4 = a cassette icon that the monitor uses as its tape status). The rest of 80-DF is blank | dump of IF charrom (section 7) |
| Mixer order | `dots = ROM(code)`; on line 9, `dots |= (UL or CUR)`; when the blink phase is off and (BLI, or CUR on line 9), `dots = 0`; `dots ^= INV`; then AND with DE (C06-C85, R01-R24) | FSM-docx §3.2.4 last paragraph ("When attribute underline or cursor is active during line 9 … When either the cursor (CUR9) or the blinking (BLI) … blanked … inverted when the inverse attribute is active … anded with the displayable area") |
| Underline line | **FSM says line 9**. IF and MAME draw it on cell row 10 (IF `display_widget.cpp:394-396`, MAME:304-305). Make it a localparam (default 9, per FSM) and check it with the Maintenance 2 cartridge's UNDERLINE test (FSM-docx §4 "In the M-version three lines are displayed to check the UNDERLINE, FLASH and INVERT") | conflict noted |
| Cursor | Blinking underline on line 9 wherever char bit 7 = 1. IF ignores bit 7. MAME draws a block (MAME:300-302, marked TODO). Follow the FSM | FSM-docx §3.2.4 |
| Blink rate | BLIFR comes from "a timer circuit" with no frequency given. IF and MAME use 25 frames on / 25 off (1 Hz) | IF `display_widget.cpp:363`; MAME:266 |
| Colour | Mono, one level. **No half intensity, no colour, no double height, no scroll, no 40-column mode, no bitmap mode** | FSM:164-165 (only 4 attribute bits) |
| Phosphor | Not specified. IF offers green `#00FF41`, amber `#FFB000` and white `#F2F0E6` | IF `display_widget.cpp:34-36` |
| Optional | PM mentions a P2000M 512x256 graphics card. There is no documentation in refs, so it is out of scope | PM §5a "Do NOT conflate…" |

### 2.3 Generating it from the 60 MHz clk_sys

The existing `ce_pix` (60/5 = **12 MHz**, `rtl/p2000_clocks.sv`) is exactly the
P2000M dot clock. The T raster already uses `H_TOTAL = 768` at that rate
(`rtl/p2000_video.sv:43`), so both models share the line length, `CE_PIXEL` and
`CLK_VIDEO`. Only V_TOTAL changes (T 313, M 312).

| Counter (on ce_pix) | Range | Use |
|---|---|---|
| `hc` | 0-767 | `ch = hc[9:3]` (0-95), `dot = hc[2:0]` |
| `vc` | 0-311 | `row = vc / 12` (0-25), `ln = vc % 12`. Keep separate `ln`/`row` counters rather than dividing |
| DE | `ch` 6-85 and `row` 1-24 | |
| Fetch | at `ch = k+5` (one character early) | address `(row-1)*80 + k` to char RAM and attr RAM (both 11-bit). Next 60 MHz clock: character ROM at `{attr[0], q[6:0], ln}`. Latch {pattern, UL, BLI, INV, CUR} |
| Shift | load at `dot == 0` of `ch = k+6`, shift on every ce_pix | 5 clk_sys per pixel and 40 per character leave ample BRAM latency |
| irq | 1-clock pulse at `vc == 24*12` (start of R24), `hc == 0` | feeds the existing KBIEN latch (`rtl/p2000t.sv:201-206`) |
| line11 | `ln == 11` | for the optional /WAIT (section 5.2) |

---

## 3. How the emulators boot the P2000M

| Emulator | ROM / media | Notes |
|---|---|---|
| IF default | `assets/roms/p2000.rom` + `assets/software/cartridges/basic.bin` (BASIC NL 1.1, CRC32 `9d9d38f9`, identical to `software/roms/basic.rom`) | IF `p2000_machine.cpp:118-134`; README "Start exploring". The CTC and FDC are always present in IF (`p2000_machine.cpp:385-396`), so its monitor runs in IM 2 via CTC ch3 |
| IF SD CP/M (**no floppy**) | slot 1 = `sd_cpm.bin` (8 KB boot ROM + FF pad, CRC32 `7c8d2b9e`). The **CP/M co-board** is installed. Slot 2 = **P2000T SD cartridge** with an SD image expanded from `assets/software/sd_cpm/p2000m-sd-template.img.gz` (81 MiB). The GUI downloads newer media from `github.com/ifilot/p2000m-cpm` releases (`src/sd_cpm_updater.cpp:23`); `src/sd_image_template.cpp` only gunzips the template into a new image | IF `src/main_window.cpp:508-520`; `assets/software/sd_cpm/README.md`; `UPSTREAM_DESIGN.md` "Boot and CPU memory" |
| IF floppy systems | `mcpm.bin` + `disks/mcpm_system.bin` (Philips MCPM 2.2, co-board); `cpm_nater.bin` + `cpm_seeters_system.bin` (co-board); `ucsd_pascal.bin` + `ucsd_pascal_system.bin` | IF `p2000_machine.cpp:136-189`; `assets/software/README.md` |
| MAME `p2000m` | Same `p2000.rom` plus the bad `p2000.chr`; cartridge slot; MDCR. No FDC/CTC; marked MACHINE_NOT_WORKING | MAME:698-733, TODO list MAME:7-16 |

SD CP/M boot chain (IF `assets/software/sd_cpm/UPSTREAM_DESIGN.md:14-41`):
1. The monitor validates the cartridge header and checksum, then jumps in.
2. The cartridge copies a switch stub to stock 9000 and F000, then does `OUT (20h),80h`. This latches the co-board CP/M map, and execution continues at the mapped E000 (the cartridge slice).
3. It initialises SDHC in SPI mode (CMD0/8/55+41/58), reads the header at LBA 15 and 32 sectors from LBA 16 into A000-DFFF (co-board SRAM), checks them, and jumps to A000.
4. The console scans the keyboard matrix directly and writes F000-FFFF (video RAM in the CP/M map). It uses no interrupts, no CTC, no FDC and no ports 95-97 (`UPSTREAM_DESIGN.md:101`).

### 3.1 Screens to expect (usable before any floppy work)

| Setup | Expected screen | Source |
|---|---|---|
| M, **no cartridge** | Memory tests (video RAM and attribute RAM are cleared to 00). Then the start-up text, **centred for 80 columns**: `P H I L I P S` on row 6, cols 34-46; `MICROCOMPUTER` on row 9, cols 34-46; `P2000` on row 12, cols 38-42. The teletext codes 06/0D in front of each line are blank glyphs. Then the monitor waits for a tape; while it polls, a blinking cassette icon (glyph D4) may appear at row 0, col 17 | MON `Startup.asm:443-466, 651-660, 807-833, 359-372`; `Cassette.asm:68-70` |
| M, attribute RAM broken (e.g. only some bits stored) | `CALL SERVICE` at row 0, col 18, then a hang | MON `Startup.asm:440-441, 461-466, 509-512` |
| M + BASIC NL 1.1 | Row 0: `PHILIPS CASS TTE BASIC`. The E at col 14 is **blank and blinking**, because the monitor left attribute F5 (graphic + blink) there; glyph C5 is blank. Then `Versie 1.1 NL`, `39542 bytes vrij` (48 KB-class map: 6000-DFFF + one E000 window), and `Ok` | IF `docs/screenshots/basic.png`; MAME:277-278 ("bogus blinking with basicnl CASS`E`TTE"); MON `Startup.asm:359-372, 601-612, 646` |
| M + `screentest.bin` (IF, GPL-3, from VGA `screentest/`) | 80x24 ruler `00|.......10…70.....|`, with a boxed `SPACE: MATRIX` and a running `00:00:17` timer. SPACE cycles through timer / matrix / **character map** (80-FF shown with the graphic attribute) | IF `docs/screenshots/screen-test.png`; VGA `screentest/screentest.asm:7-8, 101-125, 386-388` |
| M + `Maintenance 2.bin` (`software/roms/cartridges`, CRC32 `3eaba205`, first byte 58h, so the monitor hands over at once, `Startup.asm:478-479`) | Philips service menu. Its SCREEN CHARACTER, GRAPHIC and SPECIAL (underline/flash/invert) tests exercise the whole M video | FSM-docx §4 "Screen character test", "Graphic test"; MAME:269 |
| M + co-board + SD cart + `sd_cpm.bin` | `P2000M SD SYSTEM … CP/M 2.2 compatible` banner with inverse bars, a drive table and `A>` | IF `docs/screenshots/cpm.png` |
| T (regression) | Unchanged: double-height cyan `P H I L I P S` / `MICROCOMPUTER` / `P2000` at 40 columns | existing core |

---

## 4. Software for the P2000M

| Software | Needs | Location |
|---|---|---|
| Monitor `p2000.rom` | none | `software/roms/p2000.rom`; IF `assets/roms/p2000.rom` (identical) |
| BASIC NL 1.1 and other T cartridges (text-only programs work; teletext colour/graphics programs show control codes as blanks and mosaics as letters) | none | `software/roms/basic.rom`, `software/roms/cartridges/*` |
| `.cas` tapes | MDCR (if kept on M) | `software/mame_cass`, `software/downloads/...` |
| VID2VGA **screentest** (GPL-3) | none (best first test) | IF `assets/software/cartridges/screentest.bin` (CRC32 `acf75909`); source VGA `screentest/screentest.asm` |
| Maintenance 1/2 (`MAINT1.bin`, `Maintenance 1.bin`, `Maintenance 2.bin`) | none | `software/roms/cartridges/` |
| SD cartridge diagnostics `sdtest.bin` | SD cartridge | IF `assets/software/cartridges/sdtest.bin`, source `assets/software/sdtest/sdtest.asm` |
| **P2000M SD CP/M 2.2** (`sd_cpm.bin` + SD image; HELLO, COPY, CPMTEST, ASM, DDT, DUMP, ED, LOAD, PIP, STAT) | co-board + SD cartridge, **no floppy** | IF `assets/software/cartridges/sd_cpm.bin`, `assets/software/sd_cpm/` |
| Philips MCPM 2.2 | FDC + co-board + disk | IF `cartridges/mcpm.bin` (8 KB repeated twice, CRC32 `8107dbed`), `disks/mcpm_system.bin`/`.hfe`; repo `software/roms/cartridges/MCPM.bin` (8 KB, `7e42295f`), `MCPM-system.bin` |
| Nater CP/M (NBIOS/P2DOS/ZCPR2) | FDC + co-board + MultiWare 95-97 | IF `cartridges/cpm_nater.bin` = repo `software/roms/cartridges/CPM Nater.bin` (`3b1f4d1e`); IF `disks/cpm_seeters_system.bin`; repo `Seeters.bin` |
| UCSD Pascal | FDC + disk | IF `cartridges/ucsd_pascal.bin` = repo `UCSD Pascal.bin` (`58a11897`); IF `disks/ucsd_pascal_system.bin` |
| CP/M core utilities | (on the disks) | IF `assets/software/cpm_core/*.com` |
| JWS/Philips Disk BASIC, BIS, GOS, NeboCalc, PDOS, etc. | FDC | `software/roms/cartridges/`, `software/downloads/p2000t_software/disks/` |
| V24 terminal programs (CP/M, ~1985) | CP/M | `refs/docs/peripherals/V24 P2000M interface.ocr.txt` (documentation only) |

Not relevant to the M (do not reuse): the M2000/MAME "80-column card" (`refs/emulators/p2000t_M2000/src/P2000.c:96-97,195`; MAME `port_0x_w`/`port_7x_r`, MAME:186-199, 486-487) and the Prefsmaster `EightyColumnBoard.cs` / 1986 newsletter board. Both are **P2000T** add-ons that run the SAA5050 at 12 MHz (PM §5a "THREE separate things").

---

## 5. Implementation plan (minimum disruption)

### 5.1 Configuration

| OSD item | Bits | Behaviour |
|---|---|---|
| `O[22],Model,P2000T,P2000M;` (main page, above Memory) | free bit 22 (in use: 0, 2-4, 6-21) | Add it to `pending` / `cfg` like `status[3:2]` (`P2000T.sv:146-147`), so it applies on reset |
| `P2O[24:23],Monitor colour,Green,Amber,White;` | M only (`h`-hide when T) | Phosphor colour |
| Later: `O[25],CP/M co-board,Off,On;` and `S1,IMG,SD card;` | M only | Section 5.4 |

### 5.2 RTL changes

| File | Change |
|---|---|
| `rtl/p2000m_video.sv` (**new**) | Same port style as `p2000_video`, plus `attr_addr/attr_q` (or a shared 11-bit address with a 12-bit read), `disa`, outputs `line11`, `irq` (at R24) and mono `v`. Implements section 2.3 with a 4 KB character ROM init file (`p2000m_charrom.hex`, address `{gra, code7, ln4}`, lines 12-15 = 00) built from the two IF bins by a small script in `tools/`, the same way `FONT_HEX` is handled now |
| `rtl/p2000t.sv` | New input `model_m`. (a) `attr_sel = a[15:11] == 5'b01011`. Add a 2Kx4 `dpram` (CPU port: write `d[3:0]`; read `{4'hF, q}`, or FF when `!model_m`, which keeps T detection). (b) Instantiate both video modules and mux r/g/b/syncs/blanks/irq on `model_m`, or generate only the active one. (c) Port 70: latch `disa <= d[1]` on M. (d) Port 30 is ignored on M (do not blank the video). (e) Optional /WAIT: `WAIT_n = ~(model_m & mem & (vram_sel|attr_sel) & line11 & ~disa)`, held until `line11` ends. The T80pa `WAIT_n` is currently tied to 1 (`p2000t.sv:109`). Add the WAIT and DISAS together: the monitor sets DISAS for tape timing (MON `Cassette.asm:372-429`, FSM:871-873). Without WAIT, DISAS has no effect |
| `P2000T.sv` | CONF_STR entries; pass `model_m`. Video: `V_TOTAL`/blanks come from the module. Aspect `ARX:ARY` = **41:30** for M (by the same reasoning as the T's 59:48: 53.33/52 x 4 : 288/288 x 3), else 59:48. Expand the mono `v` to RGB with the phosphor colour. `CE_PIXEL`/`CLK_VIDEO` stay the same |
| `rtl/p2000_clocks.sv` | No change (ce_pix = 12 MHz) |
| `rtl/p2000_keyboard.sv`, MDCR, serial, joystick | No change |
| `files.qip`, `verilator/` | Add the new module and hex; add `model_m` to `p2000t_sim.sv`; add a frame-dump test |

### 5.3 MiSTer-friendly sync (inside blanking)

| Signal | Authentic | Output |
|---|---|---|
| HBLANK | outside C06-C85 | **same** (hc < 48 or hc >= 688) |
| HSYNC | C92-C16 (overlaps active) | **C88-C94** (hc 704-751, 4.67 us; front porch 1.33 us, back porch 5.33 us) |
| VBLANK | outside R01-R24 | **same** (vc < 12 or vc >= 300) |
| VSYNC | R24 (overlaps active) | **vc 302-304** (3 lines) |

Optional later: an "authentic sync" OSD toggle for direct-CRT users.

### 5.4 Making the M useful without a floppy: co-board + SD cartridge

| Block | Ports / decode | Size | Source |
|---|---|---|---|
| CP/M co-board (rev 0.7) | Any **write** to 20-2F latches D7 = CP/M map, D0 = window enable, and **A13-A11 = bank** (T80 drives A on A15-8 for `OUT (n),A`, and B for `OUT (C)`). Reset clears the latches. Mapped view: 0000-1FFF = stock 8000-9FFF; 2000-3FFF = stock 6000-7FFF (`a ^ 2000h` on the 16 KB base RAM); 4000-7FFF = stock A000-DFFF (or co-board bank 1-7 when the window is on and bank != 0); 8000-9FFF = the stock E000 window (port-94 bank); A000-DFFF = co-board SRAM bank 0; E000-EFFF = cartridge bytes 2000-2FFF (ROM); F000-FFFF = video + attribute RAM 5000-5FFF | 16 KB minimum (bank 0); 128 KB for banks 1-7 | IF `technical-notes.md:36-64`, `bank-switching.md:9-23`, `p2000_machine.cpp:406-415, 482-547` |
| P2000T SD cartridge (PCB v6+) | 40: rd = SPI RX / wr = TX latch; **41 wr = start transfer** (TX out, RX in); 42 wr = deselect; 43 wr = select; 44 = LEDs; 48/49 = SRAM address low/high; 4A = ROM bank; 4B = SRAM bank (0/1); 4C rd = FF; 4D = SRAM data (no auto-increment) | 128 KB SRAM | IF `p2000_sd.cpp:274-309`, `p2000_sd.h:9-10`; hardware `refs/fpga/ifilot_p2000t-sdcard/README.md:59` |
| SD card behind SPI | SDHC in SPI mode: CMD0/8/55/41/58, CMD17/24 (block addressing). Back it with hps_io `sd_lba/sd_rd/sd_wr` on an `S1,IMG` slot. Reuse the usual MiSTer `sd_card.sv` SPI SD emulator, or write a byte-level responder | — | IF `p2000_sd.cpp:138-272` (command set and transfer) |

BRAM: attribute 1 KB + charrom 4 KB is trivial. The co-board (16-128 KB) and SD SRAM
(128 KB) take roughly 144-256 KB more. Check the fitter report; move them to SDRAM
if M10K is short. The SD cartridge also works on the T, so it can be built
independently of the model.

### 5.5 Order of work

1. Charrom hex plus `p2000m_video.sv` in Verilator, fed from a VRAM/ATTR file. Compare against a reference render built with IF's algorithm (`display_widget.cpp:357-399`).
2. Attribute RAM, the model switch and port 70 in `p2000t.sv`. Boot with no cartridge and check the centred `P H I L I P S` screen. Boot BASIC and check `PHILIPS CASS TTE BASIC … 39542 bytes vrij / Ok`.
3. `screentest.bin` and the Maintenance 2 SPECIAL test, to settle the underline line, cursor and blink.
4. MiSTer top: OSD, aspect ratio, phosphor colours, sync relocation. Test on hardware (mister126, per the existing build/test loop).
5. Optional /WAIT and DISAS (check that tape load still works on M).
6. Co-board and SD cartridge, then SD CP/M to `A>` (`DIR`, `HELLO`).
7. Hand-off to the FDC/CTC effort: when the CTC is present, the R2425 pulse must clock CTC ch3 (the monitor goes to IM 2), not just the IM 1 latch.

### 5.6 Test plan

| # | Test | Pass criterion |
|---|---|---|
| 1 | Verilator: VRAM row 0 = `ABC`, attr = 0/2/8 | 8x12 glyphs at x = 48 + 8c, y = 12 + 12r; underline on cell line 9 (or 10); inverse cell |
| 2 | Verilator: raster | hc 0-767, vc 0-311; DE 640x288; irq period 312x768 ce_pix = 19.968 ms |
| 3 | T regression (`model_m = 0`) | Existing sim screens are bit-identical; 5800 reads FF; monitor shows the 40-column double-height logo |
| 4 | M, no cartridge | Centred `P H I L I P S` / `MICROCOMPUTER` / `P2000` (section 3.1); no `CALL SERVICE` |
| 5 | M + BASIC | `PHILIPS CASS TTE BASIC` (E at col 14 blinking), `Versie 1.1 NL`, `39542 bytes vrij`, `Ok`, blinking underline cursor; `PRINT "HELLO P2000M!"` works |
| 6 | M + screentest | The ruler fits exactly in 80x24; the character map shows the mosaics at A1-BF/E0-FF |
| 7 | M + Maintenance 2 | Keyboard test (inverted key map), screen-character, graphic and special tests all pass visually |
| 8 | Hardware | MiSTer reports about 15.63 kHz / 50.1 Hz; image centred; no rolling on an analog CRT |
| 9 | (5.4) SD CP/M | Banner and `A>`; `DIR`; `COPY A:HELLO.COM B:HELLO.COM` persists across reset |

---

## 6. Open questions

| Question | Current choice |
|---|---|
| Underline on cell line 9 (FSM) or 10 (IF/MAME)? | 9; parameterised; settle with test 7 |
| Blink frequency | 25/25 frames |
| Attribute read of bits 7-4 | `F` (open-bus style). IF stores 8 bits, but no known software depends on that |
| Does a stock M have the MDCR? | Keep it (MAME behaviour); documentary evidence conflicts |
| The CPU's HSYNC strap choice | Irrelevant once sync is relocated |

## 7. Measurement and data notes

- SIG capture: 7 000 000 samples at 250 MS/s (28 ms). HSYNC period median 63.98 us (63.976-63.984), high width 13.34 us. VSYNC high width 12.000 lines, low width 300.00 lines. The VSYNC edge comes 2.79-2.80 us after the HSYNC rising edge. Measured with a throw-away script that follows the Siglent header offsets in SIG `scripts/render_timing_diagram.py:25-31`.
- Charrom check: `upper` (2048 B) and `lower` (1024 B) load into a 256 x 12 table that renders correct ASCII at 20-7E and 2x3 mosaics at A1-BF and E0-FF, i.e. at `(code & 0x7F) | (gra << 7)` (IF `display_widget.cpp:381-383`). MAME's alternative mapping, `code += (code&0x40) ? 64 : 96` when gra and `code&0x20` (MAME:285-287), is written for its own bad-dump ROM layout. Do not use it with the IF ROM.
