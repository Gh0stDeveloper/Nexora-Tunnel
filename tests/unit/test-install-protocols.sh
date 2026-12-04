#!/usr/bin/env bash
# Tests de la sección INSTALAR PROTOCOLOS (opción 06 del menú principal).
# Las 15 funciones viven dentro de legacy/menu/menu.sh (bloque
# "INSTALAR PROTOCOLOS (opción 06)"); este test EXTRAE ese bloque a
# un archivo temporal y lo verifica ahí (bash -n, shellcheck, paleta,
# detección, guardas, túnel, submenú, simulación). Así se prueba el
# código tal como quedó tras el splice, no un borrador aparte.
# Fase 0: bash -n + shellcheck + paleta sobre el bloque extraído.
# Fase 1: detección (proto_is_installed) con stubs, guardas
# (proto_require_installed), aviso del túnel y submenú — sin tocar
# /etc ni /usr, con binarios falsos en PATH, unidades falsas en
# PROTO_UNIT_DIR y configs en un tmp.
# Fase 2: simulación de las 11 instalaciones dentro de un namespace
# de usuario+montaje (unshare -rm, con --propagation private para
# que los enlaces no se propaguen al padre) con /etc, /usr/local,
# /var/lib, /var/www, /opt, /usr/share y /run enlazados a un tmp, y
# con systemctl/apt-get/curl/tar/unzip stubbeados. Sin red, sin
# systemd real y sin tocar la caja.
# Si se ejecuta con INSTALL_PROTO_SIM=1, solo corre la fase 2 (es el
# re-ejecutar dentro del namespace); el padre la lanza con unshare.
set -u
umask 077
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
FUNCS=""  # se fija tras definir T (extracción del bloque de menu.sh)
FAILURES=0
CHECKS=0

ok()   { CHECKS=$((CHECKS + 1)); printf 'ok %s\n' "$1"; }
fail() { CHECKS=$((CHECKS + 1)); FAILURES=$((FAILURES + 1)); printf 'FAIL %s\n' "$1" >&2; }

if [[ "${INSTALL_PROTO_SIM:-0}" == 1 ]]; then
  T="${INSTALL_PROTO_T:?falta INSTALL_PROTO_T}"
else
  T="$(mktemp -d /tmp/install-proto.XXXXXX)"
  trap 'rm -rf "$T"' EXIT
fi

# Extrae el bloque INSTALAR PROTOCOLOS de legacy/menu/menu.sh (desde su
# cabecera hasta el comentario de install_slipstream(), exclusivo).
MENU_SH="$ROOT/legacy/menu/menu.sh"
FUNCS="$T/install-functions.sh"
awk 'index($0, "# --- INSTALAR PROTOCOLOS") == 1 {f=1} index($0, "# Instala SlipStream + Dante SOCKS") == 1 {f=0} f' "$MENU_SH" > "$FUNCS"
# El splice deja una línea en blanco entre el bloque y el comentario de
# install_slipstream(); se quita para que el extraído sea el bloque exacto.
perl -0777 -pi -e 's/\n+$/\n/' "$FUNCS"
[[ -s "$FUNCS" ]] || { echo "no se pudo extraer el bloque INSTALAR PROTOCOLOS de $MENU_SH" >&2; exit 1; }
grep -q '^install_protocols_menu() {' "$FUNCS" || { echo "bloque extraído incompleto (sin install_protocols_menu)" >&2; exit 1; }
SYSLOG="$T/systemctl.log"
: > "$SYSLOG"

# --- Globales del menú (falsos, fieles en lo que importa) ---
export DOMAIN="test.example.com"
export RED='' GREEN='' YELLOW='' BLUE='' CYAN='' MAGENTA='' WHITE='' NC='' BOLD=''
clear() { :; }
pause_return() { return 0; }
xray_service_restart() { echo "xray_service_restart" >> "$SYSLOG"; systemctl restart xray; }

# --- Fase 0: sintaxis, shellcheck, paleta, inventario ---
phase0() {
  bash -n "$FUNCS" && ok "bash -n install-functions.sh" || fail "bash -n install-functions.sh"
  bash -n "${BASH_SOURCE[0]}" && ok "bash -n test-install-protocols.sh" || fail "bash -n test-install-protocols.sh"
  # El bloque extraído no lleva shebang: --shell=bash suple el .shellcheckrc del repo.
  if shellcheck --shell=bash -S error "$FUNCS" >/dev/null 2>&1; then ok "shellcheck -S error install-functions.sh"; else fail "shellcheck -S error install-functions.sh"; fi
  if shellcheck -S error "${BASH_SOURCE[0]}" >/dev/null 2>&1; then ok "shellcheck -S error test-install-protocols.sh"; else fail "shellcheck -S error test-install-protocols.sh"; fi
  if grep -q 'GREEN\|CYAN\|MAGENTA' "$FUNCS"; then fail "paleta: install-functions.sh usa GREEN/CYAN/MAGENTA"; else ok "paleta: solo BLUE/WHITE/RED/YELLOW"; fi
  if grep -v '^[[:space:]]*#' "$FUNCS" | grep -q 'read -rsp\|read -s'; then fail "contraseñas: hay read -s en install-functions.sh"; else ok "contraseñas visibles: ningún read -s"; fi
  if grep -q 'Hex Tunnel' "$FUNCS"; then fail "nombre: queda 'Hex Tunnel' en install-functions.sh"; else ok "nombre: Nexora Tunnel (sin 'Hex Tunnel')"; fi
  grep -q 'Nexora Tunnel' "$FUNCS" && ok "nombre: 'Nexora Tunnel' presente" || fail "nombre: 'Nexora Tunnel' presente"
  if grep -v '^[[:space:]]*#' "$FUNCS" | grep -q 'netfilter-persistent'; then fail "firewall: hay netfilter-persistent en install-functions.sh"; else ok "firewall: sin netfilter-persistent"; fi
  if grep -Eq '^[[:space:]]*iptables' "$FUNCS"; then fail "firewall: hay iptables en vivo en install-functions.sh"; else ok "firewall: sin iptables en vivo (solo dentro de unidades *-nat)"; fi
  if grep -Eq '(^|[[:space:];])reboot([[:space:];]|$)' "$FUNCS"; then fail "sin reboot: hay reboot en install-functions.sh"; else ok "sin reboot en install-functions.sh"; fi
  local _f=""
  for _f in proto_is_installed proto_status_line proto_require_installed install_protocols_menu install_tuic install_wireguard install_openvpn install_ikev2 install_openconnect install_mtproto install_naiveproxy install_snell install_brook install_xray_reality install_xray_shadowsocks; do
    grep -q "^${_f}() {" "$FUNCS" && ok "existe ${_f}()" || fail "existe ${_f}()"
  done
  # Integridad del splice en menu.sh: guardas por clave y líneas NO INSTALADO.
  local _k="" _want=0 _got=0
  for _k in wireguard:3 openvpn:3 ikev2:3 openconnect:3 tuic:3 naiveproxy:3 brook:4 reality:1 shadowsocks:1 mtproto:1 snell:1; do
    _want="${_k##*:}"; _k="${_k%%:*}"
    _got="$(grep -c "proto_require_installed ${_k} ||" "$MENU_SH" || true)"
    [[ "$_got" == "$_want" ]] && ok "splice: ${_k} tiene ${_want} guarda(s)" || fail "splice: ${_k} tiene ${_got} guarda(s), se esperaban ${_want}"
  done
  _got="$(grep -c 'if ! proto_is_installed ' "$MENU_SH" || true)"
  # 17: la 17.ª es link_openvpn (enlace de descarga del .ovpn).
  [[ "$_got" == 17 ]] && ok "splice: 17 líneas NO INSTALADO en list_/show_" || fail "splice: ${_got} líneas NO INSTALADO, se esperaban 17"
  grep -Fq '[${BLUE}06${NC}] Instalar protocolos' "$MENU_SH" && ok "splice: etiqueta 06" || fail "splice: etiqueta 06"
  grep -Fq '6|06) install_protocols_menu ;;' "$MENU_SH" && ok "splice: brazo case 06" || fail "splice: brazo case 06"
}

