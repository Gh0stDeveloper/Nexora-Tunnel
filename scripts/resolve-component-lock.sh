#!/usr/bin/env bash
# Resuelve y fija (lock) los binarios de terceros: descarga cada artefacto
# y registra su URL + SHA-256 en config/component-lock.env.
#
# Fuente de los pins: config/versions.env cuando existe (única fuente de
# verdad); las variables NEXORA_TUNNEL_LOCK_* lo anulan. Sin versions.env el
# script falla cerrado (los pins no se inventan ni se duplican aquí).
#
# Lo consume scripts/build-update-manifest.sh, que lee de este lock:
#   NEXORA_TUNNEL_XRAY_AMD64/ARM64_BINARY_URL|SHA256,
#   NEXORA_TUNNEL_HYSTERIA2_AMD64/ARM64_BINARY_URL|SHA256,
#   NEXORA_TUNNEL_SINGBOX_BINARY_URL|SHA256 (amd64) y
#   NEXORA_TUNNEL_SINGBOX_ARM64_BINARY_URL|SHA256,
#   NEXORA_TUNNEL_ZIVPN_AMD64/ARM64_BINARY_URL|SHA256,
#   NEXORA_TUNNEL_SLOWDNS_BINARY_URL|SHA256,
#   NEXORA_TUNNEL_UDP_CUSTOM_BINARY_URL|SHA256,
#   NEXORA_TUNNEL_BADVPN_SOURCE_URL|SHA256 (tarball del tag; el binario se
#   compila en la caja, así que este SHA es del fuente, no del binario).
# El lock se carga como valores predeterminados; el entorno o
# /etc/nexora-tunnel/nexora-tunnel.env pueden anularlos.
set -Eeuo pipefail
umask 077

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
OUTPUT="${1:-$ROOT/config/component-lock.env}"
WORK="$(mktemp -d /tmp/nexora-tunnel-component-lock.XXXXXX)"
trap 'rm -rf "${WORK:-}"' EXIT
mkdir -p "$(dirname "$OUTPUT")"

# Pins desde versions.env (sin duplicarlos aquí). Cada NEXORA_TUNNEL_LOCK_*
# sigue pudiendo anular el pin para un caso puntual. Sin versions.env
# (o sin override) el script falla cerrado: los pins no se inventan.
if [[ -r "$ROOT/config/versions.env" ]]; then
  # shellcheck disable=SC1091
  source "$ROOT/config/versions.env"
fi
UDP_REF="${NEXORA_TUNNEL_LOCK_UDP_REF:-${UDPCUSTOM_REF:-}}"
SLOWDNS_REF="${NEXORA_TUNNEL_LOCK_SLOWDNS_REF:-${SLOWDNS_REF:-}}"
BADVPN_REF="${NEXORA_TUNNEL_LOCK_BADVPN_REF:-${BADVPN_TAG:-}}"
SINGBOX_VERSION="${NEXORA_TUNNEL_LOCK_SINGBOX_VERSION:-${SINGBOX_VERSION:-}}"
ZIVPN_VERSION="${NEXORA_TUNNEL_LOCK_ZIVPN_VERSION:-udp-zivpn_${ZIVPN_VERSION:-}}"
XRAY_VERSION="${NEXORA_TUNNEL_LOCK_XRAY_VERSION:-${XRAY_VERSION:-}}"
HYSTERIA2_VERSION="${NEXORA_TUNNEL_LOCK_HYSTERIA2_VERSION:-${HYSTERIA2_VERSION:-}}"
# ZiVPN: el pin de versions.env es la versión (1.4.9); el tag del release
# es udp-zivpn_<versión>. Si el override ya trae el prefijo, se respeta.
case "$ZIVPN_VERSION" in
  udp-zivpn_) ZIVPN_VERSION="" ;;
  udp-zivpn_*) ;;
  *) ZIVPN_VERSION="udp-zivpn_${ZIVPN_VERSION}" ;;
esac
for pin in "$UDP_REF" "$SLOWDNS_REF" "$BADVPN_REF" "$SINGBOX_VERSION" \
  "$ZIVPN_VERSION" "$XRAY_VERSION" "$HYSTERIA2_VERSION"; do
  [[ -n "$pin" ]] || {
    printf 'ERROR: falta un pin: config/versions.env no fija todas las versiones (o usa NEXORA_TUNNEL_LOCK_* para anularlo).\n' >&2
    exit 1
  }
