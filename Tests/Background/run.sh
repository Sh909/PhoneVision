#!/bin/zsh
# Background blur: 0 % leaves the picture untouched; light blurs keep detail.   Tests/Background/run.sh
set -e
cd "$(dirname "$0")"
OUT="${TMPDIR:-/tmp}/pv-tests"; mkdir -p "$OUT"
M="../../Phone Vision/Desktop/Media"
swiftc -O -o "$OUT/background" "$M/BackgroundProcessor.swift" "$M/ChromaKey.swift" ../../Phone\ Vision/Shared/Protocol/*.swift main.swift
"$OUT/background"
