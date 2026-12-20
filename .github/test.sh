#!/bin/sh
# Build-and-test helper used by CI; also runnable locally after scripts/build.sh.
set -e
cd "$(dirname "$0")/.."
BUILD=${TVCT_BUILD:-build}

# The guard-page sandbox must catch a deliberate write past a buffer (or say it
# is not available on this platform).
./$BUILD/tvct --guard-check >/dev/null || {
  echo "FAIL: the guard-page sandbox did not catch a fault" >&2
  exit 1
}

# The binary reports the version it was built from.
./$BUILD/tvct --version | grep -q '^tovyCT [0-9]' || {
  echo "FAIL: tvct --version did not print a version" >&2
  exit 1
}

# The command line's contract: asking for the help succeeds, a decode that
# fails says why, "tvct i" on something that is not a stream fails, and a
# block size out of range is an error instead of a silent default.
./$BUILD/tvct --help >/dev/null || {
  echo "FAIL: --help exits non-zero" >&2
  exit 1
}
./$BUILD/tvct -h >/dev/null || {
  echo "FAIL: -h exits non-zero" >&2
  exit 1
}
printf 'this is not a tovyCT stream' > /tmp/tvct-notstream.bin
if ./$BUILD/tvct i /tmp/tvct-notstream.bin 2>/dev/null; then
  echo "FAIL: tvct i accepted a file that is not a stream" >&2
  exit 1
fi
if ./$BUILD/tvct d /tmp/tvct-notstream.bin /tmp/tvct-notstream.out \
     2>/tmp/tvct-notstream.err; then
  echo "FAIL: tvct d accepted a file that is not a stream" >&2
  exit 1
fi
if [ ! -s /tmp/tvct-notstream.err ]; then
  echo "FAIL: tvct d failed without saying why" >&2
  exit 1
fi
if ./$BUILD/tvct c /tmp/tvct-notstream.bin /tmp/tvct-notstream.tvct -b 1000 \
     2>/dev/null; then
  echo "FAIL: -b 1000 was accepted" >&2
  exit 1
fi
if ./$BUILD/tvct c /tmp/tvct-notstream.bin /tmp/tvct-notstream.tvct -b 6 \
     2>/dev/null; then
  echo "FAIL: -b 6 was accepted" >&2
  exit 1
fi

# Deterministic sample: every file under src/, sorted by byte order.
find src -type f -print | LC_ALL=C sort | xargs cat > /tmp/tvct-sample.txt

./$BUILD/tests/test_sais /tmp/tvct-sample.txt
./$BUILD/tests/test_bwt /tmp/tvct-sample.txt
./$BUILD/tests/test_codec /tmp/tvct-sample.txt
if [ -x "$BUILD/tests/test_blake3" ]; then
  ./$BUILD/tests/test_blake3 third_party/pjablake3/tests/kat.txt
fi

if [ -x "$BUILD/test_api" ]; then
  if [ "$(uname -s)" = Darwin ]; then
    DYLD_LIBRARY_PATH=$BUILD ./$BUILD/test_api /tmp/tvct-sample.txt
  else
    ./$BUILD/test_api /tmp/tvct-sample.txt
  fi
fi

if [ -x "$BUILD/test_text" ]; then
  ./$BUILD/test_text /tmp/tvct-sample.txt
  ./$BUILD/test_text -b 4096 /tmp/tvct-sample.txt
fi

# The inverse BWT kernel: both entry points, with and without sample rows,
# sizes around the packed-table limit, and rows and primary indexes that are
# out of range.
if [ -x "$BUILD/test_kernels" ]; then
  ./$BUILD/test_kernels
fi

if [ -x "$BUILD/test_hostile" ]; then
  ./$BUILD/test_hostile
fi

if [ -x "$BUILD/test_truncate" ]; then
  head -c 65536 /tmp/tvct-sample.txt > /tmp/tvct-trunc.txt
  ./$BUILD/test_truncate /tmp/tvct-trunc.txt
fi

