#pragma once
#include "../Bridge.h"
#include "../../vphone_hv_mmio_access.h"
#include <libkern/OSCacheControl.h>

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
