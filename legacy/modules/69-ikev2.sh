# === IKEv2 (strongSwan, EAP-MSCHAPv2) ===
# VPN nativa del teléfono (Android/iOS/Windows/macOS): no necesita
# ninguna app. Autenticación por usuario + contraseña con
# EAP-MSCHAPv2 (contraseñas VISIBLES en el menú y en
# /etc/ipsec.d/users.txt, por la regla de Pedro: nunca se ocultan).
# Alternativa EAP-TLS (certificado de cliente): ver la nota al final
# de este módulo y docs/PROTOCOLS.md; no se instala por defecto.
# Subred de clientes 10.10.0.0/24: no colisiona con ninguna subred
# del instalador (ningún módulo usa 10.x, 172.16/12 ni 192.168.x —
# verificado en todos los módulos).
# Puertos: UDP 500 + UDP 4500 (el coordinador los añade a 40-base.sh;
# este módulo además los abre en vivo con iptables + persistencia,
# como hace 64-hysteria2.sh).
IKEV2_SUBNET="10.10.0.0/24"
IKEV2_USER_DB="/etc/ipsec.d/users.txt"

echo "Instalando IKEv2 (strongSwan, UDP 500 + 4500)..."
DEBIAN_FRONTEND=noninteractive apt-get install -y strongswan strongswan-pki || { echo "ERROR: no se pudo instalar strongSwan." >&2; exit 1; }
# EAP-MSCHAPv2 vive en los plugins extra de charon. El nombre del
# paquete varía entre versiones de Ubuntu: se prueban ambos.
# SIN VERIFICAR EN CAJA REAL: qué nombre de paquete trae Ubuntu 26.04
# y si EAP-MSCHAPv2 queda cargado tras instalarlo.
if ! apt-get install -y libcharon-extra-plugins 2>/dev/null; then
  DEBIAN_FRONTEND=noninteractive apt-get install -y libstrongswan-extra-plugins || echo "ADVERTENCIA: no se pudo instalar el paquete de plugins EAP; revisa que EAP-MSCHAPv2 cargue (ipsec statusall)." >&2
fi

mkdir -p /etc/ipsec.d/{cacerts,certs,private}
chmod 700 /etc/ipsec.d/private
touch "$IKEV2_USER_DB"
chmod 600 "$IKEV2_USER_DB"

# CA propia + certificado de servidor (SAN = dominio del VPS).
# Las claves privadas quedan en modo 600.
DOMAIN_CERT="$(cat /etc/nexora-tunnel/deekayvpn/domain.txt 2>/dev/null || hostname -I | awk '{print $1}')"
if [[ ! -s /etc/ipsec.d/cacerts/ca-cert.pem ]]; then
  (umask 077; pki --gen --type rsa --size 4096 --outform pem > /etc/ipsec.d/private/ca-key.pem) || { echo "ERROR: no se pudo generar la clave de la CA IKEv2." >&2; exit 1; }
  chmod 600 /etc/ipsec.d/private/ca-key.pem
  pki --self --ca --lifetime 3650 --in /etc/ipsec.d/private/ca-key.pem --type rsa \
    --dn "CN=Nexora Tunnel IKEv2 CA" --outform pem > /etc/ipsec.d/cacerts/ca-cert.pem || { echo "ERROR: no se pudo crear la CA IKEv2." >&2; exit 1; }
  (umask 077; pki --gen --type rsa --size 4096 --outform pem > /etc/ipsec.d/private/server-key.pem) || { echo "ERROR: no se pudo generar la clave del servidor IKEv2." >&2; exit 1; }
  chmod 600 /etc/ipsec.d/private/server-key.pem
  pki --issue --lifetime 730 --in /etc/ipsec.d/private/server-key.pem --type rsa \
    --cacert /etc/ipsec.d/cacerts/ca-cert.pem --cakey /etc/ipsec.d/private/ca-key.pem \
    --dn "CN=$DOMAIN_CERT" --san "$DOMAIN_CERT" \
    --flag serverAuth --flag ikeIntermediate --outform pem > /etc/ipsec.d/certs/server-cert.pem || { echo "ERROR: no se pudo emitir el certificado del servidor IKEv2." >&2; exit 1; }
