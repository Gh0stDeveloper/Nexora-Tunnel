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

# Registro de anclas del saneador (Fase 6): vive junto a este script
# (scripts/legacy-module-anchors.tsv) y es la fuente única de verdad de
# los conteos esperados por regla del awk. Si falta, fallar cerrado: sin
# registro no hay garantía de conteo.
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
REGISTRY="$SCRIPT_DIR/legacy-module-anchors.tsv"
[[ -r "$REGISTRY" ]] || { printf 'ERROR: registro de anclas del saneador no encontrado: %s\n' "$REGISTRY" >&2; exit 1; }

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
  # Fase 8: verificación del manifiesto fail-closed, sin tuberías en el
  # camino de decisión. El patrón anterior
  # (`manifest_output="$(... sha256sum -c ... || true)"` +
  # `printf '%s\n' "$manifest_output" | grep -q ': FAILED'`) era una
  # carrera fail-open: `grep -q` cierra el tubo al primer acierto y el
  # `printf` builtin de bash (un write() por línea) muere con SIGPIPE
  # (141), que `pipefail` propagaba como "sin FAILED"; además el
  # `|| true` tragaba el rc de `sha256sum` y las líneas con formato
  # inválido se saltaban en silencio (el WARNING real de coreutils es
  # "improperly formatted", no "no properly formatted"). Ahora el rc de
  # `sha256sum` se comprueba directamente y su salida se escanea con
  # construcciones propias de bash (`mapfile` + bucle `for`/`case`),
  # sin ningún pipeline entre la salida y la decisión. La invariante:
  # si el chequeo pasa, cada entrada del manifiesto produjo exactamente
  # una línea de resultado (`OK`).
  if manifest_output="$(cd -- "$SOURCE_DIR" && sha256sum -c -- "$MANIFEST_FILE" 2>&1)"; then
    _manifest_rc=0
  else
    _manifest_rc=$?
  fi
  # Entradas esperadas: líneas del manifiesto que no son comentarios
  # ni vacías. (`mapfile` captura igualmente la última línea aunque el
  # manifiesto no termine en newline.)
  mapfile -t _manifest_entries < "$MANIFEST_FILE"
  _manifest_expected=0
  for _line in "${_manifest_entries[@]}"; do
    case "$_line" in
      ''|'#'*) ;;
      *) _manifest_expected=$((_manifest_expected + 1)) ;;
    esac
  done
  unset _manifest_entries
  # Escaneo línea a línea de la salida de `sha256sum -c`. Coincidencia
  # por SUFIJO de línea (`: FAILED` al final), no por subcadena: un
  # módulo llamado `x: FAILED.sh` que verifica OK no es un falso
  # positivo. El primer FAILED se guarda para el mensaje de error.
  _manifest_ok=0
  _manifest_failed=0
  _manifest_bad_module=''
  _manifest_format_error=0
  mapfile -t _manifest_lines <<< "$manifest_output"
  for _line in "${_manifest_lines[@]}"; do
    case "$_line" in
      *': OK')
        _manifest_ok=$((_manifest_ok + 1))
        ;;
      *': FAILED open or read')
        _manifest_failed=$((_manifest_failed + 1))
        [[ -n "$_manifest_bad_module" ]] || _manifest_bad_module="${_line%': FAILED open or read'}"
        ;;
      *': FAILED')
        _manifest_failed=$((_manifest_failed + 1))
        [[ -n "$_manifest_bad_module" ]] || _manifest_bad_module="${_line%': FAILED'}"
        ;;
      *'improperly formatted'*|*'no properly formatted'*)
        _manifest_format_error=1
        ;;
    esac
  done
  unset _manifest_lines _line
  if [[ -n "$_manifest_bad_module" ]]; then
    printf 'ERROR: manifiesto legacy desactualizado: %s\n' "$_manifest_bad_module" >&2
    exit 1
  fi
  if [[ "$_manifest_format_error" -ne 0 ]]; then
    printf 'ERROR: manifiesto legacy desactualizado: manifest.sha256 (formato inválido)\n' >&2
    exit 1
  fi
  if [[ "$_manifest_rc" -ne 0 ]]; then
    printf 'ERROR: manifiesto legacy no verificado: %s (sha256sum rc=%s)\n' "$MANIFEST_FILE" "$_manifest_rc" >&2
    exit 1
  fi
  if [[ "$_manifest_expected" -eq 0 ]]; then
    printf 'ERROR: manifiesto legacy desactualizado: manifest.sha256 (formato inválido)\n' >&2
    exit 1
  fi
  if [[ "$((_manifest_ok + _manifest_failed))" -ne "$_manifest_expected" ]]; then
    printf 'ERROR: manifiesto legacy desactualizado: manifest.sha256 (%s de %s entradas verificadas)\n' "$((_manifest_ok + _manifest_failed))" "$_manifest_expected" >&2
    exit 1
  fi
  unset manifest_output _manifest_rc _manifest_expected _manifest_ok _manifest_failed _manifest_bad_module _manifest_format_error
