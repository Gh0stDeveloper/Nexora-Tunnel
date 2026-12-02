#!/usr/bin/env bash

xray_ports() {
  cat <<'EOF'
tcp 443
tcp 80
tcp 8080
tcp 8880
EOF
}

xray_dependencies() { printf '%s\n' ssh; }

xray_asset_name() {
  case "${NEXORA_TUNNEL_ARCH:-$(normalize_architecture)}" in
    amd64) printf 'Xray-linux-64.zip' ;;
    386) printf 'Xray-linux-32.zip' ;;
    arm64) printf 'Xray-linux-arm64-v8a.zip' ;;
    arm) printf 'Xray-linux-arm32-v7a.zip' ;;
    *) return 1 ;;
  esac
}

xray_install_verified_binary() {
  local version="${NEXORA_TUNNEL_XRAY_VERSION:-v26.3.27}" asset tmp base expected actual
  asset="$(xray_asset_name)" || die "Arquitectura Xray no soportada."
  tmp="$(mktemp -d /tmp/nexora-tunnel-xray.XXXXXX)"
  base="https://github.com/XTLS/Xray-core/releases/download/${version}/${asset}"
  run_cmd curl -fL --retry 3 -o "$tmp/xray.zip" "$base"
  run_cmd curl -fL --retry 3 -o "$tmp/xray.zip.dgst" "$base.dgst"
  [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] && { rm -rf "$tmp"; return 0; }
  expected="$(awk -F'= *' 'toupper($1) == "SHA2-256" {print tolower($2); exit}' "$tmp/xray.zip.dgst")"
  actual="$(sha256sum "$tmp/xray.zip" | awk '{print tolower($1)}')"
  [[ -n "$expected" && "$actual" == "$expected" ]] || {
    rm -rf "$tmp"
    die "La verificación SHA-256 de Xray falló."
  }
  # Como en lib/update.sh (INF-M7): validar las rutas del zip antes de
  # extraerlo para que una entrada con ../ no escriba fuera del temporal.
  if command_exists zipinfo; then
    while IFS= read -r entry; do
      [[ -n "$entry" ]] || continue
      [[ "$entry" != /* && "$entry" != ../* && "$entry" != */../* && "$entry" != *'/..' ]] \
        || { rm -rf "$tmp"; die "El archivo Xray contiene una ruta insegura: $entry"; }
    done < <(zipinfo -1 "$tmp/xray.zip")
  fi
  unzip -q "$tmp/xray.zip" -d "$tmp/unpacked"
  [[ -f "$tmp/unpacked/xray" ]] || {
    rm -rf "$tmp"
    die "El archivo Xray no contiene el binario."
  }
  backup_paths \
    /usr/local/bin/xray \
    /usr/local/share/xray/geoip.dat \
    /usr/local/share/xray/geosite.dat
  install -d -m 755 /usr/local/share/xray
  install -m 755 "$tmp/unpacked/xray" /usr/local/bin/xray.new
  [[ -f "$tmp/unpacked/geoip.dat" ]] && \
    install -m 644 "$tmp/unpacked/geoip.dat" /usr/local/share/xray/geoip.dat
  [[ -f "$tmp/unpacked/geosite.dat" ]] && \
    install -m 644 "$tmp/unpacked/geosite.dat" /usr/local/share/xray/geosite.dat
  if [[ -s /etc/xray/config.json ]]; then
    /usr/local/bin/xray.new run -test -config /etc/xray/config.json || {
      rm -f /usr/local/bin/xray.new
      rm -rf "$tmp"
      die "La versión descargada rechazó la configuración Xray actual."
    }
  fi
  mv -f /usr/local/bin/xray.new /usr/local/bin/xray
  rm -rf "$tmp"
}

xray_install_grpc_router() {
  run_cmd apt-get install -y haproxy
  backup_paths \
    /etc/nexora-tunnel/haproxy-xray.cfg \
    /etc/systemd/system/nexora-tunnel-haproxy.service
  write_file /etc/nexora-tunnel/haproxy-xray.cfg 644 <<'EOF'
global
  log /dev/log local0
  maxconn 4096
  user haproxy
  group haproxy

defaults
  log global
  mode http
  option httplog
  timeout connect 5s
  timeout client 1h
  timeout server 1h

frontend xray-grpc-router
  bind 127.0.0.1:10444 accept-proxy proto h2
  acl is_vless_grpc path_beg /grpc-svc
  acl is_vmess_grpc path_beg /vmess-grpc-svc
  use_backend vless-grpc if is_vless_grpc
  use_backend vmess-grpc if is_vmess_grpc
  default_backend reject-grpc

backend vless-grpc
  mode http
  server vless 127.0.0.1:10006 proto h2 send-proxy-v2 check

backend vmess-grpc
  mode http
  server vmess 127.0.0.1:10012 proto h2 send-proxy-v2 check

backend reject-grpc
  mode http
  http-request deny deny_status 404
EOF
  install_systemd_unit nexora-tunnel-haproxy.service 644 <<'EOF'
[Unit]
Description=Nexora Tunnel internal Xray gRPC router
After=network-online.target
Wants=network-online.target

[Service]
Type=notify
ExecStart=/usr/sbin/haproxy -Ws -f /etc/nexora-tunnel/haproxy-xray.cfg -p /run/nexora-tunnel-haproxy/haproxy.pid
ExecReload=/usr/sbin/haproxy -Ws -f /etc/nexora-tunnel/haproxy-xray.cfg -p /run/nexora-tunnel-haproxy/haproxy.pid -sf $MAINPID
Restart=on-failure
RestartSec=2s
NoNewPrivileges=true
PrivateTmp=true
ProtectHome=true
ProtectSystem=strict
ReadOnlyPaths=/etc/nexora-tunnel/haproxy-xray.cfg
RuntimeDirectory=nexora-tunnel-haproxy
RuntimeDirectoryMode=0750

[Install]
WantedBy=multi-user.target
EOF
  safe_restart_service nexora-tunnel-haproxy \
    "haproxy -c -f /etc/nexora-tunnel/haproxy-xray.cfg"
}

xray_enable_access_log() {
  # ACC-H7/MON-M-03: el monitor y el detector de sobre-límite cuentan las
  # conexiones Xray desde el log de acceso (últimos 15 min, igual que el
  # monitor heredado). La plantilla instala "access": "none", con lo que esa
  # sección estaba muerta. Se activa aquí, solo si sigue en "none", con
  # validación y .backup; solo se reinicia si algo cambió.
  local config=/etc/xray/config.json tmp current
  [[ -s "$config" && -x /usr/local/bin/xray ]] || return 0
  [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] && return 0
  current="$(jq -r '.log.access // "none"' "$config" 2>/dev/null || printf none)"
  [[ "$current" == none ]] || return 0
  backup_path "$config"
  tmp="$(mktemp /etc/xray/.nexora-tunnel-access-log.XXXXXX.json)"
  jq '.log.access = "/var/log/xray/access.log" | .log.loglevel = "info"' "$config" > "$tmp" \
    || { rm -f "$tmp"; log_warn "No se pudo activar el log de acceso Xray; el monitor Xray seguirá sin datos."; return 0; }
  /usr/local/bin/xray run -test -config "$tmp" || { rm -f "$tmp"; log_warn "La configuración Xray con log de acceso no pasó la validación; se conserva la anterior."; return 0; }
  chmod 600 "$tmp"
  cp -p -- "$config" "$config.backup"
  mv -f -- "$tmp" "$config"
  log_info "Log de acceso Xray activado en /var/log/xray/access.log (necesario para el monitor y el detector de sobre-límite). El reinicio de xray al final de la instalación lo aplica."
}

xray_install_limit_checker() {
  # ACC-H7: detector de sobre-límite Xray. NO mata sesiones: Xray-core no
  # expone desconexión por usuario ni recarga de configuración, así que no
  # hay acción automática posible. Lee el log de acceso (últimos 15 min,
  # EXACTAMENTE como el monitor) y escribe las cuentas sobre su límite en
  # /etc/nexora-tunnel/xray-over-limit.tsv (usuario<TAB>en línea<TAB>máx<TAB>
  # fecha) para que el monitor las marque SOBRE LÍMITE. El camino manual es
  # `nexora-tunnel-account suspend/delete` (o `limits` para verlas).
  ensure_dir 700 /etc/nexora-tunnel
  write_file /usr/local/sbin/nexora-tunnel-xray-limit 700 <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail
# Detector de sobre-límite Xray (ACC-H7): solo detecta y marca; no mata
# sesiones porque Xray no expone desconexión por usuario.
limits="${NEXORA_TUNNEL_XRAY_LIMITS:-/etc/nexora-tunnel/xray-limits.tsv}"
access="${NEXORA_TUNNEL_XRAY_ACCESS_LOG:-/var/log/xray/access.log}"
flags="${NEXORA_TUNNEL_XRAY_OVER_LIMIT:-/etc/nexora-tunnel/xray-over-limit.tsv}"
[[ -s "$limits" && -f "$access" ]] || { rm -f "$flags"; exit 0; }
exec 9>/run/lock/nexora-tunnel-xray-limit.lock
flock -n 9 || exit 0
work="$(mktemp -d /tmp/nexora-tunnel-xray-limit.XXXXXX)"
trap 'rm -rf "$work"' EXIT
cutoff="$(date -d '15 minutes ago' '+%Y-%m-%dT%H:%M:%S' 2>/dev/null || date '+%Y-%m-%dT%H:%M:%S')"
tail -n 20000 "$access" 2>/dev/null | awk -v cutoff="$cutoff" '
  $1 >= cutoff && /accepted/ {
    email=""
    for (i=NF; i>=1; i--) { if ($i ~ /^\[.*\]$/) { email=$i; break } }
    if (email != "") { gsub(/[\[\]]/, "", email); count[email]++ }
  }
  END { for (e in count) print e "\t" count[e] }
' > "$work/counts.tsv"
now="$(date -Is)"
: > "$work/flags.tsv"
while IFS=$'\t' read -r user online; do
  [[ -n "$user" ]] || continue
  max="$(awk -F '\t' -v u="$user" '$1 == u {print $2; exit}' "$limits" 2>/dev/null || true)"
  [[ "$max" =~ ^[0-9]+$ && "$max" -gt 0 && "$online" -gt "$max" ]] || continue
  printf '%s\t%s\t%s\t%s\n' "$user" "$online" "$max" "$now" >> "$work/flags.tsv"
done < "$work/counts.tsv"
install -m 600 "$work/flags.tsv" "$flags"
EOF
  install_systemd_unit nexora-tunnel-xray-limit.service 644 <<'EOF'
[Unit]
Description=Detect Nexora Tunnel Xray accounts over their session limit
After=xray.service

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/nexora-tunnel-xray-limit
User=root
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=full
ProtectHome=true
ReadOnlyPaths=/etc/nexora-tunnel/xray-limits.tsv /var/log/xray/access.log
EOF
  install_systemd_unit nexora-tunnel-xray-limit.timer 644 <<'EOF'
[Unit]
Description=Run Nexora Tunnel Xray over-limit detector

[Timer]
OnBootSec=1min
OnUnitActiveSec=1min
AccuracySec=10s
Persistent=true

[Install]
WantedBy=timers.target
EOF
  safe_restart_service nexora-tunnel-xray-limit.timer
}

xray_install_expiry_job() {
  write_file /usr/local/sbin/nexora-tunnel-xray-expire 700 <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail
umask 077
now="$(date +%Y-%m-%d)"
config=/etc/xray/config.json
[[ -s "$config" ]] || exit 0
exec 9>/run/lock/nexora-tunnel-xray.lock
flock -w 30 9
work="$(mktemp -d /tmp/nexora-tunnel-xray-expire.XXXXXX)"
trap 'rm -rf "$work"' EXIT
mapfile -t expired < <(
  for protocol in vless vmess trojan; do
    file="/etc/xray/${protocol}.txt"
    [[ -f "$file" ]] && awk -v today="$now" '$3 < today {print $1}' "$file"
  done | sort -u
)
((${#expired[@]} > 0)) || exit 0
expired_json="$(printf '%s\n' "${expired[@]}" | jq -R . | jq -s .)"
jq --argjson expired "$expired_json" '
  (.inbounds[] | select(((.settings.clients? // null) | type) == "array") | .settings.clients) |= map(. as $client | select(($expired | index($client.email)) == null)) |
  (.inbounds[] | select(((.settings.users? // null) | type) == "array") | .settings.users) |= map(. as $user | select(($expired | index($user.email)) == null))
' "$config" > "$work/config.json"
/usr/local/bin/xray run -test -config "$work/config.json"
cp -p "$config" "$work/config.backup"
install -m 600 "$work/config.json" "$config"
if ! systemctl restart xray; then
  install -m 600 "$work/config.backup" "$config"
  systemctl restart xray || true
  exit 1
fi
for protocol in vless vmess trojan; do
  file="/etc/xray/${protocol}.txt"
  [[ -f "$file" ]] || continue
  awk -v today="$now" '$3 >= today' "$file" > "$work/${protocol}.txt"
  install -m 600 "$work/${protocol}.txt" "$file"
done
EOF
  write_file /etc/cron.d/nexora-tunnel-xray-expiry 644 <<'EOF'
7 0 * * * root /usr/local/sbin/nexora-tunnel-xray-expire >/dev/null 2>&1
EOF
}

xray_install() {
  run_cmd apt-get update
  run_cmd apt-get install -y curl unzip jq ca-certificates util-linux
  ensure_dir 700 /etc/xray
  ensure_dir 750 /var/log/xray
  xray_install_verified_binary
  backup_paths \
    /etc/xray/config.json \
    /etc/systemd/system/xray.service \
    /etc/xray/vless.txt \
    /etc/xray/vmess.txt \
    /etc/xray/trojan.txt
  # Fase 1: la plantilla solo se instala si no hay config o está vacía.
  # NEXORA_TUNNEL_FORCE=1 NUNCA borra cuentas: antes esta condición incluía
  # `|| "${NEXORA_TUNNEL_FORCE:-0}" == 1`, con lo que un `upgrade` (que exporta
  # FORCE=1) sobrescribía la config viva con la plantilla vacía (clients: []).
  if [[ ! -s /etc/xray/config.json ]]; then
    [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] || \
      install -m 600 "$NEXORA_TUNNEL_ROOT/templates/xray/config.json" /etc/xray/config.json
  fi
  [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] || {
    touch /etc/xray/vless.txt /etc/xray/vmess.txt /etc/xray/trojan.txt
    chmod 600 /etc/xray/vless.txt /etc/xray/vmess.txt /etc/xray/trojan.txt
  }
  xray_install_grpc_router
  install_systemd_unit xray.service 644 <<'EOF'
[Unit]
Description=Nexora Tunnel Xray Core
After=network-online.target nexora-tunnel-haproxy.service
Wants=network-online.target nexora-tunnel-haproxy.service

[Service]
Type=simple
User=root
ExecStart=/usr/local/bin/xray run -config /etc/xray/config.json
Restart=on-failure
RestartSec=2s
LimitNOFILE=1048576
NoNewPrivileges=true
PrivateTmp=true
ProtectHome=true
ProtectSystem=full
ReadWritePaths=/etc/xray /var/log/xray
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
AmbientCapabilities=CAP_NET_BIND_SERVICE

[Install]
WantedBy=multi-user.target
EOF
  xray_install_expiry_job
  xray_enable_access_log
  xray_install_limit_checker
  safe_restart_service xray \
    "/usr/local/bin/xray run -test -config /etc/xray/config.json"
}

xray_uninstall() {
  safe_stop_disable_service xray
  safe_stop_disable_service nexora-tunnel-haproxy
  safe_stop_disable_service nexora-tunnel-xray-limit.timer
  backup_paths \
    /etc/systemd/system/xray.service \
    /etc/systemd/system/nexora-tunnel-haproxy.service \
    /etc/nexora-tunnel/haproxy-xray.cfg \
    /etc/cron.d/nexora-tunnel-xray-expiry \
    /usr/local/sbin/nexora-tunnel-xray-expire \
    /usr/local/sbin/nexora-tunnel-xray-limit \
    /etc/systemd/system/nexora-tunnel-xray-limit.service \
    /etc/systemd/system/nexora-tunnel-xray-limit.timer \
    /etc/nexora-tunnel/xray-over-limit.tsv \
    /usr/local/bin/xray \
    /etc/xray
  run_cmd rm -f \
    /etc/systemd/system/xray.service \
    /etc/systemd/system/nexora-tunnel-haproxy.service \
    /etc/nexora-tunnel/haproxy-xray.cfg \
    /etc/cron.d/nexora-tunnel-xray-expiry \
    /usr/local/sbin/nexora-tunnel-xray-expire \
    /usr/local/sbin/nexora-tunnel-xray-limit \
    /etc/systemd/system/nexora-tunnel-xray-limit.service \
    /etc/systemd/system/nexora-tunnel-xray-limit.timer \
    /etc/nexora-tunnel/xray-over-limit.tsv \
    /usr/local/bin/xray
  run_cmd rm -rf /etc/xray
  systemd_reload
  local port
  for port in 443 80 8080 8880; do
    firewall_close_port tcp "$port"
  done
}

xray_validate() {
  [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] && return 0
  [[ -x /usr/local/bin/xray ]] || return 1
  /usr/local/bin/xray run -test -config /etc/xray/config.json
  haproxy -c -f /etc/nexora-tunnel/haproxy-xray.cfg >/dev/null
  systemctl is-active --quiet nexora-tunnel-haproxy
  systemctl is-active --quiet xray
}

xray_doctor() {
  local failed=0
  printf 'service=%s grpc-router=%s version=' \
    "$(systemctl is-active xray 2>/dev/null || true)" \
    "$(systemctl is-active nexora-tunnel-haproxy 2>/dev/null || true)"
  systemctl is-active --quiet xray || failed=1
  systemctl is-active --quiet nexora-tunnel-haproxy || failed=1
  /usr/local/bin/xray version 2>/dev/null | head -n1 || {
    printf 'not-installed'
    failed=1
  }
  printf ' config='
  if /usr/local/bin/xray run -test -config /etc/xray/config.json >/dev/null 2>&1; then
    printf valid
  else
    printf invalid
    failed=1
  fi
  printf ' haproxy='
  if haproxy -c -f /etc/nexora-tunnel/haproxy-xray.cfg >/dev/null 2>&1; then
    printf valid
  else
    printf invalid
    failed=1
  fi
  printf '\n'
  return "$failed"
}
