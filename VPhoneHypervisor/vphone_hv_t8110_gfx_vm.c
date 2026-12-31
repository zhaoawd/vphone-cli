#define _DARWIN_C_SOURCE
#include "vphone_hv_t8110_gfx_vm.h"
#include "vphone_hv_t8110_gfx_metal.h"
#include "vphone_hv.h"
#include "vphone_hv_mmio_access.h"

#include <Hypervisor/Hypervisor.h>
#include <errno.h>
#include <limits.h>
#include <mach-o/loader.h>
#include <mach/mach_time.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

/* ============================================================================
 * Pure-C11 Live Unmodified armfw_g14p.im4p Hypervisor VM (--gfx-worker)
 * ============================================================================ */

#define GFX_PAGE_SIZE            0x4000ULL
#define GFX_PAGE_MASK            (~(GFX_PAGE_SIZE - 1ULL))
#define GFX_TABLE_PAGES          8U
#define GFX_TABLE_BYTES          (GFX_TABLE_PAGES * GFX_PAGE_SIZE) /* 128 KiB */
#define GFX_FIFO_CAP             64U

/* Disjoint private IPA regions inside --gfx-worker's Hypervisor VM
 * (strictly disjoint from AP DRAM [0x8_0000_0000, 0x8_4000_0000)). */
#define GFX_FW_ISOLATED_BASE     0x900000000ULL
#define GFX_EL1_SHADOW_BASE      0x900400000ULL
#define GFX_GL1_SHADOW_BASE      0x900420000ULL
#define GFX_SHARED_MAX_L3_PAGES  255U
#define GFX_SHARED_SHADOW_PAGES  (1U + GFX_SHARED_MAX_L3_PAGES) /* 256 pages = 4 MiB */
#define GFX_SHARED_SHADOW_BYTES  (GFX_SHARED_SHADOW_PAGES * GFX_PAGE_SIZE)
#define GFX_SHARED_EL1_BASE      0x900600000ULL
#define GFX_SHARED_GL1_BASE      0x900a00000ULL

/* D16AP MMIO apertures inside --gfx-worker VM */
#define GFX_SGX_CORE_BASE        0x204000000ULL
#define GFX_SGX_CORE_SIZE        0x000020000ULL
#define GFX_SGX_FENDER_BASE      0x204d00000ULL
#define GFX_SGX_FENDER_SIZE      0x000200000ULL
#define GFX_CPAD_BASE            0x206000000ULL
#define GFX_CPAD_SIZE            0x000400000ULL
#define GFX_ASC0_BASE            0x206400000ULL
#define GFX_ASC0_SIZE            0x00006c000ULL

/* Additional D16AP MMIO regions mapped into Gx2S by unmodified 24A437 XNU AGX */
#define GFX_MCC_PMGR_BASE        0x200f00000ULL
#define GFX_MCC_PMGR_SIZE        0x000040000ULL
#define GFX_PMGR_TEMP_BASE       0x23b000000ULL
#define GFX_PMGR_TEMP_SIZE       0x000400000ULL
#define GFX_ANE_DB_BASE          0x26b450000ULL
#define GFX_ANE_DB_SIZE          0x000020000ULL

/* SGX Core key register offsets */
#define SGX_REG_CYCLE_CNT        0x01048ULL
#define SGX_REG_ACTIVE_CNT       0x01108ULL
#define SGX_REG_ISP_CONTROL      0x10038ULL
#define SGX_REG_ISP_KICK         0x10040ULL
#define SGX_REG_USC_BASE_TA      0x10060ULL
#define SGX_REG_USC_BASE_3D      0x10068ULL
#define SGX_REG_USC_BASE_CDM     0x10070ULL
#define SGX_REG_CDM_PREEMPT      0x10088ULL
#define SGX_REG_3D_TILES         0x100d8ULL
#define SGX_REG_3D_SLOT_SEL      0x100e0ULL
#define SGX_REG_TA_SLOT_SEL      0x100e8ULL
#define SGX_REG_CDM_SLOT_SEL     0x100f0ULL
#define SGX_REG_TA_DIMS          0x10128ULL
#define SGX_REG_TA_TILES         0x101b8ULL
#define SGX_REG_CDM_KICK         0x10180ULL
#define SGX_REG_CDM_RESUME_KICK  0x10188ULL
#define SGX_REG_CDM_CONTEXT      0x10200ULL
#define SGX_REG_TA_CONTEXT       0x10208ULL
#define SGX_REG_3D_CONTEXT       0x10210ULL
#define SGX_REG_GPU_IRQ_ENABLE   0x10a08ULL
#define SGX_REG_GPU_IRQ_STATUS   0x10a10ULL
#define SGX_REG_GPU_IRQ_ACK      0x10a18ULL
#define SGX_REG_TA_COMP_STATUS   0x10a40ULL
#define SGX_REG_TA_COMP_ACK      0x10a48ULL
#define SGX_REG_3D_COMP_STATUS   0x10aa0ULL
#define SGX_REG_3D_COMP_ACK      0x10aa8ULL
#define SGX_REG_CDM_COMP_STATUS  0x10ad0ULL
#define SGX_REG_CDM_COMP_ACK     0x10ad8ULL
#define SGX_REG_3D_DIMS          0x15210ULL
#define SGX_REG_ISP_PREEMPT      0x16020ULL
#define SGX_REG_3D_STATUS        0x16038ULL
#define SGX_REG_TVB_TILEMAP      0x16428ULL
#define SGX_REG_VDM_KICK         0x16850ULL
#define SGX_REG_3D_DRAIN_STATUS  0x16868ULL
#define SGX_REG_3D_FLUSH_CMD     0x16870ULL
#define SGX_REG_VDM_STREAM_BASE  0x16880ULL
#define SGX_REG_VDM_PREEMPT      0x168b0ULL
#define SGX_REG_VDM_STATUS       0x168b8ULL
#define SGX_REG_TVB_SCENE        0x168c0ULL
#define SGX_REG_ATTACH0_START    0x17040ULL
#define SGX_REG_ATTACH0_END      0x17048ULL
#define SGX_REG_MMU_FLUSH_CMD    0x18030ULL
#define SGX_REG_MMU_FLUSH_STATUS 0x18038ULL
#define SGX_REG_CDM_STREAM_START 0x1a420ULL
#define SGX_REG_CDM_STATUS       0x1a450ULL

#define SGX_GPU_IRQ_BIT_TA       0x00000004ULL
#define SGX_GPU_IRQ_BIT_3D       0x00000400ULL
#define SGX_GPU_IRQ_BIT_CDM      0x00020000ULL

#define GFX_PT_INVALID_TABLE     0x000003ffffffc000ULL
#define GFX_PT_INVALID_LEAF      0x000003ffffffc002ULL
#define GFX_PT_PA_MASK           0x0000ffffffffc000ULL
#define GFX_PT_PERM_MASK         ((3ULL << 6) | (3ULL << 53))
#define GFX_PT_NG_BIT            (1ULL << 11)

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

typedef struct {
    uint64_t sp;
    uint64_t elr;
    uint64_t spsr;
    uint64_t far;
    uint64_t esr;
    uint64_t tpidr;
    uint64_t vbar;
} gfx_bank_regs_t;

struct vphone_t8110_gfx_vm {
    bool            trace;
    bool            hv_created;
    bool            vcpu_created;
    hv_vcpu_t       vcpu;
    hv_vcpu_exit_t *vexit;

    /* Shared AP DRAM mapped zero-copy RW at [dram_base, dram_base + dram_size). */
    uint8_t        *shared_ram;
    uint64_t        dram_base;
    uint64_t        dram_size;
    uint64_t        uat_carveout_base;
    uint64_t        gx2s_pa;
    uint64_t        gptb_pa;
    uint64_t        pplb_pa;

    /* armfw_g14p.im4p ("b000") is staged directly inside the iBoot-carved-out
     * iop-gfx-nub region [uat_carveout_base + 0x100000, +0x200000) in shared AP DRAM
     * so XNU RTBuddy(GFX)::slaveMemoryFromIOPPhys resolves firmware buffers natively! */
    uint64_t        fw_pa;
    uint8_t        *storage; /* Points into shared_ram + (fw_pa - dram_base) */
    size_t          storage_size;
    size_t          code_bytes;
    size_t          image_mem_len;
    size_t          entry_offset;
    uint64_t        va_base;
    size_t          tables_offset;
    size_t          tables_size;
    uint64_t        guest_tables_pa;
    uint8_t        *text_orig;

    /* Dual-view EL1 / GL1 shadow stage-1 tables for firmware's 8-page _rtk_page_tables. */
    uint8_t        *el1_shadow;
    uint8_t        *gl1_shadow;
    uint8_t        *shared_el1_shadow;
    uint8_t        *shared_gl1_shadow;
    bool            shadow_active;
    uint64_t        saved_ttbr0;
    uint64_t        guest_ttbr1;
    uint64_t        guest_tcr;
    uint64_t        shared_hash;
    uint32_t        asid_gen; /* rotates ASID pairs (1..120) when Gx2S changes */

    /* Hardware breakpoint slots for GENTER #1 / GEXIT interception. */
    uint64_t        enter_vas[5];
    uint32_t        enter_count;
    uint64_t        exit_vas[5];
    uint32_t        exit_count;
    bool            bpts_armed;

    /* SPRR / GXF virtual state */
    uint64_t        sprr_config;
    uint64_t        sprr_el0;
    uint64_t        sprr_el1;
    uint64_t        sprr_slots[16];
    uint64_t        gxf_config;
    uint64_t        gxf_entry;
    uint64_t        gxf_entry_sec;
    uint64_t        gxf_vbar;
    bool            gl1_active;
    bool            gl1_first_done;
    uint64_t        gl1_call_pc;
    uint64_t        gl1_caller_cpsr;
    gfx_bank_regs_t inactive_bank;

    /* Icestorm/ASC CPU system registers & timer */
    uint64_t        ehid3, ehid4, ehid10, hid8, ehid20;
    uint64_t        ctx_ptr;
    uint32_t        aon_ctl;
    uint32_t        pre_llc_flush;
    uint64_t        cntp_ctl;
    uint64_t        cntp_cval;
    uint64_t        vtime_offset;
    bool            cntp_cval_valid;

    /* CpAd registers (0x206000000) */
    uint32_t        cpad_control;
    uint64_t        cpad_cluster_cfg;

    /* GFX-side ASCv4 IOP mailbox & IRQ controller (0x206400000) */
    uint32_t        iop_ctl_40;
    uint32_t        iop_ctl_400;
    uint32_t        iop_ctl_80c;
    uint32_t        iop_masks[6];
    uint32_t        iop_ipi;
    uint32_t        iop_ipi_b;
    uint32_t        iop_fifo_mask;
    uint32_t        iop_reg_1000;
    uint32_t        iop_reg_1004;
    uint32_t        iop_reg_4120;
    uint32_t        iop_reg_4128;
    gfx_fifo_t      iop_in;  /* AP -> GFX IOP */
    gfx_fifo_t      iop_out; /* GFX IOP -> AP */

    /* AP-side AppleASCWrapV4 registers (facing 6-core 24A437 XNU RTBuddy(GFX)) */
    uint32_t        ap_cpu_ctrl;
    uint32_t        ap_akf_8000;
    uint32_t        ap_wrap_1004;
    uint32_t        ap_wrap_1014;
    uint32_t        ap_aux_regs[128];
    uint64_t        ap_cpad_reg;
    uint32_t        ap_irq_levels;
    bool            fw_booted;

    /* SGX Core (0x204000000) & SGX Fender (0x204d00000) hardware state */
    uint32_t       *sgx_core_words;   /* 128 KiB / 4 */
    uint32_t       *sgx_fender_words; /* 2 MiB / 4 */
    uint64_t        sgx_gpu_irq_status;
    uint64_t        sgx_ta_comp_mask;
    uint64_t        sgx_3d_comp_mask;
    uint64_t        sgx_cdm_comp_mask;
    uint64_t        sgx_3d_status;
    uint64_t        sgx_cycle_cnt;
    uint64_t        sgx_active_cnt;
    uint64_t        sgx_last_cdm_slot_mask;
    uint64_t        sgx_last_ta_slot_mask;
    uint64_t        sgx_last_3d_slot_mask;

    /* Telemetry / PMGR / PTD / ANE scratch register backing */
    uint32_t        aux_mmio_regs[1024];

    /* H31 Live G14P TVB Scene (produced by StartTA/VDM_KICK, consumed by Start3D/ISP_KICK)
     * + optional host Apple Silicon Metal 3D renderer + BGRA8 bounce buffer. */
    struct {
        bool                      valid;
        uint32_t                  ctx_id;
        uint64_t                  target_va;
        uint32_t                  width;
        uint32_t                  height;
        uint32_t                  stride;
        vphone_t8110_3d_pass_t    pass;
        vphone_t8110_3d_vertex_t  vertices[VPHONE_T8110_3D_MAX_VERTS];
        uint64_t                  draw_tex_va[VPHONE_T8110_3D_MAX_DRAWS];
        uint32_t                  draw_tex_tiled[VPHONE_T8110_3D_MAX_DRAWS];
        uint32_t                  draw_tex_tile_side[VPHONE_T8110_3D_MAX_DRAWS];
    } tvb;
    vphone_t8110_gfx_metal_t *metal;
    uint8_t                  *fb_bounce;
    size_t                    fb_bounce_cap;

    vphone_t8110_gfx_stats_t stats;
};

static void set_err(char *buf, size_t cap, const char *msg) {
    if (buf && cap > 0) snprintf(buf, cap, "%s", msg ? msg : "unknown error");
}

static inline uint32_t rd32_le(const uint8_t *p) { uint32_t v; memcpy(&v, p, 4); return v; }
static inline uint64_t rd64_le(const uint8_t *p) { uint64_t v; memcpy(&v, p, 8); return v; }
static inline void wr64_le(uint8_t *p, uint64_t v) { memcpy(p, &v, 8); }

/* ==================== FIFO Helpers ==================== */

static void fifo_reset(gfx_fifo_t *f, bool enabled) {
    memset(f, 0, sizeof(*f));
    f->enabled = enabled;
}

static bool fifo_push(gfx_fifo_t *f, uint8_t ep, uint64_t data) {
    if (!f->enabled) return false;
    if (f->count >= GFX_FIFO_CAP) { f->overflow = true; return false; }
    f->entries[f->tail].ep = ep;
    f->entries[f->tail].data = data;
    f->tail = (f->tail + 1U) % GFX_FIFO_CAP;
    f->count++;
    return true;
}

static bool fifo_pop(gfx_fifo_t *f, gfx_msg_t *out) {
    if (!f->enabled || f->count == 0U) return false;
    if (out) *out = f->entries[f->head];
    f->head = (f->head + 1U) % GFX_FIFO_CAP;
    f->count--;
    return true;
}

static uint32_t fifo_status(const gfx_fifo_t *f) {
    uint32_t v = f->enabled ? 1U : 0U;
    if (f->overflow) v |= 2U;
    v |= (f->tail & 0xfU) << 8;
    v |= (f->head & 0xfU) << 12;
    if (f->count == 0U) v |= (1U << 17);
    if (f->count >= GFX_FIFO_CAP) v |= (1U << 16);
    v |= (f->count & 0x1fU) << 20;
    return v;
}

static void fifo_config(gfx_fifo_t *f, uint32_t v) {
    if (v & 1U) f->enabled = true;
    if (v & 2U) f->overflow = false;
}

/* ==================== Physical Timer ==================== */

static uint64_t gfx_now(const vphone_t8110_gfx_vm_t *vm) {
    return mach_absolute_time() + vm->vtime_offset;
}

static bool gfx_timer_pending(const vphone_t8110_gfx_vm_t *vm) {
    if ((vm->cntp_ctl & 1ULL) == 0ULL || (vm->cntp_ctl & 2ULL) != 0ULL || !vm->cntp_cval_valid) {
        return false;
    }
    return (int64_t)(gfx_now(vm) - vm->cntp_cval) >= 0;
}

/* ==================== Dual-View EL1/GL1 SPRR Shadow Page Tables ==================== */

static uint64_t gfx_translate_sprr_leaf(uint64_t desc, uint64_t sprr_el1, bool guarded) {
    if (desc == 0ULL || desc == GFX_PT_INVALID_LEAF || (desc & 3ULL) != 3ULL) return 0ULL;
    uint32_t idx = (uint32_t)((((desc >> 6) & 3ULL) << 2) | ((desc >> 53) & 3ULL));
    uint32_t nibble = (uint32_t)((sprr_el1 >> (idx * 4U)) & 0xfU);
    uint32_t perm;
    if (guarded) {
        perm = (nibble >> 2) & 3U;
    } else {
        if (nibble == 7U) perm = 0U;
        else perm = nibble & 3U;
    }
    if (perm == 0U) return 0ULL;
    /* Preserve PA, AttrIndx, SH, AF; force nG=1; clear SW bits [58:55] and raw SPRR perm bits. */
    uint64_t preserved = (desc & ~(GFX_PT_PERM_MASK | (0xfULL << 55))) | GFX_PT_NG_BIT;
    uint64_t bits = 0ULL;
    switch (perm) {
    case 1U: bits = (2ULL << 6) | (1ULL << 54); break; /* RX: AP=10 RO, PXN=0, UXN=1 */
    case 2U: bits = (2ULL << 6) | (3ULL << 53); break; /* RO: AP=10 RO, PXN=1, UXN=1 */
    case 3U: bits = (0ULL << 6) | (3ULL << 53); break; /* RW: AP=00 RW, PXN=1, UXN=1 */
    default: return 0ULL;
    }
    return preserved | bits;
}

static uint64_t gfx_translate_uat_shared_leaf(uint64_t desc, uint64_t sprr_el1, bool guarded) {
    if (desc == 0ULL || desc == GFX_PT_INVALID_LEAF || (desc & 3ULL) != 3ULL) return 0ULL;
    /* Real 24A437 XNU AGXUAT writes GPU UAT leaves with bit 55 (0x0080_0000_0000_0000) set
     * and standard ARM64 AP[2] (bit 7: 0=RW, 1=RO) rather than b000's internal SPRR indices. */
    if ((desc & (1ULL << 55)) != 0ULL) {
        uint64_t preserved = (desc & ~(GFX_PT_PERM_MASK | (0xfULL << 55))) | GFX_PT_NG_BIT;
        bool ro = ((desc & (1ULL << 7)) != 0ULL);
        uint64_t bits = ro
            ? ((2ULL << 6) | (3ULL << 53))  /* EL1 RO, NX */
            : ((0ULL << 6) | (3ULL << 53)); /* EL1 RW, NX */
        return preserved | bits;
    }
    return gfx_translate_sprr_leaf(desc, sprr_el1, guarded);
}

static inline uint64_t fnv1a_step(uint64_t h, uint64_t v) {
    h ^= v;
    h *= 1099511628211ULL;
    return h;
}

static void gfx_select_shadow_ttbr(vphone_t8110_gfx_vm_t *vm) {
    if (!vm->shadow_active) return;
    uint64_t root = vm->gl1_active ? GFX_GL1_SHADOW_BASE : GFX_EL1_SHADOW_BASE;
    uint64_t base_asid = (uint64_t)(1U + ((vm->asid_gen % 120U) * 2U));
    uint64_t asid = vm->gl1_active ? (base_asid + 1ULL) : base_asid;
    (void)hv_vcpu_set_sys_reg(vm->vcpu, HV_SYS_REG_TTBR1_EL1, root);
    (void)hv_vcpu_set_sys_reg(vm->vcpu, HV_SYS_REG_TTBR0_EL1,
                              (asid << 48) | (vm->saved_ttbr0 & 0x0000ffffffffffffULL));
}

/* Synchronize live 24A437 XNU Gx2S L2 + child L3 tables in AP DRAM into our
 * dual-view EL1/GL1 shadow shared-region pool. Returns true if tables changed. */
