#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
swiftc -parse-as-library -D BC_TOOL_CHECK -target "$(uname -m)-apple-macos15.0" -swift-version 5 -whole-module-optimization -Onone \
  Sources/BackgroundContext/Shared.swift Sources/BackgroundContext/*/*.swift \
  Scripts/CatalogCheck.swift -o .build/CatalogCheck
.build/CatalogCheck .build/VoiceCatalog.json
