# === OPENVPN (TCP 1194 + UDP 1194) ===
# VPN clásica con PKI propia (easy-rsa) bajo /etc/openvpn. TCP y UDP
# corren como DOS instancias separadas (openvpn-server@server-tcp y
# openvpn-server@server-udp) porque una sola instancia solo sirve un
# protocolo; cada una usa su propia subred (TCP 10.9.0.0/24, UDP
# 10.9.1.0/24) para no pelear por el mismo pool de IPs. Ninguna de
# las dos colisiona con otra subred del instalador (ningún módulo usa
# 10.x, 172.16/12 ni 192.168.x — verificado en todos los módulos).
# Puertos: TCP 1194 + UDP 1194 (el coordinador los añade a
# 40-base.sh; este módulo además los abre en vivo con iptables +
# persistencia, como hace 64-hysteria2.sh).
OVPN_TCP_PORT="${OVPN_TCP_PORT:-1194}"
OVPN_UDP_PORT="${OVPN_UDP_PORT:-1194}"
OVPN_TCP_SUBNET="10.9.0.0"
OVPN_UDP_SUBNET="10.9.1.0"
OVPN_DIR="/etc/openvpn"
OVPN_USER_DB="/etc/openvpn/users.txt"
OVPN_CLIENTS_DIR="/etc/openvpn/clients"
OVPN_EASYRSA_DIR="/etc/openvpn/easy-rsa"

echo "Instalando OpenVPN (TCP $OVPN_TCP_PORT + UDP $OVPN_UDP_PORT)..."
DEBIAN_FRONTEND=noninteractive apt-get install -y openvpn easy-rsa || { echo "ERROR: no se pudo instalar OpenVPN." >&2; exit 1; }

mkdir -p "$OVPN_DIR/server" "$OVPN_CLIENTS_DIR"
chmod 700 "$OVPN_DIR/server" "$OVPN_CLIENTS_DIR"
touch "$OVPN_USER_DB"
chmod 600 "$OVPN_USER_DB"

