#!/usr/bin/env bash
# lib/versions.sh — registro y detección de versiones instaladas por componente.
#
# Fase 1 del plan del actualizador (PLAN.md §3.2):
#   - config/versions.env es la única fuente de verdad de los pins.
#   - /etc/nexora-tunnel/versions/<componente> es el registro en la caja
#     (un archivo por componente: version=, sha256=, installed_at=,
#     source=). Vive bajo /etc/nexora-tunnel porque nexora-tunnel-backup SÍ lo
#     cubre; /var/lib/nexora-tunnel NO.
#   - installed_version detecta la versión viva por componente (flag de
#     versión donde existe, SHA-256 del binario donde no).
#
# Desviaciones respecto a la tabla del plan §3.2 (documentadas también en
# MANIFEST.md de la entrega):
#   - slowdns: el plan dice SHA-256 de /etc/slowdns/sldns-server, pero ese
#     directorio guarda las claves; el binario vive en
#     /usr/local/bin/sldns-server (modules/slowdns.sh:30). Se comprueba
#     esa ruta primero y /etc/slowdns/sldns-server como respaldo.
#   - badvpn: el binario instalado se COMPILA desde el fuente, así que su
#     SHA-256 nunca coincide con el tag ni con el tarball del manifiesto.
#     Por eso installed_version prefiere el registro (version=tag) y solo
#     usa el SHA del binario cuando no hay registro.
#   - zivpn: flag de versión, luego registro, luego SHA del binario.
#   - slowdns / udp-custom: SHA del binario primero (el artefacto del
#     manifiesto ES el binario, así que la comparación del check usa el
#     SHA del artefacto); registro como respaldo si falta el binario.
#   - legacy-runtime (Fase 5 del split): su versión es el SHA-256 del
#     install-all.sh saneado en modo licensed
#     (config/versions.env: LEGACY_RUNTIME_SHA256). installed_version
#     es registry-first (como menu/ssh/webmin); sin registro, el SHA
#     del menú generado. Ese SHA nunca iguala a la versión del
#     manifiesto (SHA del instalador), así que sin registro el check
#     dice "actualizar" y el primer apply escribe el registro, con el
#     que ya converge. El pin es ciego a cambios solo del menú (el
#     instalador saneado no incrusta su contenido).
#   - ssh / webmin (corrección Fase 3, hallazgo Fase 2/Worker B): el
#     manifiesto fija ssh = FRAMEWORK_VERSION (sin pin; ssh va por apt)
#     y webmin = pin 2.111; la detección dpkg nunca iguala esos valores
#     (p. ej. openssh-server 1:9.2p1-2+deb12u4), así que ssh saldría
#     SIEMPRE "actualizar". installed_version prefiere el registro y
#     solo cae a dpkg/sshd -V cuando no hay registro; el registro lo
#     escriben el instalador y el actualizador con la versión del
#     manifiesto. Limitación documentada de la v1: si alguien actualiza
#     webmin (u openssh) por apt fuera del actualizador, el registro
#     sigue mandando y el check lo verá "al día".
#
# Overrides para tests (nunca en producción):
#   NEXORA_TUNNEL_VERSIONS_DIR   directorio del registro (defecto:
#                            /etc/nexora-tunnel/versions).
#   NEXORA_TUNNEL_VERSIONS_ENV_FILE  ruta de versions.env.
#   NEXORA_TUNNEL_SLIPSTREAM_REPO    repo git de SlipStream (defecto:
#                            /opt/slipstream-rust).
#   NEXORA_TUNNEL_MENU_FILE      ruta de /usr/local/bin/menu.
[[ -n "${NEXORA_TUNNEL_VERSIONS_LOADED:-}" ]] && return 0
NEXORA_TUNNEL_VERSIONS_LOADED=1

NEXORA_TUNNEL_VERSIONS_SCRIPT_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"

# Componentes del actualizador, en el orden de la tabla comparativa.
NEXORA_TUNNEL_UPDATE_COMPONENTS=(framework installer xray hysteria2 sing-box zivpn slowdns udp-custom badvpn slipstream webmin ssh menu legacy-runtime)