# --- Fase 1: detección con stubs ---
setup_phase1() {
  mkdir -p "$T/bin" "$T/units" "$T/etc"
  local _b=""
  for _b in sing-box wg openvpn ipsec ocserv mtg caddy-naive snell-server brook xray hysteria2 zivpn sshd; do
    printf '#!/bin/bash\nexit 0\n' > "$T/bin/$_b"
    chmod +x "$T/bin/$_b"
  done
  # curl falso: CURL_FAIL=1 simula que no se puede determinar la IP.
  cat > "$T/bin/curl" <<'EOF_STUB'
#!/bin/bash
if [[ "${CURL_FAIL:-0}" == 1 ]]; then exit 1; fi
printf '%s' "${CURL_IP:-}"
exit 0
EOF_STUB
  chmod +x "$T/bin/curl"
  export PATH="$T/bin:$PATH"
  export PROTO_UNIT_DIR="$T/units"
  export TUIC_CONFIG="$T/etc/tuic-config.json" TUIC_USER_DB="$T/etc/tuic-users.txt"
  export WG_CONF="$T/etc/wg0.conf" WG_SERVER_KEY="$T/etc/wg-server.key"
  export OVPN_TCP_CONF="$T/etc/ovpn-tcp.conf" OVPN_UDP_CONF="$T/etc/ovpn-udp.conf" OVPN_CA="$T/etc/ovpn-ca.crt"
  export IPSEC_CONF="$T/etc/ipsec.conf" IKEV2_CA="$T/etc/ikev2-ca.pem"
  export OCSERV_CONF="$T/etc/ocserv.conf" OCSERV_PASSWD="$T/etc/ocpasswd"
  export MTPROTO_SECRET_FILE="$T/etc/mtproto-secret.txt"
  export NAIVE_CONFIG="$T/etc/Caddyfile" NAIVE_USER_DB="$T/etc/naive-users.txt"
  export SNELL_CONFIG="$T/etc/snell.conf"
  export BROOK_USER_DB="$T/etc/brook-users.txt"
  export XRAY_CONFIG="$T/etc/xray-config.json" XRAY_REALITY_ENV="$T/etc/reality.env" XRAY_SS_DB="$T/etc/shadowsocks.txt"
  export HYST_CONFIG="$T/etc/hyst1-config.json" HYST_USER_DB="$T/etc/hyst1-users.txt"
  export HYST2_CONFIG="$T/etc/hyst2-config.json" HYST2_USER_DB="$T/etc/hyst2-users.txt"
  export ZIVPN_CONFIG="$T/etc/zivpn-config.json" ZIVPN_USER_DB="$T/etc/zivpn-users.txt"
  export SLOWDNS_BIN="$T/etc/sldns-server" SLOWDNS_KEY="$T/etc/slowdns.key" SLOWDNS_PUB="$T/etc/slowdns.pub"
  export UDP_CUSTOM_BIN="$T/etc/udp-custom" UDP_CUSTOM_CONFIG="$T/etc/udp-config.json"
  export SLIPSTREAM_BIN="$T/etc/slipstream-server" SLIPSTREAM_DOMAIN_FILE="$T/etc/slipstream_domain.txt"
  export SSHD_CONFIG="$T/etc/sshd_config"
}

# Crea el estado "todo instalado" (binarios + unidades + configs).
setup_all_installed() {
  local _u=""
  for _u in tuic-server.service wg-quick@wg0.service openvpn-server@server-tcp.service openvpn-server@server-udp.service strongswan-starter.service ocserv.service mtproto.service naiveproxy.service snell-server.service brook-server.service xray.service hysteria-server.service hysteria2-server.service zivpn.service server-sldns.service udp-custom.service slipstream.service ssh.service; do
    : > "$T/units/$_u"
  done
  printf '{}' > "$TUIC_CONFIG"
  printf 'default 11111111-1111-1111-1111-111111111111 secretpass 2099-01-01\n' > "$TUIC_USER_DB"
  printf '[Interface]\n' > "$WG_CONF"
  printf 'FAKE-SERVER-KEY\n' > "$WG_SERVER_KEY"
  printf 'port 1194\n' > "$OVPN_TCP_CONF"; printf 'port 1194\n' > "$OVPN_UDP_CONF"; printf 'FAKE-CA\n' > "$OVPN_CA"
  printf 'config setup\n' > "$IPSEC_CONF"; printf 'FAKE-CA\n' > "$IKEV2_CA"
  printf 'auth = "plain"\n' > "$OCSERV_CONF"; printf 'alice:fakehash\n' > "$OCSERV_PASSWD"
  printf 'ee0123456789abcdef0123456789abcdef676f6f676c652e636f6d\n' > "$MTPROTO_SECRET_FILE"
  printf ':8445 {\n\tforward_proxy {\n\t\tbasic_auth naive secret\n\t}\n}\n' > "$NAIVE_CONFIG"
  printf 'naive secretpass 2099-01-01\n' > "$NAIVE_USER_DB"
  printf '[snell-server]\nlisten = 0.0.0.0:8446\npsk = 0123456789abcdef0123456789abcdef\nipv6 = false\n' > "$SNELL_CONFIG"
  printf 'default brookpass 2099-01-01\n' > "$BROOK_USER_DB"
  cat > "$XRAY_CONFIG" <<'EOF_XRAY'
{"inbounds": [{"tag": "vless-reality", "port": 8443, "protocol": "vless"}, {"tag": "shadowsocks-2022", "port": 8388, "protocol": "shadowsocks"}, {"tag": "shadowsocks-legacy", "port": 8389, "protocol": "shadowsocks"}], "outbounds": [{"protocol": "freedom"}]}
EOF_XRAY
  printf 'REALITY_PRIVATE_KEY=fakepriv\nREALITY_PUBLIC_KEY=fakepub\n' > "$XRAY_REALITY_ENV"
  : > "$XRAY_SS_DB"
  printf '{}' > "$HYST_CONFIG"; printf 'alice secretpass 2099-01-01\n' > "$HYST_USER_DB"
  printf '{}' > "$HYST2_CONFIG"; printf 'alice secretpass 2099-01-01\n' > "$HYST2_USER_DB"
  printf '{}' > "$ZIVPN_CONFIG"; printf 'alice secretpass 2099-01-01\n' > "$ZIVPN_USER_DB"
  printf '#!/bin/bash\nexit 0\n' > "$SLOWDNS_BIN"; chmod +x "$SLOWDNS_BIN"
  printf 'FAKE-KEY\n' > "$SLOWDNS_KEY"; printf 'FAKE-PUB\n' > "$SLOWDNS_PUB"
  printf '#!/bin/bash\nexit 0\n' > "$UDP_CUSTOM_BIN"; chmod +x "$UDP_CUSTOM_BIN"
  printf '{"listen":":36717"}' > "$UDP_CUSTOM_CONFIG"
  printf '#!/bin/bash\nexit 0\n' > "$SLIPSTREAM_BIN"; chmod +x "$SLIPSTREAM_BIN"
  printf 'test.example.com\n' > "$SLIPSTREAM_DOMAIN_FILE"
  printf 'Port 22\n' > "$SSHD_CONFIG"
}

ALL_KEYS=(tuic wireguard openvpn ikev2 openconnect mtproto naiveproxy snell brook reality shadowsocks xray hysteria hysteria2 zivpn slowdns udp-custom slipstream ssh)

