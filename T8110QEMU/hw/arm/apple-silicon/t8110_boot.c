/*
 * Apple T8110 (D16AP / iPhone14,4 — iOS 27.0 24A437) Direct SPTM + TXM + XNU Boot Loader
 *
 * Implements the exact CTRR-A contiguous physical region layout enforced by
 * sptm.t8110.release validate_region_order (0xfffffff0270b269c):
 *   TXM-ro -> TXM-rx -> TXM-bx -> TrustCache -> BootKC-rx -> BootKC-bx ->
 *   BootKC-ro -> BootKC-rs -> DeviceTree -> SPTM-ro -> SPTM-rx -> SPTM-rw
 * followed by SPTM-le -> TXM-rw -> TXM-le -> BootKC-rw -> BootKC-le ->
 * [RAMDisk] -> [SEPFW] -> BootArgs -> elog -> topOfKernelData.
 *
 * Prepares /chosen, /chosen/memory-map, /chosen/asmb, /chosen/iBoot, chrp,nvram,
 * /arm-io/aic (aic-iack-offset = 0xC000), and arms OpenAVB's 0x0017_0000
 * sptm_handoff entry in Guest EL2h.
 */

#include "qemu/osdep.h"
#include "qapi/error.h"
#include "qemu/error-report.h"
#include "hw/arm/apple-silicon/boot.h"
#include "hw/arm/apple-silicon/dt.h"
#include "hw/arm/apple-silicon/t8110.h"
#include "hw/arm/apple-silicon/t8110_boot.h"

#include <lzfse.h>

#define T8110_PAGE_SIZE        0x4000ULL
#define T8110_BLOCK_32M        0x02000000ULL
#define T8110_BOOT_LINE_LEN    1024

typedef struct __attribute__((packed)) {
    uint16_t revision;                    /* +0x000 = 2 */
    uint16_t version;                     /* +0x002 = 2 */
    uint32_t _pad0;                       /* +0x004 = 0 */
    uint64_t virtBase;                    /* +0x008 */
    uint64_t physBase;                    /* +0x010 */
    uint64_t memSize;                     /* +0x018 */
    uint64_t topOfKernelData;             /* +0x020 */
    uint64_t v_baseAddr;                  /* +0x028 */
    uint64_t v_display;                   /* +0x030 */
    uint64_t v_rowBytes;                  /* +0x038 */
    uint64_t v_width;                     /* +0x040 */
    uint64_t v_height;                    /* +0x048 */
    uint64_t v_depth;                     /* +0x050 */
    int32_t  machineType;                 /* +0x058 */
    uint32_t _pad1;                       /* +0x05c */
    uint64_t deviceTreeP;                 /* +0x060 (VIRTUAL!) */
    uint32_t deviceTreeLength;            /* +0x068 */
    char     CommandLine[T8110_BOOT_LINE_LEN]; /* +0x06c..+0x46b */
    uint32_t _pad2;                       /* +0x46c */
    uint64_t bootFlags;                   /* +0x470 */
    uint64_t memSizeActual;               /* +0x478 */
    uint64_t elog_pa;                     /* +0x480 */
} T8110KernelBootArgs;

_Static_assert(sizeof(T8110KernelBootArgs) == 0x488, "iOS 27 boot_args must be 0x488 bytes");

typedef struct {
    uint64_t pa;
    uint64_t size;
} DTMemMapEntry;

static void dt_set_memmap(AppleDTNode *mm, const char *name, uint64_t pa, uint64_t size)
{
    DTMemMapEntry e = { .pa = pa, .size = size };
    apple_dt_set_prop(mm, name, sizeof(e), &e);
}

/* Minimal DER ASN.1 IM4P payload extractor + LZFSE (bvx2) decoder */
static bool der_next_tlv(const uint8_t *buf, size_t len, size_t *pos,
                         uint8_t *out_tag, const uint8_t **out_val, size_t *out_vlen)
{
    if (*pos + 2 > len) {
        return false;
    }
    uint8_t tag = buf[(*pos)++];
    uint8_t l0 = buf[(*pos)++];
    size_t vlen = 0;
    if ((l0 & 0x80U) == 0) {
        vlen = l0;
    } else {
        size_t nb = l0 & 0x7fU;
        if (nb == 0 || nb > 4 || *pos + nb > len) {
            return false;
        }
        for (size_t i = 0; i < nb; i++) {
            vlen = (vlen << 8) | buf[(*pos)++];
        }
    }
    if (*pos + vlen > len) {
        return false;
    }
    *out_tag = tag;
    *out_val = buf + *pos;
    *out_vlen = vlen;
    *pos += vlen;
    return true;
}

static uint8_t *load_im4p_or_raw(const char *path, size_t *out_size)
{
    gchar *file_buf = NULL;
    gsize file_len = 0;
    GError *err = NULL;
    if (!g_file_get_contents(path, &file_buf, &file_len, &err)) {
        error_report("t8110_boot: failed to read '%s': %s",
                     path, err ? err->message : "unknown");
        exit(1);
    }

    const uint8_t *payload = (const uint8_t *)file_buf;
    size_t payload_len = file_len;

    /* Check if DER SEQUENCE { IA5String "IM4P", type, desc, OCTET STRING data, ... } */
    if (file_len > 16 && (uint8_t)file_buf[0] == 0x30U) {
        size_t pos = 0, seq_len = 0;
        uint8_t tag = 0;
        const uint8_t *seq = NULL;
        if (der_next_tlv((const uint8_t *)file_buf, file_len, &pos, &tag, &seq, &seq_len)) {
            size_t spos = 0, vlen = 0;
            const uint8_t *val = NULL;
            if (der_next_tlv(seq, seq_len, &spos, &tag, &val, &vlen) &&
                tag == 0x16U && vlen == 4 && memcmp(val, "IM4P", 4) == 0) {
                /* Skip fourcc & description */
                if (der_next_tlv(seq, seq_len, &spos, &tag, &val, &vlen) &&
                    der_next_tlv(seq, seq_len, &spos, &tag, &val, &vlen) &&
                    der_next_tlv(seq, seq_len, &spos, &tag, &val, &vlen) &&
                    tag == 0x04U) {
                    payload = val;
                    payload_len = vlen;
                }
            }
        }
    }

    /* Decompress if LZFSE ('bvx2' or 'bvxn') */
    if (payload_len >= 4 && (memcmp(payload, "bvx2", 4) == 0 || memcmp(payload, "bvxn", 4) == 0)) {
        size_t cap = payload_len * 4;
        if (cap < 64 * 1024 * 1024) {
            cap = 80 * 1024 * 1024;
        }
        uint8_t *dec = g_malloc(cap);
        size_t dec_len = lzfse_decode_buffer(dec, cap, payload, payload_len, NULL);
        while (dec_len == cap) {
            cap *= 2;
            dec = g_realloc(dec, cap);
            dec_len = lzfse_decode_buffer(dec, cap, payload, payload_len, NULL);
        }
        if (dec_len == 0) {
            error_report("t8110_boot: LZFSE decompression failed for '%s'", path);
            exit(1);
        }
        g_free(file_buf);
        *out_size = dec_len;
        return dec;
    }

    uint8_t *copy = g_malloc(payload_len);
    memcpy(copy, payload, payload_len);
    g_free(file_buf);
    *out_size = payload_len;
    return copy;
}

