#!/usr/bin/env bash
set -Eeuo pipefail

# Worker C — mejoras modernas: ACC-H7 (límites por protocolo), ACC-H2
# (escrituras atómicas), INF-L9 (enmascarado en logs) y entrada de contraseña
# VISIBLE con confirmación (corrección de Pedro 2026-12-01: en el menú/panel
# nunca se oculta nada; ACC-L3 cancelado).
#
# Todo se simula con directorios temporales y binarios falsos. No toca el
# sistema vivo: sin useradd/userdel, sin systemctl real, sin reinicios, sin
# /etc/nexora-tunnel ni /etc/xray reales (todas las rutas van por variables
# NEXORA_TUNNEL_*). Los comandos peligrosos se sustituyen por stubs.
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
WORK="$(mktemp -d /tmp/nexora-tunnel-modern-limits.XXXXXX)"
trap 'rm -rf "$WORK"' EXIT

export NEXORA_TUNNEL_DRY_RUN=0
export NEXORA_TUNNEL_LIMITS_DIR="$WORK/limits"
export NEXORA_TUNNEL_ACCOUNTS_DB="$WORK/accounts.tsv"
export NEXORA_TUNNEL_CREDENTIALS_DIR="$WORK/credentials"
export NEXORA_TUNNEL_PANEL_SSH_REGISTRY="$WORK/ssh_accounts.txt"
export NEXORA_TUNNEL_ACCOUNT_CONFIG_LOCK_DIR="$WORK/lock"
export NEXORA_TUNNEL_XRAY_CONFIG="$WORK/xray/config.json"
export NEXORA_TUNNEL_XRAY_ACCESS_LOG="$WORK/xray/access.log"
export NEXORA_TUNNEL_XRAY_LIMITS="$WORK/limits/xray-limits.tsv"
export NEXORA_TUNNEL_XRAY_OVER_LIMIT="$WORK/xray-over-limit.tsv"
export NEXORA_TUNNEL_HYSTERIA2_LIMITS="$WORK/limits/hysteria2-limits.tsv"
export NEXORA_TUNNEL_HYSTERIA2_OVER_LIMIT="$WORK/hysteria2-over-limit.tsv"
export NEXORA_TUNNEL_HYSTERIA1_USERS="$WORK/hysteria1/users.txt"
export NEXORA_TUNNEL_HYSTERIA1_CONFIG="$WORK/hysteria1/config.json"
export NEXORA_TUNNEL_HYSTERIA2_USERS="$WORK/hysteria2/users.txt"
export NEXORA_TUNNEL_ZIVPN_USERS="$WORK/zivpn/users.txt"
export NEXORA_TUNNEL_ZIVPN_CONFIG="$WORK/zivpn/config.json"
export NEXORA_TUNNEL_SECRETS_FILE="$WORK/secrets.env"
export NEXORA_TUNNEL_HYSTERIA2_TRAFFIC_API="http://127.0.0.1:10294"
unset NEXORA_TUNNEL_LOG_FILE NEXORA_TUNNEL_TRANSACTION_DIR
mkdir -p "$WORK/limits" "$WORK/lock" "$WORK/xray" "$WORK/hysteria1" \
  "$WORK/hysteria2" "$WORK/zivpn" "$WORK/bin" "$WORK/captured"

# --- Stubs de comandos del sistema (nunca tocan el sistema vivo) ---
RESTART_CALLS="$WORK/restart-calls.log"
: > "$RESTART_CALLS"
systemctl() {
  # Todos los servicios "inactivos" para el monitor.
  [[ "${1:-}" == is-active ]] && return 1
  return 0
}
safe_restart_service() { printf '%s\n' "$1" >> "$RESTART_CALLS"; return 0; }
install_systemd_unit() { return 0; }

# --- Binarios falsos ---
cat > "$WORK/bin/xray" <<'EOF'
#!/usr/bin/env bash
# xray falso: run -test valida el JSON con jq; version imprime una versión.
if [[ "$1" == run && "$2" == -test ]]; then
  shift 3
  jq empty "$1"
  exit $?
fi
printf 'Xray 26.3.27 (go1.25.1 linux/amd64)\n'
EOF
cat > "$WORK/bin/sing-box" <<'EOF'
#!/usr/bin/env bash
# sing-box falso: check -c valida el JSON con jq.
if [[ "$1" == check && "$2" == -c ]]; then
  jq empty "$3"
  exit $?
