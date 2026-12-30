#define _DARWIN_C_SOURCE
#include "vphone_hv_t8110_board.h"

#include <CommonCrypto/CommonCryptor.h>
#include <errno.h>
#include <fcntl.h>
#include <mach/mach_time.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

/* ==================== Helpers ==================== */

static void board_set_err(char *buf, size_t cap, const char *msg) {
    if (buf && cap > 0U) {
        snprintf(buf, cap, "%s", msg ? msg : "unknown error");
    }
}

static bool range_contains(uint64_t base, uint64_t size, uint64_t ipa, uint32_t width, uint64_t *out_off) {
    if (width == 0U || ipa < base || (uint64_t)width > size) return false;
    uint64_t off = ipa - base;
    if (off > size - (uint64_t)width) return false;
    if (out_off) *out_off = off;
    return true;
}

/* ==================== Userspace AIC2 (`aic,2`) ==================== */

static int aic2_find_asserted_locked(const vphone_t8110_aic2_t *aic) {
    if ((aic->control & 1U) == 0U) return -1;
    const uint32_t active_slots = VPHONE_T8110_AIC2_LINE_COUNT / 32U;
    for (uint32_t idx = 0U; idx < active_slots; idx++) {
        uint32_t deliverable = (aic->lines[idx] | aic->software[idx]) & ~aic->masked[idx];
        if (deliverable != 0U) {
            int bit = __builtin_ctz(deliverable);
            return (int)(idx * 32U + (uint32_t)bit);
        }
    }
    return -1;
}

static bool aic2_refresh_pending_locked(vphone_t8110_aic2_t *aic) {
    bool now = (aic2_find_asserted_locked(aic) >= 0);
    atomic_store_explicit(&aic->pending_atomic, now, memory_order_release);
    return now;
}

void vphone_t8110_aic2_init(vphone_t8110_aic2_t *aic, vphone_t8110_irq_wake_fn wake_cb, void *wake_ctx) {
    if (!aic) return;
    memset(aic, 0, sizeof(*aic));
    pthread_mutex_init(&aic->lock, NULL);
    for (uint32_t i = 0U; i < VPHONE_T8110_AIC2_SLOTS; i++) {
        aic->masked[i] = UINT32_MAX;
    }
    atomic_init(&aic->pending_atomic, false);
    aic->wake_cb = wake_cb;
    aic->wake_ctx = wake_ctx;
}

void vphone_t8110_aic2_destroy(vphone_t8110_aic2_t *aic) {
    if (!aic) return;
    pthread_mutex_destroy(&aic->lock);
}

void vphone_t8110_aic2_set_wake_cb(vphone_t8110_aic2_t *aic, vphone_t8110_irq_wake_fn wake_cb, void *wake_ctx) {
    if (!aic) return;
    pthread_mutex_lock(&aic->lock);
    aic->wake_cb = wake_cb;
    aic->wake_ctx = wake_ctx;
    pthread_mutex_unlock(&aic->lock);
}

bool vphone_t8110_aic2_is_pending(const vphone_t8110_aic2_t *aic) {
    if (!aic) return false;
    return atomic_load_explicit(&aic->pending_atomic, memory_order_acquire);
}

bool vphone_t8110_aic2_set_line_source(vphone_t8110_aic2_t *aic, uint32_t irq, uint8_t source_id, bool high) {
    if (!aic || irq >= VPHONE_T8110_AIC2_LINE_COUNT || source_id >= VPHONE_T8110_AIC2_MAX_SOURCES) {
        return false;
    }
    vphone_t8110_irq_wake_fn wake_cb = NULL;
    void *wake_ctx = NULL;
    bool should_wake = false;

    pthread_mutex_lock(&aic->lock);
    const uint32_t src_bit = 1U << source_id;
    const bool was_pending = atomic_load_explicit(&aic->pending_atomic, memory_order_relaxed);
    if (high) {
        aic->line_sources[irq] |= src_bit;
    } else {
        aic->line_sources[irq] &= ~src_bit;
    }
    const bool line_high = (aic->line_sources[irq] != 0U);
    const uint32_t slot = irq / 32U;
    const uint32_t bit = 1U << (irq % 32U);
    if (line_high) {
        aic->lines[slot] |= bit;
    } else {
        aic->lines[slot] &= ~bit;
    }
    const bool now_pending = aic2_refresh_pending_locked(aic);
    if (now_pending && (!was_pending || (high && (aic->masked[slot] & bit) == 0U))) {
        wake_cb = aic->wake_cb;
        wake_ctx = aic->wake_ctx;
        should_wake = (wake_cb != NULL);
    }
    pthread_mutex_unlock(&aic->lock);

    if (should_wake) {
        wake_cb(wake_ctx);
    }
    return true;
}

bool vphone_t8110_aic2_set_line(vphone_t8110_aic2_t *aic, uint32_t irq, bool high) {
    return vphone_t8110_aic2_set_line_source(aic, irq, 0U, high);
}

uint32_t vphone_t8110_aic2_line_refcount(vphone_t8110_aic2_t *aic, uint32_t irq) {
    if (!aic || irq >= VPHONE_T8110_AIC2_LINE_COUNT) return 0U;
    pthread_mutex_lock(&aic->lock);
    uint32_t rc = (uint32_t)__builtin_popcount(aic->line_sources[irq]);
    pthread_mutex_unlock(&aic->lock);
    return rc;
}

bool vphone_t8110_aic2_read(vphone_t8110_aic2_t *aic, uint64_t offset, uint32_t *out_val) {
    if (!aic || !out_val || (offset & 3ULL) != 0ULL) return false;
    bool ok = true;
    uint32_t val = 0U;

    pthread_mutex_lock(&aic->lock);
    if (offset == 0x0ULL) {
        val = 2U;
    } else if (offset == 0x4ULL) {
        val = VPHONE_T8110_AIC2_LINE_COUNT;
    } else if (offset == 0x8ULL || offset == 0x10ULL) {
        val = 0U;
    } else if (offset == 0xcULL) {
        val = VPHONE_T8110_AIC2_CAPACITY | (1U << 24);
    } else if (offset == 0x14ULL) {
        val = aic->control;
    } else if (offset >= VPHONE_T8110_AIC2_TS_CFG_BASE &&
               offset < VPHONE_T8110_AIC2_TS_CFG_BASE + (uint64_t)VPHONE_T8110_AIC2_TS_COUNT * 4ULL) {
        val = aic->ts_cfg[(offset - VPHONE_T8110_AIC2_TS_CFG_BASE) / 4ULL];
    } else if (offset >= VPHONE_T8110_AIC2_REG_CONFIG && offset < VPHONE_T8110_AIC2_REG_SW_SET) {
        val = aic->routes[(offset - VPHONE_T8110_AIC2_REG_CONFIG) / 4ULL];
    } else if (offset >= VPHONE_T8110_AIC2_REG_SW_SET && offset < VPHONE_T8110_AIC2_REG_MASK_SET) {
        uint32_t slot = (uint32_t)((offset % VPHONE_T8110_AIC2_BANK_BYTES) / 4ULL);
        val = aic->software[slot];
    } else if (offset >= VPHONE_T8110_AIC2_REG_MASK_SET && offset < VPHONE_T8110_AIC2_REG_HW_STATE) {
        uint32_t slot = (uint32_t)((offset % VPHONE_T8110_AIC2_BANK_BYTES) / 4ULL);
        val = aic->masked[slot];
    } else if (offset >= VPHONE_T8110_AIC2_REG_HW_STATE &&
               offset < VPHONE_T8110_AIC2_REG_HW_STATE + VPHONE_T8110_AIC2_BANK_BYTES) {
        uint32_t slot = (uint32_t)((offset % VPHONE_T8110_AIC2_BANK_BYTES) / 4ULL);
        val = aic->lines[slot];
    } else if (offset >= VPHONE_T8110_AIC2_HW_SW_SET &&
               offset < VPHONE_T8110_AIC2_HW_SW_SET + 2ULL * VPHONE_T8110_AIC2_HW_BANK_BYTES) {
        uint32_t slot = (uint32_t)(((offset - VPHONE_T8110_AIC2_HW_SW_SET) % VPHONE_T8110_AIC2_HW_BANK_BYTES) / 4ULL);
        val = (slot < VPHONE_T8110_AIC2_SLOTS) ? aic->software[slot] : 0U;
    } else if (offset >= VPHONE_T8110_AIC2_HW_MASK_SET &&
               offset < VPHONE_T8110_AIC2_HW_MASK_SET + 2ULL * VPHONE_T8110_AIC2_HW_BANK_BYTES) {
        uint32_t slot = (uint32_t)(((offset - VPHONE_T8110_AIC2_HW_MASK_SET) % VPHONE_T8110_AIC2_HW_BANK_BYTES) / 4ULL);
        val = (slot < VPHONE_T8110_AIC2_SLOTS) ? aic->masked[slot] : UINT32_MAX;
    } else if (offset >= VPHONE_T8110_AIC2_HW_HW_STATE &&
               offset < VPHONE_T8110_AIC2_HW_HW_STATE + VPHONE_T8110_AIC2_HW_BANK_BYTES) {
        uint32_t slot = (uint32_t)((offset - VPHONE_T8110_AIC2_HW_HW_STATE) / 4ULL);
        val = (slot < VPHONE_T8110_AIC2_SLOTS) ? aic->lines[slot] : 0U;
    } else if (offset == VPHONE_T8110_AIC2_REG_EVENT || offset == VPHONE_T8110_AIC2_IACK_OFFSET) {
        int irq = aic2_find_asserted_locked(aic);
        if (irq >= 0) {
            uint32_t uirq = (uint32_t)irq;
            aic->masked[uirq / 32U] |= (1U << (uirq % 32U));
            val = 0x10000U | uirq;
            aic->last_event = val;
            aic->events_claimed++;
            (void)aic2_refresh_pending_locked(aic);
        } else {
            val = 0U;
        }
    } else {
        ok = false;
    }
    pthread_mutex_unlock(&aic->lock);

    if (ok) *out_val = val;
    return ok;
}

bool vphone_t8110_aic2_write(vphone_t8110_aic2_t *aic, uint64_t offset, uint32_t val) {
    if (!aic || (offset & 3ULL) != 0ULL) return false;
    bool ok = true;
    vphone_t8110_irq_wake_fn wake_cb = NULL;
    void *wake_ctx = NULL;
    bool should_wake = false;

    pthread_mutex_lock(&aic->lock);
    const bool was_pending = atomic_load_explicit(&aic->pending_atomic, memory_order_relaxed);
    const uint32_t slot = (uint32_t)((offset % VPHONE_T8110_AIC2_BANK_BYTES) / 4ULL);

    if (offset == 0x10ULL) {
        if ((val & 1U) != 0U) {
            /* Reset AIC2 config, routes, software latch & masks while preserving hardware input lines. */
            aic->control = 0U;
            memset(aic->routes, 0, sizeof(aic->routes));
            memset(aic->software, 0, sizeof(aic->software));
            for (uint32_t i = 0U; i < VPHONE_T8110_AIC2_SLOTS; i++) {
                aic->masked[i] = UINT32_MAX;
            }
        }
    } else if (offset == 0x14ULL) {
        aic->control = val;
    } else if (offset >= VPHONE_T8110_AIC2_TS_CFG_BASE &&
               offset < VPHONE_T8110_AIC2_TS_CFG_BASE + (uint64_t)VPHONE_T8110_AIC2_TS_COUNT * 4ULL) {
        aic->ts_cfg[(offset - VPHONE_T8110_AIC2_TS_CFG_BASE) / 4ULL] = val;
    } else if (offset >= VPHONE_T8110_AIC2_REG_CONFIG && offset < VPHONE_T8110_AIC2_REG_SW_SET) {
        aic->routes[(offset - VPHONE_T8110_AIC2_REG_CONFIG) / 4ULL] = val;
    } else if (offset >= VPHONE_T8110_AIC2_REG_SW_SET && offset < VPHONE_T8110_AIC2_REG_SW_CLR) {
        aic->software[slot] |= val;
    } else if (offset >= VPHONE_T8110_AIC2_REG_SW_CLR && offset < VPHONE_T8110_AIC2_REG_MASK_SET) {
        aic->software[slot] &= ~val;
    } else if (offset >= VPHONE_T8110_AIC2_REG_MASK_SET && offset < VPHONE_T8110_AIC2_REG_MASK_CLR) {
        aic->masked[slot] |= val;
    } else if (offset >= VPHONE_T8110_AIC2_REG_MASK_CLR && offset < VPHONE_T8110_AIC2_REG_HW_STATE) {
        aic->masked[slot] &= ~val;
    } else if (offset >= VPHONE_T8110_AIC2_HW_SW_SET && offset < VPHONE_T8110_AIC2_HW_SW_CLR) {
        uint32_t hw_slot = (uint32_t)((offset - VPHONE_T8110_AIC2_HW_SW_SET) / 4ULL);
        if (hw_slot < VPHONE_T8110_AIC2_SLOTS) aic->software[hw_slot] |= val;
    } else if (offset >= VPHONE_T8110_AIC2_HW_SW_CLR && offset < VPHONE_T8110_AIC2_HW_MASK_SET) {
        uint32_t hw_slot = (uint32_t)((offset - VPHONE_T8110_AIC2_HW_SW_CLR) / 4ULL);
        if (hw_slot < VPHONE_T8110_AIC2_SLOTS) aic->software[hw_slot] &= ~val;
    } else if (offset >= VPHONE_T8110_AIC2_HW_MASK_SET && offset < VPHONE_T8110_AIC2_HW_MASK_CLR) {
        uint32_t hw_slot = (uint32_t)((offset - VPHONE_T8110_AIC2_HW_MASK_SET) / 4ULL);
        if (hw_slot < VPHONE_T8110_AIC2_SLOTS) aic->masked[hw_slot] |= val;
    } else if (offset >= VPHONE_T8110_AIC2_HW_MASK_CLR && offset < VPHONE_T8110_AIC2_HW_HW_STATE) {
        uint32_t hw_slot = (uint32_t)((offset - VPHONE_T8110_AIC2_HW_MASK_CLR) / 4ULL);
        if (hw_slot < VPHONE_T8110_AIC2_SLOTS) aic->masked[hw_slot] &= ~val;
    } else {
        ok = false;
    }

    if (ok) {
        bool now_pending = aic2_refresh_pending_locked(aic);
        if (now_pending && !was_pending) {
            wake_cb = aic->wake_cb;
            wake_ctx = aic->wake_ctx;
            should_wake = (wake_cb != NULL);
        }
    }
    pthread_mutex_unlock(&aic->lock);

    if (should_wake) {
        wake_cb(wake_ctx);
    }
    return ok;
}

/* ==================== Samsung UART (`uart-1,samsung`) ==================== */

#define UART_UCON_RX_EN    (1U << 12)
#define UART_UCON_TX_EN    (1U << 13)
#define UART_UTRSTAT_RX_L  (1U << 4)
#define UART_UTRSTAT_TX_L  (1U << 5)
#define UART_UINT_RXD      (1U << 0)
#define UART_UINT_TXD      (1U << 2)

static uint32_t uart_uintsp_locked(const vphone_t8110_uart_t *u) {
    uint32_t sp = 0U;
    if ((u->latched & UART_UTRSTAT_RX_L) != 0U) sp |= UART_UINT_RXD;
    if ((u->latched & UART_UTRSTAT_TX_L) != 0U) sp |= UART_UINT_TXD;
    return sp;
}

static bool uart_compute_pending_locked(const vphone_t8110_uart_t *u) {
    bool rx_pend = ((u->ucon & UART_UCON_RX_EN) != 0U) &&
                   ((u->latched & UART_UTRSTAT_RX_L) != 0U) &&
                   ((u->uintm & UART_UINT_RXD) == 0U);
    bool tx_pend = ((u->ucon & UART_UCON_TX_EN) != 0U) &&
                   ((u->latched & UART_UTRSTAT_TX_L) != 0U) &&
                   ((u->uintm & UART_UINT_TXD) == 0U);
    return rx_pend || tx_pend;
}

void vphone_t8110_uart_init(vphone_t8110_uart_t *u,
                            vphone_t8110_uart_irq_fn irq_cb, void *irq_ctx,
                            vphone_t8110_uart_tx_fn tx_cb, void *tx_ctx) {
    if (!u) return;
    memset(u, 0, sizeof(*u));
    pthread_mutex_init(&u->lock, NULL);
    u->irq_cb = irq_cb;
    u->irq_ctx = irq_ctx;
    u->tx_cb = tx_cb;
    u->tx_ctx = tx_ctx;
}

void vphone_t8110_uart_destroy(vphone_t8110_uart_t *u) {
    if (!u) return;
    pthread_mutex_destroy(&u->lock);
}

void vphone_t8110_uart_set_tx_cb(vphone_t8110_uart_t *u, vphone_t8110_uart_tx_fn tx_cb, void *tx_ctx) {
    if (!u) return;
    pthread_mutex_lock(&u->lock);
    u->tx_cb = tx_cb;
    u->tx_ctx = tx_ctx;
    pthread_mutex_unlock(&u->lock);
}

bool vphone_t8110_uart_is_pending(vphone_t8110_uart_t *u) {
    if (!u) return false;
    pthread_mutex_lock(&u->lock);
    bool pend = uart_compute_pending_locked(u);
    pthread_mutex_unlock(&u->lock);
    return pend;
}

bool vphone_t8110_uart_receive(vphone_t8110_uart_t *u, uint8_t byte) {
    if (!u) return false;
    bool notify = false;
    bool level = false;
    vphone_t8110_uart_irq_fn irq_cb = NULL;
    void *irq_ctx = NULL;

    pthread_mutex_lock(&u->lock);
    if (u->rx_count >= VPHONE_T8110_UART_RX_FIFO_CAP) {
        pthread_mutex_unlock(&u->lock);
        return false;
    }
    u->rx_fifo[u->rx_tail] = byte;
    u->rx_tail = (u->rx_tail + 1U) % VPHONE_T8110_UART_RX_FIFO_CAP;
    u->rx_count++;
    u->latched |= UART_UTRSTAT_RX_L;
    level = uart_compute_pending_locked(u);
    if (level != u->irq_level) {
        u->irq_level = level;
        irq_cb = u->irq_cb;
        irq_ctx = u->irq_ctx;
        notify = (irq_cb != NULL);
    }
    pthread_mutex_unlock(&u->lock);

    if (notify) irq_cb(level, irq_ctx);
    return true;
}

bool vphone_t8110_uart_read(vphone_t8110_uart_t *u, uint64_t offset, uint32_t width, uint32_t *out_val) {
    if (!u || !out_val) return false;
    if (!(width == 4U || (width == 1U && offset == 0x24ULL))) return false;

    bool ok = true;
    uint32_t val = 0U;
    bool notify = false;
    bool level = false;
    vphone_t8110_uart_irq_fn irq_cb = NULL;
    void *irq_ctx = NULL;

    pthread_mutex_lock(&u->lock);
    switch (offset) {
    case 0x00ULL: val = u->ulcon; break;
    case 0x04ULL: val = u->ucon; break;
    case 0x08ULL: val = u->ufcon; break;
    case 0x0cULL: val = u->umcon; break;
    case 0x10ULL: val = u->latched | (u->rx_count == 0U ? 6U : 7U); break;
    case 0x14ULL: /* UERSTAT */
    case 0x1cULL: /* UMSTAT */
        val = 0U;
        break;
    case 0x18ULL: /* UFSTAT */
        val = (u->rx_count >= VPHONE_T8110_UART_RX_FIFO_CAP) ? (1U << 8) : u->rx_count;
        break;
    case 0x24ULL: /* URXH */
        if (u->rx_count > 0U) {
            val = u->rx_fifo[u->rx_head];
            u->rx_head = (u->rx_head + 1U) % VPHONE_T8110_UART_RX_FIFO_CAP;
            u->rx_count--;
        } else {
            val = 0U;
        }
        break;
    case 0x28ULL: val = u->ubrdiv; break;
    case 0x2cULL: val = u->ufrac; break;
    case 0x30ULL: /* UINTP */
        val = uart_uintsp_locked(u) & ~u->uintm;
        break;
    case 0x34ULL: /* UINTSP */
        val = uart_uintsp_locked(u);
        break;
    case 0x38ULL: /* UINTM */
        val = u->uintm;
        break;
    default:
        ok = false;
        break;
    }

    if (ok) {
        level = uart_compute_pending_locked(u);
        if (level != u->irq_level) {
            u->irq_level = level;
            irq_cb = u->irq_cb;
            irq_ctx = u->irq_ctx;
            notify = (irq_cb != NULL);
        }
    }
    pthread_mutex_unlock(&u->lock);

    if (notify) irq_cb(level, irq_ctx);
    if (ok) *out_val = val;
    return ok;
}

bool vphone_t8110_uart_write(vphone_t8110_uart_t *u, uint64_t offset, uint32_t width, uint32_t val) {
    if (!u) return false;
    if (!(width == 4U || (width == 1U && offset == 0x20ULL))) return false;

    bool ok = true;
    bool notify = false;
    bool level = false;
    vphone_t8110_uart_irq_fn irq_cb = NULL;
    void *irq_ctx = NULL;
    bool has_tx = false;
    uint8_t tx_byte = 0U;
    vphone_t8110_uart_tx_fn tx_cb = NULL;
    void *tx_ctx = NULL;

    pthread_mutex_lock(&u->lock);
    switch (offset) {
    case 0x00ULL: u->ulcon = val; break;
    case 0x04ULL: u->ucon = val; break;
    case 0x08ULL:
        if ((val & 2U) != 0U) {
            u->rx_head = 0U;
            u->rx_tail = 0U;
            u->rx_count = 0U;
            u->latched &= ~UART_UTRSTAT_RX_L;
        }
        u->ufcon = val & ~6U;
        break;
    case 0x0cULL: u->umcon = val; break;
    case 0x10ULL:
        u->latched &= ~val;
        if (u->rx_count > 0U) u->latched |= UART_UTRSTAT_RX_L;
        break;
    case 0x20ULL: /* UTXH */
        tx_byte = (uint8_t)(val & 0xffU);
        if (u->tx_len < VPHONE_T8110_UART_TX_CAPTURE_CAP) {
            u->tx_buf[u->tx_len++] = tx_byte;
        }
        u->tx_total++;
        u->latched |= UART_UTRSTAT_TX_L;
        tx_cb = u->tx_cb;
        tx_ctx = u->tx_ctx;
        has_tx = (tx_cb != NULL);
        break;
    case 0x28ULL: u->ubrdiv = val; break;
    case 0x2cULL: u->ufrac = val; break;
    case 0x30ULL: /* UINTP (W1C) */
    case 0x34ULL: /* UINTSP (W1C) */
        if ((val & UART_UINT_RXD) != 0U) {
            u->latched &= ~UART_UTRSTAT_RX_L;
            if (u->rx_count > 0U) u->latched |= UART_UTRSTAT_RX_L;
        }
        if ((val & UART_UINT_TXD) != 0U) {
            u->latched &= ~UART_UTRSTAT_TX_L;
        }
        break;
    case 0x38ULL: /* UINTM */
        u->uintm = val & 0xfU;
        break;
    default:
        ok = false;
        break;
    }

    if (ok) {
        level = uart_compute_pending_locked(u);
        if (level != u->irq_level) {
            u->irq_level = level;
            irq_cb = u->irq_cb;
            irq_ctx = u->irq_ctx;
            notify = (irq_cb != NULL);
        }
    }
    pthread_mutex_unlock(&u->lock);

    if (has_tx) tx_cb(tx_byte, tx_ctx);
    if (notify) irq_cb(level, irq_ctx);
    return ok;
}

size_t vphone_t8110_uart_copy_tx(vphone_t8110_uart_t *u, uint8_t *out_buf, size_t cap) {
    if (!u) return 0U;
    pthread_mutex_lock(&u->lock);
    size_t n = u->tx_len;
    if (out_buf && cap > 0U) {
        size_t cp = (n < cap) ? n : cap;
        if (cp > 0U) memcpy(out_buf, u->tx_buf, cp);
    }
    pthread_mutex_unlock(&u->lock);
    return n;
}

void vphone_t8110_uart_clear_tx(vphone_t8110_uart_t *u) {
    if (!u) return;
    pthread_mutex_lock(&u->lock);
    u->tx_len = 0U;
    pthread_mutex_unlock(&u->lock);
}

/* ==================== D16AP PMGR & DART Sub-Models ==================== */

enum {
    PMGR_IDX_SIO_BUSIF  = 0,
    PMGR_IDX_SIO        = 1,
    PMGR_IDX_UART_P     = 2,
    PMGR_IDX_UART0      = 3,
    PMGR_IDX_RMX        = 4,
    PMGR_IDX_DISP0_SYS  = 5,
    PMGR_IDX_DISP0_FE   = 6,
    PMGR_IDX_DISP0_CPU0 = 7,
    PMGR_IDX_GFX        = 8,
    PMGR_GATE_COUNT     = 9,
};

typedef struct {
    uint16_t id;
    int8_t   parent_idx; /* -1 = root */
    uint64_t addr;
} pmgr_gate_desc_t;

static const pmgr_gate_desc_t k_d16ap_pmgr_gates[PMGR_GATE_COUNT] = {
    [PMGR_IDX_SIO_BUSIF]  = { 30U, -1,                  VPHONE_T8110_PMGR_SIO_BUSIF_ADDR },
    [PMGR_IDX_SIO]        = { 31U, PMGR_IDX_SIO_BUSIF,  VPHONE_T8110_PMGR_SIO_ADDR },
    [PMGR_IDX_UART_P]     = { 42U, PMGR_IDX_SIO,        VPHONE_T8110_PMGR_UART_P_ADDR },
    [PMGR_IDX_UART0]      = { 50U, PMGR_IDX_UART_P,     VPHONE_T8110_PMGR_UART0_ADDR },
    [PMGR_IDX_RMX]        = { 75U, -1,                  VPHONE_T8110_PMGR_RMX_ADDR },
    [PMGR_IDX_DISP0_SYS]  = { 81U, PMGR_IDX_RMX,        VPHONE_T8110_PMGR_DISP0_SYS_ADDR },
    [PMGR_IDX_DISP0_FE]   = { 82U, PMGR_IDX_DISP0_SYS,  VPHONE_T8110_PMGR_DISP0_FE_ADDR },
    [PMGR_IDX_DISP0_CPU0] = { 83U, PMGR_IDX_DISP0_FE,   VPHONE_T8110_PMGR_DISP0_CPU0_ADDR },
    [PMGR_IDX_GFX]        = { 98U, -1,                  VPHONE_T8110_PMGR_GFX_ADDR },
};

static const uint32_t k_gfx_asc_irqs[4] = {
    VPHONE_T8110_IRQ_GFX_ASC_0,
    VPHONE_T8110_IRQ_GFX_ASC_1,
    VPHONE_T8110_IRQ_GFX_ASC_2,
    VPHONE_T8110_IRQ_GFX_ASC_3,
};

static const uint32_t k_dcp_asc_irqs[4] = {
    VPHONE_T8110_IRQ_DCP_0,
    VPHONE_T8110_IRQ_DCP_1,
    VPHONE_T8110_IRQ_DCP_2,
    VPHONE_T8110_IRQ_DCP_3,
};

static const uint32_t k_ans_asc_irqs[4] = {
    VPHONE_T8110_IRQ_ANS_ASC_0,
    VPHONE_T8110_IRQ_ANS_ASC_1,
    VPHONE_T8110_IRQ_ANS_ASC_2,
    VPHONE_T8110_IRQ_ANS_ASC_3,
};

#define T8110_DART_MAX_STREAMS 64U
#define T8110_DART_BITMAP_WORDS (T8110_DART_MAX_STREAMS / 32U)

typedef struct {
    uint32_t stream_count;
    bool     strict_display_mode;
    uint8_t  apf_slices; /* PARAMS2 bits [15:8] for DART instances with a paired DAPF */
    bool     is_dapf;    /* True for DAPF filter windows (64-byte slice register array) */
    uint32_t fault_status;
    uint32_t fault_disabled;
    uint32_t fault_secondary;
    uint64_t fault_addr;
    uint32_t enabled_mask[T8110_DART_BITMAP_WORDS];
    uint32_t tcr[T8110_DART_MAX_STREAMS];
    uint32_t ttbr[T8110_DART_MAX_STREAMS];
    uint32_t config_regs[8]; /* +0x10..0x2c */
    uint32_t remap_regs[128]; /* +0x600..0x7fc (T8110 DART stream remap/subpage regs for generic DARTs) */
    uint32_t dapf_regs[512]; /* 0x000..0x7fc for DAPF windows (up to 32 slices * 0x40 B) */
    uint32_t apf_lock;       /* +0x200 / +0x208 lock bits */
    uint64_t generation;
} dart_bank_state_t;

static bool dart_bank_pending(const dart_bank_state_t *d) {
    return ((d->fault_status & 0x7fffU) & ~d->fault_disabled) != 0U;
}

static bool dart_bank_read(const dart_bank_state_t *d, uint64_t off, uint32_t width, uint64_t *out_val) {
    if (width != 4U || (off & 3ULL) != 0ULL) return false;
    if (d->is_dapf) {
        if (off >= (uint64_t)sizeof(d->dapf_regs)) return false;
        *out_val = (uint64_t)d->dapf_regs[off / 4ULL];
        return true;
    }
    uint32_t v = 0U;
    if (off == 0x0ULL) {
        /* PARAMS1: bit 31 = LOCKED/CONFIG_LOCK, bits [27:24] = page_shift (14 = 16 KiB). */
        v = (1U << 31) | (14U << 24);
    } else if (off == 0x4ULL) {
        /* PARAMS2: bit 0 = BYPASS_SUPPORT, bits [15:8] = NUM_APF_SLICES. */
        v = 1U | ((uint32_t)d->apf_slices << 8);
    } else if (off == 0x8ULL) {
        v = (42U << 24) | (36U << 16) | (1U << 8);
    } else if (off == 0xcULL) {
        v = d->stream_count | (d->stream_count << 16);
    } else if (off >= 0x10ULL && off < 0x30ULL) {
        v = d->config_regs[(off - 0x10ULL) / 4ULL];
    } else if (off >= 0x80ULL && off <= 0xa0ULL) {
        v = 0U;
    } else if (off == 0x100ULL) {
        v = d->fault_status;
    } else if (off == 0x104ULL) {
        v = d->fault_disabled;
    } else if (off == 0x170ULL) {
        v = (uint32_t)(d->fault_addr & 0xffffffffULL);
    } else if (off == 0x174ULL) {
        v = (uint32_t)(d->fault_addr >> 32);
    } else if (off == 0x1c0ULL) {
        v = d->fault_secondary;
    } else if (off == 0x200ULL || off == 0x208ULL) {
        v = d->apf_lock;
    } else if ((off >= 0x200ULL && off <= 0x23cULL) || (off >= 0x400ULL && off <= 0x41cULL)) {
        v = 0U;
    } else if (!d->strict_display_mode && off >= 0x600ULL && off < 0x800ULL) {
        v = d->remap_regs[(off - 0x600ULL) / 4ULL];
    } else if (off >= 0xc00ULL && off < 0xc00ULL + (uint64_t)T8110_DART_BITMAP_WORDS * 4ULL) {
        uint32_t widx = (uint32_t)((off - 0xc00ULL) / 4ULL);
        if (d->strict_display_mode && widx > 0U) return false;
        v = d->enabled_mask[widx];
    } else if (off >= 0xc20ULL && off < 0xc20ULL + (uint64_t)T8110_DART_BITMAP_WORDS * 4ULL) {
        uint32_t widx = (uint32_t)((off - 0xc20ULL) / 4ULL);
        if (d->strict_display_mode && widx > 0U) return false;
        v = d->enabled_mask[widx];
    } else if (off >= 0x1000ULL && off < 0x1400ULL) {
        uint32_t sid = (uint32_t)((off - 0x1000ULL) / 4ULL);
        if (sid >= d->stream_count) return false;
        v = d->tcr[sid];
    } else if (off >= 0x1400ULL && off < 0x1800ULL) {
        uint32_t sid = (uint32_t)((off - 0x1400ULL) / 4ULL);
        if (sid >= d->stream_count) return false;
        v = d->ttbr[sid];
    } else {
        return false;
    }
    *out_val = (uint64_t)v;
    return true;
}

static bool dart_bank_write(dart_bank_state_t *d, uint64_t off, uint32_t width, uint64_t raw_val) {
    if (width != 4U || (off & 3ULL) != 0ULL) return false;
    uint32_t v = (uint32_t)raw_val;
    if (d->is_dapf) {
        if (off >= (uint64_t)sizeof(d->dapf_regs)) return false;
        d->dapf_regs[off / 4ULL] = v;
        return true;
    }
    if (off >= 0x10ULL && off < 0x30ULL) {
        d->config_regs[(off - 0x10ULL) / 4ULL] = v;
        return true;
    } else if (off == 0x200ULL || off == 0x208ULL) {
        d->apf_lock |= v;
        return true;
    } else if (off == 0x100ULL) {
        if ((v & 0x80000000U) != 0U) d->fault_status = 0U;
    } else if (off == 0x104ULL) {
        d->fault_disabled = v & 0x7fffU;
    } else if (off == 0x1c0ULL) {
        d->fault_secondary &= ~v;
    } else if (off == 0x80ULL) {
        if (d->strict_display_mode) {
            uint32_t op = v >> 8;
            if (op != 0U && op != 1U) return false;
            if (op == 1U && (v & 0xffU) >= d->stream_count) return false;
        }
        d->generation++;
    } else if (off >= 0x84ULL && off <= 0xa0ULL) {
        d->generation++;
    } else if ((off >= 0x200ULL && off <= 0x23cULL) || (off >= 0x400ULL && off <= 0x41cULL)) {
        return true;
    } else if (!d->strict_display_mode && off >= 0x600ULL && off < 0x800ULL) {
        d->remap_regs[(off - 0x600ULL) / 4ULL] = v;
        d->generation++;
        return true;
    } else if (off >= 0xc00ULL && off < 0xc00ULL + (uint64_t)T8110_DART_BITMAP_WORDS * 4ULL) {
        uint32_t widx = (uint32_t)((off - 0xc00ULL) / 4ULL);
        if (d->strict_display_mode && widx > 0U) return false;
        uint32_t rem = (d->stream_count > widx * 32U) ? (d->stream_count - widx * 32U) : 0U;
        uint32_t known = (rem >= 32U) ? UINT32_MAX : ((rem == 0U) ? 0U : ((1U << rem) - 1U));
        if (d->strict_display_mode && (v & ~known) != 0U) return false;
        d->enabled_mask[widx] |= (v & known);
        d->generation++;
    } else if (off >= 0xc20ULL && off < 0xc20ULL + (uint64_t)T8110_DART_BITMAP_WORDS * 4ULL) {
        uint32_t widx = (uint32_t)((off - 0xc20ULL) / 4ULL);
        if (d->strict_display_mode && widx > 0U) return false;
        uint32_t rem = (d->stream_count > widx * 32U) ? (d->stream_count - widx * 32U) : 0U;
        uint32_t known = (rem >= 32U) ? UINT32_MAX : ((rem == 0U) ? 0U : ((1U << rem) - 1U));
        d->enabled_mask[widx] &= ~(v & known);
        d->generation++;
    } else if (off >= 0x1000ULL && off < 0x1400ULL) {
        uint32_t sid = (uint32_t)((off - 0x1000ULL) / 4ULL);
        if (sid >= d->stream_count) return false;
        if (d->strict_display_mode && v > 1U) return false;
        d->tcr[sid] = v;
        d->generation++;
    } else if (off >= 0x1400ULL && off < 0x1800ULL) {
        uint32_t sid = (uint32_t)((off - 0x1400ULL) / 4ULL);
        if (sid >= d->stream_count) return false;
        if (d->strict_display_mode && (v & 0xc0000002U) != 0U) return false;
        d->ttbr[sid] = v;
        d->generation++;
    } else {
        return false;
    }
    return true;
}

/* Grounded D16AP generic dart,t8110 windows (excluding the 3 display DARTs above). */
#define T8110_GENERIC_DART_COUNT 32U

