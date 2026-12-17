#import "vphoned_ax_hierarchy.h"
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#import <math.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <stdlib.h>
#import <string.h>

// Symbols already linked through IcliKit / IcliPrivate; both return a malloc'd
// JSON string, or NULL.
extern char *icli_ax_elements_json(int pid, int max_elements);
extern char *icli_ax_element_at_json(int pid, double x, double y);

static NSString *takeJSON(char *json) {
 if(!json) return nil;
 NSString *text=[NSString stringWithUTF8String:json];
 free(json);
 return text;
}

NSString *vp_icli_ax_elements(int pid, int maxElements) {
 return takeJSON(icli_ax_elements_json(pid,maxElements));
}

NSString *vp_icli_ax_element_at(int pid, double x, double y) {
 return takeJSON(icli_ax_element_at_json(pid,x,y));
}

static id copyHitAttribute(VPAxFunctions f, CFTypeRef element, uint32_t attribute) {
 CFTypeRef value=NULL;
 int error=f.copy(element,(CFStringRef)(uintptr_t)attribute,&value);
 if(error || !value) {
  if(value) CFRelease(value);
  return nil;
 }
 return CFBridgingRelease(value);
}

static NSDictionary *displayHitReport(int pid, NSDictionary *element, double x, double y) {
 return @{@"source":@"ax",@"pid":@(pid),@"element":element,@"x":@(x),@"y":@(y)};
}

