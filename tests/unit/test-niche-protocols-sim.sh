#!/usr/bin/env bash
# Simulación de las funciones de menú de los protocolos nicho
# (MTProto / NaïveProxy / Snell / Brook) con binarios y servicios
# falsos: sin red, sin systemd real, sin tocar /etc ni /usr.
# Las funciones se extraen de legacy/menu/menu.sh (bloque entre el
# encabezado MTPROTO y el encabezado XRAY); si el menú aún no lleva el
# snippet aplicado pero existe legacy/menu/menu-snippet.sh (entrega),
# se usa el snippet.
set -u
umask 077
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
MENU="$ROOT/legacy/menu/menu.sh"
SNIPPET="$ROOT/legacy/menu/menu-snippet.sh"
FAILURES=0
CHECKS=0

ok()   { CHECKS=$((CHECKS + 1)); printf 'ok %s\n' "$1"; }
fail() { CHECKS=$((CHECKS + 1)); FAILURES=$((FAILURES + 1)); printf 'FAIL %s\n' "$1" >&2; }

T="$(mktemp -d /tmp/niche-sim.XXXXXX)"
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/etc"
SYSLOG="$T/systemctl.log"
: > "$SYSLOG"

# --- Binarios falsos en PATH ---
cat > "$T/bin/systemctl" <<'EOF_STUB'
#!/bin/bash
echo "systemctl $*" >> "$NICHE_SIM_SYSLOG"
case "$1" in
  is-active) exit "${NICHE_SIM_ACTIVE:-0}" ;;
  *) exit 0 ;;
