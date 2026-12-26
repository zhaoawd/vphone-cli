/*
 * OpenHV (OHV) — Guest-EL2 GXF (GL2/GL0) SPTM/TXM Translator & Shadow TTBR0_EL2 Engine
 *
 * Implements Full-SIP hardware-accelerated execution of Apple's unmodified
 * sptm.t8110.release + txm.iphoneos.release + kernelcache.release.iphone14 +
 * arm64e EL0 userland on Apple Silicon Hypervisor.framework (Guest EL2 VHE):
 *   1. Post-OpenAVB (.handoff 0x0017_0000 -> msr s3_6_c15_c15_7, xzr) static
 *      binary rewriter converting GXF opcodes (genter, gexit, guarded eret,
 *      TXM svc/eret/gxf_at, VBAR_GL2 vectors), TTBR0/SCTLR/EXC banking, TLBI
 *      cave stubs, and S3_*_c15_* accesses into 16-bit SMC traps.
 *   2. Runtime GL2 (EL2h) <-> GL0 (EL2t) <-> XNU (EL2h) <-> User (EL0t) state
 *      machine and S3_*_c15_* / Fast-IPI register emulation.
 *   3. SPRR 4-bit nibble -> ARMv8 Stage-1 {AP[2:1], PXN, UXN} Shadow TTBR0_EL2
 *      page-table synchronizer + Shadow CodeCopy (EL0 SPRR_PERM_EL0 -> SCXTNUM_EL0)
 *      + XNU sleh_synchronous el0_ec0_hook fallback.
 */

#include "qemu/osdep.h"
#include "qemu/error-report.h"
#include "hw/core/cpu.h"
#include "system/ohv.h"

#include <Hypervisor/Hypervisor.h>
#include <libkern/OSCacheControl.h>
#include <mach/mach_time.h>
#include <pthread.h>

#define OHV_PAGE_SZ           0x4000ULL
#define OHV_PTE_PA_MASK       0x0000ffffffffc000ULL
#define OHV_TTBR_PA_MASK      0x0000ffffffffffc0ULL
#define SCTLR_SPAN_BIT        (1ULL << 23)
#define SCTLR_TSCXT_BIT       (1ULL << 20)
#define SCTLR_EPAN_BIT        (1ULL << 57)

/*
 * 16-bit SMC encoding:
 *   0x0000         : PSCI (handled in ohv-all.c)
 *   0x2000..0x21FF : Control-flow, TTBR0/SCTLR, VBAR_GL2, & TXM SVC traps
 *                    (corresponds to op1=1, dir=0, crm=0..1 in S3_c15 space;
 *                     any real S3_1_c15_c{0,1}_* write stays on hardware EC=0x18!)
 *   All other imm16: (op1[15:13] | dir[12] | crm[11:8] | op2[7:5] | rt[4:0])
 */
#define OHV_SMC_IS_CTRL(imm)  (((imm) >= 0x2000U) && ((imm) < 0x2200U))

#define OHV_SMC_GENTER_BASE   0x2010U /* 0x2010..0x202F: genter #imm5 */
#define OHV_SMC_GEXIT         0x2030U /* 0x00201400 */
#define OHV_SMC_GUARDED_ERET  0x2031U /* eret in SPTM-rx */
#define OHV_SMC_TXM_SVC0      0x2032U /* svc #0 in TXM */
#define OHV_SMC_TXM_ERET      0x2033U /* eret in TXM */
#define OHV_SMC_EL0_EC0_HOOK  0x2038U /* XNU sleh_synchronous EC==0 hook */
#define OHV_SMC_SPTM_PRINTF   0x2039U /* SPTM console_puts / _env_panic hook */
#define OHV_SMC_GXF_AT_BASE   0x2040U /* 0x2040..0x205F: 0x00201440|rt in TXM */
#define OHV_SMC_VBAR_GL_BASE  0x2070U /* 0x2070..0x207F: VBAR_GL2 vector slots 0..15 */
#define OHV_SMC_TTBR0_R_BASE  0x2080U /* 0x2080..0x209F: MRS Xt, TTBR0_EL1 */
#define OHV_SMC_TTBR0_W_BASE  0x20A0U /* 0x20A0..0x20BF: MSR TTBR0_EL1, Xt */
#define OHV_SMC_SCTLR_R_BASE  0x20C0U /* 0x20C0..0x20DF: MRS Xt, SCTLR_EL1/EL2 */
#define OHV_SMC_SCTLR_W_BASE  0x20E0U /* 0x20E0..0x20FF: MSR SCTLR_EL1/EL2, Xt */

/* Guarded-mode banked EL2 exception register reads/writes inside SPTM-rx (0x2100..0x21DF) */
/* reg_idx 0..4 = SPSR, ELR, ESR, FAR, VBAR; sub = (reg_idx * 2 + is_write) * 32 + rt */
#define OHV_SMC_EXC_BASE      0x2100U /* 0x2100..0x223F (320 slots) */
#define OHV_SMC_ESC_S3_BASE   0x2240U /* 0x2240..0x22FF (192 escaped S3_c15 slots) */
#define OHV_SMC_ESC_EL2_BASE  0x2300U /* 0x2300..0x237F (128 escaped cold *_EL2 slots) */
#define OHV_SMC_TTBR1_R_BASE   0x2380U /* 0x2380..0x239F: MRS Xt, TTBR1_EL1/EL2 */
#define OHV_SMC_TTBR1_W_BASE   0x23A0U /* 0x23A0..0x23BF: MSR TTBR1_EL1/EL2, Xt */
#define OHV_SMC_CNTV_TVAL_BASE 0x23C0U /* 0x23C0..0x23DF: MSR CNTV_TVAL_EL0, Xt */
#define OHV_SMC_TLBI_BASE      0x23E0U /* 0x23E0..0x23FF: TLBI *, Xt inside SPTM-rx */
#undef  OHV_SMC_IS_CTRL
#define OHV_SMC_IS_CTRL(imm)   (((imm) >= 0x2000U) && ((imm) < 0x2400U))

static inline uint32_t make_smc(uint16_t imm16)
{
    /* HVC #imm16: traps cleanly from Guest EL1h (SPTM/XNU) and EL1t (TXM GL0) with EC=0x16 */
    return 0xd4000002U | ((uint32_t)imm16 << 5);
}

static inline uint16_t encode_s3_c15(uint32_t insn)
{
    uint32_t dir = (insn >> 21) & 1U;
    uint32_t op1 = (insn >> 16) & 7U;
    uint32_t crm = (insn >> 8)  & 0xfU;
    uint32_t op2 = (insn >> 5)  & 7U;
    uint32_t rt  = insn & 0x1fU;
    return (uint16_t)((op1 << 13) | (dir << 12) | (crm << 8) | (op2 << 5) | rt);
}

static OHVBootImages   g_imgs;
static bool            g_has_direct_boot;
static bool            g_rewritten;
static int             g_ohv_trace = -1;
static pthread_mutex_t g_sptm_lock = PTHREAD_MUTEX_INITIALIZER;

static inline bool ohv_trace_on(void)
{
    if (unlikely(g_ohv_trace < 0)) {
        const char *e = getenv("OHV_TRACE");
        g_ohv_trace = (e && e[0] && e[0] != '0') ? 1 : 0;
    }
    return g_ohv_trace != 0;
}

/* VBAR_GL2 saved original first instruction for slots 0..15 */
static uint32_t        g_vbar_gl_orig[16];
static bool            g_vbar_gl_hooked[16];

/* Escaped S3_c15 instructions whose 16-bit encoding collided with 0x0000 or 0x2000..0x237F */
static uint32_t        g_escaped_s3[192];
static uint32_t        g_escaped_s3_cnt;

/* Escaped cold *_EL2 instructions (HCR_EL2, CPTR_EL2, VTTBR_EL2, HACR_EL2, etc.) */
static uint32_t        g_escaped_el2[128];
static uint32_t        g_escaped_el2_cnt;

/* Optional XNU sleh_synchronous EL0 EC==0 hook offsets & SPTM printf hook */
static uint64_t        g_el0_ec0_hook_va;
static uint64_t        g_el0_ec0_fallback_va;
static uint64_t        g_el0_ec0_ret_va;
static uint64_t        g_ml_sign_state_va;
static uint64_t        g_sptm_printf_adrp_rel;
static uint32_t        g_sptm_printf_buf_off;

/* ==================== SPRR -> ARMv8 Shadow TTBR0_EL2 Pool ==================== */

/*
 * Arena layout inside g_imgs.shadow_hva (512 MiB @ 0x9_0000_0000):
 *   [0 .. 256 MiB)   : 16,384 Shadow L1/L2/L3 16 KiB page tables
 *   [256 .. 512 MiB) : 16,384 Shadow CodeCopy 16 KiB pages (EL0 SPRR_PERM_EL0 -> SCXTNUM_EL0)
 */
#define SH_MAX_PT_PAGES    16384U
#define SH_HASH_BUCKETS    32768U
#define SH_MAX_CODE_PAGES  16384U
#define SH_CODE_OFFSET     ((uint64_t)SH_MAX_PT_PAGES * OHV_PAGE_SZ)

typedef struct {
    uint64_t guest_pa;
    uint64_t eff_key;
    uint8_t  level;
    bool     used;
    bool     snap_valid;
} ShadowPTMeta;

typedef struct {
    uint64_t guest_code_pa;
    uint64_t copy_ipa;
} ShadowCodeMeta;

static ShadowPTMeta    g_sh_meta[SH_MAX_PT_PAGES];
static int32_t         g_sh_hash[SH_HASH_BUCKETS];
static uint64_t      (*g_sh_last_guest)[2048];
static uint32_t        g_sh_pt_count;
static ShadowCodeMeta  g_sh_code[SH_MAX_CODE_PAGES];
static uint32_t        g_sh_code_count;
static pthread_mutex_t g_sh_lock = PTHREAD_MUTEX_INITIALIZER;

static inline bool valid_dram_pa(uint64_t pa, size_t len)
{
    return g_has_direct_boot &&
           pa >= g_imgs.dram_base &&
           len <= g_imgs.dram_size &&
           (pa - g_imgs.dram_base) <= g_imgs.dram_size - len;
}

static inline uint8_t *dram_ptr(uint64_t pa)
{
    return g_imgs.dram_hva + (pa - g_imgs.dram_base);
}

static inline uint64_t get_gpr(hv_vcpu_t vcpu, unsigned rt)
{
    if (rt >= 31U) {
        return 0ULL;
    }
    uint64_t v = 0;
    hv_vcpu_get_reg(vcpu, (hv_reg_t)(HV_REG_X0 + rt), &v);
    return v;
}

static inline void set_gpr(hv_vcpu_t vcpu, unsigned rt, uint64_t v)
{
    if (rt < 31U) {
        hv_vcpu_set_reg(vcpu, (hv_reg_t)(HV_REG_X0 + rt), v);
    }
}

static inline uint32_t pte_sprr_idx(uint64_t pte)
{
    return (uint32_t)(((pte >> 4) & 0xcULL) | ((pte >> 53) & 0x3ULL));
}

static inline uint64_t decode_sprr_perm_bits(uint32_t n0, uint32_t n1)
{
    if (n0 != 0U) {
        if (n0 == 0x7U || n0 == 0xdU) {
            return (1ULL << 6) | (1ULL << 53); /* EL0 RWX, PXN=1 */
        }
        uint32_t p0 = (n0 & 0x3U) ? (n0 & 0x3U) : ((n0 >> 2) & 0x3U);
        if (p0 == 3U) return (1ULL << 6) | (1ULL << 54) | (1ULL << 53); /* EL0 RW, NX */
        if (p0 == 1U) return (3ULL << 6) | (1ULL << 53);                /* EL0 RX, PXN=1 */
        return (3ULL << 6) | (1ULL << 54) | (1ULL << 53);               /* EL0 RO, NX */
    }
    if (n1 != 0U) {
        uint32_t hi1 = (n1 >> 2) & 0x3U, lo1 = n1 & 0x3U;
        if ((hi1 == 3U && lo1 == 1U) || (hi1 == 1U && lo1 == 3U)) {
            return (1ULL << 54); /* EL2 RWX */
        }
        uint32_t p1 = hi1 ? hi1 : lo1;
        if (p1 == 3U) return (1ULL << 54) | (1ULL << 53);               /* EL2 RW, NX */
        if (p1 == 1U) return (2ULL << 6) | (1ULL << 54);                /* EL2 RX */
        return (2ULL << 6) | (1ULL << 54) | (1ULL << 53);               /* EL2 RO, NX */
    }
    return ~0ULL;
}

static inline uint64_t decode_ttbr1_sprr_perm_bits(uint32_t idx, uint64_t s1)
{
    /*
     * On t8110, SPTM populates TTBR1_EL1 with 4-bit SPRR indices shared by
     * GL1 (SPTM, hi1), EL1 (XNU, lo1), and GL0 (TXM, s0_gl0 = 0x8004000c8080).
     * Across all 16 indices RW ({1,3,4,7}) and RX ({0,8,10}) are strictly
     * disjoint (W^X preserved) and UXN=1, AP[1]=0 isolates TTBR1 from EL0.
     */
    const uint64_t s0_gl0 = 0x8004000c8080ULL;
    uint32_t n1  = (uint32_t)((s1 >> (idx * 4U)) & 0xfULL);
    uint32_t hi1 = (n1 >> 2) & 0x3U;
    uint32_t lo1 = n1 & 0x3U;
    uint32_t gl0 = (uint32_t)(((s0_gl0 >> (idx * 4U)) >> 2) & 0x3U);

    bool has_rw = (hi1 == 3U) || (lo1 == 3U) || (gl0 == 3U);
    bool has_rx = (hi1 == 1U) || (lo1 == 1U) || (gl0 == 1U);
    bool has_ro = (hi1 == 2U) || (lo1 == 2U) || (gl0 == 2U);

    if (has_rw && has_rx) {
        return (1ULL << 54);                              /* EL1 RWX, UXN=1 */
    }
    if (has_rw) {
        return (1ULL << 54) | (1ULL << 53);               /* EL1 RW, PXN=1, UXN=1 */
    }
    if (has_rx) {
        return (2ULL << 6) | (1ULL << 54);                /* EL1 RO+X, PXN=0, UXN=1 */
    }
    if (has_ro) {
        return (2ULL << 6) | (1ULL << 54) | (1ULL << 53); /* EL1 RO, PXN=1, UXN=1 */
    }
    return ~0ULL;
}

