#!/usr/bin/env bash
# tests/unit/test-xray-family.sh — familia Xray: VLESS + Reality (8443),
# Shadowsocks 2022 (8388) / legacy (8389) y enlaces Xray por combinación.
#
# Simulación: se extraen las funciones nuevas tal cual del menú real
# (legacy/menu/menu.sh) y del módulo real (legacy/modules/50-xray.sh) y
# se ejecutan con stubs — binario xray falso (solo valida JSON con
# python3), systemctl/lock/respaldo/límites falsos, y todas las rutas
# /etc/xray/* y /usr/local/bin/xray redirigidas a temporales. Solo esas
# rutas se reescriben; el resto de cada función corre intacto. No hay
# red ni servicios reales.
#
# Verifica: la plantilla trae los inbounds Reality y Shadowsocks con
# sus puertos/métodos (JSON válido); el enlace Reality tiene el formato
# exacto (pbk, sni=destino, fp=chrome, flow xtls-rprx-vision); la clave
# SS 2022 son 32 bytes en base64; los enlaces ss:// se decodifican a
# metodo:clave@host:puerto; add_xray_reality/add_xray_shadowsocks
# crean el cliente en config.json + registro + límite y muestran el
# enlace; el jq de del_xray quita tanto .settings.clients como
# .settings.users; xray_link_combo emite las 5 combinaciones del 443
# y falla cerrado sin cuenta o con combo inválido; los parches sobre
# list/del/renew/show/monitor/submenú están aplicados en menu.sh.
set -u
umask 077
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
MODULE="$ROOT/legacy/modules/50-xray.sh"
MENU="$ROOT/legacy/menu/menu.sh"
FAILURES=0
CHECKS=0

ok()   { CHECKS=$((CHECKS + 1)); printf 'ok %s\n' "$1"; }
fail() { CHECKS=$((CHECKS + 1)); FAILURES=$((FAILURES + 1)); printf 'FAIL %s\n' "$1" >&2; }
stage() { printf 'TEST: %s\n' "$1"; }

TMPDIR_TEST="$(mktemp -d /tmp/nexora-tunnel-xray-family.XXXXXX)"
FAKE_XRAY_DIR="$TMPDIR_TEST/fakexray"
mkdir -p "$FAKE_XRAY_DIR" "$TMPDIR_TEST/xray"
cleanup() { rm -rf "$TMPDIR_TEST"; }
trap cleanup EXIT

# --- Binario xray falso: `run -test -config F` valida JSON; resto no-op.
cat > "$FAKE_XRAY_DIR/xray" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "run" && "${2:-}" == "-test" ]]; then
  python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "${4:-/dev/null}"
  exit $?
fi
exit 0
EOF
chmod +x "$FAKE_XRAY_DIR/xray"

