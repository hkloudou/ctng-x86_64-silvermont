#!/usr/bin/env bash
#
# Build an x86-64 glibc cross toolchain with crosstool-NG 1.27.0.
#
# Target:  x86_64-unknown-linux-gnu
#   gcc      14.3.0  (custom version; not in ct-ng 1.27.0 default list)
#   binutils 2.43.1  (ct-ng 1.27.0 default)
#   glibc    2.41    (ct-ng 1.27.0 default)
#   arch tuned for silvermont
#
# Must NOT run as root (crosstool-NG refuses). Only apt-get uses sudo.

set -euo pipefail

CTNG_VERSION="crosstool-ng-1.27.0"
TARGET="x86_64-unknown-linux-gnu"
GCC_VERSION="14.3.0"
GLIBC_VERSION="2.41"
BINUTILS_VERSION="2.43.1"
ARCH_ARCH="silvermont"

WORK="${GITHUB_WORKSPACE:-$PWD}"
BUILD_DIR="$WORK/.ctng-build"

echo "::group::Guard against running as root"
if [ "$(id -u)" = "0" ]; then
  echo "ERROR: crosstool-NG refuses to run as root. Current uid=0." >&2
  exit 1
fi
echo "Running as uid=$(id -u) user=$(id -un) -- OK"
echo "::endgroup::"

echo "::group::Install build dependencies (apt)"
sudo apt-get update
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y \
  build-essential bison flex texinfo help2man gawk libtool-bin automake \
  libncurses-dev unzip rsync gperf python3 xz-utils bzip2 patch wget file
echo "::endgroup::"

echo "::group::Fetch and build crosstool-NG $CTNG_VERSION"
rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR"
cd "$BUILD_DIR"
git clone --depth 1 -b "$CTNG_VERSION" https://github.com/crosstool-ng/crosstool-ng.git
cd crosstool-ng
./bootstrap
./configure --enable-local
make
./ct-ng version
echo "::endgroup::"

CTNG="$BUILD_DIR/crosstool-ng"
cd "$CTNG"

echo "::group::Generate base sample config"
./ct-ng "$TARGET"
echo "::endgroup::"

echo "::group::Apply config overrides"
# Remove any existing instances of the symbols we manage, then append ours.
cfg=.config
strip_syms=(
  CT_EXPERIMENTAL
  CT_GCC_CUSTOM
  CT_GCC_CUSTOM_VERSION
  CT_GCC_VERSION
  CT_ARCH_ARCH
  CT_PARALLEL_JOBS
  CT_CC_LANG_CXX
)
for s in "${strip_syms[@]}"; do
  sed -i "/^${s}=/d;/^# ${s} is not set\$/d" "$cfg"
done

cat >> "$cfg" <<EOF
CT_EXPERIMENTAL=y
CT_GCC_CUSTOM=y
CT_GCC_CUSTOM_VERSION="$GCC_VERSION"
CT_ARCH_ARCH="$ARCH_ARCH"
CT_PARALLEL_JOBS=0
CT_CC_LANG_CXX=y
EOF

./ct-ng olddefconfig
echo "::endgroup::"

echo "::group::Verify stuck config values"
grep -E 'CT_GCC_VERSION|CT_GCC_CUSTOM|CT_EXPERIMENTAL' "$cfg" || true
echo "---"
grep -E 'CT_GLIBC_VERSION=' "$cfg" || true
grep -E 'CT_BINUTILS_VERSION=' "$cfg" || true
grep -E 'CT_ARCH_ARCH=' "$cfg" || true
grep -E 'CT_PARALLEL_JOBS=' "$cfg" || true
grep -E 'CT_CC_LANG_CXX=' "$cfg" || true
echo "---"

fail=0
got_gcc="$(sed -n 's/^CT_GCC_VERSION="\(.*\)"$/\1/p' "$cfg")"
if [ "$got_gcc" != "$GCC_VERSION" ]; then
  echo "ERROR: CT_GCC_VERSION is '$got_gcc', expected '$GCC_VERSION'." >&2
  echo "Dumping candidate Kconfig symbols from config/cc/gcc.in*:" >&2
  grep -nE 'CUSTOM|custom|VERSION' config/cc/gcc.in* 2>/dev/null | head -40 >&2 || true
  fail=1
fi
for pair in \
  "CT_GLIBC_VERSION=$GLIBC_VERSION" \
  "CT_BINUTILS_VERSION=$BINUTILS_VERSION" \
  "CT_ARCH_ARCH=$ARCH_ARCH"; do
  sym="${pair%%=*}"; want="${pair#*=}"
  got="$(sed -n "s/^${sym}=\"\\(.*\\)\"\$/\\1/p" "$cfg")"
  if [ "$got" != "$want" ]; then
    echo "ERROR: $sym is '$got', expected '$want'." >&2
    fail=1
  fi
done
if ! grep -q '^CT_CC_LANG_CXX=y' "$cfg"; then
  echo "ERROR: CT_CC_LANG_CXX not enabled." >&2
  fail=1
fi
if [ "$fail" != "0" ]; then
  echo "Config verification FAILED." >&2
  exit 1
fi
echo "Config verification OK: gcc=$got_gcc glibc=$GLIBC_VERSION binutils=$BINUTILS_VERSION arch=$ARCH_ARCH"
echo "::endgroup::"

echo "::group::Build the toolchain (ct-ng build)"
./ct-ng build
echo "::endgroup::"

TC="$HOME/x-tools/$TARGET"
GCC="$TC/bin/${TARGET}-gcc"

echo "::group::Sanity check the built toolchain"
"$GCC" --version
echo "--- full gcc -v ---"
"$GCC" -v 2>&1 | tail -5 || true

tmpd="$(mktemp -d)"
printf 'int main(void){return 0;}\n' > "$tmpd/t.c"
"$GCC" -O2 -fPIE -pie "$tmpd/t.c" -o "$tmpd/a.out"
echo "--- register_tm_clones disassembly ---"
OBJDUMP="$TC/bin/${TARGET}-objdump"
[ -x "$OBJDUMP" ] || OBJDUMP="objdump"
"$OBJDUMP" -d "$tmpd/a.out" | grep -A25 register_tm_clones || true

if "$OBJDUMP" -d "$tmpd/a.out" | grep -A25 register_tm_clones | grep -qw 'idiv'; then
  echo "RESULT: register_tm_clones USES idiv (idiv instruction present)."
else
  echo "RESULT: register_tm_clones does NOT use idiv (no idiv instruction)."
fi
rm -rf "$tmpd"
echo "::endgroup::"

echo "::group::Package toolchain"
mkdir -p "$WORK/dist"
tar czf "$WORK/dist/toolchain.tar.gz" -C "$HOME/x-tools" .
ls -lh "$WORK/dist/toolchain.tar.gz"
echo "::endgroup::"

echo "Build complete."