static inline uint64_t sprr_eff_key(uint64_t s0, uint64_t s1, bool is_ttbr1)
{
    uint64_t k = (s0 * 0x9e3779b97f4a7c15ULL) ^ ((s1 << 1) | (s1 >> 63));
    return is_ttbr1 ? (k ^ 0x54544252315f5348ULL) : k;
}

/*
 * Check if an EL0 RX page contains MRS Xt, S3_6_c15_c1_5 (0xd53ef1a0|rt)
 * or A15 FEAT_SSBS accesses (unsupported on M4/M5 hosts); if so, allocate an
 * immutable Shadow CodeCopy leaving guest DRAM untouched for CS!
 */
static uint64_t maybe_shadow_code_copy_locked(uint64_t guest_pa)
{
    if (!valid_dram_pa(guest_pa, OHV_PAGE_SZ) || !g_imgs.shadow_hva) {
        return guest_pa;
    }
    for (uint32_t i = 0; i < g_sh_code_count; i++) {
        if (g_sh_code[i].guest_code_pa == guest_pa) {
            return g_sh_code[i].copy_ipa;
        }
    }
    const uint32_t *src = (const uint32_t *)dram_ptr(guest_pa);
    bool needs_copy = false;
    for (uint32_t w = 0; w < (OHV_PAGE_SZ / 4U); w++) {
        uint32_t iw = src[w];
        if ((iw & 0xffffffe0U) == 0xd53ef1a0U ||
            (iw & 0xffffffe0U) == 0xd53b42c0U ||
            (iw & 0xffffffe0U) == 0xd51b42c0U ||
            (iw & 0xfffff0ffU) == 0xd503405fU) {
            needs_copy = true;
            break;
        }
    }
    if (!needs_copy || g_sh_code_count >= SH_MAX_CODE_PAGES) {
        return guest_pa;
    }
    uint32_t slot = g_sh_code_count++;
    uint64_t off = SH_CODE_OFFSET + (uint64_t)slot * OHV_PAGE_SZ;
    if (off + OHV_PAGE_SZ > g_imgs.shadow_size) {
        g_sh_code_count--;
        return guest_pa;
    }
    uint32_t *dst = (uint32_t *)(g_imgs.shadow_hva + off);
    memcpy(dst, src, OHV_PAGE_SZ);
    for (uint32_t w = 0; w < (OHV_PAGE_SZ / 4U); w++) {
        uint32_t iw = dst[w];
        if ((iw & 0xffffffe0U) == 0xd53ef1a0U) {
            dst[w] = 0xd53bd0e0U | (iw & 0x1fU); /* MRS Xt, SCXTNUM_EL0 */
        } else if ((iw & 0xffffffe0U) == 0xd53b42c0U) {
            dst[w] = 0xd2800000U | (iw & 0x1fU); /* MRS SSBS -> MOV Xt, #0 */
        } else if ((iw & 0xffffffe0U) == 0xd51b42c0U ||
                   (iw & 0xfffff0ffU) == 0xd503405fU) {
            dst[w] = 0xd503201fU;                /* MSR SSBS -> NOP */
        }
    }
    sys_icache_invalidate(dst, OHV_PAGE_SZ);
    uint64_t copy_ipa = g_imgs.shadow_ipa_base + off;
    g_sh_code[slot].guest_code_pa = guest_pa;
    g_sh_code[slot].copy_ipa = copy_ipa;
    return copy_ipa;
}

static inline uint32_t shadow_hash_slot(uint64_t gpa, uint64_t ekey, uint8_t level)
{
    /* Root tables with T0SZ=31..28 can be sub-page aligned (0x40..0x800 bytes), so hash gpa >> 6! */
    uint64_t h = ((gpa >> 6) * 0x9e3779b97f4a7c15ULL) ^ ekey ^ ((uint64_t)level << 40);
    return (uint32_t)((h ^ (h >> 17)) & (SH_HASH_BUCKETS - 1U));
}

static uint32_t shadow_find_or_alloc_locked(uint64_t gpa, uint64_t ekey, uint8_t level)
{
    uint32_t hslot = shadow_hash_slot(gpa, ekey, level);
    for (uint32_t probe = 0; probe < SH_HASH_BUCKETS; probe++) {
        uint32_t b = (hslot + probe) & (SH_HASH_BUCKETS - 1U);
        int32_t idx = g_sh_hash[b];
        if (idx < 0) {
            break;
        }
        const ShadowPTMeta *m = &g_sh_meta[idx];
        if (m->used && m->guest_pa == gpa && m->eff_key == ekey && m->level == level) {
            return (uint32_t)idx;
        }
    }
    if (g_sh_pt_count >= SH_MAX_PT_PAGES) {
        /* Recycle pool cleanly on exhaustion */
        memset(g_sh_meta, 0, sizeof(g_sh_meta));
        memset(g_sh_hash, 0xff, sizeof(g_sh_hash));
        g_sh_pt_count = 0;
    }
    uint32_t idx = g_sh_pt_count++;
    memset(g_imgs.shadow_hva + (uint64_t)idx * OHV_PAGE_SZ, 0, OHV_PAGE_SZ);
    g_sh_meta[idx] = (ShadowPTMeta){
        .guest_pa = gpa,
        .eff_key = ekey,
        .level = level,
        .used = true,
        .snap_valid = false,
    };
    uint32_t ins = shadow_hash_slot(gpa, ekey, level);
    for (uint32_t probe = 0; probe < SH_HASH_BUCKETS; probe++) {
        uint32_t b = (ins + probe) & (SH_HASH_BUCKETS - 1U);
        if (g_sh_hash[b] < 0) {
            g_sh_hash[b] = (int32_t)idx;
            break;
        }
    }
    return idx;
}

static inline bool sprr_is_active(const OHVGXFState *gxf)
{
    return (gxf->sprr_config & 1ULL) != 0ULL;
}

static uint64_t shadow_sync_level_locked(uint64_t guest_tbl_pa, int lvl,
                                         uint32_t max_entries, uint64_t ekey,
                                         const uint64_t lut[16], bool is_ttbr1,
                                         bool *out_changed)
{
    if (max_entries == 0U || max_entries > 2048U) {
        max_entries = 2048U;
    }
    size_t tbl_bytes = (size_t)max_entries * sizeof(uint64_t);
    if (!valid_dram_pa(guest_tbl_pa, tbl_bytes) || !g_imgs.shadow_hva) {
        return 0ULL;
    }
    uint32_t idx = shadow_find_or_alloc_locked(guest_tbl_pa, ekey, (uint8_t)lvl);
    const uint64_t *g_tbl = (const uint64_t *)dram_ptr(guest_tbl_pa);
    uint64_t *s_tbl = (uint64_t *)(g_imgs.shadow_hva + (uint64_t)idx * OHV_PAGE_SZ);
    uint64_t s_ipa = g_imgs.shadow_ipa_base + (uint64_t)idx * OHV_PAGE_SZ;

    if (lvl == 3) {
        size_t cmp_bytes = (size_t)max_entries * sizeof(uint64_t);
        if (g_sh_last_guest && g_sh_meta[idx].snap_valid &&
            memcmp(g_tbl, g_sh_last_guest[idx], cmp_bytes) == 0) {
            return s_ipa;
        }
        bool changed = false;
        for (uint32_t i3 = 0; i3 < max_entries; i3++) {
            uint64_t e3 = g_tbl[i3];
            if ((e3 & 3ULL) != 3ULL) {
                if (s_tbl[i3] != 0ULL) {
                    s_tbl[i3] = 0ULL;
                    changed = true;
                }
                continue;
            }
            uint64_t p = lut[pte_sprr_idx(e3)];
            uint64_t ns = 0ULL;
            if (p != ~0ULL) {
                ns = (e3 & ~((3ULL << 6) | (3ULL << 53))) | p;
                /* Lower EL0 RX pages containing MRS S3_6_c15_c1_5 / SSBS via CodeCopy */
                if (!is_ttbr1 &&
                    (ns & ((3ULL << 6) | (3ULL << 53))) == ((3ULL << 6) | (1ULL << 53))) {
                    uint64_t orig_pa = ns & OHV_PTE_PA_MASK;
                    uint64_t copy_pa = maybe_shadow_code_copy_locked(orig_pa);
                    if (copy_pa != orig_pa) {
                        ns = (ns & ~OHV_PTE_PA_MASK) | copy_pa;
                    }
                }
            }
            if (s_tbl[i3] != ns) {
                s_tbl[i3] = ns;
                changed = true;
            }
        }
        if (g_sh_last_guest) {
            memcpy(g_sh_last_guest[idx], g_tbl, cmp_bytes);
            g_sh_meta[idx].snap_valid = true;
        }
        if (changed && out_changed) {
            *out_changed = true;
        }
        return s_ipa;
    }

    for (uint32_t i = 0; i < max_entries; i++) {
        uint64_t e = g_tbl[i];
        if ((e & 1ULL) == 0ULL) {
            if (s_tbl[i] != 0ULL) {
                s_tbl[i] = 0ULL;
                if (out_changed) {
                    *out_changed = true;
                }
            }
            continue;
        }
        if (lvl == 2 && (e & 3ULL) == 1ULL) {
            /* 32 MiB L2 block leaf */
            uint64_t p = lut[pte_sprr_idx(e)];
            uint64_t ns = (p == ~0ULL) ? 0ULL : ((e & ~((3ULL << 6) | (3ULL << 53))) | p);
            if (s_tbl[i] != ns) {
                s_tbl[i] = ns;
                if (out_changed) {
                    *out_changed = true;
                }
            }
            continue;
        }
        if ((e & 3ULL) != 3ULL) {
            if (s_tbl[i] != 0ULL) {
                s_tbl[i] = 0ULL;
                if (out_changed) {
                    *out_changed = true;
                }
            }
            continue;
        }
        uint64_t child_gpa = e & OHV_PTE_PA_MASK;
        uint64_t child_s_ipa = shadow_sync_level_locked(child_gpa, lvl + 1, 2048U,
                                                        ekey, lut, is_ttbr1, out_changed);
        uint64_t new_e = child_s_ipa
            ? ((e & ~OHV_PTE_PA_MASK & ~(0x1fULL << 59)) | child_s_ipa)
            : 0ULL;
        if (s_tbl[i] != new_e) {
            s_tbl[i] = new_e;
            if (out_changed) {
                *out_changed = true;
            }
        }
    }
    return s_ipa;
}

static uint64_t shadow_sync_tree_locked(uint64_t guest_root_pa, int start_lvl,
                                        uint32_t root_entries, uint64_t s0, uint64_t s1,
                                        bool is_ttbr1, bool *out_changed)
{
    if (root_entries == 0U || root_entries > 2048U) {
        root_entries = 2048U;
    }
    if (!valid_dram_pa(guest_root_pa, (size_t)root_entries * sizeof(uint64_t)) || !g_imgs.shadow_hva) {
        return 0ULL;
    }
    uint64_t lut[16];
    for (uint32_t i = 0; i < 16U; i++) {
        lut[i] = is_ttbr1
            ? decode_ttbr1_sprr_perm_bits(i, s1)
            : decode_sprr_perm_bits((uint32_t)((s0 >> (i * 4U)) & 0xfULL),
                                    (uint32_t)((s1 >> (i * 4U)) & 0xfULL));
    }
    uint64_t ekey = sprr_eff_key(is_ttbr1 ? 0ULL : s0, s1, is_ttbr1);
    bool changed = false;
    uint64_t sr = shadow_sync_level_locked(guest_root_pa, start_lvl, root_entries,
                                           ekey, lut, is_ttbr1, &changed);
    __asm__ volatile("dsb ishst" ::: "memory");
    if (out_changed) {
        *out_changed = changed;
    }
    return sr;
}

static inline void tcr_walk_params(hv_vcpu_t vcpu, bool is_ttbr1,
                                   int *out_start_lvl, uint32_t *out_root_entries)
{
    uint64_t tcr = 0;
    hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_TCR_EL1, &tcr);
    int tsz = (int)(is_ttbr1 ? ((tcr >> 16) & 0x3fULL) : (tcr & 0x3fULL));
    int vabits = 64 - tsz;
    int lvl = 2;
    if (vabits > 47) {
        lvl = 0;
    } else if (vabits > 36) {
        lvl = 1;
    } else if (vabits > 25) {
        lvl = 2;
    } else {
        lvl = 3;
    }
    int shift = 14 + (3 - lvl) * 11;
    int bits = vabits - shift;
    if (bits < 1) {
        bits = 1;
    }
    if (bits > 11) {
        bits = 11;
    }
    *out_start_lvl = lvl;
    *out_root_entries = 1U << bits;
}

