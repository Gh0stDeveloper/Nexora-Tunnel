# === BROOK (servidor TCP+UDP) — TCP 9999 ===
# Binario directo precompilado desde github.com/txthinking/brook
# (release v20270101: brook_linux_amd64 / brook_linux_arm64 / ...).
# Sin checksum publicado por el autor: se verifica con
# `brook --version` tras la instalación.
# El servidor Brook tiene UNA sola contraseña compartida: NO admite
# varias cuentas en un puerto. El menú aplica ese modelo con honestidad:
# una sola cuenta en /etc/brook/users.txt (formato canónico usuario
# contraseña expiración); crear con una cuenta ya existente se rechaza
# y hay que regenerar o eliminar primero. Varias cuentas requerirían un
# servidor por puerto; es una opción futura, no instalada aquí.
# El servidor escucha TCP y UDP en el mismo puerto; el firewall abre
# TCP 9999 (el UDP 9999 es opcional, solo para el relay UDP completo).
# Enlace canónico generado por el propio binario (`brook link`).
BROOK_PORT="9999"
BROOK_VER="v20270101"
case "$(uname -m)" in
  x86_64|amd64) BROOK_ASSET="brook_linux_amd64" ;;
  aarch64|arm64) BROOK_ASSET="brook_linux_arm64" ;;
  armv7l|armv7*) BROOK_ASSET="brook_linux_arm7" ;;
  armv6l|armv6*) BROOK_ASSET="brook_linux_arm6" ;;
  i386|i486|i586|i686) BROOK_ASSET="brook_linux_386" ;;
  *) echo "Arquitectura no soportada para Brook: $(uname -m)"; exit 1 ;;
esac

BROOK_RELEASE_URL="https://github.com/txthinking/brook/releases/download/${BROOK_VER}"
brook_tmp=$(mktemp -d /tmp/brook-install.XXXXXX) || exit 1
if ! curl -fL --retry 3 -o "$brook_tmp/brook" "$BROOK_RELEASE_URL/$BROOK_ASSET"; then
  rm -rf "$brook_tmp"
  echo "Brook download failed."
  exit 1
fi
install -m 755 "$brook_tmp/brook" /usr/local/bin/brook
rm -rf "$brook_tmp"
/usr/local/bin/brook --version >/dev/null 2>&1 || { echo "ERROR: el binario brook no ejecuta." >&2; exit 1; }

mkdir -p /etc/brook
if [[ ! -s /etc/brook/users.txt ]]; then
  if command -v openssl >/dev/null 2>&1; then
    BROOK_PASS="$(openssl rand -hex 16)"
  else
    BROOK_PASS="bk-$RANDOM$RANDOM$RANDOM"
  fi
  printf '%s %s %s\n' "default" "$BROOK_PASS" "$(date -d '+365 days' +%Y-%m-%d)" > /etc/brook/users.txt
  unset BROOK_PASS
fi
chmod 600 /etc/brook/users.txt

mkdir -p /usr/local/libexec
cat <<'EOF_BROOK_START' > /usr/local/libexec/brook-start
#!/bin/bash
pass="$(awk 'NR==1{print $2}' /etc/brook/users.txt 2>/dev/null)"
[[ -n "$pass" ]] || exit 1
exec /usr/local/bin/brook server --listen :9999 --password "$pass"
EOF_BROOK_START
chmod 700 /usr/local/libexec/brook-start

cat > /etc/systemd/system/brook-server.service <<'EOF_BROOK_SERVICE'
[Unit]
Description=Brook server
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=root
ExecStart=/usr/local/libexec/brook-start
Restart=on-failure
RestartSec=2s
LimitNOFILE=1048576
NoNewPrivileges=true
PrivateTmp=true
ProtectHome=true
ProtectSystem=full
ReadWritePaths=/etc/brook

[Install]
WantedBy=multi-user.target
EOF_BROOK_SERVICE

iptables -C INPUT -p tcp --dport "$BROOK_PORT" -j ACCEPT 2>/dev/null || iptables -I INPUT -p tcp --dport "$BROOK_PORT" -j ACCEPT
netfilter-persistent save >/dev/null 2>&1 || true
systemctl daemon-reload
systemctl enable brook-server.service
if ! systemctl restart brook-server.service; then
  journalctl -u brook-server -n 50 --no-pager
  echo "Brook failed to start."
  exit 1
fi
# Expiración automática (misma definición que install_brook del menú;
# tests/unit/test-niche-expiry.sh exige que sean idénticas).
cat <<'EOF_BROOK_EXP' > /usr/local/bin/brook-exp
#!/bin/bash
# brook-exp — poda diaria de la cuenta Brook expirada.
# Brook tiene una sola contraseña compartida; si la cuenta expira, se
# elimina y el servicio se detiene y deshabilita hasta crear otra.
set -o pipefail
umask 077
now=$(date +%Y-%m-%d)
USER_DB="/etc/brook/users.txt"
[ -s "$USER_DB" ] || exit 0
exec 9>/run/lock/brook-config.lock
flock -w 30 9 || { logger -t brook-exp "Timed out waiting for the Brook config lock"; exit 1; }
work_dir=$(mktemp -d /tmp/brook-exp.XXXXXX) || exit 1
trap 'rm -rf "$work_dir"' EXIT
awk -v d="$now" 'NF && $NF < d {found = 1} END {exit !found}' "$USER_DB" || exit 0
awk -v d="$now" 'NF && $NF >= d' "$USER_DB" > "$work_dir/users.txt" || exit 1
install -m 600 "$work_dir/users.txt" "$USER_DB" || exit 1
if [ -s "$USER_DB" ]; then
  systemctl restart brook-server.service || { logger -t brook-exp "Brook failed to restart after expiry cleanup"; exit 1; }
else
  systemctl disable --now brook-server.service >/dev/null 2>&1 || systemctl stop brook-server.service >/dev/null 2>&1 || true
  logger -t brook-exp "The Brook account expired; service stopped and disabled until a new account is added"
fi
EOF_BROOK_EXP
chmod 755 /usr/local/bin/brook-exp
echo "20 0 * * * root /usr/local/bin/brook-exp >/dev/null 2>&1" > /etc/cron.d/brook-expiry
echo "Brook instalado en el puerto TCP $BROOK_PORT."
echo "Servidor: ${DOMAIN}:${BROOK_PORT}"
echo "Usuario Brook (visible): $(awk 'NR==1{print $1}' /etc/brook/users.txt)"
echo "Contraseña Brook (visible): $(awk 'NR==1{print $2}' /etc/brook/users.txt)"
/usr/local/bin/brook link --server "${DOMAIN}:${BROOK_PORT}" --password "$(awk 'NR==1{print $2}' /etc/brook/users.txt)" --name 'NexoraTunnel-Brook' 2>/dev/null || true
echo "Brook usa una sola contraseña compartida: no hay cuentas por usuario en un puerto."
