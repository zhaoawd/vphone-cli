#!/bin/zsh
# vphone-tier: build
set -euo pipefail

daemon=${0:a:h:h}
project="$daemon/VPhoneDaemon.xcodeproj"
resolved="$project/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
# The native build needs its own build database while the public target is running.
work="$PROJECT_TEMP_DIR/NativeBuild-$PLATFORM_NAME"
packages="${VPHONE_DAEMON_SOURCE_PACKAGES:-${BUILD_DIR:h:h}/SourcePackages}"
xcode=(/usr/bin/env -i HOME="$HOME" TMPDIR="${TMPDIR:-/tmp}" PATH=/usr/bin:/bin:/usr/sbin:/sbin
    ${DEVELOPER_DIR:+"DEVELOPER_DIR=$DEVELOPER_DIR"}
    ${SWIFTPM_NETRC_DATA:+"SWIFTPM_NETRC_DATA=$SWIFTPM_NETRC_DATA"}
    ${SWIFTPM_MIRROR_CONFIG:+"SWIFTPM_MIRROR_CONFIG=$SWIFTPM_MIRROR_CONFIG"}
    /usr/bin/xcodebuild -hideShellScriptEnvironment -project "$project" -scheme VPhoneDaemonExecutable
    -configuration "$CONFIGURATION" -sdk "$SDKROOT" -derivedDataPath "$work"
    -onlyUsePackageVersionsFromResolvedFile)
"${xcode[@]}" -clonedSourcePackagesDirPath "$packages" -resolvePackageDependencies
patched=$("$daemon/Dependencies/PrepareDaemonPackages.zsh" "$packages" "$resolved")

settings=("ARCHS=$ARCHS" "CODE_SIGNING_ALLOWED=$CODE_SIGNING_ALLOWED" SUPPORTS_MACCATALYST=NO
    "EFFECTIVE_PLATFORM_NAME=$EFFECTIVE_PLATFORM_NAME"
    ${IPHONEOS_DEPLOYMENT_TARGET:+"IPHONEOS_DEPLOYMENT_TARGET=$IPHONEOS_DEPLOYMENT_TARGET"}
    ${TVOS_DEPLOYMENT_TARGET:+"TVOS_DEPLOYMENT_TARGET=$TVOS_DEPLOYMENT_TARGET"})
if [[ $PLATFORM_NAME == appletvos ]]; then
    # tvOS exports the IOKit symbols but omits the SDK stub and headers.
    frameworks="$work/tvos-frameworks"
    ios_iokit="$(xcrun --sdk iphoneos --show-sdk-path)/System/Library/Frameworks/IOKit.framework/Versions/A"
    mkdir -p "$frameworks/IOKit.framework"
    ditto "$ios_iokit/Headers" "$frameworks/IOKit.framework/Headers"
    sed -E 's/, *arm64e?\.[a-z0-9]+-ios//g; s/arm64e?-ios/arm64-tvos, arm64e-tvos/' \
        "$ios_iokit/IOKit.tbd" > "$frameworks/IOKit.framework/IOKit.tbd"
    if ! grep -q 'arm64-tvos' "$frameworks/IOKit.framework/IOKit.tbd" ||
        grep -q -- '-ios[] ,]' "$frameworks/IOKit.framework/IOKit.tbd"; then
        print -u2 'Could not target the iPhoneOS SDK IOKit.tbd at tvOS'
        exit 1
    fi
    settings+=("FRAMEWORK_SEARCH_PATHS=$frameworks")
fi
"${xcode[@]}" -clonedSourcePackagesDirPath "$patched" "${settings[@]}" build

products="$work/Build/Products/$CONFIGURATION$EFFECTIVE_PLATFORM_NAME"
mkdir -p "$TARGET_BUILD_DIR"
ditto "$products/vphoned" "$TARGET_BUILD_DIR/vphoned"
if [[ -d "$products/vphoned.dSYM" ]]; then
    ditto "$products/vphoned.dSYM" "$DWARF_DSYM_FOLDER_PATH/vphoned.dSYM"
fi
if [[ -d "$products/vphoned.swiftmodule" ]]; then
    ditto "$products/vphoned.swiftmodule" "$BUILT_PRODUCTS_DIR/vphoned.swiftmodule"
fi
