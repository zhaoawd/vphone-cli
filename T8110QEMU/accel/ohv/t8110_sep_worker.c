/*
 * Standalone OpenSEP (PLATFORM=t8110) Hypervisor.framework Worker Process
 *
 * Spawned via posix_spawn by QEMU + OHV (-M t8110) so Hypervisor.framework
 * runs in a clean single-VM process with shared AP DRAM, Work RAM, TZ0/SEPOS
 * runtime window (aliased at 0x0600_0000 and 0x3_4000_0000), dart-sep, SIDP
 * warm-boot word (0x2_3D2E_4804), and AKF Mailbox (0x3025_0000).
 *
 * Requires ONLY the public com.apple.security.hypervisor entitlement (Full SIP).
 */

#ifndef _DARWIN_C_SOURCE
#define _DARWIN_C_SOURCE
#endif
#include "ohv-sep-ipc.h"

#include <Hypervisor/Hypervisor.h>
#include <errno.h>
#include <fcntl.h>
#include <mach/mach_time.h>
#include <os/object.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/event.h>
#include <sys/mman.h>
#include <unistd.h>

#define T8110_SEP_ROM_IPA        0x02000000ULL
#define T8110_SEP_ROM_WINDOW     0x00050000ULL
#define T8110_SEP_EARLY_IPA      0x04010000ULL
#define T8110_SEP_EARLY_SIZE     0x00010000ULL
#define T8110_SEP_RAM_IPA        0x04020000ULL
#define T8110_SEP_RAM_SIZE       0x00030000ULL
#define T8110_SEP_TZ0_IPA        0x06000000ULL
#define T8110_SEP_RUNTIME_IPA    0x340000000ULL
#define T8110_SEP_RUNTIME_SIZE   0x08000000ULL /* 128 MiB */

#define T8110_SEP_ACFG_IPA       0x00400000ULL
#define T8110_SEP_PLAT_MMIO_IPA  0x30400000ULL
#define T8110_SEP_CFG_SINK_IPA   0x30600000ULL
#define T8110_SEP_VSTR_LOW_IPA   0x00020000ULL
#define T8110_SEP_VSTR_HIGH_IPA  0x30020000ULL
#define T8110_SEP_MBOX_IPA       0x30250000ULL
#define T8110_SEP_MBOX_V4_IPA    0x25e050000ULL
#define T8110_SEP_MBOX_SIZE      0x00004000ULL
#define T8110_SEP_BOOT_PLAT_IPA  0x25c200000ULL
#define T8110_SEP_ASC_IPA        0x25e400000ULL
#define T8110_SEP_ASC_SIZE       0x0006c000ULL
#define T8110_SIDP_WARM_IPA      0x23d2e4804ULL
#define T8110_DART_SEP_IPA       0x25d2c0000ULL

#define SEP_STORAGE_SIZE         (512U * 1024U)
#define MAX_MMIO_PAGES           128
#define MAX_SYSREG_SLOTS         128

typedef struct {
    uint64_t page;
    uint8_t  data[0x4000];
    bool     used;
} MMIOPage;

typedef struct {
    uint32_t key;
    uint64_t val;
    bool     used;
} SysRegSlot;

typedef struct {
    OHVSEPSharedState *shm;
    uint8_t           *rom_mem;
    uint8_t           *early_mem;
    uint8_t           *ram_mem;
    uint8_t           *tz0_shared;
    uint8_t           *ap_dram;
    uint8_t           *work_ram;
    uint8_t           *storage;
    uint32_t           vstr_en;
    uint32_t           vstr_done;
    uint32_t           iop_int_mask;
    uint32_t           kic_glb_cfg;
    uint32_t           kic_tmr0_en;
    uint32_t           kic_tmr1_en;
    uint32_t           kic_tmr0_mask;
    uint32_t           kic_tmr1_mask;
    uint32_t           kic_irq_en[4];
    uint8_t            v4_iop_recv_reg[16];
    uint8_t            v4_ap_send_reg[16];
    int                rx_pipe_rd;
    int                tx_pipe_wr;
    MMIOPage           pages[MAX_MMIO_PAGES];
    SysRegSlot         sregs[MAX_SYSREG_SLOTS];
} SEPWorkerCtx;

static uint64_t sep_mbox_read(SEPWorkerCtx *c, uint64_t off, unsigned sz)
{
    uint64_t val = 0;
    bool popped = false;
    pthread_mutex_lock(&c->shm->lock);
    OHVSEPMboxQueue *rx = &c->shm->mbox[1]; /* AP -> SEP */
    OHVSEPMboxQueue *tx = &c->shm->mbox[0]; /* SEP -> AP */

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
        val = (tx->count >= OHV_SEP_MBOX_Q_CAP) ? ((1U << 16) | (15U << 20)) : (1U << 17);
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
    pthread_mutex_unlock(&c->shm->lock);
    if (popped) {
        notify_pipe(c->tx_pipe_wr);
    }
    return val;
}

static void sep_push_msg_to_ap(SEPWorkerCtx *c, uint64_t lo, uint64_t hi)
{
    /* Keep the current store in flight until the AP makes room. Never wait
     * under the shared mutex: the AP needs it to receive and wake us. */
    for (;;) {
        if (atomic_load(&c->shm->quit)) {
            return;
        }
        pthread_mutex_lock(&c->shm->lock);
        bool sent = mbox_push_locked(&c->shm->mbox[0], lo, hi);
        pthread_mutex_unlock(&c->shm->lock);
        if (sent) {
            break;
        }
        if (sep_poll_pipe(c->rx_pipe_rd, 50) < 0) {
            atomic_store(&c->shm->worker_rc, -7);
            return;
        }
    }
    uint64_t n = atomic_fetch_add(&c->shm->sep_to_ap_msgs, 1) + 1;
    if (n == 1) {
        atomic_store(&c->shm->sep_ready, true);
    }
    if (hi == 0xddeeaaddbbeeeeffULL || lo == 0xddeeaaddbbeeeeffULL) {
        atomic_store(&c->shm->sep_panicked, true);
        fprintf(stderr, "\n[T8110-SEP] OpenSEP panic frame: lo=0x%llx hi=0x%llx\n",
                (unsigned long long)lo, (unsigned long long)hi);
    }
    notify_pipe(c->tx_pipe_wr);
}