phase1_detection() {
  local _k=""
  setup_all_installed
  for _k in "${ALL_KEYS[@]}"; do
    proto_is_installed "$_k" && ok "detección: $_k instalado (todo presente)" || fail "detección: $_k instalado (todo presente)"
  done
  # 1. Binario ausente -> NO instalado.
  mv "$T/bin/sing-box" "$T/bin/sing-box.bak"; hash -r
  ! proto_is_installed tuic && ok "detección: TUIC sin sing-box -> no instalado" || fail "detección: TUIC sin sing-box -> no instalado"
  ! proto_is_installed hysteria && ok "detección: Hysteria v1 sin sing-box -> no instalado" || fail "detección: Hysteria v1 sin sing-box -> no instalado"
  mv "$T/bin/sing-box.bak" "$T/bin/sing-box"; hash -r
  # 2. Unidad ausente -> NO instalado.
  rm -f "$T/units/tuic-server.service"
  ! proto_is_installed tuic && ok "detección: TUIC sin unidad -> no instalado" || fail "detección: TUIC sin unidad -> no instalado"
  : > "$T/units/tuic-server.service"
  # 3. Config ausente -> NO instalado.
  rm -f "$TUIC_CONFIG"
  ! proto_is_installed tuic && ok "detección: TUIC sin config -> no instalado" || fail "detección: TUIC sin config -> no instalado"
  printf '{}' > "$TUIC_CONFIG"
  # 4. users.txt ausente -> NO instalado. Una DB vacía pero existente es
  #    un sistema instalado sin cuentas: add_* es quien la puebla, así que
  #    la detección exige -f (existe), no -s (no vacía). Las claves y
  #    secretos (server.key, secret.txt, reality.env) sí se exigen -s.
  rm -f "$TUIC_USER_DB"
  ! proto_is_installed tuic && ok "detección: TUIC sin users.txt -> no instalado" || fail "detección: TUIC sin users.txt -> no instalado"
  : > "$TUIC_USER_DB"
  proto_is_installed tuic && ok "detección: TUIC con users.txt vacío sigue instalado" || fail "detección: TUIC con users.txt vacío sigue instalado"
  printf 'default 11111111-1111-1111-1111-111111111111 secretpass 2099-01-01\n' > "$TUIC_USER_DB"
  # 5. Reality: sin inbound -> NO instalado; sin reality.env -> NO.
  jq 'del(.inbounds[] | select(.tag == "vless-reality"))' "$XRAY_CONFIG" > "$T/etc/xray-noreality.json" && mv "$T/etc/xray-noreality.json" "$XRAY_CONFIG"
  ! proto_is_installed reality && ok "detección: Reality sin inbound -> no instalado" || fail "detección: Reality sin inbound -> no instalado"
  proto_is_installed xray && ok "detección: Xray sigue instalado sin el inbound Reality" || fail "detección: Xray sigue instalado sin el inbound Reality"
  setup_all_installed
  : > "$XRAY_REALITY_ENV"
  ! proto_is_installed reality && ok "detección: Reality con reality.env vacío -> no instalado" || fail "detección: Reality con reality.env vacío -> no instalado"
  setup_all_installed
  # 6. Shadowsocks: falta un inbound -> NO instalado.
  jq 'del(.inbounds[] | select(.tag == "shadowsocks-legacy"))' "$XRAY_CONFIG" > "$T/etc/xray-noss.json" && mv "$T/etc/xray-noss.json" "$XRAY_CONFIG"
  ! proto_is_installed shadowsocks && ok "detección: Shadowsocks sin inbound legacy -> no instalado" || fail "detección: Shadowsocks sin inbound legacy -> no instalado"
  setup_all_installed
  # 7. OpenVPN: falta una instancia -> NO instalado.
  rm -f "$T/units/openvpn-server@server-udp.service"
  ! proto_is_installed openvpn && ok "detección: OpenVPN sin instancia UDP -> no instalado" || fail "detección: OpenVPN sin instancia UDP -> no instalado"
  setup_all_installed
  # 8. IKEv2 acepta strongswan.service como alternativa a starter.
  rm -f "$T/units/strongswan-starter.service"; : > "$T/units/strongswan.service"
  proto_is_installed ikev2 && ok "detección: IKEv2 con strongswan.service (sin starter)" || fail "detección: IKEv2 con strongswan.service (sin starter)"
  setup_all_installed
  # 9. WireGuard acepta la plantilla wg-quick@.service.
  rm -f "$T/units/wg-quick@wg0.service"; : > "$T/units/wg-quick@.service"
  proto_is_installed wireguard && ok "detección: WireGuard con plantilla wg-quick@.service" || fail "detección: WireGuard con plantilla wg-quick@.service"
  setup_all_installed
  # 10. Snell sin psk -> NO instalado.
  printf '[snell-server]\nlisten = 0.0.0.0:8446\nipv6 = false\n' > "$SNELL_CONFIG"
  ! proto_is_installed snell && ok "detección: Snell sin psk -> no instalado" || fail "detección: Snell sin psk -> no instalado"
  setup_all_installed
  # 11. UDP Custom acepta /root/udp/config.json como alternativa.
  rm -f "$UDP_CUSTOM_CONFIG"
  ! proto_is_installed udp-custom && ok "detección: UDP Custom sin ninguna config -> no instalado" || fail "detección: UDP Custom sin ninguna config -> no instalado"
  setup_all_installed
  # 12. Clave desconocida -> NO instalado.
  ! proto_is_installed inventado && ok "detección: clave desconocida -> no instalado" || fail "detección: clave desconocida -> no instalado"
  # 13. proto_status_line.
  local _line=""
  _line="$(proto_status_line tuic "TUIC (UDP 443)")"
  case "$_line" in *"TUIC (UDP 443)"*"INSTALADO"*) ok "status_line: TUIC instalado" ;; *) fail "status_line: TUIC instalado" ;; esac
  rm -f "$TUIC_CONFIG"
  _line="$(proto_status_line tuic "TUIC (UDP 443)")"
  case "$_line" in *"NO INSTALADO"*) ok "status_line: TUIC no instalado" ;; *) fail "status_line: TUIC no instalado" ;; esac
  setup_all_installed
}

phase1_guards() {
  local _out="" _rc=0
  setup_all_installed
  # Guarda: instalado -> 0 y silencio.
  _out="$(proto_require_installed wireguard 2>&1)"; _rc=$?
  [[ "$_rc" == 0 && -z "$_out" ]] && ok "guarda: WireGuard instalado -> 0 silencioso" || fail "guarda: WireGuard instalado -> 0 silencioso"
  # Guarda: ausente -> 1 con el mensaje estándar exacto.
  rm -f "$WG_CONF"
  _out="$(proto_require_installed wireguard 2>&1)"; _rc=$?
  [[ "$_rc" == 1 ]] && ok "guarda: WireGuard ausente -> devuelve 1" || fail "guarda: WireGuard ausente -> devuelve 1"
  case "$_out" in
    *"Error: WireGuard no está instalado. Instálalo primero en el menú principal, opción 06 (Instalar protocolos)."* ) ok "guarda: mensaje estándar exacto" ;;
    *) fail "guarda: mensaje estándar exacto" ;;
  esac
  setup_all_installed
  # list_/show_ NO fallan: imprimen la línea de estado NO INSTALADO.
  rm -f "$TUIC_CONFIG"
  _out="$(proto_status_line tuic "TUIC (UDP 443)")"
  case "$_out" in *"NO INSTALADO"*) ok "list/show: TUIC ausente imprime NO INSTALADO (no falla)" ;; *) fail "list/show: TUIC ausente imprime NO INSTALADO (no falla)" ;; esac
  setup_all_installed
  # _proto_install_sing_box: sin helper -> 1.
  unset NEXORA_TUNNEL_PACKAGE_ROOT
  ! _proto_install_sing_box && ok "sing-box: sin helper -> falla cerrado" || fail "sing-box: sin helper -> falla cerrado"
  # _proto_install_sing_box: helper falso que "instala" sing-box.
  mkdir -p "$T/fake-helper/bin"
  cat > "$T/fake-helper/bin/nexora-tunnel-install-locked-component" <<'EOF_STUB'
