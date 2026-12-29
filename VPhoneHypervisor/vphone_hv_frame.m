#import "vphone_hv_frame.h"

#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
#import <mach/mach_time.h>
#import <pthread.h>
#import <stdatomic.h>
#import <stdlib.h>
#import <string.h>

#define VPHONE_DISPLAY_MAX_DIM 16384U

@implementation VPhoneFrameExport {
    IOSurfaceRef _surface;
    id<MTLCommandBuffer> _command;
}

- (instancetype)initWithSurface:(IOSurfaceRef)surface command:(id<MTLCommandBuffer>)command {
    if ((self = [super init])) {
        _surface = (IOSurfaceRef)CFRetain(surface);
        _command = command;
    }
    return self;
}

- (void)dealloc {
    if (_surface) CFRelease(_surface);
}

- (IOSurfaceRef)copyCompletedSurface {
    [_command waitUntilCompleted];
    if (_command.status != MTLCommandBufferStatusCompleted) return NULL;
    return (IOSurfaceRef)CFRetain(_surface);
}

@end

static IOSurfaceRef create_surface(NSUInteger width, NSUInteger height, NSUInteger pitch) CF_RETURNS_RETAINED;
static IOSurfaceRef create_surface(NSUInteger width, NSUInteger height, NSUInteger pitch) {
    NSDictionary *properties = @{
        (id)kIOSurfaceWidth: @(width),
        (id)kIOSurfaceHeight: @(height),
        (id)kIOSurfaceBytesPerElement: @4,
        (id)kIOSurfaceBytesPerRow: @(pitch),
        (id)kIOSurfacePixelFormat: @((uint32_t)'BGRA'),
    };
    return IOSurfaceCreate((__bridge CFDictionaryRef)properties);
}

@implementation VPhoneMetalOutput {
    IOSurfaceRef _pool[3];
    NSUInteger _width, _height;
    id<MTLComputePipelineState> _toBGRA;
}

- (void)releasePool {
    for (unsigned i = 0; i < 3; i++) {
        if (_pool[i]) CFRelease(_pool[i]);
        _pool[i] = NULL;
    }
}

- (void)dealloc {
    [self releasePool];
}

- (IOSurfaceRef)copyAvailableSurfaceWithWidth:(NSUInteger)width height:(NSUInteger)height CF_RETURNS_RETAINED {
    if (!width || !height || width > (NSUIntegerMax - 63U) / 4U) return NULL;
    NSUInteger pitch = (width * 4U + 63U) & ~63ULL;
    if (height > NSUIntegerMax / pitch) return NULL;
    if (_width != width || _height != height) {
        [self releasePool];
        _width = width;
        _height = height;
    }
    /* The pool holds one reference. A pending command or capture consumer
     * keeps another. External IOSurface consumers can retain a use count. */
    for (unsigned i = 0; i < 3; i++) {
        if (!_pool[i]) _pool[i] = create_surface(width, height, pitch);
        IOSurfaceRef surface = _pool[i];
        if (surface && CFGetRetainCount(surface) == 1 && !IOSurfaceIsInUse(surface)) {
            return (IOSurfaceRef)CFRetain(surface);
        }
    }
    return create_surface(width, height, pitch);
}

/* Numerical clamping for the diagnostic SDR display. This path does not
 * infer a transfer function, color space or HDR metadata from a format. */
- (id<MTLComputePipelineState>)conversionForDevice:(id<MTLDevice>)device {
    if (_toBGRA.device == device) return _toBGRA;
    NSString *source =
        @"#include <metal_stdlib>\n"
        @"using namespace metal;\n"
        @"kernel void to_bgra(texture2d<float, access::read> source [[texture(0)]],\n"
        @"                    texture2d<float, access::write> target [[texture(1)]],\n"
        @"                    uint2 p [[thread_position_in_grid]]) {\n"
        @"    target.write(saturate(source.read(p)), p);\n"
        @"}\n";
    NSError *error = nil;
    id<MTLLibrary> library = [device newLibraryWithSource:source options:nil error:&error];
    id<MTLFunction> function = [library newFunctionWithName:@"to_bgra"];
    _toBGRA = function ? [device newComputePipelineStateWithFunction:function error:&error] : nil;
    if (!_toBGRA) NSLog(@"[vphone-hv] Could not create Metal frame conversion pipeline: %@", error);
    return _toBGRA;
}

- (BOOL)encode:(id<MTLTexture>)source to:(id<MTLTexture>)target command:(id<MTLCommandBuffer>)command {
    NSUInteger width = MIN(source.width, target.width), height = MIN(source.height, target.height);
    if (!width || !height || source.device != command.device || target.device != command.device ||
        target.pixelFormat != MTLPixelFormatBGRA8Unorm ||
        source.textureType != MTLTextureType2D || source.framebufferOnly || target.framebufferOnly) return NO;
    if (source.pixelFormat != MTLPixelFormatBGRA8Unorm) {
        if ((source.pixelFormat != MTLPixelFormatBGR10_XR && source.pixelFormat != MTLPixelFormatBGRA10_XR &&
             source.pixelFormat != MTLPixelFormatRGBA16Float) ||
            (source.usage && !(source.usage & MTLTextureUsageShaderRead)) ||
            (target.usage && !(target.usage & MTLTextureUsageShaderWrite))) return NO;
        id<MTLComputePipelineState> pipeline = [self conversionForDevice:command.device];
        if (!pipeline) return NO;
        id<MTLComputeCommandEncoder> compute = [command computeCommandEncoder];
        if (!compute) return NO;
        [compute setComputePipelineState:pipeline];
        [compute setTexture:source atIndex:0];
        [compute setTexture:target atIndex:1];
        [compute dispatchThreads:MTLSizeMake(width, height, 1) threadsPerThreadgroup:MTLSizeMake(16, 16, 1)];
        [compute endEncoding];
        return YES;
    }
    id<MTLBlitCommandEncoder> blit = [command blitCommandEncoder];
    if (!blit) return NO;
    [blit copyFromTexture:source
              sourceSlice:0
              sourceLevel:0
             sourceOrigin:MTLOriginMake(0, 0, 0)
               sourceSize:MTLSizeMake(width, height, 1)
                toTexture:target
         destinationSlice:0
         destinationLevel:0
        destinationOrigin:MTLOriginMake(0, 0, 0)];
    [blit endEncoding];
    return YES;
}

