# === TUIC (sing-box; comparte binario con Hysteria v1) ===
# TUIC escucha en UDP 443 (el TCP 443 es de Xray: TCP y UDP son espacios
# distintos y no chocan; sing-box TUIC es UDP puro por diseño QUIC).
# El binario sing-box 1.12.22 ya lo instala el módulo 63-hysteria.sh:
# este módulo SOLO exige que exista y falla cerrado si falta. NO se
# duplica la descarga: el saneador (scripts/prepare-legacy-runtime.sh)
# exige exactamente UNA ocurrencia de la URL del .deb de sing-box en
# todo el instalador, y las líneas `dpkg -i /tmp/sing-box.deb`,
# `apt-mark hold sing-box` y `rm -f /tmp/sing-box.deb` las reescribe el
# saneador (ver tests/unit/legacy-module-anchors.tsv: 66-tuic.sh no
# tiene anclas ni reescrituras registradas).
# Convivencia con Hysteria v1: TUIC usa SU PROPIA configuración
# (/etc/tuic/config.json) y SU PROPIO servicio systemd (tuic-server) con
# el mismo binario /usr/bin/sing-box. NO se fusiona con
# /etc/hysteria1/config.json porque (1) el cron hysteria-exp reescribe
# `.inbounds[0].users` de Hysteria y acoplaría la expiración de TUIC a
# la de Hysteria v1, (2) reiniciar un protocolo reiniciaría el otro y
# (3) el patrón del repo es un servicio por protocolo (hysteria-server,
# hysteria2-server, zivpn). Dos procesos sing-box con configs distintas
# conviven sin problema (puertos distintos: Hysteria v1 en $HYST_PORT,
# TUIC en UDP $TUIC_PORT).
# Certificado: se reutiliza el de Xray (/etc/xray/xray.crt + key, como
# hace 63-hysteria.sh). Copias, no enlaces: un enlace propagaría cambios
# de permisos. Si el certificado es autofirmado (/etc/xray/cert_type =
# selfsigned), el cliente debe usar allow_insecure=1 (el menú lo añade
# al enlace solo en ese caso).
TUIC_PORT="${TUIC_PORT:-443}"

if ! command -v sing-box >/dev/null 2>&1; then
  echo "ERROR: sing-box no está instalado; lo instala el módulo 63-hysteria.sh antes que este módulo." >&2
  exit 1
fi

mkdir -p /etc/tuic
# Reutiliza el certificado de Xray (como Hysteria v1 en 63-hysteria.sh).
install -m 0644 /etc/xray/xray.crt /etc/tuic/tuic.crt
install -m 0600 /etc/xray/xray.key /etc/tuic/tuic.key

# Cuenta inicial: usuario `default`, UUID nuevo, contraseña del
# instalador ($PASSWORD, la misma contraseña UDP de los prompts, ya
# mostrada una vez en el resumen de instalación) y 365 días.
TUIC_INITIAL_UUID="$(cat /proc/sys/kernel/random/uuid)"
TUIC_INITIAL_PASS="${PASSWORD:-}"
if [[ -z "$TUIC_INITIAL_PASS" ]]; then
  TUIC_INITIAL_PASS="$(openssl rand -hex 16 2>/dev/null || head -c 18 /dev/urandom | od -An -tx1 | tr -d ' \n')"
fi
# Base de usuarios TUIC: 4 campos (usuario uuid contraseña expiración),
# modo 600. El campo 2 (UUID) y el 3 (contraseña) son los que sing-box
# exige por cuenta; la expiración es el ÚLTIMO campo, como en el resto
# de protocolos (el cron de expiración usa $NF).
printf 'default %s %s %s\n' "$TUIC_INITIAL_UUID" "$TUIC_INITIAL_PASS" "$(date -d '+365 days' +%Y-%m-%d)" > /etc/tuic/users.txt
chmod 600 /etc/tuic/users.txt

