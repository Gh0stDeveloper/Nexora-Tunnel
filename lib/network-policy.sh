#!/usr/bin/env bash
[[ -n "${NEXORA_TUNNEL_NETWORK_POLICY_LOADED:-}" ]] && return 0
NEXORA_TUNNEL_NETWORK_POLICY_LOADED=1

network_json_temp_file() {
  local label="${1:-nexora-tunnel-network-config}"
  mktemp --suffix=.json "/tmp/${label}.XXXXXX"
}

# Override the base helper from install-runtime with protocol-aware rewrites.
# The files are backed up by the active transaction before modification.
network_prepare_ipv4_only_configs() {
  local tmp
  local xray_config="${NEXORA_TUNNEL_XRAY_CONFIG:-/etc/xray/config.json}"
  local xray_binary="${NEXORA_TUNNEL_XRAY_BINARY:-/usr/local/bin/xray}"
  local hysteria1_config="${NEXORA_TUNNEL_HYSTERIA1_CONFIG:-/etc/hysteria1/config.json}"
  local singbox_binary="${NEXORA_TUNNEL_SINGBOX_BINARY:-/usr/local/bin/sing-box-nexora-tunnel}"
  local hysteria2_config="${NEXORA_TUNNEL_HYSTERIA2_CONFIG:-/etc/hysteria2/config.yaml}"
  local zivpn_config="${NEXORA_TUNNEL_ZIVPN_CONFIG:-/etc/zivpn/config.json}"

  if [[ -s "$xray_config" ]]; then
    backup_path "$xray_config"
    tmp="$(network_json_temp_file nexora-tunnel-xray-ipv4)"
    jq '
      (.inbounds[] |
        select(.tag == "vless-tls-dispatcher" or .tag == "vless-plain-public") |
        .listen) = "0.0.0.0"
    ' "$xray_config" > "$tmp"
    "$xray_binary" run -test -config "$tmp"
    install -m 600 "$tmp" "$xray_config"
    rm -f "$tmp"
  fi

  if [[ -s "$hysteria1_config" ]]; then
    backup_path "$hysteria1_config"
    tmp="$(network_json_temp_file nexora-tunnel-hysteria-ipv4)"
    jq '(.inbounds[] | select(.tag == "hy1-inbound") | .listen)="0.0.0.0"' \
      "$hysteria1_config" > "$tmp"
    "$singbox_binary" check -c "$tmp"
    install -m 640 -o root -g nexora-tunnel-hysteria "$tmp" "$hysteria1_config"
    rm -f "$tmp"
  fi

  if [[ -s "$hysteria2_config" ]]; then
    backup_path "$hysteria2_config"
    sed -i -E 's|^listen:.*|listen: 0.0.0.0:36713|' "$hysteria2_config"
  fi

  if [[ -s "$zivpn_config" ]]; then
    backup_path "$zivpn_config"
    tmp="$(network_json_temp_file nexora-tunnel-zivpn-ipv4)"
    jq '.listen="0.0.0.0:5667"' "$zivpn_config" > "$tmp"
    jq empty "$tmp"
    install -m 600 "$tmp" "$zivpn_config"
    rm -f "$tmp"
  fi
}
