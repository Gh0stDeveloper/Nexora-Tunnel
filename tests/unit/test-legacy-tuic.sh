#!/usr/bin/env bash
# Regresión TUIC (sing-box) — worker B, 2026-12-01.
#
# Comprueba en el árbol integrado (módulo + menú + archivos compartidos):
#   1. El módulo 66-tuic.sh existe y el manifiesto lo lista entre 65 y 70.
#   2. El módulo NO duplica la descarga de sing-box: el saneador exige
#      exactamente UNA ocurrencia de la URL del .deb en todo el
#      instalador (63-hysteria.sh) y reescribe las líneas dpkg/hold/rm;
#      si 66-tuic.sh trajera alguna, el saneador fallaría cerrado o el
#      test de anclas (test-legacy-module-anchors.sh) rompería.
#   3. Puertos: TUIC_PORT=443 (UDP); el TCP 443 sigue siendo de Xray y
#      el 443 está en la lista UDP del firewall (40-base.sh).
#   4. Convivencia sing-box: TUIC tiene config y servicio propios
#      (no toca /etc/hysteria1/config.json), TLS con el cert de Xray,
#      users.txt modo 600 con 4 campos, expiración por $NF.
#   5. Menú: funciones add/del/extend/list/show_tuic + print_tuic_link,
#      etiqueta [12] una sola vez y brazo 12, enlace tuic:// con sni,
#      alpn=h3 y congestion_control=bbr.
#   6. Simulación con stubs: tuic-sync-config genera una config válida
#      desde users.txt (incluido el caso de 0 usuarios) y tuic-exp poda
#      los expirados y reinicia el servicio.
# No ejecuta el instalador: todo es lectura estática + scripts extraídos
# con binarios falsos (sing-box, systemctl, logger) en PATH.
set -u
umask 077
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
MODULE="$ROOT/legacy/modules/66-tuic.sh"
MENU="$ROOT/legacy/menu/menu.sh"
PROMPTS="$ROOT/legacy/modules/30-prompts.sh"
BASE="$ROOT/legacy/modules/40-base.sh"
MANIFEST="$ROOT/legacy/manifest.sha256"
FAILURES=0
CHECKS=0

ok()   { CHECKS=$((CHECKS + 1)); printf 'ok %s\n' "$1"; }
fail() { CHECKS=$((CHECKS + 1)); FAILURES=$((FAILURES + 1)); printf 'FAIL %s\n' "$1" >&2; }

# 1. Módulo y manifiesto.
if [[ -f "$MODULE" ]]; then
  ok "existe legacy/modules/66-tuic.sh"
else
  fail "existe legacy/modules/66-tuic.sh"
fi
if grep -q '^[^#].*  modules/66-tuic.sh$' "$MANIFEST"; then
  ok "66-tuic.sh listado en legacy/manifest.sha256"
else
  fail "66-tuic.sh listado en legacy/manifest.sha256"
fi
if [[ -f "$MANIFEST" ]]; then
  _l65=$(grep -n 'modules/65-udp-zivpn.sh' "$MANIFEST" | cut -d: -f1 | head -n 1)
  _l66=$(grep -n 'modules/66-tuic.sh' "$MANIFEST" | cut -d: -f1 | head -n 1)
  _l70=$(grep -n 'modules/70-menu.sh' "$MANIFEST" | cut -d: -f1 | head -n 1)
  if [[ -n "$_l65" && -n "$_l66" && -n "$_l70" && "$_l65" -lt "$_l66" && "$_l66" -lt "$_l70" ]]; then
    ok "orden en el manifiesto: 65 < 66 < 70"
  else
    fail "orden en el manifiesto: 65 < 66 < 70"
  fi
fi

# 2. Sin duplicar la descarga de sing-box (red del saneador).
if grep -q 'sing-box_1\.12\.22_linux_amd64\.deb' "$MODULE"; then
  fail "66-tuic.sh no contiene la URL del .deb de sing-box"
else
  ok "66-tuic.sh no contiene la URL del .deb de sing-box"
fi
for _line in 'dpkg -i /tmp/sing-box.deb' 'apt-mark hold sing-box' 'rm -f /tmp/sing-box.deb'; do
  if grep -qxF "$_line" "$MODULE"; then
    fail "66-tuic.sh no contiene la línea reescrita: $_line"
  else
    ok "66-tuic.sh no contiene la línea reescrita: $_line"
  fi