done
unset pin

# INF-M2: los hashes esperados son entradas obligatorias, publicadas fuera de
# banda (el operador/CI los fija antes de ejecutar). Sin ellos, el lock solo
# registraría "lo que haya devuelto el servidor", y un origen comprometido
# quedaría plasmado como válido. El script falla antes de descargar si falta
# alguno; cada descarga se compara con su hash esperado. Son cinco: los
# tres archivos sin digest en API (UDP Custom, SlowDNS, BadVPN) más los
# dos de ZiVPN, cuyo release NO publica digest en la API de GitHub
# (verificado en vivo 2026-12-01: los 3 assets del release de ZiVPN no
# tienen `digest`); sin estos dos, el lock de ZiVPN no se puede verificar.
UDP_SHA_EXPECTED="${NEXORA_TUNNEL_LOCK_UDP_SHA256:-}"
SLOWDNS_SHA_EXPECTED="${NEXORA_TUNNEL_LOCK_SLOWDNS_SHA256:-}"
BADVPN_SHA_EXPECTED="${NEXORA_TUNNEL_LOCK_BADVPN_SHA256:-}"
ZIVPN_AMD64_SHA_EXPECTED="${NEXORA_TUNNEL_LOCK_ZIVPN_AMD64_SHA256:-}"
ZIVPN_ARM64_SHA_EXPECTED="${NEXORA_TUNNEL_LOCK_ZIVPN_ARM64_SHA256:-}"
for expected_hash in "$UDP_SHA_EXPECTED" "$SLOWDNS_SHA_EXPECTED" "$BADVPN_SHA_EXPECTED" \
  "$ZIVPN_AMD64_SHA_EXPECTED" "$ZIVPN_ARM64_SHA_EXPECTED"; do
  [[ -n "$expected_hash" && "$expected_hash" =~ ^[0-9a-fA-F]{64}$ ]] || {
    printf 'ERROR: NEXORA_TUNNEL_LOCK_UDP_SHA256, NEXORA_TUNNEL_LOCK_SLOWDNS_SHA256, NEXORA_TUNNEL_LOCK_BADVPN_SHA256, NEXORA_TUNNEL_LOCK_ZIVPN_AMD64_SHA256 y NEXORA_TUNNEL_LOCK_ZIVPN_ARM64_SHA256 son obligatorios (SHA-256 hex de 64 caracteres).\n' >&2
    exit 1
  }
done
unset expected_hash

UDP_URL="https://raw.githubusercontent.com/mahpud896/UDP-Custom/${UDP_REF}/bin/udp-custom-linux-amd64"
SLOWDNS_URL="https://raw.githubusercontent.com/fisabiliyusri/SLDNS/${SLOWDNS_REF}/slowdns/sldns-server"
BADVPN_URL="https://codeload.github.com/ambrop72/badvpn/tar.gz/refs/tags/${BADVPN_REF}"

fetch() {
  local url="$1" output="$2"
  curl -fL --retry 4 --retry-all-errors --connect-timeout 15 --max-time 300 \
    -H 'Accept: application/octet-stream' \
    -o "$output" "$url"
  [[ -s "$output" ]] || { printf 'ERROR: descarga vacía: %s\n' "$url" >&2; exit 1; }
}

