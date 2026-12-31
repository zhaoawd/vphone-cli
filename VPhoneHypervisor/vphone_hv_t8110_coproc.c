#define _DARWIN_C_SOURCE
#include "vphone_hv_t8110_coproc.h"
#include "vphone_hv_t8110_dcp_vm.h"
#include "vphone_hv_t8110_gfx_vm.h"
#include "vphone_hv_qos.h"

#include <Hypervisor/Hypervisor.h>
#include <bsm/libbsm.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <mach/mach_time.h>
#include <mach/mach_vm.h>
#include <poll.h>
#include <servers/bootstrap.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

extern char **environ;

#define T8110_RAM_PORT_ASK   0x56503841U
#define T8110_RAM_PORT_GIVE  0x56503842U
#define T8110_ASK_LIMIT_MS   30000U

typedef struct {
    mach_msg_header_t h;
    mach_msg_body_t body;
    mach_msg_port_descriptor_t port;
} t8110_ram_port_give_t;

struct vphone_t8110_ram {
    uint8_t    *ptr;
    uint64_t    dram_base;
    uint64_t    dram_size;
    mach_port_t rw_port;
    mach_port_t ro_port;
    bool        owns_mapping;
    int         fallback_rw_fd;
    int         fallback_ro_fd;
};

struct vphone_t8110_coproc {
    vphone_t8110_worker_role_t role;
    pid_t                      pid;
    int                        sock_fd;
    uint32_t                   next_seq;
    uint64_t                   epoch;
    uint32_t                   irq_levels;
    uint64_t                   wire_bytes;
    uint64_t                   messages;
    vphone_t8110_hello_t       hello;
    bool                       closed;
};

static vphone_t8110_worker_custom_fn g_custom_fn = NULL;
static void *g_custom_ctx = NULL;

void vphone_t8110_coproc_set_custom_handler(vphone_t8110_worker_custom_fn fn, void *user_ctx) {
    g_custom_fn = fn;
    g_custom_ctx = user_ctx;
}

static void set_err(char *buf, size_t cap, const char *msg) {
    if (buf && cap > 0) {
        snprintf(buf, cap, "%s", msg ? msg : "unknown error");
    }
}

/* ==================== Shared Ledger-Tagged Mach DRAM Aperture ==================== */

static bool derive_ro_subentry(mach_port_t rw_entry, void *ptr, uint64_t size, mach_port_t *out_ro) {
    *out_ro = MACH_PORT_NULL;
    memory_object_size_t ro_sz = size;
    kern_return_t kr = mach_make_memory_entry_64(
        mach_task_self(), &ro_sz, 0,
        VM_PROT_READ, out_ro, rw_entry);
    if (kr == KERN_SUCCESS && MACH_PORT_VALID(*out_ro) && ro_sz >= size) {
        return true;
    }
    if (MACH_PORT_VALID(*out_ro)) {
        (void)mach_port_deallocate(mach_task_self(), *out_ro);
        *out_ro = MACH_PORT_NULL;
    }
    ro_sz = size;
    kr = mach_make_memory_entry_64(
        mach_task_self(), &ro_sz, (memory_object_offset_t)(uintptr_t)ptr,
        MAP_MEM_VM_SHARE | VM_PROT_READ, out_ro, MACH_PORT_NULL);
    if (kr == KERN_SUCCESS && MACH_PORT_VALID(*out_ro) && ro_sz >= size) {
        return true;
    }
    if (MACH_PORT_VALID(*out_ro)) {
        (void)mach_port_deallocate(mach_task_self(), *out_ro);
        *out_ro = MACH_PORT_NULL;
    }
    return false;
}

vphone_t8110_ram_t *vphone_t8110_ram_create(uint64_t dram_base, uint64_t dram_size, char *err_buf, size_t err_cap) {
    const uint64_t page = 0x4000ULL;
    if (dram_size == 0 || (dram_size & (page - 1ULL)) != 0) {
        set_err(err_buf, err_cap, "T8110 shared DRAM size must be a non-zero multiple of 16 KiB");
        return NULL;
    }
    memory_object_size_t sz = dram_size;
    mach_port_t rw_port = MACH_PORT_NULL;
    kern_return_t kr = mach_make_memory_entry_64(
        mach_task_self(), &sz, 0,
        MAP_MEM_NAMED_CREATE | MAP_MEM_LEDGER_TAGGED | VM_PROT_READ | VM_PROT_WRITE,
        &rw_port, MACH_PORT_NULL);
    if (kr != KERN_SUCCESS || !MACH_PORT_VALID(rw_port) || sz < dram_size) {
        if (MACH_PORT_VALID(rw_port)) (void)mach_port_deallocate(mach_task_self(), rw_port);
        set_err(err_buf, err_cap, "mach_make_memory_entry_64 (ledger-tagged) failed");
        return NULL;
    }
    mach_vm_address_t addr = 0;
    kr = mach_vm_map(
        mach_task_self(), &addr, dram_size, 0, VM_FLAGS_ANYWHERE,
        rw_port, 0, FALSE,
        VM_PROT_READ | VM_PROT_WRITE,
        VM_PROT_READ | VM_PROT_WRITE,
        VM_INHERIT_NONE);
    if (kr != KERN_SUCCESS || addr == 0) {
        (void)mach_port_deallocate(mach_task_self(), rw_port);
        set_err(err_buf, err_cap, "mach_vm_map of T8110 shared DRAM failed");
        return NULL;
    }
    mach_port_t ro_port = MACH_PORT_NULL;
    if (!derive_ro_subentry(rw_port, (void *)(uintptr_t)addr, dram_size, &ro_port)) {
        (void)mach_vm_deallocate(mach_task_self(), addr, dram_size);
        (void)mach_port_deallocate(mach_task_self(), rw_port);
        set_err(err_buf, err_cap, "derive read-only Mach memory sub-entry for --dcp-worker failed");
        return NULL;
    }
    vphone_t8110_ram_t *ram = calloc(1, sizeof(*ram));
    if (!ram) {
        (void)mach_port_deallocate(mach_task_self(), ro_port);
        (void)mach_vm_deallocate(mach_task_self(), addr, dram_size);
        (void)mach_port_deallocate(mach_task_self(), rw_port);
        set_err(err_buf, err_cap, "out of memory");
        return NULL;
    }
    ram->ptr = (uint8_t *)(uintptr_t)addr;
    ram->dram_base = dram_base;
    ram->dram_size = dram_size;
    ram->rw_port = rw_port;
    ram->ro_port = ro_port;
    ram->owns_mapping = true;
    ram->fallback_rw_fd = -1;
    ram->fallback_ro_fd = -1;
    return ram;
}

vphone_t8110_ram_t *vphone_t8110_ram_wrap(mach_port_t rw_entry, void *ptr, uint64_t dram_base, uint64_t dram_size, char *err_buf, size_t err_cap) {
    const uint64_t page = 0x4000ULL;
    if (!MACH_PORT_VALID(rw_entry) || !ptr || dram_size == 0 || (dram_size & (page - 1ULL)) != 0) {
        set_err(err_buf, err_cap, "invalid existing Mach memory entry or DRAM range");
        return NULL;
    }
    if (mach_port_mod_refs(mach_task_self(), rw_entry, MACH_PORT_RIGHT_SEND, 1) != KERN_SUCCESS) {
        set_err(err_buf, err_cap, "retain send right on existing Mach memory entry failed");
        return NULL;
    }
    mach_port_t ro_port = MACH_PORT_NULL;
    if (!derive_ro_subentry(rw_entry, ptr, dram_size, &ro_port)) {
        (void)mach_port_deallocate(mach_task_self(), rw_entry);
        set_err(err_buf, err_cap, "derive read-only Mach memory sub-entry failed");
        return NULL;
    }
    vphone_t8110_ram_t *ram = calloc(1, sizeof(*ram));
    if (!ram) {
        (void)mach_port_deallocate(mach_task_self(), ro_port);
        (void)mach_port_deallocate(mach_task_self(), rw_entry);
        set_err(err_buf, err_cap, "out of memory");
        return NULL;
    }
    ram->ptr = (uint8_t *)ptr;
    ram->dram_base = dram_base;
    ram->dram_size = dram_size;
    ram->rw_port = rw_entry;
    ram->ro_port = ro_port;
    ram->owns_mapping = false;
    ram->fallback_rw_fd = -1;
    ram->fallback_ro_fd = -1;
    return ram;
}

static bool ensure_sandbox_fallback_fds(vphone_t8110_ram_t *ram) {
    if (ram->fallback_rw_fd >= 0 && ram->fallback_ro_fd >= 0) return true;
    char tmpl[] = "/tmp/vphone-t8110-dram.XXXXXX";
    int rw_fd = mkstemp(tmpl);
    if (rw_fd < 0) return false;
    (void)fcntl(rw_fd, F_SETFD, FD_CLOEXEC);
    int ro_fd = open(tmpl, O_RDONLY | O_CLOEXEC);
    (void)unlink(tmpl);
    if (ro_fd < 0 || ftruncate(rw_fd, (off_t)ram->dram_size) != 0) {
        if (ro_fd >= 0) close(ro_fd);
        close(rw_fd);
        return false;
    }
    /* Snapshot any already-staged bytes before remapping parent VA over rw_fd. */
    uint8_t *saved = malloc((size_t)ram->dram_size);
    if (!saved) {
        close(ro_fd);
        close(rw_fd);
        return false;
    }
    memcpy(saved, ram->ptr, (size_t)ram->dram_size);
    void *mapped = mmap(ram->ptr, (size_t)ram->dram_size, PROT_READ | PROT_WRITE, MAP_FIXED | MAP_SHARED, rw_fd, 0);
    if (mapped != ram->ptr) {
        free(saved);
        close(ro_fd);
        close(rw_fd);
        return false;
    }
    memcpy(ram->ptr, saved, (size_t)ram->dram_size);
    free(saved);
    ram->fallback_rw_fd = rw_fd;
    ram->fallback_ro_fd = ro_fd;
    return true;
}

