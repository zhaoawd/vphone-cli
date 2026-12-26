/*
 * OpenSEP (PLATFORM=t8110) Dual-VM Hardware Co-Processor Bridge for QEMU + OHV
 *
 * Spawns t8110-sep-worker via posix_spawn with shared unlinked /tmp memory
 * descriptors for AP DRAM (0x8_0000_0000), Work RAM (0x7000_0000), and TZ0/SEPOS
 * runtime window (0x0600_0000 & 0x3_4000_0000), bridging AKF Mailbox (0x3025_0000
 * & 0x2_5E05_0000), dart-sep (0x2_5D2C_0000), and SIDP warm-boot (0x2_3D2E_4804).
 */

#ifndef _DARWIN_C_SOURCE
#define _DARWIN_C_SOURCE
#endif
#include "ohv-sep-ipc.h"

#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <poll.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;

#define T8110_SEP_RUNTIME_SIZE 0x08000000ULL /* 128 MiB */

struct OHVSEPT8110 {
    OHVSEPSharedState *shm;
    int                shm_fd;
    uint8_t           *tz0_shared;
    int                tz0_fd;
    uint8_t           *sepfw_img4;
    size_t             sepfw_img4_len;
    uint8_t           *ap_dram;
    uint64_t           ap_dram_base;
    uint64_t           ap_dram_size;

    int                ap_to_sep_pipe[2];
    int                sep_to_ap_pipe[2];
    pid_t              child_pid;
    pthread_t          ap_evt_thread;
    bool               ap_evt_running;

    /* One outstanding AKF register write, owned by the AP under the BQL. */
    bool               akf_pending;
    uint64_t           akf_lo, akf_hi;

    ohv_sep_irq_cb_fn  irq_cb;
    void              *irq_opaque;
};

int ohv_create_shared_anon_fd(size_t size, void **out_ptr)
{
    char tmpl[] = "/tmp/t8110_shm_XXXXXX";
    int fd = mkstemp(tmpl);
    if (fd < 0) {
        return -1;
    }
    (void)unlink(tmpl);
    (void)fcntl(fd, F_SETFD, FD_CLOEXEC);
    if (ftruncate(fd, (off_t)size) != 0) {
        close(fd);
        return -1;
    }
    void *p = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (p == MAP_FAILED) {
        close(fd);
        return -1;
    }
    memset(p, 0, size);
    *out_ptr = p;
    return fd;
}

static uint8_t *read_whole_file(const char *path, size_t *out_len)
{
    if (!path) {
        return NULL;
    }
    FILE *f = fopen(path, "rb");
    if (!f) {
        return NULL;
    }
    if (fseek(f, 0, SEEK_END) != 0) {
        fclose(f);
        return NULL;
    }
    long sz = ftell(f);
    if (sz <= 0) {
        fclose(f);
        return NULL;
    }
    rewind(f);
    uint8_t *buf = malloc((size_t)sz);
    if (!buf || fread(buf, 1, (size_t)sz, f) != (size_t)sz) {
        free(buf);
        fclose(f);
        return NULL;
    }
    fclose(f);
    *out_len = (size_t)sz;
    return buf;
}

static size_t encode_der_len(uint8_t out[8], uint8_t tag, size_t len)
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

static uint8_t *wrap_im4p_to_img4(const char *path, size_t *out_len)
{
    size_t raw_len = 0;
    uint8_t *raw = read_whole_file(path, &raw_len);
    if (!raw) {
        return NULL;
    }
    for (size_t i = 0; i + 4 <= 16 && i + 4 <= raw_len; i++) {
        if (memcmp(raw + i, "IMG4", 4) == 0) {
            *out_len = raw_len;
            return raw;
        }
    }
    static const uint8_t img4_tag[6] = { 0x16, 0x04, 'I', 'M', 'G', '4' };
    size_t body_len = sizeof(img4_tag) + raw_len;
    uint8_t seq_hdr[8];
    size_t hdr_len = encode_der_len(seq_hdr, 0x30, body_len);
    size_t total = hdr_len + body_len;
    size_t alloc_sz = (total + 0x3fffULL) & ~0x3fffULL;
    uint8_t *out = calloc(1, alloc_sz);
    if (!out) {
        free(raw);
        return NULL;
    }
    memcpy(out, seq_hdr, hdr_len);
    memcpy(out + hdr_len, img4_tag, sizeof(img4_tag));
    memcpy(out + hdr_len + sizeof(img4_tag), raw, raw_len);
    free(raw);
    *out_len = alloc_sz;
    return out;
}

