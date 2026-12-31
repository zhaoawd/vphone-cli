/* Comprehensive C11 ASan+UBSan verification suite for the T8110 (iPhone14,4 / D16AP)
 * board abstraction in libvphone_hv.a:
 *   Test 1: Userspace AIC2 (pending, mask/unmask, ack, reassert, SW set/clear, reset,
 *           wired-OR shared IRQ #469 refcounting across dart-dcp + dart-disp0[0..1],
 *           and Samsung UART #639 + TX/RX FIFO + UINTSP/UINTM).
 *   Test 2: Explicit sgx[0] 64 MiB super-aperture sub-aperture routing (sgx-core,
 *           sgx-fender, gfx-asc[0], gfx-asc[1]) with collision-free PMGR gating and
 *           explicit failure on every unmodeled gap inside sgx[0].
 *   Test 3: Real Hypervisor.framework freestanding ARM64 guest on vphone_hv_session_t
 *           (VPHONE_HV_BOARD_T8110_D16AP, WITHOUT hv_gic_create): real IRQ delivery via
 *           hv_vcpu_set_pending_interrupt, Samsung UART TX/RX echo (#639), live remote
 *           --gfx-worker (#610) & --dcp-worker (#455) RTKit HELLO IRQs via MMIO traps,
 *           live EL1->EL2 AP sysreg hook trap, and clean PSCI SYSTEM_OFF exit.
 *   Test 4: Full 3-process zero-copy scanout via vphone_t8110_board_t (--gfx-worker RW
 *           Mach DRAM -> --dcp-worker RO sub-entry -> vphone_t8110_board_present_scanout
 *           -> VPhoneDisplaySink Metal/IOSurface + CGImage pixel verification +
 *           synchronized cold_reset epoch fencing rejecting stale epoch=1 on both
 *           --dcp-worker and VPhoneDisplaySink + zero leaked child processes).
 *   Test 5: Pluggable AP system-register hook seam (registration, chaining, fallback,
 *           unregister, capacity limit, clear, telemetry counters).
 *   Test 6: Empirical D16AP AP sysregs (Blizzard MIDR/SPRR/PAC/HID/GXF/CYC_OVRD/AMXIDR)
 *           and cpu-impl-reg / cpm-impl-reg MMIO on a live HV guest.
 *   Test 7: H26 D16AP platform peripherals & 6-core SMP primitives (AIC2 T8110 HW banks
 *           & 0x8000 IACK, Fast-IPI cross-cluster wakeup, Avalanche P-core HID & extra
 *           PAC sysregs, WDT/AON/GPIO I2C open-drain pull-ups, MCC ways status, AES,
 *           SPMI gen=2, generic DART/DAPF, PMGR ps-regs/DVFS fANE0..2/misc-cores start
 *           callback, CoreSight CPU debug, DWI/MCA/DockChannel/SPI3/SEP, interrupt-
 *           driven I2C REV>=3 TX_FIFO_HOLD commit, apcie ECAM/PHY, atc-phy, usb-drd).
 *   Test 8: H27 SPMI, SART, ANS2 RTKit, linear NVMe, AES and media windows.
 *   Test 9: ANS2 Set/Get Features across an admin completion queue wrap.
 *   Test 10: Cancel pending IOP power at each ANS2 map boundary.
 *   Test 11: Cold reset before retiring the first two-block read.
 *   Test 12: Emulated NVRAM and write protection across board resets.
 *   Test 13: Repeat an early IOP power request during endpoint mapping.
 *   Test 14: ANS2 power, RTKit version and endpoint lifetime across restarts.
 *   Test 15: ANS2 boot, enable and first read steps.
 *   Test 16: Restart during each ANS2 transition.
 *   Test 17: H29 peripherals and independent SMC and ANS2 power replies.
 *   Test 18: Short first ANS2 reads, error completions and same-tag retries. */
#define _DARWIN_C_SOURCE
#include "../vphone_hv_embed.h"
#include "../vphone_hv_frame.h"
#include "../vphone_hv_t8110_board.h"
#include "../vphone_hv_t8110_gfx_fifo.h"
#include "../vphone_hv_t8110_gfx_metal.h"
#include "../vphone_hv_t8110_usb.h"
#include "../vphone_hv_usb_internal.h"

#include <CoreGraphics/CoreGraphics.h>
#include <IOSurface/IOSurface.h>
#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <errno.h>
#include <libkern/OSCacheControl.h>
#include <libproc.h>
#include <pthread.h>
#include <sched.h>
#include <stdatomic.h>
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

static uint64_t proc_footprint(pid_t pid) {
    struct rusage_info_v4 r;
    CHECK(proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)&r) == 0, "proc_pid_rusage(%d)", pid);
    return r.ri_phys_footprint;
}

/* ==================== Minimal ARM64 Emitter for Test 3 Guest ==================== */

static uint32_t arm64_movz(uint32_t rd, uint16_t imm16, uint32_t hw) {
    return 0xd2800000U | ((hw & 3U) << 21) | ((uint32_t)imm16 << 5) | (rd & 31U);
}

static uint32_t arm64_movk(uint32_t rd, uint16_t imm16, uint32_t hw) {
    return 0xf2800000U | ((hw & 3U) << 21) | ((uint32_t)imm16 << 5) | (rd & 31U);
}

static void emit_mov64(uint32_t *buf, uint32_t *n, uint32_t rd, uint64_t val) {
    buf[(*n)++] = arm64_movz(rd, (uint16_t)(val & 0xffffULL), 0U);
    for (uint32_t hw = 1U; hw < 4U; hw++) {
        uint16_t chunk = (uint16_t)((val >> (hw * 16U)) & 0xffffULL);
        if (chunk != 0U) {
            buf[(*n)++] = arm64_movk(rd, chunk, hw);
        }
    }
}

static uint32_t arm64_add_imm(uint32_t rd, uint32_t rn, uint32_t imm12, bool shift12) {
    return 0x91000000U | ((shift12 ? 1U : 0U) << 22) | ((imm12 & 0xfffU) << 10) | ((rn & 31U) << 5) | (rd & 31U);
}

static uint32_t arm64_str_w(uint32_t rt, uint32_t rn, uint32_t uoff) {
    CHECK((uoff & 3U) == 0U && (uoff >> 2) <= 0xfffU, "bad str w offset 0x%x", uoff);
    return 0xb9000000U | (((uoff >> 2) & 0xfffU) << 10) | ((rn & 31U) << 5) | (rt & 31U);
}

static uint32_t arm64_ldr_w(uint32_t rt, uint32_t rn, uint32_t uoff) {
    CHECK((uoff & 3U) == 0U && (uoff >> 2) <= 0xfffU, "bad ldr w offset 0x%x", uoff);
    return 0xb9400000U | (((uoff >> 2) & 0xfffU) << 10) | ((rn & 31U) << 5) | (rt & 31U);
}

static uint32_t arm64_str_x(uint32_t rt, uint32_t rn, uint32_t uoff) {
    CHECK((uoff & 7U) == 0U && (uoff >> 3) <= 0xfffU, "bad str x offset 0x%x", uoff);
    return 0xf9000000U | (((uoff >> 3) & 0xfffU) << 10) | ((rn & 31U) << 5) | (rt & 31U);
}

static uint32_t arm64_ldr_x(uint32_t rt, uint32_t rn, uint32_t uoff) {
    CHECK((uoff & 7U) == 0U && (uoff >> 3) <= 0xfffU, "bad ldr x offset 0x%x", uoff);
    return 0xf9400000U | (((uoff >> 3) & 0xfffU) << 10) | ((rn & 31U) << 5) | (rt & 31U);
}

static uint32_t arm64_str_w_idx_lsl2(uint32_t rt, uint32_t rn, uint32_t rm) {
    return 0xb8207800U | ((rm & 31U) << 16) | ((rn & 31U) << 5) | (rt & 31U);
}

static uint32_t arm64_uxth_w(uint32_t rd, uint32_t rn) {
    return 0x53003c00U | ((rn & 31U) << 5) | (rd & 31U);
}

static uint32_t arm64_cmp_w_imm(uint32_t rn, uint32_t imm12) {
    return 0x7100001fU | ((imm12 & 0xfffU) << 10) | ((rn & 31U) << 5);
}

static uint32_t arm64_cmp_x_imm(uint32_t rn, uint32_t imm12) {
    return 0xf100001fU | ((imm12 & 0xfffU) << 10) | ((rn & 31U) << 5);
}

static uint32_t arm64_b(int32_t rel_insns) {
    return 0x14000000U | ((uint32_t)rel_insns & 0x03ffffffU);
}

static uint32_t arm64_b_cond(uint32_t cond, int32_t rel_insns) {
    return 0x54000000U | (((uint32_t)rel_insns & 0x7ffffU) << 5) | (cond & 0xfU);
}

static uint32_t arm64_msr_sysreg(uint32_t op0, uint32_t op1, uint32_t crn, uint32_t crm, uint32_t op2, uint32_t rt) {
    return 0xd5000000U | ((op0 & 3U) << 19) | ((op1 & 7U) << 16) |
           ((crn & 15U) << 12) | ((crm & 15U) << 8) | ((op2 & 7U) << 5) | (rt & 31U);
}

static uint32_t arm64_mrs_sysreg(uint32_t rt, uint32_t op0, uint32_t op1, uint32_t crn, uint32_t crm, uint32_t op2) {
    return 0xd5200000U | ((op0 & 3U) << 19) | ((op1 & 7U) << 16) |
           ((crn & 15U) << 12) | ((crm & 15U) << 8) | ((op2 & 7U) << 5) | (rt & 31U);
}

enum {
    ARM64_COND_EQ = 0x0U,
    ARM64_COND_NE = 0x1U,
    ARM64_COND_GE = 0xaU,
};

/* ==================== Test 1: Userspace AIC2 + Wired-OR #469 + Samsung UART ==================== */

typedef struct {
    atomic_uint wake_count;
} test1_wake_ctx_t;

static void test1_wake_cb(void *ctx) {
    test1_wake_ctx_t *w = (test1_wake_ctx_t *)ctx;
    atomic_fetch_add_explicit(&w->wake_count, 1U, memory_order_relaxed);
}

typedef struct {
    uint8_t bytes[64];
    size_t  len;
} test1_tx_ctx_t;

static void test1_uart_tx_cb(uint8_t byte, void *ctx) {
    test1_tx_ctx_t *t = (test1_tx_ctx_t *)ctx;
    if (t->len < sizeof(t->bytes)) t->bytes[t->len++] = byte;
}

static void test1_aic2_and_uart(void) {
    test1_wake_ctx_t wake = {0};
    vphone_t8110_aic2_t aic;
    vphone_t8110_aic2_init(&aic, test1_wake_cb, &wake);

    /* INFO0..INFO3 match Apple AIC2 896-line / 1024-slot layout. */
    uint32_t v = 0U;
    CHECK(vphone_t8110_aic2_read(&aic, 0x0ULL, &v) && v == 2U, "AIC2 INFO0=%u", v);
    CHECK(vphone_t8110_aic2_read(&aic, 0x4ULL, &v) && v == 896U, "AIC2 INFO1=%u", v);
    CHECK(vphone_t8110_aic2_read(&aic, 0x8ULL, &v) && v == 0U, "AIC2 INFO2=%u", v);
    CHECK(vphone_t8110_aic2_read(&aic, 0xcULL, &v) && v == (1024U | (1U << 24)), "AIC2 INFO3=0x%x", v);
    CHECK(!vphone_t8110_aic2_is_pending(&aic), "AIC2 must start idle");

    /* Raising line while AIC2 disabled/masked must not report pending or fire wakeup. */
    CHECK(vphone_t8110_aic2_set_line(&aic, 610U, true), "set line 610");
    CHECK(!vphone_t8110_aic2_is_pending(&aic), "disabled/masked line must not be pending");
    CHECK(atomic_load(&wake.wake_count) == 0U, "disabled AIC2 must not wake");

    /* Enable AIC2 (+0x14 = 1) and unmask #610 -> becomes pending and fires wakeup! */
    CHECK(vphone_t8110_aic2_write(&aic, 0x14ULL, 1U), "enable AIC2");
    CHECK(vphone_t8110_aic2_write(&aic, VPHONE_T8110_AIC2_REG_MASK_CLR + (610U / 32U) * 4ULL, 1U << (610U % 32U)),
          "unmask 610");
    CHECK(vphone_t8110_aic2_is_pending(&aic), "unmasked asserted #610 must be pending");
    CHECK(atomic_load(&wake.wake_count) == 1U, "expected 1 wakeup, got %u", atomic_load(&wake.wake_count));

    /* Event register (+0x4000) claims #610 and auto-masks it; second read returns 0. */
    CHECK(vphone_t8110_aic2_read(&aic, VPHONE_T8110_AIC2_REG_EVENT, &v) && v == (0x10000U | 610U),
          "expected event 0x%x, got 0x%x", 0x10000U | 610U, v);
    CHECK(!vphone_t8110_aic2_is_pending(&aic), "auto-masked line must not remain pending");
    CHECK(vphone_t8110_aic2_read(&aic, VPHONE_T8110_AIC2_REG_EVENT, &v) && v == 0U, "second event read must be 0");

    /* Unmasking while hardware line is still high must reassert pending immediately. */
    CHECK(vphone_t8110_aic2_write(&aic, VPHONE_T8110_AIC2_REG_MASK_CLR + (610U / 32U) * 4ULL, 1U << (610U % 32U)),
          "re-unmask 610");
    CHECK(vphone_t8110_aic2_is_pending(&aic), "level-triggered line must reassert on unmask");
    CHECK(vphone_t8110_aic2_set_line(&aic, 610U, false), "deassert 610");
    CHECK(!vphone_t8110_aic2_is_pending(&aic), "deasserted line must clear pending");

    /* Software-triggered interrupt set & clear. */
    const uint32_t sw_irq = 42U;
    CHECK(vphone_t8110_aic2_write(&aic, VPHONE_T8110_AIC2_REG_MASK_CLR + (sw_irq / 32U) * 4ULL, 1U << (sw_irq % 32U)),
          "unmask sw_irq");
    CHECK(vphone_t8110_aic2_write(&aic, VPHONE_T8110_AIC2_REG_SW_SET + (sw_irq / 32U) * 4ULL, 1U << (sw_irq % 32U)),
          "sw set");
    CHECK(vphone_t8110_aic2_is_pending(&aic), "sw irq pending");
    CHECK(vphone_t8110_aic2_read(&aic, VPHONE_T8110_AIC2_REG_EVENT, &v) && v == (0x10000U | sw_irq),
          "claim sw irq");
    CHECK(vphone_t8110_aic2_write(&aic, VPHONE_T8110_AIC2_REG_SW_CLR + (sw_irq / 32U) * 4ULL, 1U << (sw_irq % 32U)),
          "sw clr");

    /* Wired-OR shared IRQ #469 reference counting across 3 independent sources. */
    const uint32_t shared_irq = VPHONE_T8110_IRQ_DART_DISPLAY; /* #469 */
    const uint64_t shared_slot_off = (shared_irq / 32U) * 4ULL;
    const uint32_t shared_bit = 1U << (shared_irq % 32U);
    CHECK(vphone_t8110_aic2_write(&aic, VPHONE_T8110_AIC2_REG_MASK_CLR + shared_slot_off, shared_bit), "unmask #469");

    CHECK(vphone_t8110_aic2_set_line_source(&aic, shared_irq, 0U, true), "raise src 0");
    CHECK(vphone_t8110_aic2_line_refcount(&aic, shared_irq) == 1U && vphone_t8110_aic2_is_pending(&aic), "src 0 pending");
    CHECK(vphone_t8110_aic2_set_line_source(&aic, shared_irq, 1U, true), "raise src 1");
    CHECK(vphone_t8110_aic2_set_line_source(&aic, shared_irq, 2U, true), "raise src 2");
    CHECK(vphone_t8110_aic2_line_refcount(&aic, shared_irq) == 3U, "expected refcount 3");

    /* Dropping src 0 and src 1 MUST keep wired-OR line #469 asserted while src 2 is high! */
    CHECK(vphone_t8110_aic2_set_line_source(&aic, shared_irq, 0U, false), "drop src 0");
    CHECK(vphone_t8110_aic2_line_refcount(&aic, shared_irq) == 2U && vphone_t8110_aic2_is_pending(&aic), "refcount 2 stays high");
    CHECK(vphone_t8110_aic2_set_line_source(&aic, shared_irq, 1U, false), "drop src 1");
    CHECK(vphone_t8110_aic2_line_refcount(&aic, shared_irq) == 1U && vphone_t8110_aic2_is_pending(&aic), "refcount 1 stays high");

    /* AIC2 reset (+0x10 = 1) clears control/masks/SW while preserving hardware input lines! */
    CHECK(vphone_t8110_aic2_write(&aic, 0x10ULL, 1U), "AIC2 reset");
    CHECK(!vphone_t8110_aic2_is_pending(&aic), "reset disables AIC2");
    CHECK(vphone_t8110_aic2_read(&aic, VPHONE_T8110_AIC2_REG_HW_STATE + shared_slot_off, &v) && (v & shared_bit) != 0U,
          "reset must preserve HW_STATE for #469");
    CHECK(vphone_t8110_aic2_set_line_source(&aic, shared_irq, 2U, false), "drop src 2");
    CHECK(vphone_t8110_aic2_line_refcount(&aic, shared_irq) == 0U, "refcount 0");
    CHECK(vphone_t8110_aic2_read(&aic, VPHONE_T8110_AIC2_REG_HW_STATE + shared_slot_off, &v) && (v & shared_bit) == 0U,
          "HW_STATE cleared when last source drops");

    vphone_t8110_aic2_destroy(&aic);

    /* Board-integrated DART wired-OR #469 + Samsung UART #639 verification. */
    test1_tx_ctx_t tx = {0};
    char err[256] = "";
    vphone_t8110_board_config_t bcfg = {
        .dram_size = 16ULL << 20,
        .display_width = 64U,
        .display_height = 32U,
        .headless_cpu_sink = true,
        .spawn_workers = false,
        .uart_tx_cb = test1_uart_tx_cb,
        .uart_tx_ctx = &tx,
    };
    vphone_t8110_board_t *b = vphone_t8110_board_create(&bcfg, err, sizeof(err));
    CHECK(b != NULL, "board_create: %s", err);

    /* Enable AIC2 and unmask #469 and #639 via board MMIO. */
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_AIC_BASE + 0x14ULL, 4U, 1U), "enable board AIC2");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_AIC_BASE + VPHONE_T8110_AIC2_REG_MASK_CLR + shared_slot_off, 4U, shared_bit),
          "unmask #469");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_AIC_BASE + VPHONE_T8110_AIC2_REG_MASK_CLR + (639U / 32U) * 4ULL, 4U, 1U << (639U % 32U)),
          "unmask #639");

    /* Raise faults on dart-dcp AND dart-disp0[0] -> shared wired-OR #469 refcount == 2! */
    CHECK(vphone_t8110_board_dart_raise_fault(b, VPHONE_T8110_DART_BANK_DCP, 2U, 0x900010000ULL, 1U, false),
          "dart-dcp fault");
    CHECK(vphone_t8110_board_dart_raise_fault(b, VPHONE_T8110_DART_BANK_DISP0_0, 0U, 0x900020000ULL, 2U, true),
          "dart-disp0[0] fault");
    CHECK(vphone_t8110_aic2_line_refcount(vphone_t8110_board_aic2(b), shared_irq) == 2U,
          "expected DART shared #469 refcount == 2");
    CHECK(vphone_t8110_board_irq_pending(b), "DART fault must assert board IRQ");

    /* Clearing dart-dcp (+0x100 = 0x80000000) keeps #469 asserted because dart-disp0[0] is still faulting! */
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_DART_DCP_BASE + 0x100ULL, 4U, 0x80000000ULL),
          "clear dart-dcp fault");
    CHECK(vphone_t8110_aic2_line_refcount(vphone_t8110_board_aic2(b), shared_irq) == 1U,
          "expected refcount 1 after clearing dart-dcp");
    CHECK(vphone_t8110_board_irq_pending(b), "#469 must remain pending until dart-disp0[0] clears");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_DART_DISP0_0_BASE + 0x100ULL, 4U, 0x80000000ULL),
          "clear dart-disp0[0] fault");
    CHECK(vphone_t8110_aic2_line_refcount(vphone_t8110_board_aic2(b), shared_irq) == 0U && !vphone_t8110_board_irq_pending(b),
          "#469 must deassert after both DART banks clear");

    /* Samsung UART: TX callback, RX FIFO + UFSTAT/UTRSTAT/UINTSP/UINTM -> AIC2 #639. */
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_UART0_BASE + 0x20ULL, 4U, 'O'), "uart tx O");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_UART0_BASE + 0x20ULL, 1U, 'K'), "uart tx K (1B)");
    CHECK(tx.len == 2U && tx.bytes[0] == 'O' && tx.bytes[1] == 'K', "uart tx callback mismatch");
    uint8_t captured[8] = {0};
    CHECK(vphone_t8110_uart_copy_tx(vphone_t8110_board_uart(b), captured, sizeof(captured)) == 2U &&
          memcmp(captured, "OK", 2U) == 0, "uart tx capture mismatch");

    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_UART0_BASE + 0x34ULL, 4U, 4U), "clear tx uintsp");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_UART0_BASE + 0x38ULL, 4U, 4U), "mask tx uintm");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_UART0_BASE + 0x04ULL, 4U, (1U << 12)), "enable rx irq");
    CHECK(!vphone_t8110_board_irq_pending(b), "no uart rx yet");

    CHECK(vphone_t8110_board_uart_rx(b, 'Z'), "inject uart rx Z");
    CHECK(vphone_t8110_board_irq_pending(b), "uart rx must assert #639");
    uint64_t r64 = 0ULL;
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_UART0_BASE + 0x18ULL, 4U, &r64) && r64 == 1ULL, "UFSTAT count=1");
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_UART0_BASE + 0x30ULL, 4U, &r64) && r64 == 1ULL, "UINTP RXD=1");
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_AIC_BASE + VPHONE_T8110_AIC2_REG_EVENT, 4U, &r64) &&
          r64 == (0x10000ULL | 639ULL), "AIC2 event must claim #639");
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_UART0_BASE + 0x24ULL, 1U, &r64) && r64 == 'Z', "URXH='Z'");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_UART0_BASE + 0x34ULL, 4U, 1U), "clear rx uintsp");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_AIC_BASE + VPHONE_T8110_AIC2_REG_MASK_CLR + (639U / 32U) * 4ULL, 4U, 1U << (639U % 32U)),
          "re-unmask #639");
    CHECK(!vphone_t8110_board_irq_pending(b), "cleared uart must not reassert #639");

    vphone_t8110_board_destroy(b);
    printf("[PASS] Test 1: Userspace AIC2 (wired-OR #469 refcounting, reset, SW IRQ) + Samsung UART (#639)\n");
}

/* ==================== Test 2: Explicit sgx[0] Sub-Aperture Routing & PMGR ==================== */

static void test2_sgx_subapertures_and_pmgr(void) {
    uint64_t off = 0ULL;
    /* All 4 disjoint sub-apertures inside the 64 MiB sgx[0] super-aperture route cleanly. */
    CHECK(vphone_t8110_board_classify_mmio(VPHONE_T8110_SGX_CORE_BASE + 0x1900ULL, 8U, &off) == VPHONE_T8110_MMIO_SGX_CORE &&
          off == 0x1900ULL, "classify sgx-core");
    CHECK(vphone_t8110_board_classify_mmio(VPHONE_T8110_SGX_FENDER_BASE + 0x61070ULL, 4U, &off) == VPHONE_T8110_MMIO_SGX_FENDER &&
          off == 0x61070ULL, "classify sgx-fender");
    CHECK(vphone_t8110_board_classify_mmio(VPHONE_T8110_GFX_ASC1_BASE, 8U, &off) == VPHONE_T8110_MMIO_GFX_ASC1 &&
          off == 0ULL, "classify gfx-asc[1]");
    CHECK(vphone_t8110_board_classify_mmio(VPHONE_T8110_GFX_ASC0_BASE + 0x44ULL, 4U, &off) == VPHONE_T8110_MMIO_GFX_ASC0 &&
          off == 0x44ULL, "classify gfx-asc[0]");

    /* Unmodeled gaps inside [0x204000000, 0x208000000) MUST NOT be shadowed or silently absorbed! */
    static const uint64_t k_sgx_gaps[] = {
        0x204020000ULL, /* immediately past sgx-core */
        0x204cff000ULL, /* immediately before sgx-fender */
        0x204d62000ULL, /* immediately past sgx-fender */
        0x204f00000ULL, /* mid-aperture unmodeled space before pmgr reg[50] */
        0x206000000ULL, /* unmodeled space between pmgr reg[50] and gfx-asc[1] */
        0x206050008ULL, /* immediately past gfx-asc[1] (8-byte aperture) */
        0x2063ffffcULL, /* immediately before gfx-asc[0] */
        0x20646c000ULL, /* immediately past gfx-asc[0] */
        0x207fffffcULL, /* end of 64 MiB sgx[0] super-aperture */
    };
    for (size_t i = 0; i < sizeof(k_sgx_gaps) / sizeof(k_sgx_gaps[0]); i++) {
        CHECK(vphone_t8110_board_classify_mmio(k_sgx_gaps[i], 4U, &off) == VPHONE_T8110_MMIO_NONE,
              "gap 0x%llx inside sgx[0] must classify as NONE", (unsigned long long)k_sgx_gaps[i]);
    }

    char err[256] = "";
    vphone_t8110_board_config_t bcfg = {
        .dram_size = 16ULL << 20,
        .display_width = 64U,
        .display_height = 32U,
        .headless_cpu_sink = true,
        .spawn_workers = false,
    };
    vphone_t8110_board_t *b = vphone_t8110_board_create(&bcfg, err, sizeof(err));
    CHECK(b != NULL, "board_create: %s", err);

    /* Before GFX PMGR gate is powered on, all 4 sub-apertures must fail explicitly. */
    uint64_t val = 0ULL;
    CHECK(!vphone_t8110_board_mmio_write(b, VPHONE_T8110_SGX_CORE_BASE + 0x01900ULL, 8U, 0x1122ULL), "sgx-core off");
    CHECK(!vphone_t8110_board_mmio_write(b, VPHONE_T8110_SGX_FENDER_BASE + 0x61070ULL, 4U, 0x3344ULL), "sgx-fender off");
    CHECK(!vphone_t8110_board_mmio_write(b, VPHONE_T8110_GFX_ASC1_BASE, 8U, 0x5566ULL), "gfx-asc[1] off");
    CHECK(!vphone_t8110_board_mmio_write(b, VPHONE_T8110_GFX_ASC0_BASE + 0x44ULL, 4U, 0x10ULL), "gfx-asc[0] off");

    /* PMGR dependency enforcement: DISP0_CPU0 cannot power on before RMX -> DISP0_SYS -> DISP0_FE. */
    CHECK(!vphone_t8110_board_mmio_write(b, VPHONE_T8110_PMGR_DISP0_CPU0_ADDR, 4U, 15U),
          "DISP0_CPU0 must reject power-on without parent chain");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_PMGR_RMX_ADDR, 4U, 15U), "RMX on");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_PMGR_DISP0_SYS_ADDR, 4U, 15U), "DISP0_SYS on");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_PMGR_DISP0_FE_ADDR, 4U, 15U), "DISP0_FE on");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_PMGR_DISP0_CPU0_ADDR, 4U, 15U), "DISP0_CPU0 on");
    CHECK(!vphone_t8110_board_mmio_write(b, VPHONE_T8110_PMGR_RMX_ADDR, 4U, 0U),
          "RMX must reject power-off while DISP0_SYS is active");

    /* Power on GFX PMGR gate (0x23b7003c8 = 15) -> all 4 sgx[0] sub-apertures work cleanly without collision! */
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_PMGR_GFX_ADDR, 4U, 15U), "GFX PMGR on");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_SGX_CORE_BASE + 0x01900ULL, 8U, 0xfeedfacecafebeefULL), "sgx-core wr");
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_SGX_CORE_BASE + 0x01900ULL, 8U, &val) && val == 0xfeedfacecafebeefULL, "sgx-core rd");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_SGX_FENDER_BASE + 0x61070ULL, 4U, 0xa5a55a5aULL), "sgx-fender wr");
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_SGX_FENDER_BASE + 0x61070ULL, 4U, &val) && val == 0xa5a55a5aULL, "sgx-fender rd");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_GFX_ASC1_BASE, 8U, 0x0123456789abcdefULL), "gfx-asc[1] wr");
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_GFX_ASC1_BASE, 8U, &val) && val == 0x0123456789abcdefULL, "gfx-asc[1] rd");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_GFX_ASC0_BASE + 0x44ULL, 4U, 0x10ULL), "gfx-asc[0] wr");
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_GFX_ASC0_BASE + 0x44ULL, 4U, &val) && val == 0x10ULL, "gfx-asc[0] rd");

    /* Unmodeled gaps inside sgx[0] still fail explicitly even with GFX powered on! */
    vphone_t8110_board_stats_t st0 = {0}, st1 = {0};
    vphone_t8110_board_get_stats(b, &st0);
    for (size_t i = 0; i < sizeof(k_sgx_gaps) / sizeof(k_sgx_gaps[0]); i++) {
        CHECK(!vphone_t8110_board_mmio_read(b, k_sgx_gaps[i], 4U, &val), "gap read must fail");
        CHECK(!vphone_t8110_board_mmio_write(b, k_sgx_gaps[i], 4U, 0xdeadULL), "gap write must fail");
    }
    vphone_t8110_board_get_stats(b, &st1);
    const uint64_t expected_delta = (uint64_t)(sizeof(k_sgx_gaps) / sizeof(k_sgx_gaps[0])) * 2ULL;
    CHECK(st1.unhandled_mmio - st0.unhandled_mmio == expected_delta,
          "expected %llu unhandled MMIO faults, got %llu",
          (unsigned long long)expected_delta, (unsigned long long)(st1.unhandled_mmio - st0.unhandled_mmio));
    CHECK(st1.last_unhandled_ipa == k_sgx_gaps[(sizeof(k_sgx_gaps) / sizeof(k_sgx_gaps[0])) - 1U],
          "last_unhandled_ipa mismatch: 0x%llx", (unsigned long long)st1.last_unhandled_ipa);

    vphone_t8110_board_destroy(b);
    printf("[PASS] Test 2: Explicit sgx[0] 64 MiB sub-aperture routing & PMGR hierarchy enforcement\n");
}

/* ==================== Test 3: Live HV Guest Without hv_gic_create ==================== */

typedef struct {
    pthread_mutex_t lock;
    pthread_cond_t  cv;
    bool            exited;
    int             code;
    char            reason[64];
} test3_exit_t;

static void test3_on_exit(int code, const char *reason, void *ctx) {
    test3_exit_t *e = (test3_exit_t *)ctx;
    pthread_mutex_lock(&e->lock);
    e->exited = true;
    e->code = code;
    snprintf(e->reason, sizeof(e->reason), "%s", reason ? reason : "");
    pthread_cond_broadcast(&e->cv);
    pthread_mutex_unlock(&e->lock);
}

typedef struct {
    uint64_t latched_val;
    uint32_t writes;
    uint32_t reads;
} test3_sysreg_ctx_t;

/* Live EL1->EL2 sysreg trap hook on Apple IMPDEF S3_6_c15_c1_5 (op0=3,op1=6,crn=15,crm=1,op2=5). */
static bool test3_sysreg_hook(const vphone_t8110_sysreg_trap_t *trap, uint64_t *inout_val, void *ctx) {
    if (trap->op0 != 3U || trap->op1 != 6U || trap->crn != 15U || trap->crm != 1U || trap->op2 != 5U) {
        return false;
    }
    test3_sysreg_ctx_t *sc = (test3_sysreg_ctx_t *)ctx;
    if (trap->is_read) {
        sc->reads++;
        *inout_val = sc->latched_val ^ 0x55aa000000000000ULL;
    } else {
        sc->writes++;
        sc->latched_val = *inout_val;
    }
    return true;
}

static void build_test3_guest_image(uint8_t *ram, uint64_t dram_base) {
    const uint64_t vbar_off = 0x800ULL;
    const uint64_t scratch_pa = dram_base + 0x2000ULL;

    /* ---- Main entry at dram_base + 0x0 ---- */
    uint32_t *code = (uint32_t *)ram;
    uint32_t n = 0U;

    /* Set VBAR_EL1 = dram_base + 0x800 and ISB. */
    emit_mov64(code, &n, 0U, dram_base + vbar_off);
    code[n++] = arm64_msr_sysreg(3U, 0U, 12U, 0U, 0U, 0U); /* msr vbar_el1, x0 */
    code[n++] = 0xd5033fdfU;                                /* isb */

    /* Pin persistent MMIO bases & scratch pointer in x20..x25:
     *   x20 = scratch_pa (0x800002000)
     *   x21 = AIC2 base  (0x23b0c0000)
     *   x22 = UART0 base (0x235200000)
     *   x23 = GFX ASC0   (0x206400000)
     *   x24 = DCP0       (0x231c00000)
     *   x25 = claimed IRQ count (0) */
    emit_mov64(code, &n, 20U, scratch_pa);
    emit_mov64(code, &n, 21U, VPHONE_T8110_AIC_BASE);
    emit_mov64(code, &n, 22U, VPHONE_T8110_UART0_BASE);
    emit_mov64(code, &n, 23U, VPHONE_T8110_GFX_ASC0_BASE);
    emit_mov64(code, &n, 24U, VPHONE_T8110_DCP0_BASE);
    code[n++] = arm64_movz(25U, 0U, 0U);

    /* 1. Write 'H', 'V' to Samsung UART UTXH (+0x20). */
    code[n++] = arm64_movz(0U, (uint16_t)'H', 0U);
    code[n++] = arm64_str_w(0U, 22U, 0x20U);
    code[n++] = arm64_movz(0U, (uint16_t)'V', 0U);
    code[n++] = arm64_str_w(0U, 22U, 0x20U);

    /* Clear latched TX status, mask TXD in UINTM, enable RX IRQ in UCON -> asserts AIC2 #639
     * for host-injected RX byte 'I'. */
    code[n++] = arm64_movz(0U, 4U, 0U);
    code[n++] = arm64_str_w(0U, 22U, 0x34U); /* UINTSP W1C TXD */
    code[n++] = arm64_str_w(0U, 22U, 0x38U); /* UINTM = mask TXD, unmask RXD */
    code[n++] = arm64_movz(0U, 0x1000U, 0U);
    code[n++] = arm64_str_w(0U, 22U, 0x04U); /* UCON = RX IRQ enable (bit 12) */

    /* 2. Enable AIC2 (+0x14 = 1) and unmask #455 (slot 14 bit 7), #610 (slot 19 bit 2), #639 (slot 19 bit 31). */
    code[n++] = arm64_movz(0U, 1U, 0U);
    code[n++] = arm64_str_w(0U, 21U, 0x14U);
    code[n++] = arm64_movz(0U, (uint16_t)(1U << 7), 0U);
    code[n++] = arm64_str_w(0U, 21U, (uint32_t)(VPHONE_T8110_AIC2_REG_MASK_CLR + 14ULL * 4ULL));
    emit_mov64(code, &n, 0U, (1ULL << 2) | (1ULL << 31));
    code[n++] = arm64_str_w(0U, 21U, (uint32_t)(VPHONE_T8110_AIC2_REG_MASK_CLR + 19ULL * 4ULL));

    /* 3. Power on GFX PMGR (0x23b7003c8 = 15) and DCP PMGR 4-gate chain. */
    code[n++] = arm64_movz(1U, 15U, 0U);
    static const uint64_t k_pmgr_addrs[5] = {
        VPHONE_T8110_PMGR_GFX_ADDR,
        VPHONE_T8110_PMGR_RMX_ADDR,
        VPHONE_T8110_PMGR_DISP0_SYS_ADDR,
        VPHONE_T8110_PMGR_DISP0_FE_ADDR,
        VPHONE_T8110_PMGR_DISP0_CPU0_ADDR,
    };
    for (size_t i = 0; i < 5; i++) {
        emit_mov64(code, &n, 0U, k_pmgr_addrs[i]);
        code[n++] = arm64_str_w(1U, 0U, 0U);
    }

    /* 4. Unmask IOP->AP bit 17 (+0xa80) and set CPU_CONTROL RUN (+0x44 = 0x10) on gfx-asc[0] and dcp[0].
     * Remote workers queue RTKit HELLO and assert AIC2 #610 and #455! */
    emit_mov64(code, &n, 0U, (1ULL << 17));
    code[n++] = arm64_str_w(0U, 23U, 0xa80U);
    code[n++] = arm64_str_w(0U, 24U, 0xa80U);
    code[n++] = arm64_movz(0U, 0x10U, 0U);
    code[n++] = arm64_str_w(0U, 23U, 0x44U);
    code[n++] = arm64_str_w(0U, 24U, 0x44U);

    /* 5. Unmask CPU IRQ (msr daifclr, #2) and wait via WFI until all 3 IRQs (#455, #610, #639) are claimed! */
    code[n++] = 0xd50342ffU; /* msr daifclr, #2 */
    const uint32_t wait_loop = n;
    code[n++] = arm64_cmp_x_imm(25U, 3U);
    code[n++] = arm64_b_cond(ARM64_COND_GE, 3); /* skip wfi + b wait_loop */
    code[n++] = 0xd503207fU;                    /* wfi */
    const int32_t back_rel = (int32_t)wait_loop - (int32_t)n;
    code[n++] = arm64_b(back_rel);

    /* 6. Exercise pluggable Track A AP sysreg trap hook (MSR + MRS S3_6_c15_c1_5). */
    code[n++] = arm64_movz(0U, 0x1234U, 0U);
    code[n++] = arm64_msr_sysreg(3U, 6U, 15U, 1U, 5U, 0U); /* msr S3_6_c15_c1_5, x0 */
    code[n++] = arm64_mrs_sysreg(1U, 3U, 6U, 15U, 1U, 5U); /* mrs x1, S3_6_c15_c1_5 */
    code[n++] = arm64_str_x(1U, 20U, 0x40U);               /* scratch[+0x40] = sysreg result */

    /* 7. Emit trailing '!' on UART and exit cleanly via PSCI SYSTEM_OFF (x0 = 0x84000008; hvc #0). */
    code[n++] = arm64_movz(0U, (uint16_t)'!', 0U);
    code[n++] = arm64_str_w(0U, 22U, 0x20U);
    emit_mov64(code, &n, 0U, 0x84000008ULL);
    code[n++] = 0xd4000002U; /* hvc #0 */
    CHECK(n * 4U < vbar_off, "main guest code overflowed into VBAR");

    /* ---- EL1h Sync vector at VBAR_EL1 + 0x200: record 0xdead and exit immediately ---- */
    uint32_t *sync_vec = (uint32_t *)(ram + vbar_off + 0x200ULL);
    uint32_t sn = 0U;
    sync_vec[sn++] = arm64_movz(0U, 0xdeadU, 0U);
    sync_vec[sn++] = arm64_str_w(0U, 20U, 0x70U);
    emit_mov64(sync_vec, &sn, 0U, 0x84000008ULL);
    sync_vec[sn++] = 0xd4000002U;
    CHECK(sn * 4U <= 0x80U, "sync vector too large");

    /* ---- EL1h IRQ vector at VBAR_EL1 + 0x280 -> branch to full handler at +0x1000 ---- */
    uint32_t *irq_vec = (uint32_t *)(ram + vbar_off + 0x280ULL);
    const uint64_t irq_handler_off = 0x1000ULL;
    irq_vec[0] = arm64_b((int32_t)((irq_handler_off - (vbar_off + 0x280ULL)) / 4ULL));

    /* ---- Full IRQ handler at dram_base + 0x1000 ---- */
    uint32_t *ih = (uint32_t *)(ram + irq_handler_off);
    uint32_t in = 0U;

    /* Claim AIC2 event: w0 = *(uint32_t *)(x21 + 0x4000) & 0xffff */
    ih[in++] = arm64_add_imm(1U, 21U, 4U, true); /* x1 = x21 + 0x4000 */
    ih[in++] = arm64_ldr_w(0U, 1U, 0U);
    ih[in++] = arm64_uxth_w(0U, 0U);

    /* Record claimed IRQ at scratch[x25 * 4] and increment x25. */
    ih[in++] = arm64_str_w_idx_lsl2(0U, 20U, 25U);
    ih[in++] = arm64_add_imm(25U, 25U, 1U, false);

    /* Check w0 == 455 (DCP_0)? */
    ih[in++] = arm64_cmp_w_imm(0U, VPHONE_T8110_IRQ_DCP_0);
    uint32_t br_not_dcp = in++;
    ih[in++] = arm64_add_imm(1U, 24U, 8U, true);  /* x1 = DCP0 + 0x8000 */
    ih[in++] = arm64_ldr_x(2U, 1U, 0x800U);       /* I2A payload (+0x8800) */
    ih[in++] = arm64_ldr_x(3U, 1U, 0x810U);       /* I2A ep (+0x8810) -> clears DCP IRQ bit 0 */
    ih[in++] = arm64_str_x(2U, 20U, 0x20U);
    ih[in++] = arm64_str_x(3U, 20U, 0x28U);
    ih[in++] = arm64_movz(2U, (uint16_t)(1U << 7), 0U);
    ih[in++] = arm64_str_w(2U, 21U, (uint32_t)(VPHONE_T8110_AIC2_REG_MASK_CLR + 14ULL * 4ULL));
    ih[in++] = 0xd69f03e0U; /* eret */
    ih[br_not_dcp] = arm64_b_cond(ARM64_COND_NE, (int32_t)(in - br_not_dcp));

    /* Check w0 == 610 (GFX_ASC_0)? */
    ih[in++] = arm64_cmp_w_imm(0U, VPHONE_T8110_IRQ_GFX_ASC_0);
    uint32_t br_not_gfx = in++;
    ih[in++] = arm64_add_imm(1U, 23U, 8U, true);  /* x1 = GFX_ASC0 + 0x8000 */
    ih[in++] = arm64_ldr_x(2U, 1U, 0x800U);       /* I2A payload (+0x8800) */
    ih[in++] = arm64_ldr_x(3U, 1U, 0x810U);       /* I2A ep (+0x8810) -> clears GFX IRQ bit 0 */
    ih[in++] = arm64_str_x(2U, 20U, 0x30U);
    ih[in++] = arm64_str_x(3U, 20U, 0x38U);
    ih[in++] = arm64_movz(2U, (uint16_t)(1U << 2), 0U);
    ih[in++] = arm64_str_w(2U, 21U, (uint32_t)(VPHONE_T8110_AIC2_REG_MASK_CLR + 19ULL * 4ULL));
    ih[in++] = 0xd69f03e0U; /* eret */
    ih[br_not_gfx] = arm64_b_cond(ARM64_COND_NE, (int32_t)(in - br_not_gfx));

    /* Check w0 == 639 (UART0)? */
    ih[in++] = arm64_cmp_w_imm(0U, VPHONE_T8110_IRQ_UART0);
    uint32_t br_not_uart = in++;
    ih[in++] = arm64_ldr_w(2U, 22U, 0x24U);       /* URXH -> pops 'I' */
    ih[in++] = arm64_str_w(2U, 22U, 0x20U);       /* UTXH -> echoes 'I' */
    ih[in++] = arm64_movz(2U, 5U, 0U);
    ih[in++] = arm64_str_w(2U, 22U, 0x34U);       /* UINTSP W1C RXD|TXD -> clears UART IRQ */
    emit_mov64(ih, &in, 2U, (1ULL << 31));
    ih[in++] = arm64_str_w(2U, 21U, (uint32_t)(VPHONE_T8110_AIC2_REG_MASK_CLR + 19ULL * 4ULL));
    ih[in++] = 0xd69f03e0U; /* eret */
    ih[br_not_uart] = arm64_b_cond(ARM64_COND_NE, (int32_t)(in - br_not_uart));

    ih[in++] = 0xd69f03e0U; /* fallback eret */
    CHECK(in * 4U < 0x1000U, "IRQ handler overflowed scratch page");

    sys_icache_invalidate(ram, 0x2000U);
}

