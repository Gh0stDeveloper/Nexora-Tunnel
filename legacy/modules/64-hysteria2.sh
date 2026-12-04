# === HYSTERIA 2 (official core, separate from Hysteria v1) ===
HYSTERIA2_VER="app/v2.9.3"
case "$(uname -m)" in
  x86_64|amd64) HYSTERIA2_ASSET="hysteria-linux-amd64" ;;
  i386|i486|i586|i686) HYSTERIA2_ASSET="hysteria-linux-386" ;;
  aarch64|arm64) HYSTERIA2_ASSET="hysteria-linux-arm64" ;;
  armv7l|armv7*) HYSTERIA2_ASSET="hysteria-linux-arm" ;;
  *) echo "Unsupported Hysteria 2 architecture: $(uname -m)"; exit 1 ;;
esac

HYSTERIA2_RELEASE_URL="https://github.com/HyNetworks/hysteria/releases/download/${HYSTERIA2_VER}"
hyst2_tmp=$(mktemp -d /tmp/hysteria2-install.XXXXXX) || exit 1
if ! curl -fL --retry 3 -o "$hyst2_tmp/$HYSTERIA2_ASSET" "$HYSTERIA2_RELEASE_URL/$HYSTERIA2_ASSET" ||
   ! curl -fL --retry 3 -o "$hyst2_tmp/hashes.txt" "$HYSTERIA2_RELEASE_URL/hashes.txt"; then
  rm -rf "$hyst2_tmp"
  echo "Hysteria 2 download failed."
  exit 1
fi
hyst2_expected=$(awk -v asset="$HYSTERIA2_ASSET" '$2 == asset || $2 == "build/" asset || $2 == "*" asset {print tolower($1); exit}' "$hyst2_tmp/hashes.txt")
hyst2_actual=$(sha256sum "$hyst2_tmp/$HYSTERIA2_ASSET" | awk '{print tolower($1)}')
if [ -z "$hyst2_expected" ] || [ "$hyst2_actual" != "$hyst2_expected" ]; then
  rm -rf "$hyst2_tmp"
  echo "Hysteria 2 SHA-256 verification failed."
  exit 1
fi
install -m 755 "$hyst2_tmp/$HYSTERIA2_ASSET" /usr/local/bin/hysteria2
rm -rf "$hyst2_tmp"

mkdir -p /etc/hysteria2
mkdir -p /usr/local/libexec
cat <<'EOF_HYST2_AUTH' > /usr/local/libexec/hysteria2-auth
#!/bin/bash
user_db="/etc/hysteria2/users.txt"
auth="$2"
[ -n "$auth" ] && [ -r "$user_db" ] || exit 1
awk -v token="$auth" '$2 == token {print $1; found=1; exit} END {exit !found}' "$user_db"
EOF_HYST2_AUTH
chmod 700 /usr/local/libexec/hysteria2-auth

HYST2_INITIAL_TOKEN=$(cat /proc/sys/kernel/random/uuid)
jq -n \
  --arg listen ":$HYST2_PORT" \
  --arg cert "/etc/xray/xray.crt" \
  --arg key "/etc/xray/xray.key" \
  --arg obfs "$OBFS" '
  {
    listen: $listen,
    tls: {cert: $cert, key: $key},
    auth: {type: "command", command: "/usr/local/libexec/hysteria2-auth"},
    obfs: {type: "salamander", salamander: {password: $obfs}},
    masquerade: {
      type: "proxy",
      proxy: {url: "https://www.microsoft.com/", rewriteHost: true}
    }
  }
' > /etc/hysteria2/config.json
chmod 600 /etc/hysteria2/config.json
printf 'default %s %s\n' "$HYST2_INITIAL_TOKEN" "$(date -d '+365 days' +%Y-%m-%d)" > /etc/hysteria2/users.txt
chmod 600 /etc/hysteria2/users.txt

# Port hopping: UDP 52000-56000 -> puerto de Hysteria 2 (mismos textos
# que hy2_hop_write_files del menú). Se activa tras arrancar el servicio.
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
chmod 755 /usr/local/libexec/nexora-hy2-hop

cat <<'EOF_HYST2_SERVICE' > /etc/systemd/system/hysteria2-server.service
[Unit]
Description=Official Hysteria 2 Server
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=root
ExecStart=/usr/local/bin/hysteria2 server --config /etc/hysteria2/config.json
Restart=on-failure
RestartSec=2s
LimitNOFILE=1048576
NoNewPrivileges=true
PrivateTmp=true
ProtectHome=true
ProtectSystem=full
ReadOnlyPaths=/etc/xray/xray.crt /etc/xray/xray.key
ReadWritePaths=/etc/hysteria2

[Install]
WantedBy=multi-user.target
EOF_HYST2_SERVICE

iptables -C INPUT -p udp --dport "$HYST2_PORT" -j ACCEPT 2>/dev/null || iptables -I INPUT -p udp --dport "$HYST2_PORT" -j ACCEPT
netfilter-persistent save >/dev/null 2>&1 || true
systemctl daemon-reload
systemctl enable hysteria2-server.service
if ! systemctl restart hysteria2-server.service; then
  journalctl -u hysteria2-server -n 50 --no-pager
  echo "Hysteria 2 failed to start."
  exit 1
fi

# Port hopping activo por defecto; si falla, Hysteria 2 sigue en su puerto.
systemctl daemon-reload
systemctl enable --now nexora-hy2-hop.service >/dev/null 2>&1 \
  || echo "ADVERTENCIA: no se pudo activar el port hopping de Hysteria 2 (UDP 52000-56000)." >&2
