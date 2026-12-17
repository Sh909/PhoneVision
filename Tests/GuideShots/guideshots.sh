#!/bin/zsh
# guideshots.sh LANG : screenshots for the in-app guide, in that language (isolated copy + simulator)
# Necesita: el simulador $SIM arrancado con PhoneVision instalado, y la app de la Mac compilada en $S/dd (ver abajo).
# Usa una copia aislada (local.pvtest.ui) para no tocar los ajustes de la app real. Al acabar: defaults delete local.pvtest.ui
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
L=$1; S=${PV_WORK:-$TMPDIR/pv-guideshots}; mkdir -p $S/iso; T=$(cd "$(dirname "$0")"; pwd); SIM=494195A5-7083-457C-8445-B6CA712A1A2B
OUT="/Users/angelf/Documents/Phone Vision/Phone Vision/Desktop/Guide"; mkdir -p $S/gs/$L; G=$S/gs/$L; cd $S
[ -d "$S/dd/Build/Products/Debug/Phone Vision.app" ] || { echo "Compila antes: xcodebuild -project \"Phone Vision.xcodeproj\" -scheme \"Phone Vision\" -destination platform=macOS -derivedDataPath $S/dd build"; exit 1; }
[ -f mac.pid ] && kill $(cat mac.pid) 2>/dev/null; /bin/sleep 1
xcrun simctl terminate $SIM com.angelfernandez.phonevision 2>/dev/null; xcrun simctl launch $SIM com.angelfernandez.phonevision -AppleLanguages "($L)" >/dev/null; /bin/sleep 3
rm -rf iso/pv.app; ditto "dd/Build/Products/Debug/Phone Vision.app" iso/pv.app; plutil -replace CFBundleIdentifier -string local.pvtest.ui iso/pv.app/Contents/Info.plist; codesign -f -s - iso/pv.app 2>/dev/null
rm -rf ~/Library/Saved\ Application\ State/local.pvtest.ui.savedState; defaults delete local.pvtest.ui 2>/dev/null
defaults write local.pvtest.ui pv.videosDir "$S/iso/videos"; defaults write local.pvtest.ui pv.vcam.enabled -bool false; defaults write local.pvtest.ui pv.hotkeys.enabled -bool false
defaults write local.pvtest.ui pv.ui.tab -string Fuentes; defaults write local.pvtest.ui pv.ui.sourceTab -string iPhone; defaults write local.pvtest.ui pv.ui.settingsTab -string general
PHONEVISION_DESKTOP_NAME="Mac" PHONEVISION_AUDIO=1 PHONEVISION_NO_AUTOCONNECT=1 PHONEVISION_CONNECT_TCP=127.0.0.1:47800 "$S/iso/pv.app/Contents/MacOS/Phone Vision" -AppleLanguages "($L)" > iso/out.txt 2>&1 & echo $! > mac.pid
/bin/sleep 14; "$T/pv.sh" win >/dev/null; read id x y w h < win.txt
screencapture -x -o -l $id $G/window.png
"$T/pv.sh" click 1170 97; /bin/sleep 1.2; screencapture -x -o -l $id $G/composition.png
"$T/pv.sh" click 1257 97; /bin/sleep 1.2; screencapture -x -o -l $id $G/audio.png
"$T/pv.sh" click 1343 97; /bin/sleep 1.2; screencapture -x -o -l $id $G/outputs.png
"$T/pv.sh" click 1083 97; /bin/sleep 1.2; screencapture -x -o -l $id $G/sources.png
"$T/pv.sh" click 150 28; /bin/sleep 2; "$T/wshot.sh" gs/$L/settings >/dev/null
xcrun simctl io $SIM screenshot $G/iphone.png >/dev/null 2>&1
jpg() { sips -s format jpeg -s formatOptions 82 "$1" --out "$OUT/guide-$2-$L.jpg" >/dev/null; }
cp $G/window.png $G/w.png; sips --resampleWidth 1600 $G/w.png >/dev/null; jpg $G/w.png window
for t in sources composition audio outputs; do sips -c 1398 678 --cropOffset 132 1882 $G/$t.png --out $G/c-$t.png >/dev/null; sips --resampleHeight 1000 $G/c-$t.png >/dev/null; jpg $G/c-$t.png $t; done
SW=$(( $(swift "$T/sbw.swift" "$S/dd/Build/Products/Debug/Phone Vision.app" $L) * 2 ))
sips -c 610 $SW --cropOffset 122 0 $G/window.png --out $G/c-connect.png >/dev/null; jpg $G/c-connect.png connect
sips -c 1700 1206 --cropOffset 0 0 $G/iphone.png --out $G/c-iphone.png >/dev/null; sips --resampleHeight 900 $G/c-iphone.png >/dev/null; jpg $G/c-iphone.png iphone
cp $G/settings.png $G/s.png; sips --resampleWidth 800 $G/s.png >/dev/null; jpg $G/s.png settings
kill $(cat mac.pid) 2>/dev/null
for f in "$OUT"/guide-*-$L.jpg; do echo "$(basename $f) $(sips -g pixelWidth -g pixelHeight $f | awk 'NR>1{print $2}' | tr '\n' ' ')"; done