# PKI con easy-rsa (CA + certificado de servidor + DH + CRL).
# Las claves privadas quedan en modo 600; si easy-rsa no está
# (paquete ausente en el repo), se aborta: no se improvisa una PKI
# con openssl a mano dentro del instalador.
if [[ ! -s "$OVPN_EASYRSA_DIR/pki/ca.crt" ]]; then
  mkdir -p "$OVPN_EASYRSA_DIR"
  cp -r /usr/share/easy-rsa/* "$OVPN_EASYRSA_DIR/" 2>/dev/null || { echo "ERROR: no se encontró /usr/share/easy-rsa." >&2; exit 1; }
  cd "$OVPN_EASYRSA_DIR" || exit 1
  export EASYRSA_BATCH=1 EASYRSA_REQ_CN="Nexora Tunnel OpenVPN CA"
  ./easyrsa init-pki || { echo "ERROR: easyrsa init-pki falló." >&2; exit 1; }
  ./easyrsa build-ca nopass || { echo "ERROR: no se pudo crear la CA de OpenVPN." >&2; exit 1; }
  ./easyrsa gen-req server nopass || { echo "ERROR: no se pudo crear la solicitud del servidor." >&2; exit 1; }
  ./easyrsa sign-req server server || { echo "ERROR: no se pudo firmar el certificado del servidor." >&2; exit 1; }
  ./easyrsa gen-dh || { echo "ERROR: no se pudo generar los parámetros DH." >&2; exit 1; }
  ./easyrsa gen-crl || { echo "ERROR: no se pudo generar la CRL inicial." >&2; exit 1; }
  cd - >/dev/null || true
  unset EASYRSA_BATCH EASYRSA_REQ_CN
fi
install -m 0644 "$OVPN_EASYRSA_DIR/pki/ca.crt" "$OVPN_DIR/server/ca.crt"
install -m 0644 "$OVPN_EASYRSA_DIR/pki/issued/server.crt" "$OVPN_DIR/server/server.crt"
install -m 0600 "$OVPN_EASYRSA_DIR/pki/private/server.key" "$OVPN_DIR/server/server.key"
install -m 0644 "$OVPN_EASYRSA_DIR/pki/dh.pem" "$OVPN_DIR/server/dh.pem"
install -m 0644 "$OVPN_EASYRSA_DIR/pki/crl.pem" "$OVPN_DIR/server/crl.pem"
chmod 600 "$OVPN_EASYRSA_DIR/pki/private/"*.key 2>/dev/null || true
chmod 600 "$OVPN_EASYRSA_DIR/pki/private/ca.key" 2>/dev/null || true
if [[ ! -s "$OVPN_DIR/server/ta.key" ]]; then
  (umask 077; openvpn --genkey secret "$OVPN_DIR/server/ta.key") || { echo "ERROR: no se pudo generar ta.key." >&2; exit 1; }
fi
chmod 600 "$OVPN_DIR/server/ta.key"

# Puertos efectivos (los lee ovpn-make-client para los .ovpn).
printf 'OVPN_TCP_PORT=%s\nOVPN_UDP_PORT=%s\n' "$OVPN_TCP_PORT" "$OVPN_UDP_PORT" > /etc/openvpn/ports.env
chmod 644 /etc/openvpn/ports.env

# Configuración del servidor TCP (10.9.0.0/24) y UDP (10.9.1.0/24).
cat > /etc/openvpn/server/server-tcp.conf <<EOF
port $OVPN_TCP_PORT
proto tcp
dev tun
ca /etc/openvpn/server/ca.crt
cert /etc/openvpn/server/server.crt
key /etc/openvpn/server/server.key
dh /etc/openvpn/server/dh.pem
tls-auth /etc/openvpn/server/ta.key 0
crl-verify /etc/openvpn/server/crl.pem
topology subnet
server $OVPN_TCP_SUBNET 255.255.255.0
ifconfig-pool-persist /etc/openvpn/server/ipp-tcp.txt
push "redirect-gateway def1 bypass-dhcp"
push "dhcp-option DNS 1.1.1.1"
push "dhcp-option DNS 8.8.8.8"
keepalive 10 120
cipher AES-256-GCM
auth SHA256
persist-key
persist-tun
user nobody
group nogroup
status /var/log/openvpn-tcp-status.log
log-append /var/log/openvpn-tcp.log
verb 3
explicit-exit-notify 0
EOF
cat > /etc/openvpn/server/server-udp.conf <<EOF
port $OVPN_UDP_PORT
proto udp
dev tun
ca /etc/openvpn/server/ca.crt
cert /etc/openvpn/server/server.crt
key /etc/openvpn/server/server.key
dh /etc/openvpn/server/dh.pem
tls-auth /etc/openvpn/server/ta.key 0
crl-verify /etc/openvpn/server/crl.pem
topology subnet
server $OVPN_UDP_SUBNET 255.255.255.0
ifconfig-pool-persist /etc/openvpn/server/ipp-udp.txt
push "redirect-gateway def1 bypass-dhcp"
push "dhcp-option DNS 1.1.1.1"
push "dhcp-option DNS 8.8.8.8"
keepalive 10 120
cipher AES-256-GCM
auth SHA256
persist-key
persist-tun
user nobody
group nogroup
status /var/log/openvpn-udp-status.log
log-append /var/log/openvpn-udp.log
verb 3
explicit-exit-notify 1
EOF
chmod 644 /etc/openvpn/server/server-tcp.conf /etc/openvpn/server/server-udp.conf

# Reenvío IPv4 (persistido) + NAT/MASQUERADE para ambas subredes.
mkdir -p /etc/sysctl.d
printf 'net.ipv4.ip_forward=1\n' > /etc/sysctl.d/99-openvpn.conf
sysctl -p /etc/sysctl.d/99-openvpn.conf >/dev/null 2>&1 || sysctl -w net.ipv4.ip_forward=1 || true
cat > /etc/systemd/system/openvpn-nat.service <<EOF
[Unit]
Description=Restore OpenVPN NAT rules
After=network-online.target
Wants=network-online.target
Before=openvpn-server@server-tcp.service openvpn-server@server-udp.service
[Service]
Type=oneshot
ExecStart=/bin/bash -c 'IFACE=\$(ip -4 route ls|grep default|grep -Po "(?<=dev )(\\\\S+)"|head -1); [ -n "\$IFACE" ] && (iptables -t nat -C POSTROUTING -s $OVPN_TCP_SUBNET/24 -o "\$IFACE" -j MASQUERADE 2>/dev/null || iptables -t nat -A POSTROUTING -s $OVPN_TCP_SUBNET/24 -o "\$IFACE" -j MASQUERADE)'
ExecStart=/bin/bash -c 'IFACE=\$(ip -4 route ls|grep default|grep -Po "(?<=dev )(\\\\S+)"|head -1); [ -n "\$IFACE" ] && (iptables -t nat -C POSTROUTING -s $OVPN_UDP_SUBNET/24 -o "\$IFACE" -j MASQUERADE 2>/dev/null || iptables -t nat -A POSTROUTING -s $OVPN_UDP_SUBNET/24 -o "\$IFACE" -j MASQUERADE)'
ExecStart=/bin/bash -c 'iptables -C INPUT -p tcp --dport $OVPN_TCP_PORT -j ACCEPT 2>/dev/null || iptables -I INPUT -p tcp --dport $OVPN_TCP_PORT -j ACCEPT'
ExecStart=/bin/bash -c 'iptables -C INPUT -p udp --dport $OVPN_UDP_PORT -j ACCEPT 2>/dev/null || iptables -I INPUT -p udp --dport $OVPN_UDP_PORT -j ACCEPT'
RemainAfterExit=yes
[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable openvpn-nat.service || { echo "ERROR: no se pudo habilitar OpenVPN NAT." >&2; exit 1; }
systemctl start openvpn-nat.service || { echo "ERROR: no se pudo iniciar OpenVPN NAT." >&2; exit 1; }
netfilter-persistent save >/dev/null 2>&1 || true

# Helpers que usa el menú: crear y revocar clientes.
# ovpn-make-client <usuario>: genera certificado de cliente y los
# dos .ovpn (TCP y UDP) con CA/cert/clave/ta incrustados, modo 600.
cat <<'EOF_OVPN_MAKE' > /usr/local/bin/ovpn-make-client
#!/bin/bash
# Crea el certificado de un cliente OpenVPN y sus .ovpn (TCP y UDP).
set -o pipefail
umask 077
user="$1"
[ -n "$user" ] || { echo "ovpn-make-client: falta el usuario." >&2; exit 1; }
case "$user" in *[!A-Za-z0-9_.-]*|""|.*|..*) echo "ovpn-make-client: usuario inválido." >&2; exit 1;; esac
EASYRSA_DIR="/etc/openvpn/easy-rsa"
CLIENTS_DIR="/etc/openvpn/clients"
# shellcheck disable=SC1091
[ -r /etc/openvpn/ports.env ] && . /etc/openvpn/ports.env
OVPN_TCP_PORT="${OVPN_TCP_PORT:-1194}"
OVPN_UDP_PORT="${OVPN_UDP_PORT:-1194}"
# Dirección del servidor en el .ovpn: el dominio de la instalación si
# resuelve a la IP pública de este servidor; si no (sin dominio, dominio
# detrás de un CDN como Cloudflare, que no deja pasar OpenVPN, o DNS sin
# propagar), la IP pública. hostname -I daría la IP privada en la nube.
PUBLIC_IP="$(curl -4 -s --max-time 3 https://ipv4.icanhazip.com 2>/dev/null || hostname -I | awk '{print $1}')"
DOMAIN="$(cat /etc/nexora-tunnel/deekayvpn/domain.txt 2>/dev/null)"
if [ -z "$DOMAIN" ]; then
  DOMAIN="$PUBLIC_IP"
elif ! printf '%s' "$DOMAIN" | grep -Eq '^[0-9]+(\.[0-9]+){3}$'; then
  RESOLVED="$(getent ahostsv4 "$DOMAIN" 2>/dev/null | awk 'NR == 1 { print $1 }')"
  if [ -n "$PUBLIC_IP" ] && [ "$RESOLVED" != "$PUBLIC_IP" ]; then
    echo "ovpn-make-client: $DOMAIN no resuelve a $PUBLIC_IP; el .ovpn usa la IP." >&2
    DOMAIN="$PUBLIC_IP"
  fi
fi
[ -n "$DOMAIN" ] || { echo "ovpn-make-client: no se pudo determinar la dirección del servidor." >&2; exit 1; }
[ -d "$EASYRSA_DIR/pki" ] || { echo "ovpn-make-client: no existe la PKI." >&2; exit 1; }
cd "$EASYRSA_DIR" || exit 1
export EASYRSA_BATCH=1
./easyrsa gen-req "$user" nopass || exit 1
./easyrsa sign-req client "$user" || exit 1
unset EASYRSA_BATCH
for proto in tcp udp; do
  if [ "$proto" = "tcp" ]; then port="$OVPN_TCP_PORT"; else port="$OVPN_UDP_PORT"; fi
  {
    echo "client"
    echo "dev tun"
    echo "proto $proto"
    echo "remote $DOMAIN $port"
    echo "resolv-retry infinite"
    echo "nobind"
    echo "persist-key"
    echo "persist-tun"
    echo "remote-cert-tls server"
    echo "cipher AES-256-GCM"
    echo "auth SHA256"
    echo "key-direction 1"
    echo "verb 3"
    echo "<ca>"
    cat "$EASYRSA_DIR/pki/ca.crt"
    echo "</ca>"
    echo "<cert>"
    cat "$EASYRSA_DIR/pki/issued/$user.crt"
    echo "</cert>"
    echo "<key>"
    cat "$EASYRSA_DIR/pki/private/$user.key"
    echo "</key>"
    echo "<tls-auth>"
    cat /etc/openvpn/server/ta.key
    echo "</tls-auth>"
  } > "$CLIENTS_DIR/$user-$proto.ovpn" || exit 1
  chmod 600 "$CLIENTS_DIR/$user-$proto.ovpn"
done
EOF_OVPN_MAKE
chmod 700 /usr/local/bin/ovpn-make-client

# ovpn-revoke-client <usuario>: revoca el certificado, regenera la
# CRL y reinicia ambas instancias (la CRL solo se relee al arrancar).
cat <<'EOF_OVPN_REVOKE' > /usr/local/bin/ovpn-revoke-client
#!/bin/bash
# Revoca el certificado de un cliente OpenVPN y actualiza la CRL.
set -o pipefail
umask 077
user="$1"
[ -n "$user" ] || { echo "ovpn-revoke-client: falta el usuario." >&2; exit 1; }
EASYRSA_DIR="/etc/openvpn/easy-rsa"
[ -d "$EASYRSA_DIR/pki" ] || { echo "ovpn-revoke-client: no existe la PKI." >&2; exit 1; }
cd "$EASYRSA_DIR" || exit 1
export EASYRSA_BATCH=1
./easyrsa revoke "$user" || { echo "ovpn-revoke-client: no se pudo revocar $user." >&2; exit 1; }
./easyrsa gen-crl || exit 1
unset EASYRSA_BATCH
install -m 0644 "$EASYRSA_DIR/pki/crl.pem" /etc/openvpn/server/crl.pem || exit 1
rm -f "/etc/openvpn/clients/$user-tcp.ovpn" "/etc/openvpn/clients/$user-udp.ovpn" || true
systemctl restart openvpn-server@server-tcp.service openvpn-server@server-udp.service || {
  echo "ovpn-revoke-client: no se pudieron reiniciar las instancias OpenVPN." >&2
  exit 1
}
EOF_OVPN_REVOKE
chmod 700 /usr/local/bin/ovpn-revoke-client

systemctl daemon-reload
systemctl enable openvpn-server@server-tcp.service openvpn-server@server-udp.service || { echo "ERROR: no se pudo habilitar OpenVPN." >&2; exit 1; }
systemctl start openvpn-server@server-tcp.service || { echo "ERROR: no se pudo iniciar OpenVPN TCP." >&2; exit 1; }
systemctl start openvpn-server@server-udp.service || { echo "ERROR: no se pudo iniciar OpenVPN UDP." >&2; exit 1; }

# Expiración diaria (mismo patrón que 55-expiry-crons.sh: expiración
# = ÚLTIMO campo; bloqueo, tmp y reinstalación atómica). Revoca el
# certificado del cliente expirado y borra sus archivos.
cat <<'EOF_OVPN_EXP' > /usr/local/bin/openvpn-exp
#!/bin/bash
set -o pipefail
umask 077
now=$(date +%Y-%m-%d)
USER_DB="/etc/openvpn/users.txt"
[ -f "$USER_DB" ] || exit 0
exec 9>/run/lock/openvpn-config.lock
flock -w 30 9 || { logger -t openvpn-exp "Timed out waiting for the OpenVPN config lock"; exit 1; }
work_dir=$(mktemp -d /tmp/openvpn-exp.XXXXXX) || exit 1
trap 'rm -rf "$work_dir"' EXIT
mapfile -t expired_users < <(awk -v d="$now" '$NF < d {print $1}' "$USER_DB")
[ "${#expired_users[@]}" -gt 0 ] || exit 0
awk -v d="$now" '$NF >= d' "$USER_DB" > "$work_dir/users.txt" || exit 1
install -m 600 "$work_dir/users.txt" "$USER_DB" || exit 1
for _ovpn_user in "${expired_users[@]}"; do
  /usr/local/bin/ovpn-revoke-client "$_ovpn_user" 2>/dev/null || logger -t openvpn-exp "no se pudo revocar $_ovpn_user"
done
unset _ovpn_user
EOF_OVPN_EXP
chmod +x /usr/local/bin/openvpn-exp
echo "5 0 * * * root /usr/local/bin/openvpn-exp >/dev/null 2>&1" > /etc/cron.d/openvpn-expiry
