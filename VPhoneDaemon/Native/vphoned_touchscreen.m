#import "Include/VphonedNative.h"

#include <TargetConditionals.h>
#include <dlfcn.h>
#include <unistd.h>

#if !TARGET_OS_TV
// backboardd needs a main touchscreen to route injected digitizer events.
// AppleVirtIOInput publishes the Hypervisor device as a mouse. The iOS 16
// lab also lacks a working USB driver. Keep a touchscreen service alive for
// these guests. It sends no reports of its own.
static CFTypeRef gTouchscreen;
static const uint8_t touchscreenDescriptor[] = {
    0x05, 0x0d, 0x09, 0x04, 0xa1, 0x01, 0x85, 0x01, // Touchscreen, report 1.
    0x09, 0x22, 0xa1, 0x02,                         // Finger.
    0x09, 0x42, 0x09, 0x32, 0x15, 0x00, 0x25, 0x01,
    0x75, 0x01, 0x95, 0x02, 0x81, 0x02,             // Tip switch and range.
    0x75, 0x06, 0x95, 0x01, 0x81, 0x03,             // Padding.
    0x09, 0x51, 0x15, 0x00, 0x25, 0x7f,
    0x75, 0x08, 0x95, 0x01, 0x81, 0x02,             // Contact identifier.
    0x05, 0x01, 0x09, 0x30, 0x09, 0x31,
    0x15, 0x00, 0x26, 0xff, 0x7f,
    0x75, 0x10, 0x95, 0x02, 0x81, 0x02, 0xc0,       // Absolute X and Y.
    0x05, 0x0d, 0x09, 0x54, 0x15, 0x00, 0x25, 0x01,
    0x75, 0x08, 0x95, 0x01, 0x81, 0x02, 0xc0,       // Contact count.
};

typedef NS_ENUM(NSInteger, VPTouchscreenAction) {
    VPWaitForInput,
    VPHasTouchscreen,
    VPRegisterTouchscreen,
};

// A PV=3 guest can still be waiting for its USB driver at worker startup.
// A missing digitizer alone does not identify a Hypervisor guest.
static VPTouchscreenAction touchscreen_action(NSArray<NSDictionary *> *services, BOOL legacyLab) {
    BOOL virtioMouse = NO;
    for (NSDictionary *service in services) {
        NSNumber *page = service[@"PrimaryUsagePage"], *usage = service[@"PrimaryUsage"];
        if ([@13 isEqual:page] && [@4 isEqual:usage]) return VPHasTouchscreen;
        if ([@1 isEqual:page] && [@2 isEqual:usage] && [@"VirtIO Multi-Touch" isEqual:service[@"Product"]])
            virtioMouse = YES;
    }
    return legacyLab || virtioMouse ? VPRegisterTouchscreen : VPWaitForInput;
}

static void register_touchscreen(BOOL legacyLab) {
    void *ioKit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW);
    void *(*createDevice)(CFAllocatorRef, CFDictionaryRef) = ioKit ? dlsym(ioKit, "IOHIDUserDeviceCreate") : NULL;
    if (!createDevice) return;
    NSString *product = legacyLab ? @"vphone iOS 16 lab touchscreen" : @"vphone touchscreen";
    NSDictionary *properties = @{
        @"ReportDescriptor": [NSData dataWithBytes:touchscreenDescriptor length:sizeof(touchscreenDescriptor)],
        @"VendorID": @0x05ac, @"ProductID": @0x7651,
        @"Product": product,
        @"SerialNumber": [NSString stringWithFormat:@"%d", getpid()],
        @"Transport": @"USB", @"PrimaryUsagePage": @13, @"PrimaryUsage": @4,
        @"Built-In": @YES, @"DisplayIntegrated": @YES,
    };
    gTouchscreen = createDevice(kCFAllocatorDefault, (__bridge CFDictionaryRef)properties);
    NSLog(@"vphoned: %@ %@", product, gTouchscreen ? @"registered" : @"unavailable");
}

// DriverKit can publish the input service after the worker starts. Observe
// service arrivals until the first conclusive inventory, even on slow boots.
static dispatch_queue_t inputQueue;
static void *inputMonitor;
static void (*unschedule)(void *, dispatch_queue_t);

static void check_input_services(void) {
    if (!inputMonitor) return;
    NSDictionary *devices = vp_hid_input_devices();
    VPTouchscreenAction action = touchscreen_action(devices[@"services"], NO);
    if (action == VPWaitForInput) return;
    unschedule(inputMonitor, inputQueue);
    CFRelease(inputMonitor);
    inputMonitor = NULL;
    if (action == VPRegisterTouchscreen) register_touchscreen(NO);
}

static void input_service_added(void *target, void *refcon, void *sender, void *service) {
    (void)target; (void)refcon; (void)sender; (void)service;
    // Unschedule only after returning from the HID callback.
    dispatch_async(inputQueue, ^{ check_input_services(); });
}

static void observe_input_services(void) {
    void *ioKit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW);
    if (!ioKit) return;
    void *(*create)(CFAllocatorRef, int, CFDictionaryRef) = dlsym(ioKit, "IOHIDEventSystemClientCreateWithType");
    void (*observe)(void *, typeof(&input_service_added), void *, void *) =
        dlsym(ioKit, "IOHIDEventSystemClientRegisterDeviceMatchingCallback");
    void (*schedule)(void *, dispatch_queue_t) = dlsym(ioKit, "IOHIDEventSystemClientScheduleWithDispatchQueue");
    unschedule = dlsym(ioKit, "IOHIDEventSystemClientUnscheduleFromDispatchQueue");
    if (!create || !observe || !schedule || !unschedule) return;
    inputMonitor = create(kCFAllocatorDefault, 1 /* monitor */, NULL);
    if (!inputMonitor) return;
    inputQueue = dispatch_queue_create("com.vphone.vphoned.touchscreen", DISPATCH_QUEUE_SERIAL);
    observe(inputMonitor, input_service_added, NULL, NULL);
    schedule(inputMonitor, inputQueue);
    // Recheck after scheduling to cover devices published during setup.
    dispatch_async(inputQueue, ^{ check_input_services(); });
}
#endif

void vp_touchscreen_start(void) {
#if !TARGET_OS_TV
    // The watchOS worker is a retagged iOS binary.
    NSString *product = [NSDictionary dictionaryWithContentsOfFile:@"/System/Library/CoreServices/SystemVersion.plist"][@"ProductName"];
    if (![product isEqualToString:@"iPhone OS"]) return;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSOperatingSystemVersion version = NSProcessInfo.processInfo.operatingSystemVersion;
        BOOL legacyLab = version.majorVersion == 16 && version.minorVersion == 6 &&
            access("/usr/lib/vphone-ios16-touchscreen", F_OK) == 0;
        NSDictionary *devices = vp_hid_input_devices();
        if (![devices[@"available"] boolValue]) return;
        switch (touchscreen_action(devices[@"services"], legacyLab)) {
            case VPHasTouchscreen: break;
            case VPRegisterTouchscreen: register_touchscreen(legacyLab); break;
            case VPWaitForInput: observe_input_services(); break;
        }
    });
#endif
}