static void sep_mbox_write(SEPWorkerCtx *c, uint64_t off, uint64_t val, unsigned sz)
{
    bool push = false;
    uint64_t out_lo = 0, out_hi = 0;

    pthread_mutex_lock(&c->shm->lock);
    OHVSEPMboxQueue *rx = &c->shm->mbox[1];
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
    pthread_mutex_unlock(&c->shm->lock);

    if (push) {
        sep_push_msg_to_ap(c, out_lo, out_hi);
    }
}

static uint8_t *sep_gpa_ptr(SEPWorkerCtx *c, uint64_t ipa, size_t len)
{
    if (ipa >= T8110_SEP_ROM_IPA && ipa + len <= T8110_SEP_ROM_IPA + T8110_SEP_ROM_WINDOW) {
        return c->rom_mem + (ipa - T8110_SEP_ROM_IPA);
    }
    if (ipa >= T8110_SEP_EARLY_IPA && ipa + len <= T8110_SEP_EARLY_IPA + T8110_SEP_EARLY_SIZE) {
        return c->early_mem + (ipa - T8110_SEP_EARLY_IPA);
    }
    if (ipa >= T8110_SEP_RAM_IPA && ipa + len <= T8110_SEP_RAM_IPA + T8110_SEP_RAM_SIZE) {
        return c->ram_mem + (ipa - T8110_SEP_RAM_IPA);
    }
    if (ipa >= T8110_SEP_TZ0_IPA && ipa + len <= T8110_SEP_TZ0_IPA + T8110_SEP_RUNTIME_SIZE) {
        return c->tz0_shared + (ipa - T8110_SEP_TZ0_IPA);
    }
    if (ipa >= T8110_SEP_RUNTIME_IPA && ipa + len <= T8110_SEP_RUNTIME_IPA + T8110_SEP_RUNTIME_SIZE) {
        return c->tz0_shared + (ipa - T8110_SEP_RUNTIME_IPA);
    }
    if (c->work_ram && ipa >= c->shm->work_ram_base &&
        ipa + len <= c->shm->work_ram_base + c->shm->work_ram_size) {
        return c->work_ram + (ipa - c->shm->work_ram_base);
    }
    if (c->ap_dram && ipa >= c->shm->ap_dram_base &&
        ipa + len <= c->shm->ap_dram_base + c->shm->ap_dram_size) {
        return c->ap_dram + (ipa - c->shm->ap_dram_base);
    }
    /* Translate 36-bit dart-sep SID 0 IOVAs into AP DRAM when dart-sep translation is active */
    if (c->ap_dram && ipa < 0x1000000000ULL && ((ipa & 0x3fffULL) + len <= 0x4000ULL)) {
        uint32_t tcr = 0, ttbr = 0;
        pthread_mutex_lock(&c->shm->lock);
        tcr = c->shm->dart_sep_tcr[0];
        ttbr = c->shm->dart_sep_ttbr[0];
        pthread_mutex_unlock(&c->shm->lock);
        if ((tcr & 2U) == 0U && (ttbr & 1U) != 0U) {
            uint64_t tbl_pa = ((uint64_t)(ttbr >> 2) & 0xfffffffULL) << 14;
            int start_lvl = (tcr & 8U) ? 0 : 1;
            static const int shifts[3] = { 36, 25, 14 };
            bool ok = true;
            for (int lvl = start_lvl; lvl < 3; lvl++) {
                uint64_t idx = (ipa >> shifts[lvl]) & 0x7ffULL;
                uint64_t epa = tbl_pa + idx * 8ULL;
                if (epa < c->shm->ap_dram_base ||
                    epa + 8ULL > c->shm->ap_dram_base + c->shm->ap_dram_size) {
                    ok = false;
                    break;
                }
                uint64_t entry = 0;
                memcpy(&entry, c->ap_dram + (epa - c->shm->ap_dram_base), 8);
                if ((entry & 1ULL) == 0ULL) {
                    ok = false;
                    break;
                }
                tbl_pa = (entry << 4) & 0x3ffffffc000ULL;
            }
            if (ok) {
                uint64_t pa = tbl_pa | (ipa & 0x3fffULL);
                if (pa >= c->shm->ap_dram_base &&
                    pa + len <= c->shm->ap_dram_base + c->shm->ap_dram_size) {
                    return c->ap_dram + (pa - c->shm->ap_dram_base);
                }
            }
        }
    }
    return NULL;
}

static bool sep_va_to_ipa(SEPWorkerCtx *c, hv_vcpu_t vcpu, uint64_t va, uint64_t *out_ipa)
{
    uint64_t sctlr = 0;
    hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_SCTLR_EL1, &sctlr);
    if ((sctlr & 1ULL) == 0) {
        *out_ipa = va;
        return true;
    }
    uint64_t tcr = 0, ttbr = 0;
    hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_TCR_EL1, &tcr);
    bool upper = ((va >> 55) & 1ULL) != 0;
    hv_vcpu_get_sys_reg(vcpu, upper ? HV_SYS_REG_TTBR1_EL1 : HV_SYS_REG_TTBR0_EL1, &ttbr);
    uint64_t tg = upper ? ((tcr >> 30) & 3ULL) : ((tcr >> 14) & 3ULL);
    int gbits = ((upper && tg == 1ULL) || (!upper && tg == 2ULL)) ? 14 : 12;
    int stride = gbits - 3;
    int vabits = 64 - (int)(upper ? ((tcr >> 16) & 0x3fULL) : (tcr & 0x3fULL));
    int start = 3 - ((vabits - gbits + stride - 1) / stride) + 1;
    if (start < 0) {
        start = 0;
    }
    uint64_t mask = (gbits == 14) ? 0x0000ffffffffc000ULL : 0x0000fffffffff000ULL;
    uint64_t tbl = ttbr & mask;

    for (int lvl = start; lvl <= 3; lvl++) {
        int shift = gbits + (3 - lvl) * stride;
        int bits = (lvl == start) ? (vabits - shift) : stride;
        uint64_t idx = (va >> shift) & ((1ULL << bits) - 1ULL);
        uint8_t *ep = sep_gpa_ptr(c, tbl + idx * 8ULL, 8);
        if (!ep) {
            return false;
        }
        uint64_t d = 0;
        memcpy(&d, ep, 8);
        if ((d & 1ULL) == 0) {
            return false;
        }
        if (lvl == 3 || (d & 2ULL) == 0) {
            uint64_t bmask = (1ULL << shift) - 1ULL;
            *out_ipa = (d & 0x0000fffffffff000ULL & ~bmask) | (va & bmask);
            return true;
        }
        tbl = d & mask;
    }
    return false;
}

