#!/usr/bin/env bash
# Genera el manifiesto firmado de actualización (manifest.json + .sig) con
# un componente por pieza del sistema (Fase 2, PLAN.md §3.3):
#   installer, framework, xray, hysteria2, sing-box, zivpn, slowdns,
#   udp-custom, badvpn, slipstream, webmin, ssh, menu, legacy-runtime.
#
# Esquema por componente (lo consume lib/update.sh y lib/update-run.sh):
#   - binario de terceros: {version, changelog,
#       artifacts: {amd64: {url, sha256}, arm64: {url, sha256}}}
#     (solo las arquitecturas que existen; udp-custom es solo amd64;
#     slowdns publica un único binario y usa artifacts.all).
#   - slipstream: {version, changelog, ref} (sin artefacto: el
#     actualizador reconstruye desde git).
#   - badvpn: {version, changelog, ref} (sin artefacto: el binario se
#     compila en la caja desde el tag; su SHA depende del toolchain).
#   - ssh, webmin, menu: {version, changelog} (sin artefacto ni ref;
#     ssh y webmin se actualizan por apt, el menú viaja con el framework).
#   - legacy-runtime: {version, changelog} (sin artefacto ni ref; su
#     versión es el SHA-256 del install-all.sh saneado en modo licensed,
#     config/versions.env: LEGACY_RUNTIME_SHA256; el actualizador
#     regenera el menú desde el framework, Fase 5 del split de legacy).
#   - installer, framework: {version, changelog,
#       artifacts: {all: {url, sha256}}} (como antes).
#
# Origen de URL+SHA (una sola fuente de verdad, sin pins duplicados):
#   - config/versions.env fija TODAS las versiones (el builder falla si
#     falta una clave o si FRAMEWORK_VERSION no es igual a --version).
#   - config/component-lock.env (scripts/resolve-component-lock.sh) aporta
#     URL+SHA ya verificados de cada binario de terceros. Es la ruta
#     preferida: en CI la genera el workflow antes de construir el
#     manifiesto. Si el lock no existe (o con --no-lock), el builder
#     resuelve directamente por la API de GitHub (digest sha256 del
#     release) y, para slowdns/udp-custom (raw.githubusercontent, sin
#     digest en API) y ZiVPN (su release no publica digest), descarga el
#     archivo y calcula su SHA-256. Esa ruta de reserva avisa en la
#     salida: el lock con hashes esperados fuera de banda sigue siendo
#     la verificación más estricta.
#   - Los binarios de terceros NO se re-alojan: el manifiesto apunta a
#     la URL oficial + SHA-256 (mismo modelo de confianza que el
#     component-lock y el prefetch). La raíz de confianza es la firma
#     del manifiesto, no el origen.
#
# La clave privada NUNCA se escribe en el repositorio: en CI llega por el
# secreto NEXORA_TUNNEL_UPDATE_SIGNING_KEY. Falla cerrado si falta la clave
# privada, si la clave pública no coincide con ella o si algún artefacto
# falta o no tiene SHA-256 válido. Lo usa
# .github/workflows/publish-update-manifest.yml; también puede correrse a
# mano para un release.
set -Eeuo pipefail
umask 077