- (VPhoneFrameExport *)enqueueTexture:(id<MTLTexture>)source queue:(id<MTLCommandQueue>)queue {
    if (!source || !queue) return nil;
    IOSurfaceRef surface = [self copyAvailableSurfaceWithWidth:source.width height:source.height];
    if (!surface) return nil;
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                               width:source.width height:source.height mipmapped:NO];
    td.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
    if (source.pixelFormat != MTLPixelFormatBGRA8Unorm) td.usage |= MTLTextureUsageShaderWrite;
    td.storageMode = MTLStorageModeShared;
    id<MTLTexture> target = [queue.device newTextureWithDescriptor:td iosurface:surface plane:0];
    id<MTLCommandBuffer> command = target ? [queue commandBuffer] : nil;
    VPhoneFrameExport *job = nil;
    if (command && [self encode:source to:target command:command]) {
        job = [[VPhoneFrameExport alloc] initWithSurface:surface command:command];
        [command commit];
    }
    CFRelease(surface);
    return job;
}

- (BOOL)presentTexture:(id<MTLTexture>)source drawable:(id<CAMetalDrawable>)drawable queue:(id<MTLCommandQueue>)queue {
    if (!source || !drawable || !queue) return NO;
    id<MTLCommandBuffer> command = [queue commandBuffer];
    if (!command || ![self encode:source to:drawable.texture command:command]) return NO;
    [command presentDrawable:drawable];
    [command commit];
    return YES;
}

@end

/* ==================== VPhoneDisplaySink ==================== */

static void vphone_sink_free_pixels(void *info, const void *data, size_t size) {
    (void)info;
    (void)size;
    free((void *)data);
}

static bool vphone_sink_supported_format(MTLPixelFormat fmt) {
    return fmt == MTLPixelFormatBGRA8Unorm ||
           fmt == MTLPixelFormatBGR10_XR ||
           fmt == MTLPixelFormatBGRA10_XR ||
           fmt == MTLPixelFormatRGBA16Float;
}

static MTLPixelFormat vphone_sink_mtl_format(vphone_display_pixel_format_t fmt) {
    switch (fmt) {
        case VPHONE_DISPLAY_PIXEL_BGRA8_UNORM:  return MTLPixelFormatBGRA8Unorm;
        case VPHONE_DISPLAY_PIXEL_BGR10_XR:     return MTLPixelFormatBGR10_XR;
        case VPHONE_DISPLAY_PIXEL_BGRA10_XR:    return MTLPixelFormatBGRA10_XR;
        case VPHONE_DISPLAY_PIXEL_RGBA16_FLOAT: return MTLPixelFormatRGBA16Float;
        default:                                return MTLPixelFormatInvalid;
    }
}

static bool vphone_sink_valid_dims(uint32_t w, uint32_t h) {
    return w > 0U && h > 0U && w <= VPHONE_DISPLAY_MAX_DIM && h <= VPHONE_DISPLAY_MAX_DIM;
}

@implementation VPhoneDisplaySink {
    id<MTLDevice> _mtlDevice;
    id<MTLCommandQueue> _cmdQueue;
    VPhoneMetalOutput *_output;
    id<MTLTexture> _frameTex;
    IOSurfaceRef _cpuSurface;
    NSMutableData *_cpuFallbackBytes;
    size_t _cpuFallbackPitch;
    dispatch_queue_t _presentQueue;
    pthread_mutex_t _frameLock;
    uint32_t _width, _height;
    uint64_t _epoch;
    bool _powered;
    _Atomic uint64_t _frameCount, _firstFrameTicks, _rejectedFrames, _presentedDrawables;
    _Atomic bool _destroyed, _uiVisible, _presentQueued;
    __weak CAMetalLayer *_metalLayer;
    void (^_modeChangeBlock)(uint32_t w, uint32_t h, uint64_t epoch);
    vphone_display_mode_fn _modeCb;
    void *_modeCtx;
}

- (instancetype)init {
    return [self initWithWidth:1125U height:2436U];
}

- (instancetype)initWithWidth:(uint32_t)width height:(uint32_t)height {
    return [self initWithDevice:MTLCreateSystemDefaultDevice() width:width height:height];
}

- (instancetype)initWithDevice:(id<MTLDevice>)device width:(uint32_t)width height:(uint32_t)height {
    if ((self = [super init])) {
        pthread_mutex_init(&_frameLock, NULL);
        _mtlDevice = device;
        _cmdQueue = device ? [device newCommandQueue] : nil;
        _output = [[VPhoneMetalOutput alloc] init];
        _width = vphone_sink_valid_dims(width, height) ? width : 1125U;
        _height = vphone_sink_valid_dims(width, height) ? height : 2436U;
        _epoch = 1ULL;
        _powered = true;
        atomic_init(&_frameCount, 0ULL);
        atomic_init(&_firstFrameTicks, 0ULL);
        atomic_init(&_rejectedFrames, 0ULL);
        atomic_init(&_presentedDrawables, 0ULL);
        atomic_init(&_destroyed, false);
        atomic_init(&_uiVisible, true);
        atomic_init(&_presentQueued, false);
        _presentQueue = dispatch_queue_create("com.vphone.display.sink.present",
            dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0));
    }
    return self;
}

