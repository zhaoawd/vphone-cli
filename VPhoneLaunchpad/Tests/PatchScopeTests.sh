#!/bin/zsh
set -euo pipefail

launchpad="${0:a:h:h}"
temporary="$(/usr/bin/mktemp -d)"
trap '/bin/rm -rf "$temporary"' EXIT

# Build the detached spawn and its optional directory lock as the kit module.
/usr/bin/xcrun swiftc -swift-version 6 -strict-concurrency=complete \
    -parse-as-library -module-name VPhoneCoreKit \
    -emit-module -emit-module-path "$temporary/VPhoneCoreKit.swiftmodule" \
    -whole-module-optimization -emit-object -o "$temporary/VPhoneCoreKit.o" \
    "${launchpad:h}/VPhoneKit/VPhoneCoreKit/Process/VPhoneMachineLaunchLock.swift" \
    "${launchpad:h}/VPhoneKit/VPhoneCoreKit/Process/VPhoneDetachedProcess.swift"

/usr/bin/xcrun swiftc -swift-version 6 -strict-concurrency=complete \
    -parse-as-library -I "$temporary" "$temporary/VPhoneCoreKit.o" \
    "$launchpad/VPhoneLaunchpadShared/VPhoneLaunchpadBundleStore.swift" \
    "$launchpad/VPhoneLaunchpadShared/VPhoneLaunchpadLineReader.swift" \
    "$launchpad/VPhoneLaunchpadShared/VPhoneLaunchpadLauncherPolicy.swift" \
    "$launchpad/VPhoneLaunchpad/Command/VPhoneLaunchpadChildProcess.swift" \
    "$launchpad/VPhoneLaunchpad/Command/VPhoneLaunchpadCommandLine.swift" \
    "$launchpad/VPhoneLaunchpad/Machines/VPhoneLaunchpadMachine.swift" \
    "$launchpad/VPhoneLaunchpad/Machines/VPhoneLaunchpadMachineBinding.swift" \
    "$launchpad/VPhoneLaunchpad/Machines/VPhoneLaunchpadMachineSnapshot.swift" \
    "$launchpad/VPhoneLaunchpad/Machines/VPhoneLaunchpadPatchCatalog.swift" \
    "$launchpad/Tests/PatchScopeTests.swift" \
    -o "$temporary/patch-scope-tests"
"$temporary/patch-scope-tests" "$@"
