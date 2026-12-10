#!/bin/zsh
# Instant replay: 4 s of picture and sound saved to an MP4 with both tracks.   Tests/Replay/run.sh
set -e
cd "$(dirname "$0")"
OUT="${TMPDIR:-/tmp}/pv-tests"; mkdir -p "$OUT"
P="../../Phone Vision"
swiftc -O -o "$OUT/replay" "$P/Desktop/Media/ReplayBuffer.swift" "$P/Desktop/Media/OutputFitter.swift" \
  "$P/Desktop/Media/StreamRecorder.swift" "$P"/Shared/Media/*.swift "$P"/Shared/Protocol/*.swift "$P"/Shared/Transport/*.swift "$P"/Shared/Pairing/*.swift main.swift
"$OUT/replay" "$OUT"
