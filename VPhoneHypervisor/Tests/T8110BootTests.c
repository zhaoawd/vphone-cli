/* C11 ASan+UBSan unit + live unmodified 24A437 D16AP direct-boot verification suite
 * for vphone_hv_t8110_boot.{h,c} and vphone_hv_session_t (VPHONE_HV_BOARD_T8110_D16AP):
 *   Test 1: Pure-C11 4-bit SPRR shadow stage-1 PT synthesizer (decode, translate,
 *           synthetic 16 KiB L1/L2/L3 rebuild, double-buffered arena alternation, ASIDs).
 *   Test 2: ARM64 instruction decoder (genter/gexit/MRS/MSR EL2), 16 KiB 3-level PT
 *           walker, dynamic SPTM banked VBAR_EL1 stub finder, and EL2/GL1 sysregs.
 *   Test 3: LIVE REAL-FIRMWARE END-TO-END BOOT of unmodified 24A437__iPhone14,4 inside
 *           vphone_hv_session_t (WITHOUT hv_gic_create):
 *             SPTM -> TXM (22 GL0 SVCs) -> XNU start_first_cpu -> SPTM op #15
 *             (sptm_xnu_bootstrap, ap_vmsa_ctl == 0x8000000000000011) -> XNU BootKC-rx
 *             arm_init (0xfffffff02aea6850, S3_4_C15_C5_0), with zero unhandled MMIO,
 *             empty panic buffer, and clean teardown. */
#define _DARWIN_C_SOURCE
#include "../vphone_hv.h"
#include "../vphone_hv_embed.h"
#include "../vphone_hv_frame.h"
#include "../vphone_hv_t8110_board.h"
#include "../vphone_hv_t8110_boot.h"
#include "T8110H29LaunchdBlob.h"
#include "T8110H30LaunchdBlob.h"
#include "T8110H31LaunchdBlob.h"

#include <CommonCrypto/CommonDigest.h>
#include <CoreGraphics/CoreGraphics.h>
#include <errno.h>
#include <limits.h>
#include <mach-o/loader.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#define CHECK(cond, ...) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL %s:%d: ", __FILE__, __LINE__); \
        fprintf(stderr, __VA_ARGS__); \
        fprintf(stderr, "\n"); \
        exit(1); \
    } \
} while (0)

/* ==================== Synthetic Page-Table Memory Helper (Tests 1 & 2) ==================== */

#define FAKE_PT_SLOTS 256U

typedef struct {
    uint64_t addr[FAKE_PT_SLOTS];
    uint64_t val[FAKE_PT_SLOTS];
    uint32_t count;
    uint32_t zero_pages;
} fake_pt_mem_t;

static bool fake_pt_read_u64(uint64_t pa, uint64_t *out_val, void *ctx) {
    const fake_pt_mem_t *m = (const fake_pt_mem_t *)ctx;
    for (uint32_t i = 0U; i < m->count; i++) {
        if (m->addr[i] == pa) {
            *out_val = m->val[i];
            return true;
        }
    }
    return false;
}

static void fake_pt_write_zero_page(uint64_t pa, void *ctx) {
    fake_pt_mem_t *m = (fake_pt_mem_t *)ctx;
    (void)pa;
    m->zero_pages++;
}

static void fake_pt_write_u64(uint64_t pa, uint64_t val, void *ctx) {
    fake_pt_mem_t *m = (fake_pt_mem_t *)ctx;
    for (uint32_t i = 0U; i < m->count; i++) {
        if (m->addr[i] == pa) {
            m->val[i] = val;
            return;
        }
    }
    CHECK(m->count < FAKE_PT_SLOTS, "fake_pt_mem overflow");
    m->addr[m->count] = pa;
    m->val[m->count] = val;
    m->count++;
}

/* ==================== Test 1: 4-Bit SPRR Shadow PT Synthesizer ==================== */

static void test1_ap_shadow(void) {
    vphone_t8110_ap_shadow_t sh;
    CHECK(!vphone_t8110_ap_shadow_init(&sh, 0x800001000ULL, VPHONE_T8110_SHADOW_ARENA_SIZE),
          "unaligned shadow arena must fail");
    CHECK(!vphone_t8110_ap_shadow_init(&sh, 0x800000000ULL, 4ULL * VPHONE_T8110_SHADOW_PAGE_SIZE),
          "undersized shadow arena must fail");

    /* SPRR index extraction & permission translation across guarded GL1, normal EL1, and EL0. */
    const uint64_t idx10_pte = 0x807bc0003ULL | (2ULL << 6) | (2ULL << 53); /* AP=2, XN=2 -> idx 10 */
    CHECK(vphone_t8110_ap_shadow_sprr_index(idx10_pte) == 10U, "expected SPRR index 10");

    const uint64_t sprr_el1 = 0x2020a52a302abae6ULL;
    const uint64_t idx0_pte = 0x807bc0003ULL; /* idx 0 -> nibble 0x6 (GL1 r-x, EL1 r--) */
    const uint64_t idx0_gl1 = vphone_t8110_ap_shadow_translate_leaf(idx0_pte, 0ULL, sprr_el1, true);
    const uint64_t idx0_el1 = vphone_t8110_ap_shadow_translate_leaf(idx0_pte, 0ULL, sprr_el1, false);
    CHECK((idx0_gl1 & (1ULL << 53)) == 0ULL && (idx0_gl1 & (1ULL << 11)) != 0ULL, "GL1 RX + nG=1");
    CHECK((idx0_el1 & (1ULL << 53)) != 0ULL && (idx0_el1 & (1ULL << 11)) != 0ULL, "EL1 RO NX + nG=1");

    /* idx 10 -> nibble 0x5 (EL1 r-x) */
    const uint64_t idx10_el1 = vphone_t8110_ap_shadow_translate_leaf(idx10_pte, 0ULL, sprr_el1, false);
    CHECK((idx10_el1 & (1ULL << 53)) == 0ULL && (idx10_el1 & (1ULL << 54)) != 0ULL, "EL1 RX");

    /* EL0 nibble 0x1 (RX) -> AP=3 (EL0 RO), PXN=1, UXN=0 */
    uint64_t perm = 0ULL;
    CHECK(vphone_t8110_ap_shadow_decode_sprr_perm(1U, 0U, true, &perm) &&
          perm == ((3ULL << 6) | (1ULL << 53)), "EL0 RX decode mismatch");
    /* Normal EL1 special nibbles: 7 -> unmapped, 9 -> --x */
    CHECK(!vphone_t8110_ap_shadow_decode_sprr_perm(0U, 7U, false, &perm), "EL1 nibble 7 must be unmapped");
    CHECK(vphone_t8110_ap_shadow_decode_sprr_perm(0U, 9U, false, &perm) &&
          perm == ((2ULL << 6) | (1ULL << 54)), "EL1 nibble 9 (--x) mismatch");

    /* End-to-end synthetic L1/L2/L3 shadow rebuild, bank alternation, ASID allocation, deactivate. */
    const uint64_t arena_base = 0x80fc00000ULL;
    CHECK(vphone_t8110_ap_shadow_init(&sh, arena_base, VPHONE_T8110_SHADOW_ARENA_SIZE), "shadow_init");

    const uint64_t tcr_a0 = (1ULL << 30) | (25ULL << 16) | (2ULL << 14) | 25ULL;
    const uint64_t guest_l1 = 0x800100000ULL;
    const uint64_t guest_l2 = 0x800110000ULL;
    const uint64_t guest_l3 = 0x800120000ULL;

    fake_pt_mem_t mem;
    memset(&mem, 0, sizeof(mem));
    fake_pt_write_u64(guest_l1 + 7ULL * 8ULL, guest_l2 | 3ULL, &mem);
    fake_pt_write_u64(guest_l2 + 0ULL * 8ULL, guest_l3 | 3ULL, &mem);
    fake_pt_write_u64(guest_l3 + 0ULL * 8ULL, idx10_pte, &mem);
    fake_pt_write_u64(guest_l2 + 1ULL * 8ULL, 0x806000001ULL | (3ULL << 6), &mem); /* idx 12 -> nibble 0 -> unmapped */

    const vphone_t8110_pt_ops_t ops = {
        .read_u64 = fake_pt_read_u64,
        .write_zero_page = fake_pt_write_zero_page,
        .write_u64 = fake_pt_write_u64,
        .ctx = &mem,
    };

    uint64_t out_ttbr0 = 0ULL, out_ttbr1 = 0ULL;
    CHECK(vphone_t8110_ap_shadow_rebuild(&sh, 0x800200000ULL, guest_l1, tcr_a0, 0ULL, sprr_el1, false,
                                         &ops, &out_ttbr0, &out_ttbr1), "shadow rebuild 1");
    CHECK(sh.active && sh.rebuilds == 1ULL && sh.last_pages_used == 3ULL && sh.last_leaf_count == 1ULL,
          "rebuild 1 stats mismatch");
    CHECK((out_ttbr0 >> 48) == 112ULL && out_ttbr1 == arena_base, "rebuild 1 ASID/bank mismatch");

    /* Second rebuild flips bank and places the GL1 ASID into TTBR1 when TCR.A1 == 1. */
    CHECK(vphone_t8110_ap_shadow_rebuild(&sh, 0x800200000ULL, guest_l1, tcr_a0 | (1ULL << 22), 0ULL, sprr_el1, true,
                                         &ops, &out_ttbr0, &out_ttbr1), "shadow rebuild 2");
    CHECK(sh.rebuilds == 2ULL && (out_ttbr1 >> 48) == 32ULL &&
          (out_ttbr1 & 0xffffffffc000ULL) == arena_base + (VPHONE_T8110_SHADOW_ARENA_SIZE / 2ULL),
          "rebuild 2 ASID/bank alternation mismatch");

    /* KPTI sets the low ASID bit on exception entry. Check that neither
     * member of an EL1 pair can select a GL1 or different SPRR bank. */
    const uint64_t sprr_el1_mut = (sprr_el1 & ~0xf00ULL) | 0xb00ULL;
    for (uint32_t iter = 0U; iter < 300U; iter++) {
        uint64_t t0 = 0ULL, t1 = 0ULL;
        CHECK(vphone_t8110_ap_shadow_rebuild(&sh, 0x800200000ULL, guest_l1, tcr_a0, 0ULL, sprr_el1, true, &ops, &t0, &t1), "wrap gl1");
        uint64_t a_gl1 = t0 >> 48;
        CHECK(a_gl1 >= 32 && a_gl1 < 112, "GL1 ASID outside its bank: %llu", a_gl1);
        CHECK(vphone_t8110_ap_shadow_rebuild(&sh, 0x800200000ULL, guest_l1, tcr_a0, 0ULL, sprr_el1, false, &ops, &t0, &t1), "wrap el1 ro");
        uint64_t a_ro = t0 >> 48;
        CHECK(a_ro >= 112 && (a_ro | 1ULL) < 208 && !(a_ro & 1ULL), "EL1-RO ASID pair: %llu", a_ro);
        CHECK(vphone_t8110_ap_shadow_rebuild(&sh, 0x800200000ULL, guest_l1, tcr_a0, 0ULL, sprr_el1_mut, false, &ops, &t0, &t1), "wrap el1 rw");
        uint64_t a_rw = t0 >> 48;
        CHECK(a_rw >= 208 && (a_rw | 1ULL) < 256 && !(a_rw & 1ULL), "EL1-RW ASID pair: %llu", a_rw);
    }

    CHECK(sh.tlbi_needed, "tlbi_needed must latch before ASID pool wraps");
    vphone_t8110_ap_shadow_reset_asids_after_tlbi(&sh, 32ULL);
    CHECK(!sh.tlbi_needed && sh.next_asid_gl1 == 33 && sh.next_asid_el1_ro == 112 && sh.next_asid_el1_rw == 208,
          "reset_asids_after_tlbi mismatch");

    /* Deactivate restores exact guest TTBR0/TTBR1. */
    uint64_t rest0 = 0ULL, rest1 = 0ULL;
    CHECK(vphone_t8110_ap_shadow_deactivate(&sh, &rest0, &rest1) && !sh.active &&
          rest0 == 0x800200000ULL && rest1 == guest_l1, "shadow deactivate mismatch");

    /* Direct-RAM rebuild with 2-bank shadow cache hit + invalidation + CHRP v1 NVRAM bank check. */
    const uint64_t d_ram_base = 0x800000000ULL;
    const size_t d_ram_size = 64U * VPHONE_T8110_SHADOW_PAGE_SIZE;
    uint8_t *d_ram = (uint8_t *)calloc(1U, d_ram_size);
    CHECK(d_ram != NULL, "calloc direct shadow RAM");
    const uint64_t d_l1 = d_ram_base + 1ULL * VPHONE_T8110_SHADOW_PAGE_SIZE;
    const uint64_t d_l2 = d_ram_base + 2ULL * VPHONE_T8110_SHADOW_PAGE_SIZE;
    const uint64_t d_l3 = d_ram_base + 3ULL * VPHONE_T8110_SHADOW_PAGE_SIZE;
    const uint64_t d_arena = d_ram_base + 16ULL * VPHONE_T8110_SHADOW_PAGE_SIZE;
    uint64_t v = d_l2 | 3ULL; memcpy(d_ram + (d_l1 - d_ram_base) + 7U * 8U, &v, 8U);
    v = d_l3 | 3ULL;          memcpy(d_ram + (d_l2 - d_ram_base) + 0U * 8U, &v, 8U);
    v = idx10_pte;            memcpy(d_ram + (d_l3 - d_ram_base) + 0U * 8U, &v, 8U);
    vphone_t8110_ap_shadow_t dsh;
    CHECK(vphone_t8110_ap_shadow_init(&dsh, d_arena, 32ULL * VPHONE_T8110_SHADOW_PAGE_SIZE), "direct shadow init");
    uint64_t dr0_1 = 0ULL, dr1_1 = 0ULL, dr0_2 = 0ULL, dr1_2 = 0ULL;
    CHECK(vphone_t8110_ap_shadow_rebuild_direct(&dsh, d_ram_base, d_l1, tcr_a0, 0ULL, sprr_el1, false, true,
                                                d_ram, d_ram_base, d_ram_size, &dr0_1, &dr1_1), "direct rebuild 1");
    CHECK(dsh.rebuilds == 1ULL && dsh.cache_hits == 0ULL && dsh.last_pages_used == 3ULL && dsh.last_leaf_count == 1ULL,
          "direct rebuild 1 stats");
    CHECK(vphone_t8110_ap_shadow_rebuild_direct(&dsh, d_ram_base, d_l1, tcr_a0, 0ULL, sprr_el1, false, true,
                                                d_ram, d_ram_base, d_ram_size, &dr0_2, &dr1_2), "direct rebuild cache hit");
    CHECK(dsh.rebuilds == 1ULL && dsh.cache_hits == 1ULL && dr1_2 == dr1_1 &&
          (dr0_2 >> 48) == (dr0_1 >> 48) + 2ULL,
          "direct rebuild cache hit mismatch");
    vphone_t8110_ap_shadow_invalidate_cache(&dsh);
    CHECK(vphone_t8110_ap_shadow_rebuild_direct(&dsh, d_ram_base, d_l1, tcr_a0, 0ULL, sprr_el1, false, true,
                                                d_ram, d_ram_base, d_ram_size, &dr0_2, &dr1_2), "direct rebuild after inv");
    CHECK(dsh.rebuilds == 2ULL && dsh.cache_hits == 1ULL, "direct rebuild after inv mismatch");
    free(d_ram);

    uint8_t chrp[0x2000];
    CHECK(vphone_t8110_build_empty_chrp_bank(chrp, sizeof(chrp)), "build CHRP v1 bank");
    CHECK(chrp[0x00] == 0x5aU && chrp[0x20] == 0x71U, "CHRP signatures");
    uint32_t gen = 0U, stored_adler = 0U;
    memcpy(&gen, chrp + 0x14U, 4U);
    memcpy(&stored_adler, chrp + 0x10U, 4U);
    uint32_t s1 = 1U, s2 = 0U;
    for (size_t i = 0x14U; i < sizeof(chrp); i++) { s1 = (s1 + chrp[i]) % 65521U; s2 = (s2 + s1) % 65521U; }
    CHECK(gen == 1U && stored_adler == ((s2 << 16) | s1), "CHRP generation/Adler-32 mismatch");

    /* H28: strict EL0 SPRR [1:0] decoding (GL0-only bits [3:2] must never leak to EL0)
     * plus 2-level (T0SZ=28) and sub-page aligned 3-level (T0SZ=21, +0x800) TTBR0 shadowing. */
    CHECK(!vphone_t8110_ap_shadow_decode_sprr_perm(0xcU, 0U, false, &perm), "GL0-only nibble 0xc must not map EL0");
    CHECK(vphone_t8110_ap_shadow_decode_sprr_perm(0x3U, 0U, false, &perm) &&
          perm == ((1ULL << 6) | (1ULL << 54) | (1ULL << 53)), "EL0 RW NX mismatch");
    CHECK(vphone_t8110_ap_shadow_decode_sprr_perm(0x1U, 0U, false, &perm) &&
          perm == ((3ULL << 6) | (1ULL << 53)), "EL0 RX PXN mismatch");
    CHECK(vphone_t8110_ap_shadow_decode_sprr_perm(0x2U, 0U, false, &perm) &&
          perm == ((3ULL << 6) | (1ULL << 54) | (1ULL << 53)), "EL0 RO NX mismatch");

    const uint64_t u_ram_base = 0x800000000ULL;
    const size_t u_ram_size = 64U * VPHONE_T8110_SHADOW_PAGE_SIZE;
    uint8_t *u_ram = (uint8_t *)calloc(1U, u_ram_size);
    CHECK(u_ram != NULL, "calloc H28 TTBR0 shadow RAM");
    const uint64_t u_k_l1 = u_ram_base + 1ULL * VPHONE_T8110_SHADOW_PAGE_SIZE;
    const uint64_t u_k_l2 = u_ram_base + 2ULL * VPHONE_T8110_SHADOW_PAGE_SIZE;
    const uint64_t u_k_l3 = u_ram_base + 3ULL * VPHONE_T8110_SHADOW_PAGE_SIZE;
    /* Sub-page aligned 2 KiB L1 root (offset +0x800 inside page 4, matching XNU T0SZ=21 pmap_tt1_allocate). */
    const uint64_t u_t0_l1 = u_ram_base + 4ULL * VPHONE_T8110_SHADOW_PAGE_SIZE + 0x800ULL;
    const uint64_t u_t0_l2 = u_ram_base + 5ULL * VPHONE_T8110_SHADOW_PAGE_SIZE;
    const uint64_t u_t0_l3 = u_ram_base + 6ULL * VPHONE_T8110_SHADOW_PAGE_SIZE;
    const uint64_t u_arena = u_ram_base + 16ULL * VPHONE_T8110_SHADOW_PAGE_SIZE;
    const uint64_t sprr_el0_user = 0x2010002030100000ULL; /* idx 7=RW, idx 5=RX, idx 9=RO */
    const uint64_t user_rw_pte = 0x800080003ULL | (1ULL << 6) | (3ULL << 53); /* AP=1, XN=3 -> idx 7 */
    uint64_t uv = u_k_l2 | 3ULL; memcpy(u_ram + (u_k_l1 - u_ram_base) + 7U * 8U, &uv, 8U);
    uv = u_k_l3 | 3ULL;          memcpy(u_ram + (u_k_l2 - u_ram_base) + 0U * 8U, &uv, 8U);
    uv = idx10_pte;              memcpy(u_ram + (u_k_l3 - u_ram_base) + 0U * 8U, &uv, 8U);
    uv = u_t0_l2 | 3ULL;         memcpy(u_ram + (u_t0_l1 - u_ram_base) + 0U * 8U, &uv, 8U);
    uv = u_t0_l3 | 3ULL;         memcpy(u_ram + (u_t0_l2 - u_ram_base) + 183U * 8U, &uv, 8U);
    uv = user_rw_pte;            memcpy(u_ram + (u_t0_l3 - u_ram_base) + 1U * 8U, &uv, 8U);

    const uint64_t tcr_t0sz21 = (1ULL << 30) | (25ULL << 16) | (2ULL << 14) | 21ULL;
    vphone_t8110_ap_shadow_t ush;
    CHECK(vphone_t8110_ap_shadow_init(&ush, u_arena, 32ULL * VPHONE_T8110_SHADOW_PAGE_SIZE), "H28 shadow init");
    uint64_t ur0 = 0ULL, ur1 = 0ULL;
    CHECK(vphone_t8110_ap_shadow_rebuild_direct(&ush, (3ULL << 48) | u_t0_l1, u_k_l1, tcr_t0sz21,
                                                sprr_el0_user, sprr_el1, false, true,
                                                u_ram, u_ram_base, u_ram_size, &ur0, &ur1),
          "H28 sub-page T0SZ=21 direct rebuild");
    CHECK(ush.last_ttbr0_leaf_count == 1ULL && ush.max_ttbr0_leaf_count == 1ULL,
          "expected 1 TTBR0 leaf under sub-page T0SZ=21, got %llu", (unsigned long long)ush.last_ttbr0_leaf_count);
    const uint64_t ur0_pa = ur0 & 0x0000ffffffffc000ULL;
    CHECK(ur0_pa >= u_arena && ur0_pa < u_arena + 32ULL * VPHONE_T8110_SHADOW_PAGE_SIZE, "shadow TTBR0 in arena");
    /* Verify 2-level T0SZ=28 direct rebuild using u_t0_l2 as root. */
    const uint64_t tcr_t0sz28 = (1ULL << 30) | (25ULL << 16) | (2ULL << 14) | 28ULL;
    CHECK(vphone_t8110_ap_shadow_rebuild_direct(&ush, u_t0_l2, u_k_l1, tcr_t0sz28,
                                                sprr_el0_user, sprr_el1, false, false,
                                                u_ram, u_ram_base, u_ram_size, &ur0, &ur1),
          "H28 2-level T0SZ=28 direct rebuild");
    CHECK(ush.last_ttbr0_leaf_count == 1ULL, "expected 1 TTBR0 leaf under T0SZ=28");
    /* Preallocated, empty L3 tables in a sparse shared region must not
     * exhaust the bank. A subsequent fault must see newly populated PTEs. */
    const uint64_t empty_pa = u_ram_base + 7ULL * VPHONE_T8110_SHADOW_PAGE_SIZE;
    for (unsigned i = 0; i < 512; ++i) {
        uv = empty_pa | 3ULL;
        memcpy(u_ram + (u_t0_l2 - u_ram_base) + i * 8, &uv, sizeof(uv));
    }
    CHECK(vphone_t8110_ap_shadow_rebuild_direct(&ush, u_t0_l2, u_k_l1, tcr_t0sz28,
                                                sprr_el0_user, sprr_el1, false, false,
                                                u_ram, u_ram_base, u_ram_size, &ur0, &ur1) &&
          ush.last_ttbr0_leaf_count == 0 && ush.last_pages_used == 4, "sparse TTBR0 tables");
    uv = u_t0_l3 | 3ULL;
    memcpy(u_ram + (u_t0_l2 - u_ram_base) + 511 * 8, &uv, sizeof(uv));
    vphone_t8110_ap_shadow_invalidate_cache(&ush);
    CHECK(vphone_t8110_ap_shadow_rebuild_direct(&ush, u_t0_l2, u_k_l1, tcr_t0sz28,
                                                sprr_el0_user, sprr_el1, false, true,
                                                u_ram, u_ram_base, u_ram_size, &ur0, &ur1) &&
          ush.last_ttbr0_leaf_count == 1 && ush.last_pages_used == 5, "sparse TTBR0 refresh");
    free(u_ram);

    /* H28: 3-slot byte-exact incremental memcmp shadow cache (unchanged hit + single-PTE mutation). */
    const size_t inc_ram_size = 540U * VPHONE_T8110_SHADOW_PAGE_SIZE;
    uint8_t *inc_ram = (uint8_t *)calloc(1U, inc_ram_size);
    CHECK(inc_ram != NULL, "calloc incremental shadow RAM");
    const uint64_t inc_l1 = u_ram_base + 1ULL * VPHONE_T8110_SHADOW_PAGE_SIZE;
    const uint64_t inc_l2 = u_ram_base + 2ULL * VPHONE_T8110_SHADOW_PAGE_SIZE;
    const uint64_t inc_l3 = u_ram_base + 3ULL * VPHONE_T8110_SHADOW_PAGE_SIZE;
    const uint64_t inc_arena = u_ram_base + 16ULL * VPHONE_T8110_SHADOW_PAGE_SIZE;
    uv = inc_l2 | 3ULL; memcpy(inc_ram + (inc_l1 - u_ram_base) + 7U * 8U, &uv, 8U);
    uv = inc_l3 | 3ULL; memcpy(inc_ram + (inc_l2 - u_ram_base) + 0U * 8U, &uv, 8U);
    uv = idx10_pte;     memcpy(inc_ram + (inc_l3 - u_ram_base) + 0U * 8U, &uv, 8U);
    vphone_t8110_ap_shadow_t ish;
    CHECK(vphone_t8110_ap_shadow_init(&ish, inc_arena, 512ULL * VPHONE_T8110_SHADOW_PAGE_SIZE), "inc shadow init");
    vphone_t8110_ap_shadow_enable_incremental(&ish);
    CHECK(vphone_t8110_ap_shadow_rebuild_direct(&ish, u_ram_base, inc_l1, tcr_a0, 0ULL, sprr_el1, false, true,
                                                inc_ram, u_ram_base, inc_ram_size, &ur0, &ur1), "inc cold build");
    CHECK(ish.rebuilds == 1ULL && ish.cache_hits == 0ULL && ish.last_leaf_count == 1ULL, "inc cold stats");
    vphone_t8110_ap_shadow_invalidate_cache(&ish);
    CHECK(vphone_t8110_ap_shadow_rebuild_direct(&ish, u_ram_base, inc_l1, tcr_a0, 0ULL, sprr_el1, false, true,
                                                inc_ram, u_ram_base, inc_ram_size, &ur0, &ur1), "inc unchanged hit");
    CHECK(ish.rebuilds == 1ULL && ish.cache_hits == 1ULL && ish.last_leaf_count == 1ULL, "inc unchanged stats");
    /* Mutate one single PTE in L3 and verify incremental memcmp detects and updates it immediately. */
    uv = idx10_pte + 0x4000ULL;
    memcpy(inc_ram + (inc_l3 - u_ram_base) + 1U * 8U, &uv, 8U);
    vphone_t8110_ap_shadow_invalidate_cache(&ish);
    CHECK(vphone_t8110_ap_shadow_rebuild_direct(&ish, u_ram_base, inc_l1, tcr_a0, 0ULL, sprr_el1, false, true,
                                                inc_ram, u_ram_base, inc_ram_size, &ur0, &ur1), "inc mutated rebuild");
    CHECK(ish.rebuilds == 2ULL && ish.last_leaf_count == 2ULL, "inc mutated leaf count");
    vphone_t8110_ap_shadow_destroy(&ish);
    free(inc_ram);

    printf("[PASS] Test 1: C11 4-bit SPRR shadow PT synthesizer (TTBR1+TTBR0 sub-page/2-level, cache, ASID) & CHRP v1 NVRAM\n");
}

