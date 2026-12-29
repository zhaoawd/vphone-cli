#pragma once

#include <CoreGraphics/CGImage.h>
#include <IOSurface/IOSurfaceRef.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Guest-GPU-agnostic host frame consumer shared by PGDisplay fallback,
 * T8110 AGX + DCP scanout, vphone_hv_session_*, and vphone_hv_ui. */
typedef struct vphone_display_sink vphone_display_sink_t;

typedef enum {
    VPHONE_DISPLAY_PIXEL_BGRA8_UNORM  = 0,
    VPHONE_DISPLAY_PIXEL_BGR10_XR     = 1,
    VPHONE_DISPLAY_PIXEL_BGRA10_XR    = 2,
    VPHONE_DISPLAY_PIXEL_RGBA16_FLOAT = 3,
} vphone_display_pixel_format_t;

typedef void (*vphone_display_mode_fn)(uint32_t width, uint32_t height, uint64_t epoch, void * _Nullable ctx);

vphone_display_sink_t * _Nullable vphone_display_sink_create(uint32_t initial_width, uint32_t initial_height);
vphone_display_sink_t * _Nullable vphone_display_sink_create_headless_cpu(uint32_t initial_width, uint32_t initial_height);
vphone_display_sink_t * _Nullable vphone_display_sink_retain(vphone_display_sink_t * _Nullable sink);
void                              vphone_display_sink_release(vphone_display_sink_t * _Nullable sink);
void                              vphone_display_sink_destroy(vphone_display_sink_t * _Nullable sink);

/* Power & reset epoch fencing: advancing the epoch or powering down
 * invalidates stale frame submissions and queued mode-change callbacks. */
uint64_t vphone_display_sink_epoch(const vphone_display_sink_t * _Nullable sink);
bool     vphone_display_sink_is_powered(const vphone_display_sink_t * _Nullable sink);
void     vphone_display_sink_set_powered(vphone_display_sink_t * _Nullable sink, bool powered);
uint64_t vphone_display_sink_advance_epoch(vphone_display_sink_t * _Nullable sink, bool clear_frame);
bool     vphone_display_sink_reset_to_epoch(vphone_display_sink_t * _Nullable sink, uint64_t next_epoch, bool clear_frame);

/* Frame producers (DART-DCP verified linear BGRA8 bytes or IOSurface). */
bool vphone_display_sink_submit_bgra8(
    vphone_display_sink_t * _Nullable sink,
    const void * _Nonnull bytes,
    size_t length,
    uint32_t width,
    uint32_t height,
    uint32_t stride,
    uint64_t epoch
);
bool vphone_display_sink_submit_iosurface(
    vphone_display_sink_t * _Nullable sink,
    IOSurfaceRef _Nonnull surface,
    vphone_display_pixel_format_t format,
    uint64_t epoch
);

/* Host window & headless capture consumers. */
void         vphone_display_sink_set_metal_layer(vphone_display_sink_t * _Nullable sink, void * _Nullable ca_metal_layer_or_null);
void         vphone_display_sink_set_mode_callback(vphone_display_sink_t * _Nullable sink,
                                                   vphone_display_mode_fn _Nullable cb, void * _Nullable ctx);
void         vphone_display_sink_set_ui_visible(vphone_display_sink_t * _Nullable sink, bool visible);
bool         vphone_display_sink_is_ui_visible(const vphone_display_sink_t * _Nullable sink);
void         vphone_display_sink_present_existing_frame(vphone_display_sink_t * _Nullable sink);
IOSurfaceRef _Nullable vphone_display_sink_copy_iosurface(vphone_display_sink_t * _Nullable sink) CF_RETURNS_RETAINED;
CGImageRef _Nullable   vphone_display_sink_copy_cgimage(vphone_display_sink_t * _Nullable sink) CF_RETURNS_RETAINED;
int          vphone_display_sink_save_png(vphone_display_sink_t * _Nullable sink, const char * _Nonnull png_path);
void         vphone_display_sink_get_display_size(const vphone_display_sink_t * _Nullable sink,
                                                  uint32_t * _Nullable out_w, uint32_t * _Nullable out_h);
uint64_t     vphone_display_sink_frame_count(const vphone_display_sink_t * _Nullable sink);
uint64_t     vphone_display_sink_first_frame_ticks(const vphone_display_sink_t * _Nullable sink);
uint64_t     vphone_display_sink_rejected_frames(const vphone_display_sink_t * _Nullable sink);
uint64_t     vphone_display_sink_presented_drawables(const vphone_display_sink_t * _Nullable sink);

#ifdef __cplusplus
}
#endif

#ifdef __OBJC__

#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>

NS_ASSUME_NONNULL_BEGIN

/* A submitted export keeps both the destination and command alive. The
 * caller can drop the producer lock before waiting for the frame. */