esac
EOF_STUB
cat > "$T/bin/mtg" <<'EOF_STUB'
#!/bin/bash
if [[ "$1" == "generate-secret" ]]; then echo "ee0123456789abcdef0123456789abcdef676f6f676c652e636f6d"; exit 0; fi
if [[ "$1" == "--version" ]]; then echo "mtg version 2.3.0"; exit 0; fi
exit 0
EOF_STUB
cat > "$T/bin/brook" <<'EOF_STUB'
#!/bin/bash
if [[ "$1" == "link" ]]; then echo "brook://test.example.com:9999?password=SIMPASS#SIM-Brook"; exit 0; fi
if [[ "$1" == "--version" ]]; then echo "Brook version v20270101"; exit 0; fi
exit 0
EOF_STUB
cat > "$T/bin/caddy-naive" <<'EOF_STUB'
#!/bin/bash
if [[ "$1" == "validate" ]]; then
  # La validación exige al menos un basic_auth en el Caddyfile.
  cfg=""
  while [[ $# -gt 0 ]]; do case "$1" in --config) cfg="$2"; shift 2 ;; *) shift ;; esac; done
  grep -q 'basic_auth ' "$cfg" 2>/dev/null && exit 0 || exit 1
fi
if [[ "$1" == "version" ]]; then echo "v2.11.7-naive2"; exit 0; fi
exit 0
EOF_STUB
cat > "$T/bin/snell-server" <<'EOF_STUB'
#!/bin/bash
exit 0
EOF_STUB
chmod +x "$T/bin/systemctl" "$T/bin/mtg" "$T/bin/brook" "$T/bin/caddy-naive" "$T/bin/snell-server"
export PATH="$T/bin:$PATH"
export NICHE_SIM_SYSLOG="$SYSLOG"
# Estado "instalado" para las guardas proto_*: unidades falsas en
# PROTO_UNIT_DIR (los binarios ya están en PATH y las configs se siembran abajo).
mkdir -p "$T/units"
for _u in mtproto.service naiveproxy.service snell-server.service brook-server.service; do : > "$T/units/$_u"; done
export PROTO_UNIT_DIR="$T/units"

# --- Globales del menú (rutas redirigidas al tmp) ---
# Se exportan: las usan las funciones nicho importadas (externas al
# archivo desde el punto de vista de shellcheck).
export DOMAIN="test.example.com"
export RED='' GREEN='' YELLOW='' BLUE='' CYAN='' MAGENTA='' WHITE='' NC='' BOLD=''
MTPROTO_SECRET_FILE="$T/etc/secret.txt"
export MTPROTO_PORT="8444"
NAIVE_USER_DB="$T/etc/naive-users.txt"
NAIVE_CONFIG="$T/etc/Caddyfile"
NAIVE_PROBE_FILE="$T/etc/probe.txt"
export NAIVE_PORT="8445"
SNELL_CONFIG="$T/etc/snell-server.conf"
export SNELL_PORT="8446"
BROOK_USER_DB="$T/etc/brook-users.txt"
export BROOK_PORT="9999"

# --- Ayudantes del menú (falsos, fieles en lo que importa) ---
clear() { :; }
pause_return() { return 0; }
backup_snapshot_quiet() { echo "/tmp/fake-backup.tar.gz"; return 0; }
nexora_tunnel_lock_acquire() { return 0; }
nexora_tunnel_lock_release() { return 0; }
confirm_secret() { return 0; }
valid_username() { [[ "$1" =~ ^[A-Za-z][A-Za-z0-9_.-]{2,31}$ ]]; }
valid_days() { [[ "$1" =~ ^[0-9]+$ ]] && (( $1 > 0 )); }
atomic_append_db() { printf '%s\n' "$2" >> "$1"; }
atomic_remove_db_line() {
  local db="$1" id="$2" tmp=""
  tmp=$(mktemp "${db}.XXXXXX") || return 1
  awk -v n="$id" 'NR != n' "$db" > "$tmp" && mv "$tmp" "$db"
}
atomic_update_db_line_expiry() {
  local db="$1" id="$2" exp="$3" tmp=""
  tmp=$(mktemp "${db}.XXXXXX") || return 1
  awk -v n="$id" -v e="$exp" 'NR == n {$3 = e} {print}' "$db" > "$tmp" && mv "$tmp" "$db"
}
atomic_replace_file() {
  local tmp="$1" dest="$2"
  [[ -f "$tmp" ]] || return 1
  cp -p "$dest" "$dest.backup" 2>/dev/null || true
  mv -f "$tmp" "$dest" && chmod 600 "$dest"
}

# --- Cargar las funciones nicho ---
FUNCS="$T/niche-funcs.sh"
if grep -Fq '# --- MTPROTO MANAGEMENT FUNCTIONS ---' "$MENU" 2>/dev/null; then
  awk '/# --- MTPROTO MANAGEMENT FUNCTIONS ---/{f=1} /# --- XRAY MANAGEMENT FUNCTIONS ---/{f=0} f{print}' "$MENU" > "$FUNCS"
  [[ -s "$FUNCS" ]] || { echo "no se pudo extraer el bloque nicho de menu.sh" >&2; exit 1; }
elif [[ -f "$SNIPPET" ]]; then
  awk '/# --- MTPROTO MANAGEMENT FUNCTIONS ---/{f=1} /^# --- NICHE PROTOCOLS SUBMENU ---/{f=1} f{print} /^# ===.*SECCIÓN C/{f=0}' "$SNIPPET" > "$FUNCS"
  # El snippet trae las funciones entre el encabezado MTPROTO y la
  # sección C (comentarios de anclaje); si el awk anterior quedó vacío,
  # se carga el snippet entero salvo la sección A (globales con /etc).
  [[ -s "$FUNCS" ]] || sed -n '/# --- MTPROTO MANAGEMENT FUNCTIONS ---/,$p' "$SNIPPET" | sed '/^# ===.*SECCIÓN C/,$d' > "$FUNCS"
  [[ -s "$FUNCS" ]] || { echo "no se pudo extraer el bloque nicho del snippet" >&2; exit 1; }
else
  echo "ni menu.sh ni menu-snippet.sh traen las funciones nicho" >&2
  exit 1
fi
# Las funciones nicho llaman a proto_* (guardas de la opción 18):
# se extraen también de menu.sh y se anteponen al bloque nicho.
PROTO_FUNCS="$T/proto-funcs.sh"
: > "$PROTO_FUNCS"
for fn in _proto_display_name _proto_bin _proto_unit_exists _proto_xray_has_inbound proto_is_installed proto_status_line proto_require_installed; do
  awk "/^${fn}\(\) \{/,/^}/" "$MENU" >> "$PROTO_FUNCS"
  printf '\n' >> "$PROTO_FUNCS"
done
[[ -s "$PROTO_FUNCS" ]] || { echo "no se extrajeron las funciones proto_* de menu.sh" >&2; exit 1; }
{ cat "$PROTO_FUNCS"; cat "$FUNCS"; } > "$FUNCS.tmp" && mv "$FUNCS.tmp" "$FUNCS"
# shellcheck disable=SC1090
source "$FUNCS"

# --- Estado inicial falso ---
printf '%s\n' "eeaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa676f6f676c652e636f6d" > "$MTPROTO_SECRET_FILE"
printf 'probe-0123456789abcdef.invalid\n' > "$NAIVE_PROBE_FILE"
: > "$NAIVE_USER_DB"
: > "$NAIVE_CONFIG"
: > "$BROOK_USER_DB"
printf '[snell-server]\nlisten = 0.0.0.0:8446\npsk = 0123456789abcdef0123456789abcdef\nipv6 = false\n' > "$SNELL_CONFIG"

# --- 1. MTProto: mostrar enlace ---
out=$(show_mtproto </dev/null 2>&1)
case "$out" in
  *"tg://proxy?server=test.example.com&port=8444&secret=ee"*) ok "MTProto: show_mtproto imprime el enlace tg://" ;;
  *) fail "MTProto: show_mtproto imprime el enlace tg://" ;;