elif [[ "$(basename -- "$SOURCE")" == "install-all.sh" ]]; then
  printf 'ERROR: manifiesto legacy no encontrado: %s\n' "$MANIFEST_FILE" >&2
  exit 1
fi

# Cobertura del registro (Fase 6): cuando hay manifiesto junto al SOURCE
# (el caso real), cada módulo de legacy/manifest.sha256 (modules/* +
# menu/*) debe estar en el registro exactamente una vez, y el registro no
# debe listar nada fuera del manifiesto. Es la allowlist a prueba de
# fallos en runtime: un módulo nuevo sin clasificar falla cerrado aunque
# su hash esté actualizado en el manifiesto. Sin manifiesto (fixtures con
# otro nombre), se salta este chequeo, como se salta el chequeo de hash.
if [[ -r "$MANIFEST_FILE" ]]; then
  mapfile -t _manifest_mods < <(awk '$1 !~ /^#/ && ($2 ~ /^modules\// || $2 ~ /^menu\//) {print $2}' "$MANIFEST_FILE" | sort -u)
  mapfile -t _registry_mods < <(awk -F'\t' 'NF >= 1 && $1 !~ /^#/ {print $1}' "$REGISTRY" | sort)
  # Fase 7: pertenencia por arrays asociativos, SIN tuberías. El patrón
  # anterior (`printf '%s\n' "${lista[@]}" | grep -Fxq` bajo `pipefail`)
  # era una carrera: grep -q cierra el tubo al primer acierto y el
  # printf (builtin: un write() por elemento) muere con SIGPIPE (141),
  # que pipefail propagaba como "no encontrado" -> exit 42 espurio.
  # La semántica es idéntica a grep -Fx (coincidencia exacta de línea
  # completa, sin regex ni globos): un módulo sin clasificar sigue
  # fallando cerrado con exit 42, igual que un duplicado o uno fuera
  # del manifiesto.
  declare -A _registry_set=() _manifest_set=()
  for _mod in "${_registry_mods[@]}"; do
    if [[ -n "${_registry_set[$_mod]+x}" ]]; then
      printf 'ERROR: módulo duplicado en el registro de anclas: %s\n' "$_mod" >&2
      exit 42
    fi
    _registry_set["$_mod"]=1
  done
  for _mod in "${_manifest_mods[@]}"; do
    if [[ -z "${_registry_set[$_mod]+x}" ]]; then
      printf 'ERROR: módulo del manifiesto sin clasificar en el registro de anclas: %s\n' "$_mod" >&2
      exit 42
    fi
    _manifest_set["$_mod"]=1
  done
  for _mod in "${_registry_mods[@]}"; do
    if [[ -z "${_manifest_set[$_mod]+x}" ]]; then
      printf 'ERROR: módulo del registro fuera del manifiesto: %s\n' "$_mod" >&2
      exit 42
    fi
  done
  unset _manifest_mods _registry_mods _registry_set _manifest_set _mod
fi

