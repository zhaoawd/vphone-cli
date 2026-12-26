/*
 * OpenHV (OHV) — Full-SIP Apple Silicon Hypervisor.framework Accelerator for QEMU
 *
 * Implements TYPE_OHV_ACCEL ("-accel ohv") with 40-bit IPA, Guest EL2 (FEAT_NV2/VHE),
 * Stage-1 EL2/EL1 LDP/STP MMIO decoding, PSCI 1.1 SMP, Apple Fast IPI, AICv2 IRQ/FIQ
 * injection, and GXF/SPTM/Shadow-TTBR0 SMC trap dispatch.
 */

#include "qemu/osdep.h"
#include "qemu/error-report.h"
#include "qemu/guest-random.h"
#include "qemu/main-loop.h"
#include "qemu/rcu.h"
#include "qemu/timer.h"
#include "accel/accel-ops.h"
#include "accel/accel-cpu-ops.h"
#include "exec/cpu-common.h"
#include "gdbstub/enums.h"
#include "hw/boards.h"
#include "hw/core/cpu.h"
#include "system/address-spaces.h"
#include "system/cpus.h"
#include "system/hvf.h"
#include "system/memory.h"
#include "system/ohv.h"
#include "system/runstate.h"
#include "target/arm/arm-powerctl.h"
#include "target/arm/cpu.h"

#include <Hypervisor/Hypervisor.h>
#include <execinfo.h>
#include <mach/mach_time.h>
#include <pthread/qos.h>
#include <signal.h>
#include <stdatomic.h>

bool ohv_allowed;

typedef struct OHVMemSlot {
    bool          present;
    uint64_t      gpa;
    uint64_t      size;
    uint8_t      *hva;
    bool          writable;
    MemoryRegion *mr;
} OHVMemSlot;

typedef struct OHVBootEntry {
    bool     configured;
    bool     enter_el2;
    uint64_t pc;
    uint64_t x0;
    uint64_t x30;
} OHVBootEntry;

struct AccelCPUState {
    hv_vcpu_t       fd;
    bool            fd_valid;
    hv_vcpu_exit_t *exit;
    sigset_t        unblock_ipi_mask;
    OHVGXFState     gxf;
    atomic_bool     irq_line;
    atomic_bool     fiq_line;
    atomic_bool     vtimer_fiq;
    atomic_uint_fast64_t ipi_pending_sr; /* Apple Fast IPI status word */
    bool            vtimer_masked;
    bool            online;
};

struct OHVState {
    AccelState    parent_obj;
    QemuMutex     slot_lock;
    OHVMemSlot    slots[OHV_MAX_MEM_SLOTS];
    uint64_t      vtimer_offset;
    bool          el2_enabled;
};

static OHVState     *g_ohv_state;
static CPUState     *g_ohv_cpus[OHV_MAX_CPUS];
static OHVBootEntry  g_boot_entries[OHV_MAX_CPUS];
static QemuMutex     g_ohv_wfi_lock;
static QemuCond      g_ohv_wfi_cond;
static bool          g_ohv_cond_inited;

static void ohv_wfi_sleep_ms(int ms)
{
    bql_unlock();
    qemu_mutex_lock(&g_ohv_wfi_lock);
    qemu_cond_timedwait(&g_ohv_wfi_cond, &g_ohv_wfi_lock, ms);
    qemu_mutex_unlock(&g_ohv_wfi_lock);
    bql_lock();
}

/* Prototypes in include/system/ohv.h */

static void ohv_dummy_sig(int sig)
{
    (void)sig;
}

static void ohv_crash_sig(int sig, siginfo_t *info, void *uctx)
{
    (void)uctx;
    char hdr[160];
    int len = snprintf(hdr, sizeof(hdr),
                       "\n[OHV-CRASH] signal=%d si_addr=%p\n",
                       sig, info ? info->si_addr : NULL);
    if (len > 0) {
        ssize_t wr = write(STDERR_FILENO, hdr, (size_t)len);
        (void)wr;
    }
    void *frames[32];
    int nf = backtrace(frames, 32);
    backtrace_symbols_fd(frames, nf, STDERR_FILENO);
    _exit(128 + sig);
}

/* d16ap (t8110) MPIDR mapping: cpu0..3 = Blizzard E-cluster (0..3), cpu4..5 = Avalanche P-cluster (0x80010100..0x80010101) */
static uint64_t ohv_mpidr_for_index(int idx)
{
    if (idx < 4) {
        return 0x80000000ULL | (uint64_t)idx;
    }
    return 0x80010100ULL | (uint64_t)(idx - 4);
}

static int ohv_cpu_index_for_mpidr(uint64_t mpidr)
{
    uint32_t aff1 = (uint32_t)((mpidr >> 8) & 0xffULL);
    uint32_t aff0 = (uint32_t)(mpidr & 0xffULL);
    int idx = (aff1 == 0) ? (int)aff0 : (4 + (int)aff0);
    if (idx >= 0 && idx < OHV_MAX_CPUS && g_ohv_cpus[idx]) {
        return idx;
    }
    return -1;
}

void ohv_set_cpu_boot_entry_ex(int cpu_index, uint64_t entry_pc, uint64_t x0_arg,
                               uint64_t x30_lr, bool enter_el2)
{
    if (cpu_index >= 0 && cpu_index < OHV_MAX_CPUS) {
        g_boot_entries[cpu_index].configured = true;
        g_boot_entries[cpu_index].enter_el2 = enter_el2;
        g_boot_entries[cpu_index].pc = entry_pc;
        g_boot_entries[cpu_index].x0 = x0_arg;
        g_boot_entries[cpu_index].x30 = x30_lr;
    }
}

void ohv_set_cpu_boot_entry(int cpu_index, uint64_t entry_pc, uint64_t x0_arg, bool enter_el2)
{
    ohv_set_cpu_boot_entry_ex(cpu_index, entry_pc, x0_arg, 0ULL, enter_el2);
}

static void ohv_kick_cpu(CPUState *cpu)
{
    if (!cpu) {
        return;
    }
    if (cpu->accel && cpu->accel->fd_valid) {
        hv_vcpu_t vcpus[1] = { cpu->accel->fd };
        (void)hv_vcpus_exit(vcpus, 1);
    }
    qemu_mutex_lock(&g_ohv_wfi_lock);
    qemu_cond_broadcast(&g_ohv_wfi_cond);
    qemu_mutex_unlock(&g_ohv_wfi_lock);
    qemu_cpu_kick(cpu);
}

void ohv_set_cpu_irq(int cpu_index, bool level)
{
    if (cpu_index < 0 || cpu_index >= OHV_MAX_CPUS) {
        return;
    }
    CPUState *cpu = g_ohv_cpus[cpu_index];
    if (!cpu || !cpu->accel) {
        return;
    }
    bool prev = atomic_exchange(&cpu->accel->irq_line, level);
    if (level && !prev) {
        ohv_kick_cpu(cpu);
    }
}