- (void)dealloc {
    if (_cpuSurface) {
        CFRelease(_cpuSurface);
        _cpuSurface = NULL;
    }
    pthread_mutex_destroy(&_frameLock);
}

- (id<MTLDevice>)metalDevice {
    return _mtlDevice;
}

- (vphone_display_sink_t *)cHandle {
    return (vphone_display_sink_t *)(__bridge void *)self;
}

- (uint64_t)epoch {
    pthread_mutex_lock(&_frameLock);
    uint64_t e = _epoch;
    pthread_mutex_unlock(&_frameLock);
    return e;
}

- (BOOL)isPowered {
    pthread_mutex_lock(&_frameLock);
    bool p = _powered && !atomic_load_explicit(&_destroyed, memory_order_acquire);
    pthread_mutex_unlock(&_frameLock);
    return p ? YES : NO;
}

- (BOOL)isUIVisible {
    return atomic_load_explicit(&_uiVisible, memory_order_acquire) ? YES : NO;
}

- (uint32_t)width {
    pthread_mutex_lock(&_frameLock);
    uint32_t w = _width;
    pthread_mutex_unlock(&_frameLock);
    return w;
}

- (uint32_t)height {
    pthread_mutex_lock(&_frameLock);
    uint32_t h = _height;
    pthread_mutex_unlock(&_frameLock);
    return h;
}

- (uint64_t)frameCount {
    return atomic_load_explicit(&_frameCount, memory_order_relaxed);
}

- (uint64_t)firstFrameTicks {
    return atomic_load_explicit(&_firstFrameTicks, memory_order_acquire);
}

- (uint64_t)rejectedFrameCount {
    return atomic_load_explicit(&_rejectedFrames, memory_order_relaxed);
}

- (uint64_t)presentedDrawableCount {
    return atomic_load_explicit(&_presentedDrawables, memory_order_relaxed);
}

- (void)setPowered:(BOOL)powered {
    if (atomic_load_explicit(&_destroyed, memory_order_acquire)) return;
    pthread_mutex_lock(&_frameLock);
    _powered = powered ? true : false;
    pthread_mutex_unlock(&_frameLock);
}

- (uint64_t)advanceEpochClearingFrame:(BOOL)clearFrame {
    pthread_mutex_lock(&_frameLock);
    _epoch += 1ULL;
    if (_epoch == 0ULL) _epoch = 1ULL;
    if (clearFrame) {
        _frameTex = nil;
        if (_cpuSurface) {
            CFRelease(_cpuSurface);
            _cpuSurface = NULL;
        }
        _cpuFallbackBytes = nil;
        _cpuFallbackPitch = 0;
    }
    uint64_t next = _epoch;
    pthread_mutex_unlock(&_frameLock);
    return next;
}

- (BOOL)resetToEpoch:(uint64_t)nextEpoch clearFrame:(BOOL)clearFrame {
    if (nextEpoch == 0ULL || atomic_load_explicit(&_destroyed, memory_order_acquire)) return NO;
    pthread_mutex_lock(&_frameLock);
    if (nextEpoch < _epoch) {
        pthread_mutex_unlock(&_frameLock);
        return NO;
    }
    _epoch = nextEpoch;
    if (clearFrame) {
        _frameTex = nil;
        if (_cpuSurface) {
            CFRelease(_cpuSurface);
            _cpuSurface = NULL;
        }
        _cpuFallbackBytes = nil;
        _cpuFallbackPitch = 0;
    }
    pthread_mutex_unlock(&_frameLock);
    return YES;
}

- (void)invalidate {
    atomic_store_explicit(&_destroyed, true, memory_order_release);
    pthread_mutex_lock(&_frameLock);
    _powered = false;
    _epoch += 1ULL;
    _frameTex = nil;
    if (_cpuSurface) {
        CFRelease(_cpuSurface);
        _cpuSurface = NULL;
    }
    _cpuFallbackBytes = nil;
    _cpuFallbackPitch = 0;
    _output = nil;
    _metalLayer = nil;
    _modeChangeBlock = nil;
    _modeCb = NULL;
    _modeCtx = NULL;
    pthread_mutex_unlock(&_frameLock);
}

- (void)recordAcceptedFrameLockedWithWidth:(uint32_t)w
                                    height:(uint32_t)h
                                     epoch:(uint64_t)epoch
                             outShouldShow:(bool *)outShow
                             outModeChange:(bool *)outModeChange
                              outModeBlock:(void (^ __strong *)(uint32_t, uint32_t, uint64_t))outBlock
                                 outModeFn:(vphone_display_mode_fn *)outFn
                                outModeCtx:(void **)outCtx {
    bool changed = (_width != w || _height != h);
    _width = w;
    _height = h;
    if (changed) {
        CAMetalLayer *ml = _metalLayer;
        if (ml) ml.drawableSize = CGSizeMake((CGFloat)w, (CGFloat)h);
        if (outModeChange) *outModeChange = true;
        if (outBlock) *outBlock = _modeChangeBlock;
        if (outFn) *outFn = _modeCb;
        if (outCtx) *outCtx = _modeCtx;
    }
    (void)epoch;
    *outShow = (_metalLayer != nil && atomic_load_explicit(&_uiVisible, memory_order_acquire));
    if (atomic_fetch_add_explicit(&_frameCount, 1ULL, memory_order_relaxed) == 0ULL) {
        uint64_t zero = 0ULL;
        atomic_compare_exchange_strong_explicit(&_firstFrameTicks, &zero, mach_absolute_time(),
                                                memory_order_release, memory_order_relaxed);
    }
}