usage() {
  cat <<'EOF'
Uso:
  build-update-manifest.sh --tag v1.0.0 --channel stable --version 1.0.0 \
    --installer install.sh --framework dist/nexora-tunnel-1.0.0.tar.gz \
    --private-key /tmp/update-private.pem \
    --public-key config/update-public.pem --out dist

Opciones:
  --tag           Tag del release (vX.Y.Z[-sufijo]); las URLs de los
                  artefactos apuntan a releases/download/<tag>/.
  --channel       stable | testing. Un tag con sufijo (-rc, -beta, -alpha)
                  exige testing; un tag sin sufijo exige stable.
  --version       Versión del release (contenido de VERSION; debe ser
                  igual a FRAMEWORK_VERSION en config/versions.env).
  --installer     Ruta al install.sh del release.
  --framework     Ruta al tarball del release (scripts/build-release.sh).
  --private-key   Clave privada RSA/EC para firmar (PEM, no se copia).
  --public-key    Clave pública fijada (config/update-public.pem).
  --out           Directorio donde escribir manifest.json y .sig.
  --repo          Repositorio GitHub (por defecto Gh0stDeveloper/Nexora-Tunnel).
  --base-url      Base de las URLs de los artefactos (por defecto
                  https://github.com/<repo>/releases/download/<tag>).
                  Solo para pruebas locales con un servidor loopback.
  --versions-env  Ruta a versions.env (por defecto
                  <raíz>/config/versions.env).
  --component-lock
                  Ruta al component-lock.env generado por
                  scripts/resolve-component-lock.sh (por defecto
                  <raíz>/config/component-lock.env). Si no existe, se
                  resuelve por la API de GitHub (ver cabecera).
  --no-lock       No usar component-lock.env aunque exista: resolver
                  siempre por la API de GitHub / descarga directa.
EOF
}

manifest_error() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
TAG=""
CHANNEL=""
VERSION=""
INSTALLER=""
FRAMEWORK=""
PRIVATE_KEY=""
PUBLIC_KEY=""
OUT=""
REPO="Gh0stDeveloper/Nexora-Tunnel"
BASE_URL_OVERRIDE=""
VERSIONS_ENV="$ROOT/config/versions.env"
COMPONENT_LOCK="$ROOT/config/component-lock.env"
NO_LOCK=0
while (($# > 0)); do
  case "$1" in
    --tag) TAG="${2:-}"; shift 2 ;;
    --channel) CHANNEL="${2:-}"; shift 2 ;;
    --version) VERSION="${2:-}"; shift 2 ;;
    --installer) INSTALLER="${2:-}"; shift 2 ;;
    --framework) FRAMEWORK="${2:-}"; shift 2 ;;
    --private-key) PRIVATE_KEY="${2:-}"; shift 2 ;;
    --public-key) PUBLIC_KEY="${2:-}"; shift 2 ;;
    --out) OUT="${2:-}"; shift 2 ;;
    --repo) REPO="${2:-}"; shift 2 ;;
    --base-url) BASE_URL_OVERRIDE="${2:-}"; shift 2 ;;
    --versions-env) VERSIONS_ENV="${2:-}"; shift 2 ;;
    --component-lock) COMPONENT_LOCK="${2:-}"; shift 2 ;;
    --no-lock) NO_LOCK=1; shift ;;
    --help|-h) usage; exit 0 ;;
    *) manifest_error "Opción desconocida: $1" ;;
  esac
done
for required in TAG CHANNEL VERSION INSTALLER FRAMEWORK PRIVATE_KEY PUBLIC_KEY OUT; do
  [[ -n "${!required}" ]] || { usage >&2; manifest_error "Falta el argumento obligatorio: $required."; }
done

[[ "$TAG" =~ ^v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]] \
  || manifest_error "Tag inválido: $TAG (se espera vX.Y.Z[-sufijo])."
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]] \
  || manifest_error "Versión inválida: $VERSION."
[[ "$TAG" == "v$VERSION" ]] \
  || manifest_error "El tag ($TAG) no corresponde a la versión ($VERSION)."
case "$CHANNEL" in
  stable|testing) ;;
  *) manifest_error "Canal inválido: $CHANNEL (stable | testing)." ;;
esac
if [[ "$VERSION" == *-* ]]; then
  [[ "$CHANNEL" == testing ]] \
    || manifest_error "La versión $VERSION es preliminar y exige --channel testing."
else
  [[ "$CHANNEL" == stable ]] \
    || manifest_error "La versión $VERSION es estable y exige --channel stable."
fi

[[ -f "$INSTALLER" ]] || manifest_error "Falta el instalador: $INSTALLER"
[[ -f "$FRAMEWORK" ]] || manifest_error "Falta el framework: $FRAMEWORK"
[[ -f "$PRIVATE_KEY" ]] || manifest_error "Falta la clave privada: $PRIVATE_KEY"
[[ -f "$PUBLIC_KEY" ]] || manifest_error "Falta la clave pública: $PUBLIC_KEY"
[[ -f "$VERSIONS_ENV" ]] || manifest_error "Falta versions.env: $VERSIONS_ENV"
command -v jq >/dev/null 2>&1 || manifest_error "Falta jq."
command -v openssl >/dev/null 2>&1 || manifest_error "Falta openssl."
command -v curl >/dev/null 2>&1 || manifest_error "Falta curl."

# --- Pins: config/versions.env es la única fuente de verdad --------------
# shellcheck disable=SC1090
source "$VERSIONS_ENV"
for key in FRAMEWORK_VERSION XRAY_VERSION HYSTERIA2_VERSION SINGBOX_VERSION \
  ZIVPN_VERSION SLOWDNS_REF UDPCUSTOM_REF BADVPN_TAG SLIPSTREAM_REF WEBMIN_VERSION \
  LEGACY_RUNTIME_SHA256; do
  [[ -n "${!key:-}" ]] || manifest_error "versions.env no fija $key."
