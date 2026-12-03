read -p "Ingresa tu Dominio/Subdominio para Xray (o presiona enter para usar la IP): " -e -i "$(curl -4 -s --max-time 2 https://ipv4.icanhazip.com || hostname -I | awk '{print $1}')" DOMAIN
export DOMAIN
echo "Por Favor Espere...."

apt-get update -y >> "$LOG_FILE" 2>&1

command -v dig >> "$LOG_FILE" 2>&1 || apt-get install -y dnsutils >> "$LOG_FILE" 2>&1
command -v certbot >> "$LOG_FILE" 2>&1 || apt-get install -y certbot >> "$LOG_FILE" 2>&1

mkdir -p /etc/xray
if [[ "$DOMAIN" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    USE_LETSENCRYPT=false
    echo "Se usará un certificado autofirmado para la IP $DOMAIN."
    echo "Los clientes deberán activar 'allowInsecure' para el TLS en el puerto 443."
else
    USE_LETSENCRYPT=true
    echo "Verificando que el dominio $DOMAIN resuelva a la IP del servidor..."
    SERVER_IP=$(curl -4 -s --max-time 2 https://ipv4.icanhazip.com || hostname -I | awk '{print $1}')
    DOMAIN_IP=$(dig +short "$DOMAIN" @8.8.8.8 | tail -1)
    if [ "$DOMAIN_IP" != "$SERVER_IP" ]; then
        # Dominio detrás de un proxy/CDN (por ejemplo Cloudflare): resuelve
        # a otra IP y Let's Encrypt no puede verificarlo. No se falla: se
        # omite Let's Encrypt y se sigue con certificado autofirmado.
        echo "ADVERTENCIA: el dominio $DOMAIN resuelve a ${DOMAIN_IP:-sin respuesta}, no a la IP del servidor $SERVER_IP."
        echo "             Parece estar detrás de un proxy/CDN (por ejemplo Cloudflare)."
        echo "             Let's Encrypt no puede verificarlo y se omite."
        echo "             Se usará un certificado autofirmado para $DOMAIN; los clientes"
        echo "             deberán activar 'allowInsecure' para el TLS en el puerto 443."
        USE_LETSENCRYPT=false
    else
        echo "Dominio verificado. Solicitando certificado Let's Encrypt..."
        systemctl stop xray 2>/dev/null || true
        systemctl stop nginx 2>/dev/null || true
        # Let's Encrypt ya no envía avisos de caducidad por correo y la
        # renovación es automática: no hace falta un correo real. Si se
        # quiere uno (recuperación de cuenta ACME), NEXORA_TUNNEL_ACME_EMAIL.
        if [ -n "${NEXORA_TUNNEL_ACME_EMAIL:-}" ]; then
            _nexora_tunnel_acme_args=(--email "$NEXORA_TUNNEL_ACME_EMAIL")
        else
            _nexora_tunnel_acme_args=(--register-unsafely-without-email)
        fi
        if certbot certonly --standalone --non-interactive --agree-tos "${_nexora_tunnel_acme_args[@]}" -d "$DOMAIN" >> "$LOG_FILE" 2>&1; then
            CERT_PATH="/etc/letsencrypt/live/$DOMAIN/fullchain.pem"
            KEY_PATH="/etc/letsencrypt/live/$DOMAIN/privkey.pem"
        else
            # Igual que con un dominio detrás de CDN: no se aborta la
            # instalación; se sigue con un certificado autofirmado y el
            # operador puede reintentar Let's Encrypt desde el menú
            # (Configuración Avanzada > Cambiar dominio).
            echo "ADVERTENCIA: no se pudo emitir el certificado Let's Encrypt para $DOMAIN (detalle en $LOG_FILE)."
            echo "             Se usará un certificado autofirmado; los clientes deberán activar 'allowInsecure'."
            USE_LETSENCRYPT=false
        fi
    fi
fi

# Instala el certificado en /etc/xray/xray.crt|key, la ÚNICA fuente que
# leen Xray, stunnel, Hysteria, TUIC, OpenConnect y NaïveProxy.
# Antes, con Let's Encrypt, este paso no copiaba nada (la copia estaba
# dentro de la rama del autofirmado) y todos esos servicios arrancaban
# sin certificado; y al reinstalar con autofirmado se copiaba desde un
# $CERT_PATH vacío.
if [ "$USE_LETSENCRYPT" = true ]; then
    if [[ ! -s "$CERT_PATH" || ! -s "$KEY_PATH" ]]; then
        echo "ERROR: certbot terminó sin dejar el certificado en $CERT_PATH." >&2
        exit 1
    fi
    install -m 644 "$CERT_PATH" /etc/xray/xray.crt || { echo "ERROR: no se pudo instalar el certificado Let's Encrypt." >&2; exit 1; }
    install -m 600 "$KEY_PATH" /etc/xray/xray.key || { echo "ERROR: no se pudo instalar la clave Let's Encrypt." >&2; exit 1; }
    echo "letsencrypt" > /etc/xray/cert_type
else
    if [[ "$DOMAIN" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        _nexora_tunnel_san="IP:${DOMAIN}"
        _nexora_tunnel_check=(-checkip "$DOMAIN")
    else
        _nexora_tunnel_san="DNS:${DOMAIN}"
        _nexora_tunnel_check=(-checkhost "$DOMAIN")
    fi
    # Un autofirmado previo se reutiliza solo si es autofirmado (no una
    # copia vieja de Let's Encrypt) y cubre el dominio/IP actual; así una
    # reinstalación no cambia el certificado sin necesidad.
    _nexora_tunnel_cert_reuse=false
    if [[ -s /etc/xray/xray.key && -s /etc/xray/xray.crt ]] \
       && grep -qx 'selfsigned' /etc/xray/cert_type 2>/dev/null \
       && openssl x509 -in /etc/xray/xray.crt -noout "${_nexora_tunnel_check[@]}" 2>/dev/null | grep -q ' does match '; then
        _nexora_tunnel_cert_reuse=true
    fi
    if [ "$_nexora_tunnel_cert_reuse" = true ]; then
        echo "Se reutiliza el certificado autofirmado existente para $DOMAIN."
    else
        echo "Generando certificado autofirmado para $DOMAIN..."
        _nexora_tunnel_cert_tmp="$(mktemp -d /tmp/nexora-tunnel-cert.XXXXXX)" || exit 1
        if ! openssl req -x509 -nodes -days 3650 -newkey rsa:2048 \
          -keyout "$_nexora_tunnel_cert_tmp/xray.key" \
          -out "$_nexora_tunnel_cert_tmp/xray.crt" \
          -subj "/CN=${DOMAIN}/O=Nexora Tunnel/C=US" \
          -addext "subjectAltName=${_nexora_tunnel_san}" >> "$LOG_FILE" 2>&1; then
            rm -rf "$_nexora_tunnel_cert_tmp"
            echo "ERROR: no se pudo generar el certificado autofirmado." >&2
            exit 1
        fi
        install -m 600 "$_nexora_tunnel_cert_tmp/xray.key" /etc/xray/xray.key || exit 1
        install -m 644 "$_nexora_tunnel_cert_tmp/xray.crt" /etc/xray/xray.crt || exit 1
        rm -rf "$_nexora_tunnel_cert_tmp"
    fi
    echo "selfsigned" > /etc/xray/cert_type
    unset _nexora_tunnel_san _nexora_tunnel_check _nexora_tunnel_cert_reuse _nexora_tunnel_cert_tmp
fi
chmod 644 /etc/xray/xray.crt
chmod 600 /etc/xray/xray.key
mkdir -p /etc/stunnel
cat /etc/xray/xray.key /etc/xray/xray.crt > /etc/stunnel/stunnel.pem
chmod 600 /etc/stunnel/stunnel.pem
chown root:root /etc/stunnel/stunnel.pem

SSH_Port1='22'
SSH_Port2='299'

Stunnel_Port='127.0.0.1:4443'
Stunnel_Port_Num='4443' 

Squid_Port1='3128'
Squid_Port2='8000'

WsPorts=('10080' '25' '2082' '2086')  
WsPort='10080'  

MainPort='666' 

# Nameserver de SlowDNS: OBLIGATORIO y sin valor por defecto. Debe ser un
# subdominio del operador delegado (registro NS) a la IP de ESTE VPS; un
# valor fijo compartido no puede funcionar para varios servidores. Sin
# terminal se toma de NEXORA_TUNNEL_SLOWDNS_NS.
_nexora_tunnel_valid_fqdn() {
  [[ "$1" =~ ^([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,63}$ ]]
}
_nexora_tunnel_ns_error() { # imprime el motivo si $1 no sirve como nameserver
  if ! _nexora_tunnel_valid_fqdn "$1"; then
    echo "  ✘ Debe ser un dominio completo, por ejemplo ns.midominio.com."
  elif [ "${1,,}" = "${DOMAIN,,}" ]; then
    echo "  ✘ No puede ser el mismo dominio de Xray ($DOMAIN): ese nombre ya tiene un registro A."
  else
    return 1
  fi
}
Nameserver="${NEXORA_TUNNEL_SLOWDNS_NS:-}"
if [ -n "$Nameserver" ]; then
  if _nexora_tunnel_ns_error "$Nameserver"; then
    echo "ERROR: NEXORA_TUNNEL_SLOWDNS_NS no es un nameserver válido: $Nameserver" >&2
    exit 1
  fi
elif [ -t 0 ]; then
  echo
  echo "Nameserver de SlowDNS (obligatorio)."
  echo "  En el DNS de tu dominio crea:"
  echo "    A   ns-ip.midominio.com  ->  IP de este VPS"
  echo "    NS  ns.midominio.com     ->  ns-ip.midominio.com"
  echo "  y escribe aquí el nombre del registro NS (ej. ns.midominio.com)."
  while true; do
    read -r -p "Nameserver de SlowDNS: " Nameserver
    Nameserver="${Nameserver,,}"
    _nexora_tunnel_ns_error "$Nameserver" || break
  done
else
  echo "ERROR: falta el nameserver de SlowDNS. Define NEXORA_TUNNEL_SLOWDNS_NS o ejecuta el instalador en una terminal." >&2
  exit 1
fi
export Nameserver

SlowDNS_Internal_Port='5301'
read -p "¿Deseas instalar SlipStream (túnel DNS adicional)? [y/N]: " -e -i "N" _install_slipstream
if [[ "$_install_slipstream" =~ ^[Yy]$ ]]; then
    InstallSlipstream="y"
    read -p "Ingresa el dominio/nameserver para SlipStream (otro registro NS hacia este VPS): " -e -i "ss.$Nameserver" SlipstreamDomain
    while [ "$SlipstreamDomain" = "$Nameserver" ] || ! _nexora_tunnel_valid_fqdn "$SlipstreamDomain"; do
        echo -e "\n\e[1;31m✘ El dominio de Slipstream debe ser un dominio completo distinto del Nameserver de SlowDNS.\e[0m"
        echo -e "  dnsdist enruta por dominio; si son iguales, uno de los dos túneles queda sin tráfico."
        echo -e "  Usa un subdominio distinto (ej. ss.${Nameserver} en vez de ${Nameserver}).\n"
        read -p "Ingresa un dominio distinto para SlipStream: " -e -i "ss.$Nameserver" SlipstreamDomain
    done
else
    InstallSlipstream="n"
    SlipstreamDomain=""
    echo -e "  SlipStream omitido. Podrás instalarlo después desde el menú: Configuración Avanzada > Instalar SlipStream."
fi
SlipstreamPinnedCommit='bc772dd07d9a136dbd7553b0da575526de207847'
SlipstreamInstallDir='/opt/slipstream-rust'
Slipstream_Internal_Port='5300'
SlipstreamSocksPort='1080'
DnsdistConf='/etc/dnsdist/dnsdist.conf'

UDP_PORT=":36712"
HYST2_PORT="36713"
UDP_CUSTOM_PORT="36717"
ZIVPN_PORT="5667"
TUIC_PORT="443"
# No published default: generate a random per-VPS obfs/password so a fresh
# install never ships the well-known "NexoraTunnel" credential. The operator
# may override both at the prompts below; the chosen values are printed
# once in the install summary.
if command -v openssl >/dev/null 2>&1; then
  _default_obfs="hx-$(openssl rand -hex 8)"
  _default_password="$(openssl rand -hex 16)"
else
  _default_obfs="hx-$RANDOM$RANDOM"
  _default_password="pw-$RANDOM$RANDOM$RANDOM"
fi

if [ -t 0 ]; then
  read -e -p "Ingresa Hysteria/ZiVPN Obfuscation (obfs) [${_default_obfs}]: " -i "${_default_obfs}" _input_obfs
  OBFS="${_input_obfs:-${_default_obfs}}"
  read -e -p "Ingresa la contraseña predeterminada para UDP [${_default_password}]: " -i "${_default_password}" _input_pass
  PASSWORD="${_input_pass:-${_default_password}}"
else
  OBFS="${OBFS:-${_default_obfs}}"
  PASSWORD="${PASSWORD:-${_default_password}}"
fi

export OBFS PASSWORD

clear
sleep 1.5
Nginx_Port='85' 
Dns_1='1.1.1.1' 
Dns_2='1.0.0.1'

MyVPS_Time='Africa/Accra'

# Telegram notification credentials are loaded from environment variables or
# a local secrets file. config/secrets.env is intentionally ignored by Git.
NEXORA_TUNNEL_SECRETS_FILE="${NEXORA_TUNNEL_SECRETS_FILE:-/etc/nexora-tunnel/secrets.env}"
if [[ ! -f "$NEXORA_TUNNEL_SECRETS_FILE" && -n "${BASH_SOURCE[0]:-}" ]]; then
  _nexora_tunnel_source_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" 2>/dev/null && pwd -P || true)"
  if [[ -n "$_nexora_tunnel_source_dir" && -f "$_nexora_tunnel_source_dir/config/secrets.env" ]]; then
    NEXORA_TUNNEL_SECRETS_FILE="$_nexora_tunnel_source_dir/config/secrets.env"
  fi
fi
if [[ -f "$NEXORA_TUNNEL_SECRETS_FILE" ]]; then
  # shellcheck disable=SC1090
  source "$NEXORA_TUNNEL_SECRETS_FILE"
fi
My_Chat_ID="${NEXORA_TUNNEL_TELEGRAM_CHAT_ID:-}"
My_Bot_Key="${NEXORA_TUNNEL_TELEGRAM_BOT_TOKEN:-}"
unset _nexora_tunnel_source_dir

# INF-C4: persist the Telegram credentials for the health checker in a
# root-only secrets file (never embedded in the checker script itself).
# Only written when the operator supplied both values and no secrets file
# exists yet, so an existing file (e.g. managed by the modern framework)
# is never clobbered.
if [[ -n "$My_Chat_ID" && -n "$My_Bot_Key" && ! -f /etc/nexora-tunnel/secrets.env ]]; then
  install -d -m 700 /etc/nexora-tunnel
  install -m 600 /dev/null /etc/nexora-tunnel/secrets.env
  {
    printf 'NEXORA_TUNNEL_TELEGRAM_CHAT_ID=%q\n' "$My_Chat_ID"
    printf 'NEXORA_TUNNEL_TELEGRAM_BOT_TOKEN=%q\n' "$My_Bot_Key"
  } > /etc/nexora-tunnel/secrets.env
fi