static void sync_active_ttbr1_ex(hv_vcpu_t vcpu, OHVGXFState *gxf,
                                 bool force_resync, bool *out_changed)
{
    if (out_changed) {
        *out_changed = false;
    }
    uint64_t v = gxf->guest_ttbr1;
    uint64_t root = v & OHV_TTBR_PA_MASK;
    uint64_t asid = v & 0xffff000000000000ULL;
    uint64_t sct = 0;
    hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_SCTLR_EL1, &sct);

    int start_lvl = 1;
    uint32_t root_entries = 16U;
    tcr_walk_params(vcpu, true, &start_lvl, &root_entries);
    if ((sct & 1ULL) && sprr_is_active(gxf) &&
        valid_dram_pa(root, (size_t)root_entries * sizeof(uint64_t))) {
        if (!force_resync && root == gxf->active_shadow_ttbr1_guest_l1 &&
            gxf->active_shadow_ttbr1_root_pa != 0ULL) {
            hv_vcpu_set_sys_reg(vcpu, HV_SYS_REG_TTBR1_EL1,
                                asid | gxf->active_shadow_ttbr1_root_pa);
            return;
        }
        bool changed = false;
        uint64_t s1 = gxf->normal_sprr_perm_el1 ? gxf->normal_sprr_perm_el1 : gxf->sprr_perm_el1;
        pthread_mutex_lock(&g_sh_lock);
        uint64_t sr = shadow_sync_tree_locked(root, start_lvl, root_entries, 0ULL, s1, true, &changed);
        pthread_mutex_unlock(&g_sh_lock);
        if (sr != 0ULL) {
            bool root_switched = (sr != gxf->active_shadow_ttbr1_root_pa);
            gxf->active_shadow_ttbr1_guest_l1 = root;
            gxf->active_shadow_ttbr1_root_pa = sr;
            hv_vcpu_set_sys_reg(vcpu, HV_SYS_REG_TTBR1_EL1, asid | sr);
            if (changed || root_switched) {
                if (__builtin_available(macOS 27.0, *)) {
                    (void)hv_vcpu_invalidate_tlb(vcpu, HV_TLBI_OP_VMALLE1IS, 0ULL);
                }
            }
            if (out_changed) {
                *out_changed = changed || root_switched;
            }
            return;
        }
    }

    gxf->active_shadow_ttbr1_guest_l1 = 0ULL;
    gxf->active_shadow_ttbr1_root_pa = 0ULL;
    hv_vcpu_set_sys_reg(vcpu, HV_SYS_REG_TTBR1_EL1, v);
}

static inline void sync_active_ttbr1(hv_vcpu_t vcpu, OHVGXFState *gxf, bool force_resync)
{
    sync_active_ttbr1_ex(vcpu, gxf, force_resync, NULL);
}

static void sync_active_ttbr0_ex(hv_vcpu_t vcpu, OHVGXFState *gxf,
                                 bool force_resync, bool *out_changed)
{
    if (out_changed) {
        *out_changed = false;
    }
    uint64_t v = gxf->guest_ttbr0;
    uint64_t root = v & OHV_TTBR_PA_MASK;
    uint64_t asid = v & 0xffff000000000000ULL;
    uint64_t sct = 0;
    hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_SCTLR_EL1, &sct);

    int start_lvl = 2;
    uint32_t root_entries = 2048U;
    tcr_walk_params(vcpu, false, &start_lvl, &root_entries);
    if ((sct & 1ULL) && sprr_is_active(gxf) && gxf->genter_cnt > 0 &&
        valid_dram_pa(root, (size_t)root_entries * sizeof(uint64_t)) &&
        !(asid == 0ULL && root < g_imgs.top_of_kdata_pa)) {
        if (!force_resync && root == gxf->active_shadow_guest_l1 && gxf->active_shadow_root_pa != 0ULL) {
            hv_vcpu_set_sys_reg(vcpu, HV_SYS_REG_TTBR0_EL1, asid | gxf->active_shadow_root_pa);
            return;
        }
        bool changed = false;
        pthread_mutex_lock(&g_sh_lock);
        uint64_t sr = shadow_sync_tree_locked(root, start_lvl, root_entries,
                                              gxf->normal_sprr_perm_el0,
                                              gxf->normal_sprr_perm_el1, false, &changed);
        pthread_mutex_unlock(&g_sh_lock);
        if (sr != 0ULL) {
            bool root_switched = (sr != gxf->active_shadow_root_pa);
            gxf->active_shadow_guest_l1 = root;
            gxf->active_shadow_root_pa = sr;
            hv_vcpu_set_sys_reg(vcpu, HV_SYS_REG_TTBR0_EL1, asid | sr);
            if (changed || root_switched) {
                if (__builtin_available(macOS 27.0, *)) {
                    (void)hv_vcpu_invalidate_tlb(vcpu, HV_TLBI_OP_VMALLE1IS, 0ULL);
                }
            }
            if (out_changed) {
                *out_changed = changed || root_switched;
            }
            return;
        }
    }

    gxf->active_shadow_guest_l1 = 0ULL;
    gxf->active_shadow_root_pa = 0ULL;
    hv_vcpu_set_sys_reg(vcpu, HV_SYS_REG_TTBR0_EL1, v);
}

static inline void sync_active_ttbr0(hv_vcpu_t vcpu, OHVGXFState *gxf, bool force_resync)
{
    sync_active_ttbr0_ex(vcpu, gxf, force_resync, NULL);
}

static inline void sync_scxtnum_el0(hv_vcpu_t vcpu, const OHVGXFState *gxf)
{
    uint64_t s0 = gxf->guarded ? gxf->sprr_perm_el0 : gxf->normal_sprr_perm_el0;
    if (__builtin_available(macOS 15.2, *)) {
        hv_vcpu_set_sys_reg(vcpu, HV_SYS_REG_SCXTNUM_EL0, s0);
    }
}

/* ==================== Static Binary Rewriter (Post-OpenAVB Handoff) ==================== */

enum {
    RW_SPTM = 1U << 0,
    RW_TXM  = 1U << 1,
    RW_KC   = 1U << 2,
};

static uint32_t rd32_le(const uint8_t *p, size_t off)
{
    uint32_t v = 0;
    memcpy(&v, p + off, 4);
    return v;
}

static void wr32_le(uint8_t *p, size_t off, uint32_t v)
{
    memcpy(p + off, &v, 4);
}

/* Locate XNU sleh_synchronous EL0 EC==0 hook in BootKC-rx (pattern from vphone_hv_fw.c) */
static void find_and_install_el0_ec0_hook(uint8_t *kc_rx, size_t kc_rx_sz, uint64_t kc_rx_va)
{
    size_t hook_off = 0, fb_hook = 0;
    for (size_t o = 0x30; o + 0x20 <= kc_rx_sz; o += 4) {
        uint32_t w = rd32_le(kc_rx, o);
        uint32_t w1 = rd32_le(kc_rx, o + 4);
        /* BL unknown_ec_handler followed by BRK #1 (0xd4200020) or preceded by EC compares */
        if ((w & 0xfc000000U) != 0x94000000U) {
            continue;
        }
        bool m2 = false, m2c = false, m6 = false;
        if (w1 == 0xd4200020U) {
            for (size_t b = 4; b <= 64 && b <= o; b += 4) {
                uint32_t pk = rd32_le(kc_rx, o - b);
                if (pk == 0x528000c0U) m6 = true;
                if (pk == 0x52800040U) m2 = true;
                if (pk == 0x52800042U) m2c = true;
            }
        } else {
            for (size_t b = 4; b <= 0x28 && b <= o; b += 4) {
                uint32_t pw = rd32_le(kc_rx, o - b);
                if ((pw & 0xfffffc1fU) == 0x7100081fU) m2 = true;
                if ((pw & 0xfffffc1fU) == 0x7100b01fU) m2c = true;
                if ((pw & 0xfffffc1fU) == 0x7100181fU) m6 = true;
            }
        }
        if (m6 && m2 && m2c) {
            hook_off = o;
            break;
        } else if (!fb_hook && m2 && m2c) {
            fb_hook = o;
        }
    }
    if (!hook_off) {
        hook_off = fb_hook;
    }
    if (!hook_off) {
        return;
    }

    size_t lo = (hook_off > 0x400) ? (hook_off - 0x400) : 0;
    uint64_t sign_va = 0, ret_va = 0;
    for (size_t o = hook_off; o >= lo + 12; o -= 4) {
        uint32_t w0 = rd32_le(kc_rx, o - 12);
        uint32_t w1 = rd32_le(kc_rx, o - 8);
        uint32_t w2 = rd32_le(kc_rx, o - 4);
        if (w0 == 0x91001021U && (w1 & 0xffc003ffU) == 0xf9000001U &&
            (w2 & 0xfc000000U) == 0x94000000U) {
            size_t sbo = o - 4;
            int32_t simm = (int32_t)(w2 << 6) >> 6;
            sign_va = (uint64_t)((int64_t)(kc_rx_va + sbo) + (int64_t)simm * 4);
            for (size_t ep = sbo + 4; ep < hook_off && ep <= sbo + 0x80; ep += 4) {
                uint32_t rw = rd32_le(kc_rx, ep);
                if (rw == 0xd65f0fffU || rw == 0xd65f03c0U) {
                    for (size_t k = ep; k > sbo + 4 && ep - k <= 64; k -= 4) {
                        if ((rd32_le(kc_rx, k - 4) & 0xfc000000U) == 0x94000000U) {
                            ret_va = kc_rx_va + k;
                            break;
                        }
                    }
                    if (!ret_va) {
                        ret_va = kc_rx_va + ep;
                    }
                    break;
                }
            }
            break;
        }
    }

    if (sign_va && ret_va) {
        uint32_t orig_bl = rd32_le(kc_rx, hook_off);
        int64_t bl_off = (int64_t)((int32_t)(orig_bl << 6) >> 6) * 4;
        g_el0_ec0_hook_va = kc_rx_va + hook_off;
        g_el0_ec0_fallback_va = (uint64_t)((int64_t)g_el0_ec0_hook_va + bl_off);
        g_ml_sign_state_va = sign_va;
        g_el0_ec0_ret_va = ret_va;
        wr32_le(kc_rx, hook_off, make_smc(OHV_SMC_EL0_EC0_HOOK));
    }
}

