#import "vphone_hv_frame.h"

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
