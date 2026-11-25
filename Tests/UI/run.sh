#!/bin/zsh
# Drags every slider of the open PhoneVision Mac window with real mouse events and reports jumps,
# lag and layout movement. Needs: PhoneVision open (connected, e.g. to the Simulator's test
# pattern, which offers simulated camera controls) and Accessibility permission for the terminal.
#   ./run.sh            → all sliders of the visible tab
#   ./run.sh list | drag <i> <from> <to> [secs] | press <title> [n] | select <popup> <item>
set -e
cd "$(dirname "$0")"
OUT="${TMPDIR:-/tmp}/pv-uitest"; mkdir -p "$OUT"
swiftc -O -o "$OUT/pvui" main.swift
if [[ $# -gt 0 ]]; then exec "$OUT/pvui" "$@"; fi
for i in $("$OUT/pvui" list | grep -v popup | awk '{print $1}'); do "$OUT/pvui" drag $i 0.15 0.85 1.2 | head -3; sleep 1; done
