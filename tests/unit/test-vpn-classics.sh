#!/usr/bin/env bash
# Tests de las VPN clásicas (worker C): WireGuard, OpenVPN, IKEv2,
# OpenConnect. Estilo de los tests legacy existentes: bash -n +
# grep de anclas + simulaciones con binarios falsos (stubs); NUNCA
# se ejecuta ninguna acción del instalador ni se toca la caja real.
# Se corre desde la raíz del repo: bash tests/unit/test-vpn-classics.sh
set -u
umask 077
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
MODULES="$ROOT/legacy/modules"
SNIPPET="$ROOT/legacy/menu/menu-snippet-vpn-classics.sh"
FAILURES=0
CHECKS=0

ok()   { CHECKS=$((CHECKS + 1)); printf 'ok %s\n' "$1"; }
fail() { CHECKS=$((CHECKS + 1)); FAILURES=$((FAILURES + 1)); printf 'FAIL %s\n' "$1" >&2; }

WG="$MODULES/67-wireguard.sh"
OVPN="$MODULES/68-openvpn.sh"
IKEV2="$MODULES/69-ikev2.sh"
OCSERV="$MODULES/6a-openconnect.sh"

# --- 1. Sintaxis ---
for f in "$WG" "$OVPN" "$IKEV2" "$OCSERV"; do
  if [[ -f "$f" ]] && bash -n "$f"; then ok "bash -n $(basename "$f")"; else fail "bash -n $(basename "$f")"; fi
done
if [[ -f "$SNIPPET" ]] && bash -n "$SNIPPET"; then ok "bash -n menu-snippet-vpn-classics.sh"; else fail "bash -n menu-snippet-vpn-classics.sh"; fi

# --- 2. Puertos propios ---
grep -q 'WG_PORT="${WG_PORT:-51820}"' "$WG" && grep -q 'ListenPort = 51820' "$WG" && grep -q 'dport \$WG_PORT' "$WG" && ok "WireGuard UDP 51820" || fail "WireGuard UDP 51820"
grep -q 'OVPN_TCP_PORT="${OVPN_TCP_PORT:-1194}"' "$OVPN" && grep -q 'OVPN_UDP_PORT="${OVPN_UDP_PORT:-1194}"' "$OVPN" && ok "OpenVPN TCP+UDP 1194" || fail "OpenVPN TCP+UDP 1194"
grep -q 'dport 500' "$IKEV2" && grep -q 'dport 4500' "$IKEV2" && ok "IKEv2 UDP 500 + 4500" || fail "IKEv2 UDP 500 + 4500"
grep -q 'OCSERV_PORT="${OCSERV_PORT:-8447}"' "$OCSERV" && grep -q 'tcp-port = \$OCSERV_PORT' "$OCSERV" && ok "OpenConnect TCP 8447" || fail "OpenConnect TCP 8447"
# OpenConnect NO reutiliza el 443 (Xray) ni el 4443 (stunnel).
if grep -Eq 'tcp-port = (443|4443)' "$OCSERV"; then fail "ocserv no debe usar 443 ni 4443"; else ok "ocserv no usa 443 ni 4443"; fi

# --- 3. Subredes: distintas entre sí, cada una solo en su módulo ---
# (y ninguna en otro módulo legacy: 10.8/10.9/10.10/10.11 no existían).
for subnet in 10.8.0.0/24 10.9.0.0/24 10.9.1.0/24 10.10.0.0/24 10.11.0.0/24; do
  count=$(grep -rlF "$subnet" "$MODULES" | wc -l)
  if [[ "$count" == 1 ]]; then ok "subred $subnet en un solo módulo"; else fail "subred $subnet aparece en $count módulos"; fi
