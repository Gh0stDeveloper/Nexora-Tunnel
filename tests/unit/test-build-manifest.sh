#!/usr/bin/env bash
# tests/unit/test-build-manifest.sh — scripts/build-update-manifest.sh
# (Fase 2): manifiesto por componente.
#
# Sin red real: el builder se alimenta de un component-lock de pruebas
# (ruta con lock) o de un `curl` falso (ruta sin lock, que sirve JSON de
# la API de GitHub y contenido raw enlatados). El manifiesto se firma
# con una clave RSA generada para el test y se valida con el esquema de
# lib/update.sh (update_validate_manifest_schema), incluida la corrección
# de la Fase 2 que acepta componentes sin artefactos. Debe:
#   - emitir los 14 componentes con la forma fijada (binarios por
#     arquitectura, `ref` para badvpn/slipstream, solo versión para
#     ssh/webmin/menú),
#   - tomar TODAS las versiones de config/versions.env (nada fijado a
#     mano en el builder) y URL+SHA del lock o de la API,
#   - fallar cerrado si falta una clave del lock, si el lock es de otro
#     ref, o si FRAMEWORK_VERSION no es igual a --version,
#   - firmar un manifiesto cuya firma verifica con la clave pública.
set -Eeuo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
# El test corre sobre una copia (overlay) del árbol: los archivos
# modificados por la Fase 2 se copian encima de los originales, para no
# depender de que el checkout ya los tenga ni escribir en el repo.
TEST_TMP="$(mktemp -d /tmp/nexora-tunnel-build-manifest.XXXXXX)"
OVERLAY="$TEST_TMP/overlay"
STUB_BIN="$TEST_TMP/stubbin"
OUT="$TEST_TMP/out"
mkdir -p "$OVERLAY/config" "$OVERLAY/scripts" "$OVERLAY/lib" "$STUB_BIN" "$OUT"
cleanup() { rm -rf "$TEST_TMP"; }
trap cleanup EXIT

stage() { printf 'TEST: %s\n' "$1"; }

cp "$ROOT/config/versions.env" "$OVERLAY/config/versions.env"
printf '1.2.0\n' > "$OVERLAY/VERSION"
cp "$ROOT/scripts/build-update-manifest.sh" "$OVERLAY/scripts/build-update-manifest.sh"
cp "$ROOT/lib/update.sh" "$OVERLAY/lib/update.sh"

# Clave RSA de pruebas (el builder exige que pública y privada coincidan).
openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 \
  -out "$TEST_TMP/private.pem" 2>/dev/null
openssl pkey -in "$TEST_TMP/private.pem" -pubout \
  -out "$TEST_TMP/public.pem" 2>/dev/null
printf 'dummy-installer\n' > "$TEST_TMP/install.sh"
printf 'dummy-framework\n' > "$TEST_TMP/framework.tar.gz"
INSTALLER_SHA="$(sha256sum "$TEST_TMP/install.sh" | awk '{print tolower($1)}')"
FRAMEWORK_SHA="$(sha256sum "$TEST_TMP/framework.tar.gz" | awk '{print tolower($1)}')"

fake_sha() { printf '%s' "$1" | sha256sum | awk '{print tolower($1)}'; }
XRAY_AMD64_SHA="$(fake_sha xray-amd64)"
XRAY_ARM64_SHA="$(fake_sha xray-arm64)"
HYSTERIA2_AMD64_SHA="$(fake_sha hysteria2-amd64)"
HYSTERIA2_ARM64_SHA="$(fake_sha hysteria2-arm64)"
SINGBOX_AMD64_SHA="$(fake_sha sing-box-amd64)"
SINGBOX_ARM64_SHA="$(fake_sha sing-box-arm64)"
ZIVPN_AMD64_SHA="$(fake_sha zivpn-amd64)"
ZIVPN_ARM64_SHA="$(fake_sha zivpn-arm64)"
SLOWDNS_SHA="$(fake_sha slowdns)"
UDPCUSTOM_SHA="$(fake_sha udp-custom)"