release_asset() {
  local repository="$1" tag="$2" asset="$3" output="$4" metadata url api_digest actual
  metadata="$(curl -fsSL --retry 4 --retry-all-errors \
    -H 'Accept: application/vnd.github+json' \
    "https://api.github.com/repos/${repository}/releases/tags/${tag}")"
  url="$(jq -r --arg asset "$asset" '.assets[] | select(.name == $asset) | .browser_download_url' <<< "$metadata" | head -n1)"
  api_digest="$(jq -r --arg asset "$asset" '.assets[] | select(.name == $asset) | (.digest // empty)' <<< "$metadata" | head -n1)"
  [[ -n "$url" && "$url" != null ]] || { printf 'ERROR: falta %s en %s %s\n' "$asset" "$repository" "$tag" >&2; exit 1; }
  fetch "$url" "$output"
  actual="$(sha256sum "$output" | awk '{print tolower($1)}')"
  # INF-M2: si GitHub no devuelve digest, antes se saltaba la comprobación en
  # silencio; ahora se falla: sin digest no hay verificación independiente
  # del asset descargado. Tampoco se acepta un digest con otro algoritmo.
  [[ -n "$api_digest" ]] || { printf 'ERROR: GitHub no devolvió digest para %s; no se puede verificar el asset.\n' "$asset" >&2; exit 1; }
  [[ "$api_digest" == sha256:* ]] || { printf 'ERROR: digest de GitHub con algoritmo no soportado para %s: %s\n' "$asset" "$api_digest" >&2; exit 1; }
  [[ "${api_digest#sha256:}" == "$actual" ]] || {
    printf 'ERROR: digest de GitHub no coincide para %s\n' "$asset" >&2
    exit 1
  }
  printf '%s\t%s\n' "$url" "$actual"
}

# release_asset_expected <repo> <tag> <asset> <output> <sha-esperado>:
# como release_asset, pero para releases cuya API no publica digest
# (ZiVPN): la verificación es contra el SHA esperado fuera de banda,
# el mismo patrón INF-M2 que UDP Custom, SlowDNS y BadVPN. Sin digest
# ni SHA esperado no hay verificación independiente, así que el SHA
# esperado es obligatorio y se comprueba antes de descargar.
release_asset_expected() {
  local repository="$1" tag="$2" asset="$3" output="$4" expected="$5" metadata url actual
  [[ "$expected" =~ ^[0-9a-fA-F]{64}$ ]] || {
    printf 'ERROR: SHA esperado inválido para %s\n' "$asset" >&2
    exit 1
  }
  metadata="$(curl -fsSL --retry 4 --retry-all-errors \
    -H 'Accept: application/vnd.github+json' \
    "https://api.github.com/repos/${repository}/releases/tags/${tag}")"
  url="$(jq -r --arg asset "$asset" '.assets[] | select(.name == $asset) | .browser_download_url' <<< "$metadata" | head -n1)"
  [[ -n "$url" && "$url" != null ]] || { printf 'ERROR: falta %s en %s %s\n' "$asset" "$repository" "$tag" >&2; exit 1; }
  fetch "$url" "$output"
  actual="$(sha256sum "$output" | awk '{print tolower($1)}')"
  [[ "$actual" == "${expected,,}" ]] || {
    printf 'ERROR: SHA-256 de %s no coincide con el esperado fuera de banda\n' "$asset" >&2
    exit 1
  }
  printf '%s\t%s\n' "$url" "$actual"
}

emit_default() {
  local name="$1" value="$2"
  printf '%s="${%s:-%s}"\n' "$name" "$name" "$(printf '%q' "$value")"
}

fetch "$UDP_URL" "$WORK/udp-custom"
UDP_SHA="$(sha256sum "$WORK/udp-custom" | awk '{print tolower($1)}')"
[[ "$UDP_SHA" == "${UDP_SHA_EXPECTED,,}" ]] || { printf 'ERROR: SHA-256 de udp-custom no coincide con NEXORA_TUNNEL_LOCK_UDP_SHA256\n' >&2; exit 1; }
fetch "$SLOWDNS_URL" "$WORK/sldns-server"
SLOWDNS_SHA="$(sha256sum "$WORK/sldns-server" | awk '{print tolower($1)}')"
[[ "$SLOWDNS_SHA" == "${SLOWDNS_SHA_EXPECTED,,}" ]] || { printf 'ERROR: SHA-256 de slowdns no coincide con NEXORA_TUNNEL_LOCK_SLOWDNS_SHA256\n' >&2; exit 1; }
fetch "$BADVPN_URL" "$WORK/badvpn.tar.gz"
BADVPN_SHA="$(sha256sum "$WORK/badvpn.tar.gz" | awk '{print tolower($1)}')"
[[ "$BADVPN_SHA" == "${BADVPN_SHA_EXPECTED,,}" ]] || { printf 'ERROR: SHA-256 de badvpn no coincide con NEXORA_TUNNEL_LOCK_BADVPN_SHA256\n' >&2; exit 1; }

