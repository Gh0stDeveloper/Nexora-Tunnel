echo "Installing Hiddify-aligned stable Xray Core v26.3.27..."
XRAY_VER="v26.3.27"

cat <<'EOF_XRAY_INSTALLER' > /usr/local/sbin/xray-install-version
#!/bin/bash
set -o pipefail
umask 077

version="${1:?Usage: xray-install-version VERSION}"
case "$(uname -m)" in
  x86_64|amd64) asset="Xray-linux-64.zip" ;;
  i386|i486|i586|i686) asset="Xray-linux-32.zip" ;;
  aarch64|arm64) asset="Xray-linux-arm64-v8a.zip" ;;
  armv7l|armv7*) asset="Xray-linux-arm32-v7a.zip" ;;
  *) echo "Unsupported Xray architecture: $(uname -m)" >&2; exit 1 ;;
esac

tmp_dir=$(mktemp -d /tmp/xray-install.XXXXXX) || exit 1
trap 'rm -rf "$tmp_dir"' EXIT
base_url="https://github.com/XTLS/Xray-core/releases/download/${version}/${asset}"

wget -qO "$tmp_dir/xray.zip" "$base_url" || { echo "Xray download failed." >&2; exit 1; }
wget -qO "$tmp_dir/xray.zip.dgst" "$base_url.dgst" || { echo "Xray digest download failed." >&2; exit 1; }
expected=$(awk -F'= *' 'toupper($1) == "SHA2-256" {print tolower($2); exit}' "$tmp_dir/xray.zip.dgst")
actual=$(sha256sum "$tmp_dir/xray.zip" | awk '{print tolower($1)}')
[ -n "$expected" ] && [ "$actual" = "$expected" ] || { echo "Xray SHA-256 verification failed." >&2; exit 1; }

unzip -q "$tmp_dir/xray.zip" -d "$tmp_dir/unpacked" || exit 1
[ -f "$tmp_dir/unpacked/xray" ] || { echo "Xray binary missing from archive." >&2; exit 1; }
chmod 755 "$tmp_dir/unpacked/xray"
if [ -s /etc/xray/config.json ]; then
  "$tmp_dir/unpacked/xray" run -test -config /etc/xray/config.json || {
    echo "The downloaded Xray version rejected the current configuration." >&2
    exit 1
  }
fi
install -m 755 "$tmp_dir/unpacked/xray" /usr/local/bin/xray.new
mv -f /usr/local/bin/xray.new /usr/local/bin/xray
EOF_XRAY_INSTALLER
chmod 700 /usr/local/sbin/xray-install-version

if ! /usr/local/sbin/xray-install-version "$XRAY_VER"; then
  echo "Unable to install a verified Xray Core ${XRAY_VER} binary."
  exit 1
fi

touch /etc/xray/vless.txt
chmod 600 /etc/xray/vless.txt
touch /etc/xray/reality.txt
chmod 600 /etc/xray/reality.txt
touch /etc/xray/shadowsocks.txt
chmod 600 /etc/xray/shadowsocks.txt
touch /etc/xray/shadowsocks-legacy.txt
chmod 600 /etc/xray/shadowsocks-legacy.txt

{
  printf 'XRAY_TLS_ALLOW_INSECURE=%q\n' "$XRAY_TLS_ALLOW_INSECURE"
  printf 'XRAY_CERT_SOURCE=%q\n' "$XRAY_CERT_SOURCE"
} > /etc/xray/server.env
chmod 600 /etc/xray/server.env

# VLESS + Reality (puerto 8443): par de claves X25519 y destino/SNI.
# El par se genera UNA sola vez: si /etc/xray/reality.env ya tiene
# claves, se reutilizan para no romper los enlaces Reality ya dados.
# El destino es configurable con la variable de entorno
# XRAY_REALITY_DEST (formato host:puerto); en instalación interactiva
# se pregunta con el predeterminado www.microsoft.com:443.
XRAY_REALITY_ENV="/etc/xray/reality.env"
if [[ -s "$XRAY_REALITY_ENV" ]]; then
  # shellcheck disable=SC1090
  source "$XRAY_REALITY_ENV"
