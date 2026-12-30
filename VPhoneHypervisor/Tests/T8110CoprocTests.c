/* End-to-end C11/ObjC multi-process verification for T8110 --gfx-worker and --dcp-worker:
 * 1. Spawns real `vphone-hv --gfx-worker` and `vphone-hv --dcp-worker` child processes.
 * 2. Verifies 1x phys_footprint across AP + RW --gfx-worker + kernel-enforced RO --dcp-worker.
 * 3. Verifies --dcp-worker RO sub-entry rejects RW map/vm_protect (`ro_upgrade_rejected == 1`)
 *    and both workers pass isolated Stage-2 `hv_vm_create()` at IPA 0x8_0000_0000.
 * 4. Verifies AP PMGR gate activation, ASCv4 MMIO + live 4-line AIC2 IRQ propagation,
 *    zero-copy shared-DRAM frame write in --gfx-worker -> RO scanout validation in --dcp-worker ->
 *    VPhoneDisplaySink presentation, epoch fencing across COLD_RESET, and clean teardown. */
#define _DARWIN_C_SOURCE
#include "../vphone_hv_frame.h"
#include "../vphone_hv_t8110_coproc.h"

#include <errno.h>
#include <libproc.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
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

int main(int argc, char **argv) {
    CHECK(argc >= 2 && argv[1][0] != '\0', "usage: T8110CoprocTests <path-to-vphone-hv>");
    const char *hv_exe = argv[1];

    const uint64_t dram_base = 0x800000000ULL;
    const uint64_t dram_size = 64ULL << 20; /* 64 MiB shared DRAM */
    const uint64_t page = 0x4000ULL;

    const uint64_t fp_before = proc_footprint(getpid());
    char err[256] = "";
    vphone_t8110_ram_t *ram = vphone_t8110_ram_create(dram_base, dram_size, err, sizeof(err));
    CHECK(ram != NULL, "vphone_t8110_ram_create: %s", err);
    uint8_t *ap_ptr = vphone_t8110_ram_bytes(ram);
    CHECK(ap_ptr != NULL && vphone_t8110_ram_base(ram) == dram_base && vphone_t8110_ram_size(ram) == dram_size,
          "invalid shared DRAM getters");

    /* Fault in every 16 KiB page from AP before spawning both workers. */
    for (uint64_t off = 0; off < dram_size; off += page) {
        ap_ptr[off] = 0x11U;
    }

    vphone_t8110_coproc_t *gfx = vphone_t8110_coproc_spawn(
        hv_exe, VPHONE_T8110_WORKER_GFX, ram, NULL, "a000", err, sizeof(err));
    CHECK(gfx != NULL, "spawn --gfx-worker: %s", err);

    vphone_t8110_coproc_t *dcp = vphone_t8110_coproc_spawn(
        hv_exe, VPHONE_T8110_WORKER_DCP, ram, NULL, "dcp", err, sizeof(err));
    CHECK(dcp != NULL, "spawn --dcp-worker: %s", err);

    vphone_t8110_hello_t g_hello = {0}, d_hello = {0};
    vphone_t8110_coproc_get_hello(gfx, &g_hello);
    vphone_t8110_coproc_get_hello(dcp, &d_hello);

    const pid_t ap_pid = getpid();
    const pid_t gfx_pid = vphone_t8110_coproc_pid(gfx);
    const pid_t dcp_pid = vphone_t8110_coproc_pid(dcp);
    CHECK(gfx_pid > 0 && dcp_pid > 0 && gfx_pid != ap_pid && dcp_pid != ap_pid && gfx_pid != dcp_pid,
          "expected 3 distinct OS PIDs (ap=%d gfx=%d dcp=%d)", ap_pid, gfx_pid, dcp_pid);
    CHECK(g_hello.writable_mapped == 1U && g_hello.ro_upgrade_rejected == 0U && g_hello.hv_vm_isolated == 1U,
          "--gfx-worker hello flags unexpected: rw=%u ro_rej=%u hv=%u",
          g_hello.writable_mapped, g_hello.ro_upgrade_rejected, g_hello.hv_vm_isolated);
    CHECK(d_hello.writable_mapped == 0U && d_hello.ro_upgrade_rejected == 1U && d_hello.hv_vm_isolated == 1U,
          "--dcp-worker hello flags unexpected: rw=%u ro_rej=%u hv=%u",
          d_hello.writable_mapped, d_hello.ro_upgrade_rejected, d_hello.hv_vm_isolated);

    /* When Mach memory entry handoff is active (outside Seatbelt), verify 1x ledger footprint. */
    if (g_hello.used_mach_entry && d_hello.used_mach_entry) {
        const uint64_t ap_used = proc_footprint(ap_pid) - fp_before;
        const uint64_t gfx_fp = proc_footprint(gfx_pid);
        const uint64_t dcp_fp = proc_footprint(dcp_pid);
        CHECK(ap_used >= (dram_size * 3 / 4) && ap_used <= (dram_size * 3 / 2),
              "AP footprint delta %llu MiB out of expected 1x range", ap_used >> 20);
        CHECK(gfx_fp < (32ULL << 20) && dcp_fp < (32ULL << 20),
              "worker processes double-charged ledger DRAM: gfx=%llu MiB dcp=%llu MiB",
              gfx_fp >> 20, dcp_fp >> 20);
    }

    /* ASCv4 MMIO before PMGR power-on must fail (-EIO). */
    uint64_t mmio_val = 0ULL;
    uint32_t irqs = 0U;
    CHECK(vphone_t8110_coproc_asc_mmio_read(gfx, 0, 0x44, 4, &mmio_val, &irqs) == -EIO,
          "ASC MMIO before PMGR power-on should fail with -EIO");

    /* Activate PMGR gates 261 (gfx-asc) and 372 (dcp). */
    uint64_t g_epoch = 0ULL, d_epoch = 0ULL;
    CHECK(vphone_t8110_coproc_set_pmgr(gfx, 261, true, false, &g_epoch) == 0 && g_epoch == 1ULL, "PMGR gfx on");
    CHECK(vphone_t8110_coproc_set_pmgr(dcp, 372, true, false, &d_epoch) == 0 && d_epoch == 1ULL, "PMGR dcp on");

    /* Unmask IOP->AP bit 17 (+0xa80) and set CPU_CONTROL RUN (+0x44 = 0x10) -> RTKit HELLO raises IRQ line 0! */
    CHECK(vphone_t8110_coproc_asc_mmio_write(gfx, 0, 0xa80, 4, (1ULL << 17), &irqs) == 0 && irqs == 0U, "unmask gfx irq");
    CHECK(vphone_t8110_coproc_asc_mmio_write(gfx, 0, 0x44, 4, 0x10ULL, &irqs) == 0 && irqs == 1U,
          "CPU_CONTROL RUN must queue RTKit HELLO and assert AIC2 line 0 (irqs=%u)", irqs);

    uint64_t hello_msg = 0ULL, hello_ep = 99ULL;
    CHECK(vphone_t8110_coproc_asc_mmio_read(gfx, 0, 0x8800, 8, &hello_msg, &irqs) == 0, "read i2a payload");
    CHECK(vphone_t8110_coproc_asc_mmio_read(gfx, 0, 0x8810, 8, &hello_ep, &irqs) == 0, "pop i2a endpoint");
    CHECK(hello_msg == ((1ULL << 52) | 0x000c000cULL) && hello_ep == 0ULL && irqs == 0U,
          "unexpected RTKit HELLO msg=0x%llx ep=%llu irqs=%u",
          (unsigned long long)hello_msg, (unsigned long long)hello_ep, irqs);

    /* Zero-copy frame write inside --gfx-worker -> RO scanout validation inside --dcp-worker -> VPhoneDisplaySink! */
    const uint32_t w = 64U, h = 32U, stride = 256U;
    const uint64_t frame0_off = 0x10000ULL;
    for (uint32_t y = 0; y < h; y++) {
        for (uint32_t x = 0; x < w; x++) {
            uint8_t *px = ap_ptr + frame0_off + (uint64_t)y * stride + (uint64_t)x * 4U;
            px[0] = (uint8_t)(x * 3U);
            px[1] = (uint8_t)(y * 7U);
            px[2] = 0xa5U;
            px[3] = 0xffU;
        }
    }
    /* Have --gfx-worker stamp magic header & trailer directly into shared DRAM via zero-copy RW mapping. */
    struct { uint64_t off; uint64_t pat; } stamp_cmd = {
        .off = frame0_off,
        .pat = 0xff4488ccff112233ULL,
    };
    uint64_t stamp_ack = 0ULL;
    uint32_t rlen = 0U;
    CHECK(vphone_t8110_coproc_custom_rpc(gfx, &stamp_cmd, sizeof(stamp_cmd), &stamp_ack, sizeof(stamp_ack), &rlen, NULL) == 0 &&
          rlen == 8U && stamp_ack == stamp_cmd.pat,
          "--gfx-worker zero-copy shared DRAM write failed");
    uint64_t ap_observed = 0ULL;
    memcpy(&ap_observed, ap_ptr + frame0_off, 8U);
    CHECK(ap_observed == stamp_cmd.pat, "AP did not observe --gfx-worker zero-copy DRAM write");

    /* --dcp-worker validates scanout plane zero-copy from its RO shared DRAM mapping. */
    vphone_t8110_scanout_t sc_req = {
        .shared_ram_offset = frame0_off,
        .dcp_layer_iova = 0x900010000ULL,
        .plane_first_iova = 0x900010000ULL,
        .plane_second_iova = 0x900010000ULL,
        .agx_render_iova = 0x100010000ULL,
        .frame_index = 0U,
        .swap_id = 1U,
        .width = w,
        .height = h,
        .stride = stride,
        .pixel_format = VPHONE_DISPLAY_PIXEL_BGRA8_UNORM,
    };
    vphone_t8110_scanout_t sc_ack = {0};
    uint64_t sc_epoch = 0ULL;
    CHECK(vphone_t8110_coproc_verify_scanout(dcp, &sc_req, &sc_ack, &sc_epoch) == 0 && sc_epoch == 1ULL &&
          sc_ack.swap_id == 1U,
          "--dcp-worker zero-copy scanout check failed");

    /* Feed VPhoneDisplaySink directly from AP's shared DRAM pointer (zero socket pixel copy!). */
    const size_t frame_bytes = (size_t)sc_ack.stride * (size_t)sc_ack.height;
    vphone_display_sink_t *sink = vphone_display_sink_create(w, h);
    CHECK(sink != NULL, "vphone_display_sink_create");
    vphone_display_sink_set_powered(sink, true);
    CHECK(vphone_display_sink_submit_bgra8(
              sink, ap_ptr + sc_ack.shared_ram_offset, frame_bytes,
              sc_ack.width, sc_ack.height, sc_ack.stride, sc_epoch),
          "VPhoneDisplaySink rejected valid epoch=1 zero-copy shared DRAM frame");
    CHECK(vphone_display_sink_frame_count(sink) == 1ULL, "expected frame_count == 1");

    /* Cold reset on --gfx-worker & --dcp-worker bumps epoch 1 -> 2 and fences stale epoch=1 frames. */
    uint64_t new_g_epoch = 0ULL, new_d_epoch = 0ULL;
    CHECK(vphone_t8110_coproc_cold_reset(gfx, &new_g_epoch) == 0 && new_g_epoch == 2ULL, "gfx cold reset");
    CHECK(vphone_t8110_coproc_cold_reset(dcp, &new_d_epoch) == 0 && new_d_epoch == 2ULL, "dcp cold reset");
    uint64_t sink_epoch = vphone_display_sink_advance_epoch(sink, false);
    CHECK(sink_epoch == 2ULL, "expected sink epoch == 2");
    CHECK(!vphone_display_sink_submit_bgra8(
              sink, ap_ptr + sc_ack.shared_ram_offset, frame_bytes,
              sc_ack.width, sc_ack.height, sc_ack.stride, 1ULL),
          "VPhoneDisplaySink failed to reject stale epoch=1 frame");
    CHECK(vphone_display_sink_rejected_frames(sink) == 1ULL, "expected rejected == 1");

    /* Total wire bytes must stay tiny (< 4 KiB) even though 8 KiB of pixels were scanned out! */
    CHECK(vphone_t8110_coproc_wire_bytes(gfx) < 4096ULL && vphone_t8110_coproc_wire_bytes(dcp) < 4096ULL,
          "unexpected wire byte count: gfx=%llu dcp=%llu",
          (unsigned long long)vphone_t8110_coproc_wire_bytes(gfx),
          (unsigned long long)vphone_t8110_coproc_wire_bytes(dcp));

    CHECK(vphone_t8110_coproc_shutdown(gfx) == 0, "shutdown --gfx-worker");
    CHECK(vphone_t8110_coproc_shutdown(dcp) == 0, "shutdown --dcp-worker");
    vphone_t8110_coproc_destroy(gfx);
    vphone_t8110_coproc_destroy(dcp);
    CHECK(waitpid(-1, NULL, WNOHANG) < 0 && errno == ECHILD, "leaked worker child process");

    vphone_display_sink_destroy(sink);
    vphone_t8110_ram_destroy(ram);
    printf("T8110CoprocTests: 3-process shared-DRAM (mach=%u, dcp_ro_rejected=1) + AF_UNIX bridge ok\n",
           g_hello.used_mach_entry);
    return 0;
}