awk -v mode="$MODE" -v registry="$REGISTRY" '
function emit_header() {
  print "NEXORA_TUNNEL_PACKAGE_ROOT=\"${NEXORA_TUNNEL_PACKAGE_ROOT:?NEXORA_TUNNEL_PACKAGE_ROOT no configurado}\""
  print "if [[ -r \"$NEXORA_TUNNEL_PACKAGE_ROOT/config/component-lock.env\" ]]; then"
  print "  source \"$NEXORA_TUNNEL_PACKAGE_ROOT/config/component-lock.env\""
  print "fi"
  print "if [[ -r /etc/nexora-tunnel/nexora-tunnel.env ]]; then"
  print "  source /etc/nexora-tunnel/nexora-tunnel.env"
  print "fi"
  print "\"$NEXORA_TUNNEL_PACKAGE_ROOT/bin/nexora-tunnel-cloudflare-warp\" cleanup"
  print "nexora_tunnel_dns_listen_address() {"
  print "  local address=\"${NEXORA_TUNNEL_DNS_LISTEN_ADDRESS:-}\" token previous=\"\""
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
  print ": \"${NEXORA_TUNNEL_SLOWDNS_BINARY_URL:?Falta URL bloqueada de SlowDNS}\""
  print ": \"${NEXORA_TUNNEL_SLOWDNS_SHA256:?Falta SHA-256 bloqueado de SlowDNS}\""
  print ": \"${NEXORA_TUNNEL_SINGBOX_BINARY_URL:?Falta URL bloqueada de sing-box}\""
  print ": \"${NEXORA_TUNNEL_SINGBOX_SHA256:?Falta SHA-256 bloqueado de sing-box}\""
  print ": \"${NEXORA_TUNNEL_BADVPN_SOURCE_URL:?Falta URL bloqueada de BadVPN}\""
  print ": \"${NEXORA_TUNNEL_BADVPN_SHA256:?Falta SHA-256 bloqueado de BadVPN}\""
  print ": \"${NEXORA_TUNNEL_UDP_CUSTOM_BINARY_URL:?Falta URL bloqueada de UDP Custom}\""
  print ": \"${NEXORA_TUNNEL_UDP_CUSTOM_SHA256:?Falta SHA-256 bloqueado de UDP Custom}\""
  print ": \"${NEXORA_TUNNEL_ZIVPN_BINARY_URL:?Falta URL bloqueada de ZiVPN}\""
  print ": \"${NEXORA_TUNNEL_ZIVPN_SHA256:?Falta SHA-256 bloqueado de ZiVPN}\""
}
BEGIN {
  skip_webmin=skip_profile=skip_badvpn=skip_warp=0
  # Reglas contadas (Fase 6): el registro scripts/legacy-module-anchors.tsv
  # es la fuente única de verdad de los conteos esperados. Formato TSV:
  # módulo | anclas-contadas (nombre:cuenta, ...) | reescrituras. Solo las
  # filas modules/* pertenecen a este awk; las filas menu/* las cubre el
  # awk del menú (menu_slip==1, sin cambios). Cada ancla contada vive en
  # exactamente un módulo: una regla duplicada en el registro es un
  # error (exit 1). La columna 3 (reescrituras no contadas) también se
  # parsea y se exige como CONTEO GLOBAL: cada módulo que lista el
  # nombre aporta 1 al esperado (ipv6-echo vive en 2 módulos ->
  # esperado 2); no necesita atribución por módulo porque el END
  # verifica actual == esperado sobre el ensamblado. Un nombre en
  # ambas columnas, o repetido dentro de la misma fila, es un error
  # de registro (exit 1). Sin registro legible o sin reglas, fallar
  # cerrado: un END sobre cero reglas pasaría en silencio (fail-open).
  nrules = 0
  _rc = (getline _line < registry)
  if (_rc < 0) {
    print "ERROR: no se puede leer el registro de anclas del saneador: " registry > "/dev/stderr"
    _begin_failed = 1
    exit 1
  }
  while (_rc > 0) {
    if (_line != "" && substr(_line, 1, 1) != "#") {
      _nf = split(_line, _f, "\t")
      if (_nf != 3) {
        print "ERROR: fila inválida en el registro de anclas: " _line > "/dev/stderr"
        _begin_failed = 1
        exit 1
      }
      if (substr(_f[1], 1, 8) == "modules/") {
        if (_f[2] != "-") {
          _n = split(_f[2], _items, ",")
          for (_i = 1; _i <= _n; _i++) {
            split(_items[_i], _kv, ":")
            if (_kv[1] in expected) {
              print "ERROR: regla duplicada en el registro de anclas: " _kv[1] > "/dev/stderr"
              _begin_failed = 1
              exit 1
            }
            expected[_kv[1]] = _kv[2] + 0
            counted[_kv[1]] = 1
            rule_modules[_kv[1]] = _f[1]
            rules[++nrules] = _kv[1]
          }
        }
        # Columna 3 (Fase 6, completado): reescrituras antes no contadas.
        # Cada módulo que lista el nombre aporta 1 al esperado global;
        # rule_modules acumula los módulos (lista separada por comas)
        # para el mensaje del END. La regla entra en rules[] solo la
        # primera vez que se ve (ipv6-echo se lista en 2 módulos pero
        # se verifica una sola vez, con esperado 2).
        if (_f[3] != "-") {
          _n = split(_f[3], _items, ",")
          _rowid++
          for (_i = 1; _i <= _n; _i++) {
            _name = _items[_i]
            if (_name in counted) {
              print "ERROR: regla en ambas columnas del registro de anclas: " _name > "/dev/stderr"
              _begin_failed = 1
              exit 1
            }
            if (_rowseen[_name] == _rowid) {
              print "ERROR: regla duplicada en reescrituras del registro de anclas: " _name > "/dev/stderr"
              _begin_failed = 1
              exit 1
            }
            _rowseen[_name] = _rowid
            if (_name in expected) {
              expected[_name]++
              rule_modules[_name] = rule_modules[_name] "," _f[1]
            } else {
              expected[_name] = 1
              rule_modules[_name] = _f[1]
              rules[++nrules] = _name
            }
          }
        }
      }
    }
    _rc = (getline _line < registry)
  }
  close(registry)
  if (nrules == 0) {
    print "ERROR: registro de anclas del saneador vacío o sin filas modules/: " registry > "/dev/stderr"
    _begin_failed = 1
    exit 1
  }
  # Regla muerta conservada como defensa (Fase 6): chmod-xray-users no
  # tiene patrón prohibido que cubra su reaparición (ninguno menciona
  # /etc/xray/*_user.txt), así que su contador se exige == 0: si el
  # ancla reaparece, la reescritura se hace pero el END falla (exit 42).
  # No vive en el registro (no tiene módulo); el test de anclas sigue
  # afirmando que no aparece en ningún módulo.
  expected["chmod-xray-users"] = 0
  rule_modules["chmod-xray-users"] = "(regla muerta conservada como defensa; sin módulo)"
  rules[++nrules] = "chmod-xray-users"
  dead["chmod-xray-users"] = 1
}
NR == 1 { print; emit_header(); next }

