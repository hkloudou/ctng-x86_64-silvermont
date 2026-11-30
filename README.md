# ctng-x86_64-silvermont

A [crosstool-NG](https://crosstool-ng.github.io/) **1.27.0** builder for an
x86-64 Linux glibc cross toolchain. GitHub Actions builds it and uploads the
result as a workflow artifact.

## Toolchain

| Component | Version |
|-----------|---------|
| Target    | `x86_64-unknown-linux-gnu` |
| gcc       | 14.3.0 (C and C++) |
| binutils  | 2.43.1 |
| glibc     | 2.41 |
| Arch      | `silvermont` (`CT_ARCH_ARCH`, i.e. gcc `--with-arch=silvermont`) |

Everything else comes from crosstool-NG's `x86_64-unknown-linux-gnu` sample.
The overrides are in [`ctng.config.fragment`](ctng.config.fragment). Besides
the versions above they make three choices for the build machine:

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
2. Clone crosstool-NG 1.27.0 and prepare its gcc 14.3.0 package (see below).
3. `./bootstrap && ./configure --enable-local && make`.
4. Load the sample, apply the fragment, run `./ct-ng olddefconfig`, and check
   that every override and the gcc, glibc and binutils versions took effect.
5. `./ct-ng build`.
6. Print `gcc --version`, build a small PIE test program and disassemble its
   `register_tm_clones`, reporting whether it contains an `idiv` instruction.
7. Pack `$HOME/x-tools` into `toolchain.tar.gz`.

crosstool-NG refuses to run as root, so only `apt-get` uses `sudo`.

### gcc 14.3.0 on crosstool-NG 1.27.0

crosstool-NG 1.27.0 ships gcc 14.2.0 and cannot take another gcc release
version from the config file. Release versions come from the
`packages/gcc/<version>/` directories that `./bootstrap` scans, one per major
series. The script therefore renames the bundled `14.2.0` package directory to
`14.3.0` before bootstrap, replaces its digest, and removes these patches:

| Patch | Why it is removed |
|-------|-------------------|
| `0007` | Makes newlib/picolibc selectable as the default C library. Unused by a glibc build. |
| `0011`, `0013`, `0014` | Backports that gcc 14.3.0 already contains. |
| `0012`, `0015`, `0016` | Follow-ups from the same series that the gcc 14 branch never took. `0016` only reverts part of `0015`, so the three go together. |

crosstool-NG's own gcc 14.3.0 package, added after the 1.27.0 release, drops
`0011`–`0016` as well. The script then applies the remaining patches, in order,
to a pristine gcc 14.3.0 tree with the same `patch` options crosstool-NG uses,
and stops on any reject or fuzz.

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
