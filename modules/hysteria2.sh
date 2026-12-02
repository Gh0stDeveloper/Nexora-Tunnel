#!/usr/bin/env bash

hysteria2_ports() { printf '%s\n' 'udp 36713'; }
hysteria2_dependencies() { printf '%s\n' xray; }

hysteria2_asset_name() {
  case "${NEXORA_TUNNEL_ARCH:-$(normalize_architecture)}" in
    amd64) printf hysteria-linux-amd64 ;;
    386) printf hysteria-linux-386 ;;
    arm64) printf hysteria-linux-arm64 ;;
    arm) printf hysteria-linux-arm ;;
    *) return 1 ;;
  esac
}

hysteria2_install_binary() {
  local version="${NEXORA_TUNNEL_HYSTERIA2_VERSION:-app/v2.9.3}" asset tmp base expected actual
  asset="$(hysteria2_asset_name)" || die "Arquitectura Hysteria 2 no soportada."
  tmp="$(mktemp -d /tmp/nexora-tunnel-hysteria2.XXXXXX)"
  base="https://github.com/apernet/hysteria/releases/download/${version}"
  run_cmd curl -fL --retry 3 -o "$tmp/$asset" "$base/$asset"
  run_cmd curl -fL --retry 3 -o "$tmp/hashes.txt" "$base/hashes.txt"
  [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] && { rm -rf "$tmp"; return 0; }
  expected="$(awk -v asset="$asset" '$2 == asset || $2 == "build/" asset || $2 == "*" asset {print tolower($1); exit}' "$tmp/hashes.txt")"
  actual="$(sha256sum "$tmp/$asset" | awk '{print tolower($1)}')"
  [[ -n "$expected" && "$actual" == "$expected" ]] || {
    rm -rf "$tmp"
    die "La verificación SHA-256 de Hysteria 2 falló."
  }
  backup_path /usr/local/bin/hysteria2
  install -m 755 "$tmp/$asset" /usr/local/bin/hysteria2.new
  mv -f /usr/local/bin/hysteria2.new /usr/local/bin/hysteria2
  rm -rf "$tmp"
}

hysteria2_install_auth_helper() {
  write_file /usr/local/libexec/nexora-tunnel-hysteria2-auth 750 <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail
user_db=/etc/hysteria2/users.txt
auth="${2:-}"
[[ -n "$auth" && -r "$user_db" ]] || exit 1
awk -v token="$auth" '$2 == token {print $1; found=1; exit} END {exit !found}' "$user_db"
EOF
  [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] || chown root:nexora-tunnel-hysteria2 /usr/local/libexec/nexora-tunnel-hysteria2-auth
}

hysteria2_install_expiry() {
  # ACC-L2: el job de expiración usa lock con timeout (flock -w 30), archivo
  # temporal mktemp, validación del resultado antes de instalarlo y respaldo
  # para restaurar si la instalación falla, como los jobs de Xray/Hysteria.
  write_file /usr/local/sbin/nexora-tunnel-hysteria2-expire 700 <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail
umask 077
user_db=/etc/hysteria2/users.txt
[[ -f "$user_db" ]] || exit 0
exec 9>/run/lock/nexora-tunnel-hysteria2.lock
flock -w 30 9
work="$(mktemp /tmp/nexora-tunnel-hysteria2-users.XXXXXX)"
trap 'rm -f "$work" "$work.backup"' EXIT
awk -v today="$(date +%Y-%m-%d)" '$3 >= today' "$user_db" > "$work"
# Validar el resultado antes de tocar el archivo vivo: cada línea debe tener
# 3 campos (usuario, token, expiración YYYY-MM-DD).
awk 'NF != 3 {exit 1} $3 !~ /^[0-9]{4}-[0-9]{2}-[0-9]{2}$/ {exit 1}' "$work" \
  || { echo "nexora-tunnel-hysteria2-expire: resultado inválido; se conserva $user_db" >&2; exit 1; }
cp -p "$user_db" "$work.backup"
install -m 640 -o root -g nexora-tunnel-hysteria2 "$work" "$user_db" \
  || { install -m 640 -o root -g nexora-tunnel-hysteria2 "$work.backup" "$user_db"; exit 1; }
EOF
  write_file /etc/cron.d/nexora-tunnel-hysteria2-expiry 644 <<'EOF'
11 0 * * * root /usr/local/sbin/nexora-tunnel-hysteria2-expire >/dev/null 2>&1
EOF
}

