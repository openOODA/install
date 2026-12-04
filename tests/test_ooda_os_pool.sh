#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
command -v minisign >/dev/null || { echo 'minisign is required for this fixture test' >&2; exit 1; }
work=$(mktemp -d)
trap 'rmdir "$work" 2>/dev/null || true' EXIT
# Load the production helpers without running installer setup or networking.
source <(sed -n '/^ooda_os_pool_asset() {/,/^stage_ooda_os_pool_asset() (/p' "$root/install.sh" | sed '$d')
(
  cd "$work"
  linux=ooda-os-linux-x86_64
  native=ooda-os-openooda-x86_64
  trap 'rm -f -- key.pub key.sec wrong.pub wrong.sec \
    "$linux" "$native" "$linux.minisig" "$native.minisig" \
    ooda-os.SHA256SUMS ooda-os.SHA256SUMS.minisig' EXIT
  minisign -G -W -p key.pub -s key.sec -q
  minisign -G -W -p wrong.pub -s wrong.sec -q
  key=$(sed -n '2p' key.pub)
  wrong=$(sed -n '2p' wrong.pub)
  printf 'Linux fixture\n' > "$linux"
  printf 'Native fixture\n' > "$native"
  sha256sum "$linux" "$native" > ooda-os.SHA256SUMS
  sign() {
    rm -f -- "$1.minisig"
    minisign -S -W -s key.sec -m "$1" -x "$1.minisig" -q
  }
  refuse() {
    if "$@" >/dev/null 2>&1; then printf 'FAIL: expected refusal: %s\n' "$*" >&2; exit 1; fi
  }
  sign ooda-os.SHA256SUMS
  sign "$linux"
  sign "$native"
  [[ $(ooda_os_pool_asset linux x86_64) == "$linux" ]]
  [[ $(ooda_os_pool_asset openooda x86_64) == "$native" ]]
  refuse ooda_os_pool_asset windows x86_64
  refuse ooda_os_pool_asset linux aarch64
  verify_ooda_os_pool_asset . "$linux" "$key"
  verify_ooda_os_pool_asset . "$native" "$key"
  refuse verify_ooda_os_pool_asset . "$linux" "$wrong"
  printf 'Tampered\n' >> "$linux"
  refuse verify_ooda_os_pool_asset . "$linux" "$key"
  sha256sum "$linux" "$native" > ooda-os.SHA256SUMS
  refuse verify_ooda_os_pool_asset . "$linux" "$key"
  sign ooda-os.SHA256SUMS
  refuse verify_ooda_os_pool_asset . "$linux" "$key"
  sign "$linux"
  verify_ooda_os_pool_asset . "$linux" "$key"
  sha256sum "$linux" >> ooda-os.SHA256SUMS
  sign ooda-os.SHA256SUMS
  refuse verify_ooda_os_pool_asset . "$linux" "$key"
  sha256sum "$native" > ooda-os.SHA256SUMS
  sign ooda-os.SHA256SUMS
  refuse verify_ooda_os_pool_asset . "$linux" "$key"
  rm -- "$native.minisig"
  refuse verify_ooda_os_pool_asset . "$native" "$key"
)
echo 'PASS: ooda-os signed executable selection and refusal'