- (void)dispatchModeChangeIfCurrent:(uint32_t)w
                             height:(uint32_t)h
                              epoch:(uint64_t)epoch
                              block:(void (^)(uint32_t, uint32_t, uint64_t))block
                                 fn:(vphone_display_mode_fn)fn
                                ctx:(void *)ctx {
    if (!block && !fn) return;
    __weak VPhoneDisplaySink *weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        VPhoneDisplaySink *s = weakSelf;
        if (!s || atomic_load_explicit(&s->_destroyed, memory_order_acquire)) return;
        pthread_mutex_lock(&s->_frameLock);
        bool valid = s->_powered && s->_epoch == epoch;
        pthread_mutex_unlock(&s->_frameLock);
        if (!valid) return;
        if (block) block(w, h, epoch);
        if (fn) fn(w, h, epoch, ctx);
    });
}

- (BOOL)submitTexture:(id<MTLTexture>)source epoch:(uint64_t)epoch {
    if (!source || atomic_load_explicit(&_destroyed, memory_order_acquire)) {
        atomic_fetch_add_explicit(&_rejectedFrames, 1ULL, memory_order_relaxed);
        return NO;
    }
    uint32_t w = (uint32_t)source.width, h = (uint32_t)source.height;
    if (!_mtlDevice || !_cmdQueue || source.device != _mtlDevice ||
        source.textureType != MTLTextureType2D || source.framebufferOnly ||
        !vphone_sink_valid_dims(w, h) || !vphone_sink_supported_format(source.pixelFormat)) {
        atomic_fetch_add_explicit(&_rejectedFrames, 1ULL, memory_order_relaxed);
        return NO;
    }
    if (source.pixelFormat != MTLPixelFormatBGRA8Unorm &&
        source.usage && !(source.usage & MTLTextureUsageShaderRead)) {
        atomic_fetch_add_explicit(&_rejectedFrames, 1ULL, memory_order_relaxed);
        return NO;
    }

    @autoreleasepool {
        bool show = false, modeChanged = false;
        void (^modeBlock)(uint32_t, uint32_t, uint64_t) = nil;
        vphone_display_mode_fn modeFn = NULL;
        void *modeCtx = NULL;

        pthread_mutex_lock(&_frameLock);
        if (!_powered || _epoch != epoch || !_output || atomic_load_explicit(&_destroyed, memory_order_acquire)) {
            pthread_mutex_unlock(&_frameLock);
            atomic_fetch_add_explicit(&_rejectedFrames, 1ULL, memory_order_relaxed);
            return NO;
        }
        /* Convert/copy into an isolated BGRA8 IOSurface-backed texture so the caller
         * can immediately reuse or unmap its render target after submit returns. */
        VPhoneFrameExport *exportJob = [_output enqueueTexture:source queue:_cmdQueue];
        IOSurfaceRef completed = exportJob ? [exportJob copyCompletedSurface] : NULL;
        if (!completed) {
            pthread_mutex_unlock(&_frameLock);
            atomic_fetch_add_explicit(&_rejectedFrames, 1ULL, memory_order_relaxed);
            return NO;
        }
        MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                      width:w height:h mipmapped:NO];
        td.usage = MTLTextureUsageShaderRead;
        td.storageMode = MTLStorageModeShared;
        id<MTLTexture> snapshotTex = [_mtlDevice newTextureWithDescriptor:td iosurface:completed plane:0];
        if (!snapshotTex) {
            CFRelease(completed);
            pthread_mutex_unlock(&_frameLock);
            atomic_fetch_add_explicit(&_rejectedFrames, 1ULL, memory_order_relaxed);
            return NO;
        }
        _frameTex = snapshotTex;
        if (_cpuSurface) CFRelease(_cpuSurface);
        _cpuSurface = completed; /* transfer +1 retain */
        _cpuFallbackBytes = nil;
        _cpuFallbackPitch = 0;
        [self recordAcceptedFrameLockedWithWidth:w height:h epoch:epoch
                                   outShouldShow:&show outModeChange:&modeChanged
                                    outModeBlock:&modeBlock outModeFn:&modeFn outModeCtx:&modeCtx];
        pthread_mutex_unlock(&_frameLock);

        if (modeChanged) {
            [self dispatchModeChangeIfCurrent:w height:h epoch:epoch block:modeBlock fn:modeFn ctx:modeCtx];
        }
        if (show) [self presentExistingFrame];
        return YES;
    }
}

- (BOOL)submitIOSurface:(IOSurfaceRef)surface
            pixelFormat:(MTLPixelFormat)pixelFormat
                  epoch:(uint64_t)epoch {
    if (!surface || atomic_load_explicit(&_destroyed, memory_order_acquire)) {
        atomic_fetch_add_explicit(&_rejectedFrames, 1ULL, memory_order_relaxed);
        return NO;
    }
    size_t sw = IOSurfaceGetWidth(surface), sh = IOSurfaceGetHeight(surface);
    uint32_t w = (uint32_t)sw, h = (uint32_t)sh;
    if (sw != (size_t)w || sh != (size_t)h || !vphone_sink_valid_dims(w, h) ||
        !vphone_sink_supported_format(pixelFormat)) {
        atomic_fetch_add_explicit(&_rejectedFrames, 1ULL, memory_order_relaxed);
        return NO;
    }

    if (_mtlDevice && _cmdQueue) {
        @autoreleasepool {
            MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:pixelFormat
                                                                                          width:w height:h mipmapped:NO];
            td.usage = MTLTextureUsageShaderRead;
            td.storageMode = MTLStorageModeShared;
            id<MTLTexture> tex = [_mtlDevice newTextureWithDescriptor:td iosurface:surface plane:0];
            if (!tex) {
                atomic_fetch_add_explicit(&_rejectedFrames, 1ULL, memory_order_relaxed);
                return NO;
            }
            return [self submitTexture:tex epoch:epoch];
        }
    }

    /* Pure-CPU headless fallback (BGRA8 only) when host Metal is unavailable (e.g. sandboxed CI). */
    if (pixelFormat != MTLPixelFormatBGRA8Unorm || IOSurfaceGetBytesPerElement(surface) != 4U) {
        atomic_fetch_add_explicit(&_rejectedFrames, 1ULL, memory_order_relaxed);
        return NO;
    }
    size_t pitch = IOSurfaceGetBytesPerRow(surface);
    if (pitch < (size_t)w * 4U || IOSurfaceLock(surface, kIOSurfaceLockReadOnly, NULL) != kIOReturnSuccess) {
        atomic_fetch_add_explicit(&_rejectedFrames, 1ULL, memory_order_relaxed);
        return NO;
    }
    const void *base = IOSurfaceGetBaseAddress(surface);
    size_t len = pitch * (size_t)h;
    BOOL ok = base ? [self submitBGRA8Bytes:base length:len width:w height:h stride:(uint32_t)pitch epoch:epoch] : NO;
    IOSurfaceUnlock(surface, kIOSurfaceLockReadOnly, NULL);
    return ok;
}