void ohv_set_cpu_fiq(int cpu_index, bool level)
{
    if (cpu_index < 0 || cpu_index >= OHV_MAX_CPUS) {
        return;
    }
    CPUState *cpu = g_ohv_cpus[cpu_index];
    if (!cpu || !cpu->accel) {
        return;
    }
    bool prev = atomic_exchange(&cpu->accel->fiq_line, level);
    if (level && !prev) {
        ohv_kick_cpu(cpu);
    }
}

void ohv_deliver_fast_ipi(int target_cpu_index, bool local)
{
    (void)local;
    if (target_cpu_index < 0 || target_cpu_index >= OHV_MAX_CPUS) {
        return;
    }
    CPUState *cpu = g_ohv_cpus[target_cpu_index];
    if (!cpu || !cpu->accel) {
        return;
    }
    /* Architectural Apple Fast IPI IPI_SR_EL1 pending bit is BIT(0) for both local & global */
    atomic_fetch_or(&cpu->accel->ipi_pending_sr, 1ULL);
    ohv_kick_cpu(cpu);
}

bool ohv_ack_fast_ipi(int cpu_index, uint64_t *out_sr)
{
    if (cpu_index < 0 || cpu_index >= OHV_MAX_CPUS || !g_ohv_cpus[cpu_index] ||
        !g_ohv_cpus[cpu_index]->accel) {
        if (out_sr) {
            *out_sr = 0;
        }
        return false;
    }
    uint64_t sr = atomic_load(&g_ohv_cpus[cpu_index]->accel->ipi_pending_sr);
    if (out_sr) {
        *out_sr = sr;
    }
    return sr != 0;
}

void ohv_clear_fast_ipi(int cpu_index, uint64_t mask)
{
    if (cpu_index >= 0 && cpu_index < OHV_MAX_CPUS &&
        g_ohv_cpus[cpu_index] && g_ohv_cpus[cpu_index]->accel) {
        atomic_fetch_and(&g_ohv_cpus[cpu_index]->accel->ipi_pending_sr, ~mask);
    }
}

/* ==================== Stage-2 Memory Slot Management ==================== */

void *ohv_gpa_to_hva(uint64_t gpa, uint64_t size, bool *out_writable)
{
    if (!g_ohv_state || size == 0) {
        return NULL;
    }
    void *res = NULL;
    qemu_mutex_lock(&g_ohv_state->slot_lock);
    for (int i = 0; i < OHV_MAX_MEM_SLOTS; i++) {
        OHVMemSlot *s = &g_ohv_state->slots[i];
        if (s->present && gpa >= s->gpa && size <= s->size && (gpa - s->gpa) <= s->size - size) {
            res = s->hva + (gpa - s->gpa);
            if (out_writable) {
                *out_writable = s->writable;
            }
            break;
        }
    }
    qemu_mutex_unlock(&g_ohv_state->slot_lock);
    return res;
}

static OHVMemSlot *ohv_find_overlap_locked(uint64_t gpa, uint64_t size)
{
    for (int i = 0; i < OHV_MAX_MEM_SLOTS; i++) {
        OHVMemSlot *s = &g_ohv_state->slots[i];
        if (s->present && gpa < s->gpa + s->size && gpa + size > s->gpa) {
            return s;
        }
    }
    return NULL;
}

static void ohv_set_phys_mem(MemoryRegionSection *section, bool add)
{
    if (!g_ohv_state) {
        return;
    }
    MemoryRegion *area = section->mr;
    bool writable = !area->readonly && !area->rom_device;
    uint64_t page_sz = qemu_real_host_page_size(); /* 16 KiB on Apple Silicon */

    if (!memory_region_is_ram(area)) {
        if (writable) {
            return;
        }
        if (!memory_region_is_romd(area)) {
            add = false;
        }
    }

    uint64_t gpa = section->offset_within_address_space;
    uint64_t size = int128_get64(section->size);
    if (!QEMU_IS_ALIGNED(gpa, page_sz) || !QEMU_IS_ALIGNED(size, page_sz) || size == 0) {
        return;
    }

    uint8_t *hva = (uint8_t *)memory_region_get_ram_ptr(area) + section->offset_within_region;

    qemu_mutex_lock(&g_ohv_state->slot_lock);
    OHVMemSlot *exist = ohv_find_overlap_locked(gpa, size);
    if (exist && add && exist->gpa == gpa && exist->size == size && exist->hva == hva) {
        qemu_mutex_unlock(&g_ohv_state->slot_lock);
        return;
    }
    while (exist) {
        (void)hv_vm_unmap(exist->gpa, exist->size);
        memset(exist, 0, sizeof(*exist));
        exist = ohv_find_overlap_locked(gpa, size);
    }

    if (!add) {
        qemu_mutex_unlock(&g_ohv_state->slot_lock);
        return;
    }

    int free_idx = -1;
    for (int i = 0; i < OHV_MAX_MEM_SLOTS; i++) {
        if (!g_ohv_state->slots[i].present) {
            free_idx = i;
            break;
        }
    }
    if (free_idx < 0) {
        qemu_mutex_unlock(&g_ohv_state->slot_lock);
        error_report("ohv: exhausted memory slots");
        abort();
    }

    bool is_ro = area->readonly || (!memory_region_is_ram(area) && memory_region_is_romd(area));
    hv_memory_flags_t flags = is_ro ? (HV_MEMORY_READ | HV_MEMORY_EXEC)
                                    : (HV_MEMORY_READ | HV_MEMORY_WRITE | HV_MEMORY_EXEC);

    hv_return_t r = hv_vm_map(hva, gpa, size, flags);
    if (r != HV_SUCCESS) {
        qemu_mutex_unlock(&g_ohv_state->slot_lock);
        error_report("ohv: hv_vm_map(gpa=0x%llx, size=0x%llx) failed: 0x%x",
                     (unsigned long long)gpa, (unsigned long long)size, (unsigned)r);
        abort();
    }

    g_ohv_state->slots[free_idx] = (OHVMemSlot){
        .present = true,
        .gpa = gpa,
        .size = size,
        .hva = hva,
        .writable = !is_ro,
        .mr = area,
    };
    qemu_mutex_unlock(&g_ohv_state->slot_lock);
}

static void ohv_region_add(MemoryListener *listener, MemoryRegionSection *section)
{
    (void)listener;
    ohv_set_phys_mem(section, true);
}

static void ohv_region_del(MemoryListener *listener, MemoryRegionSection *section)
{
    (void)listener;
    ohv_set_phys_mem(section, false);
}

static MemoryListener ohv_memory_listener = {
    .name = "ohv",
    .priority = MEMORY_LISTENER_PRIORITY_ACCEL,
    .region_add = ohv_region_add,
    .region_del = ohv_region_del,
};

/* ==================== Stage-1 Page Table Walker & ISV=0 MMIO Decoder ==================== */

