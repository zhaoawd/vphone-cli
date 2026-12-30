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
#include "../vphone_hv_embed.h"
#include "../vphone_hv_t8110_board.h"
#include "../vphone_hv_t8110_boot.h"

#include <errno.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <time.h>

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
    CHECK((out_ttbr0 >> 48) == 1ULL && out_ttbr1 == arena_base, "rebuild 1 ASID/bank mismatch");

    /* Second rebuild flips bank and puts ASID=2 into TTBR1 when TCR.A1 == 1. */
    CHECK(vphone_t8110_ap_shadow_rebuild(&sh, 0x800200000ULL, guest_l1, tcr_a0 | (1ULL << 22), 0ULL, sprr_el1, true,
                                         &ops, &out_ttbr0, &out_ttbr1), "shadow rebuild 2");
    CHECK(sh.rebuilds == 2ULL && (out_ttbr1 >> 48) == 2ULL &&
          (out_ttbr1 & 0xffffffffc000ULL) == arena_base + (VPHONE_T8110_SHADOW_ARENA_SIZE / 2ULL),
          "rebuild 2 ASID/bank alternation mismatch");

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
    CHECK(dsh.rebuilds == 1ULL && dsh.cache_hits == 1ULL && dr1_2 == dr1_1 && (dr0_2 >> 48) == 2ULL,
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

    printf("[PASS] Test 1: C11 4-bit SPRR shadow PT synthesizer (direct cache, bank alternation, ASID) & CHRP v1 NVRAM\n");
}

/* ==================== Test 2: Guard Decoder, 16 KiB PT Walker & VBAR Stub Finder ==================== */

