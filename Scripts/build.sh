#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
APP="$HOME/Applications/Background Context.app"
if [[ "${1:-}" == "--export" ]]; then
    VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
    mkdir -p dist
    APP="$PWD/dist/Background Context $VERSION.app"
    if [[ -e "$APP" || -L "$APP" ]]; then echo "Перемістіть попередню збірку з dist." >&2; exit 1; fi
elif [[ "${1:-}" == "--stage" ]]; then
    mkdir -p "$HOME/Applications"
    VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
    APP="$HOME/Applications/Background Context $VERSION.app"
    if [[ -e "$APP" || -L "$APP" ]]; then echo "Збірка з цією версією вже існує." >&2; exit 1; fi
elif pgrep -x BackgroundContext >/dev/null; then
    echo "Спочатку закрийте Background Context через меню програми." >&2
    exit 1
fi
if [[ "${1:-}" != "--export" ]]; then mkdir -p "$HOME/Applications"; fi
TEMP="$(mktemp -d "${TMPDIR:-/tmp}/background-context.XXXXXX")"
trap 'rm -rf "$TEMP"' EXIT
STAGE="$TEMP/Background Context.app"
mkdir -p "$STAGE/Contents/MacOS" "$STAGE/Contents/Resources" "$TEMP/Icon.iconset"
sparkle="$(bash Scripts/sparkle.sh)"
mkdir -p "$STAGE/Contents/Frameworks"
ditto --noextattr --norsrc "$sparkle/Sparkle.framework" "$STAGE/Contents/Frameworks/Sparkle.framework"
cp -X "$sparkle/LICENSE" "$STAGE/Contents/Resources/Sparkle-LICENSE.txt"
swiftc -F "$sparkle" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks -swift-version 5 -target "$(uname -m)-apple-macos15.0" -parse-as-library \
  -file-prefix-map "$PWD=." -debug-prefix-map "$PWD=." -whole-module-optimization -O -module-name BackgroundContext \
  Sources/BackgroundContext/Shared.swift Sources/BackgroundContext/*/*.swift \
  -o "$STAGE/Contents/MacOS/BackgroundContext"
cp -X Sources/BackgroundContext/Resources/VoiceCatalog.json "$STAGE/Contents/Resources/"
cp -X Resources/Info.plist "$STAGE/Contents/Info.plist"
swift Scripts/Icon.swift "$TEMP/Icon.iconset"
iconutil -c icns "$TEMP/Icon.iconset" -o "$STAGE/Contents/Resources/Icon.icns"
if test -f .models/ggml-small-q5_1.bin; then
  echo "ae85e4a935d7a567bd102fe55afc16bb595bdb618e11b2fc7591bc08120411bb  .models/ggml-small-q5_1.bin" | shasum -a 256 -c -
  cp -X .models/ggml-small-q5_1.bin "$STAGE/Contents/Resources/"
fi
if test -f .models/ggml-tiny.bin; then
  echo "be07e048e1e599ad46341c8d2a135645097a538221678b7acdd1b1919c6e1b21  .models/ggml-tiny.bin" | shasum -a 256 -c -
  cp -X .models/ggml-tiny.bin "$STAGE/Contents/Resources/"
fi
cp -X Resources/Whisper-LICENSE.txt README.md Tern.md Guidance.md Agents.md Audio.md Research.md Filter.md Attachments.md SFCC.md "$STAGE/Contents/Resources/"
mkdir -p "$STAGE/Contents/Resources/Examples/TernReview"
cp -X Examples/TernReview/prepare.py Examples/TernReview/dynamic.py "$STAGE/Contents/Resources/Examples/TernReview/"
cp -X Examples/glossary.json Examples/SKILL.md "$STAGE/Contents/Resources/Examples/"
plutil -lint "$STAGE/Contents/Info.plist" Resources/Audio.entitlements
/usr/bin/xattr -cr "$STAGE"
bash Scripts/sign-mac.sh "$STAGE"
codesign --verify --deep --strict "$STAGE"
if [[ "${1:-}" == "--stage" || "${1:-}" == "--export" ]]; then
  [[ ! -e "$APP" && ! -L "$APP" ]] || exit 1
elif pgrep -x BackgroundContext >/dev/null; then
  echo "Застосунок запущено під час збірки. Встановлення скасовано." >&2
  exit 1
fi
if test -e "$APP"; then
  test ! -L "$APP"
  test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist")" = "app.background-context.mac"
  mv "$APP" "$TEMP/previous.app"
fi
if ! mv "$STAGE" "$APP"; then
  if test -d "$TEMP/previous.app"; then mv "$TEMP/previous.app" "$APP"; fi
  exit 1
fi
# Cloud-synced folders can add FinderInfo when the finished bundle is moved.
if [[ "${1:-}" == "--export" ]]; then
  xattr -d com.apple.FinderInfo "$APP" 2>/dev/null || true
fi
codesign --verify --deep --strict "$APP"
echo "$APP"