/* The worker can die holding the process-shared mutex. The event thread
 * never takes this lock, so it can interrupt AP waiters even under the BQL. */
static bool ap_lock(OHVSEPT8110 *s)
{
    while (!atomic_load(&s->shm->worker_rc)) {
        int rc = pthread_mutex_trylock(&s->shm->lock);
        if (rc == 0) {
            return true;
        }
        if (rc != EBUSY) {
            fprintf(stderr, "ohv_sep_t8110: shared mutex: %s\n", strerror(rc));
            atomic_store(&s->shm->worker_rc, -7);
            if (s->irq_cb) {
                s->irq_cb(s->irq_opaque, true);
            }
            return false;
        }
        usleep(50);
    }
    return false;
}

static void *ap_evt_thread_fn(void *arg)
{
    OHVSEPT8110 *s = arg;
    while (!atomic_load(&s->shm->quit)) {
        int rc = sep_poll_pipe(s->sep_to_ap_pipe[0], 50);
        if (atomic_load(&s->shm->quit)) {
            break;
        }
        if (rc < 0) {
            int expected = 0;
            atomic_compare_exchange_strong(&s->shm->worker_rc, &expected, -7);
        }
        if (rc != 0 && s->irq_cb) {
            s->irq_cb(s->irq_opaque, rc < 0);
        }
        if (rc < 0) {
            break;
        }
    }
    return NULL;
}

static bool resolve_worker_path(char out_path[PATH_MAX])
{
    const char *env_p = getenv("T8110_SEP_WORKER");
    if (env_p && access(env_p, X_OK) == 0) {
        snprintf(out_path, PATH_MAX, "%s", env_p);
        return true;
    }
    char raw_exe[PATH_MAX], real_exe[PATH_MAX];
    uint32_t sz = (uint32_t)sizeof(raw_exe);
    if (_NSGetExecutablePath(raw_exe, &sz) != 0) {
        return false;
    }
    const char *exe = realpath(raw_exe, real_exe) ? real_exe : raw_exe;
    const char *slash = strrchr(exe, '/');
    if (!slash) {
        return false;
    }
    size_t dir_len = (size_t)(slash - exe);
    snprintf(out_path, PATH_MAX, "%.*s/t8110-sep-worker", (int)dir_len, exe);
    return access(out_path, X_OK) == 0;
}

/* The child must never inherit a writer for its own notification pipe.
 * Duplicate above the destination range before installing any fd actions. */