/* ==================== Test 2: Guard Decoder, 16 KiB PT Walker & VBAR Stub Finder ==================== */

static void test2_ap_guard_decoder_walker_and_vbar_stub(void) {
    vphone_t8110_decoded_insn_t dec;

    vphone_t8110_ap_cpu_sysregs_t cpu = {
        .sprr_config = 0xff, .sprr_umask0 = 0x40000, .sprr_umask1 = 0x40010,
        .sprr_perm_el0 = 0x2010002030100000ULL,
    };
    uint64_t ro = cpu.sprr_perm_el0, rw = ro | (1ULL << 36);
    CHECK(vphone_t8110_ap_el0_sprr_write_allowed(&cpu, rw), "EL0 data-const RO -> RW");
    cpu.sprr_perm_el0 = rw;
    CHECK(vphone_t8110_ap_el0_sprr_write_allowed(&cpu, ro), "EL0 data-const RW -> RO");
    for (unsigned bit = 0; bit < 64; ++bit) {
        CHECK(vphone_t8110_ap_el0_sprr_write_allowed(&cpu, rw ^ (1ULL << bit)) == (bit == 36),
              "unexpected user SPRR change at bit %u", bit);
    }
    cpu.guarded = true;
    CHECK(!vphone_t8110_ap_el0_sprr_write_allowed(&cpu, ro), "guarded write");
    cpu.guarded = false;
    cpu.sprr_umask0 = 0;
    CHECK(!vphone_t8110_ap_el0_sprr_write_allowed(&cpu, ro), "unauthorized SPRR write");

    vphone_t8110_ap_decode_insn(0x00201420U, &dec);
    CHECK(dec.kind == VPHONE_T8110_INSN_GENTER && dec.imm == 0U, "decode genter #0");
    vphone_t8110_ap_decode_insn(0x00201421U, &dec);
    CHECK(dec.kind == VPHONE_T8110_INSN_GENTER && dec.imm == 1U, "decode genter #1");
    vphone_t8110_ap_decode_insn(0x0020143fU, &dec);
    CHECK(dec.kind == VPHONE_T8110_INSN_GENTER && dec.imm == 31U, "decode genter #31");
    vphone_t8110_ap_decode_insn(0x00201400U, &dec);
    CHECK(dec.kind == VPHONE_T8110_INSN_GEXIT, "decode gexit");
    vphone_t8110_ap_decode_insn(0x00201462U, &dec);
    CHECK(dec.kind == VPHONE_T8110_INSN_APPLE_BARRIER, "decode Apple barrier 0x00201462");
    vphone_t8110_ap_decode_insn(0xd503201fU, &dec);
    CHECK(dec.kind == VPHONE_T8110_INSN_OTHER, "decode nop");

    /* msr TPIDR_EL2, x8 (0xD51CD048) & mrs x9, TPIDR_EL2 (0xD53CD049). */
    vphone_t8110_ap_decode_insn(0xd51cd048U, &dec);
    CHECK(dec.kind == VPHONE_T8110_INSN_SYSREG && !dec.sysreg.is_read &&
          dec.sysreg.op0 == 3U && dec.sysreg.op1 == 4U && dec.sysreg.crn == 13U &&
          dec.sysreg.crm == 0U && dec.sysreg.op2 == 2U && dec.sysreg.rt == 8U,
          "decode msr TPIDR_EL2, x8");
    vphone_t8110_ap_decode_insn(0xd53cd049U, &dec);
    CHECK(dec.kind == VPHONE_T8110_INSN_SYSREG && dec.sysreg.is_read &&
          dec.sysreg.op0 == 3U && dec.sysreg.op1 == 4U && dec.sysreg.crn == 13U &&
          dec.sysreg.crm == 0U && dec.sysreg.op2 == 2U && dec.sysreg.rt == 9U,
          "decode mrs x9, TPIDR_EL2");

    /* EL2 sysreg bank round-trip + lower exception capture. */
    vphone_t8110_ap_sysregs_t sr;
    vphone_t8110_ap_sysregs_profile_t prof = vphone_t8110_ap_sysregs_profile_full();
    vphone_t8110_ap_sysregs_init(&sr, &prof);
    vphone_t8110_sysreg_trap_t bp = {.op0 = 3, .op1 = 6, .crn = 15, .crm = 0, .op2 = 4};
    uint64_t bp_value = 0x123456789ULL;
    CHECK(vphone_t8110_ap_sysregs_hook(&bp, &bp_value, &sr), "S3_6_C15_C0_4 write");
    bp.is_read = true;
    bp.cpu_id = 1;
    CHECK(vphone_t8110_ap_sysregs_hook(&bp, &bp_value, &sr) && !bp_value, "per-core register isolation");
    bp.cpu_id = 0;
    CHECK(vphone_t8110_ap_sysregs_hook(&bp, &bp_value, &sr) && bp_value == 0x123456789ULL,
          "S3_6_C15_C0_4 readback");
    vphone_t8110_decoded_insn_t wr_tpidr, rd_tpidr;
    vphone_t8110_ap_decode_insn(0xd51cd048U, &wr_tpidr);
    vphone_t8110_ap_decode_insn(0xd53cd049U, &rd_tpidr);
    uint64_t val = 0ULL;
    CHECK(vphone_t8110_ap_sysregs_write_el2(&sr, 0U, &wr_tpidr.sysreg, 0xfffffff007c32080ULL), "write TPIDR_EL2");
    CHECK(vphone_t8110_ap_sysregs_read_el2(&sr, 0U, &rd_tpidr.sysreg, &val) && val == 0xfffffff007c32080ULL,
          "read TPIDR_EL2");
    CHECK(vphone_t8110_ap_sysregs_capture_lower_exception(&sr, 0U, 0x56000000ULL, 0xfffffff017bb4010ULL,
                                                          0x13c0ULL, 0x100ULL), "capture lower exc");
    vphone_t8110_ap_cpu_sysregs_t snap;
    CHECK(vphone_t8110_ap_sysregs_snapshot_cpu(&sr, 0U, &snap) &&
          snap.emulated_el2_ops == 2ULL && snap.esr_gl1 == 0x56000000ULL &&
          snap.elr_gl1 == 0xfffffff017bb4010ULL && snap.far_gl1 == 0x100ULL,
          "EL2/GL1 snapshot mismatch");
    vphone_t8110_ap_sysregs_destroy(&sr);

    /* 16 KiB 3-level PT walker (page + 32 MiB block + 41-bit out-of-range rejection). */
    const uint64_t tcr = (1ULL << 30) | (25ULL << 16) | (2ULL << 14) | 25ULL;
    const uint64_t l1_pa = 0x800010000ULL;
    const uint64_t l2_pa = 0x800020000ULL;
    const uint64_t l3_pa = 0x800030000ULL;
    const uint64_t page_pa = 0x807bc0000ULL;
    const uint64_t block_pa = 0x804000000ULL;
    const uint64_t va_page = 0xfffffff007bc1234ULL;
    const uint64_t va_block = 0xfffffff004005678ULL;
    const uint64_t leaf_pte = page_pa | 0x603ULL;
    const uint64_t block_pte = block_pa | 0x601ULL;

    fake_pt_mem_t mem;
    memset(&mem, 0, sizeof(mem));
    fake_pt_write_u64(l1_pa + ((va_page >> 36) & 7ULL) * 8ULL, l2_pa | 3ULL, &mem);
    fake_pt_write_u64(l2_pa + ((va_page >> 25) & 0x7ffULL) * 8ULL, l3_pa | 3ULL, &mem);
    fake_pt_write_u64(l3_pa + ((va_page >> 14) & 0x7ffULL) * 8ULL, leaf_pte, &mem);
    fake_pt_write_u64(l2_pa + ((va_block >> 25) & 0x7ffULL) * 8ULL, block_pte, &mem);

    uint64_t out_pa = 0ULL, out_pte = 0ULL;
    CHECK(vphone_t8110_ap_lookup_leaf(va_page, tcr, 0ULL, l1_pa, fake_pt_read_u64, &mem, &out_pa, &out_pte) &&
          out_pa == page_pa + 0x1234ULL && out_pte == leaf_pte, "L3 leaf walk failed");
    CHECK(vphone_t8110_ap_lookup_leaf(va_block, tcr, 0ULL, l1_pa, fake_pt_read_u64, &mem, &out_pa, &out_pte) &&
          out_pa == block_pa + 0x5678ULL && out_pte == block_pte, "L2 block walk failed");
    CHECK(!vphone_t8110_ap_lookup_leaf(0xfffffe0007bc1234ULL, tcr, 0ULL, l1_pa, fake_pt_read_u64, &mem, &out_pa, &out_pte),
          "41-bit VA must fail under T1SZ=25");

    /* Dynamic SPTM `bti c; mrs x0, VBAR_EL1; ret` stub discovery: none, unique, duplicate. */
    uint8_t fake_sptm[0x1000];
    memset(fake_sptm, 0, sizeof(fake_sptm));
    const uint64_t ram_base = 0x800000000ULL;
    const uint64_t mon_va = 0xfffffff004000000ULL;
    CHECK(vphone_t8110_find_sptm_read_vbar_va(fake_sptm, ram_base, sizeof(fake_sptm),
                                              ram_base, mon_va, ram_base + sizeof(fake_sptm)) == 0ULL,
          "empty buffer must return 0");
    const uint32_t stub[3] = { 0xd503245fU, 0xd538c000U, 0xd65f03c0U };
    memcpy(fake_sptm + 0x120U, stub, sizeof(stub));
    CHECK(vphone_t8110_find_sptm_read_vbar_va(fake_sptm, ram_base, sizeof(fake_sptm),
                                              ram_base, mon_va, ram_base + sizeof(fake_sptm)) == mon_va + 0x124ULL,
          "unique stub match mismatch");
    memcpy(fake_sptm + 0x300U, stub, sizeof(stub));
    CHECK(vphone_t8110_find_sptm_read_vbar_va(fake_sptm, ram_base, sizeof(fake_sptm),
                                              ram_base, mon_va, ram_base + sizeof(fake_sptm)) == 0ULL,
          "duplicate stub match must return 0");

    /* Dynamic SPTM `bti c; msr VBAR_EL1, x0; ret` stub discovery: none, unique, duplicate. */
    memset(fake_sptm, 0, sizeof(fake_sptm));
    CHECK(vphone_t8110_find_sptm_write_vbar_va(fake_sptm, ram_base, sizeof(fake_sptm),
                                               ram_base, mon_va, ram_base + sizeof(fake_sptm)) == 0ULL,
          "empty write-vbar buffer must return 0");
    const uint32_t wstub[3] = { 0xd503245fU, 0xd518c000U, 0xd65f03c0U };
    memcpy(fake_sptm + 0x220U, wstub, sizeof(wstub));
    CHECK(vphone_t8110_find_sptm_write_vbar_va(fake_sptm, ram_base, sizeof(fake_sptm),
                                               ram_base, mon_va, ram_base + sizeof(fake_sptm)) == mon_va + 0x224ULL,
          "unique write-vbar stub match mismatch");
    memcpy(fake_sptm + 0x400U, wstub, sizeof(wstub));
    CHECK(vphone_t8110_find_sptm_write_vbar_va(fake_sptm, ram_base, sizeof(fake_sptm),
                                               ram_base, mon_va, ram_base + sizeof(fake_sptm)) == 0ULL,
          "duplicate write-vbar stub match must return 0");

    /* Dynamic SPTM `tlbi vmalle1; dsb sy; isb; ret` discovery: none, unique, duplicate. */
    memset(fake_sptm, 0, sizeof(fake_sptm));
    CHECK(vphone_t8110_find_sptm_tlbi_va(fake_sptm, ram_base, sizeof(fake_sptm),
                                         ram_base, mon_va, ram_base + sizeof(fake_sptm)) == 0ULL,
          "empty tlbi buffer must return 0");
    const uint32_t tlbi_stub[4] = { 0xd508871fU, 0xd5033f9fU, 0xd5033fdfU, 0xd65f03c0U };
    memcpy(fake_sptm + 0x340U, tlbi_stub, sizeof(tlbi_stub));
    CHECK(vphone_t8110_find_sptm_tlbi_va(fake_sptm, ram_base, sizeof(fake_sptm),
                                         ram_base, mon_va, ram_base + sizeof(fake_sptm)) == mon_va + 0x340ULL,
          "unique tlbi stub match mismatch");
    memcpy(fake_sptm + 0x640U, tlbi_stub, sizeof(tlbi_stub));
    CHECK(vphone_t8110_find_sptm_tlbi_va(fake_sptm, ram_base, sizeof(fake_sptm),
                                         ram_base, mon_va, ram_base + sizeof(fake_sptm)) == 0ULL,
          "duplicate tlbi stub match must return 0");

    /* Dynamic SPTM cold secondary CPU entry discovery: none, unique, duplicate. */
    memset(fake_sptm, 0, sizeof(fake_sptm));
    CHECK(vphone_t8110_find_sptm_secondary_entry_pa(fake_sptm, ram_base, sizeof(fake_sptm),
                                                    ram_base, ram_base + sizeof(fake_sptm)) == 0ULL,
          "empty secondary-entry buffer must return 0");
    const uint32_t sec_stub[4] = { 0xaa1f03fbU, 0xd510109fU, 0xd5034fdfU, 0xd53800afU };
    memcpy(fake_sptm + 0x408U, sec_stub, sizeof(sec_stub));
    CHECK(vphone_t8110_find_sptm_secondary_entry_pa(fake_sptm, ram_base, sizeof(fake_sptm),
                                                    ram_base, ram_base + sizeof(fake_sptm)) == ram_base + 0x408ULL,
          "unique secondary-entry match mismatch");
    memcpy(fake_sptm + 0x800U, sec_stub, sizeof(sec_stub));
    CHECK(vphone_t8110_find_sptm_secondary_entry_pa(fake_sptm, ram_base, sizeof(fake_sptm),
                                                    ram_base, ram_base + sizeof(fake_sptm)) == 0ULL,
          "duplicate secondary-entry match must return 0");

    /* Per-vCPU 64 MiB shadow arena partition sanity (8 disjoint 8 MiB slices). */
    CHECK(VPHONE_T8110_SHADOW_ARENA_SIZE_LARGE == (64ULL << 20) &&
          (VPHONE_T8110_SHADOW_ARENA_SIZE_LARGE / VPHONE_T8110_AP_SYSREGS_MAX_CPUS) == (8ULL << 20),
          "expected 64 MiB large shadow arena partitioned into 8x 8 MiB slices");

    /* H28: sub-page TTBR0 PT lookup (T0SZ=21, +0x800), CTRR-A bounds, TrustCache v2 merge, root snapshot name. */
    {
        fake_pt_mem_t umem;
        memset(&umem, 0, sizeof(umem));
        const uint64_t u_l1 = 0x800040800ULL;
        const uint64_t u_l2 = 0x800050000ULL;
        const uint64_t u_l3 = 0x800060000ULL;
        const uint64_t u_pg = 0x800070000ULL;
        const uint64_t u_va = 0x16f717e20ULL; /* L1=0, L2=183, L3=197, off=0x3e20 */
        fake_pt_write_u64(u_l1 + 0ULL * 8ULL, u_l2 | 3ULL, &umem);
        fake_pt_write_u64(u_l2 + ((u_va >> 25) & 0x7ffULL) * 8ULL, u_l3 | 3ULL, &umem);
        fake_pt_write_u64(u_l3 + ((u_va >> 14) & 0x7ffULL) * 8ULL, u_pg | 0x603ULL, &umem);
        const uint64_t tcr21 = (1ULL << 30) | (25ULL << 16) | (2ULL << 14) | 21ULL;
        uint64_t upa = 0ULL, upte = 0ULL;
        CHECK(vphone_t8110_ap_lookup_leaf(u_va, tcr21, (3ULL << 48) | u_l1, 0ULL,
                                          fake_pt_read_u64, &umem, &upa, &upte) &&
              upa == u_pg + (u_va & 0x3fffULL), "sub-page TTBR0 L1 walk failed");

        vphone_t8110_ap_sysregs_t csr;
        vphone_t8110_ap_sysregs_profile_t cprof = vphone_t8110_ap_sysregs_profile_full();
        vphone_t8110_ap_sysregs_init(&csr, &cprof);
        vphone_t8110_ap_sysregs_set_ctrr_range(&csr, 0x805000000ULL, 0x807000000ULL);
        vphone_t8110_sysreg_trap_t tr_lwr = { .cpu_id = 0U, .is_read = true, .op0 = 3U, .op1 = 4U, .crn = 15U, .crm = 2U, .op2 = 3U };
        vphone_t8110_sysreg_trap_t tr_upr = { .cpu_id = 0U, .is_read = true, .op0 = 3U, .op1 = 4U, .crn = 15U, .crm = 2U, .op2 = 4U };
        uint64_t clwr = 0ULL, cupr = 0ULL;
        CHECK(vphone_t8110_ap_sysregs_hook(&tr_lwr, &clwr, &csr) && clwr == 0x805000000ULL, "CTRR_A_LWR mismatch");
        CHECK(vphone_t8110_ap_sysregs_hook(&tr_upr, &cupr, &csr) && cupr == 0x807000000ULL, "CTRR_A_UPR mismatch");
        vphone_t8110_ap_sysregs_destroy(&csr);

        /* TrustCache v2 merge: dedup + strict ascending sort of base + extra CDHashes. */
        uint8_t base_tc[24U + 24U];
        memset(base_tc, 0, sizeof(base_tc));
        uint32_t ver2 = 2U, cnt1 = 1U;
        memcpy(base_tc + 0, &ver2, 4U);
        memcpy(base_tc + 20, &cnt1, 4U);
        memset(base_tc + 24, 0xbb, 20U);
        base_tc[24 + 20] = 2U;
        vphone_t8110_trustcache_entry_t extras[3];
        memset(extras, 0, sizeof(extras));
        memset(extras[0].cdhash, 0xdd, 20U); extras[0].hash_type = 2U;
        memset(extras[1].cdhash, 0xbb, 20U); extras[1].hash_type = 2U; /* duplicate of base */
        memset(extras[2].cdhash, 0x11, 20U); extras[2].hash_type = 2U;
        uint8_t *merged = NULL;
        size_t merged_len = 0U;
        uint32_t merged_cnt = 0U;
        CHECK(vphone_t8110_merge_trustcache_v2(base_tc, sizeof(base_tc), NULL, 0U, extras, 3U,
                                               &merged, &merged_len, &merged_cnt), "merge_trustcache_v2 failed");
        CHECK(merged_cnt == 3U && merged_len == 24U + 3U * 24U, "merged count/len mismatch: %u/%zu", merged_cnt, merged_len);
        CHECK(merged[24U] == 0x11U && merged[48U] == 0xbbU && merged[72U] == 0xddU, "merged sort/dedup order mismatch");
        free(merged);

        uint8_t rh_blob[16U + 48U];
        memset(rh_blob, 0, sizeof(rh_blob));
        uint32_t hlen = 48U;
        memcpy(rh_blob + 12U, &hlen, 4U);
        for (size_t i = 0; i < 48U; i++) rh_blob[16U + i] = (uint8_t)i;
        char snap_name[128] = "";
        CHECK(vphone_t8110_format_root_snapshot_name(rh_blob, sizeof(rh_blob), snap_name, sizeof(snap_name)),
              "format_root_snapshot_name failed");
        CHECK(strncmp(snap_name, "com.apple.os.update-000102030405", 32U) == 0 && strlen(snap_name) == 20U + 96U,
              "root snapshot name mismatch: '%s'", snap_name);
    }

    printf("[PASS] Test 2: C11 AP guard decoder, 16 KiB PT walker (TTBR1+TTBR0), CTRR-A, TrustCache v2 & SPTM finders\n");
}

/* ==================== Test 3: Live Real-Firmware 24A437 D16AP Direct Boot ==================== */

typedef struct {
    pthread_mutex_t lock;
    pthread_cond_t  cv;
    bool            exited;
    int             code;
    char            reason[64];
} live_exit_t;

static void live_on_exit(int code, const char *reason, void *ctx) {
    live_exit_t *e = (live_exit_t *)ctx;
    pthread_mutex_lock(&e->lock);
    e->exited = true;
    e->code = code;
    snprintf(e->reason, sizeof(e->reason), "%s", reason ? reason : "");
    pthread_cond_broadcast(&e->cv);
    pthread_mutex_unlock(&e->lock);
}

static void test3a_live_24a437_arm_init_gate(const char *fw_dir) {
    live_exit_t ex = {
        .lock = PTHREAD_MUTEX_INITIALIZER,
        .cv = PTHREAD_COND_INITIALIZER,
        .exited = false,
        .code = -1,
    };

    vphone_hv_config_t cfg = {0};
    cfg.board_kind = VPHONE_HV_BOARD_T8110_D16AP;
    cfg.fw_dir = fw_dir;
    cfg.t8110_direct_boot = true;
    cfg.t8110_boot_args = "";
    cfg.t8110_spawn_workers = false;
    cfg.cpu_count = 1U;
    cfg.memory_bytes = 256ULL << 20;
    cfg.net_fd = -1;
    cfg.gdb_port = -1;
    cfg.headless = true;
    cfg.on_exit = live_on_exit;
    cfg.on_exit_ctx = &ex;

    char err[256] = "";
    vphone_hv_session_t *s = vphone_hv_session_create(&cfg, err, sizeof(err));
    CHECK(s != NULL, "Test 3A: vphone_hv_session_create failed: %s", err);
    CHECK(vphone_hv_session_get_board_kind(s) == VPHONE_HV_BOARD_T8110_D16AP, "board_kind mismatch");

    vphone_t8110_board_t *board = vphone_hv_session_get_t8110_board(s);
    CHECK(board != NULL, "session board NULL");
    /* Gate AP sysregs at xnu_early (H25b baseline) to verify deterministic stop at XNU arm_init S3_4_C15_C5_0. */
    vphone_t8110_ap_sysregs_profile_t early_prof = vphone_t8110_ap_sysregs_profile_xnu_early();
    CHECK(vphone_t8110_board_enable_ap_sysregs(board, &early_prof) >= 0, "enable xnu_early profile");

    vphone_t8110_boot_layout_t layout;
    memset(&layout, 0, sizeof(layout));
    CHECK(vphone_hv_session_get_t8110_boot_layout(s, &layout), "get_t8110_boot_layout failed");
    CHECK(layout.region_count == 19U, "expected 19 staged regions (incl. PurpleGfxMem VRAM), got %u", layout.region_count);
    CHECK(layout.shadow_arena_size == VPHONE_T8110_SHADOW_ARENA_SIZE &&
          layout.uat_carveout_size == VPHONE_T8110_UAT_CARVEOUT_SIZE, "arena/carveout sizes mismatch");
    CHECK(layout.sptm_read_vbar_va != 0ULL, "failed to dynamically locate SPTM mrs VBAR_EL1 stub");
    CHECK(layout.sptm_write_vbar_va != 0ULL, "failed to dynamically locate SPTM msr VBAR_EL1 stub");
    CHECK(layout.sptm_tlbi_va != 0ULL, "failed to dynamically locate SPTM tlbi vmalle1 gadget");
    CHECK(layout.sptm_secondary_entry_pa != 0ULL, "failed to dynamically locate SPTM secondary entry PA");
    CHECK(layout.dart_count > 0U, "expected dart-id population on dart,t8110 nodes");

    CHECK(vphone_hv_session_start(s) == 0, "vphone_hv_session_start failed");

    struct timespec dl;
    clock_gettime(CLOCK_REALTIME, &dl);
    dl.tv_sec += 15;
    pthread_mutex_lock(&ex.lock);
    while (!ex.exited) {
        if (pthread_cond_timedwait(&ex.cv, &ex.lock, &dl) == ETIMEDOUT) break;
    }
    bool did_exit = ex.exited;
    int exit_code = ex.code;
    char exit_reason[64];
    snprintf(exit_reason, sizeof(exit_reason), "%s", ex.reason);
    pthread_mutex_unlock(&ex.lock);

    if (!did_exit) vphone_hv_session_stop(s);

    vphone_t8110_ap_guard_stats_t gs;
    memset(&gs, 0, sizeof(gs));
    CHECK(vphone_hv_session_get_t8110_boot_stats(s, &gs) && gs.valid, "get_t8110_boot_stats invalid");

    vphone_t8110_board_stats_t bs;
    memset(&bs, 0, sizeof(bs));
    vphone_t8110_board_get_stats(board, &bs);

    CHECK(did_exit && exit_code == 0 && strcmp(exit_reason, "systemWrite") == 0,
          "Test 3A unexpected exit: did_exit=%d code=%d reason='%s' pc=0x%llx sysreg='%s' panic='%s'",
          did_exit, exit_code, exit_reason, (unsigned long long)gs.last_stop_pc,
          gs.last_stop_sysreg, gs.panic_message);
    CHECK(!gs.guarded && gs.genter_count == 3ULL && gs.gexit_count == 3ULL &&
          gs.txm_svc_count == 22ULL && gs.amxidr_reads == 1ULL &&
          gs.ap_vmsa_ctl == 0x8000000000000011ULL &&
          gs.last_vector_base == 0xfffffff02acdc000ULL &&
          gs.last_stop_pc == 0xfffffff02aea6850ULL &&
          strcmp(gs.last_stop_sysreg, "S3_4_C15_C5_0") == 0 &&
          gs.panic_message[0] == '\0' && bs.unhandled_mmio == 0ULL,
          "Test 3A arm_init gate mismatch");

    vphone_hv_session_destroy(s);
    CHECK(waitpid(-1, NULL, WNOHANG) < 0 && errno == ECHILD, "leaked child after Test 3A");
    printf("[PASS] Test 3A: Deterministic 24A437 D16AP arm_init gate (genter=3 gexit=3 txm_svc=22 stop_pc=0x%llx %s)\n",
           (unsigned long long)gs.last_stop_pc, gs.last_stop_sysreg);
}