static MMIOPage *find_mmio_page(SEPWorkerCtx *c, uint64_t page)
{
    MMIOPage *empty = NULL;
    for (int i = 0; i < MAX_MMIO_PAGES; i++) {
        if (c->pages[i].used && c->pages[i].page == page) {
            return &c->pages[i];
        }
        if (!c->pages[i].used && !empty) {
            empty = &c->pages[i];
        }
    }
    if (empty) {
        empty->used = true;
        empty->page = page;
        memset(empty->data, 0, sizeof(empty->data));
    }
    return empty;
}

static SysRegSlot *find_sysreg_slot(SEPWorkerCtx *c, uint32_t key)
{
    SysRegSlot *empty = NULL;
    for (int i = 0; i < MAX_SYSREG_SLOTS; i++) {
        if (c->sregs[i].used && c->sregs[i].key == key) {
            return &c->sregs[i];
        }
        if (!c->sregs[i].used && !empty) {
            empty = &c->sregs[i];
        }
    }
    if (empty) {
        empty->used = true;
        empty->key = key;
        empty->val = 0;
    }
    return empty;
}

static void sep_vstr_exec(SEPWorkerCtx *c, uint64_t ring_pa)
{
    typedef struct __attribute__((packed)) {
        uint64_t addr;
        uint32_t len;
        uint16_t cnt;
        uint16_t flags;
    } VDesc;
    uint8_t *rp = sep_gpa_ptr(c, ring_pa, sizeof(VDesc) * 3);
    if (!rp || !c->storage) {
        c->vstr_done = 1;
        return;
    }
    VDesc d[3];
    memcpy(d, rp, sizeof(d));
    uint8_t *hdr = (d[0].len >= 16U) ? sep_gpa_ptr(c, d[0].addr, 16U) : NULL;
    uint8_t *buf = sep_gpa_ptr(c, d[1].addr, d[1].len);
    uint8_t *st  = (d[2].len >= 1U) ? sep_gpa_ptr(c, d[2].addr, 1U) : NULL;
    uint8_t rc = 1;
    if (hdr && buf) {
        uint32_t op = 0;
        uint64_t sec = 0;
        memcpy(&op, hdr, 4);
        memcpy(&sec, hdr + 8, 8);
        if (sec <= SEP_STORAGE_SIZE / 512ULL) {
            uint64_t off = sec * 512ULL;
            if (d[1].len <= SEP_STORAGE_SIZE - off) {
                if (op == 0) {
                    memcpy(buf, c->storage + off, d[1].len);
                } else {
                    memcpy(c->storage + off, buf, d[1].len);
                }
                rc = 0;
            }
        }
    }
    if (st) {
        *st = rc;
    }
    c->vstr_done = 1;
}

static inline bool is_sep_asc_v4_ipa(uint64_t ipa, uint64_t *out_off)
{
    if (ipa >= T8110_SEP_BOOT_PLAT_IPA && ipa < T8110_SEP_BOOT_PLAT_IPA + T8110_SEP_ASC_SIZE) {
        *out_off = ipa - T8110_SEP_BOOT_PLAT_IPA;
        return true;
    }
    if (ipa >= T8110_SEP_ASC_IPA && ipa < T8110_SEP_ASC_IPA + T8110_SEP_ASC_SIZE) {
        *out_off = ipa - T8110_SEP_ASC_IPA;
        return true;
    }
    return false;
}

