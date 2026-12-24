// Algorithmic-parity C11 + portable SIMD (NEON/SSE2/scalar) reference for 100M-row station aggregation.
// Matches k100m_rows.kn directly: 4 MiB segments, work-stealing, shift-masked unaligned U64 key loads,
// cache-line aligned 64-byte AoS hash table (16,384 slots), and 4 interleaved cursors per segment.
// Compiled with: clang -std=c11 -O3 -march=native -flto -Wall -Wextra -Werror -pthread c_100m_rows.c -o c_100m_rows
#define _POSIX_C_SOURCE 200809L
#if defined(__APPLE__) && !defined(_DARWIN_C_SOURCE)
#define _DARWIN_C_SOURCE 1
#endif
#if defined(__linux__) && !defined(_DEFAULT_SOURCE)
#define _DEFAULT_SOURCE 1
#endif
#include <fcntl.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

#if defined(__aarch64__) || defined(__ARM_NEON)
#include <arm_neon.h>
#elif defined(__SSE2__)
#include <emmintrin.h>
#endif

#define TABLE_BITS 14
#define TABLE_SIZE (1U << TABLE_BITS)
#define TABLE_MASK (TABLE_SIZE - 1U)
#define SEG_BYTES (4ULL << 20)
#define MAX_WORKERS 16
#define HASH_MIX1 0x9e3779b97f4a7c15ULL
#define HASH_MIX2 0x517cc1b727220a95ULL

typedef struct __attribute__((aligned(64))) {
    uint64_t w0;
    uint64_t w1;
    int64_t sum;
    uint64_t count;
    uint32_t key_off;
    uint32_t key_len;
    int32_t min;
    int32_t max;
    uint64_t pad0;
    uint64_t pad1;
} Entry;

typedef struct {
    Entry *slots;
    uint8_t *names;
    size_t names_len;
    size_t names_cap;
    uint32_t *used;
    size_t used_len;
    size_t used_cap;
} WTable;

typedef struct {
    const uint8_t *data;
    size_t len;
    uint64_t num_segs;
    _Atomic uint64_t *next_seg;
    WTable wt;
} WArg;

typedef struct {
    const uint8_t *name;
    uint32_t name_len;
    int32_t min;
    int32_t max;
    int64_t sum;
    uint64_t count;
} Row;

static void wt_init(WTable *wt) {
    if (posix_memalign((void **)&wt->slots, 64, TABLE_SIZE * sizeof(Entry)) != 0) abort();
    for (size_t i = 0; i < TABLE_SIZE; i++) {
        wt->slots[i] = (Entry){0, 0, 0, 0, 0, 0, 9999, -9999, 0, 0};
    }
    wt->names_cap = 65536;
    wt->names_len = 0;
    wt->names = (uint8_t *)malloc(wt->names_cap);
    wt->used_cap = 1024;
    wt->used_len = 0;
    wt->used = (uint32_t *)malloc(wt->used_cap * sizeof(uint32_t));
    if (!wt->names || !wt->used) abort();
}

static void wt_free(WTable *wt) {
    free(wt->slots);
    free(wt->names);
    free(wt->used);
}

static inline uint32_t wt_add_name(WTable *wt, const uint8_t *s, size_t n) {
    if (wt->names_len + n > wt->names_cap) {
        while (wt->names_len + n > wt->names_cap) wt->names_cap *= 2;
        wt->names = (uint8_t *)realloc(wt->names, wt->names_cap);
        if (!wt->names) abort();
    }
    uint32_t off = (uint32_t)wt->names_len;
    memcpy(wt->names + off, s, n);
    wt->names_len += n;
    return off;
}

static inline uint64_t load_u64_le(const uint8_t *p) {
    uint64_t w;
    memcpy(&w, p, 8);
#if defined(__BYTE_ORDER__) && defined(__ORDER_BIG_ENDIAN__) && __BYTE_ORDER__ == __ORDER_BIG_ENDIAN__
    w = __builtin_bswap64(w);
#endif
    return w;
}

