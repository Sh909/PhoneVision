#!/bin/zsh
# A Mac slower than the camera: no bursts of lost frames.   Tests/Frames/run.sh
set -e
cd "$(dirname "$0")"
OUT="${TMPDIR:-/tmp}/pv-tests"; mkdir -p "$OUT"
swiftc -O -o "$OUT/frames" "../../Phone Vision/Desktop/Media/LatestFrame.swift" main.swift
"$OUT/frames"