skip_profile {
  if ($0 == "EOF_PROFILE") { skip_profile=0; print "echo \"Se conserva /root/.profile sin modificaciones.\"" }
  next
}
$0 == "cat > /root/.profile <<\047EOF_PROFILE\047" { seen["profile"]++; skip_profile=1; next }

skip_webmin {
  if ($0 == "systemctl restart webmin || true") {
    skip_webmin=0
    print "echo \"Webmin se instalará mediante el módulo mantenido al finalizar.\""
  }
  next
}
$0 == "wget -q https://github.com/webmin/webmin/releases/download/2.111/webmin_2.111_all.deb" {
  seen["webmin"]++; skip_webmin=1; next
}

skip_badvpn {
  if ($0 == "chmod +x /usr/bin/badvpn-udpgw") {
    skip_badvpn=0
    print "\"$NEXORA_TUNNEL_PACKAGE_ROOT/bin/nexora-tunnel-install-locked-component\" badvpn"
  }
  next
}
$0 == "# BadVPN Binary (Provides 127.0.0.1:7300 upstream for UDP Custom)" {
  seen["badvpn"]++; print; skip_badvpn=1; next
}

skip_warp {
  if ($0 == "sleep 2") {
    skip_warp=0
  }
  next
}
$0 ~ /^# === HYSTERIA v1 .*CLOUDFLARE WARP ===$/ {
  seen["warp"]++
  print "# Cloudflare WARP se instala mediante el componente mantenido y verificado."
  print "\"$NEXORA_TUNNEL_PACKAGE_ROOT/bin/nexora-tunnel-cloudflare-warp\" install || exit $?"
  skip_warp=1
  next
}


