# === NAÏVEPROXY (Caddy + forwardproxy con padding Naïve) — TCP 8445 ===
# El servidor NO es el binario cliente `naive`: es Caddy compilado con
# el fork de forwardproxy de klzgrad (con la capa de padding de Naïve),
# distribuido precompilado en github.com/klzgrad/forwardproxy
# (release v2.11.7-naive2, un solo artefacto
# caddy-forwardproxy-naive.tar.xz). NO necesita compilarse en amd64.
# En ARM64 no hay artefacto precompilado verificado: se omite con
# advertencia y se deja la alternativa documentada (compilar con xcaddy:
# xcaddy build --with github.com/caddyserver/forwardproxy@caddy2=github.com/klzgrad/forwardproxy@naive).
# Sin checksum publicado por el autor: se verifica ejecutando
# `caddy version` y `caddy validate` tras la instalación.
# TLS con el certificado del servidor (/etc/xray/xray.crt|key, el mismo
# que Hysteria): sin ACME y sin tocar el 443 (Xray) ni el 8443.
# Autenticación usuario/contraseña (basic_auth); quien no se autentica
# ve la web señuelo de /var/www/naiveproxy (probe_resistance).
# Clientes: apps clase NekoBox/v2rayNG y el cliente `naive`.
NAIVE_PORT="8445"
CADDY_NAIVE_VER="v2.11.7-naive2"
case "$(uname -m)" in
  x86_64|amd64) NAIVE_ASSET="caddy-forwardproxy-naive.tar.xz" ;;
  *) NAIVE_ASSET="" ;;
esac

if [[ -z "$NAIVE_ASSET" ]]; then
  echo "ADVERTENCIA: NaïveProxy no tiene binario precompilado verificado para $(uname -m); se omite su instalación."
  echo "             Alternativa: compilar Caddy con xcaddy (ver docs/PROTOCOLS.md, sección NaïveProxy)."
else
  command -v xz >/dev/null 2>&1 || apt-get install -y xz-utils >> "$LOG_FILE" 2>&1 || { echo "ERROR: no se pudo instalar xz-utils (necesario para NaïveProxy)."; exit 1; }
  NAIVE_RELEASE_URL="https://github.com/klzgrad/forwardproxy/releases/download/${CADDY_NAIVE_VER}"
  naive_tmp=$(mktemp -d /tmp/naiveproxy-install.XXXXXX) || exit 1
  if ! curl -fL --retry 3 -o "$naive_tmp/$NAIVE_ASSET" "$NAIVE_RELEASE_URL/$NAIVE_ASSET"; then
    rm -rf "$naive_tmp"
    echo "NaïveProxy (Caddy forwardproxy) download failed."
    exit 1
  fi
  if ! tar -xJf "$naive_tmp/$NAIVE_ASSET" -C "$naive_tmp" 2>/dev/null; then
    rm -rf "$naive_tmp"
    echo "NaïveProxy (Caddy forwardproxy) extraction failed."
    exit 1
  fi
  naive_bin=$(find "$naive_tmp" -name caddy -type f 2>/dev/null | head -n 1)
  if [[ -z "$naive_bin" ]]; then
    rm -rf "$naive_tmp"
    echo "NaïveProxy (Caddy forwardproxy) binary not found in the release archive."
    exit 1
  fi
  install -m 755 "$naive_bin" /usr/local/bin/caddy-naive
  rm -rf "$naive_tmp"
  /usr/local/bin/caddy-naive version >/dev/null 2>&1 || { echo "ERROR: el binario caddy-naive no ejecuta." >&2; exit 1; }

  mkdir -p /etc/naiveproxy /var/lib/caddy-naive /var/www/naiveproxy
  # Credenciales iniciales: usuario `naive`, contraseña aleatoria.
  # Formato canónico de 3 campos como el resto de protocolos:
  # usuario contraseña expiración.
  if [[ -s /etc/naiveproxy/users.txt ]]; then
    NAIVE_USER="$(awk 'NR==1{print $1}' /etc/naiveproxy/users.txt)"
    NAIVE_PASS="$(awk 'NR==1{print $2}' /etc/naiveproxy/users.txt)"
  else
    NAIVE_USER="naive"
    if command -v openssl >/dev/null 2>&1; then
      NAIVE_PASS="$(openssl rand -hex 16)"
    else
      NAIVE_PASS="nv-$RANDOM$RANDOM$RANDOM"
    fi
    printf '%s %s %s\n' "$NAIVE_USER" "$NAIVE_PASS" "$(date -d '+365 days' +%Y-%m-%d)" > /etc/naiveproxy/users.txt
    # Dominio señuelo de probe_resistance: quien pida el proxy sin la
    # contraseña correcta ve la web señuelo; el valor es aleatorio.
    printf 'probe-%s.invalid\n' "$(openssl rand -hex 8 2>/dev/null || echo "$RANDOM$RANDOM")" > /etc/naiveproxy/probe.txt
  fi
  chmod 600 /etc/naiveproxy/users.txt
  if [[ ! -s /etc/naiveproxy/probe.txt ]]; then
    printf 'probe-%s.invalid\n' "$(openssl rand -hex 8 2>/dev/null || echo "$RANDOM$RANDOM")" > /etc/naiveproxy/probe.txt
  fi
  chmod 600 /etc/naiveproxy/probe.txt
  NAIVE_PROBE="$(cat /etc/naiveproxy/probe.txt)"
  cat > /etc/naiveproxy/Caddyfile <<EOF_NAIVE_CADDYFILE
{
	admin off
	auto_https off
}
:${NAIVE_PORT} {
	tls /etc/xray/xray.crt /etc/xray/xray.key
	route {
		forward_proxy {
			basic_auth ${NAIVE_USER} ${NAIVE_PASS}
			hide_ip
			hide_via
			probe_resistance ${NAIVE_PROBE}
		}
		file_server {
			root /var/www/naiveproxy
		}
	}
}
EOF_NAIVE_CADDYFILE
  chmod 600 /etc/naiveproxy/Caddyfile
  unset NAIVE_USER NAIVE_PASS NAIVE_PROBE
  cat > /var/www/naiveproxy/index.html <<'EOF_NAIVE_INDEX'