static uint32_t rewrite_exec_span(uint8_t *buf, size_t len, uint32_t mode)
{
    uint32_t patched = 0;

    for (size_t off = 0; off + 4 <= len; off += 4) {
        uint32_t w = rd32_le(buf, off);
        uint32_t nw = 0;
        unsigned rt = w & 0x1fU;

        /* 1. GXF opcodes */
        if ((w & 0xffffffe0U) == 0x00201420U) {
            nw = make_smc((uint16_t)(OHV_SMC_GENTER_BASE + rt));
        } else if ((mode & RW_SPTM) && w == 0x00201400U) {
            nw = make_smc(OHV_SMC_GEXIT);
        } else if ((mode & RW_SPTM) && w == 0xd69f03e0U) {
            nw = make_smc(OHV_SMC_GUARDED_ERET);
        } else if ((mode & RW_TXM) && w == 0xd4000001U) {
            nw = make_smc(OHV_SMC_TXM_SVC0);
        } else if ((mode & RW_TXM) && w == 0xd69f03e0U) {
            nw = make_smc(OHV_SMC_TXM_ERET);
        } else if ((mode & RW_TXM) && (w & 0xffffffe0U) == 0x00201440U) {
            nw = make_smc((uint16_t)(OHV_SMC_GXF_AT_BASE + rt));
        } else if (w == 0x00201462U) {
            nw = 0xd503201fU; /* NOP */
        }
        /*
         * 2. Timer & zero-trap lowers:
         *    - XNU on t8110 natively uses CNTV_*_EL0 for its scheduler/setPop timer
         *      and writes 2 (ENABLE=0, IMASK=1) to CNTP_CTL_EL0 solely to disable
         *      the physical timer. Never alias CNTP_*_EL0 onto CNTV_*_EL0!
         *    - Trap MSR CNTV_TVAL_EL0, Xt via OHV_SMC_CNTV_TVAL_BASE so setPop()
         *      updates CNTV_CVAL_EL0 and immediately unmasks Hypervisor.framework's
         *      vtimer without waiting for a periodic kick.
         */
        else if ((w & 0xffffffe0U) == 0xd53cfac0U ||
                 (w & 0xffffffe0U) == 0xd53be020U ||
                 (w & 0xffffffe0U) == 0xd53be0a0U) {
            nw = 0xd53be040U | rt; /* S3_4_c15_c10_6 / CNTPCT_EL0 / CNTPCTSS_EL0 -> MRS Xt, CNTVCT_EL0 */
        } else if ((w & 0xffffffe0U) == 0xd51be200U ||
                   (w & 0xffffffe0U) == 0xd51be220U ||
                   (w & 0xffffffe0U) == 0xd51be240U) {
            nw = 0xd503201fU; /* MSR CNTP_{TVAL,CTL,CVAL}_EL0, Xt -> NOP */
        } else if ((w & 0xffffffe0U) == 0xd53be220U) {
            nw = 0xd2800040U | rt; /* MRS Xt, CNTP_CTL_EL0 -> MOVZ Xt, #2 (IMASK=1, ENABLE=0) */
        } else if ((w & 0xffffffe0U) == 0xd53be200U ||
                   (w & 0xffffffe0U) == 0xd53be240U) {
            nw = 0xd2800000U | rt; /* MRS Xt, CNTP_{TVAL,CVAL}_EL0 -> MOVZ Xt, #0 */
        } else if ((w & 0xffffffe0U) == 0xd51be300U) {
            nw = make_smc((uint16_t)(OHV_SMC_CNTV_TVAL_BASE + rt));
        } else if ((w & 0xffffffe0U) == 0xd51bd0e0U || (w & 0xffffffe0U) == 0xd518d0e0U) {
            nw = 0xd503201fU; /* Protect SCXTNUM_EL0 (SPRR0) and SCXTNUM_EL1 (TPIDR_EL2) */
        } else if ((w & 0xffffffe0U) == 0xd53cd040U) {
            nw = 0xd538d0e0U | rt; /* MRS Xt, TPIDR_EL2 -> MRS Xt, SCXTNUM_EL1 (zero-exit!) */
        } else if ((w & 0xffffffe0U) == 0xd51cd040U) {
            nw = 0xd518d0e0U | rt; /* MSR TPIDR_EL2, Xt -> MSR SCXTNUM_EL1, Xt (zero-exit!) */
        } else if ((w & 0xffffffe0U) == 0xd53ef1a0U) {
            nw = 0xd53bd0e0U | rt; /* MRS Xt, SPRR_PERM_EL0 -> MRS Xt, SCXTNUM_EL0 (zero-exit!) */
        } else if ((w & 0xffffffe0U) == 0xd53b42c0U) {
            nw = 0xd2800000U | rt; /* MRS SSBS -> MOV Xt, #0 */
        } else if ((w & 0xffffffe0U) == 0xd51b42c0U || (w & 0xfffff0ffU) == 0xd503405fU) {
            nw = 0xd503201fU; /* MSR SSBS -> NOP */
        } else if ((w & 0xffffffe0U) == 0xd50b7380U || (w & 0xffffffe0U) == 0xd50b73a0U ||
                   (w & 0xffffffe0U) == 0xd50b73c0U || (w & 0xffffffe0U) == 0xd50b73e0U) {
            nw = 0xd503201fU; /* SPECRES RCTX -> NOP */
        } else if ((w & 0xffffffe0U) == 0xd5384260U) {
            nw = 0xd2a00800U | rt; /* MRS Xt, PAN -> MOVZ Xt, #(1<<22) */
        } else if (w == 0xd500409fU || w == 0xd500419fU || (w & 0xffffffe0U) == 0xd5184260U) {
            nw = 0xd503201fU; /* MSR PAN -> NOP */
        }
        /* 3. TTBR0, TTBR1, & SCTLR intercepts for Shadow TTBR0_EL1 / Shadow TTBR1_EL1 & virtualized SPAN/TSCXT */
        else if ((w & 0xffffffe0U) == 0xd5382000U || (w & 0xffffffe0U) == 0xd53c2000U) {
            nw = make_smc((uint16_t)(OHV_SMC_TTBR0_R_BASE + rt));
        } else if ((w & 0xffffffe0U) == 0xd5182000U || (w & 0xffffffe0U) == 0xd51c2000U) {
            nw = make_smc((uint16_t)(OHV_SMC_TTBR0_W_BASE + rt));
        } else if ((w & 0xffffffe0U) == 0xd5382020U || (w & 0xffffffe0U) == 0xd53c2020U) {
            nw = make_smc((uint16_t)(OHV_SMC_TTBR1_R_BASE + rt));
        } else if ((w & 0xffffffe0U) == 0xd5182020U || (w & 0xffffffe0U) == 0xd51c2020U) {
            nw = make_smc((uint16_t)(OHV_SMC_TTBR1_W_BASE + rt));
        } else if ((w & 0xffffffe0U) == 0xd5381000U || (w & 0xffffffe0U) == 0xd53c1000U) {
            nw = make_smc((uint16_t)(OHV_SMC_SCTLR_R_BASE + rt));
        } else if ((w & 0xffffffe0U) == 0xd5181000U || (w & 0xffffffe0U) == 0xd51c1000U) {
            nw = make_smc((uint16_t)(OHV_SMC_SCTLR_W_BASE + rt));
        } else if ((mode & RW_SPTM) &&
                   ((w & 0xfff8f000U) == 0xd5088000U || (w & 0xfff8f000U) == 0xd50c8000U)) {
            nw = make_smc((uint16_t)(OHV_SMC_TLBI_BASE + rt));
        }
        /* 4. Banked EL2/EL1 exception regs inside SPTM-rx (SPSR=0, ELR=1, ESR=2, FAR=3, VBAR=4) */
        else if (mode & RW_SPTM) {
            int exc_idx = -1;
            bool is_wr = false;
            uint32_t m = w & 0xffffffe0U;
            if      (m == 0xd5384000U || m == 0xd53c4000U) { exc_idx = 0; is_wr = false; }
            else if (m == 0xd5184000U || m == 0xd51c4000U) { exc_idx = 0; is_wr = true;  }
            else if (m == 0xd5384020U || m == 0xd53c4020U) { exc_idx = 1; is_wr = false; }
            else if (m == 0xd5184020U || m == 0xd51c4020U) { exc_idx = 1; is_wr = true;  }
            else if (m == 0xd5385200U || m == 0xd53c5200U) { exc_idx = 2; is_wr = false; }
            else if (m == 0xd5185200U || m == 0xd51c5200U) { exc_idx = 2; is_wr = true;  }
            else if (m == 0xd5386000U || m == 0xd53c6000U) { exc_idx = 3; is_wr = false; }
            else if (m == 0xd5186000U || m == 0xd51c6000U) { exc_idx = 3; is_wr = true;  }
            else if (m == 0xd538c000U || m == 0xd53cc000U) { exc_idx = 4; is_wr = false; }
            else if (m == 0xd518c000U || m == 0xd51cc000U) { exc_idx = 4; is_wr = true;  }

            if (exc_idx >= 0) {
                uint16_t sub = (uint16_t)(((unsigned)exc_idx * 2U + (is_wr ? 1U : 0U)) * 32U + rt);
                nw = make_smc((uint16_t)(OHV_SMC_EXC_BASE + sub));
            }
        }

        /* 5. All remaining S3_<op1>_c15_c<crm>_<op2> MSR/MRS (100% coverage via escape table) */
        if (nw == 0 && (w & 0xffd0f000U) == 0xd510f000U) {
            uint16_t code = encode_s3_c15(w);
            if (code != 0U && !OHV_SMC_IS_CTRL(code)) {
                nw = make_smc(code);
            } else {
                uint32_t slot = UINT32_MAX;
                for (uint32_t e = 0; e < g_escaped_s3_cnt; e++) {
                    if (g_escaped_s3[e] == w) {
                        slot = e;
                        break;
                    }
                }
                if (slot == UINT32_MAX && g_escaped_s3_cnt < ARRAY_SIZE(g_escaped_s3)) {
                    slot = g_escaped_s3_cnt++;
                    g_escaped_s3[slot] = w;
                }
                if (slot < ARRAY_SIZE(g_escaped_s3)) {
                    nw = make_smc((uint16_t)(OHV_SMC_ESC_S3_BASE + slot));
                }
            }
        }

        /* 6. All remaining cold *_EL2 system register accesses (op0=3, op1=4, crn!=15) */
        if (nw == 0 && (w & 0xffd80000U) == 0xd5180000U &&
            ((w >> 16) & 7U) == 4U && ((w >> 12) & 0xfU) != 15U) {
            uint32_t slot = UINT32_MAX;
            for (uint32_t e = 0; e < g_escaped_el2_cnt; e++) {
                if (g_escaped_el2[e] == w) {
                    slot = e;
                    break;
                }
            }
            if (slot == UINT32_MAX && g_escaped_el2_cnt < ARRAY_SIZE(g_escaped_el2)) {
                slot = g_escaped_el2_cnt++;
                g_escaped_el2[slot] = w;
            }
            if (slot < ARRAY_SIZE(g_escaped_el2)) {
                nw = make_smc((uint16_t)(OHV_SMC_ESC_EL2_BASE + slot));
            }
        }

        if (nw != 0 && nw != w) {
            wr32_le(buf, off, nw);
            patched++;
        }
    }

    /* Hook SPTM VBAR_GL2 (+0x5c000, 16 slots at +0x80 stride) AFTER rewriting so orig[slot] holds post-rewrite insn */
    if ((mode & RW_SPTM) && len >= 0x5c800) {
        for (uint32_t slot = 0; slot < 16U; slot++) {
            size_t voff = 0x5c000 + (size_t)slot * 0x80U;
            uint32_t orig = rd32_le(buf, voff);
            uint32_t hook = make_smc((uint16_t)(OHV_SMC_VBAR_GL_BASE + slot));
            if (orig != 0U && orig != hook) {
                g_vbar_gl_orig[slot] = orig;
                g_vbar_gl_hooked[slot] = true;
                wr32_le(buf, voff, hook);
                patched++;
            }
        }
    }

    sys_icache_invalidate(buf, len);
    return patched;
}

/*
 * Dynamic single-vCPU tolerance for ApplePMGR::enableCPUComplex(complex, enable):
 * When XNU runs with cpus=1 (1 active cluster), AppleT8110PMGR::start still calls
 * enableCPUComplex(1, true). Redirect the `cmp w1, w9; b.hs .cold_panic` guard to
 * the function's own `ldp x29, x30, [sp, #32] ... retab` epilogue so complex >=
 * _cpuComplexCount returns cleanly as a no-op.
 */
static uint32_t relax_pmgr_enable_cpu_complex_guard(uint8_t *kc_rx, size_t len)
{
    uint32_t hits = 0;
    for (size_t o = 0; o + 0x200 <= len; o += 4) {
        if (rd32_le(kc_rx, o + 0)  == 0xa9bd57f6U && /* stp x22, x21, [sp, #-48]! */
            rd32_le(kc_rx, o + 4)  == 0xa9014ff4U && /* stp x20, x19, [sp, #16]   */
            rd32_le(kc_rx, o + 8)  == 0xa9027bfdU && /* stp x29, x30, [sp, #32]   */
            rd32_le(kc_rx, o + 12) == 0x910083fdU && /* add x29, sp, #32          */
            (rd32_le(kc_rx, o + 16) & 0xffc003ffU) == 0x91400008U &&
            (rd32_le(kc_rx, o + 20) & 0xffc003ffU) == 0xb9400109U &&
            rd32_le(kc_rx, o + 24) == 0x6b09003fU && /* cmp w1, w9                */
            (rd32_le(kc_rx, o + 28) & 0xff00001fU) == 0x54000002U) { /* b.hs      */
            size_t bhs_off = o + 28;
            for (size_t eo = bhs_off + 32; eo + 16 <= o + 0x200; eo += 4) {
                if (rd32_le(kc_rx, eo + 0)  == 0xa9427bfdU &&
                    rd32_le(kc_rx, eo + 4)  == 0xa9414ff4U &&
                    rd32_le(kc_rx, eo + 8)  == 0xa8c357f6U &&
                    rd32_le(kc_rx, eo + 12) == 0xd65f0fffU) {
                    uint32_t imm19 = (uint32_t)(((eo - bhs_off) >> 2) & 0x7ffffU);
                    wr32_le(kc_rx, bhs_off, 0x54000002U | (imm19 << 5));
                    hits++;
                    break;
                }
            }
        }
    }
    return hits;
}

static void run_post_handoff_rewriter_once(void)
{
    pthread_mutex_lock(&g_sptm_lock);
    if (g_rewritten || !g_has_direct_boot) {
        pthread_mutex_unlock(&g_sptm_lock);
        return;
    }

    uint32_t n_sptm = 0, n_txm = 0, n_kc_rx = 0, n_kc_bx = 0;
    if (valid_dram_pa(g_imgs.sptm_rx_pa, g_imgs.sptm_rx_size)) {
        uint8_t *sptm_rx = dram_ptr(g_imgs.sptm_rx_pa);
        n_sptm = rewrite_exec_span(sptm_rx, g_imgs.sptm_rx_size, RW_SPTM);
        /* Hook SPTM console_puts (adrp x8, ...; ldrb w8, [x8, #imm]; tbz w8, #0, ...; ldrb w8, [sp, #8/#16]) */
        for (size_t o = 0; o + 20 <= g_imgs.sptm_rx_size; o += 4) {
            uint32_t w0 = rd32_le(sptm_rx, o);
            uint32_t w1 = rd32_le(sptm_rx, o + 4);
            uint32_t w2 = rd32_le(sptm_rx, o + 8);
            uint32_t w3 = rd32_le(sptm_rx, o + 12);
            if ((w0 & 0x9f00001fU) == 0x90000008U &&
                (w1 & 0xffc003ffU) == 0x39400108U &&
                (w2 & 0xfff8001fU) == 0x36000008U &&
                (w3 & 0xffc003ffU) == 0x394003e8U) {
                int64_t imm21 = ((int64_t)((w0 >> 5) & 0x7ffffU) << 2) | ((w0 >> 29) & 3U);
                if (imm21 & (1LL << 20)) {
                    imm21 -= (1LL << 21);
                }
                g_sptm_printf_adrp_rel = (uint64_t)((int64_t)(o & ~0xfffULL) + (imm21 << 12));
                g_sptm_printf_buf_off = (w3 >> 10) & 0xfffU;
                wr32_le(sptm_rx, o, make_smc(OHV_SMC_SPTM_PRINTF));
                sys_icache_invalidate(sptm_rx + o, 4);
                break;
            }
        }
    }
    if (valid_dram_pa(g_imgs.txm_rx_pa, g_imgs.txm_rx_size)) {
        n_txm = rewrite_exec_span(dram_ptr(g_imgs.txm_rx_pa), g_imgs.txm_rx_size, RW_TXM);
    }
    if (valid_dram_pa(g_imgs.kc_text_exec_pa, g_imgs.kc_text_exec_size)) {
        uint8_t *kc_rx = dram_ptr(g_imgs.kc_text_exec_pa);
        n_kc_rx = rewrite_exec_span(kc_rx, g_imgs.kc_text_exec_size, RW_KC);
        n_kc_rx += relax_pmgr_enable_cpu_complex_guard(kc_rx, g_imgs.kc_text_exec_size);
        find_and_install_el0_ec0_hook(kc_rx, g_imgs.kc_text_exec_size, g_imgs.kc_text_exec_va);
        sys_icache_invalidate(kc_rx, g_imgs.kc_text_exec_size);
    }
    if (valid_dram_pa(g_imgs.kc_boot_exec_pa, g_imgs.kc_boot_exec_size)) {
        n_kc_bx = rewrite_exec_span(dram_ptr(g_imgs.kc_boot_exec_pa), g_imgs.kc_boot_exec_size, RW_KC);
    }

    __asm__ volatile("dsb ish" ::: "memory");
    g_rewritten = true;
    fprintf(stderr,
            "[OHV-SPTM] Static Guest-EL2 binary translation complete: "
            "SPTM=%u TXM=%u KC-rx=%u KC-bx=%u (el0_ec0_hook=0x%llx)\n",
            n_sptm, n_txm, n_kc_rx, n_kc_bx,
            (unsigned long long)g_el0_ec0_hook_va);
    pthread_mutex_unlock(&g_sptm_lock);
}