fi
if [[ -z "${REALITY_PRIVATE_KEY:-}" || -z "${REALITY_PUBLIC_KEY:-}" ]]; then
  echo "Generando par de claves Reality (X25519)..."
  _reality_keys="$(/usr/local/bin/xray x25519 2>/dev/null)" || { echo "No se pudo generar el par de claves Reality." >&2; exit 1; }
  REALITY_PRIVATE_KEY="$(printf '%s' "$_reality_keys" | awk '/^Private key:/{print $3; exit} /^PrivateKey:/{print $2; exit}')"
  REALITY_PUBLIC_KEY="$(printf '%s' "$_reality_keys" | awk '/^Public key:/{print $3; exit} /^Password \(PublicKey\):/{print $3; exit}')"
  unset _reality_keys
  if [[ -z "$REALITY_PRIVATE_KEY" || -z "$REALITY_PUBLIC_KEY" ]]; then
    echo "No se pudo generar el par de claves Reality (salida de 'xray x25519' inesperada)." >&2
    exit 1
  fi
  REALITY_SHORT_ID="$(openssl rand -hex 8 2>/dev/null || echo "0123456789abcdef")"
fi
REALITY_DEST="${XRAY_REALITY_DEST:-${REALITY_DEST:-www.microsoft.com:443}}"
if [ -t 0 ]; then
  read -rp "Destino Reality (SNI, host:puerto) [${REALITY_DEST}]: " -e -i "$REALITY_DEST" _reality_dest_in || true
  if [[ -n "${_reality_dest_in:-}" ]]; then
    if [[ "$_reality_dest_in" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?:[0-9]{1,5}$ ]]; then
      REALITY_DEST="$_reality_dest_in"
    else
      echo "Destino Reality inválido ('${_reality_dest_in}'); se usa ${REALITY_DEST}."
    fi
  fi
  unset _reality_dest_in
fi
if ! [[ "$REALITY_DEST" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?:[0-9]{1,5}$ ]]; then
  echo "Destino Reality inválido ('${REALITY_DEST}'); se usa www.microsoft.com:443." >&2
  REALITY_DEST="www.microsoft.com:443"
fi
REALITY_DEST_HOST="${REALITY_DEST%%:*}"
{
  printf 'REALITY_PRIVATE_KEY=%q\n' "$REALITY_PRIVATE_KEY"
  printf 'REALITY_PUBLIC_KEY=%q\n' "$REALITY_PUBLIC_KEY"
  printf 'REALITY_SHORT_ID=%q\n' "${REALITY_SHORT_ID:-}"
  printf 'REALITY_DEST=%q\n' "$REALITY_DEST"
} > "$XRAY_REALITY_ENV"
chmod 600 "$XRAY_REALITY_ENV"
echo "Reality: destino ${REALITY_DEST}, clave pública ${REALITY_PUBLIC_KEY}."

