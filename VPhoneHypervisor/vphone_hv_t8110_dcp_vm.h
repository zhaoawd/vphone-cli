#ifndef VPHONE_HV_T8110_DCP_VM_H
#define VPHONE_HV_T8110_DCP_VM_H

#include "vphone_hv_t8110_coproc.h"

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* ============================================================================
 * Pure-C11 Live Unmodified iphone14d1ydcp.im4p Hypervisor VM (--dcp-worker)
 *
 * Runs inside the isolated --dcp-worker process (owning a private Stage-2 VM
 * at 0x8_0000_0000 while mapping AP guest DRAM strictly READ-ONLY).
 *   1. Pre-boots unmodified Firmware/dcp/iphone14d1ydcp.im4p through the
 *      grounded D16AP iBoot AFK sequence (ep 0x23: panelOn -> hpd -> timing
 *      1125x2436 -> color 32bpp BGRA -> setMode), leaving zero text pages
 *      modified and UnifiedPipeline::start_iboot() complete.
 *   2. Serves 6-core 24A437 XNU RTBuddy(DCP) + AppleDCPLinkServiceSoC
 *      (DCPEndpoint24 / ep 0x37) directly against the live DCP firmware VM.
 *   3. Translates DART-DCP RPC buffers via synced AP DART tables and returns
 *      only compact non-pixel RPC write deltas over AF_UNIX (zero pixel bytes
 *      on the wire; RO Mach DRAM preserved).
 *   4. Captures real hardware disp0 plane scanout writes (+0x50060/+0x50054,
 *      +0x51018/+0x5100c, +0x500b4, +0x500cc, +0x4602c), verifies DART-DISP0
 *      backing pages in RO shared DRAM, emits zero-copy scanout descriptors to
 *      AP's VPhoneDisplaySink, and delivers disp0 frame-complete IRQs (0x10002
 *      bit10) so iphone14d1ydcp.im4p sends real D589 swap completions to XNU.
 * ============================================================================ */

typedef struct vphone_t8110_dcp_vm vphone_t8110_dcp_vm_t;

vphone_t8110_dcp_vm_t *vphone_t8110_dcp_vm_create(
    const char *fw_dir,
    const uint8_t *shared_ram_ro,
    uint64_t dram_base,
    uint64_t dram_size,
    bool trace,
    char *err_buf,
    size_t err_cap);

void vphone_t8110_dcp_vm_destroy(vphone_t8110_dcp_vm_t *vm);

void vphone_t8110_dcp_vm_sync_dart(vphone_t8110_dcp_vm_t *vm, const vphone_t8110_dart_sync_t *sync);

/* Handle one AP-side AppleASCWrapV4 MMIO access (window 0 = DCP0, window 1 = DCP1).
 * Any compact DART-DCP non-pixel RPC write deltas produced by iphone14d1ydcp.im4p
 * are appended to out_dma_buf (serialized vphone_t8110_dma_write_hdr_t + payload),
 * and any newly committed disp0 plane scanout is stored in *out_scanout / *out_has_scanout. */
int vphone_t8110_dcp_vm_ap_mmio(
    vphone_t8110_dcp_vm_t *vm,
    vphone_t8110_mmio_t *m,
    uint32_t *out_irq_levels,
    uint8_t *out_dma_buf,
    uint32_t out_dma_cap,
    uint32_t *out_dma_len,
    vphone_t8110_scanout_t *out_scanout,
    bool *out_has_scanout);

/* Poll/step live DCP VM (e.g. timer callbacks) and drain pending IRQ/DMA/scanout outputs. */
int vphone_t8110_dcp_vm_poll(
    vphone_t8110_dcp_vm_t *vm,
    uint32_t *out_irq_levels,
    uint8_t *out_dma_buf,
    uint32_t out_dma_cap,
    uint32_t *out_dma_len,
    vphone_t8110_scanout_t *out_scanout,
    bool *out_has_scanout);

uint32_t vphone_t8110_dcp_vm_irq_levels(const vphone_t8110_dcp_vm_t *vm);
bool     vphone_t8110_dcp_vm_is_ready(const vphone_t8110_dcp_vm_t *vm);

#ifdef __cplusplus
}
#endif

#endif /* VPHONE_HV_T8110_DCP_VM_H */
