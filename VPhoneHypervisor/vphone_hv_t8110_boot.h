#ifndef VPHONE_HV_T8110_BOOT_H
#define VPHONE_HV_T8110_BOOT_H

#include "vphone_hv_t8110_board.h"

#include <Hypervisor/Hypervisor.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* ============================================================================
 * T8110 (iPhone14,4 / D16AP) Direct-Boot Loader & Unmodified Firmware Guard
 *
 * Stages unmodified 24A437 D16AP SPTM, TXM, BootKC, StaticTrustCache, and
 * DeviceTree.d16ap into shared Mach DRAM and executes SPTM -> TXM -> XNU
 * arm_init on standard EL1/EL0 Hypervisor.framework vCPUs via:
 *   1. Pure-C11 4-bit Apple Silicon SPRR shadow stage-1 PT synthesizer
 *      (double-buffered 4 MiB arena with nG=1 ASID isolation),
 *   2. Hardware-breakpoint vector observer (DBGBVR0/1/2 on VBAR_EL1 +0/+0x200/
 *      +0x400; DBGBVR3 for GL1->GL0 ERET, XNU msr VBAR_EL1, pre-exec genter,
 *      and dynamic SPTM banked VBAR_EL1 reader interception),
 *   3. EL2 UNDEF emulation (TPIDR_EL2 / HCR_EL2) and GXF genter/gexit banking.
 * ============================================================================ */

#define VPHONE_T8110_D16_VA_BASE           0xfffffff000000000ULL
#define VPHONE_T8110_DEFAULT_DIRECT_DRAM   (1024ULL << 20)
#define VPHONE_T8110_SHADOW_PAGE_SIZE      0x4000ULL
#define VPHONE_T8110_SHADOW_ARENA_PAGES    256U
#define VPHONE_T8110_SHADOW_ARENA_PAGES_LARGE 4096U
#define VPHONE_T8110_SHADOW_ARENA_SIZE     ((uint64_t)VPHONE_T8110_SHADOW_ARENA_PAGES * VPHONE_T8110_SHADOW_PAGE_SIZE) /* 4 MiB */
#define VPHONE_T8110_SHADOW_ARENA_SIZE_LARGE ((uint64_t)VPHONE_T8110_SHADOW_ARENA_PAGES_LARGE * VPHONE_T8110_SHADOW_PAGE_SIZE) /* 64 MiB (8 MiB/vCPU) */
/* Three independent incremental banks per CPU. A 16 KiB L3 table covers
 * 32 MiB. Reserve space for the shared region alongside the kernel maps. */
#define VPHONE_T8110_ROOTFS_SHADOW_BYTES (VPHONE_T8110_AP_SYSREGS_MAX_CPUS * 3ULL * 512ULL * VPHONE_T8110_SHADOW_PAGE_SIZE)
#define VPHONE_T8110_ROOTFS_DRAM (VPHONE_T8110_DEFAULT_DIRECT_DRAM + VPHONE_T8110_ROOTFS_SHADOW_BYTES - VPHONE_T8110_SHADOW_ARENA_SIZE_LARGE)
#define VPHONE_T8110_UAT_CARVEOUT_SIZE     (4ULL << 20) /* 4 MiB (UAT + preloaded armfw_g14p region) */
#define VPHONE_T8110_DEFAULT_BOOT_ARGS     "serial=3 debug=0x8 -v"
/* XNU opens the GPT partition. APFS publishes its tagged root snapshot on disk1s1. */
#define VPHONE_T8110_ROOTFS_BOOT_ARGS      "rd=disk0s1 serial=3 debug=0x8 -v keepsyms=1"
#define VPHONE_T8110_BOOT_MAX_REGIONS      24U
#define VPHONE_T8110_SPTM_PANIC_BUF_OFFSET 0xfe084ULL

typedef struct vphone_t8110_boot_region {
    char     name[32];
    uint64_t pa;
    uint64_t length;
    uint64_t payload_bytes;
} vphone_t8110_boot_region_t;

