/*
 * Apple T8110 SoC (A15 Bionic — iPhone 13 mini / D16AP / iPhone14,4) QEMU Machine
 *
 * Stage 1:
 *   - Instantiates T8110 40-bit physical address space on QEMU + OHV (-accel ohv)
 *   - Boots OpenAVB.bin on AP vCPU 0 (EL2h @ 0x0010_0000) alongside live
 *     OpenSEP.bin (PLATFORM=t8110) in t8110-sep-worker (Hypervisor.framework)
 *   - Emulates AVP Platform Identity (chip-id=0x8110, board-id=0x08, ECID),
 *     Entropy slots (0x0060_0000), SimpleVirtio Root/Utility Block (0x3000_0000 /
 *     0x3001_0000, supporting HUFA LLB normal boot), SimpleVirtio USB (0x3010_0000),
 *     AKF Mailbox (0x3025_0000), T8110 SIDP (0x2_3D2E_0000 + warm-boot 0x2_3D2E_4804),
 *     T8110 PMGR Scratch (0x2_3B73_0000), dart-sep (0x2_5D2C_0000), and Early/S5L/
 *     DockChannel Serial Consoles.
 *
 * Stage 2:
 *   - Loads 24A437 sptm.t8110.release + txm.iphoneos.release + kc.iphone14 +
 *     DeviceTree.d16ap + trustcache in strict CTRR-A physical order
 *   - Invokes OpenAVB 0x0017_0000 sptm_handoff in Guest EL2h -> OHV static
 *     binary translator & Shadow TTBR0_EL2 -> SPTM -> TXM -> XNU
 *   - Emulates AppleInterruptControllerV2 (aic,2 @ 0x2_3b0c_0000 + aic-timebase),
 *     AppleT8110PMGR (all 25 SoC power/PLL/APSC clusters), AppleWDT, AppleGPIO,
 *     Gen2 AppleSPMI + PMU (0x2_3d71_4000), and AppleASCWrapV4 SMC (0x2_3e40_0000).
 */

#include "qemu/osdep.h"
#include "qapi/error.h"
#include "qapi/visitor.h"
#include "qemu/error-report.h"
#include "qemu/log.h"
#include "qemu/main-loop.h"
#include "qemu/notify.h"
#include "qemu/units.h"
#include "hw/boards.h"
#include "hw/core/cpu.h"
#include "hw/gpio/apple_gpio.h"
#include "hw/i2c/apple_i2c.h"
#include "hw/intc/apple_aic2.h"
#include "hw/irq.h"
#include "hw/misc/apple-silicon/a7iop/core.h"
#include "hw/misc/apple-silicon/a7iop/mailbox/core.h"
#include "hw/misc/apple-silicon/aes.h"
#include "hw/misc/apple-silicon/smc.h"
#include "hw/qdev-properties.h"
#include "hw/sysbus.h"
#include "hw/usb/apple_typec.h"
#include "hw/watchdog/apple_wdt.h"
#include "system/address-spaces.h"
#include "system/dma.h"
#include "system/memory.h"
#include "system/ohv.h"
#include "system/reset.h"
#include "system/runstate.h"
#include "system/system.h"
#include "target/arm/cpu.h"
#include "hw/arm/apple-silicon/dt.h"
#include "hw/arm/apple-silicon/t8110.h"
#include "hw/arm/apple-silicon/t8110_boot.h"

#include "system/ohv_sep_t8110.h"

#include <CommonCrypto/CommonDigest.h>
#include <sys/mman.h>
#include <time.h>

typedef struct SimpleVirtioBlkState {
    uint32_t ack;
    uint32_t drv_status;
    uint32_t done;
    uint64_t desc_ipa;
    uint8_t *backing;
    size_t   backing_size;
} SimpleVirtioBlkState;

typedef struct SimpleVirtioUSBState {
    uint32_t ack;
    uint32_t drv_status;
    uint32_t queue_sel;
    uint64_t desc_ipa[2];
} SimpleVirtioUSBState;

/* Gen2 AppleSPMI + PMU state (nub-spmi0/1, aop-spmi0/1) */
typedef struct T8110SPMIState {
    uint32_t rsp_fifo[64];
    uint32_t rsp_head;
    uint32_t rsp_count;
    uint32_t int_en[9];
    uint32_t int_sts[9];
    uint32_t pending_cmd;
    uint32_t pending_rem_words;
    uint8_t  pmu_regs[0x10000];
    qemu_irq irq;
} T8110SPMIState;

#define T8110_NUM_PMGR_CLUSTERS 26
#define T8110_DART_NUM_SIDS     16

#define TYPE_T8110_DART_IOMMU "t8110-dart-iommu"
OBJECT_DECLARE_SIMPLE_TYPE(T8110DARTIOMMU, T8110_DART_IOMMU)

typedef struct T8110DARTState T8110DARTState;

struct T8110DARTIOMMU {
    IOMMUMemoryRegion iommu;
    T8110DARTState   *dart;
    uint32_t          sid;
};

struct T8110DARTState {
    MemoryRegion   mr;
    uint32_t       regs[0x1000];
    T8110DARTIOMMU iommus[T8110_DART_NUM_SIDS];
    OHVSEPT8110   *notify_sep;
};

struct AppleT8110MachineState {
    MachineState parent_obj;

    /* Machine CLI properties */
    char    *avp_rom_path;
    char    *sep_rom_path;
    char    *sepfw_path;
    char    *llb_path;
    char    *util_blk_path;
    char    *fw_dir;
    char    *ramdisk_path;
    char    *trustcache_path;
    char    *cmdline;
    char    *usb_conn_addr;
    char    *exit_milestone;
    uint64_t ecid;
    bool     force_dfu;
    bool     exit_on_dfu_ready;

    /* CPUs & Interrupt Controller */
    ARMCPU         *cpus[T8110_MAX_CPUS];
    AppleAIC2State *aic2;
    AppleDTNode    *dt_root;
    OHVBootImages   boot_imgs;

    /* RAM / ROM MemoryRegions */
    MemoryRegion mr_avp_rom_aperture;
    MemoryRegion mr_avp_entropy;
    MemoryRegion mr_work_ram;
    MemoryRegion mr_sram;
    MemoryRegion mr_dram;
    MemoryRegion mr_shadow;

    /* MMIO MemoryRegions */
    MemoryRegion mr_avp_plat;
    MemoryRegion mr_early_uart;
    MemoryRegion mr_pvpanic;
    MemoryRegion mr_svirt_root;
    MemoryRegion mr_svirt_util;
    MemoryRegion mr_svirt_usb;
    MemoryRegion mr_akf_mbox;
    MemoryRegion mr_sidp;
    MemoryRegion mr_pmgr_scratch;
    MemoryRegion mr_pmgr_main;
    MemoryRegion mr_pmgr_mini;
    MemoryRegion mr_pmgr_clusters[T8110_NUM_PMGR_CLUSTERS];
    T8110DARTState dart_sep;
    T8110DARTState dart_sio;
    T8110DARTState dart_usb;
    MemoryRegion mr_sart_ans;
    MemoryRegion mr_sart_ans_ext;
    MemoryRegion mr_amcc;
    MemoryRegion mr_uart0;
    MemoryRegion mr_dock_uart_fifo;
    MemoryRegion mr_dock_uart_cfg;
    MemoryRegion mr_spmi[4];
    MemoryRegion mr_spmi_arb[4];
    MemoryRegion mr_sep_mbox_v4;

    uint8_t *dram_shared_ptr;
    uint64_t dram_size;
    int      dram_fd;
    uint8_t *work_ram_shared_ptr;
    int      work_ram_fd;

    /* Platform & SoC register state */
    uint32_t plat_regs[0x1000];
    uint32_t sidp_regs[0x2000];
    uint32_t pmgr_scratch_regs[0x1000];
    uint32_t sart_ans_regs[0x3000];
    uint32_t *pmgr_main_regs; /* 0xcc000 bytes */
    uint32_t *pmgr_mini_regs; /* 0x7c000 bytes */
    uint8_t  *amcc_regs;      /* 0x100000 bytes (4 planes * 0x40000) */

    SimpleVirtioBlkState svirt_root;
    SimpleVirtioBlkState svirt_util;
    SimpleVirtioUSBState svirt_usb;
    T8110SPMIState       spmi[4];
    uint32_t             uart0_regs[16];
    qemu_irq             uart0_irq;

    /* Live OpenSEP (PLATFORM=t8110) Co-Processor VM */
    OHVSEPT8110 *sep;
    AppleA7IOP  *sep_iop;
    AppleA7IOPMessage *sep_tx_pending;
    QEMUBH      *sep_rx_bh;
    atomic_bool  sep_disconnected;
    uint32_t     shm_sep_trace_cnt;
    bool         reset_done;
    Notifier     exit_notifier;

    /* Console line match tracker for automated verification */
    char     console_line[512];
    size_t   console_line_len;
    bool     saw_sep_bootstrap_complete;
    bool     milestone_triggered;
};

/* ==================== Serial Console Output & Milestone Detector ==================== */

static void t8110_request_clean_shutdown(AppleT8110MachineState *s, const char *tag)
{
    if (s->milestone_triggered) {
        return;
    }
    s->milestone_triggered = true;
    fprintf(stderr, "\n[%s] Verified milestone reached cleanly "
            "(sep_bootstrap=%d, in_sepos=%d, sep_last_pc=0x%llx, "
            "sep_to_ap_msgs=%llu, ap_to_sep_msgs=%llu, "
            "sidp_flags=0x%x, pmgr_soc_state=0x%x) — requesting clean exit.\n",
            tag,
            (int)s->saw_sep_bootstrap_complete,
            s->sep ? (int)atomic_load(&ohv_sep_t8110_shared(s->sep)->in_sepos) : 0,
            s->sep ? (unsigned long long)atomic_load(&ohv_sep_t8110_shared(s->sep)->last_pc) : 0ULL,
            s->sep ? (unsigned long long)atomic_load(&ohv_sep_t8110_shared(s->sep)->sep_to_ap_msgs) : 0ULL,
            s->sep ? (unsigned long long)atomic_load(&ohv_sep_t8110_shared(s->sep)->ap_to_sep_msgs) : 0ULL,
            s->sidp_regs[0x84 / 4],
            s->pmgr_scratch_regs[0]);
    qemu_system_shutdown_request(SHUTDOWN_CAUSE_GUEST_SHUTDOWN);
    if (current_cpu) {
        cpu_exit(current_cpu);
    }
}

static void t8110_console_putc(AppleT8110MachineState *s, uint8_t ch)
{
    putchar(ch);
    fflush(stdout);

    if (ch == '\n' || s->console_line_len >= sizeof(s->console_line) - 1) {
        s->console_line[s->console_line_len] = '\0';
        if (strstr(s->console_line, "OpenBootROM: SEP bootstrap complete") != NULL) {
            s->saw_sep_bootstrap_complete = true;
        }
        if (s->exit_milestone && s->exit_milestone[0] &&
            strstr(s->console_line, s->exit_milestone) != NULL) {
            t8110_request_clean_shutdown(s, "T8110-MILESTONE");
        } else if (s->exit_on_dfu_ready &&
                   (strstr(s->console_line, "OpenBootROM: [dfu] ready for image upload") != NULL ||
                    strstr(s->console_line, "OpenBootROM: [handoff] entering installed firmware") != NULL)) {
            t8110_request_clean_shutdown(s, "T8110-STAGE1");
        }
        s->console_line_len = 0;
    } else if (ch != '\r') {
        s->console_line[s->console_line_len++] = (char)ch;
    }
}

static uint64_t early_uart_read(void *opaque, hwaddr addr, unsigned size)
{
    (void)opaque;
    (void)addr;
    (void)size;
    return 0;
}

static void early_uart_write(void *opaque, hwaddr addr, uint64_t val, unsigned size)
{
    (void)size;
    AppleT8110MachineState *s = opaque;
    if (addr == 0) {
        t8110_console_putc(s, (uint8_t)(val & 0xffU));
    }
}

static const MemoryRegionOps early_uart_ops = {
    .read = early_uart_read,
    .write = early_uart_write,
    .endianness = DEVICE_LITTLE_ENDIAN,
};