- (BOOL)submitBGRA8Bytes:(const void *)bytes
                  length:(NSUInteger)length
                   width:(uint32_t)width
                  height:(uint32_t)height
                  stride:(uint32_t)stride
                   epoch:(uint64_t)epoch {
    if (!bytes || atomic_load_explicit(&_destroyed, memory_order_acquire) ||
        !vphone_sink_valid_dims(width, height) || stride < width * 4U || (stride & 3U) != 0U) {
        atomic_fetch_add_explicit(&_rejectedFrames, 1ULL, memory_order_relaxed);
        return NO;
    }
    size_t needed = (size_t)(height - 1U) * (size_t)stride + (size_t)width * 4U;
    if ((size_t)length < needed) {
        atomic_fetch_add_explicit(&_rejectedFrames, 1ULL, memory_order_relaxed);
        return NO;
    }

    @autoreleasepool {
        bool show = false, modeChanged = false;
        void (^modeBlock)(uint32_t, uint32_t, uint64_t) = nil;
        vphone_display_mode_fn modeFn = NULL;
        void *modeCtx = NULL;

        pthread_mutex_lock(&_frameLock);
        if (!_powered || _epoch != epoch || !_output || atomic_load_explicit(&_destroyed, memory_order_acquire)) {
            pthread_mutex_unlock(&_frameLock);
            atomic_fetch_add_explicit(&_rejectedFrames, 1ULL, memory_order_relaxed);
            return NO;
        }
        IOSurfaceRef dst = [_output copyAvailableSurfaceWithWidth:width height:height];
        if (dst) {
            if (IOSurfaceLock(dst, 0, NULL) != kIOReturnSuccess) {
                CFRelease(dst);
                pthread_mutex_unlock(&_frameLock);
                atomic_fetch_add_explicit(&_rejectedFrames, 1ULL, memory_order_relaxed);
                return NO;
            }
            uint8_t *dstBase = (uint8_t *)IOSurfaceGetBaseAddress(dst);
            size_t dstPitch = IOSurfaceGetBytesPerRow(dst);
            size_t rowBytes = (size_t)width * 4U;
            const uint8_t *srcBase = (const uint8_t *)bytes;
            for (uint32_t y = 0; y < height; y++) {
                memcpy(dstBase + (size_t)y * dstPitch, srcBase + (size_t)y * (size_t)stride, rowBytes);
                if (dstPitch > rowBytes) {
                    memset(dstBase + (size_t)y * dstPitch + rowBytes, 0, dstPitch - rowBytes);
                }
            }
            IOSurfaceUnlock(dst, 0, NULL);

            id<MTLTexture> tex = nil;
            if (_mtlDevice) {
                MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                              width:width height:height mipmapped:NO];
                td.usage = MTLTextureUsageShaderRead;
                td.storageMode = MTLStorageModeShared;
                tex = [_mtlDevice newTextureWithDescriptor:td iosurface:dst plane:0];
                if (!tex) {
                    CFRelease(dst);
                    pthread_mutex_unlock(&_frameLock);
                    atomic_fetch_add_explicit(&_rejectedFrames, 1ULL, memory_order_relaxed);
                    return NO;
                }
            }
            _frameTex = tex;
            if (_cpuSurface) CFRelease(_cpuSurface);
            _cpuSurface = dst; /* transfer +1 retain */
            _cpuFallbackBytes = nil;
            _cpuFallbackPitch = 0;
        } else if (!_mtlDevice) {
            /* Headless sandboxed environment without IOSurfaceRootUserClient: retain 64B-aligned CPU buffer. */
            size_t dstPitch = ((size_t)width * 4U + 63U) & ~63ULL;
            size_t total = dstPitch * (size_t)height;
            NSMutableData *fallback = [NSMutableData dataWithLength:total];
            if (!fallback) {
                pthread_mutex_unlock(&_frameLock);
                atomic_fetch_add_explicit(&_rejectedFrames, 1ULL, memory_order_relaxed);
                return NO;
            }
            uint8_t *dstBase = (uint8_t *)fallback.mutableBytes;
            size_t rowBytes = (size_t)width * 4U;
            const uint8_t *srcBase = (const uint8_t *)bytes;
            for (uint32_t y = 0; y < height; y++) {
                memcpy(dstBase + (size_t)y * dstPitch, srcBase + (size_t)y * (size_t)stride, rowBytes);
            }
            _frameTex = nil;
            if (_cpuSurface) {
                CFRelease(_cpuSurface);
                _cpuSurface = NULL;
            }
            _cpuFallbackBytes = fallback;
            _cpuFallbackPitch = dstPitch;
        } else {
            pthread_mutex_unlock(&_frameLock);
            atomic_fetch_add_explicit(&_rejectedFrames, 1ULL, memory_order_relaxed);
            return NO;
        }
        [self recordAcceptedFrameLockedWithWidth:width height:height epoch:epoch
                                   outShouldShow:&show outModeChange:&modeChanged
                                    outModeBlock:&modeBlock outModeFn:&modeFn outModeCtx:&modeCtx];
        pthread_mutex_unlock(&_frameLock);

        if (modeChanged) {
            [self dispatchModeChangeIfCurrent:width height:height epoch:epoch block:modeBlock fn:modeFn ctx:modeCtx];
        }
        if (show) [self presentExistingFrame];
        return YES;
    }
}