typedef struct vphone_t8110_boot_layout {
    uint64_t ram_base;
    uint64_t ram_total_bytes;
    uint64_t dram_guest_bytes;     /* ram_total_bytes - shadow_arena_size - uat_carveout_size */
    uint64_t va_base;              /* 0xfffffff0_0000_0000 */
    uint64_t entry_pa;             /* SPTM entry PA */
    uint64_t boot_args_pa;         /* ARM64 boot_args rev 2 / ver 2 PA */
    uint64_t top_of_kernel_pa;
    uint64_t monitor_base_pa;      /* SPTM-ro PA */
    uint64_t monitor_code_end_pa;  /* End of SPTM executable entry segment */
    uint64_t monitor_va;           /* va_base + (monitor_base_pa - ram_base) */
    uint64_t dt_pa;
    uint64_t dt_slot_size;
    uint64_t dt_bytes;
    uint64_t shadow_arena_base;    /* Guest RO Stage-2 4 MiB arena */
    uint64_t shadow_arena_size;
    uint64_t uat_carveout_base;    /* 1 MiB UAT carveout outside guest dram-size */
    uint64_t uat_carveout_size;
    uint64_t sptm_read_vbar_va;    /* Dynamic SPTM `mrs x0, VBAR_EL1` stub VA (0 if not uniquely found) */
    uint64_t sptm_write_vbar_va;   /* Dynamic SPTM `msr VBAR_EL1, x0` stub VA (0 if not uniquely found) */
    uint64_t sptm_tlbi_va;         /* Dynamic SPTM `tlbi vmalle1; dsb sy; isb; ret` VA (0 if not uniquely found) */
    uint64_t sptm_secondary_entry_pa; /* Dynamic SPTM cold secondary CPU reset entry PA (0 if not found) */
    uint64_t ramdisk_pa;              /* Staged RAMDisk PA (0 if no RAMDisk staged) */
    uint64_t ramdisk_size;            /* Staged RAMDisk payload byte size */
    uint64_t ctrr_a_lower_pa;         /* Immutable BootKC-rx..BootKC-rs CTRR-A lower PA */
    uint64_t ctrr_a_upper_pa;         /* Immutable BootKC-rx..BootKC-rs CTRR-A upper PA (page-aligned, +0xfff = end) */
    uint32_t trustcache_entries;      /* Entry count in staged StaticTrustCache */
    bool     root_hash_present;       /* True if /chosen/system-volume-auth-blob & root-snapshot-name populated */
    uint32_t dart_count;
    uint32_t region_count;
    vphone_t8110_boot_region_t regions[VPHONE_T8110_BOOT_MAX_REGIONS];
} vphone_t8110_boot_layout_t;

typedef struct vphone_t8110_trustcache_entry {
    uint8_t cdhash[20];
    uint8_t hash_type;           /* 2 = CS_HASHTYPE_SHA256 */
    uint8_t flags;               /* 0x00 standard, 0xC0 REM both phases */
    uint8_t constraint_category; /* 0 = unconstrained */
    uint8_t reserved;            /* 0 */
} vphone_t8110_trustcache_entry_t;

typedef struct vphone_t8110_boot_options {
    const char *command_line;                       /* Optional ARM64 boot_args command line */
    const char *ramdisk_path;                       /* Optional raw/IM4P/IMG4 RAMDisk file */
    const uint8_t *ramdisk_bytes;                   /* Optional in-memory RAMDisk payload (overrides path) */
    size_t ramdisk_len;
    const char *extra_trustcache_path;              /* Additional cache, or the complete cache in rootfs mode */
    const vphone_t8110_trustcache_entry_t *extra_tc_entries;
    size_t extra_tc_entry_count;
    const char *root_hash_path;                     /* Optional SSV isys root_hash file */
    bool rootfs;                                    /* Require disk boot inputs, without synthetic entries */
} vphone_t8110_boot_options_t;

