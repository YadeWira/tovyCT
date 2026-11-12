# Studies for v5: speed

The goal is not to win on ratio: it is to sit within a point of the best BWT
compressors while decoding several times faster than the context-mixing ones.
Every measurement here is read against that: a change that trades decode speed
for the last tenth of a point is not interesting unless it buys parallelism.

Format v4 is frozen, so anything that changes the compressed bytes needs a v5.
This document records what was measured while looking for speed **without**
paying ratio, and separates what is free (identical bytes, shipped in v4) from
what would need the new format.

## Method

- **Profiles** with `perf record` on an `-O3 -g` build (`scripts/build.sh
  --profile`), single thread, 16 MiB of the 85 MiB text corpus.
- **A/B runs** alternate the two binaries on the same input and report the best
  of seven wall-clock runs. On this machine, shared with other work, the noise
  floor between two identical builds measured 1.5-2 %, so anything below that is
  not a result.
- **Byte identity** for every change that claims not to touch the format: `cmp`
  of the compressed file against the previous build, plus the whole test suite,
  which hashes two samples.

## Where the time goes

85 MiB text corpus, one thread:

| stage | compress | decompress |
|---|---|---|
| suffix array (libsais) | 41 % | — |
| QLFC encode / decode | 24 % | 52-61 % |
| inverse BWT | — | 18-24 % |
| text transform | 12 % | 5 % |
| CRC-32C | 7 % | 0 % -> 12 % before the hardware change |
| guard copies and page faults | — | 5-8 % |

Compression is suffix-array bound; decompression is the entropy decoder. Any
serious decode speedup has to come from QLFC or from doing less work around it.

## Free wins (identical bytes, shipped in v4)

| change | effect | where |
|---|---|---|
| hardware CRC-32C (SSE4.2 / AArch64 `crc32cd`, slicing-by-8 fallback) | compress +8 %, decode +13 % | `src/c/tvct_crc.c` |
| QLFC decoder compiled for AVX and picked at run time | decode +4 % (the stage itself: 35 -> 43 MB/s) | `scripts/build.sh`, `coder.cpp` |
| guard-page scratch reused across blocks instead of mapped per block | decode +2 % | `tvct.codec.pas` |

End to end, against the 1.0.0 binary:

| corpus | metric | 1.0.0 | now |
|---|---|---|---|
| 85 MiB, T1 | compress | 16.4 MB/s | 18.0 MB/s |
| 85 MiB, T1 | decompress | 30.0 MB/s | 31.5 MB/s |
| 16 MiB, T1 | compress | 1092 ms | 1029 ms |
| 16 MiB, T1 | decompress | 647 ms | 604 ms |
| 16 MiB, T8 | decompress | 32.5 MB/s | 39.0 MB/s |

The AVX decoder is the interesting one: libbsc ships per-ISA QLFC decoders, but
its build compiles a single translation unit, so only the SSE2 one is ever
built and the rest is dead source. Compiling the same file again with `-mavx`
and renaming its symbols lets both live in one binary; the bounded entry picks
the fast one when CPUID says AVX. Every variant decodes the same stream, so the
format and the compressed bytes are untouched.

## Measured and rejected

Each of these was implemented, measured and reverted:

- **Fusing the LF packing into the build loop.** The separate pass
  `lf[i] |= bwt[i] << 24` is auto-vectorised; folding it into the (scalar) build
  loop made the inverse BWT 139 -> 100 MB/s at 4 MiB and 71 -> 46 MB/s at
  16 MiB.
- **More chains in the inverse BWT.** 4, 8, 16, 24 and 32 chains measured 37,
  67, 53, 53 and 49 MB/s: eight is the best, and more only spill registers.
- **Transparent huge pages for the 32 MiB LF table.** 101 vs 103 MB/s: TLB
  misses were not the bottleneck.
- **Dropping the `bp` copy** by reading the BWT through an index adjustment
  (saves 8 MiB and a copy per block). Kernel-neutral, end to end slightly worse,
  so the copy stays.
- **libsais's inverse BWT.** `libsais_unbwt_aux` measured 99 MB/s against 72 for
  this project's kernel on the same 8 MiB block with the same sample rows
  (+37 %), but wiring it in moved the end-to-end decode by less than 2 % — the
  inverse BWT is a fifth of decode — and `tests/test_payload.c` crashed inside
  it on mutated streams: it trusts that the BWT and the sample rows form a valid
  transform, and this project's kernel does not. It stays out. A v5 could take
  it only with the guard pages always on for the library, which changes the API
  contract.
