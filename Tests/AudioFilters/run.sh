#!/bin/zsh
# Microphone filter chain with synthetic signals.   Tests/AudioFilters/run.sh
set -e
cd "$(dirname "$0")"
OUT="${TMPDIR:-/tmp}/pv-tests"; mkdir -p "$OUT"
swiftc -O -o "$OUT/filters" "../../Phone Vision/Desktop/Media/AudioFilters.swift" main.swift
"$OUT/filters"
