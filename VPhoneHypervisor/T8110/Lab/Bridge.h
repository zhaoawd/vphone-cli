#pragma once
#include "../Bridge.h"
#include "../../vphone_hv_t8110_board.h"
#include <libkern/OSCacheControl.h>

extern const uint8_t vphone_gfx_guest[], vphone_gfx_guest_end[], vphone_gfx_target[], vphone_gfx_store[];
static inline const uint8_t *vphone_gfx_code(void) { return vphone_gfx_guest; }
static inline size_t vphone_gfx_size(void) {
    return (uintptr_t)vphone_gfx_guest_end - (uintptr_t)vphone_gfx_guest;
}
static inline size_t vphone_gfx_target_offset(void) {
    return (uintptr_t)vphone_gfx_target - (uintptr_t)vphone_gfx_guest;
}
static inline size_t vphone_gfx_store_offset(void) {
    return (uintptr_t)vphone_gfx_store - (uintptr_t)vphone_gfx_guest;
}

extern const uint8_t vphone_d16_exclusive_guest[];
extern const uint8_t vphone_d16_exclusive_guest_end[];
extern const uint8_t vphone_exclusive_load[], vphone_exclusive_store[], vphone_exclusive_clear[];
static inline size_t vphone_exclusive_load_offset(void) {
    return (uintptr_t)vphone_exclusive_load - (uintptr_t)vphone_d16_exclusive_guest;
}
static inline size_t vphone_exclusive_store_offset(void) {
    return (uintptr_t)vphone_exclusive_store - (uintptr_t)vphone_d16_exclusive_guest;
}
static inline size_t vphone_exclusive_clear_offset(void) {
    return (uintptr_t)vphone_exclusive_clear - (uintptr_t)vphone_d16_exclusive_guest;
}
static inline const uint8_t *vphone_d16_exclusive_code(void) { return vphone_d16_exclusive_guest; }
static inline size_t vphone_d16_exclusive_size(void) {
    return (uintptr_t)vphone_d16_exclusive_guest_end - (uintptr_t)vphone_d16_exclusive_guest;
}

extern const uint8_t vphone_d16_console_guest[];
extern const uint8_t vphone_d16_console_guest_end[];
static inline const uint8_t *vphone_d16_console_code(void) { return vphone_d16_console_guest; }
static inline size_t vphone_d16_console_size(void) {
    return (uintptr_t)vphone_d16_console_guest_end - (uintptr_t)vphone_d16_console_guest;
}

extern const uint8_t vphone_d16_cluster_guest[];
extern const uint8_t vphone_d16_cluster_guest_end[];
static inline const uint8_t *vphone_d16_cluster_code(void) { return vphone_d16_cluster_guest; }
static inline size_t vphone_d16_cluster_size(void) {
    return (uintptr_t)vphone_d16_cluster_guest_end - (uintptr_t)vphone_d16_cluster_guest;
}