static uint64_t sep_asc_v4_read(SEPWorkerCtx *c, uint64_t off, unsigned sz)
{
    if (off == 0x0044) return 0x10ULL;
    if (off == 0x0048) return 0x0ULL;
    if (off == 0x004c) return 0x1ULL;
    if (off == 0x080c) return c->kic_glb_cfg;
    if (off == 0x081c) {
        pthread_mutex_lock(&c->shm->lock);
        uint32_t rx_cnt = c->shm->mbox[1].count;
        pthread_mutex_unlock(&c->shm->lock);
        if (rx_cnt > 0 && !(c->iop_int_mask & (1U << 4))) {
            c->iop_int_mask |= (1U << 4);
            return 0x40000ULL; /* IRQ_IOP_NONEMPTY */
        }
        return 0ULL;
    }
    if (off >= 0x0a00 && off < 0x0a10 && (off & 3ULL) == 0ULL) {
        return ~c->kic_irq_en[(off - 0x0a00) >> 2];
    }
    if (off >= 0x0a80 && off < 0x0a90 && (off & 3ULL) == 0ULL) {
        return ~c->kic_irq_en[(off - 0x0a80) >> 2];
    }
    if (off == 0x0c00) return c->kic_tmr0_en;
    if (off == 0x0c04) return c->kic_tmr1_en;
    if (off == 0x0c10 || off == 0x0c18) return c->kic_tmr0_mask;
    if (off == 0x0c14 || off == 0x0c1c) return c->kic_tmr1_mask;
    if (off == 0x10030) {
        uint64_t t = mach_absolute_time();
        return (sz == 8) ? t : (uint32_t)t;
    }
    if (off == 0x10038) return mach_absolute_time() >> 32;

    /* V4 IOP_MAILBOX at +0x4100 */
    if (off >= 0x4100 && off <= 0x4840) {
        uint64_t moff = off - 0x4100;
        if (moff == 0x00 || moff == 0x04) {
            return c->iop_int_mask;
        }
        if (moff == 0x08 || moff == 0x10) {
            pthread_mutex_lock(&c->shm->lock);
            uint32_t cnt = c->shm->mbox[1].count;
            pthread_mutex_unlock(&c->shm->lock);
            uint32_t c4 = cnt < 15U ? cnt : 15U;
            return 1ULL | ((cnt == 0U) ? (1ULL << 17) : ((uint64_t)c4 << 20));
        }
        if (moff == 0x0c || moff == 0x14) {
            pthread_mutex_lock(&c->shm->lock);
            uint32_t cnt = c->shm->mbox[0].count;
            pthread_mutex_unlock(&c->shm->lock);
            uint32_t c4 = cnt < 15U ? cnt : 15U;
            return 1ULL | ((cnt == 0U) ? (1ULL << 17) : ((uint64_t)c4 << 20)) |
                   (cnt >= OHV_SEP_MBOX_Q_CAP ? (1ULL << 16) : 0);
        }
        if (moff >= 0x710 && moff <= 0x71c) {
            bool popped = false;
            if (moff == 0x710) {
                uint64_t lo = 0, hi = 0;
                pthread_mutex_lock(&c->shm->lock);
                popped = mbox_pop_locked(&c->shm->mbox[1], &lo, &hi);
                uint32_t rem = c->shm->mbox[1].count;
                pthread_mutex_unlock(&c->shm->lock);
                if (!popped) {
                    memset(c->v4_iop_recv_reg, 0, sizeof(c->v4_iop_recv_reg));
                    uint32_t empty_fl = (1U << 17);
                    memcpy(c->v4_iop_recv_reg + 12, &empty_fl, 4);
                } else {
                    uint32_t c4 = (rem < 15U ? rem : 15U) << 20;
                    hi = (hi & 0x00000000ffffffffULL) | ((uint64_t)c4 << 32);
                    memcpy(c->v4_iop_recv_reg, &lo, 8);
                    memcpy(c->v4_iop_recv_reg + 8, &hi, 8);
                }
            }
            if (popped) {
                notify_pipe(c->tx_pipe_wr);
            }
            uint64_t ret = 0;
            size_t rlen = sz <= (0x720 - moff) ? sz : (size_t)(0x720 - moff);
            memcpy(&ret, c->v4_iop_recv_reg + (moff - 0x710), rlen);
            return ret;
        }
    }
    return 0ULL;
}

static void sep_asc_v4_write(SEPWorkerCtx *c, uint64_t off, uint64_t val, unsigned sz)
{
    if (off == 0x080c) { c->kic_glb_cfg = (uint32_t)val; return; }
    if (off >= 0x0a00 && off < 0x0a10 && (off & 3ULL) == 0ULL) {
        c->kic_irq_en[(off - 0x0a00) >> 2] &= ~(uint32_t)val;
        return;
    }
    if (off >= 0x0a80 && off < 0x0a90 && (off & 3ULL) == 0ULL) {
        c->kic_irq_en[(off - 0x0a80) >> 2] |= (uint32_t)val;
        return;
    }
    if (off == 0x0c00) { c->kic_tmr0_en = (uint32_t)val; return; }
    if (off == 0x0c04) { c->kic_tmr1_en = (uint32_t)val; return; }
    if (off == 0x0c10) { c->kic_tmr0_mask |= (uint32_t)val; return; }
    if (off == 0x0c18) { c->kic_tmr0_mask &= ~(uint32_t)val; return; }
    if (off == 0x0c14) { c->kic_tmr1_mask |= (uint32_t)val; return; }
    if (off == 0x0c1c) { c->kic_tmr1_mask &= ~(uint32_t)val; return; }

    if (off >= 0x4100 && off <= 0x4840) {
        uint64_t moff = off - 0x4100;
        if (moff == 0x00) { c->iop_int_mask |= (uint32_t)val; return; }
        if (moff == 0x04) { c->iop_int_mask &= ~(uint32_t)val; return; }
        if (moff >= 0x720 && moff <= 0x72c) {
            size_t roff = (size_t)(moff - 0x720);
            if (roff + sz <= sizeof(c->v4_ap_send_reg)) {
                memcpy(c->v4_ap_send_reg + roff, &val, sz);
                if (roff + sz == 16) {
                    uint64_t lo = 0, hi = 0;
                    memcpy(&lo, c->v4_ap_send_reg, 8);
                    memcpy(&hi, c->v4_ap_send_reg + 8, 8);
                    sep_push_msg_to_ap(c, lo, hi);
                }
            }
        }
    }
}