void vphone_t8110_ram_destroy(vphone_t8110_ram_t *ram) {
    if (!ram) return;
    if (ram->fallback_rw_fd >= 0) close(ram->fallback_rw_fd);
    if (ram->fallback_ro_fd >= 0) close(ram->fallback_ro_fd);
    if (ram->owns_mapping && ram->ptr) {
        (void)mach_vm_deallocate(mach_task_self(), (mach_vm_address_t)(uintptr_t)ram->ptr, ram->dram_size);
    }
    if (MACH_PORT_VALID(ram->ro_port)) {
        (void)mach_port_deallocate(mach_task_self(), ram->ro_port);
    }
    if (MACH_PORT_VALID(ram->rw_port)) {
        (void)mach_port_deallocate(mach_task_self(), ram->rw_port);
    }
    free(ram);
}

uint8_t    *vphone_t8110_ram_bytes(const vphone_t8110_ram_t *ram) { return ram ? ram->ptr : NULL; }
uint64_t    vphone_t8110_ram_base(const vphone_t8110_ram_t *ram)  { return ram ? ram->dram_base : 0ULL; }
uint64_t    vphone_t8110_ram_size(const vphone_t8110_ram_t *ram)  { return ram ? ram->dram_size : 0ULL; }
mach_port_t vphone_t8110_ram_rw_port(const vphone_t8110_ram_t *ram) { return ram ? ram->rw_port : MACH_PORT_NULL; }
mach_port_t vphone_t8110_ram_ro_port(const vphone_t8110_ram_t *ram) { return ram ? ram->ro_port : MACH_PORT_NULL; }

/* ==================== Framed Non-Blocking AF_UNIX Transport ==================== */

static uint64_t monotonic_ms(void) {
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000000ULL;
}

static int socket_transfer_all(int fd, void *buf, size_t len, bool is_write, uint32_t timeout_ms) {
    uint8_t *p = (uint8_t *)buf;
    size_t off = 0;
    const uint64_t deadline = monotonic_ms() + (uint64_t)timeout_ms;
    const short ev = is_write ? POLLOUT : POLLIN;

    while (off < len) {
        uint64_t now = monotonic_ms();
        if (now >= deadline) return -ETIMEDOUT;
        int wait_ms = (int)(deadline - now);
        if (wait_ms > 100) wait_ms = 100;
        struct pollfd pfd = { .fd = fd, .events = ev, .revents = 0 };
        int pr = poll(&pfd, 1, wait_ms);
        if (pr == 0 || (pr < 0 && errno == EINTR)) continue;
        if (pr < 0) return -errno;
        if ((pfd.revents & ev) == 0) {
            if (pfd.revents & (POLLHUP | POLLERR | POLLNVAL)) return -EPIPE;
            continue;
        }
        ssize_t n = is_write
            ? send(fd, p + off, len - off, MSG_DONTWAIT)
            : recv(fd, p + off, len - off, MSG_DONTWAIT);
        if (n < 0) {
            if (errno == EINTR || errno == EAGAIN) continue;
            return -errno;
        }
        if (n == 0) return -EPIPE;
        off += (size_t)n;
    }
    return 0;
}

int vphone_t8110_ipc_send(int fd, const vphone_t8110_ipc_hdr_t *hdr, const void *payload, uint32_t timeout_ms) {
    if (!hdr || hdr->magic != VPHONE_T8110_IPC_MAGIC || hdr->version != VPHONE_T8110_IPC_VERSION ||
        hdr->payload_len > VPHONE_T8110_IPC_MAX_PAYLOAD || (hdr->payload_len > 0 && !payload)) {
        return -EINVAL;
    }
    int rc = socket_transfer_all(fd, (void *)(uintptr_t)hdr, sizeof(*hdr), true, timeout_ms);
    if (rc != 0) return rc;
    if (hdr->payload_len > 0) {
        rc = socket_transfer_all(fd, (void *)(uintptr_t)payload, hdr->payload_len, true, timeout_ms);
    }
    return rc;
}

int vphone_t8110_ipc_recv(int fd, vphone_t8110_ipc_hdr_t *out_hdr, void *payload_buf, uint32_t payload_cap, uint32_t timeout_ms) {
    if (!out_hdr) return -EINVAL;
    int rc = socket_transfer_all(fd, out_hdr, sizeof(*out_hdr), false, timeout_ms);
    if (rc != 0) return rc;
    if (out_hdr->magic != VPHONE_T8110_IPC_MAGIC || out_hdr->version != VPHONE_T8110_IPC_VERSION ||
        out_hdr->payload_len > VPHONE_T8110_IPC_MAX_PAYLOAD) {
        return -EPROTO;
    }
    if (out_hdr->payload_len > payload_cap || (out_hdr->payload_len > 0 && !payload_buf)) {
        return -EMSGSIZE;
    }
    if (out_hdr->payload_len > 0) {
        rc = socket_transfer_all(fd, payload_buf, out_hdr->payload_len, false, timeout_ms);
    }
    return rc;
}

/* ==================== Mach Port Bootstrap Handoff & Spawn ==================== */

static int spawn_with_mach_port(
    pid_t *out_pid,
    const char *exe_path,
    const posix_spawn_file_actions_t *fa,
    posix_spawnattr_t *attr,
    char *const argv[],
    mach_port_t port,
    mach_port_t rx)
{
    int rc = posix_spawn(out_pid, exe_path, fa, attr, argv, environ);
    bool given = false;
    const uint64_t start_ms = monotonic_ms();
    while (rc == 0 && !given) {
        if (monotonic_ms() - start_ms >= T8110_ASK_LIMIT_MS) {
            kill(*out_pid, SIGKILL);
            (void)waitpid(*out_pid, NULL, 0);
            *out_pid = 0;
            rc = ETIMEDOUT;
            break;
        }
        struct {
            mach_msg_header_t h;
            mach_msg_audit_trailer_t t;
        } ask = {0};
        kern_return_t kr = mach_msg(
            &ask.h,
            MACH_RCV_MSG | MACH_RCV_TIMEOUT |
                MACH_RCV_TRAILER_TYPE(MACH_MSG_TRAILER_FORMAT_0) |
                MACH_RCV_TRAILER_ELEMENTS(MACH_RCV_TRAILER_AUDIT),
            0, sizeof(ask), rx, 100, MACH_PORT_NULL);
        if (kr == MACH_RCV_TIMED_OUT) {
            pid_t w = waitpid(*out_pid, NULL, WNOHANG);
            if (w == *out_pid || (w < 0 && errno == ECHILD)) {
                *out_pid = 0;
                rc = ECHILD;
            }
            continue;
        }
        if (kr == MACH_RCV_TOO_LARGE) continue;
        if (kr != KERN_SUCCESS) {
            kill(*out_pid, SIGKILL);
            (void)waitpid(*out_pid, NULL, 0);
            *out_pid = 0;
            rc = EIO;
            break;
        }
        if (ask.h.msgh_id != T8110_RAM_PORT_ASK ||
            audit_token_to_pid(ask.t.msgh_audit) != *out_pid ||
            MACH_MSGH_BITS_REMOTE(ask.h.msgh_bits) != MACH_MSG_TYPE_MOVE_SEND_ONCE) {
            mach_msg_destroy(&ask.h);
            continue;
        }
        t8110_ram_port_give_t give = {
            .h = {
                MACH_MSGH_BITS_COMPLEX | MACH_MSGH_BITS(MACH_MSG_TYPE_MOVE_SEND_ONCE, 0),
                sizeof(give),
                ask.h.msgh_remote_port,
                MACH_PORT_NULL,
                0,
                T8110_RAM_PORT_GIVE,
            },
            .body = {1},
            .port = {port, 0, 0, MACH_MSG_TYPE_COPY_SEND, MACH_MSG_PORT_DESCRIPTOR},
        };
        if (mach_msg(&give.h, MACH_SEND_MSG, sizeof(give), 0, MACH_PORT_NULL, MACH_MSG_TIMEOUT_NONE, MACH_PORT_NULL) != KERN_SUCCESS) {
            mach_msg_destroy(&give.h);
            kill(*out_pid, SIGKILL);
            (void)waitpid(*out_pid, NULL, 0);
            *out_pid = 0;
            rc = EIO;
        }
        given = true;
    }
    (void)mach_port_mod_refs(mach_task_self(), rx, MACH_PORT_RIGHT_RECEIVE, -1);
    return rc;
}

