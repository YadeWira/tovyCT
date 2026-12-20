# Changelog

## 1.2.0 — 2026-12-20

- **The command line no longer fails quietly.** `tvct d` on a file that is
  not a stream, or on a corrupt one, said nothing and exited 1; it now says
  which of the two it is. `tvct i` on a file that is not a stream printed the
  error and exited 0. `tvct -h` and `tvct --help` showed the help and exited
  1. `-b` took anything (1000, 6, 0, "abc") and fell back to 8 MiB in
  silence; it now takes 1, 2, 4, 8, 16, 32 or 64 (MiB), or auto, and rejects
  the rest with a message. Found by testillo on the release candidate.
- **Format v6: the fast QLFC coder** (`-f`, coder `3` in the method byte).
  libbsc's third coder, one predictor per bit instead of the static coder's
  three, which tovyCT did not use. On the 85 MB text corpus it costs 0.35
  points of ratio (17.35 -> 17.70 %) and decodes 1.35-1.6x faster end to end
  at one thread and 1.15-1.3x at eight (the entropy stage alone goes from 49
  to 87 MB/s); it compresses about 14 % faster too. It is opt-in and has its
  own version
  byte: v4 is frozen, so coder 3 is accepted only in a v6 stream, a v6 stream
  may be segmented like a v5 one, and readers older than this refuse it. The
  fuzzer has a third target for its decoder (`fuzz_qlfc_fast`).
- **The decoder holds less.** The body is read straight into the guarded
  payload buffer, the inverse BWT writes straight into the output buffer (over
  the BWT bytes when the LF table is packed, so a text block under 16 MiB needs
  no text buffer), and the LF table is a guarded buffer the caller hands to the
  kernel instead of a `malloc` per block. `tvct t` decodes into a sink that
  counts bytes instead of a memory stream. Peak memory decoding the 85 MB
  corpus: 107.5 -> 58 MB at one thread, 443 -> 345 MB at eight, 506 -> 466 MB
  at eight with 32 MiB blocks, and 230 -> 58 MB for `tvct t`. Decoding is not
  slower: 26.4 -> 27.1 MB/s at one thread and 89.2 -> 90.8 at eight (medians
  of interleaved runs on a busy machine; 29.8 -> 33.5 on a quiet one).
- **`tests/test_kernels.c`**: the inverse BWT kernel on real BWTs, both entry
  points, with and without sample rows, at sizes around the chunk size and
  around the 16 MiB packed-table limit, and with rows and primary indexes out
  of range (the table is fenced with canaries). It replaces an ad-hoc test
  that lived outside the repository.
- **Fixed: a crafted sample row.** The check that every sample row is in range
  read the same element for every row, so a stream built on purpose with a bad
  row and a matching body CRC got past it and the inverse BWT indexed its LF
  table out of bounds: a decode error with the guard pages on, a crash through
  the C API with them off. Every row is checked now, the kernel clamps a row
  that is out of range as well, and `tests/test_hostile.c` has the stream that
  used to get through.
- `scripts/gen_prose.py` builds its 46 MB sample in 4 s instead of minutes
  (precomputed cumulative weights, the same bytes).

- An AVX2 copy of the QLFC *encoder* was built and measured: byte-identical
  output, 13.2 -> 13.3 MB/s on the 85 MiB corpus with `-l fast` and slower with
  `-l max`, so it stays out (the encoder is suffix-array bound). The decoder
  keeps its AVX copy, which does pay.

- **Decoding uses the whole thread budget.** The batch now shares the remainder
  of `-T` (three blocks on eight threads get 3/3/2 instead of 2/2/2) and, inside
  a block, the segment workers pull the next stream from a shared index instead
  of owning a fixed slice. With segmented streams this shows up end to end on
  the 85 MiB corpus: 85.3 MB/s without segments, 110.7 with two (+30 %) and
  114.2 with four (+34 %), for 0.04 and 0.06 points of ratio, at eight threads
  instead of the sixteen the old per-block fan-out used.
- **`tvct_compress3`**: the C API can produce v5 streams now. It is
  `tvct_compress2` plus a `segments` argument (2..8; out-of-range values are
  clamped), and `tvct_compress2` keeps the v4 layout. `tvct_set_guard` was
  declared in the header but missing from the library's export list, so
  embedders could not link it; it is exported now.

## 1.1.0 — 2026-10-28

Faster on both sides with the compressed bytes unchanged, plus an optional
format extension for decoding on more threads.

- **Format v5: segmented entropy payloads** (`-S K`, K = 2..8). A block may now
  carry K independently coded QLFC streams over its BWT output, so the entropy
  stage decodes on several threads even when there are fewer blocks than
  threads. Cost measured on a 16 MiB block: +0.03 points of ratio with two
  streams, +0.10 with eight; decode at `-T 8` went from 25.7 to 37.5 MB/s
  (+46 %). Streams without the flag are v4 and unchanged, and the reader takes
  both versions.

- **Faster decoding and compression, same bytes.** CRC-32C now uses the
  hardware instruction (SSE4.2, AArch64 `crc32cd`) with a slicing-by-8 fallback:
  compress +8 %, decode +13 %. The QLFC decoder is also built for AVX and picked
  at run time (decode +4 %; the stage itself +23 %), and the decode scratch
  keeps its guard pages across blocks instead of mapping them per block
  (+2 %). End to end on the 85 MiB corpus: 16.4 -> 18.0 MB/s compress,
  30.0 -> 31.5 MB/s decode, with the compressed bytes unchanged.