static uint64_t sep_mmio_read(SEPWorkerCtx *c, uint64_t ipa, unsigned sz)
{
    uint64_t asc_off = 0;
    if (is_sep_asc_v4_ipa(ipa, &asc_off)) {
        return sep_asc_v4_read(c, asc_off, sz);
    }
    if ((ipa >= T8110_SEP_MBOX_IPA && ipa < T8110_SEP_MBOX_IPA + T8110_SEP_MBOX_SIZE) ||
        (ipa >= T8110_SEP_MBOX_V4_IPA && ipa < T8110_SEP_MBOX_V4_IPA + T8110_SEP_MBOX_SIZE)) {
        uint64_t base = (ipa >= T8110_SEP_MBOX_V4_IPA) ? T8110_SEP_MBOX_V4_IPA : T8110_SEP_MBOX_IPA;
        return sep_mbox_read(c, ipa - base, sz);
    }
    if (ipa == T8110_SIDP_WARM_IPA) {
        return atomic_load(&c->shm->warm_boot_word);
    }
    if (ipa >= T8110_DART_SEP_IPA && ipa < T8110_DART_SEP_IPA + 0x4000ULL) {
        uint64_t off = ipa - T8110_DART_SEP_IPA;
        uint32_t v = 0;
        pthread_mutex_lock(&c->shm->lock);
        if (off >= 0x1000 && off < 0x1040 && ((off & 3) == 0)) {
            v = c->shm->dart_sep_tcr[(off - 0x1000) / 4] & ~8U;
        } else if (off >= 0x1400 && off < 0x1440 && ((off & 3) == 0)) {
            unsigned sid = (unsigned)((off - 0x1400) / 4);
            uint32_t tcr = c->shm->dart_sep_tcr[sid];
            v = c->shm->dart_sep_ttbr[sid];
            if ((tcr & 8U) != 0U && (v & 1U) != 0U && c->ap_dram) {
                uint64_t l0_pa = ((uint64_t)(v >> 2) & 0xfffffffULL) << 14;
                if (l0_pa >= c->shm->ap_dram_base &&
                    l0_pa + 8ULL <= c->shm->ap_dram_base + c->shm->ap_dram_size) {
                    uint64_t l0e = 0;
                    memcpy(&l0e, c->ap_dram + (l0_pa - c->shm->ap_dram_base), 8);
                    if (l0e & 1ULL) {
                        uint64_t l1_pa = (l0e << 4) & 0x3ffffffc000ULL;
                        v = (uint32_t)((((l1_pa >> 14) & 0xfffffffULL) << 2) | 1ULL);
                    }
                }
            }
        }
        pthread_mutex_unlock(&c->shm->lock);
        return v;
    }
    if ((ipa >= T8110_SEP_ACFG_IPA && ipa < T8110_SEP_ACFG_IPA + 0x4000ULL) ||
        (ipa >= T8110_SEP_PLAT_MMIO_IPA && ipa < T8110_SEP_PLAT_MMIO_IPA + 0x4000ULL)) {
        uint64_t o = ipa & 0x3fffULL;
        uint64_t ecid = c->shm->ecid ? c->shm->ecid : 0x00008A1C5BDE173EULL;
        if (o == 0x00) return 0x32b3ULL;
        if (o == 0x08 || o == 0x0c) return 0ULL;
        if (o == 0x10) return 0x11ULL;
        if (o == 0x14) return 0x90ULL;
        if (o == 0x18) return ecid & 0xffffffffULL;
        if (o == 0x1c) return ecid >> 32;
        if (o == 0x2c) return 1ULL;
        if (o == 0x38) return (uint64_t)arc4random();
        if (o == 0x6f0) return 0x8110ULL;
        return 0ULL;
    }
    if ((ipa >= T8110_SEP_VSTR_LOW_IPA && ipa < T8110_SEP_VSTR_LOW_IPA + 0x4000ULL) ||
        (ipa >= T8110_SEP_VSTR_HIGH_IPA && ipa < T8110_SEP_VSTR_HIGH_IPA + 0x4000ULL)) {
        uint64_t o = ipa & 0x3fffULL;
        if (o == 0x00) return 1ULL;
        if (o == 0x04) return 2ULL;
        if (o == 0x08) return 0x100ULL;
        if (o == 0x10) return c->vstr_done;
        if (o == 0x100) return SEP_STORAGE_SIZE / 512ULL;
        if (o == 0x114) return 512ULL;
        if (o == 0x400) return c->vstr_en;
        return 0ULL;
    }

    MMIOPage *pg = find_mmio_page(c, ipa & ~0x3fffULL);
    uint64_t v = 0;
    if (pg && (ipa & 0x3fffULL) + sz <= sizeof(pg->data)) {
        memcpy(&v, pg->data + (ipa & 0x3fffULL), sz);
    }
    return v;
}

static void sep_mmio_write(SEPWorkerCtx *c, uint64_t ipa, uint64_t val, unsigned sz)
{
    uint64_t asc_off = 0;
    if (is_sep_asc_v4_ipa(ipa, &asc_off)) {
        sep_asc_v4_write(c, asc_off, val, sz);
        return;
    }
    if ((ipa >= T8110_SEP_MBOX_IPA && ipa < T8110_SEP_MBOX_IPA + T8110_SEP_MBOX_SIZE) ||
        (ipa >= T8110_SEP_MBOX_V4_IPA && ipa < T8110_SEP_MBOX_V4_IPA + T8110_SEP_MBOX_SIZE)) {
        uint64_t base = (ipa >= T8110_SEP_MBOX_V4_IPA) ? T8110_SEP_MBOX_V4_IPA : T8110_SEP_MBOX_IPA;
        sep_mbox_write(c, ipa - base, val, sz);
        return;
    }
    if (ipa == T8110_SIDP_WARM_IPA) {
        atomic_store(&c->shm->warm_boot_word, (uint32_t)val);
        return;
    }
    if ((ipa >= T8110_SEP_VSTR_LOW_IPA && ipa < T8110_SEP_VSTR_LOW_IPA + 0x4000ULL) ||
        (ipa >= T8110_SEP_VSTR_HIGH_IPA && ipa < T8110_SEP_VSTR_HIGH_IPA + 0x4000ULL)) {
        uint64_t o = ipa & 0x3fffULL;
        if (o == 0x400) {
            c->vstr_en = (uint32_t)val;
        } else if (o == 0x408) {
            sep_vstr_exec(c, val);
        }
        return;
    }
    MMIOPage *pg = find_mmio_page(c, ipa & ~0x3fffULL);
    if (pg && (ipa & 0x3fffULL) + sz <= sizeof(pg->data)) {
        memcpy(pg->data + (ipa & 0x3fffULL), &val, sz);
    }
}

static inline uint64_t get_gpr(hv_vcpu_t vcpu, unsigned rt)
{
    if (rt >= 31U) {
        return 0ULL;
    }
    uint64_t v = 0;
    hv_vcpu_get_reg(vcpu, (hv_reg_t)(HV_REG_X0 + rt), &v);
    return v;
}

static inline void set_gpr(hv_vcpu_t vcpu, unsigned rt, uint64_t v)
{
    if (rt < 31U) {
        hv_vcpu_set_reg(vcpu, (hv_reg_t)(HV_REG_X0 + rt), v);
    }
}