fi
exit 0
EOF
chmod 755 "$WORK/bin/xray" "$WORK/bin/sing-box"
export NEXORA_TUNNEL_XRAY_BIN="$WORK/bin/xray"
export NEXORA_TUNNEL_SINGBOX_BIN="$WORK/bin/sing-box"

# --- Librerías reales (en este orden, como nexora-tunnel-account) ---
# shellcheck disable=SC1091
source "$ROOT/lib/common.sh"
# shellcheck disable=SC1091
source "$ROOT/lib/logging.sh"
# shellcheck disable=SC1091
source "$ROOT/lib/backup.sh"
# shellcheck disable=SC1091
source "$ROOT/lib/accounts.sh"
# shellcheck disable=SC1091
source "$ROOT/lib/account-runtime-guards.sh"
# shellcheck disable=SC1091
source "$ROOT/lib/account-display.sh"
# shellcheck disable=SC1091
source "$ROOT/modules/hysteria.sh"
# shellcheck disable=SC1091
source "$ROOT/modules/hysteria2.sh"
# shellcheck disable=SC1091
source "$ROOT/modules/zivpn.sh"
# shellcheck disable=SC1091
source "$ROOT/modules/xray.sh"

# Stubs DESPUÉS de cargar las librerías: common.sh redefine write_file y
# ensure_dir al cargarse, así que estos stubs deben ir después (si no, el
# write_file real escribiría en /usr/local/sbin y ensure_dir en /etc).
write_file() {
  local path="$1"
  mkdir -p "$(dirname "$WORK/captured$path")"
  cat > "$WORK/captured$path"
  chmod 700 "$WORK/captured$path" 2>/dev/null || true
}
# ensure_dir no hace nada en el test; los directorios temporales ya existen.
ensure_dir() { return 0; }

PASS=0
ok() { PASS=$((PASS + 1)); printf 'ok %s - %s\n' "$PASS" "$1"; }
fail() { printf 'FAIL: %s\n' "$1" >&2; exit 1; }
expect_file_contains() { grep -Fq -- "$2" "$1" || fail "$3 (falta '$2' en $1)"; }
expect_file_not_contains() { if grep -Fq -- "$2" "$1"; then fail "$3 (aparece '$2' en $1)"; fi; }

# =====================================================================
# 1. Helpers de límites: upsert/get/remove/ensure, predeterminado 1, modo 600
# =====================================================================
account_limits_upsert xray alice 1
account_limits_upsert xray bob 3
[[ "$(account_limits_get xray alice)" == 1 ]] || fail "limits_get alice"
[[ "$(account_limits_get xray bob)" == 3 ]] || fail "limits_get bob"
[[ "$(account_protocol_limit_get vless alice)" == 1 ]] || fail "protocol_limit_get vless->xray"
[[ "$(account_protocol_limit_get trojan alice)" == 1 ]] || fail "trojan comparte xray-limits.tsv"
[[ "$(account_protocol_limit_get hysteria2 ghost)" == 1 ]] || fail "límite predeterminado 1 sin fila"
account_limits_ensure hysteria2 ghost
[[ "$(account_limits_get hysteria2 ghost)" == 1 ]] || fail "limits_ensure crea con 1"
account_limits_upsert hysteria2 ghost 2
account_limits_ensure hysteria2 ghost
[[ "$(account_limits_get hysteria2 ghost)" == 2 ]] || fail "limits_ensure no pisa un valor existente"
account_limits_remove xray bob
[[ -z "$(account_limits_get xray bob)" ]] || fail "limits_remove no quitó la fila"
[[ "$(stat -c '%a' "$WORK/limits/xray-limits.tsv")" == 600 ]] || fail "limits TSV debe ser 600"
# 0 = ilimitado, válido; un máximo no numérico muere sin tocar el archivo.
account_limits_upsert ssh root 0
[[ "$(account_limits_get ssh root)" == 0 ]] || fail "límite 0 (ilimitado)"
if ( account_limits_upsert xray eve nope 2>/dev/null ); then fail "máximo no numérico aceptado"; fi
[[ -z "$(account_limits_get xray eve)" ]] || fail "máximo inválido dejó fila"
ok "límites por protocolo (upsert/get/remove/ensure, predet. 1, modo 600)"

