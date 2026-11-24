#!/bin/sh
# One tape of the sweep (tools/sweep.sh): OUTDIR FRAMES file.cas|file.zip
OUT=$1; FRAMES=$2; f=$3
R=../software/roms
case "$f" in
  *.zip) n=$(basename "$f" .zip); mkdir -p "$OUT/cas/$n"; unzip -o -q "$f" -d "$OUT/cas/$n"
         c=$(ls "$OUT/cas/$n"/* 2>/dev/null | head -1);;
  *)     n=$(basename "$f" .cas); c=$f;;
esac
[ -z "$c" ] && { echo "$n: no image"; exit 0; }
./obj_dir/Vp2000t_sim --rom $R/p2000.rom --cart $R/basic.rom --mem 32 --turbo --tape "$c" --tape-log \
   --frames "$FRAMES" --png "$OUT/$n.png" --text-end > "$OUT/$n.log" 2>&1
m=$(grep -c 'motor OFF' "$OUT/$n.log"); l=$(grep -m1 'tape:' "$OUT/$n.log" | sed 's/.*bytes, //')
echo "$n: $l, motor stops $m"