static char *resolve_fw_file(const char *fw_dir, const char * const *candidates)
{
    for (int i = 0; candidates[i] != NULL; i++) {
        char *p = g_build_filename(fw_dir, candidates[i], NULL);
        if (g_file_test(p, G_FILE_TEST_IS_REGULAR)) {
            return p;
        }
        g_free(p);
    }
    return NULL;
}

typedef struct {
    uint64_t vmaddr;
    uint64_t vmsize;
    uint64_t fileoff;
    uint64_t filesize;
} SegSpan;

typedef struct {
    uint64_t base_va;
    uint64_t entry_va;
    SegSpan  ro;
    SegSpan  rs; /* __DATA_SPTM in BootKC */
    SegSpan  rx;
    SegSpan  bx; /* __TEXT_BOOT_EXEC */
    SegSpan  rw;
    SegSpan  le;
} SplitMachO;

static void extend_span(SegSpan *sp, const MachoSegmentCommand64 *sc)
{
    if (sc->vmsize == 0) {
        return;
    }
    if (sp->vmsize == 0) {
        sp->vmaddr = sc->vmaddr;
        sp->vmsize = sc->vmsize;
        sp->fileoff = sc->fileoff;
        sp->filesize = sc->filesize;
    } else {
        uint64_t vm_lo = MIN(sp->vmaddr, sc->vmaddr);
        uint64_t vm_hi = MAX(sp->vmaddr + sp->vmsize, sc->vmaddr + sc->vmsize);
        uint64_t fo_lo = MIN(sp->fileoff, sc->fileoff);
        uint64_t fo_hi = MAX(sp->fileoff + sp->filesize, sc->fileoff + sc->filesize);
        sp->vmaddr = vm_lo;
        sp->vmsize = vm_hi - vm_lo;
        sp->fileoff = fo_lo;
        sp->filesize = fo_hi - fo_lo;
    }
}

static void parse_split_macho(const uint8_t *buf, size_t len, const char *label, SplitMachO *out)
{
    memset(out, 0, sizeof(*out));
    if (len < sizeof(MachoHeader64)) {
        error_report("t8110_boot: %s too small", label);
        exit(1);
    }
    const MachoHeader64 *mh = (const MachoHeader64 *)buf;
    if (mh->magic != MACH_MAGIC_64) {
        error_report("t8110_boot: %s bad Mach-O magic 0x%x", label, mh->magic);
        exit(1);
    }
    const uint8_t *p = buf + sizeof(MachoHeader64);
    for (uint32_t i = 0; i < mh->n_cmds; i++) {
        const MachoLoadCommand *lc = (const MachoLoadCommand *)p;
        if (lc->cmd == LC_SEGMENT_64) {
            const MachoSegmentCommand64 *sc = (const MachoSegmentCommand64 *)p;
            char name[17] = {0};
            memcpy(name, sc->segname, 16);
            if (strcmp(name, "__TEXT") == 0) {
                out->base_va = sc->vmaddr;
                extend_span(&out->ro, sc);
            } else if (strcmp(name, "__PRELINK_TEXT") == 0 ||
                       strcmp(name, "__DATA_CONST") == 0 ||
                       strcmp(name, "__LATE_CONST") == 0) {
                extend_span(&out->ro, sc);
            } else if (strcmp(name, "__DATA_SPTM") == 0) {
                extend_span(&out->rs, sc);
            } else if (strcmp(name, "__TEXT_EXEC") == 0) {
                extend_span(&out->rx, sc);
            } else if (strcmp(name, "__TEXT_BOOT_EXEC") == 0) {
                extend_span(&out->bx, sc);
            } else if (strcmp(name, "__PRELINK_INFO") == 0 ||
                       strcmp(name, "__DATA") == 0 ||
                       strcmp(name, "__BOOTDATA") == 0 ||
                       strcmp(name, "__LAST") == 0) {
                extend_span(&out->rw, sc);
            } else if (strcmp(name, "__LINKEDIT") == 0) {
                extend_span(&out->le, sc);
            }
        } else if (lc->cmd == LC_UNIXTHREAD) {
            /* flavor (u32), count (u32), x0..x28, fp, lr, sp, pc (index 32) */
            const uint64_t *regs = (const uint64_t *)(p + 16);
            out->entry_va = regs[32];
        }
        p += lc->cmd_size;
    }
}

static uint64_t copy_seg_to_dram(uint8_t *dram_ptr, uint64_t dram_base, uint64_t *cursor,
                                 const uint8_t *img, size_t img_len, const SegSpan *sp)
{
    uint64_t pa = QEMU_ALIGN_UP(*cursor, T8110_PAGE_SIZE);
    uint64_t sz = QEMU_ALIGN_UP(sp->vmsize, T8110_PAGE_SIZE);
    uint8_t *dst = dram_ptr + (pa - dram_base);
    memset(dst, 0, sz);
    if (sp->filesize > 0 && sp->fileoff < img_len) {
        size_t n = MIN((size_t)sp->filesize, img_len - (size_t)sp->fileoff);
        n = MIN(n, (size_t)sz);
        memcpy(dst, img + sp->fileoff, n);
    }
    *cursor = pa + sz;
    return pa;
}

/* Format a valid 8 KiB Apple chrp,nvram bank with Adler32 header */
static uint32_t nvram_adler32(const uint8_t *buf, size_t len)
{
    uint32_t s1 = 1, s2 = 0;
    for (size_t i = 0; i < len; i++) {
        s1 = (s1 + buf[i]) % 65521U;
        s2 = (s2 + s1) % 65521U;
    }
    return (s2 << 16) | s1;
}

static uint8_t nvram_part_cksum(const uint8_t *h)
{
    uint32_t s = 0;
    for (uint32_t i = 0; i < 16U; i++) {
        if (i != 1U) {
            s += h[i];
        }
    }
    while (s > 0xffU) {
        s = (s >> 8) + (s & 0xffU);
    }
    return (uint8_t)s;
}

