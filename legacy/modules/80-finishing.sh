# LET'S ENCRYPT RENEWAL HOOK (solo si se usó Let's Encrypt)
if [ "$USE_LETSENCRYPT" = true ]; then
    mkdir -p /etc/letsencrypt/renewal-hooks/deploy
    cat <<'EOF_RENEW' > /etc/letsencrypt/renewal-hooks/deploy/nexora-tunnel.sh
#!/bin/bash
set -e
for domain in $RENEWED_DOMAINS; do
    cp /etc/letsencrypt/live/$domain/fullchain.pem /etc/xray/xray.crt
    cp /etc/letsencrypt/live/$domain/privkey.pem /etc/xray/xray.key
    cat /etc/letsencrypt/live/$domain/privkey.pem /etc/letsencrypt/live/$domain/fullchain.pem > /etc/stunnel/stunnel.pem
    chmod 600 /etc/stunnel/stunnel.pem /etc/xray/xray.key
    chmod 644 /etc/xray/xray.crt
    systemctl restart xray stunnel4
    break
done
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