# Validador de TSV de límites rechaza filas mal formadas.
printf 'alice\t1\nMALFORMADA\nbob\tno-numero\n' > "$WORK/bad-limits.tsv"
if ( account_validate_limits_tsv "$WORK/bad-limits.tsv" ); then fail "validador aceptó TSV mal formado"; fi
printf 'alice\t1\nbob\t3\n' > "$WORK/good-limits.tsv"
account_validate_limits_tsv "$WORK/good-limits.tsv" || fail "validador rechazó TSV válido"
ok "validador de TSV de límites"

# =====================================================================
# 2. Escritura atómica: éxito (nuevo + .backup con el anterior), fallo de
#    validación (anterior intacto, sin .backup nuevo, sin reinicio)
# =====================================================================
printf 'version-1\n' > "$WORK/atomic.txt"
chmod 600 "$WORK/atomic.txt"
tmp="$(mktemp "$WORK/.atomic.XXXXXX")"
printf 'version-2\n' > "$tmp"
chmod 600 "$tmp"
account_atomic_install "$WORK/atomic.txt" "$tmp"
[[ "$(cat "$WORK/atomic.txt")" == version-2 ]] || fail "atomic install no instaló lo nuevo"
[[ "$(cat "$WORK/atomic.txt.backup")" == version-1 ]] || fail ".backup no guarda la versión anterior"
tmp="$(mktemp "$WORK/.atomic.XXXXXX")"
printf 'version-3-rota\n' > "$tmp"
chmod 600 "$tmp"
if ( account_atomic_install "$WORK/atomic.txt" "$tmp" false 2>/dev/null ); then fail "atomic install aceptó un candidato inválido"; fi
[[ "$(cat "$WORK/atomic.txt")" == version-2 ]] || fail "validación fallida cambió el archivo vivo"
[[ "$(cat "$WORK/atomic.txt.backup")" == version-1 ]] || fail "validación fallida tocó el .backup"
[[ ! -e "$tmp" ]] || fail "candidato inválido no se limpió"
ok "instalación atómica (éxito + .backup, fallo de validación conserva lo anterior)"

# =====================================================================
# 3. DBs de usuarios de 3 campos: upsert/remove/set-expiry, atómicas
# =====================================================================
printf 'ana tokenana 2030-01-01\nben tokenben 2030-01-01\n' > "$WORK/users.txt"
chmod 600 "$WORK/users.txt"
account_userdb_upsert "$WORK/users.txt" cleo tokencleo 2031-05-05
expect_file_contains "$WORK/users.txt" "cleo tokencleo 2031-05-05" "userdb_upsert"
account_userdb_upsert "$WORK/users.txt" ana nuevotoken 2032-02-02
[[ "$(grep -c '^ana ' "$WORK/users.txt")" == 1 ]] || fail "userdb_upsert duplicó al usuario"
expect_file_contains "$WORK/users.txt" "ana nuevotoken 2032-02-02" "userdb_upsert reemplaza"
account_userdb_set_expiry "$WORK/users.txt" ben 2033-03-03
expect_file_contains "$WORK/users.txt" "ben tokenben 2033-03-03" "userdb_set_expiry"
account_userdb_remove "$WORK/users.txt" cleo
expect_file_not_contains "$WORK/users.txt" "cleo" "userdb_remove"
[[ -f "$WORK/users.txt.backup" ]] || fail "userdb no dejó .backup"
ok "DBs de 3 campos atómicas (upsert/remove/set-expiry + .backup)"

# =====================================================================
# 4. INF-L9: enmascarado central de secretos en logs
# =====================================================================
SECRET_UUID="550e8400-e29b-41d4-a716-446655440000"
SECRET_HEX="0123456789abcdef0123456789abcdef"
SHA256="fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210"
export NEXORA_TUNNEL_TELEGRAM_BOT_TOKEN="123456:ABC-DEF1234ghIkl-zyx57W2v1u123ew11"
export NEXORA_TUNNEL_ACCOUNT_SECRET="ClaveSecreta99"
MASKED="$(log_mask_secrets "id $SECRET_UUID vless://$SECRET_UUID@1.2.3.4:443 password=Secreto99 token=tok-abc123 hex $SECRET_HEX sha256 $SHA256 bot 123456:ABC-DEF1234ghIkl-zyx57W2v1u123ew11 clave ClaveSecreta99")"
for secret in "$SECRET_UUID" "$SECRET_HEX" "Secreto99" "tok-abc123" \
  "123456:ABC-DEF1234ghIkl-zyx57W2v1u123ew11" "ClaveSecreta99"; do
  [[ "$MASKED" != *"$secret"* ]] || fail "INF-L9: el secreto '$secret' quedó en claro en el log"
