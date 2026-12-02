#!/usr/bin/env bash

udp_custom_ports() { printf '%s\n' 'udp 36717'; }
udp_custom_dependencies() { printf '%s\n' ssh; }

udp_custom_default_asset() {
  local ref="${NEXORA_TUNNEL_UDP_CUSTOM_REF:-d7bb82abb6b36f1320bc349f36c0746b335a9ff9}"
  [[ "$ref" =~ ^[0-9a-fA-F]{40}$ ]] || return 1
  case "${NEXORA_TUNNEL_ARCH:-$(normalize_architecture)}" in
    amd64) printf 'https://raw.githubusercontent.com/mahpud896/UDP-Custom/%s/bin/udp-custom-linux-amd64' "$ref" ;;
    *) return 1 ;;
  esac
}

udp_custom_install_binary() {
  local url="${NEXORA_TUNNEL_UDP_CUSTOM_BINARY_URL:-}" expected="${NEXORA_TUNNEL_UDP_CUSTOM_SHA256:-}" tmp actual
  if [[ -z "$url" ]]; then
    url="$(udp_custom_default_asset)" || die "UDP Custom no publica un binario predeterminado para $NEXORA_TUNNEL_ARCH; configura URL y SHA-256."
  fi
  [[ "$url" == https://* ]] || die "UDP Custom solo puede descargarse mediante HTTPS."
  tmp="$(mktemp /tmp/nexora-tunnel-udp-custom.XXXXXX)"
  run_cmd curl -fL --retry 3 -o "$tmp" "$url"
  [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] && { rm -f "$tmp"; return 0; }
  actual="$(sha256sum "$tmp" | awk '{print tolower($1)}')"
  if [[ -n "$expected" ]]; then
    [[ "$actual" == "${expected,,}" ]] || { rm -f "$tmp"; die "El SHA-256 de UDP Custom no coincide."; }
  elif [[ "${NEXORA_TUNNEL_ALLOW_UNVERIFIED_DOWNLOADS:-0}" != 1 ]]; then
    rm -f "$tmp"
    die "El paquete no contiene el SHA-256 bloqueado de UDP Custom."
  else
    log_warn "UDP Custom se instalará sin checksum configurado: $actual"
  fi
  backup_path /usr/local/bin/udp-custom
  install -m 755 "$tmp" /usr/local/bin/udp-custom
  rm -f "$tmp"
}

udp_custom_install_badvpn() {
  local ref="${NEXORA_TUNNEL_BADVPN_REF:-1.999.130}"
  local url="${NEXORA_TUNNEL_BADVPN_SOURCE_URL:-https://codeload.github.com/ambrop72/badvpn/tar.gz/refs/tags/$ref}"
  local expected="${NEXORA_TUNNEL_BADVPN_SHA256:-}" work archive actual source build
  [[ "$url" == https://* ]] || die "BadVPN solo puede descargarse mediante HTTPS."
  [[ -n "$expected" || "${NEXORA_TUNNEL_ALLOW_UNVERIFIED_DOWNLOADS:-0}" == 1 ]] \
    || die "El paquete no contiene el SHA-256 bloqueado de BadVPN."
  work="$(mktemp -d /tmp/nexora-tunnel-badvpn.XXXXXX)"
  archive="$work/source.tar.gz"
  run_cmd curl -fL --retry 3 -o "$archive" "$url"
  if [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]]; then
    rm -rf "$work"
    return 0
  fi
  actual="$(sha256sum "$archive" | awk '{print tolower($1)}')"
  if [[ -n "$expected" ]]; then
    [[ "$actual" == "${expected,,}" ]] || { rm -rf "$work"; die "El SHA-256 del código fuente de BadVPN no coincide."; }
  else
    log_warn "BadVPN se compilará sin checksum configurado: $actual"
  fi
  tar -xzf "$archive" -C "$work"
  source="$(find "$work" -mindepth 1 -maxdepth 1 -type d | head -n1)"
  [[ -n "$source" && -f "$source/CMakeLists.txt" ]] || { rm -rf "$work"; die "El archivo de BadVPN no contiene CMakeLists.txt."; }
  build="$work/build"
  cmake -S "$source" -B "$build" \
    -DBUILD_NOTHING_BY_DEFAULT=1 \
    -DBUILD_UDPGW=1 \
    -DCMAKE_BUILD_TYPE=Release
  cmake --build "$build" --target badvpn-udpgw --parallel "$(nproc)"
  [[ -x "$build/udpgw/badvpn-udpgw" ]] || { rm -rf "$work"; die "No se generó badvpn-udpgw."; }
  backup_path /usr/local/libexec/nexora-tunnel-badvpn-udpgw
  install -D -m 755 "$build/udpgw/badvpn-udpgw" /usr/local/libexec/nexora-tunnel-badvpn-udpgw
  rm -rf "$work"
}

udp_custom_install() {
  run_cmd apt-get update
  run_cmd apt-get install -y curl jq ca-certificates cmake make gcc libc6-dev tar
  ensure_system_user nexora-tunnel-udp
  ensure_dir 750 /etc/udp-custom
  udp_custom_install_binary
  udp_custom_install_badvpn
  backup_paths /etc/udp-custom/config.json /etc/systemd/system/nexora-tunnel-badvpn.service /etc/systemd/system/udp-custom.service
  write_file /etc/udp-custom/config.json 640 <<'EOF'
{
  "listen": ":36717",
  "stream_buffer": 33554432,
  "receive_buffer": 83886080,
  "auth": {
    "mode": "passwords"
  }
}
EOF
  [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] || chown root:nexora-tunnel-udp /etc/udp-custom/config.json
  install_systemd_unit nexora-tunnel-badvpn.service 644 <<'EOF'
[Unit]
Description=Nexora Tunnel BadVPN UDP gateway
After=network-online.target
Wants=network-online.target
Before=udp-custom.service

[Service]
Type=simple
User=nexora-tunnel-udp
Group=nexora-tunnel-udp
ExecStart=/usr/local/libexec/nexora-tunnel-badvpn-udpgw --loglevel none --listen-addr 127.0.0.1:7300 --max-clients 1000 --max-connections-for-client 10
Restart=on-failure
RestartSec=2s
NoNewPrivileges=true
PrivateTmp=true
ProtectHome=true
ProtectSystem=strict
ProtectKernelTunables=true
ProtectKernelModules=true
ProtectControlGroups=true
RestrictAddressFamilies=AF_INET AF_INET6

[Install]
WantedBy=multi-user.target
EOF
  install_systemd_unit udp-custom.service 644 <<'EOF'
[Unit]
Description=Nexora Tunnel UDP Custom Proxy
After=network-online.target nexora-tunnel-badvpn.service
Wants=network-online.target nexora-tunnel-badvpn.service

[Service]
Type=simple
User=nexora-tunnel-udp
Group=nexora-tunnel-udp
WorkingDirectory=/etc/udp-custom
ExecStart=/usr/local/bin/udp-custom server -c /etc/udp-custom/config.json
Restart=on-failure
RestartSec=2s
LimitNOFILE=1048576
NoNewPrivileges=true
PrivateTmp=true
ProtectHome=true
ProtectSystem=strict
ProtectKernelTunables=true
ProtectKernelModules=true
ProtectControlGroups=true
ReadOnlyPaths=/etc/udp-custom

[Install]
WantedBy=multi-user.target
EOF
  safe_restart_service nexora-tunnel-badvpn "test -x /usr/local/libexec/nexora-tunnel-badvpn-udpgw"
  safe_restart_service udp-custom "jq empty /etc/udp-custom/config.json && runuser -u nexora-tunnel-udp -- test -r /etc/udp-custom/config.json"
}

udp_custom_uninstall() {
  safe_stop_disable_service udp-custom
  safe_stop_disable_service nexora-tunnel-badvpn
  backup_paths /etc/udp-custom /etc/systemd/system/udp-custom.service /etc/systemd/system/nexora-tunnel-badvpn.service /usr/local/bin/udp-custom /usr/local/libexec/nexora-tunnel-badvpn-udpgw
  run_cmd rm -rf /etc/udp-custom
  run_cmd rm -f /etc/systemd/system/udp-custom.service /etc/systemd/system/nexora-tunnel-badvpn.service /usr/local/bin/udp-custom /usr/local/libexec/nexora-tunnel-badvpn-udpgw
  systemd_reload
  remove_managed_system_user nexora-tunnel-udp
  firewall_close_port udp 36717
}

udp_custom_validate() {
  [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] && return 0
  [[ -x /usr/local/bin/udp-custom && -x /usr/local/libexec/nexora-tunnel-badvpn-udpgw && -s /etc/udp-custom/config.json ]]
  jq empty /etc/udp-custom/config.json
  runuser -u nexora-tunnel-udp -- test -r /etc/udp-custom/config.json
  systemctl is-active --quiet udp-custom
  systemctl is-active --quiet nexora-tunnel-badvpn
}

udp_custom_doctor() {
  local failed=0
  printf 'service=%s badvpn=%s port=' "$(systemctl is-active udp-custom 2>/dev/null || true)" "$(systemctl is-active nexora-tunnel-badvpn 2>/dev/null || true)"
  systemctl is-active --quiet udp-custom || failed=1
  systemctl is-active --quiet nexora-tunnel-badvpn || failed=1
  if port_is_listening udp 36717; then printf open; else printf closed; failed=1; fi
  printf ' badvpn7300='
  if port_is_listening tcp 7300 any; then printf open; else printf closed; failed=1; fi
  printf ' config='
  if jq empty /etc/udp-custom/config.json >/dev/null 2>&1; then printf valid; else printf invalid; failed=1; fi
  printf '\n'
  return "$failed"
}
