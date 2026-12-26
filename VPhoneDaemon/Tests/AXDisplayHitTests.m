#import "../Native/vphoned_ax_alert.h"
#import "../Native/vphoned_ax_hierarchy.h"
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#include <assert.h>
#include <math.h>

typedef NSString * _Nullable (^VPAxForeignPIDResolver)(pid_t actualPID, NSString * _Nullable * _Nullable ownerBundleOut);

extern NSDictionary *vp_ax_display_hit_for_functions(
    VPAxFunctions, Class, int, unsigned int, double, double, double, double, int, BOOL);
extern NSDictionary *vp_ax_display_hit_for_functions_with_foreign(
    VPAxFunctions, Class, int, unsigned int, double, double, double, double, int, BOOL,
    VPAxForeignPIDResolver _Nullable);

extern NSString *vp_icli_ax_elements(int pid, int maxElements);
static int queryPID, queryShell, queryLimit;
char *icli_ax_elements_json(int pid, int shell, int max_elements) {
 queryPID = pid;
 queryShell = shell;
 queryLimit = max_elements;
 return NULL;
}
char *icli_ax_element_at_json(int pid, int shell, double x, double y) { (void)pid; (void)shell; (void)x; (void)y; return NULL; }
VPAxFunctions vp_ax_load_functions(void) { VPAxFunctions f = {0}; return f; }
NSDictionary *vp_ax_with_enabled(void (^body)(BOOL enabledForInvocation)) {
 if (body) body(NO);
 return @{};
}

static unsigned int receivedDisplay;
static CGPoint receivedPoint;
static BOOL emptyHit;
static int returnedPID = 123;
static int pidQueries;
static NSDictionary *node;
static NSMutableDictionary<NSNumber *, NSDictionary *> *fakeApps;
static NSMutableArray<NSString *> *activatedLabels;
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

static CFTypeRef createFakeApp(pid_t pid) {
 NSDictionary *root = fakeApps[@(pid)];
 return root ? CFBridgingRetain(root) : NULL;
}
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
static int performFakeAction(CFTypeRef element, CFStringRef action) {
 assert((uintptr_t)action == 2010);
 NSString *label = ((__bridge NSDictionary *)element)[@2001];
 [activatedLabels addObject:label ?: @""];
 return 0;
}

static NSDictionary *makeRectBox(CGRect r) {
 return @{@"rect": [NSValue valueWithBytes:&r objCType:@encode(CGRect)]};
}

static void testSystemAlerts(VPAxFunctions ax) {
 VPAxElementFunctions ef = { .ax = ax, .perform = performFakeAction, .setValue = NULL };
 ef.ax.createApp = createFakeApp;
 fakeApps = [NSMutableDictionary dictionary];
 activatedLabels = [NSMutableArray array];

 CGRect titleRect = CGRectMake(40, 260, 300, 30);
 CGRect bodyRect = CGRectMake(40, 300, 300, 40);
 CGRect allowRect = CGRectMake(190, 360, 140, 44);
 CGRect denyRect = CGRectMake(40, 360, 140, 44);
 CGRect iconRect = CGRectMake(40, 120, 60, 60);

 NSDictionary *homeIcon = @{
  @2001: @"Photos",
  @5003: @"AXButton",
  @2004: @1,
  @2003: makeRectBox(iconRect)[@"rect"],
  @5001: @[],
 };
 NSDictionary *homeRoot = @{
  @5003: @"AXApplication",
  @5019: @"SpringBoard",
  @5001: @[homeIcon],
 };
 fakeApps[@37] = homeRoot;

 VPAxAlertCandidate candidates[] = { { .pid = 37, .bundleID = "com.apple.springboard" } };
 // Home Screen icons without an alert container must NOT be misclassified as a system alert.
 NSDictionary *absent = vp_ax_system_alert_run(ef, candidates, 1, 37, @"inspect", nil);
 assert([absent[@"present"] boolValue] == NO && [absent[@"buttons"] count] == 0);
 assert(vp_ax_system_alert_run(ef, candidates, 1, 37, @"accept", nil)[@"error"] != nil);

 // TCC Camera Alert presented by SpringBoard over foreground app PID 512.
 NSDictionary *titleNode = @{
  @2001: @"\"Demo\" Would Like to Access the Camera",
  @5003: @"AXStaticText",
  @2004: @(1 << 6),
  @2003: makeRectBox(titleRect)[@"rect"],
  @5001: @[],
 };
 NSDictionary *bodyNode = @{
  @2001: @"Scan QR codes inside the app.",
  @5003: @"AXStaticText",
  @2004: @(1 << 6),
  @2003: makeRectBox(bodyRect)[@"rect"],
  @5001: @[],
 };
 NSDictionary *denyBtn = @{
  @2001: @"Don't Allow",
  @5019: @"alert-deny",
  @5003: @"AXButton",
  @2004: @1,
  @2003: makeRectBox(denyRect)[@"rect"],
  @5001: @[],
 };
 NSDictionary *allowBtn = @{
  @2001: @"Allow",
  @5019: @"alert-allow",
  @5003: @"AXButton",
  @2004: @1,
  @2003: makeRectBox(allowRect)[@"rect"],
  @5001: @[],
 };
 NSDictionary *alertView = @{
  @5003: @"AXAlert",
  @5019: @"_UIAlertControllerView",
  @5001: @[titleNode, bodyNode, denyBtn, allowBtn],
 };
 fakeApps[@37] = @{ @5003: @"AXApplication", @5001: @[alertView] };

 assert(vp_ax_has_active_alert_for_functions(ef, 37, @"com.apple.springboard", 512) == YES);
 NSDictionary *inspected = vp_ax_system_alert_run(ef, candidates, 1, 512, @"inspect", nil);
 assert([inspected[@"present"] boolValue] == YES);
 assert([inspected[@"pid"] intValue] == 37);
 assert([inspected[@"owner_bundle_id"] isEqual:@"com.apple.springboard"]);
 assert([inspected[@"title"] containsString:@"Camera"]);
 assert([inspected[@"message"] isEqual:@"Scan QR codes inside the app."]);
 assert([inspected[@"buttons"] count] == 2);
 assert([inspected[@"tapped"] boolValue] == NO);

 NSDictionary *accepted = vp_ax_system_alert_run(ef, candidates, 1, 512, @"accept", nil);
 assert([accepted[@"tapped"] boolValue] == YES && [accepted[@"tapped_button"] isEqual:@"Allow"]);
 assert([activatedLabels.lastObject isEqual:@"Allow"]);

 NSDictionary *dismissed = vp_ax_system_alert_run(ef, candidates, 1, 512, @"dismiss", nil);
 assert([dismissed[@"tapped"] boolValue] == YES && [dismissed[@"tapped_button"] isEqual:@"Don't Allow"]);
 assert([activatedLabels.lastObject isEqual:@"Don't Allow"]);

 NSDictionary *tapped = vp_ax_system_alert_run(ef, candidates, 1, 512, @"tap", @"alert-allow");
 assert([tapped[@"tapped"] boolValue] == YES && [tapped[@"tapped_button"] isEqual:@"Allow"]);

 assert(vp_ax_system_alert_run(ef, candidates, 1, 512, @"tap", @"Missing")[ @"error" ] != nil);
 assert(vp_ax_system_alert_run(ef, candidates, 1, 512, @"tap", nil)[ @"error" ] != nil);
 assert(vp_ax_system_alert_run(ef, candidates, 1, 512, @"bogus", nil)[ @"error" ] != nil);

 // Chinese localization accept heuristic.
 NSDictionary *cnAllowBtn = @{
  @2001: @"使用 App 时允许",
  @5003: @"AXButton",
  @2004: @1,
  @2003: makeRectBox(allowRect)[@"rect"],
  @5001: @[],
 };
 fakeApps[@37] = @{ @5003: @"AXApplication", @5001: @[@{ @5003: @"AXAlert", @5001: @[cnAllowBtn] }] };
 NSDictionary *cnAccepted = vp_ax_system_alert_run(ef, candidates, 1, 512, @"accept", nil);
 assert([cnAccepted[@"tapped"] boolValue] == YES && [cnAccepted[@"tapped_button"] isEqual:@"使用 App 时允许"]);
}