/* Stage unmodified 24A437 D16AP firmware from fw_dir into ram (with optional RAMDisk,
 * in-memory TrustCache v2 merge, and SSV root_hash DeviceTree forwarding). */
bool vphone_t8110_boot_stage_firmware_ex(
    vphone_t8110_ram_t *ram,
    const char *fw_dir,
    const vphone_t8110_boot_options_t *opts_or_null,
    vphone_t8110_boot_layout_t *out_layout,
    char *err_buf,
    size_t err_cap);

/* Stage unmodified 24A437 D16AP firmware from fw_dir into ram (default options). */
bool vphone_t8110_boot_stage_firmware(
    vphone_t8110_ram_t *ram,
    const char *fw_dir,
    const char *command_line_or_null,
    vphone_t8110_boot_layout_t *out_layout,
    char *err_buf,
    size_t err_cap);

/* Merge a base TrustCache v1/v2 payload with an optional second payload and/or explicit v2
 * entries into a sorted, deduplicated TrustCache v2 payload (caller frees *out_buf). */
bool vphone_t8110_merge_trustcache_v2(
    const uint8_t *base_tc,
    size_t base_len,
    const uint8_t *extra_tc,
    size_t extra_len,
    const vphone_t8110_trustcache_entry_t *extra_entries,
    size_t extra_entry_count,
    uint8_t **out_buf,
    size_t *out_len,
    uint32_t *out_entry_count);

/* Format `/chosen/root-snapshot-name` ("com.apple.os.update-<HEX>") from an `isys` root_hash payload. */
bool vphone_t8110_format_root_snapshot_name(
    const uint8_t *rh_buf,
    size_t rh_len,
    char *out_name,
    size_t out_cap);

/* Build a minimal valid CHRP v1 NVRAM bank (0x5A "nvram" + generation 1 + Adler-32 + 0x71 "common")
 * matching XNU's IONVRAMCHRPHandler::unserializeImage. */
bool vphone_t8110_build_empty_chrp_bank(uint8_t *out_buf, size_t size);

/* Dynamically locate SPTM's unique banked VBAR_EL1 reader (`bti c; mrs x0, VBAR_EL1; ret`).
 * Returns the VA of the `mrs x0, VBAR_EL1` instruction, or 0 if 0 or >1 matches exist. */
uint64_t vphone_t8110_find_sptm_read_vbar_va(
    const uint8_t *ram,
    uint64_t ram_base,
    uint64_t ram_size,
    uint64_t monitor_base_pa,
    uint64_t monitor_va,
    uint64_t monitor_code_end_pa);

/* Dynamically locate SPTM's unique banked VBAR_EL1 writer (`bti c; msr VBAR_EL1, x0; ret`).
 * Returns the VA of the `msr VBAR_EL1, x0` instruction, or 0 if 0 or >1 matches exist. */
uint64_t vphone_t8110_find_sptm_write_vbar_va(
    const uint8_t *ram,
    uint64_t ram_base,
    uint64_t ram_size,
    uint64_t monitor_base_pa,
    uint64_t monitor_va,
    uint64_t monitor_code_end_pa);

/* Dynamically locate SPTM's unique `tlbi vmalle1; dsb sy; isb; ret` sequence inside SPTM-rx.
 * Used in GL1 before 8-bit ASID ring wraparound to flush stale hardware TLB & walk-cache entries
 * with zero binary patches. Returns the VA of `tlbi vmalle1`, or 0 if 0 or >1 matches exist. */
uint64_t vphone_t8110_find_sptm_tlbi_va(
    const uint8_t *ram,
    uint64_t ram_base,
    uint64_t ram_size,
    uint64_t monitor_base_pa,
    uint64_t monitor_va,
    uint64_t monitor_code_end_pa);

/* Dynamically locate SPTM's unique cold secondary-CPU entry (`mov x27, xzr; msr OSLAR_EL1, xzr;
 * msr DAIFSet, #0xf; mrs x15, MPIDR_EL1`). Returns the PA or 0 if 0 or >1 matches exist. */
