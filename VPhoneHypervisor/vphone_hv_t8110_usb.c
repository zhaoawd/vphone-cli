#define _DARWIN_C_SOURCE
#include "vphone_hv_t8110_usb.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

/* D16AP: the DWC device registers occupy reg[0] + 0xc000, and
 * the wrapper's PIPE PHY status is at reg[1] + 0x20. */
enum {
    PHY_STATUS = 0x10020, GCTL = 0xc110, GSTS = 0xc118, GSNPSID = 0xc120,
    GEVNTADRLO = 0xc400, GEVNTADRHI = 0xc404, GEVNTSIZ = 0xc408, GEVNTCOUNT = 0xc40c,
    DCFG = 0xc700, DCTL = 0xc704, DEVTEN = 0xc708, DSTS = 0xc70c, DGCMD = 0xc714,
    DALEPENA = 0xc720, DEP_BASE = 0xc800, EP_COUNT = 16,
};
#define REG(d, offset) ((d)->reg[(offset) / 4U])
#define RUN_STOP (1U << 31)
#define SOFT_RESET (1U << 30)
#define CMD_ACTIVE (1U << 10)

enum { IRQ_DRD = 0x30b, RINGS = 4, TRB_OWN = 1, TRB_LAST = 2, TRB_IOC = 1 << 11,
       TRB_NORMAL = 1, TRB_SETUP, TRB_STATUS2, TRB_STATUS3, TRB_DATA, TRB_LINK = 8 };
typedef struct {
    uint64_t buffer;
    uint32_t length, control;
} drd_trb_t;
typedef struct {
    uint64_t head;
    uint32_t config;
    bool stalled;
} drd_ep_t;

struct t8110_drd {
    drd_ep_t ep[EP_COUNT];
    uint32_t producer[RINGS];
    bool irq[RINGS];
    vphone_t8110_irq_wake_t wake;
    pthread_mutex_t lock;
    pthread_cond_t changed;
    vphone_t8110_board_t *board;
    vphone_usb_t *usb;
    uint64_t generation;
    bool stopping, trace, running;
    uint32_t reg[VPHONE_T8110_USB_DRD_SIZE / 4U];
};

/* A wake can read this controller or request a board reset. Finish the
 * register update and drop the mutex before delivering the notification. */
static void drd_unlock(t8110_drd_t *d) {
    vphone_t8110_irq_wake_t wake = d->wake;
    d->wake = (vphone_t8110_irq_wake_t){0};
    pthread_mutex_unlock(&d->lock);
    if (wake.callback) wake.callback(wake.ctx);
}

static void update_irq(t8110_drd_t *d) {
    for (unsigned i = 0; i < RINGS; ++i) {
        bool high = !d->stopping && REG(d, GEVNTCOUNT + 16 * i) && !(REG(d, GEVNTSIZ + 16 * i) & (1U << 31));
        if (high == d->irq[i]) continue;
        d->irq[i] = high;
        t8110_usb_set_irq(d->board, IRQ_DRD + i, high, &d->wake);
    }
}

static bool event_space(t8110_drd_t *d, unsigned ring, uint32_t bytes) {
    if (ring >= RINGS) return false;
    uint32_t len = REG(d, GEVNTSIZ + 16 * ring) & 0xfffcU;
    return len >= bytes && REG(d, GEVNTCOUNT + 16 * ring) <= len - bytes;
}

static bool post_event(t8110_drd_t *d, uint32_t event) {
    unsigned ring = (event & 1) ? 0 : d->ep[(event >> 1) & 31].config & 31;
    if (!event_space(d, ring, 4)) return false;
    uint32_t len = REG(d, GEVNTSIZ + 16 * ring) & 0xfffcU;
    uint64_t addr = REG(d, GEVNTADRLO + 16 * ring) | ((uint64_t)REG(d, GEVNTADRHI + 16 * ring) << 32);
    if (!len || (addr & 3) || addr > UINT64_MAX - len || d->producer[ring] >= len ||
        !t8110_usb_dma_transfer(d->board, addr + d->producer[ring], NULL, &event, sizeof(event), &d->wake)) {
        if (d->trace) fprintf(stderr, "[DRD] event rejected base=0x%llx size=%u count=%u\n",
                              addr, len, REG(d, GEVNTCOUNT + 16 * ring));
        return false;
    }
    d->producer[ring] = (d->producer[ring] + 4U) % len;
    REG(d, GEVNTCOUNT + 16 * ring) += 4;
    if (d->trace) fprintf(stderr, "[DRD] ring=%u event=%08x count=%u\n", ring, event, REG(d, GEVNTCOUNT + 16 * ring));
    update_irq(d);
    return true;
}

