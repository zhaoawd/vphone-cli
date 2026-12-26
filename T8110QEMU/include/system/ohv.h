/*
 * OpenHV (OHV) — Full-SIP Apple Silicon Hypervisor.framework Accelerator for QEMU
 *
 * Runs production Apple t8110 (A15 Bionic) guests (OpenAVB + OpenSEP t8110 ->
 * sptm.t8110.release + txm.iphoneos.release + kernelcache.release + arm64e EL0)
 * on macOS 15.2+ with System Integrity Protection fully enabled and only the
 * public com.apple.security.hypervisor entitlement.
 */

#ifndef QEMU_SYSTEM_OHV_H
#define QEMU_SYSTEM_OHV_H

#include "qemu/accel.h"
#include "exec/hwaddr.h"

#ifdef __aarch64__
#include <Hypervisor/Hypervisor.h>
#endif

extern bool ohv_allowed;
#define ohv_enabled() (ohv_allowed)

#define TYPE_OHV_ACCEL ACCEL_CLASS_NAME("ohv")

typedef struct OHVState OHVState;
DECLARE_INSTANCE_CHECKER(OHVState, OHV_STATE, TYPE_OHV_ACCEL)

#define OHV_MAX_CPUS      8
#define OHV_MAX_MEM_SLOTS 256

/* Per-vCPU Apple GXF (GL2/GL1/GL0) & SPRR virtualization context */
typedef struct OHVGXFState {
    bool     guarded;          /* 1 while executing in SPTM (GL2) or TXM (GL0) */
    bool     in_gl0;           /* 1 while executing in TXM (EL2t / GL0) */
    bool     virt_pan;         /* Virtualized PSTATE.PAN across EL2 execution */
    uint32_t genter_cnt;
    uint32_t pending_pt_op;
    uint64_t pending_x0;
    uint64_t pending_x1;
    uint64_t pending_x2;

    uint64_t gxf_config;
    uint64_t gxf_entry;        /* S3_6_c15_c8_1 */
    uint64_t gxf_pabentry;     /* S3_6_c15_c8_2 */
    uint64_t sp_gl;            /* S3_6_c15_c10_0 */
    uint64_t tpidr_gl;         /* S3_6_c15_c10_1 */
    uint64_t vbar_gl;          /* S3_6_c15_c10_2 */
    uint64_t spsr_gl;          /* S3_6_c15_c10_3 */
    uint64_t aspsr_gl;         /* S3_6_c15_c10_4 */
    uint64_t esr_gl;           /* S3_6_c15_c10_5 */
    uint64_t elr_gl;           /* S3_6_c15_c10_6 */
    uint64_t far_gl;           /* S3_6_c15_c10_7 */
    uint64_t gl_c11_1;         /* S3_6_c15_c11_1 (SPTM hot per-CPU data pointer!) */

    /* Saved unguarded EL2 exception context while guarded == 1 */
    uint64_t saved_sp_el2;
    uint64_t saved_vbar_el2;
    uint64_t saved_elr_el2;
    uint64_t saved_spsr_el2;
    uint64_t saved_esr_el2;
    uint64_t saved_far_el2;
    uint64_t sctlr_tscxt;

    /* SPRR permission registers and guest TTBR0 tracking */
    uint64_t sprr_config;
    uint64_t sprr_perm_el0;
    uint64_t sprr_perm_el1;
    uint64_t normal_sprr_perm_el0;
    uint64_t normal_sprr_perm_el1;
    uint64_t guest_ttbr0;
    uint64_t guest_ttbr1;
    uint64_t guest_ttbr0_el12;
    uint64_t active_shadow_guest_l1;
    uint64_t active_shadow_root_pa;
    uint64_t active_shadow_ttbr1_guest_l1;
    uint64_t active_shadow_ttbr1_root_pa;

    /* Guarded VA holdback range announced by OpenAVB sptm_handoff */
    uint64_t guarded_va_base;
    uint64_t guarded_va_size;

    /* Generic S3_<op1>_c15_c<crm>_<op2> shadow bank */
    uint64_t s3_c15[8][16][8];
} OHVGXFState;

/* Cross-CPU & AICv2 interrupt injection API exposed to t8110 SoC devices */
void ohv_set_cpu_irq(int cpu_index, bool level);
void ohv_set_cpu_fiq(int cpu_index, bool level);
void ohv_deliver_fast_ipi(int target_cpu_index, bool local);
bool ohv_ack_fast_ipi(int cpu_index, uint64_t *out_sr);
void ohv_clear_fast_ipi(int cpu_index, uint64_t mask);

/* Guest RAM host-pointer & stage-1 translation lookup */
void *ohv_gpa_to_hva(uint64_t gpa, uint64_t size, bool *out_writable);
uint64_t ohv_get_vtimer_offset(void);
void ohv_unmask_vtimer(CPUState *cpu);
#ifdef __aarch64__
bool ohv_translate_va_to_ipa(hv_vcpu_t vcpu, uint64_t va, uint64_t *out_ipa);
#endif

/* Stage 2/3 SPTM + TXM + KernelCache static translator & Shadow TTBR0 setup */
typedef struct OHVBootImages {
    uint64_t dram_base;
    uint64_t dram_size;
    uint8_t *dram_hva;

    uint64_t sptm_pa;
    uint64_t sptm_va;
    uint64_t sptm_size;
    uint64_t sptm_rx_pa;
    uint64_t sptm_rx_va;
    uint64_t sptm_rx_size;
    uint64_t sptm_entry_pa;

    uint64_t txm_pa;
    uint64_t txm_va;
    uint64_t txm_rx_pa;
    uint64_t txm_rx_va;
    uint64_t txm_rx_size;

    uint64_t kc_pa;
    uint64_t kc_va;
    uint64_t kc_size;
    uint64_t kc_text_exec_pa;
    uint64_t kc_text_exec_va;
    uint64_t kc_text_exec_size;
    uint64_t kc_boot_exec_pa;
    uint64_t kc_boot_exec_va;
    uint64_t kc_boot_exec_size;

    uint64_t boot_args_pa;
    uint64_t top_of_kdata_pa;
    uint64_t shadow_ipa_base;
    uint8_t *shadow_hva;
    uint64_t shadow_size;
} OHVBootImages;

#ifdef __aarch64__
bool ohv_handle_sptm_smc(CPUState *cpu, hv_vcpu_t vcpu, OHVGXFState *gxf,
                         uint16_t imm, uint64_t pc);
void ohv_sptm_handle_sysreg(CPUState *cpu, hv_vcpu_t vcpu, OHVGXFState *gxf,
                            uint64_t syn, uint64_t pc);
void ohv_sptm_init_vcpu(CPUState *cpu, hv_vcpu_t vcpu, OHVGXFState *gxf);
#endif

int ohv_configure_direct_boot(const OHVBootImages *imgs);
const char *ohv_get_sptm_elog_msg(void);
void ohv_set_cpu_boot_entry(int cpu_index, uint64_t entry_pc, uint64_t x0_arg, bool enter_el2);
void ohv_set_cpu_boot_entry_ex(int cpu_index, uint64_t entry_pc, uint64_t x0_arg,
                               uint64_t x30_lr, bool enter_el2);

#endif /* QEMU_SYSTEM_OHV_H */
