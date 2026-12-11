# `ooda-install` · [CLI]

Pure-.oo openOODA bootstrap installer, minisign/SHA-256 verifier, bundle unpacker, and card cacher.

## Scope & Boundary
- **OWNS**: Bootstrap installation (`--profile`, `--minimal`, `--desktop`, `--ai`, `--os`), minisign/SHA-256, and card caching.
- **DELEGATES**: `ooda-standard` (filesystem, process execution, SHA-256, Ed25519, and CLI feedback).
- **BOUNDARY**: `standalone-binary` (requires `FsRead`, `FsWrite`, `Process`, and `Env` to stage and verify toolchains).

## Quickstart
```sh
ooda-package install ooda-install   # ADR-005 minisign verified (catalog/registry.pub)
ooda-install --dry-run --yes
ooda-install --selftest-sha && ooda-install --selftest-sig
ooda-install --help
```

## Verify, Targets & Security
```sh
make build && make test
```
- **Targets**: `openooda,linux,windows` (`linux` `0 NEEDED`/`0 INTERP`; `openooda`; `windows` PE32+ `CUI .exe` Subsystem=3)
- **Caps (`CapReg64`)**: `FsRead,FsWrite,Process,Env`
- **Purity**: `pure .oo` (`x86_64-openooda`)
- **Manifest**: [`ooda.pkg`](ooda.pkg) · **Docs**: [`AGENTS.md`](AGENTS.md)
- **Links**: [openooda.org](https://openooda.org) · [Issues](https://github.com/openOODA/openOODA/issues) · [LICENSE](LICENSE)
