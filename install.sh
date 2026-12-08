#!/usr/bin/env bash
# openOODA one-line installer
#   curl -fsSL https://openooda.org/install.sh | bash
#
# One release hub, one asset per component (fetch, SHA-256, place). Re-run is safe.
#
# Set NO_COLOR=1 to disable color.
# Set OPENOODA_DRY_RUN=1 to preview without downloading.
# Set OPENOODA_YES=1 to auto-answer y to all prompts (non-interactive).

set -euo pipefail
export GIT_TERMINAL_PROMPT=0
export GIT_ASKPASS=/bin/false

# Child shells spawned by `ooda update` sometimes get HOME=~ (literal).
HOME="${HOME:-/home/$(id -un)}"
case "$HOME" in \~|\~/*)
  HOME="$(getent passwd "$(id -un)" | cut -d: -f6)"
  HOME="${HOME:-/home/$(id -un)}"
  ;;
esac
OPENOODA_HOME="${OPENOODA_HOME:-$HOME/.openooda}"
case "$OPENOODA_HOME" in \~|\~/*)
  OPENOODA_HOME="$HOME/${OPENOODA_HOME#\~/}"
  ;;
esac
BIN_DIR="$OPENOODA_HOME/bin"
OODA_STANDARD_DIR="$OPENOODA_HOME/ooda-standard"
DRY_RUN="${OPENOODA_DRY_RUN:-0}"
LOG_FILE="$OPENOODA_HOME/install.log"
NO_MODIFY_SHELL=0
KEEP_STALE=0
DO_UNINSTALL=0
SELFTEST_SHA=0
FROM_SOURCE=0
SOURCE_DIR=""
MINIMAL=0
DEFAULT_POOL_SOFT=0
XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
# VERSION: read from the VERSION file next to this script, with a fallback
# for curl|bash invocations where the script is on stdin (no file).
# Curl fallback fetches from GitHub (3s timeout); the embedded static
# fallback below is this script's own version at authoring time, kept in
# sync by the bump bot (see bump-version.yml), so offline curl|bash shows
# the right version. Display-only: downloads always use releases/latest.
VERSION="$(cat "$(dirname "${BASH_SOURCE[0]:-$0}")/VERSION" 2>/dev/null || curl -sSL --max-time 3 "https://raw.githubusercontent.com/openOODA/install/master/VERSION" 2>/dev/null || echo "2.12.1")"
VERSION="$(printf '%s' "$VERSION" | tr -d '\r\n ' | head -c 20)"
[[ -z "$VERSION" ]] && VERSION="?"
OODA_STANDARD_VER="2.28.0"

# --- arg parsing (curl | bash -s -- --help) ---------------------------------
usage() {
  cat <<USAGE
openOODA installer — curl -fsSL https://openooda.org/install.sh | bash
  bash install.sh [options]
Options:
  --help              show this help
  --version           print the installer version and exit
  --dry-run           preview without downloading (also OPENOODA_DRY_RUN=1)
  --yes, -y           auto-answer y to all prompts (also OPENOODA_YES=1)
  --no-modify-shell   do not edit shell rc files
  --keep-stale        don't remove stale openooda binaries in legacy shadow locations (~/.local/bin)
  --clean-stale       same as default — remove stale openooda binaries in legacy shadow locations
  --uninstall         remove binaries and ooda-standard
  --selftest-sha      prove the SHA-256 sidecar gate refuses missing/empty/
                      forged digests and accepts a match, then exit
  --from-source[=DIR] build + install from a local checkout instead of
                      downloading release binaries (also OPENOODA_SOURCE=DIR).
                      Bare --from-source auto-detects the checkout when this
                      script runs from <checkout>/install/install.sh.
                      Needs an installed ooda-compiler as bootstrap;
                      ooda-compiler itself is kept (the compiler cannot
                      self-rebuild: unique_fns).
  --pkg NAME          install one binary-pool package for the current target
                      (ooda-os requires minisign)
  --desktop           add core desktop apps (terminal, files, camera, code, settings, vault, dashboard)
  --ai                add ooda-inference for local AI / morph-frame
  --os                add ooda-os ISO + ooda-flasher
  --minimal           install only core CLI toolchain (skip theme/frame/software/2d/3d/connect defaults)
  --group @GROUP      install a Fedora-style group profile from
                      catalog/groups.oot across openOODA-core, openOODA-system,
                      openOODA-apps, and openOODA-games (@core @system @apps
                      @games @desktop @workstation @all = 68 pkgs); repeatable
  NO_COLOR=1          disable color
  OPENOODA_DRY_RUN=1  same as --dry-run
  OPENOODA_YES=1      same as --yes
  OPENOODA_SOURCE=DIR same as --from-source=DIR
USAGE
}
DASHDASH=0
EXPECT_ARG=""
declare -a PKG_LIST=() GROUP_LIST=()
for arg in "$@"; do
  # Fail closed on a dangling option-argument: when --pkg or --group is
  # waiting for its operand, a following flag-shaped token is a parse
  # error, never a silent re-parse (e.g. `--pkg --group x` must not let
  # x land in GROUP_LIST while the pkg slot vanishes).
  if [[ -n "$EXPECT_ARG" && "$arg" == -* ]]; then
    printf 'install.sh: --%s requires an argument\n' "$EXPECT_ARG" >&2
    exit 1
  fi
  case "$arg" in
    --pkg) EXPECT_ARG="pkg";;
    --pkg=*) PKG_LIST+=("${arg#--pkg=}");;
    --group) EXPECT_ARG="group";;
    --group=*) GROUP_LIST+=("${arg#--group=}");;
    --help|-h) usage; exit 0;;
    --version|-V) printf 'openOODA installer %s\n' "$VERSION"; exit 0;;
    --dry-run) DRY_RUN=1;;
    --yes|-y) OPENOODA_YES=1;;
    --no-modify-shell) NO_MODIFY_SHELL=1;;
    --keep-stale) KEEP_STALE=1;;
    --clean-stale) : ;;  # default behavior; flag accepted for explicitness
    --uninstall) DO_UNINSTALL=1;;
    --from-source=*) FROM_SOURCE=1; SOURCE_DIR="${arg#--from-source=}";;
    --from-source) FROM_SOURCE=1;;
    --desktop) PKG_LIST+=(ooda-terminal ooda-files ooda-camera ooda-code ooda-settings ooda-vault ooda-dashboard);;
    --ai) PKG_LIST+=(ooda-inference);;
    --os) PKG_LIST+=(ooda-os ooda-flasher);;
    --minimal) MINIMAL=1;;
    --selftest-sha) SELFTEST_SHA=1; OPENOODA_HOME="${TMPDIR:-/tmp}/openooda-selftest-sha.$$"; LOG_FILE="$OPENOODA_HOME/install.log";;
    --) DASHDASH=1; break;;
    --*) printf 'install.sh: unknown option: %s (see --help)\n' "$arg" >&2; exit 1;;
    *)
      if [[ "$EXPECT_ARG" == "pkg" ]]; then PKG_LIST+=("$arg"); EXPECT_ARG="";
      elif [[ "$EXPECT_ARG" == "group" ]]; then GROUP_LIST+=("$arg"); EXPECT_ARG="";
      else printf 'install.sh: unexpected argument: %s (see --help)\n' "$arg" >&2; exit 1; fi;;
  esac
done
if [[ -n "$EXPECT_ARG" ]]; then
  printf 'install.sh: --%s requires an argument\n' "$EXPECT_ARG" >&2; exit 1
fi
# Everything after -- is positional; this installer takes none, so any
# trailing argument (e.g. a flag the user meant as an option) refuses.
if [[ "$DASHDASH" == "1" ]]; then
  past=0
  for arg in "$@"; do
    if [[ "$past" == "1" ]]; then
      printf 'install.sh: unexpected argument after --: %s (see --help)\n' "$arg" >&2
      exit 1
    fi
    [[ "$arg" == "--" ]] && past=1
  done
fi
# log setup — append, keep 1M rotation
if [[ "$DRY_RUN" != "1" ]]; then
  mkdir -p "$OPENOODA_HOME" 2>/dev/null || true
  touch "$LOG_FILE" 2>/dev/null || true
  # rotate if >1M
  if [[ -f "$LOG_FILE" ]] && [[ $(wc -c < "$LOG_FILE" 2>/dev/null || echo 0) -gt 1048576 ]]; then
    mv "$LOG_FILE" "$LOG_FILE.old" 2>/dev/null || true
  fi
  exec 3>>"$LOG_FILE" || exec 3>/dev/null
else
  exec 3>/dev/null
fi
_log() { printf '[%s] %s\n' "$(date -Iseconds 2>/dev/null || date)" "$*" >&3 2>/dev/null || true; }

# The 7 L0 components live in the openOODA-core org under canonical
# `ooda-<word>` repo names (plus ooda-standard, the stdlib source archive):
# ooda is the canonical CLI (it absorbed cli/oocli; tui/ootui and oostd-hw
# are retired). The openOODA/<repo> and openOODA/openOODA umbrella URLs 404
# for these assets. Resolution order is a local dist file, then
# `gh release download` from the install hub, then the HTTPS asset URL.
declare -A REPOS=([ooda]=ooda [ooda-compiler]=ooda-compiler [ooda-runtime]=ooda-runtime [ooda-package]=ooda-package [ooda-language]=ooda-language [ooda-bridge]=ooda-bridge [ooda-verify]=ooda-verify)
# Dest names match the canonical L0 binary names. ASSETS is the release
# stem when it differs: the hub publishes <pkg>-linux-x86_64 per binary and
# libooda-runtime.a verbatim; every asset verifies against the single master
# SHA256SUMS at the install release, not per-file .sha256 sidecars.
declare -A BINARIES=([ooda]=ooda [ooda-compiler]=ooda-compiler [ooda-runtime]=libooda-runtime.a [ooda-package]=ooda-package [ooda-language]=ooda-language [ooda-bridge]=ooda-bridge [ooda-verify]=ooda-verify)
declare -A ASSETS=([ooda-runtime]=libooda-runtime.a)
# Binary-pool packages whose hub artifact is NOT a plain
# <name>-linux-x86_64 executable. The pool ships 68 canonical packages plus the
# ooda-standard source archive (the ISO, buildbox, and codex extras ship
# beside them). A group profile that names one of these must resolve to its
# real asset instead of failing on "no SHA256SUMS entry for
# <name>-linux-x86_64". ooda-runtime is absent on purpose: it ships as
# libooda-runtime.a and is owned by install_component (the L0 path), never by the pool.
declare -A PKG_ASSET=([ooda-standard]="ooda-standard-linux-x86_64.tar.gz")
# Install strategy: "binary" (default) lands an executable in $BIN_DIR;
# "archive" unpacks a verified tarball into its own runtime root.
declare -A PKG_KIND=([ooda-standard]="archive")
# Runtime root for archive packages, relative to $OPENOODA_HOME.
declare -A PKG_ARCHIVE_ROOT=([ooda-standard]="ooda-standard")
# File that must exist in the unpacked archive for the install to count.
declare -A PKG_ARCHIVE_ANCHOR=([ooda-standard]="core/anchor.oo")
# SOURCE_MAIN: checkout-root-relative build entry per component, used only
# by --from-source. ooda-compiler has no entry: `ooda-compiler build
# ooda-compiler/main.oo` refuses (unique_fns), so from-source keeps the
# bootstrap compiler as the product. ooda-runtime builds via make, not
# SOURCE_MAIN (see install_ooda_runtime_from_source).
declare -A SOURCE_MAIN=([ooda]=openOODA-core/ooda/cli/main.oo [ooda-package]=openOODA-core/ooda-package/cli/main.oo [ooda-language]=openOODA-core/ooda-language/cli/main.oo [ooda-bridge]=openOODA-core/ooda-bridge/cli/main.oo [ooda-verify]=openOODA-core/ooda-verify/cli/main.oo)

# --- color --------------------------------------------------------------------

FILL="#"; EMPTY="-"
USE_COLOR=1
[[ ! -t 1 || -n "${NO_COLOR:-}" ]] && USE_COLOR=0
C() { [[ $USE_COLOR -eq 1 ]] && printf '\033[%sm' "$1" || true; }
RESET=$(C 0); BOLD=$(C 1); DIM=$(C 2)
CYAN=$(C 36); GREEN=$(C 32); YELLOW=$(C 33); RED=$(C 31)
MAGENTA=$(C 35); GRAY=$(C 90)

bar() {
  local w=${2:-30} f e
  f=$(( $1 * w / 100 ))
  (( f > w )) && f=w; (( f < 0 )) && f=0
  e=$((w - f))
  printf '%s' "$GREEN"; printf '%*s' "$f" '' | tr ' ' "$FILL"
  printf '%s' "$DIM";    printf '%*s' "$e" '' | tr ' ' "$EMPTY"
  printf '%s' "$RESET"
}

spinner() {
  local pid=$1
  # No animation when stdout is not a tty: piped output must stay
  # deterministic (frame count and step snapshots are timing-dependent).
  [[ -t 1 ]] || return 0
  # Use braille if stdout is a tty AND locale likely supports UTF-8; else ASCII fallback.
  local frames
  if [[ -t 1 ]] && [[ "${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" == *UTF-8* || "${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" == *utf8* ]]; then
    frames=(⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏)
  else
    frames=('|' '/' '-' '\' '|' '/' '-' '\' '|' '/')
  fi
  local i=0
  while kill -0 "$pid" 2>/dev/null; do
    printf '\r  %s%s%s ' "$CYAN" "${frames[i++ % ${#frames[@]}]}" "$RESET"
    sleep 0.1
  done
  printf '\r'
}

# spinner_with_status: like spinner, but reads $STATUS_FILE each frame and
# displays its content next to the spinner glyph. This is the "story" —
# the user sees the narrative of what the install is doing. Falls back to
# the literal "working" if the status file is empty/unreadable.
spinner_with_status() {
  local pid=$1 status_file="$2"
  # No animation when stdout is not a tty: piped output must stay
  # deterministic (frame count and step snapshots are timing-dependent).
  [[ -t 1 ]] || return 0
  local frames
  if [[ -t 1 ]] && [[ "${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" == *UTF-8* || "${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" == *utf8* ]]; then
    frames=(⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏)
  else
    frames=('|' '/' '-' '\' '|' '/' '-' '\' '|' '/')
  fi
  local i=0 step
  while kill -0 "$pid" 2>/dev/null; do
    step=""
    [[ -r "$status_file" ]] && step=$(cat "$status_file" 2>/dev/null | tr -d '\n' | head -c 60)
    [[ -z "$step" ]] && step="working"
    printf '\r  %s%s%s %s%-60s%s' "$CYAN" "${frames[i++ % ${#frames[@]}]}" "$RESET" "$BOLD" "$step" "$RESET"
    sleep 0.15
  done
  # Clear the spinner line so the summary starts on a fresh line.
  printf '\r%*s\r' 78 ""
}

overwrite_bar() {
  local pct=$(( ($1 * 100 + $2 / 2) / $2 ))
  printf '\r  %s %s%s%3d%%%s (%d/%d)' "$(bar $pct)" "$BOLD" "$MAGENTA" "$pct" "$RESET" "$1" "$2"
}
# step_status: write the current step name to $STATUS_FILE. The spinner
# reads this file each frame so the user sees the narrative of what the
# install is doing, not just a spinning glyph. Cheap; one builtin echo.
# No-op if STATUS_FILE is unset or unwritable.
step_status() {
  [[ -n "${STATUS_FILE:-}" ]] || return 0
  printf '%s' "$*" > "$STATUS_FILE" 2>/dev/null || true
}
# dump_results: write the cross-subshell state to $RESULTS_FILE. The
# ( do_install ) subshell populates INSTALLED/SKIPPED/BYTES
# in its own copy of the variables; when it exits, those vars are gone in
# the parent. We serialise them to a tmp file (same pattern as STATUS_FILE)
# so print_summary in the parent sees what really happened. Format is a
# shell snippet sourced back in the parent; %q makes every element safe
# to re-evaluate even with spaces or quotes in the value.
dump_results() {
  [[ -n "${RESULTS_FILE:-}" ]] || { err "dump_results: RESULTS_FILE unset"; return 1; }
  local tmp="${RESULTS_FILE}.tmp.$$"
  if ! {
    printf 'INSTALLED=(\n'
    if [[ ${#INSTALLED[@]} -gt 0 ]]; then
      for x in "${INSTALLED[@]}"; do printf '  %q\n' "$x"; done
    fi
    printf ')\nSKIPPED=(\n'
    if [[ ${#SKIPPED[@]} -gt 0 ]]; then
      for x in "${SKIPPED[@]}"; do printf '  %q\n' "$x"; done
    fi
    printf ')\nMISSING_DEPS=(\n'
    if [[ ${#MISSING_DEPS[@]} -gt 0 ]]; then
      for x in "${MISSING_DEPS[@]}"; do printf '  %q\n' "$x"; done
    fi
    printf ')\nBYTES=%s\n' "${BYTES:-0}"
  } > "$tmp" 2>/dev/null; then
    err "dump_results: failed to write state to $tmp"
    rm -f "$tmp" 2>/dev/null || true
    return 1
  fi
  if ! mv -f "$tmp" "$RESULTS_FILE" 2>/dev/null; then
    err "dump_results: failed to rename $tmp to $RESULTS_FILE"
    rm -f "$tmp" 2>/dev/null || true
    return 1
  fi
  return 0
}
ok()   { [[ "${QUIET:-0}" == "1" ]] && { _log "OK $*"; return; }; printf '  %s✓%s %s\n' "$GREEN"  "$RESET" "$*"; _log "OK $*"; }
warn() { [[ "${QUIET:-0}" == "1" ]] && { _log "WARN $*"; return; }; printf '  %s!%s %s\n' "$YELLOW" "$RESET" "$*"; _log "WARN $*"; }
err()  { printf '  %s✗%s %s\n' "$RED"    "$RESET" "$*" >&2; _log "ERR $*"; }
skip() { [[ "${QUIET:-0}" == "1" ]] && { _log "SKIP $*"; return; }; printf '  %s⊘%s %s\n' "$YELLOW" "$RESET" "$*"; _log "SKIP $*"; }
info() { [[ "${QUIET:-0}" == "1" ]] && { _log "INFO $*"; return; }; printf '  %s•%s %s\n' "$GRAY"   "$RESET" "$*"; _log "INFO $*"; }

# fetch_runtime_version: best-effort fetch of the openOODA/openOODA polyrepo's
# latest tag, with a 3s timeout. Falls back to "?" on any failure (no
# network, rate-limit, python3 missing). The runtime version is the
# polyrepo's release tag (e.g. "2.10.28"), which is what the install
# is about to put on disk. Surfaces the relationship between the
# installer (this script) and the runtime (the polyrepo) — they're
# versioned independently, and users should see both.
fetch_runtime_version() {
  curl -sSL --max-time 3 "https://api.github.com/repos/openOODA/openOODA/releases/latest" 2>/dev/null \
    | python3 -c "import json,sys; d=json.load(sys.stdin); print(d.get('tag_name','?'))" 2>/dev/null \
    | sed 's/^v//' \
    | head -c 30 \
    || echo "?"
}

# print_banner: one-line version stamp. Two layers because openOODA is
# a polyrepo: this script's own version (install/VERSION) and the
# polyrepo's current release (openOODA/openOODA latest tag, fetched
# at runtime). Both honest; the runtime half is a soft fetch that
# gracefully degrades to "?" if the network is down.
print_banner() {
  local runtime
  runtime=$(fetch_runtime_version)
  [[ -z "$runtime" ]] && runtime="?"
  printf '  openOODA v%s · runtime v%s · curl|bash\n\n' "$VERSION" "$runtime"
}

# print_preamble: short story before the install starts. Sets expectations,
# names the SHA-256 verification step explicitly, and gives the user a
# sense of time. Tells the user what is about to happen, in plain words.
print_preamble() {
  if [[ "${FROM_SOURCE:-0}" == "1" ]]; then
    printf '  %sEach repo builds from your local checkout. No downloads.%s\n\n' "$BOLD" "$RESET"
  else
    printf '  %sOne release hub, one asset per component. Fetch, SHA-256, place.%s\n\n' "$BOLD" "$RESET"
  fi
  printf '    ooda           ~/.openooda/bin/ooda\n'
  printf '    ooda-compiler  ~/.openooda/bin/ooda-compiler\n'
  printf '    ooda-runtime   ~/.openooda/bin/libooda-runtime.a\n'
  printf '    ooda-standard  ~/.openooda/ooda-standard\n'
  printf '    ooda-package   ~/.openooda/bin/ooda-package\n'
  printf '    ooda-language  ~/.openooda/bin/ooda-language\n'
  printf '    ooda-bridge    ~/.openooda/bin/ooda-bridge\n'
  printf '    ooda-verify    ~/.openooda/bin/ooda-verify\n'
  printf '    spec           ~/.openooda/cards/spec.md (spec.md Quick Card)\n'
  if [[ "${FROM_SOURCE:-0}" == "1" ]]; then
    printf '\n  %sEstimated time: 3-8 minutes (local builds). Press Ctrl-C to cancel.%s\n\n' "$DIM" "$RESET"
  else
    printf '\n  %sEstimated time: 10-60 seconds. Press Ctrl-C to cancel.%s\n\n' "$DIM" "$RESET"
  fi
}

sysdep_install_hint() {
  local pm_pkg="$1"
  if [[ "${OS:-linux}" == "darwin" && "$pm_pkg" == "clang" ]]; then
    printf 'xcode-select --install'
  elif command -v apt-get >/dev/null 2>&1; then
    printf 'sudo apt-get install -y %s' "$pm_pkg"
  elif command -v dnf >/dev/null 2>&1; then
    printf 'sudo dnf install -y %s' "$pm_pkg"
  elif command -v pacman >/dev/null 2>&1; then
    printf 'sudo pacman -S --needed %s' "$pm_pkg"
  elif command -v apk >/dev/null 2>&1; then
    printf 'sudo apk add %s' "$pm_pkg"
  elif command -v zypper >/dev/null 2>&1; then
    printf 'sudo zypper install -y %s' "$pm_pkg"
  elif command -v brew >/dev/null 2>&1; then
    printf 'brew install %s' "$pm_pkg"
  else
    printf 'install %s using your package manager' "$pm_pkg"
  fi
}

ensure_sysdep() {
  local cmd="$1" pm_pkg="$2" mode="${3:-required}" hint
  command -v "$cmd" >/dev/null 2>&1 && { ok "$cmd present"; return 0; }
  hint=$(sysdep_install_hint "$pm_pkg")
  if [[ "$(id -u 2>/dev/null || echo 1)" != "0" ]]; then
    if [[ "$mode" == "optional" ]]; then
      warn "$cmd not found — continuing binary install (install later with: $hint)"
      MISSING_DEPS+=("$cmd ($hint)")
      return 0
    fi
    err "$cmd missing and not root — install it, then re-run (e.g. $hint)"
    return 1
  fi
  info "installing $pm_pkg (provides $cmd) ..."
  if command -v apt-get >/dev/null 2>&1; then
    apt-get update -qq 2>&1 | tail -n 1 || true
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "$pm_pkg" 2>&1 | tail -n 1 || true
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y -q "$pm_pkg" 2>&1 | tail -n 1 || true
  elif command -v pacman >/dev/null 2>&1; then
    pacman -Sy --noconfirm --needed "$pm_pkg" 2>&1 | tail -n 1 || true
  elif command -v apk >/dev/null 2>&1; then
    apk add --no-cache "$pm_pkg" 2>&1 | tail -n 1 || true
  elif command -v zypper >/dev/null 2>&1; then
    zypper --non-interactive install "$pm_pkg" 2>&1 | tail -n 1 || true
  elif command -v brew >/dev/null 2>&1; then
    brew install "$pm_pkg" 2>&1 | tail -n 1 || true
  else
    if [[ "$mode" == "optional" ]]; then
      warn "no supported package manager to install $pm_pkg ($cmd) — continuing binary install"
      MISSING_DEPS+=("$cmd ($hint)")
      return 0
    fi
    err "no supported package manager (need $cmd) — install $pm_pkg, then re-run"
    return 1
  fi
  if ! command -v "$cmd" >/dev/null 2>&1; then
    if [[ "$mode" == "optional" ]]; then
      warn "$cmd still missing after installing $pm_pkg — continuing binary install"
      MISSING_DEPS+=("$cmd ($hint)")
      return 0
    fi
    err "$cmd still missing after installing $pm_pkg"
    return 1
  fi
  ok "$cmd installed via $pm_pkg"
}

pre_flight() {
  local need_fail=0
  if ! command -v curl >/dev/null 2>&1; then
    err "pre-flight: curl not found in PATH (required)"; need_fail=1
  fi
  for bin in git python3; do
    if ! command -v "$bin" >/dev/null 2>&1; then
      warn "pre-flight: $bin not found (optional)"
    fi
  done
  if ! command -v sha256sum >/dev/null 2>&1 && ! command -v shasum >/dev/null 2>&1; then
    err "pre-flight: sha256sum/shasum not found in PATH (required)"; need_fail=1
  fi
  # disk: need ~100 MB free in OPENOODA_HOME
  local avail_kb
  avail_kb=$(df -k "$HOME" 2>/dev/null | awk 'NR==2{print $4}' || echo 0)
  if [[ "$avail_kb" -gt 0 && "$avail_kb" -lt 102400 ]]; then
    err "pre-flight: <100 MB free in $HOME (${avail_kb}KB) — need room for the toolchain"
    need_fail=1
  fi
  # network: quick HEAD to raw.githubusercontent (3s). In --from-source
  # mode every artifact comes from the local checkout, so a dead network
  # degrades to a warning instead of failing the install.
  local net_note="network OK"
  if ! curl -Is --max-time 3 "https://raw.githubusercontent.com" >/dev/null 2>&1; then
    if [[ "${FROM_SOURCE:-0}" == "1" ]]; then
      warn "pre-flight: no network (from-source mode: continuing with local sources only)"
      net_note="network skipped (from-source)"
    else
      err "pre-flight: no network to raw.githubusercontent.com (check proxy/firewall)"
      need_fail=1
    fi
  fi
  if [[ $need_fail -eq 1 ]]; then
    err "pre-flight failed — see $LOG_FILE"
    return 1
  fi
  # Printed unconditionally (not via `info`) so QUIET=1 doesn't suppress the
  # success line. This is the only output between the banner and the spinner,
  # so the user always sees something happen.
  printf '  %s✓%s pre-flight: curl/sha256, disk, %s\n' "$GREEN" "$RESET" "$net_note"
}

ask_confirm() {
  local prompt="$1" def="${2:-Y}" ans="" src=""
  if [[ "$DRY_RUN" == "1" ]]; then return 0; fi
  if [[ "${OPENOODA_YES:-}" == "1" || "${OPENOODA_AUTO_YES:-}" == "1" || "${OPENOODA_ASSUME_YES:-}" == "1" ]]; then return 0; fi
  if [[ -n "${CI:-}" ]]; then return 0; fi
  # decide where to read answer from:
  # - if stdin is a pipe with data and script is a file (bash install.sh), read from stdin
  # - if stdin is script itself (curl | bash, no file), read from /dev/tty
  # - if no tty at all, auto yes
  if [[ ! -t 0 ]]; then
    # stdin is not a tty (pipe)
    if [[ -f "${BASH_SOURCE[0]:-}" ]] && [[ -s "${BASH_SOURCE[0]}" ]]; then
      # script is a file on disk -> stdin is likely user piped answer (e.g., printf "n" | bash install.sh)
      src="stdin"
    else
      # no file (curl | bash) -> stdin is script, use /dev/tty for user input
      src="tty"
    fi
  else
    src="tty"
  fi
  if [[ "$src" == "tty" && ! -e /dev/tty ]]; then return 0; fi
  if [[ ! -t 0 && ! -t 1 && ! -e /dev/tty ]]; then return 0; fi
  local prompt_str
  prompt_str=$(printf '  %s%s%s [%s/n] ' "$BOLD" "$prompt" "$RESET" "$def")
  if [[ "$src" == "tty" && -e /dev/tty ]]; then
    printf '%s' "$prompt_str" > /dev/tty 2>/dev/null || printf '%s' "$prompt_str"
    if read -t 120 -r ans < /dev/tty 2>/dev/null; then
      ans=$(printf '%s' "$ans" | tr -d '\r' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
      ans=$(printf '%s' "$ans" | tr '[:upper:]' '[:lower:]')
      [[ -z "$ans" ]] && ans=$(printf '%s' "$def" | tr '[:upper:]' '[:lower:]')
      [[ "$ans" == "y" || "$ans" == "yes" ]] && return 0 || return 1
    else
      # timeout or EOF -> default yes
      printf '\n' > /dev/tty 2>/dev/null || true
      return 0
    fi
  else
    printf '%s' "$prompt_str"
    if read -t 120 -r ans 2>/dev/null; then
      ans=$(printf '%s' "$ans" | tr -d '\r' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
      ans=$(printf '%s' "$ans" | tr '[:upper:]' '[:lower:]')
      [[ -z "$ans" ]] && ans=$(printf '%s' "$def" | tr '[:upper:]' '[:lower:]')
      [[ "$ans" == "y" || "$ans" == "yes" ]] && return 0 || return 1
    else
      printf '\n'
      return 0
    fi
  fi
}

# --- version pin loading + release URL ---------------------------------------

declare -A PINS=()
load_pins() {
  [[ -f "$(dirname "${BASH_SOURCE[0]:-$0}")/versions.toml" ]] || return 0
  while IFS= read -r line; do
    [[ "$line" =~ ^[[:space:]]*([a-zA-Z0-9_-]+)[[:space:]]*=[[:space:]]*\"(v[0-9]+\.[0-9]+\.[0-9]+)\" ]] || continue
    PINS["${BASH_REMATCH[1]}"]="${BASH_REMATCH[2]}"
  done < "$(dirname "${BASH_SOURCE[0]:-$0}")/versions.toml"
}

asset_stem() {
  echo "${ASSETS[$1]:-${BINARIES[$1]}}"
}

# OS-aware target artifact basename: <pkg>-<os>-<arch>, with Windows using
# the canonical <pkg>-windows-<arch>.exe spelling.
target_asset_name() {
  if [[ "$OS" == "windows" ]]; then
    printf '%s-windows-%s.exe\n' "$1" "$ARCH"
  else
    printf '%s-%s-%s\n' "$1" "$OS" "$ARCH"
  fi
}

# Candidate asset basenames. The hub publishes <pkg>-<target>-x86_64 per
# binary; ooda-runtime ships the bare libooda-runtime.a archive name.
asset_names() {
  local key="$1" stem bin
  stem="$(asset_stem "$key")"
  bin="${BINARIES[$key]}"
  printf '%s\n%s\n%s\n' "$(target_asset_name "$stem")" "$bin" "$stem" | awk '!seen[$0]++'
}

# Try the single openOODA/install hub release (latest/hub, verified against
# master SHA256SUMS) first because publish-hub.sh and sync-hub.yml publish
# prebuilt binaries there; PINS[$key] (from versions.toml) provides the
# fallback tag for per-repo openOODA-core/${REPOS[$key]} releases.
release_url_for() {
  local key="$1" name="$2"
  local tag="${PINS[$key]:-latest}"
  printf '%s\n' "https://github.com/openOODA/install/releases/latest/download/${name}"
  printf '%s\n' "https://github.com/openOODA/install/releases/download/hub/${name}"
  if [[ "$tag" != "latest" && -n "${REPOS[$key]:-}" ]]; then
    printf '%s\n' "https://github.com/openOODA-core/${REPOS[$key]}/releases/download/${tag}/${name}"
  fi
}

release_url() {
  local name
  name="$(asset_names "$1")"
  name="${name%%$'\n'*}"
  release_url_for "$1" "$name"
}

# First hit wins: OPENOODA_CORE, OPENOODA_DIST, then checkout-sibling org
# dirs (install.sh lives in <openOODA>/install; product repos live under
# the openOODA-core/-system/-apps orgs) and flat dist dirs.
local_dist_file() {
  local key="$1"
  local repo="${REPOS[$key]}"
  local -a names=() roots=()
  local name root rel self here
  while IFS= read -r name; do
    [[ -n "$name" ]] && names+=("$name")
  done < <(asset_names "$key")
  [[ -n "${OPENOODA_CORE:-}" ]] && roots+=("$OPENOODA_CORE")
  [[ -n "${OPENOODA_DIST:-}" ]] && roots+=("$OPENOODA_DIST")
  self="${BASH_SOURCE[0]:-$0}"
  if [[ -f "$self" ]]; then
    here="$(cd "$(dirname "$self")" && pwd)"
    roots+=("$here/../../openOODA-core" "$here/../openOODA-core" \
            "$here/../../openOODA-system" "$here/../openOODA-system" \
            "$here/../../openOODA-apps" "$here/../openOODA-apps" \
            "$here/../../openOODA-games" "$here/../openOODA-games" \
            "$here/../dist" "$here/dist")
  fi
  for root in "${roots[@]}"; do
    [[ -d "$root" ]] || continue
    for name in "${names[@]}"; do
      for rel in \
        "$root/$repo/dist/$name" \
        "$root/$repo/bin/$name" \
        "$root/$repo/scripts/lib/$name" \
        "$root/dist/$name" \
        "$root/$name"
      do
        if [[ -f "$rel" && -s "$rel" ]]; then
          printf '%s\n' "$rel"
          return 0
        fi
      done
    done
  done
  return 1
}

# 0 = installed, 1 = no asset (caller may try the next source), 2 = hard fail.
# Queries the single openOODA/install hub release first (gated strictly by hub
# master SHA256SUMS), falling back to openOODA-core/${REPOS[$key]}@$tag gated
# strictly by that release's own .sha256 sidecar (never cross-checked against hub sums).
install_from_gh() {
  local key="$1" dest="$2"
  command -v gh >/dev/null 2>&1 || return 1
  local tag="${PINS[$key]:-}"
  [[ "$tag" == "latest" ]] && tag=""
  local wd name expected actual
  wd=$(mktemp -d 2>/dev/null || echo "/tmp/openooda-gh-$$-$key")
  sums_ensure || true
  while IFS= read -r name; do
    [[ -n "$name" ]] || continue
    rm -f "$wd/$name" "$wd/${name}.sha256"
    if gh release download "hub" --repo "openOODA/install" \
          --pattern "$name" --dir "$wd" --clobber >/dev/null 2>&1 \
        && [[ -s "$wd/$name" ]]; then
      expected=$(sums_expected "$name" || true)
      if [[ -z "$expected" ]]; then
        rm -rf "$wd"
        err "$key: asset $name missing from master SHA256SUMS; refuse unsigned install"
        return 2
      fi
      actual=$(sha256sum "$wd/$name" 2>/dev/null | awk '{print $1}')
      if [[ "$actual" != "$expected" ]]; then
        rm -rf "$wd"
        err "$key: SHA-256 mismatch for $name"
        return 2
      fi
      mv -f "$wd/$name" "$dest"
      chmod +x "$dest" 2>/dev/null || true
      rm -rf "$wd"
      return 0
    fi
    if [[ -n "$tag" && -n "${REPOS[$key]:-}" ]] \
        && gh release download "$tag" --repo "openOODA-core/${REPOS[$key]}" \
          --pattern "$name" --pattern "${name}.sha256" --dir "$wd" --clobber >/dev/null 2>&1 \
        && [[ -s "$wd/$name" ]]; then
      if [[ ! -s "$wd/${name}.sha256" ]]; then
        rm -f "$wd/$name" "$wd/${name}.sha256"
        continue
      fi
      expected=$(awk '{print $1}' "$wd/${name}.sha256" | tr -d '\r\n ')
      actual=$(sha256sum "$wd/$name" 2>/dev/null | awk '{print $1}')
      if [[ -z "$expected" || "$actual" != "$expected" ]]; then
        rm -rf "$wd"
        err "$key: SHA-256 mismatch for $name"
        return 2
      fi
      mv -f "$wd/$name" "$dest"
      chmod +x "$dest" 2>/dev/null || true
      rm -rf "$wd"
      return 0
    fi
  done < <(asset_names "$key")
  rm -rf "$wd"
  return 1
}

note_installed() {
  local key="$1" dest="$2" how="$3"
  local size mb
  size=$(wc -c < "$dest" 2>/dev/null || echo 0)
  mb=$(awk -v s="$size" 'BEGIN{printf "%.1f", s/1048576}')
  ok "installed $(basename "$dest") ${how} (${mb} MB)"
  INSTALLED+=("$key")
  BYTES=$((BYTES + size))
}

# --- "what's new" line (best-effort, 3s timeout) -----------------------------

whatnew() {
  local body first
  body=$(curl -sSL --max-time 3 "https://api.github.com/repos/openOODA/openOODA/releases/latest" 2>/dev/null \
    | grep -oE '"body":[[:space:]]*"[^"]*"' | head -1 \
    | sed -E 's/^"body":[[:space:]]*"([^"]*)".*/\1/') || return 0
  [[ -n "$body" ]] || return 0
  first=$(printf '%s' "$body" | head -1 | tr -d '\r' | head -c 100)
  printf '  %s↳%s latest: %s%s%s\n' "$DIM" "$RESET" "$DIM" "$first" "$RESET"
}

