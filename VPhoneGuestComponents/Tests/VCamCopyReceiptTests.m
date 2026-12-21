// Exercise the publisher, the frame copy and the receipt reader on one native raster.
#import <Foundation/Foundation.h>
#import "../VCamCaptured/VCamFrameProtocol.h"
static NSString *observePath, *frontObservePath;
#undef VPHONE_VCAM_FRONT_OBSERVE_SHM_PATH
#define VPHONE_VCAM_FRONT_OBSERVE_SHM_PATH (frontObservePath.fileSystemRepresentation)
#undef VPHONE_VCAM_OBSERVE_SHM_PATH
#define VPHONE_VCAM_OBSERVE_SHM_PATH (observePath.fileSystemRepresentation)
#import "../../VPhoneDaemon/Native/vphoned_vcam.m"
#import "../VCamCaptured/Frames/VCamFrameReceiver.m"

void vcc_log(NSString *format, ...) { (void)format; }
int vp_vsock_listen(uint32_t port, int backlog) { (void)port; (void)backlog; return -1; }

int main(void) {
  @autoreleasepool {
    NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    NSFileManager *files = NSFileManager.defaultManager;
    NSCAssert([files createDirectoryAtPath:directory withIntermediateDirectories:NO attributes:nil error:nil],
              @"create receipt fixture directory");
    observePath = [directory stringByAppendingPathComponent:@"observe.shm"];
    NSCAssert([vp_vcam_status(@{})[@"vphoned_published_frame_index"] intValue] == 0, @"initially unpublished");

    frontObservePath = [directory stringByAppendingPathComponent:@"front-observe.shm"];
    uint8_t *front = calloc(1, VPHONE_VCAM_SHM_HEADER_SIZE + 4);
    atomic_store(&s_shm_base[VPHONE_VCAM_CAMERA_FRONT], front);
    vcc_receivers[VPHONE_VCAM_CAMERA_FRONT].shm_base = front;
    uint8_t *frame = calloc(1, VPHONE_VCAM_SHM_HEADER_SIZE + 4);
    atomic_store(&s_shm_base[VPHONE_VCAM_CAMERA_BACK], frame);
    vcc_receivers[VPHONE_VCAM_CAMERA_BACK].shm_base = frame;
    atomic_store(&s_publisher_started_at_ns, vvc_mono_ns());
    uint8_t pixels[] = {12, 34, 56, 255}, identifier[16];
    // Advance Front independently before the broadcast presentations.
    uint8_t ordinaryID[16] = {0};
    publish_frame(VPHONE_VCAM_CAMERA_FRONT, 1, 1, 4, kCVPixelFormatType_32BGRA, 0, "", ordinaryID, pixels, sizeof(pixels));
    NSCAssert(vcc_shm_read_latest(VPHONE_VCAM_CAMERA_FRONT), @"copy ordinary front frame");
    NSUUID *first = NSUUID.UUID;
    [first getUUIDBytes:identifier];
    publish_frame(VPHONE_VCAM_CAMERA_BACK, 1, 1, 4, kCVPixelFormatType_32BGRA, 1, "reused", identifier, pixels, sizeof(pixels));
    NSCAssert([vp_vcam_status(@{})[@"libvcam_observed_frame_index"] intValue] == 0, @"publication alone is insufficient");
    NSCAssert(vcc_shm_read_latest(VPHONE_VCAM_CAMERA_BACK) &&
              !memcmp(vcc_latest_frame[VPHONE_VCAM_CAMERA_BACK].pixels, pixels, sizeof(pixels)), @"pixel copy");
    NSCAssert([vp_vcam_status(@{})[@"libvcam_observed_frame_index"] intValue] == 0, @"back alone cannot confirm both cameras");
    publish_frame(VPHONE_VCAM_CAMERA_FRONT, 1, 1, 4, kCVPixelFormatType_32BGRA, 1, "reused", identifier, pixels, sizeof(pixels));
    NSCAssert(vcc_shm_read_latest(VPHONE_VCAM_CAMERA_FRONT), @"copy front");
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
    publish_frame(VPHONE_VCAM_CAMERA_FRONT, 1, 1, 4, kCVPixelFormatType_32BGRA, 2, "reused", identifier, pixels, sizeof(pixels));
    NSCAssert([vp_vcam_status(@{})[@"libvcam_observed_frame_index"] intValue] == 0, @"prior front copy cannot confirm replacement");
    NSCAssert(vcc_shm_read_latest(VPHONE_VCAM_CAMERA_FRONT), @"front copied replacement");
    receipt = vp_vcam_status(@{});
    NSCAssert([receipt[@"presentation_id"] isEqual:second.UUIDString] &&
              [receipt[@"libvcam_observed_frame_index"] intValue] == 2, @"replacement confirmed");
    NSUUID *third = NSUUID.UUID;
    [third getUUIDBytes:identifier];
    for (int cam = 0; cam < VPHONE_VCAM_CAMERA_COUNT; cam++) {
      publish_frame(cam, 1, 1, 4, kCVPixelFormatType_32BGRA, 3, "reused", identifier, pixels, sizeof(pixels));
    }
    NSCAssert(vcc_shm_read_latest(VPHONE_VCAM_CAMERA_FRONT), @"front copied first");
    NSCAssert([vp_vcam_status(@{})[@"libvcam_observed_frame_index"] intValue] == 0, @"front alone cannot confirm replacement");
    NSCAssert(vcc_shm_read_latest(VPHONE_VCAM_CAMERA_BACK), @"back copied last");
    NSCAssert([vp_vcam_status(@{})[@"libvcam_observed_frame_index"] intValue] == 3, @"receipt uses the back sequence");
    for (int cam = 0; cam < VPHONE_VCAM_CAMERA_COUNT; cam++) {
      munmap(vcc_observe_base[cam], VPHONE_VCAM_OBSERVE_SHM_SIZE);
    }
    NSData *frontRecord = [NSData dataWithContentsOfFile:frontObservePath];
    NSCAssert(truncate(frontObservePath.fileSystemRepresentation, 1) == 0, @"truncate front record");
    NSCAssert([vp_vcam_status(@{})[@"libvcam_observed_frame_index"] intValue] == 0, @"incomplete front record is unconfirmed");
    NSCAssert([frontRecord writeToFile:frontObservePath atomically:NO], @"restore front record");
    NSCAssert(truncate(observePath.fileSystemRepresentation, 1) == 0, @"truncate fixture");
    NSCAssert([vp_vcam_status(@{})[@"libvcam_observed_frame_index"] intValue] == 0, @"incomplete record is unconfirmed");
    [files removeItemAtPath:directory error:nil];
    free(front);
    free(frame);
    puts("Camera publication, pixel copy, presentation replacement and incomplete receipt checks passed");
  }
}
