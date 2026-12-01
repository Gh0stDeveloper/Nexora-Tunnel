# USER EXPIRY CRONJOB FOR XRAY
cat <<'EOF_EXP' > /usr/local/bin/exp-check
#!/bin/bash
set -o pipefail
umask 077
now=$(date +%Y-%m-%d)
CONFIG="/etc/xray/config.json"
[ -s "$CONFIG" ] || exit 0

exec 9>/run/lock/xray-config.lock
flock -w 30 9 || { logger -t xray-exp "Timed out waiting for the Xray config lock"; exit 1; }

work_dir=$(mktemp -d /tmp/xray-exp.XXXXXX) || exit 1
trap 'rm -rf "$work_dir"' EXIT

mapfile -t expired_users < <(
  for proto in vless vmess trojan; do
    db="/etc/xray/${proto}.txt"
    [ -f "$db" ] && awk -v d="$now" '$3 < d {print $1}' "$db"
  done | sort -u
)
[ "${#expired_users[@]}" -gt 0 ] || exit 0

expired_json=$(printf '%s\n' "${expired_users[@]}" | jq -R . | jq -s .) || exit 1
jq --argjson expired "$expired_json" '
  (.inbounds[] | select(((.settings.clients? // null) | type) == "array") | .settings.clients) |=
    map(. as $client | select(($expired | index($client.email)) == null)) |
  (.inbounds[] | select(((.settings.users? // null) | type) == "array") | .settings.users) |=
    map(. as $user | select(($expired | index($user.email)) == null))
' "$CONFIG" > "$work_dir/config.json" || exit 1

if ! /usr/local/bin/xray run -test -config "$work_dir/config.json" >/dev/null 2>&1; then
  logger -t xray-exp "Refusing expiry update: generated Xray config failed validation"
  exit 1
fi

cp -p "$CONFIG" "$work_dir/config.backup" || exit 1
install -m 600 "$work_dir/config.json" "$CONFIG" || exit 1
if ! systemctl restart xray; then
  install -m 600 "$work_dir/config.backup" "$CONFIG"
  systemctl restart xray || true
  logger -t xray-exp "Expiry update rolled back because Xray failed to restart"
  exit 1
fi

for proto in vless vmess trojan; do
  db="/etc/xray/${proto}.txt"
  [ -f "$db" ] || continue
  awk -v d="$now" '$3 >= d {print}' "$db" > "$work_dir/${proto}.txt" || exit 1
  install -m 600 "$work_dir/${proto}.txt" "$db" || exit 1
done
EOF_EXP
chmod +x /usr/local/bin/exp-check
echo "0 0 * * * root /usr/local/bin/exp-check >/dev/null 2>&1" > /etc/cron.d/xray-expiry

# XRAY LIMIT CHECKER (ACC-H7, solo detección, sin acciones destructivas).
# Xray no permite expulsar la sesión de un usuario ni recargar la
# configuración sin reiniciar (ver nota ACC-L4 junto a add_xray en el
# menú): el exceso solo se registra en syslog y se marca en el monitor.
# Acción manual: Gestión Xray → Eliminar Cuenta (del_xray).
cat <<'EOF_XRAY_LIMIT' > /usr/local/bin/xray-limit-check
#!/bin/bash
# Verificador de límites Xray: lee /etc/hextunnel/xray-limits.tsv
# (usuario<TAB>máximo) y cuenta las conexiones vistas en los últimos
# 15 min en /var/log/xray/access.log con EL MISMO programa awk que el
# monitor (marca XRAY-COUNT-AWK). Solo registra en syslog; nunca elimina
# ni suspende cuentas.
set -o pipefail
umask 077
DB="/etc/hextunnel/xray-limits.tsv"
LOG="/var/log/xray/access.log"
[ -s "$DB" ] || exit 0
[ -f "$LOG" ] || exit 0
exec 9>/run/lock/hextunnel-xray-limit.lock 2>/dev/null || exit 0
flock -n 9 || exit 0
# XRAY-COUNT-AWK-BEGIN
XRAY_COUNT_AWK='
  $1 >= cutoff && /accepted/ {
    email=""
    for (i=NF; i>=1; i--) { if ($i ~ /^\[.*\]$/) { email=$i; break } }
    if (email != "") { gsub(/[\[\]]/, "", email); count[email]++ }
  }
  END { for (e in count) print e "\t" count[e] }
'
# XRAY-COUNT-AWK-END
cutoff=$(date -d '15 minutes ago' '+%Y-%m-%dT%H:%M:%S' 2>/dev/null || date '+%Y-%m-%dT%H:%M:%S')
work=$(mktemp /tmp/xray-limit.XXXXXX) || exit 1
trap 'rm -f "$work"' EXIT
tail -n 20000 "$LOG" 2>/dev/null | awk -v cutoff="$cutoff" "$XRAY_COUNT_AWK" > "$work" || exit 1
while IFS=$'\t ' read -r user max _; do
  [ -n "$user" ] || continue
  case "$user" in \#*) continue;; esac
  [[ "$max" =~ ^[0-9]+$ ]] || continue
  [ "$max" -gt 0 ] || continue
  seen=$(awk -F'\t' -v u="$user" '$1==u{print $2; exit}' "$work")
  seen=${seen:-0}
  if [ "$seen" -gt "$max" ]; then
    logger -t xray-limit "usuario $user: $seen conexiones vistas en 15 min, límite $max (solo detección; revocar manualmente con del_xray)"
  fi
done < "$DB"
EOF_XRAY_LIMIT
chmod 755 /usr/local/bin/xray-limit-check
echo "* * * * * root /bin/bash /usr/local/bin/xray-limit-check >/dev/null 2>&1" > /etc/cron.d/xray-limit-checker

# USER EXPIRY CRONJOB FOR HYSTERIA
cat <<'EOF_HYST_EXP' > /usr/local/bin/hysteria-exp
#!/bin/bash
set -o pipefail
umask 077
now=$(date +%Y-%m-%d)
USER_DB="/etc/hysteria1/users.txt"
CONFIG="/etc/hysteria1/config.json"
[ -f "$USER_DB" ] || exit 0

exec 9>/run/lock/hysteria-config.lock
flock -w 30 9 || { logger -t hysteria-exp "Timed out waiting for the Hysteria config lock"; exit 1; }

work_dir=$(mktemp -d /tmp/hysteria-exp.XXXXXX) || exit 1
trap 'rm -rf "$work_dir"' EXIT

# Expiry is the LAST field: works for the legacy 2-field (user expiry) and
# the canonical 3-field (user secret expiry) formats.
mapfile -t expired_users < <(awk -v d="$now" '$NF < d {print $1}' "$USER_DB")
[ "${#expired_users[@]}" -gt 0 ] || exit 0

if [ -s "$CONFIG" ]; then
  expired_json=$(printf '%s\n' "${expired_users[@]}" | jq -R . | jq -s .) || exit 1
  jq --argjson expired "$expired_json" '
    (.inbounds[0].users | select(type == "array")) |= map(select(($expired | index(.auth_str)) == null))
  ' "$CONFIG" > "$work_dir/config.json" || exit 1
  jq -e . "$work_dir/config.json" >/dev/null || exit 1
  cp -p "$CONFIG" "$work_dir/config.backup" || exit 1
  install -m 600 "$work_dir/config.json" "$CONFIG" || exit 1
fi

awk -v d="$now" '$NF >= d' "$USER_DB" > "$work_dir/users.txt" || exit 1
install -m 600 "$work_dir/users.txt" "$USER_DB" || exit 1

if [ -s "$CONFIG" ]; then
  systemctl restart hysteria-server || {
    [ -f "$work_dir/config.backup" ] && install -m 600 "$work_dir/config.backup" "$CONFIG"
    systemctl restart hysteria-server || true
    logger -t hysteria-exp "Expiry update rolled back because Hysteria failed to restart"
    exit 1
  }
fi
EOF_HYST_EXP

chmod +x /usr/local/bin/hysteria-exp
echo "0 0 * * * root /usr/local/bin/hysteria-exp >/dev/null 2>&1" > /etc/cron.d/hysteria-expiry

# USER EXPIRY CRONJOB FOR HYSTERIA 2
cat <<'EOF_HYST2_EXP' > /usr/local/bin/hysteria2-exp
#!/bin/bash
set -o pipefail
umask 077
now=$(date +%Y-%m-%d)
user_db="/etc/hysteria2/users.txt"
[ -f "$user_db" ] || exit 0
exec 9>/run/lock/hysteria2-config.lock
flock -w 30 9 || { logger -t hysteria2-exp "Timed out waiting for the Hysteria2 config lock"; exit 1; }
tmp_db=$(mktemp "${user_db}.XXXXXX") || exit 1
# Expiry is the LAST field (3-field user secret expiry).
awk -v d="$now" '$NF >= d' "$user_db" > "$tmp_db" || { rm -f "$tmp_db"; exit 1; }
install -m 600 "$tmp_db" "$user_db" || { rm -f "$tmp_db"; exit 1; }
rm -f "$tmp_db"
EOF_HYST2_EXP
chmod 755 /usr/local/bin/hysteria2-exp
echo "5 0 * * * root /usr/local/bin/hysteria2-exp >/dev/null 2>&1" > /etc/cron.d/hysteria2-expiry

# USER EXPIRY CRONJOB FOR ZIVPN
cat <<'EOF_ZIVPN_EXP' > /usr/local/bin/zivpn-exp
#!/bin/bash
set -o pipefail
umask 077
now=$(date +%Y-%m-%d)
ZIVPN_USER_DB="/etc/zivpn/users.txt"
ZIVPN_CONFIG="/etc/zivpn/config.json"
[ -f "$ZIVPN_USER_DB" ] || exit 0

exec 9>/run/lock/zivpn-config.lock
flock -w 30 9 || { logger -t zivpn-exp "Timed out waiting for the ZiVPN config lock"; exit 1; }

work_dir=$(mktemp -d /tmp/zivpn-exp.XXXXXX) || exit 1
trap 'rm -rf "$work_dir"' EXIT

# Expiry is the LAST field: works for the legacy 2-field (user expiry) and
# the canonical 3-field (user secret expiry) formats.
mapfile -t expired_users < <(awk -v d="$now" '$NF < d {print $1}' "$ZIVPN_USER_DB")
[ "${#expired_users[@]}" -gt 0 ] || exit 0

if [ -s "$ZIVPN_CONFIG" ]; then
  expired_json=$(printf '%s\n' "${expired_users[@]}" | jq -R . | jq -s .) || exit 1
  jq --argjson expired "$expired_json" '
    (.auth.config | select(type == "array")) |= map(select(($expired | index(.)) == null))
  ' "$ZIVPN_CONFIG" > "$work_dir/config.json" || exit 1
  jq -e . "$work_dir/config.json" >/dev/null || exit 1
  cp -p "$ZIVPN_CONFIG" "$work_dir/config.backup" || exit 1
  install -m 600 "$work_dir/config.json" "$ZIVPN_CONFIG" || exit 1
fi

awk -v d="$now" '$NF >= d' "$ZIVPN_USER_DB" > "$work_dir/users.txt" || exit 1
install -m 600 "$work_dir/users.txt" "$ZIVPN_USER_DB" || exit 1

if [ -s "$ZIVPN_CONFIG" ]; then
  systemctl restart zivpn.service || {
    [ -f "$work_dir/config.backup" ] && install -m 600 "$work_dir/config.backup" "$ZIVPN_CONFIG"
    systemctl restart zivpn.service || true
    logger -t zivpn-exp "Expiry update rolled back because ZiVPN failed to restart"
    exit 1
  }
fi
EOF_ZIVPN_EXP
chmod +x /usr/local/bin/zivpn-exp
echo "0 0 * * * root /usr/local/bin/zivpn-exp >/dev/null 2>&1" > /etc/cron.d/zivpn-expiry

