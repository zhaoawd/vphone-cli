#ifndef VPHONE_HV_T8110_GFX_VM_H
#define VPHONE_HV_T8110_GFX_VM_H

#include "vphone_hv_t8110_coproc.h"

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* ============================================================================
 * Pure-C11 Live Unmodified armfw_g14p.im4p Hypervisor VM (--gfx-worker)
 *
 * Runs inside the isolated --gfx-worker process (owning a private Stage-2 VM
 * with AP guest DRAM mapped RW zero-copy at [dram_base, dram_base+dram_size)
 * and unmodified Firmware/agx/armfw_g14p.im4p ("b000") mapped disjointly at
 * 0x9_0000_0000 with zero text pages modified):
 *   1. Loads unmodified armfw_g14p.im4p ("b000" G14P B0) from rkosftab and
 *      populates _rtk_patchbay (PTPB, PTPS, WrAd, CpAd, GptB, PplB, Gx2S)
 *      pointing straight to 24A437 XNU's real SPTM-owned UAT carveouts.
 *   2. Emulates Apple Silicon SPRR/GXF (GENTER #1 / GEXIT) via hardware
 *      breakpoints and dual-view EL1/GL1 shadow stage-1 tables with dynamic
 *      live Gx2S shared-region L2/L3 synchronization against AP DRAM.
 *   3. Bridges 6-core 24A437 XNU RTBuddy(GFX) + AGXFirmwareKextG14RTBuddy +
 *      AGXAcceleratorG14P directly to live armfw_g14p.im4p (100% pass-through
 *      RTKit ep 0/0x20/0x21).
 *   4. Models D16AP SGX Core (0x204000000), SGX Fender / GCPMS / GMGIFAF /
 *      HAT (0x204d00000..0x204e20000), CpAd (0x206000000), and telemetry/PTD
 *      apertures; intercepts real CDM_KICK / VDM_KICK / ISP_KICK hardware
 *      writes, walks live UAT GPU page tables from GptB, executes real G14P
 *      compute/render workloads into AP DRAM / IOSurface, and delivers real
 *      ASC GPU completion IRQs (0x10000) so armfw_g14p retires stamps and
 *      notifies XNU.
 * ============================================================================ */

typedef struct vphone_t8110_gfx_vm vphone_t8110_gfx_vm_t;

typedef struct vphone_t8110_gfx_stats {
    uint64_t rtkit_a2i_msgs;
    uint64_t rtkit_i2a_msgs;
    uint64_t genter_count;
    uint64_t uat_sync_count;
    uint64_t cdm_kicks;
    uint64_t cdm_launches;
    uint64_t usc_threads;
    uint64_t gpu_bytes_written;
    uint64_t vdm_kicks;
    uint64_t vdm_draws;
    uint64_t vdm_triangles;
    uint64_t render3d_kicks;
    uint64_t render3d_pixels;
    uint64_t metal_3d_passes;
    uint64_t gpu_irqs;
    uint64_t mmu_flushes;
    uint32_t changed_text_pages;
    uint32_t fw_ready;
    uint32_t init_data_seen;
    uint32_t metal_active;
} vphone_t8110_gfx_stats_t;

vphone_t8110_gfx_vm_t *vphone_t8110_gfx_vm_create(
    const char *fw_dir,
    const char *member_or_null,
    uint8_t *shared_ram_rw,
    uint64_t dram_base,
    uint64_t dram_size,
    bool trace,
    char *err_buf,
    size_t err_cap);

void vphone_t8110_gfx_vm_destroy(vphone_t8110_gfx_vm_t *vm);

/* Handle one AP-side AppleASCWrapV4 MMIO access (window 0 = GFX_ASC0, window 1 = GFX_ASC1). */
int vphone_t8110_gfx_vm_ap_mmio(
    vphone_t8110_gfx_vm_t *vm,
    vphone_t8110_mmio_t *m,
    uint32_t *out_irq_levels);

/* Poll/step live GFX VM (timers / pending kicks / async firmware work). */
int vphone_t8110_gfx_vm_poll(
    vphone_t8110_gfx_vm_t *vm,
    uint32_t *out_irq_levels);

uint32_t vphone_t8110_gfx_vm_irq_levels(const vphone_t8110_gfx_vm_t *vm);
bool     vphone_t8110_gfx_vm_is_ready(const vphone_t8110_gfx_vm_t *vm);
void     vphone_t8110_gfx_vm_get_stats(const vphone_t8110_gfx_vm_t *vm,
                                       vphone_t8110_gfx_stats_t *out_stats);

#ifdef __cplusplus
}
#endif

#endif /* VPHONE_HV_T8110_GFX_VM_H */