$0 ~ /^[[:space:]]*validar_key_nexora_tunnel[[:space:]]*$/ {
  seen["license"]++
  if (mode == "beta") {
    print "[[ \"${NEXORA_TUNNEL_BETA_MODE:-0}\" == 1 ]] || { echo \"ERROR: beta no autorizada.\" >&2; exit 1; }"
    print "echo \"Modo de prueba autorizado. Iniciando instalación completa saneada...\""
  } else {
    print "[[ \"${NEXORA_TUNNEL_LICENSE_PREVALIDATED:-0}\" == 1 ]] || { echo \"ERROR: licencia no validada.\" >&2; exit 1; }"
    print "echo \"Licencia validada. Iniciando instalación completa saneada...\""
  }
  next
}

$0 == "echo \"  -> Actualizando el sistema (apt upgrade)...\"" {
  seen["apt-upgrade-echo"]++
  print "echo \"  -> Actualizando índices de paquetes...\""; next
}
$0 == "if [ \"$SUPPORT_LEVEL\" = \"unsupported\" ]; then" {
  seen["os_gate"]++
  print "if [ \"$SUPPORT_LEVEL\" = \"unsupported\" ] && [[ \"${NEXORA_TUNNEL_ALLOW_UNTESTED_PLATFORM:-0}\" = 1 ]]; then echo \"ADVERTENCIA: sistema operativo no probado; se continua porque NEXORA_TUNNEL_ALLOW_UNTESTED_PLATFORM=1.\" >&2; elif [ \"$SUPPORT_LEVEL\" = \"unsupported\" ]; then"
  next
}
$0 == "apt-get update -y && apt-get upgrade -y --with-new-pkgs" {
  seen["upgrade"]++; print "apt-get update -y"; next
}
$0 == "echo \"  -> Instalando paquetes necesarios (esto tarda unos minutos)...\" >&3" {
  seen["fd3"]++; print "echo \"  -> Instalando paquetes necesarios (esto tarda unos minutos)...\""; next
}
$0 == "systemctl stop systemd-resolved 2>/dev/null" {
  seen["resolved_stop"]++; print "echo \"systemd-resolved se conserva activo.\""; next
}
$0 == "systemctl disable systemd-resolved 2>/dev/null" {
  seen["resolved_disable"]++; print ": # systemd-resolved preservado"; next
}
$0 == "rm -f /etc/resolv.conf" {
  seen["resolv_rm"]++; print "echo \"/etc/resolv.conf se conserva.\""; next
}
$0 ~ /^printf .nameserver %s/ && $0 ~ /> \/etc\/resolv\.conf$/ {
  seen["resolv_write"]++; print ": # resolver administrado por el sistema"; next
}
$0 == "MyVPS_Time=\047Africa/Accra\047" {
  seen["myvps-time"]++
  print "MyVPS_Time=\"$(timedatectl show -p Timezone --value 2>/dev/null || printf UTC)\""; next
}
$0 == "PermitRootLogin yes" { seen["permit-root"]++; print "PermitRootLogin prohibit-password"; next }
$0 == "X11Forwarding yes" { seen["x11"]++; print "X11Forwarding no"; next }
$0 == "LogLevel QUIET" { seen["loglevel"]++; print "LogLevel INFO"; next }
# Fase 6: regla muerta slowdns-chmod666 RETIRADA. El ancla
# `chmod 666 /etc/slowdns/server.pub` no existe en ningún módulo (el
# módulo ya fija 644); si reaparece, el escaneo de prohibidos la caza
# (patrón `chmod 666`).
$0 == "chown root:root /var/log; chmod 755 /var/log; chown syslog:adm /var/log/syslog; chmod 640 /var/log/syslog" {
  seen["syslog_guard"]++
  print "chown root:root /var/log; chmod 755 /var/log"
  print "if [[ -e /var/log/syslog ]]; then chown syslog:adm /var/log/syslog && chmod 640 /var/log/syslog; fi"
  next
}
$0 ~ /^[[:space:]]*SlowDNS_Listen=\":53\"[[:space:]]*$/ {
  seen["dns_bind"]++
  print "  SlowDNS_Listen=\"$(nexora_tunnel_dns_listen_address):53\""
  next
}
$0 ~ /^[[:space:]]*setLocal\(\"0\.0\.0\.0:53\"\)[[:space:]]*$/ {
  seen["dnsdist_bind"]++
  print "setLocal(\"$(nexora_tunnel_dns_listen_address):53\")"
  next
}
$0 ~ /^[[:space:]]*chmod (644|666) \/root\/udp\/config\.json([[:space:]]|$)/ {
  seen["chmod-udp-config"]++
  print "chmod 600 /root/udp/config.json"; next
}
$0 ~ /^[[:space:]]*chmod (644|666) \/etc\/zivpn\/config\.json([[:space:]]|$)/ {
  seen["chmod-zivpn-config"]++
  print "chmod 600 /etc/zivpn/config.json"; next
}
# Fase 6: regla muerta chmod-hyst1-config RETIRADA. El ancla
# `chmod 644 /etc/hysteria1/config.json` no existe en ningún módulo (el
# módulo ya es 600); si reaparece, el escaneo de prohibidos la caza
# (patrón `chmod 644 /etc/hysteria1/config.json`).
# Regla muerta CONSERVADA como defensa (Fase 6): chmod-xray-users no
# tiene patrón prohibido que cubra su reaparición (ninguno menciona
# /etc/xray/*_user.txt), así que el contador se exige == 0 en el END:
# si el ancla reaparece, la reescritura se hace pero el saneador falla
# con exit 42. Ver BEGIN (expected["chmod-xray-users"] = 0).
$0 ~ /^chmod 644 \/etc\/xray\/tcp_user\.txt \/etc\/xray\/tls_user\.txt \/etc\/xray\/ws_user\.txt \/etc\/xray\/xhttp_user\.txt \/etc\/xray\/httpupgrade_user\.txt$/ {
  seen["chmod-xray-users"]++
  print "chmod 600 /etc/xray/tcp_user.txt /etc/xray/tls_user.txt /etc/xray/ws_user.txt /etc/xray/xhttp_user.txt /etc/xray/httpupgrade_user.txt"; next
}
$0 ~ /echo 1 > \/proc\/sys\/net\/ipv6\/conf\/all\/disable_ipv6/ {
  seen["ipv6-echo"]++
  print "echo \"IPv6 se conserva para evitar cortar sesiones y rutas existentes.\""; next
}
$0 ~ /sysctl -w net\.ipv6\.conf\.all\.disable_ipv6=1/ {
  seen["ipv6-sysctl"]++
  print ": # IPv6 preservado"; next
}
$0 ~ /echo "nameserver DNS1" > \/etc\/resolv\.conf/ {
  seen["nameserver-dns1"]++
  print ": # resolver preservado en el servicio de inicio"; next
}
# Fase 6: regla muerta sslh-pid RETIRADA. El ancla
# `chmod 777 /var/run/sslh/sslh.pid` no existe en ningún módulo (la
# corrección ya vive en el origen); si reaparece, el escaneo de
# prohibidos la caza (patrón `chmod 777`).
$0 == "    InstallSlipstream=\"y\"" {
  seen["slipstream-y"]++
  print "    InstallSlipstream=\"deferred\""
  print "    echo \"SlipStream se instalará mediante el módulo mantenido después del panel.\""
  next
}
# Fase 6: regla muerta rustup RETIRADA. No hay instalador Rust en el
# head (solo 2 menciones inocuas de `rustup` en comentarios/mensajes);
# si reaparece una descarga por pipe, el escaneo de prohibidos la caza
# (patrón `sh.rustup.rs ... | sh`).
$0 ~ /SLDNS\/main\/slowdns\/sldns-server/ {
  seen["slowdns"]++; print "\"$NEXORA_TUNNEL_PACKAGE_ROOT/bin/nexora-tunnel-install-locked-component\" slowdns"; next
}
$0 ~ /sing-box_1\.12\.22_linux_amd64\.deb/ {
  seen["singbox"]++
  print "\"$NEXORA_TUNNEL_PACKAGE_ROOT/bin/nexora-tunnel-install-locked-component\" sing-box"
  next
}
# Fase 6: la regla dpkg de sing-box, antes una condición compuesta de 3
# líneas, se divide en 3 contadores (dpkg-singbox, hold-singbox,
# rm-singbox-deb, esperado 1 cada uno), como los nombra el registro.
$0 == "dpkg -i /tmp/sing-box.deb" { seen["dpkg-singbox"]++; next }
$0 == "apt-mark hold sing-box" { seen["hold-singbox"]++; next }
$0 == "rm -f /tmp/sing-box.deb" { seen["rm-singbox-deb"]++; next }
$0 ~ /UDP-Custom\/main\/bin\/udp-custom-linux-amd64/ {
  seen["udp_binary"]++; print "\"$NEXORA_TUNNEL_PACKAGE_ROOT/bin/nexora-tunnel-install-locked-component\" udp-custom"; next
}
$0 ~ /UDP-Custom\/main\/config\/config.json/ { seen["udp_config"]++; next }
$0 ~ /udp-zivpn\/releases\/download\/udp-zivpn_1\.4\.9\/udp-zivpn-linux-amd64/ {
  seen["zivpn"]++; print "\"$NEXORA_TUNNEL_PACKAGE_ROOT/bin/nexora-tunnel-install-locked-component\" zivpn"; next
}

