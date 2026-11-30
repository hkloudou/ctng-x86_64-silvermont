#!/usr/bin/env bash
#
# Build an x86-64 glibc cross toolchain with crosstool-NG 1.27.0.
#
# The crosstool-NG sample x86_64-unknown-linux-gnu is the base, with the
# overrides from ctng.config.fragment applied on top. glibc, binutils and the
# Linux headers are versions that crosstool-NG 1.27.0 bundles. EXPECT below
# lists what the configuration has to resolve to, and the build stops if it
# does not.
#
# gcc 14.3.0 is newer than crosstool-NG 1.27.0, which bundles 14.2.0. Its
# package directory (patches and digests) is taken unmodified from a later
# crosstool-NG commit and replaces the bundled one: ./bootstrap reads release
# versions from packages/gcc/<version>/ and accepts one per major series.
#
# crosstool-NG refuses to run as root: only apt-get uses sudo here.

set -euo pipefail

CTNG_VERSION="1.27.0"
CTNG_TAG="crosstool-ng-$CTNG_VERSION"
TARGET="x86_64-unknown-linux-gnu"
ARCH="silvermont"

GCC_VERSION="14.3.0"
GCC_BUNDLED="14.2.0"
# crosstool-NG commit whose packages/gcc/14.3.0 is used.
GCC_PKG_COMMIT="d04b73234f716e0d473aa059cf4c812d18703ac6"

# glibc's minimum kernel follows the kernel headers. Their version code caps
# the last component at 255, so the 5.4.289 headers give 5.4.255.
ABI_TAG="5.4.255"

# Values the final .config must contain.
EXPECT=(
  "CT_GCC_VERSION=\"$GCC_VERSION\""
  'CT_GLIBC_VERSION="2.41"'
  'CT_BINUTILS_VERSION="2.43.1"'
  'CT_LINUX_VERSION="5.4.289"'
  "CT_ARCH_ARCH=\"$ARCH\""
)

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

# first_line <command>...: the first line of the command's output. The whole
# output is read first, so the command never writes to a closed pipe (which
# would fail the script under pipefail).
first_line() {
  local out
  out="$("$@")"
  echo "${out%%$'\n'*}"
}

# note_value <readelf -n output> <property>: the value of a GNU property.
# "<empty>" if the property is there with no bit set, "<absent>" if the
# output has no such property.
note_value() {
  local v
  if ! grep -q -- "$2:" <<<"$1"; then
    echo "<absent>"
    return
  fi
  v="$(sed -n "s/^.*$2: *//p" <<<"$1" | sed '/^$/d' | paste -sd';' -)"
  echo "${v:-<empty>}"
}