static void test3_live_hv_guest_without_gic(const char *hv_exe) {
    test3_exit_t ex_state = {
        .lock = PTHREAD_MUTEX_INITIALIZER,
        .cv = PTHREAD_COND_INITIALIZER,
        .exited = false,
        .code = -1,
    };

    vphone_hv_config_t cfg = {0};
    cfg.board_kind = VPHONE_HV_BOARD_T8110_D16AP;
    cfg.t8110_spawn_workers = true;
    cfg.t8110_worker_exe = hv_exe;
    cfg.t8110_gfx_member = "a000";
    cfg.t8110_entry_pa = VPHONE_T8110_DRAM_BASE;
    cfg.t8110_boot_arg_pa = VPHONE_T8110_DRAM_BASE + 0x2000ULL;
    cfg.cpu_count = 1U;
    cfg.memory_bytes = 64ULL << 20;
    cfg.screen_width = 64U;
    cfg.screen_height = 32U;
    cfg.net_fd = -1;
    cfg.gdb_port = -1;
    cfg.headless = true;
    cfg.on_exit = test3_on_exit;
    cfg.on_exit_ctx = &ex_state;

    char err[256] = "";
    vphone_hv_session_t *s = vphone_hv_session_create(&cfg, err, sizeof(err));
    CHECK(s != NULL, "vphone_hv_session_create(T8110) failed: %s", err);
    CHECK(vphone_hv_session_get_board_kind(s) == VPHONE_HV_BOARD_T8110_D16AP, "board_kind mismatch");
    vphone_t8110_board_t *board = vphone_hv_session_get_t8110_board(s);
    CHECK(board != NULL, "session_get_t8110_board returned NULL");
    CHECK(vphone_hv_session_get_display_sink(s) != NULL, "session must auto-attach display sink for T8110");

    uint64_t dram_base = 0ULL, ram_size = 0ULL;
    const void *ram_ro = NULL;
    CHECK(vphone_hv_session_get_ram_view(s, &dram_base, &ram_ro, &ram_size) &&
          dram_base == VPHONE_T8110_DRAM_BASE && ram_size == (64ULL << 20),
          "invalid T8110 session ram view");
    uint8_t *ram = vphone_t8110_ram_bytes(vphone_t8110_board_ram(board));
    CHECK(ram != NULL && ram == (const uint8_t *)ram_ro, "board ram pointer must alias session DRAM");

    /* Stage freestanding ARM64 guest image, register live sysreg hook, and inject RX byte 'I'. */
    build_test3_guest_image(ram, dram_base);
    test3_sysreg_ctx_t sr_ctx = {0};
    int sr_handle = vphone_t8110_board_register_sysreg_hook(board, test3_sysreg_hook, &sr_ctx);
    CHECK(sr_handle >= 0, "register live sysreg hook");
    CHECK(vphone_t8110_board_uart_rx(board, 'I'), "inject UART RX 'I'");

    CHECK(vphone_hv_session_start(s) == 0, "vphone_hv_session_start failed");

    /* Wait up to 10 seconds for the freestanding guest to run, handle all 3 IRQs, and power off. */
    struct timespec dl;
    clock_gettime(CLOCK_REALTIME, &dl);
    dl.tv_sec += 10;
    pthread_mutex_lock(&ex_state.lock);
    while (!ex_state.exited) {
        int wr = pthread_cond_timedwait(&ex_state.cv, &ex_state.lock, &dl);
        if (wr == ETIMEDOUT) break;
    }
    bool did_exit = ex_state.exited;
    int exit_code = ex_state.code;
    char exit_reason[64];
    snprintf(exit_reason, sizeof(exit_reason), "%s", ex_state.reason);
    pthread_mutex_unlock(&ex_state.lock);

    CHECK(did_exit, "Test 3 HV guest timed out waiting for PSCI SYSTEM_OFF");
    CHECK(exit_code == 0 && strcmp(exit_reason, "stopped") == 0,
          "unexpected guest exit: code=%d reason=%s", exit_code, exit_reason);

    /* Inspect guest scratch memory & host-side board telemetry before tearing down the session. */
    const uint8_t *scratch = ram + 0x2000ULL;
    uint32_t sync_sentinel = 0U;
    memcpy(&sync_sentinel, scratch + 0x70U, 4U);
    CHECK(sync_sentinel == 0U, "guest hit unexpected EL1h synchronous exception (sentinel=0x%x)", sync_sentinel);

    uint32_t claimed[3] = {0};
    memcpy(claimed, scratch, sizeof(claimed));
    CHECK(claimed[0] == VPHONE_T8110_IRQ_DCP_0 &&
          claimed[1] == VPHONE_T8110_IRQ_GFX_ASC_0 &&
          claimed[2] == VPHONE_T8110_IRQ_UART0,
          "expected claimed IRQs [455, 610, 639], got [%u, %u, %u]",
          claimed[0], claimed[1], claimed[2]);

    uint64_t dcp_msg = 0ULL, dcp_ep = 99ULL, gfx_msg = 0ULL, gfx_ep = 99ULL, sr_val = 0ULL;
    memcpy(&dcp_msg, scratch + 0x20U, 8U);
    memcpy(&dcp_ep,  scratch + 0x28U, 8U);
    memcpy(&gfx_msg, scratch + 0x30U, 8U);
    memcpy(&gfx_ep,  scratch + 0x38U, 8U);
    memcpy(&sr_val,  scratch + 0x40U, 8U);
    const uint64_t k_expected_hello = (1ULL << 52) | 0x000c000cULL;
    CHECK(dcp_msg == k_expected_hello && dcp_ep == 0ULL,
          "DCP RTKit HELLO mismatch: msg=0x%llx ep=%llu", (unsigned long long)dcp_msg, (unsigned long long)dcp_ep);
    CHECK(gfx_msg == k_expected_hello && gfx_ep == 0ULL,
          "GFX RTKit HELLO mismatch: msg=0x%llx ep=%llu", (unsigned long long)gfx_msg, (unsigned long long)gfx_ep);
    CHECK(sr_val == (0x1234ULL ^ 0x55aa000000000000ULL) && sr_ctx.writes == 1U && sr_ctx.reads == 1U,
          "live sysreg hook mismatch: val=0x%llx w=%u r=%u",
          (unsigned long long)sr_val, sr_ctx.writes, sr_ctx.reads);

    uint8_t uart_tx[16] = {0};
    size_t uart_n = vphone_t8110_uart_copy_tx(vphone_t8110_board_uart(board), uart_tx, sizeof(uart_tx));
    CHECK(uart_n == 4U && memcmp(uart_tx, "HVI!", 4U) == 0,
          "expected Samsung UART TX 'HVI!', got len=%zu '%.*s'", uart_n, (int)uart_n, (const char *)uart_tx);
    CHECK(!vphone_t8110_board_irq_pending(board), "AIC2 must be idle after guest handled all 3 IRQs");

    vphone_t8110_board_stats_t stats = {0};
    vphone_t8110_board_get_stats(board, &stats);
    CHECK(stats.aic_events == 3ULL && stats.sysreg_traps_handled == 2ULL && stats.unhandled_mmio == 0ULL,
          "board stats unexpected: aic_events=%llu sr_handled=%llu unhandled_mmio=%llu",
          (unsigned long long)stats.aic_events, (unsigned long long)stats.sysreg_traps_handled,
          (unsigned long long)stats.unhandled_mmio);

    vphone_hv_session_destroy(s);
    CHECK(waitpid(-1, NULL, WNOHANG) < 0 && errno == ECHILD, "leaked worker process after Test 3 session destroy");
    printf("[PASS] Test 3: Live HV ARM64 guest (no hv_gic_create) — IRQs #455/#610/#639 + UART 'HVI!' + RTKit HELLO + sysreg trap\n");
}

/* ==================== Test 4: Full 3-Process Zero-Copy Scanout + Cold Reset Epoch Fencing ==================== */

static void test4_three_process_scanout_and_cold_reset(const char *hv_exe) {
    const uint64_t dram_size = 64ULL << 20;
    const uint32_t w = 64U, h = 32U, stride = 256U;
    const uint64_t fp_before = proc_footprint(getpid());

    char err[256] = "";
    vphone_t8110_board_config_t bcfg = {
        .dram_base = VPHONE_T8110_DRAM_BASE,
        .dram_size = dram_size,
        .display_width = w,
        .display_height = h,
        .headless_cpu_sink = false, /* Exercise real Metal + IOSurface when available */
        .spawn_workers = false,     /* Fault in DRAM pages first so footprint measurement is exact */
    };
    vphone_t8110_board_t *board = vphone_t8110_board_create(&bcfg, err, sizeof(err));
    CHECK(board != NULL, "board_create: %s", err);

    vphone_t8110_ram_t *ram = vphone_t8110_board_ram(board);
    uint8_t *ap_ptr = vphone_t8110_ram_bytes(ram);
    CHECK(ap_ptr != NULL && vphone_t8110_ram_size(ram) == dram_size, "invalid board shared DRAM");
    for (uint64_t off = 0ULL; off < dram_size; off += 0x4000ULL) {
        ap_ptr[off] = 0x22U;
    }

    CHECK(vphone_t8110_board_spawn_workers(board, hv_exe, NULL, "a000", err, sizeof(err)) == 0,
          "spawn_workers: %s", err);
    vphone_t8110_coproc_t *gfx = vphone_t8110_board_gfx_worker(board);
    vphone_t8110_coproc_t *dcp = vphone_t8110_board_dcp_worker(board);
    vphone_display_sink_t *sink = vphone_t8110_board_display_sink(board);
    CHECK(gfx != NULL && dcp != NULL && sink != NULL, "missing workers or display sink");

    vphone_t8110_hello_t g_hello = {0}, d_hello = {0};
    vphone_t8110_coproc_get_hello(gfx, &g_hello);
    vphone_t8110_coproc_get_hello(dcp, &d_hello);

    const pid_t ap_pid = getpid();
    const pid_t gfx_pid = vphone_t8110_coproc_pid(gfx);
    const pid_t dcp_pid = vphone_t8110_coproc_pid(dcp);
    CHECK(gfx_pid > 0 && dcp_pid > 0 && gfx_pid != ap_pid && dcp_pid != ap_pid && gfx_pid != dcp_pid,
          "expected 3 distinct OS PIDs");
    CHECK(g_hello.writable_mapped == 1U && g_hello.ro_upgrade_rejected == 0U && g_hello.hv_vm_isolated == 1U,
          "unexpected gfx hello flags");
    CHECK(d_hello.writable_mapped == 0U && d_hello.ro_upgrade_rejected == 1U && d_hello.hv_vm_isolated == 1U,
          "unexpected dcp hello flags");

    if (g_hello.used_mach_entry && d_hello.used_mach_entry) {
        const uint64_t ap_used = proc_footprint(ap_pid) - fp_before;
        const uint64_t gfx_fp = proc_footprint(gfx_pid);
        const uint64_t dcp_fp = proc_footprint(dcp_pid);
        CHECK(ap_used >= (dram_size * 3 / 4) && ap_used <= (dram_size * 3 / 2),
              "AP footprint delta %llu MiB out of 1x range", (unsigned long long)(ap_used >> 20));
        CHECK(gfx_fp < (32ULL << 20) && dcp_fp < (32ULL << 20),
              "workers double-charged DRAM: gfx=%llu MiB dcp=%llu MiB",
              (unsigned long long)(gfx_fp >> 20), (unsigned long long)(dcp_fp >> 20));
    }

    /* Power on GFX (gate 261) and DCP (gate 372). */
    uint64_t g_ep = 0ULL, d_ep = 0ULL;
    CHECK(vphone_t8110_board_set_pmgr_gate(board, VPHONE_T8110_PMGR_GATE_GFX_ASC, true, false, &g_ep) == 0 && g_ep == 1ULL,
          "PMGR gfx on");
    CHECK(vphone_t8110_board_set_pmgr_gate(board, VPHONE_T8110_PMGR_GATE_DCP, true, false, &d_ep) == 0 && d_ep == 1ULL,
          "PMGR dcp on");

    /* Fill BGRA8 frame in shared DRAM and stamp pixel (0,0) & (1,0) from --gfx-worker RW mapping. */
    const uint64_t frame_off = 0x20000ULL;
    for (uint32_t y = 0; y < h; y++) {
        for (uint32_t x = 0; x < w; x++) {
            uint8_t *px = ap_ptr + frame_off + (uint64_t)y * stride + (uint64_t)x * 4U;
            px[0] = (uint8_t)(0x10U + x); /* B */
            px[1] = (uint8_t)(0x20U + y); /* G */
            px[2] = 0xc4U;                /* R */
            px[3] = 0xffU;                /* A */
        }
    }
    /* Little-endian BGRA pixels: px0 = (B=0x33, G=0x22, R=0x11, A=0xff), px1 = (B=0xcc, G=0x88, R=0x44, A=0xff). */
    struct { uint64_t off; uint64_t pat; } stamp_cmd = {
        .off = frame_off,
        .pat = 0xff4488ccff112233ULL,
    };
    uint64_t stamp_ack = 0ULL;
    uint32_t rlen = 0U;
    CHECK(vphone_t8110_coproc_custom_rpc(gfx, &stamp_cmd, sizeof(stamp_cmd), &stamp_ack, sizeof(stamp_ack), &rlen, NULL) == 0 &&
          rlen == 8U && stamp_ack == stamp_cmd.pat,
          "--gfx-worker zero-copy DRAM write failed");

    /* Present zero-copy scanout (epoch 1) through board -> --dcp-worker RO check -> VPhoneDisplaySink! */
    vphone_t8110_scanout_t sc_req = {
        .shared_ram_offset = frame_off,
        .dcp_layer_iova = 0x900020000ULL,
        .plane_first_iova = 0x900020000ULL,
        .plane_second_iova = 0x900020000ULL,
        .agx_render_iova = 0x100020000ULL,
        .frame_index = 0U,
        .swap_id = 1U,
        .width = w,
        .height = h,
        .stride = stride,
        .pixel_format = VPHONE_DISPLAY_PIXEL_BGRA8_UNORM,
    };
    vphone_t8110_scanout_t sc_ack = {0};
    uint64_t ack_epoch = 0ULL;
    CHECK(vphone_t8110_board_present_scanout(board, &sc_req, 1ULL, &sc_ack, &ack_epoch) == 0 &&
          ack_epoch == 1ULL && sc_ack.swap_id == 1U,
          "present_scanout epoch=1 failed");
    CHECK(vphone_display_sink_frame_count(sink) == 1ULL, "expected frame_count == 1");

    /* Verify CGImage readback matches the exact BGRA pixels stamped by --gfx-worker! */
    CGImageRef cg = vphone_display_sink_copy_cgimage(sink);
    CHECK(cg != NULL && CGImageGetWidth(cg) == w && CGImageGetHeight(cg) == h, "CGImage capture failed");
    CFDataRef cg_data = CGDataProviderCopyData(CGImageGetDataProvider(cg));
    CHECK(cg_data != NULL && CFDataGetLength(cg_data) >= (CFIndex)(stride * h), "CGImage data length");
    const uint8_t *cg_px = CFDataGetBytePtr(cg_data);
    CHECK(cg_px[0] == 0x33U && cg_px[1] == 0x22U && cg_px[2] == 0x11U && cg_px[3] == 0xffU,
          "CGImage px0 mismatch: %02x %02x %02x %02x", cg_px[0], cg_px[1], cg_px[2], cg_px[3]);
    CFRelease(cg_data);
    CGImageRelease(cg);

    /* When Metal GPU is live (outside sandbox), verify IOSurface GPU blit readback too! */
    bool verified_iosurface = false;
    IOSurfaceRef surf = vphone_display_sink_copy_iosurface(sink);
    if (surf != NULL) {
        CHECK(IOSurfaceGetWidth(surf) == w && IOSurfaceGetHeight(surf) == h, "IOSurface dimensions mismatch");
        CHECK(IOSurfaceLock(surf, kIOSurfaceLockReadOnly, NULL) == kIOReturnSuccess, "IOSurfaceLock failed");
        const uint8_t *sp = (const uint8_t *)IOSurfaceGetBaseAddress(surf);
        CHECK(sp != NULL && sp[0] == 0x33U && sp[1] == 0x22U && sp[2] == 0x11U && sp[3] == 0xffU,
              "IOSurface px0 mismatch");
        IOSurfaceUnlock(surf, kIOSurfaceLockReadOnly, NULL);
        CFRelease(surf);
        verified_iosurface = true;
    }

    /* Synchronized cold reset bumps epoch 1 -> 2 across board, --gfx-worker, --dcp-worker & VPhoneDisplaySink! */
    uint64_t new_epoch = 0ULL;
    CHECK(vphone_t8110_board_cold_reset(board, &new_epoch) == 0 && new_epoch == 2ULL,
          "board cold_reset failed (epoch=%llu)", (unsigned long long)new_epoch);
    CHECK(vphone_t8110_board_display_epoch(board) == 2ULL &&
          vphone_t8110_coproc_epoch(gfx) == 2ULL &&
          vphone_t8110_coproc_epoch(dcp) == 2ULL &&
          vphone_display_sink_epoch(sink) == 2ULL,
          "epochs not synchronized at 2 after cold_reset");

    /* Stale epoch=1 MUST be rejected by --dcp-worker inside present_scanout (-ESTALE)... */
    CHECK(vphone_t8110_board_present_scanout(board, &sc_req, 1ULL, &sc_ack, &ack_epoch) == -ESTALE,
          "expected -ESTALE from --dcp-worker on stale epoch=1");
    /* ...AND independently rejected by VPhoneDisplaySink! */
    CHECK(!vphone_display_sink_submit_bgra8(sink, ap_ptr + frame_off, (size_t)stride * h, w, h, stride, 1ULL),
          "VPhoneDisplaySink must reject stale epoch=1");
    CHECK(vphone_display_sink_rejected_frames(sink) == 1ULL, "expected sink rejected_frames == 1");

    /* Post-reset epoch=2 frame presents cleanly! */
    sc_req.frame_index = 1U;
    sc_req.swap_id = 2U;
    CHECK(vphone_t8110_board_present_scanout(board, &sc_req, 2ULL, &sc_ack, &ack_epoch) == 0 &&
          ack_epoch == 2ULL && vphone_display_sink_frame_count(sink) == 2ULL,
          "post-reset epoch=2 present_scanout failed");

    /* Total AF_UNIX wire traffic must remain tiny (< 4 KiB) despite 2x 8 KiB frames scanned out zero-copy! */
    CHECK(vphone_t8110_coproc_wire_bytes(gfx) < 4096ULL && vphone_t8110_coproc_wire_bytes(dcp) < 4096ULL,
          "excessive wire bytes: gfx=%llu dcp=%llu",
          (unsigned long long)vphone_t8110_coproc_wire_bytes(gfx),
          (unsigned long long)vphone_t8110_coproc_wire_bytes(dcp));

    /* Pause / resume lifecycle check. */
    vphone_t8110_board_stats_t st = {0};
    CHECK(vphone_t8110_board_pause(board) == 0, "board_pause");
    vphone_t8110_board_get_stats(board, &st);
    CHECK(st.paused && st.cold_resets == 1ULL && st.scanouts_presented == 2ULL && st.scanouts_rejected == 1ULL,
          "unexpected board stats after pause/reset/scanout");
    CHECK(vphone_t8110_board_resume(board) == 0, "board_resume");
    vphone_t8110_board_get_stats(board, &st);
    CHECK(!st.paused, "board must not remain paused after resume");

    vphone_t8110_board_destroy(board);
    CHECK(waitpid(-1, NULL, WNOHANG) < 0 && errno == ECHILD, "leaked child process after Test 4 board destroy");
    printf("[PASS] Test 4: 3-process zero-copy scanout (mach=%u, dcp_ro_rejected=1, iosurface=%u) + synchronized cold_reset epoch fencing\n",
           g_hello.used_mach_entry, verified_iosurface ? 1U : 0U);
}

/* ==================== Test 5: Pluggable AP Sysreg Hook Seam ==================== */

static bool hook_a(const vphone_t8110_sysreg_trap_t *trap, uint64_t *inout_val, void *ctx) {
    uint64_t *store = (uint64_t *)ctx;
    if (trap->op0 == 3U && trap->op1 == 6U && trap->crn == 15U && trap->crm == 2U && trap->op2 == 0U) {
        if (trap->is_read) *inout_val = *store;
        else *store = *inout_val;
        return true;
    }
    return false;
}

static bool hook_b(const vphone_t8110_sysreg_trap_t *trap, uint64_t *inout_val, void *ctx) {
    uint64_t *tag = (uint64_t *)ctx;
    if (trap->op0 == 3U && trap->op1 == 6U && trap->crn == 15U && trap->crm == 9U && trap->op2 == 3U) {
        *inout_val = *tag;
        return true;
    }
    return false;
}

static void test5_sysreg_hook_seam(void) {
    char err[256] = "";
    vphone_t8110_board_config_t bcfg = {
        .dram_size = 16ULL << 20,
        .display_width = 64U,
        .display_height = 32U,
        .headless_cpu_sink = true,
        .spawn_workers = false,
    };
    vphone_t8110_board_t *b = vphone_t8110_board_create(&bcfg, err, sizeof(err));
    CHECK(b != NULL, "board_create: %s", err);

    uint64_t val_a = 0ULL;
    uint64_t tag_b = 0xcafe00000000babeULL;
    int ha = vphone_t8110_board_register_sysreg_hook(b, hook_a, &val_a);
    int hb = vphone_t8110_board_register_sysreg_hook(b, hook_b, &tag_b);
    CHECK(ha >= 0 && hb >= 0 && ha != hb, "register hooks A and B");

    /* Write & read via hook A. */
    vphone_t8110_sysreg_trap_t ta_w = { .op0 = 3U, .op1 = 6U, .crn = 15U, .crm = 2U, .op2 = 0U, .is_read = false };
    uint64_t io = 0x1122334455667788ULL;
    CHECK(vphone_t8110_board_dispatch_sysreg(b, &ta_w, &io) && val_a == 0x1122334455667788ULL, "hook A write");
    vphone_t8110_sysreg_trap_t ta_r = ta_w;
    ta_r.is_read = true;
    io = 0ULL;
    CHECK(vphone_t8110_board_dispatch_sysreg(b, &ta_r, &io) && io == 0x1122334455667788ULL, "hook A read");

    /* Fallthrough from hook A (returns false) -> hook B handles it! */
    vphone_t8110_sysreg_trap_t tb = { .op0 = 3U, .op1 = 6U, .crn = 15U, .crm = 9U, .op2 = 3U, .is_read = true };
    io = 0ULL;
    CHECK(vphone_t8110_board_dispatch_sysreg(b, &tb, &io) && io == tag_b, "fallthrough to hook B");

    /* Unmatched sysreg returns false and increments sysreg_traps_unhandled. */
    vphone_t8110_sysreg_trap_t tu = { .op0 = 3U, .op1 = 6U, .crn = 15U, .crm = 14U, .op2 = 7U, .is_read = true };
    CHECK(!vphone_t8110_board_dispatch_sysreg(b, &tu, &io), "unmatched sysreg must return false");

    /* Unregister hook A -> ta_r is now unhandled. */
    CHECK(vphone_t8110_board_unregister_sysreg_hook(b, ha), "unregister hook A");
    CHECK(!vphone_t8110_board_unregister_sysreg_hook(b, ha), "double unregister must return false");
    CHECK(!vphone_t8110_board_dispatch_sysreg(b, &ta_r, &io), "unregistered hook A must not handle");

    vphone_t8110_board_stats_t st = {0};
    vphone_t8110_board_get_stats(b, &st);
    CHECK(st.sysreg_traps_total == 5ULL && st.sysreg_traps_handled == 3ULL && st.sysreg_traps_unhandled == 2ULL,
          "sysreg counters mismatch: tot=%llu h=%llu u=%llu",
          (unsigned long long)st.sysreg_traps_total,
          (unsigned long long)st.sysreg_traps_handled,
          (unsigned long long)st.sysreg_traps_unhandled);

    /* Fill remaining slots up to VPHONE_T8110_MAX_SYSREG_HOOKS, verify overflow returns -1, then clear. */
    vphone_t8110_board_clear_sysreg_hooks(b);
    for (uint32_t i = 0U; i < VPHONE_T8110_MAX_SYSREG_HOOKS; i++) {
        CHECK(vphone_t8110_board_register_sysreg_hook(b, hook_b, &tag_b) >= 0, "fill slot %u", i);
    }
    CHECK(vphone_t8110_board_register_sysreg_hook(b, hook_b, &tag_b) == -1, "table overflow must return -1");
    vphone_t8110_board_clear_sysreg_hooks(b);
    CHECK(vphone_t8110_board_register_sysreg_hook(b, hook_a, &val_a) == 0, "register after clear");

    vphone_t8110_board_destroy(b);
    printf("[PASS] Test 5: Pluggable AP sysreg hook registration, chaining, fallback & capacity limits\n");
}

/* ==================== Test 6: Track A Empirical D16AP AP Sysregs & CPU/CPM Impl MMIO ==================== */

static void build_test6_d16ap_ap_guest(uint8_t *ram, uint64_t dram_base) {
    const uint64_t scratch_pa = dram_base + 0x2000ULL;
    uint32_t *code = (uint32_t *)ram;
    uint32_t n = 0U;

    emit_mov64(code, &n, 20U, scratch_pa);
    emit_mov64(code, &n, 21U, VPHONE_T8110_CPU0_IMPL_BASE + 0x5000ULL);
    emit_mov64(code, &n, 22U, VPHONE_T8110_CPM0_IMPL_BASE + 0x9000ULL);
    emit_mov64(code, &n, 23U, VPHONE_T8110_UART0_BASE);

    /* 1. Verify T8110 Blizzard MIDR_EL1 == 0x610f0300. */
    code[n++] = arm64_mrs_sysreg(0U, 3U, 0U, 0U, 0U, 0U); /* mrs x0, MIDR_EL1 */
    code[n++] = arm64_str_x(0U, 20U, 0x00U);

    /* 2. Early SPTM debug unlock (OSLAR_EL1 = 0 -> OSLSR_EL1 == 8). */
    code[n++] = arm64_movz(0U, 0U, 0U);
    code[n++] = arm64_msr_sysreg(2U, 0U, 1U, 0U, 4U, 0U); /* msr OSLAR_EL1, x0 */
    code[n++] = arm64_mrs_sysreg(1U, 2U, 0U, 1U, 1U, 4U); /* mrs x1, OSLSR_EL1 */
    code[n++] = arm64_str_x(1U, 20U, 0x08U);

    /* 3. SPTM SPRR setup (SPRR_CONFIG=1 -> SPRR_PERM_EL1=0x2020a52a302abaf5 -> readback -> 0xFB). */
    code[n++] = arm64_movz(0U, 1U, 0U);
    code[n++] = arm64_msr_sysreg(3U, 6U, 15U, 1U, 0U, 0U); /* SPRR_CONFIG_EL1 = 1 */
    emit_mov64(code, &n, 0U, 0x2020a52a302abaf5ULL);
    code[n++] = arm64_msr_sysreg(3U, 6U, 15U, 1U, 6U, 0U); /* SPRR_PERM_EL1 */
    code[n++] = arm64_mrs_sysreg(1U, 3U, 6U, 15U, 1U, 6U); /* readback */
    code[n++] = arm64_str_x(1U, 20U, 0x10U);
    code[n++] = arm64_movz(0U, 0xfbU, 0U);
    code[n++] = arm64_msr_sysreg(3U, 6U, 15U, 1U, 0U, 0U); /* SPRR_CONFIG_EL1 = 0xFB */

    /* 4. SPTM PAC sequence: APSTS_EL1 == 1, APCTL_EL1 = 0x11, PACKeyControl = 2, 6 PAC keys. */
    code[n++] = arm64_mrs_sysreg(0U, 3U, 6U, 15U, 12U, 4U); /* APSTS_EL1 */
    code[n++] = arm64_str_x(0U, 20U, 0x18U);
    code[n++] = arm64_movz(0U, 0x11U, 0U);
    code[n++] = arm64_msr_sysreg(3U, 4U, 15U, 0U, 4U, 0U);  /* APCTL_EL1 */
    code[n++] = arm64_movz(0U, 2U, 0U);
    code[n++] = arm64_msr_sysreg(3U, 4U, 15U, 15U, 4U, 0U); /* PACKeyControl */
    for (uint32_t k = 0U; k < 2U; k++) {
        code[n++] = arm64_movz(0U, (uint16_t)(0x100U + k), 0U);
        code[n++] = arm64_msr_sysreg(3U, 4U, 15U, 1U, k, 0U);
    }
    for (uint32_t k = 0U; k < 4U; k++) {
        code[n++] = arm64_movz(0U, (uint16_t)(0x200U + k), 0U);
        code[n++] = arm64_msr_sysreg(3U, 4U, 15U, 10U, k, 0U);
    }

    /* 5. E-core HID bank + Apple 24 MHz counter alias + GXF/CPU lock registers. */
    emit_mov64(code, &n, 0U, 0x100000000800ULL);
    code[n++] = arm64_msr_sysreg(3U, 0U, 15U, 4U, 1U, 0U);  /* EHID4_EL1 */
    emit_mov64(code, &n, 0U, 1ULL << 32);
    code[n++] = arm64_msr_sysreg(3U, 0U, 15U, 0U, 1U, 0U);  /* EHID0_EL1 */
    emit_mov64(code, &n, 0U, 1ULL << 49);
    code[n++] = arm64_msr_sysreg(3U, 0U, 15U, 10U, 1U, 0U); /* EHID10_EL1 */
    code[n++] = arm64_mrs_sysreg(1U, 3U, 4U, 15U, 10U, 6U); /* Apple 24 MHz counter alias */
    code[n++] = arm64_str_x(1U, 20U, 0x20U);
    code[n++] = arm64_movz(0U, 0x6fU, 0U);
    code[n++] = arm64_msr_sysreg(3U, 6U, 15U, 1U, 2U, 0U);  /* GXF_CONFIG_EL1 */
    emit_mov64(code, &n, 0U, 0x8000000000000010ULL);
    code[n++] = arm64_msr_sysreg(3U, 4U, 15U, 1U, 2U, 0U);  /* APVMSACtl */

    /* 6. SPTM cpu-impl-reg (+0x5008/+0x5000) and cpm-impl-reg (+0x9008/+0x9000) 64-bit MMIO. */
    emit_mov64(code, &n, 0U, 0xffbfffffffffffffULL);
    code[n++] = arm64_str_x(0U, 21U, 0x08U); /* cpu-impl-reg +0x5008 */
    code[n++] = arm64_ldr_x(1U, 21U, 0x08U);
    code[n++] = arm64_str_x(1U, 20U, 0x28U);
    code[n++] = arm64_movz(0U, 1U, 0U);
    code[n++] = arm64_str_x(0U, 21U, 0x00U); /* cpu-impl-reg +0x5000 */
    emit_mov64(code, &n, 0U, 0xff5fffffffffffffULL);
    code[n++] = arm64_str_x(0U, 22U, 0x08U); /* cpm-impl-reg +0x9008 */
    code[n++] = arm64_ldr_x(1U, 22U, 0x08U);
    code[n++] = arm64_str_x(1U, 20U, 0x30U);
    code[n++] = arm64_movz(0U, 1U, 0U);
    code[n++] = arm64_str_x(0U, 22U, 0x00U); /* cpm-impl-reg +0x9000 */

    /* 7. XNU start_first_cpu CYC_OVRD_EL1 + machine_routines_apple.c AMXIDR_EL1 (0x3). */
    code[n++] = arm64_movz(0U, 0x00aaU, 0U);
    code[n++] = arm64_msr_sysreg(3U, 5U, 15U, 5U, 0U, 0U);  /* CYC_OVRD_EL1 */
    code[n++] = arm64_mrs_sysreg(1U, 3U, 5U, 15U, 5U, 0U);
    code[n++] = arm64_str_x(1U, 20U, 0x38U);
    code[n++] = arm64_mrs_sysreg(1U, 3U, 6U, 15U, 2U, 7U);  /* AMXIDR_EL1 */
    code[n++] = arm64_str_x(1U, 20U, 0x40U);

    /* 8. Emit "APOK" to Samsung UART and power off via PSCI SYSTEM_OFF. */
    static const char k_msg[4] = { 'A', 'P', 'O', 'K' };
    for (size_t i = 0; i < 4; i++) {
        code[n++] = arm64_movz(0U, (uint16_t)(uint8_t)k_msg[i], 0U);
        code[n++] = arm64_str_w(0U, 23U, 0x20U);
    }
    emit_mov64(code, &n, 0U, 0x84000008ULL);
    code[n++] = 0xd4000002U; /* hvc #0 */
    CHECK(n * 4U < 0x1000U, "Test 6 guest code too large");
    sys_icache_invalidate(ram, 0x1000U);
}

