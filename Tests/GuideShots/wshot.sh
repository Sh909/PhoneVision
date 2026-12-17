#!/bin/zsh
# wshot.sh OUT : capture the app's other window (Settings)
D=${PV_WORK:-$TMPDIR/pv-guideshots}
swift -e "import CoreGraphics; let l = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as! [[String: Any]]; for w in l where (w[\"kCGWindowOwnerPID\"] as? Int) == $(cat $D/mac.pid) && (w[\"kCGWindowLayer\"] as? Int) == 0 { let b = w[\"kCGWindowBounds\"] as! [String: Any]; if (b[\"Height\"] as? Int ?? 0) > 100 && (w[\"kCGWindowName\"] as? String ?? \"\").hasPrefix(\"PhoneVision\") == false && (w[\"kCGWindowName\"] as? String ?? \"\") != \"\" { print(w[\"kCGWindowNumber\"]!, b[\"X\"]!, b[\"Y\"]!, b[\"Width\"]!, b[\"Height\"]!, w[\"kCGWindowName\"] ?? \"\") } }" 2>/dev/null | head -1 > $D/swin.txt
read id x y w h name < $D/swin.txt; screencapture -x -o -l $id $D/$1.png; echo "$id $x $y $w $h $name"