- (void)attachMetalLayer:(CAMetalLayer *)layer {
    if (atomic_load_explicit(&_destroyed, memory_order_acquire)) return;
    @autoreleasepool {
        pthread_mutex_lock(&_frameLock);
        if (layer) {
            if (!layer.device && _mtlDevice) layer.device = _mtlDevice;
            layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
            layer.framebufferOnly = NO;
            if ((layer.drawableSize.width <= 0.0 || layer.drawableSize.height <= 0.0) &&
                _width > 0U && _height > 0U) {
                layer.drawableSize = CGSizeMake((CGFloat)_width, (CGFloat)_height);
            }
            _metalLayer = layer;
        } else {
            _metalLayer = nil;
        }
        pthread_mutex_unlock(&_frameLock);
        if (layer) [self presentExistingFrame];
    }
}

- (void)setModeChangeBlock:(void (^)(uint32_t, uint32_t, uint64_t))block {
    if (atomic_load_explicit(&_destroyed, memory_order_acquire)) return;
    pthread_mutex_lock(&_frameLock);
    _modeChangeBlock = [block copy];
    pthread_mutex_unlock(&_frameLock);
}

- (void)setModeCallback:(vphone_display_mode_fn)cb context:(void *)ctx {
    if (atomic_load_explicit(&_destroyed, memory_order_acquire)) return;
    pthread_mutex_lock(&_frameLock);
    _modeCb = cb;
    _modeCtx = ctx;
    pthread_mutex_unlock(&_frameLock);
}

- (void)setUIVisible:(BOOL)visible {
    if (atomic_load_explicit(&_destroyed, memory_order_acquire)) return;
    atomic_store_explicit(&_uiVisible, visible ? true : false, memory_order_release);
    if (visible) [self presentExistingFrame];
}

- (CAMetalLayer *)visibleLayer {
    if (atomic_load_explicit(&_destroyed, memory_order_acquire) ||
        !atomic_load_explicit(&_uiVisible, memory_order_acquire)) {
        return nil;
    }
    pthread_mutex_lock(&_frameLock);
    CAMetalLayer *layer = _powered ? _metalLayer : nil;
    pthread_mutex_unlock(&_frameLock);
    return layer;
}

- (void)presentExistingFrame {
    if (!_mtlDevice || !_cmdQueue || atomic_load_explicit(&_destroyed, memory_order_acquire)) return;
    if (atomic_exchange_explicit(&_presentQueued, true, memory_order_acq_rel)) return;
    __weak VPhoneDisplaySink *weakSelf = self;
    dispatch_async(_presentQueue, ^{
        @autoreleasepool {
            [weakSelf presentNewestFrame];
        }
    });
}

- (void)presentNewestFrame {
    CAMetalLayer *layer = [self visibleLayer];
    id<CAMetalDrawable> drawable = [layer nextDrawable];
    (void)atomic_exchange_explicit(&_presentQueued, false, memory_order_seq_cst);
    CAMetalLayer *now = [self visibleLayer];
    if (now != layer) {
        if (now) [self presentExistingFrame];
        return;
    }
    if (!drawable.texture) return;
    pthread_mutex_lock(&_frameLock);
    bool presented = false;
    if (!atomic_load_explicit(&_destroyed, memory_order_acquire) && _powered &&
        _cmdQueue && _output && _metalLayer == layer && _frameTex) {
        presented = [_output presentTexture:_frameTex drawable:drawable queue:_cmdQueue];
    }
    pthread_mutex_unlock(&_frameLock);
    if (presented) {
        atomic_fetch_add_explicit(&_presentedDrawables, 1ULL, memory_order_relaxed);
    }
}

- (IOSurfaceRef)copyIOSurface {
    if (atomic_load_explicit(&_destroyed, memory_order_acquire)) return NULL;
    @autoreleasepool {
        VPhoneFrameExport *job = nil;
        pthread_mutex_lock(&_frameLock);
        if (!atomic_load_explicit(&_destroyed, memory_order_acquire) && _output) {
            if (_frameTex && _cmdQueue) {
                /* Export an isolated surface from the pool so holding this export
                 * never prevents subsequent producer submissions from updating _cpuSurface. */
                job = [_output enqueueTexture:_frameTex queue:_cmdQueue];
            } else if (_cpuSurface) {
                uint32_t w = (uint32_t)IOSurfaceGetWidth(_cpuSurface);
                uint32_t h = (uint32_t)IOSurfaceGetHeight(_cpuSurface);
                IOSurfaceRef copy = [_output copyAvailableSurfaceWithWidth:w height:h];
                if (copy) {
                    if (copy != _cpuSurface &&
                        IOSurfaceLock(_cpuSurface, kIOSurfaceLockReadOnly, NULL) == kIOReturnSuccess) {
                        if (IOSurfaceLock(copy, 0, NULL) == kIOReturnSuccess) {
                            size_t srcPitch = IOSurfaceGetBytesPerRow(_cpuSurface);
                            size_t dstPitch = IOSurfaceGetBytesPerRow(copy);
                            size_t rowBytes = MIN(srcPitch, dstPitch);
                            const uint8_t *srcPtr = (const uint8_t *)IOSurfaceGetBaseAddress(_cpuSurface);
                            uint8_t *dstPtr = (uint8_t *)IOSurfaceGetBaseAddress(copy);
                            for (uint32_t y = 0; y < h; y++) {
                                memcpy(dstPtr + (size_t)y * dstPitch, srcPtr + (size_t)y * srcPitch, rowBytes);
                            }
                            IOSurfaceUnlock(copy, 0, NULL);
                        }
                        IOSurfaceUnlock(_cpuSurface, kIOSurfaceLockReadOnly, NULL);
                    }
                    pthread_mutex_unlock(&_frameLock);
                    return copy;
                }
            }
        }
        pthread_mutex_unlock(&_frameLock);
        return job ? [job copyCompletedSurface] : NULL;
    }
}

