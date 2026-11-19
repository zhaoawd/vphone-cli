#import <IOSurface/IOSurfaceRef.h>
#include <stdatomic.h>

// A check byte and complementary rows make partial dissolves detectable.
static uint32_t vpStampSequence;
static void vpTag(void *raw, NSString *kind, unsigned long generation) {
    if (!raw || !vpFoldTraceEnabled()) return;
    IOSurfaceRef surface = raw;
    uint32_t seq = __atomic_add_fetch(&vpStampSequence, 1, __ATOMIC_RELAXED);
    uint8_t hi = seq >> 8, lo = seq, check = hi ^ lo ^ 0xb6;
    uint32_t code = 0xd5000000u | ((uint32_t)hi << 16) | ((uint32_t)lo << 8) | check;
    if (IOSurfaceLock(surface, 0, NULL)) return;
    size_t w = IOSurfaceGetWidth(surface), h = IOSurfaceGetHeight(surface);
    size_t stride = IOSurfaceGetBytesPerRow(surface);
    uint8_t *p = IOSurfaceGetBaseAddress(surface);
    for (int bit = 0; bit < 32; bit++) {
        BOOL white = (code >> (31-bit)) & 1;
        for (unsigned row = 0; row < 2; row++) {
            uint8_t level = white != (row != 0) ? 242 : 12;
            for (size_t y = h*(16+row)/64; y < h*(17+row)/64; y++) {
                uint32_t *line = (uint32_t *)(p+y*stride);
                for (size_t x = w*(16+bit)/64; x < w*(17+bit)/64; x++)
                    line[x] = 0xff000000u | level * 0x010101u;
            }
        }
    }
    IOSurfaceUnlock(surface, 0, NULL);
    vpFoldDisplayLog([NSString stringWithFormat:@"[F5-submit] gen=%lu id=%u surface=%u kind=%@ uptime=%.9f",
        generation,seq,IOSurfaceGetID(surface),kind,NSProcessInfo.processInfo.systemUptime]);
}
