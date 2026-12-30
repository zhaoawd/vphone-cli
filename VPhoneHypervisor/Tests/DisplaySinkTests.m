#import "../vphone_hv_embed.h"
#import "../vphone_hv_frame.h"
#import "../vphone_hv_main_internal.h"

#import <CoreFoundation/CoreFoundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#import <stdlib.h>
#import <string.h>
#import <unistd.h>

#define CHECK(x) do { \
    if (!(x)) { \
        fprintf(stderr, "DisplaySinkTests FAILED at %s:%d: %s\n", __FILE__, __LINE__, #x); \
        exit(1); \
    } \
} while (0)

typedef struct {
    uint32_t count;
    uint32_t last_w;
    uint32_t last_h;
    uint64_t last_epoch;
} mode_cb_state_t;

static void record_mode_cb(uint32_t w, uint32_t h, uint64_t epoch, void *ctx) {
    mode_cb_state_t *st = (mode_cb_state_t *)ctx;
    st->count += 1U;
    st->last_w = w;
    st->last_h = h;
    st->last_epoch = epoch;
}

static bool has_iosurface_support(void) {
    NSDictionary *props = @{
        (id)kIOSurfaceWidth: @4,
        (id)kIOSurfaceHeight: @4,
        (id)kIOSurfaceBytesPerElement: @4,
        (id)kIOSurfaceBytesPerRow: @64,
        (id)kIOSurfacePixelFormat: @((uint32_t)'BGRA'),
    };
    IOSurfaceRef probe = IOSurfaceCreate((__bridge CFDictionaryRef)props);
    if (probe) {
        CFRelease(probe);
        return true;
    }
    return false;
}

static void drain_main_queue(void) {
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.02, false);
}

