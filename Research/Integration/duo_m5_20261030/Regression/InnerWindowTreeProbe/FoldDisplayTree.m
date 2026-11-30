#import "FoldDisplayTree.h"
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#include <stdatomic.h>

static unsigned long active;
static atomic_ulong firstPage;
static BOOL didCapture, scheduledPost;
static unsigned long serial;
static NSMapTable *numbers;

static NSNumber *numberFor(id obj) {
    if (!obj) return @0;
    NSNumber *n = [numbers objectForKey:obj];
    if (!n) {
        n = @(++serial);
        [numbers setObject:n forKey:obj];
    }
    return n;
}

static id uintProperty(id obj, NSString *key) {
    return [obj respondsToSelector:NSSelectorFromString(key)] ? [obj valueForKey:key] : nil;
}

static void visit(CALayer *layer, NSNumber *parent, NSUInteger order, NSMutableArray *nodes, BOOL *truncated) {
    if (!layer) return;
    if (nodes.count >= 1200) { *truncated = YES; return; }
    CALayer *visible = layer.presentationLayer;
    NSMutableDictionary *row = [@{@"id":numberFor(layer), @"parent":parent, @"order":@(order),
        @"type":NSStringFromClass(layer.class), @"opacity":@(layer.opacity), @"hidden":@(layer.hidden),
        @"z":@(layer.zPosition)} mutableCopy];
    if (layer.delegate) row[@"delegate"] = NSStringFromClass([(id)layer.delegate class]);
    if (visible) {
        row[@"presentOpacity"] = @(visible.opacity);
        row[@"presentHidden"] = @(visible.hidden);
    }
    id context = uintProperty(layer, @"contextId");
    if (context) row[@"hostedContext"] = context;
    id contents = layer.contents;
    if (contents) row[@"contents"] = NSStringFromClass([contents class]);
    [nodes addObject:row];
    NSUInteger index = 0;
    for (CALayer *child in layer.sublayers) visit(child, row[@"id"], index++, nodes, truncated);
}

static void capture(NSString *phase, unsigned long generation, double origin, double delay) {
    if (!generation || active != generation) return;
    double start = NSProcessInfo.processInfo.systemUptime;
    @try {
        NSMutableArray *roots = [NSMutableArray array], *windows = [NSMutableArray array];
        NSMutableSet *seen = [NSMutableSet set];
        BOOL truncated = NO;
        id application = vpReadObject(objc_getClass("UIApplication"), "sharedApplication");
        NSArray *all = ((id (*)(id, SEL, BOOL, BOOL))objc_msgSend)(objc_getClass("UIWindow"),
            sel_registerName("allWindowsIncludingInternalWindows:onlyVisibleWindows:"), YES, NO);
        NSMutableOrderedSet *pool = [NSMutableOrderedSet orderedSetWithArray:all ?: @[]];
        for (UIWindowScene *scene in vpReadObject(application, "connectedScenes"))
            if ([scene respondsToSelector:@selector(windows)] && vpSceneIsOnInnerDisplay(scene))
                [pool addObjectsFromArray:scene.windows];
        for (UIWindow *w in pool) {
            id ctx = vpReadObject(w.layer, "context");
            NSNumber *display = uintProperty(ctx, @"displayId");
            if (display.unsignedIntValue != 7 && !vpSceneIsOnInnerDisplay(w.windowScene)) continue;
            NSMutableArray *nodes = [NSMutableArray array];
            visit(w.layer, @0, 0, nodes, &truncated);
            [seen addObject:numberFor(w.layer)];
            [windows addObject:@{@"class":NSStringFromClass(w.class), @"window":numberFor(w),
                @"context":uintProperty(ctx, @"contextId") ?: NSNull.null, @"display":display ?: NSNull.null,
                @"scene":numberFor(w.windowScene), @"innerScene":@(vpSceneIsOnInnerDisplay(w.windowScene)),
                @"level":@(w.windowLevel), @"alpha":@(w.alpha), @"hidden":@(w.hidden), @"nodes":nodes}];
        }
        for (id ctx in vpReadObject(objc_getClass("CAContext"), "allContexts")) {
            if ([uintProperty(ctx, @"displayId") unsignedIntValue] != 7) continue;
            CALayer *root = vpReadObject(ctx, "layer");
            NSMutableArray *nodes = [NSMutableArray array];
            if (root && ![seen containsObject:numberFor(root)]) visit(root, @0, 0, nodes, &truncated);
            [roots addObject:@{@"context":uintProperty(ctx, @"contextId") ?: NSNull.null,
                @"root":numberFor(root), @"nodes":nodes}];
        }
        NSDictionary *record = @{@"phase":phase, @"generation":@(generation), @"pid":@(getpid()),
            @"origin":@(origin), @"delay":@(delay), @"start":@(start), @"end":@(NSProcessInfo.processInfo.systemUptime),
            @"windows":windows, @"contexts":roots, @"truncated":@(truncated)};
        static dispatch_queue_t queue; static dispatch_once_t once;
        dispatch_once(&once, ^{ queue=dispatch_queue_create("com.vphone.fold.tree-log", DISPATCH_QUEUE_SERIAL); });
        dispatch_async(queue, ^{
            NSData *data = [NSJSONSerialization dataWithJSONObject:record options:0 error:NULL];
            if (data) vpFoldDisplayLog([@"[F5-inner-tree] " stringByAppendingString:[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]]);
        });
    } @catch (NSException *e) { vpFoldDisplayLog([NSString stringWithFormat:@"[F5-tree-error] %@ %@", phase, e.name]); }
}

void vpTreeBegin(unsigned long generation) {
    if (!numbers) numbers = [NSMapTable weakToStrongObjectsMapTable];
    active = generation;
    atomic_store(&firstPage, generation);
    didCapture = scheduledPost = NO;
}

void vpTreeFirstPage(unsigned long generation) {
    if (!generation || !atomic_compare_exchange_strong(&firstPage, &generation, 0)) return;
    double origin = NSProcessInfo.processInfo.systemUptime;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 400 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        capture(@"first_plus_400",generation,origin,0.400);
    });
    dispatch_async(dispatch_get_main_queue(), ^{ capture(@"first_inner",generation,origin,0); });
}

void vpTreeMode(unsigned long generation, BOOL finished) {
    if (!generation || generation != active) return;
    double origin = NSProcessInfo.processInfo.systemUptime;
    if (finished && !scheduledPost) {
        scheduledPost = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            capture(@"postflight_plus_150",generation,origin,0.150);
        });
    } else if (!finished && !didCapture) {
        didCapture = YES;
        capture(@"did_change",generation,origin,0);
    }
}
