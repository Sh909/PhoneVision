#!/bin/zsh
# Animated GIFs in the «Imagen» tab: frames, timing, partial frames, size limit.   Tests/Gif/run.sh
set -e
cd "$(dirname "$0")"
OUT="${TMPDIR:-/tmp}/pv-tests"; mkdir -p "$OUT"
swiftc -O -o "$OUT/gif" "../../Phone Vision/Desktop/Media/PictureLoader.swift" main.swift
"$OUT/gif" "$OUT"