esac

# --- 2. MTProto: regenerar secreto ---
: > "$SYSLOG"
out=$(printf 'y\n' | regenerate_mtproto 2>&1)
[[ "$(cat "$MTPROTO_SECRET_FILE")" == "ee0123456789abcdef0123456789abcdef676f6f676c652e636f6d" ]] && ok "MTProto: regenerate_mtproto escribe el secreto nuevo" || fail "MTProto: regenerate_mtproto escribe el secreto nuevo"
grep -Fq 'restart mtproto.service' "$SYSLOG" && ok "MTProto: regenerate_mtproto reinicia el servicio" || fail "MTProto: regenerate_mtproto reinicia el servicio"
case "$out" in *"tg://proxy?server=test.example.com&port=8444&secret=ee0123"*) ok "MTProto: regenerate_mtproto muestra el enlace nuevo" ;; *) fail "MTProto: regenerate_mtproto muestra el enlace nuevo" ;; esac

# --- 3. NaïveProxy: agregar + listar + mostrar ---
: > "$SYSLOG"
out=$(printf 'alice\nsecretpass123\n30\n' | add_naiveproxy 2>&1)
grep -Fq 'alice secretpass123' "$NAIVE_USER_DB" && ok "NaïveProxy: add_naiveproxy guarda la cuenta" || fail "NaïveProxy: add_naiveproxy guarda la cuenta"
grep -Fq 'basic_auth alice secretpass123' "$NAIVE_CONFIG" && ok "NaïveProxy: el Caddyfile lleva basic_auth alice" || fail "NaïveProxy: el Caddyfile lleva basic_auth alice"
grep -Fq 'restart naiveproxy.service' "$SYSLOG" && ok "NaïveProxy: add_naiveproxy reinicia el servicio" || fail "NaïveProxy: add_naiveproxy reinicia el servicio"
case "$out" in *"https://alice:secretpass123@test.example.com:8445"*) ok "NaïveProxy: add_naiveproxy muestra la URL de proxy" ;; *) fail "NaïveProxy: add_naiveproxy muestra la URL de proxy" ;; esac
out=$(list_naiveproxy </dev/null 2>&1)
case "$out" in *"Usuario: alice"*) ok "NaïveProxy: list_naiveproxy muestra la cuenta" ;; *) fail "NaïveProxy: list_naiveproxy muestra la cuenta" ;; esac
out=$(printf '1\n' | show_naiveproxy 2>&1)
case "$out" in *"https://alice:secretpass123@test.example.com:8445"*) ok "NaïveProxy: show_naiveproxy muestra la URL de proxy" ;; *) fail "NaïveProxy: show_naiveproxy muestra la URL de proxy" ;; esac

# --- 4. NaïveProxy: segunda cuenta, eliminar una, proteger la última ---
printf 'bob\nbobpass456\n15\n' | add_naiveproxy >/dev/null 2>&1
[[ $(wc -l < "$NAIVE_USER_DB") == 2 ]] && ok "NaïveProxy: segunda cuenta agregada" || fail "NaïveProxy: segunda cuenta agregada"
out=$(printf '2\n' | del_naiveproxy 2>&1)
grep -Fq 'alice secretpass123' "$NAIVE_USER_DB" && ! grep -Fq 'bob ' "$NAIVE_USER_DB" && ok "NaïveProxy: del_naiveproxy elimina la elegida" || fail "NaïveProxy: del_naiveproxy elimina la elegida"
! grep -Fq 'basic_auth bob ' "$NAIVE_CONFIG" && ok "NaïveProxy: el Caddyfile se regenera sin bob" || fail "NaïveProxy: el Caddyfile se regenera sin bob"
out=$(printf '1\n' | del_naiveproxy 2>&1)
case "$out" in *"al menos un usuario"*) ok "NaïveProxy: no permite eliminar el último usuario" ;; *) fail "NaïveProxy: no permite eliminar el último usuario" ;; esac
exp_before=$(awk 'NR==1{print $3}' "$NAIVE_USER_DB")
printf '1\n45\n' | extend_naiveproxy >/dev/null 2>&1
exp_after=$(awk 'NR==1{print $3}' "$NAIVE_USER_DB")
[[ "$exp_after" != "$exp_before" ]] && [[ -n "$exp_after" ]] && ok "NaïveProxy: extend_naiveproxy actualiza la expiración" || fail "NaïveProxy: extend_naiveproxy actualiza la expiración"

