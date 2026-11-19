#!/bin/zsh
set -euo pipefail
# Build a tagged test dylib from a selected local worktree, outside the shipping bundle.
(( $# == 2 )) || { print -u2 'Expected <source worktree> <new output directory>'; exit 2; }
w=${1:A}
lab=${2:A}
mkdir "$lab"
mkdir "$lab/FoldDisplay" "$lab/MISFix"
cp "$w"/VPhoneGuestComponents/FoldDisplay/* "$lab/FoldDisplay/"
cp "$w/VPhoneGuestComponents/MISFix/MISFixDetour.h" "$lab/MISFix/"
cp "${0:a:h}/F5Tag.h" "$lab/FoldDisplay/"
node --input-type=module - "$lab/FoldDisplay/FoldDisplayPanel.m" <<'JS'
import fs from 'node:fs';
const f=process.argv[2]; let s=fs.readFileSync(f,'utf8');
function replace(old,v){if(s.split(old).length!==2)throw Error(old);s=s.replace(old,v);}
replace('#include <notify.h>', '#include <notify.h>\n#import "F5Tag.h"');
replace('if (vpFoldTraceEnabled()) vpFoldTrace(@"hold_source"', 'vpTag(surface, @"initial", vpPanelHoldGeneration+1);\n        if (vpFoldTraceEnabled()) vpFoldTrace(@"hold_source"');
replace('if (innerFrame || drawn) {','if (innerFrame || drawn) {\n                vpTag(innerFrame ?: probe, innerFrame ? @"page" : @"panel", generation);');
replace('if (vpFoldTraceEnabled()) vpFoldTrace(@"hold_close_dissolve"', 'if (vpFoldTraceEnabled()) vpFoldDisplayLog([NSString stringWithFormat:@"[F5-veil] gen=%lu surface=%u inner=%d uptime=%.9f", vpPanelHoldGeneration, IOSurfaceGetID(departing), innerOwns, NSProcessInfo.processInfo.systemUptime]);\n        if (vpFoldTraceEnabled()) vpFoldTrace(@"hold_close_dissolve"');
fs.writeFileSync(f,s);
JS
out="$lab/libvphonefolddisplay.dylib"
xcrun --sdk iphoneos clang -arch arm64e -miphoneos-version-min=26.0 -Os -fobjc-arc -Wall -Wextra -Werror -Wno-unused-parameter -dynamiclib -install_name /usr/lib/libvphonefolddisplay.dylib -o "$out" "$lab"/FoldDisplay/*.{m,c}(N) -framework Foundation -framework CoreGraphics -framework IOSurface -Wl,-not_for_dyld_shared_cache
codesign --force --sign - "$out"