- **AVX2 encoder.** Built the same way as the AVX decoder (a second copy of the
  unit compiled with `-mavx2 -mfma`, symbols renamed, dispatched by CPUID) and
  measured end to end: 13.2 -> 13.3 MB/s compressing the 85 MiB corpus (-l
  fast), and 9.2 -> 8.6 MB/s with `-l max`, which is *slower*. The bytes are
  identical, so the encoder is correct, but it gains nothing: the stage was
  measured at 41 -> 44 MB/s in isolation earlier, and end to end that is inside
  the noise because compression is suffix-array bound. Reverted, together with
  the switch to `-mavx2` for the shared unit, which cost 1 % of decode.

## An external benchmark: enwik8

The Large Text Compression Benchmark (Matt Mahoney) is the usual reference for
text compressors. enwik8 (100,000,000 bytes) measured here, same machine, one
thread, against the bsc 3.4.0 CLI with its default LZP:

| setting | ratio | compress | decompress |
|---|---|---|---|
| tovyCT `fast` (8 MiB blocks) | 23.76 % | 15.4 MB/s | 28.8 MB/s |
| bsc `-b8 -e1` | 23.77 % | 20.5 MB/s | — |
| tovyCT `compact` (16 MiB) | 22.91 % | 14.6 MB/s | 24.5 MB/s |
| bsc `-b16 -e1` | 22.92 % | — | — |
| tovyCT `max` (16 MiB) | 22.65 % | 9.5 MB/s | 9.1 MB/s |
| bsc `-b16 -e2` | 22.75 % | 12.1 MB/s | — |
| tovyCT `max -b 64` | 21.38 % | 8.7 MB/s | 7.1 MB/s |
| bsc `-b64 -e2` | 21.48 % | 10.4 MB/s | — |
| tovyCT `max`, one 95 MiB block | 20.70 % | 8.3 MB/s | 6.4 MB/s |
| bsc `-b100 -e2`, one block | 20.80 % | — | — |

At the same block size tovyCT is 0.01 to 0.10 points smaller than bsc on this
corpus, which is the text transform paying for its dictionary; bsc is faster per
thread but its CLI does not use the other cores. For reference, the benchmark
table lists bsc-m03 at 20.29 %, bzip3 at 20.75 % and bsc 3.25 at 20.79 % on the
same file (other hardware), and our bsc 3.4.0 run reproduces their 20.79-20.80 %
exactly, so the measurement is comparable.

The block size is the cheapest lever left and it is a v5 decision: one 95 MiB
block buys **0.68 points** over 64 MiB blocks but decodes four times slower
(6.4 against 28.8 MB/s). The cost is memory, not the table layout: packing the
row and the byte into one entry is worth +45 % at 8 MiB (108 against 74 MB/s),
but a prototype with a 40-bit entry for blocks above 16 MiB measured no gain
(59 against 60 MB/s), because the 80 MiB LF table is already DRAM-bound and the
second load was mostly served by the same misses. Raising the block limit is
only worth it for archives that care about the last 0.7 points and not about
decode speed.

## What v5 would buy

### Segmented QLFC

The coder is serial: each symbol depends on the previous range and model state.
Splitting a block's BWT output into K independent streams costs very little
ratio, because QLFC adapts within a few hundred KiB. An 8 MiB block, static
coder:

| streams | static coder | adaptive coder |
|---|---|---|
| 1 (today) | 22.5011 % | 22.3538 % |
| 2 | 22.5438 % | 22.3840 % |
| 4 | 22.5389 % | 22.3804 % |
| 8 | 22.6100 % | 22.4310 % |

Two streams cost **0.04 points**. Decoding each stream on its own thread, on
one socket with eight cores available:

| streams / threads | static | adaptive |
|---|---|---|
| 1 / 1 | 22.5011 %, 35 MB/s | 22.3538 %, 15 MB/s |
| 2 / 2 | 22.5438 %, 62 MB/s | 22.3840 %, 26 MB/s |
| 4 / 4 | 22.5389 %, 89 MB/s | 22.3804 %, 37 MB/s |

That is 1.8x with two streams and 2.5x with four, on the entropy stage, for
0.04 points. Against `-b auto`, which reaches the same thread count by cutting
the blocks, segmentation is much cheaper: 0.04 points instead of 1.1.

**Implemented as format v5 (`-S K`)**. The decoder gives each block its share
of the thread budget (remainder included: three blocks on eight threads get
3/3/2) and the segment workers pull streams from a shared index, so a block
with four segments and three threads still uses all three. Measured on a single
16 MiB block at `-T 8`:

| streams | ratio | decode T1 | decode T8 |
|---|---|---|---|
| 1 (v4) | 19.5253 % | 26.3 MB/s | 25.7 MB/s |
| 2 | 19.5545 % (+0.03) | 24.2 MB/s | 29.3 MB/s (+14 %) |
| 4 | 19.5857 % (+0.06) | 25.5 MB/s | 34.3 MB/s (+33 %) |
| 8 | 19.6217 % (+0.10) | 24.0 MB/s | 37.5 MB/s (+46 %) |

On the 85 MiB corpus (11 blocks) at `-T 8` the same option gives 85.3 MB/s
without segments, 110.7 with two (+30 %) and 114.2 with four (+34 %), for 0.04
and 0.06 points. At one thread the segments decode one after another and cost
about 2 % (the model warm-up per stream), so the option is worth it when there
are cores to spare.

A segmented stream says v5 in the version byte; the reader takes both, and the
blocks are otherwise identical.

### Two-way interleaving: measured, and not worth it

The other reason to segment was instruction-level parallelism: interleave two
streams in one thread so one stream's stalls are covered by the other. Before
writing a decoder that can be stepped, the ceiling was measured two ways:

- **Top-down slots** (`perf stat --topdown`) for the QLFC decode: 56.9 %
  retiring, 17.5 % bad speculation, 17.9 % backend bound, 7.7 % frontend bound.
  Only the backend part is latency that another stream could fill, so the best
  case is about 20 % on the stage.
- **Two decoders on one physical core.** Decoding K streams on the two
  hyperthreads of one core measures the same effect without a rewrite: 40 MB/s
  for one stream, 46 MB/s for two or four (+12-15 %). One thread with K streams
  stays at 41-42 MB/s, as it must.

So interleaving buys at most 12-15 % of the entropy stage, which is 60 % of
decode: 7-9 % end to end, for a rewrite of the 300-line decoder state machine.
The branch mispredictions that dominate the wasted slots (17.5 %) would not go
away: a misprediction flushes both streams. **Not pursued.**

### Block size that follows the input (implemented as `-b auto`)

The 85 MiB corpus does not care, but a 16 MiB file at `-T 8` only has two
blocks:

| block | blocks | ratio | decode T1 | decode T8 |
|---|---|---|---|---|
| 8 MiB (today) | 2 | 19.72 % | 27.8 MB/s | 38.2 MB/s |
| 4 MiB | 4 | 20.22 % | 30.3 MB/s | 75.9 MB/s |
| 2 MiB | 8 | 20.82 % | 30.1 MB/s | 75.9 MB/s |
| 1 MiB | 16 | 21.78 % | 29.9 MB/s | 75.6 MB/s |

Doubling throughput costs 0.5 points at 4 MiB. That is now the `-b auto` flag:
it sizes the block as `min(preset, input / threads)` with a 1 MiB floor, so
every worker gets a block. It needs **no format change** — the block size
already travels in the header — and it is opt-in because it trades ratio for
speed.

Measured on a 16 MiB input at `-T 8`:

| | ratio | compress | decompress |
|---|---|---|---|
| default (8 MiB blocks, 2 blocks) | 19.72 % | 27.2 MB/s | 38.7-51 MB/s |
| `-b auto` (2 MiB blocks, 8 blocks) | 20.82 % | 75.6 MB/s | 72.6-75.2 MB/s |

On the 85 MiB corpus at `-T 8` the cap keeps 8 MiB blocks, so the output is
byte-identical and the speed is unchanged.

### 32 MiB blocks and the 24-bit packing

The inverse BWT packs the LF row and the BWT byte into one 32-bit entry only
while `n < 2^24`. A 32 MiB block (what `max` uses when the input fits in one)
falls back to two arrays and two dependent loads per step: 16 MiB decodes at
66 MB/s against ~100 MB/s for 8 MiB. If large blocks stay, v5 should carry a
40-bit packed entry (or a second byte array laid out to be prefetched).

### What is not recommended

Replacing QLFC. The measured context-mixing coder reached 17.23 % at 8 MiB, and
`max` already reaches 16.84 % at 16 MiB; a faster coder that is also smaller
than QLFC is the one thing this project has not found.

## Next steps

1. ~~Prototype two-way interleaved QLFC decode~~: the ceiling is 12-15 % of the
   stage, measured with SMT and top-down counters, so it does not pay.
2. Measure the whole preset table with `-b auto` and decide whether the speed
   preset should default to it.
3. Only then decide whether v5 needs new syntax at all, or whether v4 keeps
   gaining speed without moving a byte.