@interface VPhoneFrameExport : NSObject
- (instancetype)init NS_UNAVAILABLE;
- (nullable IOSurfaceRef)copyCompletedSurface CF_RETURNS_RETAINED NS_SWIFT_NAME(copyCompletedSurface());
@end

/* Serialize enqueue/present with the producer. Pass the same queue that
 * renders the source, or a texture whose render has already completed. */
@interface VPhoneMetalOutput : NSObject
/* The producer must retain this BGRA surface until rendering completes.
 * A consumer retaining it prevents reuse by the pool. */
- (nullable IOSurfaceRef)copyAvailableSurfaceWithWidth:(NSUInteger)width
                                               height:(NSUInteger)height CF_RETURNS_RETAINED
    NS_SWIFT_NAME(copyAvailableSurface(width:height:));
- (nullable VPhoneFrameExport *)enqueueTexture:(id<MTLTexture>)source
                                        queue:(id<MTLCommandQueue>)queue NS_SWIFT_NAME(enqueue(_:on:));
- (BOOL)presentTexture:(id<MTLTexture>)source
              drawable:(id<CAMetalDrawable>)drawable
                 queue:(id<MTLCommandQueue>)queue;
@end

#ifdef NS_SWIFT_SENDABLE
#define VPHONE_DISPLAY_SINK_SENDABLE NS_SWIFT_SENDABLE
#else
#define VPHONE_DISPLAY_SINK_SENDABLE
#endif

/* Thread-safe, epoch-fenced display presenter & capture exporter shared
 * between T8110 AGX+DCP scanout and the vphone-hv AppKit/headless host. */
VPHONE_DISPLAY_SINK_SENDABLE
@interface VPhoneDisplaySink : NSObject
@property (nonatomic, readonly, nullable) id<MTLDevice> metalDevice;
@property (nonatomic, readonly) uint64_t epoch;
@property (nonatomic, readonly, getter=isPowered) BOOL powered;
@property (nonatomic, readonly, getter=isUIVisible) BOOL uiVisible;
@property (nonatomic, readonly) uint32_t width;
@property (nonatomic, readonly) uint32_t height;
@property (nonatomic, readonly) uint64_t frameCount;
@property (nonatomic, readonly) uint64_t firstFrameTicks;
@property (nonatomic, readonly) uint64_t rejectedFrameCount;
@property (nonatomic, readonly) uint64_t presentedDrawableCount;
@property (nonatomic, readonly) vphone_display_sink_t *cHandle;

- (instancetype)initWithWidth:(uint32_t)width height:(uint32_t)height;
- (instancetype)initWithDevice:(nullable id<MTLDevice>)device
                         width:(uint32_t)width
                        height:(uint32_t)height NS_DESIGNATED_INITIALIZER;

- (void)setPowered:(BOOL)powered;
- (uint64_t)advanceEpochClearingFrame:(BOOL)clearFrame NS_SWIFT_NAME(advanceEpoch(clearFrame:));
- (BOOL)resetToEpoch:(uint64_t)nextEpoch clearFrame:(BOOL)clearFrame NS_SWIFT_NAME(reset(toEpoch:clearFrame:));
- (void)invalidate;

- (BOOL)submitTexture:(id<MTLTexture>)source epoch:(uint64_t)epoch NS_SWIFT_NAME(submit(texture:epoch:));
- (BOOL)submitIOSurface:(IOSurfaceRef)surface
            pixelFormat:(MTLPixelFormat)pixelFormat
                  epoch:(uint64_t)epoch NS_SWIFT_NAME(submit(surface:pixelFormat:epoch:));
- (BOOL)submitBGRA8Bytes:(const void *)bytes
                  length:(NSUInteger)length
                   width:(uint32_t)width
                  height:(uint32_t)height
                  stride:(uint32_t)stride
                   epoch:(uint64_t)epoch NS_SWIFT_NAME(submitBGRA8(bytes:length:width:height:stride:epoch:));

- (void)attachMetalLayer:(nullable CAMetalLayer *)layer;
- (void)setModeChangeBlock:(nullable void (^)(uint32_t width, uint32_t height, uint64_t epoch))block;
- (void)setUIVisible:(BOOL)visible;
- (void)presentExistingFrame;

- (nullable IOSurfaceRef)copyIOSurface CF_RETURNS_RETAINED NS_SWIFT_NAME(copyIOSurface());
- (nullable CGImageRef)copyCGImage CF_RETURNS_RETAINED NS_SWIFT_NAME(copyCGImage());
- (BOOL)savePNGToPath:(NSString *)path NS_SWIFT_NAME(savePNG(toPath:));
@end

static inline VPhoneDisplaySink * _Nullable vphone_display_sink_obj(const vphone_display_sink_t * _Nullable sink) {
    return sink ? (__bridge VPhoneDisplaySink *)(const void *)sink : nil;
}

NS_ASSUME_NONNULL_END

#endif /* __OBJC__ */
