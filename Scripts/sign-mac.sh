#!/bin/bash
set -euo pipefail
app="${1:?Pass the application bundle}"
if [[ -z "${BC_DEVELOPER_ID:-}" ]]; then
  if [[ "${BC_REQUIRE_APPLE:-0}" == 1 ]]; then echo 'Developer ID Application required' >&2;exit 2;fi
  # A local build cannot enable Team-ID library validation with the vendor-signed framework.
  codesign --force --timestamp=none --sign - --entitlements Resources/Audio.entitlements "$app"
  exit 0
fi
if [[ "$BC_DEVELOPER_ID" != "Developer ID Application: "* ]] || ! security find-identity -v -p codesigning | grep -Fq "\"$BC_DEVELOPER_ID\"";then
  echo "Missing Developer ID Application identity and private key" >&2;exit 2
fi
sign() {
  codesign --force --timestamp --options runtime --sign "$BC_DEVELOPER_ID" "$@"
}
framework="$app/Contents/Frameworks/Sparkle.framework"
sp="$framework/Versions/B"
for helper in "$sp"/XPCServices/*.xpc;do
  sign --preserve-metadata=entitlements "$helper"
done
sign "$sp/Autoupdate"
sign "$sp/Updater.app"
sign "$framework"
sign --entitlements Resources/Audio.entitlements "$app"
codesign --verify --deep --strict "$app"
codesign -dvv "$app" 2>&1 | grep -F "Authority=$BC_DEVELOPER_ID"