/* Samsung S5L UART (uart0 @ 0x2_3520_0000, AICv2 IRQ 639) */
static void s5l_uart_update_irq(AppleT8110MachineState *s)
{
    if (!s->uart0_irq) {
        return;
    }
    uint32_t ucon    = s->uart0_regs[0x04 / 4];
    uint32_t ufcon   = s->uart0_regs[0x08 / 4];
    uint32_t utrstat = s->uart0_regs[0x10 / 4];
    bool tx_irq = ((ufcon & 1U) != 0U) && ((ucon & (1U << 13)) != 0U) && ((utrstat & (1U << 5)) != 0U);
    qemu_set_irq(s->uart0_irq, tx_irq ? 1 : 0);
}

static uint64_t s5l_uart_read(void *opaque, hwaddr addr, unsigned size)
{
    (void)size;
    AppleT8110MachineState *s = opaque;
    if (addr == 0x10) {
        return s->uart0_regs[0x10 / 4] | 0x6ULL; /* UTRSTAT_Tx_EMPTY | UTRSTAT_Tx_BUFFER_EMPTY */
    }
    if (addr == 0x18) {
        return 0ULL; /* UFSTAT: TX/RX FIFOs ready */
    }
    if (addr < 0x40 && (addr & 3ULL) == 0ULL) {
        return s->uart0_regs[addr / 4];
    }
    return 0ULL;
}

static void s5l_uart_write(void *opaque, hwaddr addr, uint64_t val, unsigned size)
{
    (void)size;
    AppleT8110MachineState *s = opaque;
    uint32_t v = (uint32_t)val;
    switch (addr) {
    case 0x04: { /* UCON */
        uint32_t prev = s->uart0_regs[0x04 / 4];
        s->uart0_regs[0x04 / 4] = v;
        if ((v & (1U << 13)) && !(prev & (1U << 13))) {
            s->uart0_regs[0x10 / 4] |= (1U << 5); /* UTRSTAT_Tx_THRESH */
        }
        s5l_uart_update_irq(s);
        break;
    }
    case 0x08: /* UFCON */
        s->uart0_regs[0x08 / 4] = v & ~6U;
        if (s->uart0_regs[0x04 / 4] & (1U << 13)) {
            s->uart0_regs[0x10 / 4] |= (1U << 5);
        }
        s5l_uart_update_irq(s);
        break;
    case 0x10: /* UTRSTAT (W1C interrupt status bits) */
        s->uart0_regs[0x10 / 4] &= ~(v & 0x38U);
        s5l_uart_update_irq(s);
        break;
    case 0x20: /* UTXH */
        t8110_console_putc(s, (uint8_t)(v & 0xffU));
        if ((s->uart0_regs[0x08 / 4] & 1U) && (s->uart0_regs[0x04 / 4] & (1U << 13))) {
            s->uart0_regs[0x10 / 4] |= (1U << 5);
        }
        s5l_uart_update_irq(s);
        break;
    default:
        if (addr < 0x40 && (addr & 3ULL) == 0ULL) {
            s->uart0_regs[addr / 4] = v;
        }
        break;
    }
}

static const MemoryRegionOps s5l_uart_ops = {
    .read = s5l_uart_read,
    .write = s5l_uart_write,
    .endianness = DEVICE_LITTLE_ENDIAN,
};

/* Apple DockChannel UART (0x2_3d12_8000 FIFO + 0x2_3d10_c000 CFG) */
static uint64_t dock_uart_read(void *opaque, hwaddr addr, unsigned size)
{
    (void)opaque;
    (void)size;
    uint64_t low = addr & 0xffULL;
    if (low == 0x14 || low == 0x1c) {
        return 0x7fULL; /* TX FIFO space available (non-zero in bits [6:0]) */
    }
    return 0;
}

static void dock_uart_write(void *opaque, hwaddr addr, uint64_t val, unsigned size)
{
    AppleT8110MachineState *s = opaque;
    uint64_t low = addr & 0xffULL;
    if (low == 0x04 || low == 0x08) {
        for (unsigned i = 0; i < size; i++) {
            uint8_t ch = (uint8_t)((val >> (i * 8)) & 0xffU);
            if (ch != 0) {
                t8110_console_putc(s, ch);
            }
        }
    }
}

static const MemoryRegionOps dock_uart_ops = {
    .read = dock_uart_read,
    .write = dock_uart_write,
    .endianness = DEVICE_LITTLE_ENDIAN,
};

/* ==================== AppleT8110PMGR (PS / PLL / DVC / APSC / SART Canary) ==================== */

static uint32_t pmgr_transform_write(uint64_t off, uint32_t val)
{
    /* PLL status offsets (+0xbe0, +0x13e0, etc.) keep BIT(1) pending == 0 */
    if ((off & 0x3ffULL) == 0x3e0ULL) {
        val &= ~(1U << 1);
    }
    /* PLL CTL (BIT(31) == ENABLE -> set BIT(29) LOCKED | BIT(0) REAL_LOCK) */
    if ((val & (1U << 31)) && (off >= 0x800ULL && off < 0x3000ULL && (off & 0x3ffULL) == 0ULL)) {
        return (val | (1U << 29) | 1U) & ~(1U << 1);
    }
    /* DVC Done Error check at +0x28: bits [8:0] must stay 0 */
    if ((off & 0xfffULL) == 0x028ULL) {
        return val & ~0x1ffU;
    }
    /* PMGR_SOC_CLUSTER_CTL (+0x80000..): clear pending bit 4 (0x10) immediately */
    if (off >= 0x80000ULL) {
        return val & ~0x10U;
    }
    /* Power-State (PS) registers (+0x00000..+0x80000, outside PLL +0x800..+0x3000): mirror TARGET_PS [3:0] -> ACTUAL_PS [7:4] */
    if (off < 0x800ULL || off >= 0x3000ULL) {
        uint32_t target = val & 0xfU;
        uint32_t out = (val & ~0x00000cf0U) | (target << 4);
        if (target == 0xfU) {
            out &= ~(1U << 31);
        }
        return out;
    }
    return val;
}

static uint64_t pmgr_main_read(void *opaque, hwaddr addr, unsigned size)
{
    AppleT8110MachineState *s = opaque;
    if (addr + size <= 0xcc000ULL) {
        uint64_t v = 0;
        memcpy(&v, (const uint8_t *)s->pmgr_main_regs + addr, size);
        return v;
    }
    return 0xffULL;
}

static void pmgr_main_write(void *opaque, hwaddr addr, uint64_t val, unsigned size)
{
    AppleT8110MachineState *s = opaque;
    if (addr == 0x13e8ULL) {
        return; /* Preserve 0xABFEDEED SART power canary */
    }
    if (addr + size <= 0xcc000ULL) {
        if (size == 4 && (addr & 3ULL) == 0ULL) {
            uint32_t tv = pmgr_transform_write(addr, (uint32_t)val);
            s->pmgr_main_regs[addr >> 2] = tv;
        } else {
            memcpy((uint8_t *)s->pmgr_main_regs + addr, &val, size);
        }
    }
}

static const MemoryRegionOps pmgr_main_ops = {
    .read = pmgr_main_read,
    .write = pmgr_main_write,
    .endianness = DEVICE_LITTLE_ENDIAN,
};

static uint64_t pmgr_mini_read(void *opaque, hwaddr addr, unsigned size)
{
    AppleT8110MachineState *s = opaque;
    if (addr + size <= 0x7c000ULL) {
        uint64_t v = 0;
        memcpy(&v, (const uint8_t *)s->pmgr_mini_regs + addr, size);
        return v;
    }
    return 0xffULL;
}

static void pmgr_mini_write(void *opaque, hwaddr addr, uint64_t val, unsigned size)
{
    AppleT8110MachineState *s = opaque;
    if (addr + size <= 0x7c000ULL) {
        if (size == 4 && (addr & 3ULL) == 0ULL) {
            uint32_t tv = pmgr_transform_write(addr, (uint32_t)val);
            s->pmgr_mini_regs[addr >> 2] = tv;
        } else {
            memcpy((uint8_t *)s->pmgr_mini_regs + addr, &val, size);
        }
    }
}

static const MemoryRegionOps pmgr_mini_ops = {
    .read = pmgr_mini_read,
    .write = pmgr_mini_write,
    .endianness = DEVICE_LITTLE_ENDIAN,
};

static uint64_t pmgr_generic_read(void *opaque, hwaddr addr, unsigned size)
{
    (void)opaque;
    (void)size;
    /* Keep DVC/PLL pending bits 0; PS status returns 0xff (ACTUAL==TARGET==0xF) */
    if ((addr & 0xfffULL) == 0x028ULL || (addr & 0x3ffULL) == 0x3e0ULL) {
        return 0ULL;
    }
    return 0ULL;
}

static void pmgr_generic_write(void *opaque, hwaddr addr, uint64_t val, unsigned size)
{
    (void)opaque;
    (void)addr;
    (void)val;
    (void)size;
}

static const MemoryRegionOps pmgr_generic_ops = {
    .read = pmgr_generic_read,
    .write = pmgr_generic_write,
    .endianness = DEVICE_LITTLE_ENDIAN,
};

/* ==================== Gen2 AppleSPMI + PMU (0x2_3d71_4000, IRQ 256) ==================== */

static void spmi_push_rsp(T8110SPMIState *sp, uint32_t word)
{
    if (sp->rsp_count < ARRAY_SIZE(sp->rsp_fifo)) {
        uint32_t tail = (sp->rsp_head + sp->rsp_count) % ARRAY_SIZE(sp->rsp_fifo);
        sp->rsp_fifo[tail] = word;
        sp->rsp_count++;
        /* T8110 SPMI response interrupt index in d16ap DT is 0x100 (bank 8, bit 0) */
        sp->int_sts[6] |= 1U;
        sp->int_sts[8] |= 1U;
    }
}

static void spmi_update_irq(T8110SPMIState *sp)
{
    if (sp->rsp_count == 0) {
        sp->int_sts[6] &= ~1U;
        sp->int_sts[8] &= ~1U;
    }
    if (sp->irq) {
        bool lvl = false;
        for (int b = 0; b < 9; b++) {
            if ((sp->int_sts[b] & sp->int_en[b]) != 0U) {
                lvl = true;
                break;
            }
        }
        qemu_set_irq(sp->irq, lvl ? 1 : 0);
    }
}

static uint64_t spmi_read(void *opaque, hwaddr addr, unsigned size)
{
    (void)size;
    T8110SPMIState *sp = opaque;
    if (addr >= 0x20 && addr < 0x44 && (addr & 3ULL) == 0ULL) {
        return sp->int_en[(addr - 0x20) >> 2];
    }
    if (addr >= 0x60 && addr < 0x84 && (addr & 3ULL) == 0ULL) {
        return sp->int_sts[(addr - 0x60) >> 2];
    }
    switch (addr) {
    case 0x00: /* STATUS: BIT(8)=req_empty, BIT(24)=rsp_empty */
        return (1ULL << 8) | ((sp->rsp_count == 0) ? (1ULL << 24) : 0ULL) | (sp->rsp_count & 0xffU);
    case 0x08: /* RSP_POP */
        if (sp->rsp_count > 0) {
            uint32_t v = sp->rsp_fifo[sp->rsp_head];
            sp->rsp_head = (sp->rsp_head + 1U) % ARRAY_SIZE(sp->rsp_fifo);
            sp->rsp_count--;
            spmi_update_irq(sp);
            return v;
        }
        return 0ULL;
    default:
        return 0ULL;
    }
}