fi
chmod 600 /etc/ipsec.d/private/ca-key.pem /etc/ipsec.d/private/server-key.pem
chmod 644 /etc/ipsec.d/cacerts/ca-cert.pem /etc/ipsec.d/certs/server-cert.pem

# ipsec.conf: un solo túnel IKEv2, EAP-MSCHAPv2, pool 10.10.0.0/24.
cat > /etc/ipsec.conf <<EOF
# strongSwan IKEv2 (Nexora Tunnel) — EAP-MSCHAPv2, usuario + contraseña.
config setup
    charondebug="ike 1, knl 1, cfg 0"
    uniqueids=no

conn ikev2-vpn
    auto=add
    compress=no
    type=tunnel
    keyexchange=ikev2
    fragmentation=yes
    forceencaps=yes
    dpdaction=clear
    dpddelay=300s
    rekey=no
    left=%any
    leftid=@$DOMAIN_CERT
    leftcert=server-cert.pem
    leftsendcert=always
    leftsubnet=0.0.0.0/0
    right=%any
    rightid=%any
    rightauth=eap-mschapv2
    rightsourceip=10.10.0.0/24
    rightdns=1.1.1.1,8.8.8.8
    rightsendcert=never
    eap_identity=%identity
    ike=aes256-sha256-modp2048,aes128-sha256-modp2048
    esp=aes256-sha256,aes128-sha256
EOF
chmod 644 /etc/ipsec.conf

# ikev2-sync: reconstruye las líneas de usuario de ipsec.secrets
# desde users.txt (formato canónico de 3 campos: usuario contraseña
# expiración) sin tocar la línea RSA del servidor. Lo usa el menú y
# el cron de expiración; aplica con `ipsec rereadsecrets`.
cat <<'EOF_IKEV2_SYNC' > /usr/local/bin/ikev2-sync
#!/bin/bash
# Reconstruye las credenciales EAP de /etc/ipsec.secrets desde users.txt.
set -o pipefail
umask 077
USER_DB="/etc/ipsec.d/users.txt"
SECRETS="/etc/ipsec.secrets"
[ -f "$USER_DB" ] || { echo "ikev2-sync: falta $USER_DB." >&2; exit 1; }
tmp_secrets=$(mktemp /tmp/ipsec.secrets.XXXXXX) || exit 1
trap 'rm -f "$tmp_secrets"' EXIT
printf ': RSA /etc/ipsec.d/private/server-key.pem\n' > "$tmp_secrets"
while read -r _ik_user _ik_pass _ik_exp; do
  [ -n "$_ik_user" ] || continue
  case "$_ik_user" in \#*) continue;; esac
  printf '%s : EAP "%s"\n' "$_ik_user" "$_ik_pass" >> "$tmp_secrets"
done < "$USER_DB"
install -m 600 "$tmp_secrets" "$SECRETS" || exit 1
ipsec rereadsecrets 2>/dev/null || systemctl restart strongswan-starter.service 2>/dev/null || systemctl restart strongswan.service 2>/dev/null || true
EOF_IKEV2_SYNC
chmod 700 /usr/local/bin/ikev2-sync

