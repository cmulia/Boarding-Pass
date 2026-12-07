#!/bin/bash
# Builds a release of Boarding Pass from the Xcode project and packages it as an installer .pkg.
#
#   scripts/release.sh            signed with Developer ID, notarized, stapled  → ready for GitHub
#   LOCAL=1 scripts/release.sh    ad-hoc signed, unsigned pkg, no notarization  → local testing only
#
# Settings (environment variables):
#   TEAM_ID         Apple team ID (default V59R4VU8R4)
#   NOTARY_PROFILE  keychain profile from `xcrun notarytool store-credentials` (default BoardingPass; falls back to the older F3Tester profile)
# Version numbers come from the Xcode project (MARKETING_VERSION / CURRENT_PROJECT_VERSION).
set -euo pipefail

TEAM_ID="${TEAM_ID:-V59R4VU8R4}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"
LOCAL="${LOCAL:-0}"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$ROOT/build/release"
DIST="$ROOT/dist"
cd "$ROOT"

step() { printf '\n==> %s\n' "$*"; }

settings="$(xcodebuild -project BoardingPass.xcodeproj -target BoardingPass -configuration Release -showBuildSettings 2>/dev/null)"
setting() { awk -F' = ' -v k="$1" '$1 ~ "^ *"k"$" {print $2; exit}' <<<"$settings"; }
VERSION="$(setting MARKETING_VERSION)"
BUILD="$(setting CURRENT_PROJECT_VERSION)"
BUNDLE_ID="$(setting PRODUCT_BUNDLE_IDENTIFIER)"
PKG="$DIST/Boarding-Pass-$VERSION.pkg"

if [ "$LOCAL" = 1 ]; then
  SIGN_ARGS=(CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= OTHER_CODE_SIGN_FLAGS=)
  PKG_SIGN_ID=""
else
  SIGN_ARGS=(CODE_SIGN_IDENTITY="Developer ID Application" DEVELOPMENT_TEAM="$TEAM_ID" OTHER_CODE_SIGN_FLAGS=--timestamp)
  PKG_SIGN_ID="$(security find-identity -v | awk -F'"' -v t="($TEAM_ID)" '/Developer ID Installer/ && index($2, t) {print $2; exit}')"
  [ -n "$PKG_SIGN_ID" ] || { echo "error: no 'Developer ID Installer' certificate for team $TEAM_ID in the keychain"; exit 1; }
fi

step "Building Boarding Pass $VERSION ($BUILD), Release, universal"
rm -rf "$WORK"
xcodebuild -project BoardingPass.xcodeproj -scheme BoardingPass -configuration Release -destination "generic/platform=macOS" \
  -derivedDataPath "$WORK/DerivedData" ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO \
  "${SIGN_ARGS[@]}" clean build -quiet
APP="$WORK/DerivedData/Build/Products/Release/Boarding Pass.app"

step "Verifying app"
codesign --verify --deep --strict --verbose=1 "$APP"
lipo -info "$APP/Contents/MacOS/Boarding Pass" "$APP/Contents/Helpers/f3write" "$APP/Contents/Helpers/f3read"
if codesign -d --entitlements - "$APP" 2>/dev/null | grep -q get-task-allow; then
  echo "error: app has the get-task-allow (debugging) entitlement; Apple will refuse to notarize it"; exit 1
fi
codesign -dvv "$APP" 2>&1 | grep -E '^(Authority|TeamIdentifier|Timestamp)=' || true

step "Building installer package"
mkdir -p "$DIST"
PKGROOT="$WORK/pkgroot"
mkdir -p "$PKGROOT"
ditto --noextattr --noqtn "$APP" "$PKGROOT/Boarding Pass.app"
pkgbuild --analyze --root "$PKGROOT" "$WORK/component.plist" >/dev/null
plutil -replace 0.BundleIsRelocatable -bool NO "$WORK/component.plist"
COPYFILE_DISABLE=1 pkgbuild --root "$PKGROOT" --component-plist "$WORK/component.plist" \
  --install-location /Applications --identifier "$BUNDLE_ID.pkg" --version "$VERSION" "$WORK/component.pkg" >/dev/null
productbuild --synthesize --package "$WORK/component.pkg" "$WORK/distribution.xml" >/dev/null
sed -i '' -e "s#<installer-gui-script minSpecVersion=\"[0-9]*\">#&\n    <title>Boarding Pass $VERSION</title>#" "$WORK/distribution.xml"
rm -f "$PKG"
if [ -n "$PKG_SIGN_ID" ]; then
  productbuild --distribution "$WORK/distribution.xml" --package-path "$WORK" --sign "$PKG_SIGN_ID" --timestamp "$PKG"
else
  productbuild --distribution "$WORK/distribution.xml" --package-path "$WORK" "$PKG"
fi

if [ "$LOCAL" != 1 ] && [ -z "$NOTARY_PROFILE" ]; then
  NOTARY_PROFILE=BoardingPass
  xcrun notarytool history --keychain-profile BoardingPass >/dev/null 2>&1 || NOTARY_PROFILE=F3Tester
fi
if [ "$LOCAL" != 1 ]; then
  step "Notarizing with Apple (usually a few minutes)"
  xcrun notarytool submit "$PKG" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$PKG"
  step "Gatekeeper check (what a downloader's Mac does)"
  spctl --assess --type install --verbose=2 "$PKG"
fi

step "Copying F3 and argp source (GPL: attach these to the GitHub Release with the .pkg)"
cp "$ROOT/build/f3-cache/"f3-*.tar.gz "$ROOT/build/f3-cache/"argp-*.tar.gz "$DIST/"

step "Done"
pkgutil --check-signature "$PKG" | head -3 || true
( cd "$DIST" && shasum -a 256 "$(basename "$PKG")" f3-*.tar.gz argp-*.tar.gz )
