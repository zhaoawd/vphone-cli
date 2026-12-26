/* Exercise T8110 devices through their guest-visible registers. */
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

typedef uint64_t hwaddr;
typedef bool *qemu_irq;
typedef struct MemoryRegionOps {
    uint64_t (*read)(void *, hwaddr, unsigned);
    void (*write)(void *, hwaddr, uint64_t, unsigned);
    int endianness;
} MemoryRegionOps;

#define ARRAY_SIZE(a) (sizeof(a) / sizeof((a)[0]))
#define DEVICE_LITTLE_ENDIAN 0
#define g_malloc malloc
#define g_free free
#define MiB (1ULL << 20)
#define GiB (1ULL << 30)
#define QEMU_ALIGN_UP(n, alignment) (((n) + (alignment) - 1) & ~((alignment) - 1))

static void qemu_set_irq(qemu_irq irq, int level)
{
    *irq = level;
}

enum { DESC = 0, HEADER = 64, STATUS = 96, DATA = 512 };
enum { MEMTX_OK = 0, MEMTX_ERROR = 1, MEMTXATTRS_UNSPECIFIED = 0 };

typedef struct AddressSpace {
    uint8_t bytes[1024];
    hwaddr fail;
} AddressSpace;

static AddressSpace address_space_memory;
static int shutdown_code;

#define SHUTDOWN_CAUSE_HOST_ERROR 1
#define error_report(...) ((void)0)

static void qemu_system_shutdown_request_with_code(int cause, int code)
{
    assert(cause == SHUTDOWN_CAUSE_HOST_ERROR);
    shutdown_code = code;
}

static int address_space_read(AddressSpace *as, hwaddr addr, int attrs, void *buf, size_t size)
{
    (void)attrs;
    assert(addr + size <= sizeof(as->bytes));
    /* A failed multi-region read can still modify the destination. */
    memcpy(buf, as->bytes + addr, size);
    return addr == as->fail ? MEMTX_ERROR : MEMTX_OK;
}

static int address_space_write(AddressSpace *as, hwaddr addr, int attrs, const void *buf, size_t size)
{
    (void)attrs;
    assert(addr + size <= sizeof(as->bytes));
    if (addr == as->fail) {
        return MEMTX_ERROR;
    }
    memcpy(as->bytes + addr, buf, size);
    return MEMTX_OK;
}

#include "devices.inc"

static void test_spmi(void)
{
    for (unsigned n = 1; n <= 8; n++) {
        T8110SPMIState sp = { 0 };
        /* Write n bytes at 0x100. Only the final word completes the request. */
        spmi_ops.write(&sp, 4, 0x01000030 | (n - 1), 4);
        spmi_ops.write(&sp, 4, 0x04030201, 4);
        if (n > 4) {
            assert(spmi_ops.read(&sp, 0, 4) & (1U << 24));
            spmi_ops.write(&sp, 4, 0x08070605, 4);
        }
        assert(spmi_ops.read(&sp, 8, 4) & (1U << 15));

        /* Read all eight bytes, including any untouched tail. */
        spmi_ops.write(&sp, 4, 0x0100003f, 4);
        assert((spmi_ops.read(&sp, 8, 4) >> 16) == 0xff);
        uint64_t data = spmi_ops.read(&sp, 8, 4);
        data |= spmi_ops.read(&sp, 8, 4) << 32;
        assert(data == (0x0807060504030201ULL & (UINT64_MAX >> (64 - 8 * n))));
    }
}

static void test_block(uint32_t type, uint64_t sector, hwaddr fail)
{
    uint8_t disk[512] = { 0 };
    SimpleVirtioBlkState blk = { .backing = disk, .backing_size = sizeof(disk) };
    SimpleVirtioBlockHeader header = { .type = type, .sector = sector };
    SimpleVirtioSegment desc[] = {
        { .ipa = HEADER, .size = sizeof(header) },
        { .ipa = DATA, .size = sizeof(disk) },
        { .ipa = STATUS, .size = 1 },
    };
    uint8_t *ram = address_space_memory.bytes;
    address_space_memory.fail = fail;
    shutdown_code = 0;
    memcpy(ram + DESC, desc, sizeof(desc));
    memcpy(ram + HEADER, &header, sizeof(header));
    ram[STATUS] = 0xff;
    memset(ram + DATA, 0x5a, sizeof(disk));
    svirt_blk_ops.write(&blk, 0x408, DESC, 8);
    if (fail == DESC || fail == STATUS) {
        assert(shutdown_code == EXIT_FAILURE);
        assert(ram[STATUS] == 0xff);
        return;
    }
    assert(shutdown_code == 0);
    assert(svirt_blk_ops.read(&blk, 0x10, 4) == 1);
    if (fail == UINT64_MAX && sector == 0) {
        assert(ram[STATUS] == 0);
        assert(disk[0] == (type ? 0x5a : 0));
        assert(!memcmp(disk, ram + DATA, sizeof(disk)));
    } else {
        assert(ram[STATUS] == 1);
        assert(disk[0] == 0 && ram[DATA] == 0x5a);
    }
}

int main(void)
{
    assert(t8110_dram_size(0) == 4 * GiB);
    assert(t8110_dram_size(3 * GiB + 1) == 3 * GiB + 32 * MiB);
    assert(t8110_dram_size(4 * GiB) == T8110_SHADOW_BASE - T8110_DRAM_BASE);
    assert(t8110_dram_size(4 * GiB + 1) == 0);
    assert(t8110_dram_size(6 * GiB) == 0);
    assert(t8110_dram_size(UINT64_MAX) == 0);
    test_spmi();
    for (uint32_t type = 0; type <= 1; type++) {
        test_block(type, 0, UINT64_MAX);
        test_block(type, 0, DATA);
        test_block(type, 0, HEADER);
        test_block(type, 0, DESC);
        test_block(type, 0, STATUS);
        test_block(type, 1, UINT64_MAX);
        test_block(type, 1ULL << 55, UINT64_MAX); /* Sector-to-byte overflow. */
    }
    puts("T8110 device tests passed");
    return 0;
}