uint64_t vphone_t8110_find_sptm_secondary_entry_pa(
    const uint8_t *ram,
    uint64_t ram_base,
    uint64_t ram_size,
    uint64_t monitor_base_pa,
    uint64_t monitor_code_end_pa);

/* ==================== 4-Bit SPRR Shadow Stage-1 PT Synthesizer ==================== */

typedef struct vphone_t8110_pt_ops {
    bool (*read_u64)(uint64_t pa, uint64_t *out_val, void *ctx);
    void (*write_zero_page)(uint64_t pa, void *ctx);
    void (*write_u64)(uint64_t pa, uint64_t val, void *ctx);
    void *ctx;
} vphone_t8110_pt_ops_t;

typedef struct vphone_t8110_shadow_bank_key {
    uint64_t guest_ttbr0;
    uint64_t guest_ttbr1;
    uint64_t tcr;
    uint64_t sprr0;
    uint64_t sprr1;
    bool     guarded;
    uint64_t root_pa0;
    uint64_t root_pa;
    uint64_t pages_used;
    uint64_t leaf_count;
    uint64_t ttbr0_leaf_count;
    bool     valid;
} vphone_t8110_shadow_bank_key_t;

struct vphone_t8110_shadow_inc;

typedef struct vphone_t8110_ap_shadow {
    uint64_t arena_base;
    uint64_t arena_size;
    uint64_t guest_ttbr0;
    uint64_t guest_ttbr1;
    uint64_t next_asid_gl1;
    uint64_t next_asid_el1_ro;
    uint64_t next_asid_el1_rw;
    bool     tlbi_needed;      /* Any ASID pool approaching wrap -> flush hardware TLB in GL1 */
    uint32_t bank_index;
    bool     active;
    uint64_t rebuilds;
    uint64_t cache_hits;
    uint64_t last_pages_used;
    uint64_t last_leaf_count;
    uint64_t last_ttbr0_leaf_count;
    uint64_t max_ttbr0_leaf_count;
    vphone_t8110_shadow_bank_key_t bank_cache[2];
    struct vphone_t8110_shadow_inc *inc;
} vphone_t8110_ap_shadow_t;

bool     vphone_t8110_ap_shadow_init(vphone_t8110_ap_shadow_t *sh, uint64_t arena_base, uint64_t arena_size);
void     vphone_t8110_ap_shadow_enable_incremental(vphone_t8110_ap_shadow_t *sh);
void     vphone_t8110_ap_shadow_destroy(vphone_t8110_ap_shadow_t *sh);
void     vphone_t8110_ap_shadow_invalidate_cache(vphone_t8110_ap_shadow_t *sh);
void     vphone_t8110_ap_shadow_reset_asids_after_tlbi(vphone_t8110_ap_shadow_t *sh, uint64_t active_gl1_asid);
uint32_t vphone_t8110_ap_shadow_sprr_index(uint64_t pte);
bool     vphone_t8110_ap_shadow_decode_sprr_perm(uint32_t n0, uint32_t n1, bool guarded, uint64_t *out_perm);
uint64_t vphone_t8110_ap_shadow_translate_leaf(uint64_t pte, uint64_t sprr0, uint64_t sprr1, bool guarded);
void     vphone_t8110_ap_shadow_record_guest_roots(vphone_t8110_ap_shadow_t *sh, uint64_t ttbr0, uint64_t ttbr1);
bool     vphone_t8110_ap_shadow_deactivate(vphone_t8110_ap_shadow_t *sh, uint64_t *out_ttbr0, uint64_t *out_ttbr1);
bool     vphone_t8110_ap_shadow_rebuild(
    vphone_t8110_ap_shadow_t *sh,
    uint64_t guest_ttbr0,
    uint64_t guest_ttbr1,
    uint64_t tcr,
    uint64_t sprr0,
    uint64_t sprr1,
    bool guarded,
    const vphone_t8110_pt_ops_t *ops,
    uint64_t *out_ttbr0,
    uint64_t *out_ttbr1);
