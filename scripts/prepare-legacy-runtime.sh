#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

SOURCE="${1:-}"
OUTPUT="${2:-}"
MODE="${3:-}"
# Fase 2: el menú es un segundo input opcional (origen y salida). Si se
# pasa uno de los dos, el otro es obligatorio: un paso del menú a medias
# dejaría el menú instalado sin sanear (o sin producir) en silencio.
MENU_SOURCE="${4:-}"
MENU_OUTPUT="${5:-}"
[[ -r "$SOURCE" ]] || { echo "ERROR: no se puede leer el instalador original." >&2; exit 1; }
[[ -n "$OUTPUT" ]] || { echo "ERROR: falta el archivo de salida." >&2; exit 1; }
[[ "$MODE" == beta || "$MODE" == licensed ]] || { echo "ERROR: modo de preparación inválido." >&2; exit 1; }
if [[ -n "$MENU_SOURCE" || -n "$MENU_OUTPUT" ]]; then
  [[ -n "$MENU_SOURCE" && -n "$MENU_OUTPUT" ]] || { echo "ERROR: el saneador del menú necesita origen y salida (4.º y 5.º argumentos)." >&2; exit 1; }
  [[ -r "$MENU_SOURCE" ]] || { echo "ERROR: no se puede leer el menú original." >&2; exit 1; }
fi

# Manifiesto legacy (Fase 1): antes del awk, verificar que cada módulo
# listado en legacy/manifest.sha256 sigue teniendo el SHA-256 esperado.
# Si un módulo cambió sin actualizar el manifiesto, fallar cerrado.
# El manifiesto vive junto al instalador (mismo directorio que SOURCE) y
# sus rutas son relativas a ese directorio. Si no hay manifiesto, el
# chequeo solo se exige para el monolito (install-all.sh); los fixtures
# de los tests (otros nombres) no están cubiertos por el manifiesto.
SOURCE_DIR="$(cd -- "$(dirname -- "$SOURCE")" && pwd -P)"
MANIFEST_FILE="$SOURCE_DIR/manifest.sha256"
if [[ -r "$MANIFEST_FILE" ]]; then
  manifest_output="$(cd -- "$SOURCE_DIR" && sha256sum -c -- "$MANIFEST_FILE" 2>&1 || true)"
  if printf '%s\n' "$manifest_output" | grep -q ': FAILED'; then
    bad_module="$(printf '%s\n' "$manifest_output" | grep ': FAILED' | head -n 1 | sed 's/: FAILED.*//')"
    printf 'ERROR: manifiesto legacy desactualizado: %s\n' "$bad_module" >&2
    exit 1
  fi
  if printf '%s\n' "$manifest_output" | grep -q 'no properly formatted'; then
    printf 'ERROR: manifiesto legacy desactualizado: manifest.sha256 (formato inválido)\n' >&2
    exit 1
  fi
elif [[ "$(basename -- "$SOURCE")" == "install-all.sh" ]]; then
  printf 'ERROR: manifiesto legacy no encontrado: %s\n' "$MANIFEST_FILE" >&2
  exit 1
fi