static int spawn_worker(OHVSEPT8110 *s, char *worker, const char *rom,
                        int ap_dram_fd, int work_ram_fd)
{
    int source[] = { s->shm_fd, s->tz0_fd, ap_dram_fd, work_ram_fd,
                     s->ap_to_sep_pipe[0], s->sep_to_ap_pipe[1] };
    int copies[sizeof(source) / sizeof(source[0])];
    size_t count = 0;
    posix_spawn_file_actions_t fa;
    posix_spawnattr_t attr;
    int rc = posix_spawn_file_actions_init(&fa);
    if (rc) {
        return rc;
    }
    rc = posix_spawnattr_init(&attr);
    if (rc) {
        posix_spawn_file_actions_destroy(&fa);
        return rc;
    }
    rc = posix_spawnattr_setflags(&attr, POSIX_SPAWN_CLOEXEC_DEFAULT);
    for (int fd = STDIN_FILENO; !rc && fd <= STDERR_FILENO; fd++) {
        rc = posix_spawn_file_actions_addinherit_np(&fa, fd);
    }
    for (size_t i = 0; !rc && i < sizeof(source) / sizeof(source[0]); i++) {
        if (source[i] < 0) {
            continue;
        }
        int copy = fcntl(source[i], F_DUPFD_CLOEXEC, 30);
        if (copy < 0) {
            rc = errno;
            break;
        }
        copies[count++] = copy;
        rc = posix_spawn_file_actions_adddup2(&fa, copy, 3 + (int)i);
    }
    if (!rc) {
        char *argv[] = { worker, (char *)(uintptr_t)rom, NULL };
        pid_t pid;
        rc = posix_spawn(&pid, worker, &fa, &attr, argv, environ);
        if (!rc) {
            s->child_pid = pid;
        }
    }
    while (count > 0) {
        close(copies[--count]);
    }
    posix_spawn_file_actions_destroy(&fa);
    posix_spawnattr_destroy(&attr);
    return rc;
}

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
                                  void *irq_opaque)
{
    if (!opensep_bin_path || access(opensep_bin_path, R_OK) != 0) {
        return NULL;
    }
    char worker_path[PATH_MAX];
    if (!resolve_worker_path(worker_path)) {
        fprintf(stderr, "ohv_sep_t8110: missing t8110-sep-worker executable\n");
        return NULL;
    }

    OHVSEPT8110 *s = calloc(1, sizeof(*s));
    if (!s) {
        return NULL;
    }
    s->ap_to_sep_pipe[0] = s->ap_to_sep_pipe[1] = -1;
    s->sep_to_ap_pipe[0] = s->sep_to_ap_pipe[1] = -1;
    s->shm_fd = ohv_create_shared_anon_fd(sizeof(OHVSEPSharedState), (void **)&s->shm);
    s->tz0_fd = ohv_create_shared_anon_fd(T8110_SEP_RUNTIME_SIZE, (void **)&s->tz0_shared);
    if (s->shm_fd < 0 || s->tz0_fd < 0) {
        ohv_sep_t8110_destroy(s);
        return NULL;
    }
    if (sepfw_im4p_path && sepfw_im4p_path[0]) {
        s->sepfw_img4 = wrap_im4p_to_img4(sepfw_im4p_path, &s->sepfw_img4_len);
    }

    pthread_mutexattr_t mattr;
    int lock_rc = pthread_mutexattr_init(&mattr);
    if (!lock_rc) {
        lock_rc = pthread_mutexattr_setpshared(&mattr, PTHREAD_PROCESS_SHARED);
        if (!lock_rc) {
            lock_rc = pthread_mutex_init(&s->shm->lock, &mattr);
        }
        pthread_mutexattr_destroy(&mattr);
    }
    if (lock_rc) {
        fprintf(stderr, "ohv_sep_t8110: mutex setup: %s\n", strerror(lock_rc));
        ohv_sep_t8110_destroy(s);
        return NULL;
    }

    s->shm->ecid = ecid;
    s->shm->ap_dram_base = ap_dram_base;
    s->shm->ap_dram_size = ap_dram_size;
    s->shm->work_ram_base = work_ram_base;
    s->shm->work_ram_size = work_ram_size;
    for (int i = 0; i < 16; i++) {
        s->shm->dart_sep_tcr[i] = (1U << 1); /* Bypass until AP programs dart-sep */
    }

    s->ap_dram = ap_dram_shared_ptr;
    s->ap_dram_base = ap_dram_base;
    s->ap_dram_size = ap_dram_size;
    s->irq_cb = irq_cb;
    s->irq_opaque = irq_opaque;

    /* A worker can exit between the quit check and the wakeup write. */
    if (pipe(s->ap_to_sep_pipe) != 0 || pipe(s->sep_to_ap_pipe) != 0 ||
        fcntl(s->ap_to_sep_pipe[1], F_SETNOSIGPIPE, 1) < 0 ||
        fcntl(s->ap_to_sep_pipe[0], F_SETFL, O_NONBLOCK) < 0 ||
        fcntl(s->ap_to_sep_pipe[1], F_SETFL, O_NONBLOCK) < 0 ||
        fcntl(s->sep_to_ap_pipe[0], F_SETFL, O_NONBLOCK) < 0 ||
        fcntl(s->sep_to_ap_pipe[1], F_SETFL, O_NONBLOCK) < 0) {
        perror("ohv_sep_t8110: notification pipes");
        ohv_sep_t8110_destroy(s);
        return NULL;
    }

    int sprc = spawn_worker(s, worker_path, opensep_bin_path, ap_dram_fd, work_ram_fd);
    close(s->ap_to_sep_pipe[0]);
    s->ap_to_sep_pipe[0] = -1;
    close(s->sep_to_ap_pipe[1]);
    s->sep_to_ap_pipe[1] = -1;

    if (sprc != 0) {
        fprintf(stderr, "ohv_sep_t8110: posix_spawn(%s) failed: %s\n",
                worker_path, strerror(sprc));
        ohv_sep_t8110_destroy(s);
        return NULL;
    }

    /* Wait up to 2 seconds for t8110-sep-worker to finish hv_vm_create & vcpu reset */
    for (int i = 0; i < 400 && !atomic_load(&s->shm->worker_started); i++) {
        usleep(5000);
    }
    if (!atomic_load(&s->shm->worker_started) || atomic_load(&s->shm->worker_rc) != 0) {
        fprintf(stderr, "ohv_sep_t8110: worker startup failed (started=%d, rc=%d)\n",
                (int)atomic_load(&s->shm->worker_started),
                atomic_load(&s->shm->worker_rc));
        ohv_sep_t8110_destroy(s);
        return NULL;
    }

    int err = pthread_create(&s->ap_evt_thread, NULL, ap_evt_thread_fn, s);
    if (err) {
        fprintf(stderr, "ohv_sep_t8110: event thread: %s\n", strerror(err));
        ohv_sep_t8110_destroy(s);
        return NULL;
    }
    s->ap_evt_running = true;
    return s;
}

