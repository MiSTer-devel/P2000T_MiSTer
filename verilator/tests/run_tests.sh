#!/bin/sh
# P2000T regression: boot, typing (matrix and PS/2), tape load at 1x and 6x,
# reset with a tape (BASIC loads it again) and after Eject tape (plain BASIC).
# Prints PASS/FAIL per test; outputs in tests/out/.
cd "$(dirname "$0")/.." || exit 1
SIM=${SIM:-./obj_dir/Vp2000t_sim}
R=../software/roms
OUT=tests/out
mkdir -p $OUT/cas
unzip -o -q ../software/mame_cass/pacman.zip -d $OUT/cas/ 2>/dev/null
head -c 53760 /dev/zero > $OUT/cas/blank.cas        # a blank tape: 42 zero blocks
head -c 1280 /dev/zero > $OUT/cas/blank1.cas         # room for one block

check() {  # name, expected text, sim args...
  name=$1; want=$2; shift 2
  if $SIM --rom $R/p2000.rom --cart $R/basic.rom --png $OUT/$name.png --text-end "$@" > $OUT/$name.log 2>&1; then :; fi
  if grep -q -- "$want" $OUT/$name.log; then echo "PASS $name"; else echo "FAIL $name (no \"$want\")"; fi
}

check boot      "Versie 1.1 NL"   --frames 250
check mem32     "31350 bytes vrij" --frames 250 --mem 32
check print     "^| 36"           --frames 450 --type 'PRINT 12*3\n@200'
check paste     "^|a= 15"         --frames 650 --paste 'print "a=";7+8\n@220'
check paste_fast "^|hello 36"     --frames 450 --paste 'print "hello";12*3\n@200:30:50'   # KVM timing, repeated key
check caps      "^|aBCdxY"        --frames 650 --paste 'print "a~bc~d~Xy~"\n@220'   # Caps Lock toggles; Shift+letter under Caps = lowercase
check fkey_start "Hoeveel spelers" --frames 650 --mem 32 --cart ../software/roms/cartridges/games/Ghosthunt.bin --paste ' @250' --paste '}@420'   # F2 = START
check tape_6x   "Hoeveel spookjes" --frames 450 --mem 32 --turbo --tape $OUT/cas/Pacman.cas
check tape_back  "motor OFF (turbo) at cell 7413 of 81696, elapsed 0:01, bar 5" --frames 140 --mem 32 --turbo --tape $OUT/cas/Pacman.cas --tape-log   # overlay follows a rewind
check reset_reload "^f[5-8][0-9][0-9] motor FWD at cell 0 of 81696, elapsed 0:00, bar 0" --frames 900 --mem 32 --turbo --tape $OUT/cas/Pacman.cas --tape-log --reset-at 450
check eject     "31350 bytes vrij" --frames 750 --mem 32 --turbo --tape $OUT/cas/Pacman.cas --eject 445 --reset-at 450
check csave     "^|SAVED 42"      --frames 1000 --mem 32 --turbo --tape $OUT/cas/blank.cas --type '10 PRINT "SAVED";6*7\nCSAVE "T"\n@250' --reset-at 720   # record, then BASIC loads it at reset
check csave_1x  "recorded block 0" --frames 1300 --mem 32 --tape $OUT/cas/blank.cas --type '10 PRINT 1\nCSAVE "T"\n@250'
check wprot     "Geen stopje"     --frames 700 --mem 32 --turbo --tape $OUT/cas/blank.cas --wprot --type '10 PRINT 1\nCSAVE "W"\n@250'
check tape_full "^| Cassette fout E" --frames 1100 --mem 32 --turbo --tape $OUT/cas/blank1.cas --type '10 PRINT 1\nCSAVE "A"\n@250' --type 'CSAVE "B"\n@700'   # A fills the tape, B: end of tape
check lprint    "uart tx:HELLO 42 <0D><0A>" --frames 450 --type 'LPRINT "HELLO";6*7\n@220'   # serial TxD, 1200 8N1
check rxd       "^| 0"            --frames 450 --rxd-low 240 --type 'PRINT INP(32) AND 1\n@250'
check vid_tx    "uart tx:123\*_" --frames 1500 --mem 32 --turbo --tape "../software/downloads/p2000t_software/cassettes/Telecom/Viditel terminal 3.2.cas" --type '123*#@1100' --ser-split   # 75 baud 7E1, re-sent at 1200 without parity
check vid_cr    "uart tx:AT<0D>ATDT<0D>$" --frames 1700 --mem 32 --turbo --tape "../software/downloads/p2000t_software/cassettes/Telecom/Viditel terminal 3.2.cas" --ser-split --type 'AT@1100' --key enter@1150:4 --type 'ATDT@1200' --key enter@1290:4   # Return = CR LF, the LF dropped for the modem
check vid_rx    "^|HELLO FROM MISTER" --frames 1600 --mem 32 --turbo --tape "../software/downloads/p2000t_software/cassettes/Telecom/Viditel terminal 3.2.cas" --ser-split --uart-send '\fHELLO FROM MISTER@1150'   # 8N1 in, parity added for the terminal
check vid_rx96  "^|HELLO AT 9600" --frames 1600 --mem 32 --turbo --tape "../software/downloads/p2000t_software/cassettes/Telecom/Viditel terminal 3.2.cas" --ser-split --uart-baud 9600 --uart-send '\fHELLO AT 9600@1150'   # faster UART, buffered
M="--model-m --charrom $R/p2000m_char.rom"
check m_boot    "39542 bytes vrij" --frames 250 --mem 80 $M   # P2000M: 80 columns, attribute RAM found by the monitor
check m_print   "^|HELLO P2000M!"  --frames 450 --mem 80 $M --type 'PRINT "HELLO P2000M!"\n@200'
check m_screen  "crc 79B19740"     --frames 150 --mem 80 $M --cart ../refs/emulators/ifilot_p2000m-emulator/assets/software/cartridges/screentest.bin   # 80 x 24 ruler + inverse box, pixel exact
D=../refs/emulators/Prefsmaster_MMulator/assets/Disks
mkdir -p $OUT/fd && cp $D/diskbasic_1.6uk.dsk $D/volorg.dsk $D/jws-sytem.dsk $D/empty-jws.dsk $OUT/fd/
DB="--cart $R/cartridges/Basic-24.bin --fd1 $OUT/fd/diskbasic_1.6uk.dsk"
check disk_none "^| 36"           --frames 400 --disk --type 'PRINT 12*3\n@250'   # board in, no disk: the boot gives up through /FNR, keyboard on CTC ch3
check disk_basic "27568 Bytes free" --frames 850 $DB --type '\n@620' --type '\n@700'   # Philips Disk BASIC 1.6 UK from drive 1
check disk_files "^|VOLORG  .BAS  VOLINFO .BAS" --frames 1450 $DB --fd2 $OUT/fd/volorg.dsk --type '\n@620' --type '\n@700' --type 'SYSTEM B\n@950' --type 'FILES\n@1150'   # Read Data + TC, R = EOT
check disk_volorg "D I S K    U T I L I T Y" --frames 1900 $DB --fd2 $OUT/fd/volorg.dsk --type '\n@620' --type '\n@700' --type 'SYSTEM B\n@950' --type 'RUN"VOLORG"\n@1150'
head -c 143360 /dev/zero > $OUT/fd/blank.dsk
check disk_save "^|FROM DISK 42"  --frames 2300 $DB --fd2 $OUT/fd/blank.dsk --type '\n@620' --type '\n@700' --type 'SYSTEM B\n@950' --type '10 PRINT "FROM DISK";6*7\nSAVE"HELLO"\n@1100' --type 'NEW\nLOAD"HELLO"\n@1700' --type 'RUN\n@2000'   # Write Data (TC mid-sector), then read back
check jws_index "Tetris"          --frames 1100 --fd1 $OUT/fd/jws-sytem.dsk --type 'DEFUSR=5:?USR(0)\n@300' --key enter@800:4   # JWSDOS 5.0, 40 tracks double sided
C=../refs/emulators/ifilot_p2000m-emulator/assets/software
cp $C/disks/mcpm_system.bin $OUT/fd/mcpm.dsk && cp $C/disks/cpm_seeters_system.bin $OUT/fd/seeters.dsk
CP="$M --coboard --cart $C/cartridges/mcpm.bin --fd1 $OUT/fd/mcpm.dsk --key enter@220:6"
check cpm_mcpm  "^|A: PIP      COM : STAT     COM" --frames 950 $CP --type 'DIR\n@720'   # Philips MCPM 2.2 in the co-board map, BOOT: then Return
check cpm_save  "TEST     COM"    --frames 1150 $CP --type 'SAVE 4 TEST.COM\n@720' --type 'DIR\n@950'   # CP/M writes to the floppy
check cpm_nater "^|X       .COM"  --frames 1000 $M --coboard --cart $C/cartridges/cpm_nater.bin --fd1 $OUT/fd/seeters.dsk --type 'SAVE 2 X.COM\n@450' --type 'DIR\n@700'   # NBIOS/P2DOS/ZCPR2, A: = the RAM disk (ports 95-97, DDR3)
BANK='A100\nMVI A,33\nSTA 4000\nMVI A,89\nOUT 20\nMVI A,55\nSTA 4000\nMVI A,91\nOUT 20\nMVI A,AA\nSTA 4000\nMVI A,89\nOUT 20\nLDA 4000\nSTA 200\nMVI A,91\nOUT 20\nLDA 4000\nSTA 201\nMVI A,80\nOUT 20\nLDA 4000\nSTA 202\nRST 7\n\nG100\nD200,20F\n'
check cpm_bank  "^|0200 55 AA 33" --frames 4200 $CP --type 'DDT\n@720' --type "$BANK@900"   # co-board window 4000-7FFF: banks 1 and 2 apart, the RAM under it kept
check tape_1x   "Hoeveel spookjes" --frames 1100 --mem 32 --tape $OUT/cas/Pacman.cas
