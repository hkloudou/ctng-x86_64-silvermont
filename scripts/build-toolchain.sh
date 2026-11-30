#!/usr/bin/env bash
#
# Build an x86-64 glibc cross toolchain with crosstool-NG 1.27.0.
#
# Target:  x86_64-unknown-linux-gnu
#   gcc      14.3.0  (not in ct-ng 1.27.0's built-in list; added as a package)
#   binutils 2.43.1  (ct-ng 1.27.0 default)
#   glibc    2.41    (ct-ng 1.27.0 default)
#   arch tuned for silvermont
#
# ct-ng 1.27.0 has no "custom gcc version" string symbol. Released versions are
# enumerated from the packages/gcc/<ver>/ directories at bootstrap time, and the
# Kconfig selector collapses to the gcc *major series* (e.g. "14"), so only one
# 14.x version can exist at a time. To get an official 14.3.0 release we RETARGET
# the bundled 14.2.0 package to 14.3.0 (move the directory, drop its digest file
# so the 14.3.0 tarball downloads and is accepted) BEFORE ./bootstrap, then
# select the generated version symbol.
#
# Must NOT run as root (crosstool-NG refuses). Only apt-get uses sudo.

set -euo pipefail

CTNG_VERSION="crosstool-ng-1.27.0"
TARGET="x86_64-unknown-linux-gnu"
GCC_VERSION="14.3.0"
GCC_BASE_VERSION="14.2.0"   # existing package we clone the layout/patches from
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

echo "::group::Fetch crosstool-NG $CTNG_VERSION"
rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR"
cd "$BUILD_DIR"
git clone --depth 1 -b "$CTNG_VERSION" https://github.com/crosstool-ng/crosstool-ng.git
cd crosstool-ng
CTNG="$BUILD_DIR/crosstool-ng"
echo "::endgroup::"

echo "::group::Retarget bundled gcc package to $GCC_VERSION"
if [ ! -d "packages/gcc/$GCC_BASE_VERSION" ]; then
  echo "ERROR: expected base package packages/gcc/$GCC_BASE_VERSION not found." >&2
  ls packages/gcc >&2
  exit 1
fi
# Replace the 14.2.0 package so the gcc "14" series maps to 14.3.0 (the selector
# is per major series; two 14.x entries would conflict at bootstrap).
rm -rf "packages/gcc/$GCC_VERSION"
mv "packages/gcc/$GCC_BASE_VERSION" "packages/gcc/$GCC_VERSION"
# Drop the digest file: 14.3.0 has different checksums than 14.2.0. ct-ng treats
# a missing digest as "not verifying" (a warning) rather than an error.
rm -f "packages/gcc/$GCC_VERSION/chksum"
# version.desc carries no 'experimental=' / 'obsolete=' markers (empty, like the
# base), so 14.3.0 is offered as an ordinary released version.
: > "packages/gcc/$GCC_VERSION/version.desc"
echo "packages/gcc now contains:"
ls packages/gcc
echo "packages/gcc/$GCC_VERSION:"
ls "packages/gcc/$GCC_VERSION"
echo "::endgroup::"

echo "::group::Bootstrap and build crosstool-NG"
./bootstrap
./configure --enable-local
make
./ct-ng version
echo "::endgroup::"

echo "::group::Resolve the gcc $GCC_VERSION version symbol"
# bootstrap generates config/versions/gcc.in with, for the version:
#   default "<ver>" if CT_GCC_V_<selector>
GEN_GCC=config/versions/gcc.in
GCC_SEL="$(grep -E "default \"$GCC_VERSION\" if " "$GEN_GCC" \
  | grep -oE 'GCC_V_[A-Za-z0-9_]+' | head -n1 || true)"
if [ -z "$GCC_SEL" ]; then
  echo "ERROR: could not find a version selector for gcc $GCC_VERSION." >&2
  echo "Generated gcc version lines:" >&2
  grep -E 'GCC_V_[A-Za-z0-9_]+' "$GEN_GCC" | head -40 >&2 || true
  exit 1
fi
GCC_SEL="CT_${GCC_SEL}"
echo "gcc $GCC_VERSION selector symbol: $GCC_SEL"
echo "::endgroup::"

echo "::group::Generate base sample config"
./ct-ng "$TARGET"
echo "::endgroup::"

