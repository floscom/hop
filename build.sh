#!/bin/bash
# Builds build/Hop.app (universal: Apple silicon + Intel) and signs it.
# Signs with CODESIGN_IDENTITY (from the environment or a git-ignored signing.env next to this script),
# else the first Developer ID / Apple Development identity, else ad-hoc.
set -euo pipefail
cd "$(dirname "$0")"
[ -f signing.env ] && source signing.env

DERIVED=build/DerivedData
APP=build/Hop.app
LOG=build/xcodebuild.log

mkdir -p build
# Signing happens below, so this needs no Apple account or team.
xcodebuild -project Hop.xcodeproj -scheme Hop -configuration Release -derivedDataPath "$DERIVED" \
  -destination 'generic/platform=macOS' ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO \
  build >"$LOG" 2>&1 || { grep -E "error:" "$LOG" | head -20; echo "Build failed, see $LOG"; exit 1; }

rm -rf "$APP"
ditto "$DERIVED/Build/Products/Release/Hop.app" "$APP"
# Hop isn't sandboxed, so it doesn't need Sparkle's XPC services.
rm -rf "$APP/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices" "$APP/Contents/Frameworks/Sparkle.framework/XPCServices"
# The debug map would publish the folder it was built in; the dSYM next to the build keeps the symbols.
strip -S "$APP/Contents/MacOS/Hop"

# Always the same certificate: macOS ties granted permissions to the signature, and Sparkle only installs
# updates signed by the same team. Put CODESIGN_IDENTITY="..." in signing.env to pin it.
IDENTITY="${CODESIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Developer ID Application/ {print $2}' | head -1)}"
IDENTITY="${IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development/ {print $2}' | head -1)}"
# Inside out: Sparkle's helpers, the framework, then the app. A real certificate gets the secure timestamp.
# Ad-hoc skips the hardened runtime, whose library validation would refuse a framework without a team ID.
sign() {
  local flags=(--force --options runtime --timestamp --sign "$1")
  [ "$1" = - ] && flags=(--force --sign -)
  local fw="$APP/Contents/Frameworks/Sparkle.framework"
  codesign "${flags[@]}" "$fw/Versions/B/Autoupdate" &&
  codesign "${flags[@]}" "$fw/Versions/B/Updater.app" &&
  codesign "${flags[@]}" "$fw" &&
  codesign "${flags[@]}" --entitlements Config/Hop.entitlements "$APP"
}
if [ -n "$IDENTITY" ] && sign "$IDENTITY"; then
  echo "✓ $APP  (signed: $IDENTITY)"
else
  sign - && echo "✓ $APP  (ad-hoc signed — macOS may ask for permissions again after each rebuild)"
fi
