#!/usr/bin/env bash
# tests/unit/test-versions-pins.sh — config/versions.env es la única
# fuente de verdad (PLAN.md §3.2): ningún pin de versión puede quedar
# suelto en modules/ ni lib/ con un valor distinto del de versions.env.
#
# Comprueba, para cada pin:
#   1. que cada valor predeterminado `${VAR:-<pin>}` de modules/ y
#      lib/ es igual al pin de versions.env, y
#   2. que el literal del pin no aparece en ningún otro archivo de
#      modules/ + lib/ + scripts/ (sin pins sueltos ni duplicados).
# legacy/install-all.sh está CONGELADO: sus pins solo se comparan en
# modo informativo (nunca hacen fallar el test) y se listan las
# discrepancias conocidas.
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"

stage() { printf 'TEST: %s\n' "$1"; }

[[ -f "$ROOT/config/versions.env" ]] || { printf 'falta config/versions.env\n' >&2; exit 1; }
# shellcheck disable=SC1091
source "$ROOT/config/versions.env"
[[ -n "${FRAMEWORK_VERSION:-}" && -n "${XRAY_VERSION:-}" \
  && -n "${HYSTERIA2_VERSION:-}" && -n "${SINGBOX_VERSION:-}" \
  && -n "${ZIVPN_VERSION:-}" && -n "${SLOWDNS_REF:-}" \
  && -n "${UDPCUSTOM_REF:-}" && -n "${BADVPN_TAG:-}" \
  && -n "${SLIPSTREAM_REF:-}" && -n "${WEBMIN_VERSION:-}" \
  && -n "${LEGACY_RUNTIME_SHA256:-}" ]]

# pin_default <archivo> <variable> <esperado>: el valor predeterminado
# `${VAR:-<valor>}` del archivo debe ser exactamente el esperado.
pin_default() {
  local file="$1" var="$2" expected="$3" found
  found="$(grep -E -o -m1 "${var}:-[A-Za-z0-9._/-]+" -- "$ROOT/$file" 2>/dev/null || true)"
  [[ -n "$found" ]] || { printf '%s: no fija %s\n' "$file" "$var" >&2; exit 1; }
  found="${found#*\:-}"
  found="${found%\}}"
  [[ "$found" == "$expected" ]] || {
    printf '%s: %s=%s, versions.env dice %s\n' "$file" "$var" "$found" "$expected" >&2
    exit 1
  }
}

# pin_files_only <literal> <archivos esperados...>: el literal solo puede
# aparecer en esos archivos de modules/ + lib/ + scripts/ (y en
# config/versions.env, que es su casa).
pin_files_only() {
  local literal="$1"; shift
  local expected="$*" found file
  found="$(grep -r -l -F -- "$literal" "$ROOT/modules" "$ROOT/lib" "$ROOT/scripts" 2>/dev/null \
    | sed "s|^$ROOT/||" | sort | tr '\n' ' ' | sed 's/ $//' || true)"
  [[ "$found" == "$expected" ]] || {
    printf 'el pin %s aparece en: [%s], se esperaba solo en: [%s]\n' "$literal" "$found" "$expected" >&2
    exit 1
  }
}

stage xray
pin_default modules/xray.sh NEXORA_TUNNEL_XRAY_VERSION "$XRAY_VERSION"
pin_default lib/install-runtime.sh NEXORA_TUNNEL_XRAY_VERSION "$XRAY_VERSION"
# lib/versions.sh menciona v26.3.27 solo en el comentario de ejemplo de
# versions_normalize y lib/account-runtime-guards.sh solo en el comentario
# ACC-L4 (ninguno es un pin); se listan para que el control siga siendo
# estricto si aparece en otro archivo.
pin_files_only "$XRAY_VERSION" "lib/account-runtime-guards.sh lib/install-runtime.sh lib/versions.sh modules/xray.sh"

stage hysteria2
pin_default modules/hysteria2.sh NEXORA_TUNNEL_HYSTERIA2_VERSION "$HYSTERIA2_VERSION"
pin_default lib/install-runtime.sh NEXORA_TUNNEL_HYSTERIA2_VERSION "$HYSTERIA2_VERSION"
# Igual que xray: lib/versions.sh solo lo menciona en el comentario de
# ejemplo de versions_normalize.
pin_files_only "$HYSTERIA2_VERSION" "lib/install-runtime.sh lib/versions.sh modules/hysteria2.sh"

stage sing-box
pin_default modules/hysteria.sh NEXORA_TUNNEL_SINGBOX_VERSION "$SINGBOX_VERSION"
pin_default lib/install-runtime.sh NEXORA_TUNNEL_SINGBOX_VERSION "$SINGBOX_VERSION"
pin_files_only "$SINGBOX_VERSION" "lib/install-runtime.sh modules/hysteria.sh"

stage zivpn
# El pin de versions.env es la versión (1.4.9); el código usa el tag
# del release (udp-zivpn_1.4.9) como valor predeterminado.
pin_default modules/zivpn.sh NEXORA_TUNNEL_ZIVPN_VERSION "udp-zivpn_${ZIVPN_VERSION}"
pin_default lib/install-runtime.sh NEXORA_TUNNEL_ZIVPN_VERSION "udp-zivpn_${ZIVPN_VERSION}"
pin_files_only "udp-zivpn_${ZIVPN_VERSION}" "lib/install-runtime.sh modules/zivpn.sh"