static bool test3b_all_h27_milestones_reached(vphone_t8110_board_t *board, char *uart_buf, size_t uart_cap) {
    size_t len = vphone_t8110_uart_copy_tx(vphone_t8110_board_uart(board), (uint8_t *)uart_buf, uart_cap - 1U);
    uart_buf[len] = '\0';
    if (strstr(uart_buf, "iBoot version:") == NULL) return false;
    if (strstr(uart_buf, "Darwin Image4 Extension Version 7.0.0") == NULL) return false;
    if (strstr(uart_buf, "AMFI: queried model name from device tree: iPhone14,4") == NULL) return false;
    if (strstr(uart_buf, "ApplePMGR: Started AppleT8110PMGR") == NULL) return false;
    if (strstr(uart_buf, "ApplePPM::start success") == NULL) return false;
    if (strstr(uart_buf, "AppleSEPManager::start(IOService *): registered") == NULL) return false;
    if (strstr(uart_buf, "AppleIDV::start returning, result = 1") == NULL) return false;
    if (strstr(uart_buf, "AppleS5L8940XI2CController::start: smc-i2c1") == NULL) return false;
    if (strstr(uart_buf, "AppleStonehengeBPIC::start success") == NULL) return false;
    /* H27 milestones: interrupt-driven SPMI gen2 -> PMU/RTC, APFS, ANS2 RTKit + CoastGuard NVMe -> BSD root. */
    if (strstr(uart_buf, "AppleDialogSPMIPMU::start: Primary PMU detected") == NULL) return false;
    if (strstr(uart_buf, "AppleARMRTC started!") == NULL) return false;
    if (strstr(uart_buf, "apfs_module_start:") == NULL) return false;
    if (strstr(uart_buf, "Found the ANS2Endpoint1") == NULL) return false;
    if (strstr(uart_buf, "Successfully enabled NVMe CoastGuard") == NULL) return false;
    if (strstr(uart_buf, "Successfully initialized NVMe drive") == NULL) return false;
    if (strstr(uart_buf, "IOGUIDPartitionScheme/Container@1") == NULL) return false;
    if (strstr(uart_buf, "BSD root: disk0s1, major 1, minor 1") == NULL) return false;
    if (strstr(uart_buf, "apfs: mountroot called!") == NULL) return false;

    vphone_t8110_board_stats_t bs;
    vphone_t8110_board_get_stats(board, &bs);
    if (bs.aic_events == 0ULL || !bs.ans_rtkit_ready ||
        bs.ans_nvme_cmds < 10ULL || bs.ans_nvme_reads < 6ULL) {
        return false;
    }

    vphone_t8110_ap_sysregs_t *sr = vphone_t8110_board_ap_sysregs(board);
    for (uint32_t cid = 1U; cid < VPHONE_T8110_CPU_CORE_COUNT; cid++) {
        vphone_t8110_ap_cpu_sysregs_t cs;
        if (!vphone_t8110_ap_sysregs_snapshot_cpu(sr, cid, &cs)) return false;
        if (cs.genter_count == 0ULL || cs.gexit_count == 0ULL ||
            cs.ap_vmsa_ctl != 0x8000000000000011ULL || cs.ipi_status_reads == 0ULL) {
            return false;
        }
    }
    return true;
}

static void test3b_live_24a437_xnu_6core_platform(const char *fw_dir, int run_index, int total_runs) {
    live_exit_t ex = {
        .lock = PTHREAD_MUTEX_INITIALIZER,
        .cv = PTHREAD_COND_INITIALIZER,
        .exited = false,
        .code = -1,
    };

    vphone_hv_config_t cfg = {0};
    cfg.board_kind = VPHONE_HV_BOARD_T8110_D16AP;
    cfg.fw_dir = fw_dir;
    cfg.t8110_direct_boot = true;
    cfg.t8110_boot_args = "serial=3 debug=0x14e -v keepsyms=1 rd=disk0s1";
    cfg.t8110_spawn_workers = false;
    cfg.cpu_count = VPHONE_T8110_CPU_CORE_COUNT; /* Full 6-core D16AP SMP: 4 Blizzard E + 2 Avalanche P */
    cfg.memory_bytes = VPHONE_T8110_DEFAULT_DIRECT_DRAM; /* 1 GiB + 64 MiB shadow arena (8 MiB/vCPU) */
    cfg.net_fd = -1;
    cfg.gdb_port = -1;
    cfg.headless = true;
    cfg.on_exit = live_on_exit;
    cfg.on_exit_ctx = &ex;

    char err[256] = "";
    vphone_hv_session_t *s = vphone_hv_session_create(&cfg, err, sizeof(err));
    CHECK(s != NULL, "Test 3B run %d/%d: vphone_hv_session_create failed: %s",
          run_index, total_runs, err);

    vphone_t8110_board_t *board = vphone_hv_session_get_t8110_board(s);
    CHECK(board != NULL, "session board NULL");
    vphone_t8110_uart_set_tx_cb(vphone_t8110_board_uart(board), NULL, NULL);

    vphone_t8110_boot_layout_t layout;
    memset(&layout, 0, sizeof(layout));
    CHECK(vphone_hv_session_get_t8110_boot_layout(s, &layout), "get_t8110_boot_layout failed");
    CHECK(layout.shadow_arena_size == VPHONE_T8110_SHADOW_ARENA_SIZE_LARGE,
          "expected 64 MiB shadow arena for 1 GiB direct boot, got 0x%llx",
          (unsigned long long)layout.shadow_arena_size);
    CHECK(layout.sptm_read_vbar_va != 0ULL && layout.sptm_write_vbar_va != 0ULL &&
          layout.sptm_tlbi_va != 0ULL && layout.sptm_secondary_entry_pa != 0ULL,
          "missing dynamic SPTM VBAR/TLBI/secondary anchors in layout");

    CHECK(vphone_hv_session_start(s) == 0, "vphone_hv_session_start failed");

    char *uart_text = (char *)calloc(1U, VPHONE_T8110_UART_TX_CAPTURE_CAP + 1U);
    CHECK(uart_text != NULL, "calloc uart_text");

    /* Poll every 100 ms until all 6-core SMP + D16AP platform milestones are live (max 60 s for ASan). */
    bool milestones_hit = false;
    bool early_exit = false;
    struct timespec start_ts, now_ts;
    clock_gettime(CLOCK_MONOTONIC, &start_ts);
    while (true) {
        pthread_mutex_lock(&ex.lock);
        early_exit = ex.exited;
        pthread_mutex_unlock(&ex.lock);
        if (early_exit) break;

        if (test3b_all_h27_milestones_reached(board, uart_text, VPHONE_T8110_UART_TX_CAPTURE_CAP + 1U)) {
            milestones_hit = true;
            break;
        }
        clock_gettime(CLOCK_MONOTONIC, &now_ts);
        double elapsed = (double)(now_ts.tv_sec - start_ts.tv_sec) +
                         (double)(now_ts.tv_nsec - start_ts.tv_nsec) * 1e-9;
        if (elapsed >= 60.0) break;
        usleep(100000);
    }

    if (!early_exit) {
        vphone_hv_session_stop(s);
        struct timespec dl;
        clock_gettime(CLOCK_REALTIME, &dl);
        dl.tv_sec += 10;
        pthread_mutex_lock(&ex.lock);
        while (!ex.exited) {
            if (pthread_cond_timedwait(&ex.cv, &ex.lock, &dl) == ETIMEDOUT) break;
        }
        pthread_mutex_unlock(&ex.lock);
    }

    pthread_mutex_lock(&ex.lock);
    bool did_exit = ex.exited;
    int exit_code = ex.code;
    char exit_reason[64];
    snprintf(exit_reason, sizeof(exit_reason), "%s", ex.reason);
    pthread_mutex_unlock(&ex.lock);

    vphone_t8110_ap_guard_stats_t gs;
    memset(&gs, 0, sizeof(gs));
    CHECK(vphone_hv_session_get_t8110_boot_stats(s, &gs) && gs.valid,
          "get_t8110_boot_stats returned invalid");

    vphone_t8110_board_stats_t bs;
    memset(&bs, 0, sizeof(bs));
    vphone_t8110_board_get_stats(board, &bs);

    size_t uart_len = vphone_t8110_uart_copy_tx(vphone_t8110_board_uart(board),
                                                (uint8_t *)uart_text,
                                                VPHONE_T8110_UART_TX_CAPTURE_CAP);
    uart_text[uart_len] = '\0';

    CHECK(milestones_hit && did_exit && exit_code == 0,
          "Test 3B run %d/%d failed: milestones=%d early=%d did_exit=%d code=%d reason='%s' pc=0x%llx "
          "ipa=0x%llx esr=0x%llx insn=0x%08x guarded=%d unhandled_mmio=%llu last_unhandled=0x%llx sr_unhandled=%llu aic=%llu uart_len=%zu panic='%s'",
          run_index, total_runs, milestones_hit, early_exit, did_exit, exit_code, exit_reason,
          (unsigned long long)gs.last_stop_pc, (unsigned long long)gs.last_stop_ipa,
          (unsigned long long)gs.last_stop_esr, gs.last_stop_insn, gs.guarded ? 1 : 0,
          (unsigned long long)bs.unhandled_mmio, (unsigned long long)bs.last_unhandled_ipa,
          (unsigned long long)bs.sysreg_traps_unhandled, (unsigned long long)bs.aic_events,
          uart_len, gs.panic_message);

    /* Strict H27 invariants: zero unhandled MMIO, zero unhandled sysregs, zero panics, zero SPMI/NVRAM errors,
     * ANS2 RTKit + CoastGuard NVMe online, BSD root disk0s1 + apfs mountroot reached, all 6 cores online. */
    CHECK(bs.unhandled_mmio == 0ULL, "expected strict unhandled_mmio==0, got %llu (last=0x%llx)",
          (unsigned long long)bs.unhandled_mmio, (unsigned long long)bs.last_unhandled_ipa);
    CHECK(bs.sysreg_traps_unhandled == 0ULL && bs.sysreg_traps_handled > 100000ULL,
          "unexpected sysreg stats: handled=%llu unhandled=%llu",
          (unsigned long long)bs.sysreg_traps_handled, (unsigned long long)bs.sysreg_traps_unhandled);
    CHECK(bs.aic_events > 0ULL, "expected live AIC2 hardware IRQ deliveries");
    CHECK(bs.ans_rtkit_ready && bs.ans_nvme_cmds >= 10ULL && bs.ans_nvme_reads >= 6ULL,
          "expected live ANS2 storage stats: rtk=%d cmds=%llu r=%llu",
          bs.ans_rtkit_ready ? 1 : 0, (unsigned long long)bs.ans_nvme_cmds, (unsigned long long)bs.ans_nvme_reads);
    CHECK(strstr(uart_text, "parity_rcv") == NULL && strstr(uart_text, "Failed to restore shadow") == NULL,
          "unexpected SPMI parity or NVMe NVRAM error in UART output");
    CHECK(gs.panic_message[0] == '\0', "unexpected panic message: '%s'", gs.panic_message);
    CHECK(gs.txm_svc_count >= 72ULL, "expected txm_svc_count>=72, got %llu", (unsigned long long)gs.txm_svc_count);
    CHECK(gs.genter_count >= 10000ULL && gs.genter_count >= gs.gexit_count &&
          (gs.genter_count - gs.gexit_count) <= 1ULL,
          "expected balanced genter/gexit >= 10000, got %llu/%llu",
          (unsigned long long)gs.genter_count, (unsigned long long)gs.gexit_count);
    CHECK(gs.ap_vmsa_ctl == 0x8000000000000011ULL &&
          (gs.last_vector_base == 0xfffffff02acdc000ULL || gs.last_vector_base == 0xfffffff007c24000ULL),
          "unexpected VMSA/VBAR: ap_vmsa_ctl=0x%llx vbar=0x%llx",
          (unsigned long long)gs.ap_vmsa_ctl, (unsigned long long)gs.last_vector_base);
    CHECK(gs.shadow_cache_hits > 0ULL && gs.guest_sync_vectors_forwarded > 0ULL &&
          gs.ipi_status_reads > 0ULL && gs.tlbi_flushes > 0ULL,
          "expected live shadow cache hits (%llu), sync vectors (%llu), Fast-IPI reads (%llu), and TLBI flushes (%llu)",
          (unsigned long long)gs.shadow_cache_hits,
          (unsigned long long)gs.guest_sync_vectors_forwarded,
          (unsigned long long)gs.ipi_status_reads,
          (unsigned long long)gs.tlbi_flushes);

    /* Verify all 5 secondary cores (cpu1..3 Blizzard E + cpu4..5 Avalanche P) completed SPTM->XNU bring-up. */
    vphone_t8110_ap_sysregs_t *sr = vphone_t8110_board_ap_sysregs(board);
    uint64_t total_ipi_reads = gs.ipi_status_reads;
    for (uint32_t cid = 1U; cid < VPHONE_T8110_CPU_CORE_COUNT; cid++) {
        vphone_t8110_ap_cpu_sysregs_t cs;
        CHECK(vphone_t8110_ap_sysregs_snapshot_cpu(sr, cid, &cs), "snapshot cpu%u", cid);
        CHECK(cs.genter_count >= 1ULL && cs.gexit_count >= 1ULL &&
              cs.ap_vmsa_ctl == 0x8000000000000011ULL && cs.ipi_status_reads > 0ULL,
              "cpu%u incomplete SMP bring-up: ge=%llu gx=%llu vmsa=0x%llx ipi=%llu",
              cid, (unsigned long long)cs.genter_count, (unsigned long long)cs.gexit_count,
              (unsigned long long)cs.ap_vmsa_ctl, (unsigned long long)cs.ipi_status_reads);
        total_ipi_reads += cs.ipi_status_reads;
    }

    free(uart_text);
    vphone_hv_session_destroy(s);
    CHECK(waitpid(-1, NULL, WNOHANG) < 0 && errno == ECHILD,
          "leaked child process after Test 3B destroy");

    printf("[PASS] Test 3B (run %d/%d): Live unmodified 24A437 D16AP 6-core SMP + H27 SPMI/ANS2/NVMe/BSD-root boot — "
           "smp=6/6 mmio=(%llu/%llu unhandled=0) sysreg=(%llu/0) aic=%llu ans=(rtk=%d cmds=%llu r=%llu) "
           "genter=%llu txm_svc=%llu tlbi=%llu ipi_all=%llu uart_bytes=%zu panic=\"\"\n",
           run_index, total_runs,
           (unsigned long long)bs.mmio_reads, (unsigned long long)bs.mmio_writes,
           (unsigned long long)bs.sysreg_traps_handled, (unsigned long long)bs.aic_events,
           bs.ans_rtkit_ready ? 1 : 0, (unsigned long long)bs.ans_nvme_cmds, (unsigned long long)bs.ans_nvme_reads,
           (unsigned long long)gs.genter_count, (unsigned long long)gs.txm_svc_count,
           (unsigned long long)gs.tlbi_flushes, (unsigned long long)total_ipi_reads, uart_len);
}

/* ==================== H28 Pure-C11 arm64e Mach-O + CodeSig v20400 + APFS RAMDisk Builder ==================== */

/* Minimal arm64e MH_DYLINKER (/usr/lib/dyld): reads slid /sbin/launchd mach_header_64* at [sp],
 * locates LC_MAIN (0x80000028), and branches directly to mh + entryoff. */
static const uint32_t k_h28_dyld_text[17] = {
    0xf94003e0U, 0xb9401001U, 0x91008002U, 0x52800503U, 0x72b00003U, 0x34000161U,
    0xb9400044U, 0x6b03009fU, 0x540000a0U, 0xb9400445U, 0x8b050042U, 0x51000421U,
    0x17fffff9U, 0xf9400444U, 0x8b040005U, 0xd61f00a0U, 0x14000000U,
};

/* Minimal arm64e PIE MH_EXECUTE (/sbin/launchd): open("/dev/console"), getpid(), write(),
 * __DATA RW readback, sysctl(HW_MACHINE, KERN_OSRELEASE, HW_NCPU), fork()+CoW __DATA write+
 * _exit(0x2A), wait4() reap, then select(1s) idle loop so PID 1 never exits. */
static const uint32_t k_h28_launchd_text[192] = {
    0xd10403ffU, 0x90000000U, 0x910c0000U, 0x52800041U, 0x52800002U, 0xd28000b0U,
    0xd4001001U, 0x54000062U, 0xaa0003f3U, 0x14000002U, 0xd2800033U, 0xd2800290U,
    0xd4001001U, 0xaa0003f4U, 0x90000001U, 0x910c3421U, 0xd28004a2U, 0xaa1303e0U,
    0xd2800090U, 0xd4001001U, 0x1100c288U, 0x390003e8U, 0x52800148U, 0x390007e8U,
    0xaa1303e0U, 0x910003e1U, 0xd2800042U, 0xd2800090U, 0xd4001001U, 0x90000029U,
    0x91000129U, 0xd289050aU, 0xf2b0220aU, 0xf900012aU, 0xf940012bU, 0xeb0b015fU,
    0x54000ee1U, 0x528000c8U, 0xb90013e8U, 0x52800028U, 0xb90017e8U, 0xd2800808U,
    0xf9000fe8U, 0x910043e0U, 0x52800041U, 0x910103e2U, 0x910063e3U, 0xd2800004U,
    0xd2800005U, 0xd2801950U, 0xd4001001U, 0x540008e2U, 0x90000001U, 0x910cc821U,
    0xd2800282U, 0xaa1303e0U, 0xd2800090U, 0xd4001001U, 0xf9400fe2U, 0xd1000442U,
    0x910103e1U, 0xaa1303e0U, 0xd2800090U, 0xd4001001U, 0x52800028U, 0xb90013e8U,
    0x52800048U, 0xb90017e8U, 0xd2800808U, 0xf9000fe8U, 0x910043e0U, 0x52800041U,
    0x910103e2U, 0x910063e3U, 0xd2800004U, 0xd2800005U, 0xd2801950U, 0xd4001001U,
    0x54000582U, 0x90000001U, 0x910d1821U, 0xd2800082U, 0xaa1303e0U, 0xd2800090U,
    0xd4001001U, 0xf9400fe2U, 0xd1000442U, 0x910103e1U, 0xaa1303e0U, 0xd2800090U,
    0xd4001001U, 0x528000c8U, 0xb90013e8U, 0x52800068U, 0xb90017e8U, 0xd2800088U,
    0xf9000fe8U, 0x910043e0U, 0x52800041U, 0x910083e2U, 0x910063e3U, 0xd2800004U,
    0xd2800005U, 0xd2801950U, 0xd4001001U, 0x54000222U, 0x90000001U, 0x910d2821U,
    0xd28000c2U, 0xaa1303e0U, 0xd2800090U, 0xd4001001U, 0xb94023e8U, 0x1100c108U,
    0x390003e8U, 0x52800148U, 0x390007e8U, 0xaa1303e0U, 0x910003e1U, 0xd2800042U,
    0xd2800090U, 0xd4001001U, 0xd2800050U, 0xd4001001U, 0x540003e2U, 0xb5000521U,
    0xaa0003f5U, 0x9100a3e1U, 0xb900003fU, 0x52800002U, 0xd2800003U, 0xd28000f0U,
    0xd4001001U, 0x90000001U, 0x910dd021U, 0xd2800482U, 0xaa1303e0U, 0xd2800090U,
    0xd4001001U, 0xb9402be8U, 0x530c3d09U, 0x53082d0aU, 0x9000000bU, 0x910e616bU,
    0x38696969U, 0x386a696aU, 0x390003e9U, 0x390007eaU, 0x52800148U, 0x39000be8U,
    0xaa1303e0U, 0x910003e1U, 0xd2800062U, 0xd2800090U, 0xd4001001U, 0xd2800028U,
    0xf9001be8U, 0xf9001fffU, 0xd2800000U, 0xd2800001U, 0xd2800002U, 0xd2800003U,
    0x9100c3e4U, 0xd2800bb0U, 0xd4001001U, 0x17fffff6U, 0x90000029U, 0x91000129U,
    0xd297ddeaU, 0xf900012aU, 0xd2800290U, 0xd4001001U, 0xaa0003f6U, 0x90000001U,
    0x910d4021U, 0xd2800482U, 0xaa1303e0U, 0xd2800090U, 0xd4001001U, 0x1100c2c8U,
    0x390003e8U, 0x52800148U, 0x390007e8U, 0xaa1303e0U, 0x910003e1U, 0xd2800042U,
    0xd2800090U, 0xd4001001U, 0xd2800540U, 0xd2800030U, 0xd4001001U, 0x17ffffe7U,
};

static const uint8_t k_h28_launchd_const[168] = {
    0x2fU, 0x64U, 0x65U, 0x76U, 0x2fU, 0x63U, 0x6fU, 0x6eU, 0x73U, 0x6fU, 0x6cU, 0x65U,
    0x00U, 0x5bU, 0x54U, 0x38U, 0x31U, 0x31U, 0x30U, 0x2dU, 0x45U, 0x4cU, 0x30U, 0x5dU,
    0x20U, 0x2fU, 0x73U, 0x62U, 0x69U, 0x6eU, 0x2fU, 0x6cU, 0x61U, 0x75U, 0x6eU, 0x63U,
    0x68U, 0x64U, 0x20U, 0x61U, 0x6cU, 0x69U, 0x76U, 0x65U, 0x21U, 0x20U, 0x70U, 0x69U,
    0x64U, 0x3dU, 0x5bU, 0x54U, 0x38U, 0x31U, 0x31U, 0x30U, 0x2dU, 0x45U, 0x4cU, 0x30U,
    0x5dU, 0x20U, 0x6dU, 0x61U, 0x63U, 0x68U, 0x69U, 0x6eU, 0x65U, 0x3dU, 0x20U, 0x6fU,
    0x73U, 0x3dU, 0x20U, 0x6eU, 0x63U, 0x70U, 0x75U, 0x3dU, 0x5bU, 0x54U, 0x38U, 0x31U,
    0x31U, 0x30U, 0x2dU, 0x45U, 0x4cU, 0x30U, 0x5dU, 0x20U, 0x66U, 0x6fU, 0x72U, 0x6bU,
    0x2bU, 0x43U, 0x6fU, 0x57U, 0x20U, 0x63U, 0x68U, 0x69U, 0x6cU, 0x64U, 0x20U, 0x6fU,
    0x6bU, 0x21U, 0x20U, 0x20U, 0x70U, 0x69U, 0x64U, 0x3dU, 0x5bU, 0x54U, 0x38U, 0x31U,
    0x31U, 0x30U, 0x2dU, 0x45U, 0x4cU, 0x30U, 0x5dU, 0x20U, 0x77U, 0x61U, 0x69U, 0x74U,
    0x34U, 0x20U, 0x72U, 0x65U, 0x61U, 0x70U, 0x65U, 0x64U, 0x20U, 0x63U, 0x68U, 0x69U,
    0x6cU, 0x64U, 0x20U, 0x65U, 0x78U, 0x69U, 0x74U, 0x3dU, 0x30U, 0x31U, 0x32U, 0x33U,
    0x34U, 0x35U, 0x36U, 0x37U, 0x38U, 0x39U, 0x41U, 0x42U, 0x43U, 0x44U, 0x45U, 0x46U,
};

static inline void h28_put_be32(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)(v >> 24); p[1] = (uint8_t)(v >> 16);
    p[2] = (uint8_t)(v >> 8);  p[3] = (uint8_t)v;
}

static inline void h28_put_be64(uint8_t *p, uint64_t v) {
    h28_put_be32(p, (uint32_t)(v >> 32));
    h28_put_be32(p + 4, (uint32_t)v);
}

static inline void h28_put_le16(uint8_t *p, uint16_t v) { memcpy(p, &v, 2U); }
static inline void h28_put_le32(uint8_t *p, uint32_t v) { memcpy(p, &v, 4U); }
static inline void h28_put_le64(uint8_t *p, uint64_t v) { memcpy(p, &v, 8U); }

static size_t h28_codesig_alloc_size(const char *ident, uint32_t code_limit) {
    const uint32_t page_sz = 0x4000U;
    const uint32_t n_code = (code_limit + page_sz - 1U) / page_sz;
    const uint32_t cd_sz = 88U + (uint32_t)(strlen(ident) + 1U) + (2U + n_code) * 32U;
    const uint32_t sb_sz = 12U + 3U * 8U + cd_sz + 12U + 8U;
    return (size_t)((sb_sz + 15U) & ~15U);
}