static void test_headless_cpu_sink_and_epoch_fencing(void) {
    vphone_display_sink_t *sink = vphone_display_sink_create_headless_cpu(1125U, 2436U);
    CHECK(sink != NULL);
    CHECK(vphone_display_sink_epoch(sink) == 1ULL);
    CHECK(vphone_display_sink_is_powered(sink));
    CHECK(vphone_display_sink_frame_count(sink) == 0ULL);
    CHECK(vphone_display_sink_first_frame_ticks(sink) == 0ULL);

    uint32_t w = 0, h = 0;
    vphone_display_sink_get_display_size(sink, &w, &h);
    CHECK(w == 1125U && h == 2436U);

    mode_cb_state_t mode_state = {0};
    vphone_display_sink_set_mode_callback(sink, record_mode_cb, &mode_state);

    /* Reject malformed inputs and wrong epoch (0 != 1). */
    uint8_t small[64] = {0};
    CHECK(!vphone_display_sink_submit_bgra8(sink, small, sizeof(small), 79U, 19U, 320U, 1ULL));
    CHECK(vphone_display_sink_rejected_frames(sink) == 1ULL);

    const uint32_t fw = 79U, fh = 19U, fstride = 320U;
    size_t fbytes = (size_t)fstride * (size_t)fh;
    uint8_t *buf = calloc(1, fbytes);
    CHECK(buf != NULL);
    for (uint32_t y = 0; y < fh; y++) {
        for (uint32_t x = 0; x < fw; x++) {
            size_t off = (size_t)y * fstride + (size_t)x * 4U;
            buf[off + 0] = (uint8_t)(x + 11U);
            buf[off + 1] = (uint8_t)(y + 22U);
            buf[off + 2] = 0x99U;
            buf[off + 3] = 0xFFU;
        }
    }

    CHECK(!vphone_display_sink_submit_bgra8(sink, buf, fbytes, fw, fh, fstride, 0ULL));
    CHECK(vphone_display_sink_rejected_frames(sink) == 2ULL);
    CHECK(vphone_display_sink_frame_count(sink) == 0ULL);

    /* Hidden window still retains and exports frames. */
    vphone_display_sink_set_ui_visible(sink, false);
    CHECK(!vphone_display_sink_is_ui_visible(sink));
    CHECK(vphone_display_sink_submit_bgra8(sink, buf, fbytes, fw, fh, fstride, 1ULL));
    CHECK(vphone_display_sink_frame_count(sink) == 1ULL);
    CHECK(vphone_display_sink_first_frame_ticks(sink) != 0ULL);
    drain_main_queue();
    CHECK(mode_state.count == 1U && mode_state.last_w == fw && mode_state.last_h == fh && mode_state.last_epoch == 1ULL);

    if (has_iosurface_support()) {
        IOSurfaceRef held[4] = {NULL};
        for (unsigned i = 0; i < 4; i++) {
            buf[0] = (uint8_t)(0x40U + i);
            if (i > 0) CHECK(vphone_display_sink_submit_bgra8(sink, buf, fbytes, fw, fh, fstride, 1ULL));
            held[i] = vphone_display_sink_copy_iosurface(sink);
            CHECK(held[i] != NULL);
            CHECK(IOSurfaceGetWidth(held[i]) == fw && IOSurfaceGetHeight(held[i]) == fh);
            CHECK(IOSurfaceGetBytesPerRow(held[i]) == ((fw * 4U + 63U) & ~63U));
        }
        /* Every concurrently retained export must preserve its own snapshot bytes. */
        for (unsigned i = 0; i < 4; i++) {
            for (unsigned j = i + 1; j < 4; j++) {
                CHECK(IOSurfaceGetID(held[i]) != IOSurfaceGetID(held[j]));
            }
            CHECK(IOSurfaceLock(held[i], kIOSurfaceLockReadOnly, NULL) == kIOReturnSuccess);
            const uint8_t *p = (const uint8_t *)IOSurfaceGetBaseAddress(held[i]);
            uint8_t expected0 = (i == 0) ? 11U : (uint8_t)(0x40U + i);
            CHECK(p[0] == expected0 && p[1] == 22U && p[2] == 0x99U && p[3] == 0xFFU);
            IOSurfaceUnlock(held[i], kIOSurfaceLockReadOnly, NULL);
            CFRelease(held[i]);
        }
    } else {
        for (unsigned i = 1; i < 4; i++) {
            buf[0] = (uint8_t)(0x40U + i);
            CHECK(vphone_display_sink_submit_bgra8(sink, buf, fbytes, fw, fh, fstride, 1ULL));
        }
        CHECK(vphone_display_sink_frame_count(sink) == 4ULL);
    }

    /* Reset before main queue drains suppresses stale mode-change callback. */
    const uint32_t w2 = 81U, h2 = 23U, s2 = 324U;
    uint8_t *buf2 = calloc(1, (size_t)s2 * h2);
    CHECK(buf2 != NULL);
    buf2[0] = 0xAAU; buf2[1] = 0xBBU; buf2[2] = 0xCCU; buf2[3] = 0xFFU;
    CHECK(vphone_display_sink_submit_bgra8(sink, buf2, (size_t)s2 * h2, w2, h2, s2, 1ULL));
    uint64_t next_epoch = vphone_display_sink_advance_epoch(sink, false);
    CHECK(next_epoch == 2ULL);
    drain_main_queue();
    CHECK(mode_state.count == 1U); /* Stale epoch=1 resize callback invalidated! */

    /* Stale epoch=1 submission after reset is rejected; active frame remains intact. */
    buf2[0] = 0x11U;
    CHECK(!vphone_display_sink_submit_bgra8(sink, buf2, (size_t)s2 * h2, w2, h2, s2, 1ULL));
    CHECK(vphone_display_sink_rejected_frames(sink) == 3ULL);
    CGImageRef img = vphone_display_sink_copy_cgimage(sink);
    CHECK(img != NULL);
    CHECK(CGImageGetWidth(img) == w2 && CGImageGetHeight(img) == h2);
    CGImageRelease(img);

    /* Power-off rejects even matching epoch=2 submissions. */
    vphone_display_sink_set_powered(sink, false);
    CHECK(!vphone_display_sink_is_powered(sink));
    CHECK(!vphone_display_sink_submit_bgra8(sink, buf2, (size_t)s2 * h2, w2, h2, s2, 2ULL));
    CHECK(vphone_display_sink_rejected_frames(sink) == 4ULL);
    vphone_display_sink_set_powered(sink, true);
    CHECK(vphone_display_sink_submit_bgra8(sink, buf2, (size_t)s2 * h2, w2, h2, s2, 2ULL));

    /* PNG export verification. */
    NSString *pngPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
                         [NSString stringWithFormat:@"vphone-sink-%@.png", NSUUID.UUID.UUIDString]];
    CHECK(vphone_display_sink_save_png(sink, pngPath.UTF8String) == 0);
    NSData *pngData = [NSData dataWithContentsOfFile:pngPath];
    CHECK(pngData.length > 32U);
    [[NSFileManager defaultManager] removeItemAtPath:pngPath error:nil];

    free(buf);
    free(buf2);
    vphone_display_sink_destroy(sink);
}

