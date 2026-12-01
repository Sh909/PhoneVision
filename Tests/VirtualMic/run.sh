#!/bin/zsh
# Checks the virtual microphone plug-in without installing it.   Tests/VirtualMic/run.sh
set -e
cd "$(dirname "$0")"
OUT="${TMPDIR:-/tmp}/pv-tests"; mkdir -p "$OUT"
../../AudioDriver/build.sh "$OUT" >/dev/null
clang -O1 -framework CoreAudio -framework CoreFoundation -o "$OUT/micharness" main.c
"$OUT/micharness" "$OUT/PhoneVisionMic.driver"