versions_warn() {
  if declare -F log_warn >/dev/null 2>&1; then
    log_warn "$@"
  else
    printf 'WARN: %s\n' "$*" >&2
  fi
}

versions_dry() {
  if declare -F log_dry >/dev/null 2>&1; then
    log_dry "$@"
  else
    printf 'DRY-RUN: %s\n' "$*" >&2
  fi
}

# Directorio del registro, resuelto en cada llamada para que un
# NEXORA_TUNNEL_ETC / NEXORA_TUNNEL_VERSIONS_DIR exportado después de cargar este
# archivo siga teniendo efecto.
versions_dir() {
  printf '%s' "${NEXORA_TUNNEL_VERSIONS_DIR:-${NEXORA_TUNNEL_ETC:-/etc/nexora-tunnel}/versions}"
}

versions_env_file() {
  printf '%s' "${NEXORA_TUNNEL_VERSIONS_ENV_FILE:-${NEXORA_TUNNEL_ROOT:-$NEXORA_TUNNEL_VERSIONS_SCRIPT_ROOT}/config/versions.env}"
}

versions_registry_file() {
  local component="$1"
  [[ "$component" =~ ^[a-z0-9][a-z0-9_-]*$ ]] || return 1
  printf '%s/%s' "$(versions_dir)" "$component"
}

# load_versions_env: lee config/versions.env (una sola vez por proceso).
# Devuelve 1 si el archivo no es legible; no muere, para que la detección
# de versiones instaladas siga funcionando sin el archivo de pins.
load_versions_env() {
  [[ -n "${NEXORA_TUNNEL_VERSIONS_ENV_LOADED:-}" ]] && return 0
  local file
  file="$(versions_env_file)"
  [[ -r "$file" ]] || { versions_warn "No se encontró el archivo de versiones: $file"; return 1; }
  # shellcheck disable=SC1090
  source "$file"
  NEXORA_TUNNEL_VERSIONS_ENV_LOADED=1
  return 0
}

# versions_env_value <KEY>: imprime el valor del pin; 1 si no existe.
versions_env_value() {
  local key="$1" value=""
  [[ "$key" =~ ^[A-Z][A-Z0-9_]*$ ]] || return 1
  load_versions_env || return 1
  # La expansión indirecta con :- es segura con `set -u`.
  value="${!key:-}"
  [[ -n "$value" ]] || return 1
  printf '%s' "$value"
}

# versions_env_key_for_component <componente>: clave de versions.env, o
# vacío si el componente no tiene pin (ssh: apt; menu/framework/installer
# comparten FRAMEWORK_VERSION).
versions_env_key_for_component() {
  case "$1" in
    framework|installer|menu) printf 'FRAMEWORK_VERSION' ;;
    legacy-runtime) printf 'LEGACY_RUNTIME_SHA256' ;;
    xray) printf 'XRAY_VERSION' ;;
    hysteria2) printf 'HYSTERIA2_VERSION' ;;
    sing-box) printf 'SINGBOX_VERSION' ;;
    zivpn) printf 'ZIVPN_VERSION' ;;
    slowdns) printf 'SLOWDNS_REF' ;;
    udp-custom) printf 'UDPCUSTOM_REF' ;;
    badvpn) printf 'BADVPN_TAG' ;;
    slipstream) printf 'SLIPSTREAM_REF' ;;
    webmin) printf 'WEBMIN_VERSION' ;;
    ssh) printf '' ;;
    *) printf '' ;;
  esac
}

# versions_component_for_module <módulo>: el módulo hysteria es el
# componente sing-box; legacy-all instala el menú (versión del framework).
versions_component_for_module() {
  case "$1" in
    hysteria) printf 'sing-box' ;;
    tuic) printf 'sing-box' ;;
    legacy-all) printf 'menu' ;;
    *) printf '%s' "$1" ;;
  esac
}

