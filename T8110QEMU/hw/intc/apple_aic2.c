/*
 * Apple Interrupt Controller v2 (aic,2) — T8110 (A15 Bionic)
 *
 * Verified against iOS 27.0 (24A437) com.apple.driver.AppleInterruptControllerV2:
 *   0x0000: AIC2_VERSION  = 0x00000001
 *   0x0004: AIC2_INFO1    = (0 << 24) | (5 << 16) | nr_irqs
 *   0x0008: AIC2_INFO2    = 0x00000000
 *   0x000C: AIC2_INFO3    = (1 << 24) | 0x0400 (max_dies=1, max_irq=1024)
 *   0x0010: AIC2_RESET    = BIT(0)
 *   0x0014: AIC2_GLB_CFG  = BIT(0) enable
 *   0x1800: SHARED_TS[16] (0x10 stride: +0 cfg, +8 lo32, +c hi32)
 *   0x2000: IRQ_CFG[irq]  (4-byte stride)
 *   0x6000: SW_SET[w]     (W1S)
 *   0x6200: SW_CLR[w]     (W1C)
 *   0x6400: MASK_SET[w]   (W1S, read returns mask[w])
 *   0x6600: MASK_CLR[w]   (W1C, read returns mask[w])
 *   0x6800: HW_STATE[w]   (RO, hw_state[w] | sw_state[w])
 *   0xC000: AIC2_EVENT    (claim & auto-mask -> (1 << 16) | irq, or 0)
 *  0x1C000: aic-timebase  (24 MHz counter @ 0x2_3b0d_c000)
 */

#include "qemu/osdep.h"
#include "qapi/error.h"
#include "qemu/timer.h"
#include "hw/irq.h"
#include "hw/qdev-properties.h"
#include "hw/intc/apple_aic2.h"
#include "system/ohv.h"

static uint64_t aic2_now_24mhz(void)
{
    return muldiv64(qemu_clock_get_ns(QEMU_CLOCK_VIRTUAL), 24000000ULL, NANOSECONDS_PER_SECOND);
}

static void apple_aic2_update(AppleAIC2State *s)
{
    bool any_pending = false;
    if (s->glb_cfg & 1U) {
        for (uint32_t w = 0; w < APPLE_AIC2_NUM_WORDS; w++) {
            uint32_t pend = (s->hw_state[w] | s->sw_state[w]) & ~s->mask[w];
            if (pend != 0U) {
                any_pending = true;
                break;
            }
        }
    }
    /* Route pending hardware IRQ to CPU 0 (or online target CPU) */
    ohv_set_cpu_irq(0, any_pending);
}

static void apple_aic2_reset_regs(AppleAIC2State *s)
{
    s->glb_cfg = 0;
    memset(s->irq_cfg, 0, sizeof(s->irq_cfg));
    memset(s->sw_state, 0, sizeof(s->sw_state));
    memset(s->mask, 0xff, sizeof(s->mask));
    memset(s->ts_cfg, 0, sizeof(s->ts_cfg));
    memset(s->ts_val, 0, sizeof(s->ts_val));
    apple_aic2_update(s);
}

static void apple_aic2_set_irq_pin(void *opaque, int irq, int level)
{
    AppleAIC2State *s = APPLE_AIC2(opaque);
    if (irq < 0 || irq >= (int)s->num_irqs) {
        return;
    }
    uint32_t w = (uint32_t)irq >> 5;
    uint32_t bit = 1U << ((uint32_t)irq & 31U);
    bool was_high = (s->hw_state[w] & bit) != 0;

    if (level) {
        s->hw_state[w] |= bit;
        if (!was_high) {
            uint64_t ts = aic2_now_24mhz();
            for (int i = 0; i < APPLE_AIC2_MAX_TS; i++) {
                if ((s->ts_cfg[i] & (1U << 31)) && (int)(s->ts_cfg[i] & 0x7ffU) == irq) {
                    s->ts_val[i] = ts;
                }
            }
        }
    } else {
        s->hw_state[w] &= ~bit;
    }
    apple_aic2_update(s);
}

