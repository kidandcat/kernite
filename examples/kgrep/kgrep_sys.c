#ifdef __APPLE__
#ifndef _DARWIN_C_SOURCE
#define _DARWIN_C_SOURCE 1
#endif
#else
#ifndef _DEFAULT_SOURCE
#define _DEFAULT_SOURCE 1
#endif
#ifndef _POSIX_C_SOURCE
#define _POSIX_C_SOURCE 200809L
#endif
#endif

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>

typedef struct {
    uint8_t* data;
    uint32_t len;
    uint32_t cap;
} DynBuf_uint8_t;

static pthread_mutex_t kgrep_stdout_mu = PTHREAD_MUTEX_INITIALIZER;

static void kgrep_ensure_cap(DynBuf_uint8_t* restrict b, uint32_t need) {
    if (need <= b->cap) return;
    uint32_t nc;
    if (need > 65536u) {
        if (need > 4294963200u) abort();
        nc = (need + 4095u) & ~4095u;
    } else {
        nc = b->cap ? b->cap : 64u;
        while (nc < need) {
            if (nc > 2147483647u) abort();
            nc *= 2u;
        }
    }
    uint8_t* nd = (uint8_t*)realloc(b->data, (size_t)nc);
    if (!nd) abort();
    b->data = nd;
    b->cap = nc;
}

static const char* kgrep_cstr_buf(const DynBuf_uint8_t* restrict path, char* stack_buf, size_t stack_sz, char** heap_out) {
    *heap_out = NULL;
    if (path->len + 1u <= (uint32_t)stack_sz) {
        if (path->len > 0u) memcpy(stack_buf, path->data, (size_t)path->len);
        stack_buf[path->len] = '\0';
        return stack_buf;
    }
    char* hb = (char*)malloc((size_t)path->len + 1u);
    if (!hb) abort();
    memcpy(hb, path->data, (size_t)path->len);
    hb[path->len] = '\0';
    *heap_out = hb;
    return hb;
}

/* Returns 1 for regular file, 2 for directory, 0 for missing/other. */
uint32_t kgrep_sys_path_kind(const DynBuf_uint8_t* restrict path) {
    char sbuf[4096];
    char* hbuf = NULL;
    const char* cp = kgrep_cstr_buf(path, sbuf, sizeof(sbuf), &hbuf);
    struct stat st;
    int rc = stat(cp, &st);
    free(hbuf);
    if (rc != 0) return 0u;
    if (S_ISREG(st.st_mode)) return 1u;
    if (S_ISDIR(st.st_mode)) return 2u;
    return 0u;
}

/* Reads directory entries into `out` as packed records:
 *   [kind:1B ('F'|'D')][name_len_lo:1B][name_len_hi:1B][name bytes]
 * Skips ".", "..", and symlinks/special files.
 * Returns bitmask of special files seen in this dir:
 *   bit 0 (1): .gitignore
 *   bit 1 (2): .ignore
 *   bit 2 (4): .rgignore
 *   bit 3 (8): .git
 * Returns 0xFFFFFFFFu on opendir failure.
 */
