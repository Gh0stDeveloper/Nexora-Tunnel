#!/bin/bash
# GENERATED FILE: edit src/modules/*.sh and run python3 tools/build.py
# Runtime safety controls. These checks fail before the installer modifies the VPS.
NEXORA_TUNNEL_NO_REBOOT="${NEXORA_TUNNEL_NO_REBOOT:-0}"
for _nexora_tunnel_arg in "$@"; do
  case "$_nexora_tunnel_arg" in
    --no-reboot) NEXORA_TUNNEL_NO_REBOOT=1 ;;
  esac
done
unset _nexora_tunnel_arg

if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
  echo "ERROR: Nexora Tunnel debe ejecutarse como root." >&2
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

_nexora_tunnel_free_kb="$(df -Pk / 2>/dev/null | awk 'NR==2 {print $4}')"
if [[ "$_nexora_tunnel_free_kb" =~ ^[0-9]+$ ]] && (( _nexora_tunnel_free_kb < 1048576 )); then
  echo "ADVERTENCIA: hay menos de 1 GiB libre en la partición raíz." >&2
fi
unset _nexora_tunnel_free_kb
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
LOG_FILE="/var/log/nexora-tunnel_install.log"
: > "$LOG_FILE" 2>/dev/null || true
# The install log can contain credentials and tokens; keep it root-only.
chmod 600 "$LOG_FILE" 2>/dev/null || true