static void test6_empirical_d16ap_ap_sysregs_and_impl_mmio(void) {
    /* Part A: Unit checks for cpu-impl-reg / cpm-impl-reg MMIO & ap_sysregs negative controls. */
    uint64_t off = 0ULL;
    CHECK(vphone_t8110_board_classify_mmio(VPHONE_T8110_CPU0_IMPL_BASE + 0x5008ULL, 8U, &off) == VPHONE_T8110_MMIO_CPU_IMPL &&
          off == 0x5008ULL, "classify cpu0-impl-reg");
    CHECK(vphone_t8110_board_classify_mmio(VPHONE_T8110_CPU5_IMPL_BASE + 0x5000ULL, 8U, &off) == VPHONE_T8110_MMIO_CPU_IMPL &&
          off == 0x5000ULL, "classify cpu5-impl-reg");
    CHECK(vphone_t8110_board_classify_mmio(VPHONE_T8110_CPM0_IMPL_BASE + 0x9008ULL, 8U, &off) == VPHONE_T8110_MMIO_CPM_IMPL &&
          off == 0x9008ULL, "classify cpm0-impl-reg");
    CHECK(vphone_t8110_board_classify_mmio(VPHONE_T8110_CPM1_IMPL_BASE + 0x9000ULL, 8U, &off) == VPHONE_T8110_MMIO_CPM_IMPL &&
          off == 0x9000ULL, "classify cpm1-impl-reg");

    char err[256] = "";
    vphone_t8110_board_config_t unit_cfg = {
        .dram_size = 16ULL << 20,
        .display_width = 64U,
        .display_height = 32U,
        .headless_cpu_sink = true,
        .enable_ap_sysregs = false,
    };
    vphone_t8110_board_t *ub = vphone_t8110_board_create(&unit_cfg, err, sizeof(err));
    CHECK(ub != NULL, "unit board create: %s", err);

    /* Unmodeled offsets and non-8-byte widths inside cpu-impl-reg / cpm-impl-reg must fail explicitly. */
    uint64_t mv = 0ULL;
    CHECK(!vphone_t8110_board_mmio_read(ub, VPHONE_T8110_CPU0_IMPL_BASE + 0x5010ULL, 8U, &mv), "cpu-impl +0x5010 must fail");
    CHECK(!vphone_t8110_board_mmio_read(ub, VPHONE_T8110_CPU0_IMPL_BASE + 0x5008ULL, 4U, &mv), "cpu-impl 4B must fail");
    CHECK(!vphone_t8110_board_mmio_write(ub, VPHONE_T8110_CPM0_IMPL_BASE + 0x0ULL, 8U, 1ULL), "cpm-impl +0x0 must fail");
    CHECK(vphone_t8110_board_mmio_write(ub, VPHONE_T8110_CPU4_IMPL_BASE + 0x5008ULL, 8U, 0x12345678ULL), "cpu4 +0x5008 wr");
    CHECK(vphone_t8110_board_mmio_read(ub, VPHONE_T8110_CPU4_IMPL_BASE + 0x5008ULL, 8U, &mv) && mv == 0x12345678ULL, "cpu4 +0x5008 rd");

    /* Negative control: APSTS_EL1 stall (apsts_ready = false), unguarded 0xFF lock rejection, AMXIDR RO. */
    vphone_t8110_ap_sysregs_profile_t stall_prof = vphone_t8110_ap_sysregs_profile_full();
    stall_prof.apsts_ready = false;
    CHECK(vphone_t8110_board_enable_ap_sysregs(ub, &stall_prof) >= 0, "enable ap sysregs (stall profile)");
    vphone_t8110_sysreg_trap_t tr = { .cpu_id = 0U, .op0 = 3U, .op1 = 6U, .crn = 15U, .crm = 12U, .op2 = 4U, .is_read = true };
    uint64_t sv = 99ULL;
    CHECK(vphone_t8110_board_dispatch_sysreg(ub, &tr, &sv) && sv == 0ULL, "APSTS_EL1 stall must return 0");
    /* Unguarded SPRR_CONFIG_EL1 0xFB -> 0xFF must be rejected; guarded 0xFF must succeed, then lock further writes. */
    vphone_t8110_sysreg_trap_t sprr_cfg_w = { .cpu_id = 0U, .op0 = 3U, .op1 = 6U, .crn = 15U, .crm = 1U, .op2 = 0U, .is_read = false };
    sv = 0xfbULL; CHECK(vphone_t8110_board_dispatch_sysreg(ub, &sprr_cfg_w, &sv), "SPRR 0xFB");
    sv = 0xffULL; CHECK(!vphone_t8110_board_dispatch_sysreg(ub, &sprr_cfg_w, &sv), "unguarded SPRR 0xFF must reject");
    vphone_t8110_sysreg_trap_t gxf_cfg_w = { .cpu_id = 0U, .op0 = 3U, .op1 = 6U, .crn = 15U, .crm = 1U, .op2 = 2U, .is_read = false };
    vphone_t8110_sysreg_trap_t gxf_ent_w = { .cpu_id = 0U, .op0 = 3U, .op1 = 6U, .crn = 15U, .crm = 8U, .op2 = 1U, .is_read = false };
    sv = 1ULL; CHECK(vphone_t8110_board_dispatch_sysreg(ub, &gxf_cfg_w, &sv), "GXF_CONFIG = 1");
    sv = 0xfffffff007bca5d8ULL; CHECK(vphone_t8110_board_dispatch_sysreg(ub, &gxf_ent_w, &sv), "GXF_ENTER");
    uint64_t gtarget = 0ULL;
    CHECK(vphone_t8110_ap_sysregs_enter_gxf(vphone_t8110_board_ap_sysregs(ub), 0U, 0U, 0x1004ULL, 0x3c5ULL, &gtarget) &&
          gtarget == 0xfffffff007bca5d8ULL, "enter_gxf");
    sv = 0xffULL; CHECK(vphone_t8110_board_dispatch_sysreg(ub, &sprr_cfg_w, &sv), "guarded SPRR 0xFF lock");
    sv = 0ULL; CHECK(!vphone_t8110_board_dispatch_sysreg(ub, &sprr_cfg_w, &sv), "SPRR config locked after 0xFF");
    uint64_t exit_pc = 0ULL, exit_cpsr = 0ULL;
    CHECK(vphone_t8110_ap_sysregs_exit_gxf(vphone_t8110_board_ap_sysregs(ub), 0U, &exit_pc, &exit_cpsr) &&
          exit_pc == 0x1004ULL && exit_cpsr == 0x3c5ULL, "exit_gxf");
    /* AMXIDR_EL1 write must reject; unknown sysreg must reject. */
    vphone_t8110_sysreg_trap_t amx_w = { .cpu_id = 0U, .op0 = 3U, .op1 = 6U, .crn = 15U, .crm = 2U, .op2 = 7U, .is_read = false };
    sv = 0ULL; CHECK(!vphone_t8110_board_dispatch_sysreg(ub, &amx_w, &sv), "AMXIDR_EL1 must be read-only");
    vphone_t8110_board_destroy(ub);

    /* Part B: Live HV ARM64 guest on vphone_hv_session_t with t8110_enable_ap_sysregs = true. */
    test3_exit_t ex_state = {
        .lock = PTHREAD_MUTEX_INITIALIZER,
        .cv = PTHREAD_COND_INITIALIZER,
        .exited = false,
        .code = -1,
    };
    vphone_hv_config_t cfg = {0};
    cfg.board_kind = VPHONE_HV_BOARD_T8110_D16AP;
    cfg.t8110_spawn_workers = false;
    cfg.t8110_enable_ap_sysregs = true;
    cfg.t8110_entry_pa = VPHONE_T8110_DRAM_BASE;
    cfg.cpu_count = 1U;
    cfg.memory_bytes = 32ULL << 20;
    cfg.screen_width = 64U;
    cfg.screen_height = 32U;
    cfg.net_fd = -1;
    cfg.gdb_port = -1;
    cfg.headless = true;
    cfg.on_exit = test3_on_exit;
    cfg.on_exit_ctx = &ex_state;

    vphone_hv_session_t *s = vphone_hv_session_create(&cfg, err, sizeof(err));
    CHECK(s != NULL, "Test 6 session_create failed: %s", err);
    vphone_t8110_board_t *board = vphone_hv_session_get_t8110_board(s);
    CHECK(board != NULL, "Test 6 board NULL");
    uint8_t *ram = vphone_t8110_ram_bytes(vphone_t8110_board_ram(board));
    CHECK(ram != NULL, "Test 6 ram NULL");

    build_test6_d16ap_ap_guest(ram, VPHONE_T8110_DRAM_BASE);
    CHECK(vphone_hv_session_start(s) == 0, "Test 6 session_start failed");

    struct timespec dl;
    clock_gettime(CLOCK_REALTIME, &dl);
    dl.tv_sec += 10;
    pthread_mutex_lock(&ex_state.lock);
    while (!ex_state.exited) {
        if (pthread_cond_timedwait(&ex_state.cv, &ex_state.lock, &dl) == ETIMEDOUT) break;
    }
    bool did_exit = ex_state.exited;
    int exit_code = ex_state.code;
    pthread_mutex_unlock(&ex_state.lock);
    CHECK(did_exit && exit_code == 0, "Test 6 live AP guest failed: exited=%d code=%d", did_exit, exit_code);

    const uint8_t *scratch = ram + 0x2000ULL;
    uint64_t r_midr = 0, r_oslsr = 0, r_sprr1 = 0, r_apsts = 0, r_cnt = 0;
    uint64_t r_cpu5008 = 0, r_cpm9008 = 0, r_cyc = 0, r_amx = 0;
    memcpy(&r_midr,    scratch + 0x00U, 8U);
    memcpy(&r_oslsr,   scratch + 0x08U, 8U);
    memcpy(&r_sprr1,   scratch + 0x10U, 8U);
    memcpy(&r_apsts,   scratch + 0x18U, 8U);
    memcpy(&r_cnt,     scratch + 0x20U, 8U);
    memcpy(&r_cpu5008, scratch + 0x28U, 8U);
    memcpy(&r_cpm9008, scratch + 0x30U, 8U);
    memcpy(&r_cyc,     scratch + 0x38U, 8U);
    memcpy(&r_amx,     scratch + 0x40U, 8U);

    CHECK(r_midr == VPHONE_T8110_BLIZZARD_MIDR_EL1, "MIDR_EL1=0x%llx", (unsigned long long)r_midr);
    CHECK(r_oslsr == 8ULL, "OSLSR_EL1=0x%llx", (unsigned long long)r_oslsr);
    CHECK(r_sprr1 == 0x2020a52a302abaf5ULL, "SPRR_PERM_EL1=0x%llx", (unsigned long long)r_sprr1);
    CHECK(r_apsts == 1ULL, "APSTS_EL1=0x%llx", (unsigned long long)r_apsts);
    CHECK(r_cnt != 0ULL, "Apple 24 MHz counter alias must be non-zero");
    CHECK(r_cpu5008 == 0xffbfffffffffffffULL, "cpu-impl-reg +0x5008=0x%llx", (unsigned long long)r_cpu5008);
    CHECK(r_cpm9008 == 0xff5fffffffffffffULL, "cpm-impl-reg +0x9008=0x%llx", (unsigned long long)r_cpm9008);
    CHECK(r_cyc == 0x00aaULL, "CYC_OVRD_EL1=0x%llx", (unsigned long long)r_cyc);
    CHECK(r_amx == VPHONE_T8110_AMXIDR_V2, "AMXIDR_EL1=0x%llx", (unsigned long long)r_amx);

    vphone_t8110_ap_cpu_sysregs_t snap = {0};
    CHECK(vphone_t8110_ap_sysregs_snapshot_cpu(vphone_t8110_board_ap_sysregs(board), 0U, &snap), "snapshot cpu0");
    CHECK(!snap.os_locked && snap.sprr_config == 0xfbULL && snap.apctl == 0x11ULL &&
          snap.pac_key_control == 2ULL && snap.pac_keys_written == 6U &&
          snap.ehid4 == 0x100000000800ULL && snap.ehid0 == (1ULL << 32) && snap.ehid10 == (1ULL << 49) &&
          snap.counter_alias_reads == 1ULL && snap.gxf_config == 0x6fULL &&
          snap.ap_vmsa_ctl == 0x8000000000000010ULL && snap.cyc_ovrd == 0x00aaULL && snap.amxidr_reads == 1ULL,
          "AP sysreg snapshot mismatch (pac=%u ehid4=0x%llx amx=%llu)",
          snap.pac_keys_written, (unsigned long long)snap.ehid4, (unsigned long long)snap.amxidr_reads);

    uint8_t uart_tx[16] = {0};
    size_t uart_n = vphone_t8110_uart_copy_tx(vphone_t8110_board_uart(board), uart_tx, sizeof(uart_tx));
    CHECK(uart_n == 4U && memcmp(uart_tx, "APOK", 4U) == 0, "Test 6 UART expected 'APOK', got '%.*s'", (int)uart_n, (const char *)uart_tx);

    vphone_t8110_board_stats_t bstats = {0};
    vphone_t8110_board_get_stats(board, &bstats);
    CHECK(bstats.unhandled_mmio == 0ULL && bstats.sysreg_traps_unhandled == 0ULL && bstats.sysreg_traps_handled >= 20ULL,
          "Test 6 stats unexpected: unhandled_mmio=%llu sr_u=%llu sr_h=%llu",
          (unsigned long long)bstats.unhandled_mmio,
          (unsigned long long)bstats.sysreg_traps_unhandled,
          (unsigned long long)bstats.sysreg_traps_handled);

    vphone_hv_session_destroy(s);
    printf("[PASS] Test 6: Track A empirical D16AP AP sysregs (Blizzard MIDR/SPRR/PAC/HID/GXF/CYC_OVRD/AMXIDR) & cpu/cpm-impl-reg MMIO on live HV guest\n");
}

/* ==================== Test 7: H26 D16AP Platform Peripherals & 6-Core SMP Primitives ==================== */

typedef struct {
    _Atomic uint32_t started_mask;
    _Atomic uint32_t ipi_wakes;
} test7_cb_ctx_t;

static void test7_on_cpu_start(uint32_t cpu_id, void *ctx) {
    test7_cb_ctx_t *c = (test7_cb_ctx_t *)ctx;
    if (cpu_id < 32U) {
        atomic_fetch_or_explicit(&c->started_mask, (1U << cpu_id), memory_order_relaxed);
    }
}

static void test7_on_ipi_wake(void *ctx) {
    test7_cb_ctx_t *c = (test7_cb_ctx_t *)ctx;
    atomic_fetch_add_explicit(&c->ipi_wakes, 1U, memory_order_relaxed);
}

static void test7_h26_d16ap_platform_and_smp_primitives(void) {
    test7_cb_ctx_t cb = {0};
    char err[256] = "";
    vphone_t8110_board_config_t cfg = {
        .dram_size = 16ULL << 20,
        .display_width = 64U,
        .display_height = 32U,
        .headless_cpu_sink = true,
        .spawn_workers = false,
        .enable_ap_sysregs = true,
        .cpu_start_cb = test7_on_cpu_start,
        .cpu_start_ctx = &cb,
    };
    vphone_t8110_board_t *b = vphone_t8110_board_create(&cfg, err, sizeof(err));
    CHECK(b != NULL, "Test 7 board_create failed: %s", err);

    vphone_t8110_aic2_t *aic = vphone_t8110_board_aic2(b);
    vphone_t8110_ap_sysregs_t *sr = vphone_t8110_board_ap_sysregs(b);
    vphone_t8110_ap_sysregs_set_wake_cb(sr, test7_on_ipi_wake, &cb);

    uint64_t mv = 0ULL;
    uint32_t av = 0U;

    /* 1. AIC2 T8110 HW banks (0x6000..0x6800), 0x8000 IACK, and 16 shared timestamp configs (0x1800..0x183c). */
    CHECK(vphone_t8110_aic2_write(aic, 0x14ULL, 1U), "AIC2 enable");
    CHECK(vphone_t8110_aic2_write(aic, VPHONE_T8110_AIC2_TS_CFG_BASE + 15U * 4U, 0x12345678U), "AIC2 ts_cfg[15] wr");
    CHECK(vphone_t8110_aic2_read(aic, VPHONE_T8110_AIC2_TS_CFG_BASE + 15U * 4U, &av) && av == 0x12345678U, "AIC2 ts_cfg[15] rd");
    const uint32_t test_irq = 663U; /* /arm-io/i2c2 */
    const uint32_t slot = test_irq / 32U;
    const uint32_t bit = 1U << (test_irq % 32U);
    CHECK(vphone_t8110_aic2_write(aic, VPHONE_T8110_AIC2_HW_MASK_CLR + (uint64_t)slot * 4ULL, bit), "AIC2 HW mask_clr");
    CHECK(vphone_t8110_aic2_write(aic, VPHONE_T8110_AIC2_HW_SW_SET + (uint64_t)slot * 4ULL, bit), "AIC2 HW sw_set");
    CHECK(vphone_t8110_aic2_is_pending(aic), "AIC2 pending via HW SW_SET");
    CHECK(vphone_t8110_aic2_read(aic, VPHONE_T8110_AIC2_IACK_OFFSET, &av) && av == (0x10000U | test_irq),
          "AIC2 0x8000 IACK expected 0x%x got 0x%x", 0x10000U | test_irq, av);
    CHECK(vphone_t8110_aic2_write(aic, VPHONE_T8110_AIC2_HW_SW_CLR + (uint64_t)slot * 4ULL, bit), "AIC2 HW sw_clr");
    CHECK(vphone_t8110_aic2_write(aic, VPHONE_T8110_AIC2_HW_MASK_CLR + (uint64_t)slot * 4ULL, bit), "AIC2 HW mask_clr 2");
    CHECK(!vphone_t8110_aic2_is_pending(aic), "AIC2 cleared after HW SW_CLR");

    /* 2. Fast-IPI local/global routing, peer wakeup callback, W1C IPI_SR, Avalanche HID & extra PAC keys. */
    vphone_t8110_sysreg_trap_t ipi_local = { .cpu_id = 0U, .op0 = 3U, .op1 = 5U, .crn = 15U, .crm = 0U, .op2 = 0U, .is_read = false };
    uint64_t sv = 2ULL; /* E-cluster cpu0 -> cpu2 */
    CHECK(vphone_t8110_board_dispatch_sysreg(b, &ipi_local, &sv), "IPI_RR_LOCAL cpu0->cpu2");
    CHECK(vphone_t8110_ap_sysregs_ipi_pending(sr, 2U) && !vphone_t8110_ap_sysregs_ipi_pending(sr, 1U), "cpu2 IPI pending");
    vphone_t8110_sysreg_trap_t ipi_global = { .cpu_id = 0U, .op0 = 3U, .op1 = 5U, .crn = 15U, .crm = 0U, .op2 = 1U, .is_read = false };
    sv = (1ULL << 16) | 1ULL; /* cluster 1, core 1 -> cpu5 */
    CHECK(vphone_t8110_board_dispatch_sysreg(b, &ipi_global, &sv), "IPI_RR_GLOBAL cpu0->cpu5");
    CHECK(vphone_t8110_ap_sysregs_ipi_pending(sr, 5U) && atomic_load(&cb.ipi_wakes) == 2U, "cpu5 IPI pending & 2 wakes");
    vphone_t8110_sysreg_trap_t ipi_sr_r = { .cpu_id = 5U, .op0 = 3U, .op1 = 5U, .crn = 15U, .crm = 1U, .op2 = 1U, .is_read = true };
    vphone_t8110_sysreg_trap_t ipi_sr_w = { .cpu_id = 5U, .op0 = 3U, .op1 = 5U, .crn = 15U, .crm = 1U, .op2 = 1U, .is_read = false };
    CHECK(vphone_t8110_board_dispatch_sysreg(b, &ipi_sr_r, &sv) && sv == 1ULL, "cpu5 IPI_SR == 1");
    sv = 1ULL; CHECK(vphone_t8110_board_dispatch_sysreg(b, &ipi_sr_w, &sv), "cpu5 IPI_SR W1C");
    CHECK(!vphone_t8110_ap_sysregs_ipi_pending(sr, 5U), "cpu5 IPI cleared");
    /* Avalanche P-core HID4 (S3_0_C15_C4_0) & extra PAC keys (S3_4_C15_C13_6/7). */
    vphone_t8110_sysreg_trap_t hid4_w = { .cpu_id = 4U, .op0 = 3U, .op1 = 0U, .crn = 15U, .crm = 4U, .op2 = 0U, .is_read = false };
    vphone_t8110_sysreg_trap_t hid4_r = { .cpu_id = 4U, .op0 = 3U, .op1 = 0U, .crn = 15U, .crm = 4U, .op2 = 0U, .is_read = true };
    sv = 0xa5a500001234ULL; CHECK(vphone_t8110_board_dispatch_sysreg(b, &hid4_w, &sv), "P-core HID4 wr");
    sv = 0ULL; CHECK(vphone_t8110_board_dispatch_sysreg(b, &hid4_r, &sv) && sv == 0xa5a500001234ULL, "P-core HID4 rd");
    vphone_t8110_sysreg_trap_t pac6_w = { .cpu_id = 4U, .op0 = 3U, .op1 = 4U, .crn = 15U, .crm = 13U, .op2 = 6U, .is_read = false };
    vphone_t8110_sysreg_trap_t pac7_w = { .cpu_id = 4U, .op0 = 3U, .op1 = 4U, .crn = 15U, .crm = 13U, .op2 = 7U, .is_read = false };
    vphone_t8110_sysreg_trap_t pac7_r = { .cpu_id = 4U, .op0 = 3U, .op1 = 4U, .crn = 15U, .crm = 13U, .op2 = 7U, .is_read = true };
    sv = 0x1111222233334444ULL; CHECK(vphone_t8110_board_dispatch_sysreg(b, &pac6_w, &sv), "PAC extra key 6 wr");
    sv = 0x5555666677778888ULL; CHECK(vphone_t8110_board_dispatch_sysreg(b, &pac7_w, &sv), "PAC extra key 7 wr");
    sv = 0ULL; CHECK(vphone_t8110_board_dispatch_sysreg(b, &pac7_r, &sv) && sv == 0x5555666677778888ULL, "PAC extra key 7 rd");

    /* 3. Non-shadowing NUB ordering (WDT, AON timer, AES disable inside PMGR NUB span) & sgx[0] gaps stay NONE. */
    uint64_t off = 0ULL;
    CHECK(vphone_t8110_board_classify_mmio(VPHONE_T8110_AON_TIMER_BASE, 4U, &off) == VPHONE_T8110_MMIO_AON_TIMER, "classify AON_TIMER");
    CHECK(vphone_t8110_board_classify_mmio(VPHONE_T8110_WDT_BASE + 0x10ULL, 4U, &off) == VPHONE_T8110_MMIO_WDT, "classify WDT");
    CHECK(vphone_t8110_board_classify_mmio(VPHONE_T8110_AES_DISABLE_BASE, 4U, &off) == VPHONE_T8110_MMIO_AES, "classify AES_DISABLE");
    CHECK(vphone_t8110_board_classify_mmio(0x205000000ULL, 4U, &off) == VPHONE_T8110_MMIO_PMGR, "pmgr reg[50] GFX fabric bridge");
    CHECK(vphone_t8110_board_classify_mmio(0x204f00000ULL, 4U, &off) == VPHONE_T8110_MMIO_NONE, "sgx[0] pre-win50 gap must stay NONE");
    uint64_t aon_lo = 0ULL, aon_hi = 0ULL;
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_AON_TIMER_BASE, 4U, &aon_lo) &&
          vphone_t8110_board_mmio_read(b, VPHONE_T8110_AON_TIMER_BASE + 4ULL, 4U, &aon_hi) &&
          ((aon_hi << 32) | aon_lo) != 0ULL, "AON 24 MHz timer read");
    CHECK(!vphone_t8110_board_mmio_write(b, VPHONE_T8110_AON_TIMER_BASE, 4U, 0ULL), "AON timer must be RO");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_WDT_BASE + 0x1cULL, 4U, 0x7U) &&
          vphone_t8110_board_mmio_read(b, VPHONE_T8110_WDT_BASE + 0x1cULL, 4U, &mv) && mv == 0x7ULL, "WDT reg");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_WDT_AUX0_ADDR, 4U, 0x42U) &&
          vphone_t8110_board_mmio_read(b, VPHONE_T8110_WDT_AUX0_ADDR, 4U, &mv) && mv == 0x42ULL, "WDT aux0");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_AES_DISABLE_BASE, 4U, 0x1U) &&
          vphone_t8110_board_mmio_read(b, VPHONE_T8110_AES_DISABLE_BASE, 4U, &mv) && mv == 0x1ULL, "AES disable");

    /* 4. GPIO banks (5 banks) & open-drain pull-ups on the 8 DT I2C SCL/SDA lines. */
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_GPIO_AP_BASE + 42ULL * 4ULL, 4U, &mv) && (mv & 1U) == 1U,
          "i2c2 SCL pin 42 idle pull-up HIGH");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_GPIO_AP_BASE + 42ULL * 4ULL, 4U, 0x02U), "drive pin 42 GPIO OUT LOW");
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_GPIO_AP_BASE + 42ULL * 4ULL, 4U, &mv) && (mv & 1U) == 0U,
          "driven GPIO OUT LOW overrides pull-up");
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_GPIO_SMC_BASE + 4ULL * 4ULL, 4U, &mv) && (mv & 1U) == 1U,
          "smc-i2c1 pin 4 idle pull-up HIGH");
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_GPIO_AP_BASE + 10ULL * 4ULL, 4U, &mv) && (mv & 1U) == 0U,
          "non-I2C GPIO pin 10 stays 0");

    /* 5. MCC _mccWaitForWaysPwrOn broadcast +0x1c00 -> plane 0..3 +0x1c04 status. */
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_MCC_BCAST_BASE + 0x1c00ULL, 4U, 16U), "MCC bcast ways=16");
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_MCC_LOW_BASE + 0x40000ULL + 0x1c04ULL, 4U, &mv) &&
          mv == ((16ULL << 10) | (16ULL << 5) | 16ULL), "MCC plane 1 way status=0x%llx", (unsigned long long)mv);

    /* 6. SPMI gen=2 status, generic DART PARAMS + DAPF, PMGR DVFS fANE0..2 defaults, misc-cores CPU start cb. */
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_NUB_SPMI0_WIN0_BASE, 4U, &mv) &&
          mv == ((1ULL << 8) | (1ULL << 24)), "SPMI gen=2 CMD_EMPTY|RSP_EMPTY");
    CHECK(vphone_t8110_board_mmio_read(b, 0x261030000ULL + 0x00ULL, 4U, &mv) &&
          mv == ((1ULL << 31) | (14ULL << 24)), "dart-usb PARAMS1");
    CHECK(vphone_t8110_board_mmio_read(b, 0x24a808000ULL + 0x04ULL, 4U, &mv) &&
          mv == (1ULL | (16ULL << 8)), "dart-aop[0] PARAMS2 apf_slices=16");
    CHECK(vphone_t8110_board_mmio_write(b, 0x24a80c000ULL + 0x40ULL, 4U, 0xdeadbeefU) &&
          vphone_t8110_board_mmio_read(b, 0x24a80c000ULL + 0x40ULL, 4U, &mv) &&
          mv == 0xdeadbeefULL, "dart-aop[1] DAPF slice rw");
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_PMGR_ECPM_DVFS_BASE + 0x8010ULL, 8U, &mv) &&
          ((mv >> 29) & 0x1fULL) == 1ULL && ((mv >> 34) & 0x1fULL) == 1ULL && ((mv >> 39) & 0x1fULL) == 1ULL,
          "ECPM DVFS fANE0..2 state 0 default");
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_PMGR_PCPM_DVFS_BASE + 0x8010ULL + 2ULL * 0x40ULL, 8U, &mv) &&
          ((mv >> 29) & 0x1fULL) == 3ULL, "PCPM DVFS fANE0 state 2 default");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_PMGR_BASE + 0x34008ULL, 4U, 0x0fU), "release E-cores 1..3");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_PMGR_BASE + 0x3400cULL, 4U, 0x03U), "release P-cores 4..5");
    CHECK(atomic_load(&cb.started_mask) == 0x3eU, "expected cpu1..5 started mask 0x3e, got 0x%x",
          atomic_load(&cb.started_mask));

    /* 7. CoreSight CPU debug, DWI, MCA self-clearing reset, DockChannel MTP, SPI3, SEP ASCv4. */
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_CPU4_DBG_BASE + 0xfb0ULL, 4U, 0xc5acce55U) &&
          vphone_t8110_board_mmio_read(b, VPHONE_T8110_CPU4_DBG_BASE + 0xfb4ULL, 4U, &mv) && mv == 1ULL, "CPU4 EDLAR unlock");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_MCA_BASE + 0x100ULL, 4U, 1U) &&
          vphone_t8110_board_mmio_read(b, VPHONE_T8110_MCA_BASE + 0x100ULL, 4U, &mv) && mv == 0ULL, "MCA self-clear reset");
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_DOCK_MTP_WIN0_BASE + 0x04ULL, 4U, &mv) &&
          ((mv >> 4) & 0xfULL) >= 4ULL, "DockChannel MTP caps");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_DWI_BASE + 0x10ULL, 4U, 0x55U) &&
          vphone_t8110_board_mmio_read(b, VPHONE_T8110_DWI_BASE + 0x10ULL, 4U, &mv) && mv == 0x55ULL, "DWI rw");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_SPI3_BASE + 0x30ULL, 4U, 0x99U) &&
          vphone_t8110_board_mmio_read(b, VPHONE_T8110_SPI3_BASE + 0x30ULL, 4U, &mv) && mv == 0x99ULL, "SPI3 rw");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_SEP0_BASE + 0x44ULL, 4U, 0x10U) &&
          vphone_t8110_board_mmio_read(b, VPHONE_T8110_SEP0_BASE + 0x48ULL, 4U, &mv) && mv == 1ULL, "SEP ASCv4 CPU_STATUS");

    /* 8. Interrupt-driven I2C (i2c2 IRQ #663) with REV>=3 +0x44 TX_FIFO_HOLD atomic commit. */
    const uint64_t i2c2 = 0x235018000ULL;
    CHECK(vphone_t8110_board_mmio_read(b, i2c2 + 0x28ULL, 4U, &mv) && mv == 6ULL, "i2c2 REV == 6");
    CHECK(vphone_t8110_board_mmio_write(b, i2c2 + 0x18ULL, 4U, (1U << 27) | (1U << 20)), "i2c2 INTEN");
    CHECK(vphone_t8110_board_mmio_write(b, i2c2 + 0x44ULL, 4U, 1U), "i2c2 TX_FIFO_HOLD = 1");
    CHECK(vphone_t8110_board_mmio_write(b, i2c2 + 0x00ULL, 4U, (1U << 10) | 2U), "i2c2 MTXFIFO READ 2B under HOLD");
    CHECK(!vphone_t8110_aic2_is_pending(aic), "i2c2 IRQ must stay deferred while TX_FIFO_HOLD == 1");
    CHECK(vphone_t8110_board_mmio_write(b, i2c2 + 0x44ULL, 4U, 0U), "i2c2 TX_FIFO_HOLD = 0 commit");
    CHECK(vphone_t8110_aic2_is_pending(aic), "i2c2 IRQ #663 asserted after commit");
    CHECK(vphone_t8110_aic2_read(aic, VPHONE_T8110_AIC2_IACK_OFFSET, &av) && av == (0x10000U | 663U), "IACK #663");
    CHECK(vphone_t8110_board_mmio_read(b, i2c2 + 0x08ULL, 4U, &mv) && ((mv >> 8) & 0xffU) == 2U, "i2c2 FIFOSTAT rx=2");
    CHECK(vphone_t8110_board_mmio_read(b, i2c2 + 0x04ULL, 4U, &mv) && mv == 0ULL, "i2c2 MRXFIFO byte 0");
    CHECK(vphone_t8110_board_mmio_read(b, i2c2 + 0x04ULL, 4U, &mv) && mv == 0ULL, "i2c2 MRXFIFO byte 1");
    CHECK(vphone_t8110_board_mmio_read(b, i2c2 + 0x04ULL, 4U, &mv) && mv == (1ULL << 8), "i2c2 MRXFIFO empty");
    CHECK(vphone_t8110_board_mmio_write(b, i2c2 + 0x14ULL, 4U, (1U << 27) | (1U << 20)), "i2c2 SMSTA W1C");
    CHECK(vphone_t8110_aic2_write(aic, VPHONE_T8110_AIC2_HW_MASK_CLR + (uint64_t)slot * 4ULL, bit), "unmask #663");
    CHECK(!vphone_t8110_aic2_is_pending(aic), "i2c2 IRQ cleared after SMSTA W1C");

    /* 9. /arm-io/apcie (Root Port 0 Type-1 VID/DID + unpopulated ECAM all-1s + PHY ready), /arm-io/atc-phy, and /arm-io/usb-drd. */
    CHECK(vphone_t8110_board_mmio_read(b, 0x610000000ULL, 4U, &mv) && mv == 0x100b106bULL, "apcie RP0 VID/DID");
    CHECK(vphone_t8110_board_mmio_read(b, 0x610018000ULL, 4U, &mv) && mv == 0xffffffffULL, "apcie unpopulated ECAM all-1s");
    CHECK(vphone_t8110_board_mmio_read(b, 0x600000028ULL, 4U, &mv) && (mv & (1ULL << 4)) != 0ULL, "apcie PHY refclk ready");
    CHECK(vphone_t8110_board_mmio_write(b, 0x600000050ULL, 4U, 1U) &&
          vphone_t8110_board_mmio_read(b, 0x600000058ULL, 4U, &mv) && (mv & 1ULL) != 0ULL, "apcie PHY ready +0x58");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_ATC_PHY_BASE + 0x64ULL, 4U, 0xabcdU) &&
          vphone_t8110_board_mmio_read(b, VPHONE_T8110_ATC_PHY_BASE + 0x64ULL, 4U, &mv) && mv == 0xabcdULL, "atc-phy rw");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_USB_DRD_BASE + 0xc110ULL, 4U, 0x1357U) &&
          vphone_t8110_board_mmio_read(b, VPHONE_T8110_USB_DRD_BASE + 0xc110ULL, 4U, &mv) && mv == 0x1357ULL, "usb-drd rw");

    vphone_t8110_board_destroy(b);
    printf("[PASS] Test 7: H26 D16AP platform peripherals (AIC2 HW/IACK, Fast-IPI, P-core HID/PAC, WDT/AON/GPIO pull-ups, MCC/AES/SPMI/DART/DVFS/cores/I2C/PCIe/USB)\n");
}

static void h27_put_le32(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)(v & 0xffU);
    p[1] = (uint8_t)((v >> 8) & 0xffU);
    p[2] = (uint8_t)((v >> 16) & 0xffU);
    p[3] = (uint8_t)((v >> 24) & 0xffU);
}

static void h27_put_le64(uint8_t *p, uint64_t v) {
    h27_put_le32(p, (uint32_t)(v & 0xffffffffULL));
    h27_put_le32(p + 4, (uint32_t)(v >> 32));
}

