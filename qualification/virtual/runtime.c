#define _GNU_SOURCE
#include <assert.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/auxv.h>
#include <sys/mman.h>
#include <sys/wait.h>
#include <unistd.h>

static int target;
static int *const relocated __attribute__((section(".data.rel.ro"))) = &target;

static void *allocate(void *arg) {
    size_t page = *(size_t *)arg;
    unsigned char *buf = malloc(page + 1);
    assert(buf);
    memset(buf, 42, page + 1);
    buf = realloc(buf, page * 3);
    assert(buf && buf[page] == 42);
    return buf;
}

static void check_mapping(const void *address, const char *expected) {
    FILE *maps = fopen("/proc/self/maps", "r");
    assert(maps);
    char line[512], mode[5];
    unsigned long start, end;
    while (fgets(line, sizeof line, maps)) {
        if (sscanf(line, "%lx-%lx %4s", &start, &end, mode) != 3)
            continue;
        if ((uintptr_t)address >= start && (uintptr_t)address < end) {
            if (strcmp(mode, expected) != 0) {
                fprintf(stderr, "expected %s mapping, observed %s\n", expected, mode);
                exit(EXIT_FAILURE);
            }
            fclose(maps);
            return;
        }
    }
    abort();
}

int main(void) {
    size_t page = getauxval(AT_PAGESZ);
    assert((page == 4096 || page == 16384) && page == (size_t)sysconf(_SC_PAGESIZE));
    assert(*(int *const volatile *)&relocated == &target);
    pthread_t thread;
    void *result;
    assert(!pthread_create(&thread, NULL, allocate, &page));
    assert(!pthread_join(thread, &result));
    assert(((unsigned char *)result)[page] == 42);
    free(result);

    unsigned char *shared = mmap(NULL, page * 2, PROT_READ | PROT_WRITE,
                                 MAP_SHARED | MAP_ANONYMOUS, -1, 0);
    assert(shared != MAP_FAILED);
    assert(!mprotect(shared + page, page, PROT_READ));
    check_mapping(shared, "rw-s");
    check_mapping(shared + page, "r--s");
    pid_t child = fork();
    assert(child >= 0);
    if (!child) {
        shared[page - 1] = 73;
        _exit(shared[page]);
    }
    int status;
    assert(waitpid(child, &status, 0) == child && WIFEXITED(status) && !WEXITSTATUS(status));
    assert(shared[page - 1] == 73);
    assert(!munmap(shared, page * 2));

    void *code = mmap(NULL, page, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    assert(code != MAP_FAILED);
    assert(!mprotect(code, page, PROT_READ | PROT_EXEC));
    check_mapping(code, "r-xp");
    assert(!munmap(code, page));
    check_mapping(&relocated, "r--p");
    puts("runtime ok");
    return 0;
}
