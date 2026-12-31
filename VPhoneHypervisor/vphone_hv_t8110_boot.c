#define _DARWIN_C_SOURCE
#include "vphone_hv_t8110_boot.h"
#include "vphone_hv.h"

#include <ctype.h>
#include <dirent.h>
#include <libkern/OSCacheControl.h>
#include <mach-o/loader.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

/* ==================== Internal Constants & Helpers ==================== */

#define T8110_PA_MASK         0x0000ffffffffc000ULL
#define T8110_PERM_MASK       ((3ULL << 6) | (3ULL << 53))
#define T8110_TABLE_ATTR_MASK 0xf800000000000000ULL
#define T8110_NON_GLOBAL_BIT  (1ULL << 11)

static void boot_set_err(char *buf, size_t cap, const char *msg) {
    if (buf && cap > 0U) {
        snprintf(buf, cap, "%s", msg ? msg : "unknown error");
    }
}

static void put_le16(uint8_t *p, uint16_t v) {
    memcpy(p, &v, sizeof(v));
}

static void put_le32(uint8_t *p, uint32_t v) {
    memcpy(p, &v, sizeof(v));
}

static void put_le64(uint8_t *p, uint64_t v) {
    memcpy(p, &v, sizeof(v));
}

static bool has_suffix(const char *s, const char *suffix) {
    if (!s || !suffix) return false;
    size_t sl = strlen(s), sufl = strlen(suffix);
    return sl >= sufl && strcmp(s + (sl - sufl), suffix) == 0;
}

static bool resolve_first_existing(const char *fw_dir, const char *const *candidates,
                                   char *out_path, size_t out_cap) {
    for (size_t i = 0U; candidates[i] != NULL; i++) {
        int n = snprintf(out_path, out_cap, "%s/%s", fw_dir, candidates[i]);
        if (n > 0 && (size_t)n < out_cap && access(out_path, R_OK) == 0) {
            return true;
        }
    }
    return false;
}

static bool resolve_trustcache_path(const char *fw_dir, char *out_path, size_t out_cap) {
    char dir_path[1024];
    int dn = snprintf(dir_path, sizeof(dir_path), "%s/Firmware", fw_dir);
    if (dn > 0 && (size_t)dn < sizeof(dir_path)) {
        DIR *d = opendir(dir_path);
        if (d) {
            char aea_match[512] = "";
            uint32_t aea_cnt = 0U;
            char any_match[512] = "";
            uint32_t any_cnt = 0U;
            struct dirent *ent;
            while ((ent = readdir(d)) != NULL) {
                if (ent->d_name[0] == '.') continue;
                if (has_suffix(ent->d_name, ".dmg.aea.trustcache")) {
                    if (aea_cnt == 0U) snprintf(aea_match, sizeof(aea_match), "%s", ent->d_name);
                    aea_cnt++;
                }
                if (has_suffix(ent->d_name, ".trustcache")) {
                    if (any_cnt == 0U) snprintf(any_match, sizeof(any_match), "%s", ent->d_name);
                    any_cnt++;
                }
            }
            closedir(d);
            const char *chosen = (aea_cnt == 1U) ? aea_match : ((any_cnt == 1U) ? any_match : NULL);
            if (chosen) {
                int n = snprintf(out_path, out_cap, "%s/Firmware/%s", fw_dir, chosen);
                if (n > 0 && (size_t)n < out_cap && access(out_path, R_OK) == 0) {
                    return true;
                }
            }
        }
    }
    static const char *const k_tc_fallbacks[] = {
        "Firmware/043-69531-657.dmg.aea.trustcache",
        "StaticTrustCache",
        "StaticTrustCache.im4p",
        NULL,
    };
    return resolve_first_existing(fw_dir, k_tc_fallbacks, out_path, out_cap);
}

static int tc_entry_cmp(const void *a, const void *b) {
    const vphone_t8110_trustcache_entry_t *ea = (const vphone_t8110_trustcache_entry_t *)a;
    const vphone_t8110_trustcache_entry_t *eb = (const vphone_t8110_trustcache_entry_t *)b;
    return memcmp(ea->cdhash, eb->cdhash, 20U);
}

static bool tc_parse_payload_entries(
    const uint8_t *buf,
    size_t len,
    uint8_t out_uuid[16],
    vphone_t8110_trustcache_entry_t **io_entries,
    size_t *io_count,
    size_t *io_cap) {
    if (!buf || len < 24U) return false;
    uint32_t ver = 0U, cnt = 0U;
    memcpy(&ver, buf + 0U, 4U);
    memcpy(&cnt, buf + 20U, 4U);
    size_t ent_sz = (ver == 1U) ? 22U : ((ver == 2U) ? 24U : 0U);
    if (ent_sz == 0U || cnt > 2000000U || 24U + (size_t)cnt * ent_sz != len) return false;
    if (out_uuid) memcpy(out_uuid, buf + 4U, 16U);
    if (cnt == 0U) return true;
    size_t need = *io_count + (size_t)cnt;
    if (need > *io_cap) {
        size_t new_cap = (*io_cap == 0U) ? need : (*io_cap * 2U);
        if (new_cap < need) new_cap = need;
        vphone_t8110_trustcache_entry_t *grown = (vphone_t8110_trustcache_entry_t *)realloc(
            *io_entries, new_cap * sizeof(*grown));
        if (!grown) return false;
        *io_entries = grown;
        *io_cap = new_cap;
    }
    for (uint32_t i = 0U; i < cnt; i++) {
        const uint8_t *src = buf + 24U + (size_t)i * ent_sz;
        vphone_t8110_trustcache_entry_t *dst = &(*io_entries)[(*io_count)++];
        memcpy(dst->cdhash, src, 20U);
        dst->hash_type = src[20];
        dst->flags = src[21];
        dst->constraint_category = (ent_sz == 24U) ? src[22] : 0U;
        dst->reserved = 0U;
    }
    return true;
}

bool vphone_t8110_merge_trustcache_v2(
    const uint8_t *base_tc,
    size_t base_len,
    const uint8_t *extra_tc,
    size_t extra_len,
    const vphone_t8110_trustcache_entry_t *extra_entries,
    size_t extra_entry_count,
    uint8_t **out_buf,
    size_t *out_len,
    uint32_t *out_entry_count) {
    if (!base_tc || base_len < 24U || !out_buf || !out_len) return false;
    *out_buf = NULL;
    *out_len = 0U;
    if (out_entry_count) *out_entry_count = 0U;

    uint8_t uuid[16] = {0};
    vphone_t8110_trustcache_entry_t *entries = NULL;
    size_t count = 0U, cap = 0U;

    if (!tc_parse_payload_entries(base_tc, base_len, uuid, &entries, &count, &cap)) {
        free(entries);
        return false;
    }
    if (extra_tc && extra_len > 0U) {
        if (!tc_parse_payload_entries(extra_tc, extra_len, NULL, &entries, &count, &cap)) {
            free(entries);
            return false;
        }
    }
    if (extra_entries && extra_entry_count > 0U) {
        size_t need = count + extra_entry_count;
        if (need > cap) {
            vphone_t8110_trustcache_entry_t *grown = (vphone_t8110_trustcache_entry_t *)realloc(
                entries, need * sizeof(*grown));
            if (!grown) {
                free(entries);
                return false;
            }
            entries = grown;
            cap = need;
        }
        for (size_t i = 0U; i < extra_entry_count; i++) {
            entries[count] = extra_entries[i];
            entries[count].reserved = 0U;
            count++;
        }
    }

    if (count > 1U) {
        qsort(entries, count, sizeof(*entries), tc_entry_cmp);
    }

    /* Deduplicate identical CDHashes (keep merged flags; preserve non-zero constraint_category). */
    size_t unique = 0U;
    for (size_t i = 0U; i < count; i++) {
        if (unique > 0U && memcmp(entries[unique - 1U].cdhash, entries[i].cdhash, 20U) == 0) {
            entries[unique - 1U].flags |= entries[i].flags;
            if (entries[unique - 1U].constraint_category == 0U && entries[i].constraint_category != 0U) {
                entries[unique - 1U].constraint_category = entries[i].constraint_category;
            }
            continue;
        }
        entries[unique++] = entries[i];
    }

    const size_t total_len = 24U + unique * 24U;
    uint8_t *merged = (uint8_t *)malloc(total_len);
    if (!merged) {
        free(entries);
        return false;
    }
    put_le32(merged + 0U, 2U);
    memcpy(merged + 4U, uuid, 16U);
    put_le32(merged + 20U, (uint32_t)unique);
    for (size_t i = 0U; i < unique; i++) {
        uint8_t *dst = merged + 24U + i * 24U;
        memcpy(dst, entries[i].cdhash, 20U);
        dst[20] = entries[i].hash_type ? entries[i].hash_type : 2U;
        dst[21] = entries[i].flags;
        dst[22] = entries[i].constraint_category;
        dst[23] = 0U;
    }
    free(entries);
    *out_buf = merged;
    *out_len = total_len;
    if (out_entry_count) *out_entry_count = (uint32_t)unique;
    return true;
}

bool vphone_t8110_format_root_snapshot_name(
    const uint8_t *rh_buf,
    size_t rh_len,
    char *out_name,
    size_t out_cap) {
    static const char k_prefix[] = "com.apple.os.update-";
    static const char k_hex[] = "0123456789ABCDEF";
    if (!rh_buf || !out_name || rh_len < 16U || rh_len > 0x10000U) return false;
    uint32_t hash_len = 0U;
    memcpy(&hash_len, rh_buf + 12U, sizeof(hash_len));
    if (hash_len == 0U || hash_len > 64U || 16U + (size_t)hash_len > rh_len) return false;
    const size_t prefix_len = sizeof(k_prefix) - 1U;
    const size_t need = prefix_len + (size_t)hash_len * 2U + 1U;
    if (need > out_cap) return false;
    memcpy(out_name, k_prefix, prefix_len);
    size_t n = prefix_len;
    for (uint32_t i = 0U; i < hash_len; i++) {
        out_name[n++] = k_hex[rh_buf[16U + i] >> 4];
        out_name[n++] = k_hex[rh_buf[16U + i] & 0xfU];
    }
    out_name[n] = '\0';
    return true;
}

static vphone_dt_node_t *dt_direct_child(vphone_dt_node_t *parent, const char *target_name) {
    if (!parent || !target_name) return NULL;
    for (uint32_t idx = 0U;; idx++) {
        const vphone_dt_node_t *ch = vphone_dt_child_at(parent, idx);
        if (!ch) break;
        uint32_t len = 0U;
        const uint8_t *nm = vphone_dt_prop(ch, "name", &len);
        if (nm && len > 0U && strncmp((const char *)nm, target_name, len) == 0 &&
            (strlen(target_name) == len || nm[strlen(target_name)] == '\0')) {
            return (vphone_dt_node_t *)(uintptr_t)ch;
        }
    }
    return NULL;
}

static bool dt_prop_equals_str(const vphone_dt_node_t *node, const char *prop_name, const char *expected) {
    uint32_t len = 0U;
    const uint8_t *val = vphone_dt_prop(node, prop_name, &len);
    if (!val || len == 0U) return false;
    size_t elen = strlen(expected);
    if (elen > len) return false;
    return memcmp(val, expected, elen) == 0 && (elen == len || val[elen] == '\0');
}

static bool find_macho_entry_segment_end(const uint8_t *raw, size_t len, uint64_t virt_base,
                                         uint64_t entry_va, uint64_t *out_seg_end_off) {
    if (!raw || len < sizeof(struct mach_header_64) || entry_va < virt_base || !out_seg_end_off) {
        return false;
    }
    const struct mach_header_64 *mh = (const struct mach_header_64 *)raw;
    if (mh->magic != MH_MAGIC_64) return false;
    const uint64_t entry_off = entry_va - virt_base;
    size_t off = sizeof(struct mach_header_64);
    for (uint32_t i = 0U; i < mh->ncmds && off + sizeof(struct load_command) <= len; i++) {
        const struct load_command *lc = (const struct load_command *)(raw + off);
        if (lc->cmdsize < sizeof(struct load_command) || off + lc->cmdsize > len) break;
        if (lc->cmd == LC_SEGMENT_64 && lc->cmdsize >= sizeof(struct segment_command_64)) {
            const struct segment_command_64 *sc = (const struct segment_command_64 *)lc;
            uint64_t span = VPHONE_ALIGN16K(sc->filesize > sc->vmsize ? sc->filesize : sc->vmsize);
            if ((sc->initprot & VM_PROT_EXECUTE) != 0 &&
                entry_off >= sc->fileoff &&
                entry_off < sc->fileoff + span) {
                *out_seg_end_off = sc->fileoff + span;
                return true;
            }
        }
        off += lc->cmdsize;
    }
    return false;
}

static void chrp_put_partition(uint8_t *bank, size_t offset, uint8_t sig, size_t length, const char *name) {
    uint16_t blocks = (uint16_t)(length / 16U);
    bank[offset] = sig;
    bank[offset + 2U] = (uint8_t)(blocks & 0xffU);
    bank[offset + 3U] = (uint8_t)(blocks >> 8);
    for (size_t i = 0U; i < 12U && name[i] != '\0'; i++) {
        bank[offset + 4U + i] = (uint8_t)name[i];
    }
    uint32_t sum = 0U;
    for (size_t i = 0U; i < 16U; i++) {
        if (i != 1U) sum += (uint32_t)bank[offset + i];
    }
    while (sum > 0xffU) {
        sum = (sum >> 8) + (sum & 0xffU);
    }
    bank[offset + 1U] = (uint8_t)sum;
}

bool vphone_t8110_build_empty_chrp_bank(uint8_t *out_buf, size_t size) {
    if (!out_buf || size < 0x40U || (size & 0xfU) != 0U) return false;
    memset(out_buf, 0, size);
    chrp_put_partition(out_buf, 0x00U, 0x5aU, 0x20U, "nvram");
    chrp_put_partition(out_buf, 0x20U, 0x71U, size - 0x20U, "common");
    put_le32(out_buf + 0x14U, 1U);
    uint32_t s1 = 1U, s2 = 0U;
    for (size_t i = 0x14U; i < size; i++) {
        s1 = (s1 + (uint32_t)out_buf[i]) % 65521U;
        s2 = (s2 + s1) % 65521U;
    }
    put_le32(out_buf + 0x10U, (s2 << 16) | s1);
    return true;
}

/* ==================== Dynamic SPTM Banked VBAR_EL1 Reader Discovery ==================== */

uint64_t vphone_t8110_find_sptm_read_vbar_va(
    const uint8_t *ram,
    uint64_t ram_base,
    uint64_t ram_size,
    uint64_t monitor_base_pa,
    uint64_t monitor_va,
    uint64_t monitor_code_end_pa) {
    if (!ram || monitor_va == 0ULL || monitor_code_end_pa <= monitor_base_pa + 12ULL) return 0ULL;
    if (monitor_base_pa < ram_base || monitor_code_end_pa - ram_base > ram_size) return 0ULL;

    const uint64_t start = monitor_base_pa - ram_base;
    const uint64_t length = monitor_code_end_pa - monitor_base_pa;
    bool found = false;
    uint64_t match_off = 0ULL;

    for (uint64_t off = 0ULL; off + 12ULL <= length; off += 4ULL) {
        uint32_t w0 = 0U, w1 = 0U, w2 = 0U;
        memcpy(&w0, ram + start + off, 4U);
        if (w0 != 0xd503245fU) continue; /* bti c */
        memcpy(&w1, ram + start + off + 4ULL, 4U);
        memcpy(&w2, ram + start + off + 8ULL, 4U);
        if (w1 == 0xd538c000U && w2 == 0xd65f03c0U) { /* mrs x0, VBAR_EL1; ret */
            if (found) return 0ULL; /* Require unique match */
            found = true;
            match_off = off + 4ULL;
        }
    }
    return found ? (monitor_va + match_off) : 0ULL;
}

uint64_t vphone_t8110_find_sptm_write_vbar_va(
    const uint8_t *ram,
    uint64_t ram_base,
    uint64_t ram_size,
    uint64_t monitor_base_pa,
    uint64_t monitor_va,
    uint64_t monitor_code_end_pa) {
    if (!ram || monitor_va == 0ULL || monitor_code_end_pa <= monitor_base_pa + 12ULL) return 0ULL;
    if (monitor_base_pa < ram_base || monitor_code_end_pa - ram_base > ram_size) return 0ULL;

    const uint64_t start = monitor_base_pa - ram_base;
    const uint64_t length = monitor_code_end_pa - monitor_base_pa;
    bool found = false;
    uint64_t match_off = 0ULL;

    for (uint64_t off = 0ULL; off + 12ULL <= length; off += 4ULL) {
        uint32_t w0 = 0U, w1 = 0U, w2 = 0U;
        memcpy(&w0, ram + start + off, 4U);
        if (w0 != 0xd503245fU) continue; /* bti c */
        memcpy(&w1, ram + start + off + 4ULL, 4U);
        memcpy(&w2, ram + start + off + 8ULL, 4U);
        if (w1 == 0xd518c000U && w2 == 0xd65f03c0U) { /* msr VBAR_EL1, x0; ret */
            if (found) return 0ULL; /* Require unique match */
            found = true;
            match_off = off + 4ULL;
        }
    }
    return found ? (monitor_va + match_off) : 0ULL;
}

uint64_t vphone_t8110_find_sptm_tlbi_va(
    const uint8_t *ram,
    uint64_t ram_base,
    uint64_t ram_size,
    uint64_t monitor_base_pa,
    uint64_t monitor_va,
    uint64_t monitor_code_end_pa) {
    if (!ram || monitor_va == 0ULL || monitor_code_end_pa <= monitor_base_pa + 16ULL) return 0ULL;
    if (monitor_base_pa < ram_base || monitor_code_end_pa - ram_base > ram_size) return 0ULL;

    const uint64_t start = monitor_base_pa - ram_base;
    const uint64_t length = monitor_code_end_pa - monitor_base_pa;
    bool found = false;
    uint64_t match_off = 0ULL;

    for (uint64_t off = 0ULL; off + 16ULL <= length; off += 4ULL) {
        uint32_t w0 = 0U, w1 = 0U, w2 = 0U, w3 = 0U;
        memcpy(&w0, ram + start + off, 4U);
        if (w0 != 0xd508871fU) continue; /* tlbi vmalle1 */
        memcpy(&w1, ram + start + off + 4ULL, 4U);
        memcpy(&w2, ram + start + off + 8ULL, 4U);
        memcpy(&w3, ram + start + off + 12ULL, 4U);
        if (w1 == 0xd5033f9fU && w2 == 0xd5033fdfU && w3 == 0xd65f03c0U) {
            /* dsb sy; isb; ret */
            if (found) return 0ULL; /* Require unique match */
            found = true;
            match_off = off;
        }
    }
    return found ? (monitor_va + match_off) : 0ULL;
}

uint64_t vphone_t8110_find_sptm_secondary_entry_pa(
    const uint8_t *ram,
    uint64_t ram_base,
    uint64_t ram_size,
    uint64_t monitor_base_pa,
    uint64_t monitor_code_end_pa) {
    if (!ram || monitor_code_end_pa <= monitor_base_pa + 16ULL) return 0ULL;
    if (monitor_base_pa < ram_base || monitor_code_end_pa - ram_base > ram_size) return 0ULL;

    const uint64_t start = monitor_base_pa - ram_base;
    const uint64_t length = monitor_code_end_pa - monitor_base_pa;
    bool found = false;
    uint64_t match_off = 0ULL;

    for (uint64_t off = 0ULL; off + 16ULL <= length; off += 4ULL) {
        uint32_t w0 = 0U, w1 = 0U, w2 = 0U, w3 = 0U;
        memcpy(&w0, ram + start + off, 4U);
        if (w0 != 0xaa1f03fbU) continue; /* mov x27, xzr */
        memcpy(&w1, ram + start + off + 4ULL, 4U);
        memcpy(&w2, ram + start + off + 8ULL, 4U);
        memcpy(&w3, ram + start + off + 12ULL, 4U);
        if (w1 == 0xd510109fU && w2 == 0xd5034fdfU && w3 == 0xd53800afU) {
            /* msr OSLAR_EL1, xzr; msr DAIFSet, #0xf; mrs x15, MPIDR_EL1 */
            if (found) return 0ULL; /* Require unique match */
            found = true;
            match_off = off;
        }
    }
    return found ? (monitor_base_pa + match_off) : 0ULL;
}

/* ==================== Firmware Staging (24A437 D16AP) ==================== */

typedef struct {
    const char    *name;
    const uint8_t *src;
    size_t         src_len;
    uint64_t       file_off;
    uint64_t       span;
    bool           is_exec;
    bool           is_sptm;
} staged_part_t;

