#!/usr/bin/env bash
# Enlaces compartibles del menú heredado:
#  - OpenVPN: enlace de descarga del .ovpn (TCP y UDP) con token, la
#    dirección del servidor correcta (dominio si resuelve a este servidor,
#    si no la IP pública) y caducidad de 24 h por cron;
#  - HTTPS: con Let's Encrypt, Xray reenvía /sub y /dl del 443 a nginx;
#    sin él, http://<dominio>:85;
#  - ovpn-make-client: misma regla de dirección en instalador y menú.
set -u
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
# shellcheck source=tests/unit/lib/menu-sandbox.sh
source "$ROOT/tests/unit/lib/menu-sandbox.sh"

mkdir -p "$T/etc/openvpn/clients"
for p in tcp udp; do
  printf 'client\nproto %s\nremote vpn.example.com 1194\n<key>\nSECRETO\n</key>\n' "$p" > "$T/etc/openvpn/clients/bob-$p.ovpn"
done

# 1) Dominio que no resuelve a este servidor (CDN o sin DNS): IP pública.
out="$(run_menu 'n\n' 'ovpn_publish bob')"
mapfile -t toks < <(grep -o 'dl?t=[0-9a-f]\{32\}' <<< "$out" | cut -d= -f2)
check "ovpn: dos enlaces (TCP y UDP)" bash -c "[[ ${#toks[@]} == 2 ]]"
check "ovpn: URL HTTP sin Let's Encrypt" grep -q "http://vpn.example.com:85/dl?t=${toks[0]:-x}" <<< "$out"
check "ovpn: archivo publicado" bash -c "[[ -s '$T/home/vps/public_html/dl/${toks[0]:-x}.ovpn' ]]"
check "ovpn: dominio sin resolver -> IP pública en remote" grep -qx 'remote 203.0.113.7 1194' "$T/home/vps/public_html/dl/${toks[0]:-x}.ovpn"
check "ovpn: perfil completo (clave incluida)" grep -qx 'SECRETO' "$T/home/vps/public_html/dl/${toks[0]:-x}.ovpn"
check "ovpn: el original no se modifica" grep -qx 'remote vpn.example.com 1194' "$T/etc/openvpn/clients/bob-tcp.ovpn"
check "ovpn: directorio sin listado (711)" bash -c "[[ \$(stat -c %a '$T/home/vps/public_html/dl') == 711 ]]"
check "ovpn: caducidad por cron (24 h)" grep -qF -- '-mmin +1440 -delete' "$T/etc/cron.d/nexora-tunnel-dl-expiry"
check "ovpn: nginx con /dl por token" grep -qF 'location = /dl { if ($arg_t !~ "^[0-9a-f]{32}$")' "$T/etc/nginx/conf.d/vps.conf"
check "ovpn: aviso de HTTP sin cifrar" grep -qF 'HTTP sin cifrar' <<< "$out"

# 2) Dominio que resuelve a este servidor: se usa el dominio.
echo 203.0.113.7 > "$T/resolve-vpn.example.com"
out="$(run_menu 'n\n' 'ovpn_publish bob')"
tok="$(grep -o 'dl?t=[0-9a-f]\{32\}' <<< "$out" | head -1 | cut -d= -f2)"
check "ovpn: dominio propio -> dominio en remote" grep -qx 'remote vpn.example.com 1194' "$T/home/vps/public_html/dl/${tok:-x}.ovpn"
check "ovpn: tokens nuevos en cada publicación" bash -c "[[ '$tok' != '${toks[0]:-}' ]]"

# 3) Let's Encrypt: fallbacks /sub y /dl en Xray y URL HTTPS.
echo letsencrypt > "$T/etc/xray/cert_type"
jq '.inbounds |= [{"tag": "vless-tls-dispatcher", "port": 443, "protocol": "vless", "settings": {"clients": [], "decryption": "none", "fallbacks": [{"path": "/vless", "dest": 10003, "xver": 2}, {"dest": 666}]}}] + .' \
  "$T/etc/xray/config.json" > "$T/c.json" && mv "$T/c.json" "$T/etc/xray/config.json"
: > "$LOG"
out="$(run_menu 'n\n' 'ovpn_publish bob')"
check "https: fallbacks /sub y /dl al inicio, hacia nginx:85" \
  bash -c "[[ \$(jq -c '[.inbounds[0].settings.fallbacks[0,1]]' '$T/etc/xray/config.json') == '[{\"path\":\"/sub\",\"dest\":85},{\"path\":\"/dl\",\"dest\":85}]' ]]"
check "https: el fallback por defecto se conserva" bash -c "jq -e '.inbounds[0].settings.fallbacks[-1].dest == 666' '$T/etc/xray/config.json' >/dev/null"
check "https: un reinicio de Xray" grep -q '^systemctl restart xray' "$LOG"
check "https: URL https://dominio/dl" grep -q 'https://vpn.example.com/dl?t=[0-9a-f]\{32\}' <<< "$out"
: > "$LOG"
run_menu 'n\n' 'ovpn_publish bob' >/dev/null
check "https: sin reinicios en publicaciones siguientes" bash -c "! grep -q '^systemctl restart xray' '$LOG'"
check "https: instalador con fallbacks /sub y /dl" bash -c "grep -qF '{ \"path\": \"/sub\", \"dest\": 85 },' '$ROOT/legacy/modules/50-xray.sh' && grep -qF '{ \"path\": \"/dl\", \"dest\": 85 },' '$ROOT/legacy/modules/50-xray.sh'"

# 4) ovpn-make-client: misma regla en instalador y menú, sin hostname -I como dirección.
make_body() { awk "/cat <<'EOF_OVPN_MAKE'/{f=1; next} /^EOF_OVPN_MAKE\$/{f=0} f" "$1"; }
check "ovpn-make-client idéntico en 68-openvpn.sh y menu.sh" \
  bash -c "[[ \"\$(awk \"/cat <<'EOF_OVPN_MAKE'/{f=1; next} /^EOF_OVPN_MAKE\\\$/{f=0} f\" '$ROOT/legacy/modules/68-openvpn.sh')\" == \"\$(awk \"/cat <<'EOF_OVPN_MAKE'/{f=1; next} /^EOF_OVPN_MAKE\\\$/{f=0} f\" '$ROOT/legacy/menu/menu.sh')\" ]]"
body="$(make_body "$ROOT/legacy/modules/68-openvpn.sh")"
check "ovpn-make-client: comprueba que el dominio resuelva a la IP pública" grep -qF 'getent ahostsv4 "$DOMAIN"' <<< "$body"
check "ovpn-make-client: IP pública por icanhazip" grep -qF 'https://ipv4.icanhazip.com' <<< "$body"

printf 'share links: %d/%d checks ok\n' "$((CHECKS - FAILURES))" "$CHECKS"
[[ "$FAILURES" -eq 0 ]]
