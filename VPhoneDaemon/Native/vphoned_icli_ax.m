#import "vphoned_ax_alert.h"
#import "vphoned_ax_hierarchy.h"
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <math.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <stdlib.h>
#import <string.h>

// Symbols already linked through IcliKit / IcliPrivate; both return a malloc'd
// JSON string, or NULL. `shell` is the pid of the process that draws the
// system's alerts over the app; 0 leaves them out.
extern char *icli_ax_elements_json(int pid, int shell, int max_elements);
extern char *icli_ax_element_at_json(int pid, int shell, double x, double y);
extern int proc_pidpath(int pid, void *buffer, uint32_t buffersize);

typedef NSString * _Nullable (^VPAxForeignPIDResolver)(pid_t actualPID, NSString * _Nullable * _Nullable ownerBundleOut);

static NSString *takeJSON(char *json) {
 if(!json) return nil;
 NSString *text=[NSString stringWithUTF8String:json];
 free(json);
 return text;
}

NSString *vp_icli_ax_elements(int pid, int maxElements) {
 return takeJSON(icli_ax_elements_json(pid,0,maxElements));
}

NSString *vp_icli_ax_element_at(int pid, double x, double y) {
 return takeJSON(icli_ax_element_at_json(pid,0,x,y));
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

static NSDictionary *displayHitReport(
    int pid,
    NSDictionary *element,
    double x,
    double y,
    int foregroundPID,
    NSString *ownerBundle,
    NSString *ownerRelation) {
 NSMutableDictionary *report=[@{@"source":@"ax",@"pid":@(pid),@"element":element,@"x":@(x),@"y":@(y)} mutableCopy];
 if(foregroundPID>1 && foregroundPID!=pid) {
  report[@"foreground_pid"]=@(foregroundPID);
 }
 if(ownerBundle.length) {
  report[@"owner_bundle_id"]=ownerBundle;
 }
 if(ownerRelation.length) {
  report[@"owner_relation"]=ownerRelation;
 }
 return report.copy;
}

static NSString * _Nullable bundleForPID(pid_t pid, id _Nullable handle) {
 if(handle) {
  SEL bundleSel=sel_registerName("bundle");
  if([handle respondsToSelector:bundleSel]) {
   id bundle=((id (*)(id,SEL))objc_msgSend)(handle,bundleSel);
   SEL idSel=sel_registerName("identifier");
   if(bundle && [bundle respondsToSelector:idSel]) {
    id ident=((id (*)(id,SEL))objc_msgSend)(bundle,idSel);
    if([ident isKindOfClass:NSString.class] && [ident length]) return ident;
   }
  }
  SEL identSel=sel_registerName("identity");
  if([handle respondsToSelector:identSel]) {
   id identity=((id (*)(id,SEL))objc_msgSend)(handle,identSel);
   for(NSString *selName in @[@"embeddedApplicationIdentifier",@"xpcServiceIdentifier"]) {
    SEL s=sel_registerName(selName.UTF8String);
    if(identity && [identity respondsToSelector:s]) {
     id ident=((id (*)(id,SEL))objc_msgSend)(identity,s);
     if([ident isKindOfClass:NSString.class] && [ident length]) return ident;
    }
   }
  }
 }
 char path[4096]={0};
 if(proc_pidpath(pid,path,sizeof(path))>0) {
  NSString *full=@(path);
  if([full hasSuffix:@"/SpringBoard.app/SpringBoard"]) return @"com.apple.springboard";
  if([full hasSuffix:@"/UserNotificationCenter"]) return @"com.apple.UserNotificationCenter";
  return full.lastPathComponent;
 }
 return nil;
}

static NSString * _Nullable liveResolveForeignPID(
    VPAxFunctions f,
    pid_t expectedPID,
    pid_t actualPID,
    NSString * _Nullable * _Nullable ownerBundleOut) {
 static dispatch_once_t once;
 dispatch_once(&once,^{
  dlopen("/System/Library/PrivateFrameworks/RunningBoardServices.framework/RunningBoardServices",RTLD_NOW);
 });
 id handle=nil;
 Class idClass=NSClassFromString(@"RBSProcessIdentifier");
 Class handleClass=NSClassFromString(@"RBSProcessHandle");
 SEL idWithPid=sel_registerName("identifierWithPid:");
 SEL handleForId=sel_registerName("handleForIdentifier:error:");
 if(idClass && handleClass && [idClass respondsToSelector:idWithPid] && [handleClass respondsToSelector:handleForId]) {
  id procId=((id (*)(id,SEL,pid_t))objc_msgSend)(idClass,idWithPid,actualPID);
  if(procId) {
   NSError *err=nil;
   handle=((id (*)(id,SEL,id,NSError **))objc_msgSend)(handleClass,handleForId,procId,&err);
  }
 }
 NSString *bundle=bundleForPID(actualPID,handle);
 if(ownerBundleOut) *ownerBundleOut=bundle;

 // 1. Admit hosted remote views / XPC extensions (WKWebView WebContent, SFSafariViewController,
 //    PHPicker, Share Sheets, Home Screen Widgets) whose RunningBoard host chain reaches expectedPID.
 id cursor=handle;
 SEL hostSel=sel_registerName("hostProcess");
 SEL pidSel=sel_registerName("pid");
 for(int hop=0; hop<4 && cursor && [cursor respondsToSelector:hostSel]; ++hop) {
  id host=((id (*)(id,SEL))objc_msgSend)(cursor,hostSel);
  if(!host || host==cursor) break;
  if([host respondsToSelector:pidSel]) {
   pid_t hostPID=((pid_t (*)(id,SEL))objc_msgSend)(host,pidSel);
   if(hostPID==expectedPID) return @"hosted_child";
  }
  cursor=host;
 }

 // 2. Admit SpringBoard / UserNotificationCenter hits only when an active system alert is visible.
 if([bundle isEqualToString:@"com.apple.springboard"] || [bundle isEqualToString:@"com.apple.UserNotificationCenter"]) {
  VPAxElementFunctions ef={0};
  ef.ax=f;
  if(vp_ax_has_active_alert_for_functions(ef,actualPID,bundle,expectedPID)) {
   return @"system_alert";
  }
 }
 return nil;
}

NSDictionary *vp_ax_display_hit_for_functions_with_foreign(
    VPAxFunctions f, Class cls, int pid, unsigned int displayID,
    double x, double y, double width, double height, int degrees, BOOL fixedSpace,
    VPAxForeignPIDResolver _Nullable resolveForeignPID) {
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
  if(!hit) return displayHitReport(pid,@{},x,y,pid,nil,nil);
  Method getter=class_getInstanceMethod(object_getClass(hit),sel_registerName("axElement"));
  if(!getter || strcmp(method_getTypeEncoding(getter),"^{__AXUIElement=}16@0:8"))
   return @{@"error":@"AX hit element ABI unavailable"};
  CFTypeRef element=((CFTypeRef (*)(id,SEL))objc_msgSend)(hit,sel_registerName("axElement"));
  pid_t actualPID=0;
  if(!element || CFGetTypeID(element)!=f.elementTypeID() || f.getPid(element,&actualPID))
   return @{@"error":@"AX hit belongs to a different foreground process; retry"};
  NSString *ownerBundle=nil;
  NSString *ownerRelation=nil;
  if(actualPID!=pid) {
   if(resolveForeignPID) ownerRelation=resolveForeignPID(actualPID,&ownerBundle);
   if(!ownerRelation.length) {
    NSString *msg=ownerBundle.length
     ?[NSString stringWithFormat:@"AX hit belongs to process %d (%@) instead of foreground process %d; retry",actualPID,ownerBundle,pid]
     :[NSString stringWithFormat:@"AX hit belongs to process %d instead of foreground process %d; retry",actualPID,pid];
    return @{@"error":msg};
   }
  }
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
  BOOL effectiveFixed=fixedSpace || [ownerBundle isEqualToString:@"com.apple.springboard"];
  if(effectiveFixed) {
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
  return displayHitReport(actualPID,node,x,y,pid,ownerBundle,ownerRelation);
 } @catch(NSException *exception) {
  return @{@"error":exception.reason ?: exception.name};
 }
}

NSDictionary *vp_ax_display_hit_for_functions(
    VPAxFunctions f, Class cls, int pid, unsigned int displayID,
    double x, double y, double width, double height, int degrees, BOOL fixedSpace) {
 return vp_ax_display_hit_for_functions_with_foreign(
     f,cls,pid,displayID,x,y,width,height,degrees,fixedSpace,nil);
}

NSDictionary *vp_ax_display_element_at(
    int pid, unsigned int displayID, double x, double y, double width, double height, int degrees, bool fixedSpace) {
 // Let the existing icli entry point manage the AX switches and wait for a
 // cold target process to load its accessibility bundles on the first query.
 char *prepared=icli_ax_elements_json(pid,0,1);
 if(prepared) free(prepared);
 VPAxFunctions f=vp_ax_load_functions();
 return vp_ax_display_hit_for_functions_with_foreign(
     f,NSClassFromString(@"AXUIElement"),pid,displayID,x,y,width,height,degrees,fixedSpace?YES:NO,
     ^NSString *(pid_t actualPID, NSString * _Nullable * _Nullable ownerBundleOut) {
      return liveResolveForeignPID(f,(pid_t)pid,actualPID,ownerBundleOut);
     });
}
