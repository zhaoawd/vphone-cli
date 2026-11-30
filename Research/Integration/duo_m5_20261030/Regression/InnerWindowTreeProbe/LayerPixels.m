#import "FoldDisplayTree.h"
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>

// Only sample local layers of the second B-arm opening of the Safari counter fixture.
static unsigned long active;
static NSUInteger sequence;
static double stopAt;
static NSMapTable *layerIDs;
static NSUInteger nextID;
static dispatch_queue_t writer;

static double uptime(void) { return NSProcessInfo.processInfo.systemUptime; }

static NSNumber *layerID(CALayer *layer) {
    NSNumber *n = [layerIDs objectForKey:layer];
    if (!n) {
        n = @(++nextID);
        [layerIDs setObject:n forKey:layer];
    }
    return n;
}

static void collect(CALayer *node, BOOL overlay, NSMutableArray *mask, NSMutableOrderedSet *portals) {
    NSString *delegate = NSStringFromClass([(id)node.delegate class]);
    overlay |= [delegate isEqual:@"SBContinuousFoldResizeMorphOverlayView"];
    if (overlay && node.contents && [NSStringFromClass([node.contents class]) isEqual:@"CASlotProxy"])
        [mask addObject:node];
    if ([delegate isEqual:@"SBPortalView"]) {
        CALayer *src = vpReadObject(node, "sourceLayer");
        if (src && [vpReadObject(src.delegate, "layer") isEqual:src]) [portals addObject:src];
    }
    for (CALayer *child in node.sublayers) collect(child, overlay, mask, portals);
}