{ print }
END {
  # BEGIN fallido: salir 1 sin verificar. gawk ejecuta el END tras un
  # exit en BEGIN; sin este guarda, el exit 42 de abajo taparía el 1
  # del error de registro y escupiría errores de conteo espurios.
  if (_begin_failed) exit 1
  # Fase 6: verificación única basada en el registro. Cada regla contada
  # debe verse exactamente las veces que el registro declara (suma de
  # sus `nombre:cuenta` por módulo); una regla muerta conservada como
  # defensa (chmod-xray-users, esperado 0) falla con un mensaje que dice
  # que revivió y que hay que actualizar el registro. Los mensajes
  # nombran la regla y su módulo declarado. Exit 42 = contadores.
  bad = 0
  for (_i = 1; _i <= nrules; _i++) {
    _rule = rules[_i]
    _got = seen[_rule] + 0
    if (_got != expected[_rule]) {
      if (_rule in dead) {
        print "ERROR: regla muerta " _rule " revivida: esperadas " expected[_rule] ", vistas " _got " (actualiza el registro scripts/legacy-module-anchors.tsv)" > "/dev/stderr"
      } else {
        print "ERROR: regla " _rule " (módulo " rule_modules[_rule] "): esperadas " expected[_rule] ", vistas " _got > "/dev/stderr"
      }
      bad = 1
    }
  }
  if (bad) exit 42
}
' "$SOURCE" > "$OUTPUT"