static inline uint64_t ohv_get_gpr(hv_vcpu_t vcpu, unsigned rt)
{
    if (rt >= 31U) {
        return 0ULL;
    }
    uint64_t v = 0;
    hv_vcpu_get_reg(vcpu, (hv_reg_t)(HV_REG_X0 + rt), &v);
    return v;
}

static inline void ohv_set_gpr(hv_vcpu_t vcpu, unsigned rt, uint64_t v)
{
    if (rt < 31U) {
        hv_vcpu_set_reg(vcpu, (hv_reg_t)(HV_REG_X0 + rt), v);
    }
}

static bool ohv_va_to_ipa(hv_vcpu_t vcpu, uint64_t va, uint64_t *out_ipa)
{
    uint64_t cpsr = 0, hcr = 0;
    hv_vcpu_get_reg(vcpu, HV_REG_CPSR, &cpsr);
    if (g_ohv_state && g_ohv_state->el2_enabled) {
        hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_HCR_EL2, &hcr);
    }

    unsigned el = (unsigned)((cpsr >> 2) & 3ULL);
    bool use_el2 = (g_ohv_state && g_ohv_state->el2_enabled) &&
                   ((el == 2U) || (el == 0U && ((hcr & ((1ULL << 34) | (1ULL << 27))) == ((1ULL << 34) | (1ULL << 27)))));
    bool e2h = (hcr & (1ULL << 34)) != 0;

    uint64_t sctlr = 0, tcr = 0, ttbr = 0;
    if (use_el2) {
        hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_SCTLR_EL2, &sctlr);
        if ((sctlr & 1ULL) == 0) {
            *out_ipa = va;
            return true;
        }
        hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_TCR_EL2, &tcr);
        bool upper = e2h && (((va >> 55) & 1ULL) != 0);
        hv_vcpu_get_sys_reg(vcpu, upper ? HV_SYS_REG_TTBR1_EL2 : HV_SYS_REG_TTBR0_EL2, &ttbr);
        uint64_t tg = upper ? ((tcr >> 30) & 3ULL) : ((tcr >> 14) & 3ULL);
        int gbits = ((upper && tg == 1ULL) || (!upper && tg == 2ULL)) ? 14 : 12;
        int stride = gbits - 3;
        int vabits = 64 - (int)(upper ? ((tcr >> 16) & 0x3fULL) : (tcr & 0x3fULL));
        int start_lvl = 3 - ((vabits - gbits + stride - 1) / stride) + 1;
        if (start_lvl < 0) {
            start_lvl = 0;
        }
        uint64_t mva = (vabits > 0 && vabits < 64) ? (va & ((1ULL << vabits) - 1ULL)) : va;
        uint64_t mask = (gbits == 14) ? 0x0000ffffffffc000ULL : 0x0000fffffffff000ULL;
        uint64_t tbl = ttbr & mask;

        for (int lvl = start_lvl; lvl <= 3; lvl++) {
            int shift = gbits + (3 - lvl) * stride;
            uint64_t idx = (mva >> shift) & ((1ULL << stride) - 1ULL);
            uint8_t *ep = ohv_gpa_to_hva(tbl + idx * 8ULL, 8, NULL);
            if (!ep) {
                return false;
            }
            uint64_t desc = 0;
            memcpy(&desc, ep, 8);
            if ((desc & 1ULL) == 0) {
                return false;
            }
            if (lvl == 3 || (desc & 2ULL) == 0) {
                uint64_t bmask = ~((1ULL << shift) - 1ULL) & 0x0000ffffffffffffULL;
                *out_ipa = (desc & bmask) | (va & ((1ULL << shift) - 1ULL));
                return true;
            }
            tbl = desc & mask;
        }
        return false;
    }

    /* EL1 translation regime (e.g. OpenAVB EL1 C runtime) */
    hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_SCTLR_EL1, &sctlr);
    if ((sctlr & 1ULL) == 0) {
        *out_ipa = va;
        return true;
    }
    hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_TCR_EL1, &tcr);
    bool upper = ((va >> 55) & 1ULL) != 0;
    hv_vcpu_get_sys_reg(vcpu, upper ? HV_SYS_REG_TTBR1_EL1 : HV_SYS_REG_TTBR0_EL1, &ttbr);
    uint64_t tg = upper ? ((tcr >> 30) & 3ULL) : ((tcr >> 14) & 3ULL);
    int gbits = ((upper && tg == 1ULL) || (!upper && tg == 2ULL)) ? 14 : 12;
    int stride = gbits - 3;
    int vabits = 64 - (int)(upper ? ((tcr >> 16) & 0x3fULL) : (tcr & 0x3fULL));
    int start_lvl = 3 - ((vabits - gbits + stride - 1) / stride) + 1;
    if (start_lvl < 0) {
        start_lvl = 0;
    }
    uint64_t mva = (vabits > 0 && vabits < 64) ? (va & ((1ULL << vabits) - 1ULL)) : va;
    uint64_t mask = (gbits == 14) ? 0x0000ffffffffc000ULL : 0x0000fffffffff000ULL;
    uint64_t tbl = ttbr & mask;

    for (int lvl = start_lvl; lvl <= 3; lvl++) {
        int shift = gbits + (3 - lvl) * stride;
        uint64_t idx = (mva >> shift) & ((1ULL << stride) - 1ULL);
        uint8_t *ep = ohv_gpa_to_hva(tbl + idx * 8ULL, 8, NULL);
        if (!ep) {
            return false;
        }
        uint64_t desc = 0;
        memcpy(&desc, ep, 8);
        if ((desc & 1ULL) == 0) {
            return false;
        }
        if (lvl == 3 || (desc & 2ULL) == 0) {
            uint64_t bmask = ~((1ULL << shift) - 1ULL) & 0x0000ffffffffffffULL;
            *out_ipa = (desc & bmask) | (va & ((1ULL << shift) - 1ULL));
            return true;
        }
        tbl = desc & mask;
    }
    return false;
}

bool ohv_translate_va_to_ipa(hv_vcpu_t vcpu, uint64_t va, uint64_t *out_ipa)
{
    return ohv_va_to_ipa(vcpu, va, out_ipa);
}

static uint64_t ohv_mmio_read(uint64_t ipa, unsigned sz)
{
    uint64_t val = 0;
    bql_lock();
    address_space_read(&address_space_memory, ipa, MEMTXATTRS_UNSPECIFIED, &val, sz);
    bql_unlock();
    return val;
}

static void ohv_mmio_write(uint64_t ipa, uint64_t val, unsigned sz)
{
    bql_lock();
    address_space_write(&address_space_memory, ipa, MEMTXATTRS_UNSPECIFIED, &val, sz);
    bql_unlock();
}