static inline uint64_t load_u64_partial(const uint8_t *data, size_t off, size_t len, size_t total) {
    if (off + 8 <= total) {
        uint64_t raw = load_u64_le(data + off);
        if (len >= 8) return raw;
        return raw & (~0ULL >> ((8 - len) * 8));
    }
    uint64_t acc = 0;
    size_t take = len > 8 ? 8 : len;
    if (off + take > total) take = total > off ? total - off : 0;
    for (size_t i = 0; i < take; i++) {
        acc |= ((uint64_t)data[off + i]) << (i * 8);
    }
    return acc;
}

static inline size_t find_semi_simd(const uint8_t *data, size_t p, size_t total) {
    size_t q = p;
#if defined(__aarch64__) || defined(__ARM_NEON)
    const uint8x16_t semi = vdupq_n_u8(';');
    while (q + 16 <= total) {
        uint8x16_t v = vld1q_u8(data + q);
        uint8x16_t eq = vceqq_u8(v, semi);
        if (vmaxvq_u8(eq) != 0) {
            uint64_t lo = vgetq_lane_u64(vreinterpretq_u64_u8(eq), 0);
            if (lo) return q + (size_t)(__builtin_ctzll(lo) >> 3);
            uint64_t hi = vgetq_lane_u64(vreinterpretq_u64_u8(eq), 1);
            return q + 8u + (size_t)(__builtin_ctzll(hi) >> 3);
        }
        q += 16;
    }
#elif defined(__SSE2__)
    const __m128i semi = _mm_set1_epi8(';');
    while (q + 16 <= total) {
        __m128i v = _mm_loadu_si128((const __m128i *)(data + q));
        int mask = _mm_movemask_epi8(_mm_cmpeq_epi8(v, semi));
        if (mask != 0) return q + (size_t)__builtin_ctz((unsigned)mask);
        q += 16;
    }
#endif
    while (q < total && data[q] != ';') q++;
    return q;
}

static inline size_t align_nl_start(const uint8_t *data, size_t pos, size_t total) {
    size_t p = pos;
    if (p > 0) {
        while (p < total && data[p - 1] != '\n') p++;
    }
    return p;
}

static inline size_t align_nl_end(const uint8_t *data, size_t pos, size_t total) {
    size_t p = pos;
    while (p < total) {
        if (data[p] == '\n') return p + 1;
        p++;
    }
    return total;
}

static inline void wt_record(WTable *wt, const uint8_t *data, size_t total,
                             size_t name_off, uint32_t nlen, int32_t temp) {
    uint64_t w0 = 0;
    uint64_t w1 = 0;
    if (name_off + 16 <= total) {
        uint64_t r0 = load_u64_le(data + name_off);
        if (nlen >= 8) {
            w0 = r0;
            if (nlen > 8) {
                uint64_t r1 = load_u64_le(data + name_off + 8);
                if (nlen >= 16) {
                    w1 = r1;
                } else {
                    w1 = r1 & (~0ULL >> ((16u - nlen) * 8u));
                }
            }
        } else {
            w0 = r0 & (~0ULL >> ((8u - nlen) * 8u));
        }
    } else {
        w0 = load_u64_partial(data, name_off, nlen, total);
        if (nlen > 8) {
            w1 = load_u64_partial(data, name_off + 8, nlen - 8, total);
        }
    }
    uint64_t h = (w0 ^ (w1 * HASH_MIX1)) * HASH_MIX2;
    uint32_t idx = (uint32_t)(h >> (64 - TABLE_BITS)) & TABLE_MASK;
    for (;;) {
        Entry *e = &wt->slots[idx];
        if (e->count == 0) {
            e->w0 = w0;
            e->w1 = w1;
            e->key_off = wt_add_name(wt, data + name_off, nlen);
            e->key_len = nlen;
            e->min = temp;
            e->max = temp;
            e->sum = temp;
            e->count = 1;
            if (wt->used_len == wt->used_cap) {
                wt->used_cap *= 2;
                wt->used = (uint32_t *)realloc(wt->used, wt->used_cap * sizeof(uint32_t));
                if (!wt->used) abort();
            }
            wt->used[wt->used_len++] = idx;
            return;
        }
        if (e->key_len == nlen && e->w0 == w0 && e->w1 == w1) {
            if (nlen <= 16 || memcmp(wt->names + e->key_off + 16, data + name_off + 16, nlen - 16) == 0) {
                e->sum += temp;
                e->count++;
                if (temp < e->min) e->min = temp;
                if (temp > e->max) e->max = temp;
                return;
            }
        }
        idx = (idx + 1U) & TABLE_MASK;
    }
}