static bool endpoint_event(t8110_drd_t *d, unsigned ep, unsigned type, unsigned status) {
    return post_event(d, (ep << 1) | (type << 6) | (status << 12));
}

static void ep_command(t8110_drd_t *d, uint32_t off, uint32_t v) {
    unsigned n = (off - DEP_BASE) / 16;
    drd_ep_t *e = &d->ep[n];
    unsigned op = v & 15;
    uint32_t result = v & ~(CMD_ACTIVE | 0xf000U);
    uint32_t p0 = REG(d, off - 4), p1 = REG(d, off - 8);
    switch (op) {
    case 1: e->config = p1; break;
    case 2: case 9: break;
    case 4: e->stalled = true; break;
    case 5: e->stalled = false; break;
    case 6: {
        uint64_t addr = (uint64_t)p0 << 32 | p1;
        if (!addr || (addr & 15)) {
            result |= 1U << 12;
            break;
        }
        e->head = addr;
        result = (result & 0xffffU) | ((n + 1U) << 16);
        break;
    }
    case 7: break;
    case 8: e->head = 0; break;
    default: result |= 1U << 12; break;
    }
    REG(d, off) = result;
    if (v & (1U << 8)) {
        post_event(d, (n << 1) | (7U << 6) | (op << 24) | (result & 0x7f0000U));
    }
    pthread_cond_broadcast(&d->changed);
}

static int32_t bus_reset(void *ctx, uint32_t timeout_ms) {
    (void)timeout_ms;
    t8110_drd_t *d = ctx;
    pthread_mutex_lock(&d->lock);
    bool attached = d->running && !d->stopping;
    if (attached) {
        ++d->generation;
        pthread_cond_broadcast(&d->changed);
    }
    bool ok = attached && (REG(d, DEVTEN) & 6U) == 6U && event_space(d, 0, 8) &&
              post_event(d, (1U << 8) | 1U) && post_event(d, (2U << 8) | 1U);
    drd_unlock(d);
    return ok ? VPHONE_USB_STATUS_OK : attached ? VPHONE_USB_STATUS_IO_ERROR : VPHONE_USB_STATUS_NO_DEVICE;
}

/* Bulk and EP0 requests run on mux workers. No host pointers are retained
 * in guest state. Use one deadline across all the phases of a request. */
static int wait_endpoint(t8110_drd_t *d, unsigned n, uint64_t deadline) {
    if (!d->running || d->stopping) return VPHONE_USB_STATUS_NO_DEVICE;
    uint64_t now = clock_gettime_nsec_np(CLOCK_MONOTONIC);
    if (now >= deadline) return VPHONE_USB_STATUS_TIMEOUT;
    uint64_t ns = deadline - now;
    struct timespec ts = {.tv_sec = (time_t)(ns / 1000000000ULL), .tv_nsec = ns % 1000000000ULL};
    /* RUN_STOP can fall and rise again before this waiter reacquires
     * the mutex. Never let the old request consume a new device's TRB. */
    uint64_t generation = d->generation;
    if (d->wake.callback) {
        drd_unlock(d);
        pthread_mutex_lock(&d->lock);
        /* The wake may have posted a TRB or acknowledged an event. Let the
         * transfer loop recheck the condition before waiting, with the same deadline. */
        if (generation != d->generation || d->stopping) return VPHONE_USB_STATUS_NO_DEVICE;
        return VPHONE_USB_STATUS_OK;
    }
    int rc = pthread_cond_timedwait_relative_np(&d->changed, &d->lock, &ts);
    if (generation != d->generation || d->stopping) return VPHONE_USB_STATUS_NO_DEVICE;
    if (rc && d->trace) fprintf(stderr, "[DRD] wait ep=%u head=0x%llx rc=%d\n", n, d->ep[n].head, rc);
    return rc == 0 ? VPHONE_USB_STATUS_OK : VPHONE_USB_STATUS_TIMEOUT;
}

