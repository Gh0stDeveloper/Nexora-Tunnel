#!/usr/bin/env bash
# Genera el manifiesto firmado de actualización (manifest.json + .sig) con los
# artefactos "installer" (install.sh del release) y "framework" (tarball del
# release). Lo usa .github/workflows/publish-update-manifest.yml; también
# puede correrse a mano para un release. Falla cerrado si falta la clave
# privada, si la clave pública no coincide con ella o si algún artefacto
# falta o no tiene SHA-256 válido. La clave privada NUNCA se escribe en el
# repositorio: en CI llega por el secreto HEXTUNNEL_UPDATE_SIGNING_KEY.
set -Eeuo pipefail
umask 077

usage() {
  cat <<'EOF'
Uso:
  build-update-manifest.sh --tag v1.0.0 --channel stable --version 1.0.0 \
    --installer install.sh --framework dist/hextunnel-1.0.0.tar.gz \
    --private-key /tmp/update-private.pem \
    --public-key config/update-public.pem --out dist

Opciones:
  --tag           Tag del release (vX.Y.Z[-sufijo]); las URLs de los
                  artefactos apuntan a releases/download/<tag>/.
  --channel       stable | testing. Un tag con sufijo (-rc, -beta, -alpha)
                  exige testing; un tag sin sufijo exige stable.
  --version       Versión del release (contenido de VERSION).
  --installer     Ruta al install.sh del release.
  --framework     Ruta al tarball del release (scripts/build-release.sh).
  --private-key   Clave privada RSA/EC para firmar (PEM, no se copia).
  --public-key    Clave pública fijada (config/update-public.pem).
  --out           Directorio donde escribir manifest.json y .sig.
  --repo          Repositorio GitHub (por defecto Gh0stDeveloper/Porno-OS).
  --base-url      Base de las URLs de los artefactos (por defecto
                  https://github.com/<repo>/releases/download/<tag>).
                  Solo para pruebas locales con un servidor loopback.
EOF
}

manifest_error() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

TAG=""
CHANNEL=""
VERSION=""
INSTALLER=""
FRAMEWORK=""
PRIVATE_KEY=""
PUBLIC_KEY=""
OUT=""
REPO="Gh0stDeveloper/Porno-OS"
BASE_URL_OVERRIDE=""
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
command -v jq >/dev/null 2>&1 || manifest_error "Falta jq."
command -v openssl >/dev/null 2>&1 || manifest_error "Falta openssl."

# La clave pública debe ser la pareja de la privada: si no coinciden, el
# manifiesto que se publique no lo verificaría ningún equipo.
WORK="$(mktemp -d /tmp/hextunnel-manifest.XXXXXX)"
trap 'rm -rf "${WORK:-}"' EXIT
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
  '{
    channel: $channel,
    released_at: $released_at,
    components: {
      installer: {
        version: $version,
        changelog: ("Hex Tunnel " + $version),
        artifacts: { all: { url: $installer_url, sha256: $installer_sha } }
      },
      framework: {
        version: $version,
        changelog: ("Hex Tunnel " + $version),
        artifacts: { all: { url: $framework_url, sha256: $framework_sha } }
      }
    }
  }' > "$MANIFEST"

# El esquema es el mismo que valida lib/update.sh: la URL solo debe ser una
# cadena no vacía. El esquema (https, o http loopback solo con
# HEXTUNNEL_UPDATE_ALLOW_HTTP_LOOPBACK=1) lo impone el cliente en
# update_validate_url al descargar; el constructor no lo re-impone aquí
# porque --base-url existe justo para pruebas locales por loopback.
jq -e '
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
' "$MANIFEST" >/dev/null || manifest_error "El manifiesto generado no cumple el esquema."

openssl dgst -sha256 -sign "$PRIVATE_KEY" -out "$MANIFEST.sig" "$MANIFEST"
openssl dgst -sha256 -verify "$PUBLIC_KEY" \
  -signature "$MANIFEST.sig" "$MANIFEST" >/dev/null \
  || manifest_error "La firma del manifiesto no verifica con la clave pública."

chmod 644 "$MANIFEST" "$MANIFEST.sig"
printf 'Manifiesto: %s\n' "$MANIFEST"
printf 'Firma: %s\n' "$MANIFEST.sig"
printf 'Canal: %s, versión: %s, tag: %s\n' "$CHANNEL" "$VERSION" "$TAG"
printf 'installer: %s\n  sha256: %s\n' "$BASE_URL/$INSTALLER_NAME" "$INSTALLER_SHA"
printf 'framework: %s\n  sha256: %s\n' "$BASE_URL/$FRAMEWORK_NAME" "$FRAMEWORK_SHA"
