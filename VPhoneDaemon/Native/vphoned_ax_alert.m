#import "vphoned_ax_alert.h"
#import <CoreGraphics/CoreGraphics.h>
#import <dlfcn.h>
#import <math.h>
#import <stdlib.h>
#import <string.h>
#import <sys/sysctl.h>

extern int proc_pidpath(int pid, void *buffer, uint32_t buffersize);

enum {
    kAlertAttrLabel = 2001,
    kAlertAttrFrame = 2003,
    kAlertAttrTraits = 2004,
    kAlertAttrValue = 2006,
    kAlertAttrActivationPoint = 2007,
    kAlertAttrChildren = 5001,
    kAlertAttrRole = 5003,
    kAlertAttrIdentifier = 5019,
    kAlertActionActivate = 2010,
    kAlertTraitButton = 1 << 0,
    kAlertTraitStaticText = 1 << 6,
    kAlertTraitNotEnabled = 1 << 8,
    kAlertMaxDepth = 16,
    kAlertMaxQueries = 512,
};

static id alertCopyAttr(VPAxFunctions f, CFTypeRef element, uint32_t attr, int *queries) {
    if (*queries >= kAlertMaxQueries || !f.copy) return nil;
    if (f.setTimeout) f.setTimeout(element, 0.25f);
    CFTypeRef value = NULL;
    (*queries)++;
    int err = f.copy(element, (CFStringRef)(uintptr_t)attr, &value);
    if (err || !value) {
        if (value) CFRelease(value);
        return nil;
    }
    return CFBridgingRelease(value);
}

static NSString *alertStringAttr(VPAxFunctions f, CFTypeRef element, uint32_t attr, int *queries) {
    id raw = alertCopyAttr(f, element, attr, queries);
    if ([raw isKindOfClass:NSString.class]) {
        NSString *s = raw;
        return s.length > 512 ? [s substringToIndex:512] : s;
    }
    return @"";
}

static BOOL alertRectAttr(VPAxFunctions f, CFTypeRef element, CGRect *out, int *queries) {
    if (!f.valueTypeID || !f.getValue) return NO;
    id raw = alertCopyAttr(f, element, kAlertAttrFrame, queries);
    if (!raw || CFGetTypeID((__bridge CFTypeRef)raw) != f.valueTypeID()) return NO;
    CGRect rect = CGRectZero;
    if (!f.getValue((__bridge CFTypeRef)raw, 3, &rect)
        || !isfinite(rect.origin.x) || !isfinite(rect.origin.y)
        || !isfinite(rect.size.width) || !isfinite(rect.size.height)) {
        return NO;
    }
    *out = rect;
    return YES;
}

static BOOL containsAnyCI(NSString *haystack, NSArray<NSString *> *needles) {
    if (!haystack.length) return NO;
    for (NSString *needle in needles) {
        if ([haystack rangeOfString:needle options:NSCaseInsensitiveSearch].location != NSNotFound) {
            return YES;
        }
    }
    return NO;
}

static BOOL isAlertContainer(NSString *role, NSString *identifier) {
    NSArray<NSString *> *markers = @[
        @"Alert", @"Dialog", @"Sheet", @"UIAlertController", @"SBAlert",
        @"SFAlert", @"Modal", @"SystemDialog"
    ];
    return containsAnyCI(role, markers) || containsAnyCI(identifier, markers);
}

static BOOL isStatusBarChrome(NSString *identifier, NSString *role, CGRect frame) {
    if (containsAnyCI(identifier, @[@"StatusBar", @"_UIStatusBar", @"ControlCenter"])) return YES;
    if (containsAnyCI(role, @[@"StatusBar"])) return YES;
    if (frame.size.width > 0 && frame.size.height > 0 && CGRectGetMaxY(frame) <= 64.0 && frame.size.height <= 64.0) {
        return YES;
    }
    return NO;
}

