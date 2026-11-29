#!/bin/sh
# Build Xbox 360 17559 dash Lua 5.1 online modules (*.lua -> *.lex).
#   1. luac5.1 -s  (strip debug) -> host little-endian chunk
#   2. le2be.py    -> big-endian, size_t=4 console chunk (inverse of be2le.py)
# No signing here: a .lex itself has no content check at the dash VM. Its
# SHA1 goes into the signed system.online.manifest entry (XAM compares
# XeCryptSha of the file, 0x8168CB20).
#
# Usage:
#   ./build.sh                        # rebuild all *.lua modules in this dir
#   ./build.sh Dash.MP.ContentExplorer.lua ...
set -e
cd "$(dirname "$0")"

if [ "$#" -gt 0 ]; then
    sources="$*"
else
    sources=$(LC_ALL=C ls -1 *.lua)
fi

for src in $sources; do
    base="${src%.lua}"
    luc="${base}.luc"
    lex="${base}.lex"
    luac5.1 -s -o "$luc" "$src"
    python3 -I le2be.py "$luc" "$lex"
    rm -f "$luc"
    printf '%s:\n' "$lex"
    printf '  sha1  '; sha1sum "$lex"
    printf '  size  '; wc -c < "$lex"
    printf '  hdr   '; od -An -tx1 -N12 "$lex"
done
