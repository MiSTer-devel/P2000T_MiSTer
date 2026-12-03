# P2000T core status

## 2026-12-03: release P2000T_20261203 (build 19)

- mister14 smoke test of the T features after the block RAM change
  (build 14): Pacman.cas at 6x (CLOAD, RUN) and at normal speed, loaded
  again by BASIC at a reset after Rewind, with the overlay; Eject + reset
  gives plain BASIC; `10 PRINT "MISTER";6*7` + `CSAVE "T"` on a copy of
  Blank tape.cas is in the file on the SD card, and after a core reload
  CLOAD / LIST / RUN prints `MISTER 42`; Fraxxon (joystick) cartridge:
  Left starts, Space fires, the arrows move the ship.
- `releases/P2000T_20261203.rbf` (SHA-256 65f8f4b5...). New since
  P2000T_20261202 (build 10): serial port and Viditel adapter, P2000M,
  Philips disk drives, CP/M co-board and RAM disk.
- OSD settings: kept only through MiSTer's Save settings (system page,
  `config/P2000T.CFG`); checked on mister14 with a kvms `load-core` of the
  release: Disk drives On came back, BASIC 39542 bytes (80 KB). README OSD
  section notes it.

## 2026-12-03: RAM disk cleared at power-on (build 19)

- Build 18 on mister14: OSD Memory row and CP/M co-board row correct; MCPM
  boots, DIR, SAVE 4 TEST.COM (STAT 93k), DDT bank test 55 AA 33; Nater
  boots, but A: (RAM disk) showed a garbage entry, SAVE then "No File".
  Direct port test (DDT: write 11 22 33 44 to page 0, read back) was fine.
- Cause: NBIOS formats a directory page only if its first byte is not E5
  and not a plausible entry (cartridge 143Dh); leftover DDR3 data at page 1
  passed. `rtl/p2000_ramdisk.sv` now fills the 256 KB with E5 when the
  board is switched on (core load or OSD), a reset keeps it.
- Sim DDR3 model: random leftover contents, page 1 a stale entry, random
  waitrequest, 30-clock read latency. Old RAM disk: "Full" / "No File";
  new: SAVE / DIR shows X.COM.
- Build 19 on mister14: Nater DIR "No File" on the empty RAM disk, SAVE 2
  X.COM and SAVE 20 BIG.COM listed; after a reset (cartridge reloaded) DIR
  still lists both. Sim regression 35/35.
- Nater "Bad sector" on B: (Seeters disk programs): NBIOS's floppy mapping
  differs from the MCPM layout of that image (ifilot notes the same).

## 2026-12-02: CP/M co-board, RAM disk (build 18)

- Hardware test of builds 16/17 on mister14: P2000M boots and types, Disk
  BASIC 1.6 UK boots on T and M, SAVE/FILES/LOAD/RUN on drive B, the image
  written back to the SD. Build 17: OSD drive rows used `h1` (shown while
  the bit is set) where `H1` was meant.
- OSD: with Disk drives On the Memory row is replaced by "Memory: 80 KB".
- CP/M co-board (ifilot p2000m-cpm-coboard rev 0.7): OSD CP/M co-board
  (Disk drives On). Port 20-2F write latches D7 CP/M map, D0 window, A13-A11
  bank; every memory access goes through the remap (`ma` in
  `rtl/p2000t.sv`); 128 KB board RAM in block RAM.
- MultiWare RAM disk (ports 95-97, 256 KB) in DDR3 at 3000_0000
  (`rtl/p2000_ramdisk.sv`: posted writes, the next byte fetched ahead);
  the sim has a DDR3 model.
- FDC: no polling INT after the reset any more (MCPM missed its
  Recalibrate INT edge behind it; docs/disk-spec.md).
- Sim: Philips MCPM 2.2 boots to `A>`, DIR / STAT / SAVE (written back);
  Nater NBIOS/P2DOS/ZCPR2 boots, A: = RAM disk, SAVE / DIR; a DDT program
  shows window banks 1 and 2 apart and the RAM under them kept.

## 2026-12-02: RAM fix, P2000M, disk drives (builds 14-16, simulation only)

- Block RAM: Quartus copied an inferred RAM once per read port when one port
  both writes and reads, so the 64 KB tape buffer (and VRAM) existed twice.
  `rtl/dpram.sv` instantiates altsyncram true dual port (behavioural model
  for Verilator). Build 14: 308 -> 242 RAM blocks, regression 22/22.