# Xray rechaza inbounds Shadowsocks sin usuarios ni settings.password:
# se siembra un placeholder con clave aleatoria (solo vive en
# config.json 600). No afecta cuentas V2Ray/VMess ni las Shadowsocks
# reales que el menú añade después. La clave 2022 debe ser base64 de
# 32 bytes; la legacy acepta cualquier contraseña.
SS_SEED_KEY="$(openssl rand -base64 32)"
SS_SEED_PASS="$(openssl rand -hex 16)"
if [[ -s /etc/xray/config.json ]]; then cp -a /etc/xray/config.json "/etc/xray/config.json.bak.$(date +%Y%m%d%H%M%S)" 2>/dev/null || true; fi
cat <<EOF > /etc/xray/config.json
{
  "log": { "access": "/var/log/xray/access.log", "error": "/var/log/xray/error.log", "loglevel": "info" },
  "api": { "tag": "api", "listen": "127.0.0.1:10085", "services": ["HandlerService"] },
  "inbounds": [
    {
      "tag": "vless-tls-dispatcher",
      "port": 443,
      "protocol": "vless",
      "settings": {
        "clients": [],
        "decryption": "none",
        "fallbacks": [
          { "path": "/sub", "dest": 85 },
          { "path": "/dl", "dest": 85 },
          { "path": "/httpupgrade", "dest": 10005, "xver": 2 },
          { "path": "/vless-tcp", "dest": 10007, "xver": 2 },
          { "path": "/vmess-hup", "dest": 10011, "xver": 2 },
          { "path": "/vmess-tcp", "dest": 10008, "xver": 2 },
          { "path": "/trojan", "dest": 10013, "xver": 2 },
          { "path": "/vless", "dest": 10003, "xver": 2 },
          { "path": "/vmess", "dest": 10009, "xver": 2 },
          { "path": "/xhttp", "dest": 10004, "xver": 2 },
          { "path": "/vmess-xhttp", "dest": 10010, "xver": 2 },
          { "alpn": "h2", "dest": 10444, "xver": 2 },
          { "dest": 666 }
        ]
      },
      "streamSettings": {
        "network": "tcp",
        "security": "tls",
        "tlsSettings": {
          "alpn": ["h2", "http/1.1"],
          "certificates": [
            { "certificateFile": "/etc/xray/xray.crt", "keyFile": "/etc/xray/xray.key" }
          ]
        },
        "sockopt": { "tcpFastOpen": true }
      }
    },
    {
      "tag": "vless-reality",
      "port": 8443,
      "protocol": "vless",
      "settings": {
        "clients": [],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "tcp",
        "security": "reality",
        "realitySettings": {
          "show": false,
          "dest": "$REALITY_DEST",
          "xver": 0,
          "serverNames": ["$REALITY_DEST_HOST"],
          "privateKey": "$REALITY_PRIVATE_KEY",
          "shortIds": ["", "$REALITY_SHORT_ID"],
          "fingerprint": "chrome"
        },
        "sockopt": { "tcpFastOpen": true }
      }
    },
    {
      "tag": "vless-xhttp-reality",
      "port": 2053,
      "protocol": "vless",
      "settings": {
        "clients": [],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "xhttp",
        "security": "reality",
        "realitySettings": {
          "show": false,
          "dest": "$REALITY_DEST",
          "xver": 0,
          "serverNames": ["$REALITY_DEST_HOST"],
          "privateKey": "$REALITY_PRIVATE_KEY",
          "shortIds": ["", "$REALITY_SHORT_ID"],
          "fingerprint": "chrome"
        },
        "xhttpSettings": { "path": "/xr", "mode": "auto" }
      }
    },
    {
      "tag": "vless-tcp-http",
      "listen": "127.0.0.1",
      "port": 10007,
      "protocol": "vless",
      "settings": { "clients": [], "decryption": "none" },
      "streamSettings": {
        "network": "tcp",
        "security": "none",
        "tcpSettings": { "header": { "type": "http", "request": { "path": ["/vless-tcp"] } } },
        "sockopt": { "acceptProxyProtocol": true, "tcpFastOpen": true }
      }
    },
    {
      "tag": "vless-plain-public",
      "port": "80,8080,8880",
      "protocol": "vless",
      "settings": {
        "clients": [],
        "decryption": "none",
        "fallbacks": [
          { "path": "/vless-tcp", "dest": 10007, "xver": 2 },
          { "path": "/vmess-tcp", "dest": 10008, "xver": 2 },
          { "path": "/vmess-hup", "dest": 10011, "xver": 2 },
          { "path": "/vless", "dest": 10003, "xver": 2 },
          { "path": "/vmess", "dest": 10009, "xver": 2 },
          { "path": "/httpupgrade", "dest": 10005, "xver": 2 },
          { "path": "/xhttp", "dest": 10004, "xver": 2 },
          { "path": "/vmess-xhttp", "dest": 10010, "xver": 2 },
          { "dest": 10080 }
        ]
      },
      "streamSettings": { "network": "tcp", "security": "none" }
    },
    {
      "tag": "vless-ws",
      "listen": "127.0.0.1",
      "port": 10003,
      "protocol": "vless",
      "settings": { "clients": [], "decryption": "none" },
      "streamSettings": {
        "network": "ws",
        "security": "none",
        "wsSettings": { "path": "/vless" },
        "sockopt": { "acceptProxyProtocol": true, "tcpFastOpen": true }
      }
    },
    {
      "tag": "vless-xhttp",
      "listen": "127.0.0.1",
      "port": 10004,
      "protocol": "vless",
      "settings": { "clients": [], "decryption": "none" },
      "streamSettings": {
        "network": "xhttp",
        "security": "none",
        "xhttpSettings": { "path": "/xhttp", "mode": "auto" },
        "sockopt": { "acceptProxyProtocol": true, "tcpFastOpen": true }
      }
    },
    {
      "tag": "vless-httpupgrade",
      "listen": "127.0.0.1",
      "port": 10005,
      "protocol": "vless",
      "settings": { "clients": [], "decryption": "none" },
      "streamSettings": {
        "network": "httpupgrade",
        "security": "none",
        "httpupgradeSettings": { "path": "/httpupgrade", "host": "" },
        "sockopt": { "acceptProxyProtocol": true, "tcpFastOpen": true }
      }
    },
    {
      "tag": "vless-grpc",
      "listen": "127.0.0.1",
      "port": 10006,
      "protocol": "vless",
      "settings": { "clients": [], "decryption": "none" },
      "streamSettings": {
        "network": "grpc",
        "security": "none",
        "grpcSettings": { "serviceName": "grpc-svc" },
        "sockopt": { "acceptProxyProtocol": true, "tcpFastOpen": true }
      }
    },
    {
      "tag": "vmess-tcp-http",
      "listen": "127.0.0.1",
      "port": 10008,
      "protocol": "vmess",
      "settings": { "clients": [] },
      "streamSettings": {
        "network": "tcp",
        "security": "none",
        "tcpSettings": { "header": { "type": "http", "request": { "path": ["/vmess-tcp"] } } },
        "sockopt": { "acceptProxyProtocol": true, "tcpFastOpen": true }
      }
    },
    {
      "tag": "vmess-ws",
      "listen": "127.0.0.1",
      "port": 10009,
      "protocol": "vmess",
      "settings": { "clients": [] },
      "streamSettings": {
        "network": "ws",
        "security": "none",
        "wsSettings": { "path": "/vmess" },
        "sockopt": { "acceptProxyProtocol": true, "tcpFastOpen": true }
      }
    },
    {
      "tag": "vmess-xhttp",
      "listen": "127.0.0.1",
      "port": 10010,
      "protocol": "vmess",
      "settings": { "clients": [] },
      "streamSettings": {
        "network": "xhttp",
        "security": "none",
        "xhttpSettings": { "path": "/vmess-xhttp", "mode": "auto" },
        "sockopt": { "acceptProxyProtocol": true, "tcpFastOpen": true }
      }
    },
    {
      "tag": "vmess-httpupgrade",
      "listen": "127.0.0.1",
      "port": 10011,
      "protocol": "vmess",
      "settings": { "clients": [] },
      "streamSettings": {
        "network": "httpupgrade",
        "security": "none",
        "httpupgradeSettings": { "path": "/vmess-hup", "host": "" },
        "sockopt": { "acceptProxyProtocol": true, "tcpFastOpen": true }
      }
    },
    {
      "tag": "vmess-grpc",
      "listen": "127.0.0.1",
      "port": 10012,
      "protocol": "vmess",
      "settings": { "clients": [] },
      "streamSettings": {
        "network": "grpc",
        "security": "none",
        "grpcSettings": { "serviceName": "vmess-grpc-svc" },
        "sockopt": { "acceptProxyProtocol": true, "tcpFastOpen": true }
      }
    },
    {
      "tag": "trojan-ws",
      "listen": "127.0.0.1",
      "port": 10013,
      "protocol": "trojan",
      "settings": { "clients": [] },
      "streamSettings": {
        "network": "ws",
        "security": "none",
        "wsSettings": { "path": "/trojan" },
        "sockopt": { "acceptProxyProtocol": true, "tcpFastOpen": true }
      }
    },
    {
      "tag": "shadowsocks-2022",
      "port": 8388,
      "protocol": "shadowsocks",
      "settings": {
        "method": "2022-blake3-aes-256-gcm",
        "password": "$SS_SEED_KEY",
        "users": [{ "email": "placeholder-seed", "password": "$SS_SEED_KEY" }],
        "network": "tcp,udp"
      }
    },
    {
      "tag": "shadowsocks-legacy",
      "port": 8389,
      "protocol": "shadowsocks",
      "settings": {
        "method": "aes-256-gcm",
        "password": "$SS_SEED_PASS",
        "users": [{ "email": "placeholder-seed", "password": "$SS_SEED_PASS", "method": "aes-256-gcm" }],
        "network": "tcp,udp"
      }
    }
  ],
  "outbounds": [
    { "protocol": "freedom", "settings": {} },
    { "protocol": "blackhole", "settings": {}, "tag": "blocked" }
  ]
}
EOF
chmod 600 /etc/xray/config.json