/* ==================== Runtime S3_*_c15_* & GXF State Machine ==================== */

static inline bool is_sprr_el0_reg(uint32_t op1, uint32_t crm, uint32_t op2)
{
    return (op1 == 6U && crm == 1U && op2 == 5U);
}

static inline bool is_sprr_el1_reg(uint32_t op1, uint32_t crm, uint32_t op2)
{
    /* Note: S3_4_c15_c2_3 on t8110 is CTRR_A_LWR_EL1, NOT SPRR_PERM_EL1! */
    return (op1 == 6U && crm == 1U && op2 == 6U);
}

static void handle_s3_c15(CPUState *cpu, hv_vcpu_t vcpu, OHVGXFState *gxf,
                          bool is_read, unsigned rt, uint32_t op1, uint32_t crm, uint32_t op2)
{
    /*
     * Apple T8110 Fast IPI (verified against 24A437 sleh_fiq & cpu_signal_internal):
     *   S3_5_c15_c0_0: IPI_RR_LOCAL_EL1  (WO: send local cluster Fast IPI)
     *   S3_5_c15_c0_1: IPI_RR_GLOBAL_EL1 (WO: send global cluster Fast IPI)
     *   S3_5_c15_c1_1: IPI_SR_EL1        (RW1C: BIT(0) pending Fast IPI)
     */
    if (op1 == 5U && crm == 0U && (op2 == 0U || op2 == 1U)) {
        if (!is_read) {
            uint64_t val = get_gpr(vcpu, rt);
            int target;
            if (op2 == 0U) {
                target = (cpu->cpu_index & ~3) + (int)(val & 0xffULL);
            } else {
                uint32_t cluster = (uint32_t)((val >> 16) & 0xffULL);
                uint32_t core = (uint32_t)(val & 0xffULL);
                target = (cluster == 0U) ? (int)core : (4 + (int)core);
            }
            ohv_deliver_fast_ipi(target, op2 == 0U);
        } else {
            set_gpr(vcpu, rt, 0ULL);
        }
        return;
    }
    if (op1 == 5U && crm == 1U && op2 == 1U) {
        if (is_read) {
            uint64_t sr = 0;
            ohv_ack_fast_ipi(cpu->cpu_index, &sr);
            set_gpr(vcpu, rt, sr);
        } else {
            ohv_clear_fast_ipi(cpu->cpu_index, get_gpr(vcpu, rt));
        }
        return;
    }

    /* OpenAVB sptm_handoff synthetic CNTVOFF_EL2 / CNTHCTL_EL2 redirects (S3_7_c15_c15_{4,5}) */
    if (!is_read && op1 == 7U && crm == 15U && (op2 == 4U || op2 == 5U)) {
        gxf->s3_c15[op1][crm][op2] = get_gpr(vcpu, rt);
        return;
    }

    /* OpenAVB sptm_handoff guarded VA range & final barrier (S3_6_c15_c15_{5,6,7}) */
    if (!is_read && op1 == 6U && crm == 15U) {
        uint64_t val = get_gpr(vcpu, rt);
        gxf->s3_c15[op1][crm][op2] = val;
        if (op2 == 6U) {
            gxf->guarded_va_base = val;
            return;
        }
        if (op2 == 5U) {
            gxf->guarded_va_size = val;
            return;
        }
        if (op2 == 7U) {
            run_post_handoff_rewriter_once();
            return;
        }
    }

    if (op1 == 4U && crm == 10U && op2 == 6U) {
        if (is_read) {
            set_gpr(vcpu, rt, mach_absolute_time() - ohv_get_vtimer_offset());
        }
        return;
    }

    if (is_read) {
        uint64_t v = 0;
        if (op1 == 6U && crm == 8U && op2 == 0U) {
            v = gxf->guarded ? 1ULL : 0ULL; /* GXF_STATUS_EL1 */
        } else if (op1 == 6U && crm == 8U && op2 == 1U) {
            v = gxf->gxf_entry;
        } else if (op1 == 6U && crm == 8U && op2 == 2U) {
            v = gxf->gxf_pabentry;
        } else if (op1 == 6U && crm == 10U && op2 == 0U) {
            if (gxf->guarded && !gxf->in_gl0) {
                hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_SP_EL1, &v);
            } else {
                v = gxf->sp_gl;
            }
        } else if (op1 == 6U && crm == 10U && op2 == 1U) {
            v = gxf->tpidr_gl;
        } else if (op1 == 6U && crm == 10U && op2 == 2U) {
            v = gxf->vbar_gl;
        } else if (op1 == 6U && crm == 10U && op2 == 3U) {
            v = gxf->spsr_gl;
        } else if (op1 == 6U && crm == 10U && op2 == 4U) {
            v = gxf->aspsr_gl;
        } else if (op1 == 6U && crm == 10U && op2 == 5U) {
            v = gxf->esr_gl;
        } else if (op1 == 6U && crm == 10U && op2 == 6U) {
            v = gxf->elr_gl;
        } else if (op1 == 6U && crm == 10U && op2 == 7U) {
            v = gxf->far_gl;
        } else if (op1 == 6U && crm == 11U && op2 == 1U) {
            v = gxf->gl_c11_1;
        } else if (op1 == 6U && crm == 2U && op2 == 7U) {
            v = 0x4ULL; /* AMXIDR_EL1: advertise AMX v3 (bit 2) for A15 / T8110 */
        } else if (op1 == 6U && crm == 12U && op2 == 4U) {
            v = 0xdeadbeef0001ULL; /* GXF hardware ready bit 0 = 1 */
        } else if (!gxf->guarded && op1 == 4U && crm == 2U && op2 == 3U &&
                   g_has_direct_boot &&
                   gxf->s3_c15[4][2][4] <= g_imgs.dram_base + OHV_PAGE_SZ) {
            v = g_imgs.txm_pa; /* CTRR_A_LWR_EL1 covering TXM-ro..BootKC-ro..SPTM-rx */
        } else if (!gxf->guarded && op1 == 4U && crm == 2U && op2 == 4U &&
                   g_has_direct_boot &&
                   gxf->s3_c15[4][2][4] <= g_imgs.dram_base + OHV_PAGE_SZ) {
            v = (g_imgs.sptm_rx_pa + g_imgs.sptm_rx_size) - 0x1000ULL; /* CTRR_A_UPR_EL1 (+0xfff in XNU) */
        } else if (op1 == 4U && crm == 2U && op2 == 6U && gxf->s3_c15[4][2][6] == 0ULL) {
            v = gxf->s3_c15[6][3][0];
        } else if (op1 == 4U && crm == 10U && op2 == 6U) {
            v = mach_absolute_time(); /* ACNTVCT fallback */
        } else if (is_sprr_el0_reg(op1, crm, op2)) {
            v = gxf->guarded ? gxf->sprr_perm_el0 : gxf->normal_sprr_perm_el0;
        } else if (is_sprr_el1_reg(op1, crm, op2)) {
            v = gxf->guarded ? gxf->sprr_perm_el1 : gxf->normal_sprr_perm_el1;
        } else {
            v = gxf->s3_c15[op1][crm][op2];
        }
        set_gpr(vcpu, rt, v);
        return;
    }

    /* MSR write */
    uint64_t val = get_gpr(vcpu, rt);
    if (is_sprr_el0_reg(op1, crm, op2)) {
        gxf->sprr_perm_el0 = val;
        if (!gxf->guarded || val != 0x8004000c8080ULL) {
            if (gxf->normal_sprr_perm_el0 != val) {
                gxf->normal_sprr_perm_el0 = val;
                if (!gxf->guarded && gxf->active_shadow_guest_l1) {
                    sync_active_ttbr0(vcpu, gxf, true);
                }
            }
        }
        sync_scxtnum_el0(vcpu, gxf);
        return;
    }
    if (is_sprr_el1_reg(op1, crm, op2)) {
        gxf->sprr_perm_el1 = val;
        if (gxf->normal_sprr_perm_el1 != val) {
            gxf->normal_sprr_perm_el1 = val;
            if (gxf->active_shadow_ttbr1_guest_l1) {
                sync_active_ttbr1(vcpu, gxf, true);
            }
            if (!gxf->guarded && gxf->active_shadow_guest_l1) {
                sync_active_ttbr0(vcpu, gxf, true);
            }
        }
        return;
    }

    if (op1 == 6U && crm == 1U && op2 == 0U) {
        bool was_active = sprr_is_active(gxf);
        gxf->sprr_config = val;
        if (was_active != sprr_is_active(gxf)) {
            sync_active_ttbr1(vcpu, gxf, true);
            sync_active_ttbr0(vcpu, gxf, true);
        }
    } else if (op1 == 6U && crm == 1U && op2 == 2U) {
        gxf->gxf_config = val;
    } else if (op1 == 6U && crm == 8U && op2 == 1U) {
        gxf->gxf_entry = val;
    } else if (op1 == 6U && crm == 8U && op2 == 2U) {
        gxf->gxf_pabentry = val;
    } else if (op1 == 6U && crm == 10U && op2 == 0U) {
        gxf->sp_gl = val;
        if (gxf->guarded && !gxf->in_gl0) {
            hv_vcpu_set_sys_reg(vcpu, HV_SYS_REG_SP_EL1, val);
        }
    } else if (op1 == 6U && crm == 10U && op2 == 1U) {
        gxf->tpidr_gl = val;
    } else if (op1 == 6U && crm == 10U && op2 == 2U) {
        gxf->vbar_gl = val;
        if (gxf->guarded) {
            hv_vcpu_set_sys_reg(vcpu, HV_SYS_REG_VBAR_EL1, val);
        }
    } else if (op1 == 6U && crm == 10U && op2 == 3U) {
        gxf->spsr_gl = val;
    } else if (op1 == 6U && crm == 10U && op2 == 4U) {
        gxf->aspsr_gl = val;
    } else if (op1 == 6U && crm == 10U && op2 == 5U) {
        gxf->esr_gl = val;
    } else if (op1 == 6U && crm == 10U && op2 == 6U) {
        gxf->elr_gl = val;
    } else if (op1 == 6U && crm == 10U && op2 == 7U) {
        gxf->far_gl = val;
    } else if (op1 == 6U && crm == 11U && op2 == 1U) {
        gxf->gl_c11_1 = val;
    } else {
        gxf->s3_c15[op1][crm][op2] = val;
    }
}

static bool emulate_vbar_gl_first_insn(hv_vcpu_t vcpu, OHVGXFState *gxf, uint32_t slot)
{
    if (slot >= 16U || !g_vbar_gl_hooked[slot] || gxf->vbar_gl == 0ULL) {
        return false;
    }
    uint32_t w = g_vbar_gl_orig[slot];
    uint64_t sva = gxf->vbar_gl + (uint64_t)slot * 0x80ULL;

    /* Unconditional B imm26 */
    if ((w & 0xfc000000U) == 0x14000000U) {
        int64_t imm26 = (int64_t)((int32_t)(w << 6) >> 6) * 4;
        hv_vcpu_set_reg(vcpu, HV_REG_PC, (uint64_t)((int64_t)sva + imm26));
        return true;
    }
    /* ADRP Xd, label */
    if ((w & 0x9f000000U) == 0x90000000U) {
        int64_t imm21 = ((int64_t)((w >> 5) & 0x7ffffU) << 2) | ((w >> 29) & 3U);
        if (imm21 & (1LL << 20)) {
            imm21 -= (1LL << 21);
        }
        set_gpr(vcpu, w & 0x1fU, (sva & ~0xfffULL) + (uint64_t)(imm21 << 12));
        hv_vcpu_set_reg(vcpu, HV_REG_PC, sva + 4);
        return true;
    }
    /* MOVZ Xd/Wd, #imm16, LSL #shift */
    if ((w & 0x7f800000U) == 0x52800000U) {
        uint64_t val = ((uint64_t)((w >> 5) & 0xffffU)) << (((w >> 21) & 3U) * 16U);
        set_gpr(vcpu, w & 0x1fU, ((w >> 31) & 1U) ? val : (val & 0xffffffffULL));
        hv_vcpu_set_reg(vcpu, HV_REG_PC, sva + 4);
        return true;
    }
    /* Rewritten S3_c15 HVC #imm16 */
    if ((w & 0xffe0001fU) == 0xd4000002U) {
        uint16_t simm = (uint16_t)((w >> 5) & 0xffffU);
        if (!OHV_SMC_IS_CTRL(simm) && simm != 0U) {
            handle_s3_c15(current_cpu, vcpu, gxf,
                          ((simm >> 12) & 1U) != 0,
                          simm & 0x1fU,
                          (simm >> 13) & 7U,
                          (simm >> 8) & 0xfU,
                          (simm >> 5) & 7U);
        }
        hv_vcpu_set_reg(vcpu, HV_REG_PC, sva + 4);
        return true;
    }
    if (w == 0xd503201fU) {
        hv_vcpu_set_reg(vcpu, HV_REG_PC, sva + 4);
        return true;
    }
    return false;
}