static bool gfx_sync_shared_uat_tables(vphone_t8110_gfx_vm_t *vm, bool force) {
    if (!vm->shared_ram || !vm->shared_el1_shadow || !vm->shared_gl1_shadow) return false;
    if (vm->gx2s_pa < vm->dram_base || vm->gx2s_pa + GFX_PAGE_SIZE > vm->dram_base + vm->dram_size) {
        return false;
    }
    const uint8_t *l2_raw = vm->shared_ram + (vm->gx2s_pa - vm->dram_base);
    uint64_t h = 14695981039346656037ULL;
    h = fnv1a_step(h, vm->sprr_el1);
    for (uint32_t i = 0; i < 2048U; i++) {
        uint64_t l2 = rd64_le(l2_raw + (size_t)i * 8U);
        if (l2 == 0ULL || l2 == GFX_PT_INVALID_TABLE) continue;
        h = fnv1a_step(h, ((uint64_t)i << 32) ^ l2);
        if ((l2 & 3ULL) == 3ULL) {
            uint64_t l3_pa = l2 & GFX_PT_PA_MASK;
            if (l3_pa >= vm->dram_base && l3_pa + GFX_PAGE_SIZE <= vm->dram_base + vm->dram_size) {
                const uint8_t *l3_raw = vm->shared_ram + (l3_pa - vm->dram_base);
                for (uint32_t j = 0; j < 2048U; j++) {
                    uint64_t leaf = rd64_le(l3_raw + (size_t)j * 8U);
                    if (leaf != 0ULL && leaf != GFX_PT_INVALID_LEAF) {
                        h = fnv1a_step(h, ((uint64_t)j << 16) ^ leaf);
                    }
                }
            }
        }
    }
    if (!force && h == vm->shared_hash) return false;
    vm->shared_hash = h;

    memset(vm->shared_el1_shadow, 0, GFX_PAGE_SIZE);
    memset(vm->shared_gl1_shadow, 0, GFX_PAGE_SIZE);
    uint32_t next_slot = 1U;
    uint32_t total_leaves = 0U;

    for (uint32_t i = 0; i < 2048U; i++) {
        uint64_t l2 = rd64_le(l2_raw + (size_t)i * 8U);
        if (l2 == 0ULL || l2 == GFX_PT_INVALID_TABLE || (l2 & 3ULL) != 3ULL) continue;
        uint64_t l3_pa = l2 & GFX_PT_PA_MASK;
        if (l3_pa < vm->dram_base || l3_pa + GFX_PAGE_SIZE > vm->dram_base + vm->dram_size) continue;
        if (next_slot >= GFX_SHARED_SHADOW_PAGES) break;

        uint32_t slot = next_slot++;
        uint64_t el1_l3_ipa = GFX_SHARED_EL1_BASE + (uint64_t)slot * GFX_PAGE_SIZE;
        uint64_t gl1_l3_ipa = GFX_SHARED_GL1_BASE + (uint64_t)slot * GFX_PAGE_SIZE;
        wr64_le(vm->shared_el1_shadow + (size_t)i * 8U, el1_l3_ipa | 0x403ULL);
        wr64_le(vm->shared_gl1_shadow + (size_t)i * 8U, gl1_l3_ipa | 0x403ULL);

        const uint8_t *l3_raw = vm->shared_ram + (l3_pa - vm->dram_base);
        uint8_t *el1_l3 = vm->shared_el1_shadow + (size_t)slot * GFX_PAGE_SIZE;
        uint8_t *gl1_l3 = vm->shared_gl1_shadow + (size_t)slot * GFX_PAGE_SIZE;
        for (uint32_t j = 0; j < 2048U; j++) {
            uint64_t leaf = rd64_le(l3_raw + (size_t)j * 8U);
            if (leaf == 0ULL || leaf == GFX_PT_INVALID_LEAF) {
                wr64_le(el1_l3 + (size_t)j * 8U, 0ULL);
                wr64_le(gl1_l3 + (size_t)j * 8U, 0ULL);
            } else {
                wr64_le(el1_l3 + (size_t)j * 8U, gfx_translate_uat_shared_leaf(leaf, vm->sprr_el1, false));
                wr64_le(gl1_l3 + (size_t)j * 8U, gfx_translate_uat_shared_leaf(leaf, vm->sprr_el1, true));
                total_leaves++;
            }
        }
    }

    vm->asid_gen++;
    vm->stats.uat_sync_count++;
    if (vm->shadow_active) gfx_select_shadow_ttbr(vm);
    if (vm->trace) {
        fprintf(stderr, "[GFX-VM] Gx2S sync #%llu: l3_tables=%u leaves=%u asid_gen=%u\n",
                (unsigned long long)vm->stats.uat_sync_count, next_slot - 1U, total_leaves, vm->asid_gen);
    }
    return true;
}

/* Re-synthesize the firmware's 8-page _rtk_page_tables into EL1 & GL1 shadow banks. */
static void gfx_resynth_fw_shadow_tables(vphone_t8110_gfx_vm_t *vm) {
    const uint8_t *gt = vm->storage + vm->tables_offset;
    memset(vm->el1_shadow, 0, GFX_TABLE_BYTES);
    memset(vm->gl1_shadow, 0, GFX_TABLE_BYTES);

    /* Walk L1 (page 0) -> L2 -> L3 inside the 8-page table window, rewriting L1[2] -> Gx2S. */
    uint8_t page_level[GFX_TABLE_PAGES];
    memset(page_level, 0, sizeof(page_level));
    page_level[0] = 1U;

    for (uint32_t i = 0; i < 2048U; i++) {
        uint64_t d = rd64_le(gt + (size_t)i * 8U);
        if (d == 0ULL || d == GFX_PT_INVALID_TABLE || (d & 3ULL) != 3ULL) continue;
        uint64_t next_pa = d & GFX_PT_PA_MASK;
        if (next_pa == vm->gx2s_pa) {
            wr64_le(vm->el1_shadow + (size_t)i * 8U, GFX_SHARED_EL1_BASE | 0x403ULL);
            wr64_le(vm->gl1_shadow + (size_t)i * 8U, GFX_SHARED_GL1_BASE | 0x403ULL);
            continue;
        }
        if (next_pa >= vm->guest_tables_pa && next_pa < vm->guest_tables_pa + GFX_TABLE_BYTES) {
            uint32_t child = (uint32_t)((next_pa - vm->guest_tables_pa) / GFX_PAGE_SIZE);
            if (child < GFX_TABLE_PAGES) {
                page_level[child] = 2U;
                uint64_t off_bytes = (uint64_t)child * GFX_PAGE_SIZE;
                wr64_le(vm->el1_shadow + (size_t)i * 8U, (GFX_EL1_SHADOW_BASE + off_bytes) | (d & ~GFX_PT_PA_MASK));
                wr64_le(vm->gl1_shadow + (size_t)i * 8U, (GFX_GL1_SHADOW_BASE + off_bytes) | (d & ~GFX_PT_PA_MASK));
            }
        }
    }

    for (uint32_t p = 1U; p < GFX_TABLE_PAGES; p++) {
        if (page_level[p] != 2U) continue;
        const uint8_t *l2p = gt + (size_t)p * GFX_PAGE_SIZE;
        uint8_t *el1_l2 = vm->el1_shadow + (size_t)p * GFX_PAGE_SIZE;
        uint8_t *gl1_l2 = vm->gl1_shadow + (size_t)p * GFX_PAGE_SIZE;
        for (uint32_t i = 0; i < 2048U; i++) {
            uint64_t d = rd64_le(l2p + (size_t)i * 8U);
            if (d == 0ULL || d == GFX_PT_INVALID_TABLE || (d & 3ULL) != 3ULL) continue;
            uint64_t next_pa = d & GFX_PT_PA_MASK;
            if (next_pa >= vm->guest_tables_pa && next_pa < vm->guest_tables_pa + GFX_TABLE_BYTES) {
                uint32_t child = (uint32_t)((next_pa - vm->guest_tables_pa) / GFX_PAGE_SIZE);
                if (child < GFX_TABLE_PAGES) {
                    page_level[child] = 3U;
                    uint64_t off_bytes = (uint64_t)child * GFX_PAGE_SIZE;
                    wr64_le(el1_l2 + (size_t)i * 8U, (GFX_EL1_SHADOW_BASE + off_bytes) | (d & ~GFX_PT_PA_MASK));
                    wr64_le(gl1_l2 + (size_t)i * 8U, (GFX_GL1_SHADOW_BASE + off_bytes) | (d & ~GFX_PT_PA_MASK));
                }
            }
        }
    }

    for (uint32_t p = 1U; p < GFX_TABLE_PAGES; p++) {
        if (page_level[p] != 3U) continue;
        const uint8_t *l3p = gt + (size_t)p * GFX_PAGE_SIZE;
        uint8_t *el1_l3 = vm->el1_shadow + (size_t)p * GFX_PAGE_SIZE;
        uint8_t *gl1_l3 = vm->gl1_shadow + (size_t)p * GFX_PAGE_SIZE;
        for (uint32_t i = 0; i < 2048U; i++) {
            uint64_t leaf = rd64_le(l3p + (size_t)i * 8U);
            if (leaf == 0ULL || leaf == GFX_PT_INVALID_LEAF) continue;
            wr64_le(el1_l3 + (size_t)i * 8U, gfx_translate_sprr_leaf(leaf, vm->sprr_el1, false));
            wr64_le(gl1_l3 + (size_t)i * 8U, gfx_translate_sprr_leaf(leaf, vm->sprr_el1, true));
        }
    }
}

static bool gfx_activate_shadow_tables(vphone_t8110_gfx_vm_t *vm) {
    if (vm->shadow_active) return true;
    (void)hv_vcpu_get_sys_reg(vm->vcpu, HV_SYS_REG_TTBR0_EL1, &vm->saved_ttbr0);
    (void)hv_vcpu_get_sys_reg(vm->vcpu, HV_SYS_REG_TTBR1_EL1, &vm->guest_ttbr1);
    (void)hv_vcpu_get_sys_reg(vm->vcpu, HV_SYS_REG_TCR_EL1, &vm->guest_tcr);

    gfx_sync_shared_uat_tables(vm, true);
    gfx_resynth_fw_shadow_tables(vm);

    if (hv_vm_protect(vm->guest_tables_pa, GFX_TABLE_BYTES, HV_MEMORY_READ) != HV_SUCCESS) {
        return false;
    }
    vm->shadow_active = true;
    gfx_select_shadow_ttbr(vm);
    return true;
}

static void gfx_swap_bank_regs(vphone_t8110_gfx_vm_t *vm) {
    gfx_bank_regs_t cur = {0};
    (void)hv_vcpu_get_sys_reg(vm->vcpu, HV_SYS_REG_SP_EL1,    &cur.sp);
    (void)hv_vcpu_get_sys_reg(vm->vcpu, HV_SYS_REG_ELR_EL1,   &cur.elr);
    (void)hv_vcpu_get_sys_reg(vm->vcpu, HV_SYS_REG_SPSR_EL1,  &cur.spsr);
    (void)hv_vcpu_get_sys_reg(vm->vcpu, HV_SYS_REG_FAR_EL1,   &cur.far);
    (void)hv_vcpu_get_sys_reg(vm->vcpu, HV_SYS_REG_ESR_EL1,   &cur.esr);
    (void)hv_vcpu_get_sys_reg(vm->vcpu, HV_SYS_REG_TPIDR_EL1, &cur.tpidr);
    (void)hv_vcpu_get_sys_reg(vm->vcpu, HV_SYS_REG_VBAR_EL1,  &cur.vbar);

    (void)hv_vcpu_set_sys_reg(vm->vcpu, HV_SYS_REG_SP_EL1,    vm->inactive_bank.sp);
    (void)hv_vcpu_set_sys_reg(vm->vcpu, HV_SYS_REG_ELR_EL1,   vm->inactive_bank.elr);
    (void)hv_vcpu_set_sys_reg(vm->vcpu, HV_SYS_REG_SPSR_EL1,  vm->inactive_bank.spsr);
    (void)hv_vcpu_set_sys_reg(vm->vcpu, HV_SYS_REG_FAR_EL1,   vm->inactive_bank.far);
    (void)hv_vcpu_set_sys_reg(vm->vcpu, HV_SYS_REG_ESR_EL1,   vm->inactive_bank.esr);
    (void)hv_vcpu_set_sys_reg(vm->vcpu, HV_SYS_REG_TPIDR_EL1, vm->inactive_bank.tpidr);
    (void)hv_vcpu_set_sys_reg(vm->vcpu, HV_SYS_REG_VBAR_EL1,  vm->inactive_bank.vbar);

    vm->inactive_bank = cur;
}

static void gfx_arm_genter_gexit_bpts(vphone_t8110_gfx_vm_t *vm) {
    if (vm->bpts_armed) return;
    static const hv_sys_reg_t k_bvr[5] = {
        HV_SYS_REG_DBGBVR1_EL1, HV_SYS_REG_DBGBVR2_EL1, HV_SYS_REG_DBGBVR3_EL1,
        HV_SYS_REG_DBGBVR4_EL1, HV_SYS_REG_DBGBVR5_EL1,
    };
    static const hv_sys_reg_t k_bcr[5] = {
        HV_SYS_REG_DBGBCR1_EL1, HV_SYS_REG_DBGBCR2_EL1, HV_SYS_REG_DBGBCR3_EL1,
        HV_SYS_REG_DBGBCR4_EL1, HV_SYS_REG_DBGBCR5_EL1,
    };
    uint32_t slot = 0U;
    for (uint32_t i = 0; i < vm->enter_count && slot < 5U; i++, slot++) {
        (void)hv_vcpu_set_sys_reg(vm->vcpu, k_bvr[slot], vm->enter_vas[i]);
        (void)hv_vcpu_set_sys_reg(vm->vcpu, k_bcr[slot], 0x1e3ULL);
    }
    for (uint32_t i = 0; i < vm->exit_count && slot < 5U; i++, slot++) {
        (void)hv_vcpu_set_sys_reg(vm->vcpu, k_bvr[slot], vm->exit_vas[i]);
        (void)hv_vcpu_set_sys_reg(vm->vcpu, k_bcr[slot], 0x1e3ULL);
    }
    uint64_t mdscr = 0ULL;
    (void)hv_vcpu_get_sys_reg(vm->vcpu, HV_SYS_REG_MDSCR_EL1, &mdscr);
    (void)hv_vcpu_set_sys_reg(vm->vcpu, HV_SYS_REG_MDSCR_EL1, mdscr | 0xa000ULL);
    vm->bpts_armed = true;
}

/* ==================== Live UAT GPU VA Translation & Memory Access ==================== */

static bool gfx_uat_translate_gpu_va(const vphone_t8110_gfx_vm_t *vm, uint32_t ctx_id,
                                     uint64_t gpu_va, uint64_t *out_pa) {
    if (!vm->shared_ram || ctx_id >= 64U) return false;
    if (vm->gptb_pa < vm->dram_base || vm->gptb_pa + GFX_PAGE_SIZE > vm->dram_base + vm->dram_size) return false;
    /* TTBAT entry is 16 bytes per context: [0]=TTBR0 (user), [1]=TTBR1 (kernel). */
    const uint8_t *ttbat = vm->shared_ram + (vm->gptb_pa - vm->dram_base);
    bool is_hi = (gpu_va >> 63) != 0ULL;
    uint64_t ttbr = rd64_le(ttbat + (size_t)ctx_id * 16U + (is_hi ? 8U : 0U));
    if ((ttbr & 1ULL) == 0ULL) return false;
    uint64_t l1_pa = ttbr & GFX_PT_PA_MASK;
    if (l1_pa < vm->dram_base || l1_pa + GFX_PAGE_SIZE > vm->dram_base + vm->dram_size) return false;

    uint32_t l1_idx = (uint32_t)((gpu_va >> 36) & 0x7U);
    uint32_t l2_idx = (uint32_t)((gpu_va >> 25) & 0x7ffU);
    uint32_t l3_idx = (uint32_t)((gpu_va >> 14) & 0x7ffU);
    uint64_t pg_off = gpu_va & 0x3fffULL;

    uint64_t l1e = rd64_le(vm->shared_ram + (l1_pa - vm->dram_base) + (size_t)l1_idx * 8U);
    if ((l1e & 3ULL) != 3ULL) return false;
    uint64_t l2_pa = l1e & GFX_PT_PA_MASK;
    if (l2_pa < vm->dram_base || l2_pa + GFX_PAGE_SIZE > vm->dram_base + vm->dram_size) return false;

    uint64_t l2e = rd64_le(vm->shared_ram + (l2_pa - vm->dram_base) + (size_t)l2_idx * 8U);
    if ((l2e & 3ULL) != 3ULL) return false;
    uint64_t l3_pa = l2e & GFX_PT_PA_MASK;
    if (l3_pa < vm->dram_base || l3_pa + GFX_PAGE_SIZE > vm->dram_base + vm->dram_size) return false;

    uint64_t l3e = rd64_le(vm->shared_ram + (l3_pa - vm->dram_base) + (size_t)l3_idx * 8U);
    if ((l3e & 3ULL) != 3ULL) return false;
    uint64_t pa = (l3e & GFX_PT_PA_MASK) | pg_off;
    if (pa < vm->dram_base || pa >= vm->dram_base + vm->dram_size) return false;
    *out_pa = pa;
    return true;
}

static bool gfx_uat_read(const vphone_t8110_gfx_vm_t *vm, uint32_t ctx_id,
                         uint64_t gpu_va, void *dst, size_t len) {
    uint8_t *out = (uint8_t *)dst;
    size_t done = 0U;
    while (done < len) {
        uint64_t cur = gpu_va + done;
        uint64_t pa = 0ULL;
        if (!gfx_uat_translate_gpu_va(vm, ctx_id, cur, &pa)) return false;
        size_t chunk = (size_t)(GFX_PAGE_SIZE - (cur & (GFX_PAGE_SIZE - 1ULL)));
        if (chunk > len - done) chunk = len - done;
        if (pa - vm->dram_base + chunk > vm->dram_size) return false;
        memcpy(out + done, vm->shared_ram + (pa - vm->dram_base), chunk);
        done += chunk;
    }
    return true;
}

static bool gfx_uat_write(vphone_t8110_gfx_vm_t *vm, uint32_t ctx_id,
                          uint64_t gpu_va, const void *src, size_t len) {
    const uint8_t *in = (const uint8_t *)src;
    size_t done = 0U;
    while (done < len) {
        uint64_t cur = gpu_va + done;
        uint64_t pa = 0ULL;
        if (!gfx_uat_translate_gpu_va(vm, ctx_id, cur, &pa)) return false;
        size_t chunk = (size_t)(GFX_PAGE_SIZE - (cur & (GFX_PAGE_SIZE - 1ULL)));
        if (chunk > len - done) chunk = len - done;
        if (pa - vm->dram_base + chunk > vm->dram_size) return false;
        memcpy(vm->shared_ram + (pa - vm->dram_base), in + done, chunk);
        done += chunk;
    }
    return true;
}

/* ==================== Real G14P CDM + USC Compute Shader Executor ==================== */

typedef enum {
    GFX_USC_EXPR_INPUT = 0,
    GFX_USC_EXPR_CONST_U32,
    GFX_USC_EXPR_CONST_F32,
    GFX_USC_EXPR_ADD,
    GFX_USC_EXPR_MUL,
    GFX_USC_EXPR_FMADD,
    GFX_USC_EXPR_SAT
} gfx_usc_expr_op_t;

typedef struct {
    gfx_usc_expr_op_t op;
    int32_t  a, b, c;
    uint32_t bits;
} gfx_usc_expr_t;

typedef struct {
    gfx_usc_expr_t exprs[256];
    uint32_t expr_count;
    int32_t  reg_val[128];
    int32_t  reserved_reg;
    uint32_t input_width;
    uint32_t output_width;
    int32_t  outputs[4];
    bool     has_input;
} gfx_usc_prog_t;

static inline uint32_t usc_bits(uint64_t word, uint32_t start, uint32_t width) {
    return (uint32_t)((word >> start) & ((1ULL << width) - 1ULL));
}

static inline float u32_to_f32(uint32_t u) { float f; memcpy(&f, &u, 4); return f; }
static inline uint32_t f32_to_u32(float f) { uint32_t u; memcpy(&u, &f, 4); return u; }

static int32_t gfx_usc_emit(gfx_usc_prog_t *p, gfx_usc_expr_op_t op, int32_t a, int32_t b, int32_t c, uint32_t bits) {
    if (p->expr_count >= 256U) return -1;
    uint32_t idx = p->expr_count++;
    p->exprs[idx].op = op;
    p->exprs[idx].a = a;
    p->exprs[idx].b = b;
    p->exprs[idx].c = c;
    p->exprs[idx].bits = bits;
    return (int32_t)idx;
}

static int32_t gfx_usc_source(gfx_usc_prog_t *p, uint64_t word, uint32_t start, uint32_t high) {
    uint32_t index = usc_bits(word, start, 6U) | (usc_bits(word, high, 2U) << 6);
    uint32_t kind = usc_bits(word, start + 6U, 4U);
    if (kind == 0U) {
        uint32_t exponent = (index >> 4) & 7U;
        uint32_t mantissa = index & 15U;
        float mag = (exponent == 0U)
            ? ((float)mantissa / 64.0f)
            : ((float)(16U + mantissa) / (float)(1U << (7U - exponent)));
        float val = (index & 128U) ? -mag : mag;
        return gfx_usc_emit(p, GFX_USC_EXPR_CONST_F32, 0, 0, 0, f32_to_u32(val));
    }
    if (kind == 9U || kind == 10U || kind == 11U) {
        if ((index & 1U) != 0U || (index / 2U) >= 128U) return -1;
        return p->reg_val[index / 2U];
    }
    return -1;
}