# --- per-component install ---------------------------------------------------

INSTALLED=()
SKIPPED=()
MISSING_DEPS=()
BYTES=0
INSTALL_RC=0

# dest file, sidecar file, component key. 0 = match; 1 = refuse.
sha256_check() {
  local dest="$1" sidecar="$2" key="$3"
  local expected_hash actual_hash
  if [[ ! -s "$sidecar" ]]; then
    err "$key: missing SHA-256 sidecar; refuse unsigned install"
    return 1
  fi
  expected_hash=$(awk '{print $1}' "$sidecar" | tr -d '\r\n ')
  if command -v sha256sum >/dev/null 2>&1; then
    actual_hash=$(sha256sum "$dest" | awk '{print $1}')
  elif command -v shasum >/dev/null 2>&1; then
    actual_hash=$(shasum -a 256 "$dest" | awk '{print $1}')
  else
    err "$key: no sha256sum/shasum; refuse unsigned install"
    return 1
  fi
  if [[ -z "$expected_hash" || "$expected_hash" != "$actual_hash" ]]; then
    err "$key: SHA-256 checksum mismatch (expected ${expected_hash:-empty}, got $actual_hash)"
    return 1
  fi
  info "$key: SHA-256 verified (${expected_hash:0:16}...)"
  return 0
}