# Sincronizador único de configuración: regenera /etc/tuic/config.json
# desde /etc/tuic/users.txt y valida con `sing-box check` antes de
# instalar. Lo usan el menú (add_tuic/del_tuic) y el cron de expiración
# (tuic-exp): una sola definición, sin duplicar el jq.
cat <<'EOF_TUIC_SYNC' > /usr/local/libexec/tuic-sync-config
#!/bin/bash
# tuic-sync-config — regenera /etc/tuic/config.json desde
# /etc/tuic/users.txt (usuario uuid contraseña expiración, un usuario
# por línea). Valida con `sing-box check` antes de instalar; si la
# validación falla no toca la configuración activa.
set -o pipefail
umask 077
TUIC_SYNC_USER_DB="/etc/tuic/users.txt"
TUIC_SYNC_CONFIG="/etc/tuic/config.json"
TUIC_SYNC_PORT="${TUIC_PORT:-443}"
TUIC_SYNC_DOMAIN="$(cat /etc/nexora-tunnel/deekayvpn/domain.txt 2>/dev/null || true)"
[ -f "$TUIC_SYNC_USER_DB" ] || { echo "tuic-sync-config: no existe $TUIC_SYNC_USER_DB" >&2; exit 1; }
TUIC_SYNC_TMP="$(mktemp "${TUIC_SYNC_CONFIG}.XXXXXX.json")" || exit 1
jq -Rn --argjson port "$TUIC_SYNC_PORT" --arg domain "$TUIC_SYNC_DOMAIN" '
{
  log: {level: "fatal"},
  inbounds: [{
    type: "tuic",
    tag: "tuic-inbound",
    listen: "::",
    listen_port: $port,
    users: [inputs | split(" ") | select(length == 4) | {name: .[0], uuid: .[1], password: .[2]}],
    congestion_control: "bbr",
    zero_rtt_handshake: false,
    tls: (
      {enabled: true, alpn: ["h3"], certificate_path: "/etc/tuic/tuic.crt", key_path: "/etc/tuic/tuic.key"}
      + (if $domain != "" then {server_name: $domain} else {} end)
    )
  }],
  outbounds: [{type: "direct", tag: "direct"}]
}' "$TUIC_SYNC_USER_DB" > "$TUIC_SYNC_TMP" || { rm -f "$TUIC_SYNC_TMP"; exit 1; }
sing-box check -c "$TUIC_SYNC_TMP" >/dev/null 2>&1 || { echo "tuic-sync-config: la configuración generada no pasa sing-box check" >&2; rm -f "$TUIC_SYNC_TMP"; exit 1; }
cp -p "$TUIC_SYNC_CONFIG" "$TUIC_SYNC_CONFIG.backup" 2>/dev/null || true
install -m 600 "$TUIC_SYNC_TMP" "$TUIC_SYNC_CONFIG" || { rm -f "$TUIC_SYNC_TMP"; exit 1; }
rm -f "$TUIC_SYNC_TMP"
EOF_TUIC_SYNC
chmod 700 /usr/local/libexec/tuic-sync-config

/usr/local/libexec/tuic-sync-config || { echo "ERROR: no se pudo generar la configuración inicial de TUIC." >&2; exit 1; }
chmod 600 /etc/tuic/config.json /etc/tuic/tuic.key
chmod 644 /etc/tuic/tuic.crt

