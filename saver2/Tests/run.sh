#!/bin/bash
# run.sh <path to .saver> <folder for pictures>: loads the built screen saver the way the system does, and looks at it
set -u
saver=$1; out=$2; os=$(sw_vers -productVersion); cd "$(dirname "$0")"; bad=0
id=com.samuelling.BigAppleSam2
T=$(mktemp -d); mkdir -p "$out"
swiftc -O saver_test.swift -framework ScreenSaver -o "$T/saver_test" || exit 1
swiftc -O sheet_test.swift -framework ScreenSaver -o "$T/sheet_test" || exit 1
saver=$(cd .. && cd "$(dirname "$saver")" && pwd)/$(basename "$saver")
run() { # name, seconds, options, [render]
  echo "== $1"; if [ -n "${4:-}" ]; then export BAS2_RENDER=$4; else unset BAS2_RENDER; fi
  BAS2_OPTIONS="$3" "$T/saver_test" "$saver" "$out/$os-$1.png" "$2" | tee "$T/said"; local ok=${PIPESTATUS[0]}
  case $1 in own*) awk -v n="$1" 'match($0,/last dark at [0-9.-]+/){v=substr($0,RSTART+13,RLENGTH-13)+0; if(v>2)print n,"dark at",v"s"}' "$T/said" >> "$T/late";; esac
  return $ok
}
defaults -currentHost delete $id 2>/dev/null
run own 16 '{}' || { echo "::error::nothing was drawn on macOS $os"; bad=1; }
echo "remembered: $(defaults -currentHost read $id state0 2>&1 | sed -E 's/"i":"[^"]*"/"i":"(picture)"/' | cut -c1-200)"
defaults -currentHost read $id state0 > "$T/a" 2>/dev/null || { echo "::error::the year was not remembered"; bad=1; }
run own-again 9 '{}' || bad=1
echo "remembered: $(defaults -currentHost read $id state0 2>&1 | sed -E 's/"i":"[^"]*"/"i":"(picture)"/' | cut -c1-200)"
seed() { sed -E 's/.*"s":([0-9]+).*/\1/' "$1"; }
defaults -currentHost read $id state0 > "$T/b" 2>/dev/null
[ "$(seed "$T/a")" = "$(seed "$T/b")" ] || { echo "::error::it did not go on in the same valley"; bad=1; }
# GitHub's Macs ask for less movement, and then the camera cuts instead of flying. "motion" makes it fly anyway.
run 1990 36 '{"valley":"#5.neon.steady.1990","motion":true}' || bad=1
run tide-svga 36 '{"valley":"#5.tide.steady.2115","gfx":"svga","motion":true}' || bad=1
run skyline 24 '{"valley":"#5.neon.steady.1930","people":false}' || bad=1
run ega 9 '{"valley":"#5.neon.steady.1850","gfx":"ega"}' || bad=1
# real time: the year stays, with this Mac's date and hour in it; the second time it goes to another age, and keeps it night
run real 40 '{"valley":"#5.neon.steady.1926","speed":0,"motion":true}' || bad=1
echo "remembered: $(defaults -currentHost read $id state0 2>&1 | sed -E 's/"i":"[^"]*"/"i":"(picture)"/' | cut -c1-200)"
run real-night 34 '{"valley":"#5.neon.steady.1926","speed":0,"night":true,"go":1,"goto":"test","gfx":"svga","motion":true}' || bad=1
run 1990-snapshot 36 '{"valley":"#5.neon.steady.1990","motion":true}' snapshot || { echo "::error::the fallback draws nothing on macOS $os"; bad=1; }
run 1990-watched 30 '{"valley":"#5.neon.steady.1990"}' direct-watch || echo "::warning::with WebKit left to itself, it goes blank on macOS $os (the screen saver doesn't leave it to itself)"
# Going black once is no reason to stay with snapshots: it starts out smooth again. After three times in a row it is.
if [ "${os%%.*}" -ge 26 ]; then
  black() { defaults -currentHost read $id snapshotFallbackCount 2>/dev/null || echo 0; }
  echo "gone black $(black) time(s) so far"; defaults -currentHost write $id snapshotFallbackOS -string "$(swift -e 'import Foundation; print(ProcessInfo.processInfo.operatingSystemVersionString)')"
  defaults -currentHost write $id snapshotFallbackCount -int 1
  run after-one 9 '{}' || bad=1
  grep -q "snapshots shown" "$T/said" && ! grep -q "watchdog" "$T/said" && { echo "::error::gave up on the smooth way after one bad time"; bad=1; }
  defaults -currentHost write $id snapshotFallbackCount -int 3
  run after-three 9 '{}' || bad=1
  grep -q "snapshots shown" "$T/said" || { echo "::error::tried the smooth way again after three bad times"; bad=1; }
fi
"$T/sheet_test" "$saver" "$out/$os-options.png" || { echo "::error::the options window"; bad=1; }
defaults -currentHost read $id 2>/dev/null | grep -v state | head -20
grep -q . "$T/late" 2>/dev/null && { echo "::error::slow to show something: $(cat "$T/late")"; bad=1; }
exit $bad
