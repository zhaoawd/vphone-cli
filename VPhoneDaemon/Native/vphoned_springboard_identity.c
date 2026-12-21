#include "Include/VphonedNative.h"
#include <errno.h>
#include <stdlib.h>
#include <string.h>
#include <sys/sysctl.h>
#if __has_include(<libproc.h>)
#include <libproc.h>
#else
extern int proc_pidpath(int pid, void *buffer, uint32_t buffersize);
#endif

int vp_springboard_identity(pid_t *pid, int64_t *seconds, int32_t *microseconds) {
    int mib[] = {CTL_KERN, KERN_PROC, KERN_PROC_ALL};
    size_t size = 0;
    if (sysctl(mib, 3, NULL, &size, NULL, 0) != 0) return errno;
    if (size == 0 || size > 64 * 1024 * 1024) return EOVERFLOW;
    size += 64 * sizeof(struct kinfo_proc);
    struct kinfo_proc *rows = malloc(size);
    if (rows == NULL) return ENOMEM;
    int error = ESRCH;
    if (sysctl(mib, 3, rows, &size, NULL, 0) != 0) {
        error = errno;
    } else if (size % sizeof(*rows) != 0) {
        error = EIO;
    } else {
        for (size_t i = 0; i < size / sizeof(*rows); i++) {
            const struct extern_proc *p = &rows[i].kp_proc;
            if (strcmp(p->p_comm, "SpringBoard") != 0) continue;
            if (error == 0) { error = EEXIST; break; }
            char path[4096];
            if (p->p_pid <= 1 || proc_pidpath(p->p_pid, path, sizeof(path)) <= 0 ||
                strcmp(path, "/System/Library/CoreServices/SpringBoard.app/SpringBoard") != 0 ||
                p->p_starttime.tv_sec <= 0) { error = EAGAIN; break; }
            *pid = p->p_pid;
            *seconds = p->p_starttime.tv_sec;
            *microseconds = p->p_starttime.tv_usec;
            error = 0;
        }
    }
    free(rows);
    return error;
}