chmod 700 "$OUTPUT"
bash -n "$OUTPUT"

if [[ -n "$MENU_SOURCE" ]]; then
# --- Paso del menú (Fase 2) ---
# El menú vive en legacy/menu/menu.sh y las reglas del saneador con
# ancla en él son el rango slipstream (install_slipstream -> llamada a
# nexora-tunnel-slipstream-compat; el 2.º setLocal queda tragado por el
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
# (nexora-tunnel-beta-install, nexora-tunnel-private-install) instalan el menú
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
    print "    if /usr/local/bin/nexora-tunnel-slipstream-compat \"$SlipstreamDomain\" \"$current_ns\"; then"
    print "        echo \"$SlipstreamDomain\" > /etc/nexora-tunnel/deekayvpn/slipstream_domain.txt"
    print "        chmod 600 /etc/nexora-tunnel/deekayvpn/slipstream_domain.txt"
    print "        echo \"SlipStream instalado mediante el módulo mantenido.\""
    print "    else"
    print "        echo \"No se pudo instalar SlipStream. Revisa nexora-tunnel doctor.\""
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
  "_default_obfs='NexoraTunnel'" \
  "_default_password='NexoraTunnel'" \
  'chmod 644 /etc/hysteria/users.txt' \
  'chmod 644 /etc/hysteria1/users.txt' \
  'chmod 644 /etc/zivpn/users.txt' \
  '^[[:space:]]*validar_key_nexora_tunnel[[:space:]]*$' \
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