enum { side = 256 };
static void capture(CALayer *layer, NSString *role, NSUInteger sample, unsigned long gen) {
    CGRect b = layer.bounds;
    if (CGRectIsEmpty(b) || CGRectIsInfinite(b) || !isfinite(b.size.width) || !isfinite(b.size.height)) return;
    NSMutableData *data = [NSMutableData dataWithLength:side*side*4];
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx = CGBitmapContextCreate(data.mutableBytes,side,side,8,side*4,space,
        kCGBitmapByteOrder32Big|kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(space);
    if (!ctx) return;
    CGContextTranslateCTM(ctx,0,side);
    CGContextScaleCTM(ctx,side/b.size.width,-side/b.size.height);
    CGContextTranslateCTM(ctx,-b.origin.x,-b.origin.y);
    NSString *method = @"CALayer";
    BOOL success = YES;
    NSUInteger green = 0, opaque = 0, distinct = 0;
    double start=uptime();
    double viewStart=0;
    @try {
        for (NSUInteger attempt=0; attempt<2; attempt++) {
            if (!attempt) {
                [layer renderInContext:ctx];
            } else {
                UIView *view=(UIView *)layer.delegate;
                if (![view isKindOfClass:objc_getClass("UIView")] || view.layer != layer) break;
                CGContextClearRect(ctx,b);
                method=@"UIView";
                viewStart=uptime();
                UIGraphicsPushContext(ctx);
                @try { success=[view drawViewHierarchyInRect:b afterScreenUpdates:NO]; }
                @finally { UIGraphicsPopContext(); }
            }
            const uint8_t *px=data.bytes;
            green=opaque=distinct=0;
            for (NSUInteger i=0;i<side*side;i+=2) {
                const uint8_t *p=px+4*i;
                opaque+=p[3]>127;
                distinct+=memcmp(px,p,4)!=0;
                green+=p[3]>220 && abs(p[0]-112)<24 && abs(p[1]-212)<24 && abs(p[2]-173)<24;
            }
            if (green>=12) break;
        }
    } @catch (__unused NSException *exception) { success=NO; }
    double end=uptime();
    CGContextRelease(ctx);
    id context=vpReadObject(layer,"context");
    NSMutableDictionary *row=[@{@"event":@"pixels",@"generation":@(gen),@"sample":@(sample),@"role":role,
        @"layer":layerID(layer),@"delegate":NSStringFromClass([(id)layer.delegate class]) ?: @"",
        @"bounds":@[@(b.origin.x),@(b.origin.y),@(b.size.width),@(b.size.height)],
        @"start":@(start),@"viewStart":@(viewStart),@"end":@(end),@"method":method,@"success":@(success),
        @"opaque":@(opaque),@"nonuniform":@(distinct),@"green":@(green)} mutableCopy];
    if ([context respondsToSelector:NSSelectorFromString(@"contextId")]) row[@"context"]=[context valueForKey:@"contextId"];
    dispatch_async(writer,^{
        static NSMutableDictionary *previousData, *previousIndex;
        if (!previousData) { previousData=[NSMutableDictionary dictionary]; previousIndex=[NSMutableDictionary dictionary]; }
        NSString *key=[NSString stringWithFormat:@"%@-%@", role,row[@"layer"]];
        NSNumber *index=previousIndex[key];
        if (!index || ![previousData[key] isEqual:data]) {
            CGColorSpaceRef cs=CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
            CGDataProviderRef provider=CGDataProviderCreateWithCFData((__bridge CFDataRef)data);
            CGImageRef image=CGImageCreate(side,side,8,32,side*4,cs,kCGBitmapByteOrder32Big|kCGImageAlphaPremultipliedLast,
                provider,NULL,false,kCGRenderingIntentDefault);
            CGColorSpaceRelease(cs); CGDataProviderRelease(provider);
            if (image) {
                NSData *png=UIImagePNGRepresentation([UIImage imageWithCGImage:image]);
                CGImageRelease(image);
                if (png) {
                    index=@(sample); row[@"png"]=[png base64EncodedStringWithOptions:0];
                    previousIndex[key]=index; previousData[key]=data;
                }
            }
        }
        if (index) row[@"imageSample"]=index;
        NSData *json=[NSJSONSerialization dataWithJSONObject:row options:0 error:NULL];
        if (json) vpFoldDisplayLog([@"[F5-layer-pixels] " stringByAppendingString:[[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding]]);
    });
}

static void sample(unsigned long gen) {
    if (active!=gen || uptime()>stopAt || sequence>=90) return;
    NSUInteger n=++sequence;
    @autoreleasepool {
        id scene=vpSpringBoardWindowScene(YES);
        NSMutableArray *mask=[NSMutableArray array];
        NSMutableOrderedSet *sources=[NSMutableOrderedSet orderedSet];
        NSArray *all=((id (*)(id,SEL,BOOL,BOOL))objc_msgSend)(objc_getClass("UIWindow"),
            sel_registerName("allWindowsIncludingInternalWindows:onlyVisibleWindows:"),YES,NO);
        NSMutableOrderedSet *windows=[NSMutableOrderedSet orderedSetWithArray:all ?: @[]];
        [windows addObjectsFromArray:vpReadObject(scene,"windows") ?: @[]];
        for (UIWindow *w in windows) {
            id ctx=vpReadObject(w.layer,"context");
            NSNumber *display=[ctx respondsToSelector:NSSelectorFromString(@"displayId")] ? [ctx valueForKey:@"displayId"] : nil;
            if (display.unsignedIntValue!=7 && !vpSceneIsOnInnerDisplay(w.windowScene)) continue;
            if ([NSStringFromClass(w.class) isEqual:@"SBMainSwitcherWindow"]) collect(w.layer,NO,mask,sources);
        }
        for (NSUInteger j=0;j<2;j++) {
            BOOL isMask=((j+n)%2==0);
            for (CALayer *layer in (isMask ? (id)mask : (id)sources)) capture(layer,isMask?@"mask":@"portal",n,gen);
        }
        if (!mask.count || !sources.count)
            vpFoldDisplayLog([NSString stringWithFormat:@"[F5-pair-availability] gen=%lu sample=%lu masks=%lu portals=%lu uptime=%.6f",
                gen,(unsigned long)n,(unsigned long)mask.count,(unsigned long)sources.count,uptime()]);
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,20*NSEC_PER_MSEC),dispatch_get_main_queue(),^{ sample(gen); });
}

void vpTreeBegin(unsigned long gen) {
    static NSUInteger openings;
    active=0;
    if (!gen || ++openings!=2) return;
    active=gen; sequence=0; stopAt=uptime()+2.2;
    layerIDs=[NSMapTable weakToStrongObjectsMapTable];
    writer=dispatch_queue_create("com.vphone.fold.pair-output",DISPATCH_QUEUE_SERIAL);
    dispatch_async(dispatch_get_main_queue(),^{ sample(gen); });
}
void vpTreeFirstPage(unsigned long generation) { (void)generation; }
void vpTreeMode(unsigned long generation, BOOL finished) { (void)generation; (void)finished; }