bool vphone_t8110_boot_stage_firmware_ex(
    vphone_t8110_ram_t *ram,
    const char *fw_dir,
    const vphone_t8110_boot_options_t *opts_or_null,
    vphone_t8110_boot_layout_t *out_layout,
    char *err_buf,
    size_t err_cap) {
    if (!ram || !fw_dir || !fw_dir[0] || !out_layout) {
        boot_set_err(err_buf, err_cap, "invalid arguments to vphone_t8110_boot_stage_firmware_ex");
        return false;
    }
    memset(out_layout, 0, sizeof(*out_layout));

    const vphone_t8110_boot_options_t empty_opts = {0};
    const vphone_t8110_boot_options_t *opts = opts_or_null ? opts_or_null : &empty_opts;
    const char *command_line_or_null = opts->command_line;
    if (opts->rootfs) {
        if (opts->ramdisk_bytes || opts->ramdisk_len || (opts->ramdisk_path && opts->ramdisk_path[0]) ||
            opts->extra_tc_entries || opts->extra_tc_entry_count) {
            boot_set_err(err_buf, err_cap, "T8110 rootfs cannot use a RAMDisk or extra CDHashes");
            return false;
        }
        if (!command_line_or_null || !*command_line_or_null) command_line_or_null = VPHONE_T8110_ROOTFS_BOOT_ARGS;
    }

    uint8_t *ram_bytes = vphone_t8110_ram_bytes(ram);
    const uint64_t base = vphone_t8110_ram_base(ram);
    const uint64_t total_bytes = vphone_t8110_ram_size(ram);
    const uint64_t page = VPHONE_T8110_SHADOW_PAGE_SIZE;
    const uint64_t shadow_bytes = opts->rootfs ? VPHONE_T8110_ROOTFS_SHADOW_BYTES :
        (total_bytes >= (512ULL << 20) ? VPHONE_T8110_SHADOW_ARENA_SIZE_LARGE : VPHONE_T8110_SHADOW_ARENA_SIZE);
    const uint64_t carveout_bytes = VPHONE_T8110_UAT_CARVEOUT_SIZE;
    const uint64_t vram_bytes = (total_bytes >= (512ULL << 20)) ? (32ULL << 20) : 0ULL;

    if (!ram_bytes || total_bytes <= (64ULL << 20) + shadow_bytes + carveout_bytes + vram_bytes ||
        (total_bytes & (page - 1ULL)) != 0ULL) {
        boot_set_err(err_buf, err_cap, "T8110 direct boot requires >= 128 MiB 16 KiB-aligned guest DRAM");
        return false;
    }

    const uint64_t dram_bytes = total_bytes - shadow_bytes - carveout_bytes - vram_bytes;
    const uint64_t shadow_arena_base = base + dram_bytes;
    const uint64_t uat_carveout_base = base + dram_bytes + shadow_bytes;
    const uint64_t vram_carveout_base = uat_carveout_base + carveout_bytes;
    const uint64_t va_base = VPHONE_T8110_D16_VA_BASE;

    static const char *const k_sptm_paths[] = {
        "Firmware/sptm.t8110.release.im4p",
        "sptm.t8110.release.im4p",
        "sptm.im4p",
        NULL,
    };
    static const char *const k_txm_paths[] = {
        "Firmware/txm.iphoneos.release.im4p",
        "txm.iphoneos.release.im4p",
        "txm.im4p",
        NULL,
    };
    static const char *const k_kc_paths[] = {
        "kernelcache.release.iphone14",
        "kernelcache.im4p",
        "kernelcache",
        NULL,
    };
    static const char *const k_dt_paths[] = {
        "Firmware/all_flash/DeviceTree.d16ap.im4p",
        "DeviceTree.d16ap.im4p",
        "DeviceTree.im4p",
        NULL,
    };

    char p_sptm[1024], p_txm[1024], p_kc[1024], p_tc[1024], p_dt[1024];
    if (!resolve_first_existing(fw_dir, k_sptm_paths, p_sptm, sizeof(p_sptm))) {
        boot_set_err(err_buf, err_cap, "missing D16AP SPTM firmware (Firmware/sptm.t8110.release.im4p)");
        return false;
    }
    if (!resolve_first_existing(fw_dir, k_txm_paths, p_txm, sizeof(p_txm))) {
        boot_set_err(err_buf, err_cap, "missing D16AP TXM firmware (Firmware/txm.iphoneos.release.im4p)");
        return false;
    }
    if (!resolve_first_existing(fw_dir, k_kc_paths, p_kc, sizeof(p_kc))) {
        boot_set_err(err_buf, err_cap, "missing D16AP KernelCache (kernelcache.release.iphone14)");
        return false;
    }
    /* The combined cache already contains the OS and Cryptex records. Keep its
     * original UUID and constraints, independent of Firmware directory order. */
    const char *cache_path = p_tc;
    if (opts->rootfs) {
        static const char *const names[] = { "all_volumes.trustcache.raw", NULL };
        if (opts->extra_trustcache_path && *opts->extra_trustcache_path) {
            cache_path = opts->extra_trustcache_path;
        } else if (!resolve_first_existing(fw_dir, names, p_tc, sizeof(p_tc))) {
            boot_set_err(err_buf, err_cap, "missing T8110 all_volumes.trustcache.raw");
            return false;
        }
    } else if (!resolve_trustcache_path(fw_dir, p_tc, sizeof(p_tc))) {
        boot_set_err(err_buf, err_cap, "missing D16AP StaticTrustCache (.trustcache)");
        return false;
    }
    if (!resolve_first_existing(fw_dir, k_dt_paths, p_dt, sizeof(p_dt))) {
        boot_set_err(err_buf, err_cap, "missing D16AP DeviceTree (Firmware/all_flash/DeviceTree.d16ap.im4p)");
        return false;
    }

    uint8_t *sptm_buf = NULL, *txm_buf = NULL, *kc_buf = NULL, *tc_buf = NULL, *dt_buf = NULL;
    uint8_t *extra_tc_buf = NULL, *rd_buf = NULL, *rh_buf = NULL;
    size_t sptm_len = 0U, txm_len = 0U, kc_len = 0U, tc_len = 0U, dt_len = 0U;
    size_t extra_tc_len = 0U, rd_len = 0U, rh_len = 0U;
    const uint8_t *rd_src = NULL;
    uint32_t tc_entry_count = 0U;
    vphone_dt_node_t *dt_root = NULL;
    bool ok = false;

    sptm_buf = vphone_fw_load_raw_or_im4p(p_sptm, &sptm_len);
    txm_buf  = vphone_fw_load_raw_or_im4p(p_txm,  &txm_len);
    kc_buf   = vphone_fw_load_raw_or_im4p(p_kc,   &kc_len);
    tc_buf   = vphone_fw_load_raw_or_im4p(cache_path, &tc_len);
    dt_buf   = vphone_fw_load_raw_or_im4p(p_dt,   &dt_len);
    if (!sptm_buf || !txm_buf || !kc_buf || !tc_buf || !dt_buf ||
        !sptm_len || !txm_len || !kc_len || !tc_len || !dt_len) {
        boot_set_err(err_buf, err_cap, "failed to decode one or more D16AP IM4P firmware images");
        goto done;
    }

    if (tc_len >= 24U) {
        memcpy(&tc_entry_count, tc_buf + 20U, sizeof(tc_entry_count));
    }

    if (opts->rootfs) {
        uint32_t version = 0U;
        if (tc_len >= 24U) memcpy(&version, tc_buf, sizeof(version));
        if (version != 2U || tc_entry_count == 0U || tc_len != 24U + (size_t)tc_entry_count * 24U) {
            boot_set_err(err_buf, err_cap, "invalid T8110 rootfs TrustCache v2 length or entry count");
            goto done;
        }
        for (size_t i = 1; i < tc_entry_count; i++) {
            if (memcmp(tc_buf + i * 24U, tc_buf + (i + 1U) * 24U, 20U) >= 0) {
                boot_set_err(err_buf, err_cap, "T8110 rootfs TrustCache requires sorted unique CDHashes");
                goto done;
            }
        }
    } else if (opts->extra_trustcache_path && opts->extra_trustcache_path[0]) {
        extra_tc_buf = vphone_fw_load_raw_or_im4p(opts->extra_trustcache_path, &extra_tc_len);
        if (!extra_tc_buf || extra_tc_len < 24U) {
            boot_set_err(err_buf, err_cap, "failed to load extra TrustCache image");
            goto done;
        }
    }
    if ((extra_tc_buf && extra_tc_len > 0U) ||
        (opts->extra_tc_entries && opts->extra_tc_entry_count > 0U)) {
        uint8_t *merged_tc = NULL;
        size_t merged_len = 0U;
        if (!vphone_t8110_merge_trustcache_v2(tc_buf, tc_len,
                                              extra_tc_buf, extra_tc_len,
                                              opts->extra_tc_entries, opts->extra_tc_entry_count,
                                              &merged_tc, &merged_len, &tc_entry_count)) {
            boot_set_err(err_buf, err_cap, "failed to merge extra entries into TrustCache v2");
            goto done;
        }
        free(tc_buf);
        tc_buf = merged_tc;
        tc_len = merged_len;
    }

    if (opts->ramdisk_bytes && opts->ramdisk_len > 0U) {
        rd_src = opts->ramdisk_bytes;
        rd_len = opts->ramdisk_len;
    } else if (opts->ramdisk_path && opts->ramdisk_path[0]) {
        rd_buf = vphone_fw_load_raw_or_im4p(opts->ramdisk_path, &rd_len);
        if (!rd_buf || rd_len == 0U) {
            boot_set_err(err_buf, err_cap, "failed to load D16AP RAMDisk image");
            goto done;
        }
        rd_src = rd_buf;
    }

    if (opts->root_hash_path && opts->root_hash_path[0]) {
        rh_buf = vphone_fw_load_raw_or_im4p(opts->root_hash_path, &rh_len);
        if (!rh_buf || rh_len < 16U) {
            boot_set_err(err_buf, err_cap, "failed to load SSV root_hash image");
            goto done;
        }
    } else {
        static const char *const k_rh_names[] = { "root_hash.raw", "root_hash.im4p", "root_hash.img4", NULL };
        char p_rh[1024];
        if (resolve_first_existing(fw_dir, k_rh_names, p_rh, sizeof(p_rh))) {
            rh_buf = vphone_fw_load_raw_or_im4p(p_rh, &rh_len);
        }
    }

    if (opts->rootfs) {
        uint32_t header[4] = {0};
        if (rh_buf && rh_len == 208U) memcpy(header, rh_buf, sizeof(header));
        if (header[0] != 2U || header[2] != 1U || header[3] != 32U) {
            boot_set_err(err_buf, err_cap, "expected a 208-byte T8110 rootfs v2 SSV root_hash with 32-byte digests");
            goto done;
        }
    }

    vphone_macho_layout_t sm, tm, km;
    if (!vphone_fw_parse_macho(sptm_buf, sptm_len, &sm) ||
        !vphone_fw_parse_macho(txm_buf,  txm_len,  &tm) ||
        !vphone_fw_parse_macho(kc_buf,   kc_len,   &km)) {
        boot_set_err(err_buf, err_cap, "failed to parse D16AP SPTM/TXM/BootKC Mach-O headers");
        goto done;
    }
    if (sm.entry_va < sm.virt_base || tm.entry_va < tm.virt_base || km.entry_va < km.virt_base) {
        boot_set_err(err_buf, err_cap, "invalid Mach-O entry virtual address");
        goto done;
    }

    uint64_t sptm_entry_seg_end_off = 0ULL;
    if (!find_macho_entry_segment_end(sptm_buf, sptm_len, sm.virt_base, sm.entry_va, &sptm_entry_seg_end_off)) {
        sptm_entry_seg_end_off = sm.rx_off + sm.rx_sz;
    }

    const uint64_t dt_slot = VPHONE_ALIGN16K((uint64_t)dt_len + 2ULL * page);
    const uint64_t tc_raw_len = 8ULL + (uint64_t)tc_len;
    const uint64_t tc_slot = VPHONE_ALIGN16K(tc_raw_len);
    const uint64_t rd_slot = (rd_src && rd_len > 0U) ? VPHONE_ALIGN16K((uint64_t)rd_len) : 0ULL;
    const uint64_t sepfw_slot = 4ULL * page; /* 64 KiB SPTM-owned guest DRAM slot for /chosen/memory-map/SEPFW */

    const staged_part_t parts[] = {
        { "TXM-ro",     txm_buf,  txm_len,  tm.ro_off, tm.ro_sz, false, false },
        { "TXM-rx",     txm_buf,  txm_len,  tm.rx_off, tm.rx_sz, true,  false },
        { "TXM-bx",     txm_buf,  txm_len,  tm.bx_off, tm.bx_sz, true,  false },
        { "TrustCache", tc_buf,   tc_len,   0ULL,      tc_slot,  false, false },
        { "BootKC-rx",  kc_buf,   kc_len,   km.rx_off, km.rx_sz, true,  false },
        { "BootKC-bx",  kc_buf,   kc_len,   km.bx_off, km.bx_sz, true,  false },
        { "BootKC-ro",  kc_buf,   kc_len,   km.ro_off, km.ro_sz, false, false },
        { "BootKC-rs",  kc_buf,   kc_len,   km.rs_off, km.rs_sz, false, false },
        { "DeviceTree", NULL,     0U,       0ULL,      dt_slot,  false, false },
        { "SPTM-ro",    sptm_buf, sptm_len, sm.ro_off, sm.ro_sz, false, true  },
        { "SPTM-rx",    sptm_buf, sptm_len, sm.rx_off, sm.rx_sz, true,  true  },
        { "SPTM-rw",    sptm_buf, sptm_len, sm.rw_off, sm.rw_sz, false, true  },
        { "SPTM-le",    sptm_buf, sptm_len, sm.le_off, sm.le_sz, false, true  },
        { "TXM-rw",     txm_buf,  txm_len,  tm.rw_off, tm.rw_sz, false, false },
        { "TXM-le",     txm_buf,  txm_len,  tm.le_off, tm.le_sz, false, false },
        { "BootKC-rw",  kc_buf,   kc_len,   km.rw_off, km.rw_sz, false, false },
        { "BootKC-le",  kc_buf,   kc_len,   km.le_off, km.le_sz, false, false },
        { "SEPFW",      NULL,     0U,       0ULL,      sepfw_slot, false, false },
        { "RAMDisk",    rd_src,   rd_len,   0ULL,      rd_slot,  false, false },
    };

    uint64_t cursor = base + 0x4000000ULL;
    uint64_t dt_pa = 0ULL;
    uint64_t rd_pa = 0ULL;
    uint64_t monitor_base_pa = 0ULL;
    uint32_t dt_region_idx = UINT32_MAX;

    for (size_t i = 0U; i < sizeof(parts) / sizeof(parts[0]); i++) {
        const staged_part_t *p = &parts[i];
        if (p->span == 0ULL) continue;
        if ((p->span & (page - 1ULL)) != 0ULL || cursor + p->span > base + dram_bytes ||
            out_layout->region_count >= VPHONE_T8110_BOOT_MAX_REGIONS - 1U) {
            boot_set_err(err_buf, err_cap, "staged D16AP firmware region out of guest DRAM bounds");
            goto done;
        }
        uint8_t *dst = ram_bytes + (cursor - base);
        memset(dst, 0, (size_t)p->span);
        uint64_t payload_written = 0ULL;

        if (strcmp(p->name, "TrustCache") == 0) {
            put_le32(dst + 0U, 1U);
            put_le32(dst + 4U, 8U);
            memcpy(dst + 8U, tc_buf, tc_len);
            payload_written = tc_raw_len;
        } else if (strcmp(p->name, "DeviceTree") == 0) {
            dt_pa = cursor;
            dt_region_idx = out_layout->region_count;
        } else if (strcmp(p->name, "SEPFW") == 0) {
            payload_written = p->span;
        } else if (strcmp(p->name, "RAMDisk") == 0) {
            rd_pa = cursor;
            memcpy(dst, rd_src, rd_len);
            payload_written = (uint64_t)rd_len;
        } else {
            if (p->file_off >= (uint64_t)p->src_len) {
                boot_set_err(err_buf, err_cap, "Mach-O segment offset exceeds decoded image size");
                goto done;
            }
            uint64_t avail = (uint64_t)p->src_len - p->file_off;
            uint64_t copy_n = (avail < p->span) ? avail : p->span;
            memcpy(dst, p->src + p->file_off, (size_t)copy_n);
            payload_written = copy_n;
            if (p->is_exec) {
                sys_icache_invalidate(dst, (size_t)p->span);
            }
            if (strcmp(p->name, "SPTM-ro") == 0) {
                monitor_base_pa = cursor;
            }
            if (p->is_sptm) {
                if (monitor_base_pa == 0ULL || (cursor - monitor_base_pa) != p->file_off) {
                    boot_set_err(err_buf, err_cap, "non-linear SPTM segment placement");
                    goto done;
                }
            }
        }

        vphone_t8110_boot_region_t *reg = &out_layout->regions[out_layout->region_count++];
        snprintf(reg->name, sizeof(reg->name), "%s", p->name);
        reg->pa = cursor;
        reg->length = p->span;
        reg->payload_bytes = payload_written;
        cursor += p->span;
    }

    if (dt_pa == 0ULL || monitor_base_pa == 0ULL || cursor + page > base + dram_bytes) {
        boot_set_err(err_buf, err_cap, "incomplete D16AP staged regions or BootArgs overflow");
        goto done;
    }

    const uint64_t boot_args_pa = cursor;
    memset(ram_bytes + (boot_args_pa - base), 0, (size_t)page);
    {
        vphone_t8110_boot_region_t *reg = &out_layout->regions[out_layout->region_count++];
        snprintf(reg->name, sizeof(reg->name), "%s", "BootArgs");
        reg->pa = boot_args_pa;
        reg->length = page;
        reg->payload_bytes = page;
    }
    cursor += page;
    const uint64_t top_of_k = cursor;

    /* Zero shadow arena, UAT tables, and VRAM while preserving:
     *   - PplB microPPL handoff page [uat_carveout_base + 0x48000, +0x4c000) when already
     *     initialized by live unmodified armfw_g14p.im4p (iopMagic == 0x4B1D000000000002ULL),
     *   - the 2 MiB iop-gfx-nub preloaded armfw_g14p.im4p region at [+0x100000, +0x300000). */
    memset(ram_bytes + (shadow_arena_base - base), 0, (size_t)(shadow_bytes + 0x48000ULL));
    uint64_t pplb_iop_magic = 0ULL;
    memcpy(&pplb_iop_magic, ram_bytes + (uat_carveout_base + 0x48008ULL - base), sizeof(pplb_iop_magic));
    if (pplb_iop_magic != 0x4B1D000000000002ULL) {
        memset(ram_bytes + (uat_carveout_base + 0x48000ULL - base), 0, 0x4000U);
    }
    memset(ram_bytes + (uat_carveout_base + 0x4c000ULL - base), 0, (size_t)(0x100000ULL - 0x4c000ULL));
    if (carveout_bytes + vram_bytes > 0x300000ULL) {
        memset(ram_bytes + (uat_carveout_base + 0x300000ULL - base), 0,
               (size_t)(carveout_bytes + vram_bytes - 0x300000ULL));
    }

    /* Mutate D16AP DeviceTree with iBoot handoff properties, UAT carveouts & DART IDs. */
    dt_root = vphone_dt_parse(dt_buf, dt_len);
    if (!dt_root) {
        boot_set_err(err_buf, err_cap, "failed to parse D16AP DeviceTree");
        goto done;
    }

    vphone_dt_node_t *memory_n = dt_direct_child(dt_root, "memory");
    vphone_dt_node_t *chosen_n = dt_direct_child(dt_root, "chosen");
    vphone_dt_node_t *mmap_n   = dt_direct_child(chosen_n, "memory-map");
    vphone_dt_node_t *arm_io_n = dt_direct_child(dt_root, "arm-io");
    vphone_dt_node_t *sgx_n    = dt_direct_child(arm_io_n, "sgx");
    if (!memory_n || !chosen_n || !mmap_n || !arm_io_n || !sgx_n) {
        boot_set_err(err_buf, err_cap, "D16AP DeviceTree missing required /memory, /chosen, /chosen/memory-map, or /arm-io/sgx");
        goto done;
    }

    vphone_dt_set_range(memory_n, "reg", base, dram_bytes);
    if (vram_bytes > 0ULL) {
        vphone_dt_node_t *vram_n = dt_direct_child(dt_root, "vram");
        if (vram_n) {
            vphone_dt_set_range(vram_n, "reg", vram_carveout_base, vram_bytes);
        }
    }

    const uint32_t board_id = 0x08U;
    const uint32_t chip_id  = 0x8110U;
    const uint32_t ctrr_off = 0U;
    vphone_dt_set_prop(chosen_n, "board-id", &board_id, sizeof(board_id));
    vphone_dt_set_prop(chosen_n, "chip-id", &chip_id, sizeof(chip_id));
    vphone_dt_set_prop(chosen_n, "dram-base", &base, sizeof(base));
    vphone_dt_set_prop(chosen_n, "dram-size", &dram_bytes, sizeof(dram_bytes));
    vphone_dt_set_prop(chosen_n, "kernel-ctrr-to-be-enabled", &ctrr_off, sizeof(ctrr_off));

    for (uint32_t i = 0U; i < out_layout->region_count; i++) {
        uint64_t map_len = (strcmp(out_layout->regions[i].name, "RAMDisk") == 0)
            ? out_layout->regions[i].payload_bytes
            : out_layout->regions[i].length;
        vphone_dt_set_range(mmap_n, out_layout->regions[i].name,
                            out_layout->regions[i].pa, map_len);
    }
    if (rd_pa == 0ULL) {
        vphone_dt_remove_prop(mmap_n, "RAMDisk");
    }
    bool root_hash_ok = false;
    if (rh_buf && rh_len >= 16U) {
        char snap_name[160];
        if (vphone_t8110_format_root_snapshot_name(rh_buf, rh_len, snap_name, sizeof(snap_name))) {
            vphone_dt_set_prop(chosen_n, "system-volume-auth-blob", rh_buf, (uint32_t)rh_len);
            vphone_dt_set_prop(chosen_n, "root-snapshot-name", snap_name, (uint32_t)(strlen(snap_name) + 1U));
            root_hash_ok = true;
        }
    }
    if (opts->rootfs && !root_hash_ok) {
        boot_set_err(err_buf, err_cap, "missing or malformed T8110 rootfs SSV root_hash");
        goto done;
    }
    vphone_dt_set_range(mmap_n, "BootKC-entry", km.entry_va, 0ULL);
    vphone_dt_set_range(mmap_n, "BootKC-virt",  km.virt_base, 0ULL);
    vphone_dt_set_range(mmap_n, "TXM-entry",    tm.entry_va, 0ULL);
    vphone_dt_set_range(mmap_n, "TXM-virt",     tm.virt_base, 0ULL);
    vphone_dt_set_range(mmap_n, "slide",        0ULL, 0ULL);

    static const char *const k_absent_regions[] = {
        "CL4-rx", "CL4-ro", "CL4-rw", "CL4-le", "CL4-dummypage", "CL4-entry", "CL4-virt",
        "AuxKC-ro", "AuxKC-rx", "AuxKC-rw", "AuxKC-le",
    };
    for (size_t i = 0U; i < sizeof(k_absent_regions) / sizeof(k_absent_regions[0]); i++) {
        vphone_dt_set_range(mmap_n, k_absent_regions[i], UINT64_MAX, 0ULL);
    }

    /* 24A437 SPTM uat_bootstrap_parse_dt expects 4 page-aligned UAT carveouts outside [dram-base, dram-base+dram-size). */
    const struct { const char *key; uint64_t val; } k_uat_props[] = {
        { "gfx-shared-region-base",    uat_carveout_base },
        { "gfx-shared-region-size",    0x40000ULL },
        { "gfx-shared-l2-region-base", uat_carveout_base + 0x40000ULL },
        { "gfx-shared-l2-region-size", 0x4000ULL },
        { "gpu-region-base",           uat_carveout_base + 0x44000ULL },
        { "gpu-region-size",           0x4000ULL },
        { "gfx-handoff-base",          uat_carveout_base + 0x48000ULL },
        { "gfx-handoff-size",          0x4000ULL },
    };
    for (size_t i = 0U; i < sizeof(k_uat_props) / sizeof(k_uat_props[0]); i++) {
        vphone_dt_set_prop(sgx_n, k_uat_props[i].key, &k_uat_props[i].val, sizeof(uint64_t));
    }
    /* Populate iBoot GPU DVFS tables (/arm-io/sgx/perf-states, perf-states-sram, perf-state-count,
     * gpu-num-perf-states) with the real T8110 7-state curve (P0 = 0 Hz idle + P1..P6 = 389..1338 MHz).
     * Having P0 = 0 Hz and >= 2 active P-states (max_pstate > min_pstate) guarantees unmodified
     * armfw_g14p's DVFS frequency and power-scale tables have non-zero spans and terminate cleanly. */
    {
        static const uint32_t k_t8110_gpu_freqs_hz[7] = {
            0U, 389000000U, 538000000U, 725000000U, 922000000U, 1140000000U, 1338000000U
        };
        static const uint32_t k_t8110_gpu_volts_mv[7] = {
            0U, 630U, 670U, 720U, 790U, 880U, 970U
        };
        static const uint32_t k_t8110_gpu_sram_mv[7] = {
            0U, 750U, 750U, 780U, 820U, 880U, 970U
        };
        uint32_t ps_table[32];
        uint32_t ps_sram[32];
        memset(ps_table, 0, sizeof(ps_table));
        memset(ps_sram, 0, sizeof(ps_sram));
        for (uint32_t i = 0U; i < 7U; i++) {
            ps_table[i * 2U + 0U] = k_t8110_gpu_freqs_hz[i];
            ps_table[i * 2U + 1U] = k_t8110_gpu_volts_mv[i];
            ps_sram[i * 2U + 0U]  = k_t8110_gpu_freqs_hz[i];
            ps_sram[i * 2U + 1U]  = k_t8110_gpu_sram_mv[i];
        }
        /* AGX adds +1 to gpu-num-perf-states for P0 (0 Hz idle), so 6 active states -> 7 total entries. */
        const uint32_t gpu_num_ps = 6U;
        const uint32_t ps_count = 7U;
        vphone_dt_set_prop(sgx_n, "gpu-num-perf-states", &gpu_num_ps, sizeof(gpu_num_ps));
        vphone_dt_set_prop(sgx_n, "perf-state-count", &ps_count, sizeof(ps_count));
        vphone_dt_set_prop(sgx_n, "perf-states", ps_table, (uint32_t)sizeof(ps_table));
        vphone_dt_set_prop(sgx_n, "perf-states-sram", ps_sram, (uint32_t)sizeof(ps_sram));
    }

    /* Populate unique u32 dart-id (< 0x100) on every /arm-io/dart-* node (`compatible == "dart,t8110"`). */
    uint32_t next_dart_id = 0U;
    for (uint32_t idx = 0U;; idx++) {
        const vphone_dt_node_t *ch = vphone_dt_child_at(arm_io_n, idx);
        if (!ch) break;
        if (dt_prop_equals_str(ch, "compatible", "dart,t8110")) {
            vphone_dt_set_prop((vphone_dt_node_t *)(uintptr_t)ch, "dart-id", &next_dart_id, sizeof(next_dart_id));
            next_dart_id++;
        }
    }
    /* Keep XNU mapper-dcp shared-memory DVAs (>= 0x8_0200_0000) strictly disjoint from
     * unmodified iphone14d1ydcp.im4p's private firmware+heap region (0x8_0000_0000..0x8_0156_0000)
     * inside --dcp-worker's isolated Hypervisor VM. */
    vphone_dt_node_t *dart_dcp_n = dt_direct_child(arm_io_n, "dart-dcp");
    if (dart_dcp_n) {
        const uint64_t dcp_vm_base = 0x802000000ULL;
        const uint64_t dcp_vm_size = 0x7fdff0000ULL;
        vphone_dt_set_prop(dart_dcp_n, "vm-base", &dcp_vm_base, sizeof(dcp_vm_base));
        vphone_dt_set_prop(dart_dcp_n, "vm-size", &dcp_vm_size, sizeof(dcp_vm_size));
    }

    /* Mark /cpus/cpu0 state = "running" and populate iBoot 24 MHz clock frequencies (iBoot 0x3ad20..0x3ae28). */
    vphone_dt_node_t *cpus_n = dt_direct_child(dt_root, "cpus");
    vphone_dt_node_t *cpu0_n = dt_direct_child(cpus_n, "cpu0");
    if (cpu0_n) {
        static const char k_running[] = "running";
        vphone_dt_set_prop(cpu0_n, "state", k_running, (uint32_t)sizeof(k_running));
        const uint64_t freq64 = VPHONE_T8110_TIMEBASE_HZ;
        static const char *const k_cpu_freqs[] = {
            "clock-frequency",
            "memory-frequency",
            "bus-frequency",
            "peripheral-frequency",
            "fixed-frequency",
            "timebase-frequency",
        };
        for (size_t i = 0U; i < sizeof(k_cpu_freqs) / sizeof(k_cpu_freqs[0]); i++) {
            vphone_dt_set_prop(cpu0_n, k_cpu_freqs[i], &freq64, sizeof(freq64));
        }
    }
    {
        const uint32_t freq32 = (uint32_t)VPHONE_T8110_TIMEBASE_HZ;
        vphone_dt_set_prop(dt_root, "clock-frequency", &freq32, sizeof(freq32));
        vphone_dt_set_prop(arm_io_n, "usbphy-frequency", &freq32, sizeof(freq32));
    }

    /* Populate /arm-io/aic/aic-iack-offset = 0x8000 (u64) per iBoot 0x3aef8 & AppleInterruptControllerV2::start. */
    vphone_dt_node_t *aic_n = dt_direct_child(arm_io_n, "aic");
    if (aic_n) {
        const uint64_t iack_off = VPHONE_T8110_AIC2_IACK_OFFSET;
        vphone_dt_set_prop(aic_n, "aic-iack-offset", &iack_off, sizeof(iack_off));
    }

    /* Mark /arm-io/ans/iop-ans-nub as "running" + "pre-loaded" with its carved-out firmware region
     * (RTBuddy::start 0x9f20848/0x9f20850 & 0x9f284e4/0x9f28534) matching iBoot pre-booted ANS2 handoff. */
    vphone_dt_node_t *ans_n = dt_direct_child(arm_io_n, "ans");
    vphone_dt_node_t *ans_nub = dt_direct_child(ans_n, "iop-ans-nub");
    if (ans_nub) {
        const uint64_t ans_reg_base = uat_carveout_base + 0x50000ULL;
        const uint64_t ans_reg_size = 0x10000ULL;
        vphone_dt_set_prop(ans_nub, "running", "", 0U);
        vphone_dt_set_prop(ans_nub, "pre-loaded", "", 0U);
        vphone_dt_set_prop(ans_nub, "region-base", &ans_reg_base, sizeof(ans_reg_base));
        vphone_dt_set_prop(ans_nub, "region-size", &ans_reg_size, sizeof(ans_reg_size));
    }
    /* Mark /arm-io/gfx-asc/iop-gfx-nub as "pre-loaded" with its carved-out firmware region
     * so AGXFirmwareKextRTBuddy::bootFirmware takes the iBoot-preloaded path cleanly. */
    vphone_dt_node_t *gfx_asc_n = dt_direct_child(arm_io_n, "gfx-asc");
    vphone_dt_node_t *gfx_nub = dt_direct_child(gfx_asc_n, "iop-gfx-nub");
    if (gfx_nub) {
        const uint64_t gfx_reg_base = uat_carveout_base + 0x100000ULL;
        const uint64_t gfx_reg_size = 0x200000ULL;
        vphone_dt_set_prop(gfx_nub, "running", "", 0U);
        vphone_dt_set_prop(gfx_nub, "pre-loaded", "", 0U);
        vphone_dt_set_prop(gfx_nub, "region-base", &gfx_reg_base, sizeof(gfx_reg_base));
        vphone_dt_set_prop(gfx_nub, "region-size", &gfx_reg_size, sizeof(gfx_reg_size));
    }
    /* Mark /arm-io/smc/iop-smc-nub as "running" + "pre-loaded"=1 so RTBuddy(SMC) and
     * AppleSMCKeysEndpoint perform the minimal RTKit ep 0x20 + SRAM key handshake. */
    vphone_dt_node_t *smc_n = dt_direct_child(arm_io_n, "smc");
    vphone_dt_node_t *smc_nub = dt_direct_child(smc_n, "iop-smc-nub");
    if (smc_nub) {
        const uint32_t preloaded_one = 1U;
        vphone_dt_set_prop(smc_nub, "running", "", 0U);
        vphone_dt_set_prop(smc_nub, "pre-loaded", &preloaded_one, sizeof(preloaded_one));
    }
    /* Mark /arm-io/dcp/iop-dcp-nub as "running" + "pre-loaded"=1 with its carved-out region
     * (removing "quiesced") so RTBuddy(DCP), AppleDCPExpert, and AppleDCPLinkServiceSoC
     * connect to the DCP coprocessor (DCPEndpoint24 / ep 0x37). */
    vphone_dt_node_t *dcp_n = dt_direct_child(arm_io_n, "dcp");
    vphone_dt_node_t *dcp_nub = dt_direct_child(dcp_n, "iop-dcp-nub");
    if (dcp_nub) {
        const uint32_t preloaded_one = 1U;
        const uint64_t dcp_reg_base = uat_carveout_base + 0x70000ULL;
        const uint64_t dcp_reg_size = 0x10000ULL;
        vphone_dt_remove_prop(dcp_nub, "quiesced");
        vphone_dt_set_prop(dcp_nub, "running", "", 0U);
        vphone_dt_set_prop(dcp_nub, "pre-loaded", &preloaded_one, sizeof(preloaded_one));
        vphone_dt_set_prop(dcp_nub, "region-base", &dcp_reg_base, sizeof(dcp_reg_base));
        vphone_dt_set_prop(dcp_nub, "region-size", &dcp_reg_size, sizeof(dcp_reg_size));
    }
    /* Mark /arm-io/sep/iop-sep-nub as "sepfw-loaded" + "sepfw-booted" (backed by SPTM-owned
     * /chosen/memory-map/SEPFW in guest DRAM) so AppleSEPManager::_setPowerState(0->2) runs
     * _bootSEP and completes the Shmbuf -> SEP resumed (0x6c) -> EP0 OS_ACTIVE (0x10) handshake. */
    vphone_dt_node_t *sep_n = dt_direct_child(arm_io_n, "sep");
    vphone_dt_node_t *sep_nub = dt_direct_child(sep_n, "iop-sep-nub");
    if (sep_nub) {
        vphone_dt_set_prop(sep_nub, "sepfw-loaded", "", 0U);
        vphone_dt_set_prop(sep_nub, "sepfw-booted", "", 0U);
    }

    /* Populate missing /arm-io/pmgr/voltage-states%u for each 28-byte entry in perf-domains
     * (ApplePMGR::initDriver @ 0xfffffff008f32cc4..0x3258 expects voltage-states%u with
     * enough states to cover every device's req_state index in /arm-io/pmgr/devices, max 2). */
    vphone_dt_node_t *pmgr_n = dt_direct_child(arm_io_n, "pmgr");
    if (pmgr_n) {
        uint32_t pd_len = 0U;
        const uint8_t *pd = vphone_dt_prop(pmgr_n, "perf-domains", &pd_len);
        if (pd && pd_len >= 28U && (pd_len % 28U) == 0U) {
            uint8_t *pd_copy = (uint8_t *)malloc(pd_len);
            if (pd_copy) {
                memcpy(pd_copy, pd, pd_len);
                static const uint32_t k_default_vs_states[8] = {
                    600000000U,  700U,
                    900000000U,  800U,
                    1200000000U, 900U,
                    1500000000U, 1000U,
                };
                static const uint8_t k_zero8[8] = {0};
                for (uint32_t off = 0U; off + 28U <= pd_len; off += 28U) {
                    uint8_t vs_idx = pd_copy[off];
                    char prop_name[32];
                    snprintf(prop_name, sizeof(prop_name), "voltage-states%u", (unsigned)vs_idx);
                    uint32_t existing_len = 0U;
                    const uint8_t *existing = vphone_dt_prop(pmgr_n, prop_name, &existing_len);
                    if (existing == NULL ||
                        (existing_len == 8U && memcmp(existing, k_zero8, sizeof(k_zero8)) == 0)) {
                        vphone_dt_set_prop(pmgr_n, prop_name, k_default_vs_states, (uint32_t)sizeof(k_default_vs_states));
                    }
                }
                /* Also populate /arm-io/pmgr/voltage-states9 (ANE) if it is an all-zero placeholder. */
                {
                    uint32_t vs9_len = 0U;
                    const uint8_t *vs9 = vphone_dt_prop(pmgr_n, "voltage-states9", &vs9_len);
                    if (vs9 == NULL || (vs9_len == 8U && memcmp(vs9, k_zero8, sizeof(k_zero8)) == 0)) {
                        vphone_dt_set_prop(pmgr_n, "voltage-states9", k_default_vs_states,
                                           (uint32_t)sizeof(k_default_vs_states));
                    }
                }
                free(pd_copy);
            }
        }
    }

    /* Seed /chosen/random-seed (256 B deterministic SplitMix64) for SPTM sptm_args + XNU PE_get_random_seed. */
    {
        uint64_t state = 0xd16a24a437000001ULL;
        uint8_t seed[256];
        for (size_t i = 0U; i < 32U; i++) {
            state += 0x9e3779b97f4a7c15ULL;
            uint64_t z = state;
            z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9ULL;
            z = (z ^ (z >> 27)) * 0x94d049bb133111ebULL;
            z ^= (z >> 31);
            put_le64(seed + i * 8U, z);
        }
        vphone_dt_set_prop(chosen_n, "random-seed", seed, (uint32_t)sizeof(seed));
    }

    /* Seed valid CHRP v1 NVRAM bank into /chosen/nvram-proxy-data + nvram-bank-{size,count} for IODTNVRAM. */
    {
        uint32_t proxy_len = 0U;
        if (vphone_dt_prop(chosen_n, "nvram-proxy-data", &proxy_len) != NULL &&
            proxy_len >= 0x40U && (proxy_len & 0xfU) == 0U) {
            uint8_t *chrp = (uint8_t *)malloc(proxy_len);
            if (!chrp || !vphone_t8110_build_empty_chrp_bank(chrp, proxy_len)) {
                free(chrp);
                boot_set_err(err_buf, err_cap, "failed to construct CHRP v1 NVRAM bank");
                goto done;
            }
            const uint32_t bank_count = 1U;
            vphone_dt_set_prop(chosen_n, "nvram-proxy-data", chrp, proxy_len);
            vphone_dt_set_prop(chosen_n, "nvram-bank-size", &proxy_len, sizeof(proxy_len));
            vphone_dt_set_prop(chosen_n, "nvram-bank-count", &bank_count, sizeof(bank_count));
            free(chrp);
        }
    }

    const size_t dt_need = vphone_dt_serialize(dt_root, NULL);
    if (dt_need == 0U || dt_need > (size_t)dt_slot) {
        boot_set_err(err_buf, err_cap, "serialized D16AP DeviceTree exceeded reserved slot");
        goto done;
    }
    const size_t dt_written = vphone_dt_serialize(dt_root, ram_bytes + (dt_pa - base));
    if (dt_written != dt_need) {
        boot_set_err(err_buf, err_cap, "inconsistent D16AP DeviceTree serialization length");
        goto done;
    }
    if (dt_region_idx < out_layout->region_count) {
        out_layout->regions[dt_region_idx].payload_bytes = (uint64_t)dt_written;
    }

    /* Populate ARM64 boot_args (revision 2 / version 2). */
    uint8_t *ba = ram_bytes + (boot_args_pa - base);
    put_le16(ba + 0x00U, 2U);
    put_le16(ba + 0x02U, 2U);
    put_le64(ba + 0x08U, va_base);
    put_le64(ba + 0x10U, base);
    put_le64(ba + 0x18U, dram_bytes);
    put_le64(ba + 0x20U, top_of_k);
    put_le64(ba + 0x60U, va_base + (dt_pa - base));
    put_le32(ba + 0x68U, (uint32_t)dt_written);
    const char *eff_cmdline = (command_line_or_null != NULL) ? command_line_or_null : VPHONE_T8110_DEFAULT_BOOT_ARGS;
    if (eff_cmdline[0] != '\0') {
        size_t clen = strlen(eff_cmdline);
        if (clen > 0x25fU) clen = 0x25fU;
        memcpy(ba + 0x6cU, eff_cmdline, clen);
        ba[0x6cU + clen] = '\0';
    }
    put_le64(ba + 0x478U, dram_bytes);

    const uint64_t entry_pa = monitor_base_pa + (sm.entry_va - sm.virt_base);
    const uint64_t monitor_code_end_pa = monitor_base_pa + sptm_entry_seg_end_off;
    const uint64_t monitor_va = va_base + (monitor_base_pa - base);
    const uint64_t read_vbar_va = vphone_t8110_find_sptm_read_vbar_va(
        ram_bytes, base, total_bytes, monitor_base_pa, monitor_va, monitor_code_end_pa);
    const uint64_t write_vbar_va = vphone_t8110_find_sptm_write_vbar_va(
        ram_bytes, base, total_bytes, monitor_base_pa, monitor_va, monitor_code_end_pa);
    const uint64_t tlbi_va = vphone_t8110_find_sptm_tlbi_va(
        ram_bytes, base, total_bytes, monitor_base_pa, monitor_va, monitor_code_end_pa);
    const uint64_t secondary_entry_pa = vphone_t8110_find_sptm_secondary_entry_pa(
        ram_bytes, base, total_bytes, monitor_base_pa, monitor_code_end_pa);

    out_layout->ram_base = base;
    out_layout->ram_total_bytes = total_bytes;
    out_layout->dram_guest_bytes = dram_bytes;
    out_layout->va_base = va_base;
    out_layout->entry_pa = entry_pa;
    out_layout->boot_args_pa = boot_args_pa;
    out_layout->top_of_kernel_pa = top_of_k;
    out_layout->monitor_base_pa = monitor_base_pa;
    out_layout->monitor_code_end_pa = monitor_code_end_pa;
    out_layout->monitor_va = monitor_va;
    out_layout->dt_pa = dt_pa;
    out_layout->dt_slot_size = dt_slot;
    out_layout->dt_bytes = (uint64_t)dt_written;
    out_layout->shadow_arena_base = shadow_arena_base;
    out_layout->shadow_arena_size = shadow_bytes;
    out_layout->uat_carveout_base = uat_carveout_base;
    out_layout->uat_carveout_size = carveout_bytes;
    out_layout->sptm_read_vbar_va = read_vbar_va;
    out_layout->sptm_write_vbar_va = write_vbar_va;
    out_layout->sptm_tlbi_va = tlbi_va;
    uint64_t ctrr_lo = 0ULL, ctrr_hi_end = 0ULL;
    for (uint32_t i = 0U; i < out_layout->region_count; i++) {
        const vphone_t8110_boot_region_t *r = &out_layout->regions[i];
        if (strcmp(r->name, "BootKC-rx") == 0 || strcmp(r->name, "BootKC-bx") == 0 ||
            strcmp(r->name, "BootKC-ro") == 0 || strcmp(r->name, "BootKC-rs") == 0) {
            if (ctrr_lo == 0ULL || r->pa < ctrr_lo) ctrr_lo = r->pa;
            if (r->pa + r->length > ctrr_hi_end) ctrr_hi_end = r->pa + r->length;
        }
    }
    out_layout->sptm_secondary_entry_pa = secondary_entry_pa;
    out_layout->ramdisk_pa = rd_pa;
    out_layout->ramdisk_size = (rd_pa != 0ULL) ? (uint64_t)rd_len : 0ULL;
    out_layout->ctrr_a_lower_pa = ctrr_lo;
    out_layout->ctrr_a_upper_pa = (ctrr_hi_end > ctrr_lo + 0x1000ULL) ? (ctrr_hi_end - 0x1000ULL) : 0ULL;
    out_layout->trustcache_entries = tc_entry_count;
    out_layout->root_hash_present = root_hash_ok;
    out_layout->dart_count = next_dart_id;

    ok = true;

done:
    vphone_dt_free(dt_root);
    free(sptm_buf);
    free(txm_buf);
    free(kc_buf);
    free(tc_buf);
    free(extra_tc_buf);
    free(rd_buf);
    free(rh_buf);
    free(dt_buf);
    return ok;
}

