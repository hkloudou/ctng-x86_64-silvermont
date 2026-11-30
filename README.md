# ctng-x86_64-silvermont

A [crosstool-NG](https://crosstool-ng.github.io/) **1.27.0** builder for an
x86-64 Linux glibc cross toolchain. GitHub Actions builds it and uploads the
result as a workflow artifact.

## Toolchain

| Component     | Version |
|---------------|---------|
| Target        | `x86_64-unknown-linux-gnu` |
| gcc           | 14.3.0 (C and C++) |
| binutils      | 2.43.1 |
| glibc         | 2.41, minimum kernel 5.4.255 |
| Linux headers | 5.4.289 |
| Arch          | `silvermont` (`CT_ARCH_ARCH`, i.e. gcc `--with-arch=silvermont`) |

glibc, binutils and the Linux headers are versions that crosstool-NG 1.27.0
bundles. Everything else comes from its `x86_64-unknown-linux-gnu` sample,
with the overrides in [`ctng.config.fragment`](ctng.config.fragment):

- Code is generated for Silvermont. That is also the compiler's default
  `-march`, so libgcc, glibc and the startup objects are built for it.
- Linux 5.4 series headers, with glibc's minimum kernel following the headers
  (crosstool-NG's default). The headers' version code caps the last component
  at 255, so 5.4.289 gives `--enable-kernel=5.4.255`, and programs linked with
  the toolchain carry 5.4.255 in their `.note.ABI-tag`.
- The toolchain is compiled with `gcc-14`/`g++-14` (`CT_BUILD_SUFFIX="-14"`).
  crosstool-NG 1.27.0 predates GCC 15, and GCC 15's C23 default breaks the
  configure checks of some bundled host libraries.
- binutils is built without gprofng (`--disable-gprofng`). The gprofng
  collector in binutils 2.43.1 does not compile against glibc 2.43 headers.
- The cross gdb is built without Python scripting, so that it does not depend
  on the build machine's `libpython`.

### gcc 14.3.0 on crosstool-NG 1.27.0

crosstool-NG 1.27.0 bundles gcc 14.2.0. It reads release versions from the
`packages/gcc/<version>/` directories when `./bootstrap` runs, and accepts one
per major series. The script therefore removes `packages/gcc/14.2.0` and puts
in the `packages/gcc/14.3.0` directory of crosstool-NG commit
[`d04b73234f`](https://github.com/crosstool-ng/crosstool-ng/commit/d04b73234f716e0d473aa059cf4c812d18703ac6),
unmodified: its patches, digests and version description.

Changing the tree would make crosstool-NG report its version as
`1.27.0_dirty`, and that string ends up in the gcc and glibc version banners.
A `.tarball-version` file, as in a release tarball, keeps it `1.27.0`; the
script checks this.

## How it works

[`scripts/build-toolchain.sh`](scripts/build-toolchain.sh) does the whole build,
and [`.github/workflows/build.yml`](.github/workflows/build.yml) runs it in one
job on `ubuntu-latest`:

1. Install the build dependencies with `apt-get`.
2. Clone crosstool-NG 1.27.0, install the gcc 14.3.0 package, then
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
- the `x86 ISA used` and `x86 feature used` properties of the test program,
  and whether they include `x86-64-v2`, `x86-64-v3` and `XMM`;
- the same properties for a second program whose code uses MOVBE and SSE4.1.
  The assembler derives them from the instructions it assembles, so they
  depend on a program's code and not only on the startup objects;
- the same properties of each startup object (`crt1.o`, `crti.o`,
  `crtbeginS.o`, ...);
- the disassembly of `register_tm_clones` and whether it contains an `idiv`
  instruction.

The build fails if gcc is not 14.3.0, the default `-march` is not
`silvermont`, or the ABI tag is not 5.4.255.

## Build it

Push to the repository, or start the workflow by hand: **Actions →
build-toolchain → Run workflow**, or `gh workflow run build-toolchain`.

## Download the toolchain

Open a green run under **Actions** and download the
**`x86_64-silvermont-gcc14.3.0`** artifact, or:

```sh
gh run download <run-id> -n x86_64-silvermont-gcc14.3.0
tar xzf toolchain.tar.gz
./x86_64-unknown-linux-gnu/bin/x86_64-unknown-linux-gnu-gcc --version
```

If a build fails, the run keeps crosstool-NG's `build.log` as the `build-log`
artifact for a week.
