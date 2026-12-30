#define _DARWIN_C_SOURCE
#include "vphone_hv_t8110_board.h"

#include <errno.h>
#include <mach/mach_time.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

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
    } else if (offset == VPHONE_T8110_AIC2_REG_EVENT) {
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

typedef struct {
    uint32_t stream_count;
    uint32_t fault_status;
    uint32_t fault_disabled;
    uint32_t fault_secondary;
    uint64_t fault_addr;
    uint32_t enabled_mask;
    uint32_t tcr[16];
    uint32_t ttbr[16];
    uint64_t generation;
} dart_bank_state_t;

static bool dart_bank_pending(const dart_bank_state_t *d) {
    return ((d->fault_status & 0x7fffU) & ~d->fault_disabled) != 0U;
}

static bool dart_bank_read(const dart_bank_state_t *d, uint64_t off, uint32_t width, uint64_t *out_val) {
    if (width != 4U || (off & 3ULL) != 0ULL) return false;
    uint32_t v = 0U;
    if (off == 0x8ULL) {
        v = (42U << 24) | (36U << 16) | (1U << 8);
    } else if (off == 0xcULL) {
        v = d->stream_count | (d->stream_count << 16);
    } else if (off == 0x80ULL) {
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
    } else if (off == 0xc00ULL || off == 0xc20ULL) {
        v = d->enabled_mask;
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
    if (off == 0x100ULL) {
        if ((v & 0x80000000U) != 0U) d->fault_status = 0U;
    } else if (off == 0x104ULL) {
        d->fault_disabled = v & 0x7fffU;
    } else if (off == 0x1c0ULL) {
        d->fault_secondary &= ~v;
    } else if (off == 0x80ULL) {
        uint32_t op = v >> 8;
        if (op != 0U && op != 1U) return false;
        if (op == 1U && (v & 0xffU) >= d->stream_count) return false;
        d->generation++;
    } else if (off == 0xc00ULL || off == 0xc20ULL) {
        uint32_t known = (d->stream_count >= 32U) ? UINT32_MAX : ((1U << d->stream_count) - 1U);
        if (off == 0xc00ULL && (v & ~known) != 0U) return false;
        if (off == 0xc00ULL) d->enabled_mask |= (v & known);
        else d->enabled_mask &= ~(v & known);
        d->generation++;
    } else if (off >= 0x1000ULL && off < 0x1400ULL) {
        uint32_t sid = (uint32_t)((off - 0x1000ULL) / 4ULL);
        if (sid >= d->stream_count || v > 1U) return false;
        d->tcr[sid] = v;
        d->generation++;
    } else if (off >= 0x1400ULL && off < 0x1800ULL) {
        uint32_t sid = (uint32_t)((off - 0x1400ULL) / 4ULL);
        if (sid >= d->stream_count || (v & 0xc0000002U) != 0U) return false;
        d->ttbr[sid] = v;
        d->generation++;
    } else {
        return false;
    }
    return true;
}

/* ==================== D16AP Board Struct ==================== */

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
    dart_bank_state_t     dart[VPHONE_T8110_DART_BANK_COUNT];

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

    /* Grounded D16AP /cpus/cpu0..5 cpu-impl-reg (+0x5000/+0x5008) & cpm-impl-reg (+0x9000/+0x9008). */
    uint64_t              cpu_impl_5000[VPHONE_T8110_CPU_CORE_COUNT];
    uint64_t              cpu_impl_5008[VPHONE_T8110_CPU_CORE_COUNT];
    uint64_t              cpm_impl_9000[VPHONE_T8110_CPM_CLUSTER_COUNT];
    uint64_t              cpm_impl_9008[VPHONE_T8110_CPM_CLUSTER_COUNT];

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

    if (find_cpu_impl_window(ipa, width, NULL, out_offset))
        return VPHONE_T8110_MMIO_CPU_IMPL;
    if (find_cpm_impl_window(ipa, width, NULL, out_offset))
        return VPHONE_T8110_MMIO_CPM_IMPL;

    if (range_contains(VPHONE_T8110_AIC_BASE, VPHONE_T8110_AIC_SIZE, ipa, width, out_offset))
        return VPHONE_T8110_MMIO_AIC;
    if (range_contains(VPHONE_T8110_UART0_BASE, VPHONE_T8110_UART0_SIZE, ipa, width, out_offset))
        return VPHONE_T8110_MMIO_UART0;
    if (range_contains(VPHONE_T8110_PMGR_BASE, VPHONE_T8110_PMGR_SIZE, ipa, width, out_offset))
        return VPHONE_T8110_MMIO_PMGR;

    if (range_contains(VPHONE_T8110_DART_DCP_BASE, VPHONE_T8110_DART_DCP_SIZE, ipa, width, out_offset))
        return VPHONE_T8110_MMIO_DART_DCP;
    if (range_contains(VPHONE_T8110_DART_DISP0_0_BASE, VPHONE_T8110_DART_DISP0_0_SIZE, ipa, width, out_offset))
        return VPHONE_T8110_MMIO_DART_DISP0_0;
    if (range_contains(VPHONE_T8110_DART_DISP0_1_BASE, VPHONE_T8110_DART_DISP0_1_SIZE, ipa, width, out_offset))
        return VPHONE_T8110_MMIO_DART_DISP0_1;

    if (range_contains(VPHONE_T8110_DCP0_BASE, VPHONE_T8110_DCP0_SIZE, ipa, width, out_offset))
        return VPHONE_T8110_MMIO_DCP0;
    if (range_contains(VPHONE_T8110_DCP1_BASE, VPHONE_T8110_DCP1_SIZE, ipa, width, out_offset))
        return VPHONE_T8110_MMIO_DCP1;
    if (range_contains(VPHONE_T8110_DISP0_BASE, VPHONE_T8110_DISP0_SIZE, ipa, width, out_offset))
        return VPHONE_T8110_MMIO_DISP0;
    if (range_contains(VPHONE_T8110_SMC0_BASE, VPHONE_T8110_SMC0_SIZE, ipa, width, out_offset))
        return VPHONE_T8110_MMIO_SMC0;

    return VPHONE_T8110_MMIO_NONE;
}

/* ==================== Lifecycle ==================== */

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
    b->dart[VPHONE_T8110_DART_BANK_DISP0_0].stream_count = 16U;
    b->dart[VPHONE_T8110_DART_BANK_DISP0_1].stream_count = 16U;
    b->gfx_epoch = 1ULL;
    b->dcp_epoch = 1ULL;
    b->display_epoch = 1ULL;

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
    pthread_mutex_unlock(&board->lock);

    board_apply_asc_irqs(board, k_gfx_asc_irqs, gfx_irqs);
    board_apply_asc_irqs(board, k_dcp_asc_irqs, dcp_irqs);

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
        if (width != 4U || (ipa & 3ULL) != 0ULL || !pmgr_find_addr(ipa, &gidx)) {
            record_unhandled(board, ipa);
            return false;
        }
        pthread_mutex_lock(&board->lock);
        uint32_t m = board->pmgr_modes[gidx];
        pthread_mutex_unlock(&board->lock);
        *out_val = (uint64_t)(m | (m << 4));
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
        if (width != 8U || (off & 7ULL) != 0ULL || (off != 0x5000ULL && off != 0x5008ULL) ||
            !find_cpu_impl_window(ipa, width, &core, &off)) {
            record_unhandled(board, ipa);
            return false;
        }
        pthread_mutex_lock(&board->lock);
        *out_val = (off == 0x5000ULL) ? board->cpu_impl_5000[core] : board->cpu_impl_5008[core];
        pthread_mutex_unlock(&board->lock);
        return true;
    }
    case VPHONE_T8110_MMIO_CPM_IMPL: {
        uint32_t cluster = 0U;
        if (width != 8U || (off & 7ULL) != 0ULL || (off != 0x9000ULL && off != 0x9008ULL) ||
            !find_cpm_impl_window(ipa, width, &cluster, &off)) {
            record_unhandled(board, ipa);
            return false;
        }
        pthread_mutex_lock(&board->lock);
        *out_val = (off == 0x9000ULL) ? board->cpm_impl_9000[cluster] : board->cpm_impl_9008[cluster];
        pthread_mutex_unlock(&board->lock);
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
        uint32_t mode = (uint32_t)(val & 0xfULL);
        if (width != 4U || (ipa & 3ULL) != 0ULL || !pmgr_find_addr(ipa, &gidx) ||
            val > 0xffULL || !(mode == 0U || mode == 4U || mode == 15U)) {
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
        if (width != 8U || (off & 7ULL) != 0ULL || (off != 0x5000ULL && off != 0x5008ULL) ||
            !find_cpu_impl_window(ipa, width, &core, &off)) {
            record_unhandled(board, ipa);
            return false;
        }
        pthread_mutex_lock(&board->lock);
        if (off == 0x5000ULL) board->cpu_impl_5000[core] = val;
        else board->cpu_impl_5008[core] = val;
        pthread_mutex_unlock(&board->lock);
        return true;
    }
    case VPHONE_T8110_MMIO_CPM_IMPL: {
        uint32_t cluster = 0U;
        if (width != 8U || (off & 7ULL) != 0ULL || (off != 0x9000ULL && off != 0x9008ULL) ||
            !find_cpm_impl_window(ipa, width, &cluster, &off)) {
            record_unhandled(board, ipa);
            return false;
        }
        pthread_mutex_lock(&board->lock);
        if (off == 0x9000ULL) board->cpm_impl_9000[cluster] = val;
        else board->cpm_impl_9008[cluster] = val;
        pthread_mutex_unlock(&board->lock);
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

void vphone_t8110_ap_sysregs_init(vphone_t8110_ap_sysregs_t *state,
                                  const vphone_t8110_ap_sysregs_profile_t *profile) {
    if (!state) return;
    memset(state, 0, sizeof(*state));
    pthread_mutex_init(&state->lock, NULL);
    state->profile = profile ? *profile : vphone_t8110_ap_sysregs_profile_full();
    for (uint32_t i = 0U; i < VPHONE_T8110_AP_SYSREGS_MAX_CPUS; i++) {
        state->cpus[i].os_locked = true;
        atomic_init(&state->guarded_atomic[i], false);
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
    }
    if (p->hid) {
        if (ap_sysreg_is(t, 3U, 0U, 15U, 0U, 1U)) { *out_val = c->ehid0; return true; }
        if (ap_sysreg_is(t, 3U, 0U, 15U, 4U, 1U)) { *out_val = c->ehid4; return true; }
        if (ap_sysreg_is(t, 3U, 0U, 15U, 10U, 1U)) { *out_val = c->ehid10; return true; }
        if (ap_sysreg_is(t, 3U, 4U, 15U, 0U, 3U)) { *out_val = c->hid_aux; return true; }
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
    if (p->xnu_bootstrap) {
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

static bool ap_sysregs_write_locked(const vphone_t8110_ap_sysregs_profile_t *p,
                                    vphone_t8110_ap_cpu_sysregs_t *c,
                                    const vphone_t8110_sysreg_trap_t *t,
                                    uint64_t val) {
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
    }
    if (p->hid) {
        if (ap_sysreg_is(t, 3U, 0U, 15U, 0U, 1U)) { c->ehid0 = val; return true; }
        if (ap_sysreg_is(t, 3U, 0U, 15U, 4U, 1U)) { c->ehid4 = val; return true; }
        if (ap_sysreg_is(t, 3U, 0U, 15U, 10U, 1U)) { c->ehid10 = val; return true; }
        if (ap_sysreg_is(t, 3U, 4U, 15U, 0U, 3U)) { c->hid_aux = val; return true; }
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
    if (p->xnu_bootstrap) {
        if (ap_sysreg_is(t, 3U, 4U, 15U, 2U, 2U)) { c->ctrr_lock = val; return true; }
        if (ap_sysreg_is(t, 3U, 4U, 15U, 2U, 3U)) { c->ctrr_lower = val; return true; }
        if (ap_sysreg_is(t, 3U, 4U, 15U, 2U, 4U)) { c->ctrr_upper = val; return true; }
        if (ap_sysreg_is(t, 3U, 4U, 15U, 2U, 5U)) { c->ctrr_ctl = val; return true; }
    }
    if (p->xnu_iokit) {
        if (ap_sysreg_is(t, 3U, 5U, 15U, 1U, 1U))  { c->ipi_sr &= ~val; return true; }
        if (ap_sysreg_is(t, 3U, 5U, 15U, 3U, 1U))  { c->ipi_cr = val; return true; }
        if (ap_sysreg_is(t, 3U, 5U, 15U, 0U, 0U) || ap_sysreg_is(t, 3U, 5U, 15U, 0U, 1U)) { return true; }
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
    pthread_mutex_lock(&state->lock);
    vphone_t8110_ap_cpu_sysregs_t *c = &state->cpus[trap->cpu_id];
    if (trap->is_read) {
        ok = ap_sysregs_read_locked(&state->profile, c, trap, inout_val);
        if (ok) c->reads_handled++;
    } else {
        ok = ap_sysregs_write_locked(&state->profile, c, trap, *inout_val);
        if (ok) c->writes_handled++;
    }
    pthread_mutex_unlock(&state->lock);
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