void ohv_sep_t8110_destroy(OHVSEPT8110 *s)
{
    if (!s) {
        return;
    }
    if (s->child_pid > 0) {
        atomic_store(&s->shm->quit, true);
        notify_pipe(s->ap_to_sep_pipe[1]);
    }
    if (s->ap_evt_running) {
        pthread_join(s->ap_evt_thread, NULL);
    }
    if (s->child_pid > 0) {
        for (int i = 0; i < 40; i++) {
            pid_t done = waitpid(s->child_pid, NULL, WNOHANG);
            if (done == s->child_pid || (done < 0 && errno == ECHILD)) {
                s->child_pid = 0;
                break;
            }
            usleep(10000);
        }
        if (s->child_pid > 0) {
            kill(s->child_pid, SIGKILL);
            while (waitpid(s->child_pid, NULL, 0) < 0 && errno == EINTR) {
            }
        }
    }
    for (int i = 0; i < 2; i++) {
        if (s->ap_to_sep_pipe[i] >= 0) close(s->ap_to_sep_pipe[i]);
        if (s->sep_to_ap_pipe[i] >= 0) close(s->sep_to_ap_pipe[i]);
    }
    if (s->shm && s->shm != MAP_FAILED) munmap(s->shm, sizeof(*s->shm));
    if (s->tz0_shared && s->tz0_shared != MAP_FAILED) munmap(s->tz0_shared, T8110_SEP_RUNTIME_SIZE);
    if (s->shm_fd >= 0) close(s->shm_fd);
    if (s->tz0_fd >= 0) close(s->tz0_fd);
    free(s->sepfw_img4);
    free(s);
}