done
grep -q '10.8.0.0/24' "$WG" && grep -q '10.9.0.0' "$OVPN" && grep -q '10.9.1.0' "$OVPN" && grep -q '10.10.0.0/24' "$IKEV2" && grep -q '10.11.0.0' "$OCSERV" && ok "cada subred está en su módulo" || fail "cada subred está en su módulo"
# Las subredes no colisionan con 10.x/172.16/192.168 de otros módulos.
if grep -rE '10\.[0-9]+\.[0-9]+\.[0-9]+|172\.(1[6-9]|2[0-9]|3[0-2])\.|192\.168\.' "$MODULES" --include='*.sh' | grep -v '67-wireguard.sh' | grep -v '68-openvpn.sh' | grep -v '69-ikev2.sh' | grep -v '6a-openconnect.sh' | grep -q .; then
  fail "otro módulo legacy ya usa una subred privada"
else
  ok "ningún otro módulo legacy usa subredes privadas"
fi

# --- 4. Puertos sin colisión con otros módulos (40-base.sh es del
# coordinador: el test compartido test-legacy-firewall-ports.sh cubre
# la lista; aquí solo se comprueba que nadie más los reclama). ---
for spec in 'udp 51820' 'tcp 1194' 'udp 1194' 'udp 500' 'udp 4500' 'tcp 8447'; do
  proto="${spec%% *}"; port="${spec##* }"
  if grep -rE "\-\-dport[^0-9]*${port}([^0-9]|$)" "$MODULES" --include='*.sh' | grep -v '67-wireguard.sh' | grep -v '68-openvpn.sh' | grep -v '69-ikev2.sh' | grep -v '6a-openconnect.sh' | grep -v '40-base.sh' | grep -q .; then
    fail "puerto $proto/$port ya reclamado por otro módulo"
  else
    ok "puerto $proto/$port libre en otros módulos"
  fi
done

# --- 5. Permisos 600 en claves y BDs ---
for f in "$WG" "$OVPN" "$IKEV2" "$OCSERV"; do
  if grep -q 'chmod 600' "$f"; then ok "chmod 600 presente en $(basename "$f")"; else fail "chmod 600 presente en $(basename "$f")"; fi
done
grep -q 'chmod 600 /etc/wireguard/server.key' "$WG" && ok "clave del servidor WG 600" || fail "clave del servidor WG 600"
grep -q 'install -m 0600' "$OVPN" && ok "clave del servidor OpenVPN 0600" || fail "clave del servidor OpenVPN 0600"
grep -q 'chmod 600 /etc/ipsec.d/private' "$IKEV2" && ok "claves IKEv2 600" || fail "claves IKEv2 600"
grep -q 'install -m 0600 /etc/xray/xray.key /etc/ocserv/server.key' "$OCSERV" && ok "clave ocserv 0600" || fail "clave ocserv 0600"

# --- 6. Expiración: cron diario + script exp por protocolo ---
for pair in "wireguard wireguard-exp wireguard-expiry" "openvpn openvpn-exp openvpn-expiry" "ikev2 ikev2-exp ikev2-expiry" "openconnect openconnect-exp openconnect-expiry"; do
  set -- $pair
  mod="$2"; cron="$3"
  case "$1" in
    wireguard) f="$WG";; openvpn) f="$OVPN";; ikev2) f="$IKEV2";; openconnect) f="$OCSERV";;
  esac
  if grep -q "/usr/local/bin/$mod" "$f" && grep -q "/etc/cron.d/$cron" "$f" && grep -q '\$NF < d' "$f"; then
    ok "expiración $1 ($mod + cron)"
  else
    fail "expiración $1 ($mod + cron)"
  fi
done

# --- 7. Orden de ensamblado: 67 < 68 < 69 < 6a < 70 ---
# shellcheck disable=SC2050 # comparación literal intencional: orden lexicográfico de nombres
if [[ "67-wireguard.sh" < "68-openvpn.sh" && "68-openvpn.sh" < "69-ikev2.sh" && "69-ikev2.sh" < "6a-openconnect.sh" && "6a-openconnect.sh" < "70-menu.sh" ]]; then
  ok "orden lexicográfico 67 < 68 < 69 < 6a < 70"
else
  fail "orden lexicográfico 67 < 68 < 69 < 6a < 70"
fi

