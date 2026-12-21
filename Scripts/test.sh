#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export DYLD_LIBRARY_PATH="$(xcode-select -p)/Library/Developer/usr/lib"
swift test --jobs 3 --disable-xctest --enable-swift-testing
binary="$(swift build --show-bin-path)/BackgroundContext"
"$binary" --interface-check
"$binary" --interface-check --daily-check
"$binary" --interface-check --app-audio-check
"$binary" --interface-check --answer-check
