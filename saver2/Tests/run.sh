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
for k in 1 2; do
BAS2_NAP=1 run snapshot-asleep-$k 34 '{"valley":"#5.neon.steady.1990","motion":true}' snapshot
run snapshot-awake-$k 34 '{"valley":"#5.neon.steady.1990","motion":true}' snapshot
run direct-$k 34 '{"valley":"#5.neon.steady.1990","motion":true}'
done
"$T/sheet_test" "$saver" "$out/$os-options.png" || { echo "::error::the options window"; bad=1; }
defaults -currentHost read $id 2>/dev/null | grep -v state | head -20
grep -q . "$T/late" 2>/dev/null && { echo "::error::slow to show something: $(cat "$T/late")"; bad=1; }
exit $bad
