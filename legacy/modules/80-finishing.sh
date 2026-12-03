# CERT SYNC: definición única de la propagación del certificado.
# /etc/xray/xray.crt|key es la fuente; stunnel, Hysteria v1, TUIC y
# OpenConnect usan COPIAS, y Hysteria 2 / NaïveProxy leen el original
# pero solo al arrancar. Antes el hook de renovación copiaba el
# certificado nuevo solo para Xray/stunnel: el resto seguía con el
# certificado viejo hasta caducar (90 días con Let's Encrypt).
# Uso: nexora-tunnel-cert-sync [DIR_LIVE_LETSENCRYPT]
#   Con DIR, instala antes fullchain.pem/privkey.pem de ese directorio
#   como /etc/xray/xray.crt|key. Sin DIR, solo propaga y reinicia.
mkdir -p /usr/local/libexec
cat <<'EOF_CERT_SYNC' > /usr/local/libexec/nexora-tunnel-cert-sync
#!/bin/bash
set -o pipefail
umask 077
SRC_CRT=/etc/xray/xray.crt
SRC_KEY=/etc/xray/xray.key
log() { logger -t nexora-tunnel-cert-sync "$*" 2>/dev/null || true; printf '%s\n' "$*" >&2; }

live_dir="${1:-}"
if [[ -n "$live_dir" ]]; then
  if [[ ! -s "$live_dir/fullchain.pem" || ! -s "$live_dir/privkey.pem" ]]; then
    log "No se encontró fullchain.pem/privkey.pem en $live_dir; no se cambia nada."
    exit 1
  fi
  tmp_dir="$(mktemp -d /tmp/nexora-tunnel-cert-sync.XXXXXX)" || exit 1
  trap 'rm -rf "$tmp_dir"' EXIT
  install -m 644 "$live_dir/fullchain.pem" "$tmp_dir/xray.crt" || exit 1
  install -m 600 "$live_dir/privkey.pem" "$tmp_dir/xray.key" || exit 1
  # El par debe corresponder antes de reemplazar el que está en uso.
  crt_pub="$(openssl x509 -in "$tmp_dir/xray.crt" -noout -pubkey 2>/dev/null | sha256sum)"
  key_pub="$(openssl pkey -in "$tmp_dir/xray.key" -pubout 2>/dev/null | sha256sum)"
  if [[ -z "$crt_pub" || "$crt_pub" != "$key_pub" ]]; then
    log "El certificado y la clave de $live_dir no corresponden; no se cambia nada."
    exit 1
  fi
  install -m 644 "$tmp_dir/xray.crt" "$SRC_CRT" || exit 1
  install -m 600 "$tmp_dir/xray.key" "$SRC_KEY" || exit 1
fi

[[ -s "$SRC_CRT" && -s "$SRC_KEY" ]] || { log "Falta $SRC_CRT o $SRC_KEY."; exit 1; }
chmod 644 "$SRC_CRT"; chmod 600 "$SRC_KEY"

rc=0
if [[ -d /etc/stunnel ]]; then
  cat "$SRC_KEY" "$SRC_CRT" > /etc/stunnel/stunnel.pem.tmp \
    && chmod 600 /etc/stunnel/stunnel.pem.tmp \
    && mv -f /etc/stunnel/stunnel.pem.tmp /etc/stunnel/stunnel.pem \
    || { log "No se pudo actualizar /etc/stunnel/stunnel.pem."; rc=1; }
fi
# Copias por servicio: solo si el servicio está instalado (su directorio existe).
copy_pair() { # copy_pair <dir> <crt> <key>
  [[ -d "$1" ]] || return 0
  install -m 644 "$SRC_CRT" "$1/$2" && install -m 600 "$SRC_KEY" "$1/$3" \
    || { log "No se pudo copiar el certificado a $1."; return 1; }
}
copy_pair /etc/hysteria1 hysteria.crt hysteria.key || rc=1
copy_pair /etc/tuic tuic.crt tuic.key || rc=1
copy_pair /etc/ocserv server.crt server.key || rc=1

# Reinicia solo los servicios activos que usan el certificado.
for svc in xray stunnel4 hysteria-server hysteria2-server tuic-server ocserv naiveproxy; do
  systemctl is-active --quiet "$svc" 2>/dev/null || continue
  systemctl restart "$svc" 2>/dev/null || { log "No se pudo reiniciar $svc tras actualizar el certificado."; rc=1; }
done
exit "$rc"
EOF_CERT_SYNC
chmod 700 /usr/local/libexec/nexora-tunnel-cert-sync

# LET'S ENCRYPT RENEWAL HOOK (solo si se usó Let's Encrypt)
if [ "$USE_LETSENCRYPT" = true ]; then
    mkdir -p /etc/letsencrypt/renewal-hooks/deploy
    cat <<'EOF_RENEW' > /etc/letsencrypt/renewal-hooks/deploy/nexora-tunnel.sh
#!/bin/bash
# certbot define RENEWED_LINEAGE (directorio live/ del certificado renovado).
lineage="${RENEWED_LINEAGE:-}"
if [[ -z "$lineage" ]]; then
  for domain in $RENEWED_DOMAINS; do lineage="/etc/letsencrypt/live/$domain"; break; done
fi
[[ -n "$lineage" ]] || exit 0
# nexora-tunnel-cert-sync propaga el certificado a TODOS los servicios que
# lo usan (stunnel, Hysteria, TUIC, OpenConnect, NaïveProxy), no solo Xray.
if [[ -x /usr/local/libexec/nexora-tunnel-cert-sync ]]; then
  exec /usr/local/libexec/nexora-tunnel-cert-sync "$lineage"
fi
# Respaldo para cajas instaladas antes de existir el ayudante.
set -e
cp "$lineage/fullchain.pem" /etc/xray/xray.crt
cp "$lineage/privkey.pem" /etc/xray/xray.key
cat "$lineage/privkey.pem" "$lineage/fullchain.pem" > /etc/stunnel/stunnel.pem
chmod 600 /etc/stunnel/stunnel.pem /etc/xray/xray.key
chmod 644 /etc/xray/xray.crt
systemctl restart xray stunnel4
EOF_RENEW
    chmod +x /etc/letsencrypt/renewal-hooks/deploy/nexora-tunnel.sh
    echo "0 3 * * * root certbot renew --quiet --deploy-hook /etc/letsencrypt/renewal-hooks/deploy/nexora-tunnel.sh" > /etc/cron.d/certbot-renew
fi

# INF-L9: enmascarar los secretos del log de instalación antes de terminar.
mask_install_log

# Finishing
chown -R www-data:www-data /home/vps/public_html
clear
figlet NEXORA TUNNEL -c | lolcat
echo "Desarrollado @Gh0stDeveloper"
if [[ -n "${PASSWORD:-}" ]]; then
  printf '%s\n' "  Contrasena Hysteria / ZiVPN / UDP (guardala, solo se muestra una vez): ${PASSWORD}"
fi
if [[ -n "${OBFS:-}" ]]; then
  printf '%s\n' "  Obfuscation (obfs): ${OBFS}"
fi
echo "       ¡Instalación Completa! El sistema necesita reiniciarse para aplicar todos los cambios! "
history -c; rm /root/full.sh 2>/dev/null || true
if [[ "$NEXORA_TUNNEL_NO_REBOOT" == "1" ]]; then
  echo "Reinicio automático omitido (--no-reboot / NEXORA_TUNNEL_NO_REBOOT=1)."
else
  echo "           ¡El servidor se reiniciará en 10 segundos! "
  sleep 10
  reboot
fi