mkdir -p /var/log/xray
if ! /usr/local/bin/xray run -test -config /etc/xray/config.json; then
  echo "Xray configuration validation failed. Review the Xray error printed above."
  exit 1
fi

# API local de Xray para altas/bajas sin reinicio (menú). El guardián
# restringe el puerto 10085 al grupo nexora-xray-api antes de arrancar.
install -d -m 755 /usr/local/libexec /etc/systemd/system/xray.service.d
cat <<'EOF_XRAY_API_GUARD' > /usr/local/libexec/nexora-xray-api-guard
#!/bin/bash
# nexora-xray-api-guard — solo los procesos del grupo nexora-xray-api
# pueden conectar a la API local de Xray (127.0.0.1:10085). Sin bloque
# "api" en la configuración no hace nada.
PORT=10085
GROUP=nexora-xray-api
CONFIG=/etc/xray/config.json
if command -v jq >/dev/null 2>&1 && ! jq -e '.api.listen' "$CONFIG" >/dev/null 2>&1; then
  exit 0
fi
command -v iptables >/dev/null 2>&1 || { echo "nexora-xray-api-guard: falta iptables" >&2; exit 1; }
getent group "$GROUP" >/dev/null 2>&1 || groupadd -r "$GROUP" || exit 1
gid=$(getent group "$GROUP" | cut -d: -f3)
[[ -n "$gid" ]] || exit 1
while iptables -D OUTPUT -o lo -p tcp --dport "$PORT" -m owner --gid-owner "$gid" -j ACCEPT 2>/dev/null; do :; done
while iptables -D OUTPUT -o lo -p tcp --dport "$PORT" -j REJECT 2>/dev/null; do :; done
iptables -I OUTPUT 1 -o lo -p tcp --dport "$PORT" -j REJECT || exit 1
iptables -I OUTPUT 1 -o lo -p tcp --dport "$PORT" -m owner --gid-owner "$gid" -j ACCEPT || exit 1
exit 0
EOF_XRAY_API_GUARD
chmod 755 /usr/local/libexec/nexora-xray-api-guard
printf '[Service]\nExecStartPre=/usr/local/libexec/nexora-xray-api-guard\n' > /etc/systemd/system/xray.service.d/nexora-api-guard.conf

