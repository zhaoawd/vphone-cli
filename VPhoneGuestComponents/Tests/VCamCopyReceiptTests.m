// Exercise the publisher, the frame copy and the receipt reader on one native raster.
#import <Foundation/Foundation.h>
#import "../VCamCaptured/VCamFrameProtocol.h"
static NSString *observePath;
#undef VPHONE_VCAM_OBSERVE_SHM_PATH
#define VPHONE_VCAM_OBSERVE_SHM_PATH (observePath.fileSystemRepresentation)
#import "../../VPhoneDaemon/Native/vphoned_vcam.m"
#import "../VCamCaptured/Frames/VCamFrameReceiver.m"

void vcc_log(NSString *format, ...) { (void)format; }

int main(void) {
  @autoreleasepool {
    NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    NSFileManager *files = NSFileManager.defaultManager;
    NSCAssert([files createDirectoryAtPath:directory withIntermediateDirectories:NO attributes:nil error:nil],
              @"create receipt fixture directory");
    observePath = [directory stringByAppendingPathComponent:@"observe.shm"];
    NSCAssert([vp_vcam_status(@{})[@"vphoned_published_frame_index"] intValue] == 0, @"initially unpublished");

    uint8_t *frame = calloc(1, VPHONE_VCAM_SHM_HEADER_SIZE + 4);
    atomic_store(&s_shm_base[VPHONE_VCAM_CAMERA_BACK], frame);
    vcc_receivers[VPHONE_VCAM_CAMERA_BACK].shm_base = frame;
    atomic_store(&s_publisher_started_at_ns, vvc_mono_ns());
    uint8_t pixels[] = {12, 34, 56, 255}, identifier[16];
    NSUUID *first = NSUUID.UUID;
    [first getUUIDBytes:identifier];
    publish_frame(VPHONE_VCAM_CAMERA_BACK, 1, 1, 4, kCVPixelFormatType_32BGRA, 1, "reused", identifier, pixels, sizeof(pixels));
    NSCAssert([vp_vcam_status(@{})[@"libvcam_observed_frame_index"] intValue] == 0, @"publication alone is insufficient");
    NSCAssert(vcc_shm_read_latest(VPHONE_VCAM_CAMERA_BACK) &&
              !memcmp(vcc_latest_frame[VPHONE_VCAM_CAMERA_BACK].pixels, pixels, sizeof(pixels)), @"pixel copy");
    NSDictionary *receipt = vp_vcam_status(@{});
    NSCAssert([receipt[@"generation"] isEqual:@"reused"] && [receipt[@"presentation_id"] isEqual:first.UUIDString], @"source binding");
    NSCAssert([receipt[@"libvcam_observed_frame_index"] intValue] == 1 &&
              [receipt[@"vphoned_published_frame_index"] intValue] == 1 &&
              [receipt[@"libvcam_observed_at_ns"] unsignedLongLongValue] > 0 &&
              [receipt[@"vphoned_published_at_ns"] unsignedLongLongValue] > 0, @"copy confirmed");

    NSUUID *second = NSUUID.UUID;
    [second getUUIDBytes:identifier];
    publish_frame(VPHONE_VCAM_CAMERA_BACK, 1, 1, 4, kCVPixelFormatType_32BGRA, 2, "reused", identifier, pixels, sizeof(pixels));
    NSCAssert([vp_vcam_status(@{})[@"libvcam_observed_frame_index"] intValue] == 0, @"old presentation cannot confirm replacement");
    NSCAssert(vcc_shm_read_latest(VPHONE_VCAM_CAMERA_BACK), @"copy replacement");
    receipt = vp_vcam_status(@{});
    NSCAssert([receipt[@"presentation_id"] isEqual:second.UUIDString] &&
              [receipt[@"libvcam_observed_frame_index"] intValue] == 2, @"replacement confirmed");
    munmap(vcc_observe_base, VPHONE_VCAM_OBSERVE_SHM_SIZE);
    NSCAssert(truncate(observePath.fileSystemRepresentation, 1) == 0, @"truncate fixture");
    NSCAssert([vp_vcam_status(@{})[@"libvcam_observed_frame_index"] intValue] == 0, @"incomplete record is unconfirmed");
    [files removeItemAtPath:directory error:nil];
    free(frame);
    puts("Camera publication, pixel copy, presentation replacement and incomplete receipt checks passed");
  }
}
