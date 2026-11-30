#!/usr/bin/env bash
#
# Build an x86-64 glibc cross toolchain with crosstool-NG 1.27.0.
#
# The crosstool-NG sample x86_64-unknown-linux-gnu is the base, with the
# overrides from ctng.config.fragment applied on top. gcc, glibc and binutils
# are the versions crosstool-NG 1.27.0 bundles. EXPECT below lists what the
# configuration has to resolve to, and the build stops if it does not.
#
# Linux headers: ct-ng takes release versions from the packages/linux/<version>/
# directories that ./bootstrap scans, one per series, and 1.27.0 bundles 5.4.289
# for the 5.4 series. To install exactly 5.4.255, that package directory is
# renamed before bootstrap and the tarball is pre-seeded and verified here.
#
# crosstool-NG refuses to run as root: only apt-get uses sudo here.

set -euo pipefail

CTNG_TAG="crosstool-ng-1.27.0"
TARGET="x86_64-unknown-linux-gnu"
ARCH="silvermont"

LINUX_VERSION="5.4.255"
LINUX_BUNDLED="5.4.289"     # the 5.4 release that ct-ng 1.27.0 bundles
LINUX_SHA256="34d5ed902f47d90f27b9d5d6b8db0d3fa660834111f9452e166d920968a4a061"
MIN_KERNEL="$LINUX_VERSION"

# Values the final .config must contain.
EXPECT=(
  'CT_GCC_VERSION="14.2.0"'
  'CT_GLIBC_VERSION="2.41"'
  'CT_BINUTILS_VERSION="2.43.1"'
  "CT_LINUX_VERSION=\"$LINUX_VERSION\""
  "CT_GLIBC_MIN_KERNEL=\"$MIN_KERNEL\""
  "CT_ARCH_ARCH=\"$ARCH\""
)

WORK="${GITHUB_WORKSPACE:-$PWD}"
FRAGMENT="$WORK/ctng.config.fragment"
BUILD_DIR="$WORK/.ctng-build"
CTNG="$BUILD_DIR/crosstool-ng"
SEED_DIR="$HOME/src"        # ct-ng's default local tarball directory
TC="$HOME/x-tools/$TARGET"

die() { echo "ERROR: $*" >&2; exit 1; }

# fetch_verified <file> <digest> <url>...
# Download <file> into $SEED_DIR, keeping it only if its digest matches.
# <digest> is a sha256 or sha512 in hex, told apart by length. ct-ng uses
# tarballs found there as-is, so the digest is checked here.
fetch_verified() {
  local file="$1" want="$2" alg url got
  shift 2
  case "${#want}" in
    64)  alg=sha256 ;;
    128) alg=sha512 ;;
    *)   die "unrecognised digest for $file" ;;
  esac
  for url in "$@"; do
    echo "Fetching $file from $url"
    if wget -q --tries=3 --timeout=60 -O "$SEED_DIR/$file.part" "$url"; then
      got="$("${alg}sum" "$SEED_DIR/$file.part" | cut -d' ' -f1)"
      if [ "$got" = "$want" ]; then
        mv "$SEED_DIR/$file.part" "$SEED_DIR/$file"
        echo "$alg OK: $file"
        return 0
      fi
      echo "WARN: $alg mismatch for $file from $url (got $got)" >&2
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
df -h "$WORK"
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

echo "::group::Prepare the Linux $LINUX_VERSION headers package"
linux_tarball="linux-$LINUX_VERSION.tar.xz"
[ -d "packages/linux/$LINUX_BUNDLED" ] || die "packages/linux/$LINUX_BUNDLED not found"
[ ! -e "packages/linux/$LINUX_VERSION" ] || die "packages/linux/$LINUX_VERSION already exists"
ls "packages/linux/$LINUX_BUNDLED"
mv "packages/linux/$LINUX_BUNDLED" "packages/linux/$LINUX_VERSION"
echo "sha256 $linux_tarball $LINUX_SHA256" > "packages/linux/$LINUX_VERSION/chksum"
fetch_verified "$linux_tarball" "$LINUX_SHA256" \
  "https://cdn.kernel.org/pub/linux/kernel/v5.x/$linux_tarball" \
  "https://mirrors.edge.kernel.org/pub/linux/kernel/v5.x/$linux_tarball" \
  || die "could not obtain a verified $linux_tarball"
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
  case "$sym" in
    # A version selector: clear the other members of its choice first.
    CT_*_V_[0-9]*)
      choice="${sym%_V_[0-9]*}_V_"
      sed -i "/^${choice}[0-9_]*=/d;/^# ${choice}[0-9_]* is not set\$/d" "$cfg"
      ;;
  esac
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
for want in "${EXPECT[@]}"; do
  if grep -qxF -- "$want" "$cfg"; then
    echo "  ok    $want"
  else
    echo "  FAIL  $want   (.config has: $(grep "^${want%%=*}=" "$cfg" || echo nothing))"
    cfg_fail=1
  fi
