#ifndef VP_PANEL_TEST_SOURCE
#define VP_PANEL_TEST_SOURCE "../FoldDisplay/FoldDisplayPanel.m"
#endif
#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>
#include <dlfcn.h>
#include <os/lock.h>

// Arrange a probe completion immediately before the main thread acquires the hold lock.
static void (^beforePanelLock)(void);
static void fixturePanelLock(os_unfair_lock_t lock) {
    if (NSThread.isMainThread && beforePanelLock) {
        void (^action)(void) = beforePanelLock;
        beforePanelLock = nil;
        action();
    }
    os_unfair_lock_lock(lock);
}
#define os_unfair_lock_lock fixturePanelLock
static void *fixturePanelSymbol(void *handle, const char *name);
#define dlsym fixturePanelSymbol
#import VP_PANEL_TEST_SOURCE
#undef dlsym
#undef os_unfair_lock_lock
#include <assert.h>
#include <stdatomic.h>

NSString *const vpInnerDisplayName = @"Fixture inner";
const char *const vpInnerPagesNotification = "self.fixture.pages";
const char *const vpPanelDarkNotification = "fixture.dark";
static BOOL actualInner;
static id fixtureDisplay;
static unsigned offRequests;
static unsigned orientationRefreshes, nativeTransitions;
void vpFoldDisplayLog(NSString *line) { (void)line; }
BOOL vpFoldTraceEnabled(void) { return NO; }
void vpFoldTrace(NSString *event, void *surface, id layer, NSDictionary *fields) { (void)event; (void)surface; (void)layer; (void)fields; }
void vpInstallAlwaysOnWakePolicy(void) {}
void vpRefreshPanelOrientationLock(void) { orientationRefreshes++; }
static id fixtureInnerScene, fixtureCoverScene;
id vpSpringBoardWindowScene(BOOL inner) { return inner ? fixtureInnerScene ?: @"inner" : fixtureCoverScene ?: @"cover"; }
BOOL vpIsInnerDisplay(id display) { return display == fixtureDisplay; }
BOOL vpIsInnerDisplayIdentity(id identity) { return [[identity description] isEqual:vpInnerDisplayName]; }
BOOL vpSceneIsOnInnerDisplay(id scene) { return scene == vpSpringBoardWindowScene(YES); }
static id fixtureCloakView, fixtureFoldWindow, fixtureSnapshotContainer;
static id fixtureAppHandles, fixtureScreenLock;

id vpReadObjectIvar(id object, const char *name) {
    (void)object;
    if (!strcmp(name, "_containerContentsView")) return fixtureSnapshotContainer;
    if (!strcmp(name, "_window")) return fixtureFoldWindow;
    return !strcmp(name, "_cloakContentsView") ? fixtureCloakView : nil;
}
id vpReadObject(id object, const char *name) {
    (void)object;
    if (!strcmp(name, "primaryWindowScene")) return vpSpringBoardWindowScene(actualInner);
    if (!strcmp(name, "sharedApplication") || !strcmp(name, "displayContentModeCoordinator")) return @"coordinator";
    if (!strcmp(name, "sceneManager") && fixtureAppHandles) return @{@"externalForegroundApplicationSceneHandles":fixtureAppHandles};
    if (!strcmp(name, "sharedInstance") && object == objc_getClass("SBLockScreenManager")) return fixtureScreenLock;
    if (!strcmp(name, "displays")) return @[fixtureDisplay];
    if ([object isKindOfClass:NSDictionary.class]) return object[@(name)];
    if ((!strcmp(name, "windows") || !strcmp(name, "currentContext") || !strcmp(name, "rootSettings") ||
         !strcmp(name, "swapTargetWindowScene") || !strcmp(name, "backgroundColor") ||
         !strcmp(name, "window") || !strcmp(name, "contents") || !strcmp(name, "subviews") || !strcmp(name, "windowScene") ||
         !strcmp(name, "layer") || !strcmp(name, "context") || !strcmp(name, "_FBSScene") || !strcmp(name, "settings") ||
         !strcmp(name, "displayConfiguration") || !strcmp(name, "identity")) &&
        [object respondsToSelector:sel_registerName(name)]) return [object valueForKey:@(name)];
    return nil;
}
@interface FoldCloakView : NSObject
@property(nonatomic, strong) id backgroundColor;
@property(nonatomic, assign) double alpha;
@property(nonatomic, assign, getter=isHidden) BOOL hidden;
@property(nonatomic, strong) id layer;
@end
@implementation FoldCloakView
@end
@interface SBLockScreenManager : NSObject
@property(nonatomic, assign, getter=isUILocked) BOOL locked;
@end
@implementation SBLockScreenManager
@end

@interface FoldSnapshotSource : NSObject
@property(nonatomic, strong) id image;
@property(nonatomic, assign) BOOL hasProtectedContent;
@property(nonatomic, assign) NSUInteger reads;
@property(nonatomic) BOOL occludeWhileReading;
@property(nonatomic, assign, getter=isForeground) BOOL foreground;
@property(nonatomic, assign, getter=isOccluded) BOOL occluded;
- (CGImageRef)CGImage;
@end
@implementation FoldSnapshotSource
- (CGImageRef)CGImage {
    self.reads++;
    if (self.occludeWhileReading) self.occluded = YES;
    return (__bridge CGImageRef)self.image;
}
@end
@interface SBRenderServerSnapshotView : FoldCloakView
@end
@implementation SBRenderServerSnapshotView
@end
@interface SBWindowSceneAuxiliaryContentWindow : FoldCloakView
@end
@implementation SBWindowSceneAuxiliaryContentWindow
@end
@interface FoldFixtureColor : NSObject
@property(nonatomic, assign) CGColorRef CGColor;
@end
@implementation FoldFixtureColor
@end
@interface FoldFixtureScene : NSObject
@property(nonatomic, copy) NSArray *windows;
@property(nonatomic, strong) id _FBSScene;
@end
@implementation FoldFixtureScene
@end
@interface FoldFixtureTransitionContext : NSObject
@property(nonatomic) NSInteger transitionStyle;
@property(nonatomic, strong) id swapTargetWindowScene;
@end
@implementation FoldFixtureTransitionContext
@end
@interface FoldModeCoordinator : NSObject
@property(nonatomic, strong) id currentContext;
@property(nonatomic, copy) void (^handler)(id, id);
- (void)addDisplayContentModeDidChangeHandlerFromParticipant:(id)participant handler:(void (^)(id, id))handler;
@end
@implementation FoldModeCoordinator
- (void)addDisplayContentModeDidChangeHandlerFromParticipant:(id)participant handler:(void (^)(id, id))handler {
    (void)participant; self.handler=handler;
}
@end
@interface FoldPostflightCoordinator : FoldModeCoordinator
@property(nonatomic, copy) void (^postflight)(id, id);
- (void)addPostflightActionsFromParticipant:(id)participant actions:(void (^)(id, id))actions;
@end
@implementation FoldPostflightCoordinator
- (void)addPostflightActionsFromParticipant:(id)participant actions:(void (^)(id, id))actions {
    (void)participant; self.postflight=actions;
}
@end
@interface FoldSnapshotTransitionCoordinator : FoldPostflightCoordinator
@property(nonatomic, copy) void (^preflight)(id);
@property(nonatomic, copy) void (^cloakInstaller)(void);
- (void)addPreflightActionsFromParticipant:(id)participant actions:(void (^)(id))actions;
@end
@implementation FoldSnapshotTransitionCoordinator
- (void)addPreflightActionsFromParticipant:(id)participant actions:(void (^)(id))actions {
    (void)participant; self.preflight = actions;
}
@end
static void originalSnapshotHandleTransition(id self, SEL selector, id coordinator, FoldSnapshotTransitionCoordinator *transitionCoordinator) {
    (void)self; (void)selector; (void)coordinator;
    transitionCoordinator.cloakInstaller = ^{
        ((FoldCloakView *)fixtureCloakView).backgroundColor = @"black";
        ((FoldCloakView *)fixtureCloakView).alpha = 1.0;
    };
}
static BOOL originalDeferEffect(id self, SEL selector, id context) {
    (void)self; (void)selector; (void)context;
    return YES;
}