bool vphone_t8110_boot_stage_firmware(
    vphone_t8110_ram_t *ram,
    const char *fw_dir,
    const char *command_line_or_null,
    vphone_t8110_boot_layout_t *out_layout,
    char *err_buf,
    size_t err_cap) {
    vphone_t8110_boot_options_t opts = {
        .command_line = command_line_or_null,
    };
    return vphone_t8110_boot_stage_firmware_ex(ram, fw_dir, &opts, out_layout, err_buf, err_cap);
}

/* ==================== 4-Bit SPRR Shadow Stage-1 PT Synthesizer ==================== */

/* XNU uses both members of an ASID pair when switching between EL0 and
 * EL1. Reserve both in the same permission bank. SPTM can write a process
 * TTBR0 directly during context switches, so keep the first 32 guest ASIDs
 * clear of shadow allocations for early boot. */
enum { ASID_GL1 = 32, ASID_EL1_RO = 112, ASID_EL1_RW = 208, ASID_LIMIT = 256 };

bool vphone_t8110_ap_shadow_init(vphone_t8110_ap_shadow_t *sh, uint64_t arena_base, uint64_t arena_size) {
    if (!sh) return false;
    const uint64_t page = VPHONE_T8110_SHADOW_PAGE_SIZE;
    if ((arena_base & (page - 1ULL)) != 0ULL ||
        arena_size < 16ULL * page ||
        (arena_size & (page - 1ULL)) != 0ULL ||
        arena_size > UINT64_MAX - arena_base) {
        return false;
    }
    memset(sh, 0, sizeof(*sh));
    sh->arena_base = arena_base;
    sh->arena_size = arena_size;
    sh->next_asid_gl1 = ASID_GL1;
    sh->next_asid_el1_ro = ASID_EL1_RO;
    sh->next_asid_el1_rw = ASID_EL1_RW;
    sh->bank_index = 0U;
    return true;
}

static uint64_t shadow_alloc_asid(vphone_t8110_ap_shadow_t *sh, uint64_t sprr1, bool guarded) {
    const bool mut = ((sprr1 >> 8) & 0xf) == 0xb;
    uint64_t *next = guarded ? &sh->next_asid_gl1 : mut ? &sh->next_asid_el1_rw : &sh->next_asid_el1_ro;
    const uint64_t first = guarded ? ASID_GL1 : mut ? ASID_EL1_RW : ASID_EL1_RO;
    const uint64_t end = guarded ? ASID_EL1_RO : mut ? ASID_LIMIT : ASID_EL1_RW;
    if (*next >= end) *next = first;
    uint64_t asid = *next;
    *next += guarded ? 1 : 2;
    if (*next + 16 >= end) sh->tlbi_needed = true;
    return asid;
}

typedef struct {
    uint64_t guest_pa;
    uint64_t shadow_pa;
    uint64_t leaves;
} shadow_inc_l3_t;

typedef struct {
    uint64_t guest_pa;
    uint64_t shadow_pa;
    uint64_t snap[VPHONE_T8110_SHADOW_PAGE_SIZE / sizeof(uint64_t)];
} shadow_inc_l2_t;

typedef struct {
    bool             valid;
    bool             clean;
    bool             guarded;
    uint64_t         guest_ttbr1;
    uint64_t         tcr;
    uint64_t         sprr0;
    uint64_t         sprr1;
    uint64_t         root_pa;
    uint64_t         ttbr1_pages;
    uint64_t         ttbr1_leaves;
    uint32_t         l1_count;
    uint64_t         l1_snap[VPHONE_T8110_SHADOW_PAGE_SIZE / sizeof(uint64_t)];
    uint32_t         l2_count;
    uint32_t         l2_cap;
    shadow_inc_l2_t *l2;
    uint32_t         l3_count;
    uint32_t         l3_cap;
    shadow_inc_l3_t *l3;
    uint8_t         *l3_snap_pool;
    uint64_t         last_ttbr0;
    uint64_t         last_t0_sprr0;
    uint64_t         last_t0_root_pa;
    uint64_t         last_t0_leaves;
    uint64_t         last_t0_pages;
    bool             t0_clean;
} shadow_inc_slot_t;

struct vphone_t8110_shadow_inc {
    shadow_inc_slot_t slots[3]; /* 0: normal EL1 RO, 1: normal EL1 RW (zalloc), 2: guarded GL1 */
};

void vphone_t8110_ap_shadow_enable_incremental(vphone_t8110_ap_shadow_t *sh) {
    if (!sh || sh->inc) return;
    if (sh->arena_size < 384ULL * VPHONE_T8110_SHADOW_PAGE_SIZE) return;
    sh->inc = (struct vphone_t8110_shadow_inc *)calloc(1U, sizeof(*sh->inc));
}

void vphone_t8110_ap_shadow_destroy(vphone_t8110_ap_shadow_t *sh) {
    if (!sh || !sh->inc) return;
    for (uint32_t i = 0U; i < 3U; i++) {
        free(sh->inc->slots[i].l2);
        free(sh->inc->slots[i].l3);
        free(sh->inc->slots[i].l3_snap_pool);
    }
    free(sh->inc);
    sh->inc = NULL;
}

void vphone_t8110_ap_shadow_reset_asids_after_tlbi(vphone_t8110_ap_shadow_t *sh, uint64_t active_gl1_asid) {
    if (!sh) return;
    sh->tlbi_needed = false;
    sh->next_asid_gl1 = ASID_GL1 + ((active_gl1_asid & 0xffULL) == ASID_GL1 ? 1 : 0);
    sh->next_asid_el1_ro = ASID_EL1_RO;
    sh->next_asid_el1_rw = ASID_EL1_RW;
    sh->bank_cache[0].valid = false;
    sh->bank_cache[1].valid = false;
    if (sh->inc) {
        for (uint32_t i = 0U; i < 3U; i++) {
            sh->inc->slots[i].clean = false;
            sh->inc->slots[i].t0_clean = false;
        }
    }
}

void vphone_t8110_ap_shadow_invalidate_cache(vphone_t8110_ap_shadow_t *sh) {
    if (!sh) return;
    sh->bank_cache[0].valid = false;
    sh->bank_cache[1].valid = false;
    if (sh->inc) {
        for (uint32_t i = 0U; i < 3U; i++) {
            sh->inc->slots[i].clean = false;
            sh->inc->slots[i].t0_clean = false;
        }
    }
}

uint32_t vphone_t8110_ap_shadow_sprr_index(uint64_t pte) {
    return (uint32_t)(((pte >> 4) & 0xcULL) | ((pte >> 53) & 0x3ULL));
}

bool vphone_t8110_ap_shadow_decode_sprr_perm(uint32_t n0, uint32_t n1, bool guarded, uint64_t *out_perm) {
    if (!out_perm) return false;
    if (n0 != 0U) {
        if (n0 == 0x7U || n0 == 0xdU) {
            *out_perm = (1ULL << 6) | (1ULL << 53); /* EL0 RWX, PXN=1 */
            return true;
        }
        if (guarded) {
            uint32_t p0 = ((n0 & 3U) != 0U) ? (n0 & 3U) : ((n0 >> 2) & 3U);
            if (p0 == 3U)      *out_perm = (1ULL << 6) | (1ULL << 54) | (1ULL << 53); /* GL0 RW, NX */
            else if (p0 == 1U) *out_perm = (3ULL << 6) | (1ULL << 53);                /* GL0 RX, PXN=1 */
            else               *out_perm = (3ULL << 6) | (1ULL << 54) | (1ULL << 53); /* GL0 RO, NX */
            return true;
        }
        /* Normal EL0: decode strictly bits [1:0] so GL0-only nibbles (bits [3:2]) never leak to EL0. */
        uint32_t el0_p = n0 & 3U;
        if (el0_p != 0U) {
            if (el0_p == 3U)      *out_perm = (1ULL << 6) | (1ULL << 54) | (1ULL << 53); /* EL0 RW, NX */
            else if (el0_p == 1U) *out_perm = (3ULL << 6) | (1ULL << 53);                /* EL0 RX, PXN=1 */
            else                  *out_perm = (3ULL << 6) | (1ULL << 54) | (1ULL << 53); /* EL0 RO, NX */
            return true;
        }
    }
    if (!guarded) {
        if (n1 == 7U) return false;
        if (n1 == 9U) {
            *out_perm = (2ULL << 6) | (1ULL << 54); /* EL1 RX (--x) */
            return true;
        }
        switch (n1 & 3U) {
        case 3U: *out_perm = (1ULL << 54) | (1ULL << 53); return true;               /* EL1 RW, NX */
        case 1U: *out_perm = (2ULL << 6) | (1ULL << 54); return true;                /* EL1 RX */
        case 2U: *out_perm = (2ULL << 6) | (1ULL << 54) | (1ULL << 53); return true; /* EL1 RO, NX */
        default: return false;
        }
    }
    if (n1 != 0U) {
        uint32_t hi1 = (n1 >> 2) & 3U;
        uint32_t lo1 = n1 & 3U;
        if ((hi1 == 3U && lo1 == 1U) || (hi1 == 1U && lo1 == 3U)) {
            *out_perm = (1ULL << 54); /* EL1 RWX */
            return true;
        }
        uint32_t p1 = (hi1 != 0U) ? hi1 : lo1;
        if (p1 == 3U)      *out_perm = (1ULL << 54) | (1ULL << 53);               /* EL1 RW, NX */
        else if (p1 == 1U) *out_perm = (2ULL << 6) | (1ULL << 54);                /* EL1 RX */
        else               *out_perm = (2ULL << 6) | (1ULL << 54) | (1ULL << 53); /* EL1 RO, NX */
        return true;
    }
    return false;
}

uint64_t vphone_t8110_ap_shadow_translate_leaf(uint64_t pte, uint64_t sprr0, uint64_t sprr1, bool guarded) {
    const uint32_t idx = vphone_t8110_ap_shadow_sprr_index(pte);
    const uint32_t n0 = (uint32_t)((sprr0 >> (idx * 4U)) & 0xfULL);
    const uint32_t n1 = (uint32_t)((sprr1 >> (idx * 4U)) & 0xfULL);
    uint64_t perm = 0ULL;
    if (!vphone_t8110_ap_shadow_decode_sprr_perm(n0, n1, guarded, &perm)) return 0ULL;
    return (pte & ~T8110_PERM_MASK) | perm | T8110_NON_GLOBAL_BIT;
}

static inline uint64_t t8110_ttbr_root_pa(uint64_t ttbr, uint32_t top_cnt) {
    uint64_t bytes = (uint64_t)top_cnt * 8ULL;
    if (bytes < 64ULL) bytes = 64ULL;
    return ttbr & 0x0000ffffffffffffULL & ~(bytes - 1ULL);
}

void vphone_t8110_ap_shadow_record_guest_roots(vphone_t8110_ap_shadow_t *sh, uint64_t ttbr0, uint64_t ttbr1) {
    if (!sh) return;
    if (!sh->active) {
        sh->guest_ttbr0 = ttbr0;
        sh->guest_ttbr1 = ttbr1;
    } else {
        const uint64_t ttbr1_pa = ttbr1 & T8110_PA_MASK;
        if (ttbr1_pa < sh->arena_base || ttbr1_pa >= sh->arena_base + sh->arena_size) {
            sh->guest_ttbr1 = ttbr1;
        }
        /* Preserve sub-page TTBR0 BADDR alignment (e.g. 2 KiB-aligned 128-entry L1 root for T0SZ=21). */
        const uint64_t ttbr0_pa = ttbr0 & 0x0000fffffffffffcULL;
        if ((ttbr0_pa < sh->arena_base || ttbr0_pa >= sh->arena_base + sh->arena_size) &&
            ttbr0_pa != (sh->guest_ttbr0 & 0x0000fffffffffffcULL)) {
            sh->guest_ttbr0 = ttbr0;
        }
    }
}