- (CGImageRef)copyCGImage {
    if (atomic_load_explicit(&_destroyed, memory_order_acquire)) return NULL;
    @autoreleasepool {
        pthread_mutex_lock(&_frameLock);
        IOSurfaceRef surf = _cpuSurface ? (IOSurfaceRef)CFRetain(_cpuSurface) : NULL;
        NSData *fallback = (!surf && _cpuFallbackBytes) ? [_cpuFallbackBytes copy] : nil;
        size_t fallbackPitch = _cpuFallbackPitch;
        uint32_t fw = _width, fh = _height;
        pthread_mutex_unlock(&_frameLock);
        if (!surf && !fallback) return NULL;

        size_t w = 0, h = 0, rowBytes = 0, totalBytes = 0;
        void *pixels = NULL;
        if (surf) {
            w = IOSurfaceGetWidth(surf);
            h = IOSurfaceGetHeight(surf);
            size_t srcPitch = IOSurfaceGetBytesPerRow(surf);
            rowBytes = w * 4U;
            totalBytes = rowBytes * h;
            pixels = (w && h && srcPitch >= rowBytes) ? malloc(totalBytes) : NULL;
            if (pixels) {
                if (IOSurfaceLock(surf, kIOSurfaceLockReadOnly, NULL) == kIOReturnSuccess) {
                    const uint8_t *src = (const uint8_t *)IOSurfaceGetBaseAddress(surf);
                    for (size_t y = 0; y < h; y++) {
                        memcpy((uint8_t *)pixels + y * rowBytes, src + y * srcPitch, rowBytes);
                    }
                    IOSurfaceUnlock(surf, kIOSurfaceLockReadOnly, NULL);
                } else {
                    free(pixels);
                    pixels = NULL;
                }
            }
            CFRelease(surf);
        } else if (fallback && fw > 0U && fh > 0U) {
            w = fw;
            h = fh;
            rowBytes = w * 4U;
            totalBytes = rowBytes * h;
            pixels = (fallbackPitch >= rowBytes && fallback.length >= fallbackPitch * h) ? malloc(totalBytes) : NULL;
            if (pixels) {
                const uint8_t *src = (const uint8_t *)fallback.bytes;
                for (size_t y = 0; y < h; y++) {
                    memcpy((uint8_t *)pixels + y * rowBytes, src + y * fallbackPitch, rowBytes);
                }
            }
        }
        if (!pixels) return NULL;

        CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        if (!cs) cs = CGColorSpaceCreateDeviceRGB();
        CGDataProviderRef dp = CGDataProviderCreateWithData(NULL, pixels, totalBytes, vphone_sink_free_pixels);
        if (!dp) {
            if (cs) CGColorSpaceRelease(cs);
            free(pixels);
            return NULL;
        }
        CGImageRef img = cs ? CGImageCreate(w, h, 8U, 32U, rowBytes, cs,
                                            kCGBitmapByteOrder32Little | kCGImageAlphaNoneSkipFirst,
                                            dp, NULL, false, kCGRenderingIntentDefault) : NULL;
        CGDataProviderRelease(dp);
        if (cs) CGColorSpaceRelease(cs);
        return img;
    }
}

- (BOOL)savePNGToPath:(NSString *)path {
    if (!path.length) return NO;
    @autoreleasepool {
        CGImageRef img = [self copyCGImage];
        if (!img) return NO;
        BOOL ok = NO;
        NSURL *url = [NSURL fileURLWithPath:path];
        CGImageDestinationRef dst = url
            ? CGImageDestinationCreateWithURL((__bridge CFURLRef)url, CFSTR("public.png"), 1, NULL)
            : NULL;
        if (dst) {
            CGImageDestinationAddImage(dst, img, NULL);
            ok = CGImageDestinationFinalize(dst) ? YES : NO;
            CFRelease(dst);
        }
        CGImageRelease(img);
        return ok;
    }
}

@end

/* ==================== C ABI Wrappers ==================== */

vphone_display_sink_t *vphone_display_sink_create(uint32_t initial_width, uint32_t initial_height) {
    @autoreleasepool {
        VPhoneDisplaySink *sink = [[VPhoneDisplaySink alloc] initWithWidth:initial_width height:initial_height];
        return sink ? (vphone_display_sink_t *)CFBridgingRetain(sink) : NULL;
    }
}

vphone_display_sink_t *vphone_display_sink_create_headless_cpu(uint32_t initial_width, uint32_t initial_height) {
    @autoreleasepool {
        VPhoneDisplaySink *sink = [[VPhoneDisplaySink alloc] initWithDevice:nil width:initial_width height:initial_height];
        return sink ? (vphone_display_sink_t *)CFBridgingRetain(sink) : NULL;
    }
}

vphone_display_sink_t *vphone_display_sink_retain(vphone_display_sink_t *sink) {
    return sink ? (vphone_display_sink_t *)CFRetain((CFTypeRef)sink) : NULL;
}

void vphone_display_sink_release(vphone_display_sink_t *sink) {
    if (sink) CFRelease((CFTypeRef)sink);
}

void vphone_display_sink_destroy(vphone_display_sink_t *sink) {
    if (!sink) return;
    @autoreleasepool {
        VPhoneDisplaySink *obj = CFBridgingRelease((CFTypeRef)sink);
        [obj invalidate];
    }
}