static void ohv_handle_dabort(CPUState *cpu, hv_vcpu_t vcpu, const hv_vcpu_exit_t *ex, uint64_t pc)
{
    (void)cpu;
    uint64_t syn = ex->exception.syndrome;
    uint64_t ipa = (ex->exception.physical_address & ~0x3fffULL) |
                   (ex->exception.virtual_address & 0x3fffULL);
    bool isv = ((syn >> 24) & 1ULL) != 0;

    if (isv) {
        unsigned sas = (unsigned)((syn >> 22) & 3ULL);
        unsigned sz = 1U << sas;
        bool wn = ((syn >> 6) & 1ULL) != 0;
        bool sse = ((syn >> 21) & 1ULL) != 0;
        bool sf = ((syn >> 15) & 1ULL) != 0;
        unsigned srt = (unsigned)((syn >> 16) & 0x1fULL);

        if (wn) {
            ohv_mmio_write(ipa, ohv_get_gpr(vcpu, srt), sz);
        } else {
            uint64_t v = ohv_mmio_read(ipa, sz);
            if (sse && sz < 8) {
                int bits = (int)sz * 8;
                int64_t sv = (int64_t)(v << (64 - bits)) >> (64 - bits);
                v = sf ? (uint64_t)sv : (uint64_t)(uint32_t)sv;
            }
            ohv_set_gpr(vcpu, srt, v);
        }
        hv_vcpu_set_reg(vcpu, HV_REG_PC, pc + 4);
        return;
    }

    /* ISV == 0 fallback: fetch faulting ARM64 instruction (LDP/STP/pre-idx/post-idx) */
    uint64_t insn_ipa = 0;
    if (ohv_va_to_ipa(vcpu, pc, &insn_ipa)) {
        uint8_t *ip = ohv_gpa_to_hva(insn_ipa, 4, NULL);
        if (ip) {
            uint32_t insn = 0;
            memcpy(&insn, ip, 4);

            /* LDP / STP GP registers: bits [29:26] == 0b1010 (0xa) */
            if (((insn >> 26) & 0xfU) == 0xaU) {
                bool is_64 = ((insn >> 31) & 1U) != 0;
                unsigned sz = is_64 ? 8U : 4U;
                bool is_load = ((insn >> 22) & 1U) != 0;
                unsigned rt = insn & 0x1fU;
                unsigned rt2 = (insn >> 10) & 0x1fU;
                unsigned rn = (insn >> 5) & 0x1fU;
                unsigned mode = (insn >> 23) & 3U;
                int32_t imm7 = (int32_t)((insn >> 15) & 0x7fU);
                if (imm7 & 0x40) {
                    imm7 -= 0x80;
                }
                int64_t off_bytes = (int64_t)imm7 * (int64_t)sz;

                if (is_load) {
                    uint64_t v1 = ohv_mmio_read(ipa, sz);
                    uint64_t v2 = ohv_mmio_read(ipa + sz, sz);
                    ohv_set_gpr(vcpu, rt, v1);
                    ohv_set_gpr(vcpu, rt2, v2);
                } else {
                    ohv_mmio_write(ipa, ohv_get_gpr(vcpu, rt), sz);
                    ohv_mmio_write(ipa + sz, ohv_get_gpr(vcpu, rt2), sz);
                }
                if ((mode == 1U || mode == 3U) && rn < 31U) {
                    uint64_t base = ohv_get_gpr(vcpu, rn);
                    ohv_set_gpr(vcpu, rn, (uint64_t)((int64_t)base + off_bytes));
                }
                hv_vcpu_set_reg(vcpu, HV_REG_PC, pc + 4);
                return;
            }

            /* Single-register LDR/STR pre/post-index (bits [29:27]==0b111, V[26]==0, bits[25:24]==0b00) */
            if (((insn >> 24) & 0x3fU) == 0x38U && ((insn >> 10) & 3U) != 0U) {
                unsigned size_bits = (insn >> 30) & 3U;
                unsigned sz = 1U << size_bits;
                unsigned opc = (insn >> 22) & 3U;
                bool is_load = (opc != 0U);
                unsigned rt = insn & 0x1fU;
                unsigned rn = (insn >> 5) & 0x1fU;
                int32_t imm9 = (int32_t)((insn >> 12) & 0x1ffU);
                if (imm9 & 0x100) {
                    imm9 -= 0x200;
                }
                if (is_load) {
                    ohv_set_gpr(vcpu, rt, ohv_mmio_read(ipa, sz));
                } else {
                    ohv_mmio_write(ipa, ohv_get_gpr(vcpu, rt), sz);
                }
                if (rn < 31U) {
                    uint64_t base = ohv_get_gpr(vcpu, rn);
                    ohv_set_gpr(vcpu, rn, (uint64_t)((int64_t)base + imm9));
                }
                hv_vcpu_set_reg(vcpu, HV_REG_PC, pc + 4);
                return;
            }
        }
    }

    /* Safe zero/nop fallback on unmapped MMIO */
    bool wn = ((syn >> 6) & 1ULL) != 0;
    if (!wn) {
        unsigned srt = (unsigned)((syn >> 16) & 0x1fULL);
        ohv_set_gpr(vcpu, srt, 0);
    }
    hv_vcpu_set_reg(vcpu, HV_REG_PC, pc + 4);
}

/* ==================== PSCI & System Register Emulation ==================== */

static bool ohv_handle_psci(CPUState *cpu, hv_vcpu_t vcpu)
{
    uint64_t fn = ohv_get_gpr(vcpu, 0);
    switch (fn) {
    case 0x84000000ULL: /* PSCI_VERSION -> 1.1 */
        ohv_set_gpr(vcpu, 0, 0x00010001ULL);
        return true;
    case 0x84000006ULL: /* MIGRATE_INFO_TYPE */
        ohv_set_gpr(vcpu, 0, 2ULL);
        return true;
    case 0x8400000aULL: /* PSCI_FEATURES */
    case 0xc400000aULL: {
        uint64_t q = ohv_get_gpr(vcpu, 1);
        if (q == 0x84000000ULL || q == 0xc4000003ULL || q == 0x84000002ULL ||
            q == 0xc4000004ULL || q == 0x84000008ULL || q == 0x84000009ULL) {
            ohv_set_gpr(vcpu, 0, 0ULL);
        } else {
            ohv_set_gpr(vcpu, 0, (uint64_t)-1LL);
        }
        return true;
    }
    case 0x84000004ULL: /* AFFINITY_INFO */
    case 0xc4000004ULL: {
        uint64_t target_mpidr = ohv_get_gpr(vcpu, 1);
        int tidx = ohv_cpu_index_for_mpidr(target_mpidr);
        if (tidx < 0) {
            ohv_set_gpr(vcpu, 0, (uint64_t)-2LL); /* INVALID_PARAMETERS */
        } else {
            bool on = g_ohv_cpus[tidx]->accel && g_ohv_cpus[tidx]->accel->online;
            ohv_set_gpr(vcpu, 0, on ? 0ULL : 1ULL);
        }
        return true;
    }
    case 0x84000003ULL: /* CPU_ON */
    case 0xc4000003ULL: {
        uint64_t target_mpidr = ohv_get_gpr(vcpu, 1);
        uint64_t entry = ohv_get_gpr(vcpu, 2);
        uint64_t ctx_id = ohv_get_gpr(vcpu, 3);
        int tidx = ohv_cpu_index_for_mpidr(target_mpidr);
        if (tidx < 0) {
            ohv_set_gpr(vcpu, 0, (uint64_t)-2LL);
            return true;
        }
        CPUState *tcpu = g_ohv_cpus[tidx];
        if (tcpu->accel && tcpu->accel->online) {
            ohv_set_gpr(vcpu, 0, (uint64_t)-4LL); /* ALREADY_ON */
            return true;
        }
        bql_lock();
        ohv_set_cpu_boot_entry(tidx, entry, ctx_id, g_ohv_state && g_ohv_state->el2_enabled);
        tcpu->halted = 0;
        if (tcpu->accel) {
            tcpu->accel->online = true;
        }
        tcpu->vcpu_dirty = true;
        bql_unlock();
        ohv_kick_cpu(tcpu);
        ohv_set_gpr(vcpu, 0, 0ULL);
        return true;
    }
    case 0x84000002ULL: /* CPU_OFF */
        bql_lock();
        cpu->halted = 1;
        if (cpu->accel) {
            cpu->accel->online = false;
        }
        bql_unlock();
        ohv_set_gpr(vcpu, 0, 0ULL);
        return true;
    case 0x84000008ULL: /* SYSTEM_OFF */
        bql_lock();
        qemu_system_shutdown_request(SHUTDOWN_CAUSE_GUEST_SHUTDOWN);
        bql_unlock();
        ohv_set_gpr(vcpu, 0, 0ULL);
        return true;
    case 0x84000009ULL: /* SYSTEM_RESET */
        bql_lock();
        qemu_system_reset_request(SHUTDOWN_CAUSE_GUEST_RESET);
        bql_unlock();
        ohv_set_gpr(vcpu, 0, 0ULL);
        return true;
    default:
        return false;
    }
}