#!/bin/bash
echo "locked-component $*" >> "$INSTALL_PROTO_SYSLOG"
[[ "$1" == "sing-box" ]] || exit 1
printf '#!/bin/bash\nexit 0\n' > "$INSTALL_PROTO_T/bin/sing-box"
chmod +x "$INSTALL_PROTO_T/bin/sing-box"
exit 0
EOF_STUB
  chmod +x "$T/fake-helper/bin/nexora-tunnel-install-locked-component"
  export INSTALL_PROTO_T="$T" INSTALL_PROTO_SYSLOG="$SYSLOG"
  export NEXORA_TUNNEL_PACKAGE_ROOT="$T/fake-helper"
  mv "$T/bin/sing-box" "$T/bin/sing-box.bak"; hash -r
  _proto_install_sing_box && ok "sing-box: helper falso lo instala" || fail "sing-box: helper falso lo instala"
  grep -Fq 'locked-component sing-box' "$SYSLOG" && ok "sing-box: helper llamado con 'sing-box'" || fail "sing-box: helper llamado con 'sing-box'"
  command -v sing-box >/dev/null 2>&1 && ok "sing-box: queda en PATH tras el helper" || fail "sing-box: queda en PATH tras el helper"
  unset NEXORA_TUNNEL_PACKAGE_ROOT
  mv "$T/bin/sing-box.bak" "$T/bin/sing-box" 2>/dev/null || true; hash -r
}

phase1_tunnel() {
  local _out="" _rc=0
  # (a) Sin SSH_CONNECTION -> sigue sin preguntar.
  unset SSH_CONNECTION NEXORA_TUNNEL_UPDATE_PUBLIC_IP
  _out="$(printf 'n\n' | _proto_tunnel_check "VLESS + Reality" 2>&1)"; _rc=$?
  [[ "$_rc" == 0 ]] && ok "túnel: sin SSH_CONNECTION -> sigue" || fail "túnel: sin SSH_CONNECTION -> sigue"
  # (b) Sesión por el túnel, responde no -> aborta.
  export SSH_CONNECTION="203.0.113.7 40000 22" NEXORA_TUNNEL_UPDATE_PUBLIC_IP="203.0.113.7"
  _out="$(printf 'n\n' | _proto_tunnel_check "VLESS + Reality" 2>&1)"; _rc=$?
  [[ "$_rc" == 1 ]] && ok "túnel: por el túnel + 'n' -> aborta" || fail "túnel: por el túnel + 'n' -> aborta"
  case "$_out" in *"Tu sesión pasa por el túnel Xray (IP remota 203.0.113.7); al reiniciar Xray se cortará."*) ok "túnel: aviso canónico con IP remota" ;; *) fail "túnel: aviso canónico con IP remota" ;; esac
  case "$_out" in *"Cancelado: no se cambió nada."*) ok "túnel: aborto limpio sin cambios" ;; *) fail "túnel: aborto limpio sin cambios" ;; esac
  # (c) Sesión por el túnel, responde sí -> sigue.
  _out="$(printf 's\n' | _proto_tunnel_check "VLESS + Reality" 2>&1)"; _rc=$?
  [[ "$_rc" == 0 ]] && ok "túnel: por el túnel + 's' -> sigue" || fail "túnel: por el túnel + 's' -> sigue"
  # (d) IP pública indeterminable -> avisa y pide confirmación.
  unset NEXORA_TUNNEL_UPDATE_PUBLIC_IP
  export CURL_FAIL=1
  _out="$(printf 'n\n' | _proto_tunnel_check "Shadowsocks" 2>&1)"; _rc=$?
  [[ "$_rc" == 1 ]] && ok "túnel: IP indeterminable + 'n' -> aborta" || fail "túnel: IP indeterminable + 'n' -> aborta"
  case "$_out" in *"No se pudo determinar la IP pública; no se puede comprobar si la sesión pasa por el túnel."*) ok "túnel: aviso de IP indeterminable" ;; *) fail "túnel: aviso de IP indeterminable" ;; esac
  unset CURL_FAIL
  # (e) Sesión directa (remota != pública) -> sigue sin preguntar.
  export NEXORA_TUNNEL_UPDATE_PUBLIC_IP="198.51.100.9"
  _out="$(printf 'n\n' | _proto_tunnel_check "VLESS + Reality" 2>&1)"; _rc=$?
  [[ "$_rc" == 0 ]] && ok "túnel: sesión directa -> sigue sin preguntar" || fail "túnel: sesión directa -> sigue sin preguntar"
  unset SSH_CONNECTION NEXORA_TUNNEL_UPDATE_PUBLIC_IP
}

phase1_menu() {
  local _out="" _rc=0
  setup_all_installed
  # Opción 0 -> vuelve.
  _out="$(printf '0\n' | install_protocols_menu 2>&1)"; _rc=$?
  [[ "$_rc" == 0 ]] && ok "menú: opción 0 vuelve" || fail "menú: opción 0 vuelve"
  case "$_out" in *"INSTALAR PROTOCOLOS — Nexora Tunnel"*) ok "menú: cabecera Nexora Tunnel" ;; *) fail "menú: cabecera Nexora Tunnel" ;; esac
  case "$_out" in *"TUIC (UDP 443)"*"INSTALADO"*) ok "menú: tabla con TUIC INSTALADO" ;; *) fail "menú: tabla con TUIC INSTALADO" ;; esac
  case "$_out" in *"Instalar todos los que falten"*) ok "menú: opción 12 presente" ;; *) fail "menú: opción 12 presente" ;; esac
  # Opción inválida -> mensaje rojo y sigue.
  _out="$(printf '99\n0\n' | install_protocols_menu 2>&1)"
  case "$_out" in *"Opción inválida."*) ok "menú: opción inválida avisa" ;; *) fail "menú: opción inválida avisa" ;; esac
  # Opción 1 con TUIC instalado, responde no -> cancela sin instalar.
  _out="$(printf '1\nn\n0\n' | install_protocols_menu 2>&1)"
  case "$_out" in *"ya está instalado."*"Cancelado: no se cambió nada."*) ok "menú: reinstalar + 'n' cancela" ;; *) fail "menú: reinstalar + 'n' cancela" ;; esac
  # Instalar todos con todo instalado -> 11 omitidos.
  _out="$(_proto_install_all 2>&1)"
  case "$_out" in *"0 instalado(s), 0 fallido(s), 11 omitido(s)"*) ok "instalar-todos: 11 omitidos con todo instalado" ;; *) fail "instalar-todos: 11 omitidos con todo instalado" ;; esac
}

# --- Fase 2: simulación dentro del namespace ---
# Stubs de comandos externos (viven en $T/bin, antes en PATH).
setup_sim_stubs() {
  cat > "$T/bin/systemctl" <<'EOF_STUB'
#!/bin/bash
echo "systemctl $*" >> "$INSTALL_PROTO_SYSLOG"
case "$1" in
  is-active) exit "${STUB_ACTIVE:-0}" ;;
  *) exit 0 ;;
esac
EOF_STUB
  cat > "$T/bin/apt-get" <<'EOF_STUB'
#!/bin/bash
echo "apt-get $*" >> "$INSTALL_PROTO_SYSLOG"
exit 0
EOF_STUB
  cat > "$T/bin/journalctl" <<'EOF_STUB'
#!/bin/bash
echo "journalctl $*" >> "$INSTALL_PROTO_SYSLOG"
exit 0
EOF_STUB
  cat > "$T/bin/modprobe" <<'EOF_STUB'
#!/bin/bash
echo "modprobe $*" >> "$INSTALL_PROTO_SYSLOG"
exit 1
EOF_STUB
  cat > "$T/bin/sysctl" <<'EOF_STUB'