# yes_no <text> <word>: YES if <word> occurs in <text>, else NO.
yes_no() {
  if grep -qw -- "$2" <<<"$1"; then echo YES; else echo NO; fi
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
echo "default compiler: $(first_line gcc --version)"
echo "build compiler:   $(first_line gcc-14 --version)"
echo "::endgroup::"

echo "::group::Fetch crosstool-NG ($CTNG_TAG)"
rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR" "$SEED_DIR"
git -c advice.detachedHead=false clone --depth 1 -b "$CTNG_TAG" \
  https://github.com/crosstool-ng/crosstool-ng.git "$CTNG"
cd "$CTNG"
# With the tree changed below, a version taken from git would read
# "1.27.0_dirty", and that string goes into the gcc and glibc version
# banners. A .tarball-version file, as in a release tarball, keeps it clean.
echo "$CTNG_VERSION" > .tarball-version
echo "::endgroup::"

echo "::group::Install the gcc $GCC_VERSION package"
[ -d "packages/gcc/$GCC_BUNDLED" ] || die "packages/gcc/$GCC_BUNDLED not found"
[ ! -e "packages/gcc/$GCC_VERSION" ] || die "packages/gcc/$GCC_VERSION already exists"
git fetch -q --depth 1 origin "$GCC_PKG_COMMIT"
rm -rf "packages/gcc/$GCC_BUNDLED"
git archive FETCH_HEAD "packages/gcc/$GCC_VERSION" | tar -x
echo "packages/gcc/$GCC_VERSION from crosstool-NG $GCC_PKG_COMMIT:"
ls "packages/gcc/$GCC_VERSION"
echo "::endgroup::"

echo "::group::Bootstrap and build crosstool-NG"
./bootstrap
./configure --enable-local
make
ctng_banner="$(first_line ./ct-ng version)"
echo "$ctng_banner"
[ "$ctng_banner" = "This is crosstool-NG version $CTNG_VERSION" ] ||
  die "unexpected crosstool-NG version string: $ctng_banner"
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

echo "::group::Download the sources (ct-ng source)"
# A download fails now and then. Fetch everything first, retrying, so that
# the build itself finds the tarballs in ct-ng's local storage.
for attempt in 1 2 3; do
  if ./ct-ng source; then
    break
  fi
  [ "$attempt" -lt 3 ] || die "could not download the sources"
  echo "Download attempt $attempt failed; retrying in 30 seconds."
  sleep 30
done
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
gcc_line="$(first_line "$GCC" --version)"
gcc_version="$("$GCC" -dumpfullversion)"
target_help="$("$GCC" -Q --help=target)"
march="$(awk '$1 ~ /^-march=/ {print $2; exit}' <<<"$target_help")"
echo "default -march: $march"
echo "::endgroup::"

echo "::group::Sanity check: test program"
tmpd="$(mktemp -d)"
printf 'int main(void){return 0;}\n' > "$tmpd/t.c"
"$GCC" -O2 -fPIE -pie "$tmpd/t.c" -o "$tmpd/a.out"
file "$tmpd/a.out"
echo "--- readelf -n a.out"
notes="$("$READELF" -n "$tmpd/a.out")"
echo "$notes"
abi_tag="$(sed -n '/^ *OS: Linux, ABI: /{s///p;q;}' <<<"$notes")"
isa_used="$(note_value "$notes" "x86 ISA used")"
feature_used="$(note_value "$notes" "x86 feature used")"
echo "--- objdump -d a.out | grep -A25 register_tm_clones"
disasm="$("$OBJDUMP" -d "$tmpd/a.out")"
grep -A25 register_tm_clones <<<"$disasm" || true
# The grep above also matches deregister_tm_clones, so decide on the body of
# register_tm_clones alone.
body="$(awk '/^[0-9a-f]+ <register_tm_clones>:$/{f=1} f&&/^$/{exit} f' <<<"$disasm")"
[ -n "$body" ] || die "register_tm_clones not found in the test program"
if grep -Eq '[[:space:]]idiv[bwlq]?([[:space:]]|$)' <<<"$body"; then
  idiv="YES"
else
  idiv="NO"
fi
echo "::endgroup::"

echo "::group::Sanity check: program using MOVBE and SSE4.1"
# The assembler records the ISA level of the instructions it assembles, so
# the "x86 ISA used" property depends on the code of a program. This one makes
# the compiler use MOVBE (x86-64-v3) and PINSRQ (SSE4.1, x86-64-v2), which
# -march=silvermont both allows.
printf '%s\n' \
  'typedef long long v2di __attribute__ ((vector_size (16)));' \
  'unsigned int load_be (const unsigned int *p) { return __builtin_bswap32 (*p); }' \
  'v2di set_high (v2di v, long long x) { v[1] = x; return v; }' \
  'int main (void) { return 0; }' > "$tmpd/p.c"
"$GCC" -O2 -fPIE -pie "$tmpd/p.c" -o "$tmpd/p.out"
probe_disasm="$("$OBJDUMP" -d "$tmpd/p.out")"
grep -E '[[:space:]](movbe|pinsrq)[[:space:]]' <<<"$probe_disasm" || true
probe_insns="movbe $(yes_no "$probe_disasm" movbe), pinsrq $(yes_no "$probe_disasm" pinsrq)"
echo "--- readelf -n p.out"
probe_notes="$("$READELF" -n "$tmpd/p.out")"
echo "$probe_notes"
probe_isa="$(note_value "$probe_notes" "x86 ISA used")"
probe_feature="$(note_value "$probe_notes" "x86 feature used")"
rm -rf "$tmpd"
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
  crt_notes="$("$READELF" -n "$f" 2>&1 || true)"
  echo "$crt_notes"
  crt_summary+="    $o: x86 ISA used: $(note_value "$crt_notes" "x86 ISA used")"
  crt_summary+=" | x86 feature used: $(note_value "$crt_notes" "x86 feature used")"$'\n'
done
echo "::endgroup::"

echo "RESULT: gcc: $gcc_line"
echo "RESULT: default -march: $march"
echo "RESULT: .note.ABI-tag of the test program: Linux $abi_tag"
echo "RESULT: .note.gnu.property of the test program:"
echo "    x86 ISA used:     $isa_used"
echo "    x86 feature used: $feature_used"
echo "    x86-64-v2 in ISA used: $(yes_no "$isa_used" x86-64-v2)"
echo "    x86-64-v3 in ISA used: $(yes_no "$isa_used" x86-64-v3)"
echo "    XMM in feature used:   $(yes_no "$feature_used" XMM)"
echo "RESULT: .note.gnu.property of a program using MOVBE and SSE4.1:"
echo "    instructions found: $probe_insns"
echo "    x86 ISA used:     $probe_isa"
echo "    x86 feature used: $probe_feature"
echo "    x86-64-v2 in ISA used: $(yes_no "$probe_isa" x86-64-v2)"
echo "    x86-64-v3 in ISA used: $(yes_no "$probe_isa" x86-64-v3)"
echo "    XMM in feature used:   $(yes_no "$probe_feature" XMM)"
echo "RESULT: properties of each startup object:"
printf '%s' "$crt_summary"
echo "RESULT: register_tm_clones body:"
sed 's/^/    /' <<<"$body"
echo "RESULT: idiv instruction in register_tm_clones: $idiv"
echo "::notice title=gcc::$gcc_line (default -march=$march)"
echo "::notice title=ABI tag::Linux $abi_tag"
echo "::notice title=x86 ISA used::test program: $isa_used; with MOVBE and SSE4.1: $probe_isa"
echo "::notice title=register_tm_clones::idiv instruction present: $idiv"
[ "$gcc_version" = "$GCC_VERSION" ] || die "gcc is '$gcc_version', expected '$GCC_VERSION'"
[ "$march" = "$ARCH" ] || die "default -march is '$march', expected '$ARCH'"
[ "$abi_tag" = "$ABI_TAG" ] || die "ABI tag is '$abi_tag', expected '$ABI_TAG'"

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