awk -v mode="$MODE" '
function emit_header() {
  print "HEXTUNNEL_PACKAGE_ROOT=\"${HEXTUNNEL_PACKAGE_ROOT:?HEXTUNNEL_PACKAGE_ROOT no configurado}\""
  print "if [[ -r \"$HEXTUNNEL_PACKAGE_ROOT/config/component-lock.env\" ]]; then"
  print "  source \"$HEXTUNNEL_PACKAGE_ROOT/config/component-lock.env\""
  print "fi"
  print "if [[ -r /etc/hextunnel/hextunnel.env ]]; then"
  print "  source /etc/hextunnel/hextunnel.env"
  print "fi"
  print "\"$HEXTUNNEL_PACKAGE_ROOT/bin/hextunnel-cloudflare-warp\" cleanup"
  print "hextunnel_dns_listen_address() {"
  print "  local address=\"${HEXTUNNEL_DNS_LISTEN_ADDRESS:-}\" token previous=\"\""
  print "  if [[ -z \"$address\" ]]; then"
  print "    for token in $(ip -4 route get 1.1.1.1 2>/dev/null); do"
  print "      if [[ \"$previous\" == src ]]; then address=\"$token\"; break; fi"
  print "      previous=\"$token\""
  print "    done"
  print "  fi"
  print "  [[ \"$address\" =~ ^([0-9]{1,3}\\.){3}[0-9]{1,3}$ ]] || { echo \"ERROR: no se pudo determinar una IPv4 local para UDP 53.\" >&2; exit 1; }"
  print "  [[ \"$address\" != 0.0.0.0 && \"$address\" != 127.* ]] || { echo \"ERROR: la dirección DNS debe pertenecer a una interfaz no loopback.\" >&2; exit 1; }"
  print "  ip -4 addr show | grep -Fq \"inet $address/\" || { echo \"ERROR: la IPv4 DNS $address no está asignada localmente.\" >&2; exit 1; }"
  print "  printf \047%s\047 \"$address\""
  print "}"
  print ": \"${HEXTUNNEL_SLOWDNS_BINARY_URL:?Falta URL bloqueada de SlowDNS}\""
  print ": \"${HEXTUNNEL_SLOWDNS_SHA256:?Falta SHA-256 bloqueado de SlowDNS}\""
  print ": \"${HEXTUNNEL_SINGBOX_BINARY_URL:?Falta URL bloqueada de sing-box}\""
  print ": \"${HEXTUNNEL_SINGBOX_SHA256:?Falta SHA-256 bloqueado de sing-box}\""
  print ": \"${HEXTUNNEL_BADVPN_SOURCE_URL:?Falta URL bloqueada de BadVPN}\""
  print ": \"${HEXTUNNEL_BADVPN_SHA256:?Falta SHA-256 bloqueado de BadVPN}\""
  print ": \"${HEXTUNNEL_UDP_CUSTOM_BINARY_URL:?Falta URL bloqueada de UDP Custom}\""
  print ": \"${HEXTUNNEL_UDP_CUSTOM_SHA256:?Falta SHA-256 bloqueado de UDP Custom}\""
  print ": \"${HEXTUNNEL_ZIVPN_BINARY_URL:?Falta URL bloqueada de ZiVPN}\""
  print ": \"${HEXTUNNEL_ZIVPN_SHA256:?Falta SHA-256 bloqueado de ZiVPN}\""
}
BEGIN {
  license=upgrade=resolved_stop=resolved_disable=resolv_rm=resolv_write=os_gate=0
  webmin=slowdns=singbox=badvpn=udp_binary=udp_config=zivpn=profile=0
  dns_bind=dnsdist_bind=warp=fd3=syslog_guard=0
  skip_webmin=skip_profile=skip_badvpn=skip_warp=0
}
NR == 1 { print; emit_header(); next }

skip_profile {
  if ($0 == "EOF_PROFILE") { skip_profile=0; print "echo \"Se conserva /root/.profile sin modificaciones.\"" }
  next
}
$0 == "cat > /root/.profile <<\047EOF_PROFILE\047" { profile++; skip_profile=1; next }

skip_webmin {
  if ($0 == "systemctl restart webmin || true") {
    skip_webmin=0
    print "echo \"Webmin se instalará mediante el módulo mantenido al finalizar.\""
  }
  next
}
$0 == "wget -q https://github.com/webmin/webmin/releases/download/2.111/webmin_2.111_all.deb" {
  webmin++; skip_webmin=1; next
}

skip_badvpn {
  if ($0 == "chmod +x /usr/bin/badvpn-udpgw") {
    skip_badvpn=0
    print "\"$HEXTUNNEL_PACKAGE_ROOT/bin/hextunnel-install-locked-component\" badvpn"
  }
  next
}
$0 == "# BadVPN Binary (Provides 127.0.0.1:7300 upstream for UDP Custom)" {
  badvpn++; print; skip_badvpn=1; next
}

skip_warp {
  if ($0 == "sleep 2") {
    skip_warp=0
  }
  next
}
$0 ~ /^# === HYSTERIA v1 .*CLOUDFLARE WARP ===$/ {
  warp++
  print "# Cloudflare WARP se instala mediante el componente mantenido y verificado."
  print "\"$HEXTUNNEL_PACKAGE_ROOT/bin/hextunnel-cloudflare-warp\" install || exit $?"
  skip_warp=1
  next
}


