# === MTPROTO (proxy de Telegram, mtg v2) — TCP 8444 ===
# Un solo secreto compartido para todo el servidor: MTProto NO tiene
# cuentas por usuario. El menú muestra el enlace tg:// + el secreto y
# permite regenerarlo; regenerar invalida el enlace anterior.
# Secreto fake-TLS (empieza por `ee`): mtg v2 solo acepta secretos `ee`.
# El dominio del secreto es el dominio del servidor ($DOMAIN): el SNI
# del handshake es ese dominio. Sin TLS real en el 8444 y sin
# domain-fronting: el modo simple (`mtg simple-run`) no sirve una web
# de portada; el fronting con web real ([domain-fronting] del modo
# config) es una opción futura, no instalada aquí.
# Puerto 443 NO se usa: es de Xray. Puerto 8444 TCP, fijo.
MTPROTO_PORT="8444"
MTG_VER="v2.3.0"
case "$(uname -m)" in
  x86_64|amd64) MTG_ASSET="mtg-2.3.0-linux-amd64.tar.gz" ;;
  aarch64|arm64) MTG_ASSET="mtg-2.3.0-linux-arm64.tar.gz" ;;
  i386|i486|i586|i686) MTG_ASSET="mtg-2.3.0-linux-386.tar.gz" ;;
  armv7l|armv7*) MTG_ASSET="mtg-2.3.0-linux-armv7.tar.gz" ;;
  armv6l|armv6*) MTG_ASSET="mtg-2.3.0-linux-armv6.tar.gz" ;;
  *) echo "Arquitectura no soportada para MTProto (mtg): $(uname -m)"; exit 1 ;;
esac

MTG_RELEASE_URL="https://github.com/9seconds/mtg/releases/download/${MTG_VER}"
mtg_tmp=$(mktemp -d /tmp/mtproto-install.XXXXXX) || exit 1
if ! curl -fL --retry 3 -o "$mtg_tmp/$MTG_ASSET" "$MTG_RELEASE_URL/$MTG_ASSET" ||
   ! curl -fL --retry 3 -o "$mtg_tmp/mtg-2.3.0-checksums.txt" "$MTG_RELEASE_URL/mtg-2.3.0-checksums.txt"; then
  rm -rf "$mtg_tmp"
  echo "MTProto (mtg) download failed."
  exit 1
fi
mtg_expected=$(awk -v asset="$MTG_ASSET" '$2 == asset {print tolower($1); exit}' "$mtg_tmp/mtg-2.3.0-checksums.txt")
mtg_actual=$(sha256sum "$mtg_tmp/$MTG_ASSET" | awk '{print tolower($1)}')
if [ -z "$mtg_expected" ] || [ "$mtg_actual" != "$mtg_expected" ]; then
  rm -rf "$mtg_tmp"
  echo "MTProto (mtg) SHA-256 verification failed."
  exit 1
fi
if ! tar -xzf "$mtg_tmp/$MTG_ASSET" -C "$mtg_tmp" 2>/dev/null; then
  rm -rf "$mtg_tmp"
  echo "MTProto (mtg) extraction failed."
  exit 1
fi
mtg_bin=$(find "$mtg_tmp" -name mtg -type f 2>/dev/null | head -n 1)
if [[ -z "$mtg_bin" ]]; then
  rm -rf "$mtg_tmp"
  echo "MTProto (mtg) binary not found in the release archive."
  exit 1
fi
install -m 755 "$mtg_bin" /usr/local/bin/mtg
rm -rf "$mtg_tmp"
/usr/local/bin/mtg --version >/dev/null 2>&1 || { echo "ERROR: el binario mtg no ejecuta." >&2; exit 1; }

mkdir -p /etc/mtproto
# El secreto es la única credencial: 32 hex + dominio en fake-TLS.
# Se genera con el propio mtg para que el formato sea siempre válido.
if [[ -s /etc/mtproto/secret.txt ]]; then
  MTPROTO_SECRET="$(cat /etc/mtproto/secret.txt)"
else
  MTPROTO_SECRET="$(/usr/local/bin/mtg generate-secret --hex "$DOMAIN" 2>/dev/null)" || { echo "ERROR: no se pudo generar el secreto MTProto." >&2; exit 1; }
  [[ -n "$MTPROTO_SECRET" ]] || { echo "ERROR: mtg devolvió un secreto vacío." >&2; exit 1; }
  printf '%s\n' "$MTPROTO_SECRET" > /etc/mtproto/secret.txt
fi
chmod 600 /etc/mtproto/secret.txt
unset MTPROTO_SECRET

mkdir -p /usr/local/libexec
cat <<'EOF_MTPROTO_START' > /usr/local/libexec/mtproto-start
#!/bin/bash
secret="$(cat /etc/mtproto/secret.txt 2>/dev/null)"
[[ -n "$secret" ]] || exit 1
exec /usr/local/bin/mtg simple-run 0.0.0.0:8444 "$secret"
EOF_MTPROTO_START
chmod 700 /usr/local/libexec/mtproto-start

cat > /etc/systemd/system/mtproto.service <<'EOF_MTPROTO_SERVICE'
[Unit]
Description=MTProto proxy (mtg) — Telegram
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=root
ExecStart=/usr/local/libexec/mtproto-start
Restart=on-failure
RestartSec=2s
LimitNOFILE=1048576
NoNewPrivileges=true
PrivateTmp=true
ProtectHome=true
ProtectSystem=full
ReadWritePaths=/etc/mtproto

[Install]
WantedBy=multi-user.target
EOF_MTPROTO_SERVICE

iptables -C INPUT -p tcp --dport "$MTPROTO_PORT" -j ACCEPT 2>/dev/null || iptables -I INPUT -p tcp --dport "$MTPROTO_PORT" -j ACCEPT
netfilter-persistent save >/dev/null 2>&1 || true
systemctl daemon-reload
systemctl enable mtproto.service
if ! systemctl restart mtproto.service; then
  journalctl -u mtproto -n 50 --no-pager
  echo "MTProto failed to start."
  exit 1
fi
echo "MTProto instalado en el puerto TCP $MTPROTO_PORT."
echo "Enlace: tg://proxy?server=${DOMAIN}&port=${MTPROTO_PORT}&secret=$(cat /etc/mtproto/secret.txt)"
echo "Secreto MTProto (visible, es la única credencial): $(cat /etc/mtproto/secret.txt)"
echo "MTProto no tiene cuentas por usuario: quien tenga el enlace puede usar el proxy."
