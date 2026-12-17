#!/bin/zsh
# pv.sh win | click X Y   (X Y in a 1400-px-wide image of the main window)
D=${PV_WORK:-$TMPDIR/pv-guideshots}
case $1 in
  win) swift -e "import CoreGraphics; let l = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as! [[String: Any]]; for w in l where (w[\"kCGWindowOwnerPID\"] as? Int) == $(cat $D/mac.pid) && (w[\"kCGWindowLayer\"] as? Int) == 0 && (w[\"kCGWindowName\"] as? String ?? \"\").hasPrefix(\"PhoneVision\") { let b = w[\"kCGWindowBounds\"] as! [String: Any]; if (b[\"Height\"] as? Int ?? 0) > 300 { print(w[\"kCGWindowNumber\"]!, b[\"X\"]!, b[\"Y\"]!, b[\"Width\"]!, b[\"Height\"]!) } }" 2>/dev/null | head -1 > $D/win.txt; cat $D/win.txt ;;
  click)
    read id x y w h < $D/win.txt
    osascript -e "tell application \"System Events\" to set frontmost of (first process whose unix id is $(cat $D/mac.pid)) to true" >/dev/null 2>&1; /bin/sleep 0.4
    k=$(( w / 1400.0 ))
    swift -e "import CoreGraphics; import Foundation; let p = CGPoint(x: $x + $2 * $k, y: $y + $3 * $k); for t in [CGEventType.leftMouseDown, .leftMouseUp] { CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: p, mouseButton: .left)!.post(tap: .cghidEventTap); usleep(80000) }" ;;
esac
