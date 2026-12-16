// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors
//
// Spike (b) in docs/spikes.md: does APFS say how much of a cloned file is its own?
//
// Writes a file, clones it with clonefile(2), rewrites the start of the clone, and after each
// step prints both files' allocated size, private size, clone ID and clone count, read with
// getattrlist(2) and with getattrlistbulk(2), the call FilelightCore's bulk lister uses.
//
// Build and run (macOS):
//   clang -Wall -O1 -o /tmp/clone_private_size Tools/spikes/clone_private_size.c
//   /tmp/clone_private_size /tmp/clone-spike

#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/attr.h>
#include <sys/clonefile.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <unistd.h>

#define MIB (1024 * 1024)
enum { file_mib = 64, rewrite_mib = 8 };

#ifdef ATTR_CMNEXT_CLONE_REFCNT
#define CLONE_ATTRS (ATTR_CMNEXT_PRIVATESIZE | ATTR_CMNEXT_CLONEID | ATTR_CMNEXT_CLONE_REFCNT)
#else
#define CLONE_ATTRS (ATTR_CMNEXT_PRIVATESIZE | ATTR_CMNEXT_CLONEID)
#endif

typedef struct {
    const char *name;
    attribute_set_t returned;
    off_t allocated;
    off_t private_size;
    uint64_t clone_id;
    uint32_t clone_count;
} entry_t;

static int write_file(const char *path) {
    int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd < 0) return -1;
    char *block = malloc(MIB);
    for (size_t i = 0; i < MIB; i++) block[i] = (char)((i * 2654435761u) >> 24);
    int status = 0;
    for (int m = 0; m < file_mib && status == 0; m++) {
        block[0] = (char)m;
        if (write(fd, block, MIB) != MIB) status = -1;
    }
    free(block);
    fsync(fd);
    close(fd);
    return status;
}

static int rewrite_start(const char *path) {
    int fd = open(path, O_WRONLY);
    if (fd < 0) return -1;
    char *block = malloc((size_t)rewrite_mib * MIB);
    memset(block, 0x5A, (size_t)rewrite_mib * MIB);
    ssize_t written = pwrite(fd, block, (size_t)rewrite_mib * MIB, 0);
    free(block);
    fsync(fd);
    close(fd);
    return written == (ssize_t)rewrite_mib * MIB ? 0 : -1;
}

static struct attrlist request(void) {
    struct attrlist list;
    memset(&list, 0, sizeof list);
    list.bitmapcount = ATTR_BIT_MAP_COUNT;
    list.commonattr = ATTR_CMN_RETURNED_ATTRS | ATTR_CMN_NAME;
    list.fileattr = ATTR_FILE_ALLOCSIZE;
    list.forkattr = CLONE_ATTRS; // common extended attributes, with FSOPT_ATTR_CMN_EXTENDED
    return list;
}

// Attributes come in group order (common, file, then common extended), each group in bit order.
static const char *parse(const char *start, entry_t *entry) {
    const char *p = start;
    uint32_t length;
    memcpy(&length, p, sizeof length);
    p += sizeof length;
    memcpy(&entry->returned, p, sizeof entry->returned);
    p += sizeof entry->returned;
    attrreference_t name;
    memcpy(&name, p, sizeof name);
    entry->name = p + name.attr_dataoffset;
    p += sizeof name;
    memcpy(&entry->allocated, p, sizeof entry->allocated);
    p += sizeof entry->allocated;
    memcpy(&entry->private_size, p, sizeof entry->private_size);
    p += sizeof entry->private_size;
    memcpy(&entry->clone_id, p, sizeof entry->clone_id);
    p += sizeof entry->clone_id;
    entry->clone_count = 0;
#ifdef ATTR_CMNEXT_CLONE_REFCNT
    memcpy(&entry->clone_count, p, sizeof entry->clone_count);
#endif
    return start + length;
}