static void test_session_routing_without_pg(void) {
    /* Allocate an opaque session token (vphone_hv_session_* checks s != NULL and routes via g_pg_lock). */
    vphone_hv_session_t *fake_session = (vphone_hv_session_t *)calloc(1, 64);
    CHECK(fake_session != NULL);
    vphone_hv_g_pg = NULL;
    vphone_hv_g_display_sink = NULL;

    vphone_display_sink_t *sink = vphone_display_sink_create_headless_cpu(1080U, 2340U);
    CHECK(sink != NULL);
    vphone_hv_session_attach_display_sink(fake_session, sink);
    CHECK(vphone_hv_session_get_display_sink(fake_session) == sink);

    uint32_t sw = 0, sh = 0;
    vphone_hv_session_get_display_size(fake_session, &sw, &sh);
    CHECK(sw == 1080U && sh == 2340U);
    CHECK(vphone_hv_session_get_frame_count(fake_session) == 0ULL);

    uint8_t px[64 * 4];
    for (size_t i = 0; i < sizeof(px); i += 4) {
        px[i + 0] = 0x12U; px[i + 1] = 0x34U; px[i + 2] = 0x56U; px[i + 3] = 0xFFU;
    }
    CHECK(vphone_display_sink_submit_bgra8(sink, px, sizeof(px), 8U, 8U, 32U, 1ULL));
    CHECK(vphone_hv_session_get_frame_count(fake_session) == 1ULL);
    vphone_hv_session_get_display_size(fake_session, &sw, &sh);
    CHECK(sw == 8U && sh == 8U);

    vphone_hv_session_set_ui_visible(fake_session, false);
    CHECK(!vphone_display_sink_is_ui_visible(sink));
    vphone_hv_session_set_ui_visible(fake_session, true);
    CHECK(vphone_display_sink_is_ui_visible(sink));

    if (has_iosurface_support()) {
        IOSurfaceRef surf = vphone_hv_session_copy_iosurface(fake_session);
        CHECK(surf != NULL);
        CHECK(IOSurfaceGetWidth(surf) == 8U && IOSurfaceGetHeight(surf) == 8U);
        CFRelease(surf);
    }

    CGImageRef img = vphone_hv_session_copy_cgimage(fake_session);
    CHECK(img != NULL);
    CHECK(CGImageGetWidth(img) == 8U && CGImageGetHeight(img) == 8U);
    CGImageRelease(img);

    vphone_hv_session_attach_display_sink(fake_session, NULL);
    CHECK(vphone_hv_session_get_display_sink(fake_session) == NULL);
    vphone_display_sink_destroy(sink);
    free(fake_session);
}

