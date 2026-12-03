/* scripts/sw_baseline.c - M10 step 5: software reference for the PPA comparison.
 *
 * The same 32x32x32 int8 matmul (int32 accumulate) with the SAME operand pattern as
 * tb/workload_tb.sv, in plain scalar C on one CPU thread. Two loop orders:
 *   ijk : textbook dot products (B is read down a column)
 *   ikj : row-friendly order (B is read along a row)
 * Timing: one batch = enough matmuls to last about 50 ms; the reported time is the
 * fastest of 9 batches (least disturbed by other work on the machine).
 * The program fails if the two variants give different results. The printed checksum
 * (sum of (i*N+j+1)*C[i][j]) is 113410048 for the default 32x32x32; it matches an
 * independent Python model of the same operand pattern.
 *
 * Build and run (repo root):
 *   cc -O2 -o sim/sw_baseline scripts/sw_baseline.c && ./sim/sw_baseline results/ppa_sw.csv
 * Output file columns: variant,ns_per_matmul,macs_per_second,checksum
 * Limits: this is a CPU at GHz clocks with its own caches and (maybe) auto-vectorised
 * code, so it is a context number, not a like-for-like competitor of a 100 MHz FPGA
 * core; no power or area is compared. The result moves with load, thermals and compiler.
 */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

#ifndef DIM
#define DIM 32
#endif
#define M DIM
#define N DIM
#define K DIM

static int8_t A[M][K], B[K][N];
static int32_t C[M][N];

static int fit(int x) { return (x % 256) - 128; } /* same as workload_tb.sv, DATA_WIDTH 8 */

static void init(void)
{
    for (int i = 0; i < M; i++)
        for (int k = 0; k < K; k++)
            A[i][k] = (int8_t)fit(i * 37 + k * 91 + 13 * i * k + 7);
    for (int k = 0; k < K; k++)
        for (int j = 0; j < N; j++)
            B[k][j] = (int8_t)fit(k * 53 + j * 29 + 11 * k * j + 3);
}

static void mm_ijk(void)
{
    for (int i = 0; i < M; i++)
        for (int j = 0; j < N; j++)
        {
            int32_t s = 0;
            for (int k = 0; k < K; k++)
                s += (int32_t)A[i][k] * B[k][j];
            C[i][j] = s;
        }
}

static void mm_ikj(void)
{
    for (int i = 0; i < M; i++)
    {
        for (int j = 0; j < N; j++)
            C[i][j] = 0;
        for (int k = 0; k < K; k++)
        {
            int32_t a = A[i][k];
            for (int j = 0; j < N; j++)
                C[i][j] += a * B[k][j];
        }
    }
}

static int64_t checksum(void)
{
    int64_t s = 0;
    for (int i = 0; i < M; i++)
        for (int j = 0; j < N; j++)
            s += (int64_t)(i * N + j + 1) * C[i][j];
    return s;
}

static double now_ns(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec * 1e9 + t.tv_nsec;
}

/* fastest of 9 batches, in ns per matmul */
static double bench(void (*f)(void), int64_t *sum)
{
    long reps = 1;
    for (;;)
    { /* grow the batch to about 50 ms */
        double t0 = now_ns();
        for (long r = 0; r < reps; r++)
        {
            f();
            __asm__ volatile("" ::: "memory");
        }
        if (now_ns() - t0 > 50e6)
            break;
        reps *= 2;
    }
    double best = 1e30;
    for (int b = 0; b < 9; b++)
    {
        double t0 = now_ns();
        for (long r = 0; r < reps; r++)
        {
            f();
            __asm__ volatile("" ::: "memory");
        }
        double ns = (now_ns() - t0) / reps;
        if (ns < best)
            best = ns;
    }
    *sum = checksum();
    return best;
}

int main(int argc, char **argv)
{
    const char *out = (argc > 1) ? argv[1] : "results/ppa_sw.csv";
    init();
    int64_t s1, s2;
    double t1 = bench(mm_ijk, &s1);
    double t2 = bench(mm_ikj, &s2);
    if (s1 != s2)
    {
        fprintf(stderr, "sw_baseline: checksum mismatch %lld vs %lld\n", (long long)s1, (long long)s2);
        return 1;
    }
    FILE *f = fopen(out, "w");
    if (!f)
    {
        perror(out);
        return 1;
    }
    double macs = (double)M * N * K;
    fprintf(f, "variant,ns_per_matmul,macs_per_second,checksum\n");
    fprintf(f, "ijk,%.0f,%.4g,%lld\n", t1, macs / (t1 * 1e-9), (long long)s1);
    fprintf(f, "ikj,%.0f,%.4g,%lld\n", t2, macs / (t2 * 1e-9), (long long)s2);
    fclose(f);
    printf("%dx%dx%d int8 matmul, one thread, plain C\n", M, N, K);
    printf("ijk: %8.0f ns per matmul  %.3g MAC/s\n", t1, macs / (t1 * 1e-9));
    printf("ikj: %8.0f ns per matmul  %.3g MAC/s\n", t2, macs / (t2 * 1e-9));
    printf("checksum %lld\nSaved: %s\n", (long long)s1, out);
    return 0;
}