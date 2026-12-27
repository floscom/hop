#!/bin/bash
# Publishes a release: ./release.sh 1.1.0
# Bumps the version in the Xcode project, builds and signs (build.sh), notarizes when signed with Developer ID,
# signs the zip for Sparkle, writes appcast.xml, uploads both to the GitHub release v1.1.0 and points the
# Homebrew cask at it. Installed apps find it through SUFeedURL (…/releases/latest/download/appcast.xml)
# within a day, or with Check for Updates….
#
# Needs: a clean git tree, `gh` logged in, CODESIGN_IDENTITY in signing.env, the Sparkle key in the login
# Keychain (generate_keys --account hop), and for notarization NOTARY_PROFILE (xcrun notarytool
# store-credentials), e.g. also in signing.env.
set -euo pipefail
cd "$(dirname "$0")"
[ -f signing.env ] && source signing.env

VERSION="${1:?usage: ./release.sh 1.2.3}"
REPO="floscom/hop"
TAP="floscom/homebrew-tap"
PROJECT=Hop.xcodeproj/project.pbxproj
APP=build/Hop.app
ZIP="dist/Hop-$VERSION.zip"
SPARKLE=build/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin

[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Version must look like 1.2.3"; exit 1; }
[ -z "$(git status --porcelain)" ] || { echo "Commit or stash your changes first"; exit 1; }
! git rev-parse -q --verify "refs/tags/v$VERSION" >/dev/null || { echo "v$VERSION already exists"; exit 1; }
# Never fall back to whatever certificate comes first: its name is published inside the app.
[ -n "${CODESIGN_IDENTITY:-}" ] || { echo "Set CODESIGN_IDENTITY in signing.env"; exit 1; }

# Sparkle compares CFBundleVersion, so it goes up by one with every release.
BUILD=$(( $(sed -n 's/.*CURRENT_PROJECT_VERSION = \([0-9]*\);.*/\1/p' "$PROJECT" | head -1) + 1 ))
MIN_OS=$(sed -n 's/.*MACOSX_DEPLOYMENT_TARGET = \([0-9.]*\);.*/\1/p' "$PROJECT" | head -1)
trap 'git checkout -- "$PROJECT"' EXIT
sed -i '' -e "s/MARKETING_VERSION = [^;]*;/MARKETING_VERSION = $VERSION;/" \
  -e "s/CURRENT_PROJECT_VERSION = [^;]*;/CURRENT_PROJECT_VERSION = $BUILD;/" "$PROJECT"

./build.sh
[ -x "$SPARKLE/sign_update" ] || { echo "Sparkle tools missing in $SPARKLE"; exit 1; }
SIGNED_BY=$(codesign -dvv "$APP" 2>&1 | sed -n 's/^Authority=//p' | head -1)
[ "$SIGNED_BY" = "$CODESIGN_IDENTITY" ] || { echo "Signed by '$SIGNED_BY', not by CODESIGN_IDENTITY"; exit 1; }

mkdir -p dist
rm -f "$ZIP"
if [[ "$SIGNED_BY" == "Developer ID Application"* ]] && [ -n "${NOTARY_PROFILE:-}" ]; then
  ditto -c -k --keepParent "$APP" "$ZIP"
  xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$APP"
  rm "$ZIP"
else
  echo "⚠ Not notarized (needs a Developer ID Application certificate and NOTARY_PROFILE)."
  echo "  Updates still install; a first download has to be approved once, see README."
fi
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
SIGNATURE=$("$SPARKLE/sign_update" --account hop "$ZIP") # sparkle:edSignature="…" length="…"

# Release notes: the commit subjects since the last release.
PREV=$(git describe --tags --abbrev=0 2>/dev/null || true)
NOTES="- First release"
if [ -n "$PREV" ]; then
  NOTES=$(git log --pretty='- %s' --invert-grep --grep='^Release ' "$PREV..HEAD")
  NOTES="${NOTES:-- Maintenance release}"
fi
NOTES_HTML=$(printf '%s\n' "$NOTES" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' -e 's|^- \(.*\)|<li>\1</li>|')

# One item is enough: Sparkle only needs the newest version.
cat > dist/appcast.xml <<EOF
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Hop</title>
    <item>
      <title>Hop $VERSION</title>
      <pubDate>$(LC_ALL=C date -u "+%a, %d %b %Y %H:%M:%S +0000")</pubDate>
      <sparkle:version>$BUILD</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>$MIN_OS</sparkle:minimumSystemVersion>
      <description><![CDATA[<ul>
$NOTES_HTML
</ul>]]></description>
      <enclosure url="https://github.com/$REPO/releases/download/v$VERSION/Hop-$VERSION.zip" type="application/octet-stream" $SIGNATURE/>
    </item>
  </channel>
</rss>
EOF

trap - EXIT
git diff --quiet -- "$PROJECT" || git commit -q -m "Release $VERSION" -- "$PROJECT"
git tag "v$VERSION"
git push -q origin HEAD "v$VERSION"
gh release create "v$VERSION" "$ZIP" dist/appcast.xml --repo "$REPO" --title "Hop $VERSION" --notes "$NOTES"

# Homebrew: the cask gets the new version and checksum.
TAP_DIR=$(mktemp -d)
gh repo clone "$TAP" "$TAP_DIR" -- -q --depth 1
sed -i '' -e "s/^  version \".*\"/  version \"$VERSION\"/" \
  -e "s/^  sha256 \".*\"/  sha256 \"$(shasum -a 256 "$ZIP" | cut -d' ' -f1)\"/" "$TAP_DIR/Casks/hop.rb"
git -C "$TAP_DIR" commit -q -m "hop $VERSION" -- Casks/hop.rb && git -C "$TAP_DIR" push -q
rm -rf "$TAP_DIR"
echo "✓ v$VERSION released (build $BUILD)"