echo "::group::Apply config overrides"
cfg=.config
# Remove every version selector in the gcc choice, plus the symbols we manage,
# then append our selections. olddefconfig fills in the rest consistently.
sed -i '/^CT_GCC_V_[A-Za-z0-9_]*=y$/d;/^# CT_GCC_V_[A-Za-z0-9_]* is not set$/d' "$cfg"
for s in CT_ARCH_ARCH CT_PARALLEL_JOBS CT_CC_LANG_CXX; do
  sed -i "/^${s}=/d;/^# ${s} is not set\$/d" "$cfg"
done

cat >> "$cfg" <<EOF
${GCC_SEL}=y
CT_ARCH_ARCH="$ARCH_ARCH"
CT_PARALLEL_JOBS=0
CT_CC_LANG_CXX=y
EOF

./ct-ng olddefconfig
echo "::endgroup::"

echo "::group::Verify stuck config values"
grep -E 'CT_GCC_VERSION=|CT_GCC_V_' "$cfg" | head || true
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
if ! grep -q '^CT_PARALLEL_JOBS=0' "$cfg"; then
  echo "ERROR: CT_PARALLEL_JOBS not 0." >&2
  fail=1
fi
if [ "$fail" != "0" ]; then
  echo "Config verification FAILED." >&2
  exit 1
fi
echo "Config verification OK: gcc=$got_gcc glibc=$GLIBC_VERSION binutils=$BINUTILS_VERSION arch=$ARCH_ARCH"
echo "::endgroup::"

echo "::group::Pre-seed source tarballs that fail mirror digest checks"
# ct-ng looks in its local tarball dir (CT_LOCAL_TARBALLS_DIR, default \$HOME/src)
# before downloading. A ct-ng mirror has been observed serving a gmp tarball
# whose sha512 does not match ct-ng's recorded (official GNU) digest, which
# aborts the build. Fetch gmp straight from ftp.gnu.org and verify it against
# ct-ng's own expected digest, so the build uses a known-good local copy.
seed_dir="$HOME/src"
mkdir -p "$seed_dir"
seed_gnu_pkg() {
  # $1 = package name (also the packages/<pkg> dir and the gnu subdir)
  local pkg="$1"
  local ver exp file url got
  ver="$(sed -n "s/^CT_${pkg^^}_VERSION=\"\\(.*\\)\"\$/\\1/p" "$cfg")"
  if [ -z "$ver" ]; then
    ver="$(grep -iE "^CT_[A-Z_]*${pkg}_VERSION=" "$cfg" \
          | head -n1 | sed -n 's/^[^=]*="\(.*\)"$/\1/p')"
  fi
  [ -n "$ver" ] || { echo "skip $pkg: no version in .config"; return 0; }
  file="${pkg}-${ver}.tar.xz"
  exp="$(awk -v f="$file" '$1=="sha512" && $2==f {print $3}' \
        "packages/${pkg}/${ver}/chksum" 2>/dev/null | head -n1)"
  url="https://ftp.gnu.org/gnu/${pkg}/${file}"
  echo "Seeding $file from $url"
  if ! wget -q --tries=3 --timeout=60 -O "$seed_dir/$file" "$url"; then
    echo "WARN: could not fetch $file; leaving it to ct-ng" >&2
    rm -f "$seed_dir/$file"
    return 0
  fi
  if [ -n "$exp" ]; then
    got="$(sha512sum "$seed_dir/$file" | cut -d' ' -f1)"
    if [ "$got" != "$exp" ]; then
      echo "WARN: seeded $file sha512 mismatch (got $got expect $exp); dropping" >&2
      rm -f "$seed_dir/$file"
      return 0
    fi
    echo "Seeded $file verified against ct-ng digest."
  else
    echo "No recorded digest for $file; seeded unverified."
  fi
}
seed_gnu_pkg gmp
ls -l "$seed_dir" || true
echo "::endgroup::"

echo "::group::Build the toolchain (ct-ng build)"
./ct-ng build
echo "::endgroup::"

TC="$HOME/x-tools/$TARGET"
GCC="$TC/bin/${TARGET}-gcc"

echo "::group::Sanity check the built toolchain"
"$GCC" --version
echo "--- gcc -v (tail) ---"
"$GCC" -v 2>&1 | tail -5 || true

tmpd="$(mktemp -d)"
printf 'int main(void){return 0;}\n' > "$tmpd/t.c"
"$GCC" -O2 -fPIE -pie "$tmpd/t.c" -o "$tmpd/a.out"
OBJDUMP="$TC/bin/${TARGET}-objdump"
[ -x "$OBJDUMP" ] || OBJDUMP="objdump"
echo "--- register_tm_clones disassembly ---"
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