/* System register traps are dispatched through ohv_sptm_handle_sysreg in ohv-sptm.c */

/* ==================== vCPU Lifecycle & Execution Thread ==================== */

static void ohv_apply_reset_state(CPUState *cpu)
{
    hv_vcpu_t vcpu = cpu->accel->fd;
    int idx = cpu->cpu_index;
    OHVBootEntry *be = &g_boot_entries[idx];

    for (int r = 0; r < 31; r++) {
        hv_vcpu_set_reg(vcpu, (hv_reg_t)(HV_REG_X0 + r), 0ULL);
    }
    if (be->configured) {
        hv_vcpu_set_reg(vcpu, HV_REG_X0, be->x0);
        hv_vcpu_set_reg(vcpu, HV_REG_LR, be->x30);
        hv_vcpu_set_reg(vcpu, HV_REG_PC, be->pc);
        hv_vcpu_set_reg(vcpu, HV_REG_CPSR,
                        (be->enter_el2 && g_ohv_state->el2_enabled) ? 0x3c9ULL : 0x3c5ULL);
    } else {
        hv_vcpu_set_reg(vcpu, HV_REG_PC, 0x00100000ULL);
        hv_vcpu_set_reg(vcpu, HV_REG_CPSR, g_ohv_state->el2_enabled ? 0x3c9ULL : 0x3c5ULL);
    }

    hv_vcpu_set_sys_reg(vcpu, HV_SYS_REG_MPIDR_EL1, ohv_mpidr_for_index(idx));
    hv_vcpu_set_sys_reg(vcpu, HV_SYS_REG_SCTLR_EL1, 0x30d00800ULL);
    hv_vcpu_set_sys_reg(vcpu, HV_SYS_REG_CPACR_EL1, (3ULL << 20));
    if (g_ohv_state->el2_enabled) {
        hv_vcpu_set_sys_reg(vcpu, HV_SYS_REG_VMPIDR_EL2, ohv_mpidr_for_index(idx));
        hv_vcpu_set_sys_reg(vcpu, HV_SYS_REG_SCTLR_EL2, 0x30c50830ULL);
        hv_vcpu_set_sys_reg(vcpu, HV_SYS_REG_HCR_EL2, (1ULL << 31) | (3ULL << 40));
        hv_vcpu_set_sys_reg(vcpu, HV_SYS_REG_CPTR_EL2, (3ULL << 20));
    }
    hv_vcpu_set_sys_reg(vcpu, HV_SYS_REG_CNTP_CTL_EL0, 0ULL);
    hv_vcpu_set_sys_reg(vcpu, HV_SYS_REG_CNTV_CTL_EL0, 0ULL);
    hv_vcpu_set_sys_reg(vcpu, HV_SYS_REG_CNTP_CVAL_EL0, 0ULL);
    hv_vcpu_set_sys_reg(vcpu, HV_SYS_REG_CNTV_CVAL_EL0, 0ULL);
    hv_vcpu_set_vtimer_offset(vcpu, g_ohv_state->vtimer_offset);
    hv_vcpu_set_vtimer_mask(vcpu, false);
    cpu->accel->vtimer_masked = false;

    ohv_sptm_init_vcpu(cpu, vcpu, &cpu->accel->gxf);
    cpu->vcpu_dirty = false;
}

static bool ohv_update_timer_and_irqs(CPUState *cpu, hv_vcpu_t vcpu)
{
    uint64_t cntv_ctl = 0, cntp_ctl = 0, cnthp_ctl = 0;
    hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_CNTV_CTL_EL0, &cntv_ctl);
    hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_CNTP_CTL_EL0, &cntp_ctl);
    if (g_ohv_state && g_ohv_state->el2_enabled) {
        hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_CNTHP_CTL_EL2, &cnthp_ctl);
    }

    bool vt_fire = ((cntv_ctl & 7ULL) == 5ULL); /* ENABLE=1, IMASK=0, ISTATUS=1 */
    bool pt_fire = ((cntp_ctl & 7ULL) == 5ULL) || ((cnthp_ctl & 7ULL) == 5ULL);
    if (!vt_fire && cpu->accel->vtimer_masked) {
        cpu->accel->vtimer_masked = false;
        hv_vcpu_set_vtimer_mask(vcpu, false);
    }

    bool ipi_fire = (atomic_load(&cpu->accel->ipi_pending_sr) != 0);
    bool irq = atomic_load(&cpu->accel->irq_line);
    bool fiq = atomic_load(&cpu->accel->fiq_line) || vt_fire || pt_fire || ipi_fire;

    /* Hold back asynchronous IRQ/FIQ while executing inside Guarded Mode (SPTM/TXM) */
    if (cpu->accel->gxf.guarded) {
        return false;
    }

    hv_vcpu_set_pending_interrupt(vcpu, HV_INTERRUPT_TYPE_IRQ, irq);
    hv_vcpu_set_pending_interrupt(vcpu, HV_INTERRUPT_TYPE_FIQ, fiq);
    return irq || fiq;
}

