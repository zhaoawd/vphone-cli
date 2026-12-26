/*
 * Apple A7IOP V4 / ASCWrapV4 (iop-version 0 & 1, T8030..T8110+) Mailbox Registers.
 *
 * Supports both iop-version 0 (IOP_CTRL @ +0x08, AP_CTRL @ +0x0c) and T8110
 * iop-version 1 (IOP_CTRL @ +0x10, AP_CTRL @ +0x14), plus non-underflowing
 * CTRL_EMPTY (BIT(17)) status in REG_AP_RECV3 (+0x73c) for iOS 27 AppleASCWrapV4.
 */

#include "qemu/osdep.h"
#include "qemu/bitops.h"
#include "qemu/lockable.h"
#include "qemu/log.h"
#include "private.h"

#define REG_INT_MASK_SET    (0x0)
#define REG_INT_MASK_CLR    (0x4)
#define REG_IOP_CTRL_V0     (0x8)
#define REG_AP_CTRL_V0      (0xC)
#define REG_IOP_CTRL_V1     (0x10)
#define REG_AP_CTRL_V1      (0x14)
#define REG_IOP_SEND0       (0x700)
#define REG_IOP_SEND1       (0x704)
#define REG_IOP_SEND2       (0x708)
#define REG_IOP_SEND3       (0x70C)
#define REG_IOP_RECV0       (0x710)
#define REG_IOP_RECV1       (0x714)
#define REG_IOP_RECV2       (0x718)
#define REG_IOP_RECV3       (0x71C)
#define REG_AP_SEND0        (0x720)
#define REG_AP_SEND1        (0x724)
#define REG_AP_SEND2        (0x728)
#define REG_AP_SEND3        (0x72C)
#define REG_AP_RECV0        (0x730)
#define REG_AP_RECV1        (0x734)
#define REG_AP_RECV2        (0x738)
#define REG_AP_RECV3        (0x73C)

#define V4_CTRL_EMPTY       BIT(17)

static void apple_a7iop_v4_mailbox_reg_write(void *opaque, hwaddr addr,
                                             const uint64_t data, unsigned size)
{
    AppleA7IOPMailbox *s = opaque;
    AppleA7IOPMessage *msg;

    switch (addr) {
    case REG_INT_MASK_SET:
        apple_a7iop_mailbox_set_int_mask(s, (uint32_t)data);
        break;
    case REG_INT_MASK_CLR:
        apple_a7iop_mailbox_clear_int_mask(s, (uint32_t)data);
        break;
    case REG_IOP_CTRL_V0:
    case REG_IOP_CTRL_V1:
        apple_a7iop_mailbox_set_iop_ctrl(s, (uint32_t)data);
        break;
    case REG_AP_CTRL_V0:
    case REG_AP_CTRL_V1:
        apple_a7iop_mailbox_set_ap_ctrl(s, (uint32_t)data);
        break;
    case REG_IOP_SEND0:
    case REG_IOP_SEND1:
    case REG_IOP_SEND2:
    case REG_IOP_SEND3:
        qemu_mutex_lock(&s->lock);
        memcpy(s->iop_send_reg + (addr - REG_IOP_SEND0), &data, size);
        if (addr + size - 4 == REG_IOP_SEND3) {
            msg = g_new0(AppleA7IOPMessage, 1);
            memcpy(msg->data, s->iop_send_reg, sizeof(msg->data));
            qemu_mutex_unlock(&s->lock);
            apple_a7iop_mailbox_send_iop(s, msg);
        } else {
            qemu_mutex_unlock(&s->lock);
        }
        break;
    case REG_AP_SEND0:
    case REG_AP_SEND1:
    case REG_AP_SEND2:
    case REG_AP_SEND3:
        qemu_mutex_lock(&s->lock);
        memcpy(s->ap_send_reg + (addr - REG_AP_SEND0), &data, size);
        if (addr + size - 4 == REG_AP_SEND3) {
            msg = g_new0(AppleA7IOPMessage, 1);
            memcpy(msg->data, s->ap_send_reg, sizeof(msg->data));
            qemu_mutex_unlock(&s->lock);
            apple_a7iop_mailbox_send_ap(s, msg);
        } else {
            qemu_mutex_unlock(&s->lock);
        }
        break;
    default:
        qemu_log_mask(LOG_UNIMP,
                      "%s unknown @ 0x" HWADDR_FMT_plx " value 0x%" PRIx64 "\n",
                      __FUNCTION__, addr, data);
        break;
    }
}