# --- 8. Snippet del menú: funciones, BDs, límites, etiquetas 12–15 ---
if [[ -f "$SNIPPET" ]]; then
  for fn in add_wireguard del_wireguard extend_wireguard list_wireguard show_wireguard \
            add_openvpn del_openvpn extend_openvpn list_openvpn show_openvpn \
            add_ikev2 del_ikev2 extend_ikev2 list_ikev2 show_ikev2 \
            add_openconnect del_openconnect extend_openconnect list_openconnect show_openconnect; do
    if grep -q "^${fn}() {" "$SNIPPET"; then ok "función $fn en el snippet"; else fail "función $fn en el snippet"; fi
  done
  for var in WG_USER_DB OVPN_USER_DB IKEV2_USER_DB OCSERV_USER_DB WG_LIMIT_TSV OVPN_LIMIT_TSV IKEV2_LIMIT_TSV OCSERV_LIMIT_TSV; do
    if grep -q "$var=" "$SNIPPET"; then ok "variable $var en el snippet"; else fail "variable $var en el snippet"; fi
  done
  for n in 12 13 14 15; do
    if grep -q "\${YELLOW}${n}\${NC}" "$SNIPPET"; then ok "etiqueta [$n] en el snippet"; else fail "etiqueta [$n] en el snippet"; fi
  done
  grep -q 'wg-rebuild' "$SNIPPET" && grep -q 'ovpn-make-client' "$SNIPPET" && grep -q 'ovpn-revoke-client' "$SNIPPET" && grep -q 'ikev2-sync' "$SNIPPET" && grep -q 'ocserv-sync' "$SNIPPET" && ok "helpers referenciados en el snippet" || fail "helpers referenciados en el snippet"
  grep -q 'IKEv2/IPSec MSCHAPv2' "$SNIPPET" && grep -q 'Añadir configuración → IKEv2' "$SNIPPET" && ok "setup de teléfono IKEv2 en el snippet" || fail "setup de teléfono IKEv2 en el snippet"
else
  fail "falta el snippet del menú (legacy/menu/menu-snippet-vpn-classics.sh)"
fi

# --- 9. Simulaciones con stubs (nunca se ejecuta el instalador) ---
STUB="$(mktemp -d /tmp/vpn-classics-test.XXXXXX)"
trap 'rm -rf "$STUB"' EXIT
mkdir -p "$STUB/bin" "$STUB/wg" "$STUB/ipsec.d" "$STUB/ocserv" "$STUB/openvpn" "$STUB/lock"
export PATH="$STUB/bin:$PATH"

# Extrae el heredoc de un helper desde su módulo.
# extract_helper <módulo> <marcador> <destino>
extract_helper() {
  local start end
  start=$(grep -n "^cat <<'$2'" "$1" | head -n 1 | cut -d: -f1)
  end=$(grep -n "^$2\$" "$1" | head -n 1 | cut -d: -f1)
  [[ -n "$start" && -n "$end" && "$end" -gt "$start" ]] || { echo "extract_helper: marcador $2 no encontrado en $1" >&2; return 1; }
  sed -n "$((start + 1)),$((end - 1))p" "$1" > "$3"
}

# --- 9a. wg-rebuild: 2 peers -> wg0.conf con ambos + syncconf ---
cat > "$STUB/bin/wg" <<'EOF_STUB_WG'
#!/bin/bash
# stub wg: show (existe wg0 si hay flag), syncconf (registra llamada).
case "$1" in
  show) [[ -f "$STUB_WG0_UP" ]] && exit 0 || exit 1 ;;
  syncconf) echo "syncconf $2 $3" >> "$STUB_WG_LOG"; exit 0 ;;
  *) exit 0 ;;