#!/bin/bash
echo "sysctl $*" >> "$INSTALL_PROTO_SYSLOG"
exit 0
EOF_STUB
  cat > "$T/bin/ss" <<'EOF_STUB'
#!/bin/bash
echo "ss $*" >> "$INSTALL_PROTO_SYSLOG"
exit 0
EOF_STUB
  cat > "$T/bin/wg" <<'EOF_STUB'
#!/bin/bash
echo "wg $*" >> "$INSTALL_PROTO_SYSLOG"
case "$1" in
  genkey) echo "FAKEWGPRIVKEY0000000000000000000000000000000000000000000000=" ;;
  pubkey) cat >/dev/null; echo "FAKEWGPUBKEY00000000000000000000000000000000000000000000000=" ;;
  show) exit 1 ;;
  *) exit 0 ;;
esac
EOF_STUB
  cat > "$T/bin/openvpn" <<'EOF_STUB'
#!/bin/bash
echo "openvpn $*" >> "$INSTALL_PROTO_SYSLOG"
if [[ "$1" == "--genkey" ]]; then printf 'FAKE-TA-KEY\n' > "$3"; exit 0; fi
exit 0
EOF_STUB
  cat > "$T/bin/pki" <<'EOF_STUB'
#!/bin/bash
echo "pki $*" >> "$INSTALL_PROTO_SYSLOG"
case "$1" in
  --gen) echo "FAKE-RSA-KEY" ;;
  --self|--issue) echo "FAKE-CERT" ;;
  *) exit 0 ;;
esac
exit 0
EOF_STUB
  cat > "$T/bin/ipsec" <<'EOF_STUB'
#!/bin/bash
echo "ipsec $*" >> "$INSTALL_PROTO_SYSLOG"
exit 0
EOF_STUB
  cat > "$T/bin/ocserv" <<'EOF_STUB'
#!/bin/bash
exit 0
EOF_STUB
  cat > "$T/bin/ocpasswd" <<'EOF_STUB'
#!/bin/bash
echo "ocpasswd $*" >> "$INSTALL_PROTO_SYSLOG"
if [[ "$1" == "-c" ]]; then _f="$2"; _u="$3"; else _f="$1"; _u="$2"; fi
printf '%s:fakehash\n' "$_u" >> "$_f"
exit 0
EOF_STUB
  cat > "$T/bin/curl" <<'EOF_STUB'
#!/bin/bash
echo "curl $*" >> "$INSTALL_PROTO_SYSLOG"
_out=""; _url=""
while [[ $# -gt 0 ]]; do case "$1" in -o) _out="$2"; shift 2 ;; *) _url="$1"; shift ;; esac; done
case "$_url" in
  *mtg-2.3.0-checksums.txt)
    _asset="$(ls "$(dirname "$_out")"/*.tar.gz 2>/dev/null | head -n 1)"
    _sum="$(sha256sum "$_asset" 2>/dev/null | awk '{print $1}')"
    printf '%s  %s\n' "$_sum" "$(basename "$_asset")" > "$_out"
    ;;
  *brook*)
    cat > "$_out" <<'EOF_BIN'
#!/bin/bash
if [[ "$1" == "--version" ]]; then echo "Brook version v20270101"; exit 0; fi
if [[ "$1" == "link" ]]; then echo "brook://test.example.com:9999?password=SIMPASS#SIM-Brook"; exit 0; fi
exit 0
EOF_BIN
    ;;
  *) printf 'FAKE-DOWNLOAD\n' > "$_out" ;;
esac
exit 0
EOF_STUB
  cat > "$T/bin/tar" <<'EOF_STUB'
#!/bin/bash
echo "tar $*" >> "$INSTALL_PROTO_SYSLOG"
_op="$*"
_dest=""
while [[ $# -gt 0 ]]; do case "$1" in -C) _dest="$2"; shift 2 ;; *) shift ;; esac; done
if [[ "$_op" == *-xJf* ]]; then
  cat > "$_dest/caddy" <<'EOF_BIN'
#!/bin/bash
if [[ "$1" == "version" ]]; then echo "v2.11.7-naive2"; exit 0; fi
if [[ "$1" == "validate" ]]; then
  _cfg=""
  while [[ $# -gt 0 ]]; do case "$1" in --config) _cfg="$2"; shift 2 ;; *) shift ;; esac; done
  grep -q 'basic_auth ' "$_cfg" 2>/dev/null && exit 0 || exit 1
fi
exit 0
EOF_BIN
  chmod +x "$_dest/caddy"
else
  cat > "$_dest/mtg" <<'EOF_BIN'
#!/bin/bash
if [[ "$1" == "--version" ]]; then echo "mtg version 2.3.0"; exit 0; fi
if [[ "$1" == "generate-secret" ]]; then echo "ee0123456789abcdef0123456789abcdef676f6f676c652e636f6d"; exit 0; fi
exit 0
EOF_BIN
  chmod +x "$_dest/mtg"
fi
exit 0
EOF_STUB
  cat > "$T/bin/unzip" <<'EOF_STUB'
#!/bin/bash
echo "unzip $*" >> "$INSTALL_PROTO_SYSLOG"
_dest=""
while [[ $# -gt 0 ]]; do case "$1" in -d) _dest="$2"; shift 2 ;; *) shift ;; esac; done
printf '#!/bin/bash\nexit 0\n' > "$_dest/snell-server"
chmod +x "$_dest/snell-server"
exit 0
EOF_STUB
  chmod +x "$T/bin/systemctl" "$T/bin/apt-get" "$T/bin/journalctl" "$T/bin/modprobe" \
    "$T/bin/sysctl" "$T/bin/ss" "$T/bin/wg" "$T/bin/openvpn" "$T/bin/pki" \
    "$T/bin/ipsec" "$T/bin/ocserv" "$T/bin/ocpasswd" "$T/bin/curl" \
    "$T/bin/tar" "$T/bin/unzip"
  export PATH="$T/bin:$PATH"
  export INSTALL_PROTO_SYSLOG="$SYSLOG" INSTALL_PROTO_T="$T"
}

# Raíz falsa para el namespace: se enlaza sobre /etc, /usr/local, etc.
setup_sim_root() {
  local _f="$T/fake"
  mkdir -p "$_f/etc/xray" "$_f/usr-local/bin" "$_f/usr-local/libexec" "$_f/usr-local/sbin" \
    "$_f/var-lib" "$_f/var-www" "$_f/opt/nexora-tunnel/bin" "$_f/usr-share/easy-rsa" "$_f/run" \
    "$_f/etc/cron.d" "$_f/etc/systemd/system" "$_f/etc/sysctl.d" "$_f/etc/alternatives"
  # /usr/bin/awk es un enlace a /etc/alternatives/awk: con /etc enlazado
  # a la raíz falsa, awk quedaría colgando dentro del namespace.
  ln -sf /usr/bin/mawk "$_f/etc/alternatives/awk"
  printf 'test.example.com\n' > "$_f/etc/domain.txt"
  mkdir -p "$_f/etc/nexora-tunnel/deekayvpn"
  printf 'test.example.com\n' > "$_f/etc/nexora-tunnel/deekayvpn/domain.txt"
  printf 'FAKE-CERT\n' > "$_f/etc/xray/xray.crt"
  printf 'FAKE-KEY\n' > "$_f/etc/xray/xray.key"
  cat > "$_f/etc/xray/config.json" <<'EOF_XRAY'
{"log": {"loglevel": "info"}, "inbounds": [{"tag": "vless-tls-dispatcher", "port": 443, "protocol": "vless", "settings": {"clients": [], "decryption": "none"}}], "outbounds": [{"protocol": "freedom", "settings": {}}]}
EOF_XRAY
  chmod 600 "$_f/etc/xray/config.json"
  # Unidades que en la caja real instala apt-get con el paquete (el
  # stub de apt-get no instala nada): se siembran vacías para que la
  # detección las vea, igual que las vería tras un apt-get real.
  : > "$_f/etc/systemd/system/xray.service"
  : > "$_f/etc/systemd/system/wg-quick@wg0.service"
  : > "$_f/etc/systemd/system/openvpn-server@server-tcp.service"
  : > "$_f/etc/systemd/system/openvpn-server@server-udp.service"
  : > "$_f/etc/systemd/system/strongswan-starter.service"
  : > "$_f/etc/systemd/system/ocserv.service"
  cat > "$_f/usr-local/bin/xray" <<'EOF_BIN'
#!/bin/bash
if [[ "$1" == "x25519" ]]; then printf 'Private key: FAKEPRIVKEY1234567890abcdef\nPublic key: FAKEPUBKEY1234567890abcdef\n'; exit 0; fi
if [[ "$1" == "run" ]]; then exit 0; fi
exit 0
EOF_BIN
  chmod +x "$_f/usr-local/bin/xray"
  cat > "$_f/opt/nexora-tunnel/bin/nexora-tunnel-install-locked-component" <<'EOF_BIN'
#!/bin/bash
echo "locked-component $*" >> "$INSTALL_PROTO_SYSLOG"
[[ "$1" == "sing-box" ]] || exit 1
cat > "$INSTALL_PROTO_T/bin/sing-box" <<'EOF_SB'
#!/bin/bash
if [[ "$1" == "check" ]]; then exit 0; fi
exit 0
EOF_SB
chmod +x "$INSTALL_PROTO_T/bin/sing-box"
exit 0
EOF_BIN
  chmod +x "$_f/opt/nexora-tunnel/bin/nexora-tunnel-install-locked-component"
  cat > "$_f/usr-share/easy-rsa/easyrsa" <<'EOF_BIN'
#!/bin/bash
case "$1" in
  init-pki) mkdir -p pki/private pki/reqs pki/issued ;;
  build-ca) printf 'FAKE-CA\n' > pki/ca.crt; printf 'FAKE-CA-KEY\n' > pki/private/ca.key ;;
  gen-req) printf 'FAKE-KEY\n' > "pki/private/$2.key"; printf 'FAKE-REQ\n' > "pki/reqs/$2.req" ;;
  sign-req) printf 'FAKE-CERT\n' > "pki/issued/$2.crt" ;;
  gen-dh) printf 'FAKE-DH\n' > pki/dh.pem ;;
  gen-crl) printf 'FAKE-CRL\n' > pki/crl.pem ;;
  revoke) exit 0 ;;
