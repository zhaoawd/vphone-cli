// Isolated Safari fixture. Copy the submitted BGRA surface while it is locked,
// then encode the copy after unlocking. No additional display render is needed.
#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>
#include <string.h>

enum { vpHeldSide = 256 };

static inline NSData *vpCopyHeldPage(const uint8_t *base, size_t width, size_t height,
                                     size_t stride, size_t bytes) {
    if (!base || !width || !height || width > SIZE_MAX / 4 ||
        stride < width * 4 || stride > bytes / height) return nil;
    NSMutableData *data = [NSMutableData dataWithLength:vpHeldSide * vpHeldSide * 4];
    uint8_t *out = data.mutableBytes;
    const size_t denominator = 2 * vpHeldSide;
    for (size_t y = 0; y < vpHeldSide; ++y) {
        size_t row = height / denominator * (2*y+1) + height % denominator * (2*y+1) / denominator;
        for (size_t x = 0; x < vpHeldSide; ++x) {
            size_t column = width / denominator * (2*x+1) + width % denominator * (2*x+1) / denominator;
            memcpy(out + (y*vpHeldSide+x)*4, base + row*stride + column*4, 4);
        }
    }
    return data;
}

static inline NSData *vpHeldPagePNG(NSData *pixels) {
    if (pixels.length != vpHeldSide * vpHeldSide * 4) return nil;
    CGColorSpaceRef color = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)pixels);
    CGImageRef image = CGImageCreate(vpHeldSide, vpHeldSide, 8, 32, vpHeldSide*4, color,
        kCGBitmapByteOrder32Little | kCGImageAlphaPremultipliedFirst, provider, NULL, false,
        kCGRenderingIntentDefault);
    CGDataProviderRelease(provider);
    CGColorSpaceRelease(color);
    if (!image) return nil;
    NSMutableData *png = [NSMutableData data];
    CGImageDestinationRef dest = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)png,
        CFSTR("public.png"), 1, NULL);
    BOOL written = NO;
    if (dest) {
        CGImageDestinationAddImage(dest, image, NULL);
        written = CGImageDestinationFinalize(dest);
        CFRelease(dest);
    }
    CGImageRelease(image);
    return written ? png : nil;
}
