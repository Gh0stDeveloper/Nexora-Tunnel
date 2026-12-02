# === SNELL v4 (servidor oficial Surge) — TCP 8446 ===
# Binario único precompilado desde el CDN oficial de Surge
# (dl.nssurge.com): snell-server-v4.1.1-linux-<arch>.zip.
# Sin checksum publicado por el autor: se verifica descomprimiendo y
# levantando el servicio (systemctl is-active tras el arranque).
# Una sola PSK compartida para todo el servidor: Snell NO tiene cuentas
# por usuario. El menú muestra la PSK y permite regenerarla; regenerar
# invalida a todos los clientes con la PSK anterior.
# Se fija la v4.1.1 (última v4): la v5 y la v6 existen, pero la v6 NO es
# compatible con clientes v4/v5 y la v4 es la que soportan más clientes
# (Surge, Streisand, NekoBox y apps de su clase).
# Línea de cliente (Surge): nombre = snell, host, 8446,
# psk=<PSK>, version=4, tfo=true
SNELL_PORT="8446"
SNELL_VER="v4.1.1"
case "$(uname -m)" in
  x86_64|amd64) SNELL_ARCH="amd64" ;;
  aarch64|arm64) SNELL_ARCH="aarch64" ;;
  armv7l|armv7*) SNELL_ARCH="armv7l" ;;
  i386|i486|i586|i686) SNELL_ARCH="i386" ;;
  *) echo "Arquitectura no soportada para Snell: $(uname -m)"; exit 1 ;;
esac

SNELL_ASSET="snell-server-${SNELL_VER}-linux-${SNELL_ARCH}.zip"
SNELL_URL="https://dl.nssurge.com/snell/${SNELL_ASSET}"
snell_tmp=$(mktemp -d /tmp/snell-install.XXXXXX) || exit 1
if ! curl -fL --retry 3 -o "$snell_tmp/$SNELL_ASSET" "$SNELL_URL"; then
  rm -rf "$snell_tmp"
  echo "Snell download failed."
  exit 1
fi
command -v unzip >/dev/null 2>&1 || apt-get install -y unzip >> "$LOG_FILE" 2>&1 || { echo "ERROR: no se pudo instalar unzip (necesario para Snell)."; rm -rf "$snell_tmp"; exit 1; }
if ! unzip -o -q "$snell_tmp/$SNELL_ASSET" -d "$snell_tmp" 2>/dev/null; then
  rm -rf "$snell_tmp"
  echo "Snell extraction failed."
  exit 1
fi
snell_bin=$(find "$snell_tmp" -name 'snell-server' -type f 2>/dev/null | head -n 1)
if [[ -z "$snell_bin" ]]; then
  rm -rf "$snell_tmp"
  echo "Snell binary not found in the release archive."
  exit 1
fi
install -m 755 "$snell_bin" /usr/local/bin/snell-server
rm -rf "$snell_tmp"

mkdir -p /etc/snell
if [[ -s /etc/snell/snell-server.conf ]]; then
  SNELL_PSK="$(awk -F'=' '/^[[:space:]]*psk[[:space:]]*=/{gsub(/[[:space:]]/, "", $2); print $2; exit}' /etc/snell/snell-server.conf)"
fi
if [[ -z "${SNELL_PSK:-}" ]]; then
  if command -v openssl >/dev/null 2>&1; then
    SNELL_PSK="$(openssl rand -hex 16)"
  else
    SNELL_PSK="sn-$RANDOM$RANDOM$RANDOM$RANDOM"
  fi
fi
cat > /etc/snell/snell-server.conf <<EOF_SNELL_CONF
[snell-server]
listen = 0.0.0.0:${SNELL_PORT}
psk = ${SNELL_PSK}
ipv6 = false
EOF_SNELL_CONF
chmod 600 /etc/snell/snell-server.conf
printf '%s\n' "$SNELL_VER" > /etc/snell/version.txt
chmod 600 /etc/snell/version.txt
unset SNELL_PSK

cat > /etc/systemd/system/snell-server.service <<'EOF_SNELL_SERVICE'
[Unit]
Description=Snell v4 server (Surge)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=root
ExecStart=/usr/local/bin/snell-server -c /etc/snell/snell-server.conf
Restart=on-failure
RestartSec=2s
LimitNOFILE=1048576
NoNewPrivileges=true
PrivateTmp=true
ProtectHome=true
ProtectSystem=full
ReadWritePaths=/etc/snell

[Install]
WantedBy=multi-user.target
EOF_SNELL_SERVICE

iptables -C INPUT -p tcp --dport "$SNELL_PORT" -j ACCEPT 2>/dev/null || iptables -I INPUT -p tcp --dport "$SNELL_PORT" -j ACCEPT
netfilter-persistent save >/dev/null 2>&1 || true
systemctl daemon-reload
systemctl enable snell-server.service
if ! systemctl restart snell-server.service; then
  journalctl -u snell-server -n 50 --no-pager
  echo "Snell failed to start."
  exit 1
fi
if ! systemctl is-active --quiet snell-server.service; then
  journalctl -u snell-server -n 50 --no-pager
  echo "Snell installed but the service is not active."
  exit 1
fi
echo "Snell v4 instalado en el puerto TCP $SNELL_PORT."
echo "Servidor: ${DOMAIN}:${SNELL_PORT}  (version=4)"
echo "PSK de Snell (visible, es la única credencial): $(awk -F'=' '/^[[:space:]]*psk[[:space:]]*=/{gsub(/[[:space:]]/, "", $2); print $2; exit}' /etc/snell/snell-server.conf)"
echo "Línea Surge: Nexora Tunnel = snell, ${DOMAIN}, ${SNELL_PORT}, psk=$(awk -F'=' '/^[[:space:]]*psk[[:space:]]*=/{gsub(/[[:space:]]/, "", $2); print $2; exit}' /etc/snell/snell-server.conf), version=4, tfo=true"
echo "Snell no tiene cuentas por usuario: quien tenga la PSK puede usar el servidor."