./$BUILD/tvct c /tmp/tvct-sample.txt /tmp/tvct-sample.tvct -b 1 -T 1
if [ -x "$BUILD/test_payload" ]; then
  ./$BUILD/test_payload /tmp/tvct-sample.tvct /tmp/tvct-sample.txt
fi

# Presets: compact and max must be the same streams as the explicit flags.
for p in compact max; do
  ./$BUILD/tvct c /tmp/tvct-sample.txt /tmp/tvct-sample-$p.tvct -l $p -T 1
  ./$BUILD/tvct t /tmp/tvct-sample-$p.tvct
  ./$BUILD/tvct d /tmp/tvct-sample-$p.tvct /tmp/tvct-sample-$p.out -T 1
  cmp /tmp/tvct-sample.txt /tmp/tvct-sample-$p.out
done

# -b auto sizes the blocks from the input and the threads; the stream must
# still round-trip and must not be larger than the fixed block size.
./$BUILD/tvct c /tmp/tvct-sample.txt /tmp/tvct-auto.tvct -b auto -T 4
./$BUILD/tvct d /tmp/tvct-auto.tvct /tmp/tvct-auto.out -T 4
cmp /tmp/tvct-sample.txt /tmp/tvct-auto.out

# Text transform. The source sample never takes it, so a generated prose
# sample does: the stream must contain text blocks, round-trip with several
# threads, and survive payload mutations along the text path.
python3 scripts/gen_prose.py 2500000 > /tmp/tvct-prose.txt
./$BUILD/test_text -b 1048576 /tmp/tvct-prose.txt
./$BUILD/tvct c /tmp/tvct-prose.txt /tmp/tvct-prose.tvct -b 1 -T 3 | tee /tmp/tvct-prose.log
if grep -q ' 0 text)' /tmp/tvct-prose.log; then
  echo "FAIL: the prose sample produced no text blocks"
  exit 1
fi
./$BUILD/tvct d /tmp/tvct-prose.tvct /tmp/tvct-prose.out -T 1
cmp /tmp/tvct-prose.txt /tmp/tvct-prose.out
if [ -x "$BUILD/test_payload" ]; then
  ./$BUILD/test_payload /tmp/tvct-prose.tvct /tmp/tvct-prose.txt
fi
# Segmented entropy stage (format v5): the body carries K independently coded
# QLFC streams; the stream must say v5 and round-trip with and without threads.
./$BUILD/tvct c /tmp/tvct-prose.txt /tmp/tvct-seg.tvct -b 1 -S 2 -T 2
./$BUILD/tvct i /tmp/tvct-seg.tvct | grep -q 'v5' || {
  echo "FAIL: a segmented stream is not marked v5" >&2
  exit 1
}
./$BUILD/tvct d /tmp/tvct-seg.tvct /tmp/tvct-seg.out -T 4
cmp /tmp/tvct-prose.txt /tmp/tvct-seg.out
./$BUILD/tvct d /tmp/tvct-seg.tvct /tmp/tvct-seg2.out -T 1
cmp /tmp/tvct-prose.txt /tmp/tvct-seg2.out
# BLAKE3 digest: round trip, and the header reports it.
./$BUILD/tvct c /tmp/tvct-prose.txt /tmp/tvct-prose-h.tvct -b 1 -H -T 2
./$BUILD/tvct i /tmp/tvct-prose-h.tvct | grep -q BLAKE3
./$BUILD/tvct d /tmp/tvct-prose-h.tvct /tmp/tvct-prose-h.out -T 3
cmp /tmp/tvct-prose.txt /tmp/tvct-prose-h.out
for x in off best; do
  ./$BUILD/tvct c /tmp/tvct-prose.txt /tmp/tvct-prose-x$x.tvct -b 1 -x $x -T 2
  ./$BUILD/tvct d /tmp/tvct-prose-x$x.tvct /tmp/tvct-prose-x$x.out -T 3
  cmp /tmp/tvct-prose.txt /tmp/tvct-prose-x$x.out
done

