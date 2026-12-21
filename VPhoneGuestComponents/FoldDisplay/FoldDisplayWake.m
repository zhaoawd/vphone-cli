#import "FoldDisplayPrivate.h"

static IMP vpOriginalContentModeUnlock, vpOriginalBacklightRequest;
static NSString *(*vpDescribeUnlockSource)(int);
static NSString *(*vpDescribeBacklightSource)(NSInteger);
static BOOL (*vpBacklightStateIsActive)(NSInteger);
static BOOL (*vpAlwaysOnForUnlock)(void), (*vpAlwaysOnForBacklight)(void);
static NSInteger vpInactiveBacklightState;
static int (*vpExternalPower)(void);
// Unknown until the last active-to-inactive transition.
static _Atomic int vpPowerAtLock = -1;

static int vpReadExternalPower(void) {
    static CFTypeRef (*copyInfo)(void);
    static CFStringRef (*providingType)(CFTypeRef);
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *library = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY);
        if (library) {
            copyInfo = dlsym(library, "IOPSCopyPowerSourcesInfo");
            providingType = dlsym(library, "IOPSGetProvidingPowerSourceType");
        }
    });
    CFTypeRef info = copyInfo && providingType ? copyInfo() : NULL;
    if (!info) return -1;
    CFStringRef type = providingType(info);
    int external = type && CFEqual(type, CFSTR("AC Power")) ? 1 :
        type && CFEqual(type, CFSTR("Battery Power")) ? 0 : -1;
    CFRelease(info);
    return external;
}

static BOOL vpContentModeUnlock(id self, SEL selector, int source, NSDictionary *options, id completion) {
    if (vpAlwaysOnForUnlock()
        && [vpDescribeUnlockSource(source) isEqualToString:@"DisplayContentModeTransition"]
        && (!options || [options isKindOfClass:NSDictionary.class])) {
        NSMutableDictionary *preserved = options ? [options mutableCopy] : [NSMutableDictionary dictionary];
        preserved[@"SBUIUnlockOptionsTurnOnScreenFirstKey"] = @NO;
        preserved[@"SBUIUnlockOptionsNoBacklightChangesKey"] = @YES;
        preserved[@"SBUIUnlockOptionsOnlyWakeToActionsKey"] = @YES;
        preserved[@"SBUIUnlockOptionsSuppressingWakeToKey"] = @YES;
        options = preserved;
    }
    return ((BOOL (*)(id, SEL, int, id, id))vpOriginalContentModeUnlock)(self, selector, source, options, completion);
}

static void vpContentModeBacklight(id self, SEL selector, NSInteger state, NSInteger from, NSInteger source, BOOL animated, id completion) {
    // Content-mode activation also requests backlight directly, independently
    // of the unlock options. Preserve native inactive state only for that
    // request while the shared panel is still drawing its always-on screen.
    NSInteger requested = state;
    NSString *reason = vpDescribeBacklightSource(source);
    int external = -1;
    if (state == vpInactiveBacklightState && vpBacklightStateIsActive(from)) {
        vpPowerAtLock = vpExternalPower();
    } else if (vpBacklightStateIsActive(state)) {
        if (vpAlwaysOnForBacklight()) {
            if ([reason isEqualToString:@"display content mode transition"]) state = vpInactiveBacklightState;
            if ([reason isEqualToString:@"AC power change"]) {
                // A charge-only update from the synthetic battery can request
                // an AC wake. Preserve a known, unchanged connection only.
                external = vpExternalPower();
                if (external >= 0 && external == vpPowerAtLock) state = vpInactiveBacklightState;
            }
        }
        if (state == requested) vpPowerAtLock = -1;
    }
    if (vpFoldTraceEnabled()) vpFoldTrace(@"backlight_request", NULL, nil,
        @{@"source": reason ?: @"unknown", @"from": @(from), @"requested": @(requested), @"applied": @(state),
          @"external_at_lock": @((int)vpPowerAtLock), @"external_now": @(external)});
    ((void (*)(id, SEL, NSInteger, NSInteger, NSInteger, BOOL, id))vpOriginalBacklightRequest)(self, selector, state, from, source, animated, completion);
}

BOOL vpInstallAlwaysOnWakePolicyForClass(Class cls, NSString *(*describe)(int), BOOL (*alwaysOn)(void)) {
    Method method = class_getInstanceMethod(cls, sel_registerName("unlockUIFromSource:withOptions:completion:"));
    if (!method || !describe || !alwaysOn || strcmp(method_getTypeEncoding(method), "B36@0:8i16@20@?28")) return NO;
    vpDescribeUnlockSource = describe;
    vpAlwaysOnForUnlock = alwaysOn;
    vpOriginalContentModeUnlock = method_setImplementation(method, (IMP)vpContentModeUnlock);
    return YES;
}

BOOL vpInstallAlwaysOnBacklightPolicyForClass(Class cls, NSString *(*describeSource)(NSInteger), BOOL (*isActive)(NSInteger), NSInteger (*fromString)(NSString *), NSString *(*describeState)(NSInteger), BOOL (*alwaysOn)(void), int (*externalPower)(void)) {
    Method method = class_getInstanceMethod(cls, sel_registerName("_setBacklightState:fromBacklightState:source:animated:completion:"));
    if (!method || !describeSource || !isActive || !fromString || !describeState || !externalPower || !alwaysOn
        || strcmp(method_getTypeEncoding(method), "v52@0:8q16q24q32B40@?44")) return NO;
    NSInteger inactive = fromString(@"inactive");
    if (![describeState(inactive) isEqualToString:@"inactive"] || isActive(inactive)) return NO;
    vpDescribeBacklightSource = describeSource;
    vpBacklightStateIsActive = isActive;
    vpAlwaysOnForBacklight = alwaysOn;
    vpExternalPower = externalPower;
    vpInactiveBacklightState = inactive;
    vpOriginalBacklightRequest = method_setImplementation(method, (IMP)vpContentModeBacklight);
    return YES;
}

void vpInstallAlwaysOnWakePolicy(void) {
    if (!vpInstallAlwaysOnWakePolicyForClass(objc_getClass("SBLockScreenManager"), dlsym(RTLD_DEFAULT, "NSStringFromUnlockSource"), vpPanelIsAlwaysOn))
        vpFoldDisplayLog(@"always-on: content-mode unlock ABI unavailable");
    if (!vpInstallAlwaysOnBacklightPolicyForClass(objc_getClass("SBBacklightController"),
        dlsym(RTLD_DEFAULT, "SBSBacklightChangeSourceDescription"), dlsym(RTLD_DEFAULT, "SBBacklightStateIsActive"),
        dlsym(RTLD_DEFAULT, "SBBacklightStateFromString"), dlsym(RTLD_DEFAULT, "SBBacklightStateDescription"), vpPanelIsAlwaysOn, vpReadExternalPower))
        vpFoldDisplayLog(@"always-on: content-mode backlight ABI unavailable");
}