static int ohv_vcpu_exec(CPUState *cpu)
{
    hv_vcpu_t vcpu = cpu->accel->fd;
    hv_vcpu_exit_t *exitp = cpu->accel->exit;

    if (qemu_shutdown_requested_get()) {
        ohv_wfi_sleep_ms(1);
        return EXCP_INTERRUPT;
    }

    if (cpu->vcpu_dirty) {
        ohv_apply_reset_state(cpu);
    }

    if (cpu->halted) {
        ohv_wfi_sleep_ms(10);
        return EXCP_HLT;
    }

    ohv_update_timer_and_irqs(cpu, vcpu);

    bql_unlock();
    hv_return_t r = hv_vcpu_run(vcpu);
    bql_lock();

    static uint64_t s_last_trace_ns;
    static int s_trace_env = -1;
    if (unlikely(s_trace_env < 0)) {
        const char *e = getenv("OHV_TRACE");
        s_trace_env = (e && e[0] && e[0] != '0') ? 1 : 0;
    }
    if (unlikely(s_trace_env > 0) && cpu->cpu_index == 0) {
        uint64_t now = qemu_clock_get_ns(QEMU_CLOCK_REALTIME);
        if (now - s_last_trace_ns > 1000000000ULL) {
            s_last_trace_ns = now;
            uint64_t t_pc = 0, t_lr = 0, t_cp = 0, t_elr = 0, t_esr = 0, t_far = 0, t_sct = 0, t_vbar = 0;
            uint64_t t_tcr1 = 0, t_tt01 = 0, t_tt11 = 0, t_cntv = 0, t_cntp = 0, t_fp = 0, t_x19 = 0;
            hv_vcpu_get_reg(vcpu, HV_REG_PC, &t_pc);
            hv_vcpu_get_reg(vcpu, HV_REG_LR, &t_lr);
            hv_vcpu_get_reg(vcpu, HV_REG_FP, &t_fp);
            hv_vcpu_get_reg(vcpu, HV_REG_X19, &t_x19);
            hv_vcpu_get_reg(vcpu, HV_REG_CPSR, &t_cp);
            hv_sys_reg_t r_elr  = g_ohv_state->el2_enabled ? HV_SYS_REG_ELR_EL2   : HV_SYS_REG_ELR_EL1;
            hv_sys_reg_t r_esr  = g_ohv_state->el2_enabled ? HV_SYS_REG_ESR_EL2   : HV_SYS_REG_ESR_EL1;
            hv_sys_reg_t r_far  = g_ohv_state->el2_enabled ? HV_SYS_REG_FAR_EL2   : HV_SYS_REG_FAR_EL1;
            hv_sys_reg_t r_sct  = g_ohv_state->el2_enabled ? HV_SYS_REG_SCTLR_EL2 : HV_SYS_REG_SCTLR_EL1;
            hv_sys_reg_t r_vbar = g_ohv_state->el2_enabled ? HV_SYS_REG_VBAR_EL2  : HV_SYS_REG_VBAR_EL1;
            hv_vcpu_get_sys_reg(vcpu, r_elr, &t_elr);
            hv_vcpu_get_sys_reg(vcpu, r_esr, &t_esr);
            hv_vcpu_get_sys_reg(vcpu, r_far, &t_far);
            hv_vcpu_get_sys_reg(vcpu, r_sct, &t_sct);
            hv_vcpu_get_sys_reg(vcpu, r_vbar, &t_vbar);
            hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_TCR_EL1, &t_tcr1);
            hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_TTBR0_EL1, &t_tt01);
            hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_TTBR1_EL1, &t_tt11);
            hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_CNTV_CTL_EL0, &t_cntv);
            hv_vcpu_get_sys_reg(vcpu, HV_SYS_REG_CNTP_CTL_EL0, &t_cntp);
            fprintf(stderr,
                    "[OHV-HB] cpu0 reason=%u pc=0x%llx lr=0x%llx cpsr=0x%llx vbar=0x%llx "
                    "cntv=0x%llx cntp=0x%llx x19=0x%llx tt0=0x%llx tt1=0x%llx guarded=%d gl0=%d genter=%u\n",
                    (unsigned)exitp->reason, (unsigned long long)t_pc, (unsigned long long)t_lr,
                    (unsigned long long)t_cp, (unsigned long long)t_vbar,
                    (unsigned long long)t_cntv, (unsigned long long)t_cntp,
                    (unsigned long long)t_x19,
                    (unsigned long long)t_tt01, (unsigned long long)t_tt11,
                    (int)cpu->accel->gxf.guarded, (int)cpu->accel->gxf.in_gl0,
                    cpu->accel->gxf.genter_cnt);
            if (t_fp > 0xffffff0000000000ULL) {
                char bt[512];
                int bpos = 0;
                uint64_t cur_fp = t_fp;
                for (int fi = 0; fi < 10 && cur_fp > 0xffffff0000000000ULL && (cur_fp & 7ULL) == 0; fi++) {
                    uint64_t f_ipa = 0;
                    if (!ohv_translate_va_to_ipa(vcpu, cur_fp, &f_ipa)) {
                        break;
                    }
                    uint64_t *fp_hva = ohv_gpa_to_hva(f_ipa, 16, NULL);
                    if (!fp_hva) {
                        break;
                    }
                    uint64_t next_fp = fp_hva[0];
                    uint64_t ret_lr  = fp_hva[1] | 0xffffff8000000000ULL;
                    bpos += snprintf(bt + bpos, sizeof(bt) - (size_t)bpos,
                                     "%s0x%llx", (fi == 0 ? "" : " <- "),
                                     (unsigned long long)ret_lr);
                    if (next_fp <= cur_fp || next_fp - cur_fp > 0x10000ULL) {
                        break;
                    }
                    cur_fp = next_fp;
                }
                if (bpos > 0) {
                    fprintf(stderr, "[OHV-BT] %s\n", bt);
                }
            }
            const char *elog = ohv_get_sptm_elog_msg();
            if (elog) {
                fprintf(stderr, "[SPTM-ELOG] %.900s\n", elog);
            }
        }
    }

    if (r != HV_SUCCESS) {
        error_report("ohv: hv_vcpu_run failed on cpu %d: 0x%x", cpu->cpu_index, (unsigned)r);
        return EXCP_INTERRUPT;
    }

    uint64_t pc = 0;
    hv_vcpu_get_reg(vcpu, HV_REG_PC, &pc);

    switch (exitp->reason) {
    case HV_EXIT_REASON_EXCEPTION: {
        uint64_t syn = exitp->exception.syndrome;
        uint32_t ec = (uint32_t)((syn >> 26) & 0x3fULL);

        if (ec == 0x24U || ec == 0x25U) {
            bql_unlock();
            ohv_handle_dabort(cpu, vcpu, exitp, pc);
            bql_lock();
        } else if (ec == 0x17U) { /* SMC #imm16 */
            uint16_t imm = (uint16_t)(syn & 0xffffULL);
            if (imm != 0U) {
                bql_unlock();
                bool handled = ohv_handle_sptm_smc(cpu, vcpu, &cpu->accel->gxf, imm, pc);
                bql_lock();
                if (!handled) {
                    hv_vcpu_set_reg(vcpu, HV_REG_PC, pc + 4);
                }
            } else {
                if (!ohv_handle_psci(cpu, vcpu)) {
                    ohv_set_gpr(vcpu, 0, (uint64_t)-1LL);
                }
                hv_vcpu_set_reg(vcpu, HV_REG_PC, pc + 4);
            }
        } else if (ec == 0x16U) { /* HVC #imm16 (HV_REG_PC is already hvc_pc + 4!) */
            uint16_t imm = (uint16_t)(syn & 0xffffULL);
            if (imm != 0U) {
                bql_unlock();
                (void)ohv_handle_sptm_smc(cpu, vcpu, &cpu->accel->gxf, imm, pc);
                bql_lock();
            } else {
                if (!ohv_handle_psci(cpu, vcpu)) {
                    ohv_set_gpr(vcpu, 0, (uint64_t)-1LL);
                }
            }
        } else if (ec == 0x18U) { /* MSR / MRS */
            bql_unlock();
            ohv_sptm_handle_sysreg(cpu, vcpu, &cpu->accel->gxf, syn, pc);
            bql_lock();
            hv_vcpu_set_reg(vcpu, HV_REG_PC, pc + 4);
        } else if (ec == 0x01U) { /* WFI / WFE */
            hv_vcpu_set_reg(vcpu, HV_REG_PC, pc + 4);
            if (!ohv_update_timer_and_irqs(cpu, vcpu)) {
                ohv_wfi_sleep_ms(2);
            }
        } else {
            uint64_t g_esr = 0, g_elr = 0, g_far = 0;
            hv_vcpu_get_sys_reg(vcpu, g_ohv_state->el2_enabled ? HV_SYS_REG_ESR_EL2 : HV_SYS_REG_ESR_EL1, &g_esr);
            hv_vcpu_get_sys_reg(vcpu, g_ohv_state->el2_enabled ? HV_SYS_REG_ELR_EL2 : HV_SYS_REG_ELR_EL1, &g_elr);
            hv_vcpu_get_sys_reg(vcpu, g_ohv_state->el2_enabled ? HV_SYS_REG_FAR_EL2 : HV_SYS_REG_FAR_EL1, &g_far);
            error_report("ohv: unhandled guest exception cpu=%d EC=0x%x syn=0x%llx pc=0x%llx va=0x%llx pa=0x%llx "
                         "(guest ESR=0x%llx ELR=0x%llx FAR=0x%llx)",
                         cpu->cpu_index, ec, (unsigned long long)syn,
                         (unsigned long long)pc,
                         (unsigned long long)exitp->exception.virtual_address,
                         (unsigned long long)exitp->exception.physical_address,
                         (unsigned long long)g_esr,
                         (unsigned long long)g_elr,
                         (unsigned long long)g_far);
            qemu_system_guest_panicked(NULL);
        }
        break;
    }
    case HV_EXIT_REASON_VTIMER_ACTIVATED:
        cpu->accel->vtimer_masked = true;
        hv_vcpu_set_vtimer_mask(vcpu, true);
        atomic_store(&cpu->accel->vtimer_fiq, true);
        break;
    case HV_EXIT_REASON_CANCELED: {
        /* ARMv8 EVNTEN event stream: if vCPU was parked on WFE (0xd503205f), wake it to PC+4 */
        uint64_t pc_ipa = 0;
        if (ohv_translate_va_to_ipa(vcpu, pc, &pc_ipa)) {
            const uint32_t *iw = ohv_gpa_to_hva(pc_ipa & ~3ULL, 4, NULL);
            if (iw && *iw == 0xd503205fU) {
                hv_vcpu_set_reg(vcpu, HV_REG_PC, pc + 4);
            }
        }
        break;
    }
    default:
        break;
    }

    return 0;
}