static void spmi_write(void *opaque, hwaddr addr, uint64_t val, unsigned size)
{
    (void)size;
    T8110SPMIState *sp = opaque;
    uint32_t v = (uint32_t)val;

    if (addr >= 0x20 && addr < 0x44 && (addr & 3ULL) == 0ULL) {
        sp->int_en[(addr - 0x20) >> 2] = v;
        spmi_update_irq(sp);
        return;
    }
    if (addr >= 0x60 && addr < 0x84 && (addr & 3ULL) == 0ULL) {
        sp->int_sts[(addr - 0x60) >> 2] &= ~v;
        spmi_update_irq(sp);
        return;
    }

    switch (addr) {
    case 0x04: { /* REQ_PUSH */
        if (sp->pending_rem_words > 0) {
            uint16_t reg = (uint16_t)((sp->pending_cmd >> 16) & 0xffffU);
            uint8_t bc = (uint8_t)((sp->pending_cmd & 0x7U) + 1U);
            uint32_t offset = ((bc + 3U) / 4U - sp->pending_rem_words) * 4U;
            for (uint32_t i = 0; i < 4 && offset + i < bc; i++) {
                sp->pmu_regs[(uint16_t)(reg + offset + i)] = (uint8_t)(v >> (i * 8));
            }
            sp->pending_rem_words--;
            if (sp->pending_rem_words == 0) {
                spmi_push_rsp(sp, (1U << 15) | (sp->pending_cmd & 0x7fffU));
                spmi_update_irq(sp);
            }
            return;
        }
        uint8_t opc = (uint8_t)((v >> 0) & 0xffU);
        bool is_zero_cmd = (((v >> 4) & 0xfU) == 1U);
        uint16_t reg = (uint16_t)((v >> 16) & 0xffffU);
        uint8_t bc = is_zero_cmd ? 0U : (uint8_t)((v & 0x7U) + 1U);
        /* Populate live RTC seconds at 0x0500..0x0505 on read */
        uint64_t now_s = (uint64_t)time(NULL) << 16;
        memcpy(&sp->pmu_regs[0x0500], &now_s, 6);

        uint8_t cmd_hi = opc & 0xf8U;
        if (!is_zero_cmd && (cmd_hi == 0x20U || cmd_hi == 0x38U || cmd_hi == 0x60U)) { /* EXT_READL / EXT_READ / READ */
            uint32_t ack = ((1U << bc) - 1U) & 0xffU;
            spmi_push_rsp(sp, (v & 0xfffU) | (ack << 16));
            uint32_t words = (bc + 3U) / 4U;
            for (uint32_t w = 0; w < words; w++) {
                uint32_t rw = 0;
                for (uint32_t b = 0; b < 4U && (w * 4U + b) < bc; b++) {
                    rw |= ((uint32_t)sp->pmu_regs[(uint16_t)(reg + w * 4U + b)]) << (b * 8U);
                }
                spmi_push_rsp(sp, rw);
            }
            spmi_update_irq(sp);
        } else if (!is_zero_cmd && (cmd_hi == 0x00U || cmd_hi == 0x30U || cmd_hi == 0x40U)) { /* EXT_WRITE / EXT_WRITEL / WRITE */
            sp->pending_cmd = v;
            sp->pending_rem_words = (bc + 3U) / 4U;
        } else {
            spmi_push_rsp(sp, (1U << 15) | (v & 0xfffU));
            spmi_update_irq(sp);
        }
        break;
    }
    case 0x14:
    case 0xa4:
        sp->rsp_head = 0;
        sp->rsp_count = 0;
        sp->pending_rem_words = 0;
        spmi_update_irq(sp);
        break;
    default:
        break;
    }
}

static const MemoryRegionOps spmi_ops = {
    .read = spmi_read,
    .write = spmi_write,
    .endianness = DEVICE_LITTLE_ENDIAN,
};

/* ==================== AVP Platform Identity & Boot Context (0x0040_0000) ==================== */

static uint64_t avp_plat_read(void *opaque, hwaddr addr, unsigned size)
{
    AppleT8110MachineState *s = opaque;
    if (addr == 0x38) {
        return (uint64_t)g_random_int();
    }
    if (addr + size <= sizeof(s->plat_regs)) {
        uint64_t v = 0;
        memcpy(&v, (const uint8_t *)s->plat_regs + addr, size);
        return v;
    }
    return 0;
}

static void avp_plat_write(void *opaque, hwaddr addr, uint64_t val, unsigned size)
{
    AppleT8110MachineState *s = opaque;
    if (addr + size <= sizeof(s->plat_regs)) {
        memcpy((uint8_t *)s->plat_regs + addr, &val, size);
    }
}

static const MemoryRegionOps avp_plat_ops = {
    .read = avp_plat_read,
    .write = avp_plat_write,
    .endianness = DEVICE_LITTLE_ENDIAN,
};

/* ==================== pvpanic (0x2007_0000) ==================== */

static uint64_t pvpanic_read(void *opaque, hwaddr addr, unsigned size)
{
    (void)opaque;
    (void)addr;
    (void)size;
    return 0x3ULL;
}

static void pvpanic_write(void *opaque, hwaddr addr, uint64_t val, unsigned size)
{
    (void)opaque;
    (void)addr;
    (void)size;
    error_report("t8110: guest triggered pvpanic (code=0x%llx)", (unsigned long long)val);
    qemu_system_guest_panicked(NULL);
}

static const MemoryRegionOps pvpanic_ops = {
    .read = pvpanic_read,
    .write = pvpanic_write,
    .endianness = DEVICE_LITTLE_ENDIAN,
};

/* ==================== SimpleVirtio Block & USB ==================== */

typedef struct SimpleVirtioSegment {
    uint64_t ipa;
    uint32_t size;
    uint16_t tag;
    uint16_t flags;
} SimpleVirtioSegment;

typedef struct SimpleVirtioBlockHeader {
    uint32_t type;
    uint32_t reserved;
    uint64_t sector;
} SimpleVirtioBlockHeader;

static uint8_t svirt_blk_transfer(SimpleVirtioBlkState *b, const SimpleVirtioBlockHeader *hdr,
                                  const SimpleVirtioSegment *data)
{
    size_t len = data->size;
    if (!b->backing || len > b->backing_size ||
        hdr->sector > (b->backing_size - len) / 512U) {
        return 1; /* VIRTIO_BLK_S_IOERR */
    }

    uint8_t *block = b->backing + hdr->sector * 512U;
    if (hdr->type == 0) {
        return address_space_write(&address_space_memory, data->ipa, MEMTXATTRS_UNSPECIFIED,
                                   block, len) != MEMTX_OK;
    }
    if (hdr->type == 1) {
        /* A failed guest read can still fill part of its destination. */
        uint8_t *buf = g_malloc(len);
        bool ok = address_space_read(&address_space_memory, data->ipa, MEMTXATTRS_UNSPECIFIED,
                                     buf, len) == MEMTX_OK;
        if (ok && len) {
            memcpy(block, buf, len);
        }
        g_free(buf);
        return !ok;
    }
    return 1;
}

static void svirt_blk_process(SimpleVirtioBlkState *b, uint64_t desc_ipa)
{
    SimpleVirtioSegment segs[3];
    if (address_space_read(&address_space_memory, desc_ipa, MEMTXATTRS_UNSPECIFIED,
                           segs, sizeof(segs)) != MEMTX_OK) {
        error_report("t8110: SimpleVirtioBlock descriptor DMA failed");
        qemu_system_shutdown_request_with_code(SHUTDOWN_CAUSE_HOST_ERROR, EXIT_FAILURE);
        return;
    }
    SimpleVirtioBlockHeader hdr;
    uint8_t status = 1; /* VIRTIO_BLK_S_IOERR */
    if (address_space_read(&address_space_memory, segs[0].ipa, MEMTXATTRS_UNSPECIFIED,
                           &hdr, sizeof(hdr)) == MEMTX_OK) {
        status = svirt_blk_transfer(b, &hdr, &segs[1]);
    }
    /* Without a status byte the guest cannot distinguish failure from success. */
    if (address_space_write(&address_space_memory, segs[2].ipa, MEMTXATTRS_UNSPECIFIED,
                            &status, sizeof(status)) != MEMTX_OK) {
        error_report("t8110: SimpleVirtioBlock status DMA failed");
        qemu_system_shutdown_request_with_code(SHUTDOWN_CAUSE_HOST_ERROR, EXIT_FAILURE);
        return;
    }
    b->done = 1;
}

static uint64_t svirt_blk_read(void *opaque, hwaddr addr, unsigned size)
{
    SimpleVirtioBlkState *b = opaque;
    switch (addr) {
    case 0x000: return 1ULL;
    case 0x004: return 2ULL;
    case 0x008: return 0x100ULL;
    case 0x00c: return 0ULL;
    case 0x010: return b->done;
    case 0x100: {
        uint64_t sectors = b->backing_size / 512ULL;
        return (size == 8) ? sectors : (uint32_t)sectors;
    }
    case 0x104: return (uint32_t)((b->backing_size / 512ULL) >> 32);
    case 0x114: return 4096ULL;
    case 0x400: return b->ack;
    case 0x404: return b->drv_status;
    default:    return 0ULL;
    }
}

static void svirt_blk_write(void *opaque, hwaddr addr, uint64_t val, unsigned size)
{
    SimpleVirtioBlkState *b = opaque;
    switch (addr) {
    case 0x400: b->ack = (uint32_t)val; break;
    case 0x404: b->drv_status = (uint32_t)val; break;
    case 0x408:
        if (size == 8) {
            b->desc_ipa = val;
            b->done = 0;
            svirt_blk_process(b, b->desc_ipa);
        } else {
            b->desc_ipa = (b->desc_ipa & 0xffffffff00000000ULL) | (uint32_t)val;
        }
        break;
    case 0x40c:
        b->desc_ipa = (b->desc_ipa & 0x00000000ffffffffULL) | ((uint64_t)(uint32_t)val << 32);
        b->done = 0;
        svirt_blk_process(b, b->desc_ipa);
        break;
    default:
        break;
    }
}

static const MemoryRegionOps svirt_blk_ops = {
    .read = svirt_blk_read,
    .write = svirt_blk_write,
    .endianness = DEVICE_LITTLE_ENDIAN,
};

static uint64_t svirt_usb_read(void *opaque, hwaddr addr, unsigned size)
{
    SimpleVirtioUSBState *u = opaque;
    (void)size;
    switch (addr) {
    case 0x000: return 1ULL;
    case 0x008: return 0x420ULL;
    case 0x00c: return 0ULL;
    case 0x400: return u->ack;
    case 0x404: return u->drv_status;
    case 0x410: return u->queue_sel;
    default:    return 0ULL;
    }
}

static void svirt_usb_write(void *opaque, hwaddr addr, uint64_t val, unsigned size)
{
    SimpleVirtioUSBState *u = opaque;
    (void)size;
    switch (addr) {
    case 0x400: u->ack = (uint32_t)val; break;
    case 0x404: u->drv_status = (uint32_t)val; break;
    case 0x410: u->queue_sel = (uint32_t)(val & 1U); break;
    case 0x408: u->desc_ipa[u->queue_sel & 1U] = val; break;
    default:    break;
    }
}

static const MemoryRegionOps svirt_usb_ops = {
    .read = svirt_usb_read,
    .write = svirt_usb_write,
    .endianness = DEVICE_LITTLE_ENDIAN,
};

/* ==================== AKF Mailbox (0x3025_0000), SIDP, PMGR Scratch, dart-sep ==================== */

static uint64_t akf_mbox_read(void *opaque, hwaddr addr, unsigned size)
{
    AppleT8110MachineState *s = opaque;
    return ohv_sep_t8110_ap_mbox_read(s->sep, addr, size);
}

static void akf_mbox_write(void *opaque, hwaddr addr, uint64_t val, unsigned size)
{
    AppleT8110MachineState *s = opaque;
    if (!ohv_sep_t8110_ap_mbox_write(s->sep, addr, val, size)) {
        error_report("t8110: AKF write while the transmit register is full");
        qemu_system_shutdown_request_with_code(SHUTDOWN_CAUSE_HOST_ERROR, EXIT_FAILURE);
    }
}

static const MemoryRegionOps akf_mbox_ops = {
    .read = akf_mbox_read,
    .write = akf_mbox_write,
    .endianness = DEVICE_LITTLE_ENDIAN,
};

static uint64_t sidp_read(void *opaque, hwaddr addr, unsigned size)
{
    AppleT8110MachineState *s = opaque;
    if (addr == 0x4804) {
        return ohv_sep_t8110_get_warm_boot_word(s->sep);
    }
    if (addr + size <= sizeof(s->sidp_regs)) {
        uint64_t v = 0;
        memcpy(&v, (const uint8_t *)s->sidp_regs + addr, size);
        return v;
    }
    return 0;
}

