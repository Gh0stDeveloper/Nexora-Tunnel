#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
export NEXORA_TUNNEL_ROOT="$ROOT"
export NEXORA_TUNNEL_DRY_RUN=1
export NEXORA_TUNNEL_STATE="$(mktemp -d /tmp/nexora-tunnel-test-state.XXXXXX)"
trap 'rm -rf "$NEXORA_TUNNEL_STATE"' EXIT

stage() { printf 'TEST: %s\n' "$1"; }
index_of() {
  local needle="$1" index
  shift
  local values=("$@")
  for index in "${!values[@]}"; do
    [[ "${values[$index]}" == "$needle" ]] && { printf '%s' "$index"; return 0; }
  done
  return 1
}

stage source-libraries
for file in common logging backup rollback systemd firewall nat secrets validation modules; do
  # shellcheck disable=SC1090
  source "$ROOT/lib/$file.sh"
done

stage utility-functions
[[ "$(join_by , a b c)" == a,b,c ]]
[[ "$(normalize_architecture)" =~ ^(amd64|arm64|arm|386)$ ]]

stage module-registry
load_module_registry
for module in ssh xray hysteria hysteria2 udp-custom slowdns slipstream zivpn webmin legacy-all; do
  module_exists "$module"
done

stage nounset-safe-module-state
module_mark_installed legacy-all
module_mark_uninstalled legacy-all

