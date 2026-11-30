#!/usr/bin/env bash
#
# Build an x86-64 glibc cross toolchain with crosstool-NG 1.27.0.
#
#   target    x86_64-unknown-linux-gnu, tuned for silvermont
#   gcc       14.3.0   (ct-ng 1.27.0 ships 14.2.0, see below)
#   binutils  2.43.1   (ct-ng 1.27.0 default)
#   glibc     2.41     (ct-ng 1.27.0 default)
#
# gcc 14.3.0: ct-ng 1.27.0 has no "custom version" string for gcc. Release
# versions come from the packages/gcc/<version>/ directories that ./bootstrap
# scans, and only one version per major series may exist. So before bootstrap
# the bundled 14.2.0 package directory is renamed to 14.3.0, its digest is
# replaced, and the patches that do not belong on 14.3.0 are removed. The
# remaining patches are then test-applied to a pristine 14.3.0 tree.
#
# crosstool-NG refuses to run as root: only apt-get uses sudo here.

set -euo pipefail

CTNG_TAG="crosstool-ng-1.27.0"
TARGET="x86_64-unknown-linux-gnu"

GCC_VERSION="14.3.0"
GCC_BASE_VERSION="14.2.0"   # bundled package the 14.3.0 one is derived from
GCC_SHA512="cb4e3259640721bbd275c723fe4df53d12f9b1673afb3db274c22c6aa457865dccf2d6ea20b4fd4c591f6152e6d4b87516c402015900f06ce9d43af66d3b7a93"
# Patches of the 14.2.0 set that are dropped for 14.3.0 (by number):
#   0007        newlib/picolibc as default C library; unused by a glibc build
#   0011-0016   backport series for PR115464. 0011, 0013 and 0014 are part of
#               14.3.0 itself. 0012, 0015 and 0016 are follow-ups that the
#               gcc 14 branch never took (0016 only reverts a piece of 0015),
#               so they go as a group, as in crosstool-NG's own 14.3.0 package.
GCC_DROP_PATCHES="0007 0011 0012 0013 0014 0015 0016"

GLIBC_VERSION="2.41"
BINUTILS_VERSION="2.43.1"

WORK="${GITHUB_WORKSPACE:-$PWD}"
FRAGMENT="$WORK/ctng.config.fragment"
BUILD_DIR="$WORK/.ctng-build"
CTNG="$BUILD_DIR/crosstool-ng"
SEED_DIR="$HOME/src"        # ct-ng's default local tarball directory
TC="$HOME/x-tools/$TARGET"

die() { echo "ERROR: $*" >&2; exit 1; }

# fetch_verified <file> <sha512> <url>...
# Download <file> into $SEED_DIR, keeping it only if its sha512 matches.
# ct-ng uses tarballs found there as-is, so the digest is checked here.
fetch_verified() {
  local file="$1" want="$2" url got
  shift 2
  for url in "$@"; do
    echo "Fetching $file from $url"
    if wget -q --tries=3 --timeout=60 -O "$SEED_DIR/$file.part" "$url"; then
      got="$(sha512sum "$SEED_DIR/$file.part" | cut -d' ' -f1)"
      if [ "$got" = "$want" ]; then
        mv "$SEED_DIR/$file.part" "$SEED_DIR/$file"
        echo "sha512 OK: $file"
        return 0
      fi
      echo "WARN: sha512 mismatch for $file from $url (got $got)" >&2
    else
      echo "WARN: download failed: $url" >&2
    fi
    rm -f "$SEED_DIR/$file.part"
  done
  return 1
}

# Each "CT_X=value" or "# CT_X is not set" line of the fragment, in turn.
fragment_lines() {
  grep -E '^(CT_[A-Za-z0-9_]+=|# CT_[A-Za-z0-9_]+ is not set$)' "$FRAGMENT"
}
fragment_symbol() {
  local line="${1#\# }"
  line="${line%%=*}"
  echo "${line%% *}"
}

echo "::group::Environment"
[ "$(id -u)" != "0" ] || die "crosstool-NG refuses to run as root (uid=0)."
echo "user=$(id -un) uid=$(id -u) cores=$(nproc)"
df -h "$WORK" "$HOME"
echo "::endgroup::"