# ============================================================================
stage static-module-50-xray
# ============================================================================
[[ -f "$MODULE" ]] || { printf 'falta %s\n' "$MODULE" >&2; exit 1; }
grep -q '"tag": "vless-reality"' "$MODULE" && ok "inbound vless-reality en 50-xray.sh" || fail "inbound vless-reality en 50-xray.sh"
grep -q '"port": 8443' "$MODULE" && ok "Reality en puerto 8443" || fail "Reality en puerto 8443"
grep -q '"security": "reality"' "$MODULE" && ok "streamSettings security reality" || fail "streamSettings security reality"
grep -q '"fingerprint": "chrome"' "$MODULE" && ok "Reality fingerprint chrome" || fail "Reality fingerprint chrome"
grep -q '"show": false' "$MODULE" && ok "Reality show false" || fail "Reality show false"
grep -q '"shortIds"' "$MODULE" && ok "Reality shortIds" || fail "Reality shortIds"
grep -q 'www.microsoft.com:443' "$MODULE" && ok "destino Reality por defecto www.microsoft.com:443" || fail "destino Reality por defecto www.microsoft.com:443"
grep -q 'xray x25519' "$MODULE" && ok "par de claves Reality con xray x25519" || fail "par de claves Reality con xray x25519"
grep -q 'REALITY_DEST' "$MODULE" && ok "destino Reality configurable (REALITY_DEST)" || fail "destino Reality configurable (REALITY_DEST)"
grep -q '"tag": "shadowsocks-2022"' "$MODULE" && ok "inbound shadowsocks-2022" || fail "inbound shadowsocks-2022"
grep -q '"port": 8388' "$MODULE" && ok "SS 2022 en puerto 8388" || fail "SS 2022 en puerto 8388"
grep -q '2022-blake3-aes-256-gcm' "$MODULE" && ok "método SS 2022-blake3-aes-256-gcm" || fail "método SS 2022-blake3-aes-256-gcm"
grep -q '"tag": "shadowsocks-legacy"' "$MODULE" && ok "inbound shadowsocks-legacy" || fail "inbound shadowsocks-legacy"
grep -q '"port": 8389' "$MODULE" && ok "SS legacy en puerto 8389" || fail "SS legacy en puerto 8389"
grep -q 'aes-256-gcm' "$MODULE" && ok "método SS legacy aes-256-gcm" || fail "método SS legacy aes-256-gcm"
grep -q '"network": "tcp,udp"' "$MODULE" && ok "Shadowsocks TCP+UDP" || fail "Shadowsocks TCP+UDP"
for db in reality.txt shadowsocks.txt shadowsocks-legacy.txt; do
  if grep -q "touch /etc/xray/$db" "$MODULE" && grep -q "chmod 600 /etc/xray/$db" "$MODULE"; then
    ok "registro /etc/xray/$db creado modo 600"
  else
    fail "registro /etc/xray/$db creado modo 600"
  fi
done
grep -q 'chmod 600 "\$XRAY_REALITY_ENV"' "$MODULE" && ok "reality.env modo 600" || fail "reality.env modo 600"
# El 443 sigue siendo del dispatcher TLS; Reality NO lo reutiliza.
if grep -q '"tag": "vless-tls-dispatcher"' "$MODULE" && grep -q '"port": 443' "$MODULE"; then
  ok "dispatcher TLS 443 intacto"
else
  fail "dispatcher TLS 443 intacto"
fi

# ============================================================================
stage template-json-simulation
# ============================================================================
# Extrae el heredoc de config.json, sustituye las variables Reality por
# stubs y valida el JSON resultante con python3.
if python3 - "$MODULE" "$TMPDIR_TEST/config.json" <<'PYEOF'
import json, re, sys
src = open(sys.argv[1]).read()
m = re.search(r"cat <<EOF > /etc/xray/config\.json\n(.*?)\nEOF\n", src, re.S)
assert m, "heredoc de config.json no encontrado"
body = m.group(1)
stubs = {
    'REALITY_DEST': 'www.microsoft.com:443',
    'REALITY_DEST_HOST': 'www.microsoft.com',
    'REALITY_PRIVATE_KEY': 'STUB_PRIVATE_KEY_b64',
    'REALITY_SHORT_ID': '0123456789abcdef',
}
expanded = re.sub(r'\$(?:\{([A-Za-z_][A-Za-z0-9_]*)\}|([A-Za-z_][A-Za-z0-9_]*))',
                  lambda x: stubs.get(x.group(1) or x.group(2), '<UNSET>'), body)