bool vphone_t8110_ap_shadow_deactivate(vphone_t8110_ap_shadow_t *sh, uint64_t *out_ttbr0, uint64_t *out_ttbr1) {
    if (!sh || !sh->active) return false;
    sh->active = false;
    if (out_ttbr0) *out_ttbr0 = sh->guest_ttbr0;
    if (out_ttbr1) *out_ttbr1 = sh->guest_ttbr1;
    return true;
}

static bool shadow_alloc_page(uint64_t bank_base, uint64_t bank_pages, uint64_t *used_pages,
                              const vphone_t8110_pt_ops_t *ops, uint64_t *out_pa) {
    if (*used_pages >= bank_pages) return false;
    const uint64_t pa = bank_base + (*used_pages) * VPHONE_T8110_SHADOW_PAGE_SIZE;
    (*used_pages)++;
    ops->write_zero_page(pa, ops->ctx);
    *out_pa = pa;
    return true;
}

bool vphone_t8110_ap_shadow_rebuild(
    vphone_t8110_ap_shadow_t *sh,
    uint64_t guest_ttbr0,
    uint64_t guest_ttbr1,
    uint64_t tcr,
    uint64_t sprr0,
    uint64_t sprr1,
    bool guarded,
    const vphone_t8110_pt_ops_t *ops,
    uint64_t *out_ttbr0,
    uint64_t *out_ttbr1) {
    if (!sh || !ops || !ops->read_u64 || !ops->write_zero_page || !ops->write_u64 || !out_ttbr0 || !out_ttbr1) {
        return false;
    }
    if (((tcr >> 30) & 3ULL) != 1ULL) return false; /* Require 16 KiB TG1 */
    const uint64_t t1sz = (tcr >> 16) & 0x3fULL;
    if (t1sz < 17ULL || t1sz > 28ULL) return false;
    const uint64_t root_pa = guest_ttbr1 & T8110_PA_MASK;
    if (root_pa == 0ULL) return false;

    const uint32_t l1_count = 1U << (uint32_t)(64ULL - t1sz - 36ULL);
    const uint64_t bank_pages = (sh->arena_size / VPHONE_T8110_SHADOW_PAGE_SIZE) / 2ULL;
    const uint64_t bank_base = sh->arena_base + (uint64_t)sh->bank_index * bank_pages * VPHONE_T8110_SHADOW_PAGE_SIZE;
    uint64_t used_pages = 0ULL;
    uint64_t leaves = 0ULL;

    uint64_t shadow_l1 = 0ULL;
    if (!shadow_alloc_page(bank_base, bank_pages, &used_pages, ops, &shadow_l1)) return false;

    for (uint32_t i1 = 0U; i1 < l1_count; i1++) {
        uint64_t l1_desc = 0ULL;
        if (!ops->read_u64(root_pa + (uint64_t)i1 * 8ULL, &l1_desc, ops->ctx) || (l1_desc & 3ULL) != 3ULL) {
            continue;
        }
        const uint64_t guest_l2 = l1_desc & T8110_PA_MASK;
        uint64_t shadow_l2 = 0ULL;
        if (!shadow_alloc_page(bank_base, bank_pages, &used_pages, ops, &shadow_l2)) return false;
        ops->write_u64(shadow_l1 + (uint64_t)i1 * 8ULL,
                       (l1_desc & ~T8110_PA_MASK & ~T8110_TABLE_ATTR_MASK) | shadow_l2 | 3ULL,
                       ops->ctx);

        for (uint32_t i2 = 0U; i2 < 2048U; i2++) {
            uint64_t l2_desc = 0ULL;
            if (!ops->read_u64(guest_l2 + (uint64_t)i2 * 8ULL, &l2_desc, ops->ctx) || (l2_desc & 1ULL) == 0ULL) {
                continue;
            }
            if ((l2_desc & 3ULL) == 1ULL) {
                uint64_t translated = vphone_t8110_ap_shadow_translate_leaf(l2_desc, sprr0, sprr1, guarded);
                ops->write_u64(shadow_l2 + (uint64_t)i2 * 8ULL, translated, ops->ctx);
                if (translated != 0ULL) leaves++;
                continue;
            }
            if ((l2_desc & 3ULL) != 3ULL) continue;

            const uint64_t guest_l3 = l2_desc & T8110_PA_MASK;
            uint64_t shadow_l3 = 0ULL;
            if (!shadow_alloc_page(bank_base, bank_pages, &used_pages, ops, &shadow_l3)) return false;
            ops->write_u64(shadow_l2 + (uint64_t)i2 * 8ULL,
                           (l2_desc & ~T8110_PA_MASK & ~T8110_TABLE_ATTR_MASK) | shadow_l3 | 3ULL,
                           ops->ctx);

            for (uint32_t i3 = 0U; i3 < 2048U; i3++) {
                uint64_t l3_desc = 0ULL;
                if (!ops->read_u64(guest_l3 + (uint64_t)i3 * 8ULL, &l3_desc, ops->ctx) || (l3_desc & 3ULL) != 3ULL) {
                    continue;
                }
                uint64_t translated = vphone_t8110_ap_shadow_translate_leaf(l3_desc, sprr0, sprr1, guarded);
                ops->write_u64(shadow_l3 + (uint64_t)i3 * 8ULL, translated, ops->ctx);
                if (translated != 0ULL) leaves++;
            }
        }
    }

    /* Walk TTBR0 (user space) into the same shadow bank when in normal EL1/EL0 and EPD0 == 0. */
    uint64_t shadow_t0_root = guest_ttbr0 & 0x0000ffffffffffffULL;
    uint64_t t0_leaves = 0ULL;
    if (!guarded && (tcr & (1ULL << 7)) == 0ULL && ((tcr >> 14) & 3ULL) == 2ULL) {
        const uint64_t t0sz = tcr & 0x3fULL;
        if (t0sz >= 16ULL && t0sz <= 38ULL) {
            const bool two_level = (t0sz >= 28ULL);
            const uint32_t top_cnt = two_level
                ? (1U << (uint32_t)(64ULL - t0sz - 25ULL))
                : (1U << (uint32_t)(64ULL - t0sz - 36ULL));
            const uint64_t t0_pa = t8110_ttbr_root_pa(guest_ttbr0, top_cnt);
            if (t0_pa != 0ULL) {
            bool has_any_t0 = false;
            for (uint32_t i = 0U; i < top_cnt; i++) {
                uint64_t d = 0ULL;
                if (ops->read_u64(t0_pa + (uint64_t)i * 8ULL, &d, ops->ctx) && (d & 1ULL) != 0ULL) {
                    has_any_t0 = true;
                    break;
                }
            }
            if (has_any_t0) {
                uint64_t s_root0 = 0ULL;
                if (!shadow_alloc_page(bank_base, bank_pages, &used_pages, ops, &s_root0)) return false;
                if (two_level) {
                    for (uint32_t i2 = 0U; i2 < top_cnt; i2++) {
                        uint64_t l2_desc = 0ULL;
                        if (!ops->read_u64(t0_pa + (uint64_t)i2 * 8ULL, &l2_desc, ops->ctx) || (l2_desc & 1ULL) == 0ULL) continue;
                        if ((l2_desc & 3ULL) == 1ULL) {
                            uint64_t tr = vphone_t8110_ap_shadow_translate_leaf(l2_desc, sprr0, sprr1, false);
                            ops->write_u64(s_root0 + (uint64_t)i2 * 8ULL, tr, ops->ctx);
                            if (tr != 0ULL) t0_leaves++;
                            continue;
                        }
                        if ((l2_desc & 3ULL) != 3ULL) continue;
                        const uint64_t g_l3 = l2_desc & T8110_PA_MASK;
                        uint64_t s_l3 = 0ULL;
                        if (!shadow_alloc_page(bank_base, bank_pages, &used_pages, ops, &s_l3)) return false;
                        ops->write_u64(s_root0 + (uint64_t)i2 * 8ULL,
                                       (l2_desc & ~T8110_PA_MASK & ~T8110_TABLE_ATTR_MASK) | s_l3 | 3ULL,
                                       ops->ctx);
                        for (uint32_t i3 = 0U; i3 < 2048U; i3++) {
                            uint64_t l3_desc = 0ULL;
                            if (!ops->read_u64(g_l3 + (uint64_t)i3 * 8ULL, &l3_desc, ops->ctx) || (l3_desc & 3ULL) != 3ULL) continue;
                            uint64_t tr = vphone_t8110_ap_shadow_translate_leaf(l3_desc, sprr0, sprr1, false);
                            ops->write_u64(s_l3 + (uint64_t)i3 * 8ULL, tr, ops->ctx);
                            if (tr != 0ULL) t0_leaves++;
                        }
                    }
                } else {
                    for (uint32_t i1 = 0U; i1 < top_cnt; i1++) {
                        uint64_t l1_desc = 0ULL;
                        if (!ops->read_u64(t0_pa + (uint64_t)i1 * 8ULL, &l1_desc, ops->ctx) || (l1_desc & 3ULL) != 3ULL) continue;
                        const uint64_t g_l2 = l1_desc & T8110_PA_MASK;
                        uint64_t s_l2 = 0ULL;
                        if (!shadow_alloc_page(bank_base, bank_pages, &used_pages, ops, &s_l2)) return false;
                        ops->write_u64(s_root0 + (uint64_t)i1 * 8ULL,
                                       (l1_desc & ~T8110_PA_MASK & ~T8110_TABLE_ATTR_MASK) | s_l2 | 3ULL,
                                       ops->ctx);
                        for (uint32_t i2 = 0U; i2 < 2048U; i2++) {
                            uint64_t l2_desc = 0ULL;
                            if (!ops->read_u64(g_l2 + (uint64_t)i2 * 8ULL, &l2_desc, ops->ctx) || (l2_desc & 1ULL) == 0ULL) continue;
                            if ((l2_desc & 3ULL) == 1ULL) {
                                uint64_t tr = vphone_t8110_ap_shadow_translate_leaf(l2_desc, sprr0, sprr1, false);
                                ops->write_u64(s_l2 + (uint64_t)i2 * 8ULL, tr, ops->ctx);
                                if (tr != 0ULL) t0_leaves++;
                                continue;
                            }
                            if ((l2_desc & 3ULL) != 3ULL) continue;
                            const uint64_t g_l3 = l2_desc & T8110_PA_MASK;
                            uint64_t s_l3 = 0ULL;
                            if (!shadow_alloc_page(bank_base, bank_pages, &used_pages, ops, &s_l3)) return false;
                            ops->write_u64(s_l2 + (uint64_t)i2 * 8ULL,
                                           (l2_desc & ~T8110_PA_MASK & ~T8110_TABLE_ATTR_MASK) | s_l3 | 3ULL,
                                           ops->ctx);
                            for (uint32_t i3 = 0U; i3 < 2048U; i3++) {
                                uint64_t l3_desc = 0ULL;
                                if (!ops->read_u64(g_l3 + (uint64_t)i3 * 8ULL, &l3_desc, ops->ctx) || (l3_desc & 3ULL) != 3ULL) continue;
                                uint64_t tr = vphone_t8110_ap_shadow_translate_leaf(l3_desc, sprr0, sprr1, false);
                                ops->write_u64(s_l3 + (uint64_t)i3 * 8ULL, tr, ops->ctx);
                                if (tr != 0ULL) t0_leaves++;
                            }
                        }
                    }
                }
                shadow_t0_root = s_root0;
            }
            }
        }
    }

    const uint64_t asid = shadow_alloc_asid(sh, sprr1, guarded);
    const uint32_t written_slot = sh->bank_index;
    sh->bank_index ^= 1U;
    sh->bank_cache[written_slot].valid = false;
    sh->guest_ttbr0 = guest_ttbr0;
    sh->guest_ttbr1 = guest_ttbr1;
    sh->active = true;
    sh->rebuilds++;
    sh->last_pages_used = used_pages;
    sh->last_leaf_count = leaves;
    sh->last_ttbr0_leaf_count = t0_leaves;
    if (t0_leaves > sh->max_ttbr0_leaf_count) sh->max_ttbr0_leaf_count = t0_leaves;

    const bool asid_in_ttbr1 = ((tcr >> 22) & 1ULL) != 0ULL;
    if (asid_in_ttbr1) {
        *out_ttbr0 = shadow_t0_root;
        *out_ttbr1 = (asid << 48) | shadow_l1;
    } else {
        *out_ttbr0 = (asid << 48) | shadow_t0_root;
        *out_ttbr1 = shadow_l1;
    }
    return true;
}

static inline __attribute__((always_inline)) bool shadow_direct_walk_l2_table(
    const uint64_t *restrict guest_l2,
    uint32_t l2_count,
    uint64_t *restrict shadow_l2,
    const uint64_t perms[16],
    uint8_t *ram,
    uint64_t ram_base,
    uint64_t ram_size,
    uint64_t bank_base,
    uint64_t bank_pages,
    uint64_t *restrict used_pages,
    uint64_t *restrict out_leaves) {
    const uint64_t page = VPHONE_T8110_SHADOW_PAGE_SIZE;
    const uint64_t inv_perm_mask = ~T8110_PERM_MASK;
    const uint64_t keep_table_mask = ~T8110_PA_MASK & ~T8110_TABLE_ATTR_MASK;
    uint64_t used = *used_pages;
    uint64_t leaves = *out_leaves;

    for (uint32_t i2 = 0U; i2 < l2_count; i2++) {
        uint64_t l2_desc = guest_l2[i2];
        uint64_t low2 = l2_desc & 3ULL;
        if (low2 == 0ULL) continue;
        if (low2 == 1ULL) {
            uint32_t idx = (uint32_t)(((l2_desc >> 4) & 0xcULL) | ((l2_desc >> 53) & 0x3ULL));
            uint64_t perm = perms[idx];
            if (perm != 0ULL) {
                shadow_l2[i2] = (l2_desc & inv_perm_mask) | perm;
                leaves++;
            }
            continue;
        }
        if (low2 != 3ULL) continue;
        uint64_t guest_l3_pa = l2_desc & T8110_PA_MASK;
        if (guest_l3_pa < ram_base || (guest_l3_pa & (page - 1ULL)) != 0ULL ||
            guest_l3_pa - ram_base > ram_size - page) continue;
        /* XNU preallocates L3 tables across the shared region. Unpopulated
         * tables have no translations. Revisit them on the next rebuild. */
        static const uint64_t empty_l3[2048] = {0};
        const uint64_t *restrict guest_l3 = (const uint64_t *)(const void *)(ram + (guest_l3_pa - ram_base));
        if (memcmp(guest_l3, empty_l3, sizeof(empty_l3)) == 0) continue;
        if (used >= bank_pages) {
            fprintf(stderr, "[T8110] shadow L3 capacity=%llu leaves=%llu index=%u\n", bank_pages, leaves, i2);
            *used_pages = used;
            *out_leaves = leaves;
            return false;
        }
        uint64_t shadow_l3_pa = bank_base + used * page;
        used++;
        uint64_t *restrict shadow_l3 = (uint64_t *)(void *)(ram + (shadow_l3_pa - ram_base));
        memset(shadow_l3, 0, (size_t)page);
        shadow_l2[i2] = (l2_desc & keep_table_mask) | shadow_l3_pa | 3ULL;

        for (uint32_t i3 = 0U; i3 < 2048U; i3 += 4U) {
            uint64_t d0 = guest_l3[i3 + 0U];
            uint64_t d1 = guest_l3[i3 + 1U];
            uint64_t d2 = guest_l3[i3 + 2U];
            uint64_t d3 = guest_l3[i3 + 3U];
            if ((d0 | d1 | d2 | d3) == 0ULL) continue;
            if ((d0 & 3ULL) == 3ULL) {
                uint64_t perm = perms[((d0 >> 4) & 0xcULL) | ((d0 >> 53) & 0x3ULL)];
                if (perm != 0ULL) { shadow_l3[i3 + 0U] = (d0 & inv_perm_mask) | perm; leaves++; }
            }
            if ((d1 & 3ULL) == 3ULL) {
                uint64_t perm = perms[((d1 >> 4) & 0xcULL) | ((d1 >> 53) & 0x3ULL)];
                if (perm != 0ULL) { shadow_l3[i3 + 1U] = (d1 & inv_perm_mask) | perm; leaves++; }
            }
            if ((d2 & 3ULL) == 3ULL) {
                uint64_t perm = perms[((d2 >> 4) & 0xcULL) | ((d2 >> 53) & 0x3ULL)];
                if (perm != 0ULL) { shadow_l3[i3 + 2U] = (d2 & inv_perm_mask) | perm; leaves++; }
            }
            if ((d3 & 3ULL) == 3ULL) {
                uint64_t perm = perms[((d3 >> 4) & 0xcULL) | ((d3 >> 53) & 0x3ULL)];
                if (perm != 0ULL) { shadow_l3[i3 + 3U] = (d3 & inv_perm_mask) | perm; leaves++; }
            }
        }
    }
    *used_pages = used;
    *out_leaves = leaves;
    return true;
}

static uint64_t shadow_direct_translate_l3_page(
    const uint64_t *restrict guest_l3,
    uint64_t *restrict shadow_l3,
    const uint64_t perms[16]) {
    const uint64_t inv_perm_mask = ~T8110_PERM_MASK;
    uint64_t leaves = 0ULL;
    memset(shadow_l3, 0, (size_t)VPHONE_T8110_SHADOW_PAGE_SIZE);
    for (uint32_t i3 = 0U; i3 < 2048U; i3 += 4U) {
        uint64_t d0 = guest_l3[i3 + 0U];
        uint64_t d1 = guest_l3[i3 + 1U];
        uint64_t d2 = guest_l3[i3 + 2U];
        uint64_t d3 = guest_l3[i3 + 3U];
        if ((d0 | d1 | d2 | d3) == 0ULL) continue;
        if ((d0 & 3ULL) == 3ULL) {
            uint64_t perm = perms[((d0 >> 4) & 0xcULL) | ((d0 >> 53) & 0x3ULL)];
            if (perm != 0ULL) { shadow_l3[i3 + 0U] = (d0 & inv_perm_mask) | perm; leaves++; }
        }
        if ((d1 & 3ULL) == 3ULL) {
            uint64_t perm = perms[((d1 >> 4) & 0xcULL) | ((d1 >> 53) & 0x3ULL)];
            if (perm != 0ULL) { shadow_l3[i3 + 1U] = (d1 & inv_perm_mask) | perm; leaves++; }
        }
        if ((d2 & 3ULL) == 3ULL) {
            uint64_t perm = perms[((d2 >> 4) & 0xcULL) | ((d2 >> 53) & 0x3ULL)];
            if (perm != 0ULL) { shadow_l3[i3 + 2U] = (d2 & inv_perm_mask) | perm; leaves++; }
        }
        if ((d3 & 3ULL) == 3ULL) {
            uint64_t perm = perms[((d3 >> 4) & 0xcULL) | ((d3 >> 53) & 0x3ULL)];
            if (perm != 0ULL) { shadow_l3[i3 + 3U] = (d3 & inv_perm_mask) | perm; leaves++; }
        }
    }
    return leaves;
}

static bool shadow_direct_build_ttbr0(
    uint64_t guest_ttbr0,
    uint64_t tcr,
    uint64_t sprr0,
    uint64_t sprr1,
    bool guarded,
    uint8_t *ram,
    uint64_t ram_base,
    uint64_t ram_size,
    uint64_t bank_base,
    uint64_t bank_pages,
    uint64_t *used_pages,
    uint64_t *out_root_pa,
    uint64_t *out_t0_leaves) {
    const uint64_t page = VPHONE_T8110_SHADOW_PAGE_SIZE;
    const uint64_t keep_table_mask = ~T8110_PA_MASK & ~T8110_TABLE_ATTR_MASK;
    uint64_t shadow_t0_root_pa = guest_ttbr0 & 0x0000ffffffffffffULL;
    uint64_t t0_leaves = 0ULL;

    if (!guarded && (tcr & (1ULL << 7)) == 0ULL && ((tcr >> 14) & 3ULL) == 2ULL) {
        const uint64_t t0sz = tcr & 0x3fULL;
        if (t0sz >= 16ULL && t0sz <= 38ULL) {
            const bool two_level = (t0sz >= 28ULL);
            const uint32_t top_cnt = two_level
                ? (1U << (uint32_t)(64ULL - t0sz - 25ULL))
                : (1U << (uint32_t)(64ULL - t0sz - 36ULL));
            const uint64_t top_bytes = (uint64_t)top_cnt * 8ULL;
            const uint64_t guest_t0_pa = t8110_ttbr_root_pa(guest_ttbr0, top_cnt);
            if (guest_t0_pa != 0ULL && guest_t0_pa >= ram_base &&
                guest_t0_pa - ram_base <= ram_size - top_bytes) {
                const uint64_t *guest_top = (const uint64_t *)(const void *)(ram + (guest_t0_pa - ram_base));
                bool has_any_t0 = false;
                for (uint32_t i = 0U; i < top_cnt; i++) {
                    if ((guest_top[i] & 1ULL) != 0ULL) {
                        has_any_t0 = true;
                        break;
                    }
                }
                if (has_any_t0) {
                    uint64_t perms0[16];
                    for (uint32_t idx = 0U; idx < 16U; idx++) {
                        uint32_t n0 = (uint32_t)((sprr0 >> (idx * 4U)) & 0xfULL);
                        uint32_t n1 = (uint32_t)((sprr1 >> (idx * 4U)) & 0xfULL);
                        uint64_t perm = 0ULL;
                        perms0[idx] = vphone_t8110_ap_shadow_decode_sprr_perm(n0, n1, false, &perm)
                            ? (perm | T8110_NON_GLOBAL_BIT) : 0ULL;
                    }
                    if (*used_pages >= bank_pages) return false;
                    uint64_t s_root0_pa = bank_base + (*used_pages) * page;
                    (*used_pages)++;
                    uint64_t *s_root0 = (uint64_t *)(void *)(ram + (s_root0_pa - ram_base));
                    memset(s_root0, 0, (size_t)page);

                    if (two_level) {
                        if (!shadow_direct_walk_l2_table(guest_top, top_cnt, s_root0, perms0,
                                                         ram, ram_base, ram_size,
                                                         bank_base, bank_pages, used_pages, &t0_leaves)) {
                            return false;
                        }
                    } else {
                        for (uint32_t i1 = 0U; i1 < top_cnt; i1++) {
                            uint64_t l1_desc = guest_top[i1];
                            if ((l1_desc & 3ULL) != 3ULL) continue;
                            uint64_t guest_l2_pa = l1_desc & T8110_PA_MASK;
                            if (guest_l2_pa < ram_base || (guest_l2_pa & (page - 1ULL)) != 0ULL ||
                                guest_l2_pa - ram_base > ram_size - page) continue;
                            if (*used_pages >= bank_pages) return false;
                            uint64_t shadow_l2_pa = bank_base + (*used_pages) * page;
                            (*used_pages)++;
                            uint64_t *shadow_l2 = (uint64_t *)(void *)(ram + (shadow_l2_pa - ram_base));
                            memset(shadow_l2, 0, (size_t)page);
                            s_root0[i1] = (l1_desc & keep_table_mask) | shadow_l2_pa | 3ULL;

                            const uint64_t *guest_l2 = (const uint64_t *)(const void *)(ram + (guest_l2_pa - ram_base));
                            if (!shadow_direct_walk_l2_table(guest_l2, 2048U, shadow_l2, perms0,
                                                             ram, ram_base, ram_size,
                                                             bank_base, bank_pages, used_pages, &t0_leaves)) {
                                return false;
                            }
                        }
                    }
                    shadow_t0_root_pa = s_root0_pa;
                }
            }
        }
    }
    *out_root_pa = shadow_t0_root_pa;
    *out_t0_leaves = t0_leaves;
    return true;
}

static bool shadow_inc_ensure_l2(shadow_inc_slot_t *slot, uint32_t need) {
    if (need <= slot->l2_cap) return true;
    uint32_t cap = slot->l2_cap ? slot->l2_cap * 2U : 4U;
    while (cap < need) cap *= 2U;
    shadow_inc_l2_t *n = (shadow_inc_l2_t *)realloc(slot->l2, (size_t)cap * sizeof(*n));
    if (!n) return false;
    slot->l2 = n;
    slot->l2_cap = cap;
    return true;
}

static bool shadow_inc_ensure_l3(shadow_inc_slot_t *slot, uint32_t need) {
    if (need <= slot->l3_cap) return true;
    uint32_t cap = slot->l3_cap ? slot->l3_cap * 2U : 64U;
    while (cap < need) cap *= 2U;
    shadow_inc_l3_t *n3 = (shadow_inc_l3_t *)realloc(slot->l3, (size_t)cap * sizeof(*n3));
    if (!n3) return false;
    slot->l3 = n3;
    uint8_t *np = (uint8_t *)realloc(slot->l3_snap_pool, (size_t)cap * VPHONE_T8110_SHADOW_PAGE_SIZE);
    if (!np) return false;
    slot->l3_snap_pool = np;
    slot->l3_cap = cap;
    return true;
}

/* 3-slot byte-exact incremental TTBR1 shadow rebuild using memcmp against per-slot L1/L2/L3
 * snapshots. Every byte of every guest PT page is verified before reusing its shadow L3 page,
 * guaranteeing bit-for-bit equivalence with a full rebuild while avoiding redundant re-translation
 * across high-frequency genter/gexit transitions. */