esac
EOF_STUB_WG
cat > "$STUB/bin/systemctl" <<'EOF_STUB_SYS'
#!/bin/bash
echo "systemctl $*" >> "$STUB_SYS_LOG"
exit 0
EOF_STUB_SYS
chmod +x "$STUB/bin/wg" "$STUB/bin/systemctl"
export STUB_WG0_UP="$STUB/wg0-up" STUB_WG_LOG="$STUB/wg.log" STUB_SYS_LOG="$STUB/sys.log"
printf 'SERVERPRIVKEY\n' > "$STUB/wg/server.key"
printf 'alice 10.8.0.2 2027-01-01\neve 10.8.0.3 2027-01-01\n' > "$STUB/wg/peers.txt"
mkdir -p "$STUB/wg/keys"
printf 'ALICEPUB\nALICEPSK\n' > "$STUB/wg/keys/alice.keys"
printf 'EVEPUB\nEVEPSK\n' > "$STUB/wg/keys/eve.keys"
touch "$STUB_WG0_UP"
extract_helper "$WG" "EOF_WG_REBUILD" "$STUB/wg-rebuild"
chmod +x "$STUB/wg-rebuild"
sed -i "s|/etc/wireguard|$STUB/wg|g; s|/usr/local/bin/wg-rebuild|$STUB/wg-rebuild|g" "$STUB/wg-rebuild"
bash -n "$STUB/wg-rebuild" || fail "bash -n wg-rebuild extraído"
WG_DIR="$STUB/wg" bash "$STUB/wg-rebuild" || fail "wg-rebuild simulado"
if grep -q 'Address = 10.8.0.1/24' "$STUB/wg/wg0.conf" && grep -q 'ListenPort = 51820' "$STUB/wg/wg0.conf" &&
   grep -q 'PublicKey = ALICEPUB' "$STUB/wg/wg0.conf" && grep -q 'AllowedIPs = 10.8.0.2/32' "$STUB/wg/wg0.conf" &&
   grep -q 'PresharedKey = EVEPSK' "$STUB/wg/wg0.conf" && grep -q 'AllowedIPs = 10.8.0.3/32' "$STUB/wg/wg0.conf" &&
   grep -q 'syncconf wg0' "$STUB/wg.log"; then
  ok "wg-rebuild genera wg0.conf con los 2 peers y hace syncconf"
else
  fail "wg-rebuild genera wg0.conf con los 2 peers y hace syncconf"
fi
# Modo del wg0.conf generado.
if [[ "$(stat -c %a "$STUB/wg/wg0.conf")" == "600" ]]; then ok "wg0.conf generado en modo 600"; else fail "wg0.conf generado en modo 600"; fi

# --- 9b. wireguard-exp: peer expirado se borra con sus archivos ---
printf 'alice 10.8.0.2 2027-01-01\nviejo 10.8.0.9 2020-01-01\n' > "$STUB/wg/peers.txt"
printf 'VIEJOPUB\nVIEJOPSK\n' > "$STUB/wg/keys/viejo.keys"
mkdir -p "$STUB/wg/clients"
printf '[Interface]\nPrivateKey = X\n' > "$STUB/wg/clients/viejo.conf"
extract_helper "$WG" "EOF_WG_EXP" "$STUB/wireguard-exp"
chmod +x "$STUB/wireguard-exp" "$STUB/wg-rebuild"
sed -i "s|/etc/wireguard|$STUB/wg|g; s|/usr/local/bin/wg-rebuild|$STUB/wg-rebuild|g; s|/run/lock/wireguard-config.lock|$STUB/lock/wg.lock|g" "$STUB/wireguard-exp"
bash -n "$STUB/wireguard-exp" || fail "bash -n wireguard-exp extraído"
bash "$STUB/wireguard-exp" || fail "wireguard-exp simulado"
if ! grep -q '^viejo ' "$STUB/wg/peers.txt" && grep -q '^alice ' "$STUB/wg/peers.txt" &&
   [[ ! -f "$STUB/wg/keys/viejo.keys" && ! -f "$STUB/wg/clients/viejo.conf" ]]; then
  ok "wireguard-exp borra el peer expirado y sus archivos"
else
  fail "wireguard-exp borra el peer expirado y sus archivos"
fi

