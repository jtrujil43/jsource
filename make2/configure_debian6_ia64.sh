#!/bin/sh
set -e
#
# Configure and build J for Debian 6.0.10 (Squeeze) on Intel Itanium (ia64)
#
# Itanium (ia64) is a distinct architecture from x86/x86_64.
# This script disables all x86/ARM SIMD paths (SSE, AVX, AES-NI, NEON)
# and all platform-specific assembly, since none of it applies to ia64.
#
# Debian 6 ships GCC 4.4 by default, so we use -std=gnu99 and
# -DC_NOMULTINTRINSIC (GCC <5 lacks the required builtins).
#
# Usage:
#   chmod +x configure_debian6_ia64.sh
#   ./configure_debian6_ia64.sh          # build libj.so, jconsole, tsdll
#   ./configure_debian6_ia64.sh clean    # remove object files
#   ./configure_debian6_ia64.sh libj     # build only libj.so
#   ./configure_debian6_ia64.sh jconsole # build only jconsole
#

cd "$(dirname "$0")"
echo "=== J build configurator for Debian 6.0.10 / ia64 (Itanium) ==="
echo "entering $(pwd)"

# ── Platform identifiers ────────────────────────────────────────────
jplatform="linux"
j64x="j64"
jplatform64="${jplatform}/${j64x}"
echo "jplatform64=$jplatform64  (ia64 Itanium)"

# ── Parallel jobs: 2 Itanium processors ─────────────────────────────
NPROC=2
export MAKEFLAGS="-j${NPROC}"
echo "MAKEFLAGS=$MAKEFLAGS"

# ── Compiler selection ──────────────────────────────────────────────
CC="${CC:-gcc}"
CXX="${CXX:-g++}"
AR="${AR:-ar}"
echo "CC=$CC"
echo "$($CC --version 2>&1 | head -n1)"

GNUC_MAJOR=$(echo __GNUC__ | $CC -E -x c - 2>/dev/null | tail -n 1)
GNUC_MINOR=$(echo __GNUC_MINOR__ | $CC -E -x c - 2>/dev/null | tail -n 1)
echo "GCC version detected: ${GNUC_MAJOR}.${GNUC_MINOR}"

# ── Optimisation / debug ────────────────────────────────────────────
case "${_DEBUG}" in
  3) OPTLEVEL=" -O2 -g " ; DEBUG=1 ;;
  2) OPTLEVEL=" -O0 -ggdb -DOPTMO0 " ; DEBUG=1 ;;
  1) OPTLEVEL=" -O2 -g " ; DEBUG=1 ;;
  *) OPTLEVEL=" -O2 "    ; DEBUG=0 ;;
esac

# ── Common CFLAGS ───────────────────────────────────────────────────
# ia64-safe: no -m32/-m64 (ia64 gcc doesn't use x86 multilib flags),
# no SSE/AVX/NEON flags — those are x86/ARM only.
common=" -fPIC ${OPTLEVEL} \
 -fvisibility=hidden \
 -fno-strict-aliasing \
 -fwrapv \
 -fno-stack-protector \
 -ffp-contract=off \
 -Werror -Wextra -Wno-unknown-warning-option \
 -Wno-attributes \
 -Wno-cast-function-type \
 -Wno-clobbered \
 -Wno-empty-body \
 -Wno-implicit-fallthrough \
 -Wno-missing-field-initializers \
 -Wno-overflow \
 -Wno-parentheses \
 -Wno-pointer-sign \
 -Wno-pointer-to-int-cast \
 -Wno-sign-compare \
 -Wno-type-limits \
 -Wno-uninitialized \
 -Wno-unused-parameter \
 -Wno-unused-value "

# GCC 4.x (Debian 6 default): use C99 and disable builtins that need GCC ≥5
if [ "${GNUC_MAJOR}" -lt 5 ] 2>/dev/null; then
  common="${common} -std=gnu99 -DC_NOMULTINTRINSIC"
  echo "NOTE: GCC <5 detected — using -std=gnu99 -DC_NOMULTINTRINSIC"
