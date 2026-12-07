#!/bin/bash
# Times the Redact Text search, built optimized as the app is. With no argument it searches three made-up clips (typing,
# scrolling and idle), made in build/bench/videos the first time. Pass a JSON list of {"name", "video", "texts"} to time
# real recordings instead. What each search found goes to build/bench/<commit>. With --against and an earlier one of
# those folders, it says how many places seen there aren't covered now.
set -euo pipefail
cd "$(dirname "$0")"

developer=$(xcode-select -p)
if [[ ! -d "$developer/Library/Developer/Frameworks/Testing.framework" ]]; then
  developer=/Library/Developer/CommandLineTools
fi
frameworks="$developer/Library/Developer/Frameworks"
libraries="$developer/Library/Developer/usr/lib"
plugins="$developer/usr/lib/swift/host/plugins/testing"

mkdir -p build/bench
entry=Sources/App/ScreenStitchApp.swift
sed 's/^@main$//' "$entry" > build/bench/ScreenStitchApp.swift
sources=()
for file in Sources/*/*.swift; do
  [[ "$file" == "$entry" ]] || sources+=("$file")
done
swiftc -O -wmo -swift-version 5 -parse-as-library -target arm64-apple-macos15.0 \
  -F "$frameworks" -L "$libraries" -plugin-path "$plugins" \
  -Xlinker -rpath -Xlinker "$frameworks" -Xlinker -rpath -Xlinker "$libraries" \
  build/bench/ScreenStitchApp.swift "${sources[@]}" Tests/*.swift -o build/bench/run

before=""
if [[ "${1:-}" == "--against" ]]; then
  before="$PWD/$2"
  shift 2
fi
cases=${1:-}
if [[ -z "$cases" ]]; then
  cases=build/bench/cases.json
  videos="$PWD/build/bench/videos"
  texts='"Martha", "Stephens", "3421", "55407", "9820", "Bloomington"'
  cat > "$cases" <<JSON
[
  {"name": "typing", "video": "$videos/typing.mov", "texts": [$texts, "4242 4242 4242 9820"]},
  {"name": "scrolling", "video": "$videos/scrolling.mov", "texts": [$texts, "McClusky"]},
  {"name": "idle", "video": "$videos/idle.mov", "texts": [$texts]}
]
JSON
fi
out="build/bench/$(git rev-parse --short HEAD)$(git diff --quiet HEAD -- Sources || echo -dirty)"
rm -rf "$out"
mkdir -p "$out"
SCREEN_STITCH_BENCH="$cases" SCREEN_STITCH_BENCH_OUT="$out" SCREEN_STITCH_STATS="$out/workers.jsonl" SCREEN_STITCH_BENCH_BEFORE="$before" \
  build/bench/run --filter SearchBenchmark 2>&1 | grep -v "^[◇↳]"
echo "Found places are in $out"