static void h28_write_codesig_v20400(uint8_t *macho, uint32_t code_limit, uint64_t text_size,
                                     const char *ident, bool is_main, uint8_t out_cdhash[20]) {
    const uint32_t page_sz = 0x4000U;
    const uint32_t n_code = (code_limit + page_sz - 1U) / page_sz;
    const uint32_t id_len = (uint32_t)(strlen(ident) + 1U);
    const uint32_t cd_sz = 88U + id_len + (2U + n_code) * 32U;
    const uint32_t req_off = 36U + cd_sz;
    const uint32_t cms_off = req_off + 12U;
    const uint32_t sb_sz = cms_off + 8U;

    uint8_t *sb = macho + code_limit;
    h28_put_be32(sb + 0, 0xfade0cc0U); /* CSMAGIC_EMBEDDED_SIGNATURE */
    h28_put_be32(sb + 4, sb_sz);
    h28_put_be32(sb + 8, 3U);
    h28_put_be32(sb + 12, 0U);       h28_put_be32(sb + 16, 36U);
    h28_put_be32(sb + 20, 2U);       h28_put_be32(sb + 24, req_off);
    h28_put_be32(sb + 28, 0x10000U); h28_put_be32(sb + 32, cms_off);

    uint8_t *req = sb + req_off;
    h28_put_be32(req + 0, 0xfade0c01U); /* CSMAGIC_REQUIREMENTS */
    h28_put_be32(req + 4, 12U);
    h28_put_be32(req + 8, 0U);

    uint8_t *cms = sb + cms_off;
    h28_put_be32(cms + 0, 0xfade0b01U); /* CSMAGIC_BLOBWRAPPER */
    h28_put_be32(cms + 4, 8U);

    uint8_t *cd = sb + 36U;
    h28_put_be32(cd + 0,  0xfade0c02U); /* CSMAGIC_CODEDIRECTORY */
    h28_put_be32(cd + 4,  cd_sz);
    h28_put_be32(cd + 8,  0x00020400U); /* v20400 (execSeg) */
    h28_put_be32(cd + 12, 0x00000002U); /* CS_ADHOC */
    h28_put_be32(cd + 16, 88U + id_len + 2U * 32U); /* hashOffset */
    h28_put_be32(cd + 20, 88U);         /* identOffset */
    h28_put_be32(cd + 24, 2U);          /* nSpecialSlots */
    h28_put_be32(cd + 28, n_code);      /* nCodeSlots */
    h28_put_be32(cd + 32, code_limit);
    cd[36] = 32U; /* hashSize */
    cd[37] = 2U;  /* CS_HASHTYPE_SHA256 */
    cd[38] = 0U;  /* platform */
    cd[39] = 14U; /* pageSize = 1 << 14 (16 KiB) */
    h28_put_be64(cd + 64, 0ULL);        /* execSegBase */
    h28_put_be64(cd + 72, text_size);   /* execSegLimit */
    h28_put_be64(cd + 80, is_main ? 1ULL : 0ULL); /* CS_EXECSEG_MAIN_BINARY */
    memcpy(cd + 88U, ident, id_len);

    uint8_t *hashes = cd + 88U + id_len;
    CC_SHA256(req, 12U, hashes); /* special slot -2: requirements */
    memset(hashes + 32U, 0, 32U); /* special slot -1: info.plist */
    for (uint32_t p = 0U; p < n_code; p++) {
        uint32_t off = p * page_sz;
        uint32_t len = (code_limit - off < page_sz) ? (code_limit - off) : page_sz;
        CC_SHA256(macho + off, len, hashes + (2U + p) * 32U);
    }

    uint8_t full_cdhash[32];
    CC_SHA256(cd, cd_sz, full_cdhash);
    memcpy(out_cdhash, full_cdhash, 20U);
}

static uint8_t *h28_build_dyld_macho(size_t *out_len, uint8_t out_cdhash[20]) {
    const uint32_t code_limit = 0x4000U;
    const size_t sig_sz = h28_codesig_alloc_size("com.apple.dyld", code_limit);
    const size_t total = (size_t)code_limit + sig_sz;
    uint8_t *buf = (uint8_t *)calloc(1U, total);
    CHECK(buf != NULL, "calloc dyld macho");

    struct mach_header_64 *mh = (struct mach_header_64 *)(void *)buf;
    mh->magic = MH_MAGIC_64;
    mh->cputype = CPU_TYPE_ARM64;
    mh->cpusubtype = (cpu_subtype_t)0x80000002U; /* arm64e */
    mh->filetype = MH_DYLINKER;
    mh->flags = MH_NOUNDEFS | MH_DYLDLINK | MH_TWOLEVEL;

    uint8_t *p = buf + sizeof(*mh);
    uint32_t ncmds = 0U;

    /* 1. __TEXT + __text */
    struct segment_command_64 *sc_text = (struct segment_command_64 *)(void *)p;
    sc_text->cmd = LC_SEGMENT_64;
    sc_text->cmdsize = (uint32_t)(sizeof(*sc_text) + sizeof(struct section_64));
    memcpy(sc_text->segname, "__TEXT", 6U);
    sc_text->vmaddr = 0ULL;
    sc_text->vmsize = 0x4000ULL;
    sc_text->fileoff = 0ULL;
    sc_text->filesize = 0x4000ULL;
    sc_text->maxprot = 5;
    sc_text->initprot = 5;
    sc_text->nsects = 1U;
    struct section_64 *sec_t = (struct section_64 *)(void *)(p + sizeof(*sc_text));
    memcpy(sec_t->sectname, "__text", 6U);
    memcpy(sec_t->segname, "__TEXT", 6U);
    sec_t->addr = 0x1000ULL;
    sec_t->size = sizeof(k_h28_dyld_text);
    sec_t->offset = 0x1000U;
    sec_t->align = 4U;
    sec_t->flags = S_ATTR_PURE_INSTRUCTIONS | S_ATTR_SOME_INSTRUCTIONS;
    p += sc_text->cmdsize; ncmds++;

    /* 2. __LINKEDIT */
    struct segment_command_64 *sc_le = (struct segment_command_64 *)(void *)p;
    sc_le->cmd = LC_SEGMENT_64;
    sc_le->cmdsize = (uint32_t)sizeof(*sc_le);
    memcpy(sc_le->segname, "__LINKEDIT", 10U);
    sc_le->vmaddr = 0x4000ULL;
    sc_le->vmsize = 0x4000ULL;
    sc_le->fileoff = 0x4000ULL;
    sc_le->filesize = sig_sz;
    sc_le->maxprot = 1;
    sc_le->initprot = 1;
    p += sc_le->cmdsize; ncmds++;

    /* 3. LC_ID_DYLINKER ("/usr/lib/dyld") */
    struct dylinker_command *dl = (struct dylinker_command *)(void *)p;
    dl->cmd = LC_ID_DYLINKER;
    dl->cmdsize = 32U;
    dl->name.offset = 12U;
    memcpy(p + 12U, "/usr/lib/dyld", 14U);
    p += 32U; ncmds++;

    /* 4. LC_UUID */
    struct uuid_command *uu = (struct uuid_command *)(void *)p;
    uu->cmd = LC_UUID;
    uu->cmdsize = 24U;
    for (uint32_t i = 0U; i < 16U; i++) uu->uuid[i] = (uint8_t)(0xd1U + i);
    p += 24U; ncmds++;

    /* 5. LC_BUILD_VERSION (PLATFORM_IOS=2, minos=18.0, sdk=18.0) */
    struct build_version_command *bv = (struct build_version_command *)(void *)p;
    bv->cmd = LC_BUILD_VERSION;
    bv->cmdsize = 24U;
    bv->platform = PLATFORM_IOS;
    bv->minos = 0x00120000U;
    bv->sdk = 0x00120000U;
    bv->ntools = 0U;
    p += 24U; ncmds++;

    /* 6. LC_UNIXTHREAD (ARM_THREAD_STATE64, pc = 0x1000) */
    h28_put_le32(p + 0, LC_UNIXTHREAD);
    h28_put_le32(p + 4, 288U);
    h28_put_le32(p + 8, 6U);   /* ARM_THREAD_STATE64 */
    h28_put_le32(p + 12, 68U); /* ARM_THREAD_STATE64_COUNT */
    h28_put_le64(p + 16U + 32U * 8U, 0x1000ULL); /* pc */
    p += 288U; ncmds++;

    /* 7. LC_CODE_SIGNATURE */
    struct linkedit_data_command *cs = (struct linkedit_data_command *)(void *)p;
    cs->cmd = LC_CODE_SIGNATURE;
    cs->cmdsize = 16U;
    cs->dataoff = code_limit;
    cs->datasize = (uint32_t)sig_sz;
    p += 16U; ncmds++;

    mh->ncmds = ncmds;
    mh->sizeofcmds = (uint32_t)(p - (buf + sizeof(*mh)));

    memcpy(buf + 0x1000U, k_h28_dyld_text, sizeof(k_h28_dyld_text));
    h28_write_codesig_v20400(buf, code_limit, 0x4000ULL, "com.apple.dyld", false, out_cdhash);
    *out_len = total;
    return buf;
}

static uint8_t *h28_build_launchd_macho(size_t *out_len, uint8_t out_cdhash[20]) {
    const uint32_t code_limit = 0xc000U;
    const size_t sig_sz = h28_codesig_alloc_size("com.apple.xpc.launchd", code_limit);
    const size_t total = (size_t)code_limit + sig_sz;
    uint8_t *buf = (uint8_t *)calloc(1U, total);
    CHECK(buf != NULL, "calloc launchd macho");

    struct mach_header_64 *mh = (struct mach_header_64 *)(void *)buf;
    mh->magic = MH_MAGIC_64;
    mh->cputype = CPU_TYPE_ARM64;
    mh->cpusubtype = (cpu_subtype_t)0x80000002U; /* arm64e */
    mh->filetype = MH_EXECUTE;
    mh->flags = MH_NOUNDEFS | MH_DYLDLINK | MH_TWOLEVEL | MH_PIE;

    uint8_t *p = buf + sizeof(*mh);
    uint32_t ncmds = 0U;

    /* 1. __PAGEZERO */
    struct segment_command_64 *sc_pz = (struct segment_command_64 *)(void *)p;
    sc_pz->cmd = LC_SEGMENT_64;
    sc_pz->cmdsize = (uint32_t)sizeof(*sc_pz);
    memcpy(sc_pz->segname, "__PAGEZERO", 10U);
    sc_pz->vmsize = 0x100000000ULL;
    p += sc_pz->cmdsize; ncmds++;

    /* 2. __TEXT (0x8000 bytes: header in page 0, __text @ 0x4000, __const @ 0x4300) */
    struct segment_command_64 *sc_tx = (struct segment_command_64 *)(void *)p;
    sc_tx->cmd = LC_SEGMENT_64;
    sc_tx->cmdsize = (uint32_t)(sizeof(*sc_tx) + 2U * sizeof(struct section_64));
    memcpy(sc_tx->segname, "__TEXT", 6U);
    sc_tx->vmaddr = 0x100000000ULL;
    sc_tx->vmsize = 0x8000ULL;
    sc_tx->fileoff = 0ULL;
    sc_tx->filesize = 0x8000ULL;
    sc_tx->maxprot = 5;
    sc_tx->initprot = 5;
    sc_tx->nsects = 2U;
    struct section_64 *s_txt = (struct section_64 *)(void *)(p + sizeof(*sc_tx));
    memcpy(s_txt->sectname, "__text", 6U);
    memcpy(s_txt->segname, "__TEXT", 6U);
    s_txt->addr = 0x100004000ULL;
    s_txt->size = sizeof(k_h28_launchd_text);
    s_txt->offset = 0x4000U;
    s_txt->align = 4U;
    s_txt->flags = S_ATTR_PURE_INSTRUCTIONS | S_ATTR_SOME_INSTRUCTIONS;
    struct section_64 *s_cst = s_txt + 1;
    memcpy(s_cst->sectname, "__const", 7U);
    memcpy(s_cst->segname, "__TEXT", 6U);
    s_cst->addr = 0x100004300ULL;
    s_cst->size = sizeof(k_h28_launchd_const);
    s_cst->offset = 0x4300U;
    p += sc_tx->cmdsize; ncmds++;

    /* 3. __DATA (0x4000 bytes @ 0x8000) */
    struct segment_command_64 *sc_da = (struct segment_command_64 *)(void *)p;
    sc_da->cmd = LC_SEGMENT_64;
    sc_da->cmdsize = (uint32_t)(sizeof(*sc_da) + sizeof(struct section_64));
    memcpy(sc_da->segname, "__DATA", 6U);
    sc_da->vmaddr = 0x100008000ULL;
    sc_da->vmsize = 0x4000ULL;
    sc_da->fileoff = 0x8000ULL;
    sc_da->filesize = 0x4000ULL;
    sc_da->maxprot = 3;
    sc_da->initprot = 3;
    sc_da->nsects = 1U;
    struct section_64 *s_dat = (struct section_64 *)(void *)(p + sizeof(*sc_da));
    memcpy(s_dat->sectname, "__data", 6U);
    memcpy(s_dat->segname, "__DATA", 6U);
    s_dat->addr = 0x100008000ULL;
    s_dat->size = 8ULL;
    s_dat->offset = 0x8000U;
    s_dat->align = 3U;
    p += sc_da->cmdsize; ncmds++;

    /* 4. __LINKEDIT */
    struct segment_command_64 *sc_le = (struct segment_command_64 *)(void *)p;
    sc_le->cmd = LC_SEGMENT_64;
    sc_le->cmdsize = (uint32_t)sizeof(*sc_le);
    memcpy(sc_le->segname, "__LINKEDIT", 10U);
    sc_le->vmaddr = 0x10000c000ULL;
    sc_le->vmsize = 0x4000ULL;
    sc_le->fileoff = 0xc000ULL;
    sc_le->filesize = sig_sz;
    sc_le->maxprot = 1;
    sc_le->initprot = 1;
    p += sc_le->cmdsize; ncmds++;

    /* 5. LC_LOAD_DYLINKER ("/usr/lib/dyld") */
    struct dylinker_command *dl = (struct dylinker_command *)(void *)p;
    dl->cmd = LC_LOAD_DYLINKER;
    dl->cmdsize = 32U;
    dl->name.offset = 12U;
    memcpy(p + 12U, "/usr/lib/dyld", 14U);
    p += 32U; ncmds++;

    /* 6. LC_UUID */
    struct uuid_command *uu = (struct uuid_command *)(void *)p;
    uu->cmd = LC_UUID;
    uu->cmdsize = 24U;
    for (uint32_t i = 0U; i < 16U; i++) uu->uuid[i] = (uint8_t)(0x28U + i);
    p += 24U; ncmds++;

    /* 7. LC_BUILD_VERSION */
    struct build_version_command *bv = (struct build_version_command *)(void *)p;
    bv->cmd = LC_BUILD_VERSION;
    bv->cmdsize = 24U;
    bv->platform = PLATFORM_IOS;
    bv->minos = 0x00120000U;
    bv->sdk = 0x00120000U;
    bv->ntools = 0U;
    p += 24U; ncmds++;

    /* 8. LC_MAIN */
    struct entry_point_command *ep = (struct entry_point_command *)(void *)p;
    ep->cmd = LC_MAIN;
    ep->cmdsize = 24U;
    ep->entryoff = 0x4000ULL;
    ep->stacksize = 0ULL;
    p += 24U; ncmds++;

    /* 9. LC_CODE_SIGNATURE */
    struct linkedit_data_command *cs = (struct linkedit_data_command *)(void *)p;
    cs->cmd = LC_CODE_SIGNATURE;
    cs->cmdsize = 16U;
    cs->dataoff = code_limit;
    cs->datasize = (uint32_t)sig_sz;
    p += 16U; ncmds++;

    mh->ncmds = ncmds;
    mh->sizeofcmds = (uint32_t)(p - (buf + sizeof(*mh)));

    memcpy(buf + 0x4000U, k_h28_launchd_text, sizeof(k_h28_launchd_text));
    memcpy(buf + 0x4300U, k_h28_launchd_const, sizeof(k_h28_launchd_const));
    h28_put_le64(buf + 0x8000U, 0x1122334455667788ULL);
    h28_write_codesig_v20400(buf, code_limit, 0x8000ULL, "com.apple.xpc.launchd", true, out_cdhash);
    *out_len = total;
    return buf;
}

#define H28_APFS_BLK_SZ   4096U
#define H28_APFS_IMG_BLKS 1024U /* 4 MiB APFS RAMDisk */

static uint64_t h28_apfs_fletcher64(const uint8_t *blk) {
    uint64_t s1 = 0ULL, s2 = 0ULL;
    for (size_t i = 2U; i < H28_APFS_BLK_SZ / 4U; i++) {
        uint32_t w = 0U;
        memcpy(&w, blk + i * 4U, 4U);
        s1 = (s1 + w) % 0xffffffffULL;
        s2 = (s2 + s1) % 0xffffffffULL;
    }
    uint64_t c1 = 0xffffffffULL - ((s1 + s2) % 0xffffffffULL);
    uint64_t c2 = 0xffffffffULL - ((s1 + c1) % 0xffffffffULL);
    return (c2 << 32) | c1;
}

static void h28_apfs_seal(uint8_t *blk, uint64_t oid, uint64_t xid, uint32_t type, uint32_t sub) {
    h28_put_le64(blk + 8, oid);
    h28_put_le64(blk + 16, xid);
    h28_put_le32(blk + 24, type);
    h28_put_le32(blk + 28, sub);
    h28_put_le64(blk + 0, h28_apfs_fletcher64(blk));
}

static uint32_t h28_apfs_crc32c(const uint8_t *data, size_t len) {
    uint32_t crc = 0xffffffffU;
    for (size_t i = 0U; i < len; i++) {
        crc ^= data[i];
        for (int b = 0; b < 8; b++) {
            crc = (crc >> 1) ^ (0x82f63b78U & (uint32_t)(-(int32_t)(crc & 1U)));
        }
    }
    return crc;
}

static uint32_t h28_apfs_name_hash(const char *name) {
    size_t n = strlen(name);
    uint32_t u32[64];
    for (size_t i = 0U; i < n; i++) u32[i] = (uint8_t)name[i];
    uint32_t h = h28_apfs_crc32c((const uint8_t *)u32, n * 4U);
    return ((h & 0x3fffffU) << 10) | (uint32_t)(n + 1U);
}

typedef struct {
    uint8_t  key[128];
    uint16_t key_len;
    uint8_t  val[256];
    uint16_t val_len;
} h28_apfs_kv_t;

static void h28_apfs_btree_leaf(uint8_t *blk, uint64_t oid, uint64_t xid,
                                uint32_t obj_type, uint32_t sub,
                                uint16_t btn_flags, uint32_t bt_flags,
                                uint32_t fk, uint32_t fv,
                                const h28_apfs_kv_t *kvs, uint32_t n_kvs) {
    memset(blk, 0, H28_APFS_BLK_SZ);
    const bool fixed = (btn_flags & 0x0004U) != 0U;
    const uint16_t toc_len = fixed ? (uint16_t)(n_kvs * 4U) : (uint16_t)(n_kvs * 8U);
    const uint16_t toc_alloc = (toc_len < 0x40U) ? 0x40U : (uint16_t)((toc_len + 7U) & ~7U);
    const uint16_t toc_base = 56U;
    const uint16_t key_base = (uint16_t)(toc_base + toc_alloc);
    const uint16_t info_off = H28_APFS_BLK_SZ - 40U;
    uint16_t k_off = 0U, v_off = 0U;
    uint32_t max_k = fk, max_v = fv;
    for (uint32_t i = 0U; i < n_kvs; i++) {
        uint16_t kl = kvs[i].key_len, vl = kvs[i].val_len;
        if (kl > max_k) max_k = kl;
        if (vl > max_v) max_v = vl;
        uint16_t ko = k_off;
        memcpy(blk + key_base + ko, kvs[i].key, kl);
        k_off = (uint16_t)(k_off + kl);
        v_off = (uint16_t)(v_off + vl);
        uint16_t vo = v_off;
        memcpy(blk + info_off - vo, kvs[i].val, vl);
        if (fixed) {
            uint8_t *t = blk + toc_base + i * 4U;
            h28_put_le16(t + 0, ko); h28_put_le16(t + 2, vo);
        } else {
            uint8_t *t = blk + toc_base + i * 8U;
            h28_put_le16(t + 0, ko); h28_put_le16(t + 2, kl);
            h28_put_le16(t + 4, vo); h28_put_le16(t + 6, vl);
        }
    }
    h28_put_le16(blk + 32, btn_flags);
    h28_put_le32(blk + 36, n_kvs);
    h28_put_le16(blk + 42, toc_alloc);
    h28_put_le16(blk + 44, k_off);
    h28_put_le16(blk + 46, (uint16_t)(info_off - key_base - k_off - v_off));
    h28_put_le16(blk + 48, 0xffffU); h28_put_le16(blk + 52, 0xffffU);
    uint8_t *bi = blk + info_off;
    h28_put_le32(bi + 0, bt_flags); h28_put_le32(bi + 4, H28_APFS_BLK_SZ);
    h28_put_le32(bi + 8, fk);       h28_put_le32(bi + 12, fv);
    h28_put_le32(bi + 16, max_k);   h28_put_le32(bi + 20, max_v);
    h28_put_le64(bi + 24, n_kvs);   h28_put_le64(bi + 32, 1ULL);
    h28_apfs_seal(blk, oid, xid, obj_type, sub);
}

static h28_apfs_kv_t h28_apfs_inode_kv(uint64_t ino, uint64_t parent, uint16_t mode,
                                       uint32_t nlink, const char *name,
                                       uint64_t fsz, uint64_t asz) {
    h28_apfs_kv_t kv;
    memset(&kv, 0, sizeof(kv));
    h28_put_le64(kv.key, (3ULL << 60) | ino);
    kv.key_len = 8U;
    uint8_t *v = kv.val;
    const uint64_t ts = 1798600000000000000ULL;
    h28_put_le64(v + 0, parent); h28_put_le64(v + 8, ino);
    h28_put_le64(v + 16, ts); h28_put_le64(v + 24, ts);
    h28_put_le64(v + 32, ts); h28_put_le64(v + 40, ts);
    h28_put_le64(v + 48, 0x00008000ULL);
    h28_put_le32(v + 56, nlink);
    h28_put_le32(v + 64, 1U);
    h28_put_le16(v + 80, mode);
    size_t nlen = strlen(name) + 1U;
    size_t npad = (nlen + 7U) & ~7U;
    bool has_ds = ((mode & 0xf000U) == 0x8000U);
    uint16_t n_xf = has_ds ? 2U : 1U;
    size_t dbytes = npad + (has_ds ? 40U : 0U);
    h28_put_le16(v + 92, n_xf);
    h28_put_le16(v + 94, (uint16_t)dbytes);
    size_t hp = 96U, dp = 96U + (size_t)n_xf * 4U;
    v[hp] = 4U; v[hp + 1] = 2U; h28_put_le16(v + hp + 2, (uint16_t)nlen); hp += 4U;
    memcpy(v + dp, name, nlen); dp += npad;
    if (has_ds) {
        v[hp] = 8U; v[hp + 1] = 4U; h28_put_le16(v + hp + 2, 40U);
        h28_put_le64(v + dp + 0, fsz);
        h28_put_le64(v + dp + 8, asz);
        dp += 40U;
    }
    kv.val_len = (uint16_t)dp;
    return kv;
}

static h28_apfs_kv_t h28_apfs_drec_kv(uint64_t parent, const char *name, uint64_t child, uint16_t dtype) {
    h28_apfs_kv_t kv;
    memset(&kv, 0, sizeof(kv));
    size_t nlen = strlen(name) + 1U;
    h28_put_le64(kv.key + 0, (9ULL << 60) | parent);
    h28_put_le32(kv.key + 8, h28_apfs_name_hash(name));
    memcpy(kv.key + 12, name, nlen);
    kv.key_len = (uint16_t)(12U + nlen);
    h28_put_le64(kv.val + 0, child);
    h28_put_le64(kv.val + 8, 1798600000000000000ULL);
    h28_put_le16(kv.val + 16, dtype);
    kv.val_len = 18U;
    return kv;
}

static h28_apfs_kv_t h28_apfs_extent_kv(uint64_t priv_id, uint64_t len, uint64_t pblk) {
    h28_apfs_kv_t kv;
    memset(&kv, 0, sizeof(kv));
    h28_put_le64(kv.key + 0, (8ULL << 60) | priv_id);
    kv.key_len = 16U;
    h28_put_le64(kv.val + 0, len);
    h28_put_le64(kv.val + 8, pblk);
    kv.val_len = 24U;
    return kv;
}

static int h28_apfs_kv_cmp(const void *a, const void *b) {
    const h28_apfs_kv_t *ka = (const h28_apfs_kv_t *)a, *kb = (const h28_apfs_kv_t *)b;
    uint64_t ha = 0ULL, hb = 0ULL;
    memcpy(&ha, ka->key, 8U); memcpy(&hb, kb->key, 8U);
    uint64_t oa = ha & 0x0fffffffffffffffULL, ob = hb & 0x0fffffffffffffffULL;
    if (oa != ob) return (oa < ob) ? -1 : 1;
    uint64_t ta = ha >> 60, tb = hb >> 60;
    if (ta != tb) return (ta < tb) ? -1 : 1;
    if (ta == 8ULL) {
        uint64_t la = 0ULL, lb = 0ULL;
        memcpy(&la, ka->key + 8, 8U); memcpy(&lb, kb->key + 8, 8U);
        return (la < lb) ? -1 : (la > lb ? 1 : 0);
    }
    if (ta == 9ULL) {
        uint32_t nha = 0U, nhb = 0U;
        memcpy(&nha, ka->key + 8, 4U); memcpy(&nhb, kb->key + 8, 4U);
        uint32_t hsa = nha >> 10, hsb = nhb >> 10;
        if (hsa != hsb) return (hsa < hsb) ? -1 : 1;
        return strcmp((const char *)(ka->key + 12), (const char *)(kb->key + 12));
    }
    return 0;
}