static bool gfx_usc_decode_program(const vphone_t8110_gfx_vm_t *vm, uint32_t ctx_id,
                                   uint64_t code_va, gfx_usc_prog_t *out) {
    memset(out, 0, sizeof(*out));
    for (uint32_t i = 0; i < 128U; i++) out->reg_val[i] = -1;
    out->reserved_reg = -1;

    uint32_t off = 0U;
    bool waiting = false;
    for (uint32_t ic = 0U; ic < 256U && off < 4096U; ic++) {
        uint8_t b2[2];
        if (!gfx_uat_read(vm, ctx_id, code_va + off, b2, 2U)) return false;
        uint16_t prefix = (uint16_t)((uint16_t)b2[0] | ((uint16_t)b2[1] << 8));
        uint32_t opcode = prefix & 0x7fU;
        bool extended = (prefix & 0x8000U) != 0U;
        uint32_t len = 0U;
        switch (opcode) {
        case 0x72U: len = 4U; break;
        case 0x05U:
        case 0x45U: len = 8U; break;
        case 0x38U:
        case 0x08U: len = 2U; break;
        case 0x62U:
        case 0x7eU: if (extended) return false; len = 6U; break;
        case 0x1aU:
        case 0x2aU:
        case 0x5aU:
        case 0x6aU: len = extended ? 6U : 4U; break;
        case 0x3aU:
        case 0x7aU: len = extended ? 8U : 6U; break;
        default: return false;
        }
        uint64_t word = (uint64_t)prefix;
        if (len > 2U) {
            uint8_t tail[6];
            if (!gfx_uat_read(vm, ctx_id, code_va + off + 2U, tail, len - 2U)) return false;
            for (uint32_t k = 0U; k < len - 2U; k++) {
                word |= ((uint64_t)tail[k]) << (16U + 8U * k);
            }
        }
        if (out->reserved_reg < 0 && opcode != 0x72U) return false;
        if (waiting && opcode != 0x38U) return false;
        if (out->output_width > 0U && opcode != 0x08U) return false;

        if (opcode == 0x72U) { /* get_sr */
            if (extended || out->reserved_reg >= 0 || (word >> 16) != 0x0410ULL) return false;
            if (usc_bits(word, 8U, 2U) != 1U) return false;
            out->reserved_reg = (int32_t)(usc_bits(word, 10U, 5U) | (usc_bits(word, 28U, 2U) << 5));
        } else if (opcode == 0x05U || opcode == 0x45U) { /* device_load / device_store */
            uint32_t target = usc_bits(word, 10U, 6U) | (usc_bits(word, 40U, 2U) << 6);
            uint32_t index  = usc_bits(word, 20U, 4U) | (usc_bits(word, 32U, 4U) << 4);
            uint32_t mask   = usc_bits(word, 52U, 4U);
            uint32_t base   = usc_bits(word, 16U, 4U) | (usc_bits(word, 36U, 4U) << 4);
            if (usc_bits(word, 0U, 6U) != 5U || usc_bits(word, 7U, 3U) != 2U ||
                usc_bits(word, 24U, 8U) != 14U || usc_bits(word, 44U, 4U) != 12U ||
                usc_bits(word, 48U, 4U) != 2U || usc_bits(word, 56U, 8U) != 0U ||
                (target & 1U) != 0U || (index & 1U) != 0U) return false;
            uint32_t lanes = 0U;
            if (mask == 1U && usc_bits(word, 42U, 2U) == 0U) lanes = 1U;
            else if (mask == 15U && usc_bits(word, 42U, 2U) == 2U) lanes = 4U;
            else return false;
            if ((int32_t)(index / 2U) != out->reserved_reg) return false;
            uint32_t reg = target / 2U;
            if (reg + lanes > 128U) return false;
            if (opcode == 0x45U) {
                uint32_t expect_base = out->input_width > 0U ? 4U : 0U;
                if (base != expect_base) return false;
                for (uint32_t l = 0U; l < lanes; l++) {
                    if (out->reg_val[reg + l] < 0) return false;
                    out->outputs[l] = out->reg_val[reg + l];
                }
                out->output_width = lanes;
            } else {
                if (out->input_width != 0U || base != 0U) return false;
                out->input_width = lanes;
                out->has_input = true;
                for (uint32_t l = 0U; l < lanes; l++) {
                    if ((int32_t)(reg + l) == out->reserved_reg) return false;
                    int32_t ei = gfx_usc_emit(out, GFX_USC_EXPR_INPUT, (int32_t)l, 0, 0, 0U);
                    if (ei < 0) return false;
                    out->reg_val[reg + l] = ei;
                }
                waiting = true;
            }
        } else if (opcode == 0x38U) { /* wait */
            if (word != 0x38ULL || !waiting) return false;
            waiting = false;
        } else if (opcode == 0x08U) { /* stop */
            return (word == 0x88ULL && out->output_width > 0U);
        } else if (opcode == 0x62U) { /* mov_imm (preserves raw 32-bit pattern for both FP32 & BGRA8!) */
            if (extended || usc_bits(word, 8U, 2U) != 1U) return false;
            uint32_t dst = usc_bits(word, 10U, 5U) | (usc_bits(word, 60U, 2U) << 5);
            if (dst >= 128U || (int32_t)dst == out->reserved_reg) return false;
            uint32_t imm = (uint32_t)(word >> 16);
            int32_t ei = gfx_usc_emit(out, GFX_USC_EXPR_CONST_U32, 0, 0, 0, imm);
            if (ei < 0) return false;
            out->reg_val[dst] = ei;
        } else if (opcode == 0x7eU) { /* mov */
            if (extended || usc_bits(word, 8U, 2U) != 1U ||
                usc_bits(word, 26U, 2U) != 2U || usc_bits(word, 28U, 10U) != 0U ||
                usc_bits(word, 38U, 2U) != 2U || usc_bits(word, 40U, 2U) != 0U ||
                usc_bits(word, 46U, 2U) != 0U) return false;
            uint32_t dst = usc_bits(word, 10U, 5U) | (usc_bits(word, 44U, 2U) << 5);
            int32_t src = gfx_usc_source(out, word, 16U, 42U);
            if (dst >= 128U || (int32_t)dst == out->reserved_reg || src < 0) return false;
            out->reg_val[dst] = src;
        } else { /* fmul / fadd / fmadd (+ .sat) */
            bool fused = (opcode & 0x3fU) == 0x3aU;
            bool is_mul = (opcode & 0x3fU) == 0x1aU;
            bool clamp = (opcode & 0x40U) != 0U;
            if (usc_bits(word, 8U, 2U) != 1U || usc_bits(word, 26U, 2U) != 0U ||
                usc_bits(word, 38U, 2U) != 0U || usc_bits(word, fused ? 62U : 46U, 2U) != 0U) return false;
            uint32_t dst = usc_bits(word, 10U, 5U) | (usc_bits(word, fused ? 60U : 44U, 2U) << 5);
            if (dst >= 128U || (int32_t)dst == out->reserved_reg) return false;
            int32_t a = gfx_usc_source(out, word, 16U, fused ? 58U : 42U);
            int32_t b = gfx_usc_source(out, word, 28U, fused ? 56U : 40U);
            if (a < 0 || b < 0) return false;
            int32_t val = -1;
            if (fused) {
                if (usc_bits(word, 50U, 4U) != 0U) return false;
                int32_t c = gfx_usc_source(out, word, 40U, 54U);
                if (c < 0) return false;
                val = gfx_usc_emit(out, GFX_USC_EXPR_FMADD, a, b, c, 0U);
            } else {
                val = gfx_usc_emit(out, is_mul ? GFX_USC_EXPR_MUL : GFX_USC_EXPR_ADD, a, b, 0, 0U);
            }
            if (val < 0) return false;
            if (clamp) {
                val = gfx_usc_emit(out, GFX_USC_EXPR_SAT, val, 0, 0, 0U);
                if (val < 0) return false;
            }
            out->reg_val[dst] = val;
        }
        off += len;
    }
    return false;
}

static void gfx_usc_eval_one(const gfx_usc_prog_t *prog, const uint32_t in_words[4], uint32_t out_words[4]) {
    uint32_t vals[256];
    for (uint32_t i = 0U; i < prog->expr_count; i++) {
        const gfx_usc_expr_t *e = &prog->exprs[i];
        switch (e->op) {
        case GFX_USC_EXPR_INPUT:
            vals[i] = in_words[e->a & 3];
            break;
        case GFX_USC_EXPR_CONST_U32:
        case GFX_USC_EXPR_CONST_F32:
            vals[i] = e->bits;
            break;
        case GFX_USC_EXPR_ADD:
            vals[i] = f32_to_u32(u32_to_f32(vals[e->a]) + u32_to_f32(vals[e->b]));
            break;
        case GFX_USC_EXPR_MUL:
            vals[i] = f32_to_u32(u32_to_f32(vals[e->a]) * u32_to_f32(vals[e->b]));
            break;
        case GFX_USC_EXPR_FMADD:
            vals[i] = f32_to_u32(u32_to_f32(vals[e->a]) * u32_to_f32(vals[e->b]) + u32_to_f32(vals[e->c]));
            break;
        case GFX_USC_EXPR_SAT: {
            float v = u32_to_f32(vals[e->a]);
            if (v < 0.0f) v = 0.0f;
            if (v > 1.0f) v = 1.0f;
            vals[i] = f32_to_u32(v);
            break;
        }
        }
    }
    for (uint32_t l = 0U; l < prog->output_width; l++) {
        out_words[l] = vals[prog->outputs[l]];
    }
}

static bool gfx_cdm_exec_launch(vphone_t8110_gfx_vm_t *vm, uint32_t ctx_id,
                                uint64_t usc_base, uint64_t pipeline_va, uint32_t threads) {
    uint8_t pipe[24];
    if (!gfx_uat_read(vm, ctx_id, pipeline_va, pipe, sizeof(pipe))) return false;
    uint64_t uniform = rd64_le(pipe + 0);
    uint32_t halfwords = (uint32_t)((uniform >> 20) & 63ULL);
    uint64_t ubuf_va = (uniform >> 26) << 2;
    uint32_t w8 = rd32_le(pipe + 8);
    uint32_t w12 = rd32_le(pipe + 12);
    uint32_t code_off = rd32_le(pipe + 14);
    uint32_t regs = rd32_le(pipe + 18);
    uint32_t w20 = rd32_le(pipe + 20);
    if ((uniform & 0xfffffULL) != 0x1dULL || (halfwords != 4U && halfwords != 8U) ||
        w8 != 0x904dU || (w12 & 0xffffU) != 0x0c0dU ||
        (regs & 0xffffe0ffU) != 0x0100008dU || (regs & 0x1f00U) == 0U ||
        (w20 >> 16) != 0x88U) {
        if (vm->trace) fprintf(stderr, "  [GFX-CDM] pipe hdr fail va=0x%llx u=0x%llx hw=%u w8=%x w12=%x regs=%x w20=%x\n",
                               (unsigned long long)pipeline_va, (unsigned long long)uniform, halfwords, w8, w12, regs, w20);
        return false;
    }

    uint64_t code_va = usc_base + (uint64_t)code_off;
    gfx_usc_prog_t prog;
    if (!gfx_usc_decode_program(vm, ctx_id, code_va, &prog)) {
        if (vm->trace) fprintf(stderr, "  [GFX-CDM] usc decode fail code_va=0x%llx\n", (unsigned long long)code_va);
        return false;
    }
    if (halfwords != (prog.has_input ? 8U : 4U)) {
        if (vm->trace) fprintf(stderr, "  [GFX-CDM] halfwords mismatch %u vs has_in=%d\n", halfwords, prog.has_input);
        return false;
    }

    uint8_t ufields[16];
    if (!gfx_uat_read(vm, ctx_id, ubuf_va, ufields, (size_t)halfwords * 2U)) {
        if (vm->trace) fprintf(stderr, "  [GFX-CDM] ubuf read fail va=0x%llx\n", (unsigned long long)ubuf_va);
        return false;
    }
    uint64_t in_va  = prog.has_input ? rd64_le(ufields + 0) : 0ULL;
    uint64_t out_va = rd64_le(ufields + (prog.has_input ? 8 : 0));

    uint32_t out_stride = prog.output_width * 4U;
    uint32_t in_stride  = prog.input_width * 4U;
    if (!prog.has_input) {
        /* Pure constant shader (e.g. mov_imm + device_store): evaluate once, stream into UAT pages! */
        uint32_t dummy[4] = {0}, out_w[4] = {0};
        gfx_usc_eval_one(&prog, dummy, out_w);
        uint32_t t = 0U;
        while (t < threads) {
            uint64_t cur_va = out_va + (uint64_t)t * out_stride;
            uint64_t pa = 0ULL;
            if (!gfx_uat_translate_gpu_va(vm, ctx_id, cur_va, &pa)) return false;
            size_t avail = (size_t)(GFX_PAGE_SIZE - (cur_va & (GFX_PAGE_SIZE - 1ULL)));
            uint32_t batch = (uint32_t)(avail / out_stride);
            if (batch == 0U) {
                if (!gfx_uat_write(vm, ctx_id, cur_va, out_w, out_stride)) return false;
                t++;
                continue;
            }
            if (batch > threads - t) batch = threads - t;
            uint8_t *dst = vm->shared_ram + (pa - vm->dram_base);
            if (out_stride == 16U) {
                for (uint32_t k = 0U; k < batch; k++) {
                    memcpy(dst + (size_t)k * 16U, out_w, 16U);
                }
            } else {
                for (uint32_t k = 0U; k < batch; k++) {
                    memcpy(dst + (size_t)k * 4U, out_w, 4U);
                }
            }
            t += batch;
        }
    } else {
        for (uint32_t t = 0U; t < threads; t++) {
            uint32_t in_w[4] = {0}, out_w[4] = {0};
            if (!gfx_uat_read(vm, ctx_id, in_va + (uint64_t)t * in_stride, in_w, in_stride)) return false;
            gfx_usc_eval_one(&prog, in_w, out_w);
            if (!gfx_uat_write(vm, ctx_id, out_va + (uint64_t)t * out_stride, out_w, out_stride)) return false;
        }
    }

    vm->stats.cdm_launches++;
    vm->stats.usc_threads += threads;
    vm->stats.gpu_bytes_written += (uint64_t)threads * (uint64_t)out_stride;
    return true;
}

static uint32_t gfx_cdm_run_stream(vphone_t8110_gfx_vm_t *vm, uint32_t ctx_id,
                                   uint64_t stream_va, uint64_t usc_base) {
    uint64_t cursor = stream_va;
    uint64_t ret_va = 0ULL;
    bool in_call = false;
    uint32_t launches = 0U;

    for (uint32_t iter = 0U; iter < 512U; iter++) {
        uint8_t wbuf[4];
        if (!gfx_uat_read(vm, ctx_id, cursor, wbuf, 4U)) break;
        uint32_t first = rd32_le(wbuf);
        cursor += 4ULL;

        if (first == (2U << 29)) { /* Stream End */
            break;
        }
        if (first == (4U << 29)) { /* Subroutine Return */
            if (!in_call) break;
            cursor = ret_va;
            in_call = false;
            continue;
        }
        if ((first & ~0xffU) == ((1U << 29) | (1U << 28))) { /* Subroutine Call */
            uint8_t tbuf[4];
            if (in_call || !gfx_uat_read(vm, ctx_id, cursor, tbuf, 4U)) break;
            uint64_t target = ((uint64_t)(first & 0xffU) << 32) | (uint64_t)rd32_le(tbuf);
            ret_va = cursor + 4ULL;
            cursor = target;
            in_call = true;
            continue;
        }
        if (first == ((3U << 29) | 0xfffffU)) { /* CDM Barrier */
            continue;
        }
        if ((first & ~(3U << 27)) != 2U) {
            break;
        }
        uint32_t mode = (first >> 27) & 3U;
        uint8_t pbuf[4];
        if (!gfx_uat_read(vm, ctx_id, cursor, pbuf, 4U)) break;
        uint32_t pipe_off = rd32_le(pbuf);
        cursor += 4ULL;

        uint32_t grid[6] = {0};
        if (mode == 0U) { /* Direct */
            uint8_t gbuf[24];
            if (!gfx_uat_read(vm, ctx_id, cursor, gbuf, 24U)) break;
            for (int k = 0; k < 6; k++) grid[k] = rd32_le(gbuf + k * 4);
            cursor += 24ULL;
        } else if (mode == 1U) { /* Indirect global */
            uint8_t gbuf[20];
            if (!gfx_uat_read(vm, ctx_id, cursor, gbuf, 20U)) break;
            uint64_t ptr = ((uint64_t)rd32_le(gbuf + 0) << 32) | (uint64_t)rd32_le(gbuf + 4);
            uint8_t ibuf[12];
            if (!gfx_uat_read(vm, ctx_id, ptr, ibuf, 12U)) break;
            for (int k = 0; k < 3; k++) grid[k] = rd32_le(ibuf + k * 4);
            for (int k = 0; k < 3; k++) grid[3 + k] = rd32_le(gbuf + 8 + k * 4);
            cursor += 20ULL;
        } else if (mode == 2U) { /* Indirect local */
            uint8_t gbuf[8];
            if (!gfx_uat_read(vm, ctx_id, cursor, gbuf, 8U)) break;
            uint64_t ptr = ((uint64_t)rd32_le(gbuf + 0) << 32) | (uint64_t)rd32_le(gbuf + 4);
            uint8_t ibuf[24];
            if (!gfx_uat_read(vm, ctx_id, ptr, ibuf, 24U)) break;
            for (int k = 0; k < 6; k++) grid[k] = rd32_le(ibuf + k * 4);
            cursor += 8ULL;
        } else {
            break;
        }

        uint64_t total = (uint64_t)grid[0] * (uint64_t)(grid[1] ? grid[1] : 1U) * (uint64_t)(grid[2] ? grid[2] : 1U);
        if (total == 0ULL || total > (2ULL << 20)) break;
        if (!gfx_cdm_exec_launch(vm, ctx_id, usc_base, usc_base + (uint64_t)pipe_off, (uint32_t)total)) {
            break;
        }
        launches++;
    }
    return launches;
}

/* ==================== SGX Core / Fender / G14P Kick Execution ==================== */

static inline uint64_t sgx_rd64(const vphone_t8110_gfx_vm_t *vm, uint64_t off) {
    if (off + 8U > GFX_SGX_CORE_SIZE) return 0ULL;
    uint32_t lo = vm->sgx_core_words[off / 4U];
    uint32_t hi = vm->sgx_core_words[off / 4U + 1U];
    return ((uint64_t)hi << 32) | (uint64_t)lo;
}

static inline void sgx_wr64(vphone_t8110_gfx_vm_t *vm, uint64_t off, uint64_t val) {
    if (off + 8U > GFX_SGX_CORE_SIZE) return;
    vm->sgx_core_words[off / 4U]      = (uint32_t)(val & 0xffffffffULL);
    vm->sgx_core_words[off / 4U + 1U] = (uint32_t)(val >> 32);
}

static void gfx_execute_cdm_kick(vphone_t8110_gfx_vm_t *vm) {
    uint32_t slot = (uint32_t)(sgx_rd64(vm, SGX_REG_CDM_SLOT_SEL) & 63U);
    uint32_t ctx_raw = vm->sgx_core_words[SGX_REG_CDM_CONTEXT / 4U];
    uint32_t ctx = (ctx_raw >> 8) & 63U;
    uint64_t stream_va = sgx_rd64(vm, SGX_REG_CDM_STREAM_START);
    uint64_t usc_base = sgx_rd64(vm, SGX_REG_USC_BASE_CDM);
    uint64_t stream_pa = 0ULL;
    bool mapped = gfx_uat_translate_gpu_va(vm, ctx, stream_va, &stream_pa);
    /* If firmware programmed context in low bits or another slot, probe live contexts 0..63 */
    if (!mapped && stream_va != 0ULL) {
        for (uint32_t c = 0U; c < 64U; c++) {
            if (gfx_uat_translate_gpu_va(vm, c, stream_va, &stream_pa)) {
                ctx = c;
                mapped = true;
                break;
            }
        }
    }

    uint32_t launches = 0U;
    if (mapped) {
        launches = gfx_cdm_run_stream(vm, ctx, stream_va, usc_base);
        __asm__ volatile("dsb sy" ::: "memory");
    }

    vm->sgx_last_cdm_slot_mask = (1ULL << slot);
    vm->stats.cdm_kicks++;
    vm->sgx_gpu_irq_status |= SGX_GPU_IRQ_BIT_CDM;
    vm->sgx_cdm_comp_mask |= vm->sgx_last_cdm_slot_mask;
    vm->stats.gpu_irqs++;
    vm->sgx_cycle_cnt += 4096ULL;
    vm->sgx_active_cnt += 1024ULL;

    if (vm->trace) {
        fprintf(stderr, "[GFX-KICK] CDM #%llu slot=%u ctx=%u stream_va=0x%llx (mapped=%d pa=0x%llx) usc=0x%llx launches=%u\n",
                (unsigned long long)vm->stats.cdm_kicks, slot, ctx,
                (unsigned long long)stream_va, mapped ? 1 : 0,
                (unsigned long long)stream_pa, (unsigned long long)usc_base, launches);
    }
}

/* ==================== Real G14P VDM/TA + ISP/3D + Host Metal / C11 Rasterizer ==================== */

#define GFX_PPP_FLAG_BLEND         (1U << 0)
#define GFX_PPP_FLAG_TEXTURED      (1U << 1)
#define GFX_PPP_FLAG_TEX_LINEAR    (1U << 2)
#define GFX_PPP_FLAG_TEX_TILED     (1U << 3)
#define GFX_PPP_FLAG_CLEAR         (1U << 4)
#define GFX_PPP_FLAG_SCISSOR       (1U << 5)
#define GFX_PPP_FLAG_TARGET        (1U << 6)

typedef struct {
    uint32_t flags;
    uint32_t clear_bgra;
    uint64_t target_va;
    uint32_t target_width;
    uint32_t target_height;
    uint32_t target_stride;
    uint32_t tex_width;
    uint64_t tex_va;
    uint32_t tex_height;
    uint32_t tex_stride;
    int32_t  scissor_x;
    int32_t  scissor_y;
    int32_t  scissor_w;
    int32_t  scissor_h;
} gfx_ppp_state_t;

typedef struct {
    uint64_t vbuf_va;      /* u[0]: float4 pos[N] (or vphone_t8110_3d_vertex_t[N] if code_va == 0) */
    uint64_t cbuf_va;      /* u[4]: float4 color[N] */
    uint64_t uvbuf_va;     /* u[8]: float2 uv[N] */
    uint64_t param_va;     /* u[12]: float4 uniform transform params */
    uint64_t code_va;      /* USC vertex shader code GPU VA (0 = direct vertex struct fetch) */
    uint8_t  code[512];
    uint32_t code_len;
    bool     has_restart;
    uint32_t restart_index;
} gfx_vdm_vs_state_t;

static inline uint32_t gfx_morton_index(uint32_t x, uint32_t y, uint32_t side) {
    uint32_t m = 0U;
    for (uint32_t bit = 1U; bit < side; bit <<= 1U) {
        m |= ((x & bit) | ((y & bit) << 1U)) * bit;
    }
    return m;
}