cat <<EOF > /etc/systemd/system/xray.service
[Unit]
Description=Xray Service
After=network.target nss-lookup.target
[Service]
User=root
CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_BIND_SERVICE
AmbientCapabilities=CAP_NET_ADMIN CAP_NET_BIND_SERVICE
NoNewPrivileges=true
ExecStart=/usr/local/bin/xray run -config /etc/xray/config.json
Restart=on-failure
RestartSec=2
LimitNPROC=10000
LimitNOFILE=1000000
[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl disable --now haproxy 2>/dev/null || true
systemctl enable xray
systemctl restart xray


cat <<'EOF_H2_ROUTER' > /etc/haproxy/haproxy.cfg
global
    log /dev/log local0
    maxconn 100000
    daemon

defaults
    log global
    mode http
    option dontlognull
    timeout connect 5s
    timeout client 1h
    timeout server 1h
    timeout tunnel 1h

frontend xray_h2_router
    bind 127.0.0.1:10444 accept-proxy proto h2
    mode http
    use_backend vless_grpc_h2 if { path_beg /grpc-svc/ }
    use_backend vmess_grpc_h2 if { path_beg /vmess-grpc-svc/ }
    use_backend vless_xhttp_h2 if { path_beg /xhttp }
    use_backend vmess_xhttp_h2 if { path_beg /vmess-xhttp }
    default_backend reject_h2

backend vless_grpc_h2
    mode http
    server xray 127.0.0.1:10006 send-proxy-v2 proto h2

backend vmess_grpc_h2
    mode http
    server xray 127.0.0.1:10012 send-proxy-v2 proto h2

backend vless_xhttp_h2
    mode http
    server xray 127.0.0.1:10004 send-proxy-v2 proto h2

backend vmess_xhttp_h2
    mode http
    server xray 127.0.0.1:10010 send-proxy-v2 proto h2

backend reject_h2
    mode http
    http-request return status 404
EOF_H2_ROUTER

if ! haproxy -c -f /etc/haproxy/haproxy.cfg; then
  echo "Internal HTTP/2 router validation failed."
  exit 1
fi
mkdir -p /etc/systemd/system/haproxy.service.d
cat <<'EOF_H2_UNIT' > /etc/systemd/system/haproxy.service.d/xray-order.conf
[Unit]
After=xray.service network-online.target
Wants=xray.service network-online.target
EOF_H2_UNIT
systemctl daemon-reload
systemctl enable haproxy
systemctl restart haproxy

