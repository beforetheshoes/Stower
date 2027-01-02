#!/bin/zsh
# Runs every check a pull request needs on this Mac:
#   SwiftLint, the package tests, the macOS and iOS builds, and every
#   simulator test on an iPhone and an iPad.
#
# Usage: Scripts/run-tests.sh            everything
#        Scripts/run-tests.sh simulator  only the simulator tests
#
# Each step has a time limit, and the first one that fails stops the run. The
# simulator tests run on an iPhone and an iPad of their own. Those are kept
# between runs, because a new simulator spends its first minutes setting itself
# up, but Stower is installed anew and starts empty.
#
# It leaves room for other work on the Mac. A simulator that starts keeps six
# to eight processor cores busy for over a minute, so the two start one after
# the other, and shut down at the end. More of them at once is hardly faster,
# and slows the Mac down until tests run out of time.
set -u
cd "${0:A:h}/.."
builds=$PWD/.build/tests
logs=$builds/logs
# Compiled code is shared by every checkout, so a new one starts with it.
compiled=$HOME/Library/Caches/StowerTests
mkdir -p $logs $compiled
start=$SECONDS

# step <name> <limit in seconds> <command...>
step() {
  local name=$1 limit=$2 began=$SECONDS log=$logs/${1// /-}.log; shift 2
  # In its own session, so that stopping it also stops what it started.
  perl -e 'use POSIX; my $limit = shift; my $child = fork; if (!$child) { setsid; exec @ARGV or exit 127 }
    my $stop = sub { kill "TERM", -$child; sleep 2; kill "KILL", -$child; exit $_[0] };
    $SIG{ALRM} = sub { $stop->(124) }; $SIG{TERM} = $SIG{INT} = sub { $stop->(143) };
    alarm $limit; waitpid $child, 0; exit($? >> 8 || ($? ? 1 : 0))' $limit "$@" > $log 2>&1
  local code=$?
  if (( code == 0 )); then
    print "passed  ${name}  $((SECONDS - began)) s"
  elif (( code != 143 )); then
    print "FAILED  ${name}  $((SECONDS - began)) s$( (( code == 124 )) && print ", stopped at its time limit" )  $log"
    grep -E 'error:|✘|\) failed|warning: .*serious' $log | sort -u | head -8 | cut -c1-300
  fi
  return $code
}

# together <"step arguments"...>: runs steps at the same time, and stops the
# others when one fails.
together() {
  local -a running; local arguments pid
  for arguments in "$@"; do step "${(@Q)${(z)arguments}}" & running+=($!); done
  while (( $#running )); do
    for pid in $running; do
      kill -0 $pid 2>/dev/null && continue
      running=(${running:#$pid})
      wait $pid && continue
      for pid in $running; do pkill -TERM -P $pid; done
      wait; print "Stopped after $((SECONDS - start)) s"; exit 1
    done
    sleep 0.5
  done
}

# start_simulator <name> <device type>: starts that simulator, made if missing,
# waits until it has settled, and leaves its id in $started.
start_simulator() {
  local name=$1 began=$SECONDS quiet_since=$SECONDS root busy
  started=$(xcrun simctl list devices available | sed -nE "s/^ +Stower Tests $name \(([-0-9A-F]{36})\).*/\1/p" | head -1)
  [[ -n $started ]] || started=$(xcrun simctl create "Stower Tests $name" $2) || exit 1
  # Always from the start: SettingsEntryUITests needs the keyboard a simulator
  # has only until a test first presses a key.
  xcrun simctl shutdown $started 2> /dev/null
  simulators+=($started)
  step "$name start" 300 xcrun simctl bootstatus $started -b || exit 1
  # It counts as started long before it is done setting itself up. An iPhone
  # that has nothing to do still uses one to two cores.
  while (( SECONDS - quiet_since < 15 )); do
    (( SECONDS - began < 300 )) || { print "FAILED  $name was still busy after 300 s"; exit 1 }
    sleep 1
    root=$(pgrep -f "launchd_sim .*$started")
    busy=$(ps -Ao ppid,pcpu | awk -v root=$root '$1 == root { sum += $2 } END { print int(sum) }')
    (( busy < 300 )) || quiet_since=$SECONDS
  done
  xcrun simctl uninstall $started com.ryanleewilliams.stower.dev || exit 1
  print "settled $name  $((SECONDS - began)) s"
}
simulators=()
trap 'for id in $simulators; do xcrun simctl shutdown $id 2> /dev/null; done' EXIT
trap 'for job in $(pgrep -P $$); do pkill -TERM -P $job; done; exit 1' INT TERM

xcode=(xcodebuild -workspace Stower.xcworkspace -scheme Stower -skipMacroValidation -derivedDataPath $builds
  COMPILATION_CACHE_ENABLE_CACHING=YES COMPILATION_CACHE_CAS_PATH=$compiled)
xcode=${(j: :)${(@q)xcode}}
simulator_build="'Simulator build' 900 $xcode ARCHS=arm64 -destination 'generic/platform=iOS Simulator' build-for-testing"

# One run at a time on this Mac: two would share the simulators, and each
# would slow the other down until its tests run out of time.
zmodload zsh/system
touch $compiled/lock
zsystem flock -t 0 $compiled/lock 2>/dev/null || {
  print "Waiting for another test run to finish"
  zsystem flock -t 1800 $compiled/lock || { print "FAILED  Another test run has not finished in 30 minutes"; exit 1 }
}

if [[ ${1:-all} == simulator ]]; then
  together $simulator_build
else
  together "Lint 120 swiftlint lint --quiet --strict --config .swiftlint.yml"
  together $simulator_build "'Package build' 900 swift build --package-path StowerPackage --build-tests"
  # Alone, because some of these tests wait for real pages to be drawn.
  together "'Package tests' 300 swift test --package-path StowerPackage --skip-build"
  together "'macOS build' 900 $xcode CODE_SIGNING_ALLOWED=NO -destination generic/platform=macOS build"
  together "'iOS build' 900 $xcode CODE_SIGNING_ALLOWED=NO -destination generic/platform=iOS build"
fi

start_simulator iPhone 'iPhone 17 Pro'; phone=$started
start_simulator iPad com.apple.CoreSimulator.SimDeviceType.iPad-Pro-11-inch-M5-12GB; pad=$started

# simulator_tests <name> <id>
# Without the logs Xcode gathers from a simulator after its last test: that took
# half a minute each time, and once never ended. The results keep their pictures.
# Without a folder to use, Xcode makes a new one in its DerivedData every time.
simulator_tests() {
  rm -rf "$logs/$1.xcresult"
  print "'$1' 1200 xcodebuild test-without-building -xctestrun ${(q)$(print $builds/Build/Products/*iphonesimulator*.xctestrun)} -destination id=$2 -derivedDataPath ${(q)builds}/${1// /-} -resultBundlePath '$logs/$1.xcresult' -only-testing:StowerUITests -collect-test-diagnostics never"
}
together "$(simulator_tests 'iPhone tests' $phone)" "$(simulator_tests 'iPad tests' $pad)"

print "Everything passed in $((SECONDS - start)) s"