static void *worker_map_mach_port(const char *name, uint64_t size, bool writable, bool *out_ro_rejected) {
    if (out_ro_rejected) *out_ro_rejected = false;
    mach_port_t srv = MACH_PORT_NULL, reply = MACH_PORT_NULL;
    mach_vm_address_t addr = 0;
    bool ok = false;
    if (bootstrap_look_up(bootstrap_port, name, &srv) != KERN_SUCCESS || !MACH_PORT_VALID(srv)) {
        return NULL;
    }
    if (mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &reply) == KERN_SUCCESS) {
        mach_msg_header_t ask = {
            MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, MACH_MSG_TYPE_MAKE_SEND_ONCE),
            sizeof(ask), srv, reply, 0, T8110_RAM_PORT_ASK,
        };
        struct {
            t8110_ram_port_give_t g;
            mach_msg_trailer_t t;
        } in = {0};
        if (mach_msg(&ask, MACH_SEND_MSG, sizeof(ask), 0, MACH_PORT_NULL, MACH_MSG_TIMEOUT_NONE, MACH_PORT_NULL) == KERN_SUCCESS &&
            mach_msg(&in.g.h, MACH_RCV_MSG, 0, sizeof(in), reply, MACH_MSG_TIMEOUT_NONE, MACH_PORT_NULL) == KERN_SUCCESS) {
            if ((in.g.h.msgh_bits & MACH_MSGH_BITS_COMPLEX) &&
                in.g.h.msgh_id == T8110_RAM_PORT_GIVE &&
                in.g.body.msgh_descriptor_count == 1 &&
                in.g.port.type == MACH_MSG_PORT_DESCRIPTOR &&
                MACH_PORT_VALID(in.g.port.name)) {
                mach_port_t entry = in.g.port.name;
                if (!writable) {
                    /* Verify kernel rejects RW map and RW vm_protect on --dcp-worker's RO sub-entry. */
                    mach_vm_address_t bad_rw = 0;
                    kern_return_t rw_kr = mach_vm_map(
                        mach_task_self(), &bad_rw, size, 0, VM_FLAGS_ANYWHERE,
                        entry, 0, FALSE,
                        VM_PROT_READ | VM_PROT_WRITE,
                        VM_PROT_READ | VM_PROT_WRITE,
                        VM_INHERIT_NONE);
                    if (rw_kr == KERN_SUCCESS) {
                        (void)mach_vm_deallocate(mach_task_self(), bad_rw, size);
                    } else {
                        ok = mach_vm_map(
                            mach_task_self(), &addr, size, 0, VM_FLAGS_ANYWHERE,
                            entry, 0, FALSE,
                            VM_PROT_READ, VM_PROT_READ, VM_INHERIT_NONE) == KERN_SUCCESS;
                        if (ok) {
                            kern_return_t up_kr = mach_vm_protect(
                                mach_task_self(), addr, 0x4000ULL, FALSE,
                                VM_PROT_READ | VM_PROT_WRITE);
                            if (up_kr != KERN_SUCCESS) {
                                if (out_ro_rejected) *out_ro_rejected = true;
                            } else {
                                (void)mach_vm_deallocate(mach_task_self(), addr, size);
                                addr = 0;
                                ok = false;
                            }
                        }
                    }
                } else {
                    ok = mach_vm_map(
                        mach_task_self(), &addr, size, 0, VM_FLAGS_ANYWHERE,
                        entry, 0, FALSE,
                        VM_PROT_READ | VM_PROT_WRITE,
                        VM_PROT_READ | VM_PROT_WRITE,
                        VM_INHERIT_NONE) == KERN_SUCCESS;
                }
            }
            mach_msg_destroy(&in.g.h);
        }
        (void)mach_port_mod_refs(mach_task_self(), reply, MACH_PORT_RIGHT_RECEIVE, -1);
    }
    (void)mach_port_deallocate(mach_task_self(), srv);
    return ok ? (void *)(uintptr_t)addr : NULL;
}

static void *worker_map_fd_fallback(int fd, uint64_t size, bool writable, bool *out_ro_rejected) {
    if (out_ro_rejected) *out_ro_rejected = false;
    if (!writable) {
        void *bad = mmap(NULL, (size_t)size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
        if (bad != MAP_FAILED) {
            (void)munmap(bad, (size_t)size);
            return NULL;
        }
        void *ro = mmap(NULL, (size_t)size, PROT_READ, MAP_SHARED, fd, 0);
        if (ro == MAP_FAILED) return NULL;
        kern_return_t up_kr = mach_vm_protect(
            mach_task_self(), (mach_vm_address_t)(uintptr_t)ro, 0x4000ULL, FALSE,
            VM_PROT_READ | VM_PROT_WRITE);
        if (up_kr == KERN_SUCCESS) {
            (void)munmap(ro, (size_t)size);
            return NULL;
        }
        if (out_ro_rejected) *out_ro_rejected = true;
        return ro;
    }
    void *rw = mmap(NULL, (size_t)size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    return rw == MAP_FAILED ? NULL : rw;
}

vphone_t8110_coproc_t *vphone_t8110_coproc_spawn(
    const char *executable_path_or_null,
    vphone_t8110_worker_role_t role,
    vphone_t8110_ram_t *shared_ram,
    const char *fw_dir_or_null,
    const char *member_or_null,
    char *err_buf,
    size_t err_cap)
{
    if (!shared_ram || (role != VPHONE_T8110_WORKER_GFX && role != VPHONE_T8110_WORKER_DCP)) {
        set_err(err_buf, err_cap, "invalid T8110 worker role or shared DRAM");
        return NULL;
    }

    char raw_exe[PATH_MAX], real_exe[PATH_MAX];
    const char *exe_path = executable_path_or_null;
    if (!exe_path || !exe_path[0]) {
        uint32_t sz = (uint32_t)sizeof(raw_exe);
        if (_NSGetExecutablePath(raw_exe, &sz) != 0) {
            set_err(err_buf, err_cap, "cannot resolve current executable path");
            return NULL;
        }
        exe_path = realpath(raw_exe, real_exe) ? real_exe : raw_exe;
    }

    int sp[2] = {-1, -1};
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, sp) != 0) {
        set_err(err_buf, err_cap, "socketpair(AF_UNIX) failed");
        return NULL;
    }
    (void)fcntl(sp[0], F_SETFD, FD_CLOEXEC);
    (void)fcntl(sp[1], F_SETFD, FD_CLOEXEC);
    (void)fcntl(sp[0], F_SETNOSIGPIPE, 1);
    (void)fcntl(sp[1], F_SETNOSIGPIPE, 1);

    int dup_ipc = fcntl(sp[1], F_DUPFD_CLOEXEC, 24);
    if (dup_ipc < 0) {
        close(sp[0]);
        close(sp[1]);
        set_err(err_buf, err_cap, "dup AF_UNIX worker socket failed");
        return NULL;
    }

    name_t ram_name = "";
    mach_port_t rx = MACH_PORT_NULL;
    snprintf(ram_name, sizeof(name_t), "com.vphone.hv.t8110.%s.%d.%08x%08x",
             role == VPHONE_T8110_WORKER_GFX ? "gfx" : "dcp",
             getpid(), arc4random(), arc4random());
    bool use_mach_port = (bootstrap_check_in(bootstrap_port, ram_name, &rx) == KERN_SUCCESS && MACH_PORT_VALID(rx));
    int dup_ram_fd = -1;
    if (!use_mach_port) {
        if (!ensure_sandbox_fallback_fds(shared_ram)) {
            close(dup_ipc);
            close(sp[0]);
            close(sp[1]);
            set_err(err_buf, err_cap, "neither bootstrap_check_in nor shared-DRAM fd fallback succeeded");
            return NULL;
        }
        int src_fd = (role == VPHONE_T8110_WORKER_GFX) ? shared_ram->fallback_rw_fd : shared_ram->fallback_ro_fd;
        dup_ram_fd = fcntl(src_fd, F_DUPFD_CLOEXEC, 25);
        if (dup_ram_fd < 0) {
            close(dup_ipc);
            close(sp[0]);
            close(sp[1]);
            set_err(err_buf, err_cap, "dup fallback DRAM fd failed");
            return NULL;
        }
    }

    posix_spawn_file_actions_t fa;
    posix_spawnattr_t attr;
    posix_spawn_file_actions_init(&fa);
    posix_spawnattr_init(&attr);
    posix_spawnattr_setflags(&attr, POSIX_SPAWN_CLOEXEC_DEFAULT);
    posix_spawn_file_actions_addinherit_np(&fa, STDIN_FILENO);
    posix_spawn_file_actions_addinherit_np(&fa, STDOUT_FILENO);
    posix_spawn_file_actions_addinherit_np(&fa, STDERR_FILENO);
    posix_spawn_file_actions_adddup2(&fa, dup_ipc, 3);
    if (!use_mach_port) {
        posix_spawn_file_actions_adddup2(&fa, dup_ram_fd, 4);
    }

    char base_s[32], size_s[32];
    snprintf(base_s, sizeof(base_s), "0x%llx", (unsigned long long)shared_ram->dram_base);
    snprintf(size_s, sizeof(size_s), "0x%llx", (unsigned long long)shared_ram->dram_size);

    char *cargv[20];
    int narg = 0;
    cargv[narg++] = (char *)(uintptr_t)exe_path;
    cargv[narg++] = (role == VPHONE_T8110_WORKER_GFX) ? "--gfx-worker" : "--dcp-worker";
    cargv[narg++] = "--ipc-fd";    cargv[narg++] = "3";
    if (use_mach_port) {
        cargv[narg++] = "--ram-port"; cargv[narg++] = ram_name;
    } else {
        cargv[narg++] = "--ram-fd";   cargv[narg++] = "4";
    }
    cargv[narg++] = "--dram-base"; cargv[narg++] = base_s;
    cargv[narg++] = "--dram-size"; cargv[narg++] = size_s;
    if (fw_dir_or_null && fw_dir_or_null[0]) {
        cargv[narg++] = "--fw-dir"; cargv[narg++] = (char *)(uintptr_t)fw_dir_or_null;
    }
    if (member_or_null && member_or_null[0]) {
        cargv[narg++] = "--member"; cargv[narg++] = (char *)(uintptr_t)member_or_null;
    }
    cargv[narg] = NULL;

    pid_t pid = 0;
    mach_port_t target_port = (role == VPHONE_T8110_WORKER_GFX) ? shared_ram->rw_port : shared_ram->ro_port;
    int sprc = use_mach_port
        ? spawn_with_mach_port(&pid, exe_path, &fa, &attr, cargv, target_port, rx)
        : posix_spawn(&pid, exe_path, &fa, &attr, cargv, environ);

    posix_spawn_file_actions_destroy(&fa);
    posix_spawnattr_destroy(&attr);
    close(dup_ipc);
    if (dup_ram_fd >= 0) close(dup_ram_fd);
    close(sp[1]);

    if (sprc != 0 || pid <= 0) {
        close(sp[0]);
        set_err(err_buf, err_cap, "posix_spawn of T8110 worker failed");
        return NULL;
    }

    vphone_t8110_coproc_t *c = calloc(1, sizeof(*c));
    if (!c) {
        close(sp[0]);
        kill(pid, SIGKILL);
        (void)waitpid(pid, NULL, 0);
        set_err(err_buf, err_cap, "out of memory");
        return NULL;
    }
    c->role = role;
    c->pid = pid;
    c->sock_fd = sp[0];
    c->next_seq = 1U;
    c->epoch = 1ULL;

    /* Exchange initial HELLO / HELLO_ACK handshake. */
    vphone_t8110_hello_t req_hello = {
        .role = (uint32_t)role,
        .worker_pid = (int32_t)getpid(),
        .dram_base = shared_ram->dram_base,
        .dram_size = shared_ram->dram_size,
    };
    vphone_t8110_ipc_hdr_t hdr = {
        .magic = VPHONE_T8110_IPC_MAGIC,
        .version = VPHONE_T8110_IPC_VERSION,
        .type = VPHONE_T8110_MSG_HELLO,
        .seq = c->next_seq++,
        .payload_len = sizeof(req_hello),
        .epoch = c->epoch,
        .status = 0,
        .irq_levels = 0,
    };
    vphone_t8110_ipc_hdr_t ack_hdr = {0};
    vphone_t8110_hello_t ack_hello = {0};
    if (vphone_t8110_ipc_send(c->sock_fd, &hdr, &req_hello, VPHONE_T8110_IPC_TIMEOUT_MS) != 0 ||
        vphone_t8110_ipc_recv(c->sock_fd, &ack_hdr, &ack_hello, sizeof(ack_hello), VPHONE_T8110_IPC_TIMEOUT_MS) != 0 ||
        ack_hdr.type != VPHONE_T8110_MSG_HELLO_ACK || ack_hdr.status != 0 ||
        ack_hdr.payload_len != sizeof(ack_hello) ||
        ack_hello.role != (uint32_t)role || ack_hello.worker_pid != (int32_t)pid) {
        set_err(err_buf, err_cap, "T8110 worker HELLO_ACK handshake failed");
        vphone_t8110_coproc_destroy(c);
        return NULL;
    }
    c->wire_bytes += sizeof(hdr) + sizeof(req_hello) + sizeof(ack_hdr) + sizeof(ack_hello);
    c->messages += 2ULL;
    c->epoch = ack_hdr.epoch;
    c->irq_levels = ack_hdr.irq_levels;
    c->hello = ack_hello;
    return c;
}

