#!/bin/zsh
# Media measurement tools (macOS, no Xcode project needed). Usage:
#   ./run.sh vcprobe <seconds> <snapshot dir>   reads «PhoneVision Camera» like Zoom/OBS: fps, distinct frames, size, gaps, snapshots
#   ./run.sh audioprobe <file>                   track start/duration and RMS per second of the audio
#   ./run.sh sync <file>                         clap test: audio onsets (10 ms) vs video motion peaks
#   ./run.sh vidcheck <file>                     per second: frames, brightness, motion, identical frames
#   ./run.sh fdiff <file>                        differences between distant frames (frozen or alive?)
set -e
cd "$(dirname "$0")"
OUT="${TMPDIR:-/tmp}/pv-media-tools"; mkdir -p "$OUT"
tool="$1"; shift
[[ "$OUT/$tool" -nt "$tool.swift" ]] || swiftc -O -o "$OUT/$tool" "$tool.swift"
exec "$OUT/$tool" "$@"
