#!/usr/bin/env bash
# La instalación completa (legacy-all) admite ARM64 y Ubuntu 26.04:
#  - el contrato de arquitectura de legacy-all acepta amd64 y arm64;
#  - validate_operating_system acepta ubuntu:26.04;
#  - el instalador de componentes bloqueados elige los artefactos ARM64
#    de sing-box y ZiVPN, compila SlowDNS desde el commit fijado de dnstt
#    y omite UDP Custom (sin binario ARM64) sin fallar;
#  - los módulos legacy no exigen el SHA amd64 de SlowDNS en ARM64 y no
#    crean el servicio de UDP Custom si no hay binario.
set -u
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
FAILURES=0
CHECKS=0
ok()   { CHECKS=$((CHECKS + 1)); printf 'ok %s\n' "$1"; }
fail() { CHECKS=$((CHECKS + 1)); FAILURES=$((FAILURES + 1)); printf 'FAIL %s\n' "$1" >&2; }
check() { local label="$1"; shift; if "$@"; then ok "$label"; else fail "$label"; fi; }
not() { ! "$@"; }
has() { grep -qF -- "$1" <<< "$2"; }

# --- contrato de arquitectura ---
contract="$(
  # shellcheck disable=SC1091
  source "$ROOT/lib/architecture.sh"
  legacy_all_supported_architectures | tr '\n' ' '
)"
check "legacy-all admite amd64" grep -qw amd64 <<< "$contract"
check "legacy-all admite arm64" grep -qw arm64 <<< "$contract"

# --- sistema operativo ---
os_ok() { # os_ok <ID> <VERSION_ID>
  (
    T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
    printf 'ID=%s\nVERSION_ID="%s"\n' "$1" "$2" > "$T/os-release"
    die() { exit 1; }
    log_warn() { :; }
    # shellcheck disable=SC1091
    source "$ROOT/lib/validation.sh"
    sed "s#/etc/os-release#$T/os-release#g" <(declare -f validate_operating_system) > "$T/f.sh"
    # shellcheck disable=SC1091
    source "$T/f.sh"
    NEXORA_TUNNEL_ALLOW_UNTESTED_PLATFORM=0 validate_operating_system
  )
}
check "Ubuntu 26.04 aceptado" os_ok ubuntu 26.04
check "Ubuntu 24.04 aceptado" os_ok ubuntu 24.04
check "Ubuntu 18.04 rechazado" not os_ok ubuntu 18.04

# --- componentes bloqueados ---
LOCKED="$ROOT/bin/nexora-tunnel-install-locked-component"
fn() { awk -v f="$1()" 'index($0, f) == 1 {on=1} on {print} on && /^}$/ {exit}' "$LOCKED"; }
check "sing-box usa el artefacto ARM64 en arm64" has NEXORA_TUNNEL_SINGBOX_ARM64_BINARY_URL "$(fn install_sing_box)"
check "ZiVPN usa el artefacto ARM64 en arm64" has NEXORA_TUNNEL_ZIVPN_ARM64_BINARY_URL "$(fn install_zivpn)"
check "SlowDNS en arm64 compila desde el commit fijado" has install_slowdns_from_source "$(fn install_slowdns)"
src="$(fn install_slowdns_from_source)"
check "dnstt: verifica el commit tras el checkout" grep -q 'rev-parse HEAD' <<< "$src"
check "dnstt: dependencias verificadas por go.sum (-mod=readonly)" grep -q 'GOFLAGS=-mod=readonly' <<< "$src"
check "dnstt: sin descarga de toolchains (GOTOOLCHAIN=local)" grep -q 'GOTOOLCHAIN=local' <<< "$src"
# shellcheck disable=SC1091
source "$ROOT/config/versions.env"
check "versions.env fija DNSTT_COMMIT (40 hex)" bash -c "[[ '${DNSTT_COMMIT:-}' =~ ^[0-9a-f]{40}\$ ]]"
check "versions.env fija DNSTT_REPO https" bash -c "[[ '${DNSTT_REPO:-}' == https://* ]]"

# UDP Custom en arm64: termina bien sin instalar nada.
udp_skip() {
  (
    T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
    cat > "$T/uname" <<'EOF'
#!/bin/bash
[[ "$1" == -m ]] && { echo aarch64; exit 0; }
exec /bin/uname "$@"
EOF
    chmod 755 "$T/uname"
    out="$(PATH="$T:$PATH" bash -c "
      log_warn() { echo \"WARN \$*\"; }
      locked_error() { echo \"ERROR \$*\"; exit 1; }
      prepare_shared_tmp() { echo 'NO DEBERIA DESCARGAR'; exit 1; }
      $(fn locked_architecture)
      $(fn install_udp_custom)
      install_udp_custom
    ")" || return 1
    grep -q '^WARN UDP Custom no tiene binario' <<< "$out"
  )
}
check "UDP Custom en arm64 se omite con aviso y sin error" udp_skip

# --- módulos legacy ---
check "60-slowdns no exige el SHA amd64 fuera de x86_64" \
  grep -q 'if \[\[ "$(uname -m)" != x86_64 \]\]; then' "$ROOT/legacy/modules/60-slowdns.sh"
check "65-udp-zivpn crea el servicio UDP Custom solo con binario" \
  grep -q '^if \[\[ -s /root/udp/udp-custom \]\]; then' "$ROOT/legacy/modules/65-udp-zivpn.sh"

printf 'arm64 legacy: %d/%d checks ok\n' "$((CHECKS - FAILURES))" "$CHECKS"
[[ "$FAILURES" -eq 0 ]]
