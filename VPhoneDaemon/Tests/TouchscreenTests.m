#import <Foundation/Foundation.h>
#include <assert.h>
#include "../Native/vphoned_touchscreen.m"

// The live test exercises IOHIDUserDeviceCreate on the guest only.
static NSArray *inventory;
NSDictionary<NSString *, id> *vp_hid_input_devices(void) {
    return @{@"available": @YES, @"services": inventory};
}

static unsigned stopped;
static void stop_observing(void *monitor, dispatch_queue_t queue) {
    assert(monitor == inputMonitor && queue == inputQueue);
    stopped++;
}

int main(void) {
    @autoreleasepool {
        NSDictionary *mouse = @{@"PrimaryUsagePage": @1, @"PrimaryUsage": @2, @"Product": @"USB Mouse"};
        NSDictionary *virtio = @{@"PrimaryUsagePage": @1, @"PrimaryUsage": @2, @"Product": @"VirtIO Multi-Touch"};
        NSDictionary *usb = @{@"PrimaryUsagePage": @13, @"PrimaryUsage": @4};
        assert(touchscreen_action(@[], NO) == VPWaitForInput);
        assert(touchscreen_action(@[mouse], NO) == VPWaitForInput);
        assert(touchscreen_action(@[virtio], NO) == VPRegisterTouchscreen);
        assert(touchscreen_action(@[virtio, usb], NO) == VPHasTouchscreen);
        assert(touchscreen_action(@[usb, virtio], NO) == VPHasTouchscreen);
        assert(touchscreen_action(@[], YES) == VPRegisterTouchscreen);
        assert(touchscreen_action(@[usb], YES) == VPHasTouchscreen);

        // PV=3 can start with no touchscreen, then publish it later. Multiple
        // queued device callbacks must only release the observer once.
        inputQueue = dispatch_queue_create("test.touchscreen", DISPATCH_QUEUE_SERIAL);
        inputMonitor = (void *)CFDictionaryCreateMutable(NULL, 0, NULL, NULL);
        unschedule = stop_observing;
        inventory = @[mouse];
        check_input_services();
        assert(inputMonitor && !gTouchscreen && !stopped);
        inventory = @[mouse, usb];
        input_service_added(NULL, NULL, NULL, NULL);
        input_service_added(NULL, NULL, NULL, NULL);
        dispatch_sync(inputQueue, ^{});
        assert(!inputMonitor && !gTouchscreen && stopped == 1);
        puts("HID touchscreen selection and delayed USB registration passed");
    }
}