echo "::group::Install build dependencies"
# gcc-14/g++-14 are the compilers ct-ng runs on the build machine; see
# CT_BUILD_SUFFIX in ctng.config.fragment.
sudo apt-get update
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y \
  build-essential bison flex texinfo help2man gawk libtool-bin automake \
  libncurses-dev unzip rsync gperf python3 xz-utils bzip2 patch wget file \
  gcc-14 g++-14
echo "default compiler: $(gcc --version | head -n1)"
echo "build compiler:   $(gcc-14 --version | head -n1)"
echo "::endgroup::"

echo "::group::Fetch crosstool-NG ($CTNG_TAG)"
rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR" "$SEED_DIR"
git -c advice.detachedHead=false clone --depth 1 -b "$CTNG_TAG" \
  https://github.com/crosstool-ng/crosstool-ng.git "$CTNG"
cd "$CTNG"
echo "::endgroup::"

echo "::group::Prepare the gcc $GCC_VERSION package"
pkg="packages/gcc/$GCC_VERSION"
[ -d "packages/gcc/$GCC_BASE_VERSION" ] || die "packages/gcc/$GCC_BASE_VERSION not found"
[ ! -e "$pkg" ] || die "$pkg already exists"
mv "packages/gcc/$GCC_BASE_VERSION" "$pkg"
echo "sha512 gcc-$GCC_VERSION.tar.xz $GCC_SHA512" > "$pkg/chksum"
for n in $GCC_DROP_PATCHES; do
  set -- "$pkg/$n"-*.patch
  [ -f "$1" ] || die "no patch numbered $n in $pkg"
  echo "dropping ${1##*/}"
  rm -f "$@"
done
echo "patches kept for gcc $GCC_VERSION:"
ls "$pkg"/*.patch | sed 's|.*/|  |'
echo "::endgroup::"

echo "::group::Check that the kept patches apply to pristine gcc $GCC_VERSION"
gcc_tarball="gcc-$GCC_VERSION.tar.xz"
fetch_verified "$gcc_tarball" "$GCC_SHA512" \
  "https://ftp.gnu.org/gnu/gcc/gcc-$GCC_VERSION/$gcc_tarball" \
  "https://gcc.gnu.org/pub/gcc/releases/gcc-$GCC_VERSION/$gcc_tarball" \
  "https://ftpmirror.gnu.org/gnu/gcc/gcc-$GCC_VERSION/$gcc_tarball" \
  || die "could not obtain a verified $gcc_tarball"
check_dir="$BUILD_DIR/patch-check"
mkdir -p "$check_dir"
tar -xf "$SEED_DIR/$gcc_tarball" -C "$check_dir"
patch_fail=0
for p in "$CTNG/$pkg"/*.patch; do
  # Same invocation as ct-ng. Rejects and fuzz both count as failure; a
  # fuzzy hunk can land a change that the tree already contains.
  if out="$(cd "$check_dir/gcc-$GCC_VERSION" &&
            patch --no-backup-if-mismatch -g0 -F1 -p1 -f -i "$p" 2>&1)" &&
     ! grep -qi 'fuzz' <<<"$out"; then
    echo "  ok    ${p##*/}"
  else
    echo "  FAIL  ${p##*/}"
    sed 's/^/          /' <<<"$out"
    patch_fail=1
  fi
done
rm -rf "$check_dir"
[ "$patch_fail" = "0" ] || die "gcc patches do not apply cleanly to $GCC_VERSION"
echo "All kept gcc patches apply cleanly, in order."
echo "::endgroup::"

echo "::group::Bootstrap and build crosstool-NG"
./bootstrap
./configure --enable-local
make
./ct-ng version
echo "::endgroup::"

echo "::group::Configure ($TARGET sample + overrides)"
./ct-ng "$TARGET"
cfg=.config
while IFS= read -r line; do
  sym="$(fragment_symbol "$line")"
  sed -i "/^${sym}=/d;/^# ${sym} is not set\$/d" "$cfg"
  printf '%s\n' "$line" >> "$cfg"
done < <(fragment_lines)
./ct-ng olddefconfig
echo "::endgroup::"

