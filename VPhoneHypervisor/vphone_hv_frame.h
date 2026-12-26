#pragma once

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

NS_ASSUME_NONNULL_END