else
  common="${common} -std=gnu17"
fi

if [ "${DEBUG}" -eq 1 ]; then
  common="${common} -DDEBUG"
fi

# ── ia64-specific feature toggles ──────────────────────────────────
# No AVX/SSE emulation on ia64
common="${common} -DEMU_AVX2=0"

# Threading (PYXES) — pthreads works on ia64
USE_PYXES="${USE_PYXES:-1}"
if [ "${USE_PYXES}" -eq 1 ]; then
  common="${common} -DPYXES=1"
  LDTHREAD=" -pthread "
else
  common="${common} -DPYXES=0"
  LDTHREAD=""
fi

# NORMAH8 — not needed for 64-bit
common="${common} -DNORMAH8=0"

# No SLEEF (requires x86 SSE or ARM NEON)
common="${common} -DSLEEF=0 -DSLEEFQUAD=0"

# No OpenMP by default (Debian 6 GCC 4.4 OpenMP support is limited)
USE_OPENMP="${USE_OPENMP:-0}"
if [ "${USE_OPENMP}" -eq 1 ]; then
  common="${common} -fopenmp"
  LDOPENMP=" -fopenmp "
else
  LDOPENMP=""
fi

# GMP headers
if [ "${USE_GMP_H:-1}" -eq 1 ]; then
  common="${common} -I../../../../mpir/include"
fi

# No SHA assembly for ia64 (all asm is x86/ARM)
NO_SHA_ASM=1
common="${common} -DNO_SHA_ASM"

# Optional audit/assert flags
[ -n "${_MEMAUDIT}" ]   && common="${common} -DMEMAUDIT=${_MEMAUDIT}"
[ -n "${_ASSERT}" ]     && common="${common} -D_ASSERT"
[ -n "${_ASSERT2}" ]    && common="${common} -D_ASSERT2"
[ -n "${_NAN}" ]        && common="${common} -D_NAN"
[ -n "${_NAMETRACK}" ]  && common="${common} -DNAMETRACK=${_NAMETRACK}"

echo ""
echo "Common CFLAGS: ${common}"
echo ""

# ── Helper: build libj.so ──────────────────────────────────────────
build_libj() {
  echo "=== Building libj.so (ia64) ==="
  TARGET="libj.so"
  LIBJ_CFLAGS="${common}"
  LIBJ_LDFLAGS=" -shared -Wl,-soname,libj.so -lm -ldl ${LDTHREAD} ${LDOPENMP} -Wl,-z,noexecstack "

  # No SIMD-specific object groups on ia64
  CFLAGS_SIMD=""
  OBJS_FMA=""
  OBJS_AESNI=""
  OBJS_AESARM=""
  SRC_ASM=""
  GASM_FLAGS=""
  FLAGS_BASE64=""
  OBJS_SIMDUTF8=""

  # base64 — generic codec only (no AVX/SSE/NEON acceleration)
  OBJS_BASE64=" \
    ../../../../base64/lib/arch/generic/codec.o \
    ../../../../base64/lib/lib.o \
    ../../../../base64/lib/codec_choose.o \
    ../../../../base64/lib/tables/tables.o "

  mkdir -p ../bin/${jplatform64}
  mkdir -p obj/${jplatform64}
  cp makefile-libj obj/${jplatform64}/

  export AR CC CXX CFLAGS="${LIBJ_CFLAGS}" CFLAGS_SIMD LDFLAGS="${LIBJ_LDFLAGS}" \
         TARGET OBJS_FMA OBJS_AESNI OBJS_AESARM OBJS_BASE64 OBJS_SIMDUTF8 \
         SRC_ASM GASM_FLAGS FLAGS_BASE64 NASM_FLAGS="" \
         jplatform j64x jplatform64

  cd obj/${jplatform64}/
  echo "CFLAGS=${LIBJ_CFLAGS}"
  echo "LDFLAGS=${LIBJ_LDFLAGS}"
  ${MAKE:-make} -f makefile-libj all
  retval=$?
  cd - > /dev/null
  return $retval
}