hysteria2_validate_config() {
  [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] && return 0
  local work result
  work="$(mktemp -d /tmp/nexora-tunnel-hysteria2-check.XXXXXX)"
  # El listen principal y el de trafficStats (con sangría) pasan a puerto 0:
  # si no, la prueba choca con el puerto del servicio real y muere por bind.
  sed -E -e 's|^listen:.*|listen: 127.0.0.1:0|' -e 's|^([[:space:]]+)listen:.*|\1listen: 127.0.0.1:0|' /etc/hysteria2/config.yaml > "$work/config.yaml"
  chown nexora-tunnel-hysteria2:nexora-tunnel-hysteria2 "$work" "$work/config.yaml"
  chmod 700 "$work"
  chmod 600 "$work/config.yaml"
  if timeout --signal=TERM 2s runuser -u nexora-tunnel-hysteria2 -- \
    /usr/local/bin/hysteria2 server --config "$work/config.yaml" \
    >"$work/output.log" 2>&1; then
    result=0
  else
    result=$?
  fi
  if [[ "$result" -ne 124 && "$result" -ne 143 ]]; then
    sanitize_text < "$work/output.log" >&2
    rm -rf "$work"
    die "La configuración Hysteria 2 no pudo iniciar en el puerto temporal."
  fi
  rm -rf "$work"
}