# INF-L9: enmascarado del log de instalación. El log puede recoger secretos
# (contraseñas, tokens, UUIDs, claves) de la salida de los comandos del
# instalador; se enmascaran antes de que el instalador termine (llamada
# explícita antes de "# Finishing" y trampa EXIT para salidas por error).
# El log es un archivo, no una pantalla del menú: esto no oculta nada en
# el menú/panel (las contraseñas ahí siempre se muestran, regla de Pedro).
_nexora_tunnel_mask_literal() {
  # _nexora_tunnel_mask_literal <valor> — reemplaza TODAS las ocurrencias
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
_nexora_tunnel_mask_chain() {
  # Aplica el enmascarado literal de cada variable secreta conocida del
  # instalador, en cadena, sobre stdin. Sin valores definidos, no cambia nada.
  local _tmp _next _v
  _tmp=$(mktemp /tmp/nexora-tunnel-mask.XXXXXX) || { cat; return 0; }
  _next=$(mktemp /tmp/nexora-tunnel-mask.XXXXXX) || { rm -f "$_tmp"; cat; return 0; }
  cat > "$_tmp"
  for _v in "${PASSWORD:-}" "${OBFS:-}" "${KEY:-}" "${MYID:-}" "${HYST2_INITIAL_TOKEN:-}" "${_default_password:-}" "${_default_obfs:-}"; do
    [[ -n "$_v" ]] || continue
    _nexora_tunnel_mask_literal "$_v" < "$_tmp" > "$_next" || true
    mv "$_next" "$_tmp" 2>/dev/null || true
  done
  cat "$_tmp"
  rm -f "$_tmp" "$_next"
}
nexora_tunnel_mask_stream() {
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
  | _nexora_tunnel_mask_chain
}
mask_install_log() {
  # Enmascara los secretos del log de instalación, in situ y atómicamente
  # (mktemp en el mismo directorio + mv). Idempotente; nunca falla el
  # instalador si el log no existe o no se puede escribir.
  [[ -s "${LOG_FILE:-}" ]] || return 0
  local _tmp
  _tmp=$(mktemp /var/log/nexora-tunnel_install.log.mask.XXXXXX) || return 0
  if nexora_tunnel_mask_stream < "$LOG_FILE" > "$_tmp" 2>/dev/null; then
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
  ubuntu:26.04) SUPPORT_LEVEL="supported" ;;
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
echo "              Instalador Nexora Tunnel"
echo "        (AutoScript: SSH/Xray/Hysteria/ZiVPN/UDP Custom)"
echo "============================================================"
echo ""
echo "Sistemas Operativos Soportados:"
echo ""
echo "  ✔ Debian 12              (Recomendado)"
echo "  ✔ Debian 11              (Soporte Legado)"
echo "  ✔ Ubuntu 24.04           (Soportado)"
echo "  ✔ Ubuntu 26.04           (Soportado)"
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

validar_key_nexora_tunnel() {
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
        figlet NEXORA TUNNEL -c | lolcat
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

validar_key_nexora_tunnel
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
            # (Configuración, opción 07 > Cambiar dominio).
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
    echo -e "  SlipStream omitido. Podrás instalarlo después desde el menú: Configuración (opción 07) > SlipStream."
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

mkdir -p /etc/stunnel /etc/nginx/conf.d /etc/nexora-tunnel/deekayvpn /var/run/sslh /etc/xray
echo "$DOMAIN" > /etc/nexora-tunnel/deekayvpn/domain.txt
echo "$SlipstreamDomain" > /etc/nexora-tunnel/deekayvpn/slipstream_domain.txt
# INF-M15: persist the SlowDNS nameserver so the beta finalizer can find it
# even if the systemd unit is later replaced.
echo "$Nameserver" > /etc/nexora-tunnel/deekayvpn/slowdns_ns.txt
chmod 600 /etc/nexora-tunnel/deekayvpn/slowdns_ns.txt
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
  neofetch qrencode sslh dnsutils stunnel4 squid nano sudo wget unzip tar zip gzip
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
mkdir -p /etc/nexora-tunnel/deekayvpn
{
  printf 'all=%s\n' "$(cat /proc/sys/net/ipv6/conf/all/disable_ipv6 2>/dev/null || echo 0)"
  printf 'default=%s\n' "$(cat /proc/sys/net/ipv6/conf/default/disable_ipv6 2>/dev/null || echo 0)"
} > /etc/nexora-tunnel/deekayvpn/ipv6-state.env
chmod 600 /etc/nexora-tunnel/deekayvpn/ipv6-state.env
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
echo "Nexora Tunnel — Desarrollado @Gh0stDeveloper"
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
_nexora_tunnel_fw_ok=1
_nexora_tunnel_fw_add() { iptables -C "$@" 2>/dev/null || iptables -A "$@" || _nexora_tunnel_fw_ok=0; }
# 80/8080/8880: Xray NTLS (vless-plain-public) — sin ellos las cuentas
# VMess/VLESS sin TLS agotan el tiempo tras el DROP por defecto.
_nexora_tunnel_fw_tcp_ports=("$SSH_Port1" "$SSH_Port2" 443 "$Stunnel_Port_Num" "$Squid_Port1" "$Squid_Port2" "${WsPorts[@]}" "$MainPort" "$HYST2_PORT" "$Nginx_Port" 53 80 8080 8880 8443 2053 8388 8389 1194 8447 8444 8445 8446 9999)
_nexora_tunnel_fw_udp_ports=(36712 "$HYST2_PORT" "$UDP_CUSTOM_PORT" "$ZIVPN_PORT" "$TUIC_PORT" 53 8388 8389 51820 1194 500 4500 9999)
_nexora_tunnel_fw_add INPUT -i lo -j ACCEPT
_nexora_tunnel_fw_add INPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
for _fw_port in "${_nexora_tunnel_fw_tcp_ports[@]}"; do
  _nexora_tunnel_fw_add INPUT -p tcp --dport "$_fw_port" -j ACCEPT
done
for _fw_port in "${_nexora_tunnel_fw_udp_ports[@]}"; do
  _nexora_tunnel_fw_add INPUT -p udp --dport "$_fw_port" -j ACCEPT
done
unset _fw_port
if [[ "$_nexora_tunnel_fw_ok" == 1 ]]; then
  iptables -P INPUT DROP || true
  netfilter-persistent save >/dev/null 2>&1 || iptables-save > /etc/iptables/rules.v4 2>/dev/null || true
  echo "Firewall con política por defecto DENY aplicado y persistido."
else
  echo "ADVERTENCIA: no se pudieron aplicar todas las reglas de firewall; se conserva la política anterior." >&2
fi
unset _nexora_tunnel_fw_ok _nexora_tunnel_fw_tcp_ports _nexora_tunnel_fw_udp_ports
unset -f _nexora_tunnel_fw_add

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

cat <<'nexora77' > /etc/nexora-tunnel-banner
<br><font color="#C12267">NEXORA TUNNEL | VPN | SERVICE<br></font><br>
<font color="#b3b300"> x No DDOS<br></font>
<font color="#00cc00"> x No Torrent<br></font>
<font color="#ff1aff"> x No Spamming<br></font>
<font color="blue"> x No Phishing<br></font>
<font color="#A810FF"> x No Hacking<br></font><br>
<font color="red">• BROUGHT TO YOU BY <br></font><font color="#00cccc">https://t.me/RequestLab_X_Canal !<br></font>
nexora77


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
Banner /etc/nexora-tunnel-banner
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
BANNER="/etc/nexora-tunnel-banner"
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

# proxy.js y nexora-auth.js: mismos textos que el menú (protect_setup).
# Sin clave HMAC configurada, todo va al sshd principal como siempre.
cat <<'EOF_NEXORA_AUTH' > $loc/nexora-auth.js
'use strict';
// Firma de la app Nexora Tunnel VPN (cabecera X-Nexora-Auth).
const fs = require('fs');
const crypto = require('crypto');
const KEY = '/etc/nexora-tunnel/protect/hmac.key';
const DB = '/etc/nexora-tunnel/protect/accounts.tsv';
let stamp = null;
let tokens = new Set();
function load() {
  let s = '';
  try {
    const a = fs.statSync(KEY), b = fs.statSync(DB);
    s = [a.mtimeMs, a.size, b.mtimeMs, b.size].join(':');
  } catch (e) { stamp = null; tokens = new Set(); return tokens; }
  if (s === stamp) return tokens;
  const t = new Set();
  try {
    const key = fs.readFileSync(KEY, 'utf8').trim();
    if (key.length >= 32) {
      for (const line of fs.readFileSync(DB, 'utf8').split('\n')) {
        const f = line.split('\t');
        if (f.length >= 3 && f[2].trim() !== '') {
          t.add('v1.' + crypto.createHmac('sha256', key).update('nexora-v1:' + f[2].trim()).digest('hex'));
        }
      }
    }
  } catch (e) { /* sin clave legible: nada pasa como protegido */ }
  stamp = s; tokens = t;
  return t;
}
function headerToken(head) {
  const m = /\r?\nx-nexora-auth:[ \t]*([^\r\n]*)/i.exec(head);
  return m ? m[1].trim() : '';
}
function valid(head) {
  const tok = headerToken(head);
  return tok !== '' && load().has(tok);
}
module.exports = { valid, headerToken, load };
EOF_NEXORA_AUTH
cat <<'EOF_WS_PROXY' > $loc/proxy.js
const net = require('net');
const auth = require('./nexora-auth.js');
process.on('uncaughtException', (err) => { console.error('Unhandled Exception:', err); });
const TARGET_HOST = '127.0.0.1'; const TARGET_PORT = __SSH_PORT__; const PROTECTED_PORT = 10022;
const LISTEN_PORT = parseInt(process.argv[2]);
if (!LISTEN_PORT) { process.exit(1); }
const handleConnection = (clientSocket) => {
    clientSocket.once('data', (data) => {
        // Con firma válida de la app se entra al sshd de cuentas protegidas.
        // En ese caso (y solo en ese) lo que venga tras la cabecera en el
        // mismo bloque es SSH y se reenvía: así funciona también el modo SSL
        // (firma justo después del TLS). Sin firma, el primer bloque se
        // descarta entero, como siempre (payloads de inyectores).
        let port = TARGET_PORT; let rest = null;
        try {
            if (auth.valid(data.toString('latin1'))) {
                port = PROTECTED_PORT;
                const end = data.indexOf('\r\n\r\n');
                if (end >= 0 && end + 4 < data.length) rest = data.subarray(end + 4);
            }
        } catch (e) { port = TARGET_PORT; rest = null; }
        const targetSocket = net.connect(port, TARGET_HOST, () => {
            clientSocket.write('HTTP/1.1 101 <font color="yellow">Nexora Tunnel</font>\r\n\r\n');
            if (rest) targetSocket.write(rest);
            clientSocket.pipe(targetSocket); targetSocket.pipe(clientSocket);
        });
        targetSocket.on('error', () => clientSocket.destroy());
        targetSocket.on('close', () => clientSocket.destroy());
    });
    clientSocket.on('error', () => {}); clientSocket.on('close', () => {});
};
const server = net.createServer(handleConnection);
server.listen(LISTEN_PORT, '0.0.0.0', () => { console.log(`WS Proxy active on isolated port ${LISTEN_PORT}`); });
EOF_WS_PROXY
sed -i "s/__SSH_PORT__/$SSH_Port1/" $loc/proxy.js
chmod 644 $loc/proxy.js $loc/nexora-auth.js

cat <<'service' > /etc/systemd/system/ws-proxy@.service
[Unit]
Description=Nexora Tunnel TCP upgrade proxy on port %i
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
touch /etc/xray/reality.txt
chmod 600 /etc/xray/reality.txt
touch /etc/xray/shadowsocks.txt
chmod 600 /etc/xray/shadowsocks.txt
touch /etc/xray/shadowsocks-legacy.txt
chmod 600 /etc/xray/shadowsocks-legacy.txt

{
  printf 'XRAY_TLS_ALLOW_INSECURE=%q\n' "$XRAY_TLS_ALLOW_INSECURE"
  printf 'XRAY_CERT_SOURCE=%q\n' "$XRAY_CERT_SOURCE"
} > /etc/xray/server.env
chmod 600 /etc/xray/server.env

# VLESS + Reality (puerto 8443): par de claves X25519 y destino/SNI.
# El par se genera UNA sola vez: si /etc/xray/reality.env ya tiene
# claves, se reutilizan para no romper los enlaces Reality ya dados.
# El destino es configurable con la variable de entorno
# XRAY_REALITY_DEST (formato host:puerto); en instalación interactiva
# se pregunta con el predeterminado www.microsoft.com:443.
XRAY_REALITY_ENV="/etc/xray/reality.env"
if [[ -s "$XRAY_REALITY_ENV" ]]; then
  # shellcheck disable=SC1090
  source "$XRAY_REALITY_ENV"
fi
if [[ -z "${REALITY_PRIVATE_KEY:-}" || -z "${REALITY_PUBLIC_KEY:-}" ]]; then
  echo "Generando par de claves Reality (X25519)..."
  _reality_keys="$(/usr/local/bin/xray x25519 2>/dev/null)" || { echo "No se pudo generar el par de claves Reality." >&2; exit 1; }
  REALITY_PRIVATE_KEY="$(printf '%s' "$_reality_keys" | awk '/^Private key:/{print $3; exit}')"
  REALITY_PUBLIC_KEY="$(printf '%s' "$_reality_keys" | awk '/^Public key:/{print $3; exit}')"
  unset _reality_keys
  if [[ -z "$REALITY_PRIVATE_KEY" || -z "$REALITY_PUBLIC_KEY" ]]; then
    echo "No se pudo generar el par de claves Reality (salida de 'xray x25519' inesperada)." >&2
    exit 1
  fi
  REALITY_SHORT_ID="$(openssl rand -hex 8 2>/dev/null || echo "0123456789abcdef")"
fi
REALITY_DEST="${XRAY_REALITY_DEST:-${REALITY_DEST:-www.microsoft.com:443}}"
if [ -t 0 ]; then
  read -rp "Destino Reality (SNI, host:puerto) [${REALITY_DEST}]: " -e -i "$REALITY_DEST" _reality_dest_in || true
  if [[ -n "${_reality_dest_in:-}" ]]; then
    if [[ "$_reality_dest_in" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?:[0-9]{1,5}$ ]]; then
      REALITY_DEST="$_reality_dest_in"
    else
      echo "Destino Reality inválido ('${_reality_dest_in}'); se usa ${REALITY_DEST}."
    fi
  fi
  unset _reality_dest_in
fi
if ! [[ "$REALITY_DEST" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?:[0-9]{1,5}$ ]]; then
  echo "Destino Reality inválido ('${REALITY_DEST}'); se usa www.microsoft.com:443." >&2
  REALITY_DEST="www.microsoft.com:443"
fi
REALITY_DEST_HOST="${REALITY_DEST%%:*}"
{
  printf 'REALITY_PRIVATE_KEY=%q\n' "$REALITY_PRIVATE_KEY"
  printf 'REALITY_PUBLIC_KEY=%q\n' "$REALITY_PUBLIC_KEY"
  printf 'REALITY_SHORT_ID=%q\n' "${REALITY_SHORT_ID:-}"
  printf 'REALITY_DEST=%q\n' "$REALITY_DEST"
} > "$XRAY_REALITY_ENV"
chmod 600 "$XRAY_REALITY_ENV"
echo "Reality: destino ${REALITY_DEST}, clave pública ${REALITY_PUBLIC_KEY}."

if [[ -s /etc/xray/config.json ]]; then cp -a /etc/xray/config.json "/etc/xray/config.json.bak.$(date +%Y%m%d%H%M%S)" 2>/dev/null || true; fi
cat <<EOF > /etc/xray/config.json
{
  "log": { "access": "/var/log/xray/access.log", "error": "/var/log/xray/error.log", "loglevel": "info" },
  "api": { "tag": "api", "listen": "127.0.0.1:10085", "services": ["HandlerService"] },
  "inbounds": [
    {
      "tag": "vless-tls-dispatcher",
      "port": 443,
      "protocol": "vless",
      "settings": {
        "clients": [],
        "decryption": "none",
        "fallbacks": [
          { "path": "/sub", "dest": 85 },
          { "path": "/dl", "dest": 85 },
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
      "tag": "vless-reality",
      "port": 8443,
      "protocol": "vless",
      "settings": {
        "clients": [],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "tcp",
        "security": "reality",
        "realitySettings": {
          "show": false,
          "dest": "$REALITY_DEST",
          "xver": 0,
          "serverNames": ["$REALITY_DEST_HOST"],
          "privateKey": "$REALITY_PRIVATE_KEY",
          "shortIds": ["", "$REALITY_SHORT_ID"],
          "fingerprint": "chrome"
        },
        "sockopt": { "tcpFastOpen": true }
      }
    },
    {
      "tag": "vless-xhttp-reality",
      "port": 2053,
      "protocol": "vless",
      "settings": {
        "clients": [],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "xhttp",
        "security": "reality",
        "realitySettings": {
          "show": false,
          "dest": "$REALITY_DEST",
          "xver": 0,
          "serverNames": ["$REALITY_DEST_HOST"],
          "privateKey": "$REALITY_PRIVATE_KEY",
          "shortIds": ["", "$REALITY_SHORT_ID"],
          "fingerprint": "chrome"
        },
        "xhttpSettings": { "path": "/xr", "mode": "auto" }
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
    },
    {
      "tag": "shadowsocks-2022",
      "port": 8388,
      "protocol": "shadowsocks",
      "settings": {
        "method": "2022-blake3-aes-256-gcm",
        "users": [],
        "network": "tcp,udp"
      }
    },
    {
      "tag": "shadowsocks-legacy",
      "port": 8389,
      "protocol": "shadowsocks",
      "settings": {
        "method": "aes-256-gcm",
        "users": [],
        "network": "tcp,udp"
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

# API local de Xray para altas/bajas sin reinicio (menú). El guardián
# restringe el puerto 10085 al grupo nexora-xray-api antes de arrancar.
install -d -m 755 /usr/local/libexec /etc/systemd/system/xray.service.d
cat <<'EOF_XRAY_API_GUARD' > /usr/local/libexec/nexora-xray-api-guard
#!/bin/bash
# nexora-xray-api-guard — solo los procesos del grupo nexora-xray-api
# pueden conectar a la API local de Xray (127.0.0.1:10085). Sin bloque
# "api" en la configuración no hace nada.
PORT=10085
GROUP=nexora-xray-api
CONFIG=/etc/xray/config.json
if command -v jq >/dev/null 2>&1 && ! jq -e '.api.listen' "$CONFIG" >/dev/null 2>&1; then
  exit 0
fi
command -v iptables >/dev/null 2>&1 || { echo "nexora-xray-api-guard: falta iptables" >&2; exit 1; }
getent group "$GROUP" >/dev/null 2>&1 || groupadd -r "$GROUP" || exit 1
gid=$(getent group "$GROUP" | cut -d: -f3)
[[ -n "$gid" ]] || exit 1
while iptables -D OUTPUT -o lo -p tcp --dport "$PORT" -m owner --gid-owner "$gid" -j ACCEPT 2>/dev/null; do :; done
while iptables -D OUTPUT -o lo -p tcp --dport "$PORT" -j REJECT 2>/dev/null; do :; done
iptables -I OUTPUT 1 -o lo -p tcp --dport "$PORT" -j REJECT || exit 1
iptables -I OUTPUT 1 -o lo -p tcp --dport "$PORT" -m owner --gid-owner "$gid" -j ACCEPT || exit 1
exit 0
EOF_XRAY_API_GUARD
chmod 755 /usr/local/libexec/nexora-xray-api-guard
printf '[Service]\nExecStartPre=/usr/local/libexec/nexora-xray-api-guard\n' > /etc/systemd/system/xray.service.d/nexora-api-guard.conf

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
  for proto in vless vmess trojan reality shadowsocks shadowsocks-legacy; do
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

for proto in vless vmess trojan reality shadowsocks shadowsocks-legacy; do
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
# Acción manual: Cuentas por protocolo → Xray → Eliminar (del_xray).
cat <<'EOF_XRAY_LIMIT' > /usr/local/bin/xray-limit-check
#!/bin/bash
# Verificador de límites Xray: lee /etc/nexora-tunnel/xray-limits.tsv
# (usuario<TAB>máximo) y cuenta las conexiones vistas en los últimos
# 15 min en /var/log/xray/access.log con EL MISMO programa awk que el
# monitor (marca XRAY-COUNT-AWK). Solo registra en syslog; nunca elimina
# ni suspende cuentas.
set -o pipefail
umask 077
DB="/etc/nexora-tunnel/xray-limits.tsv"
LOG="/var/log/xray/access.log"
[ -s "$DB" ] || exit 0
[ -f "$LOG" ] || exit 0
exec 9>/run/lock/nexora-tunnel-xray-limit.lock 2>/dev/null || exit 0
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
# Suscripciones y descargas .ovpn (menú): directorios sin listado (711).
install -d -m 711 /home/vps/public_html/sub /home/vps/public_html/dl
: > /home/vps/public_html/sub/index.html; : > /home/vps/public_html/dl/index.html
cat <<'myNginxC' > /etc/nginx/nginx.conf
user www-data; worker_processes auto; pid /var/run/nginx.pid;
events { multi_accept on; worker_connections 8192; }
http { gzip on; gzip_vary on; gzip_comp_level 5; gzip_types text/plain application/x-javascript text/xml text/css; autoindex on; sendfile on; tcp_nopush on; tcp_nodelay on; keepalive_timeout 65; types_hash_max_size 2048; server_tokens off; include /etc/nginx/mime.types; default_type application/octet-stream; access_log /var/log/nginx/access.log; error_log /var/log/nginx/error.log; client_max_body_size 32M; client_header_buffer_size 8m; large_client_header_buffers 8 8m; fastcgi_buffer_size 8m; fastcgi_buffers 8 8m; fastcgi_read_timeout 600; include /etc/nginx/conf.d/*.conf; }
myNginxC
cat <<'myvpsC' > /etc/nginx/conf.d/vps.conf
server { listen Nginx_Port; server_name 127.0.0.1 localhost; root /home/vps/public_html; location / { try_files $uri $uri/ /index.php?$args; } location = /sub { if ($arg_t !~ "^[0-9a-f]{32}$") { return 404; } default_type text/plain; add_header Cache-Control "no-store"; try_files /sub/$arg_t =404; } location = /dl { if ($arg_t !~ "^[0-9a-f]{32}$") { return 404; } default_type application/x-openvpn-profile; add_header Cache-Control "no-store"; add_header Content-Disposition "attachment; filename=nexora-tunnel.ovpn"; try_files /dl/$arg_t.ovpn =404; } location ^~ /sub/ { return 404; } location ^~ /dl/ { return 404; } }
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
mkdir -p /etc/nexora-tunnel/deekayvpn/health
cat <<'ServiceChecker' > /etc/nexora-tunnel/deekayvpn/service_checker.sh
#!/bin/bash
# Telegram credentials come from /etc/nexora-tunnel/secrets.env (mode 600);
# the token is never embedded in this script.
if [[ -r /etc/nexora-tunnel/secrets.env ]]; then
  # shellcheck disable=SC1091
  source /etc/nexora-tunnel/secrets.env
fi
MYID="${NEXORA_TUNNEL_TELEGRAM_CHAT_ID:-}"; KEY="${NEXORA_TUNNEL_TELEGRAM_BOT_TOKEN:-}"
URL="https://api.telegram.org/bot${KEY}/sendMessage"
send_telegram_message() { [[ -n "$KEY" && -n "$MYID" ]] || return 0; curl -s --max-time 10 --retry 5 --retry-delay 2 --retry-max-time 10 -d "chat_id=${MYID}&text=$1&disable_web_page_preview=true&parse_mode=markdown" "${URL}" >/dev/null 2>&1; }
server_ip="IPADDRESS"; datenow=$(date +"%Y-%m-%d %T"); IPCOUNTRY=$(curl -s "https://freeipapi.com/api/json/${server_ip}" | jq -r '.countryName')
STATE_DIR="/etc/nexora-tunnel/deekayvpn/health"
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

chmod 700 /etc/nexora-tunnel/deekayvpn/service_checker.sh
sed -i "s|IPADDRESS|$IPADDR|g" /etc/nexora-tunnel/deekayvpn/service_checker.sh
sed -i "s|STUNNELPORT|$Stunnel_Port_Num|g" /etc/nexora-tunnel/deekayvpn/service_checker.sh
sed -i "s|SSLHPORT|$MainPort|g" /etc/nexora-tunnel/deekayvpn/service_checker.sh
sed -i "s|SQUIDPORT1|$Squid_Port1|g" /etc/nexora-tunnel/deekayvpn/service_checker.sh
sed -i "s|SQUIDPORT2|$Squid_Port2|g" /etc/nexora-tunnel/deekayvpn/service_checker.sh
sed -i "s|NGINXPORT|$Nginx_Port|g" /etc/nexora-tunnel/deekayvpn/service_checker.sh
sed -i "s|SSHPORT1|$SSH_Port1|g" /etc/nexora-tunnel/deekayvpn/service_checker.sh
sed -i "s|SSHPORT2|$SSH_Port2|g" /etc/nexora-tunnel/deekayvpn/service_checker.sh

echo "*/3 * * * * root /bin/bash /etc/nexora-tunnel/deekayvpn/service_checker.sh >/dev/null 2>&1" > /etc/cron.d/service-checker

mkdir -p /etc/nexora-tunnel/deekayvpn 2>/dev/null
touch /etc/nexora-tunnel/deekayvpn/ssh_limits.txt
cat <<'SSHLimitChecker' > /etc/nexora-tunnel/deekayvpn/ssh_limit_checker.sh
#!/bin/bash
# Enforce per-user SSH session limits (ACC-M5). Canonical store:
# /etc/nexora-tunnel/ssh-limits.tsv (user<TAB>max_sessions; 0 = unlimited).
# Falls back to the legacy /etc/nexora-tunnel/deekayvpn/ssh_limits.txt (user limit) until
# the TSV exists. Excess OLDEST sessions are killed with TERM; the newest
# session survives. Mirrors the modern limiter in modules/ssh.sh.
DB="/etc/nexora-tunnel/ssh-limits.tsv"
[ -s "$DB" ] || DB="/etc/nexora-tunnel/deekayvpn/ssh_limits.txt"
[ -s "$DB" ] || exit 0
exec 9>/run/lock/nexora-tunnel-ssh-limit.lock 2>/dev/null || exit 0
flock -n 9 || exit 0
while IFS=$'\t ' read -r suser slimit _; do
  [ -n "$suser" ] || continue
  case "$suser" in \#*) continue;; esac
  [[ "$slimit" =~ ^[0-9]+$ ]] || continue
  [ "$slimit" -gt 0 ] || continue
  id "$suser" >/dev/null 2>&1 || continue
  mapfile -t sessions < <(
    # Selección por UID (-u): la columna user= de ps trunca los nombres
    # largos. sshd-session es el proceso por conexión desde OpenSSH 9.8.
    ps -o pid=,etimes=,comm= -u "$suser" 2>/dev/null \
      | awk '$3 == "sshd" || $3 == "sshd-session" {print $1 " " $2}' \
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
chmod 755 /etc/nexora-tunnel/deekayvpn/ssh_limit_checker.sh
echo "* * * * * root /bin/bash /etc/nexora-tunnel/deekayvpn/ssh_limit_checker.sh >/dev/null 2>&1" > /etc/cron.d/ssh-limit-checker
# INF-M4: keep the distro logrotate config (backed up once) instead of
# deleting it, rotate more history, and drop the every-5-minutes forced run;
# the daily config below is enough.
if [[ -f /etc/logrotate.d/rsyslog && ! -f /etc/logrotate.d/rsyslog.nexora-tunnel-orig ]]; then
  cp -p /etc/logrotate.d/rsyslog /etc/logrotate.d/rsyslog.nexora-tunnel-orig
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
# El SHA fijado corresponde al sldns-server amd64; en ARM64 el binario se
# compila desde el commit fijado de dnstt y no tiene ese SHA.
if [[ "$(uname -m)" != x86_64 ]]; then
  [[ -x /etc/slowdns/sldns-server ]] || { echo "ERROR: falta el servidor SlowDNS para $(uname -m)." >&2; exit 1; }
elif [[ -n "${NEXORA_TUNNEL_SLOWDNS_SHA256:-}" ]]; then
  printf "%s  %s\n" "$NEXORA_TUNNEL_SLOWDNS_SHA256" /etc/slowdns/sldns-server | sha256sum -c - || exit 1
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
  mv /etc/hysteria /etc/hysteria.nexora-tunnel-legacy 2>/dev/null || true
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

# Port hopping: UDP 52000-56000 -> puerto de Hysteria 2 (mismos textos
# que hy2_hop_write_files del menú). Se activa tras arrancar el servicio.
install -d -m 755 /usr/local/libexec
cat <<'EOF_HY2_HOP' > /usr/local/libexec/nexora-hy2-hop
#!/bin/bash
# nexora-hy2-hop add|del — DNAT UDP 52000-56000 al puerto de Hysteria 2.
set -u
RANGE="52000:56000"
PORT=$(sed -n 's/^[[:space:]]*"listen":[[:space:]]*"[^"]*:\([0-9][0-9]*\)".*/\1/p' /etc/hysteria2/config.json 2>/dev/null | head -n1)
PORT="${PORT:-36713}"
IFACE=$(ip -4 route ls 2>/dev/null | awk '$1 == "default" { for (i = 1; i < NF; i++) if ($i == "dev") { print $(i + 1); exit } }')
[ -n "$IFACE" ] || { echo "nexora-hy2-hop: sin interfaz por defecto" >&2; exit 1; }
rule=(PREROUTING -i "$IFACE" -p udp --dport "$RANGE" -m comment --comment nexora-hy2-hop -j DNAT --to-destination ":$PORT")
case "${1:-add}" in
  add) iptables -t nat -C "${rule[@]}" 2>/dev/null || iptables -t nat -A "${rule[@]}" ;;
  del) while iptables -t nat -D "${rule[@]}" 2>/dev/null; do :; done ;;
  *) echo "uso: nexora-hy2-hop add|del" >&2; exit 2 ;;
esac
EOF_HY2_HOP
  chmod 755 /usr/local/libexec/nexora-hy2-hop
cat <<'EOF_HY2_HOP_UNIT' > /etc/systemd/system/nexora-hy2-hop.service
[Unit]
Description=Nexora Tunnel: port hopping de Hysteria 2 (UDP 52000-56000)
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/libexec/nexora-hy2-hop add
ExecStop=/usr/local/libexec/nexora-hy2-hop del

[Install]
WantedBy=multi-user.target
EOF_HY2_HOP_UNIT
chmod 755 /usr/local/libexec/nexora-hy2-hop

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

# Port hopping activo por defecto; si falla, Hysteria 2 sigue en su puerto.
systemctl daemon-reload
systemctl enable --now nexora-hy2-hop.service >/dev/null 2>&1 \
  || echo "ADVERTENCIA: no se pudo activar el port hopping de Hysteria 2 (UDP 52000-56000)." >&2
# Creating startup script
cat <<'nexoraz' > /etc/nexora-tunnel-startup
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
nexoraz

sed -i "s|MyTimeZone|$MyVPS_Time|g" /etc/nexora-tunnel-startup
sed -i "s|DNS1|$Dns_1|g" /etc/nexora-tunnel-startup
sed -i "s|DNS2|$Dns_2|g" /etc/nexora-tunnel-startup

cat <<'nexorax' > /etc/systemd/system/nexora-tunnel-startup.service
[Unit]
Description=Custom startup script
ConditionPathExists=/etc/nexora-tunnel-startup
[Service]
Type=oneshot
ExecStart=/etc/nexora-tunnel-startup
RemainAfterExit=true
[Install]
WantedBy=multi-user.target
nexorax
chmod +x /etc/nexora-tunnel-startup; systemctl enable nexora-tunnel-startup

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
# En ARM64 no hay binario de UDP Custom: no se configura ni se crea el servicio.
if [[ -s /root/udp/udp-custom ]]; then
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
else
  echo "UDP Custom omitido: no hay binario para $(uname -m)."
fi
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
# === WIREGUARD (UDP 51820) ===
# VPN clásica por túnel de kernel; si el kernel del VPS no trae el
# módulo, se usa userspace (wireguard-go). Subred 10.8.0.0/24: no
# colisiona con ninguna subred del instalador (ningún módulo usa
# 10.x, 172.16/12 ni 192.168.x — verificado en todos los módulos).
# Puertos: UDP 51820 (el coordinador lo añade a 40-base.sh; este
# módulo además abre el puerto en vivo con iptables + persistencia,
# como hace 64-hysteria2.sh).
WG_PORT="${WG_PORT:-51820}"
WG_SUBNET="10.8.0.0/24"
WG_DIR="/etc/wireguard"
WG_PEERS_DB="/etc/wireguard/peers.txt"
WG_CLIENTS_DIR="/etc/wireguard/clients"
WG_KEYS_DIR="/etc/wireguard/keys"

echo "Instalando WireGuard (UDP $WG_PORT)..."
DEBIAN_FRONTEND=noninteractive apt-get install -y wireguard wireguard-tools || { echo "ERROR: no se pudo instalar WireGuard." >&2; exit 1; }

mkdir -p "$WG_DIR" "$WG_CLIENTS_DIR" "$WG_KEYS_DIR"
chmod 700 "$WG_DIR" "$WG_CLIENTS_DIR" "$WG_KEYS_DIR"

# Backend: módulo del kernel si está disponible; si no, userspace
# (wireguard-go). En Ubuntu 26.04 el módulo viene en el kernel
# genérico, pero un VPS con kernel propio puede no traerlo: NO se
# asume. El resultado queda en /etc/wireguard/backend.txt.
# SIN VERIFICAR EN CAJA REAL: qué backend usa el VPS concreto.
WG_BACKEND="kernel"
if ! modprobe wireguard 2>/dev/null || [[ ! -d /sys/module/wireguard ]]; then
  echo "Módulo wireguard del kernel no disponible; usando wireguard-go (userspace)."
  DEBIAN_FRONTEND=noninteractive apt-get install -y wireguard-go || { echo "ERROR: no se pudo instalar wireguard-go." >&2; exit 1; }
  WG_BACKEND="userspace"
fi
printf '%s\n' "$WG_BACKEND" > /etc/wireguard/backend.txt
chmod 600 /etc/wireguard/backend.txt
if [[ "$WG_BACKEND" == "userspace" ]]; then
  mkdir -p /etc/systemd/system/wg-quick@wg0.service.d
  cat > /etc/systemd/system/wg-quick@wg0.service.d/userspace.conf <<'EOF_WG_USERSPACE'
[Service]
Environment=WG_QUICK_USERSPACE_IMPLEMENTATION=wireguard-go
EOF_WG_USERSPACE
fi

# Claves del servidor (modo 600; la pública se comparte en cada .conf).
# El umask 077 va en subshell: no debe filtrarse a los módulos que
# siguen en el instalador ensamblado.
if [[ ! -s /etc/wireguard/server.key ]]; then
  (umask 077; wg genkey | tee /etc/wireguard/server.key | wg pubkey > /etc/wireguard/server.pub)
fi
chmod 600 /etc/wireguard/server.key
chmod 644 /etc/wireguard/server.pub
touch "$WG_PEERS_DB"
chmod 600 "$WG_PEERS_DB"

# wg-rebuild: reconstruye /etc/wireguard/wg0.conf desde peers.txt
# (formato canónico de 3 campos: usuario ip expiración) + las claves
# por peer en keys/<usuario>.keys (línea 1: pública, línea 2: psk).
# Aplica con `wg syncconf` si la interfaz ya existe, si no reinicia
# wg-quick@wg0. Lo usa el menú y el cron de expiración.
cat <<'EOF_WG_REBUILD' > /usr/local/bin/wg-rebuild
#!/bin/bash
# Reconstruye wg0.conf desde /etc/wireguard/peers.txt y lo aplica.
set -o pipefail
umask 077
WG_DIR="/etc/wireguard"
WG_PEERS_DB="/etc/wireguard/peers.txt"
WG_KEYS_DIR="/etc/wireguard/keys"
[ -s "$WG_DIR/server.key" ] || { echo "wg-rebuild: falta la clave del servidor." >&2; exit 1; }
tmp_cfg=$(mktemp /tmp/wg0.conf.XXXXXX) || exit 1
trap 'rm -f "$tmp_cfg"' EXIT
{
  printf '[Interface]\nAddress = 10.8.0.1/24\nListenPort = 51820\nPrivateKey = %s\n\n' "$(cat "$WG_DIR/server.key")"
  while read -r _wg_user _wg_ip _wg_exp; do
    [ -n "$_wg_user" ] || continue
    _wg_keys="$WG_KEYS_DIR/$_wg_user.keys"
    [ -f "$_wg_keys" ] || { echo "wg-rebuild: sin claves para $_wg_user, se omite." >&2; continue; }
    _wg_pub=$(sed -n '1p' "$_wg_keys")
    _wg_psk=$(sed -n '2p' "$_wg_keys")
    [ -n "$_wg_pub" ] || continue
    printf '[Peer]\nPublicKey = %s\n' "$_wg_pub"
    [ -n "$_wg_psk" ] && printf 'PresharedKey = %s\n' "$_wg_psk"
    printf 'AllowedIPs = %s/32\n\n' "$_wg_ip"
  done < "$WG_PEERS_DB"
} > "$tmp_cfg" || exit 1
install -m 600 "$tmp_cfg" /etc/wireguard/wg0.conf || exit 1
if wg show wg0 >/dev/null 2>&1; then
  wg syncconf wg0 /etc/wireguard/wg0.conf || { echo "wg-rebuild: wg syncconf falló." >&2; exit 1; }
else
  systemctl restart wg-quick@wg0 || { echo "wg-rebuild: no se pudo iniciar wg-quick@wg0." >&2; exit 1; }
fi
EOF_WG_REBUILD
chmod 700 /usr/local/bin/wg-rebuild

# Reenvío IPv4 (persistido) + NAT/MASQUERADE para la subred WG.
# Sigue el patrón de 63/65: servicio oneshot que restaura las reglas.
mkdir -p /etc/sysctl.d
printf 'net.ipv4.ip_forward=1\n' > /etc/sysctl.d/99-wireguard.conf
sysctl -p /etc/sysctl.d/99-wireguard.conf >/dev/null 2>&1 || sysctl -w net.ipv4.ip_forward=1 || true
cat > /etc/systemd/system/wireguard-nat.service <<EOF
[Unit]
Description=Restore WireGuard NAT rules
After=network-online.target
Wants=network-online.target
Before=wg-quick@wg0.service
[Service]
Type=oneshot
ExecStart=/bin/bash -c 'IFACE=\$(ip -4 route ls|grep default|grep -Po "(?<=dev )(\\\\S+)"|head -1); [ -n "\$IFACE" ] && (iptables -t nat -C POSTROUTING -s $WG_SUBNET -o "\$IFACE" -j MASQUERADE 2>/dev/null || iptables -t nat -A POSTROUTING -s $WG_SUBNET -o "\$IFACE" -j MASQUERADE)'
ExecStart=/bin/bash -c 'iptables -C FORWARD -i wg0 -j ACCEPT 2>/dev/null || iptables -I FORWARD -i wg0 -j ACCEPT'
ExecStart=/bin/bash -c 'iptables -C FORWARD -o wg0 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT 2>/dev/null || iptables -I FORWARD -o wg0 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT'
ExecStart=/bin/bash -c 'iptables -C INPUT -p udp --dport $WG_PORT -j ACCEPT 2>/dev/null || iptables -I INPUT -p udp --dport $WG_PORT -j ACCEPT'
RemainAfterExit=yes
[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable wireguard-nat.service || { echo "ERROR: no se pudo habilitar WireGuard NAT." >&2; exit 1; }
systemctl start wireguard-nat.service || { echo "ERROR: no se pudo iniciar WireGuard NAT." >&2; exit 1; }
netfilter-persistent save >/dev/null 2>&1 || true

# Configuración inicial + arranque. Si wg-quick@wg0 no levanta aquí
# (kernel sin módulo y wireguard-go sin arrancar, o interfaz wg0 en
# uso), el error es visible: no se oculta con `|| true`.
/usr/local/bin/wg-rebuild || { echo "ERROR: no se pudo generar /etc/wireguard/wg0.conf." >&2; exit 1; }
systemctl enable wg-quick@wg0.service || { echo "ERROR: no se pudo habilitar wg-quick@wg0." >&2; exit 1; }
systemctl start wg-quick@wg0.service || { echo "ERROR: no se pudo iniciar WireGuard (revisa el backend en /etc/wireguard/backend.txt)." >&2; exit 1; }

# Expiración diaria de peers (mismo patrón que 55-expiry-crons.sh:
# expiración = ÚLTIMO campo; bloqueo, tmp y reinstalación atómica).
# Borra además las claves y el .conf guardado del peer, y reconstruye.
cat <<'EOF_WG_EXP' > /usr/local/bin/wireguard-exp
#!/bin/bash
set -o pipefail
umask 077
now=$(date +%Y-%m-%d)
PEERS_DB="/etc/wireguard/peers.txt"
[ -f "$PEERS_DB" ] || exit 0
exec 9>/run/lock/wireguard-config.lock
flock -w 30 9 || { logger -t wireguard-exp "Timed out waiting for the WireGuard config lock"; exit 1; }
work_dir=$(mktemp -d /tmp/wireguard-exp.XXXXXX) || exit 1
trap 'rm -rf "$work_dir"' EXIT
mapfile -t expired_users < <(awk -v d="$now" '$NF < d {print $1}' "$PEERS_DB")
[ "${#expired_users[@]}" -gt 0 ] || exit 0
awk -v d="$now" '$NF >= d' "$PEERS_DB" > "$work_dir/peers.txt" || exit 1
install -m 600 "$work_dir/peers.txt" "$PEERS_DB" || exit 1
for _wg_user in "${expired_users[@]}"; do
  rm -f "/etc/wireguard/keys/${_wg_user}.keys" "/etc/wireguard/clients/${_wg_user}.conf" 2>/dev/null || true
done
unset _wg_user
/usr/local/bin/wg-rebuild || { logger -t wireguard-exp "wg-rebuild failed after expiry cleanup"; exit 1; }
EOF_WG_EXP
chmod +x /usr/local/bin/wireguard-exp
echo "5 0 * * * root /usr/local/bin/wireguard-exp >/dev/null 2>&1" > /etc/cron.d/wireguard-expiry
# === OPENVPN (TCP 1194 + UDP 1194) ===
# VPN clásica con PKI propia (easy-rsa) bajo /etc/openvpn. TCP y UDP
# corren como DOS instancias separadas (openvpn-server@server-tcp y
# openvpn-server@server-udp) porque una sola instancia solo sirve un
# protocolo; cada una usa su propia subred (TCP 10.9.0.0/24, UDP
# 10.9.1.0/24) para no pelear por el mismo pool de IPs. Ninguna de
# las dos colisiona con otra subred del instalador (ningún módulo usa
# 10.x, 172.16/12 ni 192.168.x — verificado en todos los módulos).
# Puertos: TCP 1194 + UDP 1194 (el coordinador los añade a
# 40-base.sh; este módulo además los abre en vivo con iptables +
# persistencia, como hace 64-hysteria2.sh).
OVPN_TCP_PORT="${OVPN_TCP_PORT:-1194}"
OVPN_UDP_PORT="${OVPN_UDP_PORT:-1194}"
OVPN_TCP_SUBNET="10.9.0.0"
OVPN_UDP_SUBNET="10.9.1.0"
OVPN_DIR="/etc/openvpn"
OVPN_USER_DB="/etc/openvpn/users.txt"
OVPN_CLIENTS_DIR="/etc/openvpn/clients"
OVPN_EASYRSA_DIR="/etc/openvpn/easy-rsa"

echo "Instalando OpenVPN (TCP $OVPN_TCP_PORT + UDP $OVPN_UDP_PORT)..."
DEBIAN_FRONTEND=noninteractive apt-get install -y openvpn easy-rsa || { echo "ERROR: no se pudo instalar OpenVPN." >&2; exit 1; }

mkdir -p "$OVPN_DIR/server" "$OVPN_CLIENTS_DIR"
chmod 700 "$OVPN_DIR/server" "$OVPN_CLIENTS_DIR"
touch "$OVPN_USER_DB"
chmod 600 "$OVPN_USER_DB"

# PKI con easy-rsa (CA + certificado de servidor + DH + CRL).
# Las claves privadas quedan en modo 600; si easy-rsa no está
# (paquete ausente en el repo), se aborta: no se improvisa una PKI
# con openssl a mano dentro del instalador.
if [[ ! -s "$OVPN_EASYRSA_DIR/pki/ca.crt" ]]; then
  mkdir -p "$OVPN_EASYRSA_DIR"
  cp -r /usr/share/easy-rsa/* "$OVPN_EASYRSA_DIR/" 2>/dev/null || { echo "ERROR: no se encontró /usr/share/easy-rsa." >&2; exit 1; }
  cd "$OVPN_EASYRSA_DIR" || exit 1
  export EASYRSA_BATCH=1 EASYRSA_REQ_CN="Nexora Tunnel OpenVPN CA"
  ./easyrsa init-pki || { echo "ERROR: easyrsa init-pki falló." >&2; exit 1; }
  ./easyrsa build-ca nopass || { echo "ERROR: no se pudo crear la CA de OpenVPN." >&2; exit 1; }
  ./easyrsa gen-req server nopass || { echo "ERROR: no se pudo crear la solicitud del servidor." >&2; exit 1; }
  ./easyrsa sign-req server server || { echo "ERROR: no se pudo firmar el certificado del servidor." >&2; exit 1; }
  ./easyrsa gen-dh || { echo "ERROR: no se pudo generar los parámetros DH." >&2; exit 1; }
  ./easyrsa gen-crl || { echo "ERROR: no se pudo generar la CRL inicial." >&2; exit 1; }
  cd - >/dev/null || true
  unset EASYRSA_BATCH EASYRSA_REQ_CN
fi
install -m 0644 "$OVPN_EASYRSA_DIR/pki/ca.crt" "$OVPN_DIR/server/ca.crt"
install -m 0644 "$OVPN_EASYRSA_DIR/pki/issued/server.crt" "$OVPN_DIR/server/server.crt"
install -m 0600 "$OVPN_EASYRSA_DIR/pki/private/server.key" "$OVPN_DIR/server/server.key"
install -m 0644 "$OVPN_EASYRSA_DIR/pki/dh.pem" "$OVPN_DIR/server/dh.pem"
install -m 0644 "$OVPN_EASYRSA_DIR/pki/crl.pem" "$OVPN_DIR/server/crl.pem"
chmod 600 "$OVPN_EASYRSA_DIR/pki/private/"*.key 2>/dev/null || true
chmod 600 "$OVPN_EASYRSA_DIR/pki/private/ca.key" 2>/dev/null || true
if [[ ! -s "$OVPN_DIR/server/ta.key" ]]; then
  (umask 077; openvpn --genkey secret "$OVPN_DIR/server/ta.key") || { echo "ERROR: no se pudo generar ta.key." >&2; exit 1; }
fi
chmod 600 "$OVPN_DIR/server/ta.key"

# Puertos efectivos (los lee ovpn-make-client para los .ovpn).
printf 'OVPN_TCP_PORT=%s\nOVPN_UDP_PORT=%s\n' "$OVPN_TCP_PORT" "$OVPN_UDP_PORT" > /etc/openvpn/ports.env
chmod 644 /etc/openvpn/ports.env

# Configuración del servidor TCP (10.9.0.0/24) y UDP (10.9.1.0/24).
cat > /etc/openvpn/server/server-tcp.conf <<EOF
port $OVPN_TCP_PORT
proto tcp
dev tun
ca /etc/openvpn/server/ca.crt
cert /etc/openvpn/server/server.crt
key /etc/openvpn/server/server.key
dh /etc/openvpn/server/dh.pem
tls-auth /etc/openvpn/server/ta.key 0
crl-verify /etc/openvpn/server/crl.pem
topology subnet
server $OVPN_TCP_SUBNET 255.255.255.0
ifconfig-pool-persist /etc/openvpn/server/ipp-tcp.txt
push "redirect-gateway def1 bypass-dhcp"
push "dhcp-option DNS 1.1.1.1"
push "dhcp-option DNS 8.8.8.8"
keepalive 10 120
cipher AES-256-GCM
auth SHA256
persist-key
persist-tun
user nobody
group nogroup
status /var/log/openvpn-tcp-status.log
log-append /var/log/openvpn-tcp.log
verb 3
explicit-exit-notify 0
EOF
cat > /etc/openvpn/server/server-udp.conf <<EOF
port $OVPN_UDP_PORT
proto udp
dev tun
ca /etc/openvpn/server/ca.crt
cert /etc/openvpn/server/server.crt
key /etc/openvpn/server/server.key
dh /etc/openvpn/server/dh.pem
tls-auth /etc/openvpn/server/ta.key 0
crl-verify /etc/openvpn/server/crl.pem
topology subnet
server $OVPN_UDP_SUBNET 255.255.255.0
ifconfig-pool-persist /etc/openvpn/server/ipp-udp.txt
push "redirect-gateway def1 bypass-dhcp"
push "dhcp-option DNS 1.1.1.1"
push "dhcp-option DNS 8.8.8.8"
keepalive 10 120
cipher AES-256-GCM
auth SHA256
persist-key
persist-tun
user nobody
group nogroup
status /var/log/openvpn-udp-status.log
log-append /var/log/openvpn-udp.log
verb 3
explicit-exit-notify 1
EOF
chmod 644 /etc/openvpn/server/server-tcp.conf /etc/openvpn/server/server-udp.conf

# Reenvío IPv4 (persistido) + NAT/MASQUERADE para ambas subredes.
mkdir -p /etc/sysctl.d
printf 'net.ipv4.ip_forward=1\n' > /etc/sysctl.d/99-openvpn.conf
sysctl -p /etc/sysctl.d/99-openvpn.conf >/dev/null 2>&1 || sysctl -w net.ipv4.ip_forward=1 || true
cat > /etc/systemd/system/openvpn-nat.service <<EOF
[Unit]
Description=Restore OpenVPN NAT rules
After=network-online.target
Wants=network-online.target
Before=openvpn-server@server-tcp.service openvpn-server@server-udp.service
[Service]
Type=oneshot
ExecStart=/bin/bash -c 'IFACE=\$(ip -4 route ls|grep default|grep -Po "(?<=dev )(\\\\S+)"|head -1); [ -n "\$IFACE" ] && (iptables -t nat -C POSTROUTING -s $OVPN_TCP_SUBNET/24 -o "\$IFACE" -j MASQUERADE 2>/dev/null || iptables -t nat -A POSTROUTING -s $OVPN_TCP_SUBNET/24 -o "\$IFACE" -j MASQUERADE)'
ExecStart=/bin/bash -c 'IFACE=\$(ip -4 route ls|grep default|grep -Po "(?<=dev )(\\\\S+)"|head -1); [ -n "\$IFACE" ] && (iptables -t nat -C POSTROUTING -s $OVPN_UDP_SUBNET/24 -o "\$IFACE" -j MASQUERADE 2>/dev/null || iptables -t nat -A POSTROUTING -s $OVPN_UDP_SUBNET/24 -o "\$IFACE" -j MASQUERADE)'
ExecStart=/bin/bash -c 'iptables -C INPUT -p tcp --dport $OVPN_TCP_PORT -j ACCEPT 2>/dev/null || iptables -I INPUT -p tcp --dport $OVPN_TCP_PORT -j ACCEPT'
ExecStart=/bin/bash -c 'iptables -C INPUT -p udp --dport $OVPN_UDP_PORT -j ACCEPT 2>/dev/null || iptables -I INPUT -p udp --dport $OVPN_UDP_PORT -j ACCEPT'
RemainAfterExit=yes
[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable openvpn-nat.service || { echo "ERROR: no se pudo habilitar OpenVPN NAT." >&2; exit 1; }
systemctl start openvpn-nat.service || { echo "ERROR: no se pudo iniciar OpenVPN NAT." >&2; exit 1; }
netfilter-persistent save >/dev/null 2>&1 || true

# Helpers que usa el menú: crear y revocar clientes.
# ovpn-make-client <usuario>: genera certificado de cliente y los
# dos .ovpn (TCP y UDP) con CA/cert/clave/ta incrustados, modo 600.
cat <<'EOF_OVPN_MAKE' > /usr/local/bin/ovpn-make-client
#!/bin/bash
# Crea el certificado de un cliente OpenVPN y sus .ovpn (TCP y UDP).
set -o pipefail
umask 077
user="$1"
[ -n "$user" ] || { echo "ovpn-make-client: falta el usuario." >&2; exit 1; }
case "$user" in *[!A-Za-z0-9_.-]*|""|.*|..*) echo "ovpn-make-client: usuario inválido." >&2; exit 1;; esac
EASYRSA_DIR="/etc/openvpn/easy-rsa"
CLIENTS_DIR="/etc/openvpn/clients"
# shellcheck disable=SC1091
[ -r /etc/openvpn/ports.env ] && . /etc/openvpn/ports.env
OVPN_TCP_PORT="${OVPN_TCP_PORT:-1194}"
OVPN_UDP_PORT="${OVPN_UDP_PORT:-1194}"
# Dirección del servidor en el .ovpn: el dominio de la instalación si
# resuelve a la IP pública de este servidor; si no (sin dominio, dominio
# detrás de un CDN como Cloudflare, que no deja pasar OpenVPN, o DNS sin
# propagar), la IP pública. hostname -I daría la IP privada en la nube.
PUBLIC_IP="$(curl -4 -s --max-time 3 https://ipv4.icanhazip.com 2>/dev/null || hostname -I | awk '{print $1}')"
DOMAIN="$(cat /etc/nexora-tunnel/deekayvpn/domain.txt 2>/dev/null)"
if [ -z "$DOMAIN" ]; then
  DOMAIN="$PUBLIC_IP"
elif ! printf '%s' "$DOMAIN" | grep -Eq '^[0-9]+(\.[0-9]+){3}$'; then
  RESOLVED="$(getent ahostsv4 "$DOMAIN" 2>/dev/null | awk 'NR == 1 { print $1 }')"
  if [ -n "$PUBLIC_IP" ] && [ "$RESOLVED" != "$PUBLIC_IP" ]; then
    echo "ovpn-make-client: $DOMAIN no resuelve a $PUBLIC_IP; el .ovpn usa la IP." >&2
    DOMAIN="$PUBLIC_IP"
  fi
fi
[ -n "$DOMAIN" ] || { echo "ovpn-make-client: no se pudo determinar la dirección del servidor." >&2; exit 1; }
[ -d "$EASYRSA_DIR/pki" ] || { echo "ovpn-make-client: no existe la PKI." >&2; exit 1; }
cd "$EASYRSA_DIR" || exit 1
export EASYRSA_BATCH=1
./easyrsa gen-req "$user" nopass || exit 1
./easyrsa sign-req client "$user" || exit 1
unset EASYRSA_BATCH
for proto in tcp udp; do
  if [ "$proto" = "tcp" ]; then port="$OVPN_TCP_PORT"; else port="$OVPN_UDP_PORT"; fi
  {
    echo "client"
    echo "dev tun"
    echo "proto $proto"
    echo "remote $DOMAIN $port"
    echo "resolv-retry infinite"
    echo "nobind"
    echo "persist-key"
    echo "persist-tun"
    echo "remote-cert-tls server"
    echo "cipher AES-256-GCM"
    echo "auth SHA256"
    echo "key-direction 1"
    echo "verb 3"
    echo "<ca>"
    cat "$EASYRSA_DIR/pki/ca.crt"
    echo "</ca>"
    echo "<cert>"
    cat "$EASYRSA_DIR/pki/issued/$user.crt"
    echo "</cert>"
    echo "<key>"
    cat "$EASYRSA_DIR/pki/private/$user.key"
    echo "</key>"
    echo "<tls-auth>"
    cat /etc/openvpn/server/ta.key
    echo "</tls-auth>"
  } > "$CLIENTS_DIR/$user-$proto.ovpn" || exit 1
  chmod 600 "$CLIENTS_DIR/$user-$proto.ovpn"
done
EOF_OVPN_MAKE
chmod 700 /usr/local/bin/ovpn-make-client

# ovpn-revoke-client <usuario>: revoca el certificado, regenera la
# CRL y reinicia ambas instancias (la CRL solo se relee al arrancar).
cat <<'EOF_OVPN_REVOKE' > /usr/local/bin/ovpn-revoke-client
#!/bin/bash
# Revoca el certificado de un cliente OpenVPN y actualiza la CRL.
set -o pipefail
umask 077
user="$1"
[ -n "$user" ] || { echo "ovpn-revoke-client: falta el usuario." >&2; exit 1; }
EASYRSA_DIR="/etc/openvpn/easy-rsa"
[ -d "$EASYRSA_DIR/pki" ] || { echo "ovpn-revoke-client: no existe la PKI." >&2; exit 1; }
cd "$EASYRSA_DIR" || exit 1
export EASYRSA_BATCH=1
./easyrsa revoke "$user" || { echo "ovpn-revoke-client: no se pudo revocar $user." >&2; exit 1; }
./easyrsa gen-crl || exit 1
unset EASYRSA_BATCH
install -m 0644 "$EASYRSA_DIR/pki/crl.pem" /etc/openvpn/server/crl.pem || exit 1
rm -f "/etc/openvpn/clients/$user-tcp.ovpn" "/etc/openvpn/clients/$user-udp.ovpn" || true
systemctl restart openvpn-server@server-tcp.service openvpn-server@server-udp.service || {
  echo "ovpn-revoke-client: no se pudieron reiniciar las instancias OpenVPN." >&2
  exit 1
}
EOF_OVPN_REVOKE
chmod 700 /usr/local/bin/ovpn-revoke-client

systemctl daemon-reload
systemctl enable openvpn-server@server-tcp.service openvpn-server@server-udp.service || { echo "ERROR: no se pudo habilitar OpenVPN." >&2; exit 1; }
systemctl start openvpn-server@server-tcp.service || { echo "ERROR: no se pudo iniciar OpenVPN TCP." >&2; exit 1; }
systemctl start openvpn-server@server-udp.service || { echo "ERROR: no se pudo iniciar OpenVPN UDP." >&2; exit 1; }

# Expiración diaria (mismo patrón que 55-expiry-crons.sh: expiración
# = ÚLTIMO campo; bloqueo, tmp y reinstalación atómica). Revoca el
# certificado del cliente expirado y borra sus archivos.
cat <<'EOF_OVPN_EXP' > /usr/local/bin/openvpn-exp
#!/bin/bash
set -o pipefail
umask 077
now=$(date +%Y-%m-%d)
USER_DB="/etc/openvpn/users.txt"
[ -f "$USER_DB" ] || exit 0
exec 9>/run/lock/openvpn-config.lock
flock -w 30 9 || { logger -t openvpn-exp "Timed out waiting for the OpenVPN config lock"; exit 1; }
work_dir=$(mktemp -d /tmp/openvpn-exp.XXXXXX) || exit 1
trap 'rm -rf "$work_dir"' EXIT
mapfile -t expired_users < <(awk -v d="$now" '$NF < d {print $1}' "$USER_DB")
[ "${#expired_users[@]}" -gt 0 ] || exit 0
awk -v d="$now" '$NF >= d' "$USER_DB" > "$work_dir/users.txt" || exit 1
install -m 600 "$work_dir/users.txt" "$USER_DB" || exit 1
for _ovpn_user in "${expired_users[@]}"; do
  /usr/local/bin/ovpn-revoke-client "$_ovpn_user" 2>/dev/null || logger -t openvpn-exp "no se pudo revocar $_ovpn_user"
done
unset _ovpn_user
EOF_OVPN_EXP
chmod +x /usr/local/bin/openvpn-exp
echo "5 0 * * * root /usr/local/bin/openvpn-exp >/dev/null 2>&1" > /etc/cron.d/openvpn-expiry
# === IKEv2 (strongSwan, EAP-MSCHAPv2) ===
# VPN nativa del teléfono (Android/iOS/Windows/macOS): no necesita
# ninguna app. Autenticación por usuario + contraseña con
# EAP-MSCHAPv2 (contraseñas VISIBLES en el menú y en
# /etc/ipsec.d/users.txt, por la regla de Pedro: nunca se ocultan).
# Alternativa EAP-TLS (certificado de cliente): ver la nota al final
# de este módulo y docs/PROTOCOLS.md; no se instala por defecto.
# Subred de clientes 10.10.0.0/24: no colisiona con ninguna subred
# del instalador (ningún módulo usa 10.x, 172.16/12 ni 192.168.x —
# verificado en todos los módulos).
# Puertos: UDP 500 + UDP 4500 (el coordinador los añade a 40-base.sh;
# este módulo además los abre en vivo con iptables + persistencia,
# como hace 64-hysteria2.sh).
IKEV2_SUBNET="10.10.0.0/24"
IKEV2_USER_DB="/etc/ipsec.d/users.txt"

echo "Instalando IKEv2 (strongSwan, UDP 500 + 4500)..."
DEBIAN_FRONTEND=noninteractive apt-get install -y strongswan strongswan-pki || { echo "ERROR: no se pudo instalar strongSwan." >&2; exit 1; }
# EAP-MSCHAPv2 vive en los plugins extra de charon. El nombre del
# paquete varía entre versiones de Ubuntu: se prueban ambos.
# SIN VERIFICAR EN CAJA REAL: qué nombre de paquete trae Ubuntu 26.04
# y si EAP-MSCHAPv2 queda cargado tras instalarlo.
if ! apt-get install -y libcharon-extra-plugins 2>/dev/null; then
  DEBIAN_FRONTEND=noninteractive apt-get install -y libstrongswan-extra-plugins || echo "ADVERTENCIA: no se pudo instalar el paquete de plugins EAP; revisa que EAP-MSCHAPv2 cargue (ipsec statusall)." >&2
fi

mkdir -p /etc/ipsec.d/{cacerts,certs,private}
chmod 700 /etc/ipsec.d/private
touch "$IKEV2_USER_DB"
chmod 600 "$IKEV2_USER_DB"

# CA propia + certificado de servidor (SAN = dominio del VPS).
# Las claves privadas quedan en modo 600.
DOMAIN_CERT="$(cat /etc/nexora-tunnel/deekayvpn/domain.txt 2>/dev/null || hostname -I | awk '{print $1}')"
if [[ ! -s /etc/ipsec.d/cacerts/ca-cert.pem ]]; then
  (umask 077; pki --gen --type rsa --size 4096 --outform pem > /etc/ipsec.d/private/ca-key.pem) || { echo "ERROR: no se pudo generar la clave de la CA IKEv2." >&2; exit 1; }
  chmod 600 /etc/ipsec.d/private/ca-key.pem
  pki --self --ca --lifetime 3650 --in /etc/ipsec.d/private/ca-key.pem --type rsa \
    --dn "CN=Nexora Tunnel IKEv2 CA" --outform pem > /etc/ipsec.d/cacerts/ca-cert.pem || { echo "ERROR: no se pudo crear la CA IKEv2." >&2; exit 1; }
  (umask 077; pki --gen --type rsa --size 4096 --outform pem > /etc/ipsec.d/private/server-key.pem) || { echo "ERROR: no se pudo generar la clave del servidor IKEv2." >&2; exit 1; }
  chmod 600 /etc/ipsec.d/private/server-key.pem
  pki --issue --lifetime 730 --in /etc/ipsec.d/private/server-key.pem --type rsa \
    --cacert /etc/ipsec.d/cacerts/ca-cert.pem --cakey /etc/ipsec.d/private/ca-key.pem \
    --dn "CN=$DOMAIN_CERT" --san "$DOMAIN_CERT" \
    --flag serverAuth --flag ikeIntermediate --outform pem > /etc/ipsec.d/certs/server-cert.pem || { echo "ERROR: no se pudo emitir el certificado del servidor IKEv2." >&2; exit 1; }
fi
chmod 600 /etc/ipsec.d/private/ca-key.pem /etc/ipsec.d/private/server-key.pem
chmod 644 /etc/ipsec.d/cacerts/ca-cert.pem /etc/ipsec.d/certs/server-cert.pem

# ipsec.conf: un solo túnel IKEv2, EAP-MSCHAPv2, pool 10.10.0.0/24.
cat > /etc/ipsec.conf <<EOF
# strongSwan IKEv2 (Nexora Tunnel) — EAP-MSCHAPv2, usuario + contraseña.
config setup
    charondebug="ike 1, knl 1, cfg 0"
    uniqueids=no

conn ikev2-vpn
    auto=add
    compress=no
    type=tunnel
    keyexchange=ikev2
    fragmentation=yes
    forceencaps=yes
    dpdaction=clear
    dpddelay=300s
    rekey=no
    left=%any
    leftid=@$DOMAIN_CERT
    leftcert=server-cert.pem
    leftsendcert=always
    leftsubnet=0.0.0.0/0
    right=%any
    rightid=%any
    rightauth=eap-mschapv2
    rightsourceip=10.10.0.0/24
    rightdns=1.1.1.1,8.8.8.8
    rightsendcert=never
    eap_identity=%identity
    ike=aes256-sha256-modp2048,aes128-sha256-modp2048
    esp=aes256-sha256,aes128-sha256
EOF
chmod 644 /etc/ipsec.conf

# ikev2-sync: reconstruye las líneas de usuario de ipsec.secrets
# desde users.txt (formato canónico de 3 campos: usuario contraseña
# expiración) sin tocar la línea RSA del servidor. Lo usa el menú y
# el cron de expiración; aplica con `ipsec rereadsecrets`.
cat <<'EOF_IKEV2_SYNC' > /usr/local/bin/ikev2-sync
#!/bin/bash
# Reconstruye las credenciales EAP de /etc/ipsec.secrets desde users.txt.
set -o pipefail
umask 077
USER_DB="/etc/ipsec.d/users.txt"
SECRETS="/etc/ipsec.secrets"
[ -f "$USER_DB" ] || { echo "ikev2-sync: falta $USER_DB." >&2; exit 1; }
tmp_secrets=$(mktemp /tmp/ipsec.secrets.XXXXXX) || exit 1
trap 'rm -f "$tmp_secrets"' EXIT
printf ': RSA /etc/ipsec.d/private/server-key.pem\n' > "$tmp_secrets"
while read -r _ik_user _ik_pass _ik_exp; do
  [ -n "$_ik_user" ] || continue
  case "$_ik_user" in \#*) continue;; esac
  printf '%s : EAP "%s"\n' "$_ik_user" "$_ik_pass" >> "$tmp_secrets"
done < "$USER_DB"
install -m 600 "$tmp_secrets" "$SECRETS" || exit 1
ipsec rereadsecrets 2>/dev/null || systemctl restart strongswan-starter.service 2>/dev/null || systemctl restart strongswan.service 2>/dev/null || true
EOF_IKEV2_SYNC
chmod 700 /usr/local/bin/ikev2-sync

# Reenvío IPv4 (persistido) + NAT/MASQUERADE para la subred IKEv2.
mkdir -p /etc/sysctl.d
printf 'net.ipv4.ip_forward=1\n' > /etc/sysctl.d/99-ikev2.conf
sysctl -p /etc/sysctl.d/99-ikev2.conf >/dev/null 2>&1 || sysctl -w net.ipv4.ip_forward=1 || true
cat > /etc/systemd/system/ikev2-nat.service <<EOF
[Unit]
Description=Restore IKEv2 NAT rules
After=network-online.target
Wants=network-online.target
Before=strongswan-starter.service
[Service]
Type=oneshot
ExecStart=/bin/bash -c 'IFACE=\$(ip -4 route ls|grep default|grep -Po "(?<=dev )(\\\\S+)"|head -1); [ -n "\$IFACE" ] && (iptables -t nat -C POSTROUTING -s $IKEV2_SUBNET -o "\$IFACE" -j MASQUERADE 2>/dev/null || iptables -t nat -A POSTROUTING -s $IKEV2_SUBNET -o "\$IFACE" -j MASQUERADE)'
ExecStart=/bin/bash -c 'iptables -C INPUT -p udp --dport 500 -j ACCEPT 2>/dev/null || iptables -I INPUT -p udp --dport 500 -j ACCEPT'
ExecStart=/bin/bash -c 'iptables -C INPUT -p udp --dport 4500 -j ACCEPT 2>/dev/null || iptables -I INPUT -p udp --dport 4500 -j ACCEPT'
ExecStart=/bin/bash -c 'iptables -C FORWARD -s $IKEV2_SUBNET -j ACCEPT 2>/dev/null || iptables -I FORWARD -s $IKEV2_SUBNET -j ACCEPT'
RemainAfterExit=yes
[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable ikev2-nat.service || { echo "ERROR: no se pudo habilitar IKEv2 NAT." >&2; exit 1; }
systemctl start ikev2-nat.service || { echo "ERROR: no se pudo iniciar IKEv2 NAT." >&2; exit 1; }
netfilter-persistent save >/dev/null 2>&1 || true

/usr/local/bin/ikev2-sync || { echo "ERROR: no se pudo generar /etc/ipsec.secrets inicial." >&2; exit 1; }
systemctl enable strongswan-starter.service 2>/dev/null || systemctl enable strongswan.service || { echo "ERROR: no se pudo habilitar strongSwan." >&2; exit 1; }
systemctl restart strongswan-starter.service 2>/dev/null || systemctl restart strongswan.service || { echo "ERROR: no se pudo iniciar strongSwan." >&2; exit 1; }

# NOTA EAP-TLS (no instalado): para autenticar por certificado de
# cliente en vez de contraseña, se emite un certificado por usuario
# con `pki --issue ... --dn "CN=<usuario>"` en /etc/ipsec.d/certs/ y
# se añade una segunda conexión con `rightauth=eap-tls` (o se cambia
# rightauth en ikev2-vpn). La CA ya existe en /etc/ipsec.d/cacerts/.

# Expiración diaria (mismo patrón que 55-expiry-crons.sh: expiración
# = ÚLTIMO campo; bloqueo, tmp y reinstalación atómica).
cat <<'EOF_IKEV2_EXP' > /usr/local/bin/ikev2-exp
#!/bin/bash
set -o pipefail
umask 077
now=$(date +%Y-%m-%d)
USER_DB="/etc/ipsec.d/users.txt"
[ -f "$USER_DB" ] || exit 0
exec 9>/run/lock/ikev2-config.lock
flock -w 30 9 || { logger -t ikev2-exp "Timed out waiting for the IKEv2 config lock"; exit 1; }
work_dir=$(mktemp -d /tmp/ikev2-exp.XXXXXX) || exit 1
trap 'rm -rf "$work_dir"' EXIT
mapfile -t expired_users < <(awk -v d="$now" '$NF < d {print $1}' "$USER_DB")
[ "${#expired_users[@]}" -gt 0 ] || exit 0
awk -v d="$now" '$NF >= d' "$USER_DB" > "$work_dir/users.txt" || exit 1
install -m 600 "$work_dir/users.txt" "$USER_DB" || exit 1
/usr/local/bin/ikev2-sync || { logger -t ikev2-exp "ikev2-sync failed after expiry cleanup"; exit 1; }
EOF_IKEV2_EXP
chmod +x /usr/local/bin/ikev2-exp
echo "5 0 * * * root /usr/local/bin/ikev2-exp >/dev/null 2>&1" > /etc/cron.d/ikev2-expiry
# === OPENCONNECT (ocserv, TCP 8447) ===
# VPN compatible con Cisco AnyConnect: el cliente oficial
# (OpenConnect / AnyConnect) existe para Android, iOS, Windows y
# macOS. Autenticación por usuario + contraseña (ocpasswd).
# Contraseñas VISIBLES en el menú y en /etc/ocserv/users.txt, por la
# regla de Pedro: nunca se ocultan (el hash vive solo en ocpasswd).
# Puerto TCP 8447: el 443 es de Xray y el 4443 es de stunnel, NO se
# reutilizan. Subred de clientes 10.11.0.0/24: no colisiona con
# ninguna subred del instalador (ningún módulo usa 10.x, 172.16/12 ni
# 192.168.x — verificado en todos los módulos).
# Puerto: TCP 8447 (el coordinador lo añade a 40-base.sh; este
# módulo además lo abre en vivo con iptables + persistencia, como
# hace 64-hysteria2.sh).
# NOTA DE NUMERACIÓN: el ensamblador (scripts/build-legacy.sh)
# concatena en orden del MANIFIESTO, no por nombre de archivo; "6a"
# ordena lexicográficamente después de "69" y antes de "70", así que
# el orden 67, 68, 69, 6a, 70 es el mismo en ambos criterios.
OCSERV_PORT="${OCSERV_PORT:-8447}"
OCSERV_SUBNET="10.11.0.0/24"
OCSERV_DIR="/etc/ocserv"
OCSERV_USER_DB="/etc/ocserv/users.txt"

echo "Instalando OpenConnect (ocserv, TCP $OCSERV_PORT)..."
DEBIAN_FRONTEND=noninteractive apt-get install -y ocserv || { echo "ERROR: no se pudo instalar ocserv." >&2; exit 1; }

mkdir -p "$OCSERV_DIR"
touch "$OCSERV_USER_DB"
chmod 600 "$OCSERV_USER_DB"

# Reutiliza el certificado Xray del servidor (mismo patrón que
# Hysteria v1/v2: copias, no enlaces, para no propagar permisos).
install -m 0644 /etc/xray/xray.crt /etc/ocserv/server.crt
install -m 0600 /etc/xray/xray.key /etc/ocserv/server.key
chmod 600 /etc/ocserv/server.key
chmod 644 /etc/ocserv/server.crt

# ocserv.conf. run-as-user nobody: ocserv crea el tun como root y
# luego baja privilegios (comportamiento estándar del demonio).
# SIN VERIFICAR EN CAJA REAL: que ocserv 1.x de Ubuntu 26.04 acepte
# esta combinación exacta de directivas y arranque con ella.
cat > /etc/ocserv/ocserv.conf <<EOF
# OpenConnect (ocserv) — Nexora Tunnel
auth = "plain[passwd=/etc/ocserv/ocpasswd]"
tcp-port = $OCSERV_PORT
listen-host = 0.0.0.0
run-as-user = nobody
run-as-group = nogroup
socket-file = /run/ocserv.sock
server-cert = /etc/ocserv/server.crt
server-key = /etc/ocserv/server.key
ca-cert = /etc/xray/xray.crt
ipv4-network = 10.11.0.0
ipv4-netmask = 255.255.255.0
dns = 1.1.1.1
dns = 8.8.8.8
route = default
max-clients = 64
max-same-clients = 1
keepalive = 32400
dpd = 90
mobile-dpd = 1800
try-mtu-discovery = true
cert-user-oid = 0.9.2342.19200300.100.1.1
cisco-client-compat = true
dtls-legacy = true
EOF
chmod 644 /etc/ocserv/ocserv.conf

# ocserv-sync: reconstruye /etc/ocserv/ocpasswd desde users.txt
# (formato canónico de 3 campos: usuario contraseña expiración).
# ocpasswd con -c crea el archivo; sin -c añade usuarios. Lo usa el
# menú y el cron de expiración.
# SIN VERIFICAR EN CAJA REAL: el comportamiento exacto de ocpasswd
# con entrada por stdin (doble prompt de contraseña) en la versión
# empaquetada en Ubuntu 26.04.
cat <<'EOF_OCSERV_SYNC' > /usr/local/bin/ocserv-sync
#!/bin/bash
# Reconstruye /etc/ocserv/ocpasswd desde /etc/ocserv/users.txt.
set -o pipefail
umask 077
USER_DB="/etc/ocserv/users.txt"
PASSWD="/etc/ocserv/ocpasswd"
[ -f "$USER_DB" ] || { echo "ocserv-sync: falta $USER_DB." >&2; exit 1; }
tmp_passwd=$(mktemp /tmp/ocpasswd.XXXXXX) || exit 1
trap 'rm -f "$tmp_passwd"' EXIT
_first=1
while read -r _oc_user _oc_pass _oc_exp; do
  [ -n "$_oc_user" ] || continue
  case "$_oc_user" in \#*) continue;; esac
  if [ "$_first" = 1 ]; then
    printf '%s\n%s\n' "$_oc_pass" "$_oc_pass" | ocpasswd -c "$tmp_passwd" "$_oc_user" || { echo "ocserv-sync: ocpasswd falló para $_oc_user." >&2; exit 1; }
    _first=0
  else
    printf '%s\n%s\n' "$_oc_pass" "$_oc_pass" | ocpasswd "$tmp_passwd" "$_oc_user" || { echo "ocserv-sync: ocpasswd falló para $_oc_user." >&2; exit 1; }
  fi
done < "$USER_DB"
install -m 600 "$tmp_passwd" "$PASSWD" || exit 1
systemctl reload ocserv.service 2>/dev/null || systemctl restart ocserv.service 2>/dev/null || true
EOF_OCSERV_SYNC
chmod 700 /usr/local/bin/ocserv-sync

# Reenvío IPv4 (persistido) + NAT/MASQUERADE para la subred ocserv.
mkdir -p /etc/sysctl.d
printf 'net.ipv4.ip_forward=1\n' > /etc/sysctl.d/99-openconnect.conf
sysctl -p /etc/sysctl.d/99-openconnect.conf >/dev/null 2>&1 || sysctl -w net.ipv4.ip_forward=1 || true
cat > /etc/systemd/system/openconnect-nat.service <<EOF
[Unit]
Description=Restore OpenConnect NAT rules
After=network-online.target
Wants=network-online.target
Before=ocserv.service
[Service]
Type=oneshot
ExecStart=/bin/bash -c 'IFACE=\$(ip -4 route ls|grep default|grep -Po "(?<=dev )(\\\\S+)"|head -1); [ -n "\$IFACE" ] && (iptables -t nat -C POSTROUTING -s $OCSERV_SUBNET -o "\$IFACE" -j MASQUERADE 2>/dev/null || iptables -t nat -A POSTROUTING -s $OCSERV_SUBNET -o "\$IFACE" -j MASQUERADE)'
ExecStart=/bin/bash -c 'iptables -C INPUT -p tcp --dport $OCSERV_PORT -j ACCEPT 2>/dev/null || iptables -I INPUT -p tcp --dport $OCSERV_PORT -j ACCEPT'
ExecStart=/bin/bash -c 'iptables -C FORWARD -s $OCSERV_SUBNET -j ACCEPT 2>/dev/null || iptables -I FORWARD -s $OCSERV_SUBNET -j ACCEPT'
RemainAfterExit=yes
[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable openconnect-nat.service || { echo "ERROR: no se pudo habilitar OpenConnect NAT." >&2; exit 1; }
systemctl start openconnect-nat.service || { echo "ERROR: no se pudo iniciar OpenConnect NAT." >&2; exit 1; }
netfilter-persistent save >/dev/null 2>&1 || true

/usr/local/bin/ocserv-sync || { echo "ERROR: no se pudo generar /etc/ocserv/ocpasswd inicial." >&2; exit 1; }
systemctl enable ocserv.service || { echo "ERROR: no se pudo habilitar ocserv." >&2; exit 1; }
systemctl start ocserv.service || { echo "ERROR: no se pudo iniciar ocserv." >&2; exit 1; }

# Expiración diaria (mismo patrón que 55-expiry-crons.sh: expiración
# = ÚLTIMO campo; bloqueo, tmp y reinstalación atómica).
cat <<'EOF_OCSERV_EXP' > /usr/local/bin/openconnect-exp
#!/bin/bash
set -o pipefail
umask 077
now=$(date +%Y-%m-%d)
USER_DB="/etc/ocserv/users.txt"
[ -f "$USER_DB" ] || exit 0
exec 9>/run/lock/openconnect-config.lock
flock -w 30 9 || { logger -t openconnect-exp "Timed out waiting for the OpenConnect config lock"; exit 1; }
work_dir=$(mktemp -d /tmp/openconnect-exp.XXXXXX) || exit 1
trap 'rm -rf "$work_dir"' EXIT
mapfile -t expired_users < <(awk -v d="$now" '$NF < d {print $1}' "$USER_DB")
[ "${#expired_users[@]}" -gt 0 ] || exit 0
awk -v d="$now" '$NF >= d' "$USER_DB" > "$work_dir/users.txt" || exit 1
install -m 600 "$work_dir/users.txt" "$USER_DB" || exit 1
/usr/local/bin/ocserv-sync || { logger -t openconnect-exp "ocserv-sync failed after expiry cleanup"; exit 1; }
EOF_OCSERV_EXP
chmod +x /usr/local/bin/openconnect-exp
echo "5 0 * * * root /usr/local/bin/openconnect-exp >/dev/null 2>&1" > /etc/cron.d/openconnect-expiry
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
  # Expiración automática (misma definición que install_naiveproxy del menú;
  # tests/unit/test-niche-expiry.sh exige que sean idénticas).
cat <<'EOF_NAIVE_EXP' > /usr/local/bin/naiveproxy-exp
#!/bin/bash
# naiveproxy-exp — poda diaria de cuentas NaïveProxy expiradas.
# La expiración es el ÚLTIMO campo de users.txt (usuario contraseña
# expiración). Quita del Caddyfile las líneas basic_auth de los usuarios
# expirados, valida con `caddy validate` y reinicia, con rollback.
# Si no queda ninguna cuenta vigente, DETIENE y deshabilita el servicio:
# un forward_proxy sin basic_auth sería un proxy abierto.
set -o pipefail
umask 077
now=$(date +%Y-%m-%d)
USER_DB="/etc/naiveproxy/users.txt"
CONFIG="/etc/naiveproxy/Caddyfile"
[ -s "$USER_DB" ] || exit 0
exec 9>/run/lock/naiveproxy-config.lock
flock -w 30 9 || { logger -t naiveproxy-exp "Timed out waiting for the NaiveProxy config lock"; exit 1; }
work_dir=$(mktemp -d /tmp/naiveproxy-exp.XXXXXX) || exit 1
trap 'rm -rf "$work_dir"' EXIT
awk -v d="$now" 'NF && $NF < d {print $1}' "$USER_DB" > "$work_dir/expired" || exit 1
[ -s "$work_dir/expired" ] || exit 0
awk -v d="$now" 'NF && $NF >= d' "$USER_DB" > "$work_dir/users.txt" || exit 1
cp -p "$USER_DB" "$work_dir/users.backup" || exit 1
if [ ! -s "$work_dir/users.txt" ]; then
  systemctl disable --now naiveproxy.service >/dev/null 2>&1 || systemctl stop naiveproxy.service >/dev/null 2>&1 || true
  install -m 600 "$work_dir/users.txt" "$USER_DB" || exit 1
  logger -t naiveproxy-exp "All NaiveProxy accounts expired; service stopped and disabled until a new account is added"
  exit 0
fi
[ -s "$CONFIG" ] || { logger -t naiveproxy-exp "Missing $CONFIG"; exit 1; }
awk 'NR == FNR {expired[$1] = 1; next} $1 == "basic_auth" && ($2 in expired) {next} {print}' \
  "$work_dir/expired" "$CONFIG" > "$work_dir/Caddyfile" || exit 1
grep -q '^[[:space:]]*basic_auth[[:space:]]' "$work_dir/Caddyfile" || { logger -t naiveproxy-exp "Refusing to write a Caddyfile without basic_auth"; exit 1; }
/usr/local/bin/caddy-naive validate --config "$work_dir/Caddyfile" --adapter caddyfile >/dev/null 2>&1 || { logger -t naiveproxy-exp "Pruned Caddyfile does not validate; nothing changed"; exit 1; }
cp -p "$CONFIG" "$work_dir/config.backup" || exit 1
install -m 600 "$work_dir/Caddyfile" "$CONFIG" || exit 1
install -m 600 "$work_dir/users.txt" "$USER_DB" || exit 1
systemctl restart naiveproxy.service || {
  install -m 600 "$work_dir/config.backup" "$CONFIG"
  install -m 600 "$work_dir/users.backup" "$USER_DB"
  systemctl restart naiveproxy.service || true
  logger -t naiveproxy-exp "Expiry update rolled back because NaiveProxy failed to restart"
  exit 1
}
EOF_NAIVE_EXP
chmod 755 /usr/local/bin/naiveproxy-exp
echo "15 0 * * * root /usr/local/bin/naiveproxy-exp >/dev/null 2>&1" > /etc/cron.d/naiveproxy-expiry
  echo "NaïveProxy instalado en el puerto TCP $NAIVE_PORT."
  echo "Servidor: ${DOMAIN}:${NAIVE_PORT}"
  echo "Usuario NaïveProxy (visible): $(awk 'NR==1{print $1}' /etc/naiveproxy/users.txt)"
  echo "Contraseña NaïveProxy (visible): $(awk 'NR==1{print $2}' /etc/naiveproxy/users.txt)"
  echo "URL de proxy (cliente naive): https://$(awk 'NR==1{print $1":"$2}' /etc/naiveproxy/users.txt)@${DOMAIN}:${NAIVE_PORT}"
  echo "Si el certificado es autofirmado, el cliente debe permitir certificados no confiables."
fi
# === SNELL v4 (servidor oficial Surge) — TCP 8446 ===
# Binario único precompilado desde el CDN oficial de Surge
# (dl.nssurge.com): snell-server-v4.1.1-linux-<arch>.zip.
# Sin checksum publicado por el autor: se verifica descomprimiendo y
# levantando el servicio (systemctl is-active tras el arranque).
# Una sola PSK compartida para todo el servidor: Snell NO tiene cuentas
# por usuario. El menú muestra la PSK y permite regenerarla; regenerar
# invalida a todos los clientes con la PSK anterior.
# Se fija la v4.1.1 (última v4): la v5 y la v6 existen, pero la v6 NO es
# compatible con clientes v4/v5 y la v4 es la que soportan más clientes
# (Surge, Streisand, NekoBox y apps de su clase).
# Línea de cliente (Surge): nombre = snell, host, 8446,
# psk=<PSK>, version=4, tfo=true
SNELL_PORT="8446"
SNELL_VER="v4.1.1"
case "$(uname -m)" in
  x86_64|amd64) SNELL_ARCH="amd64" ;;
  aarch64|arm64) SNELL_ARCH="aarch64" ;;
  armv7l|armv7*) SNELL_ARCH="armv7l" ;;
  i386|i486|i586|i686) SNELL_ARCH="i386" ;;
  *) echo "Arquitectura no soportada para Snell: $(uname -m)"; exit 1 ;;
esac

SNELL_ASSET="snell-server-${SNELL_VER}-linux-${SNELL_ARCH}.zip"
SNELL_URL="https://dl.nssurge.com/snell/${SNELL_ASSET}"
snell_tmp=$(mktemp -d /tmp/snell-install.XXXXXX) || exit 1
if ! curl -fL --retry 3 -o "$snell_tmp/$SNELL_ASSET" "$SNELL_URL"; then
  rm -rf "$snell_tmp"
  echo "Snell download failed."
  exit 1
fi
command -v unzip >/dev/null 2>&1 || apt-get install -y unzip >> "$LOG_FILE" 2>&1 || { echo "ERROR: no se pudo instalar unzip (necesario para Snell)."; rm -rf "$snell_tmp"; exit 1; }
if ! unzip -o -q "$snell_tmp/$SNELL_ASSET" -d "$snell_tmp" 2>/dev/null; then
  rm -rf "$snell_tmp"
  echo "Snell extraction failed."
  exit 1
fi
snell_bin=$(find "$snell_tmp" -name 'snell-server' -type f 2>/dev/null | head -n 1)
if [[ -z "$snell_bin" ]]; then
  rm -rf "$snell_tmp"
  echo "Snell binary not found in the release archive."
  exit 1
fi
install -m 755 "$snell_bin" /usr/local/bin/snell-server
rm -rf "$snell_tmp"

mkdir -p /etc/snell
if [[ -s /etc/snell/snell-server.conf ]]; then
  SNELL_PSK="$(awk -F'=' '/^[[:space:]]*psk[[:space:]]*=/{gsub(/[[:space:]]/, "", $2); print $2; exit}' /etc/snell/snell-server.conf)"
fi
if [[ -z "${SNELL_PSK:-}" ]]; then
  if command -v openssl >/dev/null 2>&1; then
    SNELL_PSK="$(openssl rand -hex 16)"
  else
    SNELL_PSK="sn-$RANDOM$RANDOM$RANDOM$RANDOM"
  fi
fi
cat > /etc/snell/snell-server.conf <<EOF_SNELL_CONF
[snell-server]
listen = 0.0.0.0:${SNELL_PORT}
psk = ${SNELL_PSK}
ipv6 = false
EOF_SNELL_CONF
chmod 600 /etc/snell/snell-server.conf
printf '%s\n' "$SNELL_VER" > /etc/snell/version.txt
chmod 600 /etc/snell/version.txt
unset SNELL_PSK

cat > /etc/systemd/system/snell-server.service <<'EOF_SNELL_SERVICE'
[Unit]
Description=Snell v4 server (Surge)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=root
ExecStart=/usr/local/bin/snell-server -c /etc/snell/snell-server.conf
Restart=on-failure
RestartSec=2s
LimitNOFILE=1048576
NoNewPrivileges=true
PrivateTmp=true
ProtectHome=true
ProtectSystem=full
ReadWritePaths=/etc/snell

[Install]
WantedBy=multi-user.target
EOF_SNELL_SERVICE

iptables -C INPUT -p tcp --dport "$SNELL_PORT" -j ACCEPT 2>/dev/null || iptables -I INPUT -p tcp --dport "$SNELL_PORT" -j ACCEPT
netfilter-persistent save >/dev/null 2>&1 || true
systemctl daemon-reload
systemctl enable snell-server.service
if ! systemctl restart snell-server.service; then
  journalctl -u snell-server -n 50 --no-pager
  echo "Snell failed to start."
  exit 1
fi
if ! systemctl is-active --quiet snell-server.service; then
  journalctl -u snell-server -n 50 --no-pager
  echo "Snell installed but the service is not active."
  exit 1
fi
echo "Snell v4 instalado en el puerto TCP $SNELL_PORT."
echo "Servidor: ${DOMAIN}:${SNELL_PORT}  (version=4)"
echo "PSK de Snell (visible, es la única credencial): $(awk -F'=' '/^[[:space:]]*psk[[:space:]]*=/{gsub(/[[:space:]]/, "", $2); print $2; exit}' /etc/snell/snell-server.conf)"
echo "Línea Surge: Nexora Tunnel = snell, ${DOMAIN}, ${SNELL_PORT}, psk=$(awk -F'=' '/^[[:space:]]*psk[[:space:]]*=/{gsub(/[[:space:]]/, "", $2); print $2; exit}' /etc/snell/snell-server.conf), version=4, tfo=true"
echo "Snell no tiene cuentas por usuario: quien tenga la PSK puede usar el servidor."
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
# MENU CREATION - FULL AND UNCOMPRESSED
# El menú generado lleva el marcador de versión "# nexora-tunnel-version:
# X.Y.Z" (leído por lib/versions.sh para detectar la versión del menú
# instalado). Al subir VERSION, actualiza el marcador en la misma
# revisión: el saneador (scripts/prepare-legacy-runtime.sh) no casa esta
# línea, pero CI verifica que coincida con VERSION (tests/unit/test-migrate.sh).
mkdir -p /usr/local/bin
cp "$NEXORA_TUNNEL_PACKAGE_ROOT/legacy/menu/menu.sh" /usr/local/bin/menu

sed -i "s|DOMAIN_PLACEHOLDER|$DOMAIN|g" /usr/local/bin/menu
chmod +x /usr/local/bin/menu
cp /usr/local/bin/menu /usr/bin/menu
cp /usr/local/bin/menu /usr/bin/Menu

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
