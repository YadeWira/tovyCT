/* Inverse BWT kernel test.
 *
 * The kernel has two entry points: tvct_bwt_inverse writes the block to a
 * separate buffer, tvct_bwt_inverse_inplace overwrites the BWT with it. Both
 * take the LF table from the caller. This runs both on real BWTs (libsais),
 * with and without sample rows, and compares against the text:
 *
 *   - sizes around the chunk size (4096) and around the packed-table limit
 *     (2^24), where the walk switches to two arrays and a plain walk;
 *   - three kinds of input: random bytes, a small alphabet, and a periodic
 *     pattern, which give very different LF tables;
 *   - rows that are out of range and a primary index that is out of range,
 *     which a corrupt stream could carry: they must not take the walk outside
 *     the table, so the table is fenced with canaries on both sides.
 *
 * Build: cc -O2 -Ithird_party/libsais tests/test_kernels.c \
 *            src/c/tvct_kernels.c third_party/libsais/libsais.c
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include "libsais.h"

void tvct_bwt_inverse(const uint8_t *bwt, int32_t n, int32_t primary,
                      const int32_t *samples, int32_t nsamples, int32_t rate,
                      uint32_t *lf, uint8_t *out);
void tvct_bwt_inverse_inplace(uint8_t *buf, int32_t n, int32_t primary,
                              const int32_t *samples, int32_t nsamples,
                              int32_t rate, uint32_t *lf);

#define RATE 4096
#define FENCE 64                    /* entries checked on each side */
#define FENCE_WORD 0xA5A5A5A5u

static int fails, cases;

static void fence_set(uint32_t *lo, uint32_t *hi)
{
    int i;
    for (i = 0; i < FENCE; i++)
    {
        lo[i] = FENCE_WORD;
        hi[i] = FENCE_WORD;
    }
}

static int fence_intact(const uint32_t *lo, const uint32_t *hi)
{
    int i;
    for (i = 0; i < FENCE; i++)
        if (lo[i] != FENCE_WORD || hi[i] != FENCE_WORD)
            return 0;
    return 1;
}

static void fail(const char *what, int32_t n, int with_samples)
{
    printf("FAIL: %s (n=%d, samples=%d)\n", what, n, with_samples);
    fails++;
}

