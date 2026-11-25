#!/bin/sh
# Hardware tape sweep on a MiSTer: load each .cas through an MGL (the tape is
# in the deck at power-on, so BASIC loads the first program by itself at the
# default Tape speed 6x), wait for the load, then save MiSTer's own screenshot
# and an OCR of it.
#   tools/hw_sweep.sh OUTDIR RBF LIST
# RBF is the core path as an MGL names it (e.g. _Development/P2000T_eject).
# LIST has one tape per line, relative to /media/fat/games/P2000T/.
# Needs kvms (MiSTerKVMS) and tesseract. MISTER / KVMS / STREAM override.
OUT=$1; RBF=$2; LIST=$3
MISTER=${MISTER:-10.0.2.126}
KVMS=${KVMS:-/Applications/MiSTerKVMS.app/Contents/MacOS/kvms}
STREAM=${STREAM:-mkvm://10.0.2.128/Mister%20126}
k() { "$KVMS" --mister "$MISTER" --stream "$STREAM" "$@"; }
mkdir -p "$OUT"
n=0
while IFS= read -r t; do
  n=$((n+1)); id=$(printf '%03d' $n)
  [ -f "$OUT/$id.txt" ] && continue                   # resume
  q=$(printf '%s' "$t" | sed "s/'/'\\\\''/g")                  # for the remote shell
  x=$(printf '%s' "$t" | sed 's/&/\&amp;/g; s/</\&lt;/g; s/"/\&quot;/g')   # for the MGL
  size=$(ssh -n root@$MISTER "stat -c %s '/media/fat/games/P2000T/$q'")
  printf '<mistergamedescription>\n  <rbf>%s</rbf>\n  <file delay="2" type="f" index="1" path="../../../../media/fat/games/P2000T/%s"/>\n</mistergamedescription>\n' "$RBF" "$x" |
    ssh root@$MISTER "cat > /media/fat/_Development/p2000t_sweep_tape.mgl; echo 'load_core /media/fat/_Development/p2000t_sweep_tape.mgl' > /dev/MiSTer_cmd"
  # core load + mount ~6 s, BASIC start, then about 700 bytes/s at 6x; the
  # first program is usually only part of the tape, so cap the wait.
  w=$((10 + size / 700)); [ $w -gt 50 ] && w=50
  sleep $w
  tries=0
  while :; do
    k screenshot --native "$OUT/$id.png" </dev/null >/dev/null 2>&1
    tesseract "$OUT/$id.png" "$OUT/$id.ocr" </dev/null >/dev/null 2>&1
    # the tape overlay (TAPE m:ss/m:ss) is up while the motor runs
    if grep -qE 'TAPE|THFE|[0-9]:[0-9][0-9]/ *[0-9]:[0-9][0-9]' "$OUT/$id.ocr.txt" 2>/dev/null && [ $tries -lt 4 ]; then
      tries=$((tries+1)); sleep 10; continue
    fi
    break
  done
  { echo "$t"; echo "size $size wait $w extra $tries"; cat "$OUT/$id.ocr.txt"; } > "$OUT/$id.txt"
  rm -f "$OUT/$id.ocr.txt"
  echo "$id $t" >> "$OUT/index.txt"
done < "$LIST"
ssh root@$MISTER 'rm -f /media/fat/_Development/p2000t_sweep_tape.mgl'
echo done
