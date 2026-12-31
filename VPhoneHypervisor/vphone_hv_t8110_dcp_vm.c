#define _DARWIN_C_SOURCE
#include "vphone_hv_t8110_dcp_vm.h"
#include "vphone_hv.h"
#include "vphone_hv_mmio_access.h"

#include <Hypervisor/Hypervisor.h>
#include <errno.h>
#include <limits.h>
#include <mach-o/loader.h>
#include <mach/mach_time.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>

/* ============================================================================
 * Pure-C11 Live Unmodified iphone14d1ydcp.im4p Hypervisor VM
 * ============================================================================ */

#define DCP_ISOLATED_BASE   0x800000000ULL
#define DCP_PAGE_SIZE       0x4000ULL
#define DCP_PAGE_MASK       (~(DCP_PAGE_SIZE - 1ULL))
#define DCP_FIFO_CAP        32U
#define DCP_DMA_POOL_PAGES  256U /* 4 MiB shadow pool for DART-DCP non-pixel RPC buffers */
#define DCP_SYSLOG_BYTES    (3U * 4096U)
#define DCP_AFK_BUF_SIZE    (32U * 1024U)
#define DCP_DISP_WIN_SIZE   0x1e0000U

/* D16AP MMIO apertures accessed by unmodified iphone14d1ydcp.im4p */
#define DCP_DISP0_W0_BASE   0x230000000ULL
#define DCP_DISP0_W1_BASE   0x230800000ULL
#define DCP_DSI_BASE        0x231000000ULL
#define DCP_ADS_ADDR        0x23133c000ULL
#define DCP_DISP0_W4_BASE   0x231344000ULL
#define DCP_DISP0_W5_BASE   0x231800000ULL
#define DCP_DISP0_W5_SIZE   0x000800000ULL
#define DCP_ASC0_BASE       0x231c00000ULL
#define DCP_ASC0_SIZE       0x00006c000ULL
#define DCP_PMGR_PERF_BASE  0x23b060000ULL
#define DCP_PTD_PORT_ADDR   0x23b3d0568ULL
#define DCP_PMGR_BANK_BASE  0x23b710000ULL
#define DCP_PMGR_CTL_BASE   0x23b724000ULL
#define DCP_SMC0_BASE       0x23e400000ULL
#define DCP_SMC0_SIZE       0x000040000ULL

typedef struct {
    uint8_t  ep;
    uint64_t data;
} dcp_msg_t;

typedef struct {
    dcp_msg_t entries[DCP_FIFO_CAP];
    uint32_t  head, tail, count;
    bool      enabled;
    bool      overflow;
    bool      reading;
    bool      has_payload;
    uint64_t  staged_payload;
} dcp_fifo_t;

typedef struct {
    uint64_t dva;
    uint64_t guest_pa;
    uint8_t *host_page;
    uint8_t  baseline[DCP_PAGE_SIZE];
    bool     active;
} dcp_dma_page_t;

/* Exclusive monitor for single-vCPU 64-bit LDXR/STXR pairs across trapped CNTPCT_EL0 reads. */
typedef struct {
    bool     armed;
    bool     stepping;
    bool     observed_valid;
    uint64_t load_pc;
    uint64_t store_pc;
    uint32_t reg_base;
    uint32_t reg_dst;
    uint32_t reg_src;
    uint32_t reg_status;
    uint64_t pending_va;
    uint64_t pending_ipa;
    uint64_t observed_val;
    uint64_t saved_bcr;
    uint64_t saved_bvr;
    uint64_t saved_mdscr;
} dcp_excl_mon_t;

/* AFK iBoot pre-boot state (ep 0x23, opening = 0x0080_0000_0000_0008). */
typedef struct {
    uint32_t phase;
    uint16_t tag;
    uint32_t tx_off, tx_size, tx_blk, tx_cap;
    uint32_t rx_off, rx_size, rx_blk, rx_cap;
    bool     has_tx, has_rx;
    uint32_t svc_channel;
    uint32_t tx_cursor;
    uint32_t rx_cursor;
    uint16_t seq;
    uint32_t timing_words[6];
    uint32_t color_words[6];
    bool     panel_on;
    bool     mode_set;
} dcp_afk_iboot_t;

struct vphone_t8110_dcp_vm {
    bool            trace;
    bool            hv_created;
    bool            vcpu_created;
    hv_vcpu_t       vcpu;
    hv_vcpu_exit_t *vexit;

    const uint8_t  *shared_ram_ro;
    uint64_t        dram_base;
    uint64_t        dram_size;

    /* Private DCP firmware + heap + iBoot service memory mapped at 0x8_0000_0000. */
    uint8_t        *storage;
    size_t          storage_size;
    size_t          prefix;
    size_t          code_bytes;
    size_t          exec_bytes;
    size_t          image_mem_len;
    size_t          entry_offset;
    uint64_t        heap_base;
    size_t          heap_size;
    uint64_t        report_base;
    uint64_t        syslog_base;
    uint64_t        smc_base;
    uint64_t        afk_base;
    uint8_t        *text_orig; /* Immutable copy for changedTextPages == 0 check */

    /* Dynamic DART-DCP shadow page pool (maps AP DART-DCP DVAs RW inside DCP VM while AP DRAM stays RO). */
    uint8_t        *dma_arena;
    dcp_dma_page_t  dma_pages[DCP_DMA_POOL_PAGES];
    vphone_t8110_dart_sync_t dart;
    bool            dart_valid;

    /* DCP CPU system registers & physical timer */
    uint64_t        ehid3, ehid4, ehid10, hid8, ehid20;
    uint64_t        ctx_ptr;
    uint32_t        aon_ctl;
    uint32_t        pre_llc_flush;
    uint64_t        sprr_regs[8];
    uint64_t        cntp_ctl;
    uint64_t        cntp_cval;
    uint64_t        vtime_offset;
    bool            cntp_cval_valid;
    uint64_t        cntpct_last_lr;
    uint32_t        cntpct_lr_repeats;
    dcp_excl_mon_t  excl;

    /* DCP-side ASC IOP mailbox & IRQ controller (0x231c00000) */
    uint32_t        iop_ctl_40;
    uint32_t        iop_ctl_400;
    uint32_t        iop_ctl_80c;
    uint32_t        iop_masks[6];
    uint32_t        iop_ipi;
    uint32_t        iop_fifo_mask;
    uint32_t        iop_smc_en;
    dcp_fifo_t      iop_in;   /* AP -> IOP (DCP reads +0x4810/+0x4818) */
    dcp_fifo_t      iop_out;  /* IOP -> AP (DCP writes +0x4820/+0x4828) */
    dcp_fifo_t      smc_in;   /* SMC -> DCP (DCP reads +0x4890/+0x4898) */
    dcp_fifo_t      smc_out;  /* DCP -> SMC (DCP writes 0x23e40c800/+0xc808) */
    uint64_t        smc_notify_mask;
    bool            smc_buf_offered;

    /* RTKit internal syslog state (ep 2) */
    uint32_t        syslog_count;
    uint32_t        syslog_msg_sz;
    bool            syslog_configured;

    /* iBoot AFK pre-boot state (ep 0x23) */
    dcp_afk_iboot_t afk;
    bool            iboot_done;
    bool            iboot_epmap_done;
    bool            iboot_sys_started;
    bool            iboot_iop_pwr_ack;
    bool            iboot_ap_pwr_ack;
    bool            iboot_afk_started;
    uint64_t        real_epmap[2];
    uint64_t        real_hello;

    /* AP-side AppleASCWrapV4 bridge state (facing 6-core 24A437 XNU RTBuddy(DCP)) */
    uint32_t        ap_cpu_ctrl;
    uint32_t        ap_akf_8000;
    uint32_t        ap_wrap_1004;
    uint32_t        ap_wrap_1014;
    uint32_t        ap_aux_regs[128];
    uint32_t        ap_asc1_regs[64];
    dcp_fifo_t      ap_a2i;
    dcp_fifo_t      ap_i2a;
    uint32_t        ap_rtk_phase;
    bool            ap_hello_sent;
    uint16_t        ap_iop_pwr;
    uint16_t        ap_ap_pwr;
    uint64_t        ap_started_eps;
    bool            ep37_forwarded_start;
    uint32_t        ap_irq_levels;

    /* disp0 / DSI / PMGR hardware state inside DCP VM */
    uint32_t       *disp0_w0;
    uint32_t       *disp0_w1;
    uint32_t        disp0_w4[0x4000 / 4];
    uint32_t        disp0_w5_ctrl;
    uint32_t        dsi_regs[0x200 / 4];
    uint32_t        dsi_80k[0x100 / 4];
    uint32_t        dsi_c0k[0x100 / 4];
    uint32_t        dsi_last_hdr;
    uint32_t        dsi_max_bytes;
    uint32_t        dsi_read_rem;
    bool            dsi_had_read;
    uint32_t        pmgr_bank[0x1000 / 4];
    uint32_t        pmgr_ctl[0x400 / 4];
    uint32_t        pmgr_perf_sel;
    uint32_t        disp_irq_status;
    bool            disp_irq_pending;
    uint32_t        m3_irq_status;
    bool            m3_irq_pending;
    uint32_t        m3_rx_fifo[16];
    uint32_t        m3_rx_head;
    uint32_t        m3_rx_tail;
    uint32_t        m3_rx_count;
    uint32_t        m3_vmbx_seq;
    uint8_t         m3_pending_tsq_tags[16];
    uint32_t        m3_pending_tsq_head;
    uint32_t        m3_pending_tsq_tail;
    uint32_t        m3_pending_tsq_count;
    uint64_t        last_vsync_ns;
    uint32_t        piodma_completed;
    uint32_t        piodma_irq_status;

    /* Hardware plane scanout capture (populated by unmodified iphone14d1ydcp.im4p!) */
    uint32_t        plane_first_lo;
    uint64_t        plane_first_iova;
    uint32_t        plane_second_lo;
    uint64_t        plane_second_iova;
    uint32_t        plane_stride;
    uint32_t        plane_width;
    uint32_t        plane_height;
    uint32_t        next_frame_index;
    uint32_t        next_swap_id;
    bool            has_pending_scanout;
    vphone_t8110_scanout_t pending_scanout;
};

static void set_err(char *buf, size_t cap, const char *msg) {
    if (buf && cap > 0) snprintf(buf, cap, "%s", msg ? msg : "unknown error");
}

static inline uint32_t rd32_le(const uint8_t *p) {
    uint32_t v; memcpy(&v, p, 4); return v;
}
static inline uint64_t rd64_le(const uint8_t *p) {
    uint64_t v; memcpy(&v, p, 8); return v;
}
static inline void wr32_le(uint8_t *p, uint32_t v) { memcpy(p, &v, 4); }
static inline void wr64_le(uint8_t *p, uint64_t v) { memcpy(p, &v, 8); }

/* ==================== FIFO Helpers ==================== */

static void fifo_reset(dcp_fifo_t *f, bool enabled) {
    memset(f, 0, sizeof(*f));
    f->enabled = enabled;
}

static bool fifo_push(dcp_fifo_t *f, uint8_t ep, uint64_t data) {
    if (!f->enabled) return false;
    if (f->count >= DCP_FIFO_CAP) { f->overflow = true; return false; }
    f->entries[f->tail].ep = ep;
    f->entries[f->tail].data = data;
    f->tail = (f->tail + 1U) % DCP_FIFO_CAP;
    f->count++;
    return true;
}

static bool fifo_pop(dcp_fifo_t *f, dcp_msg_t *out) {
    if (!f->enabled || f->count == 0U) return false;
    if (out) *out = f->entries[f->head];
    f->head = (f->head + 1U) % DCP_FIFO_CAP;
    f->count--;
    return true;
}

static uint32_t fifo_status(const dcp_fifo_t *f) {
    uint32_t v = f->enabled ? 1U : 0U;
    v |= ((f->tail & 0xfU) << 8) | ((f->head & 0xfU) << 12);
    if (f->count >= 16U) v |= (1U << 16);
    if (f->count == 0U)  v |= (1U << 17);
    if (f->overflow)     v |= (1U << 18);
    uint32_t c = f->count < 15U ? f->count : 15U;
    v |= (c << 20);
    return v;
}

static void fifo_config(dcp_fifo_t *f, uint32_t val) {
    f->enabled = (val & 1U) != 0U;
    if ((val & (1U << 18)) != 0U) f->overflow = false;
}

/* ==================== Synced AP DART-DCP / DART-DISP0 Walkers ==================== */

static bool read_ap_ro_u64(const vphone_t8110_dcp_vm_t *vm, uint64_t pa, uint64_t *out_val) {
    if (!vm->shared_ram_ro || pa < vm->dram_base || (pa & 7ULL) != 0ULL) return false;
    uint64_t off = pa - vm->dram_base;
    if (off + 8ULL > vm->dram_size) return false;
    memcpy(out_val, vm->shared_ram_ro + off, 8);
    return true;
}

static bool dart_walk_stream(const vphone_t8110_dcp_vm_t *vm,
                             const uint32_t tcr[16], const uint32_t ttbr[16],
                             uint32_t enabled_mask, uint32_t sid,
                             uint64_t iova, uint64_t *out_pa) {
    if (sid >= 16U) return false;
    if ((enabled_mask & (1U << sid)) == 0U) {
        /* Some drivers leave enabled_mask untouched and only set TCR[sid]. */
        if ((tcr[sid] & 1U) == 0U) return false;
    }
    if ((tcr[sid] & 0x100U) != 0U && (tcr[sid] & 1U) == 0U) {
        /* BYPASS_DART */
        *out_pa = iova;
        return true;
    }
    if ((ttbr[sid] & 1U) == 0U) return false;
    const uint64_t root = ((uint64_t)(ttbr[sid] & 0x3ffffffcU)) << 12;
    const uint64_t ptr_mask = 0x003ffffffc00ULL;
    uint64_t l1 = 0ULL, l2 = 0ULL;
    uint64_t l1_idx = (iova >> 25) & 2047ULL;
    if (!read_ap_ro_u64(vm, root + l1_idx * 8ULL, &l1) || (l1 & 1ULL) == 0ULL) return false;
    uint64_t l2_table = (l1 & ptr_mask) << 4;
    uint64_t l2_idx = (iova >> 14) & 2047ULL;
    if (!read_ap_ro_u64(vm, l2_table + l2_idx * 8ULL, &l2) || (l2 & 1ULL) == 0ULL) return false;
    uint64_t page_pa = (l2 & ptr_mask) << 4;
    *out_pa = page_pa | (iova & (DCP_PAGE_SIZE - 1ULL));
    return true;
}

static bool dart_dcp_translate(const vphone_t8110_dcp_vm_t *vm, uint64_t dva, uint64_t *out_pa) {
    if (!vm->dart_valid) return false;
    /* mapper-dcp uses stream 5 (remap 6/7). Try stream 5 first, then any active stream. */
    if (dart_walk_stream(vm, vm->dart.dcp_tcr, vm->dart.dcp_ttbr, vm->dart.dcp_enabled_mask, 5U, dva, out_pa)) {
        return true;
    }
    for (uint32_t s = 0U; s < 16U; s++) {
        if (s == 5U || s == 15U) continue;
        if (dart_walk_stream(vm, vm->dart.dcp_tcr, vm->dart.dcp_ttbr, vm->dart.dcp_enabled_mask, s, dva, out_pa)) {
            return true;
        }
    }
    return false;
}