static inline size_t process_one_line(WTable *wt, const uint8_t *data, size_t total, size_t p) {
    size_t q = find_semi_simd(data, p, total);
    if (q >= total) return total;
    uint32_t nlen = (uint32_t)(q - p);
    size_t tp = q + 1;
    if (tp + 4 > total) return total;
    int32_t sign = 1;
    if (data[tp] == '-') {
        sign = -1;
        tp++;
    }
    if (tp + 3 > total) return total;
    int32_t tv;
    if (data[tp + 1] == '.') {
        tv = (data[tp] - '0') * 10 + (data[tp + 2] - '0');
        tp += 4;
    } else {
        tv = (data[tp] - '0') * 100 + (data[tp + 1] - '0') * 10 + (data[tp + 3] - '0');
        tp += 5;
    }
    wt_record(wt, data, total, p, nlen, sign * tv);
    return tp;
}

static void *worker_fn(void *arg) {
    WArg *wa = (WArg *)arg;
    const uint8_t *data = wa->data;
    size_t total = wa->len;
    WTable *wt = &wa->wt;
    for (;;) {
        uint64_t seg = atomic_fetch_add_explicit(wa->next_seg, 1, memory_order_relaxed);
        if (seg >= wa->num_segs) break;
        size_t raw_s = (size_t)(seg * SEG_BYTES);
        size_t raw_e = raw_s + SEG_BYTES;
        if (raw_e > total) raw_e = total;
        size_t s_lo = align_nl_start(data, raw_s, total);
        size_t s_hi = align_nl_end(data, raw_e, total);
        if (s_lo < s_hi) {
            size_t span = s_hi - s_lo;
            if (span < 256) {
                size_t p = s_lo;
                while (p < s_hi) {
                    p = process_one_line(wt, data, total, p);
                }
            } else {
                size_t qtr = span >> 2;
                size_t b1 = align_nl_end(data, s_lo + qtr, total);
                size_t b2 = align_nl_end(data, s_lo + qtr * 2, total);
                size_t b3 = align_nl_end(data, s_lo + qtr * 3, total);
                size_t p0 = s_lo;
                size_t p1 = b1;
                size_t p2 = b2;
                size_t p3 = b3;
                // 4 interleaved cursors matching k100m_rows.kn for apples-to-apples ILP
                while (p0 < b1 && p1 < b2 && p2 < b3 && p3 < s_hi) {
                    p0 = process_one_line(wt, data, total, p0);
                    p1 = process_one_line(wt, data, total, p1);
                    p2 = process_one_line(wt, data, total, p2);
                    p3 = process_one_line(wt, data, total, p3);
                }
                while (p0 < b1) p0 = process_one_line(wt, data, total, p0);
                while (p1 < b2) p1 = process_one_line(wt, data, total, p1);
                while (p2 < b3) p2 = process_one_line(wt, data, total, p2);
                while (p3 < s_hi) p3 = process_one_line(wt, data, total, p3);
            }
        }
    }
    return NULL;
}

static int cmp_row(const void *a, const void *b) {
    const Row *ra = (const Row *)a, *rb = (const Row *)b;
    uint32_t m = ra->name_len < rb->name_len ? ra->name_len : rb->name_len;
    int c = memcmp(ra->name, rb->name, m);
    if (c != 0) return c;
    return (ra->name_len > rb->name_len) - (ra->name_len < rb->name_len);
}

static int32_t round_mean_posinf(int64_t sum, uint64_t count) {
    int64_t c = (int64_t)count;
    int64_t q = sum / c;
    int64_t r = sum % c;
    if (r < 0) { q -= 1; r += c; }
    if (r * 2 >= c) q += 1;
    return (int32_t)q;
}

static void fmt_tenths(int32_t v) {
    if (v < 0) {
        putchar('-');
        v = -v;
    }
    printf("%d.%d", v / 10, v % 10);
}