done
if grep -q 'command -v sing-box' "$MODULE"; then
  ok "66-tuic.sh exige sing-box instalado (módulo 63) en vez de descargarlo"
else
  fail "66-tuic.sh exige sing-box instalado (módulo 63) en vez de descargarlo"
fi

# 3. Puertos.
if grep -q '^TUIC_PORT="443"$' "$PROMPTS"; then
  ok "TUIC_PORT=443 definido en 30-prompts.sh"
else
  fail "TUIC_PORT=443 definido en 30-prompts.sh"
fi
_udp_line="$(grep -F '_nexora_tunnel_fw_udp_ports=(' "$BASE" | head -n 1)"
if printf '%s' "$_udp_line" | grep -Eq '(^|[[:space:]])"\$TUIC_PORT"([[:space:]]|\))'; then
  ok "UDP 443 (\$TUIC_PORT) en _nexora_tunnel_fw_udp_ports de 40-base.sh"
else
  fail "UDP 443 (\$TUIC_PORT) en _nexora_tunnel_fw_udp_ports de 40-base.sh"
fi
_tcp_line="$(grep -F '_nexora_tunnel_fw_tcp_ports=(' "$BASE" | head -n 1)"
if printf '%s' "$_tcp_line" | grep -Eq '(^|[[:space:]])443([[:space:]]|\))'; then
  ok "TCP 443 sigue en _nexora_tunnel_fw_tcp_ports (Xray)"
else
  fail "TCP 443 sigue en _nexora_tunnel_fw_tcp_ports (Xray)"
fi
if grep -q 'iptables -C INPUT -p udp --dport "\$TUIC_PORT" -j ACCEPT' "$MODULE" &&
   grep -q 'iptables -I INPUT -p udp --dport "\$TUIC_PORT" -j ACCEPT' "$MODULE"; then
  ok "regla iptables UDP idempotente en 66-tuic.sh"
else
  fail "regla iptables UDP idempotente en 66-tuic.sh"
fi

# 4. Convivencia sing-box: config y servicio propios.
for _pat in 'type: "tuic"' 'congestion_control: "bbr"' '/etc/tuic/tuic.crt' '/etc/tuic/tuic.key' \
           '/etc/tuic/config.json' 'tuic-server.service' 'sing-box run -c /etc/tuic/config.json' \
           'sing-box check' '/etc/tuic/users.txt' 'chmod 600 /etc/tuic/users.txt'; do
  if grep -qF "$_pat" "$MODULE"; then
    ok "66-tuic.sh contiene: $_pat"
  else
    fail "66-tuic.sh contiene: $_pat"
  fi
done
# La config de Hysteria v1 solo se menciona en comentarios del módulo
# (para explicar por qué NO se fusiona); ninguna línea de código la toca.
if grep -v '^[[:space:]]*#' "$MODULE" | grep -q '/etc/hysteria1/config.json'; then
  fail "66-tuic.sh no toca /etc/hysteria1/config.json"
else
  ok "66-tuic.sh no toca /etc/hysteria1/config.json"
fi
if grep -q 'tuic-sync-config' "$MODULE" && grep -q 'tuic-exp' "$MODULE" &&
   grep -q '/etc/cron.d/tuic-expiry' "$MODULE"; then
  ok "sincronizador + expiración TUIC presentes en 66-tuic.sh"
else
  fail "sincronizador + expiración TUIC presentes en 66-tuic.sh"
fi
# La expiración usa el ÚLTIMO campo ($NF), como el resto de protocolos.
if grep -q '\$NF < d' "$MODULE"; then
  ok "tuic-exp poda por el último campo (expiración)"
else
  fail "tuic-exp poda por el último campo (expiración)"
fi

# 5. Menú.
for _fn in add_tuic del_tuic extend_tuic list_tuic show_tuic print_tuic_link tuic_limit_get tuic_limit_set tuic_limit_del; do
  if grep -q "^${_fn}() {" "$MENU"; then
    ok "menú define ${_fn}()"
  else
    fail "menú define ${_fn}()"
  fi
done
# TUIC vive en Cuentas por protocolo (opción 06 de ese submenú).
_label_count=$(grep -cF 'proto_menu_item 06 tuic "TUIC"' "$MENU")
if [[ "$_label_count" == 1 ]]; then
  ok "etiqueta [06] TUIC aparece exactamente una vez en Cuentas por protocolo"
