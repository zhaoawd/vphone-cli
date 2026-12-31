#ifndef VPHONE_HV_T8110_COPROC_H
#define VPHONE_HV_T8110_COPROC_H

#include <mach/mach.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <sys/types.h>

#ifdef __cplusplus
extern "C" {
#endif

/* ============================================================================
 * T8110 Multi-Process Coprocessor Bridge (--gfx-worker / --dcp-worker)
 *
 * Isolates unmodified D16AP GFX (a000/b000) and DCP (dcp.im4p) firmwares in
 * dedicated Hypervisor.framework child processes (each owning private Stage-2
 * IPA 0x8_0000_0000) while sharing AP guest DRAM zero-copy through a single
 * ledger-tagged Mach memory entry (1x phys_footprint):
 *   - AP main process: RW master entry + VPhoneDisplaySink
 *   - --gfx-worker:    RW Mach entry mapping (UAT / PPL / render targets)
 *   - --dcp-worker:    Kernel-enforced RO Mach sub-entry (DART scanout only)
 * Control, ASCv4 MMIO, AIC2 IRQ levels, epoch-fenced scanout descriptors, and
 * cold-reset barriers travel over a non-blocking AF_UNIX SOCK_STREAM pair with
 * zero pixel bytes on the wire (max payload capped at 64 KiB).
 * ============================================================================ */

#define VPHONE_T8110_IPC_MAGIC        0x56503831U /* 'VP81' */
#define VPHONE_T8110_IPC_VERSION      1U
#define VPHONE_T8110_IPC_MAX_PAYLOAD  (256U * 1024U)
#define VPHONE_T8110_IPC_TIMEOUT_MS   60000U

typedef enum {
    VPHONE_T8110_WORKER_GFX = 1,
    VPHONE_T8110_WORKER_DCP = 2,
} vphone_t8110_worker_role_t;

typedef enum {
    VPHONE_T8110_MSG_HELLO           = 1,
    VPHONE_T8110_MSG_HELLO_ACK       = 2,
    VPHONE_T8110_MSG_PMGR_POWER      = 3,
    VPHONE_T8110_MSG_PMGR_POWER_ACK  = 4,
    VPHONE_T8110_MSG_ASC_MMIO        = 5,
    VPHONE_T8110_MSG_ASC_MMIO_ACK    = 6,
    VPHONE_T8110_MSG_COLD_RESET      = 7,
    VPHONE_T8110_MSG_COLD_RESET_ACK  = 8,
    VPHONE_T8110_MSG_DCP_SCANOUT     = 9,
    VPHONE_T8110_MSG_DCP_SCANOUT_ACK = 10,
    VPHONE_T8110_MSG_CUSTOM_CMD      = 11,
    VPHONE_T8110_MSG_CUSTOM_REPLY    = 12,
    VPHONE_T8110_MSG_SHUTDOWN        = 13,
    VPHONE_T8110_MSG_SHUTDOWN_ACK    = 14,
    VPHONE_T8110_MSG_DART_SYNC       = 15,
    VPHONE_T8110_MSG_DART_SYNC_ACK   = 16,
    VPHONE_T8110_MSG_DCP_POLL        = 17,
    VPHONE_T8110_MSG_DCP_POLL_ACK    = 18,
    VPHONE_T8110_MSG_GFX_POLL        = 19,
    VPHONE_T8110_MSG_GFX_POLL_ACK    = 20,
    VPHONE_T8110_MSG_GFX_STATS       = 21,
    VPHONE_T8110_MSG_GFX_STATS_ACK   = 22,
} vphone_t8110_msg_type_t;

typedef struct {
    uint32_t magic;       /* VPHONE_T8110_IPC_MAGIC */
    uint16_t version;     /* VPHONE_T8110_IPC_VERSION */
    uint16_t type;        /* vphone_t8110_msg_type_t */
    uint32_t seq;         /* request/reply correlation sequence */
    uint32_t payload_len; /* 0 .. VPHONE_T8110_IPC_MAX_PAYLOAD */
    uint64_t epoch;       /* current domain epoch (>= 1) */
    int32_t  status;      /* 0 on success, < 0 (-errno) on error */
    uint32_t irq_levels;  /* bits[3:0] = live ASCv4 4-line AIC2 IRQ levels */
} vphone_t8110_ipc_hdr_t;

typedef struct {
    uint32_t role;
    int32_t  worker_pid;
    uint64_t dram_base;
    uint64_t dram_size;
    uint8_t  used_mach_entry;
    uint8_t  writable_mapped;
    uint8_t  ro_upgrade_rejected;
    uint8_t  hv_vm_isolated;
    uint32_t reserved;
} vphone_t8110_hello_t;

typedef struct {
    uint8_t  active;
    uint8_t  reset;
    uint16_t gate_id;
    uint32_t reserved;
    uint64_t new_epoch;
} vphone_t8110_pmgr_t;

typedef struct {
    uint64_t offset;
    uint64_t value;
    uint32_t width;
    uint8_t  write;
    uint8_t  window_index;
    uint16_t reserved;
} vphone_t8110_mmio_t;

typedef struct {
    uint64_t shared_ram_offset;
    uint64_t dcp_layer_iova;
    uint64_t plane_first_iova;
    uint64_t plane_second_iova;
    uint64_t agx_render_iova;
    uint32_t frame_index;
    uint32_t swap_id;
    uint32_t width;
    uint32_t height;
    uint32_t stride;
    uint32_t pixel_format;
    uint32_t reserved;
} vphone_t8110_scanout_t;

/* Compact DART-DCP / DART-DISP0 register snapshot sent from AP to --dcp-worker
 * so --dcp-worker can walk live AP DART tables directly in its RO Mach DRAM. */
typedef struct {
    uint32_t dcp_enabled_mask;
    uint32_t disp0_0_enabled_mask;
    uint32_t disp0_1_enabled_mask;
    uint32_t reserved;
    uint32_t dcp_tcr[16];
    uint32_t dcp_ttbr[16];
    uint32_t disp0_0_tcr[16];
    uint32_t disp0_0_ttbr[16];
    uint32_t disp0_1_tcr[16];
    uint32_t disp0_1_ttbr[16];
} vphone_t8110_dart_sync_t;

/* Compact non-pixel DART-DCP RPC write delta emitted by --dcp-worker back to AP
 * (preserves kernel-enforced RO Mach DRAM on --dcp-worker; zero pixel bytes on wire). */
typedef struct {
    uint64_t guest_pa;
    uint32_t length;
    uint32_t reserved;
} vphone_t8110_dma_write_hdr_t;

/* Extended ASC_MMIO_ACK trailer header (present when ASC_MMIO_ACK payload > sizeof(vphone_t8110_mmio_t)).
 * Layout: [vphone_t8110_mmio_t][vphone_t8110_asc_sideband_t][optional scanout][dma_writes...]. */
typedef struct {
    uint32_t has_scanout;
    uint32_t dma_bytes;
} vphone_t8110_asc_sideband_t;

/* Shared ledger-tagged DRAM aperture owned by the AP coordinator process. */
typedef struct vphone_t8110_ram vphone_t8110_ram_t;

vphone_t8110_ram_t *vphone_t8110_ram_create(uint64_t dram_base, uint64_t dram_size, char *err_buf, size_t err_cap);
vphone_t8110_ram_t *vphone_t8110_ram_wrap(mach_port_t rw_entry, void *ptr, uint64_t dram_base, uint64_t dram_size, char *err_buf, size_t err_cap);
void                vphone_t8110_ram_destroy(vphone_t8110_ram_t *ram);
uint8_t            *vphone_t8110_ram_bytes(const vphone_t8110_ram_t *ram);
uint64_t            vphone_t8110_ram_base(const vphone_t8110_ram_t *ram);
uint64_t            vphone_t8110_ram_size(const vphone_t8110_ram_t *ram);
mach_port_t         vphone_t8110_ram_rw_port(const vphone_t8110_ram_t *ram);
mach_port_t         vphone_t8110_ram_ro_port(const vphone_t8110_ram_t *ram);

/* Parent-side handle to one spawned --gfx-worker or --dcp-worker process. */
typedef struct vphone_t8110_coproc vphone_t8110_coproc_t;

vphone_t8110_coproc_t *vphone_t8110_coproc_spawn(
    const char *executable_path_or_null,
    vphone_t8110_worker_role_t role,
    vphone_t8110_ram_t *shared_ram,
    const char *fw_dir_or_null,
    const char *member_or_null,
    char *err_buf,
    size_t err_cap);

void     vphone_t8110_coproc_get_hello(const vphone_t8110_coproc_t *c, vphone_t8110_hello_t *out_hello);
pid_t    vphone_t8110_coproc_pid(const vphone_t8110_coproc_t *c);
uint64_t vphone_t8110_coproc_epoch(const vphone_t8110_coproc_t *c);
uint32_t vphone_t8110_coproc_irq_levels(const vphone_t8110_coproc_t *c);
uint64_t vphone_t8110_coproc_wire_bytes(const vphone_t8110_coproc_t *c);
uint64_t vphone_t8110_coproc_messages(const vphone_t8110_coproc_t *c);

int vphone_t8110_coproc_set_pmgr(vphone_t8110_coproc_t *c, uint16_t gate_id, bool active, bool reset, uint64_t *out_epoch);
int vphone_t8110_coproc_asc_mmio_read(vphone_t8110_coproc_t *c, uint8_t window_index, uint64_t offset, uint32_t width, uint64_t *out_val, uint32_t *out_irqs);
int vphone_t8110_coproc_asc_mmio_write(vphone_t8110_coproc_t *c, uint8_t window_index, uint64_t offset, uint32_t width, uint64_t val, uint32_t *out_irqs);
int vphone_t8110_coproc_sync_dart(vphone_t8110_coproc_t *c, const vphone_t8110_dart_sync_t *sync);
int vphone_t8110_coproc_asc_mmio_ex(
    vphone_t8110_coproc_t *c,
    uint8_t window_index,
    uint64_t offset,
    uint32_t width,
    bool is_write,
    uint64_t *inout_val,
    uint32_t *out_irqs,
    uint8_t *out_dma_buf,
    uint32_t out_dma_cap,
    uint32_t *out_dma_len,
    vphone_t8110_scanout_t *out_scanout,
    bool *out_has_scanout);
int vphone_t8110_coproc_dcp_poll(
    vphone_t8110_coproc_t *c,
    uint32_t *out_irqs,
    uint8_t *out_dma_buf,
    uint32_t out_dma_cap,
    uint32_t *out_dma_len,
    vphone_t8110_scanout_t *out_scanout,
    bool *out_has_scanout);
int vphone_t8110_coproc_gfx_poll(vphone_t8110_coproc_t *c, uint32_t *out_irqs);
int vphone_t8110_coproc_gfx_stats(vphone_t8110_coproc_t *c, void *out_stats_buf, uint32_t stats_size);
int vphone_t8110_coproc_cold_reset(vphone_t8110_coproc_t *c, uint64_t *out_new_epoch);
int vphone_t8110_coproc_verify_scanout(vphone_t8110_coproc_t *c, const vphone_t8110_scanout_t *req, vphone_t8110_scanout_t *out_ack, uint64_t *out_ack_epoch);
int vphone_t8110_coproc_verify_scanout_at_epoch(vphone_t8110_coproc_t *c, uint64_t request_epoch, const vphone_t8110_scanout_t *req, vphone_t8110_scanout_t *out_ack, uint64_t *out_ack_epoch);
int vphone_t8110_coproc_custom_rpc(
    vphone_t8110_coproc_t *c,
    const void *cmd_bytes,
    uint32_t cmd_len,
    void *reply_buf,
    uint32_t reply_cap,
    uint32_t *out_reply_len,
    uint64_t *out_reply_epoch);

int  vphone_t8110_coproc_shutdown(vphone_t8110_coproc_t *c);
void vphone_t8110_coproc_destroy(vphone_t8110_coproc_t *c);

/* Low-level framed AF_UNIX message helpers (also usable by custom worker hooks). */
int vphone_t8110_ipc_send(int fd, const vphone_t8110_ipc_hdr_t *hdr, const void *payload, uint32_t timeout_ms);
int vphone_t8110_ipc_recv(int fd, vphone_t8110_ipc_hdr_t *out_hdr, void *payload_buf, uint32_t payload_cap, uint32_t timeout_ms);

/* Worker-side runtime context passed to optional Swift/firmware hooks. */
typedef struct {
    vphone_t8110_worker_role_t role;
    int                        ipc_fd;
    uint8_t                   *shared_ram;
    const uint8_t             *shared_ram_ro;
    uint64_t                   dram_base;
    uint64_t                   dram_size;
    const char                *fw_dir;
    const char                *member;
    vphone_t8110_hello_t       hello;
} vphone_t8110_worker_env_t;

typedef int (*vphone_t8110_worker_custom_fn)(
    const vphone_t8110_worker_env_t *env,
    uint64_t *inout_epoch,
    uint32_t *inout_irqs,
    const uint8_t *cmd,
    uint32_t cmd_len,
    uint8_t *reply_buf,
    uint32_t reply_cap,
    uint32_t *out_reply_len,
    void *user_ctx);

void vphone_t8110_coproc_set_custom_handler(vphone_t8110_worker_custom_fn fn, void *user_ctx);

/* Pre-AppKit worker entry points (also declared in vphone_hv_embed.h). */
int vphone_hv_gfx_worker_main(int argc, char **argv);
int vphone_hv_dcp_worker_main(int argc, char **argv);

#ifdef __cplusplus
}
#endif

#endif /* VPHONE_HV_T8110_COPROC_H */
