#!/usr/bin/env bash
# Runs the built command against the fixture loop and checks what it says.
# Run through `nix develop` from the project directory: tests/acceptance.sh
set -u
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# Checks do not depend on each other, so they run side by side; six at a time
# leaves most of this machine's processors free, and timings stay honest.
check() { # name, wanted exit code, wanted text, command...
	while [ "$(jobs -rp | wc -l)" -ge 6 ]; do wait -n; done
	check_now "$@" >"$(mktemp "$work/result.XXXX")" &
}
check_now() {
	local name=$1 code=$2 text=$3; shift 3
	local output; output=$("$@" 2>&1 </dev/null); local got=$?
	if [ $got -eq "$code" ] && grep -qF -- "$text" <<<"$output"; then
		echo "ok    $name"
	else
		echo "FAIL  $name: exit $got, wanted $code and '$text'"; echo "$output" | tail -30
	fi
}

promise() { # gates -> path of a configuration with only that promise
	local file; file=$(mktemp "$work/XXXX.json5")
	sed '/promises: \[/,$d' tests/fixture.json5 | sed "s|root: \"..\"|root: \"$PWD\", output: \"$work/runs\"|; s|TERMINAL|$PWD/tools/headless-terminal.sh|" >"$file"
	echo "promises: [{id: \"p\", says: \"\", gates: [$1]}]}" >>"$file"
	echo "$file"
}
measure() { build/oplens measure --config "$(promise "$2")" --scenario "$1"; }

mkdir -p build
build() { odin build "$@" -o:speed -vet || echo "$1" >>"$work/broken"; }
build cmd/oplens -define:OPLENS=true -out:build/oplens &
build tests/loop -define:OPLENS=true -out:build/loop &
build tests/tty -define:OPLENS=true -out:build/tty &
build tests/loop -out:build/loop-off &
build tests/tty -out:build/tty-off &
wait
[ -e "$work/broken" ] && { echo "does not build:"; cat "$work/broken"; exit 1; }

# The digest the fixture must have, computed once from the program itself.
OPLENS_LOG=$work/log build/loop 700 50
digest=$(sed -n 's/^digest\t//p' "$work/log")

check "a kept promise" 0 "[pass] p" measure steady \
	"{scenario: 'steady', metric: 'heap.allocs', max: 0}, {scenario: 'steady', metric: 'digest', equals: '$digest'}, {scenario: 'steady', metric: 'work.p50_ms', max: 0.5}"
check "a changed result" 2 "result changed" measure salted "{scenario: 'salted', metric: 'digest', equals: '$digest'}"
check "an allocation, with its place" 2 "loop/main.odin:40" measure allocating "{scenario: 'allocating', metric: 'heap.allocs', max: 0}"
check "allocations nobody counted" 4 "does not use oplens.counted" measure uncounted "{scenario: 'uncounted', metric: 'heap.allocs', max: 0}"
check "the slowest frames" 2 "slowest frames, launch" measure slow "{scenario: 'slow', metric: 'frames.missed', max: 0}"
check "dropped frames nobody counted" 4 "never calls oplens.dropped" measure uncounted "{scenario: 'uncounted', metric: 'frames.dropped', max: 0}"
check "no dropped frames" 0 "[pass] p" measure steady "{scenario: 'steady', metric: 'frames.dropped', max: 0}"
check "missed deadlines" 2 "FAIL          slow frames.missed" measure slow "{scenario: 'slow', metric: 'frames.missed', max: 0}"
check "a timing from one launch" 3 "a timing needs 3 launches" measure salted "{scenario: 'salted', metric: 'work.p50_ms', max: 0.5}"
check "a p99 from few frames" 4 "a p99 needs 500 values" measure slow "{scenario: 'slow', metric: 'work.p99_ms', max: 5}"
check "a program without probes" 4 "no probe log" measure unprobed "{scenario: 'unprobed', metric: 'heap.allocs', max: 0}"
check "a program that is not built" 4 "not run" measure missing "{scenario: 'missing', metric: 'heap.allocs', max: 0}"
check "a gate that was not selected" 4 "PARTIAL" measure steady "{scenario: 'steady', metric: 'heap.allocs', max: 0}, {scenario: 'slow', metric: 'heap.allocs', max: 0}"
check "a misspelt setting" 1 "unknown setting" measure steady "{scenario: 'steady', metric: 'heap.allocs', maximum: 0}"

check "a terminal program, counted" 0 "[pass] p" measure terminal \
	"{scenario: 'terminal', metric: 'pty.frames', min: 301, max: 301}, {scenario: 'terminal', metric: 'output.max_bytes', max: 28, min: 28}, {scenario: 'terminal', metric: 'pty.shared_images', min: 1}"
