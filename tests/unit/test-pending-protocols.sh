#!/usr/bin/env bash
# Pendientes del panel:
#  - enlace wireguard:// desde el .conf del cliente (formato de la app);
#  - Hysteria 2 con port hopping (UDP 52000-56000 por DNAT, mport en el
#    enlace solo si está activo; mismo script en instalador y menú);
#  - VLESS + XHTTP + Reality (TCP 2053) y flow xtls-rprx-vision en las
#    cuentas Reality del 8443 (sin él Xray rechaza el enlace del panel);
#  - el puerto 10000 (Webmin, no instalado) ya no se abre.
set -u
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
# shellcheck source=tests/unit/lib/menu-sandbox.sh
source "$ROOT/tests/unit/lib/menu-sandbox.sh"

# 1) wireguard://
mkdir -p "$T/wg"
cat > "$T/wg/ana.conf" <<'EOF2'
[Interface]
PrivateKey = aB+c/d=
Address = 10.8.0.2/32
DNS = 1.1.1.1, 8.8.8.8

[Peer]
PublicKey = Srv+Pub/Key=
PresharedKey = Ps+K/=
Endpoint = vpn.example.com:51820
AllowedIPs = 0.0.0.0/0
PersistentKeepalive = 25
EOF2
link="$(run_menu '' "wg_link '$T/wg/ana.conf' ana-WG")"
check "wireguard: enlace completo con valores codificados" bash -c "[[ \"\$1\" == 'wireguard://aB%2Bc%2Fd%3D@vpn.example.com:51820?publickey=Srv%2BPub%2FKey%3D&presharedkey=Ps%2BK%2F%3D&address=10.8.0.2%2F32&mtu=1420&keepalive=25&allowedips=0.0.0.0%2F0#ana-WG' ]]" _ "$link"
out="$(run_menu '' "wg_link '$T/wg/nadie.conf' x || echo SIN-ENLACE")"
check "wireguard: sin .conf no hay enlace" bash -c "grep -qx SIN-ENLACE <<< \"\$1\" && ! grep -q wireguard <<< \"\$1\"" _ "$out"

# 2) Hysteria 2: port hopping.
mkdir -p "$T/etc/systemd/system"
cat > "$T/etc/hysteria2/config.json" <<'EOF2'
{
  "listen": ":36713",
  "obfs": { "salamander": { "password": "obfs-pass" } }
}
EOF2
out="$(run_menu '' 'hy2_hop_write_files; print_hysteria2_link ana tok')"
check "hy2: con hopping activo el enlace lleva mport=52000-56000" grep -q '^hysteria2://tok@vpn.example.com:36713?.*&mport=52000-56000#ana-HY2$' <<< "$out"
out="$(run_menu '' 'systemctl() { [[ "$1" == is-enabled ]] && return 1; command systemctl "$@"; }; print_hysteria2_link ana tok')"
check "hy2: sin hopping no lleva mport" bash -c "! grep -q mport <<< \"\$1\"" _ "$out"
: > "$LOG"; touch "$T/ipt-absent"
PATH="$T/bin:$PATH" bash "$T/libexec/nexora-hy2-hop" add
check "hy2: DNAT del rango al puerto de config.json" grep -qx 'iptables -t nat -A PREROUTING -i eth0 -p udp --dport 52000:56000 -m comment --comment nexora-hy2-hop -j DNAT --to-destination :36713' "$LOG"
check "hy2: unidad oneshot con add/del" bash -c "grep -qx 'ExecStart=$T/libexec/nexora-hy2-hop add' '$T/etc/systemd/system/nexora-hy2-hop.service' && grep -qx 'ExecStop=$T/libexec/nexora-hy2-hop del' '$T/etc/systemd/system/nexora-hy2-hop.service'"
blk() { awk "/cat <<'$1'/{f=1; next} /^$1\$/{f=0} f" "$2"; }
check "hy2: script y unidad idénticos en 64-hysteria2.sh y menú" bash -c "
  diff <(awk \"/cat <<'EOF_HY2_HOP'/{f=1; next} /^EOF_HY2_HOP\\\$/{f=0} f\" '$ROOT/legacy/modules/64-hysteria2.sh') <(awk \"/cat <<'EOF_HY2_HOP'/{f=1; next} /^EOF_HY2_HOP\\\$/{f=0} f\" '$ROOT/legacy/menu/menu.sh') >/dev/null &&
  diff <(awk \"/cat <<'EOF_HY2_HOP_UNIT'/{f=1; next} /^EOF_HY2_HOP_UNIT\\\$/{f=0} f\" '$ROOT/legacy/modules/64-hysteria2.sh') <(awk \"/cat <<'EOF_HY2_HOP_UNIT'/{f=1; next} /^EOF_HY2_HOP_UNIT\\\$/{f=0} f\" '$ROOT/legacy/menu/menu.sh') >/dev/null"
check "hy2: el instalador lo activa" grep -q 'systemctl enable --now nexora-hy2-hop.service' "$ROOT/legacy/modules/64-hysteria2.sh"
check "hy2: rango sin solapar ZiVPN (6000-19999) ni Hysteria 1 (20000-50000)" bash -c "
  grep -q 'dport 6000:19999' '$ROOT/legacy/modules/65-udp-zivpn.sh' && grep -q 'dport 20000:50000' '$ROOT/legacy/modules/63-hysteria.sh' && ! grep -rq '5[2-5][0-9][0-9][0-9]' '$ROOT/legacy/modules/30-prompts.sh'"

# 3) Firewall del instalador.
check "firewall: sin el puerto 10000 (Webmin no se instala)" bash -c "! grep -E '^_nexora_tunnel_fw_tcp_ports=' '$ROOT/legacy/modules/40-base.sh' | grep -qw 10000"
check "firewall: TCP 2053 (XHTTP+Reality) abierto" bash -c "grep -E '^_nexora_tunnel_fw_tcp_ports=' '$ROOT/legacy/modules/40-base.sh' | grep -qw 2053"

# 4) XHTTP + Reality y flow.
cat > "$T/etc/xray/reality.env" <<'EOF2'
REALITY_PRIVATE_KEY=privKEY
REALITY_PUBLIC_KEY=pubKEY
REALITY_SHORT_ID=ab12
REALITY_DEST=www.microsoft.com:443
EOF2
jq '.inbounds += [{"tag":"vless-reality","port":8443,"protocol":"vless","settings":{"clients":[{"id":"11111111-1111-1111-1111-111111111111","email":"vieja"}],"decryption":"none"},
     "streamSettings":{"network":"tcp","security":"reality","realitySettings":{"dest":"www.microsoft.com:443","serverNames":["www.microsoft.com"],"privateKey":"privKEY","shortIds":["","ab12"]}}}]' \
  "$T/etc/xray/config.json" > "$T/c.json" && mv "$T/c.json" "$T/etc/xray/config.json"