static const uint64_t k_d16ap_generic_dart_bases[T8110_GENERIC_DART_COUNT] = {
    0x24a808000ULL, 0x24a80c000ULL, /* dart-aop[0..1] */
    0x23b300000ULL, 0x23b304000ULL, /* dart-pmp[0..1] */
    0x25d2c0000ULL,                 /* dart-sep */
    0x235004000ULL,                 /* dart-sio */
    0x23d33c000ULL,                 /* dart-rsm */
    0x24e808000ULL, 0x24e80c000ULL, /* dart-mtp[0..1] */
    0x261030000ULL,                 /* dart-usb */
    0x231350000ULL, 0x23134c000ULL, /* dart-dispgrt[0..1] */
    0x263200000ULL,                 /* dart-scaler */
    0x265004000ULL,                 /* dart-jpeg0 */
    0x26500c000ULL,                 /* dart-jpeg1 */
    0x22c4a8000ULL, 0x22c4b4000ULL, 0x22c4bc000ULL,
    0x22c4b0000ULL, 0x22c4b8000ULL, 0x22c4ac000ULL, /* dart-isp[0..5] */
    0x267030000ULL, 0x267040000ULL, 0x267020000ULL, 0x267044000ULL, /* dart-ave[0..3] */
    0x269010000ULL,                 /* dart-avd */
    0x26d008000ULL,                 /* dart-apr */
    0x26b800000ULL, 0x26b810000ULL, 0x26b820000ULL, 0x26b804000ULL, /* dart-ane[0..3] */
    0x602008000ULL,                 /* dart-apcie1 */
};

#define T8110_GENERIC_DART_EXTRA_BASE 0x603008000ULL /* dart-apcie2 */
#define T8110_GENERIC_DART_TOTAL      (T8110_GENERIC_DART_COUNT + 1U)

static bool find_generic_dart(uint64_t ipa, uint32_t width, uint32_t *out_idx, uint64_t *out_off) {
    for (uint32_t i = 0U; i < T8110_GENERIC_DART_COUNT; i++) {
        if (range_contains(k_d16ap_generic_dart_bases[i], 0x4000ULL, ipa, width, out_off)) {
            if (out_idx) *out_idx = i;
            return true;
        }
    }
    if (range_contains(T8110_GENERIC_DART_EXTRA_BASE, 0x4000ULL, ipa, width, out_off)) {
        if (out_idx) *out_idx = T8110_GENERIC_DART_COUNT;
        return true;
    }
    return false;
}

/* ==================== D16AP Board Struct ==================== */

#define T8110_GPIO_BANK_COUNT 5U
#define T8110_GPIO_MAX_PINS   256U
#define T8110_GPIO_INT_GROUPS 7U
#define T8110_GPIO_INT_WORDS  8U /* ceil(256 / 32) */
#define T8110_WDT_REG_COUNT   24U /* 0x00 .. 0x5c */

typedef struct {
    uint64_t base;
    uint64_t size;
    uint32_t pin_count;
} gpio_bank_desc_t;

static const gpio_bank_desc_t k_d16ap_gpio_banks[T8110_GPIO_BANK_COUNT] = {
    { VPHONE_T8110_GPIO_AP_BASE,  VPHONE_T8110_GPIO_AP_SIZE,  212U }, /* /arm-io/gpio */
    { VPHONE_T8110_GPIO_NUB_BASE, VPHONE_T8110_GPIO_NUB_SIZE,  15U }, /* /arm-io/nub-gpio */
    { VPHONE_T8110_GPIO_AOP_BASE, VPHONE_T8110_GPIO_AOP_SIZE,  52U }, /* /arm-io/aop-gpio */
    { VPHONE_T8110_GPIO_SMC_BASE, VPHONE_T8110_GPIO_SMC_SIZE,   6U }, /* /arm-io/smc-gpio */
    { VPHONE_T8110_GPIO_MTP_BASE, VPHONE_T8110_GPIO_MTP_SIZE,  10U }, /* /arm-io/mtp-gpio */
};

/* Grounded D16AP /arm-io/pmgr ps-regs table (16 groups across PMGR win0 & win1). */
#define T8110_PMGR_PS_GROUPS 16U
#define T8110_PMGR_PS_SLOTS  32U
#define T8110_PMGR_AUX_SLOTS 2048U

typedef struct {
    uint64_t ipa;
    uint64_t val;
} pmgr_aux_slot_t;

typedef struct {
    uint64_t base;
    uint32_t valid_mask;
} pmgr_ps_group_t;

static const pmgr_ps_group_t k_d16ap_pmgr_ps_groups[T8110_PMGR_PS_GROUPS] = {
    { VPHONE_T8110_PMGR_NUB_BASE + 0x00058ULL, 0x000001ffU }, /* grp 0 */
    { VPHONE_T8110_PMGR_NUB_BASE + 0x04000ULL, 0x00000200U }, /* grp 1 */
    { VPHONE_T8110_PMGR_NUB_BASE + 0x04100ULL, 0x00000000U }, /* grp 2 */
    { VPHONE_T8110_PMGR_NUB_BASE + 0x08000ULL, 0x00000040U }, /* grp 3 */
    { VPHONE_T8110_PMGR_NUB_BASE + 0x0c000ULL, 0x00000000U }, /* grp 4 */
    { VPHONE_T8110_PMGR_NUB_BASE + 0x10000ULL, 0x00000000U }, /* grp 5 */
    { VPHONE_T8110_PMGR_NUB_BASE + 0x14000ULL, 0x00000000U }, /* grp 6 */
    { VPHONE_T8110_PMGR_BASE     + 0x00000ULL, 0x0000033fU }, /* grp 7 */
    { VPHONE_T8110_PMGR_BASE     + 0x00100ULL, 0xffffffffU }, /* grp 8 */
    { VPHONE_T8110_PMGR_BASE     + 0x00200ULL, 0xffffffffU }, /* grp 9 */
    { VPHONE_T8110_PMGR_BASE     + 0x00300ULL, 0xfffe0fffU }, /* grp 10 */
    { VPHONE_T8110_PMGR_BASE     + 0x00c00ULL, 0x00000001U }, /* grp 11 */
    { VPHONE_T8110_PMGR_BASE     + 0x04000ULL, 0x00000000U }, /* grp 12 */
    { VPHONE_T8110_PMGR_BASE     + 0x08000ULL, 0x0000001fU }, /* grp 13 */
    { VPHONE_T8110_PMGR_BASE     + 0x0c000ULL, 0x00000000U }, /* grp 14 */
    { VPHONE_T8110_PMGR_BASE     + 0x10000ULL, 0x00000001U }, /* grp 15 */
};

/* Grounded D16AP AppleSPMIController (gen=2) instances: nub-spmi0/1 & aop-spmi0/1. */
#define T8110_SPMI_COUNT            4U
#define T8110_SPMI_REG_WORDS        64U /* 0x00..0xfc */
#define T8110_SPMI_IRQ_WORDS        9U  /* 0x20..0x40 (EN), 0x60..0x80 (STAT); word 8 bit 0 = IRQ 0x100 */
#define T8110_SPMI_RSP_FIFO_CAP     512U
#define T8110_SPMI_SLAVE_REG_SLOTS  1024U
#define T8110_SPMI_STATUS_CMD_EMPTY (1U << 8)
#define T8110_SPMI_STATUS_RSP_EMPTY (1U << 24)

typedef struct {
    uint64_t win0_base;
    uint64_t win1_base;
    uint32_t irq;
} spmi_desc_t;

static const spmi_desc_t k_d16ap_spmi_descs[T8110_SPMI_COUNT] = {
    { VPHONE_T8110_NUB_SPMI0_WIN0_BASE, VPHONE_T8110_NUB_SPMI0_WIN1_BASE, VPHONE_T8110_IRQ_NUB_SPMI0 },
    { VPHONE_T8110_NUB_SPMI1_WIN0_BASE, VPHONE_T8110_NUB_SPMI1_WIN1_BASE, VPHONE_T8110_IRQ_NUB_SPMI1 },
    { VPHONE_T8110_AOP_SPMI0_WIN0_BASE, VPHONE_T8110_AOP_SPMI0_WIN1_BASE, VPHONE_T8110_IRQ_AOP_SPMI0 },
    { VPHONE_T8110_AOP_SPMI1_WIN0_BASE, VPHONE_T8110_AOP_SPMI1_WIN1_BASE, VPHONE_T8110_IRQ_AOP_SPMI1 },
};

typedef struct {
    uint32_t key; /* (sid << 16) | addr16 */
    uint8_t  val;
} spmi_slave_reg_t;

typedef struct {
    uint32_t         win0_regs[T8110_SPMI_REG_WORDS];
    uint32_t         win1_regs[16];
    uint32_t         rsp_fifo[T8110_SPMI_RSP_FIFO_CAP];
    uint32_t         rsp_head;
    uint32_t         rsp_tail;
    uint32_t         rsp_count;
    uint32_t         cmd_hdr;
    uint32_t         cmd_sid;
    uint32_t         cmd_addr;
    uint32_t         cmd_rem_bytes;
    uint32_t         cmd_rem_words;
    uint32_t         slave_reg_count;
    spmi_slave_reg_t slave_regs[T8110_SPMI_SLAVE_REG_SLOTS];
    bool             irq_level;
} spmi_state_t;

#define T8110_DOCK_MTP_WINS 6U

static const uint64_t k_d16ap_dock_mtp_bases[T8110_DOCK_MTP_WINS] = {
    VPHONE_T8110_DOCK_MTP_WIN0_BASE,
    VPHONE_T8110_DOCK_MTP_WIN1_BASE,
    VPHONE_T8110_DOCK_MTP_WIN2_BASE,
    VPHONE_T8110_DOCK_MTP_WIN3_BASE,
    VPHONE_T8110_DOCK_MTP_WIN4_BASE,
    VPHONE_T8110_DOCK_MTP_WIN5_BASE,
};

typedef struct {
    uint32_t regs[T8110_DOCK_MTP_WINS][32];
} dock_mtp_state_t;

typedef struct {
    uint32_t regs[64];
} dwi_state_t;

#define T8110_MCA_REG_SLOTS 512U

typedef struct {
    uint64_t ipa;
    uint32_t val;
} mca_reg_slot_t;

typedef struct {
    uint32_t       slot_count;
    mca_reg_slot_t slots[T8110_MCA_REG_SLOTS];
} mca_state_t;

typedef struct {
    uint32_t edlar[VPHONE_T8110_CPU_CORE_COUNT];
    uint32_t oslar[VPHONE_T8110_CPU_CORE_COUNT];
} cpu_dbg_state_t;

#define T8110_I2C_COUNT 4U

static const uint64_t k_d16ap_i2c_bases[T8110_I2C_COUNT] = {
    0x235018000ULL, /* i2c2 */
    0x23501c000ULL, /* i2c3 */
    0x235020000ULL, /* i2c4 */
    0x23ed08000ULL, /* smc-i2c1 */
};

static const uint32_t k_d16ap_i2c_irqs[T8110_I2C_COUNT] = {
    663U, /* /arm-io/i2c2 */
    664U, /* /arm-io/i2c3 */
    665U, /* /arm-io/i2c4 */
    407U, /* /arm-io/smc-i2c1 */
};

typedef struct {
    uint32_t regs[128];
} simple_mmio32_state_t;

typedef struct {
    uint32_t regs[128];
    uint32_t rx_count;
    uint32_t pending_smsta;
    bool     irq_level;
} i2c_state_t;

typedef struct {
    uint32_t cpu_ctrl;
    uint32_t mbox_regs[128]; /* 0x8000..0x81fc */
} sep_asc_state_t;

#define T8110_APCIE_SLOTS 256U

typedef struct {
    uint32_t       rc_regs[64]; /* window [1] 0x600000000..+0x100 (PHY_CTL/STAT +0x24/+0x28/+0x34/+0x50/+0x54/+0x58) */
    uint32_t       slot_count;
    uint64_t       slot_ipa[T8110_APCIE_SLOTS];
    uint32_t       slot_val[T8110_APCIE_SLOTS];
} apcie_state_t;

typedef struct {
    uint32_t pin_cfg[T8110_GPIO_MAX_PINS];
    uint32_t int_stat[T8110_GPIO_INT_GROUPS][T8110_GPIO_INT_WORDS];
} gpio_bank_state_t;

typedef struct {
    uint32_t regs[T8110_WDT_REG_COUNT];
    uint32_t aux[3]; /* 0x23d2b8008, 0x23d2b800c, 0x23d2bc210 */
} wdt_state_t;

#define T8110_MCC_REG_SLOTS 512U

typedef struct {
    uint64_t ipa;
    uint64_t val;
} mcc_reg_slot_t;

typedef struct {
    uint32_t       plane_way_target[4]; /* AMCC broadcast +0x1c00 -> plane 0..3 +0x1c04 status */
    uint32_t       slot_count;
    mcc_reg_slot_t slots[T8110_MCC_REG_SLOTS];
} mcc_state_t;

typedef struct {
    uint32_t disable_reg;
    uint32_t ctrl;
    bool     enabled;
    uint32_t irq_st;
    uint32_t irq_en;
    uint32_t water;
    uint32_t hw_flag;
    uint32_t key_cmd;
    uint8_t  iv[16];
    uint64_t flag_pa;
    uint32_t fval;
    uint32_t cmd_buf[8];
    uint32_t cmd_idx;
    uint32_t cmd_need;
    bool     irq_level;
    uint32_t ctrl_regs[256]; /* 0x000..0x3fc fallback */
} aes_state_t;

/* ==================== In-Board ASCv4 + RTKit v12, SARTv3 & Linear-SQ NVMe (ANS2/ANS3) ==================== */

#define T8110_ASC_FIFO_CAP      16U
#define T8110_SART3_SLOTS       16U
#define T8110_SART3_AUX_SLOTS   128U
#define T8110_NVME_MAX_TAGS     64U
#define T8110_NVME_AUX_SLOTS    256U
#define T8110_NVME_BLOCK_BYTES  4096U
#define T8110_NVME_BOOT_MAGIC   0xde71ce55U

typedef struct {
    uint64_t data;
    uint8_t  ep;
} asc_msg_t;

typedef struct {
    asc_msg_t entries[T8110_ASC_FIFO_CAP];
    uint32_t  head;
    uint32_t  tail;
    uint32_t  count;
    bool      enabled;
    bool      overflow;
    bool      reading;
    bool      has_payload;
    uint64_t  staged_payload;
} asc_fifo_t;

typedef struct {
    uint32_t   cpu_ctrl;      /* +0x44: bit 4 (0x10) = RUN */
    uint32_t   wrap_1004;     /* +0x1004 */
    uint32_t   wrap_1014;     /* +0x1014 */
    uint32_t   akf_8000;      /* +0x8000 */
    uint32_t   asc1_regs[64]; /* reg[1] 0x277050000 */
    uint32_t   aux_regs[128]; /* +0x8150..+0x834c */
    asc_fifo_t a2i;           /* AP -> IOP inbox */
    asc_fifo_t i2a;           /* IOP -> AP outbox */
    uint32_t   rtk_phase;     /* 0=HELLO, 1=EPMAP0, 2=EPMAP1, 3=ONLINE */
    bool       hello_sent;
    bool       iop_pwr_pending;
    uint16_t   rtk_version;
    uint16_t   iop_pwr;
    uint16_t   ap_pwr;
    uint32_t   app_ep_mask;   /* Page 1 application endpoint bitmap (bit 0 = ep 0x20 = ANS2Endpoint1) */
    uint64_t   started_eps;   /* Endpoints started via STARTEP */
    uint32_t   irq_levels;    /* Cached 4-bit AIC2 level mask */
    bool       trace;
} asc_rtkit_state_t;

typedef struct {
    uint32_t flags[T8110_SART3_SLOTS];
    uint32_t start[T8110_SART3_SLOTS];
    uint32_t count[T8110_SART3_SLOTS];
    uint32_t aux_count;
    uint64_t aux_off[T8110_SART3_AUX_SLOTS];
    uint32_t aux_val[T8110_SART3_AUX_SLOTS];
    bool     trace;
} sart3_state_t;

typedef struct {
    bool     active;
    bool     irq_en;
    uint64_t sq_base;
    uint64_t cq_base;
    uint64_t tcb_base;
    uint32_t sq_depth;
    uint32_t cq_depth;
    uint32_t sq_head;
    uint32_t sq_tail;
    uint32_t cq_head;
    uint32_t cq_tail;
    uint16_t cq_phase;
} nvme_queue_t;

typedef struct {
    uint32_t     cc;
    uint32_t     aqa;
    uint64_t     asq;
    uint64_t     acq;
    uint64_t     iosq_bar;       /* +0x1200/+0x1204 (SPTM sptm_nvme_bar_iosq_reg) */
    uint64_t     iocq_bar;       /* +0x1208/+0x120c (SPTM sptm_nvme_bar_iocq_reg) */
    uint32_t     max_pend_cmds;  /* +0x1210 (SPTM sptm_nvme_bar_ioqa_reg) */
    uint32_t     sart_pwr_ctrl;  /* +0x13e8 (sart-power-reg-offset) */
    uint32_t     linear_sq_en;   /* +0x24908 / +0x2813c */
    uint32_t     nvmmu_num;      /* +0x28100 */
    uint64_t     nvmmu_asq_tcb;  /* +0x28108 */
    uint64_t     nvmmu_iosq_tcb; /* +0x28110 */
    uint64_t     active_tags;    /* Bitmask of tags 0..63 awaiting TCB invalidation */
    bool         irq_masked;
    bool         irq_level;
    nvme_queue_t admin_q;
    nvme_queue_t io_q;
    uint32_t     features[32];
    uint32_t     aux_count;
    uint64_t     aux_ipa[T8110_NVME_AUX_SLOTS];
    uint32_t     aux_val[T8110_NVME_AUX_SLOTS];
    uint32_t     boot_left;
    uint32_t     enable_left;
    uint32_t     read_left;
    bool         read_pending;
    uint16_t     read_tag;
    uint8_t      read_sqe[64];
    /* Everything from nvram_ns onward survives a controller cold reset. */
    uint8_t      nvram_ns[8192]; /* NSID 255 (AppleEmbeddedNVMeNVRAM, 2 x 4 KiB blocks) */
    vphone_t8110_ans_timing_t timing;
    /* Backing storage: either host fd (>= 0) or heap buffer (disk_mem). */
    int          disk_fd;
    uint8_t     *disk_mem;
    uint64_t     disk_size;
    bool         disk_readonly;
    uint64_t     cmds_total;
    uint64_t     reads_total;
    uint64_t     writes_total;
    uint64_t     file_read_bytes;
    bool         trace;
} ans_nvme_state_t;

typedef struct {
    bool                       active;
    vphone_t8110_sysreg_hook_fn fn;
    void                      *ctx;
} sysreg_hook_slot_t;

struct vphone_t8110_board {
    pthread_mutex_t       lock;
    vphone_t8110_aic2_t   aic;
    vphone_t8110_uart_t   uart;
    vphone_t8110_ram_t   *ram;
    vphone_display_sink_t *display_sink;
    bool                  owns_display_sink;
    vphone_t8110_coproc_t *gfx_worker;
    vphone_t8110_coproc_t *dcp_worker;

    uint8_t               pmgr_modes[PMGR_GATE_COUNT];
    uint32_t              pmgr_flags[PMGR_GATE_COUNT];
    uint32_t              pmgr_ps_regs[T8110_PMGR_PS_GROUPS][T8110_PMGR_PS_SLOTS];
    uint32_t              pmgr_aux_count;
    pmgr_aux_slot_t       pmgr_aux_slots[T8110_PMGR_AUX_SLOTS];
    dart_bank_state_t     dart[VPHONE_T8110_DART_BANK_COUNT];
    dart_bank_state_t     generic_dart[T8110_GENERIC_DART_TOTAL];

    /* Grounded minimal register state for non-ASC sub-apertures. */
    uint64_t              sgx_mmu_flush_cmd;
    uint64_t              sgx_cre_reg1900;
    uint64_t              sgx_irq_enable;
    uint64_t              sgx_irq_status;
    uint32_t              fender_mgpu_power;
    uint32_t              fender_cfg_val;
    uint32_t              fender_gmgifaf_ctrl;
    uint64_t              gfx_cpad_reg;
    uint32_t              gfx_local_cpu_ctrl;
    uint32_t              dcp_local_cpu_ctrl;
    uint32_t              disp0_ctrl;
    uint32_t              smc_cpu_ctrl;

    /* Grounded D16AP /cpus/cpu0..5 cpu-impl-reg (+0x5000/+0x5008/+0x9000) & cpm-impl-reg. */
    uint64_t              cpu_impl_5000[VPHONE_T8110_CPU_CORE_COUNT];
    uint64_t              cpu_impl_5008[VPHONE_T8110_CPU_CORE_COUNT];
    uint64_t              cpu_impl_9000[VPHONE_T8110_CPU_CORE_COUNT];
    uint64_t              cpm_impl_9000[VPHONE_T8110_CPM_CLUSTER_COUNT];
    uint64_t              cpm_impl_9008[VPHONE_T8110_CPM_CLUSTER_COUNT];

    /* Grounded D16AP /arm-io/wdt (wdt,t8101) & GPIO controllers (gpio,t8101) state. */
    wdt_state_t           wdt;
    gpio_bank_state_t     gpio[T8110_GPIO_BANK_COUNT];
    mcc_state_t           mcc;
    aes_state_t           aes;
    spmi_state_t          spmi[T8110_SPMI_COUNT];
    dock_mtp_state_t      dock_mtp;
    dwi_state_t           dwi;
    mca_state_t           mca;
    cpu_dbg_state_t       cpu_dbg;
    simple_mmio32_state_t spi3;
    i2c_state_t           i2c[T8110_I2C_COUNT];
    sep_asc_state_t       sep;
    apcie_state_t         apcie;
    struct {
        uint64_t slot_ipa[128];
        uint32_t slot_val[128];
        uint32_t slot_count;
    }                     atc_phy;
    struct {
        uint64_t slot_ipa[128];
        uint32_t slot_val[128];
        uint32_t slot_count;
    }                     usb_drd;
    struct {
        uint64_t slot_ipa[256];
        uint32_t slot_val[256];
        uint32_t slot_count;
    }                     media;
    asc_rtkit_state_t     ans_asc;
    sart3_state_t         sart_ans;
    ans_nvme_state_t      ans_nvme;
    vphone_t8110_cpu_start_fn cpu_start_cb;
    void                 *cpu_start_ctx;
    uint32_t              pmgr_cores_released_mask;

    /* Synchronized 3-domain power & reset epochs. */
    uint64_t              gfx_epoch;
    uint64_t              dcp_epoch;
    uint64_t              display_epoch;
    bool                  paused;

    /* Pluggable AP sysreg trap hook table (Track A seam) & optional built-in D16AP AP bank. */
    pthread_mutex_t       sysreg_lock;
    sysreg_hook_slot_t    sysreg_hooks[VPHONE_T8110_MAX_SYSREG_HOOKS];
    vphone_t8110_ap_sysregs_t ap_sysregs;
    int                   ap_sysregs_hook_handle;

    /* Telemetry counters */
    _Atomic uint64_t      mmio_reads;
    _Atomic uint64_t      mmio_writes;
    _Atomic uint64_t      unhandled_mmio;
    _Atomic uint64_t      last_unhandled_ipa;
    uint64_t              cold_resets;
    uint64_t              scanouts_presented;
    uint64_t              scanouts_rejected;
    _Atomic uint64_t      sysreg_traps_total;
    _Atomic uint64_t      sysreg_traps_handled;
    _Atomic uint64_t      sysreg_traps_unhandled;
};

static void board_uart_irq_cb(bool level, void *ctx) {
    vphone_t8110_board_t *b = (vphone_t8110_board_t *)ctx;
    if (b) {
        (void)vphone_t8110_aic2_set_line(&b->aic, VPHONE_T8110_IRQ_UART0, level);
    }
}

static void board_apply_asc_irqs(vphone_t8110_board_t *b, const uint32_t lines[4], uint32_t irq_mask) {
    for (uint32_t i = 0U; i < 4U; i++) {
        (void)vphone_t8110_aic2_set_line(&b->aic, lines[i], ((irq_mask >> i) & 1U) != 0U);
    }
}

static bool pmgr_find_addr(uint64_t ipa, int *out_idx) {
    for (int i = 0; i < PMGR_GATE_COUNT; i++) {
        if (k_d16ap_pmgr_gates[i].addr == ipa) {
            *out_idx = i;
            return true;
        }
    }
    return false;
}

static bool pmgr_path_active_locked(const vphone_t8110_board_t *b, int idx) {
    while (idx >= 0) {
        if (b->pmgr_modes[idx] != 15U) return false;
        idx = k_d16ap_pmgr_gates[idx].parent_idx;
    }
    return true;
}

static bool pmgr_has_powered_child_locked(const vphone_t8110_board_t *b, int parent_idx) {
    for (int i = 0; i < PMGR_GATE_COUNT; i++) {
        if (k_d16ap_pmgr_gates[i].parent_idx == parent_idx && b->pmgr_modes[i] != 0U) {
            return true;
        }
    }
    return false;
}

static const uint64_t k_d16ap_cpu_impl_bases[VPHONE_T8110_CPU_CORE_COUNT] = {
    VPHONE_T8110_CPU0_IMPL_BASE,
    VPHONE_T8110_CPU1_IMPL_BASE,
    VPHONE_T8110_CPU2_IMPL_BASE,
    VPHONE_T8110_CPU3_IMPL_BASE,
    VPHONE_T8110_CPU4_IMPL_BASE,
    VPHONE_T8110_CPU5_IMPL_BASE,
};

static const uint64_t k_d16ap_cpm_impl_bases[VPHONE_T8110_CPM_CLUSTER_COUNT] = {
    VPHONE_T8110_CPM0_IMPL_BASE,
    VPHONE_T8110_CPM1_IMPL_BASE,
};

static bool find_cpu_impl_window(uint64_t ipa, uint32_t width, uint32_t *out_core, uint64_t *out_offset) {
    for (uint32_t i = 0U; i < VPHONE_T8110_CPU_CORE_COUNT; i++) {
        if (range_contains(k_d16ap_cpu_impl_bases[i], VPHONE_T8110_CPU_IMPL_SIZE, ipa, width, out_offset)) {
            if (out_core) *out_core = i;
            return true;
        }
    }
    return false;
}

static bool find_cpm_impl_window(uint64_t ipa, uint32_t width, uint32_t *out_cluster, uint64_t *out_offset) {
    for (uint32_t i = 0U; i < VPHONE_T8110_CPM_CLUSTER_COUNT; i++) {
        if (range_contains(k_d16ap_cpm_impl_bases[i], VPHONE_T8110_CPM_IMPL_SIZE, ipa, width, out_offset)) {
            if (out_cluster) *out_cluster = i;
            return true;
        }
    }
    return false;
}

static bool find_gpio_bank(uint64_t ipa, uint32_t width, uint32_t *out_bank, uint64_t *out_offset) {
    for (uint32_t i = 0U; i < T8110_GPIO_BANK_COUNT; i++) {
        if (range_contains(k_d16ap_gpio_banks[i].base, k_d16ap_gpio_banks[i].size, ipa, width, out_offset)) {
            if (out_bank) *out_bank = i;
            return true;
        }
    }
    return false;
}

static bool is_wdt_window(uint64_t ipa, uint32_t width, uint64_t *out_offset) {
    if (range_contains(VPHONE_T8110_WDT_BASE, VPHONE_T8110_WDT_SIZE, ipa, width, out_offset)) {
        return true;
    }
    if (width == 4U && (ipa == VPHONE_T8110_WDT_AUX0_ADDR ||
                        ipa == VPHONE_T8110_WDT_AUX1_ADDR ||
                        ipa == VPHONE_T8110_WDT_AUX2_ADDR)) {
        if (out_offset) *out_offset = ipa - VPHONE_T8110_WDT_BASE;
        return true;
    }
    return false;
}

static bool gpio_pin_has_i2c_pullup(uint32_t bank, uint32_t pin) {
    /* Grounded D16AP open-drain I2C SCL/SDA pull-up lines from DeviceTree.d16ap:
     * /arm-io/gpio (bank 0): i2c2 (42, 43), i2c4 (196, 197), i2c3 (198, 199).
     * /arm-io/smc-gpio (bank 3): smc-i2c1 (4, 5). */
    if (bank == 0U) {
        return pin == 42U || pin == 43U || pin == 196U || pin == 197U || pin == 198U || pin == 199U;
    }
    if (bank == 3U) {
        return pin == 4U || pin == 5U;
    }
    return false;
}

static bool gpio_bank_access_locked(gpio_bank_state_t *g, uint32_t bank, uint32_t pin_count,
                                    uint64_t off, uint32_t width, bool is_write, uint64_t *inout_val) {
    if (width != 4U || (off & 3ULL) != 0ULL) return false;
    if (off < (uint64_t)pin_count * 4ULL) {
        uint32_t pin = (uint32_t)(off / 4ULL);
        if (is_write) {
            g->pin_cfg[pin] = (uint32_t)(*inout_val);
        } else {
            uint32_t v = g->pin_cfg[pin];
            if (gpio_pin_has_i2c_pullup(bank, pin)) {
                bool driving_gpio_out = ((v & 0x60U) == 0U) && ((v & 0x0eU) == 0x02U);
                if (!driving_gpio_out) v |= 1U;
            }
            *inout_val = (uint64_t)v;
        }
        return true;
    }
    if (off >= 0x800ULL && off < 0x800ULL + (uint64_t)T8110_GPIO_INT_GROUPS * 0x40ULL) {
        uint32_t rel = (uint32_t)(off - 0x800ULL);
        uint32_t grp = rel / 0x40U;
        uint32_t word = (rel % 0x40U) / 4U;
        uint32_t words = (pin_count + 31U) / 32U;
        if (grp >= T8110_GPIO_INT_GROUPS || word >= words) return false;
        if (is_write) g->int_stat[grp][word] &= ~(uint32_t)(*inout_val); /* W1C */
        else *inout_val = (uint64_t)g->int_stat[grp][word];
        return true;
    }
    return false;
}

static bool wdt_access_locked(wdt_state_t *w, uint64_t ipa, uint64_t off,
                              uint32_t width, bool is_write, uint64_t *inout_val) {
    if (width != 4U || (ipa & 3ULL) != 0ULL) return false;
    if (ipa == VPHONE_T8110_WDT_AUX0_ADDR) {
        if (is_write) w->aux[0] = (uint32_t)(*inout_val); else *inout_val = (uint64_t)w->aux[0];
        return true;
    }
    if (ipa == VPHONE_T8110_WDT_AUX1_ADDR) {
        if (is_write) w->aux[1] = (uint32_t)(*inout_val); else *inout_val = (uint64_t)w->aux[1];
        return true;
    }
    if (ipa == VPHONE_T8110_WDT_AUX2_ADDR) {
        if (is_write) w->aux[2] = (uint32_t)(*inout_val); else *inout_val = (uint64_t)w->aux[2];
        return true;
    }
    if (off < (uint64_t)T8110_WDT_REG_COUNT * 4ULL) {
        uint32_t idx = (uint32_t)(off / 4ULL);
        if (is_write) w->regs[idx] = (uint32_t)(*inout_val);
        else *inout_val = (uint64_t)w->regs[idx];
        return true;
    }
    return false;
}

static bool mcc_access_locked(mcc_state_t *m, uint64_t ipa, uint32_t width, bool is_write, uint64_t *inout_val) {
    if ((width != 4U && width != 8U) || (ipa & ((uint64_t)width - 1ULL)) != 0ULL) return false;
    /* AMCC broadcast plane +0x1c00 sets target active ways across all 4 planes;
     * per-plane +0x1c04 reports cur_data_way_count[14:10] and cur_tag_way_count[9:5]
     * (AppleT8110MemCacheController::_mccWaitForWaysPwrOn @ 0xfffffff0092e3cf0..0x3dc8). */
    if (width == 4U && ipa == VPHONE_T8110_MCC_BCAST_BASE + 0x1c00ULL) {
        if (is_write) {
            uint32_t ways = (uint32_t)(*inout_val) & 0x1fU;
            for (uint32_t p = 0U; p < 4U; p++) m->plane_way_target[p] = ways;
        } else {
            *inout_val = (uint64_t)m->plane_way_target[0];
        }
        return true;
    }
    if (width == 4U && ipa >= VPHONE_T8110_MCC_LOW_BASE && ipa < VPHONE_T8110_MCC_LOW_BASE + 0x100000ULL) {
        uint64_t rel = ipa - VPHONE_T8110_MCC_LOW_BASE;
        uint32_t plane = (uint32_t)(rel >> 18);
        uint64_t poff = rel & 0x3ffffULL;
        if (plane < 4U && poff == 0x1c00ULL) {
            if (is_write) m->plane_way_target[plane] = (uint32_t)(*inout_val) & 0x1fU;
            else *inout_val = (uint64_t)m->plane_way_target[plane];
            return true;
        }
        if (plane < 4U && poff == 0x1c04ULL) {
            uint32_t w = m->plane_way_target[plane] & 0x1fU;
            if (!is_write) *inout_val = (uint64_t)((w << 10) | (w << 5) | w);
            return true;
        }
    }
    for (uint32_t i = 0U; i < m->slot_count; i++) {
        if (m->slots[i].ipa == ipa) {
            if (is_write) m->slots[i].val = *inout_val;
            else *inout_val = m->slots[i].val;
            return true;
        }
    }
    if (is_write) {
        if (m->slot_count < T8110_MCC_REG_SLOTS) {
            m->slots[m->slot_count].ipa = ipa;
            m->slots[m->slot_count].val = *inout_val;
            m->slot_count++;
        }
    } else {
        *inout_val = 0ULL;
    }
    return true;
}

static bool pmgr_find_ps_slot(uint64_t ipa, uint32_t *out_grp, uint32_t *out_slot) {
    for (uint32_t g = 0U; g < T8110_PMGR_PS_GROUPS; g++) {
        uint64_t base = k_d16ap_pmgr_ps_groups[g].base;
        if (ipa >= base && ipa < base + (uint64_t)T8110_PMGR_PS_SLOTS * 8ULL) {
            uint64_t rel = ipa - base;
            if ((rel & 7ULL) == 0ULL) {
                uint32_t slot = (uint32_t)(rel / 8ULL);
                if (slot < T8110_PMGR_PS_SLOTS) {
                    if (out_grp) *out_grp = g;
                    if (out_slot) *out_slot = slot;
                    return true;
                }
            }
        }
    }
    return false;
}

static bool pmgr_aux_access_locked(vphone_t8110_board_t *b, uint64_t ipa, uint32_t width,
                                   bool is_write, uint64_t *inout_val) {
    if ((width != 4U && width != 8U) || (ipa & ((uint64_t)width - 1ULL)) != 0ULL) return false;
    for (uint32_t i = 0U; i < b->pmgr_aux_count; i++) {
        if (b->pmgr_aux_slots[i].ipa == ipa) {
            if (is_write) b->pmgr_aux_slots[i].val = *inout_val;
            else *inout_val = b->pmgr_aux_slots[i].val;
            return true;
        }
    }
    if (is_write) {
        if (b->pmgr_aux_count < T8110_PMGR_AUX_SLOTS) {
            b->pmgr_aux_slots[b->pmgr_aux_count].ipa = ipa;
            b->pmgr_aux_slots[b->pmgr_aux_count].val = *inout_val;
            b->pmgr_aux_count++;
        }
    } else {
        /* Grounded T8110 ECPM/PCPM DVFS P-state table (0x210e78000 / 0x211e78000, stride 0x40):
         * AppleT8110PMGR vtable +0xc60 (0xfffffff00937003c) reads +0x8010 + state*0x40 for
         * fANE0 [33:29], fANE1 [38:34], fANE2 [43:39]. Provide ascending non-zero iBoot
         * P-state values (1..31) when unwritten so ApplePPMCPMS has a valid ANE curve. */
        uint64_t dvfs_base = 0ULL;
        if (ipa >= VPHONE_T8110_PMGR_ECPM_DVFS_BASE + 0x8000ULL &&
            ipa < VPHONE_T8110_PMGR_ECPM_DVFS_BASE + 0x8800ULL) {
            dvfs_base = VPHONE_T8110_PMGR_ECPM_DVFS_BASE + 0x8000ULL;
        } else if (ipa >= VPHONE_T8110_PMGR_PCPM_DVFS_BASE + 0x8000ULL &&
                   ipa < VPHONE_T8110_PMGR_PCPM_DVFS_BASE + 0x8800ULL) {
            dvfs_base = VPHONE_T8110_PMGR_PCPM_DVFS_BASE + 0x8000ULL;
        }
        if (dvfs_base != 0ULL) {
            uint64_t rel = ipa - dvfs_base;
            uint32_t state_idx = (uint32_t)(rel >> 6);
            uint64_t sub = rel & 0x3fULL;
            if (state_idx < 31U && (sub == 0x10ULL || (width == 4U && sub == 0x14ULL))) {
                uint64_t f = (uint64_t)(state_idx + 1U);
                uint64_t full = (f << 29) | (f << 34) | (f << 39);
                *inout_val = (width == 8U) ? full
                    : ((sub == 0x14ULL) ? (full >> 32) : (full & 0xffffffffULL));
                return true;
            }
        }
        *inout_val = 0ULL;
    }
    return true;
}