static bool dart_disp0_translate_prefer(const vphone_t8110_dcp_vm_t *vm, uint32_t prefer_sid,
                                        uint64_t iova, uint64_t *out_pa, uint32_t *out_sid) {
    if (!vm->dart_valid) return false;
    uint32_t other_sid = (prefer_sid == 0U) ? 4U : 0U;
    uint32_t sids[2] = { prefer_sid, other_sid };
    for (int i = 0; i < 2; i++) {
        if (dart_walk_stream(vm, vm->dart.disp0_0_tcr, vm->dart.disp0_0_ttbr, vm->dart.disp0_0_enabled_mask, sids[i], iova, out_pa)) {
            if (out_sid) *out_sid = sids[i];
            return true;
        }
        if (dart_walk_stream(vm, vm->dart.disp0_1_tcr, vm->dart.disp0_1_ttbr, vm->dart.disp0_1_enabled_mask, sids[i], iova, out_pa)) {
            if (out_sid) *out_sid = sids[i] | 0x10U;
            return true;
        }
    }
    for (uint32_t s = 0U; s < 16U; s++) {
        if (s == 0U || s == 4U || s == 15U) continue;
        if (dart_walk_stream(vm, vm->dart.disp0_0_tcr, vm->dart.disp0_0_ttbr, vm->dart.disp0_0_enabled_mask, s, iova, out_pa)) {
            if (out_sid) *out_sid = s;
            return true;
        }
        if (dart_walk_stream(vm, vm->dart.disp0_1_tcr, vm->dart.disp0_1_ttbr, vm->dart.disp0_1_enabled_mask, s, iova, out_pa)) {
            if (out_sid) *out_sid = s | 0x10U;
            return true;
        }
    }
    return false;
}

static bool dcp_read_ap_or_shadow_u32(const vphone_t8110_dcp_vm_t *vm, uint64_t pa, uint32_t *out_val) {
    if ((pa & 3ULL) != 0ULL) return false;
    uint64_t page_pa = pa & DCP_PAGE_MASK;
    uint64_t page_off = pa & (DCP_PAGE_SIZE - 1ULL);
    for (uint32_t i = 0U; i < DCP_DMA_POOL_PAGES; i++) {
        const dcp_dma_page_t *p = &vm->dma_pages[i];
        if (p->active && p->guest_pa == page_pa) {
            *out_val = rd32_le(p->host_page + page_off);
            return true;
        }
    }
    if (!vm->shared_ram_ro || pa < vm->dram_base) return false;
    uint64_t off = pa - vm->dram_base;
    if (off + 4ULL > vm->dram_size) return false;
    *out_val = rd32_le(vm->shared_ram_ro + off);
    return true;
}

static bool dcp_read_disp0_u32(const vphone_t8110_dcp_vm_t *vm, uint32_t prefer_sid,
                               uint64_t iova, uint32_t *out_val) {
    uint64_t pa = 0ULL;
    if (!dart_disp0_translate_prefer(vm, prefer_sid, iova, &pa, NULL)) return false;
    return dcp_read_ap_or_shadow_u32(vm, pa, out_val);
}

/* ==================== DART-DCP Shadow Page Pool & Diff Engine ==================== */

static bool dcp_map_dart_page(vphone_t8110_dcp_vm_t *vm, uint64_t dva_raw) {
    const uint64_t dva = dva_raw & DCP_PAGE_MASK;
    if (dva < DCP_ISOLATED_BASE + 0x02000000ULL) return false;
    uint64_t guest_pa = 0ULL;
    if (!dart_dcp_translate(vm, dva, &guest_pa)) return false;
    guest_pa &= DCP_PAGE_MASK;
    if (guest_pa < vm->dram_base || (guest_pa - vm->dram_base) + DCP_PAGE_SIZE > vm->dram_size) return false;

    for (uint32_t i = 0U; i < DCP_DMA_POOL_PAGES; i++) {
        if (vm->dma_pages[i].active && vm->dma_pages[i].dva == dva) {
            /* Already mapped; refresh if PA changed. */
            if (vm->dma_pages[i].guest_pa != guest_pa) {
                vm->dma_pages[i].guest_pa = guest_pa;
                memcpy(vm->dma_pages[i].host_page, vm->shared_ram_ro + (guest_pa - vm->dram_base), DCP_PAGE_SIZE);
                memcpy(vm->dma_pages[i].baseline, vm->dma_pages[i].host_page, DCP_PAGE_SIZE);
            }
            return true;
        }
    }
    for (uint32_t i = 0U; i < DCP_DMA_POOL_PAGES; i++) {
        if (!vm->dma_pages[i].active) {
            uint8_t *hp = vm->dma_arena + (size_t)i * DCP_PAGE_SIZE;
            memcpy(hp, vm->shared_ram_ro + (guest_pa - vm->dram_base), DCP_PAGE_SIZE);
            memcpy(vm->dma_pages[i].baseline, hp, DCP_PAGE_SIZE);
            if (hv_vm_map(hp, dva, DCP_PAGE_SIZE, HV_MEMORY_READ | HV_MEMORY_WRITE) != HV_SUCCESS) {
                return false;
            }
            vm->dma_pages[i].dva = dva;
            vm->dma_pages[i].guest_pa = guest_pa;
            vm->dma_pages[i].host_page = hp;
            vm->dma_pages[i].active = true;
            if (vm->trace) {
                fprintf(stderr, "[DCP-VM] mapped DART-DCP page dva=0x%llx -> pa=0x%llx (slot %u)\n",
                        (unsigned long long)dva, (unsigned long long)guest_pa, i);
            }
            return true;
        }
    }
    return false;
}

static void dcp_refresh_dart_pages_from_ap(vphone_t8110_dcp_vm_t *vm) {
    for (uint32_t i = 0U; i < DCP_DMA_POOL_PAGES; i++) {
        dcp_dma_page_t *p = &vm->dma_pages[i];
        if (!p->active) continue;
        uint64_t new_pa = 0ULL;
        if (!dart_dcp_translate(vm, p->dva, &new_pa)) {
            (void)hv_vm_unmap(p->dva, DCP_PAGE_SIZE);
            p->active = false;
            continue;
        }
        new_pa &= DCP_PAGE_MASK;
        if (new_pa < vm->dram_base || (new_pa - vm->dram_base) + DCP_PAGE_SIZE > vm->dram_size) {
            (void)hv_vm_unmap(p->dva, DCP_PAGE_SIZE);
            p->active = false;
            continue;
        }
        p->guest_pa = new_pa;
        const uint8_t *ap_bytes = vm->shared_ram_ro + (new_pa - vm->dram_base);
        if (memcmp(p->baseline, ap_bytes, DCP_PAGE_SIZE) != 0) {
            memcpy(p->host_page, ap_bytes, DCP_PAGE_SIZE);
            memcpy(p->baseline, ap_bytes, DCP_PAGE_SIZE);
        }
    }
}

static void dcp_collect_dart_write_deltas(vphone_t8110_dcp_vm_t *vm,
                                          uint8_t *out_buf, uint32_t out_cap, uint32_t *inout_len) {
    if (!out_buf || !inout_len) return;
    for (uint32_t i = 0U; i < DCP_DMA_POOL_PAGES; i++) {
        dcp_dma_page_t *p = &vm->dma_pages[i];
        if (!p->active) continue;
        if (memcmp(p->host_page, p->baseline, DCP_PAGE_SIZE) == 0) continue;

        /* Scan changed byte spans in 16 KiB shadow page (coalescing gaps <= 16 bytes). */
        uint32_t pos = 0U;
        while (pos < DCP_PAGE_SIZE) {
            while (pos < DCP_PAGE_SIZE && p->host_page[pos] == p->baseline[pos]) pos++;
            if (pos >= DCP_PAGE_SIZE) break;
            uint32_t start = pos;
            uint32_t end = pos + 1U;
            while (end < DCP_PAGE_SIZE) {
                if (p->host_page[end] != p->baseline[end]) {
                    end++;
                } else {
                    uint32_t gap = 0U;
                    while (end + gap < DCP_PAGE_SIZE && gap < 16U &&
                           p->host_page[end + gap] == p->baseline[end + gap]) {
                        gap++;
                    }
                    if (end + gap < DCP_PAGE_SIZE && gap < 16U) {
                        end += gap;
                    } else {
                        break;
                    }
                }
            }
            uint32_t span = end - start;
            uint32_t rec_sz = (uint32_t)sizeof(vphone_t8110_dma_write_hdr_t) + span;
            if (*inout_len + rec_sz <= out_cap) {
                vphone_t8110_dma_write_hdr_t h = {
                    .guest_pa = p->guest_pa + start,
                    .length = span,
                    .reserved = 0U,
                };
                memcpy(out_buf + *inout_len, &h, sizeof(h));
                memcpy(out_buf + *inout_len + sizeof(h), p->host_page + start, span);
                *inout_len += rec_sz;
                memcpy(p->baseline + start, p->host_page + start, span);
            }
            pos = end;
        }
    }
}

/* ==================== DCP Stage-1 TTBR0 Walk & Exclusive Monitor ==================== */

static bool dcp_walk_va(vphone_t8110_dcp_vm_t *vm, uint64_t va, uint64_t *out_ipa) {
    uint64_t ttbr0 = 0ULL;
    if (hv_vcpu_get_sys_reg(vm->vcpu, HV_SYS_REG_TTBR0_EL1, &ttbr0) != HV_SUCCESS) return false;
    if (va >= (1ULL << 25)) return false;
    const uint64_t phys = DCP_ISOLATED_BASE + vm->prefix;
    const uint64_t mask = 0x0000fffffffff000ULL;
    uint64_t l2_addr = ttbr0 + (va >> 21) * 8ULL;
    if (l2_addr < phys || l2_addr + 8ULL > phys + vm->image_mem_len) return false;
    uint64_t l2e = rd64_le(vm->storage + (l2_addr - DCP_ISOLATED_BASE));
    if ((l2e & 3ULL) != 3ULL) return false;
    uint64_t l3_base = l2e & mask;
    uint64_t l3_addr = l3_base + ((va >> 12) & 511ULL) * 8ULL;
    if (l3_addr < phys || l3_addr + 8ULL > phys + vm->image_mem_len) return false;
    uint64_t l3e = rd64_le(vm->storage + (l3_addr - DCP_ISOLATED_BASE));
    if ((l3e & 3ULL) != 3ULL) return false;
    *out_ipa = (l3e & mask) | (va & 0xfffULL);
    return true;
}

static bool dcp_excl_try_arm(vphone_t8110_dcp_vm_t *vm, uint64_t lr) {
    if (vm->excl.armed || lr < 64ULL || (lr & 3ULL) != 0ULL || lr + 132ULL >= vm->code_bytes) return false;
    const uint8_t *code = vm->storage + vm->prefix;
    bool found = false;
    uint64_t f_load = 0, f_store = 0;
    uint32_t f_base = 0, f_dst = 0, f_src = 0, f_st = 0;

    for (uint64_t ld = lr - 64ULL; ld < lr - 4ULL; ld += 4ULL) {
        uint32_t w1 = rd32_le(code + ld);
        if ((w1 & 0xfffffc00U) != 0xc85f7c00U) continue;
        uint32_t base = (w1 >> 5) & 31U;
        uint32_t dst  = w1 & 31U;
        if (base == dst || base == 31U || dst == 31U) continue;
        for (uint64_t st = lr; st <= lr + 124ULL; st += 4ULL) {
            uint32_t w2 = rd32_le(code + st);
            if ((w2 & 0xffe0fc00U) != 0xc8007c00U) continue;
            if (((w2 >> 5) & 31U) != base) continue;
            uint32_t src = w2 & 31U;
            uint32_t status = (w2 >> 16) & 31U;
            if (src == 31U || status == 31U || status == base || status == src) continue;
            uint32_t br = rd32_le(code + st + 4ULL);
            int32_t disp = ((int32_t)(br << 8) >> 13) * 4;
            int64_t target = (int64_t)(st + 4ULL) + (int64_t)disp;
            if ((br >> 24) != 0x35U || (br & 31U) != status) continue;
            if (target != (int64_t)ld && target != (int64_t)(ld - 4ULL)) continue;
            if (found) return false;
            found = true;
            f_load = ld; f_store = st; f_base = base; f_dst = dst; f_src = src; f_st = status;
        }
    }
    if (!found) return false;

    (void)hv_vcpu_get_sys_reg(vm->vcpu, HV_SYS_REG_DBGBCR0_EL1, &vm->excl.saved_bcr);
    (void)hv_vcpu_get_sys_reg(vm->vcpu, HV_SYS_REG_DBGBVR0_EL1, &vm->excl.saved_bvr);
    (void)hv_vcpu_get_sys_reg(vm->vcpu, HV_SYS_REG_MDSCR_EL1, &vm->excl.saved_mdscr);
    if (hv_vcpu_set_trap_debug_exceptions(vm->vcpu, true) != HV_SUCCESS) return false;
    (void)hv_vcpu_set_sys_reg(vm->vcpu, HV_SYS_REG_DBGBVR0_EL1, f_load);
    (void)hv_vcpu_set_sys_reg(vm->vcpu, HV_SYS_REG_MDSCR_EL1, vm->excl.saved_mdscr | 0xa000ULL);
    (void)hv_vcpu_set_sys_reg(vm->vcpu, HV_SYS_REG_DBGBCR0_EL1, 0x1e3ULL);
    vm->excl.armed = true;
    vm->excl.stepping = false;
    vm->excl.observed_valid = false;
    vm->excl.load_pc = f_load;
    vm->excl.store_pc = f_store;
    vm->excl.reg_base = f_base;
    vm->excl.reg_dst = f_dst;
    vm->excl.reg_src = f_src;
    vm->excl.reg_status = f_st;
    return true;
}

static void dcp_excl_release(vphone_t8110_dcp_vm_t *vm) {
    if (vm->excl.observed_valid) {
        (void)hv_vm_protect(vm->excl.pending_ipa & DCP_PAGE_MASK, DCP_PAGE_SIZE, HV_MEMORY_READ | HV_MEMORY_WRITE);
    }
    vm->excl.stepping = false;
    vm->excl.observed_valid = false;
    uint64_t cpsr = 0ULL;
    (void)hv_vcpu_get_reg(vm->vcpu, HV_REG_CPSR, &cpsr);
    (void)hv_vcpu_set_reg(vm->vcpu, HV_REG_CPSR, cpsr & ~(1ULL << 21));
    (void)hv_vcpu_set_sys_reg(vm->vcpu, HV_SYS_REG_MDSCR_EL1, vm->excl.saved_mdscr | 0xa000ULL);
    (void)hv_vcpu_set_sys_reg(vm->vcpu, HV_SYS_REG_DBGBCR0_EL1, 0x1e3ULL);
}

static void dcp_excl_advance(vphone_t8110_dcp_vm_t *vm, uint64_t pc) {
    if (!vm->excl.stepping) return;
    if (pc == vm->excl.store_pc && vm->excl.observed_valid) {
        uint64_t cur_va = 0ULL, cur_ipa = 0ULL, src_val = 0ULL;
        (void)hv_vcpu_get_reg(vm->vcpu, (hv_reg_t)(HV_REG_X0 + vm->excl.reg_base), &cur_va);
        (void)hv_vcpu_get_reg(vm->vcpu, (hv_reg_t)(HV_REG_X0 + vm->excl.reg_src), &src_val);
        if (cur_va == vm->excl.pending_va && dcp_walk_va(vm, cur_va, &cur_ipa) &&
            cur_ipa == vm->excl.pending_ipa &&
            rd64_le(vm->storage + (cur_ipa - DCP_ISOLATED_BASE)) == vm->excl.observed_val) {
            dcp_excl_release(vm);
            wr64_le(vm->storage + (cur_ipa - DCP_ISOLATED_BASE), src_val);
            (void)hv_vcpu_set_reg(vm->vcpu, (hv_reg_t)(HV_REG_X0 + vm->excl.reg_status), 0ULL);
            (void)hv_vcpu_set_reg(vm->vcpu, HV_REG_PC, pc + 4ULL);
            return;
        }
        dcp_excl_release(vm);
        return;
    }
    if (pc < vm->code_bytes) {
        uint32_t w = rd32_le(vm->storage + vm->prefix + pc);
        if ((w & 0xfffff0ffU) == 0xd503305fU) { /* CLREX */
            dcp_excl_release(vm);
            return;
        }
    }
    uint64_t cpsr = 0ULL;
    (void)hv_vcpu_get_reg(vm->vcpu, HV_REG_CPSR, &cpsr);
    (void)hv_vcpu_set_reg(vm->vcpu, HV_REG_CPSR, cpsr | (1ULL << 21));
}