# shellcheck disable=SC1091
source "$OVERLAY/config/versions.env"
SLOWDNS_URL="https://raw.githubusercontent.com/fisabiliyusri/SLDNS/${SLOWDNS_REF}/slowdns/sldns-server"
UDPCUSTOM_URL="https://raw.githubusercontent.com/mahpud896/UDP-Custom/${UDPCUSTOM_REF}/bin/udp-custom-linux-amd64"

# Component-lock de pruebas: URLs https ficticias + SHAs válidos.
cat > "$TEST_TMP/component-lock.env" <<EOF
NEXORA_TUNNEL_COMPONENT_LOCK_VERSION=1
NEXORA_TUNNEL_XRAY_AMD64_BINARY_URL="https://example.invalid/xray/Xray-linux-64.zip"
NEXORA_TUNNEL_XRAY_AMD64_SHA256="$XRAY_AMD64_SHA"
NEXORA_TUNNEL_XRAY_ARM64_BINARY_URL="https://example.invalid/xray/Xray-linux-arm64-v8a.zip"
NEXORA_TUNNEL_XRAY_ARM64_SHA256="$XRAY_ARM64_SHA"
NEXORA_TUNNEL_HYSTERIA2_AMD64_BINARY_URL="https://example.invalid/hysteria2/hysteria-linux-amd64"
NEXORA_TUNNEL_HYSTERIA2_AMD64_SHA256="$HYSTERIA2_AMD64_SHA"
NEXORA_TUNNEL_HYSTERIA2_ARM64_BINARY_URL="https://example.invalid/hysteria2/hysteria-linux-arm64"
NEXORA_TUNNEL_HYSTERIA2_ARM64_SHA256="$HYSTERIA2_ARM64_SHA"
NEXORA_TUNNEL_SINGBOX_BINARY_URL="https://example.invalid/sing-box/sing-box_1.12.22_linux_amd64.deb"
NEXORA_TUNNEL_SINGBOX_SHA256="$SINGBOX_AMD64_SHA"
NEXORA_TUNNEL_SINGBOX_ARM64_BINARY_URL="https://example.invalid/sing-box/sing-box_1.12.22_linux_arm64.deb"
NEXORA_TUNNEL_SINGBOX_ARM64_SHA256="$SINGBOX_ARM64_SHA"
NEXORA_TUNNEL_ZIVPN_AMD64_BINARY_URL="https://example.invalid/zivpn/udp-zivpn-linux-amd64"
NEXORA_TUNNEL_ZIVPN_AMD64_SHA256="$ZIVPN_AMD64_SHA"
NEXORA_TUNNEL_ZIVPN_ARM64_BINARY_URL="https://example.invalid/zivpn/udp-zivpn-linux-arm64"
NEXORA_TUNNEL_ZIVPN_ARM64_SHA256="$ZIVPN_ARM64_SHA"
NEXORA_TUNNEL_SLOWDNS_BINARY_URL="$SLOWDNS_URL"
NEXORA_TUNNEL_SLOWDNS_SHA256="$SLOWDNS_SHA"
NEXORA_TUNNEL_UDP_CUSTOM_BINARY_URL="$UDPCUSTOM_URL"
NEXORA_TUNNEL_UDP_CUSTOM_SHA256="$UDPCUSTOM_SHA"
EOF

BUILDER="$OVERLAY/scripts/build-update-manifest.sh"
build_with_lock() {
  local out="$1"
  SOURCE_DATE_EPOCH=1796000000 bash "$BUILDER" \
    --tag v1.2.0 --channel stable --version 1.2.0 \
    --installer "$TEST_TMP/install.sh" \
    --framework "$TEST_TMP/framework.tar.gz" \
    --private-key "$TEST_TMP/private.pem" \
    --public-key "$TEST_TMP/public.pem" \
    --versions-env "$OVERLAY/config/versions.env" \
    --component-lock "$TEST_TMP/component-lock.env" \
    --out "$out"
}

# El validador de esquema de lib/update.sh, con `die` como stub.
die() { printf 'DIE: %s\n' "$*" >&2; exit 1; }
export NEXORA_TUNNEL_UPDATE_CHANNEL=stable
# shellcheck disable=SC1091
source "$OVERLAY/lib/update.sh"