assert '<UNSET>' not in expanded, "variable sin stub en la plantilla"
cfg = json.loads(expanded)
inb = {i['tag']: i for i in cfg['inbounds']}
r = inb['vless-reality']
assert r['port'] == 8443 and r['protocol'] == 'vless', "reality port/proto"
assert r['settings']['clients'] == [], "reality clients vacío"
assert r['settings']['decryption'] == 'none', "reality decryption none"
rs = r['streamSettings']['realitySettings']
assert r['streamSettings']['security'] == 'reality', "reality security"
assert rs['dest'] == 'www.microsoft.com:443', "reality dest"
assert rs['serverNames'] == ['www.microsoft.com'], "reality serverNames"
assert rs['privateKey'] == 'STUB_PRIVATE_KEY_b64', "reality privateKey"
assert rs['shortIds'] == ['', '0123456789abcdef'], "reality shortIds"
assert rs['fingerprint'] == 'chrome', "reality fingerprint"
assert rs['show'] is False, "reality show"
s22 = inb['shadowsocks-2022']
assert s22['port'] == 8388 and s22['settings']['method'] == '2022-blake3-aes-256-gcm', "ss2022"
assert s22['settings']['network'] == 'tcp,udp' and s22['settings']['users'] == [], "ss2022 users/network"
sl = inb['shadowsocks-legacy']
assert sl['port'] == 8389 and sl['settings']['method'] == 'aes-256-gcm', "ss legacy"
assert sl['settings']['network'] == 'tcp,udp', "ss legacy network"
for t in ['vless-tls-dispatcher', 'vless-plain-public', 'vless-ws', 'vless-xhttp',
          'vless-grpc', 'vmess-ws', 'trojan-ws']:
    assert t in inb, f"inbound previo perdido: {t}"
assert inb['vless-tls-dispatcher']['port'] == 443, "dispatcher sigue en 443"
json.dump(cfg, open(sys.argv[2], 'w'))
print("plantilla config.json OK")
PYEOF
then
  ok "plantilla config.json: JSON válido con inbounds Reality+SS"
else
  fail "plantilla config.json: JSON válido con inbounds Reality+SS"
fi

# ============================================================================
stage menu-functions-present
# ============================================================================
[[ -f "$MENU" ]] || { printf 'falta %s\n' "$MENU" >&2; exit 1; }
for fn in xray_reality_env_load xray_reality_link xray_ss2022_key xray_ss_link \
          add_xray_reality add_xray_shadowsocks xray_link_combo show_xray_combos; do
  if grep -q "^${fn}() {" "$MENU"; then ok "función $fn en menu.sh"; else fail "función $fn en menu.sh"; fi
done
# Constantes de puertos/métodos en el menú.
grep -q 'XRAY_REALITY_PORT="8443"' "$MENU" && ok "constante XRAY_REALITY_PORT=8443" || fail "constante XRAY_REALITY_PORT=8443"
grep -q 'XRAY_SS2022_PORT="8388"' "$MENU" && ok "constante XRAY_SS2022_PORT=8388" || fail "constante XRAY_SS2022_PORT=8388"
grep -q 'XRAY_SSLEGACY_PORT="8389"' "$MENU" && ok "constante XRAY_SSLEGACY_PORT=8389" || fail "constante XRAY_SSLEGACY_PORT=8389"
grep -q 'XRAY_SS2022_METHOD="2022-blake3-aes-256-gcm"' "$MENU" && ok "constante XRAY_SS2022_METHOD" || fail "constante XRAY_SS2022_METHOD"

# Parches sobre funciones existentes (se comprueba el texto NUEVO).
grep -q '/etc/xray/reality.txt /etc/xray/shadowsocks.txt /etc/xray/shadowsocks-legacy.txt' "$MENU" \
  && ok "list/del/add miran reality+shadowsocks" || fail "list/del/add miran reality+shadowsocks"
grep -q 'for proto in vless vmess trojan reality shadowsocks shadowsocks-legacy; do' "$MENU" \
  && ok "del/renew cubren reality+shadowsocks" || fail "del/renew cubren reality+shadowsocks"
grep -q 'if .settings.users then .settings.users |=' "$MENU" \
  && ok "del_xray quita también .settings.users" || fail "del_xray quita también .settings.users"
grep -q 'xray_reality_link "\$uuid" "\$user"' "$MENU" \
  && ok "show_xray muestra el enlace Reality" || fail "show_xray muestra el enlace Reality"