static void sep_handle_dabort(SEPWorkerCtx *c, hv_vcpu_t vcpu, const hv_vcpu_exit_t *ex, uint64_t pc)
{
    uint64_t syn = ex->exception.syndrome;
    uint64_t ipa = ex->exception.physical_address;
    bool isv = ((syn >> 24) & 1ULL) != 0;

    if (isv) {
        unsigned sz = 1U << ((syn >> 22) & 3ULL);
        bool wnr = ((syn >> 6) & 1ULL) != 0;
        unsigned srt = (unsigned)((syn >> 16) & 0x1fULL);
        if (wnr) {
            sep_mmio_write(c, ipa, get_gpr(vcpu, srt), sz);
        } else {
            set_gpr(vcpu, srt, sep_mmio_read(c, ipa, sz));
        }
        return;
    }

    uint64_t pc_ipa = 0;
    uint32_t w = 0;
    if (sep_va_to_ipa(c, vcpu, pc, &pc_ipa)) {
        uint8_t *ip = sep_gpa_ptr(c, pc_ipa, 4);
        if (ip) {
            memcpy(&w, ip, 4);
        }
    }

    bool is_mb = (ipa >= T8110_SEP_MBOX_IPA && ipa < T8110_SEP_MBOX_IPA + T8110_SEP_MBOX_SIZE) ||
                 (ipa >= T8110_SEP_MBOX_V4_IPA && ipa < T8110_SEP_MBOX_V4_IPA + T8110_SEP_MBOX_SIZE);
    uint64_t mb_off = ipa & 0x3fffULL;

    if ((w & 0x7e000000U) == 0x28000000U) {
        uint32_t opc = (w >> 30) & 3U;
        uint32_t mode = (w >> 23) & 3U;
        if (opc == 0U || opc == 2U) {
            unsigned sz = (opc == 2U) ? 8U : 4U;
            bool load = ((w >> 22) & 1U) != 0;
            unsigned rt1 = w & 31U;
            unsigned rt2 = (w >> 10) & 31U;
            unsigned rn = (w >> 5) & 31U;
            int64_t wb = (mode == 1U || mode == 3U)
                ? ((int64_t)((int32_t)(w << 10) >> 25) * (int64_t)sz)
                : 0;
            uint64_t rn_base = (wb && rn < 31U) ? get_gpr(vcpu, rn) : 0ULL;

            if (is_mb && sz == 8U && load && mb_off == 0x100) {
                uint64_t lo = 0, hi = 0;
                pthread_mutex_lock(&c->shm->lock);
                bool ok = mbox_pop_locked(&c->shm->mbox[1], &lo, &hi);
                pthread_mutex_unlock(&c->shm->lock);
                set_gpr(vcpu, rt1, lo);
                set_gpr(vcpu, rt2, hi);
                if (ok) {
                    notify_pipe(c->tx_pipe_wr);
                }
            } else if (is_mb && sz == 8U && !load && mb_off == 0x200) {
                sep_push_msg_to_ap(c, get_gpr(vcpu, rt1), get_gpr(vcpu, rt2));
            } else if (load) {
                set_gpr(vcpu, rt1, sep_mmio_read(c, ipa, sz));
                set_gpr(vcpu, rt2, sep_mmio_read(c, ipa + sz, sz));
            } else {
                sep_mmio_write(c, ipa, get_gpr(vcpu, rt1), sz);
                sep_mmio_write(c, ipa + sz, get_gpr(vcpu, rt2), sz);
            }
            if (wb && rn < 31U) {
                set_gpr(vcpu, rn, (uint64_t)((int64_t)rn_base + wb));
            }
            return;
        }
    }

    if ((w & 0x3b200000U) == 0x38000000U) {
        bool load = (((w >> 22) & 3U) != 0);
        unsigned sz = 1U << ((w >> 30) & 3U);
        unsigned rt1 = w & 31U;
        unsigned rn = (w >> 5) & 31U;
        int64_t wb = (!((w >> 24) & 1U) && (((w >> 10) & 3U) == 1U || ((w >> 10) & 3U) == 3U))
            ? (int64_t)((int32_t)(w << 11) >> 23)
            : 0;
        uint64_t rn_base = (wb && rn < 31U) ? get_gpr(vcpu, rn) : 0ULL;
        if (load) {
            set_gpr(vcpu, rt1, sep_mmio_read(c, ipa, sz));
        } else {
            sep_mmio_write(c, ipa, get_gpr(vcpu, rt1), sz);
        }
        if (wb && rn < 31U) {
            set_gpr(vcpu, rn, (uint64_t)((int64_t)rn_base + wb));
        }
    }
}

