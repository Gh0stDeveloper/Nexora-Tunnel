# === WIREGUARD (UDP 51820) ===
# VPN clásica por túnel de kernel; si el kernel del VPS no trae el
# módulo, se usa userspace (wireguard-go). Subred 10.8.0.0/24: no
# colisiona con ninguna subred del instalador (ningún módulo usa
# 10.x, 172.16/12 ni 192.168.x — verificado en todos los módulos).
# Puertos: UDP 51820 (el coordinador lo añade a 40-base.sh; este
# módulo además abre el puerto en vivo con iptables + persistencia,
# como hace 64-hysteria2.sh).
WG_PORT="${WG_PORT:-51820}"
WG_SUBNET="10.8.0.0/24"
WG_DIR="/etc/wireguard"
WG_PEERS_DB="/etc/wireguard/peers.txt"
WG_CLIENTS_DIR="/etc/wireguard/clients"
WG_KEYS_DIR="/etc/wireguard/keys"

echo "Instalando WireGuard (UDP $WG_PORT)..."
DEBIAN_FRONTEND=noninteractive apt-get install -y wireguard wireguard-tools || { echo "ERROR: no se pudo instalar WireGuard." >&2; exit 1; }

mkdir -p "$WG_DIR" "$WG_CLIENTS_DIR" "$WG_KEYS_DIR"
chmod 700 "$WG_DIR" "$WG_CLIENTS_DIR" "$WG_KEYS_DIR"

# Backend: módulo del kernel si está disponible; si no, userspace
# (wireguard-go). En Ubuntu 26.04 el módulo viene en el kernel
# genérico, pero un VPS con kernel propio puede no traerlo: NO se
# asume. El resultado queda en /etc/wireguard/backend.txt.
# SIN VERIFICAR EN CAJA REAL: qué backend usa el VPS concreto.
WG_BACKEND="kernel"
if ! modprobe wireguard 2>/dev/null || [[ ! -d /sys/module/wireguard ]]; then
  echo "Módulo wireguard del kernel no disponible; usando wireguard-go (userspace)."
  DEBIAN_FRONTEND=noninteractive apt-get install -y wireguard-go || { echo "ERROR: no se pudo instalar wireguard-go." >&2; exit 1; }
  WG_BACKEND="userspace"
fi
printf '%s\n' "$WG_BACKEND" > /etc/wireguard/backend.txt
chmod 600 /etc/wireguard/backend.txt
if [[ "$WG_BACKEND" == "userspace" ]]; then
  mkdir -p /etc/systemd/system/wg-quick@wg0.service.d
  cat > /etc/systemd/system/wg-quick@wg0.service.d/userspace.conf <<'EOF_WG_USERSPACE'
[Service]
Environment=WG_QUICK_USERSPACE_IMPLEMENTATION=wireguard-go
EOF_WG_USERSPACE
fi

# Claves del servidor (modo 600; la pública se comparte en cada .conf).
# El umask 077 va en subshell: no debe filtrarse a los módulos que
# siguen en el instalador ensamblado.
if [[ ! -s /etc/wireguard/server.key ]]; then
  (umask 077; wg genkey | tee /etc/wireguard/server.key | wg pubkey > /etc/wireguard/server.pub)
fi
chmod 600 /etc/wireguard/server.key
chmod 644 /etc/wireguard/server.pub
touch "$WG_PEERS_DB"
chmod 600 "$WG_PEERS_DB"

# wg-rebuild: reconstruye /etc/wireguard/wg0.conf desde peers.txt
# (formato canónico de 3 campos: usuario ip expiración) + las claves
# por peer en keys/<usuario>.keys (línea 1: pública, línea 2: psk).
# Aplica con `wg syncconf` si la interfaz ya existe, si no reinicia
# wg-quick@wg0. Lo usa el menú y el cron de expiración.
cat <<'EOF_WG_REBUILD' > /usr/local/bin/wg-rebuild
#!/bin/bash
# Reconstruye wg0.conf desde /etc/wireguard/peers.txt y lo aplica.
set -o pipefail
umask 077
WG_DIR="/etc/wireguard"
WG_PEERS_DB="/etc/wireguard/peers.txt"
WG_KEYS_DIR="/etc/wireguard/keys"
[ -s "$WG_DIR/server.key" ] || { echo "wg-rebuild: falta la clave del servidor." >&2; exit 1; }
tmp_cfg=$(mktemp /tmp/wg0.conf.XXXXXX) || exit 1
trap 'rm -f "$tmp_cfg"' EXIT
{
  printf '[Interface]\nAddress = 10.8.0.1/24\nListenPort = 51820\nPrivateKey = %s\n\n' "$(cat "$WG_DIR/server.key")"
  while read -r _wg_user _wg_ip _wg_exp; do
    [ -n "$_wg_user" ] || continue
    _wg_keys="$WG_KEYS_DIR/$_wg_user.keys"
    [ -f "$_wg_keys" ] || { echo "wg-rebuild: sin claves para $_wg_user, se omite." >&2; continue; }
    _wg_pub=$(sed -n '1p' "$_wg_keys")
    _wg_psk=$(sed -n '2p' "$_wg_keys")
    [ -n "$_wg_pub" ] || continue
    printf '[Peer]\nPublicKey = %s\n' "$_wg_pub"
    [ -n "$_wg_psk" ] && printf 'PresharedKey = %s\n' "$_wg_psk"
    printf 'AllowedIPs = %s/32\n\n' "$_wg_ip"
  done < "$WG_PEERS_DB"
} > "$tmp_cfg" || exit 1
install -m 600 "$tmp_cfg" /etc/wireguard/wg0.conf || exit 1
if wg show wg0 >/dev/null 2>&1; then
  wg syncconf wg0 /etc/wireguard/wg0.conf || { echo "wg-rebuild: wg syncconf falló." >&2; exit 1; }
