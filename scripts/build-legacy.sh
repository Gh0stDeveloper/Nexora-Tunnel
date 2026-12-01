#!/usr/bin/env bash
# scripts/build-legacy.sh — ensambla legacy/install-all.sh desde legacy/manifest.sha256.
#
# Uso: build-legacy.sh [--check] [SALIDA]
#   --check  verifica que el ensamblado en el orden del manifiesto coincide
#            byte a byte con SALIDA, sin escribir nada.
#   SALIDA   destino (por defecto: legacy/install-all.sh del repo).
#
# El manifiesto lista un módulo por línea, en orden de ensamblado, en el
# formato de `sha256sum`: "<sha256>  <ruta relativa al directorio legacy/>".
# Cada módulo se verifica contra su hash antes de concatenarlo; si un
# módulo cambió sin actualizar el manifiesto, el ensamblado falla cerrado
# con "manifiesto legacy desactualizado: <módulo>".
# Fase 1: el manifiesto tenía una sola entrada (el monolito), así que el
# ensamblado reproducía el install-all.sh actual byte a byte; el objetivo
# era probar el pipeline y congelar el estado con la red del hash.
# Fase 2: el instalador sigue siendo una sola entrada y el menú vive como
# archivo real en menu/menu.sh. Las entradas bajo menu/ son archivos de
# runtime: se verifican contra su hash como el resto, pero NO se
# concatenan en install-all.sh (el instalador las copia en la caja).
# Los módulos se concatenan sin marcadores de frontera: cualquier línea
# añadida rompería la identidad byte a byte que exige el plan.
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
LEGACY_DIR="$ROOT/legacy"
MANIFEST="$LEGACY_DIR/manifest.sha256"

CHECK=0
if [[ "${1:-}" == "--check" ]]; then
  CHECK=1
  shift
fi
OUTPUT="${1:-$LEGACY_DIR/install-all.sh}"

[[ -r "$MANIFEST" ]] || { echo "ERROR: no se puede leer el manifiesto legacy: $MANIFEST" >&2; exit 1; }

WORK="$(mktemp -d /tmp/hextunnel-build-legacy.XXXXXX)"
trap 'rm -rf "${WORK:-}"' EXIT
ASSEMBLED="$WORK/install-all.sh"
: > "$ASSEMBLED"

count=0
verified=0
saw_installer=0
while IFS= read -r line || [[ -n "$line" ]]; do
  case "$line" in
    ''|'#'*) continue ;;
  esac
  read -r expected rel extra <<< "$line"
  if [[ ! "$expected" =~ ^[0-9a-f]{64}$ || -z "${rel:-}" || -n "${extra:-}" ]]; then
    echo "ERROR: línea inválida en el manifiesto legacy: $line" >&2
    exit 1
  fi
  case "$rel" in
    /*|*..*) echo "ERROR: ruta fuera de legacy/ en el manifiesto: $rel" >&2; exit 1 ;;
  esac
  module="$LEGACY_DIR/$rel"
  [[ -f "$module" ]] || { echo "ERROR: manifiesto legacy desactualizado: $rel (no existe)" >&2; exit 1; }
  read -r actual _ < <(sha256sum -- "$module")
  if [[ "$actual" != "$expected" ]]; then
    echo "ERROR: manifiesto legacy desactualizado: $rel" >&2
    exit 1
  fi
  verified=$((verified + 1))
  # Fase 2: las entradas bajo menu/ son archivos de runtime (el menú
  # como archivo real). Se verifican contra su hash como el resto, pero
  # NO se concatenan en install-all.sh: el instalador las copia en la
  # caja (cp $HEXTUNNEL_PACKAGE_ROOT/legacy/menu/menu.sh).
  case "$rel" in
    menu/*) continue ;;
  esac
  [[ "$rel" == "install-all.sh" ]] && saw_installer=1
  cat -- "$module" >> "$ASSEMBLED"
  count=$((count + 1))
done < "$MANIFEST"

[[ "$count" -gt 0 ]] || { echo "ERROR: manifiesto legacy vacío: $MANIFEST" >&2; exit 1; }
[[ "$saw_installer" == 1 ]] || { echo "ERROR: el manifiesto legacy no lista install-all.sh como módulo de ensamblado" >&2; exit 1; }

read -r assembled_sha _ < <(sha256sum -- "$ASSEMBLED")
if [[ "$CHECK" == 1 ]]; then
  if cmp -s "$ASSEMBLED" "$OUTPUT"; then
    printf 'legacy ensamblado OK (byte-idéntico): %s (sha256 %s, %s módulo(s), %s archivo(s) legacy verificado(s))\n' "$OUTPUT" "$assembled_sha" "$count" "$verified"
  else
    echo "ERROR: el ensamblado no coincide con $OUTPUT (manifiesto u orden desactualizados)" >&2
    exit 1
  fi
else
  cp -- "$ASSEMBLED" "$OUTPUT"
  chmod 755 "$OUTPUT"
  printf 'legacy ensamblado: %s (sha256 %s, %s módulo(s), %s archivo(s) legacy verificado(s))\n' "$OUTPUT" "$assembled_sha" "$count" "$verified"
fi