uint64_t ohv_sep_t8110_ap_mbox_read(OHVSEPT8110 *s, uint64_t off, unsigned sz)
{
    if (!s) {
        return 0;
    }
    uint64_t val = 0;
    bool popped = false;
    if (!ap_lock(s)) {
        return 0;
    }
    OHVSEPMboxQueue *rx = &s->shm->mbox[0]; /* SEP -> AP */
    OHVSEPMboxQueue *tx = &s->shm->mbox[1]; /* AP -> SEP */

    if (off == 0x10) {
        val = rx->ctrl;
    } else if (off == 0x14) {
        val = (rx->raw_status & ~(3U << 4)) |
              ((rx->count > 0) ? (1U << 4) : 0U) |
              ((tx->count == 0) ? (1U << 5) : 0U);
    } else if (off == 0x18) {
        val = rx->irq_en;
    } else if (off == 0x1c) {
        uint32_t cnt = rx->count < 15U ? rx->count : 15U;
        val = (rx->count == 0) ? (1U << 17) : (cnt << 20);
    } else if (off == 0x20) {
        val = (s->akf_pending || tx->count >= OHV_SEP_MBOX_Q_CAP)
            ? ((1U << 16) | (15U << 20)) : (1U << 17);
    } else if (off == 0x100) {
        if (sz == 8) {
            uint64_t lo = 0, hi = 0;
            popped = mbox_pop_locked(rx, &lo, &hi);
            rx->rx_latch_lo = lo;
            rx->rx_latch_hi = hi;
            val = lo;
        } else {
            if (rx->count > 0) {
                rx->rx_latch_lo = rx->q[rx->head][0];
                rx->rx_latch_hi = rx->q[rx->head][1];
            } else {
                rx->rx_latch_lo = 0;
                rx->rx_latch_hi = 0;
            }
            val = (uint32_t)rx->rx_latch_lo;
        }
    } else if (off == 0x104) {
        val = (uint32_t)(rx->rx_latch_lo >> 32);
    } else if (off == 0x108) {
        val = (sz == 8) ? rx->rx_latch_hi : (uint32_t)rx->rx_latch_hi;
    } else if (off == 0x10c) {
        val = (uint32_t)(rx->rx_latch_hi >> 32);
        uint64_t lo = 0, hi = 0;
        popped = mbox_pop_locked(rx, &lo, &hi);
    }
    pthread_mutex_unlock(&s->shm->lock);

    if (popped) {
        notify_pipe(s->ap_to_sep_pipe[1]);
    }
    return val;
}

bool ohv_sep_t8110_ap_mbox_write(OHVSEPT8110 *s, uint64_t off, uint64_t val, unsigned sz)
{
    if (!s) {
        return true;
    }
    bool push = false;
    uint64_t out_lo = 0, out_hi = 0;

    if (!ap_lock(s)) {
        return false;
    }
    OHVSEPMboxQueue *rx = &s->shm->mbox[0];
    if (off == 0x10) {
        rx->ctrl = (uint32_t)val;
        if (val & 1U) {
            rx->raw_status |= (1U << 31);
        }
    } else if (off == 0x14) {
        if (val & (1U << 31)) {
            rx->raw_status |= (1U << 31);
        }
        if ((val & (1U << 4)) && rx->count == 0) {
            rx->raw_status &= ~(1U << 4);
        }
        if (val & (1U << 5)) {
            rx->raw_status &= ~(1U << 5);
        }
    } else if (off == 0x18) {
        rx->irq_en = (uint32_t)val;
    } else if (off == 0x200) {
        if (sz == 8) {
            rx->tx_latch_lo = val;
            rx->tx_latch_hi = 0;
        } else {
            rx->tx_latch_lo = (rx->tx_latch_lo & ~0xffffffffULL) | (uint32_t)val;
        }
    } else if (off == 0x204) {
        rx->tx_latch_lo = (rx->tx_latch_lo & 0xffffffffULL) | ((uint64_t)(uint32_t)val << 32);
    } else if (off == 0x208) {
        if (sz == 8) {
            rx->tx_latch_hi = val;
            out_lo = rx->tx_latch_lo;
            out_hi = val;
            push = true;
        } else {
            rx->tx_latch_hi = (rx->tx_latch_hi & ~0xffffffffULL) | (uint32_t)val;
        }
    } else if (off == 0x20c) {
        rx->tx_latch_hi = (rx->tx_latch_hi & 0xffffffffULL) | ((uint64_t)(uint32_t)val << 32);
        out_lo = rx->tx_latch_lo;
        out_hi = rx->tx_latch_hi;
        push = true;
    }
    pthread_mutex_unlock(&s->shm->lock);

    if (push) {
        if (!ohv_sep_t8110_ap_flush_tx(s)) {
            return false; /* Another write while the TX register is still full. */
        }
        s->akf_lo = out_lo;
        s->akf_hi = out_hi;
        s->akf_pending = true;
        ohv_sep_t8110_ap_flush_tx(s);
    }
    return true;
}

