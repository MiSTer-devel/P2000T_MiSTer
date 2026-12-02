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
check tape_1x   "Hoeveel spookjes" --frames 1100 --mem 32 --tape $OUT/cas/Pacman.cas
