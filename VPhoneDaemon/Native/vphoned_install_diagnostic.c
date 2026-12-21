#include "Include/VphonedNative.h"
#include <errno.h>
#include <signal.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

extern int csops(pid_t pid, unsigned int operation, void *buffer, size_t size);
enum { vpCodeStatus = 0, vpCodeDirectoryHash = 5, vpCodeValid = 1 };

int vp_spawn_install_diagnostic(pid_t *pid, const posix_spawn_file_actions_t *actions,
                                char *const argv[]) {
    // The accepted AutoPhone deployment artifact (SHA-256 f0c4402a…d818d3a)
    // has a single SHA-256 CodeDirectory and depends only on libSystem.
    static const unsigned char accepted[] = {
        0x2e, 0x5d, 0x51, 0xc4, 0x36, 0x22, 0x29, 0x08, 0x95, 0x80,
        0xdb, 0xe9, 0x88, 0xa1, 0xd8, 0x3a, 0x96, 0xa3, 0x21, 0x28
    };
    static const char path[] = "/var/jb/usr/local/bin/autophone-proc-regions";
    char *const emptyEnvironment[] = {NULL};
    posix_spawnattr_t attributes;
    int error = vp_spawnattr_init(&attributes);
    if (error != 0) return error;
    error = vp_spawnattr_setflags(&attributes, POSIX_SPAWN_START_SUSPENDED | POSIX_SPAWN_CLOEXEC_DEFAULT);
    if (error == 0) error = vp_spawn(pid, path, actions, &attributes, argv, emptyEnvironment);
    vp_spawnattr_destroy(&attributes);
    if (error != 0) return error;

    uint32_t status = 0;
    unsigned char actual[sizeof(accepted)] = {0};
    if (csops(*pid, vpCodeStatus, &status, sizeof(status)) == 0 && (status & vpCodeValid) != 0 &&
        csops(*pid, vpCodeDirectoryHash, actual, sizeof(actual)) == 0 &&
        memcmp(actual, accepted, sizeof(actual)) == 0 && kill(*pid, SIGCONT) == 0) return 0;
    kill(*pid, SIGKILL);
    while (waitpid(*pid, NULL, 0) < 0 && errno == EINTR) {}
    return EACCES;
}
