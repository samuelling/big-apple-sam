# Installs the screen saver and goes through the real System Settings with it. settings.sh <the .saver> <folder for pictures>
saver="$1"; out="$2"; mkdir -p "$out"; T=$(mktemp -d); here=$(cd "$(dirname "$0")" && pwd)
swiftc -O "$here/ax.swift" -o "$T/ax" || exit 1
AX="$T/ax"; SS=com.apple.systempreferences; n=0
shot() { n=$((n+1)); screencapture -x "$out/$(printf %02d $n)-$1.png"; echo "-- picture $n $1"; }
echo "trusted: $($AX trusted)"; sw_vers
mkdir -p "$HOME/Library/Screen Savers"; cp -R "$saver" "$HOME/Library/Screen Savers/"
shot desktop
open "x-apple.systempreferences:com.apple.Wallpaper-Settings.extension"; sleep 8; shot wallpaper
$AX tree $SS > "$out/tree-wallpaper.txt"; wc -l "$out/tree-wallpaper.txt"
$AX press $SS "^Screen Saver" AXButton; sleep 5; shot screensaver
$AX tree $SS > "$out/tree-screensaver.txt"; wc -l "$out/tree-screensaver.txt"; grep -in "apple sam\|option\|other" "$out/tree-screensaver.txt" | head -20
ps axo pid,etime,command | grep -i "legacyScreenSaver" | grep -v grep; $AX windows "creenSaver|Settings"
$AX press $SS "Big Apple Sam 2"; sleep 6; shot chosen
$AX tree $SS > "$out/tree-chosen.txt"; grep -in "apple sam\|option" "$out/tree-chosen.txt" | head
ps axo pid,etime,command | grep -i "legacyScreenSaver" | grep -v grep; $AX windows "creenSaver|Settings"
$AX press $SS "^Options" AXButton; sleep 4; shot options
$AX tree $SS > "$out/tree-options.txt"; wc -l "$out/tree-options.txt"; $AX windows "creenSaver|Settings"
log show --last 3m --style compact --predicate 'process CONTAINS "legacyScreenSaver" AND (eventMessage CONTAINS[c] "sheet" OR eventMessage CONTAINS "BAS2")' 2>/dev/null | tail -40