# versions_registry_value <componente> <clave>: lee una clave del registro
# (version, sha256, installed_at, source); 1 si no hay registro o clave.
versions_registry_value() {
  local component="$1" key="$2" file line
  file="$(versions_registry_file "$component")" || return 1
  [[ -f "$file" ]] || return 1
  line="$(grep -E "^${key}=" -- "$file" 2>/dev/null | tail -n1)" || return 1
  [[ -n "$line" ]] || return 1
  printf '%s' "${line#*=}"
}

# record_installed_version <componente> <versión> [sha256] [source]:
# escribe el registro de forma atómica (tmp + mv), modo 600, directorio
# modo 700. En dry-run no escribe nada. Devuelve 1 si faltan datos.
record_installed_version() {
  local component="$1" version="$2" sha256="${3:-}" source="${4:-install}"
  local dir file tmp
  if [[ -z "$component" || -z "$version" ]]; then
    versions_warn "record_installed_version exige componente y versión."
    return 1
  fi
  [[ "$component" =~ ^[a-z0-9][a-z0-9_-]*$ ]] \
    || { versions_warn "Nombre de componente inválido: $component"; return 1; }
  if [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]]; then
    versions_dry "registrar versión $component=$version"
    return 0
  fi
  dir="$(versions_dir)"
  install -d -m 700 "$dir" || return 1
  file="$dir/$component"
  tmp="$(mktemp "$dir/.${component}.tmp.XXXXXX")" || return 1
  printf 'version=%s\nsha256=%s\ninstalled_at=%s\nsource=%s\n' \
    "$version" "$sha256" "$(date -Is)" "$source" > "$tmp"
  chmod 600 "$tmp"
  mv -f "$tmp" "$file"
}

# --- Detección de la versión instalada (plan §3.2) -----------------------

# Primer token X.Y.Z del texto (sin la "v"; el llamador la añade si toca).
versions_first_version_token() {
  grep -Eo '[0-9]+\.[0-9]+\.[0-9]+' <<< "$1" | head -n1
}

# Primer ejecutable entre la búsqueda en PATH y las rutas absolutas dadas.
versions_find_binary() {
  local name="$1" candidate
  shift
  candidate="$(command -v "$name" 2>/dev/null || true)"
  if [[ -n "$candidate" && -x "$candidate" ]]; then
    printf '%s' "$candidate"
    return 0
  fi
  for candidate in "$@"; do
    if [[ -x "$candidate" ]]; then
      printf '%s' "$candidate"
      return 0
    fi
  done
  return 1
}

# SHA-256 en minúsculas del binario del componente, o vacío.
versions_installed_binary_sha() {
  local binary=""
  case "$1" in
    zivpn) binary="$(versions_find_binary zivpn /usr/local/bin/zivpn || true)" ;;
    slowdns) binary="$(versions_find_binary sldns-server /usr/local/bin/sldns-server /etc/slowdns/sldns-server || true)" ;;
    udp-custom) binary="$(versions_find_binary udp-custom /usr/local/bin/udp-custom /root/udp/udp-custom || true)" ;;
    badvpn) binary="$(versions_find_binary nexora-tunnel-badvpn-udpgw /usr/local/libexec/nexora-tunnel-badvpn-udpgw /usr/bin/badvpn-udpgw || true)" ;;
    *) return 0 ;;
  esac
  [[ -n "$binary" && -f "$binary" ]] || return 0
  sha256sum "$binary" 2>/dev/null | awk '{print tolower($1)}'
}

# Versión que imprime el binario con "<bin> version" (xray, hysteria2,
# sing-box): devuelve "v<token>" o "<token>" según $2 ("v" o "").
versions_flag_version() {
  local binary="$1" prefix="$2" output token
  [[ -n "$binary" && -x "$binary" ]] || return 0
  output="$("$binary" version 2>&1 || true)"
  # El grep no casa nada cuando no hay versión: el `|| true` evita que
  # `set -e` del llamador aborte (el "sin token" ya es el resultado).
  token="$(versions_first_version_token "$output" || true)"
  [[ -n "$token" ]] || return 0
  printf '%s%s' "$prefix" "$token"
}