<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8"><title>Welcome</title></head>
<body><h1>It works!</h1></body></html>
EOF_NAIVE_INDEX

  cat > /etc/systemd/system/naiveproxy.service <<'EOF_NAIVE_SERVICE'
[Unit]
Description=NaïveProxy server (Caddy + forwardproxy)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=root
Environment=XDG_DATA_HOME=/var/lib/caddy-naive
Environment=XDG_CONFIG_HOME=/etc/naiveproxy
ExecStart=/usr/local/bin/caddy-naive run --config /etc/naiveproxy/Caddyfile --adapter caddyfile
Restart=on-failure
RestartSec=2s
LimitNOFILE=1048576
NoNewPrivileges=true
PrivateTmp=true
ProtectHome=true
ProtectSystem=full
ReadWritePaths=/etc/naiveproxy /var/lib/caddy-naive /var/log/caddy

[Install]
WantedBy=multi-user.target
EOF_NAIVE_SERVICE

  /usr/local/bin/caddy-naive validate --config /etc/naiveproxy/Caddyfile --adapter caddyfile >/dev/null 2>&1 || { echo "ERROR: el Caddyfile de NaïveProxy no valida." >&2; exit 1; }
  iptables -C INPUT -p tcp --dport "$NAIVE_PORT" -j ACCEPT 2>/dev/null || iptables -I INPUT -p tcp --dport "$NAIVE_PORT" -j ACCEPT
  netfilter-persistent save >/dev/null 2>&1 || true
  systemctl daemon-reload
  systemctl enable naiveproxy.service
  if ! systemctl restart naiveproxy.service; then
    journalctl -u naiveproxy -n 50 --no-pager
    echo "NaïveProxy failed to start."
    exit 1
  fi
  echo "NaïveProxy instalado en el puerto TCP $NAIVE_PORT."
  echo "Servidor: ${DOMAIN}:${NAIVE_PORT}"
  echo "Usuario NaïveProxy (visible): $(awk 'NR==1{print $1}' /etc/naiveproxy/users.txt)"
  echo "Contraseña NaïveProxy (visible): $(awk 'NR==1{print $2}' /etc/naiveproxy/users.txt)"
  echo "URL de proxy (cliente naive): https://$(awk 'NR==1{print $1":"$2}' /etc/naiveproxy/users.txt)@${DOMAIN}:${NAIVE_PORT}"
  echo "Si el certificado es autofirmado, el cliente debe permitir certificados no confiables."
fi