@interface VPAlertButtonEntry : NSObject
@property (nonatomic, copy) NSString *label;
@property (nonatomic, copy) NSString *identifier;
@property (nonatomic, assign) BOOL enabled;
@property (nonatomic, assign) CGRect frame;
@property (nonatomic, assign) CGPoint activation;
@property (nonatomic, strong) id element;
@end
@implementation VPAlertButtonEntry
@end

@interface VPAlertScan : NSObject {
@public
    int queries;
}
@property (nonatomic, assign) BOOL foundContainer;
@property (nonatomic, strong) NSMutableArray<NSString *> *texts;
@property (nonatomic, strong) NSMutableArray<VPAlertButtonEntry *> *buttons;
@property (nonatomic, strong) NSMutableSet<NSString *> *seenButtons;
@end
@implementation VPAlertScan
- (instancetype)init {
    self = [super init];
    if (self) {
        _texts = [NSMutableArray array];
        _buttons = [NSMutableArray array];
        _seenButtons = [NSMutableSet set];
    }
    return self;
}
@end

static void walkAlertTree(
    VPAxFunctions f,
    CFTypeRef node,
    int depth,
    BOOL insideAlert,
    BOOL appInForeground,
    CFMutableSetRef visited,
    VPAlertScan *scan
) {
    if (!node || depth > kAlertMaxDepth || scan->queries >= kAlertMaxQueries) return;
    if (CFSetContainsValue(visited, node)) return;
    CFSetAddValue(visited, node);

    NSString *role = alertStringAttr(f, node, kAlertAttrRole, &scan->queries);
    NSString *identifier = alertStringAttr(f, node, kAlertAttrIdentifier, &scan->queries);
    CGRect frame = CGRectZero;
    BOOL hasFrame = alertRectAttr(f, node, &frame, &scan->queries);

    if (hasFrame && isStatusBarChrome(identifier, role, frame)) return;

    BOOL containerHere = insideAlert || isAlertContainer(role, identifier);
    if (containerHere) scan.foundContainer = YES;

    BOOL collectHere = containerHere || appInForeground;
    if (collectHere) {
        NSString *label = alertStringAttr(f, node, kAlertAttrLabel, &scan->queries);
        id rawTraits = alertCopyAttr(f, node, kAlertAttrTraits, &scan->queries);
        uint64_t traits = [rawTraits respondsToSelector:@selector(unsignedLongLongValue)]
            ? [rawTraits unsignedLongLongValue] : 0;
        BOOL isButton = (traits & kAlertTraitButton) != 0 || containsAnyCI(role, @[@"Button"]);
        BOOL isStaticText = (traits & kAlertTraitStaticText) != 0 || containsAnyCI(role, @[@"StaticText"]);
        BOOL visible = !hasFrame || (frame.size.width > 0 && frame.size.height > 0);
        if (isButton && visible && (label.length > 0 || identifier.length > 0)) {
            NSString *dedupKey = [NSString stringWithFormat:@"%@|%@|%.0f|%.0f",
                                  label, identifier, frame.origin.x, frame.origin.y];
            if (![scan.seenButtons containsObject:dedupKey]) {
                [scan.seenButtons addObject:dedupKey];
                VPAlertButtonEntry *entry = [VPAlertButtonEntry new];
                entry.label = label;
                entry.identifier = identifier;
                entry.enabled = (traits & kAlertTraitNotEnabled) == 0;
                entry.frame = frame;
                entry.activation = hasFrame
                    ? CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame))
                    : CGPointZero;
                id actBox = alertCopyAttr(f, node, kAlertAttrActivationPoint, &scan->queries);
                CGPoint actPoint = CGPointZero;
                if (actBox && f.valueTypeID && f.getValue
                    && CFGetTypeID((__bridge CFTypeRef)actBox) == f.valueTypeID()
                    && f.getValue((__bridge CFTypeRef)actBox, 1, &actPoint)
                    && isfinite(actPoint.x) && isfinite(actPoint.y)) {
                    entry.activation = actPoint;
                }
                entry.element = (__bridge id)node;
                [scan.buttons addObject:entry];
            }
        } else if ((isStaticText || (containerHere && !isButton)) && label.length > 0) {
            if (![scan.texts containsObject:label]) {
                [scan.texts addObject:label];
            }
        }
    }

    id rawChildren = alertCopyAttr(f, node, kAlertAttrChildren, &scan->queries);
    if (!rawChildren || CFGetTypeID((__bridge CFTypeRef)rawChildren) != CFArrayGetTypeID()) return;
    CFArrayRef array = (__bridge CFArrayRef)rawChildren;
    CFIndex count = CFArrayGetCount(array);
    for (CFIndex i = 0; i < count && scan->queries < kAlertMaxQueries; i++) {
        CFTypeRef child = CFArrayGetValueAtIndex(array, i);
        if (!child || (f.elementTypeID && CFGetTypeID(child) != f.elementTypeID())) continue;
        walkAlertTree(f, child, depth + 1, containerHere, appInForeground, visited, scan);
    }
}