bool ohv_sep_t8110_ap_flush_tx(OHVSEPT8110 *s)
{
    if (s->akf_pending && ohv_sep_t8110_ap_send_msg(s, s->akf_lo, s->akf_hi)) {
        s->akf_pending = false;
    }
    return !s->akf_pending;
}

bool ohv_sep_t8110_ap_send_msg(OHVSEPT8110 *s, uint64_t lo, uint64_t hi)
{
    if (!s) {
        return false;
    }
    /*
     * iOS 27 AppleSEPBooter packs (slot_id << 4) | mode into byte 3 of SEPROM
     * PUBLISH_SHARED_REGION (opcode 0x06), while OpenSEP expects mode (0 or 1).
     */
    if (!atomic_load(&s->shm->in_sepos) &&
        (lo & 0xffULL) == 0xffULL &&
        ((lo >> 16) & 0xffULL) == 0x06ULL) {
        lo &= ~(0xf0ULL << 24);
    }
    if (!ap_lock(s)) {
        return false;
    }
    bool sent = mbox_push_locked(&s->shm->mbox[1], lo, hi);
    pthread_mutex_unlock(&s->shm->lock);
    if (!sent) {
        return false;
    }
    atomic_fetch_add(&s->shm->ap_to_sep_msgs, 1);
    notify_pipe(s->ap_to_sep_pipe[1]);
    return true;
}

bool ohv_sep_t8110_ap_recv_msg(OHVSEPT8110 *s, uint64_t *lo, uint64_t *hi)
{
    if (!s) {
        return false;
    }
    if (!ap_lock(s)) {
        return false;
    }
    bool ok = mbox_pop_locked(&s->shm->mbox[0], lo, hi);
    pthread_mutex_unlock(&s->shm->lock);
    if (ok) {
        notify_pipe(s->ap_to_sep_pipe[1]);
    }
    return ok;
}

uint32_t ohv_sep_t8110_ap_rx_count(OHVSEPT8110 *s)
{
    if (!s) {
        return 0;
    }
    if (!ap_lock(s)) {
        return 0;
    }
    uint32_t cnt = s->shm->mbox[0].count;
    pthread_mutex_unlock(&s->shm->lock);
    return cnt;
}

void ohv_sep_t8110_set_dart_stream(OHVSEPT8110 *s, unsigned sid, uint32_t tcr, uint32_t ttbr)
{
    if (!s || sid >= 16U) {
        return;
    }
    if (!ap_lock(s)) {
        return;
    }
    s->shm->dart_sep_tcr[sid] = tcr;
    s->shm->dart_sep_ttbr[sid] = ttbr;
    pthread_mutex_unlock(&s->shm->lock);
}

uint32_t ohv_sep_t8110_get_warm_boot_word(OHVSEPT8110 *s)
{
    return s ? atomic_load(&s->shm->warm_boot_word) : 0U;
}

void ohv_sep_t8110_set_warm_boot_word(OHVSEPT8110 *s, uint32_t val)
{
    if (s) {
        atomic_store(&s->shm->warm_boot_word, val);
    }
}

size_t ohv_sep_t8110_stage_sepfw_img4(OHVSEPT8110 *s, void *dst_hva, size_t max_len)
{
    if (!s || !s->sepfw_img4 || !dst_hva || s->sepfw_img4_len > max_len) {
        return 0;
    }
    memcpy(dst_hva, s->sepfw_img4, s->sepfw_img4_len);
    return s->sepfw_img4_len;
}

