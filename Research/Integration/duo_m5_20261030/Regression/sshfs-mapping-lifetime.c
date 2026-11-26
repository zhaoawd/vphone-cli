// Run against a mounted SSHFS fixture with four distinct 4096-byte files.
#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdio.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

enum { workers = 4, rounds = 8, length = 4096 };
static pthread_barrier_t barrier;

static void synchronize(void) {
    int rc = pthread_barrier_wait(&barrier);
    assert(rc == 0 || rc == PTHREAD_BARRIER_SERIAL_THREAD);
}

static int mapping_count(void) {
    FILE *maps = fopen("/proc/self/maps", "r");
    assert(maps);
    char line[4096];
    int count = 0;
    while (fgets(line, sizeof(line), maps)) {
        if (strstr(line, "/qa/mount/chunk-")) count++;
    }
    assert(!ferror(maps));
    assert(fclose(maps) == 0);
    return count;
}

static void *read_chunk(void *arg) {
    int id = *(int *)arg;
    char name[128];
    snprintf(name, sizeof(name), "/qa/mount/chunk-%d", id);
    for (int round = 0; round < rounds; round++) {
        int fd = open(name, O_RDONLY);
        struct stat st;
        assert(fd >= 0 && fstat(fd, &st) == 0 && st.st_size == length);
        const unsigned char *bytes = mmap(NULL, length, PROT_READ, MAP_PRIVATE, fd, 0);
        assert(bytes != MAP_FAILED && close(fd) == 0);
        for (int i = 0; i < length; i++) assert(bytes[i] == 'A' + id);
        synchronize();
        if (id == 0) assert(mapping_count() == workers);
        synchronize();
        if (round % 2) {
            assert(open("/qa/mount/missing", O_RDONLY) == -1 && errno == ENOENT);
        }
        assert(munmap((void *)bytes, length) == 0);
        synchronize();
        if (id == 0) assert(mapping_count() == 0);
        synchronize();
    }
    return NULL;
}

int main(void) {
    pthread_t threads[workers];
    int ids[workers];
    assert(pthread_barrier_init(&barrier, NULL, workers) == 0);
    for (int i = 0; i < workers; i++) {
        ids[i] = i;
        assert(pthread_create(&threads[i], NULL, read_chunk, &ids[i]) == 0);
    }
    for (int i = 0; i < workers; i++) assert(pthread_join(threads[i], NULL) == 0);
    assert(pthread_barrier_destroy(&barrier) == 0);
    puts("8 rounds, 32 reads, 16 ENOENT controls, 4 concurrent mappings and 0 after each round");
}
