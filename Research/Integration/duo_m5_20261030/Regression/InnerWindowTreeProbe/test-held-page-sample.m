// Run on the host with Foundation, CoreGraphics and ImageIO.
#import "HeldPageSample.h"
#include <assert.h>

int main(void) {
    @autoreleasepool {
        const size_t width = 517, height = 773, stride = width * 4 + 12;
        NSMutableData *input = [NSMutableData dataWithLength:height * stride];
        uint8_t *bytes = input.mutableBytes;
        for (size_t y = 0; y < height; ++y) {
            for (size_t x = 0; x < width; ++x) {
                uint8_t *p = bytes + y*stride + x*4;
                p[0] = x % 251;
                p[1] = y % 253;
                p[2] = (x+y) % 255;
                p[3] = 255;
            }
        }
        assert(!vpCopyHeldPage(NULL, width, height, stride, input.length));
        assert(!vpCopyHeldPage(bytes, width, height, stride, input.length-1));
        assert(!vpCopyHeldPage(bytes, width, height, width*4-1, input.length));
        assert(!vpHeldPagePNG(nil));
        NSData *copy = vpCopyHeldPage(bytes, width, height, stride, input.length);
        assert(copy.length == vpHeldSide * vpHeldSide * 4);
        const uint8_t *pixels = copy.bytes;
        for (size_t y = 0; y < vpHeldSide; ++y) {
            for (size_t x = 0; x < vpHeldSide; ++x) {
                size_t row = (2*y+1)*height/(2*vpHeldSide);
                size_t col = (2*x+1)*width/(2*vpHeldSide);
                assert(!memcmp(pixels + 4*(y*vpHeldSide+x), bytes + row*stride + col*4, 4));
            }
        }
        // Simulate immediate reuse of the submitted surface after unlocking.
        memset(bytes, 0, input.length);
        NSData *png = vpHeldPagePNG(copy);
        assert(png.length);
        CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)png, NULL);
        assert(source);
        CGImageRef decoded = CGImageSourceCreateImageAtIndex(source, 0, NULL);
        assert(decoded && CGImageGetWidth(decoded) == vpHeldSide && CGImageGetHeight(decoded) == vpHeldSide);
        NSMutableData *roundTrip = [NSMutableData dataWithLength:copy.length];
        CGColorSpaceRef color = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        CGContextRef context = CGBitmapContextCreate(roundTrip.mutableBytes, vpHeldSide, vpHeldSide, 8,
            vpHeldSide*4, color, kCGBitmapByteOrder32Little | kCGImageAlphaPremultipliedFirst);
        assert(context);
        CGContextDrawImage(context, CGRectMake(0, 0, vpHeldSide, vpHeldSide), decoded);
        assert([roundTrip isEqual:copy] && pixels[1] != 0);
        CGContextRelease(context);
        CGColorSpaceRelease(color);
        CGImageRelease(decoded);
        CFRelease(source);
    }
    return 0;
}