static uint64_t apple_aic2_read(void *opaque, hwaddr addr, unsigned size)
{
    AppleAIC2State *s = APPLE_AIC2(opaque);

    /* aic-timebase window at +0x1c000 (0x2_3b0d_c000) */
    if (addr >= 0x1c000 && addr < 0x1d000) {
        uint64_t ticks = aic2_now_24mhz();
        uint64_t off = addr - 0x1c000;
        if (off == 0x00 || off == 0x20) {
            return (size == 8) ? ticks : (uint32_t)ticks;
        }
        if (off == 0x04 || off == 0x24) {
            return (uint32_t)(ticks >> 32);
        }
        return 0;
    }

    switch (addr) {
    case 0x0000: /* AIC2_VERSION */
        return 1ULL;
    case 0x0004: /* AIC2_INFO1 */
        return (5ULL << 16) | (s->num_irqs & 0x7ffU);
    case 0x0008: /* AIC2_INFO2 */
        return 0ULL;
    case 0x000c: /* AIC2_INFO3: max_dies=1 [27:24], max_irq=1024 [15:0] */
        return 0x01000400ULL;
    case 0x0010: /* AIC2_RESET */
        return 0ULL;
    case 0x0014: /* AIC2_GLB_CFG */
        return s->glb_cfg;
    default:
        break;
    }

    /* AIC2_EVENT claim register at +0xC000 (and per-CPU +0xC000..+0xC040) */
    if (addr >= 0xc000 && addr < 0xc080 && ((addr & 3) == 0)) {
        if (s->glb_cfg & 1U) {
            for (uint32_t w = 0; w < APPLE_AIC2_NUM_WORDS; w++) {
                uint32_t pend = (s->hw_state[w] | s->sw_state[w]) & ~s->mask[w];
                if (pend != 0U) {
                    int b = ctz32(pend);
                    uint32_t irq = (w << 5) + (uint32_t)b;
                    s->mask[w] |= (1U << b);
                    apple_aic2_update(s);
                    return (1ULL << 16) | irq; /* die=0, TYPE_HW=1, irq */
                }
            }
        }
        return 0ULL;
    }

    if (addr >= 0x1800 && addr < 0x1900) {
        uint32_t idx = (uint32_t)((addr - 0x1800) >> 4);
        uint32_t sub = (uint32_t)(addr & 0xfU);
        if (sub == 0x0) return s->ts_cfg[idx];
        if (sub == 0x8) return (size == 8) ? s->ts_val[idx] : (uint32_t)s->ts_val[idx];
        if (sub == 0xc) return (uint32_t)(s->ts_val[idx] >> 32);
        return 0ULL;
    }

    if (addr >= 0x2000 && addr < 0x2000 + APPLE_AIC2_MAX_IRQS * 4 && ((addr & 3) == 0)) {
        return s->irq_cfg[(addr - 0x2000) >> 2];
    }

    if (addr >= 0x6000 && addr < 0x6000 + APPLE_AIC2_NUM_WORDS * 4 && ((addr & 3) == 0)) {
        return s->sw_state[(addr - 0x6000) >> 2];
    }
    if (addr >= 0x6200 && addr < 0x6200 + APPLE_AIC2_NUM_WORDS * 4 && ((addr & 3) == 0)) {
        return s->sw_state[(addr - 0x6200) >> 2];
    }
    if (addr >= 0x6400 && addr < 0x6400 + APPLE_AIC2_NUM_WORDS * 4 && ((addr & 3) == 0)) {
        return s->mask[(addr - 0x6400) >> 2];
    }
    if (addr >= 0x6600 && addr < 0x6600 + APPLE_AIC2_NUM_WORDS * 4 && ((addr & 3) == 0)) {
        return s->mask[(addr - 0x6600) >> 2];
    }
    if (addr >= 0x6800 && addr < 0x6800 + APPLE_AIC2_NUM_WORDS * 4 && ((addr & 3) == 0)) {
        uint32_t w = (uint32_t)((addr - 0x6800) >> 2);
        return s->hw_state[w] | s->sw_state[w];
    }

    return 0ULL;
}

