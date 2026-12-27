#!/bin/sh
# Archives the iPad and iPhone app for the App Store and exports build/appstore/out/WiredPad.ipa.
# It uploads nothing. APP_STORE leaves out what App Review refuses.
set -eu
# App Store Connect refuses builds made with a beta Xcode, whatever xcode-select points at.
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
cd "$(dirname "$0")/.."
out="$PWD/build/appstore"
rm -rf "$out/WiredPad.xcarchive" "$out/out" "$out/dd"  # shots/ there stays
mkdir -p "$out"
xcodebuild -quiet -project WiredPad.xcodeproj -scheme WiredPadPad -configuration Release \
    -destination 'generic/platform=iOS' -archivePath "$out/WiredPad.xcarchive" -derivedDataPath "$out/dd" \
    PRODUCT_BUNDLE_IDENTIFIER=jp.takpika.wiredpad.ios CODE_SIGN_STYLE=Automatic \
    DEVELOPMENT_TEAM=7X8BLQTS87 CODE_SIGNING_ALLOWED=YES \
    'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) APP_STORE' -allowProvisioningUpdates archive
rm -rf "$out/dd"
for binary in "$out"/WiredPad.xcarchive/Products/Applications/*.app/*; do
    [ -f "$binary" ] || continue
    if strings -a "$binary" | /usr/bin/grep -q 'IOPS'; then
        echo "error: $binary still names IOPS functions" >&2
        exit 1
    fi
done
cat > "$out/export.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>method</key><string>app-store-connect</string>
<key>destination</key><string>export</string>
<key>signingStyle</key><string>automatic</string>
<key>teamID</key><string>7X8BLQTS87</string>
</dict></plist>
PLIST
xcodebuild -quiet -exportArchive -archivePath "$out/WiredPad.xcarchive" -exportPath "$out/out" \
    -exportOptionsPlist "$out/export.plist" -allowProvisioningUpdates
ls -l "$out/out"/*.ipa
