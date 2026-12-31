#pragma once

#include <stdbool.h>
#include <stdint.h>

#define GFX_FIFO_CAP 64U

typedef struct {
    uint8_t  ep;
    uint64_t data;
} gfx_msg_t;

typedef struct {
    gfx_msg_t entries[GFX_FIFO_CAP];
    uint32_t  head, tail, count;
    bool      enabled;
    bool      overflow;
    bool      reading;
    bool      has_payload;
    uint64_t  staged_payload;
} gfx_fifo_t;

static inline uint32_t gfx_fifo_flags(const gfx_fifo_t *f) {
    uint32_t v = f->enabled ? 1U : 0U;
    if (f->overflow) v |= 2U;
    v |= (f->tail & 0xfU) << 8;
    v |= (f->head & 0xfU) << 12;
    if (f->count == 0U) v |= (1U << 17);
    if (f->count >= GFX_FIFO_CAP) v |= (1U << 16);
    return v;
}

static inline uint32_t gfx_fifo_iop_status(const gfx_fifo_t *f) {
    return gfx_fifo_flags(f) | ((f->count & 0x1fU) << 20);
}

static inline uint32_t gfx_fifo_ap_status(const gfx_fifo_t *f) {
    /* The AP's ASCWrap-v4 driver reads bits [23:20]. Truncating the
     * count would report zero at every nonzero multiple of 16. */
    uint32_t visible = f->count < 15U ? f->count : 15U;
    return gfx_fifo_flags(f) | (visible << 20);
}