/* ==================== Parent-Side Synchronous RPC Calls ==================== */

static int coproc_rpc(
    vphone_t8110_coproc_t *c,
    vphone_t8110_msg_type_t req_type,
    vphone_t8110_msg_type_t expect_reply_type,
    const void *req_payload,
    uint32_t req_len,
    void *reply_buf,
    uint32_t reply_cap,
    uint32_t *out_reply_len,
    uint64_t *out_reply_epoch)
{
    if (!c || c->closed || c->sock_fd < 0) return -EINVAL;
    const uint32_t seq = c->next_seq++;
    vphone_t8110_ipc_hdr_t hdr = {
        .magic = VPHONE_T8110_IPC_MAGIC,
        .version = VPHONE_T8110_IPC_VERSION,
        .type = (uint16_t)req_type,
        .seq = seq,
        .payload_len = req_len,
        .epoch = c->epoch,
        .status = 0,
        .irq_levels = 0,
    };
    int rc = vphone_t8110_ipc_send(c->sock_fd, &hdr, req_payload, VPHONE_T8110_IPC_TIMEOUT_MS);
    if (rc != 0) return rc;
    c->wire_bytes += sizeof(hdr) + req_len;
    c->messages += 1ULL;

    vphone_t8110_ipc_hdr_t rep = {0};
    rc = vphone_t8110_ipc_recv(c->sock_fd, &rep, reply_buf, reply_cap, VPHONE_T8110_IPC_TIMEOUT_MS);
    if (rc != 0) return rc;
    c->wire_bytes += sizeof(rep) + rep.payload_len;
    c->messages += 1ULL;

    if (rep.type != (uint16_t)expect_reply_type || rep.seq != seq) return -EPROTO;
    c->epoch = rep.epoch;
    c->irq_levels = rep.irq_levels & 0xfU;
    if (out_reply_len) *out_reply_len = rep.payload_len;
    if (out_reply_epoch) *out_reply_epoch = rep.epoch;
    return rep.status;
}

void vphone_t8110_coproc_get_hello(const vphone_t8110_coproc_t *c, vphone_t8110_hello_t *out_hello) {
    if (c && out_hello) *out_hello = c->hello;
}
pid_t    vphone_t8110_coproc_pid(const vphone_t8110_coproc_t *c)        { return c ? c->pid : 0; }
uint64_t vphone_t8110_coproc_epoch(const vphone_t8110_coproc_t *c)      { return c ? c->epoch : 0ULL; }
uint32_t vphone_t8110_coproc_irq_levels(const vphone_t8110_coproc_t *c) { return c ? c->irq_levels : 0U; }
uint64_t vphone_t8110_coproc_wire_bytes(const vphone_t8110_coproc_t *c) { return c ? c->wire_bytes : 0ULL; }
uint64_t vphone_t8110_coproc_messages(const vphone_t8110_coproc_t *c)   { return c ? c->messages : 0ULL; }

int vphone_t8110_coproc_set_pmgr(vphone_t8110_coproc_t *c, uint16_t gate_id, bool active, bool reset, uint64_t *out_epoch) {
    vphone_t8110_pmgr_t req = {
        .active = active ? 1U : 0U,
        .reset = reset ? 1U : 0U,
        .gate_id = gate_id,
    };
    vphone_t8110_pmgr_t rep = {0};
    uint32_t rlen = 0;
    int rc = coproc_rpc(c, VPHONE_T8110_MSG_PMGR_POWER, VPHONE_T8110_MSG_PMGR_POWER_ACK,
                        &req, sizeof(req), &rep, sizeof(rep), &rlen, out_epoch);
    if (rc == 0 && rlen != sizeof(rep)) return -EPROTO;
    return rc;
}

int vphone_t8110_coproc_asc_mmio_read(vphone_t8110_coproc_t *c, uint8_t window_index, uint64_t offset, uint32_t width, uint64_t *out_val, uint32_t *out_irqs) {
    vphone_t8110_mmio_t req = {
        .offset = offset,
        .value = 0ULL,
        .width = width,
        .write = 0U,
        .window_index = window_index,
    };
    vphone_t8110_mmio_t rep = {0};
    uint32_t rlen = 0;
    int rc = coproc_rpc(c, VPHONE_T8110_MSG_ASC_MMIO, VPHONE_T8110_MSG_ASC_MMIO_ACK,
                        &req, sizeof(req), &rep, sizeof(rep), &rlen, NULL);
    if (rc == 0 && rlen != sizeof(rep)) return -EPROTO;
    if (rc == 0 && out_val) *out_val = rep.value;
    if (out_irqs && c) *out_irqs = c->irq_levels;
    return rc;
}

int vphone_t8110_coproc_asc_mmio_write(vphone_t8110_coproc_t *c, uint8_t window_index, uint64_t offset, uint32_t width, uint64_t val, uint32_t *out_irqs) {
    vphone_t8110_mmio_t req = {
        .offset = offset,
        .value = val,
        .width = width,
        .write = 1U,
        .window_index = window_index,
    };
    vphone_t8110_mmio_t rep = {0};
    uint32_t rlen = 0;
    int rc = coproc_rpc(c, VPHONE_T8110_MSG_ASC_MMIO, VPHONE_T8110_MSG_ASC_MMIO_ACK,
                        &req, sizeof(req), &rep, sizeof(rep), &rlen, NULL);
    if (rc == 0 && rlen != sizeof(rep)) return -EPROTO;
    if (out_irqs && c) *out_irqs = c->irq_levels;
    return rc;
}

int vphone_t8110_coproc_sync_dart(vphone_t8110_coproc_t *c, const vphone_t8110_dart_sync_t *sync) {
    if (!c || !sync) return -EINVAL;
    uint32_t rlen = 0;
    return coproc_rpc(c, VPHONE_T8110_MSG_DART_SYNC, VPHONE_T8110_MSG_DART_SYNC_ACK,
                      sync, (uint32_t)sizeof(*sync), NULL, 0U, &rlen, NULL);
}

static int unpack_sideband(const uint8_t *buf, uint32_t len,
                           uint8_t *out_dma_buf, uint32_t out_dma_cap, uint32_t *out_dma_len,
                           vphone_t8110_scanout_t *out_scanout, bool *out_has_scanout) {
    if (out_dma_len) *out_dma_len = 0U;
    if (out_has_scanout) *out_has_scanout = false;
    if (len == 0U) return 0;
    if (len < sizeof(vphone_t8110_asc_sideband_t)) return -EPROTO;
    vphone_t8110_asc_sideband_t sb;
    memcpy(&sb, buf, sizeof(sb));
    uint32_t pos = (uint32_t)sizeof(sb);
    if (sb.has_scanout) {
        if (pos + sizeof(vphone_t8110_scanout_t) > len) return -EPROTO;
        if (out_scanout) memcpy(out_scanout, buf + pos, sizeof(*out_scanout));
        if (out_has_scanout) *out_has_scanout = true;
        pos += (uint32_t)sizeof(vphone_t8110_scanout_t);
    }
    if (sb.dma_bytes > len - pos) return -EPROTO;
    if (sb.dma_bytes > 0U && out_dma_buf && out_dma_cap > 0U) {
        uint32_t copy_n = sb.dma_bytes <= out_dma_cap ? sb.dma_bytes : out_dma_cap;
        memcpy(out_dma_buf, buf + pos, copy_n);
        if (out_dma_len) *out_dma_len = copy_n;
    }
    return 0;
}