# --- 9c. ikev2-sync: users.txt -> ipsec.secrets con línea RSA intacta ---
cat > "$STUB/bin/ipsec" <<'EOF_STUB_IPSEC'
#!/bin/bash
echo "ipsec $*" >> "$STUB_IPSEC_LOG"
exit 0
EOF_STUB_IPSEC
chmod +x "$STUB/bin/ipsec"
export STUB_IPSEC_LOG="$STUB/ipsec.log"
printf 'carol Secreta123 2027-01-01\ndave Otra456 2027-01-01\n' > "$STUB/ipsec.d/users.txt"
extract_helper "$IKEV2" "EOF_IKEV2_SYNC" "$STUB/ikev2-sync"
chmod +x "$STUB/ikev2-sync"
sed -i "s|/etc/ipsec.d|$STUB/ipsec.d|g; s|/etc/ipsec.secrets|$STUB/ipsec.secrets|g" "$STUB/ikev2-sync"
bash -n "$STUB/ikev2-sync" || fail "bash -n ikev2-sync extraído"
bash "$STUB/ikev2-sync" || fail "ikev2-sync simulado"
if grep -qF ": RSA $STUB/ipsec.d/private/server-key.pem" "$STUB/ipsec.secrets" &&
   grep -q '^carol : EAP "Secreta123"' "$STUB/ipsec.secrets" &&
   grep -q '^dave : EAP "Otra456"' "$STUB/ipsec.secrets" &&
   [[ "$(stat -c %a "$STUB/ipsec.secrets")" == "600" ]] &&
   grep -q 'rereadsecrets' "$STUB/ipsec.log"; then
  ok "ikev2-sync reconstruye ipsec.secrets (RSA + EAP, 600)"
else
  fail "ikev2-sync reconstruye ipsec.secrets (RSA + EAP, 600)"
fi

# --- 9d. ocserv-sync: users.txt -> ocpasswd con los 2 usuarios ---
cat > "$STUB/bin/ocpasswd" <<'EOF_STUB_OCPASSWD'
#!/bin/bash
# stub ocpasswd: [-c] <archivo> <usuario>; lee 2 líneas de stdin.
if [[ "$1" == "-c" ]]; then file="$2"; user="$3"; else file="$1"; user="$2"; fi
read -r _p1; read -r _p2
printf '%s:hash-de-%s\n' "$user" "$user" >> "$file"
exit 0
EOF_STUB_OCPASSWD
chmod +x "$STUB/bin/ocpasswd"
printf 'erin Clave789 2027-01-01\nfrank Clave000 2027-01-01\n' > "$STUB/ocserv/users.txt"
extract_helper "$OCSERV" "EOF_OCSERV_SYNC" "$STUB/ocserv-sync"
chmod +x "$STUB/ocserv-sync"
sed -i "s|/etc/ocserv|$STUB/ocserv|g" "$STUB/ocserv-sync"
bash -n "$STUB/ocserv-sync" || fail "bash -n ocserv-sync extraído"
bash "$STUB/ocserv-sync" || fail "ocserv-sync simulado"
if grep -q '^erin:hash-de-erin' "$STUB/ocserv/ocpasswd" && grep -q '^frank:hash-de-frank' "$STUB/ocserv/ocpasswd" &&
   [[ "$(stat -c %a "$STUB/ocserv/ocpasswd")" == "600" ]]; then
  ok "ocserv-sync reconstruye ocpasswd (600)"
else
  fail "ocserv-sync reconstruye ocpasswd (600)"
fi