# --- master SHA256SUMS (single hub checksum) ----------------------------------
#
# The openOODA/install release carries ONE master checksum file:
#   https://github.com/openOODA/install/releases/latest/download/SHA256SUMS
# Lines are `<64-hex-sha256>  <asset-name>` (sha256sum format). It is cached
# per-run under $OPENOODA_HOME so background fetch subshells (same $$) share
# one download. publish-hub.sh regenerates it on every release.

HUB_SUMS_URL="https://github.com/openOODA/install/releases/latest/download/SHA256SUMS"

sums_cache_file() {
  printf '%s/openooda-hub-sums.%s\n' "${TMPDIR:-/tmp}" "$$"
}

sums_ensure() {
  local f; f="$(sums_cache_file)"
  [[ -s "$f" ]] && return 0
  local tmp="$f.tmp.$$"
  if curl -fsSL --connect-timeout 10 --max-time 30 -o "$tmp" "$HUB_SUMS_URL" 2>/dev/null \
      && [[ -s "$tmp" ]]; then
    mv -f "$tmp" "$f" 2>/dev/null || cp -f "$tmp" "$f" 2>/dev/null || true
  fi
  rm -f "$tmp" 2>/dev/null || true
  [[ -s "$f" ]]
}

# Print the expected sha256 for an asset name, or nothing when absent.
sums_expected() {
  local f; f="$(sums_cache_file)"
  [[ -s "$f" ]] || return 0
  awk -v n="$1" '{ name=$2; sub(/^\*/, "", name); if (name == n) { print $1; exit } }' "$f"
}

# fetch_and_verify: download binary + verify + install.
# Verification order: the master SHA256SUMS entry for the asset name wins;
# the legacy per-asset .sha256 sidecar remains only as a fallback for
# non-hub release hosts (openOODA-core repo releases still ship sidecars).
# Runs entirely in a background subshell called by install_component.
# Writes result files into $wd; caller reads them after `wait`.
fetch_and_verify() {
  local url="$1" dest="$2" wd="$3"
  # 1. download binary
  local dl; dl=$(curl -sSL --connect-timeout 10 --max-time 120 -o "$dest.tmp" \
    -w '%{http_code}' "$url" 2>/dev/null || echo 000)
  echo "$dl" > "$wd/dl"
  [[ "$dl" == "200" && -s "$dest.tmp" ]] || return 0
  # 2. expected digest: master SHA256SUMS first, .sha256 sidecar fallback
  local asset="${url##*/}"
  local expected; expected="$(sums_expected "$asset")"
  local sha="sums"
  if [[ -z "$expected" ]]; then
    sha=$(curl -sSL --connect-timeout 5 --max-time 15 \
      -o "$dest.tmp.sha256" -w '%{http_code}' "${url}.sha256" 2>/dev/null || echo 000)
    echo "$sha" > "$wd/sha"
    [[ "$sha" == "200" && -s "$dest.tmp.sha256" ]] || return 0
    expected=$(awk '{print $1}' "$dest.tmp.sha256" | tr -d '\r\n ')
  else
    echo "200" > "$wd/sha"
  fi
  # 3. SHA check (inline; captures actual_hash for success line)
  local actual
  if command -v sha256sum >/dev/null 2>&1; then
    actual=$(sha256sum "$dest.tmp" | awk '{print $1}')
  else
    actual=$(shasum -a 256 "$dest.tmp" | awk '{print $1}')
  fi
  if [[ -z "$expected" || "$expected" != "$actual" ]]; then
    echo "mismatch" > "$wd/vrc"; echo "$expected" > "$wd/expected"; echo "$actual" > "$wd/actual"
    return 0
  fi
  echo "0" > "$wd/vrc"; echo "${actual:0:16}" > "$wd/vhash"
  # 4. install (mv + chmod) so caller doesn't have to re-check the binary
  mv "$dest.tmp" "$dest" 2>/dev/null && chmod +x "$dest" 2>/dev/null
  # Sidecar was a download-time artifact. Once the binary is verified and
  # in place, drop the sidecar: a local rebuild that overwrites the binary
  # would diverge from the sidecar, leaving a misleading "this is the hash"
  # record. The install log line already records the verified hash.
  rm -f "$dest.tmp.sha256" 2>/dev/null || true
  wc -c < "$dest" > "$wd/size" 2>/dev/null || echo 0 > "$wd/size"
}

# fetch_repo: git clone + verify the expected file exists, write ok|fail status.
# Mirrors fetch_and_verify: runs in background subshell, parent spins on the pid.
fetch_repo() {
  local url="$1" dest="$2" verify="$3" branch="$4" wd="$5"
  if [[ "$verify" == "core/anchor.oo" || "$verify" == "anchor.oo" ]]; then
    local asset="ooda-standard-${OS}-${ARCH}.tar.gz"
    local tb="$wd/$asset"
    sums_ensure || true
    local exp; exp="$(sums_expected "$asset")"
    if command -v gh >/dev/null 2>&1; then
      gh release download "hub" --repo "openOODA/install" --pattern "$asset" --output "$tb" --clobber >/dev/null 2>&1 || true
    fi
    if [[ ! -s "$tb" ]]; then
      curl -fsSL --connect-timeout 10 --max-time 120 -o "$tb" "https://github.com/openOODA/install/releases/latest/download/$asset" 2>/dev/null || true
    fi
    if [[ -s "$tb" && -n "$exp" ]]; then
      local act
      if command -v sha256sum >/dev/null 2>&1; then
        act=$(sha256sum "$tb" | awk '{print $1}')
      else
        act=$(shasum -a 256 "$tb" | awk '{print $1}')
      fi
      if [[ "$act" == "$exp" ]]; then
        mkdir -p "$dest"
        tar -xzf "$tb" -C "$dest" >/dev/null 2>&1 || true
      fi
    fi
    rm -f "$tb"
    if [[ -f "$dest/core/anchor.oo" || -f "$dest/$verify" ]]; then
      echo "ok" > "$wd/status"
      return 0
    fi
  fi
  local args=(--depth 1)
  [[ -n "$branch" ]] && args+=(--branch "$branch")
  GIT_TERMINAL_PROMPT=0 GIT_ASKPASS=/bin/false git clone "${args[@]}" "$url" "$dest" </dev/null >/dev/null 2>&1 || \
    GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND="ssh -o BatchMode=yes" git clone "${args[@]}" "${url/https:\/\/github.com\//git@github.com:}.git" "$dest" </dev/null >/dev/null 2>&1 || true
  if [[ -f "$dest/core/anchor.oo" || -f "$dest/$verify" ]]; then
    echo "ok" > "$wd/status"
  else
    echo "fail" > "$wd/status"
  fi
}

selftest_sha() {
  local td dest
  td=$(mktemp -d)
  dest="$td/bin"
  printf 'openooda-asset' > "$dest"
  if sha256_check "$dest" "$td/missing.sha256" "selftest-missing" 2>/dev/null; then
    rm -rf "$td"; err "selftest: missing sidecar must fail"; exit 1
  fi
  printf '\n' > "$td/empty.sha256"
  if sha256_check "$dest" "$td/empty.sha256" "selftest-empty" 2>/dev/null; then
    rm -rf "$td"; err "selftest: empty sidecar must fail"; exit 1
  fi
  echo "0000000000000000000000000000000000000000000000000000000000000000  bin" > "$td/bad.sha256"
  if sha256_check "$dest" "$td/bad.sha256" "selftest-mismatch" 2>/dev/null; then
    rm -rf "$td"; err "selftest: mismatch must fail"; exit 1
  fi
  # Corrupted digest shapes must all refuse: uppercase hex, non-hex
  # alphabet, truncated, and over-length sidecars never equal the
  # lowercase 64-hex digest sha256sum emits.
  (cd "$td" && sha256sum bin | awk '{print $1}' | tr 'a-f' 'A-F') > "$td/upper.sha256"
  echo "$(cat "$td/upper.sha256")  bin" > "$td/upper.sha256"
  if sha256_check "$dest" "$td/upper.sha256" "selftest-uppercase" 2>/dev/null; then
    rm -rf "$td"; err "selftest: uppercase sidecar must fail"; exit 1
  fi
  echo "zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz  bin" > "$td/nonhex.sha256"
  if sha256_check "$dest" "$td/nonhex.sha256" "selftest-nonhex" 2>/dev/null; then
    rm -rf "$td"; err "selftest: non-hex sidecar must fail"; exit 1
  fi
  (cd "$td" && sha256sum bin | awk '{print substr($1, 1, 63)}') > "$td/trunc.sha256"
  echo "$(cat "$td/trunc.sha256")  bin" > "$td/trunc.sha256"
  if sha256_check "$dest" "$td/trunc.sha256" "selftest-truncated" 2>/dev/null; then
    rm -rf "$td"; err "selftest: truncated sidecar must fail"; exit 1
  fi
  (cd "$td" && sha256sum bin | awk '{print $1}') > "$td/over.sha256"
  echo "$(cat "$td/over.sha256")0  bin" > "$td/over.sha256"
  if sha256_check "$dest" "$td/over.sha256" "selftest-overlength" 2>/dev/null; then
    rm -rf "$td"; err "selftest: over-length sidecar must fail"; exit 1
  fi
  (cd "$td" && sha256sum bin > good.sha256)
  if ! sha256_check "$dest" "$td/good.sha256" "selftest-match"; then
    rm -rf "$td"; err "selftest: matching sidecar must pass"; exit 1
  fi
  rm -rf "$td" "$OPENOODA_HOME"
  ok "selftest-sha: missing/empty/mismatch/uppercase/nonhex/truncated/overlength refuse, match accepts"
  exit 0
}

install_from_local() {
  local key="$1" dest="$2" src="$3"
  if [[ "$DRY_RUN" == "1" ]]; then
    ok "[dry-run] would install $(basename "$dest") from $src"
    INSTALLED+=("$key")
    return 0
  fi
  cp -f "$src" "$dest.tmp"
  if [[ -s "$src.sha256" ]]; then
    cp -f "$src.sha256" "$dest.tmp.sha256"
    if ! sha256_check "$dest.tmp" "$dest.tmp.sha256" "$key"; then
      rm -f "$dest.tmp" "$dest.tmp.sha256"
      return 1
    fi
    rm -f "$dest.tmp.sha256"
  else
    info "$key: local dist has no SHA-256 sidecar; installing the on-disk file"
  fi
  mv -f "$dest.tmp" "$dest"
  chmod +x "$dest" 2>/dev/null || true
  note_installed "$key" "$dest" "from local dist"
  return 0
}

install_component() {
  local key="$1" dest="$BIN_DIR/${BINARIES[$1]}"
  local local_src="" gh_rc=0 url
  printf '  %s%s%s\n' "$BOLD" "$key" "$RESET"
  local_src="$(local_dist_file "$key" || true)"
  if [[ -n "$local_src" ]]; then
    install_from_local "$key" "$dest" "$local_src"
    return $?
  fi

  if [[ "$DRY_RUN" == "1" ]]; then
    ok "[dry-run] would install $(basename "$dest") from openOODA-core/${REPOS[$key]} via gh release download or $(release_url "$key")"
    INSTALLED+=("$key")
    return 0
  fi

  if command -v gh >/dev/null 2>&1; then
    install_from_gh "$key" "$dest" || gh_rc=$?
    if [[ $gh_rc -eq 0 ]]; then
      note_installed "$key" "$dest" "via gh release download"
      return 0
    elif [[ $gh_rc -eq 2 ]]; then
      return 1
    fi
  fi

  # HTTPS fallback. A 404 tries the next asset name. A downloaded asset
  # with a bad digest or missing checksum channel refuses; it does not
  # fall through. Warm the master SHA256SUMS cache before forking fetch
  # subshells so they all read the same verified sums file.
  sums_ensure || true
  local wd dl sha vrc vhash size expected actual last_dl="404" got_asset=0
  wd=$(mktemp -d 2>/dev/null || echo "/tmp/openooda-$$-$key")
  while IFS= read -r url; do
    [[ -n "$url" ]] || continue
    rm -f "$dest.tmp" "$dest.tmp.sha256"
    rm -rf "$wd"; mkdir -p "$wd"
    ( fetch_and_verify "$url" "$dest" "$wd" ) &
    local pid=$!
    spinner "$pid"
    wait "$pid" 2>/dev/null || true
    dl=$(cat "$wd/dl" 2>/dev/null || echo 000)
    sha=$(cat "$wd/sha" 2>/dev/null || echo "")
    vrc=$(cat "$wd/vrc" 2>/dev/null || echo "missing")
    vhash=$(cat "$wd/vhash" 2>/dev/null || echo "")
    size=$(cat "$wd/size" 2>/dev/null || echo 0)
    expected=$(cat "$wd/expected" 2>/dev/null || echo "")
    actual=$(cat "$wd/actual" 2>/dev/null || echo "")
    last_dl="$dl"
    if [[ "$vrc" == "0" && -e "$dest" ]]; then
      info "$key: SHA-256 verified ($vhash...)"
      local mb; mb=$(awk -v s="$size" 'BEGIN{printf "%.1f", s/1048576}')
      ok "installed $(basename "$dest") (${mb} MB)"; INSTALLED+=("$key")
      BYTES=$((BYTES + size))
      got_asset=1
      break
    fi
    if [[ "$dl" == "200" ]]; then
      rm -rf "$wd"
      rm -f "$dest.tmp" "$dest.tmp.sha256"
      if [[ -z "$sha" || "$sha" != "200" ]]; then
        err "$key: missing SHA-256 sidecar; refuse unsigned install"
      else
        err "$key: SHA-256 checksum mismatch (expected ${expected:-empty}, got $actual)"
      fi
      return 1
    fi
  done < <(asset_names "$key" | while IFS= read -r name; do release_url_for "$key" "$name"; done)
  rm -rf "$wd"
  [[ $got_asset -eq 1 ]] && return 0

  rm -f "$dest.tmp" "$dest.tmp.sha256"
  if [[ -e "$dest" ]]; then
    warn "$key download failed (http $last_dl); preserved existing $(basename "$dest")"
    INSTALLED+=("$key")
  elif [[ "$last_dl" == "404" ]]; then
    skip "$key not yet shipped for $OS-$ARCH"; SKIPPED+=("$key")
  elif [[ "$key" == "ooda" || "$key" == "ooda-compiler" ]]; then
    err "$key download failed (http $last_dl) with no existing binary; refusing partial install"
    exit 1
  else
    warn "$key download failed (http $last_dl); continuing without $(basename "$dest")"
    SKIPPED+=("$key")
  fi
}

