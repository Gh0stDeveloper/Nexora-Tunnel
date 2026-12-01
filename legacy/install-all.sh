#!/bin/bash
# GENERATED FILE: edit src/modules/*.sh and run python3 tools/build.py
# Runtime safety controls. These checks fail before the installer modifies the VPS.
HEXTUNNEL_NO_REBOOT="${HEXTUNNEL_NO_REBOOT:-0}"
for _hextunnel_arg in "$@"; do
  case "$_hextunnel_arg" in
    --no-reboot) HEXTUNNEL_NO_REBOOT=1 ;;
  esac
done
unset _hextunnel_arg

if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
  echo "ERROR: Hex Tunnel debe ejecutarse como root." >&2
  exit 1
fi
if [[ ! -r /etc/os-release ]]; then
  echo "ERROR: No se pudo leer /etc/os-release." >&2
  exit 1
fi
if ! command -v systemctl >/dev/null 2>&1; then
  echo "ERROR: Este instalador requiere systemd/systemctl." >&2
  exit 1
fi

_hextunnel_free_kb="$(df -Pk / 2>/dev/null | awk 'NR==2 {print $4}')"
if [[ "$_hextunnel_free_kb" =~ ^[0-9]+$ ]] && (( _hextunnel_free_kb < 1048576 )); then
  echo "ADVERTENCIA: hay menos de 1 GiB libre en la partición raíz." >&2
fi
unset _hextunnel_free_kb
#
# Copyright (c) 2026 Hex Applications. Todos los derechos reservados.
# Uso permitido según LICENSE. Prohibida la copia, modificación o
# redistribución de este script sin autorización previa y por escrito
# de Hex Applications.
#
set -o pipefail
clear

export DEBIAN_FRONTEND=noninteractive
source /etc/os-release
LOG_FILE="/var/log/hextunnel_install.log"
: > "$LOG_FILE" 2>/dev/null || true
# The install log can contain credentials and tokens; keep it root-only.
chmod 600 "$LOG_FILE" 2>/dev/null || true

# INF-L9: enmascarado del log de instalación. El log puede recoger secretos
# (contraseñas, tokens, UUIDs, claves) de la salida de los comandos del
# instalador; se enmascaran antes de que el instalador termine (llamada
# explícita antes de "# Finishing" y trampa EXIT para salidas por error).
# El log es un archivo, no una pantalla del menú: esto no oculta nada en
# el menú/panel (las contraseñas ahí siempre se muestran, regla de Pedro).
_hextunnel_mask_literal() {
  # _hextunnel_mask_literal <valor> — reemplaza TODAS las ocurrencias
  # literales de <valor> en stdin por [REDACTED] (sin regex, así que
  # valen caracteres especiales). Si no hay valor, pasa el texto tal cual.
  local _secret="$1"
  [[ -n "$_secret" ]] || { cat; return 0; }
  SECRET_VALUE="$_secret" awk '
    BEGIN { s = ENVIRON["SECRET_VALUE"] }
    {
      line = $0; out = ""
      while ((i = index(line, s)) > 0) {
        out = out substr(line, 1, i - 1) "[REDACTED]"
        line = substr(line, i + length(s))
      }
      print out line
    }
  '
}
_hextunnel_mask_chain() {
  # Aplica el enmascarado literal de cada variable secreta conocida del
  # instalador, en cadena, sobre stdin. Sin valores definidos, no cambia nada.
  local _tmp _next _v
  _tmp=$(mktemp /tmp/hextunnel-mask.XXXXXX) || { cat; return 0; }
  _next=$(mktemp /tmp/hextunnel-mask.XXXXXX) || { rm -f "$_tmp"; cat; return 0; }
  cat > "$_tmp"
  for _v in "${PASSWORD:-}" "${OBFS:-}" "${KEY:-}" "${MYID:-}" "${HYST2_INITIAL_TOKEN:-}" "${_default_password:-}" "${_default_obfs:-}"; do
    [[ -n "$_v" ]] || continue
    _hextunnel_mask_literal "$_v" < "$_tmp" > "$_next" || true
    mv "$_next" "$_tmp" 2>/dev/null || true
  done
  cat "$_tmp"
  rm -f "$_tmp" "$_next"
}
hextunnel_mask_stream() {
  # Lee stdin, enmascara secretos conocidos y escribe a stdout: bloques
  # de clave privada PEM, tokens de Telegram, UUIDs, pares clave=valor
  # (password/token/secret/auth) y Authorization, más los valores
  # literales de las variables secretas del instalador.
  awk '
    /-----BEGIN (RSA |EC |OPENSSH )?PRIVATE KEY-----/ {
      print "[PRIVATE_KEY_REDACTED]"
      _privkey=1
      next
    }
    _privkey && /-----END (RSA |EC |OPENSSH )?PRIVATE KEY-----/ {
      _privkey=0
      next
    }
    _privkey { next }
    { print }
  ' | sed -E \
    -e 's/[0-9]{8,12}:[A-Za-z0-9_-]{20,}/[TELEGRAM_TOKEN]/g' \
    -e 's/[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}/[UUID]/g' \
    -e 's/(password|passwd|token|secret|auth_str|obfs-password)(["=: ]+)[^[:space:],}]*/\1\2[REDACTED]/Ig' \
    -e 's/(Authorization:[[:space:]]*(Bearer|Basic)[[:space:]]+)[^[:space:]]+/\1[REDACTED]/Ig' \
  | _hextunnel_mask_chain
}
mask_install_log() {
  # Enmascara los secretos del log de instalación, in situ y atómicamente
  # (mktemp en el mismo directorio + mv). Idempotente; nunca falla el
  # instalador si el log no existe o no se puede escribir.
  [[ -s "${LOG_FILE:-}" ]] || return 0
  local _tmp
  _tmp=$(mktemp /var/log/hextunnel_install.log.mask.XXXXXX) || return 0
  if hextunnel_mask_stream < "$LOG_FILE" > "$_tmp" 2>/dev/null; then
    mv "$_tmp" "$LOG_FILE" 2>/dev/null || rm -f "$_tmp"
    chmod 600 "$LOG_FILE" 2>/dev/null || true
  else
    rm -f "$_tmp"
  fi
  return 0
}
trap mask_install_log EXIT

SUPPORT_LEVEL="unsupported"
case "$ID:$VERSION_ID" in
  ubuntu:20.04) SUPPORT_LEVEL="legacy" ;;
  ubuntu:22.04) SUPPORT_LEVEL="recommended" ;;
  ubuntu:24.04) SUPPORT_LEVEL="supported" ;;
  debian:11) SUPPORT_LEVEL="legacy" ;;
  debian:12) SUPPORT_LEVEL="supported" ;;
  *) SUPPORT_LEVEL="unsupported" ;;
esac

if [ "$SUPPORT_LEVEL" = "unsupported" ]; then
  echo "Este instalador solo soporta Ubuntu 20.04/22.04/24.04 y Debian 11/12."
  echo "Detectado: ${ID} ${VERSION_ID}"
  exit 1
fi

# Cosmetic banner tools, installed only after the OS gate passes.
apt-get install figlet -y >> "$LOG_FILE" 2>&1
apt install lolcat -y >> "$LOG_FILE" 2>&1

clear
echo "============================================================"
echo "              Instalador de Script SSH Hex Auto"
echo "        (AutoScript: SSH/Xray/Hysteria/ZiVPN/UDP Custom)"
echo "============================================================"
echo ""
echo "Sistemas Operativos Soportados:"
echo ""
echo "  ✔ Debian 12              (Recomendado)"
echo "  ✔ Debian 11              (Soporte Legado)"
echo "  ✔ Ubuntu 24.04           (Soportado)"
echo "  ✔ Ubuntu 22.04           (Recomendado)"
echo "  ✔ Ubuntu 20.04           (Soporte Legado)"
echo ""
echo "============================================================"
sleep 5

clear

ofus() {
    unset txtofus
    local str="$1" number=$(expr length "$1") c
    for ((i=1; i<=number; i++)); do
        c=$(echo "$str" | cut -b "$i")
        case "$c" in
            ".") c="*";; "*") c=".";;
            "1") c="@";; "@") c="1";;
            "2") c="?";; "?") c="2";;
            "4") c="%";; "%") c="4";;
            "-") c="K";; "K") c="-";;
        esac
        txtofus+="$c"
    done
    echo "$txtofus" | rev
}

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

function ip_address(){
  local IP="$( ip addr | egrep -o '[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}' | egrep -v "^192\.168|^172\.1[6-9]\.|^172\.2[0-9]\.|^172\.3[0-2]\.|^10\.|^127\.|^255\.|^0\." | head -n 1 )"
  [ -z "${IP}" ] && IP="$( wget -qO- -t1 -T2 https://ipv4.icanhazip.com )"
  [ -z "${IP}" ] && IP="$( wget -qO- -t1 -T2 https://ipinfo.io/ip )"
  [ ! -z "${IP}" ] && echo "${IP}" || echo
} 
IPADDR="$(ip_address)"

red='\e[1;31m'; green='\e[0;32m'; NC='\e[0m'

echo "  -> Actualizando el sistema (apt upgrade)..."
apt-get update -y && apt-get upgrade -y --with-new-pkgs

systemctl stop systemd-resolved 2>/dev/null
systemctl disable systemd-resolved 2>/dev/null

SSH_SERVICE="ssh"; STUNNEL_SERVICE="stunnel4"; SQUID_SERVICE="squid"; SSLH_SERVICE="sslh"; NGINX_SERVICE="nginx"; SFTP_SUBSYSTEM="internal-sftp"

mkdir -p /etc/stunnel /etc/nginx/conf.d /etc/deekayvpn /var/run/sslh /etc/xray
echo "$DOMAIN" > /etc/deekayvpn/domain.txt
echo "$SlipstreamDomain" > /etc/deekayvpn/slipstream_domain.txt
# INF-M15: persist the SlowDNS nameserver so the beta finalizer can find it
# even if the systemd unit is later replaced.
echo "$Nameserver" > /etc/deekayvpn/slowdns_ns.txt
chmod 600 /etc/deekayvpn/slowdns_ns.txt
ssh-keygen -A >/dev/null 2>&1 || true

command -v ss >/dev/null 2>&1 || apt-get install -y iproute2
command -v netfilter-persistent >/dev/null 2>&1 || apt-get install -y netfilter-persistent iptables-persistent
command -v jq >/dev/null 2>&1 || apt-get install -y jq
command -v curl >/dev/null 2>&1 || apt-get install -y curl

if ! systemctl list-unit-files | grep -q "^${STUNNEL_SERVICE}\.service"; then
  if systemctl list-unit-files | grep -q "^stunnel\.service"; then STUNNEL_SERVICE="stunnel"; fi
fi
if ! systemctl list-unit-files | grep -q "^${SQUID_SERVICE}\.service"; then
  if systemctl list-unit-files | grep -q "^squid3\.service"; then SQUID_SERVICE="squid3"; fi
fi

apt-get update -y

PACKAGE_LIST=(
  neofetch sslh dnsutils stunnel4 squid nano sudo wget unzip tar zip gzip
  iptables iptables-persistent netfilter-persistent bc cron dos2unix whois screen ruby
  apt-transport-https software-properties-common gnupg2 ca-certificates curl net-tools
  nginx haproxy certbot jq figlet git gcc make build-essential perl expect libdbi-perl vnstat socat
  libnet-ssleay-perl libauthen-pam-perl libio-pty-perl apt-show-versions openssh-server rsyslog lsof procps
  cmake pkg-config libssl-dev dante-server dnsdist
)

AVAILABLE_PACKAGES=()
UNAVAILABLE_PACKAGES=()
for pkg in "${PACKAGE_LIST[@]}"; do
  if apt-cache show "$pkg" >/dev/null 2>&1; then
    AVAILABLE_PACKAGES+=("$pkg")
  else
    UNAVAILABLE_PACKAGES+=("$pkg")
  fi
done

