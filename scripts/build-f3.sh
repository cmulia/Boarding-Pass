#!/bin/bash
# Builds universal (arm64 + x86_64) f3write / f3read into <out-dir>/bin, once.
# Re-runs are instant unless the F3 version below changes or the cache is deleted.
#   usage: scripts/build-f3.sh <out-dir>
set -euo pipefail

F3_VER=10.0
F3_SHA=ce54275b7793f97391583ede33c1d87590901d8da20cce604b1f07a029aefc67
ARGP_VER=1.5.0
ARGP_SHA=c29eae929dfebd575c38174f2c8c315766092cec99a8f987569d0cad3c6d64f6
STAMP="f3-$F3_VER argp-$ARGP_VER universal-11.0"

OUT="${1:?usage: build-f3.sh <out-dir>}"
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
if [ -x "$OUT/bin/f3write" ] && [ -x "$OUT/bin/f3read" ] && [ "$(cat "$OUT/stamp" 2>/dev/null)" = "$STAMP" ]; then
  exit 0
fi

# Clean environment: Xcode exports build settings that must not leak into F3's Makefile.
# Work in a space-free temp dir because F3's Makefile can't handle spaces in paths.
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
unset CFLAGS LDFLAGS CPPFLAGS CC ARCHS SDKROOT MACOSX_DEPLOYMENT_TARGET
TMP="$(mktemp -d /tmp/boardingpass-build.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT
CC="clang -arch arm64 -arch x86_64 -mmacosx-version-min=11.0"

fetch() { # url name sha
  local f="$OUT/$2"
  [ -f "$f" ] || curl -fsSL -o "$f" "$1"
  echo "$3  $f" | shasum -a 256 -c - >/dev/null || { echo "error: checksum mismatch for $2" >&2; rm -f "$f"; exit 1; }
  tar xzf "$f" -C "$TMP"
}
echo "Building F3 $F3_VER (universal)…"
fetch "https://github.com/AltraMayor/f3/archive/refs/tags/v$F3_VER.tar.gz" "f3-$F3_VER.tar.gz" "$F3_SHA"
fetch "https://github.com/argp-standalone/argp-standalone/archive/refs/tags/$ARGP_VER.tar.gz" "argp-$ARGP_VER.tar.gz" "$ARGP_SHA"

# argp-standalone has no Makefile we can use without meson; compile it directly.
A="$TMP/argp-standalone-$ARGP_VER"
cat > "$A/config.h" <<'EOF'
#define HAVE_CONFIG_H 1
#define HAVE_UNISTD_H 1
#define HAVE_ALLOCA_H 1
#define HAVE_ASPRINTF 1
#define HAVE_STRNDUP 1
#define HAVE_STRCHRNUL 0
#define HAVE_MEMPCPY 0
#define HAVE_DECL_PROGRAM_INVOCATION_NAME 0
#define HAVE_DECL_PROGRAM_INVOCATION_SHORT_NAME 0
#define HAVE_DECL_FLOCKFILE 1
#define HAVE_DECL_PUTC_UNLOCKED 1
#define HAVE_DECL_FPUTS_UNLOCKED 0
#define HAVE_DECL_FPUTC_UNLOCKED 0
#define HAVE_DECL_FWRITE_UNLOCKED 0
#define HAVE_DECL_CLEARERR_UNLOCKED 0
#define HAVE_DECL_FEOF_UNLOCKED 0
#define HAVE_DECL_FERROR_UNLOCKED 0
#define HAVE_DECL_FFLUSH_UNLOCKED 0
#define HAVE_DECL_FGETS_UNLOCKED 0
#define NORETURN __attribute__ ((__noreturn__))
#define PRINTF_STYLE(f, a) __attribute__ ((__format__ (__printf__, f, a)))
#define UNUSED __attribute__ ((__unused__))
EOF
mkdir -p "$TMP/argp/include" "$TMP/argp/lib" "$TMP/argp-obj"
for f in argp-ba argp-eexst argp-fmtstream argp-help argp-parse argp-pv argp-pvh strchrnul mempcpy; do
  $CC -O2 -DHAVE_CONFIG_H=1 -I"$A" -w -c "$A/$f.c" -o "$TMP/argp-obj/$f.o"
done
libtool -static -no_warning_for_no_symbols -o "$TMP/argp/lib/libargp.a" "$TMP/argp-obj/"*.o
cp "$A/argp.h" "$TMP/argp/include/"

make -s -C "$TMP/f3-$F3_VER" build/f3write build/f3read OS=Darwin ARGP="$TMP/argp" \
  CC="$CC" CFLAGS="-std=c17 -O2 -Wall -I$TMP/argp/include"

mkdir -p "$OUT/bin"
for t in f3write f3read; do
  install -m 755 "$TMP/f3-$F3_VER/build/$t" "$OUT/bin/$t"
  strip -x "$OUT/bin/$t"
done
cp "$TMP/f3-$F3_VER/LICENSE" "$OUT/F3-LICENSE.txt"
echo "$STAMP" > "$OUT/stamp"
echo "F3 tools ready in $OUT/bin"