IFS=$'\t' read -r SINGBOX_URL SINGBOX_SHA < <(
  release_asset SagerNet/sing-box "v${SINGBOX_VERSION}" \
    "sing-box_${SINGBOX_VERSION}_linux_amd64.deb" "$WORK/sing-box-amd64.deb"
)
IFS=$'\t' read -r SINGBOX_ARM64_URL SINGBOX_ARM64_SHA < <(
  release_asset SagerNet/sing-box "v${SINGBOX_VERSION}" \
    "sing-box_${SINGBOX_VERSION}_linux_arm64.deb" "$WORK/sing-box-arm64.deb"
)
IFS=$'\t' read -r ZIVPN_AMD64_URL ZIVPN_AMD64_SHA < <(
  release_asset_expected zahidbd2/udp-zivpn "$ZIVPN_VERSION" \
    udp-zivpn-linux-amd64 "$WORK/zivpn-amd64" "$ZIVPN_AMD64_SHA_EXPECTED"
)
IFS=$'\t' read -r ZIVPN_ARM64_URL ZIVPN_ARM64_SHA < <(
  release_asset_expected zahidbd2/udp-zivpn "$ZIVPN_VERSION" \
    udp-zivpn-linux-arm64 "$WORK/zivpn-arm64" "$ZIVPN_ARM64_SHA_EXPECTED"
)
IFS=$'\t' read -r XRAY_AMD64_URL XRAY_AMD64_SHA < <(
  release_asset XTLS/Xray-core "$XRAY_VERSION" \
    Xray-linux-64.zip "$WORK/xray-amd64.zip"
)
IFS=$'\t' read -r XRAY_ARM64_URL XRAY_ARM64_SHA < <(
  release_asset XTLS/Xray-core "$XRAY_VERSION" \
    Xray-linux-arm64-v8a.zip "$WORK/xray-arm64.zip"
)
IFS=$'\t' read -r HYSTERIA2_AMD64_URL HYSTERIA2_AMD64_SHA < <(
  release_asset apernet/hysteria "$HYSTERIA2_VERSION" \
    hysteria-linux-amd64 "$WORK/hysteria2-amd64"
)
IFS=$'\t' read -r HYSTERIA2_ARM64_URL HYSTERIA2_ARM64_SHA < <(
  release_asset apernet/hysteria "$HYSTERIA2_VERSION" \
    hysteria-linux-arm64 "$WORK/hysteria2-arm64"
)