static uint8_t *read_file_bytes(const char *path, size_t *out_len)
{
    FILE *f = fopen(path, "rb");
    if (!f) {
        return NULL;
    }
    fseek(f, 0, SEEK_END);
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

/* hv_vcpu_run can outlive the AP without returning to the WFI loop. Watch
 * the AP's writer independently. EV_CLEAR leaves wakeup bytes for the vCPU. */
static void *watch_ap_pipe(void *opaque)
{
    int kq = (int)(intptr_t)opaque;
    struct kevent event;
    for (;;) {
        int n = kevent(kq, NULL, 0, &event, 1, NULL);
        if (n < 0 && errno == EINTR) {
            continue;
        }
        if (n < 0 || (event.flags & (EV_EOF | EV_ERROR))) {
            /* The AP keeps its writer open until it has reaped this worker.
             * No other process can recover the VM or a peer-owned mutex. */
            _exit(EXIT_FAILURE);
        }
    }
}

static bool watch_ap(int fd)
{
    int kq = kqueue();
    if (kq < 0) {
        return false;
    }
    struct kevent change;
    EV_SET(&change, fd, EVFILT_READ, EV_ADD | EV_CLEAR, 0, 0, NULL);
    pthread_t thread;
    if (kevent(kq, &change, 1, NULL, 0, NULL) < 0 ||
        pthread_create(&thread, NULL, watch_ap_pipe, (void *)(intptr_t)kq) != 0) {
        close(kq);
        return false;
    }
    pthread_detach(thread);
    return true;
}

static int worker_startup_failed(OHVSEPSharedState *shm, int rc, int exit_code)
{
    /* Publish the error before the parent sees the completed startup handshake. */
    atomic_store(&shm->worker_rc, rc);
    atomic_store(&shm->worker_started, true);
    return exit_code;
}

int main(int argc, char **argv)
{
    if (argc < 2) {
        fprintf(stderr, "Usage: t8110-sep-worker <OpenSEP.bin>\n");
        return 1;
    }
    signal(SIGPIPE, SIG_IGN);

    OHVSEPSharedState *shm = mmap(NULL, sizeof(OHVSEPSharedState),
                                  PROT_READ | PROT_WRITE, MAP_SHARED, 3, 0);
    if (shm == MAP_FAILED) {
        perror("t8110-sep-worker: mmap shared state");
        return 2;
    }

    SEPWorkerCtx *c = calloc(1, sizeof(*c));
    if (!c) {
        perror("t8110-sep-worker: allocate worker context");
        return worker_startup_failed(shm, -3, 2);
    }
    c->shm = shm;
    c->rx_pipe_rd = 7;
    c->tx_pipe_wr = 8;

    size_t rom_len = 0;
    uint8_t *rom_raw = read_file_bytes(argv[1], &rom_len);
    if (!rom_raw || rom_len > T8110_SEP_ROM_WINDOW) {
        return worker_startup_failed(shm, -2, 3);
    }

    c->rom_mem = mmap(NULL, T8110_SEP_ROM_WINDOW, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    if (c->rom_mem == MAP_FAILED) {
        perror("t8110-sep-worker: mmap ROM");
        return worker_startup_failed(shm, -3, 2);
    }
    c->early_mem = mmap(NULL, T8110_SEP_EARLY_SIZE, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    if (c->early_mem == MAP_FAILED) {
        perror("t8110-sep-worker: mmap early RAM");
        return worker_startup_failed(shm, -3, 2);
    }
    c->ram_mem = mmap(NULL, T8110_SEP_RAM_SIZE, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    if (c->ram_mem == MAP_FAILED) {
        perror("t8110-sep-worker: mmap RAM");
        return worker_startup_failed(shm, -3, 2);
    }
    c->tz0_shared = mmap(NULL, T8110_SEP_RUNTIME_SIZE, PROT_READ | PROT_WRITE, MAP_SHARED, 4, 0);
    if (c->tz0_shared == MAP_FAILED) {
        perror("t8110-sep-worker: mmap TZ0");
        return worker_startup_failed(shm, -3, 2);
    }
    c->storage = calloc(1, SEP_STORAGE_SIZE);
    if (!c->storage) {
        perror("t8110-sep-worker: allocate storage");
        return worker_startup_failed(shm, -3, 2);
    }
    if (shm->ap_dram_size > 0) {
        c->ap_dram = mmap(NULL, shm->ap_dram_size, PROT_READ | PROT_WRITE, MAP_SHARED, 5, 0);
        if (c->ap_dram == MAP_FAILED) {
            perror("t8110-sep-worker: mmap AP DRAM");
            return worker_startup_failed(shm, -3, 2);
        }
    }
    if (shm->work_ram_size > 0) {
        c->work_ram = mmap(NULL, shm->work_ram_size, PROT_READ | PROT_WRITE, MAP_SHARED, 6, 0);
        if (c->work_ram == MAP_FAILED) {
            perror("t8110-sep-worker: mmap work RAM");
            return worker_startup_failed(shm, -3, 2);
        }
    }

    memset(c->rom_mem, 0, T8110_SEP_ROM_WINDOW);
    memcpy(c->rom_mem, rom_raw, rom_len);
    free(rom_raw);
    memset(c->early_mem, 0, T8110_SEP_EARLY_SIZE);
    memset(c->ram_mem, 0, T8110_SEP_RAM_SIZE);

    hv_vm_config_t vm_cfg = hv_vm_config_create();
    uint32_t max_ipa = 0;
    hv_vm_config_get_max_ipa_size(&max_ipa);
    if (max_ipa >= 40) {
        hv_vm_config_set_ipa_size(vm_cfg, 40);
    }
    hv_return_t rc = hv_vm_create(vm_cfg);
    os_release(vm_cfg);
    if (rc != HV_SUCCESS) {
        return worker_startup_failed(shm, (int)rc, 4);
    }

    if (hv_vm_map(c->rom_mem, T8110_SEP_ROM_IPA, T8110_SEP_ROM_WINDOW,
                  HV_MEMORY_READ | HV_MEMORY_EXEC) != HV_SUCCESS ||
        hv_vm_map(c->early_mem, T8110_SEP_EARLY_IPA, T8110_SEP_EARLY_SIZE,
                  HV_MEMORY_READ | HV_MEMORY_WRITE) != HV_SUCCESS ||
        hv_vm_map(c->ram_mem, T8110_SEP_RAM_IPA, T8110_SEP_RAM_SIZE,
                  HV_MEMORY_READ | HV_MEMORY_WRITE | HV_MEMORY_EXEC) != HV_SUCCESS ||
        hv_vm_map(c->tz0_shared, T8110_SEP_TZ0_IPA, T8110_SEP_RUNTIME_SIZE,
                  HV_MEMORY_READ | HV_MEMORY_WRITE | HV_MEMORY_EXEC) != HV_SUCCESS ||
        hv_vm_map(c->tz0_shared, T8110_SEP_RUNTIME_IPA, T8110_SEP_RUNTIME_SIZE,
                  HV_MEMORY_READ | HV_MEMORY_WRITE | HV_MEMORY_EXEC) != HV_SUCCESS ||
        (shm->work_ram_size > 0 &&
         hv_vm_map(c->work_ram, shm->work_ram_base, shm->work_ram_size,
                   HV_MEMORY_READ | HV_MEMORY_WRITE) != HV_SUCCESS) ||
        (shm->ap_dram_size > 0 &&
         hv_vm_map(c->ap_dram, shm->ap_dram_base, shm->ap_dram_size,
                   HV_MEMORY_READ | HV_MEMORY_WRITE) != HV_SUCCESS)) {
        return worker_startup_failed(shm, -5, 5);
    }

    hv_vcpu_t vcpu = 0;
    hv_vcpu_exit_t *exitp = NULL;
    if (hv_vcpu_create(&vcpu, &exitp, NULL) != HV_SUCCESS) {
        return worker_startup_failed(shm, -6, 6);
    }

    hv_vcpu_set_trap_debug_exceptions(vcpu, false);
    hv_vcpu_set_vtimer_offset(vcpu, mach_absolute_time());
    hv_vcpu_set_sys_reg(vcpu, HV_SYS_REG_MPIDR_EL1, 0x80000000ULL);
    hv_vcpu_set_reg(vcpu, HV_REG_PC, T8110_SEP_ROM_IPA);
    hv_vcpu_set_reg(vcpu, HV_REG_CPSR, 0x3c5ULL); /* EL1h */

    /* Prime AKF Mailbox active handshake (0x10 |= 1, 0x14 |= 1<<31) */
    pthread_mutex_lock(&shm->lock);
    shm->mbox[0].ctrl = 1U;
    shm->mbox[0].raw_status |= (1U << 31);
    shm->mbox[1].ctrl = 1U;
    shm->mbox[1].raw_status |= (1U << 31);
    pthread_mutex_unlock(&shm->lock);

    if (!watch_ap(c->rx_pipe_rd)) {
        return worker_startup_failed(shm, -7, 7);
    }
    atomic_store(&shm->worker_rc, 0);
    atomic_store(&shm->worker_started, true);

    while (!atomic_load(&shm->quit) && !atomic_load(&shm->worker_rc)) {
        if (atomic_load(&shm->in_sepos)) {
            pthread_mutex_lock(&shm->lock);
            uint32_t rx_cnt = shm->mbox[1].count;
            pthread_mutex_unlock(&shm->lock);
            bool mbox_irq = (rx_cnt > 0) && ((c->iop_int_mask & (1U << 4)) == 0U);
            hv_vcpu_set_pending_interrupt(vcpu, HV_INTERRUPT_TYPE_IRQ, mbox_irq);
        }
        hv_return_t run_rc = hv_vcpu_run(vcpu);
        if (run_rc != HV_SUCCESS) {
            fprintf(stderr, "t8110-sep-worker: hv_vcpu_run failed: 0x%x\n", run_rc);
            atomic_store(&shm->worker_rc, -8);
            break;
        }
        uint64_t pc = 0;
        hv_vcpu_get_reg(vcpu, HV_REG_PC, &pc);
        atomic_store(&shm->last_pc, pc);
        if (!atomic_load(&shm->in_sepos) &&
            ((pc >= T8110_SEP_RUNTIME_IPA && pc < T8110_SEP_RUNTIME_IPA + T8110_SEP_RUNTIME_SIZE) ||
             (pc >= T8110_SEP_TZ0_IPA && pc < T8110_SEP_TZ0_IPA + T8110_SEP_RUNTIME_SIZE) ||
             pc >= 0xffffffff00000000ULL)) {
            atomic_store(&shm->in_sepos, true);
            fprintf(stderr, "\n[T8110-SEP] OpenSEP entered live 24A437 SEPOS runtime at pc=0x%llx\n",
                    (unsigned long long)pc);
        }

        if (exitp->reason == HV_EXIT_REASON_CANCELED) {
            continue;
        }
        if (exitp->reason == HV_EXIT_REASON_VTIMER_ACTIVATED) {
            hv_vcpu_set_vtimer_mask(vcpu, true);
            continue;
        }
        if (exitp->reason != HV_EXIT_REASON_EXCEPTION) {
            fprintf(stderr, "t8110-sep-worker: unexpected vCPU exit %u\n", exitp->reason);
            atomic_store(&shm->worker_rc, -9);
            break;
        }

        uint64_t syn = exitp->exception.syndrome;
        uint32_t ec = (uint32_t)((syn >> 26) & 0x3fULL);
        if (ec == 0x24U || ec == 0x25U) {
            sep_handle_dabort(c, vcpu, exitp, pc);
            hv_vcpu_set_reg(vcpu, HV_REG_PC, pc + 4);
        } else if (ec == 0x18U) {
            uint32_t rt = (uint32_t)((syn >> 5) & 31ULL);
            uint32_t key = (uint32_t)((((syn >> 20) & 3) << 14) |
                                      (((syn >> 14) & 7) << 11) |
                                      (((syn >> 10) & 15) << 7) |
                                      (((syn >> 1) & 15) << 3) |
                                      ((syn >> 17) & 7));
            SysRegSlot *sr = find_sysreg_slot(c, key);
            if (syn & 1ULL) {
                set_gpr(vcpu, rt, sr ? sr->val : 0ULL);
            } else if (sr) {
                sr->val = get_gpr(vcpu, rt);
            }
            hv_vcpu_set_reg(vcpu, HV_REG_PC, pc + 4);
        } else if (ec == 0x01U) {
            hv_vcpu_set_reg(vcpu, HV_REG_PC, pc + 4);
            pthread_mutex_lock(&shm->lock);
            uint32_t pending = shm->mbox[1].count;
            pthread_mutex_unlock(&shm->lock);
            if (pending == 0 && sep_poll_pipe(c->rx_pipe_rd, 2) < 0) {
                atomic_store(&shm->worker_rc, -7);
                break;
            }
        } else if (ec == 0x16U) {
            set_gpr(vcpu, 0, 0ULL);
        } else if (ec == 0x17U) {
            set_gpr(vcpu, 0, 0ULL);
            hv_vcpu_set_reg(vcpu, HV_REG_PC, pc + 4);
        } else {
            fprintf(stderr, "t8110-sep-worker: unhandled exception class 0x%x\n", ec);
            atomic_store(&shm->worker_rc, -10);
            break;
        }
    }

    hv_vcpu_destroy(vcpu);
    hv_vm_destroy();
    return atomic_load(&shm->worker_rc) ? EXIT_FAILURE : EXIT_SUCCESS;
}
