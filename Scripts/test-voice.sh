#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
TEMP="$(mktemp -d "$PWD/.build/speech.XXXXXX")"
trap 'rm -rf "$TEMP"' EXIT
say -v Samantha -r 145 -o "$TEMP/test.aiff" "The sky is blue. The train arrives at seven in the morning."
afconvert "$TEMP/test.aiff" "$TEMP/test.wav" -d LEI16@16000 -f WAVE -c 1
swiftc -swift-version 5 -parse-as-library -D BC_TOOL_CHECK -target "$(uname -m)-apple-macos15.0" -whole-module-optimization -Onone Sources/BackgroundContext/Shared.swift Sources/BackgroundContext/*/*.swift Scripts/WhisperCheck.swift -o "$TEMP/check"
"$TEMP/check" "${1:-.models/ggml-tiny.bin}" "$TEMP/test.wav"