/* Untile G14P Morton-twiddled BGRA8 guest texture into linear BGRA8 (matches VPhoneAGXDrawEngine). */
static bool gfx_fetch_guest_texture(const vphone_t8110_gfx_vm_t *vm, uint32_t ctx_id,
                                    uint64_t tex_va, uint32_t w, uint32_t h, uint32_t stride_or_side,
                                    bool tiled, uint8_t **out_linear, uint32_t *out_stride) {
    if (!tex_va || w == 0U || h == 0U || w > 2048U || h > 2048U) return false;
    uint32_t lin_stride = w * 4U;
    size_t lin_bytes = (size_t)lin_stride * (size_t)h;
    uint8_t *dst = malloc(lin_bytes);
    if (!dst) return false;

    if (!tiled) {
        uint32_t src_stride = (stride_or_side >= lin_stride) ? stride_or_side : lin_stride;
        if (src_stride == lin_stride) {
            if (!gfx_uat_read(vm, ctx_id, tex_va, dst, lin_bytes)) { free(dst); return false; }
        } else {
            for (uint32_t y = 0U; y < h; y++) {
                if (!gfx_uat_read(vm, ctx_id, tex_va + (uint64_t)y * src_stride, dst + (size_t)y * lin_stride, lin_stride)) {
                    free(dst);
                    return false;
                }
            }
        }
        *out_linear = dst;
        *out_stride = lin_stride;
        return true;
    }

    /* Morton-twiddled blocks of side x side pixels (side in {16, 32, 64}). */
    uint32_t side = (stride_or_side == 16U || stride_or_side == 32U || stride_or_side == 64U) ? stride_or_side : 64U;
    uint32_t cols = (w + side - 1U) / side;
    uint32_t rows = (h + side - 1U) / side;
    size_t tiled_bytes = (size_t)cols * (size_t)rows * (size_t)side * (size_t)side * 4U;
    if (tiled_bytes > (16U << 20)) { free(dst); return false; }
    uint8_t *raw = malloc(tiled_bytes);
    if (!raw) { free(dst); return false; }
    if (!gfx_uat_read(vm, ctx_id, tex_va, raw, tiled_bytes)) {
        free(raw);
        free(dst);
        return false;
    }
    for (uint32_t y = 0U; y < h; y++) {
        uint32_t by = y / side, ly = y % side;
        for (uint32_t x = 0U; x < w; x++) {
            uint32_t bx = x / side, lx = x % side;
            uint32_t blk = by * cols + bx;
            uint32_t idx = blk * side * side + gfx_morton_index(lx, ly, side);
            memcpy(dst + ((size_t)y * w + x) * 4U, raw + (size_t)idx * 4U, 4U);
        }
    }
    free(raw);
    *out_linear = dst;
    *out_stride = lin_stride;
    return true;
}

static bool gfx_vdm_load_vs_pipeline(const vphone_t8110_gfx_vm_t *vm, uint32_t ctx_id,
                                     uint64_t pipe_va, uint64_t usc_base,
                                     gfx_vdm_vs_state_t *vs) {
    uint8_t pipe[24];
    if (!gfx_uat_read(vm, ctx_id, pipe_va, pipe, sizeof(pipe))) return false;
    /* Standard G14P USC pipeline header (identical to CDM):
     *   +0x00: uniform upload (low 20b = 0x1d, bits 20..25 = halfwords, bits 26..63 = ubuf_va >> 2)
     *          ubuf holds 32-byte uniform table: { vbuf_va, cbuf_va, uvbuf_va, param_va }
     *   +0x0e: uint32_t code_off (relative to usc_base; 0 = direct vphone_t8110_3d_vertex_t fetch) */
    uint64_t uniform = rd64_le(pipe + 0U);
    if ((uniform & 0xfffffULL) != 0x1dULL) return false;
    uint32_t halfwords = (uint32_t)((uniform >> 20) & 63ULL);
    uint64_t u_va = (uniform >> 26) << 2;
    uint32_t code_off = rd32_le(pipe + 14U);
    uint8_t ubuf[32];
    memset(ubuf, 0, sizeof(ubuf));
    size_t ulen = (size_t)halfwords * 2U;
    if (ulen > sizeof(ubuf)) ulen = sizeof(ubuf);
    if (u_va != 0ULL && ulen >= 8U) {
        (void)gfx_uat_read(vm, ctx_id, u_va, ubuf, ulen);
    }
    vs->vbuf_va  = rd64_le(ubuf + 0U);
    vs->cbuf_va  = rd64_le(ubuf + 8U);
    vs->uvbuf_va = rd64_le(ubuf + 16U);
    vs->param_va = rd64_le(ubuf + 24U);
    vs->code_va  = (code_off != 0U) ? (usc_base + (uint64_t)code_off) : 0ULL;
    vs->code_len = 0U;
    if (vs->code_va != 0ULL) {
        if (gfx_uat_read(vm, ctx_id, vs->code_va, vs->code, sizeof(vs->code))) {
            vs->code_len = (uint32_t)sizeof(vs->code);
        } else {
            vs->code_va = 0ULL;
        }
    }
    return vs->vbuf_va != 0ULL;
}

static inline float gfx_vs_src_f32(const uint32_t regs[64], uint64_t word, uint32_t start, uint32_t high) {
    uint32_t index = usc_bits(word, start, 6U) | (usc_bits(word, high, 2U) << 6);
    uint32_t kind = usc_bits(word, start + 6U, 4U);
    if (kind == 0U) {
        uint32_t exponent = (index >> 4) & 7U;
        uint32_t mantissa = index & 15U;
        float mag = (exponent == 0U)
            ? ((float)mantissa / 64.0f)
            : ((float)(16U + mantissa) / (float)(1U << (7U - exponent)));
        return (index & 128U) ? -mag : mag;
    }
    if ((kind == 9U || kind == 10U || kind == 11U) && (index & 1U) == 0U && (index / 2U) < 64U) {
        return u32_to_f32(regs[index / 2U]);
    }
    return 0.0f;
}

/* Execute one G14P USC Vertex Shader invocation for vertex index `vid` using the exact G14P USC ISA.
 * Convention:
 *   - get_sr (0x72): writes vertex_id `vid` into dst reg (typically r0)
 *   - device_load (0x05): base u[0]=vbuf_va+vid*width*4, u[4]=cbuf_va+vid*width*4,
 *     u[8]=uvbuf_va+vid*width*4, u[12]=param_va (constant uniform float4)
 *   - FP32 ALU: fmul (0x1a), fadd (0x2a), fmadd (0x3a), mov_imm (0x62), mov (0x7e)
 *   - Outputs on stop (0x0088): r1..r4 = clip pos, r5..r8 = RGBA color, r9..r10 = UV. */
static bool gfx_vdm_eval_vertex(const vphone_t8110_gfx_vm_t *vm, uint32_t ctx_id,
                                const gfx_vdm_vs_state_t *vs, uint32_t vid,
                                vphone_t8110_3d_vertex_t *out) {
    memset(out, 0, sizeof(*out));
    out->pos[3] = 1.0f;
    out->color[0] = out->color[1] = out->color[2] = out->color[3] = 1.0f;

    if (vs->code_va == 0ULL || vs->code_len == 0U) {
        /* Direct pre-packed vphone_t8110_3d_vertex_t fetch from vbuf_va. */
        return gfx_uat_read(vm, ctx_id, vs->vbuf_va + (uint64_t)vid * sizeof(*out), out, sizeof(*out));
    }

    uint32_t regs[64];
    memset(regs, 0, sizeof(regs));
    regs[4] = f32_to_u32(1.0f);
    regs[5] = regs[6] = regs[7] = regs[8] = f32_to_u32(1.0f);

    uint32_t off = 0U;
    for (uint32_t steps = 0U; steps < 128U && off + 2U <= vs->code_len; steps++) {
        uint16_t prefix = (uint16_t)vs->code[off] | ((uint16_t)vs->code[off + 1U] << 8);
        if (prefix == 0x0088U) {
            out->pos[0]   = u32_to_f32(regs[1]);
            out->pos[1]   = u32_to_f32(regs[2]);
            out->pos[2]   = u32_to_f32(regs[3]);
            out->pos[3]   = u32_to_f32(regs[4]);
            out->color[0] = u32_to_f32(regs[5]);
            out->color[1] = u32_to_f32(regs[6]);
            out->color[2] = u32_to_f32(regs[7]);
            out->color[3] = u32_to_f32(regs[8]);
            out->uv[0]    = u32_to_f32(regs[9]);
            out->uv[1]    = u32_to_f32(regs[10]);
            return true;
        }
        if (prefix == 0x0038U || prefix == 0x00f8U) { off += 2U; continue; }
        uint32_t op = prefix & 0x7fU;
        bool ext = (prefix & 0x8000U) != 0U;
        if (op == 0x72U && off + 4U <= vs->code_len) { /* get_sr */
            uint32_t w = rd32_le(vs->code + off);
            uint32_t dst = usc_bits(w, 10U, 5U) | (usc_bits(w, 28U, 2U) << 5);
            if (dst < 64U) regs[dst] = vid;
            off += 4U;
            continue;
        }
        if (op == 0x62U && off + 6U <= vs->code_len) { /* mov_imm */
            uint64_t w = 0ULL; memcpy(&w, vs->code + off, 6U);
            uint32_t dst = usc_bits(w, 10U, 5U) | (usc_bits(w, 60U, 2U) << 5);
            uint32_t imm = (uint32_t)(w >> 16);
            if (dst < 64U) regs[dst] = imm;
            off += 6U;
            continue;
        }
        if (op == 0x7eU && off + 6U <= vs->code_len) { /* mov */
            uint64_t w = 0ULL; memcpy(&w, vs->code + off, 6U);
            uint32_t dst = usc_bits(w, 10U, 5U) | (usc_bits(w, 44U, 2U) << 5);
            if (dst < 64U) regs[dst] = f32_to_u32(gfx_vs_src_f32(regs, w, 16U, 42U));
            off += 6U;
            continue;
        }
        if (op == 0x05U && off + 8U <= vs->code_len) { /* device_load */
            uint64_t w = rd64_le(vs->code + off);
            uint32_t target = usc_bits(w, 10U, 6U) | (usc_bits(w, 40U, 2U) << 6);
            uint32_t base_u = usc_bits(w, 16U, 4U) | (usc_bits(w, 36U, 4U) << 4);
            uint32_t mask   = usc_bits(w, 52U, 4U);
            uint32_t dst    = target / 2U;
            uint32_t width  = (mask == 0xfU) ? 4U : (mask == 0x7U) ? 3U : (mask == 0x3U) ? 2U : 1U;
            uint64_t addr   = 0ULL;
            if (base_u == 0U && vs->vbuf_va != 0ULL)       addr = vs->vbuf_va  + (uint64_t)vid * (uint64_t)width * 4ULL;
            else if (base_u == 4U && vs->cbuf_va != 0ULL)  addr = vs->cbuf_va  + (uint64_t)vid * (uint64_t)width * 4ULL;
            else if (base_u == 8U && vs->uvbuf_va != 0ULL) addr = vs->uvbuf_va + (uint64_t)vid * (uint64_t)width * 4ULL;
            else if (base_u == 12U && vs->param_va != 0ULL) addr = vs->param_va;
            uint32_t tmp[4] = { 0U, 0U, 0U, 0U };
            if (addr != 0ULL && gfx_uat_read(vm, ctx_id, addr, tmp, (size_t)width * 4U)) {
                for (uint32_t k = 0U; k < width && dst + k < 64U; k++) regs[dst + k] = tmp[k];
            }
            off += 8U;
            continue;
        }
        if (op == 0x1aU || op == 0x2aU || op == 0x3aU || op == 0x5aU || op == 0x6aU || op == 0x7aU) {
            bool fused  = (op & 0x3fU) == 0x3aU;
            bool is_mul = (op & 0x3fU) == 0x1aU;
            bool clamp  = (op & 0x40U) != 0U;
            uint32_t ilen = fused ? (ext ? 8U : 6U) : (ext ? 6U : 4U);
            if (off + ilen > vs->code_len) break;
            uint64_t w = 0ULL; memcpy(&w, vs->code + off, ilen);
            uint32_t dst = usc_bits(w, 10U, 5U) | (usc_bits(w, fused ? 60U : 44U, 2U) << 5);
            float a = gfx_vs_src_f32(regs, w, 16U, fused ? 58U : 42U);
            float b = gfx_vs_src_f32(regs, w, 28U, fused ? 56U : 40U);
            float r = 0.0f;
            if (fused) {
                float c = gfx_vs_src_f32(regs, w, 40U, 54U);
                r = fmaf(a, b, c);
            } else {
                r = is_mul ? (a * b) : (a + b);
            }
            if (clamp) r = (r < 0.0f) ? 0.0f : ((r > 1.0f) ? 1.0f : r);
            if (dst < 64U) regs[dst] = f32_to_u32(r);
            off += ilen;
            continue;
        }
        break;
    }
    return false;
}

static uint32_t gfx_vdm_emit_triangle(vphone_t8110_gfx_vm_t *vm,
                                      const vphone_t8110_3d_vertex_t *v0,
                                      const vphone_t8110_3d_vertex_t *v1,
                                      const vphone_t8110_3d_vertex_t *v2) {
    if (vm->tvb.pass.vertex_count + 3U > VPHONE_T8110_3D_MAX_VERTS) return 0U;
    uint32_t base = vm->tvb.pass.vertex_count;
    vm->tvb.vertices[base + 0U] = *v0;
    vm->tvb.vertices[base + 1U] = *v1;
    vm->tvb.vertices[base + 2U] = *v2;
    vm->tvb.pass.vertex_count += 3U;
    return 1U;
}

static uint32_t gfx_vdm_run_stream(vphone_t8110_gfx_vm_t *vm, uint32_t ctx_id,
                                   uint64_t stream_va, uint64_t usc_base,
                                   uint32_t fb_w, uint32_t fb_h) {
    memset(&vm->tvb, 0, sizeof(vm->tvb));
    vm->tvb.ctx_id = ctx_id;
    vm->tvb.width = fb_w;
    vm->tvb.height = fb_h;
    vm->tvb.stride = ((fb_w * 4U) + 63U) & ~63U;
    vm->tvb.pass.width = fb_w;
    vm->tvb.pass.height = fb_h;
    vm->tvb.pass.vertices = vm->tvb.vertices;

    gfx_ppp_state_t ppp;
    memset(&ppp, 0, sizeof(ppp));
    gfx_vdm_vs_state_t vs;
    memset(&vs, 0, sizeof(vs));

    uint64_t cur = stream_va;
    uint64_t ret_va = 0ULL;
    uint32_t links = 0U;
    uint32_t draws = 0U;

    for (uint32_t iter = 0U; iter < 512U; iter++) {
        uint32_t hdr = 0U;
        if (!gfx_uat_read(vm, ctx_id, cur, &hdr, 4U)) break;
        uint32_t tag = hdr >> 29;

        if (tag == 6U) { /* VDM_STREAM_TERMINATE */
            break;
        }
        if (tag == 4U) { /* VDM_STREAM_LINK (and optional subroutine call bit 28) */
            if (links >= 16U) break;
            uint32_t lo = 0U;
            if (!gfx_uat_read(vm, ctx_id, cur + 4ULL, &lo, 4U)) break;
            uint64_t target = ((uint64_t)(hdr & 0xffU) << 32) | (uint64_t)lo;
            if (target == 0ULL) break;
            if ((hdr & (1U << 28)) != 0U && ret_va == 0ULL) ret_va = cur + 8ULL;
            cur = target;
            links++;
            continue;
        }
        if (tag == 1U) { /* VDM_BARRIER / return */
            if (hdr == ((1U << 29) | (1U << 27)) && ret_va != 0ULL) {
                cur = ret_va;
                ret_va = 0ULL;
            } else {
                cur += 4ULL;
            }
            continue;
        }
        if (tag == 0U) { /* PPP_STATE */
            uint32_t lo = 0U;
            if (!gfx_uat_read(vm, ctx_id, cur + 4ULL, &lo, 4U)) break;
            uint64_t ppp_va = ((uint64_t)(hdr & 0xffU) << 32) | (uint64_t)lo;
            uint8_t raw[64];
            if (ppp_va != 0ULL && gfx_uat_read(vm, ctx_id, ppp_va, raw, sizeof(raw))) {
                ppp.flags         = rd32_le(raw + 0x00U);
                ppp.clear_bgra    = rd32_le(raw + 0x04U);
                ppp.target_va     = rd64_le(raw + 0x08U);
                ppp.target_width  = rd32_le(raw + 0x10U);
                ppp.target_height = rd32_le(raw + 0x14U);
                ppp.target_stride = rd32_le(raw + 0x18U);
                ppp.tex_width     = rd32_le(raw + 0x1cU);
                ppp.tex_va        = rd64_le(raw + 0x20U);
                ppp.tex_height    = rd32_le(raw + 0x28U);
                ppp.tex_stride    = rd32_le(raw + 0x2cU);
                ppp.scissor_x     = (int32_t)rd32_le(raw + 0x30U);
                ppp.scissor_y     = (int32_t)rd32_le(raw + 0x34U);
                ppp.scissor_w     = (int32_t)rd32_le(raw + 0x38U);
                ppp.scissor_h     = (int32_t)rd32_le(raw + 0x3cU);

                if ((ppp.flags & GFX_PPP_FLAG_TARGET) != 0U && ppp.target_va != 0ULL) {
                    vm->tvb.target_va = ppp.target_va;
                    if (ppp.target_width > 0U && ppp.target_height > 0U) {
                        vm->tvb.width = ppp.target_width;
                        vm->tvb.height = ppp.target_height;
                        vm->tvb.pass.width = ppp.target_width;
                        vm->tvb.pass.height = ppp.target_height;
                        vm->tvb.stride = (ppp.target_stride >= ppp.target_width * 4U)
                            ? ppp.target_stride : (((ppp.target_width * 4U) + 63U) & ~63U);
                    }
                }
                if ((ppp.flags & GFX_PPP_FLAG_CLEAR) != 0U && !vm->tvb.pass.clear_enable) {
                    vm->tvb.pass.clear_enable = 1U;
                    vm->tvb.pass.clear_rgba[0] = (float)((ppp.clear_bgra >> 16) & 0xffU) / 255.0f; /* R */
                    vm->tvb.pass.clear_rgba[1] = (float)((ppp.clear_bgra >> 8)  & 0xffU) / 255.0f; /* G */
                    vm->tvb.pass.clear_rgba[2] = (float)((ppp.clear_bgra >> 0)  & 0xffU) / 255.0f; /* B */
                    vm->tvb.pass.clear_rgba[3] = (float)((ppp.clear_bgra >> 24) & 0xffU) / 255.0f; /* A */
                }
            }
            cur += 8ULL;
            continue;
        }
        if (tag == 2U) { /* VDM_STATE (vertex shader pipeline + optional primitive restart) */
            bool has_restart = (hdr & 1U) != 0U;
            uint32_t words[4] = { 0U, 0U, 0U, 0U };
            uint32_t nwords = has_restart ? 4U : 3U;
            if (!gfx_uat_read(vm, ctx_id, cur + 4ULL, words, (size_t)nwords * 4U)) break;
            uint32_t s_idx = has_restart ? 1U : 0U;
            vs.has_restart = has_restart;
            vs.restart_index = has_restart ? words[0] : 0U;
            uint32_t pipe_off = words[s_idx + 1U];
            (void)gfx_vdm_load_vs_pipeline(vm, ctx_id, usc_base + (uint64_t)pipe_off, usc_base, &vs);
            cur += 4ULL + (uint64_t)nwords * 4ULL;
            continue;
        }
        if (tag == 3U) { /* VDM_DRAW */
            uint32_t prim = (hdr >> 8) & 0xffU; /* 0x06=tris, 0x08=triStrip, 0x0b=quads */
            bool indirect = (hdr & (1U << 26)) != 0U;
            bool indexed  = (hdr & (3U << 20)) == (3U << 20);
            bool restarts = (hdr & (1U << 16)) != 0U;
            uint32_t rec_len = (indexed ? 24U : 16U) - (indirect ? 4U : 0U);
            uint32_t w[6] = { 0U };
            if (!gfx_uat_read(vm, ctx_id, cur, w, rec_len)) break;
            cur += (uint64_t)rec_len;

            uint32_t count = 0U, first = 0U;
            int32_t base_v = 0;
            uint64_t idx_va = 0ULL;
            uint32_t idx_width = 2U;

            if (indexed) {
                idx_va = ((uint64_t)(hdr & 0xffU) << 32) | (uint64_t)w[1];
                idx_width = 1U << ((hdr >> 17) & 7U);
                if (idx_width != 1U && idx_width != 2U && idx_width != 4U) idx_width = 2U;
                if (indirect) {
                    uint64_t arg_va = ((uint64_t)w[2] << 32) | (uint64_t)w[3];
                    uint32_t args[5] = { 0U };
                    if (arg_va && gfx_uat_read(vm, ctx_id, arg_va, args, sizeof(args))) {
                        count = args[0]; first = args[2]; base_v = (int32_t)args[3];
                    }
                } else {
                    count = w[2]; first = 0U; base_v = (int32_t)w[4];
                }
            } else {
                if (indirect) {
                    uint64_t arg_va = ((uint64_t)w[1] << 32) | (uint64_t)w[2];
                    uint32_t args[4] = { 0U };
                    if (arg_va && gfx_uat_read(vm, ctx_id, arg_va, args, sizeof(args))) {
                        count = args[0]; first = args[2];
                    }
                } else {
                    count = w[1]; first = w[3];
                }
            }

            if (count >= 3U && count <= 2048U && vm->tvb.pass.draw_count < VPHONE_T8110_3D_MAX_DRAWS &&
                vs.vbuf_va != 0ULL) {
                uint32_t first_out_v = vm->tvb.pass.vertex_count;
                vphone_t8110_3d_vertex_t run_v[3];
                uint32_t run_len = 0U;
                uint32_t tris = 0U;

                for (uint32_t i = 0U; i < count; i++) {
                    uint32_t vid = first + i;
                    if (indexed) {
                        uint32_t raw_i = 0U;
                        if (!gfx_uat_read(vm, ctx_id, idx_va + (uint64_t)(first + i) * idx_width, &raw_i, idx_width)) {
                            break;
                        }
                        if (restarts && vs.has_restart && raw_i == vs.restart_index) {
                            run_len = 0U;
                            continue;
                        }
                        int64_t adj = (int64_t)raw_i + (int64_t)base_v;
                        if (adj < 0) continue;
                        vid = (uint32_t)adj;
                    }
                    vphone_t8110_3d_vertex_t vtx;
                    if (!gfx_vdm_eval_vertex(vm, ctx_id, &vs, vid, &vtx)) continue;

                    if (prim == 0x06U) { /* triangles */
                        run_v[run_len++] = vtx;
                        if (run_len == 3U) {
                            tris += gfx_vdm_emit_triangle(vm, &run_v[0], &run_v[1], &run_v[2]);
                            run_len = 0U;
                        }
                    } else if (prim == 0x08U) { /* triangleStrip */
                        if (run_len < 2U) {
                            run_v[run_len++] = vtx;
                        } else {
                            if ((run_len & 1U) == 0U) {
                                tris += gfx_vdm_emit_triangle(vm, &run_v[0], &run_v[1], &vtx);
                            } else {
                                tris += gfx_vdm_emit_triangle(vm, &run_v[1], &run_v[0], &vtx);
                            }
                            run_v[0] = run_v[1];
                            run_v[1] = vtx;
                            run_len++;
                        }
                    } else if (prim == 0x0bU) { /* quads: (0,1,2) + (0,2,3) */
                        if (run_len < 3U) {
                            run_v[run_len++] = vtx;
                        } else {
                            tris += gfx_vdm_emit_triangle(vm, &run_v[0], &run_v[1], &run_v[2]);
                            tris += gfx_vdm_emit_triangle(vm, &run_v[0], &run_v[2], &vtx);
                            run_len = 0U;
                        }
                    }
                }

                uint32_t emitted = vm->tvb.pass.vertex_count - first_out_v;
                if (emitted >= 3U) {
                    uint32_t di = vm->tvb.pass.draw_count++;
                    vphone_t8110_3d_draw_t *d = &vm->tvb.pass.draws[di];
                    memset(d, 0, sizeof(*d));
                    d->first_vertex = first_out_v;
                    d->vertex_count = emitted;
                    d->blend_enable = (ppp.flags & GFX_PPP_FLAG_BLEND) ? 1U : 0U;
                    d->textured     = ((ppp.flags & GFX_PPP_FLAG_TEXTURED) && ppp.tex_va != 0ULL) ? 1U : 0U;
                    d->tex_linear   = (ppp.flags & GFX_PPP_FLAG_TEX_LINEAR) ? 1U : 0U;
                    d->tex_width    = ppp.tex_width;
                    d->tex_height   = ppp.tex_height;
                    d->tex_stride   = ppp.tex_stride;
                    if ((ppp.flags & GFX_PPP_FLAG_SCISSOR) != 0U) {
                        d->scissor_x = ppp.scissor_x;
                        d->scissor_y = ppp.scissor_y;
                        d->scissor_w = ppp.scissor_w;
                        d->scissor_h = ppp.scissor_h;
                    } else {
                        d->scissor_x = 0;
                        d->scissor_y = 0;
                        d->scissor_w = (int32_t)vm->tvb.width;
                        d->scissor_h = (int32_t)vm->tvb.height;
                    }
                    vm->tvb.draw_tex_va[di]        = ppp.tex_va;
                    vm->tvb.draw_tex_tiled[di]     = (ppp.flags & GFX_PPP_FLAG_TEX_TILED) ? 1U : 0U;
                    vm->tvb.draw_tex_tile_side[di] = ppp.tex_stride;
                    draws++;
                    vm->stats.vdm_draws++;
                    vm->stats.vdm_triangles += tris;
                }
            }
            continue;
        }
        break;
    }

    vm->tvb.valid = (draws > 0U || vm->tvb.pass.clear_enable != 0U);
    return draws;
}