- P2000M (`docs/p2000m-spec.md`, `rtl/p2000m_video.sv`): OSD Model =
  P2000M; 80 x 24 mono, 8 x 12 cells from the 3 KB character ROM
  (`boot2.rom`), 12 MHz dots, 312 lines; attribute RAM 5800-5FFF (graphic,
  underline, blink, inverse), cursor = blinking underline (bit 7). Sim: the
  monitor finds the attribute RAM and centres P H I L I P S for 80 columns;
  BASIC `39542 bytes vrij` (80 KB); ifilot's screentest fills 80 x 24
  exactly and shows the graphics bank (frame CRC 79B19740). T mode frames
  are bit-identical to build 14. Not modelled: the video wait states
  (port 70 DISAS), CP/M co-board, SD cartridge.
- Disk drives (`docs/disk-spec.md`, `rtl/p2000_fdc.sv`, `rtl/p2000_ctc.sv`):
  OSD Disk drives = On (forces 80 KB), SD slots S1/S2 = drives 1/2 (raw
  .dsk, 4 KB track buffer, 8-block SD requests). Sim, all through the
  monitor's own boot code:
  - no disk: getdos -> Read Track hangs -> /FNR after 500 ms -> CTC ch1 ->
    BASIC, keyboard on CTC ch3 in IM 2;
  - Basic-24 + diskbasic_1.6uk.dsk: "PHILIPS DISK BASIC Release 1.6 UK
    27568 Bytes free" (also on the P2000M);
  - volorg.dsk in drive 2: `SYSTEM B`, `FILES` -> VOLORG.BAS VOLINFO.BAS
    (PDOS interleaved single-sector reads ended by TC, incl. R = EOT = 16),
    `RUN"VOLORG"` -> the P 2000 DISK UTILITY menu;
  - blank 35 SS disk in drive 2: `SAVE"HELLO"`, `FILES`, `LOAD`, `RUN` ->
    `FROM DISK 42`; the image file is written back;
  - JWSDOS 5.0 (jws-sytem.dsk, 40 DS, BASIC-NL 1.1 + `DEFUSR=5:?USR(0)`):
    the Utilities II menu and its disk index; JWS Format (Format Track,
    Sense Drive Status) runs on drive 2.
- Quartus build 16: 14,204 ALMs (34 %), 264 RAM blocks (48 %), core clock
  setup slack +2.94 ns. Not yet run on hardware.

## 2026-12-02: serial port, Viditel, Telstar (build 13)

- Printer / V24 port (monitor Printer.asm): port 10 bit 7 PRD = inverted
  TxD, port 20 bit 0 PRI = RxD (idle 1; the monitor reads it at reset:
  1 = 1200 baud, 0 = 300), port 20 bit 1 READY (0 = ready). Wired to the
  MiSTer UART (`P2000T;UART1200:9600:4800:2400:300;`); no UART mode = not
  ready. Sim: `LPRINT "HELLO";6*7` -> `HELLO 42` CR LF at 1200 8N1;
  `INP(32) AND 1` follows RxD.
- Viditel terminal 3.2 (cassettes/Telecom) sends at 75 baud and receives
  at 1200, 7E1, and drops characters with bad parity. OSD Machine > Serial
  = Viditel 1200/75 (`rtl/p2000_serial_split.sv`): P2000 -> UART decoded
  at 75 and re-sent at the UART speed without parity, the LF after CR
  dropped (MidiLink keeps it in its line buffer, so the next AT command
  would start with LF); UART -> P2000 decoded at the UART speed, even
  parity added, re-sent at 1200 (64-character buffer).
- mister126 (build 12, then 13): UART mode Modem / MidiLink TCP at 1200,
  Viditel terminal 3.2, `ATDTglasstty.com:6502` -> Telstar's welcome page
  and Main Index (`docs/hw_20261202/telstar_*.png`). Build 13: `AT` then
  `ATDT...` also connects (build 12 needed the dial as the first command).
