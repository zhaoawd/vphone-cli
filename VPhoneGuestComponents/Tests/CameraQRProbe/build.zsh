#!/bin/zsh
set -euo pipefail
out=${1:?Pass an absolute output directory}
[[ $out == /* ]]
app="$out/Payload/CameraQRProbe.app"
mkdir -p "$app"
xcrun --sdk iphoneos clang -fobjc-arc -O1 -target arm64-apple-ios26.0 -isysroot "$(xcrun --sdk iphoneos --show-sdk-path)" \
    -framework AVFoundation -framework UIKit -framework Foundation "${0:a:h}/main.m" -o "$app/CameraQRProbe"
cat > "$app/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.vphone.tests.duo-camera-qr</string>
<key>CFBundleExecutable</key><string>CameraQRProbe</string>
<key>CFBundleName</key><string>Duo QR Probe</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string><key>CFBundleShortVersionString</key><string>1.0</string>
<key>NSCameraUsageDescription</key><string>Read the synthetic QR frame in the isolated test VM.</string>
<key>UIApplicationSceneManifest</key><dict><key>UIApplicationSupportsMultipleScenes</key><false/></dict>
<key>UILaunchScreen</key><dict/>
</dict></plist>
PLIST
codesign --force --sign - "$app"
ditto -c -k --keepParent "$out/Payload" "$out/CameraQRProbe.ipa"
