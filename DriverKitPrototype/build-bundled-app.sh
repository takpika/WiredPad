#!/bin/zsh
set -euo pipefail

: "${WIREPAD_BUNDLE_PREFIX:?Set a bundle prefix you own, for example com.example.wiredpad}"
: "${WIREPAD_TEAM_ID:?Set your Apple Developer Team ID}"
# Without a profile name Xcode makes the development profile, and the App ID with its rights, by itself.
driver_profile="${WIREPAD_DRIVER_PROFILE:-}"
host_profile="${WIREPAD_HOST_PROFILE:-}"
: "${WIREPAD_SIGNING_IDENTITY:?Set your Apple Development certificate name or SHA-1}"

project_root="$(cd "$(dirname "$0")/.." && pwd)"
driver_root="$project_root/DriverKitPrototype"
derived_root="${WIREPAD_DERIVED_ROOT:-/private/tmp/WiredPadDerivedData}"
# release.sh sets Release, which signs with secure timestamps, as notarization needs.
configuration="${WIREPAD_CONFIGURATION:-Debug}"
timestamp=--timestamp=none
inject=YES
if [[ "$configuration" == Release ]]; then
  timestamp=--timestamp
  # Without this Xcode adds get-task-allow, which notarization refuses.
  inject=NO
fi
host_id="${WIREPAD_HOST_BUNDLE_ID:-$WIREPAD_BUNDLE_PREFIX.macos}"
driver_id="${WIREPAD_DRIVER_BUNDLE_ID:-$host_id.driver}"

entitlements="$derived_root/WiredPadMac.entitlements"
driver_entitlements="$derived_root/WiredPadTouchDriver.entitlements"
mkdir -p "$derived_root"
sed "s/\$(WIREPAD_DRIVER_BUNDLE_ID)/$driver_id/" "$project_root/Mac/WiredPadMac-DriverKit.entitlements" > "$entitlements"
cp "$driver_root/WiredPadTouchDriver.entitlements" "$driver_entitlements"
# Xcode adds these by itself, but the app is signed again below. Without them macOS 10.15 does not look
# into the profile and refuses to open the app.
/usr/libexec/PlistBuddy -c "Add :com.apple.application-identifier string $WIREPAD_TEAM_ID.$host_id" \
  -c "Add :com.apple.developer.team-identifier string $WIREPAD_TEAM_ID" "$entitlements"
app_identifier=
if [[ "$configuration" != Release ]]; then
  # Apple allows an app a certain driver only on request, also for development. A development driver
  # is open to every app instead, and turns away those of another team or name than this one.
  app_identifier="$WIREPAD_TEAM_ID.$host_id"
  /usr/libexec/PlistBuddy -c 'Delete :com.apple.developer.driverkit.userclient-access' "$entitlements"
  /usr/libexec/PlistBuddy -c 'Add :com.apple.developer.driverkit.allow-any-userclient-access bool true' "$driver_entitlements"
fi

# signing <profile>: how Xcode signs with it, or without one.
signing() {
  if [[ -n "$1" ]]; then
    print -rl -- CODE_SIGN_STYLE=Manual "PROVISIONING_PROFILE_SPECIFIER=$1" "CODE_SIGN_IDENTITY=$WIREPAD_SIGNING_IDENTITY"
  else
    print -rl -- -allowProvisioningUpdates CODE_SIGN_STYLE=Automatic 'CODE_SIGN_IDENTITY=Apple Development'
  fi
}

xcodegen generate --spec "$project_root/project.yml"
xcodegen generate --spec "$driver_root/project.yml"

xcodebuild -quiet \
  -project "$driver_root/WiredPadDriverPrototype.xcodeproj" \
  -scheme WiredPadTouchDriver \
  -configuration "$configuration" \
  -destination 'generic/platform=DriverKit' \
  -derivedDataPath "$derived_root/Driver" \
  PRODUCT_BUNDLE_IDENTIFIER="$driver_id" \
  WIREPAD_APP_IDENTIFIER="$app_identifier" \
  CODE_SIGN_ENTITLEMENTS="$driver_entitlements" \
  DEVELOPMENT_TEAM="$WIREPAD_TEAM_ID" \
  "${(f)$(signing "$driver_profile")}" \
  OTHER_CODE_SIGN_FLAGS="$timestamp" \
  CODE_SIGN_INJECT_BASE_ENTITLEMENTS="$inject" \
  CODE_SIGNING_ALLOWED=YES build