- Viewdata boards and MidiLink setup: README "Serial port and Viditel"
  (research by a subagent from client lists and the services' pages).
- Regression: lprint, rxd, vid_tx, vid_cr, vid_rx, vid_rx96 (22/22).
- Quartus build 13: 0 errors, core clock setup +3.518 ns.
  `releases/P2000T_20261202.rbf` (SHA-256 9373d239...).

## 2026-12-02: tape saving (CSAVE) and joysticks (build 10)

- MDCR recording (`rtl/p2000_mdcr.sv`): with WCD on and the motor forward,
  each mid-cell WDA transition is a bit (monitor write_data_block: WDA = bit,
  then ~bit, 167 us); a transition < 3/4 cell after the last one is a cell
  boundary. Bursts are marks (AA 00 00 AA) or records (1060 bytes). A record
  right after an existing mark replaces that block; a mark anywhere else
  starts a block there (after the recording: appended) and the deck jumps to
  that block's mark. Header/data go into the image, the checksum into the
  table. Blank tape = all-zero blocks; the recording ends at the first one
  (none of the 495 collection tapes has one). Past the capacity: BET.
- SD slot (`rtl/p2000_tape_sd.sv`): the tape is now OSD slot S0 (MGLs:
  `type="s" index="0"`). Mount reads the file into the image buffer; changed
  blocks are written back (3-4 sectors each) when the motor stops. Main does
  not grow mounted files, so a new tape is a copy of `releases/Blank tape.cas`
  (42 blocks). Write protect tape (P1) and read-only files give WEN high.
- Sim: CSAVE on a blank tape, reset -> BASIC loads it and prints `SAVED 42`;
  a second program appended at 1x and loaded with `CLOAD "U"`; Pac-Man
  CLOADed and CSAVEd as "P": blocks 5-9 have the same data as 0-4, and
  `CLOAD "P"` + RUN gives "Hoeveel spookjes?". Write protected: "Geen
  stopje". Full tape (and every collection .cas): "Cassette fout E", nothing
  written. New tests csave, csave_1x, wprot, tape_full (16/16 pass).
- Joysticks: MW9 layout, stick 1 = arrows + Space, stick 2 = keypad
  8/2/4/6 + keypad 0; P3 Joysticks swaps them.
- Quartus build 10: 0 errors, core clock setup +3.538 ns; RAM blocks 307
  (was 243: the tape buffer's second read port). `~/dev2/P2000T_builds/
  P2000T_20261202_b10.rbf`, released as `releases/P2000T_20261202.rbf`.
- mister126: MGL `type="s"` mounts a copy of Blank tape.cas (BASIC at
  power-on: "Niet gevonden"); `10 PRINT "HARDWARE";6*7` + `CSAVE "HW"` ->
  Ok, and the file on the SD card has the header ("HW") at 30h and the
  program at 100h; a fresh core load from it prints `HARDWARE 42`. The
  tester's relative Centipede MGL as `type="s"` loads Centipede. Joysticks
  not tested (the KVM has no joystick).

## 2026-12-01: F1-F3 = ZOEK / START / STOP (build 9)

- mister11 (user): 15 kHz analogue output and Scandoubler Fx work, Caps
  Lock toggle and LED work, Tetris works. Ghosthunt seemed stuck: its info
  page waits for START, which is Shift + keypad 3 on the P2000.
- F1 = ZOEK, F2 = START, F3 = STOP in both layouts (the keypad key with the
  P2000 Shift forced on); Shift + keypad still works. Regression
  `fkey_start`: Ghosthunt, a key, F2 -> "Hoeveel spelers (1-4)?".
- Quartus build 9: 0 errors, core clock setup +3.413 ns, worst slack
  +0.247 ns. `releases/P2000T_20261201.rbf` (SHA-256 9594fcf4...), on
  mister11 and in `~/dev2/P2000T_tester_20261201.zip`.
- Pushed to MiSTer-devel/P2000T_MiSTer (private) as well as alanswx.

## 2026-12-01: Caps Lock toggle, Memory default 32 KB (build 8)

- Tester on mister11: real keyboard, Backspace, PRINT and arrows work.
  Caps Lock (= P2000 SHIFT LOCK) turned on but a second press did nothing:
  that is the real machine (monitor 600Fh bit 2: SHIFT LOCK sets it, only
  Shift clears it, and it shifts every key; no LED on the P2000).
- PC layout: Caps Lock is now a PC Caps Lock kept in the keyboard module:
  each press toggles, letters only (Shift + letter gives lowercase), the
  P2000 SHIFT LOCK is not pressed, and the keyboard's Caps LED follows it
  (hps_io `ps2_kbd_led_use/status` bit 0). Positional layout: unchanged.
  Regression `caps`: `print "a~bc~d~Xy~"` -> `aBCdxY` (`~` = Caps tap).
- Memory now defaults to 32 KB (OSD order 32/16/40/80 KB; status value 0 =
  32 KB). The sweep found nothing that needs 16 KB, and 42 tapes need more.
- Quartus build 8: 0 errors, core clock setup +3.632 ns, worst slack
  +0.727 ns. `releases/P2000T_20261201_b8.rbf` (SHA-256 1e337ab8...);
  tester zip `~/dev2/P2000T_tester_20261201.zip` (3.7 MB). Installed on
  mister11 (`_Computer/P2000T_20261201.rbf`).

## 2026-11-24: hardware tape sweep, HDMI modes, tester build (build 7)

- Build 7 = commit fcac90c (same RTL as build 6): 0 errors, core clock
  setup +3.533 ns. `releases/P2000T_20261124_b7.rbf`; tester zip
  `~/dev2/P2000T_tester_20261124.zip` (3.7 MB, RBF SHA-256 257eb643...).
- Tape sweep on mister126 (`tools/hw_sweep.sh`: MGL per tape, power-on
  autoload at 6x, MiSTer's own screenshot + tesseract) over the 394
  p2000t/software tapes. Result per tape: `docs/hw_20261124/tape_sweep.txt`.
  350 reach their title/menu/prompt at 16 KB, 40 more at 32 KB, 2 at
  80 KB (RDOS 3.1 RAM disk, Diag-Computrol). Staafdiagrammen stays blank
  (same in the sim); Diskzoeker needs the JWS disk interface. Disk,
  modem and printer tools stop with their own messages. No garbled video.
- At 16 KB 26 programs say "Out of memory", but loaders that CLOAD a
  second file above 16 KB (e.g. JWS Autorun, The Shining, Muziekprogramma,
  Print 2000, Assembler Monitor) loop silently: load, rewind, load...
  Same in the sim (Autorun at 16 KB loops, at 32 KB shows its menu), so
  it is the program, not the MDCR. Tester README says to use 32 KB.
- HDMI 1080p, blue full-screen test (BASIC `chr$(132);chr$(157)`): Original
  Normal 1327x1080 (59:48), V-Integer 1180x960, Narrower HV 960x960, Wider
  HV 1440x960; Full Screen Normal 1920x1080, integer modes 1920x960.
  `docs/hw_20261124/hdmi_scale_modes.png`.
- Tape audio On: 7 data bursts audible on HDMI during a 6x load, silent
  after the motor stops (peak -18 dB). `docs/hw_20261124/tape_audio_spectrum.png`.
- Tester MGLs (BASIC, Centipede, Chuckie Egg, Pac-Man, Ghosthunt, Tetris)
  checked on hardware with the tester's relative paths.
- Still not tested: 15 kHz analogue output, Scandoubler Fx.

## 2026-11-24: Eject tape, overlay fixes (build 6, mister126)

- New OSD button Machine > Eject tape (status bit 7): the deck reports no
  cassette until the next mount. BASIC loads the tape by itself at every
  reset (the ROM rewinds it), so a reset with Centipede still in the deck
  starts Centipede again; after Eject tape, Apply and reset stops at the
  BASIC `Ok` prompt with no tape activity. Checked on hardware and in the
  regression (`reset_reload`, `eject`).
- "Tape ejected" info: Main shows no info while the OSD menu is open, and
  the button is pressed in the menu, so build 4 never showed it. The core
  now holds it until `OSD_STATUS` has been low for 0.5 s; shown on hardware.
- Tape overlay: elapsed time and bar now follow the tape position both
  ways (MDCR `sec_back`, overlay `bcd_untick` and bar step-down). Build 4
  read `0:52/ 0:18` after a reset reload; build 6 counts down during
  BASIC's rewind (0:12 -> 0:04 -> 0:00, bar shrinking) and the reload
  shows normal times. Regression `tape_back` checks 0:01 and bar 5/64 after
  BASIC's partial rewind during the first load.
- Quartus build 6: 0 errors, core clock setup +3.533 ns, worst slack
  +0.243 ns. `releases/P2000T_20261124c.rbf` (build 4 kept as
  `P2000T_20261124.rbf`).
- `~/dev2/P2000T_boot_roms.zip`: games/P2000T/boot0.rom (monitor,
  CRC 650784a3) and boot1.rom (BASIC NL 1.1, CRC 9d9d38f9), as on mister126.

## 2026-11-23: first hardware test (mister126, build 3)

Driven with misterkvms-cli (HDMI capture) and MGL files over ssh.

- Boot: BASIC-NL 1.1, 14966 bytes vrij (16 KB); OSD Memory 32 KB + Apply and
  reset -> 31350. OSD, file browser, Tape overlay (`TAPE > 0:23/0:53 x6`) and
  the `TYPE CLOAD` hint all work.
- Keyboard: build 2 lost a release when a key was pressed twice quickly
  (KVM typing: 30 ms hold, 50 ms apart): `print "hello"` gave
  `helLLlllll...` with `l` stuck. The keyboard now queues PS/2 events and
  applies them in order (Shift stable 40 ms before a key, key down >= 40 ms,
  up >= 30 ms after a release); new regression test `paste_fast`. On the
  hardware `print "hello";12*3` -> `hello 36` and a FOR loop program typed at
  KVM speed lists and runs.
- Tapes: all 90 local MAME `p2000_cass` tapes loaded at power-on (MGL, 6x,
  22 s): 86 reach their title or first prompt, 4 stop with "Out of memory"
  at 16 KB (rijsim, snorkel, spcmis, toernooi; rijsim checked at 32 KB:
  loads with CLOAD and runs). Pac-Man played: setup questions, title screen,
  maze (mosaics, colours, double height).
- Cartridges (p2000t/software, 54 images through the Cartridge slot, MGL):
  all real slot-1 cartridges start: BASIC NL 1.0/1.1/1.1A2, Extended BASIC
  EN, JWS BASIC, the Text/WordProcessor/Tekst/Text2000 editors, Viewdata
  Editor, Hotel Informatie-Systeem, assembler 5.6/5.9, Zemon, Forth, Flexbase,
  Familiegeheugen 2-4, ECOL, EPROM programmer, Maintenance 1/2, the games
  (Ghosthunt, Monkey Kong, Tetris, Multipede, Doolhof, Space Fight, Lazy Bug,
  Brick-Wall). Disk-based ones stop with their own message (Basic-24 "DISK
  BASIC LOAD ERROR", UCSD Pascal, NeboCalc, CP/M, MCP/M "CALL SERVICE"),
  Fraxxon asks for 32 KB. Nine images without the 5Eh/58h signature (floppy
  system tracks, PDOS, GOS, Seeters, Miniware) leave the monitor's
  "PHILIPS MICROCOMPUTER P2000" screen, as expected.
- Audio (HDMI recording): BASIC `PRINT CHR$(7)` beeps; silence otherwise.
- Contact sheets: `docs/hw_20261123/`.
- Quartus build 3: 0 errors, setup +3.807 ns, hold +0.242 ns.

## 2026-11-23: first version (simulation + Quartus build, no hardware test yet)

### Verilator regression (`make -C verilator test`)

| test | result |
|---|---|
| boot (16 KB) | "PHILIPS CASSETTE BASIC Versie 1.1 NL", 14966 bytes vrij |
| mem32 | 31350 bytes vrij (= 14966 + 16384) |
| print (matrix) | `PRINT 12*3` -> 36 |
| paste (PS/2, PC layout) | `print "a=";7+8` -> `a= 15` (Shift overrides for `"`, `=`, `+`) |
| tape_1x | Pac-Man (MAME `pacman`), CLOAD: 5 blocks, ~12 s of tape, "Hoeveel spookjes?" |
| tape_6x | the same at 6x, loaded by BASIC at power-on |

### Tape sweep: MAME `p2000_cass` (the 90 sets kohinoor-zipprups present locally)

`tools/sweep.sh out/sweep_mame 700 12 software/mame_cass/*.zip`: each tape in
the deck at power-on (BASIC loads the first program by itself), 32 KB, Tape
speed 6x, 700 frames (14 s). All 90 images valid; all 90 reach their title,
menu or instruction screen. Contact sheet: `docs/sweep_mame_20261123.png`.
Not checked: the other 73 MAME sets (not in the local copy) and the 394 tapes
of p2000t/software (`software/downloads/p2000t_software/cassettes`), game
play beyond the first screen, multi-file tapes that load a second program.

### Quartus 17.0 (misterubuntu, build 2)

0 errors; core clock 60 MHz setup +3.013 ns, hold +0.250 ns; 10,741 ALMs
(26 %), 243 RAM blocks (44 %). `releases/P2000T_20261123.rbf`.

### Fixed during bring-up

- MDCR: after a rewind the deck kept its cell timer, so forward from BOT read
  BET for up to 168 us and the monitor took it as end of tape. The first step
  now comes at once when the motor starts.
- Keyboard: the monitor's keyscan decodes the key rows before reading the
  Shift row, so a key and its Shift arriving in the same 20 ms scan type twice
  (`pPrRiInNtT`). The keyboard module delays each key 40 ms after the Shift it
  needs; the harness presses Shift 2 frames early.

### To do

- Hardware: 15 kHz analogue output with the P2000M and the new features.
- Sweep the p2000t/software corpus for disk and CP/M software; check games
  that need 40/80 KB.
- CPU/video collision glitches (cosmetic); P2000M video wait states (port
  70 DISAS); SD cartridge.
