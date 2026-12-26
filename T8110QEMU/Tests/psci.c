#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

typedef struct { bool online; } AccelCPUState;
typedef struct { AccelCPUState *accel; bool halted, vcpu_dirty; } CPUState;
typedef uint64_t *hv_vcpu_t;
static CPUState *g_ohv_cpus[2];
static struct { bool el2_enabled; } *g_ohv_state;
static int kicks, shutdowns, resets;
static uint64_t boot_pc, boot_arg;
#define bql_locked() true
#define bql_lock() do { fputs("recursive BQL acquisition\n", stderr); exit(1); } while (0)
#define bql_unlock() exit(1)
#define ohv_get_gpr(v, i) ((v)[i])
#define ohv_set_gpr(v, i, x) ((v)[i] = (x))
#define ohv_cpu_index_for_mpidr(id) ((id) < 2 ? (int)(id) : -1)
#define qemu_system_shutdown_request(reason) shutdowns++
#define qemu_system_reset_request(reason) resets++

static void ohv_set_cpu_boot_entry(int id, uint64_t pc, uint64_t arg, bool el2)
{
    assert(id == 1 && !el2);
    boot_pc = pc;
    boot_arg = arg;
}

static void ohv_kick_cpu(CPUState *cpu)
{
    assert(cpu == g_ohv_cpus[1]);
    kicks++;
}

#include "psci.inc"

int main(void)
{
    AccelCPUState running = { true }, stopped = { false };
    CPUState cpu0 = { &running, false, false }, cpu1 = { &stopped, true, false };
    g_ohv_cpus[0] = &cpu0;
    g_ohv_cpus[1] = &cpu1;
    uint64_t regs[] = { 0xc4000003, 1, 0x4000, 42 };
    assert(ohv_handle_psci(&cpu0, regs) && regs[0] == 0);
    assert(boot_pc == 0x4000 && boot_arg == 42 && kicks == 1);
    assert(!cpu1.halted && cpu1.accel->online && cpu1.vcpu_dirty);
    regs[0] = 0x84000002;
    assert(ohv_handle_psci(&cpu1, regs) && regs[0] == 0);
    assert(cpu1.halted && !cpu1.accel->online);
    regs[0] = 0x84000008;
    assert(ohv_handle_psci(&cpu0, regs) && shutdowns == 1);
    regs[0] = 0x84000009;
    assert(ohv_handle_psci(&cpu0, regs) && resets == 1);
    puts("PSCI power transitions passed with caller-owned BQL");
}