done
[[ "$MASKED" == *"$SHA256"* ]] || fail "INF-L9: el SHA-256 (checksum, no secreto) no debería enmascararse"
[[ "$MASKED" == *'****'* ]] || fail "INF-L9: no se enmascaró nada"
# Y el camino real: log_info escribe ya enmascarado.
export NEXORA_TUNNEL_LOG_FILE="$WORK/test.log"
export NEXORA_TUNNEL_VERBOSE=1
log_info "arranque con uuid $SECRET_UUID y hex $SECRET_HEX" 2> "$WORK/log-out.txt"
expect_file_not_contains "$WORK/test.log" "$SECRET_UUID" "log_info escribió el UUID en claro en el archivo"
expect_file_not_contains "$WORK/log-out.txt" "$SECRET_UUID" "log_info mostró el UUID en claro en pantalla"
expect_file_not_contains "$WORK/test.log" "$SECRET_HEX" "log_info escribió el token hex en claro"
ok "INF-L9: enmascarado de secretos en logs (UUID, URI, clave=valor, hex, vars conocidas)"

# =====================================================================
# 5. Sin lecturas silenciosas de contraseña en el framework moderno
# =====================================================================
if grep -rn -E 'read -[^ ]*s|read -s|stty -echo|stty .*echo' \
  "$ROOT/lib/accounts.sh" "$ROOT/lib/account-runtime-guards.sh" \
  "$ROOT/lib/account-display.sh" "$ROOT/lib/backup.sh" "$ROOT/lib/rollback.sh" \
  "$ROOT/lib/logging.sh" "$ROOT/lib/secrets.sh" "$ROOT/lib/install-runtime.sh" \
  "$ROOT/modules/xray.sh" "$ROOT/modules/hysteria.sh" "$ROOT/modules/hysteria2.sh" \
  "$ROOT/modules/zivpn.sh" "$ROOT/modules/ssh.sh" "$ROOT/modules/slipstream.sh" \
  "$ROOT/modules/slowdns.sh" "$ROOT/modules/udp-custom.sh" \
  "$ROOT/bin/nexora-tunnel-arm64-menu" "$ROOT/bin/nexora-tunnel-account" 2>/dev/null; then
  fail "hay una lectura silenciosa de contraseña (read -s / stty -echo) en el framework moderno"
fi
ok "sin lecturas silenciosas de contraseña (read -s / stty -echo) en el framework moderno"

# =====================================================================
# 6. Entrada de contraseña VISIBLE con confirmación (corrección Pedro
#    2026-12-01): se teclea viendo lo que se escribe, dos veces.
#    Se simula con un pty (script): la entrada tecleada hace eco.
# =====================================================================
# La sección 4 dejó NEXORA_TUNNEL_ACCOUNT_SECRET en el entorno: sin unset, la
# función tomaría ese camino (no interactivo) y no leería del tty.
unset NEXORA_TUNNEL_ACCOUNT_SECRET
# Función auxiliar exportada para el pty: lee la contraseña y deja el
# resultado en $WORK/pty-out.txt, los prompts y el eco en el typescript.
cat > "$WORK/pty-read.sh" <<EOF
#!/usr/bin/env bash
source "$ROOT/lib/common.sh"
source "$ROOT/lib/logging.sh"
source "$ROOT/lib/backup.sh"
source "$ROOT/lib/accounts.sh"
source "$ROOT/lib/account-runtime-guards.sh"
account_read_ssh_password > "$WORK/pty-out.txt"
EOF
chmod 755 "$WORK/pty-read.sh"
printf 'ClaveVisible1\nClaveVisible1\n' | script -qec "$WORK/pty-read.sh" "$WORK/pty-typescript.txt" >/dev/null
[[ "$(cat "$WORK/pty-out.txt")" == ClaveVisible1 ]] || fail "lectura visible: la contraseña leída no es la tecleada"
grep -q 'ClaveVisible1' "$WORK/pty-typescript.txt" || fail "lectura visible: la contraseña NO hizo eco al teclear (estaría oculta)"
grep -q 'Contraseña confirmada' "$WORK/pty-typescript.txt" || fail "lectura visible: falta la confirmación"
# No coinciden -> reintenta -> coincide.
printf 'ClaveUno\nClaveDos\nClaveTres\nClaveTres\n' | script -qec "$WORK/pty-read.sh" "$WORK/pty-typescript2.txt" >/dev/null
[[ "$(cat "$WORK/pty-out.txt")" == ClaveTres ]] || fail "confirmación: tras el fallo no quedó la segunda contraseña"
grep -q 'no coinciden' "$WORK/pty-typescript2.txt" || fail "confirmación: no avisó del desacuerdo"
ok "contraseña visible con confirmación (eco al teclear, coincide / no coincide)"