bool     vphone_t8110_ap_shadow_rebuild_direct(
    vphone_t8110_ap_shadow_t *sh,
    uint64_t guest_ttbr0,
    uint64_t guest_ttbr1,
    uint64_t tcr,
    uint64_t sprr0,
    uint64_t sprr1,
    bool guarded,
    bool use_cache,
    uint8_t *ram,
    uint64_t ram_base,
    uint64_t ram_size,
    uint64_t *out_ttbr0,
    uint64_t *out_ttbr1);

/* ==================== ARM64 Instruction Decoder & 16 KiB PT Walker ==================== */

typedef enum {
    VPHONE_T8110_INSN_OTHER = 0,
    VPHONE_T8110_INSN_GENTER,
    VPHONE_T8110_INSN_GEXIT,
    VPHONE_T8110_INSN_SYSREG,
    VPHONE_T8110_INSN_APPLE_BARRIER,
} vphone_t8110_insn_kind_t;

typedef struct vphone_t8110_decoded_insn {
    vphone_t8110_insn_kind_t   kind;
    uint32_t                   word;
    uint32_t                   imm;
    vphone_t8110_sysreg_trap_t sysreg;
} vphone_t8110_decoded_insn_t;

void vphone_t8110_ap_decode_insn(uint32_t word, vphone_t8110_decoded_insn_t *out);
bool vphone_t8110_ap_el0_sprr_write_allowed(const vphone_t8110_ap_cpu_sysregs_t *cpu, uint64_t value);

bool vphone_t8110_ap_lookup_leaf(
    uint64_t va,
    uint64_t tcr,
    uint64_t ttbr0,
    uint64_t ttbr1,
    bool (*read_u64)(uint64_t pa, uint64_t *out_val, void *ctx),
    void *ctx,
    uint64_t *out_pa,
    uint64_t *out_pte);

/* ==================== Per-vCPU GXF/EL2 Hardware-Breakpoint Guard ==================== */

typedef struct vphone_t8110_el1_bank {
    uint64_t sp;
    uint64_t vbar;
    uint64_t elr;
    uint64_t spsr;
    uint64_t esr;
    uint64_t far;
} vphone_t8110_el1_bank_t;

typedef struct vphone_t8110_ap_guard_stats {
    bool     valid;
    bool     guarded;
    uint64_t genter_count;
    uint64_t gexit_count;
    uint64_t txm_svc_count;
    uint64_t el0_svc_count;
    uint64_t el0_fault_count;
    uint64_t el2_ops;
    uint64_t shadow_rebuilds;
    uint64_t shadow_cache_hits;
    uint64_t shadow_pages_used;
    uint64_t shadow_leaf_count;
    uint64_t shadow_ttbr0_leaf_count;
    uint64_t tlbi_flushes;
    uint64_t banked_vbar_reads;
    uint64_t guest_sync_vectors_forwarded;
    uint64_t amxidr_reads;
    uint64_t pmu_writes;
    uint64_t cntp_writes;
    uint64_t ctrr_reads;
    uint64_t ipi_status_reads;
    uint64_t ap_vmsa_ctl;
    uint64_t sprr_config;
    uint64_t last_stop_pc;
    uint64_t last_stop_ipa;
    uint64_t last_stop_esr;
    uint64_t last_stop_pte;
    uint32_t last_stop_insn;
    bool     last_stop_insn_valid;
    bool     last_stop_pte_valid;
    uint64_t last_vector_base;
    char     last_stop_reason[64];
    char     last_stop_sysreg[32];
    char     panic_message[256];
} vphone_t8110_ap_guard_stats_t;

typedef enum {
    VPHONE_T8110_GUARD_RESUMED = 0,
    VPHONE_T8110_GUARD_STOP    = 1,
} vphone_t8110_guard_action_t;