@interface SBDisplayContentModeCoordinator : NSObject
- (void)performDisplayContentModeTransitionWithCoordinator:(id)coordinator;
- (NSArray *)_observationProxies;
@end
@implementation SBDisplayContentModeCoordinator
- (void)performDisplayContentModeTransitionWithCoordinator:(id)coordinator { (void)coordinator; }
- (NSArray *)_observationProxies { return @[@"yoinking", @"springboard"]; }
@end
@interface SpringBoard : NSObject
- (void)displayContentModeCoordinator:(id)coordinator handleSwapTransitionFromPrimaryWindowScene:(id)from
                  toPrimaryWindowScene:(id)to withContinuationLockProvider:(id)lockProvider;
@end
@implementation SpringBoard
- (void)displayContentModeCoordinator:(id)coordinator handleSwapTransitionFromPrimaryWindowScene:(id)from
                  toPrimaryWindowScene:(id)to withContinuationLockProvider:(id)lockProvider {
    (void)coordinator; (void)from; (void)to; (void)lockProvider;
}
@end
@interface SBContinuousFoldController : NSObject
- (BOOL)_shouldDeferEffectUntilRevealForContext:(id)context displayContentModeCoordinator:(id)coordinator;
@end
@implementation SBContinuousFoldController
- (BOOL)_shouldDeferEffectUntilRevealForContext:(id)context displayContentModeCoordinator:(id)coordinator {
    return context == coordinator;
}
@end

static void testEffectDeferWithCoordinator(void) {
    vpInstallContentModeOwnership();
    SBContinuousFoldController *controller = [SBContinuousFoldController new];
    id context = [NSObject new];
    vpPanelOnAt = 0;
    vpScreenBlankChangedAt = 0;
    vpPrimaryAppliedState = 1;
    assert([controller _shouldDeferEffectUntilRevealForContext:context displayContentModeCoordinator:context]);
    vpPrimaryAppliedState = 0;
    assert([controller _shouldDeferEffectUntilRevealForContext:context displayContentModeCoordinator:context]);
    assert(![controller _shouldDeferEffectUntilRevealForContext:context displayContentModeCoordinator:nil]);
}

@interface FoldSettings : NSObject
@property(nonatomic, getter=isDimmingEnabled) BOOL dimmingEnabled;
@property(nonatomic, getter=isBlurEffectEnabled) BOOL blurEffectEnabled;
@property(nonatomic, getter=isConeDimEnabled) BOOL coneDimEnabled;
@property(nonatomic, getter=isCylinderDimEnabled) BOOL cylinderDimEnabled;
@end
@implementation FoldSettings
@end
static FoldSettings *fixtureSettings;
@interface SBDeviceContinuousFoldInteractionDomain : NSObject
+ (FoldSettings *)rootSettings;
@end
@implementation SBDeviceContinuousFoldInteractionDomain
+ (FoldSettings *)rootSettings { return fixtureSettings; }
@end

static void beginFold(FoldSnapshotTransitionCoordinator *coordinator, FoldFixtureTransitionContext *context) {
    coordinator.currentContext = context;
    vpFollowContentModeTransition(nil, sel_registerName("performDisplayContentModeTransitionWithCoordinator:"), coordinator);
    coordinator.preflight(context);
}

static void testInnerAuxiliaryBackground(FoldSnapshotTransitionCoordinator *coordinator) {
    FoldFixtureColor *black = [FoldFixtureColor new];
    FoldFixtureColor *dim = [FoldFixtureColor new];
    FoldFixtureColor *white = [FoldFixtureColor new];
    black.CGColor = CGColorGetConstantColor(kCGColorBlack);
    dim.CGColor = CGColorCreateGenericGray(0, 0.5);
    white.CGColor = CGColorGetConstantColor(kCGColorWhite);
    SBWindowSceneAuxiliaryContentWindow *inner = [SBWindowSceneAuxiliaryContentWindow new];
    SBWindowSceneAuxiliaryContentWindow *cover = [SBWindowSceneAuxiliaryContentWindow new];
    SBWindowSceneAuxiliaryContentWindow *partial = [SBWindowSceneAuxiliaryContentWindow new];
    SBWindowSceneAuxiliaryContentWindow *colored = [SBWindowSceneAuxiliaryContentWindow new];
    FoldCloakView *other = [FoldCloakView new];
    inner.backgroundColor = cover.backgroundColor = other.backgroundColor = black;
    partial.backgroundColor = dim;
    colored.backgroundColor = white;
    FoldFixtureScene *innerScene = [FoldFixtureScene new];
    innerScene.windows = @[inner, other, partial, colored];
    FoldFixtureScene *coverScene = [FoldFixtureScene new];
    coverScene.windows = @[cover];
    fixtureInnerScene = innerScene;
    fixtureCoverScene = coverScene;
    FoldFixtureTransitionContext *context = [FoldFixtureTransitionContext new];
    vpPanelOnAt = 0;
    vpScreenBlankChangedAt = 0;
    vpPrimaryAppliedState = 1;

    context.swapTargetWindowScene = coverScene;
    coordinator.preflight(context);
    assert(inner.backgroundColor == black && cover.backgroundColor == black);
    context.swapTargetWindowScene = innerScene;
    coordinator.preflight(context);
    assert(inner.backgroundColor == nil);
    assert(cover.backgroundColor == black && other.backgroundColor == black);
    assert(partial.backgroundColor == dim && colored.backgroundColor == white);

    // Native auxiliary-content updates can write black after preflight.
    inner.backgroundColor = black;
    fixtureCoverScene = nil;
    vpPanelHoldFollowOwner(YES);
    assert(inner.backgroundColor == nil);
    inner.backgroundColor = black;
    vpPrimaryAppliedState = 0;
    coordinator.preflight(context);
    vpPanelHoldFollowOwner(YES);
    assert(inner.backgroundColor == black);
    vpPrimaryAppliedState = 1;
    vpPanelOnAt = NSProcessInfo.processInfo.systemUptime;
    coordinator.preflight(context);
    vpPanelHoldFollowOwner(YES);
    assert(inner.backgroundColor == black);
    vpPanelOnAt = 0;
    fixtureInnerScene = nil;
    CFRelease(dim.CGColor);
}

