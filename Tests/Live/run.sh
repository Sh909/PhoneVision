#!/bin/zsh
# Test RTMP server for the live stream (no YouTube needed): receives a stream and writes it to
# an MP4 for Tests/Media.  Usage: Tests/Live/run.sh [port] [key] [out.mp4] [seconds]
set -e
cd "$(dirname "$0")"
OUT="${TMPDIR:-/tmp}/pv-tests"; mkdir -p "$OUT"
swiftc -O -o "$OUT/rtmpserver" "../../Phone Vision/Desktop/Live/RTMPCore.swift" "../../Phone Vision/Shared/Protocol/"*.swift main.swift
exec "$OUT/rtmpserver" "$@"