xcodebuild -quiet \
  -project "$project_root/WiredPad.xcodeproj" \
  -scheme WiredPadMac \
  -configuration "$configuration" \
  -destination 'generic/platform=macOS' \
  -derivedDataPath "$derived_root/Mac" \
  PRODUCT_BUNDLE_IDENTIFIER="$host_id" \
  WIREPAD_DRIVER_BUNDLE_ID="$driver_id" \
  CODE_SIGN_ENTITLEMENTS="$entitlements" \
  DEVELOPMENT_TEAM="$WIREPAD_TEAM_ID" \
  "${(f)$(signing "$host_profile")}" \
  OTHER_CODE_SIGN_FLAGS="$timestamp" \
  CODE_SIGN_INJECT_BASE_ENTITLEMENTS="$inject" \
  CODE_SIGNING_ALLOWED=YES build

app="$derived_root/Mac/Build/Products/$configuration/WiredPadMac.app"
dext="$derived_root/Driver/Build/Products/$configuration-driverkit/WiredPadTouchDriver.dext"
rm -rf "$app/Contents/Library/SystemExtensions"
mkdir -p "$app/Contents/Library/SystemExtensions"
ditto "$dext" "$app/Contents/Library/SystemExtensions/$driver_id.dext"
# Xcode writes the lowest version that it knows of into both.
/usr/libexec/PlistBuddy -c 'Set :LSMinimumSystemVersion 10.15' "$app/Contents/Info.plist"
bundled_dext="$app/Contents/Library/SystemExtensions/$driver_id.dext"
/usr/libexec/PlistBuddy -c 'Set :OSMinimumDriverKitVersion 19.0' "$bundled_dext/Info.plist"
codesign --force "$timestamp" --sign "$WIREPAD_SIGNING_IDENTITY" --preserve-metadata=identifier,entitlements,flags "$bundled_dext"
# Before macOS 12 the system has no Swift concurrency, so the app brings it along.
if [[ ! -e "$app/Contents/Frameworks/libswift_Concurrency.dylib" ]]; then
  mkdir -p "$app/Contents/Frameworks"
  cp "$(xcode-select -p)/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift-5.5/macosx/libswift_Concurrency.dylib" \
    "$app/Contents/Frameworks/"
fi
codesign --force "$timestamp" --sign "$WIREPAD_SIGNING_IDENTITY" "$app/Contents/Frameworks/libswift_Concurrency.dylib"
/usr/bin/clang -O2 -mmacosx-version-min=10.15 -arch arm64 -arch x86_64 -framework CoreGraphics -framework CoreFoundation \
  "$project_root/Mac/DisplayModeHelper.c" -o "$app/Contents/MacOS/WiredPadModeHelper"
codesign --force "$timestamp" --sign "$WIREPAD_SIGNING_IDENTITY" --options runtime \
  "$app/Contents/MacOS/WiredPadModeHelper"
# The sudo PAM module and its installer, which the app runs with administrator rights.
/usr/bin/clang -O2 -fobjc-arc -bundle -mmacosx-version-min=10.15 -arch arm64e -arch x86_64 \
  -framework Security -framework CoreFoundation -framework Foundation -framework LocalAuthentication -lpam \
  "$project_root/PAM/pam_wiredpad.m" -o "$app/Contents/Resources/pam_wiredpad.so"
codesign --force "$timestamp" --sign "$WIREPAD_SIGNING_IDENTITY" "$app/Contents/Resources/pam_wiredpad.so"
cp "$project_root/PAM/install.sh" "$app/Contents/Resources/install-sudo.sh"
# The audio driver, which the app installs when asked to.
audio="$app/Contents/Resources/WiredPadAudio.driver"
rm -rf "$audio"
mkdir -p "$audio/Contents/MacOS"
cp "$project_root/AudioDriver/Info.plist" "$audio/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $host_id.audio" "$audio/Contents/Info.plist"
/usr/bin/clang -O2 -bundle -fvisibility=hidden -mmacosx-version-min=10.15 -arch arm64 -arch x86_64 \
  -framework CoreFoundation "$project_root/AudioDriver/WiredPadAudio.c" -o "$audio/Contents/MacOS/WiredPadAudio"
codesign --force "$timestamp" --sign "$WIREPAD_SIGNING_IDENTITY" --options runtime "$audio"
codesign --force "$timestamp" --sign "$WIREPAD_SIGNING_IDENTITY" \
  --entitlements "$entitlements" \
  --options runtime "$app"
codesign --verify --strict --verbose=2 "$app"
# macOS on this Mac opens the app without them, so only this check tells.
for signed in "$app" "$bundled_dext"; do
  signed_id="$(codesign -d --entitlements - --xml "$signed" 2>/dev/null | plutil -extract 'com\.apple\.application-identifier' raw -o - - || true)"
  [[ "$signed_id" == "$WIREPAD_TEAM_ID."* ]] || { print -u2 "Signed without its identifier: $signed"; exit 1; }
done
print -r -- "$app"