static void testInnerPrewarmDuringAwakeOpening(FoldSnapshotTransitionCoordinator *coordinator) {
    FoldFixtureScene *innerScene = [FoldFixtureScene new];
    FoldFixtureScene *coverScene = [FoldFixtureScene new];
    fixtureInnerScene = innerScene;
    fixtureCoverScene = coverScene;
    FoldFixtureTransitionContext *context = [FoldFixtureTransitionContext new];
    actualInner = NO;
    vpInnerOwnedPanel = 0;
    vpPrimaryWantedState = vpPrimaryAppliedState = 1;
    vpInnerWantedState = vpInnerAppliedState = vpInnerShownState = 0;
    vpHandoffHeld = NO;
    vpInnerPrewarming = NO;
    vpPanelOnAt = 0;
    vpScreenBlankChangedAt = 0;

    // Closing preflight does not prewarm the inner display.
    context.swapTargetWindowScene = coverScene;
    beginFold(coordinator, context);
    assert(!vpInnerPrewarming && vpInnerAppliedState == 0 && vpInnerShownState == 0);

    // Awake opening preflight powers the virtual inner display without showing it yet.
    context = [FoldFixtureTransitionContext new];
    context.swapTargetWindowScene = innerScene;
    coordinator.currentContext = context;
    vpFollowContentModeTransition(nil, sel_registerName("performDisplayContentModeTransitionWithCoordinator:"), coordinator);
    assert(vpInnerPrewarming && vpInnerAppliedState == 1 && vpInnerShownState == 0);
    coordinator.preflight(context);
    assert(vpInnerPrewarming && vpInnerAppliedState == 1 && vpInnerShownState == 0);

    // Finishing without a swap turns prewarm and the inner display back off.
    coordinator.postflight(context, nil);
    assert(!vpInnerPrewarming && vpInnerAppliedState == 0 && vpInnerShownState == 0);
    coordinator.preflight(context);
    assert(!vpInnerPrewarming && vpInnerAppliedState == 0);

    // Consecutive transitions can keep the same hold generation and coordinator.
    context = [FoldFixtureTransitionContext new];
    context.swapTargetWindowScene = innerScene;
    beginFold(coordinator, context);
    void (^obsoletePostflight)(id, id) = coordinator.postflight;
    id obsoleteContext = context;
    unsigned long holdGeneration = vpPanelHoldGeneration;
    context = [FoldFixtureTransitionContext new];
    context.swapTargetWindowScene = innerScene;
    beginFold(coordinator, context);
    assert(vpPanelHoldGeneration == holdGeneration);
    obsoletePostflight(obsoleteContext, nil);
    assert(vpInnerPrewarming && vpInnerAppliedState == 1 && vpInnerShownState == 0);

    // Ownership swap clears prewarm, keeps the inner display lit, and marks it shown.
    actualInner = YES;
    vpApplyPanelStates(nil, nil);
    assert(!vpInnerPrewarming && vpInnerOwnedPanel == 1 && vpInnerAppliedState == 1 && vpInnerShownState == 1);
    coordinator.postflight(context, nil);

    // Panel-off or just-woken opening preflight does not prewarm.
    actualInner = NO;
    vpInnerOwnedPanel = 0;
    vpInnerWantedState = vpInnerAppliedState = vpInnerShownState = 0;
    vpPrimaryAppliedState = 0;
    vpPrimaryWantedState = 0;
    beginFold(coordinator, context);
    assert(!vpInnerPrewarming && vpInnerAppliedState == 0);
    vpPrimaryAppliedState = 1;
    vpPanelOnAt = NSProcessInfo.processInfo.systemUptime;
    vpPrimaryWantedState = 1;
    beginFold(coordinator, context);
    assert(!vpInnerPrewarming && vpInnerAppliedState == 0);
    coordinator.postflight(context, nil);
    vpPanelOnAt = 0;
    fixtureInnerScene = nil;
    fixtureCoverScene = nil;
}
@interface FoldPowerControl : NSObject {
@public unsigned int _display_id;
}
@end
@implementation FoldPowerControl
@end
static void testFoldEffectsStayScoped(FoldSnapshotTransitionCoordinator *coordinator) {
    FoldFixtureScene *innerScene = [FoldFixtureScene new];
    FoldFixtureScene *coverScene = [FoldFixtureScene new];
    fixtureInnerScene = innerScene;
    fixtureCoverScene = coverScene;
    fixtureSettings = [FoldSettings new];
    fixtureSettings.dimmingEnabled = fixtureSettings.coneDimEnabled = YES;

    FoldFixtureTransitionContext *opening = [FoldFixtureTransitionContext new];
    opening.swapTargetWindowScene = innerScene;
    beginFold(coordinator, opening);
    assert(!fixtureSettings.dimmingEnabled && !fixtureSettings.coneDimEnabled);
    assert(!fixtureSettings.blurEffectEnabled && !fixtureSettings.cylinderDimEnabled);
    void (^openingPostflight)(id, id) = coordinator.postflight;

    // A closing that supersedes the opening uses the original configuration.
    FoldFixtureTransitionContext *closing = [FoldFixtureTransitionContext new];
    closing.swapTargetWindowScene = coverScene;
    beginFold(coordinator, closing);
    assert(fixtureSettings.dimmingEnabled && fixtureSettings.coneDimEnabled);
    assert(!fixtureSettings.blurEffectEnabled && !fixtureSettings.cylinderDimEnabled);

    FoldFixtureTransitionContext *nextOpening = [FoldFixtureTransitionContext new];
    nextOpening.swapTargetWindowScene = innerScene;
    beginFold(coordinator, nextOpening);
    openingPostflight(opening, nil);
    assert(!fixtureSettings.dimmingEnabled && !fixtureSettings.coneDimEnabled);
    coordinator.postflight(nextOpening, nil);
    assert(fixtureSettings.dimmingEnabled && fixtureSettings.coneDimEnabled);
    assert(!fixtureSettings.blurEffectEnabled && !fixtureSettings.cylinderDimEnabled);

    vpPrimaryWantedState = vpPrimaryAppliedState = 0;
    beginFold(coordinator, opening);
    assert(fixtureSettings.dimmingEnabled && fixtureSettings.coneDimEnabled);
    assert(!fixtureSettings.blurEffectEnabled && !fixtureSettings.cylinderDimEnabled);
    coordinator.postflight(opening, nil);
    vpPrimaryWantedState = vpPrimaryAppliedState = 1;
    vpPanelOnAt = 0;
    fixtureSettings = nil;
    fixtureInnerScene = nil;
    fixtureCoverScene = nil;
}
static unsigned nativeCompletions;
static void perform(id receiver, SEL selector, FoldModeCoordinator *coordinator) {
    (void)receiver; (void)selector;
    nativeTransitions++;
    if ([coordinator isKindOfClass:FoldSnapshotTransitionCoordinator.class]) {
        vpSnapshotHandleTransition(coordinator, sel_registerName("displayContentModeCoordinator:handleDisplayContentModeTransition:"), nil, coordinator);
    }
    assert(orientationRefreshes == nativeTransitions);
    actualInner=NO;
    if (coordinator.handler) { nativeCompletions++; coordinator.handler(nil,nil); }
}
static void apply(id control, SEL selector, long long state, id completion) {
    (void)selector;
    if (control == vpPrimaryStateControl && !state) offRequests++;
    if (completion) ((void (^)(void))completion)();
}
static void unusedRender(mach_port_t port, CFStringRef name, void *surface, int32_t x, int32_t y) {}

static void testWatchRetirementDuringRestart(void) {
    vpPanelHold = [NSObject new];
    vpPanelHoldProbeQueue = dispatch_queue_create("fixture.panel-probe", DISPATCH_QUEUE_SERIAL);
    dispatch_source_t retiring = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, vpPanelHoldProbeQueue);
    vpPanelHoldWatch = retiring;
    dispatch_resume(retiring);
    for (int i = 0; i < 3; i++) vpPanelHoldProbes[i] = (__bridge_retained void *)[NSObject new];
    vpPanelHoldVeilSurface = (__bridge_retained void *)[NSObject new];
    vpRenderDisplay = unusedRender;

    beforePanelLock = ^{
        dispatch_sync(vpPanelHoldProbeQueue, ^{
            os_unfair_lock_lock(&vpPanelHoldLock);
            dispatch_source_cancel(retiring);
            vpPanelHoldWatch = nil;
            os_unfair_lock_unlock(&vpPanelHoldLock);
        });
    };
    vpWatchNativePanelContent();
    assert(!beforePanelLock);
    os_unfair_lock_lock(&vpPanelHoldLock);
    dispatch_source_t replacement = vpPanelHoldWatch;
    os_unfair_lock_unlock(&vpPanelHoldLock);
    assert(replacement && replacement != retiring);
    vpWatchNativePanelContent();
    os_unfair_lock_lock(&vpPanelHoldLock);
    assert(vpPanelHoldWatch == replacement && !dispatch_source_testcancel(replacement));
    os_unfair_lock_unlock(&vpPanelHoldLock);
    vpReleasePanelHold(@"end fixture");
    dispatch_sync(vpPanelHoldProbeQueue, ^{});
    vpRenderDisplay = NULL;
}

@interface FoldPageDisplay : NSObject
- (NSString *)name;
- (CGRect)bounds;
@end
@implementation FoldPageDisplay
- (NSString *)name { return vpInnerDisplayName; }
- (CGRect)bounds { return CGRectMake(0, 0, 32, 48); }
@end

static _Atomic unsigned renderedPages;
static _Atomic unsigned renderedSnapshots;
static _Atomic unsigned renderedNativePanel;
static _Atomic uint8_t pageValue;
static _Atomic uint8_t panelValue;
static void fillFixtureSurface(IOSurfaceRef page, uint8_t value) {
    assert(IOSurfaceLock(page, 0, NULL) == 0);
    uint8_t *pixels = IOSurfaceGetBaseAddress(page);
    for (size_t y = 0; y < IOSurfaceGetHeight(page); y++) {
        uint8_t *row = pixels + y * IOSurfaceGetBytesPerRow(page);
        for (size_t x = 0; x < IOSurfaceGetWidth(page); x++) {
            memset(row + 4 * x, value, 3);
            row[4 * x + 3] = 255;
        }
    }
    assert(IOSurfaceUnlock(page, 0, NULL) == 0);
}