echo "::group::Verify the effective configuration"
cfg_fail=0
while IFS= read -r line; do
  sym="$(fragment_symbol "$line")"
  case "$line" in
    "#"*) ok=1; grep -q "^${sym}=" "$cfg" && ok=0 ;;
    *)    ok=0; grep -qxF -- "$line" "$cfg" && ok=1 ;;
  esac
  if [ "$ok" = "1" ]; then
    echo "  ok    $line"
  else
    echo "  FAIL  $line   (.config has: $(grep -E "^(# )?${sym}[= ]" "$cfg" || echo nothing))"
    cfg_fail=1
  fi
done < <(fragment_lines)
for want in \
  "CT_GCC_VERSION=\"$GCC_VERSION\"" \
  "CT_GLIBC_VERSION=\"$GLIBC_VERSION\"" \
  "CT_BINUTILS_VERSION=\"$BINUTILS_VERSION\""; do
  if grep -qxF -- "$want" "$cfg"; then
    echo "  ok    $want"
  else
    echo "  FAIL  $want   (.config has: $(grep "^${want%%=*}=" "$cfg" || echo nothing))"
    cfg_fail=1
  fi
done
echo "--- grep -E 'CT_GCC_VERSION|CT_GCC_CUSTOM' .config"
grep -E 'CT_GCC_VERSION|CT_GCC_CUSTOM' "$cfg" || true
[ "$cfg_fail" = "0" ] || die "configuration did not take effect as requested"
echo "::endgroup::"

echo "::group::Pre-seed gmp"
# A GNU mirror has been seen serving a gmp tarball with the wrong digest,
# which aborts ct-ng. Take it from the primary site and verify it against
# ct-ng's own digest; on any failure leave the download to ct-ng.
gmp_ver="$(sed -n 's/^CT_GMP_VERSION="\(.*\)"$/\1/p' "$cfg")"
gmp_file="gmp-$gmp_ver.tar.xz"
gmp_sum="$(awk -v f="$gmp_file" '$1=="sha512" && $2==f {print $3}' \
  "packages/gmp/$gmp_ver/chksum" 2>/dev/null || true)"
if [ -n "$gmp_ver" ] && [ -n "$gmp_sum" ]; then
  fetch_verified "$gmp_file" "$gmp_sum" \
    "https://ftp.gnu.org/gnu/gmp/$gmp_file" \
    "https://gmplib.org/download/gmp/$gmp_file" \
    || echo "gmp not pre-seeded; ct-ng will download it"
else
  echo "no gmp version/digest found; ct-ng will download it"
fi
echo "::endgroup::"

echo "::group::Build the toolchain (ct-ng build)"
if ! ./ct-ng build; then
  echo "::endgroup::"
  echo "::group::Tail of build.log"
  tail -n 400 build.log || true
  echo "::endgroup::"
  die "ct-ng build failed"
fi
echo "::endgroup::"

echo "::group::Sanity check"
GCC="$TC/bin/$TARGET-gcc"
OBJDUMP="$TC/bin/$TARGET-objdump"
"$GCC" --version
"$GCC" -v 2>&1 | grep -E '^(Target|Configured with|gcc version)' || true
tmpd="$(mktemp -d)"
printf 'int main(void){return 0;}\n' > "$tmpd/t.c"
"$GCC" -O2 -fPIE -pie "$tmpd/t.c" -o "$tmpd/a.out"
file "$tmpd/a.out"
echo "--- objdump -d a.out | grep -A25 register_tm_clones"
"$OBJDUMP" -d "$tmpd/a.out" | grep -A25 register_tm_clones || true
# The grep above also matches deregister_tm_clones, so decide on the body of
# register_tm_clones alone.
body="$("$OBJDUMP" -d "$tmpd/a.out" |
  awk '/^[0-9a-f]+ <register_tm_clones>:$/{f=1} f&&/^$/{exit} f')"
rm -rf "$tmpd"
[ -n "$body" ] || die "register_tm_clones not found in the test binary"
if grep -Eq '[[:space:]]idiv[bwlq]?([[:space:]]|$)' <<<"$body"; then
  idiv="YES"
else
  idiv="NO"
fi
echo "::endgroup::"

gcc_line="$("$GCC" --version | head -n1)"
echo "RESULT: gcc: $gcc_line"
echo "RESULT: register_tm_clones body:"
sed 's/^/    /' <<<"$body"
echo "RESULT: idiv instruction in register_tm_clones: $idiv"
echo "::notice title=gcc::$gcc_line"
echo "::notice title=register_tm_clones::idiv instruction present: $idiv"

echo "::group::Package"
mkdir -p "$WORK/dist"
tar czf "$WORK/dist/toolchain.tar.gz" -C "$HOME/x-tools" .
ls -l "$WORK/dist/toolchain.tar.gz"
du -sh "$HOME/x-tools"
echo "::endgroup::"

echo "Build complete."