else
  systemctl restart wg-quick@wg0 || { echo "wg-rebuild: no se pudo iniciar wg-quick@wg0." >&2; exit 1; }
fi
EOF_WG_REBUILD
chmod 700 /usr/local/bin/wg-rebuild

# Reenvío IPv4 (persistido) + NAT/MASQUERADE para la subred WG.
# Sigue el patrón de 63/65: servicio oneshot que restaura las reglas.
mkdir -p /etc/sysctl.d
printf 'net.ipv4.ip_forward=1\n' > /etc/sysctl.d/99-wireguard.conf
sysctl -p /etc/sysctl.d/99-wireguard.conf >/dev/null 2>&1 || sysctl -w net.ipv4.ip_forward=1 || true
cat > /etc/systemd/system/wireguard-nat.service <<EOF
[Unit]
Description=Restore WireGuard NAT rules
After=network-online.target
Wants=network-online.target
Before=wg-quick@wg0.service
[Service]
Type=oneshot
ExecStart=/bin/bash -c 'IFACE=\$(ip -4 route ls|grep default|grep -Po "(?<=dev )(\\\\S+)"|head -1); [ -n "\$IFACE" ] && (iptables -t nat -C POSTROUTING -s $WG_SUBNET -o "\$IFACE" -j MASQUERADE 2>/dev/null || iptables -t nat -A POSTROUTING -s $WG_SUBNET -o "\$IFACE" -j MASQUERADE)'
ExecStart=/bin/bash -c 'iptables -C FORWARD -i wg0 -j ACCEPT 2>/dev/null || iptables -I FORWARD -i wg0 -j ACCEPT'
ExecStart=/bin/bash -c 'iptables -C FORWARD -o wg0 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT 2>/dev/null || iptables -I FORWARD -o wg0 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT'
ExecStart=/bin/bash -c 'iptables -C INPUT -p udp --dport $WG_PORT -j ACCEPT 2>/dev/null || iptables -I INPUT -p udp --dport $WG_PORT -j ACCEPT'
RemainAfterExit=yes
[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable wireguard-nat.service || { echo "ERROR: no se pudo habilitar WireGuard NAT." >&2; exit 1; }
systemctl start wireguard-nat.service || { echo "ERROR: no se pudo iniciar WireGuard NAT." >&2; exit 1; }
netfilter-persistent save >/dev/null 2>&1 || true

# Configuración inicial + arranque. Si wg-quick@wg0 no levanta aquí
# (kernel sin módulo y wireguard-go sin arrancar, o interfaz wg0 en
# uso), el error es visible: no se oculta con `|| true`.
/usr/local/bin/wg-rebuild || { echo "ERROR: no se pudo generar /etc/wireguard/wg0.conf." >&2; exit 1; }
systemctl enable wg-quick@wg0.service || { echo "ERROR: no se pudo habilitar wg-quick@wg0." >&2; exit 1; }
systemctl start wg-quick@wg0.service || { echo "ERROR: no se pudo iniciar WireGuard (revisa el backend en /etc/wireguard/backend.txt)." >&2; exit 1; }

# Expiración diaria de peers (mismo patrón que 55-expiry-crons.sh:
# expiración = ÚLTIMO campo; bloqueo, tmp y reinstalación atómica).
# Borra además las claves y el .conf guardado del peer, y reconstruye.
cat <<'EOF_WG_EXP' > /usr/local/bin/wireguard-exp
#!/bin/bash
set -o pipefail
umask 077
now=$(date +%Y-%m-%d)
PEERS_DB="/etc/wireguard/peers.txt"
[ -f "$PEERS_DB" ] || exit 0
exec 9>/run/lock/wireguard-config.lock
flock -w 30 9 || { logger -t wireguard-exp "Timed out waiting for the WireGuard config lock"; exit 1; }
work_dir=$(mktemp -d /tmp/wireguard-exp.XXXXXX) || exit 1
trap 'rm -rf "$work_dir"' EXIT
mapfile -t expired_users < <(awk -v d="$now" '$NF < d {print $1}' "$PEERS_DB")
[ "${#expired_users[@]}" -gt 0 ] || exit 0
awk -v d="$now" '$NF >= d' "$PEERS_DB" > "$work_dir/peers.txt" || exit 1
install -m 600 "$work_dir/peers.txt" "$PEERS_DB" || exit 1
for _wg_user in "${expired_users[@]}"; do
  rm -f "/etc/wireguard/keys/${_wg_user}.keys" "/etc/wireguard/clients/${_wg_user}.conf" 2>/dev/null || true
done
unset _wg_user
/usr/local/bin/wg-rebuild || { logger -t wireguard-exp "wg-rebuild failed after expiry cleanup"; exit 1; }
EOF_WG_EXP
chmod +x /usr/local/bin/wireguard-exp
echo "5 0 * * * root /usr/local/bin/wireguard-exp >/dev/null 2>&1" > /etc/cron.d/wireguard-expiry