versions_detect_framework() {
  local file="${NEXORA_TUNNEL_INSTALL_DIR:-/opt/nexora-tunnel}/VERSION"
  [[ -s "$file" ]] || return 0
  tr -d '\r\n' < "$file"
}

versions_detect_xray() {
  local binary
  binary="$(versions_find_binary xray /usr/local/bin/xray || true)"
  versions_flag_version "$binary" "v"
}

versions_detect_hysteria2() {
  local binary
  binary="$(versions_find_binary hysteria2 /usr/local/bin/hysteria2 || true)"
  versions_flag_version "$binary" "v"
}

versions_detect_singbox() {
  local binary version
  binary="$(versions_find_binary sing-box /usr/local/bin/sing-box-nexora-tunnel || true)"
  version="$(versions_flag_version "$binary" "")"
  [[ -n "$version" ]] && { printf '%s' "$version"; return 0; }
  # Respaldo del plan: el paquete deb, si es que se instaló con dpkg.
  if command -v dpkg-query >/dev/null 2>&1; then
    version="$(dpkg-query -W -f='${Version}' sing-box 2>/dev/null | tr -d '[:space:]' || true)"
    [[ -n "$version" ]] && printf '%s' "$version"
  fi
  return 0
}

versions_detect_zivpn() {
  local binary output token
  binary="$(versions_find_binary zivpn /usr/local/bin/zivpn || true)"
  if [[ -n "$binary" && -x "$binary" ]]; then
    output="$("$binary" version 2>&1 || true)"
    token="$(versions_first_version_token "$output" || true)"
    [[ -n "$token" ]] && { printf 'v%s' "$token"; return 0; }
    # --help solo vale si menciona la versión (evita coger otro número).
    output="$("$binary" --help 2>&1 || true)"
    token="$(printf '%s' "$output" | grep -i -m1 'version' | grep -Eo '[0-9]+\.[0-9]+\.[0-9]+' | head -n1 || true)"
    [[ -n "$token" ]] && { printf 'v%s' "$token"; return 0; }
  fi
  return 0
}

versions_detect_slipstream() {
  local repo="${NEXORA_TUNNEL_SLIPSTREAM_REPO:-/opt/slipstream-rust}" head
  [[ -d "$repo/.git" ]] || return 0
  command -v git >/dev/null 2>&1 || return 0
  head="$(git -C "$repo" rev-parse HEAD 2>/dev/null || true)"
  [[ "$head" =~ ^[0-9a-f]{40}$ ]] && printf '%s' "$head"
  return 0
}

versions_detect_webmin() {
  local version=""
  command -v dpkg-query >/dev/null 2>&1 || return 0
  version="$(dpkg-query -W -f='${Version}' webmin 2>/dev/null | tr -d '[:space:]' || true)"
  [[ -n "$version" ]] && printf '%s' "$version"
  return 0
}

versions_detect_ssh() {
  local version="" output token
  if command -v dpkg-query >/dev/null 2>&1; then
    version="$(dpkg-query -W -f='${Version}' openssh-server 2>/dev/null | tr -d '[:space:]' || true)"
    [[ -n "$version" ]] && { printf '%s' "$version"; return 0; }
  fi
  command -v sshd >/dev/null 2>&1 || return 0
  output="$(sshd -V 2>&1 || true)"
  token="$(grep -Eo 'OpenSSH_[0-9]+\.[0-9]+p[0-9]+' <<< "$output" | head -n1 || true)"
  [[ -n "$token" ]] && printf '%s' "${token#OpenSSH_}"
  return 0
}

versions_detect_legacy_runtime_menu() {
  local file="${NEXORA_TUNNEL_MENU_FILE:-/usr/local/bin/menu}"
  [[ -f "$file" ]] || return 0
  sha256sum "$file" 2>/dev/null | awk '{print tolower($1)}'
}