static inline float gfx_clamp01(float x) {
    return (x < 0.0f) ? 0.0f : ((x > 1.0f) ? 1.0f : x);
}

static inline uint8_t gfx_f32_to_u8(float x) {
    float c = gfx_clamp01(x) * 255.0f + 0.5f;
    return (c >= 255.0f) ? 255U : (uint8_t)c;
}

static void gfx_sw_sample_tex(const vphone_t8110_3d_draw_t *d, float u, float v, float out_rgba[4]) {
    float cu = gfx_clamp01(u), cv = gfx_clamp01(v);
    int32_t w = (int32_t)d->tex_width, h = (int32_t)d->tex_height;
    if (!d->tex_linear) {
        int32_t ix = (int32_t)(cu * (float)w);
        int32_t iy = (int32_t)(cv * (float)h);
        if (ix >= w) ix = w - 1;
        if (iy >= h) iy = h - 1;
        const uint8_t *p = d->tex_bgra + (size_t)iy * d->tex_stride + (size_t)ix * 4U;
        out_rgba[0] = (float)p[2] / 255.0f;
        out_rgba[1] = (float)p[1] / 255.0f;
        out_rgba[2] = (float)p[0] / 255.0f;
        out_rgba[3] = (float)p[3] / 255.0f;
        return;
    }
    float fx = cu * (float)w - 0.5f;
    float fy = cv * (float)h - 0.5f;
    int32_t x0 = (int32_t)floorf(fx), y0 = (int32_t)floorf(fy);
    float tx = fx - (float)x0, ty = fy - (float)y0;
    int32_t x1 = x0 + 1, y1 = y0 + 1;
    if (x0 < 0) x0 = 0;
    if (y0 < 0) y0 = 0;
    if (x1 >= w) x1 = w - 1;
    if (y1 >= h) y1 = h - 1;
    if (x0 >= w) x0 = w - 1;
    if (y0 >= h) y0 = h - 1;
    const uint8_t *p00 = d->tex_bgra + (size_t)y0 * d->tex_stride + (size_t)x0 * 4U;
    const uint8_t *p10 = d->tex_bgra + (size_t)y0 * d->tex_stride + (size_t)x1 * 4U;
    const uint8_t *p01 = d->tex_bgra + (size_t)y1 * d->tex_stride + (size_t)x0 * 4U;
    const uint8_t *p11 = d->tex_bgra + (size_t)y1 * d->tex_stride + (size_t)x1 * 4U;
    static const uint32_t k_ch[4] = { 2U, 1U, 0U, 3U }; /* BGRA -> RGBA */
    for (uint32_t c = 0U; c < 4U; c++) {
        uint32_t k = k_ch[c];
        float a = (float)p00[k] * (1.0f - tx) + (float)p10[k] * tx;
        float b = (float)p01[k] * (1.0f - tx) + (float)p11[k] * tx;
        out_rgba[c] = (a * (1.0f - ty) + b * ty) / 255.0f;
    }
}

/* Positive-area triangles in the downwards Y viewport include top and
 * left edges. Adjacent triangles then shade a shared sample only once. */
static bool gfx_sw_top_left(float ax, float ay, float bx, float by) {
    return by < ay || (by == ay && bx > ax);
}

/* Deterministic C11 Software 3D Rasterizer (matching Metal NDC, viewport, sampling & alpha blending). */
uint64_t vphone_t8110_gfx_sw_render_3d(const vphone_t8110_3d_pass_t *pass, uint8_t *dst_bgra, uint32_t dst_stride) {
    uint64_t pixels_written = 0ULL;
    const int32_t W = (int32_t)pass->width;
    const int32_t H = (int32_t)pass->height;

    if (pass->clear_enable) {
        uint8_t cb = gfx_f32_to_u8(pass->clear_rgba[2]);
        uint8_t cg = gfx_f32_to_u8(pass->clear_rgba[1]);
        uint8_t cr = gfx_f32_to_u8(pass->clear_rgba[0]);
        uint8_t ca = gfx_f32_to_u8(pass->clear_rgba[3]);
        uint32_t cpx = (uint32_t)cb | ((uint32_t)cg << 8) | ((uint32_t)cr << 16) | ((uint32_t)ca << 24);
        for (int32_t y = 0; y < H; y++) {
            uint32_t *row = (uint32_t *)(void *)(dst_bgra + (size_t)y * dst_stride);
            for (int32_t x = 0; x < W; x++) row[x] = cpx;
        }
        pixels_written += (uint64_t)W * (uint64_t)H;
    }

    for (uint32_t di = 0U; di < pass->draw_count; di++) {
        const vphone_t8110_3d_draw_t *d = &pass->draws[di];
        if (d->vertex_count < 3U || !pass->vertices || d->first_vertex + d->vertex_count > pass->vertex_count) {
            continue;
        }
        int32_t sx0, sx1, sy0, sy1;
        if (!vphone_t8110_3d_clip_axis(d->scissor_x, d->scissor_w, W, &sx0, &sx1) ||
            !vphone_t8110_3d_clip_axis(d->scissor_y, d->scissor_h, H, &sy0, &sy1)) continue;

        bool use_tex = (d->textured != 0U) && (d->tex_bgra != NULL) && (d->tex_width > 0U) && (d->tex_height > 0U);
        for (uint32_t vi = 0U; vi + 2U < d->vertex_count; vi += 3U) {
            const vphone_t8110_3d_vertex_t *v0 = &pass->vertices[d->first_vertex + vi + 0U];
            const vphone_t8110_3d_vertex_t *v1 = &pass->vertices[d->first_vertex + vi + 1U];
            const vphone_t8110_3d_vertex_t *v2 = &pass->vertices[d->first_vertex + vi + 2U];
            float invw0 = (fabsf(v0->pos[3]) > 1e-6f) ? (1.0f / v0->pos[3]) : 1.0f;
            float invw1 = (fabsf(v1->pos[3]) > 1e-6f) ? (1.0f / v1->pos[3]) : 1.0f;
            float invw2 = (fabsf(v2->pos[3]) > 1e-6f) ? (1.0f / v2->pos[3]) : 1.0f;

            float x0 = (v0->pos[0] * invw0 * 0.5f + 0.5f) * (float)W;
            float y0 = (0.5f - v0->pos[1] * invw0 * 0.5f) * (float)H;
            float x1 = (v1->pos[0] * invw1 * 0.5f + 0.5f) * (float)W;
            float y1 = (0.5f - v1->pos[1] * invw1 * 0.5f) * (float)H;
            float x2 = (v2->pos[0] * invw2 * 0.5f + 0.5f) * (float)W;
            float y2 = (0.5f - v2->pos[1] * invw2 * 0.5f) * (float)H;

            float area = (x1 - x0) * (y2 - y0) - (y1 - y0) * (x2 - x0);
            if (fabsf(area) < 1e-5f) continue;
            if (area < 0.0f) {
                /* Flip winding to accept both CW & CCW (no face culling). */
                const vphone_t8110_3d_vertex_t *tv = v1; v1 = v2; v2 = tv;
                float tf = x1; x1 = x2; x2 = tf;
                tf = y1; y1 = y2; y2 = tf;
                tf = invw1; invw1 = invw2; invw2 = tf;
                area = -area;
            }
            float inv_area = 1.0f / area;
            const bool include0 = gfx_sw_top_left(x1, y1, x2, y2);
            const bool include1 = gfx_sw_top_left(x2, y2, x0, y0);
            const bool include2 = gfx_sw_top_left(x0, y0, x1, y1);

            int32_t minx = (int32_t)floorf(fminf(x0, fminf(x1, x2)));
            int32_t maxx = (int32_t)ceilf (fmaxf(x0, fmaxf(x1, x2)));
            int32_t miny = (int32_t)floorf(fminf(y0, fminf(y1, y2)));
            int32_t maxy = (int32_t)ceilf (fmaxf(y0, fmaxf(y1, y2)));
            if (minx < sx0) minx = sx0;
            if (miny < sy0) miny = sy0;
            if (maxx > sx1) maxx = sx1;
            if (maxy > sy1) maxy = sy1;

            for (int32_t y = miny; y < maxy; y++) {
                float py = (float)y + 0.5f;
                uint8_t *row = dst_bgra + (size_t)y * dst_stride;
                for (int32_t x = minx; x < maxx; x++) {
                    float px = (float)x + 0.5f;
                    float e0 = (x2 - x1) * (py - y1) - (y2 - y1) * (px - x1);
                    float e1 = (x0 - x2) * (py - y2) - (y0 - y2) * (px - x2);
                    float e2 = (x1 - x0) * (py - y0) - (y1 - y0) * (px - x0);
                    if (e0 < 0.0f || (e0 == 0.0f && !include0) ||
                        e1 < 0.0f || (e1 == 0.0f && !include1) ||
                        e2 < 0.0f || (e2 == 0.0f && !include2)) continue;

                    float l0 = e0 * inv_area * invw0;
                    float l1 = e1 * inv_area * invw1;
                    float l2 = e2 * inv_area * invw2;
                    float inv_sum = 1.0f / (l0 + l1 + l2);
                    float b0 = l0 * inv_sum, b1 = l1 * inv_sum, b2 = l2 * inv_sum;

                    float col[4];
                    for (uint32_t c = 0U; c < 4U; c++) {
                        col[c] = b0 * v0->color[c] + b1 * v1->color[c] + b2 * v2->color[c];
                    }
                    if (use_tex) {
                        float u = b0 * v0->uv[0] + b1 * v1->uv[0] + b2 * v2->uv[0];
                        float v = b0 * v0->uv[1] + b1 * v1->uv[1] + b2 * v2->uv[1];
                        float tc[4];
                        gfx_sw_sample_tex(d, u, v, tc);
                        for (uint32_t c = 0U; c < 4U; c++) col[c] *= tc[c];
                    }

                    uint8_t *pxp = row + (size_t)x * 4U;
                    if (d->blend_enable) {
                        float sa = gfx_clamp01(col[3]);
                        float isa = 1.0f - sa;
                        float db = (float)pxp[0] / 255.0f;
                        float dg = (float)pxp[1] / 255.0f;
                        float dr = (float)pxp[2] / 255.0f;
                        float da = (float)pxp[3] / 255.0f;
                        pxp[0] = gfx_f32_to_u8(col[2] * sa + db * isa);
                        pxp[1] = gfx_f32_to_u8(col[1] * sa + dg * isa);
                        pxp[2] = gfx_f32_to_u8(col[0] * sa + dr * isa);
                        pxp[3] = gfx_f32_to_u8(sa + da * isa);
                    } else {
                        pxp[0] = gfx_f32_to_u8(col[2]);
                        pxp[1] = gfx_f32_to_u8(col[1]);
                        pxp[2] = gfx_f32_to_u8(col[0]);
                        pxp[3] = gfx_f32_to_u8(col[3]);
                    }
                    pixels_written++;
                }
            }
        }
    }
    return pixels_written;
}

static void gfx_execute_vdm_kick(vphone_t8110_gfx_vm_t *vm) {
    uint32_t slot = (uint32_t)(sgx_rd64(vm, SGX_REG_TA_SLOT_SEL) & 63U);
    uint32_t ctx_raw = vm->sgx_core_words[SGX_REG_TA_CONTEXT / 4U];
    uint32_t ctx = (ctx_raw >> 8) & 63U;
    uint64_t stream_va = sgx_rd64(vm, SGX_REG_VDM_STREAM_BASE);
    uint64_t usc_base = sgx_rd64(vm, SGX_REG_USC_BASE_TA);
    uint32_t dims = vm->sgx_core_words[SGX_REG_TA_DIMS / 4U];
    uint32_t fb_w = (dims & 0xffffU) + 1U;
    uint32_t fb_h = ((dims >> 16) & 0xffffU) + 1U;
    if (fb_w < 16U || fb_h < 16U || fb_w > 4096U || fb_h > 4096U) {
        fb_w = 1125U;
        fb_h = 2436U;
    }

    uint64_t stream_pa = 0ULL;
    bool mapped = gfx_uat_translate_gpu_va(vm, ctx, stream_va, &stream_pa);
    if (!mapped && stream_va != 0ULL) {
        for (uint32_t c = 0U; c < 64U; c++) {
            if (gfx_uat_translate_gpu_va(vm, c, stream_va, &stream_pa)) {
                ctx = c;
                mapped = true;
                break;
            }
        }
    }

    uint32_t draws = 0U;
    if (mapped) {
        draws = gfx_vdm_run_stream(vm, ctx, stream_va, usc_base, fb_w, fb_h);
    }

    vm->sgx_last_ta_slot_mask = (1ULL << slot);
    vm->stats.vdm_kicks++;
    vm->sgx_gpu_irq_status |= SGX_GPU_IRQ_BIT_TA;
    vm->sgx_ta_comp_mask |= vm->sgx_last_ta_slot_mask;
    vm->stats.gpu_irqs++;
    vm->sgx_cycle_cnt += 4096ULL;
    vm->sgx_active_cnt += 1024ULL;

    if (vm->trace) {
        fprintf(stderr, "[GFX-KICK] VDM/TA #%llu slot=%u ctx=%u stream_va=0x%llx (mapped=%d) usc=0x%llx dims=%ux%u draws=%u verts=%u\n",
                (unsigned long long)vm->stats.vdm_kicks, slot, ctx,
                (unsigned long long)stream_va, mapped ? 1 : 0,
                (unsigned long long)usc_base, fb_w, fb_h, draws, vm->tvb.pass.vertex_count);
    }
}

static void gfx_execute_3d_kick(vphone_t8110_gfx_vm_t *vm) {
    uint32_t slot = (uint32_t)(sgx_rd64(vm, SGX_REG_3D_SLOT_SEL) & 63U);
    uint32_t ctx_raw = vm->sgx_core_words[SGX_REG_3D_CONTEXT / 4U];
    uint32_t ctx = (ctx_raw >> 8) & 63U;
    uint64_t dims = sgx_rd64(vm, SGX_REG_3D_DIMS);
    uint64_t att_start = sgx_rd64(vm, SGX_REG_ATTACH0_START);
    uint64_t att_end = sgx_rd64(vm, SGX_REG_ATTACH0_END);
    uint64_t target_va = (att_start != 0ULL) ? att_start : vm->tvb.target_va;
    bool used_metal = false;
    uint64_t written_bytes = 0ULL;

    if (vm->tvb.valid && target_va != 0ULL && vm->tvb.width > 0U && vm->tvb.height > 0U) {
        uint64_t tpa = 0ULL;
        if (!gfx_uat_translate_gpu_va(vm, ctx, target_va, &tpa)) {
            if (gfx_uat_translate_gpu_va(vm, vm->tvb.ctx_id, target_va, &tpa)) {
                ctx = vm->tvb.ctx_id;
            } else {
                for (uint32_t c = 0U; c < 64U; c++) {
                    if (gfx_uat_translate_gpu_va(vm, c, target_va, &tpa)) { ctx = c; break; }
                }
            }
        }
        size_t fb_bytes = (size_t)vm->tvb.stride * (size_t)vm->tvb.height;
        if (tpa != 0ULL && fb_bytes > 0U && fb_bytes <= (32U << 20)) {
            if (vm->fb_bounce_cap < fb_bytes) {
                uint8_t *nb = realloc(vm->fb_bounce, fb_bytes);
                if (nb) { vm->fb_bounce = nb; vm->fb_bounce_cap = fb_bytes; }
            }
            if (vm->fb_bounce && vm->fb_bounce_cap >= fb_bytes) {
                if (!vm->tvb.pass.clear_enable) {
                    (void)gfx_uat_read(vm, ctx, target_va, vm->fb_bounce, fb_bytes);
                }
                /* Fetch and untile any guest 2D textures bound to draws in this pass. */
                uint8_t *tex_allocs[VPHONE_T8110_3D_MAX_DRAWS];
                memset(tex_allocs, 0, sizeof(tex_allocs));
                for (uint32_t di = 0U; di < vm->tvb.pass.draw_count; di++) {
                    vphone_t8110_3d_draw_t *d = &vm->tvb.pass.draws[di];
                    d->tex_bgra = NULL;
                    if (d->textured && vm->tvb.draw_tex_va[di] != 0ULL) {
                        uint32_t lin_stride = 0U;
                        if (gfx_fetch_guest_texture(vm, ctx, vm->tvb.draw_tex_va[di],
                                                    d->tex_width, d->tex_height,
                                                    vm->tvb.draw_tex_tile_side[di],
                                                    vm->tvb.draw_tex_tiled[di] != 0U,
                                                    &tex_allocs[di], &lin_stride)) {
                            d->tex_bgra = tex_allocs[di];
                            d->tex_stride = lin_stride;
                        }
                    }
                }

                if (vm->metal && vphone_t8110_gfx_metal_render(vm->metal, &vm->tvb.pass, vm->fb_bounce, vm->tvb.stride)) {
                    used_metal = true;
                    vm->stats.metal_3d_passes++;
                    vm->stats.render3d_pixels += (uint64_t)vm->tvb.width * (uint64_t)vm->tvb.height;
                } else {
                    vm->stats.render3d_pixels += vphone_t8110_gfx_sw_render_3d(&vm->tvb.pass, vm->fb_bounce, vm->tvb.stride);
                }

                for (uint32_t di = 0U; di < vm->tvb.pass.draw_count; di++) {
                    free(tex_allocs[di]);
                    vm->tvb.pass.draws[di].tex_bgra = NULL;
                }

                if (gfx_uat_write(vm, ctx, target_va, vm->fb_bounce, fb_bytes)) {
                    __asm__ volatile("dsb sy" ::: "memory");
                    written_bytes = fb_bytes;
                    vm->stats.gpu_bytes_written += fb_bytes;
                }
            }
        }
        vm->tvb.valid = false;
    }

    vm->sgx_last_3d_slot_mask = (1ULL << slot);
    vm->stats.render3d_kicks++;
    vm->sgx_3d_status = 1ULL;
    vm->sgx_gpu_irq_status |= SGX_GPU_IRQ_BIT_3D;
    vm->sgx_3d_comp_mask |= vm->sgx_last_3d_slot_mask;
    vm->stats.gpu_irqs++;
    vm->sgx_cycle_cnt += 8192ULL;
    vm->sgx_active_cnt += 2048ULL;

    if (vm->trace) {
        fprintf(stderr, "[GFX-KICK] ISP/3D #%llu slot=%u ctx=%u dims=0x%llx attach=[0x%llx..0x%llx] target=0x%llx metal=%d bytes=%llu\n",
                (unsigned long long)vm->stats.render3d_kicks, slot, ctx,
                (unsigned long long)dims, (unsigned long long)att_start, (unsigned long long)att_end,
                (unsigned long long)target_va, used_metal ? 1 : 0, (unsigned long long)written_bytes);
    }
}