static bool shadow_direct_rebuild_incremental(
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
    uint64_t *out_ttbr1) {
    if (((tcr >> 30) & 3ULL) != 1ULL) return false;
    const uint64_t t1sz = (tcr >> 16) & 0x3fULL;
    if (t1sz < 17ULL || t1sz > 28ULL) return false;
    const uint64_t page = VPHONE_T8110_SHADOW_PAGE_SIZE;
    const uint64_t root_pa = guest_ttbr1 & T8110_PA_MASK;
    if (root_pa == 0ULL || root_pa < ram_base || root_pa - ram_base > ram_size - page) return false;

    const uint32_t slot_idx = guarded ? 2U : ((((sprr1 >> 8) & 0xfULL) == 0xbULL) ? 1U : 0U);
    shadow_inc_slot_t *slot = &sh->inc->slots[slot_idx];
    const uint64_t bank_pages = (sh->arena_size / page) / 3ULL;
    const uint64_t bank_base = sh->arena_base + (uint64_t)slot_idx * bank_pages * page;
    if (bank_pages < 64ULL || bank_base < ram_base || bank_base - ram_base > ram_size - bank_pages * page) {
        return false;
    }

    const uint64_t ttbr1_sprr0 = guarded ? sprr0 : 0ULL;
    const uint32_t l1_count = 1U << (uint32_t)(64ULL - t1sz - 36ULL);
    const uint8_t *guest_l1_bytes = ram + (root_pa - ram_base);

    const bool key_match = slot->valid &&
                           slot->guest_ttbr1 == guest_ttbr1 &&
                           slot->tcr == tcr &&
                           slot->sprr0 == ttbr1_sprr0 &&
                           slot->sprr1 == sprr1 &&
                           slot->guarded == guarded &&
                           slot->l1_count == l1_count;

    /* 1. Instant hit when cache has not been invalidated (e.g., zalloc_ro_mut SPRR toggle). */
    if (use_cache && key_match && slot->clean &&
        slot->t0_clean && slot->last_ttbr0 == guest_ttbr0 && slot->last_t0_sprr0 == sprr0) {
        const uint64_t asid = shadow_alloc_asid(sh, sprr1, guarded);
        sh->guest_ttbr0 = guest_ttbr0;
        sh->guest_ttbr1 = guest_ttbr1;
        sh->active = true;
        sh->cache_hits++;
        sh->last_pages_used = slot->ttbr1_pages + slot->last_t0_pages;
        sh->last_leaf_count = slot->ttbr1_leaves;
        sh->last_ttbr0_leaf_count = slot->last_t0_leaves;
        if (slot->last_t0_leaves > sh->max_ttbr0_leaf_count) sh->max_ttbr0_leaf_count = slot->last_t0_leaves;
        if (((tcr >> 22) & 1ULL) != 0ULL) {
            *out_ttbr0 = slot->last_t0_root_pa;
            *out_ttbr1 = (asid << 48) | slot->root_pa;
        } else {
            *out_ttbr0 = (asid << 48) | slot->last_t0_root_pa;
            *out_ttbr1 = slot->root_pa;
        }
        return true;
    }

    uint64_t perms[16];
    for (uint32_t idx = 0U; idx < 16U; idx++) {
        uint32_t n0 = (uint32_t)((ttbr1_sprr0 >> (idx * 4U)) & 0xfULL);
        uint32_t n1 = (uint32_t)((sprr1 >> (idx * 4U)) & 0xfULL);
        uint64_t perm = 0ULL;
        perms[idx] = vphone_t8110_ap_shadow_decode_sprr_perm(n0, n1, guarded, &perm)
            ? (perm | T8110_NON_GLOBAL_BIT) : 0ULL;
    }

    /* 2. Incremental byte-exact verification of L1 + L2 + L3 when slot matches. */
    bool inc_ok = false;
    bool any_l3_dirty = false;
    if (key_match && memcmp(guest_l1_bytes, slot->l1_snap, (size_t)l1_count * 8U) == 0) {
        bool l2_same = true;
        for (uint32_t j = 0U; j < slot->l2_count; j++) {
            const uint8_t *gl2 = ram + (slot->l2[j].guest_pa - ram_base);
            if (memcmp(gl2, slot->l2[j].snap, (size_t)page) != 0) {
                l2_same = false;
                break;
            }
        }
        if (l2_same) {
            for (uint32_t k = 0U; k < slot->l3_count; k++) {
                const uint8_t *gl3 = ram + (slot->l3[k].guest_pa - ram_base);
                uint8_t *snap = slot->l3_snap_pool + (size_t)k * (size_t)page;
                if (memcmp(gl3, snap, (size_t)page) != 0) {
                    memcpy(snap, gl3, (size_t)page);
                    uint64_t *sl3 = (uint64_t *)(void *)(ram + (slot->l3[k].shadow_pa - ram_base));
                    uint64_t new_leaves = shadow_direct_translate_l3_page(
                        (const uint64_t *)(const void *)snap, sl3, perms);
                    slot->ttbr1_leaves = slot->ttbr1_leaves - slot->l3[k].leaves + new_leaves;
                    slot->l3[k].leaves = new_leaves;
                    any_l3_dirty = true;
                }
            }
            slot->clean = true;
            inc_ok = true;
        }
    }

    /* 3. Cold build or L1/L2 structural change: rebuild slot's TTBR1 and capture snapshots. */
    if (!inc_ok) {
        const uint64_t inv_perm_mask = ~T8110_PERM_MASK;
        const uint64_t keep_table_mask = ~T8110_PA_MASK & ~T8110_TABLE_ATTR_MASK;
        uint64_t used_pages = 1ULL;
        uint64_t leaves = 0ULL;
        uint64_t shadow_l1_pa = bank_base;
        uint64_t *shadow_l1 = (uint64_t *)(void *)(ram + (shadow_l1_pa - ram_base));
        memset(shadow_l1, 0, (size_t)page);
        memcpy(slot->l1_snap, guest_l1_bytes, (size_t)l1_count * 8U);

        slot->l2_count = 0U;
        slot->l3_count = 0U;
        const uint64_t *guest_l1 = slot->l1_snap;

        for (uint32_t i1 = 0U; i1 < l1_count; i1++) {
            uint64_t l1_desc = guest_l1[i1];
            if ((l1_desc & 3ULL) != 3ULL) continue;
            uint64_t guest_l2_pa = l1_desc & T8110_PA_MASK;
            if (guest_l2_pa < ram_base || (guest_l2_pa & (page - 1ULL)) != 0ULL ||
                guest_l2_pa - ram_base > ram_size - page) continue;
            if (used_pages >= bank_pages || !shadow_inc_ensure_l2(slot, slot->l2_count + 1U)) {
                slot->valid = false;
                return false;
            }
            uint64_t shadow_l2_pa = bank_base + used_pages * page;
            used_pages++;
            uint64_t *shadow_l2 = (uint64_t *)(void *)(ram + (shadow_l2_pa - ram_base));
            memset(shadow_l2, 0, (size_t)page);
            shadow_l1[i1] = (l1_desc & keep_table_mask) | shadow_l2_pa | 3ULL;

            const uint8_t *gl2_bytes = ram + (guest_l2_pa - ram_base);
            shadow_inc_l2_t *l2e = &slot->l2[slot->l2_count++];
            l2e->guest_pa = guest_l2_pa;
            l2e->shadow_pa = shadow_l2_pa;
            memcpy(l2e->snap, gl2_bytes, (size_t)page);

            const uint64_t *guest_l2 = l2e->snap;
            for (uint32_t i2 = 0U; i2 < 2048U; i2++) {
                uint64_t l2_desc = guest_l2[i2];
                uint64_t low2 = l2_desc & 3ULL;
                if (low2 == 0ULL) continue;
                if (low2 == 1ULL) {
                    uint32_t idx = (uint32_t)(((l2_desc >> 4) & 0xcULL) | ((l2_desc >> 53) & 0x3ULL));
                    uint64_t perm = perms[idx];
                    if (perm != 0ULL) {
                        shadow_l2[i2] = (l2_desc & inv_perm_mask) | perm;
                        leaves++;
                    }
                    continue;
                }
                if (low2 != 3ULL) continue;
                uint64_t guest_l3_pa = l2_desc & T8110_PA_MASK;
                if (guest_l3_pa < ram_base || (guest_l3_pa & (page - 1ULL)) != 0ULL ||
                    guest_l3_pa - ram_base > ram_size - page) continue;
                if (used_pages >= bank_pages || !shadow_inc_ensure_l3(slot, slot->l3_count + 1U)) {
                    slot->valid = false;
                    return false;
                }
                uint64_t shadow_l3_pa = bank_base + used_pages * page;
                used_pages++;
                uint64_t *shadow_l3 = (uint64_t *)(void *)(ram + (shadow_l3_pa - ram_base));
                shadow_l2[i2] = (l2_desc & keep_table_mask) | shadow_l3_pa | 3ULL;

                const uint8_t *gl3_bytes = ram + (guest_l3_pa - ram_base);
                uint32_t k = slot->l3_count++;
                uint8_t *snap_l3 = slot->l3_snap_pool + (size_t)k * (size_t)page;
                memcpy(snap_l3, gl3_bytes, (size_t)page);
                uint64_t l3_leaves = shadow_direct_translate_l3_page(
                    (const uint64_t *)(const void *)snap_l3, shadow_l3, perms);
                slot->l3[k] = (shadow_inc_l3_t){
                    .guest_pa = guest_l3_pa,
                    .shadow_pa = shadow_l3_pa,
                    .leaves = l3_leaves,
                };
                leaves += l3_leaves;
            }
        }
        slot->valid = true;
        slot->clean = true;
        slot->guarded = guarded;
        slot->guest_ttbr1 = guest_ttbr1;
        slot->tcr = tcr;
        slot->sprr0 = ttbr1_sprr0;
        slot->sprr1 = sprr1;
        slot->root_pa = shadow_l1_pa;
        slot->ttbr1_pages = used_pages;
        slot->ttbr1_leaves = leaves;
        slot->l1_count = l1_count;
        any_l3_dirty = true;
    }

    /* 4. Build TTBR0 (user space) right after slot->ttbr1_pages in the same bank. */
    uint64_t used_pages = slot->ttbr1_pages;
    uint64_t shadow_t0_root_pa = guest_ttbr0 & 0x0000ffffffffffffULL;
    uint64_t t0_leaves = 0ULL;
    if (!shadow_direct_build_ttbr0(guest_ttbr0, tcr, sprr0, sprr1, guarded,
                                   ram, ram_base, ram_size,
                                   bank_base, bank_pages, &used_pages,
                                   &shadow_t0_root_pa, &t0_leaves)) {
        slot->valid = false;
        return false;
    }
    slot->last_ttbr0 = guest_ttbr0;
    slot->last_t0_sprr0 = sprr0;
    slot->last_t0_root_pa = shadow_t0_root_pa;
    slot->last_t0_leaves = t0_leaves;
    slot->last_t0_pages = used_pages - slot->ttbr1_pages;
    slot->t0_clean = true;

    const uint64_t asid = shadow_alloc_asid(sh, sprr1, guarded);
    sh->guest_ttbr0 = guest_ttbr0;
    sh->guest_ttbr1 = guest_ttbr1;
    sh->active = true;
    if (inc_ok && !any_l3_dirty) {
        sh->cache_hits++;
    } else {
        sh->rebuilds++;
    }
    sh->last_pages_used = used_pages;
    sh->last_leaf_count = slot->ttbr1_leaves;
    sh->last_ttbr0_leaf_count = t0_leaves;
    if (t0_leaves > sh->max_ttbr0_leaf_count) sh->max_ttbr0_leaf_count = t0_leaves;

    if (((tcr >> 22) & 1ULL) != 0ULL) {
        *out_ttbr0 = shadow_t0_root_pa;
        *out_ttbr1 = (asid << 48) | slot->root_pa;
    } else {
        *out_ttbr0 = (asid << 48) | shadow_t0_root_pa;
        *out_ttbr1 = slot->root_pa;
    }
    return true;
}

bool vphone_t8110_ap_shadow_rebuild_direct(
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
    uint64_t *out_ttbr1) {
    if (!sh || !ram || !out_ttbr0 || !out_ttbr1) return false;
    if (sh->inc) {
        if (shadow_direct_rebuild_incremental(sh, guest_ttbr0, guest_ttbr1, tcr, sprr0, sprr1,
                                              guarded, use_cache, ram, ram_base, ram_size,
                                              out_ttbr0, out_ttbr1)) return true;
        /* The two-bank fallback reuses the same arena as the three
         * incremental slots. Never reuse an overlapping cached root. */
        vphone_t8110_ap_shadow_invalidate_cache(sh);
        for (unsigned i = 0; i < 3; i++) sh->inc->slots[i].valid = false;
    }
    if (use_cache) {
        for (uint32_t slot = 0U; slot < 2U; slot++) {
            const vphone_t8110_shadow_bank_key_t *e = &sh->bank_cache[slot];
            if (e->valid && e->guest_ttbr0 == guest_ttbr0 && e->guest_ttbr1 == guest_ttbr1 &&
                e->tcr == tcr && e->sprr0 == sprr0 && e->sprr1 == sprr1 && e->guarded == guarded) {
                const uint64_t asid = shadow_alloc_asid(sh, sprr1, guarded);
                sh->bank_index = slot ^ 1U;
                sh->guest_ttbr0 = guest_ttbr0;
                sh->guest_ttbr1 = guest_ttbr1;
                sh->active = true;
                sh->cache_hits++;
                sh->last_pages_used = e->pages_used;
                sh->last_leaf_count = e->leaf_count;
                sh->last_ttbr0_leaf_count = e->ttbr0_leaf_count;
                if (e->ttbr0_leaf_count > sh->max_ttbr0_leaf_count) sh->max_ttbr0_leaf_count = e->ttbr0_leaf_count;
                if (((tcr >> 22) & 1ULL) != 0ULL) {
                    *out_ttbr0 = e->root_pa0;
                    *out_ttbr1 = (asid << 48) | e->root_pa;
                } else {
                    *out_ttbr0 = (asid << 48) | e->root_pa0;
                    *out_ttbr1 = e->root_pa;
                }
                return true;
            }
        }
    }
    if (((tcr >> 30) & 3ULL) != 1ULL) return false;
    const uint64_t t1sz = (tcr >> 16) & 0x3fULL;
    if (t1sz < 17ULL || t1sz > 28ULL) return false;
    const uint64_t page = VPHONE_T8110_SHADOW_PAGE_SIZE;
    const uint64_t root_pa = guest_ttbr1 & T8110_PA_MASK;
    if (root_pa == 0ULL || root_pa < ram_base || root_pa - ram_base > ram_size - page) return false;

    /* For TTBR1: in normal EL1 (!guarded), keep kernel mappings strictly EL1-only (sprr0=0);
     * in guarded GL0 (TXM), pass sprr0 so high-VA GL0 mappings stay accessible. */
    const uint64_t ttbr1_sprr0 = guarded ? sprr0 : 0ULL;
    uint64_t perms[16];
    for (uint32_t idx = 0U; idx < 16U; idx++) {
        uint32_t n0 = (uint32_t)((ttbr1_sprr0 >> (idx * 4U)) & 0xfULL);
        uint32_t n1 = (uint32_t)((sprr1 >> (idx * 4U)) & 0xfULL);
        uint64_t perm = 0ULL;
        perms[idx] = vphone_t8110_ap_shadow_decode_sprr_perm(n0, n1, guarded, &perm)
            ? (perm | T8110_NON_GLOBAL_BIT) : 0ULL;
    }

    const uint32_t l1_count = 1U << (uint32_t)(64ULL - t1sz - 36ULL);
    const uint64_t bank_pages = (sh->arena_size / page) / 2ULL;
    const uint64_t bank_base = sh->arena_base + (uint64_t)sh->bank_index * bank_pages * page;
    uint64_t used_pages = 0ULL;
    uint64_t leaves = 0ULL;

    if (bank_base < ram_base || bank_base - ram_base > ram_size - bank_pages * page) return false;

    uint64_t shadow_l1_pa = bank_base;
    used_pages = 1ULL;
    uint64_t *shadow_l1 = (uint64_t *)(void *)(ram + (shadow_l1_pa - ram_base));
    memset(shadow_l1, 0, (size_t)page);

    const uint64_t *guest_l1 = (const uint64_t *)(const void *)(ram + (root_pa - ram_base));
    const uint64_t keep_table_mask = ~T8110_PA_MASK & ~T8110_TABLE_ATTR_MASK;

    for (uint32_t i1 = 0U; i1 < l1_count; i1++) {
        uint64_t l1_desc = guest_l1[i1];
        if ((l1_desc & 3ULL) != 3ULL) continue;
        uint64_t guest_l2_pa = l1_desc & T8110_PA_MASK;
        if (guest_l2_pa < ram_base || (guest_l2_pa & (page - 1ULL)) != 0ULL ||
            guest_l2_pa - ram_base > ram_size - page) continue;
        if (used_pages >= bank_pages) return false;
        uint64_t shadow_l2_pa = bank_base + used_pages * page;
        used_pages++;
        uint64_t *shadow_l2 = (uint64_t *)(void *)(ram + (shadow_l2_pa - ram_base));
        memset(shadow_l2, 0, (size_t)page);
        shadow_l1[i1] = (l1_desc & keep_table_mask) | shadow_l2_pa | 3ULL;

        const uint64_t *guest_l2 = (const uint64_t *)(const void *)(ram + (guest_l2_pa - ram_base));
        if (!shadow_direct_walk_l2_table(guest_l2, 2048U, shadow_l2, perms,
                                         ram, ram_base, ram_size,
                                         bank_base, bank_pages, &used_pages, &leaves)) {
            return false;
        }
    }

    /* Shadow TTBR0 (user address space) when running normal EL1/EL0 with EPD0 == 0 and TG0 == 16 KiB. */
    uint64_t shadow_t0_root_pa = guest_ttbr0 & 0x0000ffffffffffffULL;
    uint64_t t0_leaves = 0ULL;
    if (!guarded && (tcr & (1ULL << 7)) == 0ULL && ((tcr >> 14) & 3ULL) == 2ULL) {
        const uint64_t t0sz = tcr & 0x3fULL;
        if (t0sz >= 16ULL && t0sz <= 38ULL) {
            const bool two_level = (t0sz >= 28ULL);
            const uint32_t top_cnt = two_level
                ? (1U << (uint32_t)(64ULL - t0sz - 25ULL))
                : (1U << (uint32_t)(64ULL - t0sz - 36ULL));
            const uint64_t top_bytes = (uint64_t)top_cnt * 8ULL;
            const uint64_t guest_t0_pa = t8110_ttbr_root_pa(guest_ttbr0, top_cnt);
            if (guest_t0_pa != 0ULL && guest_t0_pa >= ram_base &&
                guest_t0_pa - ram_base <= ram_size - top_bytes) {
            const uint64_t *guest_top = (const uint64_t *)(const void *)(ram + (guest_t0_pa - ram_base));
            bool has_any_t0 = false;
            for (uint32_t i = 0U; i < top_cnt; i++) {
                if ((guest_top[i] & 1ULL) != 0ULL) {
                    has_any_t0 = true;
                    break;
                }
            }
            if (has_any_t0) {
                uint64_t perms0[16];
                for (uint32_t idx = 0U; idx < 16U; idx++) {
                    uint32_t n0 = (uint32_t)((sprr0 >> (idx * 4U)) & 0xfULL);
                    uint32_t n1 = (uint32_t)((sprr1 >> (idx * 4U)) & 0xfULL);
                    uint64_t perm = 0ULL;
                    perms0[idx] = vphone_t8110_ap_shadow_decode_sprr_perm(n0, n1, false, &perm)
                        ? (perm | T8110_NON_GLOBAL_BIT) : 0ULL;
                }
                if (used_pages >= bank_pages) return false;
                uint64_t s_root0_pa = bank_base + used_pages * page;
                used_pages++;
                uint64_t *s_root0 = (uint64_t *)(void *)(ram + (s_root0_pa - ram_base));
                memset(s_root0, 0, (size_t)page);

                if (two_level) {
                    if (!shadow_direct_walk_l2_table(guest_top, top_cnt, s_root0, perms0,
                                                     ram, ram_base, ram_size,
                                                     bank_base, bank_pages, &used_pages, &t0_leaves)) {
                        return false;
                    }
                } else {
                    for (uint32_t i1 = 0U; i1 < top_cnt; i1++) {
                        uint64_t l1_desc = guest_top[i1];
                        if ((l1_desc & 3ULL) != 3ULL) continue;
                        uint64_t guest_l2_pa = l1_desc & T8110_PA_MASK;
                        if (guest_l2_pa < ram_base || (guest_l2_pa & (page - 1ULL)) != 0ULL ||
                            guest_l2_pa - ram_base > ram_size - page) continue;
                        if (used_pages >= bank_pages) return false;
                        uint64_t shadow_l2_pa = bank_base + used_pages * page;
                        used_pages++;
                        uint64_t *shadow_l2 = (uint64_t *)(void *)(ram + (shadow_l2_pa - ram_base));
                        memset(shadow_l2, 0, (size_t)page);
                        s_root0[i1] = (l1_desc & keep_table_mask) | shadow_l2_pa | 3ULL;

                        const uint64_t *guest_l2 = (const uint64_t *)(const void *)(ram + (guest_l2_pa - ram_base));
                        if (!shadow_direct_walk_l2_table(guest_l2, 2048U, shadow_l2, perms0,
                                                         ram, ram_base, ram_size,
                                                         bank_base, bank_pages, &used_pages, &t0_leaves)) {
                            return false;
                        }
                    }
                }
                shadow_t0_root_pa = s_root0_pa;
            }
            }
        }
    }

    const uint64_t asid = shadow_alloc_asid(sh, sprr1, guarded);
    const uint32_t written_slot = sh->bank_index;
    sh->bank_index ^= 1U;
    if (use_cache) {
        sh->bank_cache[written_slot] = (vphone_t8110_shadow_bank_key_t){
            .guest_ttbr0 = guest_ttbr0,
            .guest_ttbr1 = guest_ttbr1,
            .tcr = tcr,
            .sprr0 = sprr0,
            .sprr1 = sprr1,
            .guarded = guarded,
            .root_pa0 = shadow_t0_root_pa,
            .root_pa = shadow_l1_pa,
            .pages_used = used_pages,
            .leaf_count = leaves,
            .ttbr0_leaf_count = t0_leaves,
            .valid = true,
        };
    } else {
        sh->bank_cache[written_slot].valid = false;
    }
    sh->guest_ttbr0 = guest_ttbr0;
    sh->guest_ttbr1 = guest_ttbr1;
    sh->active = true;
    sh->rebuilds++;
    sh->last_pages_used = used_pages;
    sh->last_leaf_count = leaves;
    sh->last_ttbr0_leaf_count = t0_leaves;
    if (t0_leaves > sh->max_ttbr0_leaf_count) sh->max_ttbr0_leaf_count = t0_leaves;

    if (((tcr >> 22) & 1ULL) != 0ULL) {
        *out_ttbr0 = shadow_t0_root_pa;
        *out_ttbr1 = (asid << 48) | shadow_l1_pa;
    } else {
        *out_ttbr0 = (asid << 48) | shadow_t0_root_pa;
        *out_ttbr1 = shadow_l1_pa;
    }
    return true;
}

/* ==================== ARM64 Instruction Decoder & 16 KiB PT Walker ==================== */

/* Limit the model to the observed D16 user mask and dyld's data-const
 * transition. Slot 9 changes between EL0 RO and RW, both non-executable.
 * Other masks and changes must still reach XNU's exception handler. */
bool vphone_t8110_ap_el0_sprr_write_allowed(const vphone_t8110_ap_cpu_sysregs_t *cpu, uint64_t value) {
    if (!cpu || cpu->guarded || !(cpu->sprr_config & 1U) ||
        cpu->sprr_umask0 != 0x40000 || cpu->sprr_umask1 != 0x40010) return false;
    const unsigned shift = 4 * 9;
    return ((value ^ cpu->sprr_perm_el0) & ~(1ULL << shift)) == 0 &&
           ((value >> shift) & 0xeU) == 2U;
}

void vphone_t8110_ap_decode_insn(uint32_t word, vphone_t8110_decoded_insn_t *out) {
    if (!out) return;
    memset(out, 0, sizeof(*out));
    out->word = word;
    if ((word & 0xffffffe0U) == 0x00201420U) {
        out->kind = VPHONE_T8110_INSN_GENTER;
        out->imm = word & 0x1fU;
        return;
    }
    if (word == 0x00201400U) {
        out->kind = VPHONE_T8110_INSN_GEXIT;
        return;
    }
    /* Apple Silicon microarchitectural barrier/drain hint (0x00201462) used before
     * `isb` in SPTM FlushPoC_DcacheRegion (0xfffffff0270a3fd0) and XNU pmap. */
    if (word == 0x00201462U) {
        out->kind = VPHONE_T8110_INSN_APPLE_BARRIER;
        return;
    }
    /* MRS Xt, sysreg (0xD5300000) / MSR sysreg, Xt (0xD5100000) */
    if ((word & 0xffd00000U) == 0xd5100000U) {
        out->kind = VPHONE_T8110_INSN_SYSREG;
        out->sysreg.is_read = ((word >> 21) & 1U) != 0U;
        out->sysreg.op0     = 2U | ((word >> 19) & 1U);
        out->sysreg.op1     = (word >> 16) & 7U;
        out->sysreg.crn     = (word >> 12) & 0xfU;
        out->sysreg.crm     = (word >> 8) & 0xfU;
        out->sysreg.op2     = (word >> 5) & 7U;
        out->sysreg.rt      = word & 0x1fU;
        return;
    }
    out->kind = VPHONE_T8110_INSN_OTHER;
}