static uint32_t h27_get_le32(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static void test8_h27_spmi_ans2_sart3_nvme_aes_and_media(void) {
    vphone_t8110_board_config_t cfg = {0};
    cfg.dram_base = VPHONE_T8110_DRAM_BASE;
    cfg.dram_size = 8ULL * 1024ULL * 1024ULL;
    cfg.headless_cpu_sink = true;

    char err[256] = "";
    vphone_t8110_board_t *b = vphone_t8110_board_create(&cfg, err, sizeof(err));
    CHECK(b != NULL, "Test 8 board_create failed: %s", err);

    vphone_t8110_aic2_t *aic = vphone_t8110_board_aic2(b);
    CHECK(vphone_t8110_aic2_write(aic, 0x14ULL, 1U), "enable AIC2");

    uint64_t mv = 0ULL, off = 0ULL;
    uint32_t av = 0U;

    /* 1. Interrupt-driven SPMI gen=2 (nub-spmi0 IRQ #365): write/read backing store + parity-OK bits [31:16]. */
    const uint32_t spmi_irq = VPHONE_T8110_IRQ_NUB_SPMI0;
    CHECK(vphone_t8110_aic2_write(aic, VPHONE_T8110_AIC2_HW_MASK_CLR + (uint64_t)(spmi_irq / 32U) * 4ULL,
                                  1U << (spmi_irq % 32U)), "unmask SPMI #365");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_NUB_SPMI0_WIN0_BASE + 0x40ULL, 4U, 1U), "SPMI IRQ_EN[8]=1");
    /* ExtRegWriteLong (op=0x33 = 4 bytes, sid=0, addr=0x0120, final bit15=1) -> payload 0x44332211 */
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_NUB_SPMI0_WIN0_BASE + 0x04ULL, 4U,
                                        (0x0120U << 16) | 0x8000U | 0x33U), "SPMI ExtRegWriteLong hdr");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_NUB_SPMI0_WIN0_BASE + 0x04ULL, 4U, 0x44332211U),
          "SPMI ExtRegWriteLong data");
    CHECK(vphone_t8110_aic2_is_pending(aic), "SPMI write must assert IRQ #365");
    CHECK(vphone_t8110_aic2_read(aic, VPHONE_T8110_AIC2_IACK_OFFSET, &av) && av == (0x10000U | spmi_irq),
          "IACK SPMI #365");
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_NUB_SPMI0_WIN0_BASE + 0x08ULL, 4U, &mv) &&
          mv == (0x8000ULL | 0x33ULL), "SPMI write ACK rsp=0x%llx", (unsigned long long)mv);
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_NUB_SPMI0_WIN0_BASE + 0x80ULL, 4U, 1U), "SPMI IRQ_STAT[8] W1C");
    CHECK(vphone_t8110_aic2_write(aic, VPHONE_T8110_AIC2_HW_MASK_CLR + (uint64_t)(spmi_irq / 32U) * 4ULL,
                                  1U << (spmi_irq % 32U)), "re-unmask SPMI #365");
    CHECK(!vphone_t8110_aic2_is_pending(aic), "SPMI IRQ #365 cleared after W1C");
    /* ExtRegReadLong (op=0x3b = 4 bytes, sid=0, addr=0x0120, final bit15=1) */
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_NUB_SPMI0_WIN0_BASE + 0x04ULL, 4U,
                                        (0x0120U << 16) | 0x8000U | 0x3bU), "SPMI ExtRegReadLong");
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_NUB_SPMI0_WIN0_BASE + 0x08ULL, 4U, &mv) &&
          mv == ((0x000fULL << 16) | 0x8000ULL | 0x3bULL),
          "SPMI read rsp must carry 4-byte parity-OK mask 0x000f in [31:16], got 0x%llx", (unsigned long long)mv);
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_NUB_SPMI0_WIN0_BASE + 0x08ULL, 4U, &mv) &&
          mv == 0x44332211ULL, "SPMI slave backing store readback=0x%llx", (unsigned long long)mv);
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_NUB_SPMI0_WIN0_BASE + 0x80ULL, 4U, 1U), "SPMI clear read IRQ");
    CHECK(vphone_t8110_aic2_read(aic, VPHONE_T8110_AIC2_IACK_OFFSET, &av) && av == 0U, "no lingering SPMI IRQ");

    /* 2. SARTv3 (0x27bc50000): SPTM throttle defaults + size-minus-one entry check + CoastGuard power reg. */
    CHECK(vphone_t8110_board_classify_mmio(VPHONE_T8110_SART_ANS_BASE, 4U, &off) == VPHONE_T8110_MMIO_SART_ANS,
          "classify SART_ANS");
    static const uint64_t k_sart_throttles[3] = { 0x8014ULL, 0x801cULL, 0x8024ULL };
    for (size_t i = 0; i < 3; i++) {
        CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_SART_ANS_BASE + k_sart_throttles[i], 4U, &mv) && mv != 0ULL,
              "SARTv3 throttle cfg [%zu] (+0x%llx) must be non-zero", i, (unsigned long long)k_sart_throttles[i]);
    }
    CHECK(!vphone_t8110_board_ans_sart_check(b, 0x800000000ULL, 0x4000ULL), "unmapped SART check must fail");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_SART_ANS_BASE + 0x00ULL, 4U, 0xffU) &&
          vphone_t8110_board_mmio_write(b, VPHONE_T8110_SART_ANS_BASE + 0x40ULL, 4U, 0x800000U) &&
          vphone_t8110_board_mmio_write(b, VPHONE_T8110_SART_ANS_BASE + 0x80ULL, 4U, 3U), /* 4 pages (size-1) */
          "program SARTv3 slot 0");
    CHECK(vphone_t8110_board_ans_sart_check(b, 0x800000000ULL, 0x4000ULL), "SARTv3 4-page exact match");
    CHECK(!vphone_t8110_board_ans_sart_check(b, 0x800000000ULL, 0x5000ULL), "SARTv3 overflow must fail");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_ANS_NVME_BASE + 0x13e8ULL, 4U, 0U) &&
          vphone_t8110_board_mmio_read(b, VPHONE_T8110_ANS_NVME_BASE + 0x13e8ULL, 4U, &mv) && mv == 0ULL,
          "CoastGuard sart-power-reg +0x13e8");

    /* 3. ANS2 ASCv4 + RTKit v12 handshake (IRQ #620 + 0x8838 high-word pre-pop status + ep 0x20). */
    const uint32_t ans_i2a_irq = VPHONE_T8110_IRQ_ANS_ASC_2; /* 620 = I2A_NONEMPTY */
    CHECK(vphone_t8110_aic2_write(aic, VPHONE_T8110_AIC2_HW_MASK_CLR + (uint64_t)(ans_i2a_irq / 32U) * 4ULL,
                                  1U << (ans_i2a_irq % 32U)), "unmask ANS I2A #620");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_ANS_ASC0_BASE + 0x8114ULL, 4U, 0x20001U), "enable ANS I2A");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_ANS_ASC0_BASE + 0x44ULL, 4U, 0x10U), "start ANS CPU_CTRL");
    CHECK(vphone_t8110_aic2_is_pending(aic), "ANS HELLO must assert IRQ #620");
    CHECK(vphone_t8110_aic2_read(aic, VPHONE_T8110_AIC2_IACK_OFFSET, &av) && av == (0x10000U | ans_i2a_irq),
          "IACK ANS #620");
    uint64_t m0 = 0ULL, m1 = 0ULL;
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_ANS_ASC0_BASE + 0x8830ULL, 8U, &m0) &&
          vphone_t8110_board_mmio_read(b, VPHONE_T8110_ANS_ASC0_BASE + 0x8838ULL, 8U, &m1), "pop HELLO");
    CHECK((m0 >> 52) == 1ULL && (m1 & 0xffULL) == 0ULL && (((m1 >> 32) & 0xf00000ULL) == 0x100000ULL),
          "HELLO + pre-pop count==1 in 0x8838 hi: m0=0x%llx m1=0x%llx", (unsigned long long)m0, (unsigned long long)m1);
    /* Send HELLO_REPLY (v12) -> pop EPMAP0 -> reply -> pop EPMAP1 (ep 0x20) -> reply -> STARTEP 0x20 */
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_ANS_ASC0_BASE + 0x8800ULL, 8U, (2ULL << 52) | (12ULL << 16) | 12ULL) &&
          vphone_t8110_board_mmio_write(b, VPHONE_T8110_ANS_ASC0_BASE + 0x8808ULL, 8U, 0ULL), "send HELLO_REPLY");
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_ANS_ASC0_BASE + 0x8830ULL, 8U, &m0) &&
          vphone_t8110_board_mmio_read(b, VPHONE_T8110_ANS_ASC0_BASE + 0x8838ULL, 8U, &m1) &&
          (m0 >> 52) == 8ULL && (m0 & 0x1ULL) == 1ULL, "pop EPMAP0");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_ANS_ASC0_BASE + 0x8800ULL, 8U, m0) &&
          vphone_t8110_board_mmio_write(b, VPHONE_T8110_ANS_ASC0_BASE + 0x8808ULL, 8U, 0ULL), "send EPMAP0_REPLY");
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_ANS_ASC0_BASE + 0x8830ULL, 8U, &m0) &&
          vphone_t8110_board_mmio_read(b, VPHONE_T8110_ANS_ASC0_BASE + 0x8838ULL, 8U, &m1) &&
          (m0 >> 52) == 8ULL && ((m0 >> 51) & 1ULL) == 1ULL && ((m0 >> 32) & 0xffULL) == 1ULL && (m0 & 1ULL) == 1ULL,
          "pop EPMAP1 advertising ep 0x20 (ANS2Endpoint1)");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_ANS_ASC0_BASE + 0x8800ULL, 8U, m0 & ~(1ULL)) &&
          vphone_t8110_board_mmio_write(b, VPHONE_T8110_ANS_ASC0_BASE + 0x8808ULL, 8U, 0ULL), "send EPMAP1_REPLY");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_ANS_ASC0_BASE + 0x8800ULL, 8U, (5ULL << 52) | (0x20ULL << 32) | 2ULL) &&
          vphone_t8110_board_mmio_write(b, VPHONE_T8110_ANS_ASC0_BASE + 0x8808ULL, 8U, 0ULL), "send STARTEP 0x20");
    vphone_t8110_board_stats_t bs = {0};
    vphone_t8110_board_get_stats(b, &bs);
    CHECK(bs.ans_rtkit_ready, "ans_rtkit_ready must be true after EPMAP1");
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_ANS_NVME_BASE + 0x1300ULL, 4U, &mv) && mv == 0xde71ce55ULL,
          "ANS NVMe boot magic +0x1300 == 0xde71ce55");

    /* 4. ANS3 CoastGuard + Linear-SQ NVMe/NVMMU: CAP.MQES=64, Identify, GPT read, R/W, NVRAM NSID 255, file disk. */
    const uint32_t nvme_irq = VPHONE_T8110_IRQ_ANS_NVME; /* 624 */
    CHECK(vphone_t8110_aic2_write(aic, VPHONE_T8110_AIC2_HW_MASK_CLR + (uint64_t)(nvme_irq / 32U) * 4ULL,
                                  1U << (nvme_irq % 32U)), "unmask ANS NVMe #624");
    uint64_t cap_lo = 0ULL, cap_hi = 0ULL;
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_ANS_NVME_BASE + 0x00ULL, 4U, &cap_lo) &&
          vphone_t8110_board_mmio_read(b, VPHONE_T8110_ANS_NVME_BASE + 0x04ULL, 4U, &cap_hi) &&
          (cap_lo & 0xffffULL) == 64ULL, "CAP.MQES must equal 64 (0x40), got %llu", (unsigned long long)(cap_lo & 0xffffULL));
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_ANS_NVME_BASE + 0x08ULL, 4U, &mv) && mv == 0x00010300ULL, "NVMe VS 1.3");

    uint8_t *ram = vphone_t8110_ram_bytes(vphone_t8110_board_ram(b));
    const uint64_t asq_pa = cfg.dram_base + 0x10000ULL;
    const uint64_t acq_pa = cfg.dram_base + 0x20000ULL;
    const uint64_t iosq_pa = cfg.dram_base + 0x30000ULL;
    const uint64_t iocq_pa = cfg.dram_base + 0x40000ULL;
    const uint64_t dma_pa = cfg.dram_base + 0x50000ULL;
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_ANS_NVME_BASE + 0x24ULL, 4U, (64U << 16) | 64U) &&
          vphone_t8110_board_mmio_write(b, VPHONE_T8110_ANS_NVME_BASE + 0x28ULL, 8U, asq_pa) &&
          vphone_t8110_board_mmio_write(b, VPHONE_T8110_ANS_NVME_BASE + 0x30ULL, 8U, acq_pa) &&
          vphone_t8110_board_mmio_write(b, VPHONE_T8110_ANS_NVME_BASE + 0x1200ULL, 8U, iosq_pa) &&
          vphone_t8110_board_mmio_write(b, VPHONE_T8110_ANS_NVME_BASE + 0x1208ULL, 8U, iocq_pa) &&
          vphone_t8110_board_mmio_write(b, VPHONE_T8110_ANS_NVME_BASE + 0x1210ULL, 4U, (64U << 16) | 64U) &&
          vphone_t8110_board_mmio_write(b, VPHONE_T8110_ANS_NVME_BASE + 0x24908ULL, 4U, 1U) &&
          vphone_t8110_board_mmio_write(b, VPHONE_T8110_ANS_NVME_BASE + 0x14ULL, 4U, (6U << 16) | (4U << 20) | 1U),
          "enable NVMe CC.EN=1");
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_ANS_NVME_BASE + 0x1cULL, 4U, &mv) && (mv & 1ULL) == 1ULL,
          "NVMe CSTS.RDY=1");

    /* Admin tag 0: Identify Controller (opc=0x06, cns=1) */
    uint8_t *sqe = ram + (asq_pa - cfg.dram_base);
    memset(sqe, 0, 64);
    h27_put_le32(sqe + 0, 0x06U | (0U << 16));
    h27_put_le64(sqe + 24, dma_pa);
    h27_put_le32(sqe + 40, 1U);
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_ANS_NVME_BASE + 0x2490cULL, 4U, 0U), "Linear Admin DB tag 0");
    CHECK(vphone_t8110_aic2_is_pending(aic), "NVMe CQE must assert IRQ #624");
    CHECK(vphone_t8110_aic2_read(aic, VPHONE_T8110_AIC2_IACK_OFFSET, &av) && av == (0x10000U | nvme_irq),
          "IACK NVMe #624");
    uint8_t *id_buf = ram + (dma_pa - cfg.dram_base);
    CHECK(id_buf[0] == 0x6bU && id_buf[1] == 0x10U && memcmp(id_buf + 24, "APPLE SSD AP0128Q", 17) == 0,
          "Identify Controller Apple VID/model mismatch");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_ANS_NVME_BASE + 0x1004ULL, 4U, 1U), "advance ACQ head");
    CHECK(vphone_t8110_aic2_write(aic, VPHONE_T8110_AIC2_HW_MASK_CLR + (uint64_t)(nvme_irq / 32U) * 4ULL,
                                  1U << (nvme_irq % 32U)), "re-unmask NVMe #624");
    CHECK(!vphone_t8110_aic2_is_pending(aic), "NVMe IRQ #624 cleared after ACQ head ACK");

    /* I/O Read default GPT LBA 0 (MBR) & LBA 1 (EFI PART) */
    uint8_t *isqe = ram + (iosq_pa - cfg.dram_base);
    uint8_t *icqe = ram + (iocq_pa - cfg.dram_base);
    memset(isqe, 0, 64);
    h27_put_le32(isqe + 0, 0x02U | (1U << 16));
    h27_put_le32(isqe + 4, 1U); /* nsid 1 */
    h27_put_le64(isqe + 24, dma_pa);
    h27_put_le32(isqe + 40, 0U); /* LBA 0 */
    h27_put_le32(isqe + 48, 0U); /* 1 block */
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_ANS_NVME_BASE + 0x24910ULL, 4U, 0U), "IO Read LBA 0");
    CHECK(id_buf[446 + 4] == 0xeeU && id_buf[510] == 0x55U && id_buf[511] == 0xaaU, "default GPT protective MBR");
    h27_put_le32(isqe + 40, 1U); /* LBA 1 */
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_ANS_NVME_BASE + 0x24910ULL, 4U, 0U), "IO Read LBA 1");
    CHECK(memcmp(id_buf, "EFI PART", 8) == 0, "default GPT primary header");

    /* I/O Write + Readback on LBA 10, plus NSID 255 NVRAM Write/Readback + OOR LBA 2 rejection */
    memset(id_buf, 0xa5, 4096);
    h27_put_le32(isqe + 0, 0x01U | (2U << 16));
    h27_put_le32(isqe + 4, 1U);
    h27_put_le32(isqe + 40, 10U);
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_ANS_NVME_BASE + 0x24910ULL, 4U, 0U), "IO Write LBA 10");
    memset(id_buf, 0, 4096);
    h27_put_le32(isqe + 0, 0x02U | (3U << 16));
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_ANS_NVME_BASE + 0x24910ULL, 4U, 0U), "IO Readback LBA 10");
    CHECK(id_buf[0] == 0xa5U && id_buf[4095] == 0xa5U, "LBA 10 write/readback mismatch");

    memset(id_buf, 0x5c, 4096);
    h27_put_le32(isqe + 0, 0x01U | (4U << 16));
    h27_put_le32(isqe + 4, 255U); /* NVRAM NSID 255 */
    h27_put_le32(isqe + 40, 1U);
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_ANS_NVME_BASE + 0x24910ULL, 4U, 0U), "NVRAM NSID 255 Write");
    memset(id_buf, 0, 4096);
    h27_put_le32(isqe + 0, 0x02U | (5U << 16));
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_ANS_NVME_BASE + 0x24910ULL, 4U, 0U), "NVRAM NSID 255 Readback");
    CHECK(id_buf[0] == 0x5cU && id_buf[4095] == 0x5cU, "NVRAM NSID 255 readback mismatch");
    h27_put_le32(isqe + 0, 0x02U | (6U << 16));
    h27_put_le32(isqe + 40, 2U); /* OOR for 8 KiB NVRAM */
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_ANS_NVME_BASE + 0x24910ULL, 4U, 0U), "NVRAM OOR LBA 2");
    uint32_t oor_st = (h27_get_le32(icqe + 6 * 16 + 12) >> 17) & 0x7fffU;
    CHECK(oor_st == 0x0080U, "expected NVRAM OOR status 0x80, got 0x%x", oor_st);

    /* File-backed disk attach (RW + readonly write rejection 0x20) */
    char tmp_path[] = "/tmp/vphone_t8110_h27_disk_XXXXXX";
    int tfd = mkstemp(tmp_path);
    CHECK(tfd >= 0, "mkstemp failed");
    CHECK(ftruncate(tfd, 64 * 4096) == 0, "ftruncate tmp disk");
    close(tfd);
    CHECK(vphone_t8110_board_attach_ans_disk_file(b, tmp_path, false, err, sizeof(err)), "attach RW disk: %s", err);
    memset(id_buf, 0x7e, 4096);
    h27_put_le32(isqe + 0, 0x01U | (7U << 16));
    h27_put_le32(isqe + 4, 1U);
    h27_put_le32(isqe + 40, 2U);
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_ANS_NVME_BASE + 0x24910ULL, 4U, 0U), "file disk write");
    CHECK(vphone_t8110_board_attach_ans_disk_file(b, tmp_path, true, err, sizeof(err)), "re-attach RO disk: %s", err);
    memset(id_buf, 0, 4096);
    h27_put_le32(isqe + 0, 0x02U | (8U << 16));
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_ANS_NVME_BASE + 0x24910ULL, 4U, 0U), "RO disk readback");
    CHECK(id_buf[0] == 0x7eU && id_buf[4095] == 0x7eU, "RO disk persisted write mismatch");
    h27_put_le32(isqe + 0, 0x01U | (9U << 16));
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_ANS_NVME_BASE + 0x24910ULL, 4U, 0U), "RO disk write attempt");
    uint32_t ro_st = (h27_get_le32(icqe + 9 * 16 + 12) >> 17) & 0x7fffU;
    CHECK(ro_st == 0x0020U, "expected RO write status 0x20, got 0x%x", ro_st);
    unlink(tmp_path);

    /* 5. AppleS8000AESAccelerator: DPA seeded status (0x3f80/0x3fc0) + DMA AES-CBC round-trip + IRQ #659. */
    const uint32_t aes_irq = VPHONE_T8110_IRQ_AES; /* 659 */
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_ANS_NVME_BASE + 0x100cULL, 4U, 10U), "ack IOCQ");
    CHECK(vphone_t8110_aic2_read(aic, VPHONE_T8110_AIC2_IACK_OFFSET, &av) || true, "drain NVMe irq");
    CHECK(vphone_t8110_aic2_write(aic, VPHONE_T8110_AIC2_HW_MASK_CLR + (uint64_t)(aes_irq / 32U) * 4ULL,
                                  1U << (aes_irq % 32U)), "unmask AES #659");
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_AES_BASE + 0x0cULL, 4U, &mv) && mv == 0x3f80ULL,
          "AES initial DPA-seeded status == 0x3f80, got 0x%llx", (unsigned long long)mv);
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_AES_BASE + 0x08ULL, 4U, 1U) &&
          vphone_t8110_board_mmio_read(b, VPHONE_T8110_AES_BASE + 0x0cULL, 4U, &mv) && mv == 0x3fc0ULL,
          "AES enabled status == 0x3fc0");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_AES_BASE + 0x1cULL, 4U, (1U << 5)), "AES IRQ_EN bit 5");
    const uint64_t aes_pt_pa = cfg.dram_base + 0x60000ULL;
    const uint64_t aes_ct_pa = cfg.dram_base + 0x61000ULL;
    const uint64_t aes_dec_pa = cfg.dram_base + 0x62000ULL;
    const uint64_t aes_flag_pa = cfg.dram_base + 0x63000ULL;
    uint8_t *pt = ram + (aes_pt_pa - cfg.dram_base);
    uint8_t *ct = ram + (aes_ct_pa - cfg.dram_base);
    uint8_t *dec = ram + (aes_dec_pa - cfg.dram_base);
    memcpy(pt, "H27-T8110-AES-OK", 16);
    memset(ct, 0, 16);
    memset(dec, 0, 16);
    /* Encrypt: op=1 KEY(enc), op=2 IV(0), op=5 DATA(16B pt->ct), op=6 FLAG, op=8 COMMIT */
    uint32_t hi_enc = (uint32_t)(((aes_pt_pa >> 32) & 0xfU) | (((aes_ct_pa >> 32) & 0xfU) << 16));
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_AES_BASE + 0x200ULL, 4U, 0x10010001U) &&
          vphone_t8110_board_mmio_write(b, VPHONE_T8110_AES_BASE + 0x200ULL, 4U, 0x20000000U) &&
          vphone_t8110_board_mmio_write(b, VPHONE_T8110_AES_BASE + 0x200ULL, 4U, 0U) &&
          vphone_t8110_board_mmio_write(b, VPHONE_T8110_AES_BASE + 0x200ULL, 4U, 0U) &&
          vphone_t8110_board_mmio_write(b, VPHONE_T8110_AES_BASE + 0x200ULL, 4U, 0U) &&
          vphone_t8110_board_mmio_write(b, VPHONE_T8110_AES_BASE + 0x200ULL, 4U, 0U) &&
          vphone_t8110_board_mmio_write(b, VPHONE_T8110_AES_BASE + 0x200ULL, 4U, 0x50000010U) &&
          vphone_t8110_board_mmio_write(b, VPHONE_T8110_AES_BASE + 0x200ULL, 4U, hi_enc) &&
          vphone_t8110_board_mmio_write(b, VPHONE_T8110_AES_BASE + 0x200ULL, 4U, (uint32_t)aes_pt_pa) &&
          vphone_t8110_board_mmio_write(b, VPHONE_T8110_AES_BASE + 0x200ULL, 4U, (uint32_t)aes_ct_pa) &&
          vphone_t8110_board_mmio_write(b, VPHONE_T8110_AES_BASE + 0x200ULL, 4U, 0x60000000U | (uint32_t)((aes_flag_pa >> 32) & 0xfU) | 0x42U) &&
          vphone_t8110_board_mmio_write(b, VPHONE_T8110_AES_BASE + 0x200ULL, 4U, (uint32_t)aes_flag_pa) &&
          vphone_t8110_board_mmio_write(b, VPHONE_T8110_AES_BASE + 0x200ULL, 4U, 0x88000027U),
          "AES encrypt cmd sequence");
    CHECK(memcmp(ct, pt, 16) != 0, "AES ciphertext must differ from plaintext");
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_AES_BASE + 0x30ULL, 4U, &mv) && mv == 0x27ULL, "AES hw_flag=0x27");
    CHECK(vphone_t8110_aic2_read(aic, VPHONE_T8110_AIC2_IACK_OFFSET, &av) && av == (0x10000U | aes_irq),
          "IACK AES #659");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_AES_BASE + 0x18ULL, 4U, (1U << 5)), "AES IRQ_ST W1C");
    /* Decrypt ct -> dec */
    uint32_t hi_dec = (uint32_t)(((aes_ct_pa >> 32) & 0xfU) | (((aes_dec_pa >> 32) & 0xfU) << 16));
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_AES_BASE + 0x200ULL, 4U, 0x10000001U) &&
          vphone_t8110_board_mmio_write(b, VPHONE_T8110_AES_BASE + 0x200ULL, 4U, 0x20000000U) &&
          vphone_t8110_board_mmio_write(b, VPHONE_T8110_AES_BASE + 0x200ULL, 4U, 0U) &&
          vphone_t8110_board_mmio_write(b, VPHONE_T8110_AES_BASE + 0x200ULL, 4U, 0U) &&
          vphone_t8110_board_mmio_write(b, VPHONE_T8110_AES_BASE + 0x200ULL, 4U, 0U) &&
          vphone_t8110_board_mmio_write(b, VPHONE_T8110_AES_BASE + 0x200ULL, 4U, 0U) &&
          vphone_t8110_board_mmio_write(b, VPHONE_T8110_AES_BASE + 0x200ULL, 4U, 0x50000010U) &&
          vphone_t8110_board_mmio_write(b, VPHONE_T8110_AES_BASE + 0x200ULL, 4U, hi_dec) &&
          vphone_t8110_board_mmio_write(b, VPHONE_T8110_AES_BASE + 0x200ULL, 4U, (uint32_t)aes_ct_pa) &&
          vphone_t8110_board_mmio_write(b, VPHONE_T8110_AES_BASE + 0x200ULL, 4U, (uint32_t)aes_dec_pa),
          "AES decrypt cmd sequence");
    CHECK(memcmp(dec, pt, 16) == 0, "AES decrypt round-trip mismatch");

    /* 6. Disjoint media apertures (rISP_ISPVERSION=0x000c0000) & generic DART +0x600 remap (display DART stays strict). */
    CHECK(vphone_t8110_board_classify_mmio(0x22b800000ULL, 4U, &off) == VPHONE_T8110_MMIO_MEDIA, "classify ISP");
    CHECK(vphone_t8110_board_mmio_read(b, 0x22b800000ULL, 4U, &mv) && mv == 0x000c0000ULL, "ISP rISP_ISPVERSION=0x0c");
    CHECK(vphone_t8110_board_mmio_write(b, 0x269104114ULL, 4U, 0x1234U) &&
          vphone_t8110_board_mmio_read(b, 0x269104114ULL, 4U, &mv) && mv == 0x1234ULL, "AVD upper media rw");
    CHECK(vphone_t8110_board_mmio_write(b, 0x26d008704ULL, 4U, 0x11223344U) &&
          vphone_t8110_board_mmio_read(b, 0x26d008704ULL, 4U, &mv) && mv == 0x11223344ULL, "dart-apr +0x704 remap rw");
    CHECK(!vphone_t8110_board_mmio_write(b, VPHONE_T8110_DART_DCP_BASE + 0x600ULL, 4U, 1U),
          "strict display DART-DCP must reject +0x600 remap write");

    vphone_t8110_board_destroy(b);
    printf("[PASS] Test 8: H27 SPMI gen2 (parity+IRQ #365), SARTv3 throttles, ANS2 RTKit v12, Linear-SQ NVMe/NVRAM/file disk, S8000 AES-CBC (#659) & media/ISP\n");
}

/* Match the EL1 diagnostic's four-entry admin CQ. It requests four
 * submission queues and two completion queues, both encoded from zero.
 * The native board has one I/O pair, so Get must agree with Set's DW0. */
static void test9_ans_queue_negotiation(void) {
    vphone_t8110_board_config_t cfg = {0};
    cfg.dram_base = VPHONE_T8110_DRAM_BASE;
    cfg.dram_size = 4ULL << 20;
    cfg.headless_cpu_sink = true;
    char err[256] = "";
    vphone_t8110_board_t *b = vphone_t8110_board_create(&cfg, err, sizeof(err));
    CHECK(b != NULL, "Test 9 board_create failed: %s", err);
    uint8_t *sq = vphone_t8110_ram_bytes(vphone_t8110_board_ram(b));
    uint8_t *cq = sq + 0x1000U;
    const uint64_t bar = VPHONE_T8110_ANS_NVME_BASE;
    CHECK(vphone_t8110_board_mmio_write(b, bar + 0x24908, 4, 1) &&
          vphone_t8110_board_mmio_write(b, bar + 0x24, 4, 0x00030003) &&
          vphone_t8110_board_mmio_write(b, bar + 0x28, 8, cfg.dram_base) &&
          vphone_t8110_board_mmio_write(b, bar + 0x30, 8, cfg.dram_base + 0x1000) &&
          vphone_t8110_board_mmio_write(b, bar + 0x14, 4, 0x00460001), "enable ANS admin queue");

    /* Round-trip a second feature before the wrap to ensure that the
     * one-pair result is specific to Number of Queues. */
    const uint32_t features[] = {7, 6, 7};
    const uint32_t requests[] = {0x00010003, 1, 0};
    const uint32_t allocated[] = {0, 1, 0};
    for (uint32_t i = 0; i < 6; i++) {
        const uint32_t slot = i % 4U;
        uint8_t *cmd = sq + slot * 64U;
        memset(cmd, 0, 64);
        h27_put_le32(cmd, ((i & 1U) ? 0x0aU : 0x09U) | (slot << 16));
        h27_put_le32(cmd + 40, features[i / 2]);
        if (!(i & 1U)) h27_put_le32(cmd + 44, requests[i / 2]);
        CHECK(vphone_t8110_board_mmio_write(b, bar + 0x2490c, 4, slot), "submit command %u", i);
        const uint8_t *entry = cq + slot * 16U;
        const uint32_t dw0 = h27_get_le32(entry);
        CHECK(h27_get_le32(entry + 12) == (slot | ((1U - i / 4U) << 16)), "bad CID/status/phase %u", i);
        CHECK(dw0 == ((i & 1U) ? allocated[i / 2] : 0U), "ANS command %u feature %u returned DW0=0x%x",
              i, features[i / 2], dw0);
        CHECK(vphone_t8110_board_mmio_write(b, bar + 0x28118, 4, slot) &&
              vphone_t8110_board_mmio_write(b, bar + 0x1004, 4, (slot + 1U) % 4U), "retire command %u", i);
    }
    vphone_t8110_board_destroy(b);
    printf("[PASS] Test 9: ANS2 Set/Get Number of Queues and write cache across CQ wrap\n");
}

static void ans_send_management(vphone_t8110_board_t *board, uint64_t payload) {
    const uint64_t asc = VPHONE_T8110_ANS_ASC0_BASE;
    CHECK(vphone_t8110_board_mmio_write(board, asc + 0x8800, 8, payload) &&
          vphone_t8110_board_mmio_write(board, asc + 0x8808, 8, 0), "send ANS management message");
}

static void ans_expect_management(vphone_t8110_board_t *board, uint64_t expected) {
    const uint64_t asc = VPHONE_T8110_ANS_ASC0_BASE;
    uint64_t payload = 0, metadata = 0;
    CHECK(vphone_t8110_board_mmio_read(board, asc + 0x8830, 8, &payload) &&
          vphone_t8110_board_mmio_read(board, asc + 0x8838, 8, &metadata) &&
          (metadata & 0xff) == 0 && ((metadata >> 52) & 15) == 1 && payload == expected,
          "expected ANS management 0x%llx, got 0x%llx", (unsigned long long)expected, (unsigned long long)payload);
}

static void ans_start_map(vphone_t8110_board_t *board, bool early_power, unsigned pages) {
    CHECK(vphone_t8110_board_mmio_write(board, VPHONE_T8110_ANS_ASC0_BASE + 0x44, 4, 0x10), "start ANS ASC");
    ans_expect_management(board, (1ULL << 52) | (12ULL << 16) | 11);
    if (early_power) ans_send_management(board, (6ULL << 52) | 0x220);
    if (pages >= 1) {
        ans_send_management(board, (2ULL << 52) | (12ULL << 16) | 12);
        ans_expect_management(board, (8ULL << 52) | 1);
    }
    if (pages >= 2) {
        ans_send_management(board, (8ULL << 52) | 1);
        ans_expect_management(board, (8ULL << 52) | (1ULL << 51) | (1ULL << 32) | 1);
    }
}

static void test10_ans_cancel_pending_power(void) {
    const uint64_t asc = VPHONE_T8110_ANS_ASC0_BASE;
    const uint32_t irq = VPHONE_T8110_IRQ_ANS_ASC_2;
    for (unsigned pages = 0; pages <= 2; pages++) {
        vphone_t8110_board_config_t cfg = {.dram_size = 4ULL << 20, .headless_cpu_sink = true};
        vphone_t8110_board_t *board = vphone_t8110_board_create(&cfg, NULL, 0);
        CHECK(board != NULL, "create ANS power test board");
        vphone_t8110_aic2_t *aic = vphone_t8110_board_aic2(board);
        CHECK(vphone_t8110_aic2_write(aic, 0x14, 1) &&
              vphone_t8110_aic2_write(aic, VPHONE_T8110_AIC2_HW_MASK_CLR + 4 * (irq / 32), 1U << (irq % 32)),
              "unmask ANS receive IRQ");

        /* Withdraw the early request before the last EPMAP reply. The next
         * negotiation must not acknowledge a request from this session. */
        ans_start_map(board, true, pages);
        CHECK(!vphone_t8110_aic2_is_pending(aic), "premature IOP power acknowledgment");
        ans_send_management(board, 6ULL << 52);
        ans_expect_management(board, 7ULL << 52);
        ans_start_map(board, false, 2);
        ans_send_management(board, (8ULL << 52) | (1ULL << 51) | (1ULL << 32));
        uint64_t status = 0;
        CHECK(vphone_t8110_board_mmio_read(board, asc + 0x8114, 4, &status) &&
              (status & (1U << 17)) && !vphone_t8110_aic2_is_pending(aic),
              "stale IOP power acknowledgment after cancellation at page count %u", pages);
        ans_send_management(board, (6ULL << 52) | 0x220);
        CHECK(vphone_t8110_aic2_is_pending(aic), "missing fresh IOP power IRQ");
        ans_expect_management(board, (7ULL << 52) | 0x20);
        CHECK(!vphone_t8110_aic2_is_pending(aic), "duplicate IOP power acknowledgment");
        vphone_t8110_board_destroy(board);
    }
    printf("[PASS] Test 10: ANS RTKit power cancellation before and between map replies\n");
}

static void ans_enable_io_queues(vphone_t8110_board_t *board, uint64_t base, uint32_t mps) {
    const uint64_t bar = VPHONE_T8110_ANS_NVME_BASE;
    CHECK(vphone_t8110_board_mmio_write(board, bar + 0x24, 4, 0x30003) &&
          vphone_t8110_board_mmio_write(board, bar + 0x28, 8, base) &&
          vphone_t8110_board_mmio_write(board, bar + 0x30, 8, base + 0x4000) &&
          vphone_t8110_board_mmio_write(board, bar + 0x1200, 8, base + 0x8000) &&
          vphone_t8110_board_mmio_write(board, bar + 0x1208, 8, base + 0xc000) &&
          vphone_t8110_board_mmio_write(board, bar + 0x1210, 4, 0x30003) &&
          vphone_t8110_board_mmio_write(board, bar + 0x24908, 4, 1) &&
          vphone_t8110_board_mmio_write(board, bar + 0x14, 4, 0x460001 | (mps << 7)), "configure ANS queues");
}

/* Keep the disk attached, but discard queue and interrupt state even when
 * the AP has not yet acknowledged the first completion. Repeat with a
 * split 4 KiB PRP, a split 16 KiB PRP and a single 16 KiB page. */
static void test11_ans_first_read_after_reset(void) {
    const uint64_t base = VPHONE_T8110_DRAM_BASE;
    const uint64_t bar = VPHONE_T8110_ANS_NVME_BASE;
    const uint32_t irq = VPHONE_T8110_IRQ_ANS_NVME;
    vphone_t8110_board_config_t cfg = {.dram_base = base, .dram_size = 4ULL << 20, .headless_cpu_sink = true};
    vphone_t8110_board_t *board = vphone_t8110_board_create(&cfg, NULL, 0);
    CHECK(board != NULL, "create ANS restart board");
    uint8_t media[8192];
    for (size_t i = 0; i < sizeof(media); i++) media[i] = (uint8_t)(i ^ (i >> 8));
    CHECK(vphone_t8110_board_attach_ans_disk_memory(board, media, sizeof(media), true), "attach ANS restart disk");
    vphone_t8110_aic2_t *aic = vphone_t8110_board_aic2(board);
    uint8_t *ram = vphone_t8110_ram_bytes(vphone_t8110_board_ram(board));
    for (unsigned pass = 0; pass < 3; pass++) {
        ans_start_map(board, true, 2);
        ans_send_management(board, (8ULL << 52) | (1ULL << 51) | (1ULL << 32));
        ans_expect_management(board, (7ULL << 52) | 0x20);
        CHECK(vphone_t8110_aic2_write(aic, 0x14, 1) &&
              vphone_t8110_aic2_write(aic, VPHONE_T8110_AIC2_HW_MASK_CLR + 4 * (irq / 32), 1U << (irq % 32)),
              "unmask ANS completion IRQ");
        const uint32_t mps = pass == 0 ? 0 : 2;
        const bool masked = pass == 1;
        ans_enable_io_queues(board, base, mps);
        if (masked) CHECK(vphone_t8110_board_mmio_write(board, bar + 0x0c, 4, 1), "mask ANS interrupt");

        const unsigned first = pass == 1 ? 0x13000 : 0x10000;
        const unsigned second = pass == 2 ? first + 4096 : 0x18000;
        uint8_t *cmd = ram + 0x8000;
        memset(cmd, 0, 64);
        h27_put_le32(cmd, 0x02);
        h27_put_le32(cmd + 4, 1);
        h27_put_le64(cmd + 24, base + first);
        if (pass != 2) h27_put_le64(cmd + 32, base + second);
        h27_put_le32(cmd + 48, 1); /* two 4 KiB blocks */
        memset(ram + 0xc000, 0, 64);
        memset(ram + 0x10000, 0xa5, 0xc000);
        CHECK(vphone_t8110_board_mmio_write(board, bar + 0x24910, 4, 0), "submit ANS first read");
        CHECK(h27_get_le32(ram + 0xc00c) == 0x10000 && vphone_t8110_aic2_is_pending(aic) != masked,
              "wrong ANS first completion at pass %u", pass);
        CHECK(!memcmp(ram + first, media, 4096) && !memcmp(ram + second, media + 4096, 4096),
              "ANS first read data mismatch at pass %u", pass);
        CHECK(vphone_t8110_board_cold_reset(board, NULL) == 0, "ANS cold reset");
        vphone_t8110_board_stats_t stats;
        vphone_t8110_board_get_stats(board, &stats);
        uint64_t ready = 0, mask = 0;
        CHECK(vphone_t8110_board_mmio_read(board, bar + 0x1c, 4, &ready) && ready == 0 &&
              vphone_t8110_board_mmio_read(board, bar + 0x0c, 4, &mask) && mask == 0 &&
              !vphone_t8110_aic2_is_pending(aic) && !stats.ans_rtkit_ready,
              "stale ANS state across cold reset at pass %u", pass);
        memset(ram + first, 0xa5, 4096);
        CHECK(vphone_t8110_board_mmio_write(board, bar + 0x24910, 4, 0), "doorbell after ANS reset");
        vphone_t8110_board_get_stats(board, &stats);
        CHECK(stats.ans_nvme_reads == pass + 1 && stats.ans_nvme_writes == 0 && ram[first] == 0xa5,
              "stale ANS queue issued DMA after reset");
    }
    vphone_t8110_board_destroy(board);
    printf("[PASS] Test 11: ANS cold reset at first CQE, IRQ mask, 4/16 KiB PRP layouts and media retention\n");
}

