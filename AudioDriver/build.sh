#!/bin/zsh
# Builds the "PhoneVision Micrófono" Core Audio plug-in bundle.
#   AudioDriver/build.sh <output dir> [signing identity]
# Called by Xcode (build phase "Build Virtual Microphone") to put it inside the app; can also
# be run by hand. The identity defaults to ad-hoc ("-").
set -e
cd "$(dirname "$0")"
OUT="${1:?output dir}"
IDENTITY="${2:--}"
B="$OUT/PhoneVisionMic.driver"
rm -rf "$B"
mkdir -p "$B/Contents/MacOS"
cp Info.plist "$B/Contents/Info.plist"
clang -std=gnu17 -O2 -Wall -Wextra -Wno-unused-parameter -bundle -arch arm64 -arch x86_64 \
  -mmacosx-version-min=27.2 -framework CoreAudio -framework CoreFoundation \
  -o "$B/Contents/MacOS/PhoneVisionMic" PhoneVisionMic.c
codesign --force --timestamp=none --options runtime --sign "$IDENTITY" "$B"
echo "$B"
