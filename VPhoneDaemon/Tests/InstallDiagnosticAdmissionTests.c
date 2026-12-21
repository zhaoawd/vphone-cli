#include "../Native/Include/VphonedNative.h"
#include <assert.h>
#include <errno.h>
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

enum scenario { accepted, no_status, invalid_status, no_hash, wrong_hash, resume_denied, spawn_failed };
static enum scenario scenario;
static int resumed, killed, reaped;
static const pid_t child = 123;

static int fixture_spawn(pid_t *pid, const char *path, const posix_spawn_file_actions_t *actions,
                         const posix_spawnattr_t *attributes, char *const argv[], char *const envp[]) {
    (void)actions;
    assert(strcmp(path, "/var/jb/usr/local/bin/autophone-proc-regions") == 0);
    assert(envp[0] == NULL && strcmp(argv[1], "--self-test") == 0);
    short flags;
    assert(posix_spawnattr_getflags(attributes, &flags) == 0);
    assert((flags & POSIX_SPAWN_START_SUSPENDED) && (flags & POSIX_SPAWN_CLOEXEC_DEFAULT));
    *pid = child;
    return scenario == spawn_failed ? ENOENT : 0;
}

int fixture_csops(pid_t pid, unsigned operation, void *buffer, size_t size) {
    assert(pid == child && !resumed);
    if (operation == 0) {
        assert(size == sizeof(uint32_t));
        *(uint32_t *)buffer = scenario == invalid_status ? 0 : 1;
        return scenario == no_status ? -1 : 0;
    }
    assert(operation == 5 && size == 20);
    const unsigned char receipt[] = {
        0x2e,0x5d,0x51,0xc4,0x36,0x22,0x29,0x08,0x95,0x80,0xdb,0xe9,0x88,0xa1,0xd8,0x3a,0x96,0xa3,0x21,0x28
    };
    memcpy(buffer, receipt, sizeof(receipt));
    if (scenario == wrong_hash) ((unsigned char *)buffer)[0] ^= 1;
    return scenario == no_hash ? -1 : 0;
}

static int fixture_kill(pid_t pid, int signal) {
    assert(pid == child);
    if (signal == SIGCONT) {
        resumed++;
        return scenario == resume_denied ? -1 : 0;
    }
    assert(signal == SIGKILL);
    killed++;
    return 0;
}

static pid_t fixture_wait(pid_t pid, int *status, int options) {
    assert(pid == child && status == NULL && options == 0 && killed == 1);
    reaped++;
    return pid;
}

#define vp_spawn fixture_spawn
#define csops fixture_csops
#define kill fixture_kill
#define waitpid fixture_wait
#include "../Native/vphoned_install_diagnostic.c"

int main(void) {
    char *args[] = {"autophone-proc-regions", "--self-test", NULL};
    posix_spawn_file_actions_t actions;
    assert(posix_spawn_file_actions_init(&actions) == 0);
    for (scenario = accepted; scenario <= spawn_failed; scenario++) {
        pid_t pid = 0;
        resumed = killed = reaped = 0;
        int error = vp_spawn_install_diagnostic(&pid, &actions, args);
        assert(error == (scenario == accepted ? 0 : scenario == spawn_failed ? ENOENT : EACCES));
        assert(resumed == (scenario == accepted || scenario == resume_denied));
        assert(killed == (scenario != accepted && scenario != spawn_failed));
        assert(reaped == killed);
    }
    assert(posix_spawn_file_actions_destroy(&actions) == 0);
    puts("Install diagnostic admission: 7 scenarios passed");
}
