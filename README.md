# rem kernel

This repository builds the **rem** kernels and publishes them: version check, build, packages, release.

There are two packages, with the same recipe and a different ISA:

| Package | ISA | CPU |
|---|---|---|
| `linux-rem-v2` | x86-64-v2 | Intel from Nehalem, AMD from Bulldozer |
| `linux-rem-v3` | x86-64-v3 | Intel from Haswell, AMD from Excavator/Zen |

The kernel enables Rust Binder and ships `acpi_call` as a module.

## Contents

| Path | Role |
|---|---|
| `kernel/build-rem.sh` | Checks CachyOS, prepares the sources, builds, and packages |
| `kernel/lib/support.py` | Latest release, patches, config merge, and config checks |
| `kernel/config/` | `rem.fragment` |
| `kernel/pack/` | deb, rpm, Arch, Alpine, Slackware, Void, and Gentoo packages |
| `kernel/apt/` | Signed apt repository, like t9-edge |
| `.github/workflows/rem-kernel.yml` | Version check, build, and publication |

## Local use

```bash
./kernel/build-rem.sh latest
ISA=v3 ./kernel/build-rem.sh prepare
ISA=v3 ./kernel/build-rem.sh build
ISA=v2 ./kernel/build-rem.sh build
```

- `latest` prints the package version
- `prepare` downloads, verifies, and configures
- `build` runs `prepare`, compiles, and creates the packages

Required tools: `git`, `curl`, `python3`, `gpg`, `flex`, `bison`, `make`, `gcc`, `pahole`, `clang`, `ld.lld`, `rustc`, `bindgen`, and the Rust `core` sources.

The apt repository needs `dpkg-dev`, `apt-utils`, and `gnupg`:

```bash
./kernel/apt/build-repo.sh out/kernel-build/artifacts out/apt-repo
```

Sources, reports, and packages are written to `out/kernel-build`. The directory can be changed with `WORK_ROOT`.

## Packages

| Format | Names |
|---|---|
| Debian/Ubuntu | `linux-image-rem-v2`, `linux-headers-rem-v2`, metapackage `linux-rem-v2`; the same for v3 |
| Fedora/openSUSE | `kernel-rem-v2`, `kernel-headers-rem-v2` |
| Arch | `linux-rem-v2`, `linux-rem-v2-headers` |
| Alpine | `linux-rem-v2`, `linux-rem-v2-headers` |
| Slackware | `kernel-rem-v2`, `kernel-headers-rem-v2` |
| Void | `linux-rem-v2` |
| Gentoo | ebuild `sys-kernel/rem-kernel-v2` |

The other formats use the same `rem-v3` suffix.

## Debian/Ubuntu installation

Choose v2 or v3 from the CPU, not from the brand:

```bash
/lib64/ld-linux-x86-64.so.2 --help | grep supported
```

Then:

```bash
curl -fL -o add-repo.sh https://github.com/ThousandDemonDaggers/linux-rem/releases/download/packages/add-repo.sh
sudo sh add-repo.sh ThousandDemonDaggers/linux-rem v3
sudo apt-get install linux-rem-v3
sudo reboot
```

Use `v2` on machines that only reach v2.

`acpi_call` is a module. Load it with `modprobe acpi_call` when a tool needs `/proc/acpi/call`.

## License

This repository and the packages are under **GPL-2.0**. The text is in [`LICENSE`](LICENSE).

The packages contain the Linux kernel and the CachyOS patches. Anyone who receives the binaries must be able to obtain the corresponding source: the scripts in this repository, the CachyOS tag and commit, the `linux-cachyos` commit used for the config, the `kernel-patches` commit used for the patches, the PikaOS commit when that BORE patch is newer, the BORE patch, the `acpi_call` patch, the vmscan fix, and the config used by the build. Those patches, the two configs, and the two manifests are published with the packages.