esac
exit 0
EOF_BIN
  chmod +x "$_f/usr-share/easy-rsa/easyrsa"
}

sim_main() {
  # Las variables de detección de la fase 1 se exportaron en el padre
  # y se heredan: sin limpiarlas, Reality/Shadowsocks escribirían en
  # los archivos de la fase 1 en vez de en la raíz falsa.
  unset TUIC_CONFIG TUIC_USER_DB WG_CONF WG_SERVER_KEY OVPN_TCP_CONF OVPN_UDP_CONF OVPN_CA
  unset IPSEC_CONF IKEV2_CA OCSERV_CONF OCSERV_PASSWD MTPROTO_SECRET_FILE
  unset NAIVE_CONFIG NAIVE_USER_DB SNELL_CONFIG BROOK_USER_DB
  unset XRAY_CONFIG XRAY_REALITY_ENV XRAY_SS_DB
  unset HYST_CONFIG HYST_USER_DB HYST2_CONFIG HYST2_USER_DB ZIVPN_CONFIG ZIVPN_USER_DB
  unset SLOWDNS_BIN SLOWDNS_KEY SLOWDNS_PUB UDP_CUSTOM_BIN UDP_CUSTOM_CONFIG
  unset SLIPSTREAM_BIN SLIPSTREAM_DOMAIN_FILE SSHD_CONFIG PROTO_UNIT_DIR CURL_FAIL CURL_IP
  setup_sim_stubs
  setup_sim_root
  export NEXORA_TUNNEL_PACKAGE_ROOT="/opt/nexora-tunnel"
  unset SSH_CONNECTION NEXORA_TUNNEL_UPDATE_PUBLIC_IP
  mount --bind "$T/fake/etc" /etc || { echo "no se pudo enlazar /etc" >&2; exit 1; }
  mount --bind "$T/fake/usr-local" /usr/local || { echo "no se pudo enlazar /usr/local" >&2; exit 1; }
  mount --bind "$T/fake/var-lib" /var/lib || { echo "no se pudo enlazar /var/lib" >&2; exit 1; }
  mount --bind "$T/fake/var-www" /var/www || { echo "no se pudo enlazar /var/www" >&2; exit 1; }
  mount --bind "$T/fake/opt" /opt || { echo "no se pudo enlazar /opt" >&2; exit 1; }
  mount --bind "$T/fake/usr-share" /usr/share || { echo "no se pudo enlazar /usr/share" >&2; exit 1; }
  mount --bind "$T/fake/run" /run || { echo "no se pudo enlazar /run" >&2; exit 1; }
  # shellcheck disable=SC1090
  source "$FUNCS"
  local _out="" _rc=0 _before="" _after=""

  # --- 1. TUIC (sing-box ausente -> componente bloqueado) ---
  rm -f "$T/bin/sing-box" "$T/bin/sing-box.bak"; hash -r
  _out="$(install_tuic 2>&1)"; _rc=$?
  [[ "$_rc" == 0 ]] && ok "sim TUIC: instala (rc 0)" || fail "sim TUIC: instala (rc 0)"
  grep -Fq 'locked-component sing-box' "$SYSLOG" && ok "sim TUIC: sing-box vía componente bloqueado" || fail "sim TUIC: sing-box vía componente bloqueado"
  grep -Fq 'tuic-inbound' /etc/tuic/config.json && ok "sim TUIC: config.json generada con inbound tuic" || fail "sim TUIC: config.json generada con inbound tuic"
  [[ "$(awk '{print NF}' /etc/tuic/users.txt)" == 4 ]] && ok "sim TUIC: users.txt con 4 campos" || fail "sim TUIC: users.txt con 4 campos"
  [[ -f /etc/systemd/system/tuic-server.service && -x /usr/local/bin/tuic-exp && -f /etc/cron.d/tuic-expiry ]] && ok "sim TUIC: unidad + tuic-exp + cron" || fail "sim TUIC: unidad + tuic-exp + cron"
  grep -Fq 'enable tuic-server.service' "$SYSLOG" && grep -Fq 'start tuic-server.service' "$SYSLOG" && ok "sim TUIC: enable + start registrados" || fail "sim TUIC: enable + start registrados"
  case "$_out" in *"TUIC instalado (UDP 443"*) ok "sim TUIC: mensaje de éxito" ;; *) fail "sim TUIC: mensaje de éxito" ;; esac
  # Idempotente: segunda instalación conserva users.txt.
  _before="$(cat /etc/tuic/users.txt)"
  install_tuic >/dev/null 2>&1
  _after="$(cat /etc/tuic/users.txt)"
  [[ "$_before" == "$_after" ]] && ok "sim TUIC: reinstalar conserva users.txt" || fail "sim TUIC: reinstalar conserva users.txt"

  # --- 2. WireGuard (sin módulo de kernel -> userspace) ---
  _out="$(install_wireguard 2>&1)"; _rc=$?
  [[ "$_rc" == 0 ]] && ok "sim WireGuard: instala (rc 0)" || fail "sim WireGuard: instala (rc 0)"
  [[ -f /etc/wireguard/wg0.conf && -s /etc/wireguard/server.key && -s /etc/wireguard/server.pub ]] && ok "sim WireGuard: wg0.conf + claves" || fail "sim WireGuard: wg0.conf + claves"
  [[ "$(cat /etc/wireguard/backend.txt)" == "userspace" ]] && ok "sim WireGuard: backend userspace" || fail "sim WireGuard: backend userspace"
  [[ -f /etc/systemd/system/wg-quick@wg0.service.d/userspace.conf ]] && ok "sim WireGuard: drop-in userspace" || fail "sim WireGuard: drop-in userspace"
  [[ -x /usr/local/bin/wg-rebuild && -f /etc/systemd/system/wireguard-nat.service && -f /etc/cron.d/wireguard-expiry ]] && ok "sim WireGuard: wg-rebuild + NAT + cron" || fail "sim WireGuard: wg-rebuild + NAT + cron"
  grep -Fq 'enable wg-quick@wg0.service' "$SYSLOG" && ok "sim WireGuard: enable wg-quick@wg0" || fail "sim WireGuard: enable wg-quick@wg0"

  # --- 3. OpenVPN ---
  _out="$(install_openvpn 2>&1)"; _rc=$?
  [[ "$_rc" == 0 ]] && ok "sim OpenVPN: instala (rc 0)" || fail "sim OpenVPN: instala (rc 0)"
  [[ -f /etc/openvpn/server/server-tcp.conf && -f /etc/openvpn/server/server-udp.conf && -f /etc/openvpn/server/ca.crt && -s /etc/openvpn/server/ta.key ]] && ok "sim OpenVPN: confs + CA + ta.key" || fail "sim OpenVPN: confs + CA + ta.key"
  [[ -x /usr/local/bin/ovpn-make-client && -x /usr/local/bin/ovpn-revoke-client ]] && ok "sim OpenVPN: helpers make/revoke" || fail "sim OpenVPN: helpers make/revoke"
  [[ -f /etc/systemd/system/openvpn-nat.service && -f /etc/cron.d/openvpn-expiry ]] && ok "sim OpenVPN: NAT + cron" || fail "sim OpenVPN: NAT + cron"
  grep -Fq 'start openvpn-server@server-tcp.service' "$SYSLOG" && grep -Fq 'start openvpn-server@server-udp.service' "$SYSLOG" && ok "sim OpenVPN: arranca ambas instancias" || fail "sim OpenVPN: arranca ambas instancias"

  # --- 4. IKEv2 ---
  _out="$(install_ikev2 2>&1)"; _rc=$?
  [[ "$_rc" == 0 ]] && ok "sim IKEv2: instala (rc 0)" || fail "sim IKEv2: instala (rc 0)"
  grep -q 'conn ikev2-vpn' /etc/ipsec.conf && [[ -f /etc/ipsec.d/cacerts/ca-cert.pem && -f /etc/ipsec.d/certs/server-cert.pem ]] && ok "sim IKEv2: ipsec.conf + CA + cert" || fail "sim IKEv2: ipsec.conf + CA + cert"
  grep -Fq ': RSA /etc/ipsec.d/private/server-key.pem' /etc/ipsec.secrets && ok "sim IKEv2: ipsec.secrets con línea RSA" || fail "sim IKEv2: ipsec.secrets con línea RSA"
  [[ -x /usr/local/bin/ikev2-sync && -f /etc/systemd/system/ikev2-nat.service && -f /etc/cron.d/ikev2-expiry ]] && ok "sim IKEv2: sync + NAT + cron" || fail "sim IKEv2: sync + NAT + cron"

  # --- 5. OpenConnect (users.txt preexistente -> se conserva) ---
  mkdir -p /etc/ocserv
  printf 'alice secretpass123 2099-01-01\n' > /etc/ocserv/users.txt
  _out="$(install_openconnect 2>&1)"; _rc=$?
  [[ "$_rc" == 0 ]] && ok "sim OpenConnect: instala (rc 0)" || fail "sim OpenConnect: instala (rc 0)"
  grep -Fq 'tcp-port = 8447' /etc/ocserv/ocserv.conf && ok "sim OpenConnect: ocserv.conf puerto 8447" || fail "sim OpenConnect: ocserv.conf puerto 8447"
  grep -Fq 'alice:fakehash' /etc/ocserv/ocpasswd && ok "sim OpenConnect: ocpasswd con la cuenta conservada" || fail "sim OpenConnect: ocpasswd con la cuenta conservada"
  grep -Fq 'alice secretpass123' /etc/ocserv/users.txt && ok "sim OpenConnect: users.txt conservado" || fail "sim OpenConnect: users.txt conservado"
  [[ -x /usr/local/bin/ocserv-sync && -f /etc/systemd/system/openconnect-nat.service && -f /etc/cron.d/openconnect-expiry ]] && ok "sim OpenConnect: sync + NAT + cron" || fail "sim OpenConnect: sync + NAT + cron"

  # --- 6. MTProto ---
  _out="$(install_mtproto 2>&1)"; _rc=$?
  [[ "$_rc" == 0 ]] && ok "sim MTProto: instala (rc 0)" || fail "sim MTProto: instala (rc 0)"
  [[ -x /usr/local/bin/mtg && -f /etc/systemd/system/mtproto.service && -x /usr/local/libexec/mtproto-start ]] && ok "sim MTProto: binario + unidad + start" || fail "sim MTProto: binario + unidad + start"
  case "$(cat /etc/mtproto/secret.txt)" in ee*) ok "sim MTProto: secreto fake-TLS (ee...)" ;; *) fail "sim MTProto: secreto fake-TLS (ee...)" ;; esac
  case "$_out" in *"tg://proxy?server=test.example.com&port=8444&secret=ee"*) ok "sim MTProto: enlace tg:// visible" ;; *) fail "sim MTProto: enlace tg:// visible" ;; esac
  _before="$(cat /etc/mtproto/secret.txt)"
  install_mtproto >/dev/null 2>&1
  _after="$(cat /etc/mtproto/secret.txt)"
  [[ "$_before" == "$_after" ]] && ok "sim MTProto: reinstalar conserva el secreto" || fail "sim MTProto: reinstalar conserva el secreto"

  # --- 7. NaïveProxy ---
  _out="$(install_naiveproxy 2>&1)"; _rc=$?
  [[ "$_rc" == 0 ]] && ok "sim NaïveProxy: instala (rc 0)" || fail "sim NaïveProxy: instala (rc 0)"
  grep -Fq 'basic_auth naive ' /etc/naiveproxy/Caddyfile && grep -Fq 'probe_resistance probe-' /etc/naiveproxy/Caddyfile && ok "sim NaïveProxy: Caddyfile con basic_auth + probe" || fail "sim NaïveProxy: Caddyfile con basic_auth + probe"
  [[ -f /etc/systemd/system/naiveproxy.service && -f /var/www/naiveproxy/index.html ]] && ok "sim NaïveProxy: unidad + web señuelo" || fail "sim NaïveProxy: unidad + web señuelo"
  case "$_out" in *"Usuario NaïveProxy (visible): naive"* | *"https://naive:"*) ok "sim NaïveProxy: credenciales visibles" ;; *) fail "sim NaïveProxy: credenciales visibles" ;; esac

  # --- 8. Snell ---
  _out="$(install_snell 2>&1)"; _rc=$?
  [[ "$_rc" == 0 ]] && ok "sim Snell: instala (rc 0)" || fail "sim Snell: instala (rc 0)"
  grep -q '^[[:space:]]*psk[[:space:]]*=' /etc/snell/snell-server.conf && [[ "$(cat /etc/snell/version.txt)" == "v4.1.1" ]] && ok "sim Snell: conf con psk + version.txt v4.1.1" || fail "sim Snell: conf con psk + version.txt v4.1.1"
  [[ -f /etc/systemd/system/snell-server.service ]] && ok "sim Snell: unidad" || fail "sim Snell: unidad"
  case "$_out" in *"version=4, tfo=true"*) ok "sim Snell: línea Surge" ;; *) fail "sim Snell: línea Surge" ;; esac
  _before="$(awk -F'=' '/psk/{gsub(/[[:space:]]/, "", $2); print $2; exit}' /etc/snell/snell-server.conf)"
  install_snell >/dev/null 2>&1
  _after="$(awk -F'=' '/psk/{gsub(/[[:space:]]/, "", $2); print $2; exit}' /etc/snell/snell-server.conf)"
  [[ -n "$_after" && "$_before" == "$_after" ]] && ok "sim Snell: reinstalar conserva la PSK" || fail "sim Snell: reinstalar conserva la PSK"

  # --- 9. Brook ---
  _out="$(install_brook 2>&1)"; _rc=$?
  [[ "$_rc" == 0 ]] && ok "sim Brook: instala (rc 0)" || fail "sim Brook: instala (rc 0)"
  [[ -x /usr/local/bin/brook && -x /usr/local/libexec/brook-start && -f /etc/systemd/system/brook-server.service ]] && ok "sim Brook: binario + start + unidad" || fail "sim Brook: binario + start + unidad"
  case "$_out" in *"brook://"*) ok "sim Brook: enlace brook:// visible" ;; *) fail "sim Brook: enlace brook:// visible" ;; esac

  # --- 10. VLESS + Reality ---
  _out="$(printf '\n' | install_xray_reality 2>&1)"; _rc=$?
  [[ "$_rc" == 0 ]] && ok "sim Reality: instala (rc 0)" || fail "sim Reality: instala (rc 0)"
  [[ "$(jq -r '[.inbounds[] | select(.tag == "vless-reality")] | length' /etc/xray/config.json)" == 1 ]] && ok "sim Reality: un inbound vless-reality" || fail "sim Reality: un inbound vless-reality"
  grep -q 'REALITY_PRIVATE_KEY=' /etc/xray/reality.env && ok "sim Reality: reality.env con claves" || fail "sim Reality: reality.env con claves"
  [[ -n "$(ls /etc/xray/config.json.bak.* 2>/dev/null)" ]] && ok "sim Reality: respaldo de config.json" || fail "sim Reality: respaldo de config.json"
  grep -Fq 'xray_service_restart' "$SYSLOG" && ok "sim Reality: reinicio de Xray" || fail "sim Reality: reinicio de Xray"
  _before="$(grep '^REALITY_PRIVATE_KEY=' /etc/xray/reality.env)"
  _out="$(printf '\n' | install_xray_reality 2>&1)"; _rc=$?
  [[ "$_rc" == 0 ]] && [[ "$(jq -r '[.inbounds[] | select(.tag == "vless-reality")] | length' /etc/xray/config.json)" == 1 ]] && ok "sim Reality: reinstalar no duplica el inbound" || fail "sim Reality: reinstalar no duplica el inbound"
  _after="$(grep '^REALITY_PRIVATE_KEY=' /etc/xray/reality.env)"
  [[ "$_before" == "$_after" ]] && ok "sim Reality: reinstalar conserva las claves" || fail "sim Reality: reinstalar conserva las claves"
  # Túnel: responde no -> aborta sin cambios.
  export SSH_CONNECTION="203.0.113.7 40000 22" NEXORA_TUNNEL_UPDATE_PUBLIC_IP="203.0.113.7"
  _out="$(printf 'n\n' | install_xray_reality 2>&1)"; _rc=$?
  [[ "$_rc" == 1 ]] && [[ "$(jq -r '[.inbounds[] | select(.tag == "vless-reality")] | length' /etc/xray/config.json)" == 1 ]] && ok "sim Reality: por el túnel + 'n' aborta sin cambios" || fail "sim Reality: por el túnel + 'n' aborta sin cambios"
  _out="$(printf 's\n\n' | install_xray_reality 2>&1)"; _rc=$?
  [[ "$_rc" == 0 ]] && ok "sim Reality: por el túnel + 's' instala" || fail "sim Reality: por el túnel + 's' instala"
  unset SSH_CONNECTION NEXORA_TUNNEL_UPDATE_PUBLIC_IP

  # --- 11. Shadowsocks ---
  _out="$(install_xray_shadowsocks 2>&1)"; _rc=$?
  [[ "$_rc" == 0 ]] && ok "sim Shadowsocks: instala (rc 0)" || fail "sim Shadowsocks: instala (rc 0)"
  [[ "$(jq -r '[.inbounds[] | select(.tag == "shadowsocks-2022")] | length' /etc/xray/config.json)" == 1 ]] && [[ "$(jq -r '[.inbounds[] | select(.tag == "shadowsocks-legacy")] | length' /etc/xray/config.json)" == 1 ]] && ok "sim Shadowsocks: ambos inbounds" || fail "sim Shadowsocks: ambos inbounds"
  [[ -f /etc/xray/shadowsocks.txt && -f /etc/xray/shadowsocks-legacy.txt ]] && ok "sim Shadowsocks: archivos de estado" || fail "sim Shadowsocks: archivos de estado"
  install_xray_shadowsocks >/dev/null 2>&1
  [[ "$(jq -r '[.inbounds[] | select(.tag == "shadowsocks-2022")] | length' /etc/xray/config.json)" == 1 ]] && ok "sim Shadowsocks: reinstalar no duplica" || fail "sim Shadowsocks: reinstalar no duplica"

  # --- Detección tras la simulación: los 11 nuevos instalados ---
  local _k=""
  for _k in tuic wireguard openvpn ikev2 openconnect mtproto naiveproxy snell brook reality shadowsocks; do
    proto_is_installed "$_k" && ok "sim detección: $_k instalado" || fail "sim detección: $_k instalado"
  done
  _out="$(_proto_install_all 2>&1)"
  case "$_out" in *"0 instalado(s), 0 fallido(s), 11 omitido(s)"*) ok "sim instalar-todos: 11 omitidos" ;; *) fail "sim instalar-todos: 11 omitidos" ;; esac
}

