# ctng-x86_64-silvermont

A [crosstool-NG](https://crosstool-ng.github.io/) **1.27.0** builder for an
x86-64 Linux glibc cross toolchain. GitHub Actions builds it and uploads the
result as a workflow artifact.

## Toolchain

| Component     | Version |
|---------------|---------|
| Target        | `x86_64-unknown-linux-gnu` |
| gcc           | 14.2.0 (C and C++) |
| binutils      | 2.43.1 |
| glibc         | 2.41, minimum kernel 5.4.255 |
| Linux headers | 5.4.255 |
| Arch          | `silvermont` (`CT_ARCH_ARCH`, i.e. gcc `--with-arch=silvermont`) |

gcc, glibc and binutils are the versions crosstool-NG 1.27.0 selects by
default. Everything else comes from its `x86_64-unknown-linux-gnu` sample,
with the overrides in [`ctng.config.fragment`](ctng.config.fragment):

- Code is generated for Silvermont. That is also the compiler's default
  `-march`, so libgcc, glibc and the startup objects are built for it.
- Linux 5.4.255 headers, and glibc configured with
  `--enable-kernel=5.4.255`. Programs linked with the toolchain carry that
  version in their `.note.ABI-tag`. crosstool-NG 1.27.0 bundles 5.4.289 for the
  5.4 series and takes release versions from its `packages/linux/<version>/`
  directories, so the script renames that directory to `5.4.255` before
  `./bootstrap` and pre-seeds the tarball, verified against the kernel.org
  sha256.
- The toolchain is compiled with `gcc-14`/`g++-14` (`CT_BUILD_SUFFIX="-14"`).
  crosstool-NG 1.27.0 predates GCC 15, and GCC 15's C23 default breaks the
  configure checks of some bundled host libraries.
- binutils is built without gprofng (`--disable-gprofng`). The gprofng
  collector in binutils 2.43.1 does not compile against glibc 2.43 headers.
- The cross gdb is built without Python scripting, so that it does not depend
  on the build machine's `libpython`.

## How it works

[`scripts/build-toolchain.sh`](scripts/build-toolchain.sh) does the whole build,
and [`.github/workflows/build.yml`](.github/workflows/build.yml) runs it in one
job on `ubuntu-latest`:

1. Install the build dependencies with `apt-get`.
2. Clone crosstool-NG 1.27.0, prepare its Linux 5.4.255 package, then
   `./bootstrap && ./configure --enable-local && make`.
3. Load the sample, apply the fragment, run `./ct-ng olddefconfig`, and check
   that every override and the expected component versions took effect.
4. `./ct-ng build`.
5. Check the result and print it to the job log (see below).
6. Pack `$HOME/x-tools` into `toolchain.tar.gz`.

crosstool-NG refuses to run as root, so only `apt-get` uses `sudo`.

### Checks on the built toolchain

The script builds `int main(void){return 0;}` with `-O2 -fPIE -pie` and prints,
as `RESULT:` lines:

- `gcc --version` and the compiler's default `-march`;
- the `.note.ABI-tag` of the test program (`readelf -n`);
- the `x86 ISA used` property of each startup object (`crt1.o`, `crti.o`,
  `crtbeginS.o`, ...), again from `readelf -n`;
- the disassembly of `register_tm_clones` and whether it contains an `idiv`
  instruction.

The build fails if the default `-march` is not `silvermont` or the ABI tag is
not 5.4.255.

## Build it

Push to the repository, or start the workflow by hand: **Actions →
build-toolchain → Run workflow**, or `gh workflow run build-toolchain`.

## Download the toolchain

Open a green run under **Actions** and download the
**`x86_64-silvermont-gcc14.2.0`** artifact, or:

```sh
gh run download <run-id> -n x86_64-silvermont-gcc14.2.0
tar xzf toolchain.tar.gz
./x86_64-unknown-linux-gnu/bin/x86_64-unknown-linux-gnu-gcc --version
```

If a build fails, the run keeps crosstool-NG's `build.log` as the `build-log`
artifact for a week.