static bool gfx_sgx_core_access(vphone_t8110_gfx_vm_t *vm, uint64_t off, uint32_t width,
                                bool is_write, uint64_t *inout_val) {
    if ((width != 4U && width != 8U) || (off & ((uint64_t)width - 1ULL)) != 0ULL ||
        off + width > GFX_SGX_CORE_SIZE) {
        return false;
    }

    if (width == 4U) {
        if (is_write) {
            uint32_t v = (uint32_t)(*inout_val);
            vm->sgx_core_words[off / 4U] = v;
            if (off == SGX_REG_CDM_KICK || off == SGX_REG_CDM_RESUME_KICK) {
                gfx_execute_cdm_kick(vm);
            } else if (off == SGX_REG_VDM_KICK && v != 2U) {
                gfx_execute_vdm_kick(vm);
            } else if (off == SGX_REG_ISP_KICK && v != 2U) {
                gfx_execute_3d_kick(vm);
            }
        } else {
            if (off == SGX_REG_3D_STATUS) {
                *inout_val = vm->sgx_3d_status & 0xffffffffULL;
            } else if (off == SGX_REG_3D_DRAIN_STATUS) {
                *inout_val = 1ULL; /* TVB/ISP drain complete (b000 0x27b90 tbnz w8, #0) */
            } else if (off == SGX_REG_3D_FLUSH_CMD || off == SGX_REG_CDM_STATUS || off == SGX_REG_VDM_STATUS) {
                *inout_val = 0ULL;
            } else {
                *inout_val = (uint64_t)vm->sgx_core_words[off / 4U];
            }
        }
        return true;
    }

    /* 64-bit SGX Core access */
    if (is_write) {
        uint64_t v = *inout_val;
        if (off == SGX_REG_MMU_FLUSH_CMD) {
            sgx_wr64(vm, off, v);
            vm->stats.mmu_flushes++;
            gfx_sync_shared_uat_tables(vm, false);
        } else if (off == SGX_REG_GPU_IRQ_ACK) {
            vm->sgx_gpu_irq_status &= ~v;
        } else if (off == SGX_REG_TA_COMP_ACK) {
            vm->sgx_ta_comp_mask &= ~v;
        } else if (off == SGX_REG_3D_COMP_ACK) {
            vm->sgx_3d_comp_mask &= ~v;
        } else if (off == SGX_REG_CDM_COMP_ACK) {
            vm->sgx_cdm_comp_mask &= ~v;
        } else {
            sgx_wr64(vm, off, v);
            if (off == SGX_REG_CDM_KICK || off == SGX_REG_CDM_RESUME_KICK) {
                gfx_execute_cdm_kick(vm);
            }
        }
    } else {
        if (off == SGX_REG_MMU_FLUSH_STATUS) {
            *inout_val = 0ULL; /* complete */
        } else if (off == SGX_REG_3D_STATUS) {
            *inout_val = vm->sgx_3d_status;
        } else if (off == SGX_REG_CYCLE_CNT) {
            vm->sgx_cycle_cnt += 64ULL;
            *inout_val = vm->sgx_cycle_cnt;
        } else if (off == SGX_REG_ACTIVE_CNT) {
            *inout_val = vm->sgx_active_cnt;
        } else if (off == SGX_REG_GPU_IRQ_STATUS) {
            *inout_val = vm->sgx_gpu_irq_status;
        } else if (off == SGX_REG_TA_COMP_STATUS) {
            *inout_val = vm->sgx_ta_comp_mask;
        } else if (off == SGX_REG_3D_COMP_STATUS) {
            *inout_val = vm->sgx_3d_comp_mask;
        } else if (off == SGX_REG_CDM_COMP_STATUS) {
            *inout_val = vm->sgx_cdm_comp_mask;
        } else {
            *inout_val = sgx_rd64(vm, off);
        }
    }
    return true;
}

static bool gfx_sgx_fender_access(vphone_t8110_gfx_vm_t *vm, uint64_t off, uint32_t width,
                                  bool is_write, uint64_t *inout_val) {
    if ((width != 4U && width != 8U) || (off & ((uint64_t)width - 1ULL)) != 0ULL ||
        off + width > GFX_SGX_FENDER_SIZE) {
        return false;
    }
    if (width == 8U) {
        uint64_t lo = *inout_val & 0xffffffffULL, hi = *inout_val >> 32;
        if (!gfx_sgx_fender_access(vm, off, 4U, is_write, &lo)) return false;
        if (!gfx_sgx_fender_access(vm, off + 4U, 4U, is_write, &hi)) return false;
        if (!is_write) *inout_val = (hi << 32) | lo;
        return true;
    }
    if (is_write) {
        uint32_t v = (uint32_t)(*inout_val);
        if (off == 0x01000ULL) v &= ~0x10U; /* DFenderMGPU P-state settled */
        vm->sgx_fender_words[off / 4U] = v;
    } else {
        if (off == 0x01500ULL)      *inout_val = 0ULL; /* VPhoneGFXFenderIO allowPowerUp core-mask query */
        else if (off == 0x04000ULL) *inout_val = 0x05001000ULL; /* G14P B0 GPU_ID */
        else if (off == 0x04010ULL) *inout_val = 0x00010404ULL;
        else if (off == 0x04014ULL) *inout_val = 0x00010404ULL;
        else if (off == 0x04018ULL) *inout_val = 0x03220000ULL; /* DM slot counts (TA=2, 3D=2, CL=3) */
        else if (off == 0x0401cULL) *inout_val = 0x00001111ULL; /* 1 mGPU, 1x slice/cache multipliers */
        else if (off == 0x10010ULL) *inout_val = vm->sgx_fender_words[0x10000ULL / 4U]; /* GCPMS disable ack */
        else if (off == 0x10080ULL) *inout_val = 0ULL; /* agfGCPMSUpdateDashboard settled */
        else *inout_val = (uint64_t)vm->sgx_fender_words[off / 4U];
    }
    return true;
}

/* ==================== GFX-Side ASCv4 IOP + CpAd MMIO ==================== */

static bool gfx_asc_can_claim_irq(const vphone_t8110_gfx_vm_t *vm, uint32_t *out_event) {
    if ((vm->iop_ctl_80c & 1U) == 0U) return false;
    /* Priority: A2I mailbox nonempty (0x40000) -> GPU IRQ (0x10000) -> Timer (0x70000) */
    if (vm->iop_in.enabled && vm->iop_in.count > 0U && (vm->iop_fifo_mask & 0x10U) == 0U) {
        if (out_event) *out_event = 0x40000U;
        return true;
    }
    if (vm->sgx_gpu_irq_status != 0ULL && (vm->iop_masks[0] & 1U) == 0U) {
        if (out_event) *out_event = 0x10000U;
        return true;
    }
    if (gfx_timer_pending(vm)) {
        if (out_event) *out_event = 0x70000U;
        return true;
    }
    return false;
}

static bool gfx_vm_mmio_access(vphone_t8110_gfx_vm_t *vm, uint64_t ipa, uint32_t width,
                               bool is_write, uint64_t *inout_val) {
    /* 1. GFX ASCWrapV4 IOP registers (0x206400000) */
    if (ipa >= GFX_ASC0_BASE && ipa < GFX_ASC0_BASE + GFX_ASC0_SIZE) {
        uint64_t off = ipa - GFX_ASC0_BASE;
        if (off == 0x40ULL && width == 4U) {
            if (is_write) vm->iop_ctl_40 = (uint32_t)(*inout_val);
            else *inout_val = vm->iop_ctl_40;
            return true;
        }
        if (off == 0x400ULL && width == 4U) {
            if (is_write) vm->iop_ctl_400 = (uint32_t)(*inout_val);
            else *inout_val = vm->iop_ctl_400;
            return true;
        }
        if (off == 0x80cULL && width == 4U) {
            if (is_write) vm->iop_ctl_80c = (uint32_t)(*inout_val);
            else *inout_val = vm->iop_ctl_80c;
            return true;
        }
        if (off == 0x818ULL && width == 4U && !is_write) {
            uint32_t ev = 0U;
            if (gfx_asc_can_claim_irq(vm, &ev)) {
                if (ev == 0x10000U) vm->iop_masks[0] |= 1U;
                *inout_val = ev;
            } else {
                *inout_val = 0U;
            }
            return true;
        }
        if (off >= 0xa00ULL && off < 0xa18ULL && width == 4U) {
            uint32_t idx = (uint32_t)((off - 0xa00ULL) / 4ULL);
            if (is_write) vm->iop_masks[idx] |= (uint32_t)(*inout_val);
            else *inout_val = vm->iop_masks[idx];
            return true;
        }
        if (off >= 0xa80ULL && off < 0xa98ULL && width == 4U) {
            uint32_t idx = (uint32_t)((off - 0xa80ULL) / 4ULL);
            if (is_write) vm->iop_masks[idx] &= ~(uint32_t)(*inout_val);
            else *inout_val = vm->iop_masks[idx];
            return true;
        }
        if (off == 0x1000ULL && width == 4U) {
            if (is_write) vm->iop_reg_1000 = (uint32_t)(*inout_val);
            else *inout_val = vm->iop_reg_1000;
            return true;
        }
        if (off == 0x1004ULL && width == 4U) {
            if (is_write) vm->iop_reg_1004 = (uint32_t)(*inout_val);
            else *inout_val = vm->iop_reg_1004;
            return true;
        }
        if (off == 0x1010ULL && width == 4U) {
            if (is_write) vm->iop_ipi |= (uint32_t)(*inout_val);
            else *inout_val = vm->iop_ipi;
            return true;
        }
        if (off == 0x1014ULL && width == 4U) {
            if (is_write) vm->iop_ipi_b |= (uint32_t)(*inout_val);
            else *inout_val = vm->iop_ipi_b;
            return true;
        }
        if (off == 0x1018ULL && width == 4U) {
            if (is_write) vm->iop_ipi &= ~(uint32_t)(*inout_val);
            else *inout_val = vm->iop_ipi;
            return true;
        }
        if (off == 0x4100ULL && width == 4U) {
            if (is_write) vm->iop_fifo_mask |= (uint32_t)(*inout_val);
            else *inout_val = vm->iop_fifo_mask;
            return true;
        }
        if (off == 0x4108ULL && width == 4U && is_write) {
            vm->iop_fifo_mask &= ~(uint32_t)(*inout_val);
            return true;
        }
        if (off == 0x4120ULL && width == 4U) {
            if (is_write) vm->iop_reg_4120 = (uint32_t)(*inout_val);
            else *inout_val = vm->iop_reg_4120;
            return true;
        }
        if (off == 0x4128ULL && width == 4U) {
            if (is_write) vm->iop_reg_4128 = (uint32_t)(*inout_val);
            else *inout_val = vm->iop_reg_4128;
            return true;
        }
        if (off == 0x4110ULL && width == 4U) {
            if (is_write) fifo_config(&vm->iop_in, (uint32_t)(*inout_val));
            else *inout_val = fifo_status(&vm->iop_in);
            return true;
        }
        if (off == 0x4114ULL && width == 4U) {
            if (is_write) fifo_config(&vm->iop_out, (uint32_t)(*inout_val));
            else *inout_val = fifo_status(&vm->iop_out);
            return true;
        }
        if (off == 0x4810ULL && width == 8U && !is_write) {
            if (vm->iop_in.enabled && vm->iop_in.count > 0U) {
                vm->iop_in.reading = true;
                *inout_val = vm->iop_in.entries[vm->iop_in.head].data;
            } else {
                *inout_val = 0ULL;
            }
            return true;
        }
        if (off == 0x4818ULL && width == 8U && !is_write) {
            gfx_msg_t msg = {0};
            uint32_t pre = fifo_status(&vm->iop_in);
            if (vm->iop_in.reading && fifo_pop(&vm->iop_in, &msg)) {
                vm->iop_in.reading = false;
                *inout_val = ((uint64_t)pre << 32) | (uint64_t)msg.ep;
            } else {
                vm->iop_in.reading = false;
                *inout_val = ((uint64_t)pre << 32);
            }
            return true;
        }
        if (off == 0x4820ULL && width == 8U && is_write) {
            vm->iop_out.staged_payload = *inout_val;
            vm->iop_out.has_payload = true;
            return true;
        }
        if (off == 0x4828ULL && width == 8U && is_write) {
            uint8_t ep = (uint8_t)((*inout_val) & 0xffULL);
            uint64_t payload = vm->iop_out.has_payload ? vm->iop_out.staged_payload : 0ULL;
            vm->iop_out.has_payload = false;
            (void)fifo_push(&vm->iop_out, ep, payload);
            vm->stats.rtkit_i2a_msgs++;
            if (vm->trace) {
                fprintf(stderr, "[GFX-FW] -> AP ep=0x%02x data=0x%016llx\n", ep, (unsigned long long)payload);
            }
            return true;
        }
        if (!is_write) *inout_val = 0ULL;
        return true;
    }

    /* 2. GFX CpAd aperture (0x206000000, 4 MiB) */
    if (ipa >= GFX_CPAD_BASE && ipa < GFX_CPAD_BASE + GFX_CPAD_SIZE) {
        uint64_t off = ipa - GFX_CPAD_BASE;
        if (off == 0x51838ULL && !is_write) { *inout_val = vm->ehid10; return true; }
        if (off == 0x120008ULL) {
            if (is_write) vm->cpad_control = (uint32_t)(*inout_val);
            else *inout_val = vm->cpad_control;
            return true;
        }
        if (off == 0x140120ULL) {
            if (is_write) vm->cpad_cluster_cfg = *inout_val;
            else *inout_val = vm->cpad_cluster_cfg;
            return true;
        }
        if (!is_write) *inout_val = 0ULL;
        return true;
    }

    /* 3. SGX Core register aperture (0x204000000, 128 KiB) */
    if (ipa >= GFX_SGX_CORE_BASE && ipa < GFX_SGX_CORE_BASE + GFX_SGX_CORE_SIZE) {
        return gfx_sgx_core_access(vm, ipa - GFX_SGX_CORE_BASE, width, is_write, inout_val);
    }

    /* 4. SGX Fender / DFenderMGPU / GFenderCfg / GCPMS / GMGIFAF / HAT (0x204d00000, 2 MiB) */
    if (ipa >= GFX_SGX_FENDER_BASE && ipa < GFX_SGX_FENDER_BASE + GFX_SGX_FENDER_SIZE) {
        return gfx_sgx_fender_access(vm, ipa - GFX_SGX_FENDER_BASE, width, is_write, inout_val);
    }

    /* 5. Auxiliary D16AP MMIO windows mapped by XNU Gx2S (MCC/PMGR/Temp/Metrology/PTD/ANE) */
    if ((ipa >= GFX_MCC_PMGR_BASE && ipa < GFX_MCC_PMGR_BASE + GFX_MCC_PMGR_SIZE) ||
        (ipa >= GFX_PMGR_TEMP_BASE && ipa < GFX_PMGR_TEMP_BASE + GFX_PMGR_TEMP_SIZE) ||
        (ipa >= GFX_ANE_DB_BASE && ipa < GFX_ANE_DB_BASE + GFX_ANE_DB_SIZE)) {
        uint32_t slot = (uint32_t)((ipa >> 2) & 1023U);
        if (is_write) vm->aux_mmio_regs[slot] = (uint32_t)(*inout_val);
        else *inout_val = vm->aux_mmio_regs[slot];
        return true;
    }

    return false;
}

/* ==================== Stage-2 Protected Table Store Emulation ==================== */

static bool gfx_handle_table_store(vphone_t8110_gfx_vm_t *vm, uint64_t pc, uint64_t esr, uint64_t ipa) {
    if (!vm->shadow_active || !vm->gl1_active) return false;
    if (ipa < vm->guest_tables_pa || ipa + 8ULL > vm->guest_tables_pa + GFX_TABLE_BYTES) return false;
    if ((ipa & 7ULL) != 0ULL) return false;

    uint64_t val = 0ULL;
    vphone_mmio_access_t ma = vphone_mmio_access(esr);
    if (ma.valid && ma.store && ma.width == 8U) {
        if (ma.reg != 31U) (void)hv_vcpu_get_reg(vm->vcpu, (hv_reg_t)(HV_REG_X0 + ma.reg), &val);
    } else {
        /* Decode 64-bit STLR Xt, [Xn] or STR Xt, [Xn, #imm] directly from immutable __TEXT. */
        if (pc < vm->va_base || pc - vm->va_base + 4ULL > vm->code_bytes) return false;
        uint32_t iw = rd32_le(vm->storage + (size_t)(pc - vm->va_base));
        uint32_t rt = iw & 31U;
        if ((iw & 0xfffffc00U) == 0xc89ffc00U || /* STLR Xt, [Xn] */
            (iw & 0xffc00000U) == 0xf9000000U || /* STR Xt, [Xn, #uimm] */
            (iw & 0xffe00c00U) == 0xf8000000U || /* STUR / STR post/pre */
            (iw & 0xffe00c00U) == 0xf8200800U) { /* STR Xt, [Xn, Xm] */
            if (rt != 31U) (void)hv_vcpu_get_reg(vm->vcpu, (hv_reg_t)(HV_REG_X0 + rt), &val);
        } else {
            return false;
        }
    }

    size_t off = (size_t)(ipa - vm->guest_tables_pa);
    wr64_le(vm->storage + vm->tables_offset + off, val);
    gfx_resynth_fw_shadow_tables(vm);
    vm->asid_gen++;
    gfx_select_shadow_ttbr(vm);
    (void)hv_vcpu_set_reg(vm->vcpu, HV_REG_PC, pc + 4ULL);
    return true;
}

/* ==================== Core vCPU Execution Loop ==================== */

static bool gfx_handle_ldp_stp_mmio(vphone_t8110_gfx_vm_t *vm, uint64_t pc, uint64_t ipa) {
    if (pc < vm->va_base || pc - vm->va_base + 4ULL > vm->code_bytes) return false;
    uint32_t iw = rd32_le(vm->storage + (size_t)(pc - vm->va_base));
    /* 64-bit LDP/STP signed-offset/pre/post-index: op=0b1010100xxL */
    if ((iw & 0xfe000000U) != 0xa8000000U) return false;
    uint32_t opc = (iw >> 30) & 3U;
    if (opc != 2U) return false; /* 64-bit pair */
    bool is_load = ((iw >> 22) & 1U) != 0U;
    uint32_t rt1 = iw & 31U;
    uint32_t rn  = (iw >> 5) & 31U;
    uint32_t rt2 = (iw >> 10) & 31U;
    uint32_t mode = (iw >> 23) & 3U; /* 1=post, 2=signed-off, 3=pre */
    if (mode != 1U && mode != 2U && mode != 3U) return false;

    uint64_t v1 = 0ULL, v2 = 0ULL;
    if (!is_load) {
        if (rt1 != 31U) (void)hv_vcpu_get_reg(vm->vcpu, (hv_reg_t)(HV_REG_X0 + rt1), &v1);
        if (rt2 != 31U) (void)hv_vcpu_get_reg(vm->vcpu, (hv_reg_t)(HV_REG_X0 + rt2), &v2);
    }
    if (!gfx_vm_mmio_access(vm, ipa, 8U, !is_load, &v1) ||
        !gfx_vm_mmio_access(vm, ipa + 8ULL, 8U, !is_load, &v2)) {
        return false;
    }
    if (is_load) {
        if (rt1 != 31U) (void)hv_vcpu_set_reg(vm->vcpu, (hv_reg_t)(HV_REG_X0 + rt1), v1);
        if (rt2 != 31U) (void)hv_vcpu_set_reg(vm->vcpu, (hv_reg_t)(HV_REG_X0 + rt2), v2);
    }
    if (mode == 1U || mode == 3U) {
        int32_t imm7 = (int32_t)((iw >> 15) & 0x7fU);
        if (imm7 & 0x40) imm7 |= ~0x7f;
        uint64_t base_v = 0ULL;
        if (rn == 31U) (void)hv_vcpu_get_sys_reg(vm->vcpu, HV_SYS_REG_SP_EL1, &base_v);
        else (void)hv_vcpu_get_reg(vm->vcpu, (hv_reg_t)(HV_REG_X0 + rn), &base_v);
        base_v += (uint64_t)(int64_t)(imm7 * 8);
        if (rn == 31U) (void)hv_vcpu_set_sys_reg(vm->vcpu, HV_SYS_REG_SP_EL1, base_v);
        else (void)hv_vcpu_set_reg(vm->vcpu, (hv_reg_t)(HV_REG_X0 + rn), base_v);
    }
    (void)hv_vcpu_set_reg(vm->vcpu, HV_REG_PC, pc + 4ULL);
    return true;
}

static bool gfx_is_enter_va(const vphone_t8110_gfx_vm_t *vm, uint64_t pc) {
    for (uint32_t i = 0; i < vm->enter_count; i++) {
        if (vm->enter_vas[i] == pc) return true;
    }
    return false;
}

static bool gfx_is_exit_va(const vphone_t8110_gfx_vm_t *vm, uint64_t pc) {
    for (uint32_t i = 0; i < vm->exit_count; i++) {
        if (vm->exit_vas[i] == pc) return true;
    }
    return false;
}