versions_detect_menu() {
  local file="${NEXORA_TUNNEL_MENU_FILE:-/usr/local/bin/menu}" line token
  [[ -f "$file" ]] || return 0
  # Marcador que añade la Fase 4 al menú generado (formato fijado aquí para
  # que el check lo pueda leer):  # nexora-tunnel-version: 1.2.0
  line="$(grep -E -m1 '^# nexora-tunnel-version: [0-9]+\.[0-9]+\.[0-9]+' "$file" 2>/dev/null || true)"
  [[ -n "$line" ]] || return 0
  token="$(versions_first_version_token "$line" || true)"
  [[ -n "$token" ]] && printf '%s' "$token"
  return 0
}

# installed_version <componente>: imprime la versión instalada o cadena
# vacía si no se puede detectar. Nunca muere: la ausencia de un binario o
# de un registro es un dato, no un error.
installed_version() {
  local component="$1" version=""
  case "$component" in
    framework|installer)
      version="$(versions_detect_framework)"
      [[ -n "$version" ]] || version="$(versions_registry_value "$component" version 2>/dev/null || true)"
      ;;
    xray)
      version="$(versions_detect_xray)"
      [[ -n "$version" ]] || version="$(versions_registry_value "$component" version 2>/dev/null || true)"
      ;;
    hysteria2)
      version="$(versions_detect_hysteria2)"
      [[ -n "$version" ]] || version="$(versions_registry_value "$component" version 2>/dev/null || true)"
      ;;
    sing-box)
      version="$(versions_detect_singbox)"
      [[ -n "$version" ]] || version="$(versions_registry_value "$component" version 2>/dev/null || true)"
      ;;
    zivpn)
      version="$(versions_detect_zivpn)"
      [[ -n "$version" ]] || version="$(versions_registry_value "$component" version 2>/dev/null || true)"
      [[ -n "$version" ]] || version="$(versions_installed_binary_sha "$component")"
      ;;
    slowdns|udp-custom)
      version="$(versions_installed_binary_sha "$component")"
      [[ -n "$version" ]] || version="$(versions_registry_value "$component" version 2>/dev/null || true)"
      ;;
    badvpn)
      # El binario se compila: su SHA no es comparable con el tag.
      version="$(versions_registry_value "$component" version 2>/dev/null || true)"
      [[ -n "$version" ]] || version="$(versions_installed_binary_sha "$component")"
      ;;
    slipstream)
      version="$(versions_detect_slipstream)"
      [[ -n "$version" ]] || version="$(versions_registry_value "$component" version 2>/dev/null || true)"
      ;;
    webmin)
      # Registry-first (ver cabecera): el manifiesto fija el pin y la
      # detección dpkg nunca lo iguala; el registro es la autoridad.
      version="$(versions_registry_value "$component" version 2>/dev/null || true)"
      [[ -n "$version" ]] || version="$(versions_detect_webmin)"
      ;;
    ssh)
      # Registry-first (ver cabecera): el manifiesto fija ssh =
      # FRAMEWORK_VERSION; la detección dpkg nunca lo iguala.
      version="$(versions_registry_value "$component" version 2>/dev/null || true)"
      [[ -n "$version" ]] || version="$(versions_detect_ssh)"
      ;;
    menu)
      version="$(versions_registry_value "$component" version 2>/dev/null || true)"
      [[ -n "$version" ]] || version="$(versions_detect_menu)"
      ;;
    legacy-runtime)
      # Registry-first (como menu/ssh/webmin); sin registro, el SHA
      # del menú generado (ver cabecera: nunca iguala a la versión del
      # manifiesto, así que sin registro el check dice "actualizar" y
      # el primer apply escribe el registro).
      version="$(versions_registry_value "$component" version 2>/dev/null || true)"
      [[ -n "$version" ]] || version="$(versions_detect_legacy_runtime_menu)"
      ;;
    *) version="" ;;
  esac
  printf '%s' "$version"
}