static void test12_ans_namespaces_after_reset(void) {
    vphone_t8110_board_config_t cfg = {.dram_base = VPHONE_T8110_DRAM_BASE, .dram_size = 4ULL << 20, .headless_cpu_sink = true};
    vphone_t8110_board_t *board = vphone_t8110_board_create(&cfg, NULL, 0);
    CHECK(board != NULL, "create ANS namespace board");
    CHECK(vphone_t8110_board_attach_ans_disk_memory(board, NULL, 8192, true), "attach read-only NSID 1");
    uint8_t *ram = vphone_t8110_ram_bytes(vphone_t8110_board_ram(board));
    uint8_t *cmd = ram + 0x8000;
    uint8_t *payload = ram + 0x10000;
    /* Write a marker to NSID 255, read it after reset, then expect NSID 1 to reject a write. */
    for (unsigned pass = 0; pass < 3; pass++) {
        ans_enable_io_queues(board, cfg.dram_base, 0);
        memset(cmd, 0, 64);
        memset(ram + 0xc000, 0, 64);
        memset(payload, pass == 1 ? 0 : 0x39, 4096);
        h27_put_le32(cmd, pass == 1 ? 0x02 : 0x01);
        h27_put_le32(cmd + 4, pass == 2 ? 1 : 255);
        h27_put_le64(cmd + 24, cfg.dram_base + 0x10000);
        CHECK(vphone_t8110_board_mmio_write(board, VPHONE_T8110_ANS_NVME_BASE + 0x24910, 4, 0),
              "submit namespace command");
        const uint32_t status = pass == 2 ? 0x20U : 0U;
        CHECK(h27_get_le32(ram + 0xc00c) == ((status * 2U + 1U) << 16), "bad NS completion %u", pass);
        if (pass == 1) {
            for (size_t i = 0; i < 4096; i++) CHECK(payload[i] == 0x39, "lost NVRAM byte %zu", i);
        }
        CHECK(vphone_t8110_board_cold_reset(board, NULL) == 0, "reset ANS namespace board");
    }
    vphone_t8110_board_stats_t stats;
    vphone_t8110_board_get_stats(board, &stats);
    CHECK(stats.ans_nvme_cmds == 3 && stats.ans_nvme_reads == 1 && stats.ans_nvme_writes == 1,
          "incorrect cumulative namespace counters");
    vphone_t8110_board_destroy(board);
    printf("[PASS] Test 12: ANS reset preserves emulated NVRAM and read-only disk attachment\n");
}

static void test13_ans_repeat_iop_power(void) {
    const uint64_t asc = VPHONE_T8110_ANS_ASC0_BASE;
    const uint32_t irq = VPHONE_T8110_IRQ_ANS_ASC_2;
    const uint64_t power = 6ULL << 52, ack = (7ULL << 52) | 0x20;
    for (unsigned early = 0; early <= 1; early++) {
        for (unsigned pages = 0; pages <= 2; pages++) {
            vphone_t8110_board_config_t cfg = {.dram_size = 4ULL << 20, .headless_cpu_sink = true};
            vphone_t8110_board_t *board = vphone_t8110_board_create(&cfg, NULL, 0);
            CHECK(board, "create ANS repeat request board");
            vphone_t8110_aic2_t *aic = vphone_t8110_board_aic2(board);
            CHECK(vphone_t8110_aic2_write(aic, 0x14, 1) &&
                  vphone_t8110_aic2_write(aic, VPHONE_T8110_AIC2_HW_MASK_CLR + 4 * (irq / 32), 1U << (irq % 32)),
                  "unmask ANS receive IRQ");
            ans_start_map(board, early != 0, pages);
            ans_send_management(board, power | 0x20);
            bool deferred = early || pages == 0;
            if (!deferred) ans_expect_management(board, ack);
            CHECK(!vphone_t8110_aic2_is_pending(aic),
                  "early=%u pages=%u unexpected power IRQ during EPMAP", early, pages);
            if (pages == 0) {
                ans_send_management(board, (2ULL << 52) | (12ULL << 16) | 12);
                ans_expect_management(board, (8ULL << 52) | 1);
            }
            if (pages < 2) {
                ans_send_management(board, (8ULL << 52) | 1);
                ans_expect_management(board, (8ULL << 52) | (1ULL << 51) | (1ULL << 32) | 1);
            }
            ans_send_management(board, (8ULL << 52) | (1ULL << 51) | (1ULL << 32));
            if (deferred) {
                CHECK(vphone_t8110_aic2_is_pending(aic), "missing deferred power IRQ");
                ans_expect_management(board, ack);
            }
            uint64_t status = 0;
            CHECK(vphone_t8110_board_mmio_read(board, asc + 0x8114, 4, &status) && (status & (1U << 17)) &&
                  !vphone_t8110_aic2_is_pending(aic), "duplicate power reply");
            ans_send_management(board, power | 0x220);
            ans_expect_management(board, ack);
            vphone_t8110_board_destroy(board);
        }
    }
    printf("[PASS] Test 13: ANS IOP power requests before and during both map pages\n");
}

static void ans_expect_service(vphone_t8110_board_t *board, unsigned version, bool mapped,
                               unsigned iop, unsigned ap, bool started) {
    vphone_t8110_board_stats_t s = {0};
    vphone_t8110_board_get_stats(board, &s);
    CHECK(s.ans_rtkit_version == version && s.ans_rtkit_ready == mapped &&
          s.ans_iop_power == iop && s.ans_ap_power == ap && s.ans_endpoint1_started == started,
          "ANS service expected v%u map=%d IOP=%u AP=%u EP=%d, got v%u map=%d IOP=%u AP=%u EP=%d",
          version, mapped, iop, ap, started, s.ans_rtkit_version, s.ans_rtkit_ready,
          s.ans_iop_power, s.ans_ap_power, s.ans_endpoint1_started);
}

static void test14_ans_power_lifetime(void) {
    const uint64_t ap = 11ULL << 52;
    const uint64_t start = (5ULL << 52) | (0x20ULL << 32) | 2;
    vphone_t8110_board_config_t cfg = {.dram_size = 4ULL << 20, .headless_cpu_sink = true};
    vphone_t8110_board_t *board = vphone_t8110_board_create(&cfg, NULL, 0);
    CHECK(board != NULL, "create ANS power cycle board");
    ans_expect_service(board, 0, false, 0, 0, false);
    for (unsigned pass = 0; pass < 4; pass++) {
        const bool ap_first = (pass & 1) != 0;
        ans_start_map(board, true, 2);
        ans_expect_service(board, 12, false, 0, 0, false);
        ans_send_management(board, (8ULL << 52) | (1ULL << 51) | (1ULL << 32));
        ans_expect_management(board, (7ULL << 52) | 0x20);
        ans_expect_service(board, 12, true, 0x20, 0, false);
        ans_send_management(board, ap_first ? ap | 0x20 : start);
        if (ap_first) ans_expect_management(board, ap | 0x20);
        ans_expect_service(board, 12, true, 0x20, ap_first ? 0x20 : 0, !ap_first);
        ans_send_management(board, ap_first ? start : ap | 0x20);
        if (!ap_first) ans_expect_management(board, ap | 0x20);
        ans_expect_service(board, 12, true, 0x20, 0x20, true);

        ans_send_management(board, ap);
        ans_expect_management(board, ap);
        ans_expect_service(board, 12, true, 0x20, 0, true);
        ans_send_management(board, ap | 0x20);
        ans_expect_management(board, ap | 0x20);
        ans_expect_service(board, 12, true, 0x20, 0x20, true);
        if (pass < 2) {
            ans_send_management(board, 6ULL << 52);
            ans_expect_management(board, 7ULL << 52);
        } else {
            CHECK(vphone_t8110_board_mmio_write(board, VPHONE_T8110_ANS_ASC0_BASE + 0x44, 4, 0),
                  "stop ANS ASC");
        }
        ans_expect_service(board, 0, false, 0, 0, false);
    }
    vphone_t8110_board_destroy(board);
    printf("[PASS] Test 14: ANS2 power and endpoint lifetime across IOP and ASC restarts\n");
}

static void ans_check_status(vphone_t8110_board_t *board, uint64_t offset, uint32_t expected) {
    for (unsigned i = 0; i < 3; i++) {
        uint64_t value = 0;
        CHECK(vphone_t8110_board_mmio_read(board, VPHONE_T8110_ANS_NVME_BASE + offset, 4, &value) &&
              value == expected, "ANS register 0x%llx poll %u expected 0x%x, got 0x%llx",
              (unsigned long long)offset, i, expected, (unsigned long long)value);
    }
}

static void ans_start_stepped(vphone_t8110_board_t *board, bool ap_first) {
    const uint64_t ap = (11ULL << 52) | 0x20;
    const uint64_t start = (5ULL << 52) | (0x20ULL << 32) | 2;
    ans_check_status(board, 0x1300, 0);
    CHECK(!vphone_t8110_board_advance_ans(board), "ANS stepped before HELLO");
    ans_start_map(board, true, 2);
    ans_send_management(board, (8ULL << 52) | (1ULL << 51) | (1ULL << 32));
    ans_expect_management(board, (7ULL << 52) | 0x20);
    ans_send_management(board, ap_first ? ap : start);
    if (ap_first) ans_expect_management(board, ap);
    ans_check_status(board, 0x1300, 0);
    CHECK(!vphone_t8110_board_advance_ans(board), "ANS stepped before service readiness");
    ans_send_management(board, ap_first ? start : ap);
    if (!ap_first) ans_expect_management(board, ap);
}

static void ans_wait_steps(vphone_t8110_board_t *board, uint64_t reg, unsigned count, uint32_t ready) {
    for (unsigned i = 0; i < count; i++) {
        ans_check_status(board, reg, 0);
        CHECK(vphone_t8110_board_advance_ans(board), "ANS lost step %u", i);
    }
    ans_check_status(board, reg, ready);
    CHECK(!vphone_t8110_board_advance_ans(board), "ANS consumed an idle step");
}

static void test15_ans_steps(void) {
    const uint64_t bar = VPHONE_T8110_ANS_NVME_BASE, base = VPHONE_T8110_DRAM_BASE;
    const uint32_t irq = VPHONE_T8110_IRQ_ANS_NVME;
    vphone_t8110_board_config_t cfg = {
        .dram_size = 4ULL << 20, .headless_cpu_sink = true,
        .ans_timing = {.enabled = true, .boot_steps = 2, .enable_steps = 3, .first_read_steps = 4}
    };
    vphone_t8110_board_t *b = vphone_t8110_board_create(&cfg, NULL, 0);
    CHECK(b != NULL, "create stepped ANS board");
    vphone_t8110_aic2_t *aic = vphone_t8110_board_aic2(b);
    uint8_t *ram = vphone_t8110_ram_bytes(vphone_t8110_board_ram(b));
    uint8_t media[8192], untouched[8192];
    memset(untouched, 0xa5, sizeof(untouched));
    for (size_t i = 0; i < sizeof(media); i++) media[i] = (uint8_t)(i + (i >> 8));
    CHECK(vphone_t8110_board_attach_ans_disk_memory(b, media, sizeof(media), true), "attach stepped test disk");
    for (unsigned masked = 0; masked < 2; masked++) {
        ans_start_stepped(b, masked != 0);
        ans_wait_steps(b, 0x1300, 2, 0xde71ce55U);
        CHECK(vphone_t8110_aic2_write(aic, 0x14, 1) &&
              vphone_t8110_aic2_write(aic, VPHONE_T8110_AIC2_HW_MASK_CLR + 4 * (irq / 32), 1U << (irq % 32)),
              "unmask ANS completion line");
        ans_enable_io_queues(b, base, 0);
        CHECK(!vphone_t8110_board_mmio_write(b, bar + 0x2490c, 4, 0) &&
              !vphone_t8110_board_mmio_write(b, bar + 0x24910, 4, 0), "submission before CSTS.RDY");
        ans_wait_steps(b, 0x1c, 3, 1);
        if (masked) CHECK(vphone_t8110_board_mmio_write(b, bar + 0x0c, 4, 1), "mask first read");
        uint8_t *sq = ram + 0x8000, *cq = ram + 0xc000, *payload = ram + 0x10000;
        memset(sq, 0, 64);
        h27_put_le32(sq, 2);
        h27_put_le32(sq + 4, 1);
        h27_put_le64(sq + 24, base + 0x10000);
        h27_put_le64(sq + 32, base + 0x11000);
        h27_put_le32(sq + 48, 1);
        memset(cq, 0, 64);
        memset(payload, 0xa5, sizeof(media));
        CHECK(vphone_t8110_board_mmio_write(b, bar + 0x24910, 4, 0), "submit stepped first read");
        CHECK(!vphone_t8110_board_mmio_write(b, bar + 0x24910, 4, 0) &&
              !vphone_t8110_board_mmio_write(b, bar + 0x2490c, 4, 0) &&
              !vphone_t8110_board_mmio_write(b, bar + 0x1208, 8, base + 0x20000),
              "accepted queue changes with a pending first read");
        /* Reusing the SQ slot must not change the accepted command. */
        h27_put_le32(sq + 40, 1);
        for (unsigned i = 0; i < 4; i++) {
            vphone_t8110_board_stats_t stats;
            vphone_t8110_board_get_stats(b, &stats);
            CHECK(stats.ans_nvme_reads == 2 * masked && !vphone_t8110_aic2_is_pending(aic) &&
                  !memcmp(cq, (uint8_t[64]){0}, 64) && !memcmp(payload, untouched, sizeof(untouched)),
                  "early ANS read, DMA, CQE or IRQ at step %u", i);
            ans_check_status(b, 0x1c, 1);
            CHECK(vphone_t8110_board_advance_ans(b), "missing ANS read step %u", i);
        }
        CHECK(!memcmp(payload, media, sizeof(media)) && h27_get_le32(cq + 12) == 0x10000 &&
              vphone_t8110_aic2_is_pending(aic) != masked, "wrong first ANS read completion");
        if (masked) CHECK(vphone_t8110_board_mmio_write(b, bar + 0x10, 4, 1) &&
                          vphone_t8110_aic2_is_pending(aic), "missing unmasked ANS read IRQ");
        CHECK(vphone_t8110_board_mmio_write(b, bar + 0x28118, 4, 0) &&
              vphone_t8110_board_mmio_write(b, bar + 0x100c, 4, 1), "retire first read");
        h27_put_le32(sq + 48, 0);
        CHECK(vphone_t8110_board_mmio_write(b, bar + 0x24910, 4, 0) &&
              h27_get_le32(cq + 28) == 0x10000 && !memcmp(payload, media + 4096, 4096) &&
              !vphone_t8110_board_advance_ans(b), "second read should be synchronous");
        CHECK(vphone_t8110_board_cold_reset(b, NULL) == 0, "reset stepped controller");
    }
    vphone_t8110_board_destroy(b);
    printf("[PASS] Test 15: ANS2 2/3/4 steps, both power orders, frozen first command and masked IRQ\n");
}

static void ans_submit_page(vphone_t8110_board_t *b, uint8_t *ram, unsigned offset, unsigned lba) {
    uint8_t *sq = ram + offset + 0x8000;
    memset(sq, 0, 64);
    h27_put_le32(sq, 2);
    h27_put_le32(sq + 4, 1);
    h27_put_le64(sq + 24, VPHONE_T8110_DRAM_BASE + offset + 0x10000);
    h27_put_le32(sq + 40, lba);
    memset(ram + offset + 0xc000, 0, 64);
    memset(ram + offset + 0x10000, 0xa5, 4096);
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_ANS_NVME_BASE + 0x24910, 4, 0), "submit ANS page");
}

/* Interrupt boot after 0..1 steps, enable after 0..2 and the first
 * read after 0..4. The last point already has a live, unclaimed IRQ. */
static void test16_ans_step_recovery(void) {
    enum { disable, ap_off, iop_off, asc_stop, cold };
    const uint64_t bar = VPHONE_T8110_ANS_NVME_BASE, base = VPHONE_T8110_DRAM_BASE;
    const uint32_t irq = VPHONE_T8110_IRQ_ANS_NVME;
    vphone_t8110_board_config_t cfg = {
        .dram_size = 4ULL << 20, .headless_cpu_sink = true,
        .ans_timing = {.enabled = true, .boot_steps = 2, .enable_steps = 3, .first_read_steps = 4}
    };
    vphone_t8110_board_t *b = vphone_t8110_board_create(&cfg, NULL, 0);
    CHECK(b != NULL, "create ANS recovery board");
    vphone_t8110_aic2_t *aic = vphone_t8110_board_aic2(b);
    uint8_t *ram = vphone_t8110_ram_bytes(vphone_t8110_board_ram(b));
    uint8_t media[8192], sentinel[4096];
    memset(media, 0x53, 4096);
    memset(media + 4096, 0x71, 4096);
    memset(sentinel, 0xa5, 4096);
    CHECK(vphone_t8110_board_attach_ans_disk_memory(b, media, sizeof(media), true) &&
          vphone_t8110_aic2_write(aic, 0x14, 1) &&
          vphone_t8110_aic2_write(aic, VPHONE_T8110_AIC2_HW_MASK_CLR + 4 * (irq / 32), 1U << (irq % 32)),
          "configure ANS recovery disk and IRQ");
    unsigned reads = 0;
    for (unsigned stop = disable; stop <= cold; stop++) {
        for (unsigned elapsed = stop == disable ? 2 : 0; elapsed <= 9; elapsed++) {
            ans_start_stepped(b, false);
            memset(ram + 0xc000, 0, 64);
            memcpy(ram + 0x10000, sentinel, 4096);
            for (unsigned i = 0; i <= elapsed; i++) {
                if (i == 2) ans_enable_io_queues(b, base, 0);
                if (i == 5) ans_submit_page(b, ram, 0, 0);
                if (i < elapsed) CHECK(vphone_t8110_board_advance_ans(b), "lost step %u before reset", i);
            }
            bool complete = elapsed == 9;
            reads += complete;
            CHECK(vphone_t8110_aic2_is_pending(aic) == complete, "IRQ at transition %u step %u", stop, elapsed);
            switch (stop) {
            case disable:
                CHECK(vphone_t8110_board_mmio_write(b, bar + 0x14, 4, 0), "disable ANS controller");
                break;
            case ap_off:
                ans_send_management(b, 11ULL << 52);
                ans_expect_management(b, 11ULL << 52);
                break;
            case iop_off:
                ans_send_management(b, 6ULL << 52);
                ans_expect_management(b, 7ULL << 52);
                break;
            case asc_stop:
                CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_ANS_ASC0_BASE + 0x44, 4, 0), "stop ANS ASC");
                break;
            case cold:
                CHECK(vphone_t8110_board_cold_reset(b, NULL) == 0, "cold reset ANS controller");
                break;
            }
            ans_check_status(b, 0x1c, 0);
            CHECK(!vphone_t8110_board_advance_ans(b) && !vphone_t8110_aic2_is_pending(aic),
                  "stale ANS work or IRQ after transition %u step %u", stop, elapsed);
            if (stop == ap_off) {
                ans_check_status(b, 0x1300, 0);
                ans_send_management(b, (11ULL << 52) | 0x20);
                ans_expect_management(b, (11ULL << 52) | 0x20);
            } else if (stop != disable) {
                ans_start_stepped(b, true);
            }
            ans_wait_steps(b, 0x1300, stop == disable ? 0 : 2, 0xde71ce55U);
            ans_enable_io_queues(b, base + 0x20000, 0);
            ans_wait_steps(b, 0x1c, 3, 1);
            ans_submit_page(b, ram, 0x20000, 1);
            for (unsigned i = 0; i < 4; i++) {
                CHECK(!vphone_t8110_aic2_is_pending(aic) && h27_get_le32(ram + 0x2c00c) == 0 &&
                      !memcmp(ram + 0x30000, sentinel, 4096) && vphone_t8110_board_advance_ans(b),
                      "unexpected ANS recovery step %u", i);
            }
            vphone_t8110_board_stats_t stats;
            vphone_t8110_board_get_stats(b, &stats);
            reads++;
            CHECK(stats.ans_nvme_reads == reads && stats.ans_nvme_writes == 0 &&
                  !memcmp(ram + 0x10000, complete ? media : sentinel, 4096) &&
                  h27_get_le32(ram + 0xc00c) == (complete ? 0x10000U : 0) &&
                  !memcmp(ram + 0x30000, media + 4096, 4096) && h27_get_le32(ram + 0x2c00c) == 0x10000 &&
                  vphone_t8110_aic2_is_pending(aic) && !vphone_t8110_board_advance_ans(b),
                  "incorrect recovery after transition %u step %u", stop, elapsed);
            CHECK(vphone_t8110_board_cold_reset(b, NULL) == 0, "reset between recovery cases");
        }
    }
    vphone_t8110_board_destroy(b);
    printf("[PASS] Test 16: 48 ANS2 restarts through boot, enable and the first completion\n");
}

/* ==================== Test 17: H29 Stability Peripherals (PTD/SPI3/apcie/SMC/SEP) & Live DCP Worker ==================== */

static void test17_h29_ptd_spi3_apcie_smc_sep_and_live_dcp(const char *hv_exe) {
    vphone_t8110_board_config_t cfg = {
        .dram_base = VPHONE_T8110_DRAM_BASE,
        .dram_size = 2U * 1024U * 1024U,
        .display_width = 64U,
        .display_height = 64U,
        .headless_cpu_sink = true,
        .spawn_workers = false,
        .enable_ap_sysregs = true,
    };
    char err[256] = "";
    vphone_t8110_board_t *b = vphone_t8110_board_create(&cfg, err, sizeof(err));
    CHECK(b != NULL, "Test 17 board_create failed: %s", err);
    vphone_t8110_aic2_t *aic = vphone_t8110_board_aic2(b);
    CHECK(vphone_t8110_aic2_write(aic, 0x14ULL, 1U), "enable AIC2");
    uint64_t off = 0ULL, mv = 0ULL;
    uint32_t av = 0U;

    /* 1. PMGR PTD shared space: PMP-STATUS slot 1 ready, SOC-DEV-PS-REQ (152..159) -> SOC-DEV-PS-ACK (160..167). */
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_PMGR_PTD_BASE + 16ULL, 8U, &mv) && mv == 1ULL,
          "PTD PMP-STATUS slot 1 word 0 expected 1, got 0x%llx", (unsigned long long)mv);
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_PMGR_PTD_BASE + 24ULL, 8U, &mv) && mv == 3ULL,
          "PTD PMP-STATUS slot 1 word 1 expected 3 (valid|new), got 0x%llx", (unsigned long long)mv);
    const uint64_t ptd_req_val = 0x1122334455667788ULL;
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_PMGR_PTD_BASE + 0x10000ULL + 152ULL * 8ULL, 8U, ptd_req_val),
          "PTD write SOC-DEV-PS-REQ slot 152");
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_PMGR_PTD_BASE + 160ULL * 16ULL, 8U, &mv) && mv == ptd_req_val,
          "PTD SOC-DEV-PS-ACK slot 160 mirrored value mismatch: 0x%llx", (unsigned long long)mv);
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_PMGR_PTD_BASE + 160ULL * 16ULL + 8ULL, 8U, &mv) && mv == 3ULL,
          "PTD SOC-DEV-PS-ACK slot 160 valid|new");

    /* 2. SPI3 (0x23510c000): TX FIFO pushes RX byte (idle MISO 0xff), IRQ #651 asserted & cleared on W1C. */
    const uint32_t spi3_irq = 651U;
    CHECK(vphone_t8110_board_classify_mmio(VPHONE_T8110_SPI3_BASE, 4U, &off) == VPHONE_T8110_MMIO_SPI,
          "classify SPI3");
    CHECK(vphone_t8110_aic2_write(aic, VPHONE_T8110_AIC2_HW_MASK_CLR + (uint64_t)(spi3_irq / 32U) * 4ULL,
                                  1U << (spi3_irq % 32U)), "unmask SPI3 #651");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_SPI3_BASE + 0x004ULL, 4U, 0x00000020U), "SPI3 cfg");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_SPI3_BASE + 0x010ULL, 4U, 0xaaU), "SPI3 TX byte");
    CHECK(vphone_t8110_aic2_read(aic, VPHONE_T8110_AIC2_IACK_OFFSET, &av) && av == (0x10000U | spi3_irq),
          "expected SPI3 IRQ #651, got 0x%x", av);
    CHECK(vphone_t8110_aic2_write(aic, VPHONE_T8110_AIC2_HW_MASK_CLR + (uint64_t)(spi3_irq / 32U) * 4ULL,
                                  1U << (spi3_irq % 32U)) && vphone_t8110_aic2_is_pending(aic),
          "SPI3 IRQ must remain asserted until status is cleared");
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_SPI3_BASE + 0x10cULL, 4U, &mv) && ((mv >> 24) & 0x1fU) == 1U,
          "SPI3 RX FIFO level expected 1, got 0x%llx", (unsigned long long)mv);
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_SPI3_BASE + 0x020ULL, 4U, &mv) && mv == 0xffULL,
          "SPI3 RX MISO pull-up expected 0xff, got 0x%llx", (unsigned long long)mv);
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_SPI3_BASE + 0x008ULL, 4U, 0xffffffffU), "SPI3 status W1C");
    CHECK(!vphone_t8110_aic2_is_pending(aic) &&
          vphone_t8110_aic2_read(aic, VPHONE_T8110_AIC2_IACK_OFFSET, &av) && av == 0,
          "SPI3 IRQ remained asserted after W1C");

    /* 3. apcie: ECAM RP0 vendor/device ID (Apple 0x106b) + unpopulated ECAM 0xffffffff + dcp0-expert ctrl. */
    CHECK(vphone_t8110_board_classify_mmio(0x610000000ULL, 4U, &off) == VPHONE_T8110_MMIO_APCIE,
          "classify apcie ECAM");
    CHECK(vphone_t8110_board_mmio_read(b, 0x610000000ULL, 4U, &mv) && (mv & 0xffffULL) == 0x106bULL,
          "apcie RP0 vendor ID expected 0x106b, got 0x%llx", (unsigned long long)mv);
    CHECK(vphone_t8110_board_mmio_read(b, 0x610100000ULL, 4U, &mv) && mv == 0xffffffffULL,
          "apcie unpopulated bus 1 ECAM expected 0xffffffff, got 0x%llx", (unsigned long long)mv);
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_DCP_EXPERT_CTRL_BASE + 0x10ULL, 4U, 0x5a5aU) &&
          vphone_t8110_board_mmio_read(b, VPHONE_T8110_DCP_EXPERT_CTRL_BASE + 0x10ULL, 4U, &mv) && mv == 0x5a5aULL,
          "dcp0-expert ctrl rw");

    /* 4. AppleSMC (0x23e400000 + SRAM 0x23fe00000): RTKit v12 boot + ep 0x20 SRAM addr + #KEY & BPCC reads. */
    /* Both peers advertise endpoint 0x20. Leave the ANS2 map open while
     * SMC negotiates, without sending either peer a power request. */
    ans_start_map(b, false, 2);
    const uint32_t smc_i2a_irq = VPHONE_T8110_IRQ_SMC_2; /* 425 = I2A_NONEMPTY */
    CHECK(vphone_t8110_aic2_write(aic, VPHONE_T8110_AIC2_HW_MASK_CLR + (uint64_t)(smc_i2a_irq / 32U) * 4ULL,
                                  1U << (smc_i2a_irq % 32U)), "unmask SMC I2A #425");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_SMC0_BASE + 0x8114ULL, 4U, 0x20001U), "enable SMC I2A");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_SMC0_BASE + 0x44ULL, 4U, 0x10U), "start SMC CPU_CTRL");
    CHECK(vphone_t8110_aic2_read(aic, VPHONE_T8110_AIC2_IACK_OFFSET, &av) && av == (0x10000U | smc_i2a_irq),
          "IACK SMC #425 (got 0x%x)", av);
    uint64_t m0 = 0ULL, m1 = 0ULL;
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_SMC0_BASE + 0x8830ULL, 8U, &m0) &&
          vphone_t8110_board_mmio_read(b, VPHONE_T8110_SMC0_BASE + 0x8838ULL, 8U, &m1) &&
          (m0 >> 52) == 1ULL, "SMC pop HELLO");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_SMC0_BASE + 0x8800ULL, 8U, (2ULL << 52) | (12ULL << 16) | 12ULL) &&
          vphone_t8110_board_mmio_write(b, VPHONE_T8110_SMC0_BASE + 0x8808ULL, 8U, 0ULL), "SMC HELLO_REPLY");
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_SMC0_BASE + 0x8830ULL, 8U, &m0) &&
          vphone_t8110_board_mmio_read(b, VPHONE_T8110_SMC0_BASE + 0x8838ULL, 8U, &m1) &&
          (m0 >> 52) == 8ULL, "SMC pop EPMAP0");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_SMC0_BASE + 0x8800ULL, 8U, m0) &&
          vphone_t8110_board_mmio_write(b, VPHONE_T8110_SMC0_BASE + 0x8808ULL, 8U, 0ULL), "SMC EPMAP0_REPLY");
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_SMC0_BASE + 0x8830ULL, 8U, &m0) &&
          vphone_t8110_board_mmio_read(b, VPHONE_T8110_SMC0_BASE + 0x8838ULL, 8U, &m1) &&
          (m0 >> 52) == 8ULL && ((m0 >> 51) & 1ULL) == 1ULL && (m0 & 1ULL) == 1ULL, "SMC pop EPMAP1 (ep 0x20)");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_SMC0_BASE + 0x8800ULL, 8U, m0 & ~1ULL) &&
          vphone_t8110_board_mmio_write(b, VPHONE_T8110_SMC0_BASE + 0x8808ULL, 8U, 0ULL), "SMC EPMAP1_REPLY");
    ans_send_management(b, (8ULL << 52) | (1ULL << 51) | (1ULL << 32));
    ans_expect_service(b, 12, true, 0, 0, false);
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_ANS_ASC0_BASE + 0x8114, 4, &mv) &&
          (mv & (1U << 17)), "ANS2 unsolicited power reply alongside SMC");
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_SMC0_BASE + 0x8830ULL, 8U, &m0) &&
          vphone_t8110_board_mmio_read(b, VPHONE_T8110_SMC0_BASE + 0x8838ULL, 8U, &m1) &&
          m0 == ((7ULL << 52) | 0x20ULL), "SMC pop IOP_PWR_ACK: 0x%llx", (unsigned long long)m0);
    ans_send_management(b, (6ULL << 52) | 0x220);
    ans_expect_management(b, (7ULL << 52) | 0x20);
    ans_expect_service(b, 12, true, 0x20, 0, false);
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_SMC0_BASE + 0x8800ULL, 8U, (5ULL << 52) | (0x20ULL << 32) | 2ULL) &&
          vphone_t8110_board_mmio_write(b, VPHONE_T8110_SMC0_BASE + 0x8808ULL, 8U, 0ULL), "SMC STARTEP 0x20");
    /* SMC_GET_SRAM_ADDR (0x17) -> returns VPHONE_T8110_SMC_SRAM_BASE */
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_SMC0_BASE + 0x8800ULL, 8U, 0x17ULL) &&
          vphone_t8110_board_mmio_write(b, VPHONE_T8110_SMC0_BASE + 0x8808ULL, 8U, 0x20ULL), "SMC GET_SRAM_ADDR");
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_SMC0_BASE + 0x8830ULL, 8U, &m0) &&
          vphone_t8110_board_mmio_read(b, VPHONE_T8110_SMC0_BASE + 0x8838ULL, 8U, &m1) &&
          m0 == VPHONE_T8110_SMC_SRAM_BASE && (m1 & 0xffULL) == 0x20ULL,
          "SMC SRAM base mismatch: 0x%llx", (unsigned long long)m0);
    /* SMC_READ_KEY 'BPCC' (0x42504343) -> 2 bytes {0x01, 0x01} in reply + SRAM */
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_SMC0_BASE + 0x8800ULL, 8U, (0x42504343ULL << 32) | (3ULL << 8) | 0x10ULL) &&
          vphone_t8110_board_mmio_write(b, VPHONE_T8110_SMC0_BASE + 0x8808ULL, 8U, 0x20ULL), "SMC READ BPCC");
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_SMC0_BASE + 0x8830ULL, 8U, &m0) &&
          vphone_t8110_board_mmio_read(b, VPHONE_T8110_SMC0_BASE + 0x8838ULL, 8U, &m1) &&
          (m0 & 0xffULL) == 0ULL && ((m0 >> 8) & 0xffULL) == 3ULL && ((m0 >> 16) & 0xffULL) == 2ULL &&
          (m0 >> 32) == 0x0101ULL,
          "SMC BPCC reply mismatch: 0x%llx", (unsigned long long)m0);
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_SMC_SRAM_BASE, 4U, &mv) && (mv & 0xffffULL) == 0x0101ULL,
          "SMC SRAM BPCC readback: 0x%llx", (unsigned long long)mv);

    /* 5. AppleSEPManager (0x25e400000): AKF boot handoff (0xfe) -> BOOT_RESUMED (0x6c) + OS_ACTIVE (0x0d) + EP0 RPC. */
    const uint32_t sep_i2a_irq = VPHONE_T8110_IRQ_SEP_2; /* 263 = I2A_NONEMPTY */
    CHECK(vphone_t8110_aic2_write(aic, VPHONE_T8110_AIC2_HW_MASK_CLR + (uint64_t)(sep_i2a_irq / 32U) * 4ULL,
                                  1U << (sep_i2a_irq % 32U)), "unmask SEP I2A #263");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_SEP0_BASE + 0x8800ULL, 8U, 0x00000000000501feULL) &&
          vphone_t8110_board_mmio_write(b, VPHONE_T8110_SEP0_BASE + 0x8808ULL, 8U, 0ULL), "SEP boot handoff");
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_SEP0_BASE + 0x8830ULL, 8U, &m0) &&
          vphone_t8110_board_mmio_read(b, VPHONE_T8110_SEP0_BASE + 0x8838ULL, 8U, &m1) &&
          (m0 & 0xffULL) == 0xffULL && ((m0 >> 16) & 0xffULL) == 0x6cULL,
          "SEP expected BOOT_RESUMED 0x6c, got 0x%llx", (unsigned long long)m0);
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_SEP0_BASE + 0x8830ULL, 8U, &m0) &&
          vphone_t8110_board_mmio_read(b, VPHONE_T8110_SEP0_BASE + 0x8838ULL, 8U, &m1) &&
          (m0 & 0xffULL) == 0x00ULL && ((m0 >> 16) & 0xffULL) == 0x0dULL,
          "SEP expected OS_ACTIVE 0x0d, got 0x%llx", (unsigned long long)m0);
    /* Tagged EP0 ping (op=0x02, tag=7) -> replies op=0x01, tag=7 */
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_SEP0_BASE + 0x8800ULL, 8U, (0x02ULL << 16) | (7ULL << 8)) &&
          vphone_t8110_board_mmio_write(b, VPHONE_T8110_SEP0_BASE + 0x8808ULL, 8U, 0ULL), "SEP EP0 ping");
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_SEP0_BASE + 0x8830ULL, 8U, &m0) &&
          vphone_t8110_board_mmio_read(b, VPHONE_T8110_SEP0_BASE + 0x8838ULL, 8U, &m1) &&
          (m0 & 0xffULL) == 0x00ULL && ((m0 >> 8) & 0xffULL) == 7ULL && ((m0 >> 16) & 0xffULL) == 0x01ULL,
          "SEP EP0 ping reply mismatch: 0x%llx", (unsigned long long)m0);

    vphone_t8110_board_stats_t bs = {0};
    vphone_t8110_board_get_stats(b, &bs);
    CHECK(bs.smc_rtkit_ready && bs.smc_key_ops >= 2ULL,
          "SMC stats expected ready=1 ops>=2, got ready=%d ops=%llu",
          bs.smc_rtkit_ready, (unsigned long long)bs.smc_key_ops);
    CHECK(bs.sep_os_active && bs.sep_msgs >= 2ULL,
          "SEP stats expected alive=1 msgs>=2, got alive=%d msgs=%llu",
          bs.sep_os_active, (unsigned long long)bs.sep_msgs);
    CHECK(bs.unhandled_mmio == 0ULL, "Test 17 unhandled_mmio=%llu (last=0x%llx)",
          (unsigned long long)bs.unhandled_mmio, (unsigned long long)bs.last_unhandled_ipa);
    vphone_t8110_board_destroy(b);

    /* The shared offline input directory must never select a live worker. */
    const char *fw_dir = getenv("T8110_LIVE_DCP_INPUTS");
    bool live_dcp_ok = false;
    if (fw_dir && fw_dir[0] && hv_exe && hv_exe[0]) {
        vphone_t8110_board_config_t dcfg = {
            .dram_base = VPHONE_T8110_DRAM_BASE,
            .dram_size = 4U * 1024U * 1024U,
            .display_width = 1125U,
            .display_height = 2436U,
            .headless_cpu_sink = true,
            .spawn_workers = false,
            .spawn_dcp_live_worker = true,
            .worker_exe = hv_exe,
            .fw_dir = fw_dir,
            .enable_ap_sysregs = true,
        };
        vphone_t8110_board_t *db = vphone_t8110_board_create(&dcfg, err, sizeof(err));
        CHECK(db != NULL, "Test 17 live DCP board_create failed: %s", err);
        CHECK(vphone_t8110_board_mmio_write(db, VPHONE_T8110_PMGR_RMX_ADDR, 4U, 15U) &&
              vphone_t8110_board_mmio_write(db, VPHONE_T8110_PMGR_DISP0_SYS_ADDR, 4U, 15U) &&
              vphone_t8110_board_mmio_write(db, VPHONE_T8110_PMGR_DISP0_FE_ADDR, 4U, 15U) &&
              vphone_t8110_board_mmio_write(db, VPHONE_T8110_PMGR_DISP0_CPU0_ADDR, 4U, 15U),
              "DCP PMGR power chain on");
        CHECK(vphone_t8110_board_mmio_write(db, VPHONE_T8110_DCP0_BASE + 0x8114ULL, 4U, 0x20001U), "DCP enable I2A");
        CHECK(vphone_t8110_board_mmio_write(db, VPHONE_T8110_DCP0_BASE + 0x44ULL, 4U, 0x10U), "DCP start CPU_CTRL");
        CHECK(vphone_t8110_board_mmio_read(db, VPHONE_T8110_DCP0_BASE + 0x8830ULL, 8U, &m0) &&
              vphone_t8110_board_mmio_read(db, VPHONE_T8110_DCP0_BASE + 0x8838ULL, 8U, &m1) &&
              (m0 >> 52) == 1ULL, "live DCP HELLO: m0=0x%llx", (unsigned long long)m0);
        CHECK(vphone_t8110_board_mmio_write(db, VPHONE_T8110_DCP0_BASE + 0x8800ULL, 8U, (2ULL << 52) | (12ULL << 16) | 12ULL) &&
              vphone_t8110_board_mmio_write(db, VPHONE_T8110_DCP0_BASE + 0x8808ULL, 8U, 0ULL), "live DCP HELLO_REPLY");
        CHECK(vphone_t8110_board_mmio_read(db, VPHONE_T8110_DCP0_BASE + 0x8830ULL, 8U, &m0) &&
              vphone_t8110_board_mmio_read(db, VPHONE_T8110_DCP0_BASE + 0x8838ULL, 8U, &m1) &&
              (m0 >> 52) == 8ULL, "live DCP EPMAP0: m0=0x%llx", (unsigned long long)m0);
        CHECK(vphone_t8110_board_mmio_write(db, VPHONE_T8110_DCP0_BASE + 0x8800ULL, 8U, m0) &&
              vphone_t8110_board_mmio_write(db, VPHONE_T8110_DCP0_BASE + 0x8808ULL, 8U, 0ULL), "live DCP EPMAP0_REPLY");
        CHECK(vphone_t8110_board_mmio_read(db, VPHONE_T8110_DCP0_BASE + 0x8830ULL, 8U, &m0) &&
              vphone_t8110_board_mmio_read(db, VPHONE_T8110_DCP0_BASE + 0x8838ULL, 8U, &m1) &&
              (m0 >> 52) == 8ULL && ((m0 >> 23) & 1ULL) == 1ULL,
              "live DCP EPMAP1 must advertise ep 0x37 (bit 23), got m0=0x%llx", (unsigned long long)m0);
        CHECK(vphone_t8110_board_mmio_write(db, VPHONE_T8110_DCP0_BASE + 0x8800ULL, 8U, m0 & ~1ULL) &&
              vphone_t8110_board_mmio_write(db, VPHONE_T8110_DCP0_BASE + 0x8808ULL, 8U, 0ULL), "live DCP EPMAP1_REPLY");
        vphone_t8110_board_stats_t dbs = {0};
        vphone_t8110_board_get_stats(db, &dbs);
        CHECK(dbs.dcp_rtkit_ready && dbs.unhandled_mmio == 0ULL,
              "live DCP ready=%d unhandled=%llu", dbs.dcp_rtkit_ready, (unsigned long long)dbs.unhandled_mmio);
        vphone_t8110_board_destroy(db);
        CHECK(waitpid(-1, NULL, WNOHANG) < 0 && errno == ECHILD, "leaked live DCP worker after Test 17");
        live_dcp_ok = true;
    }

    printf("[PASS] Test 17: H29 PMGR PTD, SPI3 (#651), apcie ECAM, AppleSMC (RTKit ep 0x20 + BPCC), AppleSEPManager (0x6c/0x0d/EP0), dcp0-expert (live_dcp=%d)\n",
           live_dcp_ok ? 1 : 0);
}