manifest_value() {
  jq -r "$1" "$OUT/manifest.json"
}

stage build-with-lock
build_with_lock "$OUT" > "$TEST_TMP/build-lock.log" 2>&1
[[ -s "$OUT/manifest.json" ]]
[[ -s "$OUT/manifest.json.sig" ]]
openssl dgst -sha256 -verify "$TEST_TMP/public.pem" \
  -signature "$OUT/manifest.json.sig" "$OUT/manifest.json" >/dev/null
[[ "$(manifest_value '.channel')" == stable ]]
[[ -n "$(manifest_value '.released_at')" ]]

stage schema-validates
update_validate_manifest_schema "$OUT/manifest.json"

stage fourteen-components
[[ "$(manifest_value '.components | keys | sort | join(" ")')" == \
  "badvpn framework hysteria2 installer legacy-runtime menu sing-box slipstream slowdns ssh udp-custom webmin xray zivpn" ]]

stage installer-framework-shape
[[ "$(manifest_value '.components.installer.version')" == 1.2.0 ]]
[[ "$(manifest_value '.components.installer.artifacts.all.sha256')" == "$INSTALLER_SHA" ]]
[[ "$(manifest_value '.components.framework.version')" == 1.2.0 ]]
[[ "$(manifest_value '.components.framework.artifacts.all.sha256')" == "$FRAMEWORK_SHA" ]]