static int gfx_vm_run_until_idle(vphone_t8110_gfx_vm_t *vm, uint32_t max_exits, bool wait_for_hello) {
    uint32_t wfi_idle = 0U;
    uint64_t t_start_ns = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    for (uint32_t step = 0U; step < max_exits; step++) {
        if ((step & 0x3ffU) == 0x3ffU) {
            uint64_t elapsed_ms = (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t_start_ns) / 1000000ULL;
            if (elapsed_ms >= 500ULL) {
                if (vm->trace) {
                    uint64_t dbg_pc = 0ULL;
                    (void)hv_vcpu_get_reg(vm->vcpu, HV_REG_PC, &dbg_pc);
                    fprintf(stderr, "[GFX-VM] time budget (%llums, step=%u) at pc=0x%llx\n",
                            (unsigned long long)elapsed_ms, step, (unsigned long long)dbg_pc);
                }
                return 0;
            }
        }
        uint32_t irq_ev = 0U;
        bool irq_pend = gfx_asc_can_claim_irq(vm, &irq_ev);
        (void)hv_vcpu_set_pending_interrupt(vm->vcpu, HV_INTERRUPT_TYPE_IRQ, irq_pend);

        hv_return_t rc = hv_vcpu_run(vm->vcpu);
        if (rc != HV_SUCCESS) return -EIO;

        hv_exit_reason_t reason = vm->vexit->reason;
        if (reason == HV_EXIT_REASON_CANCELED || reason == HV_EXIT_REASON_VTIMER_ACTIVATED) {
            continue;
        }
        if (reason != HV_EXIT_REASON_EXCEPTION) {
            return -EIO;
        }

        uint64_t esr = vm->vexit->exception.syndrome;
        uint64_t far = vm->vexit->exception.virtual_address;
        uint64_t ipa = vm->vexit->exception.physical_address;
        uint32_t ec  = (uint32_t)((esr >> 26) & 0x3fU);
        uint64_t pc  = 0ULL;
        (void)hv_vcpu_get_reg(vm->vcpu, HV_REG_PC, &pc);

        /* Hardware breakpoint: GENTER #1 / GEXIT interception */
        if (ec == 0x30U || ec == 0x31U) {
            if (gfx_is_enter_va(vm, pc)) {
                uint64_t cpsr = 0ULL;
                (void)hv_vcpu_get_reg(vm->vcpu, HV_REG_CPSR, &cpsr);
                vm->gl1_call_pc = pc;
                vm->gl1_caller_cpsr = cpsr;
                vm->stats.genter_count++;

                if (vm->gl1_first_done && !vm->shadow_active) {
                    if (!gfx_activate_shadow_tables(vm)) return -EIO;
                } else if (vm->shadow_active) {
                    gfx_sync_shared_uat_tables(vm, false);
                }

                gfx_swap_bank_regs(vm);
                vm->gl1_active = true;
                if (vm->shadow_active) gfx_select_shadow_ttbr(vm);
                (void)hv_vcpu_set_reg(vm->vcpu, HV_REG_CPSR, cpsr | 0x3c5ULL);
                (void)hv_vcpu_set_reg(vm->vcpu, HV_REG_PC, vm->gxf_entry);
                continue;
            }
            if (gfx_is_exit_va(vm, pc)) {
                if (!vm->gl1_first_done) vm->gl1_first_done = true;
                gfx_swap_bank_regs(vm);
                vm->gl1_active = false;
                if (vm->shadow_active) {
                    gfx_sync_shared_uat_tables(vm, false);
                    gfx_select_shadow_ttbr(vm);
                }
                (void)hv_vcpu_set_reg(vm->vcpu, HV_REG_CPSR, vm->gl1_caller_cpsr);
                (void)hv_vcpu_set_reg(vm->vcpu, HV_REG_PC, vm->gl1_call_pc + 4ULL);
                continue;
            }
            if (vm->trace) {
                fprintf(stderr, "[GFX-VM] unexpected debug bpt pc=0x%llx esr=0x%llx\n",
                        (unsigned long long)pc, (unsigned long long)esr);
            }
            return -EIO;
        }

        /* WFI / WFE */
        if (ec == 0x01U) {
            (void)hv_vcpu_set_reg(vm->vcpu, HV_REG_PC, pc + 4ULL);
            if (gfx_asc_can_claim_irq(vm, NULL)) {
                wfi_idle = 0U;
                continue;
            }
            if (wait_for_hello) {
                if (vm->iop_out.count > 0U) {
                    vm->fw_booted = true;
                    vm->stats.fw_ready = 1U;
                    return 0;
                }
                if ((vm->cntp_ctl & 1ULL) != 0ULL && (vm->cntp_ctl & 2ULL) == 0ULL && vm->cntp_cval_valid) {
                    uint64_t now = gfx_now(vm);
                    if ((int64_t)(vm->cntp_cval - now) > 0 && (vm->cntp_cval - now) <= 1200000ULL) {
                        vm->vtime_offset += (vm->cntp_cval - now) + 1ULL;
                        wfi_idle++;
                        if (wfi_idle < 64U) continue;
                    }
                }
                if (++wfi_idle > 64U) return -ETIMEDOUT;
                continue;
            }
            return 0; /* Live GFX firmware parked cleanly at WFI! */
        }

        /* MSR / MRS sysreg traps */
        if (ec == 0x18U) {
            uint32_t op0 = (uint32_t)((esr >> 20) & 3U);
            uint32_t op2 = (uint32_t)((esr >> 17) & 7U);
            uint32_t op1 = (uint32_t)((esr >> 14) & 7U);
            uint32_t crn = (uint32_t)((esr >> 10) & 15U);
            uint32_t rt  = (uint32_t)((esr >> 5)  & 31U);
            uint32_t crm = (uint32_t)((esr >> 1)  & 15U);
            bool is_read = (esr & 1ULL) != 0ULL;
            uint64_t val = 0ULL;
            if (!is_read && rt != 31U) {
                (void)hv_vcpu_get_reg(vm->vcpu, (hv_reg_t)(HV_REG_X0 + rt), &val);
            }

            if (op0 == 3U && op1 == 3U && crn == 14U && crm == 0U && op2 == 1U && is_read) {
                val = gfx_now(vm);
            } else if (op0 == 3U && op1 == 3U && crn == 14U && crm == 2U && op2 <= 2U) {
                uint64_t now = gfx_now(vm);
                if (is_read) {
                    if (op2 == 0U)      val = (vm->cntp_cval - now) & 0xffffffffULL;
                    else if (op2 == 1U) val = vm->cntp_ctl | (gfx_timer_pending(vm) ? 4ULL : 0ULL);
                    else                val = vm->cntp_cval;
                } else {
                    if (op2 == 0U)      { vm->cntp_cval = now + (uint64_t)(int64_t)(int32_t)val; vm->cntp_cval_valid = true; }
                    else if (op2 == 1U) { vm->cntp_ctl = val & 3ULL; }
                    else                { vm->cntp_cval = val; vm->cntp_cval_valid = true; }
                }
            } else if (op0 == 3U && op1 == 0U && crn == 15U) {
                if (crm == 3U && op2 == 1U)       { if (is_read) val = vm->ehid3;  else vm->ehid3 = val; }
                else if (crm == 4U && op2 == 1U)  { if (is_read) val = vm->ehid4;  else vm->ehid4 = val; }
                else if (crm == 10U && op2 == 1U) { if (is_read) val = vm->ehid10; else vm->ehid10 = val; }
                else if (crm == 8U && op2 == 0U)  { if (is_read) val = vm->hid8;   else vm->hid8 = val; }
                else if (crm == 1U && op2 == 2U)  { if (is_read) val = vm->ehid20; else vm->ehid20 = val; }
                else if (is_read) val = 0ULL;
            } else if (op0 == 3U && op1 == 1U && crn == 15U && crm == 0U && op2 == 1U) {
                if (is_read) val = vm->ctx_ptr; else vm->ctx_ptr = val;
            } else if (op0 == 3U && op1 == 7U && crn == 15U && crm == 4U && op2 == 0U) {
                if (is_read) val = vm->aon_ctl; else vm->aon_ctl = (uint32_t)val;
            } else if (op0 == 3U && op1 == 5U && crn == 15U && crm == 7U && op2 == 0U) {
                if (is_read) val = vm->pre_llc_flush; else vm->pre_llc_flush = (uint32_t)val;
            } else if (op0 == 3U && op1 == 6U && crn == 15U) {
                if (crm == 1U && op2 == 0U) {
                    if (is_read) val = vm->sprr_config; else vm->sprr_config = val;
                } else if (crm == 1U && op2 == 5U) {
                    if (is_read) val = vm->sprr_el0; else vm->sprr_el0 = val;
                } else if (crm == 1U && op2 == 6U) {
                    if (is_read) val = vm->sprr_el1; else vm->sprr_el1 = val;
                } else if (crm == 1U && op2 == 2U) {
                    if (is_read) val = vm->gxf_config;
                    else {
                        vm->gxf_config = val;
                        if (val == 9ULL && vm->gxf_entry != 0ULL && vm->gxf_vbar != 0ULL) {
                            vm->inactive_bank.vbar = vm->gxf_vbar;
                            gfx_arm_genter_gexit_bpts(vm);
                        }
                    }
                } else if (crm == 8U && op2 == 1U) {
                    if (is_read) val = vm->gxf_entry; else vm->gxf_entry = val;
                } else if (crm == 8U && op2 == 2U) {
                    if (is_read) val = vm->gxf_entry_sec; else vm->gxf_entry_sec = val;
                } else if (crm == 10U && op2 == 2U) {
                    if (is_read) val = vm->gxf_vbar;
                    else { vm->gxf_vbar = val; vm->inactive_bank.vbar = val; }
                } else {
                    uint32_t idx = (crm * 8U + op2) & 15U;
                    if (is_read) val = vm->sprr_slots[idx]; else vm->sprr_slots[idx] = val;
                }
            } else {
                if (is_read) val = 0ULL;
            }

            if (is_read && rt != 31U) {
                (void)hv_vcpu_set_reg(vm->vcpu, (hv_reg_t)(HV_REG_X0 + rt), val);
            }
            (void)hv_vcpu_set_reg(vm->vcpu, HV_REG_PC, pc + 4ULL);
            continue;
        }

        /* Data Abort from EL1: write-protected _rtk_page_tables OR MMIO */
        if (ec == 0x24U) {
            if (gfx_handle_table_store(vm, pc, esr, ipa)) {
                continue;
            }
            vphone_mmio_access_t ma = vphone_mmio_access(esr);
            bool is_write = false, do_wb = false, is_simd = false;
            uint32_t width = 0U, rt = 31U, wb_rn = 31U;
            uint64_t wb_val = 0ULL;
            if (ma.valid) {
                is_write = ma.store;
                width = ma.width;
                rt = ma.reg;
            } else if (gfx_handle_ldp_stp_mmio(vm, pc, ipa)) {
                continue;
            } else if (pc >= vm->va_base && pc - vm->va_base + 4ULL <= vm->code_bytes) {
                /* Decode ISV=0 GPR & SIMD/FP scalar LDR/STR (unscaled, post/pre-index, reg-offset, unsigned-imm). */
                uint32_t iw = rd32_le(vm->storage + (size_t)(pc - vm->va_base));
                uint32_t size_bits = (iw >> 30) & 3U;
                uint32_t v_bit = (iw >> 26) & 1U;
                uint32_t opc = (iw >> 22) & 3U;
                uint32_t rn = (iw >> 5) & 31U;
                rt = iw & 31U;
                bool is_ldst_imm = ((iw & 0x3b000000U) == 0x39000000U);
                bool is_ldst_unsc = ((iw & 0x3b200000U) == 0x38000000U);
                bool is_ldst_reg = ((iw & 0x3b200c00U) == 0x38200800U);
                bool valid_opc = (v_bit == 0U)
                    ? (opc == 0U || opc == 1U)
                    : (opc == 0U || opc == 1U || (size_bits == 0U && (opc == 2U || opc == 3U)));
                if ((is_ldst_imm || is_ldst_unsc || is_ldst_reg) && valid_opc) {
                    is_simd = (v_bit != 0U);
                    is_write = ((opc & 1U) == 0U);
                    width = (is_simd && size_bits == 0U && opc >= 2U) ? 16U : (1U << size_bits);
                    if (is_ldst_unsc) {
                        uint32_t kind = (iw >> 10) & 3U;
                        if (kind == 1U || kind == 3U) { /* post-index or pre-index writeback */
                            int32_t imm9 = (int32_t)((iw >> 12) & 0x1ffU);
                            if (imm9 & 0x100) imm9 |= ~0x1ff;
                            uint64_t base_v = 0ULL;
                            if (rn == 31U) (void)hv_vcpu_get_sys_reg(vm->vcpu, HV_SYS_REG_SP_EL1, &base_v);
                            else (void)hv_vcpu_get_reg(vm->vcpu, (hv_reg_t)(HV_REG_X0 + rn), &base_v);
                            do_wb = true;
                            wb_rn = rn;
                            wb_val = base_v + (uint64_t)(int64_t)imm9;
                        }
                    }
                } else {
                    if (vm->trace) {
                        fprintf(stderr, "[GFX-VM] unhandled ISV=0 abort pc=0x%llx insn=0x%08x far=0x%llx ipa=0x%llx esr=0x%llx\n",
                                (unsigned long long)pc, iw, (unsigned long long)far,
                                (unsigned long long)ipa, (unsigned long long)esr);
                    }
                    return -EIO;
                }
            } else {
                return -EIO;
            }

            if (is_simd) {
                hv_simd_fp_uchar16_t qv;
                memset(&qv, 0, sizeof(qv));
                if (is_write) {
                    (void)hv_vcpu_get_simd_fp_reg(vm->vcpu, (hv_simd_fp_reg_t)(HV_SIMD_FP_REG_Q0 + rt), &qv);
                }
                if (width == 16U) {
                    uint64_t lo = 0ULL, hi = 0ULL;
                    if (is_write) { memcpy(&lo, &qv, 8U); memcpy(&hi, ((const uint8_t *)&qv) + 8U, 8U); }
                    if (!gfx_vm_mmio_access(vm, ipa, 8U, is_write, &lo) ||
                        !gfx_vm_mmio_access(vm, ipa + 8ULL, 8U, is_write, &hi)) {
                        if (vm->trace) {
                            fprintf(stderr, "[GFX-VM] unhandled SIMD16 MMIO %s pc=0x%llx ipa=0x%llx\n",
                                    is_write ? "W" : "R", (unsigned long long)pc, (unsigned long long)ipa);
                        }
                        return -EIO;
                    }
                    if (!is_write) {
                        memcpy(&qv, &lo, 8U);
                        memcpy(((uint8_t *)&qv) + 8U, &hi, 8U);
                        (void)hv_vcpu_set_simd_fp_reg(vm->vcpu, (hv_simd_fp_reg_t)(HV_SIMD_FP_REG_Q0 + rt), qv);
                    }
                } else {
                    uint64_t val = 0ULL;
                    if (is_write) {
                        if (width == 4U) { uint32_t w32 = 0U; memcpy(&w32, &qv, 4U); val = w32; }
                        else { memcpy(&val, &qv, 8U); }
                    }
                    if (!gfx_vm_mmio_access(vm, ipa, width, is_write, &val)) {
                        if (vm->trace) {
                            fprintf(stderr, "[GFX-VM] unhandled SIMD MMIO %s pc=0x%llx ipa=0x%llx w=%u\n",
                                    is_write ? "W" : "R", (unsigned long long)pc, (unsigned long long)ipa, width);
                        }
                        return -EIO;
                    }
                    if (!is_write) {
                        memset(&qv, 0, sizeof(qv));
                        if (width == 4U) { uint32_t w32 = (uint32_t)val; memcpy(&qv, &w32, 4U); }
                        else { memcpy(&qv, &val, 8U); }
                        (void)hv_vcpu_set_simd_fp_reg(vm->vcpu, (hv_simd_fp_reg_t)(HV_SIMD_FP_REG_Q0 + rt), qv);
                    }
                }
            } else {
                uint64_t val = 0ULL;
                if (is_write && rt != 31U) {
                    (void)hv_vcpu_get_reg(vm->vcpu, (hv_reg_t)(HV_REG_X0 + rt), &val);
                }
                if (!gfx_vm_mmio_access(vm, ipa, width, is_write, &val)) {
                    if (vm->trace) {
                        fprintf(stderr, "[GFX-VM] unhandled MMIO %s pc=0x%llx far=0x%llx ipa=0x%llx w=%u esr=0x%llx\n",
                                is_write ? "W" : "R", (unsigned long long)pc, (unsigned long long)far,
                                (unsigned long long)ipa, width, (unsigned long long)esr);
                    }
                    return -EIO;
                }
                if (!is_write && rt != 31U) {
                    if (width == 4U) val &= 0xffffffffULL;
                    (void)hv_vcpu_set_reg(vm->vcpu, (hv_reg_t)(HV_REG_X0 + rt), val);
                }
            }
            if (do_wb) {
                if (wb_rn == 31U) (void)hv_vcpu_set_sys_reg(vm->vcpu, HV_SYS_REG_SP_EL1, wb_val);
                else (void)hv_vcpu_set_reg(vm->vcpu, (hv_reg_t)(HV_REG_X0 + wb_rn), wb_val);
            }
            (void)hv_vcpu_set_reg(vm->vcpu, HV_REG_PC, pc + 4ULL);
            continue;
        }

        if (vm->trace) {
            fprintf(stderr, "[GFX-VM] unexpected exit ec=0x%x pc=0x%llx far=0x%llx ipa=0x%llx esr=0x%llx\n",
                    ec, (unsigned long long)pc, (unsigned long long)far,
                    (unsigned long long)ipa, (unsigned long long)esr);
        }
        return -EIO;
    }
    return 0;
}

/* ==================== rkosftab + Mach-O Loader & Patchbay ==================== */

static bool find_rtk_param(const uint8_t *buf, size_t len, const char tag4[4],
                           size_t *out_off, uint32_t *out_size) {
    size_t cur = 0U;
    while (cur + 8U <= len) {
        char t[4] = { (char)buf[cur + 3], (char)buf[cur + 2], (char)buf[cur + 1], (char)buf[cur + 0] };
        uint32_t sz = rd32_le(buf + cur + 4U);
        cur += 8U;
        if (sz == 0U || cur + sz > len) return false;
        if (memcmp(t, tag4, 4U) == 0) {
            *out_off = cur;
            *out_size = sz;
            return true;
        }
        cur += sz;
    }
    return false;
}

static bool extract_rkosftab_member(const uint8_t *raw, size_t raw_len, const char tag4[4],
                                    const uint8_t **out_ptr, size_t *out_len) {
    if (raw_len < 0x30U || memcmp(raw + 0x20U, "rkosftab", 8U) != 0) return false;
    uint32_t count = rd32_le(raw + 0x28U);
    if (count == 0U || count > 32U || 0x30U + (size_t)count * 16U > raw_len) return false;
    for (uint32_t i = 0; i < count; i++) {
        const uint8_t *e = raw + 0x30U + (size_t)i * 16U;
        uint32_t off = rd32_le(e + 4U);
        uint32_t len = rd32_le(e + 8U);
        if (memcmp(e, tag4, 4U) == 0 && (size_t)off + (size_t)len <= raw_len) {
            *out_ptr = raw + off;
            *out_len = (size_t)len;
            return true;
        }
    }
    return false;
}

static uint32_t gfx_count_changed_text_pages(const vphone_t8110_gfx_vm_t *vm) {
    if (!vm || !vm->storage || !vm->text_orig) return 0U;
    uint32_t changed = 0U;
    for (size_t off = 0U; off < vm->code_bytes; off += (size_t)GFX_PAGE_SIZE) {
        size_t chunk = (vm->code_bytes - off < (size_t)GFX_PAGE_SIZE)
            ? (vm->code_bytes - off) : (size_t)GFX_PAGE_SIZE;
        if (memcmp(vm->storage + off, vm->text_orig + off, chunk) != 0) changed++;
    }
    return changed;
}