static VPAlertScan * _Nullable scanCandidateAlert(
    VPAxFunctions f,
    pid_t pid,
    NSString *bundleID,
    pid_t foregroundPID
) {
    if (pid <= 1 || !f.createApp || !f.copy) return nil;
    CFTypeRef root = f.createApp(pid);
    if (!root) return nil;
    VPAlertScan *scan = [VPAlertScan new];
    CFMutableSetRef visited = CFSetCreateMutable(kCFAllocatorDefault, 0, &kCFTypeSetCallBacks);
    BOOL appInForeground = (foregroundPID > 1 && foregroundPID != pid);
    walkAlertTree(f, root, 0, NO, appInForeground, visited, scan);
    CFRelease(visited);
    CFRelease(root);

    // Require an explicit alert container when SpringBoard itself is the foreground
    // (to avoid mistaking Home Screen icons for alert buttons). When another app is
    // foreground, an explicit alert container OR a non-status-bar overlay with both
    // text and at least one button qualifies.
    BOOL isUserNotification = [bundleID isEqualToString:@"com.apple.UserNotificationCenter"];
    BOOL hasAlert = scan.buttons.count > 0 && (
        scan.foundContainer
        || isUserNotification
        || (appInForeground && scan.texts.count > 0)
    );
    return hasAlert ? scan : nil;
}

static NSDictionary *alertReport(
    BOOL present,
    pid_t pid,
    NSString *ownerBundle,
    NSString *title,
    NSString *message,
    NSArray *buttons,
    BOOL tapped,
    NSString *tappedButton
) {
    NSMutableDictionary *report = [@{
        @"present": @(present),
        @"pid": @(pid),
        @"owner_bundle_id": ownerBundle ?: @"",
        @"title": title ?: @"",
        @"message": message ?: @"",
        @"buttons": buttons ?: @[],
        @"tapped": @(tapped),
    } mutableCopy];
    if (tappedButton) {
        report[@"tapped_button"] = tappedButton;
    }
    return report.copy;
}