{
  printf '%s\n' '# Generado por scripts/resolve-component-lock.sh. No editar manualmente.'
  printf '%s\n' '# Se carga como valores predeterminados; el entorno o /etc/nexora-tunnel/nexora-tunnel.env pueden anularlos.'
  printf '%s\n' '# Lo consume scripts/build-update-manifest.sh (Fase 2): URL+SHA de cada binario de terceros.'
  printf '%s\n' 'NEXORA_TUNNEL_COMPONENT_LOCK_VERSION=1'
  emit_default NEXORA_TUNNEL_UDP_CUSTOM_REF "$UDP_REF"
  emit_default NEXORA_TUNNEL_UDP_CUSTOM_BINARY_URL "$UDP_URL"
  emit_default NEXORA_TUNNEL_UDP_CUSTOM_SHA256 "$UDP_SHA"
  emit_default NEXORA_TUNNEL_SLOWDNS_REF "$SLOWDNS_REF"
  emit_default NEXORA_TUNNEL_SLOWDNS_BINARY_URL "$SLOWDNS_URL"
  emit_default NEXORA_TUNNEL_SLOWDNS_SHA256 "$SLOWDNS_SHA"
  emit_default NEXORA_TUNNEL_BADVPN_REF "$BADVPN_REF"
  emit_default NEXORA_TUNNEL_BADVPN_SOURCE_URL "$BADVPN_URL"
  emit_default NEXORA_TUNNEL_BADVPN_SHA256 "$BADVPN_SHA"
  emit_default NEXORA_TUNNEL_SINGBOX_VERSION "$SINGBOX_VERSION"
  emit_default NEXORA_TUNNEL_SINGBOX_BINARY_URL "$SINGBOX_URL"
  emit_default NEXORA_TUNNEL_SINGBOX_SHA256 "$SINGBOX_SHA"
  emit_default NEXORA_TUNNEL_SINGBOX_ARM64_BINARY_URL "$SINGBOX_ARM64_URL"
  emit_default NEXORA_TUNNEL_SINGBOX_ARM64_SHA256 "$SINGBOX_ARM64_SHA"
  emit_default NEXORA_TUNNEL_ZIVPN_VERSION "$ZIVPN_VERSION"
  emit_default NEXORA_TUNNEL_ZIVPN_AMD64_BINARY_URL "$ZIVPN_AMD64_URL"
  emit_default NEXORA_TUNNEL_ZIVPN_AMD64_SHA256 "$ZIVPN_AMD64_SHA"
  emit_default NEXORA_TUNNEL_ZIVPN_ARM64_BINARY_URL "$ZIVPN_ARM64_URL"
  emit_default NEXORA_TUNNEL_ZIVPN_ARM64_SHA256 "$ZIVPN_ARM64_SHA"
  emit_default NEXORA_TUNNEL_XRAY_VERSION "$XRAY_VERSION"
  emit_default NEXORA_TUNNEL_XRAY_AMD64_BINARY_URL "$XRAY_AMD64_URL"
  emit_default NEXORA_TUNNEL_XRAY_AMD64_SHA256 "$XRAY_AMD64_SHA"
  emit_default NEXORA_TUNNEL_XRAY_ARM64_BINARY_URL "$XRAY_ARM64_URL"
  emit_default NEXORA_TUNNEL_XRAY_ARM64_SHA256 "$XRAY_ARM64_SHA"
  emit_default NEXORA_TUNNEL_HYSTERIA2_VERSION "$HYSTERIA2_VERSION"
  emit_default NEXORA_TUNNEL_HYSTERIA2_AMD64_BINARY_URL "$HYSTERIA2_AMD64_URL"
  emit_default NEXORA_TUNNEL_HYSTERIA2_AMD64_SHA256 "$HYSTERIA2_AMD64_SHA"
  emit_default NEXORA_TUNNEL_HYSTERIA2_ARM64_BINARY_URL "$HYSTERIA2_ARM64_URL"
  emit_default NEXORA_TUNNEL_HYSTERIA2_ARM64_SHA256 "$HYSTERIA2_ARM64_SHA"
  # Compatibilidad con instalaciones y herramientas que todavía leen las variables genéricas.
  emit_default NEXORA_TUNNEL_ZIVPN_BINARY_URL "$ZIVPN_AMD64_URL"
  emit_default NEXORA_TUNNEL_ZIVPN_SHA256 "$ZIVPN_AMD64_SHA"
  emit_default NEXORA_TUNNEL_XRAY_BINARY_URL "$XRAY_AMD64_URL"
  emit_default NEXORA_TUNNEL_XRAY_SHA256 "$XRAY_AMD64_SHA"
  emit_default NEXORA_TUNNEL_HYSTERIA2_BINARY_URL "$HYSTERIA2_AMD64_URL"
  emit_default NEXORA_TUNNEL_HYSTERIA2_SHA256 "$HYSTERIA2_AMD64_SHA"
} > "$OUTPUT"
chmod 600 "$OUTPUT"

bash -n "$OUTPUT"
grep -Eq '^NEXORA_TUNNEL_COMPONENT_LOCK_VERSION=1$' "$OUTPUT"
for sha in \
  "$UDP_SHA" "$SLOWDNS_SHA" "$BADVPN_SHA" "$SINGBOX_SHA" "$SINGBOX_ARM64_SHA" \
  "$ZIVPN_AMD64_SHA" "$ZIVPN_ARM64_SHA" "$XRAY_AMD64_SHA" "$XRAY_ARM64_SHA" \
  "$HYSTERIA2_AMD64_SHA" "$HYSTERIA2_ARM64_SHA"; do
  [[ "$sha" =~ ^[0-9a-f]{64}$ ]] || { printf 'ERROR: lock contiene SHA-256 inválido\n' >&2; exit 1; }
done

printf 'Component lock: %s\n' "$OUTPUT"
cat "$OUTPUT"