int main(int argc, char **argv) {
    if (argc < 2) { fprintf(stderr, "usage: c_100m_rows <file> [threads]\n"); return 2; }
    int nthreads = argc > 2 ? atoi(argv[2]) : 8;
    if (nthreads < 1) nthreads = 1;
    if (nthreads > MAX_WORKERS) nthreads = MAX_WORKERS;

    int fd = open(argv[1], O_RDONLY);
    if (fd < 0) { perror("open"); return 1; }
    struct stat st;
    if (fstat(fd, &st) != 0) { perror("fstat"); close(fd); return 1; }
    size_t len = (size_t)st.st_size;
    if (len == 0) { close(fd); puts("{}"); return 0; }
    uint8_t *data = (uint8_t *)mmap(NULL, len, PROT_READ, MAP_PRIVATE, fd, 0);
    if (data == MAP_FAILED) { perror("mmap"); close(fd); return 1; }
    madvise(data, len, MADV_SEQUENTIAL);

    uint64_t num_segs = (len + SEG_BYTES - 1) / SEG_BYTES;
    _Atomic uint64_t next_seg = 0;
    WArg args[MAX_WORKERS];
    pthread_t tids[MAX_WORKERS];
    for (int i = 0; i < nthreads; i++) {
        args[i].data = data;
        args[i].len = len;
        args[i].num_segs = num_segs;
        args[i].next_seg = &next_seg;
        wt_init(&args[i].wt);
    }
    for (int i = 1; i < nthreads; i++) {
        if (pthread_create(&tids[i], NULL, worker_fn, &args[i]) != 0) abort();
    }
    worker_fn(&args[0]);
    for (int i = 1; i < nthreads; i++) {
        pthread_join(tids[i], NULL);
    }

    WTable merged;
    wt_init(&merged);
    for (int i = 0; i < nthreads; i++) {
        WTable *wt = &args[i].wt;
        for (size_t k = 0; k < wt->used_len; k++) {
            Entry *e = &wt->slots[wt->used[k]];
            const uint8_t *nm = wt->names + e->key_off;
            uint32_t nl = e->key_len;
            uint64_t h = (e->w0 ^ (e->w1 * HASH_MIX1)) * HASH_MIX2;
            uint32_t idx = (uint32_t)(h >> (64 - TABLE_BITS)) & TABLE_MASK;
            for (;;) {
                Entry *m = &merged.slots[idx];
                if (m->count == 0) {
                    m->w0 = e->w0; m->w1 = e->w1;
                    m->key_off = wt_add_name(&merged, nm, nl);
                    m->key_len = nl;
                    m->min = e->min; m->max = e->max;
                    m->sum = e->sum; m->count = e->count;
                    if (merged.used_len == merged.used_cap) {
                        merged.used_cap *= 2;
                        merged.used = (uint32_t *)realloc(merged.used, merged.used_cap * sizeof(uint32_t));
                        if (!merged.used) abort();
                    }
                    merged.used[merged.used_len++] = idx;
                    break;
                }
                if (m->key_len == nl && m->w0 == e->w0 && m->w1 == e->w1) {
                    if (nl <= 16 || memcmp(merged.names + m->key_off + 16, nm + 16, nl - 16) == 0) {
                        m->sum += e->sum;
                        m->count += e->count;
                        if (e->min < m->min) m->min = e->min;
                        if (e->max > m->max) m->max = e->max;
                        break;
                    }
                }
                idx = (idx + 1U) & TABLE_MASK;
            }
        }
    }

    Row *rows = (Row *)malloc(merged.used_len * sizeof(Row));
    if (merged.used_len > 0 && !rows) abort();
    for (size_t k = 0; k < merged.used_len; k++) {
        Entry *e = &merged.slots[merged.used[k]];
        rows[k] = (Row){merged.names + e->key_off, e->key_len, e->min, e->max, e->sum, e->count};
    }
    qsort(rows, merged.used_len, sizeof(Row), cmp_row);
    putchar('{');
    for (size_t k = 0; k < merged.used_len; k++) {
        if (k > 0) fputs(", ", stdout);
        fwrite(rows[k].name, 1, rows[k].name_len, stdout);
        putchar('=');
        fmt_tenths(rows[k].min);
        putchar('/');
        fmt_tenths(round_mean_posinf(rows[k].sum, rows[k].count));
        putchar('/');
        fmt_tenths(rows[k].max);
    }
    puts("}");

    free(rows);
    wt_free(&merged);
    for (int i = 0; i < nthreads; i++) wt_free(&args[i].wt);
    munmap(data, len);
    close(fd);
    return 0;
}
