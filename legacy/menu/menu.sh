#!/bin/bash
# nexora-tunnel-version: 1.2.0

# Detecta si el certificado activo es real (Let's Encrypt) o autofirmado
if [ -f /etc/xray/cert_type ] && grep -q "letsencrypt" /etc/xray/cert_type; then
    XRAY_INSECURE="0"
else
    XRAY_INSECURE="1"
fi
if [ "$XRAY_INSECURE" = "1" ]; then
    INSECURE_PARAM="&allowInsecure=1"
else
    INSECURE_PARAM=""
fi

# Modern Color Palette
RED='\033[1;31m'
YELLOW='\033[1;33m'
BLUE='\033[1;34m'
WHITE='\033[1;37m'
NC='\033[1;37m' # Blanco en negrita: texto principal más legible (no el verde del terminal)
BOLD='\033[1;37m'
GRAY='\033[0;90m'

DOMAIN=$(cat /etc/nexora-tunnel/deekayvpn/domain.txt 2>/dev/null || curl -4 -s --max-time 2 https://ipv4.icanhazip.com)
SLIPSTREAM_DOMAIN=$(cat /etc/nexora-tunnel/deekayvpn/slipstream_domain.txt 2>/dev/null || echo "No configurado")

HYST_CONFIG="/etc/hysteria1/config.json"
HYST_USER_DB="/etc/hysteria1/users.txt"
touch "$HYST_USER_DB" 2>/dev/null || true

HYST2_CONFIG="/etc/hysteria2/config.json"
HYST2_USER_DB="/etc/hysteria2/users.txt"
HYST2_PORT="${HYST2_PORT:-36713}"
touch "$HYST2_USER_DB" 2>/dev/null || true
TUIC_CONFIG="/etc/tuic/config.json"
TUIC_USER_DB="/etc/tuic/users.txt"
TUIC_PORT="${TUIC_PORT:-443}"
touch "$TUIC_USER_DB" 2>/dev/null || true
ZIVPN_CONFIG="/etc/zivpn/config.json"
ZIVPN_USER_DB="/etc/zivpn/users.txt"
MTPROTO_SECRET_FILE="/etc/mtproto/secret.txt"
MTPROTO_PORT="8444"
NAIVE_USER_DB="/etc/naiveproxy/users.txt"
NAIVE_CONFIG="/etc/naiveproxy/Caddyfile"
NAIVE_PROBE_FILE="/etc/naiveproxy/probe.txt"
NAIVE_PORT="8445"
SNELL_CONFIG="/etc/snell/snell-server.conf"
SNELL_PORT="8446"
BROOK_USER_DB="/etc/brook/users.txt"
BROOK_PORT="9999"
touch "$NAIVE_USER_DB" 2>/dev/null || true
touch "$BROOK_USER_DB" 2>/dev/null || true
WG_USER_DB="/etc/wireguard/peers.txt"
WG_CLIENTS_DIR="/etc/wireguard/clients"
WG_KEYS_DIR="/etc/wireguard/keys"
touch "$WG_USER_DB" 2>/dev/null || true
OVPN_USER_DB="/etc/openvpn/users.txt"
OVPN_CLIENTS_DIR="/etc/openvpn/clients"
touch "$OVPN_USER_DB" 2>/dev/null || true
IKEV2_USER_DB="/etc/ipsec.d/users.txt"
touch "$IKEV2_USER_DB" 2>/dev/null || true
OCSERV_USER_DB="/etc/ocserv/users.txt"
touch "$OCSERV_USER_DB" 2>/dev/null || true
SSH_LIMIT_DB="/etc/nexora-tunnel/deekayvpn/ssh_limits.txt"
mkdir -p /etc/nexora-tunnel/deekayvpn 2>/dev/null || true
touch "$SSH_LIMIT_DB" 2>/dev/null || true

# --- Utility Functions ---
# --- Panel helpers (Worker A: auditoria Nexora Tunnel) ---
valid_username() { [[ "$1" =~ ^[A-Za-z][A-Za-z0-9_.-]{2,31}$ ]]; }
valid_days() { [[ "$1" =~ ^[0-9]+$ ]] && (( $1 > 0 )); }
valid_domain() { [[ "$1" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]] && [[ "$1" != *..* ]]; }

# --- Resumen de cuenta creada (formato aprobado por Pedro) ---
fmt_exp_us() { date -d "$1" +%m/%d/%Y 2>/dev/null || printf '%s' "$1"; }
limit_text_en() {
  case "${1:-}" in
    ""|0) echo "Unlimited" ;;
    1) echo "1 device" ;;
    *) echo "$1 devices" ;;
  esac
}
# account_ready <usuario> <etiqueta-credencial> <credencial> <expira> <limite> [protocolo]
account_ready() {
  local _ip; _ip=$(server_ip 2>/dev/null || true)
  echo -e "\n🔐 ${BOLD}Your account is ready${NC}"
  [[ -n "${6:-}" ]] && echo -e "🧩 ${BOLD}Protocol:${NC} $6"
  echo -e "👤 ${BOLD}Username:${NC} $1"
  [[ -n "${3:-}" ]] && echo -e "🔑 ${BOLD}$2:${NC} $3"
  echo -e "📅 ${BOLD}Expires:${NC} $(fmt_exp_us "$4")"
  echo -e "📱 ${BOLD}Limit:${NC} $(limit_text_en "${5:-}")"
  echo -e "🌐 ${BOLD}Server:${NC} ${DOMAIN}"
  [[ -n "$_ip" ]] && echo -e "🖥️ ${BOLD}IP:${NC} $_ip"
}
# Resumen SSH completo (WS/SSL/Squid/BadVPN + SlowDNS + payload)
ssh_account_summary() {
  local _ns _pub
  account_ready "$1" "Password" "$2" "$3" "$4" "SSH"
  echo -e "${BOLD}Ports:${NC}"
  echo -e "• WS: 80, 8080, 8880"
  echo -e "• SSL: 443"
  echo -e "• Squid: 3128, 8000"
  echo -e "• BadVPN: 7300"
  _ns=$(cat /etc/nexora-tunnel/deekayvpn/slowdns_ns.txt 2>/dev/null || true)
  _pub=$(cat /etc/slowdns/server.pub 2>/dev/null || true)
  if [[ -n "$_ns" || -n "$_pub" ]]; then
    echo -e "🐌 ${BOLD}SlowDNS:${NC}"
    [[ -n "$_ns" ]] && echo -e "• Nameserver: $_ns"
    [[ -n "$_pub" ]] && echo -e "• DNS Key: $_pub"
  fi
  echo -e "📦 ${BOLD}Payload:${NC}"
  echo -e "GET / HTTP/1.1[crlf]Host: ${DOMAIN}[crlf]Connection: Upgrade[crlf]Upgrade: websocket[crlf][crlf]"
}
SSH_LIMIT_TSV="/etc/nexora-tunnel/ssh-limits.tsv"
SSH_REGISTRY="/etc/nexora-tunnel/deekayvpn/ssh_accounts.txt"
is_protected_user() {
  local u="$1"
  [[ "$u" == "root" || "$u" == "ubuntu" ]] && return 0
  [[ -n "${SUDO_USER:-}" && "$u" == "$SUDO_USER" ]] && return 0
  [[ -n "${USER:-}" && "$u" == "$USER" ]] && return 0
  [[ "$u" == "$(whoami 2>/dev/null)" ]] && return 0
  return 1
}
ssh_limit_get() {
  local u="$1" v=""
  if [[ -f "$SSH_LIMIT_TSV" ]]; then
    v=$(awk -F'\t' -v u="$u" '$1==u{print $2; exit}' "$SSH_LIMIT_TSV" 2>/dev/null || true)
  fi
  if [[ -z "$v" && -f "$SSH_LIMIT_DB" ]]; then
    v=$(awk -v u="$u" '$1==u{print $2; exit}' "$SSH_LIMIT_DB" 2>/dev/null || true)
  fi
  printf '%s' "$v"
}
ssh_limit_set() {
  local u="$1" limit="$2" tmp=""
  if ! [[ "$limit" =~ ^[0-9]+$ ]] || (( limit <= 0 )); then ssh_limit_del "$u"; return 0; fi
  mkdir -p /etc/nexora-tunnel /etc/nexora-tunnel/deekayvpn 2>/dev/null || true
  tmp=$(mktemp /tmp/ssh-limits.XXXXXX) || return 1
  if [[ -f "$SSH_LIMIT_TSV" ]]; then
    awk -F'\t' -v u="$u" '$1!=u' "$SSH_LIMIT_TSV" > "$tmp" 2>/dev/null || true
  else
    : > "$tmp"
  fi
  printf '%s\t%s\n' "$u" "$limit" >> "$tmp"
  mv "$tmp" "$SSH_LIMIT_TSV" 2>/dev/null || { rm -f "$tmp"; return 1; }
  chmod 600 "$SSH_LIMIT_TSV" 2>/dev/null || true
  tmp=$(mktemp /tmp/ssh_limits.XXXXXX) || return 1
  if [[ -f "$SSH_LIMIT_DB" ]]; then
    awk -v u="$u" '$1!=u' "$SSH_LIMIT_DB" > "$tmp" 2>/dev/null || true
  else
    : > "$tmp"
  fi
  printf '%s %s\n' "$u" "$limit" >> "$tmp"
  mv "$tmp" "$SSH_LIMIT_DB" 2>/dev/null || { rm -f "$tmp"; return 1; }
  chmod 600 "$SSH_LIMIT_DB" 2>/dev/null || true
  return 0
}
ssh_limit_del() {
  local u="$1" tmp=""
  if [[ -f "$SSH_LIMIT_TSV" ]]; then
    tmp=$(mktemp /tmp/ssh-limits.XXXXXX) || return 1
    awk -F'\t' -v u="$u" '$1!=u' "$SSH_LIMIT_TSV" > "$tmp" 2>/dev/null || true
    mv "$tmp" "$SSH_LIMIT_TSV" 2>/dev/null || rm -f "$tmp"
  fi
  if [[ -f "$SSH_LIMIT_DB" ]]; then
    tmp=$(mktemp /tmp/ssh_limits.XXXXXX) || return 1
    awk -v u="$u" '$1!=u' "$SSH_LIMIT_DB" > "$tmp" 2>/dev/null || true
    mv "$tmp" "$SSH_LIMIT_DB" 2>/dev/null || rm -f "$tmp"
  fi
  return 0
}
ssh_registry_add() {
  local u="$1"
  mkdir -p /etc/nexora-tunnel/deekayvpn 2>/dev/null || true
  touch "$SSH_REGISTRY" 2>/dev/null || return 1
  chmod 600 "$SSH_REGISTRY" 2>/dev/null || true
  grep -qxF -- "$u" "$SSH_REGISTRY" 2>/dev/null || printf '%s\n' "$u" >> "$SSH_REGISTRY"
  return 0
}
ssh_registry_del() {
  local u="$1" tmp=""
  [[ -f "$SSH_REGISTRY" ]] || return 0
  tmp=$(mktemp /tmp/ssh_accounts.XXXXXX) || return 1
  grep -vxF -- "$u" "$SSH_REGISTRY" > "$tmp" 2>/dev/null || true
  mv "$tmp" "$SSH_REGISTRY" 2>/dev/null || rm -f "$tmp"
  chmod 600 "$SSH_REGISTRY" 2>/dev/null || true
  return 0
}
ssh_count_online() {
  # Una conexión SSH autenticada = un proceso sshd (OpenSSH < 9.8) o
  # sshd-session (>= 9.8, Ubuntu 26.04) que corre con el UID del usuario.
  # Antes se buscaba "sshd: usuario@" en el título, que no aparece en las
  # conexiones de las apps VPN (solo reenvío de puertos, sin sesión) ni en
  # sshd-session: el monitor mostraba 0 conectados.
  ps -o comm= -u "$1" 2>/dev/null | grep -cxE 'sshd|sshd-session' || true
}

# --- Límites por protocolo (ACC-H7) ---
# Almacén canónico: un TSV por protocolo en /etc/nexora-tunnel/, modo 600,
# formato `usuario<TAB>máximo` (0 o ausente = sin límite). SSH conserva
# ssh-limits.tsv. Trojan vive en la configuración Xray (inbound
# "trojan-ws" en /etc/xray/config.json, registro /etc/xray/trojan.txt):
# comparte xray-limits.tsv y su detección. Crear agrega la fila con el
# máximo por defecto 1; eliminar la quita.
XRAY_LIMIT_TSV="/etc/nexora-tunnel/xray-limits.tsv"
HYST_LIMIT_TSV="/etc/nexora-tunnel/hysteria-limits.tsv"
HYST2_LIMIT_TSV="/etc/nexora-tunnel/hysteria2-limits.tsv"
ZIVPN_LIMIT_TSV="/etc/nexora-tunnel/zivpn-limits.tsv"
TUIC_LIMIT_TSV="/etc/nexora-tunnel/tuic-limits.tsv"
NEXORA_TUNNEL_LIMITS_LOCK="/run/lock/nexora-tunnel-limits.lock"

proto_limit_get() {
  local tsv="$1" u="$2" v=""
  [[ -f "$tsv" ]] || { printf '%s' ""; return 0; }
  v=$(awk -F'\t' -v u="$u" '$1==u{print $2; exit}' "$tsv" 2>/dev/null || true)
  printf '%s' "$v"
}
proto_limit_set() {
  local tsv="$1" u="$2" limit="$3" tmp="" _rc=0
  if ! [[ "$limit" =~ ^[0-9]+$ ]] || (( limit <= 0 )); then proto_limit_del "$tsv" "$u"; return 0; fi
  mkdir -p "$(dirname "$tsv")" 2>/dev/null || true
  tmp=$(mktemp "${tsv}.XXXXXX") || return 1
  (
    flock -w 10 9 || exit 1
    if [[ -f "$tsv" ]]; then
      awk -F'\t' -v u="$u" '$1!=u' "$tsv" > "$tmp" 2>/dev/null || true
    else
      : > "$tmp"
    fi
    printf '%s\t%s\n' "$u" "$limit" >> "$tmp"
    mv "$tmp" "$tsv" 2>/dev/null || { rm -f "$tmp"; exit 1; }
    chmod 600 "$tsv" 2>/dev/null || true
  ) 9>"$NEXORA_TUNNEL_LIMITS_LOCK"
  _rc=$?
  rm -f "$tmp" 2>/dev/null || true
  return "$_rc"
}
proto_limit_del() {
  local tsv="$1" u="$2" tmp="" _rc=0
  [[ -f "$tsv" ]] || return 0
  tmp=$(mktemp "${tsv}.XXXXXX") || return 1
  (
    flock -w 10 9 || exit 1
    awk -F'\t' -v u="$u" '$1!=u' "$tsv" > "$tmp" 2>/dev/null || true
    mv "$tmp" "$tsv" 2>/dev/null || rm -f "$tmp"
  ) 9>"$NEXORA_TUNNEL_LIMITS_LOCK"
  _rc=$?
  rm -f "$tmp" 2>/dev/null || true
  return "$_rc"
}
xray_limit_get() { proto_limit_get "$XRAY_LIMIT_TSV" "$1"; }
xray_limit_set() { proto_limit_set "$XRAY_LIMIT_TSV" "$1" "$2"; }
xray_limit_del() { proto_limit_del "$XRAY_LIMIT_TSV" "$1"; }
hysteria_limit_get() { proto_limit_get "$HYST_LIMIT_TSV" "$1"; }
hysteria_limit_set() { proto_limit_set "$HYST_LIMIT_TSV" "$1" "$2"; }
hysteria_limit_del() { proto_limit_del "$HYST_LIMIT_TSV" "$1"; }
hysteria2_limit_get() { proto_limit_get "$HYST2_LIMIT_TSV" "$1"; }
hysteria2_limit_set() { proto_limit_set "$HYST2_LIMIT_TSV" "$1" "$2"; }
hysteria2_limit_del() { proto_limit_del "$HYST2_LIMIT_TSV" "$1"; }
zivpn_limit_get() { proto_limit_get "$ZIVPN_LIMIT_TSV" "$1"; }
zivpn_limit_set() { proto_limit_set "$ZIVPN_LIMIT_TSV" "$1" "$2"; }
zivpn_limit_del() { proto_limit_del "$ZIVPN_LIMIT_TSV" "$1"; }
WG_LIMIT_TSV="/etc/nexora-tunnel/wireguard-limits.tsv"
OVPN_LIMIT_TSV="/etc/nexora-tunnel/openvpn-limits.tsv"
IKEV2_LIMIT_TSV="/etc/nexora-tunnel/ikev2-limits.tsv"
OCSERV_LIMIT_TSV="/etc/nexora-tunnel/openconnect-limits.tsv"
wireguard_limit_get() { proto_limit_get "$WG_LIMIT_TSV" "$1"; }
wireguard_limit_set() { proto_limit_set "$WG_LIMIT_TSV" "$1" "$2"; }
wireguard_limit_del() { proto_limit_del "$WG_LIMIT_TSV" "$1"; }
openvpn_limit_get() { proto_limit_get "$OVPN_LIMIT_TSV" "$1"; }
openvpn_limit_set() { proto_limit_set "$OVPN_LIMIT_TSV" "$1" "$2"; }
openvpn_limit_del() { proto_limit_del "$OVPN_LIMIT_TSV" "$1"; }
ikev2_limit_get() { proto_limit_get "$IKEV2_LIMIT_TSV" "$1"; }
ikev2_limit_set() { proto_limit_set "$IKEV2_LIMIT_TSV" "$1" "$2"; }
ikev2_limit_del() { proto_limit_del "$IKEV2_LIMIT_TSV" "$1"; }
openconnect_limit_get() { proto_limit_get "$OCSERV_LIMIT_TSV" "$1"; }
openconnect_limit_set() { proto_limit_set "$OCSERV_LIMIT_TSV" "$1" "$2"; }
openconnect_limit_del() { proto_limit_del "$OCSERV_LIMIT_TSV" "$1"; }
tuic_limit_get() { proto_limit_get "$TUIC_LIMIT_TSV" "$1"; }
tuic_limit_set() { proto_limit_set "$TUIC_LIMIT_TSV" "$1" "$2"; }
tuic_limit_del() { proto_limit_del "$TUIC_LIMIT_TSV" "$1"; }

# --- Bloqueo por archivo de configuración (ACC-H2) ---
# El bloqueo se toma con nexora_tunnel_lock_acquire y se libera SIEMPRE al
# salir de la función que lo tomó, mediante una trampa RETURN puesta por
# esa función justo después de adquirirlo. Nunca se anida un bloqueo del
# mismo archivo; el bloqueo de límites es un archivo distinto.
nexora_tunnel_lock_acquire() {
  local lock="$1"
  [[ -z "${NEXORA_TUNNEL_LOCK_FD:-}" ]] || return 1
  exec {NEXORA_TUNNEL_LOCK_FD}>"$lock" 2>/dev/null || return 1
  flock -w 30 "$NEXORA_TUNNEL_LOCK_FD" 2>/dev/null || {
    exec {NEXORA_TUNNEL_LOCK_FD}>&- 2>/dev/null || true
    unset NEXORA_TUNNEL_LOCK_FD
    return 1
  }
  return 0
}
nexora_tunnel_lock_release() {
  [[ -n "${NEXORA_TUNNEL_LOCK_FD:-}" ]] || return 0
  exec {NEXORA_TUNNEL_LOCK_FD}>&- 2>/dev/null || true
  unset NEXORA_TUNNEL_LOCK_FD
  return 0
}

# --- Escrituras atómicas de configuración (ACC-H2) ---
# Patrón: mktemp en el MISMO directorio que el destino + validación +
# mv atómico (mismo sistema de archivos). La versión anterior queda en
# <destino>.backup; si la instalación falla, se restaura .backup y no se
# reinicia ningún servicio.
atomic_replace_file() {
  local tmp="$1" dest="$2"
  [[ -n "$tmp" && -n "$dest" && -f "$tmp" ]] || return 1
  if [[ -e "$dest" ]]; then
    cp -p "$dest" "$dest.backup" 2>/dev/null || return 1
  fi
  if mv -f "$tmp" "$dest" 2>/dev/null; then
    chmod 600 "$dest" 2>/dev/null || true
    return 0
  fi
  if [[ -e "$dest.backup" ]]; then
    cp -p "$dest.backup" "$dest" 2>/dev/null || true
  fi
  return 1
}
atomic_install_json() {
  # atomic_install_json <tmp> <dest> [1=validar con xray]
  local tmp="$1" dest="$2" test_xray="${3:-0}"
  jq -e . "$tmp" >/dev/null 2>&1 || { rm -f "$tmp"; return 1; }
  if [[ "$test_xray" == 1 ]]; then
    [[ -x /usr/local/bin/xray ]] || { rm -f "$tmp"; return 1; }
    /usr/local/bin/xray run -test -config "$tmp" >/dev/null 2>&1 || { rm -f "$tmp"; return 1; }
  fi
  atomic_replace_file "$tmp" "$dest"
}
atomic_install_db() {
  # atomic_install_db <tmp> <dest> — valida BD de 3 campos
  # (usuario secreto expiración YYYY-MM-DD) y luego instala atómicamente.
  local tmp="$1" dest="$2"
  awk 'NF && NF != 3 {exit 1} NF==3 && $3 !~ /^[0-9]{4}-[0-9]{2}-[0-9]{2}$/ {exit 1}' "$tmp" 2>/dev/null || { rm -f "$tmp"; return 1; }
  atomic_replace_file "$tmp" "$dest"
}
atomic_append_db() {
  # atomic_append_db <db> <línea> — agrega <línea> a <db> atómicamente.
  local db="$1" line="$2" tmp=""
  tmp=$(mktemp "${db}.XXXXXX.txt") || return 1
  if [[ -s "$db" ]]; then
    cat "$db" > "$tmp" 2>/dev/null || { rm -f "$tmp"; return 1; }
  else
    : > "$tmp"
  fi
  printf '%s\n' "$line" >> "$tmp"
  atomic_install_db "$tmp" "$db"
}
atomic_remove_db_line() {
  # atomic_remove_db_line <db> <n> — quita la línea <n> de <db> atómicamente.
  local db="$1" n="$2" tmp=""
  tmp=$(mktemp "${db}.XXXXXX.txt") || return 1
  awk -v id="$n" 'NR != id' "$db" > "$tmp" 2>/dev/null || { rm -f "$tmp"; return 1; }
  atomic_install_db "$tmp" "$db"
}
atomic_remove_db_user() {
  # atomic_remove_db_user <db> <usuario> — quita las líneas de <usuario>.
  local db="$1" u="$2" tmp=""
  tmp=$(mktemp "${db}.XXXXXX.txt") || return 1
  awk -v u="$u" '$1 != u' "$db" > "$tmp" 2>/dev/null || { rm -f "$tmp"; return 1; }
  atomic_install_db "$tmp" "$db"
}
atomic_update_db_line_expiry() {
  # atomic_update_db_line_expiry <db> <n> <nueva-expiración> — cambia el
  # campo 3 (expiración) de la línea <n> atómicamente.
  local db="$1" n="$2" e="$3" tmp=""
  tmp=$(mktemp "${db}.XXXXXX.txt") || return 1
  awk -v id="$n" -v e="$e" 'NR==id{$3=e}1' "$db" > "$tmp" 2>/dev/null || { rm -f "$tmp"; return 1; }
  atomic_install_db "$tmp" "$db"
}
atomic_update_db_user_expiry() {
  # atomic_update_db_user_expiry <db> <usuario> <nueva-expiración>
  local db="$1" u="$2" e="$3" tmp=""
  tmp=$(mktemp "${db}.XXXXXX.txt") || return 1
  awk -v u="$u" -v e="$e" '$1==u{$3=e}1' "$db" > "$tmp" 2>/dev/null || { rm -f "$tmp"; return 1; }
  atomic_install_db "$tmp" "$db"
}

tuic_atomic_install_db() {
  local tmp="$1" dest="$2"
  awk 'NF && NF != 4 {exit 1} NF==4 && $4 !~ /^[0-9]{4}-[0-9]{2}-[0-9]{2}$/ {exit 1} NF==4 && $2 !~ /^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$/ {exit 1}' "$tmp" 2>/dev/null || { rm -f "$tmp"; return 1; }
  atomic_replace_file "$tmp" "$dest"
}
tuic_atomic_append_db() {
  local db="$1" line="$2" tmp=""
  tmp=$(mktemp "${db}.XXXXXX.txt") || return 1
  if [[ -s "$db" ]]; then
    cat "$db" > "$tmp" 2>/dev/null || { rm -f "$tmp"; return 1; }
  else
    : > "$tmp"
  fi
  printf '%s\n' "$line" >> "$tmp"
  tuic_atomic_install_db "$tmp" "$db"
}
tuic_atomic_remove_db_line() {
  local db="$1" n="$2" tmp=""
  tmp=$(mktemp "${db}.XXXXXX.txt") || return 1
  awk -v id="$n" 'NR != id' "$db" > "$tmp" 2>/dev/null || { rm -f "$tmp"; return 1; }
  tuic_atomic_install_db "$tmp" "$db"
}
tuic_atomic_update_db_line_expiry() {
  local db="$1" n="$2" e="$3" tmp=""
  tmp=$(mktemp "${db}.XXXXXX.txt") || return 1
  awk -v id="$n" -v e="$e" 'NR==id{$4=e}1' "$db" > "$tmp" 2>/dev/null || { rm -f "$tmp"; return 1; }
  tuic_atomic_install_db "$tmp" "$db"
}

# --- Respaldos automáticos antes de mutar cuentas (ítem 5) ---
# backup_snapshot_quiet: el mismo respaldo tar.gz verificado que
# backup_snapshot(), pero sin mensajes ni pausa, para usarlo antes de
# cada alta/baja/extensión. Imprime la ruta del respaldo en stdout.
# NEXORA_TUNNEL_BACKUP_DIR permite redirigir el destino (pruebas); por
# defecto /root. Restaurar con:
#   tar -xzf /root/nexora-tunnel_backup_<fecha>.tar.gz -C /
# y luego reiniciar los servicios (ver restore_snapshot).
backup_snapshot_quiet() {
  local out="${NEXORA_TUNNEL_BACKUP_DIR:-/root}/nexora-tunnel_backup_$(date +%Y%m%d%H%M%S).tar.gz"
  local -a dirs=()
  local d
  for d in /etc/ssh /etc/stunnel /etc/squid /etc/hysteria /etc/hysteria1 /etc/hysteria2 /etc/tuic /etc/wireguard /etc/openvpn /etc/ipsec.d /etc/ocserv /etc/nexora-tunnel /etc/zivpn /etc/slowdns /etc/nexora-tunnel/deekayvpn /etc/systemd/system/ws-proxy@.service /etc/xray; do
    [[ -e "$d" ]] && dirs+=("$d")
  done
  if tar -czf "$out" "${dirs[@]}" 2>/dev/null && tar -tzf "$out" >/dev/null 2>&1; then
    printf '%s' "$out"
    return 0
  fi
  rm -f "$out"
  return 1
}

# --- Conteo Xray reciente (monitor y verificador de límites) ---
# XRAY-COUNT-AWK-BEGIN
# El programa awk siguiente es la ÚNICA forma de contar conexiones Xray
# recientes: misma fuente (/var/log/xray/access.log) y misma ventana
# (últimos 15 min) en el monitor (online_users) y en el verificador de
# límites (/usr/local/bin/xray-limit-check). Debe ser idéntico en ambos
# sitios; tests/unit/test-legacy-limits.sh lo comprueba.
# XRAY-COUNT-AWK-INJECT: legacy/lib/xray-count.awk
# XRAY-COUNT-AWK-END
xray_recent_counts() {
  # xray_recent_counts [log] — imprime "usuario<TAB>conexiones" por cada
  # usuario visto en los últimos 15 min en el log de acceso de Xray.
  local log="${1:-/var/log/xray/access.log}" cutoff=""
  [[ -f "$log" ]] || return 0
  cutoff=$(date -d '15 minutes ago' '+%Y-%m-%dT%H:%M:%S' 2>/dev/null || date '+%Y-%m-%dT%H:%M:%S')
  tail -n 20000 "$log" 2>/dev/null | awk -v cutoff="$cutoff" "$XRAY_COUNT_AWK"
}
xray_recent_count() {
  # xray_recent_count <usuario> [log] — conexiones vistas en 15 min.
  local u="$1" log="${2:-/var/log/xray/access.log}" n=""
  n=$(xray_recent_counts "$log" | awk -F'\t' -v u="$u" '$1==u{print $2; exit}')
  printf '%s' "${n:-0}"
}

# --- Reinicio Xray (ACC-L4) ---
# NOTA ACC-L4 (recarga Xray): Xray-core NO admite recarga de configuración
# sin reiniciar. Evidencia: el instalador fija XRAY_VER=v26.3.27 y
# update_xray_core instala v26.3.27 (alineado al pin del framework en la
# Fase 5 del split de legacy); en esa versión, main/run.go de
# Xray-core solo atrapa SIGINT y SIGTERM
#   (signal.Notify(osSignals, os.Interrupt, syscall.SIGTERM))
# y no hay ningún manejador de SIGHUP: enviar SIGHUP MATARÍA el proceso
# (disposición por defecto de Go), no recargaría la configuración. El
# árbol tampoco configura la API gRPC de Xray, así que no hay alta/baja
# de usuarios en vivo. Por eso add/del de Xray SIGUEN reiniciando, pero
# solo cuando algo cambió de verdad (nunca con protocolo inválido o sin
# creación) y con aviso si el reinicio falla. Lo mismo vale para
# sing-box (Hysteria v1), Hysteria 2 y ZiVPN: ninguno expone recarga.
xray_service_restart() {
  if systemctl restart xray 2>/dev/null; then
    return 0
  fi
  echo -e "${YELLOW}Advertencia: xray no se reinició; revisa 'systemctl status xray'. La configuración nueva quedó guardada pero no aplicada.${NC}"
  return 1
}

# --- Altas y bajas Xray en vivo (API HandlerService) ---
# Reiniciar Xray corta TODAS sus conexiones (y las de SSH que entran por
# el 443, que pasa por el dispatcher de Xray): si el administrador opera
# el panel desde la VPN, su propia terminal se desconecta en cada alta.
# Por eso las altas/bajas de usuarios se aplican en vivo con
# `xray api adu|rmu` contra la API local, y solo se reinicia si la API no
# está disponible (primera vez: se activa en la configuración).
# Seguridad: la API no tiene autenticación y escucha en 127.0.0.1:10085,
# alcanzable por cualquier proceso local, incluidos los túneles SSH y los
# proxies (Xray, sing-box, Hysteria) que conectan en nombre de clientes.
# Una regla de firewall solo deja conectar a procesos con el grupo
# nexora-xray-api; el menú llama a `xray api` con ese grupo (setpriv).
# Si la regla no puede asegurarse, no se usa la API.
XRAY_API_ADDR="127.0.0.1:10085"
XRAY_API_PORT="10085"
XRAY_API_GROUP="nexora-xray-api"
# El guardián se ejecuta como ExecStartPre de xray.service (estricto: si
# no puede poner la regla, Xray no arranca con la API expuesta) y antes
# de cada uso desde el menú. El instalador (50-xray.sh) escribe el mismo
# script; tests/unit/test-xray-live.sh comprueba que sean idénticos.
xray_api_install_guard() {
  install -d -m 755 /usr/local/libexec /etc/systemd/system/xray.service.d 2>/dev/null || return 1
  cat <<'EOF_XRAY_API_GUARD' > /usr/local/libexec/nexora-xray-api-guard
#!/bin/bash
# nexora-xray-api-guard — solo los procesos del grupo nexora-xray-api
# pueden conectar a la API local de Xray (127.0.0.1:10085). Sin bloque
# "api" en la configuración no hace nada.
PORT=10085
GROUP=nexora-xray-api
CONFIG=/etc/xray/config.json
if command -v jq >/dev/null 2>&1 && ! jq -e '.api.listen' "$CONFIG" >/dev/null 2>&1; then
  exit 0
fi
command -v iptables >/dev/null 2>&1 || { echo "nexora-xray-api-guard: falta iptables" >&2; exit 1; }
getent group "$GROUP" >/dev/null 2>&1 || groupadd -r "$GROUP" || exit 1
gid=$(getent group "$GROUP" | cut -d: -f3)
[[ -n "$gid" ]] || exit 1
while iptables -D OUTPUT -o lo -p tcp --dport "$PORT" -m owner --gid-owner "$gid" -j ACCEPT 2>/dev/null; do :; done
while iptables -D OUTPUT -o lo -p tcp --dport "$PORT" -j REJECT 2>/dev/null; do :; done
iptables -I OUTPUT 1 -o lo -p tcp --dport "$PORT" -j REJECT || exit 1
iptables -I OUTPUT 1 -o lo -p tcp --dport "$PORT" -m owner --gid-owner "$gid" -j ACCEPT || exit 1
exit 0
EOF_XRAY_API_GUARD
  chmod 755 /usr/local/libexec/nexora-xray-api-guard
  if [[ ! -f /etc/systemd/system/xray.service.d/nexora-api-guard.conf ]]; then
    printf '[Service]\nExecStartPre=/usr/local/libexec/nexora-xray-api-guard\n' > /etc/systemd/system/xray.service.d/nexora-api-guard.conf
    systemctl daemon-reload 2>/dev/null || true
  fi
}
xray_api_guard() {
  command -v setpriv >/dev/null 2>&1 || return 1
  xray_api_install_guard && /usr/local/libexec/nexora-xray-api-guard >/dev/null 2>&1
}
xray_api_call() { # xray_api_call <args...> — con el grupo autorizado
  local g=""
  g=$(getent group "$XRAY_API_GROUP" | cut -d: -f3); [[ -n "$g" ]] || return 1
  timeout 10 setpriv --reuid=0 --regid="$g" --clear-groups /usr/local/bin/xray api "$@" 2>&1
}
xray_api_ready() {
  [[ -x /usr/local/bin/xray && -f /etc/xray/config.json ]] || return 1
  jq -e --arg a "$XRAY_API_ADDR" '.api.listen == $a and ((.api.services // []) | index("HandlerService"))' /etc/xray/config.json >/dev/null 2>&1 || return 1
  systemctl is-active --quiet xray 2>/dev/null || return 1
  xray_api_guard
}
# xray_api_enable_config — agrega el bloque "api" a config.json (surte
# efecto en el próximo reinicio). Solo si el firewall quedó asegurado.
xray_api_enable_config() {
  local tmp=""
  jq -e '.api.listen' /etc/xray/config.json >/dev/null 2>&1 && return 0
  command -v setpriv >/dev/null 2>&1 && command -v iptables >/dev/null 2>&1 || return 1
  tmp=$(mktemp /etc/xray/.xray-api.XXXXXX.json) || return 1
  jq --arg a "$XRAY_API_ADDR" '.api = {"tag": "api", "listen": $a, "services": ["HandlerService"]}' /etc/xray/config.json > "$tmp" 2>/dev/null \
    && atomic_install_json "$tmp" /etc/xray/config.json 1 || return 1
  # Sin regla de firewall no se deja la API activa.
  if ! xray_api_guard; then
    cp -p /etc/xray/config.json.backup /etc/xray/config.json 2>/dev/null || true
    return 1
  fi
}
# xray_user_tags <usuario> — etiquetas de los inbounds donde está.
xray_user_tags() {
  jq -r --arg u "$1" '.inbounds[] | select(((.settings.clients // []) + (.settings.users // [])) | any(.email == $u)) | .tag' /etc/xray/config.json 2>/dev/null
}
# xray_live_add <usuario> — carga en Xray, sin reiniciar, las entradas
# del usuario que ya están en config.json. 0 solo si se cargaron todas.
xray_live_add() {
  local u="$1" tmp="" out="" want=0 got=""
  xray_api_ready || return 1
  tmp=$(mktemp /etc/xray/.xray-live.XXXXXX.json) || return 1
  jq --arg u "$u" '{inbounds: [.inbounds[]
      | select(((.settings.clients // []) + (.settings.users // [])) | any(.email == $u))
      | if .settings.clients then .settings.clients |= map(select(.email == $u)) else . end
      | if .settings.users then .settings.users |= map(select(.email == $u)) else . end]}' \
    /etc/xray/config.json > "$tmp" 2>/dev/null || { rm -f "$tmp"; return 1; }
  want=$(jq '[.inbounds[] | ((.settings.clients // []) + (.settings.users // []))[]] | length' "$tmp" 2>/dev/null)
  chmod 640 "$tmp" 2>/dev/null; chgrp "$XRAY_API_GROUP" "$tmp" 2>/dev/null
  out=$(xray_api_call adu "--server=$XRAY_API_ADDR" "$tmp")
  rm -f "$tmp"
  got=$(sed -n 's/^Added \([0-9][0-9]*\) user(s) in total\.$/\1/p' <<< "$out")
  [[ "${want:-0}" -gt 0 && "$got" == "$want" ]]
}
# xray_live_remove <usuario> <etiqueta>... — quita al usuario en vivo.
xray_live_remove() {
  local u="$1" t out="" n=0 want=0
  shift
  xray_api_ready || return 1
  for t in "$@"; do
    [[ -n "$t" ]] || continue
    want=$((want + 1))
    out=$(xray_api_call rmu "--server=$XRAY_API_ADDR" "-tag=$t" "$u")
    grep -q '^Removed 1 user(s) in total\.$' <<< "$out" && n=$((n + 1))
  done
  (( want > 0 && n == want ))
}
# xray_apply_user_change add <usuario> | del <usuario> <etiquetas...>
# Aplica en vivo; si no se puede, activa la API (si falta) y reinicia
# avisando del corte.
xray_apply_user_change() {
  local op="$1" u="$2"
  shift 2
  if [[ "$op" == add ]] && xray_live_add "$u"; then
    echo -e "${BLUE}✔ Aplicado en vivo: Xray no se reinició, nadie fue desconectado.${NC}"; return 0
  fi
  if [[ "$op" == del ]] && xray_live_remove "$u" "$@"; then
    echo -e "${BLUE}✔ Aplicado en vivo: Xray no se reinició, nadie fue desconectado.${NC}"; return 0
  fi
  xray_api_enable_config >/dev/null 2>&1 || true
  echo -e "${YELLOW}Aplicando con reinicio de Xray: las conexiones de Xray y de SSH por el 443 se cortan unos segundos (también la tuya si administras desde la VPN). Los próximos cambios se aplicarán en vivo.${NC}"
  xray_service_restart
}

prompt_conn_limit() {
  # prompt_conn_limit <etiqueta> [defecto] — pregunta el límite y lo deja
  # en PROMPT_CONN_LIMIT (0 = sin límite). Devuelve 0 si es válido.
  local label="$1" def="${2:-1}" v=""
  read -rp " $label [${def}, 0 = sin límite]: " v
  v="$(printf '%s' "$v" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
  [[ -z "$v" ]] && v="$def"
  [[ "$v" =~ ^[0-9]+$ ]] || return 1
  PROMPT_CONN_LIMIT="$v"
  return 0
}

# --- Entrada visible de secretos (regla de Pedro 2026-12-01) ---
# En el menú/panel NADA se oculta: los secretos se escriben VIENDO lo que
# se teclea (read sin -s) y se confirman escribiéndolos dos veces.
confirm_secret() {
  # confirm_secret <valor> <etiqueta> — pide escribir el valor otra vez
  # (visible) y comprueba que coincida. Devuelve 0 si coincide.
  local _expected="$1" _label="$2" _typed=""
  read -rp " Confirma ${_label}: " _typed
  if [[ "$_typed" != "$_expected" ]]; then
    echo -e "${RED}Error: no coincide con lo escrito antes.${NC}"
    return 1
  fi
  return 0
}

migrate_legacy_dbs() {
  local marker="/etc/nexora-tunnel/deekayvpn/.db3_migrated" db tmp malformed
  [[ -f "$marker" ]] && return 0
  for db in "$HYST_USER_DB" "$ZIVPN_USER_DB"; do
    [[ -f "$db" ]] || continue
    tmp=$(mktemp /tmp/db3mig.XXXXXX) || continue
    malformed=$(awk 'NF!=2 && NF!=3{c++} END{print c+0}' "$db" 2>/dev/null || echo 0)
    awk 'NF==2{print $1, $1, $2; next} {print}' "$db" > "$tmp" 2>/dev/null
    if [[ "$malformed" != "0" ]]; then
      echo -e "${YELLOW}Advertencia: $db tiene $malformed línea(s) con formato inválido; se dejaron tal cual.${NC}"
    fi
    mv "$tmp" "$db" 2>/dev/null || rm -f "$tmp"
    chmod 600 "$db" 2>/dev/null || true
  done
  if [[ -f /etc/hysteria/users.txt && -s /etc/hysteria/users.txt ]]; then
    touch "$HYST_USER_DB" 2>/dev/null || true
    while read -r f1 f2 f3; do
      [[ -z "$f1" ]] && continue
      if [[ -n "$f3" ]]; then
        awk -v u="$f1" '$1==u{found=1} END{exit !found}' "$HYST_USER_DB" 2>/dev/null || printf '%s %s %s\n' "$f1" "$f2" "$f3" >> "$HYST_USER_DB"
      elif [[ -n "$f2" ]]; then
        awk -v u="$f1" '$1==u{found=1} END{exit !found}' "$HYST_USER_DB" 2>/dev/null || printf '%s %s %s\n' "$f1" "$f1" "$f2" >> "$HYST_USER_DB"
      fi
    done < /etc/hysteria/users.txt
    chmod 600 "$HYST_USER_DB" 2>/dev/null || true
  fi
  touch "$marker" 2>/dev/null || true
  return 0
}
migrate_legacy_dbs
# server_ip — IP pública. El menú principal la consulta una vez y la deja
# en NEXORA_PUBLIC_IP; a partir de ahí no se vuelve a pedir a la red.
server_ip() {
  if [[ -n "${NEXORA_PUBLIC_IP:-}" ]]; then printf '%s\n' "$NEXORA_PUBLIC_IP"; return 0; fi
  curl -4 -s --max-time 2 https://ipv4.icanhazip.com 2>/dev/null || hostname -I | awk '{print $1}'
}
cpu_count() { nproc 2>/dev/null || echo "1"; }
ram_percent() { free 2>/dev/null | awk '/Mem:/ { if ($2>0) printf "%.1f%%", ($3/$2)*100; else print "0.0%" }'; }
cpu_percent() { top -bn1 2>/dev/null | awk -F',' '/Cpu\(s\)/ { gsub("%us","",$1); gsub(" ","",$1); split($1,a,":"); if (a[2] == "") print "0.0%"; else printf "%.1f%%", a[2]+0 }'; }
buffer_mem() { free -m 2>/dev/null | awk '/Mem:/ {print $6 "M"}'; }

server_status() {
  local ok=0
  for s in ssh stunnel4 squid nginx server-sldns hysteria-server hysteria2-server tuic-server ws-proxy@10080 xray slipstream danted dnsdist; do
    systemctl is-active --quiet "$s" 2>/dev/null && ok=$((ok+1))
  done
  [ "$ok" -ge 4 ] && echo -e "${BLUE}EN LÍNEA${NC}" || echo -e "${RED}PROBLEMAS DETECTADOS${NC}"
}
pause_return() { echo; read -rp "Presiona ENTER para volver... " _; }

# --- ZIVPN MANAGEMENT FUNCTIONS ---
add_zivpn() {
  local new_pass days exp_date _ztmp _snap _limit
  echo -e "\n${BLUE}AGREGAR USUARIO ZIVPN${NC}"
  read -rp " Ingresa Contraseña: " new_pass
  if [[ -z "$new_pass" ]]; then echo -e "${RED}Error: La contraseña no puede estar vacía.${NC}"; pause_return; return; fi
  if (( ${#new_pass} < 4 || ${#new_pass} > 64 )); then echo -e "${RED}Error: La contraseña debe tener entre 4 y 64 caracteres.${NC}"; pause_return; return; fi
  if [[ "$new_pass" =~ [[:space:]] ]]; then echo -e "${RED}Error: La contraseña no puede contener espacios.${NC}"; pause_return; return; fi
  if ! confirm_secret "$new_pass" "la contraseña"; then pause_return; return; fi
  if awk -v p="$new_pass" '$1 == p {found=1} END {exit !found}' "$ZIVPN_USER_DB" 2>/dev/null; then
    echo -e "\n${RED}Error: Contraseña ya existe!${NC}"
    pause_return; return
  fi
  read -rp " Validez (Dias): " days
  if ! valid_days "$days"; then echo -e "${RED}Error: Días inválidos (número mayor que 0).${NC}"; pause_return; return; fi
  if ! prompt_conn_limit "Límite de conexiones" 1; then echo -e "${RED}Error: Límite inválido.${NC}"; pause_return; return; fi
  _limit="$PROMPT_CONN_LIMIT"
  exp_date=$(date -d "+${days} days" +"%Y-%m-%d") || { echo -e "${RED}Error: no se pudo calcular la expiración.${NC}"; pause_return; return; }
  nexora_tunnel_lock_acquire /run/lock/zivpn-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de ZiVPN (otro proceso la está usando).${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  _ztmp=$(mktemp "${ZIVPN_CONFIG}.XXXXXX.json") || { echo -e "${RED}Error: no se pudo crear el archivo temporal.${NC}"; pause_return; return; }
  if jq --arg p "$new_pass" '.auth.config += [$p]' "$ZIVPN_CONFIG" > "$_ztmp" 2>/dev/null && atomic_install_json "$_ztmp" "$ZIVPN_CONFIG"; then
    if atomic_append_db "$ZIVPN_USER_DB" "$new_pass $new_pass $exp_date"; then
      zivpn_limit_set "$new_pass" "$_limit"
      systemctl restart zivpn.service 2>/dev/null || echo -e "${YELLOW}Advertencia: no se pudo reiniciar zivpn; la cuenta quedó guardada pero el servicio no la ha cargado.${NC}"
      account_ready "$new_pass" "Password" "$new_pass" "$exp_date" "${_limit:-}" "ZiVPN"
      echo -e "• Port: 6000-19999 UDP"
    else
      cp -p "$ZIVPN_CONFIG.backup" "$ZIVPN_CONFIG" 2>/dev/null || true
      echo -e "${RED}Error: no se pudo actualizar la base de usuarios de ZiVPN; se restauró la configuración anterior.${NC}"
    fi
  else
    rm -f "$_ztmp"
    echo -e "${RED}Error: no se pudo actualizar la configuración de ZiVPN (se conserva la anterior).${NC}"
  fi
  pause_return
}

del_zivpn() {
  local del_id del_pass total _ztmp _snap
  [[ -s "$ZIVPN_USER_DB" ]] || { echo -e "${RED}No hay usuarios ZiVPN.${NC}"; pause_return; return; }
  awk '{print " [" NR "] Contraseña: " $1 " | Exp: " $3}' "$ZIVPN_USER_DB"
  read -rp " ID a eliminar: " del_id
  [[ "$del_id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  total=$(wc -l < "$ZIVPN_USER_DB")
  (( del_id >= 1 && del_id <= total )) || { echo -e "${RED}ID fuera de rango.${NC}"; pause_return; return; }
  del_pass=$(awk -v id="$del_id" 'NR==id{print $1}' "$ZIVPN_USER_DB")
  nexora_tunnel_lock_acquire /run/lock/zivpn-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de ZiVPN.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  _ztmp=$(mktemp "${ZIVPN_CONFIG}.XXXXXX.json") || { echo -e "${RED}Error: no se pudo crear el archivo temporal.${NC}"; pause_return; return; }
  if jq --arg p "$del_pass" '.auth.config |= map(select(. != $p))' "$ZIVPN_CONFIG" > "$_ztmp" 2>/dev/null && atomic_install_json "$_ztmp" "$ZIVPN_CONFIG"; then
    if atomic_remove_db_line "$ZIVPN_USER_DB" "$del_id"; then
      zivpn_limit_del "$del_pass"
      systemctl restart zivpn.service 2>/dev/null || echo -e "${YELLOW}Advertencia: no se pudo reiniciar zivpn; el usuario quedó eliminado de la configuración pero el servicio no lo ha aplicado.${NC}"
      echo -e "${BLUE}✔ Usuario ZiVPN eliminado.${NC}"
    else
      cp -p "$ZIVPN_CONFIG.backup" "$ZIVPN_CONFIG" 2>/dev/null || true
      echo -e "${RED}Error: no se pudo actualizar la base de usuarios de ZiVPN; se restauró la configuración anterior.${NC}"
    fi
  else
    rm -f "$_ztmp"
    echo -e "${RED}Error: no se pudo actualizar la configuración de ZiVPN (se conserva la anterior).${NC}"
  fi
  pause_return
}

extend_zivpn() {
  local ext_id ext_pass ext_days current_exp base new_exp total _snap
  [[ -s "$ZIVPN_USER_DB" ]] || { echo -e "${RED}No hay usuarios ZiVPN.${NC}"; pause_return; return; }
  awk '{print " [" NR "] Contraseña: " $1 " | Exp: " $3}' "$ZIVPN_USER_DB"
  read -rp " ID a extender: " ext_id
  [[ "$ext_id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  total=$(wc -l < "$ZIVPN_USER_DB")
  (( ext_id >= 1 && ext_id <= total )) || { echo -e "${RED}ID fuera de rango.${NC}"; pause_return; return; }
  ext_pass=$(awk -v id="$ext_id" 'NR==id{print $1}' "$ZIVPN_USER_DB")
  current_exp=$(awk -v id="$ext_id" 'NR==id{print $3}' "$ZIVPN_USER_DB")
  read -rp " Días a Agregar: " ext_days
  if ! valid_days "$ext_days"; then echo -e "${RED}Error: Días inválidos (número mayor que 0).${NC}"; pause_return; return; fi
  base="$(date +%Y-%m-%d)"
  if [[ -n "$current_exp" && "$current_exp" > "$base" ]]; then base="$current_exp"; fi
  new_exp=$(date -d "$base +$ext_days days" +%Y-%m-%d) || { echo -e "${RED}Error: no se pudo calcular la nueva expiración.${NC}"; pause_return; return; }
  nexora_tunnel_lock_acquire /run/lock/zivpn-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de ZiVPN.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  if atomic_update_db_line_expiry "$ZIVPN_USER_DB" "$ext_id" "$new_exp"; then
    echo -e "${BLUE}✔ Extendido Exitosamente.${NC}\nNueva Expiración: $new_exp"
  else
    echo -e "${RED}Error: no se pudo extender la cuenta.${NC}"
  fi
  pause_return
}

list_zivpn() {
  local today total_active total
  today="$(date +%Y-%m-%d)"
  echo -e "\n${BLUE}USUARIOS ZIVPN${NC}"
  if [[ ! -s "$ZIVPN_USER_DB" ]]; then echo "  (sin usuarios)"; pause_return; return; fi
  awk '{print " [" NR "] Contraseña: " $2 " | Exp: " $3}' "$ZIVPN_USER_DB"
  total_active=$(awk -v d="$today" '$3 >= d {c++} END {print c+0}' "$ZIVPN_USER_DB" 2>/dev/null || echo 0)
  total=$(wc -l < "$ZIVPN_USER_DB")
  echo -e " Total Usuarios Activos: ${YELLOW}${total_active}${NC} de ${total}"
  pause_return
}

add_wireguard() {
  local new_user days exp_date _limit _snap _ip _last _priv _pub _psk _srv_pub
  proto_require_installed wireguard || { pause_return; return; }
  echo -e "\n${BLUE}AGREGAR PEER WIREGUARD${NC}"
  read -rp " Nombre de usuario: " new_user
  if ! valid_username "$new_user"; then echo -e "${RED}Error: usuario inválido (letra inicial, 3-32 caracteres, letras/números/_ . -).${NC}"; pause_return; return; fi
  if awk -v u="$new_user" '$1 == u {found=1} END {exit !found}' "$WG_USER_DB" 2>/dev/null; then
    echo -e "\n${RED}Error: El usuario ya existe!${NC}"
    pause_return; return
  fi
  read -rp " Validez (Dias): " days
  if ! valid_days "$days"; then echo -e "${RED}Error: Días inválidos (número mayor que 0).${NC}"; pause_return; return; fi
  if ! prompt_conn_limit "Límite de conexiones" 1; then echo -e "${RED}Error: Límite inválido.${NC}"; pause_return; return; fi
  _limit="$PROMPT_CONN_LIMIT"
  exp_date=$(date -d "+${days} days" +"%Y-%m-%d") || { echo -e "${RED}Error: no se pudo calcular la expiración.${NC}"; pause_return; return; }
  command -v wg >/dev/null 2>&1 || { echo -e "${RED}Error: WireGuard no está instalado (wg no encontrado).${NC}"; pause_return; return; }
  [[ -s /etc/wireguard/server.pub ]] || { echo -e "${RED}Error: falta la clave pública del servidor (/etc/wireguard/server.pub).${NC}"; pause_return; return; }
  _srv_pub=$(cat /etc/wireguard/server.pub)
  _last=$(awk '{split($2,a,"."); if (a[4]+0 > m) m=a[4]+0} END {print m+0}' "$WG_USER_DB" 2>/dev/null || echo 0)
  _ip="10.8.0.$((_last + 2))"
  if (( _last + 2 > 254 )); then echo -e "${RED}Error: pool de WireGuard agotado (10.8.0.0/24).${NC}"; pause_return; return; fi
  nexora_tunnel_lock_acquire /run/lock/wireguard-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de WireGuard.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  _priv=$(wg genkey) || { echo -e "${RED}Error: no se pudo generar la clave del peer.${NC}"; pause_return; return; }
  _pub=$(printf '%s' "$_priv" | wg pubkey) || { echo -e "${RED}Error: no se pudo derivar la clave pública.${NC}"; pause_return; return; }
  _psk=$(wg genpsk) || { echo -e "${RED}Error: no se pudo generar la clave precompartida.${NC}"; pause_return; return; }
  if atomic_append_db "$WG_USER_DB" "$new_user $_ip $exp_date"; then
    mkdir -p "$WG_KEYS_DIR" "$WG_CLIENTS_DIR" 2>/dev/null || true
    printf '%s\n%s\n' "$_pub" "$_psk" > "$WG_KEYS_DIR/$new_user.keys" && chmod 600 "$WG_KEYS_DIR/$new_user.keys"
    cat > "$WG_CLIENTS_DIR/$new_user.conf" <<EOF_WG_CLIENT
[Interface]
PrivateKey = $_priv
Address = $_ip/32
DNS = 1.1.1.1, 8.8.8.8
[Peer]
PublicKey = $_srv_pub
PresharedKey = $_psk
Endpoint = $DOMAIN:51820
AllowedIPs = 0.0.0.0/0
PersistentKeepalive = 25
EOF_WG_CLIENT
    chmod 600 "$WG_CLIENTS_DIR/$new_user.conf"
    wireguard_limit_set "$new_user" "$_limit"
    if /usr/local/bin/wg-rebuild 2>/dev/null; then
      account_ready "$new_user" "Private Key" "${_priv:-}" "$exp_date" "${_limit:-}" "WireGuard"
      echo -e "• Port: 51820 UDP"
      echo -e "${BLUE}--- Configuración del cliente (copiar tal cual) ---${NC}"
      cat "$WG_CLIENTS_DIR/$new_user.conf"
      echo -e "\n${BLUE}--- Enlace wireguard:// (importar en la app Nexora) ---${NC}"
      wg_link "$WG_CLIENTS_DIR/$new_user.conf" "$new_user-WG" || echo -e "${YELLOW}No se pudo generar el enlace.${NC}"
    else
      echo -e "${YELLOW}Advertencia: no se pudo aplicar wg-rebuild; el peer quedó guardado pero WireGuard no lo ha cargado.${NC}"
    fi
  else
    echo -e "${RED}Error: no se pudo actualizar la base de peers de WireGuard.${NC}"
  fi
  pause_return
}
del_wireguard() {
  local del_id del_user total _snap
  proto_require_installed wireguard || { pause_return; return; }
  [[ -s "$WG_USER_DB" ]] || { echo -e "${RED}No hay peers WireGuard.${NC}"; pause_return; return; }
  awk '{print " [" NR "] Usuario: " $1 " | IP: " $2 " | Exp: " $3}' "$WG_USER_DB"
  read -rp " ID a eliminar: " del_id
  [[ "$del_id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  total=$(wc -l < "$WG_USER_DB")
  (( del_id >= 1 && del_id <= total )) || { echo -e "${RED}ID fuera de rango.${NC}"; pause_return; return; }
  del_user=$(awk -v id="$del_id" 'NR==id{print $1}' "$WG_USER_DB")
  nexora_tunnel_lock_acquire /run/lock/wireguard-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de WireGuard.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  if atomic_remove_db_line "$WG_USER_DB" "$del_id"; then
    rm -f "$WG_KEYS_DIR/$del_user.keys" "$WG_CLIENTS_DIR/$del_user.conf" 2>/dev/null || true
    wireguard_limit_del "$del_user"
    /usr/local/bin/wg-rebuild 2>/dev/null || echo -e "${YELLOW}Advertencia: no se pudo aplicar wg-rebuild; el peer quedó eliminado pero WireGuard no lo ha aplicado.${NC}"
    echo -e "${BLUE}✔ Peer WireGuard eliminado.${NC}"
  else
    echo -e "${RED}Error: no se pudo eliminar el peer de WireGuard.${NC}"
  fi
  pause_return
}
extend_wireguard() {
  local ext_id ext_days current_exp base new_exp total _snap
  proto_require_installed wireguard || { pause_return; return; }
  [[ -s "$WG_USER_DB" ]] || { echo -e "${RED}No hay peers WireGuard.${NC}"; pause_return; return; }
  awk '{print " [" NR "] Usuario: " $1 " | IP: " $2 " | Exp: " $3}' "$WG_USER_DB"
  read -rp " ID a extender: " ext_id
  [[ "$ext_id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  total=$(wc -l < "$WG_USER_DB")
  (( ext_id >= 1 && ext_id <= total )) || { echo -e "${RED}ID fuera de rango.${NC}"; pause_return; return; }
  current_exp=$(awk -v id="$ext_id" 'NR==id{print $3}' "$WG_USER_DB")
  read -rp " Días a Agregar: " ext_days
  if ! valid_days "$ext_days"; then echo -e "${RED}Error: Días inválidos (número mayor que 0).${NC}"; pause_return; return; fi
  base="$(date +%Y-%m-%d)"
  if [[ -n "$current_exp" && "$current_exp" > "$base" ]]; then base="$current_exp"; fi
  new_exp=$(date -d "$base +$ext_days days" +%Y-%m-%d) || { echo -e "${RED}Error: no se pudo calcular la nueva expiración.${NC}"; pause_return; return; }
  nexora_tunnel_lock_acquire /run/lock/wireguard-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de WireGuard.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  if atomic_update_db_line_expiry "$WG_USER_DB" "$ext_id" "$new_exp"; then
    echo -e "${BLUE}✔ Extendido Exitosamente.${NC}\nNueva Expiración: $new_exp"
  else
    echo -e "${RED}Error: no se pudo extender el peer.${NC}"
  fi
  pause_return
}
list_wireguard() {
  if ! proto_is_installed wireguard; then proto_status_line wireguard "WireGuard (UDP 51820)"; pause_return; return; fi
  local today total_active total
  today="$(date +%Y-%m-%d)"
  echo -e "\n${BLUE}PEERS WIREGUARD${NC}"
  if [[ ! -s "$WG_USER_DB" ]]; then echo "  (sin peers)"; pause_return; return; fi
  awk '{print " [" NR "] Usuario: " $1 " | IP: " $2 " | Exp: " $3}' "$WG_USER_DB"
  total_active=$(awk -v d="$today" '$3 >= d {c++} END {print c+0}' "$WG_USER_DB" 2>/dev/null || echo 0)
  total=$(wc -l < "$WG_USER_DB")
  echo -e " Total Peers Activos: ${YELLOW}${total_active}${NC} de ${total}"
  pause_return
}
# wg_link <conf> <nombre> — enlace wireguard:// a partir del .conf del
# cliente (formato que importa la app Nexora: clave privada como usuario,
# publickey, presharedkey, address, mtu, keepalive y allowedips).
wg_link() {
  local conf="$1" name="$2" priv="" pub="" psk="" addr="" mtu="" ka="" aips="" ep="" host="" port=""
  [[ -s "$conf" ]] || return 1
  _wg_val() { awk -F' *= *' -v k="$1" '$1 == k { sub(/^[^=]*= */, ""); print; exit }' "$conf"; }
  priv=$(_wg_val PrivateKey); pub=$(_wg_val PublicKey); psk=$(_wg_val PresharedKey)
  addr=$(_wg_val Address); mtu=$(_wg_val MTU); ka=$(_wg_val PersistentKeepalive)
  aips=$(_wg_val AllowedIPs); ep=$(_wg_val Endpoint)
  [[ -n "$priv" && -n "$pub" && "$ep" == *:* ]] || return 1
  host="${ep%:*}"; port="${ep##*:}"
  jq -nr --arg priv "$priv" --arg host "$host" --arg port "$port" --arg pub "$pub" --arg psk "$psk" \
      --arg addr "$addr" --arg mtu "${mtu:-1420}" --arg ka "$ka" --arg aips "${aips:-0.0.0.0/0}" --arg name "$name" '
    "wireguard://\($priv | @uri)@\($host):\($port)?publickey=\($pub | @uri)"
    + (if $psk != "" then "&presharedkey=\($psk | @uri)" else "" end)
    + "&address=\($addr | @uri)&mtu=\($mtu)"
    + (if $ka != "" then "&keepalive=\($ka)" else "" end)
    + "&allowedips=\($aips | @uri)#\($name | @uri)"'
}
show_wireguard() {
  if ! proto_is_installed wireguard; then proto_status_line wireguard "WireGuard (UDP 51820)"; pause_return; return; fi
  local show_id show_user total
  [[ -s "$WG_USER_DB" ]] || { echo -e "${RED}No hay peers WireGuard.${NC}"; pause_return; return; }
  awk '{print " [" NR "] Usuario: " $1 " | IP: " $2 " | Exp: " $3}' "$WG_USER_DB"
  read -rp " ID a mostrar: " show_id
  [[ "$show_id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  total=$(wc -l < "$WG_USER_DB")
  (( show_id >= 1 && show_id <= total )) || { echo -e "${RED}ID fuera de rango.${NC}"; pause_return; return; }
  show_user=$(awk -v id="$show_id" 'NR==id{print $1}' "$WG_USER_DB")
  if [[ -s "$WG_CLIENTS_DIR/$show_user.conf" ]]; then
    echo -e "${BLUE}--- Configuración WireGuard de $show_user (copiar tal cual, sin QR) ---${NC}"
    cat "$WG_CLIENTS_DIR/$show_user.conf"
    echo -e "\n${BLUE}--- Enlace wireguard:// (importar en la app Nexora) ---${NC}"
    wg_link "$WG_CLIENTS_DIR/$show_user.conf" "$show_user-WG" || echo -e "${YELLOW}No se pudo generar el enlace.${NC}"
  else
    echo -e "${RED}Error: no se encontró la configuración guardada de $show_user.${NC}"
  fi
  pause_return
}
add_openvpn() {
  local new_user days exp_date _limit _snap
  proto_require_installed openvpn || { pause_return; return; }
  echo -e "\n${BLUE}AGREGAR CUENTA OPENVPN${NC}"
  read -rp " Nombre de usuario: " new_user
  if ! valid_username "$new_user"; then echo -e "${RED}Error: usuario inválido (letra inicial, 3-32 caracteres, letras/números/_ . -).${NC}"; pause_return; return; fi
  if awk -v u="$new_user" '$1 == u {found=1} END {exit !found}' "$OVPN_USER_DB" 2>/dev/null; then
    echo -e "\n${RED}Error: El usuario ya existe!${NC}"
    pause_return; return
  fi
  read -rp " Validez (Dias): " days
  if ! valid_days "$days"; then echo -e "${RED}Error: Días inválidos (número mayor que 0).${NC}"; pause_return; return; fi
  if ! prompt_conn_limit "Límite de conexiones" 1; then echo -e "${RED}Error: Límite inválido.${NC}"; pause_return; return; fi
  _limit="$PROMPT_CONN_LIMIT"
  exp_date=$(date -d "+${days} days" +"%Y-%m-%d") || { echo -e "${RED}Error: no se pudo calcular la expiración.${NC}"; pause_return; return; }
  [[ -x /usr/local/bin/ovpn-make-client ]] || { echo -e "${RED}Error: OpenVPN no está instalado (falta ovpn-make-client).${NC}"; pause_return; return; }
  nexora_tunnel_lock_acquire /run/lock/openvpn-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de OpenVPN.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  if /usr/local/bin/ovpn-make-client "$new_user" 2>/dev/null; then
    if atomic_append_db "$OVPN_USER_DB" "$new_user $new_user $exp_date"; then
      openvpn_limit_set "$new_user" "$_limit"
      account_ready "$new_user" "Password" "" "$exp_date" "${_limit:-}" "OpenVPN"
      echo -e "• Port: 1194 TCP/UDP"
      echo -e "${YELLOW}Archivos del cliente: $OVPN_CLIENTS_DIR/$new_user-tcp.ovpn y $new_user-udp.ovpn${NC}\n"
      ovpn_publish "$new_user" || echo -e "Puedes generar el enlace luego con: Enlace de descarga (.ovpn)."
    else
      /usr/local/bin/ovpn-revoke-client "$new_user" 2>/dev/null || true
      echo -e "${RED}Error: no se pudo actualizar la base de usuarios de OpenVPN; certificado revocado.${NC}"
    fi
  else
    echo -e "${RED}Error: no se pudo crear el certificado del cliente OpenVPN.${NC}"
  fi
  pause_return
}
del_openvpn() {
  local del_id del_user total _snap
  proto_require_installed openvpn || { pause_return; return; }
  [[ -s "$OVPN_USER_DB" ]] || { echo -e "${RED}No hay cuentas OpenVPN.${NC}"; pause_return; return; }
  awk '{print " [" NR "] Usuario: " $1 " | Exp: " $3}' "$OVPN_USER_DB"
  read -rp " ID a eliminar: " del_id
  [[ "$del_id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  total=$(wc -l < "$OVPN_USER_DB")
  (( del_id >= 1 && del_id <= total )) || { echo -e "${RED}ID fuera de rango.${NC}"; pause_return; return; }
  del_user=$(awk -v id="$del_id" 'NR==id{print $1}' "$OVPN_USER_DB")
  nexora_tunnel_lock_acquire /run/lock/openvpn-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de OpenVPN.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  if atomic_remove_db_line "$OVPN_USER_DB" "$del_id"; then
    openvpn_limit_del "$del_user"
    /usr/local/bin/ovpn-revoke-client "$del_user" 2>/dev/null || echo -e "${YELLOW}Advertencia: no se pudo revocar el certificado de $del_user; el usuario quedó eliminado de la base.${NC}"
    echo -e "${BLUE}✔ Cuenta OpenVPN eliminada (certificado revocado).${NC}"
  else
    echo -e "${RED}Error: no se pudo eliminar la cuenta OpenVPN.${NC}"
  fi
  pause_return
}
extend_openvpn() {
  local ext_id ext_days current_exp base new_exp total _snap
  proto_require_installed openvpn || { pause_return; return; }
  [[ -s "$OVPN_USER_DB" ]] || { echo -e "${RED}No hay cuentas OpenVPN.${NC}"; pause_return; return; }
  awk '{print " [" NR "] Usuario: " $1 " | Exp: " $3}' "$OVPN_USER_DB"
  read -rp " ID a extender: " ext_id
  [[ "$ext_id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  total=$(wc -l < "$OVPN_USER_DB")
  (( ext_id >= 1 && ext_id <= total )) || { echo -e "${RED}ID fuera de rango.${NC}"; pause_return; return; }
  current_exp=$(awk -v id="$ext_id" 'NR==id{print $3}' "$OVPN_USER_DB")
  read -rp " Días a Agregar: " ext_days
  if ! valid_days "$ext_days"; then echo -e "${RED}Error: Días inválidos (número mayor que 0).${NC}"; pause_return; return; fi
  base="$(date +%Y-%m-%d)"
  if [[ -n "$current_exp" && "$current_exp" > "$base" ]]; then base="$current_exp"; fi
  new_exp=$(date -d "$base +$ext_days days" +%Y-%m-%d) || { echo -e "${RED}Error: no se pudo calcular la nueva expiración.${NC}"; pause_return; return; }
  nexora_tunnel_lock_acquire /run/lock/openvpn-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de OpenVPN.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  if atomic_update_db_line_expiry "$OVPN_USER_DB" "$ext_id" "$new_exp"; then
    echo -e "${BLUE}✔ Extendido Exitosamente.${NC}\nNueva Expiración: $new_exp"
  else
    echo -e "${RED}Error: no se pudo extender la cuenta.${NC}"
  fi
  pause_return
}
list_openvpn() {
  if ! proto_is_installed openvpn; then proto_status_line openvpn "OpenVPN (TCP+UDP 1194)"; pause_return; return; fi
  local today total_active total
  today="$(date +%Y-%m-%d)"
  echo -e "\n${BLUE}CUENTAS OPENVPN${NC}"
  if [[ ! -s "$OVPN_USER_DB" ]]; then echo "  (sin cuentas)"; pause_return; return; fi
  awk '{print " [" NR "] Usuario: " $1 " | Exp: " $3}' "$OVPN_USER_DB"
  total_active=$(awk -v d="$today" '$3 >= d {c++} END {print c+0}' "$OVPN_USER_DB" 2>/dev/null || echo 0)
  total=$(wc -l < "$OVPN_USER_DB")
  echo -e " Total Cuentas Activas: ${YELLOW}${total_active}${NC} de ${total}"
  pause_return
}
show_openvpn() {
  if ! proto_is_installed openvpn; then proto_status_line openvpn "OpenVPN (TCP+UDP 1194)"; pause_return; return; fi
  local show_id show_user total
  [[ -s "$OVPN_USER_DB" ]] || { echo -e "${RED}No hay cuentas OpenVPN.${NC}"; pause_return; return; }
  awk '{print " [" NR "] Usuario: " $1 " | Exp: " $3}' "$OVPN_USER_DB"
  read -rp " ID a mostrar: " show_id
  [[ "$show_id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  total=$(wc -l < "$OVPN_USER_DB")
  (( show_id >= 1 && show_id <= total )) || { echo -e "${RED}ID fuera de rango.${NC}"; pause_return; return; }
  show_user=$(awk -v id="$show_id" 'NR==id{print $1}' "$OVPN_USER_DB")
  if [[ -s "$OVPN_CLIENTS_DIR/$show_user-tcp.ovpn" ]]; then
    echo -e "${BLUE}--- Archivo .ovpn TCP de $show_user (copiar tal cual) ---${NC}"
    cat "$OVPN_CLIENTS_DIR/$show_user-tcp.ovpn"
  else
    echo -e "${RED}Error: no se encontró el .ovpn TCP de $show_user.${NC}"
  fi
  if [[ -s "$OVPN_CLIENTS_DIR/$show_user-udp.ovpn" ]]; then
    echo -e "${BLUE}--- Archivo .ovpn UDP de $show_user (copiar tal cual) ---${NC}"
    cat "$OVPN_CLIENTS_DIR/$show_user-udp.ovpn"
  fi
  pause_return
}
# link_openvpn — enlace de descarga del .ovpn (en lugar de copiar el
# archivo completo desde la terminal).
link_openvpn() {
  if ! proto_is_installed openvpn; then proto_status_line openvpn "OpenVPN (TCP+UDP 1194)"; pause_return; return; fi
  local sel_id sel_user total
  [[ -s "$OVPN_USER_DB" ]] || { echo -e "${RED}No hay cuentas OpenVPN.${NC}"; pause_return; return; }
  awk '{print " [" NR "] Usuario: " $1 " | Exp: " $3}' "$OVPN_USER_DB"
  read -rp " ID de la cuenta: " sel_id
  [[ "$sel_id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  total=$(wc -l < "$OVPN_USER_DB")
  (( sel_id >= 1 && sel_id <= total )) || { echo -e "${RED}ID fuera de rango.${NC}"; pause_return; return; }
  sel_user=$(awk -v id="$sel_id" 'NR==id{print $1}' "$OVPN_USER_DB")
  echo
  ovpn_publish "$sel_user"
  pause_return
}
add_ikev2() {
  local new_user new_pass days exp_date _limit _snap
  proto_require_installed ikev2 || { pause_return; return; }
  echo -e "\n${BLUE}AGREGAR CUENTA IKEv2${NC}"
  read -rp " Nombre de usuario: " new_user
  if ! valid_username "$new_user"; then echo -e "${RED}Error: usuario inválido (letra inicial, 3-32 caracteres, letras/números/_ . -).${NC}"; pause_return; return; fi
  if awk -v u="$new_user" '$1 == u {found=1} END {exit !found}' "$IKEV2_USER_DB" 2>/dev/null; then
    echo -e "\n${RED}Error: El usuario ya existe!${NC}"
    pause_return; return
  fi
  read -rp " Ingresa Contraseña: " new_pass
  if [[ -z "$new_pass" ]]; then echo -e "${RED}Error: La contraseña no puede estar vacía.${NC}"; pause_return; return; fi
  if (( ${#new_pass} < 4 || ${#new_pass} > 64 )); then echo -e "${RED}Error: La contraseña debe tener entre 4 y 64 caracteres.${NC}"; pause_return; return; fi
  if [[ "$new_pass" =~ [[:space:]] ]]; then echo -e "${RED}Error: La contraseña no puede contener espacios.${NC}"; pause_return; return; fi
  if ! confirm_secret "$new_pass" "la contraseña"; then pause_return; return; fi
  read -rp " Validez (Dias): " days
  if ! valid_days "$days"; then echo -e "${RED}Error: Días inválidos (número mayor que 0).${NC}"; pause_return; return; fi
  if ! prompt_conn_limit "Límite de conexiones" 1; then echo -e "${RED}Error: Límite inválido.${NC}"; pause_return; return; fi
  _limit="$PROMPT_CONN_LIMIT"
  exp_date=$(date -d "+${days} days" +"%Y-%m-%d") || { echo -e "${RED}Error: no se pudo calcular la expiración.${NC}"; pause_return; return; }
  nexora_tunnel_lock_acquire /run/lock/ikev2-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de IKEv2.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  if atomic_append_db "$IKEV2_USER_DB" "$new_user $new_pass $exp_date"; then
    ikev2_limit_set "$new_user" "$_limit"
    /usr/local/bin/ikev2-sync 2>/dev/null || echo -e "${YELLOW}Advertencia: no se pudo aplicar ikev2-sync; la cuenta quedó guardada pero strongSwan no la ha cargado.${NC}"
    account_ready "$new_user" "Password" "$new_pass" "$exp_date" "${_limit:-}" "IKEv2"
    echo -e "${BLUE}--- Configuración en el teléfono (VPN nativa, sin app) ---${NC}"
    echo -e " Tipo: IKEv2\n Servidor: $DOMAIN\n Usuario: $new_user\n Contraseña: $new_pass"
  else
    echo -e "${RED}Error: no se pudo actualizar la base de usuarios de IKEv2.${NC}"
  fi
  pause_return
}
del_ikev2() {
  local del_id del_user total _snap
  proto_require_installed ikev2 || { pause_return; return; }
  [[ -s "$IKEV2_USER_DB" ]] || { echo -e "${RED}No hay cuentas IKEv2.${NC}"; pause_return; return; }
  awk '{print " [" NR "] Usuario: " $1 " | Exp: " $3}' "$IKEV2_USER_DB"
  read -rp " ID a eliminar: " del_id
  [[ "$del_id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  total=$(wc -l < "$IKEV2_USER_DB")
  (( del_id >= 1 && del_id <= total )) || { echo -e "${RED}ID fuera de rango.${NC}"; pause_return; return; }
  del_user=$(awk -v id="$del_id" 'NR==id{print $1}' "$IKEV2_USER_DB")
  nexora_tunnel_lock_acquire /run/lock/ikev2-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de IKEv2.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  if atomic_remove_db_line "$IKEV2_USER_DB" "$del_id"; then
    ikev2_limit_del "$del_user"
    /usr/local/bin/ikev2-sync 2>/dev/null || echo -e "${YELLOW}Advertencia: no se pudo aplicar ikev2-sync; el usuario quedó eliminado pero strongSwan no lo ha aplicado.${NC}"
    echo -e "${BLUE}✔ Cuenta IKEv2 eliminada.${NC}"
  else
    echo -e "${RED}Error: no se pudo eliminar la cuenta IKEv2.${NC}"
  fi
  pause_return
}
extend_ikev2() {
  local ext_id ext_days current_exp base new_exp total _snap
  proto_require_installed ikev2 || { pause_return; return; }
  [[ -s "$IKEV2_USER_DB" ]] || { echo -e "${RED}No hay cuentas IKEv2.${NC}"; pause_return; return; }
  awk '{print " [" NR "] Usuario: " $1 " | Exp: " $3}' "$IKEV2_USER_DB"
  read -rp " ID a extender: " ext_id
  [[ "$ext_id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  total=$(wc -l < "$IKEV2_USER_DB")
  (( ext_id >= 1 && ext_id <= total )) || { echo -e "${RED}ID fuera de rango.${NC}"; pause_return; return; }
  current_exp=$(awk -v id="$ext_id" 'NR==id{print $3}' "$IKEV2_USER_DB")
  read -rp " Días a Agregar: " ext_days
  if ! valid_days "$ext_days"; then echo -e "${RED}Error: Días inválidos (número mayor que 0).${NC}"; pause_return; return; fi
  base="$(date +%Y-%m-%d)"
  if [[ -n "$current_exp" && "$current_exp" > "$base" ]]; then base="$current_exp"; fi
  new_exp=$(date -d "$base +$ext_days days" +%Y-%m-%d) || { echo -e "${RED}Error: no se pudo calcular la nueva expiración.${NC}"; pause_return; return; }
  nexora_tunnel_lock_acquire /run/lock/ikev2-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de IKEv2.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  if atomic_update_db_line_expiry "$IKEV2_USER_DB" "$ext_id" "$new_exp"; then
    echo -e "${BLUE}✔ Extendido Exitosamente.${NC}\nNueva Expiración: $new_exp"
  else
    echo -e "${RED}Error: no se pudo extender la cuenta.${NC}"
  fi
  pause_return
}
list_ikev2() {
  if ! proto_is_installed ikev2; then proto_status_line ikev2 "IKEv2 (UDP 500/4500)"; pause_return; return; fi
  local today total_active total
  today="$(date +%Y-%m-%d)"
  echo -e "\n${BLUE}CUENTAS IKEv2${NC}"
  if [[ ! -s "$IKEV2_USER_DB" ]]; then echo "  (sin cuentas)"; pause_return; return; fi
  awk '{print " [" NR "] Usuario: " $1 " | Exp: " $3}' "$IKEV2_USER_DB"
  total_active=$(awk -v d="$today" '$3 >= d {c++} END {print c+0}' "$IKEV2_USER_DB" 2>/dev/null || echo 0)
  total=$(wc -l < "$IKEV2_USER_DB")
  echo -e " Total Cuentas Activas: ${YELLOW}${total_active}${NC} de ${total}"
  pause_return
}
show_ikev2() {
  if ! proto_is_installed ikev2; then proto_status_line ikev2 "IKEv2 (UDP 500/4500)"; pause_return; return; fi
  local show_id show_user show_pass total
  [[ -s "$IKEV2_USER_DB" ]] || { echo -e "${RED}No hay cuentas IKEv2.${NC}"; pause_return; return; }
  awk '{print " [" NR "] Usuario: " $1 " | Exp: " $3}' "$IKEV2_USER_DB"
  read -rp " ID a mostrar: " show_id
  [[ "$show_id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  total=$(wc -l < "$IKEV2_USER_DB")
  (( show_id >= 1 && show_id <= total )) || { echo -e "${RED}ID fuera de rango.${NC}"; pause_return; return; }
  show_user=$(awk -v id="$show_id" 'NR==id{print $1}' "$IKEV2_USER_DB")
  show_pass=$(awk -v id="$show_id" 'NR==id{print $2}' "$IKEV2_USER_DB")
  echo -e "${BLUE}--- Configuración IKEv2 de $show_user (VPN nativa del teléfono) ---${NC}"
  echo -e " Tipo: IKEv2\n Servidor: $DOMAIN\n Usuario: $show_user\n Contraseña: $show_pass"
  echo -e " Android: Ajustes → Red e Internet → VPN → + → IKEv2/IPSec MSCHAPv2"
  echo -e " iPhone: Ajustes → General → VPN → Añadir configuración → IKEv2"
  pause_return
}
add_openconnect() {
  local new_user new_pass days exp_date _limit _snap
  proto_require_installed openconnect || { pause_return; return; }
  echo -e "\n${BLUE}AGREGAR CUENTA OPENCONNECT${NC}"
  read -rp " Nombre de usuario: " new_user
  if ! valid_username "$new_user"; then echo -e "${RED}Error: usuario inválido (letra inicial, 3-32 caracteres, letras/números/_ . -).${NC}"; pause_return; return; fi
  if awk -v u="$new_user" '$1 == u {found=1} END {exit !found}' "$OCSERV_USER_DB" 2>/dev/null; then
    echo -e "\n${RED}Error: El usuario ya existe!${NC}"
    pause_return; return
  fi
  read -rp " Ingresa Contraseña: " new_pass
  if [[ -z "$new_pass" ]]; then echo -e "${RED}Error: La contraseña no puede estar vacía.${NC}"; pause_return; return; fi
  if (( ${#new_pass} < 4 || ${#new_pass} > 64 )); then echo -e "${RED}Error: La contraseña debe tener entre 4 y 64 caracteres.${NC}"; pause_return; return; fi
  if [[ "$new_pass" =~ [[:space:]] ]]; then echo -e "${RED}Error: La contraseña no puede contener espacios.${NC}"; pause_return; return; fi
  if ! confirm_secret "$new_pass" "la contraseña"; then pause_return; return; fi
  read -rp " Validez (Dias): " days
  if ! valid_days "$days"; then echo -e "${RED}Error: Días inválidos (número mayor que 0).${NC}"; pause_return; return; fi
  if ! prompt_conn_limit "Límite de conexiones" 1; then echo -e "${RED}Error: Límite inválido.${NC}"; pause_return; return; fi
  _limit="$PROMPT_CONN_LIMIT"
  exp_date=$(date -d "+${days} days" +"%Y-%m-%d") || { echo -e "${RED}Error: no se pudo calcular la expiración.${NC}"; pause_return; return; }
  nexora_tunnel_lock_acquire /run/lock/openconnect-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de OpenConnect.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  if atomic_append_db "$OCSERV_USER_DB" "$new_user $new_pass $exp_date"; then
    openconnect_limit_set "$new_user" "$_limit"
    /usr/local/bin/ocserv-sync 2>/dev/null || echo -e "${YELLOW}Advertencia: no se pudo aplicar ocserv-sync; la cuenta quedó guardada pero ocserv no la ha cargado.${NC}"
    account_ready "$new_user" "Password" "$new_pass" "$exp_date" "${_limit:-}" "OpenConnect"
    echo -e "${BLUE}--- Configuración del cliente (OpenConnect / AnyConnect) ---${NC}"
    echo -e " Servidor: $DOMAIN:8447\n Usuario: $new_user\n Contraseña: $new_pass"
  else
    echo -e "${RED}Error: no se pudo actualizar la base de usuarios de OpenConnect.${NC}"
  fi
  pause_return
}
del_openconnect() {
  local del_id del_user total _snap
  proto_require_installed openconnect || { pause_return; return; }
  [[ -s "$OCSERV_USER_DB" ]] || { echo -e "${RED}No hay cuentas OpenConnect.${NC}"; pause_return; return; }
  awk '{print " [" NR "] Usuario: " $1 " | Exp: " $3}' "$OCSERV_USER_DB"
  read -rp " ID a eliminar: " del_id
  [[ "$del_id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  total=$(wc -l < "$OCSERV_USER_DB")
  (( del_id >= 1 && del_id <= total )) || { echo -e "${RED}ID fuera de rango.${NC}"; pause_return; return; }
  del_user=$(awk -v id="$del_id" 'NR==id{print $1}' "$OCSERV_USER_DB")
  nexora_tunnel_lock_acquire /run/lock/openconnect-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de OpenConnect.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  if atomic_remove_db_line "$OCSERV_USER_DB" "$del_id"; then
    openconnect_limit_del "$del_user"
    /usr/local/bin/ocserv-sync 2>/dev/null || echo -e "${YELLOW}Advertencia: no se pudo aplicar ocserv-sync; el usuario quedó eliminado pero ocserv no lo ha aplicado.${NC}"
    echo -e "${BLUE}✔ Cuenta OpenConnect eliminada.${NC}"
  else
    echo -e "${RED}Error: no se pudo eliminar la cuenta OpenConnect.${NC}"
  fi
  pause_return
}
extend_openconnect() {
  local ext_id ext_days current_exp base new_exp total _snap
  proto_require_installed openconnect || { pause_return; return; }
  [[ -s "$OCSERV_USER_DB" ]] || { echo -e "${RED}No hay cuentas OpenConnect.${NC}"; pause_return; return; }
  awk '{print " [" NR "] Usuario: " $1 " | Exp: " $3}' "$OCSERV_USER_DB"
  read -rp " ID a extender: " ext_id
  [[ "$ext_id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  total=$(wc -l < "$OCSERV_USER_DB")
  (( ext_id >= 1 && ext_id <= total )) || { echo -e "${RED}ID fuera de rango.${NC}"; pause_return; return; }
  current_exp=$(awk -v id="$ext_id" 'NR==id{print $3}' "$OCSERV_USER_DB")
  read -rp " Días a Agregar: " ext_days
  if ! valid_days "$ext_days"; then echo -e "${RED}Error: Días inválidos (número mayor que 0).${NC}"; pause_return; return; fi
  base="$(date +%Y-%m-%d)"
  if [[ -n "$current_exp" && "$current_exp" > "$base" ]]; then base="$current_exp"; fi
  new_exp=$(date -d "$base +$ext_days days" +%Y-%m-%d) || { echo -e "${RED}Error: no se pudo calcular la nueva expiración.${NC}"; pause_return; return; }
  nexora_tunnel_lock_acquire /run/lock/openconnect-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de OpenConnect.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  if atomic_update_db_line_expiry "$OCSERV_USER_DB" "$ext_id" "$new_exp"; then
    echo -e "${BLUE}✔ Extendido Exitosamente.${NC}\nNueva Expiración: $new_exp"
  else
    echo -e "${RED}Error: no se pudo extender la cuenta.${NC}"
  fi
  pause_return
}
list_openconnect() {
  if ! proto_is_installed openconnect; then proto_status_line openconnect "OpenConnect (TCP 8447)"; pause_return; return; fi
  local today total_active total
  today="$(date +%Y-%m-%d)"
  echo -e "\n${BLUE}CUENTAS OPENCONNECT${NC}"
  if [[ ! -s "$OCSERV_USER_DB" ]]; then echo "  (sin cuentas)"; pause_return; return; fi
  awk '{print " [" NR "] Usuario: " $1 " | Exp: " $3}' "$OCSERV_USER_DB"
  total_active=$(awk -v d="$today" '$3 >= d {c++} END {print c+0}' "$OCSERV_USER_DB" 2>/dev/null || echo 0)
  total=$(wc -l < "$OCSERV_USER_DB")
  echo -e " Total Cuentas Activas: ${YELLOW}${total_active}${NC} de ${total}"
  pause_return
}
show_openconnect() {
  if ! proto_is_installed openconnect; then proto_status_line openconnect "OpenConnect (TCP 8447)"; pause_return; return; fi
  local show_id show_user show_pass total
  [[ -s "$OCSERV_USER_DB" ]] || { echo -e "${RED}No hay cuentas OpenConnect.${NC}"; pause_return; return; }
  awk '{print " [" NR "] Usuario: " $1 " | Exp: " $3}' "$OCSERV_USER_DB"
  read -rp " ID a mostrar: " show_id
  [[ "$show_id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  total=$(wc -l < "$OCSERV_USER_DB")
  (( show_id >= 1 && show_id <= total )) || { echo -e "${RED}ID fuera de rango.${NC}"; pause_return; return; }
  show_user=$(awk -v id="$show_id" 'NR==id{print $1}' "$OCSERV_USER_DB")
  show_pass=$(awk -v id="$show_id" 'NR==id{print $2}' "$OCSERV_USER_DB")
  echo -e "${BLUE}--- Configuración OpenConnect de $show_user (cliente OpenConnect / AnyConnect) ---${NC}"
  echo -e " Servidor: $DOMAIN:8447\n Usuario: $show_user\n Contraseña: $show_pass"
  pause_return
}

# --- HYSTERIA MANAGEMENT FUNCTIONS ---
add_hysteria() {
  local new_pass days exp_date _ztmp _snap _limit
  echo -e "\n${BLUE}AGREGAR USUARIO HYSTERIA${NC}"
  read -rp " Ingresa Contraseña/Cadena de Auth: " new_pass
  if [[ -z "$new_pass" ]]; then echo -e "${RED}Error: La contraseña no puede estar vacía.${NC}"; pause_return; return; fi
  if (( ${#new_pass} < 4 || ${#new_pass} > 64 )); then echo -e "${RED}Error: La contraseña debe tener entre 4 y 64 caracteres.${NC}"; pause_return; return; fi
  if [[ "$new_pass" =~ [[:space:]] ]]; then echo -e "${RED}Error: La contraseña no puede contener espacios.${NC}"; pause_return; return; fi
  if ! confirm_secret "$new_pass" "la contraseña"; then pause_return; return; fi
  if awk -v p="$new_pass" '$1 == p {found=1} END {exit !found}' "$HYST_USER_DB" 2>/dev/null; then
    echo -e "\n${RED}Error: Contraseña ya existe!${NC}"
    pause_return; return
  fi
  read -rp " Validez (Días): " days
  if ! valid_days "$days"; then echo -e "${RED}Error: Días inválidos (número mayor que 0).${NC}"; pause_return; return; fi
  if ! prompt_conn_limit "Límite de conexiones" 1; then echo -e "${RED}Error: Límite inválido.${NC}"; pause_return; return; fi
  _limit="$PROMPT_CONN_LIMIT"
  exp_date=$(date -d "+${days} days" +"%Y-%m-%d") || { echo -e "${RED}Error: no se pudo calcular la expiración.${NC}"; pause_return; return; }
  nexora_tunnel_lock_acquire /run/lock/hysteria-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de Hysteria.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  _ztmp=$(mktemp "${HYST_CONFIG}.XXXXXX.json") || { echo -e "${RED}Error: no se pudo crear el archivo temporal.${NC}"; pause_return; return; }
  if jq --arg p "$new_pass" '.inbounds[0].users += [{"auth_str": $p}]' "$HYST_CONFIG" > "$_ztmp" 2>/dev/null && atomic_install_json "$_ztmp" "$HYST_CONFIG"; then
    if atomic_append_db "$HYST_USER_DB" "$new_pass $new_pass $exp_date"; then
      hysteria_limit_set "$new_pass" "$_limit"
      systemctl restart hysteria-server 2>/dev/null || echo -e "${YELLOW}Advertencia: no se pudo reiniciar hysteria; la cuenta quedó guardada pero el servicio no la ha cargado.${NC}"
      account_ready "$new_pass" "Password" "$new_pass" "$exp_date" "${_limit:-}" "Hysteria"
    else
      cp -p "$HYST_CONFIG.backup" "$HYST_CONFIG" 2>/dev/null || true
      echo -e "${RED}Error: no se pudo actualizar la base de usuarios de Hysteria; se restauró la configuración anterior.${NC}"
    fi
  else
    rm -f "$_ztmp"
    echo -e "${RED}Error: no se pudo actualizar la configuración de Hysteria (se conserva la anterior).${NC}"
  fi
  pause_return
}

del_hysteria() {
  local del_id del_pass total _ztmp _snap
  [[ -s "$HYST_USER_DB" ]] || { echo -e "${RED}No hay usuarios Hysteria.${NC}"; pause_return; return; }
  awk '{print " [" NR "] Contraseña: " $1 " | Exp: " $3}' "$HYST_USER_DB"
  read -rp " ID a eliminar: " del_id
  [[ "$del_id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  total=$(wc -l < "$HYST_USER_DB")
  (( del_id >= 1 && del_id <= total )) || { echo -e "${RED}ID fuera de rango.${NC}"; pause_return; return; }
  del_pass=$(awk -v id="$del_id" 'NR==id{print $1}' "$HYST_USER_DB")
  nexora_tunnel_lock_acquire /run/lock/hysteria-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de Hysteria.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  _ztmp=$(mktemp "${HYST_CONFIG}.XXXXXX.json") || { echo -e "${RED}Error: no se pudo crear el archivo temporal.${NC}"; pause_return; return; }
  if jq --arg p "$del_pass" '.inbounds[0].users |= map(select(.auth_str != $p))' "$HYST_CONFIG" > "$_ztmp" 2>/dev/null && atomic_install_json "$_ztmp" "$HYST_CONFIG"; then
    if atomic_remove_db_line "$HYST_USER_DB" "$del_id"; then
      hysteria_limit_del "$del_pass"
      systemctl restart hysteria-server 2>/dev/null || echo -e "${YELLOW}Advertencia: no se pudo reiniciar hysteria; el usuario quedó eliminado de la configuración pero el servicio no lo ha aplicado.${NC}"
      echo -e "${BLUE}✔ Usuario Hysteria eliminado.${NC}"
    else
      cp -p "$HYST_CONFIG.backup" "$HYST_CONFIG" 2>/dev/null || true
      echo -e "${RED}Error: no se pudo actualizar la base de usuarios de Hysteria; se restauró la configuración anterior.${NC}"
    fi
  else
    rm -f "$_ztmp"
    echo -e "${RED}Error: no se pudo actualizar la configuración de Hysteria (se conserva la anterior).${NC}"
  fi
  pause_return
}

extend_hysteria() {
  local ext_id ext_pass ext_days current_exp base new_exp total _snap
  [[ -s "$HYST_USER_DB" ]] || { echo -e "${RED}No hay usuarios Hysteria.${NC}"; pause_return; return; }
  awk '{print " [" NR "] Contraseña: " $1 " | Exp: " $3}' "$HYST_USER_DB"
  read -rp " ID a extender: " ext_id
  [[ "$ext_id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  total=$(wc -l < "$HYST_USER_DB")
  (( ext_id >= 1 && ext_id <= total )) || { echo -e "${RED}ID fuera de rango.${NC}"; pause_return; return; }
  ext_pass=$(awk -v id="$ext_id" 'NR==id{print $1}' "$HYST_USER_DB")
  current_exp=$(awk -v id="$ext_id" 'NR==id{print $3}' "$HYST_USER_DB")
  read -rp " Días a Agregar: " ext_days
  if ! valid_days "$ext_days"; then echo -e "${RED}Error: Días inválidos (número mayor que 0).${NC}"; pause_return; return; fi
  base="$(date +%Y-%m-%d)"
  if [[ -n "$current_exp" && "$current_exp" > "$base" ]]; then base="$current_exp"; fi
  new_exp=$(date -d "$base +$ext_days days" +%Y-%m-%d) || { echo -e "${RED}Error: no se pudo calcular la nueva expiración.${NC}"; pause_return; return; }
  nexora_tunnel_lock_acquire /run/lock/hysteria-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de Hysteria.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  if atomic_update_db_line_expiry "$HYST_USER_DB" "$ext_id" "$new_exp"; then
    echo -e "${BLUE}✔ Extendido Exitosamente.${NC}\nNueva Expiración: $new_exp"
  else
    echo -e "${RED}Error: no se pudo extender la cuenta.${NC}"
  fi
  pause_return
}

list_hysteria() {
  local today total_active total
  today="$(date +%Y-%m-%d)"
  echo -e "\n${BLUE}USUARIOS HYSTERIA${NC}"
  if [[ ! -s "$HYST_USER_DB" ]]; then echo "  (sin usuarios)"; pause_return; return; fi
  awk '{print " [" NR "] Contraseña: " $2 " | Exp: " $3}' "$HYST_USER_DB"
  total_active=$(awk -v d="$today" '$3 >= d {c++} END {print c+0}' "$HYST_USER_DB" 2>/dev/null || echo 0)
  total=$(wc -l < "$HYST_USER_DB")
  echo -e " Total Usuarios Activos: ${YELLOW}${total_active}${NC} de ${total}"
  pause_return
}

speed_hysteria() {
    clear
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    echo -e "                 ${BOLD}EDITAR VELOCIDADES SUBIDA/BAJADA${NC}"
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    current_up=$(jq -r '.inbounds[0].up_mbps' "$HYST_CONFIG" 2>/dev/null || echo "100")
    current_down=$(jq -r '.inbounds[0].down_mbps' "$HYST_CONFIG" 2>/dev/null || echo "100")
    echo -e " Subida Actual:    ${YELLOW}${current_up} Mbps${NC}"
    echo -e " Bajada Actual:    ${YELLOW}${current_down} Mbps${NC}\n"
    read -rp " Ingresa Nueva Velocidad de Subida (Mbps): " new_up
    read -rp " Ingresa Nueva Velocidad de Bajada (Mbps): " new_down
    if [[ "$new_up" =~ ^[0-9]+$ ]] && [[ "$new_down" =~ ^[0-9]+$ ]]; then
        if [[ "$new_up" == "$current_up" && "$new_down" == "$current_down" ]]; then
            echo -e "\n${YELLOW}Sin cambios: las velocidades ya son esas.${NC}"
        else
            nexora_tunnel_lock_acquire /run/lock/hysteria-config.lock || { echo -e "\n${RED}Error: no se pudo bloquear la configuración de Hysteria.${NC}"; pause_return; return; }
            trap 'nexora_tunnel_lock_release' RETURN
            _htmp=$(mktemp "${HYST_CONFIG}.XXXXXX.json") || { echo -e "\n${RED}Error: no se pudo crear el archivo temporal.${NC}"; pause_return; return; }
            if jq ".inbounds[0].up_mbps = $new_up | .inbounds[0].down_mbps = $new_down" "$HYST_CONFIG" > "$_htmp" 2>/dev/null && atomic_install_json "$_htmp" "$HYST_CONFIG"; then
                systemctl restart hysteria-server 2>/dev/null || echo -e "${YELLOW}Advertencia: no se pudo reiniciar hysteria.${NC}"
                echo -e "\n${BLUE}✔ ¡Velocidades actualizadas exitosamente!${NC}"
            else
                rm -f "$_htmp"
                echo -e "\n${RED}Error: no se pudo actualizar la configuración de Hysteria (se conserva la anterior).${NC}"
            fi
        fi
    else echo -e "\n${RED}Entrada inválida. Solo números.${NC}"; fi
    pause_return
}

change_obfs_hysteria() {
    clear
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    echo -e "                 ${BOLD}CAMBIAR OBFS DE HYSTERIA${NC}"
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    current_obfs=$(jq -r '.inbounds[0].obfs' "$HYST_CONFIG" 2>/dev/null || echo "NexoraTunnel")
    echo -e " Obfs Actual: ${YELLOW}${current_obfs}${NC}\n"
    read -rp " Ingresa Nuevo Obfs: " new_obfs
    if [ -n "$new_obfs" ]; then
        if [[ "$new_obfs" == "$current_obfs" ]]; then
            echo -e "\n${YELLOW}Sin cambios: el obfs ya es ese.${NC}"
        else
            nexora_tunnel_lock_acquire /run/lock/hysteria-config.lock || { echo -e "\n${RED}Error: no se pudo bloquear la configuración de Hysteria.${NC}"; pause_return; return; }
            trap 'nexora_tunnel_lock_release' RETURN
            _htmp=$(mktemp "${HYST_CONFIG}.XXXXXX.json") || { echo -e "\n${RED}Error: no se pudo crear el archivo temporal.${NC}"; pause_return; return; }
            if jq --arg o "$new_obfs" '.inbounds[0].obfs = $o' "$HYST_CONFIG" > "$_htmp" 2>/dev/null && atomic_install_json "$_htmp" "$HYST_CONFIG"; then
                systemctl restart hysteria-server 2>/dev/null || echo -e "${YELLOW}Advertencia: no se pudo reiniciar hysteria.${NC}"
                echo -e "\n${BLUE}✔ ¡Obfs actualizado exitosamente a: $new_obfs!${NC}"
            else
                rm -f "$_htmp"
                echo -e "\n${RED}Error: no se pudo actualizar la configuración de Hysteria (se conserva la anterior).${NC}"
            fi
        fi
    else echo -e "\n${RED}Acción cancelada.${NC}"; fi
    pause_return
}

# --- HYSTERIA 2 MANAGEMENT FUNCTIONS ---
# --- Hysteria 2: port hopping (UDP 52000-56000 -> puerto de Hysteria 2) ---
# El cliente cambia de puerto UDP dentro del rango cada pocos segundos, lo
# que esquiva el bloqueo/estrangulamiento por puerto de algunas redes.
# Rango libre: ZiVPN usa 6000-19999, Hysteria 1 20000-50000 y WireGuard
# 51820. El enlace lleva mport=52000-56000 (lo lee la app Nexora).
HY2_HOP_RANGE="52000-56000"
hy2_hop_write_files() {
  install -d -m 755 /usr/local/libexec
cat <<'EOF_HY2_HOP' > /usr/local/libexec/nexora-hy2-hop
#!/bin/bash
# nexora-hy2-hop add|del — DNAT UDP 52000-56000 al puerto de Hysteria 2.
set -u
RANGE="52000:56000"
PORT=$(sed -n 's/^[[:space:]]*"listen":[[:space:]]*"[^"]*:\([0-9][0-9]*\)".*/\1/p' /etc/hysteria2/config.json 2>/dev/null | head -n1)
PORT="${PORT:-36713}"
IFACE=$(ip -4 route ls 2>/dev/null | awk '$1 == "default" { for (i = 1; i < NF; i++) if ($i == "dev") { print $(i + 1); exit } }')
[ -n "$IFACE" ] || { echo "nexora-hy2-hop: sin interfaz por defecto" >&2; exit 1; }
rule=(PREROUTING -i "$IFACE" -p udp --dport "$RANGE" -m comment --comment nexora-hy2-hop -j DNAT --to-destination ":$PORT")
case "${1:-add}" in
  add) iptables -t nat -C "${rule[@]}" 2>/dev/null || iptables -t nat -A "${rule[@]}" ;;
  del) while iptables -t nat -D "${rule[@]}" 2>/dev/null; do :; done ;;
  *) echo "uso: nexora-hy2-hop add|del" >&2; exit 2 ;;
esac
EOF_HY2_HOP
  chmod 755 /usr/local/libexec/nexora-hy2-hop
cat <<'EOF_HY2_HOP_UNIT' > /etc/systemd/system/nexora-hy2-hop.service
[Unit]
Description=Nexora Tunnel: port hopping de Hysteria 2 (UDP 52000-56000)
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/libexec/nexora-hy2-hop add
ExecStop=/usr/local/libexec/nexora-hy2-hop del

[Install]
WantedBy=multi-user.target
EOF_HY2_HOP_UNIT
}
hy2_hop_enabled() { systemctl is-enabled --quiet nexora-hy2-hop 2>/dev/null; }
hy2_hop_toggle() {
  local ans=""
  proto_require_installed hysteria2 || { pause_return; return; }
  if hy2_hop_enabled; then
    echo -e "  Port hopping: ${BLUE}activo${NC} (UDP ${HY2_HOP_RANGE} → ${HYST2_PORT})"
    read -rp "  ¿Desactivarlo? Los clientes con mport deberán reimportar el enlace [s/N]: " ans
    [[ "$ans" =~ ^[SsYy]$ ]] || return 0
    systemctl disable --now nexora-hy2-hop >/dev/null 2>&1 || true
    echo -e "${BLUE}✔ Port hopping desactivado.${NC}"
  else
    echo -e "  Port hopping: ${YELLOW}inactivo${NC}"
    echo -e "  El cliente salta entre los puertos UDP ${HY2_HOP_RANGE}; ayuda en redes que"
    echo -e "  limitan o bloquean un puerto UDP fijo. Los enlaces nuevos llevarán mport."
    read -rp "  ¿Activarlo? [S/n]: " ans
    [[ "$ans" =~ ^[Nn]$ ]] && return 0
    hy2_hop_write_files
    systemctl daemon-reload >/dev/null 2>&1 || true
    if systemctl enable --now nexora-hy2-hop >/dev/null 2>&1; then
      echo -e "${BLUE}✔ Port hopping activo. Vuelve a compartir los enlaces de Hysteria 2.${NC}"
    else
      echo -e "${RED}Error: no se pudo aplicar la regla (journalctl -u nexora-hy2-hop).${NC}"
    fi
  fi
  pause_return
}

print_hysteria2_link() {
  local user="$1" token="$2" encoded_token encoded_obfs insecure
  encoded_token=$(jq -nr --arg v "$token" '$v|@uri')
  encoded_obfs=$(jq -nr --arg v "$(jq -r '.obfs.salamander.password' "$HYST2_CONFIG")" '$v|@uri')
  insecure="1"
  local hop=""
  hy2_hop_enabled && hop="&mport=${HY2_HOP_RANGE}"
  echo "hysteria2://${encoded_token}@${DOMAIN}:${HYST2_PORT}?insecure=${insecure}&sni=${DOMAIN}&obfs=salamander&obfs-password=${encoded_obfs}${hop}#${user}-HY2"
}

add_hysteria2() {
    clear
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    echo -e "                 ${BOLD}CREAR CUENTA HYSTERIA 2${NC}"
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    read -rp " Usuario: " user
    [[ "$user" =~ ^[A-Za-z0-9._-]+$ ]] || { echo -e "\n${RED}Usuario inválido.${NC}"; pause_return; return; }
    if awk -v u="$user" '$1 == u {found=1} END {exit !found}' "$HYST2_USER_DB" 2>/dev/null; then
        echo -e "\n${RED}El usuario ya existe.${NC}"; pause_return; return
    fi
    read -rp " Validez (Días): " days
    [[ "$days" =~ ^[0-9]+$ ]] && [ "$days" -gt 0 ] || { echo -e "\n${RED}Validez inválida.${NC}"; pause_return; return; }
    if ! prompt_conn_limit "Límite de conexiones" 1; then echo -e "\n${RED}Límite inválido.${NC}"; pause_return; return; fi
    _h2_limit="$PROMPT_CONN_LIMIT"

    read -rp " ¿Usar un token/UUID personalizado (ej. el mismo que ya usas en V2Ray)? (y/N): " custom_token_prompt
    if [[ "$custom_token_prompt" =~ ^[Yy]$ ]]; then
        read -rp " Ingresa el token/UUID personalizado: " token
        if [[ -z "$token" ]] || [[ "$token" =~ [[:space:]] ]]; then
            echo -e "\n${RED}Token inválido: no puede estar vacío ni contener espacios.${NC}"; pause_return; return
        fi
        if ! confirm_secret "$token" "el token"; then pause_return; return; fi
        if awk -v t="$token" '$2 == t {found=1} END {exit !found}' "$HYST2_USER_DB" 2>/dev/null; then
            echo -e "\n${RED}Ese token ya está en uso por otro usuario de Hysteria 2.${NC}"; pause_return; return
        fi
    else
        token=$(cat /proc/sys/kernel/random/uuid)
    fi

    exp=$(date -d "+${days} days" +%Y-%m-%d)
    nexora_tunnel_lock_acquire /run/lock/hysteria2-config.lock || { echo -e "\n${RED}Error: no se pudo bloquear la base de Hysteria 2.${NC}"; pause_return; return; }
    trap 'nexora_tunnel_lock_release' RETURN
    _h2_snap=$(backup_snapshot_quiet) || { echo -e "\n${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
    echo -e "Respaldo previo: ${_h2_snap} (restaurar: tar -xzf ${_h2_snap} -C /)"
    if ! atomic_append_db "$HYST2_USER_DB" "$user $token $exp"; then
        echo -e "\n${RED}Error: no se pudo guardar la cuenta Hysteria 2.${NC}"; pause_return; return
    fi
    hysteria2_limit_set "$user" "$_h2_limit"
    account_ready "$user" "Token" "$token" "$exp" "${_h2_limit:-}" "Hysteria 2"
    echo -e "• Port: ${HYST2_PORT} UDP\n"
    print_hysteria2_link "$user" "$token"
    pause_return
}

del_hysteria2() {
    clear
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    echo -e "                 ${BOLD}ELIMINAR USUARIO HYSTERIA 2${NC}"
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    [ -s "$HYST2_USER_DB" ] || { echo "No se encontraron usuarios Hysteria 2."; pause_return; return; }
    nl -w2 -s'. ' "$HYST2_USER_DB"
    read -rp " ID de usuario a eliminar: " id
    [[ "$id" =~ ^[0-9]+$ ]] || { echo -e "\n${RED}ID inválido.${NC}"; pause_return; return; }
    user=$(sed -n "${id}p" "$HYST2_USER_DB" | awk '{print $1}')
    [ -n "$user" ] || { echo -e "\n${RED}ID no encontrado.${NC}"; pause_return; return; }
    nexora_tunnel_lock_acquire /run/lock/hysteria2-config.lock || { echo -e "\n${RED}Error: no se pudo bloquear la base de Hysteria 2.${NC}"; pause_return; return; }
    trap 'nexora_tunnel_lock_release' RETURN
    _h2_snap=$(backup_snapshot_quiet) || { echo -e "\n${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
    echo -e "Respaldo previo: ${_h2_snap} (restaurar: tar -xzf ${_h2_snap} -C /)"
    if ! atomic_remove_db_line "$HYST2_USER_DB" "$id"; then
        echo -e "\n${RED}Error: no se pudo eliminar el usuario Hysteria 2.${NC}"; pause_return; return
    fi
    hysteria2_limit_del "$user"
    echo -e "\n${BLUE}✔ Usuario Hysteria 2 '$user' eliminado.${NC}"
    pause_return
}

extend_hysteria2() {
    clear
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    echo -e "                 ${BOLD}EXTENDER USUARIO HYSTERIA 2${NC}"
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    [ -s "$HYST2_USER_DB" ] || { echo "No se encontraron usuarios Hysteria 2."; pause_return; return; }
    nl -w2 -s'. ' "$HYST2_USER_DB"
    read -rp " ID de usuario a renovar: " id
    [[ "$id" =~ ^[0-9]+$ ]] || { echo -e "\n${RED}ID inválido.${NC}"; pause_return; return; }
    line=$(sed -n "${id}p" "$HYST2_USER_DB")
    user=$(awk '{print $1}' <<< "$line"); token=$(awk '{print $2}' <<< "$line"); old_exp=$(awk '{print $3}' <<< "$line")
    [ -n "$user" ] || { echo -e "\n${RED}ID no encontrado.${NC}"; pause_return; return; }
    read -rp " Días a agregar: " days
    [[ "$days" =~ ^[0-9]+$ ]] && [ "$days" -gt 0 ] || { echo -e "\n${RED}Validez inválida.${NC}"; pause_return; return; }
    base="$old_exp"; [ "$old_exp" \< "$(date +%Y-%m-%d)" ] && base="$(date +%Y-%m-%d)"
    new_exp=$(date -d "$base +${days} days" +%Y-%m-%d)
    nexora_tunnel_lock_acquire /run/lock/hysteria2-config.lock || { echo -e "\n${RED}Error: no se pudo bloquear la base de Hysteria 2.${NC}"; pause_return; return; }
    trap 'nexora_tunnel_lock_release' RETURN
    _h2_snap=$(backup_snapshot_quiet) || { echo -e "\n${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
    echo -e "Respaldo previo: ${_h2_snap} (restaurar: tar -xzf ${_h2_snap} -C /)"
    if ! atomic_update_db_line_expiry "$HYST2_USER_DB" "$id" "$new_exp"; then
        echo -e "\n${RED}Error: no se pudo renovar el usuario Hysteria 2.${NC}"; pause_return; return
    fi
    echo -e "\n${BLUE}✔ Usuario Hysteria 2 renovado hasta $new_exp.${NC}"
    pause_return
}

list_hysteria2() {
    clear
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    echo -e "                 ${BOLD}LISTA DE USUARIOS HYSTERIA 2${NC}"
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    if [ -s "$HYST2_USER_DB" ]; then nl -w2 -s'. ' "$HYST2_USER_DB"; else echo "No se encontraron usuarios."; fi
    pause_return
}

show_hysteria2() {
    clear
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    echo -e "                 ${BOLD}ENLACE HYSTERIA 2${NC}"
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    [ -s "$HYST2_USER_DB" ] || { echo "No se encontraron usuarios Hysteria 2."; pause_return; return; }
    nl -w2 -s'. ' "$HYST2_USER_DB"
    read -rp " ID de usuario: " id
  [[ "$id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
    line=$(sed -n "${id}p" "$HYST2_USER_DB")
    user=$(awk '{print $1}' <<< "$line"); token=$(awk '{print $2}' <<< "$line")
    [ -n "$user" ] || { echo -e "\n${RED}ID no encontrado.${NC}"; pause_return; return; }
    echo
    print_hysteria2_link "$user" "$token"
    pause_return
}

print_tuic_link() {
  local user="$1" uuid="$2" password="$3" encoded_uuid encoded_pass insecure_param
  encoded_uuid=$(jq -nr --arg v "$uuid" '$v|@uri')
  encoded_pass=$(jq -nr --arg v "$password" '$v|@uri')
  insecure_param=""
  if [ "$XRAY_INSECURE" = "1" ]; then insecure_param="&allow_insecure=1"; fi
  echo "tuic://${encoded_uuid}:${encoded_pass}@${DOMAIN}:${TUIC_PORT}?sni=${DOMAIN}&alpn=h3&congestion_control=bbr${insecure_param}#${user}-TUIC"
}
tuic_sync_or_rollback() {
  [[ -x /usr/local/libexec/tuic-sync-config ]] || return 1
  /usr/local/libexec/tuic-sync-config && [[ -s "$TUIC_CONFIG" ]]
}
add_tuic() {
    clear
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    echo -e "                 ${BOLD}CREAR CUENTA TUIC${NC}"
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    proto_require_installed tuic || { pause_return; return; }
    read -rp " Usuario: " user
    [[ "$user" =~ ^[A-Za-z0-9._-]+$ ]] || { echo -e "\n${RED}Usuario inválido.${NC}"; pause_return; return; }
    if awk -v u="$user" '$1 == u {found=1} END {exit !found}' "$TUIC_USER_DB" 2>/dev/null; then
        echo -e "\n${RED}El usuario ya existe.${NC}"; pause_return; return
    fi
    read -rp " Validez (Días): " days
    [[ "$days" =~ ^[0-9]+$ ]] && [ "$days" -gt 0 ] || { echo -e "\n${RED}Validez inválida.${NC}"; pause_return; return; }
    if ! prompt_conn_limit "Límite de conexiones" 1; then echo -e "\n${RED}Límite inválido.${NC}"; pause_return; return; fi
    _tuic_limit="$PROMPT_CONN_LIMIT"
    read -rp " ¿Usar un UUID personalizado (ej. el mismo que ya usas en V2Ray)? (y/N): " custom_uuid_prompt
    if [[ "$custom_uuid_prompt" =~ ^[Yy]$ ]]; then
        read -rp " Ingresa el UUID personalizado: " uuid
        if ! [[ "$uuid" =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]]; then
            echo -e "\n${RED}UUID inválido: debe tener formato 8-4-4-4-12 hexadecimal.${NC}"; pause_return; return
        fi
        if ! confirm_secret "$uuid" "el UUID"; then pause_return; return; fi
        if awk -v u="$uuid" '$2 == u {found=1} END {exit !found}' "$TUIC_USER_DB" 2>/dev/null; then
            echo -e "\n${RED}Ese UUID ya está en uso por otro usuario de TUIC.${NC}"; pause_return; return
        fi
    else
        uuid=$(cat /proc/sys/kernel/random/uuid)
    fi
    read -rp " ¿Usar una contraseña personalizada? (y/N): " custom_pass_prompt
    if [[ "$custom_pass_prompt" =~ ^[Yy]$ ]]; then
        read -rp " Ingresa la contraseña: " password
        if [[ -z "$password" ]] || [[ "$password" =~ [[:space:]] ]]; then
            echo -e "\n${RED}Contraseña inválida: no puede estar vacía ni contener espacios.${NC}"; pause_return; return
        fi
        if ! confirm_secret "$password" "la contraseña"; then pause_return; return; fi
    else
        password=$(openssl rand -hex 16 2>/dev/null || head -c 18 /dev/urandom | od -An -tx1 | tr -d ' \n')
    fi
    exp=$(date -d "+${days} days" +%Y-%m-%d)
    nexora_tunnel_lock_acquire /run/lock/tuic-config.lock || { echo -e "\n${RED}Error: no se pudo bloquear la base de TUIC.${NC}"; pause_return; return; }
    trap 'nexora_tunnel_lock_release' RETURN
    _tuic_snap=$(backup_snapshot_quiet) || { echo -e "\n${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
    echo -e "Respaldo previo: ${_tuic_snap} (restaurar: tar -xzf ${_tuic_snap} -C /)"
    if ! tuic_atomic_append_db "$TUIC_USER_DB" "$user $uuid $password $exp"; then
        echo -e "\n${RED}Error: no se pudo guardar la cuenta TUIC.${NC}"; pause_return; return
    fi
    tuic_limit_set "$user" "$_tuic_limit"
    if ! tuic_sync_or_rollback; then
        _tuic_total=$(wc -l < "$TUIC_USER_DB" 2>/dev/null || echo 0)
        tuic_atomic_remove_db_line "$TUIC_USER_DB" "$_tuic_total" 2>/dev/null || true
        echo -e "\n${RED}Error: no se pudo actualizar la configuración de TUIC; la cuenta no se guardó.${NC}"; pause_return; return
    fi
    systemctl restart tuic-server 2>/dev/null || echo -e "${YELLOW}Advertencia: no se pudo reiniciar tuic-server; la cuenta quedó guardada pero el servicio no la ha cargado.${NC}"
    account_ready "$user" "Password" "$password" "$exp" "${_tuic_limit:-}" "TUIC"
    echo -e "🆔 ${BOLD}UUID:${NC} $uuid"
    echo -e "• Port: ${TUIC_PORT} UDP\n"
    print_tuic_link "$user" "$uuid" "$password"
    pause_return
}
del_tuic() {
    clear
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    echo -e "                 ${BOLD}ELIMINAR USUARIO TUIC${NC}"
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    proto_require_installed tuic || { pause_return; return; }
    [ -s "$TUIC_USER_DB" ] || { echo "No se encontraron usuarios TUIC."; pause_return; return; }
    nl -w2 -s'. ' "$TUIC_USER_DB"
    read -rp " ID de usuario a eliminar: " id
    [[ "$id" =~ ^[0-9]+$ ]] || { echo -e "\n${RED}ID inválido.${NC}"; pause_return; return; }
    user=$(sed -n "${id}p" "$TUIC_USER_DB" | awk '{print $1}')
    [ -n "$user" ] || { echo -e "\n${RED}ID no encontrado.${NC}"; pause_return; return; }
    del_line=$(sed -n "${id}p" "$TUIC_USER_DB")
    nexora_tunnel_lock_acquire /run/lock/tuic-config.lock || { echo -e "\n${RED}Error: no se pudo bloquear la base de TUIC.${NC}"; pause_return; return; }
    trap 'nexora_tunnel_lock_release' RETURN
    _tuic_snap=$(backup_snapshot_quiet) || { echo -e "\n${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
    echo -e "Respaldo previo: ${_tuic_snap} (restaurar: tar -xzf ${_tuic_snap} -C /)"
    if ! tuic_atomic_remove_db_line "$TUIC_USER_DB" "$id"; then
        echo -e "\n${RED}Error: no se pudo eliminar el usuario TUIC.${NC}"; pause_return; return
    fi
    tuic_limit_del "$user"
    if ! tuic_sync_or_rollback; then
        tuic_atomic_append_db "$TUIC_USER_DB" "$del_line" 2>/dev/null || true
        echo -e "\n${RED}Error: no se pudo actualizar la configuración de TUIC; el usuario quedó restaurado en la base.${NC}"; pause_return; return
    fi
    systemctl restart tuic-server 2>/dev/null || echo -e "${YELLOW}Advertencia: no se pudo reiniciar tuic-server; el usuario quedó eliminado de la configuración pero el servicio no lo ha aplicado.${NC}"
    echo -e "\n${BLUE}✔ Usuario TUIC '$user' eliminado.${NC}"
    pause_return
}
extend_tuic() {
    clear
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    echo -e "                 ${BOLD}EXTENDER USUARIO TUIC${NC}"
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    proto_require_installed tuic || { pause_return; return; }
    [ -s "$TUIC_USER_DB" ] || { echo "No se encontraron usuarios TUIC."; pause_return; return; }
    nl -w2 -s'. ' "$TUIC_USER_DB"
    read -rp " ID de usuario a renovar: " id
    [[ "$id" =~ ^[0-9]+$ ]] || { echo -e "\n${RED}ID inválido.${NC}"; pause_return; return; }
    line=$(sed -n "${id}p" "$TUIC_USER_DB")
    user=$(awk '{print $1}' <<< "$line"); uuid=$(awk '{print $2}' <<< "$line"); password=$(awk '{print $3}' <<< "$line"); old_exp=$(awk '{print $4}' <<< "$line")
    [ -n "$user" ] || { echo -e "\n${RED}ID no encontrado.${NC}"; pause_return; return; }
    read -rp " Días a agregar: " days
    [[ "$days" =~ ^[0-9]+$ ]] && [ "$days" -gt 0 ] || { echo -e "\n${RED}Validez inválida.${NC}"; pause_return; return; }
    base="$old_exp"; [ "$old_exp" \< "$(date +%Y-%m-%d)" ] && base="$(date +%Y-%m-%d)"
    new_exp=$(date -d "$base +${days} days" +%Y-%m-%d)
    nexora_tunnel_lock_acquire /run/lock/tuic-config.lock || { echo -e "\n${RED}Error: no se pudo bloquear la base de TUIC.${NC}"; pause_return; return; }
    trap 'nexora_tunnel_lock_release' RETURN
    _tuic_snap=$(backup_snapshot_quiet) || { echo -e "\n${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
    echo -e "Respaldo previo: ${_tuic_snap} (restaurar: tar -xzf ${_tuic_snap} -C /)"
    if ! tuic_atomic_update_db_line_expiry "$TUIC_USER_DB" "$id" "$new_exp"; then
        echo -e "\n${RED}Error: no se pudo renovar el usuario TUIC.${NC}"; pause_return; return
    fi
    echo -e "\n${BLUE}✔ Usuario TUIC renovado hasta $new_exp.${NC}"
    pause_return
}
list_tuic() {
    if ! proto_is_installed tuic; then proto_status_line tuic "TUIC (UDP 443)"; pause_return; return; fi
    clear
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    echo -e "                 ${BOLD}LISTA DE USUARIOS TUIC${NC}"
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    if [ -s "$TUIC_USER_DB" ]; then nl -w2 -s'. ' "$TUIC_USER_DB"; else echo "No se encontraron usuarios."; fi
    pause_return
}
show_tuic() {
    if ! proto_is_installed tuic; then proto_status_line tuic "TUIC (UDP 443)"; pause_return; return; fi
    clear
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    echo -e "                 ${BOLD}ENLACE TUIC${NC}"
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    [ -s "$TUIC_USER_DB" ] || { echo "No se encontraron usuarios TUIC."; pause_return; return; }
    nl -w2 -s'. ' "$TUIC_USER_DB"
    read -rp " ID de usuario: " id
  [[ "$id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
    line=$(sed -n "${id}p" "$TUIC_USER_DB")
    user=$(awk '{print $1}' <<< "$line"); uuid=$(awk '{print $2}' <<< "$line"); password=$(awk '{print $3}' <<< "$line")
    [ -n "$user" ] || { echo -e "\n${RED}ID no encontrado.${NC}"; pause_return; return; }
    echo
    print_tuic_link "$user" "$uuid" "$password"
    pause_return
}

# --- MTPROTO MANAGEMENT FUNCTIONS ---
# MTProto no tiene cuentas por usuario: un solo secreto compartido.
print_mtproto_link() {
  local secret="$1"
  echo "tg://proxy?server=${DOMAIN}&port=${MTPROTO_PORT}&secret=${secret}"
}

show_mtproto() {
  local secret=""
  clear
  echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
  echo -e "                 ${BOLD}ENLACE Y SECRETO MTPROTO${NC}"
  echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
  if ! proto_is_installed mtproto; then proto_status_line mtproto "MTProto (TCP 8444)"; pause_return; return; fi
  secret="$(cat "$MTPROTO_SECRET_FILE")"
  echo -e " Servidor: ${YELLOW}${DOMAIN}:${MTPROTO_PORT}${NC}"
  echo -e " Secreto (visible): ${YELLOW}${secret}${NC}"
  echo
  print_mtproto_link "$secret"
  echo -e "\n${YELLOW}MTProto no tiene cuentas por usuario: quien tenga el enlace puede usar el proxy.${NC}"
  pause_return
}

regenerate_mtproto() {
  local new_secret=""
  proto_require_installed mtproto || { pause_return; return; }
  clear
  echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
  echo -e "                 ${BOLD}REGENERAR SECRETO MTPROTO${NC}"
  echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
  echo -e "${YELLOW}El secreto anterior dejará de funcionar de inmediato.${NC}"
  read -rp "¿Regenerar el secreto MTProto? [y/N]: " _ans
  [[ "$_ans" =~ ^[Yy]$ ]] || { echo "Acción cancelada."; pause_return; return; }
  command -v mtg >/dev/null 2>&1 || { echo -e "${RED}El binario mtg no está instalado.${NC}"; pause_return; return; }
  new_secret="$(mtg generate-secret --hex "$DOMAIN" 2>/dev/null)" || { echo -e "${RED}Error: no se pudo generar el secreto.${NC}"; pause_return; return; }
  [[ -n "$new_secret" ]] || { echo -e "${RED}Error: mtg devolvió un secreto vacío.${NC}"; pause_return; return; }
  nexora_tunnel_lock_acquire /run/lock/mtproto-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de MTProto.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  printf '%s\n' "$new_secret" > "$MTPROTO_SECRET_FILE" || { echo -e "${RED}Error: no se pudo guardar el secreto.${NC}"; pause_return; return; }
  chmod 600 "$MTPROTO_SECRET_FILE" 2>/dev/null || true
  systemctl restart mtproto.service 2>/dev/null || echo -e "${YELLOW}Advertencia: no se pudo reiniciar mtproto; el secreto quedó guardado pero el servicio no lo ha cargado.${NC}"
  echo -e "\n${BLUE}✔ Secreto MTProto regenerado.${NC}"
  echo -e " Secreto nuevo (visible): ${YELLOW}${new_secret}${NC}"
  echo
  print_mtproto_link "$new_secret"
  pause_return
}

# --- NAÏVEPROXY MANAGEMENT FUNCTIONS ---
rebuild_naiveproxy_caddyfile() {
  # Regenera el Caddyfile desde users.txt (un basic_auth por usuario) y
  # lo valida con `caddy validate` antes de instalarlo. Devuelve 1 y
  # conserva el Caddyfile anterior si la validación falla.
  local _tmp="" _probe="" _u="" _p=""
  [[ -s "$NAIVE_USER_DB" ]] || { echo "NaïveProxy necesita al menos un usuario." >&2; return 1; }
  [[ -s "$NAIVE_PROBE_FILE" ]] || { echo "Falta el dominio señuelo de NaïveProxy ($NAIVE_PROBE_FILE)." >&2; return 1; }
  command -v caddy-naive >/dev/null 2>&1 || { echo "El binario caddy-naive no está instalado." >&2; return 1; }
  _tmp=$(mktemp "${NAIVE_CONFIG}.XXXXXX") || return 1
  _probe="$(cat "$NAIVE_PROBE_FILE")"
  {
    printf '{\n\tadmin off\n\tauto_https off\n}\n'
    printf ':%s {\n' "$NAIVE_PORT"
    printf '\ttls /etc/xray/xray.crt /etc/xray/xray.key\n'
    printf '\troute {\n'
    printf '\t\tforward_proxy {\n'
    while read -r _u _p _exp; do
      [[ -n "$_u" && -n "$_p" ]] || continue
      printf '\t\t\tbasic_auth %s %s\n' "$_u" "$_p"
    done < "$NAIVE_USER_DB"
    printf '\t\t\thide_ip\n'
    printf '\t\t\thide_via\n'
    printf '\t\t\tprobe_resistance %s\n' "$_probe"
    printf '\t\t}\n'
    printf '\t\tfile_server {\n'
    printf '\t\t\troot /var/www/naiveproxy\n'
    printf '\t\t}\n'
    printf '\t}\n'
    printf '}\n'
  } > "$_tmp"
  if caddy-naive validate --config "$_tmp" --adapter caddyfile >/dev/null 2>&1; then
    cp -p "$NAIVE_CONFIG" "$NAIVE_CONFIG.backup" 2>/dev/null || true
    if mv -f "$_tmp" "$NAIVE_CONFIG" 2>/dev/null; then
      chmod 600 "$NAIVE_CONFIG" 2>/dev/null || true
      return 0
    fi
    cp -p "$NAIVE_CONFIG.backup" "$NAIVE_CONFIG" 2>/dev/null || true
  else
    rm -f "$_tmp"
    echo "El Caddyfile generado no valida; se conserva el anterior." >&2
  fi
  return 1
}

add_naiveproxy() {
  local new_user new_pass days exp_date _snap
  proto_require_installed naiveproxy || { pause_return; return; }
  echo -e "\n${BLUE}AGREGAR CUENTA NAÏVEPROXY${NC}"
  read -rp " Usuario: " new_user
  if ! valid_username "$new_user"; then echo -e "${RED}Error: usuario inválido (3-32 caracteres, letra inicial, letras/números/_/./-).${NC}"; pause_return; return; fi
  if awk -v u="$new_user" '$1 == u {found=1} END {exit !found}' "$NAIVE_USER_DB" 2>/dev/null; then
    echo -e "\n${RED}Error: El usuario ya existe.${NC}"
    pause_return; return
  fi
  read -rp " Ingresa Contraseña: " new_pass
  if [[ -z "$new_pass" ]]; then echo -e "${RED}Error: La contraseña no puede estar vacía.${NC}"; pause_return; return; fi
  if (( ${#new_pass} < 4 || ${#new_pass} > 64 )); then echo -e "${RED}Error: La contraseña debe tener entre 4 y 64 caracteres.${NC}"; pause_return; return; fi
  if [[ "$new_pass" =~ [[:space:]] ]]; then echo -e "${RED}Error: La contraseña no puede contener espacios.${NC}"; pause_return; return; fi
  if ! confirm_secret "$new_pass" "la contraseña"; then pause_return; return; fi
  read -rp " Validez (Días): " days
  if ! valid_days "$days"; then echo -e "${RED}Error: Días inválidos (número mayor que 0).${NC}"; pause_return; return; fi
  exp_date=$(date -d "+${days} days" +"%Y-%m-%d") || { echo -e "${RED}Error: no se pudo calcular la expiración.${NC}"; pause_return; return; }
  nexora_tunnel_lock_acquire /run/lock/naiveproxy-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de NaïveProxy.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  if atomic_append_db "$NAIVE_USER_DB" "$new_user $new_pass $exp_date" && rebuild_naiveproxy_caddyfile; then
    # naiveproxy-exp deshabilita el servicio si expiran todas las cuentas.
    systemctl enable naiveproxy.service >/dev/null 2>&1 || true
    systemctl restart naiveproxy.service 2>/dev/null || echo -e "${YELLOW}Advertencia: no se pudo reiniciar naiveproxy; la cuenta quedó guardada pero el servicio no la ha cargado.${NC}"
    account_ready "$new_user" "Password" "$new_pass" "$exp_date" "" "NaïveProxy"
    echo -e "• Port: ${NAIVE_PORT} TCP"
    echo -e " Usuario: ${YELLOW}${new_user}${NC}\n Contraseña (visible): ${YELLOW}${new_pass}${NC}"
    echo " URL de proxy: https://${new_user}:${new_pass}@${DOMAIN}:${NAIVE_PORT}"
  else
    echo -e "${RED}Error: no se pudo actualizar NaïveProxy (se conserva la configuración anterior).${NC}"
  fi
  pause_return
}

del_naiveproxy() {
  local del_id del_user total _snap
  proto_require_installed naiveproxy || { pause_return; return; }
  [[ -s "$NAIVE_USER_DB" ]] || { echo -e "${RED}No hay cuentas NaïveProxy.${NC}"; pause_return; return; }
  total=$(wc -l < "$NAIVE_USER_DB")
  if (( total <= 1 )); then
    echo -e "${RED}NaïveProxy necesita al menos un usuario: no se puede eliminar el último.${NC}"
    echo -e "Para cambiar la contraseña, agrega un usuario nuevo y luego elimina el anterior."
    pause_return; return
  fi
  awk '{print " [" NR "] Usuario: " $1 " | Exp: " $3}' "$NAIVE_USER_DB"
  read -rp " ID a eliminar: " del_id
  [[ "$del_id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  (( del_id >= 1 && del_id <= total )) || { echo -e "${RED}ID fuera de rango.${NC}"; pause_return; return; }
  del_user=$(awk -v id="$del_id" 'NR==id{print $1}' "$NAIVE_USER_DB")
  nexora_tunnel_lock_acquire /run/lock/naiveproxy-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de NaïveProxy.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  if atomic_remove_db_line "$NAIVE_USER_DB" "$del_id" && rebuild_naiveproxy_caddyfile; then
    systemctl restart naiveproxy.service 2>/dev/null || echo -e "${YELLOW}Advertencia: no se pudo reiniciar naiveproxy; el usuario quedó eliminado pero el servicio no lo ha aplicado.${NC}"
    echo -e "${BLUE}✔ Cuenta NaïveProxy '$del_user' eliminada.${NC}"
  else
    echo -e "${RED}Error: no se pudo actualizar NaïveProxy (se conserva la configuración anterior).${NC}"
  fi
  pause_return
}

extend_naiveproxy() {
  local ext_id ext_days current_exp base new_exp total _snap
  proto_require_installed naiveproxy || { pause_return; return; }
  [[ -s "$NAIVE_USER_DB" ]] || { echo -e "${RED}No hay cuentas NaïveProxy.${NC}"; pause_return; return; }
  awk '{print " [" NR "] Usuario: " $1 " | Exp: " $3}' "$NAIVE_USER_DB"
  read -rp " ID a extender: " ext_id
  [[ "$ext_id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  total=$(wc -l < "$NAIVE_USER_DB")
  (( ext_id >= 1 && ext_id <= total )) || { echo -e "${RED}ID fuera de rango.${NC}"; pause_return; return; }
  current_exp=$(awk -v id="$ext_id" 'NR==id{print $3}' "$NAIVE_USER_DB")
  read -rp " Días a Agregar: " ext_days
  if ! valid_days "$ext_days"; then echo -e "${RED}Error: Días inválidos (número mayor que 0).${NC}"; pause_return; return; fi
  base="$(date +%Y-%m-%d)"
  if [[ -n "$current_exp" && "$current_exp" > "$base" ]]; then base="$current_exp"; fi
  new_exp=$(date -d "$base +$ext_days days" +%Y-%m-%d) || { echo -e "${RED}Error: no se pudo calcular la nueva expiración.${NC}"; pause_return; return; }
  nexora_tunnel_lock_acquire /run/lock/naiveproxy-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de NaïveProxy.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  if atomic_update_db_line_expiry "$NAIVE_USER_DB" "$ext_id" "$new_exp"; then
    echo -e "${BLUE}✔ Extendido Exitosamente.${NC}\nNueva Expiración: $new_exp"
  else
    echo -e "${RED}Error: no se pudo extender la cuenta.${NC}"
  fi
  pause_return
}

list_naiveproxy() {
  if ! proto_is_installed naiveproxy; then proto_status_line naiveproxy "NaïveProxy (TCP 8445)"; pause_return; return; fi
  local today total_active total
  today="$(date +%Y-%m-%d)"
  echo -e "\n${BLUE}CUENTAS NAÏVEPROXY${NC}"
  if [[ ! -s "$NAIVE_USER_DB" ]]; then echo "  (sin cuentas)"; pause_return; return; fi
  awk '{print " [" NR "] Usuario: " $1 " | Contraseña: " $2 " | Exp: " $3}' "$NAIVE_USER_DB"
  total_active=$(awk -v d="$today" '$3 >= d {c++} END {print c+0}' "$NAIVE_USER_DB" 2>/dev/null || echo 0)
  total=$(wc -l < "$NAIVE_USER_DB")
  echo -e " Total Cuentas Activas: ${YELLOW}${total_active}${NC} de ${total}"
  pause_return
}

show_naiveproxy() {
  if ! proto_is_installed naiveproxy; then proto_status_line naiveproxy "NaïveProxy (TCP 8445)"; pause_return; return; fi
  local id user pass
  [[ -s "$NAIVE_USER_DB" ]] || { echo -e "${RED}No hay cuentas NaïveProxy.${NC}"; pause_return; return; }
  awk '{print " [" NR "] Usuario: " $1 " | Exp: " $3}' "$NAIVE_USER_DB"
  read -rp " ID de cuenta: " id
  [[ "$id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  user=$(awk -v i="$id" 'NR==i{print $1}' "$NAIVE_USER_DB")
  pass=$(awk -v i="$id" 'NR==i{print $2}' "$NAIVE_USER_DB")
  [[ -n "$user" ]] || { echo -e "${RED}ID no encontrado.${NC}"; pause_return; return; }
  echo -e "\n Servidor: ${YELLOW}${DOMAIN}:${NAIVE_PORT}${NC}"
  echo -e " Usuario: ${YELLOW}${user}${NC}"
  echo -e " Contraseña (visible): ${YELLOW}${pass}${NC}"
  echo " URL de proxy: https://${user}:${pass}@${DOMAIN}:${NAIVE_PORT}"
  echo -e " Clientes: NekoBox, v2rayNG y el cliente naive (proxy https con usuario y contraseña)."
  echo -e " Si el certificado es autofirmado, el cliente debe permitir certificados no confiables."
  pause_return
}

# --- SNELL MANAGEMENT FUNCTIONS ---
# Snell no tiene cuentas por usuario: una sola PSK compartida.
snell_psk_get() {
  awk -F'=' '/^[[:space:]]*psk[[:space:]]*=/{gsub(/[[:space:]]/, "", $2); print $2; exit}' "$SNELL_CONFIG" 2>/dev/null
}

print_snell_line() {
  local psk="$1"
  echo "Nexora Tunnel = snell, ${DOMAIN}, ${SNELL_PORT}, psk=${psk}, version=4, tfo=true"
}

show_snell() {
  local psk="" ver=""
  clear
  echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
  echo -e "                 ${BOLD}PSK Y LÍNEA SNELL${NC}"
  echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
  if ! proto_is_installed snell; then proto_status_line snell "Snell (TCP 8446)"; pause_return; return; fi
  psk="$(snell_psk_get)"
  [[ -n "$psk" ]] || { echo -e "${RED}No se pudo leer la PSK de Snell.${NC}"; pause_return; return; }
  ver="$(cat /etc/snell/version.txt 2>/dev/null || echo "v4")"
  echo -e " Servidor: ${YELLOW}${DOMAIN}:${SNELL_PORT}${NC}  (Snell ${ver}, version=4)"
  echo -e " PSK (visible): ${YELLOW}${psk}${NC}"
  echo
  print_snell_line "$psk"
  echo -e "\n${YELLOW}Snell no tiene cuentas por usuario: quien tenga la PSK puede usar el servidor.${NC}"
  echo -e " Clientes: Surge, Streisand, NekoBox y apps de su clase (version=4)."
  pause_return
}

regenerate_snell() {
  local new_psk=""
  proto_require_installed snell || { pause_return; return; }
  clear
  echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
  echo -e "                 ${BOLD}REGENERAR PSK DE SNELL${NC}"
  echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
  echo -e "${YELLOW}La PSK anterior dejará de funcionar de inmediato.${NC}"
  read -rp "¿Regenerar la PSK de Snell? [y/N]: " _ans
  [[ "$_ans" =~ ^[Yy]$ ]] || { echo "Acción cancelada."; pause_return; return; }
  if command -v openssl >/dev/null 2>&1; then
    new_psk="$(openssl rand -hex 16)"
  else
    new_psk="sn-$RANDOM$RANDOM$RANDOM$RANDOM"
  fi
  nexora_tunnel_lock_acquire /run/lock/snell-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de Snell.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  _stmp=$(mktemp "${SNELL_CONFIG}.XXXXXX") || { echo -e "${RED}Error: no se pudo crear el archivo temporal.${NC}"; pause_return; return; }
  {
    printf '[snell-server]\n'
    printf 'listen = 0.0.0.0:%s\n' "$SNELL_PORT"
    printf 'psk = %s\n' "$new_psk"
    printf 'ipv6 = false\n'
  } > "$_stmp"
  if atomic_replace_file "$_stmp" "$SNELL_CONFIG"; then
    systemctl restart snell-server.service 2>/dev/null || echo -e "${YELLOW}Advertencia: no se pudo reiniciar snell-server; la PSK quedó guardada pero el servicio no la ha cargado.${NC}"
    echo -e "\n${BLUE}✔ PSK de Snell regenerada.${NC}"
    echo -e " PSK nueva (visible): ${YELLOW}${new_psk}${NC}"
    echo
    print_snell_line "$new_psk"
  else
    rm -f "$_stmp"
    echo -e "${RED}Error: no se pudo actualizar la configuración de Snell (se conserva la anterior).${NC}"
  fi
  pause_return
}

# --- BROOK MANAGEMENT FUNCTIONS ---
# Brook tiene UNA sola contraseña compartida por puerto: el menú aplica
# ese modelo (una sola cuenta). Varias cuentas requerirían un servidor
# por puerto; es una opción futura, no instalada.
print_brook_link() {
  local user="$1" pass="$2"
  if command -v brook >/dev/null 2>&1; then
    brook link --server "${DOMAIN}:${BROOK_PORT}" --password "$pass" --name "${user}-Brook" 2>/dev/null || echo "brook://${DOMAIN}:${BROOK_PORT}?password=${pass}#${user}-Brook"
  else
    echo "brook://${DOMAIN}:${BROOK_PORT}?password=${pass}#${user}-Brook"
  fi
}

add_brook() {
  local new_user new_pass days exp_date _snap
  proto_require_installed brook || { pause_return; return; }
  echo -e "\n${BLUE}AGREGAR CUENTA BROOK${NC}"
  if [[ -s "$BROOK_USER_DB" ]]; then
    echo -e "${RED}Brook ya tiene una cuenta: el servidor usa una sola contraseña compartida.${NC}"
    echo -e "Usa Regenerar contraseña para cambiarla, o Eliminar cuenta para quitarla."
    pause_return; return
  fi
  read -rp " Usuario: " new_user
  if ! valid_username "$new_user"; then echo -e "${RED}Error: usuario inválido (3-32 caracteres, letra inicial, letras/números/_/./-).${NC}"; pause_return; return; fi
  read -rp " Ingresa Contraseña: " new_pass
  if [[ -z "$new_pass" ]]; then echo -e "${RED}Error: La contraseña no puede estar vacía.${NC}"; pause_return; return; fi
  if (( ${#new_pass} < 4 || ${#new_pass} > 64 )); then echo -e "${RED}Error: La contraseña debe tener entre 4 y 64 caracteres.${NC}"; pause_return; return; fi
  if [[ "$new_pass" =~ [[:space:]] ]]; then echo -e "${RED}Error: La contraseña no puede contener espacios.${NC}"; pause_return; return; fi
  if ! confirm_secret "$new_pass" "la contraseña"; then pause_return; return; fi
  read -rp " Validez (Días): " days
  if ! valid_days "$days"; then echo -e "${RED}Error: Días inválidos (número mayor que 0).${NC}"; pause_return; return; fi
  exp_date=$(date -d "+${days} days" +"%Y-%m-%d") || { echo -e "${RED}Error: no se pudo calcular la expiración.${NC}"; pause_return; return; }
  nexora_tunnel_lock_acquire /run/lock/brook-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de Brook.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  if atomic_append_db "$BROOK_USER_DB" "$new_user $new_pass $exp_date"; then
    # brook-exp y del_brook deshabilitan el servicio al quedar sin cuenta.
    systemctl enable brook-server.service >/dev/null 2>&1 || true
    systemctl restart brook-server.service 2>/dev/null || echo -e "${YELLOW}Advertencia: no se pudo reiniciar brook-server; la cuenta quedó guardada pero el servicio no la ha cargado.${NC}"
    account_ready "$new_user" "Password" "$new_pass" "$exp_date" "" "Brook"
    echo -e "• Port: ${BROOK_PORT} TCP"
    echo -e " Usuario: ${YELLOW}${new_user}${NC}\n Contraseña (visible): ${YELLOW}${new_pass}${NC}"
    echo
    print_brook_link "$new_user" "$new_pass"
  else
    echo -e "${RED}Error: no se pudo guardar la cuenta Brook.${NC}"
  fi
  pause_return
}

del_brook() {
  local del_id del_user _snap
  proto_require_installed brook || { pause_return; return; }
  [[ -s "$BROOK_USER_DB" ]] || { echo -e "${RED}No hay cuentas Brook.${NC}"; pause_return; return; }
  awk '{print " [" NR "] Usuario: " $1 " | Exp: " $3}' "$BROOK_USER_DB"
  read -rp " ID a eliminar: " del_id
  [[ "$del_id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  del_user=$(awk -v id="$del_id" 'NR==id{print $1}' "$BROOK_USER_DB")
  [[ -n "$del_user" ]] || { echo -e "${RED}ID no encontrado.${NC}"; pause_return; return; }
  nexora_tunnel_lock_acquire /run/lock/brook-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de Brook.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  if atomic_remove_db_line "$BROOK_USER_DB" "$del_id"; then
    if [[ -s "$BROOK_USER_DB" ]]; then
      systemctl restart brook-server.service 2>/dev/null || echo -e "${YELLOW}Advertencia: no se pudo reiniciar brook-server.${NC}"
    else
      # Sin cuenta, brook-start falla: se deshabilita para que no
      # entre en bucle de reinicios al arrancar el servidor.
      systemctl stop brook-server.service 2>/dev/null || true
      systemctl disable brook-server.service 2>/dev/null || true
      echo -e "${YELLOW}Sin cuentas Brook: el servicio brook-server quedó detenido.${NC}"
    fi
    echo -e "${BLUE}✔ Cuenta Brook '$del_user' eliminada.${NC}"
  else
    echo -e "${RED}Error: no se pudo eliminar la cuenta Brook.${NC}"
  fi
  pause_return
}

extend_brook() {
  local ext_id ext_days current_exp base new_exp total _snap
  proto_require_installed brook || { pause_return; return; }
  [[ -s "$BROOK_USER_DB" ]] || { echo -e "${RED}No hay cuentas Brook.${NC}"; pause_return; return; }
  awk '{print " [" NR "] Usuario: " $1 " | Exp: " $3}' "$BROOK_USER_DB"
  read -rp " ID a extender: " ext_id
  [[ "$ext_id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  total=$(wc -l < "$BROOK_USER_DB")
  (( ext_id >= 1 && ext_id <= total )) || { echo -e "${RED}ID fuera de rango.${NC}"; pause_return; return; }
  current_exp=$(awk -v id="$ext_id" 'NR==id{print $3}' "$BROOK_USER_DB")
  read -rp " Días a Agregar: " ext_days
  if ! valid_days "$ext_days"; then echo -e "${RED}Error: Días inválidos (número mayor que 0).${NC}"; pause_return; return; fi
  base="$(date +%Y-%m-%d)"
  if [[ -n "$current_exp" && "$current_exp" > "$base" ]]; then base="$current_exp"; fi
  new_exp=$(date -d "$base +$ext_days days" +%Y-%m-%d) || { echo -e "${RED}Error: no se pudo calcular la nueva expiración.${NC}"; pause_return; return; }
  nexora_tunnel_lock_acquire /run/lock/brook-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de Brook.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  if atomic_update_db_line_expiry "$BROOK_USER_DB" "$ext_id" "$new_exp"; then
    echo -e "${BLUE}✔ Extendido Exitosamente.${NC}\nNueva Expiración: $new_exp"
  else
    echo -e "${RED}Error: no se pudo extender la cuenta.${NC}"
  fi
  pause_return
}

list_brook() {
  if ! proto_is_installed brook; then proto_status_line brook "Brook (TCP 9999)"; pause_return; return; fi
  local today total_active total
  today="$(date +%Y-%m-%d)"
  echo -e "\n${BLUE}CUENTAS BROOK${NC}"
  if [[ ! -s "$BROOK_USER_DB" ]]; then echo "  (sin cuentas)"; pause_return; return; fi
  awk '{print " [" NR "] Usuario: " $1 " | Contraseña: " $2 " | Exp: " $3}' "$BROOK_USER_DB"
  total_active=$(awk -v d="$today" '$3 >= d {c++} END {print c+0}' "$BROOK_USER_DB" 2>/dev/null || echo 0)
  total=$(wc -l < "$BROOK_USER_DB")
  echo -e " Total Cuentas Activas: ${YELLOW}${total_active}${NC} de ${total}"
  pause_return
}

show_brook() {
  if ! proto_is_installed brook; then proto_status_line brook "Brook (TCP 9999)"; pause_return; return; fi
  local id user pass
  [[ -s "$BROOK_USER_DB" ]] || { echo -e "${RED}No hay cuentas Brook.${NC}"; pause_return; return; }
  awk '{print " [" NR "] Usuario: " $1 " | Exp: " $3}' "$BROOK_USER_DB"
  read -rp " ID de cuenta: " id
  [[ "$id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  user=$(awk -v i="$id" 'NR==i{print $1}' "$BROOK_USER_DB")
  pass=$(awk -v i="$id" 'NR==i{print $2}' "$BROOK_USER_DB")
  [[ -n "$user" ]] || { echo -e "${RED}ID no encontrado.${NC}"; pause_return; return; }
  echo -e "\n Servidor: ${YELLOW}${DOMAIN}:${BROOK_PORT}${NC}"
  echo -e " Usuario: ${YELLOW}${user}${NC}"
  echo -e " Contraseña (visible): ${YELLOW}${pass}${NC}"
  echo
  print_brook_link "$user" "$pass"
  pause_return
}

regenerate_brook() {
  local user exp_date new_pass _snap
  proto_require_installed brook || { pause_return; return; }
  [[ -s "$BROOK_USER_DB" ]] || { echo -e "${RED}No hay cuentas Brook.${NC}"; pause_return; return; }
  user=$(awk 'NR==1{print $1}' "$BROOK_USER_DB")
  exp_date=$(awk 'NR==1{print $3}' "$BROOK_USER_DB")
  echo -e "${YELLOW}La contraseña anterior dejará de funcionar de inmediato.${NC}"
  read -rp "¿Regenerar la contraseña de Brook? [y/N]: " _ans
  [[ "$_ans" =~ ^[Yy]$ ]] || { echo "Acción cancelada."; pause_return; return; }
  if command -v openssl >/dev/null 2>&1; then
    new_pass="$(openssl rand -hex 16)"
  else
    new_pass="bk-$RANDOM$RANDOM$RANDOM"
  fi
  nexora_tunnel_lock_acquire /run/lock/brook-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de Brook.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  _btmp=$(mktemp "${BROOK_USER_DB}.XXXXXX") || { echo -e "${RED}Error: no se pudo crear el archivo temporal.${NC}"; pause_return; return; }
  printf '%s %s %s\n' "$user" "$new_pass" "$exp_date" > "$_btmp"
  if atomic_replace_file "$_btmp" "$BROOK_USER_DB"; then
    systemctl restart brook-server.service 2>/dev/null || echo -e "${YELLOW}Advertencia: no se pudo reiniciar brook-server; la contraseña quedó guardada pero el servicio no la ha cargado.${NC}"
    echo -e "\n${BLUE}✔ Contraseña Brook regenerada.${NC}"
    echo -e " Contraseña nueva (visible): ${YELLOW}${new_pass}${NC}"
    echo
    print_brook_link "$user" "$new_pass"
  else
    rm -f "$_btmp"
    echo -e "${RED}Error: no se pudo actualizar la cuenta Brook (se conserva la anterior).${NC}"
  fi
  pause_return
}

# --- NICHE PROTOCOLS SUBMENU ---
niche_menu() {
  while true; do
    clear
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    echo -e "                   ${BOLD}PROTOCOLOS NICHO${NC}"
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    echo -e "  MTProto (Telegram, secreto único, TCP 8444):"
    menu_options \
      "[${BLUE}1${NC}] Mostrar enlace y secreto MTProto" \
      "[${BLUE}2${NC}] Regenerar secreto MTProto"
    echo -e "  NaïveProxy (usuario/contraseña, TCP 8445):"
    menu_options \
      "[${BLUE}3${NC}] Agregar cuenta NaïveProxy" \
      "[${BLUE}4${NC}] Eliminar cuenta NaïveProxy" \
      "[${BLUE}5${NC}] Renovar cuenta NaïveProxy" \
      "[${BLUE}6${NC}] Listar cuentas NaïveProxy" \
      "[${BLUE}7${NC}] Mostrar datos de cuenta NaïveProxy"
    echo -e "  Snell v4 (PSK única, TCP 8446):"
    menu_options \
      "[${BLUE}8${NC}] Mostrar PSK y línea Snell" \
      "[${BLUE}9${NC}] Regenerar PSK de Snell"
    echo -e "  Brook (una contraseña compartida, TCP 9999):"
    menu_options \
      "[${BLUE}10${NC}] Agregar cuenta Brook" \
      "[${BLUE}11${NC}] Eliminar cuenta Brook" \
      "[${BLUE}12${NC}] Renovar cuenta Brook" \
      "[${BLUE}13${NC}] Listar cuentas Brook" \
      "[${BLUE}14${NC}] Mostrar enlace Brook" \
      "[${BLUE}15${NC}] Regenerar contraseña Brook" \
      "[${BLUE}0${NC}] Atrás"
    read -rp "  ► Opción: " sub
    case "$sub" in
      1) show_mtproto ;;
      2) regenerate_mtproto ;;
      3) add_naiveproxy ;;
      4) del_naiveproxy ;;
      5) extend_naiveproxy ;;
      6) list_naiveproxy ;;
      7) show_naiveproxy ;;
      8) show_snell ;;
      9) regenerate_snell ;;
      10) add_brook ;;
      11) del_brook ;;
      12) extend_brook ;;
      13) list_brook ;;
      14) show_brook ;;
      15) regenerate_brook ;;
      0) break ;;
      *) echo -e "${RED}Opción inválida.${NC}"; sleep 1 ;;
    esac
  done
}

# --- XRAY MANAGEMENT FUNCTIONS ---
add_xray() {
  clear
  echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
  echo -e "                   ${BOLD}CREAR CUENTA XRAY${NC}"
  echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
  echo -e " [1] VLESS (TCP, WS, XHTTP, HTTPUpgrade Y gRPC)"
  echo -e " [2] VMESS (TCP, WS, XHTTP, HTTPUpgrade Y gRPC)"
  echo -e " [3] TROJAN (TLS)"
  echo -e " [4] TODO-EN-UNO (VLESS + VMESS + TROJAN)"
  read -rp " Selecciona Protocolo: " prot
  read -rp " Nombre de usuario: " user
  
  _xray_dup=0
  for _f in /etc/xray/vless.txt /etc/xray/vmess.txt /etc/xray/trojan.txt /etc/xray/reality.txt /etc/xray/shadowsocks.txt /etc/xray/shadowsocks-legacy.txt; do
    [[ -f "$_f" ]] || continue
    awk -v u="$user" '$1==u{found=1; exit} END{exit !found}' "$_f" 2>/dev/null && _xray_dup=1
  done
  if (( _xray_dup == 1 )); then
    echo -e "${RED}¡El nombre de usuario ya existe!${NC}"; pause_return; return
  fi

  read -rp " Validez (Días): " masa
  read -rp " ¿Quieres usar un UUID personalizado? (y/N): " custom_uuid_prompt
  if [[ "$custom_uuid_prompt" =~ ^[Yy]$ ]]; then
    read -rp " Ingresa el UUID personalizado: " uuid
    if ! confirm_secret "$uuid" "el UUID"; then pause_return; return 1; fi
  else
    uuid=$(cat /proc/sys/kernel/random/uuid)
  fi

  if ! [[ "$prot" =~ ^[1-4]$ ]]; then echo -e "${RED}Error: Protocolo inválido.${NC}"; pause_return; return 1; fi
  if ! valid_username "$user"; then echo -e "${RED}Error: Nombre de usuario inválido.${NC}"; pause_return; return 1; fi
  if ! valid_days "$masa"; then echo -e "${RED}Error: Días inválidos (número mayor que 0).${NC}"; pause_return; return 1; fi
  if ! [[ -x /usr/local/bin/xray ]]; then echo -e "${RED}Error: xray no está instalado.${NC}"; pause_return; return 1; fi
  if [[ "$custom_uuid_prompt" =~ ^[Yy]$ ]]; then
    if ! [[ "$uuid" =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]]; then echo -e "${RED}Error: UUID personalizado inválido.${NC}"; pause_return; return 1; fi
    if grep -qF -- "$uuid" /etc/xray/vless.txt /etc/xray/vmess.txt /etc/xray/trojan.txt /etc/xray/reality.txt 2>/dev/null; then echo -e "${RED}Error: UUID ya en uso.${NC}"; pause_return; return 1; fi
  fi
  exp=$(date -d "+${masa} days" +"%Y-%m-%d") || { echo -e "${RED}Error: no se pudo calcular la expiración.${NC}"; pause_return; return 1; }
  if ! prompt_conn_limit "Límite de conexiones vistas en 15 min" 1; then echo -e "${RED}Error: Límite inválido.${NC}"; pause_return; return 1; fi
  _xray_limit="$PROMPT_CONN_LIMIT"
  nexora_tunnel_lock_acquire /run/lock/xray-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de Xray (otro proceso la está usando).${NC}"; pause_return; return 1; }
  trap 'nexora_tunnel_lock_release' RETURN
  _xray_snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return 1; }
  echo -e "Respaldo previo: ${_xray_snap} (restaurar: tar -xzf ${_xray_snap} -C /)"
  _xray_tmp="$(mktemp /etc/xray/.xray-add.XXXXXX.json)" || { echo -e "${RED}Error: no se pudo crear el archivo temporal.${NC}"; pause_return; return 1; }
  _xray_changed=0
  pass="$(openssl rand -hex 12 2>/dev/null || head -c 18 /dev/urandom | od -An -tx1 | tr -d ' \n')"
  
  VLESS_TAGS='["vless-tls-dispatcher","vless-tcp-http","vless-plain-public","vless-ws","vless-xhttp","vless-httpupgrade","vless-grpc"]'
  VMESS_TAGS='["vmess-tcp-http","vmess-ws","vmess-xhttp","vmess-httpupgrade","vmess-grpc"]'
  TROJAN_TAGS='["trojan-ws"]'

  if [ "$prot" == "1" ]; then
    if jq --arg uuid "$uuid" --arg user "$user" --argjson tags "$VLESS_TAGS" \
      '(.inbounds[] | select(.tag as $t | $tags | index($t)) | .settings.clients) += [{"id": $uuid, "email": $user}]' \
      /etc/xray/config.json > "$_xray_tmp" 2>/dev/null && atomic_install_json "$_xray_tmp" /etc/xray/config.json 1; then
      if atomic_append_db /etc/xray/vless.txt "$user $uuid $exp"; then
        xray_limit_set "$user" "$_xray_limit"
        _xray_changed=1
      else
        cp -p /etc/xray/config.json.backup /etc/xray/config.json 2>/dev/null || true
        echo -e "${RED}Error: no se pudo actualizar /etc/xray/vless.txt; se restauró la configuración anterior.${NC}"; return 1
      fi
    else
      rm -f "$_xray_tmp"
      echo -e "${RED}Error: no se pudo actualizar /etc/xray/config.json (se conserva la anterior).${NC}"; return 1
    fi
    
    clear
    account_ready "$user" "UUID" "$uuid" "$exp" "${_xray_limit:-}" "VLESS"
  echo -e "\n${BLUE}[ VLESS TLS / SHARED PORT 443 ]${NC}\n"
  echo -e "TCP HTTP:  vless://${uuid}@${DOMAIN}:443?type=tcp&headerType=http&security=tls&encryption=none&host=${DOMAIN}&path=%2Fvless-tcp&sni=${DOMAIN}${INSECURE_PARAM}#${user}-VLESS-TCP\n"
  echo -e "WS:        vless://${uuid}@${DOMAIN}:443?type=ws&security=tls&encryption=none&path=%2Fvless&host=${DOMAIN}&sni=${DOMAIN}${INSECURE_PARAM}#${user}-VLESS-WS\n"
  echo -e "XHTTP:     vless://${uuid}@${DOMAIN}:443?type=xhttp&security=tls&encryption=none&path=%2Fxhttp&host=${DOMAIN}&sni=${DOMAIN}${INSECURE_PARAM}&mode=auto&alpn=h2%2Chttp%2F1.1#${user}-VLESS-XHTTP\n"
  echo -e "HTTPUp:    vless://${uuid}@${DOMAIN}:443?type=httpupgrade&security=tls&encryption=none&path=%2Fhttpupgrade&host=${DOMAIN}&sni=${DOMAIN}${INSECURE_PARAM}#${user}-VLESS-HTTPUp\n"
  echo -e "gRPC:      vless://${uuid}@${DOMAIN}:443?type=grpc&security=tls&encryption=none&serviceName=grpc-svc&sni=${DOMAIN}${INSECURE_PARAM}&alpn=h2#${user}-VLESS-gRPC\n"

  echo -e "${BLUE}[ VLESS NTLS (80/8080/8880) ]${NC}\n"
  echo -e "TCP: vless://${uuid}@${DOMAIN}:80?type=tcp&headerType=http&security=none&encryption=none&path=%2Fvless-tcp&host=${DOMAIN}#${user}-VLESS-NTLS-TCP\n"
  echo -e "WS:  vless://${uuid}@${DOMAIN}:80?type=ws&security=none&encryption=none&path=%2Fvless&host=${DOMAIN}#${user}-VLESS-NTLS-WS\n"
  echo -e "HUP: vless://${uuid}@${DOMAIN}:80?type=httpupgrade&security=none&encryption=none&path=%2Fhttpupgrade&host=${DOMAIN}#${user}-VLESS-NTLS-HTTPUp\n"
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
  
  elif [ "$prot" == "2" ]; then
    if jq --arg uuid "$uuid" --arg user "$user" --argjson tags "$VMESS_TAGS" \
      '(.inbounds[] | select(.tag as $t | $tags | index($t)) | .settings.clients) += [{"id": $uuid, "alterId": 0, "email": $user}]' \
      /etc/xray/config.json > "$_xray_tmp" 2>/dev/null && atomic_install_json "$_xray_tmp" /etc/xray/config.json 1; then
      if atomic_append_db /etc/xray/vmess.txt "$user $uuid $exp"; then
        xray_limit_set "$user" "$_xray_limit"
        _xray_changed=1
      else
        cp -p /etc/xray/config.json.backup /etc/xray/config.json 2>/dev/null || true
        echo -e "${RED}Error: no se pudo actualizar /etc/xray/vmess.txt; se restauró la configuración anterior.${NC}"; return 1
      fi
    else
      rm -f "$_xray_tmp"
      echo -e "${RED}Error: no se pudo actualizar /etc/xray/config.json (se conserva la anterior).${NC}"; return 1
    fi
    
    clear
    account_ready "$user" "UUID" "$uuid" "$exp" "${_xray_limit:-}" "VMess"
      echo -e "\n${BLUE}[ VMESS TLS / PORT 443 ]${NC}"
VMESS_TCP_JSON="{\"v\":\"2\",\"ps\":\"${user}-TLS-TCP\",\"add\":\"${DOMAIN}\",\"port\":\"443\",\"id\":\"${uuid}\",\"aid\":\"0\",\"net\":\"tcp\",\"type\":\"http\",\"host\":\"${DOMAIN}\",\"path\":\"/vmess-tcp\",\"tls\":\"tls\",\"sni\":\"${DOMAIN}\"}"
echo -e "TCP:        vmess://$(echo -n "$VMESS_TCP_JSON" | base64 -w 0)"
VMESS_WS_JSON="{\"v\":\"2\",\"ps\":\"${user}-TLS-WS\",\"add\":\"${DOMAIN}\",\"port\":\"443\",\"id\":\"${uuid}\",\"aid\":\"0\",\"net\":\"ws\",\"type\":\"none\",\"host\":\"${DOMAIN}\",\"path\":\"/vmess\",\"tls\":\"tls\",\"sni\":\"${DOMAIN}\"}"
echo -e "WS:         vmess://$(echo -n "$VMESS_WS_JSON" | base64 -w 0)"
VMESS_XHTTP_JSON="{\"v\":\"2\",\"ps\":\"${user}-TLS-XHTTP\",\"add\":\"${DOMAIN}\",\"port\":\"443\",\"id\":\"${uuid}\",\"aid\":\"0\",\"net\":\"xhttp\",\"type\":\"none\",\"host\":\"${DOMAIN}\",\"path\":\"/vmess-xhttp\",\"tls\":\"tls\",\"sni\":\"${DOMAIN}\"}"
echo -e "XHTTP:      vmess://$(echo -n "$VMESS_XHTTP_JSON" | base64 -w 0)"
VMESS_HUP_JSON="{\"v\":\"2\",\"ps\":\"${user}-TLS-HUP\",\"add\":\"${DOMAIN}\",\"port\":\"443\",\"id\":\"${uuid}\",\"aid\":\"0\",\"net\":\"httpupgrade\",\"type\":\"none\",\"host\":\"${DOMAIN}\",\"path\":\"/vmess-hup\",\"tls\":\"tls\",\"sni\":\"${DOMAIN}\"}"
echo -e "HTTPUp:     vmess://$(echo -n "$VMESS_HUP_JSON" | base64 -w 0)"
VMESS_GRPC_JSON="{\"v\":\"2\",\"ps\":\"${user}-TLS-gRPC\",\"add\":\"${DOMAIN}\",\"port\":\"443\",\"id\":\"${uuid}\",\"aid\":\"0\",\"net\":\"grpc\",\"type\":\"none\",\"host\":\"\",\"path\":\"\",\"serviceName\":\"vmess-grpc-svc\",\"tls\":\"tls\",\"sni\":\"${DOMAIN}\"}"
echo -e "gRPC:       vmess://$(echo -n "$VMESS_GRPC_JSON" | base64 -w 0)"
echo -e "\n${BLUE}[ VMESS NTLS / PORT 80 ]${NC}"
VMESS_NTCP_JSON="{\"v\":\"2\",\"ps\":\"${user}-NTLS-TCP\",\"add\":\"${DOMAIN}\",\"port\":\"80\",\"id\":\"${uuid}\",\"aid\":\"0\",\"net\":\"tcp\",\"type\":\"http\",\"host\":\"${DOMAIN}\",\"path\":\"/vmess-tcp\",\"tls\":\"\"}"
echo -e "TCP:        vmess://$(echo -n "$VMESS_NTCP_JSON" | base64 -w 0)"
VMESS_NWS_JSON="{\"v\":\"2\",\"ps\":\"${user}-NTLS-WS\",\"add\":\"${DOMAIN}\",\"port\":\"80\",\"id\":\"${uuid}\",\"aid\":\"0\",\"net\":\"ws\",\"type\":\"none\",\"host\":\"${DOMAIN}\",\"path\":\"/vmess\",\"tls\":\"\"}"
echo -e "WS:         vmess://$(echo -n "$VMESS_NWS_JSON" | base64 -w 0)"
VMESS_NHUP_JSON="{\"v\":\"2\",\"ps\":\"${user}-NTLS-HUP\",\"add\":\"${DOMAIN}\",\"port\":\"80\",\"id\":\"${uuid}\",\"aid\":\"0\",\"net\":\"httpupgrade\",\"type\":\"none\",\"host\":\"${DOMAIN}\",\"path\":\"/vmess-hup\",\"tls\":\"\"}"
echo -e "HTTPUp:     vmess://$(echo -n "$VMESS_NHUP_JSON" | base64 -w 0)"
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
  
  elif [ "$prot" == "3" ]; then
    if jq --arg pass "$pass" --arg user "$user" --argjson tags "$TROJAN_TAGS" \
      '(.inbounds[] | select(.tag as $t | $tags | index($t)) | .settings.clients) += [{"password": $pass, "email": $user}]' \
      /etc/xray/config.json > "$_xray_tmp" 2>/dev/null && atomic_install_json "$_xray_tmp" /etc/xray/config.json 1; then
      if atomic_append_db /etc/xray/trojan.txt "$user $pass $exp"; then
        xray_limit_set "$user" "$_xray_limit"
        _xray_changed=1
      else
        cp -p /etc/xray/config.json.backup /etc/xray/config.json 2>/dev/null || true
        echo -e "${RED}Error: no se pudo actualizar /etc/xray/trojan.txt; se restauró la configuración anterior.${NC}"; return 1
      fi
    else
      rm -f "$_xray_tmp"
      echo -e "${RED}Error: no se pudo actualizar /etc/xray/config.json (se conserva la anterior).${NC}"; return 1
    fi
    
    clear
    account_ready "$user" "Password" "$pass" "$exp" "${_xray_limit:-}" "Trojan"
    echo -e "\n${BLUE}TLS (443):${NC}\ntrojan://${pass}@${DOMAIN}:443?type=ws&security=tls&path=%2Ftrojan&host=${DOMAIN}&sni=${DOMAIN}${INSECURE_PARAM}#${user}"
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"

  elif [ "$prot" == "4" ]; then
    if jq --arg uuid "$uuid" --arg pass "$pass" --arg user "$user" \
      --argjson vtags "$VLESS_TAGS" --argjson mtags "$VMESS_TAGS" --argjson ttags "$TROJAN_TAGS" \
      '(.inbounds[] | select(.tag as $t | $vtags | index($t)) | .settings.clients) += [{"id": $uuid, "email": $user}]
       | (.inbounds[] | select(.tag as $t | $mtags | index($t)) | .settings.clients) += [{"id": $uuid, "alterId": 0, "email": $user}]
       | (.inbounds[] | select(.tag as $t | $ttags | index($t)) | .settings.clients) += [{"password": $pass, "email": $user}]' \
      /etc/xray/config.json > "$_xray_tmp" 2>/dev/null && atomic_install_json "$_xray_tmp" /etc/xray/config.json 1; then
      if atomic_append_db /etc/xray/vless.txt "$user $uuid $exp" && atomic_append_db /etc/xray/vmess.txt "$user $uuid $exp" && atomic_append_db /etc/xray/trojan.txt "$user $pass $exp"; then
        xray_limit_set "$user" "$_xray_limit"
        _xray_changed=1
      else
        atomic_remove_db_user /etc/xray/vless.txt "$user" 2>/dev/null || true
        atomic_remove_db_user /etc/xray/vmess.txt "$user" 2>/dev/null || true
        atomic_remove_db_user /etc/xray/trojan.txt "$user" 2>/dev/null || true
        cp -p /etc/xray/config.json.backup /etc/xray/config.json 2>/dev/null || true
        echo -e "${RED}Error: no se pudieron actualizar los registros de Xray; se restauró la configuración anterior.${NC}"; return 1
      fi
    else
      rm -f "$_xray_tmp"
      echo -e "${RED}Error: no se pudo actualizar /etc/xray/config.json (se conserva la anterior).${NC}"; return 1
    fi

    clear
    account_ready "$user" "UUID" "$uuid" "$exp" "${_xray_limit:-}" "VLESS + VMess + Trojan"
    echo -e "${BLUE}--------------------------------------------------------------${NC}"
    
      echo -e "\n${BLUE}[ VLESS TLS / SHARED PORT 443 ]${NC}\n"
  echo -e "TCP HTTP:  vless://${uuid}@${DOMAIN}:443?type=tcp&headerType=http&security=tls&encryption=none&host=${DOMAIN}&path=%2Fvless-tcp&sni=${DOMAIN}${INSECURE_PARAM}#${user}-VLESS-TCP\n"
  echo -e "WS:        vless://${uuid}@${DOMAIN}:443?type=ws&security=tls&encryption=none&path=%2Fvless&host=${DOMAIN}&sni=${DOMAIN}${INSECURE_PARAM}#${user}-VLESS-WS\n"
  echo -e "XHTTP:     vless://${uuid}@${DOMAIN}:443?type=xhttp&security=tls&encryption=none&path=%2Fxhttp&host=${DOMAIN}&sni=${DOMAIN}${INSECURE_PARAM}&mode=auto&alpn=h2%2Chttp%2F1.1#${user}-VLESS-XHTTP\n"
  echo -e "HTTPUp:    vless://${uuid}@${DOMAIN}:443?type=httpupgrade&security=tls&encryption=none&path=%2Fhttpupgrade&host=${DOMAIN}&sni=${DOMAIN}${INSECURE_PARAM}#${user}-VLESS-HTTPUp\n"
  echo -e "gRPC:      vless://${uuid}@${DOMAIN}:443?type=grpc&security=tls&encryption=none&serviceName=grpc-svc&sni=${DOMAIN}${INSECURE_PARAM}&alpn=h2#${user}-VLESS-gRPC\n"

  echo -e "${BLUE}[ VLESS NTLS (80/8080/8880) ]${NC}\n"
  echo -e "TCP: vless://${uuid}@${DOMAIN}:80?type=tcp&headerType=http&security=none&encryption=none&path=%2Fvless-tcp&host=${DOMAIN}#${user}-VLESS-NTLS-TCP\n"
  echo -e "WS:  vless://${uuid}@${DOMAIN}:80?type=ws&security=none&encryption=none&path=%2Fvless&host=${DOMAIN}#${user}-VLESS-NTLS-WS\n"
  echo -e "HUP: vless://${uuid}@${DOMAIN}:80?type=httpupgrade&security=none&encryption=none&path=%2Fhttpupgrade&host=${DOMAIN}#${user}-VLESS-NTLS-HTTPUp\n"

  echo -e "\n${BLUE}[ VMESS TLS / PORT 443 ]${NC}"
VMESS_TCP_JSON="{\"v\":\"2\",\"ps\":\"${user}-TLS-TCP\",\"add\":\"${DOMAIN}\",\"port\":\"443\",\"id\":\"${uuid}\",\"aid\":\"0\",\"net\":\"tcp\",\"type\":\"http\",\"host\":\"${DOMAIN}\",\"path\":\"/vmess-tcp\",\"tls\":\"tls\",\"sni\":\"${DOMAIN}\"}"
echo -e "TCP:        vmess://$(echo -n "$VMESS_TCP_JSON" | base64 -w 0)"
VMESS_WS_JSON="{\"v\":\"2\",\"ps\":\"${user}-TLS-WS\",\"add\":\"${DOMAIN}\",\"port\":\"443\",\"id\":\"${uuid}\",\"aid\":\"0\",\"net\":\"ws\",\"type\":\"none\",\"host\":\"${DOMAIN}\",\"path\":\"/vmess\",\"tls\":\"tls\",\"sni\":\"${DOMAIN}\"}"
echo -e "WS:         vmess://$(echo -n "$VMESS_WS_JSON" | base64 -w 0)"
VMESS_XHTTP_JSON="{\"v\":\"2\",\"ps\":\"${user}-TLS-XHTTP\",\"add\":\"${DOMAIN}\",\"port\":\"443\",\"id\":\"${uuid}\",\"aid\":\"0\",\"net\":\"xhttp\",\"type\":\"none\",\"host\":\"${DOMAIN}\",\"path\":\"/vmess-xhttp\",\"tls\":\"tls\",\"sni\":\"${DOMAIN}\"}"
echo -e "XHTTP:      vmess://$(echo -n "$VMESS_XHTTP_JSON" | base64 -w 0)"
VMESS_HUP_JSON="{\"v\":\"2\",\"ps\":\"${user}-TLS-HUP\",\"add\":\"${DOMAIN}\",\"port\":\"443\",\"id\":\"${uuid}\",\"aid\":\"0\",\"net\":\"httpupgrade\",\"type\":\"none\",\"host\":\"${DOMAIN}\",\"path\":\"/vmess-hup\",\"tls\":\"tls\",\"sni\":\"${DOMAIN}\"}"
echo -e "HTTPUp:     vmess://$(echo -n "$VMESS_HUP_JSON" | base64 -w 0)"
VMESS_GRPC_JSON="{\"v\":\"2\",\"ps\":\"${user}-TLS-gRPC\",\"add\":\"${DOMAIN}\",\"port\":\"443\",\"id\":\"${uuid}\",\"aid\":\"0\",\"net\":\"grpc\",\"type\":\"none\",\"host\":\"\",\"path\":\"\",\"serviceName\":\"vmess-grpc-svc\",\"tls\":\"tls\",\"sni\":\"${DOMAIN}\"}"
echo -e "gRPC:       vmess://$(echo -n "$VMESS_GRPC_JSON" | base64 -w 0)"
echo -e "\n${BLUE}[ VMESS NTLS / PORT 80 ]${NC}"
VMESS_NTCP_JSON="{\"v\":\"2\",\"ps\":\"${user}-NTLS-TCP\",\"add\":\"${DOMAIN}\",\"port\":\"80\",\"id\":\"${uuid}\",\"aid\":\"0\",\"net\":\"tcp\",\"type\":\"http\",\"host\":\"${DOMAIN}\",\"path\":\"/vmess-tcp\",\"tls\":\"\"}"
echo -e "TCP:        vmess://$(echo -n "$VMESS_NTCP_JSON" | base64 -w 0)"
VMESS_NWS_JSON="{\"v\":\"2\",\"ps\":\"${user}-NTLS-WS\",\"add\":\"${DOMAIN}\",\"port\":\"80\",\"id\":\"${uuid}\",\"aid\":\"0\",\"net\":\"ws\",\"type\":\"none\",\"host\":\"${DOMAIN}\",\"path\":\"/vmess\",\"tls\":\"\"}"
echo -e "WS:         vmess://$(echo -n "$VMESS_NWS_JSON" | base64 -w 0)"
VMESS_NHUP_JSON="{\"v\":\"2\",\"ps\":\"${user}-NTLS-HUP\",\"add\":\"${DOMAIN}\",\"port\":\"80\",\"id\":\"${uuid}\",\"aid\":\"0\",\"net\":\"httpupgrade\",\"type\":\"none\",\"host\":\"${DOMAIN}\",\"path\":\"/vmess-hup\",\"tls\":\"\"}"
echo -e "HTTPUp:     vmess://$(echo -n "$VMESS_NHUP_JSON" | base64 -w 0)"

    echo -e "\n${BLUE}[ TROJAN TLS (443) ]${NC}\ntrojan://${pass}@${DOMAIN}:443?type=ws&security=tls&path=%2Ftrojan&host=${DOMAIN}&sni=${DOMAIN}${INSECURE_PARAM}#${user}"
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
  fi
  if (( _xray_changed == 1 )); then
    xray_apply_user_change add "$user" || true
  fi
  pause_return
}

list_xray() {
  local f proto user uuid exp state cfg u2
  echo -e "\n${BLUE}CUENTAS XRAY${NC}"
  printf '  %-20s %-8s %-12s %s\n' "USUARIO" "PROTO" "EXPIRA" "ESTADO"
  for f in /etc/xray/vless.txt /etc/xray/vmess.txt /etc/xray/trojan.txt /etc/xray/reality.txt /etc/xray/shadowsocks.txt /etc/xray/shadowsocks-legacy.txt; do
    proto=$(basename "$f" .txt)
    [[ -f "$f" ]] || continue
    while read -r user uuid exp; do
      [[ -z "$user" ]] && continue
      state="activa"
      if [[ -n "$exp" && "$exp" < "$(date +%Y-%m-%d)" ]]; then state="expirada"; fi
      if [[ -f /etc/xray/config.json ]]; then
        if ! grep -qF "\"email\": \"$user\"" /etc/xray/config.json 2>/dev/null; then
          state="solo-txt (huérfana)"
        fi
      fi
      printf '  %-20s %-8s %-12s %s\n' "$user" "$proto" "${exp:-?}" "$state"
    done < "$f"
  done
  if [[ -f /etc/xray/config.json ]] && command -v jq >/dev/null 2>&1; then
    cfg=$(jq -r '.inbounds[]?.settings.clients[]?.email // empty' /etc/xray/config.json 2>/dev/null || true)
    for u2 in $cfg; do
      if ! awk -v u="$u2" '$1==u{found=1} END{exit !found}' /etc/xray/vless.txt /etc/xray/vmess.txt /etc/xray/trojan.txt /etc/xray/reality.txt /etc/xray/shadowsocks.txt /etc/xray/shadowsocks-legacy.txt 2>/dev/null; then
        printf '  %-20s %-8s %-12s %s\n' "$u2" "-" "?" "solo-config (huérfana)"
      fi
    done
  fi
}
del_xray() {
  local user proto f _xtmp found _snap _xchanged
  local -a _xtags=()
  list_xray
  read -rp " Nombre de usuario a eliminar: " user
  if ! valid_username "$user"; then echo -e "${RED}Error: Nombre de usuario inválido.${NC}"; pause_return; return; fi
  found=0
  for f in /etc/xray/vless.txt /etc/xray/vmess.txt /etc/xray/trojan.txt /etc/xray/reality.txt /etc/xray/shadowsocks.txt /etc/xray/shadowsocks-legacy.txt; do
    [[ -f "$f" ]] || continue
    awk -v u="$user" '$1==u{found=1} END{exit !found}' "$f" 2>/dev/null && found=1
  done
  if [[ -f /etc/xray/config.json ]] && grep -qF "\"email\": \"$user\"" /etc/xray/config.json 2>/dev/null; then found=1; fi
  if (( found == 0 )); then echo -e "${RED}Usuario no encontrado.${NC}"; pause_return; return; fi
  nexora_tunnel_lock_acquire /run/lock/xray-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de Xray.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  _xtmp=$(mktemp /etc/xray/.xray-del.XXXXXX.json) || { echo -e "${RED}Error: no se pudo crear el archivo temporal.${NC}"; pause_return; return; }
  _xchanged=0
  mapfile -t _xtags < <(xray_user_tags "$user")
  if [[ -f /etc/xray/config.json ]] && grep -qF "\"email\": \"$user\"" /etc/xray/config.json 2>/dev/null; then
    if jq --arg u "$user" '.inbounds |= map(if .settings.clients then .settings.clients |= map(select(.email != $u)) else . end | if .settings.users then .settings.users |= map(select(.email != $u)) else . end)' /etc/xray/config.json > "$_xtmp" 2>/dev/null \
      && atomic_install_json "$_xtmp" /etc/xray/config.json 1; then
      _xchanged=1
    else
      rm -f "$_xtmp"
      echo -e "${RED}Error: no se pudo actualizar /etc/xray/config.json (se conserva la anterior).${NC}"
      pause_return; return
    fi
  else
    rm -f "$_xtmp"
  fi
  for proto in vless vmess trojan reality shadowsocks shadowsocks-legacy; do
    f="/etc/xray/${proto}.txt"
    [[ -f "$f" ]] || continue
    atomic_remove_db_user "$f" "$user" || echo -e "${YELLOW}Advertencia: no se pudo actualizar $f.${NC}"
  done
  xray_limit_del "$user"
  protect_db_forget "$user" vless vmess trojan
  if (( _xchanged == 1 )); then
    xray_apply_user_change del "$user" "${_xtags[@]}" || true
  fi
  echo -e "${BLUE}✔ Usuario '$user' eliminado de Xray.${NC}"
  pause_return
}

renew_xray() {
  local user days current_exp new_exp base found f proto _snap
  read -rp " Nombre de usuario: " user
  if ! valid_username "$user"; then echo -e "${RED}Error: Nombre de usuario inválido.${NC}"; pause_return; return; fi
  read -rp " Días a Agregar: " days
  if ! valid_days "$days"; then echo -e "${RED}Error: Días inválidos (número mayor que 0).${NC}"; pause_return; return; fi
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  nexora_tunnel_lock_acquire /run/lock/xray-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de Xray.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  found=0
  for proto in vless vmess trojan reality shadowsocks shadowsocks-legacy; do
    f="/etc/xray/${proto}.txt"
    [[ -f "$f" ]] || continue
    current_exp=$(awk -v u="$user" '$1==u{print $3; exit}' "$f" 2>/dev/null || true)
    [[ -z "$current_exp" ]] && continue
    found=1
    base="$(date +%Y-%m-%d)"
    if [[ "$current_exp" > "$base" ]]; then base="$current_exp"; fi
    new_exp=$(date -d "$base + $days days" +"%Y-%m-%d") || { echo -e "${RED}Error: no se pudo calcular la nueva expiración.${NC}"; pause_return; return; }
    atomic_update_db_user_expiry "$f" "$user" "$new_exp" || { echo -e "${RED}Error: no se pudo renovar en $f.${NC}"; pause_return; return; }
  done
  if (( found == 0 )); then echo -e "${RED}Usuario no encontrado.${NC}"; pause_return; return; fi
  echo -e "\n${BLUE}✔ Usuario '$user' renovado exitosamente.${NC}\nNueva Expiración: $new_exp"
  pause_return
}

show_xray() {
  clear
  echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
  echo -e "                   ${BOLD}MOSTRAR ENLACES DE CONFIG XRAY${NC}"
  echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
  read -rp " Usuario a ver: " user
  local found=0
  if grep -qw "^$user" /etc/xray/vless.txt; then
    uuid=$(grep -w "^$user" /etc/xray/vless.txt | awk '{print $2}')
    echo -e "${BLUE}VLESS TLS (443):${NC}\nvless://${uuid}@${DOMAIN}:443?type=ws&security=tls&encryption=none&path=%2Fvless&host=${DOMAIN}&sni=${DOMAIN}${INSECURE_PARAM}#${user}"
    echo -e "\n${BLUE}VLESS NTLS (80):${NC}\nvless://${uuid}@${DOMAIN}:80?type=ws&security=none&encryption=none&path=%2Fvless&host=${DOMAIN}#${user}\n"
    found=1
  fi
  if grep -qw "^$user" /etc/xray/vmess.txt; then
    uuid=$(grep -w "^$user" /etc/xray/vmess.txt | awk '{print $2}')
    VMESS_TLS_JSON="{\"v\":\"2\",\"ps\":\"${user}-TLS\",\"add\":\"${DOMAIN}\",\"port\":\"443\",\"id\":\"${uuid}\",\"aid\":\"0\",\"net\":\"ws\",\"type\":\"none\",\"host\":\"${DOMAIN}\",\"path\":\"/vmess\",\"tls\":\"tls\",\"sni\":\"${DOMAIN}\"}"
    echo -e "${BLUE}VMESS TLS (443):${NC}\nvmess://$(echo -n "$VMESS_TLS_JSON" | base64 -w 0)"
    VMESS_NTLS_JSON="{\"v\":\"2\",\"ps\":\"${user}-NTLS\",\"add\":\"${DOMAIN}\",\"port\":\"80\",\"id\":\"${uuid}\",\"aid\":\"0\",\"net\":\"ws\",\"type\":\"none\",\"host\":\"${DOMAIN}\",\"path\":\"/vmess\",\"tls\":\"\"}"
    echo -e "\n${BLUE}VMESS NTLS (80):${NC}\nvmess://$(echo -n "$VMESS_NTLS_JSON" | base64 -w 0)\n"
    found=1
  fi
  if grep -qw "^$user" /etc/xray/trojan.txt; then
    pass=$(grep -w "^$user" /etc/xray/trojan.txt | awk '{print $2}')
    echo -e "${BLUE}TROJAN TLS (443):${NC}\ntrojan://${pass}@${DOMAIN}:443?type=ws&security=tls&path=%2Ftrojan&host=${DOMAIN}&sni=${DOMAIN}${INSECURE_PARAM}#${user}\n"
    found=1
  fi
    if grep -qw "^$user" /etc/xray/reality.txt; then
    uuid=$(grep -w "^$user" /etc/xray/reality.txt | awk '{print $2}')
    echo -e "${BLUE}VLESS + REALITY (8443):${NC}\n$(xray_reality_link "$uuid" "$user")\n"
    _xr_link=$(xray_reality_xhttp_link "$uuid" "$user") && echo -e "${BLUE}VLESS + XHTTP + REALITY (${XRAY_XHTTP_REALITY_PORT}):${NC}\n${_xr_link}\n"
    found=1
  fi
  if grep -qw "^$user" /etc/xray/shadowsocks.txt; then
    _ss_key=$(grep -w "^$user" /etc/xray/shadowsocks.txt | awk '{print $2}')
    echo -e "${BLUE}SHADOWSOCKS 2022 (8388):${NC}\nClave: ${_ss_key}\n$(xray_ss_link "$XRAY_SS2022_METHOD" "$_ss_key" "$XRAY_SS2022_PORT" "${user}-SS2022")\n"
    found=1
  fi
  if grep -qw "^$user" /etc/xray/shadowsocks-legacy.txt; then
    _ss_key=$(grep -w "^$user" /etc/xray/shadowsocks-legacy.txt | awk '{print $2}')
    echo -e "${BLUE}SHADOWSOCKS legacy (8389):${NC}\nClave: ${_ss_key}\n$(xray_ss_link "$XRAY_SSLEGACY_METHOD" "$_ss_key" "$XRAY_SSLEGACY_PORT" "${user}-SS")\n"
    found=1
  fi
if [ "$found" -eq 0 ]; then echo -e "${RED}Usuario no encontrado en ningún protocolo.${NC}"; fi
  pause_return
}

# --- Ajustes Xray familia: Reality + Shadowsocks (worker A) ---
XRAY_REALITY_ENV="/etc/xray/reality.env"
XRAY_REALITY_PORT="8443"
XRAY_SS2022_PORT="8388"
XRAY_SS2022_METHOD="2022-blake3-aes-256-gcm"
XRAY_SSLEGACY_PORT="8389"
XRAY_SSLEGACY_METHOD="aes-256-gcm"

xray_reality_env_load() {
  # Carga /etc/xray/reality.env (modo 600, lo escribe el módulo
  # legacy/modules/50-xray.sh en la instalación). Deja REALITY_PUBLIC_KEY,
  # REALITY_DEST, REALITY_DEST_HOST y REALITY_SHORT_ID en el entorno.
  # Devuelve 1 si no hay claves (instalación anterior a Reality).
  local env_file="$XRAY_REALITY_ENV"
  [[ -s "$env_file" ]] || return 1
  # shellcheck disable=SC1090
  source "$env_file"
  [[ -n "${REALITY_PUBLIC_KEY:-}" && -n "${REALITY_DEST:-}" ]] || return 1
  REALITY_DEST_HOST="${REALITY_DEST%%:*}"
  return 0
}

xray_reality_link() {
  # xray_reality_link <uuid> <usuario> — imprime el enlace VLESS Reality.
  # El SNI es el destino Reality (p. ej. www.microsoft.com), NO el
  # dominio del servidor; el host del enlace sí es $DOMAIN.
  local uuid="$1" user="$2"
  xray_reality_env_load || { echo -e "${RED}Error: no se encontró /etc/xray/reality.env con la clave pública Reality (¿instalación anterior a Reality?).${NC}" >&2; return 1; }
  printf 'vless://%s@%s:%s?encryption=none&security=reality&pbk=%s&sni=%s&fp=chrome&type=tcp&flow=xtls-rprx-vision#%s-Reality\n' \
    "$uuid" "$DOMAIN" "$XRAY_REALITY_PORT" "$REALITY_PUBLIC_KEY" "$REALITY_DEST_HOST" "$user"
}

# --- VLESS + XHTTP + Reality (TCP 2053) ---
# Segundo inbound Reality con transporte XHTTP (sin flow: XHTTP no admite
# xtls-rprx-vision). Cada cuenta Reality está en los dos: 8443 TCP+Vision
# y 2053 XHTTP. Mismas claves y destino que reality.env.
XRAY_XHTTP_REALITY_PORT=2053
XRAY_XHTTP_REALITY_PATH="/xr"
xray_reality_xhttp_link() { # xray_reality_xhttp_link <uuid> <usuario>
  local uuid="$1" user="$2"
  xray_reality_env_load || return 1
  jq -e '[.inbounds[].tag] | index("vless-xhttp-reality")' /etc/xray/config.json >/dev/null 2>&1 || return 1
  printf 'vless://%s@%s:%s?encryption=none&security=reality&pbk=%s&sni=%s&fp=chrome&type=xhttp&path=%s&mode=auto#%s-Reality-XHTTP\n' \
    "$uuid" "$DOMAIN" "$XRAY_XHTTP_REALITY_PORT" "$REALITY_PUBLIC_KEY" "$REALITY_DEST_HOST" "%2Fxr" "$user"
}
# xray_reality_upgrade — en servidores ya instalados: agrega el inbound
# XHTTP+Reality con las cuentas Reality existentes y pone flow vision a
# las cuentas del 8443 que no lo tenían (sin él, Xray rechazaba sus
# propios enlaces: "account ... is not able to use the flow"). Un reinicio.
xray_reality_upgrade() {
  local tmp="" need=0
  [[ -f /etc/xray/config.json ]] && xray_reality_env_load || return 0
  jq -e '[.inbounds[].tag] | index("vless-reality")' /etc/xray/config.json >/dev/null 2>&1 || return 0
  jq -e '[.inbounds[].tag] | index("vless-xhttp-reality")' /etc/xray/config.json >/dev/null 2>&1 || need=1
  jq -e '[.inbounds[] | select(.tag == "vless-reality") | .settings.clients[]? | select((.flow // "") != "xtls-rprx-vision")] | length > 0' /etc/xray/config.json >/dev/null 2>&1 && need=1
  (( need )) || return 0
  nexora_tunnel_lock_acquire /run/lock/xray-config.lock || return 1
  tmp=$(mktemp /etc/xray/.xray-xr.XXXXXX.json) || { nexora_tunnel_lock_release; return 1; }
  if jq --argjson port "$XRAY_XHTTP_REALITY_PORT" --arg path "$XRAY_XHTTP_REALITY_PATH" '
      ([.inbounds[] | select(.tag == "vless-reality")][0]) as $r
      | .inbounds |= map(if .tag == "vless-reality" then .settings.clients |= map(.flow = "xtls-rprx-vision") else . end)
      | if ([.inbounds[].tag] | index("vless-xhttp-reality")) then . else
          .inbounds += [{tag: "vless-xhttp-reality", port: $port, protocol: "vless",
            settings: {clients: [($r.settings.clients // [])[] | del(.flow)], decryption: "none"},
            streamSettings: {network: "xhttp", security: "reality",
              realitySettings: $r.streamSettings.realitySettings,
              xhttpSettings: {path: $path, mode: "auto"}}}]
        end' /etc/xray/config.json > "$tmp" 2>/dev/null \
      && atomic_install_json "$tmp" /etc/xray/config.json 1; then
    nexora_tunnel_lock_release
    iptables -C INPUT -p tcp --dport "$XRAY_XHTTP_REALITY_PORT" -j ACCEPT 2>/dev/null \
      || iptables -I INPUT -p tcp --dport "$XRAY_XHTTP_REALITY_PORT" -j ACCEPT 2>/dev/null || true
    netfilter-persistent save >/dev/null 2>&1 || true
    echo -e "${YELLOW}Reality: se agrega XHTTP+Reality (TCP ${XRAY_XHTTP_REALITY_PORT}) y se corrige el flow de las cuentas existentes; Xray se reinicia una vez.${NC}"
    xray_service_restart
  else
    rm -f "$tmp"; nexora_tunnel_lock_release; return 1
  fi
}

xray_ss2022_key() {
  # Clave Shadowsocks 2022: 32 bytes aleatorios en base64 (44 caracteres
  # con relleno `=`). Es la credencial; se muestra visible al crear.
  openssl rand -base64 32 2>/dev/null | tr -d '\n'
}

xray_ss_link() {
  # xray_ss_link <metodo> <clave> <puerto> <etiqueta> — imprime el enlace
  # ss:// con userinfo base64(metodo:clave@host:puerto)#etiqueta.
  local method="$1" key="$2" port="$3" tag="$4" userinfo=""
  userinfo="$(printf '%s:%s@%s:%s' "$method" "$key" "$DOMAIN" "$port" | base64 -w 0)"
  printf 'ss://%s#%s\n' "$userinfo" "$tag"
}

add_xray_reality() {
  clear
  echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
  echo -e "                   ${BOLD}CREAR CUENTA VLESS + REALITY${NC}"
  echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
  proto_require_installed reality || { pause_return; return; }
  xray_reality_upgrade || echo -e "${YELLOW}Advertencia: no se pudo agregar XHTTP+Reality; la cuenta se crea solo en el 8443.${NC}"
  read -rp " Nombre de usuario: " user
  _xray_dup=0
  for _f in /etc/xray/vless.txt /etc/xray/vmess.txt /etc/xray/trojan.txt /etc/xray/reality.txt /etc/xray/shadowsocks.txt /etc/xray/shadowsocks-legacy.txt; do
    [[ -f "$_f" ]] || continue
    awk -v u="$user" '$1==u{found=1; exit} END{exit !found}' "$_f" 2>/dev/null && _xray_dup=1
  done
  if (( _xray_dup == 1 )); then
    echo -e "${RED}¡El nombre de usuario ya existe!${NC}"; pause_return; return
  fi
  read -rp " Validez (Días): " masa
  read -rp " ¿Quieres usar un UUID personalizado? (y/N): " custom_uuid_prompt
  if [[ "$custom_uuid_prompt" =~ ^[Yy]$ ]]; then
    read -rp " Ingresa el UUID personalizado: " uuid
    if ! confirm_secret "$uuid" "el UUID"; then pause_return; return 1; fi
  else
    uuid=$(cat /proc/sys/kernel/random/uuid)
  fi
  if ! valid_username "$user"; then echo -e "${RED}Error: Nombre de usuario inválido.${NC}"; pause_return; return 1; fi
  if ! valid_days "$masa"; then echo -e "${RED}Error: Días inválidos (número mayor que 0).${NC}"; pause_return; return 1; fi
  if ! [[ -x /usr/local/bin/xray ]]; then echo -e "${RED}Error: xray no está instalado.${NC}"; pause_return; return 1; fi
  if [[ "$custom_uuid_prompt" =~ ^[Yy]$ ]]; then
    if ! [[ "$uuid" =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]]; then echo -e "${RED}Error: UUID personalizado inválido.${NC}"; pause_return; return 1; fi
    if grep -qF -- "$uuid" /etc/xray/vless.txt /etc/xray/vmess.txt /etc/xray/trojan.txt /etc/xray/reality.txt 2>/dev/null; then echo -e "${RED}Error: UUID ya en uso.${NC}"; pause_return; return 1; fi
  fi
  if ! xray_reality_env_load; then echo -e "${RED}Error: Reality no está configurado en este servidor (falta /etc/xray/reality.env). Reinstala con el instalador actual.${NC}"; pause_return; return 1; fi
  exp=$(date -d "+${masa} days" +"%Y-%m-%d") || { echo -e "${RED}Error: no se pudo calcular la expiración.${NC}"; pause_return; return 1; }
  if ! prompt_conn_limit "Límite de conexiones vistas en 15 min" 1; then echo -e "${RED}Error: Límite inválido.${NC}"; pause_return; return 1; fi
  _xray_limit="$PROMPT_CONN_LIMIT"
  nexora_tunnel_lock_acquire /run/lock/xray-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de Xray (otro proceso la está usando).${NC}"; pause_return; return 1; }
  trap 'nexora_tunnel_lock_release' RETURN
  _xray_snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return 1; }
  echo -e "Respaldo previo: ${_xray_snap} (restaurar: tar -xzf ${_xray_snap} -C /)"
  _xray_tmp="$(mktemp /etc/xray/.xray-add.XXXXXX.json)" || { echo -e "${RED}Error: no se pudo crear el archivo temporal.${NC}"; pause_return; return 1; }
  _xray_changed=0
  if jq --arg uuid "$uuid" --arg user "$user" \
    '(.inbounds[] | select(.tag=="vless-reality") | .settings.clients) += [{"id": $uuid, "flow": "xtls-rprx-vision", "email": $user}]
     | (.inbounds[] | select(.tag=="vless-xhttp-reality") | .settings.clients) += [{"id": $uuid, "email": $user}]' \
    /etc/xray/config.json > "$_xray_tmp" 2>/dev/null && atomic_install_json "$_xray_tmp" /etc/xray/config.json 1; then
    if atomic_append_db /etc/xray/reality.txt "$user $uuid $exp"; then
      xray_limit_set "$user" "$_xray_limit"
      _xray_changed=1
    else
      cp -p /etc/xray/config.json.backup /etc/xray/config.json 2>/dev/null || true
      echo -e "${RED}Error: no se pudo actualizar /etc/xray/reality.txt; se restauró la configuración anterior.${NC}"; return 1
    fi
  else
    rm -f "$_xray_tmp"
    echo -e "${RED}Error: no se pudo actualizar /etc/xray/config.json (se conserva la anterior).${NC}"; return 1
  fi
  clear
  account_ready "$user" "UUID" "$uuid" "$exp" "${_xray_limit:-}" "VLESS + Reality"
  echo -e "• Destination: $REALITY_DEST"
  echo -e "\n${BLUE}[ VLESS + REALITY (8443) ]${NC}\n$(xray_reality_link "$uuid" "$user")"
  _xr_link=$(xray_reality_xhttp_link "$uuid" "$user") && echo -e "\n${BLUE}[ VLESS + XHTTP + REALITY (${XRAY_XHTTP_REALITY_PORT}) ]${NC}\n${_xr_link}"
  echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
  if (( _xray_changed == 1 )); then
    xray_apply_user_change add "$user" || true
  fi
  pause_return
}

add_xray_shadowsocks() {
  clear
  echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
  echo -e "                   ${BOLD}CREAR CUENTA SHADOWSOCKS${NC}"
  echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
  proto_require_installed shadowsocks || { pause_return; return; }
  echo -e " [1] Shadowsocks 2022 (2022-blake3-aes-256-gcm, puerto 8388)"
  echo -e " [2] Shadowsocks legacy (aes-256-gcm, puerto 8389)"
  read -rp " Selecciona método: " _ss_choice
  if ! [[ "$_ss_choice" =~ ^[12]$ ]]; then echo -e "${RED}Error: Método inválido.${NC}"; pause_return; return 1; fi
  read -rp " Nombre de usuario: " user
  _xray_dup=0
  for _f in /etc/xray/vless.txt /etc/xray/vmess.txt /etc/xray/trojan.txt /etc/xray/reality.txt /etc/xray/shadowsocks.txt /etc/xray/shadowsocks-legacy.txt; do
    [[ -f "$_f" ]] || continue
    awk -v u="$user" '$1==u{found=1; exit} END{exit !found}' "$_f" 2>/dev/null && _xray_dup=1
  done
  if (( _xray_dup == 1 )); then
    echo -e "${RED}¡El nombre de usuario ya existe!${NC}"; pause_return; return
  fi
  read -rp " Validez (Días): " masa
  if ! valid_username "$user"; then echo -e "${RED}Error: Nombre de usuario inválido.${NC}"; pause_return; return 1; fi
  if ! valid_days "$masa"; then echo -e "${RED}Error: Días inválidos (número mayor que 0).${NC}"; pause_return; return 1; fi
  if ! [[ -x /usr/local/bin/xray ]]; then echo -e "${RED}Error: xray no está instalado.${NC}"; pause_return; return 1; fi
  if [[ "$_ss_choice" == "1" ]]; then
    _ss_tag="shadowsocks-2022"; _ss_db="/etc/xray/shadowsocks.txt"
    _ss_method="$XRAY_SS2022_METHOD"; _ss_port="$XRAY_SS2022_PORT"; _ss_label="SS2022"
    _ss_key="$(xray_ss2022_key)"
    if [[ "$(printf '%s' "$_ss_key" | base64 -d 2>/dev/null | wc -c)" != "32" ]]; then
      echo -e "${RED}Error: no se pudo generar una clave SS 2022 válida (32 bytes).${NC}"; pause_return; return 1
    fi
  else
    _ss_tag="shadowsocks-legacy"; _ss_db="/etc/xray/shadowsocks-legacy.txt"
    _ss_method="$XRAY_SSLEGACY_METHOD"; _ss_port="$XRAY_SSLEGACY_PORT"; _ss_label="SS"
    _ss_key="$(openssl rand -hex 16 2>/dev/null || head -c 18 /dev/urandom | od -An -tx1 | tr -d ' \n')"
    if [[ -z "$_ss_key" ]]; then echo -e "${RED}Error: no se pudo generar la contraseña.${NC}"; pause_return; return 1; fi
  fi
  exp=$(date -d "+${masa} days" +"%Y-%m-%d") || { echo -e "${RED}Error: no se pudo calcular la expiración.${NC}"; pause_return; return 1; }
  if ! prompt_conn_limit "Límite de conexiones vistas en 15 min" 1; then echo -e "${RED}Error: Límite inválido.${NC}"; pause_return; return 1; fi
  _xray_limit="$PROMPT_CONN_LIMIT"
  nexora_tunnel_lock_acquire /run/lock/xray-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de Xray (otro proceso la está usando).${NC}"; pause_return; return 1; }
  trap 'nexora_tunnel_lock_release' RETURN
  _xray_snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return 1; }
  echo -e "Respaldo previo: ${_xray_snap} (restaurar: tar -xzf ${_xray_snap} -C /)"
  _xray_tmp="$(mktemp /etc/xray/.xray-add.XXXXXX.json)" || { echo -e "${RED}Error: no se pudo crear el archivo temporal.${NC}"; pause_return; return 1; }
  _xray_changed=0
  if jq --arg tag "$_ss_tag" --arg key "$_ss_key" --arg user "$user" \
    '(.inbounds[] | select(.tag==$tag) | .settings.users) += [{"password": $key, "email": $user}]' \
    /etc/xray/config.json > "$_xray_tmp" 2>/dev/null && atomic_install_json "$_xray_tmp" /etc/xray/config.json 1; then
    if atomic_append_db "$_ss_db" "$user $_ss_key $exp"; then
      xray_limit_set "$user" "$_xray_limit"
      _xray_changed=1
    else
      cp -p /etc/xray/config.json.backup /etc/xray/config.json 2>/dev/null || true
      echo -e "${RED}Error: no se pudo actualizar ${_ss_db}; se restauró la configuración anterior.${NC}"; return 1
    fi
  else
    rm -f "$_xray_tmp"
    echo -e "${RED}Error: no se pudo actualizar /etc/xray/config.json (se conserva la anterior).${NC}"; return 1
  fi
  clear
  account_ready "$user" "Password" "${_ss_key}" "$exp" "${_xray_limit:-}" "Shadowsocks"
  echo -e "• Method: ${_ss_method}"
  echo -e "• Port: ${_ss_port} TCP"
  echo -e "\n${BLUE}[ SHADOWSOCKS (${_ss_port}) ]${NC}\n$(xray_ss_link "$_ss_method" "$_ss_key" "$_ss_port" "${user}-${_ss_label}")"
  echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
  if (( _xray_changed == 1 )); then
    xray_apply_user_change add "$user" || true
  fi
  pause_return
}

xray_link_combo() {
  # xray_link_combo <usuario> <combo> — imprime UN enlace de una de las
  # combinaciones Xray que ya existen en la plantilla (sin puertos
  # nuevos; todo pasa por el dispatcher TLS del 443):
  #   vless-ws-tls | trojan-ws-tls | vless-grpc | vmess-ws-tls | vless-xhttp
  # Lee el UUID/contraseña de los registros /etc/xray/*.txt.
  local user="$1" combo="$2" uuid="" pass="" vmess_json=""
  case "$combo" in
    vless-ws-tls)
      uuid=$(awk -v u="$user" '$1==u{print $2; exit}' /etc/xray/vless.txt 2>/dev/null)
      [[ -n "$uuid" ]] || { echo -e "${RED}Error: '$user' no tiene cuenta VLESS.${NC}" >&2; return 1; }
      printf 'vless://%s@%s:443?type=ws&security=tls&encryption=none&path=%s&host=%s&sni=%s%s#%s-VLESS-WS\n' \
        "$uuid" "$DOMAIN" "%2Fvless" "$DOMAIN" "$DOMAIN" "${INSECURE_PARAM:-}" "$user"
      ;;
    trojan-ws-tls)
      pass=$(awk -v u="$user" '$1==u{print $2; exit}' /etc/xray/trojan.txt 2>/dev/null)
      [[ -n "$pass" ]] || { echo -e "${RED}Error: '$user' no tiene cuenta Trojan.${NC}" >&2; return 1; }
      printf 'trojan://%s@%s:443?type=ws&security=tls&path=%s&host=%s&sni=%s%s#%s\n' \
        "$pass" "$DOMAIN" "%2Ftrojan" "$DOMAIN" "$DOMAIN" "${INSECURE_PARAM:-}" "$user"
      ;;
    vless-grpc)
      uuid=$(awk -v u="$user" '$1==u{print $2; exit}' /etc/xray/vless.txt 2>/dev/null)
      [[ -n "$uuid" ]] || { echo -e "${RED}Error: '$user' no tiene cuenta VLESS.${NC}" >&2; return 1; }
      printf 'vless://%s@%s:443?type=grpc&security=tls&encryption=none&serviceName=grpc-svc&sni=%s%s&alpn=h2#%s-VLESS-gRPC\n' \
        "$uuid" "$DOMAIN" "$DOMAIN" "${INSECURE_PARAM:-}" "$user"
      ;;
    vmess-ws-tls)
      uuid=$(awk -v u="$user" '$1==u{print $2; exit}' /etc/xray/vmess.txt 2>/dev/null)
      [[ -n "$uuid" ]] || { echo -e "${RED}Error: '$user' no tiene cuenta VMess.${NC}" >&2; return 1; }
      vmess_json="{\"v\":\"2\",\"ps\":\"${user}-TLS-WS\",\"add\":\"${DOMAIN}\",\"port\":\"443\",\"id\":\"${uuid}\",\"aid\":\"0\",\"net\":\"ws\",\"type\":\"none\",\"host\":\"${DOMAIN}\",\"path\":\"/vmess\",\"tls\":\"tls\",\"sni\":\"${DOMAIN}\"}"
      printf 'vmess://%s\n' "$(echo -n "$vmess_json" | base64 -w 0)"
      ;;
    vless-xhttp)
      uuid=$(awk -v u="$user" '$1==u{print $2; exit}' /etc/xray/vless.txt 2>/dev/null)
      [[ -n "$uuid" ]] || { echo -e "${RED}Error: '$user' no tiene cuenta VLESS.${NC}" >&2; return 1; }
      printf 'vless://%s@%s:443?type=xhttp&security=tls&encryption=none&path=%s&host=%s&sni=%s%s&mode=auto&alpn=h2%%2Chttp%%2F1.1#%s-VLESS-XHTTP\n' \
        "$uuid" "$DOMAIN" "%2Fxhttp" "$DOMAIN" "$DOMAIN" "${INSECURE_PARAM:-}" "$user"
      ;;
    *)
      echo -e "${RED}Error: combinación inválida '$combo'.${NC}" >&2; return 1
      ;;
  esac
  return 0
}

show_xray_combos() {
  clear
  echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
  echo -e "                   ${BOLD}ENLACE XRAY POR COMBINACIÓN${NC}"
  echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
  echo -e " [1] VLESS + WS + TLS (443)"
  echo -e " [2] Trojan + WS + TLS (443)"
  echo -e " [3] VLESS + gRPC (443)"
  echo -e " [4] VMess + WS + TLS (443)"
  echo -e " [5] VLESS + XHTTP (443)"
  read -rp " Usuario: " user
  read -rp " Selecciona combinación: " _combo_choice
  case "$_combo_choice" in
    1) _combo="vless-ws-tls" ;;
    2) _combo="trojan-ws-tls" ;;
    3) _combo="vless-grpc" ;;
    4) _combo="vmess-ws-tls" ;;
    5) _combo="vless-xhttp" ;;
    *) echo -e "${RED}Error: Combinación inválida.${NC}"; pause_return; return 1 ;;
  esac
  if ! valid_username "$user"; then echo -e "${RED}Error: Nombre de usuario inválido.${NC}"; pause_return; return 1; fi
  echo -e "\n${BLUE}[ ${user} — ${_combo} ]${NC}"
  xray_link_combo "$user" "$_combo" || { pause_return; return 1; }
  pause_return
}

# --- SSH USER FUNCTIONS ---
list_ssh_users() {
  local u exp limit online state exp_iso
  echo -e "\n${BLUE}CUENTAS SSH DEL PANEL${NC}"
  printf '  %-20s %-12s %-10s %-9s %s\n' "USUARIO" "EXPIRA" "LÍMITE" "EN LÍNEA" "ESTADO"
  while IFS= read -r u; do
    [[ -z "$u" ]] && continue
    exp=$(chage -l "$u" 2>/dev/null | awk -F": " '/Account expires/ {print $2}')
    [[ -z "$exp" ]] && exp="nunca"
    limit=$(ssh_limit_get "$u")
    [[ -z "$limit" ]] && limit="sin límite"
    online=$(ssh_count_online "$u")
    state="activa"
    if [[ "$exp" != "nunca" && "$exp" != "never" ]]; then
      exp_iso=$(date -d "$exp" +"%Y-%m-%d" 2>/dev/null || true)
      if [[ -n "$exp_iso" && "$exp_iso" < "$(date +%Y-%m-%d)" ]]; then state="expirada"; fi
    fi
    printf '  %-20s %-12s %-10s %-9s %s\n' "$u" "$exp" "$limit" "$online" "$state"
  done < <(list_real_users)
  pause_return
}
list_real_users() {
  if [[ -s "$SSH_REGISTRY" ]]; then
    grep -v '^[[:space:]]*$' "$SSH_REGISTRY" 2>/dev/null | sort -u
  else
    awk -F: '$3 >= 1000 && $7 == "/bin/false" {print $1}' /etc/passwd 2>/dev/null
  fi
}

select_user() {
  local title="$1" i=1 u
  local -a panel_users=()
  mapfile -t USERS < <(list_real_users)
  for u in "${USERS[@]}"; do
    is_protected_user "$u" || panel_users+=("$u")
  done
  USERS=("${panel_users[@]}")
  if (( ${#USERS[@]} == 0 )); then
    echo -e "${RED}No hay cuentas SSH del panel.${NC}"
    return 1
  fi
  echo -e "${BLUE}${title}${NC}"
  for u in "${USERS[@]}"; do
    echo "  [$i] $u"
    i=$((i+1))
  done
  read -rp " Selecciona: " SELECTED_INDEX
  [[ "$SELECTED_INDEX" =~ ^[0-9]+$ ]] || { echo -e "${RED}Selección inválida.${NC}"; return 1; }
  (( SELECTED_INDEX >= 1 && SELECTED_INDEX <= ${#USERS[@]} )) || { echo -e "${RED}Selección fuera de rango.${NC}"; return 1; }
  SELECTED_USER="${USERS[$((SELECTED_INDEX-1))]}"
  return 0
}

create_user() {
  local user pass pass2 days conn_limit exp ua_err cp_err IP CURRENT_NS _snap
  while true; do
    read -rp " Nombre de usuario (00 para cancelar): " user
    user="$(printf '%s' "$user" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
    [[ "$user" == "00" || -z "$user" ]] && return
    if ! valid_username "$user"; then
      echo -e "${RED}  Error: usuario inválido. Usa 3-32 caracteres: letra inicial, letras, números, _ . -${NC}\n"
      continue
    fi
    if is_protected_user "$user"; then
      echo -e "${RED}  Error: ese nombre es una cuenta del sistema, no se puede crear como cuenta del panel.${NC}\n"
      continue
    fi
    if id "$user" >/dev/null 2>&1; then
      echo -e "${RED}  Error: El usuario ya existe.${NC}\n"
      continue
    fi
    break
  done
  while true; do
    read -rp "  Contraseña: " pass; echo
    [[ "$pass" == "00" ]] && return
    pass="$(printf '%s' "$pass" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
    if [[ -z "$pass" ]]; then echo -e "${RED}  Error: La contraseña no puede estar vacía.${NC}\n"; continue; fi
    if (( ${#pass} < 4 || ${#pass} > 64 )); then echo -e "${RED}  Error: La contraseña debe tener entre 4 y 64 caracteres.${NC}\n"; continue; fi
    if [[ "$pass" =~ [[:space:]:@] ]]; then echo -e "${RED}  Error: La contraseña no puede contener espacios, ':' ni '@'.${NC}\n"; continue; fi
    read -rp "  Confirmar contraseña: " pass2; echo
    if [[ "$pass" != "$pass2" ]]; then echo -e "${RED}  Error: Las contraseñas no coinciden.${NC}\n"; continue; fi
    break
  done
  while true; do
    read -rp " Validez (Días): " days
    [[ "$days" == "00" ]] && return
    if ! valid_days "$days"; then echo -e "${RED}  Error: Días inválidos (número mayor que 0).${NC}\n"; continue; fi
    break
  done
  exp=$(date -d "+${days} days" +"%Y-%m-%d") || { echo -e "${RED}  Error: no se pudo calcular la expiración.${NC}"; return 1; }
  read -rp " Límite de conexiones simultáneas [1, 0 = sin límite]: " conn_limit
  conn_limit="$(printf '%s' "$conn_limit" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
  [[ -z "$conn_limit" ]] && conn_limit=1
  if ! [[ "$conn_limit" =~ ^[0-9]+$ ]]; then echo -e "${RED}  Error: Límite inválido.${NC}"; return 1; fi
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}  Error: no se pudo crear el respaldo previo; no se crea la cuenta.${NC}"; return 1; }
  echo -e "  Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  ua_err=$(useradd -s /bin/false -M -e "$exp" "$user" 2>&1 1>/dev/null) || {
    echo -e "${RED}  Error al crear el usuario: $ua_err${NC}"
    echo "$(date '+%Y-%m-%d %H:%M:%S') create_user user=$user err=$ua_err" >> /var/log/deekayvpn-menu-errors.log 2>/dev/null || true
    return 1
  }
  cp_err=$(printf '%s:%s\n' "$user" "$pass" | chpasswd 2>&1 1>/dev/null) || {
    echo -e "${RED}  Error al asignar la contraseña: $cp_err${NC}"
    echo "$(date '+%Y-%m-%d %H:%M:%S') create_user user=$user err=$cp_err" >> /var/log/deekayvpn-menu-errors.log 2>/dev/null || true
    userdel "$user" 2>/dev/null || true
    return 1
  }
  ssh_registry_add "$user"
  ssh_limit_set "$user" "$conn_limit"
  # Guardar la contraseña en el registro de clientes (conservando el
  # token de suscripción si ya existía) para que la ficha en [02]
  # Clientes la muestre; sin esto decía «no guardada» aunque la cuenta
  # se hubiera creado desde el panel.
  client_db_put "$user" "$pass" "$(client_db_field "$user" 3)" \
    || echo -e "${YELLOW}Advertencia: no se pudo guardar la contraseña en el registro de clientes (no se podrá volver a mostrar en Clientes).${NC}"
  ssh_account_summary "$user" "$pass" "$exp" "$conn_limit"
  pause_return
}

delete_user() {
  local typed="" _snap=""
  if ! select_user "DELETE SSH USER"; then pause_return; return; fi
  if is_protected_user "$SELECTED_USER"; then
    echo -e "${RED}No se puede eliminar la cuenta de acceso al servidor ($SELECTED_USER).${NC}"
    pause_return; return
  fi
  echo -e "${YELLOW}Vas a eliminar la cuenta SSH '$SELECTED_USER' y todos sus datos.${NC}"
  read -rp " Escribe el nombre de usuario para confirmar: " typed
  if [[ "$typed" != "$SELECTED_USER" ]]; then
    echo -e "${RED}El nombre no coincide. Eliminación cancelada.${NC}"
    pause_return; return
  fi
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se elimina nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  pkill -u "$SELECTED_USER" 2>/dev/null || true
  if userdel -r -f "$SELECTED_USER" 2>/dev/null || userdel -f "$SELECTED_USER" 2>/dev/null; then
    ssh_registry_del "$SELECTED_USER"
    ssh_limit_del "$SELECTED_USER"
    protect_db_forget "$SELECTED_USER" ssh
    echo -e "${BLUE}✔ Usuario '$SELECTED_USER' eliminado.${NC}"
  else
    echo -e "${RED}Error: no se pudo eliminar '$SELECTED_USER'.${NC}"
  fi
  pause_return
}

extend_user() {
  local days current current_iso base new_exp _snap
  if ! select_user "EXTEND SSH USER"; then pause_return; return; fi
  if is_protected_user "$SELECTED_USER"; then
    echo -e "${RED}No se puede extender la cuenta de acceso al servidor ($SELECTED_USER).${NC}"
    pause_return; return
  fi
  read -rp " Días a Agregar: " days
  if ! valid_days "$days"; then echo -e "${RED}Error: Días inválidos (número mayor que 0).${NC}"; pause_return; return; fi
  current=$(chage -l "$SELECTED_USER" 2>/dev/null | awk -F": " '/Account expires/ {print $2}')
  base="$(date +%Y-%m-%d)"
  if [[ -n "$current" && "$current" != "never" ]]; then
    current_iso=$(date -d "$current" +"%Y-%m-%d" 2>/dev/null || true)
    if [[ -n "$current_iso" && "$current_iso" > "$base" ]]; then base="$current_iso"; fi
  fi
  new_exp=$(date -d "$base +$days days" +%Y-%m-%d) || { echo -e "${RED}Error: no se pudo calcular la nueva expiración.${NC}"; pause_return; return; }
  if [[ "$new_exp" < "$(date +%Y-%m-%d)" ]]; then echo -e "${RED}Error: la nueva expiración quedó en el pasado.${NC}"; pause_return; return; fi
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  if chage -E "$new_exp" "$SELECTED_USER" 2>/dev/null; then
    echo -e "\n${BLUE}✔ ¡Éxito! Cuenta extendida.${NC}\nNueva Expiración: $new_exp"
  else
    echo -e "${RED}Error al extender la cuenta.${NC}"
  fi
  pause_return
}

# --- Monitor ---
_proto_monitor_table() {
  # _proto_monitor_table <título> <db> <tsv>
  # Protocolos SIN sesiones en vivo: una línea por cuenta,
  # "<usuario>, expira <fecha>, <límite o "sin límite">".
  # Sin cuentas, no imprime nada (la sección se omite).
  local title="$1" db="$2" tsv="$3"
  local u _sec exp max i
  local -a _u=() _e=() _m=()
  if [[ -s "$db" ]]; then
    while read -r u _sec exp; do
      [[ -z "$u" ]] && continue
      max=$(proto_limit_get "$tsv" "$u")
      [[ -z "$max" ]] && max="sin límite"
      _u+=("$u")
      _e+=("${exp:-?}")
      _m+=("$max")
    done < "$db"
  fi
  (( ${#_u[@]} == 0 )) && return 0
  if (( ${#_u[@]} == 1 )); then
    echo -e "    ${BLUE}${title}${NC} — ${_u[0]}, expira ${_e[0]}, ${_m[0]}"
  else
    echo -e "    ${BLUE}${title}${NC}"
    for i in "${!_u[@]}"; do
      echo "      ${_u[$i]} — expira ${_e[$i]} — ${_m[$i]}"
    done
  fi
}
online_users() {
  local u online max total_online total_max
  local _xu _xn _xm _xuuid _xexp _xray_total_seen _xray_total_max _xray_counts_tmp _f
  local _row _slowdns_state _udp_state _slip_state
  local -a _ssh_rows=()
  total_online=0
  total_max=0
  clear
  while IFS= read -r u; do
    [[ -z "$u" ]] && continue
    is_protected_user "$u" && continue
    online=$(ssh_count_online "$u")
    max=$(ssh_limit_get "$u")
    [[ -z "$max" ]] && max="sin límite"
    total_online=$((total_online + online))
    [[ "$max" != "sin límite" ]] && total_max=$((total_max + max))
    if [[ "$max" != "sin límite" ]] && (( online > max )); then
      _row=$(printf '      %-20s %s / %s %b' "$u" "$online" "$max" "${RED}(Multi-Login)${NC}")
    elif [[ "$max" != "sin límite" ]] && (( online == max )); then
      _row=$(printf '      %-20s %s / %s %b' "$u" "$online" "$max" "${YELLOW}(al límite)${NC}")
    else
      _row=$(printf '      %-20s %s / %s' "$u" "$online" "$max")
    fi
    _ssh_rows+=("$_row")
  done < <(list_real_users)
  echo -e "  ${BLUE}MONITOR DE SESIONES ACTIVAS${NC}"
  echo -e "    ${BLUE}SSH${NC} — conectados: ${YELLOW}${total_online}${NC} | máximo total: ${YELLOW}${total_max}${NC}"
  (( ${#_ssh_rows[@]} > 0 )) && printf '%s\n' "${_ssh_rows[@]}"
  if [[ -f /var/log/xray/access.log ]]; then
    echo -e "  ${BLUE}XRAY — vistos recientemente (últimos 15 min, solo lectura)${NC}"
    printf '  %-20s %-9s %s\n' "USUARIO" "EN LÍNEA" "MÁXIMO"
    echo "  ------------------------------------------------"
    _xray_total_seen=0; _xray_total_max=0
    _xray_counts_tmp=$(mktemp /tmp/xray-monitor.XXXXXX) || _xray_counts_tmp=""
    if [[ -n "$_xray_counts_tmp" ]]; then
      xray_recent_counts > "$_xray_counts_tmp" 2>/dev/null || true
      declare -A _xray_all_users=() _xray_seen_map=()
      while IFS=$'\t' read -r _xu _xn; do
        [[ -n "$_xu" ]] || continue
        _xray_seen_map["$_xu"]="${_xn:-0}"
        _xray_all_users["$_xu"]=1
      done < "$_xray_counts_tmp"
      for _f in /etc/xray/vless.txt /etc/xray/vmess.txt /etc/xray/trojan.txt /etc/xray/reality.txt /etc/xray/shadowsocks.txt /etc/xray/shadowsocks-legacy.txt; do
        [[ -f "$_f" ]] || continue
        while read -r _xu _xuuid _xexp; do
          [[ -n "$_xu" ]] || continue
          _xray_all_users["$_xu"]=1
        done < "$_f"
      done
      for _xu in $(printf '%s\n' "${!_xray_all_users[@]}" | sort); do
        [[ -n "$_xu" ]] || continue
        _xn="${_xray_seen_map[$_xu]:-0}"
        _xm=$(xray_limit_get "$_xu")
        if [[ -z "$_xm" ]]; then _xm="sin límite"; else _xray_total_max=$((_xray_total_max + _xm)); fi
        _xray_total_seen=$((_xray_total_seen + _xn))
        if (( _xn > 0 )); then
          if [[ "$_xm" != "sin límite" ]] && (( _xn > _xm )); then
            printf '  %-20s %-9s %s %b\n' "$_xu" "$_xn" "$_xm" "${RED}(Multi-Login)${NC}"
          elif [[ "$_xm" != "sin límite" ]] && (( _xn == _xm )); then
            printf '  %-20s %-9s %s %b\n' "$_xu" "$_xn" "$_xm" "${YELLOW}(al límite)${NC}"
          else
            printf '  %-20s %-9s %s\n' "$_xu" "$_xn" "$_xm"
          fi
        fi
      done
      unset _xray_all_users _xray_seen_map
      rm -f "$_xray_counts_tmp"
    fi
    echo "  ------------------------------------------------"
    echo -e "  Total vistos: ${YELLOW}${_xray_total_seen}${NC} (conexiones en 15 min)"
    echo -e "  Máximo total: ${YELLOW}${_xray_total_max}${NC} (suma de los máximos por cuenta)"
  fi
  _proto_monitor_table "Hysteria 1" "$HYST_USER_DB" "$HYST_LIMIT_TSV"
  _proto_monitor_table "Hysteria 2" "$HYST2_USER_DB" "$HYST2_LIMIT_TSV"
  _proto_monitor_table "ZiVPN" "$ZIVPN_USER_DB" "$ZIVPN_LIMIT_TSV"
  if systemctl is-active --quiet server-sldns 2>/dev/null; then _slowdns_state="activo"; else _slowdns_state="inactivo"; fi
  if systemctl is-active --quiet udp-custom 2>/dev/null; then _udp_state="activo"; else _udp_state="inactivo"; fi
  if systemctl is-active --quiet slipstream 2>/dev/null; then _slip_state="activo"; else _slip_state="inactivo"; fi
  echo "    SlowDNS: ${_slowdns_state} | UDP Custom: ${_udp_state} | SlipStream: ${_slip_state}"
  if systemctl is-active --quiet mtproto 2>/dev/null; then _mtproto_state="activo"; else _mtproto_state="inactivo"; fi
  if systemctl is-active --quiet naiveproxy 2>/dev/null; then _naive_state="activo"; else _naive_state="inactivo"; fi
  if systemctl is-active --quiet snell-server 2>/dev/null; then _snell_state="activo"; else _snell_state="inactivo"; fi
  if systemctl is-active --quiet brook-server 2>/dev/null; then _brook_state="activo"; else _brook_state="inactivo"; fi
  echo "    MTProto: ${_mtproto_state} | NaïveProxy: ${_naive_state} | Snell: ${_snell_state} | Brook: ${_brook_state}"
  pause_return
}

# --- Service Controls ---
restart_service() {
  local -a services=() _split=()
  local part=""
  if (( $# == 0 )); then echo -e "${RED}restart_service: falta el nombre del servicio.${NC}"; return 1; fi
  for part in "$@"; do
    read -ra _split <<< "$part"
    services+=("${_split[@]}")
  done
  systemctl restart "${services[@]}" 2>/dev/null || true
}

service_control_menu() {
  while true; do
    clear
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    echo -e "                   ${BOLD}CONTROL DE SERVICIOS${NC}"
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    menu_options \
      "[${BLUE}01${NC}] Reiniciar Todos Los Servicios" \
      "[${BLUE}02${NC}] Reiniciar SSH" \
      "[${BLUE}03${NC}] Reiniciar Proxies WebSocket de Node" \
      "[${BLUE}04${NC}] Reiniciar Stunnel y Xray Core" \
      "[${BLUE}05${NC}] Reiniciar Squid Proxy y Nginx" \
      "[${BLUE}06${NC}] Reiniciar UDP (SlowDNS/Hysteria)" \
      "[${BLUE}07${NC}] Reiniciar Multiplexor DNS" \
      "[${BLUE}08${NC}] Reiniciar VPN clásicas" \
      "[${BLUE}09${NC}] Reiniciar protocolos nicho" \
      "[${BLUE}00${NC}] Atrás"
    read -rp "  Selecciona una opción: " opt
    case "$opt" in
      1|01) restart_service "ssh stunnel4 sslh squid nginx server-sldns hysteria-server hysteria2-server tuic-server badvpn ws-proxy@10080 ws-proxy@25 ws-proxy@2082 ws-proxy@2086 xray slipstream danted dnsdist wg-quick@wg0 openvpn-server@server-tcp openvpn-server@server-udp strongswan-starter ocserv mtproto naiveproxy snell-server brook-server" "All Services"; pause_return ;;
      2|02) restart_service "ssh" "SSH"; pause_return ;;
      3|03) restart_service "ws-proxy@10080 ws-proxy@25 ws-proxy@2082 ws-proxy@2086" "Node WebSocket Proxies"; pause_return ;;
      4|04) restart_service "stunnel4 xray" "Stunnel & Xray Core"; pause_return ;;
      5|05) restart_service "squid nginx" "Squid Proxy & Nginx"; pause_return ;;
      6|06) restart_service "server-sldns hysteria-server hysteria2-server tuic-server badvpn" "UDP Core Services"; pause_return ;;
      7|07) restart_service "dnsdist slipstream danted" "Multiplexor (dnsdist/Slipstream/Dante)"; pause_return ;;
  8|08) restart_service "wg-quick@wg0 openvpn-server@server-tcp openvpn-server@server-udp strongswan-starter ocserv" "VPN Clásicas"; pause_return ;;
      9|09) restart_service "mtproto naiveproxy snell-server brook-server" "Protocolos Nicho"; pause_return ;;
      0|00) break ;;
      *) echo -e "${RED}Opción inválida.${NC}"; sleep 1 ;;
    esac
  done
}

# --- Backup & Restore ---
backup_snapshot() {
  local out=""
  echo -e "\nCreando respaldo..."
  out=$(backup_snapshot_quiet) || {
    echo -e "${RED}Error: no se pudo crear el respaldo.${NC}"
    pause_return
    return 1
  }
  echo -e "\n${BLUE}✔ ¡Respaldo creado exitosamente!${NC}\nUbicación: ${YELLOW}$out${NC}"
  echo -e "Restaurar con: ${YELLOW}tar -xzf $out -C /${NC} y luego reiniciar los servicios."
  pause_return
}

restore_snapshot() {
  clear
  echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
  echo -e "                   ${BOLD}RESTAURAR CONFIGURACIÓN${NC}"
  echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
  _nullglob_was_set=0; shopt -q nullglob && _nullglob_was_set=1
  shopt -s nullglob
  backups=(/root/nexora-tunnel_backup_*.tar.gz)
  (( _nullglob_was_set == 0 )) && shopt -u nullglob
  if [ ${#backups[@]} -eq 0 ]; then echo -e "${RED}  No se encontraron archivos de respaldo en /root/.${NC}"; pause_return; return; fi
  echo -e "  Respaldos Disponibles:\n"
  for i in "${!backups[@]}"; do printf "  [${BLUE}%02d${NC}] %s\n" $((i+1)) "$(basename "${backups[$i]}")"; done
  echo -e "\n  [${BLUE}00${NC}] Cancelar\n"
  read -rp "  Selecciona respaldo a restaurar: " sel
  if [[ "$sel" == "00" || "$sel" == "0" ]]; then return; fi
  if ! [[ "$sel" =~ ^[0-9]+$ ]] || [ "$sel" -le 0 ] || [ "$sel" -gt "${#backups[@]}" ]; then echo -e "${RED}Selección inválida.${NC}"; pause_return; return; fi
  idx=$((sel-1))
  if [ -n "${backups[$idx]}" ]; then
    echo -e "\nRestaurando ${YELLOW}$(basename "${backups[$idx]}")${NC}..."
  tar -tzf "${backups[$idx]}" >/dev/null 2>&1 || { echo -e "${RED}Error: el archivo de respaldo no es válido.${NC}"; pause_return; return; }
  echo -e "\nContenido del respaldo:"
  tar -tzf "${backups[$idx]}" 2>/dev/null | head -n 20
  read -rp "¿Restaurar este respaldo? Se sobrescribirá la configuración actual. [y/N]: " _confirm
  [[ "$_confirm" =~ ^[Yy]$ ]] || { echo "Restauración cancelada."; pause_return; return; }
    tar -xzf "${backups[$idx]}" -C /
    systemctl daemon-reload; systemctl restart ssh stunnel4 sslh squid nginx server-sldns hysteria-server hysteria2-server tuic-server badvpn ws-proxy@10080 ws-proxy@25 ws-proxy@2082 ws-proxy@2086 xray slipstream danted dnsdist wg-quick@wg0 openvpn-server@server-tcp openvpn-server@server-udp strongswan-starter ocserv mtproto naiveproxy snell-server brook-server 2>/dev/null || true
    echo -e "${BLUE}✔ ¡Restauración completa!${NC}"
  else echo -e "${RED}Selección inválida.${NC}"; fi
  pause_return
  (( _nullglob_was_set == 0 )) && shopt -u nullglob 2>/dev/null || true
}

# --- System Utilities ---
utilities_menu() {
  while true; do
    clear
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    echo -e "                   ${BOLD}UTILIDADES DEL SISTEMA${NC}"
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    echo -e "  [${BLUE}1${NC}] Activar BBR Nativo del Kernel (Rápido y Silencioso)"
    echo -e "  [${BLUE}2${NC}] Verificar Desbloqueos de Netflix y Streaming (Inglés)"
    echo -e "  [${BLUE}0${NC}] Atrás\n"
    read -rp "  Selecciona una opción: " subopt
    case "$subopt" in 
      1) 
         echo -e "\nActivando BBR Nativo del Kernel..."
         # Ubuntu 26.04 ya no trae /etc/sysctl.conf: se usa un drop-in.
         mkdir -p /etc/sysctl.d
         printf 'net.core.default_qdisc=fq\nnet.ipv4.tcp_congestion_control=bbr\nnet.core.rmem_max=16777216\nnet.core.wmem_max=16777216\nnet.ipv4.tcp_rmem=4096 87380 16777216\nnet.ipv4.tcp_wmem=4096 65536 16777216\n' > /etc/sysctl.d/99-nexora-bbr.conf
         sysctl -p /etc/sysctl.d/99-nexora-bbr.conf >/dev/null 2>&1
         if [[ "$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null)" == "bbr" && "$(sysctl -n net.core.default_qdisc 2>/dev/null)" == "fq" ]]; then echo -e "${BLUE}✔ ¡BBR Activado Exitosamente!${NC}"
         else echo -e "${RED}✖ Fallo al activar BBR (puede que el kernel no lo soporte).${NC}"; fi
         pause_return
         ;; 
      2) 
         clear
         echo -e "${YELLOW}Ejecutando Verificación de Restricción Regional (Inglés)...${NC}\n"
         nexora-tunnel doctor 2>/dev/null || echo -e "${YELLOW}nexora-tunnel doctor no disponible en esta instalación.${NC}"
         echo ""
         pause_return 
         ;;
      0) break ;;
      *) echo -e "${RED}Opción inválida.${NC}"; sleep 1 ;;
    esac
  done
}

# --- Domain & DNS Management ---
change_domain() {
    clear
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    echo -e "                 ${BOLD}CAMBIAR DOMINIO DEL SERVIDOR${NC}"
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    current_dom=$(cat /etc/nexora-tunnel/deekayvpn/domain.txt 2>/dev/null || echo "No configurado")
    current_cert=$(cat /etc/xray/cert_type 2>/dev/null || echo "desconocido")
    echo -e " Dominio/IP Actual: ${YELLOW}$current_dom${NC}  (certificado: ${YELLOW}$current_cert${NC})\n"
    read -rp " Ingresa Nuevo Dominio o IP: " new_dom
  if ! valid_domain "$new_dom"; then echo -e "${RED}Error: dominio inválido.${NC}"; pause_return; return; fi

    if [ -z "$new_dom" ]; then echo -e "\n${RED}Acción cancelada.${NC}"; pause_return; return; fi
    if [ "$new_dom" = "$current_dom" ]; then echo -e "\n${RED}Es el mismo dominio/IP, sin cambios.${NC}"; pause_return; return; fi

    SERVER_IP=$(curl -4 -s --max-time 2 https://ipv4.icanhazip.com || hostname -I | awk '{print $1}')

    if [[ "$new_dom" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        echo -e "\n${YELLOW}Generando certificado autofirmado para la IP $new_dom...${NC}"
        systemctl stop xray 2>/dev/null || true
        openssl req -x509 -nodes -days 3650 -newkey rsa:2048 \
          -keyout /etc/xray/xray.key \
          -out /etc/xray/xray.crt \
          -subj "/CN=${new_dom}/O=Nexora Tunnel/C=US" \
          -addext "subjectAltName=IP:${new_dom}"
        echo "selfsigned" > /etc/xray/cert_type
        rm -f /etc/cron.d/certbot-renew
        NEW_CERT_TYPE="selfsigned"
    else
        echo -e "\n${YELLOW}Verificando que $new_dom resuelva a $SERVER_IP...${NC}"
        command -v dig >/dev/null 2>&1 || apt-get install -y dnsutils >/dev/null 2>&1
        DOMAIN_IP=$(dig +short "$new_dom" @8.8.8.8 | tail -1)
        if [ "$DOMAIN_IP" != "$SERVER_IP" ]; then
            # Dominio detrás de un proxy/CDN (por ejemplo Cloudflare):
            # resuelve a otra IP y Let's Encrypt no puede verificarlo.
            # No se falla: se omite Let's Encrypt y se sigue con un
            # certificado autofirmado para el dominio.
            echo -e "\n${YELLOW}⚠ ADVERTENCIA: $new_dom resuelve a ${DOMAIN_IP:-sin respuesta}, no a $SERVER_IP.${NC}"
            echo -e "  Parece estar detrás de un proxy/CDN (por ejemplo Cloudflare)."
            echo -e "  Let's Encrypt no puede verificarlo y se omite."
            echo -e "  Se usará un certificado autofirmado para $new_dom; los clientes"
            echo -e "  deberán activar 'allowInsecure' para el TLS en el puerto 443."
            echo -e "\n${YELLOW}Generando certificado autofirmado para el dominio $new_dom...${NC}"
            systemctl stop xray 2>/dev/null || true
            openssl req -x509 -nodes -days 3650 -newkey rsa:2048 \
              -keyout /etc/xray/xray.key \
              -out /etc/xray/xray.crt \
              -subj "/CN=${new_dom}/O=Nexora Tunnel/C=US" \
              -addext "subjectAltName=DNS:${new_dom}"
            echo "selfsigned" > /etc/xray/cert_type
            rm -f /etc/cron.d/certbot-renew
            NEW_CERT_TYPE="selfsigned"
        else
            echo -e "${BLUE}Dominio verificado. Solicitando certificado Let's Encrypt...${NC}"
            command -v certbot >/dev/null 2>&1 || apt-get install -y certbot >/dev/null 2>&1
            systemctl stop xray 2>/dev/null || true
            systemctl stop nginx 2>/dev/null || true
            if [ -n "${NEXORA_TUNNEL_ACME_EMAIL:-}" ]; then
                _acme_args=(--email "$NEXORA_TUNNEL_ACME_EMAIL")
            else
                _acme_args=(--register-unsafely-without-email)
            fi
            if ! certbot certonly --standalone --non-interactive --agree-tos "${_acme_args[@]}" -d "${new_dom}"; then
                echo -e "\n${RED}✘ Falló la emisión del certificado Let's Encrypt. No se cambió el dominio.${NC}"
                systemctl start xray 2>/dev/null || true
                pause_return; return
            fi
            install -m 644 "/etc/letsencrypt/live/${new_dom}/fullchain.pem" /etc/xray/xray.crt
            install -m 600 "/etc/letsencrypt/live/${new_dom}/privkey.pem" /etc/xray/xray.key
            echo "letsencrypt" > /etc/xray/cert_type
            NEW_CERT_TYPE="letsencrypt"

            mkdir -p /etc/letsencrypt/renewal-hooks/deploy
            cat <<'EOF_RENEW' > /etc/letsencrypt/renewal-hooks/deploy/nexora-tunnel.sh
#!/bin/bash
# certbot define RENEWED_LINEAGE (directorio live/ del certificado renovado).
lineage="${RENEWED_LINEAGE:-}"
if [[ -z "$lineage" ]]; then
  for domain in $RENEWED_DOMAINS; do lineage="/etc/letsencrypt/live/$domain"; break; done
fi
[[ -n "$lineage" ]] || exit 0
# nexora-tunnel-cert-sync propaga el certificado a TODOS los servicios que
# lo usan (stunnel, Hysteria, TUIC, OpenConnect, NaïveProxy), no solo Xray.
if [[ -x /usr/local/libexec/nexora-tunnel-cert-sync ]]; then
  exec /usr/local/libexec/nexora-tunnel-cert-sync "$lineage"
fi
# Respaldo para cajas instaladas antes de existir el ayudante.
set -e
cp "$lineage/fullchain.pem" /etc/xray/xray.crt
cp "$lineage/privkey.pem" /etc/xray/xray.key
cat "$lineage/privkey.pem" "$lineage/fullchain.pem" > /etc/stunnel/stunnel.pem
chmod 600 /etc/stunnel/stunnel.pem /etc/xray/xray.key
chmod 644 /etc/xray/xray.crt
systemctl restart xray stunnel4
EOF_RENEW
            chmod +x /etc/letsencrypt/renewal-hooks/deploy/nexora-tunnel.sh
            echo "0 3 * * * root certbot renew --quiet --deploy-hook /etc/letsencrypt/renewal-hooks/deploy/nexora-tunnel.sh" > /etc/cron.d/certbot-renew
        fi
    fi

    chmod 644 /etc/xray/xray.crt
    chmod 600 /etc/xray/xray.key
    cat /etc/xray/xray.key /etc/xray/xray.crt > /etc/stunnel/stunnel.pem
    chmod 600 /etc/stunnel/stunnel.pem
    chown root:root /etc/stunnel/stunnel.pem

    echo "$new_dom" > /etc/nexora-tunnel/deekayvpn/domain.txt
    DOMAIN="$new_dom"

    # Propaga el certificado nuevo a Hysteria, TUIC, OpenConnect y
    # NaïveProxy (antes solo Xray y stunnel lo recibían).
    if [[ -x /usr/local/libexec/nexora-tunnel-cert-sync ]]; then
        /usr/local/libexec/nexora-tunnel-cert-sync \
          || echo -e "${YELLOW}Advertencia: algún servicio no recibió el certificado nuevo (ver journalctl -t nexora-tunnel-cert-sync).${NC}"
    else
        echo -e "${YELLOW}Advertencia: falta /usr/local/libexec/nexora-tunnel-cert-sync; Hysteria/TUIC/OpenConnect/NaïveProxy conservan el certificado anterior.${NC}"
    fi

    systemctl start xray 2>/dev/null || true
    if ! /usr/local/bin/xray run -test -config /etc/xray/config.json >/dev/null 2>&1; then
        echo -e "\n${RED}✘ Advertencia: el nuevo certificado no pasó la validación de Xray.${NC}"
    fi
    systemctl restart xray stunnel4 2>/dev/null || true
    systemctl restart nginx 2>/dev/null || true

    echo -e "\n${BLUE}✔ Dominio actualizado a: $new_dom${NC}"
    echo -e "${BLUE}✔ Certificado regenerado (${NEW_CERT_TYPE}) y Xray/Stunnel reiniciados.${NC}"
    echo -e "${YELLOW}Nota: los enlaces vless/vmess/trojan que ya diste a usuarios usaban el dominio/cert${NC}"
    echo -e "${YELLOW}anterior. Genera enlaces nuevos desde Clientes o desde Cuentas por protocolo > Xray > Mostrar enlaces.${NC}"
    pause_return
}

change_slowdns() {
    clear
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    echo -e "               ${BOLD}CAMBIAR NAMESERVER DE SLOWDNS${NC}"
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    svc_file="/etc/systemd/system/server-sldns.service"
    if [ ! -f "$svc_file" ]; then echo -e "${RED}Archivo de servicio SlowDNS no encontrado.${NC}"; pause_return; return; fi
    current_ns=$(grep 'ExecStart=' "$svc_file" | sed 's/.*server\.key \([^ ]*\) .*/\1/')
    echo -e " Nameserver Actual: ${YELLOW}$current_ns${NC}\n"
    read -rp " Ingresa Nuevo Nameserver (ej. ns1.dominio.com): " new_ns
  if ! valid_domain "$new_ns" || [[ "$new_ns" != *.* ]]; then echo -e "${RED}Error: el nameserver debe ser un dominio completo (ej. ns.midominio.com).${NC}"; pause_return; return; fi
    ss_dom=$(cat /etc/nexora-tunnel/deekayvpn/slipstream_domain.txt 2>/dev/null || echo "")
    if [ -n "$new_ns" ] && [ "$new_ns" = "$ss_dom" ]; then
        echo -e "\n${RED}✘ Ese dominio ya lo usa Slipstream. dnsdist enruta por dominio, no pueden ser iguales.${NC}"
        pause_return; return
    fi
    if [ -n "$new_ns" ] && [ "$new_ns" != "$current_ns" ]; then
        sed -i "s/$current_ns/$new_ns/g" "$svc_file"
  mkdir -p /etc/nexora-tunnel/deekayvpn 2>/dev/null || true
  printf '%s\n' "$new_ns" > /etc/nexora-tunnel/deekayvpn/slowdns_ns.txt 2>/dev/null || true
  chmod 600 /etc/nexora-tunnel/deekayvpn/slowdns_ns.txt 2>/dev/null || true
        systemctl daemon-reload; systemctl restart server-sldns
        echo -e "\n${BLUE}✔ Nameserver de SlowDNS actualizado a: $new_ns${NC}"
    else echo -e "\n${RED}Acción cancelada o se ingresó el mismo NS.${NC}"; fi
    pause_return
}

change_slipstream() {
    clear
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    echo -e "                     ${BOLD}SLIPSTREAM${NC}"
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    svc_file="/etc/systemd/system/slipstream.service"
    dnsdist_conf="/etc/dnsdist/dnsdist.conf"
    sldns_svc="/etc/systemd/system/server-sldns.service"

    if [ ! -f "$svc_file" ]; then
        echo -e " SlipStream no está instalado en este servidor."
        read -rp " ¿Deseas instalarlo ahora? [y/N]: " ans
        if ! [[ "$ans" =~ ^[Yy]$ ]]; then echo -e "\n${RED}Cancelado.${NC}"; pause_return; return; fi
        install_slipstream
        return
    fi

    current_dom=$(cat /etc/nexora-tunnel/deekayvpn/slipstream_domain.txt 2>/dev/null || echo "No configurado")
    echo -e " Dominio Actual: ${YELLOW}$current_dom${NC}\n"
    read -rp " Ingresa Nuevo Dominio (enter para dejarlo igual): " new_dom
  if ! valid_domain "$new_dom"; then echo -e "${RED}Error: dominio inválido.${NC}"; pause_return; return; fi
    [ -z "$new_dom" ] && { echo -e "\n${RED}Sin cambios.${NC}"; pause_return; return; }
    current_ns=$(grep 'ExecStart=' "$sldns_svc" 2>/dev/null | sed 's/.*server\.key \([^ ]*\) .*/\1/')
    if [ "$new_dom" = "$current_ns" ]; then
        echo -e "\n${RED}✘ Ese dominio ya lo usa SlowDNS. dnsdist enruta por dominio, no pueden ser iguales.${NC}"
        pause_return; return
    fi
    if [ "$new_dom" != "$current_dom" ]; then
        sed -i "s/--domain ${current_dom} /--domain ${new_dom} /" "$svc_file"
        [ -f "$dnsdist_conf" ] && sed -i "s/${current_dom}\./${new_dom}./g" "$dnsdist_conf"
        echo "$new_dom" > /etc/nexora-tunnel/deekayvpn/slipstream_domain.txt
        systemctl daemon-reload; systemctl restart slipstream dnsdist
        echo -e "\n${BLUE}✔ Dominio de Slipstream actualizado a: $new_dom${NC}"
    else echo -e "\n${RED}Se ingresó el mismo dominio, sin cambios.${NC}"; fi
    pause_return
}

# --- INSTALAR PROTOCOLOS (opción 06) — Nexora Tunnel ---
# Bloque autocontenido para legacy/menu/menu.sh (ancla: justo antes de
# install_slipstream()). Adapta los pasos de legacy/modules/66-tuic.sh
# … 6e-brook.sh y 50-xray.sh (mismos puertos, rutas, versiones fijadas,
# helpers y crons); NO hace `source` de ningún módulo (son código
# lineal de nivel superior) ni ejecuta el instalador completo.
# Reglas: solo BLUE/WHITE/RED/YELLOW/NC/BOLD; nombre "Nexora Tunnel";
# contraseñas visibles (nunca `read -s`); sin cambios de firewall en
# vivo (sin `iptables` directo ni `netfilter-persistent save` — los
# puertos ya están en 40-base.sh; las unidades *-nat.service de los
# módulos se escriben tal cual porque restauran el MASQUERADE necesario
# para el enrutado); sin reboot. Cada función conserva users.txt,
# claves, PSK y secretos existentes (solo crea valores por defecto si
# no existen) y es idempotente. DOMAIN viene de menu.sh (L27).
# Ver DESIGN.md (matriz de detección, enfoque por protocolo) y
# SPLICE.md (anclas de inserción y guardas) en work/install-draft/.

# --- Ayudantes internos (prefijo _proto_) ---

# _proto_display_name <clave> — nombre visible del protocolo.
_proto_display_name() {
  case "${1:-}" in
    tuic) echo "TUIC" ;;
    wireguard) echo "WireGuard" ;;
    openvpn) echo "OpenVPN" ;;
    ikev2) echo "IKEv2" ;;
    openconnect) echo "OpenConnect" ;;
    mtproto) echo "MTProto" ;;
    naiveproxy) echo "NaïveProxy" ;;
    snell) echo "Snell" ;;
    brook) echo "Brook" ;;
    reality) echo "VLESS + Reality" ;;
    shadowsocks) echo "Shadowsocks" ;;
    xray) echo "Xray" ;;
    hysteria) echo "Hysteria v1" ;;
    hysteria2) echo "Hysteria 2" ;;
    zivpn) echo "ZiVPN" ;;
    slowdns) echo "SlowDNS" ;;
    udp-custom) echo "UDP Custom" ;;
    slipstream) echo "SlipStream" ;;
    ssh) echo "SSH" ;;
    *) echo "${1:-desconocido}" ;;
  esac
}

# _proto_bin <comando> — 0 si el binario está en PATH.
_proto_bin() { command -v "$1" >/dev/null 2>&1; }

# _proto_unit_exists <unidad> — 0 si existe el archivo de unidad.
# PROTO_UNIT_DIR (solo tests) se comprueba antes que los directorios
# reales; en la caja siempre está vacío y no cambia nada.
_proto_unit_exists() {
  local unit="$1"
  if [[ -n "${PROTO_UNIT_DIR:-}" && -f "$PROTO_UNIT_DIR/$unit" ]]; then return 0; fi
  [[ -f "/etc/systemd/system/$unit" || -f "/lib/systemd/system/$unit" || -f "/usr/lib/systemd/system/$unit" ]]
}

# _proto_xray_has_inbound <tag> — 0 si config.json trae ese inbound.
_proto_xray_has_inbound() {
  local tag="$1" cfg="${XRAY_CONFIG:-/etc/xray/config.json}"
  [[ -f "$cfg" ]] || return 1
  if command -v jq >/dev/null 2>&1; then
    jq -e --arg t "$tag" '.inbounds[]? | select(.tag == $t)' "$cfg" >/dev/null 2>&1
  else
    grep -Fq "\"tag\": \"$tag\"" "$cfg"
  fi
}

# _proto_service_ok <unidad> — 0 si el servicio quedó activo; si no,
# imprime cómo revisarlo. La usa cada install_*() al final.
_proto_service_ok() {
  local unit="$1"
  if systemctl is-active --quiet "$unit" 2>/dev/null; then return 0; fi
  echo -e "${RED}Error: el servicio $unit no quedó activo; revisa 'journalctl -u $unit -n 50 --no-pager'.${NC}"
  return 1
}

# _proto_rand_hex <bytes-hex> — hex aleatorio (openssl, con respaldo).
_proto_rand_hex() {
  local n="${1:-16}"
  openssl rand -hex "$n" 2>/dev/null || head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n'
}

# _proto_expiry_plus365 — fecha de expiración por defecto (+365 días).
_proto_expiry_plus365() { date -d '+365 days' +%Y-%m-%d 2>/dev/null || date +%Y-%m-%d; }

# _proto_tunnel_check <etiqueta> — aviso canónico del túnel (misma
# lógica que update_warn_tunnel_session() en lib/update-run.sh: IP
# remota de SSH_CONNECTION comparada con la IP pública de
# NEXORA_TUNNEL_UPDATE_PUBLIC_IP o https://api.ipify.org). Solo se usa
# antes de reiniciar Xray (Reality y Shadowsocks). Devuelve 0 para
# seguir, 1 para abortar sin cambiar nada. Si la sesión NO pasa por
# el túnel (o no hay SSH_CONNECTION), no pregunta nada y sigue.
# La frase "La actualización sigue en segundo plano" del actualizador
# no aplica a una instalación: aquí se pide confirmación explícita.
_proto_tunnel_check() {
  local label="$1" remote="" public="" _ans=""
  [[ -n "${SSH_CONNECTION:-}" ]] || return 0
  remote="${SSH_CONNECTION%% *}"
  [[ -n "$remote" ]] || return 0
  if [[ -n "${NEXORA_TUNNEL_UPDATE_PUBLIC_IP:-}" ]]; then
    public="$NEXORA_TUNNEL_UPDATE_PUBLIC_IP"
  elif command -v curl >/dev/null 2>&1; then
    public="$(curl -fsS --max-time 5 https://api.ipify.org 2>/dev/null || true)"
  fi
  if [[ -z "$public" ]]; then
    echo -e "${YELLOW}No se pudo determinar la IP pública; no se puede comprobar si la sesión pasa por el túnel.${NC}"
  elif [[ "$remote" == "$public" ]]; then
    echo -e "${YELLOW}ADVERTENCIA: instalar ${label} reiniciará Xray.${NC}"
    echo -e "${YELLOW}Tu sesión pasa por el túnel Xray (IP remota $remote); al reiniciar Xray se cortará. Reconecta directo al puerto 22.${NC}"
  else
    return 0
  fi
  echo -e "${YELLOW}La configuración actual queda guardada en un respaldo antes del cambio.${NC}"
  read -rp " ¿Continuar? [s/N]: " _ans
  case "$_ans" in
    s|S) return 0 ;;
    *) echo -e "${YELLOW}Cancelado: no se cambió nada.${NC}"; return 1 ;;
  esac
}

# _proto_install_sing_box — instala sing-box con el componente
# bloqueado (bin/nexora-tunnel-install-locked-component, caso `sing-box`:
# descarga el .deb con URL y SHA-256 bloqueados, dpkg -i y hold).
# No incrusta ninguna URL en menu.sh. Devuelve 1 si el helper no
# existe o falla (entonces install_tuic() falla cerrado indicando
# instalar Hysteria v1 primero).
_proto_install_sing_box() {
  local helper=""
  if [[ -n "${NEXORA_TUNNEL_PACKAGE_ROOT:-}" && -x "$NEXORA_TUNNEL_PACKAGE_ROOT/bin/nexora-tunnel-install-locked-component" ]]; then
    helper="$NEXORA_TUNNEL_PACKAGE_ROOT/bin/nexora-tunnel-install-locked-component"
  elif [[ -x /opt/nexora-tunnel/bin/nexora-tunnel-install-locked-component ]]; then
    helper="/opt/nexora-tunnel/bin/nexora-tunnel-install-locked-component"
  elif command -v nexora-tunnel-install-locked-component >/dev/null 2>&1; then
    helper="$(command -v nexora-tunnel-install-locked-component)"
  else
    return 1
  fi
  "$helper" sing-box
}

# proto_is_installed <clave> — 0 si el protocolo está instalado.
# Criterio (DESIGN.md §2): binario ejecutable + unidad systemd
# presente + config presente (y credenciales donde aplica). Para
# Xray/Reality/Shadowsocks el tercer pilar es el inbound en
# config.json. Las rutas con ${VAR:-...} usan los globales de menu.sh
# cuando existen y el valor por defecto en caso contrario (los tests
# las redirigen a un tmp con esas variables).
proto_is_installed() {
  local key="${1:-}"
  case "$key" in
    tuic)
      _proto_bin sing-box && _proto_unit_exists tuic-server.service \
        && [[ -f "${TUIC_CONFIG:-/etc/tuic/config.json}" && -f "${TUIC_USER_DB:-/etc/tuic/users.txt}" ]]
      ;;
    wireguard)
      _proto_bin wg && { _proto_unit_exists wg-quick@wg0.service || _proto_unit_exists wg-quick@.service; } \
        && [[ -f "${WG_CONF:-/etc/wireguard/wg0.conf}" && -s "${WG_SERVER_KEY:-/etc/wireguard/server.key}" ]]
      ;;
    openvpn)
      _proto_bin openvpn && _proto_unit_exists openvpn-server@server-tcp.service \
        && _proto_unit_exists openvpn-server@server-udp.service \
        && [[ -f "${OVPN_TCP_CONF:-/etc/openvpn/server/server-tcp.conf}" \
        && -f "${OVPN_UDP_CONF:-/etc/openvpn/server/server-udp.conf}" \
        && -f "${OVPN_CA:-/etc/openvpn/easy-rsa/pki/ca.crt}" ]]
      ;;
    ikev2)
      _proto_bin ipsec && { _proto_unit_exists strongswan-starter.service || _proto_unit_exists strongswan.service; } \
        && [[ -f "${IPSEC_CONF:-/etc/ipsec.conf}" && -f "${IKEV2_CA:-/etc/ipsec.d/cacerts/ca-cert.pem}" ]]
      ;;
    openconnect)
      _proto_bin ocserv && _proto_unit_exists ocserv.service \
        && [[ -f "${OCSERV_CONF:-/etc/ocserv/ocserv.conf}" && -f "${OCSERV_PASSWD:-/etc/ocserv/ocpasswd}" ]]
      ;;
    mtproto)
      _proto_bin mtg && _proto_unit_exists mtproto.service \
        && [[ -s "${MTPROTO_SECRET_FILE:-/etc/mtproto/secret.txt}" ]]
      ;;
    naiveproxy)
      _proto_bin caddy-naive && _proto_unit_exists naiveproxy.service \
        && [[ -f "${NAIVE_CONFIG:-/etc/naiveproxy/Caddyfile}" && -f "${NAIVE_USER_DB:-/etc/naiveproxy/users.txt}" ]]
      ;;
    snell)
      _proto_bin snell-server && _proto_unit_exists snell-server.service \
        && [[ -f "${SNELL_CONFIG:-/etc/snell/snell-server.conf}" ]] \
        && grep -q '^[[:space:]]*psk[[:space:]]*=' "${SNELL_CONFIG:-/etc/snell/snell-server.conf}" 2>/dev/null
      ;;
    brook)
      _proto_bin brook && _proto_unit_exists brook-server.service \
        && [[ -f "${BROOK_USER_DB:-/etc/brook/users.txt}" ]]
      ;;
    reality)
      _proto_bin xray && _proto_unit_exists xray.service \
        && _proto_xray_has_inbound vless-reality \
        && [[ -s "${XRAY_REALITY_ENV:-/etc/xray/reality.env}" ]]
      ;;
    shadowsocks)
      _proto_bin xray && _proto_unit_exists xray.service \
        && _proto_xray_has_inbound shadowsocks-2022 \
        && _proto_xray_has_inbound shadowsocks-legacy \
        && [[ -f "${XRAY_SS_DB:-/etc/xray/shadowsocks.txt}" ]]
      ;;
    xray)
      _proto_bin xray && _proto_unit_exists xray.service \
        && [[ -f "${XRAY_CONFIG:-/etc/xray/config.json}" ]]
      ;;
    hysteria)
      _proto_bin sing-box && _proto_unit_exists hysteria-server.service \
        && [[ -f "${HYST_CONFIG:-/etc/hysteria1/config.json}" && -f "${HYST_USER_DB:-/etc/hysteria1/users.txt}" ]]
      ;;
    hysteria2)
      _proto_bin hysteria2 && _proto_unit_exists hysteria2-server.service \
        && [[ -f "${HYST2_CONFIG:-/etc/hysteria2/config.json}" && -f "${HYST2_USER_DB:-/etc/hysteria2/users.txt}" ]]
      ;;
    zivpn)
      _proto_bin zivpn && _proto_unit_exists zivpn.service \
        && [[ -f "${ZIVPN_CONFIG:-/etc/zivpn/config.json}" && -f "${ZIVPN_USER_DB:-/etc/zivpn/users.txt}" ]]
      ;;
    slowdns)
      [[ -x "${SLOWDNS_BIN:-/etc/slowdns/sldns-server}" ]] && _proto_unit_exists server-sldns.service \
        && [[ -f "${SLOWDNS_KEY:-/etc/slowdns/server.key}" && -f "${SLOWDNS_PUB:-/etc/slowdns/server.pub}" ]]
      ;;
    udp-custom)
      [[ -x "${UDP_CUSTOM_BIN:-/root/udp/udp-custom}" ]] && _proto_unit_exists udp-custom.service \
        && [[ -f "${UDP_CUSTOM_CONFIG:-/etc/udp-custom/config.json}" || -f /root/udp/config.json ]]
      ;;
    slipstream)
      [[ -x "${SLIPSTREAM_BIN:-/opt/slipstream-rust/target/release/slipstream-server}" ]] \
        && _proto_unit_exists slipstream.service \
        && [[ -s "${SLIPSTREAM_DOMAIN_FILE:-/etc/nexora-tunnel/deekayvpn/slipstream_domain.txt}" ]]
      ;;
    ssh)
      _proto_bin sshd && _proto_unit_exists ssh.service \
        && [[ -f "${SSHD_CONFIG:-/etc/ssh/sshd_config}" ]]
      ;;
    *) return 1 ;;
  esac
}

# proto_status_line <clave> <etiqueta> [prefijo] — una línea de la
# tabla de estado: etiqueta + INSTALADO (BLUE) / NO INSTALADO (RED).
# La usan el submenú y las funciones list_*/show_* cuando el
# protocolo no está instalado (no fallan: informan el estado).
proto_status_line() {
  local key="$1" label="$2" prefix="${3:-  }" status=""
  if proto_is_installed "$key"; then
    status="${BLUE}INSTALADO${NC}"
  else
    status="${RED}NO INSTALADO${NC}"
  fi
  printf '%s%-32s %s\n' "$prefix" "$label" "$status"
}

# proto_require_installed <clave> — guarda estándar para add_*/del_* /
# extend_*: 0 si instalado; si no, imprime el mensaje estándar y
# devuelve 1 (la función que llama hace `pause_return; return`).
proto_require_installed() {
  local key="$1"
  if proto_is_installed "$key"; then return 0; fi
  echo -e "${RED}Error: $(_proto_display_name "$key") no está instalado. Instálalo primero en el menú principal, opción 06 (Instalar protocolos).${NC}"
  return 1
}

# --- Submenú INSTALAR PROTOCOLOS (opción 06) ---

# _proto_install_one <clave> <función> — instala un protocolo desde
# el submenú: si ya está instalado avisa y pide confirmación antes
# de reinstalar; si no, instala y muestra el resultado.
_proto_install_one() {
  local key="$1" fn="$2" _ans=""
  if proto_is_installed "$key"; then
    echo -e "${YELLOW}$(_proto_display_name "$key") ya está instalado.${NC}"
    read -rp " ¿Reinstalar? (se conservan cuentas y claves) [s/N]: " _ans
    case "$_ans" in
      s|S) ;;
      *) echo -e "${YELLOW}Cancelado: no se cambió nada.${NC}"; pause_return; return 0 ;;
    esac
  fi
  if "$fn"; then
    echo -e "${BLUE}$(_proto_display_name "$key") instalado correctamente.${NC}"
  else
    echo -e "${RED}La instalación de $(_proto_display_name "$key") falló; revisa los mensajes de arriba.${NC}"
  fi
  pause_return
}

# _proto_install_all — instala en orden solo los 11 nuevos que
# falten; los ya instalados se omiten. Al final muestra el resumen.
_proto_install_all() {
  local _keys=(tuic wireguard openvpn ikev2 openconnect mtproto naiveproxy snell brook reality shadowsocks)
  local _ok=0 _fail=0 _skip=0 _k="" _fn=""
  for _k in "${_keys[@]}"; do
    if proto_is_installed "$_k"; then
      echo -e "  $(_proto_display_name "$_k"): ya instalado, se omite."
      _skip=$((_skip + 1))
      continue
    fi
    case "$_k" in
      reality) _fn="install_xray_reality" ;;
      shadowsocks) _fn="install_xray_shadowsocks" ;;
      *) _fn="install_${_k}" ;;
    esac
    echo -e "\n${YELLOW}Instalando $(_proto_display_name "$_k")...${NC}"
    if "$_fn"; then
      _ok=$((_ok + 1))
    else
      _fail=$((_fail + 1))
      echo -e "${RED}$(_proto_display_name "$_k") falló.${NC}"
    fi
  done
  echo -e "\n${BOLD}Resumen: ${_ok} instalado(s), ${_fail} fallido(s), ${_skip} omitido(s) (ya instalados).${NC}"
  pause_return
}

# install_protocols_menu — submenú de la opción 06. Recalcula la
# tabla de estado en cada vuelta. Los 8 protocolos existentes solo
# muestran estado (se instalan con el instalador completo, salvo
# SlipStream, que ya tiene install_slipstream() en el menú avanzado).
install_protocols_menu() {
  local opt=""
  while true; do
    clear
    echo -e "  ${BOLD}INSTALAR PROTOCOLOS — Nexora Tunnel${NC}"
    echo -e "  ${BLUE}══════════════════════════════════════════════════════════════${NC}"
    proto_status_line tuic "TUIC (UDP 443)" "  [${YELLOW} 1${NC}] "
    proto_status_line wireguard "WireGuard (UDP 51820)" "  [${YELLOW} 2${NC}] "
    proto_status_line openvpn "OpenVPN (TCP+UDP 1194)" "  [${YELLOW} 3${NC}] "
    proto_status_line ikev2 "IKEv2 (UDP 500/4500)" "  [${YELLOW} 4${NC}] "
    proto_status_line openconnect "OpenConnect (TCP 8447)" "  [${YELLOW} 5${NC}] "
    proto_status_line mtproto "MTProto (TCP 8444)" "  [${YELLOW} 6${NC}] "
    proto_status_line naiveproxy "NaïveProxy (TCP 8445)" "  [${YELLOW} 7${NC}] "
    proto_status_line snell "Snell (TCP 8446)" "  [${YELLOW} 8${NC}] "
    proto_status_line brook "Brook (TCP 9999)" "  [${YELLOW} 9${NC}] "
    proto_status_line reality "VLESS + Reality (TCP 8443)" "  [${YELLOW}10${NC}] "
    proto_status_line shadowsocks "Shadowsocks (8388/8389)" "  [${YELLOW}11${NC}] "
    echo -e "  ${BLUE}──────────────────────────────────────────────────────────────${NC}"
    echo -e "  ${WHITE}Estado (sin instalación desde aquí):${NC}"
    proto_status_line xray "Xray (VLESS/VMess/Trojan)" "      "
    proto_status_line hysteria "Hysteria v1" "      "
    proto_status_line hysteria2 "Hysteria 2" "      "
    proto_status_line zivpn "ZiVPN" "      "
    proto_status_line slowdns "SlowDNS" "      "
    proto_status_line udp-custom "UDP Custom" "      "
    proto_status_line slipstream "SlipStream" "      "
    proto_status_line ssh "SSH" "      "
    echo -e "  ${BLUE}──────────────────────────────────────────────────────────────${NC}"
    echo -e "  [${YELLOW}12${NC}] Instalar todos los que falten"
    echo -e "  [${RED} 0${NC}] Atrás"
    echo
    read -rp "  ► Opción: " opt
    case "$opt" in
      1) _proto_install_one tuic install_tuic ;;
      2) _proto_install_one wireguard install_wireguard ;;
      3) _proto_install_one openvpn install_openvpn ;;
      4) _proto_install_one ikev2 install_ikev2 ;;
      5) _proto_install_one openconnect install_openconnect ;;
      6) _proto_install_one mtproto install_mtproto ;;
      7) _proto_install_one naiveproxy install_naiveproxy ;;
      8) _proto_install_one snell install_snell ;;
      9) _proto_install_one brook install_brook ;;
      10) _proto_install_one reality install_xray_reality ;;
      11) _proto_install_one shadowsocks install_xray_shadowsocks ;;
      12) _proto_install_all ;;
      0|00) return 0 ;;
      *) echo -e "${RED}Opción inválida.${NC}"; sleep 1 ;;
    esac
  done
}

# --- Instaladores por protocolo (adaptados de legacy/modules/) ---

# install_tuic — TUIC por sing-box (UDP 443). Adaptado de 66-tuic.sh.
# sing-box lo comparte con Hysteria v1: si falta, se instala con el
# componente bloqueado (sin duplicar la descarga); si eso falla, se
# falla cerrado indicando instalar Hysteria v1 primero. Reutiliza el
# certificado Xray (copias, no enlaces). No reinicia xray.
install_tuic() {
  local _uuid="" _pass="" _port="${TUIC_PORT:-443}"
  echo -e "\n${YELLOW}INSTALAR TUIC (UDP ${_port}) — Nexora Tunnel${NC}"
  if ! command -v sing-box >/dev/null 2>&1; then
    echo -e "${YELLOW}sing-box no está instalado; intentando instalarlo con el componente bloqueado...${NC}"
    if ! _proto_install_sing_box || ! command -v sing-box >/dev/null 2>&1; then
      echo -e "${RED}Error: TUIC necesita sing-box (Hysteria v1). Instala Hysteria v1 primero con el instalador completo.${NC}"
      return 1
    fi
  fi
  if [[ ! -f /etc/xray/xray.crt || ! -f /etc/xray/xray.key ]]; then
    echo -e "${RED}Error: falta el certificado Xray (/etc/xray/xray.crt y /etc/xray/xray.key); TUIC lo reutiliza.${NC}"
    return 1
  fi
  mkdir -p /etc/tuic
  install -m 0644 /etc/xray/xray.crt /etc/tuic/tuic.crt || return 1
  install -m 0600 /etc/xray/xray.key /etc/tuic/tuic.key || return 1
  if [[ ! -s /etc/tuic/users.txt ]]; then
    _uuid="$(cat /proc/sys/kernel/random/uuid)"
    _pass="${PASSWORD:-}"
    [[ -n "$_pass" ]] || _pass="$(_proto_rand_hex 16)"
    printf 'default %s %s %s\n' "$_uuid" "$_pass" "$(_proto_expiry_plus365)" > /etc/tuic/users.txt || return 1
  fi
  chmod 600 /etc/tuic/users.txt
  cat <<'EOF_TUIC_SYNC' > /usr/local/libexec/tuic-sync-config
#!/bin/bash
# tuic-sync-config — regenera /etc/tuic/config.json desde
# /etc/tuic/users.txt (usuario uuid contraseña expiración, un usuario
# por línea). Valida con `sing-box check` antes de instalar; si la
# validación falla no toca la configuración activa.
set -o pipefail
umask 077
TUIC_SYNC_USER_DB="/etc/tuic/users.txt"
TUIC_SYNC_CONFIG="/etc/tuic/config.json"
TUIC_SYNC_PORT="${TUIC_PORT:-443}"
TUIC_SYNC_DOMAIN="$(cat /etc/nexora-tunnel/deekayvpn/domain.txt 2>/dev/null || true)"
[ -f "$TUIC_SYNC_USER_DB" ] || { echo "tuic-sync-config: no existe $TUIC_SYNC_USER_DB" >&2; exit 1; }
TUIC_SYNC_TMP="$(mktemp "${TUIC_SYNC_CONFIG}.XXXXXX.json")" || exit 1
jq -Rn --argjson port "$TUIC_SYNC_PORT" --arg domain "$TUIC_SYNC_DOMAIN" '
{
  log: {level: "fatal"},
  inbounds: [{
    type: "tuic",
    tag: "tuic-inbound",
    listen: "::",
    listen_port: $port,
    users: [inputs | split(" ") | select(length == 4) | {name: .[0], uuid: .[1], password: .[2]}],
    congestion_control: "bbr",
    zero_rtt_handshake: false,
    tls: (
      {enabled: true, alpn: ["h3"], certificate_path: "/etc/tuic/tuic.crt", key_path: "/etc/tuic/tuic.key"}
      + (if $domain != "" then {server_name: $domain} else {} end)
    )
  }],
  outbounds: [{type: "direct", tag: "direct"}]
}' "$TUIC_SYNC_USER_DB" > "$TUIC_SYNC_TMP" || { rm -f "$TUIC_SYNC_TMP"; exit 1; }
sing-box check -c "$TUIC_SYNC_TMP" >/dev/null 2>&1 || { echo "tuic-sync-config: la configuración generada no pasa sing-box check" >&2; rm -f "$TUIC_SYNC_TMP"; exit 1; }
cp -p "$TUIC_SYNC_CONFIG" "$TUIC_SYNC_CONFIG.backup" 2>/dev/null || true
install -m 600 "$TUIC_SYNC_TMP" "$TUIC_SYNC_CONFIG" || { rm -f "$TUIC_SYNC_TMP"; exit 1; }
rm -f "$TUIC_SYNC_TMP"
EOF_TUIC_SYNC
  chmod 700 /usr/local/libexec/tuic-sync-config
  /usr/local/libexec/tuic-sync-config || { echo -e "${RED}Error: no se pudo generar la configuración inicial de TUIC.${NC}"; return 1; }
  chmod 600 /etc/tuic/config.json /etc/tuic/tuic.key
  chmod 644 /etc/tuic/tuic.crt
  cat > /etc/systemd/system/tuic-server.service <<EOF
[Unit]
Description=Sing-Box TUIC Server
After=network.target
[Service]
User=root
ExecStart=/usr/bin/sing-box run -c /etc/tuic/config.json
Restart=on-failure
LimitNOFILE=1048576
[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable tuic-server.service || { echo -e "${RED}Error: no se pudo habilitar TUIC.${NC}"; return 1; }
  systemctl start tuic-server.service || { echo -e "${RED}Error: no se pudo iniciar TUIC.${NC}"; return 1; }
  _proto_service_ok tuic-server.service || return 1
  ss -ulnH 2>/dev/null | awk '$4 ~ /:443$/ {found=1} END {exit !found}' \
    || echo -e "${YELLOW}ADVERTENCIA: no se ve escucha en UDP 443 tras iniciar TUIC; revisa 'systemctl status tuic-server'.${NC}"
  cat <<'EOF_TUIC_EXP' > /usr/local/bin/tuic-exp
#!/bin/bash
set -o pipefail
umask 077
now=$(date +%Y-%m-%d)
USER_DB="/etc/tuic/users.txt"
CONFIG="/etc/tuic/config.json"
[ -f "$USER_DB" ] || exit 0

exec 9>/run/lock/tuic-config.lock
flock -w 30 9 || { logger -t tuic-exp "Timed out waiting for the TUIC config lock"; exit 1; }

work_dir=$(mktemp -d /tmp/tuic-exp.XXXXXX) || exit 1
trap 'rm -rf "$work_dir"' EXIT

# Expiry is the LAST field (4-field: user uuid password expiry).
mapfile -t expired_users < <(awk -v d="$now" '$NF < d {print $1}' "$USER_DB")
[ "${#expired_users[@]}" -gt 0 ] || exit 0

cp -p "$USER_DB" "$work_dir/users.txt.backup" || exit 1
[ -f "$CONFIG" ] && cp -p "$CONFIG" "$work_dir/config.json.backup"

awk -v d="$now" '$NF >= d' "$USER_DB" > "$work_dir/users.txt" || exit 1
install -m 600 "$work_dir/users.txt" "$USER_DB" || exit 1

if ! /usr/local/libexec/tuic-sync-config; then
  install -m 600 "$work_dir/users.txt.backup" "$USER_DB"
  [ -f "$work_dir/config.json.backup" ] && install -m 600 "$work_dir/config.json.backup" "$CONFIG"
  logger -t tuic-exp "Expiry update rolled back: tuic-sync-config failed"
  exit 1
fi

if ! systemctl restart tuic-server; then
  install -m 600 "$work_dir/users.txt.backup" "$USER_DB"
  [ -f "$work_dir/config.json.backup" ] && install -m 600 "$work_dir/config.json.backup" "$CONFIG"
  /usr/local/libexec/tuic-sync-config >/dev/null 2>&1 || true
  systemctl restart tuic-server || true
  logger -t tuic-exp "Expiry update rolled back because TUIC failed to restart"
  exit 1
fi
EOF_TUIC_EXP
  chmod +x /usr/local/bin/tuic-exp
  echo "10 0 * * * root /usr/local/bin/tuic-exp >/dev/null 2>&1" > /etc/cron.d/tuic-expiry
  echo -e "${BLUE}TUIC instalado (UDP ${_port}, sing-box; cuenta inicial 'default', expira en 365 días).${NC}"
  echo "  Enlace: tuic://<uuid>:<contraseña>@${DOMAIN}:${_port}?sni=${DOMAIN}&alpn=h3&congestion_control=bbr#default-TUIC"
  return 0
}

# install_wireguard — WireGuard (UDP 51820, subred 10.8.0.0/24).
# Adaptado de 67-wireguard.sh. Backend kernel si el módulo existe,
# si no userspace (wireguard-go). Las claves del servidor solo se
# generan si no existen. No reinicia xray.
install_wireguard() {
  local _port="${WG_PORT:-51820}" _backend="kernel"
  echo -e "\n${YELLOW}INSTALAR WIREGUARD (UDP ${_port}) — Nexora Tunnel${NC}"
  echo "Instalando WireGuard (UDP ${_port})..."
  DEBIAN_FRONTEND=noninteractive apt-get install -y wireguard wireguard-tools || { echo -e "${RED}Error: no se pudo instalar WireGuard.${NC}"; return 1; }
  mkdir -p /etc/wireguard /etc/wireguard/clients /etc/wireguard/keys
  chmod 700 /etc/wireguard /etc/wireguard/clients /etc/wireguard/keys
  if ! modprobe wireguard 2>/dev/null || [[ ! -d /sys/module/wireguard ]]; then
    echo "Módulo wireguard del kernel no disponible; usando wireguard-go (userspace)."
    DEBIAN_FRONTEND=noninteractive apt-get install -y wireguard-go || { echo -e "${RED}Error: no se pudo instalar wireguard-go.${NC}"; return 1; }
    _backend="userspace"
  fi
  printf '%s\n' "$_backend" > /etc/wireguard/backend.txt
  chmod 600 /etc/wireguard/backend.txt
  if [[ "$_backend" == "userspace" ]]; then
    mkdir -p /etc/systemd/system/wg-quick@wg0.service.d
    cat > /etc/systemd/system/wg-quick@wg0.service.d/userspace.conf <<'EOF_WG_USERSPACE'
[Service]
Environment=WG_QUICK_USERSPACE_IMPLEMENTATION=wireguard-go
EOF_WG_USERSPACE
  fi
  if [[ ! -s /etc/wireguard/server.key ]]; then
    (umask 077; wg genkey | tee /etc/wireguard/server.key | wg pubkey > /etc/wireguard/server.pub)
  fi
  chmod 600 /etc/wireguard/server.key
  chmod 644 /etc/wireguard/server.pub
  touch /etc/wireguard/peers.txt
  chmod 600 /etc/wireguard/peers.txt
  cat <<'EOF_WG_REBUILD' > /usr/local/bin/wg-rebuild
#!/bin/bash
# Reconstruye wg0.conf desde /etc/wireguard/peers.txt y lo aplica.
set -o pipefail
umask 077
WG_DIR="/etc/wireguard"
WG_PEERS_DB="/etc/wireguard/peers.txt"
WG_KEYS_DIR="/etc/wireguard/keys"
[ -s "$WG_DIR/server.key" ] || { echo "wg-rebuild: falta la clave del servidor." >&2; exit 1; }
tmp_cfg=$(mktemp /tmp/wg0.conf.XXXXXX) || exit 1
trap 'rm -f "$tmp_cfg"' EXIT
{
  printf '[Interface]\nAddress = 10.8.0.1/24\nListenPort = 51820\nPrivateKey = %s\n\n' "$(cat "$WG_DIR/server.key")"
  while read -r _wg_user _wg_ip _wg_exp; do
    [ -n "$_wg_user" ] || continue
    _wg_keys="$WG_KEYS_DIR/$_wg_user.keys"
    [ -f "$_wg_keys" ] || { echo "wg-rebuild: sin claves para $_wg_user, se omite." >&2; continue; }
    _wg_pub=$(sed -n '1p' "$_wg_keys")
    _wg_psk=$(sed -n '2p' "$_wg_keys")
    [ -n "$_wg_pub" ] || continue
    printf '[Peer]\nPublicKey = %s\n' "$_wg_pub"
    [ -n "$_wg_psk" ] && printf 'PresharedKey = %s\n' "$_wg_psk"
    printf 'AllowedIPs = %s/32\n\n' "$_wg_ip"
  done < "$WG_PEERS_DB"
} > "$tmp_cfg" || exit 1
install -m 600 "$tmp_cfg" /etc/wireguard/wg0.conf || exit 1
if wg show wg0 >/dev/null 2>&1; then
  wg syncconf wg0 /etc/wireguard/wg0.conf || { echo "wg-rebuild: wg syncconf falló." >&2; exit 1; }
else
  systemctl restart wg-quick@wg0 || { echo "wg-rebuild: no se pudo iniciar wg-quick@wg0." >&2; exit 1; }
fi
EOF_WG_REBUILD
  chmod 700 /usr/local/bin/wg-rebuild
  mkdir -p /etc/sysctl.d
  printf 'net.ipv4.ip_forward=1\n' > /etc/sysctl.d/99-wireguard.conf
  sysctl -p /etc/sysctl.d/99-wireguard.conf >/dev/null 2>&1 || sysctl -w net.ipv4.ip_forward=1 || true
  cat > /etc/systemd/system/wireguard-nat.service <<EOF
[Unit]
Description=Restore WireGuard NAT rules
After=network-online.target
Wants=network-online.target
Before=wg-quick@wg0.service
[Service]
Type=oneshot
ExecStart=/bin/bash -c 'IFACE=\$(ip -4 route ls|grep default|grep -Po "(?<=dev )(\\\\S+)"|head -1); [ -n "\$IFACE" ] && (iptables -t nat -C POSTROUTING -s 10.8.0.0/24 -o "\$IFACE" -j MASQUERADE 2>/dev/null || iptables -t nat -A POSTROUTING -s 10.8.0.0/24 -o "\$IFACE" -j MASQUERADE)'
ExecStart=/bin/bash -c 'iptables -C FORWARD -i wg0 -j ACCEPT 2>/dev/null || iptables -I FORWARD -i wg0 -j ACCEPT'
ExecStart=/bin/bash -c 'iptables -C FORWARD -o wg0 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT 2>/dev/null || iptables -I FORWARD -o wg0 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT'
ExecStart=/bin/bash -c 'iptables -C INPUT -p udp --dport ${_port} -j ACCEPT 2>/dev/null || iptables -I INPUT -p udp --dport ${_port} -j ACCEPT'
RemainAfterExit=yes
[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable wireguard-nat.service || { echo -e "${RED}Error: no se pudo habilitar WireGuard NAT.${NC}"; return 1; }
  systemctl start wireguard-nat.service || { echo -e "${RED}Error: no se pudo iniciar WireGuard NAT.${NC}"; return 1; }
  /usr/local/bin/wg-rebuild || { echo -e "${RED}Error: no se pudo generar /etc/wireguard/wg0.conf.${NC}"; return 1; }
  systemctl enable wg-quick@wg0.service || { echo -e "${RED}Error: no se pudo habilitar wg-quick@wg0.${NC}"; return 1; }
  systemctl start wg-quick@wg0.service || { echo -e "${RED}Error: no se pudo iniciar WireGuard (revisa el backend en /etc/wireguard/backend.txt).${NC}"; return 1; }
  cat <<'EOF_WG_EXP' > /usr/local/bin/wireguard-exp
#!/bin/bash
set -o pipefail
umask 077
now=$(date +%Y-%m-%d)
PEERS_DB="/etc/wireguard/peers.txt"
[ -f "$PEERS_DB" ] || exit 0
exec 9>/run/lock/wireguard-config.lock
flock -w 30 9 || { logger -t wireguard-exp "Timed out waiting for the WireGuard config lock"; exit 1; }
work_dir=$(mktemp -d /tmp/wireguard-exp.XXXXXX) || exit 1
trap 'rm -rf "$work_dir"' EXIT
mapfile -t expired_users < <(awk -v d="$now" '$NF < d {print $1}' "$PEERS_DB")
[ "${#expired_users[@]}" -gt 0 ] || exit 0
awk -v d="$now" '$NF >= d' "$PEERS_DB" > "$work_dir/peers.txt" || exit 1
install -m 600 "$work_dir/peers.txt" "$PEERS_DB" || exit 1
for _wg_user in "${expired_users[@]}"; do
  rm -f "/etc/wireguard/keys/${_wg_user}.keys" "/etc/wireguard/clients/${_wg_user}.conf" 2>/dev/null || true
done
unset _wg_user
/usr/local/bin/wg-rebuild || { logger -t wireguard-exp "wg-rebuild failed after expiry cleanup"; exit 1; }
EOF_WG_EXP
  chmod +x /usr/local/bin/wireguard-exp
  echo "5 0 * * * root /usr/local/bin/wireguard-exp >/dev/null 2>&1" > /etc/cron.d/wireguard-expiry
  echo -e "${BLUE}WireGuard instalado (UDP ${_port}, subred 10.8.0.0/24, backend ${_backend}).${NC}"
  return 0
}

# install_openvpn — OpenVPN, dos instancias (TCP 1194 + UDP 1194).
# Adaptado de 68-openvpn.sh. PKI con easy-rsa solo si no existe la
# CA; ta.key solo si falta. No reinicia xray.
install_openvpn() {
  local _tcp_port="${OVPN_TCP_PORT:-1194}" _udp_port="${OVPN_UDP_PORT:-1194}"
  echo -e "\n${YELLOW}INSTALAR OPENVPN (TCP ${_tcp_port} + UDP ${_udp_port}) — Nexora Tunnel${NC}"
  echo "Instalando OpenVPN (TCP ${_tcp_port} + UDP ${_udp_port})..."
  DEBIAN_FRONTEND=noninteractive apt-get install -y openvpn easy-rsa || { echo -e "${RED}Error: no se pudo instalar OpenVPN.${NC}"; return 1; }
  mkdir -p /etc/openvpn/server /etc/openvpn/clients
  chmod 700 /etc/openvpn/server /etc/openvpn/clients
  touch /etc/openvpn/users.txt
  chmod 600 /etc/openvpn/users.txt
  if [[ ! -s /etc/openvpn/easy-rsa/pki/ca.crt ]]; then
    mkdir -p /etc/openvpn/easy-rsa
    cp -r /usr/share/easy-rsa/* /etc/openvpn/easy-rsa/ 2>/dev/null || { echo -e "${RED}Error: no se encontró /usr/share/easy-rsa.${NC}"; return 1; }
    cd /etc/openvpn/easy-rsa || return 1
    export EASYRSA_BATCH=1 EASYRSA_REQ_CN="Nexora Tunnel OpenVPN CA"
    ./easyrsa init-pki || { echo -e "${RED}Error: easyrsa init-pki falló.${NC}"; return 1; }
    ./easyrsa build-ca nopass || { echo -e "${RED}Error: no se pudo crear la CA de OpenVPN.${NC}"; return 1; }
    ./easyrsa gen-req server nopass || { echo -e "${RED}Error: no se pudo crear la solicitud del servidor.${NC}"; return 1; }
    ./easyrsa sign-req server server || { echo -e "${RED}Error: no se pudo firmar el certificado del servidor.${NC}"; return 1; }
    ./easyrsa gen-dh || { echo -e "${RED}Error: no se pudo generar los parámetros DH.${NC}"; return 1; }
    ./easyrsa gen-crl || { echo -e "${RED}Error: no se pudo generar la CRL inicial.${NC}"; return 1; }
    cd - >/dev/null || true
    unset EASYRSA_BATCH EASYRSA_REQ_CN
  fi
  install -m 0644 /etc/openvpn/easy-rsa/pki/ca.crt /etc/openvpn/server/ca.crt
  install -m 0644 /etc/openvpn/easy-rsa/pki/issued/server.crt /etc/openvpn/server/server.crt
  install -m 0600 /etc/openvpn/easy-rsa/pki/private/server.key /etc/openvpn/server/server.key
  install -m 0644 /etc/openvpn/easy-rsa/pki/dh.pem /etc/openvpn/server/dh.pem
  install -m 0644 /etc/openvpn/easy-rsa/pki/crl.pem /etc/openvpn/server/crl.pem
  chmod 600 /etc/openvpn/easy-rsa/pki/private/"*.key" 2>/dev/null || true
  chmod 600 /etc/openvpn/easy-rsa/pki/private/ca.key 2>/dev/null || true
  if [[ ! -s /etc/openvpn/server/ta.key ]]; then
    (umask 077; openvpn --genkey secret /etc/openvpn/server/ta.key) || { echo -e "${RED}Error: no se pudo generar ta.key.${NC}"; return 1; }
  fi
  chmod 600 /etc/openvpn/server/ta.key
  printf 'OVPN_TCP_PORT=%s\nOVPN_UDP_PORT=%s\n' "$_tcp_port" "$_udp_port" > /etc/openvpn/ports.env
  chmod 644 /etc/openvpn/ports.env
  cat > /etc/openvpn/server/server-tcp.conf <<EOF
port ${_tcp_port}
proto tcp
dev tun
ca /etc/openvpn/server/ca.crt
cert /etc/openvpn/server/server.crt
key /etc/openvpn/server/server.key
dh /etc/openvpn/server/dh.pem
tls-auth /etc/openvpn/server/ta.key 0
crl-verify /etc/openvpn/server/crl.pem
topology subnet
server 10.9.0.0 255.255.255.0
ifconfig-pool-persist /etc/openvpn/server/ipp-tcp.txt
push "redirect-gateway def1 bypass-dhcp"
push "dhcp-option DNS 1.1.1.1"
push "dhcp-option DNS 8.8.8.8"
keepalive 10 120
cipher AES-256-GCM
auth SHA256
persist-key
persist-tun
user nobody
group nogroup
status /var/log/openvpn-tcp-status.log
log-append /var/log/openvpn-tcp.log
verb 3
explicit-exit-notify 0
EOF
  cat > /etc/openvpn/server/server-udp.conf <<EOF
port ${_udp_port}
proto udp
dev tun
ca /etc/openvpn/server/ca.crt
cert /etc/openvpn/server/server.crt
key /etc/openvpn/server/server.key
dh /etc/openvpn/server/dh.pem
tls-auth /etc/openvpn/server/ta.key 0
crl-verify /etc/openvpn/server/crl.pem
topology subnet
server 10.9.1.0 255.255.255.0
ifconfig-pool-persist /etc/openvpn/server/ipp-udp.txt
push "redirect-gateway def1 bypass-dhcp"
push "dhcp-option DNS 1.1.1.1"
push "dhcp-option DNS 8.8.8.8"
keepalive 10 120
cipher AES-256-GCM
auth SHA256
persist-key
persist-tun
user nobody
group nogroup
status /var/log/openvpn-udp-status.log
log-append /var/log/openvpn-udp.log
verb 3
explicit-exit-notify 1
EOF
  chmod 644 /etc/openvpn/server/server-tcp.conf /etc/openvpn/server/server-udp.conf
  mkdir -p /etc/sysctl.d
  printf 'net.ipv4.ip_forward=1\n' > /etc/sysctl.d/99-openvpn.conf
  sysctl -p /etc/sysctl.d/99-openvpn.conf >/dev/null 2>&1 || sysctl -w net.ipv4.ip_forward=1 || true
  cat > /etc/systemd/system/openvpn-nat.service <<EOF
[Unit]
Description=Restore OpenVPN NAT rules
After=network-online.target
Wants=network-online.target
Before=openvpn-server@server-tcp.service openvpn-server@server-udp.service
[Service]
Type=oneshot
ExecStart=/bin/bash -c 'IFACE=\$(ip -4 route ls|grep default|grep -Po "(?<=dev )(\\\\S+)"|head -1); [ -n "\$IFACE" ] && (iptables -t nat -C POSTROUTING -s 10.9.0.0/24 -o "\$IFACE" -j MASQUERADE 2>/dev/null || iptables -t nat -A POSTROUTING -s 10.9.0.0/24 -o "\$IFACE" -j MASQUERADE)'
ExecStart=/bin/bash -c 'IFACE=\$(ip -4 route ls|grep default|grep -Po "(?<=dev )(\\\\S+)"|head -1); [ -n "\$IFACE" ] && (iptables -t nat -C POSTROUTING -s 10.9.1.0/24 -o "\$IFACE" -j MASQUERADE 2>/dev/null || iptables -t nat -A POSTROUTING -s 10.9.1.0/24 -o "\$IFACE" -j MASQUERADE)'
ExecStart=/bin/bash -c 'iptables -C INPUT -p tcp --dport ${_tcp_port} -j ACCEPT 2>/dev/null || iptables -I INPUT -p tcp --dport ${_tcp_port} -j ACCEPT'
ExecStart=/bin/bash -c 'iptables -C INPUT -p udp --dport ${_udp_port} -j ACCEPT 2>/dev/null || iptables -I INPUT -p udp --dport ${_udp_port} -j ACCEPT'
RemainAfterExit=yes
[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable openvpn-nat.service || { echo -e "${RED}Error: no se pudo habilitar OpenVPN NAT.${NC}"; return 1; }
  systemctl start openvpn-nat.service || { echo -e "${RED}Error: no se pudo iniciar OpenVPN NAT.${NC}"; return 1; }
  cat <<'EOF_OVPN_MAKE' > /usr/local/bin/ovpn-make-client
#!/bin/bash
# Crea el certificado de un cliente OpenVPN y sus .ovpn (TCP y UDP).
set -o pipefail
umask 077
user="$1"
[ -n "$user" ] || { echo "ovpn-make-client: falta el usuario." >&2; exit 1; }
case "$user" in *[!A-Za-z0-9_.-]*|""|.*|..*) echo "ovpn-make-client: usuario inválido." >&2; exit 1;; esac
EASYRSA_DIR="/etc/openvpn/easy-rsa"
CLIENTS_DIR="/etc/openvpn/clients"
# shellcheck disable=SC1091
[ -r /etc/openvpn/ports.env ] && . /etc/openvpn/ports.env
OVPN_TCP_PORT="${OVPN_TCP_PORT:-1194}"
OVPN_UDP_PORT="${OVPN_UDP_PORT:-1194}"
# Dirección del servidor en el .ovpn: el dominio de la instalación si
# resuelve a la IP pública de este servidor; si no (sin dominio, dominio
# detrás de un CDN como Cloudflare, que no deja pasar OpenVPN, o DNS sin
# propagar), la IP pública. hostname -I daría la IP privada en la nube.
PUBLIC_IP="$(curl -4 -s --max-time 3 https://ipv4.icanhazip.com 2>/dev/null || hostname -I | awk '{print $1}')"
DOMAIN="$(cat /etc/nexora-tunnel/deekayvpn/domain.txt 2>/dev/null)"
if [ -z "$DOMAIN" ]; then
  DOMAIN="$PUBLIC_IP"
elif ! printf '%s' "$DOMAIN" | grep -Eq '^[0-9]+(\.[0-9]+){3}$'; then
  RESOLVED="$(getent ahostsv4 "$DOMAIN" 2>/dev/null | awk 'NR == 1 { print $1 }')"
  if [ -n "$PUBLIC_IP" ] && [ "$RESOLVED" != "$PUBLIC_IP" ]; then
    echo "ovpn-make-client: $DOMAIN no resuelve a $PUBLIC_IP; el .ovpn usa la IP." >&2
    DOMAIN="$PUBLIC_IP"
  fi
fi
[ -n "$DOMAIN" ] || { echo "ovpn-make-client: no se pudo determinar la dirección del servidor." >&2; exit 1; }
[ -d "$EASYRSA_DIR/pki" ] || { echo "ovpn-make-client: no existe la PKI." >&2; exit 1; }
cd "$EASYRSA_DIR" || exit 1
export EASYRSA_BATCH=1
./easyrsa gen-req "$user" nopass || exit 1
./easyrsa sign-req client "$user" || exit 1
unset EASYRSA_BATCH
for proto in tcp udp; do
  if [ "$proto" = "tcp" ]; then port="$OVPN_TCP_PORT"; else port="$OVPN_UDP_PORT"; fi
  {
    echo "client"
    echo "dev tun"
    echo "proto $proto"
    echo "remote $DOMAIN $port"
    echo "resolv-retry infinite"
    echo "nobind"
    echo "persist-key"
    echo "persist-tun"
    echo "remote-cert-tls server"
    echo "cipher AES-256-GCM"
    echo "auth SHA256"
    echo "key-direction 1"
    echo "verb 3"
    echo "<ca>"
    cat "$EASYRSA_DIR/pki/ca.crt"
    echo "</ca>"
    echo "<cert>"
    cat "$EASYRSA_DIR/pki/issued/$user.crt"
    echo "</cert>"
    echo "<key>"
    cat "$EASYRSA_DIR/pki/private/$user.key"
    echo "</key>"
    echo "<tls-auth>"
    cat /etc/openvpn/server/ta.key
    echo "</tls-auth>"
  } > "$CLIENTS_DIR/$user-$proto.ovpn" || exit 1
  chmod 600 "$CLIENTS_DIR/$user-$proto.ovpn"
done
EOF_OVPN_MAKE
  chmod 700 /usr/local/bin/ovpn-make-client
  cat <<'EOF_OVPN_REVOKE' > /usr/local/bin/ovpn-revoke-client
#!/bin/bash
# Revoca el certificado de un cliente OpenVPN y actualiza la CRL.
set -o pipefail
umask 077
user="$1"
[ -n "$user" ] || { echo "ovpn-revoke-client: falta el usuario." >&2; exit 1; }
EASYRSA_DIR="/etc/openvpn/easy-rsa"
[ -d "$EASYRSA_DIR/pki" ] || { echo "ovpn-revoke-client: no existe la PKI." >&2; exit 1; }
cd "$EASYRSA_DIR" || exit 1
export EASYRSA_BATCH=1
./easyrsa revoke "$user" || { echo "ovpn-revoke-client: no se pudo revocar $user." >&2; exit 1; }
./easyrsa gen-crl || exit 1
unset EASYRSA_BATCH
install -m 0644 "$EASYRSA_DIR/pki/crl.pem" /etc/openvpn/server/crl.pem || exit 1
rm -f "/etc/openvpn/clients/$user-tcp.ovpn" "/etc/openvpn/clients/$user-udp.ovpn" || true
systemctl restart openvpn-server@server-tcp.service openvpn-server@server-udp.service || {
  echo "ovpn-revoke-client: no se pudieron reiniciar las instancias OpenVPN." >&2
  exit 1
}
EOF_OVPN_REVOKE
  chmod 700 /usr/local/bin/ovpn-revoke-client
  systemctl daemon-reload
  systemctl enable openvpn-server@server-tcp.service openvpn-server@server-udp.service || { echo -e "${RED}Error: no se pudo habilitar OpenVPN.${NC}"; return 1; }
  systemctl start openvpn-server@server-tcp.service || { echo -e "${RED}Error: no se pudo iniciar OpenVPN TCP.${NC}"; return 1; }
  systemctl start openvpn-server@server-udp.service || { echo -e "${RED}Error: no se pudo iniciar OpenVPN UDP.${NC}"; return 1; }
  cat <<'EOF_OVPN_EXP' > /usr/local/bin/openvpn-exp
#!/bin/bash
set -o pipefail
umask 077
now=$(date +%Y-%m-%d)
USER_DB="/etc/openvpn/users.txt"
[ -f "$USER_DB" ] || exit 0
exec 9>/run/lock/openvpn-config.lock
flock -w 30 9 || { logger -t openvpn-exp "Timed out waiting for the OpenVPN config lock"; exit 1; }
work_dir=$(mktemp -d /tmp/openvpn-exp.XXXXXX) || exit 1
trap 'rm -rf "$work_dir"' EXIT
mapfile -t expired_users < <(awk -v d="$now" '$NF < d {print $1}' "$USER_DB")
[ "${#expired_users[@]}" -gt 0 ] || exit 0
awk -v d="$now" '$NF >= d' "$USER_DB" > "$work_dir/users.txt" || exit 1
install -m 600 "$work_dir/users.txt" "$USER_DB" || exit 1
for _ovpn_user in "${expired_users[@]}"; do
  /usr/local/bin/ovpn-revoke-client "$_ovpn_user" 2>/dev/null || logger -t openvpn-exp "no se pudo revocar $_ovpn_user"
done
unset _ovpn_user
EOF_OVPN_EXP
  chmod +x /usr/local/bin/openvpn-exp
  echo "5 0 * * * root /usr/local/bin/openvpn-exp >/dev/null 2>&1" > /etc/cron.d/openvpn-expiry
  echo -e "${BLUE}OpenVPN instalado (TCP ${_tcp_port} + UDP ${_udp_port}; subredes 10.9.0.0/24 y 10.9.1.0/24).${NC}"
  return 0
}

# install_ikev2 — IKEv2 con strongSwan, EAP-MSCHAPv2 (UDP 500/4500).
# Adaptado de 69-ikev2.sh. CA + cert de servidor solo si no existe
# la CA (SAN = dominio). Contraseñas visibles (regla de Pedro).
# Sin verificar en caja real el nombre del paquete de plugins EAP en
# Ubuntu 26.04 (se prueban los dos nombres, como el módulo).
# No reinicia xray.
install_ikev2() {
  local _domain_cert=""
  echo -e "\n${YELLOW}INSTALAR IKEv2 (strongSwan, UDP 500 + 4500) — Nexora Tunnel${NC}"
  echo "Instalando IKEv2 (strongSwan, UDP 500 + 4500)..."
  DEBIAN_FRONTEND=noninteractive apt-get install -y strongswan strongswan-pki || { echo -e "${RED}Error: no se pudo instalar strongSwan.${NC}"; return 1; }
  if ! apt-get install -y libcharon-extra-plugins 2>/dev/null; then
    DEBIAN_FRONTEND=noninteractive apt-get install -y libstrongswan-extra-plugins || echo -e "${YELLOW}ADVERTENCIA: no se pudo instalar el paquete de plugins EAP; revisa que EAP-MSCHAPv2 cargue (ipsec statusall).${NC}"
  fi
  mkdir -p /etc/ipsec.d/cacerts /etc/ipsec.d/certs /etc/ipsec.d/private
  chmod 700 /etc/ipsec.d/private
  touch /etc/ipsec.d/users.txt
  chmod 600 /etc/ipsec.d/users.txt
  _domain_cert="$(cat /etc/nexora-tunnel/deekayvpn/domain.txt 2>/dev/null || hostname -I | awk '{print $1}')"
  if [[ ! -s /etc/ipsec.d/cacerts/ca-cert.pem ]]; then
    (umask 077; pki --gen --type rsa --size 4096 --outform pem > /etc/ipsec.d/private/ca-key.pem) || { echo -e "${RED}Error: no se pudo generar la clave de la CA IKEv2.${NC}"; return 1; }
    chmod 600 /etc/ipsec.d/private/ca-key.pem
    pki --self --ca --lifetime 3650 --in /etc/ipsec.d/private/ca-key.pem --type rsa \
      --dn "CN=Nexora Tunnel IKEv2 CA" --outform pem > /etc/ipsec.d/cacerts/ca-cert.pem || { echo -e "${RED}Error: no se pudo crear la CA IKEv2.${NC}"; return 1; }
    (umask 077; pki --gen --type rsa --size 4096 --outform pem > /etc/ipsec.d/private/server-key.pem) || { echo -e "${RED}Error: no se pudo generar la clave del servidor IKEv2.${NC}"; return 1; }
    chmod 600 /etc/ipsec.d/private/server-key.pem
    pki --issue --lifetime 730 --in /etc/ipsec.d/private/server-key.pem --type rsa \
      --cacert /etc/ipsec.d/cacerts/ca-cert.pem --cakey /etc/ipsec.d/private/ca-key.pem \
      --dn "CN=$_domain_cert" --san "$_domain_cert" \
      --flag serverAuth --flag ikeIntermediate --outform pem > /etc/ipsec.d/certs/server-cert.pem || { echo -e "${RED}Error: no se pudo emitir el certificado del servidor IKEv2.${NC}"; return 1; }
  fi
  chmod 600 /etc/ipsec.d/private/ca-key.pem /etc/ipsec.d/private/server-key.pem
  chmod 644 /etc/ipsec.d/cacerts/ca-cert.pem /etc/ipsec.d/certs/server-cert.pem
  cat > /etc/ipsec.conf <<EOF
# strongSwan IKEv2 (Nexora Tunnel) — EAP-MSCHAPv2, usuario + contraseña.
config setup
    charondebug="ike 1, knl 1, cfg 0"
    uniqueids=no

conn ikev2-vpn
    auto=add
    compress=no
    type=tunnel
    keyexchange=ikev2
    fragmentation=yes
    forceencaps=yes
    dpdaction=clear
    dpddelay=300s
    rekey=no
    left=%any
    leftid=@${_domain_cert}
    leftcert=server-cert.pem
    leftsendcert=always
    leftsubnet=0.0.0.0/0
    right=%any
    rightid=%any
    rightauth=eap-mschapv2
    rightsourceip=10.10.0.0/24
    rightdns=1.1.1.1,8.8.8.8
    rightsendcert=never
    eap_identity=%identity
    ike=aes256-sha256-modp2048,aes128-sha256-modp2048
    esp=aes256-sha256,aes128-sha256
EOF
  chmod 644 /etc/ipsec.conf
  cat <<'EOF_IKEV2_SYNC' > /usr/local/bin/ikev2-sync
#!/bin/bash
# Reconstruye las credenciales EAP de /etc/ipsec.secrets desde users.txt.
set -o pipefail
umask 077
USER_DB="/etc/ipsec.d/users.txt"
SECRETS="/etc/ipsec.secrets"
[ -f "$USER_DB" ] || { echo "ikev2-sync: falta $USER_DB." >&2; exit 1; }
tmp_secrets=$(mktemp /tmp/ipsec.secrets.XXXXXX) || exit 1
trap 'rm -f "$tmp_secrets"' EXIT
printf ': RSA /etc/ipsec.d/private/server-key.pem\n' > "$tmp_secrets"
while read -r _ik_user _ik_pass _ik_exp; do
  [ -n "$_ik_user" ] || continue
  case "$_ik_user" in \#*) continue;; esac
  printf '%s : EAP "%s"\n' "$_ik_user" "$_ik_pass" >> "$tmp_secrets"
done < "$USER_DB"
install -m 600 "$tmp_secrets" "$SECRETS" || exit 1
ipsec rereadsecrets 2>/dev/null || systemctl restart strongswan-starter.service 2>/dev/null || systemctl restart strongswan.service 2>/dev/null || true
EOF_IKEV2_SYNC
  chmod 700 /usr/local/bin/ikev2-sync
  mkdir -p /etc/sysctl.d
  printf 'net.ipv4.ip_forward=1\n' > /etc/sysctl.d/99-ikev2.conf
  sysctl -p /etc/sysctl.d/99-ikev2.conf >/dev/null 2>&1 || sysctl -w net.ipv4.ip_forward=1 || true
  cat > /etc/systemd/system/ikev2-nat.service <<EOF
[Unit]
Description=Restore IKEv2 NAT rules
After=network-online.target
Wants=network-online.target
Before=strongswan-starter.service
[Service]
Type=oneshot
ExecStart=/bin/bash -c 'IFACE=\$(ip -4 route ls|grep default|grep -Po "(?<=dev )(\\\\S+)"|head -1); [ -n "\$IFACE" ] && (iptables -t nat -C POSTROUTING -s 10.10.0.0/24 -o "\$IFACE" -j MASQUERADE 2>/dev/null || iptables -t nat -A POSTROUTING -s 10.10.0.0/24 -o "\$IFACE" -j MASQUERADE)'
ExecStart=/bin/bash -c 'iptables -C INPUT -p udp --dport 500 -j ACCEPT 2>/dev/null || iptables -I INPUT -p udp --dport 500 -j ACCEPT'
ExecStart=/bin/bash -c 'iptables -C INPUT -p udp --dport 4500 -j ACCEPT 2>/dev/null || iptables -I INPUT -p udp --dport 4500 -j ACCEPT'
ExecStart=/bin/bash -c 'iptables -C FORWARD -s 10.10.0.0/24 -j ACCEPT 2>/dev/null || iptables -I FORWARD -s 10.10.0.0/24 -j ACCEPT'
RemainAfterExit=yes
[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable ikev2-nat.service || { echo -e "${RED}Error: no se pudo habilitar IKEv2 NAT.${NC}"; return 1; }
  systemctl start ikev2-nat.service || { echo -e "${RED}Error: no se pudo iniciar IKEv2 NAT.${NC}"; return 1; }
  /usr/local/bin/ikev2-sync || { echo -e "${RED}Error: no se pudo generar /etc/ipsec.secrets inicial.${NC}"; return 1; }
  systemctl enable strongswan-starter.service 2>/dev/null || systemctl enable strongswan.service || { echo -e "${RED}Error: no se pudo habilitar strongSwan.${NC}"; return 1; }
  systemctl restart strongswan-starter.service 2>/dev/null || systemctl restart strongswan.service || { echo -e "${RED}Error: no se pudo iniciar strongSwan.${NC}"; return 1; }
  cat <<'EOF_IKEV2_EXP' > /usr/local/bin/ikev2-exp
#!/bin/bash
set -o pipefail
umask 077
now=$(date +%Y-%m-%d)
USER_DB="/etc/ipsec.d/users.txt"
[ -f "$USER_DB" ] || exit 0
exec 9>/run/lock/ikev2-config.lock
flock -w 30 9 || { logger -t ikev2-exp "Timed out waiting for the IKEv2 config lock"; exit 1; }
work_dir=$(mktemp -d /tmp/ikev2-exp.XXXXXX) || exit 1
trap 'rm -rf "$work_dir"' EXIT
mapfile -t expired_users < <(awk -v d="$now" '$NF < d {print $1}' "$USER_DB")
[ "${#expired_users[@]}" -gt 0 ] || exit 0
awk -v d="$now" '$NF >= d' "$USER_DB" > "$work_dir/users.txt" || exit 1
install -m 600 "$work_dir/users.txt" "$USER_DB" || exit 1
/usr/local/bin/ikev2-sync || { logger -t ikev2-exp "ikev2-sync failed after expiry cleanup"; exit 1; }
EOF_IKEV2_EXP
  chmod +x /usr/local/bin/ikev2-exp
  echo "5 0 * * * root /usr/local/bin/ikev2-exp >/dev/null 2>&1" > /etc/cron.d/ikev2-expiry
  echo -e "${BLUE}IKEv2 instalado (UDP 500 + 4500; pool 10.10.0.0/24; EAP-MSCHAPv2).${NC}"
  return 0
}

# install_openconnect — OpenConnect / ocserv (TCP 8447).
# Adaptado de 6a-openconnect.sh. Reutiliza el certificado Xray
# (copias). Sin verificar en caja real que ocserv 1.x de Ubuntu 26.04
# acepte esa combinación de directivas ni el comportamiento exacto
# de `ocpasswd` por stdin. No reinicia xray.
install_openconnect() {
  local _port="${OCSERV_PORT:-8447}"
  echo -e "\n${YELLOW}INSTALAR OPENCONNECT (ocserv, TCP ${_port}) — Nexora Tunnel${NC}"
  echo "Instalando OpenConnect (ocserv, TCP ${_port})..."
  DEBIAN_FRONTEND=noninteractive apt-get install -y ocserv || { echo -e "${RED}Error: no se pudo instalar ocserv.${NC}"; return 1; }
  if [[ ! -f /etc/xray/xray.crt || ! -f /etc/xray/xray.key ]]; then
    echo -e "${RED}Error: falta el certificado Xray (/etc/xray/xray.crt y /etc/xray/xray.key); OpenConnect lo reutiliza.${NC}"
    return 1
  fi
  mkdir -p /etc/ocserv
  touch /etc/ocserv/users.txt
  chmod 600 /etc/ocserv/users.txt
  install -m 0644 /etc/xray/xray.crt /etc/ocserv/server.crt
  install -m 0600 /etc/xray/xray.key /etc/ocserv/server.key
  chmod 600 /etc/ocserv/server.key
  chmod 644 /etc/ocserv/server.crt
  cat > /etc/ocserv/ocserv.conf <<EOF
# OpenConnect (ocserv) — Nexora Tunnel
auth = "plain[passwd=/etc/ocserv/ocpasswd]"
tcp-port = ${_port}
listen-host = 0.0.0.0
run-as-user = nobody
run-as-group = nogroup
socket-file = /run/ocserv.sock
server-cert = /etc/ocserv/server.crt
server-key = /etc/ocserv/server.key
ca-cert = /etc/xray/xray.crt
ipv4-network = 10.11.0.0
ipv4-netmask = 255.255.255.0
dns = 1.1.1.1
dns = 8.8.8.8
route = default
max-clients = 64
max-same-clients = 1
keepalive = 32400
dpd = 90
mobile-dpd = 1800
try-mtu-discovery = true
cert-user-oid = 0.9.2342.19200300.100.1.1
cisco-client-compat = true
dtls-legacy = true
EOF
  chmod 644 /etc/ocserv/ocserv.conf
  cat <<'EOF_OCSERV_SYNC' > /usr/local/bin/ocserv-sync
#!/bin/bash
# Reconstruye /etc/ocserv/ocpasswd desde /etc/ocserv/users.txt.
set -o pipefail
umask 077
USER_DB="/etc/ocserv/users.txt"
PASSWD="/etc/ocserv/ocpasswd"
[ -f "$USER_DB" ] || { echo "ocserv-sync: falta $USER_DB." >&2; exit 1; }
tmp_passwd=$(mktemp /tmp/ocpasswd.XXXXXX) || exit 1
trap 'rm -f "$tmp_passwd"' EXIT
_first=1
while read -r _oc_user _oc_pass _oc_exp; do
  [ -n "$_oc_user" ] || continue
  case "$_oc_user" in \#*) continue;; esac
  if [ "$_first" = 1 ]; then
    printf '%s\n%s\n' "$_oc_pass" "$_oc_pass" | ocpasswd -c "$tmp_passwd" "$_oc_user" || { echo "ocserv-sync: ocpasswd falló para $_oc_user." >&2; exit 1; }
    _first=0
  else
    printf '%s\n%s\n' "$_oc_pass" "$_oc_pass" | ocpasswd "$tmp_passwd" "$_oc_user" || { echo "ocserv-sync: ocpasswd falló para $_oc_user." >&2; exit 1; }
  fi
done < "$USER_DB"
install -m 600 "$tmp_passwd" "$PASSWD" || exit 1
systemctl reload ocserv.service 2>/dev/null || systemctl restart ocserv.service 2>/dev/null || true
EOF_OCSERV_SYNC
  chmod 700 /usr/local/bin/ocserv-sync
  mkdir -p /etc/sysctl.d
  printf 'net.ipv4.ip_forward=1\n' > /etc/sysctl.d/99-openconnect.conf
  sysctl -p /etc/sysctl.d/99-openconnect.conf >/dev/null 2>&1 || sysctl -w net.ipv4.ip_forward=1 || true
  cat > /etc/systemd/system/openconnect-nat.service <<EOF
[Unit]
Description=Restore OpenConnect NAT rules
After=network-online.target
Wants=network-online.target
Before=ocserv.service
[Service]
Type=oneshot
ExecStart=/bin/bash -c 'IFACE=\$(ip -4 route ls|grep default|grep -Po "(?<=dev )(\\\\S+)"|head -1); [ -n "\$IFACE" ] && (iptables -t nat -C POSTROUTING -s 10.11.0.0/24 -o "\$IFACE" -j MASQUERADE 2>/dev/null || iptables -t nat -A POSTROUTING -s 10.11.0.0/24 -o "\$IFACE" -j MASQUERADE)'
ExecStart=/bin/bash -c 'iptables -C INPUT -p tcp --dport ${_port} -j ACCEPT 2>/dev/null || iptables -I INPUT -p tcp --dport ${_port} -j ACCEPT'
ExecStart=/bin/bash -c 'iptables -C FORWARD -s 10.11.0.0/24 -j ACCEPT 2>/dev/null || iptables -I FORWARD -s 10.11.0.0/24 -j ACCEPT'
RemainAfterExit=yes
[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable openconnect-nat.service || { echo -e "${RED}Error: no se pudo habilitar OpenConnect NAT.${NC}"; return 1; }
  systemctl start openconnect-nat.service || { echo -e "${RED}Error: no se pudo iniciar OpenConnect NAT.${NC}"; return 1; }
  /usr/local/bin/ocserv-sync || { echo -e "${RED}Error: no se pudo generar /etc/ocserv/ocpasswd inicial.${NC}"; return 1; }
  systemctl enable ocserv.service || { echo -e "${RED}Error: no se pudo habilitar ocserv.${NC}"; return 1; }
  systemctl start ocserv.service || { echo -e "${RED}Error: no se pudo iniciar ocserv.${NC}"; return 1; }
  cat <<'EOF_OCSERV_EXP' > /usr/local/bin/openconnect-exp
#!/bin/bash
set -o pipefail
umask 077
now=$(date +%Y-%m-%d)
USER_DB="/etc/ocserv/users.txt"
[ -f "$USER_DB" ] || exit 0
exec 9>/run/lock/openconnect-config.lock
flock -w 30 9 || { logger -t openconnect-exp "Timed out waiting for the OpenConnect config lock"; exit 1; }
work_dir=$(mktemp -d /tmp/openconnect-exp.XXXXXX) || exit 1
trap 'rm -rf "$work_dir"' EXIT
mapfile -t expired_users < <(awk -v d="$now" '$NF < d {print $1}' "$USER_DB")
[ "${#expired_users[@]}" -gt 0 ] || exit 0
awk -v d="$now" '$NF >= d' "$USER_DB" > "$work_dir/users.txt" || exit 1
install -m 600 "$work_dir/users.txt" "$USER_DB" || exit 1
/usr/local/bin/ocserv-sync || { logger -t openconnect-exp "ocserv-sync failed after expiry cleanup"; exit 1; }
EOF_OCSERV_EXP
  chmod +x /usr/local/bin/openconnect-exp
  echo "5 0 * * * root /usr/local/bin/openconnect-exp >/dev/null 2>&1" > /etc/cron.d/openconnect-expiry
  echo -e "${BLUE}OpenConnect instalado (TCP ${_port}; red 10.11.0.0/24).${NC}"
  return 0
}

# install_mtproto — MTProto con mtg v2.3.0 (TCP 8444). Adaptado de
# 6b-mtproto.sh. Descarga con verificación SHA-256 obligatoria
# (checksums publicados por el autor). Un solo secreto compartido
# (fake-TLS, empieza por `ee`); si existe se conserva. Sin cuentas
# por usuario y sin cron de expiración. No reinicia xray.
install_mtproto() {
  local _port="${MTPROTO_PORT:-8444}" _ver="v2.3.0" _asset="" _tmp="" _expected="" _actual="" _bin="" _secret=""
  echo -e "\n${YELLOW}INSTALAR MTPROTO (TCP ${_port}) — Nexora Tunnel${NC}"
  case "$(uname -m)" in
    x86_64|amd64) _asset="mtg-2.3.0-linux-amd64.tar.gz" ;;
    aarch64|arm64) _asset="mtg-2.3.0-linux-arm64.tar.gz" ;;
    i386|i486|i586|i686) _asset="mtg-2.3.0-linux-386.tar.gz" ;;
    armv7l|armv7*) _asset="mtg-2.3.0-linux-armv7.tar.gz" ;;
    armv6l|armv6*) _asset="mtg-2.3.0-linux-armv6.tar.gz" ;;
    *) echo -e "${RED}Error: arquitectura no soportada para MTProto (mtg): $(uname -m).${NC}"; return 1 ;;
  esac
  _tmp=$(mktemp -d /tmp/mtproto-install.XXXXXX) || return 1
  if ! curl -fL --retry 3 -o "$_tmp/$_asset" "https://github.com/9seconds/mtg/releases/download/${_ver}/$_asset" ||
     ! curl -fL --retry 3 -o "$_tmp/mtg-2.3.0-checksums.txt" "https://github.com/9seconds/mtg/releases/download/${_ver}/mtg-2.3.0-checksums.txt"; then
    rm -rf "$_tmp"
    echo -e "${RED}Error: MTProto (mtg) download failed.${NC}"
    return 1
  fi
  _expected=$(awk -v asset="$_asset" '$2 == asset {print tolower($1); exit}' "$_tmp/mtg-2.3.0-checksums.txt")
  _actual=$(sha256sum "$_tmp/$_asset" | awk '{print tolower($1)}')
  if [[ -z "$_expected" || "$_actual" != "$_expected" ]]; then
    rm -rf "$_tmp"
    echo -e "${RED}Error: MTProto (mtg) SHA-256 verification failed.${NC}"
    return 1
  fi
  if ! tar -xzf "$_tmp/$_asset" -C "$_tmp" 2>/dev/null; then
    rm -rf "$_tmp"
    echo -e "${RED}Error: MTProto (mtg) extraction failed.${NC}"
    return 1
  fi
  _bin=$(find "$_tmp" -name mtg -type f 2>/dev/null | head -n 1)
  if [[ -z "$_bin" ]]; then
    rm -rf "$_tmp"
    echo -e "${RED}Error: MTProto (mtg) binary not found in the release archive.${NC}"
    return 1
  fi
  install -m 755 "$_bin" /usr/local/bin/mtg
  rm -rf "$_tmp"
  /usr/local/bin/mtg --version >/dev/null 2>&1 || { echo -e "${RED}Error: el binario mtg no ejecuta.${NC}"; return 1; }
  mkdir -p /etc/mtproto
  if [[ -s /etc/mtproto/secret.txt ]]; then
    _secret="$(cat /etc/mtproto/secret.txt)"
  else
    _secret="$(/usr/local/bin/mtg generate-secret --hex "$DOMAIN" 2>/dev/null)" || { echo -e "${RED}Error: no se pudo generar el secreto MTProto.${NC}"; return 1; }
    [[ -n "$_secret" ]] || { echo -e "${RED}Error: mtg devolvió un secreto vacío.${NC}"; return 1; }
    printf '%s\n' "$_secret" > /etc/mtproto/secret.txt
  fi
  chmod 600 /etc/mtproto/secret.txt
  mkdir -p /usr/local/libexec
  cat <<'EOF_MTPROTO_START' > /usr/local/libexec/mtproto-start
#!/bin/bash
secret="$(cat /etc/mtproto/secret.txt 2>/dev/null)"
[[ -n "$secret" ]] || exit 1
exec /usr/local/bin/mtg simple-run 0.0.0.0:8444 "$secret"
EOF_MTPROTO_START
  chmod 700 /usr/local/libexec/mtproto-start
  cat > /etc/systemd/system/mtproto.service <<'EOF_MTPROTO_SERVICE'
[Unit]
Description=MTProto proxy (mtg) — Telegram
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=root
ExecStart=/usr/local/libexec/mtproto-start
Restart=on-failure
RestartSec=2s
LimitNOFILE=1048576
NoNewPrivileges=true
PrivateTmp=true
ProtectHome=true
ProtectSystem=full
ReadWritePaths=/etc/mtproto

[Install]
WantedBy=multi-user.target
EOF_MTPROTO_SERVICE
  systemctl daemon-reload
  systemctl enable mtproto.service || { echo -e "${RED}Error: no se pudo habilitar MTProto.${NC}"; return 1; }
  if ! systemctl restart mtproto.service; then
    journalctl -u mtproto -n 50 --no-pager
    echo -e "${RED}Error: MTProto failed to start.${NC}"
    return 1
  fi
  _proto_service_ok mtproto.service || return 1
  echo -e "${BLUE}MTProto instalado en el puerto TCP ${_port}.${NC}"
  echo "Enlace: tg://proxy?server=${DOMAIN}&port=${_port}&secret=$(cat /etc/mtproto/secret.txt)"
  echo "Secreto MTProto (visible, es la única credencial): $(cat /etc/mtproto/secret.txt)"
  echo "MTProto no tiene cuentas por usuario: quien tenga el enlace puede usar el proxy."
  return 0
}

# install_naiveproxy — NaïveProxy con Caddy forwardproxy
# v2.11.7-naive2 (TCP 8445). Adaptado de 6c-naiveproxy.sh. SOLO
# amd64/x86_64: en cualquier otra arquitectura avisa y no instala
# nada (el módulo lo omite igual; alternativa documentada: compilar
# con xcaddy, no instalada aquí). TLS con el certificado Xray, sin
# ACME. Sin checksum publicado por el autor: se verifica con
# `caddy-naive version` + `caddy-naive validate`. El módulo 6c no
# incluye cron de expiración; no se inventa uno. No reinicia xray.
install_naiveproxy() {
  local _port="${NAIVE_PORT:-8445}" _ver="v2.11.7-naive2" _asset="" _tmp="" _bin=""
  local _user="" _pass="" _probe=""
  echo -e "\n${YELLOW}INSTALAR NAÏVEPROXY (TCP ${_port}) — Nexora Tunnel${NC}"
  case "$(uname -m)" in
    x86_64|amd64) _asset="caddy-forwardproxy-naive.tar.xz" ;;
    *)
      echo -e "${YELLOW}ADVERTENCIA: NaïveProxy no tiene binario precompilado verificado para $(uname -m); se omite su instalación.${NC}"
      echo -e "${YELLOW}Alternativa: compilar Caddy con xcaddy (ver docs/PROTOCOLS.md, sección NaïveProxy).${NC}"
      return 1
      ;;
  esac
  command -v xz >/dev/null 2>&1 || apt-get install -y xz-utils >/dev/null 2>&1 || { echo -e "${RED}Error: no se pudo instalar xz-utils (necesario para NaïveProxy).${NC}"; return 1; }
  if [[ ! -f /etc/xray/xray.crt || ! -f /etc/xray/xray.key ]]; then
    echo -e "${RED}Error: falta el certificado Xray (/etc/xray/xray.crt y /etc/xray/xray.key); NaïveProxy lo usa para TLS.${NC}"
    return 1
  fi
  _tmp=$(mktemp -d /tmp/naiveproxy-install.XXXXXX) || return 1
  if ! curl -fL --retry 3 -o "$_tmp/$_asset" "https://github.com/klzgrad/forwardproxy/releases/download/${_ver}/$_asset"; then
    rm -rf "$_tmp"
    echo -e "${RED}Error: NaïveProxy (Caddy forwardproxy) download failed.${NC}"
    return 1
  fi
  if ! tar -xJf "$_tmp/$_asset" -C "$_tmp" 2>/dev/null; then
    rm -rf "$_tmp"
    echo -e "${RED}Error: NaïveProxy (Caddy forwardproxy) extraction failed.${NC}"
    return 1
  fi
  _bin=$(find "$_tmp" -name caddy -type f 2>/dev/null | head -n 1)
  if [[ -z "$_bin" ]]; then
    rm -rf "$_tmp"
    echo -e "${RED}Error: NaïveProxy (Caddy forwardproxy) binary not found in the release archive.${NC}"
    return 1
  fi
  install -m 755 "$_bin" /usr/local/bin/caddy-naive
  rm -rf "$_tmp"
  /usr/local/bin/caddy-naive version >/dev/null 2>&1 || { echo -e "${RED}Error: el binario caddy-naive no ejecuta.${NC}"; return 1; }
  mkdir -p /etc/naiveproxy /var/lib/caddy-naive /var/www/naiveproxy
  if [[ -s /etc/naiveproxy/users.txt ]]; then
    _user="$(awk 'NR==1{print $1}' /etc/naiveproxy/users.txt)"
    _pass="$(awk 'NR==1{print $2}' /etc/naiveproxy/users.txt)"
  else
    _user="naive"
    _pass="$(_proto_rand_hex 16)"
    printf '%s %s %s\n' "$_user" "$_pass" "$(_proto_expiry_plus365)" > /etc/naiveproxy/users.txt
    printf 'probe-%s.invalid\n' "$(_proto_rand_hex 8)" > /etc/naiveproxy/probe.txt
  fi
  chmod 600 /etc/naiveproxy/users.txt
  if [[ ! -s /etc/naiveproxy/probe.txt ]]; then
    printf 'probe-%s.invalid\n' "$(_proto_rand_hex 8)" > /etc/naiveproxy/probe.txt
  fi
  chmod 600 /etc/naiveproxy/probe.txt
  _probe="$(cat /etc/naiveproxy/probe.txt)"
  cat > /etc/naiveproxy/Caddyfile <<EOF_NAIVE_CADDYFILE
{
	admin off
	auto_https off
}
:${_port} {
	tls /etc/xray/xray.crt /etc/xray/xray.key
	route {
		forward_proxy {
			basic_auth ${_user} ${_pass}
			hide_ip
			hide_via
			probe_resistance ${_probe}
		}
		file_server {
			root /var/www/naiveproxy
		}
	}
}
EOF_NAIVE_CADDYFILE
  chmod 600 /etc/naiveproxy/Caddyfile
  cat > /var/www/naiveproxy/index.html <<'EOF_NAIVE_INDEX'
<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8"><title>Welcome</title></head>
<body><h1>It works!</h1></body></html>
EOF_NAIVE_INDEX
  cat > /etc/systemd/system/naiveproxy.service <<'EOF_NAIVE_SERVICE'
[Unit]
Description=NaïveProxy server (Caddy + forwardproxy)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=root
Environment=XDG_DATA_HOME=/var/lib/caddy-naive
Environment=XDG_CONFIG_HOME=/etc/naiveproxy
ExecStart=/usr/local/bin/caddy-naive run --config /etc/naiveproxy/Caddyfile --adapter caddyfile
Restart=on-failure
RestartSec=2s
LimitNOFILE=1048576
NoNewPrivileges=true
PrivateTmp=true
ProtectHome=true
ProtectSystem=full
ReadWritePaths=/etc/naiveproxy /var/lib/caddy-naive /var/log/caddy

[Install]
WantedBy=multi-user.target
EOF_NAIVE_SERVICE
  /usr/local/bin/caddy-naive validate --config /etc/naiveproxy/Caddyfile --adapter caddyfile >/dev/null 2>&1 || { echo -e "${RED}Error: el Caddyfile de NaïveProxy no valida.${NC}"; return 1; }
  systemctl daemon-reload
  systemctl enable naiveproxy.service || { echo -e "${RED}Error: no se pudo habilitar NaïveProxy.${NC}"; return 1; }
  if ! systemctl restart naiveproxy.service; then
    journalctl -u naiveproxy -n 50 --no-pager
    echo -e "${RED}Error: NaïveProxy failed to start.${NC}"
    return 1
  fi
  # Expiración automática (idéntica a la de legacy/modules/6c-naiveproxy.sh).
cat <<'EOF_NAIVE_EXP' > /usr/local/bin/naiveproxy-exp
#!/bin/bash
# naiveproxy-exp — poda diaria de cuentas NaïveProxy expiradas.
# La expiración es el ÚLTIMO campo de users.txt (usuario contraseña
# expiración). Quita del Caddyfile las líneas basic_auth de los usuarios
# expirados, valida con `caddy validate` y reinicia, con rollback.
# Si no queda ninguna cuenta vigente, DETIENE y deshabilita el servicio:
# un forward_proxy sin basic_auth sería un proxy abierto.
set -o pipefail
umask 077
now=$(date +%Y-%m-%d)
USER_DB="/etc/naiveproxy/users.txt"
CONFIG="/etc/naiveproxy/Caddyfile"
[ -s "$USER_DB" ] || exit 0
exec 9>/run/lock/naiveproxy-config.lock
flock -w 30 9 || { logger -t naiveproxy-exp "Timed out waiting for the NaiveProxy config lock"; exit 1; }
work_dir=$(mktemp -d /tmp/naiveproxy-exp.XXXXXX) || exit 1
trap 'rm -rf "$work_dir"' EXIT
awk -v d="$now" 'NF && $NF < d {print $1}' "$USER_DB" > "$work_dir/expired" || exit 1
[ -s "$work_dir/expired" ] || exit 0
awk -v d="$now" 'NF && $NF >= d' "$USER_DB" > "$work_dir/users.txt" || exit 1
cp -p "$USER_DB" "$work_dir/users.backup" || exit 1
if [ ! -s "$work_dir/users.txt" ]; then
  systemctl disable --now naiveproxy.service >/dev/null 2>&1 || systemctl stop naiveproxy.service >/dev/null 2>&1 || true
  install -m 600 "$work_dir/users.txt" "$USER_DB" || exit 1
  logger -t naiveproxy-exp "All NaiveProxy accounts expired; service stopped and disabled until a new account is added"
  exit 0
fi
[ -s "$CONFIG" ] || { logger -t naiveproxy-exp "Missing $CONFIG"; exit 1; }
awk 'NR == FNR {expired[$1] = 1; next} $1 == "basic_auth" && ($2 in expired) {next} {print}' \
  "$work_dir/expired" "$CONFIG" > "$work_dir/Caddyfile" || exit 1
grep -q '^[[:space:]]*basic_auth[[:space:]]' "$work_dir/Caddyfile" || { logger -t naiveproxy-exp "Refusing to write a Caddyfile without basic_auth"; exit 1; }
/usr/local/bin/caddy-naive validate --config "$work_dir/Caddyfile" --adapter caddyfile >/dev/null 2>&1 || { logger -t naiveproxy-exp "Pruned Caddyfile does not validate; nothing changed"; exit 1; }
cp -p "$CONFIG" "$work_dir/config.backup" || exit 1
install -m 600 "$work_dir/Caddyfile" "$CONFIG" || exit 1
install -m 600 "$work_dir/users.txt" "$USER_DB" || exit 1
systemctl restart naiveproxy.service || {
  install -m 600 "$work_dir/config.backup" "$CONFIG"
  install -m 600 "$work_dir/users.backup" "$USER_DB"
  systemctl restart naiveproxy.service || true
  logger -t naiveproxy-exp "Expiry update rolled back because NaiveProxy failed to restart"
  exit 1
}
EOF_NAIVE_EXP
chmod 755 /usr/local/bin/naiveproxy-exp
echo "15 0 * * * root /usr/local/bin/naiveproxy-exp >/dev/null 2>&1" > /etc/cron.d/naiveproxy-expiry
  _proto_service_ok naiveproxy.service || return 1
  echo -e "${BLUE}NaïveProxy instalado en el puerto TCP ${_port}.${NC}"
  echo "Servidor: ${DOMAIN}:${_port}"
  echo "Usuario NaïveProxy (visible): $(awk 'NR==1{print $1}' /etc/naiveproxy/users.txt)"
  echo "Contraseña NaïveProxy (visible): $(awk 'NR==1{print $2}' /etc/naiveproxy/users.txt)"
  echo "URL de proxy (cliente naive): https://$(awk 'NR==1{print $1":"$2}' /etc/naiveproxy/users.txt)@${DOMAIN}:${_port}"
  echo "Si el certificado es autofirmado, el cliente debe permitir certificados no confiables."
  return 0
}

# install_snell — Snell v4.1.1 (TCP 8446). Adaptado de 6d-snell.sh.
# Una sola PSK compartida (sin cuentas por usuario); si existe en
# la config se conserva. Sin checksum publicado por el autor: se
# verifica descomprimiendo y levantando el servicio. No reinicia xray.
install_snell() {
  local _port="${SNELL_PORT:-8446}" _ver="v4.1.1" _arch="" _asset="" _tmp="" _bin="" _psk=""
  echo -e "\n${YELLOW}INSTALAR SNELL v4 (TCP ${_port}) — Nexora Tunnel${NC}"
  case "$(uname -m)" in
    x86_64|amd64) _arch="amd64" ;;
    aarch64|arm64) _arch="aarch64" ;;
    armv7l|armv7*) _arch="armv7l" ;;
    i386|i486|i586|i686) _arch="i386" ;;
    *) echo -e "${RED}Error: arquitectura no soportada para Snell: $(uname -m).${NC}"; return 1 ;;
  esac
  _asset="snell-server-${_ver}-linux-${_arch}.zip"
  _tmp=$(mktemp -d /tmp/snell-install.XXXXXX) || return 1
  if ! curl -fL --retry 3 -o "$_tmp/$_asset" "https://dl.nssurge.com/snell/$_asset"; then
    rm -rf "$_tmp"
    echo -e "${RED}Error: Snell download failed.${NC}"
    return 1
  fi
  command -v unzip >/dev/null 2>&1 || apt-get install -y unzip >/dev/null 2>&1 || { echo -e "${RED}Error: no se pudo instalar unzip (necesario para Snell).${NC}"; rm -rf "$_tmp"; return 1; }
  if ! unzip -o -q "$_tmp/$_asset" -d "$_tmp" 2>/dev/null; then
    rm -rf "$_tmp"
    echo -e "${RED}Error: Snell extraction failed.${NC}"
    return 1
  fi
  _bin=$(find "$_tmp" -name 'snell-server' -type f 2>/dev/null | head -n 1)
  if [[ -z "$_bin" ]]; then
    rm -rf "$_tmp"
    echo -e "${RED}Error: Snell binary not found in the release archive.${NC}"
    return 1
  fi
  install -m 755 "$_bin" /usr/local/bin/snell-server
  rm -rf "$_tmp"
  mkdir -p /etc/snell
  if [[ -s /etc/snell/snell-server.conf ]]; then
    _psk="$(awk -F'=' '/^[[:space:]]*psk[[:space:]]*=/{gsub(/[[:space:]]/, "", $2); print $2; exit}' /etc/snell/snell-server.conf)"
  fi
  if [[ -z "${_psk:-}" ]]; then
    _psk="$(_proto_rand_hex 16)"
  fi
  cat > /etc/snell/snell-server.conf <<EOF_SNELL_CONF
[snell-server]
listen = 0.0.0.0:${_port}
psk = ${_psk}
ipv6 = false
EOF_SNELL_CONF
  chmod 600 /etc/snell/snell-server.conf
  printf '%s\n' "$_ver" > /etc/snell/version.txt
  chmod 600 /etc/snell/version.txt
  cat > /etc/systemd/system/snell-server.service <<'EOF_SNELL_SERVICE'
[Unit]
Description=Snell v4 server (Surge)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=root
ExecStart=/usr/local/bin/snell-server -c /etc/snell/snell-server.conf
Restart=on-failure
RestartSec=2s
LimitNOFILE=1048576
NoNewPrivileges=true
PrivateTmp=true
ProtectHome=true
ProtectSystem=full
ReadWritePaths=/etc/snell

[Install]
WantedBy=multi-user.target
EOF_SNELL_SERVICE
  systemctl daemon-reload
  systemctl enable snell-server.service || { echo -e "${RED}Error: no se pudo habilitar Snell.${NC}"; return 1; }
  if ! systemctl restart snell-server.service; then
    journalctl -u snell-server -n 50 --no-pager
    echo -e "${RED}Error: Snell failed to start.${NC}"
    return 1
  fi
  if ! systemctl is-active --quiet snell-server.service; then
    journalctl -u snell-server -n 50 --no-pager
    echo -e "${RED}Error: Snell installed but the service is not active.${NC}"
    return 1
  fi
  echo -e "${BLUE}Snell v4 instalado en el puerto TCP ${_port}.${NC}"
  echo "Servidor: ${DOMAIN}:${_port}  (version=4)"
  echo "PSK de Snell (visible, es la única credencial): $(awk -F'=' '/^[[:space:]]*psk[[:space:]]*=/{gsub(/[[:space:]]/, "", $2); print $2; exit}' /etc/snell/snell-server.conf)"
  echo "Línea Surge: Nexora Tunnel = snell, ${DOMAIN}, ${_port}, psk=$(awk -F'=' '/^[[:space:]]*psk[[:space:]]*=/{gsub(/[[:space:]]/, "", $2); print $2; exit}' /etc/snell/snell-server.conf), version=4, tfo=true"
  echo "Snell no tiene cuentas por usuario: quien tenga la PSK puede usar el servidor."
  return 0
}

# install_brook — Brook v20270101 (TCP 9999). Adaptado de 6e-brook.sh.
# Una sola contraseña compartida (sin cuentas por usuario en un
# puerto); si users.txt existe se conserva. Sin checksum publicado
# por el autor: se verifica con `brook --version` + servicio activo.
# No reinicia xray.
install_brook() {
  local _port="${BROOK_PORT:-9999}" _ver="v20270101" _asset="" _tmp="" _pass=""
  echo -e "\n${YELLOW}INSTALAR BROOK (TCP ${_port}) — Nexora Tunnel${NC}"
  case "$(uname -m)" in
    x86_64|amd64) _asset="brook_linux_amd64" ;;
    aarch64|arm64) _asset="brook_linux_arm64" ;;
    armv7l|armv7*) _asset="brook_linux_arm7" ;;
    armv6l|armv6*) _asset="brook_linux_arm6" ;;
    i386|i486|i586|i686) _asset="brook_linux_386" ;;
    *) echo -e "${RED}Error: arquitectura no soportada para Brook: $(uname -m).${NC}"; return 1 ;;
  esac
  _tmp=$(mktemp -d /tmp/brook-install.XXXXXX) || return 1
  if ! curl -fL --retry 3 -o "$_tmp/brook" "https://github.com/txthinking/brook/releases/download/${_ver}/$_asset"; then
    rm -rf "$_tmp"
    echo -e "${RED}Error: Brook download failed.${NC}"
    return 1
  fi
  install -m 755 "$_tmp/brook" /usr/local/bin/brook
  rm -rf "$_tmp"
  /usr/local/bin/brook --version >/dev/null 2>&1 || { echo -e "${RED}Error: el binario brook no ejecuta.${NC}"; return 1; }
  mkdir -p /etc/brook
  if [[ ! -s /etc/brook/users.txt ]]; then
    _pass="$(_proto_rand_hex 16)"
    printf '%s %s %s\n' "default" "$_pass" "$(_proto_expiry_plus365)" > /etc/brook/users.txt
  fi
  chmod 600 /etc/brook/users.txt
  mkdir -p /usr/local/libexec
  cat <<'EOF_BROOK_START' > /usr/local/libexec/brook-start
#!/bin/bash
pass="$(awk 'NR==1{print $2}' /etc/brook/users.txt 2>/dev/null)"
[[ -n "$pass" ]] || exit 1
exec /usr/local/bin/brook server --listen :9999 --password "$pass"
EOF_BROOK_START
  chmod 700 /usr/local/libexec/brook-start
  cat > /etc/systemd/system/brook-server.service <<'EOF_BROOK_SERVICE'
[Unit]
Description=Brook server
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=root
ExecStart=/usr/local/libexec/brook-start
Restart=on-failure
RestartSec=2s
LimitNOFILE=1048576
NoNewPrivileges=true
PrivateTmp=true
ProtectHome=true
ProtectSystem=full
ReadWritePaths=/etc/brook

[Install]
WantedBy=multi-user.target
EOF_BROOK_SERVICE
  systemctl daemon-reload
  systemctl enable brook-server.service || { echo -e "${RED}Error: no se pudo habilitar Brook.${NC}"; return 1; }
  if ! systemctl restart brook-server.service; then
    journalctl -u brook-server -n 50 --no-pager
    echo -e "${RED}Error: Brook failed to start.${NC}"
    return 1
  fi
  # Expiración automática (idéntica a la de legacy/modules/6e-brook.sh).
cat <<'EOF_BROOK_EXP' > /usr/local/bin/brook-exp
#!/bin/bash
# brook-exp — poda diaria de la cuenta Brook expirada.
# Brook tiene una sola contraseña compartida; si la cuenta expira, se
# elimina y el servicio se detiene y deshabilita hasta crear otra.
set -o pipefail
umask 077
now=$(date +%Y-%m-%d)
USER_DB="/etc/brook/users.txt"
[ -s "$USER_DB" ] || exit 0
exec 9>/run/lock/brook-config.lock
flock -w 30 9 || { logger -t brook-exp "Timed out waiting for the Brook config lock"; exit 1; }
work_dir=$(mktemp -d /tmp/brook-exp.XXXXXX) || exit 1
trap 'rm -rf "$work_dir"' EXIT
awk -v d="$now" 'NF && $NF < d {found = 1} END {exit !found}' "$USER_DB" || exit 0
awk -v d="$now" 'NF && $NF >= d' "$USER_DB" > "$work_dir/users.txt" || exit 1
install -m 600 "$work_dir/users.txt" "$USER_DB" || exit 1
if [ -s "$USER_DB" ]; then
  systemctl restart brook-server.service || { logger -t brook-exp "Brook failed to restart after expiry cleanup"; exit 1; }
else
  systemctl disable --now brook-server.service >/dev/null 2>&1 || systemctl stop brook-server.service >/dev/null 2>&1 || true
  logger -t brook-exp "The Brook account expired; service stopped and disabled until a new account is added"
fi
EOF_BROOK_EXP
chmod 755 /usr/local/bin/brook-exp
echo "20 0 * * * root /usr/local/bin/brook-exp >/dev/null 2>&1" > /etc/cron.d/brook-expiry
  _proto_service_ok brook-server.service || return 1
  echo -e "${BLUE}Brook instalado en el puerto TCP ${_port}.${NC}"
  echo "Servidor: ${DOMAIN}:${_port}"
  echo "Usuario Brook (visible): $(awk 'NR==1{print $1}' /etc/brook/users.txt)"
  echo "Contraseña Brook (visible): $(awk 'NR==1{print $2}' /etc/brook/users.txt)"
  /usr/local/bin/brook link --server "${DOMAIN}:${_port}" --password "$(awk 'NR==1{print $2}' /etc/brook/users.txt)" --name 'NexoraTunnel-Brook' 2>/dev/null || true
  echo "Brook usa una sola contraseña compartida: no hay cuentas por usuario en un puerto."
  return 0
}

# install_xray_reality — inbound VLESS + Reality en Xray (TCP 8443).
# Adaptado de 50-xray.sh (sección Reality). No es un binario propio:
# añade el inbound con jq a la config existente, valida con
# `xray run -test` y solo entonces instala y reinicia Xray con
# xray_service_restart(). Las claves X25519 se reutilizan si ya
# existen en reality.env (no romper los enlaces ya dados). El aviso
# del túnel (_proto_tunnel_check) va ANTES de tocar nada o pedir
# datos. Si la validación falla: no se toca la config activa.
# SÍ reinicia xray.
install_xray_reality() {
  local _env="/etc/xray/reality.env" _cfg="${XRAY_CONFIG:-/etc/xray/config.json}"
  local _dest="" _dest_host="" _in="" _keys="" _tmp="" _bak=""
  echo -e "\n${YELLOW}INSTALAR VLESS + REALITY (TCP 8443) — Nexora Tunnel${NC}"
  proto_is_installed xray || { echo -e "${RED}Error: Xray no está instalado. Instala Xray primero con el instalador completo.${NC}"; return 1; }
  _proto_tunnel_check "VLESS + Reality" || return 1
  if [[ -s "$_env" ]]; then
    # shellcheck disable=SC1090
    source "$_env"
  fi
  if [[ -z "${REALITY_PRIVATE_KEY:-}" || -z "${REALITY_PUBLIC_KEY:-}" ]]; then
    echo "Generando par de claves Reality (X25519)..."
    _keys="$(/usr/local/bin/xray x25519 2>/dev/null)" || { echo -e "${RED}Error: no se pudo generar el par de claves Reality.${NC}"; return 1; }
    REALITY_PRIVATE_KEY="$(printf '%s' "$_keys" | awk '/^Private key:/{print $3; exit} /^PrivateKey:/{print $2; exit}')"
    REALITY_PUBLIC_KEY="$(printf '%s' "$_keys" | awk '/^Public key:/{print $3; exit} /^Password \(PublicKey\):/{print $3; exit}')"
    unset _keys
    if [[ -z "$REALITY_PRIVATE_KEY" || -z "$REALITY_PUBLIC_KEY" ]]; then
      echo -e "${RED}Error: no se pudo generar el par de claves Reality (salida de 'xray x25519' inesperada).${NC}"
      return 1
    fi
    REALITY_SHORT_ID="$(openssl rand -hex 8 2>/dev/null || echo "0123456789abcdef")"
  fi
  REALITY_DEST="${XRAY_REALITY_DEST:-${REALITY_DEST:-www.microsoft.com:443}}"
  read -rp "Destino Reality (SNI, host:puerto) [${REALITY_DEST}]: " _in
  if [[ -n "${_in:-}" ]]; then
    if [[ "$_in" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?:[0-9]{1,5}$ ]]; then
      REALITY_DEST="$_in"
    else
      echo -e "${YELLOW}Destino Reality inválido ('${_in}'); se usa ${REALITY_DEST}.${NC}"
    fi
  fi
  if ! [[ "$REALITY_DEST" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?:[0-9]{1,5}$ ]]; then
    echo -e "${YELLOW}Destino Reality inválido ('${REALITY_DEST}'); se usa www.microsoft.com:443.${NC}"
    REALITY_DEST="www.microsoft.com:443"
  fi
  _dest_host="${REALITY_DEST%%:*}"
  _dest="$REALITY_DEST"
  {
    printf 'REALITY_PRIVATE_KEY=%q\n' "$REALITY_PRIVATE_KEY"
    printf 'REALITY_PUBLIC_KEY=%q\n' "$REALITY_PUBLIC_KEY"
    printf 'REALITY_SHORT_ID=%q\n' "${REALITY_SHORT_ID:-}"
    printf 'REALITY_DEST=%q\n' "$REALITY_DEST"
  } > "$_env"
  chmod 600 "$_env"
  echo "Reality: destino ${REALITY_DEST}, clave pública ${REALITY_PUBLIC_KEY}."
  _bak="/etc/xray/config.json.bak.$(date +%Y%m%d%H%M%S)"
  cp -a "$_cfg" "$_bak" 2>/dev/null || { echo -e "${RED}Error: no se pudo respaldar ${_cfg}.${NC}"; return 1; }
  _tmp=$(mktemp /tmp/xray-reality.XXXXXX.json) || return 1
  if ! jq -n --arg dest "$_dest" --arg host "$_dest_host" --arg priv "$REALITY_PRIVATE_KEY" --arg sid "${REALITY_SHORT_ID:-}" \
      '{tag: "vless-reality", port: 8443, protocol: "vless",
        settings: {clients: [], decryption: "none"},
        streamSettings: {network: "tcp", security: "reality",
          realitySettings: {show: false, dest: $dest, xver: 0, serverNames: [$host], privateKey: $priv, shortIds: ["", $sid], fingerprint: "chrome"},
          sockopt: {tcpFastOpen: true}}}' > "$_tmp.inbound" 2>/dev/null; then
    rm -f "$_tmp" "$_tmp.inbound"
    echo -e "${RED}Error: no se pudo construir el inbound Reality.${NC}"
    return 1
  fi
  if ! jq --slurpfile inbound "$_tmp.inbound" \
      'if (.inbounds | map(.tag) | index("vless-reality")) then . else .inbounds += $inbound end' \
      "$_cfg" > "$_tmp" 2>/dev/null; then
    rm -f "$_tmp" "$_tmp.inbound"
    echo -e "${RED}Error: no se pudo añadir el inbound Reality a la configuración.${NC}"
    return 1
  fi
  rm -f "$_tmp.inbound"
  if ! /usr/local/bin/xray run -test -config "$_tmp" >/dev/null 2>&1; then
    rm -f "$_tmp"
    echo -e "${RED}Error: la configuración con Reality no pasa la validación de Xray; no se tocó la configuración activa (respaldo en $_bak).${NC}"
    return 1
  fi
  install -m 600 "$_tmp" "$_cfg" || { rm -f "$_tmp"; echo -e "${RED}Error: no se pudo instalar la configuración nueva.${NC}"; return 1; }
  rm -f "$_tmp"
  touch /etc/xray/reality.txt
  chmod 600 /etc/xray/reality.txt
  xray_service_restart || { echo -e "${RED}Error: Xray no se reinició; la configuración nueva quedó guardada pero no aplicada (respaldo en $_bak).${NC}"; return 1; }
  _proto_service_ok xray.service || return 1
  echo -e "${BLUE}VLESS + Reality instalado (TCP 8443; destino ${_dest}; clave pública ${REALITY_PUBLIC_KEY}).${NC}"
  echo "  Respaldo de la configuración anterior: $_bak"
  return 0
}

# install_xray_shadowsocks — inbounds Shadowsocks 2022 (8388) y
# legacy (8389) en Xray. Adaptado de 50-xray.sh. Mismo patrón que
# Reality: jq + validar + instalar + reiniciar con
# xray_service_restart(); si la validación falla no se toca la
# config activa. El aviso del túnel va ANTES de tocar nada.
# SÍ reinicia xray.
install_xray_shadowsocks() {
  local _cfg="${XRAY_CONFIG:-/etc/xray/config.json}" _tmp="" _bak=""
  echo -e "\n${YELLOW}INSTALAR SHADOWSOCKS (8388/8389) — Nexora Tunnel${NC}"
  proto_is_installed xray || { echo -e "${RED}Error: Xray no está instalado. Instala Xray primero con el instalador completo.${NC}"; return 1; }
  _proto_tunnel_check "Shadowsocks" || return 1
  _bak="/etc/xray/config.json.bak.$(date +%Y%m%d%H%M%S)"
  cp -a "$_cfg" "$_bak" 2>/dev/null || { echo -e "${RED}Error: no se pudo respaldar ${_cfg}.${NC}"; return 1; }
  _tmp=$(mktemp /tmp/xray-shadowsocks.XXXXXX.json) || return 1
  if ! jq --slurpfile ss2022 <(jq -n '{tag: "shadowsocks-2022", port: 8388, protocol: "shadowsocks", settings: {method: "2022-blake3-aes-256-gcm", users: [], network: "tcp,udp"}}') \
        --slurpfile sslegacy <(jq -n '{tag: "shadowsocks-legacy", port: 8389, protocol: "shadowsocks", settings: {method: "aes-256-gcm", users: [], network: "tcp,udp"}}') \
      'if (.inbounds | map(.tag) | index("shadowsocks-2022")) then . else .inbounds += $ss2022 end
       | if (.inbounds | map(.tag) | index("shadowsocks-legacy")) then . else .inbounds += $sslegacy end' \
      "$_cfg" > "$_tmp" 2>/dev/null; then
    rm -f "$_tmp"
    echo -e "${RED}Error: no se pudieron añadir los inbounds Shadowsocks a la configuración.${NC}"
    return 1
  fi
  if ! /usr/local/bin/xray run -test -config "$_tmp" >/dev/null 2>&1; then
    rm -f "$_tmp"
    echo -e "${RED}Error: la configuración con Shadowsocks no pasa la validación de Xray; no se tocó la configuración activa (respaldo en $_bak).${NC}"
    return 1
  fi
  install -m 600 "$_tmp" "$_cfg" || { rm -f "$_tmp"; echo -e "${RED}Error: no se pudo instalar la configuración nueva.${NC}"; return 1; }
  rm -f "$_tmp"
  touch /etc/xray/shadowsocks.txt /etc/xray/shadowsocks-legacy.txt
  chmod 600 /etc/xray/shadowsocks.txt /etc/xray/shadowsocks-legacy.txt
  xray_service_restart || { echo -e "${RED}Error: Xray no se reinició; la configuración nueva quedó guardada pero no aplicada (respaldo en $_bak).${NC}"; return 1; }
  _proto_service_ok xray.service || return 1
  echo -e "${BLUE}Shadowsocks instalado (2022 en 8388, legacy en 8389; TCP+UDP).${NC}"
  echo "  Respaldo de la configuración anterior: $_bak"
  return 0
}

# Instala SlipStream + Dante SOCKS + dnsdist en un servidor donde ya corre SlowDNS.
# Mueve SlowDNS del puerto 53 público a uno interno y pone dnsdist al frente como multiplexor.
install_slipstream() {
    clear
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    echo -e "                 ${BOLD}INSTALAR SLIPSTREAM${NC}"
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"

    sldns_svc="/etc/systemd/system/server-sldns.service"
    if [ ! -f "$sldns_svc" ]; then
        echo -e "${RED}No se encontró el servicio de SlowDNS. Este servidor no tiene la base esperada.${NC}"
        pause_return; return
    fi
    current_ns=$(grep 'ExecStart=' "$sldns_svc" | sed 's/.*server\.key \([^ ]*\) .*/\1/')

    SlowDNS_Internal_Port='5301'
    Slipstream_Internal_Port='5300'
    SlipstreamSocksPort='1080'
    SlipstreamInstallDir='/opt/slipstream-rust'
    SlipstreamPinnedCommit='bc772dd07d9a136dbd7553b0da575526de207847'
    DnsdistConf='/etc/dnsdist/dnsdist.conf'

    read -rp " Ingresa el dominio para SlipStream (ej. ss.${current_ns}): " -e -i "ss.${current_ns}" SlipstreamDomain
    while [ "$SlipstreamDomain" = "$current_ns" ]; do
        echo -e "\n${RED}✘ No puede ser igual al Nameserver de SlowDNS ($current_ns).${NC}"
        read -rp " Ingresa un dominio distinto para SlipStream: " -e -i "ss.$current_ns" SlipstreamDomain
    done

    echo -e "\n${BLUE}Instalando dependencias...${NC}"
    command -v danted >/dev/null 2>&1 || apt-get install -y dante-server
    command -v dnsdist >/dev/null 2>&1 || apt-get install -y dnsdist
    apt-get install -y cmake pkg-config libssl-dev build-essential git >/dev/null 2>&1

    echo -e "${BLUE}Moviendo SlowDNS al puerto interno ${SlowDNS_Internal_Port}...${NC}"
    sed -i "s|-udp [^ ]* -privkey-file|-udp 127.0.0.1:${SlowDNS_Internal_Port} -privkey-file|" "$sldns_svc"
    systemctl daemon-reload; systemctl restart server-sldns

    echo -e "${BLUE}Configurando Dante SOCKS...${NC}"
    EXT_IP="$(ip -4 addr show scope global 2>/dev/null | awk '/inet/{print $2}' | cut -d/ -f1 | head -1)"
    [ -z "$EXT_IP" ] && EXT_IP="$(curl -s --max-time 5 https://ifconfig.me 2>/dev/null)"
    cat > /etc/danted.conf <<DANTE_EOF
logoutput: syslog

internal: 127.0.0.1 port = ${SlipstreamSocksPort}
external: ${EXT_IP}

socksmethod: none
clientmethod: none

client pass {
    from: 127.0.0.1/32 to: 0.0.0.0/0
    log: connect disconnect error
}

socks pass {
    from: 127.0.0.1/32 to: 0.0.0.0/0
    protocol: tcp udp
    log: connect disconnect error
}
DANTE_EOF
    systemctl restart danted || { echo "ERROR: no se pudo reiniciar Dante." >&2; pause_return; return 1; }
    systemctl enable danted >/dev/null 2>&1 || echo "ADVERTENCIA: no se pudo habilitar Dante." >&2

    echo -e "${BLUE}Instalando Rust (si hace falta)...${NC}"
    # No se instala Rust automáticamente: el instalador Rust heredado
    # ejecutaba código remoto mutable.
    if ! command -v cargo &>/dev/null; then
        echo "ERROR: cargo no está instalado. Instala Rust (rustup oficial o el módulo mantenido) y vuelve a intentarlo." >&2
        pause_return; return 1
    fi
    source "$HOME/.cargo/env" 2>/dev/null || true

    echo -e "${BLUE}Clonando y compilando Slipstream (esto tarda unos minutos)...${NC}"
    if [ -d "$SlipstreamInstallDir/.git" ]; then
        cd "$SlipstreamInstallDir" || { echo "ERROR: no se pudo entrar a $SlipstreamInstallDir." >&2; pause_return; return 1; }
    else
        rm -rf "$SlipstreamInstallDir"
        git clone --quiet https://github.com/Mygod/slipstream-rust.git "$SlipstreamInstallDir" || { echo "ERROR: no se pudo clonar slipstream-rust." >&2; pause_return; return 1; }
        cd "$SlipstreamInstallDir" || { echo "ERROR: no se pudo entrar a $SlipstreamInstallDir." >&2; pause_return; return 1; }
    fi
    git fetch --quiet origin || { echo "ERROR: no se pudo actualizar slipstream-rust." >&2; pause_return; return 1; }
    git checkout --quiet "$SlipstreamPinnedCommit" || { echo "ERROR: no se pudo fijar slipstream-rust en $SlipstreamPinnedCommit." >&2; pause_return; return 1; }
    if [[ "$(git rev-parse HEAD)" != "$SlipstreamPinnedCommit" ]]; then
        echo "ERROR: slipstream-rust no quedó en el commit fijado $SlipstreamPinnedCommit." >&2
        pause_return; return 1
    fi
    git submodule update --init --recursive --quiet || { echo "ERROR: no se pudieron actualizar los submódulos de slipstream-rust." >&2; pause_return; return 1; }
    cargo build --release -p slipstream-server --quiet 2>&1 || { echo "ERROR: falló la compilación de slipstream-server." >&2; pause_return; return 1; }
    cd /root

    cat > /etc/systemd/system/slipstream.service <<SLIPSTREAM_EOF
[Unit]
Description=Slipstream DNS Tunnel Server
After=network.target danted.service
Wants=danted.service

[Service]
Type=simple
ExecStart=${SlipstreamInstallDir}/target/release/slipstream-server \\
    --dns-listen-port ${Slipstream_Internal_Port} \\
    --target-address 127.0.0.1:${SlipstreamSocksPort} \\
    --domain ${SlipstreamDomain} \\
    --cert ${SlipstreamInstallDir}/cert.pem \\
    --key ${SlipstreamInstallDir}/key.pem \\
    --reset-seed ${SlipstreamInstallDir}/reset-seed
WorkingDirectory=${SlipstreamInstallDir}
Restart=always
RestartSec=5
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
SLIPSTREAM_EOF
    systemctl daemon-reload
    systemctl enable slipstream >/dev/null 2>&1 || echo "ADVERTENCIA: no se pudo habilitar SlipStream." >&2
    systemctl restart slipstream || { echo "ERROR: no se pudo reiniciar SlipStream." >&2; pause_return; return 1; }
    echo "$SlipstreamDomain" > /etc/nexora-tunnel/deekayvpn/slipstream_domain.txt
    chmod 600 /etc/nexora-tunnel/deekayvpn/slipstream_domain.txt

    echo -e "${BLUE}Configurando dnsdist como multiplexor en el puerto 53...${NC}"
    mkdir -p "$(dirname "$DnsdistConf")"
    cat > "$DnsdistConf" <<DNSDIST_EOF
setLocal("0.0.0.0:53")

newServer({address="127.0.0.1:${SlowDNS_Internal_Port}", name="slowdns"})
newServer({address="127.0.0.1:${Slipstream_Internal_Port}", name="slipstream"})

addAction(SuffixMatchNodeRule("${current_ns}."), PoolAction("slowdns_pool"))
setPoolServers("slowdns_pool", {getServer(0)})

addAction(SuffixMatchNodeRule("${SlipstreamDomain}."), PoolAction("slipstream_pool"))
setPoolServers("slipstream_pool", {getServer(1)})

addAction(AllRule(), DropAction())
DNSDIST_EOF
    systemctl daemon-reload
    systemctl enable dnsdist >/dev/null 2>&1 || echo "ADVERTENCIA: no se pudo habilitar dnsdist." >&2
    systemctl restart dnsdist || { echo "ERROR: no se pudo reiniciar dnsdist." >&2; pause_return; return 1; }

    if systemctl is-active --quiet slipstream && systemctl is-active --quiet dnsdist && systemctl is-active --quiet danted; then
        echo -e "\n${BLUE}✔ SlipStream instalado y multiplexado con SlowDNS en el puerto 53.${NC}"
        echo -e "  Dominio SlipStream : ${YELLOW}${SlipstreamDomain}${NC}"
        echo -e "  SOCKS interno      : 127.0.0.1:${SlipstreamSocksPort}"
    else
        echo -e "\n${RED}Algo no arrancó bien. Revisa:${NC}"
        echo -e "  journalctl -u slipstream --no-pager -n 30"
        echo -e "  journalctl -u dnsdist --no-pager -n 30"
        echo -e "  journalctl -u danted --no-pager -n 30"
    fi
    pause_return
}

change_status() {
    clear
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    echo -e "             ${BOLD}CAMBIAR MENSAJE DE STATUS (WS)${NC}"
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    proxy_file="/etc/socksproxy/proxy.js"
    if [ ! -f "$proxy_file" ]; then echo -e "${RED}Archivo proxy.js no encontrado.${NC}"; pause_return; return; fi
    line_num=$(grep -n "clientSocket.write('HTTP/1.1 101" "$proxy_file" | head -n1 | cut -d: -f1)
    if [ -z "$line_num" ]; then echo -e "${RED}No se encontró la línea de status en proxy.js.${NC}"; pause_return; return; fi
    current_status=$(sed -n "${line_num}p" "$proxy_file" | sed 's/^[[:space:]]*//')
    echo -e " Línea Actual:\n ${YELLOW}${current_status}${NC}\n"
    echo -e " Escribe el mensaje completo, libre: texto plano o HTML"
    echo -e " (ej: <font color=\"red\">Mi Texto</font> <b>Extra</b>)."
    echo -e " Nota: no uses comillas simples (') dentro del mensaje.\n"
    read -rp " Nuevo Mensaje de Status: " new_status
    if [ -n "$new_status" ]; then
        esc_msg=$(printf '%s' "$new_status" | sed "s/'/’/g")
        awk -v ln="$line_num" -v msg="$esc_msg" 'NR==ln{printf "            clientSocket.write(%cHTTP/1.1 101 %s\\r\\n\\r\\n%c);\n", 39, msg, 39; next} {print}' "$proxy_file" > "${proxy_file}.tmp" && mv "${proxy_file}.tmp" "$proxy_file"
        for u in $(systemctl list-units --all --type=service --no-legend 'ws-proxy@*' 2>/dev/null | awk '{print $1}'); do systemctl restart "$u"; done
        echo -e "\n${BLUE}✔ Mensaje de status actualizado.${NC}"
    else echo -e "\n${RED}Acción cancelada.${NC}"; fi
    pause_return
}

change_banner() {
    clear
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    echo -e "                 ${BOLD}EDITAR BANNER (SSH / STUNNEL)${NC}"
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    echo -e " Se abrirá el banner en nano para que lo edites a tu gusto."
    echo -e " Guarda con ${YELLOW}CTRL+O${NC} + ENTER y sal con ${YELLOW}CTRL+X${NC}.\n"
    read -rp " Presiona ENTER para continuar o escribe 0 para cancelar: " conf
    if [ "$conf" = "0" ]; then echo -e "\n${RED}Acción cancelada.${NC}"; pause_return; return; fi
    nano /etc/nexora-tunnel-banner
    systemctl restart ssh stunnel4 2>/dev/null
    echo -e "\n${BLUE}✔ Banner actualizado y servicios reiniciados.${NC}"
    pause_return
}

# --- Advanced / Danger Zone ---
# --- Protección de cuentas (firma HMAC de la app Nexora Tunnel VPN) ---
# EN PAUSA: sin entrada en el menú hasta definir la integración con la
# app. Nada de esta sección se ejecuta mientras protect_menu no se llame
# (sin clave ni cuentas protegidas, las comprobaciones devuelven vacío).
# Una cuenta protegida solo conecta desde la app que envía la cabecera
#   X-Nexora-Auth: v1.<hex HMAC-SHA256(clave, "nexora-v1:" + credencial)>
# (credencial = usuario SSH, UUID VLESS/VMess o contraseña Trojan). La
# firma es fija por cuenta porque Xray manda cabeceras estáticas. Solo se
# envía al abrir la conexión; no es un inicio de sesión. En SSH por SSL la
# app la manda justo tras el TLS (sslh la lleva al proxy WebSocket).
#  - SSH: el sshd principal niega el grupo nexora-protected; el proxy
#    WebSocket (proxy.js) solo pasa al sshd protegido (127.0.0.1:10022)
#    si la firma es válida. Directo, SSL, Squid y SlowDNS quedan cerrados.
#  - Xray: la cuenta sale de todos los inbounds y entra en los nx-* (WS y
#    HTTPUpgrade), detrás de la compuerta nexora-gate (127.0.0.1:10200),
#    que rechaza con 404 toda petición sin firma válida. Reality, gRPC,
#    XHTTP y Shadowsocks quedan cerrados para esa cuenta.
# La clave se escribe oculta, se guarda 0640 root:nexora-gate y no se
# muestra nunca (solo una huella para compararla con la de la app).
PROTECT_DIR="/etc/nexora-tunnel/protect"
PROTECT_KEY="$PROTECT_DIR/hmac.key"
PROTECT_DB="$PROTECT_DIR/accounts.tsv"
PROTECT_SAVED="$PROTECT_DIR/saved"
PROTECT_GROUP="nexora-protected"
PROTECT_GATE_GROUP="nexora-gate"
PROTECT_SSHD_PORT=10022
PROTECT_GATE_PORT=10200
PROTECT_SSHD_CONF="/etc/ssh/sshd_config_nexora_protected"
PROTECT_JS_DIR="/etc/socksproxy"
PROTECT_WS_PORTS=(10080 25 2082 2086)
# etiqueta puerto ruta red protocolo
PROTECT_INBOUNDS=(
  "nx-vless-ws 10201 /nx-vless ws vless"
  "nx-vmess-ws 10202 /nx-vmess ws vmess"
  "nx-trojan-ws 10203 /nx-trojan ws trojan"
  "nx-vless-hup 10204 /nx-vless-hup httpupgrade vless"
  "nx-vmess-hup 10205 /nx-vmess-hup httpupgrade vmess"
)

protect_key_set() { [[ -s "$PROTECT_KEY" ]]; }
protect_fingerprint() { # huella pública de la clave (no la revela)
  protect_key_set || { echo "sin clave"; return; }
  { printf 'nexora-fp:'; cat "$PROTECT_KEY"; } | sha256sum | cut -c1-12
}
protect_is_protected() { awk -F'\t' -v u="$1" '$2 == u { f = 1 } END { exit !f }' "$PROTECT_DB" 2>/dev/null; }
protect_kinds() { awk -F'\t' -v u="$1" '$2 == u { printf "%s%s", s, $1; s = " " }' "$PROTECT_DB" 2>/dev/null; }
protect_cred() { awk -F'\t' -v u="$1" -v k="$2" '$1 == k && $2 == u { print $3; exit }' "$PROTECT_DB" 2>/dev/null; }

protect_write_auth_js() {
cat <<'EOF_NEXORA_AUTH'
'use strict';
// Firma de la app Nexora Tunnel VPN (cabecera X-Nexora-Auth).
const fs = require('fs');
const crypto = require('crypto');
const KEY = '/etc/nexora-tunnel/protect/hmac.key';
const DB = '/etc/nexora-tunnel/protect/accounts.tsv';
let stamp = null;
let tokens = new Set();
function load() {
  let s = '';
  try {
    const a = fs.statSync(KEY), b = fs.statSync(DB);
    s = [a.mtimeMs, a.size, b.mtimeMs, b.size].join(':');
  } catch (e) { stamp = null; tokens = new Set(); return tokens; }
  if (s === stamp) return tokens;
  const t = new Set();
  try {
    const key = fs.readFileSync(KEY, 'utf8').trim();
    if (key.length >= 32) {
      for (const line of fs.readFileSync(DB, 'utf8').split('\n')) {
        const f = line.split('\t');
        if (f.length >= 3 && f[2].trim() !== '') {
          t.add('v1.' + crypto.createHmac('sha256', key).update('nexora-v1:' + f[2].trim()).digest('hex'));
        }
      }
    }
  } catch (e) { /* sin clave legible: nada pasa como protegido */ }
  stamp = s; tokens = t;
  return t;
}
function headerToken(head) {
  const m = /\r?\nx-nexora-auth:[ \t]*([^\r\n]*)/i.exec(head);
  return m ? m[1].trim() : '';
}
function valid(head) {
  const tok = headerToken(head);
  return tok !== '' && load().has(tok);
}
module.exports = { valid, headerToken, load };
EOF_NEXORA_AUTH
}

protect_write_proxy_js() { # proxy.js del SSH-WebSocket (__SSH_PORT__ se sustituye)
cat <<'EOF_WS_PROXY'
const net = require('net');
const auth = require('./nexora-auth.js');
process.on('uncaughtException', (err) => { console.error('Unhandled Exception:', err); });
const TARGET_HOST = '127.0.0.1'; const TARGET_PORT = __SSH_PORT__; const PROTECTED_PORT = 10022;
const LISTEN_PORT = parseInt(process.argv[2]);
if (!LISTEN_PORT) { process.exit(1); }
const handleConnection = (clientSocket) => {
    clientSocket.once('data', (data) => {
        // Con firma válida de la app se entra al sshd de cuentas protegidas.
        // En ese caso (y solo en ese) lo que venga tras la cabecera en el
        // mismo bloque es SSH y se reenvía: así funciona también el modo SSL
        // (firma justo después del TLS). Sin firma, el primer bloque se
        // descarta entero, como siempre (payloads de inyectores).
        let port = TARGET_PORT; let rest = null;
        try {
            if (auth.valid(data.toString('latin1'))) {
                port = PROTECTED_PORT;
                const end = data.indexOf('\r\n\r\n');
                if (end >= 0 && end + 4 < data.length) rest = data.subarray(end + 4);
            }
        } catch (e) { port = TARGET_PORT; rest = null; }
        const targetSocket = net.connect(port, TARGET_HOST, () => {
            clientSocket.write('HTTP/1.1 101 <font color="yellow">Nexora Tunnel</font>\r\n\r\n');
            if (rest) targetSocket.write(rest);
            clientSocket.pipe(targetSocket); targetSocket.pipe(clientSocket);
        });
        targetSocket.on('error', () => clientSocket.destroy());
        targetSocket.on('close', () => clientSocket.destroy());
    });
    clientSocket.on('error', () => {}); clientSocket.on('close', () => {});
};
const server = net.createServer(handleConnection);
server.listen(LISTEN_PORT, '0.0.0.0', () => { console.log(`WS Proxy active on isolated port ${LISTEN_PORT}`); });
EOF_WS_PROXY
}

protect_write_gate_js() {
cat <<'EOF_NEXORA_GATE'
'use strict';
// Compuerta de cuentas Xray protegidas: Xray reenvía aquí (fallback con
// PROXY v2) las rutas /nx-*; solo pasa la petición con firma válida.
const net = require('net');
const auth = require('./nexora-auth.js');
process.on('uncaughtException', (e) => { console.error('nexora-gate:', e && e.message); });
const LISTEN = 10200;
const ROUTES = { '/nx-vless': 10201, '/nx-vmess': 10202, '/nx-trojan': 10203, '/nx-vless-hup': 10204, '/nx-vmess-hup': 10205 };
const SIG = Buffer.from([0x0d, 0x0a, 0x0d, 0x0a, 0x00, 0x0d, 0x0a, 0x51, 0x55, 0x49, 0x54, 0x0a]);
const MAX = 16384;
net.createServer((c) => {
  let buf = Buffer.alloc(0);
  let done = false;
  c.setTimeout(15000, () => c.destroy());
  const deny = () => {
    done = true;
    c.end('HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n');
  };
  const onData = (d) => {
    if (done) return;
    buf = Buffer.concat([buf, d]);
    if (buf.length > MAX) return deny();
    let off = 0;
    if (buf.length < 12 && SIG.subarray(0, buf.length).equals(buf)) return;
    if (buf.subarray(0, 12).equals(SIG)) {
      if (buf.length < 16) return;
      off = 16 + buf.readUInt16BE(14);
      if (buf.length < off) return;
    }
    const end = buf.indexOf('\r\n\r\n', off, 'latin1');
    if (end < 0) return;
    const head = buf.subarray(off, end + 2).toString('latin1');
    const m = /^[A-Z]+ ([^ ?\r\n]*)[^\r\n]* HTTP\/1\.[01]\r\n/.exec(head);
    const port = m ? ROUTES[m[1]] : undefined;
    if (!port || !auth.valid(head)) return deny();
    done = true;
    c.removeListener('data', onData);
    c.pause();
    c.setTimeout(0);
    const t = net.connect(port, '127.0.0.1', () => { t.write(buf); c.pipe(t); t.pipe(c); });
    t.on('error', () => c.destroy());
    t.on('close', () => c.destroy());
    c.on('close', () => t.destroy());
  };
  c.on('data', onData);
  c.on('error', () => {});
}).listen(LISTEN, '127.0.0.1');
EOF_NEXORA_GATE
}

# protect_ssh_port — puerto del sshd principal al que va el SSH-WebSocket.
protect_ssh_port() {
  local p=""
  p=$(sed -n 's/.*const TARGET_PORT = \([0-9][0-9]*\);.*/\1/p' "$PROTECT_JS_DIR/proxy.js" 2>/dev/null | head -n1)
  [[ -n "$p" ]] || p=$(awk '$1 == "Port" { print $2; exit }' /etc/ssh/sshd_config 2>/dev/null)
  printf '%s' "${p:-22}"
}

protect_sshd_bin() { command -v sshd 2>/dev/null || printf '/usr/sbin/sshd'; }

protect_install_file() { # protect_install_file <destino> <modo> — lee stdin; 0 si cambió
  local dst="$1" mode="$2" tmp=""
  tmp=$(mktemp "${dst}.XXXXXX") || return 2
  cat > "$tmp"
  if [[ -f "$dst" ]] && cmp -s "$tmp" "$dst"; then rm -f "$tmp"; return 1; fi
  chmod "$mode" "$tmp" && mv -f "$tmp" "$dst" || { rm -f "$tmp"; return 2; }
  return 0
}

# protect_setup — instala (idempotente) grupos, compuerta, sshd protegido,
# proxy.js con firma e inbounds nx-* de Xray. Avisa antes de cada corte.
protect_setup() {
  local ssh_port changed_ws=0 tmp="" p sshd rc=0 spec tag port path net proto status101=""
  command -v node >/dev/null 2>&1 || { CLIENT_ERR="Node.js no está instalado (lo usa el proxy WebSocket)"; return 1; }
  [[ -f /etc/xray/config.json ]] || { CLIENT_ERR="Xray no está instalado"; return 1; }
  getent group "$PROTECT_GATE_GROUP" >/dev/null 2>&1 || groupadd -r "$PROTECT_GATE_GROUP" || { CLIENT_ERR="no se pudo crear el grupo $PROTECT_GATE_GROUP"; return 1; }
  getent group "$PROTECT_GROUP" >/dev/null 2>&1 || groupadd -r "$PROTECT_GROUP" || { CLIENT_ERR="no se pudo crear el grupo $PROTECT_GROUP"; return 1; }
  install -d -m 750 -o root -g "$PROTECT_GATE_GROUP" "$PROTECT_DIR" 2>/dev/null || install -d -m 750 "$PROTECT_DIR"
  install -d -m 700 "$PROTECT_SAVED"
  [[ -f "$PROTECT_DB" ]] || : > "$PROTECT_DB"
  chown root:"$PROTECT_GATE_GROUP" "$PROTECT_DB" 2>/dev/null; chmod 640 "$PROTECT_DB"
  install -d -m 755 "$PROTECT_JS_DIR"

  # 1) Archivos JS (el proxy.js conserva el puerto SSH actual).
  ssh_port=$(protect_ssh_port)
  protect_write_auth_js | protect_install_file "$PROTECT_JS_DIR/nexora-auth.js" 644; rc=$?
  (( rc == 2 )) && { CLIENT_ERR="no se pudo escribir nexora-auth.js"; return 1; }
  (( rc == 0 )) && changed_ws=1
  # Se conserva el mensaje de status personalizado (opción «Cambiar
  # Mensaje de Status»): la línea 101 actual reemplaza a la de la plantilla.
  status101=$(grep -m1 "clientSocket.write('HTTP/1.1 101" "$PROTECT_JS_DIR/proxy.js" 2>/dev/null)
  protect_write_proxy_js | sed "s/__SSH_PORT__/$ssh_port/" \
    | L="$status101" awk 'index($0, "clientSocket.write(\047HTTP/1.1 101") && ENVIRON["L"] != "" { print ENVIRON["L"]; next } { print }' \
    | protect_install_file "$PROTECT_JS_DIR/proxy.js" 644; rc=$?
  (( rc == 2 )) && { CLIENT_ERR="no se pudo escribir proxy.js"; return 1; }
  (( rc == 0 )) && changed_ws=1
  protect_write_gate_js | protect_install_file "$PROTECT_JS_DIR/nexora-gate.js" 644 || true

  # 2) Unidades: compuerta, sshd protegido y grupo de lectura para ws-proxy.
  install -d -m 755 /etc/systemd/system/ws-proxy@.service.d
  printf '[Service]\nSupplementaryGroups=%s\n' "$PROTECT_GATE_GROUP" \
    | protect_install_file /etc/systemd/system/ws-proxy@.service.d/nexora-protect.conf 644 && changed_ws=1
  cat <<EOF_GATE_UNIT | protect_install_file /etc/systemd/system/nexora-gate.service 644 || true
[Unit]
Description=Nexora Tunnel: compuerta de cuentas protegidas (Xray)
After=network-online.target

[Service]
Type=simple
User=nobody
Group=nogroup
SupplementaryGroups=$PROTECT_GATE_GROUP
WorkingDirectory=$PROTECT_JS_DIR
ExecStart=/usr/bin/node $PROTECT_JS_DIR/nexora-gate.js
Restart=on-failure
RestartSec=2s
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=strict
ProtectHome=true
RestrictAddressFamilies=AF_INET AF_INET6
CapabilityBoundingSet=
SyslogIdentifier=nexora-gate

[Install]
WantedBy=multi-user.target
EOF_GATE_UNIT
  sshd=$(protect_sshd_bin)
  cat <<EOF_SSHD_CONF | protect_install_file "$PROTECT_SSHD_CONF" 600 || true
# Nexora Tunnel: sshd solo para cuentas protegidas. Solo escucha en
# local; se llega a él por el proxy WebSocket con firma válida.
ListenAddress 127.0.0.1:$PROTECT_SSHD_PORT
AddressFamily inet
HostKey /etc/ssh/ssh_host_rsa_key
HostKey /etc/ssh/ssh_host_ecdsa_key
HostKey /etc/ssh/ssh_host_ed25519_key
PidFile /run/nexora-sshd-protected.pid
AllowGroups $PROTECT_GROUP
PermitRootLogin no
PubkeyAuthentication no
PasswordAuthentication yes
KbdInteractiveAuthentication no
PermitEmptyPasswords no
UsePAM yes
X11Forwarding no
PrintMotd no
MaxStartups 10:30:60
LoginGraceTime 30
ClientAliveInterval 120
ClientAliveCountMax 3
UseDNS no
Banner /etc/nexora-tunnel-banner
LogLevel INFO
EOF_SSHD_CONF
  cat <<EOF_SSHD_UNIT | protect_install_file /etc/systemd/system/nexora-sshd-protected.service 644 || true
[Unit]
Description=Nexora Tunnel: SSH de cuentas protegidas (solo local)
After=network.target

[Service]
ExecStartPre=/usr/bin/install -d -m 755 /run/sshd
ExecStartPre=$sshd -t -f $PROTECT_SSHD_CONF
ExecStart=$sshd -D -f $PROTECT_SSHD_CONF
KillMode=process
Restart=on-failure
RestartSec=2s

[Install]
WantedBy=multi-user.target
EOF_SSHD_UNIT

  # 3) sshd principal: niega el grupo protegido (antes de cualquier Match).
  if ! grep -qx "DenyGroups $PROTECT_GROUP" /etc/ssh/sshd_config 2>/dev/null; then
    cp -p /etc/ssh/sshd_config /etc/ssh/sshd_config.bak-protect 2>/dev/null || { CLIENT_ERR="no se pudo respaldar sshd_config"; return 1; }
    sed -i "1i DenyGroups $PROTECT_GROUP" /etc/ssh/sshd_config
    if ! "$sshd" -t 2>/dev/null; then
      cp -p /etc/ssh/sshd_config.bak-protect /etc/ssh/sshd_config
      CLIENT_ERR="sshd rechazó DenyGroups; se restauró sshd_config"; return 1
    fi
    systemctl reload ssh 2>/dev/null || systemctl reload sshd 2>/dev/null || true
  fi

  systemctl daemon-reload 2>/dev/null || true
  systemctl enable nexora-gate nexora-sshd-protected >/dev/null 2>&1 || true
  systemctl restart nexora-gate nexora-sshd-protected 2>/dev/null || { CLIENT_ERR="no arrancó nexora-gate o nexora-sshd-protected (revisa journalctl)"; return 1; }
  if (( changed_ws )); then
    echo -e "${YELLOW}Se actualiza el proxy SSH-WebSocket: las sesiones SSH por WebSocket se cortan unos segundos.${NC}"
    for p in "${PROTECT_WS_PORTS[@]}"; do
      systemctl is-enabled --quiet "ws-proxy@$p" 2>/dev/null && systemctl restart "ws-proxy@$p" 2>/dev/null
    done
  fi

  # 4) Xray: inbounds nx-* y fallbacks /nx-* hacia la compuerta.
  if ! jq -e '[.inbounds[].tag] | index("nx-vless-ws")' /etc/xray/config.json >/dev/null 2>&1; then
    nexora_tunnel_lock_acquire /run/lock/xray-config.lock || { CLIENT_ERR="no se pudo bloquear la configuración de Xray"; return 1; }
    tmp=$(mktemp /etc/xray/.xray-protect.XXXXXX.json) || { nexora_tunnel_lock_release; CLIENT_ERR="no se pudo crear el temporal de Xray"; return 1; }
    local nx="[]" fb="[]"
    for spec in "${PROTECT_INBOUNDS[@]}"; do
      read -r tag port path net proto <<< "$spec"
      nx=$(jq -c --arg tag "$tag" --argjson port "$port" --arg path "$path" --arg net "$net" --arg proto "$proto" '. + [{
          tag: $tag, listen: "127.0.0.1", port: $port, protocol: $proto,
          settings: (if $proto == "trojan" then {clients: []} elif $proto == "vless" then {clients: [], decryption: "none"} else {clients: []} end),
          streamSettings: ({network: $net, security: "none", sockopt: {acceptProxyProtocol: true}}
            + (if $net == "ws" then {wsSettings: {path: $path}} else {httpupgradeSettings: {path: $path, host: ""}} end))
        }]' <<< "$nx")
      fb=$(jq -c --arg path "$path" --argjson gate "$PROTECT_GATE_PORT" '. + [{path: $path, dest: $gate, xver: 2}]' <<< "$fb")
    done
    if jq --argjson nx "$nx" --argjson fb "$fb" '
          .inbounds |= (map(if (.tag == "vless-tls-dispatcher" or .tag == "vless-plain-public") and .settings.fallbacks
                then .settings.fallbacks = ($fb + (.settings.fallbacks | map(select((.path // "") | startswith("/nx-") | not))))
                else . end) + $nx)' /etc/xray/config.json > "$tmp" 2>/dev/null \
        && atomic_install_json "$tmp" /etc/xray/config.json 1; then
      nexora_tunnel_lock_release
      echo -e "${YELLOW}Se agregan a Xray las entradas protegidas: Xray se reinicia una vez (las conexiones se cortan unos segundos).${NC}"
      xray_api_enable_config >/dev/null 2>&1 || true
      xray_service_restart
    else
      rm -f "$tmp"; nexora_tunnel_lock_release
      CLIENT_ERR="no se pudo agregar las entradas protegidas a Xray"; return 1
    fi
  fi
  return 0
}

# protect_read_key — lee la clave sin eco. ÚNICA lectura oculta del
# panel: lo pidió el dueño del producto, la clave nunca se muestra.
protect_read_key() {
  local k1="" k2=""
  IFS= read -rsp " Clave del producto (no se muestra): " k1; echo  # hmac-oculta
  IFS= read -rsp " Repítela: " k2; echo  # hmac-oculta
  if [[ "$k1" != "$k2" ]]; then echo -e "${RED}Error: las dos entradas no coinciden.${NC}"; return 1; fi
  if (( ${#k1} < 32 )) || [[ "$k1" =~ [[:space:]] ]]; then
    echo -e "${RED}Error: la clave debe tener al menos 32 caracteres y no llevar espacios.${NC}"; return 1
  fi
  PROTECT_NEW_KEY="$k1"
}

protect_set_key() {
  local tmp="" ans=""
  if protect_key_set; then
    echo -e "${YELLOW}Ya hay una clave (huella $(protect_fingerprint)). Si la cambias, la app debe llevar la nueva o las cuentas protegidas dejarán de conectar.${NC}"
    read -rp " ¿Reemplazarla? [s/N]: " ans
    [[ "$ans" =~ ^[SsYy]$ ]] || return 0
  fi
  PROTECT_NEW_KEY=""
  protect_read_key || return 1
  CLIENT_ERR=""
  protect_setup || { echo -e "${RED}Error: ${CLIENT_ERR}.${NC}"; PROTECT_NEW_KEY=""; return 1; }
  tmp=$(umask 077; mktemp "$PROTECT_DIR/.key.XXXXXX") || { PROTECT_NEW_KEY=""; return 1; }
  printf '%s' "$PROTECT_NEW_KEY" > "$tmp"
  PROTECT_NEW_KEY=""
  chown root:"$PROTECT_GATE_GROUP" "$tmp" 2>/dev/null; chmod 640 "$tmp"
  mv -f "$tmp" "$PROTECT_KEY"
  echo -e "${BLUE}✔ Clave guardada (no se mostrará). Huella: $(protect_fingerprint) — debe coincidir con la de la app.${NC}"
}

# protect_xray_saved_json <usuario> — entradas actuales fuera de nx-*.
protect_xray_saved_json() {
  jq -c --arg u "$1" '[.inbounds[] | select(.tag | startswith("nx-") | not) | . as $i
      | ((.settings.clients // [])[] | select(.email == $u) | {tag: $i.tag, key: "clients", client: .}),
        ((.settings.users // [])[] | select(.email == $u) | {tag: $i.tag, key: "users", client: .})]' /etc/xray/config.json 2>/dev/null
}

protect_xray_apply() { # protect_xray_apply <usuario> <etiquetas anteriores...>
  local u="$1"; shift
  if xray_live_remove "$u" "$@" && xray_live_add "$u"; then
    echo -e "${BLUE}✔ Aplicado en vivo: Xray no se reinició.${NC}"; return 0
  fi
  echo -e "${YELLOW}Aplicando con reinicio de Xray: las conexiones de Xray y de SSH por el 443 se cortan unos segundos.${NC}"
  xray_service_restart
}

protect_db_set() { # protect_db_set <tipo> <usuario> <credencial>
  local tmp=""
  tmp=$(mktemp "$PROTECT_DIR/.db.XXXXXX") || return 1
  awk -F'\t' -v k="$1" -v u="$2" '!($1 == k && $2 == u)' "$PROTECT_DB" > "$tmp" 2>/dev/null
  printf '%s\t%s\t%s\n' "$1" "$2" "$3" >> "$tmp"
  chown root:"$PROTECT_GATE_GROUP" "$tmp" 2>/dev/null; chmod 640 "$tmp"
  mv -f "$tmp" "$PROTECT_DB"
}
protect_db_forget() { # protect_db_forget <usuario> [tipos...] — sin tipos, todos
  local u="$1" tmp="" kinds=""
  shift
  kinds=" $* "
  [[ -f "$PROTECT_DB" ]] || return 0
  tmp=$(mktemp "$PROTECT_DIR/.db.XXXXXX") || return 1
  awk -F'\t' -v u="$u" -v k="$kinds" '!($2 == u && (k == "  " || index(k, " " $1 " ")))' "$PROTECT_DB" > "$tmp" 2>/dev/null
  chown root:"$PROTECT_GATE_GROUP" "$tmp" 2>/dev/null; chmod 640 "$tmp"
  mv -f "$tmp" "$PROTECT_DB"
  [[ "$kinds" == "  " || "$kinds" == *" vless "* ]] && rm -f "$PROTECT_SAVED/$u.json"
  return 0
}

# protect_account_apply <usuario> — protege SSH y Xray del usuario.
protect_account_apply() {
  local u="$1" saved="" tmp="" c="" any=0 kind="" tag="" field="" cred=""
  local -a old=()
  if protect_is_panel_ssh "$u"; then
    usermod -aG "$PROTECT_GROUP" "$u" 2>/dev/null || { CLIENT_ERR="no se pudo agregar $u al grupo $PROTECT_GROUP"; return 1; }
    protect_db_set ssh "$u" "$u" || return 1
    pkill -TERM -u "$u" 2>/dev/null || true
    any=1
  fi
  if jq -e --arg u "$u" '[.inbounds[] | ((.settings.clients // []) + (.settings.users // []))[] | select(.email == $u)] | length > 0' /etc/xray/config.json >/dev/null 2>&1; then
    nexora_tunnel_lock_acquire /run/lock/xray-config.lock || { CLIENT_ERR="no se pudo bloquear la configuración de Xray"; return 1; }
    mapfile -t old < <(xray_user_tags "$u" | grep -v '^nx-')
    saved=$(protect_xray_saved_json "$u")
    if [[ "$saved" != "[]" && -n "$saved" ]]; then
      (umask 077; printf '%s\n' "$saved" > "$PROTECT_SAVED/$u.json")
      tmp=$(mktemp /etc/xray/.xray-protect.XXXXXX.json) || { nexora_tunnel_lock_release; return 1; }
      if ! jq --arg u "$u" --argjson s "$saved" '
            def pick(t): ([$s[] | select(.tag == t) | .client] | first) // null;
            pick("vless-ws") as $vl | pick("vmess-ws") as $vm | pick("trojan-ws") as $tr
            | .inbounds |= map(
                if (.tag | startswith("nx-")) then
                  (.settings.clients = ((.settings.clients // []) | map(select(.email != $u)))
                    + (if .protocol == "vless" and $vl != null then [$vl | del(.flow)]
                       elif .protocol == "vmess" and $vm != null then [$vm]
                       elif .protocol == "trojan" and $tr != null then [$tr] else [] end))
                else
                  (if .settings.clients then .settings.clients |= map(select(.email != $u)) else . end
                   | if .settings.users then .settings.users |= map(select(.email != $u)) else . end)
                end)' /etc/xray/config.json > "$tmp" 2>/dev/null \
          || ! atomic_install_json "$tmp" /etc/xray/config.json 1; then
        rm -f "$tmp"; nexora_tunnel_lock_release
        CLIENT_ERR="no se pudo mover la cuenta Xray a las entradas protegidas"; return 1
      fi
      nexora_tunnel_lock_release
      for c in vless:vless-ws:id vmess:vmess-ws:id trojan:trojan-ws:password; do
        IFS=: read -r kind tag field <<< "$c"
        cred=$(jq -r --arg t "$tag" --arg f "$field" '[.[] | select(.tag == $t) | .client[$f]] | first // empty' <<< "$saved")
        [[ -n "$cred" ]] && protect_db_set "$kind" "$u" "$cred"
      done
      protect_xray_apply "$u" "${old[@]}"
      any=1
    else
      nexora_tunnel_lock_release
    fi
  fi
  (( any )) || { CLIENT_ERR="'$u' no tiene cuenta SSH ni Xray"; return 1; }
}

# protect_account_remove <usuario> — devuelve la cuenta a su estado normal.
protect_account_remove() {
  local u="$1" saved="" tmp=""
  local -a nxold=()
  if [[ " $(protect_kinds "$u") " == *" ssh "* ]]; then
    gpasswd -d "$u" "$PROTECT_GROUP" >/dev/null 2>&1 || true
  fi
  if [[ -s "$PROTECT_SAVED/$u.json" && -f /etc/xray/config.json ]]; then
    saved=$(cat "$PROTECT_SAVED/$u.json")
    nexora_tunnel_lock_acquire /run/lock/xray-config.lock || { CLIENT_ERR="no se pudo bloquear la configuración de Xray"; return 1; }
    mapfile -t nxold < <(xray_user_tags "$u" | grep '^nx-')
    tmp=$(mktemp /etc/xray/.xray-protect.XXXXXX.json) || { nexora_tunnel_lock_release; return 1; }
    if ! jq --arg u "$u" --argjson s "$saved" '.inbounds |= map(. as $i
          | if (.tag | startswith("nx-")) then .settings.clients |= map(select(.email != $u))
            else reduce ($s[] | select(.tag == $i.tag)) as $e (.;
              .settings[$e.key] = (((.settings[$e.key]) // []) | map(select(.email != $u))) + [$e.client])
            end)' /etc/xray/config.json > "$tmp" 2>/dev/null \
        || ! atomic_install_json "$tmp" /etc/xray/config.json 1; then
      rm -f "$tmp"; nexora_tunnel_lock_release
      CLIENT_ERR="no se pudo restaurar la cuenta Xray"; return 1
    fi
    nexora_tunnel_lock_release
    protect_xray_apply "$u" "${nxold[@]}"
  fi
  protect_db_forget "$u"
}

# protect_is_panel_ssh <usuario> — cuenta SSH creada por el panel
# (shell /bin/false); nunca root ni usuarios administrativos.
protect_is_panel_ssh() {
  [[ "$1" != root ]] || return 1
  [[ "$(getent passwd "$1" 2>/dev/null | cut -d: -f7)" == /bin/false ]]
}

# protect_links <usuario> — enlaces de las entradas protegidas.
protect_links() {
  local u="$1" cred="" vm=""
  if [[ -n "$(protect_cred "$u" ssh)" ]]; then
    printf 'SSH protegido (solo app Nexora)\tusuario %s · SSL %s:443 · WSS %s:443 · WS %s:80\n' "$u" "$DOMAIN" "$DOMAIN" "$DOMAIN"
  fi
  cred=$(protect_cred "$u" vless)
  if [[ -n "$cred" ]]; then
    printf 'VLESS WS TLS protegido (443)\tvless://%s@%s:443?type=ws&security=tls&encryption=none&path=%%2Fnx-vless&host=%s&sni=%s%s#%s-NX-VLESS-WS\n' "$cred" "$DOMAIN" "$DOMAIN" "$DOMAIN" "${INSECURE_PARAM:-}" "$u"
    printf 'VLESS HTTPUpgrade TLS protegido (443)\tvless://%s@%s:443?type=httpupgrade&security=tls&encryption=none&path=%%2Fnx-vless-hup&host=%s&sni=%s%s#%s-NX-VLESS-HUP\n' "$cred" "$DOMAIN" "$DOMAIN" "$DOMAIN" "${INSECURE_PARAM:-}" "$u"
  fi
  cred=$(protect_cred "$u" vmess)
  if [[ -n "$cred" ]]; then
    vm="{\"v\":\"2\",\"ps\":\"${u}-NX-VMESS-WS\",\"add\":\"${DOMAIN}\",\"port\":\"443\",\"id\":\"${cred}\",\"aid\":\"0\",\"net\":\"ws\",\"type\":\"none\",\"host\":\"${DOMAIN}\",\"path\":\"/nx-vmess\",\"tls\":\"tls\",\"sni\":\"${DOMAIN}\"}"
    printf 'VMess WS TLS protegido (443)\tvmess://%s\n' "$(printf '%s' "$vm" | base64 -w 0)"
  fi
  cred=$(protect_cred "$u" trojan)
  if [[ -n "$cred" ]]; then
    printf 'Trojan WS TLS protegido (443)\ttrojan://%s@%s:443?type=ws&security=tls&path=%%2Fnx-trojan&host=%s&sni=%s%s#%s-NX\n' "$cred" "$DOMAIN" "$DOMAIN" "$DOMAIN" "${INSECURE_PARAM:-}" "$u"
  fi
}

protect_list() {
  local u="" k=""
  if [[ ! -s "$PROTECT_DB" ]]; then echo "  No hay cuentas protegidas."; return; fi
  printf '  %s\n' "$(pad_right "CUENTA" 18)$(pad_right "PROTEGIDO EN" 26)SSH EN LÍNEA"
  while read -r u; do
    k=$(protect_kinds "$u" | sed -e 's/ssh/SSH/' -e 's/vless/VLESS/' -e 's/vmess/VMess/' -e 's/trojan/Trojan/' -e 's/ /, /g')
    if [[ " $(protect_kinds "$u") " == *" ssh "* ]]; then
      printf '  %s\n' "$(pad_right "$u" 18)$(pad_right "$k" 26)$(ssh_count_online "$u")"
    else
      printf '  %s\n' "$(pad_right "$u" 18)$(pad_right "$k" 26)-"
    fi
  done < <(awk -F'\t' '!s[$2]++ { print $2 }' "$PROTECT_DB")
}

protect_menu() {
  local opt="" u="" ans="" state=""
  while true; do
    clear
    draw_header
    menu_title "PROTECCIÓN DE CUENTAS (APP NEXORA)"
    if protect_key_set; then state="${BLUE}clave configurada${NC} · huella $(protect_fingerprint)"; else state="${YELLOW}sin clave: nada está protegido${NC}"; fi
    echo -e "  Estado: $state"
    echo -e "  Una cuenta protegida solo conecta desde la app Nexora Tunnel VPN."
    echo -e "  SSH: WebSocket (80/443) y SSL (443). Xray: WS y HTTPUpgrade."
    echo -e "  Reality, gRPC, XHTTP, Shadowsocks, SSH directo, Squid y SlowDNS"
    echo -e "  quedan cerrados para esas cuentas.\n"
    echo -e "  [${BLUE}01${NC}] Configurar la clave del producto (oculta)"
    echo -e "  [${BLUE}02${NC}] Proteger una cuenta"
    echo -e "  [${BLUE}03${NC}] Quitar la protección a una cuenta"
    echo -e "  [${BLUE}04${NC}] Ver cuentas protegidas y sus enlaces"
    echo -e "  [${BLUE}00${NC}] Atrás\n"
    read -rp "  Selecciona una opción: " opt
    case "$opt" in
      1|01) protect_set_key; pause_return ;;
      2|02)
        if ! protect_key_set; then echo -e "${RED}Primero configura la clave del producto (opción 01).${NC}"; pause_return; continue; fi
        read -rp " Cuenta a proteger: " u
        valid_username "$u" || { echo -e "${RED}Error: nombre inválido.${NC}"; pause_return; continue; }
        echo -e "${YELLOW}Las sesiones actuales de '$u' se cierran y solo podrá conectarse desde la app Nexora.${NC}"
        read -rp " ¿Continuar? [s/N]: " ans
        [[ "$ans" =~ ^[SsYy]$ ]] || continue
        CLIENT_ERR=""
        if protect_setup && protect_account_apply "$u"; then
          echo -e "${BLUE}✔ '$u' protegida. Enlaces para la app:${NC}"
          protect_links "$u" | while IFS=$'\t' read -r l v; do echo -e "  ${BOLD}$l${NC}\n  $v"; done
        else
          echo -e "${RED}Error: ${CLIENT_ERR:-no se pudo proteger la cuenta}.${NC}"
        fi
        pause_return ;;
      3|03)
        read -rp " Cuenta a desproteger: " u
        protect_is_protected "$u" || { echo -e "${RED}'$u' no está protegida.${NC}"; pause_return; continue; }
        CLIENT_ERR=""
        if protect_account_remove "$u"; then echo -e "${BLUE}✔ '$u' vuelve a funcionar con cualquier app.${NC}"
        else echo -e "${RED}Error: ${CLIENT_ERR}.${NC}"; fi
        pause_return ;;
      4|04)
        protect_list
        read -rp " Cuenta para ver enlaces (Enter para volver): " u
        [[ -n "$u" ]] && protect_is_protected "$u" && protect_links "$u" | while IFS=$'\t' read -r l v; do echo -e "  ${BOLD}$l${NC}\n  $v"; done
        pause_return ;;
      0|00) break ;;
      *) echo -e "${RED}Opción inválida.${NC}"; sleep 1 ;;
    esac
  done
}

advanced_menu() {
  while true; do
    clear
    echo -e "${RED}══════════════════════════════════════════════════════════════${NC}"
    echo -e "                     ${BOLD}CONFIGURACIÓN AVANZADA${NC}"
    echo -e "${RED}══════════════════════════════════════════════════════════════${NC}"
    echo -e "  [${BLUE}01${NC}] Ver JSON Crudo de Hysteria"
    echo -e "  [${BLUE}02${NC}] Ver Logs de Acciones de Servicios (Journalctl)"
    echo -e "  [${BLUE}03${NC}] Cambiar Dominio/IP del Servidor"
    echo -e "  [${BLUE}04${NC}] Cambiar Nameserver de SlowDNS (NS)"
    echo -e "  [${RED}05${NC}] Desinstalar Script Completo (Peligro)"
    echo -e "  [${BLUE}06${NC}] Cambiar Mensaje de Status (WS, HTML/Texto Libre)"
    echo -e "  [${BLUE}07${NC}] Editar Banner (SSH / Stunnel)"
    echo -e "  [${BLUE}08${NC}] SlipStream (Instalar / Cambiar Dominio)"
    echo -e "  [${BLUE}09${NC}] Reiniciar UDP Core (SlowDNS/Hysteria/Hysteria 2/TUIC/ZiVPN/UDP-Custom)"
    echo -e "  [${BLUE}00${NC}] Atrás\n"
    read -rp "  Selecciona una opción: " opt
    case "$opt" in
      1|01) clear; cat /etc/hysteria1/config.json 2>/dev/null || echo "No encontrado."; pause_return ;;
    2|02) 
        clear; echo -e "[1] SSH  [2] WS-Proxies  [3] Hysteria  [4] Stunnel  [5] SlowDNS  [6] Xray  [7] Slipstream  [8] dnsdist (Multiplexor)  [9] Dante SOCKS  [10] Hysteria 2  [11] MTProto  [12] NaïveProxy  [13] Snell  [14] Brook\n"
        read -rp "Selecciona log: " lopt
        case "$lopt" in
          1) journalctl -u ssh -n 50 --no-pager ;;
          2) journalctl -u ws-proxy@10080 -n 50 --no-pager ;;
          3) journalctl -u hysteria-server -n 50 --no-pager ;;
          4) journalctl -u stunnel4 -n 50 --no-pager ;;
          5) journalctl -u server-sldns -n 50 --no-pager ;;
          6) journalctl -u xray -n 50 --no-pager ;;
          7) journalctl -u slipstream -n 50 --no-pager ;;
          8) journalctl -u dnsdist -n 50 --no-pager ;;
          9) journalctl -u danted -n 50 --no-pager ;;
          10) journalctl -u hysteria2-server -n 50 --no-pager ;;
          11) journalctl -u mtproto -n 50 --no-pager ;;
          12) journalctl -u naiveproxy -n 50 --no-pager ;;
          13) journalctl -u snell-server -n 50 --no-pager ;;
          14) journalctl -u brook-server -n 50 --no-pager ;;
        *) echo -e "${RED}Opción inválida.${NC}"; sleep 1;; esac; pause_return ;;
      3|03) change_domain ;;
      4|04) change_slowdns ;;
      8|08) change_slipstream ;;
      6|06) change_status ;;
      7|07) change_banner ;;
      9|09) restart_service "server-sldns hysteria-server hysteria2-server tuic-server badvpn udp-custom zivpn" "UDP Core Services"; pause_return ;;
      5|05) remove_script ;;
      0|00) break ;;
    *) echo -e "${RED}Opción inválida.${NC}"; sleep 1;;
    esac
  done
}

remove_script() {
  local ans ans2 v_all v_default
  echo -e "${RED}ADVERTENCIA: Esto eliminará Nexora Tunnel, sus configuraciones y el framework modular.${NC}"
  read -rp "¿Desinstalar todo? [y/N]: " ans
  [[ "$ans" =~ ^[Yy]$ ]] || { echo "Desinstalación cancelada."; pause_return; return; }
  read -rp "Escribe DESINSTALAR para confirmar: " ans2
  [[ "$ans2" == "DESINSTALAR" ]] || { echo "Desinstalación cancelada."; pause_return; return; }
  v_all=0; v_default=0
  if [[ -f /etc/nexora-tunnel/deekayvpn/ipv6-state.env ]]; then
    v_all=$(grep -E '^all=' /etc/nexora-tunnel/deekayvpn/ipv6-state.env 2>/dev/null | cut -d= -f2 | tr -dc '01' || echo 0)
    v_default=$(grep -E '^default=' /etc/nexora-tunnel/deekayvpn/ipv6-state.env 2>/dev/null | cut -d= -f2 | tr -dc '01' || echo 0)
    [[ -z "$v_all" ]] && v_all=0
    [[ -z "$v_default" ]] && v_default=0
  fi
  systemctl disable --now nexora-tunnel-license-renew.timer nexora-tunnel-license-renew.service 2>/dev/null || true
  systemctl disable --now nexora-tunnel-ssh-limit.timer nexora-tunnel-ssh-limit.service 2>/dev/null || true
  systemctl disable --now nexora-gate nexora-sshd-protected nexora-hy2-hop 2>/dev/null || true
  sed -i "/^DenyGroups $PROTECT_GROUP\$/d" /etc/ssh/sshd_config 2>/dev/null || true
  systemctl stop "ws-proxy@*" server-sldns badvpn hysteria-server hysteria2-server tuic-server sslh stunnel4 squid nginx xray slipstream danted dnsdist zivpn.service slowdns mtproto naiveproxy snell-server brook-server 2>/dev/null || true
  systemctl disable "ws-proxy@*" ws-proxy@.service server-sldns badvpn hysteria-server hysteria2-server tuic-server xray slipstream danted dnsdist zivpn.service slowdns mtproto naiveproxy snell-server brook-server 2>/dev/null || true
  systemctl daemon-reload 2>/dev/null || true
  rm -rf /etc/nexora-tunnel/deekayvpn /etc/slowdns /etc/socksproxy /etc/xray /etc/hysteria /etc/hysteria1 /etc/hysteria2 /etc/tuic /usr/local/bin/hysteria2 /usr/local/bin/tuic-exp /usr/local/libexec/hysteria2-auth /usr/local/libexec/tuic-sync-config /etc/cron.d/tuic-expiry /etc/dnsdist /etc/danted.conf /opt/slipstream-rust /etc/mtproto /etc/naiveproxy /etc/snell /etc/brook /usr/local/bin/mtg /usr/local/bin/caddy-naive /usr/local/bin/snell-server /usr/local/bin/brook /usr/local/libexec/mtproto-start /usr/local/libexec/brook-start /usr/local/libexec/nexora-xray-api-guard /etc/systemd/system/xray.service.d/nexora-api-guard.conf /etc/systemd/system/nexora-gate.service /etc/systemd/system/nexora-hy2-hop.service /usr/local/libexec/nexora-hy2-hop /etc/systemd/system/nexora-sshd-protected.service /etc/systemd/system/ws-proxy@.service.d/nexora-protect.conf /etc/ssh/sshd_config_nexora_protected /etc/nexora-tunnel/protect /var/lib/caddy-naive /var/www/naiveproxy /usr/local/bin/menu /usr/bin/menu /usr/bin/Menu
  rm -rf /opt/nexora-tunnel /etc/nexora-tunnel /var/lib/nexora-tunnel /var/backups/nexora-tunnel
  rm -f /usr/local/bin/nexora-tunnel* 2>/dev/null || true
  echo "$v_all" > /proc/sys/net/ipv6/conf/all/disable_ipv6 2>/dev/null || true
  echo "$v_default" > /proc/sys/net/ipv6/conf/default/disable_ipv6 2>/dev/null || true
  sysctl -w net.ipv6.conf.all.disable_ipv6="$v_all" net.ipv6.conf.default.disable_ipv6="$v_default" 2>/dev/null || true
  sed -i '/disable_ipv6/d' /etc/nexora-tunnel-startup 2>/dev/null || true
  rm -f /etc/sysctl.d/99-disable-ipv6.conf 2>/dev/null || true
  echo -e "${BLUE}Eliminación completa.${NC}"
  echo "Se eliminaron: servicios heredados, framework modular (/opt/nexora-tunnel, /etc/nexora-tunnel), temporizadores de licencia/límite SSH y el menú."
  echo "IPv6 restaurado a su estado previo a la instalación (all=$v_all, default=$v_default)."
  pause_return
}

# --- CLIENTES (modelo único) — Nexora Tunnel ---
# Un cliente es un mismo nombre de usuario presente en uno o más
# protocolos. Las bases de cada protocolo siguen siendo la fuente de
# verdad (secretos y expiración), así que las cuentas creadas desde
# "Cuentas por protocolo" aparecen también aquí. El registro de clientes
# guarda solo lo que esas bases no tienen:
#   <nombre> <contraseña SSH o -> <token de suscripción o ->
# (modo 600). Las operaciones conjuntas (crear, renovar, eliminar,
# exportar) cubren SSH, Xray (VLESS + VMess + Trojan), Hysteria 2 y TUIC:
# los protocolos que importa la app Nexora Tunnel VPN. Los demás se
# gestionan en "Cuentas por protocolo".
CLIENTS_DB="${CLIENTS_DB:-/etc/nexora-tunnel/clients.db}"
CLIENT_SUB_DIR="${CLIENT_SUB_DIR:-/home/vps/public_html/sub}"
CLIENT_SUB_PORT="${CLIENT_SUB_PORT:-85}"
CLIENT_NGINX_CONF="${CLIENT_NGINX_CONF:-/etc/nginx/conf.d/vps.conf}"
CLIENT_XRAY_DBS=(vless vmess trojan reality shadowsocks shadowsocks-legacy)
CLIENT_PROTOS=(ssh xray hysteria2 tuic)
CLIENT_XRAY_VLESS_TAGS='["vless-tls-dispatcher","vless-tcp-http","vless-plain-public","vless-ws","vless-xhttp","vless-httpupgrade","vless-grpc"]'
CLIENT_XRAY_VMESS_TAGS='["vmess-tcp-http","vmess-ws","vmess-xhttp","vmess-httpupgrade","vmess-grpc"]'
CLIENT_XRAY_TROJAN_TAGS='["trojan-ws"]'
CLIENT_ERR=""

client_label() {
  case "$1" in
    ssh) echo "SSH" ;; xray) echo "Xray" ;; hysteria2) echo "Hysteria 2" ;; tuic) echo "TUIC" ;; *) echo "$1" ;;
  esac
}
client_desc() {
  case "$1" in
    ssh) echo "WS, SSL, SlowDNS, BadVPN" ;;
    xray) echo "VLESS, VMess y Trojan" ;;
    hysteria2) echo "UDP 36713" ;;
    tuic) echo "UDP 443" ;;
  esac
}

# --- Registro de clientes ---
client_db_field() { # client_db_field <nombre> <2|3> — vacío si no hay valor
  [[ -f "$CLIENTS_DB" ]] || return 0
  awk -v u="$1" -v f="$2" '$1 == u { if ($f != "-") print $f; exit }' "$CLIENTS_DB" 2>/dev/null
}
_client_db_write() { # _client_db_write <nombre> [<pass> <token>] — sin args extra: elimina
  local name="$1" tmp=""
  mkdir -p "$(dirname "$CLIENTS_DB")" 2>/dev/null || return 1
  tmp=$(mktemp "${CLIENTS_DB}.XXXXXX") || return 1
  {
    [[ -f "$CLIENTS_DB" ]] && awk -v u="$name" '$1 != u' "$CLIENTS_DB"
    (( $# == 3 )) && printf '%s %s %s\n' "$name" "${2:--}" "${3:--}"
  } > "$tmp" 2>/dev/null
  awk 'NF && NF != 3 { exit 1 }' "$tmp" || { rm -f "$tmp"; return 1; }
  atomic_replace_file "$tmp" "$CLIENTS_DB"
}
client_db_put() { _client_db_write "$1" "${2:--}" "${3:--}"; }
client_db_remove() { [[ -f "$CLIENTS_DB" ]] || return 0; _client_db_write "$1"; }

# --- Presencia y expiración por protocolo ---
client_proto_available() {
  case "$1" in
    ssh) return 0 ;;
    xray) [[ -x /usr/local/bin/xray && -f /etc/xray/config.json ]] && command -v jq >/dev/null 2>&1 ;;
    hysteria2|tuic) proto_is_installed "$1" ;;
    *) return 1 ;;
  esac
}
_client_db_exp() { # _client_db_exp <db> <usuario> <columna>
  [[ -f "$1" ]] || return 0
  awk -v u="$2" -v c="$3" '$1 == u { print $c; exit }' "$1" 2>/dev/null
}
client_proto_exp() { # client_proto_exp <protocolo> <usuario> — YYYY-MM-DD, "nunca" o vacío
  local p="" e="" raw=""
  case "$1" in
    ssh)
      grep -qxF -- "$2" "$SSH_REGISTRY" 2>/dev/null || return 0
      id "$2" >/dev/null 2>&1 || return 0
      raw=$(LC_ALL=C chage -l "$2" 2>/dev/null | awk -F': ' '/Account expires/ { print $2 }')
      if [[ -z "$raw" || "$raw" == never ]]; then echo nunca; else date -d "$raw" +%Y-%m-%d 2>/dev/null; fi
      ;;
    xray)
      for p in "${CLIENT_XRAY_DBS[@]}"; do
        e=$(_client_db_exp "/etc/xray/$p.txt" "$2" 3)
        [[ -n "$e" ]] && { echo "$e"; return 0; }
      done
      ;;
    hysteria2) _client_db_exp "$HYST2_USER_DB" "$2" 3 ;;
    tuic) _client_db_exp "$TUIC_USER_DB" "$2" 4 ;;
  esac
}
client_all_names() {
  local p
  {
    [[ -f "$SSH_REGISTRY" ]] && cat "$SSH_REGISTRY"
    for p in "${CLIENT_XRAY_DBS[@]}"; do [[ -f "/etc/xray/$p.txt" ]] && awk '{ print $1 }' "/etc/xray/$p.txt"; done
    [[ -f "$HYST2_USER_DB" ]] && awk '{ print $1 }' "$HYST2_USER_DB"
    [[ -f "$TUIC_USER_DB" ]] && awk '{ print $1 }' "$TUIC_USER_DB"
  } 2>/dev/null | awk 'NF' | sort -u
}
# client_state <nombre> — fija CLIENT_PROTOS_OF (protocolos presentes),
# CLIENT_EXP_MIN y CLIENT_EXP_MAX (fechas; "nunca" no cuenta) y
# CLIENT_EXP_MIXED=1 si las fechas difieren entre protocolos.
client_state() {
  local p e
  CLIENT_PROTOS_OF=(); CLIENT_EXP_MIN=""; CLIENT_EXP_MAX=""; CLIENT_EXP_MIXED=0
  for p in "${CLIENT_PROTOS[@]}"; do
    e=$(client_proto_exp "$p" "$1")
    [[ -z "$e" ]] && continue
    CLIENT_PROTOS_OF+=("$p")
    [[ "$e" == nunca ]] && continue
    [[ -z "$CLIENT_EXP_MIN" || "$e" < "$CLIENT_EXP_MIN" ]] && CLIENT_EXP_MIN="$e"
    [[ -z "$CLIENT_EXP_MAX" || "$e" > "$CLIENT_EXP_MAX" ]] && CLIENT_EXP_MAX="$e"
  done
  [[ -n "$CLIENT_EXP_MIN" && "$CLIENT_EXP_MIN" != "$CLIENT_EXP_MAX" ]] && CLIENT_EXP_MIXED=1
  return 0
}
# client_limit_text <nombre> — límite de conexiones (el primero
# registrado: SSH, Xray, Hysteria 2, TUIC; el alta conjunta los iguala).
client_limit_text() {
  local v=""
  v=$(ssh_limit_get "$1")
  [[ -z "$v" ]] && v=$(proto_limit_get "$XRAY_LIMIT_TSV" "$1")
  [[ -z "$v" ]] && v=$(proto_limit_get "$HYST2_LIMIT_TSV" "$1")
  [[ -z "$v" ]] && v=$(proto_limit_get "$TUIC_LIMIT_TSV" "$1")
  if [[ -z "$v" || "$v" == 0 ]]; then echo "sin límite"; else echo "$v conexiones"; fi
}
client_exists() { client_state "$1"; (( ${#CLIENT_PROTOS_OF[@]} > 0 )); }
client_has() { [[ -n "$(client_proto_exp "$1" "$2")" ]]; }
client_exp_status() { # client_exp_status <fecha> — texto con color
  local e="$1" today soon
  today=$(date +%Y-%m-%d); soon=$(date -d '+7 days' +%Y-%m-%d)
  if [[ -z "$e" ]]; then echo -e "${BLUE}sin vencimiento${NC}"
  elif [[ "$e" < "$today" ]]; then echo -e "${RED}vencido${NC}"
  elif [[ "$e" < "$soon" || "$e" == "$soon" ]]; then echo -e "${YELLOW}vence pronto${NC}"
  else echo -e "${BLUE}activo${NC}"; fi
}

# --- Operaciones por protocolo (sin interacción) ---
# Devuelven 0/1 y dejan el motivo del fallo en CLIENT_ERR. Cada una toma
# y libera su propio bloqueo; nunca se anidan.
_client_add_ssh() { # nombre contraseña exp límite
  local err=""
  err=$(useradd -s /bin/false -M -e "$3" "$1" 2>&1 1>/dev/null) || { CLIENT_ERR="useradd: $err"; return 1; }
  err=$(printf '%s:%s\n' "$1" "$2" | chpasswd 2>&1 1>/dev/null) || {
    userdel "$1" 2>/dev/null || true
    CLIENT_ERR="chpasswd: $err"; return 1
  }
  ssh_registry_add "$1"
  ssh_limit_set "$1" "$4"
}
_client_add_xray() { # nombre uuid contraseña-trojan exp límite
  local u="$1" uuid="$2" pass="$3" exp="$4" tmp="" rc=1
  nexora_tunnel_lock_acquire /run/lock/xray-config.lock || { CLIENT_ERR="la configuración de Xray está bloqueada por otro proceso"; return 1; }
  if tmp=$(mktemp /etc/xray/.xray-add.XXXXXX.json); then
    if jq --arg uuid "$uuid" --arg pass "$pass" --arg user "$u" \
        --argjson vtags "$CLIENT_XRAY_VLESS_TAGS" --argjson mtags "$CLIENT_XRAY_VMESS_TAGS" --argjson ttags "$CLIENT_XRAY_TROJAN_TAGS" \
        '(.inbounds[] | select(.tag as $t | $vtags | index($t)) | .settings.clients) += [{"id": $uuid, "email": $user}]
         | (.inbounds[] | select(.tag as $t | $mtags | index($t)) | .settings.clients) += [{"id": $uuid, "alterId": 0, "email": $user}]
         | (.inbounds[] | select(.tag as $t | $ttags | index($t)) | .settings.clients) += [{"password": $pass, "email": $user}]' \
        /etc/xray/config.json > "$tmp" 2>/dev/null && atomic_install_json "$tmp" /etc/xray/config.json 1; then
      if atomic_append_db /etc/xray/vless.txt "$u $uuid $exp" && atomic_append_db /etc/xray/vmess.txt "$u $uuid $exp" \
          && atomic_append_db /etc/xray/trojan.txt "$u $pass $exp"; then
        xray_limit_set "$u" "$5"
        rc=0
      else
        atomic_remove_db_user /etc/xray/vless.txt "$u" 2>/dev/null || true
        atomic_remove_db_user /etc/xray/vmess.txt "$u" 2>/dev/null || true
        atomic_remove_db_user /etc/xray/trojan.txt "$u" 2>/dev/null || true
        cp -p /etc/xray/config.json.backup /etc/xray/config.json 2>/dev/null || true
        CLIENT_ERR="no se pudieron escribir los registros de Xray; se restauró la configuración"
      fi
    else
      rm -f "$tmp"
      CLIENT_ERR="Xray rechazó la configuración nueva; se conserva la anterior"
    fi
  else
    CLIENT_ERR="no se pudo crear el archivo temporal de Xray"
  fi
  nexora_tunnel_lock_release
  (( rc == 0 )) && { xray_apply_user_change add "$u" >/dev/null || true; }
  return "$rc"
}
_client_add_hysteria2() { # nombre token exp límite
  local rc=1
  nexora_tunnel_lock_acquire /run/lock/hysteria2-config.lock || { CLIENT_ERR="la base de Hysteria 2 está bloqueada por otro proceso"; return 1; }
  if atomic_append_db "$HYST2_USER_DB" "$1 $2 $3"; then
    hysteria2_limit_set "$1" "$4"; rc=0
  else
    CLIENT_ERR="no se pudo escribir la base de Hysteria 2"
  fi
  nexora_tunnel_lock_release
  return "$rc"
}
_client_tuic_drop() { # _client_tuic_drop <usuario> — quita sus líneas de la base TUIC
  local tmp=""
  tmp=$(mktemp "${TUIC_USER_DB}.XXXXXX.txt") || return 1
  awk -v u="$1" '$1 != u' "$TUIC_USER_DB" > "$tmp" 2>/dev/null || { rm -f "$tmp"; return 1; }
  tuic_atomic_install_db "$tmp" "$TUIC_USER_DB"
}
_client_add_tuic() { # nombre uuid contraseña exp límite
  local rc=1
  nexora_tunnel_lock_acquire /run/lock/tuic-config.lock || { CLIENT_ERR="la base de TUIC está bloqueada por otro proceso"; return 1; }
  if tuic_atomic_append_db "$TUIC_USER_DB" "$1 $2 $3 $4"; then
    tuic_limit_set "$1" "$5"
    if tuic_sync_or_rollback; then
      rc=0
    else
      _client_tuic_drop "$1" 2>/dev/null || true
      tuic_limit_del "$1"
      tuic_sync_or_rollback 2>/dev/null || true
      CLIENT_ERR="no se pudo regenerar la configuración de TUIC; la cuenta no se guardó"
    fi
  else
    CLIENT_ERR="no se pudo escribir la base de TUIC"
  fi
  nexora_tunnel_lock_release
  (( rc == 0 )) && { systemctl restart tuic-server 2>/dev/null || echo -e "${YELLOW}Advertencia: tuic-server no se reinició; la cuenta quedó guardada.${NC}"; }
  return "$rc"
}

_client_del_ssh() {
  is_protected_user "$1" && { CLIENT_ERR="'$1' es una cuenta del sistema"; return 1; }
  pkill -u "$1" 2>/dev/null || true
  if userdel -r -f "$1" 2>/dev/null || userdel -f "$1" 2>/dev/null; then
    ssh_registry_del "$1"; ssh_limit_del "$1"; protect_db_forget "$1" ssh; return 0
  fi
  CLIENT_ERR="userdel falló"; return 1
}
_client_del_xray() {
  local u="$1" tmp="" p changed=0 rc=0
  local -a tags=()
  nexora_tunnel_lock_acquire /run/lock/xray-config.lock || { CLIENT_ERR="la configuración de Xray está bloqueada por otro proceso"; return 1; }
  mapfile -t tags < <(xray_user_tags "$u")
  if [[ -f /etc/xray/config.json ]] && grep -qF "\"email\": \"$u\"" /etc/xray/config.json 2>/dev/null; then
    if tmp=$(mktemp /etc/xray/.xray-del.XXXXXX.json) \
        && jq --arg u "$u" '.inbounds |= map(if .settings.clients then .settings.clients |= map(select(.email != $u)) else . end | if .settings.users then .settings.users |= map(select(.email != $u)) else . end)' /etc/xray/config.json > "$tmp" 2>/dev/null \
        && atomic_install_json "$tmp" /etc/xray/config.json 1; then
      changed=1
    else
      [[ -n "$tmp" ]] && rm -f "$tmp"
      CLIENT_ERR="no se pudo actualizar /etc/xray/config.json; se conserva la anterior"
      rc=1
    fi
  fi
  if (( rc == 0 )); then
    protect_db_forget "$u" vless vmess trojan
    for p in "${CLIENT_XRAY_DBS[@]}"; do
      [[ -f "/etc/xray/$p.txt" ]] && { atomic_remove_db_user "/etc/xray/$p.txt" "$u" || { CLIENT_ERR="no se pudo actualizar /etc/xray/$p.txt"; rc=1; }; }
    done
    xray_limit_del "$u"
  fi
  nexora_tunnel_lock_release
  (( changed == 1 )) && { xray_apply_user_change del "$u" "${tags[@]}" >/dev/null || true; }
  return "$rc"
}
_client_del_hysteria2() {
  local rc=1
  nexora_tunnel_lock_acquire /run/lock/hysteria2-config.lock || { CLIENT_ERR="la base de Hysteria 2 está bloqueada por otro proceso"; return 1; }
  if atomic_remove_db_user "$HYST2_USER_DB" "$1"; then hysteria2_limit_del "$1"; rc=0; else CLIENT_ERR="no se pudo actualizar la base de Hysteria 2"; fi
  nexora_tunnel_lock_release
  return "$rc"
}
_client_del_tuic() {
  local rc=1 saved=""
  nexora_tunnel_lock_acquire /run/lock/tuic-config.lock || { CLIENT_ERR="la base de TUIC está bloqueada por otro proceso"; return 1; }
  saved=$(awk -v u="$1" '$1 == u' "$TUIC_USER_DB" 2>/dev/null)
  if _client_tuic_drop "$1"; then
    if tuic_sync_or_rollback; then
      tuic_limit_del "$1"; rc=0
    else
      [[ -n "$saved" ]] && tuic_atomic_append_db "$TUIC_USER_DB" "$saved" 2>/dev/null
      CLIENT_ERR="no se pudo regenerar la configuración de TUIC; la cuenta quedó restaurada"
    fi
  else
    CLIENT_ERR="no se pudo actualizar la base de TUIC"
  fi
  nexora_tunnel_lock_release
  (( rc == 0 )) && { systemctl restart tuic-server 2>/dev/null || true; }
  return "$rc"
}

_client_renew_ssh() { # nombre nueva-exp
  is_protected_user "$1" && { CLIENT_ERR="'$1' es una cuenta del sistema"; return 1; }
  chage -E "$2" "$1" 2>/dev/null || { CLIENT_ERR="chage falló"; return 1; }
}
_client_renew_xray() {
  local p rc=0
  nexora_tunnel_lock_acquire /run/lock/xray-config.lock || { CLIENT_ERR="la configuración de Xray está bloqueada por otro proceso"; return 1; }
  for p in "${CLIENT_XRAY_DBS[@]}"; do
    [[ -n "$(_client_db_exp "/etc/xray/$p.txt" "$1" 3)" ]] || continue
    atomic_update_db_user_expiry "/etc/xray/$p.txt" "$1" "$2" || { CLIENT_ERR="no se pudo actualizar /etc/xray/$p.txt"; rc=1; }
  done
  nexora_tunnel_lock_release
  return "$rc"
}
_client_renew_hysteria2() {
  local rc=1
  nexora_tunnel_lock_acquire /run/lock/hysteria2-config.lock || { CLIENT_ERR="la base de Hysteria 2 está bloqueada por otro proceso"; return 1; }
  atomic_update_db_user_expiry "$HYST2_USER_DB" "$1" "$2" && rc=0 || CLIENT_ERR="no se pudo actualizar la base de Hysteria 2"
  nexora_tunnel_lock_release
  return "$rc"
}
_client_renew_tuic() {
  local rc=1 tmp=""
  nexora_tunnel_lock_acquire /run/lock/tuic-config.lock || { CLIENT_ERR="la base de TUIC está bloqueada por otro proceso"; return 1; }
  if tmp=$(mktemp "${TUIC_USER_DB}.XXXXXX.txt") \
      && awk -v u="$1" -v e="$2" '$1 == u { $4 = e } 1' "$TUIC_USER_DB" > "$tmp" 2>/dev/null \
      && tuic_atomic_install_db "$tmp" "$TUIC_USER_DB"; then
    # Una cuenta vencida pudo quedar fuera de la configuración: se
    # regenera para que la renovación surta efecto sin esperar al cron.
    tuic_sync_or_rollback 2>/dev/null && systemctl restart tuic-server 2>/dev/null
    rc=0
  else
    [[ -n "$tmp" ]] && rm -f "$tmp"
    CLIENT_ERR="no se pudo actualizar la base de TUIC"
  fi
  nexora_tunnel_lock_release
  return "$rc"
}

# --- Enlaces y exportación ---
# client_links <nombre> — "Etiqueta<TAB>URL" por cada enlace importable.
# SSH no tiene un formato de enlace estándar: va en la ficha, no aquí.
client_links() {
  local u="$1" uuid="" tok="" pass=""
  if [[ -n "$(protect_kinds "$u")" ]]; then
    # Cuenta protegida: solo sirven las entradas nx-* con la app Nexora.
    protect_links "$u"
  else
  if [[ -n "$(_client_db_exp /etc/xray/vless.txt "$u" 3)" ]]; then
    uuid=$(awk -v u="$u" '$1 == u { print $2; exit }' /etc/xray/vless.txt)
    printf 'VLESS WS TLS (443)\t%s\n' "$(xray_link_combo "$u" vless-ws-tls 2>/dev/null)"
    printf 'VLESS XHTTP TLS (443)\t%s\n' "$(xray_link_combo "$u" vless-xhttp 2>/dev/null)"
    printf 'VLESS gRPC TLS (443)\t%s\n' "$(xray_link_combo "$u" vless-grpc 2>/dev/null)"
    printf 'VLESS WS sin TLS (80)\tvless://%s@%s:80?type=ws&security=none&encryption=none&path=%%2Fvless&host=%s#%s-VLESS-WS-80\n' "$uuid" "$DOMAIN" "$DOMAIN" "$u"
  fi
  [[ -n "$(_client_db_exp /etc/xray/vmess.txt "$u" 3)" ]] \
    && printf 'VMess WS TLS (443)\t%s\n' "$(xray_link_combo "$u" vmess-ws-tls 2>/dev/null)"
  [[ -n "$(_client_db_exp /etc/xray/trojan.txt "$u" 3)" ]] \
    && printf 'Trojan WS TLS (443)\t%s\n' "$(xray_link_combo "$u" trojan-ws-tls 2>/dev/null)"
  if [[ -n "$(_client_db_exp /etc/xray/reality.txt "$u" 3)" ]]; then
    uuid=$(awk -v u="$u" '$1 == u { print $2; exit }' /etc/xray/reality.txt)
    pass=$(xray_reality_link "$uuid" "$u" 2>/dev/null) && printf 'VLESS Reality (8443)\t%s\n' "$pass"
    pass=$(xray_reality_xhttp_link "$uuid" "$u" 2>/dev/null) && printf 'VLESS XHTTP Reality (%s)\t%s\n' "$XRAY_XHTTP_REALITY_PORT" "$pass"
  fi
  fi
  if [[ -n "$(_client_db_exp "$HYST2_USER_DB" "$u" 3)" && -f "$HYST2_CONFIG" ]]; then
    tok=$(awk -v u="$u" '$1 == u { print $2; exit }' "$HYST2_USER_DB")
    printf 'Hysteria 2 (UDP %s)\t%s\n' "$HYST2_PORT" "$(print_hysteria2_link "$u" "$tok" 2>/dev/null)"
  fi
  if [[ -n "$(_client_db_exp "$TUIC_USER_DB" "$u" 4)" ]]; then
    read -r _ uuid pass _ < <(awk -v u="$u" '$1 == u { print; exit }' "$TUIC_USER_DB")
    printf 'TUIC (UDP %s)\t%s\n' "$TUIC_PORT" "$(print_tuic_link "$u" "$uuid" "$pass")"
  fi
}

client_show_qr() { # client_show_qr <texto>
  local ans=""
  if ! command -v qrencode >/dev/null 2>&1; then
    read -rp "  qrencode no está instalado. ¿Instalarlo ahora? [S/n]: " ans
    [[ "$ans" =~ ^[Nn]$ ]] && return 1
    apt-get install -y qrencode >/dev/null 2>&1 || { echo -e "${RED}Error: no se pudo instalar qrencode.${NC}"; return 1; }
  fi
  echo
  qrencode -t ANSIUTF8 -m 1 -- "$1" 2>/dev/null || { echo -e "${RED}Error: el texto es demasiado largo para un QR.${NC}"; return 1; }
}

# --- Enlaces compartibles: suscripción y descarga de .ovpn ---
# Ambos se sirven con un token de 128 bits en la consulta:
#   /sub?t=<token>   suscripción (base64)       archivo sub/<token>
#   /dl?t=<token>    perfil OpenVPN (.ovpn)     archivo dl/<token>.ovpn
# nginx (vps.conf, puerto 85) solo acepta tokens de 32 hexadecimales y
# no lista los directorios (711). Con certificado Let's Encrypt, Xray
# reenvía /sub y /dl del 443 a nginx (fallbacks por ruta exacta), así
# que las URL van por HTTPS; con autofirmado se usa http://<dominio>:85
# porque las apps rechazarían el certificado.
SHARE_NGINX_SNIPPET='location = /sub { if ($arg_t !~ "^[0-9a-f]{32}$") { return 404; } default_type text/plain; add_header Cache-Control "no-store"; try_files /sub/$arg_t =404; } location = /dl { if ($arg_t !~ "^[0-9a-f]{32}$") { return 404; } default_type application/x-openvpn-profile; add_header Cache-Control "no-store"; add_header Content-Disposition "attachment; filename=nexora-tunnel.ovpn"; try_files /dl/$arg_t.ovpn =404; } location ^~ /sub/ { return 404; } location ^~ /dl/ { return 404; }'
SHARE_DL_DIR="${SHARE_DL_DIR:-/home/vps/public_html/dl}"
SHARE_DL_TTL_MIN="${SHARE_DL_TTL_MIN:-1440}"

share_new_token() { openssl rand -hex 16 2>/dev/null || head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n'; }
share_https_ready() {
  grep -q letsencrypt /etc/xray/cert_type 2>/dev/null || return 1
  jq -e '[.inbounds[] | select(.tag == "vless-tls-dispatcher") | .settings.fallbacks[]? | select(.path == "/sub" or .path == "/dl")] | length == 2' /etc/xray/config.json >/dev/null 2>&1
}
share_base_url() {
  if share_https_ready; then printf 'https://%s' "$DOMAIN"; else printf 'http://%s:%s' "$DOMAIN" "$CLIENT_SUB_PORT"; fi
}
client_sub_url() { printf '%s/sub?t=%s' "$(share_base_url)" "$1"; }
share_dl_url() { printf '%s/dl?t=%s' "$(share_base_url)" "$1"; }

# share_ensure_nginx — agrega a vps.conf las ubicaciones /sub y /dl
# (reemplaza la /sub/ por prefijo de versiones anteriores). Valida con
# nginx -t y restaura la copia si falla.
share_ensure_nginx() {
  local conf="$CLIENT_NGINX_CONF" tmp=""
  [[ -f "$conf" ]] || { CLIENT_ERR="no existe $conf (nginx del panel)"; return 1; }
  grep -qF 'location = /dl {' "$conf" && return 0
  tmp=$(mktemp "${conf}.XXXXXX") || { CLIENT_ERR="no se pudo crear el archivo temporal de nginx"; return 1; }
  awk -v snip="$SHARE_NGINX_SNIPPET" '{
      gsub(/ location \^~ \/sub\/ \{ autoindex off; default_type text\/plain; add_header Cache-Control "no-store"; \}/, "")
      a[NR] = $0
    }
    END {
      for (i = NR; i > 0; i--) if (a[i] ~ /}[[:space:]]*$/) { last = i; break }
      for (i = 1; i <= NR; i++) {
        if (i == last) { l = a[i]; sub(/}[[:space:]]*$/, "", l); print l " " snip " }" }
        else print a[i]
      }
    }' "$conf" > "$tmp" 2>/dev/null || { rm -f "$tmp"; CLIENT_ERR="no se pudo preparar vps.conf"; return 1; }
  cp -p "$conf" "${conf}.bak-share" 2>/dev/null || { rm -f "$tmp"; CLIENT_ERR="no se pudo respaldar $conf"; return 1; }
  mv -f "$tmp" "$conf" && chmod 644 "$conf"
  if ! nginx -t >/dev/null 2>&1; then
    cp -p "${conf}.bak-share" "$conf" 2>/dev/null || true
    CLIENT_ERR="nginx rechazó las ubicaciones /sub y /dl; se restauró la configuración"
    return 1
  fi
  systemctl reload nginx 2>/dev/null || systemctl restart nginx 2>/dev/null || true
}
# share_enable_https — con Let's Encrypt, agrega a Xray los fallbacks
# /sub y /dl hacia nginx (requiere reiniciar Xray una vez).
share_enable_https() {
  local tmp=""
  grep -q letsencrypt /etc/xray/cert_type 2>/dev/null || return 1
  share_https_ready && return 0
  nexora_tunnel_lock_acquire /run/lock/xray-config.lock || return 1
  tmp=$(mktemp /etc/xray/.xray-share.XXXXXX.json) || { nexora_tunnel_lock_release; return 1; }
  if jq --argjson port "$CLIENT_SUB_PORT" '(.inbounds[] | select(.tag == "vless-tls-dispatcher") | .settings.fallbacks)
        |= ([{"path": "/sub", "dest": $port}, {"path": "/dl", "dest": $port}] + map(select(.path != "/sub" and .path != "/dl")))' \
      /etc/xray/config.json > "$tmp" 2>/dev/null && atomic_install_json "$tmp" /etc/xray/config.json 1; then
    nexora_tunnel_lock_release
    echo -e "${YELLOW}Activando enlaces HTTPS: Xray se reinicia una vez (las conexiones se cortan unos segundos).${NC}"
    xray_service_restart
    return
  fi
  rm -f "$tmp"; nexora_tunnel_lock_release
  return 1
}
# share_prepare — nginx listo y, si se puede, HTTPS. Avisa si queda HTTP.
share_prepare() {
  share_ensure_nginx || return 1
  share_enable_https >/dev/null 2>&1 || true
  if ! share_https_ready; then
    echo -e "  ${YELLOW}Sin certificado Let's Encrypt: el enlace va por HTTP sin cifrar. Compártelo solo con el cliente.${NC}"
  fi
  return 0
}

# --- OpenVPN: enlace de descarga del .ovpn ---
# ovpn_remote_host — la misma regla que ovpn-make-client: el dominio si
# resuelve a la IP pública de este servidor; si no, la IP pública.
ovpn_remote_host() {
  local ip="" r=""
  ip=$(server_ip)
  if [[ -z "$DOMAIN" ]]; then printf '%s' "$ip"; return; fi
  if [[ "$DOMAIN" =~ ^[0-9]+(\.[0-9]+){3}$ ]]; then printf '%s' "$DOMAIN"; return; fi
  r=$(getent ahostsv4 "$DOMAIN" 2>/dev/null | awk 'NR == 1 { print $1 }')
  if [[ -n "$ip" && "$r" != "$ip" ]]; then printf '%s' "$ip"; else printf '%s' "$DOMAIN"; fi
}
# ovpn_publish <usuario> — publica sus .ovpn (TCP y UDP) con la dirección
# vigente del servidor y muestra las URL y el QR. Caducan a las 24 h:
# el .ovpn lleva la clave privada del cliente.
ovpn_publish() {
  local u="$1" proto tok host url ans
  local -a urls=()
  host=$(ovpn_remote_host)
  share_prepare || { echo -e "${RED}Error: ${CLIENT_ERR:-no se pudo preparar nginx}.${NC}"; return 1; }
  install -d -m 711 "$SHARE_DL_DIR" 2>/dev/null || { echo -e "${RED}Error: no se pudo crear $SHARE_DL_DIR.${NC}"; return 1; }
  [[ -e "$SHARE_DL_DIR/index.html" ]] || : > "$SHARE_DL_DIR/index.html"
  if [[ ! -f /etc/cron.d/nexora-tunnel-dl-expiry ]]; then
    install -d -m 755 /etc/cron.d 2>/dev/null
    printf '*/30 * * * * root find %s -maxdepth 1 -name "*.ovpn" -mmin +%s -delete\n' "$SHARE_DL_DIR" "$SHARE_DL_TTL_MIN" > /etc/cron.d/nexora-tunnel-dl-expiry
  fi
  for proto in tcp udp; do
    [[ -s "$OVPN_CLIENTS_DIR/$u-$proto.ovpn" ]] || continue
    tok=$(share_new_token)
    sed -E "s/^remote [^ ]+ /remote $host /" "$OVPN_CLIENTS_DIR/$u-$proto.ovpn" > "$SHARE_DL_DIR/$tok.ovpn" \
      && chmod 644 "$SHARE_DL_DIR/$tok.ovpn" || { echo -e "${RED}Error: no se pudo publicar el .ovpn $proto.${NC}"; return 1; }
    url=$(share_dl_url "$tok"); urls+=("$url")
    echo -e "  ${BOLD}OpenVPN $(tr '[:lower:]' '[:upper:]' <<< "$proto")${NC}  ${YELLOW}${url}${NC}"
  done
  (( ${#urls[@]} > 0 )) || { echo -e "${RED}Error: no se encontraron los .ovpn de $u.${NC}"; return 1; }
  echo -e "  Servidor en el perfil: $host"
  echo -e "  Los enlaces caducan en $(( SHARE_DL_TTL_MIN / 60 )) h (el perfil incluye la clave privada del cliente)."
  echo -e "  En la app: Importar > desde URL (o abrir el enlace en el teléfono)."
  read -rp "  ¿Mostrar el QR del enlace TCP? [s/N]: " ans
  [[ "$ans" =~ ^[SsYy]$ ]] && client_show_qr "${urls[0]}"
  return 0
}
# client_sub_write <nombre> <token> — escribe la suscripción (formato
# estándar: enlaces separados por salto de línea, en base64). El
# directorio es 711: nginx sirve un archivo por su nombre exacto, pero
# nadie puede listar los tokens.
client_sub_write() {
  local links="" tmp=""
  links=$(client_links "$1" | awk -F'\t' '$2 != "" { print $2 }')
  [[ -n "$links" ]] || { CLIENT_ERR="no tiene enlaces importables (SSH no se incluye en suscripciones)"; return 1; }
  install -d -m 711 "$CLIENT_SUB_DIR" 2>/dev/null || { CLIENT_ERR="no se pudo crear $CLIENT_SUB_DIR"; return 1; }
  [[ -e "$CLIENT_SUB_DIR/index.html" ]] || : > "$CLIENT_SUB_DIR/index.html"
  tmp=$(mktemp "$CLIENT_SUB_DIR/.sub.XXXXXX") || { CLIENT_ERR="no se pudo crear el archivo temporal"; return 1; }
  printf '%s\n' "$links" | base64 -w 0 > "$tmp" && chmod 644 "$tmp" && mv -f "$tmp" "$CLIENT_SUB_DIR/$2" \
    || { rm -f "$tmp"; CLIENT_ERR="no se pudo escribir la suscripción"; return 1; }
}
client_sub_revoke() { # client_sub_revoke <nombre>
  local tok=""
  tok=$(client_db_field "$1" 3)
  [[ -n "$tok" ]] && rm -f "${CLIENT_SUB_DIR:?}/$tok"
  if [[ -f "$CLIENTS_DB" ]] && awk -v u="$1" '$1 == u { f = 1 } END { exit !f }' "$CLIENTS_DB" 2>/dev/null; then
    client_db_put "$1" "$(client_db_field "$1" 2)" "-"
  fi
  return 0
}
client_sub_publish() { # client_sub_publish <nombre>
  local tok="" ans=""
  tok=$(client_db_field "$1" 3)
  [[ -n "$tok" ]] || tok=$(openssl rand -hex 16 2>/dev/null || head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n')
  CLIENT_ERR=""
  share_prepare && client_sub_write "$1" "$tok" && client_db_put "$1" "$(client_db_field "$1" 2)" "$tok" || {
    echo -e "${RED}Error: ${CLIENT_ERR:-no se pudo publicar la suscripción}.${NC}"; return 1
  }
  echo -e "\n${BLUE}✔ Suscripción publicada.${NC}"
  echo -e "  URL: ${YELLOW}$(client_sub_url "$tok")${NC}"
  echo -e "  ${YELLOW}La URL da acceso a todos los enlaces del cliente: compártela solo con él.${NC}"
  echo -e "  ${YELLOW}Si se filtra, revócala y publica una nueva.${NC}"
  read -rp "  ¿Mostrar el QR de la URL? [s/N]: " ans
  [[ "$ans" =~ ^[SsYy]$ ]] && client_show_qr "$(client_sub_url "$tok")"
  return 0
}

# --- Pantallas ---
client_card() { # client_card <nombre> — ficha del cliente con acciones
  local u="$1" p e line i sel pw ns pub tok
  local -a labels=() urls=()
  while true; do
    client_state "$u"
    if (( ${#CLIENT_PROTOS_OF[@]} == 0 )); then
      echo -e "${YELLOW}El cliente '$u' ya no tiene cuentas.${NC}"; pause_return; return
    fi
    labels=(); urls=()
    while IFS=$'\t' read -r p line; do
      [[ -n "$line" ]] || continue
      labels+=("$p"); urls+=("$line")
    done < <(client_links "$u")
    clear; menu_title "CLIENTE  $u"
    printf '  %b%-11s%b %s\n' "$WHITE" "Servidor" "$NC" "${DOMAIN}"
    if [[ -n "$CLIENT_EXP_MIN" ]]; then
      printf '  %b%-11s%b %s  %b\n' "$WHITE" "Expira" "$NC" "$CLIENT_EXP_MIN" "$(client_exp_status "$CLIENT_EXP_MIN")"
      (( CLIENT_EXP_MIXED == 1 )) && echo -e "  ${YELLOW}Las fechas difieren entre protocolos; «Renovar» las iguala.${NC}"
    fi
    printf '  %b%s%b %s\n' "$WHITE" "$(pad_right "Límite" 11)" "$NC" "$(client_limit_text "$u")"
    if [[ -n "$(protect_kinds "$u")" ]]; then
      printf '  %b%s%b %b●%b %s\n' "$WHITE" "$(pad_right "Protección" 11)" "$NC" "$YELLOW" "$NC" "solo app Nexora (firma HMAC)"
    fi
    for p in "${CLIENT_PROTOS[@]}"; do
      e=$(client_proto_exp "$p" "$u")
      if [[ -n "$e" ]]; then
        [[ "$e" == nunca ]] && e="sin vencimiento" || e="hasta $e"
        [[ "$p" == ssh ]] && e+=" · $(ssh_count_online "$u") conectado(s) por SSH"
        printf '  %b%-11s%b %b●%b %s\n' "$WHITE" "$(client_label "$p")" "$NC" "$BLUE" "$NC" "$e"
      fi
    done
    if client_has ssh "$u"; then
      pw=$(client_db_field "$u" 2)
      echo -e "\n  ${BOLD}SSH${NC}"
      echo -e "  Usuario     $u"
      if [[ -n "$pw" ]]; then echo -e "  Contraseña  ${YELLOW}$pw${NC}"; else echo -e "  Contraseña  (no guardada: la cuenta se creó fuera de Clientes)"; fi
      if [[ -n "$(protect_cred "$u" ssh)" ]]; then
        echo -e "  Puertos     SSL 443 · WSS 443 · WS 80, 8080, 8880 — solo con la app Nexora"
        ns=""; pub=""
      else
        echo -e "  Puertos     WS 80, 8080, 8880 · SSL 443 · Squid 3128, 8000 · BadVPN 7300"
        ns=$(cat /etc/nexora-tunnel/deekayvpn/slowdns_ns.txt 2>/dev/null)
        pub=$(cat /etc/slowdns/server.pub 2>/dev/null)
      fi
      [[ -n "$ns" ]] && echo -e "  SlowDNS NS  $ns"
      [[ -n "$pub" ]] && echo -e "  Clave DNS   $pub"
      echo -e "  Payload     GET / HTTP/1.1[crlf]Host: ${DOMAIN}[crlf]Upgrade: websocket[crlf][crlf]"
    fi
    if (( ${#urls[@]} > 0 )); then
      echo -e "\n  ${BOLD}ENLACES${NC}"
      for i in "${!urls[@]}"; do
        echo -e "  ${BLUE}[$((i + 1))]${NC} ${labels[$i]}"
        printf '%s\n' "${urls[$i]}"
      done
    fi
    tok=$(client_db_field "$u" 3)
    echo -e "\n  ${BOLD}SUSCRIPCIÓN${NC}"
    if [[ -n "$tok" && -f "$CLIENT_SUB_DIR/$tok" ]]; then
      echo -e "  ${YELLOW}$(client_sub_url "$tok")${NC}"
    else
      echo -e "  No publicada."
    fi
    echo -e "\n${BLUE}${NEXORA_RULE}${NC}"
    echo -e "  [${BLUE}1${NC}] QR de un enlace   [${BLUE}2${NC}] Publicar suscripción   [${BLUE}3${NC}] Revocar suscripción"
    echo -e "  [${BLUE}4${NC}] Renovar           [${BLUE}5${NC}] Eliminar               [${BLUE}0${NC}] Volver\n"
    read -rp "  ► Opción: " sel
    case "$sel" in
      1)
        (( ${#urls[@]} > 0 )) || { echo -e "${YELLOW}Este cliente no tiene enlaces.${NC}"; pause_return; continue; }
        read -rp "  Número del enlace [1-${#urls[@]}]: " i
        if [[ "$i" =~ ^[0-9]+$ ]] && (( i >= 1 && i <= ${#urls[@]} )); then
          echo -e "\n  ${labels[$((i - 1))]}"; client_show_qr "${urls[$((i - 1))]}"
        else
          echo -e "${RED}Número inválido.${NC}"
        fi
        pause_return ;;
      2) client_sub_publish "$u"; pause_return ;;
      3) client_sub_revoke "$u"; echo -e "${BLUE}✔ Suscripción revocada: la URL anterior ya no responde.${NC}"; pause_return ;;
      4) client_renew "$u" ;;
      5) client_delete "$u" && return ;;
      0|00) return ;;
      *) echo -e "${RED}Opción inválida.${NC}"; sleep 1 ;;
    esac
  done
}

client_renew() { # client_renew <nombre> — misma fecha nueva para todos sus protocolos
  local u="$1" days base today new p snap ok=() bad=() tok
  client_state "$u"
  read -rp "  Días a agregar: " days
  valid_days "$days" || { echo -e "${RED}Error: días inválidos (número mayor que 0).${NC}"; pause_return; return 1; }
  today=$(date +%Y-%m-%d); base="$today"
  [[ -n "$CLIENT_EXP_MAX" && "$CLIENT_EXP_MAX" > "$today" ]] && base="$CLIENT_EXP_MAX"
  new=$(date -d "$base +${days} days" +%Y-%m-%d) || { echo -e "${RED}Error: no se pudo calcular la fecha.${NC}"; pause_return; return 1; }
  echo -e "  Nueva expiración para ${#CLIENT_PROTOS_OF[@]} protocolo(s): ${YELLOW}$new${NC}"
  snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return 1; }
  for p in "${CLIENT_PROTOS_OF[@]}"; do
    CLIENT_ERR=""
    if "_client_renew_$p" "$u" "$new"; then ok+=("$(client_label "$p")"); else bad+=("$(client_label "$p"): ${CLIENT_ERR:-error}"); fi
  done
  tok=$(client_db_field "$u" 3)
  [[ -n "$tok" ]] && client_sub_write "$u" "$tok" 2>/dev/null
  (( ${#ok[@]} > 0 )) && echo -e "${BLUE}✔ Renovado hasta $new: ${ok[*]}.${NC}"
  for p in "${bad[@]}"; do echo -e "${RED}✘ $p${NC}"; done
  echo -e "  Respaldo previo: $snap"
  pause_return
}

client_delete() { # client_delete <nombre> — 0 si quedó eliminado por completo
  local u="$1" typed p snap bad=()
  client_state "$u"
  echo -e "${YELLOW}Se eliminará '$u' de: $(for p in "${CLIENT_PROTOS_OF[@]}"; do printf '%s ' "$(client_label "$p")"; done)${NC}"
  read -rp "  Escribe el nombre del cliente para confirmar: " typed
  [[ "$typed" == "$u" ]] || { echo -e "${RED}El nombre no coincide. Eliminación cancelada.${NC}"; pause_return; return 1; }
  snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se elimina nada.${NC}"; pause_return; return 1; }
  for p in "${CLIENT_PROTOS_OF[@]}"; do
    CLIENT_ERR=""
    "_client_del_$p" "$u" || bad+=("$(client_label "$p"): ${CLIENT_ERR:-error}")
  done
  if (( ${#bad[@]} == 0 )); then
    client_sub_revoke "$u"; client_db_remove "$u"
    echo -e "${BLUE}✔ Cliente '$u' eliminado. Respaldo previo: $snap${NC}"
    pause_return; return 0
  fi
  for p in "${bad[@]}"; do echo -e "${RED}✘ $p${NC}"; done
  echo -e "  Respaldo previo: $snap"
  pause_return; return 1
}

client_create() {
  local name days lim sel pw exp uuid pass p n i c snap tok
  local -a avail=() chosen=() created=()
  clear; menu_title "NUEVO CLIENTE"
  echo -e "  Un cliente es el mismo usuario en varios protocolos, con una sola"
  echo -e "  fecha de expiración y un solo límite de conexiones.\n"
  for p in "${CLIENT_PROTOS[@]}"; do client_proto_available "$p" && avail+=("$p"); done
  while true; do
    read -rp "  Nombre (00 = cancelar): " name
    name="$(printf '%s' "$name" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
    [[ -z "$name" || "$name" == 00 ]] && return
    if ! valid_username "$name"; then echo -e "${RED}  3-32 caracteres: letra inicial; luego letras, números, _ . -${NC}"; continue; fi
    if is_protected_user "$name" || { id "$name" >/dev/null 2>&1 && ! client_has ssh "$name"; }; then
      echo -e "${RED}  Ese nombre pertenece a una cuenta del sistema.${NC}"; continue
    fi
    if client_exists "$name"; then
      echo -e "${RED}  '$name' ya existe. Ábrelo en [02] Clientes para renovarlo o exportarlo.${NC}"; continue
    fi
    break
  done
  while true; do
    read -rp "  Días de validez [30]: " days; days="${days:-30}"
    valid_days "$days" && break
    echo -e "${RED}  Número mayor que 0.${NC}"
  done
  while true; do
    read -rp "  Límite de conexiones simultáneas [1, 0 = sin límite]: " lim; lim="${lim:-1}"
    [[ "$lim" =~ ^[0-9]+$ ]] && break
    echo -e "${RED}  Número entero (0 = sin límite).${NC}"
  done
  echo -e "\n  Protocolos:"
  i=0
  for p in "${CLIENT_PROTOS[@]}"; do
    i=$((i + 1))
    if client_proto_available "$p"; then
      printf '  [%b%d%b] %b●%b %-11s %s\n' "$BLUE" "$i" "$NC" "$BLUE" "$NC" "$(client_label "$p")" "$(client_desc "$p")"
    else
      printf '  [%d] ○ %-11s %b(no instalado)%b\n' "$i" "$(client_label "$p")" "$YELLOW" "$NC"
    fi
  done
  while true; do
    read -rp "  Elige números separados por espacio [Enter = todos los instalados]: " sel
    chosen=()
    if [[ -z "$sel" ]]; then chosen=("${avail[@]}"); break; fi
    c=1
    for n in $sel; do
      if ! [[ "$n" =~ ^[0-9]+$ ]] || (( n < 1 || n > ${#CLIENT_PROTOS[@]} )); then c=0; break; fi
      p="${CLIENT_PROTOS[$((n - 1))]}"
      client_proto_available "$p" || { echo -e "${RED}  $(client_label "$p") no está instalado (menú [06]).${NC}"; c=0; break; }
      [[ " ${chosen[*]} " == *" $p "* ]] || chosen+=("$p")
    done
    (( c == 1 && ${#chosen[@]} > 0 )) && break
    (( c == 1 )) && echo -e "${RED}  Elige al menos un protocolo.${NC}"
  done
  pw="-"
  if [[ " ${chosen[*]} " == *" ssh "* ]]; then
    while true; do
      read -rp "  Contraseña SSH [Enter = generar]: " pw
      if [[ -z "$pw" ]]; then
        pw=$(openssl rand -base64 24 2>/dev/null | tr -dc 'A-Za-z0-9' | head -c 10)
        [[ ${#pw} -eq 10 ]] && break
        echo -e "${RED}  No se pudo generar; escríbela.${NC}"; continue
      fi
      if (( ${#pw} < 4 || ${#pw} > 64 )) || [[ "$pw" =~ [[:space:]:@] ]]; then
        echo -e "${RED}  4-64 caracteres, sin espacios, ':' ni '@'.${NC}"; continue
      fi
      break
    done
  fi
  exp=$(date -d "+${days} days" +%Y-%m-%d) || { echo -e "${RED}Error: no se pudo calcular la expiración.${NC}"; pause_return; return 1; }
  echo -e "\n  ${BOLD}Resumen${NC}"
  echo -e "  Cliente     $name"
  echo -e "  Expira      $exp ($days días)"
  echo -e "  Límite      $( (( lim == 0 )) && echo 'sin límite' || echo "$lim")"
  echo -e "  Protocolos  $(for p in "${chosen[@]}"; do printf '%s  ' "$(client_label "$p")"; done)"
  read -rp "  ¿Crear el cliente? [S/n]: " c
  [[ "$c" =~ ^[Nn]$ ]] && return
  snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se crea nada.${NC}"; pause_return; return 1; }
  uuid=$(cat /proc/sys/kernel/random/uuid)
  pass=$(openssl rand -hex 12 2>/dev/null || head -c 12 /dev/urandom | od -An -tx1 | tr -d ' \n')
  for p in "${chosen[@]}"; do
    CLIENT_ERR=""
    case "$p" in
      ssh) _client_add_ssh "$name" "$pw" "$exp" "$lim" ;;
      xray) _client_add_xray "$name" "$uuid" "$pass" "$exp" "$lim" ;;
      hysteria2) _client_add_hysteria2 "$name" "$uuid" "$exp" "$lim" ;;
      tuic) _client_add_tuic "$name" "$uuid" "$pass" "$exp" "$lim" ;;
    esac
    if (( $? != 0 )); then
      echo -e "${RED}✘ $(client_label "$p"): ${CLIENT_ERR:-error}.${NC}"
      # Todo o nada: se deshace lo ya creado, en orden inverso.
      for (( i = ${#created[@]} - 1; i >= 0; i-- )); do
        "_client_del_${created[$i]}" "$name" >/dev/null 2>&1 \
          || echo -e "${RED}  No se pudo deshacer $(client_label "${created[$i]}"); restaura con: tar -xzf $snap -C /${NC}"
      done
      (( ${#created[@]} > 0 )) && echo -e "${YELLOW}  Se deshizo lo creado; no quedó ningún cambio a medias.${NC}"
      pause_return; return 1
    fi
    created+=("$p")
  done
  tok="-"
  client_db_put "$name" "$pw" "$tok" || echo -e "${YELLOW}Advertencia: no se pudo guardar el registro del cliente (la contraseña SSH no se podrá volver a mostrar).${NC}"
  echo -e "\n${BLUE}✔ Cliente '$name' creado. Respaldo previo: $snap${NC}"
  if [[ " ${chosen[*]} " == *" ssh "* ]]; then
    ssh_account_summary "$name" "$pw" "$exp" "$lim"
  else
    account_ready "$name" "Password" "$pass" "$exp" "$lim" "$(for p in "${chosen[@]}"; do printf '%s ' "$(client_label "$p")"; done)"
    echo -e "🆔 ${BOLD}UUID:${NC} $uuid"
  fi
  sleep 1
  client_card "$name"
}

clients_menu() {
  local filter="" sel i n p e st protos
  local -a names=() shown=()
  while true; do
    clear; menu_title "CLIENTES"
    mapfile -t names < <(client_all_names)
    if (( ${#names[@]} == 0 )); then
      echo -e "  Aún no hay clientes. Crea uno con [01] Nuevo cliente."; pause_return; return
    fi
    shown=()
    for n in "${names[@]}"; do
      [[ -z "$filter" || "$n" == *"$filter"* ]] && shown+=("$n")
    done
    printf '  %b%-4s %-20s %-11s %-15s %s%b\n' "$WHITE" "#" "CLIENTE" "EXPIRA" "ESTADO" "PROTOCOLOS" "$NC"
    for i in "${!shown[@]}"; do
      client_state "${shown[$i]}"
      protos=""
      for p in "${CLIENT_PROTOS_OF[@]}"; do
        if [[ "$p" == ssh ]]; then protos+="${protos:+ · }SSH ($(ssh_count_online "${shown[$i]}") en línea)"
        else protos+="${protos:+ · }$(client_label "$p")"; fi
      done
      e="${CLIENT_EXP_MIN:-—}"; (( CLIENT_EXP_MIXED == 1 )) && e+="*"
      st=$(client_exp_status "$CLIENT_EXP_MIN")
      printf '  %-4s %-20s %-11s %b%*s %s\n' "$((i + 1))" "${shown[$i]}" "$e" "$st" $(( 15 - $(printf '%s' "$st" | sed 's/\x1b\[[0-9;]*m//g' | wc -m) )) '' "$protos"
    done
    (( ${#shown[@]} == 0 )) && echo -e "  Ningún cliente coincide con «$filter»."
    echo -e "\n  ${WHITE}* fechas distintas entre protocolos (se muestra la primera).${NC}"
    [[ -n "$filter" ]] && echo -e "  Filtro activo: «$filter» (escribe / para quitarlo)."
    read -rp "  Número o nombre del cliente, /texto para filtrar, Enter para volver: " sel
    case "$sel" in
      ''|0|00) return ;;
      /*) filter="${sel#/}"; continue ;;
    esac
    if [[ "$sel" =~ ^[0-9]+$ ]] && (( sel >= 1 && sel <= ${#shown[@]} )); then
      client_card "${shown[$((sel - 1))]}"
    elif printf '%s\n' "${names[@]}" | grep -qxF -- "$sel"; then
      client_card "$sel"
    else
      echo -e "${RED}No existe ese cliente.${NC}"; sleep 1
    fi
  done
}

# --- Main Dashboard ---
update_xray_core() {
  local arch asset ver tmpdir expected actual old_bin reg_dir reg_sha reg_tmp
  ver="v26.3.27"
  case "$(uname -m 2>/dev/null)" in
    x86_64|amd64) asset="Xray-linux-64.zip" ;;
    aarch64|arm64) asset="Xray-linux-arm64-v8a.zip" ;;
    *) echo -e "${RED}Arquitectura no soportada: $(uname -m 2>/dev/null).${NC}"; pause_return; return 1 ;;
  esac
  command -v wget >/dev/null 2>&1 || { echo -e "${RED}wget no disponible.${NC}"; pause_return; return 1; }
  command -v unzip >/dev/null 2>&1 || { echo -e "${RED}unzip no disponible.${NC}"; pause_return; return 1; }
  command -v sha256sum >/dev/null 2>&1 || { echo -e "${RED}sha256sum no disponible.${NC}"; pause_return; return 1; }
  tmpdir="$(mktemp -d /tmp/xray-update.XXXXXX)" || { echo -e "${RED}No se pudo crear el directorio temporal.${NC}"; pause_return; return 1; }
  echo "Descargando Xray Core ${ver} (${asset})..."
  if ! wget -qO "$tmpdir/xray.zip" "https://github.com/XTLS/Xray-core/releases/download/${ver}/${asset}"; then
    echo -e "${RED}Error: no se pudo descargar Xray ${ver}.${NC}"; rm -rf "$tmpdir"; pause_return; return 1
  fi
  if ! wget -qO "$tmpdir/xray.zip.dgst" "https://github.com/XTLS/Xray-core/releases/download/${ver}/${asset}.dgst"; then
    echo -e "${RED}Error: no se pudo descargar el digest de Xray ${ver}.${NC}"; rm -rf "$tmpdir"; pause_return; return 1
  fi
  expected=$(awk '$1=="SHA2-256"{print $2; exit}' "$tmpdir/xray.zip.dgst" 2>/dev/null || true)
  actual=$(sha256sum "$tmpdir/xray.zip" 2>/dev/null | awk '{print $1}')
  if [[ -z "$expected" || "$actual" != "$expected" ]]; then
    echo -e "${RED}Error: el checksum SHA-256 de Xray ${ver} no coincide.${NC}"; rm -rf "$tmpdir"; pause_return; return 1
  fi
  if ! unzip -q -o "$tmpdir/xray.zip" -d "$tmpdir/xray" 2>/dev/null; then
    echo -e "${RED}Error: no se pudo descomprimir Xray ${ver}.${NC}"; rm -rf "$tmpdir"; pause_return; return 1
  fi
  [[ -x "$tmpdir/xray/xray" ]] || { echo -e "${RED}Error: el paquete no contiene el binario xray.${NC}"; rm -rf "$tmpdir"; pause_return; return 1; }
  old_bin="/usr/local/bin/xray.bak.$(date +%Y%m%d%H%M%S)"
  systemctl stop xray 2>/dev/null || true
  if [[ -f /usr/local/bin/xray ]]; then
    cp -a /usr/local/bin/xray "$old_bin" 2>/dev/null || { echo -e "${RED}Error: no se pudo respaldar el binario actual.${NC}"; systemctl start xray 2>/dev/null || true; rm -rf "$tmpdir"; pause_return; return 1; }
  fi
  if ! mv -f "$tmpdir/xray/xray" /usr/local/bin/xray 2>/dev/null; then
    echo -e "${RED}Error: no se pudo instalar el nuevo binario.${NC}"
    [[ -f "$old_bin" ]] && cp -a "$old_bin" /usr/local/bin/xray 2>/dev/null || true
    systemctl start xray 2>/dev/null || true; rm -rf "$tmpdir"; pause_return; return 1
  fi
  chmod +x /usr/local/bin/xray 2>/dev/null || true
  if ! /usr/local/bin/xray version >/dev/null 2>&1; then
    echo -e "${RED}Error: el nuevo binario no ejecuta. Restaurando respaldo.${NC}"
    [[ -f "$old_bin" ]] && cp -a "$old_bin" /usr/local/bin/xray 2>/dev/null || true
    systemctl start xray 2>/dev/null || true; rm -rf "$tmpdir"; pause_return; return 1
  fi
  systemctl start xray 2>/dev/null || true
  if systemctl is-active --quiet xray 2>/dev/null; then
    echo -e "${BLUE}✔ ¡Xray actualizado a ${ver}!${NC}"
    [[ -f "$old_bin" ]] && echo -e "Respaldo anterior: ${YELLOW}$old_bin${NC}"
    # Fase 5 del split: registrar la versión instalada para que el
    # `check` del actualizador no quede desactualizado. El check
    # detecta Xray por el flag del binario, pero el registro es la
    # fuente que escriben el instalador y el actualizador; sin este
    # registro seguiría diciendo la versión anterior. Mejor esfuerzo
    # con aviso: el binario ya quedó instalado y en marcha.
    reg_dir="/etc/nexora-tunnel/versions"
    reg_sha="$(sha256sum /usr/local/bin/xray 2>/dev/null | awk '{print $1}')"
    reg_tmp=""
    if install -d -m 700 "$reg_dir" 2>/dev/null \
      && reg_tmp="$(mktemp "$reg_dir/.xray.tmp.XXXXXX" 2>/dev/null)" \
      && printf 'version=%s\nsha256=%s\ninstalled_at=%s\nsource=%s\n' \
        "$ver" "$reg_sha" "$(date -Is)" "menu" > "$reg_tmp" \
      && chmod 600 "$reg_tmp" 2>/dev/null \
      && mv -f "$reg_tmp" "$reg_dir/xray" 2>/dev/null; then
      echo -e "${BLUE}✔ Versión registrada: ${ver} (registro /etc/nexora-tunnel/versions/xray).${NC}"
    else
      echo -e "${YELLOW}Advertencia: no se pudo registrar la versión en /etc/nexora-tunnel/versions/xray; el binario sí quedó en ${ver}.${NC}"
      [[ -n "$reg_tmp" ]] && rm -f "$reg_tmp" 2>/dev/null || true
    fi
  else
    echo -e "${RED}Error: xray no levantó tras la actualización. Respaldo en ${old_bin}.${NC}"
    rm -rf "$tmpdir"; pause_return; return 1
  fi
  rm -rf "$tmpdir"
  pause_return
}
# --- Cabecera y menú principal (rediseño) — Nexora Tunnel ---
# Catálogo único de servicios: lo usan la cabecera (resumen de una línea)
# y la pantalla Servicios (tabla con estado y puertos). Formato:
#   etiqueta|unidades systemd separadas por espacio|puertos
NEXORA_SERVICE_CATALOG=(
  "SSH|ssh|22, 299 TCP"
  "Stunnel (SSL)|stunnel4|443 TCP"
  "WebSocket|ws-proxy@10080 ws-proxy@25 ws-proxy@2082 ws-proxy@2086|80, 8080, 8880, 2082, 2086, 25 TCP"
  "Squid|squid|3128, 8000 TCP"
  "Nginx|nginx|85 TCP"
  "BadVPN|badvpn|7300 UDP (local)"
  "Xray|xray|443, 80, 8080, 8880, 8443, 8388, 8389 TCP"
  "SlowDNS|server-sldns|53 UDP"
  "SlipStream|slipstream|53 UDP (dnsdist)"
  "dnsdist|dnsdist|53 UDP"
  "Hysteria|hysteria-server|20000-50000 UDP"
  "Hysteria 2|hysteria2-server|36713 UDP"
  "UDP Custom|udp-custom|1-65535 UDP"
  "ZiVPN|zivpn|6000-19999 UDP"
  "TUIC|tuic-server|443 UDP"
  "WireGuard|wg-quick@wg0|51820 UDP"
  "OpenVPN|openvpn-server@server-tcp openvpn-server@server-udp|1194 TCP/UDP"
  "IKEv2|strongswan-starter|500, 4500 UDP"
  "OpenConnect|ocserv|8447 TCP"
  "MTProto|mtproto|8444 TCP"
  "NaïveProxy|naiveproxy|8445 TCP"
  "Snell|snell-server|8446 TCP"
  "Brook|brook-server|9999 TCP"
)

# service_catalog_states — una línea por entrada del catálogo:
#   <índice> <estado>   con estado = activo | caido | detenido | ausente
# Una sola llamada a systemctl para todas las unidades (la cabecera se
# redibuja en cada vuelta del menú). systemctl show devuelve los bloques
# en el orden de los argumentos, así que se asocian por posición y no por
# Id (los alias, p. ej. sshd/ssh, cambiarían el Id).
#   ausente  : ninguna unidad de la entrada está cargada (no instalado).
#   detenido : inactiva y deshabilitada a propósito (p. ej. NaïveProxy
#              sin usuarios vigentes); no cuenta como fallo.
#   caido    : alguna unidad cargada y habilitada no está activa.
service_catalog_states() {
  local -a units=() owner=()
  local i entry u
  for i in "${!NEXORA_SERVICE_CATALOG[@]}"; do
    entry="${NEXORA_SERVICE_CATALOG[$i]}"
    entry="${entry#*|}"; entry="${entry%%|*}"
    for u in $entry; do units+=("${u}.service"); owner+=("$i"); done
  done
  systemctl show -p LoadState -p ActiveState -p UnitFileState --no-pager "${units[@]}" 2>/dev/null \
    | awk -v owners="${owner[*]}" -v n="${#NEXORA_SERVICE_CATALOG[@]}" '
      BEGIN { RS = ""; FS = "\n"; split(owners, own, " ") }
      {
        ls = ""; as = ""; uf = ""
        for (k = 1; k <= NF; k++) {
          p = index($k, "="); key = substr($k, 1, p - 1); val = substr($k, p + 1)
          if (key == "LoadState") ls = val
          else if (key == "ActiveState") as = val
          else if (key == "UnitFileState") uf = val
        }
        e = own[NR] + 0
        if (ls != "loaded") st = 0
        else if (as == "active" || as == "reloading" || as == "activating") st = 1
        else if (uf == "disabled" || uf == "masked") st = 2
        else st = 3
        # Peor estado por entrada: caído > detenido > activo > ausente.
        if (!(e in best) || st > best[e]) best[e] = st
      }
      END {
        for (e = 0; e < n; e++) {
          s = (e in best) ? best[e] : 0
          print e, (s == 3 ? "caido" : s == 2 ? "detenido" : s == 1 ? "activo" : "ausente")
        }
      }'
}

# service_summary_line — "N activos" + caídos por nombre, para la cabecera.
service_summary_line() {
  local idx st up=0 label
  local -a down=()
  while read -r idx st; do
    case "$st" in
      activo) up=$((up + 1)) ;;
      caido) label="${NEXORA_SERVICE_CATALOG[$idx]%%|*}"; down+=("$label") ;;
    esac
  done < <(service_catalog_states)
  if (( ${#down[@]} == 0 )); then
    printf '%b' "${BLUE}● ${up} activos${NC} · sin fallos"
  else
    local list="" d
    for d in "${down[@]}"; do list+="${list:+, }${d}"; done
    if (( ${#down[@]} == 1 )); then
      printf '%b' "${BLUE}● ${up} activos${NC} · ${RED}● 1 caído:${NC} ${list}"
    else
      printf '%b' "${BLUE}● ${up} activos${NC} · ${RED}● ${#down[@]} caídos:${NC} ${list}"
    fi
  fi
}

# client_header_summary — "<total> <vencen en 7 días> <vencidos>" de los
# clientes (SSH, Xray, Hysteria 2 y TUIC). Lee las bases y /etc/shadow
# directamente: nada de chage por usuario en cada redibujado.
client_header_summary() {
  local today soon td p
  today=$(date +%Y-%m-%d); soon=$(date -d '+7 days' +%Y-%m-%d); td=$(( $(date +%s) / 86400 ))
  {
    if [[ -r /etc/shadow && -f "$SSH_REGISTRY" ]]; then
      awk -F: 'NR==FNR { if ($1 != "") r[$1] = 1; next } ($1 in r) { print "S", $1, $8 }' "$SSH_REGISTRY" /etc/shadow
    fi
    for p in "${CLIENT_XRAY_DBS[@]}"; do
      [[ -f "/etc/xray/$p.txt" ]] && awk 'NF >= 3 { print "D", $1, $3 }' "/etc/xray/$p.txt"
    done
    [[ -f "$HYST2_USER_DB" ]] && awk 'NF >= 3 { print "D", $1, $3 }' "$HYST2_USER_DB"
    [[ -f "$TUIC_USER_DB" ]] && awk 'NF >= 4 { print "D", $1, $4 }' "$TUIC_USER_DB"
  } 2>/dev/null | awk -v today="$today" -v soon="$soon" -v td="$td" '
    {
      n = $2; if (!(n in st)) st[n] = 0; s = 0
      if ($1 == "S") { if ($3 != "" && $3 + 0 < td) s = 2; else if ($3 != "" && $3 + 0 <= td + 7) s = 1 }
      else if ($3 < today) s = 2
      else if ($3 <= soon) s = 1
      if (s > st[n]) st[n] = s
    }
    END { t = 0; w = 0; e = 0; for (n in st) { t++; if (st[n] == 2) e++; else if (st[n] == 1) w++ }; print t, w, e }'
}

NEXORA_PANEL_VERSION="$(awk 'NR <= 3 && /^# nexora-tunnel-version:/ { print $3; exit }' "${BASH_SOURCE[0]:-$0}" 2>/dev/null)"

# Ancho adaptable al terminal real. Sin mínimo forzado: en el teléfono
# (~60 columnas) forzar 64 hacía envolver las líneas. Máximo 100.
term_width() {
  local w="${COLUMNS:-}"
  [[ "$w" =~ ^[0-9]+$ ]] || w="$(tput cols 2>/dev/null)"
  [[ "$w" =~ ^[0-9]+$ ]] || w=80
  (( w < 40 )) && w=40
  (( w > 100 )) && w=100
  printf '%s' "$w"
}
rule_line() {
  local w i out=""
  w="$(term_width)"
  for (( i = 0; i < w; i++ )); do out+="═"; done
  printf '%s' "$out"
}

# visible_len <texto con colores> — largo visible sin secuencias ANSI.
visible_len() {
  local LC_ALL=C.UTF-8 plain
  plain="$(printf '%s' "$1" | sed 's/\\033\[[0-9;]*m//g; s/\x1b\[[0-9;]*m//g')"
  printf '%s' "${#plain}"
}

# menu_options <opción>... — sin truncados nunca. Doble columna solo
# si todas las etiquetas caben completas en su columna; en terminal
# angosta de teléfono, una columna ordenada y legible en blanco.
menu_options() {
  local w col i llen max=0
  local -a items=("$@")
  w="$(term_width)"
  col=$(( (w - 6) / 2 ))
  for i in "${items[@]}"; do
    llen="$(visible_len "$i")"
    (( llen > max )) && max=$llen
  done
  if (( w >= 64 && max <= col )); then
    for (( i = 0; i < ${#items[@]}; i += 2 )); do
      if [[ -n "${items[i+1]:-}" ]]; then
        llen="$(visible_len "${items[i]}")"
        printf '  %b%*s  %b\n' "${items[i]}" $(( col - llen )) '' "${items[i+1]}"
      else
        printf '  %b\n' "${items[i]}"
      fi
    done
  else
    for i in "${items[@]}"; do printf '  %b\n' "$i"; done
  fi
}

# wrap_item <texto plano> — imprime con sangría y envuelve por palabras
# sin partir datos a mitad (para Puertos Abiertos en terminal angosta).
wrap_item() {
  local w line="" word
  w=$(( $(term_width) - 4 ))
  for word in $1; do
    if [[ -z "$line" ]]; then line="$word"
    elif (( ${#line} + 1 + ${#word} <= w )); then line+=" $word"
    else printf '    %s\n' "$line"; line="$word"; fi
  done
  [[ -n "$line" ]] && printf '    %s\n' "$line"
}

# pad_right <texto> <ancho> — rellena por caracteres, no por bytes
# (printf %-Ns cuenta bytes y desalinea nombres como «NaïveProxy»).
pad_right() {
  local LC_ALL=C.UTF-8 n=0
  n=$(( $2 - ${#1} )); (( n < 0 )) && n=0
  printf '%s%*s' "$1" "$n" ''
}

draw_header() {
  local os arch cores ip time ram cpu buf title right pad total soon expired clients_line
  os=$(. /etc/os-release 2>/dev/null; printf '%s %s' "${ID:-?}" "${VERSION_ID:-}" | tr '[:lower:]' '[:upper:]')
  arch=$(uname -m)
  cores=$(cpu_count)
  ip=$(server_ip)
  time=$(date '+%H:%M %Z')
  ram=$(ram_percent); cpu=$(cpu_percent); buf=$(buffer_mem)
  read -r total soon expired < <(client_header_summary)
  clients_line="${total:-0} en total"
  (( ${soon:-0} == 1 )) && clients_line+=" · ${YELLOW}1 vence en 7 días${NC}"
  (( ${soon:-0} > 1 )) && clients_line+=" · ${YELLOW}${soon} vencen en 7 días${NC}"
  (( ${expired:-0} == 1 )) && clients_line+=" · ${RED}1 vencido${NC}"
  (( ${expired:-0} > 1 )) && clients_line+=" · ${RED}${expired} vencidos${NC}"

  right="Desarrollado @Gh0stDeveloper"
  # Banner compacto (diseño anterior, más pequeño: dos líneas).
  echo -e "${BLUE}$(rule_line)${NC}"
  echo -e "  ${BOLD}${BLUE}█▄ █ █▀▀ ▀▄▀ █▀█ █▀█ ▄▀█   ▀█▀ █ █ █▄ █ █▄ █ █▀▀ █${NC}"
  echo -e "  ${BOLD}${BLUE}█ ▀█ ██▄ █ █ █▄█ █▀▄ █▀█    █  █▄█ █ ▀█ █ ▀█ ██▄ █▄▄${NC}"
  title="NEXORA TUNNEL  v${NEXORA_PANEL_VERSION:-?}"
  pad=$(( $(term_width) - 2 - ${#title} - ${#right} ))
  if (( pad >= 1 )); then
    printf '  %b%*s%b\n' "${BOLD}NEXORA TUNNEL${NC}  ${YELLOW}v${NEXORA_PANEL_VERSION:-?}${NC}" "$pad" '' "${GRAY}${right}${NC}"
  else
    printf '  %b  %b\n  %b\n' "${BOLD}NEXORA TUNNEL${NC}" "${YELLOW}v${NEXORA_PANEL_VERSION:-?}${NC}" "${GRAY}${right}${NC}"
  fi
  echo -e "${BLUE}$(rule_line)${NC}"
  if [[ -n "$DOMAIN" && "$DOMAIN" != "$ip" ]]; then
    printf '  %b%-10s%b %b\n' "$BLUE" "Servidor" "$NC" "${WHITE}${ip} · ${DOMAIN}${NC}"
  else
    printf '  %b%-10s%b %b\n' "$BLUE" "Servidor" "$NC" "${WHITE}${ip}${NC}"
  fi
  if (( $(term_width) >= 70 )); then
    printf '  %b%-10s%b %b\n' "$BLUE" "Sistema" "$NC" "${WHITE}${os} · ${arch} · ${cores} núcleos · ${time}${NC}"
  else
    printf '  %b%-10s%b %b\n' "$BLUE" "Sistema" "$NC" "${WHITE}${os} · ${cores} núcleos · ${time}${NC}"
  fi
  printf '  %b%-10s%b %b\n' "$BLUE" "Recursos" "$NC" "${WHITE}CPU ${cpu} · RAM ${ram} · Búfer ${buf}${NC}"
  printf '  %b%-10s%b %b\n' "$BLUE" "Servicios" "$NC" "$(service_summary_line)"
  printf '  %b%-10s%b %b\n' "$BLUE" "Clientes" "$NC" "$clients_line"
  echo -e "${BLUE}$(rule_line)${NC}"
  echo -e "  ${BOLD}${BLUE}PUERTOS ABIERTOS${NC}"
  local -a port_items=()
  local pidx pst plabel punits pports
  while read -r pidx pst; do
    [[ "$pst" == activo ]] || continue
    IFS='|' read -r plabel punits pports <<< "${NEXORA_SERVICE_CATALOG[$pidx]}"
    port_items+=("${plabel}: ${pports}")
  done < <(service_catalog_states)
  if (( ${#port_items[@]} > 0 )); then
    # Doble columna para ahorrar espacio: se emparejan las entradas
    # cortas que caben completas en media columna; una entrada larga
    # (WebSocket, Xray) va en línea completa. Sin truncados nunca.
    local LC_ALL=C.UTF-8
    local pw pcol pi=0 pit pnext
    pw="$(term_width)"; pcol=$(( (pw - 6) / 2 ))
    while (( pi < ${#port_items[@]} )); do
      pit="${port_items[$pi]}"; pnext="${port_items[$((pi + 1))]:-}"
      if (( pw >= 60 )) && [[ -n "$pnext" ]] \
        && (( ${#pit} + 2 <= pcol && ${#pnext} + 2 <= pcol )); then
        printf '  %b●%b %b%s%b%*s  %b●%b %b%s%b\n' \
          "$BLUE" "$NC" "$WHITE" "$pit" "$NC" $(( pcol - ${#pit} - 2 )) '' \
          "$BLUE" "$NC" "$WHITE" "$pnext" "$NC"
        pi=$((pi + 2))
      elif (( ${#pit} + 4 <= pw )); then
        printf '  %b●%b %b%s%b\n' "$BLUE" "$NC" "$WHITE" "$pit" "$NC"
        pi=$((pi + 1))
      else
        printf '  %b●%b %b%s:%b\n' "$BLUE" "$NC" "$WHITE" "${pit%%:*}" "$NC"
        wrap_item "${pit#*: }"
        pi=$((pi + 1))
      fi
    done
  else
    echo -e "  ${YELLOW}Sin servicios activos.${NC}"
  fi
  echo -e "${BLUE}$(rule_line)${NC}"
}

# menu_title <título> — barra de título común de los submenús.
menu_title() {
  echo -e "${BLUE}$(rule_line)${NC}"
  echo -e "  ${BOLD}${BLUE}$1${NC}"
  echo -e "${BLUE}$(rule_line)${NC}"
}

# services_menu — Servicios: tabla de estado y puertos + reinicios.
services_status_table() {
  local idx st label units ports mark
  printf '  %b%-15s %-10s %s%b\n' "$WHITE" "SERVICIO" "ESTADO" "PUERTOS" "$NC"
  while read -r idx st; do
    [[ "$st" == ausente ]] && continue
    IFS='|' read -r label units ports <<< "${NEXORA_SERVICE_CATALOG[$idx]}"
    case "$st" in
      activo) mark="${BLUE}activo${NC}    " ;;
      caido) mark="${RED}caído${NC}     " ;;
      detenido) mark="${YELLOW}detenido${NC}  " ;;
    esac
    printf '  %s %b %s\n' "$(pad_right "$label" 15)" "$mark" "$ports"
  done < <(service_catalog_states)
  echo -e "  ${WHITE}Sin listar: servicios no instalados.${NC}"
}
services_menu() {
  while true; do
    clear; menu_title "SERVICIOS"
    services_status_table
    echo
    menu_options \
      "[${BLUE}1${NC}] Reiniciar servicios" \
      "[${BLUE}0${NC}] Volver"
    read -rp "  ► Opción: " sub
    case "$sub" in
      1) service_control_menu ;;
      0|00) break ;;
      *) echo -e "${RED}Opción inválida.${NC}"; sleep 1 ;;
    esac
  done
}

# --- Cuentas por protocolo (submenús) ---
# Todos siguen el mismo orden: 1 Crear, 2 Renovar, 3 Eliminar, 4 Listar,
# 5 Mostrar enlace/datos; las opciones propias de cada protocolo van
# después. Así la misma tecla hace lo mismo en cualquier protocolo.
proto_menu_header() {
  clear; menu_title "$1"
}
ssh_accounts_menu() {
  while true; do
    proto_menu_header "CUENTAS SSH"
    menu_options \
      "[${BLUE}1${NC}] Crear cuenta" \
      "[${BLUE}2${NC}] Renovar" \
      "[${BLUE}3${NC}] Eliminar" \
      "[${BLUE}4${NC}] Listar" \
      "[${BLUE}0${NC}] Volver"
    read -rp "  ► Opción: " sub
    case "$sub" in
      1) create_user ;; 2) extend_user ;; 3) delete_user ;; 4) list_ssh_users ;;
      0|00) break ;; *) echo -e "${RED}Opción inválida.${NC}"; sleep 1 ;;
    esac
  done
}
xray_accounts_menu() {
  while true; do
    proto_menu_header "CUENTAS XRAY (VLESS · VMESS · TROJAN · REALITY · SHADOWSOCKS)"
    menu_options \
      "[${BLUE}1${NC}] Crear cuenta" \
      "[${BLUE}2${NC}] Renovar" \
      "[${BLUE}3${NC}] Eliminar" \
      "[${BLUE}4${NC}] Listar" \
      "[${BLUE}5${NC}] Mostrar enlaces" \
      "[${BLUE}6${NC}] Crear cuenta VLESS + Reality (8443)" \
      "[${BLUE}7${NC}] Crear cuenta Shadowsocks (8388/8389)" \
      "[${BLUE}8${NC}] Enlace por combinación (WS/gRPC/XHTTP/Trojan)" \
      "[${BLUE}9${NC}] Eliminar ya las cuentas expiradas" \
      "[${BLUE}10${NC}] Actualizar Xray Core" \
      "[${BLUE}0${NC}] Volver"
    read -rp "  ► Opción: " sub
    case "$sub" in
      1) add_xray ;; 2) renew_xray ;; 3) del_xray ;; 4) list_xray; pause_return ;; 5) show_xray ;;
      6) add_xray_reality ;; 7) add_xray_shadowsocks ;; 8) show_xray_combos ;;
      9) /usr/local/bin/exp-check; echo "Cuentas Xray expiradas eliminadas."; pause_return ;;
      10) update_xray_core ;;
      0|00) break ;; *) echo -e "${RED}Opción inválida.${NC}"; sleep 1 ;;
    esac
  done
}
hysteria_accounts_menu() {
  while true; do
    proto_menu_header "CUENTAS HYSTERIA"
    menu_options \
      "[${BLUE}1${NC}] Crear cuenta" \
      "[${BLUE}2${NC}] Renovar" \
      "[${BLUE}3${NC}] Eliminar" \
      "[${BLUE}4${NC}] Listar" \
      "[${BLUE}5${NC}] Velocidades de subida/bajada" \
      "[${BLUE}6${NC}] Cambiar obfs" \
      "[${BLUE}0${NC}] Volver"
    read -rp "  ► Opción: " sub
    case "$sub" in
      1) add_hysteria ;; 2) extend_hysteria ;; 3) del_hysteria ;; 4) list_hysteria ;; 5) speed_hysteria ;; 6) change_obfs_hysteria ;;
      0|00) break ;; *) echo -e "${RED}Opción inválida.${NC}"; sleep 1 ;;
    esac
  done
}
hysteria2_accounts_menu() {
  while true; do
    proto_menu_header "CUENTAS HYSTERIA 2"
    menu_options \
      "[${BLUE}1${NC}] Crear cuenta" \
      "[${BLUE}2${NC}] Renovar" \
      "[${BLUE}3${NC}] Eliminar" \
      "[${BLUE}4${NC}] Listar" \
      "[${BLUE}5${NC}] Mostrar enlace" \
      "[${BLUE}6${NC}] Port hopping (UDP ${HY2_HOP_RANGE})" \
      "[${BLUE}0${NC}] Volver"
    read -rp "  ► Opción: " sub
    case "$sub" in
      1) add_hysteria2 ;; 2) extend_hysteria2 ;; 3) del_hysteria2 ;; 4) list_hysteria2 ;; 5) show_hysteria2 ;; 6) hy2_hop_toggle ;;
      0|00) break ;; *) echo -e "${RED}Opción inválida.${NC}"; sleep 1 ;;
    esac
  done
}
zivpn_accounts_menu() {
  while true; do
    proto_menu_header "CUENTAS ZIVPN"
    menu_options \
      "[${BLUE}1${NC}] Crear cuenta" \
      "[${BLUE}2${NC}] Renovar" \
      "[${BLUE}3${NC}] Eliminar" \
      "[${BLUE}4${NC}] Listar" \
      "[${BLUE}0${NC}] Volver"
    read -rp "  ► Opción: " sub
    case "$sub" in
      1) add_zivpn ;; 2) extend_zivpn ;; 3) del_zivpn ;; 4) list_zivpn ;;
      0|00) break ;; *) echo -e "${RED}Opción inválida.${NC}"; sleep 1 ;;
    esac
  done
}
tuic_accounts_menu() {
  while true; do
    proto_menu_header "CUENTAS TUIC"
    menu_options \
      "[${BLUE}1${NC}] Crear cuenta" \
      "[${BLUE}2${NC}] Renovar" \
      "[${BLUE}3${NC}] Eliminar" \
      "[${BLUE}4${NC}] Listar" \
      "[${BLUE}5${NC}] Mostrar enlace" \
      "[${BLUE}0${NC}] Volver"
    read -rp "  ► Opción: " sub
    case "$sub" in
      1) add_tuic ;; 2) extend_tuic ;; 3) del_tuic ;; 4) list_tuic ;; 5) show_tuic ;;
      0|00) break ;; *) echo -e "${RED}Opción inválida.${NC}"; sleep 1 ;;
    esac
  done
}
wireguard_accounts_menu() {
  while true; do
    proto_menu_header "PEERS WIREGUARD"
    menu_options \
      "[${BLUE}1${NC}] Crear peer" \
      "[${BLUE}2${NC}] Renovar" \
      "[${BLUE}3${NC}] Eliminar" \
      "[${BLUE}4${NC}] Listar" \
      "[${BLUE}5${NC}] Mostrar configuración del cliente" \
      "[${BLUE}0${NC}] Volver"
    read -rp "  ► Opción: " sub
    case "$sub" in
      1) add_wireguard ;; 2) extend_wireguard ;; 3) del_wireguard ;; 4) list_wireguard ;; 5) show_wireguard ;;
      0|00) break ;; *) echo -e "${RED}Opción inválida.${NC}"; sleep 1 ;;
    esac
  done
}
openvpn_accounts_menu() {
  while true; do
    proto_menu_header "CUENTAS OPENVPN"
    menu_options \
      "[${BLUE}1${NC}] Crear cuenta" \
      "[${BLUE}2${NC}] Renovar" \
      "[${BLUE}3${NC}] Eliminar" \
      "[${BLUE}4${NC}] Listar" \
      "[${BLUE}5${NC}] Mostrar archivo .ovpn" \
      "[${BLUE}6${NC}] Enlace de descarga (.ovpn)" \
      "[${BLUE}0${NC}] Volver"
    read -rp "  ► Opción: " sub
    case "$sub" in
      1) add_openvpn ;; 2) extend_openvpn ;; 3) del_openvpn ;; 4) list_openvpn ;; 5) show_openvpn ;; 6) link_openvpn ;;
      0|00) break ;; *) echo -e "${RED}Opción inválida.${NC}"; sleep 1 ;;
    esac
  done
}
ikev2_accounts_menu() {
  while true; do
    proto_menu_header "CUENTAS IKEv2"
    menu_options \
      "[${BLUE}1${NC}] Crear cuenta" \
      "[${BLUE}2${NC}] Renovar" \
      "[${BLUE}3${NC}] Eliminar" \
      "[${BLUE}4${NC}] Listar" \
      "[${BLUE}5${NC}] Mostrar datos de conexión" \
      "[${BLUE}0${NC}] Volver"
    read -rp "  ► Opción: " sub
    case "$sub" in
      1) add_ikev2 ;; 2) extend_ikev2 ;; 3) del_ikev2 ;; 4) list_ikev2 ;; 5) show_ikev2 ;;
      0|00) break ;; *) echo -e "${RED}Opción inválida.${NC}"; sleep 1 ;;
    esac
  done
}
openconnect_accounts_menu() {
  while true; do
    proto_menu_header "CUENTAS OPENCONNECT"
    menu_options \
      "[${BLUE}1${NC}] Crear cuenta" \
      "[${BLUE}2${NC}] Renovar" \
      "[${BLUE}3${NC}] Eliminar" \
      "[${BLUE}4${NC}] Listar" \
      "[${BLUE}5${NC}] Mostrar datos de conexión" \
      "[${BLUE}0${NC}] Volver"
    read -rp "  ► Opción: " sub
    case "$sub" in
      1) add_openconnect ;; 2) extend_openconnect ;; 3) del_openconnect ;; 4) list_openconnect ;; 5) show_openconnect ;;
      0|00) break ;; *) echo -e "${RED}Opción inválida.${NC}"; sleep 1 ;;
    esac
  done
}

# proto_menu_item <n> <clave> <etiqueta> — opción con marca de instalado
# (● azul) o no instalado (○ y "no instalado").
proto_menu_item() {
  local n="$1" key="$2" label="$3"
  if proto_is_installed "$key"; then
    printf '[%b%s%b] %b●%b %b%s%b' "$BLUE" "$n" "$NC" "$BLUE" "$NC" "$WHITE" "$label" "$NC"
  else
    printf '[%b%s%b] ○ %b%s%b %b(no instalado)%b' "$BLUE" "$n" "$NC" "$WHITE" "$label" "$NC" "$YELLOW" "$NC"
  fi
}
accounts_menu() {
  while true; do
    clear; menu_title "CUENTAS POR PROTOCOLO"
    local -a acc_items=(
      "$(proto_menu_item 01 ssh "SSH (WS, SSL, SlowDNS, BadVPN)")"
      "$(proto_menu_item 02 xray "Xray (VLESS · VMess · Trojan)")"
      "$(proto_menu_item 03 hysteria "Hysteria")"
      "$(proto_menu_item 04 hysteria2 "Hysteria 2")"
      "$(proto_menu_item 05 zivpn "ZiVPN")"
      "$(proto_menu_item 06 tuic "TUIC")"
      "$(proto_menu_item 07 wireguard "WireGuard")"
      "$(proto_menu_item 08 openvpn "OpenVPN")"
      "$(proto_menu_item 09 ikev2 "IKEv2")"
      "$(proto_menu_item 10 openconnect "OpenConnect")"
      "[${BLUE}11${NC}] MTProto · NaïveProxy · Snell · Brook"
      "[${BLUE}00${NC}] Volver"
    )
    menu_options "${acc_items[@]}"
    read -rp "  ► Opción: " sub
    case "$sub" in
      1|01) ssh_accounts_menu ;;
      2|02) xray_accounts_menu ;;
      3|03) hysteria_accounts_menu ;;
      4|04) hysteria2_accounts_menu ;;
      5|05) zivpn_accounts_menu ;;
      6|06) tuic_accounts_menu ;;
      7|07) wireguard_accounts_menu ;;
      8|08) openvpn_accounts_menu ;;
      9|09) ikev2_accounts_menu ;;
      10) openconnect_accounts_menu ;;
      11) niche_menu ;;
      0|00) break ;;
      *) echo -e "${RED}Opción inválida.${NC}"; sleep 1 ;;
    esac
  done
}
backup_menu() {
  clear; menu_title "RESPALDOS"
  menu_options \
    "[${BLUE}1${NC}] Crear respaldo de la configuración" \
    "[${BLUE}2${NC}] Restaurar un respaldo" \
    "[${BLUE}0${NC}] Volver"
  read -rp "  ► Opción: " sub
  case "$sub" in
    1) backup_snapshot ;; 2) restore_snapshot ;; 0|00) ;;
    *) echo -e "${RED}Opción inválida.${NC}"; sleep 1 ;;
  esac
}


# update_panel — Actualización automática desde main (opción 11).
# Flujo: respaldo -> descargar main (commit fijado + SHA-256) ->
# instalar sin prompts conservando dominio/nameserver/obfs ->
# restaurar clientes Xray -> verificar salud -> si falla, revertir.
update_panel() {
  clear; menu_title "ACTUALIZAR PANEL"
  local repo="Gh0stDeveloper/Nexora-Tunnel" branch="main"
  local domain ns obfs head sha tmp archive backup log
  domain="$(cat /etc/nexora-tunnel/deekayvpn/domain.txt 2>/dev/null || true)"
  ns="$(cat /etc/nexora-tunnel/deekayvpn/slowdns_ns.txt 2>/dev/null || true)"
  obfs="$(jq -r '.obfs // empty' /etc/hysteria1/config.json 2>/dev/null || true)"
  if [[ -z "$domain" || -z "$ns" ]]; then
    echo -e "  ${RED}No se encontró dominio o nameserver actual; actualización cancelada sin tocar nada.${NC}"
    pause_return; return
  fi
  echo -e "  ${WHITE}Actualizando desde ${branch} de ${repo}...${NC}"
  echo -e "  ${WHITE}Dominio: ${domain} · Nameserver: ${ns}${NC}"
  echo
  # 1. Respaldo previo (config, cuentas, claves, panel).
  backup="/root/backup-pre-update/backup-$(date +%Y%m%d%H%M%S).tgz"
  mkdir -p /root/backup-pre-update
  echo -e "  ${WHITE}[1/5] Respaldo previo...${NC}"
  if ! tar -czf "$backup" /etc/xray /etc/nexora-tunnel /opt/nexora-tunnel 2>/dev/null; then
    echo -e "  ${RED}El respaldo falló; actualización cancelada sin tocar nada.${NC}"
    pause_return; return
  fi
  # 2. Resolver el commit actual de main y descargar su tarball.
  echo -e "  ${WHITE}[2/5] Descargando la versión de ${branch}...${NC}"
  head="$(curl -fsSL --max-time 30 "https://api.github.com/repos/${repo}/commits/${branch}" | jq -r '.sha // empty')"
  if [[ ! "$head" =~ ^[0-9a-f]{40}$ ]]; then
    echo -e "  ${RED}No se pudo consultar ${branch} en GitHub; no se tocó nada.${NC}"
    pause_return; return
  fi
  tmp="$(mktemp -d /tmp/nexora-self-update.XXXXXX)"
  archive="$tmp/update.tar.gz"; log="/root/nexora-self-update.log"
  if ! curl -fsSL --retry 3 --max-time 300 \
      "https://codeload.github.com/${repo}/tar.gz/${head}" -o "$archive"; then
    echo -e "  ${RED}La descarga falló; no se tocó nada.${NC}"
    rm -rf "$tmp"; pause_return; return
  fi
  sha="$(sha256sum "$archive" | awk '{print $1}')"
  tar -xzf "$archive" -C "$tmp" || { rm -rf "$tmp"; pause_return; return; }
  local pkg
  pkg="$(find "$tmp" -maxdepth 2 -name beta-install.sh -printf '%h\n' | head -1)"
  if [[ -z "$pkg" ]]; then
    echo -e "  ${RED}El paquete descargado no es válido; no se tocó nada.${NC}"
    rm -rf "$tmp"; pause_return; return
  fi
  # 3. Instalar sin prompts: dominio y SlipStream por stdin,
  #    nameserver y obfs por entorno. Sin tty no pregunta Reality/obfs.
  echo -e "  ${WHITE}[3/5] Instalando ${head:0:8} (puede tardar varios minutos)...${NC}"
  local ok=1
  printf '%s\nN\n' "$domain" | \
    NEXORA_TUNNEL_BETA_ACK=ACEPTO_BETA_PRIVADA \
    NEXORA_TUNNEL_BETA_REF="$head" \
    NEXORA_TUNNEL_BETA_ARCHIVE_SHA256="$sha" \
    NEXORA_TUNNEL_SLOWDNS_NS="$ns" \
    OBFS="$obfs" \
    bash "$pkg/beta-install.sh" >"$log" 2>&1 || ok=0
  # WireGuard puede abortar si la interfaz ya existe: un reintento.
  if [[ "$ok" == 0 ]] && grep -qi 'wg syncconf\|Address=' "$log"; then
    systemctl stop wg-quick@wg0 2>/dev/null || true
    ip link del wg0 2>/dev/null || true
    ok=1
    printf '%s\nN\n' "$domain" | \
      NEXORA_TUNNEL_BETA_ACK=ACEPTO_BETA_PRIVADA \
      NEXORA_TUNNEL_BETA_REF="$head" \
      NEXORA_TUNNEL_BETA_ARCHIVE_SHA256="$sha" \
      NEXORA_TUNNEL_SLOWDNS_NS="$ns" \
      OBFS="$obfs" \
      bash "$pkg/beta-install.sh" >>"$log" 2>&1 || ok=0
  fi
  # 4. Restaurar clientes Xray (el instalador regenera la config).
  if [[ "$ok" == 1 ]]; then
    echo -e "  ${WHITE}[4/5] Restaurando cuentas y verificando...${NC}"
    local xbak="$tmp/xray-backup"
    mkdir -p "$xbak"
    tar -xzf "$backup" -C "$xbak" etc/xray/config.json 2>/dev/null || true
    if [[ -s "$xbak/etc/xray/config.json" ]] && command -v jq >/dev/null; then
      local merged="$tmp/config-merged.json"
      if jq -s '
        .[0] as $old | .[1] |
        .inbounds |= map(. as $in |
          ($old.inbounds[]? | select(.tag == $in.tag) | .settings.clients // .settings.users // empty) as $clients |
          if $clients and ($clients | length) > 0 then
            if .settings.clients then .settings.clients = $clients
            elif .settings.users then .settings.users = $clients
            else . end
          else . end)
      ' "$xbak/etc/xray/config.json" /etc/xray/config.json > "$merged" 2>/dev/null \
         && jq empty "$merged" 2>/dev/null; then
        install -m 600 "$merged" /etc/xray/config.json
      fi
    fi
    systemctl restart xray 2>/dev/null || true
  fi
  # 5. Salud: xray activo, config válida, menú presente, sin failed críticos.
  local healthy=0
  if [[ "$ok" == 1 ]] \
     && systemctl is-active --quiet xray \
     && [[ -x /usr/local/bin/menu ]] \
     && /usr/local/bin/xray run -test -config /etc/xray/config.json >/dev/null 2>&1; then
    healthy=1
  fi
  rm -rf "$tmp"
  if [[ "$healthy" == 1 ]]; then
    echo -e "  ${WHITE}[5/5] ✔ Panel actualizado a ${head:0:8}. Cuentas, dominio y certificado conservados.${NC}"
    echo -e "  ${WHITE}Respaldo previo: ${backup}${NC}"
  else
    echo -e "  ${RED}La actualización no pasó la verificación; revirtiendo al respaldo...${NC}"
    tar -xzf "$backup" -C / 2>/dev/null || true
    systemctl restart xray haproxy nginx sslh stunnel4 squid server-sldns 2>/dev/null || true
    echo -e "  ${YELLOW}Revertido. Detalle del fallo en ${log}${NC}"
  fi
  pause_return
}

# La IP pública se consulta una sola vez por sesión del menú (antes se
# pedía a icanhazip en cada redibujado de la cabecera: hasta 2 s de espera
# por vuelta). server_ip devuelve el valor guardado.
NEXORA_PUBLIC_IP="$(server_ip)"

while true; do
  clear; draw_header; echo
  echo -e "  ${BOLD}${BLUE}CLIENTES${NC}"
  menu_options \
    "[${BLUE}01${NC}] Nuevo cliente" \
    "[${BLUE}02${NC}] Clientes" \
    "[${BLUE}03${NC}] Cuentas por protocolo" \
    "[${BLUE}04${NC}] Conexiones activas"
  echo
  echo -e "  ${BOLD}${BLUE}SERVIDOR${NC}"
  menu_options \
    "[${BLUE}05${NC}] Servicios" \
    "[${BLUE}06${NC}] Instalar protocolos" \
    "[${BLUE}07${NC}] Configuración" \
    "[${BLUE}08${NC}] Respaldos" \
    "[${BLUE}09${NC}] Utilidades" \
    "[${BLUE}10${NC}] Reiniciar servidor" \
    "[${BLUE}11${NC}] Actualizar panel" \
    "[${RED}00${NC}] Salir"
  read -rp "  ► Selecciona una opción: " opt
  case "$opt" in
    1|01) client_create ;;
    2|02) clients_menu ;;
    3|03) accounts_menu ;;
    4|04) online_users ;;
    5|05) services_menu ;;
    6|06) install_protocols_menu ;;
    7|07) advanced_menu ;;
    8|08) backup_menu ;;
    9|09) utilities_menu ;;
    10) clear; read -rp "¿Reiniciar el servidor ahora? [y/N]: " ans; [[ "$ans" =~ ^[Yy]$ ]] && reboot ;;
    11) update_panel ;;
    0|00) clear; exit 0 ;;
    *) echo -e "${RED}Opción inválida.${NC}"; sleep 1;;
  esac
done