static unsigned mainThreadPageReads;
static BOOL renderFixturePage(mach_port_t port, CFStringRef name, uint32_t count,
                              const uint32_t *clients, void *surface, int32_t x, int32_t y) {
    assert(CFEqual(name, (__bridge CFStringRef)vpInnerDisplayName) && count == 1 && (clients[0] == 73 || clients[0] == 74));
    if (NSThread.isMainThread && clients[0] == 73) mainThreadPageReads++;
    fillFixtureSurface(surface, clients[0] == 74 ? atomic_load(&panelValue) : atomic_load(&pageValue));
    if (clients[0] == 73) atomic_fetch_add(&renderedPages, 1);
    else atomic_fetch_add(&renderedNativePanel, 1);
    return YES;
}

static bool snapshotFixturePanel(mach_port_t port, NSDictionary *options) {
    (void)port;
    assert([options[@"mode"] isEqual:@"exclude"] && [options[@"display"] isEqual:vpInnerDisplayName]);
    NSArray *excluded = options[@"contexts"];
    assert(excluded.count == 2 && [excluded containsObject:@{@"id": @42}] && [excluded containsObject:@{@"id": @50}]);
    fillFixtureSurface((__bridge IOSurfaceRef)options[@"surface"], 180);
    atomic_fetch_add(&renderedSnapshots, 1);
    return true;
}

static NSString *fixtureStyleName(NSInteger style) {
    return style == 1 ? @".continuousSnapshot" : @".continuousLive";
}

static void *fixturePanelSymbol(void *handle, const char *name) {
    if (!strcmp(name, "SBFStringForDisplayContentModeTransitionStyle")) return (void *)fixtureStyleName;
    static const struct { const char *name; CFStringRef key; } keys[] = {
        {"kCASnapshotMode", CFSTR("mode")}, {"kCASnapshotModeExcludeContextList", CFSTR("exclude")},
        {"kCASnapshotDisplayName", CFSTR("display")}, {"kCASnapshotDestination", CFSTR("surface")},
        {"kCASnapshotContextList", CFSTR("contexts")}, {"kCASnapshotContextId", CFSTR("id")},
    };
    if (!strcmp(name, "CARenderServerSnapshot")) return (void *)snapshotFixturePanel;
    for (size_t i = 0; i < sizeof(keys)/sizeof(keys[0]); i++)
        if (!strcmp(name, keys[i].name)) return (void *)&keys[i].key;
    return dlsym(handle, name);
}

@interface FoldFixtureCAContext : NSObject
@property(nonatomic) uint32_t contextId;
@end
@implementation FoldFixtureCAContext
@end

static void testOpeningCoverHoldOmitsEffectWindow(void) {
    FoldFixtureTransitionContext *transition = [FoldFixtureTransitionContext new];
    transition.swapTargetWindowScene = vpSpringBoardWindowScene(YES);
    vpFoldTransitionContext = transition;
    vpInnerOwnedPanel = 0;
    vpPanelOnAt = vpScreenBlankChangedAt = 0;
    vpPrimaryAppliedState = 1;
    FoldFixtureCAContext *effect = [FoldFixtureCAContext new];
    effect.contextId = 50;
    fixtureFoldWindow = @{@"windowScene": vpSpringBoardWindowScene(NO), @"layer": @{@"context": effect}};
    id hold = [objc_getClass("CALayer") new];
    vpPanelHold = hold;
    vpPanelHoldAwaitingChange = YES;
    vpPanelHoldUsesNativeLifecycle = YES;
    vpPanelHoldSwapped = NO;
    vpPanelHoldDisplayName = vpInnerDisplayName;
    uint32_t panelClient = 74;
    vpPanelHoldClients = [NSData dataWithBytes:&panelClient length:sizeof(panelClient)];
    for (int i = 0; i < 3; i++) vpPanelHoldProbes[i] = vpCreatePanelSurface(CGSizeMake(24, 36));
    vpPanelHoldVeilSurface = vpCreatePanelSurface(CGSizeMake(24, 36));
    assert(vpPanelHoldProbes[0] && vpPanelHoldProbes[1] && vpPanelHoldProbes[2] && vpPanelHoldVeilSurface);
    vpRenderDisplay = unusedRender;
    vpRenderDisplayClients = renderFixturePage;
    atomic_store(&panelValue, 35);
    vpWatchNativePanelContent();
    FoldFixtureCAContext *holdContext = [FoldFixtureCAContext new];
    holdContext.contextId = 42;
    vpPanelHoldContext = holdContext;
    SBContinuousFoldController *controller = [SBContinuousFoldController new];
    [controller _shouldDeferEffectUntilRevealForContext:[NSObject new] displayContentModeCoordinator:nil];
    assert(!vpOpeningCoverSnapshotOptions);
    [controller _shouldDeferEffectUntilRevealForContext:transition displayContentModeCoordinator:nil];
    for (int attempt = 0; attempt < 50 && atomic_load(&renderedSnapshots) < 2; attempt++) usleep(10000);
    assert(atomic_load(&renderedSnapshots) >= 2);
    dispatch_sync(vpPanelHoldProbeQueue, ^{});
    IOSurfaceRef panel = (__bridge IOSurfaceRef)[hold valueForKey:@"contents"];
    assert(panel && IOSurfaceLock(panel, kIOSurfaceLockReadOnly, NULL) == 0);
    assert(*(const uint8_t *)IOSurfaceGetBaseAddress(panel) == 180);
    assert(IOSurfaceUnlock(panel, kIOSurfaceLockReadOnly, NULL) == 0);

    // Check the probe queue after ownership changed and before the new hold layer attaches.
    beforePanelLock = ^{
        beforePanelLock = ^{
            unsigned native = atomic_load(&renderedNativePanel);
            unsigned snapshots = atomic_load(&renderedSnapshots);
            usleep(80000);
            dispatch_sync(vpPanelHoldProbeQueue, ^{});
            assert(atomic_load(&renderedNativePanel) == native);
            assert(atomic_load(&renderedSnapshots) == snapshots);
        };
    };
    vpPanelHoldFollowOwner(YES);
    assert(!beforePanelLock);
    assert(!vpOpeningCoverSnapshotOptions);
    vpResetFoldTransition();
    vpPanelHoldContext = nil;
    vpReleasePanelHold(@"end cover effect exclusion fixture");
    dispatch_sync(vpPanelHoldProbeQueue, ^{});
    vpRenderDisplay = NULL;
    vpRenderDisplayClients = NULL;
    fixtureFoldWindow = nil;
}

static void waitForPageProbes(uint8_t value) {
    atomic_store(&pageValue, value);
    unsigned start = atomic_load(&renderedPages);
    for (int attempt = 0; attempt < 100 && atomic_load(&renderedPages) - start < 2; attempt++) usleep(10000);
    assert(atomic_load(&renderedPages) - start >= 2);
    dispatch_sync(vpPanelHoldProbeQueue, ^{});
}

