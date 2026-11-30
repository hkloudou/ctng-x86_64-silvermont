# ctng-x86_64-silvermont

A reusable [crosstool-NG](https://crosstool-ng.github.io/) **1.27.0** builder that
produces an x86-64 Linux glibc cross toolchain via GitHub Actions and uploads it
as a workflow artifact.

## Toolchain

| Component | Version |
|-----------|---------|
| Target    | `x86_64-unknown-linux-gnu` |
| gcc       | 14.3.0 (custom version; ct-ng 1.27.0's default is 14.2.0) |
| binutils  | 2.43.1 (ct-ng 1.27.0 default) |
| glibc     | 2.41 (ct-ng 1.27.0 default) |
| C library | glibc |
| Languages | C, C++ |
| Arch tune | `-march=silvermont` (`CT_ARCH_ARCH="silvermont"`) |

The config overrides applied on top of the `x86_64-unknown-linux-gnu` sample are
listed in [`ctng.config.fragment`](ctng.config.fragment). gcc 14.3.0 is not in
ct-ng 1.27.0's built-in list (its default is 14.2.0), and 1.27.0 has no
"custom gcc version" string symbol: released versions are enumerated from the
`packages/gcc/<ver>/` directories when `./bootstrap` runs, and the version
selector is per gcc *major series* (so only one 14.x may exist at a time). The
build script therefore retargets the bundled `packages/gcc/14.2.0` entry to
`14.3.0` (moves the directory and removes its digest file so the real 14.3.0
release tarball downloads) before bootstrap; the `14` series selector then
resolves to `CT_GCC_VERSION="14.3.0"`.

## How it works

- [`.github/workflows/build.yml`](.github/workflows/build.yml) runs one job on
  `ubuntu-latest` (native x86-64).
- [`scripts/build-toolchain.sh`](scripts/build-toolchain.sh) installs build
  dependencies, fetches and builds crosstool-NG 1.27.0 (`bootstrap`,
  `configure --enable-local`, `make`), generates the sample config, applies and
  verifies the overrides, runs `ct-ng build`, sanity-checks the result, and
  packages `$HOME/x-tools` into `toolchain.tar.gz`.
- The tarball is uploaded as artifact **`x86_64-silvermont-gcc14.3.0`**
  (90-day retention).

crosstool-NG refuses to run as root, so no `ct-ng`/`bootstrap`/`configure`/`make`
command uses `sudo`; only `apt-get` does.

## Build it

- Push to the repository, or
- trigger manually: **Actions → build-toolchain → Run workflow**
  (or `gh workflow run build-toolchain`).

The build takes roughly 30–60 minutes.

## Download the toolchain

After a green run, open the run under the **Actions** tab and download the
**`x86_64-silvermont-gcc14.3.0`** artifact, or:

```sh
gh run download <run-id> -n x86_64-silvermont-gcc14.3.0
tar xzf toolchain.tar.gz
# toolchain under ./x86_64-unknown-linux-gnu/bin/
```