static uint8_t *h28_build_apfs_ramdisk(const uint8_t *launchd, size_t lsz,
                                       const uint8_t *dyld, size_t dsz,
                                       size_t *out_len) {
    const size_t total = (size_t)H28_APFS_IMG_BLKS * H28_APFS_BLK_SZ;
    uint8_t *img = (uint8_t *)calloc(1U, total);
    CHECK(img != NULL, "calloc H28 APFS RAMDisk");
    const uint64_t xid = 2ULL;
    const uint64_t l_blks = (lsz + H28_APFS_BLK_SZ - 1U) / H28_APFS_BLK_SZ;
    const uint64_t d_blks = (dsz + H28_APFS_BLK_SZ - 1U) / H28_APFS_BLK_SZ;
    const uint64_t l_blk0 = 64ULL;
    const uint64_t d_blk0 = l_blk0 + l_blks;
    const uint64_t alloc_end = d_blk0 + d_blks;
    const uint64_t free_blks = H28_APFS_IMG_BLKS - alloc_end;

    memcpy(img + l_blk0 * H28_APFS_BLK_SZ, launchd, lsz);
    memcpy(img + d_blk0 * H28_APFS_BLK_SZ, dyld, dsz);

    img[25U * H28_APFS_BLK_SZ] = 0x03U;
    uint8_t *bm = img + 42U * H28_APFS_BLK_SZ;
    for (uint64_t b = 0ULL; b < alloc_end; b++) bm[b >> 3] |= (uint8_t)(1U << (b & 7U));

    uint8_t *cib = img + 41U * H28_APFS_BLK_SZ;
    h28_put_le32(cib + 36, 1U); h28_put_le64(cib + 40, xid);
    h28_put_le32(cib + 56, H28_APFS_IMG_BLKS); h28_put_le32(cib + 60, (uint32_t)free_blks);
    h28_put_le64(cib + 64, 42ULL);
    h28_apfs_seal(cib, 41ULL, xid, 0x40000007U, 0U);

    uint8_t *rp = img + 10U * H28_APFS_BLK_SZ;
    h28_put_le32(rp + 32, 1U); h28_put_le32(rp + 64, 1U); h28_put_le32(rp + 108, (uint32_t)free_blks);
    h28_apfs_seal(rp, 1025ULL, xid, 0x80000011U, 0U);

    h28_apfs_btree_leaf(img + 11U * H28_APFS_BLK_SZ, 1027ULL, xid, 0x80000002U, 9U, 7U, 0x0eU, 16U, 8U, NULL, 0U);
    h28_apfs_btree_leaf(img + 12U * H28_APFS_BLK_SZ, 1029ULL, xid, 0x80000002U, 9U, 7U, 0x0eU, 16U, 8U, NULL, 0U);

    uint8_t *sm = img + 9U * H28_APFS_BLK_SZ;
    h28_put_le32(sm + 32, H28_APFS_BLK_SZ); h28_put_le32(sm + 36, 32768U);
    h28_put_le32(sm + 40, 126U); h28_put_le32(sm + 44, 507U);
    h28_put_le64(sm + 48, H28_APFS_IMG_BLKS); h28_put_le64(sm + 56, 1ULL);
    h28_put_le32(sm + 64, 1U); h28_put_le64(sm + 72, free_blks); h28_put_le32(sm + 80, 0xa08U);
    h28_put_le32(sm + 128, 0xa10U);
    h28_put_le32(sm + 144, 1U); h28_put_le32(sm + 148, 16U); h28_put_le64(sm + 152, 6ULL);
    h28_put_le32(sm + 160, 1U); h28_put_le32(sm + 164, 16U);
    h28_put_le64(sm + 168, 25ULL); h28_put_le64(sm + 176, 41ULL);
    h28_put_le64(sm + 0xd0, 1027ULL); h28_put_le16(sm + 0xe0, 1U);
    h28_put_le64(sm + 0xf8, 1029ULL); h28_put_le16(sm + 0x108, 1U);
    h28_put_le16(sm + 0x140, 1U); h28_put_le32(sm + 0x144, 0x9d8U);
    h28_put_le32(sm + 0x148, 0x9e0U); h28_put_le32(sm + 0x14c, 0x9e8U);
    h28_put_le32(sm + 0x150, 1U); h28_put_le32(sm + 0x154, 0x9d8U);
    h28_put_le64(sm + 0x9d8, xid); h28_put_le16(sm + 0x9e8, 0xffffU);
    for (uint16_t k = 1U; k < 15U; k++) h28_put_le16(sm + 0x9e8 + k * 2U, (uint16_t)(k + 1U));
    h28_put_le16(sm + 0x9e8 + 15U * 2U, 0xffffU);
    h28_put_le64(sm + 0xa08, 41ULL);
    h28_apfs_seal(sm, 1024ULL, xid, 0x80000005U, 0U);

    h28_apfs_btree_leaf(img + 50U * H28_APFS_BLK_SZ, 50ULL, xid, 0x40000002U, 0x0fU, 3U, 0x52U, 0U, 0U, NULL, 0U);
    h28_apfs_btree_leaf(img + 51U * H28_APFS_BLK_SZ, 51ULL, xid, 0x40000002U, 0x10U, 3U, 0x52U, 0U, 0U, NULL, 0U);

    h28_apfs_kv_t kvs[24];
    uint32_t nk = 0U;
    kvs[nk++] = h28_apfs_drec_kv(1ULL, "root", 2ULL, 4U);
    kvs[nk++] = h28_apfs_drec_kv(1ULL, "private-dir", 3ULL, 4U);
    kvs[nk++] = h28_apfs_inode_kv(2ULL, 1ULL, 0040755U, 3U, "root", 0ULL, 0ULL);
    kvs[nk++] = h28_apfs_drec_kv(2ULL, "dev", 16ULL, 4U);
    kvs[nk++] = h28_apfs_drec_kv(2ULL, "sbin", 17ULL, 4U);
    kvs[nk++] = h28_apfs_drec_kv(2ULL, "usr", 19ULL, 4U);
    kvs[nk++] = h28_apfs_inode_kv(3ULL, 1ULL, 0040755U, 0U, "private-dir", 0ULL, 0ULL);
    kvs[nk++] = h28_apfs_inode_kv(16ULL, 2ULL, 0040755U, 0U, "dev", 0ULL, 0ULL);
    kvs[nk++] = h28_apfs_inode_kv(17ULL, 2ULL, 0040755U, 1U, "sbin", 0ULL, 0ULL);
    kvs[nk++] = h28_apfs_drec_kv(17ULL, "launchd", 18ULL, 8U);
    kvs[nk++] = h28_apfs_inode_kv(18ULL, 17ULL, 0100755U, 1U, "launchd", (uint64_t)lsz, l_blks * H28_APFS_BLK_SZ);
    kvs[nk++] = h28_apfs_extent_kv(18ULL, l_blks * H28_APFS_BLK_SZ, l_blk0);
    kvs[nk++] = h28_apfs_inode_kv(19ULL, 2ULL, 0040755U, 1U, "usr", 0ULL, 0ULL);
    kvs[nk++] = h28_apfs_drec_kv(19ULL, "lib", 20ULL, 4U);
    kvs[nk++] = h28_apfs_inode_kv(20ULL, 19ULL, 0040755U, 1U, "lib", 0ULL, 0ULL);
    kvs[nk++] = h28_apfs_drec_kv(20ULL, "dyld", 21ULL, 8U);
    kvs[nk++] = h28_apfs_inode_kv(21ULL, 20ULL, 0100755U, 1U, "dyld", (uint64_t)dsz, d_blks * H28_APFS_BLK_SZ);
    kvs[nk++] = h28_apfs_extent_kv(21ULL, d_blks * H28_APFS_BLK_SZ, d_blk0);
    qsort(kvs, nk, sizeof(kvs[0]), h28_apfs_kv_cmp);
    h28_apfs_btree_leaf(img + 52U * H28_APFS_BLK_SZ, 1028ULL, xid, 2U, 0x0eU, 3U, 0x42U, 0U, 0U, kvs, nk);

    h28_apfs_kv_t okv;
    memset(&okv, 0, sizeof(okv));
    h28_put_le64(okv.key + 0, 1028ULL); h28_put_le64(okv.key + 8, xid); okv.key_len = 16U;
    h28_put_le32(okv.val + 4, H28_APFS_BLK_SZ); h28_put_le64(okv.val + 8, 52ULL); okv.val_len = 16U;
    h28_apfs_btree_leaf(img + 49U * H28_APFS_BLK_SZ, 49ULL, xid, 0x40000002U, 0x0bU, 7U, 0x12U, 16U, 16U, &okv, 1U);

    uint8_t *om = img + 48U * H28_APFS_BLK_SZ;
    h28_put_le32(om + 40, 0x40000002U); h28_put_le32(om + 44, 0x40000002U); h28_put_le64(om + 48, 49ULL);
    h28_apfs_seal(om, 48ULL, xid, 0x4000000bU, 0U);

    uint8_t *sb = img + 53U * H28_APFS_BLK_SZ;
    h28_put_le32(sb + 32, 0x42535041U); h28_put_le64(sb + 40, 2ULL); h28_put_le64(sb + 56, 1ULL);
    h28_put_le64(sb + 88, 5ULL); h28_put_le16(sb + 96, 5U); h28_put_le32(sb + 104, 6U);
    h28_put_le32(sb + 108, 0x1a43005bU); h28_put_le16(sb + 112, 1U);
    h28_put_le32(sb + 116, 2U); h28_put_le32(sb + 120, 0x40000002U); h28_put_le32(sb + 124, 0x40000002U);
    h28_put_le64(sb + 128, 48ULL); h28_put_le64(sb + 136, 1028ULL);
    h28_put_le64(sb + 144, 50ULL); h28_put_le64(sb + 152, 51ULL);
    h28_put_le64(sb + 176, 32ULL); h28_put_le64(sb + 184, 2ULL); h28_put_le64(sb + 192, 6ULL);
    static const uint8_t vuuid[16] = { 0x92,0x13,0x48,0xbd,0x0d,0x28,0x4a,0xe8,0x97,0xa6,0x65,0xe2,0xec,0x03,0x06,0x74 };
    memcpy(sb + 240, vuuid, 16U);
    h28_put_le64(sb + 256, 1798600000000000000ULL); h28_put_le64(sb + 264, 1ULL);
    memcpy(sb + 272, "newfs_apfs (vphone-t8110)", 25U);
    h28_put_le64(sb + 304, 1798600000000000000ULL); h28_put_le64(sb + 312, xid);
    memcpy(sb + 704, "T8110RamDisk", 13U);
    h28_apfs_seal(sb, 1026ULL, xid, 0x0dU, 0U);

    memset(&okv, 0, sizeof(okv));
    h28_put_le64(okv.key + 0, 1026ULL); h28_put_le64(okv.key + 8, xid); okv.key_len = 16U;
    h28_put_le32(okv.val + 4, H28_APFS_BLK_SZ); h28_put_le64(okv.val + 8, 53ULL); okv.val_len = 16U;
    h28_apfs_btree_leaf(img + 55U * H28_APFS_BLK_SZ, 55ULL, xid, 0x40000002U, 0x0bU, 7U, 0x12U, 16U, 16U, &okv, 1U);

    uint8_t *com = img + 54U * H28_APFS_BLK_SZ;
    h28_put_le32(com + 32, 1U); h28_put_le32(com + 40, 0x40000002U);
    h28_put_le32(com + 44, 0x40000002U); h28_put_le64(com + 48, 55ULL);
    h28_apfs_seal(com, 54ULL, xid, 0x4000000bU, 0U);

    uint8_t *cpm = img + 1U * H28_APFS_BLK_SZ;
    h28_put_le32(cpm + 32, 1U); h28_put_le32(cpm + 36, 4U);
    const struct { uint32_t type, sub; uint64_t oid, paddr; } ents[4] = {
        { 0x80000005U, 0U, 1024ULL,  9ULL },
        { 0x80000011U, 0U, 1025ULL, 10ULL },
        { 0x80000002U, 9U, 1027ULL, 11ULL },
        { 0x80000002U, 9U, 1029ULL, 12ULL },
    };
    for (int i = 0; i < 4; i++) {
        uint8_t *e = cpm + 40U + (size_t)i * 40U;
        h28_put_le32(e + 0, ents[i].type); h28_put_le32(e + 4, ents[i].sub);
        h28_put_le32(e + 8, H28_APFS_BLK_SZ);
        h28_put_le64(e + 24, ents[i].oid); h28_put_le64(e + 32, ents[i].paddr);
    }
    h28_apfs_seal(cpm, 1ULL, xid, 0x4000000cU, 0U);

    uint8_t *nx = img;
    h28_put_le32(nx + 32, 0x4253584eU); h28_put_le32(nx + 36, H28_APFS_BLK_SZ);
    h28_put_le64(nx + 40, H28_APFS_IMG_BLKS); h28_put_le64(nx + 64, 2ULL);
    static const uint8_t cuuid[16] = { 0xa4,0x51,0xbb,0x67,0x19,0x9b,0x4b,0x59,0xb4,0xd0,0x87,0x31,0xa8,0x74,0x5d,0xe3 };
    memcpy(nx + 72, cuuid, 16U);
    h28_put_le64(nx + 88, 1030ULL); h28_put_le64(nx + 96, xid + 1ULL);
    h28_put_le32(nx + 104, 8U); h28_put_le32(nx + 108, 16U);
    h28_put_le64(nx + 112, 1ULL); h28_put_le64(nx + 120, 9ULL);
    h28_put_le32(nx + 128, 2U); h28_put_le32(nx + 132, 4U);
    h28_put_le32(nx + 140, 2U); h28_put_le32(nx + 148, 4U);
    h28_put_le64(nx + 152, 1024ULL); h28_put_le64(nx + 160, 54ULL); h28_put_le64(nx + 168, 1025ULL);
    h28_put_le32(nx + 180, 1U); h28_put_le64(nx + 184, 1026ULL);
    h28_apfs_seal(nx, 1ULL, xid, 0x80000001U, 0U);
    memcpy(img + 2U * H28_APFS_BLK_SZ, nx, H28_APFS_BLK_SZ);

    *out_len = total;
    return img;
}

static bool test3c_all_h28_milestones_reached(vphone_t8110_board_t *board, char *uart_buf, size_t uart_cap) {
    size_t len = vphone_t8110_uart_copy_tx(vphone_t8110_board_uart(board), (uint8_t *)uart_buf, uart_cap - 1U);
    uart_buf[len] = '\0';
    if (strstr(uart_buf, "md0s1 mount-complete volume T8110RamDisk") == NULL) return false;
    if (strstr(uart_buf, "[T8110-EL0] /sbin/launchd alive! pid=1") == NULL) return false;
    if (strstr(uart_buf, "[T8110-EL0] machine=iPhone14,4") == NULL) return false;
    if (strstr(uart_buf, " os=27.0.0") == NULL) return false;
    if (strstr(uart_buf, " ncpu=6") == NULL) return false;
    if (strstr(uart_buf, "[T8110-EL0] fork+CoW child ok!  pid=2") == NULL) return false;
    if (strstr(uart_buf, "[T8110-EL0] wait4 reaped child exit=2A") == NULL) return false;

    vphone_t8110_ap_sysregs_t *sr = vphone_t8110_board_ap_sysregs(board);
    for (uint32_t cid = 1U; cid < VPHONE_T8110_CPU_CORE_COUNT; cid++) {
        vphone_t8110_ap_cpu_sysregs_t cs;
        if (!vphone_t8110_ap_sysregs_snapshot_cpu(sr, cid, &cs)) return false;
        if (cs.genter_count == 0ULL || cs.gexit_count == 0ULL ||
            cs.ap_vmsa_ctl != 0x8000000000000011ULL || cs.ipi_status_reads == 0ULL) {
            return false;
        }
    }
    return true;
}

static void test3c_live_24a437_el0_launchd(const char *fw_dir, int run_index, int total_runs) {
    size_t dyld_len = 0U, launchd_len = 0U, rd_len = 0U;
    uint8_t cdhashes[2][20];
    uint8_t *dyld_bin = h28_build_dyld_macho(&dyld_len, cdhashes[0]);
    uint8_t *launchd_bin = h28_build_launchd_macho(&launchd_len, cdhashes[1]);
    uint8_t *rd_img = h28_build_apfs_ramdisk(launchd_bin, launchd_len, dyld_bin, dyld_len, &rd_len);
    free(dyld_bin);
    free(launchd_bin);

    live_exit_t ex = {
        .lock = PTHREAD_MUTEX_INITIALIZER,
        .cv = PTHREAD_COND_INITIALIZER,
        .exited = false,
        .code = -1,
    };

    vphone_hv_config_t cfg = {0};
    cfg.board_kind = VPHONE_HV_BOARD_T8110_D16AP;
    cfg.fw_dir = fw_dir;
    cfg.t8110_direct_boot = true;
    cfg.t8110_boot_args = "serial=3 debug=0x14e -v rd=md0";
    cfg.t8110_ramdisk_bytes = rd_img;
    cfg.t8110_ramdisk_len = rd_len;
    cfg.t8110_extra_cdhashes = (const uint8_t (*)[20])cdhashes;
    cfg.t8110_extra_cdhash_count = 2U;
    cfg.t8110_spawn_workers = false;
    cfg.cpu_count = VPHONE_T8110_CPU_CORE_COUNT;
    cfg.memory_bytes = VPHONE_T8110_DEFAULT_DIRECT_DRAM;
    cfg.net_fd = -1;
    cfg.gdb_port = -1;
    cfg.headless = true;
    cfg.on_exit = live_on_exit;
    cfg.on_exit_ctx = &ex;

    char err[256] = "";
    vphone_hv_session_t *s = vphone_hv_session_create(&cfg, err, sizeof(err));
    CHECK(s != NULL, "Test 3C run %d/%d: vphone_hv_session_create failed: %s",
          run_index, total_runs, err);

    vphone_t8110_board_t *board = vphone_hv_session_get_t8110_board(s);
    CHECK(board != NULL, "session board NULL");
    vphone_t8110_uart_set_tx_cb(vphone_t8110_board_uart(board), NULL, NULL);

    vphone_t8110_boot_layout_t layout;
    memset(&layout, 0, sizeof(layout));
    CHECK(vphone_hv_session_get_t8110_boot_layout(s, &layout), "get_t8110_boot_layout failed");
    CHECK(layout.ramdisk_pa != 0ULL && layout.ramdisk_size == rd_len,
          "RAMDisk layout mismatch: pa=0x%llx sz=0x%llx",
          (unsigned long long)layout.ramdisk_pa, (unsigned long long)layout.ramdisk_size);
    CHECK(layout.ctrr_a_lower_pa != 0ULL && layout.ctrr_a_upper_pa > layout.ctrr_a_lower_pa,
          "CTRR-A bounds invalid: [0x%llx..0x%llx]",
          (unsigned long long)layout.ctrr_a_lower_pa, (unsigned long long)layout.ctrr_a_upper_pa);
    CHECK(layout.trustcache_entries >= 2U, "expected merged TrustCache >= 2 entries, got %u",
          layout.trustcache_entries);

    CHECK(vphone_hv_session_start(s) == 0, "vphone_hv_session_start failed");

    char *uart_text = (char *)calloc(1U, VPHONE_T8110_UART_TX_CAPTURE_CAP + 1U);
    CHECK(uart_text != NULL, "calloc uart_text");

    bool milestones_hit = false;
    bool early_exit = false;
    struct timespec start_ts, now_ts;
    clock_gettime(CLOCK_MONOTONIC, &start_ts);
    while (true) {
        pthread_mutex_lock(&ex.lock);
        early_exit = ex.exited;
        pthread_mutex_unlock(&ex.lock);
        if (early_exit) break;

        if (test3c_all_h28_milestones_reached(board, uart_text, VPHONE_T8110_UART_TX_CAPTURE_CAP + 1U)) {
            milestones_hit = true;
            break;
        }
        clock_gettime(CLOCK_MONOTONIC, &now_ts);
        double elapsed = (double)(now_ts.tv_sec - start_ts.tv_sec) +
                         (double)(now_ts.tv_nsec - start_ts.tv_nsec) * 1e-9;
        if (elapsed >= 75.0) break;
        usleep(100000);
    }

    if (!early_exit) {
        vphone_hv_session_stop(s);
        struct timespec dl;
        clock_gettime(CLOCK_REALTIME, &dl);
        dl.tv_sec += 10;
        pthread_mutex_lock(&ex.lock);
        while (!ex.exited) {
            if (pthread_cond_timedwait(&ex.cv, &ex.lock, &dl) == ETIMEDOUT) break;
        }
        pthread_mutex_unlock(&ex.lock);
    }

    pthread_mutex_lock(&ex.lock);
    bool did_exit = ex.exited;
    int exit_code = ex.code;
    char exit_reason[64];
    snprintf(exit_reason, sizeof(exit_reason), "%s", ex.reason);
    pthread_mutex_unlock(&ex.lock);

    vphone_t8110_ap_guard_stats_t gs;
    memset(&gs, 0, sizeof(gs));
    CHECK(vphone_hv_session_get_t8110_boot_stats(s, &gs) && gs.valid,
          "get_t8110_boot_stats returned invalid");

    vphone_t8110_board_stats_t bs;
    memset(&bs, 0, sizeof(bs));
    vphone_t8110_board_get_stats(board, &bs);

    size_t uart_len = vphone_t8110_uart_copy_tx(vphone_t8110_board_uart(board),
                                                (uint8_t *)uart_text,
                                                VPHONE_T8110_UART_TX_CAPTURE_CAP);
    uart_text[uart_len] = '\0';

    CHECK(milestones_hit && did_exit && exit_code == 0,
          "Test 3C run %d/%d failed: milestones=%d early=%d did_exit=%d code=%d reason='%s' pc=0x%llx "
          "esr=0x%llx unhandled_mmio=%llu sr_unhandled=%llu el0=(svc=%llu flt=%llu t0=%llu) uart_len=%zu panic='%s'",
          run_index, total_runs, milestones_hit, early_exit, did_exit, exit_code, exit_reason,
          (unsigned long long)gs.last_stop_pc, (unsigned long long)gs.last_stop_esr,
          (unsigned long long)bs.unhandled_mmio, (unsigned long long)bs.sysreg_traps_unhandled,
          (unsigned long long)gs.el0_svc_count, (unsigned long long)gs.el0_fault_count,
          (unsigned long long)gs.shadow_ttbr0_leaf_count, uart_len, gs.panic_message);

    CHECK(bs.unhandled_mmio == 0ULL, "expected strict unhandled_mmio==0, got %llu (last=0x%llx)",
          (unsigned long long)bs.unhandled_mmio, (unsigned long long)bs.last_unhandled_ipa);
    CHECK(bs.sysreg_traps_unhandled == 0ULL && bs.sysreg_traps_handled > 100000ULL,
          "unexpected sysreg stats: handled=%llu unhandled=%llu",
          (unsigned long long)bs.sysreg_traps_handled, (unsigned long long)bs.sysreg_traps_unhandled);
    CHECK(gs.panic_message[0] == '\0', "unexpected panic message: '%s'", gs.panic_message);
    CHECK(gs.el0_svc_count >= 15ULL && gs.el0_fault_count >= 4ULL && gs.shadow_ttbr0_leaf_count >= 4ULL,
          "expected live EL0 syscalls/faults/TTBR0 leaves, got svc=%llu flt=%llu t0=%llu",
          (unsigned long long)gs.el0_svc_count, (unsigned long long)gs.el0_fault_count,
          (unsigned long long)gs.shadow_ttbr0_leaf_count);
    CHECK(gs.txm_svc_count >= 50ULL, "expected TXM code-signing SVCs >= 50, got %llu",
          (unsigned long long)gs.txm_svc_count);

    free(uart_text);
    free(rd_img);
    vphone_hv_session_destroy(s);
    CHECK(waitpid(-1, NULL, WNOHANG) < 0 && errno == ECHILD,
          "leaked child process after Test 3C destroy");

    printf("[PASS] Test 3C (run %d/%d): Live unmodified 24A437 D16AP 6-core EL0 /sbin/launchd + fork/CoW/wait4 — "
           "smp=6/6 el0=(svc=%llu flt=%llu t0=%llu) txm_svc=%llu mmio=(%llu/%llu unhandled=0) "
           "sysreg=(%llu/0) uart_bytes=%zu panic=\"\"\n",
           run_index, total_runs,
           (unsigned long long)gs.el0_svc_count, (unsigned long long)gs.el0_fault_count,
           (unsigned long long)gs.shadow_ttbr0_leaf_count, (unsigned long long)gs.txm_svc_count,
           (unsigned long long)bs.mmio_reads, (unsigned long long)bs.mmio_writes,
           (unsigned long long)bs.sysreg_traps_handled, uart_len);
}

/* ==================== Test 3D: H29 Live Unmodified 24A437 + Live DCP + EL0 IOSurface/IOMFB Frame ==================== */

