#import "FoldDisplayTree.h"
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>

// Assign per-opening labels by object identity without retaining views or their contents.
static NSMapTable *labels;
static unsigned long generation;
static NSUInteger nextLabel;
static double until;

static NSNumber *label(id object) {
    if (!object) return @0;
    NSNumber *n = [labels objectForKey:object];
    if (!n) {
        n = @(++nextLabel);
        [labels setObject:n forKey:object];
    }
    return n;
}

static void inspect(CALayer *node, id overlay, NSMutableArray *items) {
    id delegate = node.delegate;
    if ([NSStringFromClass([delegate class]) isEqual:@"SBContinuousFoldResizeMorphOverlayView"]) overlay = delegate;
    id proxy = overlay ? node.contents : nil;
    if (proxy && [NSStringFromClass([proxy class]) isEqual:@"CASlotProxy"]) {
        NSMutableDictionary *item = [@{@"overlay":label(overlay), @"leaf":label(node), @"proxy":label(proxy)} mutableCopy];
        for (NSString *key in @[@"slotID", @"slotId", @"slot", @"contextId", @"contextID"]) {
            NSMethodSignature *sig = [proxy methodSignatureForSelector:NSSelectorFromString(key)];
            if (sig.numberOfArguments != 2 || !strchr("iIlLqQ",sig.methodReturnType[0])) continue;
            NSNumber *value = [proxy valueForKey:key];
            if ([value isKindOfClass:NSNumber.class]) item[key] = value;
        }
        [items addObject:item];
    }
    for (CALayer *child in node.sublayers) inspect(child,overlay,items);
}

static void capture(unsigned long gen, NSString *phase) {
    if (!gen || gen != generation) return;
    @autoreleasepool {
        @try {
            NSArray *all = ((id (*)(id, SEL, BOOL, BOOL))objc_msgSend)(objc_getClass("UIWindow"),
                sel_registerName("allWindowsIncludingInternalWindows:onlyVisibleWindows:"), YES, NO);
            id scene = vpSpringBoardWindowScene(YES);
            NSMutableOrderedSet *windows = [NSMutableOrderedSet orderedSetWithArray:all ?: @[]];
            [windows addObjectsFromArray:vpReadObject(scene,"windows") ?: @[]];
            NSMutableArray *items = [NSMutableArray array];
            double start = NSProcessInfo.processInfo.systemUptime;
            for (UIWindow *window in windows) {
                if (![NSStringFromClass(window.class) isEqual:@"SBMainSwitcherWindow"]) continue;
                id ctx = vpReadObject(window.layer,"context");
                NSNumber *display = [ctx respondsToSelector:NSSelectorFromString(@"displayId")] ? [ctx valueForKey:@"displayId"] : nil;
                if (display.unsignedIntValue == 7 || vpSceneIsOnInnerDisplay(window.windowScene))
                    inspect(window.layer,nil,items);
            }
            NSDictionary *row = @{@"gen":@(gen), @"phase":phase, @"start":@(start),
                @"end":@(NSProcessInfo.processInfo.systemUptime), @"items":items};
            NSData *json = [NSJSONSerialization dataWithJSONObject:row options:0 error:NULL];
            if (json) vpFoldDisplayLog([@"[F5-mask-id] " stringByAppendingString:[[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding]]);
        } @catch (NSException *ex) {
            vpFoldDisplayLog([@"[F5-mask-id-error] " stringByAppendingString:ex.name]);
        }
    }
}
static void tick(unsigned long gen) {
    if (generation != gen || NSProcessInfo.processInfo.systemUptime > until) return;
    capture(gen,@"sample");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 35*NSEC_PER_MSEC),dispatch_get_main_queue(),^{ tick(gen); });
}
void vpTreeBegin(unsigned long gen) {
    static NSUInteger openings;
    generation = 0;
    if (!gen || ++openings != 2) return;
    generation = gen;
    nextLabel = 0;
    labels = [NSMapTable mapTableWithKeyOptions:NSPointerFunctionsWeakMemory|NSPointerFunctionsObjectPointerPersonality
        valueOptions:NSPointerFunctionsStrongMemory];
    until = NSProcessInfo.processInfo.systemUptime + 2.5;
    dispatch_async(dispatch_get_main_queue(),^{ tick(gen); });
}
void vpTreeFirstPage(unsigned long gen) { (void)gen; }
void vpTreeMode(unsigned long gen, BOOL finished) { capture(gen,finished ? @"postflight" : @"did_change"); }