/* Shorten an unlinked fixture between the third and fourth read steps.
 * Even a one-byte shortfall must leave both guest pages untouched. */
static void test18_ans_short_first_read(void) {
    const uint64_t bar = VPHONE_T8110_ANS_NVME_BASE, base = VPHONE_T8110_DRAM_BASE;
    const uint32_t irq = VPHONE_T8110_IRQ_ANS_NVME;
    const uint64_t unmask = VPHONE_T8110_AIC2_HW_MASK_CLR + 4 * (irq / 32);
    const off_t lengths[] = {0, 4096, 8191};
    uint8_t media[8192], sentinel[8192];
    memset(media, 0x15, 4096);
    memset(media + 4096, 0x62, 4096);
    memset(sentinel, 0xa5, sizeof(sentinel));
    vphone_t8110_board_config_t cfg = {
        .dram_size = 4ULL << 20, .headless_cpu_sink = true,
        .ans_timing = {.enabled = true, .first_read_steps = 4}
    };
    for (unsigned pass = 0; pass < 6; pass++) {
        const bool masked = pass % 2;
        char path[] = "/tmp/vphone_ans_first_XXXXXX";
        int fd = mkstemp(path);
        CHECK(fd >= 0 && pwrite(fd, media, sizeof(media), 0) == sizeof(media), "create ANS short-read fixture");
        vphone_t8110_board_t *b = vphone_t8110_board_create(&cfg, NULL, 0);
        CHECK(b && vphone_t8110_board_attach_ans_disk_file(b, path, true, NULL, 0) && !unlink(path),
              "attach read-only ANS short-read fixture");
        vphone_t8110_aic2_t *aic = vphone_t8110_board_aic2(b);
        uint8_t *ram = vphone_t8110_ram_bytes(vphone_t8110_board_ram(b));
        ans_start_stepped(b, masked);
        ans_enable_io_queues(b, base, 0);
        CHECK(vphone_t8110_aic2_write(aic, 0x14, 1) &&
              vphone_t8110_aic2_write(aic, unmask, 1U << (irq % 32)), "enable ANS error IRQ");
        if (masked) CHECK(vphone_t8110_board_mmio_write(b, bar + 0x0c, 4, 1), "mask ANS error IRQ");
        uint8_t *sq = ram + 0x8000;
        h27_put_le32(sq, 2);
        h27_put_le32(sq + 4, 1);
        h27_put_le64(sq + 24, base + 0x10000);
        h27_put_le64(sq + 32, base + 0x11000);
        h27_put_le32(sq + 48, 1);
        memcpy(ram + 0x10000, sentinel, sizeof(sentinel));
        CHECK(vphone_t8110_board_mmio_write(b, bar + 0x24910, 4, 0), "submit ANS short read");
        for (unsigned i = 0; i < 3; i++) CHECK(vphone_t8110_board_advance_ans(b), "first read step %u", i);
        CHECK(ftruncate(fd, lengths[pass / 2]) == 0 && vphone_t8110_board_advance_ans(b), "complete short read");
        vphone_t8110_board_stats_t stats;
        vphone_t8110_board_get_stats(b, &stats);
        CHECK(stats.ans_nvme_cmds == 1 && !stats.ans_nvme_reads && !stats.ans_file_read_bytes &&
              !memcmp(ram + 0x10000, sentinel, sizeof(sentinel)) && h27_get_le32(ram + 0xc00c) == 0x90000 &&
              vphone_t8110_aic2_is_pending(aic) != masked, "short ANS read published data or wrong CQE, pass %u", pass);
        if (masked) CHECK(vphone_t8110_board_mmio_write(b, bar + 0x10, 4, 1), "unmask ANS error IRQ");
        uint32_t event = 0;
        CHECK(vphone_t8110_aic2_read(aic, VPHONE_T8110_AIC2_IACK_OFFSET, &event) && event == (0x10000U | irq) &&
              vphone_t8110_board_mmio_write(b, bar + 0x28118, 4, 0) &&
              vphone_t8110_board_mmio_write(b, bar + 0x100c, 4, 1) &&
              vphone_t8110_aic2_write(aic, unmask, 1U << (irq % 32)) && !vphone_t8110_aic2_is_pending(aic),
              "retire ANS error completion");
        CHECK(pwrite(fd, media, sizeof(media), 0) == sizeof(media) && close(fd) == 0 &&
              vphone_t8110_board_mmio_write(b, bar + 0x24910, 4, 0), "restore fixture and retry tag zero");
        vphone_t8110_board_get_stats(b, &stats);
        CHECK(stats.ans_nvme_cmds == 2 && stats.ans_nvme_reads == 1 && stats.ans_nvme_writes == 0 &&
              stats.ans_file_read_bytes == sizeof(media) && !memcmp(ram + 0x10000, media, sizeof(media)) &&
              h27_get_le32(ram + 0xc01c) == 0x10000 && vphone_t8110_aic2_is_pending(aic) &&
              !vphone_t8110_board_advance_ans(b), "ANS retry after a short first read, pass %u", pass);
        vphone_t8110_board_destroy(b);
    }
    printf("[PASS] Test 18: ANS2 first-read EOF, short file reads, error IRQ and same-tag retry in six cases\n");
}

/* Leave the last power reply in the local GFX FIFO. A reset must discard
 * it so that the next negotiation starts with HELLO again. */
static void gfx_map_with_pending_reply(vphone_t8110_board_t *b) {
    const uint64_t asc = VPHONE_T8110_GFX_ASC0_BASE;
    const uint64_t last = (8ULL << 52) | (1ULL << 51) | (1ULL << 32);
    const uint64_t incoming[] = {(1ULL << 52) | (12ULL << 16) | 11, (8ULL << 52) | 1, last | 3};
    const uint64_t outgoing[] = {(2ULL << 52) | (12ULL << 16) | 12, (8ULL << 52) | 1, last};
    uint64_t data = 0, meta = 0;
    CHECK(vphone_t8110_board_mmio_write(b, asc + 0x44, 4, 0x10), "start local GFX ASC");
    for (unsigned i = 0; i < 3; i++) {
        CHECK(vphone_t8110_board_mmio_read(b, asc + 0x8830, 8, &data) &&
              vphone_t8110_board_mmio_read(b, asc + 0x8838, 8, &meta) &&
              data == incoming[i] && (meta & 0xff) == 0 && ((meta >> 52) & 15) == 1,
              "GFX map message %u, got 0x%llx", i, (unsigned long long)data);
        CHECK(vphone_t8110_board_mmio_write(b, asc + 0x8800, 8, outgoing[i]) &&
              vphone_t8110_board_mmio_write(b, asc + 0x8808, 8, 0), "GFX map reply %u", i);
    }
    CHECK(vphone_t8110_board_mmio_read(b, asc + 0x8830, 8, &data) && data == ((7ULL << 52) | 0x20),
          "missing local GFX power reply");
}

static void test19_h30_live_gfx_worker(const char *hv_exe) {
    vphone_t8110_board_config_t cfg = {
        .dram_base = VPHONE_T8110_DRAM_BASE,
        .dram_size = 2U * 1024U * 1024U,
        .display_width = 64U,
        .display_height = 64U,
        .headless_cpu_sink = true,
        .spawn_workers = false,
        .enable_ap_sysregs = true,
    };
    char err[256] = "";
    vphone_t8110_board_t *b = vphone_t8110_board_create(&cfg, err, sizeof(err));
    CHECK(b != NULL, "Test 19 board_create failed: %s", err);
    uint64_t mv = 0ULL;

    /* 1. Verify grounded 24A437 G14P SGX_FENDER AP-visible registers (4 cores, GPU_ID, TA=2/3D=2/CL=3 DM slots). */
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_PMGR_GFX_ADDR, 4U, 15U), "offline GFX PMGR power on");
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_SGX_FENDER_BASE + 0x1500ULL, 4U, &mv) && mv == 0x0000000fULL,
          "SGX_FENDER+0x1500 active core mask expected 0xf, got 0x%llx", (unsigned long long)mv);
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_SGX_FENDER_BASE + 0x4000ULL, 4U, &mv) && mv == 0x05001000ULL,
          "SGX_FENDER+0x4000 G14P GPU_ID expected 0x05001000, got 0x%llx", (unsigned long long)mv);
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_SGX_FENDER_BASE + 0x4018ULL, 4U, &mv) && mv == 0x03220000ULL,
          "SGX_FENDER+0x4018 DM slot counts expected 0x03220000, got 0x%llx", (unsigned long long)mv);
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_SGX_FENDER_BASE + 0x401cULL, 4U, &mv) && mv == 0x00001111ULL,
          "SGX_FENDER+0x401c mGPU/cache multipliers expected 0x00001111, got 0x%llx", (unsigned long long)mv);

    /* Cycle GFX alone while ANS2 has a deferred power request. Then
     * cold-reset both controllers with a partially read GFX message. */
    const uint64_t last = (8ULL << 52) | (1ULL << 51) | (1ULL << 32);
    const uint32_t irq = VPHONE_T8110_IRQ_GFX_ASC_2;
    vphone_t8110_aic2_t *aic = vphone_t8110_board_aic2(b);
    CHECK(vphone_t8110_aic2_write(aic, 0x14, 1) &&
          vphone_t8110_aic2_write(aic, VPHONE_T8110_AIC2_HW_MASK_CLR + 4 * (irq / 32), 1U << (irq % 32)),
          "unmask local GFX receive IRQ");
    ans_start_map(b, true, 2);
    gfx_map_with_pending_reply(b);
    CHECK(vphone_t8110_aic2_is_pending(aic), "missing GFX receive IRQ before power cycle");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_PMGR_GFX_ADDR, 4, 0) &&
          vphone_t8110_board_mmio_write(b, VPHONE_T8110_PMGR_GFX_ADDR, 4, 15), "cycle local GFX power");
    CHECK(!vphone_t8110_aic2_is_pending(aic), "stale GFX IRQ after power cycle");
    ans_send_management(b, last);
    ans_expect_management(b, (7ULL << 52) | 0x20);
    ans_expect_service(b, 12, true, 0x20, 0, false);
    gfx_map_with_pending_reply(b);
    vphone_t8110_board_stats_t state;
    vphone_t8110_board_get_stats(b, &state);
    CHECK(state.gfx_rtkit_ready && state.ans_rtkit_ready && vphone_t8110_aic2_is_pending(aic),
          "expected two independent endpoint maps and a pending GFX reply");
    CHECK(vphone_t8110_board_cold_reset(b, NULL) == 0, "reset local GFX and ANS2");
    vphone_t8110_board_get_stats(b, &state);
    CHECK(!state.gfx_rtkit_ready && !state.ans_rtkit_ready,
          "stale map after board reset: GFX=%d ANS2=%d", state.gfx_rtkit_ready, state.ans_rtkit_ready);
    CHECK(!vphone_t8110_aic2_is_pending(aic) &&
          vphone_t8110_board_mmio_read(b, VPHONE_T8110_GFX_ASC0_BASE + 0x44, 4, &mv) && mv == 0,
          "GFX still active after board reset");
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_GFX_ASC0_BASE + 0x8114, 4, &mv) && (mv & (1U << 17)),
          "unread GFX power reply survived board reset");
    gfx_map_with_pending_reply(b);
    ans_start_map(b, false, 2);
    ans_send_management(b, last);
    ans_expect_service(b, 12, true, 0, 0, false);
    CHECK(vphone_t8110_aic2_is_pending(aic) &&
          vphone_t8110_board_mmio_read(b, VPHONE_T8110_ANS_ASC0_BASE + 0x8114, 4, &mv) && (mv & (1U << 17)),
          "GFX reply or ANS2 request policy lost after reset");
    vphone_t8110_board_destroy(b);

    /* 2. Optional live unmodified armfw_g14p.im4p ("b000") --gfx-worker check when T8110_LIVE_GFX_INPUTS is set. */
    const char *fw_dir = getenv("T8110_LIVE_GFX_INPUTS");
    bool live_gfx_ok = false;
    if (fw_dir && fw_dir[0] && hv_exe && hv_exe[0]) {
        vphone_t8110_board_config_t gcfg = {
            .dram_base = VPHONE_T8110_DRAM_BASE,
            .dram_size = 64U * 1024U * 1024U,
            .display_width = 1125U,
            .display_height = 2436U,
            .headless_cpu_sink = true,
            .spawn_workers = false,
            .spawn_gfx_live_worker = true,
            .worker_exe = hv_exe,
            .fw_dir = fw_dir,
            .enable_ap_sysregs = true,
        };
        vphone_t8110_board_t *gb = vphone_t8110_board_create(&gcfg, err, sizeof(err));
        CHECK(gb != NULL, "Test 19 live GFX board_create failed: %s", err);
        CHECK(vphone_t8110_board_mmio_write(gb, VPHONE_T8110_PMGR_GFX_ADDR, 4U, 15U), "GFX PMGR power on");
        CHECK(vphone_t8110_board_mmio_write(gb, VPHONE_T8110_GFX_ASC0_BASE + 0x8114ULL, 4U, 0x20001U), "GFX enable I2A");
        CHECK(vphone_t8110_board_mmio_write(gb, VPHONE_T8110_GFX_ASC0_BASE + 0x44ULL, 4U, 0x10U), "GFX start CPU_CTRL");

        uint64_t m0 = 0ULL, m1 = 0ULL;
        CHECK(vphone_t8110_board_mmio_read(gb, VPHONE_T8110_GFX_ASC0_BASE + 0x8830ULL, 8U, &m0) &&
              vphone_t8110_board_mmio_read(gb, VPHONE_T8110_GFX_ASC0_BASE + 0x8838ULL, 8U, &m1) &&
              (m0 >> 52) == 1ULL, "live GFX HELLO: m0=0x%llx", (unsigned long long)m0);
        CHECK(vphone_t8110_board_mmio_write(gb, VPHONE_T8110_GFX_ASC0_BASE + 0x8800ULL, 8U, (2ULL << 52) | (12ULL << 16) | 12ULL) &&
              vphone_t8110_board_mmio_write(gb, VPHONE_T8110_GFX_ASC0_BASE + 0x8808ULL, 8U, 0ULL), "live GFX HELLO_REPLY");
        CHECK(vphone_t8110_board_mmio_read(gb, VPHONE_T8110_GFX_ASC0_BASE + 0x8830ULL, 8U, &m0) &&
              vphone_t8110_board_mmio_read(gb, VPHONE_T8110_GFX_ASC0_BASE + 0x8838ULL, 8U, &m1) &&
              (m0 >> 52) == 8ULL, "live GFX EPMAP0: m0=0x%llx", (unsigned long long)m0);
        CHECK(vphone_t8110_board_mmio_write(gb, VPHONE_T8110_GFX_ASC0_BASE + 0x8800ULL, 8U, m0) &&
              vphone_t8110_board_mmio_write(gb, VPHONE_T8110_GFX_ASC0_BASE + 0x8808ULL, 8U, 0ULL), "live GFX EPMAP0_REPLY");
        CHECK(vphone_t8110_board_mmio_read(gb, VPHONE_T8110_GFX_ASC0_BASE + 0x8830ULL, 8U, &m0) &&
              vphone_t8110_board_mmio_read(gb, VPHONE_T8110_GFX_ASC0_BASE + 0x8838ULL, 8U, &m1) &&
              (m0 >> 52) == 8ULL && (m0 & 0x3ULL) == 0x3ULL,
              "live GFX EPMAP1 must advertise ep 0x20 & 0x21 (bits 0..1), got m0=0x%llx", (unsigned long long)m0);
        CHECK(vphone_t8110_board_mmio_write(gb, VPHONE_T8110_GFX_ASC0_BASE + 0x8800ULL, 8U, m0 & ~0x3ULL) &&
              vphone_t8110_board_mmio_write(gb, VPHONE_T8110_GFX_ASC0_BASE + 0x8808ULL, 8U, 0ULL), "live GFX EPMAP1_REPLY");

        vphone_t8110_board_stats_t gbs = {0};
        vphone_t8110_board_get_stats(gb, &gbs);
        CHECK(gbs.gfx_rtkit_ready && gbs.gfx_changed_text_pages == 0U && gbs.unhandled_mmio == 0ULL,
              "live GFX ready=%d chg=%u unhandled=%llu",
              gbs.gfx_rtkit_ready, gbs.gfx_changed_text_pages, (unsigned long long)gbs.unhandled_mmio);
        vphone_t8110_board_destroy(gb);
        CHECK(waitpid(-1, NULL, WNOHANG) < 0 && errno == ECHILD, "leaked live GFX worker after Test 19");
        live_gfx_ok = true;
    }

    printf("[PASS] Test 19: H30 SGX_FENDER, local GFX and ANS2 reset isolation (live_gfx=%d)\n",
           live_gfx_ok ? 1 : 0);
}

/* A flat half-alpha quad makes double shading visible along its shared
 * edge. Keep the existing destination and check the row padding too. */
static void h31_check_coverage(vphone_t8110_gfx_metal_t *metal) {
    enum { W = 16, H = 16, STRIDE = 80 };
    static const struct {
        int32_t x, y, w, h;
        int32_t left, top, right, bottom;
    } clips[] = {
        { 0,  0, 16, 16,  0,  0, 16, 16},
        {-3, -2,  9,  7,  0,  0,  6,  5},
        {-8, -8,  3,  3,  0,  0,  0,  0},
        {12, 11, 10, 10, 12, 11, 16, 16},
    };
    const float xy[6][2] = {{-1,1}, {1,1}, {1,-1}, {-1,1}, {1,-1}, {-1,-1}};
    const uint8_t texture[24] = {
        0, 0, 0, 255,   0, 0, 252, 255, 0xee, 0xee, 0xee, 0xee,
        0, 128, 0, 255, 128, 128, 252, 255, 0xee, 0xee, 0xee, 0xee,
    };
    vphone_t8110_3d_vertex_t vertices[6] = {0};
    vphone_t8110_3d_pass_t pass = {.width = W, .height = H, .draw_count = 1,
                                    .vertices = vertices, .vertex_count = 6};
    unsigned failures = 0;
    for (unsigned i = 0; i < 8; i++) {
        // First four cases clip the quad. Then reverse both windings,
        // sample the center of a padded texture and draw each half alone.
        const bool filtered = i == 5;
        const unsigned k = i < 4 ? i : 0;
        for (unsigned j = 0; j < 6; j++) {
            const unsigned v = i == 4 ? 5 - j : j;
            vertices[j] = (vphone_t8110_3d_vertex_t){
                .pos = {xy[v][0], xy[v][1], 0, 1}, .uv = {0.5f, 0.5f},
                .color = {1, filtered, filtered, filtered ? 1.0f : 0.5f},
            };
        }
        pass.draws[0] = (vphone_t8110_3d_draw_t){
            .first_vertex = i == 7 ? 3 : 0, .vertex_count = i >= 6 ? 3 : 6,
            .blend_enable = !filtered, .textured = filtered,
            .tex_linear = filtered, .tex_width = 2, .tex_height = 2, .tex_stride = 12, .tex_bgra = texture,
            .scissor_x = clips[k].x, .scissor_y = clips[k].y, .scissor_w = clips[k].w, .scissor_h = clips[k].h,
        };
        uint8_t sw[H][STRIDE], gpu[H][STRIDE];
        memset(sw, 0xa5, sizeof(sw));
        for (int y = 0; y < H; y++) memset(sw[y], 0, W * 4);
        memcpy(gpu, sw, sizeof(sw));
        const uint64_t written = vphone_t8110_gfx_sw_render_3d(&pass, &sw[0][0], STRIDE);
        if (metal) CHECK(vphone_t8110_gfx_metal_render(metal, &pass, &gpu[0][0], STRIDE), "Metal coverage %u", i);
        const uint8_t color[4] = {filtered ? 32 : 0, filtered ? 64 : 0, filtered ? 126 : 128, filtered ? 255 : 128};
        unsigned expected = 0, bad_sw = 0, bad_gpu = 0;
        for (int y = 0; y < H; y++) {
            for (int x = 0; x < W; x++) {
                bool inside = x >= clips[k].left && x < clips[k].right && y >= clips[k].top && y < clips[k].bottom;
                if (i == 6) inside = x >= y;
                if (i == 7) inside = x < y;
                expected += inside;
                for (unsigned c = 0; c < 4; c++) {
                    const int value = inside ? color[c] : 0;
                    bad_sw += abs(sw[y][4 * x + c] - value) > (inside ? 1 : 0);
                    bad_gpu += metal && abs(gpu[y][4 * x + c] - value) > (inside ? 1 : 0);
                }
            }
            for (int x = W * 4; x < STRIDE; x++) {
                CHECK(sw[y][x] == 0xa5 && gpu[y][x] == 0xa5, "3D padding changed at %d,%d", x, y);
            }
        }
        if (bad_sw || bad_gpu || written != expected) {
            fprintf(stderr, "coverage %u: expected %u, wrote %llu, SW errors %u, Metal errors %u\n",
                    i, expected, (unsigned long long)written, bad_sw, bad_gpu);
            failures++;
        }
    }
    CHECK(!failures, "3D coverage failed for %u cases", failures);
}

/* Test 20: H31 host Metal and software rasterizer comparison. */

static void test20_h31_3d_metal_and_sw_equivalence(void) {
    const uint32_t W = 64U, H = 64U, STRIDE = W * 4U;

    /* 4x4 nearest BGRA8 texture: TL=red, TR=green, BL=blue, BR=yellow. */
    uint8_t tex[4U * 4U * 4U];
    for (uint32_t y = 0U; y < 4U; y++) {
        for (uint32_t x = 0U; x < 4U; x++) {
            uint8_t *p = tex + (y * 4U + x) * 4U;
            if (y < 2U && x < 2U)      { p[0] = 0x00; p[1] = 0x00; p[2] = 0xff; p[3] = 0xff; } /* Red */
            else if (y < 2U && x >= 2U){ p[0] = 0x00; p[1] = 0xff; p[2] = 0x00; p[3] = 0xff; } /* Green */
            else if (y >= 2U && x < 2U){ p[0] = 0xff; p[1] = 0x00; p[2] = 0x00; p[3] = 0xff; } /* Blue */
            else                       { p[0] = 0x00; p[1] = 0xff; p[2] = 0xff; p[3] = 0xff; } /* Yellow */
        }
    }

    /* 3 draws (15 vertices):
     *   Draw 0 (verts 0..2): Opaque Gouraud RGB triangle in top half.
     *   Draw 1 (verts 3..8): Opaque 4x4 textured quad in bottom half (x in [8..56), y in [32..60)).
     *   Draw 2 (verts 9..14): Translucent royal-blue (0.05, 0.45, 0.95, 0.5) card covering [16..48)x[16..56),
     *                         clipped by scissor [16..36)x[16..56) so right half stays unblended! */
    const vphone_t8110_3d_vertex_t verts[15] = {
        /* Draw 0: Gouraud RGB triangle */
        { {  0.0f,  0.875f, 0.0f, 1.0f }, { 1.0f, 0.0f, 0.0f, 1.0f }, { 0.0f, 0.0f }, 0U, 0U },
        { { -0.75f, 0.125f, 0.0f, 1.0f }, { 0.0f, 1.0f, 0.0f, 1.0f }, { 0.0f, 0.0f }, 0U, 0U },
        { {  0.75f, 0.125f, 0.0f, 1.0f }, { 0.0f, 0.0f, 1.0f, 1.0f }, { 0.0f, 0.0f }, 0U, 0U },
        /* Draw 1: Textured quad (two triangles): x=[-0.75,+0.75] -> [8,56], y=[0.0,-0.875] -> [32,60] */
        { { -0.75f,  0.0f,   0.0f, 1.0f }, { 1.0f, 1.0f, 1.0f, 1.0f }, { 0.0f, 0.0f }, 0U, 0U },
        { {  0.75f,  0.0f,   0.0f, 1.0f }, { 1.0f, 1.0f, 1.0f, 1.0f }, { 1.0f, 0.0f }, 0U, 0U },
        { { -0.75f, -0.875f, 0.0f, 1.0f }, { 1.0f, 1.0f, 1.0f, 1.0f }, { 0.0f, 1.0f }, 0U, 0U },
        { {  0.75f,  0.0f,   0.0f, 1.0f }, { 1.0f, 1.0f, 1.0f, 1.0f }, { 1.0f, 0.0f }, 0U, 0U },
        { {  0.75f, -0.875f, 0.0f, 1.0f }, { 1.0f, 1.0f, 1.0f, 1.0f }, { 1.0f, 1.0f }, 0U, 0U },
        { { -0.75f, -0.875f, 0.0f, 1.0f }, { 1.0f, 1.0f, 1.0f, 1.0f }, { 0.0f, 1.0f }, 0U, 0U },
        /* Draw 2: Alpha-blended royal-blue card: x=[-0.5,+0.5] -> [16,48], y=[+0.5,-0.75] -> [16,56] */
        { { -0.5f,  0.5f,  0.0f, 1.0f }, { 0.05f, 0.45f, 0.95f, 0.5f }, { 0.0f, 0.0f }, 0U, 0U },
        { {  0.5f,  0.5f,  0.0f, 1.0f }, { 0.05f, 0.45f, 0.95f, 0.5f }, { 0.0f, 0.0f }, 0U, 0U },
        { { -0.5f, -0.75f, 0.0f, 1.0f }, { 0.05f, 0.45f, 0.95f, 0.5f }, { 0.0f, 0.0f }, 0U, 0U },
        { {  0.5f,  0.5f,  0.0f, 1.0f }, { 0.05f, 0.45f, 0.95f, 0.5f }, { 0.0f, 0.0f }, 0U, 0U },
        { {  0.5f, -0.75f, 0.0f, 1.0f }, { 0.05f, 0.45f, 0.95f, 0.5f }, { 0.0f, 0.0f }, 0U, 0U },
        { { -0.5f, -0.75f, 0.0f, 1.0f }, { 0.05f, 0.45f, 0.95f, 0.5f }, { 0.0f, 0.0f }, 0U, 0U },
    };

    vphone_t8110_3d_pass_t pass;
    memset(&pass, 0, sizeof(pass));
    pass.width = W;
    pass.height = H;
    pass.clear_enable = 1U;
    pass.clear_rgba[0] = 15.0f / 255.0f;  /* #0F */
    pass.clear_rgba[1] = 23.0f / 255.0f;  /* #17 */
    pass.clear_rgba[2] = 42.0f / 255.0f;  /* #2A */
    pass.clear_rgba[3] = 1.0f;
    pass.vertices = verts;
    pass.vertex_count = 15U;
    pass.draw_count = 3U;

    pass.draws[0] = (vphone_t8110_3d_draw_t){
        .first_vertex = 0U, .vertex_count = 3U, .blend_enable = 0U, .textured = 0U,
    };
    pass.draws[1] = (vphone_t8110_3d_draw_t){
        .first_vertex = 3U, .vertex_count = 6U, .blend_enable = 0U, .textured = 1U,
        .tex_linear = 0U, .tex_width = 4U, .tex_height = 4U, .tex_stride = 16U, .tex_bgra = tex,
    };
    pass.draws[2] = (vphone_t8110_3d_draw_t){
        .first_vertex = 9U, .vertex_count = 6U, .blend_enable = 1U, .textured = 0U,
        .scissor_x = 16, .scissor_y = 16, .scissor_w = 20, .scissor_h = 40,
    };

    uint8_t sw_buf[64U * 64U * 4U];
    memset(sw_buf, 0, sizeof(sw_buf));
    uint64_t sw_px = vphone_t8110_gfx_sw_render_3d(&pass, sw_buf, STRIDE);
    CHECK(sw_px > (uint64_t)W * (uint64_t)H, "SW 3D rasterizer wrote only %llu px", (unsigned long long)sw_px);

    /* Validate clear pixel (1,1), Gouraud center (32,12), textured quadrants & scissor boundary. */
    const uint32_t *sw32 = (const uint32_t *)(const void *)sw_buf;
    CHECK(sw32[1U * W + 1U] == 0xff0f172aU, "SW clear pixel mismatch: 0x%08x", sw32[1U * W + 1U]);
    uint32_t gpx = sw32[12U * W + 32U]; /* Inside upper Gouraud triangle (dominant red) */
    CHECK(((gpx >> 16) & 0xffU) > 140U && ((gpx >> 8) & 0xffU) < 90U,
          "SW Gouraud apex pixel unexpected: 0x%08x", gpx);
    /* Textured quad outside scissor: (12,38)=Red, (44,38)=Green, (12,52)=Blue, (44,52)=Yellow */
    CHECK(sw32[38U * W + 12U] == 0xffff0000U, "SW tex TL expected Red, got 0x%08x", sw32[38U * W + 12U]);
    CHECK(sw32[38U * W + 44U] == 0xff00ff00U, "SW tex TR expected Green, got 0x%08x", sw32[38U * W + 44U]);
    CHECK(sw32[52U * W + 12U] == 0xff0000ffU, "SW tex BL expected Blue, got 0x%08x", sw32[52U * W + 12U]);
    CHECK(sw32[52U * W + 44U] == 0xffffff00U, "SW tex BR expected Yellow, got 0x%08x", sw32[52U * W + 44U]);
    /* Inside scissor (x=24, y=38): 50% royal blue over Red -> R~134, G~57, B~121 */
    uint32_t bpx = sw32[38U * W + 24U];
    CHECK(((bpx >> 16) & 0xffU) >= 128U && ((bpx >> 16) & 0xffU) <= 140U &&
          ((bpx >> 8) & 0xffU) >= 52U && ((bpx >> 8) & 0xffU) <= 64U &&
          (bpx & 0xffU) >= 116U && (bpx & 0xffU) <= 128U,
          "SW scissor-blended pixel (24,38) unexpected: 0x%08x", bpx);
    /* Right of scissor (x=40, y=38): clipped out -> pure Green */
    CHECK(sw32[38U * W + 40U] == 0xff00ff00U, "SW scissor right-clip (40,38) expected Green, got 0x%08x",
          sw32[38U * W + 40U]);

    /* Compare against live Host Apple Silicon Metal GPU when available (outside sandbox). */
    vphone_t8110_gfx_metal_t *m = vphone_t8110_gfx_metal_create();
    h31_check_coverage(m);
    bool metal_tested = false;
    uint32_t edge_diffs = 0U;
    uint32_t max_ch_diff = 0U;
    if (m != NULL) {
        uint8_t mtl_buf[64U * 64U * 4U];
        memset(mtl_buf, 0, sizeof(mtl_buf));
        CHECK(vphone_t8110_gfx_metal_render(m, &pass, mtl_buf, STRIDE), "Host Metal 3D render failed");
        const uint32_t *m32 = (const uint32_t *)(const void *)mtl_buf;
        CHECK(m32[1U * W + 1U] == 0xff0f172aU, "Metal clear mismatch: 0x%08x", m32[1U * W + 1U]);
        CHECK(m32[38U * W + 12U] == 0xffff0000U, "Metal tex TL mismatch: 0x%08x", m32[38U * W + 12U]);
        CHECK(m32[38U * W + 44U] == 0xff00ff00U, "Metal tex TR mismatch: 0x%08x", m32[38U * W + 44U]);
        CHECK(m32[52U * W + 12U] == 0xff0000ffU, "Metal tex BL mismatch: 0x%08x", m32[52U * W + 12U]);
        CHECK(m32[52U * W + 44U] == 0xffffff00U, "Metal tex BR mismatch: 0x%08x", m32[52U * W + 44U]);
        CHECK(m32[38U * W + 40U] == 0xff00ff00U, "Metal scissor clip mismatch: 0x%08x", m32[38U * W + 40U]);
        /* Check full-frame interior equivalence (allow slight rasterizer tie-break on triangle diagonal). */
        for (uint32_t i = 0U; i < W * H; i++) {
            uint32_t p_diff = 0U;
            for (uint32_t c = 0U; c < 4U; c++) {
                int a = (int)sw_buf[i * 4U + c];
                int b = (int)mtl_buf[i * 4U + c];
                uint32_t d = (uint32_t)(a > b ? a - b : b - a);
                if (d > p_diff) p_diff = d;
            }
            if (p_diff > 2U) {
                edge_diffs++;
            } else if (p_diff > max_ch_diff) {
                max_ch_diff = p_diff;
            }
        }
        CHECK(edge_diffs <= 32U, "Metal vs SW had %u divergent pixels (>2 LSB), expected <=32 diagonal edge pixels",
              edge_diffs);
        vphone_t8110_gfx_metal_destroy(m);
        metal_tested = true;
    }

    /* Verify VPHONE_T8110_GFX_CPU_ONLY=1 forces deterministic CPU fallback. */
    const char *prev_env = getenv("VPHONE_T8110_GFX_CPU_ONLY");
    char saved_env[64] = "";
    bool had_env = (prev_env != NULL);
    if (had_env) snprintf(saved_env, sizeof(saved_env), "%s", prev_env);
    setenv("VPHONE_T8110_GFX_CPU_ONLY", "1", 1);
    vphone_t8110_gfx_metal_t *forced_null = vphone_t8110_gfx_metal_create();
    CHECK(forced_null == NULL, "VPHONE_T8110_GFX_CPU_ONLY=1 must disable Metal backend");
    if (had_env) setenv("VPHONE_T8110_GFX_CPU_ONLY", saved_env, 1);
    else unsetenv("VPHONE_T8110_GFX_CPU_ONLY");

    printf("[PASS] Test 20: H31 3D draw and eight coverage checks (metal=%d max_interior_diff=%u pixels_above_2=%u)\n",
           metal_tested ? 1 : 0, max_ch_diff, edge_diffs);
}

/* H32 test 8B: local sparse media, no firmware or hypervisor entitlement needed. */
static void h32_ans_reg(vphone_t8110_board_t *b, uint64_t reg, uint32_t width, uint64_t value) {
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_ANS_NVME_BASE + reg, width, value),
          "ANS register 0x%llx", (unsigned long long)reg);
}

static void h32_ans_sgl(uint8_t *p, uint64_t addr, uint32_t len, uint8_t type) {
    h27_put_le64(p, addr);
    h27_put_le32(p + 8, len);
    h27_put_le32(p + 12, (uint32_t)type << 28);
}

typedef struct {
    vphone_t8110_board_t *board;
    unsigned first;
} h32_ans_submitter_t;

static void *h32_ans_submit(void *arg) {
    const h32_ans_submitter_t *s = arg;
    for (unsigned tag = s->first; tag < 64U; tag += 6U) h32_ans_reg(s->board, 0x24910, 4, tag);
    return NULL;
}

/* H32 also checked these cases in Test 8. Run them on an independent
 * controller so the original H27 request and completion sequence is unchanged. */
static void h32_ans_controller(void) {
    const vphone_t8110_board_config_t cfg = {
        .dram_base = VPHONE_T8110_DRAM_BASE, .dram_size = 2U << 20, .headless_cpu_sink = true,
    };
    char err[256] = "";
    vphone_t8110_board_t *b = vphone_t8110_board_create(&cfg, err, sizeof(err));
    CHECK(b, "create H32 controller: %s", err);
    const uint64_t ram_end = cfg.dram_base + cfg.dram_size;
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_SART_ANS_BASE + 0x44, 4, (ram_end >> 12) - 1) &&
          vphone_t8110_board_mmio_write(b, VPHONE_T8110_SART_ANS_BASE + 0x84, 4, 1U) &&
          vphone_t8110_board_mmio_write(b, VPHONE_T8110_SART_ANS_BASE + 0x04, 4, 0xffU) &&
          vphone_t8110_board_ans_sart_check(b, ram_end - 4096, 4096) &&
          !vphone_t8110_board_ans_sart_check(b, ram_end - 4096, 4097), "SART grant cannot extend RAM");

    char tmp_path[] = "/tmp/vphone_t8110_h32_size_XXXXXX";
    int tfd = mkstemp(tmp_path);
    CHECK(tfd >= 0, "H32 unaligned disk fixture");
    CHECK(ftruncate(tfd, 4097) == 0 &&
          !vphone_t8110_board_attach_ans_disk_file(b, tmp_path, false, err, sizeof(err)),
          "reject unaligned file length");
    close(tfd);
    unlink(tmp_path);

    ans_enable_io_queues(b, cfg.dram_base, 0);
    uint8_t *ram = vphone_t8110_ram_bytes(vphone_t8110_board_ram(b));
    h27_put_le32(ram, 0x06U);
    h27_put_le64(ram + 24, cfg.dram_base + 0x10000);
    h27_put_le32(ram + 40, 1U);
    h32_ans_reg(b, 0x2490c, 4, 0U);
    CHECK(h27_get_le32(ram + 0x400c) == 0x10000U, "H32 Identify Controller completion");
    const uint8_t *id_buf = ram + 0x10000;
    CHECK(h27_get_le32(id_buf + 536) == 1U, "Identify Controller SGLS");
    CHECK(id_buf[77] == 7U, "Identify Controller MDTS must support 512 KiB");
    vphone_t8110_board_destroy(b);
}