stage binary-components-shape
[[ "$(manifest_value '.components.xray.version')" == v26.3.27 ]]
[[ "$(manifest_value '.components.xray.artifacts.amd64.url')" == https://example.invalid/xray/Xray-linux-64.zip ]]
[[ "$(manifest_value '.components.xray.artifacts.amd64.sha256')" == "$XRAY_AMD64_SHA" ]]
[[ "$(manifest_value '.components.xray.artifacts.arm64.sha256')" == "$XRAY_ARM64_SHA" ]]
[[ "$(manifest_value '.components.hysteria2.version')" == app/v2.9.3 ]]
[[ "$(manifest_value '.components.hysteria2.artifacts.amd64.sha256')" == "$HYSTERIA2_AMD64_SHA" ]]
[[ "$(manifest_value '.components.hysteria2.artifacts.arm64.sha256')" == "$HYSTERIA2_ARM64_SHA" ]]
[[ "$(manifest_value '.components."sing-box".version')" == 1.12.22 ]]
[[ "$(manifest_value '.components."sing-box".artifacts.amd64.sha256')" == "$SINGBOX_AMD64_SHA" ]]
[[ "$(manifest_value '.components."sing-box".artifacts.arm64.sha256')" == "$SINGBOX_ARM64_SHA" ]]
[[ "$(manifest_value '.components.zivpn.version')" == 1.4.9 ]]
[[ "$(manifest_value '.components.zivpn.artifacts.amd64.sha256')" == "$ZIVPN_AMD64_SHA" ]]
[[ "$(manifest_value '.components.zivpn.artifacts.arm64.sha256')" == "$ZIVPN_ARM64_SHA" ]]
# slowdns: un único binario para todas las arquitecturas.
[[ "$(manifest_value '.components.slowdns.version')" == "$SLOWDNS_REF" ]]
[[ "$(manifest_value '.components.slowdns.artifacts.all.url')" == "$SLOWDNS_URL" ]]
[[ "$(manifest_value '.components.slowdns.artifacts.all.sha256')" == "$SLOWDNS_SHA" ]]
# udp-custom: solo amd64.
[[ "$(manifest_value '.components."udp-custom".version')" == "$UDPCUSTOM_REF" ]]
[[ "$(manifest_value '.components."udp-custom".artifacts.amd64.sha256')" == "$UDPCUSTOM_SHA" ]]
[[ "$(manifest_value '.components."udp-custom".artifacts | has("arm64")')" == false ]]

stage ref-components-shape
[[ "$(manifest_value '.components.badvpn.version')" == 1.999.130 ]]
[[ "$(manifest_value '.components.badvpn.ref')" == 1.999.130 ]]
[[ "$(manifest_value '.components.badvpn | has("artifacts")')" == false ]]
[[ "$(manifest_value '.components.slipstream.version')" == "$SLIPSTREAM_REF" ]]
[[ "$(manifest_value '.components.slipstream.ref')" == "$SLIPSTREAM_REF" ]]
[[ "$(manifest_value '.components.slipstream | has("artifacts")')" == false ]]

stage apt-and-menu-shape
[[ "$(manifest_value '.components.webmin.version')" == 2.111 ]]
[[ "$(manifest_value '.components.webmin | has("artifacts")')" == false ]]
[[ "$(manifest_value '.components.webmin | has("ref")')" == false ]]
[[ "$(manifest_value '.components.ssh.version')" == 1.2.0 ]]
[[ "$(manifest_value '.components.ssh | has("artifacts")')" == false ]]
[[ "$(manifest_value '.components.ssh | has("ref")')" == false ]]
[[ "$(manifest_value '.components.menu.version')" == 1.2.0 ]]
[[ "$(manifest_value '.components.menu | has("artifacts")')" == false ]]
[[ "$(manifest_value '.components.menu | has("ref")')" == false ]]

stage legacy-runtime-shape
# Fase 5 del split: la versión es el SHA del install-all.sh saneado en
# modo licensed (config/versions.env: LEGACY_RUNTIME_SHA256), sin
# artefacto ni ref.
[[ "$(manifest_value '.components."legacy-runtime".version')" == "$LEGACY_RUNTIME_SHA256" ]]
[[ "$(manifest_value '.components."legacy-runtime" | has("artifacts")')" == false ]]
[[ "$(manifest_value '.components."legacy-runtime" | has("ref")')" == false ]]
[[ -n "$(manifest_value '.components."legacy-runtime".changelog')" ]]

stage versions-come-from-versions-env
# Si versions.env cambia, el manifiesto debe seguirlo sin tocar el builder:
# se reconstruye con XRAY_VERSION distinto y el manifiesto cambia con él.
sed 's/^XRAY_VERSION=v26.3.27$/XRAY_VERSION=v26.3.28/' \
  "$OVERLAY/config/versions.env" > "$TEST_TMP/versions-bumped.env"
SOURCE_DATE_EPOCH=1796000000 bash "$BUILDER" \
  --tag v1.2.0 --channel stable --version 1.2.0 \
  --installer "$TEST_TMP/install.sh" \
  --framework "$TEST_TMP/framework.tar.gz" \
  --private-key "$TEST_TMP/private.pem" \
  --public-key "$TEST_TMP/public.pem" \
  --versions-env "$TEST_TMP/versions-bumped.env" \
  --component-lock "$TEST_TMP/component-lock.env" \
  --out "$TEST_TMP/out-bumped" > /dev/null 2>&1
[[ "$(jq -r '.components.xray.version' "$TEST_TMP/out-bumped/manifest.json")" == v26.3.28 ]]

stage validator-rejects-bad-manifests
jq '.components.xray.artifacts.amd64.sha256="zzzz"' "$OUT/manifest.json" > "$TEST_TMP/bad-sha.json"
if ( update_validate_manifest_schema "$TEST_TMP/bad-sha.json" ) 2>/dev/null; then
  printf 'el validador aceptó un SHA inválido\n' >&2
  exit 1
fi
jq 'del(.components.ssh.version)' "$OUT/manifest.json" > "$TEST_TMP/no-version.json"
if ( update_validate_manifest_schema "$TEST_TMP/no-version.json" ) 2>/dev/null; then
  printf 'el validador aceptó un componente sin versión\n' >&2
  exit 1
fi
jq '.components.badvpn.ref=123' "$OUT/manifest.json" > "$TEST_TMP/bad-ref.json"
if ( update_validate_manifest_schema "$TEST_TMP/bad-ref.json" ) 2>/dev/null; then
  printf 'el validador aceptó un ref no textual\n' >&2
  exit 1
fi
# Sin artefactos en un componente: válido (esta es la corrección Fase 2).
jq 'del(.components.slowdns.artifacts)' "$OUT/manifest.json" > "$TEST_TMP/no-artifacts.json"
update_validate_manifest_schema "$TEST_TMP/no-artifacts.json"

stage old-validator-needed-the-fix
# El esquema anterior (pre-Fase 2) exigía `.artifacts` en todos los
# componentes: debe rechazar el manifiesto nuevo. Si lo aceptara, la
# corrección del validador no habría hecho falta.
if jq -e '
  type == "object"
  and (.channel | type == "string")
  and (.released_at | type == "string")
  and (.components | type == "object")
  and all(.components[];
    (.version | type == "string" and length > 0)
    and (.artifacts | type == "object")
    and all(.artifacts[];
      (.url | type == "string" and length > 0)
      and (.sha256 | type == "string" and test("^[A-Fa-f0-9]{64}$"))
    )
  )
' "$OUT/manifest.json" >/dev/null 2>&1; then
  printf 'el esquema anterior aceptó el manifiesto nuevo; la corrección no era necesaria\n' >&2
  exit 1
fi

stage builder-fails-closed
# Lock incompleto (falta una clave).
grep -v NEXORA_TUNNEL_XRAY_AMD64_SHA256 "$TEST_TMP/component-lock.env" > "$TEST_TMP/lock-incomplete.env"
if SOURCE_DATE_EPOCH=1796000000 bash "$BUILDER" \
  --tag v1.2.0 --channel stable --version 1.2.0 \
  --installer "$TEST_TMP/install.sh" --framework "$TEST_TMP/framework.tar.gz" \
  --private-key "$TEST_TMP/private.pem" --public-key "$TEST_TMP/public.pem" \
  --versions-env "$OVERLAY/config/versions.env" \
  --component-lock "$TEST_TMP/lock-incomplete.env" \
  --out "$TEST_TMP/out-fail" > /dev/null 2>&1; then
  printf 'el builder aceptó un lock incompleto\n' >&2
  exit 1
fi
# Lock de otro ref (la URL de slowdns no corresponde a versions.env).
sed "s|${SLOWDNS_REF}|0000000000000000000000000000000000000000|" \
  "$TEST_TMP/component-lock.env" > "$TEST_TMP/lock-other-ref.env"
if SOURCE_DATE_EPOCH=1796000000 bash "$BUILDER" \
  --tag v1.2.0 --channel stable --version 1.2.0 \
  --installer "$TEST_TMP/install.sh" --framework "$TEST_TMP/framework.tar.gz" \
  --private-key "$TEST_TMP/private.pem" --public-key "$TEST_TMP/public.pem" \
  --versions-env "$OVERLAY/config/versions.env" \
  --component-lock "$TEST_TMP/lock-other-ref.env" \
  --out "$TEST_TMP/out-fail" > /dev/null 2>&1; then
  printf 'el builder aceptó un lock de otro ref\n' >&2
  exit 1
fi
# FRAMEWORK_VERSION distinto de --version.
sed 's/^FRAMEWORK_VERSION=1.2.0$/FRAMEWORK_VERSION=9.9.9/' \
  "$OVERLAY/config/versions.env" > "$TEST_TMP/versions-mismatch.env"
if SOURCE_DATE_EPOCH=1796000000 bash "$BUILDER" \
  --tag v1.2.0 --channel stable --version 1.2.0 \
  --installer "$TEST_TMP/install.sh" --framework "$TEST_TMP/framework.tar.gz" \
  --private-key "$TEST_TMP/private.pem" --public-key "$TEST_TMP/public.pem" \
  --versions-env "$TEST_TMP/versions-mismatch.env" \
  --component-lock "$TEST_TMP/component-lock.env" \
  --out "$TEST_TMP/out-fail" > /dev/null 2>&1; then
  printf 'el builder aceptó FRAMEWORK_VERSION distinto de --version\n' >&2
  exit 1
fi

stage build-without-lock-stub-curl
# `curl` falso: sirve los metadatos de release de GitHub y el contenido
# raw enlatados; cualquier otra URL falla ruidosamente.
mkdir -p "$TEST_TMP/fixtures"
release_fixture() {
  local repo="$1" tag="$2" asset_amd64="$3" asset_arm64="$4"
  local sha_amd64="$5" sha_arm64="$6" file="$7"
  jq -n \
    --arg a64 "$asset_amd64" --arg a64sha "$sha_amd64" \
    --arg aarm "$asset_arm64" --arg aarmsha "$sha_arm64" \
    --arg repo "$repo" --arg tag "$tag" \
    '{assets: [
      {name: $a64, browser_download_url: ("https://github.com/" + $repo + "/releases/download/" + $tag + "/" + $a64), digest: ("sha256:" + $a64sha)},
      {name: $aarm, browser_download_url: ("https://github.com/" + $repo + "/releases/download/" + $tag + "/" + $aarm), digest: ("sha256:" + $aarmsha)}
    ]}' > "$file"
}
# ZiVPN no publica digest en la API (verificado en vivo): su fixture no
# trae `digest` y el builder lo resuelve descargando el asset.
release_fixture_no_digest() {
  local repo="$1" tag="$2" asset_amd64="$3" asset_arm64="$4" file="$5"
  jq -n \
    --arg a64 "$asset_amd64" --arg aarm "$asset_arm64" \
    --arg repo "$repo" --arg tag "$tag" \
    '{assets: [
      {name: $a64, browser_download_url: ("https://github.com/" + $repo + "/releases/download/" + $tag + "/" + $a64)},
      {name: $aarm, browser_download_url: ("https://github.com/" + $repo + "/releases/download/" + $tag + "/" + $aarm)}
    ]}' > "$file"
}
release_fixture XTLS/Xray-core v26.3.27 Xray-linux-64.zip Xray-linux-arm64-v8a.zip \
  "$XRAY_AMD64_SHA" "$XRAY_ARM64_SHA" "$TEST_TMP/fixtures/xray.json"