# ── Helper: build jconsole ─────────────────────────────────────────
build_jconsole() {
  echo "=== Building jconsole (ia64) ==="
  TARGET="jconsole"

  # linenoise for line-editing support
  USE_LINENOISE="${USE_LINENOISE:-1}"
  jcon_common="${common}"
  if [ "${USE_LINENOISE}" -ne 1 ]; then
    jcon_common="${jcon_common} -DREADLINE"
    OBJSLN=""
  else
    jcon_common="${jcon_common} -DREADLINE -DUSE_LINENOISE"
    OBJSLN="linenoise.o"
  fi

  JCON_CFLAGS="${jcon_common}"
  JCON_LDFLAGS=" -ldl ${LDTHREAD} "

  # libbacktrace objects (ELF-based Linux)
  BACKTRACE_OBJS=" \
    atomic.o \
    backtrace.o \
    dwarf.o \
    fileline.o \
    mmap.o \
    mmapio.o \
    posix.o \
    print.o \
    simple.o \
    sort.o \
    state.o \
    elf.o "

  mkdir -p ../bin/${jplatform64}
  mkdir -p obj/${jplatform64}
  cp makefile-jconsole obj/${jplatform64}/

  export AR CC CFLAGS="${JCON_CFLAGS}" LDFLAGS="${JCON_LDFLAGS}" \
         TARGET OBJSLN BACKTRACE_OBJS \
         jplatform j64x jplatform64

  cd obj/${jplatform64}/
  echo "CFLAGS=${JCON_CFLAGS}"
  echo "LDFLAGS=${JCON_LDFLAGS}"
  ${MAKE:-make} -f makefile-jconsole all
  retval=$?
  cd - > /dev/null
  return $retval
}

# ── Helper: build tsdll ────────────────────────────────────────────
build_tsdll() {
  echo "=== Building tsdll.so (ia64) ==="
  TARGET="tsdll.so"
  TSDLL_CFLAGS="${common}"
  TSDLL_LDFLAGS=" -shared -Wl,-soname,tsdll.so -lm -ldl ${LDTHREAD} -Wl,-z,noexecstack "

  mkdir -p ../bin/${jplatform64}
  mkdir -p obj/${jplatform64}
  cp makefile-tsdll obj/${jplatform64}/

  export CC CFLAGS="${TSDLL_CFLAGS}" LDFLAGS="${TSDLL_LDFLAGS}" \
         TARGET jplatform j64x jplatform64

  cd obj/${jplatform64}/
  ${MAKE:-make} -f makefile-tsdll all
  retval=$?
  cd - > /dev/null
  return $retval
}

# ── Helper: clean ──────────────────────────────────────────────────
do_clean() {
  echo "=== Cleaning object files ==="
  find .. -not -path "*/.*" \
          -not -path "../openssl-asm/*" \
          -not -path "../asm/*" \
          \( -name "*.o" -o -name "*.tmp" \) \
          -type f -delete || true
}

# ── Ensure jversion.h exists ────────────────────────────────────────
if [ ! -f ../jsrc/jversion.h ]; then
  cp ../jsrc/jversion-x.h ../jsrc/jversion.h
  echo "Created jsrc/jversion.h from template"
fi

# ── Main dispatch ───────────────────────────────────────────────────
case "${1}" in
  clean)
    do_clean
    ;;
  libj)
    build_libj
    ;;
  jconsole)
    build_jconsole
    ;;
  tsdll)
    build_tsdll
    ;;
  *)
    # Full build: clean, then build everything
    do_clean
    build_jconsole
    build_libj
    build_tsdll
    echo ""
    echo "=== Build complete ==="
    echo "Binaries are in:  bin/${jplatform64}/"
    echo "  libj.so    — J engine shared library"
    echo "  jconsole   — J console"
    echo "  tsdll.so   — test/support DLL"
    echo ""
    echo "To install into jlibrary, run:"
    echo "  jplatform=${jplatform} j64x=${j64x} ./cpbin.sh"
    ;;
esac