static int32_t transfer(t8110_drd_t *d, unsigned ep, unsigned kind, uint8_t *data,
                        uint32_t length, uint32_t *transferred, uint64_t deadline) {
    drd_ep_t *e = &d->ep[ep];
    bool notified = false;
    uint32_t done = 0, walked = 0;
    while (!d->stopping && d->running) {
        if (e->stalled || (ep < 2 && d->ep[ep ^ 1].stalled)) return VPHONE_USB_STATUS_PIPE_STALL;
        uint64_t addr = e->head;
        drd_trb_t trb = {0};
        if (addr && (addr > UINT64_MAX - sizeof(trb) ||
                     !t8110_usb_dma_transfer(d->board, addr, &trb, NULL, sizeof(trb), &d->wake))) {
            if (d->trace) fprintf(stderr, "[DRD] failed to fetch ep=%u trb=0x%llx\n", ep, addr);
            return VPHONE_USB_STATUS_IO_ERROR;
        }
        if (!(trb.control & TRB_OWN)) {
            if (!notified && kind != TRB_SETUP && (ep < 2 || (e->config & (1U << 10)))) {
                unsigned phase = ep >= 2 ? 0 : kind == TRB_DATA ? 1 : 2;
                if (!endpoint_event(d, ep, 3, phase)) return VPHONE_USB_STATUS_IO_ERROR;
                notified = true;
            }
            int rc = wait_endpoint(d, ep, deadline);
            if (rc) return rc;
            continue;
        }
        uint32_t size = trb.length & 0xffffffU;
        unsigned type = (trb.control >> 4) & 63;
        if (d->trace) fprintf(stderr, "[DRD] ep=%u trb=0x%llx type=%u size=%u requested=%u ctl=%x\n",
                             ep, addr, type, size, length, trb.control);
        if (type == TRB_LINK && ep >= 2 && trb.buffer && !(trb.buffer & 15)) {
            if (++walked > 256) return VPHONE_USB_STATUS_IO_ERROR;
            e->head = trb.buffer;
            continue;
        }
        if (type != kind || (type == TRB_SETUP && size < 8)) return VPHONE_USB_STATUS_IO_ERROR;
        uint32_t n = length - done;
        if (n > size) n = size;
        bool last = (trb.control & TRB_LAST) != 0 || ep < 2;
        bool ioc = (trb.control & TRB_IOC) != 0;
        /* Backpressure must precede DMA and ownership changes. After an
         * ACK, recheck the endpoint and refetch the current descriptor. */
        unsigned ring = e->config & 31;
        if ((last || ioc || n < size) && !event_space(d, ring, 4)) {
            if (ring >= RINGS || !(REG(d, GEVNTSIZ + 16 * ring) & 0xfffcU))
                return VPHONE_USB_STATUS_IO_ERROR;
            int rc = wait_endpoint(d, ep, deadline);
            if (rc) return rc;
            continue;
        }
        if (++walked > 256) return VPHONE_USB_STATUS_IO_ERROR;
        if (n) {
            if (!data) return VPHONE_USB_STATUS_IO_ERROR;
            uint8_t *buf = data + done;
            if (!t8110_usb_dma_transfer(d->board, trb.buffer, ep & 1 ? buf : NULL,
                                         ep & 1 ? NULL : buf, n, &d->wake))
                return VPHONE_USB_STATUS_IO_ERROR;
        }
        done += n;
        trb.length = size - n;
        trb.control &= ~TRB_OWN;
        if (!t8110_usb_dma_transfer(d->board, addr, NULL, &trb, sizeof(trb), &d->wake))
            return VPHONE_USB_STATUS_IO_ERROR;
        e->head = last ? 0 : addr + sizeof(trb);
        unsigned status = (n < size ? 2 : 0) | (ioc ? 4 : 0) | (last ? 8 : 0);
        if ((last || ioc || n < size) && !endpoint_event(d, ep, last ? 1 : 2, status))
            return VPHONE_USB_STATUS_IO_ERROR;
        if (last || ioc || done == length) {
            *transferred = done;
            return VPHONE_USB_STATUS_OK;
        }
    }
    return VPHONE_USB_STATUS_NO_DEVICE;
}

