/* Exercise the worker's startup handshake without starting a Hypervisor VM. */
#include "system/ohv_sep_t8110.h"
#include <Hypervisor/Hypervisor.h>
#include <errno.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>

static OHVSEPSharedState state;
static const char *fault;
static bool injected;
static bool reached_vcpu;

static void *test_mmap(int fd, size_t size);
static void *test_calloc(size_t count, size_t size);
static hv_return_t test_hv_map(hv_ipa_t ipa);

#define mmap(addr, size, prot, flags, fd, offset) test_mmap(fd, size)
#define calloc test_calloc
#define hv_vm_create(...) HV_SUCCESS
#define hv_vm_map(addr, ipa, size, flags) test_hv_map(ipa)
#define hv_vcpu_create(...) (reached_vcpu = true, HV_ERROR)
#define main worker_main
#include "../accel/ohv/t8110_sep_worker.c"
#undef main
#undef calloc
#undef mmap

static void *test_mmap(int fd, size_t size)
{
    if (fd == 3) {
        return &state;
    }
    if ((fd == -1 && size == T8110_SEP_ROM_WINDOW && !strcmp(fault, "rom")) ||
        (fd == -1 && size == T8110_SEP_EARLY_SIZE && !strcmp(fault, "early")) ||
        (fd == -1 && size == T8110_SEP_RAM_SIZE && !strcmp(fault, "ram")) ||
        (fd == 4 && !strcmp(fault, "tz0")) ||
        (fd == 5 && !strcmp(fault, "ap-dram")) ||
        (fd == 6 && !strcmp(fault, "work-ram"))) {
        injected = true;
        errno = ENOMEM;
        return MAP_FAILED;
    }
    return mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
}

static void *test_calloc(size_t count, size_t size)
{
    if ((size == sizeof(SEPWorkerCtx) && !strcmp(fault, "context")) ||
        (size == SEP_STORAGE_SIZE && !strcmp(fault, "storage"))) {
        injected = true;
        errno = ENOMEM;
        return NULL;
    }
    return calloc(count, size);
}

static hv_return_t test_hv_map(hv_ipa_t ipa)
{
    if ((ipa == state.ap_dram_base && !strcmp(fault, "hv-dram")) ||
        (ipa == state.work_ram_base && !strcmp(fault, "hv-work")) ||
        (ipa == T8110_SEP_RUNTIME_IPA && !strcmp(fault, "hv-runtime"))) {
        injected = true;
        return HV_ERROR;
    }
    return HV_SUCCESS;
}

int main(int argc, char **argv)
{
    if (argc != 3) {
        return 2;
    }
    fault = argv[1];
    state.ap_dram_base = 0x800000000ULL;
    state.work_ram_base = 0x70000000ULL;
    state.ap_dram_size = state.work_ram_size = 0x4000;
    int rc = worker_main(argc - 1, argv + 1);
    int expected_rc = !strncmp(fault, "hv-", 3) ? -5 : -3;
    if (!injected || reached_vcpu || !rc || !atomic_load(&state.worker_started) ||
        atomic_load(&state.worker_rc) != expected_rc) {
        fprintf(stderr, "%s: injected=%d reached_vcpu=%d exit=%d started=%d worker_rc=%d\n",
                fault, injected, reached_vcpu, rc, (int)atomic_load(&state.worker_started),
                atomic_load(&state.worker_rc));
        return 1;
    }
    return 0;
}