$0 ~ /^[[:space:]]*validar_key_hextunnel[[:space:]]*$/ {
  license++
  if (mode == "beta") {
    print "[[ \"${HEXTUNNEL_BETA_MODE:-0}\" == 1 ]] || { echo \"ERROR: beta no autorizada.\" >&2; exit 1; }"
    print "echo \"Modo de prueba autorizado. Iniciando instalación completa saneada...\""
  } else {
    print "[[ \"${HEXTUNNEL_LICENSE_PREVALIDATED:-0}\" == 1 ]] || { echo \"ERROR: licencia no validada.\" >&2; exit 1; }"
    print "echo \"Licencia validada. Iniciando instalación completa saneada...\""
  }
  next
}

$0 == "echo \"  -> Actualizando el sistema (apt upgrade)...\"" {
  print "echo \"  -> Actualizando índices de paquetes...\""; next
}
$0 == "if [ \"$SUPPORT_LEVEL\" = \"unsupported\" ]; then" {
  os_gate++
  print "if [ \"$SUPPORT_LEVEL\" = \"unsupported\" ] && [[ \"${HEXTUNNEL_ALLOW_UNTESTED_PLATFORM:-0}\" = 1 ]]; then echo \"ADVERTENCIA: sistema operativo no probado; se continua porque HEXTUNNEL_ALLOW_UNTESTED_PLATFORM=1.\" >&2; elif [ \"$SUPPORT_LEVEL\" = \"unsupported\" ]; then"
  next
}
$0 == "apt-get update -y && apt-get upgrade -y --with-new-pkgs" {
  upgrade++; print "apt-get update -y"; next
}
$0 == "echo \"  -> Instalando paquetes necesarios (esto tarda unos minutos)...\" >&3" {
  fd3++; print "echo \"  -> Instalando paquetes necesarios (esto tarda unos minutos)...\""; next
}
$0 == "systemctl stop systemd-resolved 2>/dev/null" {
  resolved_stop++; print "echo \"systemd-resolved se conserva activo.\""; next
}
$0 == "systemctl disable systemd-resolved 2>/dev/null" {
  resolved_disable++; print ": # systemd-resolved preservado"; next
}
$0 == "rm -f /etc/resolv.conf" {
  resolv_rm++; print "echo \"/etc/resolv.conf se conserva.\""; next
}
$0 ~ /^printf .nameserver %s/ && $0 ~ /> \/etc\/resolv\.conf$/ {
  resolv_write++; print ": # resolver administrado por el sistema"; next
}
$0 == "MyVPS_Time=\047Africa/Accra\047" {
  print "MyVPS_Time=\"$(timedatectl show -p Timezone --value 2>/dev/null || printf UTC)\""; next
}
$0 == "PermitRootLogin yes" { print "PermitRootLogin prohibit-password"; next }
$0 == "X11Forwarding yes" { print "X11Forwarding no"; next }
$0 == "LogLevel QUIET" { print "LogLevel INFO"; next }
$0 == "chmod 666 /etc/slowdns/server.pub" { print "chmod 644 /etc/slowdns/server.pub"; next }
$0 == "chown root:root /var/log; chmod 755 /var/log; chown syslog:adm /var/log/syslog; chmod 640 /var/log/syslog" {
  syslog_guard++
  print "chown root:root /var/log; chmod 755 /var/log"
  print "if [[ -e /var/log/syslog ]]; then chown syslog:adm /var/log/syslog && chmod 640 /var/log/syslog; fi"
  next
}
$0 ~ /^[[:space:]]*SlowDNS_Listen=\":53\"[[:space:]]*$/ {
  dns_bind++
  print "  SlowDNS_Listen=\"$(hextunnel_dns_listen_address):53\""
  next
}
$0 ~ /^[[:space:]]*setLocal\(\"0\.0\.0\.0:53\"\)[[:space:]]*$/ {
  dnsdist_bind++
  print "setLocal(\"$(hextunnel_dns_listen_address):53\")"
  next
}
$0 ~ /^[[:space:]]*chmod (644|666) \/root\/udp\/config\.json([[:space:]]|$)/ {
  print "chmod 600 /root/udp/config.json"; next
}
$0 ~ /^[[:space:]]*chmod (644|666) \/etc\/zivpn\/config\.json([[:space:]]|$)/ {
  print "chmod 600 /etc/zivpn/config.json"; next
}
$0 == "chmod 644 /etc/hysteria1/config.json" {
  print "chmod 600 /etc/hysteria1/config.json"; next
}
$0 ~ /^chmod 644 \/etc\/xray\/tcp_user\.txt \/etc\/xray\/tls_user\.txt \/etc\/xray\/ws_user\.txt \/etc\/xray\/xhttp_user\.txt \/etc\/xray\/httpupgrade_user\.txt$/ {
  print "chmod 600 /etc/xray/tcp_user.txt /etc/xray/tls_user.txt /etc/xray/ws_user.txt /etc/xray/xhttp_user.txt /etc/xray/httpupgrade_user.txt"; next
}
$0 ~ /echo 1 > \/proc\/sys\/net\/ipv6\/conf\/all\/disable_ipv6/ {
  print "echo \"IPv6 se conserva para evitar cortar sesiones y rutas existentes.\""; next
}
$0 ~ /sysctl -w net\.ipv6\.conf\.all\.disable_ipv6=1/ {
  print ": # IPv6 preservado"; next
}
$0 ~ /echo "nameserver DNS1" > \/etc\/resolv\.conf/ {
  print ": # resolver preservado en el servicio de inicio"; next
}
$0 ~ /chmod 777 \/var\/run\/sslh\/sslh\.pid/ {
  print "install -d -m 755 /var/run/sslh; install -o sslh -g sslh -m 640 /dev/null /var/run/sslh/sslh.pid"; next
}
$0 == "    InstallSlipstream=\"y\"" {
  print "    InstallSlipstream=\"deferred\""
  print "    echo \"SlipStream se instalará mediante el módulo mantenido después del panel.\""
  next
}
$0 ~ /https:\/\/sh\.rustup\.rs[[:space:]]*\|[[:space:]]*sh/ {
  print "        echo \"El instalador Rust heredado está deshabilitado; use el módulo mantenido.\""; next
}
$0 ~ /SLDNS\/main\/slowdns\/sldns-server/ {
  slowdns++; print "\"$HEXTUNNEL_PACKAGE_ROOT/bin/hextunnel-install-locked-component\" slowdns"; next
}
$0 ~ /sing-box_1\.12\.22_linux_amd64\.deb/ {
  singbox++
  print "\"$HEXTUNNEL_PACKAGE_ROOT/bin/hextunnel-install-locked-component\" sing-box"
  next
}
$0 == "dpkg -i /tmp/sing-box.deb" || $0 == "apt-mark hold sing-box" || $0 == "rm -f /tmp/sing-box.deb" { next }
$0 ~ /UDP-Custom\/main\/bin\/udp-custom-linux-amd64/ {
  udp_binary++; print "\"$HEXTUNNEL_PACKAGE_ROOT/bin/hextunnel-install-locked-component\" udp-custom"; next
}
$0 ~ /UDP-Custom\/main\/config\/config.json/ { udp_config++; next }
$0 ~ /udp-zivpn\/releases\/download\/udp-zivpn_1\.4\.9\/udp-zivpn-linux-amd64/ {
  zivpn++; print "\"$HEXTUNNEL_PACKAGE_ROOT/bin/hextunnel-install-locked-component\" zivpn"; next
}