done
[[ "$FRAMEWORK_VERSION" == "$VERSION" ]] \
  || manifest_error "FRAMEWORK_VERSION ($FRAMEWORK_VERSION) no es igual a --version ($VERSION)."
[[ "$XRAY_VERSION" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] \
  || manifest_error "XRAY_VERSION inválido: $XRAY_VERSION."
[[ "$HYSTERIA2_VERSION" =~ ^app/v[0-9]+\.[0-9]+\.[0-9]+$ ]] \
  || manifest_error "HYSTERIA2_VERSION inválido: $HYSTERIA2_VERSION."
[[ "$SINGBOX_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
  || manifest_error "SINGBOX_VERSION inválido: $SINGBOX_VERSION."
[[ "$ZIVPN_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
  || manifest_error "ZIVPN_VERSION inválido: $ZIVPN_VERSION."
[[ "$SLOWDNS_REF" =~ ^[0-9a-f]{40}$ ]] \
  || manifest_error "SLOWDNS_REF inválido: $SLOWDNS_REF (se espera un commit completo)."
[[ "$UDPCUSTOM_REF" =~ ^[0-9a-f]{40}$ ]] \
  || manifest_error "UDPCUSTOM_REF inválido: $UDPCUSTOM_REF (se espera un commit completo)."
[[ "$BADVPN_TAG" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
  || manifest_error "BADVPN_TAG inválido: $BADVPN_TAG."
[[ "$SLIPSTREAM_REF" =~ ^[0-9a-f]{40}$ ]] \
  || manifest_error "SLIPSTREAM_REF inválido: $SLIPSTREAM_REF (se espera un commit completo)."
[[ "$WEBMIN_VERSION" =~ ^[0-9]+\.[0-9]+$ ]] \
  || manifest_error "WEBMIN_VERSION inválido: $WEBMIN_VERSION."
[[ "$LEGACY_RUNTIME_SHA256" =~ ^[0-9a-f]{64}$ ]] \
  || manifest_error "LEGACY_RUNTIME_SHA256 inválido: $LEGACY_RUNTIME_SHA256 (se espera un SHA-256 en minúsculas)."
# SSH no tiene pin: se actualiza por apt y su versión de manifiesto sigue
# a la del framework (el módulo ssh viaja dentro del framework). El menú
# también sigue a la versión del framework (PLAN.md §3.2).

# --- Resolución de URL+SHA ------------------------------------------------
WORK="$(mktemp -d /tmp/nexora-tunnel-manifest.XXXXXX)"
trap 'rm -rf "${WORK:-}"' EXIT

# github_release_metadata <repo> <tag>: JSON del release (API GitHub).
# GITHUB_TOKEN (opcional) evita el límite anónimo de la API.
github_release_metadata() {
  local repository="$1" tag="$2" auth_args=()
  [[ -n "${GITHUB_TOKEN:-}" ]] && auth_args=(-H "Authorization: Bearer $GITHUB_TOKEN")
  curl -fsSL --retry 3 --connect-timeout 15 --max-time 60 \
    -H 'Accept: application/vnd.github+json' "${auth_args[@]}" \
    "https://api.github.com/repos/${repository}/releases/tags/${tag}" \
    || manifest_error "No se pudo consultar el release $repository $tag."
}

# github_release_asset <repo> <tag> <asset>: imprime "url<TAB>sha256" del
# asset de un release de GitHub, usando el digest que publica la API.
# Falla cerrado si el asset no existe o la API no devuelve digest sha256.
github_release_asset() {
  local repository="$1" tag="$2" asset="$3" metadata url digest
  metadata="$(github_release_metadata "$repository" "$tag")"
  url="$(jq -r --arg asset "$asset" \
    '.assets[] | select(.name == $asset) | .browser_download_url' <<< "$metadata" | head -n1)"
  digest="$(jq -r --arg asset "$asset" \
    '.assets[] | select(.name == $asset) | (.digest // empty)' <<< "$metadata" | head -n1)"
  [[ -n "$url" && "$url" != null ]] \
    || manifest_error "Falta el asset $asset en $repository $tag."
  [[ -n "$digest" ]] \
    || manifest_error "GitHub no devolvió digest para $asset ($repository $tag); no se puede verificar el artefacto."
  [[ "$digest" == sha256:* ]] \
    || manifest_error "Digest de GitHub con algoritmo no soportado para $asset: $digest."
  printf '%s\t%s\n' "$url" "${digest#sha256:}"
}

# release_asset_download <repo> <tag> <asset>: imprime "url<TAB>sha256"
# descargando el asset y calculando su SHA. Solo para releases cuya API
# no publica digest (ZiVPN, verificado en vivo 2026-12-01: ninguno de
# sus assets trae `digest`); sin verificación independiente, igual que
# los archivos raw. Con component-lock, ZiVPN se verifica en cambio
# contra el SHA esperado fuera de banda (ver resolve-component-lock.sh).
release_asset_download() {
  local repository="$1" tag="$2" asset="$3" metadata url
  metadata="$(github_release_metadata "$repository" "$tag")"
  url="$(jq -r --arg asset "$asset" \
    '.assets[] | select(.name == $asset) | .browser_download_url' <<< "$metadata" | head -n1)"
  [[ -n "$url" && "$url" != null ]] \
    || manifest_error "Falta el asset $asset en $repository $tag."
  printf '%s\t%s\n' "$url" "$(raw_file_sha "$url" "$WORK/$asset")"
}

# raw_file_sha <url>: descarga un archivo raw y devuelve su SHA-256.
# Solo se usa sin component-lock (raw.githubusercontent no publica
# digest en la API); con lock, el SHA viene ya verificado fuera de banda.
raw_file_sha() {
  local url="$1" output="$2" sha
  curl -fL --retry 3 --connect-timeout 15 --max-time 300 \
    -H 'Accept: application/octet-stream' -o "$output" "$url" \
    || manifest_error "No se pudo descargar: $url"
  [[ -s "$output" ]] || manifest_error "Descarga vacía: $url"
  sha="$(sha256sum "$output" | awk '{print tolower($1)}')"
  printf '%s' "$sha"
}

require_url_sha() {
  local label="$1" url="$2" sha="$3"
  [[ "$url" == https://* ]] \
    || manifest_error "$label: URL inválida (se exige https): $url"
  [[ "$sha" =~ ^[0-9a-fA-F]{64}$ ]] \
    || manifest_error "$label: SHA-256 inválido: $sha"
}

# lock_value <clave>: lee una clave del component-lock ya cargado.
lock_value() {
  local key="$1" value=""
  [[ "$key" =~ ^[A-Z][A-Z0-9_]*$ ]] || manifest_error "Clave de lock inválida: $key"
  value="${!key:-}"
  [[ -n "$value" ]] || manifest_error "component-lock.env no fija $key; regenera el lock con scripts/resolve-component-lock.sh."
  printf '%s' "$value"
}

SLOWDNS_URL="https://raw.githubusercontent.com/fisabiliyusri/SLDNS/${SLOWDNS_REF}/slowdns/sldns-server"
UDPCUSTOM_URL="https://raw.githubusercontent.com/mahpud896/UDP-Custom/${UDPCUSTOM_REF}/bin/udp-custom-linux-amd64"
ZIVPN_TAG="udp-zivpn_${ZIVPN_VERSION}"
SINGBOX_TAG="v${SINGBOX_VERSION}"

USE_LOCK=0
if [[ "$NO_LOCK" == 0 && -f "$COMPONENT_LOCK" ]]; then
  USE_LOCK=1
  # shellcheck disable=SC1090
  source "$COMPONENT_LOCK"
  [[ "${NEXORA_TUNNEL_COMPONENT_LOCK_VERSION:-}" == 1 ]] \
    || manifest_error "component-lock.env con versión no soportada: ${NEXORA_TUNNEL_COMPONENT_LOCK_VERSION:-vacía}; regenera el lock."
  XRAY_AMD64_URL="$(lock_value NEXORA_TUNNEL_XRAY_AMD64_BINARY_URL)"
  XRAY_AMD64_SHA="$(lock_value NEXORA_TUNNEL_XRAY_AMD64_SHA256)"
  XRAY_ARM64_URL="$(lock_value NEXORA_TUNNEL_XRAY_ARM64_BINARY_URL)"
  XRAY_ARM64_SHA="$(lock_value NEXORA_TUNNEL_XRAY_ARM64_SHA256)"
  HYSTERIA2_AMD64_URL="$(lock_value NEXORA_TUNNEL_HYSTERIA2_AMD64_BINARY_URL)"
  HYSTERIA2_AMD64_SHA="$(lock_value NEXORA_TUNNEL_HYSTERIA2_AMD64_SHA256)"
  HYSTERIA2_ARM64_URL="$(lock_value NEXORA_TUNNEL_HYSTERIA2_ARM64_BINARY_URL)"
  HYSTERIA2_ARM64_SHA="$(lock_value NEXORA_TUNNEL_HYSTERIA2_ARM64_SHA256)"
  SINGBOX_AMD64_URL="$(lock_value NEXORA_TUNNEL_SINGBOX_BINARY_URL)"
  SINGBOX_AMD64_SHA="$(lock_value NEXORA_TUNNEL_SINGBOX_SHA256)"
  SINGBOX_ARM64_URL="$(lock_value NEXORA_TUNNEL_SINGBOX_ARM64_BINARY_URL)"
  SINGBOX_ARM64_SHA="$(lock_value NEXORA_TUNNEL_SINGBOX_ARM64_SHA256)"
  ZIVPN_AMD64_URL="$(lock_value NEXORA_TUNNEL_ZIVPN_AMD64_BINARY_URL)"
  ZIVPN_AMD64_SHA="$(lock_value NEXORA_TUNNEL_ZIVPN_AMD64_SHA256)"
  ZIVPN_ARM64_URL="$(lock_value NEXORA_TUNNEL_ZIVPN_ARM64_BINARY_URL)"
  ZIVPN_ARM64_SHA="$(lock_value NEXORA_TUNNEL_ZIVPN_ARM64_SHA256)"
  SLOWDNS_LOCK_URL="$(lock_value NEXORA_TUNNEL_SLOWDNS_BINARY_URL)"
  SLOWDNS_SHA="$(lock_value NEXORA_TUNNEL_SLOWDNS_SHA256)"
  UDPCUSTOM_LOCK_URL="$(lock_value NEXORA_TUNNEL_UDP_CUSTOM_BINARY_URL)"
  UDPCUSTOM_SHA="$(lock_value NEXORA_TUNNEL_UDP_CUSTOM_SHA256)"
  [[ "$SLOWDNS_LOCK_URL" == "$SLOWDNS_URL" ]] \
    || manifest_error "El lock fija SlowDNS para otro ref que versions.env ($SLOWDNS_LOCK_URL); regenera el lock."
  [[ "$UDPCUSTOM_LOCK_URL" == "$UDPCUSTOM_URL" ]] \
    || manifest_error "El lock fija UDP Custom para otro ref que versions.env ($UDPCUSTOM_LOCK_URL); regenera el lock."
else
  printf 'AVISO: sin component-lock (%s no existe o --no-lock): resolviendo por la API de GitHub; los SHA de slowdns/udp-custom/zivpn no tienen verificación fuera de banda en esta ruta.\n' "$COMPONENT_LOCK" >&2
  IFS=$'\t' read -r XRAY_AMD64_URL XRAY_AMD64_SHA < <(
    github_release_asset XTLS/Xray-core "$XRAY_VERSION" Xray-linux-64.zip)
  IFS=$'\t' read -r XRAY_ARM64_URL XRAY_ARM64_SHA < <(
    github_release_asset XTLS/Xray-core "$XRAY_VERSION" Xray-linux-arm64-v8a.zip)
  IFS=$'\t' read -r HYSTERIA2_AMD64_URL HYSTERIA2_AMD64_SHA < <(
    github_release_asset apernet/hysteria "$HYSTERIA2_VERSION" hysteria-linux-amd64)
  IFS=$'\t' read -r HYSTERIA2_ARM64_URL HYSTERIA2_ARM64_SHA < <(
    github_release_asset apernet/hysteria "$HYSTERIA2_VERSION" hysteria-linux-arm64)
  IFS=$'\t' read -r SINGBOX_AMD64_URL SINGBOX_AMD64_SHA < <(
    github_release_asset SagerNet/sing-box "$SINGBOX_TAG" "sing-box_${SINGBOX_VERSION}_linux_amd64.deb")
  IFS=$'\t' read -r SINGBOX_ARM64_URL SINGBOX_ARM64_SHA < <(
    github_release_asset SagerNet/sing-box "$SINGBOX_TAG" "sing-box_${SINGBOX_VERSION}_linux_arm64.deb")
  IFS=$'\t' read -r ZIVPN_AMD64_URL ZIVPN_AMD64_SHA < <(
    release_asset_download zahidbd2/udp-zivpn "$ZIVPN_TAG" udp-zivpn-linux-amd64)
  IFS=$'\t' read -r ZIVPN_ARM64_URL ZIVPN_ARM64_SHA < <(
    release_asset_download zahidbd2/udp-zivpn "$ZIVPN_TAG" udp-zivpn-linux-arm64)
  SLOWDNS_SHA="$(raw_file_sha "$SLOWDNS_URL" "$WORK/sldns-server")"
  UDPCUSTOM_SHA="$(raw_file_sha "$UDPCUSTOM_URL" "$WORK/udp-custom")"
fi

require_url_sha xray-amd64 "$XRAY_AMD64_URL" "$XRAY_AMD64_SHA"
require_url_sha xray-arm64 "$XRAY_ARM64_URL" "$XRAY_ARM64_SHA"
require_url_sha hysteria2-amd64 "$HYSTERIA2_AMD64_URL" "$HYSTERIA2_AMD64_SHA"
require_url_sha hysteria2-arm64 "$HYSTERIA2_ARM64_URL" "$HYSTERIA2_ARM64_SHA"
require_url_sha sing-box-amd64 "$SINGBOX_AMD64_URL" "$SINGBOX_AMD64_SHA"
require_url_sha sing-box-arm64 "$SINGBOX_ARM64_URL" "$SINGBOX_ARM64_SHA"
require_url_sha zivpn-amd64 "$ZIVPN_AMD64_URL" "$ZIVPN_AMD64_SHA"
require_url_sha zivpn-arm64 "$ZIVPN_ARM64_URL" "$ZIVPN_ARM64_SHA"
require_url_sha slowdns "$SLOWDNS_URL" "$SLOWDNS_SHA"
require_url_sha udp-custom-amd64 "$UDPCUSTOM_URL" "$UDPCUSTOM_SHA"

# --- Claves y artefactos del release ---------------------------------------
openssl pkey -in "$PRIVATE_KEY" -noout >/dev/null 2>&1 \
  || manifest_error "La clave privada no es válida."
openssl pkey -pubin -in "$PUBLIC_KEY" -noout >/dev/null 2>&1 \
  || manifest_error "La clave pública no es válida."
openssl pkey -in "$PRIVATE_KEY" -pubout -out "$WORK/derived-public.pem" 2>/dev/null
openssl pkey -pubin -in "$PUBLIC_KEY" -out "$WORK/shipped-public.pem" 2>/dev/null
cmp -s "$WORK/derived-public.pem" "$WORK/shipped-public.pem" \
  || manifest_error "La clave pública ($PUBLIC_KEY) no corresponde a la clave privada."

INSTALLER_SHA="$(sha256sum "$INSTALLER" | awk '{print tolower($1)}')"
FRAMEWORK_SHA="$(sha256sum "$FRAMEWORK" | awk '{print tolower($1)}')"
INSTALLER_NAME="$(basename "$INSTALLER")"
FRAMEWORK_NAME="$(basename "$FRAMEWORK")"
BASE_URL="${BASE_URL_OVERRIDE:-https://github.com/${REPO}/releases/download/${TAG}}"
# La base de las URLs solo puede ser https, o http loopback (la opción
# --base-url existe solo para pruebas locales). Un manifiesto firmado nunca
# debe apuntar a un http público.
if [[ "$BASE_URL" != https://* && ! "$BASE_URL" =~ ^http://(127\.0\.0\.1|localhost)(:[0-9]+)?(/|$) ]]; then
  manifest_error "La base de URLs debe ser https, o http loopback: $BASE_URL"
fi
EPOCH="${SOURCE_DATE_EPOCH:-$(date +%s)}"
RELEASED_AT="$(date -u -d "@$EPOCH" +%Y-%m-%dT%H:%M:%SZ)"

mkdir -p "$OUT"
MANIFEST="$OUT/manifest.json"
jq -n \
  --arg channel "$CHANNEL" \
  --arg released_at "$RELEASED_AT" \
  --arg version "$VERSION" \
  --arg installer_url "$BASE_URL/$INSTALLER_NAME" \
  --arg installer_sha "$INSTALLER_SHA" \
  --arg framework_url "$BASE_URL/$FRAMEWORK_NAME" \
  --arg framework_sha "$FRAMEWORK_SHA" \
  --arg xray_version "$XRAY_VERSION" \
  --arg xray_amd64_url "$XRAY_AMD64_URL" \
  --arg xray_amd64_sha "$XRAY_AMD64_SHA" \
  --arg xray_arm64_url "$XRAY_ARM64_URL" \
  --arg xray_arm64_sha "$XRAY_ARM64_SHA" \
  --arg hysteria2_version "$HYSTERIA2_VERSION" \
  --arg hysteria2_amd64_url "$HYSTERIA2_AMD64_URL" \
  --arg hysteria2_amd64_sha "$HYSTERIA2_AMD64_SHA" \
  --arg hysteria2_arm64_url "$HYSTERIA2_ARM64_URL" \
  --arg hysteria2_arm64_sha "$HYSTERIA2_ARM64_SHA" \
  --arg singbox_version "$SINGBOX_VERSION" \
  --arg singbox_amd64_url "$SINGBOX_AMD64_URL" \
  --arg singbox_amd64_sha "$SINGBOX_AMD64_SHA" \
  --arg singbox_arm64_url "$SINGBOX_ARM64_URL" \
  --arg singbox_arm64_sha "$SINGBOX_ARM64_SHA" \
  --arg zivpn_version "$ZIVPN_VERSION" \
  --arg zivpn_amd64_url "$ZIVPN_AMD64_URL" \
  --arg zivpn_amd64_sha "$ZIVPN_AMD64_SHA" \
  --arg zivpn_arm64_url "$ZIVPN_ARM64_URL" \
  --arg zivpn_arm64_sha "$ZIVPN_ARM64_SHA" \
  --arg slowdns_ref "$SLOWDNS_REF" \
  --arg slowdns_url "$SLOWDNS_URL" \
  --arg slowdns_sha "$SLOWDNS_SHA" \
  --arg udpcustom_ref "$UDPCUSTOM_REF" \
  --arg udpcustom_url "$UDPCUSTOM_URL" \
  --arg udpcustom_sha "$UDPCUSTOM_SHA" \
  --arg badvpn_tag "$BADVPN_TAG" \
  --arg slipstream_ref "$SLIPSTREAM_REF" \
  --arg webmin_version "$WEBMIN_VERSION" \
  --arg legacy_runtime_sha "$LEGACY_RUNTIME_SHA256" \
  --arg legacy_runtime_short "${LEGACY_RUNTIME_SHA256:0:12}" \
  '{
    channel: $channel,
    released_at: $released_at,
    components: {
      installer: {
        version: $version,
        changelog: ("Nexora Tunnel " + $version),
        artifacts: { all: { url: $installer_url, sha256: $installer_sha } }
      },
      framework: {
        version: $version,
        changelog: ("Nexora Tunnel " + $version),
        artifacts: { all: { url: $framework_url, sha256: $framework_sha } }
      },
      xray: {
        version: $xray_version,
        changelog: ("Xray " + $xray_version),
        artifacts: {
          amd64: { url: $xray_amd64_url, sha256: $xray_amd64_sha },
          arm64: { url: $xray_arm64_url, sha256: $xray_arm64_sha }
        }
      },
      hysteria2: {
        version: $hysteria2_version,
        changelog: ("Hysteria 2 " + $hysteria2_version),
        artifacts: {
          amd64: { url: $hysteria2_amd64_url, sha256: $hysteria2_amd64_sha },
          arm64: { url: $hysteria2_arm64_url, sha256: $hysteria2_arm64_sha }
        }
      },
      "sing-box": {
        version: $singbox_version,
        changelog: ("sing-box " + $singbox_version),
        artifacts: {
          amd64: { url: $singbox_amd64_url, sha256: $singbox_amd64_sha },
          arm64: { url: $singbox_arm64_url, sha256: $singbox_arm64_sha }
        }
      },
      zivpn: {
        version: $zivpn_version,
        changelog: ("ZiVPN " + $zivpn_version),
        artifacts: {
          amd64: { url: $zivpn_amd64_url, sha256: $zivpn_amd64_sha },
          arm64: { url: $zivpn_arm64_url, sha256: $zivpn_arm64_sha }
        }
      },
      slowdns: {
        version: $slowdns_ref,
        changelog: ("SlowDNS " + $slowdns_ref),
        artifacts: { all: { url: $slowdns_url, sha256: $slowdns_sha } }
      },
      "udp-custom": {
        version: $udpcustom_ref,
        changelog: ("UDP Custom " + $udpcustom_ref),
        artifacts: { amd64: { url: $udpcustom_url, sha256: $udpcustom_sha } }
      },
      badvpn: {
        version: $badvpn_tag,
        changelog: ("BadVPN " + $badvpn_tag),
        ref: $badvpn_tag
      },
      slipstream: {
        version: $slipstream_ref,
        changelog: ("SlipStream " + $slipstream_ref),
        ref: $slipstream_ref
      },
      webmin: {
        version: $webmin_version,
        changelog: ("Webmin " + $webmin_version)
      },
      ssh: {
        version: $version,
        changelog: ("SSH " + $version + " (apt)")
      },
      menu: {
        version: $version,
        changelog: ("Menú Nexora Tunnel " + $version)
      },
      "legacy-runtime": {
        version: $legacy_runtime_sha,
        changelog: ("Legacy runtime " + $legacy_runtime_short + " (menú)")
      }
    }
  }' > "$MANIFEST"

# El esquema es el mismo que valida lib/update.sh
# (update_validate_manifest_schema): la versión es obligatoria; los
# artefactos son opcionales (ssh, webmin, menú, badvpn y slipstream no
# los tienen) y, cuando existen, cada uno lleva URL no vacía y SHA-256;
# `ref` (badvpn, slipstream), cuando existe, es una cadena.
jq -e '
  type == "object"
  and (.channel | type == "string")
  and (.released_at | type == "string")
  and (.components | type == "object")
  and all(.components[];
    (.version | type == "string" and length > 0)
    and ((.artifacts // {}) | type == "object")
    and all((.artifacts // [])[];
      (.url | type == "string" and length > 0)
      and (.sha256 | type == "string" and test("^[A-Fa-f0-9]{64}$"))
    )
    and ((.ref // "") | type == "string")
  )
' "$MANIFEST" >/dev/null || manifest_error "El manifiesto generado no cumple el esquema."

openssl dgst -sha256 -sign "$PRIVATE_KEY" -out "$MANIFEST.sig" "$MANIFEST"
openssl dgst -sha256 -verify "$PUBLIC_KEY" \
  -signature "$MANIFEST.sig" "$MANIFEST" >/dev/null \
  || manifest_error "La firma del manifiesto no verifica con la clave pública."

chmod 644 "$MANIFEST" "$MANIFEST.sig"
printf 'Manifiesto: %s\n' "$MANIFEST"
printf 'Firma: %s\n' "$MANIFEST.sig"
printf 'Canal: %s, versión: %s, tag: %s (lock: %s)\n' "$CHANNEL" "$VERSION" "$TAG" \
  "$([ "$USE_LOCK" == 1 ] && printf 'component-lock.env' || printf 'API GitHub')"
printf 'installer: %s\n  sha256: %s\n' "$BASE_URL/$INSTALLER_NAME" "$INSTALLER_SHA"
printf 'framework: %s\n  sha256: %s\n' "$BASE_URL/$FRAMEWORK_NAME" "$FRAMEWORK_SHA"
printf 'xray: %s (amd64 %s, arm64 %s)\n' "$XRAY_VERSION" "${XRAY_AMD64_SHA:0:12}" "${XRAY_ARM64_SHA:0:12}"
printf 'hysteria2: %s (amd64 %s, arm64 %s)\n' "$HYSTERIA2_VERSION" "${HYSTERIA2_AMD64_SHA:0:12}" "${HYSTERIA2_ARM64_SHA:0:12}"
printf 'sing-box: %s (amd64 %s, arm64 %s)\n' "$SINGBOX_VERSION" "${SINGBOX_AMD64_SHA:0:12}" "${SINGBOX_ARM64_SHA:0:12}"
printf 'zivpn: %s (amd64 %s, arm64 %s)\n' "$ZIVPN_VERSION" "${ZIVPN_AMD64_SHA:0:12}" "${ZIVPN_ARM64_SHA:0:12}"
printf 'slowdns: %s (%s)\n' "$SLOWDNS_REF" "${SLOWDNS_SHA:0:12}"
printf 'udp-custom: %s (%s, amd64)\n' "$UDPCUSTOM_REF" "${UDPCUSTOM_SHA:0:12}"
printf 'badvpn: %s (ref)\n' "$BADVPN_TAG"
printf 'slipstream: %s (ref)\n' "$SLIPSTREAM_REF"
printf 'webmin: %s (apt)\n' "$WEBMIN_VERSION"
printf 'ssh: %s (apt)\n' "$VERSION"
printf 'menu: %s\n' "$VERSION"
printf 'legacy-runtime: %s (menú)\n' "$LEGACY_RUNTIME_SHA256"
