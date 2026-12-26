/*
 * Apple T8110 (D16AP / iPhone14,4 — iOS 27.0 24A437) Direct SPTM + TXM + XNU Boot Loader
 */

#ifndef HW_ARM_APPLE_SILICON_T8110_BOOT_H
#define HW_ARM_APPLE_SILICON_T8110_BOOT_H

#include "qemu/osdep.h"
#include "hw/arm/apple-silicon/dt.h"
#include "system/ohv.h"
#include "system/ohv_sep_t8110.h"

typedef struct T8110DirectBootConfig {
    const char *fw_dir;          /* IPSW root or raw directory containing sptm, txm, kc, dt, trustcache */
    const char *ramdisk_path;    /* Optional RestoreRamDisk DMG (raw or IM4P) */
    const char *trustcache_path; /* Optional explicit trustcache path */
    const char *cmdline;         /* Kernel boot-args string */
    uint64_t    ecid;
    uint32_t    num_cpus;

    uint8_t    *rom_aperture_ptr; /* 0x0010_0000 1 MiB OpenAVB + .handoff + stack */
    uint8_t    *dram_ptr;         /* 0x8_0000_0000 shared DRAM */
    uint64_t    dram_base;
    uint64_t    dram_size;
    uint8_t    *shadow_ptr;       /* 0x9_0000_0000 Shadow TTBR0 + CodeCopy arena */
    uint64_t    shadow_base;
    uint64_t    shadow_size;

    OHVSEPT8110 *sep;            /* Optional live OpenSEP -> SEPOS worker */
} T8110DirectBootConfig;

/*
 * Loads sptm.t8110.release + txm.iphoneos.release + kernelcache.release.iphone14 +
 * DeviceTree.d16ap + trustcache (+ optional ramdisk & sepfw) in exact CTRR-A
 * physical order, mutates & serializes the Apple DeviceTree, writes iOS 27
 * boot_args (0x488 bytes), arms OpenAVB .handoff (0x0017_0000), and returns
 * the parsed AppleDTNode* tree so machine_init can wire SoC peripherals.
 */
AppleDTNode *t8110_prepare_direct_boot(const T8110DirectBootConfig *cfg,
                                       OHVBootImages *out_imgs);

#endif /* HW_ARM_APPLE_SILICON_T8110_BOOT_H */