static bool find_spmi_window(uint64_t ipa, uint32_t width, uint32_t *out_idx, uint32_t *out_win, uint64_t *out_off) {
    for (uint32_t i = 0U; i < T8110_SPMI_COUNT; i++) {
        if (range_contains(k_d16ap_spmi_descs[i].win0_base, VPHONE_T8110_SPMI_WIN_SIZE, ipa, width, out_off)) {
            if (out_idx) *out_idx = i;
            if (out_win) *out_win = 0U;
            return true;
        }
        if (range_contains(k_d16ap_spmi_descs[i].win1_base, VPHONE_T8110_SPMI_WIN_SIZE, ipa, width, out_off)) {
            if (out_idx) *out_idx = i;
            if (out_win) *out_win = 1U;
            return true;
        }
    }
    return false;
}

static void spmi_rsp_push(spmi_state_t *s, uint32_t word) {
    if (s->rsp_count >= T8110_SPMI_RSP_FIFO_CAP) return;
    s->rsp_fifo[s->rsp_tail] = word;
    s->rsp_tail = (s->rsp_tail + 1U) % T8110_SPMI_RSP_FIFO_CAP;
    s->rsp_count++;
}

static uint32_t spmi_rsp_pop(spmi_state_t *s) {
    if (s->rsp_count == 0U) return 0U;
    uint32_t w = s->rsp_fifo[s->rsp_head];
    s->rsp_head = (s->rsp_head + 1U) % T8110_SPMI_RSP_FIFO_CAP;
    s->rsp_count--;
    return w;
}

static uint8_t spmi_slave_read_byte(const spmi_state_t *s, uint32_t sid, uint32_t addr16) {
    const uint32_t key = ((sid & 0xfU) << 16) | (addr16 & 0xffffU);
    for (uint32_t i = 0U; i < s->slave_reg_count; i++) {
        if (s->slave_regs[i].key == key) return s->slave_regs[i].val;
    }
    return 0U;
}

static void spmi_slave_write_byte(spmi_state_t *s, uint32_t sid, uint32_t addr16, uint8_t val) {
    const uint32_t key = ((sid & 0xfU) << 16) | (addr16 & 0xffffU);
    for (uint32_t i = 0U; i < s->slave_reg_count; i++) {
        if (s->slave_regs[i].key == key) {
            s->slave_regs[i].val = val;
            return;
        }
    }
    if (s->slave_reg_count < T8110_SPMI_SLAVE_REG_SLOTS) {
        s->slave_regs[s->slave_reg_count].key = key;
        s->slave_regs[s->slave_reg_count].val = val;
        s->slave_reg_count++;
    }
}

static bool spmi_compute_irq_locked(const spmi_state_t *s) {
    for (uint32_t i = 0U; i < T8110_SPMI_IRQ_WORDS; i++) {
        uint32_t en = s->win0_regs[0x20U / 4U + i];
        uint32_t st = s->win0_regs[0x60U / 4U + i];
        if ((en & st) != 0U) return true;
    }
    return false;
}

static void spmi_cmd_push_locked(spmi_state_t *s, uint32_t w) {
    if (s->cmd_rem_words > 0U) {
        uint32_t n = (s->cmd_rem_bytes < 4U) ? s->cmd_rem_bytes : 4U;
        for (uint32_t i = 0U; i < n; i++) {
            uint8_t byte = (uint8_t)((w >> (i * 8U)) & 0xffU);
            spmi_slave_write_byte(s, s->cmd_sid, (s->cmd_addr + i) & 0xffffU, byte);
        }
        s->cmd_addr = (s->cmd_addr + n) & 0xffffU;
        s->cmd_rem_bytes -= n;
        s->cmd_rem_words--;
        if (s->cmd_rem_words == 0U) {
            /* Echo command low 12 bits + bit 15 ACK (AppleSPMIController 0x91e8390/0x91e84ec). */
            spmi_rsp_push(s, (s->cmd_hdr & 0x0fffU) | 0x8000U);
            if ((s->cmd_hdr & 0x8000U) != 0U) {
                s->win0_regs[0x80U / 4U] |= 1U; /* IRQ 0x100 = response complete */
            }
        }
        return;
    }

    const uint32_t op = w & 0xffU;
    const uint32_t sid = (w >> 8) & 0xfU;
    const uint32_t addr16 = (w >> 16) & 0xffffU;
    const bool is_final = (w & 0x8000U) != 0U;
    const uint32_t rsp_hdr = (w & 0x0fffU) | 0x8000U;

    if ((op & 0xf0U) == 0x00U) {
        /* Extended Register Write (1..16 bytes) */
        uint32_t len = (op & 0xfU) + 1U;
        s->cmd_hdr = w;
        s->cmd_sid = sid;
        s->cmd_addr = addr16;
        s->cmd_rem_bytes = len;
        s->cmd_rem_words = (len + 3U) / 4U;
        return;
    }
    if ((op & 0xf0U) == 0x20U) {
        /* Extended Register Read (1..16 bytes): bits [31:16] = per-byte parity-OK mask. */
        uint32_t len = (op & 0xfU) + 1U;
        uint32_t words = (len + 3U) / 4U;
        uint32_t parity_ok = ((1U << len) - 1U) << 16;
        spmi_rsp_push(s, rsp_hdr | parity_ok);
        for (uint32_t wi = 0U; wi < words; wi++) {
            uint32_t dw = 0U;
            for (uint32_t bi = 0U; bi < 4U && (wi * 4U + bi) < len; bi++) {
                uint8_t b = spmi_slave_read_byte(s, sid, (addr16 + wi * 4U + bi) & 0xffffU);
                dw |= ((uint32_t)b) << (bi * 8U);
            }
            spmi_rsp_push(s, dw);
        }
        if (is_final) s->win0_regs[0x80U / 4U] |= 1U;
        return;
    }
    if ((op & 0xf8U) == 0x30U) {
        /* Extended Register Write Long (1..8 bytes, 16-bit address) */
        uint32_t len = (op & 0x7U) + 1U;
        s->cmd_hdr = w;
        s->cmd_sid = sid;
        s->cmd_addr = addr16;
        s->cmd_rem_bytes = len;
        s->cmd_rem_words = (len + 3U) / 4U;
        return;
    }
    if ((op & 0xf8U) == 0x38U) {
        /* Extended Register Read Long (1..8 bytes, 16-bit address): bits [31:16] = per-byte parity-OK mask. */
        uint32_t len = (op & 0x7U) + 1U;
        uint32_t words = (len + 3U) / 4U;
        uint32_t parity_ok = ((1U << len) - 1U) << 16;
        spmi_rsp_push(s, rsp_hdr | parity_ok);
        for (uint32_t wi = 0U; wi < words; wi++) {
            uint32_t dw = 0U;
            for (uint32_t bi = 0U; bi < 4U && (wi * 4U + bi) < len; bi++) {
                uint8_t b = spmi_slave_read_byte(s, sid, (addr16 + wi * 4U + bi) & 0xffffU);
                dw |= ((uint32_t)b) << (bi * 8U);
            }
            spmi_rsp_push(s, dw);
        }
        if (is_final) s->win0_regs[0x80U / 4U] |= 1U;
        return;
    }
    if ((op & 0xe0U) == 0x40U) {
        /* Register Write (5-bit address, 1 byte in next CMD word) */
        s->cmd_hdr = w;
        s->cmd_sid = sid;
        s->cmd_addr = op & 0x1fU;
        s->cmd_rem_bytes = 1U;
        s->cmd_rem_words = 1U;
        return;
    }
    if ((op & 0xe0U) == 0x60U) {
        /* Register Read (5-bit address, 1 byte): bit 16 = byte-0 parity-OK. */
        spmi_rsp_push(s, rsp_hdr | (1U << 16));
        spmi_rsp_push(s, (uint32_t)spmi_slave_read_byte(s, sid, op & 0x1fU));
        if (is_final) s->win0_regs[0x80U / 4U] |= 1U;
        return;
    }
    if ((op & 0x80U) == 0x80U) {
        /* Register 0 Write (7-bit data in [31:24]) */
        spmi_slave_write_byte(s, sid, 0U, (uint8_t)((w >> 24) & 0x7fU));
        spmi_rsp_push(s, rsp_hdr);
        if (is_final) s->win0_regs[0x80U / 4U] |= 1U;
        return;
    }
    /* Zero-payload control commands (0x10..0x1c): ACK immediately. */
    spmi_rsp_push(s, rsp_hdr);
    if (is_final) s->win0_regs[0x80U / 4U] |= 1U;
}

static bool spmi_access_locked(spmi_state_t *s, uint32_t win, uint64_t off,
                               uint32_t width, bool is_write, uint64_t *inout_val,
                               bool *out_irq_changed, bool *out_next_irq) {
    if (out_irq_changed) *out_irq_changed = false;
    if (width != 4U || (off & 3ULL) != 0ULL) return false;
    if (win == 0U) {
        if (off == 0x00ULL) {
            /* AppleSPMIController gen=2 status register: bit 8=CMD empty, bit 24=RSP empty. */
            if (!is_write) {
                uint32_t st = T8110_SPMI_STATUS_CMD_EMPTY;
                if (s->rsp_count == 0U) st |= T8110_SPMI_STATUS_RSP_EMPTY;
                *inout_val = (uint64_t)st;
            }
            return true;
        }
        if (off == 0x04ULL) {
            if (is_write) {
                spmi_cmd_push_locked(s, (uint32_t)(*inout_val));
                bool next_irq = spmi_compute_irq_locked(s);
                if (next_irq != s->irq_level) {
                    s->irq_level = next_irq;
                    if (out_irq_changed) *out_irq_changed = true;
                    if (out_next_irq) *out_next_irq = next_irq;
                }
            } else {
                *inout_val = 0ULL;
            }
            return true;
        }
        if (off == 0x08ULL) {
            if (!is_write) *inout_val = (uint64_t)spmi_rsp_pop(s);
            return true;
        }
        if (off >= 0x60ULL && off < 0x60ULL + (uint64_t)T8110_SPMI_IRQ_WORDS * 4ULL) {
            /* IRQ_STAT[0..8] (+0x60..+0x80): W1C. */
            uint32_t idx = (uint32_t)(off / 4ULL);
            if (is_write) {
                s->win0_regs[idx] &= ~(uint32_t)(*inout_val);
                bool next_irq = spmi_compute_irq_locked(s);
                if (next_irq != s->irq_level) {
                    s->irq_level = next_irq;
                    if (out_irq_changed) *out_irq_changed = true;
                    if (out_next_irq) *out_next_irq = next_irq;
                }
            } else {
                *inout_val = (uint64_t)s->win0_regs[idx];
            }
            return true;
        }
        if (off < (uint64_t)T8110_SPMI_REG_WORDS * 4ULL) {
            uint32_t idx = (uint32_t)(off / 4ULL);
            if (is_write) {
                s->win0_regs[idx] = (uint32_t)(*inout_val);
                if (off >= 0x20ULL && off < 0x20ULL + (uint64_t)T8110_SPMI_IRQ_WORDS * 4ULL) {
                    bool next_irq = spmi_compute_irq_locked(s);
                    if (next_irq != s->irq_level) {
                        s->irq_level = next_irq;
                        if (out_irq_changed) *out_irq_changed = true;
                        if (out_next_irq) *out_next_irq = next_irq;
                    }
                }
            } else {
                *inout_val = (uint64_t)s->win0_regs[idx];
            }
            return true;
        }
        return false;
    }
    if (win == 1U && off < 16ULL * 4ULL) {
        uint32_t idx = (uint32_t)(off / 4ULL);
        if (is_write) {
            s->win1_regs[idx] = (uint32_t)(*inout_val);
        } else if (off == 0x00ULL) {
            *inout_val = (uint64_t)T8110_SPMI_STATUS_RSP_EMPTY;
        } else {
            *inout_val = (uint64_t)s->win1_regs[idx];
        }
        return true;
    }
    return false;
}

static bool find_dock_mtp_window(uint64_t ipa, uint32_t width, uint32_t *out_win, uint64_t *out_off) {
    for (uint32_t i = 0U; i < T8110_DOCK_MTP_WINS; i++) {
        if (range_contains(k_d16ap_dock_mtp_bases[i], VPHONE_T8110_DOCK_MTP_WIN_SIZE, ipa, width, out_off)) {
            if (out_win) *out_win = i;
            return true;
        }
    }
    return false;
}

static bool dock_mtp_access_locked(dock_mtp_state_t *d, uint32_t win, uint64_t off,
                                   uint32_t width, bool is_write, uint64_t *inout_val) {
    if (width != 4U || (off & 3ULL) != 0ULL || win >= T8110_DOCK_MTP_WINS) return false;
    if (win == 0U && off == 0x04ULL && !is_write) {
        /* DockChannel capabilities @ +0x04: bits [7:4] advertise max channel count (>= channel-number). */
        *inout_val = (uint64_t)(d->regs[0][1] | (4U << 4));
        return true;
    }
    if (off < 32ULL * 4ULL) {
        uint32_t idx = (uint32_t)(off / 4ULL);
        if (is_write) d->regs[win][idx] = (uint32_t)(*inout_val);
        else *inout_val = (uint64_t)d->regs[win][idx];
        return true;
    }
    return false;
}

static const uint64_t k_d16ap_cpu_dbg_bases[VPHONE_T8110_CPU_CORE_COUNT] = {
    VPHONE_T8110_CPU0_DBG_BASE,
    VPHONE_T8110_CPU1_DBG_BASE,
    VPHONE_T8110_CPU2_DBG_BASE,
    VPHONE_T8110_CPU3_DBG_BASE,
    VPHONE_T8110_CPU4_DBG_BASE,
    VPHONE_T8110_CPU5_DBG_BASE,
};

static bool find_cpu_dbg_window(uint64_t ipa, uint32_t width, uint32_t *out_core, uint64_t *out_off) {
    for (uint32_t i = 0U; i < VPHONE_T8110_CPU_CORE_COUNT; i++) {
        if (range_contains(k_d16ap_cpu_dbg_bases[i], VPHONE_T8110_CPU_DBG_SIZE, ipa, width, out_off)) {
            if (out_core) *out_core = i;
            return true;
        }
    }
    return false;
}

static bool mca_access_locked(mca_state_t *m, uint64_t ipa, uint32_t width, bool is_write, uint64_t *inout_val) {
    if (width != 4U || (ipa & 3ULL) != 0ULL) return false;
    /* In each 0x4000 MCA cluster (0x238400000..0x238418000), sub-block STATUS/RESET registers
     * live at offset 0x000, 0x100, 0x200, 0x300, 0x400, 0x500; reset bits self-clear immediately. */
    if (ipa >= VPHONE_T8110_MCA_BASE && ipa < VPHONE_T8110_MCA_BASE + VPHONE_T8110_MCA_SIZE) {
        uint64_t coff = (ipa - VPHONE_T8110_MCA_BASE) & 0x3fffULL;
        if (coff <= 0x500ULL && (coff & 0xffULL) == 0ULL) {
            if (!is_write) *inout_val = 0ULL;
            return true;
        }
    }
    for (uint32_t i = 0U; i < m->slot_count; i++) {
        if (m->slots[i].ipa == ipa) {
            if (is_write) m->slots[i].val = (uint32_t)(*inout_val);
            else *inout_val = (uint64_t)m->slots[i].val;
            return true;
        }
    }
    if (is_write) {
        if (m->slot_count < T8110_MCA_REG_SLOTS) {
            m->slots[m->slot_count].ipa = ipa;
            m->slots[m->slot_count].val = (uint32_t)(*inout_val);
            m->slot_count++;
        }
    } else {
        *inout_val = 0ULL;
    }
    return true;
}

static bool find_i2c_window(uint64_t ipa, uint32_t width, uint32_t *out_idx, uint64_t *out_off) {
    for (uint32_t i = 0U; i < T8110_I2C_COUNT; i++) {
        if (range_contains(k_d16ap_i2c_bases[i], 0x4000ULL, ipa, width, out_off)) {
            if (out_idx) *out_idx = i;
            return true;
        }
    }
    return false;
}

static bool find_apcie_window(uint64_t ipa, uint32_t width, bool *out_is_ecam, uint64_t *out_off) {
    /* Grounded /arm-io/apcie reg windows from DeviceTree.d16ap (excluding win[5] inside NUB PMGR;
     * dart-apcie1/2 at 0x602008000 / 0x603008000 are classified earlier as DART_GENERIC). */
    static const struct { uint64_t base; uint64_t size; bool is_ecam; } k_apcie_wins[] = {
        { 0x610000000ULL, 0x10000000ULL, true  }, /* win[0]  PCIe ECAM */
        { 0x600000000ULL, 0x00004000ULL, false }, /* win[1]  PHY common/RC */
        { 0x600080000ULL, 0x00090000ULL, false }, /* win[2]  PHY glue/lanes */
        { 0x6000c0000ULL, 0x00028000ULL, false }, /* win[3]  PHY IP */
        { 0x60c000000ULL, 0x00004000ULL, false }, /* win[4]  AXI/RC */
        { 0x601000000ULL, 0x00008000ULL, false }, /* win[6]  port0 */
        { 0x601010000ULL, 0x00001000ULL, false }, /* win[7]  port0 cfg */
        { 0x60100c000ULL, 0x00004000ULL, false }, /* win[10] port0 msi */
        { 0x602000000ULL, 0x00008000ULL, false }, /* win[11] port1 */
        { 0x602010000ULL, 0x00001000ULL, false }, /* win[12] port1 cfg */
        { 0x60200c000ULL, 0x00004000ULL, false }, /* win[15] port1 msi */
        { 0x603000000ULL, 0x00008000ULL, false }, /* win[16] port2 */
        { 0x603010000ULL, 0x00001000ULL, false }, /* win[17] port2 cfg */
        { 0x60300c000ULL, 0x00004000ULL, false }, /* win[20] port2 msi */
    };
    for (size_t i = 0U; i < sizeof(k_apcie_wins) / sizeof(k_apcie_wins[0]); i++) {
        if (range_contains(k_apcie_wins[i].base, k_apcie_wins[i].size, ipa, width, out_off)) {
            if (out_is_ecam) *out_is_ecam = k_apcie_wins[i].is_ecam;
            return true;
        }
    }
    return false;
}

static bool is_pmgr_extra_bridge(uint64_t ipa, uint32_t width, uint64_t *out_off) {
    /* Grounded D16AP /arm-io/pmgr fabric bridge windows (excluding win 50 @ 0x205000000 inside sgx[0]). */
    static const struct { uint64_t base; uint64_t size; } k_bridges[] = {
        { 0x226000000ULL, 0x0000c000ULL }, /* wins 53..55 */
        { 0x234000000ULL, 0x01000000ULL }, /* win 62 */
        { 0x25f000000ULL, 0x00004000ULL }, /* win 64 */
        { 0x260000000ULL, 0x01000000ULL }, /* win 63 */
        { 0x262000000ULL, 0x01000000ULL }, /* win 56 */
        { 0x264000000ULL, 0x01000000ULL }, /* win 52 */
        { 0x266000000ULL, 0x01000000ULL }, /* win 47 */
        { 0x268000000ULL, 0x01000000ULL }, /* win 46 */
        { 0x26a000000ULL, 0x01000000ULL }, /* win 44 */
        { 0x26c000000ULL, 0x00004000ULL }, /* win 58 */
        { 0x272000000ULL, 0x01000000ULL }, /* win 49 */
        { 0x279000000ULL, 0x01000000ULL }, /* win 45 */
        { 0x60c000000ULL, 0x01000000ULL }, /* win 57 */
    };
    for (size_t i = 0U; i < sizeof(k_bridges) / sizeof(k_bridges[0]); i++) {
        if (range_contains(k_bridges[i].base, k_bridges[i].size, ipa, width, out_off)) return true;
    }
    return false;
}

static bool aes_ram_rw(vphone_t8110_ram_t *ram, uint64_t pa, void *buf, size_t len, bool is_write) {
    if (!ram || len == 0U) return false;
    uint8_t *base_ptr = vphone_t8110_ram_bytes(ram);
    uint64_t ram_base = vphone_t8110_ram_base(ram);
    uint64_t ram_size = vphone_t8110_ram_size(ram);
    if (!base_ptr || pa < ram_base) return false;
    uint64_t off = pa - ram_base;
    if (off > ram_size || (uint64_t)len > ram_size - off) return false;
    if (is_write) memcpy(base_ptr + off, buf, len);
    else memcpy(buf, base_ptr + off, len);
    return true;
}

static bool aes_access_locked(vphone_t8110_board_t *board, uint64_t ipa, uint32_t width,
                              bool is_write, uint64_t *inout_val,
                              bool *out_irq_changed, bool *out_next_irq) {
    if (out_irq_changed) *out_irq_changed = false;
    if (width != 4U || (ipa & 3ULL) != 0ULL) return false;
    aes_state_t *a = &board->aes;
    if (ipa >= VPHONE_T8110_AES_DISABLE_BASE && ipa < VPHONE_T8110_AES_DISABLE_BASE + VPHONE_T8110_AES_DISABLE_SIZE) {
        uint64_t off = ipa - VPHONE_T8110_AES_DISABLE_BASE;
        if (off == 0ULL) {
            if (is_write) a->disable_reg |= (uint32_t)(*inout_val & 0xfULL);
            else *inout_val = (uint64_t)a->disable_reg;
            return true;
        }
        return false;
    }
    if (ipa >= VPHONE_T8110_AES_BASE && ipa < VPHONE_T8110_AES_BASE + 0x400ULL) {
        uint64_t off = ipa - VPHONE_T8110_AES_BASE;
        if (!is_write) {
            uint32_t r = 0U;
            switch (off) {
            case 0x08ULL: r = 0U; break;
            case 0x0cULL:
                /* Grounded from AppleS8000AESAccelerator::_enableAES (0xfffffff0090b9e58..0x90b9e7c):
                 * bits [13:7] (0x3f80) report DPA seeded; bit 6 (0x40) reports AES enabled. */
                r = a->enabled ? 0x3fc0U : 0x3f80U;
                break;
            case 0x18ULL: r = a->irq_st; break;
            case 0x1cULL: r = a->irq_en; break;
            case 0x20ULL: r = a->water; break;
            case 0x24ULL: r = a->cmd_need ? (a->cmd_idx << 8) : 2U; break;
            case 0x30ULL: r = a->hw_flag; break;
            default:      r = a->ctrl_regs[off / 4ULL]; break;
            }
            *inout_val = (uint64_t)r;
            return true;
        }
        uint32_t val = (uint32_t)(*inout_val);
        switch (off) {
        case 0x08ULL:
            a->ctrl = val;
            if ((val & 1U) != 0U) a->enabled = true;
            if ((val & 2U) != 0U) a->enabled = false;
            break;
        case 0x18ULL:
            a->irq_st &= ~val;
            break;
        case 0x1cULL:
            a->irq_en = val;
            break;
        case 0x20ULL:
            a->water = val;
            break;
        case 0x200ULL: {
            if (!a->cmd_need) {
                uint32_t op = (val >> 28) & 0xfU;
                a->cmd_buf[0] = val;
                a->cmd_idx = 1U;
                a->cmd_need = (op == 2U) ? 5U : (op == 5U) ? 4U : (op == 6U) ? 2U : 1U;
            } else if (a->cmd_idx < 8U) {
                a->cmd_buf[a->cmd_idx++] = val;
            }
            if (a->cmd_idx >= a->cmd_need) {
                uint32_t c0 = a->cmd_buf[0];
                uint32_t op = (c0 >> 28) & 0xfU;
                if (op == 1U) {
                    a->key_cmd = c0;
                } else if (op == 2U) {
                    memcpy(a->iv, &a->cmd_buf[1], 16U);
                } else if (op == 5U) {
                    uint32_t len = c0 & 0xffffffU;
                    uint32_t hi = a->cmd_buf[1];
                    uint64_t spa = ((uint64_t)(hi & 0xfU) << 32) | (uint64_t)a->cmd_buf[2];
                    uint64_t dpa = ((uint64_t)((hi >> 16) & 0xfU) << 32) | (uint64_t)a->cmd_buf[3];
                    if (len > 0U && len <= (1U << 20)) {
                        uint8_t *sbuf = malloc(len);
                        uint8_t *dbuf = malloc(len);
                        if (sbuf && dbuf && aes_ram_rw(board->ram, spa, sbuf, len, false)) {
                            uint8_t key[16] = {0x56,0x50,0x48,0x4f,0x4e,0x45,0x41,0x45,0x53,0x4b,0x45,0x59,0,0,0,0};
                            uint32_t kt = a->key_cmd & ~0x00010000U;
                            memcpy(key + 12, &kt, 4U);
                            size_t ol = 0U;
                            if (CCCrypt((a->key_cmd & 0x00010000U) ? kCCEncrypt : kCCDecrypt,
                                        kCCAlgorithmAES, 0, key, 16U, a->iv,
                                        sbuf, len, dbuf, len, &ol) == kCCSuccess) {
                                (void)aes_ram_rw(board->ram, dpa, dbuf, len, true);
                            }
                        }
                        free(sbuf);
                        free(dbuf);
                    }
                } else if (op == 6U) {
                    a->flag_pa = ((uint64_t)(c0 & 0xfU) << 32) | (uint64_t)a->cmd_buf[1];
                    a->fval = c0 & 0x3ffU;
                } else if (op == 8U && (c0 & 0xff000000U) == 0x88000000U) {
                    uint32_t fv = a->fval;
                    (void)aes_ram_rw(board->ram, a->flag_pa, &fv, sizeof(fv), true);
                    a->hw_flag = c0 & 0xffU;
                    a->irq_st |= (1U << 5);
                }
                a->cmd_need = 0U;
            }
            break;
        }
        default:
            a->ctrl_regs[off / 4ULL] = val;
            break;
        }
        bool next_irq = ((a->irq_st & a->irq_en) != 0U);
        if (next_irq != a->irq_level) {
            a->irq_level = next_irq;
            if (out_irq_changed) *out_irq_changed = true;
            if (out_next_irq) *out_next_irq = next_irq;
        }
        return true;
    }
    return false;
}

/* ==================== In-Board ASCv4 + RTKit v12 Engine (ANS2) ==================== */

static void asc_fifo_reset(asc_fifo_t *f, bool enabled) {
    memset(f, 0, sizeof(*f));
    f->enabled = enabled;
}

static bool asc_fifo_push(asc_fifo_t *f, uint64_t data, uint8_t ep) {
    if (!f->enabled) return false;
    if (f->count >= T8110_ASC_FIFO_CAP) {
        f->overflow = true;
        return false;
    }
    f->entries[f->tail].data = data;
    f->entries[f->tail].ep = ep;
    f->tail = (f->tail + 1U) % T8110_ASC_FIFO_CAP;
    f->count++;
    return true;
}

static bool asc_fifo_pop(asc_fifo_t *f, asc_msg_t *out) {
    if (!f->enabled || f->count == 0U) return false;
    if (out) *out = f->entries[f->head];
    f->head = (f->head + 1U) % T8110_ASC_FIFO_CAP;
    f->count--;
    return true;
}

static uint32_t asc_fifo_status(const asc_fifo_t *f) {
    uint32_t v = f->enabled ? 1U : 0U;
    v |= ((f->tail & 0xfU) << 8) | ((f->head & 0xfU) << 12);
    if (f->count == T8110_ASC_FIFO_CAP) v |= (1U << 16);
    if (f->count == 0U) v |= (1U << 17);
    if (f->overflow) v |= (1U << 18);
    uint32_t c = (f->count < 15U) ? f->count : 15U;
    v |= (c << 20);
    return v;
}

static void asc_fifo_config(asc_fifo_t *f, uint32_t val) {
    f->enabled = (val & 1U) != 0U;
    if ((val & (1U << 18)) != 0U) f->overflow = false;
}

static uint32_t asc_rtkit_irq_levels_locked(const asc_rtkit_state_t *a) {
    bool running = (a->cpu_ctrl & 0x10U) != 0U;
    if (!running) return 0U;
    uint32_t mask = 0U;
    if (a->a2i.enabled && a->a2i.count != 0U) mask |= (1U << 0);
    if (a->a2i.enabled && a->a2i.count == 0U) mask |= (1U << 1);
    if (a->i2a.enabled && a->i2a.count != 0U) mask |= (1U << 2);
    if (a->i2a.enabled && a->i2a.count == 0U) mask |= (1U << 3);
    return mask;
}

static void asc_rtkit_init_locked(asc_rtkit_state_t *a, uint32_t app_ep_mask, bool prebooted, bool trace) {
    memset(a, 0, sizeof(*a));
    a->app_ep_mask = app_ep_mask;
    a->trace = trace;
    asc_fifo_reset(&a->a2i, true);
    asc_fifo_reset(&a->i2a, true);
    if (prebooted) {
        a->cpu_ctrl = 0x10U;
        a->akf_8000 = 0x1U;
    }
    a->irq_levels = asc_rtkit_irq_levels_locked(a);
}

/* Both IOP power-off and CPU stop end the negotiation. Only CPU stop
 * resets the mailbox FIFOs. Power-off still has an ACK to deliver. */
static void asc_rtkit_end_session_locked(asc_rtkit_state_t *a) {
    a->rtk_phase = 0U;
    a->rtk_version = 0U;
    a->hello_sent = false;
    a->iop_pwr_pending = false;
    a->iop_pwr = 0U;
    a->ap_pwr = 0U;
    a->started_eps = 0ULL;
}

static void asc_rtkit_send_hello_locked(asc_rtkit_state_t *a) {
    const uint64_t hello = (1ULL << 52) | (12ULL << 16) | 11ULL;
    (void)asc_fifo_push(&a->i2a, hello, 0U);
    a->hello_sent = true;
    if (a->trace) {
        fprintf(stderr, "[ANS-RTK] -> HELLO 0x%016llx\n", (unsigned long long)hello);
    }
}

static void asc_rtkit_process_a2i_locked(asc_rtkit_state_t *a) {
    asc_msg_t msg;
    while (asc_fifo_pop(&a->a2i, &msg)) {
        if (a->trace) {
            fprintf(stderr, "[ANS-RTK] <- ep=0x%02x data=0x%016llx (phase=%u)\n",
                    msg.ep, (unsigned long long)msg.data, a->rtk_phase);
        }
        if (msg.ep == 0U) {
            const uint32_t type = (uint32_t)(msg.data >> 52);
            const uint64_t body = msg.data & ((1ULL << 52) - 1ULL);
            switch (type) {
            case 2U: { /* HELLO_REPLY */
                a->rtk_version = (uint16_t)(body & 0xffffU);
                a->rtk_phase = 1U;
                uint64_t ep0 = (8ULL << 52) | 0x1ULL; /* Page 0: endpoint 0 (management) */
                if (a->app_ep_mask == 0U) ep0 |= (1ULL << 51);
                (void)asc_fifo_push(&a->i2a, ep0, 0U);
                if (a->trace) fprintf(stderr, "[ANS-RTK] -> EPMAP0 0x%016llx\n", (unsigned long long)ep0);
                break;
            }
            case 3U: { /* PING -> PONG */
                uint64_t pong = (4ULL << 52) | body;
                (void)asc_fifo_push(&a->i2a, pong, 0U);
                break;
            }
            case 5U: { /* STARTEP */
                uint32_t ep_id = (uint32_t)((body >> 32) & 0xffU);
                if (ep_id < 64U) a->started_eps |= (1ULL << ep_id);
                if (a->trace) fprintf(stderr, "[ANS-RTK] STARTEP ep=0x%02x (state=0x%x)\n", ep_id, (unsigned)(body & 0xffffU));
                break;
            }
            case 6U: { /* IOP_PWR_STATE */
                uint16_t req = (uint16_t)(body & 0xffffU);
                if (req == 0x220U || req == 0x20U) {
                    /* Keep an early request pending until the last EPMAP reply.
                     * Retrying it while the map is in progress must not add a
                     * second acknowledgment to the receive FIFO. */
                    if (a->rtk_phase == 0U || a->iop_pwr_pending) {
                        if (!a->hello_sent) asc_rtkit_send_hello_locked(a);
                        a->iop_pwr_pending = true;
                    } else {
                        a->iop_pwr = 0x20U;
                        uint64_t ack = (7ULL << 52) | 0x20ULL;
                        (void)asc_fifo_push(&a->i2a, ack, 0U);
                        if (a->trace) fprintf(stderr, "[ANS-RTK] -> IOP_PWR_ACK 0x%016llx\n", (unsigned long long)ack);
                    }
                } else {
                    if (req == 0U) asc_rtkit_end_session_locked(a);
                    else a->iop_pwr = req;
                    uint64_t ack = (7ULL << 52) | (uint64_t)req;
                    (void)asc_fifo_push(&a->i2a, ack, 0U);
                    if (a->trace) fprintf(stderr, "[ANS-RTK] -> IOP_PWR_ACK 0x%016llx\n", (unsigned long long)ack);
                }
                break;
            }
            case 8U: { /* EPMAP_REPLY */
                if (a->rtk_phase == 1U && a->app_ep_mask != 0U) {
                    a->rtk_phase = 2U;
                    uint64_t ep1 = (8ULL << 52) | (1ULL << 51) | (1ULL << 32) | (uint64_t)a->app_ep_mask;
                    (void)asc_fifo_push(&a->i2a, ep1, 0U);
                    if (a->trace) fprintf(stderr, "[ANS-RTK] -> EPMAP1 0x%016llx\n", (unsigned long long)ep1);
                } else if (a->rtk_phase == 1U || a->rtk_phase == 2U) {
                    a->rtk_phase = 3U;
                    if (a->iop_pwr_pending) {
                        a->iop_pwr_pending = false;
                        a->iop_pwr = 0x20U;
                        uint64_t ack = (7ULL << 52) | 0x20ULL;
                        (void)asc_fifo_push(&a->i2a, ack, 0U);
                        if (a->trace) fprintf(stderr, "[ANS-RTK] -> IOP_PWR_ACK 0x%016llx\n", (unsigned long long)ack);
                    }
                }
                break;
            }
            case 11U: { /* AP_PWR_STATE */
                a->ap_pwr = (uint16_t)(body & 0xffffU);
                (void)asc_fifo_push(&a->i2a, msg.data, 0U);
                if (a->trace) fprintf(stderr, "[ANS-RTK] -> AP_PWR_ACK 0x%016llx\n", (unsigned long long)msg.data);
                break;
            }
            default:
                break;
            }
        } else {
            /* Application endpoint (e.g. 0x20 = ANS2Endpoint1): echo/ack if needed; trace for bring-up. */
            if (a->trace) {
                fprintf(stderr, "[ANS-EP] app msg ep=0x%02x data=0x%016llx\n",
                        msg.ep, (unsigned long long)msg.data);
            }
        }
    }
}

