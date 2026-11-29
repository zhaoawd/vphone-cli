#!/bin/zsh
set -euo pipefail
daemon=${0:a:h:h}
work=${1:?usage: run-standalone-build-tests.zsh <new evidence directory>}
mkdir "$work"
work=${work:A}
derived="$work/DerivedData"
project="$daemon/VPhoneDaemon.xcodeproj"

if ! xcodebuild -project "$project" -scheme vphoned -configuration Debug \
    -destination 'generic/platform=iOS' -derivedDataPath "$derived" build > "$work/build.log" 2>&1; then
    tail -80 "$work/build.log" >&2
    exit 1
fi
# Running the source regression alone would also pass if the public target
# accidentally linked the pristine checkout and left the patched copy unused.
xcrun nm -j "$derived/Build/Products/Debug-iphoneos/vphoned" | xcrun swift-demangle > "$work/symbols.txt"
grep -q '^IcliKit\.containerAppExtensionIDs(of:.*owner:' "$work/symbols.txt"
original="$derived/SourcePackages"
changes=$(git -C "$original/checkouts/icli" status --porcelain)
[[ -z $changes ]]
packages=$("$daemon/Dependencies/PrepareDaemonPackages.zsh" "$original" \
    "$project/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
sh "$packages/checkouts/icli/scripts/test-container-app-extensions.sh"
print "Standalone vphoned contains the patched IcliKit implementation"