- `-b auto` sizes the blocks from the input length and the thread count
  (`min(preset, input / threads)`, 1 MiB floor) so every worker has one: on a
  16 MiB input at `-T 8` it is 2.8x faster to compress and 1.8x faster to
  decompress for 1.1 points of ratio. Opt-in; larger inputs are unaffected.
- `scripts/build.sh --profile` builds with `-O3 -g` for `perf` and callgrind.
- [`docs/V5-STUDY.md`](docs/V5-STUDY.md): the profiling data behind the above,
  the optimisations that measured worse and were reverted, and what a v5 could
  carry (segmented QLFC, block size that follows the input).
- enwik8 measured against the bsc 3.4.0 CLI at the same block size: 0.01 to
  0.10 points smaller (23.76 against 23.77 % at 8 MiB, 22.65 against 22.75 % at
  16 MiB, 21.38 against 21.48 % at 64 MiB).

## 1.0.0 — 2026-10-28

The format is frozen: any 1.0 build decodes any 1.0 stream, on any of the six
targets, and the compressed bytes are identical across them.

- **Guard-page sandbox on the decode path.** The compressed payload and every
  output buffer end at a `PROT_NONE` page and the QLFC, inverse BWT and text
  stages run inside `tvct_guard_run()`: a read or write past a buffer is a failed
  block, not corruption. Per thread, 2-4 % of decode speed, no effect on the
  encoded bytes. The CLI turns it on and takes `--no-guard`; the C API exposes
  `tvct_set_guard()` and leaves the default to the host. Windows has no
  implementation and says so. `tvct --guard-check` proves the mechanism and CI
  runs it on every platform.
- **Ratio closed against libbsc 3.4.0**: tovyCT is smaller than bsc's coder at
  8 and 16 MB (17.35/17.10 % against 17.36/17.11 % without preprocessing) and
  within 0.03-0.05 points of the full bsc CLI, which spends an LZP stage for it;
  16.84 % against bsc's 16.90 % in the adaptive mode. The measurements are in
  `docs/DESIGN.md`; the LZP stage stays out by decision.
- **A UTF-8 dictionary extension was measured and rejected**: it made Russian
  0.55 points larger and most Latin books slightly worse, because the BWT already
  models those words. The ASCII-only transform that ships is the measured best.
- Documentation marked stable: `docs/FORMAT.md` is the frozen v4 layout.

## 0.2.2 — 2026-10-28

- `tvct --version` (and `-V`) prints the release version; the CLI and
  `tvct_version()` in the C API now read one constant in `src/tvct.version.pas`.
- The Linux x86 release binary is stripped, like the 64-bit one (the extracted
  32-bit compiler does not read `fpc.cfg`, so it was not stripped by default).

## 0.2.1 — 2026-10-28

- **Linux x86 (i386)** target, CI and release package; the compressed bytes are
  identical to the 64-bit build.
- CI now builds and tests six targets (Linux x86-64/x86/AArch64, macOS AArch64,
  Windows x86-64/x86) and compares the compressed hashes across all of them.
- A `--checked` build with Pascal range and overflow checks runs the whole test
  suite in CI.
- UTF-8 text was measured (Latin/Cyrillic books gain 0.1 to 1.4 %, CJK skips the
  transform) and is covered by a regression test.


## 0.2.0 — 2026-10-28

First tagged release; the format is still experimental.

- **Format v4.** Varint stream and block headers (a 100-byte file becomes 115
  bytes, an empty one 8), a method byte that carries the coder and the sample
  and text flags, a CRC-32C over the whole compressed body, and a block CRC
  seeded with the block index so a swapped or duplicated block fails.
- **Text transform.** Before the BWT, capitals are folded into CAP/UPPER flags
  and frequent words are replaced by one- or two-byte codes taken from bytes the
  block does not use. `-x off|auto|best`; it gains 1.7 % on English prose,
  0.2 % on source and 0.6 % on the 85 MB text corpus, and no file of the
  111-file mixed sample grows.
- **Optional BLAKE3-128 digest** (`-H`) of the whole input at the end of the
  stream, checked on decompression. The per-block CRC remains the corruption
  check; the digest adds cryptographic strength for archiving.
- **Presets** `-l fast|compact|max`: 17.35 / 17.10 / 16.84 % on the 85 MB text
  corpus, 57 / 50 / 37 MB/s compressing with eight threads.
- **libbsc 3.4.0** vendored instead of 3.3.12, with every local hardening patch
  ported: bounded input and output in the entropy coder, validated block table,
  rank and run-width checks, overflow-safe run writes, 64-bit mixer arithmetic
  and byte-based input. The encoder writes the same bytes as 3.3.12 on the
  measured corpora.
- **API 0.2**: `tvct_compress2` exposes the text transform and the digest;
  `tvct_compress` and `tvct_compress_ex` keep their behaviour.
- **Tests**: the text transform, its coverage fuzzer, v4 hostile headers,
  payload mutations, truncations and flips, the BLAKE3 known-answer test, and a
  generated prose sample in CI so the transform is on the tested path.
- **Windows** x86 and x64 are cross-built and validated in Windows 7 and 10
  virtual machines; Linux x86-64/AArch64 and macOS AArch64 run in CI, with
  byte-identical output checked by the determinism job.

Known limitations: the format may still change before 1.0; the text transform
is ASCII-only; the ratio mode ties libbsc's BWT + adaptive coder; there are no
release builds for macOS x86-64 or ARMv7 (the latter was dropped by decision).