static void test_metal_gpu_sink_if_available(void) {
    id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
    if (!dev) {
        printf("DisplaySinkTests: Metal device unavailable in environment; CPU & session routing verified\n");
        return;
    }
    VPhoneDisplaySink *sink = [[VPhoneDisplaySink alloc] initWithDevice:dev width:64U height:64U];
    CHECK(sink != nil);

    CAMetalLayer *layer = [CAMetalLayer layer];
    layer.device = dev;
    layer.drawableSize = CGSizeMake(64.0, 64.0);
    layer.frame = CGRectMake(0, 0, 64.0, 64.0);
    [sink attachMetalLayer:layer];

    id<MTLCommandQueue> q = [dev newCommandQueue];
    CHECK(q != nil);

    NSString *msl =
        @"#include <metal_stdlib>\n"
        @"using namespace metal;\n"
        @"vertex float4 vs(uint vid [[vertex_id]]) {\n"
        @"    float2 p = vid == 0 ? float2(-1,-1) : (vid == 1 ? float2(3,-1) : float2(-1,3));\n"
        @"    return float4(p, 0, 1);\n"
        @"}\n"
        @"fragment float4 fs() { return float4(0.25, 0.5, 0.75, 1.0); }\n";
    NSError *err = nil;
    id<MTLLibrary> lib = [dev newLibraryWithSource:msl options:nil error:&err];
    CHECK(lib != nil);

    MTLPixelFormat formats[4] = {
        MTLPixelFormatBGRA8Unorm,
        MTLPixelFormatBGR10_XR,
        MTLPixelFormatBGRA10_XR,
        MTLPixelFormatRGBA16Float,
    };
    for (size_t i = 0; i < 4; i++) {
        MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:formats[i]
                                                                                      width:64U height:64U mipmapped:NO];
        td.storageMode = MTLStorageModeShared;
        td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        id<MTLTexture> tex = [dev newTextureWithDescriptor:td];
        CHECK(tex != nil);

        MTLRenderPipelineDescriptor *pd = [[MTLRenderPipelineDescriptor alloc] init];
        pd.vertexFunction = [lib newFunctionWithName:@"vs"];
        pd.fragmentFunction = [lib newFunctionWithName:@"fs"];
        pd.colorAttachments[0].pixelFormat = formats[i];
        id<MTLRenderPipelineState> pso = [dev newRenderPipelineStateWithDescriptor:pd error:&err];
        CHECK(pso != nil);

        MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
        rpd.colorAttachments[0].texture = tex;
        rpd.colorAttachments[0].loadAction = MTLLoadActionClear;
        rpd.colorAttachments[0].storeAction = MTLStoreActionStore;
        id<MTLCommandBuffer> cb = [q commandBuffer];
        id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:rpd];
        [enc setRenderPipelineState:pso];
        [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [enc endEncoding];
        [cb commit];
        [cb waitUntilCompleted];

        CHECK([sink submitTexture:tex epoch:sink.epoch]);
        IOSurfaceRef exported = [sink copyIOSurface];
        CHECK(exported != NULL);
        CHECK(IOSurfaceLock(exported, kIOSurfaceLockReadOnly, NULL) == kIOReturnSuccess);
        const uint8_t *p = (const uint8_t *)IOSurfaceGetBaseAddress(exported);
        /* BGRA order for float4(R=0.25, G=0.5, B=0.75, A=1.0) -> B~191, G~128, R~64, A=255. */
        CHECK(abs((int)p[0] - 191) <= 1);
        CHECK(abs((int)p[1] - 128) <= 1);
        CHECK(abs((int)p[2] - 64) <= 1);
        CHECK(p[3] == 255U);
        IOSurfaceUnlock(exported, kIOSurfaceLockReadOnly, NULL);
        CFRelease(exported);
    }
    CHECK(sink.frameCount == 4ULL);
    [sink attachMetalLayer:nil];
    [sink invalidate];
    printf("DisplaySinkTests: Metal 4-format conversion and CAMetalLayer wiring verified on %s\n", dev.name.UTF8String);
}

int main(void) {
    @autoreleasepool {
        test_headless_cpu_sink_and_epoch_fencing();
        test_session_routing_without_pg();
        test_metal_gpu_sink_if_available();
    }
    printf("DisplaySinkTests: ok\n");
    return 0;
}