uint64_t vphone_display_sink_epoch(const vphone_display_sink_t *sink) {
    VPhoneDisplaySink *obj = vphone_display_sink_obj(sink);
    return obj ? obj.epoch : 0ULL;
}

bool vphone_display_sink_is_powered(const vphone_display_sink_t *sink) {
    VPhoneDisplaySink *obj = vphone_display_sink_obj(sink);
    return obj ? (obj.isPowered ? true : false) : false;
}

void vphone_display_sink_set_powered(vphone_display_sink_t *sink, bool powered) {
    VPhoneDisplaySink *obj = vphone_display_sink_obj(sink);
    if (obj) [obj setPowered:powered ? YES : NO];
}

uint64_t vphone_display_sink_advance_epoch(vphone_display_sink_t *sink, bool clear_frame) {
    VPhoneDisplaySink *obj = vphone_display_sink_obj(sink);
    return obj ? [obj advanceEpochClearingFrame:clear_frame ? YES : NO] : 0ULL;
}

bool vphone_display_sink_reset_to_epoch(vphone_display_sink_t *sink, uint64_t next_epoch, bool clear_frame) {
    VPhoneDisplaySink *obj = vphone_display_sink_obj(sink);
    return obj ? ([obj resetToEpoch:next_epoch clearFrame:clear_frame ? YES : NO] ? true : false) : false;
}

bool vphone_display_sink_submit_bgra8(vphone_display_sink_t *sink, const void *bytes, size_t length,
                                      uint32_t width, uint32_t height, uint32_t stride, uint64_t epoch) {
    VPhoneDisplaySink *obj = vphone_display_sink_obj(sink);
    if (!obj) return false;
    return [obj submitBGRA8Bytes:bytes length:length width:width height:height stride:stride epoch:epoch] ? true : false;
}

bool vphone_display_sink_submit_iosurface(vphone_display_sink_t *sink, IOSurfaceRef surface,
                                          vphone_display_pixel_format_t format, uint64_t epoch) {
    VPhoneDisplaySink *obj = vphone_display_sink_obj(sink);
    MTLPixelFormat mtlFmt = vphone_sink_mtl_format(format);
    if (!obj || mtlFmt == MTLPixelFormatInvalid) return false;
    return [obj submitIOSurface:surface pixelFormat:mtlFmt epoch:epoch] ? true : false;
}

void vphone_display_sink_set_metal_layer(vphone_display_sink_t *sink, void *ca_metal_layer_or_null) {
    VPhoneDisplaySink *obj = vphone_display_sink_obj(sink);
    if (!obj) return;
    CAMetalLayer *ml = ca_metal_layer_or_null ? (__bridge CAMetalLayer *)ca_metal_layer_or_null : nil;
    [obj attachMetalLayer:ml];
}

void vphone_display_sink_set_mode_callback(vphone_display_sink_t *sink, vphone_display_mode_fn cb, void *ctx) {
    VPhoneDisplaySink *obj = vphone_display_sink_obj(sink);
    if (obj) [obj setModeCallback:cb context:ctx];
}

void vphone_display_sink_set_ui_visible(vphone_display_sink_t *sink, bool visible) {
    VPhoneDisplaySink *obj = vphone_display_sink_obj(sink);
    if (obj) [obj setUIVisible:visible ? YES : NO];
}

bool vphone_display_sink_is_ui_visible(const vphone_display_sink_t *sink) {
    VPhoneDisplaySink *obj = vphone_display_sink_obj(sink);
    return obj ? (obj.isUIVisible ? true : false) : false;
}

void vphone_display_sink_present_existing_frame(vphone_display_sink_t *sink) {
    VPhoneDisplaySink *obj = vphone_display_sink_obj(sink);
    if (obj) [obj presentExistingFrame];
}

IOSurfaceRef vphone_display_sink_copy_iosurface(vphone_display_sink_t *sink) {
    VPhoneDisplaySink *obj = vphone_display_sink_obj(sink);
    return obj ? [obj copyIOSurface] : NULL;
}

CGImageRef vphone_display_sink_copy_cgimage(vphone_display_sink_t *sink) {
    VPhoneDisplaySink *obj = vphone_display_sink_obj(sink);
    return obj ? [obj copyCGImage] : NULL;
}

int vphone_display_sink_save_png(vphone_display_sink_t *sink, const char *png_path) {
    VPhoneDisplaySink *obj = vphone_display_sink_obj(sink);
    if (!obj || !png_path) return -1;
    NSString *path = [NSString stringWithUTF8String:png_path];
    return (path && [obj savePNGToPath:path]) ? 0 : -1;
}

void vphone_display_sink_get_display_size(const vphone_display_sink_t *sink, uint32_t *out_w, uint32_t *out_h) {
    VPhoneDisplaySink *obj = vphone_display_sink_obj(sink);
    if (out_w) *out_w = obj ? obj.width : 0U;
    if (out_h) *out_h = obj ? obj.height : 0U;
}

uint64_t vphone_display_sink_frame_count(const vphone_display_sink_t *sink) {
    VPhoneDisplaySink *obj = vphone_display_sink_obj(sink);
    return obj ? obj.frameCount : 0ULL;
}

uint64_t vphone_display_sink_first_frame_ticks(const vphone_display_sink_t *sink) {
    VPhoneDisplaySink *obj = vphone_display_sink_obj(sink);
    return obj ? obj.firstFrameTicks : 0ULL;
}

uint64_t vphone_display_sink_rejected_frames(const vphone_display_sink_t *sink) {
    VPhoneDisplaySink *obj = vphone_display_sink_obj(sink);
    return obj ? obj.rejectedFrameCount : 0ULL;
}

uint64_t vphone_display_sink_presented_drawables(const vphone_display_sink_t *sink) {
    VPhoneDisplaySink *obj = vphone_display_sink_obj(sink);
    return obj ? obj.presentedDrawableCount : 0ULL;
}