uint32_t kgrep_sys_readdir(const DynBuf_uint8_t* restrict dir_path, DynBuf_uint8_t* restrict out) {
    out->len = 0u;
    char sbuf[4096];
    char* hbuf = NULL;
    const char* cp = kgrep_cstr_buf(dir_path, sbuf, sizeof(sbuf), &hbuf);
    DIR* dp = opendir(cp);
    if (!dp) {
        free(hbuf);
        return 4294967295u;
    }
    uint32_t flags = 0u;
    struct dirent* ent;
    while ((ent = readdir(dp)) != NULL) {
        const char* name = ent->d_name;
        if (name[0] == '.') {
            if (name[1] == '\0') continue;
            if (name[1] == '.' && name[2] == '\0') continue;
            if (strcmp(name, ".gitignore") == 0) flags |= 1u;
            else if (strcmp(name, ".ignore") == 0) flags |= 2u;
            else if (strcmp(name, ".rgignore") == 0) flags |= 4u;
            else if (strcmp(name, ".git") == 0) flags |= 8u;
        }
        uint8_t kind = 0u;
#ifdef DT_REG
        if (ent->d_type == DT_REG) {
            kind = (uint8_t)'F';
        } else if (ent->d_type == DT_DIR) {
            kind = (uint8_t)'D';
        } else if (ent->d_type == DT_UNKNOWN) {
#endif
            size_t dlen = strlen(cp);
            size_t nlen = strlen(name);
            char full_stack[4096];
            char* full_heap = NULL;
            char* fp = full_stack;
            if (dlen + 1u + nlen + 1u > sizeof(full_stack)) {
                full_heap = (char*)malloc(dlen + 1u + nlen + 1u);
                if (!full_heap) abort();
                fp = full_heap;
            }
            memcpy(fp, cp, dlen);
            size_t pos = dlen;
            if (pos > 0u && fp[pos - 1u] != '/') fp[pos++] = '/';
            memcpy(fp + pos, name, nlen);
            fp[pos + nlen] = '\0';
            struct stat st;
            if (lstat(fp, &st) == 0) {
                if (S_ISREG(st.st_mode)) kind = (uint8_t)'F';
                else if (S_ISDIR(st.st_mode)) kind = (uint8_t)'D';
            }
            free(full_heap);
#ifdef DT_REG
        } else {
            continue;
        }
#endif
        if (kind == 0u) continue;
        size_t nlen = strlen(name);
        if (nlen == 0u || nlen > 65535u) continue;
        uint32_t rec_len = 3u + (uint32_t)nlen;
        if (out->len > 4294967295u - rec_len) abort();
        kgrep_ensure_cap(out, out->len + rec_len);
        out->data[out->len] = kind;
        out->data[out->len + 1u] = (uint8_t)(nlen & 255u);
        out->data[out->len + 2u] = (uint8_t)((nlen >> 8u) & 255u);
        memcpy(out->data + out->len + 3u, name, nlen);
        out->len += rec_len;
    }
    (void)closedir(dp);
    free(hbuf);
    return flags;
}

int32_t kgrep_sys_open_ro(const DynBuf_uint8_t* restrict path) {
    char sbuf[4096];
    char* hbuf = NULL;
    const char* cp = kgrep_cstr_buf(path, sbuf, sizeof(sbuf), &hbuf);
    int fd;
    do {
#ifdef O_CLOEXEC
        fd = open(cp, O_RDONLY | O_CLOEXEC);
#else
        fd = open(cp, O_RDONLY);
#endif
    } while (fd < 0 && errno == EINTR);
    free(hbuf);
    return (int32_t)fd;
}

/* Reads up to `max_bytes` from `fd` into `buf->data + off`, looping until
 * either `max_bytes` have been read or EOF is reached.
 * Sets `buf->len = off + got`. Returns `got` (>= 0), or -1 on error.
 */
int32_t kgrep_sys_read_into(int32_t fd, DynBuf_uint8_t* restrict buf, uint32_t off, uint32_t max_bytes) {
    if (fd < 0) return -1;
    if (max_bytes > 2147483647u || off > 4294967295u - max_bytes) return -1;
    kgrep_ensure_cap(buf, off + max_bytes);
    ssize_t n;
    do {
        n = read((int)fd, buf->data + off, (size_t)max_bytes);
    } while (n < 0 && errno == EINTR);
    if (n < 0) {
        buf->len = off;
        return -1;
    }
    buf->len = off + (uint32_t)n;
    return (int32_t)n;
}

void kgrep_sys_close_fd(int32_t fd) {
    if (fd >= 0) (void)close((int)fd);
}

void kgrep_sys_memmove_prefix(DynBuf_uint8_t* restrict buf, uint32_t src_off, uint32_t len) {
    if (len > 0u && src_off > 0u && src_off <= buf->len && len <= buf->len - src_off) {
        memmove(buf->data, buf->data + src_off, (size_t)len);
    }
    buf->len = len;
}

void kgrep_sys_write_stdout(const DynBuf_uint8_t* restrict buf) {
    if (buf->len == 0u) return;
    (void)pthread_mutex_lock(&kgrep_stdout_mu);
    uint32_t off = 0u;
    while (off < buf->len) {
        ssize_t n = write(STDOUT_FILENO, buf->data + off, (size_t)(buf->len - off));
        if (n < 0) {
            if (errno == EINTR) continue;
            break;
        }
        if (n == 0) break;
        off += (uint32_t)n;
    }
    (void)pthread_mutex_unlock(&kgrep_stdout_mu);
}

void kgrep_sys_shrink_buf(DynBuf_uint8_t* restrict buf, uint32_t target_cap) {
    buf->len = 0u;
    if (buf->cap > target_cap && target_cap > 0u) {
        uint8_t* nd = (uint8_t*)realloc(buf->data, (size_t)target_cap);
        if (nd) {
            buf->data = nd;
            buf->cap = target_cap;
        }
    }
}