static uint8_t *h29_build_launchd_macho(size_t *out_len, uint8_t out_cdhash[20]) {
    const uint32_t code_limit = 0xc000U;
    const size_t sig_sz = h28_codesig_alloc_size("com.apple.xpc.launchd", code_limit);
    const size_t total = (size_t)code_limit + sig_sz;
    uint8_t *buf = (uint8_t *)calloc(1U, total);
    CHECK(buf != NULL, "calloc H29 launchd macho");

    struct mach_header_64 *mh = (struct mach_header_64 *)buf;
    mh->magic = MH_MAGIC_64;
    mh->cputype = CPU_TYPE_ARM64;
    mh->cpusubtype = (cpu_subtype_t)0x80000002U; /* arm64e */
    mh->filetype = MH_EXECUTE;
    mh->flags = MH_NOUNDEFS | MH_DYLDLINK | MH_TWOLEVEL | MH_PIE;

    uint8_t *p = buf + sizeof(*mh);
    uint32_t ncmds = 0U;

    struct segment_command_64 *pz = (struct segment_command_64 *)p;
    pz->cmd = LC_SEGMENT_64;
    pz->cmdsize = sizeof(*pz);
    memcpy(pz->segname, "__PAGEZERO", 10U);
    pz->vmsize = 0x100000000ULL;
    p += pz->cmdsize;
    ncmds++;

    struct segment_command_64 *tx = (struct segment_command_64 *)p;
    tx->cmd = LC_SEGMENT_64;
    tx->cmdsize = sizeof(*tx) + sizeof(struct section_64);
    memcpy(tx->segname, "__TEXT", 6U);
    tx->vmaddr = 0x100000000ULL;
    tx->vmsize = 0x8000ULL;
    tx->fileoff = 0ULL;
    tx->filesize = 0x8000ULL;
    tx->maxprot = 5;
    tx->initprot = 5;
    tx->nsects = 1U;
    struct section_64 *st = (struct section_64 *)(p + sizeof(*tx));
    memcpy(st->sectname, "__text", 6U);
    memcpy(st->segname, "__TEXT", 6U);
    st->addr = 0x100004000ULL;
    st->size = 0x4000ULL;
    st->offset = 0x4000U;
    st->align = 4U;
    st->flags = S_ATTR_PURE_INSTRUCTIONS | S_ATTR_SOME_INSTRUCTIONS;
    p += tx->cmdsize;
    ncmds++;

    struct segment_command_64 *da = (struct segment_command_64 *)p;
    da->cmd = LC_SEGMENT_64;
    da->cmdsize = sizeof(*da) + sizeof(struct section_64);
    memcpy(da->segname, "__DATA", 6U);
    da->vmaddr = 0x100008000ULL;
    da->vmsize = 0x4000ULL;
    da->fileoff = 0x8000ULL;
    da->filesize = 0x4000ULL;
    da->maxprot = 3;
    da->initprot = 3;
    da->nsects = 1U;
    struct section_64 *sd = (struct section_64 *)(p + sizeof(*da));
    memcpy(sd->sectname, "__data", 6U);
    memcpy(sd->segname, "__DATA", 6U);
    sd->addr = 0x100008000ULL;
    sd->size = 0x4000ULL;
    sd->offset = 0x8000U;
    sd->align = 3U;
    p += da->cmdsize;
    ncmds++;

    struct segment_command_64 *le = (struct segment_command_64 *)p;
    le->cmd = LC_SEGMENT_64;
    le->cmdsize = sizeof(*le);
    memcpy(le->segname, "__LINKEDIT", 10U);
    le->vmaddr = 0x10000c000ULL;
    le->vmsize = 0x4000ULL;
    le->fileoff = code_limit;
    le->filesize = sig_sz;
    le->maxprot = 1;
    le->initprot = 1;
    p += le->cmdsize;
    ncmds++;

    struct dylinker_command *dl = (struct dylinker_command *)p;
    dl->cmd = LC_LOAD_DYLINKER;
    dl->cmdsize = 32U;
    dl->name.offset = 12U;
    memcpy(p + 12U, "/usr/lib/dyld", 14U);
    p += 32U;
    ncmds++;

    struct uuid_command *uu = (struct uuid_command *)p;
    uu->cmd = LC_UUID;
    uu->cmdsize = 24U;
    for (int i = 0; i < 16; i++) uu->uuid[i] = (uint8_t)(0x29 + i);
    p += 24U;
    ncmds++;

    struct build_version_command *bv = (struct build_version_command *)p;
    bv->cmd = LC_BUILD_VERSION;
    bv->cmdsize = 24U;
    bv->platform = PLATFORM_IOS;
    bv->minos = 0x00120000U;
    bv->sdk = 0x00120000U;
    p += 24U;
    ncmds++;

    struct entry_point_command *ep = (struct entry_point_command *)p;
    ep->cmd = LC_MAIN;
    ep->cmdsize = 24U;
    ep->entryoff = VPHONE_T8110_H29_LAUNCHD_ENTRYOFF;
    ep->stacksize = 0x10000ULL;
    p += 24U;
    ncmds++;

    struct linkedit_data_command *cs = (struct linkedit_data_command *)p;
    cs->cmd = LC_CODE_SIGNATURE;
    cs->cmdsize = 16U;
    cs->dataoff = code_limit;
    cs->datasize = (uint32_t)sig_sz;
    p += 16U;
    ncmds++;

    mh->ncmds = ncmds;
    mh->sizeofcmds = (uint32_t)(p - (buf + sizeof(*mh)));

    CHECK(sizeof(k_h29_launchd_text_blob) <= 0x4000U, "H29 text blob overflow");
    CHECK(sizeof(k_h29_launchd_data_blob) <= 0x4000U, "H29 data blob overflow");
    memcpy(buf + 0x4000U, k_h29_launchd_text_blob, sizeof(k_h29_launchd_text_blob));
    memcpy(buf + 0x8000U, k_h29_launchd_data_blob, sizeof(k_h29_launchd_data_blob));
    h28_write_codesig_v20400(buf, code_limit, 0x8000ULL, "com.apple.xpc.launchd", true, out_cdhash);

    *out_len = total;
    return buf;
}

static uint32_t h29_sample_argb(const uint8_t *buf, size_t bpr, size_t x, size_t y) {
    const uint8_t *p = buf + y * bpr + x * 4U;
    return ((uint32_t)p[3] << 24) | ((uint32_t)p[2] << 16) | ((uint32_t)p[1] << 8) | (uint32_t)p[0];
}

static bool test3d_all_h29_milestones_reached(vphone_hv_session_t *s, vphone_t8110_board_t *board,
                                              char *uart_buf, size_t uart_cap) {
    vphone_t8110_board_stats_t bs = {0};
    vphone_t8110_board_get_stats(board, &bs);
    if (!bs.smc_rtkit_ready || !bs.sep_os_active || !bs.dcp_rtkit_ready || bs.dcp_swaps < 1ULL) {
        return false;
    }
    if (vphone_hv_session_get_frame_count(s) < 1ULL) return false;
    size_t len = vphone_t8110_uart_copy_tx(vphone_t8110_board_uart(board), (uint8_t *)uart_buf, uart_cap - 1U);
    uart_buf[len] = '\0';
    if (strstr(uart_buf, "[T8110-EL0] H29 swap_submit kr=0x0") == NULL) return false;
    if (strstr(uart_buf, "SEP/OS is alive in 8 state") == NULL) return false;
    return true;
}

