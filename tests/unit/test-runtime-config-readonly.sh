#!/usr/bin/env bash
set -Eeuo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
WORK="$(mktemp -d /tmp/nexora-tunnel-runtime-config.XXXXXX)"
trap 'rm -rf "$WORK"' EXIT

export NEXORA_TUNNEL_ROOT="$ROOT"
export NEXORA_TUNNEL_ETC="$WORK/existing-etc"
export NEXORA_TUNNEL_CONFIG_FILE="$NEXORA_TUNNEL_ETC/nexora-tunnel.env"
export NEXORA_TUNNEL_COMPONENT_LOCK_FILE="$WORK/missing-component-lock.env"
export NEXORA_TUNNEL_DRY_RUN=0

mkdir -p "$NEXORA_TUNNEL_ETC"
printf '%s\n' 'NEXORA_TUNNEL_TEST_READONLY_CONFIG=loaded' > "$NEXORA_TUNNEL_CONFIG_FILE"
chmod 700 "$NEXORA_TUNNEL_ETC"
chmod 600 "$NEXORA_TUNNEL_CONFIG_FILE"

# shellcheck disable=SC1091
source "$ROOT/lib/common.sh"
# shellcheck disable=SC1091
source "$ROOT/lib/logging.sh"

ensure_dir() {
  printf 'ERROR: load_runtime_config intentó modificar un directorio existente.\n' >&2
  return 91
}

load_runtime_config
[[ "${NEXORA_TUNNEL_TEST_READONLY_CONFIG:-}" == loaded ]]

unset NEXORA_TUNNEL_TEST_READONLY_CONFIG
NEXORA_TUNNEL_ETC="$WORK/missing-etc"
NEXORA_TUNNEL_CONFIG_FILE="$NEXORA_TUNNEL_ETC/nexora-tunnel.env"
ensure_called=0
ensure_dir() {
  local mode="$1" path="$2"
  [[ "$mode" == 700 ]]
  ensure_called=1
  mkdir -p "$path"
}

load_runtime_config
[[ "$ensure_called" == 1 && -d "$NEXORA_TUNNEL_ETC" ]]

printf 'runtime config read-only loading: ok\n'
