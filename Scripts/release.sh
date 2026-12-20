#!/bin/bash
# Prepare artifacts only. Publication is a separate, explicit action.
set -euo pipefail
cd "$(dirname "$0")/.."
fail() { echo "$1" >&2;exit 2; }
mode="${1:-}"
profile="${BC_NOTARY_PROFILE:-BC-Notary}"
case "$mode" in
  --local) [[ -z "${BC_DEVELOPER_ID:-}" && "${BC_REQUIRE_APPLE:-0}" != 1 ]] || fail 'Apple signing is configured. Use --apple.' ;;
  --apple)
    [[ "${BC_DEVELOPER_ID:-}" == 'Developer ID Application: '* ]] || fail 'BC_DEVELOPER_ID must name a Developer ID Application identity.'
    security find-identity -v -p codesigning | grep -F "\"$BC_DEVELOPER_ID\"" >/dev/null || fail 'Developer ID identity and private key required.'
    xcrun --find notarytool >/dev/null
    xcrun --find stapler >/dev/null
    xcrun notarytool history --keychain-profile "$profile" >/dev/null || fail 'Check the notarytool Keychain profile.'
    ;;
  *) fail 'Usage: bash Scripts/release.sh --local | --apple' ;;
esac

value() { plutil -extract "$1" raw Resources/Info.plist; }
version="$(value CFBundleShortVersionString)"
build="$(value CFBundleVersion)"
account="$(value CFBundleIdentifier)"
base=https://github.com/Ivlad003/background-context/releases
[[ "$(value SUFeedURL)" == "$base/latest/download/appcast.xml" ]] || fail 'Wrong update URL'
[[ "$(value SURequireSignedFeed)" == true && "$(value SUVerifyUpdateBeforeExtraction)" == true ]] || fail 'Unsigned updates disabled'
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$build" =~ ^[0-9]+$ ]] || fail 'Bad version'
destination="$PWD/dist/release-v$version"
[[ ! -e "$destination" && ! -L "$destination" ]] || fail 'Release already staged'
appName="Background Context $version.app"
src="$PWD/dist/$appName"
zip="Background-Context-$version.zip"
prefix="$base/download/v$version/"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/bc-release.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/feed" "$tmp/verify"
app="$tmp/$appName"

if [[ "$mode" == --apple ]]; then
  BC_REQUIRE_APPLE=1 bash Scripts/build.sh --export
elif [[ ! -d "$src" ]]; then
  bash Scripts/build.sh --export
fi
tools="$(bash Scripts/sparkle.sh)/bin"
[[ "$("$tools/generate_keys" --account "$account" -p)" == "$(value SUPublicEDKey)" ]] || fail 'Wrong Sparkle account or key'
ditto --noextattr --norsrc "$src" "$app"
codesign --verify --deep --strict "$app"
cmp Resources/Info.plist "$app/Contents/Info.plist"
if [[ "$mode" == --apple ]]; then
  codesign -dvv "$app" 2>&1 | grep -F "Authority=$BC_DEVELOPER_ID"
  ditto -c -k --keepParent --norsrc --noextattr "$app" "$tmp/submission.zip"
  xcrun notarytool submit "$tmp/submission.zip" --keychain-profile "$profile" --wait --output-format plist >"$tmp/submission.plist"
  if [[ "$(plutil -extract status raw "$tmp/submission.plist")" != Accepted ]]; then
    echo "Submission $(plutil -extract id raw "$tmp/submission.plist")" >&2
    fail 'Notarization was not accepted. Inspect notarytool log.'
  fi
  xcrun stapler staple "$app"
  xcrun stapler validate "$app"
else
  codesign -dvv "$app" 2>&1 | grep -Fx 'Signature=adhoc'
fi
ditto -c -k --keepParent --norsrc --noextattr "$app" "$tmp/feed/$zip"
ditto -x -k "$tmp/feed/$zip" "$tmp/verify"
codesign --verify --strict --deep "$tmp/verify/$appName"
if [[ "$mode" == --apple ]]; then
  xcrun stapler validate "$tmp/verify/$appName"
  spctl --assess --type execute -vv "$tmp/verify/$appName"
fi
"$tools/generate_appcast" --account "$account" --maximum-deltas 0 --download-url-prefix "$prefix" \
  --link https://ivlad003.github.io/background-context/ --full-release-notes-url "$base/tag/v$version" "$tmp/feed"
(
  cd "$tmp/feed"
  "$tools/sign_update" --account "$account" --verify appcast.xml
  signature="$(python3 - "$zip" "$prefix" "$account" "$version" "$build" <<'PY'
import os,sys,xml.etree.ElementTree as ET
zipfile,prefix,account,version,build=sys.argv[1:]
channel=ET.parse('appcast.xml').find('channel')
ns='{http://www.andymatuschak.org/xml-namespaces/sparkle}'
item,=channel.findall('item')
enclosure,=item.findall('enclosure')
if (channel.findtext(ns+'bundleIdentifier')!=account or item.findtext(ns+'version')!=build
    or item.findtext(ns+'shortVersionString')!=version or enclosure.get('url')!=prefix+zipfile
    or int(enclosure.get('length'))!=os.stat(zipfile).st_size):
    raise ValueError('Archive and appcast differ')
print(enclosure.attrib[ns+'edSignature'])
PY
)"
  "$tools/sign_update" --account "$account" --verify "$zip" "$signature"
  shasum -a 256 "$zip" appcast.xml > SHA256SUMS.txt
  shasum -a 256 -c SHA256SUMS.txt
)
mv "$tmp/feed" "$destination"
echo "$destination"
