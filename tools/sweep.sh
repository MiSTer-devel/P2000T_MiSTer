#!/bin/sh
# Tape sweep: boot the P2000T sim with each .cas in the deck (BASIC loads the
# first program by itself at power-on), Tape speed 6x, 32 KB; keep the last
# screen (PNG + text) and the motor log per tape, and a summary.
#   tools/sweep.sh OUTDIR FRAMES JOBS file.cas|file.zip ...
# OUTDIR is relative to verilator/ (the sim's directory).
OUT=$1; FRAMES=$2; JOBS=$3; shift 3
cd "$(dirname "$0")/../verilator" || exit 1
mkdir -p "$OUT/cas"
for f in "$@"; do echo "$f"; done | xargs -P "$JOBS" -I{} ../tools/sweep_one.sh "$OUT" "$FRAMES" {} | sort > "$OUT/summary.txt"
wc -l < "$OUT/summary.txt"