static void sidp_write(void *opaque, hwaddr addr, uint64_t val, unsigned size)
{
    AppleT8110MachineState *s = opaque;
    if (addr == 0x4804) {
        ohv_sep_t8110_set_warm_boot_word(s->sep, (uint32_t)val);
        return;
    }
    if (addr + size <= sizeof(s->sidp_regs)) {
        memcpy((uint8_t *)s->sidp_regs + addr, &val, size);
    }
}

static const MemoryRegionOps sidp_ops = {
    .read = sidp_read,
    .write = sidp_write,
    .endianness = DEVICE_LITTLE_ENDIAN,
};

static uint64_t pmgr_scratch_read(void *opaque, hwaddr addr, unsigned size)
{
    AppleT8110MachineState *s = opaque;
    if (addr + size <= sizeof(s->pmgr_scratch_regs)) {
        uint64_t v = 0;
        memcpy(&v, (const uint8_t *)s->pmgr_scratch_regs + addr, size);
        return v;
    }
    return 0;
}

static void pmgr_scratch_write(void *opaque, hwaddr addr, uint64_t val, unsigned size)
{
    AppleT8110MachineState *s = opaque;
    if (addr + size <= sizeof(s->pmgr_scratch_regs)) {
        memcpy((uint8_t *)s->pmgr_scratch_regs + addr, &val, size);
    }
}

static const MemoryRegionOps pmgr_scratch_ops = {
    .read = pmgr_scratch_read,
    .write = pmgr_scratch_write,
    .endianness = DEVICE_LITTLE_ENDIAN,
};

static uint64_t t8110_dart_read(void *opaque, hwaddr addr, unsigned size)
{
    T8110DARTState *d = opaque;
    /*
     * Exact AppleT8110DART PARAMS1..4 & TLB_OP/TLB_CMD status:
     *   PARAMS1 (0x00): PAGE_SHIFT=14 (16 KiB)
     *   PARAMS2 (0x04): BYPASS_SUPPORT=1, TZT=0
     *   PARAMS3 (0x08): PA_WIDTH=40 (0x28), VA_WIDTH=36 (0x24), VER=0x0100
     *   PARAMS4 (0x0c): NSIDS=16 (0x10)
     */
    if (addr == 0x0000) return 0x8e000000ULL;
    if (addr == 0x0004) return 0x00000001ULL;
    if (addr == 0x0008) return 0x28240100ULL;
    if (addr == 0x000c) return 0x00000010ULL;
    if (addr == 0x0020) return d->regs[0x20 / 4] & ~0x80000004U;
    if (addr == 0x0080) return d->regs[0x80 / 4] & ~0x80000004U;
    if (addr + size <= sizeof(d->regs)) {
        uint64_t v = 0;
        memcpy(&v, (const uint8_t *)d->regs + addr, size);
        return v;
    }
    return 0;
}

static void t8110_dart_notify_tlbi(T8110DARTState *d)
{
    for (uint32_t sid = 0; sid < T8110_DART_NUM_SIDS; sid++) {
        IOMMUMemoryRegion *iommu = &d->iommus[sid].iommu;
        if (iommu->iommu_notify_flags != IOMMU_NOTIFIER_NONE) {
            IOMMUTLBEvent ev = {
                .type = IOMMU_NOTIFIER_UNMAP,
                .entry = {
                    .target_as = &address_space_memory,
                    .iova = 0,
                    .translated_addr = 0,
                    .addr_mask = (1ULL << 36) - 1ULL,
                    .perm = IOMMU_NONE,
                },
            };
            memory_region_notify_iommu(iommu, 0, ev);
        }
    }
}

static void t8110_dart_write(void *opaque, hwaddr addr, uint64_t val, unsigned size)
{
    T8110DARTState *d = opaque;
    if (addr + size <= sizeof(d->regs)) {
        if (addr == 0x0020 || addr == 0x0080) {
            val &= ~0x80000004ULL; /* Clear TLB_OP / TLB_CMD BUSY immediately */
        }
        memcpy((uint8_t *)d->regs + addr, &val, size);
        if (addr == 0x0020 || addr == 0x0080) {
            t8110_dart_notify_tlbi(d);
        }
        if (d->notify_sep) {
            if (addr >= 0x1000 && addr < 0x1040) {
                unsigned sid = (unsigned)((addr - 0x1000) / 4);
                ohv_sep_t8110_set_dart_stream(d->notify_sep, sid,
                                              d->regs[(0x1000 / 4) + sid],
                                              d->regs[(0x1400 / 4) + sid]);
            } else if (addr >= 0x1400 && addr < 0x1440) {
                unsigned sid = (unsigned)((addr - 0x1400) / 4);
                ohv_sep_t8110_set_dart_stream(d->notify_sep, sid,
                                              d->regs[(0x1000 / 4) + sid],
                                              d->regs[(0x1400 / 4) + sid]);
            }
        }
    }
}

static const MemoryRegionOps t8110_dart_ops = {
    .read = t8110_dart_read,
    .write = t8110_dart_write,
    .endianness = DEVICE_LITTLE_ENDIAN,
};

static IOMMUTLBEntry t8110_dart_iommu_translate(IOMMUMemoryRegion *iommu,
                                                hwaddr addr,
                                                IOMMUAccessFlags flag,
                                                int iommu_idx)
{
    (void)flag;
    (void)iommu_idx;
    T8110DARTIOMMU *di = T8110_DART_IOMMU(iommu);
    T8110DARTState *d = di->dart;
    uint32_t sid = di->sid & 0xfU;
    uint32_t tcr = d->regs[(0x1000 / 4) + sid];
    uint32_t ttbr = d->regs[(0x1400 / 4) + sid];

    IOMMUTLBEntry ret = {
        .target_as = &address_space_memory,
        .iova = addr & ~0x3fffULL,
        .translated_addr = addr & ~0x3fffULL,
        .addr_mask = 0x3fffULL,
        .perm = IOMMU_NONE,
    };

    /* Bypass modes: Stage 1 TCR bit 1 (0x2) or Stage 2/3 SPTM TCR bit 7 (0x80) without TTBR */
    if ((tcr & 0x2U) != 0U || ((tcr & 0x80U) != 0U && (ttbr & 0x1U) == 0U)) {
        ret.perm = IOMMU_RW;
        return ret;
    }

    if ((ttbr & 0x1U) == 0U) {
        return ret;
    }

    /*
     * 2-level (TCR bit 3 == 0, 36-bit VA) or 3-level (TCR bit 3 == 1) 16 KiB
     * T8110 DART page-table walk (verified against sptm.t8110.release t8110dart.c):
     */
    uint64_t tbl_pa = ((uint64_t)(ttbr >> 2) & 0xfffffffULL) << 14;
    int start_lvl = (tcr & 0x8U) ? 0 : 1;
    static const int shifts[3] = { 36, 25, 14 };
    uint64_t entry = 0;

    for (int lvl = start_lvl; lvl < 3; lvl++) {
        uint64_t idx = (addr >> shifts[lvl]) & 0x7ffULL;
        if (dma_memory_read(&address_space_memory, tbl_pa + idx * 8ULL,
                            &entry, sizeof(entry), MEMTXATTRS_UNSPECIFIED) != MEMTX_OK) {
            return ret;
        }
        if ((entry & 1ULL) == 0ULL) {
            return ret;
        }
        tbl_pa = (entry << 4) & 0x3ffffffc000ULL;
    }

    ret.translated_addr = tbl_pa;
    ret.perm = IOMMU_RW;
    return ret;
}

static int t8110_dart_attrs_to_index(IOMMUMemoryRegion *iommu, MemTxAttrs attrs)
{
    (void)iommu;
    (void)attrs;
    return 0;
}

static void t8110_dart_iommu_class_init(ObjectClass *klass, const void *data)
{
    (void)data;
    IOMMUMemoryRegionClass *imrc = IOMMU_MEMORY_REGION_CLASS(klass);
    imrc->translate = t8110_dart_iommu_translate;
    imrc->attrs_to_index = t8110_dart_attrs_to_index;
}

static const TypeInfo t8110_dart_iommu_info = {
    .parent = TYPE_IOMMU_MEMORY_REGION,
    .name = TYPE_T8110_DART_IOMMU,
    .instance_size = sizeof(T8110DARTIOMMU),
    .class_init = t8110_dart_iommu_class_init,
};

static void t8110_init_dart(AppleT8110MachineState *s, MemoryRegion *sysmem,
                            T8110DARTState *d, const char *label, hwaddr base,
                            bool direct_os_boot, OHVSEPT8110 *notify_sep)
{
    memset(d->regs, 0, sizeof(d->regs));
    d->regs[0x0000 / 4] = 0x8e000000U;
    d->regs[0x0004 / 4] = 0x00000001U;
    d->regs[0x0008 / 4] = 0x28240100U;
    d->regs[0x000c / 4] = 0x00000010U;
    d->regs[0x0200 / 4] = 0x00000018U;
    d->regs[0x0208 / 4] = 0x00000018U;
    for (uint32_t sid = 0; sid < T8110_DART_NUM_SIDS; sid++) {
        d->regs[(0x1000 / 4) + sid] = direct_os_boot ? 0x00000001U : 0x00000002U;
        char *im_name = g_strdup_printf("%s.iommu.%u", label, sid);
        memory_region_init_iommu(&d->iommus[sid], sizeof(T8110DARTIOMMU),
                                 TYPE_T8110_DART_IOMMU, OBJECT(s->aic2),
                                 im_name, 1ULL << 36);
        g_free(im_name);
        /* Set fields AFTER memory_region_init_iommu (object_initialize zeroes the struct!) */
        d->iommus[sid].dart = d;
        d->iommus[sid].sid = sid;
    }
    d->notify_sep = notify_sep;
    memory_region_init_io(&d->mr, NULL, &t8110_dart_ops, d, label, 0x4000);
    memory_region_add_subregion_overlap(sysmem, base, &d->mr, 2);
}

static uint64_t sart_ans_read(void *opaque, hwaddr addr, unsigned size)
{
    AppleT8110MachineState *s = opaque;
    if (addr + size <= sizeof(s->sart_ans_regs)) {
        uint64_t v = 0;
        memcpy(&v, (const uint8_t *)s->sart_ans_regs + addr, size);
        return v;
    }
    return 0ULL;
}

static void sart_ans_write(void *opaque, hwaddr addr, uint64_t val, unsigned size)
{
    AppleT8110MachineState *s = opaque;
    if (addr + size <= sizeof(s->sart_ans_regs)) {
        memcpy((uint8_t *)s->sart_ans_regs + addr, &val, size);
    }
}

static const MemoryRegionOps sart_ans_ops = {
    .read = sart_ans_read,
    .write = sart_ans_write,
    .endianness = DEVICE_LITTLE_ENDIAN,
};

static uint64_t amcc_read(void *opaque, hwaddr addr, unsigned size)
{
    AppleT8110MachineState *s = opaque;
    if (s->amcc_regs && addr + size <= T8110_AMCC_SIZE) {
        uint64_t v = 0;
        memcpy(&v, s->amcc_regs + addr, size);
        return v;
    }
    return 0ULL;
}

static void amcc_write(void *opaque, hwaddr addr, uint64_t val, unsigned size)
{
    AppleT8110MachineState *s = opaque;
    if (!s->amcc_regs || addr + size > T8110_AMCC_SIZE) {
        return;
    }
    uint64_t plane = addr / T8110_AMCC_STRIDE;
    uint64_t poff  = addr % T8110_AMCC_STRIDE;
    if (plane < T8110_AMCC_PLANES) {
        uint32_t ctrr_lock = 0, tz0_lock = 0;
        memcpy(&ctrr_lock, s->amcc_regs + plane * T8110_AMCC_STRIDE + 0x68cULL, 4);
        memcpy(&tz0_lock,  s->amcc_regs + plane * T8110_AMCC_STRIDE + 0x6a8ULL, 4);
        if ((ctrr_lock & 1U) &&
            (poff == 0x680ULL || poff == 0x684ULL || poff == 0x688ULL || poff == 0x68cULL)) {
            return;
        }
        if ((tz0_lock & 1U) &&
            (poff == 0x6a0ULL || poff == 0x6a4ULL || poff == 0x6a8ULL)) {
            return;
        }
    }
    memcpy(s->amcc_regs + addr, &val, size);
}