# versions_record_module_install <módulo>: registra la versión del módulo
# recién instalado. Mejor esfuerzo: devuelve 1 si no se pudo determinar
# ninguna versión (el llamador avisa, la instalación no falla por esto).
# La versión sale del pin de versions.env cuando existe; ssh no tiene pin
# y registra FRAMEWORK_VERSION (la versión del framework que aplicó por
# última vez el módulo ssh, que es justo la versión que el manifiesto
# publica para ssh); si no, de la detección viva. Para los componentes de
# binario sin flag se guarda además el SHA-256 del binario instalado.
versions_record_module_install() {
  local module="$1" component key version="" sha=""
  [[ -n "$module" ]] || return 1
  component="$(versions_component_for_module "$module")"
  key="$(versions_env_key_for_component "$component")"
  if [[ "$component" == ssh ]]; then
    version="$(versions_env_value FRAMEWORK_VERSION 2>/dev/null || true)"
  elif [[ -n "$key" ]]; then
    version="$(versions_env_value "$key" 2>/dev/null || true)"
  fi
  if [[ -z "$version" ]]; then
    version="$(installed_version "$component" 2>/dev/null || true)"
  fi
  [[ -n "$version" ]] || return 1
  case "$component" in
    zivpn|slowdns|udp-custom|badvpn)
      sha="$(versions_installed_binary_sha "$component")"
      ;;
  esac
  record_installed_version "$component" "$version" "$sha" "install"
}

# --- Comparación instalada vs disponible ---------------------------------

# Normaliza una versión para comparar: quita el prefijo de release
# ("app/") y la "v" inicial, y pasa a minúsculas. Así "v26.3.27" ==
# "26.3.27" y "app/v2.9.3" == "v2.9.3".
versions_normalize() {
  local value="$1"
  value="${value#app/}"
  value="${value#v}"
  printf '%s' "${value,,}"
}

# versions_compare_component <manifiesto> <componente> <arch>: una línea
#   installed<US>available<US>action
# (separador \x1f, no un tabulador: installed o available pueden ser
# vacíos y `read` con un IFS de espacios en blanco colapsa los campos
# vacíos — con \x1f se conservan). La usan la tabla
# (versions_check_compare) y el JSON (versions_check_compare_json) para
# no duplicar la lógica.
versions_compare_component() {
  local manifest="$1" component="$2" arch="$3"
  local installed available action="al día"
  local artifact_fields artifact_sha registry_version _artifact_url
  installed="$(installed_version "$component")"
  # El manifiesto ya pasó la validación de esquema en
  # update_fetch_verified_manifest; el `|| true` es solo para no
  # abortar por `set -e` si jq fallara aquí.
  available="$(jq -r --arg component "$component" '.components[$component].version // empty' "$manifest" 2>/dev/null || true)"
  if [[ -z "$installed" ]]; then
    action="no instalado"
  elif [[ -z "$available" ]]; then
    action="sin manifiesto"
  elif [[ "$installed" =~ ^[0-9a-f]{64}$ ]]; then
    # Identidad por SHA: el binario instalado se compara con el SHA del
    # artefacto del manifiesto (misma arquitectura, o "all"). Si el
    # registro guarda además una versión igual a la del manifiesto, eso
    # también vale como "al día" (cubre el caso badvpn sin artefacto).
    registry_version="$(versions_registry_value "$component" version 2>/dev/null || true)"
    artifact_fields="$(jq -r --arg component "$component" --arg arch "$arch" \
      '(.components[$component].artifacts[$arch] // .components[$component].artifacts.all // empty) | [.url, .sha256] | @tsv' \
      "$manifest" 2>/dev/null || true)"
    artifact_sha=""
    if [[ -n "$artifact_fields" ]]; then
      IFS=$'\t' read -r _artifact_url artifact_sha <<< "$artifact_fields"
    fi
    if [[ -n "$registry_version" \
      && "$(versions_normalize "$registry_version")" == "$(versions_normalize "$available")" ]]; then
      action="al día"
    elif [[ -n "$artifact_sha" && "${artifact_sha,,}" == "$installed" ]]; then
      action="al día"
    else
      action="actualizar"
    fi
  elif [[ "$(versions_normalize "$installed")" != "$(versions_normalize "$available")" ]]; then
    action="actualizar"
  fi
  printf '%s\x1f%s\x1f%s\n' "$installed" "$available" "$action"
}