// The live context can publish opaque black between swap and postflight.
static void testOpeningPagesDuringDissolve(void) {
    fixtureDisplay = [FoldPageDisplay new];
    int token = 0;
    assert(notify_register_check(vpInnerPagesNotification, &token) == NOTIFY_STATUS_OK);
    assert(notify_set_state(token, 73) == NOTIFY_STATUS_OK);
    id hold = [objc_getClass("CALayer") new];
    ((void (*)(id, SEL, CGRect))objc_msgSend)(hold, sel_registerName("setBounds:"), CGRectMake(0, 0, 24, 36));
    vpPanelHold = hold;
    vpPanelHoldAwaitingChange = vpPanelHoldSwapped = YES;
    vpPanelHoldContext = nil;
    vpPanelHoldDisplayName = vpInnerDisplayName;
    uint32_t panelClient = 74;
    vpPanelHoldClients = [NSData dataWithBytes:&panelClient length:sizeof(panelClient)];
    vpAttachInnerHoldHost(hold);
    assert(vpPanelHoldInnerHost);
    for (int i = 0; i < 3; i++) vpPanelHoldProbes[i] = vpCreatePanelSurface(CGSizeMake(24, 36));
    vpPanelHoldVeilSurface = vpCreatePanelSurface(CGSizeMake(24, 36));
    assert(vpPanelHoldProbes[0] && vpPanelHoldProbes[1] && vpPanelHoldProbes[2] && vpPanelHoldVeilSurface);
    vpRenderDisplay = unusedRender;
    vpRenderDisplayClients = renderFixturePage;
    vpWatchNativePanelContent();
    waitForPageProbes(0);
    assert(![vpPanelHoldInnerHost valueForKey:@"contents"]);
    waitForPageProbes(160);
    waitForPageProbes(0);
    id lastVisible = [vpPanelHoldInnerHost valueForKey:@"contents"];
    assert(lastVisible && vpSurfaceHasContent((__bridge void *)lastVisible));
    waitForPageProbes(0);
    assert([vpPanelHoldInnerHost valueForKey:@"contents"] == lastVisible);
    atomic_store(&panelValue, 220);
    waitForPageProbes(0);
    IOSurfaceRef panel = (__bridge IOSurfaceRef)[hold valueForKey:@"contents"];
    assert(panel && IOSurfaceLock(panel, kIOSurfaceLockReadOnly, NULL) == 0);
    assert(*(const uint8_t *)IOSurfaceGetBaseAddress(panel) == 220);
    assert(IOSurfaceUnlock(panel, kIOSurfaceLockReadOnly, NULL) == 0);
    assert(![vpPanelHoldInnerHost valueForKey:@"contents"]);
    waitForPageProbes(160);
    assert([vpPanelHoldInnerHost valueForKey:@"contents"]);
    vpReleasePanelHold(@"end opening page fixture");
    dispatch_sync(vpPanelHoldProbeQueue, ^{});
    notify_cancel(token);
    vpRenderDisplay = NULL;
    vpRenderDisplayClients = NULL;
}

static void testClosingWithEmptyNativeComposition(void) {
    id hold = [objc_getClass("CALayer") new];
    vpPanelHold = hold;
    vpPanelHoldDisplayName = vpInnerDisplayName;
    vpInnerOwnedPanel = 1;
    vpPanelHoldAwaitingChange = YES;
    vpPanelHoldSwapped = NO;
    uint32_t client = 73;
    vpPanelHoldClients = [NSData dataWithBytes:&client length:sizeof(client)];
    for (int i = 0; i < 3; i++) vpPanelHoldProbes[i] = vpCreatePanelSurface(CGSizeMake(24, 36));
    vpPanelHoldVeilSurface = vpCreatePanelSurface(CGSizeMake(24, 36));
    vpRenderDisplay = unusedRender;
    vpRenderDisplayClients = renderFixturePage;
    vpWatchNativePanelContent();
    waitForPageProbes(180);
    waitForPageProbes(0);
    id outgoing = [hold valueForKey:@"contents"];
    assert(outgoing && vpSurfaceHasContent((__bridge void *)outgoing));
    waitForPageProbes(0);
    assert([hold valueForKey:@"contents"] == outgoing);
    waitForPageProbes(130);
    IOSurfaceRef updated = (__bridge IOSurfaceRef)[hold valueForKey:@"contents"];
    assert(updated && IOSurfaceLock(updated, kIOSurfaceLockReadOnly, NULL) == 0);
    assert(*(const uint8_t *)IOSurfaceGetBaseAddress(updated) == 130);
    assert(IOSurfaceUnlock(updated, kIOSurfaceLockReadOnly, NULL) == 0);
    vpReleasePanelHold(@"end closing fixture");
    dispatch_sync(vpPanelHoldProbeQueue, ^{});
    vpRenderDisplay = NULL;
    vpRenderDisplayClients = NULL;
}

// The outgoing panel can advance after the initial hold capture and before ownership changes.
static void testOpeningVeilUsesLastSubmittedPanelFrame(void) {
    fixtureDisplay = [FoldPageDisplay new];
    int token;
    assert(notify_register_check(vpInnerPagesNotification, &token) == NOTIFY_STATUS_OK);
    assert(notify_set_state(token, 73) == NOTIFY_STATUS_OK);
    id hold = [objc_getClass("CALayer") new];
    ((void (*)(id, SEL, CGRect))objc_msgSend)(hold, sel_registerName("setBounds:"), CGRectMake(0, 0, 24, 36));
    vpPanelHold = hold;
    vpPanelHoldAwaitingChange = YES;
    vpPrimaryAppliedState = 1;
    vpPanelHoldSurface = vpCreatePanelSurface(CGSizeMake(24, 36));
    vpPanelHoldVeilSurface = vpCreatePanelSurface(CGSizeMake(24, 36));
    vpPanelHoldProbes[1] = vpCreatePanelSurface(CGSizeMake(24, 36));
    id initial = (__bridge id)vpPanelHoldSurface;
    id latest = (__bridge id)vpPanelHoldProbes[1];
    void *spare = vpPanelHoldVeilSurface;
    assert(initial && latest && spare);
    vpPanelHoldProbeShown = -1;
    vpCrossfadePanelHoldSwap(YES);
    assert([[[hold valueForKey:@"sublayers"] lastObject] valueForKey:@"contents"] == initial);
    vpPanelHoldProbeShown = 1;
    [hold setValue:latest forKey:@"contents"];
    vpCrossfadePanelHoldSwap(YES);
    id veil = [[hold valueForKey:@"sublayers"] lastObject];
    assert([veil valueForKey:@"contents"] == latest);
    assert(vpPanelHoldProbes[1] == spare && vpPanelHoldVeilSurface == (__bridge void *)latest);
    // When a prewarmed inner page is already visible at swap, populate the inner host
    // immediately and start the dissolve from 0.75 so the panel advances at swap.
    atomic_store(&pageValue, 180);
    vpRenderDisplayClients = renderFixturePage;
    vpCrossfadePanelHoldSwap(YES);
    assert([vpPanelHoldInnerHost valueForKey:@"contents"] != nil);
    id fastVeil = [[hold valueForKey:@"sublayers"] lastObject];
    id fastDissolve = ((id (*)(id, SEL, id))objc_msgSend)(fastVeil, sel_registerName("animationForKey:"), @"vpCloseDissolve");
    assert(fastDissolve && [[fastDissolve valueForKey:@"fromValue"] isEqual:@0.75]);
    assert(fabs([[fastDissolve valueForKey:@"duration"] doubleValue] - 0.45) < 1e-6);
    // Native ownership changes must not wait for a render-server page read.
    vpInnerPrewarming = YES;
    vpInnerOwnedPanel = 0;
    if (!vpInnerPanelQueue) vpInnerPanelQueue = dispatch_queue_create("fixture.inner-panel", DISPATCH_QUEUE_SERIAL);
    dispatch_semaphore_t resumeCover = dispatch_semaphore_create(0);
    dispatch_async(vpPanelHoldProbeQueue, ^{
        dispatch_semaphore_wait(resumeCover, DISPATCH_TIME_FOREVER);
    });
    atomic_store(&pageValue, 0);
    vpPrepareOpeningPage();
    dispatch_sync(vpInnerPanelQueue, ^{});
    atomic_store(&pageValue, 180);
    for (int i = 0; i < 100 && !vpPreparedOpeningPage; i++)
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
    BOOL readyWhileCoverBusy = vpPreparedOpeningPage != nil;
    dispatch_semaphore_signal(resumeCover);
    assert(readyWhileCoverBusy);
    id prepared = vpPreparedOpeningPage;
    unsigned reads = mainThreadPageReads;
    vpCrossfadePanelHoldSwap(YES);
    assert(mainThreadPageReads == reads);
    assert([vpPanelHoldInnerHost valueForKey:@"contents"] == prepared);
    dispatch_sync(vpPanelHoldProbeQueue, ^{});
    vpSetInnerPrewarm(NO);
    vpResetFoldTransition();
    vpRenderDisplayClients = NULL;
    vpReleasePanelHold(@"end opening veil fixture");
    notify_cancel(token);
}

