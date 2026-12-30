#!/bin/zsh
# Runs every check a pull request needs on this Mac:
#   SwiftLint, the package tests, the macOS and iOS builds, and every
#   simulator test on an iPhone and an iPad.
#
# Usage: Scripts/run-tests.sh            everything
#        Scripts/run-tests.sh simulator  only the simulator tests
#
# Each step has a time limit, and the first one that fails stops the run. The
# simulator tests are shared out over two iPhones and two iPads of their own.
# Those are kept between runs, because a new simulator spends its first minutes
# setting itself up, but Stower is installed anew and starts empty.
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

# simulator <name> <device type>: the id of that simulator, made if missing.
simulator() {
  local id=$(xcrun simctl list devices available | sed -nE "s/^ +$1 \(([-0-9A-F]{36})\).*/\1/p" | head -1)
  [[ -n $id ]] || id=$(xcrun simctl create "$1" "$2") || exit 1
  # Waits until it has started, whether or not it already had.
  xcrun simctl bootstatus $id -b > /dev/null || exit 1
  xcrun simctl uninstall $id com.ryanleewilliams.stower.dev || exit 1
  print $id
}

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

# The iPad that runs SettingsEntryUITests starts again each time, for the
# keyboard a simulator has only until a test first presses a key. It does so
# now to have settled by the time its tests begin. One that is missing is made
# further down.
first_pad_name='"Stower Tests iPad 1"'
restart="'iPad restart' 300 zsh -c 'xcrun simctl shutdown $first_pad_name; xcrun simctl boot $first_pad_name && xcrun simctl bootstatus $first_pad_name || true'"

if [[ ${1:-all} == simulator ]]; then
  together $simulator_build $restart
else
  together "Lint 120 swiftlint lint --quiet --strict --config .swiftlint.yml"
  together $simulator_build $restart "'Package build' 900 swift build --package-path StowerPackage --build-tests"
  # Alone, because some of these tests wait for real pages to be drawn.
  together "'Package tests' 300 swift test --package-path StowerPackage --skip-build"
  together "'macOS build' 900 $xcode CODE_SIGNING_ALLOWED=NO -destination generic/platform=macOS build"
  together "'iOS build' 900 $xcode CODE_SIGNING_ALLOWED=NO -destination generic/platform=iOS build"
fi

phones=("$(simulator 'Stower Tests iPhone 1' 'iPhone 17 Pro')" "$(simulator 'Stower Tests iPhone 2' 'iPhone 17 Pro')")
pad=com.apple.CoreSimulator.SimDeviceType.iPad-Pro-11-inch-M5-12GB
pads=("$(simulator 'Stower Tests iPad 1' $pad)" "$(simulator 'Stower Tests iPad 2' $pad)")
[[ ${#${=phones}} == 2 && ${#${=pads}} == 2 ]] || { print "FAILED  Could not start the simulators"; exit 1 }

# About half of the time on each device. The second simulator runs whatever
# is not listed here, so a new test is never left out.
first_phone=(ShareSheetUITests ReaderNoticeUITests ReopenLastArticleUITests ImportMenuUITests)
first_pad=(ShareSheetUITests ReaderNoticeUITests SettingsEntryUITests ReaderImageUITests ImportMenuUITests)
# simulator_tests <name> <id> <xcodebuild arguments...>
simulator_tests() {
  local name=$1 id=$2; shift 2
  rm -rf "$logs/$name.xcresult"
  print "'$name' 600 xcodebuild test-without-building -xctestrun ${(q)$(print $builds/Build/Products/*iphonesimulator*.xctestrun)} -destination id=$id -resultBundlePath '$logs/$name.xcresult' $*"
}
together \
  "$(simulator_tests 'iPhone tests 1' $phones[1] -only-testing:StowerUITests/${^first_phone})" \
  "$(simulator_tests 'iPhone tests 2' $phones[2] -only-testing:StowerUITests -skip-testing:StowerUITests/${^first_phone})" \
  "$(simulator_tests 'iPad tests 1' $pads[1] -only-testing:StowerUITests/${^first_pad})" \
  "$(simulator_tests 'iPad tests 2' $pads[2] -only-testing:StowerUITests -skip-testing:StowerUITests/${^first_pad})"

print "Everything passed in $((SECONDS - start)) s"