static inline bool is_pt_modifying_op(uint32_t op)
{
    return (op >= 1U && op <= 15U && op != 13U) ||
           op == 21U || op == 39U || op == 42U || op == 43U || op == 44U;
}

/* Walk guest TTBR1_EL1 (16 KiB granule) to translate kernel VA -> PA */
static uint64_t walk_ttbr1_va(hv_vcpu_t vcpu, const OHVGXFState *gxf, uint64_t va)
{
    uint64_t tt1 = (gxf && gxf->guest_ttbr1) ? gxf->guest_ttbr1 : 0ULL;
    uint64_t tcr = 0;
    if (tt1 == 0ULL) {
        hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_TTBR1_EL1, &tt1);
    }
    hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_TCR_EL1, &tcr);
    int vabits = 64 - (int)((tcr >> 16) & 0x3fULL);
    if (vabits <= 14 || vabits >= 64) {
        return 0ULL;
    }
    uint64_t mva = va & ((1ULL << vabits) - 1ULL);
    int start_lvl = 3 - ((vabits - 14 + 10) / 11) + 1;
    if (start_lvl < 0) {
        start_lvl = 0;
    }
    uint64_t tbl = tt1 & OHV_TTBR_PA_MASK;
    for (int lvl = start_lvl; lvl <= 3; lvl++) {
        int shift = 14 + (3 - lvl) * 11;
        uint64_t idx = (mva >> shift) & 0x7ffULL;
        if (!valid_dram_pa(tbl + idx * 8ULL, 8)) {
            return 0ULL;
        }
        uint64_t d = 0;
        memcpy(&d, dram_ptr(tbl + idx * 8ULL), 8);
        if ((d & 1ULL) == 0ULL) {
            return 0ULL;
        }
        if (lvl == 3 || (d & 2ULL) == 0ULL) {
            uint64_t bmask = (1ULL << shift) - 1ULL;
            return (d & 0x0000fffffffff000ULL & ~bmask) | (va & bmask);
        }
        tbl = d & OHV_PTE_PA_MASK;
    }
    return 0ULL;
}

static uint64_t walk_guest_ttbr0_va(hv_vcpu_t vcpu, uint64_t guest_ttbr0, uint64_t va)
{
    uint64_t root = guest_ttbr0 & OHV_TTBR_PA_MASK;
    int start_lvl = 2;
    uint32_t root_entries = 2048U;
    tcr_walk_params(vcpu, false, &start_lvl, &root_entries);
    if (!valid_dram_pa(root, (size_t)root_entries * sizeof(uint64_t)) || (va >> 48) != 0ULL) {
        return 0ULL;
    }
    uint64_t tbl = root;
    for (int lvl = start_lvl; lvl <= 3; lvl++) {
        int shift = 14 + (3 - lvl) * 11;
        uint64_t idx = (va >> shift) & 0x7ffULL;
        uint64_t d = 0;
        memcpy(&d, dram_ptr(tbl + idx * 8ULL), 8);
        if ((d & 1ULL) == 0ULL) {
            return 0ULL;
        }
        if (lvl == 3 || (d & 2ULL) == 0ULL) {
            uint64_t bmask = (1ULL << shift) - 1ULL;
            return (d & 0x0000fffffffff000ULL & ~bmask) | (va & bmask);
        }
        tbl = d & OHV_PTE_PA_MASK;
        if (!valid_dram_pa(tbl, OHV_PAGE_SZ)) {
            return 0ULL;
        }
    }
    return 0ULL;
}

void ohv_sptm_init_vcpu(CPUState *cpu, hv_vcpu_t vcpu, OHVGXFState *gxf)
{
    (void)cpu;
    memset(gxf, 0, sizeof(*gxf));
    gxf->sprr_perm_el0 = 0x2010002030100000ULL;
    gxf->normal_sprr_perm_el0 = 0x2010002030100000ULL;
    gxf->sprr_perm_el1 = 0x2020a52a302abaf5ULL;
    gxf->normal_sprr_perm_el1 = 0x2020a52a302abaf5ULL;
    sync_scxtnum_el0(vcpu, gxf);
    if (__builtin_available(macOS 15.2, *)) {
        hv_vcpu_set_sys_reg(vcpu, HV_SYS_REG_SCXTNUM_EL1, 0ULL);
    }
}

const char *ohv_get_sptm_elog_msg(void)
{
    if (!g_has_direct_boot || g_imgs.boot_args_pa == 0ULL) {
        return NULL;
    }
    uint64_t elog_pa = g_imgs.boot_args_pa + OHV_PAGE_SZ;
    if (!valid_dram_pa(elog_pa, OHV_PAGE_SZ)) {
        return NULL;
    }
    const char *msg = (const char *)dram_ptr(elog_pa) + 0x48;
    if (msg[0] >= 0x20 && msg[0] < 0x7f) {
        return msg;
    }
    return NULL;
}

int ohv_configure_direct_boot(const OHVBootImages *imgs)
{
    if (!imgs) {
        return -1;
    }
    pthread_mutex_lock(&g_sptm_lock);
    g_imgs = *imgs;
    g_has_direct_boot = true;
    g_rewritten = false;
    memset(g_vbar_gl_orig, 0, sizeof(g_vbar_gl_orig));
    memset(g_vbar_gl_hooked, 0, sizeof(g_vbar_gl_hooked));
    memset(g_escaped_s3, 0, sizeof(g_escaped_s3));
    g_escaped_s3_cnt = 0;
    memset(g_escaped_el2, 0, sizeof(g_escaped_el2));
    g_escaped_el2_cnt = 0;
    g_el0_ec0_hook_va = 0;
    pthread_mutex_unlock(&g_sptm_lock);

    pthread_mutex_lock(&g_sh_lock);
    memset(g_sh_meta, 0, sizeof(g_sh_meta));
    memset(g_sh_hash, 0xff, sizeof(g_sh_hash));
    if (!g_sh_last_guest) {
        g_sh_last_guest = calloc(SH_MAX_PT_PAGES, OHV_PAGE_SZ);
    }
    g_sh_pt_count = 0;
    memset(g_sh_code, 0, sizeof(g_sh_code));
    g_sh_code_count = 0;
    pthread_mutex_unlock(&g_sh_lock);
    return 0;
}

void ohv_sptm_handle_sysreg(CPUState *cpu, hv_vcpu_t vcpu, OHVGXFState *gxf,
                            uint64_t syn, uint64_t pc)
{
    (void)pc;
    bool is_read = (syn & 1ULL) != 0;
    unsigned rt = (unsigned)((syn >> 5) & 0x1fULL);
    uint32_t op0 = (uint32_t)((syn >> 20) & 3ULL);
    uint32_t op1 = (uint32_t)((syn >> 14) & 7ULL);
    uint32_t crn = (uint32_t)((syn >> 10) & 0xfULL);
    uint32_t crm = (uint32_t)((syn >> 1) & 0xfULL);
    uint32_t op2 = (uint32_t)((syn >> 17) & 7ULL);

    if (op0 == 3U && crn == 15U) {
        handle_s3_c15(cpu, vcpu, gxf, is_read, rt, op1, crm, op2);
        return;
    }

    /*
     * Forward architectural EL2 / EL1 / EL0 system registers trapped under FEAT_NV2
     * (HCR_EL2, CPTR_EL2, MDCR_EL2, TCR_EL2, TTBR*_EL2, TPIDR_EL2, CNTHP_*_EL2, etc.)
     * directly to Hypervisor.framework using its architectural hv_sys_reg_t encoding.
     */
    hv_sys_reg_t sreg = (hv_sys_reg_t)((op0 << 14) | (op1 << 11) | (crn << 7) | (crm << 3) | op2);
    if (is_read) {
        uint64_t val = 0ULL;
        hv_return_t rc = hv_vcpu_get_sys_reg(vcpu, sreg, &val);
        if (rc != HV_SUCCESS) {
            val = 0ULL;
        }
        if (ohv_trace_on()) {
            fprintf(stderr, "[OHV-SYSREG] RD pc=0x%llx sreg=0x%x (S%u_%u_c%u_c%u_%u) -> 0x%llx (rc=0x%x)\n",
                    (unsigned long long)pc, (unsigned)sreg, op0, op1, crn, crm, op2,
                    (unsigned long long)val, (unsigned)rc);
        }
        set_gpr(vcpu, rt, val);
    } else {
        uint64_t val = get_gpr(vcpu, rt);
        hv_return_t rc = hv_vcpu_set_sys_reg(vcpu, sreg, val);
        if (ohv_trace_on()) {
            fprintf(stderr, "[OHV-SYSREG] WR pc=0x%llx sreg=0x%x (S%u_%u_c%u_c%u_%u) <- 0x%llx (rc=0x%x)\n",
                    (unsigned long long)pc, (unsigned)sreg, op0, op1, crn, crm, op2,
                    (unsigned long long)val, (unsigned)rc);
        }
    }
}

/*
 * Note: Under Hypervisor.framework HVC #imm16 (EC=0x16), HV_REG_PC (`pc`)
 * already points to the instruction AFTER the HVC (`hvc_site + 4`).
 */