static int32_t drd_control(void *ctx, const uint8_t setup[8], uint8_t *data, uint32_t timeout_ms,
                           uint32_t *transferred) {
    t8110_drd_t *d = ctx;
    uint8_t packet[8];
    memcpy(packet, setup, 8);
    uint32_t length = setup[6] | ((uint32_t)setup[7] << 8), ignored = 0;
    unsigned in = setup[0] >> 7;
    uint64_t deadline = clock_gettime_nsec_np(CLOCK_MONOTONIC) + timeout_ms * 1000000ULL;
    pthread_mutex_lock(&d->lock);
    *transferred = 0;
    d->ep[0].stalled = d->ep[1].stalled = false;
    int rc = transfer(d, 0, TRB_SETUP, packet, 8, &ignored, deadline);
    if (!rc && length) rc = transfer(d, in, TRB_DATA, data, length, transferred, deadline);
    if (!rc) rc = transfer(d, length ? !in : 1, length ? TRB_STATUS3 : TRB_STATUS2,
                           NULL, 0, &ignored, deadline);
    if (d->trace) fprintf(stderr, "[DRD] control type=%02x request=%02x value=%02x%02x len=%u got=%u rc=%d\n",
                          setup[0], setup[1], setup[3], setup[2], length, *transferred, rc);
    drd_unlock(d);
    return rc;
}

static int32_t drd_bulk(void *ctx, uint8_t endpoint, uint8_t *data, uint32_t length,
                        uint32_t timeout_ms, uint32_t *transferred) {
    unsigned ep = (endpoint & 15U) * 2 + (endpoint >> 7);
    if (ep < 2 || ep >= EP_COUNT) return VPHONE_USB_STATUS_INVALID;
    t8110_drd_t *d = ctx;
    uint64_t deadline = clock_gettime_nsec_np(CLOCK_MONOTONIC) + timeout_ms * 1000000ULL;
    pthread_mutex_lock(&d->lock);
    int rc = transfer(d, ep, TRB_NORMAL, data, length, transferred, deadline);
    drd_unlock(d);
    return rc;
}

static uint32_t read_reg(t8110_drd_t *d, uint32_t off) {
    switch (off) {
    case PHY_STATUS: return d->stopping ? 0 : 1U << 30;
    case GSTS:
        for (unsigned i = 0; i < RINGS; ++i) if (d->irq[i]) return 1U | (1U << 6);
        return 1U;
    case DSTS:
        return (1U << 17) | (d->running ? 0 : (1U << 22) | (1U << 23));
    case GSNPSID: return 0x5533330aU;
    case 0xc140: return (64U << 8) | (64U << 16) | 2U;
    case 0xc144: return RINGS << 15;
    case 0xc14c: return (EP_COUNT << 12) | ((EP_COUNT / 2) << 18) | 5U;
    case 0xc15c: return 0x10001000U;
    default: return REG(d, off);
    }
}