# --- Flujo principal ---
if [[ "${INSTALL_PROTO_SIM:-0}" == 1 ]]; then
  sim_main
  printf 'install protocols simulation: %s/%s checks ok\n' "$((CHECKS - FAILURES))" "$CHECKS"
  exit "$FAILURES"
fi

phase0
setup_phase1
# shellcheck disable=SC1090
source "$FUNCS"
phase1_detection
phase1_guards
phase1_tunnel
phase1_menu

# Fase 2: re-ejecutar este test dentro de un namespace de usuario+montaje.
# /var/www no existe en todas las cajas: se crea vacío antes de
# enlazar y se retira después si lo creamos nosotros.
_made_varwww=0
if [[ ! -d /var/www ]]; then mkdir -p /var/www; _made_varwww=1; fi
if command -v unshare >/dev/null 2>&1 && unshare --user --map-root-user --mount --propagation private true 2>/dev/null; then
  _sim_out="$(INSTALL_PROTO_SIM=1 INSTALL_PROTO_T="$T" unshare --user --map-root-user --mount --propagation private bash "${BASH_SOURCE[0]}" 2>&1)"
  _sim_rc=$?
  printf '%s\n' "$_sim_out"
  _sim_ok="$(printf '%s' "$_sim_out" | grep -c '^ok ' || true)"
  _sim_fail="$(printf '%s' "$_sim_out" | grep -c '^FAIL ' || true)"
  CHECKS=$((CHECKS + _sim_ok))
  FAILURES=$((FAILURES + _sim_fail))
  if [[ "$_sim_rc" == 0 ]]; then ok "simulación en namespace (unshare)"; else fail "simulación en namespace (unshare)"; fi
else
  fail "simulación: unshare no disponible (se necesita namespace de usuario+montaje)"
fi
if [[ "$_made_varwww" == 1 ]]; then rmdir /var/www 2>/dev/null || true; fi

printf 'install protocols: %s/%s checks ok\n' "$((CHECKS - FAILURES))" "$CHECKS"
exit "$FAILURES"