# Reenvío IPv4 (persistido) + NAT/MASQUERADE para la subred IKEv2.
mkdir -p /etc/sysctl.d
printf 'net.ipv4.ip_forward=1\n' > /etc/sysctl.d/99-ikev2.conf
sysctl -p /etc/sysctl.d/99-ikev2.conf >/dev/null 2>&1 || sysctl -w net.ipv4.ip_forward=1 || true
cat > /etc/systemd/system/ikev2-nat.service <<EOF
[Unit]
Description=Restore IKEv2 NAT rules
After=network-online.target
Wants=network-online.target
Before=strongswan-starter.service
[Service]
Type=oneshot
ExecStart=/bin/bash -c 'IFACE=\$(ip -4 route ls|grep default|grep -Po "(?<=dev )(\\\\S+)"|head -1); [ -n "\$IFACE" ] && (iptables -t nat -C POSTROUTING -s $IKEV2_SUBNET -o "\$IFACE" -j MASQUERADE 2>/dev/null || iptables -t nat -A POSTROUTING -s $IKEV2_SUBNET -o "\$IFACE" -j MASQUERADE)'
ExecStart=/bin/bash -c 'iptables -C INPUT -p udp --dport 500 -j ACCEPT 2>/dev/null || iptables -I INPUT -p udp --dport 500 -j ACCEPT'
ExecStart=/bin/bash -c 'iptables -C INPUT -p udp --dport 4500 -j ACCEPT 2>/dev/null || iptables -I INPUT -p udp --dport 4500 -j ACCEPT'
ExecStart=/bin/bash -c 'iptables -C FORWARD -s $IKEV2_SUBNET -j ACCEPT 2>/dev/null || iptables -I FORWARD -s $IKEV2_SUBNET -j ACCEPT'
RemainAfterExit=yes
[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable ikev2-nat.service || { echo "ERROR: no se pudo habilitar IKEv2 NAT." >&2; exit 1; }
systemctl start ikev2-nat.service || { echo "ERROR: no se pudo iniciar IKEv2 NAT." >&2; exit 1; }
netfilter-persistent save >/dev/null 2>&1 || true

/usr/local/bin/ikev2-sync || { echo "ERROR: no se pudo generar /etc/ipsec.secrets inicial." >&2; exit 1; }
systemctl enable strongswan-starter.service 2>/dev/null || systemctl enable strongswan.service || { echo "ERROR: no se pudo habilitar strongSwan." >&2; exit 1; }
systemctl restart strongswan-starter.service 2>/dev/null || systemctl restart strongswan.service || { echo "ERROR: no se pudo iniciar strongSwan." >&2; exit 1; }

# NOTA EAP-TLS (no instalado): para autenticar por certificado de
# cliente en vez de contraseña, se emite un certificado por usuario
# con `pki --issue ... --dn "CN=<usuario>"` en /etc/ipsec.d/certs/ y
# se añade una segunda conexión con `rightauth=eap-tls` (o se cambia
# rightauth en ikev2-vpn). La CA ya existe en /etc/ipsec.d/cacerts/.

# Expiración diaria (mismo patrón que 55-expiry-crons.sh: expiración
# = ÚLTIMO campo; bloqueo, tmp y reinstalación atómica).
cat <<'EOF_IKEV2_EXP' > /usr/local/bin/ikev2-exp
#!/bin/bash
set -o pipefail
umask 077
now=$(date +%Y-%m-%d)
USER_DB="/etc/ipsec.d/users.txt"
[ -f "$USER_DB" ] || exit 0
exec 9>/run/lock/ikev2-config.lock
flock -w 30 9 || { logger -t ikev2-exp "Timed out waiting for the IKEv2 config lock"; exit 1; }
work_dir=$(mktemp -d /tmp/ikev2-exp.XXXXXX) || exit 1
trap 'rm -rf "$work_dir"' EXIT
mapfile -t expired_users < <(awk -v d="$now" '$NF < d {print $1}' "$USER_DB")
[ "${#expired_users[@]}" -gt 0 ] || exit 0
awk -v d="$now" '$NF >= d' "$USER_DB" > "$work_dir/users.txt" || exit 1
install -m 600 "$work_dir/users.txt" "$USER_DB" || exit 1
/usr/local/bin/ikev2-sync || { logger -t ikev2-exp "ikev2-sync failed after expiry cleanup"; exit 1; }
EOF_IKEV2_EXP
chmod +x /usr/local/bin/ikev2-exp
echo "5 0 * * * root /usr/local/bin/ikev2-exp >/dev/null 2>&1" > /etc/cron.d/ikev2-expiry