int vphone_t8110_coproc_asc_mmio_ex(
    vphone_t8110_coproc_t *c,
    uint8_t window_index,
    uint64_t offset,
    uint32_t width,
    bool is_write,
    uint64_t *inout_val,
    uint32_t *out_irqs,
    uint8_t *out_dma_buf,
    uint32_t out_dma_cap,
    uint32_t *out_dma_len,
    vphone_t8110_scanout_t *out_scanout,
    bool *out_has_scanout)
{
    if (!c || !inout_val) return -EINVAL;
    if (out_dma_len) *out_dma_len = 0U;
    if (out_has_scanout) *out_has_scanout = false;
    vphone_t8110_mmio_t req = {
        .offset = offset,
        .value = is_write ? *inout_val : 0ULL,
        .width = width,
        .write = is_write ? 1U : 0U,
        .window_index = window_index,
    };
    uint8_t *rep_buf = malloc(VPHONE_T8110_IPC_MAX_PAYLOAD);
    if (!rep_buf) return -ENOMEM;
    uint32_t rlen = 0U;
    int rc = coproc_rpc(c, VPHONE_T8110_MSG_ASC_MMIO, VPHONE_T8110_MSG_ASC_MMIO_ACK,
                        &req, (uint32_t)sizeof(req), rep_buf, VPHONE_T8110_IPC_MAX_PAYLOAD, &rlen, NULL);
    if (rc == 0) {
        if (rlen < sizeof(vphone_t8110_mmio_t)) {
            rc = -EPROTO;
        } else {
            vphone_t8110_mmio_t rep;
            memcpy(&rep, rep_buf, sizeof(rep));
            if (!is_write) *inout_val = rep.value;
            if (rlen > sizeof(rep)) {
                rc = unpack_sideband(rep_buf + sizeof(rep), rlen - (uint32_t)sizeof(rep),
                                     out_dma_buf, out_dma_cap, out_dma_len, out_scanout, out_has_scanout);
            }
        }
    }
    free(rep_buf);
    if (out_irqs) *out_irqs = c->irq_levels;
    return rc;
}

int vphone_t8110_coproc_dcp_poll(
    vphone_t8110_coproc_t *c,
    uint32_t *out_irqs,
    uint8_t *out_dma_buf,
    uint32_t out_dma_cap,
    uint32_t *out_dma_len,
    vphone_t8110_scanout_t *out_scanout,
    bool *out_has_scanout)
{
    if (!c) return -EINVAL;
    if (out_dma_len) *out_dma_len = 0U;
    if (out_has_scanout) *out_has_scanout = false;
    uint8_t *rep_buf = malloc(VPHONE_T8110_IPC_MAX_PAYLOAD);
    if (!rep_buf) return -ENOMEM;
    uint32_t rlen = 0U;
    int rc = coproc_rpc(c, VPHONE_T8110_MSG_DCP_POLL, VPHONE_T8110_MSG_DCP_POLL_ACK,
                        NULL, 0U, rep_buf, VPHONE_T8110_IPC_MAX_PAYLOAD, &rlen, NULL);
    if (rc == 0 && rlen > 0U) {
        rc = unpack_sideband(rep_buf, rlen, out_dma_buf, out_dma_cap, out_dma_len, out_scanout, out_has_scanout);
    }
    free(rep_buf);
    if (out_irqs) *out_irqs = c->irq_levels;
    return rc;
}

int vphone_t8110_coproc_gfx_poll(vphone_t8110_coproc_t *c, uint32_t *out_irqs) {
    if (!c) return -EINVAL;
    uint32_t rlen = 0U;
    int rc = coproc_rpc(c, VPHONE_T8110_MSG_GFX_POLL, VPHONE_T8110_MSG_GFX_POLL_ACK,
                        NULL, 0U, NULL, 0U, &rlen, NULL);
    if (out_irqs) *out_irqs = c->irq_levels;
    return rc;
}

int vphone_t8110_coproc_gfx_stats(vphone_t8110_coproc_t *c, void *out_stats_buf, uint32_t stats_size) {
    if (!c || !out_stats_buf || stats_size == 0U) return -EINVAL;
    uint32_t rlen = 0U;
    int rc = coproc_rpc(c, VPHONE_T8110_MSG_GFX_STATS, VPHONE_T8110_MSG_GFX_STATS_ACK,
                        NULL, 0U, out_stats_buf, stats_size, &rlen, NULL);
    if (rc == 0 && rlen != stats_size) return -EPROTO;
    return rc;
}

int vphone_t8110_coproc_cold_reset(vphone_t8110_coproc_t *c, uint64_t *out_new_epoch) {
    uint32_t rlen = 0;
    return coproc_rpc(c, VPHONE_T8110_MSG_COLD_RESET, VPHONE_T8110_MSG_COLD_RESET_ACK,
                      NULL, 0U, NULL, 0U, &rlen, out_new_epoch);
}

int vphone_t8110_coproc_verify_scanout_at_epoch(
    vphone_t8110_coproc_t *c,
    uint64_t request_epoch,
    const vphone_t8110_scanout_t *req,
    vphone_t8110_scanout_t *out_ack,
    uint64_t *out_ack_epoch)
{
    if (!c || c->closed || c->sock_fd < 0 || !req) return -EINVAL;
    const uint32_t seq = c->next_seq++;
    vphone_t8110_ipc_hdr_t hdr = {
        .magic = VPHONE_T8110_IPC_MAGIC,
        .version = VPHONE_T8110_IPC_VERSION,
        .type = VPHONE_T8110_MSG_DCP_SCANOUT,
        .seq = seq,
        .payload_len = sizeof(*req),
        .epoch = request_epoch,
        .status = 0,
        .irq_levels = 0,
    };
    int rc = vphone_t8110_ipc_send(c->sock_fd, &hdr, req, VPHONE_T8110_IPC_TIMEOUT_MS);
    if (rc != 0) return rc;
    c->wire_bytes += sizeof(hdr) + sizeof(*req);
    c->messages += 1ULL;

    vphone_t8110_ipc_hdr_t rep_hdr = {0};
    vphone_t8110_scanout_t rep = {0};
    rc = vphone_t8110_ipc_recv(c->sock_fd, &rep_hdr, &rep, sizeof(rep), VPHONE_T8110_IPC_TIMEOUT_MS);
    if (rc != 0) return rc;
    c->wire_bytes += sizeof(rep_hdr) + rep_hdr.payload_len;
    c->messages += 1ULL;

    if (rep_hdr.type != VPHONE_T8110_MSG_DCP_SCANOUT_ACK || rep_hdr.seq != seq) return -EPROTO;
    c->epoch = rep_hdr.epoch;
    c->irq_levels = rep_hdr.irq_levels & 0xfU;
    if (out_ack_epoch) *out_ack_epoch = rep_hdr.epoch;
    if (rep_hdr.status == 0) {
        if (rep_hdr.payload_len != sizeof(rep)) return -EPROTO;
        if (out_ack) *out_ack = rep;
    }
    return rep_hdr.status;
}

int vphone_t8110_coproc_verify_scanout(vphone_t8110_coproc_t *c, const vphone_t8110_scanout_t *req, vphone_t8110_scanout_t *out_ack, uint64_t *out_ack_epoch) {
    if (!c) return -EINVAL;
    return vphone_t8110_coproc_verify_scanout_at_epoch(c, c->epoch, req, out_ack, out_ack_epoch);
}

int vphone_t8110_coproc_custom_rpc(
    vphone_t8110_coproc_t *c,
    const void *cmd_bytes,
    uint32_t cmd_len,
    void *reply_buf,
    uint32_t reply_cap,
    uint32_t *out_reply_len,
    uint64_t *out_reply_epoch)
{
    return coproc_rpc(c, VPHONE_T8110_MSG_CUSTOM_CMD, VPHONE_T8110_MSG_CUSTOM_REPLY,
                      cmd_bytes, cmd_len, reply_buf, reply_cap, out_reply_len, out_reply_epoch);
}

int vphone_t8110_coproc_shutdown(vphone_t8110_coproc_t *c) {
    if (!c) return -EINVAL;
    if (c->closed) return 0;
    uint32_t rlen = 0;
    int rc = coproc_rpc(c, VPHONE_T8110_MSG_SHUTDOWN, VPHONE_T8110_MSG_SHUTDOWN_ACK,
                        NULL, 0U, NULL, 0U, &rlen, NULL);
    close(c->sock_fd);
    c->sock_fd = -1;
    c->closed = true;
    if (c->pid > 0) {
        int st = 0;
        for (int i = 0; i < 50; i++) {
            pid_t w = waitpid(c->pid, &st, WNOHANG);
            if (w == c->pid) {
                c->pid = 0;
                if (!WIFEXITED(st) || WEXITSTATUS(st) != 0) {
                    if (rc == 0) rc = -ECHILD;
                }
                break;
            }
            usleep(10000);
        }
        if (c->pid > 0) {
            kill(c->pid, SIGKILL);
            (void)waitpid(c->pid, NULL, 0);
            c->pid = 0;
            if (rc == 0) rc = -ETIMEDOUT;
        }
    }
    return rc;
}

void vphone_t8110_coproc_destroy(vphone_t8110_coproc_t *c) {
    if (!c) return;
    if (!c->closed) {
        (void)vphone_t8110_coproc_shutdown(c);
    }
    if (c->sock_fd >= 0) close(c->sock_fd);
    if (c->pid > 0) {
        kill(c->pid, SIGKILL);
        (void)waitpid(c->pid, NULL, 0);
    }
    free(c);
}

/* ==================== Child Worker Event Loop (--gfx-worker / --dcp-worker) ==================== */