bool vphone_t8110_ap_lookup_leaf(
    uint64_t va,
    uint64_t tcr,
    uint64_t ttbr0,
    uint64_t ttbr1,
    bool (*read_u64)(uint64_t pa, uint64_t *out_val, void *ctx),
    void *ctx,
    uint64_t *out_pa,
    uint64_t *out_pte) {
    if (!read_u64 || !out_pa || !out_pte) return false;
    const bool high = (va & (1ULL << 55)) != 0ULL;
    uint64_t tsz = 0ULL;
    uint64_t root = 0ULL;
    if (high) {
        if (((tcr >> 30) & 3ULL) != 1ULL) return false; /* TG1 == 16 KiB */
        tsz = (tcr >> 16) & 0x3fULL;
    } else {
        if (((tcr >> 14) & 3ULL) != 2ULL) return false; /* TG0 == 16 KiB */
        tsz = tcr & 0x3fULL;
    }
    if (tsz < 16ULL || tsz > 38ULL) return false;
    const uint32_t top_cnt = (tsz >= 28ULL)
        ? (1U << (uint32_t)(64ULL - tsz - 25ULL))
        : (1U << (uint32_t)(64ULL - tsz - 36ULL));
    root = t8110_ttbr_root_pa(high ? ttbr1 : ttbr0, top_cnt);
    if (root == 0ULL) return false;

    const uint32_t va_bits = (uint32_t)(64ULL - tsz); /* 26..48 */
    const uint64_t upper_mask = ~((1ULL << va_bits) - 1ULL);
    if (high) {
        if ((va & upper_mask) != upper_mask) return false;
    } else {
        if ((va & upper_mask) != 0ULL) return false;
    }

    uint64_t l2_table = root;
    uint64_t l2_idx = 0ULL;
    if (tsz <= 27ULL) {
        /* 3-level 16 KiB translation (L1 -> L2 -> L3). */
        const uint32_t l1_bits = va_bits - 36U;
        const uint64_t l1_mask = (1ULL << l1_bits) - 1ULL;
        const uint64_t l1_idx = (va >> 36) & l1_mask;
        uint64_t l1_desc = 0ULL;
        if (!read_u64(root + l1_idx * 8ULL, &l1_desc, ctx) || (l1_desc & 3ULL) != 3ULL) return false;
        l2_table = l1_desc & T8110_PA_MASK;
        l2_idx = (va >> 25) & 0x7ffULL;
    } else {
        /* 2-level 16 KiB translation (L2 root -> L3). */
        const uint32_t l2_bits = va_bits - 25U;
        const uint64_t l2_mask = (1ULL << l2_bits) - 1ULL;
        l2_idx = (va >> 25) & l2_mask;
    }
    uint64_t l2_desc = 0ULL;
    if (!read_u64(l2_table + l2_idx * 8ULL, &l2_desc, ctx)) return false;
    if ((l2_desc & 3ULL) == 1ULL) {
        /* 32 MiB block descriptor. */
        *out_pa = (l2_desc & 0x0000fffffe000000ULL) | (va & 0x1ffffffULL);
        *out_pte = l2_desc;
        return true;
    }
    if ((l2_desc & 3ULL) != 3ULL) return false;

    const uint64_t l3_table = l2_desc & T8110_PA_MASK;
    const uint64_t l3_idx = (va >> 14) & 0x7ffULL;
    uint64_t l3_desc = 0ULL;
    if (!read_u64(l3_table + l3_idx * 8ULL, &l3_desc, ctx) || (l3_desc & 3ULL) != 3ULL) return false;

    *out_pa = (l3_desc & T8110_PA_MASK) | (va & 0x3fffULL);
    *out_pte = l3_desc;
    return true;
}

/* ==================== Panic Buffer Reader ==================== */

void vphone_t8110_read_panic_message(const uint8_t *ram,
                                     uint64_t ram_base,
                                     uint64_t ram_size,
                                     uint64_t monitor_base_pa,
                                     char *out_buf,
                                     size_t out_cap) {
    if (!out_buf || out_cap == 0U) return;
    out_buf[0] = '\0';
    if (!ram || monitor_base_pa < ram_base) return;
    const uint64_t off = (monitor_base_pa - ram_base) + VPHONE_T8110_SPTM_PANIC_BUF_OFFSET;
    if (off >= ram_size || ram_size - off < 256ULL) return;

    const uint8_t *src = ram + off;
    size_t len = 0U;
    while (len < 255U && src[len] != 0U) len++;
    while (len > 0U && isspace((unsigned char)src[len - 1U])) len--;
    size_t start = 0U;
    while (start < len && isspace((unsigned char)src[start])) start++;
    if (start >= len) return;

    size_t cp = len - start;
    if (cp >= out_cap) cp = out_cap - 1U;
    memcpy(out_buf, src + start, cp);
    out_buf[cp] = '\0';
}

/* ==================== Per-vCPU GXF/EL2 Hardware-Breakpoint Guard ==================== */

static bool guard_ram_read_u64(uint64_t pa, uint64_t *out_val, void *ctx) {
    const vphone_t8110_ap_guard_t *g = (const vphone_t8110_ap_guard_t *)ctx;
    if (!g || !g->ram || (pa & 7ULL) != 0ULL || pa < g->ram_base || pa - g->ram_base > g->ram_size - 8ULL) {
        return false;
    }
    memcpy(out_val, g->ram + (pa - g->ram_base), sizeof(uint64_t));
    return true;
}

static bool guard_ram_read_u32(const vphone_t8110_ap_guard_t *g, uint64_t pa, uint32_t *out_val) {
    if (!g || !g->ram || (pa & 3ULL) != 0ULL || pa < g->ram_base || pa - g->ram_base > g->ram_size - 4ULL) {
        return false;
    }
    memcpy(out_val, g->ram + (pa - g->ram_base), sizeof(uint32_t));
    return true;
}

static bool guard_get_sysreg(const vphone_t8110_ap_guard_t *g, hv_sys_reg_t reg, uint64_t *out_val) {
    return hv_vcpu_get_sys_reg(g->vcpu, reg, out_val) == HV_SUCCESS;
}

static bool guard_set_sysreg(vphone_t8110_ap_guard_t *g, hv_sys_reg_t reg, uint64_t val) {
    return hv_vcpu_set_sys_reg(g->vcpu, reg, val) == HV_SUCCESS;
}

static bool guard_fetch_insn(const vphone_t8110_ap_guard_t *g, uint64_t va,
                             uint32_t *out_word, bool *out_has_word,
                             uint64_t *out_pte, bool *out_has_pte) {
    if (out_word) *out_word = 0U;
    if (out_has_word) *out_has_word = false;
    if (out_pte) *out_pte = 0ULL;
    if (out_has_pte) *out_has_pte = false;

    uint64_t sctlr = 0ULL;
    if (!guard_get_sysreg(g, HV_SYS_REG_SCTLR_EL1, &sctlr)) return false;
    if ((sctlr & 1ULL) != 0ULL) {
        uint64_t tcr = 0ULL, ttbr0 = 0ULL, ttbr1 = 0ULL;
        if (!guard_get_sysreg(g, HV_SYS_REG_TCR_EL1, &tcr) ||
            !guard_get_sysreg(g, HV_SYS_REG_TTBR0_EL1, &ttbr0) ||
            !guard_get_sysreg(g, HV_SYS_REG_TTBR1_EL1, &ttbr1)) {
            return false;
        }
        uint64_t pa = 0ULL, pte = 0ULL;
        if (!vphone_t8110_ap_lookup_leaf(va, tcr, ttbr0, ttbr1, guard_ram_read_u64, (void *)g, &pa, &pte)) {
            return true;
        }
        if (out_pte) *out_pte = pte;
        if (out_has_pte) *out_has_pte = true;
        uint32_t w = 0U;
        if (guard_ram_read_u32(g, pa, &w)) {
            if (out_word) *out_word = w;
            if (out_has_word) *out_has_word = true;
        }
        return true;
    }
    uint32_t w = 0U;
    if (guard_ram_read_u32(g, va, &w)) {
        if (out_word) *out_word = w;
        if (out_has_word) *out_has_word = true;
    }
    return true;
}

static bool guard_update_vbar(vphone_t8110_ap_guard_t *g, uint64_t vbar) {
    if (!g->armed || vbar == 0ULL || vbar == g->watched_vbar) return true;
    if (!guard_set_sysreg(g, HV_SYS_REG_DBGBVR0_EL1, vbar) ||
        !guard_set_sysreg(g, HV_SYS_REG_DBGBCR0_EL1, 0x1e3ULL) ||
        !guard_set_sysreg(g, HV_SYS_REG_DBGBVR1_EL1, vbar + 0x200ULL) ||
        !guard_set_sysreg(g, HV_SYS_REG_DBGBCR1_EL1, 0x1e3ULL) ||
        !guard_set_sysreg(g, HV_SYS_REG_DBGBVR2_EL1, vbar + 0x400ULL) ||
        !guard_set_sysreg(g, HV_SYS_REG_DBGBCR2_EL1, 0x1e3ULL)) {
        return false;
    }
    g->lower_vector_armed = true;
    g->watched_vbar = vbar;
    return true;
}

static bool guard_set_lower_vector_armed(vphone_t8110_ap_guard_t *g, bool enable) {
    if (!g->armed || g->lower_vector_armed == enable) return true;
    if (!guard_set_sysreg(g, HV_SYS_REG_DBGBCR2_EL1, enable ? 0x1e3ULL : 0ULL)) return false;
    g->lower_vector_armed = enable;
    return true;
}

static bool guard_disarm_bvr3(vphone_t8110_ap_guard_t *g) {
    if (g->watched_eret == 0ULL && g->watched_vbar_write == 0ULL &&
        g->watched_genter == 0ULL && g->watched_vbar_read == 0ULL &&
        g->watched_vbar_write_gl1 == 0ULL && g->watched_tlbi == 0ULL) {
        return true;
    }
    if (!guard_set_sysreg(g, HV_SYS_REG_DBGBCR3_EL1, 0ULL)) return false;
    g->watched_eret = 0ULL;
    g->watched_vbar_write = 0ULL;
    g->watched_genter = 0ULL;
    g->watched_vbar_read = 0ULL;
    g->watched_vbar_write_gl1 = 0ULL;
    g->watched_tlbi = 0ULL;
    return true;
}

static bool guard_ensure_debug_enabled(vphone_t8110_ap_guard_t *g) {
    if (!g->armed) return true;
    uint64_t mdscr = 0ULL;
    if (!guard_get_sysreg(g, HV_SYS_REG_MDSCR_EL1, &mdscr)) return false;
    if ((mdscr & 0xa000ULL) != 0xa000ULL) {
        return guard_set_sysreg(g, HV_SYS_REG_MDSCR_EL1, mdscr | 0xa000ULL);
    }
    return true;
}

static bool guard_read_guest_cstring(const vphone_t8110_ap_guard_t *g, uint64_t va, char *out_buf, size_t cap) {
    if (!g || !out_buf || cap == 0U || va == 0ULL) return false;
    out_buf[0] = '\0';
    uint64_t sctlr = 0ULL;
    if (!guard_get_sysreg(g, HV_SYS_REG_SCTLR_EL1, &sctlr) || (sctlr & 1ULL) == 0ULL) return false;
    uint64_t tcr = 0ULL, ttbr0 = 0ULL, ttbr1 = 0ULL;
    if (!guard_get_sysreg(g, HV_SYS_REG_TCR_EL1, &tcr) ||
        !guard_get_sysreg(g, HV_SYS_REG_TTBR0_EL1, &ttbr0) ||
        !guard_get_sysreg(g, HV_SYS_REG_TTBR1_EL1, &ttbr1)) return false;

    size_t n = 0U;
    for (size_t i = 0U; i + 1U < cap; i++) {
        uint64_t pa = 0ULL, pte = 0ULL;
        if (!vphone_t8110_ap_lookup_leaf(va + (uint64_t)i, tcr, ttbr0, ttbr1,
                                         guard_ram_read_u64, (void *)g, &pa, &pte) ||
            pa < g->ram_base || pa - g->ram_base >= g->ram_size) {
            break;
        }
        uint8_t b = g->ram[pa - g->ram_base];
        if (b == 0U) break;
        out_buf[n++] = (char)b;
    }
    while (n > 0U && isspace((unsigned char)out_buf[n - 1U])) n--;
    size_t start = 0U;
    while (start < n && isspace((unsigned char)out_buf[start])) start++;
    if (start >= n) { out_buf[0] = '\0'; return false; }
    if (start > 0U) memmove(out_buf, out_buf + start, n - start);
    out_buf[n - start] = '\0';
    return true;
}

static bool guard_activate_shadow(vphone_t8110_ap_guard_t *g, uint64_t sprr0, uint64_t sprr1,
                                  bool guarded, bool arm_lower_vector) {
    if (!g->shadow_enabled) return true;
    uint64_t live_ttbr0 = 0ULL, live_ttbr1 = 0ULL, tcr = 0ULL;
    if (!guard_get_sysreg(g, HV_SYS_REG_TTBR0_EL1, &live_ttbr0) ||
        !guard_get_sysreg(g, HV_SYS_REG_TTBR1_EL1, &live_ttbr1) ||
        !guard_get_sysreg(g, HV_SYS_REG_TCR_EL1, &tcr)) {
        return false;
    }
    vphone_t8110_ap_shadow_record_guest_roots(&g->shadow, live_ttbr0, live_ttbr1);
    uint64_t new_ttbr0 = 0ULL, new_ttbr1 = 0ULL;
    const bool use_cache = !guarded && g->ap_sysregs && g->ap_sysregs->profile.xnu_bootstrap;
    if (!vphone_t8110_ap_shadow_rebuild_direct(&g->shadow, g->shadow.guest_ttbr0, g->shadow.guest_ttbr1,
                                               tcr, sprr0, sprr1, guarded, use_cache,
                                               g->ram, g->ram_base, g->ram_size,
                                               &new_ttbr0, &new_ttbr1)) {
        fprintf(stderr, "[T8110] cpu=%u shadow rebuild failed ttbr0=%llx ttbr1=%llx tcr=%llx arena=%llu\n",
                g->cpu_id, g->shadow.guest_ttbr0, g->shadow.guest_ttbr1, tcr, g->shadow.arena_size);
        return false;
    }
    if (guarded) vphone_t8110_ap_shadow_invalidate_cache(&g->shadow);
    if (!guard_set_sysreg(g, HV_SYS_REG_TTBR0_EL1, new_ttbr0) ||
        !guard_set_sysreg(g, HV_SYS_REG_TTBR1_EL1, new_ttbr1)) {
        return false;
    }
    if (arm_lower_vector) {
        if (!guard_set_lower_vector_armed(g, true)) return false;
    }
    return true;
}

static bool guard_deactivate_shadow(vphone_t8110_ap_guard_t *g) {
    if (!g->shadow_enabled) return true;
    uint64_t ttbr0 = 0ULL, ttbr1 = 0ULL;
    if (!vphone_t8110_ap_shadow_deactivate(&g->shadow, &ttbr0, &ttbr1)) return true;
    return guard_set_sysreg(g, HV_SYS_REG_TTBR0_EL1, ttbr0) &&
           guard_set_sysreg(g, HV_SYS_REG_TTBR1_EL1, ttbr1);
}

static bool guard_arm_next_eret(vphone_t8110_ap_guard_t *g, uint64_t pc) {
    if (!g->armed || !g->shadow_enabled) return true;
    for (uint64_t step = 1ULL; step <= 48ULL; step++) {
        const uint64_t cand = pc + step * 4ULL;
        uint32_t w = 0U;
        bool has_w = false;
        if (!guard_fetch_insn(g, cand, &w, &has_w, NULL, NULL)) return false;
        if (has_w && w == 0xd69f03e0U) { /* eret */
            if (g->watched_eret != cand) {
                if (!guard_set_sysreg(g, HV_SYS_REG_DBGBVR3_EL1, cand) ||
                    !guard_set_sysreg(g, HV_SYS_REG_DBGBCR3_EL1, 0x1e3ULL)) {
                    return false;
                }
                g->watched_eret = cand;
                g->watched_vbar_write = 0ULL;
                g->watched_genter = 0ULL;
                g->watched_vbar_read = 0ULL;
                g->watched_vbar_write_gl1 = 0ULL;
                g->watched_tlbi = 0ULL;
            }
            return true;
        }
    }
    return true;
}

static bool guard_arm_next_vbar_write(vphone_t8110_ap_guard_t *g, uint64_t pc) {
    if (!g->armed || !g->keep_shadow_on_exit) return true;
    for (uint64_t step = 0ULL; step <= 48ULL; step++) {
        const uint64_t cand = pc + step * 4ULL;
        uint32_t w = 0U;
        bool has_w = false;
        if (!guard_fetch_insn(g, cand, &w, &has_w, NULL, NULL)) return false;
        if (has_w && (w & 0xffffffe0U) == 0xd518c000U) { /* msr VBAR_EL1, Xt */
            const uint64_t after = cand + 4ULL;
            if (g->watched_vbar_write != after) {
                if (!guard_set_sysreg(g, HV_SYS_REG_DBGBVR3_EL1, after) ||
                    !guard_set_sysreg(g, HV_SYS_REG_DBGBCR3_EL1, 0x1e3ULL)) {
                    return false;
                }
                g->watched_vbar_write = after;
                g->watched_eret = 0ULL;
                g->watched_genter = 0ULL;
                g->watched_vbar_read = 0ULL;
                g->watched_vbar_write_gl1 = 0ULL;
                g->watched_tlbi = 0ULL;
            }
            return true;
        }
    }
    return true;
}

static bool guard_arm_next_genter(vphone_t8110_ap_guard_t *g, uint64_t pc) {
    if (!g->armed || !g->keep_shadow_on_exit) return true;
    for (uint64_t step = 0ULL; step <= 24ULL; step++) {
        const uint64_t cand = pc + step * 4ULL;
        uint32_t w = 0U;
        bool has_w = false;
        if (!guard_fetch_insn(g, cand, &w, &has_w, NULL, NULL)) return false;
        if (has_w && (w & 0xffffffe0U) == 0x00201420U) { /* genter #imm */
            if (g->watched_genter != cand) {
                if (!guard_set_sysreg(g, HV_SYS_REG_DBGBVR3_EL1, cand) ||
                    !guard_set_sysreg(g, HV_SYS_REG_DBGBCR3_EL1, 0x1e3ULL)) {
                    return false;
                }
                g->watched_genter = cand;
                g->watched_eret = 0ULL;
                g->watched_vbar_write = 0ULL;
                g->watched_vbar_read = 0ULL;
                g->watched_vbar_write_gl1 = 0ULL;
                g->watched_tlbi = 0ULL;
            }
            return true;
        }
    }
    return true;
}

static bool guard_arm_sptm_vbar_read_if_needed(vphone_t8110_ap_guard_t *g) {
    if (!g->armed || !g->keep_shadow_on_exit || g->saved_el1.vbar == 0ULL || g->sptm_read_vbar_va == 0ULL) {
        return true;
    }
    if (g->watched_vbar_read != g->sptm_read_vbar_va) {
        if (!guard_set_sysreg(g, HV_SYS_REG_DBGBVR3_EL1, g->sptm_read_vbar_va) ||
            !guard_set_sysreg(g, HV_SYS_REG_DBGBCR3_EL1, 0x1e3ULL)) {
            return false;
        }
        g->watched_vbar_read = g->sptm_read_vbar_va;
        g->watched_eret = 0ULL;
        g->watched_vbar_write = 0ULL;
        g->watched_genter = 0ULL;
        g->watched_vbar_write_gl1 = 0ULL;
        g->watched_tlbi = 0ULL;
    }
    return true;
}

static bool guard_arm_sptm_vbar_write_if_needed(vphone_t8110_ap_guard_t *g) {
    if (!g->armed || !g->keep_shadow_on_exit || g->sptm_write_vbar_va == 0ULL) {
        return true;
    }
    if (g->watched_vbar_write_gl1 != g->sptm_write_vbar_va) {
        if (!guard_set_sysreg(g, HV_SYS_REG_DBGBVR3_EL1, g->sptm_write_vbar_va) ||
            !guard_set_sysreg(g, HV_SYS_REG_DBGBCR3_EL1, 0x1e3ULL)) {
            return false;
        }
        g->watched_vbar_write_gl1 = g->sptm_write_vbar_va;
        g->watched_eret = 0ULL;
        g->watched_vbar_write = 0ULL;
        g->watched_genter = 0ULL;
        g->watched_vbar_read = 0ULL;
        g->watched_tlbi = 0ULL;
    }
    return true;
}

static bool guard_arm_sptm_tlbi(vphone_t8110_ap_guard_t *g) {
    if (!g->armed || g->sptm_tlbi_va == 0ULL) return false;
    const uint64_t stop_va = g->sptm_tlbi_va + 12ULL; /* instruction right after `tlbi vmalle1; dsb sy; isb` */
    if (!guard_set_sysreg(g, HV_SYS_REG_DBGBVR3_EL1, stop_va) ||
        !guard_set_sysreg(g, HV_SYS_REG_DBGBCR3_EL1, 0x1e3ULL)) {
        return false;
    }
    g->watched_tlbi = stop_va;
    g->watched_eret = 0ULL;
    g->watched_vbar_write = 0ULL;
    g->watched_genter = 0ULL;
    g->watched_vbar_read = 0ULL;
    g->watched_vbar_write_gl1 = 0ULL;
    return true;
}

static void guard_populate_stats(const vphone_t8110_ap_guard_t *g, vphone_t8110_ap_guard_stats_t *out) {
    *out = g->stop_stats;
    out->valid = true;
    out->txm_svc_count = g->txm_svc_count;
    out->el0_svc_count = g->el0_svc_count;
    out->el0_fault_count = g->el0_fault_count;
    out->banked_vbar_reads = g->banked_vbar_reads;
    out->guest_sync_vectors_forwarded = g->guest_sync_vectors_forwarded;
    out->shadow_rebuilds = g->shadow.rebuilds;
    out->shadow_cache_hits = g->shadow.cache_hits;
    out->shadow_pages_used = g->shadow.last_pages_used;
    out->shadow_leaf_count = g->shadow.last_leaf_count;
    out->shadow_ttbr0_leaf_count = g->shadow.max_ttbr0_leaf_count;
    out->tlbi_flushes = g->tlbi_flushes;

    if (g->ap_sysregs) {
        vphone_t8110_ap_cpu_sysregs_t snap;
        memset(&snap, 0, sizeof(snap));
        if (vphone_t8110_ap_sysregs_snapshot_cpu(g->ap_sysregs, g->cpu_id, &snap)) {
            out->guarded = snap.guarded;
            out->genter_count = snap.genter_count;
            out->gexit_count = snap.gexit_count;
            out->el2_ops = snap.emulated_el2_ops;
            out->amxidr_reads = snap.amxidr_reads;
            out->pmu_writes = snap.pmu_writes;
            out->cntp_writes = snap.cntp_writes;
            out->ctrr_reads = snap.ctrr_reads;
            out->ipi_status_reads = snap.ipi_status_reads;
            out->ap_vmsa_ctl = snap.ap_vmsa_ctl;
            out->sprr_config = snap.sprr_config;
        }
    }
    uint64_t live_vbar = 0ULL;
    if (g->vcpu_valid && guard_get_sysreg(g, HV_SYS_REG_VBAR_EL1, &live_vbar) && live_vbar != 0ULL) {
        out->last_vector_base = live_vbar;
    }
    if (out->panic_message[0] == '\0') {
        vphone_t8110_read_panic_message(g->ram, g->ram_base, g->ram_size, g->monitor_base_pa,
                                        out->panic_message, sizeof(out->panic_message));
    }
}

static vphone_t8110_guard_action_t guard_stop_detail(
    vphone_t8110_ap_guard_t *g,
    const char *reason,
    uint64_t fault_pc,
    uint64_t fault_ipa,
    uint32_t fault_insn,
    bool has_insn,
    uint64_t fault_pte,
    bool has_pte,
    const char *sysreg_or_null,
    const char *panic_or_null) {
    memset(&g->stop_stats, 0, sizeof(g->stop_stats));
    g->stop_stats.valid = true;
    g->stop_stats.last_stop_pc = fault_pc;
    g->stop_stats.last_stop_ipa = fault_ipa;
    if (g->vcpu_valid) {
        (void)guard_get_sysreg(g, HV_SYS_REG_ESR_EL1, &g->stop_stats.last_stop_esr);
    }
    g->stop_stats.last_stop_insn = fault_insn;
    g->stop_stats.last_stop_insn_valid = has_insn;
    g->stop_stats.last_stop_pte = fault_pte;
    g->stop_stats.last_stop_pte_valid = has_pte;
    snprintf(g->stop_stats.last_stop_reason, sizeof(g->stop_stats.last_stop_reason),
             "%s", reason ? reason : "stop");
    if (sysreg_or_null && sysreg_or_null[0] != '\0') {
        snprintf(g->stop_stats.last_stop_sysreg, sizeof(g->stop_stats.last_stop_sysreg),
                 "%s", sysreg_or_null);
    }
    if (panic_or_null && panic_or_null[0] != '\0') {
        snprintf(g->stop_stats.panic_message, sizeof(g->stop_stats.panic_message),
                 "%s", panic_or_null);
    }
    guard_populate_stats(g, &g->stop_stats);
    return VPHONE_T8110_GUARD_STOP;
}