static bool asc_rtkit_access_locked(asc_rtkit_state_t *a, uint32_t win, uint64_t off,
                                    uint32_t width, bool is_write, uint64_t *inout_val,
                                    bool *out_irq_changed, uint32_t *out_irq_levels) {
    if (out_irq_changed) *out_irq_changed = false;
    if ((width != 4U && width != 8U) || (off & ((uint64_t)width - 1ULL)) != 0ULL) return false;

    if (win == 1U) {
        if (off >= 64ULL * 4ULL) {
            if (!is_write) *inout_val = 0ULL;
            return true;
        }
        uint32_t idx = (uint32_t)(off / 4ULL);
        if (is_write) a->asc1_regs[idx] = (uint32_t)(*inout_val);
        else *inout_val = (uint64_t)a->asc1_regs[idx];
        return true;
    }

    bool ok = false;
    if (a->trace && (is_write || (off != 0x8114ULL && off != 0x8110ULL))) {
        fprintf(stderr, "[ANS-ASC%u] %s off=0x%llx w=%u val=0x%llx (ctl=0x%x ph=%u)\n",
                win, is_write ? "W" : "R", (unsigned long long)off, width,
                (unsigned long long)(*inout_val), a->cpu_ctrl, a->rtk_phase);
    }
    if (off == 0x44ULL && width == 4U) {
        if (is_write) {
            uint32_t next = (uint32_t)(*inout_val);
            a->cpu_ctrl = next;
            if ((next & 0x10U) == 0U) {
                asc_fifo_reset(&a->a2i, true);
                asc_fifo_reset(&a->i2a, true);
                asc_rtkit_end_session_locked(a);
            } else if (!a->hello_sent) {
                a->a2i.enabled = true;
                a->i2a.enabled = true;
                asc_rtkit_send_hello_locked(a);
            }
        } else {
            *inout_val = (uint64_t)a->cpu_ctrl;
        }
        ok = true;
    } else if (off == 0x48ULL && width == 4U) {
        if (!is_write) *inout_val = (a->cpu_ctrl & 0x10U) ? 1ULL : 2ULL;
        ok = true;
    } else if (off == 0x1004ULL && width == 4U) {
        if (is_write) a->wrap_1004 = (uint32_t)(*inout_val);
        else *inout_val = (uint64_t)a->wrap_1004;
        ok = true;
    } else if (off == 0x1014ULL && width == 4U) {
        if (is_write) a->wrap_1014 = (uint32_t)(*inout_val);
        else *inout_val = (uint64_t)a->wrap_1014;
        ok = true;
    } else if (off == 0x8000ULL && width == 4U) {
        if (is_write) a->akf_8000 = (uint32_t)(*inout_val);
        else *inout_val = (uint64_t)(a->akf_8000 | ((a->cpu_ctrl & 0x10U) ? 1U : 0U));
        ok = true;
    } else if (off == 0x8110ULL && width == 4U) {
        if (is_write) asc_fifo_config(&a->a2i, (uint32_t)(*inout_val));
        else *inout_val = (uint64_t)asc_fifo_status(&a->a2i);
        ok = true;
    } else if (off == 0x8114ULL && width == 4U) {
        if (is_write) asc_fifo_config(&a->i2a, (uint32_t)(*inout_val));
        else *inout_val = (uint64_t)asc_fifo_status(&a->i2a);
        ok = true;
    } else if (off == 0x8800ULL && width == 8U) {
        if (is_write) {
            a->a2i.staged_payload = *inout_val;
            a->a2i.has_payload = true;
        } else {
            *inout_val = 0ULL;
        }
        ok = true;
    } else if (off == 0x8808ULL && width == 8U) {
        if (is_write) {
            uint8_t ep = (uint8_t)((*inout_val) & 0xffULL);
            uint64_t payload = a->a2i.has_payload ? a->a2i.staged_payload : 0ULL;
            a->a2i.has_payload = false;
            (void)asc_fifo_push(&a->a2i, payload, ep);
            asc_rtkit_process_a2i_locked(a);
        } else {
            *inout_val = 0ULL;
        }
        ok = true;
    } else if (off == 0x8830ULL && width == 8U) {
        if (!is_write) {
            if (a->i2a.enabled && a->i2a.count > 0U) {
                a->i2a.reading = true;
                *inout_val = a->i2a.entries[a->i2a.head].data;
            } else {
                *inout_val = 0ULL;
            }
        }
        ok = true;
    } else if (off == 0x8838ULL && width == 8U) {
        if (!is_write) {
            asc_msg_t msg = {0};
            uint32_t pre_status = asc_fifo_status(&a->i2a);
            if (a->i2a.reading && asc_fifo_pop(&a->i2a, &msg)) {
                a->i2a.reading = false;
                /* Grounded from AppleASCWrapV4 (0xfffffff008257da0..0x8257dc4): high 32 bits of
                 * I2A msg1 carry pre-pop FIFO status so count==1 (0x100000) terminates the drain. */
                *inout_val = ((uint64_t)pre_status << 32) | (uint64_t)msg.ep;
            } else {
                a->i2a.reading = false;
                *inout_val = ((uint64_t)pre_status << 32);
            }
        }
        ok = true;
    } else if (off >= 0x8150ULL && off < 0x8150ULL + 128ULL * 4ULL && width == 4U) {
        uint32_t idx = (uint32_t)((off - 0x8150ULL) / 4ULL);
        if (is_write) a->aux_regs[idx] = (uint32_t)(*inout_val);
        else *inout_val = (uint64_t)a->aux_regs[idx];
        ok = true;
    } else if (width == 4U) {
        /* Remaining ASCv4/AKF wrap config offsets: safe zero/ignore with optional trace. */
        if (a->trace) {
            fprintf(stderr, "[ANS-ASC] aux %s off=0x%llx val=0x%llx\n",
                    is_write ? "W" : "R", (unsigned long long)off, (unsigned long long)(*inout_val));
        }
        if (!is_write) *inout_val = 0ULL;
        ok = true;
    }

    if (ok) {
        uint32_t next_irqs = asc_rtkit_irq_levels_locked(a);
        if (next_irqs != a->irq_levels) {
            a->irq_levels = next_irqs;
            if (out_irq_changed) *out_irq_changed = true;
        }
        if (out_irq_levels) *out_irq_levels = next_irqs;
    }
    return ok;
}

/* ==================== SARTv3 (`sart,coastguard`, /arm-io/sart-ans) ==================== */

static bool sart3_access_locked(sart3_state_t *s, uint64_t off, uint32_t width,
                                bool is_write, uint64_t *inout_val) {
    if (width != 4U || (off & 3ULL) != 0ULL) return false;
    if (s->trace && is_write) {
        fprintf(stderr, "[ANS-SART] W off=0x%llx val=0x%llx\n",
                (unsigned long long)off, (unsigned long long)(*inout_val));
    }
    if (off < 0x40ULL) {
        uint32_t slot = (uint32_t)(off / 4ULL);
        if (is_write) s->flags[slot] = (uint32_t)(*inout_val);
        else *inout_val = (uint64_t)s->flags[slot];
        return true;
    }
    if (off < 0x80ULL) {
        uint32_t slot = (uint32_t)((off - 0x40ULL) / 4ULL);
        if (is_write) s->start[slot] = (uint32_t)(*inout_val);
        else *inout_val = (uint64_t)s->start[slot];
        return true;
    }
    if (off < 0xc0ULL) {
        uint32_t slot = (uint32_t)((off - 0x80ULL) / 4ULL);
        if (is_write) s->count[slot] = (uint32_t)(*inout_val);
        else *inout_val = (uint64_t)s->count[slot];
        return true;
    }
    for (uint32_t i = 0U; i < s->aux_count; i++) {
        if (s->aux_off[i] == off) {
            if (is_write) s->aux_val[i] = (uint32_t)(*inout_val);
            else *inout_val = (uint64_t)s->aux_val[i];
            return true;
        }
    }
    if (is_write) {
        if (s->aux_count < T8110_SART3_AUX_SLOTS) {
            uint32_t idx = s->aux_count++;
            s->aux_off[idx] = off;
            s->aux_val[idx] = (uint32_t)(*inout_val);
        }
    } else {
        *inout_val = 0ULL;
    }
    return true;
}

static void sart3_init_locked(sart3_state_t *s, bool trace) {
    memset(s, 0, sizeof(*s));
    s->trace = trace;
    /* Grounded from SPTM 24A437 sart_sanity_check_throttles (ver 3 table @ 0xfffffff0270199f8):
     * iBoot leaves the 3 SARTv3 throttle ctrl/cfg register pairs non-zero before handing off. */
    static const uint64_t k_throttle_offs[6] = {
        0x8010ULL, 0x8014ULL, 0x8018ULL, 0x801cULL, 0x8020ULL, 0x8024ULL
    };
    for (uint32_t i = 0U; i < 6U; i++) {
        s->aux_off[s->aux_count] = k_throttle_offs[i];
        s->aux_val[s->aux_count] = 0x00000101U;
        s->aux_count++;
    }
}

static bool sart3_check_locked(const sart3_state_t *s, uint64_t pa, uint64_t len) {
    if (len == 0ULL || len > UINT64_MAX - pa) return false;
    uint64_t end = pa + len;
    uint64_t cur = pa;
    while (cur < end) {
        uint64_t limit = cur;
        for (uint32_t i = 0U; i < T8110_SART3_SLOTS; i++) {
            /* Grounded from SPTM sart_set_registers (ver 3, sart_size_is_minus_one=1):
             * non-zero permission bits in flags[i] enable entry i with size = (count[i] + 1) * 4 KiB. */
            if ((s->flags[i] & 0xffU) == 0U) continue;
            uint64_t lo = ((uint64_t)s->start[i]) << 12;
            uint64_t pages = (uint64_t)s->count[i] + 1ULL;
            uint64_t hi = lo + (pages << 12);
            if (lo <= cur && hi > limit) limit = hi;
        }
        if (limit <= cur) return false;
        cur = limit;
    }
    return true;
}

/* ==================== GPT Disk Image Helper (4 KiB Sectors) ==================== */

static uint32_t t8110_crc32(const uint8_t *buf, size_t len) {
    uint32_t crc = 0xffffffffU;
    for (size_t i = 0U; i < len; i++) {
        crc ^= (uint32_t)buf[i];
        for (int b = 0; b < 8; b++) {
            crc = (crc >> 1) ^ (0xedb88320U & (uint32_t)(-(int32_t)(crc & 1U)));
        }
    }
    return ~crc;
}

static void t8110_put_le16(uint8_t *p, uint16_t v) {
    p[0] = (uint8_t)(v & 0xffU);
    p[1] = (uint8_t)((v >> 8) & 0xffU);
}

static void t8110_put_le32(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)(v & 0xffU);
    p[1] = (uint8_t)((v >> 8) & 0xffU);
    p[2] = (uint8_t)((v >> 16) & 0xffU);
    p[3] = (uint8_t)((v >> 24) & 0xffU);
}

static void t8110_put_le64(uint8_t *p, uint64_t v) {
    t8110_put_le32(p, (uint32_t)(v & 0xffffffffULL));
    t8110_put_le32(p + 4, (uint32_t)(v >> 32));
}

static uint16_t t8110_get_le16(const uint8_t *p) {
    return (uint16_t)p[0] | ((uint16_t)p[1] << 8);
}