static const MemoryRegionOps amcc_ops = {
    .read = amcc_read,
    .write = amcc_write,
    .endianness = DEVICE_LITTLE_ENDIAN,
    .valid.min_access_size = 4,
    .valid.max_access_size = 4,
    .impl.min_access_size = 4,
    .impl.max_access_size = 4,
};

/* ==================== Machine Initialization ==================== */

static void t8110_sep_rx_bh(void *opaque)
{
    AppleT8110MachineState *s = opaque;
    if (atomic_load(&s->sep_disconnected)) {
        error_report("t8110: SEP worker disconnected unexpectedly");
        qemu_system_shutdown_request_with_code(SHUTDOWN_CAUSE_HOST_ERROR, EXIT_FAILURE);
        return;
    }
    if (!s->sep) {
        return;
    }
    bool ready = ohv_sep_t8110_ap_flush_tx(s->sep);
    if (!s->reset_done || !s->sep_iop) {
        return;
    }
    if (ready && s->sep_tx_pending) {
        qemu_bh_schedule(s->sep_iop->iop_mailbox->handle_messages_bh);
    }
    s->sep_iop->iop_mailbox->ap_dir_en = true;
    s->sep_iop->iop_mailbox->iop_dir_en = true;
    s->sep_iop->ap_mailbox->ap_dir_en = true;
    s->sep_iop->ap_mailbox->iop_dir_en = true;
    uint64_t lo = 0, hi = 0;
    while (ohv_sep_t8110_ap_recv_msg(s->sep, &lo, &hi)) {
        if (s->shm_sep_trace_cnt < 24U) {
            s->shm_sep_trace_cnt++;
            fprintf(stderr, "[T8110-SEP] SEP->AP msg#%u: lo=0x%016llx hi=0x%016llx\n",
                    s->shm_sep_trace_cnt, (unsigned long long)lo, (unsigned long long)hi);
        }
        AppleA7IOPMessage *msg = g_new0(AppleA7IOPMessage, 1);
        memcpy(msg->data, &lo, 8);
        memcpy(msg->data + 8, &hi, 8);
        apple_a7iop_send_ap(s->sep_iop, msg);
    }
}

static void t8110_sep_tx_bh(void *opaque)
{
    AppleT8110MachineState *s = opaque;
    if (!s->sep || !s->sep_iop) {
        return;
    }
    while (s->sep_tx_pending || !apple_a7iop_mailbox_is_empty(s->sep_iop->iop_mailbox)) {
        AppleA7IOPMessage *msg = s->sep_tx_pending;
        if (!msg) {
            msg = apple_a7iop_recv_iop(s->sep_iop);
        }
        if (!msg) {
            break;
        }
        uint64_t lo = 0, hi = 0;
        memcpy(&lo, msg->data, 8);
        memcpy(&hi, msg->data + 8, 8);
        if (!ohv_sep_t8110_ap_flush_tx(s->sep) ||
            !ohv_sep_t8110_ap_send_msg(s->sep, lo, hi)) {
            /* Never wait with the BQL held. The next SEP dequeue wakes us. */
            s->sep_tx_pending = msg;
            return;
        }
        s->sep_tx_pending = NULL;
        g_free(msg);
        if (s->shm_sep_trace_cnt < 24U) {
            s->shm_sep_trace_cnt++;
            fprintf(stderr, "[T8110-SEP] AP->SEP msg#%u: lo=0x%016llx hi=0x%016llx\n",
                    s->shm_sep_trace_cnt, (unsigned long long)lo, (unsigned long long)hi);
        }
    }
}

static void t8110_sep_a7iop_start(AppleA7IOP *iop)
{
    AppleT8110MachineState *s = APPLE_T8110_MACHINE(qdev_get_machine());
    (void)iop;
    if (s->sep_rx_bh) {
        qemu_bh_schedule(s->sep_rx_bh);
    }
}

static const AppleA7IOPOps t8110_sep_a7iop_ops = {
    .start = t8110_sep_a7iop_start,
    .wakeup = t8110_sep_a7iop_start,
};

static void t8110_post_reset_cb(void *opaque)
{
    AppleT8110MachineState *s = opaque;
    s->reset_done = true;
    if (s->sep_rx_bh) {
        qemu_bh_schedule(s->sep_rx_bh);
    }
}

static void t8110_sep_irq_handler(void *opaque, bool peer_lost)
{
    AppleT8110MachineState *s = opaque;
    if (peer_lost) {
        atomic_store(&s->sep_disconnected, true);
    }
    qemu_bh_schedule(s->sep_rx_bh);
}

static void t8110_exit_notify(Notifier *n, void *data)
{
    (void)data;
    AppleT8110MachineState *s = container_of(n, AppleT8110MachineState, exit_notifier);
    if (s->sep) {
        ohv_sep_t8110_destroy(s->sep);
        s->sep = NULL;
        qemu_bh_delete(s->sep_rx_bh);
        s->sep_rx_bh = NULL;
        g_clear_pointer(&s->sep_tx_pending, g_free);
    }
}

static size_t t8110_der_hdr(uint8_t out[8], uint8_t tag, size_t len)
{
    out[0] = tag;
    if (len < 0x80U) {
        out[1] = (uint8_t)len;
        return 2;
    }
    size_t tmp = len, nb = 0;
    while (tmp > 0) {
        nb++;
        tmp >>= 8;
    }
    out[1] = (uint8_t)(0x80U | nb);
    for (size_t i = 0; i < nb; i++) {
        out[2 + i] = (uint8_t)((len >> ((nb - 1 - i) * 8)) & 0xffU);
    }
    return 2 + nb;
}

static void t8110_stage_hufa_llb(const char *llb_im4p_path, uint8_t *backing, size_t backing_sz)
{
    gchar *im4p = NULL;
    gsize im4p_len = 0;
    GError *err = NULL;
    if (!g_file_get_contents(llb_im4p_path, &im4p, &im4p_len, &err)) {
        error_report("t8110: failed to read LLB IM4P '%s': %s",
                     llb_im4p_path, err ? err->message : "unknown");
        exit(1);
    }

    static const uint8_t img4_tag[6] = { 0x16, 0x04, 'I', 'M', 'G', '4' };
    static const uint8_t im4m_ctx[31] = {
        0xa0, 0x1d,
          0x30, 0x1b,
            0x16, 0x04, 'I', 'M', '4', 'M',
            0x02, 0x01, 0x02,
            0x31, 0x0a,
              0x30, 0x08,
                0x16, 0x04, 'M', 'A', 'N', 'B',
                0x31, 0x00,
            0x04, 0x02, 0x55, 0xaa,
            0x30, 0x00,
    };

    size_t body_len = sizeof(img4_tag) + im4p_len + sizeof(im4m_ctx);
    uint8_t seq_hdr[8];
    size_t hdr_len = t8110_der_hdr(seq_hdr, 0x30, body_len);
    uint32_t src_off = 0x20000U;
    if ((size_t)src_off + hdr_len + body_len > backing_sz) {
        error_report("t8110: LLB IMG4 exceeds utility block capacity");
        exit(1);
    }

    uint8_t hufa[64];
    memset(hufa, 0, sizeof(hufa));
    uint32_t magic = 0x41465548U, ver = 1U, gen = 1U;
    memcpy(hufa + 0, &magic, 4);
    memcpy(hufa + 4, &ver, 4);
    memcpy(hufa + 8, &gen, 4);
    memcpy(hufa + 12, &src_off, 4);
    uint8_t sha384[CC_SHA384_DIGEST_LENGTH];
    CC_SHA384(hufa, 32, sha384);
    memcpy(hufa + 32, sha384, 32);
    memcpy(backing, hufa, sizeof(hufa));

    uint8_t *dst = backing + src_off;
    memcpy(dst, seq_hdr, hdr_len);
    dst += hdr_len;
    memcpy(dst, img4_tag, sizeof(img4_tag));
    dst += sizeof(img4_tag);
    memcpy(dst, im4p, im4p_len);
    dst += im4p_len;
    memcpy(dst, im4m_ctx, sizeof(im4m_ctx));
    g_free(im4p);
}

static void t8110_load_binary_into_ptr(const char *path, void *dst, size_t max_sz, const char *label)
{
    gchar *contents = NULL;
    gsize len = 0;
    GError *err = NULL;
    if (!g_file_get_contents(path, &contents, &len, &err)) {
        error_report("t8110: failed to read %s '%s': %s", label, path, err ? err->message : "unknown");
        exit(1);
    }
    if (len > max_sz) {
        error_report("t8110: %s '%s' (%zu bytes) exceeds window (%zu bytes)", label, path, len, max_sz);
        exit(1);
    }
    memcpy(dst, contents, len);
    g_free(contents);
}

static void t8110_setup_pmgr_clusters(AppleT8110MachineState *s, MemoryRegion *sysmem)
{
    s->pmgr_main_regs = g_malloc0(0xcc000);
    s->pmgr_mini_regs = g_malloc0(0x7c000);
    for (size_t off = 0; off < 0x80000; off += 4) {
        if ((off & 0xfffU) != 0x028U && (off & 0x3ffU) != 0x3e0U &&
            (off < 0x800U || off >= 0x3000U)) {
            s->pmgr_main_regs[off / 4] = 0x000000ffU;
            if (off < 0x7c000) {
                s->pmgr_mini_regs[off / 4] = 0x000000ffU;
            }
        }
    }
    s->pmgr_main_regs[0x13e8 / 4] = 0xabfedeedU; /* SART power canary */

    memory_region_init_io(&s->mr_pmgr_main, NULL, &pmgr_main_ops, s,
                          "t8110.pmgr_main", 0xcc000);
    memory_region_add_subregion_overlap(sysmem, 0x23b700000ULL, &s->mr_pmgr_main, -1);

    memory_region_init_io(&s->mr_pmgr_mini, NULL, &pmgr_mini_ops, s,
                          "t8110.pmgr_mini", 0x7c000);
    memory_region_add_subregion_overlap(sysmem, 0x23d280000ULL, &s->mr_pmgr_mini, -1);

    static const struct {
        hwaddr   base;
        uint64_t size;
        const char *name;
    } clusters[] = {
        { 0x205000000ULL, 0x01000000ULL, "t8110.pmgr_c0"  },
        { 0x210000000ULL, 0x02cd1000ULL, "t8110.pmgr_cpu" },
        { 0x225000000ULL, 0x0000c000ULL, "t8110.pmgr_c2"  },
        { 0x226000000ULL, 0x0000c000ULL, "t8110.pmgr_c3"  },
        { 0x22a000000ULL, 0x01000000ULL, "t8110.pmgr_c4"  },
        { 0x232000000ULL, 0x01000000ULL, "t8110.pmgr_c5"  },
        { 0x234000000ULL, 0x01000000ULL, "t8110.pmgr_c6"  },
        { 0x23b000000ULL, 0x00070000ULL, "t8110.pmgr_c7"  },
        { 0x23b204000ULL, 0x00084000ULL, "t8110.pmgr_c8"  },
        { 0x23b3c0000ULL, 0x00020000ULL, "t8110.pmgr_c9"  },
        { 0x23d004000ULL, 0x00001000ULL, "t8110.pmgr_c10" },
        { 0x23d100000ULL, 0x00098000ULL, "t8110.pmgr_c11" },
        { 0x23d200000ULL, 0x0007c000ULL, "t8110.pmgr_c12" },
        { 0x23d700000ULL, 0x00004000ULL, "t8110.pmgr_c13" },
        { 0x25f000000ULL, 0x00004000ULL, "t8110.pmgr_c14" },
        { 0x260000000ULL, 0x01000000ULL, "t8110.pmgr_c15" },
        { 0x262000000ULL, 0x01000000ULL, "t8110.pmgr_c16" },
        { 0x264000000ULL, 0x01000000ULL, "t8110.pmgr_c17" },
        { 0x266000000ULL, 0x01000000ULL, "t8110.pmgr_c18" },
        { 0x268000000ULL, 0x01000000ULL, "t8110.pmgr_c19" },
        { 0x26a000000ULL, 0x01000000ULL, "t8110.pmgr_c20" },
        { 0x26b83e000ULL, 0x000d2000ULL, "t8110.pmgr_c21" },
        { 0x26c000000ULL, 0x00004000ULL, "t8110.pmgr_c22" },
        { 0x272000000ULL, 0x01000000ULL, "t8110.pmgr_c23" },
        { 0x279000000ULL, 0x01000000ULL, "t8110.pmgr_c24" },
        { 0x60c000000ULL, 0x01000000ULL, "t8110.pmgr_pcie"},
    };
    _Static_assert(ARRAY_SIZE(clusters) <= T8110_NUM_PMGR_CLUSTERS, "pmgr clusters cap");

    for (size_t i = 0; i < ARRAY_SIZE(clusters); i++) {
        memory_region_init_io(&s->mr_pmgr_clusters[i], NULL, &pmgr_generic_ops, s,
                              clusters[i].name, clusters[i].size);
        memory_region_add_subregion_overlap(sysmem, clusters[i].base,
                                            &s->mr_pmgr_clusters[i], -1);
    }
}