cat > /etc/systemd/system/tuic-server.service <<EOF
[Unit]
Description=Sing-Box TUIC Server
After=network.target
[Service]
User=root
ExecStart=/usr/bin/sing-box run -c /etc/tuic/config.json
Restart=on-failure
LimitNOFILE=1048576
[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable tuic-server.service || { echo "ERROR: no se pudo habilitar TUIC." >&2; exit 1; }
systemctl start tuic-server.service || { echo "ERROR: no se pudo iniciar TUIC." >&2; exit 1; }
systemctl is-active --quiet tuic-server.service || { echo "ERROR: el servicio TUIC no quedó activo." >&2; exit 1; }
# El puerto TUIC es UDP 443; el TCP 443 sigue siendo de Xray. Si nada
# escucha en UDP 443, solo se avisa (el servicio ya quedó activo arriba).
ss -ulnH 2>/dev/null | awk '$4 ~ /:443$/ {found=1} END {exit !found}' \
  || echo "ADVERTENCIA: no se ve escucha en UDP 443 tras iniciar TUIC; revisa 'systemctl status tuic-server'." >&2

# Firewall: UDP 443 idempotente (mismo patrón que 64-hysteria2.sh). La
# lista de 40-base.sh (_nexora_tunnel_fw_udp_ports) también debe llevar
# "$TUIC_PORT" para que el DROP por defecto no lo tire en instalaciones
# limpias; esta regla cubre además las cajas ya instaladas.
iptables -C INPUT -p udp --dport "$TUIC_PORT" -j ACCEPT 2>/dev/null || iptables -I INPUT -p udp --dport "$TUIC_PORT" -j ACCEPT
netfilter-persistent save >/dev/null 2>&1 || true

# USER EXPIRY CRONJOB FOR TUIC (mismo patrón que hysteria2-exp en
# 55-expiry-crons.sh, pero con reinicio + rollback como hysteria-exp:
# la expiración aquí SÍ cambia la configuración, porque sing-box TUIC
# no tiene autenticación por comando externo como Hysteria 2). Vive en
# este módulo en vez de en 55-expiry-crons.sh para que 66-tuic.sh sea
# autocontenido: el coordinador puede moverlo a 55 si prefiere
# centralizar todos los crons de expiración.
cat <<'EOF_TUIC_EXP' > /usr/local/bin/tuic-exp
#!/bin/bash
set -o pipefail
umask 077
now=$(date +%Y-%m-%d)
USER_DB="/etc/tuic/users.txt"
CONFIG="/etc/tuic/config.json"
[ -f "$USER_DB" ] || exit 0

exec 9>/run/lock/tuic-config.lock
flock -w 30 9 || { logger -t tuic-exp "Timed out waiting for the TUIC config lock"; exit 1; }

work_dir=$(mktemp -d /tmp/tuic-exp.XXXXXX) || exit 1
trap 'rm -rf "$work_dir"' EXIT

# Expiry is the LAST field (4-field: user uuid password expiry).
mapfile -t expired_users < <(awk -v d="$now" '$NF < d {print $1}' "$USER_DB")
[ "${#expired_users[@]}" -gt 0 ] || exit 0

cp -p "$USER_DB" "$work_dir/users.txt.backup" || exit 1
[ -f "$CONFIG" ] && cp -p "$CONFIG" "$work_dir/config.json.backup"

awk -v d="$now" '$NF >= d' "$USER_DB" > "$work_dir/users.txt" || exit 1
install -m 600 "$work_dir/users.txt" "$USER_DB" || exit 1

if ! /usr/local/libexec/tuic-sync-config; then
  install -m 600 "$work_dir/users.txt.backup" "$USER_DB"
  [ -f "$work_dir/config.json.backup" ] && install -m 600 "$work_dir/config.json.backup" "$CONFIG"
  logger -t tuic-exp "Expiry update rolled back: tuic-sync-config failed"
  exit 1
fi

if ! systemctl restart tuic-server; then
  install -m 600 "$work_dir/users.txt.backup" "$USER_DB"
  [ -f "$work_dir/config.json.backup" ] && install -m 600 "$work_dir/config.json.backup" "$CONFIG"
  /usr/local/libexec/tuic-sync-config >/dev/null 2>&1 || true
  systemctl restart tuic-server || true
  logger -t tuic-exp "Expiry update rolled back because TUIC failed to restart"
  exit 1
fi
EOF_TUIC_EXP
chmod +x /usr/local/bin/tuic-exp
echo "10 0 * * * root /usr/local/bin/tuic-exp >/dev/null 2>&1" > /etc/cron.d/tuic-expiry

echo "TUIC instalado (UDP $TUIC_PORT, sing-box; cuenta inicial 'default', expira en 365 días)."
echo "  Enlace: tuic://<uuid>:<contraseña>@${DOMAIN}:${TUIC_PORT}?sni=${DOMAIN}&alpn=h3&congestion_control=bbr#default-TUIC"
