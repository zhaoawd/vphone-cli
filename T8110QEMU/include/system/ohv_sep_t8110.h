/*
 * OpenSEP (PLATFORM=t8110) Dual-VM Hardware Co-Processor Bridge for QEMU + OHV
 */

#ifndef QEMU_SYSTEM_OHV_SEP_T8110_H
#define QEMU_SYSTEM_OHV_SEP_T8110_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdatomic.h>
#include <pthread.h>

#define OHV_SEP_MBOX_Q_CAP 128

typedef struct OHVSEPMboxQueue {
    uint64_t q[OHV_SEP_MBOX_Q_CAP][2];
    uint32_t head;
    uint32_t tail;
    uint32_t count;
    uint32_t ctrl;
    uint32_t raw_status;
    uint32_t irq_en;
    uint64_t rx_latch_lo;
    uint64_t rx_latch_hi;
    uint64_t tx_latch_lo;
    uint64_t tx_latch_hi;
} OHVSEPMboxQueue;

typedef struct OHVSEPSharedState {
    pthread_mutex_t      lock;
    OHVSEPMboxQueue      mbox[2]; /* mbox[0] = SEP->AP (AP RX), mbox[1] = AP->SEP (SEP RX) */
    uint64_t             ecid;
    uint64_t             ap_dram_base;
    uint64_t             ap_dram_size;
    uint64_t             work_ram_base;
    uint64_t             work_ram_size;
    atomic_uint_fast32_t warm_boot_word;
    uint32_t             dart_sep_tcr[16];
    uint32_t             dart_sep_ttbr[16];
    atomic_uint_fast64_t sep_to_ap_msgs;
    atomic_uint_fast64_t ap_to_sep_msgs;
    atomic_bool          worker_started;
    atomic_int           worker_rc;
    atomic_bool          sep_ready;
    atomic_bool          in_sepos;
    atomic_bool          sep_panicked;
    atomic_bool          quit;
    atomic_uint_fast64_t last_pc;
} OHVSEPSharedState;

/* Called off the main thread. A notification can mean data or newly free space. */
typedef void (*ohv_sep_irq_cb_fn)(void *opaque, bool peer_lost);

typedef struct OHVSEPT8110 OHVSEPT8110;

int ohv_create_shared_anon_fd(size_t size, void **out_ptr);

OHVSEPT8110 *ohv_sep_t8110_create(const char *opensep_bin_path,
                                  const char *sepfw_im4p_path,
                                  int ap_dram_fd,
                                  void *ap_dram_shared_ptr,
                                  uint64_t ap_dram_base,
                                  uint64_t ap_dram_size,
                                  int work_ram_fd,
                                  uint64_t work_ram_base,
                                  uint64_t work_ram_size,
                                  uint64_t ecid,
                                  ohv_sep_irq_cb_fn irq_cb,
                                  void *irq_opaque);

void ohv_sep_t8110_destroy(OHVSEPT8110 *s);

uint64_t ohv_sep_t8110_ap_mbox_read(OHVSEPT8110 *s, uint64_t offset, unsigned size);
bool     ohv_sep_t8110_ap_mbox_write(OHVSEPT8110 *s, uint64_t offset, uint64_t val, unsigned size);
bool     ohv_sep_t8110_ap_flush_tx(OHVSEPT8110 *s);

/* On a full mailbox the caller retains the message until the next notification. */
bool ohv_sep_t8110_ap_send_msg(OHVSEPT8110 *s, uint64_t lo, uint64_t hi);
bool ohv_sep_t8110_ap_recv_msg(OHVSEPT8110 *s, uint64_t *lo, uint64_t *hi);
uint32_t ohv_sep_t8110_ap_rx_count(OHVSEPT8110 *s);

void ohv_sep_t8110_set_dart_stream(OHVSEPT8110 *s, unsigned sid, uint32_t tcr, uint32_t ttbr);
uint32_t ohv_sep_t8110_get_warm_boot_word(OHVSEPT8110 *s);
void ohv_sep_t8110_set_warm_boot_word(OHVSEPT8110 *s, uint32_t val);

size_t ohv_sep_t8110_stage_sepfw_img4(OHVSEPT8110 *s, void *dst_hva, size_t max_len);
int    ohv_sep_t8110_preboot_phase1(OHVSEPT8110 *s);

OHVSEPSharedState *ohv_sep_t8110_shared(OHVSEPT8110 *s);

#endif /* QEMU_SYSTEM_OHV_SEP_T8110_H */