{ print }
END {
  bad=0
  if (license != 1) { print "ERROR: llamada de licencia inesperada: " license > "/dev/stderr"; bad=1 }
  if (upgrade != 1 || resolved_stop != 1 || resolved_disable != 1) { print "ERROR: controles del sistema heredado no identificados" > "/dev/stderr"; bad=1 }
  if (resolv_rm != 1 || resolv_write != 1) { print "ERROR: controles de red heredados no identificados" > "/dev/stderr"; bad=1 }
  if (webmin != 1 || profile != 1 || badvpn != 1) { print "ERROR: bloques heredados esperados no identificados" > "/dev/stderr"; bad=1 }
  if (slowdns != 1 || singbox != 1 || udp_binary != 1 || udp_config != 1 || zivpn != 1) { print "ERROR: descargas heredadas esperadas no identificadas" > "/dev/stderr"; bad=1 }
  if (dns_bind != 1 || dnsdist_bind != 1) { print "ERROR: listeners DNS heredados no identificados" > "/dev/stderr"; bad=1 }
  if (warp != 1 || fd3 != 1 || syslog_guard != 1) { print "ERROR: saneamiento WARP/descriptor/syslog heredado no identificado" > "/dev/stderr"; bad=1 }
  if (os_gate != 1) { print "ERROR: puerta de SO heredada no identificada" > "/dev/stderr"; bad=1 }
  if (bad) exit 42
}
' "$SOURCE" > "$OUTPUT"

