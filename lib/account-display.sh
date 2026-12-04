#!/usr/bin/env bash
[[ -n "${NEXORA_TUNNEL_ACCOUNT_DISPLAY_LOADED:-}" ]] && return 0
NEXORA_TUNNEL_ACCOUNT_DISPLAY_LOADED=1

if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
  ACCOUNT_CYAN=$'\033[1;36m'
  ACCOUNT_GREEN=$'\033[1;32m'
  ACCOUNT_YELLOW=$'\033[1;33m'
  ACCOUNT_WHITE=$'\033[1;37m'
  ACCOUNT_GRAY=$'\033[38;5;245m'
  ACCOUNT_RESET=$'\033[0m'
else
  ACCOUNT_CYAN=''
  ACCOUNT_GREEN=''
  ACCOUNT_YELLOW=''
  ACCOUNT_WHITE=''
  ACCOUNT_GRAY=''
  ACCOUNT_RESET=''
fi

account_is_public_ipv4() {
  local value="$1" a b c d
  [[ "$value" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
  IFS=. read -r a b c d <<< "$value"
  ((10#$a <= 255 && 10#$b <= 255 && 10#$c <= 255 && 10#$d <= 255)) || return 1

  ((10#$a == 0 || 10#$a == 10 || 10#$a == 127 || 10#$a >= 224)) && return 1
  ((10#$a == 100 && 10#$b >= 64 && 10#$b <= 127)) && return 1
  ((10#$a == 169 && 10#$b == 254)) && return 1
  ((10#$a == 172 && 10#$b >= 16 && 10#$b <= 31)) && return 1
  ((10#$a == 192 && 10#$b == 168)) && return 1
  return 0
}

account_license_public_ipv4() {
  local value=''
  if [[ -r /etc/nexora-tunnel/license-state.env ]]; then
    value="$(awk -F= '$1=="NEXORA_TUNNEL_LICENSE_SUBJECT" {sub(/^[^=]*=/,""); gsub(/^[\047\042]|[\047\042]$/,""); print; exit}' /etc/nexora-tunnel/license-state.env 2>/dev/null)"
  fi
  account_is_public_ipv4 "$value" && printf '%s' "$value"
}

account_public_ipv4() {
  local value endpoint

  value="${NEXORA_TUNNEL_PUBLIC_IPV4:-}"
  account_is_public_ipv4 "$value" && { printf '%s' "$value"; return 0; }

  value="$(account_license_public_ipv4 2>/dev/null || true)"
  account_is_public_ipv4 "$value" && { printf '%s' "$value"; return 0; }

  for endpoint in \
    https://api.ipify.org \
    https://ifconfig.me/ip \
    https://icanhazip.com; do
    value="$(curl -4fsS --connect-timeout 3 --max-time 5 "$endpoint" 2>/dev/null | tr -d '\r\n[:space:]' || true)"
    account_is_public_ipv4 "$value" && { printf '%s' "$value"; return 0; }
  done

  die "No se pudo determinar una IPv4 pública. Define NEXORA_TUNNEL_PUBLIC_IPV4 en /etc/nexora-tunnel/nexora-tunnel.env."
}

account_configured_domain() {
  local value="${NEXORA_TUNNEL_DOMAIN:-}"
  [[ -n "$value" ]] || value="$(awk -F= '$1=="NEXORA_TUNNEL_DOMAIN" {sub(/^[^=]*=/,""); gsub(/^[\047\042]|[\047\042]$/,""); print; exit}' /etc/nexora-tunnel/nexora-tunnel.env 2>/dev/null)"
  [[ -n "$value" ]] || value="$(cat /etc/nexora-tunnel/deekayvpn/domain.txt 2>/dev/null || true)"
  printf '%s' "$value"
}

account_public_host() {
  local value
  value="$(account_configured_domain)"
  [[ -n "$value" ]] || value="$(account_public_ipv4)"
  printf '%s' "$value"
}

account_uri_encode() {
  jq -rn --arg value "$1" '$value|@uri'
}

account_base64_compact() {
  if base64 --help 2>&1 | grep -q -- '-w'; then
    base64 -w0
  else
    base64 | tr -d '\n'
  fi
}

account_vmess_link() {
  local name="$1" host="$2" id="$3" network="$4" path="$5" service_name="${6:-}"
  jq -cn \
    --arg ps "$name" --arg add "$host" --arg id "$id" --arg net "$network" \
    --arg path "$path" --arg service "$service_name" '
      {
        v:"2",ps:$ps,add:$add,port:"443",id:$id,aid:"0",scy:"auto",
        net:$net,type:"none",host:$add,path:(if $net=="grpc" then $service else $path end),
        tls:"tls",sni:$add,alpn:(if $net=="grpc" then "h2" else "" end)
      }
    ' | account_base64_compact | sed 's/^/vmess:\/\//'
}

account_display_header() {
  local protocol="$1"
  printf '\n%s╔══════════════════════════════════════════════════════════════╗%s\n' "$ACCOUNT_CYAN" "$ACCOUNT_RESET"
  printf '%s║%s %sCREDENCIAL %s CREADA / CONSULTADA%s\n' \
    "$ACCOUNT_CYAN" "$ACCOUNT_RESET" "$ACCOUNT_WHITE" "${protocol^^}" "$ACCOUNT_RESET"
  printf '%s╚══════════════════════════════════════════════════════════════╝%s\n' "$ACCOUNT_CYAN" "$ACCOUNT_RESET"
}

account_display_section() {
  printf '\n%s── %s ─────────────────────────────────────────────────────%s\n' \
    "$ACCOUNT_CYAN" "$1" "$ACCOUNT_RESET"
}

account_display_field() {
  printf '%s%-20s%s %s\n' "$ACCOUNT_GRAY" "$1:" "$ACCOUNT_RESET" "$2"
}

account_display_compact() {
  printf '%s%-20s%s %s%s%s\n' \
    "$ACCOUNT_YELLOW" "$1:" "$ACCOUNT_RESET" "$ACCOUNT_GREEN" "$2" "$ACCOUNT_RESET"
}

account_show() {
  local protocol="$1" username="$2" row expires status max_sessions quota speed
  local host public_ip secret encoded obfs
  require_root
  accounts_init
  account_validate_protocol "$protocol"
  account_validate_username "$username"
  row="$(account_get_row "$protocol" "$username")"
  [[ -n "$row" ]] || die "Cuenta no registrada."
  IFS=$'\t' read -r _ _ expires status max_sessions quota speed <<< "$row"
  account_load_credential "$protocol" "$username"
  secret="$ACCOUNT_SECRET"
  public_ip="$(account_public_ipv4)"
  host="$(account_public_host)"
  encoded="$(account_uri_encode "$secret")"

  account_display_header "$protocol"
  account_display_section 'DATOS DE LA CUENTA'
  account_display_field 'Usuario' "$username"
  account_display_field 'Protocolo' "$protocol"
  account_display_field 'Estado' "$status"
  account_display_field 'Expira' "$expires"
  if [[ "$protocol" != ssh ]]; then
    # ACC-H7: el límite del TSV de protocolo (predeterminado 1) con su nota
    # de aplicación, para no prometer lo que no se aplica.
    account_display_field 'Máximo de sesiones' \
      "$(account_protocol_limit_get "$protocol" "$username") ($(account_limit_enforcement_note "$(account_limits_protocol "$protocol")"))"
  fi
  account_display_field 'IPv4 pública' "$public_ip"
  if [[ "$host" != "$public_ip" ]]; then
    account_display_field 'Host/SNI' "$host"
  fi

  case "$protocol" in
    ssh)
      account_display_field 'Contraseña' "$secret"
      account_display_field 'Puertos SSH' '22, 299'
      account_display_field 'TLS/SSL' '443, 4443'
      account_display_field 'WebSocket' '25, 2082, 2086, 10080'
      # ACC-H7: el límite por sesión solo existe para SSH. 0 = ilimitado (el
      # limitador no mata sesiones). Para el resto de protocolos no se muestra
      # ningún límite porque ninguno se aplica.
      if [[ "$max_sessions" == 0 ]]; then
        account_display_field 'Máximo de sesiones' 'ilimitado'
      else
        account_display_field 'Máximo de sesiones' "$max_sessions"
      fi
      account_display_field 'Firewall local' 'reglas TCP administradas habilitadas'

      account_display_section 'CONEXIONES RÁPIDAS'
      account_display_compact 'SSH' "$public_ip:22@$username:$secret"
      account_display_compact 'SSH alternativo' "$public_ip:299@$username:$secret"
      account_display_compact 'SSH + SSL' "$public_ip:443@$username:$secret"
      account_display_compact 'SSH + SSL alt.' "$public_ip:4443@$username:$secret"
      account_display_compact 'WebSocket 25' "$public_ip:25@$username:$secret"
      account_display_compact 'WebSocket 2082' "$public_ip:2082@$username:$secret"
      account_display_compact 'WebSocket 2086' "$public_ip:2086@$username:$secret"
      account_display_compact 'WebSocket 10080' "$public_ip:10080@$username:$secret"
      ;;
    vless)
      account_display_section 'VLESS TLS WEBSOCKET'
      printf 'vless://%s@%s:443?encryption=none&security=tls&sni=%s&allowInsecure=1&type=ws&host=%s&path=%%2Fvless#%s-VLESS-WS\n' "$secret" "$host" "$host" "$host" "$username"
      account_display_section 'VLESS TLS XHTTP'
      printf 'vless://%s@%s:443?encryption=none&security=tls&sni=%s&allowInsecure=1&type=xhttp&host=%s&path=%%2Fxhttp&mode=auto#%s-VLESS-XHTTP\n' "$secret" "$host" "$host" "$host" "$username"
      account_display_section 'VLESS TLS HTTPUPGRADE'
      printf 'vless://%s@%s:443?encryption=none&security=tls&sni=%s&allowInsecure=1&type=httpupgrade&host=%s&path=%%2Fhttpupgrade#%s-VLESS-HUP\n' "$secret" "$host" "$host" "$host" "$username"
      account_display_section 'VLESS TLS GRPC'
      printf 'vless://%s@%s:443?encryption=none&security=tls&sni=%s&allowInsecure=1&type=grpc&serviceName=grpc-svc&alpn=h2#%s-VLESS-GRPC\n' "$secret" "$host" "$host" "$username"
      account_display_section 'VLESS SIN TLS WEBSOCKET'
      printf 'vless://%s@%s:80?encryption=none&security=none&type=ws&host=%s&path=%%2Fvless#%s-VLESS-NTLS\n' "$secret" "$public_ip" "$host" "$username"
      ;;
    vmess)
      account_display_section 'VMESS TLS WEBSOCKET'
      account_vmess_link "$username-VMESS-WS" "$host" "$secret" ws /vmess
      printf '\n'
      account_display_section 'VMESS TLS GRPC'
      account_vmess_link "$username-VMESS-GRPC" "$host" "$secret" grpc '' vmess-grpc-svc
      printf '\n'
      ;;
    trojan)
      account_display_section 'TROJAN TLS WEBSOCKET'
      printf 'trojan://%s@%s:443?security=tls&sni=%s&allowInsecure=1&type=ws&host=%s&path=%%2Ftrojan#%s-TROJAN-WS\n' "$encoded" "$host" "$host" "$host" "$username"
      ;;
    hysteria)
      obfs="$(jq -r '.inbounds[]? | select(.tag=="hy1-inbound") | .obfs // empty' /etc/hysteria1/config.json 2>/dev/null | head -n1)"
      account_display_field 'Auth' "$secret"
      account_display_field 'Obfs' "${obfs:-no-configurado}"
      account_display_field 'Puerto principal' '36712/UDP'
      account_display_field 'Rango NAT' '20000-50000/UDP'
      ;;
    hysteria2)
      obfs="$(awk '/^[[:space:]]*password:/ {gsub(/^[[:space:]]*password:[[:space:]]*|[\"\047]/,""); print; exit}' /etc/hysteria2/config.yaml 2>/dev/null)"
      account_display_field 'Token' "$secret"
      account_display_field 'Puerto' '36713/UDP'
      account_display_section 'ENLACE HYSTERIA 2'
      printf 'hysteria2://%s@%s:36713?insecure=1&sni=%s&obfs=salamander&obfs-password=%s#%s-HY2\n' \
        "$encoded" "$host" "$host" "$(account_uri_encode "${obfs:-}")" "$username"
      ;;
    zivpn)
      obfs="$(jq -r '.obfs // .obfuscation // "zivpn"' /etc/zivpn/config.json 2>/dev/null || printf zivpn)"
      account_display_field 'Contraseña' "$secret"
      account_display_field 'Obfs' "$obfs"
      account_display_field 'Puerto interno' '5667/UDP'
      account_display_field 'Rango público' '6000-19999/UDP'
      ;;
  esac

  printf '\n%sImportante:%s en Oracle Cloud también debes permitir estos puertos en la Security List o NSG de la VCN.\n' \
    "$ACCOUNT_YELLOW" "$ACCOUNT_RESET"
}

# --- Monitor moderno (ACC-H7 / MON-M-06) -----------------------------------
# Mismas fuentes y ventana que el monitor heredado (online_users() en
# legacy/install-all.sh), mismo estilo de tabla (USUARIO | EN LÍNEA |
# MÁXIMO + totales): SSH por `sshd: usuario@` en ps; Xray por el log de
# acceso (últimos 15 min, una línea es una conexión vista, no una sesión
# garantizada); Hysteria2 por su API de tráfico (/online). Donde el
# protocolo no expone sesiones en vivo se dice así, sin inventar números.
# Solo lectura: el monitor nunca toca configuración ni reinicia servicios.
# Las marcas SOBRE LÍMITE las escriben los detectores cada minuto
# (xray-over-limit.tsv, hysteria2-over-limit.tsv); SSH se compara en vivo.

account_ssh_count_online() {
  # Una conexión SSH autenticada = un proceso sshd (OpenSSH < 9.8) o
  # sshd-session (>= 9.8, Ubuntu 26.04) que corre con el UID del usuario.
  # Antes se buscaba "sshd: usuario@" en el título, que no aparece en las
  # conexiones de las apps VPN (solo reenvío de puertos, sin sesión) ni en
  # sshd-session: el monitor mostraba 0 conectados.
  ps -o comm= -u "$1" 2>/dev/null | grep -cxE 'sshd|sshd-session' || true
}

account_ssh_limit_get() {
  local u="$1" v="" limits="${NEXORA_TUNNEL_LIMITS_DIR:-/etc/nexora-tunnel}/ssh-limits.tsv"
  if [[ -f "$limits" ]]; then
    v="$(awk -F '\t' -v user="$u" '$1 == user {print $2; exit}' "$limits" 2>/dev/null || true)"
  fi
  if [[ -z "$v" && -f /etc/nexora-tunnel/deekayvpn/ssh_limits.txt ]]; then
    v="$(awk -v user="$u" '$1 == user {print $2; exit}' /etc/nexora-tunnel/deekayvpn/ssh_limits.txt 2>/dev/null || true)"
  fi
  printf '%s' "$v"
}

account_monitor_section() {
  printf '\n%s── %s ─────────────────────────────────────────────────────%s\n' \
    "$ACCOUNT_CYAN" "$1" "$ACCOUNT_RESET"
}

account_monitor_ssh() {
  local registry="${NEXORA_TUNNEL_PANEL_SSH_REGISTRY:-/etc/nexora-tunnel/deekayvpn/ssh_accounts.txt}"
  local u online max total_online=0 total_max=0 has_unlimited=0
  account_monitor_section 'SSH — SOLO CUENTAS DEL PANEL'
  printf '  %-20s %-9s %s\n' USUARIO 'EN LÍNEA' MÁXIMO
  printf '  ------------------------------------------------\n'
  if [[ -s "$registry" ]]; then
    while IFS= read -r u; do
      [[ -n "$u" ]] || continue
      online="$(account_ssh_count_online "$u")"
      max="$(account_ssh_limit_get "$u")"
      if [[ -z "$max" ]]; then max='sin límite'; has_unlimited=1; else total_max=$((total_max + max)); fi
      total_online=$((total_online + online))
      if (( online > 0 )); then
        if [[ "$max" != 'sin límite' ]] && (( online > max )); then
          printf '  %-20s %-9s %s %s\n' "$u" "$online" "$max" '(Multi-Login)'
        elif [[ "$max" != 'sin límite' ]] && (( online == max )); then
          printf '  %-20s %-9s %s %s\n' "$u" "$online" "$max" '(al límite)'
        else
          printf '  %-20s %-9s %s\n' "$u" "$online" "$max"
        fi
      fi
    done < <(grep -v '^[[:space:]]*$' "$registry" 2>/dev/null | sort -u)
  else
    printf '  (sin cuentas SSH registradas en el panel)\n'
  fi
  printf '  ------------------------------------------------\n'
  printf '  Total conectados: %s\n' "$total_online"
  printf '  Máximo total: %s (suma de los máximos por cuenta)\n' "$total_max"
  (( has_unlimited == 1 )) && printf '  Nota: hay cuentas sin límite; no se cuentan en el máximo total.\n'
}

# Conexiones Xray vistas en los últimos 15 min: usuario<TAB>conexiones.
account_xray_recent_counts() {
  local access="${NEXORA_TUNNEL_XRAY_ACCESS_LOG:-/var/log/xray/access.log}" cutoff
  [[ -f "$access" ]] || return 1
  cutoff="$(date -d '15 minutes ago' '+%Y-%m-%dT%H:%M:%S' 2>/dev/null || date '+%Y-%m-%dT%H:%M:%S')"
  tail -n 20000 "$access" 2>/dev/null | awk -v cutoff="$cutoff" '
    $1 >= cutoff && /accepted/ {
      email=""
      for (i=NF; i>=1; i--) { if ($i ~ /^\[.*\]$/) { email=$i; break } }
      if (email != "") { gsub(/[\[\]]/, "", email); count[email]++ }
    }
    END { for (e in count) print e "\t" count[e] }
  ' | sort
}

account_monitor_xray() {
  local access="${NEXORA_TUNNEL_XRAY_ACCESS_LOG:-/var/log/xray/access.log}"
  local flags="${NEXORA_TUNNEL_XRAY_OVER_LIMIT:-${NEXORA_TUNNEL_LIMITS_DIR:-/etc/nexora-tunnel}/xray-over-limit.tsv}"
  local user count max total=0
  account_monitor_section 'XRAY (VLESS / VMESS / TROJAN) — VISTOS RECIENTEMENTE, ÚLTIMOS 15 MIN'
  if [[ ! -f "$access" ]]; then
    printf '  Log de acceso de Xray no encontrado.\n'
    printf '  (se activa al instalar/reinstalar el módulo xray: log.access en /var/log/xray/access.log)\n'
    return 0
  fi
  printf '  %-20s %-9s %s\n' USUARIO 'EN LÍNEA' MÁXIMO
  printf '  ------------------------------------------------\n'
  while IFS=$'\t' read -r user count; do
    [[ -n "$user" ]] || continue
    max="$(account_protocol_limit_get xray "$user")"
    total=$((total + count))
    if (( count > max )); then
      printf '  %-20s %-9s %s %s\n' "$user" "$count" "$max" '(SOBRE LÍMITE)'
    elif (( count == max )); then
      printf '  %-20s %-9s %s %s\n' "$user" "$count" "$max" '(al límite)'
    else
      printf '  %-20s %-9s %s\n' "$user" "$count" "$max"
    fi
  done < <(account_xray_recent_counts)
  printf '  ------------------------------------------------\n'
  printf '  Total conexiones vistas: %s\n' "$total"
  printf '  (fuente: %s; una línea es una conexión vista, no una sesión garantizada)\n' "$access"
  if [[ -s "$flags" ]]; then
    printf '  Sobre el límite según el detector (cada minuto):\n'
    awk -F '\t' '{printf "  %s — %s conexiones (máx %s), %s\n", $1, $2, $3, $4}' "$flags"
  fi
  printf '  Límite Xray: detección; sin desconexión automática. Manual: nexora-tunnel-account suspend/delete.\n'
}

# Cuentas registradas/vigentes de una DB de 3 campos (sin sesiones en vivo).
account_userdb_counts() {
  local file="$1" total=0 active=0 today
  if [[ -f "$file" ]]; then
    total="$(wc -l < "$file" 2>/dev/null | tr -d ' ' || printf 0)"
    today="$(date +%Y-%m-%d)"
    active="$(awk -v d="$today" 'NF >= 3 && $3 >= d {c++} END {print c+0}' "$file" 2>/dev/null || printf 0)"
  fi
  printf '%s %s' "$total" "$active"
}

account_service_state() {
  if command -v systemctl >/dev/null 2>&1 && systemctl is-active --quiet "$1" 2>/dev/null; then
    printf '%s' activo
  else
    printf '%s' inactivo
  fi
}

account_monitor_hysteria() {
  local users="${NEXORA_TUNNEL_HYSTERIA1_USERS:-/etc/hysteria1/users.txt}" total active
  account_monitor_section 'HYSTERIA v1'
  read -r total active <<< "$(account_userdb_counts "$users")"
  printf '  Servicio: %s | Cuentas registradas: %s (vigentes: %s)\n' \
    "$(account_service_state nexora-tunnel-hysteria)" "$total" "$active"
  printf '  Sesiones en vivo: no se monitorea (Hysteria v1 no expone sesiones por usuario).\n'
  printf '  Límite: registrado en hysteria-limits.tsv; sin fuente en vivo, no se aplica ni se detecta.\n'
}

# Sesiones Hysteria2 en vivo desde la API de tráfico: usuario<TAB>conexiones.
account_hysteria2_online_counts() {
  local api="${NEXORA_TUNNEL_HYSTERIA2_TRAFFIC_API:-http://127.0.0.1:10294}"
  local secrets_file="${NEXORA_TUNNEL_SECRETS_FILE:-/etc/nexora-tunnel/secrets.env}" secret online
  secret="$(awk -F= '$1 == "NEXORA_TUNNEL_HYSTERIA2_TRAFFIC_SECRET" {gsub(/[\047\042]/, "", $2); print $2; exit}' "$secrets_file" 2>/dev/null || true)"
  [[ -n "$secret" ]] || return 1
  # INF-L2: el secreto nunca va en argv: se entrega a curl por stdin.
  online="$(printf 'header = "Authorization: %s"\n' "$secret" \
    | curl -fsS --config - --max-time 5 "$api/online" 2>/dev/null)" || return 1
  printf '%s' "$online" | jq -r 'to_entries[] | "\(.key)\t\(.value)"' 2>/dev/null | sort
}

account_monitor_hysteria2() {
  local users="${NEXORA_TUNNEL_HYSTERIA2_USERS:-/etc/hysteria2/users.txt}" total active
  local flags="${NEXORA_TUNNEL_HYSTERIA2_OVER_LIMIT:-${NEXORA_TUNNEL_LIMITS_DIR:-/etc/nexora-tunnel}/hysteria2-over-limit.tsv}"
  local user count max total_online=0
  account_monitor_section 'HYSTERIA 2 — EN VIVO (API DE TRÁFICO)'
  read -r total active <<< "$(account_userdb_counts "$users")"
  printf '  Servicio: %s | Cuentas registradas: %s (vigentes: %s)\n' \
    "$(account_service_state hysteria2)" "$total" "$active"
  local online_tmp
  online_tmp="$(mktemp /tmp/nexora-tunnel-hy2-online.XXXXXX)"
  if ! account_hysteria2_online_counts > "$online_tmp" 2>/dev/null; then
    printf '  Sesiones en vivo: API de tráfico no disponible.\n'
    printf '  (requiere reinstalar el módulo hysteria2 con trafficStats; en instalaciones anteriores no existe)\n'
    rm -f "$online_tmp"
    return 0
  fi
  printf '  %-20s %-9s %s\n' USUARIO 'EN LÍNEA' MÁXIMO
  printf '  ------------------------------------------------\n'
  while IFS=$'\t' read -r user count; do
    [[ -n "$user" ]] || continue
    max="$(account_protocol_limit_get hysteria2 "$user")"
    total_online=$((total_online + count))
    if (( count > max )); then
      printf '  %-20s %-9s %s %s\n' "$user" "$count" "$max" '(SOBRE LÍMITE)'
    elif (( count == max )); then
      printf '  %-20s %-9s %s %s\n' "$user" "$count" "$max" '(al límite)'
    else
      printf '  %-20s %-9s %s\n' "$user" "$count" "$max"
    fi
  done < "$online_tmp"
  rm -f "$online_tmp"
  printf '  ------------------------------------------------\n'
  printf '  Total conexiones: %s\n' "$total_online"
  if [[ -s "$flags" ]]; then
    printf '  Sobre el límite según el detector (cada minuto):\n'
    awk -F '\t' '{printf "  %s — %s conexiones (máx %s), %s\n", $1, $2, $3, $4}' "$flags"
  fi
  printf '  Límite Hysteria2: detección; desconexión manual: nexora-tunnel-account kick hysteria2 <usuario>.\n'
}

account_monitor_zivpn() {
  local users="${NEXORA_TUNNEL_ZIVPN_USERS:-/etc/zivpn/users.txt}" total active
  account_monitor_section 'ZIVPN'
  read -r total active <<< "$(account_userdb_counts "$users")"
  printf '  Servicio: %s | Cuentas registradas: %s (vigentes: %s)\n' \
    "$(account_service_state zivpn)" "$total" "$active"
  printf '  Sesiones en vivo: no se monitorea (ZiVPN no expone sesiones por usuario).\n'
  printf '  Límite: registrado en zivpn-limits.tsv; sin fuente en vivo, no se aplica ni se detecta.\n'
}

account_monitor_slowdns() {
  account_monitor_section 'SLOWDNS'
  printf '  Servicio: %s\n' "$(account_service_state server-sldns)"
  printf '  Sesiones en vivo: no se monitorea (SlowDNS no expone sesiones por cliente).\n'
  printf '  (SlowDNS tuneliza hacia SSH: sus usuarios aparecen como sesiones SSH arriba.)\n'
}

account_monitor_udp_custom() {
  account_monitor_section 'UDP CUSTOM'
  printf '  Servicio: %s\n' "$(account_service_state udp-custom)"
  printf '  Sesiones en vivo: no se monitorea (UDP Custom no expone sesiones por cliente).\n'
}

account_monitor_slipstream() {
  account_monitor_section 'SLIPSTREAM'
  printf '  Servicio: %s | DNSdist: %s\n' \
    "$(account_service_state slipstream)" "$(account_service_state dnsdist)"
  printf '  Sesiones en vivo: no se monitorea (SlipStream no tiene cuentas por usuario; el túnel DNS es compartido).\n'
}

account_monitor_table() {
  printf '\n%sMONITOR DE SESIONES ACTIVAS%s\n' "$ACCOUNT_CYAN" "$ACCOUNT_RESET"
  account_monitor_ssh
  account_monitor_xray
  account_monitor_hysteria
  account_monitor_hysteria2
  account_monitor_zivpn
  account_monitor_slowdns
  account_monitor_udp_custom
  account_monitor_slipstream
  printf '\nLímites: nexora-tunnel-account limits — Sobre-límite: nexora-tunnel-account suspend/delete (Xray) o kick (Hysteria2).\n'
}

# Tabla de límites por protocolo (nexora-tunnel-account limits).
account_limits_table() {
  local store file user max
  printf '%-12s %-32s %-8s %s\n' PROTOCOLO USUARIO MÁXIMO APLICACIÓN
  for store in ssh xray hysteria hysteria2 zivpn; do
    file="$(account_limits_file "$store")"
    [[ -f "$file" ]] || continue
    while IFS=$'\t' read -r user max; do
      [[ -n "$user" && "$user" != \#* ]] || continue
      printf '%-12s %-32s %-8s %s\n' "$store" "$user" "$max" "$(account_limit_enforcement_note "$store")"
    done < "$file"
  done
  for flags in xray hysteria2; do
    file="${NEXORA_TUNNEL_LIMITS_DIR:-/etc/nexora-tunnel}/$flags-over-limit.tsv"
    if [[ -s "$file" ]]; then
      printf '\nSobre el límite (%s, detector cada minuto):\n' "$flags"
      awk -F '\t' '{printf "  %s — %s en línea (máx %s), %s\n", $1, $2, $3, $4}' "$file"
    fi
  done
}