vphone_t8110_gfx_vm_t *vphone_t8110_gfx_vm_create(
    const char *fw_dir,
    const char *member_or_null,
    uint8_t *shared_ram_rw,
    uint64_t dram_base,
    uint64_t dram_size,
    bool trace,
    char *err_buf,
    size_t err_cap)
{
    if (!fw_dir || !fw_dir[0] || !shared_ram_rw || dram_size < (64ULL << 20)) {
        set_err(err_buf, err_cap, "invalid arguments to vphone_t8110_gfx_vm_create");
        return NULL;
    }
    const char *member = (member_or_null && strlen(member_or_null) == 4U &&
                          (strcmp(member_or_null, "a000") == 0 || strcmp(member_or_null, "b000") == 0))
        ? member_or_null : "b000";

    char agx_path[1024];
    snprintf(agx_path, sizeof(agx_path), "%s/Firmware/agx/armfw_g14p.im4p", fw_dir);
    size_t raw_len = 0U;
    uint8_t *raw = vphone_fw_load_raw_or_im4p(agx_path, &raw_len);
    if (!raw) {
        set_err(err_buf, err_cap, "failed to load Firmware/agx/armfw_g14p.im4p");
        return NULL;
    }

    const uint8_t *mptr = NULL;
    size_t mlen = 0U;
    if (!extract_rkosftab_member(raw, raw_len, member, &mptr, &mlen) || mlen < sizeof(struct mach_header_64)) {
        free(raw);
        set_err(err_buf, err_cap, "failed to extract rkosftab member from armfw_g14p.im4p");
        return NULL;
    }

    const struct mach_header_64 *mh = (const struct mach_header_64 *)mptr;
    if (mh->magic != MH_MAGIC_64 || mh->filetype != MH_PRELOAD) {
        free(raw);
        set_err(err_buf, err_cap, "armfw_g14p member is not 64-bit MH_PRELOAD");
        return NULL;
    }

    uint64_t text_va = 0ULL, entry_va = 0ULL;
    size_t code_bytes = 0U, total_mem = 0U;
    size_t patchbay_off = 0U, patchbay_sz = 0U;
    size_t tables_off = 0U, tables_sz = 0U;
    bool have_text = false, have_entry = false;

    size_t cmd_off = sizeof(struct mach_header_64);
    for (uint32_t i = 0; i < mh->ncmds && cmd_off + sizeof(struct load_command) <= mlen; i++) {
        const struct load_command *lc = (const struct load_command *)(mptr + cmd_off);
        if (lc->cmdsize < sizeof(struct load_command) || cmd_off + lc->cmdsize > mlen) break;
        if (lc->cmd == LC_SEGMENT_64 && lc->cmdsize >= sizeof(struct segment_command_64)) {
            const struct segment_command_64 *sc = (const struct segment_command_64 *)lc;
            if (sc->vmsize > 0U) {
                if (!have_text) {
                    text_va = sc->vmaddr;
                    code_bytes = (size_t)sc->vmsize;
                    have_text = true;
                }
                const struct section_64 *sects = (const struct section_64 *)(sc + 1);
                for (uint32_t s = 0; s < sc->nsects; s++) {
                    if (strncmp(sects[s].sectname, "_rtk_patchbay", 16) == 0) {
                        patchbay_off = (size_t)(sects[s].addr - text_va);
                        patchbay_sz  = (size_t)sects[s].size;
                    } else if (strncmp(sects[s].sectname, "_rtk_page_tables", 16) == 0) {
                        tables_off = (size_t)(sects[s].addr - text_va);
                        tables_sz  = (size_t)sects[s].size;
                    }
                }
                total_mem += (size_t)sc->vmsize;
            }
        } else if (lc->cmd == LC_UNIXTHREAD && lc->cmdsize >= sizeof(struct load_command) + 8U + 33U * 8U) {
            const uint8_t *st = mptr + cmd_off + sizeof(struct load_command) + 8U;
            entry_va = rd64_le(st + 32U * 8U); /* arm64 pc */
            have_entry = true;
        }
        cmd_off += lc->cmdsize;
    }

    if (!have_text || !have_entry || entry_va < text_va || entry_va - text_va >= code_bytes ||
        patchbay_sz == 0U || tables_sz != GFX_TABLE_BYTES ||
        (code_bytes & (GFX_PAGE_SIZE - 1ULL)) != 0U || (tables_off & (GFX_PAGE_SIZE - 1ULL)) != 0U) {
        free(raw);
        set_err(err_buf, err_cap, "incomplete Mach-O sections in armfw_g14p.im4p");
        return NULL;
    }

    uint8_t *img = calloc(1U, total_mem);
    if (!img) { free(raw); set_err(err_buf, err_cap, "out of memory"); return NULL; }
    size_t cursor = 0U;
    cmd_off = sizeof(struct mach_header_64);
    for (uint32_t i = 0; i < mh->ncmds && cmd_off + sizeof(struct load_command) <= mlen; i++) {
        const struct load_command *lc = (const struct load_command *)(mptr + cmd_off);
        if (lc->cmd == LC_SEGMENT_64 && lc->cmdsize >= sizeof(struct segment_command_64)) {
            const struct segment_command_64 *sc = (const struct segment_command_64 *)lc;
            if (sc->vmsize > 0U && sc->fileoff + sc->filesize <= mlen && cursor + sc->filesize <= total_mem) {
                memcpy(img + cursor, mptr + sc->fileoff, (size_t)sc->filesize);
                cursor += (size_t)sc->vmsize;
            }
        }
        cmd_off += lc->cmdsize;
    }
    free(raw);

    /* Compute real 24A437 AP UAT carveout addresses (exact match with vphone_t8110_boot_stage_firmware_ex). */
    const uint64_t vram_bytes = (dram_size >= (512ULL << 20)) ? (32ULL << 20) : 0ULL;
    const uint64_t uat_carveout_base = dram_base + dram_size - vram_bytes - (4ULL << 20);
    const uint64_t gx2s_pa = uat_carveout_base + 0x40000ULL;
    const uint64_t gptb_pa = uat_carveout_base + 0x44000ULL;
    const uint64_t pplb_pa = uat_carveout_base + 0x48000ULL;
    const uint64_t fw_pa   = uat_carveout_base + 0x100000ULL;
    const uint64_t guest_tables_pa = fw_pa + (uint64_t)tables_off;
    if (total_mem > 0x200000U) {
        free(img);
        set_err(err_buf, err_cap, "armfw_g14p image exceeds 2 MiB iop-gfx-nub carveout");
        return NULL;
    }

    const struct { const char *tag; uint64_t val; } k_pb[] = {
        { "PTPB", guest_tables_pa },
        { "PTPS", (uint64_t)tables_sz },
        { "WrAd", GFX_ASC0_BASE },
        { "CpAd", GFX_CPAD_BASE },
        { "GptB", gptb_pa },
        { "PplB", pplb_pa },
        { "Gx2S", gx2s_pa },
    };
    for (size_t i = 0U; i < sizeof(k_pb) / sizeof(k_pb[0]); i++) {
        size_t poff = 0U;
        uint32_t psz = 0U;
        if (!find_rtk_param(img + patchbay_off, patchbay_sz, k_pb[i].tag, &poff, &psz) || psz != 8U) {
            free(img);
            set_err(err_buf, err_cap, "missing required _rtk_patchbay entry in armfw_g14p.im4p");
            return NULL;
        }
        wr64_le(img + patchbay_off + poff, k_pb[i].val);
    }

    vphone_t8110_gfx_vm_t *vm = calloc(1U, sizeof(*vm));
    if (!vm) { free(img); set_err(err_buf, err_cap, "out of memory"); return NULL; }
    vm->trace = trace;
    vm->shared_ram = shared_ram_rw;
    vm->dram_base = dram_base;
    vm->dram_size = dram_size;
    vm->uat_carveout_base = uat_carveout_base;
    vm->gx2s_pa = gx2s_pa;
    vm->gptb_pa = gptb_pa;
    vm->pplb_pa = pplb_pa;
    vm->code_bytes = code_bytes;
    vm->image_mem_len = total_mem;
    vm->entry_offset = (size_t)(entry_va - text_va);
    vm->va_base = text_va;
    vm->tables_offset = tables_off;
    vm->tables_size = tables_sz;
    vm->guest_tables_pa = guest_tables_pa;
    vm->fw_pa = fw_pa;
    vm->storage_size = (total_mem + (size_t)GFX_PAGE_SIZE - 1U) & ~(size_t)(GFX_PAGE_SIZE - 1U);
    vm->storage = shared_ram_rw + (fw_pa - dram_base);
    memset(vm->storage, 0, 0x200000U);

    vm->el1_shadow = mmap(NULL, GFX_TABLE_BYTES, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    vm->gl1_shadow = mmap(NULL, GFX_TABLE_BYTES, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    vm->shared_el1_shadow = mmap(NULL, GFX_SHARED_SHADOW_BYTES, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    vm->shared_gl1_shadow = mmap(NULL, GFX_SHARED_SHADOW_BYTES, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    vm->text_orig = malloc(code_bytes);
    vm->sgx_core_words = calloc(GFX_SGX_CORE_SIZE / 4U, sizeof(uint32_t));
    vm->sgx_fender_words = calloc(GFX_SGX_FENDER_SIZE / 4U, sizeof(uint32_t));
    if (vm->el1_shadow == MAP_FAILED || vm->gl1_shadow == MAP_FAILED ||
        vm->shared_el1_shadow == MAP_FAILED || vm->shared_gl1_shadow == MAP_FAILED ||
        !vm->text_orig || !vm->sgx_core_words || !vm->sgx_fender_words) {
        free(img);
        vphone_t8110_gfx_vm_destroy(vm);
        set_err(err_buf, err_cap, "failed to allocate GFX VM memory");
        return NULL;
    }

    memcpy(vm->storage, img, total_mem);
    memcpy(vm->text_orig, img, code_bytes);
    free(img);

    /* Scan immutable __TEXT for GENTER #1 (0x00201421) and GEXIT (0x00201400) sites. */
    for (size_t off = 0U; off + 4U <= code_bytes; off += 4U) {
        uint32_t w = rd32_le(vm->storage + off);
        if (w == 0x00201421U && vm->enter_count < 5U) {
            vm->enter_vas[vm->enter_count++] = text_va + (uint64_t)off;
        } else if (w == 0x00201400U && vm->exit_count < 5U) {
            vm->exit_vas[vm->exit_count++] = text_va + (uint64_t)off;
        }
    }
    if (vm->enter_count == 0U || vm->exit_count == 0U || vm->enter_count + vm->exit_count > 5U) {
        vphone_t8110_gfx_vm_destroy(vm);
        set_err(err_buf, err_cap, "unexpected GENTER/GEXIT site count in armfw_g14p.im4p");
        return NULL;
    }

    /* Icestorm / ASC defaults */
    vm->ehid3 = 0x2030001fe0ULL;
    vm->ehid4 = 0x100000000800ULL;
    vm->ehid10 = 0x3000528002788ULL;
    vm->hid8 = 0x381c109438000135ULL;
    vm->ehid20 = 0x618100ULL;
    vm->aon_ctl = 1U;
    vm->pre_llc_flush = 0x100U;
    vm->iop_fifo_mask = 0x1111U;
    vm->ap_cpu_ctrl = 0x10U;
    vm->ap_akf_8000 = 0x1U;
    fifo_reset(&vm->iop_in, true);
    fifo_reset(&vm->iop_out, true);

    if (hv_vm_create(NULL) != HV_SUCCESS) {
        vphone_t8110_gfx_vm_destroy(vm);
        set_err(err_buf, err_cap, "hv_vm_create failed inside --gfx-worker");
        return NULL;
    }
    vm->hv_created = true;

    /* Map AP shared DRAM zero-copy RW at its exact real physical address [dram_base, dram_base+dram_size),
     * splitting out armfw_g14p's __TEXT [fw_pa, fw_pa + code_bytes) as strict RX (changedTextPages == 0),
     * plus private dual-view EL1/GL1 shadow page-table pools at 0x9_0040_0000+. */
    const size_t pre_fw_len = (size_t)(fw_pa - dram_base);
    const size_t post_text_off = pre_fw_len + code_bytes;
    const size_t post_text_len = (size_t)dram_size - post_text_off;
    if (hv_vm_map(vm->shared_ram, dram_base, pre_fw_len, HV_MEMORY_READ | HV_MEMORY_WRITE) != HV_SUCCESS ||
        hv_vm_map(vm->shared_ram + pre_fw_len, fw_pa, code_bytes, HV_MEMORY_READ | HV_MEMORY_EXEC) != HV_SUCCESS ||
        hv_vm_map(vm->shared_ram + post_text_off, fw_pa + code_bytes, post_text_len, HV_MEMORY_READ | HV_MEMORY_WRITE) != HV_SUCCESS ||
        hv_vm_map(vm->el1_shadow, GFX_EL1_SHADOW_BASE, GFX_TABLE_BYTES, HV_MEMORY_READ) != HV_SUCCESS ||
        hv_vm_map(vm->gl1_shadow, GFX_GL1_SHADOW_BASE, GFX_TABLE_BYTES, HV_MEMORY_READ) != HV_SUCCESS ||
        hv_vm_map(vm->shared_el1_shadow, GFX_SHARED_EL1_BASE, GFX_SHARED_SHADOW_BYTES, HV_MEMORY_READ) != HV_SUCCESS ||
        hv_vm_map(vm->shared_gl1_shadow, GFX_SHARED_GL1_BASE, GFX_SHARED_SHADOW_BYTES, HV_MEMORY_READ) != HV_SUCCESS) {
        vphone_t8110_gfx_vm_destroy(vm);
        set_err(err_buf, err_cap, "hv_vm_map failed inside --gfx-worker");
        return NULL;
    }

    if (hv_vcpu_create(&vm->vcpu, &vm->vexit, NULL) != HV_SUCCESS) {
        vphone_t8110_gfx_vm_destroy(vm);
        set_err(err_buf, err_cap, "hv_vcpu_create failed inside --gfx-worker");
        return NULL;
    }
    vm->vcpu_created = true;
    (void)hv_vcpu_set_trap_debug_exceptions(vm->vcpu, true);

    uint64_t sctlr = 0ULL;
    (void)hv_vcpu_get_sys_reg(vm->vcpu, HV_SYS_REG_SCTLR_EL1, &sctlr);
    (void)hv_vcpu_set_sys_reg(vm->vcpu, HV_SYS_REG_SCTLR_EL1, sctlr & ~1ULL);
    (void)hv_vcpu_set_sys_reg(vm->vcpu, HV_SYS_REG_CPACR_EL1, 0x300000ULL);
    (void)hv_vcpu_set_reg(vm->vcpu, HV_REG_PC, fw_pa + (uint64_t)vm->entry_offset);
    (void)hv_vcpu_set_reg(vm->vcpu, HV_REG_CPSR, 0x3c5ULL);

    /* Boot unmodified armfw_g14p.im4p up to passive RTKit HELLO & idle WFI! */
    int brc = gfx_vm_run_until_idle(vm, 100000U, true);
    vm->stats.changed_text_pages = gfx_count_changed_text_pages(vm);
    if (brc != 0 || !vm->fw_booted || vm->stats.changed_text_pages != 0U) {
        if (trace) {
            fprintf(stderr, "[GFX-VM] boot failed rc=%d booted=%d changed_text=%u genter=%llu\n",
                    brc, vm->fw_booted ? 1 : 0, vm->stats.changed_text_pages,
                    (unsigned long long)vm->stats.genter_count);
        }
        vphone_t8110_gfx_vm_destroy(vm);
        set_err(err_buf, err_cap, "armfw_g14p.im4p live boot failed");
        return NULL;
    }

    vm->metal = vphone_t8110_gfx_metal_create();
    vm->stats.metal_active = (vm->metal != NULL) ? 1U : 0U;

    if (trace) {
        fprintf(stderr, "[GFX-VM] READY: unmodified armfw_g14p(%s) booted (changedTextPages=0, genter=%llu, iop_out=%u, uat=0x%llx, metal=%u)\n",
                member, (unsigned long long)vm->stats.genter_count, vm->iop_out.count,
                (unsigned long long)uat_carveout_base, vm->stats.metal_active);
    }
    return vm;
}

void vphone_t8110_gfx_vm_destroy(vphone_t8110_gfx_vm_t *vm) {
    if (!vm) return;
    if (vm->metal) {
        vphone_t8110_gfx_metal_destroy(vm->metal);
        vm->metal = NULL;
    }
    free(vm->fb_bounce);
    vm->fb_bounce = NULL;
    vm->fb_bounce_cap = 0U;
    if (vm->vcpu_created) {
        (void)hv_vcpu_destroy(vm->vcpu);
        vm->vcpu_created = false;
    }
    if (vm->hv_created) {
        (void)hv_vm_destroy();
        vm->hv_created = false;
    }
    if (vm->el1_shadow && vm->el1_shadow != MAP_FAILED) munmap(vm->el1_shadow, GFX_TABLE_BYTES);
    if (vm->gl1_shadow && vm->gl1_shadow != MAP_FAILED) munmap(vm->gl1_shadow, GFX_TABLE_BYTES);
    if (vm->shared_el1_shadow && vm->shared_el1_shadow != MAP_FAILED) munmap(vm->shared_el1_shadow, GFX_SHARED_SHADOW_BYTES);
    if (vm->shared_gl1_shadow && vm->shared_gl1_shadow != MAP_FAILED) munmap(vm->shared_gl1_shadow, GFX_SHARED_SHADOW_BYTES);
    free(vm->text_orig);
    free(vm->sgx_core_words);
    free(vm->sgx_fender_words);
    free(vm);
}

/* ==================== AP-Side AppleASCWrapV4 Pass-Through Bridge ==================== */

uint32_t vphone_t8110_gfx_vm_irq_levels(const vphone_t8110_gfx_vm_t *vm) {
    if (!vm || (vm->ap_cpu_ctrl & 0x10U) == 0U) return 0U;
    uint32_t mask = 0U;
    if (vm->iop_in.enabled && vm->iop_in.count != 0U) mask |= (1U << 0);
    if (vm->iop_in.enabled && vm->iop_in.count == 0U) mask |= (1U << 1);
    if (vm->iop_out.enabled && vm->iop_out.count != 0U) mask |= (1U << 2);
    if (vm->iop_out.enabled && vm->iop_out.count == 0U) mask |= (1U << 3);
    return mask;
}

bool vphone_t8110_gfx_vm_is_ready(const vphone_t8110_gfx_vm_t *vm) {
    return vm != NULL && vm->fw_booted;
}

void vphone_t8110_gfx_vm_get_stats(const vphone_t8110_gfx_vm_t *vm,
                                   vphone_t8110_gfx_stats_t *out_stats) {
    if (!out_stats) return;
    memset(out_stats, 0, sizeof(*out_stats));
    if (!vm) return;
    *out_stats = vm->stats;
    out_stats->changed_text_pages = gfx_count_changed_text_pages(vm);
}

int vphone_t8110_gfx_vm_ap_mmio(
    vphone_t8110_gfx_vm_t *vm,
    vphone_t8110_mmio_t *m,
    uint32_t *out_irq_levels)
{
    if (!vm || !m) return -EINVAL;
    const uint64_t off = m->offset;
    const uint32_t width = m->width;
    const bool is_write = (m->write != 0U);
    if ((width != 4U && width != 8U) || (off & ((uint64_t)width - 1ULL)) != 0ULL) return -EINVAL;

    if (m->window_index == 1U) {
        if (off == 0ULL) {
            if (is_write) vm->ap_cpad_reg = (width == 4U) ? (m->value & 0xffffffffULL) : m->value;
            else m->value = (width == 4U) ? (vm->ap_cpad_reg & 0xffffffffULL) : vm->ap_cpad_reg;
        } else if (!is_write) {
            m->value = 0ULL;
        }
        if (out_irq_levels) *out_irq_levels = vphone_t8110_gfx_vm_irq_levels(vm);
        return 0;
    }

    if (off == 0x44ULL && width == 4U) {
        if (is_write) {
            vm->ap_cpu_ctrl = (uint32_t)m->value;
            if ((vm->ap_cpu_ctrl & 0x10U) != 0U) {
                (void)gfx_sync_shared_uat_tables(vm, false);
                (void)gfx_vm_run_until_idle(vm, 50000U, false);
            }
        } else {
            m->value = vm->ap_cpu_ctrl;
        }
    } else if (off == 0x48ULL && width == 4U) {
        if (!is_write) m->value = (vm->ap_cpu_ctrl & 0x10U) ? 1ULL : 2ULL;
    } else if (off == 0x1004ULL && width == 4U) {
        if (is_write) vm->ap_wrap_1004 = (uint32_t)m->value; else m->value = vm->ap_wrap_1004;
    } else if (off == 0x1014ULL && width == 4U) {
        if (is_write) vm->ap_wrap_1014 = (uint32_t)m->value; else m->value = vm->ap_wrap_1014;
    } else if (off == 0x8000ULL && width == 4U) {
        if (is_write) vm->ap_akf_8000 = (uint32_t)m->value;
        else m->value = vm->ap_akf_8000 | ((vm->ap_cpu_ctrl & 0x10U) ? 1U : 0U);
    } else if (off == 0x8110ULL && width == 4U) {
        if (is_write) fifo_config(&vm->iop_in, (uint32_t)m->value);
        else m->value = fifo_status(&vm->iop_in);
    } else if (off == 0x8114ULL && width == 4U) {
        if (is_write) fifo_config(&vm->iop_out, (uint32_t)m->value);
        else m->value = fifo_status(&vm->iop_out);
    } else if (off == 0x8800ULL && width == 8U && is_write) {
        vm->iop_in.staged_payload = m->value;
        vm->iop_in.has_payload = true;
    } else if (off == 0x8808ULL && width == 8U && is_write) {
        uint8_t ep = (uint8_t)(m->value & 0xffULL);
        uint64_t payload = vm->iop_in.has_payload ? vm->iop_in.staged_payload : 0ULL;
        vm->iop_in.has_payload = false;
        (void)fifo_push(&vm->iop_in, ep, payload);
        vm->stats.rtkit_a2i_msgs++;
        if (ep == 0x20U && ((payload >> 48) == 0x0081ULL)) {
            vm->stats.init_data_seen = 1U;
        }
        if (vm->trace) {
            fprintf(stderr, "[GFX-AP] -> FW ep=0x%02x data=0x%016llx\n", ep, (unsigned long long)payload);
        }
        /* Always sync live XNU Gx2S tables before letting armfw_g14p process the message. */
        (void)gfx_sync_shared_uat_tables(vm, false);
        int rrc = gfx_vm_run_until_idle(vm, 200000U, false);
        if (vm->trace && rrc != 0) {
            uint64_t dbg_pc = 0ULL;
            (void)hv_vcpu_get_reg(vm->vcpu, HV_REG_PC, &dbg_pc);
            fprintf(stderr, "[GFX-VM] after ep=0x%02x rc=%d pc=0x%llx iop_in=%u iop_out=%u\n",
                    ep, rrc, (unsigned long long)dbg_pc, vm->iop_in.count, vm->iop_out.count);
        }
    } else if (off == 0x8830ULL && width == 8U && !is_write) {
        if (vm->iop_out.enabled && vm->iop_out.count > 0U) {
            vm->iop_out.reading = true;
            m->value = vm->iop_out.entries[vm->iop_out.head].data;
        } else {
            m->value = 0ULL;
        }
    } else if (off == 0x8838ULL && width == 8U && !is_write) {
        gfx_msg_t msg = {0};
        uint32_t pre = fifo_status(&vm->iop_out);
        if (vm->iop_out.reading && fifo_pop(&vm->iop_out, &msg)) {
            vm->iop_out.reading = false;
            m->value = ((uint64_t)pre << 32) | (uint64_t)msg.ep;
        } else {
            vm->iop_out.reading = false;
            m->value = ((uint64_t)pre << 32);
        }
    } else if (off >= 0x8150ULL && off < 0x8150ULL + sizeof(vm->ap_aux_regs) && width == 4U) {
        uint32_t idx = (uint32_t)((off - 0x8150ULL) / 4ULL);
        if (is_write) vm->ap_aux_regs[idx] = (uint32_t)m->value; else m->value = vm->ap_aux_regs[idx];
    } else if (!is_write) {
        m->value = 0ULL;
    }

    vm->ap_irq_levels = vphone_t8110_gfx_vm_irq_levels(vm);
    if (out_irq_levels) *out_irq_levels = vm->ap_irq_levels;
    return 0;
}

int vphone_t8110_gfx_vm_poll(
    vphone_t8110_gfx_vm_t *vm,
    uint32_t *out_irq_levels)
{
    if (!vm) return -EINVAL;
    (void)gfx_sync_shared_uat_tables(vm, false);
    int rrc = gfx_vm_run_until_idle(vm, 50000U, false);
    if (rrc != 0 && vm->trace) {
        fprintf(stderr, "[GFX-VM] poll run rc=%d\n", rrc);
    }
    vm->ap_irq_levels = vphone_t8110_gfx_vm_irq_levels(vm);
    if (out_irq_levels) *out_irq_levels = vm->ap_irq_levels;
    return 0;
}
