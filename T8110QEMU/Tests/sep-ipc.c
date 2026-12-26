/* Run the production AP bridge without QEMU or a guest VM. */
#include "../accel/ohv/ohv_sep_t8110.c"
#include <assert.h>

/* Minimal A7IOP adapter for the machine's actual bottom halves. */
typedef struct { uint8_t data[16]; } AppleA7IOPMessage;
typedef struct {
    bool ap_dir_en, iop_dir_en;
    bool *handle_messages_bh;
    AppleA7IOPMessage *next;
} Mailbox;
typedef struct { Mailbox *ap_mailbox, *iop_mailbox; } IOP;
typedef struct {
    OHVSEPT8110 *sep;
    IOP *sep_iop;
    AppleA7IOPMessage *sep_tx_pending;
    atomic_bool sep_disconnected;
    bool reset_done;
    unsigned shm_sep_trace_cnt;
} AppleT8110MachineState;

#define g_new0(type, n) calloc(n, sizeof(type))
#define g_free free
#define error_report(...) ((void)0)
#define qemu_system_shutdown_request_with_code(...) abort()
#define qemu_bh_schedule(bh) (*(bh) = true)
#define apple_a7iop_mailbox_is_empty(mbox) (!(mbox)->next)
#define apple_a7iop_send_ap(iop, msg) abort()
static AppleA7IOPMessage *apple_a7iop_recv_iop(IOP *iop)
{
    AppleA7IOPMessage *msg = iop->iop_mailbox->next;
    iop->iop_mailbox->next = NULL;
    return msg;
}

#include "sep-bh.inc"

static void test_backpressure(void)
{
    OHVSEPSharedState state = { .lock = PTHREAD_MUTEX_INITIALIZER };
    OHVSEPT8110 s = { .shm = &state, .ap_to_sep_pipe = { -1, -1 } };
    for (unsigned i = 0; i < OHV_SEP_MBOX_Q_CAP; i++) {
        assert(ohv_sep_t8110_ap_send_msg(&s, i, ~i));
    }
    assert(ohv_sep_t8110_ap_mbox_read(&s, 0x20, 4) & (1U << 16));
    assert(!ohv_sep_t8110_ap_send_msg(&s, 999, 0));
    assert(ohv_sep_t8110_ap_mbox_write(&s, 0x200, 999, 8));
    assert(ohv_sep_t8110_ap_mbox_write(&s, 0x208, 123, 8));
    assert(!ohv_sep_t8110_ap_flush_tx(&s));
    assert(atomic_load(&state.ap_to_sep_msgs) == OHV_SEP_MBOX_Q_CAP);
    uint64_t lo, hi;
    assert(mbox_pop_locked(&state.mbox[1], &lo, &hi) && lo == 0);
    assert(ohv_sep_t8110_ap_flush_tx(&s));
    for (unsigned i = 1; i < OHV_SEP_MBOX_Q_CAP; i++) {
        assert(mbox_pop_locked(&state.mbox[1], &lo, &hi) && lo == i && hi == ~i);
    }
    assert(mbox_pop_locked(&state.mbox[1], &lo, &hi) && lo == 999 && hi == 123);
    assert(atomic_load(&state.ap_to_sep_msgs) == OHV_SEP_MBOX_Q_CAP + 1);

    bool scheduled = false;
    Mailbox rx = { 0 }, tx = { .handle_messages_bh = &scheduled };
    IOP iop = { &rx, &tx };
    AppleT8110MachineState machine = {
        .sep = &s, .sep_iop = &iop, .reset_done = true, .shm_sep_trace_cnt = 24,
    };
    for (unsigned i = 0; i < OHV_SEP_MBOX_Q_CAP; i++) {
        assert(ohv_sep_t8110_ap_send_msg(&s, i, 0));
    }
    tx.next = calloc(1, sizeof(*tx.next));
    tx.next->data[0] = 42;
    t8110_sep_tx_bh(&machine);
    assert(machine.sep_tx_pending && !tx.next);
    assert(mbox_pop_locked(&state.mbox[1], &lo, &hi) && lo == 0);
    t8110_sep_rx_bh(&machine);
    assert(scheduled);
    t8110_sep_tx_bh(&machine);
    assert(!machine.sep_tx_pending);
    for (unsigned i = 1; i < OHV_SEP_MBOX_Q_CAP; i++) {
        assert(mbox_pop_locked(&state.mbox[1], &lo, &hi) && lo == i);
    }
    assert(mbox_pop_locked(&state.mbox[1], &lo, &hi) && lo == 42);
    assert(state.mbox[1].count == 0);
    pthread_mutex_destroy(&state.lock);
}

/* The bridge spawns the test binary with its normal descriptor layout. */
static int run_peer(void)
{
    OHVSEPSharedState *state = mmap(NULL, sizeof(*state), PROT_READ | PROT_WRITE,
                                     MAP_SHARED, 3, 0);
    assert(state != MAP_FAILED);
    atomic_store(&state->worker_started, true);
    assert(sep_poll_pipe(7, 2000) == 1);
    if (state->ecid == 2) {
        assert(pthread_mutex_lock(&state->lock) == 0);
        atomic_store(&state->sep_ready, true);
        usleep(10000);
        _exit(2); /* Abandon the process-shared mutex without reporting failure. */
    }
    if (!atomic_load(&state->quit)) {
        atomic_store(&state->worker_rc, -8);
        return EXIT_FAILURE;
    }
    return EXIT_SUCCESS;
}

static void event(void *opaque, bool lost)
{
    if (lost) {
        atomic_fetch_add((atomic_int *)opaque, 1);
    }
}

static void test_lifecycle(const char *path, int crash)
{
    atomic_int disconnects = 0;
    assert(setenv("T8110_SEP_WORKER", path, 1) == 0);
    OHVSEPT8110 *s = ohv_sep_t8110_create(path, NULL, -1, NULL, 0, 0, -1, 0, 0,
                                          crash, event, &disconnects);
    assert(s);
    pid_t pid = s->child_pid;
    if (crash) {
        assert(ohv_sep_t8110_ap_send_msg(s, 42, 0));
        if (crash == 2) {
            for (int i = 0; i < 200 && !atomic_load(&s->shm->sep_ready); i++) {
                usleep(5000);
            }
            assert(atomic_load(&s->shm->sep_ready));
            alarm(2);
            assert(!ohv_sep_t8110_ap_send_msg(s, 43, 0));
            alarm(0);
        }
        for (int i = 0; i < 200 && !atomic_load(&disconnects); i++) {
            usleep(5000);
        }
        assert(atomic_load(&disconnects) == 1);
        assert(atomic_load(&s->shm->worker_rc) == (crash == 2 ? -7 : -8));
    }
    ohv_sep_t8110_destroy(s);
    assert(waitpid(pid, NULL, WNOHANG) == -1 && errno == ECHILD);
    assert(atomic_load(&disconnects) == (crash ? 1 : 0));
}

int main(int argc, char **argv)
{
    if (argc > 1) {
        return run_peer();
    }
    test_backpressure();
    test_lifecycle(argv[0], 0);
    test_lifecycle(argv[0], 1);
    test_lifecycle(argv[0], 2);
    puts("SEP mailbox backpressure and process lifecycle passed");
}