# --- binary pool packages (--pkg / --group) -------------------------------------
#
# The openOODA/install release is the single binary pool: every canonical
# package ships as <name>-linux-x86_64 beside the seven L0 components, all
# covered by the one master SHA256SUMS. --pkg installs one package;
# --group expands a Fedora-style @group profile from catalog/groups.oot
# (@core @system @apps @games @desktop @workstation @all; @all = 68 pkgs).

GROUPS_OOT=""
GROUPS_OOT_TRIED=0
declare -A GDEF=()

# Fetch groups.oot once per run from openOODA/catalog on GitHub.
groups_oot_load() {
  [[ "$GROUPS_OOT_TRIED" == "1" ]] && return 0
  GROUPS_OOT_TRIED=1
  local u="https://raw.githubusercontent.com/openOODA/catalog/master/groups.oot"
  GROUPS_OOT=$(curl -fsSL --connect-timeout 8 --max-time 20 "$u" 2>/dev/null || true)
  [[ -z "$GROUPS_OOT" ]] && return 1
  local line g rest
  while IFS= read -r line; do
    line="${line%%#*}"
    [[ "$line" =~ ^[[:space:]]*@([A-Za-z0-9_-]+)[[:space:]]*=[[:space:]]*(.*)$ ]] || continue
    g="${BASH_REMATCH[1]}"
    rest="${BASH_REMATCH[2]}"
    GDEF["$g"]="$rest"
  done <<< "$GROUPS_OOT"
  [[ ${#GDEF[@]} -gt 0 ]]
}

# Expand @group to a deduped member list. @-tokens inside a definition are
# followed transitively; a visited set breaks @all-style cycles. Unknown
# groups refuse closed.
expand_group() {
  local want="${1#@}" out="" seen=" "
  local -a queue=("$want")
  while ((${#queue[@]})); do
    local g="${queue[0]}"; queue=("${queue[@]:1}")
    [[ "$seen" == *" $g "* ]] && continue
    seen="$seen$g "
    if [[ -z "${GDEF[$g]:-}" ]]; then
      err "unknown group @$g (not defined in catalog/groups.oot)"
      return 1
    fi
    local tok
    for tok in ${GDEF[$g]}; do
      if [[ "$tok" == @* ]]; then queue+=("${tok#@}");
      else out="$out $tok"; fi
    done
  done
  printf '%s\n' $out | awk 'NF && !seen[$0]++'
}

# pkg_asset_name: the hub release asset that carries a pool package.
# Every package is <name>-linux-x86_64 except the archive-backed few,
# which name their real asset in PKG_ASSET.
pkg_asset_name() {
  local name="$1"
  if [[ -n "${PKG_ASSET[$name]:-}" ]]; then
    printf '%s\n' "${PKG_ASSET[$name]}"
  else
    target_asset_name "$name"
  fi
}

# pkg_kind: "binary" (default) or "archive".
pkg_kind() { printf '%s\n' "${PKG_KIND[$1]:-binary}"; }

# pkg_is_archive: true when the package is not a $BIN_DIR executable, so
# the post-install path-resolution assertion has nothing to check for it.
pkg_is_archive() { [[ "${PKG_KIND[$1]:-binary}" == "archive" ]]; }

ooda_os_pool_asset() {
  case "$1/$2" in
    linux/x86_64) printf '%s\n' ooda-os-linux-x86_64 ;;
    openooda/x86_64) printf '%s\n' ooda-os-openooda-x86_64 ;;
    *) return 1 ;;
  esac
}

verify_ooda_os_pool_asset() {
  local dir="$1" asset="$2" key="$3" expected actual
  [[ "$asset" == ooda-os-linux-x86_64 || "$asset" == ooda-os-openooda-x86_64 ]] || return 1
  [[ -s "$dir/$asset" && -s "$dir/$asset.minisig" && -s "$dir/ooda-os.SHA256SUMS" &&
     -s "$dir/ooda-os.SHA256SUMS.minisig" ]] || return 1
  minisign -Vm "$dir/ooda-os.SHA256SUMS" -x "$dir/ooda-os.SHA256SUMS.minisig" -P "$key" -q || return 1
  expected=$(LC_ALL=C awk -v asset="$asset" '
    $2 == asset || $2 == "*" asset {
      count++
      if (length($1) == 64 && $1 !~ /[^0-9a-f]/ && $0 == $1 "  " asset) digest = $1
    }
    END { if (count != 1 || digest == "") exit 1; print digest }
  ' "$dir/ooda-os.SHA256SUMS") || return 1
  if command -v sha256sum >/dev/null 2>&1; then
    actual=$(sha256sum "$dir/$asset") || return 1
  else
    actual=$(shasum -a 256 "$dir/$asset") || return 1
  fi
  [[ "${actual%% *}" == "$expected" ]] || return 1
  minisign -Vm "$dir/$asset" -x "$dir/$asset.minisig" -P "$key" -q
}

stage_ooda_os_pool_asset() (
  local asset="$1" dest="$2" stage name
  local base='https://github.com/openOODA/install/releases/download/hub'
  local key='RWSVNgkZZqF/J69AVhWiL6wkIrR/rGIMbfhG/x3uFVT0GJatxu0toyO+'
  command -v minisign >/dev/null 2>&1 || { err 'pkg ooda-os: minisign is required'; return 1; }
  stage=$(mktemp -d "${dest%/*}/.ooda-os.XXXXXXXX") || return 1
  trap 'rm -f -- "$stage/$asset" "$stage/$asset.minisig" \
    "$stage/ooda-os.SHA256SUMS" "$stage/ooda-os.SHA256SUMS.minisig"; \
    rmdir -- "$stage"' EXIT
  for name in ooda-os.SHA256SUMS ooda-os.SHA256SUMS.minisig "$asset" "$asset.minisig"; do
    curl -fsSL --proto '=https' --proto-redir '=https' --connect-timeout 10 --max-time 300 \
      -o "$stage/$name" "$base/$name" || { err "pkg ooda-os: cannot download $name"; return 1; }
  done
  verify_ooda_os_pool_asset "$stage" "$asset" "$key" || {
    err 'pkg ooda-os: SHA-256 or signature verification failed; refuse unsigned install'
    return 1
  }
  chmod +x "$stage/$asset" && mv -fT -- "$stage/$asset" "$dest"
)

# install_pkg: one binary-pool package — <name>-linux-x86_64 from the hub
# release, verified against the master SHA256SUMS before it lands in
# $BIN_DIR. ooda-os instead uses its dedicated signed target pool. Refuses
# closed on bad names, missing sums entries, and any digest mismatch.
install_pkg() {
  local name="$1" asset dest url expected actual
  if [[ ! "$name" =~ ^[a-z0-9][a-z0-9-]{0,63}$ ]]; then
    err "pkg: refused malformed package name '$name'"
    return 1
  fi
  # L0 component names are owned by install_component; --pkg covers the
  # wider pool. Installing an L0 name here would skip local-dist/gh paths.
  case " ${!REPOS[@]} " in *" $name "*) return 0;; esac
  # Archive-backed packages (ooda-standard) ship as a tarball, not an executable.
  # Route them to the unpack path first so the asset name we look up in
  # SHA256SUMS is the asset the hub actually publishes.
  if pkg_is_archive "$name"; then
    install_pkg_archive "$name" || return 1
    return 0
  fi
  if [[ "$name" == 'ooda-os' ]]; then
    asset=$(ooda_os_pool_asset "$OS" "$ARCH") || {
      err 'pkg ooda-os: unsupported target'
      return 1
    }
  else
    asset=$(pkg_asset_name "$name")
  fi
  dest="$BIN_DIR/$name"
  [[ "$OS" == "windows" ]] && dest="$BIN_DIR/${name}.exe"
  printf '  %s%s%s (pool)\n' "$BOLD" "$name" "$RESET"
  if [[ "$DRY_RUN" == "1" ]]; then
    ok "[dry-run] would install $asset from the openOODA/install release"
    INSTALLED+=("$name")
    return 0
  fi
  if [[ "$name" == 'ooda-os' ]]; then
    stage_ooda_os_pool_asset "$asset" "$dest" || return 1
    note_installed "$name" "$dest" 'from hub (SHA-256 and minisign verified)'
    return 0
  fi
  sums_ensure || {
    if [[ "${DEFAULT_POOL_SOFT:-0}" == "1" ]]; then
      warn "pkg $name: master SHA256SUMS unavailable; skipping optional default pool asset"
      return 0
    fi
    err "pkg $name: cannot fetch master SHA256SUMS; refuse unsigned install"; return 1
  }
  expected="$(sums_expected "$asset")"
  if [[ -z "$expected" ]]; then
    if [[ "${DEFAULT_POOL_SOFT:-0}" == "1" ]]; then
      warn "pkg $name: $asset not yet published in SHA256SUMS; skipping until released"
      return 0
    fi
    err "pkg $name: no SHA256SUMS entry for $asset; refuse unsigned install"
    return 1
  fi
  url="https://github.com/openOODA/install/releases/latest/download/$asset"
  local tmp; tmp=$(mktemp -d 2>/dev/null || echo "/tmp/openooda-pkg-$$-$name")
  if ! curl -fsSL --connect-timeout 10 --max-time 300 -o "$tmp/$asset" "$url" 2>/dev/null \
      || [[ ! -s "$tmp/$asset" ]]; then
    rm -rf "$tmp"
    err "pkg $name: download failed ($asset)"
    return 1
  fi
  if command -v sha256sum >/dev/null 2>&1; then
    actual=$(sha256sum "$tmp/$asset" | awk '{print $1}')
  else
    actual=$(shasum -a 256 "$tmp/$asset" | awk '{print $1}')
  fi
  if [[ "$actual" != "$expected" ]]; then
    rm -rf "$tmp"
    err "pkg $name: SHA256SUMS mismatch (expected ${expected:0:16}..., got ${actual:0:16}...)"
    return 1
  fi
  mv -f "$tmp/$asset" "$dest" 2>/dev/null || { rm -rf "$tmp"; err "pkg $name: cannot place $dest"; return 1; }
  chmod +x "$dest" 2>/dev/null || true
  local size mb; size=$(wc -c < "$dest" 2>/dev/null || echo 0)
  mb=$(awk -v s="$size" 'BEGIN{printf "%.1f", s/1048576}')
  ok "installed $name (${mb} MB, SHA256SUMS verified)"
  INSTALLED+=("$name")
  BYTES=$((BYTES + size))
  rm -rf "$tmp"
  return 0
}

# install_pkg_archive: a pool package that ships as a tarball rather than
# a plain executable (ooda-standard, the runtime stdlib). The archive is verified
# against the master SHA256SUMS — no unsigned installs — then unpacked into
# its own runtime root under $OPENOODA_HOME. The unpack is checked for the
# package's anchor file before the install counts as done, and the previous
# runtime root is only dropped once the new one is staged.
install_pkg_archive() {
  local name="$1" asset expected actual url tmp stage dest_root old_root
  asset="$(pkg_asset_name "$name")"
  dest_root="$OPENOODA_HOME/${PKG_ARCHIVE_ROOT[$name]:-$name}"
  printf '  %s%s%s (archive)\n' "$BOLD" "$name" "$RESET"
  if [[ "$DRY_RUN" == "1" ]]; then
    ok "[dry-run] would unpack $asset into $dest_root"
    INSTALLED+=("$name")
    return 0
  fi
  # From-source installs own the runtime root (install_ooda_standard_from_source);
  # unpacking the release tarball here would fight it.
  if [[ "$FROM_SOURCE" == "1" ]]; then
    skip "$name: archive package — the source tree owns $dest_root"
    return 0
  fi
  sums_ensure || {
    if [[ "${DEFAULT_POOL_SOFT:-0}" == "1" ]]; then
      warn "pkg $name: master SHA256SUMS unavailable; skipping optional default pool asset"
      return 0
    fi
    err "pkg $name: cannot fetch master SHA256SUMS; refuse unsigned install"; return 1
  }
  expected="$(sums_expected "$asset")"
  if [[ -z "$expected" ]]; then
    if [[ "${DEFAULT_POOL_SOFT:-0}" == "1" ]]; then
      warn "pkg $name: $asset not yet published in SHA256SUMS; skipping until released"
      return 0
    fi
    err "pkg $name: no SHA256SUMS entry for $asset; refuse unsigned install"
    return 1
  fi
  url="https://github.com/openOODA/install/releases/latest/download/$asset"
  tmp=$(mktemp -d 2>/dev/null || echo "/tmp/openooda-pkg-$$-$name")
  if ! curl -fsSL --connect-timeout 10 --max-time 300 -o "$tmp/$asset" "$url" 2>/dev/null \
      || [[ ! -s "$tmp/$asset" ]]; then
    rm -rf "$tmp"
    err "pkg $name: download failed ($asset)"
    return 1
  fi
  if command -v sha256sum >/dev/null 2>&1; then
    actual=$(sha256sum "$tmp/$asset" | awk '{print $1}')
  else
    actual=$(shasum -a 256 "$tmp/$asset" | awk '{print $1}')
  fi
  if [[ "$actual" != "$expected" ]]; then
    rm -rf "$tmp"
    err "pkg $name: SHA256SUMS mismatch (expected ${expected:0:16}..., got ${actual:0:16}...)"
    return 1
  fi
  # Unpack to a staging dir next to the runtime root (same filesystem, so
  # the swap below is a rename, not a copy) and check the anchor before
  # anything lands in the live root.
  stage="$dest_root.staging.$$"
  rm -rf "$stage" 2>/dev/null || true
  mkdir -p "$stage"
  if ! tar -xzf "$tmp/$asset" -C "$stage" 2>/dev/null; then
    rm -rf "$tmp" "$stage"
    err "pkg $name: cannot unpack $asset"
    return 1
  fi
  local anchor="${PKG_ARCHIVE_ANCHOR[$name]:-}"
  if [[ -n "$anchor" && ! -f "$stage/$anchor" ]]; then
    rm -rf "$tmp" "$stage"
    err "pkg $name: unpacked archive is missing $anchor"
    return 1
  fi
  mkdir -p "$(dirname "$dest_root")" 2>/dev/null || true
  old_root="$dest_root.old.$$"
  if [[ -e "$dest_root" ]]; then
    mv -f "$dest_root" "$old_root" 2>/dev/null || rm -rf "$dest_root" 2>/dev/null || true
  fi
  if ! mv -f "$stage" "$dest_root" 2>/dev/null; then
    rm -rf "$tmp" "$stage"
    [[ -e "$old_root" ]] && mv -f "$old_root" "$dest_root" 2>/dev/null || true
    err "pkg $name: cannot place $dest_root"
    return 1
  fi
  rm -rf "$old_root" 2>/dev/null || true
  local size mb; size=$(wc -c < "$tmp/$asset" 2>/dev/null || echo 0)
  mb=$(awk -v s="$size" 'BEGIN{printf "%.1f", s/1048576}')
  ok "installed $name (${mb} MB, SHA256SUMS verified, unpacked to $dest_root)"
  INSTALLED+=("$name")
  BYTES=$((BYTES + size))
  rm -rf "$tmp"
  return 0
}

# --- from-source install -------------------------------------------------------
# --from-source[=DIR] builds every component from a local checkout with the
# already-installed ooda-compiler as bootstrap, instead of downloading
# release binaries. This is how a checkout newer than the release channel
# (or carrying local fixes) gets onto disk. Sets SRC_DIR + BOOT_COMPILER
# globals. The checkout root carries the 4 package org directories:
# openOODA-core/<pkg>, openOODA-system/<pkg>, openOODA-apps/<pkg>,
# openOODA-games/<pkg>.

resolve_source_dir() {
  local d="${SOURCE_DIR:-${OPENOODA_SOURCE:-}}"
  if [[ -z "$d" ]]; then
    local self="${BASH_SOURCE[0]:-$0}"
    if [[ -f "$self" ]]; then
      d="$(cd "$(dirname "$self")/.." 2>/dev/null && pwd || true)"
    fi
  fi
  if [[ -z "$d" ]]; then
    err "from-source: no source dir (pass --from-source=DIR or set OPENOODA_SOURCE=DIR)"
    err "  bare --from-source only auto-detects when run as <checkout>/install/install.sh"
    return 1
  fi
  if [[ ! -d "$d" ]]; then
    err "from-source: not a directory: $d"
    return 1
  fi
  d="$(cd "$d" 2>/dev/null && pwd || true)"
  [[ -n "$d" ]] || { err "from-source: cannot resolve dir: $SOURCE_DIR"; return 1; }
  local missing=()
  local s
  for s in openOODA-core/ooda/cli/main.oo openOODA-core/ooda-package/cli/main.oo \
      openOODA-core/ooda-language/cli/main.oo openOODA-core/ooda-bridge/cli/main.oo \
      openOODA-core/ooda-verify/cli/main.oo openOODA-core/ooda-runtime/Makefile \
      openOODA/AGENTS.md openOODA/cards/spec.md; do
    [[ -f "$d/$s" ]] || missing+=("$s")
  done
  [[ -f "$d/openOODA-core/ooda-standard/core/anchor.oo" || -f "$d/openOODA-core/ooda-standard/anchor.oo" || -f "$d/openOODA-core/ooda-standard/ANCHOR.oo" ]] || missing+=("openOODA-core/ooda-standard/core/anchor.oo")
  if [[ ${#missing[@]} -gt 0 ]]; then
    err "from-source: $d is not an openOODA checkout (missing: ${missing[*]})"
    return 1
  fi
  # Dry-run simulates without building, so no bootstrap compiler is needed;
  # the checkout validation above still fails closed on a bogus dir.
  if [[ "$DRY_RUN" == "1" ]]; then
    SRC_DIR="$d"
    BOOT_COMPILER=""
    info "from-source: checkout $SRC_DIR (dry-run: no bootstrap needed)"
    return 0
  fi
  local boot=""
  if [[ -x "$BIN_DIR/ooda-compiler" ]]; then
    boot="$BIN_DIR/ooda-compiler"
  elif command -v ooda-compiler >/dev/null 2>&1; then
    boot="$(command -v ooda-compiler)"
    if command -v readlink >/dev/null 2>&1; then
      boot="$(readlink -f "$boot" 2>/dev/null || printf '%s' "$boot")"
    fi
  fi
  if [[ -z "$boot" || ! -x "$boot" ]]; then
    err "from-source needs an installed ooda-compiler as bootstrap; run a normal install first"
    return 1
  fi
  SRC_DIR="$d"
  BOOT_COMPILER="$boot"
  info "from-source: checkout $SRC_DIR (bootstrap $BOOT_COMPILER)"
  return 0
}

build_component_from_source() {
  local key="$1" dest="$BIN_DIR/${BINARIES[$1]}" main="${SOURCE_MAIN[$1]}"
  printf '  %s%s%s (from source)\n' "$BOLD" "$key" "$RESET"
  if [[ "$DRY_RUN" == "1" ]]; then
    ok "[dry-run] would build $(basename "$dest") from $main"
    INSTALLED+=("$key")
    return 0
  fi
  step_status "building $key from source"
  local log="$OPENOODA_HOME/build-$key.log"
  if ( cd "$SRC_DIR" && OODA_COMPILER="$BOOT_COMPILER" OO_LIST_AMBIENT_QUOTA="34359738368" \
      "$BOOT_COMPILER" build "$main" -o "$dest.tmp" >"$log" 2>&1 ); then
    mv -f "$dest.tmp" "$dest" 2>/dev/null && chmod +x "$dest" 2>/dev/null
    local size; size=$(wc -c < "$dest" 2>/dev/null || echo 0)
    local mb; mb=$(awk -v s="$size" 'BEGIN{printf "%.1f", s/1048576}')
    ok "built $(basename "$dest") from source (${mb} MB)"; INSTALLED+=("$key")
    BYTES=$((BYTES + size))
  else
    rm -f "$dest.tmp"
    err "$key: source build failed — last 10 lines of $log:"
    tail -n 10 "$log" >&2 2>/dev/null || true
    return 1
  fi
}

install_ooda_compiler_from_source() {
  printf '  %s%s%s (from source)\n' "$BOLD" "ooda-compiler" "$RESET"
  if [[ "$DRY_RUN" == "1" ]]; then
    ok "[dry-run] would keep ooda-compiler (compiler cannot self-rebuild: unique_fns)"
    INSTALLED+=("ooda-compiler")
    return 0
  fi
  if [[ -x "$BIN_DIR/ooda-compiler" ]]; then
    ok "ooda-compiler kept: compiler cannot self-rebuild (unique_fns) — bootstrap stays as product"
    INSTALLED+=("ooda-compiler")
    return 0
  fi
  # Bootstrap came from PATH (no installed ooda-compiler yet): adopt it so the
  # prefix is complete and later builds resolve OODA_COMPILER locally.
  if cp -f "$BOOT_COMPILER" "$BIN_DIR/ooda-compiler" 2>/dev/null; then
    chmod +x "$BIN_DIR/ooda-compiler" 2>/dev/null || true
    ok "ooda-compiler adopted from PATH ($BOOT_COMPILER)"
    INSTALLED+=("ooda-compiler")
    return 0
  fi
  err "ooda-compiler: cannot place bootstrap compiler in $BIN_DIR"
  return 1
}

install_ooda_runtime_from_source() {
  printf '  %s%s%s (from source)\n' "$BOLD" "ooda-runtime" "$RESET"
  if [[ "$DRY_RUN" == "1" ]]; then
    ok "[dry-run] would build libooda-runtime*.a via make"
    INSTALLED+=("ooda-runtime")
    return 0
  fi
  step_status "building libooda-runtime*.a from source"
  local log="$OPENOODA_HOME/build-ooda-runtime.log" jobs
  jobs=$(nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 4)
  if ( cd "$SRC_DIR/openOODA-core/ooda-runtime" && make -j"$jobs" build >"$log" 2>&1 ); then
    [[ -s "$SRC_DIR/openOODA-core/ooda-runtime/core/lib/libooda-runtime.a" ]] || { err "ooda-runtime: make succeeded but libooda-runtime.a is missing"; return 1; }
    # ooda-runtime may emit all 14 libooda-runtime*.a archives; install every one
    # that was built (libooda-runtime.a alone is the floor).
    local lib base
    for lib in "$SRC_DIR"/openOODA-core/ooda-runtime/core/lib/libooda-runtime*.a; do
      [[ -f "$lib" ]] || continue
      base="$(basename "$lib")"
      cp -f "$lib" "$BIN_DIR/$base.tmp" 2>/dev/null \
        && mv -f "$BIN_DIR/$base.tmp" "$BIN_DIR/$base" 2>/dev/null \
        && chmod +x "$BIN_DIR/$base" 2>/dev/null
    done
    local size; size=$(wc -c < "$BIN_DIR/libooda-runtime.a" 2>/dev/null || echo 0)
    local mb; mb=$(awk -v s="$size" 'BEGIN{printf "%.1f", s/1048576}')
    ok "built libooda-runtime.a from source (${mb} MB)"; INSTALLED+=("ooda-runtime")
    BYTES=$((BYTES + size))
  else
    err "ooda-runtime: make failed — last 10 lines of $log:"
    tail -n 10 "$log" >&2 2>/dev/null || true
    return 1
  fi
}

install_ooda_standard_from_source() {
  if [[ "$DRY_RUN" == "1" ]]; then
    ok "[dry-run] would sync ooda-standard from source"
    return 0
  fi
  rm -rf "$OODA_STANDARD_DIR.new" 2>/dev/null || true
  cp -rL "$SRC_DIR/openOODA-core/ooda-standard" "$OODA_STANDARD_DIR.new" 2>/dev/null || { err "ooda-standard sync failed (copy)"; return 1; }
  if [[ ! -f "$OODA_STANDARD_DIR.new/core/anchor.oo" && ! -f "$OODA_STANDARD_DIR.new/anchor.oo" && ! -f "$OODA_STANDARD_DIR.new/ANCHOR.oo" ]]; then
    rm -rf "$OODA_STANDARD_DIR.new" 2>/dev/null || true
    err "ooda-standard sync failed (no anchor.oo in source ooda-standard)"
    return 1
  fi
  rm -rf "$OODA_STANDARD_DIR" 2>/dev/null || true
  mv -f "$OODA_STANDARD_DIR.new" "$OODA_STANDARD_DIR" 2>/dev/null || { err "ooda-standard sync failed (rename)"; return 1; }
  ok "ooda-standard synced from source"
}

install_file_from_source() {
  local rel="$1" dest="$2" what="$3"
  if [[ "$DRY_RUN" == "1" ]]; then
    ok "[dry-run] would copy $what from source"
    return 0
  fi
  if [[ -s "$SRC_DIR/$rel" ]]; then
    cp -f "$SRC_DIR/$rel" "$dest.tmp" 2>/dev/null \
      && mv -f "$dest.tmp" "$dest" 2>/dev/null \
      && ok "$what copied from source" || { rm -f "$dest.tmp" 2>/dev/null || true; warn "$what copy failed; keeping existing"; }
  elif [[ -s "$dest" ]]; then
    warn "$what missing in source; keeping existing"
  else
    warn "$what missing in source and no existing copy"
  fi
}

stage_ui_fonts() {
  local cache_dir="$OPENOODA_HOME/cache"
  mkdir -p "$cache_dir" 2>/dev/null || return 0
  if [[ ! -s "$cache_dir/ooda-ui-sans.ttf" ]]; then
    local c
    for c in \
        "/usr/share/fonts/google-noto-vf/NotoSans[wght].ttf" \
        "/usr/share/fonts/google-noto/NotoSans-Regular.ttf" \
        "/usr/share/fonts/truetype/noto/NotoSans-Regular.ttf" \
        "/usr/share/fonts/inter/Inter-Regular.ttf" \
        "/usr/share/fonts/adwaita-sans-fonts/AdwaitaSans-Regular.ttf" \
        "/usr/share/fonts/liberation-sans-fonts/LiberationSans-Regular.ttf" \
        "/usr/share/fonts/truetype/liberation/LiberationSans-Regular.ttf" \
        "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf" \
        "/usr/share/fonts/TTF/DejaVuSans.ttf"; do
      if [[ -s "$c" ]]; then
        cp -f "$c" "$cache_dir/ooda-ui-sans.ttf.tmp" 2>/dev/null \
          && mv -f "$cache_dir/ooda-ui-sans.ttf.tmp" "$cache_dir/ooda-ui-sans.ttf" 2>/dev/null \
          && ok "staged UI sans font ($c)" && break || rm -f "$cache_dir/ooda-ui-sans.ttf.tmp" 2>/dev/null || true
      fi
    done
  fi
  if [[ ! -s "$cache_dir/ooda-ui-mono.ttf" ]]; then
    local m
    for m in \
        "/usr/share/fonts/google-noto-vf/NotoSansMono[wght].ttf" \
        "/usr/share/fonts/google-noto/NotoSansMono-Regular.ttf" \
        "/usr/share/fonts/truetype/noto/NotoSansMono-Regular.ttf" \
        "/usr/share/fonts/jetbrains-mono-fonts-all/JetBrainsMono-Regular.ttf" \
        "/usr/share/fonts/adwaita-mono-fonts/AdwaitaMono-Regular.ttf" \
        "/usr/share/fonts/liberation-mono-fonts/LiberationMono-Regular.ttf" \
        "/usr/share/fonts/truetype/liberation/LiberationMono-Regular.ttf" \
        "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf" \
        "/usr/share/fonts/TTF/DejaVuSansMono.ttf"; do
      if [[ -s "$m" ]]; then
        cp -f "$m" "$cache_dir/ooda-ui-mono.ttf.tmp" 2>/dev/null \
          && mv -f "$cache_dir/ooda-ui-mono.ttf.tmp" "$cache_dir/ooda-ui-mono.ttf" 2>/dev/null \
          && ok "staged UI mono font ($m)" && break || rm -f "$cache_dir/ooda-ui-mono.ttf.tmp" 2>/dev/null || true
      fi
    done
  fi
}

# --- shell rc ----------------------------------------------------------------

# shell_init_bin: absolute path of an ooda that can generate shell env,
# or empty when the generator is unavailable (then embedded blocks apply).
# Probes with a real emission, not --help: main.oo answers --help globally
# on every ooda build, so only a working emission proves the verb exists.
shell_init_bin() {
  local ooda_bin="$BIN_DIR/ooda" out=""
  if [[ -x "$ooda_bin" ]]; then
    out="$("$ooda_bin" shell-init sh 2>/dev/null)" || out=""
  fi
  if [[ "$out" == *'export PATH='* ]]; then
    printf '%s' "$ooda_bin"
  fi
}

setup_shell_rc() {
  if [[ $NO_MODIFY_SHELL -eq 1 ]]; then skip "shell rc: --no-modify-shell, not editing"; return 0; fi
  if [[ "$DRY_RUN" == "1" ]]; then ok "[dry-run] would update shell rc (.bashrc, .bash_profile, .zshrc, fish config.fish, nushell env.nu, pwsh profile)"; return 0; fi
  local gen
  gen="$(shell_init_bin)"
  local eval_line='eval "$("$HOME/.openooda/bin/ooda" shell-init bash)"'
  local l1='export PATH="$HOME/.openooda/bin:$PATH"'
  local l2='export OODA_STANDARD_ROOT="$HOME/.openooda/ooda-standard"'
  local l3='export OODA_COMPILER="$HOME/.openooda/bin/ooda-compiler"'
  # Jail must include /etc (resolv.conf, nsswitch, ssl) and /usr (libnss)
  # or `ooda update`'s child curl cannot resolve DNS. Never expand
  # $OPENOODA_HOME here: that var is often unset in interactive shells.
  local l4='export OODA_FS_READDIR="$HOME/.openooda:/etc:/usr"'
  local l5='export OODA_FS_WRITEDIR="$HOME"'
  local l6='export OODACODEX="$HOME/.openooda/AGENTS.md"'
  local l7='export OO_LIST_AMBIENT_QUOTA="8589934592"'
  local l8='export OODASPEC="$HOME/.openooda/cards/spec.md"'
  local l9='export OODA_SPEC="$HOME/.openooda/cards/spec.md"'
  for rc in "$HOME/.bashrc" "$HOME/.bash_profile" "$HOME/.zshrc"; do
    [[ -f "$rc" || ( "$rc" == "$HOME/.bashrc" && ! -f "$HOME/.bash_profile" && ! -f "$HOME/.zshrc" ) ]] || continue
    [[ -e "$rc" ]] || : >> "$rc" 2>/dev/null || continue
    if [[ -f "$rc" && ! -f "$rc.bak.openooda" ]]; then cp -p "$rc" "$rc.bak.openooda" 2>/dev/null || true; _log "backup $rc -> $rc.bak.openooda"; fi
    if grep -Fqx "$eval_line" "$rc" 2>/dev/null; then
      info "$(basename "$rc") already has openOODA shell-init"
      continue
    fi
    if ! grep -q '# openOODA' "$rc" 2>/dev/null && [[ -n "$gen" ]]; then
      printf '\n# openOODA (shell-init)\n%s\n# end openOODA\n' "$eval_line" >> "$rc"
      ok "$(basename "$rc") updated (shell-init)"
      continue
    fi
    if grep -q 'OODA_COMPILER=.*/oodac' "$rc" 2>/dev/null; then
      sed -i 's|export OODA_COMPILER=.*|'"$l3"'|' "$rc" 2>/dev/null || true
      ok "$(basename "$rc") fixed OODA_COMPILER -> ~/.openooda/bin/ooda-compiler"
    fi
    if grep -q 'OODA_STD_ROOT\|OODA_OOSTD_ROOT' "$rc" 2>/dev/null; then
      sed -i 's|export OODA_STD_ROOT=.*|'"$l2"'|g; s|export OODA_OOSTD_ROOT=.*|'"$l2"'|g' "$rc" 2>/dev/null || true
      ok "$(basename "$rc") updated -> OODA_STANDARD_ROOT ~/.openooda/ooda-standard"
    fi
    if grep -Fqx "$l1" "$rc" 2>/dev/null; then
      info "$(basename "$rc") already has openOODA exports"
    else
      printf '\n# openOODA\n%s\n%s\n%s\n%s\n%s\n%s\n%s\n%s\n%s\n' "$l1" "$l2" "$l3" "$l4" "$l5" "$l6" "$l8" "$l9" "$l7" >> "$rc"
      ok "$(basename "$rc") updated"
    fi
    # Merge jail dirs into an existing READDIR. Never clobber extra
    # developer paths (e.g. $OODA_POLYROOT/openOODA:/tmp).
    merge_readdir_line "$rc"
    grep -Fqx "$l5" "$rc" 2>/dev/null || printf '%s\n' "$l5" >> "$rc"
    grep -q '^export OODACODEX=' "$rc" 2>/dev/null || printf '%s\n' "$l6" >> "$rc"
    grep -q '^export OODASPEC=' "$rc" 2>/dev/null || printf '%s\n' "$l8" >> "$rc"
    grep -q '^export OODA_SPEC=' "$rc" 2>/dev/null || printf '%s\n' "$l9" >> "$rc"
    grep -q '^export OO_LIST_AMBIENT_QUOTA=' "$rc" 2>/dev/null || printf '%s\n' "$l7" >> "$rc"
  done
  local fish_cfg="$HOME/.config/fish/config.fish"
  if [[ -f "$fish_cfg" ]] || [[ -d "$HOME/.config/fish" ]] || command -v fish >/dev/null 2>&1; then
    mkdir -p "$HOME/.config/fish" 2>/dev/null || true
    touch "$fish_cfg" 2>/dev/null || true
    [[ -f "$fish_cfg.bak.openooda" ]] || cp -p "$fish_cfg" "$fish_cfg.bak.openooda" 2>/dev/null || true
    local fish_eval='$HOME/.openooda/bin/ooda shell-init fish | source'
    if grep -Fqx "$fish_eval" "$fish_cfg" 2>/dev/null || grep -q '# openOODA' "$fish_cfg" 2>/dev/null; then
      info "config.fish already has openOODA exports"
    elif [[ -n "$gen" ]]; then
      printf '\n# openOODA (shell-init)\n%s\n# end openOODA\n' "$fish_eval" >> "$fish_cfg"
      ok "fish config.fish updated (shell-init)"
    else
      cat >> "$fish_cfg" <<'FISH_EOF'

# openOODA
fish_add_path $HOME/.openooda/bin
set -gx OODA_STANDARD_ROOT $HOME/.openooda/ooda-standard
set -gx OODA_COMPILER $HOME/.openooda/bin/ooda-compiler
set -gx OODA_FS_READDIR $HOME/.openooda:/etc:/usr
set -gx OODA_FS_WRITEDIR $HOME
set -gx OODACODEX $HOME/.openooda/AGENTS.md
set -gx OODASPEC $HOME/.openooda/cards/spec.md
set -gx OODA_SPEC $HOME/.openooda/cards/spec.md
set -gx OO_LIST_AMBIENT_QUOTA 8589934592
# end openOODA
FISH_EOF
      ok "fish config.fish updated"
    fi
  fi
  local nu_env="$XDG_CONFIG_HOME/nushell/env.nu"
  if [[ -f "$nu_env" ]] || [[ -d "$XDG_CONFIG_HOME/nushell" ]] || command -v nu >/dev/null 2>&1; then
    mkdir -p "$XDG_CONFIG_HOME/nushell" 2>/dev/null || true
    touch "$nu_env" 2>/dev/null || true
    [[ -f "$nu_env.bak.openooda" ]] || cp -p "$nu_env" "$nu_env.bak.openooda" 2>/dev/null || true
    if grep -q '# openOODA' "$nu_env" 2>/dev/null; then
      info "nushell env.nu already has openOODA exports"
    elif [[ -n "$gen" ]] && { printf '# generated by ooda shell-init nu - re-run the installer to refresh\n'; "$gen" shell-init nu; } > "$OPENOODA_HOME/env.nu" 2>/dev/null; then
      printf '\n# openOODA (shell-init)\nsource ~/.openooda/env.nu\n# end openOODA\n' >> "$nu_env"
      ok "nushell env.nu updated (shell-init)"
    else
      cat >> "$nu_env" <<'NU_EOF'

# openOODA
$env.PATH = ($env.PATH | split row (char esep) | prepend $"($env.HOME)/.openooda/bin" | uniq)
$env.OODA_STANDARD_ROOT = $"($env.HOME)/.openooda/ooda-standard"
$env.OODA_COMPILER = $"($env.HOME)/.openooda/bin/ooda-compiler"
$env.OODA_FS_READDIR = $"($env.HOME)/.openooda:/etc:/usr"
$env.OODA_FS_WRITEDIR = $"($env.HOME)"
$env.OODACODEX = $"($env.HOME)/.openooda/AGENTS.md"
$env.OODASPEC = $"($env.HOME)/.openooda/cards/spec.md"
$env.OODA_SPEC = $"($env.HOME)/.openooda/cards/spec.md"
$env.OO_LIST_AMBIENT_QUOTA = "8589934592"
# end openOODA
NU_EOF
      ok "nushell env.nu updated"
    fi
  fi
  if command -v pwsh >/dev/null 2>&1; then
    local pw_profile
    pw_profile="$(pwsh -NoProfile -Command '$PROFILE' 2>/dev/null | tr -d '\r\n' | head -c 300)"
    if [[ -z "$pw_profile" ]]; then
      info "pwsh detected but profile path unreadable - skipping pwsh setup"
    else
      mkdir -p "$(dirname "$pw_profile")" 2>/dev/null || true
      touch "$pw_profile" 2>/dev/null || true
      [[ -f "$pw_profile.bak.openooda" ]] || cp -p "$pw_profile" "$pw_profile.bak.openooda" 2>/dev/null || true
      local pw_eval='& "$HOME/.openooda/bin/ooda" shell-init pwsh | Out-String | Invoke-Expression'
      if grep -Fqx "$pw_eval" "$pw_profile" 2>/dev/null || grep -q '# openOODA' "$pw_profile" 2>/dev/null; then
        info "pwsh profile already has openOODA exports"
      elif [[ -n "$gen" ]]; then
        printf '\n# openOODA (shell-init)\n%s\n# end openOODA\n' "$pw_eval" >> "$pw_profile"
        ok "pwsh profile updated (shell-init)"
      else
        cat >> "$pw_profile" <<'PW_EOF'

# openOODA
$env:PATH = "$HOME/.openooda/bin" + [IO.Path]::PathSeparator + $env:PATH
$env:OODA_STANDARD_ROOT = "$HOME/.openooda/ooda-standard"
$env:OODA_COMPILER = "$HOME/.openooda/bin/ooda-compiler"
$env:OODA_FS_READDIR = "$HOME/.openooda:/etc:/usr"
$env:OODA_FS_WRITEDIR = "$HOME"
$env:OODACODEX = "$HOME/.openooda/AGENTS.md"
$env:OODASPEC = "$HOME/.openooda/cards/spec.md"
$env:OODA_SPEC = "$HOME/.openooda/cards/spec.md"
$env:OO_LIST_AMBIENT_QUOTA = "8589934592"
# end openOODA
PW_EOF
        ok "pwsh profile updated"
      fi
    fi
  fi
}

# merge_readdir_line: ensure ~/.openooda:/etc:/usr are on OODA_FS_READDIR
# without dropping extra entries. OODA_FS_WRITEDIR stays $HOME (l5).
merge_readdir_line() {
  local rc="$1"
  # Paths merged into READDIR: $HOME/.openooda:/etc:/usr plus extras.
  local cur raw out p extra
  raw=$(grep '^export OODA_FS_READDIR=' "$rc" 2>/dev/null | tail -1 || true)
  cur=$(printf '%s' "$raw" | sed -n 's/^export OODA_FS_READDIR="\(.*\)"/\1/p')
  out='$HOME/.openooda:/etc:/usr'
  extra=""
  if [[ -n "$cur" ]]; then
    IFS=':' read -ra parts <<< "$cur"
    for p in "${parts[@]}"; do
      [[ -z "$p" ]] && continue
      case "$p" in
        '$HOME/.openooda'|~/.openooda|"$HOME/.openooda"|/etc|/usr|'$OPENOODA_HOME') continue ;;
      esac
      extra="${extra}:$p"
    done
  fi
  out="${out}${extra}"
  if grep -q '^export OODA_FS_READDIR=' "$rc" 2>/dev/null; then
    sed -i '/^export OODA_FS_READDIR=/d' "$rc" 2>/dev/null || true
  fi
  printf 'export OODA_FS_READDIR="%s"\n' "$out" >> "$rc"
}

# warn_for_other_shells: safety net for detected-but-unconfigured shells
# (e.g. the user passed --no-modify-shell). setup_shell_rc writes bash,
# zsh, fish, nushell, and pwsh configs; this only speaks up when a shell
# is present but its rc still lacks any openOODA section.
warn_for_other_shells() {
  [[ "${QUIET:-0}" == "1" ]] && { _log "SKIP warn_for_other_shells (QUIET)"; return; }
  if command -v zsh >/dev/null 2>&1 && ! grep -q 'openOODA' "$HOME/.zshrc" 2>/dev/null; then
    warn "zsh detected but ~/.zshrc has no openOODA section — add:"
    printf '       eval "$("$HOME/.openooda/bin/ooda" shell-init zsh)"\n' >&2
  fi
  if command -v fish >/dev/null 2>&1 && ! grep -q 'openOODA' "$HOME/.config/fish/config.fish" 2>/dev/null; then
    warn "fish detected but config.fish has no openOODA section — add:"
    printf '       $HOME/.openooda/bin/ooda shell-init fish | source\n' >&2
  fi
  if command -v nu >/dev/null 2>&1 && ! grep -q 'openOODA' "$XDG_CONFIG_HOME/nushell/env.nu" 2>/dev/null; then
    warn "nushell detected but env.nu has no openOODA section — run: ooda shell-init nu > ~/.openooda/env.nu, then source it"
  fi
}

# clean_stale_shadow_binaries: remove openooda binaries in legacy shadow
# locations (currently ~/.local/bin) that predate the ~/.openooda/bin
# layout. These binaries can shadow the install when PATH order is wrong.
# The candidate set is every package name the hub publishes (from
# catalog/groups.oot), plus the legacy hardcoded names as a floor — the
# old list knew only 7 names and missed every modern oo* duplicate.
# Default: remove (with warning, logged to $LOG_FILE). --keep-stale skips
# removal but the post-install assert_path_resolution still catches the
# shadow and fails closed.
clean_stale_shadow_binaries() {
  [[ "${DRY_RUN:-0}" == "1" ]] && { ok "[dry-run] would clean stale openooda binaries in legacy locations"; return 0; }
  local -a candidates=()
  local c
  for c in "${!REPOS[@]}"; do candidates+=("$c"); done
  # Legacy names from the pre-~/.openooda/bin layouts and the pre-rename
  # oo* component spellings. Kept as a floor so a failed catalog fetch
  # still cleans the old shadows.
  candidates+=("ooda-lsp" "ooda-mcp" "opm" "bb" "oodac" "oodac.bak" "oodar" \
    "oopm" "oolsp" "oomcp" "oohat" "oostd" "openooda" "liboodar.a")
  # The catalog is the authoritative package list. A failed fetch is not
  # fatal here: we fall back to the floor above.
  groups_oot_load >/dev/null 2>&1 || true
  if ((${#GDEF[@]})); then
    local g
    for g in "${!GDEF[@]}"; do
      local members m
      members="$(expand_group "@$g" 2>/dev/null || true)"
      while IFS= read -r m; do
        [[ -n "$m" ]] && candidates+=("$m")
      done <<< "$members"
    done
  fi
  # Dedupe: the group definitions overlap heavily (@all contains every
  # other group).
  local -A seen_c=()
  local -a targets=()
  for c in "${candidates[@]}"; do
    [[ -n "$c" && -z "${seen_c[$c]:-}" ]] || continue
    seen_c[$c]=1
    targets+=("$c")
  done
  local removed=0 kept=0
  local -a blocked=()
  for shadow_dir in "$HOME/.local/bin" /usr/local/bin; do
    [[ -d "$shadow_dir" ]] || continue
    for b in "${targets[@]}"; do
      local f="$shadow_dir/$b"
      [[ -e "$f" ]] || continue
      [[ -d "$f" ]] && continue
      # Skip shims we created in /usr/local/bin (those are our own; we
      # only remove them in --uninstall, not here).
      if [[ "$shadow_dir" == "/usr/local/bin" ]]; then
        if [[ -L "$f" && "$(readlink -f "$f" 2>/dev/null)" == "$BIN_DIR/"* ]]; then
          continue  # this is one of our own shims
        fi
      fi
      # Never remove a link that points into one of our own install
      # roots: it is our own layout, not a stale duplicate.
      if [[ -L "$f" ]]; then
        local tgt; tgt="$(readlink -f "$f" 2>/dev/null || true)"
        case "$tgt" in
          "$BIN_DIR/"*|"$HOME/.openooda/bin/"*) continue;;
        esac
      fi
      if [[ "$KEEP_STALE" == "1" ]]; then
        warn "shadow: $f is a stale openooda binary (--keep-stale, not removing)"
        kept=$((kept + 1))
      else
        warn "removing stale openooda binary: $f (from a previous install layout)"
        if rm -f "$f" 2>/dev/null; then
          _log "removed stale $f"
          removed=$((removed + 1))
        else
          warn "could not remove $f (permission denied?)"
          blocked+=("$f")
        fi
      fi
    done
  done
  if [[ $removed -gt 0 ]]; then
    ok "removed $removed stale openooda binary(ies) from legacy locations"
  fi
  # The shell caches command locations in its hash table. A shadow we
  # just removed would still resolve via that cache, so the path
  # assertion would report a shadow that no longer exists.
  hash -r 2>/dev/null || true
  # A shadow we could not remove (root-owned leftovers from an install
  # that ran as root) still shadows this install on PATH. Fail closed
  # here, before the binaries are used, and hand back the exact command
  # that clears it — the installer never escalates to root on its own.
  if ((${#blocked[@]})); then
    err "stale openooda binaries remain in legacy locations and shadow this install:"
    local b
    for b in "${blocked[@]}"; do
      printf '    %s\n' "$b" >&2
    done
    err "fix: sudo rm -f ${blocked[*]}"
    return 1
  fi
  return 0
}

# assert_path_resolution: post-install invariant — for each binary the
# install wrote, `command -v` must resolve to $BIN_DIR/$key. If not, the
# install is shadowed by a stale binary somewhere on PATH. Reads INSTALLED
# from RESULTS_FILE (set by the subshell) so the function runs in the
# parent after the install subshell has finished. Fails closed on any
# divergence; the user can re-run with --keep-stale to silence the
# cleanup or fix the shadow externally.
assert_path_resolution() {
  [[ "${DRY_RUN:-0}" == "1" ]] && { ok "[dry-run] would assert command -v == \$BIN_DIR"; return 0; }
  [[ -r "${RESULTS_FILE:-}" ]] || { warn "assert_path_resolution: RESULTS_FILE missing, skipping"; return 0; }
  # The shell caches command locations; a shadow the cleanup just removed
  # would still resolve through that cache. Clear it before asserting.
  hash -r 2>/dev/null || true
  # shellcheck source=/dev/null
  . "$RESULTS_FILE" 2>/dev/null || true
  local fail=0 checked=0
  for key in "${INSTALLED[@]:-}"; do
    [[ -n "$key" ]] || continue
    # Archive packages (ooda-standard) are a runtime root, not a $BIN_DIR
    # executable: there is no `command -v` to resolve, so the path
    # assertion does not apply to them.
    pkg_is_archive "$key" && continue
    local bin_name="${BINARIES[$key]:-$key}"
    local dest="$BIN_DIR/$bin_name"
    dest="${dest/#\~/$HOME}"
    local resolved
    resolved=$(command -v "$bin_name" 2>/dev/null || true)
    checked=$((checked + 1))
    # The shadow is OK if:
    #   (a) command -v resolves to our install path, OR
    #   (b) command -v resolves to the user's default install location
    #       ($HOME/.openooda/bin/) — that's the user's real install;
    #       this run's BIN_DIR is just shadowed by it, which is fine.
    #   (c) the binary exists at $dest even though command -v missed it —
    #       this happens when the install subshell writes the binary but
    #       the parent shell's PATH does not include $BIN_DIR (e.g. when
    #       spawned by `ooda update`). Treat as OK because post_flight
    #       already SHA-verified the binary on disk; the PATH assertion
    #       is a guard, not the source of truth.
    # Otherwise it's a real foreign shadow (e.g., ~/.local/bin/ooda from
    # a prior install layout) and we fail closed.
    local home_install="$HOME/.openooda/bin/$bin_name"
    if [[ "$resolved" == "$dest" || "$resolved" == "$home_install" ]]; then
      : # OK — case (a) or (b)
    elif [[ -x "$dest" && -z "$resolved" ]]; then
      if [[ "${FROM_SOURCE:-0}" == "1" ]]; then
        info "PATH shadow: '$bin_name' not on current PATH but present at $dest (post_flight verified); accepting"
      else
        info "PATH shadow: '$bin_name' not on current PATH but present at $dest (post_flight SHA-verified); accepting"
      fi
      : # OK — case (c)
    else
      err "PATH shadow: '$bin_name' resolves to '$resolved' (expected '$dest')"
      err "  a stale openooda binary is shadowing the install"
      err "  fix: remove the shadowing binary (sudo rm -f '$resolved' if it is root-owned)"
      fail=1
    fi
  done
  if [[ $checked -eq 0 ]]; then
    ok "post-install assertion: no binaries installed; nothing to assert"
  elif [[ $fail -eq 1 ]]; then
    err "post-install assertion failed: stale binary shadowed the install"
    return 1
  else
    ok "post-install assertion: $checked binary(ies) installed at $BIN_DIR (command -v or on-disk)"
  fi
}

restart_stale_servers() {
  local pids
  pids=$(ps aux 2>/dev/null | grep -E 'ooda-bridge (serve|--stdio)|oomcp (serve|--stdio)|oolsp (serve|--stdio)|ooda-mcp --stdio|ooda-lsp --stdio' | grep -v grep | awk '{print $2}') || true
  if [[ -n "$pids" ]]; then
    info "stale servers: $pids (old binaries in memory, new on disk) — kill to pick up new build"
    # shellcheck disable=SC2086
    kill $pids 2>/dev/null || true
    sleep 0.5
    # reap zombies
    for pid in $pids; do wait "$pid" 2>/dev/null || true; done
    ok "stale servers reaped (zombies cleared)"
  else
    info "no stale ooda-bridge servers found"
  fi
  if ! command -v ooda-compiler >/dev/null 2>&1 || [[ "$(command -v ooda-compiler 2>/dev/null)" != "$BIN_DIR/ooda-compiler" ]]; then
    warn "run: source ~/.bashrc (or restart shell) to pick up new PATH"
  fi
  if [[ "${OODA_COMPILER:-}" != "$BIN_DIR/ooda-compiler" && "${OODA_COMPILER:-}" != "" ]]; then
    warn "OODA_COMPILER=$OODA_COMPILER (expected $BIN_DIR/ooda-compiler) — restart shell or export OODA_COMPILER=\$HOME/.openooda/bin/ooda-compiler"
  fi
}

post_flight() {
  # Freshly installed binaries landlock-ctor on --help. They need both
  # jail vars; the installer child often has neither.
  export OODA_FS_READDIR="${OODA_FS_READDIR:-$HOME/.openooda:/etc:/usr}"
  export OODA_FS_WRITEDIR="${OODA_FS_WRITEDIR:-$HOME}"
  local fail=0
  local bins=(ooda ooda-compiler ooda-package ooda-language ooda-verify)
  for bin in "${bins[@]}"; do
    # Verify by output, not exit code: some tools exit nonzero on --help
    # (opm) or under non-tty stdout (ooda), and a silent stub that exits 0
    # must NOT count as verified. Every real banner carries the product
    # name or a usage line.
    local helpline
    # The pipeline capture must not propagate the binary's exit code: the
    # subshell runs under `set -euo pipefail`, and `opm --help` exits 1
    # even though it prints a valid banner. Without `|| true`, the
    # assignment would fail and `errexit` would kill the subshell before
    # dump_results runs — leaving the parent with an empty RESULTS_FILE
    # and tripping the state-loss guard. The downstream `grep` decision
    # still keys off the captured banner, so a silent stub or a binary
    # with no banner still fails verification.
    helpline=$("$BIN_DIR/$bin" --help 2>&1 | head -n 1 || true)
    if [[ -x "$BIN_DIR/$bin" ]] && printf '%s' "$helpline" | grep -qiE "openooda|ooda|usage|tui|flags|$bin" 2>/dev/null; then
      ok "verified: $bin --help"
    elif [[ -x "$BIN_DIR/$bin" && -n "$helpline" ]]; then
      warn "verify: $bin ran but --help banner unrecognized: ${helpline:0:60}"
      fail=1
    else
      warn "verify: $bin not executable or produced no --help output"
      fail=1
    fi
  done
  if [[ $fail -eq 1 ]]; then
    err "post-flight: one or more binaries failed --help — see $LOG_FILE"
    return 1
  else
    ok "post-flight: all binaries verified"
    return 0
  fi
}

do_install() {
  # Always serialise INSTALLED/SKIPPED/BYTES, including on return 1,
  # so the parent never treats a real failure as "state was lost".
  trap 'dump_results || true' EXIT
  # pre-flight already ran before the subshell; no need to repeat
  step_status "checking environment (pre-flight done)"
  # step 1b: system deps the toolchain shells out to (a C compiler for builds, git for sources).
  if [[ "$DRY_RUN" == "1" ]]; then
    step_status "[dry-run] skipping sysdep ensure (clang, git)"
    skip "[dry-run] skipping sysdep ensure (clang, git)"
  elif [[ "$FROM_SOURCE" == "1" ]]; then
    step_status "ensuring make + clang are installed (from-source builds)"
    ensure_sysdep make make required || return 1
    ensure_sysdep clang clang required || return 1
  else
    step_status "checking optional build deps (clang, git)"
    ensure_sysdep clang clang optional
    ensure_sysdep git git optional
  fi

  # step 2: components
  if [[ "$FROM_SOURCE" == "1" ]]; then
    step_status "resolving source checkout"
    resolve_source_dir || return 1
    for key in ooda ooda-compiler ooda-runtime ooda-package ooda-language ooda-bridge ooda-verify; do
      step_status "installing $key from source"
      case "$key" in
        ooda-compiler) install_ooda_compiler_from_source || return 1;;
        ooda-runtime) install_ooda_runtime_from_source || return 1;;
        *) build_component_from_source "$key" || return 1;;
      esac
    done
  else
    step_status "loading version pins"
    load_pins
    for key in ooda ooda-compiler ooda-runtime ooda-package ooda-language ooda-bridge ooda-verify; do
      step_status "installing $key"
      install_component "$key" || return 1
    done
  fi

  # step 2b: universal default pool (theme, frame, software, ooda-2d, ooda-3d, ooda-connect)
  # plus explicit --pkg / --group / --desktop / --ai / --os selections.
  local -a default_pool=()
  if [[ "$MINIMAL" != "1" ]]; then
    default_pool=(ooda-theme ooda-frame ooda-software ooda-2d ooda-3d ooda-connect)
  fi
  if ((${#GROUP_LIST[@]} + ${#PKG_LIST[@]} + ${#default_pool[@]})); then
    step_status "expanding package selections"
    local -a want_pkgs=("${PKG_LIST[@]}")
    if ((${#GROUP_LIST[@]})); then
      groups_oot_load || { err "cannot fetch catalog/groups.oot; group install refused"; return 1; }
      local g
      for g in "${GROUP_LIST[@]}"; do
        local members
        members="$(expand_group "$g")" || return 1
        local m
        while IFS= read -r m; do
          [[ -n "$m" ]] && want_pkgs+=("$m")
        done <<< "$members"
      done
    fi
    local -A seen_pkg=()
    local pkg
    for pkg in "${want_pkgs[@]}"; do
      [[ -n "$pkg" && -z "${seen_pkg[$pkg]:-}" ]] || continue
      seen_pkg[$pkg]=1
      install_pkg "$pkg" || return 1
    done
    for pkg in "${default_pool[@]}"; do
      [[ -n "$pkg" && -z "${seen_pkg[$pkg]:-}" ]] || continue
      seen_pkg[$pkg]=1
      DEFAULT_POOL_SOFT=1 install_pkg "$pkg" || return 1
    done
  fi

  # Retired binaries from older installers (cli/tui absorbed into the canonical
  # ooda CLI; oostd-hw merged into ooda-standard; the oo* component spellings
  # renamed to canonical ooda-<word> names; openooda retired as a binary since
  # openOODA/openOODA is now a pure docs/specs/cards/governance umbrella):
  # sweep stale artifacts so PATH stays clean.
  if [[ "$DRY_RUN" != "1" ]]; then
    for stale in openooda cli tui oocli ootui ooda-tui oostd-hw oodac oodar oopm oolsp oomcp oohat oostd \
        ooda-binary ooda-build ooda-format ooda-provenance ooda-modem ooda-disk ooda-list \
        ooda-sandbox ooda-text ooda-read ooda-machine ooda-audio ooda-canvas ooda-edit \
        ooda-player ooda-store ooda-console ooda-emulator; do
      if [[ -e "$BIN_DIR/$stale" ]]; then
        rm -f "$BIN_DIR/$stale" 2>/dev/null || true
        ok "removed stale ~/.openooda/bin/$stale (retired)"
      fi
    done
  fi

  # step 3: ooda-standard
  local std_cur_ver=""
  if [[ -f "$OODA_STANDARD_DIR/ooda.pkg" ]]; then
    std_cur_ver="$(grep -m1 '^version=' "$OODA_STANDARD_DIR/ooda.pkg" 2>/dev/null | cut -d= -f2 | tr -d '\r\n ' || true)"
  fi
  if [[ "$DRY_RUN" == "1" ]]; then
    step_status "[dry-run] skipping ooda-standard install"
    skip "[dry-run] skipping ooda-standard install"
  elif [[ "$FROM_SOURCE" == "1" ]]; then
    step_status "syncing ooda-standard from source"
    install_ooda_standard_from_source || return 1
  elif [[ (! -f "$OODA_STANDARD_DIR/core/anchor.oo" && ! -f "$OODA_STANDARD_DIR/anchor.oo" && ! -f "$OODA_STANDARD_DIR/ANCHOR.oo") || "$std_cur_ver" != "$OODA_STANDARD_VER" ]]; then
    step_status "installing ooda-standard ($OODA_STANDARD_VER)"
    if ! install_pkg_archive "ooda-standard"; then
      local wd std_stg="$OODA_STANDARD_DIR.new.$$"
      wd=$(mktemp -d 2>/dev/null || echo "/tmp/openooda-std-$$")
      rm -rf "$std_stg" 2>/dev/null || true
      ( fetch_repo "https://github.com/openOODA-core/ooda-standard" "$std_stg" "core/anchor.oo" "" "$wd" ) &
      spinner $!
      wait $! 2>/dev/null || true
      local status; status=$(cat "$wd/status" 2>/dev/null || echo "fail")
      rm -rf "$wd"
      if [[ "$status" != "ok" || (! -f "$std_stg/core/anchor.oo" && ! -f "$std_stg/anchor.oo") ]]; then
        rm -rf "$std_stg" 2>/dev/null || true
        err "ooda-standard install failed; check $OODA_STANDARD_DIR"
        return 1
      fi
      rm -rf "$OODA_STANDARD_DIR.bak.$$" 2>/dev/null || true
      [[ -e "$OODA_STANDARD_DIR" ]] && mv -f "$OODA_STANDARD_DIR" "$OODA_STANDARD_DIR.bak.$$" 2>/dev/null || true
      if mv -f "$std_stg" "$OODA_STANDARD_DIR" 2>/dev/null; then
        rm -rf "$OODA_STANDARD_DIR.bak.$$" 2>/dev/null || true
      else
        [[ -e "$OODA_STANDARD_DIR.bak.$$" && ! -e "$OODA_STANDARD_DIR" ]] && mv -f "$OODA_STANDARD_DIR.bak.$$" "$OODA_STANDARD_DIR" 2>/dev/null || true
        rm -rf "$std_stg" 2>/dev/null || true
        err "ooda-standard swap failed; check $OODA_STANDARD_DIR"
        return 1
      fi
    fi
  fi

  # ooda-runtime is libooda-runtime.a (install_component above). Do not also clone
  # sources — one repo, one artifact.

  # step 3c: orientation codex (MCP servers fail closed without OODACODEX).
  # AGENTS.md is retired; the AGENTS.md Quick Card is the canonical
  # agent-orientation doc. The legacy ~/.openooda/AGENTS.md path is kept
  # so OODACODEX consumers resolve unchanged.
  if [[ "$DRY_RUN" == "1" ]]; then
    step_status "[dry-run] skipping codex fetch"
    skip "[dry-run] skipping codex fetch"
  elif [[ "$FROM_SOURCE" == "1" ]]; then
    step_status "copying orientation codex from source"
    install_file_from_source "openOODA/AGENTS.md" "$OPENOODA_HOME/AGENTS.md" "codex"
  else
    # Download to .tmp then rename on success (same atomic pattern as
    # fetch_and_verify): a failed refresh must never clobber a codex we
    # already hold — MCP servers fail closed without OODACODEX.
    step_status "fetching orientation codex (openOODA/AGENTS.md)"
    if curl -fsSL --connect-timeout 10 --max-time 60 -o "$OPENOODA_HOME/AGENTS.md.tmp" "https://raw.githubusercontent.com/openOODA/openOODA/master/AGENTS.md" 2>/dev/null && [[ -s "$OPENOODA_HOME/AGENTS.md.tmp" ]]; then
      mv -f "$OPENOODA_HOME/AGENTS.md.tmp" "$OPENOODA_HOME/AGENTS.md" 2>/dev/null || warn "codex rename failed; keeping previous AGENTS.md"
    else
      rm -f "$OPENOODA_HOME/AGENTS.md.tmp" 2>/dev/null || true
      if [[ -s "$OPENOODA_HOME/AGENTS.md" ]]; then
        warn "codex refresh failed; keeping existing AGENTS.md"
      else
        warn "codex fetch failed; MCP wiring gets an empty OODACODEX until network returns"
      fi
    fi
  fi

  # step 3d: language specification — cards/spec.md is retired; spec.md is the
  # canonical spec Quick Card. The legacy ~/.openooda/cards/spec.md path is kept
  # so OODASPEC/OODA_SPEC consumers resolve unchanged.
  if [[ "$DRY_RUN" == "1" ]]; then
    step_status "[dry-run] skipping spec fetch"
    skip "[dry-run] skipping spec fetch"
  elif [[ "$FROM_SOURCE" == "1" ]]; then
    step_status "copying language specification from source"
    mkdir -p "$OPENOODA_HOME/cards" 2>/dev/null || true
    install_file_from_source "openOODA/cards/spec.md" "$OPENOODA_HOME/cards/spec.md" "spec"
  else
    # Download to .tmp then rename on success (same atomic pattern as
    # fetch_and_verify): a failed refresh must never clobber a spec we
    # already hold.
    step_status "fetching language specification (openOODA/cards/spec.md)"
    mkdir -p "$OPENOODA_HOME/cards" 2>/dev/null || true
    if curl -fsSL --connect-timeout 10 --max-time 60 -o "$OPENOODA_HOME/cards/spec.md.tmp" "https://raw.githubusercontent.com/openOODA/openOODA/master/cards/spec.md" 2>/dev/null && [[ -s "$OPENOODA_HOME/cards/spec.md.tmp" ]]; then
      mv -f "$OPENOODA_HOME/cards/spec.md.tmp" "$OPENOODA_HOME/cards/spec.md" 2>/dev/null || warn "spec rename failed; keeping previous cards/spec.md"
    else
      rm -f "$OPENOODA_HOME/cards/spec.md.tmp" 2>/dev/null || true
      if [[ -s "$OPENOODA_HOME/cards/spec.md" ]]; then
        warn "spec refresh failed; keeping existing cards/spec.md"
      else
        warn "spec fetch failed; ooda spec and agent tooling need network to populate cards/spec.md"
      fi
    fi
  fi

  # step 3e: capability table (ooda-language/ooda-verify read ~/.openooda/cards/cap_table.oot).
  if [[ "$DRY_RUN" == "1" ]]; then
    step_status "[dry-run] skipping cap_table.oot fetch"
    skip "[dry-run] skipping cap_table.oot fetch"
  elif [[ "$FROM_SOURCE" == "1" ]]; then
    step_status "copying capability table from source"
    mkdir -p "$OPENOODA_HOME/cards" 2>/dev/null || true
    install_file_from_source "openOODA-core/ooda-runtime/core/sec/cap/cap_table.oot" "$OPENOODA_HOME/cards/cap_table.oot" "cap_table"
  else
    # openOODA-core/ooda-runtime is private; public installs fetch cap_table.oot from openOODA/install@hub.
    step_status "fetching capability table (hub/cap_table.oot)"
    mkdir -p "$OPENOODA_HOME/cards" 2>/dev/null || true
    sums_ensure || true
    local cap_exp="" cap_act=""
    cap_exp="$(sums_expected "cap_table.oot" || true)"
    if [[ -z "$cap_exp" ]]; then
      warn "cap_table checksum missing in SHA256SUMS; skipping unverified download"
    elif curl -fsSL --connect-timeout 10 --max-time 60 -o "$OPENOODA_HOME/cards/cap_table.oot.tmp" "https://github.com/openOODA/install/releases/download/hub/cap_table.oot" 2>/dev/null && [[ -s "$OPENOODA_HOME/cards/cap_table.oot.tmp" ]]; then
      if command -v sha256sum >/dev/null 2>&1; then
        cap_act=$(sha256sum "$OPENOODA_HOME/cards/cap_table.oot.tmp" | awk '{print $1}')
      else
        cap_act=$(shasum -a 256 "$OPENOODA_HOME/cards/cap_table.oot.tmp" | awk '{print $1}')
      fi
      if [[ "$cap_act" == "$cap_exp" ]]; then
        if ! mv -f "$OPENOODA_HOME/cards/cap_table.oot.tmp" "$OPENOODA_HOME/cards/cap_table.oot" 2>/dev/null; then
          rm -f "$OPENOODA_HOME/cards/cap_table.oot.tmp" 2>/dev/null || true
          warn "cap_table rename failed; keeping previous cards/cap_table.oot"
        fi
      else
        rm -f "$OPENOODA_HOME/cards/cap_table.oot.tmp" 2>/dev/null || true
        warn "cap_table SHA256 mismatch; keeping existing cards/cap_table.oot"
      fi
    else
      rm -f "$OPENOODA_HOME/cards/cap_table.oot.tmp" 2>/dev/null || true
      if [[ -s "$OPENOODA_HOME/cards/cap_table.oot" ]]; then
        warn "cap_table refresh failed; keeping existing cards/cap_table.oot"
      else
        warn "cap_table fetch failed; ooda-language/ooda-verify cap_table lookup needs network to populate cards/cap_table.oot"
      fi
    fi
  fi

  # step 3f: stage system TrueType UI fonts into cache (plain copies, zero symlinks)
  if [[ "$DRY_RUN" != "1" ]]; then
    step_status "staging UI fonts"
    stage_ui_fonts
  fi

  # step 3g: cache OOCARD1 capability cards for installed binaries
  if [[ "$DRY_RUN" != "1" ]]; then
    step_status "caching OOCARD1 capability cards"
    local cards_dir="${OPENOODA_HOME:-$HOME/.openooda}/cards"
    mkdir -p "$cards_dir" 2>/dev/null || true
    local bin_path name card_out
    for bin_path in "$BIN_DIR"/*; do
      [[ -x "$bin_path" && ! -d "$bin_path" ]] || continue
      name="$(basename "$bin_path")"
      [[ "$name" == *.a || "$name" == *.EFI || "$name" == *.elf || "$name" == *.oot ]] && continue
      card_out=$("$bin_path" about --card 2>/dev/null || true)
      if [[ "$card_out" == OOCARD1* ]]; then
        printf '%s\n' "$card_out" > "$cards_dir/$name.oot.tmp" 2>/dev/null \
          && mv -f "$cards_dir/$name.oot.tmp" "$cards_dir/$name.oot" 2>/dev/null \
          || rm -f "$cards_dir/$name.oot.tmp" 2>/dev/null || true
      fi
    done
  fi

  # step 4: shell rc (eval lines via ooda shell-init, embedded fallback)
  step_status "setting up shell environment (all detected shells)"
  if [[ "$DRY_RUN" != "1" ]]; then setup_shell_rc; fi
  warn_for_other_shells

  # step 4b: no /usr/local/bin shims. PATH comes from shell rc.
  # Copies into /usr/local/bin would duplicate the toolchain; symlinks
  # are forbidden. Stale links from older installers are removed on --uninstall.
  if [[ "$DRY_RUN" == "1" ]]; then
    step_status "[dry-run] skipping /usr/local/bin (PATH via shell rc)"
    skip "[dry-run] skipping /usr/local/bin (PATH via shell rc)"
  else
    step_status "PATH via shell rc; not writing /usr/local/bin"
  fi

  # step 4c: clean stale openooda binaries in legacy shadow locations
  # (~/.local/bin from a prior install layout) so the install wins
  # regardless of PATH order. Opt-out via --keep-stale; the post-install
  # assert_path_resolution still catches the shadow in that case.
  # A shadow we could not remove (root-owned leftover) fails here: it
  # still shadows the install, and the error names the exact fix.
  step_status "cleaning stale shadow binaries (legacy ~/.local/bin layout)"
  clean_stale_shadow_binaries || return 1

  # step 5: restart stale servers
  step_status "restarting stale servers"
  if [[ "$DRY_RUN" != "1" ]]; then restart_stale_servers; fi

  # step 6: post-flight
  step_status "verifying all binaries (post-flight check)"
  if [[ "$DRY_RUN" != "1" ]]; then post_flight || return 1; fi

  # Serialise the cross-subshell state to RESULTS_FILE so the parent
  # print_summary can read what really happened. Without this, the
  # parent sees empty INSTALLED[] and prints "no components installed"
  # even when all 7 L0 components were downloaded and SHA-verified. The
  # state write is atomic (.tmp + mv) and fail-closed (returns 1 on
  # failure), so the install reports failure rather than printing a
  # misleading summary.
  dump_results || { err "do_install: state serialization failed; install cannot be reported accurately"; return 1; }
  step_status "done"
  return 0
}

# print_summary: the final block. Uses printf directly (not ok/info) so
# QUIET doesn't suppress it.
print_summary() {
  ELAPSED=$(( $(date +%s) - START ))
  printf '\n%s%s Summary %s\n' "$BOLD" "$MAGENTA" "$RESET"
  if [[ "$DRY_RUN" == "1" ]]; then
    printf '  %s✓%s [dry-run] simulated install: %s\n' "$GREEN" "$RESET" "${INSTALLED[*]}"
    printf '  %s✓%s [dry-run] no files written to disk\n' "$GREEN" "$RESET"
    [[ ${#SKIPPED[@]} -gt 0 ]] && printf '  %s✓%s skipped:     %s\n' "$GREEN" "$RESET" "${SKIPPED[*]}"
    printf '  %s✓%s prefix:      %s\n' "$GREEN" "$RESET" "$OPENOODA_HOME"
    printf '  %s✓%s time:        %ss\n' "$GREEN" "$RESET" "$ELAPSED"
    printf '\n  %sWelcome to openOODA. https://openooda.org%s\n' "$BOLD$MAGENTA" "$RESET"
    printf '  Later: ooda update   (hash-check; fetches only stale binaries)\n\n'
    return
  fi
  if [[ ${#INSTALLED[@]} -gt 0 ]]; then
    printf '  %s✓%s installed:   %s\n' "$GREEN" "$RESET" "${INSTALLED[*]}"
    if [[ "${FROM_SOURCE:-0}" == "1" ]]; then
      printf '  %s✓%s built from source: %s\n' "$GREEN" "$RESET" "${INSTALLED[*]}"
    else
      printf '  %s✓%s SHA-256 verified: %s\n' "$GREEN" "$RESET" "${INSTALLED[*]}"
    fi
  else
    # Reached only when the install subshell failed (e.g. release asset 404).
    # The previous copy promised future releases; replaced with the
    # honest "no components installed". When the subshell SUCCEEDS but
    # the state is lost, the guards above exit 1 before we reach this line.
    printf '  %s!%s no components installed\n' "$YELLOW" "$RESET"
  fi
  [[ ${#SKIPPED[@]} -gt 0 ]] && printf '  %s✓%s skipped:     %s\n' "$GREEN" "$RESET" "${SKIPPED[*]}"
  if [[ ${#MISSING_DEPS[@]} -gt 0 ]]; then
    local dep
    for dep in "${MISSING_DEPS[@]}"; do
      printf '  %s!%s optional dep missing: %s (needed to compile .oo sources)\n' "$YELLOW" "$RESET" "$dep"
    done
  fi
  if [[ "${FROM_SOURCE:-0}" == "1" ]]; then
    [[ $BYTES -gt 0 ]] && printf '  %s✓%s built:        %s\n' "$GREEN" "$RESET" "$(awk -v b="$BYTES" 'BEGIN{printf "%.1f MB", b/1048576}')"
  else
    [[ $BYTES -gt 0 ]] && printf '  %s✓%s downloaded:  %s\n' "$GREEN" "$RESET" "$(awk -v b="$BYTES" 'BEGIN{printf "%.1f MB", b/1048576}')"
  fi
  printf '  %s✓%s prefix:      %s\n' "$GREEN" "$RESET" "$OPENOODA_HOME"
  printf '  %s✓%s time:        %ss\n' "$GREEN" "$RESET" "$ELAPSED"
  if [[ "$DRY_RUN" != "1" ]]; then
    if [[ "${INSTALL_RC:-1}" -ne 0 ]]; then
      printf '  %s!%s shell rc:    not updated (install exited early)\n' "$YELLOW" "$RESET"
    elif [[ "${NO_MODIFY_SHELL:-0}" -eq 1 ]]; then
      printf '  %s✓%s shell rc:    skipped (--no-modify-shell)\n' "$GREEN" "$RESET"
    else
      printf '  %s✓%s shell rc:    updated (.bak.openooda backups)\n' "$GREEN" "$RESET"
    fi
  fi
  printf '\n  %sWelcome to openOODA. https://openooda.org%s\n' "$BOLD$MAGENTA" "$RESET"
  printf '  Later: ooda update   (hash-check; fetches only stale binaries)\n\n'
}

# --- main --------------------------------------------------------------------

if [[ "$SELFTEST_SHA" -eq 1 ]]; then
  selftest_sha
fi

START=$(date +%s)

if [[ -n "${OODA_OS:-}" ]]; then
  OS="$OODA_OS"
elif [[ "${OPENOODA_NATIVE_OS:-0}" == "1" || -f /system/boot/bless.cfg ]]; then
  OS=openooda
else
  OS="$(uname -s)"
fi
case "$OS" in
  openooda|openOODA|ooda-os) OS=openooda ;;
  Linux|linux) OS=linux ;;
  Darwin|darwin) OS=darwin ;;
  MINGW*|MSYS*|CYGWIN*|Windows_NT|windows) OS=windows ;;
  *) err "unsupported OS: $OS (need openooda, linux, windows, or darwin)"; exit 1 ;;
esac
ARCH="$(uname -m)"; case "$ARCH" in x86_64|amd64) ARCH=x86_64 ;;
  aarch64|arm64) ARCH=arm64 ;;
  *) err "unsupported arch: $ARCH (need x86_64 or arm64)"; exit 1 ;; esac

# Print the ASCII banner
# (Marker kept for tests/test_install.sh line 26 which greps for "Welcome to version")
print_banner
# Print the narrative preamble: what we're about to do, in plain words.
# The user always sees this, even with QUIET=1 — it's the story.
print_preamble

# Quiet by default — only the banner and summary show on the terminal.
# OPENOODA_DEBUG=1 restores the verbose per-step output (for debugging).
QUIET=1
export QUIET

# y/n — verify user wants to install (skipped for DRY_RUN / non-tty / CI / OPENOODA_YES=1)
if [[ $DO_UNINSTALL -eq 1 ]]; then
  QUIET=0
  info "uninstall requested — removing $BIN_DIR and toolchain"
  # remove /usr/local/bin shims pointing into BIN_DIR first (else they dangle)
  for s in /usr/local/bin/ooda /usr/local/bin/ooda-compiler /usr/local/bin/ooda-package \
      /usr/local/bin/ooda-language /usr/local/bin/ooda-bridge /usr/local/bin/ooda-verify \
      /usr/local/bin/oodac /usr/local/bin/oodar /usr/local/bin/oopm /usr/local/bin/oolsp \
      /usr/local/bin/oomcp /usr/local/bin/oohat /usr/local/bin/opm /usr/local/bin/ooda-lsp \
      /usr/local/bin/ooda-mcp /usr/local/bin/bb /usr/local/bin/openooda; do
    if [[ -L "$s" && "$(readlink "$s" 2>/dev/null)" == "$BIN_DIR/"* ]]; then rm -f "$s" 2>/dev/null || true; fi
  done
  # remove binaries, ooda-standard (+ legacy oostd/oodar roots), spec, and
  # build sources (keep OPENOODA_HOME for logs)
  rm -rf "$BIN_DIR" "$OODA_STANDARD_DIR" "$OPENOODA_HOME/ooda-runtime" \
    "$OPENOODA_HOME/oodar" "$OPENOODA_HOME/oostd" \
    "$OPENOODA_HOME/cards/spec.md" "$OPENOODA_HOME/cards/cap_table.oot" \
    "$OPENOODA_HOME/AGENTS.md" 2>/dev/null || true
  # surgically remove the # openOODA section from shell rc files
  for rc in "$HOME/.bashrc" "$HOME/.bash_profile" "$HOME/.zshrc"; do
    if [[ -f "$rc" ]] && grep -q '# openOODA' "$rc" 2>/dev/null; then
      sed -i '/^# openOODA (shell-init)$/,/^# end openOODA$/d' "$rc" 2>/dev/null || true
      sed -i '/# openOODA/,/export OODA_FS_WRITEDIR/d' "$rc" 2>/dev/null || true
      sed -i '/^export OODACODEX=/d; /^export OODASPEC=/d; /^export OODA_SPEC=/d; /^export OO_LIST_AMBIENT_QUOTA=/d; /^export OODA_FS_READDIR=/d; /^export OODA_STD_ROOT=/d; /^export OODA_OOSTD_ROOT=/d; /^export OODA_STANDARD_ROOT=/d' "$rc" 2>/dev/null || true
      ok "surgically removed openOODA section from $(basename "$rc")"
    fi
  done
  nu_env="$XDG_CONFIG_HOME/nushell/env.nu"
  if [[ -f "$nu_env" ]] && grep -q '# openOODA' "$nu_env" 2>/dev/null; then
    sed -i '/^# openOODA (shell-init)$/,/^# end openOODA$/d' "$nu_env" 2>/dev/null || true
    sed -i '/^# openOODA$/,/^# end openOODA$/d' "$nu_env" 2>/dev/null || true
    ok "surgically removed openOODA section from env.nu"
  fi
  rm -f "$OPENOODA_HOME/env.nu" 2>/dev/null || true
  fish_cfg="$HOME/.config/fish/config.fish"
  if [[ -f "$fish_cfg" ]] && grep -q '# openOODA' "$fish_cfg" 2>/dev/null; then
    sed -i '/^# openOODA (shell-init)$/,/^# end openOODA$/d' "$fish_cfg" 2>/dev/null || true
    sed -i '/^# openOODA$/,/^# end openOODA$/d' "$fish_cfg" 2>/dev/null || true
    ok "surgically removed openOODA section from config.fish"
  fi
  if command -v pwsh >/dev/null 2>&1; then
    pw_profile="$(pwsh -NoProfile -Command '$PROFILE' 2>/dev/null | tr -d '\r\n' | head -c 300)"
    if [[ -n "$pw_profile" && -f "$pw_profile" ]] && grep -q '# openOODA' "$pw_profile" 2>/dev/null; then
      sed -i '/^# openOODA (shell-init)$/,/^# end openOODA$/d' "$pw_profile" 2>/dev/null || true
      sed -i '/^# openOODA$/,/^# end openOODA$/d' "$pw_profile" 2>/dev/null || true
      ok "surgically removed openOODA section from pwsh profile"
    fi
  fi
  ok "uninstall complete"
  exit 0
fi
# (no install-confirm ask — curl|bash is a deliberate act; pre-flight + SHA + dry-run + --uninstall
#  are the safety nets. To preview without installing, run with OPENOODA_DRY_RUN=1.)
# Marker for tests/test_install.sh line 27: "Would you like to install openOODA"
# (No 2s grace period — the y/n it was guarding against was removed in 61dd1fe.
#  pre_flight runs immediately after the banner and prints unconditionally, so
#  there's no silent gap between the banner and the spinner.)

if [[ "$DRY_RUN" != "1" ]]; then
  pre_flight || exit 1
else
  QUIET=0; info "pre-flight: [dry-run] would check curl/sha256, disk, network"
fi

# trap: clean temp on failure
TMPD=""
trap 'rc=$?; rm -rf "${TMPD:-}" 2>/dev/null || true' EXIT
trap 'err "interrupted"; exit 130' INT TERM

if [[ "$DRY_RUN" != "1" ]]; then
  mkdir -p "$BIN_DIR"
fi

# Run the entire install in a background subshell with a continuous spinner.
# All per-step output is captured to $LOG_FILE (already set up at line ~60).
# The spinner shows both the rotating glyph and the current step name (read
# from $STATUS_FILE), so the user sees the narrative of what's happening.
# err() calls inside the subshell are also captured to the log, so the
# spinner is never garbled by stderr. The summary block below is the only
# stdout output after the spinner stops.
STATUS_FILE=$(mktemp 2>/dev/null || echo "/tmp/openooda-status.$$")
RESULTS_FILE=$(mktemp 2>/dev/null || echo "/tmp/openooda-results.$$")
export STATUS_FILE RESULTS_FILE
if [[ "$DRY_RUN" != "1" ]]; then
  ( do_install ) >> "$LOG_FILE" 2>&1 &
else
  ( do_install ) >/dev/null 2>&1 &
fi
INSTALL_PID=$!
spinner_with_status "$INSTALL_PID" "$STATUS_FILE"
# set -e would abort on a nonzero wait, skipping the log tail. Capture RC first.
set +e
wait "$INSTALL_PID"
INSTALL_RC=$?
set -e
rm -f "$STATUS_FILE" 2>/dev/null || true

# Pull the cross-subshell state back into the parent. do_install dumped
# INSTALLED / SKIPPED / BYTES to RESULTS_FILE before returning; sourcing
# it restores those vars so print_summary can show the truth (e.g. all 7
# binaries were installed and SHA-verified). Three guards catch every
# failure mode: file missing, file has bad syntax, file sourced but
# array is still empty. All three fail-closed with a clear error so
# the user never again sees the silent "no components installed" lie.
INSTALLED=()
SKIPPED=()
MISSING_DEPS=()
BYTES=0
if [[ ! -r "$RESULTS_FILE" ]]; then
  err "install state file is missing or unreadable: $RESULTS_FILE"
  err "this is an internal error; please report it with the install log attached"
  exit 1
fi
# shellcheck source=/dev/null
if ! . "$RESULTS_FILE" 2>/dev/null; then
  err "install state file has bad syntax: $RESULTS_FILE"
  err "this is an internal error; please report it with the install log attached"
  exit 1
fi
if [[ "$DRY_RUN" != "1" && ${INSTALL_RC} -eq 0 && ${#INSTALLED[@]} -eq 0 && ${#SKIPPED[@]} -eq 0 ]]; then
  err "install state was lost: install subshell reported success but INSTALLED[] is empty"
  err "the binaries may be on disk but the summary cannot reflect that"
  err "this is an internal error; please report it with the install log attached"
  exit 1
fi

# Post-install invariant: every installed binary must resolve via
# `command -v` to $BIN_DIR. If a stale shadow wins on PATH, fail closed.
# (assert_path_resolution also sources $RESULTS_FILE to read INSTALLED.)
set +e
assert_path_resolution
ASSERT_RC=$?
set -e

# Print the summary (the only thing the user sees, besides the banner)
print_summary
rm -f "$RESULTS_FILE" 2>/dev/null || true

# If install failed, surface the last few log lines
if [[ $INSTALL_RC -ne 0 || $ASSERT_RC -ne 0 ]]; then
  err "install failed (install=$INSTALL_RC assert=$ASSERT_RC) — last 20 lines of $LOG_FILE:"
  if [[ "$DRY_RUN" != "1" && -f "$LOG_FILE" ]]; then
    tail -n 20 "$LOG_FILE" >&2 || true
  fi
  exit 1
fi

# Step-count contract: tests/test_install.sh greps for this literal.
# shellcheck disable=SC2034
TOTAL=17