static void t8110_wire_dt_i2c(AppleT8110MachineState *s, AppleDTNode *arm_io,
                              const char *node_name)
{
    AppleDTNode *in = apple_dt_get_node(arm_io, node_name);
    if (!in) {
        return;
    }
    AppleDTProp *rp = apple_dt_get_prop(in, "reg");
    AppleDTProp *ip = apple_dt_get_prop(in, "interrupts");
    if (!rp || !rp->data || rp->len < 16 || !ip || !ip->data || ip->len < 4) {
        return;
    }
    const uint64_t *reg = (const uint64_t *)rp->data;
    const uint32_t *irqs = (const uint32_t *)ip->data;
    SysBusDevice *i2c = apple_i2c_create(node_name);
    object_property_add_child(OBJECT(s), node_name, OBJECT(i2c));
    MemoryRegion *mr = sysbus_mmio_get_region(i2c, 0);
    if (mr && reg[1] > 0 && reg[1] < APPLE_I2C_MMIO_SIZE) {
        memory_region_set_size(mr, reg[1]);
    }
    sysbus_mmio_map(i2c, 0, T8110_ARM_IO_BASE + reg[0]);
    sysbus_connect_irq(i2c, 0, apple_aic2_get_irq(s->aic2, (int)irqs[0]));
    sysbus_realize_and_unref(i2c, &error_fatal);
}

static void t8110_wire_dt_gpio(AppleT8110MachineState *s, AppleDTNode *arm_io,
                               const char *node_name, hwaddr base_pa)
{
    AppleDTNode *gn = apple_dt_get_node(arm_io, node_name);
    if (!gn) {
        return;
    }
    DeviceState *gdev = apple_gpio_from_node(gn);
    if (!gdev) {
        return;
    }
    sysbus_realize_and_unref(SYS_BUS_DEVICE(gdev), &error_fatal);
    sysbus_mmio_map(SYS_BUS_DEVICE(gdev), 0, base_pa);
    AppleDTProp *ip = apple_dt_get_prop(gn, "interrupts");
    if (ip && ip->data) {
        uint32_t n = ip->len / sizeof(uint32_t);
        const uint32_t *irqs = (const uint32_t *)ip->data;
        for (uint32_t i = 0; i < n; i++) {
            sysbus_connect_irq(SYS_BUS_DEVICE(gdev), (int)i,
                               apple_aic2_get_irq(s->aic2, (int)irqs[i]));
        }
    }
}

static uint64_t t8110_dram_size(uint64_t ram_size)
{
    uint64_t size = ram_size ? ram_size : 4ULL * GiB;
    /* Check before rounding. The fixed shadow arena begins at a 32 MiB boundary. */
    if (size > T8110_SHADOW_BASE - T8110_DRAM_BASE) {
        return 0;
    }
    return QEMU_ALIGN_UP(size, 32ULL * MiB);
}