// _displayContentModeChangedWithContext: updates primaryWindowScene and then
// enumerates _observationProxies in NSMapTable hash order. Follow ownership
// before any observer runs so a departing scene's auxiliary window cannot black
// out the scanout ahead of SpringBoard's own swap callback.
static void testSwapFollowsOwnershipBeforeObserverLoop(void) {
    SBDisplayContentModeCoordinator *coordinator = [SBDisplayContentModeCoordinator new];
    SpringBoard *springBoard = [SpringBoard new];
    FoldFixtureScene *innerScene = [FoldFixtureScene new];
    FoldFixtureScene *coverScene = [FoldFixtureScene new];
    SBWindowSceneAuxiliaryContentWindow *innerAux = [SBWindowSceneAuxiliaryContentWindow new];
    SBWindowSceneAuxiliaryContentWindow *coverAux = [SBWindowSceneAuxiliaryContentWindow new];
    FoldFixtureColor *black = [FoldFixtureColor new];
    black.CGColor = CGColorGetConstantColor(kCGColorBlack);
    innerAux.backgroundColor = black;
    coverAux.backgroundColor = black;
    coverAux.hidden = NO;
    innerScene.windows = @[innerAux];
    coverScene.windows = @[coverAux];
    fixtureInnerScene = innerScene;
    fixtureCoverScene = coverScene;

    Class layerClass = objc_getClass("CALayer");
    id mainRoot = [layerClass new];
    id innerRoot = [layerClass new];
    ((void (*)(id, SEL, id))objc_msgSend)(mainRoot, sel_registerName("addSublayer:"), innerRoot);
    id hold = [layerClass new];
    ((void (*)(id, SEL, CGRect))objc_msgSend)(hold, sel_registerName("setBounds:"), CGRectMake(0, 0, 24, 36));
    if (!vpInnerPanelQueue) vpInnerPanelQueue = dispatch_queue_create("fixture.inner-panel", DISPATCH_QUEUE_SERIAL);

    vpPanelOnAt = vpScreenBlankChangedAt = 0;
    vpPrimaryWantedState = 0;
    vpPrimaryAppliedState = 1;
    vpInnerWantedState = vpInnerAppliedState = vpInnerShownState = 1;
    vpInnerOwnedPanel = 1;
    vpHandoffHeld = NO;
    actualInner = YES;
    vpInnerPanelRoot = innerRoot;
    vpPanelHold = hold;
    vpPanelHoldAwaitingChange = YES;
    vpPanelHoldUsesNativeLifecycle = YES;
    vpPanelHoldSwapped = NO;
    vpPanelHoldSurface = vpCreatePanelSurface(CGSizeMake(24, 36));
    vpPanelHoldVeilSurface = vpCreatePanelSurface(CGSizeMake(24, 36));
    vpPanelHoldProbeShown = -1;
    for (int i = 0; i < 3; i++) vpPanelHoldProbes[i] = vpCreatePanelSurface(CGSizeMake(24, 36));
    vpRenderDisplay = unusedRender;

    // Transition start enumerates proxies before ownership swaps: no swap yet.
    assert([[coordinator _observationProxies] count] == 2);
    assert(vpInnerOwnedPanel == 1 && vpInnerShownState == 1 && vpInnerPanelRoot == innerRoot && !vpPanelHoldSwapped);
    assert(!coverAux.hidden && [[mainRoot valueForKey:@"sublayers"] count] == 1);

    // Awake close: primaryWindowScene flips to cover right before _observationProxies.
    actualInner = NO;
    assert([[coordinator _observationProxies] count] == 2);
    assert(vpInnerOwnedPanel == 0 && vpInnerAppliedState == 0 && vpInnerShownState == 0);
    assert(!vpInnerPanelRoot && [[mainRoot valueForKey:@"sublayers"] count] == 0);
    assert(vpPanelHoldSwapped && coverAux.hidden && vpHandoffHeld && vpPrimaryAppliedState == 1);
    assert([[hold valueForKey:@"sublayers"] count] == 1);
    unsigned long epochAfterEarlySwap = vpPanelHoldTargetEpoch;
    [springBoard displayContentModeCoordinator:coordinator
        handleSwapTransitionFromPrimaryWindowScene:innerScene
                              toPrimaryWindowScene:coverScene
                      withContinuationLockProvider:nil];
    assert(vpPanelHoldTargetEpoch == epochAfterEarlySwap);

    // Awake open: primaryWindowScene flips to inner right before _observationProxies.
    vpReleasePanelHold(@"end early close fixture");
    vpReleaseHandoff(@"end early close fixture");
    hold = [layerClass new];
    ((void (*)(id, SEL, CGRect))objc_msgSend)(hold, sel_registerName("setBounds:"), CGRectMake(0, 0, 24, 36));
    vpPanelHold = hold;
    vpPanelHoldAwaitingChange = YES;
    vpPanelHoldUsesNativeLifecycle = YES;
    vpPanelHoldSwapped = NO;
    vpPanelHoldSurface = vpCreatePanelSurface(CGSizeMake(24, 36));
    vpPanelHoldVeilSurface = vpCreatePanelSurface(CGSizeMake(24, 36));
    vpPanelHoldProbeShown = -1;
    for (int i = 0; i < 3; i++) vpPanelHoldProbes[i] = vpCreatePanelSurface(CGSizeMake(24, 36));
    vpOpeningCoverSnapshotOptions = @{@"mode": @"exclude"};
    innerAux.backgroundColor = black;
    vpPrimaryWantedState = 1;
    vpInnerWantedState = 0;
    actualInner = YES;
    assert([[coordinator _observationProxies] count] == 2);
    assert(vpInnerOwnedPanel == 1 && innerAux.backgroundColor == nil && !vpOpeningCoverSnapshotOptions && vpPanelHoldSwapped);
    epochAfterEarlySwap = vpPanelHoldTargetEpoch;
    [springBoard displayContentModeCoordinator:coordinator
        handleSwapTransitionFromPrimaryWindowScene:coverScene
                              toPrimaryWindowScene:innerScene
                      withContinuationLockProvider:nil];
    assert(vpPanelHoldTargetEpoch == epochAfterEarlySwap);

    // Panel-off close: ownership updates without awake hold or cover-aux hiding.
    vpReleasePanelHold(@"end early open fixture");
    vpReleaseHandoff(@"end early open fixture");
    vpPrimaryAppliedState = 0;
    vpPrimaryWantedState = 0;
    vpInnerWantedState = vpInnerAppliedState = vpInnerShownState = 0;
    coverAux.hidden = NO;
    actualInner = NO;
    assert([[coordinator _observationProxies] count] == 2);
    assert(vpInnerOwnedPanel == 0 && !vpPanelHold && !coverAux.hidden);

    vpPrimaryAppliedState = 1;
    vpPrimaryWantedState = 1;
    vpRenderDisplay = NULL;
    fixtureInnerScene = nil;
    fixtureCoverScene = nil;
    dispatch_sync(vpInnerPanelQueue, ^{});
}

static id fixtureCanvas(size_t width, size_t height, CGRect litRect) {
    CGColorSpaceRef gray = CGColorSpaceCreateDeviceGray();
    CGContextRef bitmap = CGBitmapContextCreate(NULL, width, height, 8, width, gray, (CGBitmapInfo)kCGImageAlphaNone);
    CGColorSpaceRelease(gray);
    CGContextSetGrayFillColor(bitmap, 1, 1);
    // Express the fixture's rectangle in image coordinates, from the top left.
    litRect.origin.y = height - CGRectGetMaxY(litRect);
    CGContextFillRect(bitmap, litRect);
    id image = CFBridgingRelease(CGBitmapContextCreateImage(bitmap));
    CGContextRelease(bitmap);
    return image;
}

static void testSceneLayoutDuringExpansion(void) {
    id outgoing = fixtureCanvas(96, 144, CGRectMake(0, 0, 96, 144));
    id padded = fixtureCanvas(144, 216, CGRectMake(0, 0, 96, 144));
    id dark = fixtureCanvas(144, 216, CGRectZero);
    id arriving = fixtureCanvas(144, 216, CGRectMake(0, 0, 144, 216));
    vpUseArrivingSceneLayout = NO;
    vpDepartingSceneImage = nil;
    assert(vpImageForCurrentMode(outgoing) == outgoing);
    id refreshed = vpImageForCurrentMode(padded);
    assert(refreshed != outgoing && CGImageGetWidth((__bridge CGImageRef)refreshed) == 96);
    assert(CGImageGetHeight((__bridge CGImageRef)refreshed) == 144);
    assert(vpImageForCurrentMode(dark) == refreshed);
    assert(vpImageForCurrentMode(arriving) == arriving);
    assert(vpImageForCurrentMode(dark) == dark);
    vpUseArrivingSceneLayout = NO;
    vpDepartingSceneImage = nil;
}