: > "$LOG"
out="$(run_menu '' 'xray_reality_upgrade')"
rm -f "$T/ipt-absent"
cfg="$T/etc/xray/config.json"
check "reality: cuentas del 8443 con flow vision" bash -c "[[ \$(jq -r '.inbounds[] | select(.tag==\"vless-reality\") | .settings.clients[0].flow' '$cfg') == xtls-rprx-vision ]]"
check "reality: inbound XHTTP en 2053 con las mismas claves" bash -c "
  jq -e '.inbounds[] | select(.tag==\"vless-xhttp-reality\") | .port == 2053 and .streamSettings.network == \"xhttp\" and .streamSettings.xhttpSettings.path == \"/xr\" and .streamSettings.realitySettings.privateKey == \"privKEY\"' '$cfg' >/dev/null"
check "reality: la cuenta existente pasa a XHTTP sin flow" bash -c "
  jq -e '.inbounds[] | select(.tag==\"vless-xhttp-reality\") | .settings.clients == [{\"id\":\"11111111-1111-1111-1111-111111111111\",\"email\":\"vieja\"}]' '$cfg' >/dev/null"
check "reality: abre TCP 2053 y reinicia una vez con aviso" bash -c "
  grep -q 'iptables -I INPUT -p tcp --dport 2053 -j ACCEPT' '$LOG' && [[ \$(grep -c '^systemctl restart xray' '$LOG') == 1 ]] && grep -qF 'Xray se reinicia una vez' <<< \"\$1\"" _ "$out"
: > "$LOG"
run_menu '' 'xray_reality_upgrade' >/dev/null
check "reality: segunda vez no hace nada" bash -c "! grep -q 'systemctl restart xray' '$LOG'"
out="$(run_menu 'nueva\n30\nn\n1\n\n' 'add_xray_reality')"
nid="$(awk '$1=="nueva"{print $2}' "$T/etc/xray/reality.txt" 2>/dev/null)"
check "reality: alta en 8443 con flow y en XHTTP sin flow" bash -c "
  jq -e --arg id '$nid' '([.inbounds[] | select(.tag==\"vless-reality\") | .settings.clients[] | select(.id==\$id and .flow==\"xtls-rprx-vision\")] | length == 1)
     and ([.inbounds[] | select(.tag==\"vless-xhttp-reality\") | .settings.clients[] | select(.id==\$id and (has(\"flow\") | not))] | length == 1)' '$cfg' >/dev/null"
check "reality: muestra el enlace XHTTP" grep -qF "vless://$nid@vpn.example.com:2053?encryption=none&security=reality&pbk=pubKEY&sni=www.microsoft.com&fp=chrome&type=xhttp&path=%2Fxr&mode=auto#nueva-Reality-XHTTP" <<< "$out"
check "instalador: inbound vless-xhttp-reality en 50-xray.sh" bash -c "grep -q '\"tag\": \"vless-xhttp-reality\"' '$ROOT/legacy/modules/50-xray.sh' && grep -q '\"xhttpSettings\": { \"path\": \"/xr\", \"mode\": \"auto\" }' '$ROOT/legacy/modules/50-xray.sh'"

printf 'pending protocols: %d/%d checks ok\n' "$((CHECKS - FAILURES))" "$CHECKS"
[[ "$FAILURES" -eq 0 ]]