typedef struct vphone_t8110_ap_guard {
    uint32_t                      cpu_id;
    hv_vcpu_t                     vcpu;
    bool                          vcpu_valid;
    uint8_t                      *ram;
    uint64_t                      ram_base;
    uint64_t                      ram_size;
    uint64_t                      monitor_base_pa;
    uint64_t                      monitor_code_end_pa;
    uint64_t                      monitor_va;
    uint64_t                      sptm_read_vbar_va;
    uint64_t                      sptm_write_vbar_va;
    uint64_t                      sptm_tlbi_va;
    bool                          keep_shadow_on_exit;
    bool                          shadow_enabled;
    vphone_t8110_ap_shadow_t      shadow;
    vphone_t8110_ap_sysregs_t    *ap_sysregs;

    bool                          armed;
    bool                          lower_vector_armed;
    uint64_t                      watched_vbar;
    uint64_t                      watched_eret;
    uint64_t                      watched_vbar_write;
    uint64_t                      watched_genter;
    uint64_t                      watched_vbar_read;
    uint64_t                      watched_vbar_write_gl1;
    uint64_t                      watched_tlbi;
    bool                          pending_tlbi_gexit;

    uint64_t                      saved_bvr[4];
    uint64_t                      saved_bcr[4];
    uint64_t                      saved_mdscr;

    uint64_t                      last_shadow_refresh_far;
    bool                          last_shadow_refresh_guarded;
    bool                          last_shadow_refresh_valid;
    bool                          trace_el0;

    vphone_t8110_el1_bank_t       saved_el1;
    uint64_t                      saved_gl1_sp;
    uint64_t                      saved_el1_pac[4];
    uint64_t                      saved_gl1_pac[4];
    bool                          el1_pac_keys_saved;
    bool                          gl1_pac_keys_saved;

    uint64_t                      txm_svc_count;
    uint64_t                      el0_svc_count;
    uint64_t                      el0_fault_count;
    uint64_t                      tlbi_flushes;
    uint64_t                      banked_vbar_reads;
    uint64_t                      guest_sync_vectors_forwarded;
    uint64_t                      last_forwarded_fault_pc;
    uint64_t                      last_forwarded_fault_esr;
    uint64_t                      last_forwarded_fault_far;
    vphone_t8110_ap_guard_stats_t stop_stats;
} vphone_t8110_ap_guard_t;

bool vphone_t8110_ap_guard_init(
    vphone_t8110_ap_guard_t *g,
    uint32_t cpu_id,
    hv_vcpu_t vcpu,
    vphone_t8110_board_t *board,
    const vphone_t8110_boot_layout_t *layout,
    bool keep_shadow_on_exit);

void vphone_t8110_ap_guard_close(vphone_t8110_ap_guard_t *g);
bool vphone_t8110_ap_guard_maybe_arm(vphone_t8110_ap_guard_t *g);
bool vphone_t8110_ap_guard_after_sysreg(vphone_t8110_ap_guard_t *g,
                                        const vphone_t8110_sysreg_trap_t *trap,
                                        uint64_t val);
vphone_t8110_guard_action_t vphone_t8110_ap_guard_handle_brk(vphone_t8110_ap_guard_t *g, uint64_t pc);
void vphone_t8110_ap_guard_record_stop(vphone_t8110_ap_guard_t *g,
                                       const char *reason,
                                       uint64_t pc,
                                       uint64_t ipa,
                                       const char *sysreg_or_null);
void vphone_t8110_ap_guard_snapshot_stats(const vphone_t8110_ap_guard_t *g,
                                          vphone_t8110_ap_guard_stats_t *out);
void vphone_t8110_read_panic_message(const uint8_t *ram,
                                     uint64_t ram_base,
                                     uint64_t ram_size,
                                     uint64_t monitor_base_pa,
                                     char *out_buf,
                                     size_t out_cap);

#ifdef __cplusplus
}
#endif

#endif /* VPHONE_HV_T8110_BOOT_H */