hysteria2_install() {
  run_cmd apt-get update
  run_cmd apt-get install -y curl ca-certificates jq util-linux openssl
  ensure_system_user nexora-tunnel-hysteria2
  ensure_dir 750 /etc/hysteria2
  ensure_dir 755 /usr/local/libexec
  hysteria2_install_binary
  hysteria2_install_auth_helper

  local initial_token obfs traffic_secret
  initial_token="$(secret_get_or_create NEXORA_TUNNEL_HYSTERIA2_PASSWORD 32)"
  obfs="${NEXORA_TUNNEL_HYSTERIA2_OBFS:-$(secret_get_or_create NEXORA_TUNNEL_HYSTERIA2_OBFS 24)}"
  # ACC-H7: secreto de la API de tráfico (Traffic Stats). Sin él no hay
  # monitor en vivo ni detector de sobre-límite para Hysteria2.
  traffic_secret="$(secret_get_or_create NEXORA_TUNNEL_HYSTERIA2_TRAFFIC_SECRET 32)"

  backup_paths \
    /etc/hysteria2/config.yaml \
    /etc/hysteria2/users.txt \
    /etc/hysteria2/server.crt \
    /etc/hysteria2/server.key \
    /etc/systemd/system/hysteria2.service

  if [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" != 1 ]]; then
    install -m 644 -o root -g nexora-tunnel-hysteria2 /etc/xray/xray.crt /etc/hysteria2/server.crt
    install -m 640 -o root -g nexora-tunnel-hysteria2 /etc/xray/xray.key /etc/hysteria2/server.key
  fi

  if [[ ! -s /etc/hysteria2/users.txt ]]; then
    [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] || \
      printf 'default %s %s\n' "$initial_token" "$(date -d '+365 days' +%Y-%m-%d)" > /etc/hysteria2/users.txt
  fi
  if [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" != 1 ]]; then
    chown root:nexora-tunnel-hysteria2 /etc/hysteria2/users.txt
    chmod 640 /etc/hysteria2/users.txt
  fi

  write_file /etc/hysteria2/config.yaml 640 <<EOF
listen: :36713
tls:
  cert: /etc/hysteria2/server.crt
  key: /etc/hysteria2/server.key
auth:
  type: command
  command: /usr/local/libexec/nexora-tunnel-hysteria2-auth
obfs:
  type: salamander
  salamander:
    password: "$obfs"
masquerade:
  type: proxy
  proxy:
    url: https://www.microsoft.com/
    rewriteHost: true
bandwidth:
  up: 1 gbps
  down: 1 gbps
# ACC-H7: API de tráfico en loopback (GET /online, POST /kick). La escucha
# solo en 127.0.0.1 y el secreto impiden que nadie más la use; el monitor y
# el detector la consultan con el secreto de /etc/nexora-tunnel/secrets.env.
trafficStats:
  listen: 127.0.0.1:10294
  secret: "$traffic_secret"
EOF
  [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] || {
    chown root:nexora-tunnel-hysteria2 /etc/hysteria2 /etc/hysteria2/config.yaml
    chmod 750 /etc/hysteria2
  }

  install_systemd_unit hysteria2.service 644 <<'EOF'
[Unit]
Description=Nexora Tunnel Hysteria 2
After=network-online.target xray.service
Wants=network-online.target

[Service]
Type=simple
User=nexora-tunnel-hysteria2
Group=nexora-tunnel-hysteria2
ExecStart=/usr/local/bin/hysteria2 server --config /etc/hysteria2/config.yaml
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
ReadOnlyPaths=/etc/hysteria2
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
AmbientCapabilities=CAP_NET_BIND_SERVICE

[Install]
WantedBy=multi-user.target
EOF

  hysteria2_install_expiry
  hysteria2_install_limit_checker
  hysteria2_validate_config
  safe_restart_service hysteria2
}

hysteria2_install_limit_checker() {
  # ACC-H7: detector de sobre-límite Hysteria2. Lee /online de la API de
  # tráfico (EXACTAMENTE la misma fuente que el monitor) y escribe las
  # cuentas sobre su límite en /etc/nexora-tunnel/hysteria2-over-limit.tsv
  # (usuario<TAB>en línea<TAB>máx<TAB>fecha). NO desconecta solo: la API
  # /kick desconecta TODAS las sesiones del usuario (no permite elegir las
  # más antiguas), así que la desconexión es manual:
  # `nexora-tunnel-account kick hysteria2 <usuario>` o suspender la cuenta.
  ensure_dir 700 /etc/nexora-tunnel
  write_file /usr/local/sbin/nexora-tunnel-hysteria2-limit 700 <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail
# Detector de sobre-límite Hysteria2 (ACC-H7): solo detecta y marca.
limits="${NEXORA_TUNNEL_HYSTERIA2_LIMITS:-/etc/nexora-tunnel/hysteria2-limits.tsv}"
flags="${NEXORA_TUNNEL_HYSTERIA2_OVER_LIMIT:-/etc/nexora-tunnel/hysteria2-over-limit.tsv}"
api="${NEXORA_TUNNEL_HYSTERIA2_TRAFFIC_API:-http://127.0.0.1:10294}"
secrets_file="${NEXORA_TUNNEL_SECRETS_FILE:-/etc/nexora-tunnel/secrets.env}"
secret="$(awk -F= '$1 == "NEXORA_TUNNEL_HYSTERIA2_TRAFFIC_SECRET" {gsub(/[\047\042]/, "", $2); print $2; exit}' "$secrets_file" 2>/dev/null || true)"
[[ -n "$secret" && -s "$limits" ]] || exit 0
exec 9>/run/lock/nexora-tunnel-hysteria2-limit.lock
flock -n 9 || exit 0
work="$(mktemp -d /tmp/nexora-tunnel-hysteria2-limit.XXXXXX)"
trap 'rm -rf "$work"' EXIT
# INF-L2: el secreto nunca va en argv (visible con ps): se entrega a curl
# por stdin con --config -, como en telegram_notify.
online="$(printf 'header = "Authorization: %s"\n' "$secret"   | curl -fsS --config - --max-time 5 "$api/online" 2>/dev/null)" || exit 0
printf '%s' "$online" | jq -r 'to_entries[] | "\(.key)\t\(.value)"' > "$work/online.tsv" 2>/dev/null || exit 0
now="$(date -Is)"
: > "$work/flags.tsv"
while IFS=$'\t' read -r user count; do
  [[ -n "$user" ]] || continue
  max="$(awk -F '\t' -v u="$user" '$1 == u {print $2; exit}' "$limits" 2>/dev/null || true)"
  [[ "$max" =~ ^[0-9]+$ && "$max" -gt 0 && "$count" -gt "$max" ]] || continue
  printf '%s\t%s\t%s\t%s\n' "$user" "$count" "$max" "$now" >> "$work/flags.tsv"
done < "$work/online.tsv"
install -m 600 "$work/flags.tsv" "$flags"
EOF
  install_systemd_unit nexora-tunnel-hysteria2-limit.service 644 <<'EOF'
[Unit]
Description=Detect Nexora Tunnel Hysteria2 accounts over their session limit
After=hysteria2.service

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/nexora-tunnel-hysteria2-limit
User=root
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=full
ProtectHome=true
ReadOnlyPaths=/etc/nexora-tunnel/hysteria2-limits.tsv
EOF
  install_systemd_unit nexora-tunnel-hysteria2-limit.timer 644 <<'EOF'
[Unit]
Description=Run Nexora Tunnel Hysteria2 over-limit detector

[Timer]
OnBootSec=1min
OnUnitActiveSec=1min
AccuracySec=10s
Persistent=true

[Install]
WantedBy=timers.target
EOF
  safe_restart_service nexora-tunnel-hysteria2-limit.timer
}

hysteria2_uninstall() {
  safe_stop_disable_service hysteria2
  safe_stop_disable_service nexora-tunnel-hysteria2-limit.timer
  backup_paths \
    /etc/hysteria2 \
    /etc/systemd/system/hysteria2.service \
    /usr/local/bin/hysteria2 \
    /usr/local/libexec/nexora-tunnel-hysteria2-auth \
    /usr/local/sbin/nexora-tunnel-hysteria2-expire \
    /usr/local/sbin/nexora-tunnel-hysteria2-limit \
    /etc/systemd/system/nexora-tunnel-hysteria2-limit.service \
    /etc/systemd/system/nexora-tunnel-hysteria2-limit.timer \
    /etc/nexora-tunnel/hysteria2-over-limit.tsv \
    /etc/cron.d/nexora-tunnel-hysteria2-expiry
  run_cmd rm -rf /etc/hysteria2
  run_cmd rm -f \
    /etc/systemd/system/hysteria2.service \
    /usr/local/bin/hysteria2 \
    /usr/local/libexec/nexora-tunnel-hysteria2-auth \
    /usr/local/sbin/nexora-tunnel-hysteria2-expire \
    /usr/local/sbin/nexora-tunnel-hysteria2-limit \
    /etc/systemd/system/nexora-tunnel-hysteria2-limit.service \
    /etc/systemd/system/nexora-tunnel-hysteria2-limit.timer \
    /etc/nexora-tunnel/hysteria2-over-limit.tsv \
    /etc/cron.d/nexora-tunnel-hysteria2-expiry
  systemd_reload
  remove_managed_system_user nexora-tunnel-hysteria2
  firewall_close_port udp 36713
}

hysteria2_validate() {
  [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] && return 0
  [[ -x /usr/local/bin/hysteria2 ]]
  [[ -s /etc/hysteria2/config.yaml && -s /etc/hysteria2/users.txt ]]
  [[ -s /etc/hysteria2/server.crt && -s /etc/hysteria2/server.key ]]
  runuser -u nexora-tunnel-hysteria2 -- test -r /etc/hysteria2/config.yaml
  runuser -u nexora-tunnel-hysteria2 -- test -r /etc/hysteria2/users.txt
  runuser -u nexora-tunnel-hysteria2 -- test -r /etc/hysteria2/server.key
  openssl x509 -in /etc/hysteria2/server.crt -noout >/dev/null
}

hysteria2_doctor() {
  local failed=0
  printf 'service=%s port=' "$(systemctl is-active hysteria2 2>/dev/null || true)"
  systemctl is-active --quiet hysteria2 || failed=1
  if port_is_listening udp 36713; then printf open; else printf closed; failed=1; fi
  printf ' users=%s tls=' "$(wc -l < /etc/hysteria2/users.txt 2>/dev/null || printf 0)"
  if openssl x509 -in /etc/hysteria2/server.crt -noout >/dev/null 2>&1; then printf valid; else printf invalid; failed=1; fi
  printf '\n'
  return "$failed"
}
