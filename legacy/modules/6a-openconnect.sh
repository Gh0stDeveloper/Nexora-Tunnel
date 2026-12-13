# === OPENCONNECT (ocserv, TCP 8447) ===
# VPN compatible con Cisco AnyConnect: el cliente oficial
# (OpenConnect / AnyConnect) existe para Android, iOS, Windows y
# macOS. Autenticación por usuario + contraseña (ocpasswd).
# Contraseñas VISIBLES en el menú y en /etc/ocserv/users.txt, por la
# regla de Pedro: nunca se ocultan (el hash vive solo en ocpasswd).
# Puerto TCP 8447: el 443 es de Xray y el 4443 es de stunnel, NO se
# reutilizan. Subred de clientes 10.11.0.0/24: no colisiona con
# ninguna subred del instalador (ningún módulo usa 10.x, 172.16/12 ni
# 192.168.x — verificado en todos los módulos).
# Puerto: TCP 8447 (el coordinador lo añade a 40-base.sh; este
# módulo además lo abre en vivo con iptables + persistencia, como
# hace 64-hysteria2.sh).
# NOTA DE NUMERACIÓN: el ensamblador (scripts/build-legacy.sh)
# concatena en orden del MANIFIESTO, no por nombre de archivo; "6a"
# ordena lexicográficamente después de "69" y antes de "70", así que
# el orden 67, 68, 69, 6a, 70 es el mismo en ambos criterios.
OCSERV_PORT="${OCSERV_PORT:-8447}"
OCSERV_SUBNET="10.11.0.0/24"
OCSERV_DIR="/etc/ocserv"
OCSERV_USER_DB="/etc/ocserv/users.txt"

echo "Instalando OpenConnect (ocserv, TCP $OCSERV_PORT)..."
DEBIAN_FRONTEND=noninteractive apt-get install -y ocserv || { echo "ERROR: no se pudo instalar ocserv." >&2; exit 1; }

mkdir -p "$OCSERV_DIR"
touch "$OCSERV_USER_DB"
chmod 600 "$OCSERV_USER_DB"

# Reutiliza el certificado Xray del servidor (mismo patrón que
# Hysteria v1/v2: copias, no enlaces, para no propagar permisos).
install -m 0644 /etc/xray/xray.crt /etc/ocserv/server.crt
install -m 0600 /etc/xray/xray.key /etc/ocserv/server.key
chmod 600 /etc/ocserv/server.key
chmod 644 /etc/ocserv/server.crt

# ocserv.conf. run-as-user nobody: ocserv crea el tun como root y
# luego baja privilegios (comportamiento estándar del demonio).
# SIN VERIFICAR EN CAJA REAL: que ocserv 1.x de Ubuntu 26.04 acepte
# esta combinación exacta de directivas y arranque con ella.
cat > /etc/ocserv/ocserv.conf <<EOF
# OpenConnect (ocserv) — Nexora Tunnel
auth = "plain[passwd=/etc/ocserv/ocpasswd]"
tcp-port = $OCSERV_PORT
listen-host = 0.0.0.0
run-as-user = nobody
run-as-group = nogroup
socket-file = /run/ocserv.sock
device = vpns
server-cert = /etc/ocserv/server.crt
server-key = /etc/ocserv/server.key
ca-cert = /etc/xray/xray.crt
ipv4-network = 10.11.0.0
ipv4-netmask = 255.255.255.0
dns = 1.1.1.1
dns = 8.8.8.8
route = default
max-clients = 64
max-same-clients = 1
keepalive = 32400
dpd = 90
mobile-dpd = 1800
try-mtu-discovery = true
cert-user-oid = 0.9.2342.19200300.100.1.1
cisco-client-compat = true
dtls-legacy = true
EOF
chmod 644 /etc/ocserv/ocserv.conf

# ocserv-sync: reconstruye /etc/ocserv/ocpasswd desde users.txt
# (formato canónico de 3 campos: usuario contraseña expiración).
# ocpasswd con -c crea el archivo; sin -c añade usuarios. Lo usa el
# menú y el cron de expiración.
# SIN VERIFICAR EN CAJA REAL: el comportamiento exacto de ocpasswd
# con entrada por stdin (doble prompt de contraseña) en la versión
# empaquetada en Ubuntu 26.04.
cat <<'EOF_OCSERV_SYNC' > /usr/local/bin/ocserv-sync
#!/bin/bash
# Reconstruye /etc/ocserv/ocpasswd desde /etc/ocserv/users.txt.
set -o pipefail
umask 077
USER_DB="/etc/ocserv/users.txt"
PASSWD="/etc/ocserv/ocpasswd"
[ -f "$USER_DB" ] || { echo "ocserv-sync: falta $USER_DB." >&2; exit 1; }
tmp_passwd=$(mktemp /tmp/ocpasswd.XXXXXX) || exit 1
trap 'rm -f "$tmp_passwd"' EXIT
_first=1
while read -r _oc_user _oc_pass _oc_exp; do
  [ -n "$_oc_user" ] || continue
  case "$_oc_user" in \#*) continue;; esac
  if [ "$_first" = 1 ]; then
    printf '%s\n%s\n' "$_oc_pass" "$_oc_pass" | ocpasswd -c "$tmp_passwd" "$_oc_user" || { echo "ocserv-sync: ocpasswd falló para $_oc_user." >&2; exit 1; }
    _first=0
  else
    printf '%s\n%s\n' "$_oc_pass" "$_oc_pass" | ocpasswd "$tmp_passwd" "$_oc_user" || { echo "ocserv-sync: ocpasswd falló para $_oc_user." >&2; exit 1; }
  fi