static void nvram_make_part(uint8_t *h, uint8_t sig, uint32_t size, const char *name)
{
    uint32_t blocks = size / 16U;
    h[0] = sig;
    h[2] = (uint8_t)(blocks & 0xffU);
    h[3] = (uint8_t)(blocks >> 8);
    memcpy(h + 4, name, strlen(name));
    h[1] = nvram_part_cksum(h);
}

static void build_nvram_proxy_8k(uint8_t out[0x2000], const char *boot_args)
{
    memset(out, 0, 0x2000);
    nvram_make_part(out, 0x5aU, 0x20U, "nvram");
    nvram_make_part(out + 0x20U, 0x71U, 0x2000U - 0x20U, "common");

    size_t env_off = 0x30U;
    env_off += (size_t)snprintf((char *)out + env_off, 256, "auto-boot=true") + 1;
    env_off += (size_t)snprintf((char *)out + env_off, 512, "boot-args=%s",
                                boot_args ? boot_args : "") + 1;
    env_off += (size_t)snprintf((char *)out + env_off, 128,
                                "com.apple.System.boot-nonce=0x1111111111111111") + 1;
    env_off += (size_t)snprintf((char *)out + env_off, 64,
                                "com.apple.System.rtc-offset=0x1") + 1;

    uint32_t gen = 1U;
    memcpy(out + 0x14U, &gen, 4);
    uint32_t adler = nvram_adler32(out + 0x14U, 0x2000U - 0x14U);
    memcpy(out + 0x10U, &adler, 4);
}