# =====================================================================
# 7. Xray add/remove: atómico, validado, .backup, reinicio solo si cambia
# =====================================================================
cat > "$WORK/xray/config.json" <<'EOF'
{
  "log": {"access": "none", "error": "/var/log/xray/error.log", "loglevel": "error"},
  "inbounds": [
    {"tag": "vless-ws", "protocol": "vless", "settings": {"clients": []}},
    {"tag": "trojan-ws", "protocol": "trojan", "settings": {"clients": []}}
  ]
}
EOF
chmod 600 "$WORK/xray/config.json"
: > "$RESTART_CALLS"
account_xray_add vless alice "$SECRET_UUID" 2030-01-01
jq -e --arg u alice '.inbounds[] | select(.tag == "vless-ws") | .settings.clients[] | select(.email == $u)' "$WORK/xray/config.json" >/dev/null \
  || fail "xray_add no añadió la clienta al config"
expect_file_contains "$WORK/xray/vless.txt" "alice $SECRET_UUID 2030-01-01" "xray_add no escribió vless.txt"
[[ -f "$WORK/xray/config.json.backup" ]] || fail "xray_add no dejó .backup del config"
grep -qx 'xray' "$RESTART_CALLS" || fail "xray_add no reinició tras el cambio"
# Protocolo inválido: muere ANTES de tocar nada y NO reinicia.
: > "$RESTART_CALLS"
if ( account_xray_add invalido mallory "$SECRET_UUID" 2030-01-01 2>/dev/null ); then fail "xray_add aceptó un protocolo inválido"; fi
[[ -s "$RESTART_CALLS" ]] && fail "xray_add reinició aunque no creó nada"
jq -e '.inbounds[] | select(.tag == "vless-ws") | .settings.clients | length == 1' "$WORK/xray/config.json" >/dev/null \
  || fail "xray_add con protocolo inválido modificó el config"
account_xray_remove_runtime vless alice
jq -e '.inbounds[] | select(.tag == "vless-ws") | .settings.clients | length == 0' "$WORK/xray/config.json" >/dev/null \
  || fail "xray_remove no quitó la clienta del config"
[[ ! -s "$WORK/xray/vless.txt" ]] || fail "xray_remove no quitó la línea de vless.txt"
ok "Xray add/remove atómicos (validado + .backup; sin reinicio si no hay cambio)"

# =====================================================================
# 8. Hysteria / Hysteria2 / ZiVPN: users.txt atómico + rebuild validado
# =====================================================================
cat > "$WORK/hysteria1/config.json" <<'EOF'
{"log": {"level": "fatal"},
 "inbounds": [{"type": "hysteria", "tag": "hy1-inbound", "users": []}],
 "outbounds": [{"type": "direct", "tag": "direct"}]}
EOF
printf 'default token-default 2030-01-01\n' > "$WORK/hysteria1/users.txt"
chmod 600 "$WORK/hysteria1/users.txt"
account_hysteria_add carol token-carol-1234567890abcdef 2030-06-01
expect_file_contains "$WORK/hysteria1/users.txt" "carol token-carol-1234567890abcdef 2030-06-01" "hysteria_add"
jq -e '.inbounds[] | select(.tag == "hy1-inbound") | .users[] | select(.auth_str == "token-carol-1234567890abcdef")' "$WORK/hysteria1/config.json" >/dev/null \
  || fail "hysteria_rebuild_users no reflejó el token en el config"
[[ -f "$WORK/hysteria1/config.json.backup" ]] || fail "hysteria rebuild no dejó .backup"
account_hysteria_remove_runtime carol
expect_file_not_contains "$WORK/hysteria1/users.txt" "carol" "hysteria_remove"
jq -e '.inbounds[] | select(.tag == "hy1-inbound") | .users | length == 1' "$WORK/hysteria1/config.json" >/dev/null \
  || fail "hysteria_rebuild tras remove dejó usuarios de más"
