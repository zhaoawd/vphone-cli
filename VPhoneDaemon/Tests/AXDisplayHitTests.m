#import "../Native/vphoned_ax_hierarchy.h"
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#include <assert.h>
#include <math.h>

extern NSDictionary *vp_ax_display_hit_for_functions(
    VPAxFunctions, Class, int, unsigned int, double, double, double, double, int, BOOL);

char *icli_ax_elements_json(int pid, int max_elements) { (void)pid; (void)max_elements; return NULL; }
char *icli_ax_element_at_json(int pid, double x, double y) { (void)pid; (void)x; (void)y; return NULL; }
VPAxFunctions vp_ax_load_functions(void) { VPAxFunctions f = {0}; return f; }

static unsigned int receivedDisplay;
static CGPoint receivedPoint;
static BOOL emptyHit;
static int returnedPID = 123;
static int pidQueries;
static NSDictionary *node;
struct __AXUIElement;

@interface AXDisplayHitFixture : NSObject
+ (id)uiElementAtCoordinate:(CGPoint)point displayId:(unsigned int)display;
- (struct __AXUIElement *)axElement;
@end
@implementation AXDisplayHitFixture
+ (id)uiElementAtCoordinate:(CGPoint)point displayId:(unsigned int)display {
 receivedDisplay = display;
 receivedPoint = point;
 return emptyHit ? nil : [self new];
}
- (struct __AXUIElement *)axElement { return (struct __AXUIElement *)(__bridge void *)node; }
@end

@interface AXWrongDisplayHitFixture : NSObject
+ (id)uiElementAtCoordinate:(id)point displayId:(unsigned int)display;
@end
@implementation AXWrongDisplayHitFixture
+ (id)uiElementAtCoordinate:(id)point displayId:(unsigned int)display {
 (void)point; (void)display; abort();
}
@end

@interface AXMissingDisplayHitFixture : NSObject
@end
@implementation AXMissingDisplayHitFixture
@end

static int copyAttribute(CFTypeRef element, CFStringRef key, CFTypeRef *output) {
 id value = ((__bridge NSDictionary *)element)[@((uintptr_t)key)];
 *output = CFBridgingRetain(value);
 return value ? 0 : -25212;
}
static int getPID(CFTypeRef element, pid_t *pid) { (void)element; pidQueries++; *pid = returnedPID; return 0; }
static CFTypeID valueType(void) { return CFGetTypeID((__bridge CFTypeRef)[NSValue valueWithPoint:NSZeroPoint]); }
static Boolean getValue(CFTypeRef value, int kind, void *output) {
 [(__bridge NSValue *)value getValue:output size:kind == 3 ? sizeof(CGRect) : sizeof(CGPoint)];
 return true;
}

int main(void) {
 @autoreleasepool {
  CGRect frame = CGRectMake(15, 25, 30, 40);
  CGPoint invalid = CGPointMake(NAN, 2);
  node = @{
   @2003: [NSValue valueWithBytes:&frame objCType:@encode(CGRect)],
   @2007: [NSValue valueWithBytes:&invalid objCType:@encode(CGPoint)],
   @2001: @"Settings",
   @5019: @"Settings",
   @2004: @1
  };
  VPAxFunctions f = {
   .copy = copyAttribute,
   .elementTypeID = CFDictionaryGetTypeID,
   .valueTypeID = valueType,
   .getValue = getValue,
   .getPid = getPID
  };

  for (int degrees = 0; degrees < 360; degrees += 90) {
   pidQueries = 0;
   NSDictionary *appResult = vp_ax_display_hit_for_functions(f, AXDisplayHitFixture.class, 123, 7, 60, 80, 669, 951, degrees, NO);
   assert(pidQueries == 1);
   assert(!appResult[@"error"] && [appResult[@"element"][@"identifier"] isEqual:@"Settings"]);
   assert(receivedDisplay == 7);
   CGPoint expected = degrees == 90 ? CGPointMake(80, 891)
                    : degrees == 180 ? CGPointMake(609, 871)
                    : degrees == 270 ? CGPointMake(589, 60)
                    : CGPointMake(60, 80);
   assert(CGPointEqualToPoint(receivedPoint, expected));
   assert([appResult[@"element"][@"x"] doubleValue] == 30 && [appResult[@"element"][@"y"] doubleValue] == 45);

   NSDictionary *shellResult = vp_ax_display_hit_for_functions(f, AXDisplayHitFixture.class, 123, 7, 60, 80, 669, 951, degrees, YES);
   assert(pidQueries == 2);
   assert(!shellResult[@"error"]);
   CGPoint shellPoint = degrees == 90 ? CGPointMake(906, 30)
                      : degrees == 180 ? CGPointMake(639, 906)
                      : degrees == 270 ? CGPointMake(45, 639)
                      : CGPointMake(30, 45);
   assert([shellResult[@"element"][@"x"] doubleValue] == shellPoint.x
          && [shellResult[@"element"][@"y"] doubleValue] == shellPoint.y);
  }

  returnedPID = 456;
  assert(vp_ax_display_hit_for_functions(f, AXDisplayHitFixture.class, 123, 7, 60, 80, 669, 951, 0, NO)[@"error"]);
  returnedPID = 123;
  emptyHit = YES;
  pidQueries = 0;
  assert([vp_ax_display_hit_for_functions(f, AXDisplayHitFixture.class, 123, 7, 60, 80, 669, 951, 0, NO)[@"element"] count] == 0);
  assert(pidQueries == 0);
  emptyHit = NO;
  assert(vp_ax_display_hit_for_functions(f, AXDisplayHitFixture.class, 123, 7, 700, 80, 669, 951, 0, NO)[@"error"]);
  assert(vp_ax_display_hit_for_functions(f, AXDisplayHitFixture.class, 123, 7, NAN, 80, 669, 951, 0, NO)[@"error"]);
  assert(vp_ax_display_hit_for_functions(f, AXWrongDisplayHitFixture.class, 123, 7, 60, 80, 669, 951, 0, NO)[@"error"]);
  assert([vp_ax_display_hit_for_functions(f, AXMissingDisplayHitFixture.class, 123, 1, 60, 80, 669, 951, 0, NO)[@"fallback"] boolValue]);
  assert(vp_ax_display_hit_for_functions(f, AXMissingDisplayHitFixture.class, 123, 7, 60, 80, 669, 951, 0, NO)[@"error"]);
  puts("AX display hit: display identity, rotations, fixed/window frames, PID admission, fallback and ABI passed");
 }
}