bool vphone_t8110_ap_guard_init(
    vphone_t8110_ap_guard_t *g,
    uint32_t cpu_id,
    hv_vcpu_t vcpu,
    vphone_t8110_board_t *board,
    const vphone_t8110_boot_layout_t *layout,
    bool keep_shadow_on_exit) {
    if (!g || !board || !layout) return false;
    vphone_t8110_ram_t *ram = vphone_t8110_board_ram(board);
    if (!ram || !vphone_t8110_ram_bytes(ram)) return false;

    memset(g, 0, sizeof(*g));
    g->cpu_id = cpu_id;
    g->vcpu = vcpu;
    g->vcpu_valid = true;
    g->trace_el0 = getenv("T8110_TRACE_EL0") != NULL;
    g->ram = vphone_t8110_ram_bytes(ram);
    g->ram_base = vphone_t8110_ram_base(ram);
    g->ram_size = vphone_t8110_ram_size(ram);
    g->monitor_base_pa = layout->monitor_base_pa;
    g->monitor_code_end_pa = layout->monitor_code_end_pa;
    g->monitor_va = layout->monitor_va;
    g->sptm_read_vbar_va = layout->sptm_read_vbar_va;
    g->sptm_write_vbar_va = layout->sptm_write_vbar_va;
    g->sptm_tlbi_va = layout->sptm_tlbi_va;
    g->keep_shadow_on_exit = keep_shadow_on_exit;
    g->ap_sysregs = vphone_t8110_board_ap_sysregs(board);

    if (layout->shadow_arena_base != 0ULL && layout->shadow_arena_size >= 16ULL * VPHONE_T8110_SHADOW_PAGE_SIZE) {
        uint64_t cpu_arena_base = layout->shadow_arena_base;
        uint64_t cpu_arena_size = layout->shadow_arena_size;
        /* Partition the arena into disjoint per-vCPU slices before assigning banks. */
        if (cpu_arena_size >= (uint64_t)VPHONE_T8110_AP_SYSREGS_MAX_CPUS * 256ULL * VPHONE_T8110_SHADOW_PAGE_SIZE &&
            cpu_id < VPHONE_T8110_AP_SYSREGS_MAX_CPUS) {
            uint64_t slice = (cpu_arena_size / (uint64_t)VPHONE_T8110_AP_SYSREGS_MAX_CPUS) &
                             ~(VPHONE_T8110_SHADOW_PAGE_SIZE - 1ULL);
            cpu_arena_base = layout->shadow_arena_base + (uint64_t)cpu_id * slice;
            cpu_arena_size = slice;
        }
        if (!vphone_t8110_ap_shadow_init(&g->shadow, cpu_arena_base, cpu_arena_size)) {
            return false;
        }
        vphone_t8110_ap_shadow_enable_incremental(&g->shadow);
        g->shadow_enabled = true;
    }
    return true;
}

void vphone_t8110_ap_guard_close(vphone_t8110_ap_guard_t *g) {
    if (!g) return;
    vphone_t8110_ap_shadow_destroy(&g->shadow);
    if (!g->armed) return;
    (void)guard_set_sysreg(g, HV_SYS_REG_DBGBCR3_EL1, g->saved_bcr[3]);
    (void)guard_set_sysreg(g, HV_SYS_REG_DBGBVR3_EL1, g->saved_bvr[3]);
    (void)guard_set_sysreg(g, HV_SYS_REG_DBGBCR2_EL1, g->saved_bcr[2]);
    (void)guard_set_sysreg(g, HV_SYS_REG_DBGBVR2_EL1, g->saved_bvr[2]);
    (void)guard_set_sysreg(g, HV_SYS_REG_DBGBCR1_EL1, g->saved_bcr[1]);
    (void)guard_set_sysreg(g, HV_SYS_REG_DBGBVR1_EL1, g->saved_bvr[1]);
    (void)guard_set_sysreg(g, HV_SYS_REG_DBGBCR0_EL1, g->saved_bcr[0]);
    (void)guard_set_sysreg(g, HV_SYS_REG_DBGBVR0_EL1, g->saved_bvr[0]);
    (void)guard_set_sysreg(g, HV_SYS_REG_MDSCR_EL1, g->saved_mdscr);
    (void)hv_vcpu_set_trap_debug_exceptions(g->vcpu, false);
    g->armed = false;
    g->watched_vbar = 0ULL;
}

bool vphone_t8110_ap_guard_maybe_arm(vphone_t8110_ap_guard_t *g) {
    if (!g || g->armed || g->monitor_va == 0ULL) return true;
    uint64_t sctlr = 0ULL, vbar = 0ULL;
    if (!guard_get_sysreg(g, HV_SYS_REG_SCTLR_EL1, &sctlr)) return false;
    if (!guard_get_sysreg(g, HV_SYS_REG_VBAR_EL1, &vbar)) return false;
    const uint64_t code_span = (g->monitor_code_end_pa > g->monitor_base_pa)
        ? (g->monitor_code_end_pa - g->monitor_base_pa) : 0ULL;
    const bool mmu_on = (sctlr & 1ULL) != 0ULL;
    const bool in_va = mmu_on && vbar >= g->monitor_va && (vbar - g->monitor_va) < code_span;
    /* Secondary CPUs invoke `genter` in SPTM's cold reset prologue while MMU is still off
     * and VBAR_EL1 holds the physical vector table inside [monitor_base_pa, monitor_code_end_pa). */
    const bool in_pa = !mmu_on && g->cpu_id > 0U &&
                       vbar >= g->monitor_base_pa && (vbar - g->monitor_base_pa) < code_span;
    if (!in_va && !in_pa) return true;

    if (!guard_get_sysreg(g, HV_SYS_REG_DBGBVR0_EL1, &g->saved_bvr[0]) ||
        !guard_get_sysreg(g, HV_SYS_REG_DBGBCR0_EL1, &g->saved_bcr[0]) ||
        !guard_get_sysreg(g, HV_SYS_REG_DBGBVR1_EL1, &g->saved_bvr[1]) ||
        !guard_get_sysreg(g, HV_SYS_REG_DBGBCR1_EL1, &g->saved_bcr[1]) ||
        !guard_get_sysreg(g, HV_SYS_REG_DBGBVR2_EL1, &g->saved_bvr[2]) ||
        !guard_get_sysreg(g, HV_SYS_REG_DBGBCR2_EL1, &g->saved_bcr[2]) ||
        !guard_get_sysreg(g, HV_SYS_REG_DBGBVR3_EL1, &g->saved_bvr[3]) ||
        !guard_get_sysreg(g, HV_SYS_REG_DBGBCR3_EL1, &g->saved_bcr[3]) ||
        !guard_get_sysreg(g, HV_SYS_REG_MDSCR_EL1, &g->saved_mdscr)) {
        return false;
    }
    if (hv_vcpu_set_trap_debug_exceptions(g->vcpu, true) != HV_SUCCESS) return false;
    if (!guard_set_sysreg(g, HV_SYS_REG_MDSCR_EL1, g->saved_mdscr | 0xa000ULL)) return false;
    g->armed = true;
    return guard_update_vbar(g, vbar);
}

bool vphone_t8110_ap_guard_after_sysreg(vphone_t8110_ap_guard_t *g,
                                        const vphone_t8110_sysreg_trap_t *trap,
                                        uint64_t val) {
    if (!g || !trap || !g->ap_sysregs) return false;
    vphone_t8110_ap_cpu_sysregs_t snap;
    memset(&snap, 0, sizeof(snap));
    if (!vphone_t8110_ap_sysregs_snapshot_cpu(g->ap_sysregs, g->cpu_id, &snap)) return false;

    if (!trap->is_read) {
        if (trap->op0 == 3U && trap->op1 == 6U && trap->crn == 15U && trap->crm == 1U && trap->op2 == 0U) {
            /* SPRR_CONFIG_EL1 == 0xFF inside GL1: activate nG=1 GL1 shadow right before SPTM's tlbi vmalle1. */
            if (g->shadow_enabled && snap.guarded && val == 0xffULL) {
                if (!guard_activate_shadow(g, 0ULL, snap.sprr_perm_el1, true, false)) return false;
            }
        } else if (trap->op0 == 3U && trap->op1 == 6U && trap->crn == 15U && trap->crm == 1U &&
                   (trap->op2 == 5U || trap->op2 == 6U) &&
                   !snap.guarded && g->ap_sysregs->profile.xnu_bootstrap &&
                   g->shadow_enabled && g->shadow.active) {
            /* Normal-EL1 XNU updated SPRR_PERM_EL0 (op2=5) or SPRR_PERM_EL1 (op2=6, e.g. zalloc_ro_mut). */
            if (!guard_activate_shadow(g, snap.sprr_perm_el0, snap.sprr_perm_el1, false, false)) return false;
        } else if (snap.guarded) {
            if (trap->op0 == 3U && trap->op1 == 6U && trap->crn == 15U && trap->crm == 10U && trap->op2 == 2U) {
                /* VBAR_GL1 */
                if (!guard_set_sysreg(g, HV_SYS_REG_VBAR_EL1, val) || !guard_update_vbar(g, val)) return false;
            } else if (trap->op0 == 3U && trap->op1 == 6U && trap->crn == 15U && trap->crm == 10U && trap->op2 == 6U) {
                /* ELR_GL1 */
                if (!guard_set_sysreg(g, HV_SYS_REG_ELR_EL1, val)) return false;
            } else if (trap->op0 == 3U && trap->op1 == 6U && trap->crn == 15U && trap->crm == 10U && trap->op2 == 3U) {
                /* SPSR_GL1 */
                if (!guard_set_sysreg(g, HV_SYS_REG_SPSR_EL1, val)) return false;
                if (snap.elr_gl1 != 0ULL) {
                    if (!guard_set_sysreg(g, HV_SYS_REG_ELR_EL1, snap.elr_gl1)) return false;
                }
                if ((val & 0xfULL) == 0ULL && g->shadow_enabled) {
                    if (!guard_arm_next_eret(g, trap->pc)) return false;
                }
            }
        }
    }
    if (g->armed) {
        /* Sync hardware breakpoint watches if the guest slid VBAR_EL1 directly (e.g. secondary
         * CPU PA->VA VBAR slide right after enabling the MMU at SPTM +0x9f910). */
        uint64_t live_vbar = 0ULL;
        if (guard_get_sysreg(g, HV_SYS_REG_VBAR_EL1, &live_vbar) &&
            live_vbar != 0ULL && live_vbar != g->watched_vbar) {
            if (!guard_update_vbar(g, live_vbar)) return false;
        }
        /* During secondary CPU cold init in GL1 (before the first gexit to XNU), SPTM writes
         * normal-EL1's VBAR_EL1 via its banked `msr VBAR_EL1, x0` helper (`sptm_write_vbar_va`).
         * Intercept it via DBGBVR3 so hardware VBAR_EL1 remains VBAR_GL1 until gexit. */
        if (snap.guarded && g->sptm_write_vbar_va != 0ULL &&
            g->saved_el1.vbar < g->monitor_va && live_vbar >= g->monitor_va) {
            if (!guard_arm_sptm_vbar_write_if_needed(g)) return false;
        }
    }
    return guard_ensure_debug_enabled(g);
}

static void guard_save_pac_bkeys(vphone_t8110_ap_guard_t *g, uint64_t out[4]) {
    (void)guard_get_sysreg(g, HV_SYS_REG_APIBKEYLO_EL1, &out[0]);
    (void)guard_get_sysreg(g, HV_SYS_REG_APIBKEYHI_EL1, &out[1]);
    (void)guard_get_sysreg(g, HV_SYS_REG_APDBKEYLO_EL1, &out[2]);
    (void)guard_get_sysreg(g, HV_SYS_REG_APDBKEYHI_EL1, &out[3]);
}

static void guard_restore_pac_bkeys(vphone_t8110_ap_guard_t *g, const uint64_t in[4]) {
    (void)guard_set_sysreg(g, HV_SYS_REG_APIBKEYLO_EL1, in[0]);
    (void)guard_set_sysreg(g, HV_SYS_REG_APIBKEYHI_EL1, in[1]);
    (void)guard_set_sysreg(g, HV_SYS_REG_APDBKEYLO_EL1, in[2]);
    (void)guard_set_sysreg(g, HV_SYS_REG_APDBKEYHI_EL1, in[3]);
}

static vphone_t8110_guard_action_t guard_complete_gexit(
    vphone_t8110_ap_guard_t *g,
    const vphone_t8110_ap_cpu_sysregs_t *snap,
    uint64_t elr,
    uint32_t word,
    uint64_t elr_pte,
    bool has_elr_pte) {
    uint64_t exit_pc = 0ULL, exit_cpsr = 0ULL;
    if (!snap->guarded ||
        !vphone_t8110_ap_sysregs_exit_gxf(g->ap_sysregs, g->cpu_id, &exit_pc, &exit_cpsr)) {
        return guard_stop_detail(g, "guestVector", elr, 0ULL, word, true, elr_pte, has_elr_pte, NULL, NULL);
    }
    /* Isolate SPTM/GL1 B-keys from XNU's per-process EL1/EL0 APIB/APDB switches. */
    guard_save_pac_bkeys(g, g->saved_gl1_pac);
    g->gl1_pac_keys_saved = true;
    if (g->el1_pac_keys_saved) {
        guard_restore_pac_bkeys(g, g->saved_el1_pac);
    }
    if (g->keep_shadow_on_exit && g->shadow_enabled) {
        vphone_t8110_ap_shadow_invalidate_cache(&g->shadow);
        if (!guard_activate_shadow(g, snap->sprr_perm_el0, snap->sprr_perm_el1, false, false)) {
            return guard_stop_detail(g, "shadowRebuildFailed", elr, 0ULL, word, true, elr_pte, has_elr_pte, NULL, NULL);
        }
    } else {
        (void)guard_deactivate_shadow(g);
    }
    (void)guard_disarm_bvr3(g);
    (void)guard_set_lower_vector_armed(g, true);
    (void)guard_get_sysreg(g, HV_SYS_REG_SP_EL1, &g->saved_gl1_sp);
    (void)guard_set_sysreg(g, HV_SYS_REG_SP_EL1, g->saved_el1.sp);
    (void)guard_set_sysreg(g, HV_SYS_REG_VBAR_EL1, g->saved_el1.vbar);
    (void)guard_set_sysreg(g, HV_SYS_REG_ELR_EL1, g->saved_el1.elr);
    (void)guard_set_sysreg(g, HV_SYS_REG_SPSR_EL1, g->saved_el1.spsr);
    (void)guard_set_sysreg(g, HV_SYS_REG_ESR_EL1, g->saved_el1.esr);
    (void)guard_set_sysreg(g, HV_SYS_REG_FAR_EL1, g->saved_el1.far);
    if (g->saved_el1.vbar != 0ULL) {
        (void)guard_update_vbar(g, g->saved_el1.vbar);
    }
    if (g->keep_shadow_on_exit) {
        (void)guard_arm_next_vbar_write(g, exit_pc);
    }
    g->last_shadow_refresh_far = 0ULL;
    g->last_shadow_refresh_valid = false;
    (void)hv_vcpu_set_reg(g->vcpu, HV_REG_CPSR, exit_cpsr);
    (void)hv_vcpu_set_reg(g->vcpu, HV_REG_PC, exit_pc);
    return VPHONE_T8110_GUARD_RESUMED;
}