bool ohv_handle_sptm_smc(CPUState *cpu, hv_vcpu_t vcpu, OHVGXFState *gxf,
                         uint16_t imm, uint64_t pc)
{
    /* Fast encoded S3_<op1>_c15_c<crm>_<op2> MSR/MRS */
    if (!OHV_SMC_IS_CTRL(imm)) {
        bool is_read = ((imm >> 12) & 1U) != 0;
        unsigned rt  = imm & 0x1fU;
        uint32_t op1 = (imm >> 13) & 7U;
        uint32_t crm = (imm >> 8)  & 0xfU;
        uint32_t op2 = (imm >> 5)  & 7U;
        handle_s3_c15(cpu, vcpu, gxf, is_read, rt, op1, crm, op2);
        return true;
    }

    /* 1. genter #imm5 (0x2010..0x202F) */
    if (imm >= OHV_SMC_GENTER_BASE && imm < OHV_SMC_GENTER_BASE + 32U) {
        uint32_t gimm = imm - OHV_SMC_GENTER_BASE;
        gxf->genter_cnt++;

        uint64_t x16 = (gimm == 0U) ? get_gpr(vcpu, 16) : 0ULL;
        /* Only genter #0 (XNU -> SPTM) modifies XNU/EL0 page tables; genter #4 is TXM */
        gxf->pending_pt_op = (gimm == 0U) ? 1U : 0U;
        gxf->pending_x0 = (gimm == 0U) ? get_gpr(vcpu, 0) : 0ULL;

        uint64_t cp = 0;
        hv_vcpu_get_reg(vcpu, HV_REG_CPSR, &cp);

        if (!gxf->guarded) {
            hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_SP_EL1,   &gxf->saved_sp_el2);
            hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_VBAR_EL1, &gxf->saved_vbar_el2);
            hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_ELR_EL1,  &gxf->saved_elr_el2);
            hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_SPSR_EL1, &gxf->saved_spsr_el2);
            hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_ESR_EL1,  &gxf->saved_esr_el2);
            hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_FAR_EL1,  &gxf->saved_far_el2);
            hv_vcpu_set_sys_reg(vcpu, HV_SYS_REG_SP_EL1, gxf->sp_gl);
            if (gxf->vbar_gl != 0ULL) {
                hv_vcpu_set_sys_reg(vcpu, HV_SYS_REG_VBAR_EL1, gxf->vbar_gl);
            }
        }

        gxf->guarded = true;
        gxf->in_gl0 = false;
        gxf->elr_gl = pc; /* HVC already advanced HV_REG_PC to hvc_site + 4 */
        gxf->spsr_gl = cp;
        gxf->aspsr_gl = (gxf->aspsr_gl | 1ULL) & 0xffffffffULL;
        gxf->esr_gl = (0x16ULL << 26) | gimm;
        sync_scxtnum_el0(vcpu, gxf);
        if (ohv_trace_on() && (gxf->genter_cnt <= 40 || (gxf->genter_cnt % 50000ULL) == 0)) {
            fprintf(stderr, "[OHV-TRACE] cpu=%d genter#%llu imm=%u ret_pc=0x%llx x16=0x%llx x0=0x%llx "
                    "elr1=0x%llx esr1=0x%llx far1=0x%llx -> gxf_entry=0x%llx\n",
                    cpu->cpu_index, (unsigned long long)gxf->genter_cnt, gimm,
                    (unsigned long long)pc, (unsigned long long)x16,
                    (unsigned long long)get_gpr(vcpu, 0),
                    (unsigned long long)gxf->saved_elr_el2,
                    (unsigned long long)gxf->saved_esr_el2,
                    (unsigned long long)gxf->saved_far_el2,
                    (unsigned long long)gxf->gxf_entry);
        }
        hv_vcpu_set_reg(vcpu, HV_REG_CPSR, 0x3c5ULL); /* Guest EL1h (GL1), DAIF masked */
        hv_vcpu_set_reg(vcpu, HV_REG_PC, gxf->gxf_entry);
        return true;
    }

    /* 2. gexit (0x2030) */
    if (imm == OHV_SMC_GEXIT) {
        if (gxf->guarded) {
            if (!gxf->in_gl0) {
                hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_SP_EL1, &gxf->sp_gl);
            }
            hv_vcpu_set_sys_reg(vcpu, HV_SYS_REG_SP_EL1,   gxf->saved_sp_el2);
            hv_vcpu_set_sys_reg(vcpu, HV_SYS_REG_VBAR_EL1, gxf->saved_vbar_el2);
            hv_vcpu_set_sys_reg(vcpu, HV_SYS_REG_ELR_EL1,  gxf->saved_elr_el2);
            hv_vcpu_set_sys_reg(vcpu, HV_SYS_REG_SPSR_EL1, gxf->saved_spsr_el2);
            hv_vcpu_set_sys_reg(vcpu, HV_SYS_REG_ESR_EL1,  gxf->saved_esr_el2);
            hv_vcpu_set_sys_reg(vcpu, HV_SYS_REG_FAR_EL1,  gxf->saved_far_el2);
        }
        gxf->guarded = false;
        gxf->in_gl0 = false;
        gxf->sprr_perm_el0 = gxf->normal_sprr_perm_el0;
        gxf->sprr_perm_el1 = gxf->normal_sprr_perm_el1;
        sync_scxtnum_el0(vcpu, gxf);

        uint64_t rcp = gxf->spsr_gl & 0xffffffffULL & ~(1ULL << 22);
        hv_vcpu_set_reg(vcpu, HV_REG_CPSR, rcp);

        uint64_t sct = 0;
        hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_SCTLR_EL1, &sct);
        if (sct & SCTLR_EPAN_BIT) {
            hv_vcpu_set_sys_reg(vcpu, HV_SYS_REG_SCTLR_EL1, sct & ~SCTLR_EPAN_BIT);
        }

        if (gxf->genter_cnt <= 2U || gxf->pending_pt_op != 0U) {
            uint64_t px0 = gxf->pending_x0;
            uint32_t pop = gxf->pending_pt_op;
            gxf->pending_pt_op = 0U;
            bool x0_is_user_root = (gxf->active_shadow_guest_l1 != 0ULL) &&
                                   ((px0 & OHV_TTBR_PA_MASK) == gxf->active_shadow_guest_l1);
            if (!x0_is_user_root || pop == 0xffU || gxf->genter_cnt <= 2U) {
                sync_active_ttbr1(vcpu, gxf, true);
            }
            if (gxf->active_shadow_guest_l1 != 0ULL) {
                sync_active_ttbr0(vcpu, gxf, true);
            }
        }

        if (ohv_trace_on() && gxf->genter_cnt <= 20) {
            fprintf(stderr, "[OHV-TRACE] cpu=%d gexit#%llu pc=0x%llx -> elr_gl=0x%llx spsr_gl=0x%llx\n",
                    cpu->cpu_index, (unsigned long long)gxf->genter_cnt,
                    (unsigned long long)pc, (unsigned long long)gxf->elr_gl,
                    (unsigned long long)gxf->spsr_gl);
        }
        hv_vcpu_set_reg(vcpu, HV_REG_PC, gxf->elr_gl);
        return true;
    }

    /* 3. Guarded eret in SPTM-rx (0x2031) */
    if (imm == OHV_SMC_GUARDED_ERET) {
        if (gxf->guarded) {
            uint64_t sg = gxf->spsr_gl;
            if ((sg & 0xcULL) == 0ULL) {
                /* Dropping from GL1 (SPTM) into GL0 (TXM): run TXM in EL1t (M=0x4, SP_EL0 + Shadow TTBR1_EL1!) */
                sync_active_ttbr1(vcpu, gxf, true);
                hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_SP_EL1, &gxf->sp_gl);
                gxf->in_gl0 = true;
                hv_vcpu_set_reg(vcpu, HV_REG_CPSR, (sg & ~0xfULL & ~(1ULL << 22)) | 0x4ULL);
            } else {
                gxf->in_gl0 = false;
                hv_vcpu_set_reg(vcpu, HV_REG_CPSR, sg & 0xffffffffULL & ~(1ULL << 22));
            }
            hv_vcpu_set_reg(vcpu, HV_REG_PC, gxf->elr_gl);
        } else {
            uint64_t e1 = 0, s1 = 0;
            hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_ELR_EL1,  &e1);
            hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_SPSR_EL1, &s1);
            hv_vcpu_set_reg(vcpu, HV_REG_CPSR, s1 & ~(1ULL << 22));
            hv_vcpu_set_reg(vcpu, HV_REG_PC, e1);
        }
        if (ohv_trace_on() && gxf->genter_cnt <= 20) {
            fprintf(stderr, "[OHV-TRACE] cpu=%d guarded_eret pc=0x%llx guarded=%d -> elr_gl=0x%llx spsr_gl=0x%llx\n",
                    cpu->cpu_index, (unsigned long long)pc, (int)gxf->guarded,
                    (unsigned long long)gxf->elr_gl, (unsigned long long)gxf->spsr_gl);
        }
        return true;
    }

    /* 4. TXM svc #0 (0x2032): GL0 (EL1t) -> GL1 (EL1h) vector slot 8 */
    if (imm == OHV_SMC_TXM_SVC0) {
        if (ohv_trace_on() && gxf->genter_cnt <= 20) {
            fprintf(stderr, "[OHV-TRACE] cpu=%d txm_svc0 ret_pc=0x%llx x0=0x%llx -> vbar_gl=0x%llx\n",
                    cpu->cpu_index, (unsigned long long)pc,
                    (unsigned long long)get_gpr(vcpu, 0), (unsigned long long)gxf->vbar_gl);
        }
        uint64_t cp = 0;
        hv_vcpu_get_reg(vcpu, HV_REG_CPSR, &cp);
        gxf->in_gl0 = false;
        gxf->guarded = true;
        gxf->elr_gl = pc; /* HVC already advanced HV_REG_PC to svc_site + 4 */
        gxf->spsr_gl = cp & ~0xfULL; /* GL0t = 0 */
        gxf->esr_gl = (0x15ULL << 26) | (1ULL << 25);
        hv_vcpu_set_reg(vcpu, HV_REG_CPSR, 0x3c5ULL); /* EL1h */
        hv_vcpu_set_sys_reg(vcpu, HV_SYS_REG_SP_EL1, gxf->sp_gl);
        if (!emulate_vbar_gl_first_insn(vcpu, gxf, 8U)) {
            hv_vcpu_set_reg(vcpu, HV_REG_PC, gxf->vbar_gl + 8ULL * 0x80ULL);
        }
        return true;
    }

    /* 5. TXM eret (0x2033) */
    if (imm == OHV_SMC_TXM_ERET) {
        uint64_t e1 = 0, s1 = 0;
        hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_ELR_EL1,  &e1);
        hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_SPSR_EL1, &s1);
        hv_vcpu_set_reg(vcpu, HV_REG_CPSR, s1 & ~(1ULL << 22));
        hv_vcpu_set_reg(vcpu, HV_REG_PC, e1);
        return true;
    }

    /* 6. TXM gxf_at Xt (0x2040..0x205F): VA -> PAR_EL1-formatted PA */
    if (imm >= OHV_SMC_GXF_AT_BASE && imm < OHV_SMC_GXF_AT_BASE + 32U) {
        unsigned rt = imm - OHV_SMC_GXF_AT_BASE;
        uint64_t va = get_gpr(vcpu, rt);
        uint64_t ipa = 0;
        if (ohv_translate_va_to_ipa(vcpu, va, &ipa)) {
            set_gpr(vcpu, rt, ipa & 0x0000fffffffff000ULL); /* PAR_EL1.F = 0 */
        } else {
            set_gpr(vcpu, rt, 1ULL); /* PAR_EL1.F = 1 */
        }
        return true;
    }

    /* 7. VBAR_GL hardware fault vector hooks (0x2070..0x207F) */
    if (imm >= OHV_SMC_VBAR_GL_BASE && imm < OHV_SMC_VBAR_GL_BASE + 16U) {
        uint32_t slot = imm - OHV_SMC_VBAR_GL_BASE;
        uint64_t hw_elr = 0, hw_spsr = 0, hw_esr = 0, hw_far = 0;
        hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_ELR_EL1,  &hw_elr);
        hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_SPSR_EL1, &hw_spsr);
        hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_ESR_EL1,  &hw_esr);
        hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_FAR_EL1,  &hw_far);

        /* Restore saved unguarded EL1 exception context */
        hv_vcpu_set_sys_reg(vcpu, HV_SYS_REG_ELR_EL1,  gxf->saved_elr_el2);
        hv_vcpu_set_sys_reg(vcpu, HV_SYS_REG_SPSR_EL1, gxf->saved_spsr_el2);
        hv_vcpu_set_sys_reg(vcpu, HV_SYS_REG_ESR_EL1,  gxf->saved_esr_el2);
        hv_vcpu_set_sys_reg(vcpu, HV_SYS_REG_FAR_EL1,  gxf->saved_far_el2);

        /*
         * Demand-sync Shadow TTBR1 / TTBR0 on Stage-1 translation/permission faults
         * when SPTM maps a new valid PTE (e.g. cpu_temp_aperture_map) without TLBI.
         */
        uint32_t ec  = (uint32_t)((hw_esr >> 26) & 0x3fULL);
        uint32_t fsc = (uint32_t)(hw_esr & 0x3fULL);
        if ((ec == 0x20U || ec == 0x21U || ec == 0x24U || ec == 0x25U) &&
            ((fsc >= 0x04U && fsc <= 0x07U) || (fsc >= 0x0cU && fsc <= 0x0fU))) {
            bool pt_changed = false;
            if ((hw_far >> 55) != 0ULL) {
                sync_active_ttbr1_ex(vcpu, gxf, true, &pt_changed);
            } else {
                sync_active_ttbr0_ex(vcpu, gxf, true, &pt_changed);
            }
            if (pt_changed) {
                hv_vcpu_set_reg(vcpu, HV_REG_CPSR, hw_spsr & ~(1ULL << 22));
                hv_vcpu_set_reg(vcpu, HV_REG_PC, hw_elr);
                return true;
            }
        }

        if (gxf->in_gl0 && slot < 4U) {
            /* Fault occurred in TXM (EL1t, SP_EL0) -> deliver as Lower-EL AArch64 (slots 8..11)! */
            slot += 8U;
            hw_spsr &= ~0xfULL;
            gxf->in_gl0 = false;
            hv_vcpu_set_reg(vcpu, HV_REG_CPSR, 0x3c5ULL);
            hv_vcpu_set_sys_reg(vcpu, HV_SYS_REG_SP_EL1, gxf->sp_gl);
        }
        gxf->elr_gl  = hw_elr;
        gxf->spsr_gl = hw_spsr;
        gxf->esr_gl  = hw_esr;
        gxf->far_gl  = hw_far;
        if (ohv_trace_on()) {
            fprintf(stderr, "[OHV-TRACE] cpu=%d VBAR_GL slot=%u elr=0x%llx esr=0x%llx far=0x%llx spsr=0x%llx\n",
                    cpu->cpu_index, slot, (unsigned long long)hw_elr,
                    (unsigned long long)hw_esr, (unsigned long long)hw_far,
                    (unsigned long long)hw_spsr);
        }

        (void)emulate_vbar_gl_first_insn(vcpu, gxf, slot);
        return true;
    }

    /* 8. MRS/MSR TTBR0_EL1 (0x2080..0x20BF) & TTBR1_EL1 (0x2380..0x23BF) */
    if (imm >= OHV_SMC_TTBR0_R_BASE && imm < OHV_SMC_TTBR0_R_BASE + 32U) {
        set_gpr(vcpu, imm - OHV_SMC_TTBR0_R_BASE, gxf->guest_ttbr0);
        return true;
    }
    if (imm >= OHV_SMC_TTBR0_W_BASE && imm < OHV_SMC_TTBR0_W_BASE + 32U) {
        uint64_t nv = get_gpr(vcpu, imm - OHV_SMC_TTBR0_W_BASE);
        bool changed_tt0 = (nv != gxf->guest_ttbr0);
        gxf->guest_ttbr0 = nv;
        static bool s_logged_user_ttbr0;
        uint16_t asid = (uint16_t)((gxf->guest_ttbr0 >> 48) & 0xffffULL);
        if (!s_logged_user_ttbr0 && asid != 0U) {
            s_logged_user_ttbr0 = true;
            fprintf(stderr, "\n[OHV-SPTM] Activated arm64e EL0 userland address space (ASID=%u, TTBR0=0x%llx)\n",
                    (unsigned)asid, (unsigned long long)gxf->guest_ttbr0);
        }
        sync_active_ttbr0(vcpu, gxf, changed_tt0);
        sync_scxtnum_el0(vcpu, gxf);
        return true;
    }
    if (imm >= OHV_SMC_TTBR1_R_BASE && imm < OHV_SMC_TTBR1_R_BASE + 32U) {
        set_gpr(vcpu, imm - OHV_SMC_TTBR1_R_BASE, gxf->guest_ttbr1);
        return true;
    }
    if (imm >= OHV_SMC_TTBR1_W_BASE && imm < OHV_SMC_TTBR1_W_BASE + 32U) {
        gxf->guest_ttbr1 = get_gpr(vcpu, imm - OHV_SMC_TTBR1_W_BASE);
        sync_active_ttbr1(vcpu, gxf, false);
        return true;
    }
    if (imm >= OHV_SMC_CNTV_TVAL_BASE && imm < OHV_SMC_CNTV_TVAL_BASE + 32U) {
        int32_t tval = (int32_t)(uint32_t)get_gpr(vcpu, imm - OHV_SMC_CNTV_TVAL_BASE);
        uint64_t now_cnt = mach_absolute_time() - ohv_get_vtimer_offset();
        uint64_t cval = (uint64_t)((int64_t)now_cnt + (int64_t)tval);
        hv_vcpu_set_sys_reg(vcpu, HV_SYS_REG_CNTV_CVAL_EL0, cval);
        ohv_unmask_vtimer(cpu);
        return true;
    }
    if (imm >= OHV_SMC_TLBI_BASE && imm < OHV_SMC_TLBI_BASE + 32U) {
        unsigned trt = imm - OHV_SMC_TLBI_BASE;
        uint64_t tval = (trt < 31U) ? get_gpr(vcpu, trt) : 0ULL;
        bool is_ttbr1_va = (tval & (1ULL << 43)) != 0ULL ||
                           ((((tval >> 46) & 3ULL) != 0ULL) && ((tval & (1ULL << 38)) != 0ULL));
        if (trt == 31U || gxf->genter_cnt == 0U || is_ttbr1_va) {
            sync_active_ttbr1(vcpu, gxf, true);
        }
        if (gxf->active_shadow_guest_l1 != 0ULL) {
            if (!gxf->guarded) {
                sync_active_ttbr0(vcpu, gxf, true);
            } else {
                gxf->pending_pt_op = 0xffU;
            }
        }
        if (__builtin_available(macOS 27.0, *)) {
            (void)hv_vcpu_invalidate_tlb(vcpu, HV_TLBI_OP_VMALLE1IS, 0ULL);
        }
        return true;
    }

    /* 9. MRS/MSR SCTLR_EL1 (0x20C0..0x20FF) */
    if (imm >= OHV_SMC_SCTLR_R_BASE && imm < OHV_SMC_SCTLR_R_BASE + 32U) {
        uint64_t cv = 0;
        hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_SCTLR_EL1, &cv);
        cv = (cv & ~SCTLR_TSCXT_BIT) | gxf->sctlr_tscxt;
        set_gpr(vcpu, imm - OHV_SMC_SCTLR_R_BASE, cv);
        return true;
    }
    if (imm >= OHV_SMC_SCTLR_W_BASE && imm < OHV_SMC_SCTLR_W_BASE + 32U) {
        uint64_t raw = get_gpr(vcpu, imm - OHV_SMC_SCTLR_W_BASE);
        gxf->sctlr_tscxt = raw & SCTLR_TSCXT_BIT;
        uint64_t nv = (raw | SCTLR_SPAN_BIT) & ~SCTLR_TSCXT_BIT & ~SCTLR_EPAN_BIT;
        hv_vcpu_set_sys_reg(vcpu, HV_SYS_REG_SCTLR_EL1, nv);
        if ((nv & 1ULL) && gxf->guest_ttbr1 != 0ULL) {
            sync_active_ttbr1(vcpu, gxf, false);
        }
        if ((nv & 1ULL) && gxf->guest_ttbr0 != 0ULL) {
            sync_active_ttbr0(vcpu, gxf, false);
        }
        uint64_t cp = 0;
        hv_vcpu_get_reg(vcpu, HV_REG_CPSR, &cp);
        if (cp & (1ULL << 22)) {
            hv_vcpu_set_reg(vcpu, HV_REG_CPSR, cp & ~(1ULL << 22));
        }
        return true;
    }

    /* 10. Banked EL1 exception register reads/writes inside SPTM-rx (0x2100..0x223F) */
    if (imm >= OHV_SMC_EXC_BASE && imm < OHV_SMC_EXC_BASE + 320U) {
        static const hv_sys_reg_t hw_regs[5] = {
            HV_SYS_REG_SPSR_EL1, HV_SYS_REG_ELR_EL1, HV_SYS_REG_ESR_EL1,
            HV_SYS_REG_FAR_EL1,  HV_SYS_REG_VBAR_EL1,
        };
        uint32_t sub = imm - OHV_SMC_EXC_BASE;
        unsigned rt  = sub & 0x1fU;
        uint32_t grp = sub >> 5;
        uint32_t ri  = grp >> 1;
        bool is_wr   = (grp & 1U) != 0;
        uint64_t *saved_ptr[5] = {
            &gxf->saved_spsr_el2, &gxf->saved_elr_el2, &gxf->saved_esr_el2,
            &gxf->saved_far_el2,  &gxf->saved_vbar_el2,
        };
        if (is_wr) {
            uint64_t v = get_gpr(vcpu, rt);
            if (gxf->guarded) {
                *saved_ptr[ri] = v;
            } else {
                hv_vcpu_set_sys_reg(vcpu, hw_regs[ri], v);
            }
        } else {
            uint64_t v = 0;
            if (gxf->guarded) {
                v = *saved_ptr[ri];
            } else {
                hv_vcpu_get_sys_reg(vcpu, hw_regs[ri], &v);
            }
            set_gpr(vcpu, rt, v);
        }
        return true;
    }

    /* 10b. Escaped S3_c15 instructions (0x2240..0x22FF) */
    if (imm >= OHV_SMC_ESC_S3_BASE && imm < OHV_SMC_ESC_S3_BASE + 192U) {
        uint32_t idx = imm - OHV_SMC_ESC_S3_BASE;
        if (idx < g_escaped_s3_cnt) {
            uint32_t w = g_escaped_s3[idx];
            handle_s3_c15(cpu, vcpu, gxf,
                          ((w >> 21) & 1U) != 0,
                          w & 0x1fU,
                          (w >> 16) & 7U,
                          (w >> 8) & 0xfU,
                          (w >> 5) & 7U);
        }
        return true;
    }

    /* 10c. Escaped cold *_EL2 instructions (0x2300..0x237F) */
    if (imm >= OHV_SMC_ESC_EL2_BASE && imm < OHV_SMC_ESC_EL2_BASE + 128U) {
        uint32_t idx = imm - OHV_SMC_ESC_EL2_BASE;
        if (idx < g_escaped_el2_cnt) {
            uint32_t w = g_escaped_el2[idx];
            bool is_r = ((w >> 21) & 1U) != 0;
            unsigned rt = w & 0x1fU;
            if (is_r) {
                uint64_t rv = 0ULL;
                if ((w & 0xffffffe0U) == 0xd53c1100U) {
                    rv = 0x30488000000ULL; /* Virtualized HCR_EL2: RW|E2H|TGE|APK|API */
                } else if ((w & 0xffffffe0U) == 0xd53c1140U) {
                    rv = (3ULL << 20); /* CPTR_EL2.FPEN = 3 */
                }
                set_gpr(vcpu, rt, rv);
            }
        }
        return true;
    }

    /* 10d. SPTM console_puts / _env_panic hook (0x2039) */
    if (imm == OHV_SMC_SPTM_PRINTF) {
        uint64_t cp = 0, sp = 0;
        hv_vcpu_get_reg(vcpu, HV_REG_CPSR, &cp);
        hv_vcpu_get_sys_reg(vcpu, (cp & 1ULL) ? HV_SYS_REG_SP_EL1 : HV_SYS_REG_SP_EL0, &sp);
        uint64_t spa = walk_ttbr1_va(vcpu, gxf, sp + g_sptm_printf_buf_off);
        if (valid_dram_pa(spa, 0x400)) {
            const char *m = (const char *)dram_ptr(spa);
            size_t n = strnlen(m, 0x400);
            if (n > 0) {
                fprintf(stderr, "[SPTM] %.*s%s", (int)n, m, (m[n - 1] == '\n') ? "" : "\n");
            }
        }
        uint64_t virt_base = 0xfffffff000000000ULL;
        set_gpr(vcpu, 8, virt_base + ((g_imgs.sptm_rx_pa + g_sptm_printf_adrp_rel) - g_imgs.dram_base));
        return true;
    }

    /* 11. XNU sleh_synchronous EL0 EC==0 hook (0x2038): handles EL0 MSR/MRS S3_6_c15_c1_5 */
    if (imm == OHV_SMC_EL0_EC0_HOOK) {
        uint64_t hook_pc = pc - 4ULL;
        uint64_t slide = hook_pc - g_el0_ec0_hook_va;
        uint64_t st_va = get_gpr(vcpu, 19);
        uint64_t st_pc_pa = walk_ttbr1_va(vcpu, gxf, st_va + 0x108ULL);
        bool handled = false;

        if (valid_dram_pa(st_pc_pa, 8)) {
            uint64_t upc = 0;
            memcpy(&upc, dram_ptr(st_pc_pa), 8);
            uint64_t upa = walk_guest_ttbr0_va(vcpu, gxf->guest_ttbr0, upc);
            if (valid_dram_pa(upa, 4)) {
                uint32_t iw = rd32_le(dram_ptr(upa & ~3ULL), 0);
                uint32_t is_r = (iw >> 21) & 1U;
                uint32_t op1  = (iw >> 16) & 7U;
                uint32_t crn  = (iw >> 12) & 0xfU;
                uint32_t crm  = (iw >> 8)  & 0xfU;
                uint32_t op2  = (iw >> 5)  & 7U;
                unsigned rt   = iw & 0x1fU;
                bool is_el0_sprr = is_sprr_el0_reg(op1, crm, op2);
                bool allowed = ((iw & 0xffd00000U) == 0xd5100000U) && crn == 15U &&
                               (is_el0_sprr || (op1 == 4U && !is_sprr_el1_reg(op1, crm, op2)) ||
                                (is_r && op1 == 6U && crm == 3U && op2 <= 3U));
                if (allowed) {
                    static bool s_logged_el0_sprr;
                    if (!s_logged_el0_sprr) {
                        s_logged_el0_sprr = true;
                        fprintf(stderr,
                                "\n[OHV-SPTM] arm64e EL0 userland executing (ASID=%u, EL0_PC=0x%llx, insn=0x%08x)\n",
                                (unsigned)((gxf->guest_ttbr0 >> 48) & 0xffffULL),
                                (unsigned long long)upc, iw);
                    }
                    uint64_t rpa = (rt < 31U) ? walk_ttbr1_va(vcpu, gxf, st_va + 0x08ULL + (uint64_t)rt * 8ULL) : 0ULL;
                    if (is_r) {
                        uint64_t rv;
                        if (is_el0_sprr) {
                            rv = gxf->normal_sprr_perm_el0;
                        } else if (op1 == 4U && crm == 10U && op2 == 6U) {
                            rv = mach_absolute_time() - ohv_get_vtimer_offset();
                        } else {
                            rv = gxf->s3_c15[op1][crm][op2];
                        }
                        if (rt < 31U && valid_dram_pa(rpa, 8)) {
                            memcpy(dram_ptr(rpa), &rv, 8);
                        }
                    } else {
                        uint64_t wv = 0;
                        if (rt < 31U && valid_dram_pa(rpa, 8)) {
                            memcpy(&wv, dram_ptr(rpa), 8);
                        }
                        if (is_el0_sprr) {
                            gxf->sprr_perm_el0 = wv;
                            if (gxf->normal_sprr_perm_el0 != wv) {
                                gxf->normal_sprr_perm_el0 = wv;
                                sync_active_ttbr0(vcpu, gxf, true);
                            }
                            sync_scxtnum_el0(vcpu, gxf);
                        } else {
                            gxf->s3_c15[op1][crm][op2] = wv;
                        }
                    }
                    uint64_t next_upc = upc + 4ULL;
                    memcpy(dram_ptr(st_pc_pa), &next_upc, 8);

                    /* Re-sign arm_saved_state64 via XNU ml_sign_thread_state */
                    uint64_t cpsr_pa = walk_ttbr1_va(vcpu, gxf, st_va + 0x110ULL);
                    uint64_t lr_pa   = walk_ttbr1_va(vcpu, gxf, st_va + 0xf8ULL);
                    uint64_t x16_pa  = walk_ttbr1_va(vcpu, gxf, st_va + 0x88ULL);
                    uint64_t x17_pa  = walk_ttbr1_va(vcpu, gxf, st_va + 0x90ULL);
                    uint64_t v_cpsr = 0, v_lr = 0, v_x16 = 0, v_x17 = 0;
                    if (valid_dram_pa(cpsr_pa, 8)) memcpy(&v_cpsr, dram_ptr(cpsr_pa), 8);
                    if (valid_dram_pa(lr_pa,   8)) memcpy(&v_lr,   dram_ptr(lr_pa),   8);
                    if (valid_dram_pa(x16_pa,  8)) memcpy(&v_x16,  dram_ptr(x16_pa),  8);
                    if (valid_dram_pa(x17_pa,  8)) memcpy(&v_x17,  dram_ptr(x17_pa),  8);

                    set_gpr(vcpu, 0, st_va);
                    set_gpr(vcpu, 1, next_upc);
                    set_gpr(vcpu, 2, v_cpsr & 0xffffffffULL);
                    set_gpr(vcpu, 3, v_lr);
                    set_gpr(vcpu, 4, v_x16);
                    set_gpr(vcpu, 5, v_x17);
                    hv_vcpu_set_reg(vcpu, HV_REG_LR, g_el0_ec0_ret_va + slide);
                    hv_vcpu_set_reg(vcpu, HV_REG_PC, g_ml_sign_state_va + slide);
                    handled = true;
                }
            }
        }
        if (!handled) {
            hv_vcpu_set_reg(vcpu, HV_REG_LR, pc);
            hv_vcpu_set_reg(vcpu, HV_REG_PC, g_el0_ec0_fallback_va + slide);
        }
        return true;
    }

    (void)cpu;
    return false;
}