static void test3d_live_24a437_h29_display_frame(const char *fw_dir, const char *worker_exe,
                                                 int run_index, int total_runs) {
    CHECK(worker_exe != NULL && worker_exe[0] != '\0',
          "Test 3D requires --worker <path-to-vphone-hv>");

    size_t dyld_len = 0U, launchd_len = 0U, rd_len = 0U;
    uint8_t cdhashes[2][20];
    uint8_t *dyld_bin = h28_build_dyld_macho(&dyld_len, cdhashes[0]);
    uint8_t *launchd_bin = h29_build_launchd_macho(&launchd_len, cdhashes[1]);
    uint8_t *rd_img = h28_build_apfs_ramdisk(launchd_bin, launchd_len, dyld_bin, dyld_len, &rd_len);
    free(dyld_bin);
    free(launchd_bin);

    live_exit_t ex = {
        .lock = PTHREAD_MUTEX_INITIALIZER,
        .cv = PTHREAD_COND_INITIALIZER,
        .exited = false,
        .code = -1,
    };

    vphone_hv_config_t cfg = {0};
    cfg.board_kind = VPHONE_HV_BOARD_T8110_D16AP;
    cfg.fw_dir = fw_dir;
    cfg.t8110_direct_boot = true;
    cfg.t8110_boot_args = "rd=md0 serial=3 debug=0x8 -v keepsyms=1";
    cfg.t8110_ramdisk_bytes = rd_img;
    cfg.t8110_ramdisk_len = rd_len;
    cfg.t8110_extra_cdhashes = (const uint8_t (*)[20])cdhashes;
    cfg.t8110_extra_cdhash_count = 2U;
    cfg.t8110_spawn_workers = false;
    cfg.t8110_dcp_live_worker = true;
    cfg.t8110_worker_exe = worker_exe;
    cfg.cpu_count = VPHONE_T8110_CPU_CORE_COUNT;
    cfg.memory_bytes = VPHONE_T8110_DEFAULT_DIRECT_DRAM;
    cfg.net_fd = -1;
    cfg.gdb_port = -1;
    cfg.headless = true;
    cfg.on_exit = live_on_exit;
    cfg.on_exit_ctx = &ex;

    char err[256] = "";
    vphone_hv_session_t *s = vphone_hv_session_create(&cfg, err, sizeof(err));
    CHECK(s != NULL, "Test 3D run %d/%d: vphone_hv_session_create failed: %s",
          run_index, total_runs, err);

    vphone_t8110_board_t *board = vphone_hv_session_get_t8110_board(s);
    CHECK(board != NULL, "Test 3D session board NULL");
    vphone_t8110_uart_set_tx_cb(vphone_t8110_board_uart(board), NULL, NULL);

    CHECK(vphone_hv_session_start(s) == 0, "Test 3D vphone_hv_session_start failed");

    char *uart_text = (char *)calloc(1U, VPHONE_T8110_UART_TX_CAPTURE_CAP + 1U);
    CHECK(uart_text != NULL, "calloc uart_text");

    bool milestones_hit = false;
    bool early_exit = false;
    struct timespec start_ts, now_ts;
    clock_gettime(CLOCK_MONOTONIC, &start_ts);
    while (true) {
        pthread_mutex_lock(&ex.lock);
        early_exit = ex.exited;
        pthread_mutex_unlock(&ex.lock);
        if (early_exit) break;

        if (test3d_all_h29_milestones_reached(s, board, uart_text, VPHONE_T8110_UART_TX_CAPTURE_CAP + 1U)) {
            milestones_hit = true;
            break;
        }
        clock_gettime(CLOCK_MONOTONIC, &now_ts);
        double elapsed = (double)(now_ts.tv_sec - start_ts.tv_sec) +
                         (double)(now_ts.tv_nsec - start_ts.tv_nsec) * 1e-9;
        if (elapsed >= 90.0) break;
        usleep(100000);
    }

    /* Capture CGImage and PNG while display sink is live before teardown. */
    CGImageRef img = milestones_hit ? vphone_hv_session_copy_cgimage(s) : NULL;
    uint64_t disp_frames = vphone_hv_session_get_frame_count(s);
    vphone_display_sink_t *sink = vphone_hv_session_get_display_sink(s);
    char tmp_png[128];
    snprintf(tmp_png, sizeof(tmp_png), "/tmp/vphone_h29_boot_test_%d_%d.png", (int)getpid(), run_index);
    int png_rc = (milestones_hit && sink) ? vphone_display_sink_save_png(sink, tmp_png) : -1;
    if (png_rc == 0) (void)unlink(tmp_png);

    if (!early_exit) {
        vphone_hv_session_stop(s);
        struct timespec dl;
        clock_gettime(CLOCK_REALTIME, &dl);
        dl.tv_sec += 10;
        pthread_mutex_lock(&ex.lock);
        while (!ex.exited) {
            if (pthread_cond_timedwait(&ex.cv, &ex.lock, &dl) == ETIMEDOUT) break;
        }
        pthread_mutex_unlock(&ex.lock);
    }

    pthread_mutex_lock(&ex.lock);
    bool did_exit = ex.exited;
    int exit_code = ex.code;
    char exit_reason[64];
    snprintf(exit_reason, sizeof(exit_reason), "%s", ex.reason);
    pthread_mutex_unlock(&ex.lock);

    vphone_t8110_ap_guard_stats_t gs;
    memset(&gs, 0, sizeof(gs));
    CHECK(vphone_hv_session_get_t8110_boot_stats(s, &gs) && gs.valid,
          "Test 3D get_t8110_boot_stats invalid");

    vphone_t8110_board_stats_t bs;
    memset(&bs, 0, sizeof(bs));
    vphone_t8110_board_get_stats(board, &bs);

    if (!(milestones_hit && did_exit && exit_code == 0)) {
        size_t ulen = vphone_t8110_uart_copy_tx(vphone_t8110_board_uart(board),
                                                (uint8_t *)uart_text, VPHONE_T8110_UART_TX_CAPTURE_CAP);
        uart_text[ulen] = '\0';
        const char *tail = (ulen > 1200U) ? (uart_text + ulen - 1200U) : uart_text;
        fprintf(stderr, "--- UART tail (%zu bytes) ---\n%s\n--- end UART tail ---\n", ulen, tail);
        vphone_hv_session_destroy(s);
    }

    CHECK(milestones_hit && did_exit && exit_code == 0,
          "Test 3D run %d/%d failed: milestones=%d early=%d did_exit=%d code=%d reason='%s' "
          "smc=(%d,%llu) sep=(%d,%llu) dcp=(%d,%llu) frames=%llu unhandled=%llu sr_u=%llu panic='%s'",
          run_index, total_runs, milestones_hit, early_exit, did_exit, exit_code, exit_reason,
          bs.smc_rtkit_ready, (unsigned long long)bs.smc_key_ops,
          bs.sep_os_active, (unsigned long long)bs.sep_msgs,
          bs.dcp_rtkit_ready, (unsigned long long)bs.dcp_swaps,
          (unsigned long long)disp_frames, (unsigned long long)bs.unhandled_mmio,
          (unsigned long long)bs.sysreg_traps_unhandled, gs.panic_message);

    CHECK(bs.unhandled_mmio == 0ULL, "Test 3D unhandled_mmio=%llu (last=0x%llx)",
          (unsigned long long)bs.unhandled_mmio, (unsigned long long)bs.last_unhandled_ipa);
    CHECK(bs.sysreg_traps_unhandled == 0ULL, "Test 3D sysreg_traps_unhandled=%llu",
          (unsigned long long)bs.sysreg_traps_unhandled);
    CHECK(bs.scanouts_rejected == 0ULL && bs.scanouts_presented >= 1ULL,
          "Test 3D scanouts=(%llu/%llu)",
          (unsigned long long)bs.scanouts_presented, (unsigned long long)bs.scanouts_rejected);
    CHECK(gs.panic_message[0] == '\0', "Test 3D panic='%s'", gs.panic_message);
    CHECK(png_rc == 0, "Test 3D PNG export failed: rc=%d", png_rc);
    CHECK(img != NULL, "Test 3D copy_cgimage returned NULL");

    /* Bit-exact pixel verification of the EL0-drawn 1125x2436 IOSurface test pattern. */
    size_t iw = CGImageGetWidth(img), ih = CGImageGetHeight(img);
    CHECK(iw == 1125U && ih == 2436U, "Test 3D CGImage size expected 1125x2436, got %zux%zu", iw, ih);
    size_t bpr = iw * 4U;
    uint8_t *px = (uint8_t *)calloc(ih, bpr);
    CHECK(px != NULL, "calloc CGImage pixel buffer");
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(px, iw, ih, 8, bpr, cs,
                                             kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CHECK(ctx != NULL, "CGBitmapContextCreate failed");
    CGContextDrawImage(ctx, CGRectMake(0, 0, (CGFloat)iw, (CGFloat)ih), img);
    CGContextRelease(ctx);
    CGColorSpaceRelease(cs);
    CGImageRelease(img);

    CHECK(h29_sample_argb(px, bpr, 0U, 0U) == 0xffffffffU &&
          h29_sample_argb(px, bpr, iw - 1U, ih - 1U) == 0xffffffffU,
          "Test 3D border mismatch");
    CHECK(h29_sample_argb(px, bpr, 40U, 40U) == 0xffff0000U &&
          h29_sample_argb(px, bpr, iw - 45U, 40U) == 0xff00ff00U &&
          h29_sample_argb(px, bpr, 40U, ih - 45U) == 0xff0000ffU &&
          h29_sample_argb(px, bpr, iw - 45U, ih - 45U) == 0xffffff00U,
          "Test 3D corner fiducials mismatch");
    static const uint32_t k_smpte[8] = {
        0xffffffffU, 0xffffe500U, 0xff00e5ffU, 0xff00e540U,
        0xffe500ffU, 0xffff2020U, 0xff2050ffU, 0xff141820U,
    };
    for (size_t i = 0U; i < 8U; i++) {
        size_t bx = 16U + i * ((iw - 32U) / 8U) + 40U;
        uint32_t got = h29_sample_argb(px, bpr, bx, 500U);
        CHECK(got == k_smpte[i], "Test 3D SMPTE bar[%zu] expected 0x%08x got 0x%08x", i, k_smpte[i], got);
    }
    CHECK(h29_sample_argb(px, bpr, 300U, 1600U) == 0xff10b981U &&
          h29_sample_argb(px, bpr, 800U, 1600U) == 0xfff59e0bU &&
          h29_sample_argb(px, bpr, 300U, 2100U) == 0xffef4444U &&
          h29_sample_argb(px, bpr, 800U, 2100U) == 0xff8b5cf6U,
          "Test 3D bottom quadrants mismatch");
    free(px);

    free(uart_text);
    free(rd_img);
    vphone_hv_session_destroy(s);
    CHECK(waitpid(-1, NULL, WNOHANG) < 0 && errno == ECHILD,
          "leaked child process after Test 3D destroy");

    printf("[PASS] Test 3D (run %d/%d): Live unmodified 24A437 6-core + SMC(ops=%llu) + SEP(msgs=%llu) + "
           "live iphone14d1ydcp.im4p(swaps=%llu) + EL0 IOSurface/IOMFB 1125x2436 bit-exact CGImage/PNG — "
           "frames=%llu rejected=0 mmio=(%llu/%llu unhandled=0) sysreg=(%llu/0) panic=\"\"\n",
           run_index, total_runs,
           (unsigned long long)bs.smc_key_ops, (unsigned long long)bs.sep_msgs,
           (unsigned long long)bs.dcp_swaps, (unsigned long long)disp_frames,
           (unsigned long long)bs.mmio_reads, (unsigned long long)bs.mmio_writes,
           (unsigned long long)bs.sysreg_traps_handled);
}

/* ==================== Test 3E: H30 Live Dual-Worker (AGX G14P + DCP) GPU Compute -> IOMFB Display ==================== */

static uint8_t *h30_build_launchd_macho(size_t *out_len, uint8_t out_cdhash[20]) {
    const uint32_t code_limit = 0xc000U;
    const size_t sig_sz = h28_codesig_alloc_size("com.apple.xpc.launchd", code_limit);
    const size_t total = (size_t)code_limit + sig_sz;
    uint8_t *buf = (uint8_t *)calloc(1U, total);
    CHECK(buf != NULL, "calloc H30 launchd macho");

    struct mach_header_64 *mh = (struct mach_header_64 *)buf;
    mh->magic = MH_MAGIC_64;
    mh->cputype = CPU_TYPE_ARM64;
    mh->cpusubtype = (cpu_subtype_t)0x80000002U; /* arm64e */
    mh->filetype = MH_EXECUTE;
    mh->flags = MH_NOUNDEFS | MH_DYLDLINK | MH_TWOLEVEL | MH_PIE;

    uint8_t *p = buf + sizeof(*mh);
    uint32_t ncmds = 0U;

    struct segment_command_64 *pz = (struct segment_command_64 *)p;
    pz->cmd = LC_SEGMENT_64;
    pz->cmdsize = sizeof(*pz);
    memcpy(pz->segname, "__PAGEZERO", 10U);
    pz->vmsize = 0x100000000ULL;
    p += pz->cmdsize;
    ncmds++;

    struct segment_command_64 *tx = (struct segment_command_64 *)p;
    tx->cmd = LC_SEGMENT_64;
    tx->cmdsize = sizeof(*tx) + sizeof(struct section_64);
    memcpy(tx->segname, "__TEXT", 6U);
    tx->vmaddr = 0x100000000ULL;
    tx->vmsize = 0x8000ULL;
    tx->fileoff = 0ULL;
    tx->filesize = 0x8000ULL;
    tx->maxprot = 5;
    tx->initprot = 5;
    tx->nsects = 1U;
    struct section_64 *st = (struct section_64 *)(p + sizeof(*tx));
    memcpy(st->sectname, "__text", 6U);
    memcpy(st->segname, "__TEXT", 6U);
    st->addr = 0x100004000ULL;
    st->size = 0x4000ULL;
    st->offset = 0x4000U;
    st->align = 4U;
    st->flags = S_ATTR_PURE_INSTRUCTIONS | S_ATTR_SOME_INSTRUCTIONS;
    p += tx->cmdsize;
    ncmds++;

    struct segment_command_64 *da = (struct segment_command_64 *)p;
    da->cmd = LC_SEGMENT_64;
    da->cmdsize = sizeof(*da) + sizeof(struct section_64);
    memcpy(da->segname, "__DATA", 6U);
    da->vmaddr = 0x100008000ULL;
    da->vmsize = 0x4000ULL;
    da->fileoff = 0x8000ULL;
    da->filesize = 0x4000ULL;
    da->maxprot = 3;
    da->initprot = 3;
    da->nsects = 1U;
    struct section_64 *sd = (struct section_64 *)(p + sizeof(*da));
    memcpy(sd->sectname, "__data", 6U);
    memcpy(sd->segname, "__DATA", 6U);
    sd->addr = 0x100008000ULL;
    sd->size = 0x4000ULL;
    sd->offset = 0x8000U;
    sd->align = 3U;
    p += da->cmdsize;
    ncmds++;

    struct segment_command_64 *le = (struct segment_command_64 *)p;
    le->cmd = LC_SEGMENT_64;
    le->cmdsize = sizeof(*le);
    memcpy(le->segname, "__LINKEDIT", 10U);
    le->vmaddr = 0x10000c000ULL;
    le->vmsize = 0x4000ULL;
    le->fileoff = code_limit;
    le->filesize = sig_sz;
    le->maxprot = 1;
    le->initprot = 1;
    p += le->cmdsize;
    ncmds++;

    struct dylinker_command *dl = (struct dylinker_command *)p;
    dl->cmd = LC_LOAD_DYLINKER;
    dl->cmdsize = 32U;
    dl->name.offset = 12U;
    memcpy(p + 12U, "/usr/lib/dyld", 14U);
    p += 32U;
    ncmds++;

    struct uuid_command *uu = (struct uuid_command *)p;
    uu->cmd = LC_UUID;
    uu->cmdsize = 24U;
    for (int i = 0; i < 16; i++) uu->uuid[i] = (uint8_t)(0x30 + i);
    p += 24U;
    ncmds++;

    struct build_version_command *bv = (struct build_version_command *)p;
    bv->cmd = LC_BUILD_VERSION;
    bv->cmdsize = 24U;
    bv->platform = PLATFORM_IOS;
    bv->minos = 0x00120000U;
    bv->sdk = 0x00120000U;
    p += 24U;
    ncmds++;

    struct entry_point_command *ep = (struct entry_point_command *)p;
    ep->cmd = LC_MAIN;
    ep->cmdsize = 24U;
    ep->entryoff = VPHONE_T8110_H30_LAUNCHD_ENTRYOFF;
    ep->stacksize = 0x10000ULL;
    p += 24U;
    ncmds++;

    struct linkedit_data_command *cs = (struct linkedit_data_command *)p;
    cs->cmd = LC_CODE_SIGNATURE;
    cs->cmdsize = 16U;
    cs->dataoff = code_limit;
    cs->datasize = (uint32_t)sig_sz;
    p += 16U;
    ncmds++;

    mh->ncmds = ncmds;
    mh->sizeofcmds = (uint32_t)(p - (buf + sizeof(*mh)));

    CHECK(sizeof(k_h30_launchd_text_blob) <= 0x4000U, "H30 text blob overflow");
    CHECK(sizeof(k_h30_launchd_data_blob) <= 0x4000U, "H30 data blob overflow");
    memcpy(buf + 0x4000U, k_h30_launchd_text_blob, sizeof(k_h30_launchd_text_blob));
    memcpy(buf + 0x8000U, k_h30_launchd_data_blob, sizeof(k_h30_launchd_data_blob));
    h28_write_codesig_v20400(buf, code_limit, 0x8000ULL, "com.apple.xpc.launchd", true, out_cdhash);

    *out_len = total;
    return buf;
}

static bool test3e_all_h30_milestones_reached(vphone_hv_session_t *s, vphone_t8110_board_t *board,
                                              char *uart_buf, size_t uart_cap) {
    vphone_t8110_board_stats_t bs = {0};
    vphone_t8110_board_get_stats(board, &bs);
    if (!bs.gfx_rtkit_ready || !bs.gfx_init_data_seen || !bs.dcp_rtkit_ready || bs.dcp_swaps < 1ULL) {
        return false;
    }
    if (vphone_hv_session_get_frame_count(s) < 1ULL) return false;
    size_t len = vphone_t8110_uart_copy_tx(vphone_t8110_board_uart(board), (uint8_t *)uart_buf, uart_cap - 1U);
    uart_buf[len] = '\0';
    if (strstr(uart_buf, "[T8110-EL0] H30 swap_submit kr=0x0") == NULL) return false;
    return true;
}

static void test3e_live_24a437_h30_agx_and_display(const char *fw_dir, const char *worker_exe,
                                                   int run_index, int total_runs,
                                                   const char *export_png_or_null) {
    CHECK(worker_exe != NULL && worker_exe[0] != '\0',
          "Test 3E requires --worker <path-to-vphone-hv>");

    size_t dyld_len = 0U, launchd_len = 0U, rd_len = 0U;
    uint8_t cdhashes[2][20];
    uint8_t *dyld_bin = h28_build_dyld_macho(&dyld_len, cdhashes[0]);
    uint8_t *launchd_bin = h30_build_launchd_macho(&launchd_len, cdhashes[1]);
    uint8_t *rd_img = h28_build_apfs_ramdisk(launchd_bin, launchd_len, dyld_bin, dyld_len, &rd_len);
    free(dyld_bin);
    free(launchd_bin);

    live_exit_t ex = {
        .lock = PTHREAD_MUTEX_INITIALIZER,
        .cv = PTHREAD_COND_INITIALIZER,
        .exited = false,
        .code = -1,
    };

    vphone_hv_config_t cfg = {0};
    cfg.board_kind = VPHONE_HV_BOARD_T8110_D16AP;
    cfg.fw_dir = fw_dir;
    cfg.t8110_direct_boot = true;
    cfg.t8110_boot_args = "rd=md0 serial=3 debug=0x8 -v keepsyms=1";
    cfg.t8110_ramdisk_bytes = rd_img;
    cfg.t8110_ramdisk_len = rd_len;
    cfg.t8110_extra_cdhashes = (const uint8_t (*)[20])cdhashes;
    cfg.t8110_extra_cdhash_count = 2U;
    cfg.t8110_spawn_workers = false;
    cfg.t8110_dcp_live_worker = true;
    cfg.t8110_gfx_live_worker = true;
    cfg.t8110_worker_exe = worker_exe;
    cfg.cpu_count = VPHONE_T8110_CPU_CORE_COUNT;
    cfg.memory_bytes = VPHONE_T8110_DEFAULT_DIRECT_DRAM;
    cfg.net_fd = -1;
    cfg.gdb_port = -1;
    cfg.headless = true;
    cfg.on_exit = live_on_exit;
    cfg.on_exit_ctx = &ex;

    char err[256] = "";
    vphone_hv_session_t *s = vphone_hv_session_create(&cfg, err, sizeof(err));
    CHECK(s != NULL, "Test 3E run %d/%d: vphone_hv_session_create failed: %s",
          run_index, total_runs, err);

    vphone_t8110_board_t *board = vphone_hv_session_get_t8110_board(s);
    CHECK(board != NULL, "Test 3E session board NULL");
    vphone_t8110_uart_set_tx_cb(vphone_t8110_board_uart(board), NULL, NULL);

    CHECK(vphone_hv_session_start(s) == 0, "Test 3E vphone_hv_session_start failed");

    char *uart_text = (char *)calloc(1U, VPHONE_T8110_UART_TX_CAPTURE_CAP + 1U);
    CHECK(uart_text != NULL, "calloc uart_text");

    bool milestones_hit = false;
    bool early_exit = false;
    struct timespec start_ts, now_ts;
    clock_gettime(CLOCK_MONOTONIC, &start_ts);
    while (true) {
        pthread_mutex_lock(&ex.lock);
        early_exit = ex.exited;
        pthread_mutex_unlock(&ex.lock);
        if (early_exit) break;

        if (test3e_all_h30_milestones_reached(s, board, uart_text, VPHONE_T8110_UART_TX_CAPTURE_CAP + 1U)) {
            milestones_hit = true;
            break;
        }
        clock_gettime(CLOCK_MONOTONIC, &now_ts);
        double elapsed = (double)(now_ts.tv_sec - start_ts.tv_sec) +
                         (double)(now_ts.tv_nsec - start_ts.tv_nsec) * 1e-9;
        if (elapsed >= 45.0) break;
        usleep(100000);
    }

    size_t ulen = vphone_t8110_uart_copy_tx(vphone_t8110_board_uart(board), (uint8_t *)uart_text,
                                            VPHONE_T8110_UART_TX_CAPTURE_CAP);
    uart_text[ulen] = '\0';
    if (getenv("T8110_H30_DUMP_UART")) {
        const char *el0 = strstr(uart_text, "[T8110-EL0]");
        fprintf(stderr, "=== H30 EL0 UART ===\n%s\n=== END ===\n", el0 ? el0 : uart_text);
    }

    CGImageRef img = milestones_hit ? vphone_hv_session_copy_cgimage(s) : NULL;
    uint64_t disp_frames = vphone_hv_session_get_frame_count(s);
    vphone_display_sink_t *sink = vphone_hv_session_get_display_sink(s);
    int png_rc = -1;
    if (milestones_hit && sink) {
        if (export_png_or_null && export_png_or_null[0]) {
            png_rc = vphone_display_sink_save_png(sink, export_png_or_null);
        } else {
            char tmp_png[128];
            snprintf(tmp_png, sizeof(tmp_png), "/tmp/vphone_h30_boot_test_%d_%d.png", (int)getpid(), run_index);
            png_rc = vphone_display_sink_save_png(sink, tmp_png);
            if (png_rc == 0) (void)unlink(tmp_png);
        }
    }

    if (!early_exit) {
        vphone_hv_session_stop(s);
        struct timespec dl;
        clock_gettime(CLOCK_REALTIME, &dl);
        dl.tv_sec += 10;
        pthread_mutex_lock(&ex.lock);
        while (!ex.exited) {
            if (pthread_cond_timedwait(&ex.cv, &ex.lock, &dl) == ETIMEDOUT) break;
        }
        pthread_mutex_unlock(&ex.lock);
    }

    pthread_mutex_lock(&ex.lock);
    bool did_exit = ex.exited;
    int exit_code = ex.code;
    char exit_reason[64];
    snprintf(exit_reason, sizeof(exit_reason), "%s", ex.reason);
    pthread_mutex_unlock(&ex.lock);

    vphone_t8110_ap_guard_stats_t gs;
    memset(&gs, 0, sizeof(gs));
    CHECK(vphone_hv_session_get_t8110_boot_stats(s, &gs) && gs.valid,
          "Test 3E get_t8110_boot_stats invalid");

    vphone_t8110_board_stats_t bs;
    memset(&bs, 0, sizeof(bs));
    vphone_t8110_board_get_stats(board, &bs);

    if (!(milestones_hit && did_exit && exit_code == 0)) {
        size_t ulen = vphone_t8110_uart_copy_tx(vphone_t8110_board_uart(board),
                                                (uint8_t *)uart_text, VPHONE_T8110_UART_TX_CAPTURE_CAP);
        uart_text[ulen] = '\0';
        const char *tail = (ulen > 1200U) ? (uart_text + ulen - 1200U) : uart_text;
        fprintf(stderr, "--- UART tail (%zu bytes) ---\n%s\n--- end UART tail ---\n", ulen, tail);
        vphone_hv_session_destroy(s);
    }

    CHECK(milestones_hit && did_exit && exit_code == 0,
          "Test 3E run %d/%d failed: milestones=%d early=%d did_exit=%d code=%d reason='%s' "
          "gfx=(rtk=%d init=%d cdm=%llu/%llu thr=%llu bytes=%llu irqs=%llu chg=%u) "
          "dcp=(%d,%llu) frames=%llu unhandled=%llu sr_u=%llu panic='%s'",
          run_index, total_runs, milestones_hit, early_exit, did_exit, exit_code, exit_reason,
          bs.gfx_rtkit_ready, bs.gfx_init_data_seen,
          (unsigned long long)bs.gfx_cdm_kicks, (unsigned long long)bs.gfx_cdm_launches,
          (unsigned long long)bs.gfx_usc_threads, (unsigned long long)bs.gfx_gpu_bytes_written,
          (unsigned long long)bs.gfx_gpu_irqs, bs.gfx_changed_text_pages,
          bs.dcp_rtkit_ready, (unsigned long long)bs.dcp_swaps,
          (unsigned long long)disp_frames, (unsigned long long)bs.unhandled_mmio,
          (unsigned long long)bs.sysreg_traps_unhandled, gs.panic_message);

    CHECK(bs.unhandled_mmio == 0ULL, "Test 3E unhandled_mmio=%llu (last=0x%llx)",
          (unsigned long long)bs.unhandled_mmio, (unsigned long long)bs.last_unhandled_ipa);
    CHECK(bs.sysreg_traps_unhandled == 0ULL, "Test 3E sysreg_traps_unhandled=%llu",
          (unsigned long long)bs.sysreg_traps_unhandled);
    CHECK(bs.gfx_changed_text_pages == 0U, "Test 3E gfx_changed_text_pages=%u",
          bs.gfx_changed_text_pages);
    if (!(bs.gfx_cdm_kicks >= 1ULL && bs.gfx_cdm_launches >= 13ULL &&
          bs.gfx_gpu_bytes_written >= 11000000ULL && bs.gfx_gpu_irqs >= 1ULL)) {
        fprintf(stderr, "=== Test 3E UART dump ===\n%s\n=== end UART ===\n", uart_text);
    }
    CHECK(bs.gfx_cdm_kicks >= 1ULL && bs.gfx_cdm_launches >= 13ULL &&
          bs.gfx_gpu_bytes_written >= 11000000ULL && bs.gfx_gpu_irqs >= 1ULL,
          "Test 3E expected live G14P CDM+USC execution: kicks=%llu launches=%llu thr=%llu bytes=%llu irqs=%llu",
          (unsigned long long)bs.gfx_cdm_kicks, (unsigned long long)bs.gfx_cdm_launches,
          (unsigned long long)bs.gfx_usc_threads, (unsigned long long)bs.gfx_gpu_bytes_written,
          (unsigned long long)bs.gfx_gpu_irqs);
    CHECK(strstr(uart_text, "H30 GPU result fp0=0x40100000 fp7=0x41820000 px0=0xFFFFFFFF px_banner=0xFF1A4FD6") != NULL,
          "Test 3E missing bit-exact GPU FP32 + pixel verification in EL0 UART");
    CHECK(bs.scanouts_rejected == 0ULL && bs.scanouts_presented >= 1ULL,
          "Test 3E scanouts=(%llu/%llu)",
          (unsigned long long)bs.scanouts_presented, (unsigned long long)bs.scanouts_rejected);
    CHECK(gs.panic_message[0] == '\0', "Test 3E panic='%s'", gs.panic_message);
    CHECK(png_rc == 0 && img != NULL, "Test 3E CGImage/PNG failed");

    /* Bit-exact verification of the GPU-rendered 1125x2436 BGRA8 IOSurface through live DCP! */
    size_t iw = CGImageGetWidth(img), ih = CGImageGetHeight(img);
    CHECK(iw == 1125U && ih == 2436U, "Test 3E CGImage size expected 1125x2436, got %zux%zu", iw, ih);
    size_t bpr = iw * 4U;
    uint8_t *px = (uint8_t *)calloc(ih, bpr);
    CHECK(px != NULL, "calloc CGImage pixel buffer");
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(px, iw, ih, 8, bpr, cs,
                                             kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CHECK(ctx != NULL, "CGBitmapContextCreate failed");
    CGContextDrawImage(ctx, CGRectMake(0, 0, (CGFloat)iw, (CGFloat)ih), img);
    CGContextRelease(ctx);
    CGColorSpaceRelease(cs);
    CGImageRelease(img);

    static const uint32_t k_exp_y[12]   = { 8U, 100U, 360U, 600U, 840U, 1080U, 1320U, 1560U, 1800U, 2040U, 2280U, 2428U };
    static const uint32_t k_exp_col[12] = {
        0xffffffffU, 0xff1a4fd6U, 0xffffffffU, 0xffffe500U, 0xff00e5ffU, 0xff00e540U,
        0xffe500ffU, 0xffff2020U, 0xff2050ffU, 0xff10b981U, 0xff8b5cf6U, 0xffffffffU
    };
    for (size_t bi = 0U; bi < 12U; bi++) {
        uint32_t got = h29_sample_argb(px, bpr, 500U, k_exp_y[bi]);
        CHECK(got == k_exp_col[bi], "Test 3E GPU band[%zu] y=%u expected 0x%08x got 0x%08x",
              bi, k_exp_y[bi], k_exp_col[bi], got);
    }
    free(px);

    free(uart_text);
    free(rd_img);
    vphone_hv_session_destroy(s);
    CHECK(waitpid(-1, NULL, WNOHANG) < 0 && errno == ECHILD,
          "leaked child process after Test 3E destroy");

    printf("[PASS] Test 3E (run %d/%d): Live unmodified 24A437 6-core + live armfw_g14p.im4p(cdm=%llu/%llu thr=%llu bytes=%llu chg=0) + "
           "live iphone14d1ydcp.im4p(swaps=%llu) + EL0 AGX->IOSurface->IOMFB 1125x2436 bit-exact CGImage/PNG — "
           "frames=%llu rejected=0 mmio=(%llu/%llu unhandled=0) sysreg=(%llu/0) panic=\"\"\n",
           run_index, total_runs,
           (unsigned long long)bs.gfx_cdm_kicks, (unsigned long long)bs.gfx_cdm_launches,
           (unsigned long long)bs.gfx_usc_threads, (unsigned long long)bs.gfx_gpu_bytes_written,
           (unsigned long long)bs.dcp_swaps, (unsigned long long)disp_frames,
           (unsigned long long)bs.mmio_reads, (unsigned long long)bs.mmio_writes,
           (unsigned long long)bs.sysreg_traps_handled);
}

/* ==================== Test 3F: H31 Live AGX G14P 3D (VDM/TA + ISP/3D + Host Metal) Multi-Frame Display ==================== */

static uint8_t *h31_build_launchd_macho(size_t *out_len, uint8_t out_cdhash[20]) {
    const uint32_t code_limit = 0xc000U;
    const size_t sig_sz = h28_codesig_alloc_size("com.apple.xpc.launchd", code_limit);
    const size_t total = (size_t)code_limit + sig_sz;
    uint8_t *buf = (uint8_t *)calloc(1U, total);
    CHECK(buf != NULL, "calloc H31 launchd macho");

    struct mach_header_64 *mh = (struct mach_header_64 *)buf;
    mh->magic = MH_MAGIC_64;
    mh->cputype = CPU_TYPE_ARM64;
    mh->cpusubtype = (cpu_subtype_t)0x80000002U;
    mh->filetype = MH_EXECUTE;
    mh->flags = MH_NOUNDEFS | MH_DYLDLINK | MH_TWOLEVEL | MH_PIE;

    uint8_t *p = buf + sizeof(*mh);
    uint32_t ncmds = 0U;

    struct segment_command_64 *pz = (struct segment_command_64 *)p;
    pz->cmd = LC_SEGMENT_64;
    pz->cmdsize = sizeof(*pz);
    memcpy(pz->segname, "__PAGEZERO", 10U);
    pz->vmsize = 0x100000000ULL;
    p += pz->cmdsize; ncmds++;

    struct segment_command_64 *tx = (struct segment_command_64 *)p;
    tx->cmd = LC_SEGMENT_64;
    tx->cmdsize = sizeof(*tx) + sizeof(struct section_64);
    memcpy(tx->segname, "__TEXT", 6U);
    tx->vmaddr = 0x100000000ULL;
    tx->vmsize = 0x8000ULL;
    tx->fileoff = 0ULL;
    tx->filesize = 0x8000ULL;
    tx->maxprot = 5;
    tx->initprot = 5;
    tx->nsects = 1U;
    struct section_64 *st = (struct section_64 *)(p + sizeof(*tx));
    memcpy(st->sectname, "__text", 6U);
    memcpy(st->segname, "__TEXT", 6U);
    st->addr = 0x100004000ULL;
    st->size = 0x4000ULL;
    st->offset = 0x4000U;
    st->align = 4U;
    st->flags = S_ATTR_PURE_INSTRUCTIONS | S_ATTR_SOME_INSTRUCTIONS;
    p += tx->cmdsize; ncmds++;

    struct segment_command_64 *da = (struct segment_command_64 *)p;
    da->cmd = LC_SEGMENT_64;
    da->cmdsize = sizeof(*da) + sizeof(struct section_64);
    memcpy(da->segname, "__DATA", 6U);
    da->vmaddr = 0x100008000ULL;
    da->vmsize = 0x4000ULL;
    da->fileoff = 0x8000ULL;
    da->filesize = 0x4000ULL;
    da->maxprot = 3;
    da->initprot = 3;
    da->nsects = 1U;
    struct section_64 *sd = (struct section_64 *)(p + sizeof(*da));
    memcpy(sd->sectname, "__data", 6U);
    memcpy(sd->segname, "__DATA", 6U);
    sd->addr = 0x100008000ULL;
    sd->size = 0x4000ULL;
    sd->offset = 0x8000U;
    sd->align = 3U;
    p += da->cmdsize; ncmds++;

    struct segment_command_64 *le = (struct segment_command_64 *)p;
    le->cmd = LC_SEGMENT_64;
    le->cmdsize = sizeof(*le);
    memcpy(le->segname, "__LINKEDIT", 10U);
    le->vmaddr = 0x10000c000ULL;
    le->vmsize = 0x4000ULL;
    le->fileoff = code_limit;
    le->filesize = sig_sz;
    le->maxprot = 1;
    le->initprot = 1;
    p += le->cmdsize; ncmds++;

    struct dylinker_command *dl = (struct dylinker_command *)p;
    dl->cmd = LC_LOAD_DYLINKER;
    dl->cmdsize = 32U;
    dl->name.offset = 12U;
    memcpy(p + 12U, "/usr/lib/dyld", 14U);
    p += 32U; ncmds++;

    struct uuid_command *uu = (struct uuid_command *)p;
    uu->cmd = LC_UUID;
    uu->cmdsize = 24U;
    for (int i = 0; i < 16; i++) uu->uuid[i] = (uint8_t)(0x31 + i);
    p += 24U; ncmds++;

    struct build_version_command *bv = (struct build_version_command *)p;
    bv->cmd = LC_BUILD_VERSION;
    bv->cmdsize = 24U;
    bv->platform = PLATFORM_IOS;
    bv->minos = 0x00120000U;
    bv->sdk = 0x00120000U;
    p += 24U; ncmds++;

    struct entry_point_command *ep = (struct entry_point_command *)p;
    ep->cmd = LC_MAIN;
    ep->cmdsize = 24U;
    ep->entryoff = VPHONE_T8110_H31_LAUNCHD_ENTRYOFF;
    ep->stacksize = 0x10000ULL;
    p += 24U; ncmds++;

    struct linkedit_data_command *cs = (struct linkedit_data_command *)p;
    cs->cmd = LC_CODE_SIGNATURE;
    cs->cmdsize = 16U;
    cs->dataoff = code_limit;
    cs->datasize = (uint32_t)sig_sz;
    p += 16U; ncmds++;

    mh->ncmds = ncmds;
    mh->sizeofcmds = (uint32_t)(p - (buf + sizeof(*mh)));

    CHECK(sizeof(k_h31_launchd_text_blob) <= 0x4000U, "H31 text blob overflow");
    CHECK(sizeof(k_h31_launchd_data_blob) <= 0x4000U, "H31 data blob overflow");
    memcpy(buf + 0x4000U, k_h31_launchd_text_blob, sizeof(k_h31_launchd_text_blob));
    memcpy(buf + 0x8000U, k_h31_launchd_data_blob, sizeof(k_h31_launchd_data_blob));
    h28_write_codesig_v20400(buf, code_limit, 0x8000ULL, "com.apple.xpc.launchd", true, out_cdhash);

    *out_len = total;
    return buf;
}

static bool h31_color_near(uint32_t got, uint32_t exp, int tol) {
    for (int shift = 0; shift < 32; shift += 8) {
        int a = (int)((got >> shift) & 0xffU);
        int b = (int)((exp >> shift) & 0xffU);
        int d = a - b;
        if (d < 0) d = -d;
        if (d > tol) return false;
    }
    return true;
}

static bool test3f_all_h31_milestones_reached(vphone_hv_session_t *s, vphone_t8110_board_t *board,
                                              char *uart_buf, size_t uart_cap) {
    vphone_t8110_board_stats_t bs = {0};
    vphone_t8110_board_get_stats(board, &bs);
    if (!bs.gfx_rtkit_ready || !bs.gfx_init_data_seen || !bs.dcp_rtkit_ready || bs.dcp_swaps < 2ULL) {
        return false;
    }
    if (vphone_hv_session_get_frame_count(s) < 2ULL) return false;
    size_t len = vphone_t8110_uart_copy_tx(vphone_t8110_board_uart(board), (uint8_t *)uart_buf, uart_cap - 1U);
    uart_buf[len] = '\0';
    if (strstr(uart_buf, "[T8110-EL0] H31 swap_submit frame=1 kr=0x0") == NULL) return false;
    return true;
}

static void test3f_live_24a437_h31_agx_3d_and_display(const char *fw_dir, const char *worker_exe,
                                                      int run_index, int total_runs,
                                                      const char *export_png_or_null) {
    CHECK(worker_exe != NULL && worker_exe[0] != '\0',
          "Test 3F requires --worker <path-to-vphone-hv>");

    size_t dyld_len = 0U, launchd_len = 0U, rd_len = 0U;
    uint8_t cdhashes[2][20];
    uint8_t *dyld_bin = h28_build_dyld_macho(&dyld_len, cdhashes[0]);
    uint8_t *launchd_bin = h31_build_launchd_macho(&launchd_len, cdhashes[1]);
    uint8_t *rd_img = h28_build_apfs_ramdisk(launchd_bin, launchd_len, dyld_bin, dyld_len, &rd_len);
    free(dyld_bin);
    free(launchd_bin);

    live_exit_t ex = {
        .lock = PTHREAD_MUTEX_INITIALIZER,
        .cv = PTHREAD_COND_INITIALIZER,
        .exited = false,
        .code = -1,
    };

    vphone_hv_config_t cfg = {0};
    cfg.board_kind = VPHONE_HV_BOARD_T8110_D16AP;
    cfg.fw_dir = fw_dir;
    cfg.t8110_direct_boot = true;
    cfg.t8110_boot_args = "rd=md0 serial=3 debug=0x8 -v keepsyms=1";
    cfg.t8110_ramdisk_bytes = rd_img;
    cfg.t8110_ramdisk_len = rd_len;
    cfg.t8110_extra_cdhashes = (const uint8_t (*)[20])cdhashes;
    cfg.t8110_extra_cdhash_count = 2U;
    cfg.t8110_spawn_workers = false;
    cfg.t8110_dcp_live_worker = true;
    cfg.t8110_gfx_live_worker = true;
    cfg.t8110_worker_exe = worker_exe;
    cfg.cpu_count = VPHONE_T8110_CPU_CORE_COUNT;
    cfg.memory_bytes = VPHONE_T8110_DEFAULT_DIRECT_DRAM;
    cfg.net_fd = -1;
    cfg.gdb_port = -1;
    cfg.headless = true;
    cfg.on_exit = live_on_exit;
    cfg.on_exit_ctx = &ex;

    char err[256] = "";
    vphone_hv_session_t *s = vphone_hv_session_create(&cfg, err, sizeof(err));
    CHECK(s != NULL, "Test 3F run %d/%d: vphone_hv_session_create failed: %s",
          run_index, total_runs, err);

    vphone_t8110_board_t *board = vphone_hv_session_get_t8110_board(s);
    CHECK(board != NULL, "Test 3F session board NULL");
    if (!getenv("T8110_H31_DUMP_UART")) {
        vphone_t8110_uart_set_tx_cb(vphone_t8110_board_uart(board), NULL, NULL);
    }

    CHECK(vphone_hv_session_start(s) == 0, "Test 3F vphone_hv_session_start failed");

    char *uart_text = (char *)calloc(1U, VPHONE_T8110_UART_TX_CAPTURE_CAP + 1U);
    CHECK(uart_text != NULL, "calloc uart_text");

    bool milestones_hit = false;
    bool early_exit = false;
    struct timespec start_ts, now_ts;
    clock_gettime(CLOCK_MONOTONIC, &start_ts);
    while (true) {
        pthread_mutex_lock(&ex.lock);
        early_exit = ex.exited;
        pthread_mutex_unlock(&ex.lock);
        if (early_exit) break;

        if (test3f_all_h31_milestones_reached(s, board, uart_text, VPHONE_T8110_UART_TX_CAPTURE_CAP + 1U)) {
            milestones_hit = true;
            break;
        }
        clock_gettime(CLOCK_MONOTONIC, &now_ts);
        double elapsed = (double)(now_ts.tv_sec - start_ts.tv_sec) +
                         (double)(now_ts.tv_nsec - start_ts.tv_nsec) * 1e-9;
        if (elapsed >= 45.0) break;
        usleep(100000);
    }

    size_t ulen = vphone_t8110_uart_copy_tx(vphone_t8110_board_uart(board), (uint8_t *)uart_text,
                                            VPHONE_T8110_UART_TX_CAPTURE_CAP);
    uart_text[ulen] = '\0';
    if (getenv("T8110_H31_DUMP_UART") || !milestones_hit) {
        const char *el0 = strstr(uart_text, "[T8110-EL0]");
        fprintf(stderr, "=== H31 EL0 UART ===\n%s\n=== END ===\n", el0 ? el0 : uart_text);
    }

    CGImageRef img = milestones_hit ? vphone_hv_session_copy_cgimage(s) : NULL;
    uint64_t disp_frames = vphone_hv_session_get_frame_count(s);
    vphone_display_sink_t *sink = vphone_hv_session_get_display_sink(s);
    int png_rc = -1;
    if (milestones_hit && sink) {
        if (export_png_or_null && export_png_or_null[0]) {
            png_rc = vphone_display_sink_save_png(sink, export_png_or_null);
        } else {
            char tmp_png[128];
            snprintf(tmp_png, sizeof(tmp_png), "/tmp/vphone_h31_boot_test_%d_%d.png", (int)getpid(), run_index);
            png_rc = vphone_display_sink_save_png(sink, tmp_png);
            if (png_rc == 0) (void)unlink(tmp_png);
        }
    }

    if (!early_exit) {
        vphone_hv_session_stop(s);
        struct timespec dl;
        clock_gettime(CLOCK_REALTIME, &dl);
        dl.tv_sec += 10;
        pthread_mutex_lock(&ex.lock);
        while (!ex.exited) {
            if (pthread_cond_timedwait(&ex.cv, &ex.lock, &dl) == ETIMEDOUT) break;
        }
        pthread_mutex_unlock(&ex.lock);
    }

    pthread_mutex_lock(&ex.lock);
    bool did_exit = ex.exited;
    int exit_code = ex.code;
    char exit_reason[64];
    snprintf(exit_reason, sizeof(exit_reason), "%s", ex.reason);
    pthread_mutex_unlock(&ex.lock);

    vphone_t8110_ap_guard_stats_t gs;
    memset(&gs, 0, sizeof(gs));
    CHECK(vphone_hv_session_get_t8110_boot_stats(s, &gs) && gs.valid,
          "Test 3F get_t8110_boot_stats invalid");

    vphone_t8110_board_stats_t bs;
    memset(&bs, 0, sizeof(bs));
    vphone_t8110_board_get_stats(board, &bs);

    if (!(milestones_hit && did_exit && exit_code == 0)) {
        size_t ulen = vphone_t8110_uart_copy_tx(vphone_t8110_board_uart(board),
                                                (uint8_t *)uart_text, VPHONE_T8110_UART_TX_CAPTURE_CAP);
        uart_text[ulen] = '\0';
        const char *tail = (ulen > 1200U) ? (uart_text + ulen - 1200U) : uart_text;
        fprintf(stderr, "--- UART tail (%zu bytes) ---\n%s\n--- end UART tail ---\n", ulen, tail);
        vphone_hv_session_destroy(s);
    }

    CHECK(milestones_hit && did_exit && exit_code == 0,
          "Test 3F run %d/%d failed: milestones=%d early=%d did_exit=%d code=%d reason='%s' "
          "gfx=(rtk=%d init=%d vdm=%llu draws=%llu tris=%llu 3d=%llu metal=%u/%llu bytes=%llu irqs=%llu chg=%u) "
          "dcp=(%d,%llu) frames=%llu unhandled=%llu sr_u=%llu panic='%s'",
          run_index, total_runs, milestones_hit, early_exit, did_exit, exit_code, exit_reason,
          bs.gfx_rtkit_ready, bs.gfx_init_data_seen,
          (unsigned long long)bs.gfx_vdm_kicks, (unsigned long long)bs.gfx_vdm_draws,
          (unsigned long long)bs.gfx_vdm_triangles, (unsigned long long)bs.gfx_3d_kicks,
          bs.gfx_metal_active, (unsigned long long)bs.gfx_metal_3d_passes,
          (unsigned long long)bs.gfx_gpu_bytes_written, (unsigned long long)bs.gfx_gpu_irqs,
          bs.gfx_changed_text_pages, bs.dcp_rtkit_ready, (unsigned long long)bs.dcp_swaps,
          (unsigned long long)disp_frames, (unsigned long long)bs.unhandled_mmio,
          (unsigned long long)bs.sysreg_traps_unhandled, gs.panic_message);

    CHECK(bs.unhandled_mmio == 0ULL, "Test 3F unhandled_mmio=%llu (last=0x%llx)",
          (unsigned long long)bs.unhandled_mmio, (unsigned long long)bs.last_unhandled_ipa);
    CHECK(bs.sysreg_traps_unhandled == 0ULL, "Test 3F sysreg_traps_unhandled=%llu",
          (unsigned long long)bs.sysreg_traps_unhandled);
    CHECK(bs.gfx_changed_text_pages == 0U, "Test 3F gfx_changed_text_pages=%u",
          bs.gfx_changed_text_pages);
    CHECK(bs.gfx_vdm_kicks >= 2ULL && bs.gfx_vdm_draws >= 8ULL && bs.gfx_vdm_triangles >= 14ULL &&
          bs.gfx_3d_kicks >= 2ULL && bs.gfx_gpu_bytes_written >= 22000000ULL,
          "Test 3F expected live G14P 3D VDM/TA+ISP execution: vdm=%llu draws=%llu tris=%llu 3d=%llu bytes=%llu",
          (unsigned long long)bs.gfx_vdm_kicks, (unsigned long long)bs.gfx_vdm_draws,
          (unsigned long long)bs.gfx_vdm_triangles, (unsigned long long)bs.gfx_3d_kicks,
          (unsigned long long)bs.gfx_gpu_bytes_written);
    CHECK(bs.scanouts_rejected == 0ULL && bs.scanouts_presented >= 2ULL,
          "Test 3F scanouts=(%llu/%llu)",
          (unsigned long long)bs.scanouts_presented, (unsigned long long)bs.scanouts_rejected);
    CHECK(gs.panic_message[0] == '\0', "Test 3F panic='%s'", gs.panic_message);
    CHECK(png_rc == 0 && img != NULL, "Test 3F CGImage/PNG failed");

    /* Verify Frame 1 3D rendered pixels through live DCP -> VPhoneDisplaySink -> CGImage! */
    size_t iw = CGImageGetWidth(img), ih = CGImageGetHeight(img);
    CHECK(iw == 1125U && ih == 2436U, "Test 3F CGImage size expected 1125x2436, got %zux%zu", iw, ih);
    size_t bpr = iw * 4U;
    uint8_t *px = (uint8_t *)calloc(ih, bpr);
    CHECK(px != NULL, "calloc CGImage pixel buffer");
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(px, iw, ih, 8, bpr, cs,
                                             kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CHECK(ctx != NULL, "CGBitmapContextCreate failed");
    CGContextDrawImage(ctx, CGRectMake(0, 0, (CGFloat)iw, (CGFloat)ih), img);
    CGContextRelease(ctx);
    CGColorSpaceRelease(cs);
    CGImageRelease(img);

    /* 1. Clear color (#0F172A) in background */
    uint32_t p_bg = h29_sample_argb(px, bpr, 10U, 10U);
    CHECK(p_bg == 0xff0f172aU, "Test 3F background clear expected 0xff0f172a got 0x%08x", p_bg);

    /* 2. Animated USC Vertex Shader Gouraud RGB triangle (Frame 1 shifted +0.08 -> apex x ~= 607, y ~= 170) */
    uint32_t p_apex = h29_sample_argb(px, bpr, 607U, 240U);
    CHECK(((p_apex >> 16) & 0xffU) > 200U && ((p_apex >> 8) & 0xffU) < 90U,
          "Test 3F Gouraud triangle apex expected red-dominant, got 0x%08x", p_apex);

    /* 3. Morton-twiddled 64x64 2D texture quad (lower unblended half y ~= 1650):
     *    Quad spans x in [157..967], y in [1145..1851]. At y=1650, v ~= 0.715 -> cy=2 (rows 32..47).
     *    Tile (cx=0,cy=2) -> Gold #FFED66 at x=250; Tile (cx=1,cy=2) -> Emerald #22C55E at x=450;
     *    Tile (cx=2,cy=2) -> Coral #FF5E5B at x=660; Tile (cx=3,cy=2) -> Cyan #00CECB at x=870. */
    uint32_t p_t0 = h29_sample_argb(px, bpr, 250U, 1650U);
    uint32_t p_t1 = h29_sample_argb(px, bpr, 450U, 1650U);
    uint32_t p_t2 = h29_sample_argb(px, bpr, 660U, 1650U);
    uint32_t p_t3 = h29_sample_argb(px, bpr, 870U, 1650U);
    CHECK(h31_color_near(p_t0, 0xffffed66U, 2) &&
          h31_color_near(p_t1, 0xff22c55eU, 2) &&
          h31_color_near(p_t2, 0xffff5e5bU, 2) &&
          h31_color_near(p_t3, 0xff00cecbU, 2),
          "Test 3F Morton-twiddled texture mismatch: got (0x%08x, 0x%08x, 0x%08x, 0x%08x)",
          p_t0, p_t1, p_t2, p_t3);

    /* 4. Subroutine VDM_STREAM_LINK + 0xFFFF primitive-restart ribbons: Emerald | Clear gap | Amber */
    uint32_t p_rib = h29_sample_argb(px, bpr, 300U, 2120U);
    uint32_t p_gap = h29_sample_argb(px, bpr, 562U, 2120U);
    uint32_t p_amb = h29_sample_argb(px, bpr, 820U, 2120U);
    CHECK(h31_color_near(p_rib, 0xff0fba82U, 2) &&
          p_gap == 0xff0f172aU &&
          h31_color_near(p_amb, 0xfff59e0aU, 2),
          "Test 3F subroutine restart ribbons mismatch: rib=0x%08x gap=0x%08x amb=0x%08x",
          p_rib, p_gap, p_amb);

    /* 5. Alpha-blended royal-blue glass card over Morton texture at (450, 1250) (where tex is Cyan #00CECB):
     *    src = (25.5, 79.05, 214.2) @ a=0.55 over dst = (0, 206, 203) -> ~(14, 136, 209) = 0xff0e88d1 */
    uint32_t p_bld = h29_sample_argb(px, bpr, 450U, 1250U);
    CHECK(h31_color_near(p_bld, 0xff0e88d1U, 4),
          "Test 3F alpha-blended glass card mismatch: got 0x%08x expected ~0xff0e88d1", p_bld);

    free(px);
    free(uart_text);
    free(rd_img);
    vphone_hv_session_destroy(s);
    CHECK(waitpid(-1, NULL, WNOHANG) < 0 && errno == ECHILD,
          "leaked child process after Test 3F destroy");

    printf("[PASS] Test 3F (run %d/%d): Live unmodified 24A437 6-core + live armfw_g14p.im4p(vdm=%llu draws=%llu tris=%llu 3d=%llu metal=%u/%llu bytes=%llu chg=0) + "
           "live iphone14d1ydcp.im4p(swaps=%llu) + EL0 2-frame 3D->IOSurface->IOMFB 1125x2436 CGImage/PNG — "
           "frames=%llu rejected=0 mmio=(%llu/%llu unhandled=0) sysreg=(%llu/0) panic=\"\"\n",
           run_index, total_runs,
           (unsigned long long)bs.gfx_vdm_kicks, (unsigned long long)bs.gfx_vdm_draws,
           (unsigned long long)bs.gfx_vdm_triangles, (unsigned long long)bs.gfx_3d_kicks,
           bs.gfx_metal_active, (unsigned long long)bs.gfx_metal_3d_passes,
           (unsigned long long)bs.gfx_gpu_bytes_written,
           (unsigned long long)bs.dcp_swaps, (unsigned long long)disp_frames,
           (unsigned long long)bs.mmio_reads, (unsigned long long)bs.mmio_writes,
           (unsigned long long)bs.sysreg_traps_handled);
}

/* ==================== Test 3G: Native APFS root and userspace ==================== */

static void test3g_verify_staging(vphone_hv_session_t *session, vphone_t8110_board_t *board, const char *dir) {
    vphone_t8110_boot_layout_t layout;
    CHECK(vphone_hv_session_get_t8110_boot_layout(session, &layout), "3G missing boot layout");
    CHECK(!layout.ramdisk_pa && !layout.ramdisk_size && layout.root_hash_present,
          "3G requires a disk root and SSV authentication blob");
    const uint8_t *ram = vphone_t8110_ram_bytes(vphone_t8110_board_ram(board));
    const char *args = (const char *)ram + (layout.boot_args_pa - layout.ram_base) + 0x6c;
    CHECK(strcmp(args, VPHONE_T8110_ROOTFS_BOOT_ARGS) == 0, "3G unexpected boot arguments %s", args);
    const vphone_t8110_boot_region_t *tc = NULL, *dt = NULL;
    for (uint32_t i = 0; i < layout.region_count; ++i) {
        const vphone_t8110_boot_region_t *r = &layout.regions[i];
        if (!strcmp(r->name, "TrustCache")) tc = r;
        if (!strcmp(r->name, "DeviceTree")) dt = r;
    }
    CHECK(tc && dt, "3G missing TrustCache or DeviceTree");
    vphone_dt_node_t *tree = vphone_dt_parse(ram + (dt->pa - layout.ram_base), dt->payload_bytes);
    CHECK(tree, "3G bad serialized DeviceTree");
    vphone_dt_node_t *chosen = vphone_dt_find(tree, "chosen");
    vphone_dt_node_t *map = chosen ? vphone_dt_find(chosen, "memory-map") : NULL;
    CHECK(map && !vphone_dt_prop_len(map, "RAMDisk"), "3G unexpected RAMDisk or missing memory-map");
    uint32_t len = 0;
    const uint8_t *range = vphone_dt_prop(map, "TrustCache", &len);
    uint64_t expected[] = {tc->pa, tc->length};
    CHECK(range && len == sizeof(expected) && !memcmp(range, expected, len), "3G TrustCache DT range");
    char path[PATH_MAX], snapshot[160];
    size_t size = 0;
    snprintf(path, sizeof(path), "%s/all_volumes.trustcache.raw", dir);
    uint8_t *bytes = vphone_fw_load_raw_or_im4p(path, &size);
    const uint8_t *staged = ram + (tc->pa - layout.ram_base);
    const uint32_t header[] = {1, 8};
    CHECK(bytes && size == 94128 && layout.trustcache_entries == 3921 &&
          tc->payload_bytes == size + sizeof(header) && !memcmp(staged, header, sizeof(header)) &&
          !memcmp(staged + sizeof(header), bytes, size), "3G combined TrustCache changed during staging");
    free(bytes);
    snprintf(path, sizeof(path), "%s/root_hash.raw", dir);
    bytes = vphone_fw_load_raw_or_im4p(path, &size);
    const uint8_t *blob = vphone_dt_prop(chosen, "system-volume-auth-blob", &len);
    CHECK(bytes && blob && size == 208 && len == size && !memcmp(blob, bytes, size) &&
          vphone_t8110_format_root_snapshot_name(bytes, size, snapshot, sizeof(snapshot)),
          "3G SSV root hash mismatch");
    free(bytes);
    const uint8_t *name = vphone_dt_prop(chosen, "root-snapshot-name", &len);
    CHECK(name && len == strlen(snapshot) + 1 && !memcmp(name, snapshot, len), "3G snapshot name mismatch");
    vphone_dt_free(tree);
}

/* The driver's fixed UART prefix fills during native boot. Keep complete lines
 * for the duration of the test, including late APFS and process messages. */
typedef struct {
    pthread_mutex_t lock;
    char line[2048];
    size_t used;
    bool dump, root, validated, system, preboot, cache, launchd, data, child, io_failure, fatal;
    bool sealed, data_protection, missing_gigalocker;
    unsigned launchd_lines;
} rootfs_log_t;

static void test3g_uart(uint8_t byte, void *ctx) {
    rootfs_log_t *log = ctx;
    pthread_mutex_lock(&log->lock);
    if (byte == '\n') {
        char *line = log->line;
        line[log->used] = 0;
        log->used = 0;
        if (log->dump) fprintf(stderr, "%s\n", line);
        if (strstr(line, "BSD root: disk0s1,")) log->root = true;
        if (strstr(line, "disk1s1 successfully validated on-disk root hash")) log->validated = true;
        if (strstr(line, "disk1s1 mount-complete volume ")) log->system = true;
        if (strstr(line, "mount-complete volume Preboot, requested by: launchd (pid 1)")) log->preboot = true;
        if (strstr(line, "dyld[1]: dyld cache mapped system-wide")) log->cache = true;
        if (strstr(line, "com.apple.xpc.launchd|")) log->launchd_lines++;
        if (strstr(line, "com.apple.xpc.launchd|") && strstr(line, "hello, launchd UUID:")) log->launchd = true;
        if (strstr(line, "mount-complete volume Data,")) log->data = true;
        if (strstr(line, "disk1s1 on / (apfs, sealed,") && strstr(line, "read-only")) log->sealed = true;
        if (log->launchd && strstr(line, "mount-complete volume ") && strstr(line, "requested by: mount_apfs (pid ") &&
            (strstr(line, "parent: mount (pid ") || strstr(line, "parent: launchd (pid 1)"))) log->child = true;
        if (strstr(line, "com.apple.xpc.launchd|") && strstr(line, "(data-protection)")) log->data_protection = true;
        if (strstr(line, "init_data_protection: Gigalocker file") && strstr(line, "doesn't exist"))
            log->missing_gigalocker = true;
        if (strstr(line, "PRPEntryCount") || strstr(line, "disk1: resource shortage") ||
            (strstr(line, "NVMe") && (strstr(line, "timed out") || strstr(line, "I/O timeout")))) log->io_failure = true;
        if (strstr(line, "Library not loaded:") || strstr(line, "initproc exited") ||
            strstr(line, "initproc failed to start")) log->fatal = true;
    } else if (byte && byte != '\r' && log->used + 1 < sizeof(log->line)) {
        log->line[log->used++] = (char)byte;
    }
    pthread_mutex_unlock(&log->lock);
}

static void test3g_native_rootfs(const char *dir, const char *worker, int run, int repeat) {
    char path[PATH_MAX], err[256] = "";
    struct stat before, after;
    int n = snprintf(path, sizeof(path), "%s/Disk.img", dir);
    CHECK(n > 0 && (size_t)n < sizeof(path), "3G disk path too long");
    if (stat(path, &before) != 0) {
        CHECK(errno == ENOENT, "3G stat %s: %s", path, strerror(errno));
        printf("[SKIP] Test 3G missing %s\n", path);
        return;
    }
    CHECK(worker && *worker, "3G requires --worker <path-to-vphone-hv>");
    live_exit_t ex = {.lock = PTHREAD_MUTEX_INITIALIZER, .cv = PTHREAD_COND_INITIALIZER, .code = -1};
    vphone_hv_config_t cfg = {
        .board_kind = VPHONE_HV_BOARD_T8110_D16AP, .fw_dir = dir,
        .t8110_direct_boot = true, .t8110_rootfs = true,
        .t8110_dcp_live_worker = true, .t8110_gfx_live_worker = true, .t8110_worker_exe = worker,
        .cpu_count = VPHONE_T8110_CPU_CORE_COUNT, .memory_bytes = VPHONE_T8110_ROOTFS_DRAM,
        .net_fd = -1, .gdb_port = -1, .headless = true, .on_exit = live_on_exit, .on_exit_ctx = &ex,
    };
    vphone_hv_session_t *s = vphone_hv_session_create(&cfg, err, sizeof(err));
    CHECK(s, "3G create: %s", err);
    vphone_t8110_board_t *board = vphone_hv_session_get_t8110_board(s);
    CHECK(board, "3G missing board");
    test3g_verify_staging(s, board, dir);
    rootfs_log_t log = {.lock = PTHREAD_MUTEX_INITIALIZER, .dump = getenv("T8110_H32_DUMP_UART") != NULL};
    vphone_t8110_uart_set_tx_cb(vphone_t8110_board_uart(board), test3g_uart, &log);
    CHECK(vphone_hv_session_start(s) == 0, "3G start failed");
    uint64_t start = clock_gettime_nsec_np(CLOCK_MONOTONIC), since = 0;
    bool stable = false;
    unsigned initial_lines = 0;
    while (vphone_hv_session_is_running(s)) {
        uint64_t now = clock_gettime_nsec_np(CLOCK_MONOTONIC);
        pthread_mutex_lock(&log.lock);
        bool reached = log.root && log.validated && log.system && log.preboot && log.cache &&
                       log.launchd && log.sealed && log.data && log.child;
        if (reached && !since) {
            since = now;
            initial_lines = log.launchd_lines;
        }
        bool progress = log.launchd_lines > initial_lines;
        pthread_mutex_unlock(&log.lock);
        if (since && progress && now - since >= 10000000000ULL) { stable = true; break; }
        if (now - start >= 300000000000ULL) break;
        usleep(100000);
    }
    vphone_hv_session_stop(s);
    vphone_t8110_ap_guard_stats_t gs = {0};
    vphone_t8110_board_stats_t bs = {0};
    bool have_stats = vphone_hv_session_get_t8110_boot_stats(s, &gs);
    vphone_t8110_board_get_stats(board, &bs);
    unsigned cores = 0;
    for (unsigned i = 0; i < VPHONE_T8110_CPU_CORE_COUNT; ++i) {
        vphone_t8110_ap_cpu_sysregs_t cpu;
        if (vphone_t8110_ap_sysregs_snapshot_cpu(vphone_t8110_board_ap_sysregs(board), i, &cpu) &&
            cpu.genter_count && cpu.gexit_count) cores++;
    }
    vphone_hv_session_destroy(s);
    pthread_mutex_destroy(&log.lock);
    pthread_mutex_destroy(&ex.lock);
    pthread_cond_destroy(&ex.cv);
    CHECK(stat(path, &after) == 0 && before.st_ino == after.st_ino && before.st_size == after.st_size &&
          before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec &&
          before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec, "3G source image changed");
    fprintf(stderr, "[3G %d/%d] cores=%u root=%d validated=%d system=%d preboot_by_launchd=%d cache=%d launchd=%d data=%d "
            "child=%d sealed=%d data_protection=%d missing_gigalocker=%d stable=%d io_failure=%d fatal=%d "
            "ans=(r=%llu w=%llu errors=%llu queue=%llu) el0=(svc=%llu faults=%llu) "
            "unhandled_mmio=%llu sysreg_unhandled=%llu exit=%d reason=%s stop=%s pc=0x%llx panic=\"%s\"\n",
            run, repeat, cores, log.root, log.validated, log.system, log.preboot, log.cache, log.launchd, log.data,
            log.child, log.sealed, log.data_protection, log.missing_gigalocker,
            stable, log.io_failure, log.fatal, bs.ans_nvme_reads, bs.ans_nvme_writes,
            bs.ans_nvme_io_errors, bs.ans_nvme_queue_errors, gs.el0_svc_count, gs.el0_fault_count,
            bs.unhandled_mmio, bs.sysreg_traps_unhandled, ex.code, ex.reason, gs.last_stop_reason,
            gs.last_stop_pc, gs.panic_message);
    CHECK(waitpid(-1, NULL, WNOHANG) == -1 && errno == ECHILD, "3G worker leak");
    CHECK(stable && ex.exited && ex.code == 0 && have_stats && cores == VPHONE_T8110_CPU_CORE_COUNT &&
          bs.ans_rtkit_ready && bs.ans_nvme_reads && !bs.ans_nvme_io_errors && !bs.ans_nvme_queue_errors &&
          !bs.unhandled_mmio && !bs.sysreg_traps_unhandled && !bs.gfx_changed_text_pages &&
          gs.el0_svc_count && strcmp(gs.last_stop_reason, "stopped") == 0 &&
          !gs.panic_message[0] && !log.io_failure && !log.fatal,
          "Test 3G native userspace incomplete (set T8110_H32_DUMP_UART=1 for the full guest log)");
    printf("[PASS] Test 3G native APFS root, launchd PID 1, mount_apfs child and Data stable for 10 s\n");
}

int main(int argc, char **argv) {
    const char *fw_dir = NULL;
    const char *worker_exe = NULL;
    const char *export_h30_png = NULL;
    const char *export_h31_png = NULL;
    char worker_buf[PATH_MAX];
    int repeat = 1;
    bool only_3d = false;
    bool only_3e = false;
    bool only_3f = false;
    bool only_3g = false;

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--repeat") == 0 && i + 1 < argc) {
            repeat = atoi(argv[++i]);
            if (repeat < 1) repeat = 1;
        } else if (strcmp(argv[i], "--worker") == 0 && i + 1 < argc) {
            worker_exe = argv[++i];
        } else if (strcmp(argv[i], "--export-h30-png") == 0 && i + 1 < argc) {
            export_h30_png = argv[++i];
        } else if (strcmp(argv[i], "--export-h31-png") == 0 && i + 1 < argc) {
            export_h31_png = argv[++i];
        } else if (strcmp(argv[i], "--only-3d") == 0) {
            only_3d = true;
        } else if (strcmp(argv[i], "--only-3e") == 0) {
            only_3e = true;
        } else if (strcmp(argv[i], "--only-3f") == 0) {
            only_3f = true;
        } else if (strcmp(argv[i], "--only-3g") == 0) {
            only_3g = true;
        } else if (!fw_dir) {
            fw_dir = argv[i];
        }
    }
    if (!fw_dir || !fw_dir[0]) {
        fw_dir = getenv("T8110_INPUTS");
    }
    if (!worker_exe || !worker_exe[0]) {
        worker_exe = getenv("VPHONE_HV_EXE");
    }
    if ((!worker_exe || !worker_exe[0]) && argc > 0 && argv[0]) {
        const char *slash = strrchr(argv[0], '/');
        if (slash) {
            size_t dlen = (size_t)(slash - argv[0]);
            if (dlen + 16U < sizeof(worker_buf)) {
                snprintf(worker_buf, sizeof(worker_buf), "%.*s/vphone-hv", (int)dlen, argv[0]);
                if (access(worker_buf, X_OK) == 0) worker_exe = worker_buf;
            }
        }
    }
    const char *env_rep = getenv("T8110_BOOT_REPEAT");
    if (env_rep && env_rep[0] && repeat == 1) {
        int r = atoi(env_rep);
        if (r > 1) repeat = r;
    }

    bool filtered = only_3d || only_3e || only_3f || only_3g;
    if (!filtered) {
        test1_ap_shadow();
        test2_ap_guard_decoder_walker_and_vbar_stub();
    }

    CHECK(fw_dir != NULL && fw_dir[0] != '\0',
          "usage: T8110BootTests <path-to-24A437__iPhone14,4> [--worker <vphone-hv>] [--repeat N] (or set T8110_INPUTS)");
    if (!filtered) {
        test3a_live_24a437_arm_init_gate(fw_dir);
    }
    for (int r = 1; r <= repeat; r++) {
        if (!filtered) {
            test3b_live_24a437_xnu_6core_platform(fw_dir, r, repeat);
            test3c_live_24a437_el0_launchd(fw_dir, r, repeat);
        }
        if (!filtered || only_3d) {
            test3d_live_24a437_h29_display_frame(fw_dir, worker_exe, r, repeat);
        }
        if (!filtered || only_3e) {
            test3e_live_24a437_h30_agx_and_display(fw_dir, worker_exe, r, repeat, export_h30_png);
        }
        if (!filtered || only_3f) {
            test3f_live_24a437_h31_agx_3d_and_display(fw_dir, worker_exe, r, repeat, export_h31_png);
        }
        if (!filtered || only_3g) test3g_native_rootfs(fw_dir, worker_exe, r, repeat);
    }

    printf("T8110BootTests: completed %d iteration(s)\n", repeat);
    return 0;
}