chmod 700 "$OUTPUT"
bash -n "$OUTPUT"

if [[ -n "$MENU_SOURCE" ]]; then
# --- Paso del menú (Fase 2) ---
# El menú vive en legacy/menu/menu.sh y las reglas del saneador con
# ancla en él son el rango slipstream (install_slipstream -> llamada a
# hextunnel-slipstream-compat; el 2.º setLocal queda tragado por el
# rango, como antes) y, desde la Fase 4, la expansión de la definición
# compartida XRAY_COUNT_AWK (ver abajo). Verificado empíricamente: con
# el awk actual sobre el menú solo, menu_slip es el ÚNICO contador que
# dispara y las únicas reescrituras son ese rango y la expansión XRAY
# (aparte de la inyección de encabezado, que aquí NO se aplica: el menú
# no es un instalador). El END exige menu_slip == 1 con exit 42: si la
# función cambia de nombre o desaparece, el saneador falla cerrado en
# vez de instalar un menú sin reescribir. Sin inyección de encabezado,
# sin reglas del instalador.
# Fase 4 — XRAY_COUNT_AWK: la definición única vive en
# legacy/lib/xray-count.awk. El menú lleva UNA directiva
# `# XRAY-COUNT-AWK-INJECT: legacy/lib/xray-count.awk` entre los
# marcadores `# XRAY-COUNT-AWK-BEGIN/END`; el awk la sustituye por el
# contenido de ese archivo. La ruta se deriva del menú (su directorio
# ../lib/); si no existe (fixtures mínimos sin el bloque), xray_lib
# queda vacía y el awk solo la necesita si encuentra la directiva:
# un menú con directiva y sin lib falla cerrado (exit 42). Un menú sin
# marcadores (fixture) pasa tal cual, sin exigir nada: el test de
# definición única (tests/unit/test-xray-count-single-definition.sh)
# es el que exige el bloque en el menú real. Los lanzadores
# (hextunnel-beta-install, hextunnel-private-install) instalan el menú
# saneado sobre el archivo del paquete antes de ejecutar el instalador,
# así que el menú instalado lleva la definición expandida.
XRAY_COUNT_LIB=""
_menu_dir="$(dirname -- "$MENU_SOURCE")"
if [[ -r "$_menu_dir/../lib/xray-count.awk" ]]; then
  XRAY_COUNT_LIB="$(cd -- "$_menu_dir/.." && pwd -P)/lib/xray-count.awk"
