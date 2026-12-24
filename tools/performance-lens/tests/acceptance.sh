#!/usr/bin/env bash
# Runs the built command against the fixture loop and checks what it says.
# Run through `nix develop` from the project directory: tests/acceptance.sh
set -u
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0

check() { # name, wanted exit code, wanted text, command...
	local name=$1 code=$2 text=$3; shift 3
	local output; output=$("$@" 2>&1 </dev/null); local got=$?
	if [ $got -eq "$code" ] && grep -qF -- "$text" <<<"$output"; then
		echo "ok    $name"
	else
		echo "FAIL  $name: exit $got, wanted $code and '$text'"; echo "$output" | tail -30
		failures=$((failures + 1))
	fi
}

promise() { # gates -> path of a configuration with only that promise
	local file; file=$(mktemp "$work/XXXX.json5")
	sed '/promises: \[/,$d' tests/fixture.json5 | sed "s|root: \"..\"|root: \"$PWD\", output: \"$work/runs\"|" >"$file"
	echo "promises: [{id: \"p\", says: \"\", gates: [$1]}]}" >>"$file"
	echo "$file"
}
measure() { build/oplens measure --config "$(promise "$2")" --scenario "$1"; }

mkdir -p build
odin build cmd/oplens -o:speed -vet -out:build/oplens || exit 1
odin build tests/loop -o:speed -vet -define:OPLENS=true -out:build/loop || exit 1
odin build tests/loop -o:speed -vet -out:build/loop-off || exit 1

# The digest the fixture must have, computed once from the program itself.
OPLENS_LOG=$work/log build/loop 700 50
digest=$(sed -n 's/^digest\t//p' "$work/log")

check "a kept promise" 0 "[pass] p" measure steady \
	"{scenario: 'steady', metric: 'heap.allocs', max: 0}, {scenario: 'steady', metric: 'digest', equals: '$digest'}, {scenario: 'steady', metric: 'work.p50_ms', max: 0.5}"
check "a changed result" 2 "result changed" measure salted "{scenario: 'salted', metric: 'digest', equals: '$digest'}"
check "an allocation, with its place" 2 "loop/main.odin:39" measure allocating "{scenario: 'allocating', metric: 'heap.allocs', max: 0}"
check "missed deadlines" 2 "FAIL          slow frames.missed" measure slow "{scenario: 'slow', metric: 'frames.missed', max: 0}"
check "a timing from one launch" 3 "a timing needs 3 launches" measure salted "{scenario: 'salted', metric: 'work.p50_ms', max: 0.5}"
check "a p99 from few frames" 4 "a p99 needs 500 values" measure slow "{scenario: 'slow', metric: 'work.p99_ms', max: 5}"
check "a program without probes" 4 "no probe log" measure unprobed "{scenario: 'unprobed', metric: 'heap.allocs', max: 0}"
check "a program that is not built" 4 "not run" measure missing "{scenario: 'missing', metric: 'heap.allocs', max: 0}"
check "a gate that was not selected" 4 "PARTIAL" measure steady "{scenario: 'steady', metric: 'heap.allocs', max: 0}, {scenario: 'slow', metric: 'heap.allocs', max: 0}"
check "a misspelt setting" 1 "unknown setting" measure steady "{scenario: 'steady', metric: 'heap.allocs', maximum: 0}"

kept=$(promise "{scenario: 'steady', metric: 'heap.allocs', max: 0}")
build/oplens measure --config "$kept" --scenario steady --out "$work/kept" >/dev/null 2>&1
check "judging again" 0 "[pass] p" build/oplens check "$work/kept" --config "$kept"
stricter=$(promise "{scenario: 'steady', metric: 'frames.count', max: 5}")
check "judging again, stricter" 2 "[FAIL] p" build/oplens check "$work/kept" --config "$stricter"

if nm build/loop-off | grep -qi oplens || strings build/loop-off | grep -qi oplens_; then
	echo "FAIL  disabled probes left something behind"; failures=$((failures + 1))
else
	echo "ok    disabled probes leave nothing behind"
fi

[ $failures -eq 0 ] && echo "all passed" || { echo "$failures failed"; exit 1; }