release_fixture apernet/hysteria app/v2.9.3 hysteria-linux-amd64 hysteria-linux-arm64 \
  "$HYSTERIA2_AMD64_SHA" "$HYSTERIA2_ARM64_SHA" "$TEST_TMP/fixtures/hysteria2.json"
release_fixture SagerNet/sing-box v1.12.22 sing-box_1.12.22_linux_amd64.deb sing-box_1.12.22_linux_arm64.deb \
  "$SINGBOX_AMD64_SHA" "$SINGBOX_ARM64_SHA" "$TEST_TMP/fixtures/sing-box.json"
release_fixture_no_digest zahidbd2/udp-zivpn udp-zivpn_1.4.9 udp-zivpn-linux-amd64 udp-zivpn-linux-arm64 \
  "$TEST_TMP/fixtures/zivpn.json"
SLOWDNS_RAW_SHA="$(printf 'stub-sldns-server\n' | sha256sum | awk '{print tolower($1)}')"
UDPCUSTOM_RAW_SHA="$(printf 'stub-udp-custom\n' | sha256sum | awk '{print tolower($1)}')"
ZIVPN_AMD64_RAW_SHA="$(printf 'stub-zivpn-amd64\n' | sha256sum | awk '{print tolower($1)}')"
ZIVPN_ARM64_RAW_SHA="$(printf 'stub-zivpn-arm64\n' | sha256sum | awk '{print tolower($1)}')"
cat > "$STUB_BIN/curl" <<EOF
#!/usr/bin/env bash
# curl falso solo para este test: responde a la API de GitHub y a las
# URLs raw con contenido enlatado; lo demás falla.
FIXTURES="$TEST_TMP/fixtures"
url=""
out=""
prev=""
for a in "\$@"; do
  if [[ "\$prev" == "-o" ]]; then out="\$a"; fi
  case "\$a" in https://*) url="\$a" ;; esac
  prev="\$a"