# The image has another name in every launch, and "?2026l" comes once more at the end.
check "the same output" 0 "[pass] p" measure terminal "{scenario: 'terminal', metric: 'digest', equals: '9c7dcc6498c0b5c1'}"
check "another picture" 2 "result changed" measure repainted "{scenario: 'repainted', metric: 'digest', equals: '9c7dcc6498c0b5c1'}"
check "no output to compare" 4 "reported no digest" measure wordless "{scenario: 'wordless', metric: 'digest', equals: 'cbf29ce484222325'}"
# A frame is 28 bytes, drawn every 10 ms and read in 28.
check "a terminal that reads slowly" 0 "[pass] p" measure crawling "{scenario: 'crawling', metric: 'pty.interval.p50_ms', min: 26, max: 30}"
# The fixture draws every 10 ms, so an answer takes 0 to 10 ms, or 30 more. The limits
# are five standard deviations of the median wide, so chance does not break them.
check "a quick answer to input" 0 "[pass] p" measure quick "{scenario: 'quick', metric: 'latency.p50_ms', min: 1, max: 9}"
check "a slow answer to input" 0 "[pass] p" measure sluggish "{scenario: 'sluggish', metric: 'latency.p50_ms', min: 30, max: 42}"
# The fixture sleeps 10 ms for every frame, and an interval can only be longer than that.
check "a program without probes, from outside" 0 "seen from outside only" measure released "{scenario: 'released', metric: 'latency.p50_ms', max: 9}, {scenario: 'released', metric: 'pty.interval.p50_ms', min: 9.5, max: 13}"
check "a program without probes, from inside" 4 "no probe log" measure released "{scenario: 'released', metric: 'work.p50_ms', max: 9}"
check "no answer to input" 4 "only 0 of 100 inputs were answered" measure deaf "{scenario: 'deaf', metric: 'latency.p50_ms', max: 50}"
check "a word that comes and goes by itself" 4 "without a key" measure blinking "{scenario: 'blinking', metric: 'latency.p50_ms', max: 50}"

if command -v cage >/dev/null && command -v ghostty >/dev/null; then
	# The fixture mentions a shared image, which a replay must refuse.
	check "a replay that cannot be faithful" 4 "cannot be replayed" measure real "{scenario: 'real', metric: 'frames.count', min: 50}"
	check "a program in a real terminal" 0 "[pass] p" measure homeless "{scenario: 'homeless', metric: 'frames.count', min: 50}"
else
	check "no terminal on this machine" 4 "no terminal: cage is not installed" measure homeless "{scenario: 'homeless', metric: 'frames.count', min: 50}"
fi

kept=$(promise "{scenario: 'steady', metric: 'heap.allocs', max: 0}")
build/oplens measure --config "$kept" --scenario steady --out "$work/kept" >/dev/null 2>&1
check "judging again" 0 "[pass] p" build/oplens check "$work/kept" --config "$kept"
stricter=$(promise "{scenario: 'steady', metric: 'frames.count', max: 5}")
check "judging again, stricter" 2 "[FAIL] p" build/oplens check "$work/kept" --config "$stricter"

other=$(promise "{scenario: 'steady', metric: 'heap.allocs', max: 0}")
sed -i 's/"700", "50"\]/"700", "50", "1"]/' "$other"
check "judging evidence of another command" 4 "measured with other settings" build/oplens check "$work/kept" --config "$other"

check "no drift from itself" 0 "nothing moved" build/oplens check "$work/kept" --config "$kept" --against "$work/kept"
mkdir "$work/heavier"
sed 's/"heap.allocs": 0/"heap.allocs": 7/' "$work/kept/evidence.json" >"$work/heavier/evidence.json"
grep -q '"heap.allocs": 7' "$work/heavier/evidence.json" || echo "FAIL  the evidence is written in another way" >"$work/result.sed"
check "drift for the better" 0 "better  steady heap.allocs  7 -> 0" build/oplens check "$work/kept" --config "$kept" --against "$work/heavier"
roomy=$(promise "{scenario: 'steady', metric: 'heap.allocs', max: 9}")
check "drift for the worse" 2 "WORSE   steady heap.allocs  0 -> 7" build/oplens check "$work/heavier" --config "$roomy" --against "$work/kept"

mkdir "$work/probes"
check "a report to rplens" 0 "$digest" env RPLENS_PROBE_DIR="$work/probes" build/oplens bridge --config "$kept" --scenario steady
check "a comparison without a digest" 1 "declares no digest" env RPLENS_PROBE_DIR="$work/probes" build/oplens bridge --config "$kept" --scenario slow

nothing_left() { ! { nm build/loop-off; strings build/loop-off; } | grep -i oplens; }
check "disabled probes leave nothing behind" 0 "" nothing_left

wait
cat "$work"/result.*
failures=$(cat "$work"/result.* | grep -c '^FAIL')
[ "$failures" -eq 0 ] && echo "all passed" || { echo "$failures failed"; exit 1; }