AppleDTNode *t8110_prepare_direct_boot(const T8110DirectBootConfig *cfg,
                                       OHVBootImages *out_imgs)
{
    static const char * const sptm_cands[] = {
        "sptm.raw", "Firmware/sptm.t8110.release.im4p", "sptm.t8110.release.im4p", NULL
    };
    static const char * const txm_cands[] = {
        "txm.raw", "Firmware/txm.iphoneos.release.im4p", "txm.iphoneos.release.im4p", NULL
    };
    static const char * const kc_cands[] = {
        "kc.raw", "kernelcache.release.iphone14", "kernelcache.release.d16", NULL
    };
    static const char * const dt_cands[] = {
        "dt.raw", "Firmware/all_flash/DeviceTree.d16ap.im4p", "DeviceTree.d16ap.im4p", NULL
    };
    static const char * const tc_cands[] = {
        "trustcache.raw", "Firmware/043-69915-777.dmg.trustcache", NULL
    };

    char *sptm_path = resolve_fw_file(cfg->fw_dir, sptm_cands);
    char *txm_path  = resolve_fw_file(cfg->fw_dir, txm_cands);
    char *kc_path   = resolve_fw_file(cfg->fw_dir, kc_cands);
    char *dt_path   = resolve_fw_file(cfg->fw_dir, dt_cands);
    char *tc_path   = cfg->trustcache_path && cfg->trustcache_path[0]
        ? g_strdup(cfg->trustcache_path)
        : resolve_fw_file(cfg->fw_dir, tc_cands);

    if (!sptm_path || !txm_path || !kc_path || !dt_path || !tc_path) {
        error_report("t8110_boot: missing required firmware files in '%s' "
                     "(sptm=%s txm=%s kc=%s dt=%s tc=%s)",
                     cfg->fw_dir,
                     sptm_path ? sptm_path : "MISSING",
                     txm_path  ? txm_path  : "MISSING",
                     kc_path   ? kc_path   : "MISSING",
                     dt_path   ? dt_path   : "MISSING",
                     tc_path   ? tc_path   : "MISSING");
        exit(1);
    }

    size_t sptm_len = 0, txm_len = 0, kc_len = 0, tc_len = 0;
    uint8_t *sptm_buf = load_im4p_or_raw(sptm_path, &sptm_len);
    uint8_t *txm_buf  = load_im4p_or_raw(txm_path, &txm_len);
    uint8_t *kc_buf   = load_im4p_or_raw(kc_path, &kc_len);
    uint8_t *tc_buf   = load_im4p_or_raw(tc_path, &tc_len);

    SplitMachO sptm_m, txm_m, kc_m;
    parse_split_macho(sptm_buf, sptm_len, "SPTM", &sptm_m);
    parse_split_macho(txm_buf, txm_len, "TXM", &txm_m);
    parse_split_macho(kc_buf, kc_len, "KernelCache", &kc_m);

    AppleDTNode *dt_root = apple_boot_load_dt_file(dt_path);
    if (!dt_root) {
        error_report("t8110_boot: failed to parse DeviceTree '%s'", dt_path);
        exit(1);
    }

    /* 32 MiB-aligned physBase & memSize; T8110 uses T1SZ=25 (39-bit TTBR1 -> virtBase 0xfffffff000000000) */
    uint64_t phys_base = cfg->dram_base;
    uint64_t virt_base = 0xfffffff000000000ULL;
    uint64_t fb_carveout_sz = T8110_BLOCK_32M;
    uint64_t usable_mem = (cfg->dram_size - fb_carveout_sz) & ~(T8110_BLOCK_32M - 1ULL);
    uint64_t fb_pa = phys_base + usable_mem;

    /* Start CTRR-A group 1 page above physBase (PHYS_SLIDE = 0x4000) */
    uint64_t cursor = phys_base + T8110_PAGE_SIZE;

    /* === CTRR-A STRICT ZERO-GAP CONTIGUOUS LOCK GROUP === */
    uint64_t txm_ro_pa = copy_seg_to_dram(cfg->dram_ptr, phys_base, &cursor, txm_buf, txm_len, &txm_m.ro);
    uint64_t txm_rx_pa = copy_seg_to_dram(cfg->dram_ptr, phys_base, &cursor, txm_buf, txm_len, &txm_m.rx);
    uint64_t txm_bx_pa = copy_seg_to_dram(cfg->dram_ptr, phys_base, &cursor, txm_buf, txm_len, &txm_m.bx);

    /* TrustCache: 8-byte iBoot multi-module header (count=1, offset=8) + raw trustcache */
    uint64_t tc_pa = cursor;
    uint64_t tc_alloc = QEMU_ALIGN_UP(8ULL + tc_len, T8110_PAGE_SIZE);
    uint8_t *tc_dst = cfg->dram_ptr + (tc_pa - phys_base);
    memset(tc_dst, 0, tc_alloc);
    uint32_t tc_hdr[2] = { 1U, 8U };
    memcpy(tc_dst, tc_hdr, 8);
    memcpy(tc_dst + 8, tc_buf, tc_len);
    cursor += tc_alloc;

    /* BootKC-rx & BootKC-bx MUST physically precede BootKC-ro & BootKC-rs! */
    uint64_t kc_rx_pa = copy_seg_to_dram(cfg->dram_ptr, phys_base, &cursor, kc_buf, kc_len, &kc_m.rx);
    uint64_t kc_bx_pa = copy_seg_to_dram(cfg->dram_ptr, phys_base, &cursor, kc_buf, kc_len, &kc_m.bx);
    uint64_t kc_ro_pa = copy_seg_to_dram(cfg->dram_ptr, phys_base, &cursor, kc_buf, kc_len, &kc_m.ro);
    uint64_t kc_rs_pa = copy_seg_to_dram(cfg->dram_ptr, phys_base, &cursor, kc_buf, kc_len, &kc_m.rs);

    /* DeviceTree slot: reserve 384 KiB (0x60000) so OpenAVB in-place edits fit comfortably */
    uint64_t dt_pa = cursor;
    uint64_t dt_reserved_sz = 0x60000ULL;
    memset(cfg->dram_ptr + (dt_pa - phys_base), 0, dt_reserved_sz);
    cursor += dt_reserved_sz;

    /* SPTM-ro, SPTM-rx, SPTM-rw complete CTRR-A */
    uint64_t sptm_ro_pa = copy_seg_to_dram(cfg->dram_ptr, phys_base, &cursor, sptm_buf, sptm_len, &sptm_m.ro);
    uint64_t sptm_rx_pa = copy_seg_to_dram(cfg->dram_ptr, phys_base, &cursor, sptm_buf, sptm_len, &sptm_m.rx);
    uint64_t sptm_rw_pa = copy_seg_to_dram(cfg->dram_ptr, phys_base, &cursor, sptm_buf, sptm_len, &sptm_m.rw);

    /* === POST-CTRR-A CONTIGUOUS REGIONS === */
    uint64_t sptm_le_pa = copy_seg_to_dram(cfg->dram_ptr, phys_base, &cursor, sptm_buf, sptm_len, &sptm_m.le);
    uint64_t txm_rw_pa  = copy_seg_to_dram(cfg->dram_ptr, phys_base, &cursor, txm_buf, txm_len, &txm_m.rw);
    uint64_t txm_le_pa  = copy_seg_to_dram(cfg->dram_ptr, phys_base, &cursor, txm_buf, txm_len, &txm_m.le);
    uint64_t kc_rw_pa   = copy_seg_to_dram(cfg->dram_ptr, phys_base, &cursor, kc_buf, kc_len, &kc_m.rw);
    uint64_t kc_le_pa   = copy_seg_to_dram(cfg->dram_ptr, phys_base, &cursor, kc_buf, kc_len, &kc_m.le);

    uint64_t ramdisk_pa = 0, ramdisk_alloc = 0;
    if (cfg->ramdisk_path && cfg->ramdisk_path[0]) {
        size_t rd_len = 0;
        uint8_t *rd_buf = load_im4p_or_raw(cfg->ramdisk_path, &rd_len);
        ramdisk_pa = cursor;
        ramdisk_alloc = QEMU_ALIGN_UP(rd_len, T8110_PAGE_SIZE);
        uint8_t *rd_dst = cfg->dram_ptr + (ramdisk_pa - phys_base);
        memset(rd_dst, 0, ramdisk_alloc);
        memcpy(rd_dst, rd_buf, rd_len);
        g_free(rd_buf);
        cursor += ramdisk_alloc;
    }

    uint64_t sepfw_pa = 0, sepfw_alloc = 0;
    if (cfg->sep) {
        size_t max_sep = 16ULL * 1024 * 1024;
        size_t staged = ohv_sep_t8110_stage_sepfw_img4(cfg->sep,
                                                       cfg->dram_ptr + (cursor - phys_base),
                                                       max_sep);
        if (staged > 0) {
            sepfw_pa = cursor;
            sepfw_alloc = QEMU_ALIGN_UP(staged, T8110_PAGE_SIZE);
            cursor += sepfw_alloc;
        }
    }

    uint64_t boot_args_pa = cursor;
    cursor += T8110_PAGE_SIZE;

    /* Every 16 KiB frame in [physBase + 0x4000, topOfKernelData) must be typed in memory-map */
    uint64_t top_of_kdata = cursor;

    /* === POPULATE APPLE DEVICETREE (/chosen, /arm-io/aic, prune hang nodes) === */
    AppleDTNode *chosen = apple_dt_get_node(dt_root, "chosen");
    if (!chosen) {
        chosen = apple_dt_node_new(dt_root, "chosen");
    }
    AppleDTNode *mm = apple_dt_get_node(chosen, "memory-map");
    if (!mm) {
        mm = apple_dt_node_new(chosen, "memory-map");
    }

    dt_set_memmap(mm, "TXM-ro", txm_ro_pa, QEMU_ALIGN_UP(txm_m.ro.vmsize, T8110_PAGE_SIZE));
    dt_set_memmap(mm, "TXM-rx", txm_rx_pa, QEMU_ALIGN_UP(txm_m.rx.vmsize, T8110_PAGE_SIZE));
    dt_set_memmap(mm, "TXM-bx", txm_bx_pa, QEMU_ALIGN_UP(txm_m.bx.vmsize, T8110_PAGE_SIZE));
    dt_set_memmap(mm, "TXM-rw", txm_rw_pa, QEMU_ALIGN_UP(txm_m.rw.vmsize, T8110_PAGE_SIZE));
    dt_set_memmap(mm, "TXM-le", txm_le_pa, QEMU_ALIGN_UP(txm_m.le.vmsize, T8110_PAGE_SIZE));
    dt_set_memmap(mm, "TXM-entry", txm_m.entry_va, 0ULL);
    dt_set_memmap(mm, "TXM-virt", txm_m.base_va, 0ULL);

    dt_set_memmap(mm, "TrustCache", tc_pa, tc_alloc);

    dt_set_memmap(mm, "BootKC-rx", kc_rx_pa, QEMU_ALIGN_UP(kc_m.rx.vmsize, T8110_PAGE_SIZE));
    dt_set_memmap(mm, "BootKC-bx", kc_bx_pa, QEMU_ALIGN_UP(kc_m.bx.vmsize, T8110_PAGE_SIZE));
    dt_set_memmap(mm, "BootKC-ro", kc_ro_pa, QEMU_ALIGN_UP(kc_m.ro.vmsize, T8110_PAGE_SIZE));
    dt_set_memmap(mm, "BootKC-rs", kc_rs_pa, QEMU_ALIGN_UP(kc_m.rs.vmsize, T8110_PAGE_SIZE));
    dt_set_memmap(mm, "BootKC-rw", kc_rw_pa, QEMU_ALIGN_UP(kc_m.rw.vmsize, T8110_PAGE_SIZE));
    dt_set_memmap(mm, "BootKC-le", kc_le_pa, QEMU_ALIGN_UP(kc_m.le.vmsize, T8110_PAGE_SIZE));
    dt_set_memmap(mm, "BootKC-entry", kc_m.entry_va, 0ULL);
    dt_set_memmap(mm, "BootKC-virt", kc_m.base_va, 0ULL);

    dt_set_memmap(mm, "CL4-rx", ~0ULL, 0ULL);
    dt_set_memmap(mm, "CL4-ro", ~0ULL, 0ULL);
    dt_set_memmap(mm, "CL4-entry", 0ULL, 0ULL);
    dt_set_memmap(mm, "CL4-virt", 0ULL, 0ULL);

    dt_set_memmap(mm, "DeviceTree", dt_pa, dt_reserved_sz);

    dt_set_memmap(mm, "SPTM-ro", sptm_ro_pa, QEMU_ALIGN_UP(sptm_m.ro.vmsize, T8110_PAGE_SIZE));
    dt_set_memmap(mm, "SPTM-rx", sptm_rx_pa, QEMU_ALIGN_UP(sptm_m.rx.vmsize, T8110_PAGE_SIZE));
    dt_set_memmap(mm, "SPTM-rw", sptm_rw_pa, QEMU_ALIGN_UP(sptm_m.rw.vmsize, T8110_PAGE_SIZE));
    dt_set_memmap(mm, "SPTM-le", sptm_le_pa, QEMU_ALIGN_UP(sptm_m.le.vmsize, T8110_PAGE_SIZE));

    if (ramdisk_alloc > 0) {
        dt_set_memmap(mm, "RAMDisk", ramdisk_pa, ramdisk_alloc);
        /* Apply /osenvironments/recovery-environment ephemeral Data volume for RAMDisk boot */
        AppleDTNode *fs_n = apple_dt_get_node(dt_root, "filesystems");
        if (fs_n) {
            AppleDTNode *rec_fstab = apple_dt_get_node(fs_n, "fstab-ephemeral-recovery-data");
            if (rec_fstab) {
                apple_dt_del_node_named(fs_n, "fstab");
                apple_dt_set_prop_str(rec_fstab, "name", "fstab");
            }
        }
        apple_dt_set_prop_u32(chosen, "ephemeral-storage", 1U);
        apple_dt_set_prop_u32(chosen, "protected-data-access", 0U);
        apple_dt_set_prop_u32(chosen, "disable-av-content-protection", 1U);
        apple_dt_set_prop_u32(chosen, "use-recovery-securityd", 1U);
        apple_dt_set_prop_u32(chosen, "disable-accessory-firmware", 1U);
        apple_dt_set_prop_u32(chosen, "image4-allow-magazine-updates", 1U);
    }
    if (sepfw_alloc > 0) {
        dt_set_memmap(mm, "SEPFW", sepfw_pa, sepfw_alloc);
        if (ohv_sep_t8110_preboot_phase1(cfg->sep) != 0) {
            error_report("t8110_boot: SEP preboot mailbox exchange failed");
            exit(EXIT_FAILURE);
        }
    }
    dt_set_memmap(mm, "BootArgs", boot_args_pa, T8110_PAGE_SIZE);
    dt_set_memmap(mm, "slide", 0ULL, 0ULL);

    /* Mandatory 256-byte random-seed & 192-byte cl4-entropy */
    uint8_t rseed[256], cl4_ent[192];
    for (size_t i = 0; i < sizeof(rseed); i++) {
        rseed[i] = (uint8_t)((i * 37U + 0x5aU) | 1U);
    }
    for (size_t i = 0; i < sizeof(cl4_ent); i++) {
        cl4_ent[i] = (uint8_t)((i * 53U + 0xa5U) | 1U);
    }
    apple_dt_set_prop_u32(dt_root, "clock-frequency", 24000000U);
    apple_dt_set_prop_strn(dt_root, "platform-name", 32, "t8110");

    apple_dt_set_prop(chosen, "random-seed", sizeof(rseed), rseed);
    apple_dt_set_prop(chosen, "cl4-entropy", sizeof(cl4_ent), cl4_ent);
    apple_dt_set_prop_u64(chosen, "dram-base", phys_base);
    apple_dt_set_prop_u64(chosen, "dram-size", usable_mem);
    apple_dt_set_prop_u32(chosen, "chip-id", T8110_CHIP_ID);
    apple_dt_set_prop_u32(chosen, "chip-revision", 0x11U);
    apple_dt_set_prop_u32(chosen, "board-id", T8110_D16AP_BOARD_ID);
    apple_dt_set_prop_u64(chosen, "unique-chip-id", cfg->ecid);
    apple_dt_set_prop_u64(chosen, "die-id", 0ULL);
    apple_dt_set_prop_str(chosen, "boot-nonce", "0x1111111111111111");

    apple_dt_set_prop_u32(chosen, "debug-enabled", 1U);
    apple_dt_set_prop_u32(chosen, "development-cert", 1U);
    apple_dt_set_prop_u32(chosen, "system-trusted", 1U);
    apple_dt_set_prop_u32(chosen, "effective-production-status-ap", 0U);
    apple_dt_set_prop_u32(chosen, "effective-security-mode-ap", 1U);
    apple_dt_set_prop_u32(chosen, "effective-production-status-sep", 0U);
    apple_dt_set_prop_u32(chosen, "effective-security-mode-sep", 1U);
    apple_dt_set_prop_u32(chosen, "certificate-production-status", 0U);
    apple_dt_set_prop_u32(chosen, "certificate-security-mode", 1U);
    apple_dt_set_prop_u32(chosen, "security-domain", 1U);
    apple_dt_set_prop_u32(chosen, "chip-epoch", 1U);
    apple_dt_set_prop_u32(chosen, "amfi-allows-trust-cache-load", 1U);
    apple_dt_set_prop_u32(chosen, "amfi-only-platform-code", 0U);
    apple_dt_set_prop_u32(chosen, "research-enabled", 0U);
    apple_dt_set_prop_u32(chosen, "internal-isa-vm-allowed", 1U);
    apple_dt_set_prop_u32(chosen, "kernel-ctrr-to-be-enabled", 1U);
    apple_dt_set_prop_u32(chosen, "sepfw-load-at-boot", sepfw_alloc > 0 ? 1U : 0U);

    /* Keep initial CommandLine short because OpenAVB 0x0017_0000 appends its ~235B t8110 flags! */
    char default_cmdline[128];
    if (cfg->num_cpus < T8110_MAX_CPUS) {
        snprintf(default_cmdline, sizeof(default_cmdline),
                 "%sfips_mode=64 nodcp=1 cpus=%u",
                 (ramdisk_alloc > 0) ? "rd=md0 launchd_log_debug=1 " : "",
                 cfg->num_cpus ? cfg->num_cpus : 1U);
    } else {
        snprintf(default_cmdline, sizeof(default_cmdline),
                 "%sfips_mode=64 nodcp=1",
                 (ramdisk_alloc > 0) ? "rd=md0 launchd_log_debug=1 " : "");
    }
    const char *cmdline = (cfg->cmdline && cfg->cmdline[0]) ? cfg->cmdline : default_cmdline;

    uint8_t nvram_proxy[0x2000];
    build_nvram_proxy_8k(nvram_proxy, cmdline);
    apple_dt_set_prop_u32(chosen, "nvram-total-size", 0x2000U);
    apple_dt_set_prop_u32(chosen, "nvram-bank-size", 0x2000U);
    apple_dt_set_prop_u32(chosen, "nvram-bank-count", 1U);
    apple_dt_set_prop_u32(chosen, "nvram-current-bank", 0U);
    apple_dt_set_prop(chosen, "nvram-proxy-data", sizeof(nvram_proxy), nvram_proxy);

    AppleDTNode *asmb = apple_dt_get_node(chosen, "asmb");
    if (!asmb) {
        asmb = apple_dt_node_new(chosen, "asmb");
    }
    apple_dt_set_prop_u64(asmb, "lp-sip0", 0x107fULL);
    apple_dt_set_prop_u32(asmb, "lp-smb0", 1U);
    apple_dt_set_prop_u32(asmb, "lp-smb1", 1U);

    AppleDTNode *iboot_n = apple_dt_get_node(chosen, "iBoot");
    if (!iboot_n) {
        iboot_n = apple_dt_node_new(chosen, "iBoot");
    }
    apple_dt_set_prop_str(iboot_n, "iboot-build-variant", "debug");

    /* Populate /chosen/lock-regs/amcc/amcc-ctrr-a (1 aperture, 4 planes @ 0x2_0000_0000) */
    AppleDTNode *lock_regs = apple_dt_get_node(chosen, "lock-regs");
    if (!lock_regs) {
        lock_regs = apple_dt_node_new(chosen, "lock-regs");
    }
    AppleDTNode *amcc_n = apple_dt_get_node(lock_regs, "amcc");
    if (!amcc_n) {
        amcc_n = apple_dt_node_new(lock_regs, "amcc");
    }
    apple_dt_set_prop_u32(amcc_n, "aperture-count", 1U);
    apple_dt_set_prop_u32(amcc_n, "aperture-size", T8110_AMCC_SIZE);
    apple_dt_set_prop_u32(amcc_n, "plane-count", T8110_AMCC_PLANES);
    apple_dt_set_prop_u32(amcc_n, "plane-stride", T8110_AMCC_STRIDE);
    apple_dt_set_prop_u64(amcc_n, "aperture-phys-addr", T8110_AMCC_BASE);
    apple_dt_set_prop_u32(amcc_n, "cache-status-reg-offset", 0x1c00U);
    apple_dt_set_prop_u32(amcc_n, "cache-status-reg-mask", 0x1fU);
    apple_dt_set_prop_u32(amcc_n, "cache-status-reg-value", 0U);

    AppleDTNode *ctrr_a_n = apple_dt_get_node(amcc_n, "amcc-ctrr-a");
    if (!ctrr_a_n) {
        ctrr_a_n = apple_dt_node_new(amcc_n, "amcc-ctrr-a");
    }
    apple_dt_set_prop_u32(ctrr_a_n, "page-size-shift", 14U);
    apple_dt_set_prop_u32(ctrr_a_n, "lower-limit-reg-offset", 0x680U);
    apple_dt_set_prop_u32(ctrr_a_n, "lower-limit-reg-mask", 0xffffffffU);
    apple_dt_set_prop_u32(ctrr_a_n, "upper-limit-reg-offset", 0x684U);
    apple_dt_set_prop_u32(ctrr_a_n, "upper-limit-reg-mask", 0xffffffffU);
    apple_dt_set_prop_u32(ctrr_a_n, "enable-reg-offset", 0x688U);
    apple_dt_set_prop_u32(ctrr_a_n, "enable-reg-mask", 1U);
    apple_dt_set_prop_u32(ctrr_a_n, "enable-reg-value", 1U);
    apple_dt_set_prop_u32(ctrr_a_n, "lock-reg-offset", 0x68cU);
    apple_dt_set_prop_u32(ctrr_a_n, "lock-reg-mask", 1U);
    apple_dt_set_prop_u32(ctrr_a_n, "lock-reg-value", 1U);

    /* Inject mandatory aic-iack-offset = 0xC000 on /arm-io/aic */
    AppleDTNode *arm_io = apple_dt_get_node(dt_root, "arm-io");
    if (arm_io) {
        apple_dt_set_prop_u32(arm_io, "chip-revision", 0x11U);
        AppleDTNode *aic_n = apple_dt_get_node(arm_io, "aic");
        if (aic_n) {
            apple_dt_set_prop_u64(aic_n, "aic-iack-offset", 0xc000ULL);
        }
        /*
         * Prune display/DCP/GPU nodes (Stage 4 AGX out of scope) and unmodeled
         * dart-* nodes while keeping dart-sep, dart-sio, dart-usb, sart-ans,
         * and ans (required by SPTM nvme_bootstrap read_edt_properties).
         */
        static const char * const prune_arm_io[] = {
            "dcp", "dcp0-expert", "disp0", "dispext0", "dcp-sac-controller",
            "sgx", "gfx-asc", "mapper-gfx-asc",
            "mtp", "dockchannel-mtp", "dockchannel-uart",
            "rsm", "scaler0", "jpeg0",
            "dart-aop", "dart-pmp", "dart-rsm", "dart-mtp",
            "dart-dcp", "dart-disp0", "dart-dispgrt", "dart-scaler",
            "dart-jpeg0", "dart-jpeg1", "dart-isp", "dart-ave",
            "dart-avd", "dart-apr", "dart-ane", "dart-apcie1", "dart-apcie2",
            NULL
        };
        for (int i = 0; prune_arm_io[i] != NULL; i++) {
            apple_dt_del_node_named(arm_io, prune_arm_io[i]);
        }
        /*
         * Keep /arm-io/mcc, pmp0, apcie phandles intact for AppleT8110PMGR::initDriver
         * while marking them AAPL,ignore so unmodeled drivers do not match & spin.
         */
        static const char * const ignore_arm_io[] = {
            "mcc", "pmp0", "apcie", "wlan", "bluetooth-pcie", NULL
        };
        for (int i = 0; ignore_arm_io[i] != NULL; i++) {
            AppleDTNode *in = apple_dt_get_node(arm_io, ignore_arm_io[i]);
            if (in) {
                apple_dt_set_prop_u32(in, "AAPL,ignore", 1U);
                apple_dt_set_prop_str(in, "compatible", "AAPL,ignore");
            }
        }
        AppleDTNode *pmgr_n = apple_dt_get_node(arm_io, "pmgr");
        if (pmgr_n) {
            apple_dt_del_prop_named(pmgr_n, "function-mcc_ctrl");
            apple_dt_del_prop_named(pmgr_n, "function-mcc_dataset");
            apple_dt_del_prop_named(pmgr_n, "mcc-power-gating");
        }
        AppleDTNode *smc_n = apple_dt_get_node(arm_io, "smc");
        if (smc_n) {
            AppleDTNode *smc_nub = apple_dt_get_node(smc_n, "iop-smc-nub");
            if (smc_nub) {
                apple_dt_set_prop_u32(smc_nub, "pre-loaded", 1U);
                apple_dt_set_prop_u32(smc_nub, "running", 1U);
            }
        }
        AppleDTNode *wdt_dt = apple_dt_get_node(arm_io, "wdt");
        if (wdt_dt) {
            apple_dt_del_prop_named(wdt_dt, "function-panic_flush_helper");
            apple_dt_del_prop_named(wdt_dt, "function-panic_halt_helper");
            apple_dt_set_prop_u32(wdt_dt, "no-pmu", 1U);
        }
        if (sepfw_alloc == 0) {
            apple_dt_del_node_named(arm_io, "sep");
        } else {
            AppleDTNode *sep_n = apple_dt_get_node(arm_io, "sep");
            if (sep_n) {
                apple_dt_set_prop_u32(sep_n, "low-power-enable", 1U);
                AppleDTNode *sep_nub = apple_dt_get_node(sep_n, "iop-sep-nub");
                if (sep_nub) {
                    apple_dt_set_prop_u32(sep_nub, "sepfw-loaded", 1U);
                    if (ramdisk_alloc > 0) {
                        apple_dt_del_prop_named(sep_nub, "has-art");
                        apple_dt_del_prop_named(sep_nub, "ap-manifest");
                    }
                    apple_dt_del_prop_named(sep_nub, "function-wait_for_power_gate");
                    apple_dt_del_node_named(sep_nub, "Lynx");
                }
            }
        }
        /* Keep /arm-io/ans for SPTM nvme_bootstrap, but mark AAPL,ignore for XNU IOKit */
        AppleDTNode *ans_n = apple_dt_get_node(arm_io, "ans");
        if (ans_n) {
            apple_dt_set_prop_str(ans_n, "compatible", "AAPL,ignore");
            AppleDTNode *ans_nub = apple_dt_get_node(ans_n, "iop-ans-nub");
            if (ans_nub) {
                apple_dt_del_prop_named(ans_nub, "shutdown-sleep");
            }
        }

        /*
         * Populate iBoot-assigned dart-id (uint32) and widen 4-byte vm-base /
         * vm-size to 8-byte uint64 on every remaining dart,t8110 instance.
         */
        uint32_t next_dart_id = 0;
        for (GList *l = arm_io->children; l != NULL; l = l->next) {
            AppleDTNode *cn = (AppleDTNode *)l->data;
            AppleDTProp *cp = apple_dt_get_prop(cn, "compatible");
            if (!cp || !cp->data || cp->len < sizeof("dart,t8110") ||
                memcmp(cp->data, "dart,t8110", sizeof("dart,t8110")) != 0) {
                continue;
            }
            apple_dt_set_prop_u32(cn, "dart-id", next_dart_id++);
            static const char * const u64_props[] = { "vm-base", "vm-size", NULL };
            for (int k = 0; u64_props[k] != NULL; k++) {
                AppleDTProp *vp = apple_dt_get_prop(cn, u64_props[k]);
                if (vp && vp->data && vp->len == 4) {
                    uint32_t v32 = 0;
                    memcpy(&v32, vp->data, 4);
                    apple_dt_set_prop_u64(cn, u64_props[k], (uint64_t)v32);
                }
            }
        }
    }

    /*
     * Configure all 6 T8110 CPU nodes (4 E-cluster + 2 P-cluster) with 24 MHz
     * clocks and keep both clusters in /cpus so AppleT8110PMGR sees
     * _cpuComplexCount == 2 even when booting with cpus=1 (-smp 1).
     */
    AppleDTNode *cpus_n = apple_dt_get_node(dt_root, "cpus");
    if (cpus_n) {
        for (uint32_t c = 0; c < T8110_MAX_CPUS; c++) {
            char cname[16];
            snprintf(cname, sizeof(cname), "cpu%u", c);
            AppleDTNode *cn = apple_dt_get_node(cpus_n, cname);
            if (!cn) {
                continue;
            }
            apple_dt_set_prop_str(cn, "state", (c == 0U) ? "running" : "stopped");
            apple_dt_del_prop_named(cn, "function-cpu_idle");
            apple_dt_del_prop_named(cn, "reg-private");
            apple_dt_del_prop_named(cn, "cpu-uttdbg-reg");
            apple_dt_del_prop_named(cn, "coresight-reg");
            apple_dt_set_prop_u64(cn, "timebase-frequency", 24000000ULL);
            apple_dt_set_prop_u64(cn, "fixed-frequency", 24000000ULL);
            apple_dt_set_prop_u64(cn, "peripheral-frequency", 24000000ULL);
            apple_dt_set_prop_u64(cn, "memory-frequency", 24000000ULL);
            apple_dt_set_prop_u64(cn, "bus-frequency", 24000000ULL);
            apple_dt_set_prop_u64(cn, "clock-frequency", 24000000ULL);
        }
    }

    uint64_t dt_actual_len = apple_dt_finalise(dt_root);
    if (dt_actual_len > dt_reserved_sz) {
        error_report("t8110_boot: serialized DeviceTree (%llu B) exceeds reserved %llu B",
                     (unsigned long long)dt_actual_len, (unsigned long long)dt_reserved_sz);
        exit(1);
    }
    apple_dt_serialise(dt_root, cfg->dram_ptr + (dt_pa - phys_base));

    /* Write iOS 27 boot_args (0x488 bytes) */
    T8110KernelBootArgs *ba = (T8110KernelBootArgs *)(cfg->dram_ptr + (boot_args_pa - phys_base));
    memset(ba, 0, T8110_PAGE_SIZE);
    ba->revision = 2U;
    ba->version = 2U;
    ba->virtBase = virt_base;
    ba->physBase = phys_base;
    ba->memSize = usable_mem;
    ba->topOfKernelData = top_of_kdata;
    ba->v_baseAddr = fb_pa;
    ba->v_display = 0ULL; /* verbose text / serial mode */
    ba->v_rowBytes = QEMU_ALIGN_UP(1125ULL * 4ULL, 64ULL);
    ba->v_width = 1125ULL;
    ba->v_height = 2436ULL;
    ba->v_depth = 32ULL;
    ba->machineType = 0;
    ba->deviceTreeP = (dt_pa - phys_base) + virt_base;
    ba->deviceTreeLength = (uint32_t)dt_reserved_sz;
    snprintf(ba->CommandLine, sizeof(ba->CommandLine), "%s", cmdline);
    ba->bootFlags = 0ULL;
    ba->memSizeActual = cfg->dram_size;
    ba->elog_pa = 0ULL; /* Keep 0 unless mapped in DT /pram IO range; live SPTM printf is hooked */

    uint64_t sptm_entry_pa = sptm_rx_pa + (sptm_m.entry_va - sptm_m.rx.vmaddr);

    /* Fill OHVBootImages descriptor for ohv-sptm static rewriter & Shadow TTBR0 */
    memset(out_imgs, 0, sizeof(*out_imgs));
    out_imgs->dram_base = phys_base;
    out_imgs->dram_size = cfg->dram_size;
    out_imgs->dram_hva = cfg->dram_ptr;

    out_imgs->sptm_pa = sptm_ro_pa;
    out_imgs->sptm_va = sptm_m.base_va;
    out_imgs->sptm_size = (sptm_le_pa + T8110_PAGE_SIZE) - sptm_ro_pa;
    out_imgs->sptm_rx_pa = sptm_rx_pa;
    out_imgs->sptm_rx_va = sptm_m.rx.vmaddr;
    out_imgs->sptm_rx_size = QEMU_ALIGN_UP(sptm_m.rx.vmsize, T8110_PAGE_SIZE);
    out_imgs->sptm_entry_pa = sptm_entry_pa;

    out_imgs->txm_pa = txm_ro_pa;
    out_imgs->txm_va = txm_m.base_va;
    out_imgs->txm_rx_pa = txm_rx_pa;
    out_imgs->txm_rx_va = txm_m.rx.vmaddr;
    out_imgs->txm_rx_size = QEMU_ALIGN_UP(txm_m.rx.vmsize, T8110_PAGE_SIZE) +
                            QEMU_ALIGN_UP(txm_m.bx.vmsize, T8110_PAGE_SIZE);

    out_imgs->kc_pa = kc_ro_pa;
    out_imgs->kc_va = kc_m.base_va;
    out_imgs->kc_text_exec_pa = kc_rx_pa;
    out_imgs->kc_text_exec_va = kc_m.rx.vmaddr;
    out_imgs->kc_text_exec_size = QEMU_ALIGN_UP(kc_m.rx.vmsize, T8110_PAGE_SIZE);
    out_imgs->kc_boot_exec_pa = kc_bx_pa;
    out_imgs->kc_boot_exec_va = kc_m.bx.vmaddr;
    out_imgs->kc_boot_exec_size = QEMU_ALIGN_UP(kc_m.bx.vmsize, T8110_PAGE_SIZE);

    out_imgs->boot_args_pa = boot_args_pa;
    out_imgs->top_of_kdata_pa = top_of_kdata;
    out_imgs->shadow_ipa_base = cfg->shadow_base;
    out_imgs->shadow_hva = cfg->shadow_ptr;
    out_imgs->shadow_size = cfg->shadow_size;

    ohv_configure_direct_boot(out_imgs);

    /* Arm OpenAVB 0x0017_0000 sptm_handoff Pass 2 (0x0016_0000 = 0xb007b007, 0x0016_1000 zeroed) */
    memset(cfg->rom_aperture_ptr + 0x60000, 0, 0x10000);
    uint64_t pass_marker = 0xb007b007ULL;
    memcpy(cfg->rom_aperture_ptr + 0x60000, &pass_marker, sizeof(pass_marker));

    /* Lower OpenAVB's diagnostic *_EL2 reads/writes and CNTP_*_EL0 clears for Guest EL1h execution */
    for (size_t roff = 0; roff + 4 <= 0x80000; roff += 4) {
        uint32_t rw = 0;
        memcpy(&rw, cfg->rom_aperture_ptr + roff, 4);
        uint32_t nw = 0;
        unsigned rt = rw & 0x1fU;
        if ((rw & 0xffd80000U) == 0xd5180000U && ((rw >> 16) & 7U) == 4U && ((rw >> 12) & 0xfU) != 15U) {
            bool is_r = ((rw >> 21) & 1U) != 0;
            nw = is_r ? (0xd2800000U | rt) : 0xd503201fU;
        } else if ((rw & 0xffffffe0U) == 0xd51be220U) {
            nw = 0xd51be320U | rt; /* MSR CNTP_CTL_EL0 -> CNTV_CTL_EL0 */
        } else if ((rw & 0xffffffe0U) == 0xd51be240U) {
            nw = 0xd51be340U | rt; /* MSR CNTP_CVAL_EL0 -> CNTV_CVAL_EL0 */
        }
        if (nw != 0) {
            memcpy(cfg->rom_aperture_ptr + roff, &nw, 4);
        }
    }

    fprintf(stderr,
            "[T8110-BOOT] Staged 24A437 CTRR-A direct boot:\n"
            "  TXM-ro=0x%llx..rx=0x%llx..bx=0x%llx  TC=0x%llx\n"
            "  BootKC-rx=0x%llx..bx=0x%llx..ro=0x%llx..rs=0x%llx\n"
            "  DT=0x%llx (%llu B)  SPTM-ro=0x%llx..rx=0x%llx (entry_pa=0x%llx)\n"
            "  RAMDisk=0x%llx (%llu MiB)  SEPFW=0x%llx (%llu KiB)\n"
            "  BootArgs=0x%llx  topOfKernelData=0x%llx  cmdline=\"%s\"\n",
            (unsigned long long)txm_ro_pa, (unsigned long long)txm_rx_pa,
            (unsigned long long)txm_bx_pa, (unsigned long long)tc_pa,
            (unsigned long long)kc_rx_pa, (unsigned long long)kc_bx_pa,
            (unsigned long long)kc_ro_pa, (unsigned long long)kc_rs_pa,
            (unsigned long long)dt_pa, (unsigned long long)dt_actual_len,
            (unsigned long long)sptm_ro_pa, (unsigned long long)sptm_rx_pa,
            (unsigned long long)sptm_entry_pa,
            (unsigned long long)ramdisk_pa, (unsigned long long)(ramdisk_alloc / (1024 * 1024)),
            (unsigned long long)sepfw_pa, (unsigned long long)(sepfw_alloc / 1024),
            (unsigned long long)boot_args_pa, (unsigned long long)top_of_kdata,
            cmdline);

    g_free(sptm_buf);
    g_free(txm_buf);
    g_free(kc_buf);
    g_free(tc_buf);
    g_free(sptm_path);
    g_free(txm_path);
    g_free(kc_path);
    g_free(dt_path);
    g_free(tc_path);

    return dt_root;
}
