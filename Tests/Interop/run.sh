#!/bin/zsh
# Interop tests against the real Kotlin implementation (shared jar of the PC app).
#   ./run.sh            protobuf byte compatibility (all messages) + J-PAKE pairing in both directions
#   ./run.sh probe ARGS fake Kotlin desktop: Probe <host> <port> usb|wifi <seconds> [pinFile] [h264|h265] [dumpFile] [audio]
set -e
cd "$(dirname "$0")"
ROOT="$(cd ../.. && pwd)"
JDK="${JAVA_HOME:-/Applications/Android Studio.app/Contents/jbr/Contents/Home}"
APP="${PHONEVISION_PC_APP:-$HOME/Programacion/PhoneVision/dist/windows/PhoneVision/app}"
OUT="${TMPDIR:-/tmp}/pv-interop"; mkdir -p "$OUT"
CP="$APP/sharedjvm-kotlin-output.jar:$APP/bcprov-jdk18on-1.86.jar:$APP/kotlin-stdlib-2.4.20.jar:$APP/kotlinx-serialization-core-jvm-1.11.0.jar:$APP/kotlinx-serialization-protobuf-jvm-1.11.0.jar"
echo "$CP" > "$OUT/cp.txt"
"$JDK/bin/javac" -d "$OUT" -cp "$CP" Harness.java Probe.java
if [[ "$1" == probe ]]; then shift; exec "$JDK/bin/java" -cp "$CP:$OUT" Probe "$@"; fi
S="$ROOT/Phone Vision/Shared"
swiftc -O -o "$OUT/pvtest" "$S"/Protocol/*.swift "$S"/Pairing/*.swift main.swift
"$OUT/pvtest" all "$OUT"