done
case "\$url" in
  *api.github.com/repos/XTLS/Xray-core/releases/tags/v26.3.27*)
    cat "\$FIXTURES/xray.json" ;;
  *api.github.com/repos/apernet/hysteria/releases/tags/app/v2.9.3*)
    cat "\$FIXTURES/hysteria2.json" ;;
  *api.github.com/repos/SagerNet/sing-box/releases/tags/v1.12.22*)
    cat "\$FIXTURES/sing-box.json" ;;
  *api.github.com/repos/zahidbd2/udp-zivpn/releases/tags/udp-zivpn_1.4.9*)
    cat "\$FIXTURES/zivpn.json" ;;
  *raw.githubusercontent.com/fisabiliyusri/SLDNS/*/slowdns/sldns-server)
    printf 'stub-sldns-server\n' > "\$out" ;;
  *raw.githubusercontent.com/mahpud896/UDP-Custom/*/bin/udp-custom-linux-amd64)
    printf 'stub-udp-custom\n' > "\$out" ;;
  *github.com/zahidbd2/udp-zivpn/releases/download/udp-zivpn_1.4.9/udp-zivpn-linux-amd64)
    printf 'stub-zivpn-amd64\n' > "\$out" ;;
  *github.com/zahidbd2/udp-zivpn/releases/download/udp-zivpn_1.4.9/udp-zivpn-linux-arm64)
    printf 'stub-zivpn-arm64\n' > "\$out" ;;
  *)
    printf 'stub curl: URL no esperada: %s\n' "\$url" >&2
    exit 1 ;;