else
  fail "etiqueta [06] TUIC aparece exactamente una vez en Cuentas por protocolo (veces: $_label_count)"
fi
if grep -Fq '6|06) tuic_accounts_menu ;;' "$MENU" && grep -Fq '1) add_tuic ;; 2) extend_tuic ;; 3) del_tuic ;; 4) list_tuic ;; 5) show_tuic ;;' "$MENU"; then
  ok "brazo 6|06) tuic_accounts_menu y submenú TUIC cableado"
else
  fail "brazo 6|06) tuic_accounts_menu y submenú TUIC cableado"
fi
for _pat in 'tuic://${encoded_uuid}:${encoded_pass}@${DOMAIN}:${TUIC_PORT}?sni=${DOMAIN}&alpn=h3&congestion_control=bbr' 'TUIC_USER_DB="/etc/tuic/users.txt"' 'TUIC_PORT="${TUIC_PORT:-443}"'; do
  if grep -qF "$_pat" "$MENU"; then
    ok "menú contiene: $_pat"
  else
    fail "menú contiene: $_pat"
  fi
done
if grep -q 'tuic-server' "$MENU"; then
  ok "menú referencia tuic-server (control de servicios)"
else
  fail "menú referencia tuic-server (control de servicios)"
fi

# Sintaxis.
if bash -n "$MODULE"; then
  ok "bash -n 66-tuic.sh"
else
  fail "bash -n 66-tuic.sh"
fi
if bash -n "$MENU"; then
  ok "bash -n menu.sh"
else
  fail "bash -n menu.sh"
fi

# 6. Simulación con stubs (no toca el sistema: todo bajo $WORK).
WORK="$(mktemp -d /tmp/nexora-tunnel-tuic-test.XXXXXX)"
trap 'rm -rf "${WORK:-}"' EXIT
mkdir -p "$WORK/bin" "$WORK/tuic" "$WORK/libexec" "$WORK/lock" "$WORK/deekayvpn"
printf 'ghostservers.xyz\n' > "$WORK/deekayvpn/domain.txt"
# Stub sing-box: `check -c FILE` valida la estructura con jq.
cat > "$WORK/bin/sing-box" <<'EOF_STUB_SB'
#!/usr/bin/env bash
# Stub: solo valida la estructura de la config TUIC generada.
[[ "$1" == "check" && "$2" == "-c" && -f "${3:-}" ]] || exit 1
jq -e '
  .inbounds[0].type == "tuic"
  and .inbounds[0].listen_port == 443
  and .inbounds[0].congestion_control == "bbr"
  and .inbounds[0].tls.enabled == true
  and (.inbounds[0].tls.alpn | index("h3") != null)
  and (.inbounds[0].users | map(.uuid | test("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$")) | all)
' "$3" >/dev/null
EOF_STUB_SB
cat > "$WORK/bin/systemctl" <<'EOF_STUB_SYS'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${TUIC_TEST_SYSTEMCTL_LOG:?}"
exit 0
EOF_STUB_SYS
cat > "$WORK/bin/logger" <<'EOF_STUB_LOG'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${TUIC_TEST_LOGGER_LOG:?}"
exit 0
EOF_STUB_LOG
chmod +x "$WORK/bin/sing-box" "$WORK/bin/systemctl" "$WORK/bin/logger"
export PATH="$WORK/bin:$PATH"
export TUIC_TEST_SYSTEMCTL_LOG="$WORK/systemctl.log"
export TUIC_TEST_LOGGER_LOG="$WORK/logger.log"
: > "$TUIC_TEST_SYSTEMCTL_LOG"; : > "$TUIC_TEST_LOGGER_LOG"

# Extrae tuic-sync-config del módulo y re-enraíza rutas a $WORK.
awk "/^cat <<'EOF_TUIC_SYNC'/{f=1; next} /^EOF_TUIC_SYNC$/{f=0} f" "$MODULE" > "$WORK/libexec/tuic-sync-config"
sed -i -e "s|/etc/tuic|$WORK/tuic|g" -e "s|/etc/nexora-tunnel/deekayvpn/domain.txt|$WORK/deekayvpn/domain.txt|g" "$WORK/libexec/tuic-sync-config"
chmod +x "$WORK/libexec/tuic-sync-config"
if bash -n "$WORK/libexec/tuic-sync-config"; then
  ok "bash -n tuic-sync-config extraído"
