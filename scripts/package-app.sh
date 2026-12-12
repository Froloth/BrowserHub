#!/bin/zsh
# Build an agent app from a prebuilt browserctl. By default sign locally and never submit it.
set -eu
[[ $# == 2 && -x $1 && $2 == *.app && ! -e $2 ]] || {
  print -u2 "Usage: scripts/package-app.sh BROWSERCTL NEW_PATH/BrowserHub.app"
  exit 64
}
root=${0:A:h:h}
app=${2:A}
identity=${SIGN_IDENTITY:--}
if [[ -n ${NOTARY_PROFILE:-} && $identity != 'Developer ID Application:'* ]]; then
  print -u2 "Notarization requires a Developer ID Application signing identity."
  exit 64
fi
version=$(awk -F'"' '/public static let version =/ { print $2 }' "$root/Sources/ABSystem/BuildIdentity.swift")
[[ -n $version ]] || exit 1
resources=$app/Contents/Resources
mkdir -p "$app/Contents/MacOS" "$resources/chrome-extension"
xcrun actool --compile "$resources" --platform macosx --target-device mac --minimum-deployment-target 26.0 \
  "$root/docs/menu-design/.design-env/generated/apple/Assets.xcassets"
[[ -s "$resources/Assets.car" ]] || exit 1
install -m 755 "$1" "$app/Contents/MacOS/browserctl"
install -m 755 "$root/scripts/install-extension.sh" "$resources/install-extension.command"
cp "$root"/chrome-extension/{manifest.json,background.js} "$resources/chrome-extension/"
cp "$root"/{LICENSE,THIRD_PARTY_NOTICES.md} "$resources/"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>browserctl</string>
<key>CFBundleIdentifier</key><string>dev.browserhub.BrowserHub</string>
<key>CFBundleName</key><string>BrowserHub</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>$version</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleLocalizations</key><array><string>en</string><string>ko</string></array>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>LSUIElement</key><true/>
<key>NSAppleEventsUsageDescription</key><string>BrowserHub controls the browser you select for Apple Events actions.</string>
</dict></plist>
PLIST
sign_args=(--options runtime --entitlements "$root/scripts/app.entitlements")
if [[ $identity != - ]]; then sign_args+=(--timestamp); fi
codesign --force --sign "$identity" "${sign_args[@]}" "$app"
codesign --verify --strict --deep "$app"
if [[ -n ${NOTARY_PROFILE:-} ]]; then
  staging=$(mktemp -d)
  ditto -c -k --keepParent "$app" "$staging/BrowserHub.zip"
  xcrun notarytool submit "$staging/BrowserHub.zip" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$app"
  xcrun stapler validate "$app"
  rm "$staging/BrowserHub.zip"
  rmdir "$staging"
fi
print "$app"