NSDictionary *vp_ax_display_hit_for_functions(
    VPAxFunctions f, Class cls, int pid, unsigned int displayID,
    double x, double y, double width, double height, int degrees, BOOL fixedSpace) {
 @try {
  if(pid<=1 || !displayID || !isfinite(x) || !isfinite(y) || !isfinite(width) || !isfinite(height)
     || width<=0 || height<=0 || (degrees!=0 && degrees!=90 && degrees!=180 && degrees!=270))
   return @{@"error":@"AX display hit testing unavailable"};
  BOOL sideways=degrees==90 || degrees==270;
  if(x<0 || y<0 || x>=(sideways?height:width) || y>=(sideways?width:height))
   return @{@"error":@"coordinates must be finite points inside the screen"};
  SEL selector=sel_registerName("uiElementAtCoordinate:displayId:");
  Method method=cls?class_getClassMethod(cls,selector):NULL;
  if(!method && displayID==1)
   return @{@"fallback":@YES};
  if(!f.copy || !f.getValue || !f.valueTypeID || !f.elementTypeID || !f.getPid)
   return @{@"error":@"AX display hit testing unavailable"};
  NSMethodSignature *signature=method?[NSMethodSignature signatureWithObjCTypes:method_getTypeEncoding(method)]:nil;
  if(!signature || signature.numberOfArguments!=4 || strcmp(signature.methodReturnType,@encode(id))
     || strcmp([signature getArgumentTypeAtIndex:2],@encode(CGPoint))
     || strcmp([signature getArgumentTypeAtIndex:3],@encode(unsigned int)))
   return @{@"error":@"Display-scoped AX hit test ABI unavailable"};
  CGPoint point=CGPointMake(x,y);
  switch(degrees) {
   case 90: point=CGPointMake(y,height-x); break;
   case 180: point=CGPointMake(width-x,height-y); break;
   case 270: point=CGPointMake(width-y,x); break;
  }
  // The axElement getter returns a borrowed reference owned by the hit.
  __attribute__((objc_precise_lifetime)) id hit=((id (*)(id,SEL,CGPoint,unsigned int))objc_msgSend)(cls,selector,point,displayID);
  if(!hit) return displayHitReport(pid,@{},x,y);
  Method getter=class_getInstanceMethod(object_getClass(hit),sel_registerName("axElement"));
  if(!getter || strcmp(method_getTypeEncoding(getter),"^{__AXUIElement=}16@0:8"))
   return @{@"error":@"AX hit element ABI unavailable"};
  CFTypeRef element=((CFTypeRef (*)(id,SEL))objc_msgSend)(hit,sel_registerName("axElement"));
  pid_t actualPID=0;
  if(!element || CFGetTypeID(element)!=f.elementTypeID() || f.getPid(element,&actualPID) || actualPID!=pid)
   return @{@"error":@"AX hit belongs to a different foreground process; retry"};
  if(f.setTimeout) f.setTimeout(element,0.25f);
  id box=copyHitAttribute(f,element,2003);
  CGRect frame=CGRectZero;
  if(!box || CFGetTypeID((__bridge CFTypeRef)box)!=f.valueTypeID()
     || !f.getValue((__bridge CFTypeRef)box,3,&frame)
     || !isfinite(frame.origin.x) || !isfinite(frame.origin.y)
     || !isfinite(frame.size.width) || !isfinite(frame.size.height))
   return @{@"error":@"AX hit frame unavailable"};
  CGPoint activation=CGPointMake(CGRectGetMidX(frame),CGRectGetMidY(frame));
  box=copyHitAttribute(f,element,2007);
  CGPoint candidate=CGPointZero;
  if(box && CFGetTypeID((__bridge CFTypeRef)box)==f.valueTypeID()
     && f.getValue((__bridge CFTypeRef)box,1,&candidate) && isfinite(candidate.x) && isfinite(candidate.y))
   activation=candidate;
  if(fixedSpace) {
   CGAffineTransform transform=CGAffineTransformIdentity;
   if(degrees==90) transform=CGAffineTransformMake(0,1,-1,0,height,0);
   if(degrees==180) transform=CGAffineTransformMake(-1,0,0,-1,width,height);
   if(degrees==270) transform=CGAffineTransformMake(0,-1,1,0,0,width);
   frame=CGRectApplyAffineTransform(frame,transform);
   activation=CGPointApplyAffineTransform(activation,transform);
  }
  id label=copyHitAttribute(f,element,2001),identifier=copyHitAttribute(f,element,5019);
  id value=copyHitAttribute(f,element,2006),rawTraits=copyHitAttribute(f,element,2004);
  uint64_t traits=[rawTraits respondsToSelector:@selector(unsignedLongLongValue)]?[rawTraits unsignedLongLongValue]:0;
  BOOL enabled=(traits & (1ull<<8))==0;
  BOOL clickable=enabled && frame.size.width>0 && frame.size.height>0
   && ((traits & ((1ull<<0)|(1ull<<1)|(1ull<<12))) || !(traits & (1ull<<6)));
  NSDictionary *node=@{
   @"label":[label isKindOfClass:NSString.class]?label:@"",
   @"identifier":[identifier isKindOfClass:NSString.class]?identifier:@"",
   @"value":[value isKindOfClass:NSString.class] || ([value isKindOfClass:NSNumber.class] && isfinite([value doubleValue]))?value:@"",
   @"role":traits & 1?@"button":(traits & (1ull<<6)?@"text":@"element"),
   @"traits":@(traits),
   @"enabled":@(enabled),
   @"clickable":@(clickable),
   @"visible":@(!CGRectIsEmpty(CGRectIntersection(frame,CGRectMake(0,0,sideways?height:width,sideways?width:height)))),
   @"x":@(activation.x),
   @"y":@(activation.y),
   @"frame":@{@"x":@(frame.origin.x),@"y":@(frame.origin.y),@"width":@(frame.size.width),@"height":@(frame.size.height)}
  };
  return displayHitReport(pid,node,x,y);
 } @catch(NSException *exception) {
  return @{@"error":exception.reason ?: exception.name};
 }
}

NSDictionary *vp_ax_display_element_at(
    int pid, unsigned int displayID, double x, double y, double width, double height, int degrees, bool fixedSpace) {
 // Let the existing icli entry point manage the AX switches and wait for a
 // cold target process to load its accessibility bundles on the first query.
 char *prepared=icli_ax_elements_json(pid,1);
 if(prepared) free(prepared);
 return vp_ax_display_hit_for_functions(
     vp_ax_load_functions(),NSClassFromString(@"AXUIElement"),pid,displayID,x,y,width,height,degrees,fixedSpace?YES:NO);
}