vphone_t8110_guard_action_t vphone_t8110_ap_guard_handle_brk(vphone_t8110_ap_guard_t *g, uint64_t pc) {
    if (!g || !g->armed || !g->ap_sysregs) {
        return guard_stop_detail(g, "unexpectedDebugExit", pc, 0ULL, 0U, false, 0ULL, false, NULL, NULL);
    }

    vphone_t8110_ap_cpu_sysregs_t snap;
    memset(&snap, 0, sizeof(snap));
    if (!vphone_t8110_ap_sysregs_snapshot_cpu(g->ap_sysregs, g->cpu_id, &snap)) {
        return guard_stop_detail(g, "internalError", pc, 0ULL, 0U, false, 0ULL, false, NULL, NULL);
    }

    /* 1. Exact GL1 -> GL0 ERET boundary. */
    if (g->watched_eret != 0ULL && pc == g->watched_eret) {
        if (!guard_disarm_bvr3(g) ||
            !guard_activate_shadow(g, snap.sprr_perm_el0, snap.sprr_perm_el1, true, true) ||
            hv_vcpu_set_reg(g->vcpu, HV_REG_CPSR, snap.spsr_gl1 & 0xffffffffULL) != HV_SUCCESS ||
            hv_vcpu_set_reg(g->vcpu, HV_REG_PC, snap.elr_gl1) != HV_SUCCESS) {
            return guard_stop_detail(g, "eretShadowFailed", pc, 0ULL, 0U, false, 0ULL, false, NULL, NULL);
        }
        g->last_shadow_refresh_far = 0ULL;
        g->last_shadow_refresh_valid = false;
        return VPHONE_T8110_GUARD_RESUMED;
    }

    /* 2. Normal EL1 just executed `msr VBAR_EL1, Xt`. */
    if (g->watched_vbar_write != 0ULL && pc == g->watched_vbar_write) {
        uint64_t new_vbar = 0ULL;
        if (!guard_disarm_bvr3(g) ||
            !guard_get_sysreg(g, HV_SYS_REG_VBAR_EL1, &new_vbar) ||
            !guard_update_vbar(g, new_vbar) ||
            !guard_arm_next_genter(g, pc)) {
            return guard_stop_detail(g, "vbarTrackFailed", pc, 0ULL, 0U, false, 0ULL, false, NULL, NULL);
        }
        return VPHONE_T8110_GUARD_RESUMED;
    }

    /* 3. Banked `mrs x0, VBAR_EL1` inside GL1 returning normal EL1's saved VBAR_EL1. */
    if (g->watched_vbar_read != 0ULL && pc == g->watched_vbar_read && snap.guarded) {
        if (hv_vcpu_set_reg(g->vcpu, HV_REG_X0, g->saved_el1.vbar) != HV_SUCCESS ||
            hv_vcpu_set_reg(g->vcpu, HV_REG_PC, pc + 4ULL) != HV_SUCCESS) {
            return guard_stop_detail(g, "bankedVbarFailed", pc, 0ULL, 0U, false, 0ULL, false, NULL, NULL);
        }
        g->banked_vbar_reads++;
        return VPHONE_T8110_GUARD_RESUMED;
    }

    /* 3b. Banked `msr VBAR_EL1, x0` inside GL1 writing normal EL1's saved VBAR_EL1 (secondary boot). */
    if (g->watched_vbar_write_gl1 != 0ULL && pc == g->watched_vbar_write_gl1 && snap.guarded) {
        uint64_t new_el1_vbar = 0ULL;
        if (hv_vcpu_get_reg(g->vcpu, HV_REG_X0, &new_el1_vbar) != HV_SUCCESS ||
            !guard_disarm_bvr3(g) ||
            hv_vcpu_set_reg(g->vcpu, HV_REG_PC, pc + 4ULL) != HV_SUCCESS) {
            return guard_stop_detail(g, "bankedVbarWriteFailed", pc, 0ULL, 0U, false, 0ULL, false, NULL, NULL);
        }
        g->saved_el1.vbar = new_el1_vbar;
        (void)guard_arm_sptm_vbar_read_if_needed(g);
        return VPHONE_T8110_GUARD_RESUMED;
    }

    /* 3c. Post-`tlbi vmalle1; dsb sy; isb` completion inside GL1 before finishing gexit. */
    if (g->watched_tlbi != 0ULL && pc == g->watched_tlbi && g->pending_tlbi_gexit && snap.guarded) {
        uint64_t tcr = 0ULL, ttbr0 = 0ULL, ttbr1 = 0ULL;
        (void)guard_get_sysreg(g, HV_SYS_REG_TCR_EL1, &tcr);
        (void)guard_get_sysreg(g, HV_SYS_REG_TTBR0_EL1, &ttbr0);
        (void)guard_get_sysreg(g, HV_SYS_REG_TTBR1_EL1, &ttbr1);
        uint64_t cur_asid = (((tcr >> 22) & 1ULL) != 0ULL) ? (ttbr1 >> 48) : (ttbr0 >> 48);
        g->pending_tlbi_gexit = false;
        g->tlbi_flushes++;
        vphone_t8110_ap_shadow_reset_asids_after_tlbi(&g->shadow, cur_asid);
        return guard_complete_gexit(g, &snap, pc, 0x00201400U, 0ULL, false);
    }

    /* 4. Pre-exec `genter #imm` interception (e.g. XNU calling SPTM before BootKC-rx VBAR page is exec). */
    if (g->watched_genter != 0ULL && pc == g->watched_genter) {
        (void)guard_disarm_bvr3(g);
        uint32_t word = 0U;
        uint64_t pte = 0ULL;
        bool has_word = false, has_pte = false;
        (void)guard_fetch_insn(g, pc, &word, &has_word, &pte, &has_pte);
        vphone_t8110_decoded_insn_t dec;
        vphone_t8110_ap_decode_insn(word, &dec);
        if (!has_word || dec.kind != VPHONE_T8110_INSN_GENTER) {
            return guard_stop_detail(g, "guestVector", pc, 0ULL, word, has_word, pte, has_pte, NULL, NULL);
        }
        uint64_t live_cpsr = 0ULL, enter_target = 0ULL;
        if (hv_vcpu_get_reg(g->vcpu, HV_REG_CPSR, &live_cpsr) != HV_SUCCESS ||
            snap.guarded ||
            !vphone_t8110_ap_sysregs_enter_gxf(g->ap_sysregs, g->cpu_id, dec.imm, pc + 4ULL, live_cpsr, &enter_target)) {
            return guard_stop_detail(g, "guestVector", pc, 0ULL, word, true, pte, has_pte, NULL, NULL);
        }
        (void)guard_get_sysreg(g, HV_SYS_REG_SP_EL1, &g->saved_el1.sp);
        (void)guard_get_sysreg(g, HV_SYS_REG_VBAR_EL1, &g->saved_el1.vbar);
        (void)guard_get_sysreg(g, HV_SYS_REG_ELR_EL1, &g->saved_el1.elr);
        (void)guard_get_sysreg(g, HV_SYS_REG_SPSR_EL1, &g->saved_el1.spsr);
        (void)guard_get_sysreg(g, HV_SYS_REG_ESR_EL1, &g->saved_el1.esr);
        (void)guard_get_sysreg(g, HV_SYS_REG_FAR_EL1, &g->saved_el1.far);
        guard_save_pac_bkeys(g, g->saved_el1_pac);
        g->el1_pac_keys_saved = true;
        if (g->gl1_pac_keys_saved) {
            guard_restore_pac_bkeys(g, g->saved_gl1_pac);
        }

        (void)guard_set_sysreg(g, HV_SYS_REG_SP_EL1, g->saved_gl1_sp);
        if (snap.vbar_gl1 != 0ULL) {
            (void)guard_set_sysreg(g, HV_SYS_REG_VBAR_EL1, snap.vbar_gl1);
            (void)guard_update_vbar(g, snap.vbar_gl1);
        }
        if (g->shadow_enabled && g->shadow.active) {
            if (!guard_activate_shadow(g, 0ULL, snap.sprr_perm_el1, true, false)) {
                return guard_stop_detail(g, "shadowRebuildFailed", pc, 0ULL, word, true, pte, has_pte, NULL, NULL);
            }
        }
        (void)guard_arm_sptm_vbar_read_if_needed(g);
        g->last_shadow_refresh_far = 0ULL;
        g->last_shadow_refresh_valid = false;
        (void)guard_set_sysreg(g, HV_SYS_REG_ESR_EL1, 0ULL);
        (void)guard_set_sysreg(g, HV_SYS_REG_ELR_EL1, 0ULL);
        (void)hv_vcpu_set_reg(g->vcpu, HV_REG_CPSR, 0x3c5ULL);
        (void)hv_vcpu_set_reg(g->vcpu, HV_REG_PC, enter_target);
        return VPHONE_T8110_GUARD_RESUMED;
    }

    /* Must be one of the 3 watched synchronous exception vectors. */
    if (pc != g->watched_vbar && pc != g->watched_vbar + 0x200ULL && pc != g->watched_vbar + 0x400ULL) {
        return guard_stop_detail(g, "unexpectedDebugExit", pc, 0ULL, 0U, false, 0ULL, false, NULL, NULL);
    }

    uint64_t esr = 0ULL, elr = 0ULL, spsr = 0ULL;
    if (!guard_get_sysreg(g, HV_SYS_REG_ESR_EL1, &esr) ||
        !guard_get_sysreg(g, HV_SYS_REG_ELR_EL1, &elr) ||
        !guard_get_sysreg(g, HV_SYS_REG_SPSR_EL1, &spsr)) {
        return guard_stop_detail(g, "internalError", pc, 0ULL, 0U, false, 0ULL, false, NULL, NULL);
    }
    const uint32_t ec = (uint32_t)((esr >> 26) & 0x3fU);
    uint32_t word = 0U;
    uint64_t elr_pte = 0ULL;
    bool has_word = false, has_elr_pte = false;
    (void)guard_fetch_insn(g, elr, &word, &has_word, &elr_pte, &has_elr_pte);

    /* 5. Lower-EL AArch64 synchronous vector (VBAR + 0x400):
     *    - Guarded GL1: GL0 TXM SVC into SPTM.
     *    - Normal EL1:  EL0 userspace syscalls (SVC #0x80) and EL0 page/FP/sync faults. */
    if (pc == g->watched_vbar + 0x400ULL) {
        if (g->shadow_enabled && snap.guarded && ec == 0x15U) {
            uint64_t far = 0ULL;
            (void)guard_get_sysreg(g, HV_SYS_REG_FAR_EL1, &far);
            (void)vphone_t8110_ap_sysregs_capture_lower_exception(g->ap_sysregs, g->cpu_id, esr, elr, spsr, far);
            if (!guard_activate_shadow(g, 0ULL, snap.sprr_perm_el1, true, false) ||
                !guard_set_lower_vector_armed(g, false)) {
                return guard_stop_detail(g, "shadowRebuildFailed", elr, 0ULL, word, has_word, elr_pte, has_elr_pte, NULL, NULL);
            }
            g->txm_svc_count++;
            g->last_shadow_refresh_far = 0ULL;
            g->last_shadow_refresh_valid = false;
            return VPHONE_T8110_GUARD_RESUMED;
        }
        if (!snap.guarded && g->ap_sysregs->profile.xnu_bootstrap) {
            /* HVF delivers the loader's SPRR_PERM_EL0 MRS/MSR as undefined
             * instructions. Share per-vCPU register state with EL1. */
            if (ec == 0U && has_word && (spsr & 0x1fU) == 0U && (snap.sprr_config & 1U)) {
                vphone_t8110_decoded_insn_t insn;
                vphone_t8110_ap_decode_insn(word, &insn);
                if (insn.kind == VPHONE_T8110_INSN_SYSREG &&
                    insn.sysreg.op0 == 3 && insn.sysreg.op1 == 6 && insn.sysreg.crn == 15 &&
                    insn.sysreg.crm == 1 && insn.sysreg.op2 == 5) {
                    uint64_t val = 0;
                    hv_reg_t rt = (hv_reg_t)(HV_REG_X0 + insn.sysreg.rt);
                    if (!insn.sysreg.is_read && insn.sysreg.rt != 31 &&
                        hv_vcpu_get_reg(g->vcpu, rt, &val) != HV_SUCCESS) {
                        return guard_stop_detail(g, "el0SprrOperand", elr, 0, word, true, elr_pte, has_elr_pte, NULL, NULL);
                    }
                    if (!insn.sysreg.is_read) {
                        if (!vphone_t8110_ap_el0_sprr_write_allowed(&snap, val)) goto forward_el0;
                        insn.sysreg.cpu_id = g->cpu_id;
                        if (snap.sprr_perm_el0 != val &&
                            (!vphone_t8110_ap_sysregs_hook(&insn.sysreg, &val, g->ap_sysregs) ||
                             !vphone_t8110_ap_guard_after_sysreg(g, &insn.sysreg, val))) {
                            return guard_stop_detail(g, "el0SprrWriteFailed", elr, 0, word, true, elr_pte, has_elr_pte,
                                                     "S3_6_C15_C1_5", NULL);
                        }
                    }
                    if ((insn.sysreg.is_read && insn.sysreg.rt != 31 &&
                         hv_vcpu_set_reg(g->vcpu, rt, snap.sprr_perm_el0) != HV_SUCCESS) ||
                        hv_vcpu_set_reg(g->vcpu, HV_REG_CPSR, spsr) != HV_SUCCESS ||
                        hv_vcpu_set_reg(g->vcpu, HV_REG_PC, elr + 4) != HV_SUCCESS) {
                        return guard_stop_detail(g, "el0SprrResumeFailed", elr, 0, word, true, elr_pte, has_elr_pte,
                                                 "S3_6_C15_C1_5", NULL);
                    }
                    g->last_shadow_refresh_valid = false;
                    return VPHONE_T8110_GUARD_RESUMED;
                }
            }
forward_el0:
            if ((ec == 0x20U || ec == 0x24U) && g->shadow_enabled && g->shadow.active) {
                uint64_t far = 0ULL, tcr = 0ULL;
                (void)guard_get_sysreg(g, HV_SYS_REG_FAR_EL1, &far);
                (void)guard_get_sysreg(g, HV_SYS_REG_TCR_EL1, &tcr);
                if (!g->last_shadow_refresh_valid || far != g->last_shadow_refresh_far ||
                    g->last_shadow_refresh_guarded != false) {
                    uint64_t gpa = 0ULL, gpte = 0ULL;
                    if (vphone_t8110_ap_lookup_leaf(far, tcr, g->shadow.guest_ttbr0, g->shadow.guest_ttbr1,
                                                    guard_ram_read_u64, (void *)g, &gpa, &gpte) &&
                        vphone_t8110_ap_shadow_translate_leaf(gpte, snap.sprr_perm_el0, snap.sprr_perm_el1, false) != 0ULL) {
                        g->last_shadow_refresh_far = far;
                        g->last_shadow_refresh_guarded = false;
                        g->last_shadow_refresh_valid = true;
                        vphone_t8110_ap_shadow_invalidate_cache(&g->shadow);
                        if (!guard_activate_shadow(g, snap.sprr_perm_el0, snap.sprr_perm_el1, false, false)) {
                            return guard_stop_detail(g, "shadowRebuildFailed", elr, far, word, has_word, elr_pte, has_elr_pte, NULL, NULL);
                        }
                        (void)hv_vcpu_set_reg(g->vcpu, HV_REG_CPSR, spsr);
                        (void)guard_set_sysreg(g, HV_SYS_REG_ESR_EL1, 0ULL);
                        (void)guard_set_sysreg(g, HV_SYS_REG_ELR_EL1, 0ULL);
                        (void)hv_vcpu_set_reg(g->vcpu, HV_REG_PC, elr);
                        return VPHONE_T8110_GUARD_RESUMED;
                    }
                }
            }
            uint32_t vec_word = 0U;
            bool has_vec = false;
            (void)guard_fetch_insn(g, pc, &vec_word, &has_vec, NULL, NULL);
            if (has_vec && (vec_word & 0xfc000000U) == 0x14000000U) {
                int64_t imm26 = (int64_t)((int32_t)(vec_word << 6) >> 6);
                uint64_t target_pc = (uint64_t)((int64_t)pc + imm26 * 4LL);
                if (ec == 0x15U) {
                    g->el0_svc_count++;
                    if (g->trace_el0) {
                        uint64_t call = 0;
                        (void)hv_vcpu_get_reg(g->vcpu, HV_REG_X16, &call);
                        /* A syscall entry is only a request. Guest logs must confirm the outcome. */
                        if (call == 244 || call == 59 || call == 521) {
                            uint64_t va = 0;
                            char arg[160] = "";
                            hv_reg_t rt = call == 244 ? HV_REG_X1 : call == 521 ? HV_REG_X4 : HV_REG_X0;
                            (void)hv_vcpu_get_reg(g->vcpu, rt, &va);
                            guard_read_guest_cstring(g, va, arg, sizeof(arg));
                            fprintf(stderr, "[EL0 cpu=%u] %s %s\n", g->cpu_id,
                                    call == 244 ? "posix_spawn" : call == 59 ? "execve" : "abort_with_payload", arg);
                        }
                    }
                } else {
                    g->el0_fault_count++;
                    if (g->trace_el0 && ec == 0) {
                        fprintf(stderr, "[EL0 cpu=%u] undefined pc=0x%llx word=0x%08x\n", g->cpu_id, elr, word);
                    }
                }
                g->last_shadow_refresh_far = 0ULL;
                g->last_shadow_refresh_valid = false;
                (void)hv_vcpu_set_reg(g->vcpu, HV_REG_PC, target_pc);
                return VPHONE_T8110_GUARD_RESUMED;
            }
        }
        uint64_t far = 0ULL, fault_pte = elr_pte;
        bool has_fault_pte = has_elr_pte;
        (void)guard_get_sysreg(g, HV_SYS_REG_FAR_EL1, &far);
        if (ec == 0x24U || ec == 0x25U) {
            (void)guard_fetch_insn(g, far, NULL, NULL, &fault_pte, &has_fault_pte);
        }
        return guard_stop_detail(g, "guestLowerVector", elr, far, word, has_word, fault_pte, has_fault_pte, NULL, NULL);
    }

    /* 6. Dynamic shadow refresh when SPTM mapped a fresh page into guest TTBR1/TTBR0 while shadow is active. */
    if ((ec == 0x25U || ec == 0x21U) && g->shadow_enabled && g->shadow.active &&
        (snap.guarded || g->keep_shadow_on_exit)) {
        uint64_t far = 0ULL;
        (void)guard_get_sysreg(g, HV_SYS_REG_FAR_EL1, &far);
        /* A nested abort fetching the synchronous vector has already lost
         * the original frame. Report its real ESR and PC before any retry. */
        if (snap.guarded && ec == 0x21U && pc == elr && elr == far) {
            return guard_stop_detail(g, "guardVectorFetch", elr, far, word, has_word,
                                     elr_pte, has_elr_pte, NULL, NULL);
        }
        if (!g->last_shadow_refresh_valid || far != g->last_shadow_refresh_far ||
            g->last_shadow_refresh_guarded != snap.guarded) {
            g->last_shadow_refresh_far = far;
            g->last_shadow_refresh_guarded = snap.guarded;
            g->last_shadow_refresh_valid = true;
            vphone_t8110_ap_shadow_invalidate_cache(&g->shadow);
            const uint64_t eff_sprr0 = snap.guarded ? 0ULL : snap.sprr_perm_el0;
            if (!guard_activate_shadow(g, eff_sprr0, snap.sprr_perm_el1, snap.guarded, false)) {
                return guard_stop_detail(g, "shadowRebuildFailed", elr, far, word, has_word, elr_pte, has_elr_pte, NULL, NULL);
            }
            (void)hv_vcpu_set_reg(g->vcpu, HV_REG_CPSR, spsr);
            (void)guard_set_sysreg(g, HV_SYS_REG_ESR_EL1, 0ULL);
            if (snap.guarded) {
                (void)guard_set_sysreg(g, HV_SYS_REG_ELR_EL1, snap.elr_gl1);
                (void)guard_set_sysreg(g, HV_SYS_REG_SPSR_EL1, snap.spsr_gl1);
            } else {
                (void)guard_set_sysreg(g, HV_SYS_REG_ELR_EL1, 0ULL);
            }
            (void)hv_vcpu_set_reg(g->vcpu, HV_REG_PC, elr);
            return VPHONE_T8110_GUARD_RESUMED;
        }
    }

    /* 6b. Forward normal-EL1 non-UNDEF synchronous exceptions (e.g. XNU copyio/probe faults) to guest vector. */
    if (!snap.guarded && ec != 0x00U && g->ap_sysregs->profile.xnu_bootstrap) {
        uint32_t vec_word = 0U;
        bool has_vec = false;
        (void)guard_fetch_insn(g, pc, &vec_word, &has_vec, NULL, NULL);
        if (has_vec && (vec_word & 0xfc000000U) == 0x14000000U) {
            int64_t imm26 = (int64_t)((int32_t)(vec_word << 6) >> 6);
            uint64_t target_pc = (uint64_t)((int64_t)pc + imm26 * 4LL);
            g->last_shadow_refresh_far = 0ULL;
            g->last_shadow_refresh_valid = false;
            g->last_forwarded_fault_pc = elr;
            g->last_forwarded_fault_esr = esr;
            (void)guard_get_sysreg(g, HV_SYS_REG_FAR_EL1, &g->last_forwarded_fault_far);
            g->guest_sync_vectors_forwarded++;
            (void)hv_vcpu_set_reg(g->vcpu, HV_REG_PC, target_pc);
            return VPHONE_T8110_GUARD_RESUMED;
        }
    }

    /* 7. UNDEF (ec == 0x00) at EL1 SP0/SPx: emulate EL2 sysregs and GXF genter/gexit. */
    if (ec != 0x00U || !has_word) {
        uint64_t far = 0ULL, fault_pte = elr_pte;
        bool has_fault_pte = has_elr_pte;
        (void)guard_get_sysreg(g, HV_SYS_REG_FAR_EL1, &far);
        if (ec == 0x24U || ec == 0x25U) {
            (void)guard_fetch_insn(g, far, NULL, NULL, &fault_pte, &has_fault_pte);
        }
        return guard_stop_detail(g, "guestVector", elr, far, word, has_word, fault_pte, has_fault_pte, NULL, NULL);
    }

    vphone_t8110_decoded_insn_t dec;
    vphone_t8110_ap_decode_insn(word, &dec);

    switch (dec.kind) {
    case VPHONE_T8110_INSN_SYSREG: {
        char reg_name[32];
        snprintf(reg_name, sizeof(reg_name), "S%u_%u_C%u_C%u_%u",
                 dec.sysreg.op0, dec.sysreg.op1, dec.sysreg.crn, dec.sysreg.crm, dec.sysreg.op2);
        const hv_reg_t operand = (hv_reg_t)(HV_REG_X0 + dec.sysreg.rt);
        if (dec.sysreg.is_read) {
            uint64_t val = 0ULL;
            if (!vphone_t8110_ap_sysregs_read_el2(g->ap_sysregs, g->cpu_id, &dec.sysreg, &val)) {
                return guard_stop_detail(g, "guestVector", elr, 0ULL, word, true, elr_pte, has_elr_pte, reg_name, NULL);
            }
            if (dec.sysreg.rt != 31U) {
                (void)hv_vcpu_set_reg(g->vcpu, operand, val);
            }
        } else {
            uint64_t val = 0ULL;
            if (dec.sysreg.rt != 31U) {
                (void)hv_vcpu_get_reg(g->vcpu, operand, &val);
            }
            if (!vphone_t8110_ap_sysregs_write_el2(g->ap_sysregs, g->cpu_id, &dec.sysreg, val)) {
                return guard_stop_detail(g, "guestVector", elr, 0ULL, word, true, elr_pte, has_elr_pte, reg_name, NULL);
            }
        }
        (void)hv_vcpu_set_reg(g->vcpu, HV_REG_CPSR, spsr);
        (void)guard_set_sysreg(g, HV_SYS_REG_ESR_EL1, 0ULL);
        if (snap.guarded) {
            (void)guard_set_sysreg(g, HV_SYS_REG_ELR_EL1, snap.elr_gl1);
            (void)guard_set_sysreg(g, HV_SYS_REG_SPSR_EL1, snap.spsr_gl1);
        } else {
            (void)guard_set_sysreg(g, HV_SYS_REG_ELR_EL1, 0ULL);
        }
        (void)hv_vcpu_set_reg(g->vcpu, HV_REG_PC, elr + 4ULL);
        return VPHONE_T8110_GUARD_RESUMED;
    }

    case VPHONE_T8110_INSN_GENTER: {
        uint64_t enter_target = 0ULL;
        if (snap.guarded ||
            !vphone_t8110_ap_sysregs_enter_gxf(g->ap_sysregs, g->cpu_id, dec.imm, elr + 4ULL, spsr, &enter_target)) {
            return guard_stop_detail(g, "guestVector", elr, 0ULL, word, true, elr_pte, has_elr_pte, NULL, NULL);
        }
        (void)guard_get_sysreg(g, HV_SYS_REG_SP_EL1, &g->saved_el1.sp);
        (void)guard_get_sysreg(g, HV_SYS_REG_VBAR_EL1, &g->saved_el1.vbar);
        g->saved_el1.elr = 0ULL;
        g->saved_el1.spsr = 0ULL;
        g->saved_el1.esr = 0ULL;
        (void)guard_get_sysreg(g, HV_SYS_REG_FAR_EL1, &g->saved_el1.far);
        guard_save_pac_bkeys(g, g->saved_el1_pac);
        g->el1_pac_keys_saved = true;
        if (g->gl1_pac_keys_saved) {
            guard_restore_pac_bkeys(g, g->saved_gl1_pac);
        }

        (void)guard_set_sysreg(g, HV_SYS_REG_SP_EL1, g->saved_gl1_sp);
        if (snap.vbar_gl1 != 0ULL) {
            (void)guard_set_sysreg(g, HV_SYS_REG_VBAR_EL1, snap.vbar_gl1);
            (void)guard_update_vbar(g, snap.vbar_gl1);
        }
        if (g->shadow_enabled && g->shadow.active) {
            if (!guard_activate_shadow(g, 0ULL, snap.sprr_perm_el1, true, false)) {
                return guard_stop_detail(g, "shadowRebuildFailed", elr, 0ULL, word, true, elr_pte, has_elr_pte, NULL, NULL);
            }
        }
        (void)guard_arm_sptm_vbar_read_if_needed(g);
        g->last_shadow_refresh_far = 0ULL;
        g->last_shadow_refresh_valid = false;
        (void)guard_set_sysreg(g, HV_SYS_REG_ESR_EL1, 0ULL);
        (void)guard_set_sysreg(g, HV_SYS_REG_ELR_EL1, 0ULL);
        (void)hv_vcpu_set_reg(g->vcpu, HV_REG_CPSR, 0x3c5ULL);
        (void)hv_vcpu_set_reg(g->vcpu, HV_REG_PC, enter_target);
        return VPHONE_T8110_GUARD_RESUMED;
    }

    case VPHONE_T8110_INSN_GEXIT: {
        if (g->keep_shadow_on_exit && g->shadow_enabled && g->shadow.tlbi_needed &&
            g->sptm_tlbi_va != 0ULL && snap.guarded && snap.elr_gl1 != 0ULL) {
            if (!guard_arm_sptm_tlbi(g)) {
                return guard_stop_detail(g, "tlbiArmFailed", elr, 0ULL, word, true, elr_pte, has_elr_pte, NULL, NULL);
            }
            g->pending_tlbi_gexit = true;
            (void)hv_vcpu_set_reg(g->vcpu, HV_REG_CPSR, 0x3c5ULL);
            (void)hv_vcpu_set_reg(g->vcpu, HV_REG_PC, g->sptm_tlbi_va);
            return VPHONE_T8110_GUARD_RESUMED;
        }
        return guard_complete_gexit(g, &snap, elr, word, elr_pte, has_elr_pte);
    }

    case VPHONE_T8110_INSN_APPLE_BARRIER: {
        __asm__ volatile("dsb ish" ::: "memory");
        (void)hv_vcpu_set_reg(g->vcpu, HV_REG_CPSR, spsr);
        (void)guard_set_sysreg(g, HV_SYS_REG_ESR_EL1, 0ULL);
        if (snap.guarded) {
            (void)guard_set_sysreg(g, HV_SYS_REG_ELR_EL1, snap.elr_gl1);
            (void)guard_set_sysreg(g, HV_SYS_REG_SPSR_EL1, snap.spsr_gl1);
        } else {
            (void)guard_set_sysreg(g, HV_SYS_REG_ELR_EL1, 0ULL);
        }
        (void)hv_vcpu_set_reg(g->vcpu, HV_REG_PC, elr + 4ULL);
        return VPHONE_T8110_GUARD_RESUMED;
    }

    case VPHONE_T8110_INSN_OTHER:
    default: {
        char panic_buf[256] = "";
        if (word == 0xe7ffdeffU) {
            uint64_t x1 = 0ULL, x2 = 0ULL, x3 = 0ULL, x7 = 0ULL;
            (void)hv_vcpu_get_reg(g->vcpu, HV_REG_X1, &x1);
            (void)hv_vcpu_get_reg(g->vcpu, HV_REG_X2, &x2);
            (void)hv_vcpu_get_reg(g->vcpu, HV_REG_X3, &x3);
            (void)hv_vcpu_get_reg(g->vcpu, HV_REG_X7, &x7);
            char raw_str[192] = "";
            if (guard_read_guest_cstring(g, x2, raw_str, sizeof(raw_str)) ||
                guard_read_guest_cstring(g, x1, raw_str, sizeof(raw_str))) {
                if (x7 != 0ULL) {
                    uint64_t va0 = 0ULL, va1 = 0ULL;
                    bool has_va = false;
                    uint64_t tcr = 0ULL, ttbr0 = 0ULL, ttbr1 = 0ULL;
                    if (x3 != 0ULL && (x3 & 7ULL) == 0ULL &&
                        guard_get_sysreg(g, HV_SYS_REG_TCR_EL1, &tcr) &&
                        guard_get_sysreg(g, HV_SYS_REG_TTBR0_EL1, &ttbr0) &&
                        guard_get_sysreg(g, HV_SYS_REG_TTBR1_EL1, &ttbr1)) {
                        uint64_t pa0 = 0ULL, pa1 = 0ULL, pte0 = 0ULL, pte1 = 0ULL;
                        if (vphone_t8110_ap_lookup_leaf(x3, tcr, ttbr0, ttbr1,
                                                        guard_ram_read_u64, (void *)g, &pa0, &pte0) &&
                            vphone_t8110_ap_lookup_leaf(x3 + 8ULL, tcr, ttbr0, ttbr1,
                                                        guard_ram_read_u64, (void *)g, &pa1, &pte1) &&
                            guard_ram_read_u64(pa0, &va0, g) &&
                            guard_ram_read_u64(pa1, &va1, g)) {
                            has_va = true;
                        }
                    }
                    if (has_va) {
                        uint64_t p0 = va0, p1 = va1, arguments = x3;
                        /* DebuggerTrapWithState passes x3 = &va_list (so va0 points to the caller's stack varargs). */
                        if (va0 >= 0xffffff8000000000ULL && (va0 & 7ULL) == 0ULL &&
                            va1 >= 0xffffff8000000000ULL && va1 > va0 && va1 - va0 <= 0x200ULL) {
                            uint64_t dpa0 = 0ULL, dpa1 = 0ULL, dpte0 = 0ULL, dpte1 = 0ULL;
                            uint64_t dv0 = 0ULL, dv1 = 0ULL;
                            if (vphone_t8110_ap_lookup_leaf(va0, tcr, ttbr0, ttbr1,
                                                            guard_ram_read_u64, (void *)g, &dpa0, &dpte0) &&
                                vphone_t8110_ap_lookup_leaf(va0 + 8ULL, tcr, ttbr0, ttbr1,
                                                            guard_ram_read_u64, (void *)g, &dpa1, &dpte1) &&
                                guard_ram_read_u64(dpa0, &dv0, g) &&
                                guard_ram_read_u64(dpa1, &dv1, g)) {
                                p0 = dv0;
                                p1 = dv1;
                                arguments = va0;
                            }
                        }
                        char s0[48] = "", s1[48] = "";
                        bool has_s0 = (p0 >= 0xffffff8000000000ULL) &&
                                      guard_read_guest_cstring(g, p0, s0, sizeof(s0));
                        bool has_s1 = (p1 >= 0xffffff8000000000ULL) &&
                                      guard_read_guest_cstring(g, p1, s1, sizeof(s1));
                        if (strstr(raw_str, "Spinlock[%p] timeout after %llu ticks; current owner: %p (on cpu %d)")) {
                            uint64_t details[5] = {0};
                            size_t i = 0;
                            for (; i < 5; ++i) {
                                uint64_t pa, pte;
                                if (!vphone_t8110_ap_lookup_leaf(arguments + 16 + i * 8, tcr, ttbr0, ttbr1,
                                                                 guard_ram_read_u64, g, &pa, &pte) ||
                                    !guard_ram_read_u64(pa, &details[i], g)) break;
                            }
                            if (i == 5) {
                                snprintf(panic_buf, sizeof(panic_buf), "Spinlock[%p] timeout after %llu ticks "
                                         "owner=0x%llx cpu=%d start=%llu now=%llu timeout=%llu caller=0x%llx",
                                         (void *)(uintptr_t)p0, p1, details[0], (int)details[1],
                                         details[2], details[3], details[4], x7);
                            } else {
                                snprintf(panic_buf, sizeof(panic_buf), "%s", raw_str);
                            }
                        } else if (has_s1 && strstr(raw_str, "exit reason namespace %d subcode 0x%llx")) {
                            uint64_t reason[3] = {0};
                            for (size_t i = 0; i < 3; ++i) {
                                uint64_t pa, pte;
                                if (!vphone_t8110_ap_lookup_leaf(arguments + 16 + i * 8, tcr, ttbr0, ttbr1,
                                                                 guard_ram_read_u64, g, &pa, &pte) ||
                                    !guard_ram_read_u64(pa, &reason[i], g)) break;
                            }
                            char desc[144] = "";
                            guard_read_guest_cstring(g, reason[2], desc, sizeof(desc));
                            snprintf(panic_buf, sizeof(panic_buf), "%.16s%s%.47s namespace=%u subcode=0x%llx %.140s",
                                     s0, has_s0 ? " " : "", s1, (unsigned)reason[0], reason[1], desc);
                        } else if (has_s0 && has_s1) {
                            snprintf(panic_buf, sizeof(panic_buf), "%.120s [caller=0x%llx a0='%s' a1='%s']",
                                     raw_str, (unsigned long long)x7, s0, s1);
                        } else if (has_s0) {
                            snprintf(panic_buf, sizeof(panic_buf), "%.120s [caller=0x%llx a0='%s' a1=0x%llx]",
                                     raw_str, (unsigned long long)x7, s0, (unsigned long long)p1);
                        } else {
                            snprintf(panic_buf, sizeof(panic_buf), "%s [caller=0x%llx a0=0x%llx a1=0x%llx]",
                                     raw_str, (unsigned long long)x7,
                                     (unsigned long long)p0, (unsigned long long)p1);
                        }
                    } else {
                        snprintf(panic_buf, sizeof(panic_buf), "%s [caller=0x%llx]",
                                 raw_str, (unsigned long long)x7);
                    }
                } else {
                    snprintf(panic_buf, sizeof(panic_buf), "%s", raw_str);
                }
                if (strncmp(raw_str, "%s at pc ", 9U) == 0 && g->last_forwarded_fault_pc != 0ULL) {
                    snprintf(panic_buf, sizeof(panic_buf),
                             "faultPC=0x%llx esr=0x%llx far=0x%llx [caller=0x%llx] %.120s",
                             (unsigned long long)g->last_forwarded_fault_pc,
                             (unsigned long long)g->last_forwarded_fault_esr,
                             (unsigned long long)g->last_forwarded_fault_far,
                             (unsigned long long)x7, raw_str);
                }
            }
        }
        return guard_stop_detail(g, "guestVector", elr, 0ULL, word, true, elr_pte, has_elr_pte,
                                 NULL, panic_buf[0] ? panic_buf : NULL);
    }
    }
}

void vphone_t8110_ap_guard_record_stop(vphone_t8110_ap_guard_t *g,
                                       const char *reason,
                                       uint64_t pc,
                                       uint64_t ipa,
                                       const char *sysreg_or_null) {
    if (!g) return;
    uint32_t word = 0U;
    uint64_t pte = 0ULL;
    bool has_word = false, has_pte = false;
    (void)guard_fetch_insn(g, pc, &word, &has_word, &pte, &has_pte);
    (void)guard_stop_detail(g, reason, pc, ipa, word, has_word, pte, has_pte, sysreg_or_null, NULL);
}

void vphone_t8110_ap_guard_snapshot_stats(const vphone_t8110_ap_guard_t *g,
                                          vphone_t8110_ap_guard_stats_t *out) {
    if (!g || !out) return;
    guard_populate_stats(g, out);
}
