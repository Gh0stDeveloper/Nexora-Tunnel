#!/usr/bin/env bash
# Fase 1: con NEXORA_TUNNEL_FORCE=1, xray_install NUNCA sobrescribe una
# /etc/xray/config.json viva con la plantilla vacía (bug PLAN.md §2.2:
# modules/xray.sh:290 @3feab935 incluía `|| "${NEXORA_TUNNEL_FORCE:-0}" == 1`).
#
# Entorno 100 % simulado: la plantilla se lee del árbol real
# (templates/xray/config.json) y /etc/xray se redirige a un temporal.
# xray_install usa la ruta /etc/xray/config.json literal (no parametrizable),
# así que el test ejecuta el bloque de instalación de la plantilla EXTRAÍDO
# VERBATIM del modules/xray.sh entregado (entre su `if` y su `fi`), con la
# única sustitución de ese literal por la ruta simulada; el resto del bloque
# (incluido el `install` y la guarda) es el código entregado, no una copia.
set -Eeuo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
TMP="$(mktemp -d /tmp/nexora-tunnel-xray-force-test.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

stage() { printf 'TEST: %s\n' "$1"; }

# --- Comprobación estática del archivo entregado ---------------------------
stage static-guard
grep -Fq 'if [[ ! -s /etc/xray/config.json ]]; then' "$ROOT/modules/xray.sh"
# La única mención permitida es el comentario que documenta la corrección:
# ninguna línea de código puede leer NEXORA_TUNNEL_FORCE.
if grep -F 'NEXORA_TUNNEL_FORCE' "$ROOT/modules/xray.sh" | grep -vq '^\s*#'; then
  printf 'modules/xray.sh todavía usa NEXORA_TUNNEL_FORCE en código\n' >&2
  exit 1
fi

# --- Raíz simulada ----------------------------------------------------------
export NEXORA_TUNNEL_ROOT="$TMP/fake-root"
mkdir -p "$NEXORA_TUNNEL_ROOT/templates/xray" "$TMP/fake-etc/xray"
cp "$ROOT/templates/xray/config.json" "$NEXORA_TUNNEL_ROOT/templates/xray/config.json"
export NEXORA_TUNNEL_DRY_RUN=0
export NEXORA_TUNNEL_FORCE=1
fake_config="$TMP/fake-etc/xray/config.json"

# `install` simulado: registra cada llamada y copia solo dentro de $TMP.
install() {
  printf 'install %s\n' "$*" >> "$TMP/install.log"
  local arg skip_next=0 operands=()
  for arg in "$@"; do
    if ((skip_next == 1)); then skip_next=0; continue; fi
    case "$arg" in
      -m) skip_next=1 ;;
      -*) continue ;;
      *) operands+=("$arg") ;;
    esac
  done
  ((${#operands[@]} == 2)) || { printf 'stub install: operandos inesperados: %s\n' "$*" >&2; return 1; }
  case "${operands[1]}" in
    "$TMP"/*) : ;;
    *) printf 'stub install: destino fuera del temporal: %s\n' "${operands[1]}" >&2; return 1 ;;
  esac
  mkdir -p "$(dirname "${operands[1]}")"
  cp -- "${operands[0]}" "${operands[1]}"
}

# El archivo entregado debe cargar sin errores (solo define funciones).
# shellcheck disable=SC1091
source "$ROOT/modules/xray.sh"

# Extrae verbatim el bloque de instalación de la plantilla de xray_install.
awk '/^  if \[\[ ! -s \/etc\/xray\/config.json \]\]; then$/ {flag=1} flag {print} /^  fi$/ && flag {exit}' \
  "$ROOT/modules/xray.sh" > "$TMP/template-block.sh"
[[ -s "$TMP/template-block.sh" ]]
grep -Fq 'if [[ ! -s /etc/xray/config.json ]]; then' "$TMP/template-block.sh"
# El patrón del grep siguiente es literal: se busca el texto $NEXORA_TUNNEL_ROOT.
# shellcheck disable=SC2016
grep -Fq 'install -m 600 "$NEXORA_TUNNEL_ROOT/templates/xray/config.json" /etc/xray/config.json' "$TMP/template-block.sh"
# Única sustitución: el literal de la ruta viva por la ruta simulada.
sed -i "s|/etc/xray/config.json|$fake_config|g" "$TMP/template-block.sh"
bash -n "$TMP/template-block.sh"

seed_live_config() {
  cat > "$fake_config" <<'JSON'
{"inbounds":[{"tag":"vless-tls-dispatcher","protocol":"vless","settings":{"clients":[{"id":"11111111-2222-4333-8444-555555555555","email":"alice"},{"id":"aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee","email":"bob"}]}}]}
JSON
}

# --- Caso A: FORCE=1 con config viva -> las cuentas sobreviven --------------
stage force-keeps-live-config
seed_live_config
: > "$TMP/install.log"
# shellcheck disable=SC1091
source "$TMP/template-block.sh"
grep -Fq '"email":"alice"' "$fake_config"
grep -Fq '"email":"bob"' "$fake_config"
if grep -Fq "$fake_config" "$TMP/install.log"; then
  printf 'la plantilla se instaló sobre la config viva con FORCE=1\n' >&2
  exit 1
fi

# --- Caso B: FORCE=1 sin config -> la plantilla sí se instala ---------------
stage force-installs-template-when-missing
rm -f "$fake_config"
: > "$TMP/install.log"
# shellcheck disable=SC1091
source "$TMP/template-block.sh"
[[ -s "$fake_config" ]]
cmp -s "$fake_config" "$NEXORA_TUNNEL_ROOT/templates/xray/config.json"
grep -Fq "$fake_config" "$TMP/install.log"

# --- Caso C: config viva pero VACÍA (0 bytes) -> la plantilla sí se instala --
stage force-installs-template-when-empty
: > "$fake_config"
: > "$TMP/install.log"
# shellcheck disable=SC1091
source "$TMP/template-block.sh"
[[ -s "$fake_config" ]]
cmp -s "$fake_config" "$NEXORA_TUNNEL_ROOT/templates/xray/config.json"

# --- Caso D: sin FORCE, con config viva -> las cuentas sobreviven -----------
stage no-force-keeps-live-config
export NEXORA_TUNNEL_FORCE=0
seed_live_config
: > "$TMP/install.log"
# shellcheck disable=SC1091
source "$TMP/template-block.sh"
grep -Fq '"email":"alice"' "$fake_config"
grep -Fq '"email":"bob"' "$fake_config"
if grep -Fq "$fake_config" "$TMP/install.log"; then
  printf 'la plantilla se instaló sobre la config viva sin FORCE\n' >&2
  exit 1
fi

printf 'xray force fix: ok\n'