/* ==================== Hardware MMIO inside Isolated DCP VM ==================== */

static bool dcp_iop_can_recv(const vphone_t8110_dcp_vm_t *vm, uint32_t event) {
    if ((vm->iop_ctl_80c & 1U) == 0U) return false;
    if (event == 0x70000U) return true; /* Timer */
    if (event == 0x40004U) return ((vm->iop_fifo_mask & 0x40000U) == 0U) && (vm->iop_smc_en == 1U);
    if (event == 0x40000U) return ((vm->iop_fifo_mask & 0x10U) == 0U);
    if ((event >> 16) == 1U) {
        uint32_t irq = event & 0xfffU;
        uint32_t idx = irq / 32U, bit = 1U << (irq % 32U);
        if (idx >= 6U) return false;
        return (vm->iop_masks[idx] & bit) == 0U;
    }
    return false;
}

static inline uint64_t dcp_now(const vphone_t8110_dcp_vm_t *vm) {
    return mach_absolute_time() + vm->vtime_offset;
}

static uint32_t dcp_iop_next_event(const vphone_t8110_dcp_vm_t *vm, bool allow_timer) {
    if (vm->smc_in.count > 0U && dcp_iop_can_recv(vm, 0x40004U)) return 0x40004U;
    if (vm->iop_in.count > 0U && dcp_iop_can_recv(vm, 0x40000U)) return 0x40000U;
    if (vm->m3_irq_pending && dcp_iop_can_recv(vm, 0x10015U))    return 0x10015U;
    if (vm->disp_irq_pending && dcp_iop_can_recv(vm, 0x10002U))  return 0x10002U;
    if (allow_timer && (vm->cntp_ctl & 3ULL) == 1ULL && vm->cntp_cval_valid) {
        uint64_t now = dcp_now(vm);
        if ((int64_t)(now - vm->cntp_cval) >= 0 && dcp_iop_can_recv(vm, 0x70000U)) {
            return 0x70000U;
        }
    }
    return 0U;
}

static void dcp_smc_service_requests(vphone_t8110_dcp_vm_t *vm) {
    dcp_msg_t req;
    while (fifo_pop(&vm->smc_out, &req)) {
        if (req.ep == 0x20U && req.data == 0x80017ULL) {
            vm->smc_buf_offered = true;
            (void)fifo_push(&vm->smc_in, 0x20U, vm->smc_base);
        } else if (req.ep == 0x20U) {
            /* Key read/write from DCP (gP13, gP12, etc.): return status 0 (success) cleanly. */
            uint8_t cmd = (uint8_t)(req.data & 0xffU);
            uint8_t tid = (uint8_t)((req.data >> 8) & 0xffU);
            uint64_t reply = (cmd == 0x11U) ? ((uint64_t)tid << 8) : ((uint64_t)tid << 8);
            (void)fifo_push(&vm->smc_in, 0x20U, reply);
        }
    }
}

static void dcp_record_plane_commit(vphone_t8110_dcp_vm_t *vm) {
    if (!vm->iboot_done) return;
    if (vm->trace) {
        fprintf(stderr, "[DCP-VM] plane commit check: iova=0x%llx (%ux%u stride=%u)\n",
                (unsigned long long)vm->plane_first_iova, vm->plane_width, vm->plane_height, vm->plane_stride);
    }
    if (vm->plane_first_iova == 0ULL || vm->plane_width == 0U || vm->plane_height == 0U ||
        vm->plane_stride < vm->plane_width * 4U) {
        return;
    }
    uint64_t first_pa = 0ULL;
    uint32_t sid = 0U;
    /* Framebuffer pixel fetch uses DART-DISP0 stream 0 (PIODMA uses stream 4). */
    if (!dart_disp0_translate_prefer(vm, 0U, vm->plane_first_iova, &first_pa, &sid)) {
        if (vm->trace) {
            fprintf(stderr, "[DCP-VM] plane commit iova=0x%llx (%ux%u stride=%u) DART-DISP0 unmapped\n",
                    (unsigned long long)vm->plane_first_iova, vm->plane_width, vm->plane_height, vm->plane_stride);
        }
        return;
    }
    if (first_pa < vm->dram_base || first_pa >= vm->dram_base + vm->dram_size) return;

    vm->next_swap_id++;
    vphone_t8110_scanout_t sc = {
        .shared_ram_offset = first_pa - vm->dram_base,
        .dcp_layer_iova    = vm->plane_first_iova,
        .plane_first_iova  = vm->plane_first_iova,
        .plane_second_iova = vm->plane_second_iova ? vm->plane_second_iova : vm->plane_first_iova,
        .agx_render_iova   = 0ULL,
        .frame_index       = vm->next_frame_index++,
        .swap_id           = vm->next_swap_id,
        .width             = vm->plane_width,
        .height            = vm->plane_height,
        .stride            = vm->plane_stride,
        .pixel_format      = 0U, /* BGRA8_UNORM */
    };
    vm->pending_scanout = sc;
    vm->has_pending_scanout = true;
    /* Trigger disp0 SWAP_START (bit 3) + SWAP_DONE (bit 10) + VBI (bit 20) IRQs so
     * iphone14d1ydcp.im4p retires the active swap and programs subsequent swaps cleanly. */
    vm->disp_irq_status |= (1U << 3) | (1U << 10) | (1U << 20);
    vm->disp_irq_pending = true;
    vm->last_vsync_ns = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (vm->trace) {
        uint32_t px0 = 0U, px1 = 0U;
        (void)dcp_read_ap_or_shadow_u32(vm, first_pa, &px0);
        (void)dcp_read_ap_or_shadow_u32(vm, first_pa + 4ULL, &px1);
        fprintf(stderr, "[DCP-VM] CAPTURED HARDWARE PLANE SWAP #%u: sid=%u iova=0x%llx pa=0x%llx %ux%u stride=%u px0=0x%08x px1=0x%08x\n",
                sc.swap_id, sid, (unsigned long long)sc.plane_first_iova, (unsigned long long)first_pa,
                sc.width, sc.height, sc.stride, px0, px1);
    }
}

/* Emit an APT M3 VMBX TSQ swap-completion notification (type 1) via the M3 RX FIFO
 * (0x1805c status / 0x18060 pop, IRQ 0x10015 / 0x1804c bit 3) and VMBX shared SRAM
 * (0x12770 header + 0x12b78/0x12bf8 timestamp + 0x12c78 flags|tag). In UPTSQ normal mode,
 * iphone14d1ydcp.im4p retires the active swap and schedules the next queued swap on this event. */
static void dcp_m3_emit_tsq_complete(vphone_t8110_dcp_vm_t *vm, uint32_t tag) {
    uint32_t slot = vm->m3_vmbx_seq & 0x1fU;
    vm->m3_vmbx_seq++;
    uint64_t ts = dcp_now(vm);

    vm->disp0_w0[(0x12770ULL + (uint64_t)slot * 4ULL) / 4ULL] = 1U | (slot << 8);
    vm->disp0_w0[(0x12b78ULL + (uint64_t)slot * 4ULL) / 4ULL] = (uint32_t)(ts >> 32);
    vm->disp0_w0[(0x12bf8ULL + (uint64_t)slot * 4ULL) / 4ULL] = (uint32_t)(ts & 0xffffffffULL);
    /* Bit 7 must stay 0: UnifiedPipeline::swap_done (0x1ee680) completes the PIODMA buffer itself;
     * setting bit 7 triggers an early complete at 0x22156c and double-complete assertion at 0x14ad9c. */
    vm->disp0_w0[(0x12c78ULL + (uint64_t)slot * 4ULL) / 4ULL] = (tag & 0xfU);

    if (vm->m3_rx_count < 16U) {
        vm->m3_rx_fifo[vm->m3_rx_tail] = slot;
        vm->m3_rx_tail = (vm->m3_rx_tail + 1U) & 15U;
        vm->m3_rx_count++;
    }
    vm->m3_irq_status |= (1U << 3);
    vm->m3_irq_pending = true;
}

static uint64_t dcp_piodma_base_reg(const vphone_t8110_dcp_vm_t *vm, uint32_t idx) {
    if (idx >= 8U) return 0ULL;
    uint32_t lo = vm->disp0_w0[(0x40024ULL + (uint64_t)idx * 4ULL) / 4ULL];
    uint32_t hi = vm->disp0_w0[(0x400f0ULL + (uint64_t)idx * 4ULL) / 4ULL];
    return (((uint64_t)(hi & 0x3fU)) << 36) | (((uint64_t)lo) << 4);
}

static void dcp_apply_disp_plane_reg(vphone_t8110_dcp_vm_t *vm, uint64_t off, uint32_t v,
                                     bool *saw_plane_reg, bool *saw_commit_reg) {
    if (off == 0x50060ULL) {
        vm->plane_first_lo = v;
        vm->plane_first_iova = (vm->plane_first_iova & 0xffffffff00000000ULL) | v;
        if (saw_plane_reg) *saw_plane_reg = true;
    } else if (off == 0x50054ULL) {
        vm->plane_first_iova = ((uint64_t)v << 32) | vm->plane_first_lo;
        if (saw_plane_reg) *saw_plane_reg = true;
    } else if (off == 0x51018ULL) {
        vm->plane_second_lo = v;
        vm->plane_second_iova = (vm->plane_second_iova & 0xffffffff00000000ULL) | v;
    } else if (off == 0x5100cULL) {
        vm->plane_second_iova = ((uint64_t)v << 32) | vm->plane_second_lo;
    } else if (off == 0x500b4ULL) {
        vm->plane_stride = v;
        if (saw_plane_reg) *saw_plane_reg = true;
    } else if (off == 0x500ccULL) {
        vm->plane_width = v >> 16;
        vm->plane_height = v & 0xffffU;
        if (saw_plane_reg) *saw_plane_reg = true;
    } else if (off == 0x4602cULL) {
        if (saw_commit_reg) *saw_commit_reg = true;
        dcp_record_plane_commit(vm);
    }
}

static void dcp_piodma_apply_write(vphone_t8110_dcp_vm_t *vm, uint64_t ipa, uint32_t val,
                                   bool *saw_plane_reg, bool *saw_commit_reg) {
    if ((ipa & 3ULL) != 0ULL) return;
    if (ipa < DCP_DISP_WIN_SIZE) {
        /* Relative disp0 aperture offset (when IOMFBPIODMAManager uses relative register addresses). */
        vm->disp0_w0[ipa / 4ULL] = val;
        vm->disp0_w1[ipa / 4ULL] = val;
        dcp_apply_disp_plane_reg(vm, ipa, val, saw_plane_reg, saw_commit_reg);
        return;
    }
    if (ipa >= DCP_DISP0_W0_BASE && ipa + 4ULL <= DCP_DISP0_W0_BASE + DCP_DISP_WIN_SIZE) {
        uint64_t off = ipa - DCP_DISP0_W0_BASE;
        vm->disp0_w0[off / 4ULL] = val;
        dcp_apply_disp_plane_reg(vm, off, val, saw_plane_reg, saw_commit_reg);
    } else if (ipa >= DCP_DISP0_W1_BASE && ipa + 4ULL <= DCP_DISP0_W1_BASE + DCP_DISP_WIN_SIZE) {
        uint64_t off = ipa - DCP_DISP0_W1_BASE;
        vm->disp0_w1[off / 4ULL] = val;
        dcp_apply_disp_plane_reg(vm, off, val, saw_plane_reg, saw_commit_reg);
    }
}

/* Execute an APIODMA / AppleRegisterStream command buffer submitted via TSQ (0x44828) or PIODMA (0x40054). */
static void dcp_piodma_exec(vphone_t8110_dcp_vm_t *vm, uint64_t iova, uint32_t ctrl, bool from_tsq) {
    uint32_t word_count = (ctrl >> 8) & 0x3fffffU;
    if (word_count == 0U || word_count > 65536U) return;

    uint32_t pos = 0U, pkts = 0U, reg_writes = 0U;
    bool saw_plane_reg = false, saw_commit_reg = false;
    while (pos < word_count && pkts < 16384U) {
        uint32_t hdr = 0U;
        /* PIODMA command and RegVal buffers live on DART-DISP0 stream 4. */
        if (!dcp_read_disp0_u32(vm, 4U, iova + (uint64_t)pos * 4ULL, &hdr)) break;
        pos++;
        pkts++;

        if ((hdr & 2U) == 0U) {
            /* Inline PIO register write block (APIODMA packet_version 1..3):
             *   [31:30] base_reg_idx (0..3)
             *   [29:18] count - 1
             *   [17:2]  register offset within 256 KiB window
             *   [0]     auto-increment destination address (+4 per word)
             */
            uint32_t base_idx = (hdr >> 30) & 3U;
            uint32_t count = ((hdr >> 18) & 0xfffU) + 1U;
            uint32_t off = hdr & 0x3fffcU;
            bool inc = (hdr & 1U) != 0U;
            uint64_t dst = dcp_piodma_base_reg(vm, base_idx) + off;
            for (uint32_t j = 0U; j < count && pos < word_count; j++) {
                uint32_t val = 0U;
                if (!dcp_read_disp0_u32(vm, 4U, iova + (uint64_t)pos * 4ULL, &val)) { pos = word_count; break; }
                pos++;
                dcp_piodma_apply_write(vm, dst, val, &saw_plane_reg, &saw_commit_reg);
                reg_writes++;
                if (inc) dst += 4ULL;
            }
        } else if ((hdr & 7U) == 7U) {
            /* Indirect RegVal DMA write (4-word descriptor). */
            if (pos + 3U > word_count) break;
            uint32_t w1 = 0U, w2 = 0U, w3 = 0U;
            if (!dcp_read_disp0_u32(vm, 4U, iova + (uint64_t)pos * 4ULL, &w1) ||
                !dcp_read_disp0_u32(vm, 4U, iova + (uint64_t)(pos + 1U) * 4ULL, &w2) ||
                !dcp_read_disp0_u32(vm, 4U, iova + (uint64_t)(pos + 2U) * 4ULL, &w3)) {
                break;
            }
            pos += 3U;
            uint32_t src_base = (hdr >> 18) & 7U;
            uint32_t dst_base = (hdr >> 21) & 7U;
            uint64_t src_addr = dcp_piodma_base_reg(vm, src_base) |
                                ((uint64_t)(w1 & 0x0fffffffU) << 8) |
                                (uint64_t)((hdr >> 24) & 0xffU);
            uint64_t dst_addr = dcp_piodma_base_reg(vm, dst_base) |
                                ((uint64_t)w2 << 4) |
                                (uint64_t)((w1 >> 28) & 0xfU);
            uint32_t count = w3 / 4U;
            if (count > 16384U) count = 16384U;
            for (uint32_t j = 0U; j < count; j++) {
                uint32_t val = 0U;
                if (!dcp_read_disp0_u32(vm, 4U, src_addr + (uint64_t)j * 4ULL, &val)) break;
                dcp_piodma_apply_write(vm, dst_addr + (uint64_t)j * 4ULL, val, &saw_plane_reg, &saw_commit_reg);
                reg_writes++;
            }
        } else {
            /* Next-pointer / unknown packet header; stop safely. */
            if (vm->trace) {
                fprintf(stderr, "[DCP-VM] PIODMA unknown hdr=0x%08x at word %u/%u\n", hdr, pos - 1U, word_count);
            }
            break;
        }
    }

    vm->piodma_completed = (vm->piodma_completed + 1U) & 0x3fU;
    if (vm->trace) {
        fprintf(stderr, "[DCP-VM] PIODMA exec (%s): iova=0x%llx words=%u pkts=%u writes=%u plane=%d commit=%d iova_p0=0x%llx (%ux%u stride=%u)\n",
                from_tsq ? "TSQ" : "DIRECT", (unsigned long long)iova, word_count, pkts, reg_writes,
                saw_plane_reg ? 1 : 0, saw_commit_reg ? 1 : 0,
                (unsigned long long)vm->plane_first_iova, vm->plane_width, vm->plane_height, vm->plane_stride);
    }
    if (from_tsq && saw_plane_reg && !saw_commit_reg) {
        dcp_record_plane_commit(vm);
    }
}

