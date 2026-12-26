#pragma once

#include <stdbool.h>
#include <stdint.h>

/* ARM data abort with a valid instruction syndrome, independent of the MMIO bus. */
typedef struct {
    uint32_t width, reg;
    bool valid, store, sse, sf;
} vphone_mmio_access_t;

static inline vphone_mmio_access_t vphone_mmio_access(uint64_t syn) {
    return (vphone_mmio_access_t){
        .width = 1U << ((syn >> 22) & 3U),
        .reg = (uint32_t)((syn >> 16) & 31U),
        .valid = (syn >> 24) & 1U,
        .store = (syn >> 6) & 1U,
        .sse = (syn >> 21) & 1U,
        .sf = (syn >> 15) & 1U,
    };
}

static inline uint64_t apply_sse_sf(uint64_t v, uint32_t sz, uint32_t sse, uint32_t sf) {
    if (sz < 8) v &= (1ULL << (sz * 8)) - 1ULL;
    if (sse && sz < 8 && (v & (1ULL << (sz * 8 - 1)))) v |= ~((1ULL << (sz * 8)) - 1ULL);
    return sf ? v : (v & 0xffffffffULL);
}

static inline uint64_t vphone_mmio_load_result(vphone_mmio_access_t access, uint64_t value) {
    return apply_sse_sf(value, access.width, access.sse, access.sf);
}