static VPAlertButtonEntry * _Nullable selectAlertButton(
    NSArray<VPAlertButtonEntry *> *buttons,
    NSString *action,
    NSString * _Nullable requested
) {
    if ([action isEqualToString:@"tap"]) {
        if (!requested.length) return nil;
        for (VPAlertButtonEntry *entry in buttons) {
            if ([entry.label caseInsensitiveCompare:requested] == NSOrderedSame
                || [entry.identifier caseInsensitiveCompare:requested] == NSOrderedSame) {
                return entry;
            }
        }
        for (VPAlertButtonEntry *entry in buttons) {
            if ([entry.label rangeOfString:requested options:NSCaseInsensitiveSearch].location != NSNotFound
                || [entry.identifier rangeOfString:requested options:NSCaseInsensitiveSearch].location != NSNotFound) {
                return entry;
            }
        }
        return nil;
    }

    NSArray<NSString *> *preferred = [action isEqualToString:@"accept"]
        ? @[
            @"Allow While Using App", @"Allow Once", @"Always Allow", @"Allow",
            @"Allow Paste", @"Open", @"Trust", @"Continue", @"OK", @"Accept",
            @"使用 App 时允许", @"使用App时允许", @"仅使用一次", @"始终允许",
            @"允许粘贴", @"允许", @"打开", @"信任", @"继续", @"好", @"确定"
          ]
        : @[
            @"Don't Allow", @"Don\u2019t Allow", @"Deny", @"Cancel", @"Not Now",
            @"Don't Trust", @"Don\u2019t Trust", @"Dismiss", @"Close",
            @"不允许", @"拒绝", @"取消", @"以后", @"暂不", @"不信任", @"关闭"
          ];
    for (NSString *candidate in preferred) {
        for (VPAlertButtonEntry *entry in buttons) {
            if ([entry.label caseInsensitiveCompare:candidate] == NSOrderedSame) {
                return entry;
            }
        }
    }
    for (NSString *candidate in preferred) {
        for (VPAlertButtonEntry *entry in buttons) {
            if ([entry.label rangeOfString:candidate options:NSCaseInsensitiveSearch].location != NSNotFound) {
                return entry;
            }
        }
    }
    return nil;
}

BOOL vp_ax_has_active_alert_for_functions(
    VPAxElementFunctions functions,
    pid_t pid,
    NSString *bundleID,
    pid_t foregroundPID
) {
    return scanCandidateAlert(functions.ax, pid, bundleID, foregroundPID) != nil;
}

NSDictionary *vp_ax_system_alert_run(
    VPAxElementFunctions functions,
    const VPAxAlertCandidate *candidates,
    size_t candidateCount,
    pid_t foregroundPID,
    NSString *action,
    NSString * _Nullable button
) {
    NSString *normalized = action.length ? action : @"inspect";
    if (![@[@"inspect", @"tap", @"accept", @"dismiss"] containsObject:normalized]) {
        return @{@"error": @"invalid_request", @"message": @"action must be inspect, tap, accept, or dismiss"};
    }
    if ([normalized isEqualToString:@"tap"] && !button.length) {
        return @{@"error": @"invalid_request", @"message": @"button is required when action is tap"};
    }
    if (!functions.ax.createApp || !functions.ax.copy) {
        return @{@"error": @"unavailable", @"message": @"AX runtime unavailable"};
    }

    VPAlertScan *found = nil;
    pid_t ownerPID = 0;
    NSString *ownerBundle = @"";
    for (size_t i = 0; i < candidateCount; i++) {
        pid_t pid = candidates[i].pid;
        if (pid <= 1) continue;
        NSString *bundle = candidates[i].bundleID ? @(candidates[i].bundleID) : @"";
        VPAlertScan *scan = scanCandidateAlert(functions.ax, pid, bundle, foregroundPID);
        if (scan) {
            found = scan;
            ownerPID = pid;
            ownerBundle = bundle;
            break;
        }
    }

    if (!found) {
        if ([normalized isEqualToString:@"inspect"]) {
            return alertReport(NO, 0, @"", @"", @"", @[], NO, nil);
        }
        return @{@"error": @"not_found", @"message": @"No system alert is currently visible"};
    }

    NSString *title = found.texts.count > 0 ? found.texts[0] : @"";
    NSString *message = found.texts.count > 1
        ? [[found.texts subarrayWithRange:NSMakeRange(1, found.texts.count - 1)] componentsJoinedByString:@"\n"]
        : @"";
    NSMutableArray<NSDictionary *> *buttonDicts = [NSMutableArray arrayWithCapacity:found.buttons.count];
    for (VPAlertButtonEntry *entry in found.buttons) {
        [buttonDicts addObject:@{
            @"label": entry.label,
            @"identifier": entry.identifier,
            @"enabled": @(entry.enabled),
            @"x": @(entry.activation.x),
            @"y": @(entry.activation.y),
            @"frame": @{
                @"x": @(entry.frame.origin.x),
                @"y": @(entry.frame.origin.y),
                @"width": @(entry.frame.size.width),
                @"height": @(entry.frame.size.height),
            },
        }];
    }

    if ([normalized isEqualToString:@"inspect"]) {
        return alertReport(YES, ownerPID, ownerBundle, title, message, buttonDicts.copy, NO, nil);
    }

    VPAlertButtonEntry *target = selectAlertButton(found.buttons, normalized, button);
    if (!target) {
        NSString *msg = [normalized isEqualToString:@"tap"]
            ? [NSString stringWithFormat:@"Alert button '%@' not found", button ?: @""]
            : [NSString stringWithFormat:@"No matching %@ button found on system alert", normalized];
        return @{@"error": @"not_found", @"message": msg};
    }
    if (!functions.perform) {
        return @{@"error": @"unavailable", @"message": @"AXUIElementPerformAction unavailable"};
    }
    int err = functions.perform((__bridge CFTypeRef)target.element, (CFStringRef)(uintptr_t)kAlertActionActivate);
    if (err != 0) {
        return @{
            @"error": @"ax_failure",
            @"message": [NSString stringWithFormat:@"Failed to activate alert button '%@' (%d)", target.label, err],
        };
    }
    return alertReport(YES, ownerPID, ownerBundle, title, message, buttonDicts.copy, YES, target.label);
}

