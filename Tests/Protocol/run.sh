#!/bin/zsh
# Self-tests of the PhoneVision protocol and PIN pairing (Swift only, no device needed).
set -e
cd "$(dirname "$0")"
S="../../Phone Vision/Shared"
OUT="${TMPDIR:-/tmp}/pv-tests"; mkdir -p "$OUT"
swiftc -O -o "$OUT/pvtest" "$S"/Protocol/*.swift "$S"/Pairing/*.swift "$S"/Transport/FramedConnection.swift "$S"/Policies.swift main.swift
"$OUT/pvtest"