stage slowdns
pin_default modules/slowdns.sh NEXORA_TUNNEL_SLOWDNS_REF "$SLOWDNS_REF"
pin_files_only "$SLOWDNS_REF" "modules/slowdns.sh"

stage udp-custom
pin_default modules/udp-custom.sh NEXORA_TUNNEL_UDP_CUSTOM_REF "$UDPCUSTOM_REF"
pin_files_only "$UDPCUSTOM_REF" "modules/udp-custom.sh"

stage badvpn
pin_default modules/udp-custom.sh NEXORA_TUNNEL_BADVPN_REF "$BADVPN_TAG"
pin_files_only "$BADVPN_TAG" "modules/udp-custom.sh"

stage slipstream
pin_default modules/slipstream.sh NEXORA_TUNNEL_SLIPSTREAM_COMMIT "$SLIPSTREAM_REF"
pin_files_only "$SLIPSTREAM_REF" "modules/slipstream.sh"

stage legacy-runtime
# Fase 5 del split: el SHA del instalador saneado vive solo en
# versions.env (lo leen el builder y lib/versions.sh por su clave, nunca
# como literal).
[[ "$LEGACY_RUNTIME_SHA256" =~ ^[0-9a-f]{64}$ ]]
pin_files_only "$LEGACY_RUNTIME_SHA256" ""

stage webmin-and-framework
# Webmin moderno se actualiza por apt y no fija versión en el código:
# el pin vive solo en versions.env (y en el legacy, informativo abajo).
# scripts/prepare-legacy-runtime.sh lo trae en la regla del sanitizador
# que casa la línea webmin del legacy (no es un pin que instale nada) y
# lib/versions.sh solo lo menciona en el comentario de la corrección
# registry-first de la Fase 3 (tampoco es un pin).
pin_files_only "$WEBMIN_VERSION" "lib/versions.sh scripts/prepare-legacy-runtime.sh"
[[ "$FRAMEWORK_VERSION" == "$(tr -d '\r\n' < "$ROOT/VERSION")" ]] \
  || { printf 'FRAMEWORK_VERSION (%s) no es igual a VERSION (%s)\n' \
    "$FRAMEWORK_VERSION" "$(tr -d '\r\n' < "$ROOT/VERSION")" >&2; exit 1; }

stage scripts-no-hardcoded-pins
# Los scripts de resolución y manifiesto leen versions.env: ningún
# literal de pin puede quedar fijado en ellos.
for literal in "$XRAY_VERSION" "$HYSTERIA2_VERSION" "$SINGBOX_VERSION" \
  "udp-zivpn_${ZIVPN_VERSION}" "$SLOWDNS_REF" "$UDPCUSTOM_REF" \
  "$BADVPN_TAG" "$SLIPSTREAM_REF"; do
  if grep -q -F -- "$literal" "$ROOT/scripts/build-update-manifest.sh" \
    "$ROOT/scripts/resolve-component-lock.sh" 2>/dev/null; then
    printf 'pin literal %s fijado a mano en scripts/\n' "$literal" >&2
    exit 1
  fi
done

stage legacy-informative-only
# legacy/install-all.sh está congelado: solo se informa, nunca se falla.
# Discrepancia RESUELTA en la Fase 5 del split (decisión confirmada por
# Pedro 2026-12-01): update_xray_core ya no fija v26.5.9; está alineado
# al pin del framework (v26.3.27) y registra la versión. El bloque
# siguiente es el tripwire: si el pin viejo reaparece, se informa.
legacy_report() {
  local label="$1" pattern="$2"
  if grep -q -F -- "$pattern" "$ROOT/legacy/install-all.sh" "$ROOT/legacy/menu/menu.sh" 2>/dev/null; then
    printf 'LEGACY (informativo): %s presente: %s\n' "$label" "$pattern"
  else
    printf 'LEGACY (informativo): %s NO aparece como literal: %s\n' "$label" "$pattern"
  fi
}
legacy_report "xray" "$XRAY_VERSION"
legacy_report "hysteria2" "$HYSTERIA2_VERSION"
legacy_report "sing-box" "$SINGBOX_VERSION"
legacy_report "zivpn-tag" "udp-zivpn_${ZIVPN_VERSION}"
legacy_report "slowdns-ref" "$SLOWDNS_REF"
legacy_report "udp-custom-ref" "$UDPCUSTOM_REF"
legacy_report "badvpn-tag" "$BADVPN_TAG"
legacy_report "slipstream-ref" "$SLIPSTREAM_REF"
legacy_report "webmin" "$WEBMIN_VERSION"
if grep -q -F 'ver="v26.5.9"' "$ROOT/legacy/menu/menu.sh" 2>/dev/null; then
  printf 'LEGACY (informativo): DISCREPANCIA: update_xray_core volvió a fijar v26.5.9, versions.env fija %s\n' "$XRAY_VERSION"
elif grep -q -F 'ver="v26.3.27"' "$ROOT/legacy/menu/menu.sh" 2>/dev/null; then
  printf 'LEGACY (informativo): update_xray_core alineado a %s (Fase 5)\n' "$XRAY_VERSION"
fi

printf 'versions-pins tests: ok\n'