static void *ohv_cpu_thread_fn(void *arg)
{
    CPUState *cpu = arg;

    /* Promote vCPU thread onto Apple Silicon S/P cores */
    (void)pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);

    rcu_register_thread();
    bql_lock();
    qemu_thread_get_self(cpu->thread);
    cpu->thread_id = qemu_get_thread_id();
    current_cpu = cpu;

    cpu->accel = g_new0(AccelCPUState, 1);
    struct sigaction sigact;
    memset(&sigact, 0, sizeof(sigact));
    sigact.sa_handler = ohv_dummy_sig;
    sigaction(SIG_IPI, &sigact, NULL);
    pthread_sigmask(SIG_BLOCK, NULL, &cpu->accel->unblock_ipi_mask);
    sigdelset(&cpu->accel->unblock_ipi_mask, SIG_IPI);

    hv_return_t r = hv_vcpu_create(&cpu->accel->fd, &cpu->accel->exit, NULL);
    if (r != HV_SUCCESS) {
        error_report("ohv: hv_vcpu_create failed on cpu %d: 0x%x", cpu->cpu_index, (unsigned)r);
        abort();
    }
    cpu->accel->fd_valid = true;
    hv_vcpu_set_trap_debug_exceptions(cpu->accel->fd, false);

    if (cpu->cpu_index >= 0 && cpu->cpu_index < OHV_MAX_CPUS) {
        g_ohv_cpus[cpu->cpu_index] = cpu;
    }
    cpu->accel->online = (cpu->cpu_index == 0);
    if (cpu->cpu_index != 0) {
        cpu->halted = 1;
    }
    cpu->vcpu_dirty = true;

    cpu_thread_signal_created(cpu);
    qemu_guest_random_seed_thread_part2(cpu->random_seed);

    do {
        qemu_process_cpu_events(cpu);
        if (cpu_can_run(cpu)) {
            int ret = ohv_vcpu_exec(cpu);
            if (ret == EXCP_DEBUG) {
                cpu_handle_guest_debug(cpu);
            }
        }
    } while (!cpu->unplug || cpu_can_run(cpu));

    cpu->accel->fd_valid = false;
    hv_vcpu_destroy(cpu->accel->fd);
    g_free(cpu->accel);
    cpu->accel = NULL;
    cpu_thread_signal_destroyed(cpu);
    bql_unlock();
    rcu_unregister_thread();
    return NULL;
}

static void ohv_start_vcpu_thread(CPUState *cpu)
{
    char name[VCPU_THREAD_NAME_SIZE];
    snprintf(name, sizeof(name), "CPU %d/OHV", cpu->cpu_index);
    qemu_thread_create(cpu->thread, name, ohv_cpu_thread_fn, cpu, QEMU_THREAD_JOINABLE);
}

static void ohv_kick_vcpu_thread(CPUState *cpu)
{
    cpus_kick_thread(cpu);
    if (cpu && cpu->accel && cpu->accel->fd_valid) {
        hv_vcpu_t vcpus[1] = { cpu->accel->fd };
        (void)hv_vcpus_exit(vcpus, 1);
    }
    qemu_mutex_lock(&g_ohv_wfi_lock);
    qemu_cond_broadcast(&g_ohv_wfi_cond);
    qemu_mutex_unlock(&g_ohv_wfi_lock);
}