static void t8110_machine_init(MachineState *machine)
{
    AppleT8110MachineState *s = APPLE_T8110_MACHINE(machine);
    MemoryRegion *sysmem = get_system_memory();

    unsigned ncpus = machine->smp.cpus ? machine->smp.cpus : 1U;
    if (ncpus > T8110_MAX_CPUS) {
        ncpus = T8110_MAX_CPUS;
    }

    /* 1. Allocate shared-FD guest main DRAM at 0x8_0000_0000 (shared with OpenSEP worker VM!) */
    s->dram_size = t8110_dram_size(machine->ram_size);
    if (!s->dram_size) {
        error_report("t8110: -m exceeds the %llu MiB available before the shadow arena",
                     (unsigned long long)((T8110_SHADOW_BASE - T8110_DRAM_BASE) / MiB));
        exit(1);
    }
    s->dram_fd = ohv_create_shared_anon_fd(s->dram_size, (void **)&s->dram_shared_ptr);
    if (s->dram_fd < 0) {
        error_report("t8110: failed to allocate %llu MiB shared DRAM",
                     (unsigned long long)(s->dram_size / MiB));
        exit(1);
    }
    memory_region_init_ram_ptr(&s->mr_dram, NULL, "t8110.dram", s->dram_size, s->dram_shared_ptr);
    memory_region_add_subregion(sysmem, T8110_DRAM_BASE, &s->mr_dram);

    /* 2. Allocate ROM / Handoff Aperture (0x0010_0000..0x0020_0000), Work RAM (0x7000_0000), SRAM, & Shadow Arena */
    memory_region_init_ram(&s->mr_avp_rom_aperture, NULL, "t8110.avp_rom_aperture",
                           T8110_AVP_ROM_WINDOW, &error_fatal);
    memory_region_add_subregion(sysmem, T8110_AVP_ROM_BASE, &s->mr_avp_rom_aperture);

    memory_region_init_ram(&s->mr_avp_entropy, NULL, "t8110.avp_entropy",
                           T8110_AVP_ENTROPY_SIZE, &error_fatal);
    memory_region_add_subregion(sysmem, T8110_AVP_ENTROPY_BASE, &s->mr_avp_entropy);

    s->work_ram_fd = ohv_create_shared_anon_fd(T8110_WORK_RAM_SIZE, (void **)&s->work_ram_shared_ptr);
    if (s->work_ram_fd < 0) {
        error_report("t8110: failed to allocate shared work RAM");
        exit(1);
    }
    memory_region_init_ram_ptr(&s->mr_work_ram, NULL, "t8110.work_ram",
                               T8110_WORK_RAM_SIZE, s->work_ram_shared_ptr);
    memory_region_add_subregion(sysmem, T8110_WORK_RAM_BASE, &s->mr_work_ram);

    memory_region_init_ram(&s->mr_sram, NULL, "t8110.sram",
                           T8110_SRAM_SIZE, &error_fatal);
    memory_region_add_subregion(sysmem, T8110_SRAM_BASE, &s->mr_sram);

    memory_region_init_ram(&s->mr_shadow, NULL, "t8110.shadow_arena",
                           T8110_SHADOW_SIZE, &error_fatal);
    memory_region_add_subregion(sysmem, T8110_SHADOW_BASE, &s->mr_shadow);

    /* 3. Load OpenAVB.bin into 0x0010_0000 (contains .handoff at 0x0017_0000!) */
    uint8_t *rom_ptr = memory_region_get_ram_ptr(&s->mr_avp_rom_aperture);
    memset(rom_ptr, 0, T8110_AVP_ROM_WINDOW);
    if (s->avp_rom_path && s->avp_rom_path[0]) {
        t8110_load_binary_into_ptr(s->avp_rom_path, rom_ptr, 0x80000, "OpenAVB ROM");
    }

    /* 4. Initialize AVP Platform Identity Registers for T8110 / D16AP (iPhone14,4) */
    memset(s->plat_regs, 0, sizeof(s->plat_regs));
    s->plat_regs[0x008 / 4] = 1U;
    s->plat_regs[0x00c / 4] = 1U;
    s->plat_regs[0x010 / 4] = T8110_D16AP_BOARD_ID;
    s->plat_regs[0x014 / 4] = 0x11U;
    s->plat_regs[0x018 / 4] = (uint32_t)(s->ecid & 0xffffffffULL);
    s->plat_regs[0x01c / 4] = (uint32_t)(s->ecid >> 32);
    s->plat_regs[0x02c / 4] = 1U;
    s->plat_regs[0x030 / 4] = 1U;
    s->plat_regs[0x034 / 4] = s->force_dfu ? 1U : 0U;
    s->plat_regs[0x328 / 4] = 0x4f485631U;
    s->plat_regs[0x32c / 4] = 0x54383131U;
    s->plat_regs[0x6ec / 4] = 0U;
    s->plat_regs[0x6f0 / 4] = T8110_CHIP_ID;
    memcpy((uint8_t *)s->plat_regs + 0x5c8, "RELEASE", 8);

    memory_region_init_io(&s->mr_avp_plat, NULL, &avp_plat_ops, s,
                          "t8110.avp_plat", T8110_AVP_PLAT_SIZE);
    memory_region_add_subregion(sysmem, T8110_AVP_PLAT_BASE, &s->mr_avp_plat);

    /* 5. Consoles & pvpanic */
    memory_region_init_io(&s->mr_early_uart, NULL, &early_uart_ops, s,
                          "t8110.early_uart", 0x1000);
    memory_region_add_subregion(sysmem, T8110_EARLY_UART_BASE, &s->mr_early_uart);

    memory_region_init_io(&s->mr_uart0, NULL, &s5l_uart_ops, s,
                          "t8110.uart0", 0x4000);
    memory_region_add_subregion(sysmem, T8110_UART0_BASE, &s->mr_uart0);

    memory_region_init_io(&s->mr_dock_uart_fifo, NULL, &dock_uart_ops, s,
                          "t8110.dock_uart_fifo", 0x18000);
    memory_region_add_subregion(sysmem, T8110_DOCK_UART_FIFO, &s->mr_dock_uart_fifo);

    memory_region_init_io(&s->mr_dock_uart_cfg, NULL, &dock_uart_ops, s,
                          "t8110.dock_uart_cfg", 0x4000);
    memory_region_add_subregion(sysmem, T8110_DOCK_UART_CFG, &s->mr_dock_uart_cfg);

    memory_region_init_io(&s->mr_pvpanic, NULL, &pvpanic_ops, s,
                          "t8110.pvpanic", 0x1000);
    memory_region_add_subregion(sysmem, T8110_PVPANIC_BASE, &s->mr_pvpanic);

    /* 6. SimpleVirtio Root & Utility Block + USB */
    s->svirt_root.backing_size = 16ULL * MiB;
    s->svirt_root.backing = g_malloc0(s->svirt_root.backing_size);
    s->svirt_util.backing_size = 16ULL * MiB;
    s->svirt_util.backing = g_malloc0(s->svirt_util.backing_size);
    if (s->util_blk_path && s->util_blk_path[0]) {
        t8110_load_binary_into_ptr(s->util_blk_path, s->svirt_util.backing,
                                   s->svirt_util.backing_size, "Utility HUFA Block");
    } else if (s->llb_path && s->llb_path[0]) {
        t8110_stage_hufa_llb(s->llb_path, s->svirt_util.backing, s->svirt_util.backing_size);
    }

    memory_region_init_io(&s->mr_svirt_root, NULL, &svirt_blk_ops, &s->svirt_root,
                          "t8110.svirt_root", 0x4000);
    memory_region_add_subregion(sysmem, T8110_SVIRTIO_ROOT_BLK, &s->mr_svirt_root);

    memory_region_init_io(&s->mr_svirt_util, NULL, &svirt_blk_ops, &s->svirt_util,
                          "t8110.svirt_util", 0x4000);
    memory_region_add_subregion(sysmem, T8110_SVIRTIO_UTIL_BLK, &s->mr_svirt_util);

    memory_region_init_io(&s->mr_svirt_usb, NULL, &svirt_usb_ops, &s->svirt_usb,
                          "t8110.svirt_usb", 0x4000);
    memory_region_add_subregion(sysmem, T8110_SVIRTIO_USB_BASE, &s->mr_svirt_usb);

    /* 7. Stage 2/3 SoC Core Peripherals: AICv2, AppleT8110PMGR, Gen2 SPMI+PMU, ASCWrapV4 SMC */
    s->aic2 = apple_aic2_create(ncpus, 0x380);
    sysbus_mmio_map(SYS_BUS_DEVICE(s->aic2), 0, T8110_AIC_BASE);
    s->uart0_regs[0x10 / 4] = 0x6U;
    s->uart0_irq = apple_aic2_get_irq(s->aic2, 639);

    t8110_setup_pmgr_clusters(s, sysmem);

    memory_region_init_io(&s->mr_sidp, NULL, &sidp_ops, s,
                          "t8110.sidp", 0x8000);
    memory_region_add_subregion(sysmem, T8110_SIDP_BASE, &s->mr_sidp);

    memory_region_init_io(&s->mr_pmgr_scratch, NULL, &pmgr_scratch_ops, s,
                          "t8110.pmgr_scratch", 0x4000);
    memory_region_add_subregion(sysmem, T8110_PMGR_SCRATCH, &s->mr_pmgr_scratch);

    /* AMCC (0x2_0000_0000, 1 MiB, 4 planes * 0x40000 stride for SPTM CTRR-A & XNU rorgn_stash) */
    s->amcc_regs = g_malloc0(T8110_AMCC_SIZE);
    memory_region_init_io(&s->mr_amcc, NULL, &amcc_ops, s,
                          "t8110.amcc", T8110_AMCC_SIZE);
    memory_region_add_subregion(sysmem, T8110_AMCC_BASE, &s->mr_amcc);

    /* SARTv3 (sart-ans @ 0x2_7bc5_0000 + 0x2_7bcc_0000) */
    memory_region_init_io(&s->mr_sart_ans, NULL, &sart_ans_ops, s,
                          "t8110.sart_ans", 0xc000);
    memory_region_add_subregion(sysmem, T8110_SART_ANS_BASE, &s->mr_sart_ans);
    memory_region_init_io(&s->mr_sart_ans_ext, NULL, &sart_ans_ops, s,
                          "t8110.sart_ans_ext", 0x4000);
    memory_region_add_subregion(sysmem, T8110_SART_ANS_EXT, &s->mr_sart_ans_ext);

    /* All 4 Gen2 SPMI buses: nub-spmi0, nub-spmi1, aop-spmi0, aop-spmi1 */
    static const struct {
        const char *name;
        hwaddr      reg_base;
        hwaddr      arb_base;
        int         aic_irq;
    } spmi_buses[4] = {
        { "t8110.nub_spmi0", 0x23d714000ULL, 0x23d704000ULL, 365 },
        { "t8110.nub_spmi1", 0x23d794000ULL, 0x23d784000ULL, 375 },
        { "t8110.aop_spmi0", 0x24a894000ULL, 0x24a884000ULL, 337 },
        { "t8110.aop_spmi1", 0x24a8d4000ULL, 0x24a8c4000ULL, 341 },
    };
    for (int si = 0; si < 4; si++) {
        s->spmi[si].irq = apple_aic2_get_irq(s->aic2, spmi_buses[si].aic_irq);
        memory_region_init_io(&s->mr_spmi[si], NULL, &spmi_ops, &s->spmi[si],
                              spmi_buses[si].name, 0x4000);
        memory_region_add_subregion(sysmem, spmi_buses[si].reg_base, &s->mr_spmi[si]);
        char *arb_name = g_strdup_printf("%s.arb", spmi_buses[si].name);
        memory_region_init_ram(&s->mr_spmi_arb[si], NULL, arb_name, 0x4000, &error_fatal);
        memory_region_add_subregion(sysmem, spmi_buses[si].arb_base, &s->mr_spmi_arb[si]);
        g_free(arb_name);
    }

    /* 8. Start Concurrent OpenSEP (PLATFORM=t8110) Co-Processor VM & AKF Mailbox (0x3025_0000) */
    if (s->sep_rom_path && s->sep_rom_path[0]) {
        /* The event thread may wake immediately, even before device reset. */
        s->sep_rx_bh = qemu_bh_new(t8110_sep_rx_bh, s);
        s->sep = ohv_sep_t8110_create(s->sep_rom_path,
                                      (s->sepfw_path && s->sepfw_path[0]) ? s->sepfw_path : NULL,
                                      s->dram_fd,
                                      s->dram_shared_ptr,
                                      T8110_DRAM_BASE,
                                      s->dram_size,
                                      s->work_ram_fd,
                                      T8110_WORK_RAM_BASE,
                                      T8110_WORK_RAM_SIZE,
                                      s->ecid,
                                      t8110_sep_irq_handler,
                                      s);
        if (!s->sep) {
            error_report("t8110: failed to launch OpenSEP (t8110) co-processor VM from '%s'",
                         s->sep_rom_path);
            exit(1);
        }
        s->exit_notifier.notify = t8110_exit_notify;
        qemu_add_exit_notifier(&s->exit_notifier);
    }
    memory_region_init_io(&s->mr_akf_mbox, NULL, &akf_mbox_ops, s,
                          "t8110.akf_mbox", 0x4000);
    memory_region_add_subregion(sysmem, T8110_AKF_MBOX_BASE, &s->mr_akf_mbox);

    /* Instantiate AppleT8110DART instances (dart-sep, dart-sio, dart-usb) */
    bool direct_os_boot = (s->fw_dir && s->fw_dir[0]);
    t8110_init_dart(s, sysmem, &s->dart_sep, "t8110.dart_sep",
                    T8110_DART_SEP_BASE, direct_os_boot, s->sep);
    t8110_init_dart(s, sysmem, &s->dart_sio, "t8110.dart_sio",
                    T8110_DART_SIO_BASE, direct_os_boot, NULL);
    t8110_init_dart(s, sysmem, &s->dart_usb, "t8110.dart_usb",
                    T8110_DART_USB_BASE, direct_os_boot, NULL);

    /* 9. Create AP vCPUs (up to 6 cores: 4 Blizzard E + 2 Avalanche P) */
    const char *cpu_type = machine->cpu_type ? machine->cpu_type : ARM_CPU_TYPE_NAME("host");
    for (unsigned i = 0; i < ncpus; i++) {
        Object *cpuobj = object_new(cpu_type);
        if (object_property_find(cpuobj, "has_el3")) {
            object_property_set_bool(cpuobj, "has_el3", false, &error_abort);
        }
        if (i > 0 && object_property_find(cpuobj, "start-powered-off")) {
            object_property_set_bool(cpuobj, "start-powered-off", true, &error_abort);
        }
        qdev_realize(DEVICE(cpuobj), NULL, &error_fatal);
        s->cpus[i] = ARM_CPU(cpuobj);
        object_unref(cpuobj);
    }

    /* 10. Direct SPTM + TXM + XNU Boot (Stage 2 / Stage 3) vs OpenAVB Boot (Stage 1) */
    if (s->fw_dir && s->fw_dir[0]) {
        if (!s->avp_rom_path || !s->avp_rom_path[0]) {
            error_report("t8110: direct fw-dir boot requires avp-rom=<OpenAVB.bin> for 0x0017_0000 sptm_handoff");
            exit(1);
        }
        T8110DirectBootConfig bcfg = {
            .fw_dir = s->fw_dir,
            .ramdisk_path = s->ramdisk_path,
            .trustcache_path = s->trustcache_path,
            .cmdline = s->cmdline,
            .ecid = s->ecid,
            .num_cpus = ncpus,
            .rom_aperture_ptr = rom_ptr,
            .dram_ptr = s->dram_shared_ptr,
            .dram_base = T8110_DRAM_BASE,
            .dram_size = s->dram_size,
            .shadow_ptr = memory_region_get_ram_ptr(&s->mr_shadow),
            .shadow_base = T8110_SHADOW_BASE,
            .shadow_size = T8110_SHADOW_SIZE,
            .sep = s->sep,
        };
        s->dt_root = t8110_prepare_direct_boot(&bcfg, &s->boot_imgs);

        /* Wire DT-backed Watchdog (0x2_3d2b_0000, IRQ 360) & GPIO controllers */
        AppleDTNode *arm_io = apple_dt_get_node(s->dt_root, "arm-io");
        if (arm_io) {
            AppleDTNode *wdt_n = apple_dt_get_node(arm_io, "wdt");
            if (wdt_n) {
                SysBusDevice *wdt = apple_wdt_from_node(wdt_n);
                sysbus_realize_and_unref(wdt, &error_fatal);
                AppleDTProp *wreg_p = apple_dt_get_prop(wdt_n, "reg");
                if (wreg_p && wreg_p->len >= 32) {
                    const uint64_t *wreg = (const uint64_t *)wreg_p->data;
                    sysbus_mmio_map(wdt, 0, T8110_ARM_IO_BASE + wreg[0]);
                    sysbus_mmio_map(wdt, 1, T8110_ARM_IO_BASE + wreg[2]);
                } else {
                    sysbus_mmio_map(wdt, 0, T8110_WDT_BASE);
                }
                sysbus_connect_irq(wdt, 0, apple_aic2_get_irq(s->aic2, 360));
            }
            AppleDTNode *smc_n = apple_dt_get_node(arm_io, "smc");
            AppleDTNode *smc_nub = smc_n ? apple_dt_get_node(smc_n, "iop-smc-nub") : NULL;
            if (smc_n && smc_nub) {
                uint64_t smc_rgn_sz = apple_dt_get_prop_u64(smc_nub, "region-size", &error_fatal);
                uint64_t smc_rgn_base = apple_dt_get_prop_u64(smc_nub, "region-base", &error_fatal);
                SysBusDevice *smc = apple_smc_create(smc_n, APPLE_A7IOP_V4, smc_rgn_sz);
                object_property_add_child(OBJECT(s), "smc", OBJECT(smc));
                AppleDTProp *sreg_p = apple_dt_get_prop(smc_n, "reg");
                if (sreg_p && sreg_p->data && sreg_p->len >= 32) {
                    const uint64_t *sreg = (const uint64_t *)sreg_p->data;
                    sysbus_mmio_map(smc, 0, T8110_ARM_IO_BASE + sreg[0]);
                    sysbus_mmio_map(smc, 1, T8110_ARM_IO_BASE + sreg[2]);
                    sysbus_mmio_map(smc, 2, smc_rgn_base);
                }
                AppleDTProp *sirq_p = apple_dt_get_prop(smc_n, "interrupts");
                if (sirq_p && sirq_p->data) {
                    const uint32_t *sirqs = (const uint32_t *)sirq_p->data;
                    uint32_t nirq = sirq_p->len / sizeof(uint32_t);
                    for (uint32_t ii = 0; ii < nirq; ii++) {
                        sysbus_connect_irq(smc, (int)ii,
                                           apple_aic2_get_irq(s->aic2, (int)sirqs[ii]));
                    }
                }
                sysbus_realize_and_unref(smc, &error_fatal);
            }

            t8110_wire_dt_gpio(s, arm_io, "gpio",     0x23c100000ULL);
            t8110_wire_dt_gpio(s, arm_io, "aop-gpio", 0x24a820000ULL);
            t8110_wire_dt_gpio(s, arm_io, "nub-gpio", 0x23d1f0000ULL);
            t8110_wire_dt_gpio(s, arm_io, "smc-gpio", 0x23e820000ULL);

            static const char * const i2c_nodes[] = {
                "i2c0", "i2c1", "i2c2", "i2c3", "i2c4",
                "smc-i2c0", "smc-i2c1", "aop-i2c0", "aop-i2c1", NULL
            };
            for (int ii = 0; i2c_nodes[ii] != NULL; ii++) {
                t8110_wire_dt_i2c(s, arm_io, i2c_nodes[ii]);
            }

            /* Stage 3: Hardware AppleS8000AES DMA Engine (SID 1 on dart-sio, IRQ 659) */
            AppleDTNode *aes_n = apple_dt_get_node(arm_io, "aes");
            if (aes_n) {
                SysBusDevice *aes = apple_aes_create(aes_n, T8110_D16AP_BOARD_ID);
                object_property_add_child(OBJECT(s), "aes", OBJECT(aes));
                AppleDTProp *areg_p = apple_dt_get_prop(aes_n, "reg");
                if (areg_p && areg_p->data && areg_p->len >= 32) {
                    const uint64_t *areg = (const uint64_t *)areg_p->data;
                    sysbus_mmio_map(aes, 0, T8110_ARM_IO_BASE + areg[0]);
                    sysbus_mmio_map(aes, 1, T8110_ARM_IO_BASE + areg[2]);
                }
                AppleDTProp *airq_p = apple_dt_get_prop(aes_n, "interrupts");
                if (airq_p && airq_p->data && airq_p->len >= 4) {
                    sysbus_connect_irq(aes, 0,
                        apple_aic2_get_irq(s->aic2, (int)*(const uint32_t *)airq_p->data));
                }
                object_property_add_const_link(OBJECT(aes), "dma-mr",
                                               OBJECT(&s->dart_sio.iommus[1].iommu));
                sysbus_realize_and_unref(aes, &error_fatal);
            }

            /* Stage 3: Apple Type-C USB PHY + Synopsys DWC3/DWC2 DRD (dart-usb SID 3 & 0) */
            AppleDTNode *atc_phy_n = apple_dt_get_node(arm_io, "atc-phy");
            AppleDTNode *usb_drd_n = apple_dt_get_node(arm_io, "usb-drd");
            if (atc_phy_n && usb_drd_n) {
                DeviceState *atc = qdev_new(TYPE_APPLE_TYPEC);
                object_property_add_child(OBJECT(s), "atc", OBJECT(atc));
                const char *uaddr = (s->usb_conn_addr && s->usb_conn_addr[0])
                    ? s->usb_conn_addr
                    : "/tmp/t8110-usb.sock";
                object_property_set_str(OBJECT(atc), "conn-addr", uaddr, &error_fatal);
                object_property_add_const_link(OBJECT(atc), "dma-xhci",
                                               OBJECT(&s->dart_usb.iommus[3].iommu));
                object_property_add_const_link(OBJECT(atc), "dma-drd",
                                               OBJECT(&s->dart_usb.iommus[3].iommu));
                object_property_add_const_link(OBJECT(atc), "dma-otg",
                                               OBJECT(&s->dart_usb.iommus[0].iommu));
                AppleDTProp *preg_p = apple_dt_get_prop(atc_phy_n, "reg");
                hwaddr atc_base = (preg_p && preg_p->data && preg_p->len >= 16)
                    ? (T8110_ARM_IO_BASE + ((const uint64_t *)preg_p->data)[0])
                    : T8110_ATC_PHY_BASE;
                sysbus_mmio_map(SYS_BUS_DEVICE(atc), 0, atc_base);
                sysbus_realize_and_unref(SYS_BUS_DEVICE(atc), &error_fatal);
                AppleDTProp *uirq_p = apple_dt_get_prop(usb_drd_n, "interrupts");
                if (uirq_p && uirq_p->data && uirq_p->len >= 16) {
                    const uint32_t *uirqs = (const uint32_t *)uirq_p->data;
                    for (int ui = 0; ui < 4; ui++) {
                        sysbus_connect_irq(SYS_BUS_DEVICE(atc), ui,
                                           apple_aic2_get_irq(s->aic2, (int)uirqs[ui]));
                    }
                }
                sysbus_connect_irq(SYS_BUS_DEVICE(atc), 4,
                                   apple_aic2_get_irq(s->aic2, 776));
            }

            /* Stage 3: Live OpenSEP -> SEPOS (0x3_4000_0000) over AppleASCWrapV4 (/arm-io/sep) */
            AppleDTNode *sep_n = apple_dt_get_node(arm_io, "sep");
            if (sep_n && s->sep) {
                AppleDTProp *ep_reg = apple_dt_get_prop(sep_n, "reg");
                const uint64_t *sregs = (ep_reg && ep_reg->data && ep_reg->len >= 32)
                    ? (const uint64_t *)ep_reg->data
                    : NULL;
                uint64_t sep_mmio0_sz = sregs ? sregs[1] : 0x6c000ULL;
                DeviceState *sep_dev = qdev_new(TYPE_APPLE_A7IOP);
                s->sep_iop = APPLE_A7IOP(sep_dev);
                apple_a7iop_init(s->sep_iop, "SEP", sep_mmio0_sz, APPLE_A7IOP_V4,
                                 &t8110_sep_a7iop_ops, t8110_sep_tx_bh);
                /* Bind handle_messages_bh opaque to machine state s */
                if (s->sep_iop->iop_mailbox->handle_messages_bh) {
                    qemu_bh_delete(s->sep_iop->iop_mailbox->handle_messages_bh);
                }
                s->sep_iop->iop_mailbox->handle_messages_bh =
                    qemu_bh_new(t8110_sep_tx_bh, s);
                object_property_add_child(OBJECT(s), "sep", OBJECT(sep_dev));
                sysbus_mmio_map(SYS_BUS_DEVICE(sep_dev), 0,
                                sregs ? (T8110_ARM_IO_BASE + sregs[0]) : T8110_SEP_ASC_BASE);
                if (sregs && sregs[3] > 0) {
                    memory_region_init_ram(&s->mr_sep_mbox_v4, NULL,
                                           "t8110.sep_aux_v4", sregs[3], &error_fatal);
                    memory_region_add_subregion(sysmem, T8110_ARM_IO_BASE + sregs[2],
                                                &s->mr_sep_mbox_v4);
                }
                AppleDTProp *ep_irq = apple_dt_get_prop(sep_n, "interrupts");
                if (ep_irq && ep_irq->data) {
                    const uint32_t *sirqs = (const uint32_t *)ep_irq->data;
                    uint32_t nirq = ep_irq->len / sizeof(uint32_t);
                    for (uint32_t si = 0; si < nirq; si++) {
                        sysbus_connect_irq(SYS_BUS_DEVICE(sep_dev), (int)si,
                                           apple_aic2_get_irq(s->aic2, (int)sirqs[si]));
                    }
                }
                sysbus_realize_and_unref(SYS_BUS_DEVICE(sep_dev), &error_fatal);
                qemu_register_reset(t8110_post_reset_cb, s);
            }
        }

        /* Enter OpenAVB .handoff at 0x0017_0000 in Guest EL1h (X0=boot_args_pa, X30=sptm_entry_pa) */
        ohv_set_cpu_boot_entry_ex(0, 0x00170000ULL,
                                  s->boot_imgs.boot_args_pa,
                                  s->boot_imgs.sptm_entry_pa,
                                  false);
    } else {
        ohv_set_cpu_boot_entry(0, T8110_AVP_ROM_BASE, 0ULL, true);
    }
}