static void test21_h32_ans_disk(void) {
    h32_ans_controller();
    const uint64_t size = 32ULL << 30;
    const uint64_t base = VPHONE_T8110_DRAM_BASE;
    char path[] = "/tmp/vphone_t8110_h32_XXXXXX", err[256] = "";
    int fd = mkstemp(path);
    CHECK(fd >= 0 && ftruncate(fd, (off_t)size) == 0, "create sparse disk: %s", strerror(errno));
    const vphone_t8110_board_config_t cfg = {
        .dram_base = base, .dram_size = 2U << 20, .headless_cpu_sink = true, .ans_disk_path = path,
    };
    vphone_t8110_board_t *b = vphone_t8110_board_create(&cfg, err, sizeof(err));
    unlink(path);
    CHECK(b != NULL, "attach sparse disk: %s", err);
    uint8_t *ram = vphone_t8110_ram_bytes(vphone_t8110_board_ram(b));
    uint8_t *asq = ram + 0x10000, *sq = ram + 0x30000, *cq = ram + 0x40000;
    const uint64_t data = base + 0x80000;
    uint8_t *payload = ram + 0x80000;
    h32_ans_reg(b, 0x24, 4, (64U << 16) | 64U);
    h32_ans_reg(b, 0x28, 8, base + 0x10000);
    h32_ans_reg(b, 0x30, 8, base + 0x20000);
    h32_ans_reg(b, 0x1200, 8, base + 0x30000);
    h32_ans_reg(b, 0x1208, 8, base + 0x40000);
    h32_ans_reg(b, 0x1210, 4, (64U << 16) | 64U);
    h32_ans_reg(b, 0x24908, 4, 1U);
    h32_ans_reg(b, 0x14, 4, (6U << 16) | (4U << 20) | 1U);

    h27_put_le32(asq, 6U);
    h27_put_le32(asq + 4, 1U);
    h27_put_le64(asq + 24, data);
    h32_ans_reg(b, 0x2490c, 4, 0U);
    CHECK(h27_get_le32(payload) == size / 4096 && !h27_get_le32(payload + 4) && payload[130] == 12,
          "Identify namespace 32 GiB / 4 KiB");
    h32_ans_reg(b, 0x1004, 4, 1U);
    h32_ans_reg(b, 0x28118, 4, 0U);

    /* End of disk via PRP1 + two list pages, deliberately out of physical order. */
    const uint64_t lba = size / 4096 - 3U;
    h27_put_le32(sq, 1U);
    h27_put_le32(sq + 4, 1U);
    h27_put_le64(sq + 24, data + 0x4000);
    h27_put_le64(sq + 32, base + 0x50ff8);
    h27_put_le64(sq + 40, lba);
    h27_put_le32(sq + 48, 2U);
    h27_put_le64(ram + 0x50ff8, base + 0x52000);
    h27_put_le64(ram + 0x52000, data + 0x2000);
    h27_put_le64(ram + 0x52008, data);
    uint8_t expected[3 * 4096], verify[sizeof(expected)];
    for (unsigned i = 0; i < sizeof(expected); i++) expected[i] = (uint8_t)(i * 31 + i / 4096);
    for (unsigned i = 0; i < 3; i++) memcpy(payload + (2U - i) * 8192, expected + i * 4096, 4096);
    h32_ans_reg(b, 0x24910, 4, 0U);
    CHECK(h27_get_le32(cq + 12) == 0x10000U, "chained PRP write status");
    CHECK(pread(fd, verify, sizeof(verify), (off_t)(lba * 4096)) == sizeof(verify) &&
          !memcmp(verify, expected, sizeof(verify)), "wrong high file offset or PRP order");

    /* SGL Segment -> Last Segment, with a split inside the first 4 KiB block. */
    memset(payload, 0, 0x5000);
    h27_put_le32(sq, (1U << 14) | 2U);
    h32_ans_sgl(sq + 24, base + 0x53000, 32, 2);
    h32_ans_sgl(ram + 0x53000, data + 0x4000, 1536, 0);
    h32_ans_sgl(ram + 0x53010, base + 0x54000, 32, 3);
    h32_ans_sgl(ram + 0x54000, data, 2560, 0);
    h32_ans_sgl(ram + 0x54010, data + 0x1000, 8192, 0);
    h32_ans_reg(b, 0x24910, 4, 0U);
    CHECK(h27_get_le32(cq + 16 + 12) == 0x10000U &&
          !memcmp(payload + 0x4000, expected, 1536) && !memcmp(payload, expected + 1536, 2560) &&
          !memcmp(payload + 0x1000, expected + 4096, 8192), "SGL read mismatch");
    payload[0] ^= 0xffU;
    expected[1536] ^= 0xffU;
    sq[0] = 1;
    h32_ans_reg(b, 0x24910, 4, 0U);
    CHECK(h27_get_le32(cq + 2 * 16 + 12) == 0x10000U &&
          pread(fd, verify, sizeof(verify), (off_t)(lba * 4096)) == sizeof(verify) &&
          !memcmp(verify, expected, sizeof(verify)), "SGL write mismatch");

    /* Reject an invalid last buffer before modifying the first buffer. */
    memset(payload, 0xa5, 0x5000);
    sq[0] = 2;
    h32_ans_sgl(ram + 0x54010, base + cfg.dram_size - 4096, 8192, 0);
    h32_ans_reg(b, 0x24910, 4, 0U);
    CHECK((h27_get_le32(cq + 3 * 16 + 12) >> 17) == 4 && payload[0x4000] == 0xa5,
          "SGL end outside RAM must reject entire DMA");
    h32_ans_sgl(sq + 24, base + 0x53010, 16, 2);
    h32_ans_sgl(ram + 0x53010, base + 0x53010, 16, 2);
    h32_ans_reg(b, 0x24910, 4, 0U);
    CHECK((h27_get_le32(cq + 4 * 16 + 12) >> 17) == 0x0e, "cyclic SGL must terminate");
    h27_put_le32(sq, 2U);
    h27_put_le64(sq + 24, data);
    h27_put_le64(sq + 32, base + 0x52000);
    h27_put_le64(ram + 0x52008, data + 1);
    h32_ans_reg(b, 0x24910, 4, 0U);
    CHECK((h27_get_le32(cq + 5 * 16 + 12) >> 17) == 0x13 && payload[0] == 0xa5,
          "misaligned last PRP must reject entire DMA");
    h27_put_le64(sq + 40, lba + 1);
    h32_ans_reg(b, 0x24910, 4, 0U);
    CHECK((h27_get_le32(cq + 6 * 16 + 12) >> 17) == 0x80, "crossed end of file");
    h27_put_le64(sq + 40, UINT64_C(1) << 52);
    h27_put_le32(sq + 48, 0U);
    h32_ans_reg(b, 0x24910, 4, 0U);
    CHECK((h27_get_le32(cq + 7 * 16 + 12) >> 17) == 0x80 && payload[0] == 0xa5,
          "LBA multiplication overflow");
    h32_ans_reg(b, 0x100c, 4, 8U);
    h32_ans_reg(b, 0x28118, 4, 0U);

    /* Six submitters fill all 64 tags. Check every completion once per batch,
     * including the phase transition in the middle of each batch. */
    unsigned completed = 8U;
    for (unsigned round = 0; round < 8; round++) {
        bool write = !(round & 1U);
        for (unsigned tag = 0; tag < 64; tag++) {
            uint8_t *cmd = sq + tag * 64;
            memset(cmd, 0, 64);
            h27_put_le32(cmd, (tag << 16) | (write ? 1U : 2U));
            h27_put_le32(cmd + 4, 1U);
            h27_put_le64(cmd + 24, data + tag * 4096);
            h27_put_le64(cmd + 40, (5ULL << 20) + tag);
            memset(payload + tag * 4096, write ? tag + round + 1U : 0, 4096);
        }
        pthread_t threads[6];
        h32_ans_submitter_t workers[6];
        for (unsigned i = 0; i < 6; i++) {
            workers[i] = (h32_ans_submitter_t){ b, i };
            CHECK(!pthread_create(&threads[i], NULL, h32_ans_submit, &workers[i]), "create submitter");
        }
        for (unsigned i = 0; i < 6; i++) CHECK(!pthread_join(threads[i], NULL), "join submitter");
        uint64_t mask = 0;
        for (unsigned i = 0; i < 64; i++, completed++) {
            uint32_t word = h27_get_le32(cq + (completed % 65) * 16 + 12);
            unsigned tag = word & 0xffffU;
            CHECK(tag < 64 && (word >> 16) == (1U ^ ((completed / 65) & 1U)), "CID/status/phase");
            mask |= 1ULL << tag;
            if (!write) {
                memset(verify, tag + round, 4096);
                CHECK(!memcmp(payload + tag * 4096, verify, 4096), "round %u tag %u readback", round, tag);
            }
            h32_ans_reg(b, 0x28118, 4, tag);
        }
        CHECK(mask == UINT64_MAX, "missing or duplicate completion");
        h32_ans_reg(b, 0x100c, 4, completed % 65);
    }
    vphone_t8110_board_stats_t stats;
    vphone_t8110_board_get_stats(b, &stats);
    CHECK(stats.ans_nvme_reads == 257 && stats.ans_nvme_writes == 258 &&
          stats.ans_nvme_io_errors == 5 && !stats.ans_nvme_queue_errors && !stats.unhandled_mmio,
          "unexpected ANS2 counts after six-thread queue stress");

    /* At 520 completions the head and tail are both zero. Use a small CQ to
     * verify back pressure and resumption of ring commands after an ACK. */
    h32_ans_reg(b, 0x1210, 4, (2U << 16) | 3U);
    h32_ans_reg(b, 0x1008, 4, 3U);
    CHECK(h27_get_le32(cq + 12) == 0x10000U && h27_get_le32(cq + 28) == 0x10001U,
          "ring CQ first two completions");
    h32_ans_reg(b, 0x24910, 4, 3U);
    vphone_t8110_board_get_stats(b, &stats);
    CHECK(stats.ans_nvme_reads == 259 && stats.ans_nvme_queue_errors == 1,
          "full CQ must pause ring and reject extra linear command");
    h32_ans_reg(b, 0x100c, 4, 1U);
    CHECK(h27_get_le32(cq + 44) == 0x10002U, "paused ring command must resume");
    h32_ans_reg(b, 0x100c, 4, 0U);
    h32_ans_reg(b, 0x24910, 4, 4U);
    h32_ans_reg(b, 0x100c, 4, 1U);
    vphone_t8110_board_get_stats(b, &stats);
    CHECK(stats.ans_nvme_reads == 260 && stats.ans_nvme_queue_errors == 3,
          "reject linear slot beyond SQ and acknowledgement beyond CQ tail");

    /* Unsupported and malformed writes must keep the previous contents. */
    h27_put_le32(sq, (1U << 14) | 1U);
    h27_put_le64(sq + 40, lba);
    h32_ans_sgl(sq + 24, data, 4096, 4);
    h32_ans_reg(b, 0x24910, 4, 0U);
    CHECK((h27_get_le32(cq + 12) >> 17) == 0x11, "unsupported keyed descriptor");
    h32_ans_sgl(sq + 24, data, 4095, 0);
    h32_ans_reg(b, 0x24910, 4, 0U);
    CHECK((h27_get_le32(cq + 28) >> 17) == 0x0f, "short SGL");
    h32_ans_reg(b, 0x100c, 4, 2U);
    h32_ans_sgl(sq + 24, data, 4096, 0);
    h27_put_le64(sq + 16, data + 4096);
    h32_ans_reg(b, 0x24910, 4, 0U);
    CHECK((h27_get_le32(cq + 44) >> 17) == 2, "unsupported metadata");
    CHECK(pread(fd, verify, sizeof(verify), (off_t)(lba * 4096)) == sizeof(verify) &&
          !memcmp(verify, expected, sizeof(verify)), "invalid command changed disk contents");
    h27_put_le64(asq + 24, base + cfg.dram_size);
    h32_ans_reg(b, 0x2490c, 4, 0U);
    CHECK((h27_get_le32(ram + 0x20000 + 28) >> 17) == 4, "invalid Identify DMA");

    /* Reproduce both transfer sizes seen during the shared-cache load. The
     * first 64 blocks contain round 6 writes, the rest are sparse zeros. */
    h32_ans_reg(b, 0x100c, 4, 0U);
    memset(sq, 0, 64);
    h27_put_le32(sq, 2U);
    h27_put_le32(sq + 4, 1U);
    h27_put_le64(sq + 24, data + 127 * 4096);
    h27_put_le64(sq + 32, base + 0x52000);
    h27_put_le64(sq + 40, 5ULL << 20);
    for (unsigned i = 1; i < 128; i++)
        h27_put_le64(ram + 0x52000 + (i - 1) * 8, data + (127 - i) * 4096);
    for (unsigned blocks = 64; blocks <= 128; blocks *= 2) {
        memset(payload, 0xaa, 128 * 4096);
        h27_put_le32(sq + 48, blocks - 1);
        h32_ans_reg(b, 0x24910, 4, 0U);
        CHECK((h27_get_le32(cq + (blocks / 64 - 1) * 16 + 12) >> 17) == 0, "large read status");
        for (unsigned i = 0; i < 128; i++) {
            memset(verify, i >= blocks ? 0xaa : (i < 64 ? i + 7 : 0), 4096);
            CHECK(!memcmp(payload + (127 - i) * 4096, verify, 4096), "%u-block read page %u", blocks, i);
        }
    }
    h32_ans_reg(b, 0x100c, 4, 2U);
    h27_put_le32(sq + 48, 128U);
    h32_ans_reg(b, 0x24910, 4, 0U);
    CHECK((h27_get_le32(cq + 44) >> 17) == 2, "reject transfer above MDTS");
    close(fd);
    vphone_t8110_board_destroy(b);
    printf("[PASS] Test 21: H32 ANS2 32 GiB sparse disk, PRP/SGL, bounds and six-thread queue wrap\n");
}

/* Test 18 uses two contiguous pages. Repeat the short read on disjoint
 * destinations and keep the error and byte counts across a cold reset. */
static void test22_ans_scatter_recovery(void) {
    const uint64_t base = VPHONE_T8110_DRAM_BASE;
    const unsigned dst[] = {0x18000, 0x10000, 0x14000};
    uint8_t media[3 * 4096], sentinel[4096];
    for (unsigned i = 0; i < 3; i++) memset(media + i * 4096, 0x31 + i, 4096);
    memset(sentinel, 0xa5, sizeof(sentinel));
    char path[] = "/tmp/vphone_ans_scatter_XXXXXX";
    int fd = mkstemp(path);
    CHECK(fd >= 0 && pwrite(fd, media, sizeof(media), 0) == sizeof(media), "create ANS scatter fixture");
    const vphone_t8110_board_config_t cfg = {
        .dram_size = 4ULL << 20, .headless_cpu_sink = true, .ans_disk_path = path, .ans_disk_readonly = true,
        .ans_timing = {.enabled = true, .first_read_steps = 2}
    };
    vphone_t8110_board_t *b = vphone_t8110_board_create(&cfg, NULL, 0);
    CHECK(b && !unlink(path), "attach ANS scatter fixture");
    uint8_t *ram = vphone_t8110_ram_bytes(vphone_t8110_board_ram(b));
    for (unsigned pass = 0; pass < 2; pass++) {
        ans_start_stepped(b, pass != 0);
        ans_enable_io_queues(b, base, 0);
        uint8_t *sq = ram + 0x8040;
        memset(sq, 0, 64);
        memset(ram + 0xc000, 0, 64);
        h27_put_le32(sq, (1U << 16) | (pass << 14) | 2U);
        h27_put_le32(sq + 4, 1U);
        h27_put_le32(sq + 48, 2U);
        for (unsigned i = 0; i < 3; i++) memcpy(ram + dst[i], sentinel, sizeof(sentinel));
        if (pass) {
            h32_ans_sgl(sq + 24, base + 0x20000, 48, 3);
            for (unsigned i = 0; i < 3; i++) h32_ans_sgl(ram + 0x20000 + i * 16, base + dst[i], 4096, 0);
        } else {
            h27_put_le64(sq + 24, base + dst[0]);
            h27_put_le64(sq + 32, base + 0x20000);
            h27_put_le64(ram + 0x20000, base + dst[1]);
            h27_put_le64(ram + 0x20008, base + dst[2]);
        }
        h32_ans_reg(b, 0x24910, 4, 1U);
        CHECK(vphone_t8110_board_advance_ans(b) && !h27_get_le32(ram + 0xc00c), "early scatter completion");
        CHECK(ftruncate(fd, pass ? 12287 : 4097) == 0 && vphone_t8110_board_advance_ans(b), "short scatter read");
        vphone_t8110_board_stats_t stats;
        vphone_t8110_board_get_stats(b, &stats);
        CHECK(h27_get_le32(ram + 0xc00c) == 0x90001 && stats.ans_nvme_io_errors == pass + 1 &&
              stats.ans_nvme_reads == pass && stats.ans_file_read_bytes == pass * sizeof(media) &&
              !stats.ans_nvme_queue_errors, "short scatter completion, pass %u", pass);
        for (unsigned i = 0; i < 3; i++)
            CHECK(!memcmp(ram + dst[i], sentinel, 4096), "partial scatter DMA, pass %u page %u", pass, i);
        h32_ans_reg(b, 0x100c, 4, 1U);
        h32_ans_reg(b, 0x28118, 4, 1U);
        CHECK(pwrite(fd, media, sizeof(media), 0) == sizeof(media), "restore scatter media");
        h32_ans_reg(b, 0x24910, 4, 1U);
        vphone_t8110_board_get_stats(b, &stats);
        CHECK(h27_get_le32(ram + 0xc01c) == 0x10001 && stats.ans_nvme_cmds == 2 * (pass + 1) &&
              stats.ans_nvme_reads == pass + 1 && stats.ans_file_read_bytes == (pass + 1) * sizeof(media) &&
              stats.ans_nvme_io_errors == pass + 1 && !stats.ans_nvme_queue_errors, "scatter retry, pass %u", pass);
        for (unsigned i = 0; i < 3; i++)
            CHECK(!memcmp(ram + dst[i], media + i * 4096, 4096), "scatter retry page %u", i);
        CHECK(vphone_t8110_board_cold_reset(b, NULL) == 0, "reset with an unclaimed scatter completion");
    }
    close(fd);
    vphone_t8110_board_destroy(b);
    printf("[PASS] Test 22: ANS2 PRP list and SGL short reads, same-tag retry and reset accounting\n");
}

/* Both the original Swift comparison and H32 use 4 KiB logical blocks.
 * Identify and command admission must agree before and after reset. */
static void test23_ans_transfer_limits(void) {
    const uint64_t base = VPHONE_T8110_DRAM_BASE;
    vphone_t8110_board_config_t cfg = {.dram_size = 2U << 20, .headless_cpu_sink = true, .ans_mdts = 8};
    CHECK(!vphone_t8110_board_create(&cfg, NULL, 0), "reject unsupported ANS transfer limit");
    const uint8_t limits[] = {5, 7};
    for (unsigned profile = 0; profile < 2; profile++) {
        const unsigned blocks = 1U << limits[profile];
        cfg.ans_mdts = profile ? 0 : limits[profile];
        vphone_t8110_board_t *b = vphone_t8110_board_create(&cfg, NULL, 0);
        CHECK(b, "create transfer limit board");
        uint8_t *ram = vphone_t8110_ram_bytes(vphone_t8110_board_ram(b));
        uint8_t *sq = ram + 0x8000, *payload = ram + 0x20000;
        for (unsigned pass = 0; pass < 2; pass++) {
            if (pass) CHECK(vphone_t8110_board_cold_reset(b, NULL) == 0, "reset transfer limit board");
            ans_enable_io_queues(b, base, 0);
            memset(ram, 0, 0x20000);
            h27_put_le32(ram, 6U);
            h27_put_le64(ram + 24, base + 0x10000);
            h27_put_le32(ram + 40, 1U);
            h32_ans_reg(b, 0x2490c, 4, 0U);
            CHECK(h27_get_le32(ram + 0x400c) == 0x10000U && ram[0x10000 + 77] == limits[profile],
                  "Identify MDTS %u, pass %u", limits[profile], pass);

            h27_put_le32(sq, 2U);
            h27_put_le32(sq + 4, 1U);
            h27_put_le64(sq + 24, base + 0x20000);
            h27_put_le64(sq + 32, base + 0x10000);
            for (unsigned i = 1; i <= blocks; i++)
                h27_put_le64(ram + 0x10000 + (i - 1) * 8, base + 0x20000 + i * 4096);
            memset(payload, 0xa5, (blocks + 1) * 4096);
            h27_put_le32(sq + 48, blocks);
            h32_ans_reg(b, 0x24910, 4, 0U);
            CHECK(h27_get_le32(ram + 0xc00c) == 0x50000U && payload[4096] == 0xa5,
                  "reject %u blocks at MDTS %u", blocks + 1, limits[profile]);
            h32_ans_reg(b, 0x100c, 4, 1U);
            h32_ans_reg(b, 0x28118, 4, 0U);
            h27_put_le32(sq + 48, blocks - 1);
            h32_ans_reg(b, 0x24910, 4, 0U);
            CHECK(h27_get_le32(ram + 0xc01c) == 0x10000U && !memcmp(payload + 4096, "EFI PART", 8) &&
                  payload[blocks * 4096 - 1] == 0 && payload[blocks * 4096] == 0xa5,
                  "accept %u blocks at MDTS %u", blocks, limits[profile]);
        }
        vphone_t8110_board_destroy(b);
    }
    printf("[PASS] Test 23: ANS2 MDTS 5 and 7, exact limit and one block over across cold reset\n");
}

/* Pause only the submitting thread's fsync of the unlinked scratch image.
 * The timeout releases the old board-wide lock on failure. Success requires
 * a handshake, independent of the duration of the actual disk operation. */
typedef struct {
    vphone_t8110_board_t *board;
    struct stat disk;
    dispatch_semaphore_t entered, resume;
    bool timed_out;
} h32_flush_probe_t;

static _Thread_local h32_flush_probe_t *h32_active_flush;

/* Board code is linked into this executable, so dyld's __interpose section
 * does not redirect its calls. Resolve the system implementation explicitly. */
int fsync(int fd) {
    int (*system_fsync)(int) = dlsym(RTLD_NEXT, "fsync");
    CHECK(system_fsync != NULL, "find system fsync");
    h32_flush_probe_t *p = h32_active_flush;
    struct stat file;
    if (p && fstat(fd, &file) == 0 && file.st_dev == p->disk.st_dev && file.st_ino == p->disk.st_ino) {
        h32_active_flush = NULL;
        dispatch_semaphore_signal(p->entered);
        p->timed_out = dispatch_semaphore_wait(p->resume, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)) != 0;
    }
    return system_fsync(fd);
}

static void *h32_submit_flush(void *arg) {
    h32_flush_probe_t *p = arg;
    h32_active_flush = p;
    h32_ans_reg(p->board, 0x24910, 4, 0U);
    h32_active_flush = NULL;
    return NULL;
}

static void *h32_reset_during_flush(void *arg) {
    CHECK(vphone_t8110_board_cold_reset(arg, NULL) == 0, "cold reset during Flush");
    return NULL;
}

static void h32_check_flush_isolation(vphone_t8110_board_t *b, int fd, uint8_t *sq,
                                      const uint8_t *cq, bool reset_during_flush) {
    h32_flush_probe_t p = {
        .board = b, .entered = dispatch_semaphore_create(0), .resume = dispatch_semaphore_create(0),
    };
    CHECK(p.entered && p.resume && fstat(fd, &p.disk) == 0, "set up ANS2 Flush probe");
    h32_ans_reg(b, 0x100c, 4, 0U);
    h32_ans_reg(b, 0x28118, 4, 0U);
    memset(sq, 0, 64); /* Flush namespace 1 with a unique command ID. */
    h27_put_le32(sq, 0x1234U << 16);
    h27_put_le32(sq + 4, 1U);
    pthread_t submitter;
    CHECK(!pthread_create(&submitter, NULL, h32_submit_flush, &p), "start ANS2 Flush");
    CHECK(!dispatch_semaphore_wait(p.entered, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)),
          "ANS2 Flush did not reach fsync of the scratch disk");
    uint64_t value;
    bool ok = vphone_t8110_board_mmio_read(b, VPHONE_T8110_PMGR_PCPM_CTL_BASE + 0x588, 4, &value) &&
              vphone_t8110_board_mmio_read(b, VPHONE_T8110_PMGR_PCPM_CTL_BASE + 0x20, 4, &value);
    pthread_t resetter;
    if (reset_during_flush) {
        /* The display sink advances under its own lock before reset can
         * acquire the ANS lock. Check for actual overlap with fsync. */
        vphone_display_sink_t *sink = vphone_t8110_board_display_sink(b);
        uint64_t epoch = vphone_display_sink_epoch(sink);
        CHECK(!pthread_create(&resetter, NULL, h32_reset_during_flush, b), "start reset during Flush");
        uint64_t deadline = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + 3 * NSEC_PER_SEC;
        while (vphone_display_sink_epoch(sink) == epoch && clock_gettime_nsec_np(CLOCK_UPTIME_RAW) < deadline)
            usleep(100);
        ok = ok && vphone_display_sink_epoch(sink) > epoch;
    }
    dispatch_semaphore_signal(p.resume);
    CHECK(!pthread_join(submitter, NULL), "join ANS2 Flush");
    if (reset_during_flush) CHECK(!pthread_join(resetter, NULL), "join reset during Flush");
    dispatch_release(p.entered);
    dispatch_release(p.resume);
    CHECK(ok && !p.timed_out, "PMGR or display reset blocked by ANS2 fsync");
    CHECK((h27_get_le32(cq + 12) & 0xfffeffffU) == 0x1234U, "ANS2 Flush completion status or CID");
}

static void test24_ans_flush_isolation(void) {
    const uint64_t base = VPHONE_T8110_DRAM_BASE;
    char path[] = "/tmp/vphone_t8110_flush_XXXXXX";
    int fd = mkstemp(path);
    CHECK(fd >= 0 && ftruncate(fd, 4 * 4096) == 0, "create ANS flush fixture");
    const vphone_t8110_board_config_t cfg = {
        .dram_base = base, .dram_size = 2U << 20, .headless_cpu_sink = true, .ans_disk_path = path,
    };
    vphone_t8110_board_t *b = vphone_t8110_board_create(&cfg, NULL, 0);
    CHECK(!unlink(path) && b, "attach temporary ANS flush image");
    uint8_t *ram = vphone_t8110_ram_bytes(vphone_t8110_board_ram(b));
    for (unsigned pass = 0; pass < 2; pass++) {
        ans_enable_io_queues(b, base, 0);
        memset(ram + 0xc000, 0, 64);
        h32_check_flush_isolation(b, fd, ram + 0x8000, ram + 0xc000, pass != 0);
        if (!pass) CHECK(vphone_t8110_board_cold_reset(b, NULL) == 0, "reset before acknowledging Flush");
        uint64_t ready = 1;
        CHECK(!vphone_t8110_aic2_line_refcount(vphone_t8110_board_aic2(b), VPHONE_T8110_IRQ_ANS_NVME) &&
              vphone_t8110_board_mmio_read(b, VPHONE_T8110_ANS_NVME_BASE + 0x1c, 4, &ready) && !ready,
              "controller still ready after Flush and reset");
        vphone_t8110_board_stats_t stats;
        vphone_t8110_board_get_stats(b, &stats);
        CHECK(stats.cold_resets == pass + 1 && stats.ans_nvme_cmds == pass + 1 &&
              !stats.ans_nvme_io_errors && !stats.ans_nvme_queue_errors,
              "wrong Flush counts after reset %u", pass);
    }
    vphone_t8110_board_destroy(b);
    close(fd);
    printf("[PASS] Test 24: PMGR reads during ANS2 Flush before and after cold reset\n");
}

static void reset_on_ans_wake(void *ctx) {
    vphone_t8110_board_t *b = ctx;
    vphone_t8110_aic2_set_wake_cb(vphone_t8110_board_aic2(b), NULL, NULL);
    CHECK(vphone_t8110_board_cold_reset(b, NULL) == 0, "reset during ANS wake callback");
}

/* A wake callback can reset the board before the remaining bits of a
 * previously sampled interrupt mask have been published. */
static void test25_ans_irq_reset(void) {
    const vphone_t8110_board_config_t cfg = {
        .dram_base = VPHONE_T8110_DRAM_BASE, .dram_size = 2U << 20, .headless_cpu_sink = true,
    };
    vphone_t8110_board_t *b = vphone_t8110_board_create(&cfg, NULL, 0);
    CHECK(b, "create ANS callback board");
    vphone_t8110_aic2_t *aic = vphone_t8110_board_aic2(b);
    const uint32_t irq = VPHONE_T8110_IRQ_ANS_ASC_1;
    CHECK(vphone_t8110_aic2_write(aic, 0x14, 1) &&
          vphone_t8110_aic2_write(aic, VPHONE_T8110_AIC2_HW_MASK_CLR + 4 * (irq / 32), 1U << (irq % 32)),
          "unmask ANS A2I empty");
    vphone_t8110_aic2_set_wake_cb(aic, reset_on_ans_wake, b);
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_ANS_ASC0_BASE + 0x44, 4, 0x10), "request HELLO");
    vphone_t8110_board_stats_t stats;
    vphone_t8110_board_get_stats(b, &stats);
    CHECK(stats.cold_resets == 1 && !stats.ans_rtkit_ready, "missing reset from ANS wake callback");
    CHECK(!vphone_t8110_aic2_line_refcount(aic, VPHONE_T8110_IRQ_ANS_ASC_0) &&
          vphone_t8110_aic2_line_refcount(aic, VPHONE_T8110_IRQ_ANS_ASC_1) == 1 &&
          !vphone_t8110_aic2_line_refcount(aic, VPHONE_T8110_IRQ_ANS_ASC_2) &&
          vphone_t8110_aic2_line_refcount(aic, VPHONE_T8110_IRQ_ANS_ASC_3) == 1,
          "stale HELLO interrupt survived reset in the ANS wake callback");
    ans_start_map(b, true, 2);
    vphone_t8110_board_destroy(b);
    printf("[PASS] Test 25: ANS2 interrupt levels and new HELLO after reset in an AIC wake callback\n");
}

static void test26_usb_dart(void) {
    char err[256] = "";
    vphone_t8110_board_config_t cfg = {
        .dram_size = 16ULL << 20, .headless_cpu_sink = true, .display_width = 64, .display_height = 32,
    };
    vphone_t8110_board_t *b = vphone_t8110_board_create(&cfg, err, sizeof(err));
    CHECK(b != NULL, "Test 26 board_create failed: %s", err);
    const uint64_t dart = VPHONE_T8110_DART_USB_BASE;
    const uint32_t irq = VPHONE_T8110_IRQ_DART_USB;
    vphone_t8110_aic2_t *aic = vphone_t8110_board_aic2(b);
    vphone_t8110_ram_t *mem = vphone_t8110_board_ram(b);
    const uint64_t base = vphone_t8110_ram_base(mem), end = base + vphone_t8110_ram_size(mem);
    uint8_t *ram = vphone_t8110_ram_bytes(mem);
    const uint8_t payload[8] = { 0x41, 2, 3, 4, 5, 6, 7, 0xff };
    uint8_t out[8] = {0};
    uint64_t v;
    CHECK(vphone_t8110_board_mmio_read(b, dart + 0xc, 4, &v) && v == 0x00100010U, "USB DART sid-count");
    CHECK(!vphone_t8110_usb_dma_read(b, base, out, 8) &&
          vphone_t8110_board_mmio_write(b, dart + 0x1000, 4, 2) &&
          vphone_t8110_board_mmio_write(b, dart + 0xc00, 4, 1) &&
          !vphone_t8110_usb_dma_write(b, base, payload, 8), "USB must not fall back to mapper-usbdev");
    CHECK(vphone_t8110_board_mmio_write(b, dart + 0x100c, 4, 2) &&
          !vphone_t8110_usb_dma_read(b, base, out, 8) &&
          vphone_t8110_board_mmio_write(b, dart + 0xc00, 4, 8) &&
          vphone_t8110_usb_dma_write(b, end - 8, payload, 8) &&
          vphone_t8110_usb_dma_read(b, end - 8, out, 8) && !memcmp(out, payload, 8), "SID 3 explicit bypass");
    CHECK(!vphone_t8110_usb_dma_read(b, base - 1, out, 8) &&
          !vphone_t8110_usb_dma_read(b, end - 7, out, 8) &&
          !vphone_t8110_usb_dma_write(b, UINT64_MAX - 2, payload, 8) &&
          !vphone_t8110_usb_dma_write(b, base, NULL, 8) &&
          !vphone_t8110_usb_dma_read(b, base, out, 0) &&
          !vphone_t8110_usb_dma_read(b, base, out, SIZE_MAX), "USB DMA argument and RAM bounds");
    CHECK(vphone_t8110_board_mmio_write(b, dart + 0x100c, 4, 3) &&
          !vphone_t8110_usb_dma_read(b, base, out, 8) &&
          vphone_t8110_board_mmio_write(b, dart + 0x100c, 4, 0x100) &&
          !vphone_t8110_usb_dma_read(b, base, out, 8), "invalid TCR must not select bypass");

    /* Span two L1 entries and non-contiguous output pages. */
    const uint64_t va = 0x2000000ULL - 3U;
    const uint64_t full = (0xfffULL << 40) | 1U;
    uint64_t *root = (uint64_t *)(ram + 0x4000), *l2a = (uint64_t *)(ram + 0x8000);
    uint64_t *l2b = (uint64_t *)(ram + 0xc000);
    root[0] = ((base + 0x8000) >> 4) | 1U;
    root[1] = ((base + 0xc000) >> 4) | 1U;
    l2a[2047] = ((base + 0x10000) >> 4) | full;
    l2b[0] = ((base + 0x18000) >> 4) | full;
    CHECK(vphone_t8110_board_mmio_write(b, dart + 0x100c, 4, 5) &&
          vphone_t8110_board_mmio_write(b, dart + 0x140c, 4, ((base + 0x4000) >> 12) | 1U) &&
          vphone_t8110_usb_dma_write(b, va, payload, 8) &&
          !memcmp(ram + 0x13ffd, payload, 3) && !memcmp(ram + 0x18000, payload + 3, 5),
          "USB DART split write");
    memset(out, 0, sizeof(out));
    CHECK(vphone_t8110_usb_dma_read(b, va, out, 8) && !memcmp(out, payload, 8) &&
          !vphone_t8110_usb_dma_read(b, va + (1ULL << 36), out, 8) &&
          !vphone_t8110_usb_dma_read(b, 0xffff3fffU, out, 8), "USB DART read and IOVA aperture");
    l2b[0] |= 4U;
    memset(out, 0xee, sizeof(out));
    CHECK(!vphone_t8110_usb_dma_write(b, va, out, 8) &&
          !memcmp(ram + 0x13ffd, payload, 3) && !memcmp(ram + 0x18000, payload + 3, 5) &&
          vphone_t8110_board_mmio_read(b, dart + 0x100, 4, &v) && v == 0x90300010U &&
          vphone_t8110_board_mmio_read(b, dart + 0x170, 4, &v) && v == va + 3 &&
          vphone_t8110_aic2_line_refcount(aic, irq) == 1, "USB second PTE read-only, no partial write");
    CHECK(vphone_t8110_usb_dma_read(b, va, out, 8) && !memcmp(out, payload, 8) &&
          vphone_t8110_board_mmio_write(b, dart + 0x104, 4, 16) &&
          !vphone_t8110_aic2_line_refcount(aic, irq), "USB fault masking");
    l2b[0] ^= 4U | 8U;
    memset(out, 0xee, sizeof(out));
    CHECK(!vphone_t8110_usb_dma_read(b, va, out, 8) && out[0] == 0xee && out[7] == 0xee &&
          vphone_t8110_board_mmio_read(b, dart + 0x1c0, 4, &v) && v == 8 &&
          vphone_t8110_board_mmio_write(b, dart + 0x104, 4, 0) &&
          vphone_t8110_aic2_line_refcount(aic, irq) == 1 &&
          vphone_t8110_board_mmio_write(b, dart + 0x100, 4, 0x80000000U) &&
          !vphone_t8110_aic2_line_refcount(aic, irq), "USB read denied, secondary, unmask and W1C");
    l2b[0] = (end >> 4) | full;
    CHECK(!vphone_t8110_usb_dma_write(b, va, payload, 8), "USB output outside RAM");
    l2b[0] = ((base + 0x18000) >> 4) | full | (1ULL << 38);
    CHECK(!vphone_t8110_usb_dma_write(b, va, payload, 8), "USB PA beyond 42 bits cannot alias RAM");
    l2b[0] = ((base + 0x18000) >> 4) | 1U;
    CHECK(!vphone_t8110_usb_dma_read(b, va, out, 8), "USB partial subpage unsupported");
    root[1] = (end >> 4) | 1U;
    CHECK(!vphone_t8110_usb_dma_read(b, va, out, 8) &&
          vphone_t8110_board_mmio_write(b, dart + 0x140c, 4, (end >> 12) | 1U) &&
          !vphone_t8110_usb_dma_read(b, va, out, 8), "USB table bounds");
    /* More than four spans exercises the heap path for large bulk transfers. */
    root[1] = ((base + 0xc000) >> 4) | 1U;
    for (unsigned i = 0; i < 5; ++i) l2b[i] = ((base + 0x40000 + i * 0x8000) >> 4) | full;
    uint8_t *bulk = malloc(0x10008);
    CHECK(bulk != NULL, "USB bulk test buffer");
    for (size_t i = 0; i < 0x10008; i++) bulk[i] = (uint8_t)(i ^ (i >> 14));
    CHECK(vphone_t8110_board_mmio_write(b, dart + 0x140c, 4, ((base + 0x4000) >> 12) | 1U) &&
          vphone_t8110_board_mmio_write(b, dart + 0x100c, 4, 1) &&
          vphone_t8110_usb_dma_write(b, va + 3, bulk, 0x10008), "USB five-page write");
    memset(bulk, 0, 0x10008);
    CHECK(vphone_t8110_usb_dma_read(b, va + 3, bulk, 0x10008), "USB five-page read");
    for (size_t i = 0; i < 0x10008; i++) CHECK(bulk[i] == (uint8_t)(i ^ (i >> 14)), "USB byte %zu", i);
    free(bulk);
    CHECK(vphone_t8110_board_mmio_write(b, dart + 0x100, 4, 0x80000000U) &&
          vphone_t8110_board_mmio_write(b, dart + 0x1c0, 4, 8) &&
          vphone_t8110_board_mmio_write(b, dart + 0xc20, 4, 9) &&
          !vphone_t8110_aic2_line_refcount(aic, irq), "USB DART reset");
    vphone_t8110_board_destroy(b);
    printf("[PASS] Test 26: USB DART SID 3, mapping bounds, fault IRQ and five-page DMA\n");
}

