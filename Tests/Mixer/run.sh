#!/bin/zsh
# The audio mixer with synthetic tones.   Tests/Mixer/run.sh
set -e
cd "$(dirname "$0")"
OUT="${TMPDIR:-/tmp}/pv-tests"; mkdir -p "$OUT"
S="../../Phone Vision"
swiftc -O -o "$OUT/mixer" "$S/Desktop/Media/AudioMixer.swift" "$S/Desktop/Media/AudioFilters.swift" "$S/Shared/Media/AudioEncoder.swift" \
  "$S/Shared/Media/AnnexB.swift" "$S"/Shared/Protocol/*.swift "$S/Shared/Transport/FramedConnection.swift" "$S/Shared/Policies.swift" "$S"/Shared/Pairing/*.swift main.swift
"$OUT/mixer"