int main(void) {
 @autoreleasepool {
  vp_icli_ax_elements(555, 37);
  assert(queryPID == 555 && queryShell == 0 && queryLimit == 37);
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

  // Unrelated foreign PID is rejected and includes actual PID & bundle in the diagnostic message.
  returnedPID = 456;
  NSDictionary *rejected = vp_ax_display_hit_for_functions_with_foreign(
      f, AXDisplayHitFixture.class, 123, 7, 60, 80, 669, 951, 0, NO,
      ^NSString *(pid_t actualPID, NSString **ownerBundleOut) {
       assert(actualPID == 456);
       *ownerBundleOut = @"com.apple.ControlCenter";
       return nil;
      });
  assert([rejected[@"error"] containsString:@"456"] && [rejected[@"error"] containsString:@"com.apple.ControlCenter"]);

  // Hosted child process (e.g. WKWebView WebContent) is admitted with owner metadata.
  NSDictionary *hosted = vp_ax_display_hit_for_functions_with_foreign(
      f, AXDisplayHitFixture.class, 123, 7, 60, 80, 669, 951, 90, NO,
      ^NSString *(pid_t actualPID, NSString **ownerBundleOut) {
       assert(actualPID == 456);
       *ownerBundleOut = @"com.apple.WebKit.WebContent";
       return @"hosted_child";
      });
  assert(!hosted[@"error"]);
  assert([hosted[@"pid"] intValue] == 456 && [hosted[@"foreground_pid"] intValue] == 123);
  assert([hosted[@"owner_bundle_id"] isEqual:@"com.apple.WebKit.WebContent"]);
  assert([hosted[@"owner_relation"] isEqual:@"hosted_child"]);
  assert([hosted[@"element"][@"x"] doubleValue] == 30 && [hosted[@"element"][@"y"] doubleValue] == 45);

  // SpringBoard system alert overlay is admitted and transformed from fixed space on rotated displays.
  returnedPID = 37;
  NSDictionary *alertHit = vp_ax_display_hit_for_functions_with_foreign(
      f, AXDisplayHitFixture.class, 123, 7, 60, 80, 669, 951, 90, NO,
      ^NSString *(pid_t actualPID, NSString **ownerBundleOut) {
       assert(actualPID == 37);
       *ownerBundleOut = @"com.apple.springboard";
       return @"system_alert";
      });
  assert(!alertHit[@"error"]);
  assert([alertHit[@"pid"] intValue] == 37 && [alertHit[@"foreground_pid"] intValue] == 123);
  assert([alertHit[@"owner_relation"] isEqual:@"system_alert"]);
  assert([alertHit[@"element"][@"x"] doubleValue] == 906 && [alertHit[@"element"][@"y"] doubleValue] == 30);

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

  testSystemAlerts(f);
  puts("AX display hit & system alert: rotations, fixed/window frames, foreign PID admission, alerts, fallback and ABI passed");
 }
}