if [[ ${#UNAVAILABLE_PACKAGES[@]} -gt 0 ]]; then
  echo "⚠️  Paquetes no disponibles en este repo (no se instalaran): ${UNAVAILABLE_PACKAGES[*]}"
fi

SSH_CLIENT_IP="$(echo "${SSH_CONNECTION:-}" | awk '{print $1}')"
# INF-M3: record the pre-install IPv6 state so uninstall can restore it.
mkdir -p /etc/deekayvpn
{
  printf 'all=%s\n' "$(cat /proc/sys/net/ipv6/conf/all/disable_ipv6 2>/dev/null || echo 0)"
  printf 'default=%s\n' "$(cat /proc/sys/net/ipv6/conf/default/disable_ipv6 2>/dev/null || echo 0)"
} > /etc/deekayvpn/ipv6-state.env
chmod 600 /etc/deekayvpn/ipv6-state.env
if [[ "$SSH_CLIENT_IP" == *:* ]]; then
    echo "Tu sesion SSH actual usa IPv6 ($SSH_CLIENT_IP) - se omite deshabilitar IPv6 para no cortar la conexion."
else
    echo 1 > /proc/sys/net/ipv6/conf/all/disable_ipv6
    sysctl -w net.ipv6.conf.all.disable_ipv6=1 && sysctl -w net.ipv6.conf.default.disable_ipv6=1
fi
rm -f /etc/resolv.conf
printf 'nameserver %s\nnameserver %s\n' "$Dns_1" "$Dns_2" > /etc/resolv.conf
ln -fs /usr/share/zoneinfo/$MyVPS_Time /etc/localtime

cat > /root/.profile <<'EOF_PROFILE'
clear
echo "Script Por JotchuaDevz"
echo "Escribe 'menu' Para Ver Los Comandos"
EOF_PROFILE

echo iptables-persistent iptables-persistent/autosave_v4 boolean true | debconf-set-selections
echo iptables-persistent iptables-persistent/autosave_v6 boolean true | debconf-set-selections

echo "  -> Instalando paquetes necesarios (esto tarda unos minutos)..." >&3
DEBIAN_FRONTEND=noninteractive apt-get install -y "${AVAILABLE_PACKAGES[@]}"

# INF-H2: default-deny firewall. Accepts are added before the DROP policy so
# the current SSH session is never cut, and only if every accept succeeds.
# Ports come from this installer's own variables; the rules are added
# idempotently (iptables -C first) so re-runs do not duplicate them.
_hextunnel_fw_ok=1
_hextunnel_fw_add() { iptables -C "$@" 2>/dev/null || iptables -A "$@" || _hextunnel_fw_ok=0; }
_hextunnel_fw_tcp_ports=("$SSH_Port1" "$SSH_Port2" 443 "$Stunnel_Port_Num" "$Squid_Port1" "$Squid_Port2" "${WsPorts[@]}" "$MainPort" "$HYST2_PORT" "$Nginx_Port" 53 10000)
_hextunnel_fw_udp_ports=(36712 "$HYST2_PORT" "$UDP_CUSTOM_PORT" "$ZIVPN_PORT" 53)
_hextunnel_fw_add INPUT -i lo -j ACCEPT
_hextunnel_fw_add INPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
for _fw_port in "${_hextunnel_fw_tcp_ports[@]}"; do
  _hextunnel_fw_add INPUT -p tcp --dport "$_fw_port" -j ACCEPT
done
for _fw_port in "${_hextunnel_fw_udp_ports[@]}"; do
  _hextunnel_fw_add INPUT -p udp --dport "$_fw_port" -j ACCEPT
done
unset _fw_port
if [[ "$_hextunnel_fw_ok" == 1 ]]; then
  iptables -P INPUT DROP || true
  netfilter-persistent save >/dev/null 2>&1 || iptables-save > /etc/iptables/rules.v4 2>/dev/null || true
  echo "Firewall con política por defecto DENY aplicado y persistido."
else
  echo "ADVERTENCIA: no se pudieron aplicar todas las reglas de firewall; se conserva la política anterior." >&2
fi
unset _hextunnel_fw_ok _hextunnel_fw_tcp_ports _hextunnel_fw_udp_ports
unset -f _hextunnel_fw_add

systemctl enable "$SSH_SERVICE" || { echo "ERROR: no se pudo habilitar SSH." >&2; exit 1; }
systemctl enable rsyslog || echo "ADVERTENCIA: no se pudo habilitar rsyslog." >&2
systemctl restart rsyslog || echo "ADVERTENCIA: no se pudo reiniciar rsyslog." >&2
# INF-H2: do not purge ufw/firewalld; removing the firewall package does not
# disable it and can destroy the operator's rules. Only apache2 (which
# conflicts with nginx) is removed.
apt -y --purge remove apache2
systemctl stop nginx

wget -q https://github.com/webmin/webmin/releases/download/2.111/webmin_2.111_all.deb
dpkg --install webmin_2.111_all.deb || apt-get install -f -y
rm -rf webmin_2.111_all.deb
# INF-H9: the ssl=0 downgrade was removed; Webmin keeps TLS enabled.
systemctl restart webmin || true

cat <<'deekay77' > /etc/zorro-luffy
<br><font color="#C12267">HEX TUNNEL | VPN | SERVICE<br></font><br>
<font color="#b3b300"> x No DDOS<br></font>
<font color="#00cc00"> x No Torrent<br></font>
<font color="#ff1aff"> x No Spamming<br></font>
<font color="blue"> x No Phishing<br></font>
<font color="#A810FF"> x No Hacking<br></font><br>
<font color="red">• BROUGHT TO YOU BY <br></font><font color="#00cccc">https://t.me/RequestLab_X_Canal !<br></font>
deekay77


# OpenSSH
if [[ -s /etc/ssh/sshd_config ]]; then cp -a /etc/ssh/sshd_config "/etc/ssh/sshd_config.bak.$(date +%Y%m%d%H%M%S)" 2>/dev/null || true; fi
rm -f /etc/ssh/sshd_config
cat <<'MySSHConfig' > /etc/ssh/sshd_config
Port myPORT1
Port myPORT2
AddressFamily inet
ListenAddress 0.0.0.0
HostKey /etc/ssh/ssh_host_rsa_key
HostKey /etc/ssh/ssh_host_ecdsa_key
HostKey /etc/ssh/ssh_host_ed25519_key
PermitRootLogin yes
MaxSessions 10
MaxStartups 10:30:60
LoginGraceTime 30
PubkeyAuthentication yes
PasswordAuthentication yes
PermitEmptyPasswords no
UsePAM yes
X11Forwarding yes
PrintMotd no
ClientAliveInterval 120
ClientAliveCountMax 3
UseDNS no
Banner /etc/zorro-luffy
LogLevel QUIET
AcceptEnv LANG LC_*
Subsystem sftp SFTP_SUBSYSTEM
MySSHConfig

sed -i "s|myPORT1|$SSH_Port1|g" /etc/ssh/sshd_config
sed -i "s|myPORT2|$SSH_Port2|g" /etc/ssh/sshd_config
sed -i "s|SFTP_SUBSYSTEM|$SFTP_SUBSYSTEM|g" /etc/ssh/sshd_config
# INF-M8: the distro PAM stack is left alone (no cracklib/pwquality or
# use_authtok removal). Ensure the nologin shells exist, idempotently.
grep -qx '/bin/false' /etc/shells || echo '/bin/false' >> /etc/shells
grep -qx '/usr/sbin/nologin' /etc/shells || echo '/usr/sbin/nologin' >> /etc/shells
systemctl restart "$SSH_SERVICE" || { echo "ERROR: no se pudo reiniciar SSH." >&2; exit 1; }

# SSLH
cd /etc/default/
cat << sslh > /etc/default/sslh
RUN=yes
DAEMON=/usr/sbin/sslh
DAEMON_OPTS="--user sslh --listen 127.0.0.1:$MainPort --ssh 127.0.0.1:$SSH_Port1 --http 127.0.0.1:$WsPort --pidfile /var/run/sslh/sslh.pid"
sslh
mkdir -p /var/run/sslh; install -d -m 755 /var/run/sslh; install -o sslh -g sslh -m 640 /dev/null /var/run/sslh/sslh.pid
systemctl daemon-reload
systemctl enable "$SSLH_SERVICE" || { echo "ERROR: no se pudo habilitar SSLH." >&2; exit 1; }
systemctl restart "$SSLH_SERVICE" || { echo "ERROR: no se pudo reiniciar SSLH." >&2; exit 1; }
cd

StunnelDir=$(ls /etc/default | grep stunnel | head -n1)
cat <<'MyStunnelD' > /etc/default/$StunnelDir
ENABLED=1
FILES="/etc/stunnel/*.conf"
OPTIONS=""
BANNER="/etc/zorro-luffy"
PPP_RESTART=0
RLIMITS=""
MyStunnelD

cat <<'MyStunnelC' > /etc/stunnel/stunnel.conf
pid = /var/run/stunnel.pid
cert = /etc/stunnel/stunnel.pem
client = no
syslog = no
debug = 0
output = /dev/null
socket = l:TCP_NODELAY=1
socket = r:TCP_NODELAY=1
TIMEOUTclose = 0
[sslh]
accept = Stunnel_Port
connect = 127.0.0.1:MainPort
MyStunnelC

sed -i "s|Stunnel_Port|$Stunnel_Port|g" /etc/stunnel/stunnel.conf
sed -i "s|MainPort|$MainPort|g" /etc/stunnel/stunnel.conf
systemctl enable "$STUNNEL_SERVICE" || { echo "ERROR: no se pudo habilitar Stunnel." >&2; exit 1; }
systemctl restart "$STUNNEL_SERVICE" || { echo "ERROR: no se pudo reiniciar Stunnel." >&2; exit 1; }

loc=/etc/socksproxy; mkdir -p $loc; apt-get install -y nodejs

cat <<EOF > $loc/proxy.js
const net = require('net');
process.on('uncaughtException', (err) => { console.error('Unhandled Exception:', err); });
const TARGET_HOST = '127.0.0.1'; const TARGET_PORT = $SSH_Port1;
const LISTEN_PORT = parseInt(process.argv[2]);
if (!LISTEN_PORT) { process.exit(1); }
const handleConnection = (clientSocket) => {
    clientSocket.once('data', (data) => {
        const targetSocket = net.connect(TARGET_PORT, TARGET_HOST, () => {
            clientSocket.write('HTTP/1.1 101 <font color="yellow">Hex Tunnel</font>\r\n\r\n');
            clientSocket.pipe(targetSocket); targetSocket.pipe(clientSocket);
        });
        targetSocket.on('error', () => clientSocket.destroy());
        targetSocket.on('close', () => clientSocket.destroy());
    });
    clientSocket.on('error', () => {}); clientSocket.on('close', () => {});
};
const server = net.createServer(handleConnection);
server.listen(LISTEN_PORT, '0.0.0.0', () => { console.log(\`WS Proxy active on isolated port \${LISTEN_PORT}\`); });
EOF

cat <<'service' > /etc/systemd/system/ws-proxy@.service
[Unit]
Description=Hex Tunnel TCP upgrade proxy on port %i
After=network-online.target ssh.service
Wants=network-online.target

[Service]
Type=simple
User=nobody
Group=nogroup
WorkingDirectory=/etc/socksproxy
ExecStart=/usr/bin/node /etc/socksproxy/proxy.js %i
Restart=on-failure
RestartSec=2s
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=strict
ProtectHome=true
ProtectKernelTunables=true
ProtectKernelModules=true
ProtectControlGroups=true
RestrictAddressFamilies=AF_INET AF_INET6
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
AmbientCapabilities=CAP_NET_BIND_SERVICE
LimitNOFILE=65536
SyslogIdentifier=ws-proxy-%i

[Install]
WantedBy=multi-user.target
service

systemctl daemon-reload
for port in "${WsPorts[@]}"; do
  systemctl enable ws-proxy@$port || { echo "ERROR: no se pudo habilitar ws-proxy@$port." >&2; exit 1; }
  systemctl restart ws-proxy@$port || { echo "ERROR: no se pudo reiniciar ws-proxy@$port." >&2; exit 1; }
done

clear

echo "Installing Hiddify-aligned stable Xray Core v26.3.27..."
XRAY_VER="v26.3.27"

cat <<'EOF_XRAY_INSTALLER' > /usr/local/sbin/xray-install-version
#!/bin/bash
set -o pipefail
umask 077

version="${1:?Usage: xray-install-version VERSION}"
case "$(uname -m)" in
  x86_64|amd64) asset="Xray-linux-64.zip" ;;
  i386|i486|i586|i686) asset="Xray-linux-32.zip" ;;
  aarch64|arm64) asset="Xray-linux-arm64-v8a.zip" ;;
  armv7l|armv7*) asset="Xray-linux-arm32-v7a.zip" ;;
  *) echo "Unsupported Xray architecture: $(uname -m)" >&2; exit 1 ;;
esac

tmp_dir=$(mktemp -d /tmp/xray-install.XXXXXX) || exit 1
trap 'rm -rf "$tmp_dir"' EXIT
base_url="https://github.com/XTLS/Xray-core/releases/download/${version}/${asset}"

wget -qO "$tmp_dir/xray.zip" "$base_url" || { echo "Xray download failed." >&2; exit 1; }
wget -qO "$tmp_dir/xray.zip.dgst" "$base_url.dgst" || { echo "Xray digest download failed." >&2; exit 1; }
expected=$(awk -F'= *' 'toupper($1) == "SHA2-256" {print tolower($2); exit}' "$tmp_dir/xray.zip.dgst")
actual=$(sha256sum "$tmp_dir/xray.zip" | awk '{print tolower($1)}')
[ -n "$expected" ] && [ "$actual" = "$expected" ] || { echo "Xray SHA-256 verification failed." >&2; exit 1; }

unzip -q "$tmp_dir/xray.zip" -d "$tmp_dir/unpacked" || exit 1
[ -f "$tmp_dir/unpacked/xray" ] || { echo "Xray binary missing from archive." >&2; exit 1; }
chmod 755 "$tmp_dir/unpacked/xray"
if [ -s /etc/xray/config.json ]; then
  "$tmp_dir/unpacked/xray" run -test -config /etc/xray/config.json || {
    echo "The downloaded Xray version rejected the current configuration." >&2
    exit 1
  }
fi
install -m 755 "$tmp_dir/unpacked/xray" /usr/local/bin/xray.new
mv -f /usr/local/bin/xray.new /usr/local/bin/xray
EOF_XRAY_INSTALLER
chmod 700 /usr/local/sbin/xray-install-version

if ! /usr/local/sbin/xray-install-version "$XRAY_VER"; then
  echo "Unable to install a verified Xray Core ${XRAY_VER} binary."
  exit 1
fi

touch /etc/xray/vless.txt
chmod 600 /etc/xray/vless.txt

{
  printf 'XRAY_TLS_ALLOW_INSECURE=%q\n' "$XRAY_TLS_ALLOW_INSECURE"
  printf 'XRAY_CERT_SOURCE=%q\n' "$XRAY_CERT_SOURCE"
} > /etc/xray/server.env
chmod 600 /etc/xray/server.env

if [[ -s /etc/xray/config.json ]]; then cp -a /etc/xray/config.json "/etc/xray/config.json.bak.$(date +%Y%m%d%H%M%S)" 2>/dev/null || true; fi
cat <<EOF > /etc/xray/config.json
{
  "log": { "access": "/var/log/xray/access.log", "error": "/var/log/xray/error.log", "loglevel": "info" },
  "inbounds": [
    {
      "tag": "vless-tls-dispatcher",
      "port": 443,
      "protocol": "vless",
      "settings": {
        "clients": [],
        "decryption": "none",
        "fallbacks": [
          { "path": "/httpupgrade", "dest": 10005, "xver": 2 },
          { "path": "/vless-tcp", "dest": 10007, "xver": 2 },
          { "path": "/vmess-hup", "dest": 10011, "xver": 2 },
          { "path": "/vmess-tcp", "dest": 10008, "xver": 2 },
          { "path": "/trojan", "dest": 10013, "xver": 2 },
          { "path": "/vless", "dest": 10003, "xver": 2 },
          { "path": "/vmess", "dest": 10009, "xver": 2 },
          { "alpn": "h2", "dest": 10444, "xver": 2 },
          { "dest": 666 }
        ]
      },
      "streamSettings": {
        "network": "tcp",
        "security": "tls",
        "tlsSettings": {
          "alpn": ["h2", "http/1.1"],
          "certificates": [
            { "certificateFile": "/etc/xray/xray.crt", "keyFile": "/etc/xray/xray.key" }
          ]
        },
        "sockopt": { "tcpFastOpen": true }
      }
    },
    {
      "tag": "vless-tcp-http",
      "listen": "127.0.0.1",
      "port": 10007,
      "protocol": "vless",
      "settings": { "clients": [], "decryption": "none" },
      "streamSettings": {
        "network": "tcp",
        "security": "none",
        "tcpSettings": { "header": { "type": "http", "request": { "path": ["/vless-tcp"] } } },
        "sockopt": { "acceptProxyProtocol": true, "tcpFastOpen": true }
      }
    },
    {
      "tag": "vless-plain-public",
      "port": "80,8080,8880",
      "protocol": "vless",
      "settings": {
        "clients": [],
        "decryption": "none",
        "fallbacks": [
          { "path": "/vless-tcp", "dest": 10007, "xver": 2 },
          { "path": "/vmess-tcp", "dest": 10008, "xver": 2 },
          { "path": "/vmess-hup", "dest": 10011, "xver": 2 },
          { "path": "/vless", "dest": 10003, "xver": 2 },
          { "path": "/vmess", "dest": 10009, "xver": 2 },
          { "path": "/httpupgrade", "dest": 10005, "xver": 2 },
          { "dest": 10080 }
        ]
      },
      "streamSettings": { "network": "tcp", "security": "none" }
    },
    {
      "tag": "vless-ws",
      "listen": "127.0.0.1",
      "port": 10003,
      "protocol": "vless",
      "settings": { "clients": [], "decryption": "none" },
      "streamSettings": {
        "network": "ws",
        "security": "none",
        "wsSettings": { "path": "/vless" },
        "sockopt": { "acceptProxyProtocol": true, "tcpFastOpen": true }
      }
    },
    {
      "tag": "vless-xhttp",
      "listen": "127.0.0.1",
      "port": 10004,
      "protocol": "vless",
      "settings": { "clients": [], "decryption": "none" },
      "streamSettings": {
        "network": "xhttp",
        "security": "none",
        "xhttpSettings": { "path": "/xhttp", "mode": "auto" },
        "sockopt": { "acceptProxyProtocol": true, "tcpFastOpen": true }
      }
    },
    {
      "tag": "vless-httpupgrade",
      "listen": "127.0.0.1",
      "port": 10005,
      "protocol": "vless",
      "settings": { "clients": [], "decryption": "none" },
      "streamSettings": {
        "network": "httpupgrade",
        "security": "none",
        "httpupgradeSettings": { "path": "/httpupgrade", "host": "" },
        "sockopt": { "acceptProxyProtocol": true, "tcpFastOpen": true }
      }
    },
    {
      "tag": "vless-grpc",
      "listen": "127.0.0.1",
      "port": 10006,
      "protocol": "vless",
      "settings": { "clients": [], "decryption": "none" },
      "streamSettings": {
        "network": "grpc",
        "security": "none",
        "grpcSettings": { "serviceName": "grpc-svc" },
        "sockopt": { "acceptProxyProtocol": true, "tcpFastOpen": true }
      }
    },
    {
      "tag": "vmess-tcp-http",
      "listen": "127.0.0.1",
      "port": 10008,
      "protocol": "vmess",
      "settings": { "clients": [] },
      "streamSettings": {
        "network": "tcp",
        "security": "none",
        "tcpSettings": { "header": { "type": "http", "request": { "path": ["/vmess-tcp"] } } },
        "sockopt": { "acceptProxyProtocol": true, "tcpFastOpen": true }
      }
    },
    {
      "tag": "vmess-ws",
      "listen": "127.0.0.1",
      "port": 10009,
      "protocol": "vmess",
      "settings": { "clients": [] },
      "streamSettings": {
        "network": "ws",
        "security": "none",
        "wsSettings": { "path": "/vmess" },
        "sockopt": { "acceptProxyProtocol": true, "tcpFastOpen": true }
      }
    },
    {
      "tag": "vmess-xhttp",
      "listen": "127.0.0.1",
      "port": 10010,
      "protocol": "vmess",
      "settings": { "clients": [] },
      "streamSettings": {
        "network": "xhttp",
        "security": "none",
        "xhttpSettings": { "path": "/vmess-xhttp", "mode": "auto" },
        "sockopt": { "acceptProxyProtocol": true, "tcpFastOpen": true }
      }
    },
    {
      "tag": "vmess-httpupgrade",
      "listen": "127.0.0.1",
      "port": 10011,
      "protocol": "vmess",
      "settings": { "clients": [] },
      "streamSettings": {
        "network": "httpupgrade",
        "security": "none",
        "httpupgradeSettings": { "path": "/vmess-hup", "host": "" },
        "sockopt": { "acceptProxyProtocol": true, "tcpFastOpen": true }
      }
    },
    {
      "tag": "vmess-grpc",
      "listen": "127.0.0.1",
      "port": 10012,
      "protocol": "vmess",
      "settings": { "clients": [] },
      "streamSettings": {
        "network": "grpc",
        "security": "none",
        "grpcSettings": { "serviceName": "vmess-grpc-svc" },
        "sockopt": { "acceptProxyProtocol": true, "tcpFastOpen": true }
      }
    },
    {
      "tag": "trojan-ws",
      "listen": "127.0.0.1",
      "port": 10013,
      "protocol": "trojan",
      "settings": { "clients": [] },
      "streamSettings": {
        "network": "ws",
        "security": "none",
        "wsSettings": { "path": "/trojan" },
        "sockopt": { "acceptProxyProtocol": true, "tcpFastOpen": true }
      }
    }
  ],
  "outbounds": [
    { "protocol": "freedom", "settings": {} },
    { "protocol": "blackhole", "settings": {}, "tag": "blocked" }
  ]
}
EOF
chmod 600 /etc/xray/config.json

mkdir -p /var/log/xray
if ! /usr/local/bin/xray run -test -config /etc/xray/config.json; then
  echo "Xray configuration validation failed. Review the Xray error printed above."
  exit 1
fi

cat <<EOF > /etc/systemd/system/xray.service
[Unit]
Description=Xray Service
After=network.target nss-lookup.target
[Service]
User=root
CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_BIND_SERVICE
AmbientCapabilities=CAP_NET_ADMIN CAP_NET_BIND_SERVICE
NoNewPrivileges=true
ExecStart=/usr/local/bin/xray run -config /etc/xray/config.json
Restart=on-failure
RestartSec=2
LimitNPROC=10000
LimitNOFILE=1000000
[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl disable --now haproxy 2>/dev/null || true
systemctl enable xray
systemctl restart xray


cat <<'EOF_H2_ROUTER' > /etc/haproxy/haproxy.cfg
global
    log /dev/log local0
    maxconn 100000
    daemon

defaults
    log global
    mode http
    option dontlognull
    timeout connect 5s
    timeout client 1h
    timeout server 1h
    timeout tunnel 1h

frontend xray_h2_router
    bind 127.0.0.1:10444 accept-proxy proto h2
    mode http
    use_backend vless_grpc_h2 if { path_beg /grpc-svc/ }
    use_backend vmess_grpc_h2 if { path_beg /vmess-grpc-svc/ }
    use_backend vless_xhttp_h2 if { path_beg /xhttp }
    use_backend vmess_xhttp_h2 if { path_beg /vmess-xhttp }
    default_backend reject_h2

backend vless_grpc_h2
    mode http
    server xray 127.0.0.1:10006 send-proxy-v2 proto h2

backend vmess_grpc_h2
    mode http
    server xray 127.0.0.1:10012 send-proxy-v2 proto h2

backend vless_xhttp_h2
    mode http
    server xray 127.0.0.1:10004 send-proxy-v2 proto h2

backend vmess_xhttp_h2
    mode http
    server xray 127.0.0.1:10010 send-proxy-v2 proto h2

backend reject_h2
    mode http
    http-request return status 404
EOF_H2_ROUTER

if ! haproxy -c -f /etc/haproxy/haproxy.cfg; then
  echo "Internal HTTP/2 router validation failed."
  exit 1
fi
mkdir -p /etc/systemd/system/haproxy.service.d
cat <<'EOF_H2_UNIT' > /etc/systemd/system/haproxy.service.d/xray-order.conf
[Unit]
After=xray.service network-online.target
Wants=xray.service network-online.target
EOF_H2_UNIT
systemctl daemon-reload
systemctl enable haproxy
systemctl restart haproxy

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

# Nginx & Squid
if [[ -s /etc/nginx/nginx.conf ]]; then cp -a /etc/nginx/nginx.conf "/etc/nginx/nginx.conf.bak.$(date +%Y%m%d%H%M%S)" 2>/dev/null || true; fi
rm -rf /home/vps/public_html /etc/nginx/sites-* /etc/nginx/nginx.conf; mkdir -p /home/vps/public_html
cat <<'myNginxC' > /etc/nginx/nginx.conf
user www-data; worker_processes auto; pid /var/run/nginx.pid;
events { multi_accept on; worker_connections 8192; }
http { gzip on; gzip_vary on; gzip_comp_level 5; gzip_types text/plain application/x-javascript text/xml text/css; autoindex on; sendfile on; tcp_nopush on; tcp_nodelay on; keepalive_timeout 65; types_hash_max_size 2048; server_tokens off; include /etc/nginx/mime.types; default_type application/octet-stream; access_log /var/log/nginx/access.log; error_log /var/log/nginx/error.log; client_max_body_size 32M; client_header_buffer_size 8m; large_client_header_buffers 8 8m; fastcgi_buffer_size 8m; fastcgi_buffers 8 8m; fastcgi_read_timeout 600; include /etc/nginx/conf.d/*.conf; }
myNginxC
cat <<'myvpsC' > /etc/nginx/conf.d/vps.conf
server { listen Nginx_Port; server_name 127.0.0.1 localhost; root /home/vps/public_html; location / { try_files $uri $uri/ /index.php?$args; } }
myvpsC
sed -i "s|Nginx_Port|$Nginx_Port|g" /etc/nginx/conf.d/vps.conf
systemctl restart "$NGINX_SERVICE" || { echo "ERROR: no se pudo reiniciar Nginx." >&2; exit 1; }

if [[ -s /etc/squid/squid.conf ]]; then cp -a /etc/squid/squid.conf "/etc/squid/squid.conf.bak.$(date +%Y%m%d%H%M%S)" 2>/dev/null || true; fi
rm -rf /etc/squid/squid.con*
cat <<'mySquid' > /etc/squid/squid.conf
acl server dst IP-ADDRESS/32 localhost
acl ports_ port 14 22 53 21 8081 25 8000 3128 443 80 8080 8880 2082 2086 36712
http_port Squid_Port1
http_port Squid_Port2
http_access allow server
http_access deny all
# Squid: no open access - only serves requests to this server
# itself (localhost / its own IP). An allow-all here would turn it into an
# open proxy for the whole internet.
visible_hostname IP-ADDRESS
mySquid
sed -i "s|IP-ADDRESS|$IPADDR|g" /etc/squid/squid.conf; sed -i "s|Squid_Port1|$Squid_Port1|g" /etc/squid/squid.conf; sed -i "s|Squid_Port2|$Squid_Port2|g" /etc/squid/squid.conf
systemctl restart "$SQUID_SERVICE" || { echo "ERROR: no se pudo reiniciar Squid." >&2; exit 1; }

# Health Checks
mkdir -p /etc/deekayvpn/health
cat <<'ServiceChecker' > /etc/deekayvpn/service_checker.sh
#!/bin/bash
# Telegram credentials come from /etc/hextunnel/secrets.env (mode 600);
# the token is never embedded in this script.
if [[ -r /etc/hextunnel/secrets.env ]]; then
  # shellcheck disable=SC1091
  source /etc/hextunnel/secrets.env
fi
MYID="${HEXTUNNEL_TELEGRAM_CHAT_ID:-}"; KEY="${HEXTUNNEL_TELEGRAM_BOT_TOKEN:-}"
URL="https://api.telegram.org/bot${KEY}/sendMessage"
send_telegram_message() { [[ -n "$KEY" && -n "$MYID" ]] || return 0; curl -s --max-time 10 --retry 5 --retry-delay 2 --retry-max-time 10 -d "chat_id=${MYID}&text=$1&disable_web_page_preview=true&parse_mode=markdown" "${URL}" >/dev/null 2>&1; }
server_ip="IPADDRESS"; datenow=$(date +"%Y-%m-%d %T"); IPCOUNTRY=$(curl -s "https://freeipapi.com/api/json/${server_ip}" | jq -r '.countryName')
STATE_DIR="/etc/deekayvpn/health"
check_port() { ss -lnt | awk '{print $4}' | grep -q ":$1$"; }
mark_fail() { local f="$STATE_DIR/$1.fail"; local n=0; [ -f "$f" ] && n=$(cat "$f"); n=$((n+1)); echo "$n" > "$f"; echo "$n"; }
clear_fail() { rm -f "$STATE_DIR/$1.fail"; }
restart_after_3_fails() {
    local fails=$(mark_fail "$1")
    if [ "$fails" -ge 3 ]; then
        systemctl restart "$2" >/dev/null 2>&1
        send_telegram_message "Service *$2* was offline or missing port(s) *$3* on server *${IPCOUNTRY}* ($server_ip). It has been auto-restarted at *${datenow}*."
        clear_fail "$1"
    fi
}
if check_port SSHPORT1 && check_port SSHPORT2 && systemctl is-active --quiet ssh; then clear_fail ssh; else restart_after_3_fails ssh ssh "SSHPORT1,SSHPORT2"; fi
if check_port STUNNELPORT && systemctl is-active --quiet stunnel4; then clear_fail stunnel4; else restart_after_3_fails stunnel4 stunnel4 "STUNNELPORT"; fi
if check_port SSLHPORT && systemctl is-active --quiet sslh; then clear_fail sslh; else restart_after_3_fails sslh sslh "SSLHPORT"; fi
if check_port SQUIDPORT1 && check_port SQUIDPORT2 && systemctl is-active --quiet squid; then clear_fail squid; else restart_after_3_fails squid squid "SQUIDPORT1,SQUIDPORT2"; fi
if check_port NGINXPORT && systemctl is-active --quiet nginx; then clear_fail nginx; else restart_after_3_fails nginx nginx "NGINXPORT"; fi
for port in 10080 25 2082 2086; do if check_port $port && systemctl is-active --quiet ws-proxy@$port; then clear_fail ws-proxy-$port; else restart_after_3_fails ws-proxy-$port ws-proxy@$port "$port"; fi; done
if check_port 443 && systemctl is-active --quiet xray; then clear_fail xray; else restart_after_3_fails xray xray "443, 80"; fi
if systemctl is-active --quiet hysteria-server; then clear_fail hysteria-server; else restart_after_3_fails hysteria-server hysteria-server "UDP"; fi
ServiceChecker

chmod 700 /etc/deekayvpn/service_checker.sh
sed -i "s|IPADDRESS|$IPADDR|g" /etc/deekayvpn/service_checker.sh
sed -i "s|STUNNELPORT|$Stunnel_Port_Num|g" /etc/deekayvpn/service_checker.sh
sed -i "s|SSLHPORT|$MainPort|g" /etc/deekayvpn/service_checker.sh
sed -i "s|SQUIDPORT1|$Squid_Port1|g" /etc/deekayvpn/service_checker.sh
sed -i "s|SQUIDPORT2|$Squid_Port2|g" /etc/deekayvpn/service_checker.sh
sed -i "s|NGINXPORT|$Nginx_Port|g" /etc/deekayvpn/service_checker.sh
sed -i "s|SSHPORT1|$SSH_Port1|g" /etc/deekayvpn/service_checker.sh
sed -i "s|SSHPORT2|$SSH_Port2|g" /etc/deekayvpn/service_checker.sh

echo "*/3 * * * * root /bin/bash /etc/deekayvpn/service_checker.sh >/dev/null 2>&1" > /etc/cron.d/service-checker

mkdir -p /etc/deekayvpn 2>/dev/null
touch /etc/deekayvpn/ssh_limits.txt
cat <<'SSHLimitChecker' > /etc/deekayvpn/ssh_limit_checker.sh
#!/bin/bash
# Enforce per-user SSH session limits (ACC-M5). Canonical store:
# /etc/hextunnel/ssh-limits.tsv (user<TAB>max_sessions; 0 = unlimited).
# Falls back to the legacy /etc/deekayvpn/ssh_limits.txt (user limit) until
# the TSV exists. Excess OLDEST sessions are killed with TERM; the newest
# session survives. Mirrors the modern limiter in modules/ssh.sh.
DB="/etc/hextunnel/ssh-limits.tsv"
[ -s "$DB" ] || DB="/etc/deekayvpn/ssh_limits.txt"
[ -s "$DB" ] || exit 0
exec 9>/run/lock/hextunnel-ssh-limit.lock 2>/dev/null || exit 0
flock -n 9 || exit 0
while IFS=$'\t ' read -r suser slimit _; do
  [ -n "$suser" ] || continue
  case "$suser" in \#*) continue;; esac
  [[ "$slimit" =~ ^[0-9]+$ ]] || continue
  [ "$slimit" -gt 0 ] || continue
  id "$suser" >/dev/null 2>&1 || continue
  mapfile -t sessions < <(
    ps -eo pid=,etimes=,user=,comm=,args= \
      | awk -v user="$suser" '$3 == user && $4 == "sshd" {print $1 " " $2}' \
      | sort -k2,2nr
  )
  count=${#sessions[@]}
  [ "$count" -le "$slimit" ] && continue
  excess=$((count - slimit))
  for ((i=0; i<excess; i++)); do
    pid="${sessions[$i]%% *}"
    [[ "$pid" =~ ^[0-9]+$ ]] && kill -TERM "$pid" 2>/dev/null || true
  done
done < "$DB"
SSHLimitChecker
chmod 755 /etc/deekayvpn/ssh_limit_checker.sh
echo "* * * * * root /bin/bash /etc/deekayvpn/ssh_limit_checker.sh >/dev/null 2>&1" > /etc/cron.d/ssh-limit-checker
# INF-M4: keep the distro logrotate config (backed up once) instead of
# deleting it, rotate more history, and drop the every-5-minutes forced run;
# the daily config below is enough.
if [[ -f /etc/logrotate.d/rsyslog && ! -f /etc/logrotate.d/rsyslog.hextunnel-orig ]]; then
  cp -p /etc/logrotate.d/rsyslog /etc/logrotate.d/rsyslog.hextunnel-orig
fi
cat <<'logrotate' > /etc/logrotate.d/rsyslog
/var/log/syslog /var/log/kern.log /var/log/auth.log /var/log/xray/access.log /var/log/xray/error.log { rotate 14; daily; missingok; notifempty; compress; delaycompress; sharedscripts; postrotate; /usr/lib/rsyslog/rsyslog-rotate; endscript; }
logrotate
chown root:root /var/log; chmod 755 /var/log; chown syslog:adm /var/log/syslog; chmod 640 /var/log/syslog
rm -f /etc/cron.d/logrotate
echo "0 3 * * * root sync; echo 3 > /proc/sys/vm/drop_caches" > /etc/cron.d/drop-cache

# ==========================================
# AGGRESSIVE SYSTEM & CONNTRACK TUNING
# ==========================================
# Force load nf_conntrack module
modprobe nf_conntrack 2>/dev/null || true; echo "nf_conntrack" > /etc/modules-load.d/freenet.conf
cat <<'SYSCTL' > /etc/sysctl.d/99-freenet-tuning.conf
# File Descriptors
fs.file-max = 1048576

# Network Core
net.core.somaxconn = 65535
net.core.netdev_max_backlog = 16384

# TCP Settings
net.ipv4.ip_local_port_range = 1024 65000
net.ipv4.tcp_max_syn_backlog = 8192
net.ipv4.tcp_fin_timeout = 15
net.ipv4.tcp_tw_reuse = 1
net.ipv4.tcp_keepalive_time = 600
net.ipv4.tcp_keepalive_intvl = 60
net.ipv4.tcp_keepalive_probes = 10

# SOCKS / WARP Local Loopback Optimization
net.ipv4.tcp_window_scaling = 1
net.ipv4.tcp_mtu_probing = 1

# Connection Tracking Limits (Prevents silent drops)
net.netfilter.nf_conntrack_max = 2097152
net.netfilter.nf_conntrack_tcp_timeout_established = 1200
net.netfilter.nf_conntrack_udp_timeout = 60
SYSCTL
sysctl --system || true
mkdir -p /etc/security/limits.d
cat <<'LIMITS' > /etc/security/limits.d/99-freenet.conf
* soft nofile 1048576
* hard nofile 1048576
root soft nofile 1048576
root hard nofile 1048576
LIMITS

# SLOWDNS
# INF-H3: never wipe /etc/slowdns on re-install; the keypair is the clients'
# identity. Only generate a keypair when one is missing.
install -d -m 700 /etc/slowdns
wget -q -O /etc/slowdns/sldns-server "https://raw.githubusercontent.com/fisabiliyusri/SLDNS/main/slowdns/sldns-server"
chmod 755 /etc/slowdns/sldns-server
if [[ -n "${HEXTUNNEL_SLOWDNS_SHA256:-}" ]]; then
  printf "%s  %s\n" "$HEXTUNNEL_SLOWDNS_SHA256" /etc/slowdns/sldns-server | sha256sum -c - || exit 1
else
  echo "ADVERTENCIA: SlowDNS heredado se descargó sin checksum configurado."
fi
if [[ ! -s /etc/slowdns/server.key || ! -s /etc/slowdns/server.pub ]]; then
  if /etc/slowdns/sldns-server -gen-key -privkey-file /etc/slowdns/server.key /etc/slowdns/server.pub >/dev/null 2>&1; then
    :
  elif /etc/slowdns/sldns-server --gen-key --privkey-file /etc/slowdns/server.key --pubkey-file /etc/slowdns/server.pub >/dev/null 2>&1; then
    :
  else
    echo "ERROR: SlowDNS no pudo generar un par de claves único." >&2
    exit 1
  fi
fi
chmod 600 /etc/slowdns/server.key
chmod 644 /etc/slowdns/server.pub
iptables -C INPUT -p udp --dport 53 -j ACCEPT 2>/dev/null || iptables -I INPUT -p udp --dport 53 -j ACCEPT

if [ "$InstallSlipstream" = "y" ]; then
  SlowDNS_Listen="127.0.0.1:$SlowDNS_Internal_Port"
else
  SlowDNS_Listen=":53"
fi
cat > /etc/systemd/system/server-sldns.service << END
[Unit]
Description=Server SlowDNS
After=network.target ssh.service
Wants=ssh.service
[Service]
ExecStart=/etc/slowdns/sldns-server -udp $SlowDNS_Listen -privkey-file /etc/slowdns/server.key $Nameserver 127.0.0.1:$SSH_Port2
Restart=on-failure
[Install]
WantedBy=multi-user.target
END
systemctl daemon-reload
systemctl enable server-sldns || { echo "ERROR: no se pudo habilitar SlowDNS." >&2; exit 1; }
systemctl restart server-sldns || { echo "ERROR: no se pudo reiniciar SlowDNS." >&2; exit 1; }

# === SLIPSTREAM (segundo túnel DNS) + DANTE SOCKS + DNSDIST (multiplexor en :53) — OPCIONAL ===
if [ "$InstallSlipstream" = "y" ]; then

# Dante SOCKS: backend genérico al que Slipstream reenvía el tráfico ya desencriptado
command -v danted >/dev/null 2>&1 || apt-get install -y dante-server
EXT_IP="$(ip -4 addr show scope global 2>/dev/null | awk '/inet/{print $2}' | cut -d/ -f1 | head -1)"
[ -z "$EXT_IP" ] && EXT_IP="$(curl -s --max-time 5 https://ifconfig.me 2>/dev/null)"
cat > /etc/danted.conf <<DANTE_EOF
logoutput: syslog

internal: 127.0.0.1 port = ${SlipstreamSocksPort}
external: ${EXT_IP}

socksmethod: none
clientmethod: none

client pass {
    from: 127.0.0.1/32 to: 0.0.0.0/0
    log: connect disconnect error
}

socks pass {
    from: 127.0.0.1/32 to: 0.0.0.0/0
    protocol: tcp udp
    log: connect disconnect error
}
DANTE_EOF
systemctl restart danted || { echo "ERROR: no se pudo reiniciar Dante." >&2; exit 1; }
systemctl enable danted >/dev/null 2>&1 || { echo "ERROR: no se pudo habilitar Dante." >&2; exit 1; }

# Rust (necesario para compilar slipstream-server). No se instala Rust
# automáticamente: el instalador Rust heredado ejecutaba código remoto
# mutable. Instala Rust con el módulo mantenido o con rustup oficial y
# vuelve a ejecutar este instalador.
if ! command -v cargo &>/dev/null; then
  echo "ERROR: cargo no está instalado. Instala Rust (rustup oficial o el módulo mantenido) y vuelve a intentarlo." >&2
  exit 1
fi
source "$HOME/.cargo/env" 2>/dev/null || true

# Clonar y compilar slipstream-server (commit fijado)
if [ -d "$SlipstreamInstallDir/.git" ]; then
  cd "$SlipstreamInstallDir" || exit 1
else
  rm -rf "$SlipstreamInstallDir"
  git clone --quiet https://github.com/Mygod/slipstream-rust.git "$SlipstreamInstallDir" || { echo "ERROR: no se pudo clonar slipstream-rust." >&2; exit 1; }
  cd "$SlipstreamInstallDir" || exit 1
fi
git fetch --quiet origin || { echo "ERROR: no se pudo actualizar slipstream-rust." >&2; exit 1; }
git checkout --quiet "$SlipstreamPinnedCommit" || { echo "ERROR: no se pudo fijar slipstream-rust en $SlipstreamPinnedCommit." >&2; exit 1; }
if [[ "$(git rev-parse HEAD)" != "$SlipstreamPinnedCommit" ]]; then
  echo "ERROR: slipstream-rust no quedó en el commit fijado $SlipstreamPinnedCommit." >&2
  exit 1
fi
git submodule update --init --recursive --quiet || { echo "ERROR: no se pudieron actualizar los submódulos de slipstream-rust." >&2; exit 1; }
cargo build --release -p slipstream-server --quiet 2>&1 || { echo "ERROR: falló la compilación de slipstream-server." >&2; exit 1; }
cd /root

# Servicio systemd de Slipstream, reenviando a Dante SOCKS en vez de SSH directo
cat > /etc/systemd/system/slipstream.service <<SLIPSTREAM_EOF
[Unit]
Description=Slipstream DNS Tunnel Server
After=network.target danted.service
Wants=danted.service

[Service]
Type=simple
ExecStart=${SlipstreamInstallDir}/target/release/slipstream-server \\
    --dns-listen-port ${Slipstream_Internal_Port} \\
    --target-address 127.0.0.1:${SlipstreamSocksPort} \\
    --domain ${SlipstreamDomain} \\
    --cert ${SlipstreamInstallDir}/cert.pem \\
    --key ${SlipstreamInstallDir}/key.pem \\
    --reset-seed ${SlipstreamInstallDir}/reset-seed
WorkingDirectory=${SlipstreamInstallDir}
Restart=always
RestartSec=5
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
SLIPSTREAM_EOF
systemctl daemon-reload
systemctl enable slipstream >/dev/null 2>&1 || { echo "ERROR: no se pudo habilitar SlipStream." >&2; exit 1; }
systemctl restart slipstream || { echo "ERROR: no se pudo reiniciar SlipStream." >&2; exit 1; }

# dnsdist: multiplexor público en :53, reenvía por dominio hacia SlowDNS y Slipstream
command -v dnsdist >/dev/null 2>&1 || apt-get install -y dnsdist
mkdir -p "$(dirname "$DnsdistConf")"
cat > "$DnsdistConf" <<DNSDIST_EOF
setLocal("0.0.0.0:53")

newServer({address="127.0.0.1:${SlowDNS_Internal_Port}", name="slowdns"})
newServer({address="127.0.0.1:${Slipstream_Internal_Port}", name="slipstream"})

addAction(SuffixMatchNodeRule("${Nameserver}."), PoolAction("slowdns_pool"))
setPoolServers("slowdns_pool", {getServer(0)})

addAction(SuffixMatchNodeRule("${SlipstreamDomain}."), PoolAction("slipstream_pool"))
setPoolServers("slipstream_pool", {getServer(1)})

addAction(AllRule(), DropAction())
DNSDIST_EOF
systemctl daemon-reload
systemctl enable dnsdist >/dev/null 2>&1 || { echo "ERROR: no se pudo habilitar dnsdist." >&2; exit 1; }
systemctl restart dnsdist || { echo "ERROR: no se pudo reiniciar dnsdist." >&2; exit 1; }

fi
# === FIN BLOQUE SLIPSTREAM OPCIONAL ===


# === HYSTERIA v1 (Sing-box v1.12.22) & CLOUDFLARE WARP ===
curl -fsSL https://pkg.cloudflareclient.com/pubkey.gpg | gpg --yes --dearmor --output /usr/share/keyrings/cloudflare-warp-archive-keyring.gpg
echo "deb [signed-by=/usr/share/keyrings/cloudflare-warp-archive-keyring.gpg] https://pkg.cloudflareclient.com/ $(lsb_release -cs) main" | tee /etc/apt/sources.list.d/cloudflare-client.list
apt-get update && apt-get install -y cloudflare-warp

warp-cli --accept-tos disconnect 2>/dev/null || true
warp-cli --accept-tos registration delete 2>/dev/null || true
warp-cli --accept-tos registration new 2>/dev/null || warp-cli --accept-tos register
warp-cli --accept-tos mode proxy
warp-cli --accept-tos proxy port 40000
warp-cli --accept-tos connect
sleep 2

wget -qO /tmp/sing-box.deb "https://github.com/SagerNet/sing-box/releases/download/v1.12.22/sing-box_1.12.22_linux_amd64.deb"
dpkg -i /tmp/sing-box.deb
apt-mark hold sing-box
rm -f /tmp/sing-box.deb

mkdir -p /etc/hysteria1
# ACC-H4: one-time migration from the legacy /etc/hysteria/ directory.
# Moves users, config and certificates to /etc/hysteria1/ (if not already
# there) and moves the old directory aside so nothing references it twice.
if [[ -d /etc/hysteria && ! -e /etc/hysteria1/.migrated-from-legacy ]]; then
  for _hyst_file in users.txt config.json hysteria.crt hysteria.key; do
    if [[ -f "/etc/hysteria/$_hyst_file" && ! -f "/etc/hysteria1/$_hyst_file" ]]; then
      cp -p "/etc/hysteria/$_hyst_file" "/etc/hysteria1/$_hyst_file"
    fi
  done
  unset _hyst_file
  mv /etc/hysteria /etc/hysteria.hextunnel-legacy 2>/dev/null || true
  touch /etc/hysteria1/.migrated-from-legacy
fi
HYST_PORT="${UDP_PORT##*:}"

# Reuse the per-server Xray certificate instead of a shared embedded key.
# Copies avoid permission changes propagating through symbolic links.
install -m 0644 /etc/xray/xray.crt /etc/hysteria1/hysteria.crt
install -m 0600 /etc/xray/xray.key /etc/hysteria1/hysteria.key
cat > /etc/hysteria1/config.json <<EOF
{
  "log": { "level": "fatal" },
  "inbounds": [
    {
      "type": "hysteria",
      "tag": "hy1-inbound",
      "listen": "::",
      "listen_port": $HYST_PORT,
      "up_mbps": 100, "down_mbps": 100,
      "obfs": "$OBFS",
      "users": [ { "auth_str": "$PASSWORD" } ],
      "tls": { "enabled": true, "certificate_path": "/etc/hysteria1/hysteria.crt", "key_path": "/etc/hysteria1/hysteria.key" }
    }
  ],
  "outbounds": [
    { "type": "socks", "tag": "warp-proxy", "server": "127.0.0.1", "server_port": 40000 },
    { "type": "direct", "tag": "direct" },
    { "type": "block", "tag": "block" }
  ],
  "route": {
    "rules": [
      {
        "inbound": "hy1-inbound",
        "network": "udp",
        "domain_suffix": [ "doubleclick.net", "googlesyndication.com", "googleadservices.com", "admob.com", "google-analytics.com", "app-measurement.com", "adservice.google.com", "g.doubleclick.net", "google.com", "pagead2.googlesyndication.com", "tpc.googlesyndication.com", "googlevideo.com", "gvt1.com", "gvt2.com", "gvt3.com", "ytimg.com", "youtube.com", "gstatic.com", "googleusercontent.com", "ggpht.com", "play.google.com", "firebaseio.com", "firebase.googleapis.com", "crashlytics.com", "fundingchoicesmessages.google.com", "imasdk.googleapis.com", "googleanalytics.com", "analytics.google.com", "fcm.googleapis.com", "mtalk.google.com", "firebaseinstallations.googleapis.com", "firebaselogging.googleapis.com", "firebaselogging-pa.googleapis.com", "firebaseremoteconfig.googleapis.com", "googleadapis.com", "accounts.google.com", "play.googleapis.com", "android.apis.google.com", "adsense.com", "1e100.net" ],
        "outbound": "block"
      },
      {
        "inbound": "hy1-inbound",
        "domain_suffix": [ "doubleclick.net", "googlesyndication.com", "googleadservices.com", "admob.com", "google-analytics.com", "app-measurement.com", "adservice.google.com", "g.doubleclick.net", "google.com", "pagead2.googlesyndication.com", "tpc.googlesyndication.com", "googlevideo.com", "gvt1.com", "gvt2.com", "gvt3.com", "ytimg.com", "youtube.com", "gstatic.com", "googleusercontent.com", "ggpht.com", "play.google.com", "firebaseio.com", "firebase.googleapis.com", "crashlytics.com", "fundingchoicesmessages.google.com", "imasdk.googleapis.com", "googleanalytics.com", "analytics.google.com", "fcm.googleapis.com", "mtalk.google.com", "firebaseinstallations.googleapis.com", "firebaselogging.googleapis.com", "firebaselogging-pa.googleapis.com", "firebaseremoteconfig.googleapis.com", "googleadapis.com", "accounts.google.com", "play.googleapis.com", "android.apis.google.com", "adsense.com", "1e100.net" ],
        "outbound": "warp-proxy"
      },
      { "inbound": "hy1-inbound", "outbound": "direct" }
    ],
    "auto_detect_interface": true
  }
}
EOF

chmod 600 /etc/hysteria1/config.json /etc/hysteria1/hysteria.key
chmod 644 /etc/hysteria1/hysteria.crt
# Canonical 3-field format: user secret expiry (for Hysteria v1 the user
# and the secret are both the auth string).
echo "$PASSWORD $PASSWORD $(date -d "+365 days" +"%Y-%m-%d")" > /etc/hysteria1/users.txt
chmod 600 /etc/hysteria1/users.txt

cat > /etc/systemd/system/hysteria-server.service <<EOF
[Unit]
Description=Sing-Box Hysteria v1 Core
After=network.target
[Service]
User=root
ExecStart=/usr/bin/sing-box run -c /etc/hysteria1/config.json
Restart=on-failure
LimitNOFILE=1048576
[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable hysteria-server.service || { echo "ERROR: no se pudo habilitar Hysteria v1." >&2; exit 1; }
systemctl start hysteria-server.service || { echo "ERROR: no se pudo iniciar Hysteria v1." >&2; exit 1; }

# NAT & Iptables Configuration
IFACE="$(ip -4 route ls|grep default|grep -Po '(?<=dev )(\S+)'|head -1)"
cat > /etc/systemd/system/hysteria-nat.service <<EOF
[Unit]
Description=Restore Hysteria UDP NAT rules
After=network-online.target
Wants=network-online.target
Before=hysteria-server.service
[Service]
Type=oneshot
ExecStart=/bin/bash -c 'IFACE=\$(ip -4 route ls|grep default|grep -Po "(?<=dev )(\\\\S+)"|head -1); [ -n "\$IFACE" ] && (iptables -t nat -C PREROUTING -i "\$IFACE" -p udp --dport 20000:50000 -j DNAT --to-destination :$HYST_PORT 2>/dev/null || iptables -t nat -A PREROUTING -i "\$IFACE" -p udp --dport 20000:50000 -j DNAT --to-destination :$HYST_PORT)'
ExecStart=/bin/bash -c 'iptables -C INPUT -p udp --dport $HYST_PORT -j ACCEPT 2>/dev/null || iptables -I INPUT -p udp --dport $HYST_PORT -j ACCEPT'
RemainAfterExit=yes
[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable hysteria-nat.service || { echo "ERROR: no se pudo habilitar Hysteria NAT." >&2; exit 1; }
systemctl start hysteria-nat.service || { echo "ERROR: no se pudo iniciar Hysteria NAT." >&2; exit 1; }

# === HYSTERIA 2 (official core, separate from Hysteria v1) ===
HYSTERIA2_VER="app/v2.9.3"
case "$(uname -m)" in
  x86_64|amd64) HYSTERIA2_ASSET="hysteria-linux-amd64" ;;
  i386|i486|i586|i686) HYSTERIA2_ASSET="hysteria-linux-386" ;;
  aarch64|arm64) HYSTERIA2_ASSET="hysteria-linux-arm64" ;;
  armv7l|armv7*) HYSTERIA2_ASSET="hysteria-linux-arm" ;;
  *) echo "Unsupported Hysteria 2 architecture: $(uname -m)"; exit 1 ;;
esac

HYSTERIA2_RELEASE_URL="https://github.com/HyNetworks/hysteria/releases/download/${HYSTERIA2_VER}"
hyst2_tmp=$(mktemp -d /tmp/hysteria2-install.XXXXXX) || exit 1
if ! curl -fL --retry 3 -o "$hyst2_tmp/$HYSTERIA2_ASSET" "$HYSTERIA2_RELEASE_URL/$HYSTERIA2_ASSET" ||
   ! curl -fL --retry 3 -o "$hyst2_tmp/hashes.txt" "$HYSTERIA2_RELEASE_URL/hashes.txt"; then
  rm -rf "$hyst2_tmp"
  echo "Hysteria 2 download failed."
  exit 1
fi
hyst2_expected=$(awk -v asset="$HYSTERIA2_ASSET" '$2 == asset || $2 == "build/" asset || $2 == "*" asset {print tolower($1); exit}' "$hyst2_tmp/hashes.txt")
hyst2_actual=$(sha256sum "$hyst2_tmp/$HYSTERIA2_ASSET" | awk '{print tolower($1)}')
if [ -z "$hyst2_expected" ] || [ "$hyst2_actual" != "$hyst2_expected" ]; then
  rm -rf "$hyst2_tmp"
  echo "Hysteria 2 SHA-256 verification failed."
  exit 1
fi
install -m 755 "$hyst2_tmp/$HYSTERIA2_ASSET" /usr/local/bin/hysteria2
rm -rf "$hyst2_tmp"

mkdir -p /etc/hysteria2
mkdir -p /usr/local/libexec
cat <<'EOF_HYST2_AUTH' > /usr/local/libexec/hysteria2-auth
#!/bin/bash
user_db="/etc/hysteria2/users.txt"
auth="$2"
[ -n "$auth" ] && [ -r "$user_db" ] || exit 1
awk -v token="$auth" '$2 == token {print $1; found=1; exit} END {exit !found}' "$user_db"
EOF_HYST2_AUTH
chmod 700 /usr/local/libexec/hysteria2-auth

HYST2_INITIAL_TOKEN=$(cat /proc/sys/kernel/random/uuid)
jq -n \
  --arg listen ":$HYST2_PORT" \
  --arg cert "/etc/xray/xray.crt" \
  --arg key "/etc/xray/xray.key" \
  --arg obfs "$OBFS" '
  {
    listen: $listen,
    tls: {cert: $cert, key: $key},
    auth: {type: "command", command: "/usr/local/libexec/hysteria2-auth"},
    obfs: {type: "salamander", salamander: {password: $obfs}},
    masquerade: {
      type: "proxy",
      proxy: {url: "https://www.microsoft.com/", rewriteHost: true}
    }
  }
' > /etc/hysteria2/config.json
chmod 600 /etc/hysteria2/config.json
printf 'default %s %s\n' "$HYST2_INITIAL_TOKEN" "$(date -d '+365 days' +%Y-%m-%d)" > /etc/hysteria2/users.txt
chmod 600 /etc/hysteria2/users.txt

cat <<'EOF_HYST2_SERVICE' > /etc/systemd/system/hysteria2-server.service
[Unit]
Description=Official Hysteria 2 Server
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=root
ExecStart=/usr/local/bin/hysteria2 server --config /etc/hysteria2/config.json
Restart=on-failure
RestartSec=2s
LimitNOFILE=1048576
NoNewPrivileges=true
PrivateTmp=true
ProtectHome=true
ProtectSystem=full
ReadOnlyPaths=/etc/xray/xray.crt /etc/xray/xray.key
ReadWritePaths=/etc/hysteria2

[Install]
WantedBy=multi-user.target
EOF_HYST2_SERVICE

iptables -C INPUT -p udp --dport "$HYST2_PORT" -j ACCEPT 2>/dev/null || iptables -I INPUT -p udp --dport "$HYST2_PORT" -j ACCEPT
netfilter-persistent save >/dev/null 2>&1 || true
systemctl daemon-reload
systemctl enable hysteria2-server.service
if ! systemctl restart hysteria2-server.service; then
  journalctl -u hysteria2-server -n 50 --no-pager
  echo "Hysteria 2 failed to start."
  exit 1
fi

# Creating startup script
cat <<'deekayz' > /etc/deekaystartup
#!/bin/sh
ln -fs /usr/share/zoneinfo/MyTimeZone /etc/localtime
export DEBIAN_FRONTEND=noninteractive
echo 1 > /proc/sys/net/ipv6/conf/all/disable_ipv6
echo "nameserver DNS1" > /etc/resolv.conf; echo "nameserver DNS2" >> /etc/resolv.conf
mkdir -p /var/run/sslh; install -d -m 755 /var/run/sslh; install -o sslh -g sslh -m 640 /dev/null /var/run/sslh/sslh.pid
iptables -C INPUT -p udp --dport 53 -j ACCEPT 2>/dev/null || iptables -I INPUT -p udp --dport 53 -j ACCEPT

# Keep Hysteria 2 out of the broad Hysteria 1 DNAT range.
# This exemption must remain ahead of all range/catch-all DNAT rules.
iptables -t nat -C PREROUTING -p udp --dport 36713 -j ACCEPT 2>/dev/null || iptables -t nat -I PREROUTING 1 -p udp --dport 36713 -j ACCEPT
iptables -C INPUT -p udp --dport 36713 -j ACCEPT 2>/dev/null || iptables -I INPUT -p udp --dport 36713 -j ACCEPT

IFACE=$(ip -4 route ls|grep default|grep -Po '(?<=dev )(\S+)'|head -1)
iptables -t nat -C PREROUTING -i "$IFACE" -p udp --dport 20000:50000 -j DNAT --to-destination :36712 2>/dev/null || iptables -t nat -A PREROUTING -i "$IFACE" -p udp --dport 20000:50000 -j DNAT --to-destination :36712
deekayz

sed -i "s|MyTimeZone|$MyVPS_Time|g" /etc/deekaystartup
sed -i "s|DNS1|$Dns_1|g" /etc/deekaystartup
sed -i "s|DNS2|$Dns_2|g" /etc/deekaystartup

cat <<'deekayx' > /etc/systemd/system/deekaystartup.service
[Unit]
Description=Custom startup script
ConditionPathExists=/etc/deekaystartup
[Service]
Type=oneshot
ExecStart=/etc/deekaystartup
RemainAfterExit=true
[Install]
WantedBy=multi-user.target
deekayx
chmod +x /etc/deekaystartup; systemctl enable deekaystartup

# BadVPN Binary (Provides 127.0.0.1:7300 upstream for UDP Custom)
if [ "$(getconf LONG_BIT)" == "64" ]; then
 wget -q -O /usr/bin/badvpn-udpgw "https://www.dropbox.com/s/jo6qznzwbsf1xhi/badvpn-udpgw64"
else
 wget -q -O /usr/bin/badvpn-udpgw "https://www.dropbox.com/s/8gemt9c6k1fph26/badvpn-udpgw"
fi
chmod +x /usr/bin/badvpn-udpgw

cat <<'deekayb' > /etc/systemd/system/badvpn.service
[Unit]
Description=badvpn tun2socks service
After=network.target
[Service]
Type=simple
ExecStart=/usr/bin/badvpn-udpgw --loglevel none --listen-addr 127.0.0.1:7300 --max-clients 1000 --max-connections-for-client 10
[Install]
WantedBy=multi-user.target
deekayb
systemctl enable badvpn; systemctl start badvpn
clear
# === UDP CUSTOM (Port 36717) ===
echo "Instalando UDP Custom..."
mkdir -p /root/udp
wget -q -O /root/udp/udp-custom "https://raw.githubusercontent.com/mahpud896/UDP-Custom/main/bin/udp-custom-linux-amd64" || true
chmod +x /root/udp/udp-custom 2>/dev/null || true
wget -q -O /root/udp/config.json "https://raw.githubusercontent.com/mahpud896/UDP-Custom/main/config/config.json" || true
sed -i "s/\":36712\"/\":36717\"/g" /root/udp/config.json 2>/dev/null || true
chmod 644 /root/udp/config.json 2>/dev/null || true

cat > /etc/systemd/system/udp-custom.service <<EOF
[Unit]
Description=UDP Custom Proxy
After=network.target
[Service]
Type=simple
User=root
WorkingDirectory=/root/udp
ExecStart=/root/udp/udp-custom server -c /root/udp/config.json
Restart=always
RestartSec=2s
LimitNOFILE=1048576
[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload; systemctl enable udp-custom; systemctl start udp-custom 2>/dev/null || true
clear
# === ZIVPN (Port 5667) ===
echo "Instalando ZiVPN..."
mkdir -p /etc/zivpn
wget -q -O /usr/local/bin/zivpn "https://github.com/zahidbd2/udp-zivpn/releases/download/udp-zivpn_1.4.9/udp-zivpn-linux-amd64" || true
chmod +x /usr/local/bin/zivpn 2>/dev/null || true
cp /etc/hysteria1/hysteria.crt /etc/zivpn/zivpn.crt 2>/dev/null || true
cp /etc/hysteria1/hysteria.key /etc/zivpn/zivpn.key 2>/dev/null || true
chmod 644 /etc/zivpn/zivpn.crt 2>/dev/null || true
chmod 600 /etc/zivpn/zivpn.key 2>/dev/null || true

cat > /etc/zivpn/config.json <<EOF
{
  "listen": ":5667",
   "cert": "/etc/zivpn/zivpn.crt",
   "key": "/etc/zivpn/zivpn.key",
   "obfs": "hu\`\`hqb\`c",
   "auth": {
    "mode": "passwords", 
    "config": ["$PASSWORD"]
  }
}
EOF
chmod 644 /etc/zivpn/config.json
echo "$PASSWORD $(date -d "+365 days" +"%Y-%m-%d")" > /etc/zivpn/users.txt
chmod 600 /etc/zivpn/users.txt 2>/dev/null || true

cat > /etc/systemd/system/zivpn.service <<EOF
[Unit]
Description=zivpn VPN Server
After=network.target
[Service]
Type=simple
User=root
WorkingDirectory=/etc/zivpn
ExecStart=/usr/local/bin/zivpn server -c /etc/zivpn/config.json
Restart=always
RestartSec=3
Environment=ZIVPN_LOG_LEVEL=info
CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_BIND_SERVICE CAP_NET_RAW
AmbientCapabilities=CAP_NET_ADMIN CAP_NET_BIND_SERVICE CAP_NET_RAW
NoNewPrivileges=true
LimitNOFILE=1048576
[Install]
WantedBy=multi-user.target
EOF

cat > /etc/systemd/system/zivpn-nat.service <<EOF
[Unit]
Description=Restore ZiVPN UDP NAT rules
After=network-online.target
Wants=network-online.target
Before=zivpn.service
[Service]
Type=oneshot
ExecStart=/bin/bash -c 'IFACE=\$(ip -4 route ls|grep default|grep -Po "(?<=dev )(\\\\S+)"|head -1); [ -n "\$IFACE" ] && (iptables -t nat -C PREROUTING -i "\$IFACE" -p udp --dport 6000:19999 -j DNAT --to-destination :5667 2>/dev/null || iptables -t nat -A PREROUTING -i "\$IFACE" -p udp --dport 6000:19999 -j DNAT --to-destination :5667)'
ExecStart=/bin/bash -c 'iptables -C INPUT -p udp --dport 5667 -j ACCEPT 2>/dev/null || iptables -I INPUT -p udp --dport 5667 -j ACCEPT'
RemainAfterExit=yes
[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload; systemctl enable zivpn.service; systemctl start zivpn.service 2>/dev/null || true
systemctl enable zivpn-nat.service; systemctl start zivpn-nat.service 2>/dev/null || true

# VNSTAT INITIALIZATION
IFACE="$(ip -4 route ls|grep default|grep -Po '(?<=dev )(\S+)'|head -1)"
vnstat -u -i "$IFACE" 2>/dev/null || true
systemctl enable vnstat
systemctl restart vnstat

# MENU CREATION - FULL AND UNCOMPRESSED
# El menú generado lleva el marcador de versión "# hextunnel-version:
# X.Y.Z" (leído por lib/versions.sh para detectar la versión del menú
# instalado). Al subir VERSION, actualiza el marcador en la misma
# revisión: el saneador (scripts/prepare-legacy-runtime.sh) no casa esta
# línea, pero CI verifica que coincida con VERSION (tests/unit/test-migrate.sh).
mkdir -p /usr/local/bin
cat > /usr/local/bin/menu <<'EOF_MENU'
#!/bin/bash
# hextunnel-version: 1.1.0

# Detecta si el certificado activo es real (Let's Encrypt) o autofirmado
if [ -f /etc/xray/cert_type ] && grep -q "letsencrypt" /etc/xray/cert_type; then
    XRAY_INSECURE="0"
else
    XRAY_INSECURE="1"
fi
if [ "$XRAY_INSECURE" = "1" ]; then
    INSECURE_PARAM="&allowInsecure=1"
else
    INSECURE_PARAM=""
fi

# Modern Color Palette
RED='\033[1;31m'
GREEN='\033[1;32m'
YELLOW='\033[1;33m'
BLUE='\033[1;34m'
CYAN='\033[1;36m'
MAGENTA='\033[1;35m'
WHITE='\033[1;37m'
NC='\033[0m' # No Color
BOLD='\033[1m'

DOMAIN=$(cat /etc/deekayvpn/domain.txt 2>/dev/null || curl -4 -s --max-time 2 https://ipv4.icanhazip.com)
SLIPSTREAM_DOMAIN=$(cat /etc/deekayvpn/slipstream_domain.txt 2>/dev/null || echo "No configurado")

HYST_CONFIG="/etc/hysteria1/config.json"
HYST_USER_DB="/etc/hysteria1/users.txt"
touch "$HYST_USER_DB" 2>/dev/null || true

HYST2_CONFIG="/etc/hysteria2/config.json"
HYST2_USER_DB="/etc/hysteria2/users.txt"
HYST2_PORT="${HYST2_PORT:-36713}"
touch "$HYST2_USER_DB" 2>/dev/null || true
ZIVPN_CONFIG="/etc/zivpn/config.json"
ZIVPN_USER_DB="/etc/zivpn/users.txt"
SSH_LIMIT_DB="/etc/deekayvpn/ssh_limits.txt"
mkdir -p /etc/deekayvpn 2>/dev/null || true
touch "$SSH_LIMIT_DB" 2>/dev/null || true

# --- Utility Functions ---
# --- Panel helpers (Worker A: auditoria Porno-OS) ---
valid_username() { [[ "$1" =~ ^[A-Za-z][A-Za-z0-9_.-]{2,31}$ ]]; }
valid_days() { [[ "$1" =~ ^[0-9]+$ ]] && (( $1 > 0 )); }
valid_domain() { [[ "$1" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]] && [[ "$1" != *..* ]]; }
SSH_LIMIT_TSV="/etc/hextunnel/ssh-limits.tsv"
SSH_REGISTRY="/etc/deekayvpn/ssh_accounts.txt"
is_protected_user() {
  local u="$1"
  [[ "$u" == "root" || "$u" == "ubuntu" ]] && return 0
  [[ -n "${SUDO_USER:-}" && "$u" == "$SUDO_USER" ]] && return 0
  [[ -n "${USER:-}" && "$u" == "$USER" ]] && return 0
  [[ "$u" == "$(whoami 2>/dev/null)" ]] && return 0
  return 1
}
ssh_limit_get() {
  local u="$1" v=""
  if [[ -f "$SSH_LIMIT_TSV" ]]; then
    v=$(awk -F'\t' -v u="$u" '$1==u{print $2; exit}' "$SSH_LIMIT_TSV" 2>/dev/null || true)
  fi
  if [[ -z "$v" && -f "$SSH_LIMIT_DB" ]]; then
    v=$(awk -v u="$u" '$1==u{print $2; exit}' "$SSH_LIMIT_DB" 2>/dev/null || true)
  fi
  printf '%s' "$v"
}
ssh_limit_set() {
  local u="$1" limit="$2" tmp=""
  if ! [[ "$limit" =~ ^[0-9]+$ ]] || (( limit <= 0 )); then ssh_limit_del "$u"; return 0; fi
  mkdir -p /etc/hextunnel /etc/deekayvpn 2>/dev/null || true
  tmp=$(mktemp /tmp/ssh-limits.XXXXXX) || return 1
  if [[ -f "$SSH_LIMIT_TSV" ]]; then
    awk -F'\t' -v u="$u" '$1!=u' "$SSH_LIMIT_TSV" > "$tmp" 2>/dev/null || true
  else
    : > "$tmp"
  fi
  printf '%s\t%s\n' "$u" "$limit" >> "$tmp"
  mv "$tmp" "$SSH_LIMIT_TSV" 2>/dev/null || { rm -f "$tmp"; return 1; }
  chmod 600 "$SSH_LIMIT_TSV" 2>/dev/null || true
  tmp=$(mktemp /tmp/ssh_limits.XXXXXX) || return 1
  if [[ -f "$SSH_LIMIT_DB" ]]; then
    awk -v u="$u" '$1!=u' "$SSH_LIMIT_DB" > "$tmp" 2>/dev/null || true
  else
    : > "$tmp"
  fi
  printf '%s %s\n' "$u" "$limit" >> "$tmp"
  mv "$tmp" "$SSH_LIMIT_DB" 2>/dev/null || { rm -f "$tmp"; return 1; }
  chmod 600 "$SSH_LIMIT_DB" 2>/dev/null || true
  return 0
}
ssh_limit_del() {
  local u="$1" tmp=""
  if [[ -f "$SSH_LIMIT_TSV" ]]; then
    tmp=$(mktemp /tmp/ssh-limits.XXXXXX) || return 1
    awk -F'\t' -v u="$u" '$1!=u' "$SSH_LIMIT_TSV" > "$tmp" 2>/dev/null || true
    mv "$tmp" "$SSH_LIMIT_TSV" 2>/dev/null || rm -f "$tmp"
  fi
  if [[ -f "$SSH_LIMIT_DB" ]]; then
    tmp=$(mktemp /tmp/ssh_limits.XXXXXX) || return 1
    awk -v u="$u" '$1!=u' "$SSH_LIMIT_DB" > "$tmp" 2>/dev/null || true
    mv "$tmp" "$SSH_LIMIT_DB" 2>/dev/null || rm -f "$tmp"
  fi
  return 0
}
ssh_registry_add() {
  local u="$1"
  mkdir -p /etc/deekayvpn 2>/dev/null || true
  touch "$SSH_REGISTRY" 2>/dev/null || return 1
  chmod 600 "$SSH_REGISTRY" 2>/dev/null || true
  grep -qxF -- "$u" "$SSH_REGISTRY" 2>/dev/null || printf '%s\n' "$u" >> "$SSH_REGISTRY"
  return 0
}
ssh_registry_del() {
  local u="$1" tmp=""
  [[ -f "$SSH_REGISTRY" ]] || return 0
  tmp=$(mktemp /tmp/ssh_accounts.XXXXXX) || return 1
  grep -vxF -- "$u" "$SSH_REGISTRY" > "$tmp" 2>/dev/null || true
  mv "$tmp" "$SSH_REGISTRY" 2>/dev/null || rm -f "$tmp"
  chmod 600 "$SSH_REGISTRY" 2>/dev/null || true
  return 0
}
ssh_count_online() {
  ps -eo args= 2>/dev/null | awk -v u="$1" '{ line=$0; sub(/^[[:space:]]+/, "", line); if (index(line, "sshd: " u "@") == 1) n++ } END { print n+0 }'
}

# --- Límites por protocolo (ACC-H7) ---
# Almacén canónico: un TSV por protocolo en /etc/hextunnel/, modo 600,
# formato `usuario<TAB>máximo` (0 o ausente = sin límite). SSH conserva
# ssh-limits.tsv. Trojan vive en la configuración Xray (inbound
# "trojan-ws" en /etc/xray/config.json, registro /etc/xray/trojan.txt):
# comparte xray-limits.tsv y su detección. Crear agrega la fila con el
# máximo por defecto 1; eliminar la quita.
XRAY_LIMIT_TSV="/etc/hextunnel/xray-limits.tsv"
HYST_LIMIT_TSV="/etc/hextunnel/hysteria-limits.tsv"
HYST2_LIMIT_TSV="/etc/hextunnel/hysteria2-limits.tsv"
ZIVPN_LIMIT_TSV="/etc/hextunnel/zivpn-limits.tsv"
HEXTUNNEL_LIMITS_LOCK="/run/lock/hextunnel-limits.lock"

proto_limit_get() {
  local tsv="$1" u="$2" v=""
  [[ -f "$tsv" ]] || { printf '%s' ""; return 0; }
  v=$(awk -F'\t' -v u="$u" '$1==u{print $2; exit}' "$tsv" 2>/dev/null || true)
  printf '%s' "$v"
}
proto_limit_set() {
  local tsv="$1" u="$2" limit="$3" tmp="" _rc=0
  if ! [[ "$limit" =~ ^[0-9]+$ ]] || (( limit <= 0 )); then proto_limit_del "$tsv" "$u"; return 0; fi
  mkdir -p "$(dirname "$tsv")" 2>/dev/null || true
  tmp=$(mktemp "${tsv}.XXXXXX") || return 1
  (
    flock -w 10 9 || exit 1
    if [[ -f "$tsv" ]]; then
      awk -F'\t' -v u="$u" '$1!=u' "$tsv" > "$tmp" 2>/dev/null || true
    else
      : > "$tmp"
    fi
    printf '%s\t%s\n' "$u" "$limit" >> "$tmp"
    mv "$tmp" "$tsv" 2>/dev/null || { rm -f "$tmp"; exit 1; }
    chmod 600 "$tsv" 2>/dev/null || true
  ) 9>"$HEXTUNNEL_LIMITS_LOCK"
  _rc=$?
  rm -f "$tmp" 2>/dev/null || true
  return "$_rc"
}
proto_limit_del() {
  local tsv="$1" u="$2" tmp="" _rc=0
  [[ -f "$tsv" ]] || return 0
  tmp=$(mktemp "${tsv}.XXXXXX") || return 1
  (
    flock -w 10 9 || exit 1
    awk -F'\t' -v u="$u" '$1!=u' "$tsv" > "$tmp" 2>/dev/null || true
    mv "$tmp" "$tsv" 2>/dev/null || rm -f "$tmp"
  ) 9>"$HEXTUNNEL_LIMITS_LOCK"
  _rc=$?
  rm -f "$tmp" 2>/dev/null || true
  return "$_rc"
}
xray_limit_get() { proto_limit_get "$XRAY_LIMIT_TSV" "$1"; }
xray_limit_set() { proto_limit_set "$XRAY_LIMIT_TSV" "$1" "$2"; }
xray_limit_del() { proto_limit_del "$XRAY_LIMIT_TSV" "$1"; }
hysteria_limit_get() { proto_limit_get "$HYST_LIMIT_TSV" "$1"; }
hysteria_limit_set() { proto_limit_set "$HYST_LIMIT_TSV" "$1" "$2"; }
hysteria_limit_del() { proto_limit_del "$HYST_LIMIT_TSV" "$1"; }
hysteria2_limit_get() { proto_limit_get "$HYST2_LIMIT_TSV" "$1"; }
hysteria2_limit_set() { proto_limit_set "$HYST2_LIMIT_TSV" "$1" "$2"; }
hysteria2_limit_del() { proto_limit_del "$HYST2_LIMIT_TSV" "$1"; }
zivpn_limit_get() { proto_limit_get "$ZIVPN_LIMIT_TSV" "$1"; }
zivpn_limit_set() { proto_limit_set "$ZIVPN_LIMIT_TSV" "$1" "$2"; }
zivpn_limit_del() { proto_limit_del "$ZIVPN_LIMIT_TSV" "$1"; }

# --- Bloqueo por archivo de configuración (ACC-H2) ---
# El bloqueo se toma con hextunnel_lock_acquire y se libera SIEMPRE al
# salir de la función que lo tomó, mediante una trampa RETURN puesta por
# esa función justo después de adquirirlo. Nunca se anida un bloqueo del
# mismo archivo; el bloqueo de límites es un archivo distinto.
hextunnel_lock_acquire() {
  local lock="$1"
  [[ -z "${HEXTUNNEL_LOCK_FD:-}" ]] || return 1
  exec {HEXTUNNEL_LOCK_FD}>"$lock" 2>/dev/null || return 1
  flock -w 30 "$HEXTUNNEL_LOCK_FD" 2>/dev/null || {
    exec {HEXTUNNEL_LOCK_FD}>&- 2>/dev/null || true
    unset HEXTUNNEL_LOCK_FD
    return 1
  }
  return 0
}
hextunnel_lock_release() {
  [[ -n "${HEXTUNNEL_LOCK_FD:-}" ]] || return 0
  exec {HEXTUNNEL_LOCK_FD}>&- 2>/dev/null || true
  unset HEXTUNNEL_LOCK_FD
  return 0
}

# --- Escrituras atómicas de configuración (ACC-H2) ---
# Patrón: mktemp en el MISMO directorio que el destino + validación +
# mv atómico (mismo sistema de archivos). La versión anterior queda en
# <destino>.backup; si la instalación falla, se restaura .backup y no se
# reinicia ningún servicio.
atomic_replace_file() {
  local tmp="$1" dest="$2"
  [[ -n "$tmp" && -n "$dest" && -f "$tmp" ]] || return 1
  if [[ -e "$dest" ]]; then
    cp -p "$dest" "$dest.backup" 2>/dev/null || return 1
  fi
  if mv -f "$tmp" "$dest" 2>/dev/null; then
    chmod 600 "$dest" 2>/dev/null || true
    return 0
  fi
  if [[ -e "$dest.backup" ]]; then
    cp -p "$dest.backup" "$dest" 2>/dev/null || true
  fi
  return 1
}
atomic_install_json() {
  # atomic_install_json <tmp> <dest> [1=validar con xray]
  local tmp="$1" dest="$2" test_xray="${3:-0}"
  jq -e . "$tmp" >/dev/null 2>&1 || { rm -f "$tmp"; return 1; }
  if [[ "$test_xray" == 1 ]]; then
    [[ -x /usr/local/bin/xray ]] || { rm -f "$tmp"; return 1; }
    /usr/local/bin/xray run -test -config "$tmp" >/dev/null 2>&1 || { rm -f "$tmp"; return 1; }
  fi
  atomic_replace_file "$tmp" "$dest"
}
atomic_install_db() {
  # atomic_install_db <tmp> <dest> — valida BD de 3 campos
  # (usuario secreto expiración YYYY-MM-DD) y luego instala atómicamente.
  local tmp="$1" dest="$2"
  awk 'NF && NF != 3 {exit 1} NF==3 && $3 !~ /^[0-9]{4}-[0-9]{2}-[0-9]{2}$/ {exit 1}' "$tmp" 2>/dev/null || { rm -f "$tmp"; return 1; }
  atomic_replace_file "$tmp" "$dest"
}
atomic_append_db() {
  # atomic_append_db <db> <línea> — agrega <línea> a <db> atómicamente.
  local db="$1" line="$2" tmp=""
  tmp=$(mktemp "${db}.XXXXXX.txt") || return 1
  if [[ -s "$db" ]]; then
    cat "$db" > "$tmp" 2>/dev/null || { rm -f "$tmp"; return 1; }
  else
    : > "$tmp"
  fi
  printf '%s\n' "$line" >> "$tmp"
  atomic_install_db "$tmp" "$db"
}
atomic_remove_db_line() {
  # atomic_remove_db_line <db> <n> — quita la línea <n> de <db> atómicamente.
  local db="$1" n="$2" tmp=""
  tmp=$(mktemp "${db}.XXXXXX.txt") || return 1
  awk -v id="$n" 'NR != id' "$db" > "$tmp" 2>/dev/null || { rm -f "$tmp"; return 1; }
  atomic_install_db "$tmp" "$db"
}
atomic_remove_db_user() {
  # atomic_remove_db_user <db> <usuario> — quita las líneas de <usuario>.
  local db="$1" u="$2" tmp=""
  tmp=$(mktemp "${db}.XXXXXX.txt") || return 1
  awk -v u="$u" '$1 != u' "$db" > "$tmp" 2>/dev/null || { rm -f "$tmp"; return 1; }
  atomic_install_db "$tmp" "$db"
}
atomic_update_db_line_expiry() {
  # atomic_update_db_line_expiry <db> <n> <nueva-expiración> — cambia el
  # campo 3 (expiración) de la línea <n> atómicamente.
  local db="$1" n="$2" e="$3" tmp=""
  tmp=$(mktemp "${db}.XXXXXX.txt") || return 1
  awk -v id="$n" -v e="$e" 'NR==id{$3=e}1' "$db" > "$tmp" 2>/dev/null || { rm -f "$tmp"; return 1; }
  atomic_install_db "$tmp" "$db"
}
atomic_update_db_user_expiry() {
  # atomic_update_db_user_expiry <db> <usuario> <nueva-expiración>
  local db="$1" u="$2" e="$3" tmp=""
  tmp=$(mktemp "${db}.XXXXXX.txt") || return 1
  awk -v u="$u" -v e="$e" '$1==u{$3=e}1' "$db" > "$tmp" 2>/dev/null || { rm -f "$tmp"; return 1; }
  atomic_install_db "$tmp" "$db"
}

# --- Respaldos automáticos antes de mutar cuentas (ítem 5) ---
# backup_snapshot_quiet: el mismo respaldo tar.gz verificado que
# backup_snapshot(), pero sin mensajes ni pausa, para usarlo antes de
# cada alta/baja/extensión. Imprime la ruta del respaldo en stdout.
# HEXTUNNEL_BACKUP_DIR permite redirigir el destino (pruebas); por
# defecto /root. Restaurar con:
#   tar -xzf /root/hextunnel_backup_<fecha>.tar.gz -C /
# y luego reiniciar los servicios (ver restore_snapshot).
backup_snapshot_quiet() {
  local out="${HEXTUNNEL_BACKUP_DIR:-/root}/hextunnel_backup_$(date +%Y%m%d%H%M%S).tar.gz"
  local -a dirs=()
  local d
  for d in /etc/ssh /etc/stunnel /etc/squid /etc/hysteria /etc/hysteria1 /etc/hysteria2 /etc/zivpn /etc/slowdns /etc/deekayvpn /etc/systemd/system/ws-proxy@.service /etc/xray; do
    [[ -e "$d" ]] && dirs+=("$d")
  done
  if tar -czf "$out" "${dirs[@]}" 2>/dev/null && tar -tzf "$out" >/dev/null 2>&1; then
    printf '%s' "$out"
    return 0
  fi
  rm -f "$out"
  return 1
}

# --- Conteo Xray reciente (monitor y verificador de límites) ---
# XRAY-COUNT-AWK-BEGIN
# El programa awk siguiente es la ÚNICA forma de contar conexiones Xray
# recientes: misma fuente (/var/log/xray/access.log) y misma ventana
# (últimos 15 min) en el monitor (online_users) y en el verificador de
# límites (/usr/local/bin/xray-limit-check). Debe ser idéntico en ambos
# sitios; tests/unit/test-legacy-limits.sh lo comprueba.
XRAY_COUNT_AWK='
  $1 >= cutoff && /accepted/ {
    email=""
    for (i=NF; i>=1; i--) { if ($i ~ /^\[.*\]$/) { email=$i; break } }
    if (email != "") { gsub(/[\[\]]/, "", email); count[email]++ }
  }
  END { for (e in count) print e "\t" count[e] }
'
# XRAY-COUNT-AWK-END
xray_recent_counts() {
  # xray_recent_counts [log] — imprime "usuario<TAB>conexiones" por cada
  # usuario visto en los últimos 15 min en el log de acceso de Xray.
  local log="${1:-/var/log/xray/access.log}" cutoff=""
  [[ -f "$log" ]] || return 0
  cutoff=$(date -d '15 minutes ago' '+%Y-%m-%dT%H:%M:%S' 2>/dev/null || date '+%Y-%m-%dT%H:%M:%S')
  tail -n 20000 "$log" 2>/dev/null | awk -v cutoff="$cutoff" "$XRAY_COUNT_AWK"
}
xray_recent_count() {
  # xray_recent_count <usuario> [log] — conexiones vistas en 15 min.
  local u="$1" log="${2:-/var/log/xray/access.log}" n=""
  n=$(xray_recent_counts "$log" | awk -F'\t' -v u="$u" '$1==u{print $2; exit}')
  printf '%s' "${n:-0}"
}

# --- Reinicio Xray (ACC-L4) ---
# NOTA ACC-L4 (recarga Xray): Xray-core NO admite recarga de configuración
# sin reiniciar. Evidencia: el instalador fija XRAY_VER=v26.3.27 y
# update_xray_core actualiza a v26.5.9; en AMBAS versiones, main/run.go de
# Xray-core solo atrapa SIGINT y SIGTERM
#   (signal.Notify(osSignals, os.Interrupt, syscall.SIGTERM))
# y no hay ningún manejador de SIGHUP: enviar SIGHUP MATARÍA el proceso
# (disposición por defecto de Go), no recargaría la configuración. El
# árbol tampoco configura la API gRPC de Xray, así que no hay alta/baja
# de usuarios en vivo. Por eso add/del de Xray SIGUEN reiniciando, pero
# solo cuando algo cambió de verdad (nunca con protocolo inválido o sin
# creación) y con aviso si el reinicio falla. Lo mismo vale para
# sing-box (Hysteria v1), Hysteria 2 y ZiVPN: ninguno expone recarga.
xray_service_restart() {
  if systemctl restart xray 2>/dev/null; then
    return 0
  fi
  echo -e "${YELLOW}Advertencia: xray no se reinició; revisa 'systemctl status xray'. La configuración nueva quedó guardada pero no aplicada.${NC}"
  return 1
}

prompt_conn_limit() {
  # prompt_conn_limit <etiqueta> [defecto] — pregunta el límite y lo deja
  # en PROMPT_CONN_LIMIT (0 = sin límite). Devuelve 0 si es válido.
  local label="$1" def="${2:-1}" v=""
  read -rp " $label [${def}, 0 = sin límite]: " v
  v="$(printf '%s' "$v" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
  [[ -z "$v" ]] && v="$def"
  [[ "$v" =~ ^[0-9]+$ ]] || return 1
  PROMPT_CONN_LIMIT="$v"
  return 0
}

# --- Entrada visible de secretos (regla de Pedro 2026-12-01) ---
# En el menú/panel NADA se oculta: los secretos se escriben VIENDO lo que
# se teclea (read sin -s) y se confirman escribiéndolos dos veces.
confirm_secret() {
  # confirm_secret <valor> <etiqueta> — pide escribir el valor otra vez
  # (visible) y comprueba que coincida. Devuelve 0 si coincide.
  local _expected="$1" _label="$2" _typed=""
  read -rp " Confirma ${_label}: " _typed
  if [[ "$_typed" != "$_expected" ]]; then
    echo -e "${RED}Error: no coincide con lo escrito antes.${NC}"
    return 1
  fi
  return 0
}

migrate_legacy_dbs() {
  local marker="/etc/deekayvpn/.db3_migrated" db tmp malformed
  [[ -f "$marker" ]] && return 0
  for db in "$HYST_USER_DB" "$ZIVPN_USER_DB"; do
    [[ -f "$db" ]] || continue
    tmp=$(mktemp /tmp/db3mig.XXXXXX) || continue
    malformed=$(awk 'NF!=2 && NF!=3{c++} END{print c+0}' "$db" 2>/dev/null || echo 0)
    awk 'NF==2{print $1, $1, $2; next} {print}' "$db" > "$tmp" 2>/dev/null
    if [[ "$malformed" != "0" ]]; then
      echo -e "${YELLOW}Advertencia: $db tiene $malformed línea(s) con formato inválido; se dejaron tal cual.${NC}"
    fi
    mv "$tmp" "$db" 2>/dev/null || rm -f "$tmp"
    chmod 600 "$db" 2>/dev/null || true
  done
  if [[ -f /etc/hysteria/users.txt && -s /etc/hysteria/users.txt ]]; then
    touch "$HYST_USER_DB" 2>/dev/null || true
    while read -r f1 f2 f3; do
      [[ -z "$f1" ]] && continue
      if [[ -n "$f3" ]]; then
        awk -v u="$f1" '$1==u{found=1} END{exit !found}' "$HYST_USER_DB" 2>/dev/null || printf '%s %s %s\n' "$f1" "$f2" "$f3" >> "$HYST_USER_DB"
      elif [[ -n "$f2" ]]; then
        awk -v u="$f1" '$1==u{found=1} END{exit !found}' "$HYST_USER_DB" 2>/dev/null || printf '%s %s %s\n' "$f1" "$f1" "$f2" >> "$HYST_USER_DB"
      fi
    done < /etc/hysteria/users.txt
    chmod 600 "$HYST_USER_DB" 2>/dev/null || true
  fi
  touch "$marker" 2>/dev/null || true
  return 0
}
migrate_legacy_dbs
server_ip() { curl -4 -s --max-time 2 https://ipv4.icanhazip.com 2>/dev/null || hostname -I | awk '{print $1}'; }
cpu_count() { nproc 2>/dev/null || echo "1"; }
ram_percent() { free 2>/dev/null | awk '/Mem:/ { if ($2>0) printf "%.1f%%", ($3/$2)*100; else print "0.0%" }'; }
cpu_percent() { top -bn1 2>/dev/null | awk -F',' '/Cpu\(s\)/ { gsub("%us","",$1); gsub(" ","",$1); split($1,a,":"); if (a[2] == "") print "0.0%"; else printf "%.1f%%", a[2]+0 }'; }
buffer_mem() { free -m 2>/dev/null | awk '/Mem:/ {print $6 "M"}'; }

server_status() {
  local ok=0
  for s in ssh stunnel4 squid nginx server-sldns hysteria-server hysteria2-server ws-proxy@10080 xray slipstream danted dnsdist; do
    systemctl is-active --quiet "$s" 2>/dev/null && ok=$((ok+1))
  done
  [ "$ok" -ge 4 ] && echo -e "${GREEN}EN LÍNEA${NC}" || echo -e "${RED}PROBLEMAS DETECTADOS${NC}"
}
pause_return() { echo; read -rp "Presiona ENTER para volver... " _; }

# --- ZIVPN MANAGEMENT FUNCTIONS ---
add_zivpn() {
  local new_pass days exp_date _ztmp _snap _limit
  echo -e "\n${YELLOW}AGREGAR USUARIO ZIVPN${NC}"
  read -rp " Ingresa Contraseña: " new_pass
  if [[ -z "$new_pass" ]]; then echo -e "${RED}Error: La contraseña no puede estar vacía.${NC}"; pause_return; return; fi
  if (( ${#new_pass} < 4 || ${#new_pass} > 64 )); then echo -e "${RED}Error: La contraseña debe tener entre 4 y 64 caracteres.${NC}"; pause_return; return; fi
  if [[ "$new_pass" =~ [[:space:]] ]]; then echo -e "${RED}Error: La contraseña no puede contener espacios.${NC}"; pause_return; return; fi
  if ! confirm_secret "$new_pass" "la contraseña"; then pause_return; return; fi
  if awk -v p="$new_pass" '$1 == p {found=1} END {exit !found}' "$ZIVPN_USER_DB" 2>/dev/null; then
    echo -e "\n${RED}Error: Contraseña ya existe!${NC}"
    pause_return; return
  fi
  read -rp " Validez (Dias): " days
  if ! valid_days "$days"; then echo -e "${RED}Error: Días inválidos (número mayor que 0).${NC}"; pause_return; return; fi
  if ! prompt_conn_limit "Límite de conexiones" 1; then echo -e "${RED}Error: Límite inválido.${NC}"; pause_return; return; fi
  _limit="$PROMPT_CONN_LIMIT"
  exp_date=$(date -d "+${days} days" +"%Y-%m-%d") || { echo -e "${RED}Error: no se pudo calcular la expiración.${NC}"; pause_return; return; }
  hextunnel_lock_acquire /run/lock/zivpn-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de ZiVPN (otro proceso la está usando).${NC}"; pause_return; return; }
  trap 'hextunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  _ztmp=$(mktemp "${ZIVPN_CONFIG}.XXXXXX.json") || { echo -e "${RED}Error: no se pudo crear el archivo temporal.${NC}"; pause_return; return; }
  if jq --arg p "$new_pass" '.auth.config += [$p]' "$ZIVPN_CONFIG" > "$_ztmp" 2>/dev/null && atomic_install_json "$_ztmp" "$ZIVPN_CONFIG"; then
    if atomic_append_db "$ZIVPN_USER_DB" "$new_pass $new_pass $exp_date"; then
      zivpn_limit_set "$new_pass" "$_limit"
      systemctl restart zivpn.service 2>/dev/null || echo -e "${YELLOW}Advertencia: no se pudo reiniciar zivpn; la cuenta quedó guardada pero el servicio no la ha cargado.${NC}"
      echo -e "\n${GREEN}✔ Usuario ZiVPN agregado. Expira: $exp_date${NC}"
    else
      cp -p "$ZIVPN_CONFIG.backup" "$ZIVPN_CONFIG" 2>/dev/null || true
      echo -e "${RED}Error: no se pudo actualizar la base de usuarios de ZiVPN; se restauró la configuración anterior.${NC}"
    fi
  else
    rm -f "$_ztmp"
    echo -e "${RED}Error: no se pudo actualizar la configuración de ZiVPN (se conserva la anterior).${NC}"
  fi
  pause_return
}

del_zivpn() {
  local del_id del_pass total _ztmp _snap
  [[ -s "$ZIVPN_USER_DB" ]] || { echo -e "${RED}No hay usuarios ZiVPN.${NC}"; pause_return; return; }
  awk '{print " [" NR "] Contraseña: " $1 " | Exp: " $3}' "$ZIVPN_USER_DB"
  read -rp " ID a eliminar: " del_id
  [[ "$del_id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  total=$(wc -l < "$ZIVPN_USER_DB")
  (( del_id >= 1 && del_id <= total )) || { echo -e "${RED}ID fuera de rango.${NC}"; pause_return; return; }
  del_pass=$(awk -v id="$del_id" 'NR==id{print $1}' "$ZIVPN_USER_DB")
  hextunnel_lock_acquire /run/lock/zivpn-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de ZiVPN.${NC}"; pause_return; return; }
  trap 'hextunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  _ztmp=$(mktemp "${ZIVPN_CONFIG}.XXXXXX.json") || { echo -e "${RED}Error: no se pudo crear el archivo temporal.${NC}"; pause_return; return; }
  if jq --arg p "$del_pass" '.auth.config |= map(select(. != $p))' "$ZIVPN_CONFIG" > "$_ztmp" 2>/dev/null && atomic_install_json "$_ztmp" "$ZIVPN_CONFIG"; then
    if atomic_remove_db_line "$ZIVPN_USER_DB" "$del_id"; then
      zivpn_limit_del "$del_pass"
      systemctl restart zivpn.service 2>/dev/null || echo -e "${YELLOW}Advertencia: no se pudo reiniciar zivpn; el usuario quedó eliminado de la configuración pero el servicio no lo ha aplicado.${NC}"
      echo -e "${GREEN}✔ Usuario ZiVPN eliminado.${NC}"
    else
      cp -p "$ZIVPN_CONFIG.backup" "$ZIVPN_CONFIG" 2>/dev/null || true
      echo -e "${RED}Error: no se pudo actualizar la base de usuarios de ZiVPN; se restauró la configuración anterior.${NC}"
    fi
  else
    rm -f "$_ztmp"
    echo -e "${RED}Error: no se pudo actualizar la configuración de ZiVPN (se conserva la anterior).${NC}"
  fi
  pause_return
}

extend_zivpn() {
  local ext_id ext_pass ext_days current_exp base new_exp total _snap
  [[ -s "$ZIVPN_USER_DB" ]] || { echo -e "${RED}No hay usuarios ZiVPN.${NC}"; pause_return; return; }
  awk '{print " [" NR "] Contraseña: " $1 " | Exp: " $3}' "$ZIVPN_USER_DB"
  read -rp " ID a extender: " ext_id
  [[ "$ext_id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  total=$(wc -l < "$ZIVPN_USER_DB")
  (( ext_id >= 1 && ext_id <= total )) || { echo -e "${RED}ID fuera de rango.${NC}"; pause_return; return; }
  ext_pass=$(awk -v id="$ext_id" 'NR==id{print $1}' "$ZIVPN_USER_DB")
  current_exp=$(awk -v id="$ext_id" 'NR==id{print $3}' "$ZIVPN_USER_DB")
  read -rp " Días a Agregar: " ext_days
  if ! valid_days "$ext_days"; then echo -e "${RED}Error: Días inválidos (número mayor que 0).${NC}"; pause_return; return; fi
  base="$(date +%Y-%m-%d)"
  if [[ -n "$current_exp" && "$current_exp" > "$base" ]]; then base="$current_exp"; fi
  new_exp=$(date -d "$base +$ext_days days" +%Y-%m-%d) || { echo -e "${RED}Error: no se pudo calcular la nueva expiración.${NC}"; pause_return; return; }
  hextunnel_lock_acquire /run/lock/zivpn-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de ZiVPN.${NC}"; pause_return; return; }
  trap 'hextunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  if atomic_update_db_line_expiry "$ZIVPN_USER_DB" "$ext_id" "$new_exp"; then
    echo -e "${GREEN}✔ Extendido Exitosamente.${NC}\nNueva Expiración: $new_exp"
  else
    echo -e "${RED}Error: no se pudo extender la cuenta.${NC}"
  fi
  pause_return
}

list_zivpn() {
  local today total_active total
  today="$(date +%Y-%m-%d)"
  echo -e "\n${YELLOW}USUARIOS ZIVPN${NC}"
  if [[ ! -s "$ZIVPN_USER_DB" ]]; then echo "  (sin usuarios)"; pause_return; return; fi
  awk '{print " [" NR "] Contraseña: " $2 " | Exp: " $3}' "$ZIVPN_USER_DB"
  total_active=$(awk -v d="$today" '$3 >= d {c++} END {print c+0}' "$ZIVPN_USER_DB" 2>/dev/null || echo 0)
  total=$(wc -l < "$ZIVPN_USER_DB")
  echo -e " Total Usuarios Activos: ${YELLOW}${total_active}${NC} de ${total}"
  pause_return
}


# --- HYSTERIA MANAGEMENT FUNCTIONS ---
add_hysteria() {
  local new_pass days exp_date _ztmp _snap _limit
  echo -e "\n${YELLOW}AGREGAR USUARIO HYSTERIA${NC}"
  read -rp " Ingresa Contraseña/Cadena de Auth: " new_pass
  if [[ -z "$new_pass" ]]; then echo -e "${RED}Error: La contraseña no puede estar vacía.${NC}"; pause_return; return; fi
  if (( ${#new_pass} < 4 || ${#new_pass} > 64 )); then echo -e "${RED}Error: La contraseña debe tener entre 4 y 64 caracteres.${NC}"; pause_return; return; fi
  if [[ "$new_pass" =~ [[:space:]] ]]; then echo -e "${RED}Error: La contraseña no puede contener espacios.${NC}"; pause_return; return; fi
  if ! confirm_secret "$new_pass" "la contraseña"; then pause_return; return; fi
  if awk -v p="$new_pass" '$1 == p {found=1} END {exit !found}' "$HYST_USER_DB" 2>/dev/null; then
    echo -e "\n${RED}Error: Contraseña ya existe!${NC}"
    pause_return; return
  fi
  read -rp " Validez (Días): " days
  if ! valid_days "$days"; then echo -e "${RED}Error: Días inválidos (número mayor que 0).${NC}"; pause_return; return; fi
  if ! prompt_conn_limit "Límite de conexiones" 1; then echo -e "${RED}Error: Límite inválido.${NC}"; pause_return; return; fi
  _limit="$PROMPT_CONN_LIMIT"
  exp_date=$(date -d "+${days} days" +"%Y-%m-%d") || { echo -e "${RED}Error: no se pudo calcular la expiración.${NC}"; pause_return; return; }
  hextunnel_lock_acquire /run/lock/hysteria-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de Hysteria.${NC}"; pause_return; return; }
  trap 'hextunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  _ztmp=$(mktemp "${HYST_CONFIG}.XXXXXX.json") || { echo -e "${RED}Error: no se pudo crear el archivo temporal.${NC}"; pause_return; return; }
  if jq --arg p "$new_pass" '.inbounds[0].users += [{"auth_str": $p}]' "$HYST_CONFIG" > "$_ztmp" 2>/dev/null && atomic_install_json "$_ztmp" "$HYST_CONFIG"; then
    if atomic_append_db "$HYST_USER_DB" "$new_pass $new_pass $exp_date"; then
      hysteria_limit_set "$new_pass" "$_limit"
      systemctl restart hysteria-server 2>/dev/null || echo -e "${YELLOW}Advertencia: no se pudo reiniciar hysteria; la cuenta quedó guardada pero el servicio no la ha cargado.${NC}"
      echo -e "\n${GREEN}✔ Usuario Hysteria agregado. Expira: $exp_date${NC}"
    else
      cp -p "$HYST_CONFIG.backup" "$HYST_CONFIG" 2>/dev/null || true
      echo -e "${RED}Error: no se pudo actualizar la base de usuarios de Hysteria; se restauró la configuración anterior.${NC}"
    fi
  else
    rm -f "$_ztmp"
    echo -e "${RED}Error: no se pudo actualizar la configuración de Hysteria (se conserva la anterior).${NC}"
  fi
  pause_return
}

del_hysteria() {
  local del_id del_pass total _ztmp _snap
  [[ -s "$HYST_USER_DB" ]] || { echo -e "${RED}No hay usuarios Hysteria.${NC}"; pause_return; return; }
  awk '{print " [" NR "] Contraseña: " $1 " | Exp: " $3}' "$HYST_USER_DB"
  read -rp " ID a eliminar: " del_id
  [[ "$del_id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  total=$(wc -l < "$HYST_USER_DB")
  (( del_id >= 1 && del_id <= total )) || { echo -e "${RED}ID fuera de rango.${NC}"; pause_return; return; }
  del_pass=$(awk -v id="$del_id" 'NR==id{print $1}' "$HYST_USER_DB")
  hextunnel_lock_acquire /run/lock/hysteria-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de Hysteria.${NC}"; pause_return; return; }
  trap 'hextunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  _ztmp=$(mktemp "${HYST_CONFIG}.XXXXXX.json") || { echo -e "${RED}Error: no se pudo crear el archivo temporal.${NC}"; pause_return; return; }
  if jq --arg p "$del_pass" '.inbounds[0].users |= map(select(.auth_str != $p))' "$HYST_CONFIG" > "$_ztmp" 2>/dev/null && atomic_install_json "$_ztmp" "$HYST_CONFIG"; then
    if atomic_remove_db_line "$HYST_USER_DB" "$del_id"; then
      hysteria_limit_del "$del_pass"
      systemctl restart hysteria-server 2>/dev/null || echo -e "${YELLOW}Advertencia: no se pudo reiniciar hysteria; el usuario quedó eliminado de la configuración pero el servicio no lo ha aplicado.${NC}"
      echo -e "${GREEN}✔ Usuario Hysteria eliminado.${NC}"
    else
      cp -p "$HYST_CONFIG.backup" "$HYST_CONFIG" 2>/dev/null || true
      echo -e "${RED}Error: no se pudo actualizar la base de usuarios de Hysteria; se restauró la configuración anterior.${NC}"
    fi
  else
    rm -f "$_ztmp"
    echo -e "${RED}Error: no se pudo actualizar la configuración de Hysteria (se conserva la anterior).${NC}"
  fi
  pause_return
}

extend_hysteria() {
  local ext_id ext_pass ext_days current_exp base new_exp total _snap
  [[ -s "$HYST_USER_DB" ]] || { echo -e "${RED}No hay usuarios Hysteria.${NC}"; pause_return; return; }
  awk '{print " [" NR "] Contraseña: " $1 " | Exp: " $3}' "$HYST_USER_DB"
  read -rp " ID a extender: " ext_id
  [[ "$ext_id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  total=$(wc -l < "$HYST_USER_DB")
  (( ext_id >= 1 && ext_id <= total )) || { echo -e "${RED}ID fuera de rango.${NC}"; pause_return; return; }
  ext_pass=$(awk -v id="$ext_id" 'NR==id{print $1}' "$HYST_USER_DB")
  current_exp=$(awk -v id="$ext_id" 'NR==id{print $3}' "$HYST_USER_DB")
  read -rp " Días a Agregar: " ext_days
  if ! valid_days "$ext_days"; then echo -e "${RED}Error: Días inválidos (número mayor que 0).${NC}"; pause_return; return; fi
  base="$(date +%Y-%m-%d)"
  if [[ -n "$current_exp" && "$current_exp" > "$base" ]]; then base="$current_exp"; fi
  new_exp=$(date -d "$base +$ext_days days" +%Y-%m-%d) || { echo -e "${RED}Error: no se pudo calcular la nueva expiración.${NC}"; pause_return; return; }
  hextunnel_lock_acquire /run/lock/hysteria-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de Hysteria.${NC}"; pause_return; return; }
  trap 'hextunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  if atomic_update_db_line_expiry "$HYST_USER_DB" "$ext_id" "$new_exp"; then
    echo -e "${GREEN}✔ Extendido Exitosamente.${NC}\nNueva Expiración: $new_exp"
  else
    echo -e "${RED}Error: no se pudo extender la cuenta.${NC}"
  fi
  pause_return
}

list_hysteria() {
  local today total_active total
  today="$(date +%Y-%m-%d)"
  echo -e "\n${YELLOW}USUARIOS HYSTERIA${NC}"
  if [[ ! -s "$HYST_USER_DB" ]]; then echo "  (sin usuarios)"; pause_return; return; fi
  awk '{print " [" NR "] Contraseña: " $2 " | Exp: " $3}' "$HYST_USER_DB"
  total_active=$(awk -v d="$today" '$3 >= d {c++} END {print c+0}' "$HYST_USER_DB" 2>/dev/null || echo 0)
  total=$(wc -l < "$HYST_USER_DB")
  echo -e " Total Usuarios Activos: ${YELLOW}${total_active}${NC} de ${total}"
  pause_return
}

speed_hysteria() {
    clear
    echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}"
    echo -e "                 ${BOLD}EDITAR VELOCIDADES SUBIDA/BAJADA${NC}"
    echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}"
    current_up=$(jq -r '.inbounds[0].up_mbps' "$HYST_CONFIG" 2>/dev/null || echo "100")
    current_down=$(jq -r '.inbounds[0].down_mbps' "$HYST_CONFIG" 2>/dev/null || echo "100")
    echo -e " Subida Actual:    ${YELLOW}${current_up} Mbps${NC}"
    echo -e " Bajada Actual:    ${YELLOW}${current_down} Mbps${NC}\n"
    read -rp " Ingresa Nueva Velocidad de Subida (Mbps): " new_up
    read -rp " Ingresa Nueva Velocidad de Bajada (Mbps): " new_down
    if [[ "$new_up" =~ ^[0-9]+$ ]] && [[ "$new_down" =~ ^[0-9]+$ ]]; then
        if [[ "$new_up" == "$current_up" && "$new_down" == "$current_down" ]]; then
            echo -e "\n${YELLOW}Sin cambios: las velocidades ya son esas.${NC}"
        else
            hextunnel_lock_acquire /run/lock/hysteria-config.lock || { echo -e "\n${RED}Error: no se pudo bloquear la configuración de Hysteria.${NC}"; pause_return; return; }
            trap 'hextunnel_lock_release' RETURN
            _htmp=$(mktemp "${HYST_CONFIG}.XXXXXX.json") || { echo -e "\n${RED}Error: no se pudo crear el archivo temporal.${NC}"; pause_return; return; }
            if jq ".inbounds[0].up_mbps = $new_up | .inbounds[0].down_mbps = $new_down" "$HYST_CONFIG" > "$_htmp" 2>/dev/null && atomic_install_json "$_htmp" "$HYST_CONFIG"; then
                systemctl restart hysteria-server 2>/dev/null || echo -e "${YELLOW}Advertencia: no se pudo reiniciar hysteria.${NC}"
                echo -e "\n${GREEN}✔ ¡Velocidades actualizadas exitosamente!${NC}"
            else
                rm -f "$_htmp"
                echo -e "\n${RED}Error: no se pudo actualizar la configuración de Hysteria (se conserva la anterior).${NC}"
            fi
        fi
    else echo -e "\n${RED}Entrada inválida. Solo números.${NC}"; fi
    pause_return
}

change_obfs_hysteria() {
    clear
    echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}"
    echo -e "                 ${BOLD}CAMBIAR OBFS DE HYSTERIA${NC}"
    echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}"
    current_obfs=$(jq -r '.inbounds[0].obfs' "$HYST_CONFIG" 2>/dev/null || echo "HexTunnel")
    echo -e " Obfs Actual: ${YELLOW}${current_obfs}${NC}\n"
    read -rp " Ingresa Nuevo Obfs: " new_obfs
    if [ -n "$new_obfs" ]; then
        if [[ "$new_obfs" == "$current_obfs" ]]; then
            echo -e "\n${YELLOW}Sin cambios: el obfs ya es ese.${NC}"
        else
            hextunnel_lock_acquire /run/lock/hysteria-config.lock || { echo -e "\n${RED}Error: no se pudo bloquear la configuración de Hysteria.${NC}"; pause_return; return; }
            trap 'hextunnel_lock_release' RETURN
            _htmp=$(mktemp "${HYST_CONFIG}.XXXXXX.json") || { echo -e "\n${RED}Error: no se pudo crear el archivo temporal.${NC}"; pause_return; return; }
            if jq --arg o "$new_obfs" '.inbounds[0].obfs = $o' "$HYST_CONFIG" > "$_htmp" 2>/dev/null && atomic_install_json "$_htmp" "$HYST_CONFIG"; then
                systemctl restart hysteria-server 2>/dev/null || echo -e "${YELLOW}Advertencia: no se pudo reiniciar hysteria.${NC}"
                echo -e "\n${GREEN}✔ ¡Obfs actualizado exitosamente a: $new_obfs!${NC}"
            else
                rm -f "$_htmp"
                echo -e "\n${RED}Error: no se pudo actualizar la configuración de Hysteria (se conserva la anterior).${NC}"
            fi
        fi
    else echo -e "\n${RED}Acción cancelada.${NC}"; fi
    pause_return
}

# --- HYSTERIA 2 MANAGEMENT FUNCTIONS ---
print_hysteria2_link() {
  local user="$1" token="$2" encoded_token encoded_obfs insecure
  encoded_token=$(jq -nr --arg v "$token" '$v|@uri')
  encoded_obfs=$(jq -nr --arg v "$(jq -r '.obfs.salamander.password' "$HYST2_CONFIG")" '$v|@uri')
  insecure="1"
  echo "hysteria2://${encoded_token}@${DOMAIN}:${HYST2_PORT}?insecure=${insecure}&sni=${DOMAIN}&obfs=salamander&obfs-password=${encoded_obfs}#${user}-HY2"
}

add_hysteria2() {
    clear
    echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}"
    echo -e "                 ${BOLD}CREAR CUENTA HYSTERIA 2${NC}"
    echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}"
    read -rp " Usuario: " user
    [[ "$user" =~ ^[A-Za-z0-9._-]+$ ]] || { echo -e "\n${RED}Usuario inválido.${NC}"; pause_return; return; }
    if awk -v u="$user" '$1 == u {found=1} END {exit !found}' "$HYST2_USER_DB" 2>/dev/null; then
        echo -e "\n${RED}El usuario ya existe.${NC}"; pause_return; return
    fi
    read -rp " Validez (Días): " days
    [[ "$days" =~ ^[0-9]+$ ]] && [ "$days" -gt 0 ] || { echo -e "\n${RED}Validez inválida.${NC}"; pause_return; return; }
    if ! prompt_conn_limit "Límite de conexiones" 1; then echo -e "\n${RED}Límite inválido.${NC}"; pause_return; return; fi
    _h2_limit="$PROMPT_CONN_LIMIT"

    read -rp " ¿Usar un token/UUID personalizado (ej. el mismo que ya usas en V2Ray)? (y/N): " custom_token_prompt
    if [[ "$custom_token_prompt" =~ ^[Yy]$ ]]; then
        read -rp " Ingresa el token/UUID personalizado: " token
        if [[ -z "$token" ]] || [[ "$token" =~ [[:space:]] ]]; then
            echo -e "\n${RED}Token inválido: no puede estar vacío ni contener espacios.${NC}"; pause_return; return
        fi
        if ! confirm_secret "$token" "el token"; then pause_return; return; fi
        if awk -v t="$token" '$2 == t {found=1} END {exit !found}' "$HYST2_USER_DB" 2>/dev/null; then
            echo -e "\n${RED}Ese token ya está en uso por otro usuario de Hysteria 2.${NC}"; pause_return; return
        fi
    else
        token=$(cat /proc/sys/kernel/random/uuid)
    fi

    exp=$(date -d "+${days} days" +%Y-%m-%d)
    hextunnel_lock_acquire /run/lock/hysteria2-config.lock || { echo -e "\n${RED}Error: no se pudo bloquear la base de Hysteria 2.${NC}"; pause_return; return; }
    trap 'hextunnel_lock_release' RETURN
    _h2_snap=$(backup_snapshot_quiet) || { echo -e "\n${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
    echo -e "Respaldo previo: ${_h2_snap} (restaurar: tar -xzf ${_h2_snap} -C /)"
    if ! atomic_append_db "$HYST2_USER_DB" "$user $token $exp"; then
        echo -e "\n${RED}Error: no se pudo guardar la cuenta Hysteria 2.${NC}"; pause_return; return
    fi
    hysteria2_limit_set "$user" "$_h2_limit"
    echo -e "\n${GREEN}✔ Cuenta Hysteria 2 creada.${NC}\nUsuario: $user\nToken: $token\nExpira: $exp\n"
    print_hysteria2_link "$user" "$token"
    pause_return
}

del_hysteria2() {
    clear
    echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}"
    echo -e "                 ${BOLD}ELIMINAR USUARIO HYSTERIA 2${NC}"
    echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}"
    [ -s "$HYST2_USER_DB" ] || { echo "No se encontraron usuarios Hysteria 2."; pause_return; return; }
    nl -w2 -s'. ' "$HYST2_USER_DB"
    read -rp " ID de usuario a eliminar: " id
    [[ "$id" =~ ^[0-9]+$ ]] || { echo -e "\n${RED}ID inválido.${NC}"; pause_return; return; }
    user=$(sed -n "${id}p" "$HYST2_USER_DB" | awk '{print $1}')
    [ -n "$user" ] || { echo -e "\n${RED}ID no encontrado.${NC}"; pause_return; return; }
    hextunnel_lock_acquire /run/lock/hysteria2-config.lock || { echo -e "\n${RED}Error: no se pudo bloquear la base de Hysteria 2.${NC}"; pause_return; return; }
    trap 'hextunnel_lock_release' RETURN
    _h2_snap=$(backup_snapshot_quiet) || { echo -e "\n${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
    echo -e "Respaldo previo: ${_h2_snap} (restaurar: tar -xzf ${_h2_snap} -C /)"
    if ! atomic_remove_db_line "$HYST2_USER_DB" "$id"; then
        echo -e "\n${RED}Error: no se pudo eliminar el usuario Hysteria 2.${NC}"; pause_return; return
    fi
    hysteria2_limit_del "$user"
    echo -e "\n${GREEN}✔ Usuario Hysteria 2 '$user' eliminado.${NC}"
    pause_return
}

extend_hysteria2() {
    clear
    echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}"
    echo -e "                 ${BOLD}EXTENDER USUARIO HYSTERIA 2${NC}"
    echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}"
    [ -s "$HYST2_USER_DB" ] || { echo "No se encontraron usuarios Hysteria 2."; pause_return; return; }
    nl -w2 -s'. ' "$HYST2_USER_DB"
    read -rp " ID de usuario a renovar: " id
    [[ "$id" =~ ^[0-9]+$ ]] || { echo -e "\n${RED}ID inválido.${NC}"; pause_return; return; }
    line=$(sed -n "${id}p" "$HYST2_USER_DB")
    user=$(awk '{print $1}' <<< "$line"); token=$(awk '{print $2}' <<< "$line"); old_exp=$(awk '{print $3}' <<< "$line")
    [ -n "$user" ] || { echo -e "\n${RED}ID no encontrado.${NC}"; pause_return; return; }
    read -rp " Días a agregar: " days
    [[ "$days" =~ ^[0-9]+$ ]] && [ "$days" -gt 0 ] || { echo -e "\n${RED}Validez inválida.${NC}"; pause_return; return; }
    base="$old_exp"; [ "$old_exp" \< "$(date +%Y-%m-%d)" ] && base="$(date +%Y-%m-%d)"
    new_exp=$(date -d "$base +${days} days" +%Y-%m-%d)
    hextunnel_lock_acquire /run/lock/hysteria2-config.lock || { echo -e "\n${RED}Error: no se pudo bloquear la base de Hysteria 2.${NC}"; pause_return; return; }
    trap 'hextunnel_lock_release' RETURN
    _h2_snap=$(backup_snapshot_quiet) || { echo -e "\n${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
    echo -e "Respaldo previo: ${_h2_snap} (restaurar: tar -xzf ${_h2_snap} -C /)"
    if ! atomic_update_db_line_expiry "$HYST2_USER_DB" "$id" "$new_exp"; then
        echo -e "\n${RED}Error: no se pudo renovar el usuario Hysteria 2.${NC}"; pause_return; return
    fi
    echo -e "\n${GREEN}✔ Usuario Hysteria 2 renovado hasta $new_exp.${NC}"
    pause_return
}

list_hysteria2() {
    clear
    echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}"
    echo -e "                 ${BOLD}LISTA DE USUARIOS HYSTERIA 2${NC}"
    echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}"
    if [ -s "$HYST2_USER_DB" ]; then nl -w2 -s'. ' "$HYST2_USER_DB"; else echo "No se encontraron usuarios."; fi
    pause_return
}

show_hysteria2() {
    clear
    echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}"
    echo -e "                 ${BOLD}ENLACE HYSTERIA 2${NC}"
    echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}"
    [ -s "$HYST2_USER_DB" ] || { echo "No se encontraron usuarios Hysteria 2."; pause_return; return; }
    nl -w2 -s'. ' "$HYST2_USER_DB"
    read -rp " ID de usuario: " id
  [[ "$id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
    line=$(sed -n "${id}p" "$HYST2_USER_DB")
    user=$(awk '{print $1}' <<< "$line"); token=$(awk '{print $2}' <<< "$line")
    [ -n "$user" ] || { echo -e "\n${RED}ID no encontrado.${NC}"; pause_return; return; }
    echo
    print_hysteria2_link "$user" "$token"
    pause_return
}

# --- XRAY MANAGEMENT FUNCTIONS ---
add_xray() {
  clear
  echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}"
  echo -e "                   ${BOLD}CREAR CUENTA XRAY${NC}"
  echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}"
  echo -e " [1] VLESS (TCP, WS, XHTTP, HTTPUpgrade Y gRPC)"
  echo -e " [2] VMESS (TCP, WS, XHTTP, HTTPUpgrade Y gRPC)"
  echo -e " [3] TROJAN (TLS)"
  echo -e " [4] TODO-EN-UNO (VLESS + VMESS + TROJAN)"
  read -rp " Selecciona Protocolo: " prot
  read -rp " Nombre de usuario: " user
  
  _xray_dup=0
  for _f in /etc/xray/vless.txt /etc/xray/vmess.txt /etc/xray/trojan.txt; do
    [[ -f "$_f" ]] || continue
    awk -v u="$user" '$1==u{found=1; exit} END{exit !found}' "$_f" 2>/dev/null && _xray_dup=1
  done
  if (( _xray_dup == 1 )); then
    echo -e "${RED}¡El nombre de usuario ya existe!${NC}"; pause_return; return
  fi

  read -rp " Validez (Días): " masa
  read -rp " ¿Quieres usar un UUID personalizado? (y/N): " custom_uuid_prompt
  if [[ "$custom_uuid_prompt" =~ ^[Yy]$ ]]; then
    read -rp " Ingresa el UUID personalizado: " uuid
    if ! confirm_secret "$uuid" "el UUID"; then pause_return; return 1; fi
  else
    uuid=$(cat /proc/sys/kernel/random/uuid)
  fi

  if ! [[ "$prot" =~ ^[1-4]$ ]]; then echo -e "${RED}Error: Protocolo inválido.${NC}"; pause_return; return 1; fi
  if ! valid_username "$user"; then echo -e "${RED}Error: Nombre de usuario inválido.${NC}"; pause_return; return 1; fi
  if ! valid_days "$masa"; then echo -e "${RED}Error: Días inválidos (número mayor que 0).${NC}"; pause_return; return 1; fi
  if ! [[ -x /usr/local/bin/xray ]]; then echo -e "${RED}Error: xray no está instalado.${NC}"; pause_return; return 1; fi
  if [[ "$custom_uuid_prompt" =~ ^[Yy]$ ]]; then
    if ! [[ "$uuid" =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]]; then echo -e "${RED}Error: UUID personalizado inválido.${NC}"; pause_return; return 1; fi
    if grep -qF -- "$uuid" /etc/xray/vless.txt /etc/xray/vmess.txt /etc/xray/trojan.txt 2>/dev/null; then echo -e "${RED}Error: UUID ya en uso.${NC}"; pause_return; return 1; fi
  fi
  exp=$(date -d "+${masa} days" +"%Y-%m-%d") || { echo -e "${RED}Error: no se pudo calcular la expiración.${NC}"; pause_return; return 1; }
  if ! prompt_conn_limit "Límite de conexiones vistas en 15 min" 1; then echo -e "${RED}Error: Límite inválido.${NC}"; pause_return; return 1; fi
  _xray_limit="$PROMPT_CONN_LIMIT"
  hextunnel_lock_acquire /run/lock/xray-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de Xray (otro proceso la está usando).${NC}"; pause_return; return 1; }
  trap 'hextunnel_lock_release' RETURN
  _xray_snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return 1; }
  echo -e "Respaldo previo: ${_xray_snap} (restaurar: tar -xzf ${_xray_snap} -C /)"
  _xray_tmp="$(mktemp /etc/xray/.xray-add.XXXXXX.json)" || { echo -e "${RED}Error: no se pudo crear el archivo temporal.${NC}"; pause_return; return 1; }
  _xray_changed=0
  pass="$(openssl rand -hex 12 2>/dev/null || head -c 18 /dev/urandom | od -An -tx1 | tr -d ' \n')"
  
  VLESS_TAGS='["vless-tls-dispatcher","vless-tcp-http","vless-plain-public","vless-ws","vless-xhttp","vless-httpupgrade","vless-grpc"]'
  VMESS_TAGS='["vmess-tcp-http","vmess-ws","vmess-xhttp","vmess-httpupgrade","vmess-grpc"]'
  TROJAN_TAGS='["trojan-ws"]'

  if [ "$prot" == "1" ]; then
    if jq --arg uuid "$uuid" --arg user "$user" --argjson tags "$VLESS_TAGS" \
      '(.inbounds[] | select(.tag as $t | $tags | index($t)) | .settings.clients) += [{"id": $uuid, "email": $user}]' \
      /etc/xray/config.json > "$_xray_tmp" 2>/dev/null && atomic_install_json "$_xray_tmp" /etc/xray/config.json 1; then
      if atomic_append_db /etc/xray/vless.txt "$user $uuid $exp"; then
        xray_limit_set "$user" "$_xray_limit"
        _xray_changed=1
      else
        cp -p /etc/xray/config.json.backup /etc/xray/config.json 2>/dev/null || true
        echo -e "${RED}Error: no se pudo actualizar /etc/xray/vless.txt; se restauró la configuración anterior.${NC}"; return 1
      fi
    else
      rm -f "$_xray_tmp"
      echo -e "${RED}Error: no se pudo actualizar /etc/xray/config.json (se conserva la anterior).${NC}"; return 1
    fi
    
    clear
    echo -e "${GREEN}══════════════════════════════════════════════════════════════${NC}"
    echo -e "                   ${BOLD}CUENTA VLESS CREADA${NC}"
    echo -e "${GREEN}══════════════════════════════════════════════════════════════${NC}"
    echo -e "Usuario  : $user\nExpira   : $exp"
  echo -e "\n${YELLOW}[ VLESS TLS / SHARED PORT 443 ]${NC}\n"
  echo -e "TCP HTTP:  vless://${uuid}@${DOMAIN}:443?type=tcp&headerType=http&security=tls&encryption=none&host=${DOMAIN}&path=%2Fvless-tcp&sni=${DOMAIN}${INSECURE_PARAM}#${user}-VLESS-TCP\n"
  echo -e "WS:        vless://${uuid}@${DOMAIN}:443?type=ws&security=tls&encryption=none&path=%2Fvless&host=${DOMAIN}&sni=${DOMAIN}${INSECURE_PARAM}#${user}-VLESS-WS\n"
  echo -e "XHTTP:     vless://${uuid}@${DOMAIN}:443?type=xhttp&security=tls&encryption=none&path=%2Fxhttp&host=${DOMAIN}&sni=${DOMAIN}${INSECURE_PARAM}&mode=auto&alpn=h2%2Chttp%2F1.1#${user}-VLESS-XHTTP\n"
  echo -e "HTTPUp:    vless://${uuid}@${DOMAIN}:443?type=httpupgrade&security=tls&encryption=none&path=%2Fhttpupgrade&host=${DOMAIN}&sni=${DOMAIN}${INSECURE_PARAM}#${user}-VLESS-HTTPUp\n"
  echo -e "gRPC:      vless://${uuid}@${DOMAIN}:443?type=grpc&security=tls&encryption=none&serviceName=grpc-svc&sni=${DOMAIN}${INSECURE_PARAM}&alpn=h2#${user}-VLESS-gRPC\n"

  echo -e "${YELLOW}[ VLESS NTLS (80/8080/8880) ]${NC}\n"
  echo -e "TCP: vless://${uuid}@${DOMAIN}:80?type=tcp&headerType=http&security=none&encryption=none&path=%2Fvless-tcp&host=${DOMAIN}#${user}-VLESS-NTLS-TCP\n"
  echo -e "WS:  vless://${uuid}@${DOMAIN}:80?type=ws&security=none&encryption=none&path=%2Fvless&host=${DOMAIN}#${user}-VLESS-NTLS-WS\n"
  echo -e "HUP: vless://${uuid}@${DOMAIN}:80?type=httpupgrade&security=none&encryption=none&path=%2Fhttpupgrade&host=${DOMAIN}#${user}-VLESS-NTLS-HTTPUp\n"
    echo -e "${GREEN}══════════════════════════════════════════════════════════════${NC}"
  
  elif [ "$prot" == "2" ]; then
    if jq --arg uuid "$uuid" --arg user "$user" --argjson tags "$VMESS_TAGS" \
      '(.inbounds[] | select(.tag as $t | $tags | index($t)) | .settings.clients) += [{"id": $uuid, "alterId": 0, "email": $user}]' \
      /etc/xray/config.json > "$_xray_tmp" 2>/dev/null && atomic_install_json "$_xray_tmp" /etc/xray/config.json 1; then
      if atomic_append_db /etc/xray/vmess.txt "$user $uuid $exp"; then
        xray_limit_set "$user" "$_xray_limit"
        _xray_changed=1
      else
        cp -p /etc/xray/config.json.backup /etc/xray/config.json 2>/dev/null || true
        echo -e "${RED}Error: no se pudo actualizar /etc/xray/vmess.txt; se restauró la configuración anterior.${NC}"; return 1
      fi
    else
      rm -f "$_xray_tmp"
      echo -e "${RED}Error: no se pudo actualizar /etc/xray/config.json (se conserva la anterior).${NC}"; return 1
    fi
    
    clear
    echo -e "${GREEN}══════════════════════════════════════════════════════════════${NC}"
    echo -e "                   ${BOLD}CUENTA VMESS CREADA${NC}"
    echo -e "${GREEN}══════════════════════════════════════════════════════════════${NC}"
    echo -e "Usuario: $user\nExpira: $exp"
      echo -e "\n${YELLOW}[ VMESS TLS / PORT 443 ]${NC}"
VMESS_TCP_JSON="{\"v\":\"2\",\"ps\":\"${user}-TLS-TCP\",\"add\":\"${DOMAIN}\",\"port\":\"443\",\"id\":\"${uuid}\",\"aid\":\"0\",\"net\":\"tcp\",\"type\":\"http\",\"host\":\"${DOMAIN}\",\"path\":\"/vmess-tcp\",\"tls\":\"tls\",\"sni\":\"${DOMAIN}\"}"
echo -e "TCP:        vmess://$(echo -n "$VMESS_TCP_JSON" | base64 -w 0)"
VMESS_WS_JSON="{\"v\":\"2\",\"ps\":\"${user}-TLS-WS\",\"add\":\"${DOMAIN}\",\"port\":\"443\",\"id\":\"${uuid}\",\"aid\":\"0\",\"net\":\"ws\",\"type\":\"none\",\"host\":\"${DOMAIN}\",\"path\":\"/vmess\",\"tls\":\"tls\",\"sni\":\"${DOMAIN}\"}"
echo -e "WS:         vmess://$(echo -n "$VMESS_WS_JSON" | base64 -w 0)"
VMESS_XHTTP_JSON="{\"v\":\"2\",\"ps\":\"${user}-TLS-XHTTP\",\"add\":\"${DOMAIN}\",\"port\":\"443\",\"id\":\"${uuid}\",\"aid\":\"0\",\"net\":\"xhttp\",\"type\":\"none\",\"host\":\"${DOMAIN}\",\"path\":\"/vmess-xhttp\",\"tls\":\"tls\",\"sni\":\"${DOMAIN}\"}"
echo -e "XHTTP:      vmess://$(echo -n "$VMESS_XHTTP_JSON" | base64 -w 0)"
VMESS_HUP_JSON="{\"v\":\"2\",\"ps\":\"${user}-TLS-HUP\",\"add\":\"${DOMAIN}\",\"port\":\"443\",\"id\":\"${uuid}\",\"aid\":\"0\",\"net\":\"httpupgrade\",\"type\":\"none\",\"host\":\"${DOMAIN}\",\"path\":\"/vmess-hup\",\"tls\":\"tls\",\"sni\":\"${DOMAIN}\"}"
echo -e "HTTPUp:     vmess://$(echo -n "$VMESS_HUP_JSON" | base64 -w 0)"
VMESS_GRPC_JSON="{\"v\":\"2\",\"ps\":\"${user}-TLS-gRPC\",\"add\":\"${DOMAIN}\",\"port\":\"443\",\"id\":\"${uuid}\",\"aid\":\"0\",\"net\":\"grpc\",\"type\":\"none\",\"host\":\"\",\"path\":\"\",\"serviceName\":\"vmess-grpc-svc\",\"tls\":\"tls\",\"sni\":\"${DOMAIN}\"}"
echo -e "gRPC:       vmess://$(echo -n "$VMESS_GRPC_JSON" | base64 -w 0)"
echo -e "\n${YELLOW}[ VMESS NTLS / PORT 80 ]${NC}"
VMESS_NTCP_JSON="{\"v\":\"2\",\"ps\":\"${user}-NTLS-TCP\",\"add\":\"${DOMAIN}\",\"port\":\"80\",\"id\":\"${uuid}\",\"aid\":\"0\",\"net\":\"tcp\",\"type\":\"http\",\"host\":\"${DOMAIN}\",\"path\":\"/vmess-tcp\",\"tls\":\"\"}"
echo -e "TCP:        vmess://$(echo -n "$VMESS_NTCP_JSON" | base64 -w 0)"
VMESS_NWS_JSON="{\"v\":\"2\",\"ps\":\"${user}-NTLS-WS\",\"add\":\"${DOMAIN}\",\"port\":\"80\",\"id\":\"${uuid}\",\"aid\":\"0\",\"net\":\"ws\",\"type\":\"none\",\"host\":\"${DOMAIN}\",\"path\":\"/vmess\",\"tls\":\"\"}"
echo -e "WS:         vmess://$(echo -n "$VMESS_NWS_JSON" | base64 -w 0)"
VMESS_NHUP_JSON="{\"v\":\"2\",\"ps\":\"${user}-NTLS-HUP\",\"add\":\"${DOMAIN}\",\"port\":\"80\",\"id\":\"${uuid}\",\"aid\":\"0\",\"net\":\"httpupgrade\",\"type\":\"none\",\"host\":\"${DOMAIN}\",\"path\":\"/vmess-hup\",\"tls\":\"\"}"
echo -e "HTTPUp:     vmess://$(echo -n "$VMESS_NHUP_JSON" | base64 -w 0)"
    echo -e "${GREEN}══════════════════════════════════════════════════════════════${NC}"
  
  elif [ "$prot" == "3" ]; then
    if jq --arg pass "$pass" --arg user "$user" --argjson tags "$TROJAN_TAGS" \
      '(.inbounds[] | select(.tag as $t | $tags | index($t)) | .settings.clients) += [{"password": $pass, "email": $user}]' \
      /etc/xray/config.json > "$_xray_tmp" 2>/dev/null && atomic_install_json "$_xray_tmp" /etc/xray/config.json 1; then
      if atomic_append_db /etc/xray/trojan.txt "$user $pass $exp"; then
        xray_limit_set "$user" "$_xray_limit"
        _xray_changed=1
      else
        cp -p /etc/xray/config.json.backup /etc/xray/config.json 2>/dev/null || true
        echo -e "${RED}Error: no se pudo actualizar /etc/xray/trojan.txt; se restauró la configuración anterior.${NC}"; return 1
      fi
    else
      rm -f "$_xray_tmp"
      echo -e "${RED}Error: no se pudo actualizar /etc/xray/config.json (se conserva la anterior).${NC}"; return 1
    fi
    
    clear
    echo -e "${GREEN}══════════════════════════════════════════════════════════════${NC}"
    echo -e "                   ${BOLD}CUENTA TROJAN CREADA${NC}"
    echo -e "${GREEN}══════════════════════════════════════════════════════════════${NC}"
    echo -e "Usuario: $user\nContraseña: $pass\nExpira: $exp"
    echo -e "\n${YELLOW}TLS (443):${NC}\ntrojan://${pass}@${DOMAIN}:443?type=ws&security=tls&path=%2Ftrojan&host=${DOMAIN}&sni=${DOMAIN}${INSECURE_PARAM}#${user}"
    echo -e "${GREEN}══════════════════════════════════════════════════════════════${NC}"

  elif [ "$prot" == "4" ]; then
    if jq --arg uuid "$uuid" --arg pass "$pass" --arg user "$user" \
      --argjson vtags "$VLESS_TAGS" --argjson mtags "$VMESS_TAGS" --argjson ttags "$TROJAN_TAGS" \
      '(.inbounds[] | select(.tag as $t | $vtags | index($t)) | .settings.clients) += [{"id": $uuid, "email": $user}]
       | (.inbounds[] | select(.tag as $t | $mtags | index($t)) | .settings.clients) += [{"id": $uuid, "alterId": 0, "email": $user}]
       | (.inbounds[] | select(.tag as $t | $ttags | index($t)) | .settings.clients) += [{"password": $pass, "email": $user}]' \
      /etc/xray/config.json > "$_xray_tmp" 2>/dev/null && atomic_install_json "$_xray_tmp" /etc/xray/config.json 1; then
      if atomic_append_db /etc/xray/vless.txt "$user $uuid $exp" && atomic_append_db /etc/xray/vmess.txt "$user $uuid $exp" && atomic_append_db /etc/xray/trojan.txt "$user $pass $exp"; then
        xray_limit_set "$user" "$_xray_limit"
        _xray_changed=1
      else
        atomic_remove_db_user /etc/xray/vless.txt "$user" 2>/dev/null || true
        atomic_remove_db_user /etc/xray/vmess.txt "$user" 2>/dev/null || true
        atomic_remove_db_user /etc/xray/trojan.txt "$user" 2>/dev/null || true
        cp -p /etc/xray/config.json.backup /etc/xray/config.json 2>/dev/null || true
        echo -e "${RED}Error: no se pudieron actualizar los registros de Xray; se restauró la configuración anterior.${NC}"; return 1
      fi
    else
      rm -f "$_xray_tmp"
      echo -e "${RED}Error: no se pudo actualizar /etc/xray/config.json (se conserva la anterior).${NC}"; return 1
    fi

    clear
    echo -e "${GREEN}══════════════════════════════════════════════════════════════${NC}"
    echo -e "               ${BOLD}CUENTA TODO-EN-UNO CREADA${NC}"
    echo -e "${GREEN}══════════════════════════════════════════════════════════════${NC}"
    echo -e "Usuario: $user\nExpira:   $exp"
    echo -e "${CYAN}--------------------------------------------------------------${NC}"
    
      echo -e "\n${YELLOW}[ VLESS TLS / SHARED PORT 443 ]${NC}\n"
  echo -e "TCP HTTP:  vless://${uuid}@${DOMAIN}:443?type=tcp&headerType=http&security=tls&encryption=none&host=${DOMAIN}&path=%2Fvless-tcp&sni=${DOMAIN}${INSECURE_PARAM}#${user}-VLESS-TCP\n"
  echo -e "WS:        vless://${uuid}@${DOMAIN}:443?type=ws&security=tls&encryption=none&path=%2Fvless&host=${DOMAIN}&sni=${DOMAIN}${INSECURE_PARAM}#${user}-VLESS-WS\n"
  echo -e "XHTTP:     vless://${uuid}@${DOMAIN}:443?type=xhttp&security=tls&encryption=none&path=%2Fxhttp&host=${DOMAIN}&sni=${DOMAIN}${INSECURE_PARAM}&mode=auto&alpn=h2%2Chttp%2F1.1#${user}-VLESS-XHTTP\n"
  echo -e "HTTPUp:    vless://${uuid}@${DOMAIN}:443?type=httpupgrade&security=tls&encryption=none&path=%2Fhttpupgrade&host=${DOMAIN}&sni=${DOMAIN}${INSECURE_PARAM}#${user}-VLESS-HTTPUp\n"
  echo -e "gRPC:      vless://${uuid}@${DOMAIN}:443?type=grpc&security=tls&encryption=none&serviceName=grpc-svc&sni=${DOMAIN}${INSECURE_PARAM}&alpn=h2#${user}-VLESS-gRPC\n"

  echo -e "${YELLOW}[ VLESS NTLS (80/8080/8880) ]${NC}\n"
  echo -e "TCP: vless://${uuid}@${DOMAIN}:80?type=tcp&headerType=http&security=none&encryption=none&path=%2Fvless-tcp&host=${DOMAIN}#${user}-VLESS-NTLS-TCP\n"
  echo -e "WS:  vless://${uuid}@${DOMAIN}:80?type=ws&security=none&encryption=none&path=%2Fvless&host=${DOMAIN}#${user}-VLESS-NTLS-WS\n"
  echo -e "HUP: vless://${uuid}@${DOMAIN}:80?type=httpupgrade&security=none&encryption=none&path=%2Fhttpupgrade&host=${DOMAIN}#${user}-VLESS-NTLS-HTTPUp\n"

  echo -e "\n${YELLOW}[ VMESS TLS / PORT 443 ]${NC}"
VMESS_TCP_JSON="{\"v\":\"2\",\"ps\":\"${user}-TLS-TCP\",\"add\":\"${DOMAIN}\",\"port\":\"443\",\"id\":\"${uuid}\",\"aid\":\"0\",\"net\":\"tcp\",\"type\":\"http\",\"host\":\"${DOMAIN}\",\"path\":\"/vmess-tcp\",\"tls\":\"tls\",\"sni\":\"${DOMAIN}\"}"
echo -e "TCP:        vmess://$(echo -n "$VMESS_TCP_JSON" | base64 -w 0)"
VMESS_WS_JSON="{\"v\":\"2\",\"ps\":\"${user}-TLS-WS\",\"add\":\"${DOMAIN}\",\"port\":\"443\",\"id\":\"${uuid}\",\"aid\":\"0\",\"net\":\"ws\",\"type\":\"none\",\"host\":\"${DOMAIN}\",\"path\":\"/vmess\",\"tls\":\"tls\",\"sni\":\"${DOMAIN}\"}"
echo -e "WS:         vmess://$(echo -n "$VMESS_WS_JSON" | base64 -w 0)"
VMESS_XHTTP_JSON="{\"v\":\"2\",\"ps\":\"${user}-TLS-XHTTP\",\"add\":\"${DOMAIN}\",\"port\":\"443\",\"id\":\"${uuid}\",\"aid\":\"0\",\"net\":\"xhttp\",\"type\":\"none\",\"host\":\"${DOMAIN}\",\"path\":\"/vmess-xhttp\",\"tls\":\"tls\",\"sni\":\"${DOMAIN}\"}"
echo -e "XHTTP:      vmess://$(echo -n "$VMESS_XHTTP_JSON" | base64 -w 0)"
VMESS_HUP_JSON="{\"v\":\"2\",\"ps\":\"${user}-TLS-HUP\",\"add\":\"${DOMAIN}\",\"port\":\"443\",\"id\":\"${uuid}\",\"aid\":\"0\",\"net\":\"httpupgrade\",\"type\":\"none\",\"host\":\"${DOMAIN}\",\"path\":\"/vmess-hup\",\"tls\":\"tls\",\"sni\":\"${DOMAIN}\"}"
echo -e "HTTPUp:     vmess://$(echo -n "$VMESS_HUP_JSON" | base64 -w 0)"
VMESS_GRPC_JSON="{\"v\":\"2\",\"ps\":\"${user}-TLS-gRPC\",\"add\":\"${DOMAIN}\",\"port\":\"443\",\"id\":\"${uuid}\",\"aid\":\"0\",\"net\":\"grpc\",\"type\":\"none\",\"host\":\"\",\"path\":\"\",\"serviceName\":\"vmess-grpc-svc\",\"tls\":\"tls\",\"sni\":\"${DOMAIN}\"}"
echo -e "gRPC:       vmess://$(echo -n "$VMESS_GRPC_JSON" | base64 -w 0)"
echo -e "\n${YELLOW}[ VMESS NTLS / PORT 80 ]${NC}"
VMESS_NTCP_JSON="{\"v\":\"2\",\"ps\":\"${user}-NTLS-TCP\",\"add\":\"${DOMAIN}\",\"port\":\"80\",\"id\":\"${uuid}\",\"aid\":\"0\",\"net\":\"tcp\",\"type\":\"http\",\"host\":\"${DOMAIN}\",\"path\":\"/vmess-tcp\",\"tls\":\"\"}"
echo -e "TCP:        vmess://$(echo -n "$VMESS_NTCP_JSON" | base64 -w 0)"
VMESS_NWS_JSON="{\"v\":\"2\",\"ps\":\"${user}-NTLS-WS\",\"add\":\"${DOMAIN}\",\"port\":\"80\",\"id\":\"${uuid}\",\"aid\":\"0\",\"net\":\"ws\",\"type\":\"none\",\"host\":\"${DOMAIN}\",\"path\":\"/vmess\",\"tls\":\"\"}"
echo -e "WS:         vmess://$(echo -n "$VMESS_NWS_JSON" | base64 -w 0)"
VMESS_NHUP_JSON="{\"v\":\"2\",\"ps\":\"${user}-NTLS-HUP\",\"add\":\"${DOMAIN}\",\"port\":\"80\",\"id\":\"${uuid}\",\"aid\":\"0\",\"net\":\"httpupgrade\",\"type\":\"none\",\"host\":\"${DOMAIN}\",\"path\":\"/vmess-hup\",\"tls\":\"\"}"
echo -e "HTTPUp:     vmess://$(echo -n "$VMESS_NHUP_JSON" | base64 -w 0)"

    echo -e "\n${YELLOW}[ TROJAN TLS (443) ]${NC}\ntrojan://${pass}@${DOMAIN}:443?type=ws&security=tls&path=%2Ftrojan&host=${DOMAIN}&sni=${DOMAIN}${INSECURE_PARAM}#${user}"
    echo -e "${GREEN}══════════════════════════════════════════════════════════════${NC}"
  fi
  if (( _xray_changed == 1 )); then
    xray_service_restart || true
  fi
  pause_return
}

list_xray() {
  local f proto user uuid exp state cfg u2
  echo -e "\n${YELLOW}CUENTAS XRAY${NC}"
  printf '  %-20s %-8s %-12s %s\n' "USUARIO" "PROTO" "EXPIRA" "ESTADO"
  for f in /etc/xray/vless.txt /etc/xray/vmess.txt /etc/xray/trojan.txt; do
    proto=$(basename "$f" .txt)
    [[ -f "$f" ]] || continue
    while read -r user uuid exp; do
      [[ -z "$user" ]] && continue
      state="activa"
      if [[ -n "$exp" && "$exp" < "$(date +%Y-%m-%d)" ]]; then state="expirada"; fi
      if [[ -f /etc/xray/config.json ]]; then
        if ! grep -qF "\"email\": \"$user\"" /etc/xray/config.json 2>/dev/null; then
          state="solo-txt (huérfana)"
        fi
      fi
      printf '  %-20s %-8s %-12s %s\n' "$user" "$proto" "${exp:-?}" "$state"
    done < "$f"
  done
  if [[ -f /etc/xray/config.json ]] && command -v jq >/dev/null 2>&1; then
    cfg=$(jq -r '.inbounds[]?.settings.clients[]?.email // empty' /etc/xray/config.json 2>/dev/null || true)
    for u2 in $cfg; do
      if ! awk -v u="$u2" '$1==u{found=1} END{exit !found}' /etc/xray/vless.txt /etc/xray/vmess.txt /etc/xray/trojan.txt 2>/dev/null; then
        printf '  %-20s %-8s %-12s %s\n' "$u2" "-" "?" "solo-config (huérfana)"
      fi
    done
  fi
}
del_xray() {
  local user proto f _xtmp found _snap _xchanged
  list_xray
  read -rp " Nombre de usuario a eliminar: " user
  if ! valid_username "$user"; then echo -e "${RED}Error: Nombre de usuario inválido.${NC}"; pause_return; return; fi
  found=0
  for f in /etc/xray/vless.txt /etc/xray/vmess.txt /etc/xray/trojan.txt; do
    [[ -f "$f" ]] || continue
    awk -v u="$user" '$1==u{found=1} END{exit !found}' "$f" 2>/dev/null && found=1
  done
  if [[ -f /etc/xray/config.json ]] && grep -qF "\"email\": \"$user\"" /etc/xray/config.json 2>/dev/null; then found=1; fi
  if (( found == 0 )); then echo -e "${RED}Usuario no encontrado.${NC}"; pause_return; return; fi
  hextunnel_lock_acquire /run/lock/xray-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de Xray.${NC}"; pause_return; return; }
  trap 'hextunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  _xtmp=$(mktemp /etc/xray/.xray-del.XXXXXX.json) || { echo -e "${RED}Error: no se pudo crear el archivo temporal.${NC}"; pause_return; return; }
  _xchanged=0
  if [[ -f /etc/xray/config.json ]] && grep -qF "\"email\": \"$user\"" /etc/xray/config.json 2>/dev/null; then
    if jq --arg u "$user" '.inbounds |= map(if .settings.clients then .settings.clients |= map(select(.email != $u)) else . end)' /etc/xray/config.json > "$_xtmp" 2>/dev/null \
      && atomic_install_json "$_xtmp" /etc/xray/config.json 1; then
      _xchanged=1
    else
      rm -f "$_xtmp"
      echo -e "${RED}Error: no se pudo actualizar /etc/xray/config.json (se conserva la anterior).${NC}"
      pause_return; return
    fi
  else
    rm -f "$_xtmp"
  fi
  for proto in vless vmess trojan; do
    f="/etc/xray/${proto}.txt"
    [[ -f "$f" ]] || continue
    atomic_remove_db_user "$f" "$user" || echo -e "${YELLOW}Advertencia: no se pudo actualizar $f.${NC}"
  done
  xray_limit_del "$user"
  if (( _xchanged == 1 )); then
    xray_service_restart || true
  fi
  echo -e "${GREEN}✔ Usuario '$user' eliminado de Xray.${NC}"
  pause_return
}

renew_xray() {
  local user days current_exp new_exp base found f proto _snap
  read -rp " Nombre de usuario: " user
  if ! valid_username "$user"; then echo -e "${RED}Error: Nombre de usuario inválido.${NC}"; pause_return; return; fi
  read -rp " Días a Agregar: " days
  if ! valid_days "$days"; then echo -e "${RED}Error: Días inválidos (número mayor que 0).${NC}"; pause_return; return; fi
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  hextunnel_lock_acquire /run/lock/xray-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de Xray.${NC}"; pause_return; return; }
  trap 'hextunnel_lock_release' RETURN
  found=0
  for proto in vless vmess trojan; do
    f="/etc/xray/${proto}.txt"
    [[ -f "$f" ]] || continue
    current_exp=$(awk -v u="$user" '$1==u{print $3; exit}' "$f" 2>/dev/null || true)
    [[ -z "$current_exp" ]] && continue
    found=1
    base="$(date +%Y-%m-%d)"
    if [[ "$current_exp" > "$base" ]]; then base="$current_exp"; fi
    new_exp=$(date -d "$base + $days days" +"%Y-%m-%d") || { echo -e "${RED}Error: no se pudo calcular la nueva expiración.${NC}"; pause_return; return; }
    atomic_update_db_user_expiry "$f" "$user" "$new_exp" || { echo -e "${RED}Error: no se pudo renovar en $f.${NC}"; pause_return; return; }
  done
  if (( found == 0 )); then echo -e "${RED}Usuario no encontrado.${NC}"; pause_return; return; fi
  echo -e "\n${GREEN}✔ Usuario '$user' renovado exitosamente.${NC}\nNueva Expiración: $new_exp"
  pause_return
}

show_xray() {
  clear
  echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}"
  echo -e "                   ${BOLD}MOSTRAR ENLACES DE CONFIG XRAY${NC}"
  echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}"
  read -rp " Usuario a ver: " user
  local found=0
  if grep -qw "^$user" /etc/xray/vless.txt; then
    uuid=$(grep -w "^$user" /etc/xray/vless.txt | awk '{print $2}')
    echo -e "${YELLOW}VLESS TLS (443):${NC}\nvless://${uuid}@${DOMAIN}:443?type=ws&security=tls&encryption=none&path=%2Fvless&host=${DOMAIN}&sni=${DOMAIN}${INSECURE_PARAM}#${user}"
    echo -e "\n${YELLOW}VLESS NTLS (80):${NC}\nvless://${uuid}@${DOMAIN}:80?type=ws&security=none&encryption=none&path=%2Fvless&host=${DOMAIN}#${user}\n"
    found=1
  fi
  if grep -qw "^$user" /etc/xray/vmess.txt; then
    uuid=$(grep -w "^$user" /etc/xray/vmess.txt | awk '{print $2}')
    VMESS_TLS_JSON="{\"v\":\"2\",\"ps\":\"${user}-TLS\",\"add\":\"${DOMAIN}\",\"port\":\"443\",\"id\":\"${uuid}\",\"aid\":\"0\",\"net\":\"ws\",\"type\":\"none\",\"host\":\"${DOMAIN}\",\"path\":\"/vmess\",\"tls\":\"tls\",\"sni\":\"${DOMAIN}\"}"
    echo -e "${YELLOW}VMESS TLS (443):${NC}\nvmess://$(echo -n "$VMESS_TLS_JSON" | base64 -w 0)"
    VMESS_NTLS_JSON="{\"v\":\"2\",\"ps\":\"${user}-NTLS\",\"add\":\"${DOMAIN}\",\"port\":\"80\",\"id\":\"${uuid}\",\"aid\":\"0\",\"net\":\"ws\",\"type\":\"none\",\"host\":\"${DOMAIN}\",\"path\":\"/vmess\",\"tls\":\"\"}"
    echo -e "\n${YELLOW}VMESS NTLS (80):${NC}\nvmess://$(echo -n "$VMESS_NTLS_JSON" | base64 -w 0)\n"
    found=1
  fi
  if grep -qw "^$user" /etc/xray/trojan.txt; then
    pass=$(grep -w "^$user" /etc/xray/trojan.txt | awk '{print $2}')
    echo -e "${YELLOW}TROJAN TLS (443):${NC}\ntrojan://${pass}@${DOMAIN}:443?type=ws&security=tls&path=%2Ftrojan&host=${DOMAIN}&sni=${DOMAIN}${INSECURE_PARAM}#${user}\n"
    found=1
  fi
  if [ "$found" -eq 0 ]; then echo -e "${RED}Usuario no encontrado en ningún protocolo.${NC}"; fi
  pause_return
}

# --- SSH USER FUNCTIONS ---
list_ssh_users() {
  local u exp limit online state exp_iso
  echo -e "\n${YELLOW}CUENTAS SSH DEL PANEL${NC}"
  printf '  %-20s %-12s %-10s %-9s %s\n' "USUARIO" "EXPIRA" "LÍMITE" "EN LÍNEA" "ESTADO"
  while IFS= read -r u; do
    [[ -z "$u" ]] && continue
    exp=$(chage -l "$u" 2>/dev/null | awk -F": " '/Account expires/ {print $2}')
    [[ -z "$exp" ]] && exp="nunca"
    limit=$(ssh_limit_get "$u")
    [[ -z "$limit" ]] && limit="sin límite"
    online=$(ssh_count_online "$u")
    state="activa"
    if [[ "$exp" != "nunca" && "$exp" != "never" ]]; then
      exp_iso=$(date -d "$exp" +"%Y-%m-%d" 2>/dev/null || true)
      if [[ -n "$exp_iso" && "$exp_iso" < "$(date +%Y-%m-%d)" ]]; then state="expirada"; fi
    fi
    printf '  %-20s %-12s %-10s %-9s %s\n' "$u" "$exp" "$limit" "$online" "$state"
  done < <(list_real_users)
  pause_return
}
list_real_users() {
  if [[ -s "$SSH_REGISTRY" ]]; then
    grep -v '^[[:space:]]*$' "$SSH_REGISTRY" 2>/dev/null | sort -u
  else
    awk -F: '$3 >= 1000 && $7 == "/bin/false" {print $1}' /etc/passwd 2>/dev/null
  fi
}

select_user() {
  local title="$1" i=1 u
  local -a panel_users=()
  mapfile -t USERS < <(list_real_users)
  for u in "${USERS[@]}"; do
    is_protected_user "$u" || panel_users+=("$u")
  done
  USERS=("${panel_users[@]}")
  if (( ${#USERS[@]} == 0 )); then
    echo -e "${RED}No hay cuentas SSH del panel.${NC}"
    return 1
  fi
  echo -e "${YELLOW}${title}${NC}"
  for u in "${USERS[@]}"; do
    echo "  [$i] $u"
    i=$((i+1))
  done
  read -rp " Selecciona: " SELECTED_INDEX
  [[ "$SELECTED_INDEX" =~ ^[0-9]+$ ]] || { echo -e "${RED}Selección inválida.${NC}"; return 1; }
  (( SELECTED_INDEX >= 1 && SELECTED_INDEX <= ${#USERS[@]} )) || { echo -e "${RED}Selección fuera de rango.${NC}"; return 1; }
  SELECTED_USER="${USERS[$((SELECTED_INDEX-1))]}"
  return 0
}

create_user() {
  local user pass pass2 days conn_limit exp ua_err cp_err IP CURRENT_NS _snap
  while true; do
    read -rp " Nombre de usuario (00 para cancelar): " user
    user="$(printf '%s' "$user" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
    [[ "$user" == "00" || -z "$user" ]] && return
    if ! valid_username "$user"; then
      echo -e "${RED}  Error: usuario inválido. Usa 3-32 caracteres: letra inicial, letras, números, _ . -${NC}\n"
      continue
    fi
    if is_protected_user "$user"; then
      echo -e "${RED}  Error: ese nombre es una cuenta del sistema, no se puede crear como cuenta del panel.${NC}\n"
      continue
    fi
    if id "$user" >/dev/null 2>&1; then
      echo -e "${RED}  Error: El usuario ya existe.${NC}\n"
      continue
    fi
    break
  done
  while true; do
    read -rp "  Contraseña: " pass; echo
    [[ "$pass" == "00" ]] && return
    pass="$(printf '%s' "$pass" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
    if [[ -z "$pass" ]]; then echo -e "${RED}  Error: La contraseña no puede estar vacía.${NC}\n"; continue; fi
    if (( ${#pass} < 4 || ${#pass} > 64 )); then echo -e "${RED}  Error: La contraseña debe tener entre 4 y 64 caracteres.${NC}\n"; continue; fi
    if [[ "$pass" =~ [[:space:]:@] ]]; then echo -e "${RED}  Error: La contraseña no puede contener espacios, ':' ni '@'.${NC}\n"; continue; fi
    read -rp "  Confirmar contraseña: " pass2; echo
    if [[ "$pass" != "$pass2" ]]; then echo -e "${RED}  Error: Las contraseñas no coinciden.${NC}\n"; continue; fi
    break
  done
  while true; do
    read -rp " Validez (Días): " days
    [[ "$days" == "00" ]] && return
    if ! valid_days "$days"; then echo -e "${RED}  Error: Días inválidos (número mayor que 0).${NC}\n"; continue; fi
    break
  done
  exp=$(date -d "+${days} days" +"%Y-%m-%d") || { echo -e "${RED}  Error: no se pudo calcular la expiración.${NC}"; return 1; }
  read -rp " Límite de conexiones simultáneas [1, 0 = sin límite]: " conn_limit
  conn_limit="$(printf '%s' "$conn_limit" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
  [[ -z "$conn_limit" ]] && conn_limit=1
  if ! [[ "$conn_limit" =~ ^[0-9]+$ ]]; then echo -e "${RED}  Error: Límite inválido.${NC}"; return 1; fi
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}  Error: no se pudo crear el respaldo previo; no se crea la cuenta.${NC}"; return 1; }
  echo -e "  Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  ua_err=$(useradd -s /bin/false -M -e "$exp" "$user" 2>&1 1>/dev/null) || {
    echo -e "${RED}  Error al crear el usuario: $ua_err${NC}"
    echo "$(date '+%Y-%m-%d %H:%M:%S') create_user user=$user err=$ua_err" >> /var/log/deekayvpn-menu-errors.log 2>/dev/null || true
    return 1
  }
  cp_err=$(printf '%s:%s\n' "$user" "$pass" | chpasswd 2>&1 1>/dev/null) || {
    echo -e "${RED}  Error al asignar la contraseña: $cp_err${NC}"
    echo "$(date '+%Y-%m-%d %H:%M:%S') create_user user=$user err=$cp_err" >> /var/log/deekayvpn-menu-errors.log 2>/dev/null || true
    userdel "$user" 2>/dev/null || true
    return 1
  }
  ssh_registry_add "$user"
  ssh_limit_set "$user" "$conn_limit"
  IP=$(server_ip 2>/dev/null || true)
  CURRENT_NS=$(grep -m1 -o 'nameserver [0-9.]*' /etc/resolv.conf 2>/dev/null | awk '{print $2}' || true)
  echo -e "\n${GREEN}✔ Cuenta SSH creada.${NC}"
  echo -e "  Usuario: ${YELLOW}$user${NC} | Expira: $exp | Límite: $conn_limit"
  [[ -n "$IP" ]] && echo -e "  Servidor: $IP"
  [[ -n "$CURRENT_NS" ]] && echo -e "  Nameserver: $CURRENT_NS"
  echo -e "  Payload ejemplo: GET / HTTP/1.1[crlf]Host: $DOMAIN[crlf]Connection: Upgrade[crlf]Upgrade: websocket[crlf][crlf]"
  echo -e "  Payload ejemplo 2: PATCH / HTTP/1.1[crlf]Host: bug.com[crlf]Connection: Upgrade[crlf]Upgrade: websocket[crlf][crlf]"
  pause_return
}

delete_user() {
  local typed="" _snap=""
  if ! select_user "DELETE SSH USER"; then pause_return; return; fi
  if is_protected_user "$SELECTED_USER"; then
    echo -e "${RED}No se puede eliminar la cuenta de acceso al servidor ($SELECTED_USER).${NC}"
    pause_return; return
  fi
  echo -e "${YELLOW}Vas a eliminar la cuenta SSH '$SELECTED_USER' y todos sus datos.${NC}"
  read -rp " Escribe el nombre de usuario para confirmar: " typed
  if [[ "$typed" != "$SELECTED_USER" ]]; then
    echo -e "${RED}El nombre no coincide. Eliminación cancelada.${NC}"
    pause_return; return
  fi
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se elimina nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  pkill -u "$SELECTED_USER" 2>/dev/null || true
  if userdel -r -f "$SELECTED_USER" 2>/dev/null || userdel -f "$SELECTED_USER" 2>/dev/null; then
    ssh_registry_del "$SELECTED_USER"
    ssh_limit_del "$SELECTED_USER"
    echo -e "${GREEN}✔ Usuario '$SELECTED_USER' eliminado.${NC}"
  else
    echo -e "${RED}Error: no se pudo eliminar '$SELECTED_USER'.${NC}"
  fi
  pause_return
}

extend_user() {
  local days current current_iso base new_exp _snap
  if ! select_user "EXTEND SSH USER"; then pause_return; return; fi
  if is_protected_user "$SELECTED_USER"; then
    echo -e "${RED}No se puede extender la cuenta de acceso al servidor ($SELECTED_USER).${NC}"
    pause_return; return
  fi
  read -rp " Días a Agregar: " days
  if ! valid_days "$days"; then echo -e "${RED}Error: Días inválidos (número mayor que 0).${NC}"; pause_return; return; fi
  current=$(chage -l "$SELECTED_USER" 2>/dev/null | awk -F": " '/Account expires/ {print $2}')
  base="$(date +%Y-%m-%d)"
  if [[ -n "$current" && "$current" != "never" ]]; then
    current_iso=$(date -d "$current" +"%Y-%m-%d" 2>/dev/null || true)
    if [[ -n "$current_iso" && "$current_iso" > "$base" ]]; then base="$current_iso"; fi
  fi
  new_exp=$(date -d "$base +$days days" +%Y-%m-%d) || { echo -e "${RED}Error: no se pudo calcular la nueva expiración.${NC}"; pause_return; return; }
  if [[ "$new_exp" < "$(date +%Y-%m-%d)" ]]; then echo -e "${RED}Error: la nueva expiración quedó en el pasado.${NC}"; pause_return; return; fi
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  if chage -E "$new_exp" "$SELECTED_USER" 2>/dev/null; then
    echo -e "\n${GREEN}✔ ¡Éxito! Cuenta extendida.${NC}\nNueva Expiración: $new_exp"
  else
    echo -e "${RED}Error al extender la cuenta.${NC}"
  fi
  pause_return
}

# --- Monitor ---
_proto_monitor_table() {
  # _proto_monitor_table <título> <db> <tsv> <servicio> <nota>
  # Tabla por cuenta para protocolos SIN sesiones en vivo: muestra
  # USUARIO | EXPIRA | LÍMITE | EN LÍNEA ("—") y la nota honesta.
  local title="$1" db="$2" tsv="$3" svc="$4" note="$5"
  local svc_state total vigentes total_max has_unlimited u _sec exp max
  total=0; vigentes=0; total_max=0; has_unlimited=0
  echo -e "${YELLOW}${title}${NC}"
  if systemctl is-active --quiet "$svc" 2>/dev/null; then svc_state="activo"; else svc_state="inactivo"; fi
  if [[ -f "$db" ]]; then
    total=$(wc -l < "$db" 2>/dev/null || echo 0)
    vigentes=$(awk -v d="$(date +%Y-%m-%d)" '$3 >= d {c++} END {print c+0}' "$db" 2>/dev/null || echo 0)
  fi
  echo "  Servicio: $svc_state | Cuentas registradas: $total (vigentes: $vigentes)"
  printf '  %-20s %-12s %-10s %s\n' "USUARIO" "EXPIRA" "LÍMITE" "EN LÍNEA"
  echo "  ------------------------------------------------"
  if [[ -s "$db" ]]; then
    while read -r u _sec exp; do
      [[ -z "$u" ]] && continue
      max=$(proto_limit_get "$tsv" "$u")
      if [[ -z "$max" ]]; then max="sin límite"; has_unlimited=1; else total_max=$((total_max + max)); fi
      printf '  %-20s %-12s %-10s %s\n' "$u" "${exp:-?}" "$max" "—"
    done < "$db"
  fi
  echo "  ------------------------------------------------"
  echo -e "  Máximo total: ${YELLOW}${total_max}${NC} (suma de los máximos por cuenta)"
  (( has_unlimited == 1 )) && echo -e "  ${YELLOW}Nota: hay cuentas sin límite; no se cuentan en el máximo total.${NC}"
  echo "  Sesiones en vivo: no se monitorea (${note})."
}
online_users() {
  local u online max total_online total_max has_unlimited
  local svc_state _xu _xn _xm _xuuid _xexp _xray_total_seen _xray_total_max _xray_has_unlimited _xray_counts_tmp _f
  total_online=0
  total_max=0
  has_unlimited=0
  echo -e "\n${YELLOW}MONITOR DE SESIONES ACTIVAS — SSH (solo cuentas del panel)${NC}"
  printf '  %-20s %-9s %s\n' "USUARIO" "EN LÍNEA" "MÁXIMO"
  echo "  ------------------------------------------------"
  while IFS= read -r u; do
    [[ -z "$u" ]] && continue
    is_protected_user "$u" && continue
    online=$(ssh_count_online "$u")
    max=$(ssh_limit_get "$u")
    if [[ -z "$max" ]]; then max="sin límite"; has_unlimited=1; else total_max=$((total_max + max)); fi
    total_online=$((total_online + online))
    if (( online > 0 )); then
      if [[ "$max" != "sin límite" ]] && (( online > max )); then
        printf '  %-20s %-9s %s %s\n' "$u" "$online" "$max" "${RED}(Multi-Login)${NC}"
      elif [[ "$max" != "sin límite" ]] && (( online == max )); then
        printf '  %-20s %-9s %s %s\n' "$u" "$online" "$max" "${YELLOW}(al límite)${NC}"
      else
        printf '  %-20s %-9s %s\n' "$u" "$online" "$max"
      fi
    fi
  done < <(list_real_users)
  echo "  ------------------------------------------------"
  echo -e "  Total conectados: ${YELLOW}${total_online}${NC}"
  echo -e "  Máximo total: ${YELLOW}${total_max}${NC} (suma de los máximos por cuenta)"
  (( has_unlimited == 1 )) && echo -e "  ${YELLOW}Nota: hay cuentas sin límite; no se cuentan en el máximo total.${NC}"
  echo ""
  echo -e "${YELLOW}XRAY — vistos recientemente (últimos 15 min, solo lectura)${NC}"
  printf '  %-20s %-9s %s\n' "USUARIO" "EN LÍNEA" "MÁXIMO"
  echo "  ------------------------------------------------"
  _xray_total_seen=0; _xray_total_max=0; _xray_has_unlimited=0
  if [[ -f /var/log/xray/access.log ]]; then
    _xray_counts_tmp=$(mktemp /tmp/xray-monitor.XXXXXX) || _xray_counts_tmp=""
    if [[ -n "$_xray_counts_tmp" ]]; then
      xray_recent_counts > "$_xray_counts_tmp" 2>/dev/null || true
      declare -A _xray_all_users=() _xray_seen_map=()
      while IFS=$'\t' read -r _xu _xn; do
        [[ -n "$_xu" ]] || continue
        _xray_seen_map["$_xu"]="${_xn:-0}"
        _xray_all_users["$_xu"]=1
      done < "$_xray_counts_tmp"
      for _f in /etc/xray/vless.txt /etc/xray/vmess.txt /etc/xray/trojan.txt; do
        [[ -f "$_f" ]] || continue
        while read -r _xu _xuuid _xexp; do
          [[ -n "$_xu" ]] || continue
          _xray_all_users["$_xu"]=1
        done < "$_f"
      done
      for _xu in $(printf '%s\n' "${!_xray_all_users[@]}" | sort); do
        [[ -n "$_xu" ]] || continue
        _xn="${_xray_seen_map[$_xu]:-0}"
        _xm=$(xray_limit_get "$_xu")
        if [[ -z "$_xm" ]]; then _xm="sin límite"; _xray_has_unlimited=1; else _xray_total_max=$((_xray_total_max + _xm)); fi
        _xray_total_seen=$((_xray_total_seen + _xn))
        if (( _xn > 0 )); then
          if [[ "$_xm" != "sin límite" ]] && (( _xn > _xm )); then
            printf '  %-20s %-9s %s %s\n' "$_xu" "$_xn" "$_xm" "${RED}(Multi-Login)${NC}"
          elif [[ "$_xm" != "sin límite" ]] && (( _xn == _xm )); then
            printf '  %-20s %-9s %s %s\n' "$_xu" "$_xn" "$_xm" "${YELLOW}(al límite)${NC}"
          else
            printf '  %-20s %-9s %s\n' "$_xu" "$_xn" "$_xm"
          fi
        fi
      done
      unset _xray_all_users _xray_seen_map
      rm -f "$_xray_counts_tmp"
    fi
    echo "  ------------------------------------------------"
    echo -e "  Total vistos: ${YELLOW}${_xray_total_seen}${NC} (conexiones en 15 min)"
    echo -e "  Máximo total: ${YELLOW}${_xray_total_max}${NC} (suma de los máximos por cuenta)"
    (( _xray_has_unlimited == 1 )) && echo -e "  ${YELLOW}Nota: hay cuentas sin límite; no se cuentan en el máximo total.${NC}"
    echo "  (fuente: /var/log/xray/access.log; una línea es una conexión vista, no una sesión garantizada)"
    echo "  (Xray no permite expulsar sesiones: el exceso solo se marca aquí y en syslog; para revocar una cuenta, Gestión Xray → Eliminar Cuenta)"
  else
    echo "  Log de acceso de Xray no encontrado."
  fi
  echo ""
  _proto_monitor_table "HYSTERIA v1" "$HYST_USER_DB" "$HYST_LIMIT_TSV" "hysteria-server" "sing-box no expone sesiones por usuario"
  echo ""
  _proto_monitor_table "HYSTERIA 2" "$HYST2_USER_DB" "$HYST2_LIMIT_TSV" "hysteria2-server" "Hysteria 2 no expone sesiones por usuario (trafficStats no está configurado)"
  echo ""
  _proto_monitor_table "ZIVPN" "$ZIVPN_USER_DB" "$ZIVPN_LIMIT_TSV" "zivpn.service" "ZiVPN no expone sesiones por usuario"
  echo ""
  echo -e "${YELLOW}SLOWDNS${NC}"
  if systemctl is-active --quiet server-sldns 2>/dev/null; then svc_state="activo"; else svc_state="inactivo"; fi
  echo "  Servicio: $svc_state"
  echo "  Sesiones en vivo: no se monitorea (SlowDNS no tiene cuentas por cliente)."
  echo ""
  echo -e "${YELLOW}UDP CUSTOM${NC}"
  if systemctl is-active --quiet udp-custom 2>/dev/null; then svc_state="activo"; else svc_state="inactivo"; fi
  echo "  Servicio: $svc_state"
  echo "  Sesiones en vivo: no se monitorea (UDP Custom no tiene cuentas por cliente)."
  echo ""
  echo -e "${YELLOW}SLIPSTREAM${NC}"
  if systemctl is-active --quiet slipstream 2>/dev/null; then svc_state="activo"; else svc_state="inactivo"; fi
  echo "  Servicio: $svc_state | Dominio: ${SLIPSTREAM_DOMAIN:-No configurado}"
  echo "  Sesiones en vivo: no se monitorea (SlipStream no tiene cuentas; es un túnel DNS sin autenticación por usuario)."
  pause_return
}

# --- Service Controls ---
restart_service() {
  local -a services=() _split=()
  local part=""
  if (( $# == 0 )); then echo -e "${RED}restart_service: falta el nombre del servicio.${NC}"; return 1; fi
  for part in "$@"; do
    read -ra _split <<< "$part"
    services+=("${_split[@]}")
  done
  systemctl restart "${services[@]}" 2>/dev/null || true
}

service_control_menu() {
  while true; do
    clear
    echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}"
    echo -e "                   ${BOLD}CONTROL DE SERVICIOS${NC}"
    echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}"
    echo -e "  [${YELLOW}01${NC}] Reiniciar Todos Los Servicios"
    echo -e "  [${YELLOW}02${NC}] Reiniciar SSH"
    echo -e "  [${YELLOW}03${NC}] Reiniciar Proxies WebSocket de Node"
    echo -e "  [${YELLOW}04${NC}] Reiniciar Stunnel y Xray Core"
    echo -e "  [${YELLOW}05${NC}] Reiniciar Squid Proxy y Nginx"
    echo -e "  [${YELLOW}06${NC}] Reiniciar Núcleo UDP (SlowDNS / Hysteria / BadVPN)"
    echo -e "  [${YELLOW}07${NC}] Reiniciar Multiplexor (dnsdist / Slipstream / Dante)"
    echo -e "  [${YELLOW}00${NC}] Atrás\n"
    read -rp "  Selecciona una opción: " opt
    case "$opt" in
      1|01) restart_service "ssh stunnel4 sslh squid nginx server-sldns hysteria-server hysteria2-server badvpn ws-proxy@10080 ws-proxy@25 ws-proxy@2082 ws-proxy@2086 xray slipstream danted dnsdist" "All Services"; pause_return ;;
      2|02) restart_service "ssh" "SSH"; pause_return ;;
      3|03) restart_service "ws-proxy@10080 ws-proxy@25 ws-proxy@2082 ws-proxy@2086" "Node WebSocket Proxies"; pause_return ;;
      4|04) restart_service "stunnel4 xray" "Stunnel & Xray Core"; pause_return ;;
      5|05) restart_service "squid nginx" "Squid Proxy & Nginx"; pause_return ;;
      6|06) restart_service "server-sldns hysteria-server hysteria2-server badvpn" "UDP Core Services"; pause_return ;;
      7|07) restart_service "dnsdist slipstream danted" "Multiplexor (dnsdist/Slipstream/Dante)"; pause_return ;;
      0|00) break ;;
      *) echo -e "${RED}Opción inválida.${NC}"; sleep 1 ;;
    esac
  done
}

# --- Backup & Restore ---
backup_snapshot() {
  local out=""
  echo -e "\nCreando respaldo..."
  out=$(backup_snapshot_quiet) || {
    echo -e "${RED}Error: no se pudo crear el respaldo.${NC}"
    pause_return
    return 1
  }
  echo -e "\n${GREEN}✔ ¡Respaldo creado exitosamente!${NC}\nUbicación: ${YELLOW}$out${NC}"
  echo -e "Restaurar con: ${YELLOW}tar -xzf $out -C /${NC} y luego reiniciar los servicios."
  pause_return
}

restore_snapshot() {
  clear
  echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}"
  echo -e "                   ${BOLD}RESTAURAR CONFIGURACIÓN${NC}"
  echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}"
  _nullglob_was_set=0; shopt -q nullglob && _nullglob_was_set=1
  shopt -s nullglob
  backups=(/root/hextunnel_backup_*.tar.gz)
  (( _nullglob_was_set == 0 )) && shopt -u nullglob
  if [ ${#backups[@]} -eq 0 ]; then echo -e "${RED}  No se encontraron archivos de respaldo en /root/.${NC}"; pause_return; return; fi
  echo -e "  Respaldos Disponibles:\n"
  for i in "${!backups[@]}"; do printf "  [${YELLOW}%02d${NC}] %s\n" $((i+1)) "$(basename "${backups[$i]}")"; done
  echo -e "\n  [${YELLOW}00${NC}] Cancelar\n"
  read -rp "  Selecciona respaldo a restaurar: " sel
  if [[ "$sel" == "00" || "$sel" == "0" ]]; then return; fi
  if ! [[ "$sel" =~ ^[0-9]+$ ]] || [ "$sel" -le 0 ] || [ "$sel" -gt "${#backups[@]}" ]; then echo -e "${RED}Selección inválida.${NC}"; pause_return; return; fi
  idx=$((sel-1))
  if [ -n "${backups[$idx]}" ]; then
    echo -e "\nRestaurando ${YELLOW}$(basename "${backups[$idx]}")${NC}..."
  tar -tzf "${backups[$idx]}" >/dev/null 2>&1 || { echo -e "${RED}Error: el archivo de respaldo no es válido.${NC}"; pause_return; return; }
  echo -e "\nContenido del respaldo:"
  tar -tzf "${backups[$idx]}" 2>/dev/null | head -n 20
  read -rp "¿Restaurar este respaldo? Se sobrescribirá la configuración actual. [y/N]: " _confirm
  [[ "$_confirm" =~ ^[Yy]$ ]] || { echo "Restauración cancelada."; pause_return; return; }
    tar -xzf "${backups[$idx]}" -C /
    systemctl daemon-reload; systemctl restart ssh stunnel4 sslh squid nginx server-sldns hysteria-server badvpn ws-proxy@10080 ws-proxy@25 ws-proxy@2082 ws-proxy@2086 xray slipstream danted dnsdist 2>/dev/null || true
    echo -e "${GREEN}✔ ¡Restauración completa!${NC}"
  else echo -e "${RED}Selección inválida.${NC}"; fi
  pause_return
  (( _nullglob_was_set == 0 )) && shopt -u nullglob 2>/dev/null || true
}

# --- System Utilities ---
utilities_menu() {
  while true; do
    clear
    echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}"
    echo -e "                   ${BOLD}UTILIDADES DEL SISTEMA${NC}"
    echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}"
    echo -e "  [${YELLOW}1${NC}] Activar BBR Nativo del Kernel (Rápido y Silencioso)"
    echo -e "  [${YELLOW}2${NC}] Verificar Desbloqueos de Netflix y Streaming (Inglés)"
    echo -e "  [${YELLOW}0${NC}] Atrás\n"
    read -rp "  Selecciona una opción: " subopt
    case "$subopt" in 
      1) 
         echo -e "\nActivando BBR Nativo del Kernel..."
         sed -i '/net.core.default_qdisc/d' /etc/sysctl.conf
         sed -i '/net.ipv4.tcp_congestion_control/d' /etc/sysctl.conf
         echo "net.core.default_qdisc=fq" >> /etc/sysctl.conf
         echo "net.ipv4.tcp_congestion_control=bbr" >> /etc/sysctl.conf
         sysctl -p >/dev/null 2>&1
         if [[ "$(sysctl net.ipv4.tcp_congestion_control 2>/dev/null)" == *"bbr"* ]]; then echo -e "${GREEN}✔ ¡BBR Activado Exitosamente!${NC}"
         else echo -e "${RED}✖ Fallo al activar BBR (puede que el kernel no lo soporte).${NC}"; fi
         pause_return
         ;; 
      2) 
         clear
         echo -e "${YELLOW}Ejecutando Verificación de Restricción Regional (Inglés)...${NC}\n"
         hextunnel doctor 2>/dev/null || echo -e "${YELLOW}hextunnel doctor no disponible en esta instalación.${NC}"
         echo ""
         pause_return 
         ;;
      0) break ;;
      *) echo -e "${RED}Opción inválida.${NC}"; sleep 1 ;;
    esac
  done
}

# --- Domain & DNS Management ---
change_domain() {
    clear
    echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}"
    echo -e "                 ${BOLD}CAMBIAR DOMINIO DEL SERVIDOR${NC}"
    echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}"
    current_dom=$(cat /etc/deekayvpn/domain.txt 2>/dev/null || echo "No configurado")
    current_cert=$(cat /etc/xray/cert_type 2>/dev/null || echo "desconocido")
    echo -e " Dominio/IP Actual: ${YELLOW}$current_dom${NC}  (certificado: ${YELLOW}$current_cert${NC})\n"
    read -rp " Ingresa Nuevo Dominio o IP: " new_dom
  if ! valid_domain "$new_dom"; then echo -e "${RED}Error: dominio inválido.${NC}"; pause_return; return; fi

    if [ -z "$new_dom" ]; then echo -e "\n${RED}Acción cancelada.${NC}"; pause_return; return; fi
    if [ "$new_dom" = "$current_dom" ]; then echo -e "\n${RED}Es el mismo dominio/IP, sin cambios.${NC}"; pause_return; return; fi

    SERVER_IP=$(curl -4 -s --max-time 2 https://ipv4.icanhazip.com || hostname -I | awk '{print $1}')

    if [[ "$new_dom" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        echo -e "\n${YELLOW}Generando certificado autofirmado para la IP $new_dom...${NC}"
        systemctl stop xray 2>/dev/null || true
        openssl req -x509 -nodes -days 3650 -newkey rsa:2048 \
          -keyout /etc/xray/xray.key \
          -out /etc/xray/xray.crt \
          -subj "/CN=${new_dom}/O=HexTunnel/C=US"
        echo "selfsigned" > /etc/xray/cert_type
        rm -f /etc/cron.d/certbot-renew
        NEW_CERT_TYPE="selfsigned"
    else
        echo -e "\n${YELLOW}Verificando que $new_dom resuelva a $SERVER_IP...${NC}"
        command -v dig >/dev/null 2>&1 || apt-get install -y dnsutils >/dev/null 2>&1
        DOMAIN_IP=$(dig +short "$new_dom" @8.8.8.8 | tail -1)
        if [ "$DOMAIN_IP" != "$SERVER_IP" ]; then
            echo -e "\n${RED}✘ ERROR: $new_dom no apunta a $SERVER_IP todavía.${NC}"
            echo -e "  Crea/corrige el registro A en tu DNS y vuelve a intentar. No se cambió nada."
            pause_return; return
        fi
        echo -e "${GREEN}Dominio verificado. Solicitando certificado Let's Encrypt...${NC}"
        command -v certbot >/dev/null 2>&1 || apt-get install -y certbot >/dev/null 2>&1
        systemctl stop xray 2>/dev/null || true
        systemctl stop nginx 2>/dev/null || true
        if ! certbot certonly --standalone --non-interactive --agree-tos --email "admin@${new_dom}" -d "${new_dom}"; then
            echo -e "\n${RED}✘ Falló la emisión del certificado Let's Encrypt. No se cambió el dominio.${NC}"
            systemctl start xray 2>/dev/null || true
            pause_return; return
        fi
        cp "/etc/letsencrypt/live/${new_dom}/fullchain.pem" /etc/xray/xray.crt
        cp "/etc/letsencrypt/live/${new_dom}/privkey.pem" /etc/xray/xray.key
        echo "letsencrypt" > /etc/xray/cert_type
        NEW_CERT_TYPE="letsencrypt"

        mkdir -p /etc/letsencrypt/renewal-hooks/deploy
        cat <<'EOF_RENEW' > /etc/letsencrypt/renewal-hooks/deploy/hex-tunnel.sh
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
        chmod +x /etc/letsencrypt/renewal-hooks/deploy/hex-tunnel.sh
        echo "0 3 * * * root certbot renew --quiet --deploy-hook /etc/letsencrypt/renewal-hooks/deploy/hex-tunnel.sh" > /etc/cron.d/certbot-renew
    fi

    chmod 644 /etc/xray/xray.crt
    chmod 600 /etc/xray/xray.key
    cat /etc/xray/xray.key /etc/xray/xray.crt > /etc/stunnel/stunnel.pem
    chmod 600 /etc/stunnel/stunnel.pem
    chown root:root /etc/stunnel/stunnel.pem

    echo "$new_dom" > /etc/deekayvpn/domain.txt
    DOMAIN="$new_dom"

    systemctl start xray 2>/dev/null || true
    if ! /usr/local/bin/xray run -test -config /etc/xray/config.json >/dev/null 2>&1; then
        echo -e "\n${RED}✘ Advertencia: el nuevo certificado no pasó la validación de Xray.${NC}"
    fi
    systemctl restart xray stunnel4 2>/dev/null || true
    systemctl restart nginx 2>/dev/null || true

    echo -e "\n${GREEN}✔ Dominio actualizado a: $new_dom${NC}"
    echo -e "${GREEN}✔ Certificado regenerado (${NEW_CERT_TYPE}) y Xray/Stunnel reiniciados.${NC}"
    echo -e "${YELLOW}Nota: los enlaces vless/vmess/trojan que ya diste a usuarios usaban el dominio/cert${NC}"
    echo -e "${YELLOW}anterior. Genera enlaces nuevos desde el menú de Xray (opción 4, Mostrar Enlaces).${NC}"
    pause_return
}

change_slowdns() {
    clear
    echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}"
    echo -e "               ${BOLD}CAMBIAR NAMESERVER DE SLOWDNS${NC}"
    echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}"
    svc_file="/etc/systemd/system/server-sldns.service"
    if [ ! -f "$svc_file" ]; then echo -e "${RED}Archivo de servicio SlowDNS no encontrado.${NC}"; pause_return; return; fi
    current_ns=$(grep 'ExecStart=' "$svc_file" | sed 's/.*server\.key \([^ ]*\) .*/\1/')
    echo -e " Nameserver Actual: ${YELLOW}$current_ns${NC}\n"
    read -rp " Ingresa Nuevo Nameserver (ej. ns1.dominio.com): " new_ns
  if ! valid_domain "$new_ns"; then echo -e "${RED}Error: nameserver inválido.${NC}"; pause_return; return; fi
    ss_dom=$(cat /etc/deekayvpn/slipstream_domain.txt 2>/dev/null || echo "")
    if [ -n "$new_ns" ] && [ "$new_ns" = "$ss_dom" ]; then
        echo -e "\n${RED}✘ Ese dominio ya lo usa Slipstream. dnsdist enruta por dominio, no pueden ser iguales.${NC}"
        pause_return; return
    fi
    if [ -n "$new_ns" ] && [ "$new_ns" != "$current_ns" ]; then
        sed -i "s/$current_ns/$new_ns/g" "$svc_file"
  mkdir -p /etc/deekayvpn 2>/dev/null || true
  printf '%s\n' "$new_ns" > /etc/deekayvpn/slowdns_ns.txt 2>/dev/null || true
  chmod 600 /etc/deekayvpn/slowdns_ns.txt 2>/dev/null || true
        systemctl daemon-reload; systemctl restart server-sldns
        echo -e "\n${GREEN}✔ Nameserver de SlowDNS actualizado a: $new_ns${NC}"
    else echo -e "\n${RED}Acción cancelada o se ingresó el mismo NS.${NC}"; fi
    pause_return
}

change_slipstream() {
    clear
    echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}"
    echo -e "                     ${BOLD}SLIPSTREAM${NC}"
    echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}"
    svc_file="/etc/systemd/system/slipstream.service"
    dnsdist_conf="/etc/dnsdist/dnsdist.conf"
    sldns_svc="/etc/systemd/system/server-sldns.service"

    if [ ! -f "$svc_file" ]; then
        echo -e " SlipStream no está instalado en este servidor."
        read -rp " ¿Deseas instalarlo ahora? [y/N]: " ans
        if ! [[ "$ans" =~ ^[Yy]$ ]]; then echo -e "\n${RED}Cancelado.${NC}"; pause_return; return; fi
        install_slipstream
        return
    fi

    current_dom=$(cat /etc/deekayvpn/slipstream_domain.txt 2>/dev/null || echo "No configurado")
    echo -e " Dominio Actual: ${YELLOW}$current_dom${NC}\n"
    read -rp " Ingresa Nuevo Dominio (enter para dejarlo igual): " new_dom
  if ! valid_domain "$new_dom"; then echo -e "${RED}Error: dominio inválido.${NC}"; pause_return; return; fi
    [ -z "$new_dom" ] && { echo -e "\n${RED}Sin cambios.${NC}"; pause_return; return; }
    current_ns=$(grep 'ExecStart=' "$sldns_svc" 2>/dev/null | sed 's/.*server\.key \([^ ]*\) .*/\1/')
    if [ "$new_dom" = "$current_ns" ]; then
        echo -e "\n${RED}✘ Ese dominio ya lo usa SlowDNS. dnsdist enruta por dominio, no pueden ser iguales.${NC}"
        pause_return; return
    fi
    if [ "$new_dom" != "$current_dom" ]; then
        sed -i "s/--domain ${current_dom} /--domain ${new_dom} /" "$svc_file"
        [ -f "$dnsdist_conf" ] && sed -i "s/${current_dom}\./${new_dom}./g" "$dnsdist_conf"
        echo "$new_dom" > /etc/deekayvpn/slipstream_domain.txt
        systemctl daemon-reload; systemctl restart slipstream dnsdist
        echo -e "\n${GREEN}✔ Dominio de Slipstream actualizado a: $new_dom${NC}"
    else echo -e "\n${RED}Se ingresó el mismo dominio, sin cambios.${NC}"; fi
    pause_return
}

# Instala SlipStream + Dante SOCKS + dnsdist en un servidor donde ya corre SlowDNS.
# Mueve SlowDNS del puerto 53 público a uno interno y pone dnsdist al frente como multiplexor.
install_slipstream() {
    clear
    echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}"
    echo -e "                 ${BOLD}INSTALAR SLIPSTREAM${NC}"
    echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}"

    sldns_svc="/etc/systemd/system/server-sldns.service"
    if [ ! -f "$sldns_svc" ]; then
        echo -e "${RED}No se encontró el servicio de SlowDNS. Este servidor no tiene la base esperada.${NC}"
        pause_return; return
    fi
    current_ns=$(grep 'ExecStart=' "$sldns_svc" | sed 's/.*server\.key \([^ ]*\) .*/\1/')

    SlowDNS_Internal_Port='5301'
    Slipstream_Internal_Port='5300'
    SlipstreamSocksPort='1080'
    SlipstreamInstallDir='/opt/slipstream-rust'
    SlipstreamPinnedCommit='bc772dd07d9a136dbd7553b0da575526de207847'
    DnsdistConf='/etc/dnsdist/dnsdist.conf'

    read -rp " Ingresa el dominio para SlipStream (ej. ss.${current_ns}): " -e -i "ss.${current_ns}" SlipstreamDomain
    while [ "$SlipstreamDomain" = "$current_ns" ]; do
        echo -e "\n${RED}✘ No puede ser igual al Nameserver de SlowDNS ($current_ns).${NC}"
        read -rp " Ingresa un dominio distinto para SlipStream: " -e -i "ss.$current_ns" SlipstreamDomain
    done

    echo -e "\n${GREEN}Instalando dependencias...${NC}"
    command -v danted >/dev/null 2>&1 || apt-get install -y dante-server
    command -v dnsdist >/dev/null 2>&1 || apt-get install -y dnsdist
    apt-get install -y cmake pkg-config libssl-dev build-essential git >/dev/null 2>&1

    echo -e "${GREEN}Moviendo SlowDNS al puerto interno ${SlowDNS_Internal_Port}...${NC}"
    sed -i "s|-udp [^ ]* -privkey-file|-udp 127.0.0.1:${SlowDNS_Internal_Port} -privkey-file|" "$sldns_svc"
    systemctl daemon-reload; systemctl restart server-sldns

    echo -e "${GREEN}Configurando Dante SOCKS...${NC}"
    EXT_IP="$(ip -4 addr show scope global 2>/dev/null | awk '/inet/{print $2}' | cut -d/ -f1 | head -1)"
    [ -z "$EXT_IP" ] && EXT_IP="$(curl -s --max-time 5 https://ifconfig.me 2>/dev/null)"
    cat > /etc/danted.conf <<DANTE_EOF
logoutput: syslog

internal: 127.0.0.1 port = ${SlipstreamSocksPort}
external: ${EXT_IP}

socksmethod: none
clientmethod: none

client pass {
    from: 127.0.0.1/32 to: 0.0.0.0/0
    log: connect disconnect error
}

socks pass {
    from: 127.0.0.1/32 to: 0.0.0.0/0
    protocol: tcp udp
    log: connect disconnect error
}
DANTE_EOF
    systemctl restart danted || { echo "ERROR: no se pudo reiniciar Dante." >&2; pause_return; return 1; }
    systemctl enable danted >/dev/null 2>&1 || echo "ADVERTENCIA: no se pudo habilitar Dante." >&2

    echo -e "${GREEN}Instalando Rust (si hace falta)...${NC}"
    # No se instala Rust automáticamente: el instalador Rust heredado
    # ejecutaba código remoto mutable.
    if ! command -v cargo &>/dev/null; then
        echo "ERROR: cargo no está instalado. Instala Rust (rustup oficial o el módulo mantenido) y vuelve a intentarlo." >&2
        pause_return; return 1
    fi
    source "$HOME/.cargo/env" 2>/dev/null || true

    echo -e "${GREEN}Clonando y compilando Slipstream (esto tarda unos minutos)...${NC}"
    if [ -d "$SlipstreamInstallDir/.git" ]; then
        cd "$SlipstreamInstallDir" || { echo "ERROR: no se pudo entrar a $SlipstreamInstallDir." >&2; pause_return; return 1; }
    else
        rm -rf "$SlipstreamInstallDir"
        git clone --quiet https://github.com/Mygod/slipstream-rust.git "$SlipstreamInstallDir" || { echo "ERROR: no se pudo clonar slipstream-rust." >&2; pause_return; return 1; }
        cd "$SlipstreamInstallDir" || { echo "ERROR: no se pudo entrar a $SlipstreamInstallDir." >&2; pause_return; return 1; }
    fi
    git fetch --quiet origin || { echo "ERROR: no se pudo actualizar slipstream-rust." >&2; pause_return; return 1; }
    git checkout --quiet "$SlipstreamPinnedCommit" || { echo "ERROR: no se pudo fijar slipstream-rust en $SlipstreamPinnedCommit." >&2; pause_return; return 1; }
    if [[ "$(git rev-parse HEAD)" != "$SlipstreamPinnedCommit" ]]; then
        echo "ERROR: slipstream-rust no quedó en el commit fijado $SlipstreamPinnedCommit." >&2
        pause_return; return 1
    fi
    git submodule update --init --recursive --quiet || { echo "ERROR: no se pudieron actualizar los submódulos de slipstream-rust." >&2; pause_return; return 1; }
    cargo build --release -p slipstream-server --quiet 2>&1 || { echo "ERROR: falló la compilación de slipstream-server." >&2; pause_return; return 1; }
    cd /root

    cat > /etc/systemd/system/slipstream.service <<SLIPSTREAM_EOF
[Unit]
Description=Slipstream DNS Tunnel Server
After=network.target danted.service
Wants=danted.service

[Service]
Type=simple
ExecStart=${SlipstreamInstallDir}/target/release/slipstream-server \\
    --dns-listen-port ${Slipstream_Internal_Port} \\
    --target-address 127.0.0.1:${SlipstreamSocksPort} \\
    --domain ${SlipstreamDomain} \\
    --cert ${SlipstreamInstallDir}/cert.pem \\
    --key ${SlipstreamInstallDir}/key.pem \\
    --reset-seed ${SlipstreamInstallDir}/reset-seed
WorkingDirectory=${SlipstreamInstallDir}
Restart=always
RestartSec=5
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
SLIPSTREAM_EOF
    systemctl daemon-reload
    systemctl enable slipstream >/dev/null 2>&1 || echo "ADVERTENCIA: no se pudo habilitar SlipStream." >&2
    systemctl restart slipstream || { echo "ERROR: no se pudo reiniciar SlipStream." >&2; pause_return; return 1; }
    echo "$SlipstreamDomain" > /etc/deekayvpn/slipstream_domain.txt
    chmod 600 /etc/deekayvpn/slipstream_domain.txt

    echo -e "${GREEN}Configurando dnsdist como multiplexor en el puerto 53...${NC}"
    mkdir -p "$(dirname "$DnsdistConf")"
    cat > "$DnsdistConf" <<DNSDIST_EOF
setLocal("0.0.0.0:53")

newServer({address="127.0.0.1:${SlowDNS_Internal_Port}", name="slowdns"})
newServer({address="127.0.0.1:${Slipstream_Internal_Port}", name="slipstream"})

addAction(SuffixMatchNodeRule("${current_ns}."), PoolAction("slowdns_pool"))
setPoolServers("slowdns_pool", {getServer(0)})

addAction(SuffixMatchNodeRule("${SlipstreamDomain}."), PoolAction("slipstream_pool"))
setPoolServers("slipstream_pool", {getServer(1)})

addAction(AllRule(), DropAction())
DNSDIST_EOF
    systemctl daemon-reload
    systemctl enable dnsdist >/dev/null 2>&1 || echo "ADVERTENCIA: no se pudo habilitar dnsdist." >&2
    systemctl restart dnsdist || { echo "ERROR: no se pudo reiniciar dnsdist." >&2; pause_return; return 1; }

    if systemctl is-active --quiet slipstream && systemctl is-active --quiet dnsdist && systemctl is-active --quiet danted; then
        echo -e "\n${GREEN}✔ SlipStream instalado y multiplexado con SlowDNS en el puerto 53.${NC}"
        echo -e "  Dominio SlipStream : ${YELLOW}${SlipstreamDomain}${NC}"
        echo -e "  SOCKS interno      : 127.0.0.1:${SlipstreamSocksPort}"
    else
        echo -e "\n${RED}Algo no arrancó bien. Revisa:${NC}"
        echo -e "  journalctl -u slipstream --no-pager -n 30"
        echo -e "  journalctl -u dnsdist --no-pager -n 30"
        echo -e "  journalctl -u danted --no-pager -n 30"
    fi
    pause_return
}

change_status() {
    clear
    echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}"
    echo -e "             ${BOLD}CAMBIAR MENSAJE DE STATUS (WS)${NC}"
    echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}"
    proxy_file="/etc/socksproxy/proxy.js"
    if [ ! -f "$proxy_file" ]; then echo -e "${RED}Archivo proxy.js no encontrado.${NC}"; pause_return; return; fi
    line_num=$(grep -n "clientSocket.write('HTTP/1.1 101" "$proxy_file" | head -n1 | cut -d: -f1)
    if [ -z "$line_num" ]; then echo -e "${RED}No se encontró la línea de status en proxy.js.${NC}"; pause_return; return; fi
    current_status=$(sed -n "${line_num}p" "$proxy_file" | sed 's/^[[:space:]]*//')
    echo -e " Línea Actual:\n ${YELLOW}${current_status}${NC}\n"
    echo -e " Escribe el mensaje completo, libre: texto plano o HTML"
    echo -e " (ej: <font color=\"red\">Mi Texto</font> <b>Extra</b>)."
    echo -e " Nota: no uses comillas simples (') dentro del mensaje.\n"
    read -rp " Nuevo Mensaje de Status: " new_status
    if [ -n "$new_status" ]; then
        esc_msg=$(printf '%s' "$new_status" | sed "s/'/’/g")
        awk -v ln="$line_num" -v msg="$esc_msg" 'NR==ln{printf "            clientSocket.write(%cHTTP/1.1 101 %s\\r\\n\\r\\n%c);\n", 39, msg, 39; next} {print}' "$proxy_file" > "${proxy_file}.tmp" && mv "${proxy_file}.tmp" "$proxy_file"
        for u in $(systemctl list-units --all --type=service --no-legend 'ws-proxy@*' 2>/dev/null | awk '{print $1}'); do systemctl restart "$u"; done
        echo -e "\n${GREEN}✔ Mensaje de status actualizado.${NC}"
    else echo -e "\n${RED}Acción cancelada.${NC}"; fi
    pause_return
}

change_banner() {
    clear
    echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}"
    echo -e "                 ${BOLD}EDITAR BANNER (SSH / STUNNEL)${NC}"
    echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}"
    echo -e " Se abrirá el banner en nano para que lo edites a tu gusto."
    echo -e " Guarda con ${YELLOW}CTRL+O${NC} + ENTER y sal con ${YELLOW}CTRL+X${NC}.\n"
    read -rp " Presiona ENTER para continuar o escribe 0 para cancelar: " conf
    if [ "$conf" = "0" ]; then echo -e "\n${RED}Acción cancelada.${NC}"; pause_return; return; fi
    nano /etc/zorro-luffy
    systemctl restart ssh stunnel4 2>/dev/null
    echo -e "\n${GREEN}✔ Banner actualizado y servicios reiniciados.${NC}"
    pause_return
}

# --- Advanced / Danger Zone ---
advanced_menu() {
  while true; do
    clear
    echo -e "${RED}══════════════════════════════════════════════════════════════${NC}"
    echo -e "                     ${BOLD}CONFIGURACIÓN AVANZADA${NC}"
    echo -e "${RED}══════════════════════════════════════════════════════════════${NC}"
    echo -e "  [${YELLOW}01${NC}] Ver JSON Crudo de Hysteria"
    echo -e "  [${YELLOW}02${NC}] Ver Logs de Acciones de Servicios (Journalctl)"
    echo -e "  [${YELLOW}03${NC}] Cambiar Dominio/IP del Servidor"
    echo -e "  [${YELLOW}04${NC}] Cambiar Nameserver de SlowDNS (NS)"
    echo -e "  [${RED}05${NC}] Desinstalar Script Completo (Peligro)"
    echo -e "  [${YELLOW}06${NC}] Cambiar Mensaje de Status (WS, HTML/Texto Libre)"
    echo -e "  [${YELLOW}07${NC}] Editar Banner (SSH / Stunnel)"
    echo -e "  [${YELLOW}08${NC}] SlipStream (Instalar / Cambiar Dominio)"
    echo -e "  [${YELLOW}09${NC}] Reiniciar UDP Core (SlowDNS/Hysteria/ZiVPN/UDP-Custom)"
    echo -e "  [${YELLOW}00${NC}] Atrás\n"
    read -rp "  Selecciona una opción: " opt
    case "$opt" in
      1|01) clear; cat /etc/hysteria1/config.json 2>/dev/null || echo "No encontrado."; pause_return ;;
    2|02) 
        clear; echo -e "[1] SSH  [2] WS-Proxies  [3] Hysteria  [4] Stunnel  [5] SlowDNS  [6] Xray  [7] Slipstream  [8] dnsdist (Multiplexor)  [9] Dante SOCKS  [10] Hysteria 2\n"
        read -rp "Selecciona log: " lopt
        case "$lopt" in
          1) journalctl -u ssh -n 50 --no-pager ;;
          2) journalctl -u ws-proxy@10080 -n 50 --no-pager ;;
          3) journalctl -u hysteria-server -n 50 --no-pager ;;
          4) journalctl -u stunnel4 -n 50 --no-pager ;;
          5) journalctl -u server-sldns -n 50 --no-pager ;;
          6) journalctl -u xray -n 50 --no-pager ;;
          7) journalctl -u slipstream -n 50 --no-pager ;;
          8) journalctl -u dnsdist -n 50 --no-pager ;;
          9) journalctl -u danted -n 50 --no-pager ;;
          10) journalctl -u hysteria2-server -n 50 --no-pager ;;
        *) echo -e "${RED}Opción inválida.${NC}"; sleep 1;; esac; pause_return ;;
      3|03) change_domain ;;
      4|04) change_slowdns ;;
      8|08) change_slipstream ;;
      6|06) change_status ;;
      7|07) change_banner ;;
      9|09) restart_service "server-sldns hysteria-server hysteria2-server badvpn udp-custom zivpn" "UDP Core Services"; pause_return ;;
      5|05) remove_script ;;
      0|00) break ;;
    *) echo -e "${RED}Opción inválida.${NC}"; sleep 1;;
    esac
  done
}

remove_script() {
  local ans ans2 v_all v_default
  echo -e "${RED}ADVERTENCIA: Esto eliminará Hex Tunnel, sus configuraciones y el framework modular.${NC}"
  read -rp "¿Desinstalar todo? [y/N]: " ans
  [[ "$ans" =~ ^[Yy]$ ]] || { echo "Desinstalación cancelada."; pause_return; return; }
  read -rp "Escribe DESINSTALAR para confirmar: " ans2
  [[ "$ans2" == "DESINSTALAR" ]] || { echo "Desinstalación cancelada."; pause_return; return; }
  v_all=0; v_default=0
  if [[ -f /etc/deekayvpn/ipv6-state.env ]]; then
    v_all=$(grep -E '^all=' /etc/deekayvpn/ipv6-state.env 2>/dev/null | cut -d= -f2 | tr -dc '01' || echo 0)
    v_default=$(grep -E '^default=' /etc/deekayvpn/ipv6-state.env 2>/dev/null | cut -d= -f2 | tr -dc '01' || echo 0)
    [[ -z "$v_all" ]] && v_all=0
    [[ -z "$v_default" ]] && v_default=0
  fi
  systemctl disable --now hextunnel-license-renew.timer hextunnel-license-renew.service 2>/dev/null || true
  systemctl disable --now hextunnel-ssh-limit.timer hextunnel-ssh-limit.service 2>/dev/null || true
  systemctl stop "ws-proxy@*" server-sldns badvpn hysteria-server hysteria2-server sslh stunnel4 squid nginx xray slipstream danted dnsdist zivpn.service slowdns 2>/dev/null || true
  systemctl disable "ws-proxy@*" ws-proxy@.service server-sldns badvpn hysteria-server hysteria2-server xray slipstream danted dnsdist zivpn.service slowdns 2>/dev/null || true
  systemctl daemon-reload 2>/dev/null || true
  rm -rf /etc/deekayvpn /etc/slowdns /etc/socksproxy /etc/xray /etc/hysteria /etc/hysteria1 /etc/hysteria2 /usr/local/bin/hysteria2 /usr/local/libexec/hysteria2-auth /etc/dnsdist /etc/danted.conf /opt/slipstream-rust /usr/local/bin/menu /usr/bin/menu /usr/bin/Menu
  rm -rf /opt/hextunnel /etc/hextunnel /var/lib/hextunnel /var/backups/hextunnel
  rm -f /usr/local/bin/hextunnel* 2>/dev/null || true
  echo "$v_all" > /proc/sys/net/ipv6/conf/all/disable_ipv6 2>/dev/null || true
  echo "$v_default" > /proc/sys/net/ipv6/conf/default/disable_ipv6 2>/dev/null || true
  sysctl -w net.ipv6.conf.all.disable_ipv6="$v_all" net.ipv6.conf.default.disable_ipv6="$v_default" 2>/dev/null || true
  sed -i '/disable_ipv6/d' /etc/deekaystartup 2>/dev/null || true
  rm -f /etc/sysctl.d/99-disable-ipv6.conf 2>/dev/null || true
  echo -e "${GREEN}Eliminación completa.${NC}"
  echo "Se eliminaron: servicios heredados, framework modular (/opt/hextunnel, /etc/hextunnel), temporizadores de licencia/límite SSH y el menú."
  echo "IPv6 restaurado a su estado previo a la instalación (all=$v_all, default=$v_default)."
  pause_return
}

# --- Main Dashboard ---
update_xray_core() {
  local arch asset ver tmpdir expected actual old_bin
  ver="v26.5.9"
  case "$(uname -m 2>/dev/null)" in
    x86_64|amd64) asset="Xray-linux-64.zip" ;;
    aarch64|arm64) asset="Xray-linux-arm64-v8a.zip" ;;
    *) echo -e "${RED}Arquitectura no soportada: $(uname -m 2>/dev/null).${NC}"; pause_return; return 1 ;;
  esac
  command -v wget >/dev/null 2>&1 || { echo -e "${RED}wget no disponible.${NC}"; pause_return; return 1; }
  command -v unzip >/dev/null 2>&1 || { echo -e "${RED}unzip no disponible.${NC}"; pause_return; return 1; }
  command -v sha256sum >/dev/null 2>&1 || { echo -e "${RED}sha256sum no disponible.${NC}"; pause_return; return 1; }
  tmpdir="$(mktemp -d /tmp/xray-update.XXXXXX)" || { echo -e "${RED}No se pudo crear el directorio temporal.${NC}"; pause_return; return 1; }
  echo "Descargando Xray Core ${ver} (${asset})..."
  if ! wget -qO "$tmpdir/xray.zip" "https://github.com/XTLS/Xray-core/releases/download/${ver}/${asset}"; then
    echo -e "${RED}Error: no se pudo descargar Xray ${ver}.${NC}"; rm -rf "$tmpdir"; pause_return; return 1
  fi
  if ! wget -qO "$tmpdir/xray.zip.dgst" "https://github.com/XTLS/Xray-core/releases/download/${ver}/${asset}.dgst"; then
    echo -e "${RED}Error: no se pudo descargar el digest de Xray ${ver}.${NC}"; rm -rf "$tmpdir"; pause_return; return 1
  fi
  expected=$(awk '$1=="SHA2-256"{print $2; exit}' "$tmpdir/xray.zip.dgst" 2>/dev/null || true)
  actual=$(sha256sum "$tmpdir/xray.zip" 2>/dev/null | awk '{print $1}')
  if [[ -z "$expected" || "$actual" != "$expected" ]]; then
    echo -e "${RED}Error: el checksum SHA-256 de Xray ${ver} no coincide.${NC}"; rm -rf "$tmpdir"; pause_return; return 1
  fi
  if ! unzip -q -o "$tmpdir/xray.zip" -d "$tmpdir/xray" 2>/dev/null; then
    echo -e "${RED}Error: no se pudo descomprimir Xray ${ver}.${NC}"; rm -rf "$tmpdir"; pause_return; return 1
  fi
  [[ -x "$tmpdir/xray/xray" ]] || { echo -e "${RED}Error: el paquete no contiene el binario xray.${NC}"; rm -rf "$tmpdir"; pause_return; return 1; }
  old_bin="/usr/local/bin/xray.bak.$(date +%Y%m%d%H%M%S)"
  systemctl stop xray 2>/dev/null || true
  if [[ -f /usr/local/bin/xray ]]; then
    cp -a /usr/local/bin/xray "$old_bin" 2>/dev/null || { echo -e "${RED}Error: no se pudo respaldar el binario actual.${NC}"; systemctl start xray 2>/dev/null || true; rm -rf "$tmpdir"; pause_return; return 1; }
  fi
  if ! mv -f "$tmpdir/xray/xray" /usr/local/bin/xray 2>/dev/null; then
    echo -e "${RED}Error: no se pudo instalar el nuevo binario.${NC}"
    [[ -f "$old_bin" ]] && cp -a "$old_bin" /usr/local/bin/xray 2>/dev/null || true
    systemctl start xray 2>/dev/null || true; rm -rf "$tmpdir"; pause_return; return 1
  fi
  chmod +x /usr/local/bin/xray 2>/dev/null || true
  if ! /usr/local/bin/xray version >/dev/null 2>&1; then
    echo -e "${RED}Error: el nuevo binario no ejecuta. Restaurando respaldo.${NC}"
    [[ -f "$old_bin" ]] && cp -a "$old_bin" /usr/local/bin/xray 2>/dev/null || true
    systemctl start xray 2>/dev/null || true; rm -rf "$tmpdir"; pause_return; return 1
  fi
  systemctl start xray 2>/dev/null || true
  if systemctl is-active --quiet xray 2>/dev/null; then
    echo -e "${GREEN}✔ ¡Xray actualizado a ${ver}!${NC}"
    [[ -f "$old_bin" ]] && echo -e "Respaldo anterior: ${YELLOW}$old_bin${NC}"
  else
    echo -e "${RED}Error: xray no levantó tras la actualización. Respaldo en ${old_bin}.${NC}"
    rm -rf "$tmpdir"; pause_return; return 1
  fi
  rm -rf "$tmpdir"
  pause_return
}
draw_header() {
  local os_name=$(. /etc/os-release 2>/dev/null; echo "${ID:-UNKNOWN}" | tr '[:lower:]' '[:upper:]')
  local os_ver=$(. /etc/os-release 2>/dev/null; echo "${VERSION_ID:-}")
  local os="${os_name} ${os_ver}"
  local arch=$(uname -m)
  local cores=$(cpu_count)
  local ip=$(server_ip)
  local time=$(date '+%H:%M %Z')
  local status=$(server_status)
  local ram=$(ram_percent)
  local cpu=$(cpu_percent)
  local buf=$(buffer_mem)

  echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
  echo -e "${BLUE}       >>>>>  🐉  ${YELLOW}${BOLD}Hex Auto${NC}${BLUE}  ✸  ${YELLOW}${BOLD}Por JotchuaDevz${NC}${BLUE}  🐉  <<<<<${NC}"
  echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
  printf "  ${WHITE}%-5s${NC} ${YELLOW}%-17s${NC} ${WHITE}%-6s${NC} ${YELLOW}%-14s${NC} ${WHITE}%-7s${NC} ${YELLOW}%s${NC}\n" "OS:" "$os" "Arch:" "$arch" "Cores:" "$cores"
  printf "  ${WHITE}%-5s${NC} ${YELLOW}%-17s${NC} ${WHITE}%-6s${NC} ${YELLOW}%-14s${NC} ${WHITE}%-7s${NC} %s\n" "IP:" "$ip" "Time:" "$time" "Status:" "$status"
  echo -e "${CYAN}------------------------ ${BOLD}Puertos Abiertos${NC} ${CYAN}------------------------${NC}"
  printf "  ${WHITE}• %-12s${NC} ${GREEN}%-22s${NC} ${WHITE}• %-13s${NC} ${GREEN}%s${NC}\n" "SSH:" "22, 299" "System-DNS:" "53"
  printf "  ${WHITE}• %-12s${NC} ${GREEN}%-22s${NC} ${WHITE}• %-13s${NC} ${GREEN}%s${NC}\n" "WEB-Nginx:" "85" "SSL:" "443"
  printf "  ${WHITE}• %-12s${NC} ${GREEN}%-22s${NC} ${WHITE}• %-13s${NC} ${GREEN}%s${NC}\n" "SSL/PYTHON:" "443"  "Squid:" "3128, 8000"
  printf "  ${WHITE}• %-12s${NC} ${GREEN}%-22s${NC} ${WHITE}• %-13s${NC} ${GREEN}%s${NC}\n" "WS/PYTHON:" "80, 8080, 8880" "BadVPN:" "7300"
  printf "  ${WHITE}• %-12s${NC} ${GREEN}%-22s${NC} ${WHITE}• %-13s${NC} ${GREEN}%s${NC}\n" "WS/PYTHON:" "2082, 2086, 25" "XRAY NTLS:" "80, 8080, 8880"
  printf "  ${WHITE}• %-12s${NC} ${GREEN}%-22s${NC} ${WHITE}• %-13s${NC} ${GREEN}%s${NC}\n" "XRAY TLS:" "443" "SlowDNS/SS:" "53 (dnsdist)"
  printf "  ${WHITE}• %-12s${NC} ${GREEN}%-22s${NC} ${WHITE}• %-13s${NC} ${GREEN}%s${NC}\n" "SOCKS:" "127.0.0.1:1080" "Hysteria 1:" "20000-50000"
  printf "  ${WHITE}• %-12s${NC} ${GREEN}%-22s${NC} ${WHITE}• %-13s${NC} ${GREEN}%s${NC}\n" "Hysteria 2:" "36713/UDP" "UDPCustom:" "1-65535"
  printf "  ${WHITE}• %-12s${NC} ${GREEN}%-22s${NC} ${WHITE}• %-13s${NC} ${GREEN}%s${NC}\n" "ZiVPN:" "6000-19999"
  echo -e "${CYAN}----------------------- ${BOLD}Recursos Del Sistema${NC} ${CYAN}-----------------------${NC}"
  printf "  ${WHITE}%-10s${NC} ${YELLOW}%-14s${NC} ${WHITE}%-10s${NC} ${YELLOW}%-10s${NC} ${WHITE}%-8s${NC} ${YELLOW}%s${NC}\n" "RAM Usada:" "$ram" "CPU Usada:" "$cpu" "Buffer:" "$buf"
  echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
}

while true; do
  clear; draw_header; echo
  echo -e "  [${YELLOW}01${NC}] Gestión de Cuentas SSH (Legado)"
  echo -e "  [${YELLOW}02${NC}] Gestión de Cuentas Xray (V2ray)"
  echo -e "  [${YELLOW}03${NC}] Gestión de Cuentas Hysteria (UDP)"
  echo -e "  [${YELLOW}04${NC}] Gestión de Cuentas Hysteria 2 (UDP)"
  echo -e "  [${YELLOW}05${NC}] ZiVPN Account Management (UDP)"
  echo -e "  [${YELLOW}06${NC}] Monitorear Conexiones Activas"
  echo -e "  [${YELLOW}07${NC}] Control de Servicios (Reiniciar Protocolos)"
  echo -e "  [${YELLOW}08${NC}] Respaldar y Restaurar Datos"
  echo -e "  [${YELLOW}09${NC}] Utilidades del Sistema (BBR y Netflix)"
  echo -e "  [${YELLOW}10${NC}] Configuración Avanzada (Dominio / Nameserver)"
  echo -e "  [${YELLOW}11${NC}] Reiniciar Servidor"
  echo -e "  [${RED}00${NC}] Salir\n"
  read -rp "  ► Selecciona una opción: " opt
  case "$opt" in
    1|01) 
      while true; do
        clear; echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}\n                   ${BOLD}GESTIÓN DE CUENTAS SSH${NC}\n${CYAN}══════════════════════════════════════════════════════════════${NC}"
        echo -e "  [${YELLOW}1${NC}] Crear Usuario SSH\n  [${YELLOW}2${NC}] Extender Expiración\n  [${YELLOW}3${NC}] Eliminar Usuario SSH\n  [${YELLOW}4${NC}] Listar Todas Las Cuentas\n  [${YELLOW}0${NC}] Atrás\n"
        read -rp "  ► Opción: " sub; case "$sub" in 1) create_user;; 2) extend_user;; 3) delete_user;; 4) list_ssh_users; pause_return;; 0) break;; *) echo -e "${RED}Opción inválida.${NC}"; sleep 1;; esac
      done ;;
    2|02) 
      while true; do
        clear; echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}\n                   ${BOLD}GESTIÓN DE CUENTAS XRAY${NC}\n${CYAN}══════════════════════════════════════════════════════════════${NC}"
        echo -e "  [${YELLOW}1${NC}] Agregar Cuenta Xray\n  [${YELLOW}2${NC}] Renovar Cuenta Xray\n  [${YELLOW}3${NC}] Eliminar Cuenta Xray\n  [${YELLOW}4${NC}] Mostrar Enlaces de Config\n  [${YELLOW}5${NC}] Forzar Eliminación de Usuarios Xray Expirados\n  [${YELLOW}6${NC}] Actualizar Versión de Xray Core\n  [${YELLOW}0${NC}] Atrás\n"
  echo -e "  [${YELLOW}7${NC}] Listar Todas Las Cuentas"
        read -rp "  ► Opción: " sub; case "$sub" in 1) add_xray;; 2) renew_xray;; 3) del_xray;; 4) show_xray;; 5) /usr/local/bin/exp-check; echo "Usuarios Xray expirados eliminados."; pause_return;; 6) update_xray_core;; 0) break;; 7|07) list_xray; pause_return;; *) echo -e "${RED}Opción inválida.${NC}"; sleep 1;; esac
      done ;;
    3|03)
      while true; do
        clear; echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}\n                   ${BOLD}GESTIÓN DE CUENTAS HYSTERIA${NC}\n${CYAN}══════════════════════════════════════════════════════════════${NC}"
        echo -e "  [${YELLOW}1${NC}] Agregar Cuenta Hysteria\n  [${YELLOW}2${NC}] Renovar Cuenta Hysteria\n  [${YELLOW}3${NC}] Eliminar Cuenta Hysteria\n  [${YELLOW}4${NC}] Listar Todas Las Cuentas\n  [${YELLOW}5${NC}] Editar Velocidades Subida/Bajada\n  [${YELLOW}6${NC}] Cambiar Obfs\n  [${YELLOW}0${NC}] Atrás\n"
        read -rp "  ► Opción: " sub; case "$sub" in 1) add_hysteria;; 2) extend_hysteria;; 3) del_hysteria;; 4) list_hysteria;; 5) speed_hysteria;; 6) change_obfs_hysteria;; 0) break;; *) echo -e "${RED}Opción inválida.${NC}"; sleep 1;; esac
      done ;;
    4|04)
      while true; do
        clear; echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}\n                   ${BOLD}GESTIÓN DE CUENTAS HYSTERIA 2${NC}\n${CYAN}══════════════════════════════════════════════════════════════${NC}"
        echo -e "  [${YELLOW}1${NC}] Agregar Cuenta Hysteria 2\n  [${YELLOW}2${NC}] Renovar Cuenta Hysteria 2\n  [${YELLOW}3${NC}] Eliminar Cuenta Hysteria 2\n  [${YELLOW}4${NC}] Listar Todas Las Cuentas\n  [${YELLOW}5${NC}] Mostrar Enlace de Cuenta\n  [${YELLOW}0${NC}] Atrás\n"
        read -rp "  ► Opción: " sub; case "$sub" in 1) add_hysteria2;; 2) extend_hysteria2;; 3) del_hysteria2;; 4) list_hysteria2;; 5) show_hysteria2;; 0) break;; *) echo -e "${RED}Opción inválida.${NC}"; sleep 1;; esac
      done ;;
      5|05)
      while true; do
        clear; echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}\n                   ${BOLD}GESTION DE CUENTAS ZIVPN${NC}\n${CYAN}══════════════════════════════════════════════════════════════${NC}"
        echo -e "  [${YELLOW}1${NC}] Agregar Cuenta ZiVPN\n  [${YELLOW}2${NC}] Renovar Cuenta ZiVPN\n  [${YELLOW}3${NC}] Eliminar Cuenta ZiVPN\n  [${YELLOW}4${NC}] Listar Todas Las Cuentas\n  [${YELLOW}0${NC}] Atrás\n"
        read -rp "  ► Opción: " sub; case "$sub" in 1) add_zivpn;; 2) extend_zivpn;; 3) del_zivpn;; 4) list_zivpn;; 0) break;; *) echo -e "${RED}Opción inválida.${NC}"; sleep 1;; esac
      done ;;
    6|06) online_users ;;
    7|07) service_control_menu ;;
    8|08)
      clear; echo -e "  [1] Respaldar Configuraciones del Sistema\n  [2] Restaurar Desde Respaldo\n  [0] Atrás"
      read -rp " Selecciona: " subopt; case "$subopt" in 1) backup_snapshot;; 2) restore_snapshot;; 0) ;; *) echo -e "${RED}Opción inválida.${NC}"; sleep 1;; esac ;;
    9|09) utilities_menu ;;
    10) advanced_menu ;;
    11) clear; read -rp "¿Reiniciar el servidor ahora? [y/N]: " ans; [[ "$ans" =~ ^[Yy]$ ]] && reboot ;;
    0|00) clear; exit 0 ;;
    *) echo -e "${RED}Opción inválida.${NC}"; sleep 1;;
  esac
done
EOF_MENU

sed -i "s|DOMAIN_PLACEHOLDER|$DOMAIN|g" /usr/local/bin/menu
chmod +x /usr/local/bin/menu
cp /usr/local/bin/menu /usr/bin/menu
cp /usr/local/bin/menu /usr/bin/Menu

# LET'S ENCRYPT RENEWAL HOOK (solo si se usó Let's Encrypt)
if [ "$USE_LETSENCRYPT" = true ]; then
    mkdir -p /etc/letsencrypt/renewal-hooks/deploy
    cat <<'EOF_RENEW' > /etc/letsencrypt/renewal-hooks/deploy/hex-tunnel.sh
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
    chmod +x /etc/letsencrypt/renewal-hooks/deploy/hex-tunnel.sh
    echo "0 3 * * * root certbot renew --quiet --deploy-hook /etc/letsencrypt/renewal-hooks/deploy/hex-tunnel.sh" > /etc/cron.d/certbot-renew
fi

# INF-L9: enmascarar los secretos del log de instalación antes de terminar.
mask_install_log

# Finishing
chown -R www-data:www-data /home/vps/public_html
clear
figlet Hex Auto Script By JotchuaDevz -c | lolcat
if [[ -n "${PASSWORD:-}" ]]; then
  printf '%s\n' "  Contrasena Hysteria / ZiVPN / UDP (guardala, solo se muestra una vez): ${PASSWORD}"
fi
if [[ -n "${OBFS:-}" ]]; then
  printf '%s\n' "  Obfuscation (obfs): ${OBFS}"
fi
echo "       ¡Instalación Completa! El sistema necesita reiniciarse para aplicar todos los cambios! "
history -c; rm /root/full.sh 2>/dev/null || true
if [[ "$HEXTUNNEL_NO_REBOOT" == "1" ]]; then
  echo "Reinicio automático omitido (--no-reboot / HEXTUNNEL_NO_REBOOT=1)."
else
  echo "           ¡El servidor se reiniciará en 10 segundos! "
  sleep 10
  reboot
fi