static bool dcp_vm_mmio_access(vphone_t8110_dcp_vm_t *vm, uint64_t ipa, uint32_t width,
                               bool is_write, uint64_t *inout_val) {
    /* 1. DCP ASC IOP wrapper (0x231c00000 + 0x6c000) */
    if (ipa >= DCP_ASC0_BASE && ipa + width <= DCP_ASC0_BASE + DCP_ASC0_SIZE) {
        uint64_t off = ipa - DCP_ASC0_BASE;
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
            uint32_t ev = dcp_iop_next_event(vm, vm->next_swap_id == 0U);
            if (ev == 0x10002U) {
                vm->disp_irq_pending = false;
                vm->iop_masks[0] |= (1U << 2);
            } else if (ev == 0x10015U) {
                vm->m3_irq_pending = false;
                vm->iop_masks[0] |= (1U << 21);
            }
            *inout_val = ev;
            return true;
        }
        if ((off >= 0xa00ULL && off < 0xa18ULL) || (off >= 0xa80ULL && off < 0xa98ULL)) {
            if (width != 4U || (off & 3ULL) != 0ULL) return false;
            uint32_t idx = (uint32_t)((off & 0x7fULL) / 4ULL);
            if (is_write) {
                if (off < 0xa80ULL) vm->iop_masks[idx] |= (uint32_t)(*inout_val);
                else                vm->iop_masks[idx] &= ~(uint32_t)(*inout_val);
            } else {
                *inout_val = vm->iop_masks[idx];
            }
            return true;
        }
        if (off == 0x1000ULL || off == 0x1004ULL) {
            if (!is_write) *inout_val = 0ULL;
            return true;
        }
        if (off == 0x1010ULL && width == 4U) {
            if (is_write) vm->iop_ipi |= (uint32_t)(*inout_val);
            else *inout_val = vm->iop_ipi;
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
        if (off == 0x4108ULL && width == 4U) {
            if (is_write) vm->iop_fifo_mask &= ~(uint32_t)(*inout_val);
            else *inout_val = vm->iop_fifo_mask;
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
        if (off == 0x4120ULL && width == 4U) {
            if (is_write) vm->iop_smc_en = (uint32_t)(*inout_val) & 1U;
            else *inout_val = fifo_status(&vm->smc_in);
            return true;
        }
        if (off == 0x4128ULL && width == 4U) {
            if (!is_write) *inout_val = fifo_status(&vm->smc_in);
            return true;
        }
        if (off == 0x4810ULL && width == 8U && !is_write) {
            if (vm->iop_in.count > 0U) {
                vm->iop_in.reading = true;
                *inout_val = vm->iop_in.entries[vm->iop_in.head].data;
            } else {
                *inout_val = 0ULL;
            }
            return true;
        }
        if (off == 0x4818ULL && width == 8U && !is_write) {
            dcp_msg_t msg = {0};
            if (vm->iop_in.reading && fifo_pop(&vm->iop_in, &msg)) {
                vm->iop_in.reading = false;
                *inout_val = msg.ep;
            } else {
                vm->iop_in.reading = false;
                *inout_val = 0ULL;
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
            uint64_t data = vm->iop_out.has_payload ? vm->iop_out.staged_payload : 0ULL;
            vm->iop_out.has_payload = false;
            (void)fifo_push(&vm->iop_out, ep, data);
            return true;
        }
        if (off == 0x4890ULL && width == 8U && !is_write) {
            if (vm->smc_in.count > 0U) {
                vm->smc_in.reading = true;
                *inout_val = vm->smc_in.entries[vm->smc_in.head].data;
            } else {
                *inout_val = 0ULL;
            }
            return true;
        }
        if (off == 0x4898ULL && width == 8U && !is_write) {
            dcp_msg_t msg = {0};
            if (vm->smc_in.reading && fifo_pop(&vm->smc_in, &msg)) {
                vm->smc_in.reading = false;
                *inout_val = msg.ep;
            } else {
                vm->smc_in.reading = false;
                *inout_val = 0ULL;
            }
            return true;
        }
        if (!is_write) *inout_val = 0ULL;
        return true;
    }

    /* 2. DCP -> SMC mailbox (0x23e400000) */
    if (ipa >= DCP_SMC0_BASE && ipa + width <= DCP_SMC0_BASE + DCP_SMC0_SIZE) {
        uint64_t off = ipa - DCP_SMC0_BASE;
        if (off == 0xc110ULL && width == 4U && !is_write) {
            *inout_val = fifo_status(&vm->smc_out);
            return true;
        }
        if (off == 0xc800ULL && width == 8U && is_write) {
            vm->smc_out.staged_payload = *inout_val;
            vm->smc_out.has_payload = true;
            return true;
        }
        if (off == 0xc808ULL && width == 8U && is_write) {
            uint8_t ep = (uint8_t)((*inout_val) & 0xffULL);
            uint64_t data = vm->smc_out.has_payload ? vm->smc_out.staged_payload : 0ULL;
            vm->smc_out.has_payload = false;
            (void)fifo_push(&vm->smc_out, ep, data);
            dcp_smc_service_requests(vm);
            return true;
        }
        if (off == 0x30000ULL && width == 4U && is_write) {
            vm->smc_notify_mask = *inout_val;
            return true;
        }
        if (!is_write) *inout_val = 0ULL;
        return true;
    }

    /* 3. disp0 window 0 (0x230000000 + 0x1e0000) */
    if (ipa >= DCP_DISP0_W0_BASE && ipa + width <= DCP_DISP0_W0_BASE + DCP_DISP_WIN_SIZE &&
        width == 4U && (ipa & 3ULL) == 0ULL) {
        uint64_t off = ipa - DCP_DISP0_W0_BASE;
        if (!is_write) {
            if (off == 0x18000ULL) { *inout_val = 0x400ULL; return true; } /* APT M3Hal_v1 mcpu version */
            if (off == 0x1804cULL) { *inout_val = vm->m3_irq_status; return true; } /* APT M3 TSQ IRQ status */
            if (off == 0x1805cULL) {
                /* APT M3 RX mailbox status: bit 17 (0x20000) = FIFO empty. */
                *inout_val = (vm->m3_rx_count == 0U) ? 0x20000ULL : 0ULL;
                return true;
            }
            if (off == 0x18060ULL) {
                /* APT M3 RX mailbox pop. */
                uint32_t word = 0U;
                if (vm->m3_rx_count > 0U) {
                    word = vm->m3_rx_fifo[vm->m3_rx_head];
                    vm->m3_rx_head = (vm->m3_rx_head + 1U) & 15U;
                    vm->m3_rx_count--;
                }
                *inout_val = word;
                return true;
            }
            if (off == 0x44024ULL) {
                /* UPTSQ_Hal_v1 hardware timebase counter (58-bit CNTPCT << 6, low 32 bits). */
                *inout_val = (dcp_now(vm) << 6) & 0xffffffffULL;
                return true;
            }
            if (off == 0x44028ULL) {
                /* UPTSQ_Hal_v1 hardware timebase counter (58-bit CNTPCT << 6, high 32 bits). */
                *inout_val = (dcp_now(vm) << 6) >> 32;
                return true;
            }
            if (off == 0x46020ULL) { *inout_val = 0x000e4000ULL; return true; }
            if (off == 0x46040ULL) { *inout_val = ((uint64_t)1125U << 16) | 2436ULL; return true; }
            if (off == 0x460e4ULL) { *inout_val = (8ULL << 28); return true; }
            if (off == 0x45860ULL) { *inout_val = vm->disp_irq_status; return true; }
            if (off == 0x40004ULL) { *inout_val = vm->piodma_irq_status; return true; }
            if (off == 0x4000cULL) { *inout_val = ((uint64_t)vm->piodma_completed << 16); return true; }
            if (off == 0x400b4ULL || off == 0x489b8ULL || off == 0x4803cULL ||
                off == 0x45004ULL || off == 0x46384ULL || off == 0x45870ULL ||
                off == 0x97f88ULL || off == 0xfff88ULL || off == 0x121f88ULL ||
                off == 0xc258ULL) {
                *inout_val = 0ULL;
                return true;
            }
            *inout_val = vm->disp0_w0[off / 4ULL];
            return true;
        }
        uint32_t v = (uint32_t)(*inout_val);
        if (off == 0x40004ULL) {
            vm->piodma_irq_status &= ~v;
            return true;
        }
        vm->disp0_w0[off / 4ULL] = v;
        if (off == 0x40054ULL) {
            if ((v & 0x3fffff00U) != 0U && (v & 1U) != 0U) {
                uint64_t iova = (((uint64_t)(vm->disp0_w0[0x40050ULL / 4ULL] & 0x3ffU)) << 32) |
                                (uint64_t)vm->disp0_w0[0x4004cULL / 4ULL];
                dcp_piodma_exec(vm, iova, v, false);
            } else if ((v & 7U) == 7U) {
                vm->piodma_irq_status = 0U;
            }
        }
        dcp_apply_disp_plane_reg(vm, off, v, NULL, NULL);
        return true;
    }

    /* 4. disp0 window 1 (0x230800000 + 0x1e0000) */
    if (ipa >= DCP_DISP0_W1_BASE && ipa + width <= DCP_DISP0_W1_BASE + DCP_DISP_WIN_SIZE &&
        width == 4U && (ipa & 3ULL) == 0ULL) {
        uint64_t off = ipa - DCP_DISP0_W1_BASE;
        if (!is_write) {
            if (off == 0x184030ULL || off == 0x46030ULL || off == 0x46094ULL || off == 0x4880cULL) {
                *inout_val = 0ULL;
                return true;
            }
            *inout_val = vm->disp0_w1[off / 4ULL];
            return true;
        }
        uint32_t v = (uint32_t)(*inout_val);
        if (off == 0x45860ULL) {
            vm->disp_irq_status &= ~v;
        } else if (off == 0x1804cULL) {
            vm->m3_irq_status &= ~v;
        } else if (off == 0x4584cULL) {
            vm->disp0_w1[off / 4ULL] = v;
            if (v & 1U) {
                /* UPTSQ_Hal_v1 / VFTG run-mode transition trigger: acknowledge via 0x45860 bit 0. */
                vm->disp0_w0[0x45848ULL / 4ULL] = 0U;
                vm->disp_irq_status |= 1U;
            }
        } else if (off == 0x44828ULL) {
            vm->disp0_w1[off / 4ULL] = v;
            if ((v & 0x40000000U) != 0U) {
                /* UPTSQ_Hal_v1::enqueue commit -> replay the queued APIODMA register stream
                 * and queue the APT M3 VMBX completion for delivery on the async poll tick
                 * (never stalling the AP vCPU synchronously during an MMIO write). */
                uint64_t iova = (((uint64_t)(vm->disp0_w1[0x44820ULL / 4ULL] & 0x3ffU)) << 32) |
                                (uint64_t)vm->disp0_w1[0x4481cULL / 4ULL];
                uint32_t ctrl = vm->disp0_w1[0x44824ULL / 4ULL];
                dcp_piodma_exec(vm, iova, ctrl, true);
                if (vm->m3_pending_tsq_count < 16U) {
                    vm->m3_pending_tsq_tags[vm->m3_pending_tsq_tail] = (uint8_t)((v >> 16) & 0xfU);
                    vm->m3_pending_tsq_tail = (vm->m3_pending_tsq_tail + 1U) & 15U;
                    vm->m3_pending_tsq_count++;
                }
            }
        } else if (off == 0x184030ULL) {
            vm->disp0_w1[off / 4ULL] = 0U; /* Self-clearing pipe reset */
        } else {
            vm->disp0_w1[off / 4ULL] = v;
            dcp_apply_disp_plane_reg(vm, off, v, NULL, NULL);
        }
        return true;
    }

    /* 5. MIPI DSI (0x231000000, +0x80000, +0xc0000) */
    if (ipa >= DCP_DSI_BASE && ipa < DCP_DSI_BASE + 0x100000ULL && width == 4U && (ipa & 3ULL) == 0ULL) {
        uint64_t off = ipa - DCP_DSI_BASE;
        if (off < sizeof(vm->dsi_regs)) {
            if (!is_write) {
                if (off == 0xb0ULL) { *inout_val = 0x294ULL; return true; }
                if (off == 0x74ULL) {
                    /* Bit 0/2 = cmd/write FIFO empty; bit 4 (0x10) = read FIFO drained/done. */
                    *inout_val = (vm->dsi_had_read && vm->dsi_read_rem == 0U) ? 0x15ULL : 0x5ULL;
                    return true;
                }
                if (off == 0x70ULL) {
                    if (vm->dsi_read_rem > 0U) vm->dsi_read_rem--;
                    *inout_val = 0ULL;
                    return true;
                }
                if (off == 0xbcULL || off == 0xc0ULL) { *inout_val = 0ULL; return true; }
                *inout_val = vm->dsi_regs[off / 4ULL];
                return true;
            }
            uint32_t v = (uint32_t)(*inout_val);
            vm->dsi_regs[off / 4ULL] = v;
            if (off == 0x6cULL) {
                vm->dsi_last_hdr = v;
                if (v == 0x2037U || v == 0x3937U) {
                    vm->dsi_max_bytes = v >> 8;
                } else if (v == 0xcdb114U || (v & 0xffffU) == 0xe414U) {
                    uint32_t mb = vm->dsi_max_bytes ? vm->dsi_max_bytes : 32U;
                    vm->dsi_read_rem = (mb + 3U) / 4U;
                    vm->dsi_had_read = true;
                }
            }
            return true;
        }
        if (off >= 0x80000ULL && off < 0x80000ULL + sizeof(vm->dsi_80k)) {
            uint64_t lo = off - 0x80000ULL;
            if (!is_write) {
                if (lo == 0x04ULL) { *inout_val = 0x10ULL; return true; }
                if (lo == 0x34ULL) { *inout_val = vm->dsi_80k[lo / 4ULL] & ~4ULL; return true; }
                *inout_val = vm->dsi_80k[lo / 4ULL];
                return true;
            }
            vm->dsi_80k[lo / 4ULL] = (uint32_t)(*inout_val);
            return true;
        }
        if (off >= 0xc0000ULL && off < 0xc0000ULL + sizeof(vm->dsi_c0k)) {
            uint64_t lo = off - 0xc0000ULL;
            if (!is_write) { *inout_val = (lo == 0x10ULL) ? 0ULL : vm->dsi_c0k[lo / 4ULL]; return true; }
            vm->dsi_c0k[lo / 4ULL] = (uint32_t)(*inout_val);
            return true;
        }
        if (!is_write) *inout_val = 0ULL;
        return true;
    }

    /* 6. ADS version register (0x23133c000) */
    if (ipa == DCP_ADS_ADDR && width == 4U) {
        if (!is_write) *inout_val = 0x10000ULL;
        return true;
    }

    /* 7. disp0 window 4 (0x231344000) */
    if (ipa >= DCP_DISP0_W4_BASE && ipa + width <= DCP_DISP0_W4_BASE + 0x4000ULL &&
        width == 4U && (ipa & 3ULL) == 0ULL) {
        uint64_t off = ipa - DCP_DISP0_W4_BASE;
        if (is_write) vm->disp0_w4[off / 4ULL] = (uint32_t)(*inout_val);
        else *inout_val = vm->disp0_w4[off / 4ULL];
        return true;
    }

    /* 8. disp0 window 5 (0x231800000 + 0x800000) */
    if (ipa >= DCP_DISP0_W5_BASE && ipa + width <= DCP_DISP0_W5_BASE + DCP_DISP0_W5_SIZE) {
        uint64_t off = ipa - DCP_DISP0_W5_BASE;
        if (off == 0x51838ULL && !is_write) { *inout_val = vm->ehid10; return true; }
        if (off == 0x120008ULL) {
            if (is_write) vm->disp0_w5_ctrl = (uint32_t)(*inout_val);
            else *inout_val = vm->disp0_w5_ctrl;
            return true;
        }
        if (!is_write) *inout_val = 0ULL;
        return true;
    }

    /* 9. PMGR display bank (0x23b710000), controls (0x23b724000), perf (0x23b060000), PTD (0x23b3d0568) */
    if (ipa >= DCP_PMGR_BANK_BASE && ipa + width <= DCP_PMGR_BANK_BASE + 0x1000ULL &&
        width == 4U && (ipa & 3ULL) == 0ULL) {
        uint64_t off = ipa - DCP_PMGR_BANK_BASE;
        if (is_write) {
            uint32_t v = (uint32_t)(*inout_val);
            uint32_t mode = v & 0xfU;
            vm->pmgr_bank[off / 4ULL] = (v & ~0xf0U) | (mode << 4);
        } else {
            *inout_val = vm->pmgr_bank[off / 4ULL];
        }
        return true;
    }
    if (ipa >= DCP_PMGR_CTL_BASE && ipa + width <= DCP_PMGR_CTL_BASE + sizeof(vm->pmgr_ctl) &&
        width == 4U && (ipa & 3ULL) == 0ULL) {
        uint64_t off = ipa - DCP_PMGR_CTL_BASE;
        if (is_write) vm->pmgr_ctl[off / 4ULL] = (uint32_t)(*inout_val);
        else *inout_val = vm->pmgr_ctl[off / 4ULL];
        return true;
    }
    if (ipa == DCP_PMGR_PERF_BASE || ipa == DCP_PMGR_PERF_BASE + 4ULL) {
        if (is_write && ipa == DCP_PMGR_PERF_BASE) vm->pmgr_perf_sel = (uint32_t)(*inout_val);
        else if (!is_write) *inout_val = (ipa == DCP_PMGR_PERF_BASE) ? vm->pmgr_perf_sel : 0ULL;
        return true;
    }
    if (ipa == DCP_PTD_PORT_ADDR) {
        if (!is_write) *inout_val = 0ULL;
        return true;
    }

    /* 10. Broad safe catch-all for secondary D16AP disp0/pmgr/dart/aop-gpio probes during full XNU IOMFB start */
    if ((ipa >= 0x230000000ULL && ipa < 0x232000000ULL) ||
        (ipa >= 0x23b000000ULL && ipa < 0x23e800000ULL) ||
        (ipa >= 0x24a800000ULL && ipa < 0x24b000000ULL)) {
        if (vm->trace) {
            fprintf(stderr, "[DCP-VM] aux MMIO %s ipa=0x%llx w=%u val=0x%llx\n",
                    is_write ? "W" : "R", (unsigned long long)ipa, width, (unsigned long long)(*inout_val));
        }
        if (!is_write) *inout_val = 0ULL;
        return true;
    }

    return false;
}

/* ==================== Syslog Capture & iBoot AFK State Machine ==================== */

static void dcp_capture_syslog(vphone_t8110_dcp_vm_t *vm, uint64_t data) {
    uint32_t type = (uint32_t)(data >> 52);
    if (type == 8U) {
        vm->syslog_count = (uint32_t)(data & 0xffU);
        vm->syslog_msg_sz = (uint32_t)((data >> 24) & 0xffU);
        vm->syslog_configured = true;
    } else if (type == 1U) {
        /* Buffer request -> reply with syslog_base. */
        (void)fifo_push(&vm->iop_in, 2U, (data & ~((1ULL << 44) - 1ULL)) | vm->syslog_base);
    } else if (type == 5U) {
        uint32_t idx = (uint32_t)(data & 0xffU);
        if (vm->trace && vm->syslog_configured && idx < vm->syslog_count) {
            uint32_t stride = 32U + vm->syslog_msg_sz;
            if ((uint64_t)(idx + 1U) * stride <= DCP_SYSLOG_BYTES) {
                const uint8_t *slot = vm->storage + (vm->syslog_base - DCP_ISOLATED_BASE) + idx * stride;
                char ctx[25] = {0}, msg[129] = {0};
                memcpy(ctx, slot + 8, 24);
                uint32_t mlen = vm->syslog_msg_sz < 128U ? vm->syslog_msg_sz : 128U;
                memcpy(msg, slot + 32, mlen);
                while (mlen > 0 && (msg[mlen - 1] == '\n' || msg[mlen - 1] == '\r' || msg[mlen - 1] == '\0')) {
                    msg[--mlen] = '\0';
                }
                fprintf(stderr, "[DCP-LOG %02u] %-16s %s\n", idx, ctx, msg);
            }
        }
        /* Echo ACK back to DCP syslog endpoint 2. */
        (void)fifo_push(&vm->iop_in, 2U, data);
    }
}

static bool dcp_afk_post_cmd(vphone_t8110_dcp_vm_t *vm, uint32_t op, const uint8_t *payload, uint32_t plen, bool is_query) {
    dcp_afk_iboot_t *a = &vm->afk;
    uint8_t *rings = vm->storage + (vm->afk_base - DCP_ISOLATED_BASE);
    uint32_t length = 16U + plen;
    uint32_t total = 60U + length;
    uint8_t entry[256];
    if (total > sizeof(entry)) return false;
    memset(entry, 0, total);
    uint16_t next_seq = (uint16_t)(a->seq + 1U);
    uint32_t cmd_hdr = ((uint32_t)(uint8_t)(next_seq & 0xffU) << 8) | 2U;
    wr32_le(entry + 0,  0x20504f49U);
    wr32_le(entry + 4,  total - 16U);
    wr32_le(entry + 8,  a->svc_channel);
    wr32_le(entry + 16, cmd_hdr);
    wr32_le(entry + 32, 4U + length);
    entry[36] = 4U;
    entry[37] = 0x10U;
    entry[38] = 0xc0U;
    entry[39] = 0x00U;
    entry[48] = 1U;
    if (is_query) wr32_le(entry + 52, 0x11cU);
    wr32_le(entry + 60, op);
    wr32_le(entry + 64, length);
    if (plen > 0U && payload) memcpy(entry + 76, payload, plen);

    uint32_t stride = ((total + a->tx_blk - 1U) / a->tx_blk) * a->tx_blk;
    uint32_t data_off = a->tx_off + 3U * a->tx_blk;
    bool restart = (stride > a->tx_cap - a->tx_cursor);
    uint32_t pos = restart ? 0U : a->tx_cursor;
    uint32_t next_cur = (pos + stride) % a->tx_cap;
    if (restart) memcpy(rings + data_off + a->tx_cursor, entry, 16U);
    memcpy(rings + data_off + pos, entry, total);
    wr32_le(rings + a->tx_off + 2U * a->tx_blk, next_cur);
    a->tx_cursor = next_cur;
    a->seq = next_seq;
    (void)fifo_push(&vm->iop_in, 0x23U, 0x00a2000000000000ULL);
    return true;
}

static void dcp_iboot_process_outbox(vphone_t8110_dcp_vm_t *vm) {
    dcp_msg_t m;
    while (fifo_pop(&vm->iop_out, &m)) {
        if (m.ep == 0U) {
            uint32_t type = (uint32_t)(m.data >> 52);
            if (type == 1U) { /* HELLO */
                vm->real_hello = m.data;
                (void)fifo_push(&vm->iop_in, 0U, (2ULL << 52) | (12ULL << 16) | 12ULL);
            } else if (type == 8U) { /* EPMAP */
                uint32_t base_idx = (uint32_t)((m.data >> 32) & 0x7U);
                bool done = ((m.data >> 51) & 1ULL) != 0ULL;
                if (base_idx < 2U) vm->real_epmap[base_idx] = m.data;
                uint64_t reply = (8ULL << 52) | ((uint64_t)base_idx << 32) | (done ? (1ULL << 51) : 0ULL) | (done ? 0ULL : 1ULL);
                (void)fifo_push(&vm->iop_in, 0U, reply);
                if (done) {
                    vm->iboot_epmap_done = true;
                    static const uint8_t sys_eps[5] = { 1U, 2U, 3U, 4U, 8U };
                    for (int i = 0; i < 5; i++) {
                        (void)fifo_push(&vm->iop_in, 0U, (5ULL << 52) | ((uint64_t)sys_eps[i] << 32) | 2ULL);
                    }
                    vm->iboot_sys_started = true;
                }
            } else if (type == 7U) { /* IOP_PWR_ACK */
                vm->iboot_iop_pwr_ack = true;
                (void)fifo_push(&vm->iop_in, 0U, (11ULL << 52) | 0x20ULL);
            } else if (type == 11U) { /* AP_PWR_ACK */
                vm->iboot_ap_pwr_ack = true;
                if (!vm->iboot_afk_started) {
                    vm->iboot_afk_started = true;
                    (void)fifo_push(&vm->iop_in, 0U, (5ULL << 52) | (0x23ULL << 32) | 2ULL);
                    (void)fifo_push(&vm->iop_in, 0x23U, 0x0080000000000008ULL); /* iBoot AFK opening */
                }
            }
        } else if (m.ep == 1U) {
            /* Crashlog built-in heap announcement: no reply needed */
        } else if (m.ep == 2U) {
            dcp_capture_syslog(vm, m.data);
        } else if (m.ep == 4U) {
            uint32_t type = (uint32_t)(m.data >> 52);
            if (type == 1U) {
                (void)fifo_push(&vm->iop_in, 4U, (m.data & ~((1ULL << 44) - 1ULL)) | vm->report_base);
            } else {
                (void)fifo_push(&vm->iop_in, 4U, m.data);
            }
        } else if (m.ep == 0x23U) {
            dcp_afk_iboot_t *a = &vm->afk;
            uint64_t kind = m.data >> 48;
            uint8_t *rings = vm->storage + (vm->afk_base - DCP_ISOLATED_BASE);
            if (kind == 0xa0U) {
                /* INIT_ACK */
            } else if (kind == 0x89U) {
                a->tag = (uint16_t)(m.data & 0xffffU);
                (void)fifo_push(&vm->iop_in, 0x23U, (0xa1ULL << 48) | vm->afk_base);
            } else if (kind == 0x8aU || kind == 0x8bU) {
                uint32_t off = (uint32_t)((m.data >> 32) & 0xffffU) * 64U;
                uint32_t sz  = (uint32_t)((m.data >> 16) & 0xffffU) * 64U;
                uint32_t cap = rd32_le(rings + off);
                uint32_t blk = (sz - cap) / 3U;
                if (kind == 0x8aU) { a->tx_off = off; a->tx_size = sz; a->tx_cap = cap; a->tx_blk = blk; a->has_tx = true; }
                else               { a->rx_off = off; a->rx_size = sz; a->rx_cap = cap; a->rx_blk = blk; a->has_rx = true; }
                if (a->has_tx && a->has_rx) {
                    (void)fifo_push(&vm->iop_in, 0x23U, 0x00a3000000000000ULL);
                }
            } else if (kind == 0x86U) {
                /* START_ACK */
            } else if (kind == 0x85U && a->has_rx) {
                uint32_t cur = a->rx_cursor;
                uint32_t data_off = a->rx_off + 3U * a->rx_blk;
                uint32_t psize = rd32_le(rings + data_off + cur + 4U);
                uint32_t pos = (psize + 16U > a->rx_cap - cur) ? 0U : cur;
                const uint8_t *pkt = rings + data_off + pos;
                uint32_t chan = rd32_le(pkt + 8U);
                const uint8_t *body = pkt + 16U;
                uint32_t stride = ((psize + 16U + a->rx_blk - 1U) / a->rx_blk) * a->rx_blk;
                uint32_t next_cur = (pos + stride) % a->rx_cap;
                wr32_le(rings + a->rx_off + a->rx_blk, next_cur);
                a->rx_cursor = next_cur;

                if (a->phase == 0U) {
                    /* disp0-service announcement */
                    a->svc_channel = chan;
                    a->phase = 1U;
                    uint8_t on = 1U;
                    (void)dcp_afk_post_cmd(vm, 2U /* panelOn */, &on, 1U, false);
                } else if (a->phase == 1U) {
                    a->panel_on = true;
                    a->phase = 2U;
                    (void)dcp_afk_post_cmd(vm, 3U /* hpd */, NULL, 0U, true);
                } else if (a->phase == 2U) {
                    a->phase = 3U;
                    (void)dcp_afk_post_cmd(vm, 4U /* timing */, NULL, 0U, true);
                } else if (a->phase == 3U && psize >= 80U) {
                    for (int i = 0; i < 6; i++) a->timing_words[i] = rd32_le(body + 56U + (uint32_t)i * 4U);
                    a->phase = 4U;
                    (void)dcp_afk_post_cmd(vm, 5U /* color */, NULL, 0U, true);
                } else if (a->phase == 4U && psize >= 80U) {
                    for (int i = 0; i < 6; i++) a->color_words[i] = rd32_le(body + 56U + (uint32_t)i * 4U);
                    a->phase = 5U;
                    uint8_t mode_rec[48];
                    for (int i = 0; i < 6; i++) {
                        wr32_le(mode_rec + (uint32_t)i * 4U, a->timing_words[i]);
                        wr32_le(mode_rec + 24U + (uint32_t)i * 4U, a->color_words[i]);
                    }
                    (void)dcp_afk_post_cmd(vm, 6U /* setMode */, mode_rec, sizeof(mode_rec), false);
                } else if (a->phase == 5U) {
                    a->mode_set = true;
                    a->phase = 6U;
                    vm->iboot_done = true;
                    if (vm->trace) {
                        fprintf(stderr, "[DCP-VM] iBoot AFK pre-boot complete! panel=%ux%u mode_set=1\n",
                                a->timing_words[1], a->timing_words[2]);
                    }
                }
            }
        }
    }
}

static void dcp_live_process_outbox(vphone_t8110_dcp_vm_t *vm) {
    dcp_msg_t m;
    while (fifo_pop(&vm->iop_out, &m)) {
        if (m.ep == 2U) {
            dcp_capture_syslog(vm, m.data);
        } else if (m.ep == 4U) {
            (void)fifo_push(&vm->iop_in, 4U, m.data);
        } else if (m.ep == 0x37U) {
            if (vm->trace) {
                fprintf(stderr, "[DCP-VM] DCP->AP ep=0x37 data=0x%016llx\n", (unsigned long long)m.data);
            }
            (void)fifo_push(&vm->ap_i2a, 0x37U, m.data);
        } else if (m.ep == 0U) {
            if (vm->trace) {
                fprintf(stderr, "[DCP-VM] DCP->AP ep=0x00 (internal) data=0x%016llx\n", (unsigned long long)m.data);
            }
        }
    }
}

/* ==================== Core DCP vCPU Step Loop ==================== */

static bool dcp_handle_ldp_stp_mmio(vphone_t8110_dcp_vm_t *vm, uint64_t pc, uint64_t ipa) {
    if (pc >= vm->code_bytes || (pc & 3ULL) != 0ULL) return false;
    uint32_t w = rd32_le(vm->storage + vm->prefix + pc);
    /* 32-bit or 64-bit LDP/STP/LDNP/STNP: bits[30:25] == 010100 (mask 0x7e000000 == 0x28000000). */
    if ((w & 0x7e000000U) != 0x28000000U) return false;
    uint32_t width = (w & 0x80000000U) ? 8U : 4U;
    uint32_t mode  = (w >> 23) & 3U; /* 0=NP, 1=post, 2=signed-off, 3=pre */
    bool is_write  = ((w >> 22) & 1U) == 0U;
    int32_t imm7   = (int32_t)((w >> 15) & 0x7fU);
    if (imm7 & 0x40) imm7 -= 128;
    uint32_t rt2   = (w >> 10) & 31U;
    uint32_t rn    = (w >> 5)  & 31U;
    uint32_t rt1   = w & 31U;

    uint64_t v1 = 0ULL, v2 = 0ULL;
    if (is_write) {
        if (rt1 != 31U) (void)hv_vcpu_get_reg(vm->vcpu, (hv_reg_t)(HV_REG_X0 + rt1), &v1);
        if (rt2 != 31U) (void)hv_vcpu_get_reg(vm->vcpu, (hv_reg_t)(HV_REG_X0 + rt2), &v2);
    }
    if (!dcp_vm_mmio_access(vm, ipa, width, is_write, &v1) ||
        !dcp_vm_mmio_access(vm, ipa + width, width, is_write, &v2)) {
        return false;
    }
    if (!is_write) {
        if (width == 4U) { v1 &= 0xffffffffULL; v2 &= 0xffffffffULL; }
        if (rt1 != 31U) (void)hv_vcpu_set_reg(vm->vcpu, (hv_reg_t)(HV_REG_X0 + rt1), v1);
        if (rt2 != 31U) (void)hv_vcpu_set_reg(vm->vcpu, (hv_reg_t)(HV_REG_X0 + rt2), v2);
    }
    if ((mode == 1U || mode == 3U) && rn != 31U) {
        uint64_t base_val = 0ULL;
        (void)hv_vcpu_get_reg(vm->vcpu, (hv_reg_t)(HV_REG_X0 + rn), &base_val);
        uint64_t next_base = (uint64_t)((int64_t)base_val + (int64_t)imm7 * (int64_t)width);
        (void)hv_vcpu_set_reg(vm->vcpu, (hv_reg_t)(HV_REG_X0 + rn), next_base);
    }
    (void)hv_vcpu_set_reg(vm->vcpu, HV_REG_PC, pc + 4ULL);
    return true;
}

static bool dcp_decode_isv0_mmio(const vphone_t8110_dcp_vm_t *vm, uint64_t pc, uint64_t far,
                                 bool *out_write, uint32_t *out_width, uint32_t *out_rt,
                                 bool *out_wb, uint32_t *out_rn, uint64_t *out_new_base) {
    if (pc >= vm->code_bytes || (pc & 3ULL) != 0ULL) return false;
    uint32_t w = rd32_le(vm->storage + vm->prefix + pc);
    /* Pre/post-index LDR/STR (32-bit top=0xb8 or 64-bit top=0xf8):
     * bits 23 and 21 are 0 (bit 22 is load=1/store=0), bits[11:10]==01 (post-index) or 11 (pre-index). */
    uint32_t top = w >> 24;
    if ((top != 0xb8U && top != 0xf8U) || (w & ((1U << 23) | (1U << 21))) != 0U) return false;
    uint32_t mode = (w >> 10) & 3U;
    if (mode != 1U && mode != 3U) return false;
    uint32_t rn = (w >> 5) & 31U;
    uint32_t rt = w & 31U;
    if (rn == 31U) return false;
    int32_t imm9 = (int32_t)(w << 11) >> 23;
    uint64_t base_val = 0ULL;
    (void)hv_vcpu_get_reg(vm->vcpu, (hv_reg_t)(HV_REG_X0 + rn), &base_val);
    *out_write = ((w >> 22) & 1U) == 0U;
    *out_width = (top == 0xf8U) ? 8U : 4U;
    *out_rt = rt;
    *out_wb = true;
    *out_rn = rn;
    *out_new_base = (uint64_t)((int64_t)base_val + (int64_t)imm9);
    (void)far;
    return true;
}

static int dcp_vm_run_until_idle(vphone_t8110_dcp_vm_t *vm, uint32_t max_ms, bool iboot_phase) {
    const uint64_t deadline_ns = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + (uint64_t)max_ms * 1000000ULL;
    uint32_t wfi_idle_hits = 0U;
    uint32_t total_timer_skips = 0U;

    for (uint32_t iter = 0U; iter < 400000U; iter++) {
        if (iboot_phase) dcp_iboot_process_outbox(vm);
        else             dcp_live_process_outbox(vm);
        dcp_smc_service_requests(vm);

        if (iboot_phase && vm->iboot_done && vm->iop_in.count == 0U && vm->smc_in.count == 0U) {
            return 0;
        }

        const bool allow_timer = iboot_phase || (vm->next_swap_id == 0U);
        uint32_t ev = dcp_iop_next_event(vm, allow_timer);
        (void)hv_vcpu_set_pending_interrupt(vm->vcpu, HV_INTERRUPT_TYPE_IRQ, ev != 0U);

        if ((iter & 255U) == 0U && clock_gettime_nsec_np(CLOCK_UPTIME_RAW) >= deadline_ns) {
            return -ETIMEDOUT;
        }

        hv_return_t hrc = hv_vcpu_run(vm->vcpu);
        if (hrc != HV_SUCCESS) return -EIO;

        if (vm->vexit->reason == HV_EXIT_REASON_CANCELED) continue;
        if (vm->vexit->reason != HV_EXIT_REASON_EXCEPTION) return -EIO;

        const uint64_t esr = vm->vexit->exception.syndrome;
        const uint32_t ec  = (uint32_t)(esr >> 26);
        const uint64_t ipa = vm->vexit->exception.physical_address;
        const uint64_t far = vm->vexit->exception.virtual_address;
        uint64_t pc = 0ULL;
        (void)hv_vcpu_get_reg(vm->vcpu, HV_REG_PC, &pc);

        /* Exclusive monitor breakpoint / single-step */
        if (vm->excl.armed) {
            if (!vm->excl.stepping && ec == 0x30U && pc == vm->excl.load_pc) {
                uint64_t va = 0ULL, data_ipa = 0ULL;
                (void)hv_vcpu_get_reg(vm->vcpu, (hv_reg_t)(HV_REG_X0 + vm->excl.reg_base), &va);
                if (dcp_walk_va(vm, va, &data_ipa)) {
                    vm->excl.stepping = true;
                    vm->excl.observed_valid = false;
                    vm->excl.pending_va = va;
                    vm->excl.pending_ipa = data_ipa;
                    (void)hv_vcpu_set_sys_reg(vm->vcpu, HV_SYS_REG_DBGBCR0_EL1, 0ULL);
                    (void)hv_vcpu_set_sys_reg(vm->vcpu, HV_SYS_REG_MDSCR_EL1, vm->excl.saved_mdscr | 0xa001ULL);
                    uint64_t cpsr = 0ULL;
                    (void)hv_vcpu_get_reg(vm->vcpu, HV_REG_CPSR, &cpsr);
                    (void)hv_vcpu_set_reg(vm->vcpu, HV_REG_CPSR, cpsr | (1ULL << 21));
                    continue;
                }
            } else if (vm->excl.stepping && ec == 0x32U) {
                if (!vm->excl.observed_valid && pc == vm->excl.load_pc + 4ULL) {
                    uint64_t v = 0ULL;
                    (void)hv_vcpu_get_reg(vm->vcpu, (hv_reg_t)(HV_REG_X0 + vm->excl.reg_dst), &v);
                    vm->excl.observed_val = v;
                    vm->excl.observed_valid = true;
                    (void)hv_vm_protect(vm->excl.pending_ipa & DCP_PAGE_MASK, DCP_PAGE_SIZE, HV_MEMORY_READ);
                }
                dcp_excl_advance(vm, pc);
                continue;
            } else if (vm->excl.stepping && ec == 0x24U && (esr & 0x7cU) == 0x4cU &&
                       (ipa & DCP_PAGE_MASK) == (vm->excl.pending_ipa & DCP_PAGE_MASK)) {
                dcp_excl_release(vm);
                continue;
            }
        }

        if (ec == 0x01U) { /* WFI / WFE */
            (void)hv_vcpu_set_reg(vm->vcpu, HV_REG_PC, pc + 4ULL);
            if (iboot_phase) dcp_iboot_process_outbox(vm);
            else             dcp_live_process_outbox(vm);
            dcp_smc_service_requests(vm);

            uint32_t next_ev = dcp_iop_next_event(vm, allow_timer);
            if (next_ev != 0U) {
                wfi_idle_hits = 0U;
                continue;
            }
            /* Fast-forward short hardware wait timers (<= 500ms, e.g. DSI/panel power-on delays)
             * during pre-boot and initial display power-on. Once live swaps are active, never
             * fast-forward periodic frame timers on WFI (avoiding runaway loops that hold
             * dcp_ipc_lock across AP spinlocks); use a monotonic total_timer_skips budget. */
            const uint32_t max_timer_skips = iboot_phase ? 2048U : (vm->next_swap_id == 0U ? 64U : 0U);
            if ((vm->cntp_ctl & 3ULL) == 1ULL && vm->cntp_cval_valid && total_timer_skips < max_timer_skips) {
                uint64_t now = dcp_now(vm);
                if (vm->cntp_cval > now && (vm->cntp_cval - now) <= 12000000ULL) {
                    vm->vtime_offset += (vm->cntp_cval - now) + 1ULL;
                    wfi_idle_hits++;
                    total_timer_skips++;
                    continue;
                }
            }
            if (!iboot_phase) {
                return 0; /* Live DCP idle at WFI! */
            }
            if (vm->iboot_done) return 0;
            wfi_idle_hits++;
            if (wfi_idle_hits > max_timer_skips) {
                if (vm->trace) {
                    uint64_t now = dcp_now(vm);
                    fprintf(stderr, "[DCP-VM] WFI stall: cntp_ctl=0x%llx cval_delta=%lld iop_in=%u iop_out=%u smc_in=%u smc_out=%u\n",
                            (unsigned long long)vm->cntp_ctl,
                            vm->cntp_cval_valid ? (long long)(vm->cntp_cval - now) : -1LL,
                            vm->iop_in.count, vm->iop_out.count, vm->smc_in.count, vm->smc_out.count);
                }
                return -ETIMEDOUT;
            }
            continue;
        }

        if (ec == 0x18U) { /* MSR / MRS */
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
            bool handled = false;
            if (op0 == 3U && op1 == 3U && crn == 14U && crm == 0U && op2 == 1U && is_read) {
                /* CNTPCT_EL0 */
                uint64_t lr = 0ULL;
                (void)hv_vcpu_get_reg(vm->vcpu, HV_REG_LR, &lr);
                if (lr == vm->cntpct_last_lr) vm->cntpct_lr_repeats++;
                else { vm->cntpct_last_lr = lr; vm->cntpct_lr_repeats = 1U; }
                if (!vm->excl.armed && vm->cntpct_lr_repeats == 64U) {
                    (void)dcp_excl_try_arm(vm, lr);
                }
                val = dcp_now(vm);
                handled = true;
            } else if (op0 == 3U && op1 == 3U && crn == 14U && crm == 2U && op2 <= 2U) {
                /* CNTP_TVAL/CTL/CVAL_EL0 */
                uint64_t now = dcp_now(vm);
                if (is_read) {
                    if (op2 == 0U)      val = (vm->cntp_cval - now) & 0xffffffffULL;
                    else if (op2 == 1U) val = vm->cntp_ctl | ((vm->cntp_ctl & 1ULL) && vm->cntp_cval_valid && (int64_t)(now - vm->cntp_cval) >= 0 ? 4ULL : 0ULL);
                    else                val = vm->cntp_cval;
                } else {
                    if (op2 == 0U)      { vm->cntp_cval = now + (uint64_t)(int64_t)(int32_t)val; vm->cntp_cval_valid = true; }
                    else if (op2 == 1U) { vm->cntp_ctl = val & 3ULL; }
                    else                { vm->cntp_cval = val; vm->cntp_cval_valid = true; }
                }
                handled = true;
            } else if (op0 == 2U && op1 == 0U && crn == 0U && crm == 2U && op2 == 2U) {
                if (is_read) (void)hv_vcpu_get_sys_reg(vm->vcpu, HV_SYS_REG_MDSCR_EL1, &val);
                handled = true;
            } else if (op0 == 3U && op1 == 0U && crn == 15U) {
                if (crm == 3U && op2 == 1U)       { if (is_read) val = vm->ehid3;  else vm->ehid3 = val;  handled = true; }
                else if (crm == 4U && op2 == 1U)  { if (is_read) val = vm->ehid4;  else vm->ehid4 = val;  handled = true; }
                else if (crm == 10U && op2 == 1U) { if (is_read) val = vm->ehid10; else vm->ehid10 = val; handled = true; }
                else if (crm == 8U && op2 == 0U)  { if (is_read) val = vm->hid8;   else vm->hid8 = val;   handled = true; }
                else if (crm == 1U && op2 == 2U)  { if (is_read) val = vm->ehid20; else vm->ehid20 = val; handled = true; }
            } else if (op0 == 3U && op1 == 1U && crn == 15U && crm == 0U && op2 == 1U) {
                if (is_read) val = vm->ctx_ptr; else vm->ctx_ptr = val;
                handled = true;
            } else if (op0 == 3U && op1 == 5U && crn == 15U && crm == 0U && op2 == 4U) {
                if (is_read) val = 0ULL;
                handled = true;
            } else if (op0 == 3U && op1 == 7U && crn == 15U && crm == 4U && op2 == 0U) {
                if (is_read) val = vm->aon_ctl; else vm->aon_ctl = (uint32_t)val;
                handled = true;
            } else if (op0 == 3U && op1 == 5U && crn == 15U && crm == 7U && op2 == 0U) {
                if (is_read) val = vm->pre_llc_flush; else vm->pre_llc_flush = (uint32_t)val;
                handled = true;
            } else if (op0 == 3U && op1 == 6U && crn == 15U) {
                /* SPRR config/perm/umask writes during DCP entry */
                uint32_t idx = (crm ^ op2) & 7U;
                if (is_read) val = vm->sprr_regs[idx]; else vm->sprr_regs[idx] = val;
                handled = true;
            } else {
                if (vm->trace) {
                    fprintf(stderr, "[DCP-VM] aux sysreg %s S%u_%u_C%u_C%u_%u pc=0x%llx\n",
                            is_read ? "MRS" : "MSR", op0, op1, crn, crm, op2, (unsigned long long)pc);
                }
                if (is_read) val = 0ULL;
                handled = true;
            }
            if (handled) {
                if (is_read && rt != 31U) {
                    (void)hv_vcpu_set_reg(vm->vcpu, (hv_reg_t)(HV_REG_X0 + rt), val);
                }
                (void)hv_vcpu_set_reg(vm->vcpu, HV_REG_PC, pc + 4ULL);
                if (vm->excl.stepping) dcp_excl_advance(vm, pc + 4ULL);
                continue;
            }
            return -EIO;
        }

        if (ec == 0x24U) { /* Data Abort from EL1 */
            /* Check if this is a demand-paged DART-DCP shared memory fault (IPA >= 0x8_0200_0000)! */
            if (ipa >= DCP_ISOLATED_BASE + 0x02000000ULL && dcp_map_dart_page(vm, ipa)) {
                /* Retry faulting instruction natively against the newly mapped DART-DCP shadow page! */
                continue;
            }

            vphone_mmio_access_t ma = vphone_mmio_access(esr);
            bool is_write = false, do_wb = false;
            uint32_t width = 0U, rt = 31U, wb_rn = 31U;
            uint64_t wb_new_base = 0ULL;
            if (ma.valid) {
                is_write = ma.store;
                width = ma.width;
                rt = ma.reg;
            } else if (dcp_handle_ldp_stp_mmio(vm, pc, ipa)) {
                continue;
            } else if (!dcp_decode_isv0_mmio(vm, pc, far, &is_write, &width, &rt, &do_wb, &wb_rn, &wb_new_base)) {
                if (vm->trace) {
                    uint32_t iw = (pc < vm->code_bytes && (pc & 3ULL) == 0ULL)
                        ? rd32_le(vm->storage + vm->prefix + pc) : 0U;
                    fprintf(stderr, "[DCP-VM] unhandled ISV=0 data abort pc=0x%llx insn=0x%08x ipa=0x%llx esr=0x%llx\n",
                            (unsigned long long)pc, iw, (unsigned long long)ipa, (unsigned long long)esr);
                }
                return -EIO;
            }

            uint64_t val = 0ULL;
            if (is_write && rt != 31U) {
                (void)hv_vcpu_get_reg(vm->vcpu, (hv_reg_t)(HV_REG_X0 + rt), &val);
            }
            if (!dcp_vm_mmio_access(vm, ipa, width, is_write, &val)) {
                if (vm->trace) {
                    fprintf(stderr, "[DCP-VM] unhandled MMIO %s pc=0x%llx ipa=0x%llx w=%u esr=0x%llx\n",
                            is_write ? "W" : "R", (unsigned long long)pc, (unsigned long long)ipa,
                            width, (unsigned long long)esr);
                }
                return -EIO;
            }
            if (!is_write && rt != 31U) {
                if (width == 4U) val &= 0xffffffffULL;
                (void)hv_vcpu_set_reg(vm->vcpu, (hv_reg_t)(HV_REG_X0 + rt), val);
            }
            if (do_wb && wb_rn != 31U) {
                (void)hv_vcpu_set_reg(vm->vcpu, (hv_reg_t)(HV_REG_X0 + wb_rn), wb_new_base);
            }
            (void)hv_vcpu_set_reg(vm->vcpu, HV_REG_PC, pc + 4ULL);
            continue;
        }

        if (vm->trace) {
            fprintf(stderr, "[DCP-VM] unexpected exit ec=0x%x pc=0x%llx ipa=0x%llx esr=0x%llx\n",
                    ec, (unsigned long long)pc, (unsigned long long)ipa, (unsigned long long)esr);
        }
        return -EIO;
    }
    return -ETIMEDOUT;
}

/* ==================== Mach-O Loader & RTKit Patchbay Setup ==================== */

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

static void find_iboot_display_target(const char *fw_dir, char out_name[32]) {
    snprintf(out_name, 32, "DispTarget52");
    if (!fw_dir || !fw_dir[0]) return;
    char path[PATH_MAX];
    snprintf(path, sizeof(path), "%s/Firmware/all_flash/iBoot.d16.RELEASE.im4p", fw_dir);
    size_t len = 0U;
    uint8_t *ib = vphone_fw_load_raw_or_im4p(path, &len);
    if (!ib) return;
    const char marker[] = "dcp/iop-dcp-nub\0DispTarget";
    const size_t mlen = sizeof(marker) - 1U;
    for (size_t i = 0U; i + mlen + 4U <= len; i++) {
        if (memcmp(ib + i, marker, mlen) == 0) {
            size_t dstart = i + mlen;
            size_t dend = dstart;
            while (dend < len && dend < dstart + 4U && ib[dend] >= '0' && ib[dend] <= '9') dend++;
            if (dend > dstart && dend < len && ib[dend] == 0) {
                snprintf(out_name, 32, "DispTarget%.*s", (int)(dend - dstart), (const char *)(ib + dstart));
            }
            break;
        }
    }
    free(ib);
}

/* ==================== Lifecycle: Create & Pre-Boot Unmodified iphone14d1ydcp.im4p ==================== */

vphone_t8110_dcp_vm_t *vphone_t8110_dcp_vm_create(
    const char *fw_dir,
    const uint8_t *shared_ram_ro,
    uint64_t dram_base,
    uint64_t dram_size,
    bool trace,
    char *err_buf,
    size_t err_cap)
{
    if (!fw_dir || !fw_dir[0] || !shared_ram_ro || dram_size == 0ULL) {
        set_err(err_buf, err_cap, "invalid DCP VM arguments");
        return NULL;
    }
    char dcp_path[PATH_MAX];
    snprintf(dcp_path, sizeof(dcp_path), "%s/Firmware/dcp/iphone14d1ydcp.im4p", fw_dir);
    size_t raw_len = 0U;
    uint8_t *raw = vphone_fw_load_raw_or_im4p(dcp_path, &raw_len);
    if (!raw || raw_len < sizeof(struct mach_header_64)) {
        free(raw);
        set_err(err_buf, err_cap, "failed to load Firmware/dcp/iphone14d1ydcp.im4p");
        return NULL;
    }

    const struct mach_header_64 *mh = (const struct mach_header_64 *)raw;
    if (mh->magic != MH_MAGIC_64 || mh->cputype != CPU_TYPE_ARM64 || mh->filetype != MH_PRELOAD) {
        free(raw);
        set_err(err_buf, err_cap, "iphone14d1ydcp.im4p is not an ARM64 MH_PRELOAD image");
        return NULL;
    }

    uint64_t text_base = UINT64_MAX;
    size_t code_bytes = 0U, total_mem = 0U, entry_off = 0U;
    size_t patchbay_off = 0U, patchbay_sz = 0U;
    bool has_entry = false;

    size_t cmd_off = sizeof(*mh);
    for (uint32_t i = 0U; i < mh->ncmds && cmd_off + sizeof(struct load_command) <= raw_len; i++) {
        const struct load_command *lc = (const struct load_command *)(raw + cmd_off);
        if (lc->cmdsize == 0U || cmd_off + lc->cmdsize > raw_len) break;
        if (lc->cmd == LC_SEGMENT_64 && lc->cmdsize >= sizeof(struct segment_command_64)) {
            const struct segment_command_64 *sc = (const struct segment_command_64 *)lc;
            if (sc->vmsize > 0U && sc->fileoff + sc->filesize <= raw_len) {
                if (text_base == UINT64_MAX) {
                    text_base = sc->vmaddr;
                    code_bytes = (size_t)sc->vmsize;
                }
                if (sc->vmaddr >= text_base && (size_t)(sc->vmaddr - text_base) == total_mem) {
                    const struct section_64 *sects = (const struct section_64 *)(raw + cmd_off + sizeof(*sc));
                    for (uint32_t s = 0U; s < sc->nsects; s++) {
                        if (strncmp(sects[s].sectname, "_rtk_patchbay", 16) == 0) {
                            patchbay_off = (size_t)(sects[s].addr - text_base);
                            patchbay_sz = (size_t)sects[s].size;
                        }
                    }
                    total_mem += (size_t)sc->filesize;
                }
            }
        } else if (lc->cmd == LC_UNIXTHREAD && lc->cmdsize >= 16U + 33U * 8U) {
            uint64_t pc = rd64_le(raw + cmd_off + 16U + 32U * 8U);
            if (text_base != UINT64_MAX && pc >= text_base) {
                entry_off = (size_t)(pc - text_base);
                has_entry = true;
            }
        }
        cmd_off += lc->cmdsize;
    }

    if (text_base == UINT64_MAX || code_bytes == 0U || total_mem <= code_bytes ||
        patchbay_sz == 0U || !has_entry) {
        free(raw);
        set_err(err_buf, err_cap, "malformed iphone14d1ydcp.im4p segments or _rtk_patchbay");
        return NULL;
    }

    /* Assemble contiguous image buffer */
    uint8_t *img = calloc(1U, total_mem);
    if (!img) { free(raw); set_err(err_buf, err_cap, "out of memory"); return NULL; }
    cmd_off = sizeof(*mh);
    size_t cursor = 0U;
    for (uint32_t i = 0U; i < mh->ncmds && cmd_off + sizeof(struct load_command) <= raw_len; i++) {
        const struct load_command *lc = (const struct load_command *)(raw + cmd_off);
        if (lc->cmd == LC_SEGMENT_64 && lc->cmdsize >= sizeof(struct segment_command_64)) {
            const struct segment_command_64 *sc = (const struct segment_command_64 *)lc;
            if (sc->vmsize > 0U && sc->fileoff + sc->filesize <= raw_len && cursor + sc->filesize <= total_mem) {
                memcpy(img + cursor, raw + sc->fileoff, (size_t)sc->filesize);
                cursor += (size_t)sc->filesize;
            }
        }
        cmd_off += lc->cmdsize;
    }
    free(raw);

    size_t dspt_off = 0U, rhb1_off = 0U, rhs1_off = 0U;
    uint32_t dspt_sz = 0U, rhb1_sz = 0U, rhs1_sz = 0U;
    if (!find_rtk_param(img + patchbay_off, patchbay_sz, "dspT", &dspt_off, &dspt_sz) || dspt_sz < 16U ||
        !find_rtk_param(img + patchbay_off, patchbay_sz, "RHB1", &rhb1_off, &rhb1_sz) || rhb1_sz != 8U ||
        !find_rtk_param(img + patchbay_off, patchbay_sz, "RHS1", &rhs1_off, &rhs1_sz) || rhs1_sz != 4U) {
        free(img);
        set_err(err_buf, err_cap, "missing dspT/RHB1/RHS1 parameters in iphone14d1ydcp.im4p");
        return NULL;
    }

    const size_t heap_size = (size_t)rd32_le(img + patchbay_off + rhs1_off);
    const size_t prefix = (size_t)((-(int64_t)code_bytes) & (int64_t)(DCP_PAGE_SIZE - 1ULL));
    const size_t exec_bytes = (prefix + code_bytes) & ~(size_t)(DCP_PAGE_SIZE - 1ULL);
    const size_t img_mapped = (prefix + total_mem + (size_t)DCP_PAGE_SIZE - 1U) & ~(size_t)(DCP_PAGE_SIZE - 1ULL);
    const size_t svc_bytes = (size_t)(3U * DCP_PAGE_SIZE + DCP_AFK_BUF_SIZE); /* report + syslog + smc + afk */
    const size_t storage_size = img_mapped + heap_size + svc_bytes;

    /* Fill only runtime iBoot data slots (dspT and RHB1); __TEXT stays 100% unmodified. */
    char target_name[32] = {0};
    find_iboot_display_target(fw_dir, target_name);
    memcpy(img + patchbay_off + dspt_off, target_name, strlen(target_name) + 1U);
    const uint64_t heap_base = DCP_ISOLATED_BASE + (uint64_t)img_mapped;
    wr64_le(img + patchbay_off + rhb1_off, heap_base);

    vphone_t8110_dcp_vm_t *vm = calloc(1U, sizeof(*vm));
    if (!vm) { free(img); set_err(err_buf, err_cap, "out of memory"); return NULL; }
    vm->trace = trace;
    vm->shared_ram_ro = shared_ram_ro;
    vm->dram_base = dram_base;
    vm->dram_size = dram_size;
    vm->prefix = prefix;
    vm->code_bytes = code_bytes;
    vm->exec_bytes = exec_bytes;
    vm->image_mem_len = total_mem;
    vm->entry_offset = entry_off;
    vm->heap_base = heap_base;
    vm->heap_size = heap_size;
    vm->report_base = heap_base + heap_size;
    vm->syslog_base = vm->report_base + DCP_PAGE_SIZE;
    vm->smc_base    = vm->syslog_base + DCP_PAGE_SIZE;
    vm->afk_base    = vm->smc_base + DCP_PAGE_SIZE;
    vm->storage_size = storage_size;

    vm->storage = mmap(NULL, storage_size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    vm->dma_arena = mmap(NULL, (size_t)DCP_DMA_POOL_PAGES * DCP_PAGE_SIZE, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    vm->disp0_w0 = calloc(DCP_DISP_WIN_SIZE / 4U, sizeof(uint32_t));
    vm->disp0_w1 = calloc(DCP_DISP_WIN_SIZE / 4U, sizeof(uint32_t));
    vm->text_orig = malloc(code_bytes);
    if (vm->storage == MAP_FAILED || vm->dma_arena == MAP_FAILED || !vm->disp0_w0 || !vm->disp0_w1 || !vm->text_orig) {
        free(img);
        vphone_t8110_dcp_vm_destroy(vm);
        set_err(err_buf, err_cap, "failed to allocate DCP VM storage");
        return NULL;
    }

    memcpy(vm->storage + prefix, img, total_mem);
    memcpy(vm->text_orig, img, code_bytes);
    free(img);

    /* Icestorm tuning defaults matching VPhoneIcestormTuning */
    vm->ehid3 = 0x2030001fe0ULL;
    vm->ehid4 = 0x100000000800ULL;
    vm->ehid10 = 0x3000528002788ULL;
    vm->hid8 = 0x381c109438000135ULL;
    vm->ehid20 = 0x618100ULL;
    vm->aon_ctl = 1U;
    vm->pre_llc_flush = 0x100U;
    vm->iop_fifo_mask = 0x1111U;
    for (int i = 0; i < 6; i++) vm->iop_masks[i] = 0U;
    fifo_reset(&vm->iop_in, true);
    fifo_reset(&vm->iop_out, true);
    fifo_reset(&vm->smc_in, true);
    fifo_reset(&vm->smc_out, true);
    fifo_reset(&vm->ap_a2i, true);
    fifo_reset(&vm->ap_i2a, true);

    if (hv_vm_create(NULL) != HV_SUCCESS) {
        vphone_t8110_dcp_vm_destroy(vm);
        set_err(err_buf, err_cap, "hv_vm_create failed inside --dcp-worker");
        return NULL;
    }
    vm->hv_created = true;

    if (hv_vm_map(vm->storage, DCP_ISOLATED_BASE, exec_bytes, HV_MEMORY_READ | HV_MEMORY_EXEC) != HV_SUCCESS ||
        hv_vm_map(vm->storage + exec_bytes, DCP_ISOLATED_BASE + exec_bytes, storage_size - exec_bytes,
                  HV_MEMORY_READ | HV_MEMORY_WRITE) != HV_SUCCESS) {
        vphone_t8110_dcp_vm_destroy(vm);
        set_err(err_buf, err_cap, "hv_vm_map(iphone14d1ydcp) failed");
        return NULL;
    }

    if (hv_vcpu_create(&vm->vcpu, &vm->vexit, NULL) != HV_SUCCESS) {
        vphone_t8110_dcp_vm_destroy(vm);
        set_err(err_buf, err_cap, "hv_vcpu_create failed inside --dcp-worker");
        return NULL;
    }
    vm->vcpu_created = true;

    uint64_t sctlr = 0ULL;
    (void)hv_vcpu_get_sys_reg(vm->vcpu, HV_SYS_REG_SCTLR_EL1, &sctlr);
    (void)hv_vcpu_set_sys_reg(vm->vcpu, HV_SYS_REG_SCTLR_EL1, sctlr & ~1ULL);
    (void)hv_vcpu_set_reg(vm->vcpu, HV_REG_PC, DCP_ISOLATED_BASE + prefix + entry_off);
    (void)hv_vcpu_set_reg(vm->vcpu, HV_REG_CPSR, 0x3c5ULL);

    /* Kick off iBoot pre-boot wake (IOP_PWR_STATE 0x220) and drive unmodified iphone14d1ydcp.im4p
     * through RTKit online + SMC + AFK ep 0x23 panelOn/hpd/timing/color/setMode! */
    (void)fifo_push(&vm->iop_in, 0U, (6ULL << 52) | 0x220ULL);
    int brc = dcp_vm_run_until_idle(vm, 15000U, true);
    if (brc != 0 || !vm->iboot_done || memcmp(vm->storage + prefix, vm->text_orig, code_bytes) != 0) {
        if (trace) {
            fprintf(stderr, "[DCP-VM] iBoot pre-boot failed rc=%d done=%d afk_phase=%u\n",
                    brc, vm->iboot_done ? 1 : 0, vm->afk.phase);
        }
        vphone_t8110_dcp_vm_destroy(vm);
        set_err(err_buf, err_cap, "iphone14d1ydcp.im4p iBoot pre-boot failed");
        return NULL;
    }

    /* Park cleanly at WFI after setMode completes. */
    (void)dcp_vm_run_until_idle(vm, 500U, false);

    if (trace) {
        fprintf(stderr, "[DCP-VM] READY: unmodified iphone14d1ydcp.im4p booted (changedTextPages=0, %ux%u, epmap1=0x%llx)\n",
                vm->afk.timing_words[1], vm->afk.timing_words[2], (unsigned long long)vm->real_epmap[1]);
    }
    return vm;
}

void vphone_t8110_dcp_vm_destroy(vphone_t8110_dcp_vm_t *vm) {
    if (!vm) return;
    if (vm->vcpu_created) {
        (void)hv_vcpu_destroy(vm->vcpu);
        vm->vcpu_created = false;
    }
    if (vm->hv_created) {
        (void)hv_vm_destroy();
        vm->hv_created = false;
    }
    if (vm->storage && vm->storage != MAP_FAILED) munmap(vm->storage, vm->storage_size);
    if (vm->dma_arena && vm->dma_arena != MAP_FAILED) munmap(vm->dma_arena, (size_t)DCP_DMA_POOL_PAGES * DCP_PAGE_SIZE);
    free(vm->disp0_w0);
    free(vm->disp0_w1);
    free(vm->text_orig);
    free(vm);
}

void vphone_t8110_dcp_vm_sync_dart(vphone_t8110_dcp_vm_t *vm, const vphone_t8110_dart_sync_t *sync) {
    if (!vm || !sync) return;
    bool changed = (!vm->dart_valid || memcmp(&vm->dart, sync, sizeof(*sync)) != 0);
    vm->dart = *sync;
    vm->dart_valid = true;
    if (vm->trace && changed) {
        fprintf(stderr, "[DCP-VM] DART sync: dcp(en=0x%x tcr5=0x%x ttbr5=0x%x) disp0_0(en=0x%x tcr0=0x%x ttbr0=0x%x tcr4=0x%x ttbr4=0x%x) disp0_1(en=0x%x tcr0=0x%x ttbr0=0x%x)\n",
                sync->dcp_enabled_mask, sync->dcp_tcr[5], sync->dcp_ttbr[5],
                sync->disp0_0_enabled_mask, sync->disp0_0_tcr[0], sync->disp0_0_ttbr[0],
                sync->disp0_0_tcr[4], sync->disp0_0_ttbr[4],
                sync->disp0_1_enabled_mask, sync->disp0_1_tcr[0], sync->disp0_1_ttbr[0]);
    }
}

/* ==================== AP-Side AppleASCWrapV4 Bridge -> Live iphone14d1ydcp.im4p ==================== */

uint32_t vphone_t8110_dcp_vm_irq_levels(const vphone_t8110_dcp_vm_t *vm) {
    if (!vm || (vm->ap_cpu_ctrl & 0x10U) == 0U) return 0U;
    uint32_t mask = 0U;
    if (vm->ap_a2i.enabled && vm->ap_a2i.count != 0U) mask |= (1U << 0);
    if (vm->ap_a2i.enabled && vm->ap_a2i.count == 0U) mask |= (1U << 1);
    if (vm->ap_i2a.enabled && vm->ap_i2a.count != 0U) mask |= (1U << 2);
    if (vm->ap_i2a.enabled && vm->ap_i2a.count == 0U) mask |= (1U << 3);
    return mask;
}

bool vphone_t8110_dcp_vm_is_ready(const vphone_t8110_dcp_vm_t *vm) {
    return vm != NULL && vm->iboot_done;
}

static void dcp_ap_process_a2i(vphone_t8110_dcp_vm_t *vm,
                               uint8_t *out_dma_buf, uint32_t out_dma_cap, uint32_t *inout_dma_len,
                               vphone_t8110_scanout_t *out_scanout, bool *out_has_scanout) {
    dcp_msg_t msg;
    while (fifo_pop(&vm->ap_a2i, &msg)) {
        if (vm->trace) {
            fprintf(stderr, "[DCP-AP] <- ep=0x%02x data=0x%016llx (ph=%u)\n",
                    msg.ep, (unsigned long long)msg.data, vm->ap_rtk_phase);
        }
        if (msg.ep == 0U) {
            uint32_t type = (uint32_t)(msg.data >> 52);
            uint64_t body = msg.data & ((1ULL << 52) - 1ULL);
            switch (type) {
            case 2U: { /* HELLO_REPLY -> advertise real iphone14d1ydcp.im4p EPMAP0 */
                vm->ap_rtk_phase = 1U;
                uint64_t ep0 = (8ULL << 52) | 0x1ULL; /* ep 0 */
                (void)fifo_push(&vm->ap_i2a, 0U, ep0);
                break;
            }
            case 3U: { /* PING -> PONG */
                (void)fifo_push(&vm->ap_i2a, 0U, (4ULL << 52) | body);
                break;
            }
            case 5U: { /* STARTEP */
                uint32_t ep_id = (uint32_t)((body >> 32) & 0xffU);
                if (ep_id < 64U) vm->ap_started_eps |= (1ULL << ep_id);
                if (ep_id == 0x37U && !vm->ep37_forwarded_start) {
                    vm->ep37_forwarded_start = true;
                    dcp_refresh_dart_pages_from_ap(vm);
                    (void)fifo_push(&vm->iop_in, 0U, msg.data);
                    int rrc = dcp_vm_run_until_idle(vm, 200000U, false);
                    if (rrc != 0 && vm->trace) fprintf(stderr, "[DCP-VM] start ep37 run rc=%d\n", rrc);
                    dcp_collect_dart_write_deltas(vm, out_dma_buf, out_dma_cap, inout_dma_len);
                }
                break;
            }
            case 6U: { /* IOP_PWR_STATE */
                uint16_t req = (uint16_t)(body & 0xffffU);
                if (req == 0x220U || req == 0x20U) {
                    if (vm->ap_rtk_phase == 0U && !vm->ap_hello_sent) {
                        vm->ap_hello_sent = true;
                        uint64_t h = vm->real_hello ? vm->real_hello : ((1ULL << 52) | (12ULL << 16) | 12ULL);
                        (void)fifo_push(&vm->ap_i2a, 0U, h);
                    } else {
                        vm->ap_iop_pwr = 0x20U;
                        (void)fifo_push(&vm->ap_i2a, 0U, (7ULL << 52) | 0x20ULL);
                    }
                } else {
                    vm->ap_iop_pwr = req;
                    (void)fifo_push(&vm->ap_i2a, 0U, (7ULL << 52) | (uint64_t)req);
                }
                break;
            }
            case 8U: { /* EPMAP_REPLY */
                if (vm->ap_rtk_phase == 1U) {
                    vm->ap_rtk_phase = 2U;
                    /* Advertise ep 0x37 (DCPEndpoint24) from real_epmap[1] bit 23. */
                    uint64_t ep1 = (8ULL << 52) | (1ULL << 51) | (1ULL << 32) | (1ULL << (0x37U - 0x20U));
                    (void)fifo_push(&vm->ap_i2a, 0U, ep1);
                } else if (vm->ap_rtk_phase == 2U) {
                    vm->ap_rtk_phase = 3U;
                    if (vm->ap_iop_pwr != 0x20U) {
                        vm->ap_iop_pwr = 0x20U;
                        (void)fifo_push(&vm->ap_i2a, 0U, (7ULL << 52) | 0x20ULL);
                    }
                }
                break;
            }
            case 11U: { /* AP_PWR_STATE */
                vm->ap_ap_pwr = (uint16_t)(body & 0xffffU);
                (void)fifo_push(&vm->ap_i2a, 0U, msg.data);
                break;
            }
            default:
                break;
            }
        } else if (msg.ep == 0x37U) {
            /* Forward EVERY live XNU IOMFB / AppleDCPLinkServiceSoC message straight to iphone14d1ydcp.im4p! */
            dcp_refresh_dart_pages_from_ap(vm);
            (void)fifo_push(&vm->iop_in, 0x37U, msg.data);
            int rrc = dcp_vm_run_until_idle(vm, 2000U, false);
            if (rrc != 0 && vm->trace) fprintf(stderr, "[DCP-VM] ep37 run rc=%d\n", rrc);
            dcp_collect_dart_write_deltas(vm, out_dma_buf, out_dma_cap, inout_dma_len);
        }
    }
    if (vm->has_pending_scanout && out_scanout && out_has_scanout) {
        *out_scanout = vm->pending_scanout;
        *out_has_scanout = true;
        vm->has_pending_scanout = false;
    }
}

int vphone_t8110_dcp_vm_ap_mmio(
    vphone_t8110_dcp_vm_t *vm,
    vphone_t8110_mmio_t *m,
    uint32_t *out_irq_levels,
    uint8_t *out_dma_buf,
    uint32_t out_dma_cap,
    uint32_t *out_dma_len,
    vphone_t8110_scanout_t *out_scanout,
    bool *out_has_scanout)
{
    if (!vm || !m) return -EINVAL;
    if (out_dma_len) *out_dma_len = 0U;
    if (out_has_scanout) *out_has_scanout = false;

    const uint64_t off = m->offset;
    const uint32_t width = m->width;
    const bool is_write = (m->write != 0U);
    if ((width != 4U && width != 8U) || (off & ((uint64_t)width - 1ULL)) != 0ULL) return -EINVAL;

    if (m->window_index == 1U) {
        if (off < sizeof(vm->ap_asc1_regs)) {
            uint32_t idx = (uint32_t)(off / 4ULL);
            if (is_write) vm->ap_asc1_regs[idx] = (uint32_t)m->value;
            else m->value = vm->ap_asc1_regs[idx];
        } else if (!is_write) {
            m->value = 0ULL;
        }
        if (out_irq_levels) *out_irq_levels = vphone_t8110_dcp_vm_irq_levels(vm);
        return 0;
    }

    if (off == 0x44ULL && width == 4U) {
        if (is_write) {
            uint32_t next = (uint32_t)m->value;
            vm->ap_cpu_ctrl = next;
            if ((next & 0x10U) == 0U) {
                fifo_reset(&vm->ap_a2i, true);
                fifo_reset(&vm->ap_i2a, true);
                vm->ap_rtk_phase = 0U;
                vm->ap_hello_sent = false;
                vm->ap_iop_pwr = 0U;
                vm->ap_ap_pwr = 0U;
                vm->ap_started_eps = 0ULL;
            } else if (!vm->ap_hello_sent) {
                vm->ap_a2i.enabled = true;
                vm->ap_i2a.enabled = true;
                vm->ap_hello_sent = true;
                uint64_t h = vm->real_hello ? vm->real_hello : ((1ULL << 52) | (12ULL << 16) | 12ULL);
                (void)fifo_push(&vm->ap_i2a, 0U, h);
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
        if (is_write) fifo_config(&vm->ap_a2i, (uint32_t)m->value);
        else m->value = fifo_status(&vm->ap_a2i);
    } else if (off == 0x8114ULL && width == 4U) {
        if (is_write) fifo_config(&vm->ap_i2a, (uint32_t)m->value);
        else m->value = fifo_status(&vm->ap_i2a);
    } else if (off == 0x8800ULL && width == 8U && is_write) {
        vm->ap_a2i.staged_payload = m->value;
        vm->ap_a2i.has_payload = true;
    } else if (off == 0x8808ULL && width == 8U && is_write) {
        uint8_t ep = (uint8_t)(m->value & 0xffULL);
        uint64_t payload = vm->ap_a2i.has_payload ? vm->ap_a2i.staged_payload : 0ULL;
        vm->ap_a2i.has_payload = false;
        (void)fifo_push(&vm->ap_a2i, ep, payload);
        uint32_t dlen = 0U;
        dcp_ap_process_a2i(vm, out_dma_buf, out_dma_cap, &dlen, out_scanout, out_has_scanout);
        if (out_dma_len) *out_dma_len = dlen;
    } else if (off == 0x8830ULL && width == 8U && !is_write) {
        if (vm->ap_i2a.enabled && vm->ap_i2a.count > 0U) {
            vm->ap_i2a.reading = true;
            m->value = vm->ap_i2a.entries[vm->ap_i2a.head].data;
        } else {
            m->value = 0ULL;
        }
    } else if (off == 0x8838ULL && width == 8U && !is_write) {
        dcp_msg_t msg = {0};
        uint32_t pre_status = fifo_status(&vm->ap_i2a);
        if (vm->ap_i2a.reading && fifo_pop(&vm->ap_i2a, &msg)) {
            vm->ap_i2a.reading = false;
            m->value = ((uint64_t)pre_status << 32) | (uint64_t)msg.ep;
        } else {
            vm->ap_i2a.reading = false;
            m->value = ((uint64_t)pre_status << 32);
        }
    } else if (off >= 0x8150ULL && off < 0x8150ULL + sizeof(vm->ap_aux_regs) && width == 4U) {
        uint32_t idx = (uint32_t)((off - 0x8150ULL) / 4ULL);
        if (is_write) vm->ap_aux_regs[idx] = (uint32_t)m->value; else m->value = vm->ap_aux_regs[idx];
    } else if (!is_write) {
        m->value = 0ULL;
    }

    vm->ap_irq_levels = vphone_t8110_dcp_vm_irq_levels(vm);
    if (out_irq_levels) *out_irq_levels = vm->ap_irq_levels;
    return 0;
}

int vphone_t8110_dcp_vm_poll(
    vphone_t8110_dcp_vm_t *vm,
    uint32_t *out_irq_levels,
    uint8_t *out_dma_buf,
    uint32_t out_dma_cap,
    uint32_t *out_dma_len,
    vphone_t8110_scanout_t *out_scanout,
    bool *out_has_scanout)
{
    if (!vm) return -EINVAL;
    if (out_dma_len) *out_dma_len = 0U;
    if (out_has_scanout) *out_has_scanout = false;
    dcp_refresh_dart_pages_from_ap(vm);
    /* Deliver queued APT M3 VMBX TSQ swap completions asynchronously on poll ticks
     * (never inside synchronous AP MMIO doorbells) so DCP retires each swap cleanly. */
    if (vm->m3_pending_tsq_count > 0U && !vm->m3_irq_pending && dcp_iop_can_recv(vm, 0x10015U)) {
        uint32_t tag = vm->m3_pending_tsq_tags[vm->m3_pending_tsq_head];
        vm->m3_pending_tsq_head = (vm->m3_pending_tsq_head + 1U) & 15U;
        vm->m3_pending_tsq_count--;
        if (vm->trace) fprintf(stderr, "[DCP-VM] M3 VMBX TSQ complete tag=%u swaps=%u\n", tag, vm->next_swap_id);
        dcp_m3_emit_tsq_complete(vm, tag);
    }
    /* Once display is active (first hardware swap committed), pace subsequent swaps at 60 Hz VSYNC
     * by asserting disp0 VBLANK/frame-complete IRQ (0x10002, 0x45860 bit 10) every 16.67 ms. */
    if (vm->next_swap_id >= 1U && !vm->disp_irq_pending && dcp_iop_can_recv(vm, 0x10002U)) {
        uint64_t now_ns = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        if (now_ns - vm->last_vsync_ns >= 16666667ULL) {
            vm->last_vsync_ns = now_ns;
            vm->disp_irq_status |= (1U << 3) | (1U << 10) | (1U << 20);
            vm->disp_irq_pending = true;
        }
    }
    uint32_t pre_ev = dcp_iop_next_event(vm, vm->next_swap_id == 0U);
    int rrc = (pre_ev != 0U) ? dcp_vm_run_until_idle(vm, 50U, false) : 0;
    if (rrc != 0 && vm->trace) fprintf(stderr, "[DCP-VM] poll run rc=%d\n", rrc);
    uint32_t dlen = 0U;
    dcp_collect_dart_write_deltas(vm, out_dma_buf, out_dma_cap, &dlen);
    if (out_dma_len) *out_dma_len = dlen;
    if (vm->has_pending_scanout && out_scanout && out_has_scanout) {
        *out_scanout = vm->pending_scanout;
        *out_has_scanout = true;
        vm->has_pending_scanout = false;
    }
    vm->ap_irq_levels = vphone_t8110_dcp_vm_irq_levels(vm);
    if (out_irq_levels) *out_irq_levels = vm->ap_irq_levels;
    return 0;
}
