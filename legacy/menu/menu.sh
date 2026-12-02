#!/bin/bash
# hextunnel-version: 1.1.0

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
NC='\033[0m' # No Color
BOLD='\033[1m'

DOMAIN=$(cat /etc/deekayvpn/domain.txt 2>/dev/null || curl -4 -s --max-time 2 https://ipv4.icanhazip.com)
SLIPSTREAM_DOMAIN=$(cat /etc/deekayvpn/slipstream_domain.txt 2>/dev/null || echo "No configurado")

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
SSH_LIMIT_DB="/etc/deekayvpn/ssh_limits.txt"
mkdir -p /etc/deekayvpn 2>/dev/null || true
touch "$SSH_LIMIT_DB" 2>/dev/null || true

# --- Utility Functions ---
# --- Panel helpers (Worker A: auditoria Porno-OS) ---
valid_username() { [[ "$1" =~ ^[A-Za-z][A-Za-z0-9_.-]{2,31}$ ]]; }
valid_days() { [[ "$1" =~ ^[0-9]+$ ]] && (( $1 > 0 )); }
valid_domain() { [[ "$1" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]] && [[ "$1" != *..* ]]; }
SSH_LIMIT_TSV="/etc/hextunnel/ssh-limits.tsv"
SSH_REGISTRY="/etc/deekayvpn/ssh_accounts.txt"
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
  mkdir -p /etc/hextunnel /etc/deekayvpn 2>/dev/null || true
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
  mkdir -p /etc/deekayvpn 2>/dev/null || true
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
  ps -eo args= 2>/dev/null | awk -v u="$1" '{ line=$0; sub(/^[[:space:]]+/, "", line); if (index(line, "sshd: " u "@") == 1) n++ } END { print n+0 }'
}