/* Test 27. Only MMIO and guest RAM drive the D16AP side of the transfer.
 * The USB host uses its regular reset and control request entry points. */
enum {
    DRD_EVENT_ADDR = 0xc400, DRD_EVENT_SIZE = 0xc408, DRD_EVENT_COUNT = 0xc40c,
    DRD_DCTL = 0xc704, DRD_DEVTEN = 0xc708, DRD_DSTS = 0xc70c,
    DRD_IRQ = 0x30b, DRD_RING_IOVA = 0x40000, DRD_TRB_IOVA = 0x50000, DRD_BUF_IOVA = 0x54000,
};

static void drd_write(vphone_t8110_board_t *b, uint32_t off, uint32_t value) {
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_USB_DRD_BASE + off, 4, value), "DRD write +%x", off);
}

static uint32_t drd_read(vphone_t8110_board_t *b, uint32_t off) {
    uint64_t value;
    CHECK(vphone_t8110_board_mmio_read(b, VPHONE_T8110_USB_DRD_BASE + off, 4, &value), "DRD read +%x", off);
    return (uint32_t)value;
}

static void drd_command(vphone_t8110_board_t *b, unsigned ep, uint32_t cmd, uint32_t param1) {
    uint32_t reg = 0xc800 + ep * 16;
    drd_write(b, reg + 4, param1);
    drd_write(b, reg + 8, 0);
    drd_write(b, reg + 12, cmd | (1U << 10));
    CHECK(!(drd_read(b, reg + 12) & 0xf400U), "DRD ep%u command %x", ep, cmd);
}

typedef struct {
    vphone_usb_t *usb;
    uint8_t data[8];
    uint32_t transferred;
    int32_t result;
} drd_request_t;

static void *drd_get_descriptor(void *arg) {
    drd_request_t *req = arg;
    req->result = vphone_usb_int_do_control_transfer(req->usb, 0x80, 6, 0x100, 0, req->data,
                                                     sizeof(req->data), 5000, &req->transferred);
    return NULL;
}

static void drd_wait_count(vphone_t8110_board_t *b, unsigned ring, uint32_t expected) {
    uint64_t deadline = clock_gettime_nsec_np(CLOCK_MONOTONIC) + 3000000000ULL;
    while (drd_read(b, DRD_EVENT_COUNT + ring * 16) != expected) {
        CHECK(clock_gettime_nsec_np(CLOCK_MONOTONIC) < deadline, "DRD ring %u expected %u bytes", ring, expected);
        sched_yield();
    }
}

static void *drd_pending_bulk_in(void *arg) {
    drd_request_t *req = arg;
    req->result = vphone_usb_int_do_bulk_transfer(req->usb, 0x81, req->data, sizeof(req->data),
                                                  5000, &req->transferred);
    return NULL;
}

static void test27_usb_drd(void) {
    char err[256] = "";
    vphone_t8110_board_config_t cfg = {
        .dram_size = 16ULL << 20, .headless_cpu_sink = true, .display_width = 64, .display_height = 32,
    };
    vphone_t8110_board_t *b = vphone_t8110_board_create(&cfg, err, sizeof(err));
    vphone_usb_t *usb = vphone_usb_create(NULL, NULL, 0, NULL, NULL);
    CHECK(b && usb && vphone_t8110_board_attach_usb(b, usb), "DRD attach: %s", err);
    vphone_t8110_aic2_t *aic = vphone_t8110_board_aic2(b);
    vphone_t8110_ram_t *mem = vphone_t8110_board_ram(b);
    uint64_t base = vphone_t8110_ram_base(mem), dart = VPHONE_T8110_DART_USB_BASE;
    uint8_t *ram = vphone_t8110_ram_bytes(mem);
    uint64_t *root = (uint64_t *)(ram + 0x4000), *pt = (uint64_t *)(ram + 0x8000);
    uint32_t *events[4];
    /* Four rings, TRBs and payloads occupy six consecutive IOVAs backed
     * by disjoint guest physical pages. No direct physical fallback. */
    root[0] = ((base + 0x8000) >> 4) | 1U;
    for (unsigned i = 0; i < 6; ++i)
        pt[(DRD_RING_IOVA >> 14) + i] = ((base + 0x10000 + i * 0x8000) >> 4) | (0xfffULL << 40) | 1U;
    CHECK(vphone_t8110_board_mmio_write(b, dart + 0x140c, 4, ((base + 0x4000) >> 12) | 1U) &&
          vphone_t8110_board_mmio_write(b, dart + 0x100c, 4, 1), "DRD DART TTBR/TCR");
    CHECK(vphone_t8110_aic2_write(aic, 0x14, 1) &&
          vphone_t8110_aic2_write(aic, VPHONE_T8110_AIC2_HW_MASK_CLR + 4 * (DRD_IRQ / 32),
                                  15U << (DRD_IRQ % 32)), "DRD AIC enable");
    for (unsigned i = 0; i < 4; ++i) {
        events[i] = (uint32_t *)(ram + 0x10000 + i * 0x8000);
        drd_write(b, DRD_EVENT_ADDR + 16 * i, DRD_RING_IOVA + 0x4000 * i);
        drd_write(b, DRD_EVENT_ADDR + 16 * i + 4, 0);
        drd_write(b, DRD_EVENT_SIZE + 16 * i, i == 0 ? 8 : 16);
    }
    CHECK((drd_read(b, 0x10020) & (1U << 30)) &&
          vphone_usb_int_do_bus_reset(usb, 100) == VPHONE_USB_STATUS_NO_DEVICE, "DRD PHY ready, halted");
    drd_write(b, DRD_DEVTEN, 6);
    drd_write(b, DRD_DCTL, 1U << 31);
    CHECK(vphone_usb_int_do_bus_reset(usb, 100) == VPHONE_USB_STATUS_IO_ERROR &&
          !drd_read(b, DRD_EVENT_COUNT) && !vphone_t8110_board_irq_pending(b), "DRD requires DART SID 3");
    CHECK(vphone_t8110_board_mmio_write(b, dart + 0xc00, 4, 8) &&
          vphone_usb_int_do_bus_reset(usb, 100) == VPHONE_USB_STATUS_OK &&
          events[0][0] == 0x101 && events[0][1] == 0x201 && drd_read(b, DRD_EVENT_COUNT) == 8,
          "DRD USBReset and ConnectDone");
    CHECK(vphone_usb_int_do_bus_reset(usb, 100) == VPHONE_USB_STATUS_IO_ERROR &&
          drd_read(b, DRD_EVENT_COUNT) == 8, "full DRD ring cannot overwrite unread events");
    drd_write(b, DRD_EVENT_COUNT, 12);
    CHECK(drd_read(b, DRD_EVENT_COUNT) == 8, "DRD excess ACK");
    drd_write(b, DRD_EVENT_COUNT, 4);
    CHECK(drd_read(b, DRD_EVENT_COUNT) == 4 && vphone_t8110_board_irq_pending(b), "DRD partial ACK");
    CHECK(vphone_usb_int_do_bus_reset(usb, 100) == VPHONE_USB_STATUS_IO_ERROR &&
          drd_read(b, DRD_EVENT_COUNT) == 4, "DRD reset needs room for both events");
    drd_write(b, DRD_EVENT_SIZE, (1U << 31) | 8U);
    CHECK(!vphone_t8110_board_irq_pending(b) && drd_read(b, DRD_EVENT_COUNT) == 4, "DRD masked ring");
    drd_write(b, DRD_EVENT_SIZE, 8);
    for (unsigned i = 1; i < 4; ++i) {
        drd_command(b, i, 0x101, i); /* DEPCFG with command completion on ring i */
        CHECK(events[i][0] == (0x010001c0U | (i << 1)) && drd_read(b, DRD_EVENT_COUNT + 16 * i) == 4,
              "DRD command completion ring %u", i);
    }
    for (unsigned i = 0; i < 4; ++i) {
        uint32_t event;
        CHECK(vphone_t8110_aic2_read(aic, VPHONE_T8110_AIC2_IACK_OFFSET, &event) &&
              event == (0x10000U | (DRD_IRQ + i)), "DRD IRQ %u", i);
        drd_write(b, DRD_EVENT_COUNT + 16 * i, 4);
        CHECK(!vphone_t8110_aic2_line_refcount(aic, DRD_IRQ + i), "DRD ring %u ACK deassert", i);
    }
    CHECK(!vphone_t8110_board_irq_pending(b) && vphone_usb_int_do_bus_reset(usb, 100) == VPHONE_USB_STATUS_OK,
          "DRD ring wrap");
    drd_write(b, DRD_DCTL, 1U << 30);
    CHECK(!drd_read(b, DRD_DCTL) && (drd_read(b, DRD_DSTS) & (1U << 22)) &&
          !drd_read(b, DRD_EVENT_COUNT) && !vphone_t8110_aic2_line_refcount(aic, DRD_IRQ) &&
          vphone_usb_int_do_bus_reset(usb, 100) == VPHONE_USB_STATUS_NO_DEVICE, "DRD soft reset");

    /* Serve GET_DESCRIPTOR using EP0 OUT setup, EP0 IN data and EP0 OUT
     * status. Post each subsequent TRB only after observing XferNotReady. */
    typedef struct { uint64_t addr; uint32_t len, ctl; } test_trb_t;
    test_trb_t *trb = (test_trb_t *)(ram + 0x30000);
    uint8_t *buf = ram + 0x38000;
    const uint8_t setup[8] = { 0x80, 6, 0, 1, 0, 0, 8, 0 };
    const uint8_t descriptor[8] = { 18, 1, 0, 2, 0, 0, 0, 64 };
    memcpy(buf + 64, descriptor, 8);
    drd_write(b, DRD_DCTL, 1U << 31);
    drd_write(b, 0xc720, 3);
    drd_command(b, 0, 1, 1);
    drd_command(b, 1, 1, 2);
    trb[0] = (test_trb_t){ DRD_BUF_IOVA, 8, 0x823 };
    trb[1] = (test_trb_t){ DRD_BUF_IOVA + 64, 8, 0x853 };
    trb[2] = (test_trb_t){ 0, 0, 0x843 };
    drd_command(b, 0, 6, DRD_TRB_IOVA);
    /* Fill the ring before SETUP. No DMA or ownership change is allowed
     * until the guest makes space. Retry the very same TRB after ACK. */
    for (unsigned i = 0; i < 4; ++i) drd_command(b, 0, 0x101, 1);
    memset(buf, 0xa5, 8);
    CHECK(drd_read(b, DRD_EVENT_COUNT + 16) == 16 &&
          vphone_usb_int_do_control_transfer(usb, 0, 5, 1, 0, NULL, 0, 10, NULL) == VPHONE_USB_STATUS_TIMEOUT &&
          trb[0].ctl == 0x823 && trb[0].len == 8 && buf[0] == 0xa5 && buf[7] == 0xa5,
          "DRD full event ring preserves SETUP and buffer");
    drd_write(b, DRD_EVENT_COUNT + 16, 16);
    drd_request_t req = {.usb = usb};
    pthread_t worker;
    CHECK(!pthread_create(&worker, NULL, drd_get_descriptor, &req), "DRD start EP0");
    drd_wait_count(b, 2, 4);
    CHECK(!memcmp(buf, setup, 8) && events[2][0] == 0x10c2, "EP0 setup and IN data request");
    drd_command(b, 1, 6, DRD_TRB_IOVA + 16);
    drd_wait_count(b, 1, 8);
    CHECK(events[1][1] == 0x20c0, "EP0 OUT status request");
    drd_command(b, 0, 6, DRD_TRB_IOVA + 32);
    CHECK(!pthread_join(worker, NULL) && req.result == VPHONE_USB_STATUS_OK && req.transferred == 8 &&
          !memcmp(req.data, descriptor, 8), "DRD EP0 descriptor result");
    for (unsigned i = 0; i < 3; ++i)
        CHECK(!(trb[i].ctl & 1U) && !trb[i].len, "DRD EP0 TRB %u ownership and residual", i);
    CHECK(events[1][0] == 0xc040 && events[2][1] == 0xc042 && events[1][2] == 0xc040,
          "DRD EP0 setup/data/status completion events");
    drd_write(b, DRD_EVENT_COUNT + 16, 12);
    drd_write(b, DRD_EVENT_COUNT + 32, 8);
    CHECK(vphone_usb_int_do_control_transfer(usb, 0, 5, 1, 0, NULL, 0, 10, NULL) == VPHONE_USB_STATUS_TIMEOUT &&
          !drd_read(b, DRD_EVENT_COUNT + 16), "DRD missing SETUP timeout");

    /* EP1 IN is physical endpoint 3. XferNotReady establishes that the
     * old request is blocked before the reset. A bus reset leaves RUN
     * asserted, so the waiter must detect a generation change. Also try
     * disconnect and soft reset, immediately followed by RUN. */
    drd_write(b, DRD_EVENT_SIZE + 48, 4); /* One event per wrap on ring 3. */
    for (unsigned mode = 0; mode < 3; ++mode) {
        drd_write(b, 0xc720, 0xb);
        drd_command(b, 3, 1, 3U | (1U << 10));
        drd_request_t old = {.usb = usb};
        CHECK(!pthread_create(&worker, NULL, drd_pending_bulk_in, &old), "DRD pending bulk IN");
        drd_wait_count(b, 3, 4);
        CHECK(events[3][0] == 0xc6, "DRD EP1 IN XferNotReady");
        drd_write(b, DRD_EVENT_COUNT + 48, 4);
        if (mode == 0) {
            CHECK(vphone_usb_int_do_bus_reset(usb, 100) == VPHONE_USB_STATUS_OK, "DRD reset while bulk waits");
            drd_write(b, DRD_EVENT_COUNT, 8);
        } else {
            drd_write(b, DRD_DCTL, mode == 1 ? 0 : (1U << 30));
            drd_write(b, DRD_DCTL, 1U << 31);
            drd_write(b, 0xc720, 0xb);
            drd_command(b, 3, 1, 3U | (1U << 10));
        }
        trb[3] = (test_trb_t){ DRD_BUF_IOVA + 64, 8, 0x813 };
        drd_command(b, 3, 6, DRD_TRB_IOVA + 48);
        CHECK(!pthread_join(worker, NULL) && old.result == VPHONE_USB_STATUS_NO_DEVICE && !old.transferred &&
              !memcmp(old.data, (uint8_t[8]){0}, 8) && (trb[3].ctl & 1) && trb[3].len == 8 &&
              !drd_read(b, DRD_EVENT_COUNT + 48), "DRD stale bulk request consumed new TRB (mode=%u)", mode);
        uint8_t data[8];
        uint32_t n = 0;
        CHECK(vphone_usb_int_do_bulk_transfer(usb, 0x81, data, 8, 100, &n) == VPHONE_USB_STATUS_OK &&
              n == 8 && !memcmp(data, descriptor, 8) && !(trb[3].ctl & 1) && !trb[3].len &&
              drd_read(b, DRD_EVENT_COUNT + 48) == 4 && events[3][0] == 0xc046,
              "DRD new bulk request failed (mode=%u)", mode);
        drd_write(b, DRD_EVENT_COUNT + 48, 4);
    }
    drd_command(b, 0, 1, 1);
    drd_command(b, 1, 1, 2);

    trb[0] = (test_trb_t){ DRD_BUF_IOVA, 8, 0x823 };
    drd_command(b, 0, 6, DRD_TRB_IOVA);
    CHECK(!pthread_create(&worker, NULL, drd_get_descriptor, &req), "DRD start pending EP0");
    drd_wait_count(b, 2, 4);
    vphone_t8110_board_stop_usb(b);
    CHECK(!pthread_join(worker, NULL) && req.result == VPHONE_USB_STATUS_NO_DEVICE && !req.transferred &&
          vphone_usb_int_do_bus_reset(usb, 100) == VPHONE_USB_STATUS_NO_DEVICE, "DRD stop cancels EP0");
    for (unsigned i = 0; i < 4; ++i)
        CHECK(!vphone_t8110_aic2_line_refcount(aic, DRD_IRQ + i), "DRD stop deasserts IRQ %u", i);
    vphone_usb_destroy(usb);
    vphone_t8110_board_destroy(b);
    printf("[PASS] Test 27: D16AP USB DRD DART, 4 IRQ rings, reset, EP0, timeout and stop\n");
}

static vphone_t8110_board_t *drd_test_board(vphone_usb_t **host) {
    const vphone_t8110_board_config_t cfg = {
        .dram_size = 2U << 20, .headless_cpu_sink = true, .display_width = 64, .display_height = 32,
    };
    vphone_t8110_board_t *b = vphone_t8110_board_create(&cfg, NULL, 0);
    *host = vphone_usb_create(NULL, NULL, 0, NULL, NULL);
    CHECK(b && *host && vphone_t8110_board_attach_usb(b, *host), "DRD test board");
    vphone_t8110_aic2_t *aic = vphone_t8110_board_aic2(b);
    const unsigned first = VPHONE_T8110_IRQ_DART_USB;
    CHECK(vphone_t8110_aic2_write(aic, 0x14, 1) &&
          vphone_t8110_aic2_write(aic, VPHONE_T8110_AIC2_HW_MASK_CLR + 4 * (first / 32),
                                  31U << (first % 32)), "enable USB and DART interrupts");
    return b;
}

static void drd_start_ring(vphone_t8110_board_t *b, uint64_t addr, uint32_t tcr) {
    const uint64_t dart = VPHONE_T8110_DART_USB_BASE;
    CHECK(vphone_t8110_board_mmio_write(b, dart + 0x100c, 4, tcr) &&
          vphone_t8110_board_mmio_write(b, dart + 0xc00, 4, 8), "enable DART stream 3");
    drd_write(b, DRD_EVENT_ADDR, (uint32_t)addr);
    drd_write(b, DRD_EVENT_ADDR + 4, (uint32_t)(addr >> 32));
    drd_write(b, DRD_EVENT_SIZE, 16);
    drd_write(b, DRD_DEVTEN, 6);
    drd_write(b, DRD_DCTL, 1U << 31);
}

static void test28_usb_cold_reset(void) {
    vphone_usb_t *host;
    vphone_t8110_board_t *b = drd_test_board(&host);
    const uint64_t base = vphone_t8110_ram_base(vphone_t8110_board_ram(b));
    const uint64_t dart = VPHONE_T8110_DART_USB_BASE;
    uint8_t *ram = vphone_t8110_ram_bytes(vphone_t8110_board_ram(b));
    CHECK(!vphone_t8110_board_attach_usb(b, host) && !t8110_drd_create(b, host), "duplicate DRD attachment");
    drd_start_ring(b, base + 0x4000, 2);
    drd_write(b, 0xc720, 0xb);
    drd_command(b, 3, 1, 1U << 10);
    drd_request_t old = {.usb = host};
    pthread_t worker;
    CHECK(!pthread_create(&worker, NULL, drd_pending_bulk_in, &old), "pending bulk before cold reset");
    drd_wait_count(b, 0, 4);
    uint64_t value;
    vphone_t8110_aic2_t *aic = vphone_t8110_board_aic2(b);
    CHECK(vphone_t8110_board_mmio_write(b, dart + 0x100c, 4, 1) &&
          !vphone_t8110_usb_dma_read(b, DRD_BUF_IOVA, &value, sizeof(value)) &&
          vphone_t8110_aic2_line_refcount(aic, VPHONE_T8110_IRQ_DART_USB) == 1 &&
          vphone_t8110_aic2_line_refcount(aic, DRD_IRQ) == 1, "pending DRD and DART IRQs");
    CHECK(!vphone_t8110_board_cold_reset(b, NULL) && !drd_read(b, DRD_DCTL) &&
          !drd_read(b, DRD_EVENT_ADDR) && !drd_read(b, DRD_EVENT_COUNT) &&
          !drd_read(b, DRD_EVENT_SIZE) && !drd_read(b, 0xc720), "DRD state survived board cold reset");
    CHECK(!pthread_join(worker, NULL) && old.result == VPHONE_USB_STATUS_NO_DEVICE && !old.transferred,
          "cold reset must retire the old USB request");
    CHECK(!vphone_t8110_board_irq_pending(b) && !vphone_t8110_aic2_line_refcount(aic, DRD_IRQ) &&
          !vphone_t8110_aic2_line_refcount(aic, VPHONE_T8110_IRQ_DART_USB) &&
          vphone_t8110_board_mmio_read(b, dart + 0x100, 4, &value) && !value &&
          vphone_t8110_board_mmio_read(b, dart + 0x100c, 4, &value) && !value &&
          vphone_t8110_board_mmio_read(b, dart + 0xc, 4, &value) && value == 0x00100010U &&
          vphone_usb_int_do_bus_reset(host, 100) == VPHONE_USB_STATUS_NO_DEVICE, "stale DART or host state");
    drd_start_ring(b, base + 0x8000, 2);
    CHECK(vphone_usb_int_do_bus_reset(host, 100) == VPHONE_USB_STATUS_OK &&
          drd_read(b, DRD_EVENT_COUNT) == 8 && !memcmp(ram + 0x8000, (uint32_t[]){0x101, 0x201}, 8) &&
          !memcmp(ram + 0x4000, (uint32_t[]){0xc6, 0}, 8), "DRD restart reused the old ring");
    vphone_t8110_board_stop_usb(b);
    vphone_usb_destroy(host);
    vphone_t8110_board_destroy(b);
    printf("[PASS] Test 28: cold reset retires USB bulk, clears DART and IRQs, then restarts on a new ring\n");
}

typedef struct {
    vphone_t8110_board_t *board;
    vphone_usb_t *host;
    dispatch_semaphore_t done;
    uint32_t count, wakes;
    bool fault, bulk;
    int32_t result;
} drd_wake_probe_t;

static void drd_wake_reset(void *ctx) {
    drd_wake_probe_t *p = ctx;
    vphone_t8110_aic2_t *aic = vphone_t8110_board_aic2(p->board);
    vphone_t8110_aic2_set_wake_cb(aic, NULL, NULL);
    p->wakes++;
    p->count = drd_read(p->board, DRD_EVENT_COUNT);
    p->fault = vphone_t8110_aic2_line_refcount(aic, VPHONE_T8110_IRQ_DART_USB) != 0;
    CHECK(!vphone_t8110_board_cold_reset(p->board, NULL), "cold reset in USB wake");
}

static void *drd_wake_worker(void *ctx) {
    drd_wake_probe_t *p = ctx;
    if (p->bulk) {
        drd_request_t pending = {.usb = p->host};
        drd_pending_bulk_in(&pending);
        p->result = pending.result;
    } else {
        p->result = vphone_usb_int_do_bus_reset(p->host, 100);
    }
    dispatch_semaphore_signal(p->done);
    return NULL;
}

static void test29_usb_irq_reset(void) {
    vphone_usb_t *host;
    vphone_t8110_board_t *b = drd_test_board(&host);
    uint64_t base = vphone_t8110_ram_base(vphone_t8110_board_ram(b));
    for (unsigned mode = 0; mode < 3; mode++) {
        const bool fault = mode == 1, bulk = mode == 2;
        drd_start_ring(b, fault ? DRD_RING_IOVA : base + 0x4000, fault ? 1 : 2);
        if (bulk) {
            drd_write(b, 0xc720, 0xb);
            drd_command(b, 3, 1, 1U << 10);
        }
        drd_wake_probe_t p = {.board = b, .host = host, .done = dispatch_semaphore_create(0), .bulk = bulk};
        vphone_t8110_aic2_set_wake_cb(vphone_t8110_board_aic2(b), drd_wake_reset, &p);
        pthread_t thread;
        CHECK(!pthread_create(&thread, NULL, drd_wake_worker, &p), "start USB wake probe");
        CHECK(!dispatch_semaphore_wait(p.done, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)),
              "USB wake blocked on controller access (mode=%u)", mode);
        CHECK(!pthread_join(thread, NULL) && p.wakes == 1 && p.fault == fault &&
              p.count == (fault ? 0U : bulk ? 4U : 8U) && p.result == VPHONE_USB_STATUS_NO_DEVICE &&
              !vphone_t8110_board_irq_pending(b) && !drd_read(b, DRD_DCTL) && !drd_read(b, DRD_EVENT_COUNT),
              "stale USB completion or IRQ after reset in wake (mode=%u)", mode);
        dispatch_release(p.done);
    }
    vphone_t8110_board_stop_usb(b);
    vphone_usb_destroy(host);
    vphone_t8110_board_destroy(b);
    printf("[PASS] Test 29: cold reset in DRD event, DART fault and bulk wait wake callbacks\n");
}

enum { test30_ipi_rounds = 4096 };
typedef struct {
    vphone_t8110_board_t *board;
    _Atomic unsigned start, done;
} test30_ipi_sender_t;

static void *test30_ipi_send(void *arg) {
    test30_ipi_sender_t *sender = arg;
    for (unsigned i = 1; i <= test30_ipi_rounds; i++) {
        /* Alternate local CPU4 and global CPU0 sends to CPU5. */
        bool local = (i & 1U) != 0;
        vphone_t8110_sysreg_trap_t send = {
            .cpu_id = local ? 4U : 0U, .op0 = 3U, .op1 = 5U, .crn = 15U, .crm = 0U, .op2 = local ? 0U : 1U,
        };
        uint64_t value = local ? 1ULL : (1ULL << 16) | 1ULL;
        while (atomic_load(&sender->start) != i) sched_yield();
        CHECK(vphone_t8110_board_dispatch_sysreg(sender->board, &send, &value), "send IPI to cpu5");
        atomic_store(&sender->done, i);
    }
    return NULL;
}

static void test30_ipi_status(void) {
    test7_cb_ctx_t cb = {0};
    const vphone_t8110_board_config_t cfg = {
        .dram_size = 2U << 20, .headless_cpu_sink = true, .display_width = 64, .display_height = 32,
        .enable_ap_sysregs = true,
    };
    vphone_t8110_board_t *b = vphone_t8110_board_create(&cfg, NULL, 0);
    CHECK(b, "Test 30 board_create");
    vphone_t8110_aic2_t *aic = vphone_t8110_board_aic2(b);
    vphone_t8110_ap_sysregs_t *sr = vphone_t8110_board_ap_sysregs(b);
    vphone_t8110_ap_sysregs_set_wake_cb(sr, test7_on_ipi_wake, &cb);
    CHECK(!vphone_t8110_board_irq_target(NULL, 0) &&
          !vphone_t8110_board_irq_target(b, VPHONE_T8110_AP_SYSREGS_MAX_CPUS), "invalid IRQ target");
    vphone_t8110_sysreg_trap_t ipi_local = { .cpu_id = 0U, .op0 = 3U, .op1 = 5U, .crn = 15U, .crm = 0U, .op2 = 0U, .is_read = false };
    uint64_t sv = 2ULL; /* E-cluster cpu0 -> cpu2 */
    CHECK(vphone_t8110_board_dispatch_sysreg(b, &ipi_local, &sv), "IPI_RR_LOCAL cpu0->cpu2");
    CHECK(vphone_t8110_ap_sysregs_ipi_pending(sr, 2U) && !vphone_t8110_ap_sysregs_ipi_pending(sr, 1U), "cpu2 IPI pending");
    vphone_t8110_sysreg_trap_t ipi_global = { .cpu_id = 0U, .op0 = 3U, .op1 = 5U, .crn = 15U, .crm = 0U, .op2 = 1U, .is_read = false };
    sv = (1ULL << 16) | 1ULL; /* cluster 1, core 1 -> cpu5 */
    CHECK(vphone_t8110_board_dispatch_sysreg(b, &ipi_global, &sv), "IPI_RR_GLOBAL cpu0->cpu5");
    CHECK(vphone_t8110_ap_sysregs_ipi_pending(sr, 5U) && atomic_load(&cb.ipi_wakes) == 2U, "cpu5 IPI pending & 2 wakes");
    for (unsigned i = 0; i < 6; ++i)
        CHECK(vphone_t8110_board_irq_target(b, i) == (i == 2 || i == 5),
              "kick only the two IPI recipients, cpu=%u", i);
    vphone_t8110_sysreg_trap_t ipi_sr_r = { .cpu_id = 5U, .op0 = 3U, .op1 = 5U, .crn = 15U, .crm = 1U, .op2 = 1U, .is_read = true };
    vphone_t8110_sysreg_trap_t ipi_sr_w = { .cpu_id = 5U, .op0 = 3U, .op1 = 5U, .crn = 15U, .crm = 1U, .op2 = 1U, .is_read = false };
    CHECK(vphone_t8110_board_dispatch_sysreg(b, &ipi_sr_r, &sv) && sv == 1ULL, "cpu5 IPI_SR == 1");
    sv = 1ULL; CHECK(vphone_t8110_board_dispatch_sysreg(b, &ipi_sr_w, &sv), "cpu5 IPI_SR W1C");
    CHECK(!vphone_t8110_ap_sysregs_ipi_pending(sr, 5U), "cpu5 IPI cleared");
    CHECK(!vphone_t8110_board_irq_target(b, 5) && vphone_t8110_board_irq_target(b, 2),
          "W1C on CPU5 leaves CPU2 pending");
    /* Pending must reflect bit 0 of the live register even before a guest read. */
    atomic_store(&sr->ipi_sr_atomic[5], 3ULL);
    CHECK(vphone_t8110_ap_sysregs_ipi_pending(sr, 5U), "cpu5 IPI_SR bit 0 asserts pending");
    sv = 1ULL;
    CHECK(vphone_t8110_board_dispatch_sysreg(b, &ipi_sr_w, &sv) &&
          vphone_t8110_board_dispatch_sysreg(b, &ipi_sr_r, &sv) && sv == 2ULL &&
          !vphone_t8110_ap_sysregs_ipi_pending(sr, 5U), "only bit 0 asserts pending");
    sv = 2ULL;
    CHECK(vphone_t8110_board_dispatch_sysreg(b, &ipi_sr_w, &sv), "clear remaining test bit");

    /* Either send or W1C may win. Compare the three views after both complete. */
    test30_ipi_sender_t sender = { .board = b };
    pthread_t thread;
    CHECK(!pthread_create(&thread, NULL, test30_ipi_send, &sender), "start IPI sender");
    for (unsigned i = 1; i <= test30_ipi_rounds; i++) {
        sv = 1ULL;
        atomic_store(&sender.start, i);
        CHECK(vphone_t8110_board_dispatch_sysreg(b, &ipi_sr_w, &sv), "cpu5 concurrent W1C");
        while (atomic_load(&sender.done) != i) sched_yield();
        vphone_t8110_ap_cpu_sysregs_t snapshot;
        CHECK(vphone_t8110_board_dispatch_sysreg(b, &ipi_sr_r, &sv) &&
              vphone_t8110_ap_sysregs_snapshot_cpu(sr, 5U, &snapshot) &&
              sv == snapshot.ipi_sr && sv <= 1ULL && vphone_t8110_ap_sysregs_ipi_pending(sr, 5U) == (sv == 1ULL),
              "IPI_SR, snapshot and pending disagree in round %u", i);
    }
    CHECK(!pthread_join(thread, NULL), "join IPI sender");
    CHECK(atomic_load(&cb.ipi_wakes) == 2U + test30_ipi_rounds, "peer wake count after concurrent IPIs");
    sv = 1ULL;
    CHECK(vphone_t8110_board_dispatch_sysreg(b, &ipi_sr_w, &sv), "clear cpu5 after concurrent IPIs");
    ipi_sr_w.cpu_id = 2;
    sv = 1;
    CHECK(vphone_t8110_board_dispatch_sysreg(b, &ipi_sr_w, &sv) && !vphone_t8110_board_irq_target(b, 2),
          "CPU2 must clear its own IPI");
    const unsigned irq = VPHONE_T8110_IRQ_UART0;
    CHECK(vphone_t8110_aic2_write(aic, 0x14, 1) &&
          vphone_t8110_aic2_write(aic, VPHONE_T8110_AIC2_HW_MASK_CLR + 4 * (irq / 32),
                                  1U << (irq % 32)), "unmask UART");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_UART0_BASE + 0x34ULL, 4U, 4U), "clear tx uintsp");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_UART0_BASE + 0x38ULL, 4U, 4U), "mask tx uintm");
    CHECK(vphone_t8110_board_mmio_write(b, VPHONE_T8110_UART0_BASE + 0x04ULL, 4U, (1U << 12)), "enable rx irq");
    CHECK(!vphone_t8110_board_irq_pending(b), "no uart rx yet");

    CHECK(vphone_t8110_board_uart_rx(b, 'Z'), "inject uart rx Z");
    CHECK(vphone_t8110_board_irq_pending(b), "uart rx must assert #639");
    CHECK(vphone_t8110_board_irq_target(b, 0) && !vphone_t8110_board_irq_target(b, 1),
          "only CPU0 receives device IRQs");
    for (unsigned i = 2; i < 6; i++)
        CHECK(!vphone_t8110_board_irq_target(b, i), "unexpected UART target cpu%u", i);
    vphone_t8110_board_destroy(b);
    printf("[PASS] Test 30: device IRQ target and 4096 local/global IPI send and W1C races\n");
}

static void test31_gfx_fifo_status(void) {
    static const struct { uint32_t count, ap, iop, flags; } cases[] = {
        { 0,  0,  0, 1U << 17 },
        { 1,  1,  1, 0 },
        {15, 15, 15, 0 },
        {16, 15, 16, 0 },
        {31, 15, 31, 0 },
        {32, 15,  0, 0 },
        {64, 15,  0, 1U << 16 },
    };
    CHECK(GFX_FIFO_CAP == 64U, "GFX FIFO capacity");
    for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i) {
        const uint32_t count = cases[i].count;
        gfx_fifo_t f = { .head = 37, .tail = (37 + count) % GFX_FIFO_CAP, .count = count,
                         .enabled = true, .overflow = count == GFX_FIFO_CAP };
        uint32_t flags = cases[i].flags | (5U << 12) | ((f.tail & 15U) << 8) | 1U | (f.overflow ? 2U : 0U);
        CHECK(gfx_fifo_ap_status(&f) == (flags | (cases[i].ap << 20)), "AP FIFO status at depth %u", count);
        CHECK(gfx_fifo_iop_status(&f) == (flags | (cases[i].iop << 20)), "IOP FIFO status at depth %u", count);
    }
    /* Exercise wraparound and the independent enable and overflow flags.
     * The two registers differ only in their count fields. */
    for (uint32_t head = 0; head < GFX_FIFO_CAP; head++) {
        for (uint32_t count = 0; count <= GFX_FIFO_CAP; count++) {
            gfx_fifo_t f = { .head = head, .tail = (head + count) % GFX_FIFO_CAP, .count = count };
            for (unsigned flags = 0; flags < 4; flags++) {
                f.enabled = (flags & 1U) != 0;
                f.overflow = (flags & 2U) != 0;
                uint32_t ap = gfx_fifo_ap_status(&f), iop = gfx_fifo_iop_status(&f);
                uint32_t common = flags | ((head % 16) << 12) | (((head + count) % 16) << 8);
                if (!count) common |= 1U << 17;
                if (count == GFX_FIFO_CAP) common |= 1U << 16;
                CHECK((ap >> 20) == (count > 15 ? 15 : count) && (iop >> 20) == count % 32 &&
                      (ap & 0xfffffU) == common && (iop & 0xfffffU) == common,
                      "GFX FIFO head=%u depth=%u flags=%u", head, count, flags);
            }
        }
    }
    printf("[PASS] Test 31: GFX ASC FIFO status at depths 0, 1, 15, 16, 31, 32 and 64\n");
}

int main(int argc, char **argv) {
    if (argc == 2 && strcmp(argv[1], "--only-compat") == 0) {
        test24_ans_flush_isolation();
        test25_ans_irq_reset();
        test26_usb_dart();
        test27_usb_drd();
        test28_usb_cold_reset();
        test29_usb_irq_reset();
        test30_ipi_status();
        test31_gfx_fifo_status();
        return 0;
    }
    if (argc == 2 && strcmp(argv[1], "--only-ans") == 0) {
        test8_h27_spmi_ans2_sart3_nvme_aes_and_media();
        test21_h32_ans_disk();
        test22_ans_scatter_recovery();
        test23_ans_transfer_limits();
        return 0;
    }
    CHECK(argc >= 2 && argv[1][0] != '\0', "usage: T8110BoardTests <path-to-vphone-hv>");
    const char *hv_exe = argv[1];

    test1_aic2_and_uart();
    test2_sgx_subapertures_and_pmgr();
    test3_live_hv_guest_without_gic(hv_exe);
    test4_three_process_scanout_and_cold_reset(hv_exe);
    test5_sysreg_hook_seam();
    test6_empirical_d16ap_ap_sysregs_and_impl_mmio();
    test7_h26_d16ap_platform_and_smp_primitives();
    test8_h27_spmi_ans2_sart3_nvme_aes_and_media();
    test9_ans_queue_negotiation();
    test10_ans_cancel_pending_power();
    test11_ans_first_read_after_reset();
    test12_ans_namespaces_after_reset();
    test13_ans_repeat_iop_power();
    test14_ans_power_lifetime();
    test15_ans_steps();
    test16_ans_step_recovery();
    test17_h29_ptd_spi3_apcie_smc_sep_and_live_dcp(hv_exe);
    test18_ans_short_first_read();
    test19_h30_live_gfx_worker(hv_exe);
    test20_h31_3d_metal_and_sw_equivalence();
    test21_h32_ans_disk();
    test22_ans_scatter_recovery();
    test23_ans_transfer_limits();
    test24_ans_flush_isolation();
    test25_ans_irq_reset();
    test26_usb_dart();
    test27_usb_drd();
    test28_usb_cold_reset();
    test29_usb_irq_reset();
    test30_ipi_status();
    test31_gfx_fifo_status();

    printf("T8110BoardTests: ALL 31 TESTS PASSED\n");
    return 0;
}