esac
EOF
chmod +x "$STUB_BIN/curl"
OUT_NOLOCK="$TEST_TMP/out-nolock"
mkdir -p "$OUT_NOLOCK"
PATH="$STUB_BIN:$PATH" SOURCE_DATE_EPOCH=1796000000 bash "$BUILDER" \
  --tag v1.2.0 --channel stable --version 1.2.0 \
  --installer "$TEST_TMP/install.sh" \
  --framework "$TEST_TMP/framework.tar.gz" \
  --private-key "$TEST_TMP/private.pem" \
  --public-key "$TEST_TMP/public.pem" \
  --versions-env "$OVERLAY/config/versions.env" \
  --no-lock \
  --out "$OUT_NOLOCK" > "$TEST_TMP/build-nolock.log" 2>&1
grep -q 'sin component-lock' "$TEST_TMP/build-nolock.log"
# Los SHA de los releases vienen del digest de la API; los raw y ZiVPN,
# del contenido descargado (aquí, enlatado; ZiVPN no publica digest).
[[ "$(jq -r '.components.xray.artifacts.amd64.sha256' "$OUT_NOLOCK/manifest.json")" == "$XRAY_AMD64_SHA" ]]
[[ "$(jq -r '.components.xray.artifacts.arm64.sha256' "$OUT_NOLOCK/manifest.json")" == "$XRAY_ARM64_SHA" ]]
[[ "$(jq -r '.components.hysteria2.artifacts.amd64.sha256' "$OUT_NOLOCK/manifest.json")" == "$HYSTERIA2_AMD64_SHA" ]]
[[ "$(jq -r '.components."sing-box".artifacts.arm64.sha256' "$OUT_NOLOCK/manifest.json")" == "$SINGBOX_ARM64_SHA" ]]
[[ "$(jq -r '.components.zivpn.artifacts.amd64.sha256' "$OUT_NOLOCK/manifest.json")" == "$ZIVPN_AMD64_RAW_SHA" ]]
[[ "$(jq -r '.components.zivpn.artifacts.arm64.sha256' "$OUT_NOLOCK/manifest.json")" == "$ZIVPN_ARM64_RAW_SHA" ]]
[[ "$(jq -r '.components.slowdns.artifacts.all.sha256' "$OUT_NOLOCK/manifest.json")" == "$SLOWDNS_RAW_SHA" ]]
[[ "$(jq -r '.components."udp-custom".artifacts.amd64.sha256' "$OUT_NOLOCK/manifest.json")" == "$UDPCUSTOM_RAW_SHA" ]]
[[ "$(jq -r '.components.xray.artifacts.amd64.url' "$OUT_NOLOCK/manifest.json")" == \
  https://github.com/XTLS/Xray-core/releases/download/v26.3.27/Xray-linux-64.zip ]]
export NEXORA_TUNNEL_UPDATE_CHANNEL=stable
update_validate_manifest_schema "$OUT_NOLOCK/manifest.json"

printf 'build-manifest tests: ok\n'