fi
awk -v xray_lib="$XRAY_COUNT_LIB" '
BEGIN { menu_slip=0; skip_menu_slip=0; xray_begin=0; xray_end=0; xray_expand=0; in_xray=0; xray_bad=0 }
skip_menu_slip {
  if ($0 == "change_status() {") {
    skip_menu_slip=0
    print "install_slipstream() {"
    print "    clear"
    print "    current_ns=$(grep \047ExecStart=\047 /etc/systemd/system/server-sldns.service 2>/dev/null | sed \047s/.*server\\.key \\([^ ]*\\) .*/\\1/\047)"
    print "    read -rp \" Ingresa el dominio para SlipStream: \" SlipstreamDomain"
    print "    if [[ -z \"$SlipstreamDomain\" || \"$SlipstreamDomain\" == \"$current_ns\" ]]; then"
    print "        echo \"Dominio inválido o igual al Nameserver de SlowDNS.\""
    print "        pause_return; return"
    print "    fi"
    print "    if /usr/local/bin/hextunnel-slipstream-compat \"$SlipstreamDomain\" \"$current_ns\"; then"
    print "        echo \"$SlipstreamDomain\" > /etc/deekayvpn/slipstream_domain.txt"
    print "        chmod 600 /etc/deekayvpn/slipstream_domain.txt"
    print "        echo \"SlipStream instalado mediante el módulo mantenido.\""
    print "    else"
    print "        echo \"No se pudo instalar SlipStream. Revisa hextunnel doctor.\""
    print "    fi"
    print "    pause_return"
    print "}"
    print ""
    print $0
  }
  next
}
$0 == "install_slipstream() {" { menu_slip++; skip_menu_slip=1; next }
# Fase 4: expansión XRAY_COUNT_AWK (definición única en
# legacy/lib/xray-count.awk). Los marcadores delimitan el bloque; la
# directiva INJECT se sustituye por el contenido de la lib. Las líneas
# de comentario del menú dentro del bloque pasan tal cual.
$0 == "# XRAY-COUNT-AWK-BEGIN" { xray_begin++; in_xray=1; print; next }
$0 == "# XRAY-COUNT-AWK-END" { xray_end++; in_xray=0; print; next }
$0 == "# XRAY-COUNT-AWK-INJECT: legacy/lib/xray-count.awk" {
  if (!in_xray) { xray_bad=1; print "ERROR: directiva XRAY-COUNT-AWK-INJECT fuera del bloque BEGIN/END" > "/dev/stderr"; next }
  if (xray_lib == "") { print "ERROR: directiva XRAY-COUNT-AWK-INJECT sin lib/xray-count.awk disponible" > "/dev/stderr"; exit 42 }
  xray_expand++
  _n = 0
  while ((getline _xl < xray_lib) > 0) { print _xl; _n++ }
  close(xray_lib)
  if (_n == 0) { print "ERROR: lib/xray-count.awk vacía o ilegible" > "/dev/stderr"; exit 42 }
  next
}
{ print }
END {
  if (menu_slip != 1) { print "ERROR: install_slipstream del menú no identificado" > "/dev/stderr"; exit 42 }
  if (xray_begin || xray_end || xray_expand || xray_bad) {
    if (xray_begin != 1 || xray_end != 1 || xray_expand != 1 || xray_bad) { print "ERROR: bloque XRAY_COUNT_AWK del menú incompleto o duplicado" > "/dev/stderr"; exit 42 }
  }
}
' "$MENU_SOURCE" > "$MENU_OUTPUT"

chmod 644 "$MENU_OUTPUT"
bash -n "$MENU_OUTPUT"
fi

check_forbidden() { # check_forbidden <archivo> <etiqueta>
  local file="$1" label="$2" forbidden
for forbidden in \
  'apt-get upgrade' \
  'systemctl disable systemd-resolved' \
  'systemctl stop systemd-resolved' \
  'rm -f /etc/resolv.conf' \
  'chmod 777' \
  'chmod 666' \
  'ssl=0' \
  'raw.githubusercontent.com/.*/main/' \
  'sh\.rustup\.rs[^|]*\|[[:space:]]*(ba)?sh' \
  'dropbox.com/.*/badvpn' \
  'chmod 644 /root/udp/config.json' \
  'chmod 644 /etc/zivpn/config.json' \
  'chmod 644 /etc/hysteria/config.json' \
  'chmod 644 /etc/hysteria1/config.json' \
  'SlowDNS_Listen=":53"' \
  'setLocal\("0\.0\.0\.0:53"\)' \
  'pkg\.cloudflareclient\.com/pubkey\.gpg' \
  'warp-cli --accept-tos' \
  'chown syslog:adm /var/log/syslog; chmod 640 /var/log/syslog' \
  'chmod 644[^#]*zivpn\.key' \
  'http_access allow all' \
  "_default_obfs='HexTunnel'" \
  "_default_password='HexTunnel'" \
  'chmod 644 /etc/hysteria/users.txt' \
  'chmod 644 /etc/hysteria1/users.txt' \
  'chmod 644 /etc/zivpn/users.txt' \
  '^[[:space:]]*validar_key_hextunnel[[:space:]]*$' \
  'purge remove .* ufw firewalld' \
  'apt-get purge' \
  '>&3'; do
    if grep -En "$forbidden" "$file" >&2; then
      printf 'ERROR: %s conserva un patrón prohibido: %s\n' "$label" "$forbidden" >&2
      exit 1
    fi
  done
}

check_forbidden "$OUTPUT" "el runtime heredado"
if [[ -n "$MENU_SOURCE" ]]; then
  check_forbidden "$MENU_OUTPUT" "el menú heredado"
fi

printf 'Runtime heredado saneado: %s\n' "$OUTPUT"
if [[ -n "$MENU_SOURCE" ]]; then
  printf 'Menú heredado saneado: %s\n' "$MENU_OUTPUT"
fi
