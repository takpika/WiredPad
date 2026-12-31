#!/bin/sh
# Archives the iPad and iPhone app for the App Store and exports build/appstore/out/WiredPad.ipa.
# It uploads nothing: only .github/workflows/release.yml does. APP_STORE leaves out what App Review refuses.
# WIREPAD_IOS_PROFILE signs with that App Store profile and the Apple Distribution certificate, for
# a Mac without an account in Xcode. WIREPAD_BUILD is the build number, if not the one in Pad/Info.plist.
set -eu
# App Store Connect refuses builds made with a beta Xcode, whatever xcode-select points at.
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
cd "$(dirname "$0")/.."
out="$PWD/build/appstore"
rm -rf "$out/WiredPad.xcarchive" "$out/out" "$out/dd"  # shots/ there stays
mkdir -p "$out"
id=jp.takpika.wiredpad.ios
if [ -n "${WIREPAD_IOS_PROFILE:-}" ]; then
    set -- CODE_SIGN_STYLE=Manual "CODE_SIGN_IDENTITY=Apple Distribution" "PROVISIONING_PROFILE_SPECIFIER=$WIREPAD_IOS_PROFILE"
    signing="<key>signingStyle</key><string>manual</string>
<key>signingCertificate</key><string>Apple Distribution</string>
<key>provisioningProfiles</key><dict><key>$id</key><string>$WIREPAD_IOS_PROFILE</string></dict>"
    update=
else
    set -- CODE_SIGN_STYLE=Automatic
    signing="<key>signingStyle</key><string>automatic</string>"
    update=-allowProvisioningUpdates
fi
if [ -n "${WIREPAD_BUILD:-}" ]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $WIREPAD_BUILD" Pad/Info.plist
fi
xcodebuild -quiet -project WiredPad.xcodeproj -scheme WiredPadPad -configuration Release \
    -destination 'generic/platform=iOS' -archivePath "$out/WiredPad.xcarchive" -derivedDataPath "$out/dd" \
    PRODUCT_BUNDLE_IDENTIFIER=$id "$@" \
    DEVELOPMENT_TEAM=7X8BLQTS87 CODE_SIGNING_ALLOWED=YES \
    'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) APP_STORE' $update archive
rm -rf "$out/dd"
for binary in "$out"/WiredPad.xcarchive/Products/Applications/*.app/*; do
    [ -f "$binary" ] || continue
    if strings -a "$binary" | /usr/bin/grep -q 'IOPS'; then
        echo "error: $binary still names IOPS functions" >&2
        exit 1
    fi
done
cat > "$out/export.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>method</key><string>app-store-connect</string>
<key>destination</key><string>export</string>
$signing
<key>teamID</key><string>7X8BLQTS87</string>
</dict></plist>
PLIST
xcodebuild -quiet -exportArchive -archivePath "$out/WiredPad.xcarchive" -exportPath "$out/out" \
    -exportOptionsPlist "$out/export.plist" $update
ls -l "$out/out"/*.ipa