static bool sep_wait_rx_msg_ms(OHVSEPT8110 *s, uint64_t *lo, uint64_t *hi, uint32_t timeout_ms)
{
    uint32_t loops = (timeout_ms + 1U) / 2U;
    for (uint32_t i = 0; i <= loops; i++) {
        if (ohv_sep_t8110_ap_recv_msg(s, lo, hi)) {
            return true;
        }
        usleep(2000);
    }
    return false;
}

static int sep_phase1_rpc(OHVSEPT8110 *s, uint8_t seq, uint8_t op, uint8_t arg,
                          uint32_t payload, uint8_t expected_tag, uint64_t *out_lo)
{
    uint64_t req = 0xffULL |
                   ((uint64_t)seq << 8) |
                   ((uint64_t)op << 16) |
                   ((uint64_t)arg << 24) |
                   ((uint64_t)payload << 32);
    if (!ohv_sep_t8110_ap_send_msg(s, req, 0ULL)) {
        return -1;
    }
    uint64_t lo = 0, hi = 0;
    if (!sep_wait_rx_msg_ms(s, &lo, &hi, 2000U)) {
        return -1;
    }
    if ((lo & 0xffULL) != 0xffULL ||
        ((lo >> 8) & 0xffULL) != seq ||
        ((lo >> 16) & 0xffULL) != expected_tag) {
        return -1;
    }
    if (out_lo) {
        *out_lo = lo;
    }
    return 0;
}

/*
 * Perform the ROM/iBoot Phase-1 TZ0 sizing setup (0x01, 0x02, 0x03, 0x04 x 5,
 * and 0x11 runtime_kb = 32 MiB = 0x8000 KiB) when direct OS boot bypasses
 * OpenAVB/iBoot, while leaving OpenSEP in Phase 1 (re-queuing 0x1_00d2_00ff)
 * so XNU's AppleSEPBooter drives 0x05 (BootTz0 -> Phase 2) and 0x06 (BOOT_IMG4)
 * over dart-sep into live 24A437 SEPOS.
 */
int ohv_sep_t8110_preboot_phase1(OHVSEPT8110 *s)
{
    if (!s) {
        return -1;
    }
    uint64_t d2_lo = 0, d2_hi = 0, rep = 0;
    if (!sep_wait_rx_msg_ms(s, &d2_lo, &d2_hi, 2000U) ||
        (d2_lo & 0x00ff00ffULL) != 0x00d200ffULL ||
        (uint32_t)(d2_lo >> 32) != 1U) {
        return -1;
    }
    uint8_t seq = 1U;
    if (sep_phase1_rpc(s, seq++, 0x01U, 0U, 0U, 0x65U, &rep) != 0 ||
        sep_phase1_rpc(s, seq++, 0x02U, 0U, 0U, 0x66U, &rep) != 0 ||
        sep_phase1_rpc(s, seq++, 0x03U, 0U, 0U, 0x67U, &rep) != 0 ||
        (uint32_t)(rep >> 32) != 160U) {
        return -1;
    }
    for (uint8_t w = 0; w < 5U; w++) {
        if (sep_phase1_rpc(s, seq++, 0x04U, w, 0U, 0x68U, &rep) != 0) {
            return -1;
        }
    }
    if (sep_phase1_rpc(s, seq++, 0x11U, 0U, 0x8000U, 0x75U, &rep) != 0) {
        return -1;
    }
    fprintf(stderr, "[T8110-SEP] Preboot Phase-1 TZ0 sizing complete: queued announce lo=0x%llx hi=0x%llx\n",
            (unsigned long long)d2_lo, (unsigned long long)d2_hi);

    if (!ap_lock(s)) {
        return -1;
    }
    bool queued = mbox_push_locked(&s->shm->mbox[0], d2_lo, d2_hi);
    pthread_mutex_unlock(&s->shm->lock);
    return queued ? 0 : -1;
}

OHVSEPSharedState *ohv_sep_t8110_shared(OHVSEPT8110 *s)
{
    return s ? s->shm : NULL;
}
