#!/bin/bash
# Return the path to the pinned distribution. Re-extract the verified archive on each build.
set -euo pipefail
cd "$(dirname "$0")/.."
version=2.11.0
digest=34940e60a4f8a0b1c3bcbb8a6ecc15a0708b55d0b667e9a3bfc732df354bb89e
dir="$PWD/.build/sparkle-$version"
mkdir -p "$dir"
archive="$dir/Sparkle.tar.xz"
if [[ ! -f "$archive" ]];then
  curl --proto '=https' --proto-redir '=https' -fLsS --retry 3 "https://github.com/sparkle-project/Sparkle/releases/download/$version/Sparkle-$version.tar.xz" -o "$archive.part"
  echo "$digest  $archive.part" | shasum -a 256 -c - >&2
  mv "$archive.part" "$archive"
fi
echo "$digest  $archive" | shasum -a 256 -c - >&2
tar -xJf "$archive" -C "$dir" Sparkle.framework bin LICENSE
/usr/bin/xattr -cr "$dir/Sparkle.framework"
codesign --verify --deep --strict "$dir/Sparkle.framework"
echo "$dir"