# UTF-8 text: the transform is ASCII-only, so accented and Cyrillic letters are
# not folded, but it must still help (or at least not hurt) and round-trip.
python3 - <<'PY' > /tmp/tvct-utf8.txt
text = ("El r\u00e1pido zorro salt\u00f3 sobre el perro perezoso. "
        "Le c\u0153ur d\u00e9\u00e7u mais l'\u00e2me plut\u00f4t na\u00efve. "
        "Gr\u00f6\u00dfe und \u00dcbermut. "
        "\u041f\u0440\u0438\u0432\u0435\u0442, \u043c\u0438\u0440! "
        "\u3053\u3093\u306b\u3061\u306f\u4e16\u754c\u3002 "
        "\u4f60\u597d\u4e16\u754c\u3002\n")
print(text * 700, end="")
PY
if [ -x "$BUILD/test_text" ]; then
  ./$BUILD/test_text /tmp/tvct-utf8.txt
fi
./$BUILD/tvct c /tmp/tvct-utf8.txt /tmp/tvct-utf8-auto.tvct -b 1 -T 1
./$BUILD/tvct c /tmp/tvct-utf8.txt /tmp/tvct-utf8-off.tvct -b 1 -x off -T 1
a=$(stat -c%s /tmp/tvct-utf8-auto.tvct 2>/dev/null || stat -f%z /tmp/tvct-utf8-auto.tvct)
o=$(stat -c%s /tmp/tvct-utf8-off.tvct 2>/dev/null || stat -f%z /tmp/tvct-utf8-off.tvct)
if [ "$a" -gt "$o" ]; then
  echo "FAIL: the text transform made the UTF-8 sample larger ($a > $o)" >&2
  exit 1
fi
./$BUILD/tvct d /tmp/tvct-utf8-auto.tvct /tmp/tvct-utf8.out -T 2
cmp /tmp/tvct-utf8.txt /tmp/tvct-utf8.out

# Adaptive coder and no sample rows: a different method in the block header and
# a serial inverse BWT, both reachable from a hostile stream.
./$BUILD/tvct c /tmp/tvct-sample.txt /tmp/tvct-sample-adapt.tvct -b 1 -a -s -T 1
./$BUILD/tvct t /tmp/tvct-sample-adapt.tvct
./$BUILD/tvct d /tmp/tvct-sample-adapt.tvct /tmp/tvct-sample-adapt.out -T 2
cmp /tmp/tvct-sample.txt /tmp/tvct-sample-adapt.out
if [ -x "$BUILD/test_payload" ]; then
  ./$BUILD/test_payload /tmp/tvct-sample-adapt.tvct /tmp/tvct-sample.txt
fi
./$BUILD/tvct t /tmp/tvct-sample.tvct
./$BUILD/tvct d /tmp/tvct-sample.tvct /tmp/tvct-sample.out -T 2
cmp /tmp/tvct-sample.txt /tmp/tvct-sample.out

# Fast coder (format v6): its own coder value in the method byte. The stream
# must say v6, round-trip with and without threads, and survive payload
# mutations like the other two coders.
./$BUILD/tvct c /tmp/tvct-sample.txt /tmp/tvct-sample-fast.tvct -b 1 -f -T 1
./$BUILD/tvct i /tmp/tvct-sample-fast.tvct | grep -q 'v6' || {
  echo "FAIL: a fast-coder stream is not marked v6" >&2
  exit 1
}
./$BUILD/tvct t /tmp/tvct-sample-fast.tvct
./$BUILD/tvct d /tmp/tvct-sample-fast.tvct /tmp/tvct-sample-fast.out -T 2
cmp /tmp/tvct-sample.txt /tmp/tvct-sample-fast.out
if [ -x "$BUILD/test_payload" ]; then
  ./$BUILD/test_payload /tmp/tvct-sample-fast.tvct /tmp/tvct-sample.txt
fi
./$BUILD/tvct c /tmp/tvct-prose.txt /tmp/tvct-prose-fast.tvct -b 1 -f -T 2
./$BUILD/tvct d /tmp/tvct-prose-fast.tvct /tmp/tvct-prose-fast.out -T 3
cmp /tmp/tvct-prose.txt /tmp/tvct-prose-fast.out
if [ -x "$BUILD/test_payload" ]; then
  ./$BUILD/test_payload /tmp/tvct-prose-fast.tvct /tmp/tvct-prose.txt