static void testForegroundSceneSnapshot(FoldSnapshotTransitionCoordinator *snapshotCoordinator, FoldCloakView *cloakView) {
    // The two native views must show the moving app on each eligible update.
    FoldSnapshotSource *source = [FoldSnapshotSource new];
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGContextRef bitmap = CGBitmapContextCreate(NULL, 8, 8, 8, 32, colorSpace, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    source.image = CFBridgingRelease(CGBitmapContextCreateImage(bitmap));
    CGContextRelease(bitmap);
    CGColorSpaceRelease(colorSpace);
    assert(source.image);
    CGImageRef smaller = CGImageCreateWithImageInRect((__bridge CGImageRef)source.image, CGRectMake(0, 0, 4, 4));
    id coverImage = CFBridgingRelease(smaller);
    assert(coverImage);
    for (NSArray *images in @[@[coverImage, source.image], @[source.image, coverImage]]) {
        vpDepartingSceneImage = nil;
        vpUseArrivingSceneLayout = NO;
        assert(vpImageForCurrentMode(images[0]) == images[0]);
        assert(vpImageForCurrentMode(images[1]) == images[0]);
        vpUseArrivingSceneLayout = YES;
        assert(vpImageForCurrentMode(images[1]) == images[1]);
    }
    vpDepartingSceneImage = nil;
    vpUseArrivingSceneLayout = NO;
    source.foreground = YES;
    id scene = @{@"settings":source, @"createSnapshot":source};
    fixtureAppHandles = @[@{@"scene":scene}];
    SBLockScreenManager *lock = [SBLockScreenManager new];
    fixtureScreenLock = lock;
    SBRenderServerSnapshotView *nativeSlot = [SBRenderServerSnapshotView new];
    nativeSlot.layer = [objc_getClass("CALayer") new];
    fixtureSnapshotContainer = @{@"window":@"attached", @"subviews":@[nativeSlot]};
    cloakView.layer = [objc_getClass("CALayer") new];
    FoldFixtureTransitionContext *context = [FoldFixtureTransitionContext new];
    vpFoldTransitionContext = context;
    snapshotCoordinator.cloakInstaller();
    snapshotCoordinator.preflight(nil);
    assert(cloakView.alpha == 0.0 && !source.reads);
    context.transitionStyle = 1;
    snapshotCoordinator.cloakInstaller();
    snapshotCoordinator.preflight(nil);
    assert(cloakView.alpha == 1.0);
    assert([cloakView.layer valueForKey:@"contents"] == source.image);
    assert([nativeSlot.layer valueForKey:@"contents"] == source.image);
    assert(source.reads == 1);
    source.hasProtectedContent = YES;
    id nativeContents = CFBridgingRelease(vpCreatePanelSurface(CGSizeMake(24, 36)));
    [nativeSlot.layer setValue:nativeContents forKey:@"contents"];
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:0.5];
    while ([cloakView.layer valueForKey:@"contents"] && until.timeIntervalSinceNow > 0)
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
    assert(![cloakView.layer valueForKey:@"contents"]);
    assert([nativeSlot.layer valueForKey:@"contents"] == nativeContents);
    snapshotCoordinator.cloakInstaller();
    snapshotCoordinator.preflight(nil);
    assert(cloakView.alpha == 0.0 && source.reads == 1);
    source.hasProtectedContent = NO;
    lock.locked = YES;
    snapshotCoordinator.cloakInstaller();
    snapshotCoordinator.preflight(nil);
    assert(cloakView.alpha == 0.0 && source.reads == 1);
    lock.locked = NO;
    source.occluded = YES;
    snapshotCoordinator.cloakInstaller();
    snapshotCoordinator.preflight(nil);
    assert(cloakView.alpha == 0.0 && source.reads == 1);
    source.occluded = NO;
    fixtureAppHandles = @[@{@"scene":scene}, @{@"scene":@"other scene"}];
    snapshotCoordinator.cloakInstaller();
    snapshotCoordinator.preflight(nil);
    assert(cloakView.alpha == 0.0 && source.reads == 1);
    fixtureAppHandles = @[@{@"scene":scene}];
    source.occludeWhileReading = YES;
    snapshotCoordinator.cloakInstaller();
    snapshotCoordinator.preflight(nil);
    assert(cloakView.alpha == 0.0 && ![cloakView.layer valueForKey:@"contents"]);
    source.occludeWhileReading = source.occluded = NO;
    fixtureSnapshotContainer = @{@"window":@"attached", @"subviews":@[]};
    assert(!vpPanelHold);
    id hold = [objc_getClass("CALayer") new];
    vpPanelHold = hold;
    vpPanelHoldSwapped = YES;
    snapshotCoordinator.cloakInstaller();
    snapshotCoordinator.preflight(nil);
    assert([hold valueForKey:@"contents"] == source.image);
    assert([[hold valueForKey:@"opacity"] floatValue] == 1);
    source.occluded = YES;
    until = [NSDate dateWithTimeIntervalSinceNow:0.5];
    while ([hold valueForKey:@"contents"] && until.timeIntervalSinceNow > 0)
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
    assert(![hold valueForKey:@"contents"] && ![cloakView.layer valueForKey:@"contents"]);

    source.occluded = NO;
    vpPanelHoldSwapped = NO;
    int previousOwner = vpInnerOwnedPanel;
    vpInnerOwnedPanel = 0;
    [hold setValue:nativeContents forKey:@"contents"];
    fixtureSnapshotContainer = @{@"window":@"attached", @"subviews":@[nativeSlot]};
    snapshotCoordinator.cloakInstaller();
    snapshotCoordinator.preflight(nil);
    assert([hold valueForKey:@"contents"] == nativeContents && !vpNativeSnapshotGeneration);
    vpInnerOwnedPanel = 1;
    assert(vpSubmitSceneSnapshot());
    assert([hold valueForKey:@"contents"] == source.image);
    assert([[hold valueForKey:@"opacity"] floatValue] == 1);
    vpPanelHoldSwapped = YES;
    assert(vpSubmitSceneSnapshot());
    assert([nativeSlot.layer valueForKey:@"contents"] == source.image);
    assert([[hold valueForKey:@"opacity"] floatValue] == 0);
    assert(((id (*)(id, SEL, id))objc_msgSend)(hold, sel_registerName("animationForKey:"), @"vpSceneHandoff"));
    [hold setValue:nativeContents forKey:@"contents"];
    vpEndSceneSnapshot();
    assert(![nativeSlot.layer valueForKey:@"contents"]);
    assert([hold valueForKey:@"contents"] == nativeContents);
    vpInnerOwnedPanel = previousOwner;
    vpPanelHold = nil;
    vpPanelHoldSwapped = vpNativeSnapshotShown = NO;
    fixtureAppHandles = nil;
    fixtureScreenLock = nil;
    fixtureSnapshotContainer = nil;
    vpFoldTransitionContext = nil;
}