done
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

GCC="$TC/bin/$TARGET-gcc"
OBJDUMP="$TC/bin/$TARGET-objdump"
READELF="$TC/bin/$TARGET-readelf"

echo "::group::Sanity check: compiler"
"$GCC" --version
"$GCC" -v 2>&1 | grep -E '^(Target|Configured with|gcc version)' || true
gcc_line="$("$GCC" --version | head -n1)"
gcc_version="$("$GCC" -dumpfullversion)"
march="$("$GCC" -Q --help=target | awk '$1 ~ /^-march=/ {print $2; exit}')"
echo "default -march: $march"
echo "::endgroup::"

echo "::group::Sanity check: test program"
tmpd="$(mktemp -d)"
printf 'int main(void){return 0;}\n' > "$tmpd/t.c"
"$GCC" -O2 -fPIE -pie "$tmpd/t.c" -o "$tmpd/a.out"
file "$tmpd/a.out"
echo "--- readelf -n a.out"
"$READELF" -n "$tmpd/a.out"
abi_tag="$("$READELF" -n "$tmpd/a.out" | sed -n 's/^ *OS: Linux, ABI: //p' | head -n1)"
echo "--- objdump -d a.out | grep -A25 register_tm_clones"
"$OBJDUMP" -d "$tmpd/a.out" | grep -A25 register_tm_clones || true
# The grep above also matches deregister_tm_clones, so decide on the body of
# register_tm_clones alone.
body="$("$OBJDUMP" -d "$tmpd/a.out" |
  awk '/^[0-9a-f]+ <register_tm_clones>:$/{f=1} f&&/^$/{exit} f')"
rm -rf "$tmpd"
[ -n "$body" ] || die "register_tm_clones not found in the test program"
if grep -Eq '[[:space:]]idiv[bwlq]?([[:space:]]|$)' <<<"$body"; then
  idiv="YES"
else
  idiv="NO"
fi
echo "::endgroup::"

echo "::group::Sanity check: startup objects (readelf -n)"
crt_summary=""
for o in crt1.o Scrt1.o crti.o crtn.o \
         crtbegin.o crtbeginS.o crtbeginT.o crtend.o crtendS.o; do
  f="$("$GCC" -print-file-name="$o")"
  if [ ! -f "$f" ]; then
    crt_summary+="    $o: not found"$'\n'
    continue
  fi
  echo "--- $f"
  notes="$("$READELF" -n "$f" 2>&1 || true)"
  echo "$notes"
  used="$(sed -n 's/^.*x86 ISA used: //p' <<<"$notes" | paste -sd';' -)"
  crt_summary+="    $o: x86 ISA used: ${used:-<no note>}"$'\n'
done
echo "::endgroup::"

echo "RESULT: gcc: $gcc_line"
echo "RESULT: default -march: $march"
echo "RESULT: .note.ABI-tag of the test program: Linux $abi_tag"
echo "RESULT: x86 ISA used, per startup object:"
printf '%s' "$crt_summary"
echo "RESULT: register_tm_clones body:"
sed 's/^/    /' <<<"$body"
echo "RESULT: idiv instruction in register_tm_clones: $idiv"
echo "::notice title=gcc::$gcc_line (default -march=$march)"
echo "::notice title=ABI tag::Linux $abi_tag"
echo "::notice title=register_tm_clones::idiv instruction present: $idiv"
[ "$march" = "$ARCH" ] || die "default -march is '$march', expected '$ARCH'"
[ "$abi_tag" = "$MIN_KERNEL" ] || die "ABI tag is '$abi_tag', expected '$MIN_KERNEL'"

echo "::group::Package"
mkdir -p "$WORK/dist"
tar czf "$WORK/dist/toolchain.tar.gz" -C "$HOME/x-tools" .
ls -l "$WORK/dist/toolchain.tar.gz"
du -sh "$HOME/x-tools"
echo "::endgroup::"

if [ -n "${GITHUB_OUTPUT:-}" ]; then
  echo "gcc_version=$gcc_version" >> "$GITHUB_OUTPUT"
fi
echo "Build complete."