static uint64_t apple_a7iop_v4_mailbox_reg_read(void *opaque, hwaddr addr,
                                                unsigned size)
{
    AppleA7IOPMailbox *s = opaque;
    AppleA7IOPMessage *msg;
    uint64_t ret = 0;

    switch (addr) {
    case REG_INT_MASK_SET:
    case REG_INT_MASK_CLR:
        return apple_a7iop_mailbox_get_int_mask(s);
    case REG_IOP_CTRL_V0:
    case REG_IOP_CTRL_V1:
        return apple_a7iop_mailbox_get_iop_ctrl(s);
    case REG_AP_CTRL_V0:
    case REG_AP_CTRL_V1:
        return apple_a7iop_mailbox_get_ap_ctrl(s);
    case REG_IOP_RECV0:
        if (apple_a7iop_mailbox_is_empty(s->iop_mailbox)) {
            WITH_QEMU_LOCK_GUARD(&s->lock) {
                memset(s->iop_recv_reg, 0, sizeof(s->iop_recv_reg));
                stl_le_p(s->iop_recv_reg + 0xC, V4_CTRL_EMPTY);
            }
        } else {
            WITH_QEMU_LOCK_GUARD(&s->lock) {
                msg = apple_a7iop_mailbox_recv_iop(s);
                if (msg == NULL) {
                    memset(s->iop_recv_reg, 0, sizeof(s->iop_recv_reg));
                    stl_le_p(s->iop_recv_reg + 0xC, V4_CTRL_EMPTY);
                } else {
                    memcpy(s->iop_recv_reg, msg->data, sizeof(s->iop_recv_reg));
                    g_free(msg);
                }
            }
        }
        QEMU_FALLTHROUGH;
    case REG_IOP_RECV1:
    case REG_IOP_RECV2:
    case REG_IOP_RECV3:
        WITH_QEMU_LOCK_GUARD(&s->lock) {
            memcpy(&ret, s->iop_recv_reg + (addr - REG_IOP_RECV0), size);
        }
        break;
    case REG_AP_RECV0:
        if (apple_a7iop_mailbox_is_empty(s->ap_mailbox)) {
            WITH_QEMU_LOCK_GUARD(&s->lock) {
                memset(s->ap_recv_reg, 0, sizeof(s->ap_recv_reg));
                stl_le_p(s->ap_recv_reg + 0xC, V4_CTRL_EMPTY);
            }
        } else {
            WITH_QEMU_LOCK_GUARD(&s->lock) {
                msg = apple_a7iop_mailbox_recv_ap(s);
                if (msg == NULL) {
                    memset(s->ap_recv_reg, 0, sizeof(s->ap_recv_reg));
                    stl_le_p(s->ap_recv_reg + 0xC, V4_CTRL_EMPTY);
                } else {
                    memcpy(s->ap_recv_reg, msg->data, sizeof(s->ap_recv_reg));
                    g_free(msg);
                }
            }
        }
        QEMU_FALLTHROUGH;
    case REG_AP_RECV1:
    case REG_AP_RECV2:
    case REG_AP_RECV3:
        WITH_QEMU_LOCK_GUARD(&s->lock) {
            memcpy(&ret, s->ap_recv_reg + (addr - REG_AP_RECV0), size);
        }
        break;
    default:
        qemu_log_mask(LOG_UNIMP, "%s unknown @ 0x" HWADDR_FMT_plx "\n",
                      __FUNCTION__, addr);
        break;
    }

    return ret;
}

static const MemoryRegionOps apple_a7iop_v4_mailbox_reg_ops = {
    .write = apple_a7iop_v4_mailbox_reg_write,
    .read = apple_a7iop_v4_mailbox_reg_read,
    .endianness = DEVICE_LITTLE_ENDIAN,
    .valid.min_access_size = 4,
    .valid.max_access_size = 8,
    .impl.min_access_size = 4,
    .impl.max_access_size = 8,
    .valid.unaligned = false,
};

void apple_a7iop_mailbox_init_mmio_v4(AppleA7IOPMailbox *s, const char *name)
{
    memory_region_init_io(&s->mmio, OBJECT(s), &apple_a7iop_v4_mailbox_reg_ops,
                          s, name, REG_AP_RECV3 + 4);
}
