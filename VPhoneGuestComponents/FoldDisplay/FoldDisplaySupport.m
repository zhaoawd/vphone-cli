// The log, the inner display's name, and the KVC and ivar readers every
// section reads backboardd, SpringBoard and FrontBoard objects through.

#import "FoldDisplayPrivate.h"
#include <stdio.h>
#include <sys/stat.h>
#include <time.h>

NSString *const vpInnerDisplayName = @"VPhone Duo Inner";
const char *const vpInnerPagesNotification = "com.vphone.folddisplay.inner-pages";
const char *const vpPanelDarkNotification = "com.vphone.folddisplay.panel-dark";

void vpFoldDisplayLog(NSString *line) {
    int fd = open("/var/mobile/Library/Caches/vphone-folddisplay.log", O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0666);
    if (fd < 0)
        return;
    // backboardd runs as root while SpringBoard runs as mobile; keep the log
    // world-writable so root creation never silences SpringBoard.
    fchmod(fd, 0666);
    // Epoch seconds to the millisecond so fold events within one second align
    // cleanly with recordings.
    const char *bytes = line.UTF8String;
    if (bytes)
        dprintf(fd, "%.3f %s\n", NSDate.date.timeIntervalSince1970, bytes);
    close(fd);
}

id vpReadObject(id object, const char *name) {
    SEL selector = sel_registerName(name);
    NSMethodSignature *signature = [object methodSignatureForSelector:selector];
    if (!signature || signature.numberOfArguments != 2 || signature.methodReturnType[0] != '@') return nil;
    return ((id (*)(id, SEL))objc_msgSend)(object, selector);
}

id vpReadObjectIvar(id object, const char *name) {
    Ivar ivar = class_getInstanceVariable(object_getClass(object), name);
    const char *type = ivar ? ivar_getTypeEncoding(ivar) : NULL;
    return type && type[0] == '@' ? object_getIvar(object, ivar) : nil;
}
