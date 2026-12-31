#ifndef VPHONE_HV_T8110_BOARD_H
#define VPHONE_HV_T8110_BOARD_H

#include "vphone_hv_frame.h"
#include "vphone_hv_t8110_coproc.h"

#include <Hypervisor/Hypervisor.h>
#include <mach/mach.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* ============================================================================
 * T8110 (iPhone14,4 / D16AP) Board Abstraction for vphone-hv
 *
 * Provides the userspace hardware model needed to decouple vphone-hv from
 * vphone600's GICv3 / PL011 / ParavirtualizedGraphics assumptions:
 *   1. Thread-safe userspace AIC2 (896 lines, 1024-slot layout, wired-OR
 *      per-source reference counting for shared IRQ lines like #469).
 *   2. Thread-safe Samsung UART (`uart-1,samsung`, TX/RX FIFO + UINTSP/UINTM)
 *      driving AIC2 #639.
 *   3. Grounded D16AP non-shadowing MMIO bus derived from DeviceTree.d16ap:
 *      explicitly routes the 4 disjoint sub-apertures inside sgx[0] (64 MiB)
 *      without shadowing gfx-asc, models DART-DCP / DART-DISP0 wired-OR fault
 *      lines (#469) and PMGR dependency chains (GFX gate 261, DCP gate 372),
 *      and forwards ASCv4 MMIO / PMGR / scanout over AF_UNIX to --gfx-worker
 *      and --dcp-worker while feeding VPhoneDisplaySink zero-copy from shared
 *      1x ledger-tagged Mach DRAM with synchronized cold-reset epoch fencing.
 *   4. Extensible AP system-register trap hook seam (`vphone_t8110_sysreg_hook_fn`)
 *      reserved for empirically verified D16AP SPTM/TXM sysreg handlers.
 * ============================================================================ */

/* Grounded D16AP physical memory, AP CPU/CPM identity & display defaults (DeviceTree.d16ap.im4p) */
#define VPHONE_T8110_DRAM_BASE             0x800000000ULL
#define VPHONE_T8110_CANVAS_WIDTH          1125U
#define VPHONE_T8110_CANVAS_HEIGHT         2436U
#define VPHONE_T8110_BLIZZARD_MIDR_EL1     0x610f0300ULL
#define VPHONE_T8110_AVALANCHE_MIDR_EL1    0x610f0310ULL
#define VPHONE_T8110_AMXIDR_V2             0x3ULL
#define VPHONE_T8110_INITIAL_GUEST_TIMEBASE 0x1000000ULL

/* Grounded D16AP /cpus/cpu0..5 implementation register windows (DeviceTree.d16ap.im4p) */
#define VPHONE_T8110_CPU_CORE_COUNT        6U
#define VPHONE_T8110_CPM_CLUSTER_COUNT     2U
#define VPHONE_T8110_CPU0_DBG_BASE         0x210010000ULL
#define VPHONE_T8110_CPU1_DBG_BASE         0x210110000ULL
#define VPHONE_T8110_CPU2_DBG_BASE         0x210210000ULL
#define VPHONE_T8110_CPU3_DBG_BASE         0x210310000ULL
#define VPHONE_T8110_CPU4_DBG_BASE         0x211010000ULL
#define VPHONE_T8110_CPU5_DBG_BASE         0x211110000ULL
#define VPHONE_T8110_CPU_DBG_SIZE          0x000004000ULL
#define VPHONE_T8110_CPU0_IMPL_BASE        0x210050000ULL
#define VPHONE_T8110_CPU1_IMPL_BASE        0x210150000ULL
#define VPHONE_T8110_CPU2_IMPL_BASE        0x210250000ULL
#define VPHONE_T8110_CPU3_IMPL_BASE        0x210350000ULL
#define VPHONE_T8110_CPU4_IMPL_BASE        0x211050000ULL
#define VPHONE_T8110_CPU5_IMPL_BASE        0x211150000ULL
#define VPHONE_T8110_CPU_IMPL_SIZE         0x000009008ULL
#define VPHONE_T8110_CPM0_IMPL_BASE        0x210e40000ULL
#define VPHONE_T8110_CPM1_IMPL_BASE        0x211e40000ULL
#define VPHONE_T8110_CPM_IMPL_SIZE         0x000009010ULL

/* Grounded D16AP MMIO windows (explicitly non-shadowing, pairwise disjoint) */
#define VPHONE_T8110_MCC_LOW_BASE          0x200000000ULL
#define VPHONE_T8110_MCC_LOW_SIZE          0x000300000ULL /* AMCC planes 0..3 + non-plane + DCS */
#define VPHONE_T8110_MCC_BCAST_BASE        0x200f00000ULL
#define VPHONE_T8110_MCC_BCAST_SIZE        0x000100000ULL /* AMCC broadcast plane */

#define VPHONE_T8110_SGX_SUPER_BASE        0x204000000ULL
#define VPHONE_T8110_SGX_SUPER_SIZE        0x004000000ULL /* 64 MiB enclosing super-aperture (NOT routed blindly) */

#define VPHONE_T8110_SGX_CORE_BASE         0x204000000ULL
#define VPHONE_T8110_SGX_CORE_SIZE         0x000020000ULL
#define VPHONE_T8110_SGX_FENDER_BASE       0x204d00000ULL
#define VPHONE_T8110_SGX_FENDER_SIZE       0x000062000ULL
#define VPHONE_T8110_GFX_ASC1_BASE         0x206050000ULL
#define VPHONE_T8110_GFX_ASC1_SIZE         0x000000008ULL
#define VPHONE_T8110_GFX_ASC0_BASE         0x206400000ULL
#define VPHONE_T8110_GFX_ASC0_SIZE         0x00006c000ULL

#define VPHONE_T8110_DISP0_BASE            0x230000000ULL
#define VPHONE_T8110_DISP0_SIZE            0x0001e0000ULL
#define VPHONE_T8110_DART_DISP0_1_BASE     0x231300000ULL
#define VPHONE_T8110_DART_DISP0_1_SIZE     0x000004000ULL
#define VPHONE_T8110_DART_DISP0_0_BASE     0x231304000ULL
#define VPHONE_T8110_DART_DISP0_0_SIZE     0x000004000ULL
#define VPHONE_T8110_DART_DCP_BASE         0x23130c000ULL
#define VPHONE_T8110_DART_DCP_SIZE         0x000004000ULL
#define VPHONE_T8110_DART_USB_BASE         0x261030000ULL
#define VPHONE_T8110_DCP1_BASE             0x231850000ULL
#define VPHONE_T8110_DCP1_SIZE             0x000004000ULL
#define VPHONE_T8110_DCP0_BASE             0x231c00000ULL
#define VPHONE_T8110_DCP0_SIZE             0x00006c000ULL

#define VPHONE_T8110_AES_BASE              0x23500c000ULL
#define VPHONE_T8110_AES_SIZE              0x000004000ULL
#define VPHONE_T8110_UART0_BASE            0x235200000ULL
#define VPHONE_T8110_UART0_SIZE            0x000004000ULL
#define VPHONE_T8110_AIC_BASE              0x23b0c0000ULL
#define VPHONE_T8110_AIC_SIZE              0x000020000ULL
#define VPHONE_T8110_PMGR_BASE             0x23b700000ULL
#define VPHONE_T8110_PMGR_SIZE             0x0000cc000ULL
#define VPHONE_T8110_PMGR_NUB_BASE         0x23d280000ULL
#define VPHONE_T8110_PMGR_NUB_SIZE         0x00007c000ULL
#define VPHONE_T8110_PMGR_WIN2_BASE        0x23b000000ULL
#define VPHONE_T8110_PMGR_WIN2_SIZE        0x000070000ULL
#define VPHONE_T8110_PMGR_WIN3_BASE        0x23d200000ULL
#define VPHONE_T8110_PMGR_WIN3_SIZE        0x00007c000ULL
#define VPHONE_T8110_PMGR_MISC_BASE        0x23d004000ULL
#define VPHONE_T8110_PMGR_MISC_SIZE        0x000001000ULL
#define VPHONE_T8110_DCP_EXPERT_CTRL_BASE  0x23d008000ULL
#define VPHONE_T8110_DCP_EXPERT_CTRL_SIZE  0x000001000ULL
#define VPHONE_T8110_PMGR_WIN27_BASE       0x23b204000ULL
#define VPHONE_T8110_PMGR_WIN27_SIZE       0x000004000ULL
#define VPHONE_T8110_PMGR_PTD_BASE         0x23b3c0000ULL
#define VPHONE_T8110_PMGR_PTD_SIZE         0x000020000ULL
#define VPHONE_T8110_PMGR_ECPM_CTL_BASE    0x210e20000ULL
#define VPHONE_T8110_PMGR_PCPM_CTL_BASE    0x211e20000ULL
#define VPHONE_T8110_PMGR_CPM_CTL_SIZE     0x000002000ULL
#define VPHONE_T8110_PMGR_ECPM_DVFS_BASE   0x210e70000ULL
#define VPHONE_T8110_PMGR_PCPM_DVFS_BASE   0x211e70000ULL
#define VPHONE_T8110_PMGR_DVFS_SIZE        0x000010000ULL
#define VPHONE_T8110_PMGR_BRIDGE0_BASE     0x225000000ULL
#define VPHONE_T8110_PMGR_BRIDGE0_SIZE     0x00000c000ULL
#define VPHONE_T8110_PMGR_ISP_BRG_BASE     0x22a000000ULL
#define VPHONE_T8110_PMGR_ISP_BRG_SIZE     0x01000000ULL
#define VPHONE_T8110_PMGR_DISP_BRG_BASE    0x232000000ULL
#define VPHONE_T8110_PMGR_DISP_BRG_SIZE    0x01000000ULL
#define VPHONE_T8110_PMGR_USB_BRG_BASE     0x260000000ULL
#define VPHONE_T8110_PMGR_USB_BRG_SIZE     0x01000000ULL
#define VPHONE_T8110_ATC_PHY_BASE          0x261000000ULL
#define VPHONE_T8110_ATC_PHY_SIZE          0x000008000ULL
#define VPHONE_T8110_USB_DRD_BASE          0x261010000ULL
#define VPHONE_T8110_USB_DRD_SIZE          0x000014000ULL
#define VPHONE_T8110_SCALER0_BASE          0x263000000ULL
#define VPHONE_T8110_SCALER0_SIZE          0x000028000ULL
#define VPHONE_T8110_JPEG0_BASE            0x265000000ULL
#define VPHONE_T8110_JPEG1_BASE            0x265008000ULL
#define VPHONE_T8110_JPEG_SIZE             0x000004000ULL
#define VPHONE_T8110_AVD_BASE              0x269000000ULL
#define VPHONE_T8110_AVD_SIZE              0x000404000ULL
#define VPHONE_T8110_APR_BASE              0x26d000000ULL
#define VPHONE_T8110_APR_SIZE              0x000004000ULL
#define VPHONE_T8110_SPI3_BASE             0x23510c000ULL
#define VPHONE_T8110_SPI3_SIZE             0x000004000ULL
#define VPHONE_T8110_SEP0_BASE             0x25e400000ULL
#define VPHONE_T8110_SEP0_SIZE             0x00006c000ULL
#define VPHONE_T8110_SEP1_BASE             0x25e050000ULL
#define VPHONE_T8110_SEP1_SIZE             0x000060000ULL
#define VPHONE_T8110_DWI_BASE              0x23b200000ULL
#define VPHONE_T8110_DWI_SIZE              0x000004000ULL
#define VPHONE_T8110_MCA_DMA_BASE          0x238300000ULL
#define VPHONE_T8110_MCA_DMA_SIZE          0x00030000ULL
#define VPHONE_T8110_MCA_BASE              0x238400000ULL
#define VPHONE_T8110_MCA_SIZE              0x00018000ULL
#define VPHONE_T8110_MCA_SW_BASE           0x238500000ULL
#define VPHONE_T8110_MCA_SW_SIZE           0x00004000ULL
#define VPHONE_T8110_GPIO_AP_BASE          0x23c100000ULL
#define VPHONE_T8110_GPIO_AP_SIZE          0x000100000ULL
#define VPHONE_T8110_GPIO_NUB_BASE         0x23d1f0000ULL
#define VPHONE_T8110_GPIO_NUB_SIZE         0x000004000ULL
#define VPHONE_T8110_AON_TIMER_BASE        0x23d2a8000ULL
#define VPHONE_T8110_AON_TIMER_SIZE        0x000000008ULL
#define VPHONE_T8110_WDT_BASE              0x23d2b0000ULL
#define VPHONE_T8110_WDT_SIZE              0x000004000ULL
#define VPHONE_T8110_WDT_AUX0_ADDR         0x23d2b8008ULL
#define VPHONE_T8110_WDT_AUX1_ADDR         0x23d2b800cULL
#define VPHONE_T8110_WDT_AUX2_ADDR         0x23d2bc210ULL
#define VPHONE_T8110_AES_DISABLE_BASE      0x23d2dc000ULL
#define VPHONE_T8110_AES_DISABLE_SIZE      0x000000010ULL
#define VPHONE_T8110_NUB_SPMI0_WIN0_BASE   0x23d714000ULL
#define VPHONE_T8110_NUB_SPMI0_WIN1_BASE   0x23d704000ULL
#define VPHONE_T8110_NUB_SPMI1_WIN0_BASE   0x23d794000ULL
#define VPHONE_T8110_NUB_SPMI1_WIN1_BASE   0x23d784000ULL
#define VPHONE_T8110_AOP_SPMI0_WIN0_BASE   0x24a894000ULL
#define VPHONE_T8110_AOP_SPMI0_WIN1_BASE   0x24a884000ULL
#define VPHONE_T8110_AOP_SPMI1_WIN0_BASE   0x24a8d4000ULL
#define VPHONE_T8110_AOP_SPMI1_WIN1_BASE   0x24a8c4000ULL
#define VPHONE_T8110_SPMI_WIN_SIZE         0x000004000ULL
#define VPHONE_T8110_SMC1_BASE             0x23e050000ULL
#define VPHONE_T8110_SMC1_SIZE             0x000004000ULL
#define VPHONE_T8110_SMC0_BASE             0x23e400000ULL
#define VPHONE_T8110_SMC0_SIZE             0x00006c000ULL
#define VPHONE_T8110_SMC_TIMERS_BASE       0x23e810000ULL
#define VPHONE_T8110_SMC_TIMERS_SIZE       0x000004000ULL
#define VPHONE_T8110_SMC_SRAM_BASE         0x23fe00000ULL
#define VPHONE_T8110_SMC_SRAM_SIZE         0x000004000ULL
#define VPHONE_T8110_GPIO_SMC_BASE         0x23e820000ULL
#define VPHONE_T8110_GPIO_SMC_SIZE         0x000004000ULL
#define VPHONE_T8110_GPIO_AOP_BASE         0x24a820000ULL
#define VPHONE_T8110_GPIO_AOP_SIZE         0x000004000ULL
#define VPHONE_T8110_GPIO_MTP_BASE         0x24e820000ULL
#define VPHONE_T8110_GPIO_MTP_SIZE         0x000004000ULL
#define VPHONE_T8110_DOCK_MTP_WIN0_BASE    0x24eb00000ULL
#define VPHONE_T8110_DOCK_MTP_WIN1_BASE    0x24eb14000ULL
#define VPHONE_T8110_DOCK_MTP_WIN2_BASE    0x24eb30000ULL
#define VPHONE_T8110_DOCK_MTP_WIN3_BASE    0x24eb34000ULL
#define VPHONE_T8110_DOCK_MTP_WIN4_BASE    0x24eb28000ULL
#define VPHONE_T8110_DOCK_MTP_WIN5_BASE    0x24eb2c000ULL
#define VPHONE_T8110_DOCK_MTP_WIN_SIZE     0x000001000ULL
#define VPHONE_T8110_ANS_ASC1_BASE         0x277050000ULL
#define VPHONE_T8110_ANS_ASC1_SIZE         0x000004000ULL
#define VPHONE_T8110_ANS_ASC0_BASE         0x277400000ULL
#define VPHONE_T8110_ANS_ASC0_SIZE         0x00006c000ULL
#define VPHONE_T8110_ANS_AUX2_BASE         0x27b100000ULL
#define VPHONE_T8110_ANS_AUX2_SIZE         0x000044000ULL
#define VPHONE_T8110_ANS_AUX0_BASE         0x27bb90000ULL
#define VPHONE_T8110_ANS_AUX0_SIZE         0x00000c000ULL
#define VPHONE_T8110_SART_ANS_BASE         0x27bc50000ULL
#define VPHONE_T8110_SART_ANS_SIZE         0x00000c000ULL
#define VPHONE_T8110_ANS_NVME_BASE         0x27bcc0000ULL
#define VPHONE_T8110_ANS_NVME_SIZE         0x000060000ULL
#define VPHONE_T8110_ANS_AUX1_BASE         0x27bd47c00ULL
#define VPHONE_T8110_ANS_AUX1_SIZE         0x000004000ULL

#define VPHONE_T8110_TIMEBASE_HZ           24000000ULL

/* Grounded D16AP PMGR physical power-state register addresses & gate IDs */
#define VPHONE_T8110_PMGR_SIO_BUSIF_ADDR   0x23b7001a8ULL
#define VPHONE_T8110_PMGR_SIO_ADDR         0x23b7001b0ULL
#define VPHONE_T8110_PMGR_UART_P_ADDR      0x23b700208ULL
#define VPHONE_T8110_PMGR_UART0_ADDR       0x23b700248ULL
#define VPHONE_T8110_PMGR_RMX_ADDR         0x23b700310ULL
#define VPHONE_T8110_PMGR_DISP0_SYS_ADDR   0x23b700340ULL
#define VPHONE_T8110_PMGR_DISP0_FE_ADDR    0x23b700348ULL
#define VPHONE_T8110_PMGR_GFX_ADDR         0x23b7003c8ULL
#define VPHONE_T8110_PMGR_DISP0_CPU0_ADDR  0x23b710000ULL

#define VPHONE_T8110_PMGR_GATE_GFX_ASC     261U
#define VPHONE_T8110_PMGR_GATE_DCP         372U

/* Grounded D16AP AIC2 interrupt numbers */
#define VPHONE_T8110_IRQ_SEP_0             261U
#define VPHONE_T8110_IRQ_SEP_1             260U
#define VPHONE_T8110_IRQ_SEP_2             263U
#define VPHONE_T8110_IRQ_SEP_3             262U
#define VPHONE_T8110_IRQ_AOP_SPMI0         337U
#define VPHONE_T8110_IRQ_AOP_SPMI1         341U
#define VPHONE_T8110_IRQ_NUB_SPMI0         365U
#define VPHONE_T8110_IRQ_NUB_SPMI1         375U
#define VPHONE_T8110_IRQ_SMC_BASE          423U
#define VPHONE_T8110_IRQ_SMC_0             423U
#define VPHONE_T8110_IRQ_SMC_1             422U
#define VPHONE_T8110_IRQ_SMC_2             425U
#define VPHONE_T8110_IRQ_SMC_3             424U
#define VPHONE_T8110_IRQ_DCP_0             455U
#define VPHONE_T8110_IRQ_DCP_1             454U
#define VPHONE_T8110_IRQ_DCP_2             457U
#define VPHONE_T8110_IRQ_DCP_3             456U
#define VPHONE_T8110_IRQ_DART_DISPLAY      469U /* Shared wired-OR: dart-dcp + dart-disp0[0] + dart-disp0[1] */
#define VPHONE_T8110_IRQ_DART_USB          0x30aU
#define VPHONE_T8110_IRQ_GFX_ASC_0         610U
#define VPHONE_T8110_IRQ_GFX_ASC_1         609U
#define VPHONE_T8110_IRQ_GFX_ASC_2         612U
#define VPHONE_T8110_IRQ_GFX_ASC_3         611U
#define VPHONE_T8110_IRQ_ANS_ASC_0         618U
#define VPHONE_T8110_IRQ_ANS_ASC_1         617U
#define VPHONE_T8110_IRQ_ANS_ASC_2         620U
#define VPHONE_T8110_IRQ_ANS_ASC_3         619U
#define VPHONE_T8110_IRQ_ANS_NVME          624U
#define VPHONE_T8110_IRQ_UART0             639U
#define VPHONE_T8110_IRQ_AES               659U

/* ==================== Userspace AIC2 (`aic,2`) ==================== */

#define VPHONE_T8110_AIC2_LINE_COUNT       896U
#define VPHONE_T8110_AIC2_CAPACITY         1024U
#define VPHONE_T8110_AIC2_SLOTS            (VPHONE_T8110_AIC2_CAPACITY / 32U)
#define VPHONE_T8110_AIC2_BANK_BYTES       ((uint64_t)VPHONE_T8110_AIC2_SLOTS * 4ULL)
#define VPHONE_T8110_AIC2_REG_CONFIG       0x2000ULL
#define VPHONE_T8110_AIC2_REG_SW_SET       (VPHONE_T8110_AIC2_REG_CONFIG + (uint64_t)VPHONE_T8110_AIC2_CAPACITY * 4ULL)
#define VPHONE_T8110_AIC2_REG_SW_CLR       (VPHONE_T8110_AIC2_REG_SW_SET + VPHONE_T8110_AIC2_BANK_BYTES)
#define VPHONE_T8110_AIC2_REG_MASK_SET     (VPHONE_T8110_AIC2_REG_SW_CLR + VPHONE_T8110_AIC2_BANK_BYTES)
#define VPHONE_T8110_AIC2_REG_MASK_CLR     (VPHONE_T8110_AIC2_REG_MASK_SET + VPHONE_T8110_AIC2_BANK_BYTES)
#define VPHONE_T8110_AIC2_REG_HW_STATE     (VPHONE_T8110_AIC2_REG_MASK_CLR + VPHONE_T8110_AIC2_BANK_BYTES)
#define VPHONE_T8110_AIC2_REG_EVENT        0x4000ULL
/* Real T8110 AppleInterruptControllerV2 hardware bank layout (die stride 0x4a00, iack @ 0x8000). */
#define VPHONE_T8110_AIC2_HW_BANK_BYTES    0x200ULL
#define VPHONE_T8110_AIC2_TS_CFG_BASE      0x1800ULL
#define VPHONE_T8110_AIC2_TS_COUNT         16U
#define VPHONE_T8110_AIC2_HW_SW_SET        0x6000ULL
#define VPHONE_T8110_AIC2_HW_SW_CLR        0x6200ULL
#define VPHONE_T8110_AIC2_HW_MASK_SET      0x6400ULL
#define VPHONE_T8110_AIC2_HW_MASK_CLR      0x6600ULL
#define VPHONE_T8110_AIC2_HW_HW_STATE      0x6800ULL
#define VPHONE_T8110_AIC2_IACK_OFFSET      0x8000ULL

#define VPHONE_T8110_AIC2_MAX_SOURCES      32U

typedef void (*vphone_t8110_irq_wake_fn)(void *ctx);

/* Capture under the AIC lock and invoke after releasing device locks. */
typedef struct {
    vphone_t8110_irq_wake_fn callback;
    void *ctx;
} vphone_t8110_irq_wake_t;

typedef struct vphone_t8110_aic2 {
    pthread_mutex_t lock;
    uint32_t        control;
    uint32_t        routes[VPHONE_T8110_AIC2_CAPACITY];
    uint32_t        lines[VPHONE_T8110_AIC2_SLOTS];
    uint32_t        software[VPHONE_T8110_AIC2_SLOTS];
    uint32_t        masked[VPHONE_T8110_AIC2_SLOTS];
    uint32_t        ts_cfg[VPHONE_T8110_AIC2_TS_COUNT];
    /* Per-line wired-OR source bitmask (up to 32 independent sources per IRQ line). */
    uint32_t        line_sources[VPHONE_T8110_AIC2_LINE_COUNT];
    _Atomic bool    pending_atomic;
    uint64_t        events_claimed;
    uint32_t        last_event;
    vphone_t8110_irq_wake_fn wake_cb;
    void           *wake_ctx;
} vphone_t8110_aic2_t;

void     vphone_t8110_aic2_init(vphone_t8110_aic2_t *aic, vphone_t8110_irq_wake_fn wake_cb, void *wake_ctx);
void     vphone_t8110_aic2_destroy(vphone_t8110_aic2_t *aic);
void     vphone_t8110_aic2_set_wake_cb(vphone_t8110_aic2_t *aic, vphone_t8110_irq_wake_fn wake_cb, void *wake_ctx);
bool     vphone_t8110_aic2_is_pending(const vphone_t8110_aic2_t *aic);
bool     vphone_t8110_aic2_set_line(vphone_t8110_aic2_t *aic, uint32_t irq, bool high);
bool     vphone_t8110_aic2_set_line_source(vphone_t8110_aic2_t *aic, uint32_t irq, uint8_t source_id, bool high);
uint32_t vphone_t8110_aic2_line_refcount(vphone_t8110_aic2_t *aic, uint32_t irq);
bool     vphone_t8110_aic2_read(vphone_t8110_aic2_t *aic, uint64_t offset, uint32_t *out_val);
bool     vphone_t8110_aic2_write(vphone_t8110_aic2_t *aic, uint64_t offset, uint32_t val);

/* ==================== Samsung UART (`uart-1,samsung`) ==================== */

#define VPHONE_T8110_UART_RX_FIFO_CAP      16U
#define VPHONE_T8110_UART_TX_CAPTURE_CAP   65536U

typedef void (*vphone_t8110_uart_tx_fn)(uint8_t byte, void *ctx);
typedef void (*vphone_t8110_uart_irq_fn)(bool level, void *ctx);

typedef struct vphone_t8110_uart {
    pthread_mutex_t lock;
    uint32_t        ulcon;   /* +0x00 */
    uint32_t        ucon;    /* +0x04 */
    uint32_t        ufcon;   /* +0x08 */
    uint32_t        umcon;   /* +0x0c */
    uint32_t        latched; /* +0x10 latched status bits (bit 4=RX, bit 5=TX) */
    uint32_t        ubrdiv;  /* +0x28 */
    uint32_t        ufrac;   /* +0x2c */
    uint32_t        uintm;   /* +0x38 interrupt mask (1=masked, 0=unmasked) */
    uint8_t         rx_fifo[VPHONE_T8110_UART_RX_FIFO_CAP];
    uint32_t        rx_head;
    uint32_t        rx_tail;
    uint32_t        rx_count;
    uint8_t         tx_buf[VPHONE_T8110_UART_TX_CAPTURE_CAP];
    size_t          tx_len;
    uint64_t        tx_total;
    bool            irq_level;
    vphone_t8110_uart_irq_fn irq_cb;
    void           *irq_ctx;
    vphone_t8110_uart_tx_fn  tx_cb;
    void           *tx_ctx;
} vphone_t8110_uart_t;

void   vphone_t8110_uart_init(vphone_t8110_uart_t *u,
                              vphone_t8110_uart_irq_fn irq_cb, void *irq_ctx,
                              vphone_t8110_uart_tx_fn tx_cb, void *tx_ctx);
void   vphone_t8110_uart_destroy(vphone_t8110_uart_t *u);
void   vphone_t8110_uart_set_tx_cb(vphone_t8110_uart_t *u, vphone_t8110_uart_tx_fn tx_cb, void *tx_ctx);
bool   vphone_t8110_uart_is_pending(vphone_t8110_uart_t *u);
bool   vphone_t8110_uart_receive(vphone_t8110_uart_t *u, uint8_t byte);
bool   vphone_t8110_uart_read(vphone_t8110_uart_t *u, uint64_t offset, uint32_t width, uint32_t *out_val);
bool   vphone_t8110_uart_write(vphone_t8110_uart_t *u, uint64_t offset, uint32_t width, uint32_t val);
size_t vphone_t8110_uart_copy_tx(vphone_t8110_uart_t *u, uint8_t *out_buf, size_t cap);
void   vphone_t8110_uart_clear_tx(vphone_t8110_uart_t *u);

/* ==================== Pluggable AP System-Register Trap Seam (Track A) ==================== */

#define VPHONE_T8110_MAX_SYSREG_HOOKS      16U

typedef struct vphone_t8110_sysreg_trap {
    uint32_t  cpu_id;
    hv_vcpu_t vcpu;
    uint64_t  pc;
    uint64_t  syndrome;
    uint32_t  op0;
    uint32_t  op1;
    uint32_t  crn;
    uint32_t  crm;
    uint32_t  op2;
    uint32_t  rt;
    bool      is_read;
    uint64_t  guest_now; /* Optional monotonic guest timebase; 0 falls back to mach_absolute_time() */
} vphone_t8110_sysreg_trap_t;

/* Return true when the hook handled the trapped MSR/MRS instruction (updating
 * *inout_val on reads or consuming *inout_val on writes). Return false to let
 * subsequent hooks or fallback handling run. */
typedef bool (*vphone_t8110_sysreg_hook_fn)(
    const vphone_t8110_sysreg_trap_t *trap,
    uint64_t *inout_val,
    void *user_ctx);

/* ==================== Empirical D16AP AP System-Register Bank (Track A) ==================== */

#define VPHONE_T8110_AP_SYSREGS_MAX_CPUS   8U

typedef struct vphone_t8110_ap_sysregs_profile {
    bool apsts_ready;   /* S3_6_C15_C12_4 (APSTS_EL1) ready bit (false = stall negative control) */
    bool debug_lock;    /* S2_0_C1_C0_4 / S2_0_C1_C1_4 (OSLAR_EL1 / OSLSR_EL1) */
    bool sprr;          /* S3_6_C15_C1_0/5/6 + S3_6_C15_C3_0/1 (SPRR config/perm/umask) */
    bool pac;           /* APCTL_EL1, PACKeyControl, KERNKeyLo/Hi, VMKey[0..3] */
    bool hid;           /* EHID0/4/10 + HIDAux */
    bool counter;       /* S3_4_C15_C10_6 (24 MHz timebase alias) */
    bool el2;           /* Emulated EL2 UNDEF traps: TPIDR_EL2 / HCR_EL2 */
    bool gxf;           /* GXF_CONFIG/STATUS/ENTER/ABORT/VMSA_LOCK/GL1 regs/DomainCtl */
    bool cpu_lock;      /* APVMSACtl, APSecurityCtl0/1, GXFExtraCtl */
    bool txm_dispatch;  /* Virtualized MDSCR_EL1 (S2_0_C0_C2_2) */
    bool xnu_early;     /* XNU CYC_OVRD_EL1 (S3_5_C15_C5_0) + AMXIDR_EL1 (S3_6_C15_C2_7) */
    bool xnu_amx;       /* AMX_STATE_T_EL1 / AMX_CTL_EL1 / AMX_CFG_EL1 */
    bool xnu_vm;        /* SIQ_CFG_EL1 / ACC_CFG_EL1 / Apple Core PMU PMC0..9 & S3_1_C15_* */
    bool xnu_serial;    /* CNTPCT_EL0 / CNTP_TVAL/CTL/CVAL_EL0 */
    bool xnu_bootstrap; /* CTRR_LOCK/A_LWR/A_UPR/CTL_EL1 + normal-EL1 SPRR_PERM_EL1 (zalloc_ro_mut) */
    bool xnu_iokit;     /* Fast IPI, UPMSR_EL1, ctx-switch aux, thread JOP hash, AMX_STATUS_EL1, PAN */
} vphone_t8110_ap_sysregs_profile_t;

typedef struct vphone_t8110_ap_cpu_sysregs {
    bool     os_locked;
    uint64_t sprr_config;
    uint64_t sprr_perm_el0;
    uint64_t sprr_perm_el1;
    uint64_t sprr_umask0;
    uint64_t sprr_umask1;
    uint64_t apctl;
    uint64_t pac_key_control;
    uint64_t kern_keys[2];
    uint64_t vm_keys[4];
    uint64_t pac_extra_keys[2];
    uint32_t pac_keys_written;
    uint64_t ehid0;
    uint64_t ehid4;
    uint64_t ehid10;
    uint64_t hid_aux;
    uint64_t hid_p_regs[16];
    uint64_t counter_alias_reads;
    uint64_t tpidr_el2;
    uint64_t hcr_el2;
    uint64_t emulated_el2_ops;
    bool     guarded;
    uint64_t genter_count;
    uint64_t gexit_count;
    uint64_t gxf_config;
    uint64_t gxf_enter;
    uint64_t gxf_abort;
    uint64_t gxf_vmsa_lock;
    uint64_t gxf_vmsa_lock_alt;
    uint64_t sp_gl0;
    uint64_t vbar_gl1;
    uint64_t spsr_gl1;
    uint64_t aspsr_gl1;
    uint64_t esr_gl1;
    uint64_t elr_gl1;
    uint64_t far_gl1;
    uint64_t tpidr_gl1;
    uint64_t gxf_domain_ctl[3];
    uint64_t ap_vmsa_ctl;
    uint64_t ap_security_ctl0;
    uint64_t ap_security_ctl1;
    uint64_t gxf_extra_ctl;
    uint64_t guest_mdscr;
    uint64_t cyc_ovrd;
    uint64_t amxidr_reads;
    uint64_t amx_state_t;
    uint64_t amx_ctl;
    uint64_t amx_cfg;
    uint64_t siq_cfg;
    uint64_t acc_cfg;
    uint64_t pmc[10];
    uint64_t pmcr0;
    uint64_t pmu_ctl[128];
    uint64_t pmu_writes;
    uint64_t cntp_ctl;
    uint64_t cntp_cval;
    uint64_t cntp_writes;
    uint64_t ctrr_lock;
    uint64_t ctrr_lower;
    uint64_t ctrr_upper;
    uint64_t ctrr_ctl;
    uint64_t ctrr_reads;
    uint64_t ipi_sr;
    uint64_t ipi_cr;
    uint64_t ipi_status_reads;
    uint64_t ctx_switch_aux0;
    uint64_t ctx_switch_aux1;
    uint64_t thread_jop_hash;
    uint64_t reads_handled;
    uint64_t writes_handled;
} vphone_t8110_ap_cpu_sysregs_t;

typedef struct vphone_t8110_ap_sysregs {
    pthread_mutex_t                   lock;
    pthread_mutex_t                   cpu_locks[VPHONE_T8110_AP_SYSREGS_MAX_CPUS];
    vphone_t8110_ap_sysregs_profile_t profile;
    vphone_t8110_ap_cpu_sysregs_t     cpus[VPHONE_T8110_AP_SYSREGS_MAX_CPUS];
    _Atomic bool                      guarded_atomic[VPHONE_T8110_AP_SYSREGS_MAX_CPUS];
    /* IPI_SR bit 0 also drives the pending FIQ level. */
    _Atomic uint64_t                  ipi_sr_atomic[VPHONE_T8110_AP_SYSREGS_MAX_CPUS];
    vphone_t8110_irq_wake_fn          ipi_wake_cb;
    void                             *ipi_wake_ctx;
} vphone_t8110_ap_sysregs_t;

vphone_t8110_ap_sysregs_profile_t vphone_t8110_ap_sysregs_profile_full(void);
vphone_t8110_ap_sysregs_profile_t vphone_t8110_ap_sysregs_profile_xnu_early(void);
bool vphone_t8110_ap_sysregs_is_guarded(const vphone_t8110_ap_sysregs_t *state, uint32_t cpu_id);
bool vphone_t8110_ap_sysregs_ipi_pending(const vphone_t8110_ap_sysregs_t *state, uint32_t cpu_id);
void vphone_t8110_ap_sysregs_set_wake_cb(vphone_t8110_ap_sysregs_t *state,
                                         vphone_t8110_irq_wake_fn wake_cb,
                                         void *wake_ctx);
void vphone_t8110_ap_sysregs_set_ctrr_range(vphone_t8110_ap_sysregs_t *state,
                                            uint64_t ctrr_lower_pa,
                                            uint64_t ctrr_upper_pa);
void vphone_t8110_ap_sysregs_init(vphone_t8110_ap_sysregs_t *state,
                                  const vphone_t8110_ap_sysregs_profile_t *profile);
void vphone_t8110_ap_sysregs_destroy(vphone_t8110_ap_sysregs_t *state);
bool vphone_t8110_ap_sysregs_hook(const vphone_t8110_sysreg_trap_t *trap,
                                  uint64_t *inout_val,
                                  void *user_ctx);
bool vphone_t8110_ap_sysregs_enter_gxf(vphone_t8110_ap_sysregs_t *state,
                                       uint32_t cpu_id,
                                       uint32_t imm,
                                       uint64_t return_pc,
                                       uint64_t saved_cpsr,
                                       uint64_t *out_enter_target);
bool vphone_t8110_ap_sysregs_exit_gxf(vphone_t8110_ap_sysregs_t *state,
                                      uint32_t cpu_id,
                                      uint64_t *out_pc,
                                      uint64_t *out_cpsr);
bool vphone_t8110_ap_sysregs_read_el2(vphone_t8110_ap_sysregs_t *state,
                                      uint32_t cpu_id,
                                      const vphone_t8110_sysreg_trap_t *trap,
                                      uint64_t *out_val);
bool vphone_t8110_ap_sysregs_write_el2(vphone_t8110_ap_sysregs_t *state,
                                       uint32_t cpu_id,
                                       const vphone_t8110_sysreg_trap_t *trap,
                                       uint64_t val);
bool vphone_t8110_ap_sysregs_capture_lower_exception(vphone_t8110_ap_sysregs_t *state,
                                                     uint32_t cpu_id,
                                                     uint64_t esr,
                                                     uint64_t elr,
                                                     uint64_t spsr,
                                                     uint64_t far);
bool vphone_t8110_ap_sysregs_snapshot_cpu(vphone_t8110_ap_sysregs_t *state,
                                          uint32_t cpu_id,
                                          vphone_t8110_ap_cpu_sysregs_t *out_cpu);

/* ==================== D16AP Board Controller ==================== */

typedef enum {
    VPHONE_T8110_MMIO_NONE = 0,
    VPHONE_T8110_MMIO_AIC,
    VPHONE_T8110_MMIO_UART0,
    VPHONE_T8110_MMIO_PMGR,
    VPHONE_T8110_MMIO_SGX_CORE,
    VPHONE_T8110_MMIO_SGX_FENDER,
    VPHONE_T8110_MMIO_GFX_ASC0,
    VPHONE_T8110_MMIO_GFX_ASC1,
    VPHONE_T8110_MMIO_DCP0,
    VPHONE_T8110_MMIO_DCP1,
    VPHONE_T8110_MMIO_DISP0,
    VPHONE_T8110_MMIO_DART_DCP,
    VPHONE_T8110_MMIO_DART_DISP0_0,
    VPHONE_T8110_MMIO_DART_DISP0_1,
    VPHONE_T8110_MMIO_DART_GENERIC,
    VPHONE_T8110_MMIO_SMC0,
    VPHONE_T8110_MMIO_CPU_IMPL,
    VPHONE_T8110_MMIO_CPM_IMPL,
    VPHONE_T8110_MMIO_WDT,
    VPHONE_T8110_MMIO_GPIO,
    VPHONE_T8110_MMIO_MCC,
    VPHONE_T8110_MMIO_AES,
    VPHONE_T8110_MMIO_SPMI,
    VPHONE_T8110_MMIO_AON_TIMER,
    VPHONE_T8110_MMIO_DOCK_MTP,
    VPHONE_T8110_MMIO_CPU_DBG,
    VPHONE_T8110_MMIO_DWI,
    VPHONE_T8110_MMIO_MCA,
    VPHONE_T8110_MMIO_SPI,
    VPHONE_T8110_MMIO_I2C,
    VPHONE_T8110_MMIO_SEP,
    VPHONE_T8110_MMIO_APCIE,
    VPHONE_T8110_MMIO_ATC_PHY,
    VPHONE_T8110_MMIO_USB_DRD,
    VPHONE_T8110_MMIO_MEDIA,
    VPHONE_T8110_MMIO_ANS_ASC0,
    VPHONE_T8110_MMIO_ANS_ASC1,
    VPHONE_T8110_MMIO_SART_ANS,
    VPHONE_T8110_MMIO_ANS_NVME,
} vphone_t8110_mmio_target_t;

typedef enum {
    VPHONE_T8110_DART_BANK_DCP     = 0,
    VPHONE_T8110_DART_BANK_DISP0_0 = 1,
    VPHONE_T8110_DART_BANK_DISP0_1 = 2,
    VPHONE_T8110_DART_BANK_COUNT   = 3,
} vphone_t8110_dart_bank_t;

typedef void (*vphone_t8110_cpu_start_fn)(uint32_t cpu_id, void *ctx);

/* Synthetic EL1 timing control. The zero-initialized board retains its
 * prebooted ASC and synchronous queues. Steps have no wall-clock units. */
typedef struct vphone_t8110_ans_timing {
    bool     enabled;
    uint32_t boot_steps;
    uint32_t enable_steps;
    uint32_t first_read_steps;
} vphone_t8110_ans_timing_t;

typedef struct vphone_t8110_board_config {
    uint64_t                 dram_base;          /* 0 = VPHONE_T8110_DRAM_BASE (0x800000000) */
    uint64_t                 dram_size;          /* 0 = 64 MiB default */
    mach_port_t              existing_ram_entry; /* MACH_PORT_NULL = create new 1x ledger-tagged entry */
    void                    *existing_ram_ptr;   /* Required when existing_ram_entry != MACH_PORT_NULL */
    uint32_t                 display_width;      /* 0 = 1125 */
    uint32_t                 display_height;     /* 0 = 2436 */
    bool                     headless_cpu_sink;  /* true = CPU-only VPhoneDisplaySink when creating sink */
    bool                     spawn_workers;      /* true = spawn --gfx-worker and --dcp-worker during create */
    bool                     spawn_dcp_live_worker; /* true = spawn isolated live iphone14d1ydcp.im4p --dcp-worker */
    bool                     spawn_gfx_live_worker; /* true = spawn isolated live armfw_g14p.im4p --gfx-worker */
    const char              *worker_exe;         /* NULL = current executable */
    const char              *fw_dir;             /* Optional firmware directory passed to workers */
    const char              *gfx_member;         /* NULL = "a000" */
    vphone_display_sink_t   *display_sink;       /* Optional externally owned sink (+1 retained); NULL = board creates */
    vphone_t8110_irq_wake_fn irq_wake_cb;
    void                    *irq_wake_ctx;
    vphone_t8110_uart_tx_fn  uart_tx_cb;
    void                    *uart_tx_ctx;
    vphone_t8110_cpu_start_fn cpu_start_cb;
    void                    *cpu_start_ctx;
    bool                     enable_ap_sysregs; /* Auto-register empirical 24A437 D16AP AP sysreg hook */
    const char              *ans_disk_path;     /* Optional host raw image path for ANS2 NVMe namespace 1 */
    bool                     ans_disk_readonly;
    vphone_t8110_ans_timing_t ans_timing;
    uint8_t                  ans_mdts; /* 0 = board default (7). Smaller exponents limit both Identify and I/O. */
} vphone_t8110_board_config_t;

typedef struct vphone_t8110_board_stats {
    uint64_t mmio_reads;
    uint64_t mmio_writes;
    uint64_t unhandled_mmio;
    uint64_t last_unhandled_ipa;
    uint64_t aic_events;
    uint64_t uart_tx_bytes;
    uint64_t gfx_epoch;
    uint64_t dcp_epoch;
    uint64_t display_epoch;
    uint64_t cold_resets;
    uint64_t scanouts_presented;
    uint64_t scanouts_rejected;
    uint64_t sysreg_traps_total;
    uint64_t sysreg_traps_handled;
    uint64_t sysreg_traps_unhandled;
    uint64_t ans_nvme_cmds;
    uint64_t ans_nvme_reads;
    uint64_t ans_nvme_writes;
    uint64_t ans_nvme_io_errors;    /* Nonzero status on the I/O queue. */
    uint64_t ans_nvme_queue_errors; /* Invalid SQ/CQ access or submission with a full CQ. */
    uint64_t smc_key_ops;
    uint64_t sep_msgs;
    uint64_t dcp_swaps;
    uint64_t gfx_rtkit_a2i_msgs;
    uint64_t gfx_rtkit_i2a_msgs;
    uint64_t gfx_cdm_kicks;
    uint64_t gfx_cdm_launches;
    uint64_t gfx_usc_threads;
    uint64_t gfx_gpu_bytes_written;
    uint64_t gfx_vdm_kicks;
    uint64_t gfx_vdm_draws;
    uint64_t gfx_vdm_triangles;
    uint64_t gfx_3d_kicks;
    uint64_t gfx_3d_pixels;
    uint64_t gfx_metal_3d_passes;
    uint64_t gfx_gpu_irqs;
    uint64_t gfx_mmu_flushes;
    uint32_t gfx_changed_text_pages;
    bool     ans_rtkit_ready;  /* Last endpoint map page acknowledged. */
    bool     smc_rtkit_ready;
    bool     sep_os_active;
    bool     dcp_rtkit_ready;
    bool     gfx_rtkit_ready;
    bool     gfx_init_data_seen;
    bool     gfx_metal_active;
    bool     paused;
    bool     gfx_pmgr_active;
    bool     dcp_pmgr_active;
    uint64_t ans_file_read_bytes;  /* Complete reads from the file-backed namespace only. */
    uint16_t ans_rtkit_version;
    uint16_t ans_iop_power;
    uint16_t ans_ap_power;
    bool     ans_endpoint1_started;
} vphone_t8110_board_stats_t;

typedef struct vphone_t8110_board vphone_t8110_board_t;

/* Lifecycle */
vphone_t8110_board_t *vphone_t8110_board_create(const vphone_t8110_board_config_t *cfg, char *err_buf, size_t err_cap);
int  vphone_t8110_board_spawn_workers(vphone_t8110_board_t *board,
                                      const char *worker_exe_or_null,
                                      const char *fw_dir_or_null,
                                      const char *gfx_member_or_null,
                                      char *err_buf, size_t err_cap);
int  vphone_t8110_board_spawn_dcp_live_worker(vphone_t8110_board_t *board,
                                              const char *worker_exe_or_null,
                                              const char *fw_dir,
                                              char *err_buf, size_t err_cap);
int  vphone_t8110_board_spawn_gfx_live_worker(vphone_t8110_board_t *board,
                                              const char *worker_exe_or_null,
                                              const char *fw_dir,
                                              char *err_buf, size_t err_cap);
void vphone_t8110_board_poll_dcp(vphone_t8110_board_t *board);
void vphone_t8110_board_poll_gfx(vphone_t8110_board_t *board);
int  vphone_t8110_board_pause(vphone_t8110_board_t *board);
int  vphone_t8110_board_resume(vphone_t8110_board_t *board);
int  vphone_t8110_board_cold_reset(vphone_t8110_board_t *board, uint64_t *out_new_epoch);
void vphone_t8110_board_destroy(vphone_t8110_board_t *board);

/* Accessors */
vphone_t8110_aic2_t   *vphone_t8110_board_aic2(vphone_t8110_board_t *board);
vphone_t8110_uart_t   *vphone_t8110_board_uart(vphone_t8110_board_t *board);
vphone_t8110_ram_t    *vphone_t8110_board_ram(vphone_t8110_board_t *board);
vphone_display_sink_t *vphone_t8110_board_display_sink(vphone_t8110_board_t *board);
vphone_t8110_coproc_t *vphone_t8110_board_gfx_worker(vphone_t8110_board_t *board);
vphone_t8110_coproc_t *vphone_t8110_board_dcp_worker(vphone_t8110_board_t *board);
uint64_t               vphone_t8110_board_display_epoch(const vphone_t8110_board_t *board);
bool                   vphone_t8110_board_irq_pending(const vphone_t8110_board_t *board);
bool                   vphone_t8110_board_irq_target(const vphone_t8110_board_t *board, uint32_t cpu);
void                   vphone_t8110_board_get_stats(vphone_t8110_board_t *board, vphone_t8110_board_stats_t *out_stats);

/* Explicit non-shadowing MMIO classification & dispatch */
vphone_t8110_mmio_target_t vphone_t8110_board_classify_mmio(uint64_t ipa, uint32_t width, uint64_t *out_offset);
bool vphone_t8110_board_mmio_read(vphone_t8110_board_t *board, uint64_t ipa, uint32_t width, uint64_t *out_val);
bool vphone_t8110_board_mmio_write(vphone_t8110_board_t *board, uint64_t ipa, uint32_t width, uint64_t val);

/* UART RX, PMGR control, DART shared-IRQ fault injection & zero-copy scanout */
bool vphone_t8110_board_uart_rx(vphone_t8110_board_t *board, uint8_t byte);
bool vphone_t8110_board_attach_ans_disk_memory(vphone_t8110_board_t *board, const uint8_t *bytes, size_t size, bool readonly);
bool vphone_t8110_board_attach_ans_disk_file(vphone_t8110_board_t *board, const char *path, bool readonly, char *err_buf, size_t err_cap);
bool vphone_t8110_board_attach_default_gpt_disk(vphone_t8110_board_t *board, size_t size_bytes);
bool vphone_t8110_board_ans_sart_check(vphone_t8110_board_t *board, uint64_t pa, uint64_t len);
/* Consume a single pending boot, enable or first linear read step. */
bool vphone_t8110_board_advance_ans(vphone_t8110_board_t *board);
int  vphone_t8110_board_set_pmgr_gate(vphone_t8110_board_t *board, uint16_t gate_id, bool active, bool reset, uint64_t *out_epoch);
bool vphone_t8110_board_dart_raise_fault(vphone_t8110_board_t *board,
                                         vphone_t8110_dart_bank_t bank,
                                         uint32_t stream,
                                         uint64_t fault_addr,
                                         uint32_t cause_bits,
                                         bool is_write);
/* D16AP usb-drd -> mapper-usb31drd (SID 3). These take the board lock.
 * A failed transfer leaves the entire destination unchanged. */
bool vphone_t8110_usb_dma_read(vphone_t8110_board_t *board, uint64_t iova, void *dst, size_t len);
bool vphone_t8110_usb_dma_write(vphone_t8110_board_t *board, uint64_t iova, const void *src, size_t len);
int  vphone_t8110_board_present_scanout(vphone_t8110_board_t *board,
                                        const vphone_t8110_scanout_t *req,
                                        uint64_t request_epoch,
                                        vphone_t8110_scanout_t *out_ack,
                                        uint64_t *out_ack_epoch);

/* Pluggable AP system-register trap hook registration (Track A seam) */
int  vphone_t8110_board_register_sysreg_hook(vphone_t8110_board_t *board,
                                             vphone_t8110_sysreg_hook_fn fn,
                                             void *user_ctx);
bool vphone_t8110_board_unregister_sysreg_hook(vphone_t8110_board_t *board, int handle);
void vphone_t8110_board_clear_sysreg_hooks(vphone_t8110_board_t *board);
bool vphone_t8110_board_dispatch_sysreg(vphone_t8110_board_t *board,
                                        const vphone_t8110_sysreg_trap_t *trap,
                                        uint64_t *inout_val);
int  vphone_t8110_board_enable_ap_sysregs(vphone_t8110_board_t *board,
                                          const vphone_t8110_ap_sysregs_profile_t *profile_or_null);
vphone_t8110_ap_sysregs_t *vphone_t8110_board_ap_sysregs(vphone_t8110_board_t *board);

#ifdef __cplusplus
}
#endif

#endif /* VPHONE_HV_T8110_BOARD_H */