/* One BWT, both entry points, with and without hostile rows. */
static void one(const uint8_t *text, int32_t n, int with_samples)
{
    uint8_t *bwt = malloc((size_t)n + 1);
    uint8_t *a = malloc((size_t)n + 1);
    uint8_t *b = malloc((size_t)n + 1);
    int32_t *sa = malloc(((size_t)n + 1) * 4);
    int32_t *samples = malloc(((size_t)n / RATE + 2) * 4);
    uint32_t *raw = malloc(((size_t)n + 1 + 2 * FENCE) * 4);
    uint32_t *lo = raw, *lf = raw + FENCE, *hi = lf + n + 1;
    int32_t ns = (n + RATE - 1) / RATE, primary;
    const int32_t *rows = NULL;

    if (!bwt || !a || !b || !sa || !samples || !raw)
    {
        printf("FAIL: out of memory (n=%d)\n", n);
        fails++;
        goto done;
    }
    if (with_samples)
    {
        /* libsais returns the primary index in samples[0], then one row per
           chunk; the last row is 0, the sentinel's. */
        if (libsais_bwt_aux(text, bwt, sa, n, 0, NULL, RATE, samples) < 0)
        {
            fail("libsais_bwt_aux", n, with_samples);
            goto done;
        }
        primary = samples[0];
        memmove(samples, samples + 1, (size_t)(ns - 1) * 4);
        samples[ns - 1] = 0;
        rows = samples;
    }
    else
    {
        primary = libsais_bwt(text, bwt, sa, n, 0, NULL);
        if (primary < 0)
        {
            fail("libsais_bwt", n, with_samples);
            goto done;
        }
    }

    fence_set(lo, hi);
    tvct_bwt_inverse(bwt, n, primary, rows, with_samples ? ns : 0, RATE, lf, a);
    if (!fence_intact(lo, hi))
        fail("tvct_bwt_inverse wrote outside the table", n, with_samples);
    memcpy(b, bwt, (size_t)n);
    tvct_bwt_inverse_inplace(b, n, primary, rows, with_samples ? ns : 0, RATE, lf);
    if (!fence_intact(lo, hi))
        fail("tvct_bwt_inverse_inplace wrote outside the table", n, with_samples);
    if (memcmp(a, text, (size_t)n) != 0)
        fail("tvct_bwt_inverse output differs from the text", n, with_samples);
    if (memcmp(b, text, (size_t)n) != 0)
        fail("tvct_bwt_inverse_inplace output differs from the text", n, with_samples);

    /* No table, nothing written: the output keeps what it had. */
    memset(a, 0x5A, (size_t)n);
    tvct_bwt_inverse(bwt, n, primary, rows, with_samples ? ns : 0, RATE, NULL, a);
    {
        int32_t i;
        for (i = 0; i < n; i++)
            if (a[i] != 0x5A)
            {
                fail("tvct_bwt_inverse wrote without a table", n, with_samples);
                break;
            }
    }

    /* A row outside 0..n and a primary index outside 0..n must not take the
       walk outside the table. The output is garbage, the table is not. Below
       the packed-table limit every case runs the whole battery on both entry
       points; the 16 MiB cases take a second per walk, so they run one of
       each, in place (which is the same code as the other entry point there). */
    if (with_samples && ns > 2)
    {
        static const int32_t offsets[] = { INT32_MIN, -1, 0, 1, 8, INT32_MAX };
        const int count = n < (1 << 24) ? (int)(sizeof offsets / sizeof offsets[0]) : 1;
        int k;
        for (k = 0; k < count; k++)
        {
            int32_t bad = (offsets[k] == 0) ? n + 1 : offsets[k];
            int32_t save = samples[ns - 2];
            samples[ns - 2] = bad;
            fence_set(lo, hi);
            if (count > 1)
            {
                tvct_bwt_inverse(bwt, n, primary, rows, ns, RATE, lf, a);
                if (!fence_intact(lo, hi))
                    fail("a bad sample row wrote outside the table", n,
                         with_samples);
            }
            memcpy(b, bwt, (size_t)n);
            tvct_bwt_inverse_inplace(b, n, primary, rows, ns, RATE, lf);
            if (!fence_intact(lo, hi))
                fail("a bad sample row wrote outside the table (in place)",
                     n, with_samples);
            samples[ns - 2] = save;
        }
    }
    {
        const int32_t primaries[] = { -1, n + 1, INT32_MIN, INT32_MAX };
        const int count = n < (1 << 24) ? (int)(sizeof primaries / sizeof primaries[0]) : 1;
        int k;
        for (k = 0; k < count; k++)
        {
            int32_t bad = (count > 1) ? primaries[k] : n + 1;
            fence_set(lo, hi);
            if (count > 1)
            {
                tvct_bwt_inverse(bwt, n, bad, rows, with_samples ? ns : 0,
                                 RATE, lf, a);
                if (!fence_intact(lo, hi))
                    fail("a bad primary index wrote outside the table", n,
                         with_samples);
            }
            memcpy(b, bwt, (size_t)n);
            tvct_bwt_inverse_inplace(b, n, bad, rows, with_samples ? ns : 0,
                                     RATE, lf);
            if (!fence_intact(lo, hi))
                fail("a bad primary index wrote outside the table (in place)",
                     n, with_samples);
        }
    }
    cases++;

done:
    free(bwt);
    free(a);
    free(b);
    free(sa);
    free(samples);
    free(raw);
}

int main(void)
{
    /* Around the chunk size, around 1 MiB, and around the packed-table limit. */
    static const int32_t sizes[] = {
        1, 2, 3, 17, 255, 4095, 4096, 4097, 8191, 8192, 8193, 65537, 300000,
        1 << 20, (1 << 24) - 1, 1 << 24, (1 << 24) + 4097
    };
    /* The 16 MiB cases take a second or two each: one kind of input each. */
    static const int kinds[] = { 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 1,
                                 2, 1 };
    unsigned seed = 7;
    size_t si;

    for (si = 0; si < sizeof sizes / sizeof sizes[0]; si++)
    {
        int32_t n = sizes[si];
        uint8_t *t = malloc((size_t)n);
        int kind;
        if (!t)
        {
            printf("FAIL: out of memory (n=%d)\n", n);
            return 1;
        }
        for (kind = 0; kind < kinds[si]; kind++)
        {
            int32_t i;
            for (i = 0; i < n; i++)
            {
                seed = seed * 1103515245u + 12345u;
                t[i] = kind == 0 ? (uint8_t)(seed >> 16)
                     : kind == 1 ? (uint8_t)('a' + (seed >> 24) % 3)
                                 : (uint8_t)((i / 37) % 5);
            }
            one(t, n, 1);
            one(t, n, 0);
        }
        free(t);
    }
    printf("inverse BWT kernel: %d cases, %d failures\n", cases, fails);
    return fails != 0;
}