typedef struct {
    uint64_t endpoint;
    uint64_t payload;
} asc_msg_t;

typedef struct {
    bool      pmgr_active;
    uint32_t  cpu_control;     /* +0x44, bit 4 (0x10) = RUN */
    uint32_t  irq_mask[6];     /* +0xa00/+0xa80 mask banks (1 = masked, 0 = unmasked) */
    uint32_t  a2i_ctrl;        /* +0x8000 / +0x810 */
    uint32_t  i2a_ctrl;
    uint64_t  staged_a2i_lo;
    bool      has_staged_a2i;
    bool      reading_i2a;
    asc_msg_t a2i[16];
    uint32_t  a2i_head, a2i_tail, a2i_count;
    asc_msg_t i2a[16];
    uint32_t  i2a_head, i2a_tail, i2a_count;
} worker_asc_state_t;

static void worker_asc_reset(worker_asc_state_t *s, bool keep_pmgr) {
    bool pmgr = keep_pmgr ? s->pmgr_active : false;
    memset(s, 0, sizeof(*s));
    s->pmgr_active = pmgr;
    for (int i = 0; i < 6; i++) s->irq_mask[i] = 0xffffffffU;
    /* Match D16AP VPhoneASCMailbox: IOP->AP non-empty bit 17 of bank 0 unmasked by default once AP clears mask. */
    s->a2i_ctrl = 1U;
    s->i2a_ctrl = 1U;
}

static void worker_asc_push_i2a(worker_asc_state_t *s, uint8_t ep, uint64_t data) {
    if (s->i2a_count >= 16U) return;
    s->i2a[s->i2a_tail] = (asc_msg_t){ .endpoint = ep, .payload = data };
    s->i2a_tail = (s->i2a_tail + 1U) % 16U;
    s->i2a_count++;
}

static uint32_t worker_asc_irq_levels(const worker_asc_state_t *s) {
    if (!s->pmgr_active) return 0U;
    /* Line 0 (non-empty IOP->AP inbox for AP): bank 0 bit 17 (0x20000). */
    bool i2a_nonempty = (s->i2a_count > 0U);
    bool unmasked0 = ((s->irq_mask[0] & (1U << 17)) == 0U);
    uint32_t levels = 0U;
    if (i2a_nonempty && unmasked0) levels |= 1U;
    return levels;
}

static uint32_t worker_asc_fifo_status(uint32_t ctrl, uint32_t head, uint32_t tail, uint32_t count) {
    uint32_t v = (ctrl & 1U);
    v |= ((tail & 0xfU) << 8) | ((head & 0xfU) << 12);
    if (count >= 16U) v |= (1U << 16);
    if (count == 0U)  v |= (1U << 17);
    uint32_t c = count < 15U ? count : 15U;
    v |= (c << 20);
    return v;
}

static int worker_asc_mmio(worker_asc_state_t *s, vphone_t8110_worker_role_t role, vphone_t8110_mmio_t *m, uint64_t *inout_epoch) {
    if (!s->pmgr_active) return -EIO;
    if (m->window_index == 1U) {
        if (!m->write) m->value = 0ULL;
        return 0;
    }
    const uint64_t off = m->offset;
    if (!m->write) {
        if (off == 0x44ULL && m->width == 4U) {
            m->value = s->cpu_control;
            return 0;
        }
        if (off >= 0xa00ULL && off < 0xa18ULL && m->width == 4U && ((off & 3ULL) == 0ULL)) {
            m->value = s->irq_mask[(off - 0xa00ULL) / 4ULL];
            return 0;
        }
        if ((off == 0x8008ULL || off == 0x8110ULL) && (m->width == 4U || m->width == 8U)) {
            m->value = worker_asc_fifo_status(s->a2i_ctrl, s->a2i_head, s->a2i_tail, s->a2i_count);
            return 0;
        }
        if ((off == 0x8808ULL || off == 0x8108ULL) && (m->width == 4U || m->width == 8U)) {
            m->value = worker_asc_fifo_status(s->i2a_ctrl, s->i2a_head, s->i2a_tail, s->i2a_count);
            return 0;
        }
        if (off == 0x8800ULL && m->width == 8U) {
            if (s->i2a_count == 0U) return -EAGAIN;
            m->value = s->i2a[s->i2a_head].payload;
            s->reading_i2a = true;
            return 0;
        }
        if (off == 0x8810ULL && (m->width == 4U || m->width == 8U)) {
            if (!s->reading_i2a || s->i2a_count == 0U) return -EPROTO;
            m->value = s->i2a[s->i2a_head].endpoint;
            s->i2a_head = (s->i2a_head + 1U) % 16U;
            s->i2a_count--;
            s->reading_i2a = false;
            return 0;
        }
        m->value = 0ULL;
        return 0;
    }

    /* Write */
    if (off == 0x44ULL && m->width == 4U) {
        bool was_running = (s->cpu_control & 0x10U) != 0U;
        s->cpu_control = (uint32_t)m->value;
        bool now_running = (s->cpu_control & 0x10U) != 0U;
        if (was_running && !now_running) {
            uint32_t saved_masks[6];
            memcpy(saved_masks, s->irq_mask, sizeof(saved_masks));
            worker_asc_reset(s, true);
            memcpy(s->irq_mask, saved_masks, sizeof(saved_masks));
            *inout_epoch += 1ULL;
        } else if (!was_running && now_running) {
            /* Match VPhoneRTKit HELLO upon ASC CPU_CONTROL RUN (gfx=v12, dcp=v12). */
            (void)role;
            worker_asc_push_i2a(s, 0U, (1ULL << 52) | 0x000c000cULL);
        }
        return 0;
    }
    if (off >= 0xa00ULL && off < 0xa18ULL && m->width == 4U && ((off & 3ULL) == 0ULL)) {
        s->irq_mask[(off - 0xa00ULL) / 4ULL] |= (uint32_t)m->value;
        return 0;
    }
    if (off >= 0xa80ULL && off < 0xa98ULL && m->width == 4U && ((off & 3ULL) == 0ULL)) {
        s->irq_mask[(off - 0xa80ULL) / 4ULL] &= ~(uint32_t)m->value;
        return 0;
    }
    if (off == 0x8000ULL && m->width == 8U) {
        s->staged_a2i_lo = m->value;
        s->has_staged_a2i = true;
        return 0;
    }
    if (off == 0x8010ULL && (m->width == 4U || m->width == 8U)) {
        if (!s->has_staged_a2i || s->a2i_count >= 16U) return -EPROTO;
        uint8_t ep = (uint8_t)(m->value & 0xffU);
        uint64_t data = s->staged_a2i_lo;
        s->has_staged_a2i = false;
        s->a2i[s->a2i_tail] = (asc_msg_t){ .endpoint = ep, .payload = data };
        s->a2i_tail = (s->a2i_tail + 1U) % 16U;
        s->a2i_count++;
        /* Built-in RTKit ep 0 HELLO_ACK (type 2) -> EPMAP request (type 8) response for C standalone tests. */
        if (ep == 0U && ((data >> 52) & 0xffULL) == 2ULL) {
            uint64_t ep_bitmap = (role == VPHONE_T8110_WORKER_GFX) ? 3ULL : 0x27ULL;
            worker_asc_push_i2a(s, 0U, (8ULL << 52) | (1ULL << 51) | ep_bitmap);
        } else if (ep == 0U && ((data >> 52) & 0xffULL) == 6ULL && (data & 0xffffULL) == 0x201ULL) {
            /* RTKit IOP_PWR_STATE(0x201) quiesce -> IOP_PWR_ACK(0x201). */
            worker_asc_push_i2a(s, 0U, (7ULL << 52) | 0x201ULL);
        }
        return 0;
    }
    return 0;
}

static bool probe_isolated_hv_vm(void) {
    /* Verify this worker process can create its own Stage-2 IPA 0x8_0000_0000 VM,
     * then destroy it if a custom Swift firmware runner will create its own VM per run. */
    if (hv_vm_create(NULL) != HV_SUCCESS) return false;
    void *page = NULL;
    bool ok = (posix_memalign(&page, 0x4000U, 0x4000U) == 0 && page != NULL);
    if (ok) {
        memset(page, 0, 0x4000U);
        ok = (hv_vm_map(page, 0x800000000ULL, 0x4000U, HV_MEMORY_READ | HV_MEMORY_WRITE) == HV_SUCCESS);
        if (ok) (void)hv_vm_unmap(0x800000000ULL, 0x4000U);
        free(page);
    }
    (void)hv_vm_destroy();
    return ok;
}