static void write_reg(t8110_drd_t *d, uint32_t off, uint32_t v) {
    if (d->trace && off >= GEVNTADRLO)
        fprintf(stderr, "[DRD] write +%x=%08x\n", off, v);
    if (off == DCTL) {
        if (v & SOFT_RESET) v = 0;
        bool running = (v & RUN_STOP) && !d->stopping;
        if (!running) {
            ++d->generation;
            memset(d->producer, 0, sizeof(d->producer));
            for (unsigned i = 0; i < RINGS; ++i) REG(d, GEVNTCOUNT + 16 * i) = 0;
            memset(d->ep, 0, sizeof(d->ep));
            update_irq(d);
        }
        if (d->running != running) {
            d->running = running;
            pthread_cond_broadcast(&d->changed);
            vphone_usb_native_connected(d->usb, running);
        }
    } else if (off >= GEVNTCOUNT && off < GEVNTADRLO + 16 * RINGS && (off & 15) == 12) {
        uint32_t ack = v & 0xfffcU;
        if (ack && ack <= REG(d, off)) {
            REG(d, off) -= ack;
            pthread_cond_broadcast(&d->changed);
        }
        update_irq(d);
        return;
    } else if (off >= GEVNTSIZ && off < GEVNTADRLO + 16 * RINGS && (off & 15) == 8) {
        if (!REG(d, off + 4) && (v & 0xfffcU) != (REG(d, off) & 0xfffcU))
            d->producer[(off - GEVNTADRLO) / 16] = 0;
        REG(d, off) = v;
        update_irq(d);
        return;
    } else if (off == DGCMD) {
        v &= ~CMD_ACTIVE;
    } else if (off >= DEP_BASE && off < DEP_BASE + 16 * EP_COUNT && (off & 15) == 12) {
        ep_command(d, off, v);
        return;
    }
    REG(d, off) = v;
}

static bool valid_access(uint32_t offset, uint32_t width) {
    return (width == 4 || width == 8) && !(offset & (width - 1)) &&
           offset <= VPHONE_T8110_USB_DRD_SIZE - width;
}

bool t8110_drd_read(t8110_drd_t *d, uint32_t offset, uint32_t width, uint64_t *value) {
    if (!valid_access(offset, width) || !value) return false;
    pthread_mutex_lock(&d->lock);
    *value = read_reg(d, offset);
    if (width == 8) *value |= (uint64_t)read_reg(d, offset + 4) << 32;
    drd_unlock(d);
    return true;
}

bool t8110_drd_write(t8110_drd_t *d, uint32_t offset, uint32_t width, uint64_t value) {
    if (!valid_access(offset, width)) return false;
    pthread_mutex_lock(&d->lock);
    if (!d->stopping) {
        write_reg(d, offset, (uint32_t)value);
        if (width == 8) write_reg(d, offset + 4, (uint32_t)(value >> 32));
    }
    drd_unlock(d);
    return true;
}

t8110_drd_t *t8110_drd_create(vphone_t8110_board_t *board, vphone_usb_t *usb) {
    if (!board || !usb) return NULL;
    t8110_drd_t *d = calloc(1, sizeof(*d));
    if (!d) return NULL;
    if (pthread_mutex_init(&d->lock, NULL)) {
        free(d);
        return NULL;
    }
    if (pthread_cond_init(&d->changed, NULL)) {
        pthread_mutex_destroy(&d->lock);
        free(d);
        return NULL;
    }
    d->board = board;
    d->usb = usb;
    d->trace = getenv("T8110_TRACE_USB") != NULL;
    static const vphone_usb_native_ops_t ops = {.control = drd_control, .bulk = drd_bulk, .reset = bus_reset};
    if (!vphone_usb_set_native(usb, &ops, d)) {
        t8110_drd_destroy(d);
        return NULL;
    }
    return d;
}

static void drd_reset_locked(t8110_drd_t *d) {
    ++d->generation;
    memset(d->reg, 0, sizeof(d->reg));
    memset(d->ep, 0, sizeof(d->ep));
    memset(d->producer, 0, sizeof(d->producer));
    update_irq(d);
    if (d->running) vphone_usb_native_connected(d->usb, false);
    d->running = false;
    pthread_cond_broadcast(&d->changed);
}

void t8110_drd_cold_reset(t8110_drd_t *d) {
    pthread_mutex_lock(&d->lock);
    drd_reset_locked(d);
    t8110_usb_dart_reset(d->board);
    drd_unlock(d);
}

void t8110_drd_stop(t8110_drd_t *d) {
    pthread_mutex_lock(&d->lock);
    d->stopping = true;
    drd_reset_locked(d);
    drd_unlock(d);
}

void t8110_drd_destroy(t8110_drd_t *d) {
    pthread_cond_destroy(&d->changed);
    pthread_mutex_destroy(&d->lock);
    free(d);
}