static void show(const char *how, const entry_t *e) {
    printf("  %-15s %s: allocated %5.1f MiB, private ", how, e->name, e->allocated / (double)MIB);
    if (e->returned.forkattr & ATTR_CMNEXT_PRIVATESIZE) printf("%5.1f MiB", e->private_size / (double)MIB);
    else printf("not returned");
    printf(", clone id ");
    if (e->returned.forkattr & ATTR_CMNEXT_CLONEID) printf("%llu", (unsigned long long)e->clone_id);
    else printf("not returned");
#ifdef ATTR_CMNEXT_CLONE_REFCNT
    printf(", clone count ");
    if (e->returned.forkattr & ATTR_CMNEXT_CLONE_REFCNT) printf("%u", e->clone_count);
    else printf("not returned");
#endif
    printf("\n");
}

static void single(const char *dir, const char *name) {
    char path[PATH_MAX];
    snprintf(path, sizeof path, "%s/%s", dir, name);
    struct attrlist list = request();
    char buffer[1024];
    if (getattrlist(path, &list, buffer, sizeof buffer,
                    FSOPT_NOFOLLOW | FSOPT_PACK_INVAL_ATTRS | FSOPT_ATTR_CMN_EXTENDED) != 0) {
        printf("  getattrlist     %s: failed, %s\n", name, strerror(errno));
        return;
    }
    entry_t entry;
    parse(buffer, &entry);
    show("getattrlist", &entry);
}

static void bulk(const char *dir) {
    int fd = open(dir, O_RDONLY | O_DIRECTORY);
    if (fd < 0) {
        printf("  getattrlistbulk: cannot open the folder, %s\n", strerror(errno));
        return;
    }
    struct attrlist list = request();
    static char buffer[64 * 1024];
    for (;;) {
        int count = getattrlistbulk(fd, &list, buffer, sizeof buffer,
                                    FSOPT_PACK_INVAL_ATTRS | FSOPT_ATTR_CMN_EXTENDED);
        if (count < 0) {
            printf("  getattrlistbulk: failed, %s\n", strerror(errno));
            break;
        }
        if (count == 0) break;
        const char *p = buffer;
        for (int i = 0; i < count; i++) {
            entry_t entry;
            p = parse(p, &entry);
            show("getattrlistbulk", &entry);
        }
    }
    close(fd);
}

static void report(const char *dir, const char *step, int with_clone) {
    printf("%s\n", step);
    single(dir, "a");
    if (with_clone) single(dir, "b");
    bulk(dir);
}

int main(int argc, char **argv) {
    if (argc != 2) {
        fprintf(stderr, "usage: %s <folder to create>\n", argv[0]);
        return 2;
    }
    const char *dir = argv[1];
    if (mkdir(dir, 0755) != 0) {
        fprintf(stderr, "cannot create %s: %s\n", dir, strerror(errno));
        return 1;
    }
    struct statfs fs;
    if (statfs(dir, &fs) == 0) printf("File system: %s\n", fs.f_fstypename);

    char a[PATH_MAX], b[PATH_MAX];
    snprintf(a, sizeof a, "%s/a", dir);
    snprintf(b, sizeof b, "%s/b", dir);
    if (write_file(a) != 0) {
        fprintf(stderr, "cannot write %s: %s\n", a, strerror(errno));
        return 1;
    }
    report(dir, "1. A 64 MiB file a:", 0);
    if (clonefile(a, b, 0) != 0) {
        fprintf(stderr, "clonefile failed: %s\n", strerror(errno));
        return 1;
    }
    report(dir, "2. After cloning a to b (expected if usable: private near 0 for both):", 1);
    if (rewrite_start(b) != 0) {
        fprintf(stderr, "cannot rewrite %s: %s\n", b, strerror(errno));
        return 1;
    }
    report(dir, "3. After rewriting b's first 8 MiB (expected: private near 8 MiB for both):", 1);
    unlink(a);
    unlink(b);
    rmdir(dir);
    return 0;
}