static void apple_aic2_write(void *opaque, hwaddr addr, uint64_t val, unsigned size)
{
    (void)size;
    AppleAIC2State *s = APPLE_AIC2(opaque);
    uint32_t v32 = (uint32_t)val;

    switch (addr) {
    case 0x0010:
        if (v32 & 1U) {
            apple_aic2_reset_regs(s);
        }
        return;
    case 0x0014:
        s->glb_cfg = v32;
        apple_aic2_update(s);
        return;
    default:
        break;
    }

    if (addr >= 0x1800 && addr < 0x1900 && (addr & 0xfU) == 0U) {
        s->ts_cfg[(addr - 0x1800) >> 4] = v32;
        return;
    }

    if (addr >= 0x2000 && addr < 0x2000 + APPLE_AIC2_MAX_IRQS * 4 && ((addr & 3) == 0)) {
        s->irq_cfg[(addr - 0x2000) >> 2] = v32;
        return;
    }
    if (addr >= 0x6000 && addr < 0x6000 + APPLE_AIC2_NUM_WORDS * 4 && ((addr & 3) == 0)) {
        s->sw_state[(addr - 0x6000) >> 2] |= v32;
        apple_aic2_update(s);
        return;
    }
    if (addr >= 0x6200 && addr < 0x6200 + APPLE_AIC2_NUM_WORDS * 4 && ((addr & 3) == 0)) {
        s->sw_state[(addr - 0x6200) >> 2] &= ~v32;
        apple_aic2_update(s);
        return;
    }
    if (addr >= 0x6400 && addr < 0x6400 + APPLE_AIC2_NUM_WORDS * 4 && ((addr & 3) == 0)) {
        s->mask[(addr - 0x6400) >> 2] |= v32;
        apple_aic2_update(s);
        return;
    }
    if (addr >= 0x6600 && addr < 0x6600 + APPLE_AIC2_NUM_WORDS * 4 && ((addr & 3) == 0)) {
        s->mask[(addr - 0x6600) >> 2] &= ~v32;
        apple_aic2_update(s);
        return;
    }
}

static const MemoryRegionOps apple_aic2_ops = {
    .read = apple_aic2_read,
    .write = apple_aic2_write,
    .endianness = DEVICE_LITTLE_ENDIAN,
    .valid = {
        .min_access_size = 4,
        .max_access_size = 8,
    },
};

static void apple_aic2_realize(DeviceState *dev, Error **errp)
{
    (void)errp;
    AppleAIC2State *s = APPLE_AIC2(dev);
    if (s->num_irqs == 0 || s->num_irqs > APPLE_AIC2_MAX_IRQS) {
        s->num_irqs = 0x380;
    }
    if (s->num_cpus == 0 || s->num_cpus > APPLE_AIC2_MAX_CPUS) {
        s->num_cpus = 6;
    }
    memory_region_init_io(&s->iomem, OBJECT(s), &apple_aic2_ops, s,
                          "apple-aic2", 0x20000);
    sysbus_init_mmio(SYS_BUS_DEVICE(s), &s->iomem);
    qdev_init_gpio_in(dev, apple_aic2_set_irq_pin, APPLE_AIC2_MAX_IRQS);
    apple_aic2_reset_regs(s);
}

static const Property apple_aic2_props[] = {
    DEFINE_PROP_UINT32("num-cpus", AppleAIC2State, num_cpus, 6),
    DEFINE_PROP_UINT32("num-irqs", AppleAIC2State, num_irqs, 0x380),
};

static void apple_aic2_class_init(ObjectClass *klass, const void *data)
{
    (void)data;
    DeviceClass *dc = DEVICE_CLASS(klass);
    dc->desc = "Apple Interrupt Controller v2 (aic,2)";
    dc->realize = apple_aic2_realize;
    device_class_set_props(dc, apple_aic2_props);
}

static const TypeInfo apple_aic2_type_info = {
    .name = TYPE_APPLE_AIC2,
    .parent = TYPE_SYS_BUS_DEVICE,
    .instance_size = sizeof(AppleAIC2State),
    .class_init = apple_aic2_class_init,
};

static void apple_aic2_register_types(void)
{
    type_register_static(&apple_aic2_type_info);
}

type_init(apple_aic2_register_types);

AppleAIC2State *apple_aic2_create(uint32_t num_cpus, uint32_t num_irqs)
{
    DeviceState *dev = qdev_new(TYPE_APPLE_AIC2);
    qdev_prop_set_uint32(dev, "num-cpus", num_cpus);
    qdev_prop_set_uint32(dev, "num-irqs", num_irqs);
    sysbus_realize_and_unref(SYS_BUS_DEVICE(dev), &error_fatal);
    return APPLE_AIC2(dev);
}

qemu_irq apple_aic2_get_irq(AppleAIC2State *s, int irq_num)
{
    return qdev_get_gpio_in(DEVICE(s), irq_num);
}