grep -q 'add_xray_reality' "$MENU" && grep -q 'add_xray_shadowsocks' "$MENU" && grep -q 'show_xray_combos' "$MENU" \
  && ok "submenú Xray cablea reality/shadowsocks/combos" || fail "submenú Xray cablea reality/shadowsocks/combos"

# ============================================================================
stage link-builders-simulation
# ============================================================================
# Extraer las funciones nuevas del menú real, redirigir solo /etc/xray/*
# y /usr/local/bin/xray a temporales, y ejecutarlas con stubs.
FUNCS="$TMPDIR_TEST/funcs.sh"
: > "$FUNCS"
for fn in xray_reality_env_load xray_reality_link xray_ss2022_key xray_ss_link xray_link_combo; do
  awk "/^${fn}\\(\\) \\{/,/^}/" "$MENU" >> "$FUNCS"
  printf '\n' >> "$FUNCS"
done
[[ -s "$FUNCS" ]] || { printf 'no se extrajeron funciones del menú\n' >&2; exit 1; }
sed -i "s|/etc/xray/|$TMPDIR_TEST/xray/|g; s|/usr/local/bin/xray|$FAKE_XRAY_DIR/xray|g" "$FUNCS"
grep -q '/etc/xray/\|/usr/local/bin/xray' "$FUNCS" && { printf 'quedaron rutas absolutas sin redirigir\n' >&2; exit 1; }

# Entorno falso: dominio, reality.env, registros con una cuenta por proto.
DOMAIN="ghostservers.example"
INSECURE_PARAM=""
RED='' GREEN='' YELLOW='' BLUE='' NC='' CYAN='' BOLD=''
export DOMAIN INSECURE_PARAM
XRAY_REALITY_ENV="$TMPDIR_TEST/xray/reality.env"
XRAY_REALITY_PORT="8443"
XRAY_SS2022_PORT="8388"; XRAY_SS2022_METHOD="2022-blake3-aes-256-gcm"
XRAY_SSLEGACY_PORT="8389"; XRAY_SSLEGACY_METHOD="aes-256-gcm"
export XRAY_REALITY_ENV XRAY_REALITY_PORT XRAY_SS2022_PORT XRAY_SS2022_METHOD XRAY_SSLEGACY_PORT XRAY_SSLEGACY_METHOD
mkdir -p "$TMPDIR_TEST/xray"
cat > "$XRAY_REALITY_ENV" <<'EOF'
REALITY_PRIVATE_KEY=STUB_PRIVATE_KEY_b64
REALITY_PUBLIC_KEY=TESTPUBKEY_b64url
REALITY_SHORT_ID=0123456789abcdef
REALITY_DEST=www.microsoft.com:443
EOF
chmod 600 "$XRAY_REALITY_ENV"
printf 'alice 11111111-2222-3333-4444-555555555555 2027-01-01\n' > "$TMPDIR_TEST/xray/vless.txt"
printf 'alice 11111111-2222-3333-4444-555555555555 2027-01-01\n' > "$TMPDIR_TEST/xray/vmess.txt"
printf 'alice trojanpass123 2027-01-01\n' > "$TMPDIR_TEST/xray/trojan.txt"
# shellcheck disable=SC1090
source "$FUNCS"

REALITY_LINK="$(xray_reality_link '11111111-2222-3333-4444-555555555555' 'alice')"
EXPECTED='vless://11111111-2222-3333-4444-555555555555@ghostservers.example:8443?encryption=none&security=reality&pbk=TESTPUBKEY_b64url&sni=www.microsoft.com&fp=chrome&type=tcp&flow=xtls-rprx-vision#alice-Reality'
if [[ "$REALITY_LINK" == "$EXPECTED" ]]; then ok "enlace Reality exacto (pbk/sni/fp/flow)"; else
  fail "enlace Reality exacto (pbk/sni/fp/flow)"; printf '  got: %s\n' "$REALITY_LINK" >&2
fi

SS_KEY="$(xray_ss2022_key)"
if [[ "$(printf '%s' "$SS_KEY" | base64 -d 2>/dev/null | wc -c)" == "32" ]]; then
  ok "clave SS 2022: 32 bytes en base64"