static void test2_ap_guard_decoder_walker_and_vbar_stub(void) {
    vphone_t8110_decoded_insn_t dec;

    vphone_t8110_ap_decode_insn(0x00201420U, &dec);
    CHECK(dec.kind == VPHONE_T8110_INSN_GENTER && dec.imm == 0U, "decode genter #0");
    vphone_t8110_ap_decode_insn(0x00201421U, &dec);
    CHECK(dec.kind == VPHONE_T8110_INSN_GENTER && dec.imm == 1U, "decode genter #1");
    vphone_t8110_ap_decode_insn(0x0020143fU, &dec);
    CHECK(dec.kind == VPHONE_T8110_INSN_GENTER && dec.imm == 31U, "decode genter #31");
    vphone_t8110_ap_decode_insn(0x00201400U, &dec);
    CHECK(dec.kind == VPHONE_T8110_INSN_GEXIT, "decode gexit");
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

    printf("[PASS] Test 2: C11 AP guard decoder, 16 KiB PT walker, EL2 bank & dynamic VBAR_EL1 stub finder\n");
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
    CHECK(layout.region_count == 18U, "expected 18 staged regions, got %u", layout.region_count);
    CHECK(layout.shadow_arena_size == VPHONE_T8110_SHADOW_ARENA_SIZE &&
          layout.uat_carveout_size == VPHONE_T8110_UAT_CARVEOUT_SIZE, "arena/carveout sizes mismatch");
    CHECK(layout.sptm_read_vbar_va != 0ULL, "failed to dynamically locate SPTM mrs VBAR_EL1 stub");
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

static void test3b_live_24a437_xnu_iokit_uart(const char *fw_dir, int run_index, int total_runs) {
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
    cfg.t8110_spawn_workers = false;
    cfg.cpu_count = 1U;
    cfg.memory_bytes = VPHONE_T8110_DEFAULT_DIRECT_DRAM; /* 1 GiB + 16 MiB shadow arena */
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
          "expected 16 MiB shadow arena for 1 GiB direct boot, got 0x%llx",
          (unsigned long long)layout.shadow_arena_size);

    CHECK(vphone_hv_session_start(s) == 0, "vphone_hv_session_start failed");

    struct timespec dl;
    clock_gettime(CLOCK_REALTIME, &dl);
    dl.tv_sec += 30;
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
    CHECK(vphone_hv_session_get_t8110_boot_stats(s, &gs) && gs.valid,
          "get_t8110_boot_stats returned invalid");

    vphone_t8110_board_stats_t bs;
    memset(&bs, 0, sizeof(bs));
    vphone_t8110_board_get_stats(board, &bs);

    char *uart_text = (char *)calloc(1U, VPHONE_T8110_UART_TX_CAPTURE_CAP + 1U);
    CHECK(uart_text != NULL, "calloc uart_text");
    size_t uart_len = vphone_t8110_uart_copy_tx(vphone_t8110_board_uart(board),
                                                (uint8_t *)uart_text,
                                                VPHONE_T8110_UART_TX_CAPTURE_CAP);
    uart_text[uart_len] = '\0';

    CHECK(did_exit && exit_code == 0,
          "Test 3B run %d/%d did not exit cleanly: did_exit=%d code=%d reason='%s' pc=0x%llx genter=%llu txm_svc=%llu uart_len=%zu panic='%s'",
          run_index, total_runs, did_exit, exit_code, exit_reason,
          (unsigned long long)gs.last_stop_pc, (unsigned long long)gs.genter_count,
          (unsigned long long)gs.txm_svc_count, uart_len, gs.panic_message);

    CHECK(!gs.guarded, "expected normal EL1 (guarded=false) at IOKit stop");
    CHECK(gs.txm_svc_count == 72ULL, "expected txm_svc_count=72, got %llu", (unsigned long long)gs.txm_svc_count);
    CHECK(gs.genter_count >= 6000ULL && gs.genter_count == gs.gexit_count,
          "expected balanced genter/gexit >= 6000, got %llu/%llu",
          (unsigned long long)gs.genter_count, (unsigned long long)gs.gexit_count);
    CHECK(gs.amxidr_reads == 1ULL && gs.ctrr_reads == 2ULL && gs.pmu_writes == 21ULL && gs.cntp_writes == 1ULL,
          "unexpected XNU sysreg telemetry: amxidr=%llu ctrr=%llu pmu=%llu cntp=%llu",
          (unsigned long long)gs.amxidr_reads, (unsigned long long)gs.ctrr_reads,
          (unsigned long long)gs.pmu_writes, (unsigned long long)gs.cntp_writes);
    CHECK(gs.ap_vmsa_ctl == 0x8000000000000011ULL && gs.last_vector_base == 0xfffffff02acdc000ULL,
          "unexpected VMSA/VBAR: ap_vmsa_ctl=0x%llx vbar=0x%llx",
          (unsigned long long)gs.ap_vmsa_ctl, (unsigned long long)gs.last_vector_base);
    CHECK(gs.shadow_cache_hits > 0ULL && gs.guest_sync_vectors_forwarded > 0ULL && gs.ipi_status_reads > 0ULL,
          "expected live shadow cache hits (%llu), sync vectors (%llu), and Fast-IPI reads (%llu)",
          (unsigned long long)gs.shadow_cache_hits,
          (unsigned long long)gs.guest_sync_vectors_forwarded,
          (unsigned long long)gs.ipi_status_reads);

    CHECK(strstr(uart_text, "iBoot version:") != NULL, "missing 'iBoot version:' in Samsung UART0 output");
    CHECK(strstr(uart_text, "Darwin Image4 Extension Version 7.0.0") != NULL,
          "missing AppleImage4 7.0.0 banner in Samsung UART0 output (len=%zu)", uart_len);
    CHECK(strstr(uart_text, "AMFI: queried model name from device tree: iPhone14,4") != NULL,
          "missing AMFI iPhone14,4 banner in Samsung UART0 output (len=%zu)", uart_len);

    if (strcmp(exit_reason, "memoryRead") == 0) {
        CHECK(gs.last_stop_ipa == 0x23c100000ULL,
              "unexpected IOKit memoryRead IPA=0x%llx (expected GPIO 0x23c100000)",
              (unsigned long long)gs.last_stop_ipa);
    } else {
        CHECK(strcmp(exit_reason, "guestVector") == 0 && gs.last_stop_pc == 0xfffffff02ad2042cULL &&
              (strstr(gs.panic_message, "aic-iack-offset") != NULL ||
               strstr(gs.panic_message, "does not match absolute time") != NULL),
              "unexpected IOKit stop: reason='%s' pc=0x%llx panic='%s'",
              exit_reason, (unsigned long long)gs.last_stop_pc, gs.panic_message);
    }

    free(uart_text);
    vphone_hv_session_destroy(s);
    CHECK(waitpid(-1, NULL, WNOHANG) < 0 && errno == ECHILD,
          "leaked child process after Test 3B destroy");

    printf("[PASS] Test 3B (run %d/%d): Live unmodified 24A437 D16AP XNU+IOKit+UART0 boot in vphone-hv — "
           "stop=%s genter=%llu txm_svc=%llu sync_fwd=%llu ipi=%llu shadow=(rebuilds=%llu hits=%llu) "
           "uart_bytes=%zu panic=\"%s\"\n",
           run_index, total_runs, exit_reason,
           (unsigned long long)gs.genter_count, (unsigned long long)gs.txm_svc_count,
           (unsigned long long)gs.guest_sync_vectors_forwarded, (unsigned long long)gs.ipi_status_reads,
           (unsigned long long)gs.shadow_rebuilds, (unsigned long long)gs.shadow_cache_hits,
           uart_len, gs.panic_message);
}

int main(int argc, char **argv) {
    const char *fw_dir = NULL;
    int repeat = 1;

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--repeat") == 0 && i + 1 < argc) {
            repeat = atoi(argv[++i]);
            if (repeat < 1) repeat = 1;
        } else if (!fw_dir) {
            fw_dir = argv[i];
        }
    }
    if (!fw_dir || !fw_dir[0]) {
        fw_dir = getenv("T8110_INPUTS");
    }
    const char *env_rep = getenv("T8110_BOOT_REPEAT");
    if (env_rep && env_rep[0] && repeat == 1) {
        int r = atoi(env_rep);
        if (r > 1) repeat = r;
    }

    test1_ap_shadow();
    test2_ap_guard_decoder_walker_and_vbar_stub();

    CHECK(fw_dir != NULL && fw_dir[0] != '\0',
          "usage: T8110BootTests <path-to-24A437__iPhone14,4> [--repeat N] (or set T8110_INPUTS)");
    test3a_live_24a437_arm_init_gate(fw_dir);
    for (int r = 1; r <= repeat; r++) {
        test3b_live_24a437_xnu_iokit_uart(fw_dir, r, repeat);
    }

    printf("T8110BootTests: ALL TESTS PASSED (arm_init gate + %d live 24A437 XNU+IOKit+UART0 run%s)\n",
           repeat, repeat == 1 ? "" : "s");
    return 0;
}