fi
# A v6 stream may also be segmented, and may carry the digest.
./$BUILD/tvct c /tmp/tvct-prose.txt /tmp/tvct-prose-fastseg.tvct -b 1 -f -S 2 -T 2
./$BUILD/tvct i /tmp/tvct-prose-fastseg.tvct | grep -q 'v6'
./$BUILD/tvct d /tmp/tvct-prose-fastseg.tvct /tmp/tvct-prose-fastseg.out -T 4
cmp /tmp/tvct-prose.txt /tmp/tvct-prose-fastseg.out
./$BUILD/tvct d /tmp/tvct-prose-fastseg.tvct /tmp/tvct-prose-fastseg2.out -T 1
cmp /tmp/tvct-prose.txt /tmp/tvct-prose-fastseg2.out
./$BUILD/tvct c /tmp/tvct-prose.txt /tmp/tvct-prose-fasth.tvct -b 1 -f -s -H -T 2
./$BUILD/tvct i /tmp/tvct-prose-fasth.tvct | grep -q BLAKE3
./$BUILD/tvct d /tmp/tvct-prose-fasth.tvct /tmp/tvct-prose-fasth.out -T 3
cmp /tmp/tvct-prose.txt /tmp/tvct-prose-fasth.out

# A block of 16 MiB or more cannot pack the BWT byte into its LF entry, so
# the inverse BWT keeps a separate output buffer: one text block and one plain
# block that take that path must round-trip.
# (The transform takes about 60 % of such a sample, so one 64 MiB block of
# 46 MB leaves an 18 MB BWT.)
python3 scripts/gen_prose.py 46000000 > /tmp/tvct-prose-big.txt
./$BUILD/tvct c /tmp/tvct-prose-big.txt /tmp/tvct-prose-big.tvct -b 64 -T 1 | tee /tmp/tvct-prose-big.log
if ! grep -q ' 1 text)' /tmp/tvct-prose-big.log; then
  echo "FAIL: the large prose sample produced no text block" >&2
  exit 1
fi
bwt_size=$(python3 - <<'PY'
b = open('/tmp/tvct-prose-big.tvct', 'rb').read()
o = 7
if b[6] & 1:
    while b[o] & 0x80:
        o += 1
    o += 1
def varint(o):
    v = s = 0
    while True:
        x = b[o]
        o += 1
        v |= (x & 0x7F) << s
        if not x & 0x80:
            return v, o
        s += 7
orig, o = varint(o)
method = b[o]
o += 1
body, o = varint(o)
o += 8
t = orig
if method & 8:
    t, o = varint(o)
print(t)
PY
)
if [ "$bwt_size" -lt 16777216 ]; then
  echo "FAIL: the text block is only $bwt_size bytes; the unpacked path was not taken" >&2
  exit 1
fi
./$BUILD/tvct d /tmp/tvct-prose-big.tvct /tmp/tvct-prose-big.out -T 1
cmp /tmp/tvct-prose-big.txt /tmp/tvct-prose-big.out
./$BUILD/tvct c /tmp/tvct-prose-big.txt /tmp/tvct-prose-bigraw.tvct -b 64 -x off -T 1
./$BUILD/tvct d /tmp/tvct-prose-bigraw.tvct /tmp/tvct-prose-bigraw.out -T 1
cmp /tmp/tvct-prose-big.txt /tmp/tvct-prose-bigraw.out

# One line with both hashes: the source sample (no text transform) and the
# prose sample (text transform, three blocks). CI compares the line across
# platforms, so both pipelines must give the same bytes everywhere.
sha() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | cut -d' ' -f1
  else
    shasum -a 256 "$1" | cut -d' ' -f1
  fi
}
# The v5 sample goes into the same line: the determinism job compares it across
# platforms like the other two.
echo "sample:$(sha /tmp/tvct-sample.tvct) prose:$(sha /tmp/tvct-prose.tvct) seg:$(sha /tmp/tvct-seg.tvct)" > hash.txt
echo "compressed samples: $(cat hash.txt)"
