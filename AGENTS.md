# install (openOODA) — Pure-.oo Bootstrap Installer & Release Hub Gate

Version: `2.15.0` (SSOT: `VERSION` / `ooda.pkg`).

`@openOODA/install` is the single entry point for openOODA: the pure-`.oo`
`ooda-install` binary (`cli/main.oo`, `core/ins_*.oo`, `core/sign/minisign.oo`),
the `publish-hub.sh` release publisher, the `pkg/` distro bridges (`apt/`,
`dnf/`, `pacman/`, `winget/`), and the conformance suite (`tests/`, `Makefile`).

## The Contract (fail closed, refuse unsigned)

1. **`ooda-install`** — `curl -fsSL https://openooda.org/install.oo | bash`
   (Linux / Git Bash) or `ooda-install-windows-x86_64.exe` (Windows PE32+).
   Flags: `--help`, `--version`, `--dry-run`, `--yes`, `--profile <name>`,
   `--minimal`, `--desktop`, `--ai`, `--os`, `--prefix <dir>`, `--target <os>`,
   `--pkg <name>`, `--group <name>`, `--no-path`, `--require-minisig`,
   `--selftest-sha`, `--selftest-sig`.
2. **Master SHA256SUMS + Minisign** — fetches `SHA256SUMS` and verifies
   `SHA256SUMS.minisig`/`.sig` against pinned key `039CC46D8F643413`, verifies
   per-asset SHA-256 fail-closed, pre-flights `.tar.gz` entries against `..`
   and absolute paths, and wires `PATH` idempotently unless `--no-path`.
3. **Build & Verify** — `make check build install-bin install-win64 test`.
Git: Commit & push to the configured `origin` remote (SSH :2222); weekly Tue 06:00 HST sync mirrors to GitHub.
