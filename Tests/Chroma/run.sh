#!/bin/zsh
# Chroma key with a synthetic picture.   Tests/Chroma/run.sh
set -e
cd "$(dirname "$0")"
OUT="${TMPDIR:-/tmp}/pv-tests"; mkdir -p "$OUT"
swiftc -O -o "$OUT/chroma" "../../Phone Vision/Desktop/Media/ChromaKey.swift" main.swift
"$OUT/chroma"
