#define _GNU_SOURCE

#include <dlfcn.h>
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

/* This library is loaded only by disposable test containers. */
static int starts_with(const char *path, const char *prefix)
{
    return strncmp(path, prefix, strlen(prefix)) == 0;
}

static void checkpoint(const char *name)
{
    const char *selected = getenv("PARCELIO_TEST_CHECKPOINT");
    if (!selected || strcmp(selected, name) != 0)
        return;

    int marker = open("/tmp/parcelio-checkpoint", O_CREAT | O_EXCL | O_WRONLY, 0600);
    if (marker < 0)
        return;

    if (write(marker, name, strlen(name)) < 0)
        _exit(125);
    close(marker);
    raise(SIGSTOP);
}

static void checkpoint_snapshot_write(int fd)
{
    if (!getenv("PARCELIO_TEST_CHECKPOINT"))
        return;

    char descriptor[64];
    char path[1024];
    snprintf(descriptor, sizeof(descriptor), "/proc/self/fd/%d", fd);
    ssize_t count = readlink(descriptor, path, sizeof(path) - 1);
    if (count <= 0)
        return;

    path[count] = '\0';
    if (starts_with(path, "/backups/.parcelio-snapshot-") &&
        strcmp(strrchr(path, '/') + 1, "database.sqlite3") == 0)
        checkpoint("sqlite-page-written");
}

ssize_t pwrite(int fd, const void *data, size_t length, off_t offset)
{
    ssize_t (*original)(int, const void *, size_t, off_t) = dlsym(RTLD_NEXT, "pwrite");
    ssize_t result = original(fd, data, length, offset);

    if (result > 0)
        checkpoint_snapshot_write(fd);
    return result;
}

ssize_t pwrite64(int fd, const void *data, size_t length, off64_t offset)
{
    ssize_t (*original)(int, const void *, size_t, off64_t) = dlsym(RTLD_NEXT, "pwrite64");
    ssize_t result = original(fd, data, length, offset);

    if (result > 0)
        checkpoint_snapshot_write(fd);
    return result;
}

int rename(const char *from, const char *to)
{
    int (*original)(const char *, const char *) = dlsym(RTLD_NEXT, "rename");
    int result = original(from, to);

    if (result == 0 && starts_with(from, "/backups/.parcelio-snapshot-") &&
        starts_with(to, "/backups/20"))
        checkpoint("backup-renamed");
    return result;
}

int unlink(const char *path)
{
    int (*original)(const char *) = dlsym(RTLD_NEXT, "unlink");
    int result = original(path);

    if (result == 0 && starts_with(path, "/backups/.parcelio-retired-"))
        checkpoint("retention-file-deleted");
    return result;
}

int link(const char *from, const char *to)
{
    int (*original)(const char *, const char *) = dlsym(RTLD_NEXT, "link");
    int restoring = starts_with(from, "/data/.parcelio-snapshot-") &&
                    strcmp(to, "/data/parcelio.db") == 0;
    if (restoring)
        checkpoint("before-restore-link");

    int result = original(from, to);
    if (result == 0 && restoring)
        checkpoint("restore-linked");
    return result;
}