static int run_worker_main(vphone_t8110_worker_role_t role, int argc, char **argv) {
    signal(SIGPIPE, SIG_IGN);
    vphone_hv_qos_init_process();
    vphone_hv_qos_apply_role(VPHONE_HV_QOS_ROLE_IO_FAST);

    int ipc_fd = -1, ram_fd = -1;
    const char *ram_port = NULL;
    const char *fw_dir = NULL;
    const char *member = NULL;
    uint64_t dram_base = 0x800000000ULL, dram_size = 0ULL;

    for (int i = 1; i < argc; i++) {
        const char *a = argv[i];
        const char *v = (i + 1 < argc) ? argv[i + 1] : NULL;
        if (!strcmp(a, "--gfx-worker") || !strcmp(a, "--dcp-worker")) continue;
        if (!v) continue;
        if (!strcmp(a, "--ipc-fd")) ipc_fd = atoi(argv[++i]);
        else if (!strcmp(a, "--ram-port")) ram_port = argv[++i];
        else if (!strcmp(a, "--ram-fd")) ram_fd = atoi(argv[++i]);
        else if (!strcmp(a, "--dram-base")) dram_base = strtoull(argv[++i], NULL, 0);
        else if (!strcmp(a, "--dram-size")) dram_size = strtoull(argv[++i], NULL, 0);
        else if (!strcmp(a, "--fw-dir")) fw_dir = argv[++i];
        else if (!strcmp(a, "--member")) member = argv[++i];
    }

    if (ipc_fd < 0 || dram_size == 0ULL || (!ram_port && ram_fd < 0)) {
        return 1;
    }

    const bool writable = (role == VPHONE_T8110_WORKER_GFX);
    bool ro_rejected = false;
    bool used_mach = false;
    void *mapped = NULL;
    if (ram_port) {
        mapped = worker_map_mach_port(ram_port, dram_size, writable, &ro_rejected);
        used_mach = (mapped != NULL);
    } else if (ram_fd >= 0) {
        mapped = worker_map_fd_fallback(ram_fd, dram_size, writable, &ro_rejected);
        close(ram_fd);
        ram_fd = -1;
    }
    if (!mapped || (!writable && !ro_rejected)) {
        close(ipc_fd);
        return 2;
    }

    const bool dcp_live_mode = (role == VPHONE_T8110_WORKER_DCP && !g_custom_fn &&
                                fw_dir && fw_dir[0] && member && strcmp(member, "dcp-live") == 0);
    const bool gfx_live_mode = (role == VPHONE_T8110_WORKER_GFX && !g_custom_fn &&
                                fw_dir && fw_dir[0] && member && strcmp(member, "gfx-live") == 0);
    vphone_t8110_dcp_vm_t *dcp_vm = NULL;
    vphone_t8110_gfx_vm_t *gfx_vm = NULL;
    bool hv_ok = false;
    if (dcp_live_mode) {
        char dcp_err[256] = {0};
        dcp_vm = vphone_t8110_dcp_vm_create(
            fw_dir, (const uint8_t *)mapped, dram_base, dram_size,
            getenv("VPHONE_T8110_TRACE_DCP") != NULL, dcp_err, sizeof(dcp_err));
        if (!dcp_vm) {
            fprintf(stderr, "[DCP-WORKER] live iphone14d1ydcp.im4p init failed: %s\n", dcp_err);
            if (used_mach) {
                (void)mach_vm_deallocate(mach_task_self(), (mach_vm_address_t)(uintptr_t)mapped, dram_size);
            } else {
                (void)munmap(mapped, (size_t)dram_size);
            }
            close(ipc_fd);
            return 6;
        }
        hv_ok = true;
    } else if (gfx_live_mode) {
        char gfx_err[256] = {0};
        gfx_vm = vphone_t8110_gfx_vm_create(
            fw_dir, "b000", (uint8_t *)mapped, dram_base, dram_size,
            getenv("VPHONE_T8110_TRACE_GFX") != NULL, gfx_err, sizeof(gfx_err));
        if (!gfx_vm) {
            fprintf(stderr, "[GFX-WORKER] live armfw_g14p.im4p init failed: %s\n", gfx_err);
            if (used_mach) {
                (void)mach_vm_deallocate(mach_task_self(), (mach_vm_address_t)(uintptr_t)mapped, dram_size);
            } else {
                (void)munmap(mapped, (size_t)dram_size);
            }
            close(ipc_fd);
            return 6;
        }
        hv_ok = true;
    } else {
        hv_ok = probe_isolated_hv_vm();
    }

    uint64_t epoch = 1ULL;
    worker_asc_state_t asc;
    worker_asc_reset(&asc, false);
    if (dcp_vm || gfx_vm) asc.pmgr_active = true;

    vphone_t8110_worker_env_t env = {
        .role = role,
        .ipc_fd = ipc_fd,
        .shared_ram = writable ? (uint8_t *)mapped : NULL,
        .shared_ram_ro = (const uint8_t *)mapped,
        .dram_base = dram_base,
        .dram_size = dram_size,
        .fw_dir = fw_dir,
        .member = member,
        .hello = {
            .role = (uint32_t)role,
            .worker_pid = (int32_t)getpid(),
            .dram_base = dram_base,
            .dram_size = dram_size,
            .used_mach_entry = used_mach ? 1U : 0U,
            .writable_mapped = writable ? 1U : 0U,
            .ro_upgrade_rejected = ro_rejected ? 1U : 0U,
            .hv_vm_isolated = hv_ok ? 1U : 0U,
        },
    };

    uint8_t *req_buf = malloc(VPHONE_T8110_IPC_MAX_PAYLOAD);
    uint8_t *rep_buf = malloc(VPHONE_T8110_IPC_MAX_PAYLOAD);
    if (!req_buf || !rep_buf) {
        free(req_buf);
        free(rep_buf);
        close(ipc_fd);
        return 3;
    }

    int exit_rc = 0;
    bool running = true;
    while (running) {
        vphone_t8110_ipc_hdr_t hdr = {0};
        int rc = vphone_t8110_ipc_recv(ipc_fd, &hdr, req_buf, VPHONE_T8110_IPC_MAX_PAYLOAD, 600000U);
        if (rc != 0) {
            exit_rc = 4;
            break;
        }

        vphone_t8110_ipc_hdr_t out = {
            .magic = VPHONE_T8110_IPC_MAGIC,
            .version = VPHONE_T8110_IPC_VERSION,
            .type = 0,
            .seq = hdr.seq,
            .payload_len = 0,
            .epoch = epoch,
            .status = 0,
            .irq_levels = dcp_vm ? vphone_t8110_dcp_vm_irq_levels(dcp_vm)
                        : (gfx_vm ? vphone_t8110_gfx_vm_irq_levels(gfx_vm) : worker_asc_irq_levels(&asc)),
        };
        const void *out_payload = NULL;

        switch ((vphone_t8110_msg_type_t)hdr.type) {
        case VPHONE_T8110_MSG_HELLO: {
            out.type = VPHONE_T8110_MSG_HELLO_ACK;
            out.payload_len = sizeof(env.hello);
            out_payload = &env.hello;
            break;
        }
        case VPHONE_T8110_MSG_PMGR_POWER: {
            if (hdr.payload_len != sizeof(vphone_t8110_pmgr_t)) {
                out.status = -EINVAL;
            } else {
                vphone_t8110_pmgr_t p;
                memcpy(&p, req_buf, sizeof(p));
                if (!dcp_vm && !gfx_vm && (p.reset || (asc.pmgr_active && !p.active))) {
                    worker_asc_reset(&asc, false);
                    epoch += 1ULL;
                }
                asc.pmgr_active = (p.active != 0U);
                p.new_epoch = epoch;
                memcpy(rep_buf, &p, sizeof(p));
                out.epoch = epoch;
                out.irq_levels = dcp_vm ? vphone_t8110_dcp_vm_irq_levels(dcp_vm)
                               : (gfx_vm ? vphone_t8110_gfx_vm_irq_levels(gfx_vm) : worker_asc_irq_levels(&asc));
                out.payload_len = sizeof(p);
                out_payload = rep_buf;
            }
            out.type = VPHONE_T8110_MSG_PMGR_POWER_ACK;
            break;
        }
        case VPHONE_T8110_MSG_DART_SYNC: {
            out.type = VPHONE_T8110_MSG_DART_SYNC_ACK;
            if (hdr.payload_len != sizeof(vphone_t8110_dart_sync_t)) {
                out.status = -EINVAL;
            } else if (dcp_vm) {
                vphone_t8110_dart_sync_t ds;
                memcpy(&ds, req_buf, sizeof(ds));
                vphone_t8110_dcp_vm_sync_dart(dcp_vm, &ds);
            }
            break;
        }
        case VPHONE_T8110_MSG_ASC_MMIO: {
            if (hdr.payload_len != sizeof(vphone_t8110_mmio_t)) {
                out.status = -EINVAL;
            } else if (dcp_vm) {
                vphone_t8110_mmio_t m;
                memcpy(&m, req_buf, sizeof(m));
                uint32_t irqs = 0U;
                uint32_t dma_len = 0U;
                bool has_sc = false;
                vphone_t8110_scanout_t sc;
                memset(&sc, 0, sizeof(sc));
                const uint32_t hdr_space = (uint32_t)(sizeof(m) + sizeof(vphone_t8110_asc_sideband_t) + sizeof(sc));
                uint32_t dma_cap = (VPHONE_T8110_IPC_MAX_PAYLOAD > hdr_space)
                    ? (VPHONE_T8110_IPC_MAX_PAYLOAD - hdr_space) : 0U;
                uint8_t *dma_dst = rep_buf + hdr_space;
                out.status = vphone_t8110_dcp_vm_ap_mmio(dcp_vm, &m, &irqs, dma_dst, dma_cap, &dma_len, &sc, &has_sc);
                memcpy(rep_buf, &m, sizeof(m));
                out.epoch = epoch;
                out.irq_levels = irqs & 0xfU;
                if (out.status == 0 && (has_sc || dma_len > 0U)) {
                    vphone_t8110_asc_sideband_t sb = {
                        .has_scanout = has_sc ? 1U : 0U,
                        .dma_bytes = dma_len,
                    };
                    uint32_t pos = (uint32_t)sizeof(m);
                    memcpy(rep_buf + pos, &sb, sizeof(sb));
                    pos += (uint32_t)sizeof(sb);
                    if (has_sc) {
                        memcpy(rep_buf + pos, &sc, sizeof(sc));
                        pos += (uint32_t)sizeof(sc);
                    }
                    if (dma_len > 0U) {
                        memmove(rep_buf + pos, dma_dst, dma_len);
                        pos += dma_len;
                    }
                    out.payload_len = pos;
                } else {
                    out.payload_len = (uint32_t)sizeof(m);
                }
                out_payload = rep_buf;
            } else if (gfx_vm) {
                vphone_t8110_mmio_t m;
                memcpy(&m, req_buf, sizeof(m));
                uint32_t irqs = 0U;
                out.status = vphone_t8110_gfx_vm_ap_mmio(gfx_vm, &m, &irqs);
                memcpy(rep_buf, &m, sizeof(m));
                out.epoch = epoch;
                out.irq_levels = irqs & 0xfU;
                out.payload_len = (uint32_t)sizeof(m);
                out_payload = rep_buf;
            } else {
                vphone_t8110_mmio_t m;
                memcpy(&m, req_buf, sizeof(m));
                out.status = worker_asc_mmio(&asc, role, &m, &epoch);
                memcpy(rep_buf, &m, sizeof(m));
                out.epoch = epoch;
                out.irq_levels = worker_asc_irq_levels(&asc);
                out.payload_len = sizeof(m);
                out_payload = rep_buf;
            }
            out.type = VPHONE_T8110_MSG_ASC_MMIO_ACK;
            break;
        }
        case VPHONE_T8110_MSG_DCP_POLL: {
            out.type = VPHONE_T8110_MSG_DCP_POLL_ACK;
            if (dcp_vm) {
                uint32_t irqs = 0U;
                uint32_t dma_len = 0U;
                bool has_sc = false;
                vphone_t8110_scanout_t sc;
                memset(&sc, 0, sizeof(sc));
                const uint32_t hdr_space = (uint32_t)(sizeof(vphone_t8110_asc_sideband_t) + sizeof(sc));
                uint32_t dma_cap = (VPHONE_T8110_IPC_MAX_PAYLOAD > hdr_space)
                    ? (VPHONE_T8110_IPC_MAX_PAYLOAD - hdr_space) : 0U;
                uint8_t *dma_dst = rep_buf + hdr_space;
                out.status = vphone_t8110_dcp_vm_poll(dcp_vm, &irqs, dma_dst, dma_cap, &dma_len, &sc, &has_sc);
                out.epoch = epoch;
                out.irq_levels = irqs & 0xfU;
                if (out.status == 0 && (has_sc || dma_len > 0U)) {
                    vphone_t8110_asc_sideband_t sb = {
                        .has_scanout = has_sc ? 1U : 0U,
                        .dma_bytes = dma_len,
                    };
                    uint32_t pos = 0U;
                    memcpy(rep_buf + pos, &sb, sizeof(sb));
                    pos += (uint32_t)sizeof(sb);
                    if (has_sc) {
                        memcpy(rep_buf + pos, &sc, sizeof(sc));
                        pos += (uint32_t)sizeof(sc);
                    }
                    if (dma_len > 0U) {
                        memmove(rep_buf + pos, dma_dst, dma_len);
                        pos += dma_len;
                    }
                    out.payload_len = pos;
                    out_payload = rep_buf;
                }
            }
            break;
        }
        case VPHONE_T8110_MSG_GFX_POLL: {
            out.type = VPHONE_T8110_MSG_GFX_POLL_ACK;
            if (gfx_vm) {
                uint32_t irqs = 0U;
                out.status = vphone_t8110_gfx_vm_poll(gfx_vm, &irqs);
                out.epoch = epoch;
                out.irq_levels = irqs & 0xfU;
            }
            break;
        }
        case VPHONE_T8110_MSG_GFX_STATS: {
            out.type = VPHONE_T8110_MSG_GFX_STATS_ACK;
            vphone_t8110_gfx_stats_t gs;
            memset(&gs, 0, sizeof(gs));
            if (gfx_vm) vphone_t8110_gfx_vm_get_stats(gfx_vm, &gs);
            memcpy(rep_buf, &gs, sizeof(gs));
            out.payload_len = (uint32_t)sizeof(gs);
            out_payload = rep_buf;
            break;
        }
        case VPHONE_T8110_MSG_COLD_RESET: {
            if (dcp_vm) {
                char dcp_err[256] = {0};
                vphone_t8110_dcp_vm_destroy(dcp_vm);
                dcp_vm = vphone_t8110_dcp_vm_create(
                    fw_dir, (const uint8_t *)mapped, dram_base, dram_size,
                    getenv("VPHONE_T8110_TRACE_DCP") != NULL, dcp_err, sizeof(dcp_err));
                if (!dcp_vm) out.status = -EIO;
            } else if (gfx_vm) {
                char gfx_err[256] = {0};
                vphone_t8110_gfx_vm_destroy(gfx_vm);
                gfx_vm = vphone_t8110_gfx_vm_create(
                    fw_dir, "b000", (uint8_t *)mapped, dram_base, dram_size,
                    getenv("VPHONE_T8110_TRACE_GFX") != NULL, gfx_err, sizeof(gfx_err));
                if (!gfx_vm) out.status = -EIO;
            } else {
                uint32_t saved_masks[6];
                memcpy(saved_masks, asc.irq_mask, sizeof(saved_masks));
                worker_asc_reset(&asc, true);
                memcpy(asc.irq_mask, saved_masks, sizeof(saved_masks));
            }
            epoch += 1ULL;
            out.type = VPHONE_T8110_MSG_COLD_RESET_ACK;
            out.epoch = epoch;
            out.irq_levels = dcp_vm ? vphone_t8110_dcp_vm_irq_levels(dcp_vm)
                           : (gfx_vm ? vphone_t8110_gfx_vm_irq_levels(gfx_vm) : worker_asc_irq_levels(&asc));
            break;
        }
        case VPHONE_T8110_MSG_DCP_SCANOUT: {
            out.type = VPHONE_T8110_MSG_DCP_SCANOUT_ACK;
            if (role != VPHONE_T8110_WORKER_DCP || hdr.payload_len != sizeof(vphone_t8110_scanout_t)) {
                out.status = -EINVAL;
            } else if (hdr.epoch != epoch) {
                out.status = -ESTALE;
            } else {
                vphone_t8110_scanout_t sc;
                memcpy(&sc, req_buf, sizeof(sc));
                uint64_t bytes = (uint64_t)sc.stride * (uint64_t)sc.height;
                if (sc.width == 0U || sc.height == 0U || sc.stride < sc.width * 4U ||
                    sc.shared_ram_offset > dram_size || bytes > dram_size - sc.shared_ram_offset ||
                    sc.plane_first_iova != sc.dcp_layer_iova || sc.plane_second_iova != sc.dcp_layer_iova) {
                    out.status = -ERANGE;
                } else {
                    /* Touch-read first and last word from RO shared DRAM to verify live DART scanout accessibility. */
                    volatile uint32_t first_px = 0U, last_px = 0U;
                    memcpy((void *)&first_px, env.shared_ram_ro + sc.shared_ram_offset, sizeof(uint32_t));
                    memcpy((void *)&last_px, env.shared_ram_ro + sc.shared_ram_offset + bytes - sizeof(uint32_t), sizeof(uint32_t));
                    (void)first_px;
                    (void)last_px;
                    memcpy(rep_buf, &sc, sizeof(sc));
                    out.payload_len = sizeof(sc);
                    out_payload = rep_buf;
                }
            }
            break;
        }
        case VPHONE_T8110_MSG_CUSTOM_CMD: {
            out.type = VPHONE_T8110_MSG_CUSTOM_REPLY;
            if (!g_custom_fn) {
                /* Built-in zero-copy shared-DRAM write primitive for standalone vphone-hv C tests:
                 * 16-byte command { uint64_t offset; uint64_t pattern64; } writes pattern64 on --gfx-worker. */
                if (role == VPHONE_T8110_WORKER_GFX && env.shared_ram && hdr.payload_len == 16U) {
                    uint64_t off = 0ULL, pat = 0ULL;
                    memcpy(&off, req_buf, 8U);
                    memcpy(&pat, req_buf + 8U, 8U);
                    if (off <= dram_size - 8ULL) {
                        memcpy(env.shared_ram + off, &pat, 8U);
                        memcpy(rep_buf, &pat, 8U);
                        out.payload_len = 8U;
                        out_payload = rep_buf;
                    } else {
                        out.status = -ERANGE;
                    }
                } else {
                    out.status = -ENOTSUP;
                }
            } else {
                uint32_t rlen = 0U;
                uint32_t irqs = out.irq_levels;
                out.status = g_custom_fn(&env, &epoch, &irqs, req_buf, hdr.payload_len,
                                         rep_buf, VPHONE_T8110_IPC_MAX_PAYLOAD, &rlen, g_custom_ctx);
                out.epoch = epoch;
                out.irq_levels = irqs & 0xfU;
                if (out.status == 0 && rlen > 0U) {
                    out.payload_len = rlen;
                    out_payload = rep_buf;
                }
            }
            break;
        }
        case VPHONE_T8110_MSG_SHUTDOWN: {
            out.type = VPHONE_T8110_MSG_SHUTDOWN_ACK;
            running = false;
            break;
        }
        default:
            out.type = hdr.type;
            out.status = -ENOSYS;
            break;
        }

        if (vphone_t8110_ipc_send(ipc_fd, &out, out_payload, VPHONE_T8110_IPC_TIMEOUT_MS) != 0) {
            exit_rc = 5;
            break;
        }
    }

    if (dcp_vm) {
        vphone_t8110_dcp_vm_destroy(dcp_vm);
        dcp_vm = NULL;
    }
    if (gfx_vm) {
        vphone_t8110_gfx_vm_destroy(gfx_vm);
        gfx_vm = NULL;
    }
    free(req_buf);
    free(rep_buf);
    if (used_mach) {
        (void)mach_vm_deallocate(mach_task_self(), (mach_vm_address_t)(uintptr_t)mapped, dram_size);
    } else {
        (void)munmap(mapped, (size_t)dram_size);
    }
    close(ipc_fd);
    return exit_rc;
}

int vphone_hv_gfx_worker_main(int argc, char **argv) {
    return run_worker_main(VPHONE_T8110_WORKER_GFX, argc, argv);
}

int vphone_hv_dcp_worker_main(int argc, char **argv) {
    return run_worker_main(VPHONE_T8110_WORKER_DCP, argc, argv);
}