else
  fail "clave SS 2022: 32 bytes en base64"
fi
SS_LINK="$(xray_ss_link '2022-blake3-aes-256-gcm' 'QUJDREVGR0hJSktMTU5PUFFSU1RVVldYWVphYmNkZWZn' '8388' 'alice-SS2022')"
SS_DECODED="$(printf '%s' "${SS_LINK#ss://}" | sed 's/#.*//' | base64 -d 2>/dev/null)"
if [[ "$SS_DECODED" == '2022-blake3-aes-256-gcm:QUJDREVGR0hJSktMTU5PUFFSU1RVVldYWVphYmNkZWZn@ghostservers.example:8388' && "$SS_LINK" == *'#alice-SS2022' ]]; then
  ok "enlace ss:// 2022 se decodifica a metodo:clave@host:8388"
else
  fail "enlace ss:// 2022 se decodifica a metodo:clave@host:8388"; printf '  got: %s -> %s\n' "$SS_LINK" "$SS_DECODED" >&2
fi
SS_LEGACY_LINK="$(xray_ss_link 'aes-256-gcm' '0123456789abcdef0123456789abcdef' '8389' 'alice-SS')"
SS_LEGACY_DECODED="$(printf '%s' "${SS_LEGACY_LINK#ss://}" | sed 's/#.*//' | base64 -d 2>/dev/null)"
if [[ "$SS_LEGACY_DECODED" == 'aes-256-gcm:0123456789abcdef0123456789abcdef@ghostservers.example:8389' ]]; then
  ok "enlace ss:// legacy se decodifica a metodo:clave@host:8389"
else
  fail "enlace ss:// legacy se decodifica a metodo:clave@host:8389"
fi

# --- xray_link_combo: las 5 combinaciones del 443.
COMBO_WS="$(xray_link_combo alice vless-ws-tls)"
[[ "$COMBO_WS" == 'vless://11111111-2222-3333-4444-555555555555@ghostservers.example:443?type=ws&security=tls&encryption=none&path=%2Fvless&host=ghostservers.example&sni=ghostservers.example#alice-VLESS-WS' ]] \
  && ok "combo vless-ws-tls" || { fail "combo vless-ws-tls"; printf '  got: %s\n' "$COMBO_WS" >&2; }
COMBO_TROJAN="$(xray_link_combo alice trojan-ws-tls)"
[[ "$COMBO_TROJAN" == 'trojan://trojanpass123@ghostservers.example:443?type=ws&security=tls&path=%2Ftrojan&host=ghostservers.example&sni=ghostservers.example#alice' ]] \
  && ok "combo trojan-ws-tls" || { fail "combo trojan-ws-tls"; printf '  got: %s\n' "$COMBO_TROJAN" >&2; }
COMBO_GRPC="$(xray_link_combo alice vless-grpc)"
[[ "$COMBO_GRPC" == 'vless://11111111-2222-3333-4444-555555555555@ghostservers.example:443?type=grpc&security=tls&encryption=none&serviceName=grpc-svc&sni=ghostservers.example&alpn=h2#alice-VLESS-gRPC' ]] \
  && ok "combo vless-grpc" || { fail "combo vless-grpc"; printf '  got: %s\n' "$COMBO_GRPC" >&2; }
COMBO_VMESS="$(xray_link_combo alice vmess-ws-tls)"
VMESS_JSON="$(printf '%s' "${COMBO_VMESS#vmess://}" | base64 -d 2>/dev/null)"
if [[ "$VMESS_JSON" == *'"net":"ws"'* && "$VMESS_JSON" == *'"tls":"tls"'* && "$VMESS_JSON" == *'"port":"443"'* \
   && "$VMESS_JSON" == *'"path":"/vmess"'* && "$VMESS_JSON" == *'"id":"11111111-2222-3333-4444-555555555555"'* ]]; then
  ok "combo vmess-ws-tls (JSON decodificado)"
else
  fail "combo vmess-ws-tls (JSON decodificado)"; printf '  got: %s\n' "$VMESS_JSON" >&2
fi
COMBO_XHTTP="$(xray_link_combo alice vless-xhttp)"
[[ "$COMBO_XHTTP" == 'vless://11111111-2222-3333-4444-555555555555@ghostservers.example:443?type=xhttp&security=tls&encryption=none&path=%2Fxhttp&host=ghostservers.example&sni=ghostservers.example&mode=auto&alpn=h2%2Chttp%2F1.1#alice-VLESS-XHTTP' ]] \
  && ok "combo vless-xhttp" || { fail "combo vless-xhttp"; printf '  got: %s\n' "$COMBO_XHTTP" >&2; }
if xray_link_combo nobody vless-ws-tls >/dev/null 2>&1; then fail "combo sin cuenta falla cerrado"; else ok "combo sin cuenta falla cerrado"; fi
if xray_link_combo alice vless-noexiste >/dev/null 2>&1; then fail "combo inválido falla cerrado"; else ok "combo inválido falla cerrado"; fi

# ============================================================================
stage add-functions-simulation
# ============================================================================
# Extraer add_xray_reality/add_xray_shadowsocks + los helpers atómicos
# reales del menú y ejecutarlos contra una config falsa.
ADDFUNCS="$TMPDIR_TEST/addfuncs.sh"
: > "$ADDFUNCS"
# add_xray_* llaman a proto_* (guardas de la opción 18): se extraen
# también, con sus ayudantes _proto_*.
for fn in atomic_replace_file atomic_install_json atomic_install_db atomic_append_db \
          _proto_display_name _proto_bin _proto_unit_exists _proto_xray_has_inbound \
          proto_is_installed proto_status_line proto_require_installed \
          xray_reality_env_load xray_reality_link xray_ss2022_key xray_ss_link \
          add_xray_reality add_xray_shadowsocks; do
  awk "/^${fn}\\(\\) \\{/,/^}/" "$MENU" >> "$ADDFUNCS"
  printf '\n' >> "$ADDFUNCS"
done
sed -i "s|/etc/xray/|$TMPDIR_TEST/xray/|g; s|/usr/local/bin/xray|$FAKE_XRAY_DIR/xray|g" "$ADDFUNCS"
grep -q '/etc/xray/\|/usr/local/bin/xray' "$ADDFUNCS" && { printf 'quedaron rutas absolutas sin redirigir en addfuncs\n' >&2; exit 1; }
# Config falsa = plantilla expandida del módulo (con los inbounds nuevos).
cp "$TMPDIR_TEST/config.json" "$TMPDIR_TEST/xray/config.json"
: > "$TMPDIR_TEST/xray/reality.txt"
: > "$TMPDIR_TEST/xray/shadowsocks.txt"
: > "$TMPDIR_TEST/xray/shadowsocks-legacy.txt"
# Stubs de entorno del menú (no se tocan servicios ni bloqueos reales).
pause_return() { :; }
clear() { :; }
valid_username() { [[ "$1" =~ ^[A-Za-z][A-Za-z0-9_.-]{2,31}$ ]]; }
valid_days() { [[ "$1" =~ ^[0-9]+$ ]] && (( $1 > 0 )); }
confirm_secret() { return 0; }
prompt_conn_limit() { PROMPT_CONN_LIMIT=1; return 0; }
nexora_tunnel_lock_acquire() { return 0; }
nexora_tunnel_lock_release() { return 0; }
backup_snapshot_quiet() { printf '%s' "$TMPDIR_TEST/fake-backup.tar.gz"; return 0; }
LIMIT_SET_CALLS="$TMPDIR_TEST/limit.calls"; : > "$LIMIT_SET_CALLS"
xray_limit_set() { printf '%s %s\n' "$1" "$2" >> "$LIMIT_SET_CALLS"; return 0; }
RESTART_CALLS="$TMPDIR_TEST/restart.calls"; : > "$RESTART_CALLS"
xray_service_restart() { printf 'restart\n' >> "$RESTART_CALLS"; return 0; }
# Sin API de Xray en esta prueba: el cambio cae al reinicio (el camino en
# vivo lo cubre tests/unit/test-xray-live.sh).
xray_apply_user_change() { xray_service_restart; }
# Estado "instalado" para proto_is_installed reality/shadowsocks: el xray
# falso en PATH y la unidad xray.service en PROTO_UNIT_DIR (la config
# falsa ya trae los inbounds; reality.env ya tiene claves; los .txt existen).
export PATH="$FAKE_XRAY_DIR:$PATH"
mkdir -p "$TMPDIR_TEST/units"
: > "$TMPDIR_TEST/units/xray.service"
export PROTO_UNIT_DIR="$TMPDIR_TEST/units"
# shellcheck disable=SC1090
source "$ADDFUNCS"

REALITY_OUT="$(printf 'bob\n30\nn\n' | add_xray_reality 2>&1)"
BOB_UUID="$(awk '$1=="bob"{print $2; exit}' "$TMPDIR_TEST/xray/reality.txt" 2>/dev/null)"
if [[ -n "$BOB_UUID" ]] && jq -e --arg u bob --arg id "$BOB_UUID" \
    '.inbounds[] | select(.tag=="vless-reality") | .settings.clients[]? | select(.email==$u and .id==$id)' \
    "$TMPDIR_TEST/xray/config.json" >/dev/null 2>&1; then
  ok "add_xray_reality: cliente en config.json + reality.txt"
else
  fail "add_xray_reality: cliente en config.json + reality.txt"; printf '  out: %s\n' "$REALITY_OUT" >&2
fi
if [[ "$REALITY_OUT" == *'vless://'"$BOB_UUID"'@ghostservers.example:8443?encryption=none&security=reality&pbk=TESTPUBKEY_b64url&sni=www.microsoft.com&fp=chrome&type=tcp&flow=xtls-rprx-vision#bob-Reality'* ]]; then
  ok "add_xray_reality: muestra el enlace Reality"
else
  fail "add_xray_reality: muestra el enlace Reality"; printf '  out: %s\n' "$REALITY_OUT" >&2
fi
grep -qx 'bob 1' "$LIMIT_SET_CALLS" && ok "add_xray_reality: límite registrado" || fail "add_xray_reality: límite registrado"
[[ "$(wc -l < "$RESTART_CALLS")" == "1" ]] && ok "add_xray_reality: reinicia xray una vez" || fail "add_xray_reality: reinicia xray una vez"

SS_OUT="$(printf '1\ncarol\n30\n' | add_xray_shadowsocks 2>&1)"
CAROL_KEY="$(awk '$1=="carol"{print $2; exit}' "$TMPDIR_TEST/xray/shadowsocks.txt" 2>/dev/null)"
if [[ -n "$CAROL_KEY" ]] && jq -e --arg u carol --arg k "$CAROL_KEY" \
    '.inbounds[] | select(.tag=="shadowsocks-2022") | .settings.users[]? | select(.email==$u and .password==$k)' \
    "$TMPDIR_TEST/xray/config.json" >/dev/null 2>&1; then
  ok "add_xray_shadowsocks 2022: usuaria en config.json + shadowsocks.txt"
else
  fail "add_xray_shadowsocks 2022: usuaria en config.json + shadowsocks.txt"; printf '  out: %s\n' "$SS_OUT" >&2
fi
if [[ "$(printf '%s' "$CAROL_KEY" | base64 -d 2>/dev/null | wc -c)" == "32" ]]; then
  ok "add_xray_shadowsocks 2022: clave de 32 bytes"
else
  fail "add_xray_shadowsocks 2022: clave de 32 bytes"
fi
if [[ "$SS_OUT" == *'Clave    : '"$CAROL_KEY"* && "$SS_OUT" == *'ss://'* && "$SS_OUT" == *'#carol-SS2022'* ]]; then
  ok "add_xray_shadowsocks 2022: muestra clave visible + enlace"
else
  fail "add_xray_shadowsocks 2022: muestra clave visible + enlace"; printf '  out: %s\n' "$SS_OUT" >&2
fi
SS_LEGACY_OUT="$(printf '2\ndave\n30\n' | add_xray_shadowsocks 2>&1)"
DAVE_KEY="$(awk '$1=="dave"{print $2; exit}' "$TMPDIR_TEST/xray/shadowsocks-legacy.txt" 2>/dev/null)"
if [[ -n "$DAVE_KEY" ]] && jq -e --arg u dave --arg k "$DAVE_KEY" \
    '.inbounds[] | select(.tag=="shadowsocks-legacy") | .settings.users[]? | select(.email==$u and .password==$k)' \
    "$TMPDIR_TEST/xray/config.json" >/dev/null 2>&1; then
  ok "add_xray_shadowsocks legacy: usuario en config.json + registro"
else
  fail "add_xray_shadowsocks legacy: usuario en config.json + registro"; printf '  out: %s\n' "$SS_LEGACY_OUT" >&2
fi
DAVE_LINK="$(printf '%s' "$SS_LEGACY_OUT" | grep -o 'ss://[^ ]*' | head -n 1)"
DAVE_DECODED="$(printf '%s' "${DAVE_LINK#ss://}" | sed 's/#.*//' | base64 -d 2>/dev/null)"
if [[ "$DAVE_DECODED" == "aes-256-gcm:${DAVE_KEY}@ghostservers.example:8389" ]]; then
  ok "add_xray_shadowsocks legacy: enlace decodifica a aes-256-gcm@8389"
else
  fail "add_xray_shadowsocks legacy: enlace decodifica a aes-256-gcm@8389"; printf '  link: %s -> %s\n' "$DAVE_LINK" "$DAVE_DECODED" >&2
fi
# Duplicado: crear `bob` otra vez debe fallar sin tocar la config.
BEFORE_SHA="$(sha256sum "$TMPDIR_TEST/xray/config.json" | awk '{print $1}')"
printf 'bob\n30\nn\n' | add_xray_reality >/dev/null 2>&1 || true
AFTER_SHA="$(sha256sum "$TMPDIR_TEST/xray/config.json" | awk '{print $1}')"
[[ "$BEFORE_SHA" == "$AFTER_SHA" ]] && ok "add_xray_reality duplicado no toca config.json" || fail "add_xray_reality duplicado no toca config.json"

# ============================================================================
stage del-jq-expression
# ============================================================================
# El filtro jq de del_xray (parche P3b) quita al usuario de clients Y de
# users, y conserva a los demás.
jq --arg u bob '.inbounds |= map(if .settings.clients then .settings.clients |= map(select(.email != $u)) else . end | if .settings.users then .settings.users |= map(select(.email != $u)) else . end)' \
  "$TMPDIR_TEST/xray/config.json" > "$TMPDIR_TEST/xray/config-del.json" 2>/dev/null \
  || fail "filtro jq de del_xray ejecuta"
if ! jq -e --arg u bob '.inbounds[]?.settings.clients[]? | select(.email==$u)' "$TMPDIR_TEST/xray/config-del.json" >/dev/null 2>&1 \
   && ! jq -e --arg u bob '.inbounds[]?.settings.users[]? | select(.email==$u)' "$TMPDIR_TEST/xray/config-del.json" >/dev/null 2>&1 \
   && jq -e --arg u carol '.inbounds[]?.settings.users[]? | select(.email==$u)' "$TMPDIR_TEST/xray/config-del.json" >/dev/null 2>&1; then
  ok "filtro del_xray: quita clients+users del usuario, conserva otros"
else
  fail "filtro del_xray: quita clients+users del usuario, conserva otros"
fi

printf 'xray-family tests: %s/%s checks ok\n' "$((CHECKS - FAILURES))" "$CHECKS"
exit "$FAILURES"