/* ==================== Machine Properties & Registration ==================== */

#define DEFINE_T8110_STR_PROP(fn_suffix, field)                                \
    static char *t8110_get_##fn_suffix(Object *obj, Error **errp)              \
    {                                                                          \
        (void)errp;                                                            \
        return g_strdup(APPLE_T8110_MACHINE(obj)->field);                      \
    }                                                                          \
    static void t8110_set_##fn_suffix(Object *obj, const char *val, Error **errp) \
    {                                                                          \
        (void)errp;                                                            \
        AppleT8110MachineState *s = APPLE_T8110_MACHINE(obj);                  \
        g_free(s->field);                                                      \
        s->field = g_strdup(val);                                              \
    }

DEFINE_T8110_STR_PROP(avp_rom, avp_rom_path)
DEFINE_T8110_STR_PROP(sep_rom, sep_rom_path)
DEFINE_T8110_STR_PROP(sepfw, sepfw_path)
DEFINE_T8110_STR_PROP(llb, llb_path)
DEFINE_T8110_STR_PROP(util_blk, util_blk_path)
DEFINE_T8110_STR_PROP(fw_dir, fw_dir)
DEFINE_T8110_STR_PROP(ramdisk, ramdisk_path)
DEFINE_T8110_STR_PROP(trustcache, trustcache_path)
DEFINE_T8110_STR_PROP(cmdline, cmdline)
DEFINE_T8110_STR_PROP(usb_conn_addr, usb_conn_addr)
DEFINE_T8110_STR_PROP(exit_milestone, exit_milestone)

static bool t8110_get_force_dfu(Object *obj, Error **errp)
{
    (void)errp;
    return APPLE_T8110_MACHINE(obj)->force_dfu;
}
static void t8110_set_force_dfu(Object *obj, bool val, Error **errp)
{
    (void)errp;
    APPLE_T8110_MACHINE(obj)->force_dfu = val;
}

static bool t8110_get_exit_dfu(Object *obj, Error **errp)
{
    (void)errp;
    return APPLE_T8110_MACHINE(obj)->exit_on_dfu_ready;
}
static void t8110_set_exit_dfu(Object *obj, bool val, Error **errp)
{
    (void)errp;
    APPLE_T8110_MACHINE(obj)->exit_on_dfu_ready = val;
}

static int t8110_get_pa_range(MachineState *ms)
{
    (void)ms;
    return 40;
}

static void t8110_instance_init(Object *obj)
{
    AppleT8110MachineState *s = APPLE_T8110_MACHINE(obj);
    s->ecid = 0x00008A1C5BDE173EULL;
}

static void t8110_machine_class_init(ObjectClass *oc, const void *data)
{
    (void)data;
    MachineClass *mc = MACHINE_CLASS(oc);
    mc->desc = "Apple T8110 (A15 Bionic — iPhone 13 mini / D16AP) over OHV";
    mc->init = t8110_machine_init;
    mc->max_cpus = T8110_MAX_CPUS;
    mc->default_cpus = 1;
    mc->default_ram_size = 4ULL * GiB;
    mc->default_cpu_type = ARM_CPU_TYPE_NAME("max");
    mc->hvf_get_physical_address_range = t8110_get_pa_range;

    object_class_property_add_str(oc, "avp-rom", t8110_get_avp_rom, t8110_set_avp_rom);
    object_class_property_add_str(oc, "sep-rom", t8110_get_sep_rom, t8110_set_sep_rom);
    object_class_property_add_str(oc, "sepfw", t8110_get_sepfw, t8110_set_sepfw);
    object_class_property_add_str(oc, "llb", t8110_get_llb, t8110_set_llb);
    object_class_property_add_str(oc, "util-blk", t8110_get_util_blk, t8110_set_util_blk);
    object_class_property_add_str(oc, "fw-dir", t8110_get_fw_dir, t8110_set_fw_dir);
    object_class_property_add_str(oc, "ramdisk", t8110_get_ramdisk, t8110_set_ramdisk);
    object_class_property_add_str(oc, "trustcache", t8110_get_trustcache, t8110_set_trustcache);
    object_class_property_add_str(oc, "cmdline", t8110_get_cmdline, t8110_set_cmdline);
    object_class_property_add_str(oc, "usb-conn-addr", t8110_get_usb_conn_addr, t8110_set_usb_conn_addr);
    object_class_property_add_str(oc, "exit-on-milestone", t8110_get_exit_milestone, t8110_set_exit_milestone);
    object_class_property_add_bool(oc, "force-dfu", t8110_get_force_dfu, t8110_set_force_dfu);
    object_class_property_add_bool(oc, "exit-on-dfu-ready", t8110_get_exit_dfu, t8110_set_exit_dfu);
}

static const TypeInfo t8110_machine_info = {
    .name = TYPE_APPLE_T8110_MACHINE,
    .parent = TYPE_MACHINE,
    .instance_size = sizeof(AppleT8110MachineState),
    .instance_init = t8110_instance_init,
    .class_init = t8110_machine_class_init,
};

static void t8110_machine_register_types(void)
{
    type_register_static(&t8110_dart_iommu_info);
    type_register_static(&t8110_machine_info);
}

type_init(t8110_machine_register_types);