# --- Límites por protocolo (ACC-H7) ---
# Almacén canónico: un TSV por protocolo en /etc/hextunnel/, modo 600,
# formato `usuario<TAB>máximo` (0 o ausente = sin límite). SSH conserva
# ssh-limits.tsv. Trojan vive en la configuración Xray (inbound
# "trojan-ws" en /etc/xray/config.json, registro /etc/xray/trojan.txt):
# comparte xray-limits.tsv y su detección. Crear agrega la fila con el
# máximo por defecto 1; eliminar la quita.
XRAY_LIMIT_TSV="/etc/hextunnel/xray-limits.tsv"
HYST_LIMIT_TSV="/etc/hextunnel/hysteria-limits.tsv"
HYST2_LIMIT_TSV="/etc/hextunnel/hysteria2-limits.tsv"
ZIVPN_LIMIT_TSV="/etc/hextunnel/zivpn-limits.tsv"
TUIC_LIMIT_TSV="/etc/hextunnel/tuic-limits.tsv"
HEXTUNNEL_LIMITS_LOCK="/run/lock/hextunnel-limits.lock"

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
  ) 9>"$HEXTUNNEL_LIMITS_LOCK"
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
  ) 9>"$HEXTUNNEL_LIMITS_LOCK"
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
WG_LIMIT_TSV="/etc/hextunnel/wireguard-limits.tsv"
OVPN_LIMIT_TSV="/etc/hextunnel/openvpn-limits.tsv"
IKEV2_LIMIT_TSV="/etc/hextunnel/ikev2-limits.tsv"
OCSERV_LIMIT_TSV="/etc/hextunnel/openconnect-limits.tsv"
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
# El bloqueo se toma con hextunnel_lock_acquire y se libera SIEMPRE al
# salir de la función que lo tomó, mediante una trampa RETURN puesta por
# esa función justo después de adquirirlo. Nunca se anida un bloqueo del
# mismo archivo; el bloqueo de límites es un archivo distinto.
hextunnel_lock_acquire() {
  local lock="$1"
  [[ -z "${HEXTUNNEL_LOCK_FD:-}" ]] || return 1
  exec {HEXTUNNEL_LOCK_FD}>"$lock" 2>/dev/null || return 1
  flock -w 30 "$HEXTUNNEL_LOCK_FD" 2>/dev/null || {
    exec {HEXTUNNEL_LOCK_FD}>&- 2>/dev/null || true
    unset HEXTUNNEL_LOCK_FD
    return 1
  }
  return 0
}
hextunnel_lock_release() {
  [[ -n "${HEXTUNNEL_LOCK_FD:-}" ]] || return 0
  exec {HEXTUNNEL_LOCK_FD}>&- 2>/dev/null || true
  unset HEXTUNNEL_LOCK_FD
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
# HEXTUNNEL_BACKUP_DIR permite redirigir el destino (pruebas); por
# defecto /root. Restaurar con:
#   tar -xzf /root/hextunnel_backup_<fecha>.tar.gz -C /
# y luego reiniciar los servicios (ver restore_snapshot).
backup_snapshot_quiet() {
  local out="${HEXTUNNEL_BACKUP_DIR:-/root}/hextunnel_backup_$(date +%Y%m%d%H%M%S).tar.gz"
  local -a dirs=()
  local d
  for d in /etc/ssh /etc/stunnel /etc/squid /etc/hysteria /etc/hysteria1 /etc/hysteria2 /etc/tuic /etc/wireguard /etc/openvpn /etc/ipsec.d /etc/ocserv /etc/hextunnel /etc/zivpn /etc/slowdns /etc/deekayvpn /etc/systemd/system/ws-proxy@.service /etc/xray; do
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
  local marker="/etc/deekayvpn/.db3_migrated" db tmp malformed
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
server_ip() { curl -4 -s --max-time 2 https://ipv4.icanhazip.com 2>/dev/null || hostname -I | awk '{print $1}'; }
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
  hextunnel_lock_acquire /run/lock/zivpn-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de ZiVPN (otro proceso la está usando).${NC}"; pause_return; return; }
  trap 'hextunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  _ztmp=$(mktemp "${ZIVPN_CONFIG}.XXXXXX.json") || { echo -e "${RED}Error: no se pudo crear el archivo temporal.${NC}"; pause_return; return; }
  if jq --arg p "$new_pass" '.auth.config += [$p]' "$ZIVPN_CONFIG" > "$_ztmp" 2>/dev/null && atomic_install_json "$_ztmp" "$ZIVPN_CONFIG"; then
    if atomic_append_db "$ZIVPN_USER_DB" "$new_pass $new_pass $exp_date"; then
      zivpn_limit_set "$new_pass" "$_limit"
      systemctl restart zivpn.service 2>/dev/null || echo -e "${YELLOW}Advertencia: no se pudo reiniciar zivpn; la cuenta quedó guardada pero el servicio no la ha cargado.${NC}"
      echo -e "\n${BLUE}✔ Usuario ZiVPN agregado. Expira: $exp_date${NC}"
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
  hextunnel_lock_acquire /run/lock/zivpn-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de ZiVPN.${NC}"; pause_return; return; }
  trap 'hextunnel_lock_release' RETURN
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
  hextunnel_lock_acquire /run/lock/zivpn-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de ZiVPN.${NC}"; pause_return; return; }
  trap 'hextunnel_lock_release' RETURN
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
  hextunnel_lock_acquire /run/lock/wireguard-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de WireGuard.${NC}"; pause_return; return; }
  trap 'hextunnel_lock_release' RETURN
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
      echo -e "\n${BLUE}✔ Peer WireGuard agregado. Expira: $exp_date${NC}"
      echo -e "${BLUE}--- Configuración del cliente (copiar tal cual) ---${NC}"
      cat "$WG_CLIENTS_DIR/$new_user.conf"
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
  [[ -s "$WG_USER_DB" ]] || { echo -e "${RED}No hay peers WireGuard.${NC}"; pause_return; return; }
  awk '{print " [" NR "] Usuario: " $1 " | IP: " $2 " | Exp: " $3}' "$WG_USER_DB"
  read -rp " ID a eliminar: " del_id
  [[ "$del_id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  total=$(wc -l < "$WG_USER_DB")
  (( del_id >= 1 && del_id <= total )) || { echo -e "${RED}ID fuera de rango.${NC}"; pause_return; return; }
  del_user=$(awk -v id="$del_id" 'NR==id{print $1}' "$WG_USER_DB")
  hextunnel_lock_acquire /run/lock/wireguard-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de WireGuard.${NC}"; pause_return; return; }
  trap 'hextunnel_lock_release' RETURN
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
  hextunnel_lock_acquire /run/lock/wireguard-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de WireGuard.${NC}"; pause_return; return; }
  trap 'hextunnel_lock_release' RETURN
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
show_wireguard() {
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
  else
    echo -e "${RED}Error: no se encontró la configuración guardada de $show_user.${NC}"
  fi
  pause_return
}
add_openvpn() {
  local new_user days exp_date _limit _snap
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
  hextunnel_lock_acquire /run/lock/openvpn-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de OpenVPN.${NC}"; pause_return; return; }
  trap 'hextunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  if /usr/local/bin/ovpn-make-client "$new_user" 2>/dev/null; then
    if atomic_append_db "$OVPN_USER_DB" "$new_user $new_user $exp_date"; then
      openvpn_limit_set "$new_user" "$_limit"
      echo -e "\n${BLUE}✔ Cuenta OpenVPN agregada. Expira: $exp_date${NC}"
      echo -e "${YELLOW}Archivos del cliente: $OVPN_CLIENTS_DIR/$new_user-tcp.ovpn y $new_user-udp.ovpn${NC}"
      echo -e "Ver el contenido con: Mostrar archivo .ovpn"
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
  [[ -s "$OVPN_USER_DB" ]] || { echo -e "${RED}No hay cuentas OpenVPN.${NC}"; pause_return; return; }
  awk '{print " [" NR "] Usuario: " $1 " | Exp: " $3}' "$OVPN_USER_DB"
  read -rp " ID a eliminar: " del_id
  [[ "$del_id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  total=$(wc -l < "$OVPN_USER_DB")
  (( del_id >= 1 && del_id <= total )) || { echo -e "${RED}ID fuera de rango.${NC}"; pause_return; return; }
  del_user=$(awk -v id="$del_id" 'NR==id{print $1}' "$OVPN_USER_DB")
  hextunnel_lock_acquire /run/lock/openvpn-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de OpenVPN.${NC}"; pause_return; return; }
  trap 'hextunnel_lock_release' RETURN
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
  hextunnel_lock_acquire /run/lock/openvpn-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de OpenVPN.${NC}"; pause_return; return; }
  trap 'hextunnel_lock_release' RETURN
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
add_ikev2() {
  local new_user new_pass days exp_date _limit _snap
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
  hextunnel_lock_acquire /run/lock/ikev2-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de IKEv2.${NC}"; pause_return; return; }
  trap 'hextunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  if atomic_append_db "$IKEV2_USER_DB" "$new_user $new_pass $exp_date"; then
    ikev2_limit_set "$new_user" "$_limit"
    /usr/local/bin/ikev2-sync 2>/dev/null || echo -e "${YELLOW}Advertencia: no se pudo aplicar ikev2-sync; la cuenta quedó guardada pero strongSwan no la ha cargado.${NC}"
    echo -e "\n${BLUE}✔ Cuenta IKEv2 agregada. Expira: $exp_date${NC}"
    echo -e "${BLUE}--- Configuración en el teléfono (VPN nativa, sin app) ---${NC}"
    echo -e " Tipo: IKEv2\n Servidor: $DOMAIN\n Usuario: $new_user\n Contraseña: $new_pass"
  else
    echo -e "${RED}Error: no se pudo actualizar la base de usuarios de IKEv2.${NC}"
  fi
  pause_return
}
del_ikev2() {
  local del_id del_user total _snap
  [[ -s "$IKEV2_USER_DB" ]] || { echo -e "${RED}No hay cuentas IKEv2.${NC}"; pause_return; return; }
  awk '{print " [" NR "] Usuario: " $1 " | Exp: " $3}' "$IKEV2_USER_DB"
  read -rp " ID a eliminar: " del_id
  [[ "$del_id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  total=$(wc -l < "$IKEV2_USER_DB")
  (( del_id >= 1 && del_id <= total )) || { echo -e "${RED}ID fuera de rango.${NC}"; pause_return; return; }
  del_user=$(awk -v id="$del_id" 'NR==id{print $1}' "$IKEV2_USER_DB")
  hextunnel_lock_acquire /run/lock/ikev2-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de IKEv2.${NC}"; pause_return; return; }
  trap 'hextunnel_lock_release' RETURN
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
  hextunnel_lock_acquire /run/lock/ikev2-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de IKEv2.${NC}"; pause_return; return; }
  trap 'hextunnel_lock_release' RETURN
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
  hextunnel_lock_acquire /run/lock/openconnect-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de OpenConnect.${NC}"; pause_return; return; }
  trap 'hextunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  if atomic_append_db "$OCSERV_USER_DB" "$new_user $new_pass $exp_date"; then
    openconnect_limit_set "$new_user" "$_limit"
    /usr/local/bin/ocserv-sync 2>/dev/null || echo -e "${YELLOW}Advertencia: no se pudo aplicar ocserv-sync; la cuenta quedó guardada pero ocserv no la ha cargado.${NC}"
    echo -e "\n${BLUE}✔ Cuenta OpenConnect agregada. Expira: $exp_date${NC}"
    echo -e "${BLUE}--- Configuración del cliente (OpenConnect / AnyConnect) ---${NC}"
    echo -e " Servidor: $DOMAIN:8447\n Usuario: $new_user\n Contraseña: $new_pass"
  else
    echo -e "${RED}Error: no se pudo actualizar la base de usuarios de OpenConnect.${NC}"
  fi
  pause_return
}
del_openconnect() {
  local del_id del_user total _snap
  [[ -s "$OCSERV_USER_DB" ]] || { echo -e "${RED}No hay cuentas OpenConnect.${NC}"; pause_return; return; }
  awk '{print " [" NR "] Usuario: " $1 " | Exp: " $3}' "$OCSERV_USER_DB"
  read -rp " ID a eliminar: " del_id
  [[ "$del_id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  total=$(wc -l < "$OCSERV_USER_DB")
  (( del_id >= 1 && del_id <= total )) || { echo -e "${RED}ID fuera de rango.${NC}"; pause_return; return; }
  del_user=$(awk -v id="$del_id" 'NR==id{print $1}' "$OCSERV_USER_DB")
  hextunnel_lock_acquire /run/lock/openconnect-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de OpenConnect.${NC}"; pause_return; return; }
  trap 'hextunnel_lock_release' RETURN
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
  hextunnel_lock_acquire /run/lock/openconnect-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de OpenConnect.${NC}"; pause_return; return; }
  trap 'hextunnel_lock_release' RETURN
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
  hextunnel_lock_acquire /run/lock/hysteria-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de Hysteria.${NC}"; pause_return; return; }
  trap 'hextunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  _ztmp=$(mktemp "${HYST_CONFIG}.XXXXXX.json") || { echo -e "${RED}Error: no se pudo crear el archivo temporal.${NC}"; pause_return; return; }
  if jq --arg p "$new_pass" '.inbounds[0].users += [{"auth_str": $p}]' "$HYST_CONFIG" > "$_ztmp" 2>/dev/null && atomic_install_json "$_ztmp" "$HYST_CONFIG"; then
    if atomic_append_db "$HYST_USER_DB" "$new_pass $new_pass $exp_date"; then
      hysteria_limit_set "$new_pass" "$_limit"
      systemctl restart hysteria-server 2>/dev/null || echo -e "${YELLOW}Advertencia: no se pudo reiniciar hysteria; la cuenta quedó guardada pero el servicio no la ha cargado.${NC}"
      echo -e "\n${BLUE}✔ Usuario Hysteria agregado. Expira: $exp_date${NC}"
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
  hextunnel_lock_acquire /run/lock/hysteria-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de Hysteria.${NC}"; pause_return; return; }
  trap 'hextunnel_lock_release' RETURN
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
  hextunnel_lock_acquire /run/lock/hysteria-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de Hysteria.${NC}"; pause_return; return; }
  trap 'hextunnel_lock_release' RETURN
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
            hextunnel_lock_acquire /run/lock/hysteria-config.lock || { echo -e "\n${RED}Error: no se pudo bloquear la configuración de Hysteria.${NC}"; pause_return; return; }
            trap 'hextunnel_lock_release' RETURN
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
    current_obfs=$(jq -r '.inbounds[0].obfs' "$HYST_CONFIG" 2>/dev/null || echo "HexTunnel")
    echo -e " Obfs Actual: ${YELLOW}${current_obfs}${NC}\n"
    read -rp " Ingresa Nuevo Obfs: " new_obfs
    if [ -n "$new_obfs" ]; then
        if [[ "$new_obfs" == "$current_obfs" ]]; then
            echo -e "\n${YELLOW}Sin cambios: el obfs ya es ese.${NC}"
        else
            hextunnel_lock_acquire /run/lock/hysteria-config.lock || { echo -e "\n${RED}Error: no se pudo bloquear la configuración de Hysteria.${NC}"; pause_return; return; }
            trap 'hextunnel_lock_release' RETURN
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
print_hysteria2_link() {
  local user="$1" token="$2" encoded_token encoded_obfs insecure
  encoded_token=$(jq -nr --arg v "$token" '$v|@uri')
  encoded_obfs=$(jq -nr --arg v "$(jq -r '.obfs.salamander.password' "$HYST2_CONFIG")" '$v|@uri')
  insecure="1"
  echo "hysteria2://${encoded_token}@${DOMAIN}:${HYST2_PORT}?insecure=${insecure}&sni=${DOMAIN}&obfs=salamander&obfs-password=${encoded_obfs}#${user}-HY2"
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
    hextunnel_lock_acquire /run/lock/hysteria2-config.lock || { echo -e "\n${RED}Error: no se pudo bloquear la base de Hysteria 2.${NC}"; pause_return; return; }
    trap 'hextunnel_lock_release' RETURN
    _h2_snap=$(backup_snapshot_quiet) || { echo -e "\n${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
    echo -e "Respaldo previo: ${_h2_snap} (restaurar: tar -xzf ${_h2_snap} -C /)"
    if ! atomic_append_db "$HYST2_USER_DB" "$user $token $exp"; then
        echo -e "\n${RED}Error: no se pudo guardar la cuenta Hysteria 2.${NC}"; pause_return; return
    fi
    hysteria2_limit_set "$user" "$_h2_limit"
    echo -e "\n${BLUE}✔ Cuenta Hysteria 2 creada.${NC}\nUsuario: $user\nToken: $token\nExpira: $exp\n"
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
    hextunnel_lock_acquire /run/lock/hysteria2-config.lock || { echo -e "\n${RED}Error: no se pudo bloquear la base de Hysteria 2.${NC}"; pause_return; return; }
    trap 'hextunnel_lock_release' RETURN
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
    hextunnel_lock_acquire /run/lock/hysteria2-config.lock || { echo -e "\n${RED}Error: no se pudo bloquear la base de Hysteria 2.${NC}"; pause_return; return; }
    trap 'hextunnel_lock_release' RETURN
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
    hextunnel_lock_acquire /run/lock/tuic-config.lock || { echo -e "\n${RED}Error: no se pudo bloquear la base de TUIC.${NC}"; pause_return; return; }
    trap 'hextunnel_lock_release' RETURN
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
    echo -e "\n${BLUE}✔ Cuenta TUIC creada.${NC}\nUsuario: $user\nUUID: $uuid\nContraseña: $password\nExpira: $exp\n"
    print_tuic_link "$user" "$uuid" "$password"
    pause_return
}
del_tuic() {
    clear
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    echo -e "                 ${BOLD}ELIMINAR USUARIO TUIC${NC}"
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    [ -s "$TUIC_USER_DB" ] || { echo "No se encontraron usuarios TUIC."; pause_return; return; }
    nl -w2 -s'. ' "$TUIC_USER_DB"
    read -rp " ID de usuario a eliminar: " id
    [[ "$id" =~ ^[0-9]+$ ]] || { echo -e "\n${RED}ID inválido.${NC}"; pause_return; return; }
    user=$(sed -n "${id}p" "$TUIC_USER_DB" | awk '{print $1}')
    [ -n "$user" ] || { echo -e "\n${RED}ID no encontrado.${NC}"; pause_return; return; }
    del_line=$(sed -n "${id}p" "$TUIC_USER_DB")
    hextunnel_lock_acquire /run/lock/tuic-config.lock || { echo -e "\n${RED}Error: no se pudo bloquear la base de TUIC.${NC}"; pause_return; return; }
    trap 'hextunnel_lock_release' RETURN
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
    hextunnel_lock_acquire /run/lock/tuic-config.lock || { echo -e "\n${RED}Error: no se pudo bloquear la base de TUIC.${NC}"; pause_return; return; }
    trap 'hextunnel_lock_release' RETURN
    _tuic_snap=$(backup_snapshot_quiet) || { echo -e "\n${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
    echo -e "Respaldo previo: ${_tuic_snap} (restaurar: tar -xzf ${_tuic_snap} -C /)"
    if ! tuic_atomic_update_db_line_expiry "$TUIC_USER_DB" "$id" "$new_exp"; then
        echo -e "\n${RED}Error: no se pudo renovar el usuario TUIC.${NC}"; pause_return; return
    fi
    echo -e "\n${BLUE}✔ Usuario TUIC renovado hasta $new_exp.${NC}"
    pause_return
}
list_tuic() {
    clear
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    echo -e "                 ${BOLD}LISTA DE USUARIOS TUIC${NC}"
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    if [ -s "$TUIC_USER_DB" ]; then nl -w2 -s'. ' "$TUIC_USER_DB"; else echo "No se encontraron usuarios."; fi
    pause_return
}
show_tuic() {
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
  [[ -s "$MTPROTO_SECRET_FILE" ]] || { echo -e "${RED}MTProto no está instalado o no tiene secreto.${NC}"; pause_return; return; }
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
  hextunnel_lock_acquire /run/lock/mtproto-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de MTProto.${NC}"; pause_return; return; }
  trap 'hextunnel_lock_release' RETURN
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
  hextunnel_lock_acquire /run/lock/naiveproxy-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de NaïveProxy.${NC}"; pause_return; return; }
  trap 'hextunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  if atomic_append_db "$NAIVE_USER_DB" "$new_user $new_pass $exp_date" && rebuild_naiveproxy_caddyfile; then
    systemctl restart naiveproxy.service 2>/dev/null || echo -e "${YELLOW}Advertencia: no se pudo reiniciar naiveproxy; la cuenta quedó guardada pero el servicio no la ha cargado.${NC}"
    echo -e "\n${BLUE}✔ Cuenta NaïveProxy agregada. Expira: $exp_date${NC}"
    echo -e " Usuario: ${YELLOW}${new_user}${NC}\n Contraseña (visible): ${YELLOW}${new_pass}${NC}"
    echo " URL de proxy: https://${new_user}:${new_pass}@${DOMAIN}:${NAIVE_PORT}"
  else
    echo -e "${RED}Error: no se pudo actualizar NaïveProxy (se conserva la configuración anterior).${NC}"
  fi
  pause_return
}

del_naiveproxy() {
  local del_id del_user total _snap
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
  hextunnel_lock_acquire /run/lock/naiveproxy-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de NaïveProxy.${NC}"; pause_return; return; }
  trap 'hextunnel_lock_release' RETURN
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
  hextunnel_lock_acquire /run/lock/naiveproxy-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de NaïveProxy.${NC}"; pause_return; return; }
  trap 'hextunnel_lock_release' RETURN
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
  [[ -s "$SNELL_CONFIG" ]] || { echo -e "${RED}Snell no está instalado.${NC}"; pause_return; return; }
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
  hextunnel_lock_acquire /run/lock/snell-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de Snell.${NC}"; pause_return; return; }
  trap 'hextunnel_lock_release' RETURN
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
  hextunnel_lock_acquire /run/lock/brook-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de Brook.${NC}"; pause_return; return; }
  trap 'hextunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  if atomic_append_db "$BROOK_USER_DB" "$new_user $new_pass $exp_date"; then
    systemctl restart brook-server.service 2>/dev/null || echo -e "${YELLOW}Advertencia: no se pudo reiniciar brook-server; la cuenta quedó guardada pero el servicio no la ha cargado.${NC}"
    echo -e "\n${BLUE}✔ Cuenta Brook agregada. Expira: $exp_date${NC}"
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
  [[ -s "$BROOK_USER_DB" ]] || { echo -e "${RED}No hay cuentas Brook.${NC}"; pause_return; return; }
  awk '{print " [" NR "] Usuario: " $1 " | Exp: " $3}' "$BROOK_USER_DB"
  read -rp " ID a eliminar: " del_id
  [[ "$del_id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  del_user=$(awk -v id="$del_id" 'NR==id{print $1}' "$BROOK_USER_DB")
  [[ -n "$del_user" ]] || { echo -e "${RED}ID no encontrado.${NC}"; pause_return; return; }
  hextunnel_lock_acquire /run/lock/brook-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de Brook.${NC}"; pause_return; return; }
  trap 'hextunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  if atomic_remove_db_line "$BROOK_USER_DB" "$del_id"; then
    if [[ -s "$BROOK_USER_DB" ]]; then
      systemctl restart brook-server.service 2>/dev/null || echo -e "${YELLOW}Advertencia: no se pudo reiniciar brook-server.${NC}"
    else
      systemctl stop brook-server.service 2>/dev/null || true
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
  hextunnel_lock_acquire /run/lock/brook-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de Brook.${NC}"; pause_return; return; }
  trap 'hextunnel_lock_release' RETURN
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
  hextunnel_lock_acquire /run/lock/brook-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de Brook.${NC}"; pause_return; return; }
  trap 'hextunnel_lock_release' RETURN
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
    echo -e "  [${BLUE}1${NC}] Mostrar enlace y secreto MTProto"
    echo -e "  [${BLUE}2${NC}] Regenerar secreto MTProto"
    echo -e "  NaïveProxy (usuario/contraseña, TCP 8445):"
    echo -e "  [${BLUE}3${NC}] Agregar cuenta NaïveProxy"
    echo -e "  [${BLUE}4${NC}] Eliminar cuenta NaïveProxy"
    echo -e "  [${BLUE}5${NC}] Renovar cuenta NaïveProxy"
    echo -e "  [${BLUE}6${NC}] Listar cuentas NaïveProxy"
    echo -e "  [${BLUE}7${NC}] Mostrar datos de cuenta NaïveProxy"
    echo -e "  Snell v4 (PSK única, TCP 8446):"
    echo -e "  [${BLUE}8${NC}] Mostrar PSK y línea Snell"
    echo -e "  [${BLUE}9${NC}] Regenerar PSK de Snell"
    echo -e "  Brook (una contraseña compartida, TCP 9999):"
    echo -e "  [${BLUE}10${NC}] Agregar cuenta Brook"
    echo -e "  [${BLUE}11${NC}] Eliminar cuenta Brook"
    echo -e "  [${BLUE}12${NC}] Renovar cuenta Brook"
    echo -e "  [${BLUE}13${NC}] Listar cuentas Brook"
    echo -e "  [${BLUE}14${NC}] Mostrar enlace Brook"
    echo -e "  [${BLUE}15${NC}] Regenerar contraseña Brook"
    echo -e "  [${BLUE}0${NC}] Atrás\n"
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
  hextunnel_lock_acquire /run/lock/xray-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de Xray (otro proceso la está usando).${NC}"; pause_return; return 1; }
  trap 'hextunnel_lock_release' RETURN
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
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    echo -e "                   ${BOLD}CUENTA VLESS CREADA${NC}"
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    echo -e "Usuario  : $user\nExpira   : $exp"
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
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    echo -e "                   ${BOLD}CUENTA VMESS CREADA${NC}"
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    echo -e "Usuario: $user\nExpira: $exp"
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
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    echo -e "                   ${BOLD}CUENTA TROJAN CREADA${NC}"
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    echo -e "Usuario: $user\nContraseña: $pass\nExpira: $exp"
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
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    echo -e "               ${BOLD}CUENTA TODO-EN-UNO CREADA${NC}"
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    echo -e "Usuario: $user\nExpira:   $exp"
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
    xray_service_restart || true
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
  hextunnel_lock_acquire /run/lock/xray-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de Xray.${NC}"; pause_return; return; }
  trap 'hextunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  _xtmp=$(mktemp /etc/xray/.xray-del.XXXXXX.json) || { echo -e "${RED}Error: no se pudo crear el archivo temporal.${NC}"; pause_return; return; }
  _xchanged=0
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
  if (( _xchanged == 1 )); then
    xray_service_restart || true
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
  hextunnel_lock_acquire /run/lock/xray-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de Xray.${NC}"; pause_return; return; }
  trap 'hextunnel_lock_release' RETURN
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
  hextunnel_lock_acquire /run/lock/xray-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de Xray (otro proceso la está usando).${NC}"; pause_return; return 1; }
  trap 'hextunnel_lock_release' RETURN
  _xray_snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return 1; }
  echo -e "Respaldo previo: ${_xray_snap} (restaurar: tar -xzf ${_xray_snap} -C /)"
  _xray_tmp="$(mktemp /etc/xray/.xray-add.XXXXXX.json)" || { echo -e "${RED}Error: no se pudo crear el archivo temporal.${NC}"; pause_return; return 1; }
  _xray_changed=0
  if jq --arg uuid "$uuid" --arg user "$user" \
    '(.inbounds[] | select(.tag=="vless-reality") | .settings.clients) += [{"id": $uuid, "email": $user}]' \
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
  echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
  echo -e "                   ${BOLD}CUENTA VLESS + REALITY CREADA${NC}"
  echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
  echo -e "Usuario  : $user\nExpira   : $exp\nDestino  : $REALITY_DEST"
  echo -e "\n${BLUE}[ VLESS + REALITY (8443) ]${NC}\n$(xray_reality_link "$uuid" "$user")"
  echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
  if (( _xray_changed == 1 )); then
    xray_service_restart || true
  fi
  pause_return
}

add_xray_shadowsocks() {
  clear
  echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
  echo -e "                   ${BOLD}CREAR CUENTA SHADOWSOCKS${NC}"
  echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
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
  hextunnel_lock_acquire /run/lock/xray-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de Xray (otro proceso la está usando).${NC}"; pause_return; return 1; }
  trap 'hextunnel_lock_release' RETURN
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
  echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
  echo -e "                   ${BOLD}CUENTA SHADOWSOCKS CREADA${NC}"
  echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
  echo -e "Usuario  : $user\nMétodo   : ${_ss_method}\nPuerto   : ${_ss_port}\nClave    : ${_ss_key}\nExpira   : $exp"
  echo -e "\n${BLUE}[ SHADOWSOCKS (${_ss_port}) ]${NC}\n$(xray_ss_link "$_ss_method" "$_ss_key" "$_ss_port" "${user}-${_ss_label}")"
  echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
  if (( _xray_changed == 1 )); then
    xray_service_restart || true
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
  IP=$(server_ip 2>/dev/null || true)
  CURRENT_NS=$(grep -m1 -o 'nameserver [0-9.]*' /etc/resolv.conf 2>/dev/null | awk '{print $2}' || true)
  echo -e "\n${BLUE}✔ Cuenta SSH creada.${NC}"
  echo -e "  Usuario: ${YELLOW}$user${NC} | Expira: $exp | Límite: $conn_limit"
  [[ -n "$IP" ]] && echo -e "  Servidor: $IP"
  [[ -n "$CURRENT_NS" ]] && echo -e "  Nameserver: $CURRENT_NS"
  echo -e "  Payload ejemplo: GET / HTTP/1.1[crlf]Host: $DOMAIN[crlf]Connection: Upgrade[crlf]Upgrade: websocket[crlf][crlf]"
  echo -e "  Payload ejemplo 2: PATCH / HTTP/1.1[crlf]Host: bug.com[crlf]Connection: Upgrade[crlf]Upgrade: websocket[crlf][crlf]"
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
    echo -e "  [${BLUE}01${NC}] Reiniciar Todos Los Servicios"
    echo -e "  [${BLUE}02${NC}] Reiniciar SSH"
    echo -e "  [${BLUE}03${NC}] Reiniciar Proxies WebSocket de Node"
    echo -e "  [${BLUE}04${NC}] Reiniciar Stunnel y Xray Core"
    echo -e "  [${BLUE}05${NC}] Reiniciar Squid Proxy y Nginx"
    echo -e "  [${BLUE}06${NC}] Reiniciar Núcleo UDP (SlowDNS / Hysteria / BadVPN)"
    echo -e "  [${BLUE}07${NC}] Reiniciar Multiplexor (dnsdist / Slipstream / Dante)"
  echo -e "  [${BLUE}08${NC}] Reiniciar VPN Clásicas (WireGuard / OpenVPN / IKEv2 / OpenConnect)"
    echo -e "  [${BLUE}09${NC}] Reiniciar Protocolos Nicho (MTProto / NaïveProxy / Snell / Brook)"
    echo -e "  [${BLUE}00${NC}] Atrás\n"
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
  backups=(/root/hextunnel_backup_*.tar.gz)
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
         sed -i '/net.core.default_qdisc/d' /etc/sysctl.conf
         sed -i '/net.ipv4.tcp_congestion_control/d' /etc/sysctl.conf
         echo "net.core.default_qdisc=fq" >> /etc/sysctl.conf
         echo "net.ipv4.tcp_congestion_control=bbr" >> /etc/sysctl.conf
         sysctl -p >/dev/null 2>&1
         if [[ "$(sysctl net.ipv4.tcp_congestion_control 2>/dev/null)" == *"bbr"* ]]; then echo -e "${BLUE}✔ ¡BBR Activado Exitosamente!${NC}"
         else echo -e "${RED}✖ Fallo al activar BBR (puede que el kernel no lo soporte).${NC}"; fi
         pause_return
         ;; 
      2) 
         clear
         echo -e "${YELLOW}Ejecutando Verificación de Restricción Regional (Inglés)...${NC}\n"
         hextunnel doctor 2>/dev/null || echo -e "${YELLOW}hextunnel doctor no disponible en esta instalación.${NC}"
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
    current_dom=$(cat /etc/deekayvpn/domain.txt 2>/dev/null || echo "No configurado")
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
          -subj "/CN=${new_dom}/O=Nexora Tunnel/C=US"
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
              -subj "/CN=${new_dom}/O=Nexora Tunnel/C=US"
            echo "selfsigned" > /etc/xray/cert_type
            rm -f /etc/cron.d/certbot-renew
            NEW_CERT_TYPE="selfsigned"
        else
            echo -e "${BLUE}Dominio verificado. Solicitando certificado Let's Encrypt...${NC}"
            command -v certbot >/dev/null 2>&1 || apt-get install -y certbot >/dev/null 2>&1
            systemctl stop xray 2>/dev/null || true
            systemctl stop nginx 2>/dev/null || true
            if ! certbot certonly --standalone --non-interactive --agree-tos --email "admin@${new_dom}" -d "${new_dom}"; then
                echo -e "\n${RED}✘ Falló la emisión del certificado Let's Encrypt. No se cambió el dominio.${NC}"
                systemctl start xray 2>/dev/null || true
                pause_return; return
            fi
            cp "/etc/letsencrypt/live/${new_dom}/fullchain.pem" /etc/xray/xray.crt
            cp "/etc/letsencrypt/live/${new_dom}/privkey.pem" /etc/xray/xray.key
            echo "letsencrypt" > /etc/xray/cert_type
            NEW_CERT_TYPE="letsencrypt"

            mkdir -p /etc/letsencrypt/renewal-hooks/deploy
            cat <<'EOF_RENEW' > /etc/letsencrypt/renewal-hooks/deploy/hex-tunnel.sh
#!/bin/bash
set -e
for domain in $RENEWED_DOMAINS; do
    cp /etc/letsencrypt/live/$domain/fullchain.pem /etc/xray/xray.crt
    cp /etc/letsencrypt/live/$domain/privkey.pem /etc/xray/xray.key
    cat /etc/letsencrypt/live/$domain/privkey.pem /etc/letsencrypt/live/$domain/fullchain.pem > /etc/stunnel/stunnel.pem
    chmod 600 /etc/stunnel/stunnel.pem /etc/xray/xray.key
    chmod 644 /etc/xray/xray.crt
    systemctl restart xray stunnel4
    break
done
EOF_RENEW
            chmod +x /etc/letsencrypt/renewal-hooks/deploy/hex-tunnel.sh
            echo "0 3 * * * root certbot renew --quiet --deploy-hook /etc/letsencrypt/renewal-hooks/deploy/hex-tunnel.sh" > /etc/cron.d/certbot-renew
        fi
    fi

    chmod 644 /etc/xray/xray.crt
    chmod 600 /etc/xray/xray.key
    cat /etc/xray/xray.key /etc/xray/xray.crt > /etc/stunnel/stunnel.pem
    chmod 600 /etc/stunnel/stunnel.pem
    chown root:root /etc/stunnel/stunnel.pem

    echo "$new_dom" > /etc/deekayvpn/domain.txt
    DOMAIN="$new_dom"

    systemctl start xray 2>/dev/null || true
    if ! /usr/local/bin/xray run -test -config /etc/xray/config.json >/dev/null 2>&1; then
        echo -e "\n${RED}✘ Advertencia: el nuevo certificado no pasó la validación de Xray.${NC}"
    fi
    systemctl restart xray stunnel4 2>/dev/null || true
    systemctl restart nginx 2>/dev/null || true

    echo -e "\n${BLUE}✔ Dominio actualizado a: $new_dom${NC}"
    echo -e "${BLUE}✔ Certificado regenerado (${NEW_CERT_TYPE}) y Xray/Stunnel reiniciados.${NC}"
    echo -e "${YELLOW}Nota: los enlaces vless/vmess/trojan que ya diste a usuarios usaban el dominio/cert${NC}"
    echo -e "${YELLOW}anterior. Genera enlaces nuevos desde el menú de Xray (opción 4, Mostrar Enlaces).${NC}"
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
  if ! valid_domain "$new_ns"; then echo -e "${RED}Error: nameserver inválido.${NC}"; pause_return; return; fi
    ss_dom=$(cat /etc/deekayvpn/slipstream_domain.txt 2>/dev/null || echo "")
    if [ -n "$new_ns" ] && [ "$new_ns" = "$ss_dom" ]; then
        echo -e "\n${RED}✘ Ese dominio ya lo usa Slipstream. dnsdist enruta por dominio, no pueden ser iguales.${NC}"
        pause_return; return
    fi
    if [ -n "$new_ns" ] && [ "$new_ns" != "$current_ns" ]; then
        sed -i "s/$current_ns/$new_ns/g" "$svc_file"
  mkdir -p /etc/deekayvpn 2>/dev/null || true
  printf '%s\n' "$new_ns" > /etc/deekayvpn/slowdns_ns.txt 2>/dev/null || true
  chmod 600 /etc/deekayvpn/slowdns_ns.txt 2>/dev/null || true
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

    current_dom=$(cat /etc/deekayvpn/slipstream_domain.txt 2>/dev/null || echo "No configurado")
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
        echo "$new_dom" > /etc/deekayvpn/slipstream_domain.txt
        systemctl daemon-reload; systemctl restart slipstream dnsdist
        echo -e "\n${BLUE}✔ Dominio de Slipstream actualizado a: $new_dom${NC}"
    else echo -e "\n${RED}Se ingresó el mismo dominio, sin cambios.${NC}"; fi
    pause_return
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
    echo "$SlipstreamDomain" > /etc/deekayvpn/slipstream_domain.txt
    chmod 600 /etc/deekayvpn/slipstream_domain.txt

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
    nano /etc/zorro-luffy
    systemctl restart ssh stunnel4 2>/dev/null
    echo -e "\n${BLUE}✔ Banner actualizado y servicios reiniciados.${NC}"
    pause_return
}

# --- Advanced / Danger Zone ---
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
  if [[ -f /etc/deekayvpn/ipv6-state.env ]]; then
    v_all=$(grep -E '^all=' /etc/deekayvpn/ipv6-state.env 2>/dev/null | cut -d= -f2 | tr -dc '01' || echo 0)
    v_default=$(grep -E '^default=' /etc/deekayvpn/ipv6-state.env 2>/dev/null | cut -d= -f2 | tr -dc '01' || echo 0)
    [[ -z "$v_all" ]] && v_all=0
    [[ -z "$v_default" ]] && v_default=0
  fi
  systemctl disable --now hextunnel-license-renew.timer hextunnel-license-renew.service 2>/dev/null || true
  systemctl disable --now hextunnel-ssh-limit.timer hextunnel-ssh-limit.service 2>/dev/null || true
  systemctl stop "ws-proxy@*" server-sldns badvpn hysteria-server hysteria2-server tuic-server sslh stunnel4 squid nginx xray slipstream danted dnsdist zivpn.service slowdns mtproto naiveproxy snell-server brook-server 2>/dev/null || true
  systemctl disable "ws-proxy@*" ws-proxy@.service server-sldns badvpn hysteria-server hysteria2-server tuic-server xray slipstream danted dnsdist zivpn.service slowdns mtproto naiveproxy snell-server brook-server 2>/dev/null || true
  systemctl daemon-reload 2>/dev/null || true
  rm -rf /etc/deekayvpn /etc/slowdns /etc/socksproxy /etc/xray /etc/hysteria /etc/hysteria1 /etc/hysteria2 /etc/tuic /usr/local/bin/hysteria2 /usr/local/bin/tuic-exp /usr/local/libexec/hysteria2-auth /usr/local/libexec/tuic-sync-config /etc/cron.d/tuic-expiry /etc/dnsdist /etc/danted.conf /opt/slipstream-rust /etc/mtproto /etc/naiveproxy /etc/snell /etc/brook /usr/local/bin/mtg /usr/local/bin/caddy-naive /usr/local/bin/snell-server /usr/local/bin/brook /usr/local/libexec/mtproto-start /usr/local/libexec/brook-start /var/lib/caddy-naive /var/www/naiveproxy /usr/local/bin/menu /usr/bin/menu /usr/bin/Menu
  rm -rf /opt/hextunnel /etc/hextunnel /var/lib/hextunnel /var/backups/hextunnel
  rm -f /usr/local/bin/hextunnel* 2>/dev/null || true
  echo "$v_all" > /proc/sys/net/ipv6/conf/all/disable_ipv6 2>/dev/null || true
  echo "$v_default" > /proc/sys/net/ipv6/conf/default/disable_ipv6 2>/dev/null || true
  sysctl -w net.ipv6.conf.all.disable_ipv6="$v_all" net.ipv6.conf.default.disable_ipv6="$v_default" 2>/dev/null || true
  sed -i '/disable_ipv6/d' /etc/deekaystartup 2>/dev/null || true
  rm -f /etc/sysctl.d/99-disable-ipv6.conf 2>/dev/null || true
  echo -e "${BLUE}Eliminación completa.${NC}"
  echo "Se eliminaron: servicios heredados, framework modular (/opt/hextunnel, /etc/hextunnel), temporizadores de licencia/límite SSH y el menú."
  echo "IPv6 restaurado a su estado previo a la instalación (all=$v_all, default=$v_default)."
  pause_return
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
    reg_dir="/etc/hextunnel/versions"
    reg_sha="$(sha256sum /usr/local/bin/xray 2>/dev/null | awk '{print $1}')"
    reg_tmp=""
    if install -d -m 700 "$reg_dir" 2>/dev/null \
      && reg_tmp="$(mktemp "$reg_dir/.xray.tmp.XXXXXX" 2>/dev/null)" \
      && printf 'version=%s\nsha256=%s\ninstalled_at=%s\nsource=%s\n' \
        "$ver" "$reg_sha" "$(date -Is)" "menu" > "$reg_tmp" \
      && chmod 600 "$reg_tmp" 2>/dev/null \
      && mv -f "$reg_tmp" "$reg_dir/xray" 2>/dev/null; then
      echo -e "${BLUE}✔ Versión registrada: ${ver} (registro /etc/hextunnel/versions/xray).${NC}"
    else
      echo -e "${YELLOW}Advertencia: no se pudo registrar la versión en /etc/hextunnel/versions/xray; el binario sí quedó en ${ver}.${NC}"
      [[ -n "$reg_tmp" ]] && rm -f "$reg_tmp" 2>/dev/null || true
    fi
  else
    echo -e "${RED}Error: xray no levantó tras la actualización. Respaldo en ${old_bin}.${NC}"
    rm -rf "$tmpdir"; pause_return; return 1
  fi
  rm -rf "$tmpdir"
  pause_return
}
draw_header() {
  local os_name=$(. /etc/os-release 2>/dev/null; echo "${ID:-UNKNOWN}" | tr '[:lower:]' '[:upper:]')
  local os_ver=$(. /etc/os-release 2>/dev/null; echo "${VERSION_ID:-}")
  local os="${os_name} ${os_ver}"
  local arch=$(uname -m)
  local cores=$(cpu_count)
  local ip=$(server_ip)
  local time=$(date '+%H:%M %Z')
  local status=$(server_status)
  local ram=$(ram_percent)
  local cpu=$(cpu_percent)
  local buf=$(buffer_mem)

  echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
  echo -e "${BLUE}             █   █ █████ █   █  ███  ████   ███ ${NC}"
  echo -e "${BLUE}             ██  █ █      █ █  █   █ █   █ █   █${NC}"
  echo -e "${BLUE}             █ █ █ ████    █   █   █ ████  █████${NC}"
  echo -e "${BLUE}             █  ██ █      █ █  █   █ █ █   █   █${NC}"
  echo -e "${BLUE}             █   █ █████ █   █  ███  █  ██ █   █${NC}"
  echo -e "${BLUE}             █████ █   █ █   █ █   █ █████ █    ${NC}"
  echo -e "${BLUE}               █   █   █ ██  █ ██  █ █     █    ${NC}"
  echo -e "${BLUE}               █   █   █ █ █ █ █ █ █ ████  █    ${NC}"
  echo -e "${BLUE}               █   █   █ █  ██ █  ██ █     █    ${NC}"
  echo -e "${BLUE}               █    ███  █   █ █   █ █████ █████${NC}"
  echo -e "${WHITE}                 Desarrollado @Gh0stDeveloper${NC}"
  echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
  printf "  ${WHITE}%-5s${NC} ${YELLOW}%-17s${NC} ${WHITE}%-6s${NC} ${YELLOW}%-14s${NC} ${WHITE}%-7s${NC} ${YELLOW}%s${NC}\n" "OS:" "$os" "Arch:" "$arch" "Cores:" "$cores"
  printf "  ${WHITE}%-5s${NC} ${YELLOW}%-17s${NC} ${WHITE}%-6s${NC} ${YELLOW}%-14s${NC} ${WHITE}%-7s${NC} %s\n" "IP:" "$ip" "Time:" "$time" "Status:" "$status"
  echo -e "${BLUE}------------------------ ${BOLD}Puertos Abiertos${NC} ${BLUE}------------------------${NC}"
  printf "  ${WHITE}• %-12s${NC} ${BLUE}%-22s${NC} ${WHITE}• %-13s${NC} ${BLUE}%s${NC}\n" "SSH:" "22, 299" "System-DNS:" "53"
  printf "  ${WHITE}• %-12s${NC} ${BLUE}%-22s${NC} ${WHITE}• %-13s${NC} ${BLUE}%s${NC}\n" "WEB-Nginx:" "85" "SSL:" "443"
  printf "  ${WHITE}• %-12s${NC} ${BLUE}%-22s${NC} ${WHITE}• %-13s${NC} ${BLUE}%s${NC}\n" "SSL/PYTHON:" "443"  "Squid:" "3128, 8000"
  printf "  ${WHITE}• %-12s${NC} ${BLUE}%-22s${NC} ${WHITE}• %-13s${NC} ${BLUE}%s${NC}\n" "WS/PYTHON:" "80, 8080, 8880" "BadVPN:" "7300"
  printf "  ${WHITE}• %-12s${NC} ${BLUE}%-22s${NC} ${WHITE}• %-13s${NC} ${BLUE}%s${NC}\n" "WS/PYTHON:" "2082, 2086, 25" "XRAY NTLS:" "80, 8080, 8880"
  printf "  ${WHITE}• %-12s${NC} ${BLUE}%-22s${NC} ${WHITE}• %-13s${NC} ${BLUE}%s${NC}\n" "XRAY TLS:" "443" "SlowDNS/SS:" "53 (dnsdist)"
printf "  ${WHITE}• %-12s${NC} ${BLUE}%-22s${NC} ${WHITE}• %-13s${NC} ${BLUE}%s${NC}\n" "XRAY Reality:" "8443" "Shadowsocks:" "8388, 8389"
  printf "  ${WHITE}• %-12s${NC} ${BLUE}%-22s${NC} ${WHITE}• %-13s${NC} ${BLUE}%s${NC}\n" "SOCKS:" "127.0.0.1:1080" "Hysteria 1:" "20000-50000"
  printf "  ${WHITE}• %-12s${NC} ${BLUE}%-22s${NC} ${WHITE}• %-13s${NC} ${BLUE}%s${NC}\n" "Hysteria 2:" "36713/UDP" "UDPCustom:" "1-65535"
  printf "  ${WHITE}• %-12s${NC} ${BLUE}%-22s${NC} ${WHITE}• %-13s${NC} ${BLUE}%s${NC}\n" "ZiVPN:" "6000-19999" "TUIC:" "443/UDP"
  printf "  ${WHITE}• %-12s${NC} ${BLUE}%-22s${NC} ${WHITE}• %-13s${NC} ${BLUE}%s${NC}\n" "WireGuard:" "51820/UDP" "OpenVPN:" "1194/TCP+UDP"
  printf "  ${WHITE}• %-12s${NC} ${BLUE}%-22s${NC} ${WHITE}• %-13s${NC} ${BLUE}%s${NC}\n" "IKEv2:" "500,4500/UDP" "OpenConnect:" "8447/TCP"
  printf "  ${WHITE}• %-12s${NC} ${BLUE}%-22s${NC} ${WHITE}• %-13s${NC} ${BLUE}%s${NC}\n" "MTProto:" "8444/TCP" "NaïveProxy:" "8445/TCP"
  printf "  ${WHITE}• %-12s${NC} ${BLUE}%-22s${NC} ${WHITE}• %-13s${NC} ${BLUE}%s${NC}\n" "Snell:" "8446/TCP" "Brook:" "9999/TCP"
  echo -e "${BLUE}----------------------- ${BOLD}Recursos Del Sistema${NC} ${BLUE}-----------------------${NC}"
  printf "  ${WHITE}%-10s${NC} ${YELLOW}%-14s${NC} ${WHITE}%-10s${NC} ${YELLOW}%-10s${NC} ${WHITE}%-8s${NC} ${YELLOW}%s${NC}\n" "RAM Usada:" "$ram" "CPU Usada:" "$cpu" "Buffer:" "$buf"
  echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
}

while true; do
  clear; draw_header; echo
  echo -e "  [${BLUE}01${NC}] Gestión de Cuentas SSH (Legado)"
  echo -e "  [${BLUE}02${NC}] Gestión de Cuentas Xray (V2ray)"
  echo -e "  [${BLUE}03${NC}] Gestión de Cuentas Hysteria (UDP)"
  echo -e "  [${BLUE}04${NC}] Gestión de Cuentas Hysteria 2 (UDP)"
  echo -e "  [${BLUE}05${NC}] ZiVPN Account Management (UDP)"
  echo -e "  [${BLUE}06${NC}] Monitorear Conexiones Activas"
  echo -e "  [${BLUE}07${NC}] Control de Servicios (Reiniciar Protocolos)"
  echo -e "  [${BLUE}08${NC}] Respaldar y Restaurar Datos"
  echo -e "  [${BLUE}09${NC}] Utilidades del Sistema (BBR y Netflix)"
  echo -e "  [${BLUE}10${NC}] Configuración Avanzada (Dominio / Nameserver)"
  echo -e "  [${BLUE}11${NC}] Reiniciar Servidor"
  echo -e "  [${BLUE}12${NC}] Gestión de Cuentas TUIC (UDP)"
  echo -e "  [${BLUE}13${NC}] Gestión de Peers WireGuard (UDP)"
  echo -e "  [${BLUE}14${NC}] Gestión de Cuentas OpenVPN"
  echo -e "  [${BLUE}15${NC}] Gestión de Cuentas IKEv2 (VPN nativa)"
  echo -e "  [${BLUE}16${NC}] Gestión de Cuentas OpenConnect"
  echo -e "  [${BLUE}17${NC}] Protocolos Nicho (MTProto / NaïveProxy / Snell / Brook)"
  echo -e "  [${RED}00${NC}] Salir\n"
  read -rp "  ► Selecciona una opción: " opt
  case "$opt" in
    1|01) 
      while true; do
        clear; echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}\n                   ${BOLD}GESTIÓN DE CUENTAS SSH${NC}\n${BLUE}══════════════════════════════════════════════════════════════${NC}"
        echo -e "  [${BLUE}1${NC}] Crear Usuario SSH\n  [${BLUE}2${NC}] Extender Expiración\n  [${BLUE}3${NC}] Eliminar Usuario SSH\n  [${BLUE}4${NC}] Listar Todas Las Cuentas\n  [${BLUE}0${NC}] Atrás\n"
        read -rp "  ► Opción: " sub; case "$sub" in 1) create_user;; 2) extend_user;; 3) delete_user;; 4) list_ssh_users; pause_return;; 0) break;; *) echo -e "${RED}Opción inválida.${NC}"; sleep 1;; esac
      done ;;
    2|02) 
      while true; do
        clear; echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}\n                   ${BOLD}GESTIÓN DE CUENTAS XRAY${NC}\n${BLUE}══════════════════════════════════════════════════════════════${NC}"
        echo -e "  [${BLUE}1${NC}] Agregar Cuenta Xray\n  [${BLUE}2${NC}] Renovar Cuenta Xray\n  [${BLUE}3${NC}] Eliminar Cuenta Xray\n  [${BLUE}4${NC}] Mostrar Enlaces de Config\n  [${BLUE}5${NC}] Forzar Eliminación de Usuarios Xray Expirados\n  [${BLUE}6${NC}] Actualizar Versión de Xray Core\n  [${BLUE}8${NC}] Agregar Cuenta VLESS + Reality (8443)\n  [${BLUE}9${NC}] Agregar Cuenta Shadowsocks (8388/8389)\n  [${BLUE}10${NC}] Enlace Xray por Combinación (WS/gRPC/XHTTP/Trojan)\n  [${BLUE}0${NC}] Atrás\n"
  echo -e "  [${BLUE}7${NC}] Listar Todas Las Cuentas"
        read -rp "  ► Opción: " sub; case "$sub" in 1) add_xray;; 2) renew_xray;; 3) del_xray;; 4) show_xray;; 5) /usr/local/bin/exp-check; echo "Usuarios Xray expirados eliminados."; pause_return;; 6) update_xray_core;; 8|08) add_xray_reality;; 9|09) add_xray_shadowsocks;; 10) show_xray_combos;; 0) break;; 7|07) list_xray; pause_return;; *) echo -e "${RED}Opción inválida.${NC}"; sleep 1;; esac
      done ;;
    3|03)
      while true; do
        clear; echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}\n                   ${BOLD}GESTIÓN DE CUENTAS HYSTERIA${NC}\n${BLUE}══════════════════════════════════════════════════════════════${NC}"
        echo -e "  [${BLUE}1${NC}] Agregar Cuenta Hysteria\n  [${BLUE}2${NC}] Renovar Cuenta Hysteria\n  [${BLUE}3${NC}] Eliminar Cuenta Hysteria\n  [${BLUE}4${NC}] Listar Todas Las Cuentas\n  [${BLUE}5${NC}] Editar Velocidades Subida/Bajada\n  [${BLUE}6${NC}] Cambiar Obfs\n  [${BLUE}0${NC}] Atrás\n"
        read -rp "  ► Opción: " sub; case "$sub" in 1) add_hysteria;; 2) extend_hysteria;; 3) del_hysteria;; 4) list_hysteria;; 5) speed_hysteria;; 6) change_obfs_hysteria;; 0) break;; *) echo -e "${RED}Opción inválida.${NC}"; sleep 1;; esac
      done ;;
    4|04)
      while true; do
        clear; echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}\n                   ${BOLD}GESTIÓN DE CUENTAS HYSTERIA 2${NC}\n${BLUE}══════════════════════════════════════════════════════════════${NC}"
        echo -e "  [${BLUE}1${NC}] Agregar Cuenta Hysteria 2\n  [${BLUE}2${NC}] Renovar Cuenta Hysteria 2\n  [${BLUE}3${NC}] Eliminar Cuenta Hysteria 2\n  [${BLUE}4${NC}] Listar Todas Las Cuentas\n  [${BLUE}5${NC}] Mostrar Enlace de Cuenta\n  [${BLUE}0${NC}] Atrás\n"
        read -rp "  ► Opción: " sub; case "$sub" in 1) add_hysteria2;; 2) extend_hysteria2;; 3) del_hysteria2;; 4) list_hysteria2;; 5) show_hysteria2;; 0) break;; *) echo -e "${RED}Opción inválida.${NC}"; sleep 1;; esac
      done ;;
      5|05)
      while true; do
        clear; echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}\n                   ${BOLD}GESTION DE CUENTAS ZIVPN${NC}\n${BLUE}══════════════════════════════════════════════════════════════${NC}"
        echo -e "  [${BLUE}1${NC}] Agregar Cuenta ZiVPN\n  [${BLUE}2${NC}] Renovar Cuenta ZiVPN\n  [${BLUE}3${NC}] Eliminar Cuenta ZiVPN\n  [${BLUE}4${NC}] Listar Todas Las Cuentas\n  [${BLUE}0${NC}] Atrás\n"
        read -rp "  ► Opción: " sub; case "$sub" in 1) add_zivpn;; 2) extend_zivpn;; 3) del_zivpn;; 4) list_zivpn;; 0) break;; *) echo -e "${RED}Opción inválida.${NC}"; sleep 1;; esac
      done ;;
    6|06) online_users ;;
    7|07) service_control_menu ;;
    8|08)
      clear; echo -e "  [1] Respaldar Configuraciones del Sistema\n  [2] Restaurar Desde Respaldo\n  [0] Atrás"
      read -rp " Selecciona: " subopt; case "$subopt" in 1) backup_snapshot;; 2) restore_snapshot;; 0) ;; *) echo -e "${RED}Opción inválida.${NC}"; sleep 1;; esac ;;
    9|09) utilities_menu ;;
    10) advanced_menu ;;
    11) clear; read -rp "¿Reiniciar el servidor ahora? [y/N]: " ans; [[ "$ans" =~ ^[Yy]$ ]] && reboot ;;
    12)
      while true; do
        clear; echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}\n                   ${BOLD}GESTIÓN DE CUENTAS TUIC${NC}\n${BLUE}══════════════════════════════════════════════════════════════${NC}"
        echo -e "  [${BLUE}1${NC}] Agregar Cuenta TUIC\n  [${BLUE}2${NC}] Renovar Cuenta TUIC\n  [${BLUE}3${NC}] Eliminar Cuenta TUIC\n  [${BLUE}4${NC}] Listar Todas Las Cuentas\n  [${BLUE}5${NC}] Mostrar Enlace de Cuenta\n  [${BLUE}0${NC}] Atrás\n"
        read -rp "  ► Opción: " sub; case "$sub" in 1) add_tuic;; 2) extend_tuic;; 3) del_tuic;; 4) list_tuic;; 5) show_tuic;; 0) break;; *) echo -e "${RED}Opción inválida.${NC}"; sleep 1;; esac
      done ;;
   13)
     while true; do
       clear; echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}\n                   ${BOLD}GESTIÓN DE PEERS WIREGUARD${NC}\n${BLUE}══════════════════════════════════════════════════════════════${NC}"
       echo -e "  [${BLUE}1${NC}] Agregar Peer WireGuard\n  [${BLUE}2${NC}] Renovar Peer WireGuard\n  [${BLUE}3${NC}] Eliminar Peer WireGuard\n  [${BLUE}4${NC}] Listar Todos Los Peers\n  [${BLUE}5${NC}] Mostrar Configuración del Cliente\n  [${BLUE}0${NC}] Atrás\n"
       read -rp "  ► Opción: " sub; case "$sub" in 1) add_wireguard;; 2) extend_wireguard;; 3) del_wireguard;; 4) list_wireguard;; 5) show_wireguard;; 0) break;; *) echo -e "${RED}Opción inválida.${NC}"; sleep 1;; esac
     done ;;
   14)
     while true; do
       clear; echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}\n                   ${BOLD}GESTIÓN DE CUENTAS OPENVPN${NC}\n${BLUE}══════════════════════════════════════════════════════════════${NC}"
       echo -e "  [${BLUE}1${NC}] Agregar Cuenta OpenVPN\n  [${BLUE}2${NC}] Renovar Cuenta OpenVPN\n  [${BLUE}3${NC}] Eliminar Cuenta OpenVPN\n  [${BLUE}4${NC}] Listar Todas Las Cuentas\n  [${BLUE}5${NC}] Mostrar Archivo .ovpn\n  [${BLUE}0${NC}] Atrás\n"
       read -rp "  ► Opción: " sub; case "$sub" in 1) add_openvpn;; 2) extend_openvpn;; 3) del_openvpn;; 4) list_openvpn;; 5) show_openvpn;; 0) break;; *) echo -e "${RED}Opción inválida.${NC}"; sleep 1;; esac
     done ;;
   15)
     while true; do
       clear; echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}\n                   ${BOLD}GESTIÓN DE CUENTAS IKEv2${NC}\n${BLUE}══════════════════════════════════════════════════════════════${NC}"
       echo -e "  [${BLUE}1${NC}] Agregar Cuenta IKEv2\n  [${BLUE}2${NC}] Renovar Cuenta IKEv2\n  [${BLUE}3${NC}] Eliminar Cuenta IKEv2\n  [${BLUE}4${NC}] Listar Todas Las Cuentas\n  [${BLUE}5${NC}] Mostrar Datos de Conexión\n  [${BLUE}0${NC}] Atrás\n"
       read -rp "  ► Opción: " sub; case "$sub" in 1) add_ikev2;; 2) extend_ikev2;; 3) del_ikev2;; 4) list_ikev2;; 5) show_ikev2;; 0) break;; *) echo -e "${RED}Opción inválida.${NC}"; sleep 1;; esac
     done ;;
   16)
     while true; do
       clear; echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}\n                   ${BOLD}GESTIÓN DE CUENTAS OPENCONNECT${NC}\n${BLUE}══════════════════════════════════════════════════════════════${NC}"
       echo -e "  [${BLUE}1${NC}] Agregar Cuenta OpenConnect\n  [${BLUE}2${NC}] Renovar Cuenta OpenConnect\n  [${BLUE}3${NC}] Eliminar Cuenta OpenConnect\n  [${BLUE}4${NC}] Listar Todas Las Cuentas\n  [${BLUE}5${NC}] Mostrar Datos de Conexión\n  [${BLUE}0${NC}] Atrás\n"
       read -rp "  ► Opción: " sub; case "$sub" in 1) add_openconnect;; 2) extend_openconnect;; 3) del_openconnect;; 4) list_openconnect;; 5) show_openconnect;; 0) break;; *) echo -e "${RED}Opción inválida.${NC}"; sleep 1;; esac
     done ;;
    17) niche_menu ;;
    0|00) clear; exit 0 ;;
    *) echo -e "${RED}Opción inválida.${NC}"; sleep 1;;
  esac
done
