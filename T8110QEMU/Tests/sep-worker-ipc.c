/* Exercise the actual worker-side mailbox and loss of the AP without a VM. */
#define main sep_worker_main
#include "../accel/ohv/t8110_sep_worker.c"
#undef main
#include <assert.h>
#include <sys/wait.h>

static void *send_while_full(void *arg)
{
    sep_push_msg_to_ap(arg, 999, 123);
    return NULL;
}

static void test_worker_tx(void)
{
    OHVSEPSharedState state = { .lock = PTHREAD_MUTEX_INITIALIZER };
    SEPWorkerCtx *c = calloc(1, sizeof(*c));
    int wake[2];
    assert(c && pipe(wake) == 0);
    c->shm = &state;
    c->rx_pipe_rd = wake[0];
    c->tx_pipe_wr = -1;
    for (unsigned i = 0; i < OHV_SEP_MBOX_Q_CAP; i++) {
        sep_push_msg_to_ap(c, i, ~i);
    }
    assert(sep_mbox_read(c, 0x20, 4) & (1U << 16));
    pthread_t tx;
    assert(pthread_create(&tx, NULL, send_while_full, c) == 0);
    usleep(10000);
    assert(atomic_load(&state.sep_to_ap_msgs) == OHV_SEP_MBOX_Q_CAP);
    uint64_t lo, hi;
    pthread_mutex_lock(&state.lock);
    assert(mbox_pop_locked(&state.mbox[0], &lo, &hi) && lo == 0);
    pthread_mutex_unlock(&state.lock);
    notify_pipe(wake[1]);
    assert(pthread_join(tx, NULL) == 0);
    for (unsigned i = 1; i < OHV_SEP_MBOX_Q_CAP; i++) {
        assert(mbox_pop_locked(&state.mbox[0], &lo, &hi) && lo == i && hi == ~i);
    }
    assert(mbox_pop_locked(&state.mbox[0], &lo, &hi) && lo == 999 && hi == 123);
    assert(atomic_load(&state.sep_to_ap_msgs) == OHV_SEP_MBOX_Q_CAP + 1);
    close(wake[1]);
    assert(sep_poll_pipe(wake[0], 50) < 0);
    close(wake[0]);
    pthread_mutex_destroy(&state.lock);
    free(c);
}

static void test_ap_disconnect(void)
{
    int wake[2], ready[2];
    assert(pipe(wake) == 0 && pipe(ready) == 0);
    pid_t pid = fork();
    assert(pid >= 0);
    if (!pid) {
        close(wake[1]);
        close(ready[0]);
        alarm(3);
        assert(watch_ap(wake[0]));
        notify_pipe(ready[1]);
        /* Model a vCPU that never returns to the WFI polling loop. */
        pause();
        _exit(2);
    }
    close(wake[0]);
    close(ready[1]);
    char signal;
    assert(read(ready[0], &signal, 1) == 1);
    close(ready[0]);
    notify_pipe(wake[1]);
    close(wake[1]);
    int status;
    assert(waitpid(pid, &status, 0) == pid);
    assert(WIFEXITED(status) && WEXITSTATUS(status) == EXIT_FAILURE);
}

int main(void)
{
    alarm(8);
    test_ap_disconnect();
    test_worker_tx();
    puts("SEP worker backpressure and AP disconnect passed");
}