done < "$USER_DB"
install -m 600 "$tmp_passwd" "$PASSWD" || exit 1
systemctl reload ocserv.service 2>/dev/null || systemctl restart ocserv.service 2>/dev/null || true
EOF_OCSERV_SYNC
chmod 700 /usr/local/bin/ocserv-sync

# Reenvío IPv4 (persistido) + NAT/MASQUERADE para la subred ocserv.
mkdir -p /etc/sysctl.d
printf 'net.ipv4.ip_forward=1\n' > /etc/sysctl.d/99-openconnect.conf
sysctl -p /etc/sysctl.d/99-openconnect.conf >/dev/null 2>&1 || sysctl -w net.ipv4.ip_forward=1 || true
cat > /etc/systemd/system/openconnect-nat.service <<EOF
[Unit]
Description=Restore OpenConnect NAT rules
After=network-online.target
Wants=network-online.target
Before=ocserv.service
[Service]
Type=oneshot
ExecStart=/bin/bash -c 'IFACE=\$(ip -4 route ls|grep default|grep -Po "(?<=dev )(\\\\S+)"|head -1); [ -n "\$IFACE" ] && (iptables -t nat -C POSTROUTING -s $OCSERV_SUBNET -o "\$IFACE" -j MASQUERADE 2>/dev/null || iptables -t nat -A POSTROUTING -s $OCSERV_SUBNET -o "\$IFACE" -j MASQUERADE)'
ExecStart=/bin/bash -c 'iptables -C INPUT -p tcp --dport $OCSERV_PORT -j ACCEPT 2>/dev/null || iptables -I INPUT -p tcp --dport $OCSERV_PORT -j ACCEPT'
ExecStart=/bin/bash -c 'iptables -C FORWARD -s $OCSERV_SUBNET -j ACCEPT 2>/dev/null || iptables -I FORWARD -s $OCSERV_SUBNET -j ACCEPT'
RemainAfterExit=yes
[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable openconnect-nat.service || { echo "ERROR: no se pudo habilitar OpenConnect NAT." >&2; exit 1; }
systemctl start openconnect-nat.service || { echo "ERROR: no se pudo iniciar OpenConnect NAT." >&2; exit 1; }
netfilter-persistent save >/dev/null 2>&1 || true

/usr/local/bin/ocserv-sync || { echo "ERROR: no se pudo generar /etc/ocserv/ocpasswd inicial." >&2; exit 1; }
systemctl enable ocserv.service || { echo "ERROR: no se pudo habilitar ocserv." >&2; exit 1; }
systemctl start ocserv.service || { echo "ERROR: no se pudo iniciar ocserv." >&2; exit 1; }

# Expiración diaria (mismo patrón que 55-expiry-crons.sh: expiración
# = ÚLTIMO campo; bloqueo, tmp y reinstalación atómica).
cat <<'EOF_OCSERV_EXP' > /usr/local/bin/openconnect-exp
#!/bin/bash
set -o pipefail
umask 077
now=$(date +%Y-%m-%d)
USER_DB="/etc/ocserv/users.txt"
[ -f "$USER_DB" ] || exit 0
exec 9>/run/lock/openconnect-config.lock
flock -w 30 9 || { logger -t openconnect-exp "Timed out waiting for the OpenConnect config lock"; exit 1; }
work_dir=$(mktemp -d /tmp/openconnect-exp.XXXXXX) || exit 1
trap 'rm -rf "$work_dir"' EXIT
mapfile -t expired_users < <(awk -v d="$now" '$NF < d {print $1}' "$USER_DB")
[ "${#expired_users[@]}" -gt 0 ] || exit 0
awk -v d="$now" '$NF >= d' "$USER_DB" > "$work_dir/users.txt" || exit 1
install -m 600 "$work_dir/users.txt" "$USER_DB" || exit 1
/usr/local/bin/ocserv-sync || { logger -t openconnect-exp "ocserv-sync failed after expiry cleanup"; exit 1; }
EOF_OCSERV_EXP
chmod +x /usr/local/bin/openconnect-exp
echo "5 0 * * * root /usr/local/bin/openconnect-exp >/dev/null 2>&1" > /etc/cron.d/openconnect-expiry