# versions_check_arch: arquitectura para la comparación (NEXORA_TUNNEL_ARCH,
# normalize_architecture o amd64).
versions_check_arch() {
  if [[ -n "${NEXORA_TUNNEL_ARCH:-}" ]]; then
    printf '%s' "$NEXORA_TUNNEL_ARCH"
  elif declare -F normalize_architecture >/dev/null 2>&1; then
    normalize_architecture
  else
    printf 'amd64'
  fi
}

# versions_check_compare <manifiesto>: tabla comparativa
#   component | installed | available | action
# con una fila por componente. Acciones: "al día", "actualizar",
# "no instalado" (no hay nada instalado que actualizar) y "sin
# manifiesto" (el manifiesto no publica ese componente; Fase 2 lo añade).
# Imprime "todo al día" cuando nada está desactualizado. Devuelve 0
# siempre que el manifiesto se pudo leer; el fallo de manifiesto/firma
# lo produce update_fetch_verified_manifest antes (die, salida no cero).
# No escribe fuera de directorios temporales ni reinicia ningún servicio.
versions_check_compare() {
  local manifest="$1" arch component installed available action
  local outdated=0
  [[ -f "$manifest" ]] || { versions_warn "No se encontró el manifiesto: $manifest"; return 1; }
  command -v jq >/dev/null 2>&1 || { versions_warn "jq es obligatorio para comparar el manifiesto."; return 1; }
  arch="$(versions_check_arch)"
  printf 'component | installed | available | action\n'
  for component in "${NEXORA_TUNNEL_UPDATE_COMPONENTS[@]}"; do
    IFS=$'\x1f' read -r installed available action <<< "$(versions_compare_component "$manifest" "$component" "$arch")"
    [[ "$action" == "actualizar" ]] && outdated=$((outdated + 1))
    printf '%s | %s | %s | %s\n' \
      "$component" "${installed:--}" "${available:--}" "$action"
  done
  if ((outdated == 0)); then
    printf 'todo al día\n'
  else
    printf '%s componente(s) con actualización disponible.\n' "$outdated"
  fi
  return 0
}

# versions_check_compare_json <manifiesto>: la misma comparación que
# versions_check_compare, en JSON para consumo por scripts (jq):
#   {"channel": "stable",
#    "components": {"framework": {"installed": "1.0.0",
#                                 "version": "signed-update-v2",
#                                 "action": "actualizar"}, ...},
#    "outdated": 1}
# "version" es la versión DISPONIBLE (la del manifiesto, misma semántica
# que .components[X].version del manifiesto); "installed" es la instalada
# (null si no se detecta) y "action" la misma acción de la tabla.
# La tabla legible sigue siendo la salida por defecto de `check`.
versions_check_compare_json() {
  local manifest="$1" arch component installed available action
  local channel outdated=0
  [[ -f "$manifest" ]] || { versions_warn "No se encontró el manifiesto: $manifest"; return 1; }
  command -v jq >/dev/null 2>&1 || { versions_warn "jq es obligatorio para comparar el manifiesto."; return 1; }
  arch="$(versions_check_arch)"
  channel="$(jq -r '.channel // empty' "$manifest" 2>/dev/null || true)"
  local -a objs=()
  for component in "${NEXORA_TUNNEL_UPDATE_COMPONENTS[@]}"; do
    IFS=$'\x1f' read -r installed available action <<< "$(versions_compare_component "$manifest" "$component" "$arch")"
    [[ "$action" == "actualizar" ]] && outdated=$((outdated + 1))
    objs+=("$(jq -n --arg c "$component" \
      --arg installed "$installed" --arg available "$available" --arg action "$action" \
      '{($c): {installed: (if $installed == "" then null else $installed end),
                version: (if $available == "" then null else $available end),
                action: $action}}')")
  done
  if ((${#objs[@]} > 0)); then
    printf '%s\n' "${objs[@]}" | jq -s --arg channel "$channel" --argjson outdated "$outdated" \
      '{channel: $channel, components: add, outdated: $outdated}'
  else
    jq -n --arg channel "$channel" '{channel: $channel, components: {}, outdated: 0}'
  fi
  return 0
}
