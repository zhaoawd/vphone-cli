/*
 * Apple Interrupt Controller v2 (aic,2) — T8110 (A15 Bionic)
 *
 * Emulates /arm-io/aic (0x2_3b0c_0000, size 0x20000) and /arm-io/aic-timebase
 * (0x2_3b0d_c000, +0x1c000) for AppleInterruptControllerV2 on QEMU + OHV.
 */

#ifndef HW_INTC_APPLE_AIC2_H
#define HW_INTC_APPLE_AIC2_H

#include "qemu/osdep.h"
#include "hw/sysbus.h"
#include "qom/object.h"

#define TYPE_APPLE_AIC2 "apple-aic2"
OBJECT_DECLARE_SIMPLE_TYPE(AppleAIC2State, APPLE_AIC2)

#define APPLE_AIC2_MAX_IRQS   1024
#define APPLE_AIC2_NUM_WORDS  (APPLE_AIC2_MAX_IRQS / 32)
#define APPLE_AIC2_MAX_CPUS   8
#define APPLE_AIC2_MAX_TS     16

struct AppleAIC2State {
    SysBusDevice parent_obj;

    MemoryRegion iomem;
    uint32_t     num_cpus;
    uint32_t     num_irqs;
    uint32_t     glb_cfg;

    uint32_t     irq_cfg[APPLE_AIC2_MAX_IRQS];
    uint32_t     hw_state[APPLE_AIC2_NUM_WORDS];
    uint32_t     sw_state[APPLE_AIC2_NUM_WORDS];
    uint32_t     mask[APPLE_AIC2_NUM_WORDS];

    uint32_t     ts_cfg[APPLE_AIC2_MAX_TS];
    uint64_t     ts_val[APPLE_AIC2_MAX_TS];
};

AppleAIC2State *apple_aic2_create(uint32_t num_cpus, uint32_t num_irqs);
qemu_irq apple_aic2_get_irq(AppleAIC2State *s, int irq_num);

#endif /* HW_INTC_APPLE_AIC2_H */