int main(void) { @autoreleasepool {
    testWatchRetirementDuringRestart();
    testOpeningPagesDuringDissolve();
    testClosingWithEmptyNativeComposition();
    fixtureDisplay = @{@"displayId": @7};
    FoldPowerControl *cover=[FoldPowerControl new], *inner=[FoldPowerControl new];
    cover->_display_id=1; inner->_display_id=7;
    vpPrimaryStateControl=cover; vpInnerStateControl=inner;
    vpOriginalTransitionDisplayState=(IMP)apply;
    vpPrimaryWantedState=vpPrimaryAppliedState=1;
    vpInnerWantedState=vpInnerAppliedState=0; vpInnerOwnedPanel=0;
    // Native ownership changes before the power request. No primary-swap
    // observer has run yet, as in the instant transition path on the VM.
    actualInner=YES;
    vpSharedScanoutTransition(cover, sel_registerName("transitionToDisplayState:withCompletion:"), 0, nil);
    assert(vpPrimaryAppliedState==1 && offRequests==0 && vpInnerOwnedPanel==1);
    __block unsigned completed=0;
    vpSharedScanoutTransition(inner, sel_registerName("transitionToDisplayState:withCompletion:"), 1, ^{completed++;});
    assert(vpPrimaryAppliedState==1 && !vpHandoffHeld && completed==1);
    actualInner=NO;
    vpSharedScanoutTransition(inner, sel_registerName("transitionToDisplayState:withCompletion:"), 0, nil);
    assert(vpPrimaryAppliedState==1 && offRequests==0 && vpInnerOwnedPanel==0);
    vpSharedScanoutTransition(cover, sel_registerName("transitionToDisplayState:withCompletion:"), 1, nil);
    assert(vpPrimaryAppliedState==1 && !vpHandoffHeld);
    // A power-off request from the current owner still powers the panel off.
    vpSharedScanoutTransition(cover, sel_registerName("transitionToDisplayState:withCompletion:"), 0, nil);
    assert(vpPrimaryAppliedState==0 && offRequests==1);
    actualInner=YES;
    vpSharedScanoutTransition(cover, sel_registerName("transitionToDisplayState:withCompletion:"), 1, nil);
    assert(vpPrimaryAppliedState==0 && !vpHandoffHeld);
    vpSharedScanoutTransition(inner, sel_registerName("transitionToDisplayState:withCompletion:"), 1, nil);
    assert(vpPrimaryAppliedState==1 && offRequests==1);
    // The Home live path sends a native mode completion without an App swap
    // callback or a new power request. Exercise production registration too.
    FoldModeCoordinator *coordinator=[FoldModeCoordinator new];
    vpOriginalPerformContentModeTransition=(IMP)perform;
    vpFollowContentModeTransition(nil,sel_registerName("performDisplayContentModeTransitionWithCoordinator:"),coordinator);
    assert(coordinator.handler && nativeCompletions==1 && vpInnerOwnedPanel==0 && vpInnerAppliedState==0);
    // A long native transition changes ownership before its postflight. Keep
    // probing until postflight, and ignore completion from an obsolete hold.
    FoldPostflightCoordinator *longTransition=[FoldPostflightCoordinator new];
    vpPanelHold=[NSObject new];
    vpPanelHoldAwaitingChange=YES;
    vpPanelHoldGeneration=41;
    vpPanelHoldWatch=dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_resume(vpPanelHoldWatch);
    vpFollowContentModeTransition(nil,sel_registerName("performDisplayContentModeTransitionWithCoordinator:"),longTransition);
    assert(longTransition.handler && longTransition.postflight && vpPanelHoldUsesNativeLifecycle);
    assert(vpPanelHoldAwaitingChange);
    vpPanelHoldFollowOwner(NO);
    assert(vpPanelHoldAwaitingChange);
    longTransition.postflight(nil,nil);
    assert(!vpPanelHoldAwaitingChange);
    vpPanelHoldGeneration++;
    vpPanelHoldAwaitingChange=YES;
    longTransition.postflight(nil,nil);
    assert(vpPanelHoldAwaitingChange);
    dispatch_source_cancel(vpPanelHoldWatch);
    vpPanelHoldWatch=nil;
    vpPanelHold=nil;
    vpPanelOwnerCheckUntil = 0;
    // Awake transitions keep snapshot cloak transparent and avoid deferring the arriving effect;
    // panel-off transitions preserve native cloak opacity and defer behavior.
    FoldCloakView *cloakView = [FoldCloakView new];
    fixtureCloakView = cloakView;
    vpOriginalSnapshotHandleTransition = (IMP)originalSnapshotHandleTransition;
    vpOriginalShouldDeferEffectUntilReveal = (IMP)originalDeferEffect;
    FoldSnapshotTransitionCoordinator *snapshotCoordinator = [FoldSnapshotTransitionCoordinator new];
    id dummyHost = [NSObject new];
    vpSnapshotHandleTransition(dummyHost, sel_registerName("displayContentModeCoordinator:handleDisplayContentModeTransition:"), nil, snapshotCoordinator);
    assert(snapshotCoordinator.preflight != nil);
    vpPanelOnAt = 0; vpScreenBlankChangedAt = 0; vpPrimaryAppliedState = 1;
    snapshotCoordinator.cloakInstaller();
    snapshotCoordinator.preflight(nil);
    assert(cloakView.alpha == 0.0);
    void (^oldPreflight)(id) = snapshotCoordinator.preflight;
    vpFoldTransitionGeneration++;
    snapshotCoordinator.cloakInstaller();
    oldPreflight(nil);
    assert(cloakView.alpha == 1.0);
    vpSnapshotHandleTransition(dummyHost, sel_registerName("displayContentModeCoordinator:handleDisplayContentModeTransition:"), nil, snapshotCoordinator);
    testSceneLayoutDuringExpansion();
    testForegroundSceneSnapshot(snapshotCoordinator, cloakView);
    assert(!vpShouldDeferEffectUntilReveal(nil, sel_registerName("_shouldDeferEffectUntilRevealForContext:"), nil));
    vpPrimaryAppliedState = 0;
    snapshotCoordinator.cloakInstaller();
    snapshotCoordinator.preflight(nil);
    assert([cloakView.backgroundColor isEqual:@"black"] && cloakView.alpha == 1.0);
    assert(vpShouldDeferEffectUntilReveal(nil, sel_registerName("_shouldDeferEffectUntilRevealForContext:"), nil));
    testInnerAuxiliaryBackground(snapshotCoordinator);
    testInnerPrewarmDuringAwakeOpening(snapshotCoordinator);
    testFoldEffectsStayScoped(snapshotCoordinator);
    // Close swap isolates the departing surface into a veil layer that dissolves
    // across [swap .. didChange]; open swap removes lingering dissolve layers.
    Class layerClass = objc_getClass("CALayer");
    assert(layerClass != Nil);
    id holdLayer = [layerClass new];
    CGRect holdBounds = CGRectMake(0, 0, 1200, 2600);
    ((void (*)(id, SEL, CGRect))objc_msgSend)(holdLayer, sel_registerName("setBounds:"), holdBounds);
    id shownProbe = [@"shown-probe" mutableCopy];
    id spareVeil = [@"spare-veil" mutableCopy];
    vpPanelHoldProbes[0] = (__bridge_retained void *)shownProbe;
    vpPanelHoldVeilSurface = (__bridge_retained void *)spareVeil;
    vpPanelHoldProbeShown = 0;
    vpPanelHold = holdLayer;
    vpPanelHoldAwaitingChange = YES;
    vpPrimaryAppliedState = 1;
    vpCrossfadePanelHoldSwap(NO);
    assert(vpPanelHoldProbes[0] == (__bridge void *)spareVeil);
    assert(vpPanelHoldVeilSurface == (__bridge void *)shownProbe);
    NSArray *sublayers = [holdLayer valueForKey:@"sublayers"];
    assert(sublayers.count == 1);
    id veil = sublayers[0];
    assert([veil valueForKey:@"contents"] == shownProbe);
    assert([[veil valueForKey:@"opacity"] floatValue] == 0.0f);
    assert(CGRectEqualToRect(((CGRect (*)(id, SEL))objc_msgSend)(veil, sel_registerName("frame")), holdBounds));
    id dissolve = ((id (*)(id, SEL, id))objc_msgSend)(veil, sel_registerName("animationForKey:"), @"vpCloseDissolve");
    assert(dissolve && [[dissolve valueForKey:@"keyPath"] isEqual:@"opacity"]);
    assert([[dissolve valueForKey:@"fromValue"] isEqual:@1.0] && [[dissolve valueForKey:@"toValue"] isEqual:@0.0]);
    assert(fabs([[dissolve valueForKey:@"duration"] doubleValue] - 0.24) < 1e-6);
    assert([[dissolve valueForKey:@"removedOnCompletion"] boolValue]);
    vpCrossfadePanelHoldSwap(YES);
    assert([[holdLayer valueForKey:@"sublayers"] count] == 0);
    CFRelease(vpPanelHoldProbes[0]);
    CFRelease(vpPanelHoldVeilSurface);
    vpPanelHoldProbes[0] = NULL;
    vpPanelHoldVeilSurface = NULL;
    vpPanelHoldProbeShown = -1;
    vpPanelHoldAwaitingChange = NO;
    vpPanelHold = nil;
    testOpeningVeilUsesLastSubmittedPanelFrame();
    testEffectDeferWithCoordinator();
    testOpeningCoverHoldOmitsEffectWindow();
    testSwapFollowsOwnershipBeforeObserverLoop();
    puts("FoldDisplay panel power: ownership, actual off, wake, native mode, postflight, cloak/defer, close dissolve and obsolete completion passed");
} }