static uint32_t t8110_get_le32(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static uint64_t t8110_get_le64(const uint8_t *p) {
    return (uint64_t)t8110_get_le32(p) | ((uint64_t)t8110_get_le32(p + 4) << 32);
}

static uint8_t *t8110_build_default_gpt_image(size_t size_bytes) {
    const size_t blk = T8110_NVME_BLOCK_BYTES;
    if (size_bytes < 64U * blk || (size_bytes % blk) != 0U) return NULL;
    uint8_t *img = calloc(1U, size_bytes);
    if (!img) return NULL;

    const uint64_t total_lbas = (uint64_t)(size_bytes / blk);
    const uint64_t first_usable = 6ULL;
    const uint64_t last_usable = total_lbas - 6ULL;

    /* LBA 0: Protective MBR */
    uint8_t *mbr = img;
    mbr[446 + 4] = 0xeeU; /* GPT protective partition */
    t8110_put_le32(mbr + 446 + 8, 1U);
    t8110_put_le32(mbr + 446 + 12, (total_lbas - 1ULL > 0xffffffffULL) ? 0xffffffffU : (uint32_t)(total_lbas - 1ULL));
    mbr[510] = 0x55U;
    mbr[511] = 0xaaU;

    /* LBA 2..5: Partition Entry Array (128 entries x 128 B = 16 KiB = 4 blocks) */
    uint8_t *pe = img + 2U * blk;
    /* Partition 1: Apple_APFS GUID 7C3457EF-0000-11AA-AA11-00306543ECAC (mixed endian) */
    static const uint8_t k_apfs_type_guid[16] = {
        0xef, 0x57, 0x34, 0x7c, 0x00, 0x00, 0xaa, 0x11,
        0xaa, 0x11, 0x00, 0x30, 0x65, 0x43, 0xec, 0xac
    };
    static const uint8_t k_part1_guid[16] = {
        0x10, 0x81, 0x16, 0xd1, 0x24, 0xa4, 0x37, 0x40,
        0x80, 0x01, 0x76, 0x70, 0x68, 0x6f, 0x6e, 0x65
    };
    memcpy(pe + 0, k_apfs_type_guid, 16U);
    memcpy(pe + 16, k_part1_guid, 16U);
    t8110_put_le64(pe + 32, first_usable);
    t8110_put_le64(pe + 40, last_usable);
    static const char k_pname[] = "Container";
    for (size_t i = 0U; k_pname[i] != '\0'; i++) {
        t8110_put_le16(pe + 56 + i * 2U, (uint16_t)(uint8_t)k_pname[i]);
    }
    const uint32_t pe_crc = t8110_crc32(pe, 128U * 128U);
    /* Mirror backup partition entries at total_lbas - 5 */
    memcpy(img + (size_t)(total_lbas - 5ULL) * blk, pe, 4U * blk);

    /* LBA 1: Primary GPT Header */
    static const uint8_t k_disk_guid[16] = {
        0x11, 0x81, 0x16, 0xd1, 0x24, 0xa4, 0x37, 0x41,
        0x90, 0x00, 0x76, 0x70, 0x68, 0x6f, 0x6e, 0x65
    };
    uint8_t *hdr = img + 1U * blk;
    memcpy(hdr + 0, "EFI PART", 8U);
    t8110_put_le32(hdr + 8, 0x00010000U);
    t8110_put_le32(hdr + 12, 92U);
    t8110_put_le64(hdr + 24, 1ULL);
    t8110_put_le64(hdr + 32, total_lbas - 1ULL);
    t8110_put_le64(hdr + 40, first_usable);
    t8110_put_le64(hdr + 48, last_usable);
    memcpy(hdr + 56, k_disk_guid, 16U);
    t8110_put_le64(hdr + 72, 2ULL);
    t8110_put_le32(hdr + 80, 128U);
    t8110_put_le32(hdr + 84, 128U);
    t8110_put_le32(hdr + 88, pe_crc);
    t8110_put_le32(hdr + 16, t8110_crc32(hdr, 92U));

    /* Last LBA: Backup GPT Header */
    uint8_t *bhdr = img + (size_t)(total_lbas - 1ULL) * blk;
    memcpy(bhdr, hdr, 92U);
    t8110_put_le32(bhdr + 16, 0U);
    t8110_put_le64(bhdr + 24, total_lbas - 1ULL);
    t8110_put_le64(bhdr + 32, 1ULL);
    t8110_put_le64(bhdr + 72, total_lbas - 5ULL);
    t8110_put_le32(bhdr + 16, t8110_crc32(bhdr, 92U));
    return img;
}

/* ==================== ANS2/ANS3 Linear-SQ NVMe + NVMMU ==================== */

static bool ans_ram_rw(const vphone_t8110_ram_t *ram, uint64_t pa, void *buf, size_t len, bool write_to_ram) {
    if (!ram || !buf || len == 0U) return false;
    uint8_t *bytes = vphone_t8110_ram_bytes(ram);
    uint64_t base = vphone_t8110_ram_base(ram);
    uint64_t size = vphone_t8110_ram_size(ram);
    if (!bytes || pa < base || (uint64_t)len > size || pa - base > size - (uint64_t)len) return false;
    if (write_to_ram) memcpy(bytes + (pa - base), buf, len);
    else memcpy(buf, bytes + (pa - base), len);
    return true;
}

static bool ans_disk_rw_locked(ans_nvme_state_t *n, uint64_t byte_off, uint8_t *buf, size_t len, bool is_write) {
    if (len == 0U || byte_off > n->disk_size || (uint64_t)len > n->disk_size - byte_off) return false;
    if (is_write && n->disk_readonly) return false;
    if (n->disk_fd >= 0) {
        size_t done = 0U;
        while (done < len) {
            ssize_t r = is_write
                ? pwrite(n->disk_fd, buf + done, len - done, (off_t)(byte_off + done))
                : pread(n->disk_fd, buf + done, len - done, (off_t)(byte_off + done));
            if (r <= 0) {
                if (r < 0 && errno == EINTR) continue;
                return false;
            }
            done += (size_t)r;
        }
        if (!is_write) n->file_read_bytes += len;
        return true;
    }
    if (!n->disk_mem) return false;
    if (is_write) memcpy(n->disk_mem + byte_off, buf, len);
    else memcpy(buf, n->disk_mem + byte_off, len);
    return true;
}

static bool ans_prp_dma_locked(const vphone_t8110_ram_t *ram, uint32_t cc,
                               uint64_t prp1, uint64_t prp2,
                               uint8_t *buf, size_t total_len, bool to_guest_ram) {
    if (total_len == 0U) return true;
    uint32_t mps = (cc >> 7) & 0xfU;
    if (mps > 4U) mps = 0U;
    const uint64_t page_sz = 4096ULL << mps;

    size_t pos = 0U;
    uint64_t off_in_page = prp1 & (page_sz - 1ULL);
    size_t chunk = (size_t)(page_sz - off_in_page);
    if (chunk > total_len) chunk = total_len;
    if (!ans_ram_rw(ram, prp1, buf, chunk, to_guest_ram)) return false;
    pos += chunk;
    if (pos >= total_len) return true;

    size_t rem = total_len - pos;
    if (rem <= (size_t)page_sz) {
        return ans_ram_rw(ram, prp2, buf + pos, rem, to_guest_ram);
    }

    /* PRP2 points to a PRP list page (array of uint64_t guest PAs, possibly chained). */
    uint64_t list_pa = prp2;
    uint32_t max_hops = 16U;
    while (pos < total_len && max_hops-- > 0U) {
        uint64_t list_off = list_pa & (page_sz - 1ULL);
        uint32_t entries_in_page = (uint32_t)((page_sz - list_off) / 8ULL);
        if (entries_in_page == 0U) return false;
        for (uint32_t i = 0U; i < entries_in_page && pos < total_len; i++) {
            uint8_t raw8[8];
            if (!ans_ram_rw(ram, list_pa + (uint64_t)i * 8ULL, raw8, 8U, false)) return false;
            uint64_t entry_pa = t8110_get_le64(raw8);
            size_t left = total_len - pos;
            if (i + 1U == entries_in_page && left > (size_t)page_sz) {
                /* Last slot chains to next PRP list page. */
                list_pa = entry_pa;
                break;
            }
            size_t n = (left < (size_t)page_sz) ? left : (size_t)page_sz;
            if (!ans_ram_rw(ram, entry_pa, buf + pos, n, to_guest_ram)) return false;
            pos += n;
        }
    }
    return pos == total_len;
}

static bool ans_nvme_irq_pending_locked(const ans_nvme_state_t *n) {
    if (n->irq_masked) return false;
    if (n->admin_q.active && n->admin_q.irq_en && n->admin_q.cq_head != n->admin_q.cq_tail) return true;
    if (n->io_q.active && n->io_q.irq_en && n->io_q.cq_head != n->io_q.cq_tail) return true;
    return false;
}

static bool ans_nvme_post_cqe_locked(const vphone_t8110_ram_t *ram, nvme_queue_t *q,
                                     uint16_t sq_id, uint16_t cid, uint32_t cdw0, uint16_t status) {
    if (!q || !q->active || q->cq_depth == 0U) return false;
    uint8_t cqe[16];
    memset(cqe, 0, sizeof(cqe));
    t8110_put_le32(cqe + 0, cdw0);
    t8110_put_le16(cqe + 8, (uint16_t)q->sq_head);
    t8110_put_le16(cqe + 10, sq_id);
    t8110_put_le16(cqe + 12, cid);
    t8110_put_le16(cqe + 14, (uint16_t)((status << 1) | (q->cq_phase & 1U)));
    uint64_t dst = q->cq_base + (uint64_t)q->cq_tail * 16ULL;
    if (!ans_ram_rw(ram, dst, cqe, sizeof(cqe), true)) return false;
    q->cq_tail = (q->cq_tail + 1U) % q->cq_depth;
    if (q->cq_tail == 0U) q->cq_phase ^= 1U;
    return true;
}

static void ans_nvme_exec_cmd_locked(vphone_t8110_board_t *board, bool is_admin, uint16_t tag, const uint8_t sqe[64]) {
    ans_nvme_state_t *n = &board->ans_nvme;
    nvme_queue_t *q = is_admin ? &n->admin_q : &n->io_q;
    const uint8_t  opc   = sqe[0];
    const uint16_t cid   = t8110_get_le16(sqe + 2);
    const uint32_t nsid  = t8110_get_le32(sqe + 4);
    const uint64_t prp1  = t8110_get_le64(sqe + 24);
    const uint64_t prp2  = t8110_get_le64(sqe + 32);
    const uint32_t cdw10 = t8110_get_le32(sqe + 40);
    const uint32_t cdw11 = t8110_get_le32(sqe + 44);
    const uint32_t cdw12 = t8110_get_le32(sqe + 48);

    n->cmds_total++;
    if (tag < T8110_NVME_MAX_TAGS) n->active_tags |= (1ULL << tag);

    uint32_t res_cdw0 = 0U;
    uint16_t status = 0U;

    if (n->trace) {
        fprintf(stderr, "[ANS-NVME] %s tag=%u opc=0x%02x cid=%u nsid=%u prp1=0x%llx cdw10=0x%x cdw11=0x%x cdw12=0x%x\n",
                is_admin ? "ADMIN" : "IO", tag, opc, cid, nsid,
                (unsigned long long)prp1, cdw10, cdw11, cdw12);
    }

    if (is_admin) {
        switch (opc) {
        case 0x06U: { /* Identify */
            uint8_t page[4096];
            memset(page, 0, sizeof(page));
            uint32_t cns = cdw10 & 0xffU;
            if (cns == 1U) {
                /* Identify Controller */
                t8110_put_le16(page + 0, 0x106bU); /* Apple VID */
                t8110_put_le16(page + 2, 0x106bU); /* SSVID */
                memset(page + 4, ' ', 68U);
                memcpy(page + 4,  "VPHONE-T8110-ANS2", 17U);
                memcpy(page + 24, "APPLE SSD AP0128Q", 17U);
                memcpy(page + 64, "24A43700", 8U);
                page[77] = 5U; /* MDTS = 2^5 * 4 KiB = 128 KiB */
                t8110_put_le32(page + 80, 0x00010300U); /* VER = 1.3.0 */
                page[512] = 0x66U; /* SQES: 64 B */
                page[513] = 0x44U; /* CQES: 16 B */
                t8110_put_le16(page + 514, 64U); /* MAXCMD */
                t8110_put_le32(page + 516, 1U);  /* NN = 1 namespace */
                t8110_put_le16(page + 520, 0x0004U); /* ONCS: DSM supported */
                page[525] = 0x01U; /* VWC present */
            } else if (cns == 0U && (nsid == 1U || nsid == 0xffffffffU)) {
                /* Identify Namespace 1 (4 KiB LBA) */
                uint64_t nblocks = n->disk_size / (uint64_t)T8110_NVME_BLOCK_BYTES;
                t8110_put_le64(page + 0, nblocks);  /* NSZE */
                t8110_put_le64(page + 8, nblocks);  /* NCAP */
                t8110_put_le64(page + 16, nblocks); /* NUSE */
                page[25] = 0U;  /* NLBAF = 0 (1 LBA format) */
                page[26] = 0U;  /* FLBAS = 0 */
                page[130] = 12U; /* LBAF[0].LBADS = 12 (4096 B) */
            } else if (cns == 2U) {
                /* Active Namespace ID List */
                t8110_put_le32(page + 0, 1U);
            } else if (cns == 3U) {
                /* Namespace Identification Descriptor List (EUI64/UUID) */
                page[0] = 3U;  /* NIDT = UUID */
                page[1] = 16U; /* NIDL = 16 */
                static const uint8_t k_ns_uuid[16] = {
                    0x10, 0x81, 0x16, 0xd1, 0x24, 0xa4, 0x37, 0x42,
                    0x80, 0x02, 0x76, 0x70, 0x68, 0x6f, 0x6e, 0x65
                };
                memcpy(page + 4, k_ns_uuid, 16U);
            } else {
                status = 0x0002U; /* Invalid Field in Command */
            }
            if (status == 0U && prp1 != 0ULL) {
                if (!ans_prp_dma_locked(board->ram, n->cc, prp1, prp2, page, sizeof(page), true)) {
                    status = 0x0004U; /* Data Transfer Error */
                }
            }
            break;
        }
        case 0x05U: { /* Create I/O Completion Queue */
            uint32_t qid = cdw10 & 0xffffU;
            uint32_t depth = ((cdw10 >> 16) & 0xffffU) + 1U;
            if (qid != 1U || depth < 2U || depth > 256U || prp1 == 0ULL) {
                status = 0x0002U;
            } else {
                memset(&n->io_q, 0, sizeof(n->io_q));
                n->io_q.active = true;
                n->io_q.irq_en = (cdw11 & 2U) != 0U;
                n->io_q.cq_base = prp1;
                n->io_q.cq_depth = depth;
                n->io_q.tcb_base = n->nvmmu_iosq_tcb;
                n->io_q.cq_phase = 1U;
            }
            break;
        }
        case 0x01U: { /* Create I/O Submission Queue */
            uint32_t qid = cdw10 & 0xffffU;
            uint32_t depth = ((cdw10 >> 16) & 0xffffU) + 1U;
            if (qid != 1U || !n->io_q.active || depth < 2U || depth > 256U || prp1 == 0ULL) {
                status = 0x0002U;
            } else {
                n->io_q.sq_base = prp1;
                n->io_q.sq_depth = depth;
                n->io_q.tcb_base = n->nvmmu_iosq_tcb;
            }
            break;
        }
        case 0x00U: { /* Delete I/O SQ */
            n->io_q.sq_base = 0ULL;
            n->io_q.sq_depth = 0U;
            break;
        }
        case 0x04U: { /* Delete I/O CQ */
            memset(&n->io_q, 0, sizeof(n->io_q));
            break;
        }
        case 0x09U: { /* Set Features */
            uint32_t fid = cdw10 & 0xffU;
            /* Get Number of Queues reports the allocated pair, even when
             * the driver requested more. Both counts are zero-based. */
            if (fid == 0x07U) n->features[fid] = res_cdw0 = 0U;
            else if (fid < 32U) n->features[fid] = cdw11;
            break;
        }
        case 0x0aU: { /* Get Features */
            uint32_t fid = cdw10 & 0xffU;
            res_cdw0 = (fid < 32U) ? n->features[fid] : 0U;
            break;
        }
        case 0x02U: { /* Get Log Page */
            uint32_t numdw = ((cdw10 >> 16) & 0xfffU) + 1U;
            size_t len = (size_t)numdw * 4U;
            if (len > 4096U) len = 4096U;
            uint8_t zero[4096];
            memset(zero, 0, len);
            if (prp1 != 0ULL && !ans_prp_dma_locked(board->ram, n->cc, prp1, prp2, zero, len, true)) {
                status = 0x0004U;
            }
            break;
        }
        case 0x0cU: /* Asynchronous Event Request: hold without immediate completion */
            return;
        case 0x18U: /* Keep Alive */
            break;
        default:
            /* Apple vendor-specific admin opcodes (>= 0xc0): return success (zeroed page if read). */
            if (opc >= 0xc0U) {
                if ((opc & 3U) == 2U && prp1 != 0ULL) {
                    uint8_t zero[4096];
                    memset(zero, 0, sizeof(zero));
                    (void)ans_prp_dma_locked(board->ram, n->cc, prp1, prp2, zero, 4096U, true);
                }
                status = 0U;
            } else {
                status = 0x0001U; /* Invalid Command Opcode */
            }
            break;
        }
    } else {
        /* I/O Command Set (NSID 1 = main disk, NSID 255 = 8 KiB AppleEmbeddedNVMeNVRAM) */
        const bool is_nvram_ns = (nsid == 255U);
        if (nsid != 1U && !is_nvram_ns && opc != 0x00U) {
            status = 0x000bU; /* Invalid Namespace or Format */
        } else if (opc == 0x00U) {
            /* Flush */
            if (!is_nvram_ns && n->disk_fd >= 0 && !n->disk_readonly) (void)fsync(n->disk_fd);
            status = 0U;
        } else if (opc == 0x09U) {
            /* Dataset Management (Trim/Deallocate): no-op success */
            status = 0U;
        } else if (opc == 0x02U || opc == 0x01U) {
            bool is_write = (opc == 0x01U);
            uint64_t lba = (uint64_t)cdw10 | ((uint64_t)cdw11 << 32);
            uint32_t nblocks = (cdw12 & 0xffffU) + 1U;
            uint64_t byte_off = lba * (uint64_t)T8110_NVME_BLOCK_BYTES;
            size_t total_len = (size_t)nblocks * (size_t)T8110_NVME_BLOCK_BYTES;
            if (is_nvram_ns) {
                if (byte_off > sizeof(n->nvram_ns) || (uint64_t)total_len > sizeof(n->nvram_ns) - byte_off) {
                    status = 0x0080U;
                } else if (is_write) {
                    if (!ans_prp_dma_locked(board->ram, n->cc, prp1, prp2, n->nvram_ns + byte_off, total_len, false)) {
                        status = 0x0004U;
                    } else {
                        n->writes_total++;
                    }
                } else {
                    if (!ans_prp_dma_locked(board->ram, n->cc, prp1, prp2, n->nvram_ns + byte_off, total_len, true)) {
                        status = 0x0004U;
                    } else {
                        n->reads_total++;
                    }
                }
            } else if (is_write && n->disk_readonly) {
                status = 0x0020U; /* Namespace Write Protected */
            } else if (nblocks > 256U || byte_off > n->disk_size || (uint64_t)total_len > n->disk_size - byte_off) {
                status = 0x0080U; /* LBA Out of Range */
            } else {
                uint8_t *tmp = malloc(total_len);
                if (!tmp) {
                    status = 0x0006U; /* Internal Error */
                } else {
                    if (is_write) {
                        if (!ans_prp_dma_locked(board->ram, n->cc, prp1, prp2, tmp, total_len, false) ||
                            !ans_disk_rw_locked(n, byte_off, tmp, total_len, true)) {
                            status = 0x0004U;
                        } else {
                            n->writes_total++;
                        }
                    } else {
                        if (!ans_disk_rw_locked(n, byte_off, tmp, total_len, false) ||
                            !ans_prp_dma_locked(board->ram, n->cc, prp1, prp2, tmp, total_len, true)) {
                            status = 0x0004U;
                        } else {
                            n->reads_total++;
                        }
                    }
                    free(tmp);
                }
            }
        } else {
            status = 0x0001U; /* Invalid Opcode */
        }
    }

    (void)ans_nvme_post_cqe_locked(board->ram, q, is_admin ? 0U : 1U, cid, res_cdw0, status);
}

static bool ans_service_ready_locked(const vphone_t8110_board_t *board) {
    const asc_rtkit_state_t *a = &board->ans_asc;
    return (a->cpu_ctrl & 0x10U) && a->rtk_phase >= 3U && a->iop_pwr == 0x20U && a->ap_pwr == 0x20U &&
           (a->started_eps & (1ULL << 0x20));
}

static bool ans_booted_locked(const vphone_t8110_board_t *board) {
    const ans_nvme_state_t *n = &board->ans_nvme;
    if (!n->timing.enabled) return (board->ans_asc.cpu_ctrl & 0x10U) != 0U;
    return ans_service_ready_locked(board) && !n->boot_left;
}

/* Only the synthetic driver calls this function. Polls never advance a
 * transition. The first read uses its accepted SQE until DMA and CQE. */
bool vphone_t8110_board_advance_ans(vphone_t8110_board_t *board) {
    if (!board) return false;
    pthread_mutex_lock(&board->lock);
    ans_nvme_state_t *n = &board->ans_nvme;
    bool advanced = false;
    bool raise = false;
    if (n->timing.enabled && ans_service_ready_locked(board)) {
        if (n->boot_left) {
            n->boot_left--;
            advanced = true;
        } else if (n->enable_left) {
            n->enable_left--;
            advanced = true;
        } else if (n->read_pending) {
            advanced = true;
            if (--n->read_left == 0) {
                n->read_pending = false;
                ans_nvme_exec_cmd_locked(board, false, n->read_tag, n->read_sqe);
                raise = !n->irq_level && ans_nvme_irq_pending_locked(n);
                if (raise) n->irq_level = true;
            }
        }
    }
    pthread_mutex_unlock(&board->lock);
    if (raise) (void)vphone_t8110_aic2_set_line(&board->aic, VPHONE_T8110_IRQ_ANS_NVME, true);
    return advanced;
}

static bool ans_nvme_submit_linear_locked(vphone_t8110_board_t *board, bool is_admin, uint32_t tag) {
    ans_nvme_state_t *n = &board->ans_nvme;
    nvme_queue_t *q = is_admin ? &n->admin_q : &n->io_q;
    if (!q->active || q->sq_base == 0ULL || tag >= T8110_NVME_MAX_TAGS) return false;
    uint8_t sqe[64];
    if (!ans_ram_rw(board->ram, q->sq_base + (uint64_t)tag * 64ULL, sqe, sizeof(sqe), false)) return false;
    if (!is_admin && n->read_left && sqe[0] == 0x02U && t8110_get_le32(sqe + 4) == 1U) {
        n->read_pending = true;
        n->read_tag = (uint16_t)tag;
        memcpy(n->read_sqe, sqe, sizeof(sqe));
        return true;
    }
    ans_nvme_exec_cmd_locked(board, is_admin, (uint16_t)tag, sqe);
    return true;
}

static void ans_nvme_submit_ring_locked(vphone_t8110_board_t *board, bool is_admin, uint32_t new_tail) {
    ans_nvme_state_t *n = &board->ans_nvme;
    nvme_queue_t *q = is_admin ? &n->admin_q : &n->io_q;
    if (!q->active || q->sq_base == 0ULL || q->sq_depth == 0U || new_tail >= q->sq_depth) return;
    q->sq_tail = new_tail;
    uint32_t budget = q->sq_depth;
    while (q->sq_head != q->sq_tail && budget-- > 0U) {
        uint32_t slot = q->sq_head;
        q->sq_head = (q->sq_head + 1U) % q->sq_depth;
        uint8_t sqe[64];
        if (!ans_ram_rw(board->ram, q->sq_base + (uint64_t)slot * 64ULL, sqe, sizeof(sqe), false)) break;
        ans_nvme_exec_cmd_locked(board, is_admin, (uint16_t)slot, sqe);
    }
}

static bool ans_nvme_aux_access_locked(ans_nvme_state_t *n, uint64_t ipa, bool is_write, uint64_t *inout_val) {
    for (uint32_t i = 0U; i < n->aux_count; i++) {
        if (n->aux_ipa[i] == ipa) {
            if (is_write) n->aux_val[i] = (uint32_t)(*inout_val);
            else *inout_val = (uint64_t)n->aux_val[i];
            return true;
        }
    }
    if (is_write) {
        if (n->aux_count < T8110_NVME_AUX_SLOTS) {
            uint32_t idx = n->aux_count++;
            n->aux_ipa[idx] = ipa;
            n->aux_val[idx] = (uint32_t)(*inout_val);
        }
    } else {
        *inout_val = 0ULL;
    }
    return true;
}

static bool ans_nvme_word_read_locked(vphone_t8110_board_t *board, uint64_t off, uint32_t *out_w) {
    ans_nvme_state_t *n = &board->ans_nvme;
    /* CAP: MQES=64 (AppleANS3CGv2Controller::GetNVMeSPTMQueueEntries subtracts 1 from MQES+1 -> 64,
     * matching /arm-io/ans/nvme-queue-entries=0x40 in SPTM validate_nvme_queue_entries),
     * CQR=1, TO=1, CSS=NVM(1<<37), MPSMIN=0(4K), MPSMAX=2(16K). */
    const uint64_t cap = 64ULL | (1ULL << 16) | (1ULL << 24) | (1ULL << 37) | (2ULL << 52);
    switch (off) {
    case 0x0000ULL: *out_w = (uint32_t)(cap & 0xffffffffULL); return true;
    case 0x0004ULL: *out_w = (uint32_t)(cap >> 32); return true;
    case 0x0008ULL: *out_w = 0x00010300U; return true; /* VS 1.3 */
    case 0x000cULL:
    case 0x0010ULL: *out_w = n->irq_masked ? 1U : 0U; return true;
    case 0x0014ULL: *out_w = n->cc; return true;
    case 0x001cULL: {
        uint32_t csts = ((n->cc & 1U) != 0U && n->admin_q.active && !n->enable_left) ? 1U : 0U;
        if (((n->cc >> 14) & 3U) != 0U) csts |= (2U << 2); /* SHST = shutdown complete */
        *out_w = csts;
        return true;
    }
    case 0x0024ULL: *out_w = n->aqa; return true;
    case 0x0028ULL: *out_w = (uint32_t)(n->asq & 0xffffffffULL); return true;
    case 0x002cULL: *out_w = (uint32_t)(n->asq >> 32); return true;
    case 0x0030ULL: *out_w = (uint32_t)(n->acq & 0xffffffffULL); return true;
    case 0x0034ULL: *out_w = (uint32_t)(n->acq >> 32); return true;
    case 0x1200ULL: *out_w = (uint32_t)(n->iosq_bar & 0xffffffffULL); return true;
    case 0x1204ULL: *out_w = (uint32_t)(n->iosq_bar >> 32); return true;
    case 0x1208ULL: *out_w = (uint32_t)(n->iocq_bar & 0xffffffffULL); return true;
    case 0x120cULL: *out_w = (uint32_t)(n->iocq_bar >> 32); return true;
    case 0x1210ULL: *out_w = n->max_pend_cmds; return true;
    case 0x1300ULL: *out_w = ans_booted_locked(board) ? T8110_NVME_BOOT_MAGIC : 0U; return true;
    case 0x13e8ULL: *out_w = n->sart_pwr_ctrl; return true;
    case 0x24908ULL:
    case 0x2813cULL: *out_w = n->linear_sq_en; return true;
    case 0x28100ULL: *out_w = n->nvmmu_num; return true;
    case 0x28108ULL: *out_w = (uint32_t)(n->nvmmu_asq_tcb & 0xffffffffULL); return true;
    case 0x2810cULL: *out_w = (uint32_t)(n->nvmmu_asq_tcb >> 32); return true;
    case 0x28110ULL: *out_w = (uint32_t)(n->nvmmu_iosq_tcb & 0xffffffffULL); return true;
    case 0x28114ULL: *out_w = (uint32_t)(n->nvmmu_iosq_tcb >> 32); return true;
    case 0x28120ULL: *out_w = 0U; return true; /* TCB invalidation completes synchronously */
    default: {
        uint64_t v = 0ULL;
        (void)ans_nvme_aux_access_locked(n, VPHONE_T8110_ANS_NVME_BASE + off, false, &v);
        *out_w = (uint32_t)v;
        return true;
    }
    }
}

static bool ans_nvme_word_write_locked(vphone_t8110_board_t *board, uint64_t off, uint32_t val) {
    ans_nvme_state_t *n = &board->ans_nvme;
    if (n->timing.enabled) {
        /* This diagnostic serializes linear submissions, including admin
         * commands. A second doorbell cannot replace a pending command. */
        if (!ans_booted_locked(board) || off == 0x1000 || off == 0x1008) return false;
        if (n->enable_left || n->read_pending) {
            bool mask = off == 0x0c || off == 0x10;
            bool control = off == 0x14 && (!(val & 1U) || val == n->cc);
            if (!mask && !control) return false;
        }
        if ((off == 0x2490c || off == 0x24910) && !(n->cc & 1U)) return false;
    }
    switch (off) {
    case 0x000cULL:
        if ((val & 1U) != 0U) n->irq_masked = true;
        return true;
    case 0x0010ULL:
        if ((val & 1U) != 0U) n->irq_masked = false;
        return true;
    case 0x0014ULL: {
        n->cc = val;
        if ((val & 1U) == 0U) {
            memset(&n->admin_q, 0, sizeof(n->admin_q));
            memset(&n->io_q, 0, sizeof(n->io_q));
            n->active_tags = 0ULL;
            n->enable_left = n->read_left = 0;
            n->read_pending = false;
        } else if (!n->admin_q.active) {
            if (n->timing.enabled) {
                n->enable_left = n->timing.enable_steps;
                n->read_left = n->timing.first_read_steps;
            }
            uint32_t asq_depth = (n->aqa & 0xfffU) + 1U;
            uint32_t acq_depth = ((n->aqa >> 16) & 0xfffU) + 1U;
            if (asq_depth < 2U) asq_depth = 64U;
            if (acq_depth < 2U) acq_depth = 64U;
            memset(&n->admin_q, 0, sizeof(n->admin_q));
            n->admin_q.active = true;
            n->admin_q.irq_en = true;
            n->admin_q.sq_base = n->asq;
            n->admin_q.cq_base = n->acq;
            n->admin_q.tcb_base = n->nvmmu_asq_tcb;
            n->admin_q.sq_depth = asq_depth;
            n->admin_q.cq_depth = acq_depth;
            n->admin_q.cq_phase = 1U;
            if (n->trace) {
                fprintf(stderr, "[ANS-NVME] CC.EN=1 asq=0x%llx acq=0x%llx depth=%u/%u linear=%u mps=%u\n",
                        (unsigned long long)n->asq, (unsigned long long)n->acq,
                        asq_depth, acq_depth, n->linear_sq_en, (val >> 7) & 0xfU);
            }
        }
        return true;
    }
    case 0x0024ULL: n->aqa = val; return true;
    case 0x0028ULL: n->asq = (n->asq & 0xffffffff00000000ULL) | (uint64_t)val; return true;
    case 0x002cULL: n->asq = (n->asq & 0x00000000ffffffffULL) | ((uint64_t)val << 32); return true;
    case 0x0030ULL: n->acq = (n->acq & 0xffffffff00000000ULL) | (uint64_t)val; return true;
    case 0x0034ULL: n->acq = (n->acq & 0x00000000ffffffffULL) | ((uint64_t)val << 32); return true;
    case 0x1000ULL:
        ans_nvme_submit_ring_locked(board, true, val);
        return true;
    case 0x1004ULL:
        if (n->admin_q.active && val < n->admin_q.cq_depth) n->admin_q.cq_head = val;
        return true;
    case 0x1008ULL:
        ans_nvme_submit_ring_locked(board, false, val);
        return true;
    case 0x100cULL:
        if (n->io_q.active && val < n->io_q.cq_depth) n->io_q.cq_head = val;
        return true;
    case 0x1200ULL:
        n->iosq_bar = (n->iosq_bar & 0xffffffff00000000ULL) | (uint64_t)val;
        if (n->iosq_bar != 0ULL && n->iocq_bar != 0ULL) {
            n->io_q.sq_base = n->iosq_bar;
            if (!n->io_q.active) {
                n->io_q.active = true;
                n->io_q.irq_en = true;
                n->io_q.cq_phase = 1U;
            }
        }
        return true;
    case 0x1204ULL:
        n->iosq_bar = (n->iosq_bar & 0x00000000ffffffffULL) | ((uint64_t)val << 32);
        n->io_q.sq_base = n->iosq_bar;
        if (n->trace) fprintf(stderr, "[ANS-NVME] IOSQ_BAR=0x%llx\n", (unsigned long long)n->iosq_bar);
        return true;
    case 0x1208ULL:
        n->iocq_bar = (n->iocq_bar & 0xffffffff00000000ULL) | (uint64_t)val;
        return true;
    case 0x120cULL:
        n->iocq_bar = (n->iocq_bar & 0x00000000ffffffffULL) | ((uint64_t)val << 32);
        n->io_q.cq_base = n->iocq_bar;
        if (n->iosq_bar != 0ULL && n->iocq_bar != 0ULL && !n->io_q.active) {
            n->io_q.active = true;
            n->io_q.irq_en = true;
            n->io_q.sq_base = n->iosq_bar;
            n->io_q.cq_phase = 1U;
            if (n->io_q.sq_depth == 0U) n->io_q.sq_depth = 65U;
            if (n->io_q.cq_depth == 0U) n->io_q.cq_depth = 65U;
        }
        if (n->trace) fprintf(stderr, "[ANS-NVME] IOCQ_BAR=0x%llx\n", (unsigned long long)n->iocq_bar);
        return true;
    case 0x1210ULL: {
        n->max_pend_cmds = val;
        uint32_t iosq_d = (val & 0xffffU) + 1U;
        uint32_t iocq_d = ((val >> 16) & 0xffffU) + 1U;
        if (iosq_d >= 2U) n->io_q.sq_depth = iosq_d;
        if (iocq_d >= 2U) n->io_q.cq_depth = iocq_d;
        if (n->trace) fprintf(stderr, "[ANS-NVME] IOQA=0x%x (sq=%u cq=%u)\n", val, iosq_d, iocq_d);
        return true;
    }
    case 0x13e8ULL: n->sart_pwr_ctrl = val; return true;
    case 0x24908ULL:
    case 0x2813cULL:
        n->linear_sq_en = val;
        if (n->trace) fprintf(stderr, "[ANS-NVME] LINEAR_SQ(0x%llx)=0x%x\n", (unsigned long long)off, val);
        return true;
    case 0x2490cULL:
        if (n->trace) fprintf(stderr, "[ANS-NVME] LINEAR_ADMIN_DB tag=%u\n", val);
        return ans_nvme_submit_linear_locked(board, true, val) || !n->timing.enabled;
    case 0x24910ULL:
        if (n->trace) fprintf(stderr, "[ANS-NVME] LINEAR_IO_DB tag=%u\n", val);
        return ans_nvme_submit_linear_locked(board, false, val) || !n->timing.enabled;
    case 0x28100ULL: n->nvmmu_num = val; return true;
    case 0x28108ULL: n->nvmmu_asq_tcb = (n->nvmmu_asq_tcb & 0xffffffff00000000ULL) | (uint64_t)val; return true;
    case 0x2810cULL:
        n->nvmmu_asq_tcb = (n->nvmmu_asq_tcb & 0x00000000ffffffffULL) | ((uint64_t)val << 32);
        n->admin_q.tcb_base = n->nvmmu_asq_tcb;
        if (n->trace) fprintf(stderr, "[ANS-NVME] NVMMU_ASQ_TCB=0x%llx\n", (unsigned long long)n->nvmmu_asq_tcb);
        return true;
    case 0x28110ULL: n->nvmmu_iosq_tcb = (n->nvmmu_iosq_tcb & 0xffffffff00000000ULL) | (uint64_t)val; return true;
    case 0x28114ULL:
        n->nvmmu_iosq_tcb = (n->nvmmu_iosq_tcb & 0x00000000ffffffffULL) | ((uint64_t)val << 32);
        n->io_q.tcb_base = n->nvmmu_iosq_tcb;
        if (n->trace) fprintf(stderr, "[ANS-NVME] NVMMU_IOSQ_TCB=0x%llx\n", (unsigned long long)n->nvmmu_iosq_tcb);
        return true;
    case 0x28118ULL:
        if (val < T8110_NVME_MAX_TAGS) n->active_tags &= ~(1ULL << val);
        return true;
    default: {
        uint64_t v = (uint64_t)val;
        if (n->trace) {
            fprintf(stderr, "[ANS-NVME] aux W off=0x%llx val=0x%x\n", (unsigned long long)off, val);
        }
        return ans_nvme_aux_access_locked(n, VPHONE_T8110_ANS_NVME_BASE + off, true, &v);
    }
    }
}

static bool ans_nvme_access_locked(vphone_t8110_board_t *board, uint64_t ipa, uint32_t width,
                                   bool is_write, uint64_t *inout_val,
                                   bool *out_irq_changed, bool *out_next_irq) {
    if (out_irq_changed) *out_irq_changed = false;
    if ((width != 4U && width != 8U) || (ipa & ((uint64_t)width - 1ULL)) != 0ULL) return false;

    ans_nvme_state_t *n = &board->ans_nvme;
    if (ipa >= VPHONE_T8110_ANS_NVME_BASE && ipa + width <= VPHONE_T8110_ANS_NVME_BASE + VPHONE_T8110_ANS_NVME_SIZE) {
        uint64_t off = ipa - VPHONE_T8110_ANS_NVME_BASE;
        if (is_write) {
            if (width == 4U) {
                if (!ans_nvme_word_write_locked(board, off, (uint32_t)(*inout_val))) return false;
            } else {
                if (!ans_nvme_word_write_locked(board, off, (uint32_t)(*inout_val & 0xffffffffULL)) ||
                    !ans_nvme_word_write_locked(board, off + 4ULL, (uint32_t)((*inout_val) >> 32))) return false;
            }
            bool next_irq = ans_nvme_irq_pending_locked(n);
            if (next_irq != n->irq_level) {
                n->irq_level = next_irq;
                if (out_irq_changed) *out_irq_changed = true;
                if (out_next_irq) *out_next_irq = next_irq;
            }
            return true;
        }
        if (width == 4U) {
            uint32_t w = 0U;
            if (!ans_nvme_word_read_locked(board, off, &w)) return false;
            *inout_val = (uint64_t)w;
        } else {
            uint32_t lo = 0U, hi = 0U;
            if (!ans_nvme_word_read_locked(board, off, &lo) ||
                !ans_nvme_word_read_locked(board, off + 4ULL, &hi)) return false;
            *inout_val = (uint64_t)lo | ((uint64_t)hi << 32);
        }
        return true;
    }

    /* Grounded ANS auxiliary register windows (ans reg[5], reg[6], reg[13]). */
    return ans_nvme_aux_access_locked(n, ipa, is_write, inout_val);
}

static void ans_disk_close_locked(ans_nvme_state_t *n) {
    if (n->disk_fd >= 0) {
        close(n->disk_fd);
        n->disk_fd = -1;
    }
    if (n->disk_mem) {
        free(n->disk_mem);
        n->disk_mem = NULL;
    }
    n->disk_size = 0ULL;
    n->disk_readonly = false;
}

static bool find_media_window(uint64_t ipa, uint32_t width, uint64_t *out_off) {
    /* Grounded D16AP media/codec windows disjoint from DART_GENERIC & PMGR bridges. */
    static const struct { uint64_t base; uint64_t size; } k_media_wins[] = {
        { 0x22b000000ULL,            0x03000000ULL },            /* /arm-io/isp upper (dart-isp classified earlier) */
        { VPHONE_T8110_SCALER0_BASE, VPHONE_T8110_SCALER0_SIZE }, /* /arm-io/scaler0 reg[0] */
        { 0x263204000ULL,            0x000004000ULL },            /* /arm-io/scaler0 reg[2] */
        { 0x263210000ULL,            0x000004000ULL },            /* /arm-io/scaler0 reg[1] */
        { VPHONE_T8110_JPEG0_BASE,   VPHONE_T8110_JPEG_SIZE },    /* /arm-io/jpeg0 */
        { VPHONE_T8110_JPEG1_BASE,   VPHONE_T8110_JPEG_SIZE },    /* /arm-io/jpeg1 */
        { 0x267050000ULL,            0x000008000ULL },            /* /arm-io/ave reg[2] */
        { 0x267100000ULL,            0x00045c000ULL },            /* /arm-io/ave reg[0] */
        { 0x267800000ULL,            0x000800000ULL },            /* /arm-io/ave reg[1] */
        { VPHONE_T8110_AVD_BASE,     VPHONE_T8110_AVD_SIZE },     /* /arm-io/avd upper (dart-avd classified earlier) */
        { VPHONE_T8110_APR_BASE,     VPHONE_T8110_APR_SIZE },     /* /arm-io/apr */
    };
    for (size_t i = 0U; i < sizeof(k_media_wins) / sizeof(k_media_wins[0]); i++) {
        if (range_contains(k_media_wins[i].base, k_media_wins[i].size, ipa, width, out_off)) return true;
    }
    return false;
}

/* ==================== MMIO Classification (Explicit Non-Shadowing Map) ==================== */

vphone_t8110_mmio_target_t vphone_t8110_board_classify_mmio(uint64_t ipa, uint32_t width, uint64_t *out_offset) {
    /* Verify the 4 disjoint sub-apertures inside the 64 MiB sgx[0] super-aperture FIRST
     * without ever installing a blanket handler for [0x204000000, 0x208000000). */
    if (range_contains(VPHONE_T8110_SGX_CORE_BASE, VPHONE_T8110_SGX_CORE_SIZE, ipa, width, out_offset))
        return VPHONE_T8110_MMIO_SGX_CORE;
    if (range_contains(VPHONE_T8110_SGX_FENDER_BASE, VPHONE_T8110_SGX_FENDER_SIZE, ipa, width, out_offset))
        return VPHONE_T8110_MMIO_SGX_FENDER;
    if (range_contains(VPHONE_T8110_GFX_ASC1_BASE, VPHONE_T8110_GFX_ASC1_SIZE, ipa, width, out_offset))
        return VPHONE_T8110_MMIO_GFX_ASC1;
    if (range_contains(VPHONE_T8110_GFX_ASC0_BASE, VPHONE_T8110_GFX_ASC0_SIZE, ipa, width, out_offset))
        return VPHONE_T8110_MMIO_GFX_ASC0;

    if (find_cpu_dbg_window(ipa, width, NULL, out_offset))
        return VPHONE_T8110_MMIO_CPU_DBG;
    if (find_cpu_impl_window(ipa, width, NULL, out_offset))
        return VPHONE_T8110_MMIO_CPU_IMPL;
    if (find_cpm_impl_window(ipa, width, NULL, out_offset))
        return VPHONE_T8110_MMIO_CPM_IMPL;

    if (range_contains(VPHONE_T8110_AIC_BASE, VPHONE_T8110_AIC_SIZE, ipa, width, out_offset))
        return VPHONE_T8110_MMIO_AIC;
    if (range_contains(VPHONE_T8110_UART0_BASE, VPHONE_T8110_UART0_SIZE, ipa, width, out_offset))
        return VPHONE_T8110_MMIO_UART0;

    /* Classify specific sub-windows inside NUB PMGR's 0x23d280000..0x23d2fc000 range BEFORE PMGR
     * so PMGR never shadows AON_TIMER (0x23d2a8000), WDT (0x23d2b0000+), or AES_DISABLE (0x23d2dc000). */
    if (is_wdt_window(ipa, width, out_offset))
        return VPHONE_T8110_MMIO_WDT;
    if (range_contains(VPHONE_T8110_AON_TIMER_BASE, VPHONE_T8110_AON_TIMER_SIZE, ipa, width, out_offset))
        return VPHONE_T8110_MMIO_AON_TIMER;
    if (range_contains(VPHONE_T8110_AES_BASE, VPHONE_T8110_AES_SIZE, ipa, width, out_offset) ||
        range_contains(VPHONE_T8110_AES_DISABLE_BASE, VPHONE_T8110_AES_DISABLE_SIZE, ipa, width, out_offset))
        return VPHONE_T8110_MMIO_AES;

    if (range_contains(VPHONE_T8110_PMGR_BASE, VPHONE_T8110_PMGR_SIZE, ipa, width, out_offset) ||
        range_contains(VPHONE_T8110_PMGR_NUB_BASE, VPHONE_T8110_PMGR_NUB_SIZE, ipa, width, out_offset) ||
        range_contains(VPHONE_T8110_PMGR_WIN2_BASE, VPHONE_T8110_PMGR_WIN2_SIZE, ipa, width, out_offset) ||
        range_contains(VPHONE_T8110_PMGR_WIN3_BASE, VPHONE_T8110_PMGR_WIN3_SIZE, ipa, width, out_offset) ||
        range_contains(VPHONE_T8110_PMGR_MISC_BASE, VPHONE_T8110_PMGR_MISC_SIZE, ipa, width, out_offset) ||
        range_contains(VPHONE_T8110_PMGR_WIN27_BASE, VPHONE_T8110_PMGR_WIN27_SIZE, ipa, width, out_offset) ||
        range_contains(VPHONE_T8110_PMGR_PTD_BASE, VPHONE_T8110_PMGR_PTD_SIZE, ipa, width, out_offset) ||
        range_contains(VPHONE_T8110_PMGR_ECPM_CTL_BASE, VPHONE_T8110_PMGR_CPM_CTL_SIZE, ipa, width, out_offset) ||
        range_contains(VPHONE_T8110_PMGR_PCPM_CTL_BASE, VPHONE_T8110_PMGR_CPM_CTL_SIZE, ipa, width, out_offset) ||
        range_contains(VPHONE_T8110_PMGR_ECPM_DVFS_BASE, VPHONE_T8110_PMGR_DVFS_SIZE, ipa, width, out_offset) ||
        range_contains(VPHONE_T8110_PMGR_PCPM_DVFS_BASE, VPHONE_T8110_PMGR_DVFS_SIZE, ipa, width, out_offset) ||
        range_contains(VPHONE_T8110_PMGR_BRIDGE0_BASE, VPHONE_T8110_PMGR_BRIDGE0_SIZE, ipa, width, out_offset) ||
        range_contains(VPHONE_T8110_PMGR_ISP_BRG_BASE, VPHONE_T8110_PMGR_ISP_BRG_SIZE, ipa, width, out_offset) ||
        range_contains(VPHONE_T8110_PMGR_DISP_BRG_BASE, VPHONE_T8110_PMGR_DISP_BRG_SIZE, ipa, width, out_offset) ||
        is_pmgr_extra_bridge(ipa, width, out_offset))
        return VPHONE_T8110_MMIO_PMGR;

    if (range_contains(VPHONE_T8110_DART_DCP_BASE, VPHONE_T8110_DART_DCP_SIZE, ipa, width, out_offset))
        return VPHONE_T8110_MMIO_DART_DCP;
    if (range_contains(VPHONE_T8110_DART_DISP0_0_BASE, VPHONE_T8110_DART_DISP0_0_SIZE, ipa, width, out_offset))
        return VPHONE_T8110_MMIO_DART_DISP0_0;
    if (range_contains(VPHONE_T8110_DART_DISP0_1_BASE, VPHONE_T8110_DART_DISP0_1_SIZE, ipa, width, out_offset))
        return VPHONE_T8110_MMIO_DART_DISP0_1;
    if (find_generic_dart(ipa, width, NULL, out_offset))
        return VPHONE_T8110_MMIO_DART_GENERIC;

    if (range_contains(VPHONE_T8110_DCP0_BASE, VPHONE_T8110_DCP0_SIZE, ipa, width, out_offset))
        return VPHONE_T8110_MMIO_DCP0;
    if (range_contains(VPHONE_T8110_DCP1_BASE, VPHONE_T8110_DCP1_SIZE, ipa, width, out_offset))
        return VPHONE_T8110_MMIO_DCP1;
    if (range_contains(VPHONE_T8110_DISP0_BASE, VPHONE_T8110_DISP0_SIZE, ipa, width, out_offset))
        return VPHONE_T8110_MMIO_DISP0;
    if (range_contains(VPHONE_T8110_MCC_LOW_BASE, VPHONE_T8110_MCC_LOW_SIZE, ipa, width, out_offset) ||
        range_contains(VPHONE_T8110_MCC_BCAST_BASE, VPHONE_T8110_MCC_BCAST_SIZE, ipa, width, out_offset))
        return VPHONE_T8110_MMIO_MCC;
    if (range_contains(VPHONE_T8110_SMC0_BASE, VPHONE_T8110_SMC0_SIZE, ipa, width, out_offset))
        return VPHONE_T8110_MMIO_SMC0;
    if (find_gpio_bank(ipa, width, NULL, out_offset))
        return VPHONE_T8110_MMIO_GPIO;
    if (find_spmi_window(ipa, width, NULL, NULL, out_offset))
        return VPHONE_T8110_MMIO_SPMI;
    if (find_dock_mtp_window(ipa, width, NULL, out_offset))
        return VPHONE_T8110_MMIO_DOCK_MTP;
    if (range_contains(VPHONE_T8110_DWI_BASE, VPHONE_T8110_DWI_SIZE, ipa, width, out_offset))
        return VPHONE_T8110_MMIO_DWI;
    if (range_contains(VPHONE_T8110_MCA_BASE, VPHONE_T8110_MCA_SIZE, ipa, width, out_offset) ||
        range_contains(VPHONE_T8110_MCA_DMA_BASE, VPHONE_T8110_MCA_DMA_SIZE, ipa, width, out_offset) ||
        range_contains(VPHONE_T8110_MCA_SW_BASE, VPHONE_T8110_MCA_SW_SIZE, ipa, width, out_offset))
        return VPHONE_T8110_MMIO_MCA;
    if (range_contains(VPHONE_T8110_SPI3_BASE, VPHONE_T8110_SPI3_SIZE, ipa, width, out_offset))
        return VPHONE_T8110_MMIO_SPI;
    if (find_i2c_window(ipa, width, NULL, out_offset))
        return VPHONE_T8110_MMIO_I2C;
    if (range_contains(VPHONE_T8110_SEP0_BASE, VPHONE_T8110_SEP0_SIZE, ipa, width, out_offset) ||
        range_contains(VPHONE_T8110_SEP1_BASE, VPHONE_T8110_SEP1_SIZE, ipa, width, out_offset))
        return VPHONE_T8110_MMIO_SEP;
    if (find_apcie_window(ipa, width, NULL, out_offset))
        return VPHONE_T8110_MMIO_APCIE;
    if (range_contains(VPHONE_T8110_ATC_PHY_BASE, VPHONE_T8110_ATC_PHY_SIZE, ipa, width, out_offset))
        return VPHONE_T8110_MMIO_ATC_PHY;
    if (range_contains(VPHONE_T8110_USB_DRD_BASE, VPHONE_T8110_USB_DRD_SIZE, ipa, width, out_offset))
        return VPHONE_T8110_MMIO_USB_DRD;
    if (find_media_window(ipa, width, out_offset))
        return VPHONE_T8110_MMIO_MEDIA;
    if (range_contains(VPHONE_T8110_ANS_ASC0_BASE, VPHONE_T8110_ANS_ASC0_SIZE, ipa, width, out_offset))
        return VPHONE_T8110_MMIO_ANS_ASC0;
    if (range_contains(VPHONE_T8110_ANS_ASC1_BASE, VPHONE_T8110_ANS_ASC1_SIZE, ipa, width, out_offset))
        return VPHONE_T8110_MMIO_ANS_ASC1;
    if (range_contains(VPHONE_T8110_SART_ANS_BASE, VPHONE_T8110_SART_ANS_SIZE, ipa, width, out_offset))
        return VPHONE_T8110_MMIO_SART_ANS;
    if (range_contains(VPHONE_T8110_ANS_NVME_BASE, VPHONE_T8110_ANS_NVME_SIZE, ipa, width, out_offset) ||
        range_contains(VPHONE_T8110_ANS_AUX0_BASE, VPHONE_T8110_ANS_AUX0_SIZE, ipa, width, out_offset) ||
        range_contains(VPHONE_T8110_ANS_AUX1_BASE, VPHONE_T8110_ANS_AUX1_SIZE, ipa, width, out_offset) ||
        range_contains(VPHONE_T8110_ANS_AUX2_BASE, VPHONE_T8110_ANS_AUX2_SIZE, ipa, width, out_offset))
        return VPHONE_T8110_MMIO_ANS_NVME;

    return VPHONE_T8110_MMIO_NONE;
}

/* ==================== Lifecycle ==================== */

static void ans_reset_controller_locked(ans_nvme_state_t *n) {
    memset(n, 0, offsetof(ans_nvme_state_t, nvram_ns));
    if (n->timing.enabled) n->boot_left = n->timing.boot_steps;
}

static void ans_cold_reset_locked(vphone_t8110_board_t *board) {
    /* Recreate the prebooted transport without detaching either namespace
     * or restarting the board's cumulative command counters. */
    ans_nvme_state_t *n = &board->ans_nvme;
    ans_reset_controller_locked(n);
    sart3_init_locked(&board->sart_ans, n->trace);
    asc_rtkit_init_locked(&board->ans_asc, 0x1U /* ep 0x20 = ANS2Endpoint1 */, true, n->trace);
}

vphone_t8110_board_t *vphone_t8110_board_create(const vphone_t8110_board_config_t *cfg, char *err_buf, size_t err_cap) {
    vphone_t8110_board_config_t def = {0};
    if (!cfg) cfg = &def;

    const uint64_t dram_base = cfg->dram_base ? cfg->dram_base : VPHONE_T8110_DRAM_BASE;
    const uint64_t dram_size = cfg->dram_size ? cfg->dram_size : (64ULL << 20);
    const uint32_t disp_w = cfg->display_width ? cfg->display_width : VPHONE_T8110_CANVAS_WIDTH;
    const uint32_t disp_h = cfg->display_height ? cfg->display_height : VPHONE_T8110_CANVAS_HEIGHT;

    vphone_t8110_board_t *b = calloc(1, sizeof(*b));
    if (!b) {
        board_set_err(err_buf, err_cap, "out of memory allocating vphone_t8110_board_t");
        return NULL;
    }
    pthread_mutex_init(&b->lock, NULL);
    pthread_mutex_init(&b->sysreg_lock, NULL);
    b->ap_sysregs_hook_handle = -1;
    vphone_t8110_ap_sysregs_profile_t ap_prof = vphone_t8110_ap_sysregs_profile_full();
    vphone_t8110_ap_sysregs_init(&b->ap_sysregs, &ap_prof);

    vphone_t8110_aic2_init(&b->aic, cfg->irq_wake_cb, cfg->irq_wake_ctx);
    vphone_t8110_uart_init(&b->uart, board_uart_irq_cb, b, cfg->uart_tx_cb, cfg->uart_tx_ctx);

    b->dart[VPHONE_T8110_DART_BANK_DCP].stream_count = 16U;
    b->dart[VPHONE_T8110_DART_BANK_DCP].strict_display_mode = true;
    b->dart[VPHONE_T8110_DART_BANK_DISP0_0].stream_count = 16U;
    b->dart[VPHONE_T8110_DART_BANK_DISP0_0].strict_display_mode = true;
    b->dart[VPHONE_T8110_DART_BANK_DISP0_1].stream_count = 16U;
    b->dart[VPHONE_T8110_DART_BANK_DISP0_1].strict_display_mode = true;
    for (uint32_t i = 0U; i < T8110_GENERIC_DART_TOTAL; i++) {
        b->generic_dart[i].stream_count = T8110_DART_MAX_STREAMS;
        b->generic_dart[i].strict_display_mode = false;
        uint64_t base = (i < T8110_GENERIC_DART_COUNT) ? k_d16ap_generic_dart_bases[i] : T8110_GENERIC_DART_EXTRA_BASE;
        /* Mark the 6 D16AP DART instances that own a DAPF window in DeviceTree.d16ap. */
        if (base == 0x24a808000ULL || base == 0x23b300000ULL || base == 0x24e808000ULL ||
            base == 0x22c4a8000ULL || base == 0x267040000ULL || base == 0x26b800000ULL) {
            b->generic_dart[i].apf_slices = 16U;
        }
        /* Mark the 6 paired DAPF filter windows in DeviceTree.d16ap. */
        if (base == 0x24a80c000ULL || base == 0x23b304000ULL || base == 0x24e80c000ULL ||
            base == 0x22c4ac000ULL || base == 0x267044000ULL || base == 0x26b804000ULL) {
            b->generic_dart[i].is_dapf = true;
        }
    }
    b->gfx_epoch = 1ULL;
    b->dcp_epoch = 1ULL;
    b->display_epoch = 1ULL;
    b->cpu_start_cb = cfg->cpu_start_cb;
    b->cpu_start_ctx = cfg->cpu_start_ctx;
    b->pmgr_cores_released_mask = 1U; /* CPU 0 boots cold */
    vphone_t8110_ap_sysregs_set_wake_cb(&b->ap_sysregs, cfg->irq_wake_cb, cfg->irq_wake_ctx);

    b->ans_nvme.disk_fd = -1;
    b->ans_nvme.timing = cfg->ans_timing;
    b->ans_nvme.trace = (getenv("VPHONE_T8110_TRACE_ANS") != NULL);
    ans_cold_reset_locked(b);
    if (cfg->ans_disk_path && cfg->ans_disk_path[0]) {
        if (!vphone_t8110_board_attach_ans_disk_file(b, cfg->ans_disk_path, cfg->ans_disk_readonly, err_buf, err_cap)) {
            vphone_t8110_board_destroy(b);
            return NULL;
        }
    } else {
        /* Default 4 MiB in-memory GPT disk (4 KiB sectors, Apple_APFS partition 1). */
        (void)vphone_t8110_board_attach_default_gpt_disk(b, 4U * 1024U * 1024U);
    }

    if (MACH_PORT_VALID(cfg->existing_ram_entry)) {
        b->ram = vphone_t8110_ram_wrap(cfg->existing_ram_entry, cfg->existing_ram_ptr,
                                       dram_base, dram_size, err_buf, err_cap);
    } else {
        b->ram = vphone_t8110_ram_create(dram_base, dram_size, err_buf, err_cap);
    }
    if (!b->ram) {
        vphone_t8110_board_destroy(b);
        return NULL;
    }

    if (cfg->display_sink) {
        b->display_sink = vphone_display_sink_retain(cfg->display_sink);
        b->owns_display_sink = false;
    } else {
        b->display_sink = cfg->headless_cpu_sink
            ? vphone_display_sink_create_headless_cpu(disp_w, disp_h)
            : vphone_display_sink_create(disp_w, disp_h);
        b->owns_display_sink = true;
    }
    if (!b->display_sink) {
        board_set_err(err_buf, err_cap, "failed to create vphone_display_sink_t for T8110 board");
        vphone_t8110_board_destroy(b);
        return NULL;
    }
    b->display_epoch = vphone_display_sink_epoch(b->display_sink);
    if (b->display_epoch == 0ULL) b->display_epoch = 1ULL;

    if (cfg->enable_ap_sysregs) {
        if (vphone_t8110_board_enable_ap_sysregs(b, NULL) < 0) {
            board_set_err(err_buf, err_cap, "failed to install D16AP AP sysreg hook");
            vphone_t8110_board_destroy(b);
            return NULL;
        }
    }

    if (cfg->spawn_workers) {
        if (vphone_t8110_board_spawn_workers(b, cfg->worker_exe, cfg->fw_dir, cfg->gfx_member, err_buf, err_cap) != 0) {
            vphone_t8110_board_destroy(b);
            return NULL;
        }
    }
    return b;
}

int vphone_t8110_board_spawn_workers(vphone_t8110_board_t *board,
                                     const char *worker_exe_or_null,
                                     const char *fw_dir_or_null,
                                     const char *gfx_member_or_null,
                                     char *err_buf, size_t err_cap) {
    if (!board || !board->ram) {
        board_set_err(err_buf, err_cap, "invalid T8110 board");
        return -EINVAL;
    }
    pthread_mutex_lock(&board->lock);
    if (board->gfx_worker || board->dcp_worker) {
        pthread_mutex_unlock(&board->lock);
        board_set_err(err_buf, err_cap, "T8110 workers already spawned");
        return -EALREADY;
    }
    vphone_t8110_ram_t *ram = board->ram;
    pthread_mutex_unlock(&board->lock);

    const char *member = (gfx_member_or_null && gfx_member_or_null[0]) ? gfx_member_or_null : "a000";
    vphone_t8110_coproc_t *gfx = vphone_t8110_coproc_spawn(
        worker_exe_or_null, VPHONE_T8110_WORKER_GFX, ram, fw_dir_or_null, member, err_buf, err_cap);
    if (!gfx) return -EIO;

    vphone_t8110_coproc_t *dcp = vphone_t8110_coproc_spawn(
        worker_exe_or_null, VPHONE_T8110_WORKER_DCP, ram, fw_dir_or_null, "dcp", err_buf, err_cap);
    if (!dcp) {
        vphone_t8110_coproc_destroy(gfx);
        return -EIO;
    }

    pthread_mutex_lock(&board->lock);
    board->gfx_worker = gfx;
    board->dcp_worker = dcp;
    board->gfx_epoch = vphone_t8110_coproc_epoch(gfx);
    board->dcp_epoch = vphone_t8110_coproc_epoch(dcp);
    pthread_mutex_unlock(&board->lock);
    return 0;
}

int vphone_t8110_board_pause(vphone_t8110_board_t *board) {
    if (!board) return -EINVAL;
    pthread_mutex_lock(&board->lock);
    board->paused = true;
    pthread_mutex_unlock(&board->lock);
    return 0;
}

int vphone_t8110_board_resume(vphone_t8110_board_t *board) {
    if (!board) return -EINVAL;
    pthread_mutex_lock(&board->lock);
    board->paused = false;
    pthread_mutex_unlock(&board->lock);
    if (vphone_t8110_aic2_is_pending(&board->aic)) {
        pthread_mutex_lock(&board->aic.lock);
        vphone_t8110_irq_wake_fn cb = board->aic.wake_cb;
        void *ctx = board->aic.wake_ctx;
        pthread_mutex_unlock(&board->aic.lock);
        if (cb) cb(ctx);
    }
    return 0;
}

int vphone_t8110_board_cold_reset(vphone_t8110_board_t *board, uint64_t *out_new_epoch) {
    if (!board) return -EINVAL;

    pthread_mutex_lock(&board->lock);
    uint64_t next_epoch = board->display_epoch + 1ULL;
    if (next_epoch == 0ULL) next_epoch = 1ULL;

    uint32_t gfx_irqs = 0U, dcp_irqs = 0U;
    if (board->gfx_worker) {
        uint64_t gep = 0ULL;
        int rc = vphone_t8110_coproc_cold_reset(board->gfx_worker, &gep);
        if (rc != 0) {
            pthread_mutex_unlock(&board->lock);
            return rc;
        }
        if (gep > next_epoch) next_epoch = gep;
        gfx_irqs = vphone_t8110_coproc_irq_levels(board->gfx_worker);
    }
    if (board->dcp_worker) {
        uint64_t dep = 0ULL;
        int rc = vphone_t8110_coproc_cold_reset(board->dcp_worker, &dep);
        if (rc != 0) {
            pthread_mutex_unlock(&board->lock);
            return rc;
        }
        if (dep > next_epoch) next_epoch = dep;
        dcp_irqs = vphone_t8110_coproc_irq_levels(board->dcp_worker);
    }

    if (board->display_sink) {
        if (!vphone_display_sink_reset_to_epoch(board->display_sink, next_epoch, false)) {
            uint64_t sink_ep = vphone_display_sink_advance_epoch(board->display_sink, false);
            if (sink_ep > next_epoch) next_epoch = sink_ep;
        }
    }

    board->gfx_epoch = next_epoch;
    board->dcp_epoch = next_epoch;
    board->display_epoch = next_epoch;
    board->cold_resets++;
    board->gfx_local_cpu_ctrl = 0U;
    board->dcp_local_cpu_ctrl = 0U;
    ans_cold_reset_locked(board);
    const uint32_t ans_irqs = board->ans_asc.irq_levels;
    pthread_mutex_unlock(&board->lock);

    board_apply_asc_irqs(board, k_gfx_asc_irqs, gfx_irqs);
    board_apply_asc_irqs(board, k_dcp_asc_irqs, dcp_irqs);
    board_apply_asc_irqs(board, k_ans_asc_irqs, ans_irqs);
    (void)vphone_t8110_aic2_set_line(&board->aic, VPHONE_T8110_IRQ_ANS_NVME, false);

    if (out_new_epoch) *out_new_epoch = next_epoch;
    return 0;
}

void vphone_t8110_board_destroy(vphone_t8110_board_t *board) {
    if (!board) return;
    if (board->gfx_worker) {
        (void)vphone_t8110_coproc_shutdown(board->gfx_worker);
        vphone_t8110_coproc_destroy(board->gfx_worker);
        board->gfx_worker = NULL;
    }
    if (board->dcp_worker) {
        (void)vphone_t8110_coproc_shutdown(board->dcp_worker);
        vphone_t8110_coproc_destroy(board->dcp_worker);
        board->dcp_worker = NULL;
    }
    if (board->display_sink) {
        if (board->owns_display_sink) {
            vphone_display_sink_destroy(board->display_sink);
        } else {
            vphone_display_sink_release(board->display_sink);
        }
        board->display_sink = NULL;
    }
    if (board->ram) {
        vphone_t8110_ram_destroy(board->ram);
        board->ram = NULL;
    }
    ans_disk_close_locked(&board->ans_nvme);
    vphone_t8110_uart_destroy(&board->uart);
    vphone_t8110_aic2_destroy(&board->aic);
    vphone_t8110_ap_sysregs_destroy(&board->ap_sysregs);
    pthread_mutex_destroy(&board->sysreg_lock);
    pthread_mutex_destroy(&board->lock);
    free(board);
}

/* ==================== Accessors ==================== */

vphone_t8110_aic2_t   *vphone_t8110_board_aic2(vphone_t8110_board_t *board)         { return board ? &board->aic : NULL; }
vphone_t8110_uart_t   *vphone_t8110_board_uart(vphone_t8110_board_t *board)         { return board ? &board->uart : NULL; }
vphone_t8110_ram_t    *vphone_t8110_board_ram(vphone_t8110_board_t *board)          { return board ? board->ram : NULL; }
vphone_display_sink_t *vphone_t8110_board_display_sink(vphone_t8110_board_t *board) { return board ? board->display_sink : NULL; }
vphone_t8110_coproc_t *vphone_t8110_board_gfx_worker(vphone_t8110_board_t *board)   { return board ? board->gfx_worker : NULL; }
vphone_t8110_coproc_t *vphone_t8110_board_dcp_worker(vphone_t8110_board_t *board)   { return board ? board->dcp_worker : NULL; }

uint64_t vphone_t8110_board_display_epoch(const vphone_t8110_board_t *board) {
    if (!board) return 0ULL;
    return board->display_epoch;
}

bool vphone_t8110_board_irq_pending(const vphone_t8110_board_t *board) {
    if (!board) return false;
    return vphone_t8110_aic2_is_pending(&board->aic);
}

void vphone_t8110_board_get_stats(vphone_t8110_board_t *board, vphone_t8110_board_stats_t *out_stats) {
    if (!board || !out_stats) return;
    memset(out_stats, 0, sizeof(*out_stats));
    pthread_mutex_lock(&board->lock);
    out_stats->mmio_reads = atomic_load_explicit(&board->mmio_reads, memory_order_relaxed);
    out_stats->mmio_writes = atomic_load_explicit(&board->mmio_writes, memory_order_relaxed);
    out_stats->unhandled_mmio = atomic_load_explicit(&board->unhandled_mmio, memory_order_relaxed);
    out_stats->last_unhandled_ipa = atomic_load_explicit(&board->last_unhandled_ipa, memory_order_relaxed);
    out_stats->gfx_epoch = board->gfx_epoch;
    out_stats->dcp_epoch = board->dcp_epoch;
    out_stats->display_epoch = board->display_epoch;
    out_stats->cold_resets = board->cold_resets;
    out_stats->scanouts_presented = board->scanouts_presented;
    out_stats->scanouts_rejected = board->scanouts_rejected;
    out_stats->paused = board->paused;
    out_stats->gfx_pmgr_active = pmgr_path_active_locked(board, PMGR_IDX_GFX);
    out_stats->dcp_pmgr_active = pmgr_path_active_locked(board, PMGR_IDX_DISP0_CPU0);
    out_stats->ans_nvme_cmds = board->ans_nvme.cmds_total;
    out_stats->ans_nvme_reads = board->ans_nvme.reads_total;
    out_stats->ans_nvme_writes = board->ans_nvme.writes_total;
    out_stats->ans_file_read_bytes = board->ans_nvme.file_read_bytes;
    out_stats->ans_rtkit_ready = (board->ans_asc.rtk_phase >= 3U);
    out_stats->ans_rtkit_version = board->ans_asc.rtk_version;
    out_stats->ans_iop_power = board->ans_asc.iop_pwr;
    out_stats->ans_ap_power = board->ans_asc.ap_pwr;
    out_stats->ans_endpoint1_started = (board->ans_asc.started_eps & (1ULL << 0x20)) != 0;
    pthread_mutex_unlock(&board->lock);

    pthread_mutex_lock(&board->aic.lock);
    out_stats->aic_events = board->aic.events_claimed;
    pthread_mutex_unlock(&board->aic.lock);

    pthread_mutex_lock(&board->uart.lock);
    out_stats->uart_tx_bytes = board->uart.tx_total;
    pthread_mutex_unlock(&board->uart.lock);

    out_stats->sysreg_traps_total = atomic_load_explicit(&board->sysreg_traps_total, memory_order_relaxed);
    out_stats->sysreg_traps_handled = atomic_load_explicit(&board->sysreg_traps_handled, memory_order_relaxed);
    out_stats->sysreg_traps_unhandled = atomic_load_explicit(&board->sysreg_traps_unhandled, memory_order_relaxed);
}

/* ==================== MMIO Read / Write ==================== */

static void record_unhandled(vphone_t8110_board_t *b, uint64_t ipa) {
    atomic_fetch_add_explicit(&b->unhandled_mmio, 1ULL, memory_order_relaxed);
    atomic_store_explicit(&b->last_unhandled_ipa, ipa, memory_order_relaxed);
}

bool vphone_t8110_board_mmio_read(vphone_t8110_board_t *board, uint64_t ipa, uint32_t width, uint64_t *out_val) {
    if (!board || !out_val) return false;
    atomic_fetch_add_explicit(&board->mmio_reads, 1ULL, memory_order_relaxed);

    uint64_t off = 0ULL;
    vphone_t8110_mmio_target_t tgt = vphone_t8110_board_classify_mmio(ipa, width, &off);
    switch (tgt) {
    case VPHONE_T8110_MMIO_AIC: {
        if (width != 4U) { record_unhandled(board, ipa); return false; }
        uint32_t v32 = 0U;
        if (!vphone_t8110_aic2_read(&board->aic, off, &v32)) { record_unhandled(board, ipa); return false; }
        *out_val = (uint64_t)v32;
        return true;
    }
    case VPHONE_T8110_MMIO_UART0: {
        uint32_t v32 = 0U;
        if (!vphone_t8110_uart_read(&board->uart, off, width, &v32)) { record_unhandled(board, ipa); return false; }
        *out_val = (uint64_t)v32;
        return true;
    }
    case VPHONE_T8110_MMIO_PMGR: {
        int gidx = -1;
        if (width == 4U && (ipa & 3ULL) == 0ULL && pmgr_find_addr(ipa, &gidx)) {
            pthread_mutex_lock(&board->lock);
            uint32_t m = board->pmgr_modes[gidx];
            uint32_t fl = board->pmgr_flags[gidx];
            pthread_mutex_unlock(&board->lock);
            *out_val = (uint64_t)(fl | m | (m << 4));
            return true;
        }
        uint32_t grp = 0U, slot = 0U;
        if (width == 4U && (ipa & 3ULL) == 0ULL && pmgr_find_ps_slot(ipa, &grp, &slot)) {
            pthread_mutex_lock(&board->lock);
            *out_val = (uint64_t)board->pmgr_ps_regs[grp][slot];
            pthread_mutex_unlock(&board->lock);
            return true;
        }
        uint64_t aval = 0ULL;
        pthread_mutex_lock(&board->lock);
        bool ok = pmgr_aux_access_locked(board, ipa, width, false, &aval);
        pthread_mutex_unlock(&board->lock);
        if (!ok) { record_unhandled(board, ipa); return false; }
        *out_val = aval;
        return true;
    }
    case VPHONE_T8110_MMIO_SGX_CORE: {
        pthread_mutex_lock(&board->lock);
        bool ok = pmgr_path_active_locked(board, PMGR_IDX_GFX) && width == 8U && (off & 7ULL) == 0ULL;
        uint64_t v = 0ULL;
        if (ok) {
            if (off == 0x18038ULL) v = 0ULL; /* MMU flush status: complete */
            else if (off == 0x01900ULL) v = board->sgx_cre_reg1900;
            else if (off == 0x10a08ULL) v = board->sgx_irq_enable;
            else if (off == 0x10a10ULL) v = board->sgx_irq_status;
            else ok = false;
        }
        pthread_mutex_unlock(&board->lock);
        if (!ok) { record_unhandled(board, ipa); return false; }
        *out_val = v;
        return true;
    }
    case VPHONE_T8110_MMIO_SGX_FENDER: {
        pthread_mutex_lock(&board->lock);
        bool ok = pmgr_path_active_locked(board, PMGR_IDX_GFX) && width == 4U && (off & 3ULL) == 0ULL;
        uint32_t v = 0U;
        if (ok) {
            if (off == 0x0401cULL) v = board->fender_cfg_val;
            else if (off == 0x61070ULL) v = board->fender_gmgifaf_ctrl;
            else ok = false;
        }
        pthread_mutex_unlock(&board->lock);
        if (!ok) { record_unhandled(board, ipa); return false; }
        *out_val = (uint64_t)v;
        return true;
    }
    case VPHONE_T8110_MMIO_GFX_ASC0:
    case VPHONE_T8110_MMIO_GFX_ASC1: {
        uint8_t win = (tgt == VPHONE_T8110_MMIO_GFX_ASC1) ? 1U : 0U;
        uint32_t irqs = 0U;
        bool has_worker = false;
        bool ok = false;
        uint64_t v = 0ULL;

        pthread_mutex_lock(&board->lock);
        if (pmgr_path_active_locked(board, PMGR_IDX_GFX)) {
            if (board->gfx_worker) {
                has_worker = true;
                ok = (vphone_t8110_coproc_asc_mmio_read(board->gfx_worker, win, off, width, &v, &irqs) == 0);
            } else if (win == 1U && (width == 4U || width == 8U) && (off == 0ULL)) {
                v = (width == 4U) ? (board->gfx_cpad_reg & 0xffffffffULL) : board->gfx_cpad_reg;
                ok = true;
            } else if (win == 0U && width == 4U && off == 0x44ULL) {
                v = board->gfx_local_cpu_ctrl;
                ok = true;
            }
        }
        pthread_mutex_unlock(&board->lock);
        if (has_worker && ok) board_apply_asc_irqs(board, k_gfx_asc_irqs, irqs);
        if (!ok) { record_unhandled(board, ipa); return false; }
        *out_val = v;
        return true;
    }
    case VPHONE_T8110_MMIO_DCP0:
    case VPHONE_T8110_MMIO_DCP1: {
        uint8_t win = (tgt == VPHONE_T8110_MMIO_DCP1) ? 1U : 0U;
        uint32_t irqs = 0U;
        bool has_worker = false;
        bool ok = false;
        uint64_t v = 0ULL;

        pthread_mutex_lock(&board->lock);
        if (pmgr_path_active_locked(board, PMGR_IDX_DISP0_CPU0)) {
            if (board->dcp_worker) {
                has_worker = true;
                ok = (vphone_t8110_coproc_asc_mmio_read(board->dcp_worker, win, off, width, &v, &irqs) == 0);
            } else if (win == 0U && width == 4U && off == 0x44ULL) {
                v = board->dcp_local_cpu_ctrl;
                ok = true;
            }
        }
        pthread_mutex_unlock(&board->lock);
        if (has_worker && ok) board_apply_asc_irqs(board, k_dcp_asc_irqs, irqs);
        if (!ok) { record_unhandled(board, ipa); return false; }
        *out_val = v;
        return true;
    }
    case VPHONE_T8110_MMIO_DART_DCP:
    case VPHONE_T8110_MMIO_DART_DISP0_0:
    case VPHONE_T8110_MMIO_DART_DISP0_1: {
        vphone_t8110_dart_bank_t bank = (tgt == VPHONE_T8110_MMIO_DART_DCP) ? VPHONE_T8110_DART_BANK_DCP
            : (tgt == VPHONE_T8110_MMIO_DART_DISP0_0) ? VPHONE_T8110_DART_BANK_DISP0_0
            : VPHONE_T8110_DART_BANK_DISP0_1;
        pthread_mutex_lock(&board->lock);
        bool ok = dart_bank_read(&board->dart[bank], off, width, out_val);
        pthread_mutex_unlock(&board->lock);
        if (!ok) { record_unhandled(board, ipa); return false; }
        return true;
    }
    case VPHONE_T8110_MMIO_DART_GENERIC: {
        uint32_t didx = 0U;
        if (!find_generic_dart(ipa, width, &didx, &off)) { record_unhandled(board, ipa); return false; }
        pthread_mutex_lock(&board->lock);
        bool ok = dart_bank_read(&board->generic_dart[didx], off, width, out_val);
        pthread_mutex_unlock(&board->lock);
        if (!ok) { record_unhandled(board, ipa); return false; }
        return true;
    }
    case VPHONE_T8110_MMIO_DISP0: {
        if (width != 4U || off != 0ULL) { record_unhandled(board, ipa); return false; }
        pthread_mutex_lock(&board->lock);
        *out_val = (uint64_t)board->disp0_ctrl;
        pthread_mutex_unlock(&board->lock);
        return true;
    }
    case VPHONE_T8110_MMIO_SMC0: {
        if (width != 4U || (off != 0x44ULL && off != 0x48ULL)) { record_unhandled(board, ipa); return false; }
        pthread_mutex_lock(&board->lock);
        *out_val = (off == 0x44ULL) ? (uint64_t)board->smc_cpu_ctrl : (uint64_t)((board->smc_cpu_ctrl & 0x10U) ? 1U : 2U);
        pthread_mutex_unlock(&board->lock);
        return true;
    }
    case VPHONE_T8110_MMIO_CPU_IMPL: {
        uint32_t core = 0U;
        if (width != 8U || (off & 7ULL) != 0ULL ||
            (off != 0x5000ULL && off != 0x5008ULL && off != 0x9000ULL) ||
            !find_cpu_impl_window(ipa, width, &core, &off)) {
            record_unhandled(board, ipa);
            return false;
        }
        pthread_mutex_lock(&board->lock);
        if (off == 0x5000ULL) *out_val = board->cpu_impl_5000[core];
        else if (off == 0x5008ULL) *out_val = board->cpu_impl_5008[core];
        else *out_val = board->cpu_impl_9000[core];
        pthread_mutex_unlock(&board->lock);
        return true;
    }
    case VPHONE_T8110_MMIO_CPM_IMPL: {
        uint32_t cluster = 0U;
        if ((width != 4U && width != 8U) || (off & ((uint64_t)width - 1ULL)) != 0ULL ||
            off < 0x200ULL ||
            !find_cpm_impl_window(ipa, width, &cluster, &off)) {
            record_unhandled(board, ipa);
            return false;
        }
        pthread_mutex_lock(&board->lock);
        if (width == 8U && off == 0x9000ULL) {
            *out_val = board->cpm_impl_9000[cluster];
            pthread_mutex_unlock(&board->lock);
            return true;
        }
        if (width == 8U && off == 0x9008ULL) {
            *out_val = board->cpm_impl_9008[cluster];
            pthread_mutex_unlock(&board->lock);
            return true;
        }
        uint64_t aval = 0ULL;
        bool ok = pmgr_aux_access_locked(board, ipa, width, false, &aval);
        pthread_mutex_unlock(&board->lock);
        if (!ok) { record_unhandled(board, ipa); return false; }
        *out_val = aval;
        return true;
    }
    case VPHONE_T8110_MMIO_WDT: {
        uint64_t val = 0ULL;
        pthread_mutex_lock(&board->lock);
        bool ok = wdt_access_locked(&board->wdt, ipa, off, width, false, &val);
        pthread_mutex_unlock(&board->lock);
        if (!ok) { record_unhandled(board, ipa); return false; }
        *out_val = val;
        return true;
    }
    case VPHONE_T8110_MMIO_GPIO: {
        uint32_t bank = 0U;
        if (!find_gpio_bank(ipa, width, &bank, &off)) { record_unhandled(board, ipa); return false; }
        uint64_t val = 0ULL;
        pthread_mutex_lock(&board->lock);
        bool ok = gpio_bank_access_locked(&board->gpio[bank], bank, k_d16ap_gpio_banks[bank].pin_count,
                                          off, width, false, &val);
        pthread_mutex_unlock(&board->lock);
        if (!ok) { record_unhandled(board, ipa); return false; }
        *out_val = val;
        return true;
    }
    case VPHONE_T8110_MMIO_MCC: {
        uint64_t val = 0ULL;
        pthread_mutex_lock(&board->lock);
        bool ok = mcc_access_locked(&board->mcc, ipa, width, false, &val);
        pthread_mutex_unlock(&board->lock);
        if (!ok) { record_unhandled(board, ipa); return false; }
        *out_val = val;
        return true;
    }
    case VPHONE_T8110_MMIO_AES: {
        uint64_t val = 0ULL;
        pthread_mutex_lock(&board->lock);
        bool ok = aes_access_locked(board, ipa, width, false, &val, NULL, NULL);
        pthread_mutex_unlock(&board->lock);
        if (!ok) { record_unhandled(board, ipa); return false; }
        *out_val = val;
        return true;
    }
    case VPHONE_T8110_MMIO_SPMI: {
        uint32_t idx = 0U, win = 0U;
        if (!find_spmi_window(ipa, width, &idx, &win, &off)) { record_unhandled(board, ipa); return false; }
        uint64_t val = 0ULL;
        pthread_mutex_lock(&board->lock);
        bool ok = spmi_access_locked(&board->spmi[idx], win, off, width, false, &val, NULL, NULL);
        pthread_mutex_unlock(&board->lock);
        if (!ok) { record_unhandled(board, ipa); return false; }
        *out_val = val;
        return true;
    }
    case VPHONE_T8110_MMIO_AON_TIMER: {
        if (width != 4U || (off != 0ULL && off != 4ULL)) { record_unhandled(board, ipa); return false; }
        uint64_t now = mach_absolute_time();
        *out_val = (off == 0ULL) ? (now & 0xffffffffULL) : (now >> 32);
        return true;
    }
    case VPHONE_T8110_MMIO_DOCK_MTP: {
        uint32_t win = 0U;
        if (!find_dock_mtp_window(ipa, width, &win, &off)) { record_unhandled(board, ipa); return false; }
        uint64_t val = 0ULL;
        pthread_mutex_lock(&board->lock);
        bool ok = dock_mtp_access_locked(&board->dock_mtp, win, off, width, false, &val);
        pthread_mutex_unlock(&board->lock);
        if (!ok) { record_unhandled(board, ipa); return false; }
        *out_val = val;
        return true;
    }
    case VPHONE_T8110_MMIO_CPU_DBG: {
        uint32_t core = 0U;
        if (width != 4U || (off & 3ULL) != 0ULL || !find_cpu_dbg_window(ipa, width, &core, &off)) {
            record_unhandled(board, ipa);
            return false;
        }
        pthread_mutex_lock(&board->lock);
        uint32_t v = 0U;
        if (off == 0xfb4ULL) v = (board->cpu_dbg.edlar[core] == 0xc5acce55U) ? 1U : 3U; /* EDLSR */
        else if (off == 0x304ULL) v = 8U | ((board->cpu_dbg.oslar[core] & 1U) ? 2U : 0U); /* OSLSR */
        pthread_mutex_unlock(&board->lock);
        *out_val = (uint64_t)v;
        return true;
    }
    case VPHONE_T8110_MMIO_DWI: {
        if (width != 4U || (off & 3ULL) != 0ULL || off >= 64ULL * 4ULL) {
            record_unhandled(board, ipa);
            return false;
        }
        pthread_mutex_lock(&board->lock);
        *out_val = (uint64_t)board->dwi.regs[off / 4ULL];
        pthread_mutex_unlock(&board->lock);
        return true;
    }
    case VPHONE_T8110_MMIO_MCA: {
        uint64_t val = 0ULL;
        pthread_mutex_lock(&board->lock);
        bool ok = mca_access_locked(&board->mca, ipa, width, false, &val);
        pthread_mutex_unlock(&board->lock);
        if (!ok) { record_unhandled(board, ipa); return false; }
        *out_val = val;
        return true;
    }
    case VPHONE_T8110_MMIO_SPI: {
        if (width != 4U || (off & 3ULL) != 0ULL || off >= 128ULL * 4ULL) {
            record_unhandled(board, ipa);
            return false;
        }
        pthread_mutex_lock(&board->lock);
        *out_val = (uint64_t)board->spi3.regs[off / 4ULL];
        pthread_mutex_unlock(&board->lock);
        return true;
    }
    case VPHONE_T8110_MMIO_I2C: {
        uint32_t idx = 0U;
        if (width != 4U || (off & 3ULL) != 0ULL || !find_i2c_window(ipa, width, &idx, &off) || off >= 128ULL * 4ULL) {
            record_unhandled(board, ipa);
            return false;
        }
        pthread_mutex_lock(&board->lock);
        i2c_state_t *ic = &board->i2c[idx];
        uint32_t v = ic->regs[off / 4ULL];
        if (off == 0x28ULL && v == 0U) {
            v = 6U; /* AppleS5L8940XI2CController REV >= 6 on T8110 */
        } else if (off == 0x04ULL) {
            /* MRXFIFO: bit 8 == 1 when empty; drain queued RX bytes cleanly. */
            if (ic->rx_count > 0U) {
                ic->rx_count--;
                v = 0U;
            } else {
                v = (1U << 8);
            }
        } else if (off == 0x08ULL) {
            /* FIFOSTAT: TX count [7:0] = 0, RX count [15:8] = rx_count. */
            v = (ic->rx_count & 0xffU) << 8;
        }
        pthread_mutex_unlock(&board->lock);
        *out_val = (uint64_t)v;
        return true;
    }
    case VPHONE_T8110_MMIO_SEP: {
        if ((width != 4U && width != 8U) || (ipa & ((uint64_t)width - 1ULL)) != 0ULL) {
            record_unhandled(board, ipa);
            return false;
        }
        pthread_mutex_lock(&board->lock);
        uint64_t v = 0ULL;
        if (ipa >= VPHONE_T8110_SEP0_BASE && ipa < VPHONE_T8110_SEP0_BASE + VPHONE_T8110_SEP0_SIZE) {
            uint64_t soff = ipa - VPHONE_T8110_SEP0_BASE;
            if (soff == 0x44ULL) v = board->sep.cpu_ctrl;
            else if (soff == 0x48ULL) v = (board->sep.cpu_ctrl & 0x10U) ? 1U : 2U;
            else if (soff >= 0x8000ULL && soff < 0x8200ULL) v = board->sep.mbox_regs[(soff - 0x8000ULL) / 4ULL];
        }
        pthread_mutex_unlock(&board->lock);
        *out_val = v;
        return true;
    }
    case VPHONE_T8110_MMIO_APCIE: {
        bool is_ecam = false;
        if ((width != 1U && width != 2U && width != 4U && width != 8U) ||
            (ipa & ((uint64_t)width - 1ULL)) != 0ULL ||
            !find_apcie_window(ipa, width, &is_ecam, &off)) {
            record_unhandled(board, ipa);
            return false;
        }
        if (is_ecam) {
            /* Unpopulated PCIe ECAM returns all-1s per PCIe specification. */
            *out_val = (width == 8U) ? UINT64_MAX : ((1ULL << (width * 8U)) - 1ULL);
            return true;
        }
        pthread_mutex_lock(&board->lock);
        uint64_t v = 0ULL;
        if (ipa >= 0x600000000ULL && ipa < 0x600000100ULL && width == 4U) {
            uint32_t reg_idx = (uint32_t)((ipa - 0x600000000ULL) / 4ULL);
            uint32_t r = board->apcie.rc_regs[reg_idx];
            if (ipa == 0x600000028ULL) {
                /* AppleT8110PCIe polls bit 4 == 1 (PHY refclk/power ready). */
                r |= (1U << 4);
            } else if (ipa == 0x600000058ULL) {
                /* AppleT8110PCIe polls bit 0 == 1 after writing +0x50 = 1 (PHY ready). */
                if ((board->apcie.rc_regs[0x50U / 4U] & 1U) != 0U) r |= 1U;
            }
            v = (uint64_t)r;
        } else {
            for (uint32_t i = 0U; i < board->apcie.slot_count; i++) {
                if (board->apcie.slot_ipa[i] == ipa) {
                    v = (uint64_t)board->apcie.slot_val[i];
                    break;
                }
            }
        }
        pthread_mutex_unlock(&board->lock);
        *out_val = v;
        return true;
    }
    case VPHONE_T8110_MMIO_ATC_PHY: {
        if ((width != 4U && width != 8U) || (ipa & ((uint64_t)width - 1ULL)) != 0ULL) {
            record_unhandled(board, ipa);
            return false;
        }
        pthread_mutex_lock(&board->lock);
        uint64_t v = 0ULL;
        for (uint32_t i = 0U; i < board->atc_phy.slot_count; i++) {
            if (board->atc_phy.slot_ipa[i] == ipa) {
                v = (uint64_t)board->atc_phy.slot_val[i];
                break;
            }
        }
        pthread_mutex_unlock(&board->lock);
        *out_val = v;
        return true;
    }
    case VPHONE_T8110_MMIO_USB_DRD: {
        if ((width != 4U && width != 8U) || (ipa & ((uint64_t)width - 1ULL)) != 0ULL) {
            record_unhandled(board, ipa);
            return false;
        }
        pthread_mutex_lock(&board->lock);
        uint64_t v = 0ULL;
        for (uint32_t i = 0U; i < board->usb_drd.slot_count; i++) {
            if (board->usb_drd.slot_ipa[i] == ipa) {
                v = (uint64_t)board->usb_drd.slot_val[i];
                break;
            }
        }
        pthread_mutex_unlock(&board->lock);
        *out_val = v;
        return true;
    }
    case VPHONE_T8110_MMIO_MEDIA: {
        if ((width != 4U && width != 8U) || (ipa & ((uint64_t)width - 1ULL)) != 0ULL) {
            record_unhandled(board, ipa);
            return false;
        }
        pthread_mutex_lock(&board->lock);
        uint64_t v = 0ULL;
        if (ipa == 0x22b800000ULL && width == 4U) {
            /* /arm-io/isp rISP_ISPVERSION: D16AP sensor-type 0xe9 expects fISPVersion == 0x0c in [31:16]. */
            v = 0x000c0000ULL;
        } else {
            for (uint32_t i = 0U; i < board->media.slot_count; i++) {
                if (board->media.slot_ipa[i] == ipa) {
                    v = (uint64_t)board->media.slot_val[i];
                    break;
                }
            }
        }
        pthread_mutex_unlock(&board->lock);
        *out_val = v;
        return true;
    }
    case VPHONE_T8110_MMIO_ANS_ASC0:
    case VPHONE_T8110_MMIO_ANS_ASC1: {
        uint32_t win = (tgt == VPHONE_T8110_MMIO_ANS_ASC1) ? 1U : 0U;
        uint64_t val = 0ULL;
        bool irq_changed = false;
        uint32_t irq_levels = 0U;
        pthread_mutex_lock(&board->lock);
        bool ok = asc_rtkit_access_locked(&board->ans_asc, win, off, width, false, &val, &irq_changed, &irq_levels);
        pthread_mutex_unlock(&board->lock);
        if (!ok) { record_unhandled(board, ipa); return false; }
        if (irq_changed) board_apply_asc_irqs(board, k_ans_asc_irqs, irq_levels);
        *out_val = val;
        return true;
    }
    case VPHONE_T8110_MMIO_SART_ANS: {
        uint64_t val = 0ULL;
        pthread_mutex_lock(&board->lock);
        bool ok = sart3_access_locked(&board->sart_ans, off, width, false, &val);
        pthread_mutex_unlock(&board->lock);
        if (!ok) { record_unhandled(board, ipa); return false; }
        *out_val = val;
        return true;
    }
    case VPHONE_T8110_MMIO_ANS_NVME: {
        uint64_t val = 0ULL;
        pthread_mutex_lock(&board->lock);
        bool ok = ans_nvme_access_locked(board, ipa, width, false, &val, NULL, NULL);
        pthread_mutex_unlock(&board->lock);
        if (!ok) { record_unhandled(board, ipa); return false; }
        *out_val = val;
        return true;
    }
    case VPHONE_T8110_MMIO_NONE:
    default:
        record_unhandled(board, ipa);
        return false;
    }
}

bool vphone_t8110_board_mmio_write(vphone_t8110_board_t *board, uint64_t ipa, uint32_t width, uint64_t val) {
    if (!board) return false;
    atomic_fetch_add_explicit(&board->mmio_writes, 1ULL, memory_order_relaxed);

    uint64_t off = 0ULL;
    vphone_t8110_mmio_target_t tgt = vphone_t8110_board_classify_mmio(ipa, width, &off);
    switch (tgt) {
    case VPHONE_T8110_MMIO_AIC:
        if (width != 4U || !vphone_t8110_aic2_write(&board->aic, off, (uint32_t)val)) {
            record_unhandled(board, ipa);
            return false;
        }
        return true;
    case VPHONE_T8110_MMIO_UART0:
        if (!vphone_t8110_uart_write(&board->uart, off, width, (uint32_t)val)) {
            record_unhandled(board, ipa);
            return false;
        }
        return true;
    case VPHONE_T8110_MMIO_PMGR: {
        int gidx = -1;
        if (!(width == 4U && (ipa & 3ULL) == 0ULL && pmgr_find_addr(ipa, &gidx))) {
            uint32_t grp = 0U, slot = 0U;
            if (width == 4U && (ipa & 3ULL) == 0ULL && pmgr_find_ps_slot(ipa, &grp, &slot)) {
                uint32_t v32 = (uint32_t)val;
                uint32_t mode = v32 & 0xfU;
                uint32_t next = (v32 & ~0xf0U) | (mode << 4);
                pthread_mutex_lock(&board->lock);
                board->pmgr_ps_regs[grp][slot] = next;
                pthread_mutex_unlock(&board->lock);
                return true;
            }
            uint64_t wval = val;
            uint32_t newly_released = 0U;
            vphone_t8110_cpu_start_fn start_cb = NULL;
            void *start_ctx = NULL;
            pthread_mutex_lock(&board->lock);
            bool ok = pmgr_aux_access_locked(board, ipa, width, true, &wval);
            if (ok && width == 4U && board->cpu_start_cb != NULL) {
                /* AppleT8110PMGR::enableCPUCore releases cores via misc-cores-offset (0x34000):
                 * +0x8 (0x23b734008) = cluster 0 (cpu0..3) mask, +0xc (0x23b73400c) = cluster 1 (cpu4..5) mask. */
                uint32_t req_mask = 0U;
                if (ipa == VPHONE_T8110_PMGR_BASE + 0x34008ULL) {
                    req_mask = ((uint32_t)val & 0xfU) & ~1U;
                } else if (ipa == VPHONE_T8110_PMGR_BASE + 0x3400cULL) {
                    req_mask = (((uint32_t)val & 0x3U) << 4);
                }
                newly_released = req_mask & ~board->pmgr_cores_released_mask;
                if (newly_released != 0U) {
                    board->pmgr_cores_released_mask |= newly_released;
                    start_cb = board->cpu_start_cb;
                    start_ctx = board->cpu_start_ctx;
                }
            }
            pthread_mutex_unlock(&board->lock);
            if (!ok) { record_unhandled(board, ipa); return false; }
            if (start_cb != NULL && newly_released != 0U) {
                for (uint32_t cid = 1U; cid < VPHONE_T8110_CPU_CORE_COUNT; cid++) {
                    if ((newly_released & (1U << cid)) != 0U) {
                        start_cb(cid, start_ctx);
                    }
                }
            }
            return true;
        }
        uint32_t v32 = (uint32_t)val;
        uint32_t mode = v32 & 0xfU;
        if (!(mode == 0U || mode == 4U || mode == 15U)) {
            record_unhandled(board, ipa);
            return false;
        }
        bool update_gfx_irqs = false, update_dcp_irqs = false;
        uint32_t gfx_irqs = 0U, dcp_irqs = 0U;
        bool ok = true;

        pthread_mutex_lock(&board->lock);
        int parent = k_d16ap_pmgr_gates[gidx].parent_idx;
        if (mode != 0U && parent >= 0 && !pmgr_path_active_locked(board, parent)) {
            ok = false;
        } else if (mode != 15U && pmgr_has_powered_child_locked(board, gidx)) {
            ok = false;
        } else {
            board->pmgr_modes[gidx] = (uint8_t)mode;
            board->pmgr_flags[gidx] = v32 & ~0xffU;
            if (gidx == PMGR_IDX_GFX) {
                bool active = pmgr_path_active_locked(board, PMGR_IDX_GFX);
                bool reset = (mode == 0U);
                if (reset) board->gfx_local_cpu_ctrl = 0U;
                if (board->gfx_worker) {
                    uint64_t new_ep = 0ULL;
                    if (vphone_t8110_coproc_set_pmgr(board->gfx_worker, VPHONE_T8110_PMGR_GATE_GFX_ASC,
                                                     active, reset, &new_ep) != 0) {
                        ok = false;
                    } else {
                        board->gfx_epoch = new_ep;
                        gfx_irqs = vphone_t8110_coproc_irq_levels(board->gfx_worker);
                        update_gfx_irqs = true;
                    }
                }
            } else if (gidx == PMGR_IDX_DISP0_CPU0) {
                bool active = pmgr_path_active_locked(board, PMGR_IDX_DISP0_CPU0);
                bool reset = (mode == 0U);
                if (reset) board->dcp_local_cpu_ctrl = 0U;
                if (board->dcp_worker) {
                    uint64_t new_ep = 0ULL;
                    if (vphone_t8110_coproc_set_pmgr(board->dcp_worker, VPHONE_T8110_PMGR_GATE_DCP,
                                                     active, reset, &new_ep) != 0) {
                        ok = false;
                    } else {
                        board->dcp_epoch = new_ep;
                        dcp_irqs = vphone_t8110_coproc_irq_levels(board->dcp_worker);
                        update_dcp_irqs = true;
                    }
                }
                if (board->display_sink) {
                    vphone_display_sink_set_powered(board->display_sink, active);
                }
            }
        }
        pthread_mutex_unlock(&board->lock);

        if (update_gfx_irqs) board_apply_asc_irqs(board, k_gfx_asc_irqs, gfx_irqs);
        if (update_dcp_irqs) board_apply_asc_irqs(board, k_dcp_asc_irqs, dcp_irqs);
        if (!ok) { record_unhandled(board, ipa); return false; }
        return true;
    }
    case VPHONE_T8110_MMIO_SGX_CORE: {
        pthread_mutex_lock(&board->lock);
        bool ok = pmgr_path_active_locked(board, PMGR_IDX_GFX) && width == 8U && (off & 7ULL) == 0ULL;
        if (ok) {
            if (off == 0x18030ULL) board->sgx_mmu_flush_cmd = val;
            else if (off == 0x01900ULL) board->sgx_cre_reg1900 = val;
            else if (off == 0x10a08ULL) board->sgx_irq_enable = val;
            else if (off == 0x10a18ULL) board->sgx_irq_status &= ~val;
            else ok = false;
        }
        pthread_mutex_unlock(&board->lock);
        if (!ok) { record_unhandled(board, ipa); return false; }
        return true;
    }
    case VPHONE_T8110_MMIO_SGX_FENDER: {
        pthread_mutex_lock(&board->lock);
        bool ok = pmgr_path_active_locked(board, PMGR_IDX_GFX) && width == 4U && (off & 3ULL) == 0ULL;
        if (ok) {
            if (off == 0x01780ULL) board->fender_mgpu_power = (uint32_t)val;
            else if (off == 0x61070ULL) board->fender_gmgifaf_ctrl = (uint32_t)val;
            else ok = false;
        }
        pthread_mutex_unlock(&board->lock);
        if (!ok) { record_unhandled(board, ipa); return false; }
        return true;
    }
    case VPHONE_T8110_MMIO_GFX_ASC0:
    case VPHONE_T8110_MMIO_GFX_ASC1: {
        uint8_t win = (tgt == VPHONE_T8110_MMIO_GFX_ASC1) ? 1U : 0U;
        uint32_t irqs = 0U;
        bool has_worker = false;
        bool ok = false;

        pthread_mutex_lock(&board->lock);
        if (pmgr_path_active_locked(board, PMGR_IDX_GFX)) {
            if (board->gfx_worker) {
                has_worker = true;
                ok = (vphone_t8110_coproc_asc_mmio_write(board->gfx_worker, win, off, width, val, &irqs) == 0);
                if (ok) board->gfx_epoch = vphone_t8110_coproc_epoch(board->gfx_worker);
            } else if (win == 1U && (width == 4U || width == 8U) && (off == 0ULL)) {
                board->gfx_cpad_reg = (width == 4U) ? (val & 0xffffffffULL) : val;
                ok = true;
            } else if (win == 0U && width == 4U && off == 0x44ULL) {
                board->gfx_local_cpu_ctrl = (uint32_t)val;
                ok = true;
            }
        }
        pthread_mutex_unlock(&board->lock);
        if (has_worker && ok) board_apply_asc_irqs(board, k_gfx_asc_irqs, irqs);
        if (!ok) { record_unhandled(board, ipa); return false; }
        return true;
    }
    case VPHONE_T8110_MMIO_DCP0:
    case VPHONE_T8110_MMIO_DCP1: {
        uint8_t win = (tgt == VPHONE_T8110_MMIO_DCP1) ? 1U : 0U;
        uint32_t irqs = 0U;
        bool has_worker = false;
        bool ok = false;

        pthread_mutex_lock(&board->lock);
        if (pmgr_path_active_locked(board, PMGR_IDX_DISP0_CPU0)) {
            if (board->dcp_worker) {
                has_worker = true;
                ok = (vphone_t8110_coproc_asc_mmio_write(board->dcp_worker, win, off, width, val, &irqs) == 0);
                if (ok) board->dcp_epoch = vphone_t8110_coproc_epoch(board->dcp_worker);
            } else if (win == 0U && width == 4U && off == 0x44ULL) {
                board->dcp_local_cpu_ctrl = (uint32_t)val;
                ok = true;
            }
        }
        pthread_mutex_unlock(&board->lock);
        if (has_worker && ok) board_apply_asc_irqs(board, k_dcp_asc_irqs, irqs);
        if (!ok) { record_unhandled(board, ipa); return false; }
        return true;
    }
    case VPHONE_T8110_MMIO_DART_DCP:
    case VPHONE_T8110_MMIO_DART_DISP0_0:
    case VPHONE_T8110_MMIO_DART_DISP0_1: {
        vphone_t8110_dart_bank_t bank = (tgt == VPHONE_T8110_MMIO_DART_DCP) ? VPHONE_T8110_DART_BANK_DCP
            : (tgt == VPHONE_T8110_MMIO_DART_DISP0_0) ? VPHONE_T8110_DART_BANK_DISP0_0
            : VPHONE_T8110_DART_BANK_DISP0_1;
        bool pending = false;
        pthread_mutex_lock(&board->lock);
        bool ok = dart_bank_write(&board->dart[bank], off, width, val);
        if (ok) pending = dart_bank_pending(&board->dart[bank]);
        pthread_mutex_unlock(&board->lock);
        if (!ok) { record_unhandled(board, ipa); return false; }
        (void)vphone_t8110_aic2_set_line_source(&board->aic, VPHONE_T8110_IRQ_DART_DISPLAY, (uint8_t)bank, pending);
        return true;
    }
    case VPHONE_T8110_MMIO_DART_GENERIC: {
        uint32_t didx = 0U;
        if (!find_generic_dart(ipa, width, &didx, &off)) { record_unhandled(board, ipa); return false; }
        pthread_mutex_lock(&board->lock);
        bool ok = dart_bank_write(&board->generic_dart[didx], off, width, val);
        pthread_mutex_unlock(&board->lock);
        if (!ok) { record_unhandled(board, ipa); return false; }
        return true;
    }
    case VPHONE_T8110_MMIO_DISP0: {
        if (width != 4U || off != 0ULL) { record_unhandled(board, ipa); return false; }
        pthread_mutex_lock(&board->lock);
        board->disp0_ctrl = (uint32_t)val;
        pthread_mutex_unlock(&board->lock);
        return true;
    }
    case VPHONE_T8110_MMIO_SMC0: {
        if (width != 4U || off != 0x44ULL) { record_unhandled(board, ipa); return false; }
        pthread_mutex_lock(&board->lock);
        board->smc_cpu_ctrl = (uint32_t)val;
        pthread_mutex_unlock(&board->lock);
        return true;
    }
    case VPHONE_T8110_MMIO_CPU_IMPL: {
        uint32_t core = 0U;
        if (width != 8U || (off & 7ULL) != 0ULL ||
            (off != 0x5000ULL && off != 0x5008ULL && off != 0x9000ULL) ||
            !find_cpu_impl_window(ipa, width, &core, &off)) {
            record_unhandled(board, ipa);
            return false;
        }
        pthread_mutex_lock(&board->lock);
        if (off == 0x5000ULL) board->cpu_impl_5000[core] = val;
        else if (off == 0x5008ULL) board->cpu_impl_5008[core] = val;
        else board->cpu_impl_9000[core] = val;
        pthread_mutex_unlock(&board->lock);
        return true;
    }
    case VPHONE_T8110_MMIO_CPM_IMPL: {
        uint32_t cluster = 0U;
        if ((width != 4U && width != 8U) || (off & ((uint64_t)width - 1ULL)) != 0ULL ||
            off < 0x200ULL ||
            !find_cpm_impl_window(ipa, width, &cluster, &off)) {
            record_unhandled(board, ipa);
            return false;
        }
        pthread_mutex_lock(&board->lock);
        if (width == 8U && off == 0x9000ULL) {
            board->cpm_impl_9000[cluster] = val;
            pthread_mutex_unlock(&board->lock);
            return true;
        }
        if (width == 8U && off == 0x9008ULL) {
            board->cpm_impl_9008[cluster] = val;
            pthread_mutex_unlock(&board->lock);
            return true;
        }
        uint64_t wval = val;
        bool ok = pmgr_aux_access_locked(board, ipa, width, true, &wval);
        pthread_mutex_unlock(&board->lock);
        if (!ok) { record_unhandled(board, ipa); return false; }
        return true;
    }
    case VPHONE_T8110_MMIO_WDT: {
        uint64_t wval = val;
        pthread_mutex_lock(&board->lock);
        bool ok = wdt_access_locked(&board->wdt, ipa, off, width, true, &wval);
        pthread_mutex_unlock(&board->lock);
        if (!ok) { record_unhandled(board, ipa); return false; }
        return true;
    }
    case VPHONE_T8110_MMIO_GPIO: {
        uint32_t bank = 0U;
        if (!find_gpio_bank(ipa, width, &bank, &off)) { record_unhandled(board, ipa); return false; }
        uint64_t wval = val;
        pthread_mutex_lock(&board->lock);
        bool ok = gpio_bank_access_locked(&board->gpio[bank], bank, k_d16ap_gpio_banks[bank].pin_count,
                                          off, width, true, &wval);
        pthread_mutex_unlock(&board->lock);
        if (!ok) { record_unhandled(board, ipa); return false; }
        return true;
    }
    case VPHONE_T8110_MMIO_MCC: {
        uint64_t wval = val;
        pthread_mutex_lock(&board->lock);
        bool ok = mcc_access_locked(&board->mcc, ipa, width, true, &wval);
        pthread_mutex_unlock(&board->lock);
        if (!ok) { record_unhandled(board, ipa); return false; }
        return true;
    }
    case VPHONE_T8110_MMIO_AES: {
        uint64_t wval = val;
        bool irq_changed = false;
        bool next_irq = false;
        pthread_mutex_lock(&board->lock);
        bool ok = aes_access_locked(board, ipa, width, true, &wval, &irq_changed, &next_irq);
        pthread_mutex_unlock(&board->lock);
        if (!ok) { record_unhandled(board, ipa); return false; }
        if (irq_changed) vphone_t8110_aic2_set_line(&board->aic, VPHONE_T8110_IRQ_AES, next_irq);
        return true;
    }
    case VPHONE_T8110_MMIO_SPMI: {
        uint32_t idx = 0U, win = 0U;
        if (!find_spmi_window(ipa, width, &idx, &win, &off)) { record_unhandled(board, ipa); return false; }
        uint64_t wval = val;
        bool irq_changed = false, next_irq = false;
        pthread_mutex_lock(&board->lock);
        bool ok = spmi_access_locked(&board->spmi[idx], win, off, width, true, &wval, &irq_changed, &next_irq);
        pthread_mutex_unlock(&board->lock);
        if (!ok) { record_unhandled(board, ipa); return false; }
        if (irq_changed) {
            (void)vphone_t8110_aic2_set_line(&board->aic, k_d16ap_spmi_descs[idx].irq, next_irq);
        }
        return true;
    }
    case VPHONE_T8110_MMIO_AON_TIMER:
        record_unhandled(board, ipa);
        return false;
    case VPHONE_T8110_MMIO_DOCK_MTP: {
        uint32_t win = 0U;
        if (!find_dock_mtp_window(ipa, width, &win, &off)) { record_unhandled(board, ipa); return false; }
        uint64_t wval = val;
        pthread_mutex_lock(&board->lock);
        bool ok = dock_mtp_access_locked(&board->dock_mtp, win, off, width, true, &wval);
        pthread_mutex_unlock(&board->lock);
        if (!ok) { record_unhandled(board, ipa); return false; }
        return true;
    }
    case VPHONE_T8110_MMIO_CPU_DBG: {
        uint32_t core = 0U;
        if (width != 4U || (off & 3ULL) != 0ULL || !find_cpu_dbg_window(ipa, width, &core, &off)) {
            record_unhandled(board, ipa);
            return false;
        }
        pthread_mutex_lock(&board->lock);
        if (off == 0xfb0ULL) board->cpu_dbg.edlar[core] = (uint32_t)val;
        else if (off == 0x300ULL) board->cpu_dbg.oslar[core] = (uint32_t)val;
        pthread_mutex_unlock(&board->lock);
        return true;
    }
    case VPHONE_T8110_MMIO_DWI: {
        if (width != 4U || (off & 3ULL) != 0ULL || off >= 64ULL * 4ULL) {
            record_unhandled(board, ipa);
            return false;
        }
        pthread_mutex_lock(&board->lock);
        board->dwi.regs[off / 4ULL] = (uint32_t)val;
        pthread_mutex_unlock(&board->lock);
        return true;
    }
    case VPHONE_T8110_MMIO_MCA: {
        uint64_t wval = val;
        pthread_mutex_lock(&board->lock);
        bool ok = mca_access_locked(&board->mca, ipa, width, true, &wval);
        pthread_mutex_unlock(&board->lock);
        if (!ok) { record_unhandled(board, ipa); return false; }
        return true;
    }
    case VPHONE_T8110_MMIO_SPI: {
        if (width != 4U || (off & 3ULL) != 0ULL || off >= 128ULL * 4ULL) {
            record_unhandled(board, ipa);
            return false;
        }
        pthread_mutex_lock(&board->lock);
        board->spi3.regs[off / 4ULL] = (uint32_t)val;
        pthread_mutex_unlock(&board->lock);
        return true;
    }
    case VPHONE_T8110_MMIO_I2C: {
        uint32_t idx = 0U;
        if (width != 4U || (off & 3ULL) != 0ULL || !find_i2c_window(ipa, width, &idx, &off) || off >= 128ULL * 4ULL) {
            record_unhandled(board, ipa);
            return false;
        }
        bool change_irq = false;
        bool next_irq = false;
        pthread_mutex_lock(&board->lock);
        i2c_state_t *ic = &board->i2c[idx];
        if (off == 0x14ULL) {
            /* SMSTA: write-1-to-clear interrupt/status bits (AppleS5L8940XI2CController). */
            ic->regs[off / 4ULL] &= ~(uint32_t)val;
        } else if (off == 0x00ULL) {
            /* MTXFIFO: READ cmd (bit 10) queues rx_count bytes + XEN|RX_DONE; STOP (bit 9) latches XEN.
             * While TX_FIFO_HOLD (+0x44 bit 0) is set (REV >= 3 atomic enqueue), defer latching
             * into SMSTA/AIC2 until +0x44 is cleared to 0 so SMP IRQs never race _xferInProgress. */
            uint32_t status = 0U;
            if ((val & (1U << 10)) != 0U) {
                uint32_t n = (uint32_t)(val & 0xffU);
                ic->rx_count = (n == 0U) ? 256U : n;
                status = (1U << 27) | (1U << 20);
            } else if ((val & (1U << 9)) != 0U) {
                status = (1U << 27);
            }
            if (status != 0U) {
                if ((ic->regs[0x44U / 4U] & 1U) != 0U) {
                    ic->pending_smsta |= status;
                } else {
                    ic->regs[0x14U / 4U] |= status;
                }
            }
        } else if (off == 0x44ULL) {
            /* TX_FIFO_HOLD (REV >= 3): writing 0 commits queued FIFO commands and latches SMSTA. */
            ic->regs[off / 4ULL] = (uint32_t)val;
            if ((val & 1U) == 0U && ic->pending_smsta != 0U) {
                ic->regs[0x14U / 4U] |= ic->pending_smsta;
                ic->pending_smsta = 0U;
            }
        } else if (off == 0x10ULL) {
            /* FIFO_CLR: self-clearing when bit 31 is written. */
            if ((val & (1U << 31)) != 0U) {
                ic->rx_count = 0U;
                ic->pending_smsta = 0U;
            }
            ic->regs[off / 4ULL] = (uint32_t)val & ~(1U << 31);
        } else if (off != 0x28ULL) {
            ic->regs[off / 4ULL] = (uint32_t)val;
        }
        next_irq = (ic->regs[0x14U / 4U] & ic->regs[0x18U / 4U]) != 0U;
        if (next_irq != ic->irq_level) {
            ic->irq_level = next_irq;
            change_irq = true;
        }
        pthread_mutex_unlock(&board->lock);
        if (change_irq) {
            (void)vphone_t8110_aic2_set_line(&board->aic, k_d16ap_i2c_irqs[idx], next_irq);
        }
        return true;
    }
    case VPHONE_T8110_MMIO_SEP: {
        if ((width != 4U && width != 8U) || (ipa & ((uint64_t)width - 1ULL)) != 0ULL) {
            record_unhandled(board, ipa);
            return false;
        }
        pthread_mutex_lock(&board->lock);
        if (ipa >= VPHONE_T8110_SEP0_BASE && ipa < VPHONE_T8110_SEP0_BASE + VPHONE_T8110_SEP0_SIZE) {
            uint64_t soff = ipa - VPHONE_T8110_SEP0_BASE;
            if (soff == 0x44ULL) board->sep.cpu_ctrl = (uint32_t)val;
            else if (soff >= 0x8000ULL && soff < 0x8200ULL) board->sep.mbox_regs[(soff - 0x8000ULL) / 4ULL] = (uint32_t)val;
        }
        pthread_mutex_unlock(&board->lock);
        return true;
    }
    case VPHONE_T8110_MMIO_APCIE: {
        bool is_ecam = false;
        if ((width != 1U && width != 2U && width != 4U && width != 8U) ||
            (ipa & ((uint64_t)width - 1ULL)) != 0ULL ||
            !find_apcie_window(ipa, width, &is_ecam, &off)) {
            record_unhandled(board, ipa);
            return false;
        }
        if (is_ecam) return true;
        pthread_mutex_lock(&board->lock);
        if (ipa >= 0x600000000ULL && ipa < 0x600000100ULL && width == 4U) {
            board->apcie.rc_regs[(ipa - 0x600000000ULL) / 4ULL] = (uint32_t)val;
        } else {
            bool found = false;
            for (uint32_t i = 0U; i < board->apcie.slot_count; i++) {
                if (board->apcie.slot_ipa[i] == ipa) {
                    board->apcie.slot_val[i] = (uint32_t)val;
                    found = true;
                    break;
                }
            }
            if (!found && board->apcie.slot_count < T8110_APCIE_SLOTS) {
                uint32_t s = board->apcie.slot_count++;
                board->apcie.slot_ipa[s] = ipa;
                board->apcie.slot_val[s] = (uint32_t)val;
            }
        }
        pthread_mutex_unlock(&board->lock);
        return true;
    }
    case VPHONE_T8110_MMIO_ATC_PHY: {
        if ((width != 4U && width != 8U) || (ipa & ((uint64_t)width - 1ULL)) != 0ULL) {
            record_unhandled(board, ipa);
            return false;
        }
        pthread_mutex_lock(&board->lock);
        bool found = false;
        for (uint32_t i = 0U; i < board->atc_phy.slot_count; i++) {
            if (board->atc_phy.slot_ipa[i] == ipa) {
                board->atc_phy.slot_val[i] = (uint32_t)val;
                found = true;
                break;
            }
        }
        if (!found && board->atc_phy.slot_count < 128U) {
            uint32_t s = board->atc_phy.slot_count++;
            board->atc_phy.slot_ipa[s] = ipa;
            board->atc_phy.slot_val[s] = (uint32_t)val;
        }
        pthread_mutex_unlock(&board->lock);
        return true;
    }
    case VPHONE_T8110_MMIO_USB_DRD: {
        if ((width != 4U && width != 8U) || (ipa & ((uint64_t)width - 1ULL)) != 0ULL) {
            record_unhandled(board, ipa);
            return false;
        }
        pthread_mutex_lock(&board->lock);
        bool found = false;
        for (uint32_t i = 0U; i < board->usb_drd.slot_count; i++) {
            if (board->usb_drd.slot_ipa[i] == ipa) {
                board->usb_drd.slot_val[i] = (uint32_t)val;
                found = true;
                break;
            }
        }
        if (!found && board->usb_drd.slot_count < 128U) {
            uint32_t s = board->usb_drd.slot_count++;
            board->usb_drd.slot_ipa[s] = ipa;
            board->usb_drd.slot_val[s] = (uint32_t)val;
        }
        pthread_mutex_unlock(&board->lock);
        return true;
    }
    case VPHONE_T8110_MMIO_MEDIA: {
        if ((width != 4U && width != 8U) || (ipa & ((uint64_t)width - 1ULL)) != 0ULL) {
            record_unhandled(board, ipa);
            return false;
        }
        pthread_mutex_lock(&board->lock);
        bool found = false;
        for (uint32_t i = 0U; i < board->media.slot_count; i++) {
            if (board->media.slot_ipa[i] == ipa) {
                board->media.slot_val[i] = (uint32_t)val;
                found = true;
                break;
            }
        }
        if (!found && board->media.slot_count < 256U) {
            uint32_t s = board->media.slot_count++;
            board->media.slot_ipa[s] = ipa;
            board->media.slot_val[s] = (uint32_t)val;
        }
        pthread_mutex_unlock(&board->lock);
        return true;
    }
    case VPHONE_T8110_MMIO_ANS_ASC0:
    case VPHONE_T8110_MMIO_ANS_ASC1: {
        uint32_t win = (tgt == VPHONE_T8110_MMIO_ANS_ASC1) ? 1U : 0U;
        uint64_t wval = val;
        bool irq_changed = false;
        uint32_t irq_levels = 0U;
        pthread_mutex_lock(&board->lock);
        bool was_ready = board->ans_nvme.timing.enabled && ans_service_ready_locked(board);
        bool ok = asc_rtkit_access_locked(&board->ans_asc, win, off, width, true, &wval, &irq_changed, &irq_levels);
        bool clear_nvme = false;
        if (was_ready && !ans_service_ready_locked(board)) {
            clear_nvme = board->ans_nvme.irq_level;
            ans_reset_controller_locked(&board->ans_nvme);
        }
        pthread_mutex_unlock(&board->lock);
        if (clear_nvme) (void)vphone_t8110_aic2_set_line(&board->aic, VPHONE_T8110_IRQ_ANS_NVME, false);
        if (!ok) { record_unhandled(board, ipa); return false; }
        if (irq_changed) board_apply_asc_irqs(board, k_ans_asc_irqs, irq_levels);
        return true;
    }
    case VPHONE_T8110_MMIO_SART_ANS: {
        uint64_t wval = val;
        pthread_mutex_lock(&board->lock);
        bool ok = sart3_access_locked(&board->sart_ans, off, width, true, &wval);
        pthread_mutex_unlock(&board->lock);
        if (!ok) { record_unhandled(board, ipa); return false; }
        return true;
    }
    case VPHONE_T8110_MMIO_ANS_NVME: {
        uint64_t wval = val;
        bool irq_changed = false;
        bool next_irq = false;
        pthread_mutex_lock(&board->lock);
        bool ok = ans_nvme_access_locked(board, ipa, width, true, &wval, &irq_changed, &next_irq);
        pthread_mutex_unlock(&board->lock);
        if (!ok) { record_unhandled(board, ipa); return false; }
        if (irq_changed) {
            (void)vphone_t8110_aic2_set_line(&board->aic, VPHONE_T8110_IRQ_ANS_NVME, next_irq);
        }
        return true;
    }
    case VPHONE_T8110_MMIO_NONE:
    default:
        record_unhandled(board, ipa);
        return false;
    }
}

/* ==================== Host-Side Controls & Zero-Copy Scanout ==================== */

bool vphone_t8110_board_uart_rx(vphone_t8110_board_t *board, uint8_t byte) {
    if (!board) return false;
    return vphone_t8110_uart_receive(&board->uart, byte);
}

bool vphone_t8110_board_attach_ans_disk_memory(vphone_t8110_board_t *board,
                                               const uint8_t *bytes,
                                               size_t size,
                                               bool readonly) {
    if (!board || size == 0U || (size % T8110_NVME_BLOCK_BYTES) != 0U) return false;
    uint8_t *copy = malloc(size);
    if (!copy) return false;
    if (bytes) memcpy(copy, bytes, size);
    else memset(copy, 0, size);

    pthread_mutex_lock(&board->lock);
    ans_disk_close_locked(&board->ans_nvme);
    board->ans_nvme.disk_mem = copy;
    board->ans_nvme.disk_size = (uint64_t)size;
    board->ans_nvme.disk_readonly = readonly;
    pthread_mutex_unlock(&board->lock);
    return true;
}

bool vphone_t8110_board_attach_ans_disk_file(vphone_t8110_board_t *board,
                                             const char *path,
                                             bool readonly,
                                             char *err_buf,
                                             size_t err_cap) {
    if (!board || !path || !path[0]) {
        board_set_err(err_buf, err_cap, "invalid ANS disk file path");
        return false;
    }
    int flags = readonly ? O_RDONLY : O_RDWR;
    int fd = open(path, flags);
    if (fd < 0) {
        board_set_err(err_buf, err_cap, strerror(errno));
        return false;
    }
    struct stat st;
    if (fstat(fd, &st) != 0 || st.st_size < (off_t)T8110_NVME_BLOCK_BYTES) {
        close(fd);
        board_set_err(err_buf, err_cap, "ANS disk file must be at least 4096 bytes");
        return false;
    }
    uint64_t aligned_sz = ((uint64_t)st.st_size) & ~((uint64_t)T8110_NVME_BLOCK_BYTES - 1ULL);
    pthread_mutex_lock(&board->lock);
    ans_disk_close_locked(&board->ans_nvme);
    board->ans_nvme.disk_fd = fd;
    board->ans_nvme.disk_size = aligned_sz;
    board->ans_nvme.disk_readonly = readonly;
    pthread_mutex_unlock(&board->lock);
    return true;
}

bool vphone_t8110_board_attach_default_gpt_disk(vphone_t8110_board_t *board, size_t size_bytes) {
    if (!board) return false;
    uint8_t *img = t8110_build_default_gpt_image(size_bytes);
    if (!img) return false;
    pthread_mutex_lock(&board->lock);
    ans_disk_close_locked(&board->ans_nvme);
    board->ans_nvme.disk_mem = img;
    board->ans_nvme.disk_size = (uint64_t)size_bytes;
    board->ans_nvme.disk_readonly = false;
    pthread_mutex_unlock(&board->lock);
    return true;
}

bool vphone_t8110_board_ans_sart_check(vphone_t8110_board_t *board, uint64_t pa, uint64_t len) {
    if (!board) return false;
    pthread_mutex_lock(&board->lock);
    bool ok = sart3_check_locked(&board->sart_ans, pa, len);
    pthread_mutex_unlock(&board->lock);
    return ok;
}

int vphone_t8110_board_set_pmgr_gate(vphone_t8110_board_t *board, uint16_t gate_id, bool active, bool reset, uint64_t *out_epoch) {
    if (!board) return -EINVAL;
    uint32_t mode = active ? 15U : (reset ? 0U : 4U);
    if (gate_id == VPHONE_T8110_PMGR_GATE_GFX_ASC) {
        if (!vphone_t8110_board_mmio_write(board, VPHONE_T8110_PMGR_GFX_ADDR, 4U, mode)) {
            return -EIO;
        }
        if (out_epoch) {
            pthread_mutex_lock(&board->lock);
            *out_epoch = board->gfx_epoch;
            pthread_mutex_unlock(&board->lock);
        }
        return 0;
    }
    if (gate_id == VPHONE_T8110_PMGR_GATE_DCP) {
        static const uint64_t k_dcp_chain[4] = {
            VPHONE_T8110_PMGR_RMX_ADDR,
            VPHONE_T8110_PMGR_DISP0_SYS_ADDR,
            VPHONE_T8110_PMGR_DISP0_FE_ADDR,
            VPHONE_T8110_PMGR_DISP0_CPU0_ADDR,
        };
        if (active) {
            for (int i = 0; i < 4; i++) {
                if (!vphone_t8110_board_mmio_write(board, k_dcp_chain[i], 4U, 15U)) return -EIO;
            }
        } else {
            for (int i = 3; i >= 0; i--) {
                if (!vphone_t8110_board_mmio_write(board, k_dcp_chain[i], 4U, mode)) return -EIO;
                if (!reset) break; /* Clock-gate only DISP0_CPU0 when reset is false */
            }
        }
        if (out_epoch) {
            pthread_mutex_lock(&board->lock);
            *out_epoch = board->dcp_epoch;
            pthread_mutex_unlock(&board->lock);
        }
        return 0;
    }
    return -EINVAL;
}

bool vphone_t8110_board_dart_raise_fault(vphone_t8110_board_t *board,
                                         vphone_t8110_dart_bank_t bank,
                                         uint32_t stream,
                                         uint64_t fault_addr,
                                         uint32_t cause_bits,
                                         bool is_write) {
    if (!board || bank >= VPHONE_T8110_DART_BANK_COUNT || stream >= 16U || (cause_bits & 0x7fffU) == 0U) {
        return false;
    }
    bool pending = false;
    pthread_mutex_lock(&board->lock);
    dart_bank_state_t *d = &board->dart[bank];
    if (d->fault_status == 0U) {
        uint32_t flags = is_write ? 0x90000000U : 0x80000000U;
        d->fault_status = flags | (stream << 20) | (cause_bits & 0x7fffU);
        d->fault_addr = fault_addr;
    } else {
        d->fault_secondary |= (1U << stream);
    }
    pending = dart_bank_pending(d);
    pthread_mutex_unlock(&board->lock);

    return vphone_t8110_aic2_set_line_source(&board->aic, VPHONE_T8110_IRQ_DART_DISPLAY, (uint8_t)bank, pending);
}

int vphone_t8110_board_present_scanout(vphone_t8110_board_t *board,
                                       const vphone_t8110_scanout_t *req,
                                       uint64_t request_epoch,
                                       vphone_t8110_scanout_t *out_ack,
                                       uint64_t *out_ack_epoch) {
    if (!board || !req || !board->ram || !board->display_sink) return -EINVAL;
    if (req->pixel_format != (uint32_t)VPHONE_DISPLAY_PIXEL_BGRA8_UNORM) return -ENOTSUP;

    const uint64_t ram_size = vphone_t8110_ram_size(board->ram);
    const uint8_t *ram_bytes = vphone_t8110_ram_bytes(board->ram);
    if (!ram_bytes || req->width == 0U || req->height == 0U || req->stride < req->width * 4U) {
        return -EINVAL;
    }
    const uint64_t frame_bytes = (uint64_t)req->stride * (uint64_t)req->height;
    if (req->shared_ram_offset > ram_size || frame_bytes > ram_size - req->shared_ram_offset) {
        return -ERANGE;
    }

    pthread_mutex_lock(&board->lock);
    const uint64_t eff_epoch = (request_epoch != 0ULL) ? request_epoch : board->display_epoch;
    vphone_t8110_scanout_t ack = *req;
    uint64_t ack_epoch = eff_epoch;

    if (board->dcp_worker) {
        int rc = vphone_t8110_coproc_verify_scanout_at_epoch(board->dcp_worker, eff_epoch, req, &ack, &ack_epoch);
        if (rc != 0) {
            board->scanouts_rejected++;
            pthread_mutex_unlock(&board->lock);
            if (out_ack_epoch) *out_ack_epoch = ack_epoch;
            return rc;
        }
    }

    bool submitted = vphone_display_sink_submit_bgra8(
        board->display_sink,
        ram_bytes + ack.shared_ram_offset,
        (size_t)frame_bytes,
        ack.width,
        ack.height,
        ack.stride,
        ack_epoch);
    if (!submitted) {
        board->scanouts_rejected++;
        pthread_mutex_unlock(&board->lock);
        if (out_ack_epoch) *out_ack_epoch = vphone_display_sink_epoch(board->display_sink);
        return -ESTALE;
    }

    board->scanouts_presented++;
    pthread_mutex_unlock(&board->lock);
    if (out_ack) *out_ack = ack;
    if (out_ack_epoch) *out_ack_epoch = ack_epoch;
    return 0;
}

/* ==================== Pluggable AP System-Register Trap Seam (Track A) ==================== */

int vphone_t8110_board_register_sysreg_hook(vphone_t8110_board_t *board,
                                            vphone_t8110_sysreg_hook_fn fn,
                                            void *user_ctx) {
    if (!board || !fn) return -1;
    int handle = -1;
    pthread_mutex_lock(&board->sysreg_lock);
    for (uint32_t i = 0U; i < VPHONE_T8110_MAX_SYSREG_HOOKS; i++) {
        if (!board->sysreg_hooks[i].active) {
            board->sysreg_hooks[i].active = true;
            board->sysreg_hooks[i].fn = fn;
            board->sysreg_hooks[i].ctx = user_ctx;
            handle = (int)i;
            break;
        }
    }
    pthread_mutex_unlock(&board->sysreg_lock);
    return handle;
}

bool vphone_t8110_board_unregister_sysreg_hook(vphone_t8110_board_t *board, int handle) {
    if (!board || handle < 0 || (uint32_t)handle >= VPHONE_T8110_MAX_SYSREG_HOOKS) return false;
    bool removed = false;
    pthread_mutex_lock(&board->sysreg_lock);
    if (board->sysreg_hooks[handle].active) {
        board->sysreg_hooks[handle] = (sysreg_hook_slot_t){0};
        removed = true;
    }
    pthread_mutex_unlock(&board->sysreg_lock);
    return removed;
}

void vphone_t8110_board_clear_sysreg_hooks(vphone_t8110_board_t *board) {
    if (!board) return;
    pthread_mutex_lock(&board->sysreg_lock);
    memset(board->sysreg_hooks, 0, sizeof(board->sysreg_hooks));
    board->ap_sysregs_hook_handle = -1;
    pthread_mutex_unlock(&board->sysreg_lock);
}

bool vphone_t8110_board_dispatch_sysreg(vphone_t8110_board_t *board,
                                        const vphone_t8110_sysreg_trap_t *trap,
                                        uint64_t *inout_val) {
    if (!board || !trap || !inout_val) return false;
    atomic_fetch_add_explicit(&board->sysreg_traps_total, 1ULL, memory_order_relaxed);

    sysreg_hook_slot_t snapshot[VPHONE_T8110_MAX_SYSREG_HOOKS];
    pthread_mutex_lock(&board->sysreg_lock);
    memcpy(snapshot, board->sysreg_hooks, sizeof(snapshot));
    pthread_mutex_unlock(&board->sysreg_lock);

    for (uint32_t i = 0U; i < VPHONE_T8110_MAX_SYSREG_HOOKS; i++) {
        if (snapshot[i].active && snapshot[i].fn && snapshot[i].fn(trap, inout_val, snapshot[i].ctx)) {
            atomic_fetch_add_explicit(&board->sysreg_traps_handled, 1ULL, memory_order_relaxed);
            return true;
        }
    }
    atomic_fetch_add_explicit(&board->sysreg_traps_unhandled, 1ULL, memory_order_relaxed);
    return false;
}

/* ==================== Empirical D16AP AP System-Register Bank (Track A) ==================== */

vphone_t8110_ap_sysregs_profile_t vphone_t8110_ap_sysregs_profile_xnu_early(void) {
    vphone_t8110_ap_sysregs_profile_t p = {
        .apsts_ready = true,
        .debug_lock = true,
        .sprr = true,
        .pac = true,
        .hid = true,
        .counter = true,
        .el2 = true,
        .gxf = true,
        .cpu_lock = true,
        .txm_dispatch = true,
        .xnu_early = true,
    };
    return p;
}

vphone_t8110_ap_sysregs_profile_t vphone_t8110_ap_sysregs_profile_full(void) {
    vphone_t8110_ap_sysregs_profile_t p = vphone_t8110_ap_sysregs_profile_xnu_early();
    p.xnu_amx = true;
    p.xnu_vm = true;
    p.xnu_serial = true;
    p.xnu_bootstrap = true;
    p.xnu_iokit = true;
    return p;
}

bool vphone_t8110_ap_sysregs_is_guarded(const vphone_t8110_ap_sysregs_t *state, uint32_t cpu_id) {
    if (!state || cpu_id >= VPHONE_T8110_AP_SYSREGS_MAX_CPUS) return false;
    return atomic_load_explicit(&state->guarded_atomic[cpu_id], memory_order_acquire);
}

bool vphone_t8110_ap_sysregs_ipi_pending(const vphone_t8110_ap_sysregs_t *state, uint32_t cpu_id) {
    if (!state || cpu_id >= VPHONE_T8110_AP_SYSREGS_MAX_CPUS) return false;
    return atomic_load_explicit(&state->ipi_pending_atomic[cpu_id], memory_order_acquire);
}

void vphone_t8110_ap_sysregs_set_wake_cb(vphone_t8110_ap_sysregs_t *state,
                                         vphone_t8110_irq_wake_fn wake_cb,
                                         void *wake_ctx) {
    if (!state) return;
    pthread_mutex_lock(&state->lock);
    state->ipi_wake_cb = wake_cb;
    state->ipi_wake_ctx = wake_ctx;
    pthread_mutex_unlock(&state->lock);
}

void vphone_t8110_ap_sysregs_set_ctrr_range(vphone_t8110_ap_sysregs_t *state,
                                            uint64_t ctrr_lower_pa,
                                            uint64_t ctrr_upper_pa) {
    if (!state) return;
    pthread_mutex_lock(&state->lock);
    for (uint32_t i = 0U; i < VPHONE_T8110_AP_SYSREGS_MAX_CPUS; i++) {
        state->cpus[i].ctrr_lower = ctrr_lower_pa;
        state->cpus[i].ctrr_upper = ctrr_upper_pa;
    }
    pthread_mutex_unlock(&state->lock);
}

void vphone_t8110_ap_sysregs_init(vphone_t8110_ap_sysregs_t *state,
                                  const vphone_t8110_ap_sysregs_profile_t *profile) {
    if (!state) return;
    memset(state, 0, sizeof(*state));
    pthread_mutex_init(&state->lock, NULL);
    state->profile = profile ? *profile : vphone_t8110_ap_sysregs_profile_full();
    for (uint32_t i = 0U; i < VPHONE_T8110_AP_SYSREGS_MAX_CPUS; i++) {
        state->cpus[i].os_locked = true;
        atomic_init(&state->guarded_atomic[i], false);
        atomic_init(&state->ipi_pending_atomic[i], false);
    }
}

void vphone_t8110_ap_sysregs_destroy(vphone_t8110_ap_sysregs_t *state) {
    if (!state) return;
    pthread_mutex_destroy(&state->lock);
}

static bool ap_sysreg_is(const vphone_t8110_sysreg_trap_t *t,
                         uint32_t op0, uint32_t op1, uint32_t crn, uint32_t crm, uint32_t op2) {
    return t->op0 == op0 && t->op1 == op1 && t->crn == crn && t->crm == crm && t->op2 == op2;
}

static int ap_sysreg_pmc_index(const vphone_t8110_sysreg_trap_t *t) {
    if (t->op0 != 3U || t->op1 != 2U || t->crn != 15U || t->op2 != 0U) return -1;
    if (t->crm <= 7U) return (int)t->crm;
    if (t->crm == 9U) return 8;
    if (t->crm == 10U) return 9;
    return -1;
}

static int ap_sysreg_pmu_ctl_key(const vphone_t8110_sysreg_trap_t *t) {
    if (t->op0 != 3U || t->op1 != 1U || t->crn != 15U) return -1;
    /* Explicitly excludes S3_1_C15_C8_2 (GXF VMSA lock companion). */
    if (t->op2 == 0U && (t->crm <= 10U || t->crm == 13U)) {
        return (int)((t->crm << 3) | t->op2);
    }
    if ((t->crm == 7U && t->op2 == 2U) || (t->crm == 0U && t->op2 == 4U) ||
        (t->crm == 1U && t->op2 == 4U) || (t->crm == 14U && t->op2 == 1U)) {
        return (int)((t->crm << 3) | t->op2);
    }
    return -1;
}

static int ap_sysreg_hid_p_index(const vphone_t8110_sysreg_trap_t *t) {
    /* Avalanche P-core (MIDR 0x310) HID/errata sysregs touched in SPTM secondary init. */
    if (t->op0 == 3U && t->op1 == 0U && t->crn == 15U) {
        if (t->crm == 0U && t->op2 == 3U)  return 0;  /* S3_0_C15_C0_3 */
        if (t->crm == 0U && t->op2 == 4U)  return 1;  /* S3_0_C15_C0_4 */
        if (t->crm == 1U && t->op2 == 0U)  return 2;  /* S3_0_C15_C1_0 */
        if (t->crm == 1U && t->op2 == 3U)  return 3;  /* S3_0_C15_C1_3 */
        if (t->crm == 4U && t->op2 == 0U)  return 4;  /* S3_0_C15_C4_0 (HID4) */
        if (t->crm == 5U && t->op2 == 0U)  return 5;  /* S3_0_C15_C5_0 (HID5) */
        if (t->crm == 7U && t->op2 == 0U)  return 6;  /* S3_0_C15_C7_0 (HID7) */
        if (t->crm == 9U && t->op2 == 0U)  return 7;  /* S3_0_C15_C9_0 (HID9) */
        if (t->crm == 9U && t->op2 == 1U)  return 8;  /* S3_0_C15_C9_1 */
        if (t->crm == 10U && t->op2 == 0U) return 9;  /* S3_0_C15_C10_0 (HID10) */
        if (t->crm == 11U && t->op2 == 0U) return 10; /* S3_0_C15_C11_0 (HID11) */
        if (t->crm == 11U && t->op2 == 2U) return 11; /* S3_0_C15_C11_2 */
        if (t->crm == 11U && t->op2 == 3U) return 12; /* S3_0_C15_C11_3 */
        if (t->crm == 14U && t->op2 == 0U) return 13; /* S3_0_C15_C14_0 (HID14) */
        if (t->crm == 15U && t->op2 == 0U) return 14; /* S3_0_C15_C15_0 (HID15) */
    }
    if (ap_sysreg_is(t, 3U, 4U, 15U, 0U, 1U)) return 15; /* S3_4_C15_C0_1 */
    return -1;
}

static uint64_t ap_sysreg_effective_now(const vphone_t8110_sysreg_trap_t *t) {
    return (t->guest_now != 0ULL) ? t->guest_now : mach_absolute_time();
}

static bool ap_sysregs_read_locked(const vphone_t8110_ap_sysregs_profile_t *p,
                                   vphone_t8110_ap_cpu_sysregs_t *c,
                                   const vphone_t8110_sysreg_trap_t *t,
                                   uint64_t *out_val) {
    if (p->debug_lock && ap_sysreg_is(t, 2U, 0U, 1U, 1U, 4U)) {
        /* OSLSR_EL1 (S2_0_C1_C1_4) */
        *out_val = 8ULL | (c->os_locked ? 2ULL : 0ULL);
        return true;
    }
    if (p->sprr) {
        if (ap_sysreg_is(t, 3U, 6U, 15U, 1U, 0U)) { *out_val = c->sprr_config; return true; }
        if (ap_sysreg_is(t, 3U, 6U, 15U, 1U, 5U)) { *out_val = c->sprr_perm_el0; return true; }
        if (ap_sysreg_is(t, 3U, 6U, 15U, 1U, 6U)) { *out_val = c->sprr_perm_el1; return true; }
        if (ap_sysreg_is(t, 3U, 6U, 15U, 3U, 0U)) { *out_val = c->sprr_umask0; return true; }
        if (ap_sysreg_is(t, 3U, 6U, 15U, 3U, 1U)) { *out_val = c->sprr_umask1; return true; }
    }
    if (ap_sysreg_is(t, 3U, 6U, 15U, 12U, 4U)) {
        /* S3_6_C15_C12_4 (APSTS_EL1): SPTM +0x9f77c polls bit 0. */
        *out_val = p->apsts_ready ? 1ULL : 0ULL;
        return true;
    }
    if (p->pac) {
        if (ap_sysreg_is(t, 3U, 4U, 15U, 0U, 4U)) { *out_val = c->apctl; return true; }
        if (ap_sysreg_is(t, 3U, 4U, 15U, 15U, 4U)) { *out_val = c->pac_key_control; return true; }
        if (t->op0 == 3U && t->op1 == 4U && t->crn == 15U && t->crm == 1U && t->op2 <= 1U) {
            *out_val = c->kern_keys[t->op2];
            return true;
        }
        if (t->op0 == 3U && t->op1 == 4U && t->crn == 15U && t->crm == 10U && t->op2 <= 3U) {
            *out_val = c->vm_keys[t->op2];
            return true;
        }
        if (t->op0 == 3U && t->op1 == 4U && t->crn == 15U && t->crm == 13U && (t->op2 == 6U || t->op2 == 7U)) {
            *out_val = c->pac_extra_keys[t->op2 - 6U];
            return true;
        }
    }
    if (p->hid) {
        if (ap_sysreg_is(t, 3U, 0U, 15U, 0U, 1U)) { *out_val = c->ehid0; return true; }
        if (ap_sysreg_is(t, 3U, 0U, 15U, 4U, 1U)) { *out_val = c->ehid4; return true; }
        if (ap_sysreg_is(t, 3U, 0U, 15U, 10U, 1U)) { *out_val = c->ehid10; return true; }
        if (ap_sysreg_is(t, 3U, 4U, 15U, 0U, 3U)) { *out_val = c->hid_aux; return true; }
        int hp = ap_sysreg_hid_p_index(t);
        if (hp >= 0) { *out_val = c->hid_p_regs[hp]; return true; }
    }
    if (p->counter && ap_sysreg_is(t, 3U, 4U, 15U, 10U, 6U)) {
        /* S3_4_C15_C10_6: 24 MHz timebase counter alias (SPTM +0xcc5ac / XNU random_bootstrap). */
        c->counter_alias_reads++;
        *out_val = ap_sysreg_effective_now(t);
        return true;
    }
    if (p->gxf) {
        if (ap_sysreg_is(t, 3U, 6U, 15U, 1U, 2U)) { *out_val = c->gxf_config; return true; }
        if (ap_sysreg_is(t, 3U, 6U, 15U, 8U, 0U)) { *out_val = c->guarded ? 1ULL : 0ULL; return true; }
        if (ap_sysreg_is(t, 3U, 6U, 15U, 8U, 1U)) { *out_val = c->gxf_enter; return true; }
        if (ap_sysreg_is(t, 3U, 6U, 15U, 8U, 2U)) { *out_val = c->gxf_abort; return true; }
        if (ap_sysreg_is(t, 3U, 6U, 15U, 8U, 5U)) { *out_val = c->gxf_vmsa_lock; return true; }
        if (ap_sysreg_is(t, 3U, 1U, 15U, 8U, 2U)) { *out_val = c->gxf_vmsa_lock_alt; return true; }
        if (ap_sysreg_is(t, 3U, 6U, 15U, 10U, 0U)) { *out_val = c->sp_gl0; return true; }
        if (ap_sysreg_is(t, 3U, 6U, 15U, 10U, 2U)) { *out_val = c->vbar_gl1; return true; }
        if (ap_sysreg_is(t, 3U, 6U, 15U, 10U, 3U)) { *out_val = c->spsr_gl1; return true; }
        if (ap_sysreg_is(t, 3U, 6U, 15U, 10U, 4U)) { *out_val = c->aspsr_gl1; return true; }
        if (ap_sysreg_is(t, 3U, 6U, 15U, 10U, 5U)) { *out_val = c->esr_gl1; return true; }
        if (ap_sysreg_is(t, 3U, 6U, 15U, 10U, 6U)) { *out_val = c->elr_gl1; return true; }
        if (ap_sysreg_is(t, 3U, 6U, 15U, 10U, 7U)) { *out_val = c->far_gl1; return true; }
        if (ap_sysreg_is(t, 3U, 6U, 15U, 11U, 1U)) { *out_val = c->tpidr_gl1; return true; }
        if (t->op0 == 3U && t->op1 == 6U && t->crn == 15U && t->crm == 15U && t->op2 >= 1U && t->op2 <= 3U) {
            *out_val = c->gxf_domain_ctl[t->op2 - 1U];
            return true;
        }
    }
    if (p->cpu_lock) {
        if (ap_sysreg_is(t, 3U, 4U, 15U, 1U, 2U)) { *out_val = c->ap_vmsa_ctl; return true; }
        if (ap_sysreg_is(t, 3U, 6U, 15U, 0U, 5U)) { *out_val = c->gxf_extra_ctl; return true; }
    }
    if (p->txm_dispatch && ap_sysreg_is(t, 2U, 0U, 0U, 2U, 2U)) {
        *out_val = c->guest_mdscr;
        return true;
    }
    if (p->xnu_early) {
        if (ap_sysreg_is(t, 3U, 5U, 15U, 5U, 0U)) { *out_val = c->cyc_ovrd; return true; }
        if (ap_sysreg_is(t, 3U, 6U, 15U, 2U, 7U)) {
            /* S3_6_C15_C2_7 (AMXIDR_EL1): T8110 A15 advertises AMX v2 (0x3). */
            c->amxidr_reads++;
            *out_val = VPHONE_T8110_AMXIDR_V2;
            return true;
        }
    }
    if (p->xnu_amx) {
        if (ap_sysreg_is(t, 3U, 4U, 15U, 5U, 0U))  { *out_val = c->amx_state_t; return true; }
        if (ap_sysreg_is(t, 3U, 4U, 15U, 1U, 4U))  { *out_val = c->amx_ctl; return true; }
        if (ap_sysreg_is(t, 3U, 4U, 15U, 12U, 0U)) { *out_val = c->amx_cfg; return true; }
    }
    if (p->xnu_vm) {
        if (ap_sysreg_is(t, 3U, 4U, 15U, 10U, 4U)) { *out_val = c->siq_cfg; return true; }
        if (ap_sysreg_is(t, 3U, 5U, 15U, 4U, 0U))  { *out_val = c->acc_cfg; return true; }
        int pmc_idx = ap_sysreg_pmc_index(t);
        if (pmc_idx >= 0) { *out_val = c->pmc[pmc_idx]; return true; }
        int pmu_key = ap_sysreg_pmu_ctl_key(t);
        if (pmu_key >= 0) { *out_val = (pmu_key == 0) ? c->pmcr0 : c->pmu_ctl[pmu_key]; return true; }
    }
    if (p->xnu_serial) {
        const uint64_t now = ap_sysreg_effective_now(t);
        if (ap_sysreg_is(t, 3U, 3U, 14U, 0U, 1U)) { *out_val = now; return true; } /* CNTPCT_EL0 */
        if (t->op0 == 3U && t->op1 == 3U && t->crn == 14U && t->crm == 2U) {
            if (t->op2 == 0U) { *out_val = (c->cntp_cval - now) & 0xffffffffULL; return true; }
            if (t->op2 == 1U) {
                uint64_t istatus = ((c->cntp_ctl & 1ULL) != 0ULL && (int64_t)(now - c->cntp_cval) >= 0) ? 4ULL : 0ULL;
                *out_val = (c->cntp_ctl & 3ULL) | istatus;
                return true;
            }
            if (t->op2 == 2U) { *out_val = c->cntp_cval; return true; }
        }
    }
    if (p->xnu_early || p->xnu_bootstrap) {
        if (ap_sysreg_is(t, 3U, 4U, 15U, 2U, 2U)) { c->ctrr_reads++; *out_val = c->ctrr_lock; return true; }
        if (ap_sysreg_is(t, 3U, 4U, 15U, 2U, 3U)) { c->ctrr_reads++; *out_val = c->ctrr_lower; return true; }
        if (ap_sysreg_is(t, 3U, 4U, 15U, 2U, 4U)) { c->ctrr_reads++; *out_val = c->ctrr_upper; return true; }
        if (ap_sysreg_is(t, 3U, 4U, 15U, 2U, 5U)) { c->ctrr_reads++; *out_val = c->ctrr_ctl; return true; }
    }
    if (p->xnu_iokit) {
        if (ap_sysreg_is(t, 3U, 5U, 15U, 1U, 1U))  { c->ipi_status_reads++; *out_val = c->ipi_sr; return true; }
        if (ap_sysreg_is(t, 3U, 5U, 15U, 3U, 1U))  { *out_val = c->ipi_cr; return true; }
        if (ap_sysreg_is(t, 3U, 7U, 15U, 6U, 4U))  { *out_val = 0ULL; return true; } /* UPMSR_EL1 */
        if (ap_sysreg_is(t, 3U, 5U, 15U, 1U, 4U))  { *out_val = c->ctx_switch_aux0; return true; }
        if (ap_sysreg_is(t, 3U, 5U, 15U, 10U, 1U)) { *out_val = c->ctx_switch_aux1; return true; }
        if (ap_sysreg_is(t, 3U, 4U, 15U, 15U, 6U)) { *out_val = c->thread_jop_hash; return true; }
        if (ap_sysreg_is(t, 3U, 4U, 15U, 1U, 3U))  { *out_val = 0ULL; return true; } /* AMX_STATUS_EL1 (idle) */
    }
    return false;
}

static bool ap_sysregs_write_locked(vphone_t8110_ap_sysregs_t *state,
                                    const vphone_t8110_ap_sysregs_profile_t *p,
                                    vphone_t8110_ap_cpu_sysregs_t *c,
                                    const vphone_t8110_sysreg_trap_t *t,
                                    uint64_t val,
                                    bool *out_kick_peers) {
    if (p->debug_lock && ap_sysreg_is(t, 2U, 0U, 1U, 0U, 4U)) {
        /* OSLAR_EL1 (S2_0_C1_C0_4) */
        c->os_locked = (val & 1ULL) != 0ULL;
        return true;
    }
    if (p->sprr) {
        if (ap_sysreg_is(t, 3U, 6U, 15U, 1U, 0U)) {
            /* Strict 24A437 SPTM SPRR_CONFIG_EL1 progression: 0/1/0x33/0xFB -> (guarded) 0xFF lock. */
            if (c->sprr_config == 0xffULL) return false;
            if (c->sprr_config == 0xfbULL) {
                if (!c->guarded || val != 0xffULL) return false;
                c->sprr_config = val;
                return true;
            }
            if (!(val == 0ULL || val == 1ULL || val == 0x33ULL || val == 0xfbULL)) return false;
            c->sprr_config = val;
            return true;
        }
        if (ap_sysreg_is(t, 3U, 6U, 15U, 1U, 5U)) {
            if ((c->sprr_config & 1ULL) == 0ULL) return false;
            c->sprr_perm_el0 = val;
            return true;
        }
        if (ap_sysreg_is(t, 3U, 6U, 15U, 1U, 6U)) {
            if ((c->sprr_config & 1ULL) == 0ULL ||
                (c->sprr_config == 0xffULL && !c->guarded && !p->xnu_bootstrap)) return false;
            c->sprr_perm_el1 = val;
            return true;
        }
        if (ap_sysreg_is(t, 3U, 6U, 15U, 3U, 0U)) { c->sprr_umask0 = val; return true; }
        if (ap_sysreg_is(t, 3U, 6U, 15U, 3U, 1U)) { c->sprr_umask1 = val; return true; }
    }
    if (p->pac) {
        if (ap_sysreg_is(t, 3U, 4U, 15U, 0U, 4U)) { c->apctl = val; return true; }
        if (ap_sysreg_is(t, 3U, 4U, 15U, 15U, 4U)) { c->pac_key_control = val; return true; }
        if (t->op0 == 3U && t->op1 == 4U && t->crn == 15U && t->crm == 1U && t->op2 <= 1U) {
            c->kern_keys[t->op2] = val;
            c->pac_keys_written++;
            return true;
        }
        if (t->op0 == 3U && t->op1 == 4U && t->crn == 15U && t->crm == 10U && t->op2 <= 3U) {
            c->vm_keys[t->op2] = val;
            c->pac_keys_written++;
            return true;
        }
        if (t->op0 == 3U && t->op1 == 4U && t->crn == 15U && t->crm == 13U && (t->op2 == 6U || t->op2 == 7U)) {
            c->pac_extra_keys[t->op2 - 6U] = val;
            c->pac_keys_written++;
            return true;
        }
    }
    if (p->hid) {
        if (ap_sysreg_is(t, 3U, 0U, 15U, 0U, 1U)) { c->ehid0 = val; return true; }
        if (ap_sysreg_is(t, 3U, 0U, 15U, 4U, 1U)) { c->ehid4 = val; return true; }
        if (ap_sysreg_is(t, 3U, 0U, 15U, 10U, 1U)) { c->ehid10 = val; return true; }
        if (ap_sysreg_is(t, 3U, 4U, 15U, 0U, 3U)) { c->hid_aux = val; return true; }
        int hp = ap_sysreg_hid_p_index(t);
        if (hp >= 0) { c->hid_p_regs[hp] = val; return true; }
    }
    if (p->gxf) {
        if (ap_sysreg_is(t, 3U, 6U, 15U, 1U, 2U)) { c->gxf_config = val; return true; }
        if (ap_sysreg_is(t, 3U, 6U, 15U, 8U, 1U)) { c->gxf_enter = val; return true; }
        if (ap_sysreg_is(t, 3U, 6U, 15U, 8U, 2U)) { c->gxf_abort = val; return true; }
        if (ap_sysreg_is(t, 3U, 6U, 15U, 8U, 5U)) { c->gxf_vmsa_lock = val; return true; }
        if (ap_sysreg_is(t, 3U, 1U, 15U, 8U, 2U)) { c->gxf_vmsa_lock_alt = val; return true; }
        if (ap_sysreg_is(t, 3U, 6U, 15U, 10U, 0U)) { c->sp_gl0 = val; return true; }
        if (ap_sysreg_is(t, 3U, 6U, 15U, 10U, 2U)) { c->vbar_gl1 = val; return true; }
        if (ap_sysreg_is(t, 3U, 6U, 15U, 10U, 3U)) { c->spsr_gl1 = val; return true; }
        if (ap_sysreg_is(t, 3U, 6U, 15U, 10U, 4U)) { c->aspsr_gl1 = val; return true; }
        if (ap_sysreg_is(t, 3U, 6U, 15U, 10U, 5U)) { c->esr_gl1 = val; return true; }
        if (ap_sysreg_is(t, 3U, 6U, 15U, 10U, 6U)) { c->elr_gl1 = val; return true; }
        if (ap_sysreg_is(t, 3U, 6U, 15U, 10U, 7U)) { c->far_gl1 = val; return true; }
        if (ap_sysreg_is(t, 3U, 6U, 15U, 11U, 1U)) { c->tpidr_gl1 = val; return true; }
        if (t->op0 == 3U && t->op1 == 6U && t->crn == 15U && t->crm == 15U && t->op2 >= 1U && t->op2 <= 3U) {
            c->gxf_domain_ctl[t->op2 - 1U] = val;
            return true;
        }
    }
    if (p->cpu_lock) {
        if (ap_sysreg_is(t, 3U, 4U, 15U, 1U, 2U)) { c->ap_vmsa_ctl = val; return true; }
        if (ap_sysreg_is(t, 3U, 4U, 15U, 0U, 5U)) { c->ap_security_ctl0 = val; return true; }
        if (ap_sysreg_is(t, 3U, 4U, 15U, 12U, 5U)) { c->ap_security_ctl1 = val; return true; }
        if (ap_sysreg_is(t, 3U, 6U, 15U, 0U, 5U)) { c->gxf_extra_ctl = val; return true; }
    }
    if (p->txm_dispatch && ap_sysreg_is(t, 2U, 0U, 0U, 2U, 2U)) {
        c->guest_mdscr = val;
        return true;
    }
    if (p->xnu_early && ap_sysreg_is(t, 3U, 5U, 15U, 5U, 0U)) {
        c->cyc_ovrd = val;
        return true;
    }
    if (p->xnu_amx) {
        if (ap_sysreg_is(t, 3U, 4U, 15U, 5U, 0U))  { c->amx_state_t = val; return true; }
        if (ap_sysreg_is(t, 3U, 4U, 15U, 1U, 4U))  { c->amx_ctl = val; return true; }
        if (ap_sysreg_is(t, 3U, 4U, 15U, 12U, 0U)) { c->amx_cfg = val; return true; }
    }
    if (p->xnu_vm) {
        if (ap_sysreg_is(t, 3U, 4U, 15U, 10U, 4U)) { c->siq_cfg = val; return true; }
        if (ap_sysreg_is(t, 3U, 5U, 15U, 4U, 0U))  { c->acc_cfg = val; return true; }
        int pmc_idx = ap_sysreg_pmc_index(t);
        if (pmc_idx >= 0) { c->pmc[pmc_idx] = val; c->pmu_writes++; return true; }
        int pmu_key = ap_sysreg_pmu_ctl_key(t);
        if (pmu_key >= 0) {
            if (pmu_key == 0) c->pmcr0 = val;
            else c->pmu_ctl[pmu_key] = val;
            c->pmu_writes++;
            return true;
        }
    }
    if (p->xnu_serial && t->op0 == 3U && t->op1 == 3U && t->crn == 14U && t->crm == 2U) {
        const uint64_t now = ap_sysreg_effective_now(t);
        if (t->op2 == 0U) {
            int64_t delta = (int64_t)(int32_t)(uint32_t)val;
            c->cntp_cval = now + (uint64_t)delta;
            c->cntp_writes++;
            return true;
        }
        if (t->op2 == 1U) { c->cntp_ctl = val & 3ULL; c->cntp_writes++; return true; }
        if (t->op2 == 2U) { c->cntp_cval = val; c->cntp_writes++; return true; }
    }
    if (p->xnu_early || p->xnu_bootstrap) {
        if (ap_sysreg_is(t, 3U, 4U, 15U, 2U, 2U)) { c->ctrr_lock = val; return true; }
        if (ap_sysreg_is(t, 3U, 4U, 15U, 2U, 3U)) { c->ctrr_lower = val; return true; }
        if (ap_sysreg_is(t, 3U, 4U, 15U, 2U, 4U)) { c->ctrr_upper = val; return true; }
        if (ap_sysreg_is(t, 3U, 4U, 15U, 2U, 5U)) { c->ctrr_ctl = val; return true; }
    }
    if (p->xnu_iokit) {
        if (ap_sysreg_is(t, 3U, 5U, 15U, 1U, 1U))  {
            c->ipi_sr &= ~val;
            atomic_store_explicit(&state->ipi_pending_atomic[t->cpu_id],
                                  (c->ipi_sr & 1ULL) != 0ULL, memory_order_release);
            return true;
        }
        if (ap_sysreg_is(t, 3U, 5U, 15U, 3U, 1U))  { c->ipi_cr = val; return true; }
        if (ap_sysreg_is(t, 3U, 5U, 15U, 0U, 0U))  {
            /* IPI_RR_LOCAL_EL1: bits [7:0] = core within sender's cluster -> assert target IPI_SR bit 0 (FIQ). */
            uint32_t core = (uint32_t)(val & 0xffULL);
            uint32_t cluster_base = (t->cpu_id < 4U) ? 0U : 4U;
            uint32_t target = cluster_base + core;
            if (target < VPHONE_T8110_AP_SYSREGS_MAX_CPUS) {
                state->cpus[target].ipi_sr |= 1ULL;
                atomic_store_explicit(&state->ipi_pending_atomic[target], true, memory_order_release);
                if (out_kick_peers && target != t->cpu_id) *out_kick_peers = true;
            }
            return true;
        }
        if (ap_sysreg_is(t, 3U, 5U, 15U, 0U, 1U))  {
            /* IPI_RR_GLOBAL_EL1: bits [23:16] = cluster, bits [7:0] = core -> assert target IPI_SR bit 0 (FIQ). */
            uint32_t cluster = (uint32_t)((val >> 16) & 0xffULL);
            uint32_t core = (uint32_t)(val & 0xffULL);
            uint32_t target = (cluster == 0U) ? core : (4U + core);
            if (target < VPHONE_T8110_AP_SYSREGS_MAX_CPUS) {
                state->cpus[target].ipi_sr |= 1ULL;
                atomic_store_explicit(&state->ipi_pending_atomic[target], true, memory_order_release);
                if (out_kick_peers && target != t->cpu_id) *out_kick_peers = true;
            }
            return true;
        }
        if (ap_sysreg_is(t, 3U, 5U, 15U, 1U, 4U))  { c->ctx_switch_aux0 = val; return true; }
        if (ap_sysreg_is(t, 3U, 5U, 15U, 10U, 1U)) { c->ctx_switch_aux1 = val; return true; }
        if (ap_sysreg_is(t, 3U, 4U, 15U, 15U, 6U)) { c->thread_jop_hash = val; return true; }
    }
    return false;
}

bool vphone_t8110_ap_sysregs_hook(const vphone_t8110_sysreg_trap_t *trap,
                                  uint64_t *inout_val,
                                  void *user_ctx) {
    vphone_t8110_ap_sysregs_t *state = (vphone_t8110_ap_sysregs_t *)user_ctx;
    if (!state || !trap || !inout_val || trap->cpu_id >= VPHONE_T8110_AP_SYSREGS_MAX_CPUS) {
        return false;
    }
    bool ok = false;
    bool kick_peers = false;
    vphone_t8110_irq_wake_fn wake_cb = NULL;
    void *wake_ctx = NULL;
    pthread_mutex_lock(&state->lock);
    vphone_t8110_ap_cpu_sysregs_t *c = &state->cpus[trap->cpu_id];
    if (trap->is_read) {
        ok = ap_sysregs_read_locked(&state->profile, c, trap, inout_val);
        if (ok) c->reads_handled++;
    } else {
        ok = ap_sysregs_write_locked(state, &state->profile, c, trap, *inout_val, &kick_peers);
        if (ok) c->writes_handled++;
        if (kick_peers) {
            wake_cb = state->ipi_wake_cb;
            wake_ctx = state->ipi_wake_ctx;
        }
    }
    pthread_mutex_unlock(&state->lock);
    if (kick_peers && wake_cb != NULL) {
        wake_cb(wake_ctx);
    }
    return ok;
}

bool vphone_t8110_ap_sysregs_enter_gxf(vphone_t8110_ap_sysregs_t *state,
                                       uint32_t cpu_id,
                                       uint32_t imm,
                                       uint64_t return_pc,
                                       uint64_t saved_cpsr,
                                       uint64_t *out_enter_target) {
    if (!state || cpu_id >= VPHONE_T8110_AP_SYSREGS_MAX_CPUS || !out_enter_target) return false;
    bool ok = false;
    pthread_mutex_lock(&state->lock);
    vphone_t8110_ap_cpu_sysregs_t *c = &state->cpus[cpu_id];
    if (state->profile.gxf && (c->gxf_config & 1ULL) == 1ULL && c->gxf_enter != 0ULL) {
        c->guarded = true;
        atomic_store_explicit(&state->guarded_atomic[cpu_id], true, memory_order_release);
        c->genter_count++;
        c->elr_gl1 = return_pc;
        c->spsr_gl1 = saved_cpsr;
        c->esr_gl1 = (0x16ULL << 26) | (uint64_t)(imm & 0x1fU);
        c->aspsr_gl1 = (c->aspsr_gl1 | 1ULL) & 0xffffffffULL;
        *out_enter_target = c->gxf_enter;
        ok = true;
    }
    pthread_mutex_unlock(&state->lock);
    return ok;
}

bool vphone_t8110_ap_sysregs_exit_gxf(vphone_t8110_ap_sysregs_t *state,
                                      uint32_t cpu_id,
                                      uint64_t *out_pc,
                                      uint64_t *out_cpsr) {
    if (!state || cpu_id >= VPHONE_T8110_AP_SYSREGS_MAX_CPUS || !out_pc || !out_cpsr) return false;
    bool ok = false;
    pthread_mutex_lock(&state->lock);
    vphone_t8110_ap_cpu_sysregs_t *c = &state->cpus[cpu_id];
    if (state->profile.gxf && c->guarded && c->elr_gl1 != 0ULL) {
        c->guarded = false;
        atomic_store_explicit(&state->guarded_atomic[cpu_id], false, memory_order_release);
        c->gexit_count++;
        *out_pc = c->elr_gl1;
        *out_cpsr = state->profile.xnu_iokit
            ? (c->spsr_gl1 & 0xffffffffULL)
            : (c->spsr_gl1 & 0xffffffffULL & ~(1ULL << 22));
        ok = true;
    }
    pthread_mutex_unlock(&state->lock);
    return ok;
}

bool vphone_t8110_ap_sysregs_read_el2(vphone_t8110_ap_sysregs_t *state,
                                      uint32_t cpu_id,
                                      const vphone_t8110_sysreg_trap_t *trap,
                                      uint64_t *out_val) {
    if (!state || !trap || !out_val || !trap->is_read || cpu_id >= VPHONE_T8110_AP_SYSREGS_MAX_CPUS) {
        return false;
    }
    bool ok = false;
    pthread_mutex_lock(&state->lock);
    if (state->profile.el2) {
        vphone_t8110_ap_cpu_sysregs_t *c = &state->cpus[cpu_id];
        if (ap_sysreg_is(trap, 3U, 4U, 13U, 0U, 2U)) {
            /* S3_4_C13_C0_2 (TPIDR_EL2) */
            c->emulated_el2_ops++;
            c->reads_handled++;
            *out_val = c->tpidr_el2;
            ok = true;
        } else if (ap_sysreg_is(trap, 3U, 4U, 1U, 1U, 0U)) {
            /* S3_4_C1_C1_0 (HCR_EL2) */
            c->emulated_el2_ops++;
            c->reads_handled++;
            *out_val = c->hcr_el2;
            ok = true;
        }
    }
    pthread_mutex_unlock(&state->lock);
    return ok;
}

bool vphone_t8110_ap_sysregs_write_el2(vphone_t8110_ap_sysregs_t *state,
                                       uint32_t cpu_id,
                                       const vphone_t8110_sysreg_trap_t *trap,
                                       uint64_t val) {
    if (!state || !trap || trap->is_read || cpu_id >= VPHONE_T8110_AP_SYSREGS_MAX_CPUS) {
        return false;
    }
    bool ok = false;
    pthread_mutex_lock(&state->lock);
    if (state->profile.el2) {
        vphone_t8110_ap_cpu_sysregs_t *c = &state->cpus[cpu_id];
        if (ap_sysreg_is(trap, 3U, 4U, 13U, 0U, 2U)) {
            /* S3_4_C13_C0_2 (TPIDR_EL2) */
            c->tpidr_el2 = val;
            c->emulated_el2_ops++;
            c->writes_handled++;
            ok = true;
        } else if (ap_sysreg_is(trap, 3U, 4U, 1U, 1U, 0U)) {
            /* S3_4_C1_C1_0 (HCR_EL2) */
            c->hcr_el2 = val;
            c->emulated_el2_ops++;
            c->writes_handled++;
            ok = true;
        }
    }
    pthread_mutex_unlock(&state->lock);
    return ok;
}

bool vphone_t8110_ap_sysregs_capture_lower_exception(vphone_t8110_ap_sysregs_t *state,
                                                     uint32_t cpu_id,
                                                     uint64_t esr,
                                                     uint64_t elr,
                                                     uint64_t spsr,
                                                     uint64_t far) {
    if (!state || cpu_id >= VPHONE_T8110_AP_SYSREGS_MAX_CPUS) return false;
    pthread_mutex_lock(&state->lock);
    vphone_t8110_ap_cpu_sysregs_t *c = &state->cpus[cpu_id];
    c->esr_gl1 = esr;
    c->elr_gl1 = elr;
    c->spsr_gl1 = spsr;
    c->far_gl1 = far;
    pthread_mutex_unlock(&state->lock);
    return true;
}

bool vphone_t8110_ap_sysregs_snapshot_cpu(vphone_t8110_ap_sysregs_t *state,
                                          uint32_t cpu_id,
                                          vphone_t8110_ap_cpu_sysregs_t *out_cpu) {
    if (!state || !out_cpu || cpu_id >= VPHONE_T8110_AP_SYSREGS_MAX_CPUS) return false;
    pthread_mutex_lock(&state->lock);
    *out_cpu = state->cpus[cpu_id];
    pthread_mutex_unlock(&state->lock);
    return true;
}

int vphone_t8110_board_enable_ap_sysregs(vphone_t8110_board_t *board,
                                         const vphone_t8110_ap_sysregs_profile_t *profile_or_null) {
    if (!board) return -1;
    pthread_mutex_lock(&board->ap_sysregs.lock);
    board->ap_sysregs.profile = profile_or_null ? *profile_or_null : vphone_t8110_ap_sysregs_profile_full();
    memset(board->ap_sysregs.cpus, 0, sizeof(board->ap_sysregs.cpus));
    for (uint32_t i = 0U; i < VPHONE_T8110_AP_SYSREGS_MAX_CPUS; i++) {
        board->ap_sysregs.cpus[i].os_locked = true;
        atomic_store_explicit(&board->ap_sysregs.guarded_atomic[i], false, memory_order_release);
    }
    pthread_mutex_unlock(&board->ap_sysregs.lock);

    pthread_mutex_lock(&board->sysreg_lock);
    if (board->ap_sysregs_hook_handle >= 0 &&
        (uint32_t)board->ap_sysregs_hook_handle < VPHONE_T8110_MAX_SYSREG_HOOKS &&
        board->sysreg_hooks[board->ap_sysregs_hook_handle].active &&
        board->sysreg_hooks[board->ap_sysregs_hook_handle].fn == vphone_t8110_ap_sysregs_hook) {
        int existing = board->ap_sysregs_hook_handle;
        pthread_mutex_unlock(&board->sysreg_lock);
        return existing;
    }
    pthread_mutex_unlock(&board->sysreg_lock);

    int h = vphone_t8110_board_register_sysreg_hook(board, vphone_t8110_ap_sysregs_hook, &board->ap_sysregs);
    if (h >= 0) {
        pthread_mutex_lock(&board->sysreg_lock);
        board->ap_sysregs_hook_handle = h;
        pthread_mutex_unlock(&board->sysreg_lock);
    }
    return h;
}

vphone_t8110_ap_sysregs_t *vphone_t8110_board_ap_sysregs(vphone_t8110_board_t *board) {
    return board ? &board->ap_sysregs : NULL;
}