ok "Hysteria v1 add/remove atómicos (users.txt + rebuild + .backup)"

printf 'default token-hy2-default 2030-01-01\n' > "$WORK/hysteria2/users.txt"
chmod 640 "$WORK/hysteria2/users.txt"
account_hysteria2_add dave token-dave-1234567890abcdef 2030-06-01
expect_file_contains "$WORK/hysteria2/users.txt" "dave token-dave-1234567890abcdef 2030-06-01" "hysteria2_add"
account_hysteria2_remove_runtime dave
expect_file_not_contains "$WORK/hysteria2/users.txt" "dave" "hysteria2_remove"
ok "Hysteria2 add/remove atómicos"

cat > "$WORK/zivpn/config.json" <<'EOF'
{"listen": ":5667", "cert": "/etc/zivpn/zivpn.crt", "key": "/etc/zivpn/zivpn.key",
 "obfs": "zivpn", "auth": {"mode": "passwords", "config": []}}
EOF
printf 'default pass-default 2030-01-01\n' > "$WORK/zivpn/users.txt"
chmod 600 "$WORK/zivpn/users.txt"
account_zivpn_add erin pass-erin-1234567890abcdef 2030-06-01
expect_file_contains "$WORK/zivpn/users.txt" "erin pass-erin-1234567890abcdef 2030-06-01" "zivpn_add"
jq -e '.auth.config[] | select(. == "pass-erin-1234567890abcdef")' "$WORK/zivpn/config.json" >/dev/null \
  || fail "zivpn_rebuild no reflejó la contraseña en el config"
[[ -f "$WORK/zivpn/config.json.backup" ]] || fail "zivpn rebuild no dejó .backup"
account_zivpn_remove_runtime erin
expect_file_not_contains "$WORK/zivpn/users.txt" "erin" "zivpn_remove"
ok "ZiVPN add/remove atómicos (users.txt + rebuild + .backup)"

# =====================================================================
# 9. account_create escribe la fila de límite del protocolo (predet. 1,
#    o el valor pedido por el operador)
# =====================================================================
accounts_init() { return 0; }
account_lock() { return 0; }
require_root() { return 0; }
account_exists() { return 1; }
account_audit() { return 0; }
account_store_credential() { return 0; }
account_db_upsert() { return 0; }
account_runtime_add() { return 0; }
account_ensure_ssh_ingress() { return 0; }
export NEXORA_TUNNEL_ACCOUNT_SECRET="ClaveDePrueba1"
account_create hysteria2 frank 2030-01-01 > "$WORK/create-out.txt" 2>&1
[[ "$(account_limits_get hysteria2 frank)" == 1 ]] || fail "create no añadió la fila de límite (predet. 1)"
account_create vless grace 2030-01-01 3 > "$WORK/create-out2.txt" 2>&1
[[ "$(account_limits_get xray grace)" == 3 ]] || fail "create no guardó el máximo pedido (3) en xray-limits.tsv"
grep -q 'Credencial' "$WORK/create-out2.txt" || fail "create no muestra la credencial generada (regla Pedro: visible)"
ok "account_create escribe la fila de límite del protocolo (predet. 1 / valor pedido)"

