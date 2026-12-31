#!/bin/zsh
# Builds the Mac app for others to download: Release, signed with Developer ID, notarized,
# in a disk image. Takes the variables of build-bundled-app.sh, with Developer ID profiles and a
# Developer ID Application identity, and an App Store Connect API key for the notary service.
# The disk image goes to build/, which git ignores. Nothing is published.
set -euo pipefail

: "${WIREPAD_NOTARY_KEY:?Set the path of your App Store Connect API key (.p8)}"
: "${WIREPAD_NOTARY_KEY_ID:?Set the key ID}"
: "${WIREPAD_NOTARY_ISSUER:?Set the issuer ID}"

project_root="$(cd "$(dirname "$0")/.." && pwd)"
export WIREPAD_CONFIGURATION=Release
export WIREPAD_DERIVED_ROOT="${WIREPAD_DERIVED_ROOT:-/private/tmp/WiredPadReleaseData}"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

notarize() {
  local result="$work/notary.plist" id
  xcrun notarytool submit "$1" --wait --timeout 30m --output-format plist \
    --key "$WIREPAD_NOTARY_KEY" --key-id "$WIREPAD_NOTARY_KEY_ID" --issuer "$WIREPAD_NOTARY_ISSUER" \
    > "$result" || true
  if [[ "$(/usr/libexec/PlistBuddy -c 'Print :status' "$result" 2>/dev/null)" != Accepted ]]; then
    print -u2 "Not notarized: $1"
    cat "$result" >&2
    id="$(/usr/libexec/PlistBuddy -c 'Print :id' "$result" 2>/dev/null)" && xcrun notarytool log "$id" \
      --key "$WIREPAD_NOTARY_KEY" --key-id "$WIREPAD_NOTARY_KEY_ID" --issuer "$WIREPAD_NOTARY_ISSUER" >&2
    return 1
  fi
}

"$project_root/DriverKitPrototype/build-bundled-app.sh"
app="$WIREPAD_DERIVED_ROOT/Mac/Build/Products/Release/WiredPadMac.app"
python3 "$project_root/DriverKitPrototype/check-older-macos.py" "$app/Contents/MacOS/WiredPadMac"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")"

# The app gets its own ticket, so that it opens without a network after it leaves the disk image.
ditto -c -k --keepParent "$app" "$work/app.zip"
notarize "$work/app.zip"
xcrun stapler staple "$app"

mkdir -p "$work/image" "$project_root/build"
ditto "$app" "$work/image/WiredPadMac.app"
ln -s /Applications "$work/image/Applications"
dmg="$project_root/build/WiredPad-$version.dmg"
hdiutil create -quiet -ov -volname WiredPad -fs APFS -format UDZO -srcfolder "$work/image" "$dmg"
codesign --timestamp --sign "$WIREPAD_SIGNING_IDENTITY" "$dmg"
notarize "$dmg"
xcrun stapler staple "$dmg"

spctl --assess --type execute --verbose=2 "$app"
spctl --assess --type open --context context:primary-signature --verbose=2 "$dmg"
print -r -- "$dmg"