stage optional-finalizer-state
(
  finalizer="$ROOT/bin/nexora-tunnel-finalize-install"
  eval "$(awk '/^\[\[ "\$\{EUID:-/{exit} {print}' "$finalizer")"
  missing="$NEXORA_TUNNEL_STATE/does-not-exist.txt"
  [[ -z "$(read_optional_state_value "$missing")" ]]
  printf 'ns.example.test\r\n' > "$NEXORA_TUNNEL_STATE/slowdns_ns.txt"
  [[ "$(read_optional_state_value "$NEXORA_TUNNEL_STATE/slowdns_ns.txt")" == ns.example.test ]]
)

stage certificate-common-name
NEXORA_TUNNEL_DOMAIN='invalid/domain:with spaces-and-a-name-that-is-deliberately-longer-than-sixty-four-characters.example'
common_name="$(ssh_certificate_common_name)"
[[ ${#common_name} -le 64 ]]
[[ "$common_name" =~ ^[A-Za-z0-9.-]+$ ]]
unset NEXORA_TUNNEL_DOMAIN

stage recursive-dependencies
requested=(hysteria2 slipstream)
resolve_module_dependencies requested
printf 'resolved: %s\n' "${requested[*]}"
for module in ssh xray hysteria2 slowdns slipstream; do
  index_of "$module" "${requested[@]}" >/dev/null
done
ssh_index="$(index_of ssh "${requested[@]}")"
xray_index="$(index_of xray "${requested[@]}")"
hysteria_index="$(index_of hysteria2 "${requested[@]}")"
slowdns_index="$(index_of slowdns "${requested[@]}")"
slipstream_index="$(index_of slipstream "${requested[@]}")"
((ssh_index < xray_index && xray_index < hysteria_index))
((ssh_index < slowdns_index && slowdns_index < slipstream_index))

stage configurable-dns-listeners
NEXORA_TUNNEL_SLOWDNS_LISTEN_PORT=5353
unset NEXORA_TUNNEL_SLOWDNS_LISTEN_ADDRESS || true
[[ "$(slowdns_ports)" == 'udp 5353 0.0.0.0/0 public' ]]
NEXORA_TUNNEL_SLOWDNS_LISTEN_ADDRESS=127.0.0.1
[[ -z "$(slowdns_ports)" ]]
NEXORA_TUNNEL_SLIPSTREAM_DNS_PORT=5354
unset NEXORA_TUNNEL_SLIPSTREAM_DNS_ADDRESS || true
[[ "$(slipstream_ports)" == 'udp 5354 0.0.0.0/0 public' ]]
NEXORA_TUNNEL_SLIPSTREAM_DNS_ADDRESS=127.0.0.1
[[ -z "$(slipstream_ports)" ]]
unset NEXORA_TUNNEL_SLOWDNS_LISTEN_PORT NEXORA_TUNNEL_SLOWDNS_LISTEN_ADDRESS
unset NEXORA_TUNNEL_SLIPSTREAM_DNS_PORT NEXORA_TUNNEL_SLIPSTREAM_DNS_ADDRESS

stage configurable-nat-ranges
NEXORA_TUNNEL_HYSTERIA1_NAT_START=21000
NEXORA_TUNNEL_HYSTERIA1_NAT_END=22000
NEXORA_TUNNEL_HYSTERIA1_PORT=36712
NEXORA_TUNNEL_HYSTERIA1_NAT_EXEMPT=36713,36717
read -r nat_start nat_end nat_target nat_exempt < <(nat_profile_values hysteria1)
[[ "$nat_start $nat_end $nat_target $nat_exempt" == '21000 22000 36712 36713,36717' ]]
nat_validate_values "$nat_start" "$nat_end" "$nat_target" "$nat_exempt"
mapfile -t exemptions < <(nat_exemption_ports "$nat_exempt")
[[ "${exemptions[*]}" == '36713 36717' ]]
if (nat_validate_values 50000 20000 5667 ""); then
  printf 'invalid NAT range was accepted\n' >&2
  exit 1
fi
if (nat_validate_values 20000 50000 36712 '36713,bad'); then
  printf 'invalid NAT exemption was accepted\n' >&2
  exit 1
fi
unset NEXORA_TUNNEL_HYSTERIA1_NAT_START NEXORA_TUNNEL_HYSTERIA1_NAT_END NEXORA_TUNNEL_HYSTERIA1_PORT NEXORA_TUNNEL_HYSTERIA1_NAT_EXEMPT

stage nat-status-matching
(
  NEXORA_TUNNEL_DRY_RUN=0
  firewall_backend() { printf iptables; }
  iptables-save() { printf '%s\n' '-A PREROUTING -p udp -m comment --comment "nexora-tunnel-nat:hysteria1" -j DNAT'; }
  nat_is_present hysteria1
  if nat_is_present zivpn; then
    printf 'absent NAT profile was reported as present\n' >&2
    exit 1
  fi
)
(
  NEXORA_TUNNEL_DRY_RUN=0
  firewall_backend() { printf nft; }
  nft() { printf '%s\n' 'udp dport 21000-22000 dnat to :36712 comment "nexora-tunnel-nat:hysteria1" # handle 8'; }
  nat_is_present hysteria1
)

stage secret-generation
secret="$(random_secret 32)"
[[ ${#secret} -eq 32 && "$secret" =~ ^[a-f0-9]+$ ]]

stage managed-user-removal
mkdir -p "$NEXORA_TUNNEL_STATE/system-users"
printf 'created_at=%s\ngroup_created=0\n' "$(date -Is)" > "$NEXORA_TUNNEL_STATE/system-users/test-service"
remove_managed_system_user test-service

stage empty-firewall-removal
(
  NEXORA_TUNNEL_DRY_RUN=0
  firewall_backend() { printf ufw; }
  ufw() {
    if [[ "${1:-}" == status ]]; then
      printf 'Status: active\n'
    fi
    return 0
  }
  firewall_close_port tcp 443
)
(
  NEXORA_TUNNEL_DRY_RUN=0
  firewall_backend() { printf nft; }
  nft() { return 0; }
  firewall_close_port udp 36713
)

stage transaction-commit-guard
transaction_dir="$NEXORA_TUNNEL_STATE/transactions/rolled-back-test"
mkdir -p "$transaction_dir"
printf '%s\n' ROLLED_BACK > "$transaction_dir/status"
if (
  NEXORA_TUNNEL_DRY_RUN=0
  NEXORA_TUNNEL_TRANSACTION_DIR="$transaction_dir"
  transaction_commit
); then
  printf 'rolled-back transaction was incorrectly committed\n' >&2
  exit 1
fi
[[ "$(transaction_status "$transaction_dir")" == ROLLED_BACK ]]

printf 'core tests: ok\n'