# =====================================================================
# 10. Monitor moderno: SSH (registro), Xray (log 15 min), Hysteria2 (API),
#     resto con nota honesta "no se monitorea en vivo"
# =====================================================================
printf 'alice\nbob\n' > "$WORK/ssh_accounts.txt"
printf 'alice\t1\ncarol\t5\n' > "$WORK/limits/xray-limits.tsv"
printf 'dave\t1\n' > "$WORK/limits/hysteria2-limits.tsv"
RECENT="$(date -d '5 minutes ago' '+%Y-%m-%dT%H:%M:%S').000Z"
RECENT2="$(date -d '2 minutes ago' '+%Y-%m-%dT%H:%M:%S').000Z"
OLD="$(date -d '2 hours ago' '+%Y-%m-%dT%H:%M:%S').000Z"
{
  printf '%s 10.0.0.1:1111 accepted tcp:example.com:443 [alice]\n' "$RECENT"
  printf '%s 10.0.0.2:2222 accepted tcp:example.com:443 [alice]\n' "$RECENT2"
  printf '%s 10.0.0.3:3333 accepted tcp:example.com:443 [bob]\n' "$OLD"
  printf '%s 10.0.0.4:4444 accepted tcp:example.com:443 [carol]\n' "$RECENT"
} > "$WORK/xray/access.log"
printf 'alice\t2\t1\t2026-12-01T00:00:00+00:00\n' > "$WORK/xray-over-limit.tsv"
printf 'NEXORA_TUNNEL_HYSTERIA2_TRAFFIC_SECRET=traffic-secret-1234567890abcdef\n' > "$WORK/secrets.env"
curl() { printf '{"dave": 3}'; }
export -f curl
MONITOR_OUT="$WORK/monitor-out.txt"
account_monitor_table > "$MONITOR_OUT" 2>&1
expect_file_contains "$MONITOR_OUT" "alice" "monitor no muestra a alice (Xray)"
expect_file_contains "$MONITOR_OUT" "SOBRE LÍMITE" "monitor no marca SOBRE LÍMITE"
expect_file_contains "$MONITOR_OUT" "dave" "monitor no muestra a dave (Hysteria2)"
expect_file_not_contains "$MONITOR_OUT" "bob" "monitor muestra a bob (solo apareció hace 2 h, fuera de la ventana)"
expect_file_contains "$MONITOR_OUT" "Hysteria v1" "monitor sin sección Hysteria v1"
expect_file_contains "$MONITOR_OUT" "no se monitorea" "monitor sin nota honesta donde no hay fuente en vivo"
expect_file_contains "$MONITOR_OUT" "SLIPSTREAM" "monitor sin sección SlipStream"
expect_file_contains "$MONITOR_OUT" "Total conectados: 0" "monitor SSH sin totales"
ok "monitor moderno (SSH/Xray 15 min/Hysteria2 API + notas honestas)"

# =====================================================================
# 11. Detectores (jobs de cron): Xray y Hysteria2 escriben SOBRE LÍMITE
# =====================================================================
xray_install_limit_checker
[[ -f "$WORK/captured/usr/local/sbin/nexora-tunnel-xray-limit" ]] || fail "xray_install_limit_checker no escribió el script"
bash "$WORK/captured/usr/local/sbin/nexora-tunnel-xray-limit"
expect_file_contains "$WORK/xray-over-limit.tsv" "alice" "detector Xray no marcó a alice (2 > 1)"
expect_file_not_contains "$WORK/xray-over-limit.tsv" "carol" "detector Xray marcó a carol (1 <= 5)"
# Sin log de acceso: el detector limpia las marcas (sin fuente, sin marcas).
rm -f "$WORK/xray/access.log"
bash "$WORK/captured/usr/local/sbin/nexora-tunnel-xray-limit"
[[ ! -f "$WORK/xray-over-limit.tsv" ]] || fail "detector Xray dejó marcas sin log de acceso"
ok "detector Xray (log 15 min -> sobre-límite; sin log limpia marcas)"

hysteria2_install_limit_checker
[[ -f "$WORK/captured/usr/local/sbin/nexora-tunnel-hysteria2-limit" ]] || fail "hysteria2_install_limit_checker no escribió el script"
bash "$WORK/captured/usr/local/sbin/nexora-tunnel-hysteria2-limit"
expect_file_contains "$WORK/hysteria2-over-limit.tsv" "dave" "detector Hysteria2 no marcó a dave (3 > 1)"
ok "detector Hysteria2 (/online -> sobre-límite)"

# =====================================================================
# 12. Tabla de límites y definición única de los helpers nuevos
# =====================================================================
LIMITS_OUT="$WORK/limits-out.txt"
account_limits_table > "$LIMITS_OUT" 2>&1
expect_file_contains "$LIMITS_OUT" "alice" "limits no muestra a alice"
expect_file_contains "$LIMITS_OUT" "dave" "limits no muestra a dave"
for fn in account_atomic_install account_limits_upsert account_limits_remove \
  account_limits_ensure account_limits_get account_protocol_limit_get \
  account_userdb_upsert account_userdb_remove account_userdb_set_expiry \
  log_mask_secrets account_monitor_table account_limits_table \
  account_hysteria2_kick; do
  files="$(grep -rl -- "^${fn}() {" "$ROOT/lib" || true)"
  count="$(printf '%s\n' "$files" | grep -c . || true)"
  [[ "$count" == 1 ]] || fail "definición única violada: $fn en $count archivos: $files"
done
ok "tabla de límites + definición única de los helpers nuevos"

printf 'test-modern-limits: %s comprobaciones ok\n' "$PASS"