static pid_t findProcessByExecutableSuffix(const char *suffix) {
    int mib[4] = {CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0};
    size_t size = 0;
    if (sysctl(mib, 4, NULL, &size, NULL, 0) != 0 || size == 0) return 0;
    struct kinfo_proc *procs = malloc(size);
    if (!procs) return 0;
    pid_t found = 0;
    if (sysctl(mib, 4, procs, &size, NULL, 0) == 0) {
        size_t count = size / sizeof(struct kinfo_proc);
        size_t suffixLen = strlen(suffix);
        char path[4096];
        for (size_t i = 0; i < count; i++) {
            pid_t pid = procs[i].kp_proc.p_pid;
            if (pid <= 1) continue;
            int len = proc_pidpath(pid, path, sizeof(path));
            if (len >= (int)suffixLen && strcmp(path + len - suffixLen, suffix) == 0) {
                found = pid;
                break;
            }
        }
    }
    free(procs);
    return found;
}

static VPAxElementFunctions loadAlertElementFunctions(void) {
    VPAxElementFunctions f = {0};
    f.ax = vp_ax_load_functions();
    void *ax = dlopen("/System/Library/PrivateFrameworks/AXRuntime.framework/AXRuntime", RTLD_NOW);
    if (ax) {
        f.perform = dlsym(ax, "AXUIElementPerformAction");
        f.setValue = dlsym(ax, "AXUIElementSetAttributeValue");
    }
    return f;
}

NSDictionary *vp_ax_system_alert(int foregroundPID, NSString *action, NSString * _Nullable button) {
    VPAxElementFunctions f = loadAlertElementFunctions();
    pid_t sbPID = findProcessByExecutableSuffix("/SpringBoard.app/SpringBoard");
    pid_t uncPID = findProcessByExecutableSuffix("/UserNotificationCenter");
    VPAxAlertCandidate candidates[2];
    size_t count = 0;
    if (sbPID > 1) {
        candidates[count++] = (VPAxAlertCandidate){.pid = sbPID, .bundleID = "com.apple.springboard"};
    }
    if (uncPID > 1 && uncPID != sbPID) {
        candidates[count++] = (VPAxAlertCandidate){.pid = uncPID, .bundleID = "com.apple.UserNotificationCenter"};
    }
    const VPAxAlertCandidate *candidateList = candidates;
    __block NSDictionary *result = nil;
    vp_ax_with_enabled(^(BOOL enabledForInvocation) {
        (void)enabledForInvocation;
        result = vp_ax_system_alert_run(f, candidateList, count, (pid_t)foregroundPID, action, button);
    });
    return result ?: @{@"error": @"ax_failure", @"message": @"System alert inspection returned nil"};
}
