validar_key_hextunnel() {
    local keyuser prefijo resto keyraw ip_port valuekey miip resp tmpfile
    local intentos=0 max_intentos=5
    miip="$(wget -qO- --timeout=5 https://ipv4.icanhazip.com)"
    [[ -z "$miip" ]] && miip="$(hostname -I | awk '{print $1}')"

    while true; do
        ((intentos++))
        [[ $intentos -gt $max_intentos ]] && {
            echo "Demasiados intentos fallidos. Instalación cancelada."
            exit 1
        }

        echo ""
        echo "============================================================"
        figlet HEX AUTO SCRIPT -c | lolcat
        echo "============================================================"
        read -r -p " KEY: " keyuser
        echo "============================================================"

        if [[ -z "$keyuser" ]]; then
            echo "No ingresaste ninguna key."
        else
            prefijo="${keyuser%%/*}"
            resto="${keyuser#*/}"

            if [[ "$prefijo" != "HexGen" || "$resto" == "$keyuser" || -z "$resto" ]]; then
                echo "Key con formato inválido."
            else
                keyraw="$(ofus "$resto")"
                ip_port="$(echo "$keyraw" | cut -d'/' -f1)" 
                valuekey="$(echo "$keyraw" | cut -d'/' -f2)"
                tmpfile="$(mktemp)"

                echo "Verificando key..."

                wget -q --timeout=10 --tries=1 -O "$tmpfile" \
                    "http://${ip_port}/${valuekey}/HexGen/${miip}"
                resp="$(tr -d '\r\n' < "$tmpfile" 2>/dev/null)"
                rm -f "$tmpfile"

                case "$resp" in
                    "HexGen")
                        echo "Key válida, continuando..."
                        sleep 4
                        break
                        ;;
                    "KEY INVALIDA!")
                        echo "Key expirada o inválida."
                        ;;
                    "KEY DE GENERADOR!"|"KEY DE HEXGEN!")
                        echo "Esta key no corresponde a este tipo de instalación."
                        ;;
                    *)
                        echo "No se pudo contactar al servidor de validación."
                        ;;
                esac
            fi
        fi

        read -r -p "¿Deseas intentar de nuevo? [s/n]: " reintentar
        [[ "$reintentar" != "s" && "$reintentar" != "S" ]] && {
            echo "Instalación cancelada."
            exit 1
        }
    done
}

validar_key_hextunnel
clear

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
        echo "ERROR: El dominio $DOMAIN no apunta a la IP $SERVER_IP."
        echo "       Crea un registro A en tu DNS y vuelve a ejecutar el script."
        exit 1
    fi
    echo "Dominio verificado. Solicitando certificado Let's Encrypt..."
    systemctl stop xray 2>/dev/null || true
    systemctl stop nginx 2>/dev/null || true
    if ! certbot certonly --standalone --non-interactive --agree-tos --email "admin@$DOMAIN" -d "$DOMAIN" >> "$LOG_FILE" 2>&1; then
        echo "ERROR: No se pudo emitir el certificado Let's Encrypt para $DOMAIN."
        exit 1
    fi
    CERT_PATH="/etc/letsencrypt/live/$DOMAIN/fullchain.pem"
    KEY_PATH="/etc/letsencrypt/live/$DOMAIN/privkey.pem"
    echo "letsencrypt" > /etc/xray/cert_type
fi

if [ "$USE_LETSENCRYPT" = false ]; then
    echo "Generando certificado autofirmado para la IP $DOMAIN..."
if [[ ! -s /etc/xray/xray.key || ! -s /etc/xray/xray.crt ]]; then
    openssl req -x509 -nodes -days 3650 -newkey rsa:2048 \
      -keyout /etc/xray/xray.key \
      -out /etc/xray/xray.crt \
      -subj "/CN=${DOMAIN}/O=HexTunnel/C=US" >> "$LOG_FILE" 2>&1
    echo "selfsigned" > /etc/xray/cert_type
else
    cp "$CERT_PATH" /etc/xray/xray.crt
    cp "$KEY_PATH" /etc/xray/xray.key
fi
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

read -p "Ingresa el Nameserver de SlowDNS (o presiona enter para el predeterminado): " -e -i "ns-miami.hexapps.app" Nameserver

SlowDNS_Internal_Port='5301'
read -p "¿Deseas instalar SlipStream (túnel DNS adicional)? [y/N]: " -e -i "N" _install_slipstream
if [[ "$_install_slipstream" =~ ^[Yy]$ ]]; then
    InstallSlipstream="y"
    read -p "Ingresa el dominio/nameserver para SlipStream (o presiona enter para el predeterminado): " -e -i "ns2-miami.hexapps.app" SlipstreamDomain
    while [ "$SlipstreamDomain" = "$Nameserver" ]; do
        echo -e "\n\e[1;31m✘ El dominio de Slipstream no puede ser igual al Nameserver de SlowDNS.\e[0m"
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
# No published default: generate a random per-VPS obfs/password so a fresh
# install never ships the well-known "HexTunnel" credential. The operator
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
HEXTUNNEL_SECRETS_FILE="${HEXTUNNEL_SECRETS_FILE:-/etc/hextunnel/secrets.env}"
if [[ ! -f "$HEXTUNNEL_SECRETS_FILE" && -n "${BASH_SOURCE[0]:-}" ]]; then
  _hextunnel_source_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" 2>/dev/null && pwd -P || true)"
  if [[ -n "$_hextunnel_source_dir" && -f "$_hextunnel_source_dir/config/secrets.env" ]]; then
    HEXTUNNEL_SECRETS_FILE="$_hextunnel_source_dir/config/secrets.env"
  fi
fi
if [[ -f "$HEXTUNNEL_SECRETS_FILE" ]]; then
  # shellcheck disable=SC1090
  source "$HEXTUNNEL_SECRETS_FILE"
fi
My_Chat_ID="${HEXTUNNEL_TELEGRAM_CHAT_ID:-}"
My_Bot_Key="${HEXTUNNEL_TELEGRAM_BOT_TOKEN:-}"
unset _hextunnel_source_dir

# INF-C4: persist the Telegram credentials for the health checker in a
# root-only secrets file (never embedded in the checker script itself).
# Only written when the operator supplied both values and no secrets file
# exists yet, so an existing file (e.g. managed by the modern framework)
# is never clobbered.
if [[ -n "$My_Chat_ID" && -n "$My_Bot_Key" && ! -f /etc/hextunnel/secrets.env ]]; then
  install -d -m 700 /etc/hextunnel
  install -m 600 /dev/null /etc/hextunnel/secrets.env
  {
    printf 'HEXTUNNEL_TELEGRAM_CHAT_ID=%q\n' "$My_Chat_ID"
    printf 'HEXTUNNEL_TELEGRAM_BOT_TOKEN=%q\n' "$My_Bot_Key"
  } > /etc/hextunnel/secrets.env
fi