else
  fail "bash -n tuic-sync-config extraído"
fi

printf 'alice 11111111-1111-4111-8111-111111111111 pass-alice-1 2099-12-31\nbob 22222222-2222-4222-8222-222222222222 pass-bob-2 2099-06-30\n' > "$WORK/tuic/users.txt"
chmod 600 "$WORK/tuic/users.txt"
if TUIC_PORT=443 "$WORK/libexec/tuic-sync-config"; then
  ok "tuic-sync-config genera config con 2 usuarios"
else
  fail "tuic-sync-config genera config con 2 usuarios"
fi
if jq -e '(.inbounds[0].users | length) == 2
  and .inbounds[0].users[0].name == "alice" and .inbounds[0].users[0].uuid == "11111111-1111-4111-8111-111111111111" and .inbounds[0].users[0].password == "pass-alice-1"
  and .inbounds[0].users[1].name == "bob"
  and .inbounds[0].tls.server_name == "ghostservers.xyz"
  and .inbounds[0].tls.certificate_path == "'"$WORK"'/tuic/tuic.crt"' "$WORK/tuic/config.json" >/dev/null; then
  ok "config generada: usuarios, SNI y rutas TLS correctos"
else
  fail "config generada: usuarios, SNI y rutas TLS correctos"
fi
# Base vacía: 0 usuarios, config válida con users=[].
: > "$WORK/tuic/users.txt"
if TUIC_PORT=443 "$WORK/libexec/tuic-sync-config" &&
   jq -e '.inbounds[0].users == []' "$WORK/tuic/config.json" >/dev/null; then
  ok "tuic-sync-config con 0 usuarios genera users=[]"
else
  fail "tuic-sync-config con 0 usuarios genera users=[]"
fi

# Extrae tuic-exp del módulo y re-enraíza rutas a $WORK.
awk "/^cat <<'EOF_TUIC_EXP'/{f=1; next} /^EOF_TUIC_EXP$/{f=0} f" "$MODULE" > "$WORK/tuic-exp"
sed -i -e "s|/etc/tuic|$WORK/tuic|g" -e "s|/usr/local/libexec/tuic-sync-config|$WORK/libexec/tuic-sync-config|g" -e "s|/run/lock/tuic-config.lock|$WORK/lock/tuic-config.lock|g" "$WORK/tuic-exp"
chmod +x "$WORK/tuic-exp"
if bash -n "$WORK/tuic-exp"; then
  ok "bash -n tuic-exp extraído"
else
  fail "bash -n tuic-exp extraído"
fi
printf 'viejo 33333333-3333-4333-8333-333333333333 pass-viejo 2001-01-01\nvigente 44444444-4444-4444-8444-444444444444 pass-vigente 2099-12-31\n' > "$WORK/tuic/users.txt"
if TUIC_PORT=443 "$WORK/tuic-exp"; then
  ok "tuic-exp corre sin error"
else
  fail "tuic-exp corre sin error"
fi
if [[ "$(cat "$WORK/tuic/users.txt")" == 'vigente 44444444-4444-4444-8444-444444444444 pass-vigente 2099-12-31' ]]; then
  ok "tuic-exp poda al expirado y conserva al vigente"
else
  fail "tuic-exp poda al expirado y conserva al vigente"
fi
if jq -e '.inbounds[0].users | length == 1 and .[0].name == "vigente"' "$WORK/tuic/config.json" >/dev/null; then
  ok "tuic-exp regenera la config sin el expirado"
else
  fail "tuic-exp regenera la config sin el expirado"
fi
if grep -q 'restart tuic-server' "$TUIC_TEST_SYSTEMCTL_LOG"; then
  ok "tuic-exp reinicia tuic-server tras podar"
else
  fail "tuic-exp reinicia tuic-server tras podar"
fi
# Sin expirados: no reinicia.
: > "$TUIC_TEST_SYSTEMCTL_LOG"
if TUIC_PORT=443 "$WORK/tuic-exp" && ! grep -q 'restart tuic-server' "$TUIC_TEST_SYSTEMCTL_LOG"; then
  ok "tuic-exp sin expirados no reinicia nada"
else
  fail "tuic-exp sin expirados no reinicia nada"
fi

printf 'legacy tuic: %s/%s checks ok\n' "$((CHECKS - FAILURES))" "$CHECKS"
exit "$FAILURES"
