/* Shared by the QEMU accelerator and the standalone SEP process. */
#ifndef OHV_SEP_IPC_H
#define OHV_SEP_IPC_H

#include "system/ohv_sep_t8110.h"
#include <errno.h>
#include <poll.h>
#include <unistd.h>

static inline void notify_pipe(int fd)
{
    if (fd >= 0) {
        uint8_t b = 1;
        ssize_t r;
        do {
            r = write(fd, &b, 1);
        } while (r < 0 && errno == EINTR);
    }
}

/* Pipes carry wakeups, never the messages themselves. A full pipe is readable. */
static inline int sep_poll_pipe(int fd, int timeout_ms)
{
    struct pollfd pfd = { .fd = fd, .events = POLLIN };
    int rc = poll(&pfd, 1, timeout_ms);
    if (rc <= 0) {
        return rc < 0 && errno != EINTR ? -1 : 0;
    }
    if (pfd.revents & (POLLHUP | POLLERR | POLLNVAL)) {
        return -1;
    }
    uint8_t buf[256];
    ssize_t n;
    do {
        n = read(fd, buf, sizeof(buf));
    } while (n < 0 && errno == EINTR);
    if (n < 0 && errno == EAGAIN) {
        return 0;
    }
    return n > 0 ? 1 : -1;
}

/* Caller holds the shared mutex. A rejected message remains with its sender. */
static inline bool mbox_push_locked(OHVSEPMboxQueue *q, uint64_t lo, uint64_t hi)
{
    if (q->count >= OHV_SEP_MBOX_Q_CAP) {
        return false;
    }
    q->q[q->tail][0] = lo;
    q->q[q->tail][1] = hi;
    q->tail = (q->tail + 1U) % OHV_SEP_MBOX_Q_CAP;
    q->count++;
    q->raw_status |= (1U << 4);
    return true;
}

static inline bool mbox_pop_locked(OHVSEPMboxQueue *q, uint64_t *lo, uint64_t *hi)
{
    if (q->count == 0) {
        *lo = 0;
        *hi = 0;
        return false;
    }
    *lo = q->q[q->head][0];
    *hi = q->q[q->head][1];
    q->head = (q->head + 1U) % OHV_SEP_MBOX_Q_CAP;
    q->count--;
    if (q->count == 0) {
        q->raw_status &= ~(1U << 4);
    }
    return true;
}

#endif