static void do_ohv_sync_state(CPUState *cpu, run_on_cpu_data arg)
{
    (void)arg;
    if (!cpu->vcpu_dirty && cpu->accel && cpu->accel->fd_valid) {
        ARMCPU *arm = ARM_CPU(cpu);
        for (int i = 0; i < 31; i++) {
            uint64_t v = 0;
            hv_vcpu_get_reg(cpu->accel->fd, (hv_reg_t)(HV_REG_X0 + i), &v);
            arm->env.xregs[i] = v;
        }
        uint64_t pc = 0;
        hv_vcpu_get_reg(cpu->accel->fd, HV_REG_PC, &pc);
        arm->env.pc = pc;
    }
}

static void ohv_cpu_synchronize_state(CPUState *cpu)
{
    if (!cpu->vcpu_dirty) {
        run_on_cpu(cpu, do_ohv_sync_state, RUN_ON_CPU_NULL);
    }
}

static void do_ohv_mark_dirty(CPUState *cpu, run_on_cpu_data arg)
{
    (void)arg;
    cpu->vcpu_dirty = true;
}

static void ohv_cpu_synchronize_post_reset(CPUState *cpu)
{
    run_on_cpu(cpu, do_ohv_mark_dirty, RUN_ON_CPU_NULL);
}

static void ohv_cpu_synchronize_post_init(CPUState *cpu)
{
    run_on_cpu(cpu, do_ohv_mark_dirty, RUN_ON_CPU_NULL);
}

static void ohv_cpu_synchronize_pre_loadvm(CPUState *cpu)
{
    run_on_cpu(cpu, do_ohv_mark_dirty, RUN_ON_CPU_NULL);
}

uint64_t ohv_get_vtimer_offset(void)
{
    return g_ohv_state ? g_ohv_state->vtimer_offset : 0ULL;
}

void ohv_unmask_vtimer(CPUState *cpu)
{
    if (cpu && cpu->accel && cpu->accel->fd_valid) {
        cpu->accel->vtimer_masked = false;
        atomic_store(&cpu->accel->vtimer_fiq, false);
        hv_vcpu_set_vtimer_mask(cpu->accel->fd, false);
    }
}

static void ohv_trace_timer_cb(void *opaque)
{
    QEMUTimer *tm = opaque;
    if (g_ohv_cpus[0]) {
        ohv_kick_cpu(g_ohv_cpus[0]);
    }
    /* ARMv8 WFE event stream (EVNTEN): wake WFE deadline loops every 10 ms */
    timer_mod(tm, qemu_clock_get_ms(QEMU_CLOCK_REALTIME) + 10);
}

static int ohv_accel_init(AccelState *as, MachineState *ms)
{
    OHVState *s = OHV_STATE(as);

    if (!g_ohv_cond_inited) {
        qemu_mutex_init(&g_ohv_wfi_lock);
        qemu_cond_init(&g_ohv_wfi_cond);
        struct sigaction csa;
        memset(&csa, 0, sizeof(csa));
        csa.sa_sigaction = ohv_crash_sig;
        csa.sa_flags = SA_SIGINFO;
        sigaction(SIGSEGV, &csa, NULL);
        sigaction(SIGBUS, &csa, NULL);
        g_ohv_cond_inited = true;
    }
    qemu_mutex_init(&s->slot_lock);
    s->vtimer_offset = mach_absolute_time();

    char *fw_dir = object_property_get_str(OBJECT(ms), "fw-dir", NULL);
    bool direct_os_boot = (fw_dir && fw_dir[0] != '\0');
    g_free(fw_dir);

    hv_vm_config_t cfg = hv_vm_config_create();
    bool el2_sup = false;
    hv_vm_config_get_el2_supported(&el2_sup);
    s->el2_enabled = el2_sup && !direct_os_boot;
    if (s->el2_enabled) {
        hv_vm_config_set_el2_enabled(cfg, true);
    }
    uint32_t max_ipa = 0;
    hv_vm_config_get_max_ipa_size(&max_ipa);
    if (max_ipa >= 40) {
        hv_vm_config_set_ipa_size(cfg, 40);
    }

    hv_return_t ret = hv_vm_create(cfg);
    if (ret == HV_DENIED) {
        error_report("ohv: Hypervisor.framework access denied — sign binary with com.apple.security.hypervisor");
        exit(1);
    }
    if (ret != HV_SUCCESS) {
        error_report("ohv: hv_vm_create(el2=%d, ipa=%u) failed: 0x%x",
                     (int)el2_sup, max_ipa, (unsigned)ret);
        exit(1);
    }

    g_ohv_state = s;
    memory_listener_register(&ohv_memory_listener, &address_space_memory);
    {
        QEMUTimer *tm = timer_new_ms(QEMU_CLOCK_REALTIME, ohv_trace_timer_cb, NULL);
        timer_init_ms(tm, QEMU_CLOCK_REALTIME, ohv_trace_timer_cb, tm);
        timer_mod(tm, qemu_clock_get_ms(QEMU_CLOCK_REALTIME) + 10);
    }
    return 0;
}

static int ohv_gdbstub_sstep_flags(AccelState *as)
{
    (void)as;
    return SSTEP_ENABLE | SSTEP_NOIRQ;
}

static void ohv_accel_class_init(ObjectClass *oc, const void *data)
{
    (void)data;
    AccelClass *ac = ACCEL_CLASS(oc);
    ac->name = "OHV";
    ac->init_machine = ohv_accel_init;
    ac->allowed = &ohv_allowed;
    ac->gdbstub_supported_sstep_flags = ohv_gdbstub_sstep_flags;
}

static void ohv_accel_ops_class_init(ObjectClass *oc, const void *data)
{
    (void)data;
    AccelOpsClass *ops = ACCEL_OPS_CLASS(oc);
    ops->create_vcpu_thread = ohv_start_vcpu_thread;
    ops->kick_vcpu_thread = ohv_kick_vcpu_thread;
    ops->handle_interrupt = generic_handle_interrupt;
    ops->synchronize_post_reset = ohv_cpu_synchronize_post_reset;
    ops->synchronize_post_init = ohv_cpu_synchronize_post_init;
    ops->synchronize_state = ohv_cpu_synchronize_state;
    ops->synchronize_pre_loadvm = ohv_cpu_synchronize_pre_loadvm;
}

static const TypeInfo ohv_accel_type = {
    .name = TYPE_OHV_ACCEL,
    .parent = TYPE_ACCEL,
    .instance_size = sizeof(OHVState),
    .class_init = ohv_accel_class_init,
};

static const TypeInfo ohv_accel_ops_type = {
    .name = ACCEL_OPS_NAME("ohv"),
    .parent = TYPE_ACCEL_OPS,
    .class_init = ohv_accel_ops_class_init,
    .abstract = true,
};

static void ohv_type_init(void)
{
    type_register_static(&ohv_accel_type);
    type_register_static(&ohv_accel_ops_type);
}

type_init(ohv_type_init);