# --- 5. Snell: mostrar y regenerar PSK ---
out=$(show_snell </dev/null 2>&1)
case "$out" in *"snell, test.example.com, 8446, psk=0123456789abcdef0123456789abcdef, version=4, tfo=true"*) ok "Snell: show_snell imprime la línea Surge" ;; *) fail "Snell: show_snell imprime la línea Surge" ;; esac
: > "$SYSLOG"
out=$(printf 'y\n' | regenerate_snell 2>&1)
new_psk=$(awk -F'=' '/^[[:space:]]*psk[[:space:]]*=/{gsub(/[[:space:]]/, "", $2); print $2; exit}' "$SNELL_CONFIG")
[[ -n "$new_psk" && "$new_psk" != "0123456789abcdef0123456789abcdef" ]] && ok "Snell: regenerate_snell cambia la PSK" || fail "Snell: regenerate_snell cambia la PSK"
grep -Fq 'restart snell-server.service' "$SYSLOG" && ok "Snell: regenerate_snell reinicia el servicio" || fail "Snell: regenerate_snell reinicia el servicio"
case "$out" in *"psk=${new_psk}, version=4"*) ok "Snell: regenerate_snell muestra la línea nueva" ;; *) fail "Snell: regenerate_snell muestra la línea nueva" ;; esac

# --- 6. Brook: agregar, rechazar segunda, mostrar, regenerar, extender, eliminar ---
: > "$SYSLOG"
out=$(printf 'carol\nbrookpass789\n60\n' | add_brook 2>&1)
grep -Fq 'carol brookpass789' "$BROOK_USER_DB" && ok "Brook: add_brook guarda la cuenta" || fail "Brook: add_brook guarda la cuenta"
grep -Fq 'restart brook-server.service' "$SYSLOG" && ok "Brook: add_brook reinicia el servicio" || fail "Brook: add_brook reinicia el servicio"
case "$out" in *"brook://"*) ok "Brook: add_brook muestra el enlace brook://" ;; *) fail "Brook: add_brook muestra el enlace brook://" ;; esac
out=$(printf 'dave\notherpass\n30\n' | add_brook 2>&1)
case "$out" in *"una sola contraseña compartida"*) ok "Brook: segunda cuenta rechazada (una sola contraseña)" ;; *) fail "Brook: segunda cuenta rechazada (una sola contraseña)" ;; esac
out=$(printf '1\n' | show_brook 2>&1)
case "$out" in *"brook://"*) ok "Brook: show_brook muestra el enlace" ;; *) fail "Brook: show_brook muestra el enlace" ;; esac
pass_before=$(awk 'NR==1{print $2}' "$BROOK_USER_DB")
printf 'y\n' | regenerate_brook >/dev/null 2>&1
pass_after=$(awk 'NR==1{print $2}' "$BROOK_USER_DB")
[[ -n "$pass_after" && "$pass_after" != "$pass_before" ]] && ok "Brook: regenerate_brook cambia la contraseña" || fail "Brook: regenerate_brook cambia la contraseña"
exp_before=$(awk 'NR==1{print $3}' "$BROOK_USER_DB")
printf '1\n10\n' | extend_brook >/dev/null 2>&1
exp_after=$(awk 'NR==1{print $3}' "$BROOK_USER_DB")
[[ "$exp_after" != "$exp_before" ]] && [[ -n "$exp_after" ]] && ok "Brook: extend_brook actualiza la expiración" || fail "Brook: extend_brook actualiza la expiración"
: > "$SYSLOG"
out=$(printf '1\n' | del_brook 2>&1)
[[ ! -s "$BROOK_USER_DB" ]] && ok "Brook: del_brook elimina la cuenta" || fail "Brook: del_brook elimina la cuenta"
grep -Fq 'stop brook-server.service' "$SYSLOG" && ok "Brook: sin cuentas, el servicio se detiene" || fail "Brook: sin cuentas, el servicio se detiene"

printf 'niche protocols simulation: %s/%s checks ok\n' "$((CHECKS - FAILURES))" "$CHECKS"
exit "$FAILURES"