# --- 9e. openvpn-exp: expira uno, revoca solo ese ---
cat > "$STUB/bin/ovpn-revoke-client" <<'EOF_STUB_REVOKE'
#!/bin/bash
echo "revoke $1" >> "$STUB_REVOKE_LOG"
exit 0
EOF_STUB_REVOKE
chmod +x "$STUB/bin/ovpn-revoke-client"
export STUB_REVOKE_LOG="$STUB/revoke.log"
printf 'grace grace 2027-01-01\nheidi heidi 2020-01-01\n' > "$STUB/openvpn/users.txt"
extract_helper "$OVPN" "EOF_OVPN_EXP" "$STUB/openvpn-exp"
chmod +x "$STUB/openvpn-exp"
sed -i "s|/etc/openvpn|$STUB/openvpn|g; s|/usr/local/bin/ovpn-revoke-client|$STUB/bin/ovpn-revoke-client|g; s|/run/lock/openvpn-config.lock|$STUB/lock/ovpn.lock|g" "$STUB/openvpn-exp"
bash -n "$STUB/openvpn-exp" || fail "bash -n openvpn-exp extraído"
bash "$STUB/openvpn-exp" || fail "openvpn-exp simulado"
if ! grep -q '^heidi ' "$STUB/openvpn/users.txt" && grep -q '^grace ' "$STUB/openvpn/users.txt" &&
   grep -q '^revoke heidi$' "$STUB/revoke.log" && ! grep -q 'revoke grace' "$STUB/revoke.log"; then
  ok "openvpn-exp expira y revoca solo el vencido"
else
  fail "openvpn-exp expira y revoca solo el vencido"
fi

# --- 9f. ikev2-exp: expira uno, sin tocar el vigente ---
printf 'ivan Pass111 2027-01-01\njudy Pass222 2020-01-01\n' > "$STUB/ipsec.d/users.txt"
extract_helper "$IKEV2" "EOF_IKEV2_EXP" "$STUB/ikev2-exp"
chmod +x "$STUB/ikev2-exp" "$STUB/ikev2-sync"
sed -i "s|/etc/ipsec.d|$STUB/ipsec.d|g; s|/usr/local/bin/ikev2-sync|$STUB/ikev2-sync|g; s|/run/lock/ikev2-config.lock|$STUB/lock/ikev2.lock|g" "$STUB/ikev2-exp"
bash -n "$STUB/ikev2-exp" || fail "bash -n ikev2-exp extraído"
bash "$STUB/ikev2-exp" || fail "ikev2-exp simulado"
if ! grep -q '^judy ' "$STUB/ipsec.d/users.txt" && grep -q '^ivan ' "$STUB/ipsec.d/users.txt" &&
   grep -q '^ivan : EAP "Pass111"' "$STUB/ipsec.secrets" && ! grep -q '^judy ' "$STUB/ipsec.secrets"; then
  ok "ikev2-exp expira y re-sincroniza sin el vencido"
else
  fail "ikev2-exp expira y re-sincroniza sin el vencido"
fi

# --- 9g. openconnect-exp: expira uno, ocpasswd se reconstruye ---
printf 'karl Clave111 2027-01-01\nlena Clave222 2020-01-01\n' > "$STUB/ocserv/users.txt"
extract_helper "$OCSERV" "EOF_OCSERV_EXP" "$STUB/openconnect-exp"
chmod +x "$STUB/openconnect-exp" "$STUB/ocserv-sync"
sed -i "s|/etc/ocserv|$STUB/ocserv|g; s|/usr/local/bin/ocserv-sync|$STUB/ocserv-sync|g; s|/run/lock/openconnect-config.lock|$STUB/lock/ocs.lock|g" "$STUB/openconnect-exp"
bash -n "$STUB/openconnect-exp" || fail "bash -n openconnect-exp extraído"
bash "$STUB/openconnect-exp" || fail "openconnect-exp simulado"
if ! grep -q '^lena ' "$STUB/ocserv/users.txt" && grep -q '^karl ' "$STUB/ocserv/users.txt" &&
   grep -q '^karl:hash-de-karl' "$STUB/ocserv/ocpasswd" && ! grep -q '^lena:' "$STUB/ocserv/ocpasswd"; then
  ok "openconnect-exp expira y re-sincroniza sin la vencida"
else
  fail "openconnect-exp expira y re-sincroniza sin la vencida"
fi

printf 'vpn-classics: %s/%s checks ok\n' "$((CHECKS - FAILURES))" "$CHECKS"
exit "$FAILURES"
