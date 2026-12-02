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
# Fase 3: el instalador está partido en legacy/modules/*.sh, listados en
# el manifiesto en orden de ensamblado. La entrada install-all.sh es el
# artefacto ensamblado: NO se concatena (es la salida) y su hash es el
# hash esperado del ensamblado. En modo --check se verifica ese hash y
# que el ensamblado coincide byte a byte con el artefacto; en modo
# escritura NO se pre-verifica (el artefacto en disco es el viejo y va a
# ser sobrescrito): tras regenerar, se actualiza su hash en el manifiesto
# y se vuelve a correr --check. Las entradas bajo menu/ siguen siendo
# archivos de runtime: se verifican, no se concatenan.
# Fase 4: las entradas bajo lib/ (definiciones compartidas, hoy solo
# lib/xray-count.awk) también se verifican y no se concatenan: el
# ensamblador las INYECTA donde el módulo correspondiente lleva la
# directiva `# XRAY-COUNT-AWK-INJECT: legacy/lib/xray-count.awk` (ver el
# paso de expansión tras el bucle). El hash de lib/ ya quedó verificado
# por el bucle antes de expandir, así que una lib cambiada sin actualizar
# el manifiesto falla cerrado antes de tocar el ensamblado.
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

WORK="$(mktemp -d /tmp/nexora-tunnel-build-legacy.XXXXXX)"
trap 'rm -rf "${WORK:-}"' EXIT
ASSEMBLED="$WORK/install-all.sh"
: > "$ASSEMBLED"

count=0
verified=0
saw_installer=0
saw_lib=0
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
  # Fase 3: install-all.sh es el artefacto ensamblado, no un módulo de
  # entrada. En --check su hash se verifica como el resto; en escritura
  # no se pre-verifica: el archivo en disco es el artefacto viejo y va a
  # ser sobrescrito por el ensamblado (su hash se actualiza en el
  # manifiesto tras regenerar y se confirma con --check).
  if [[ "$rel" == "install-all.sh" ]]; then
    saw_installer=1
    if [[ "$CHECK" == 1 ]]; then
      read -r actual _ < <(sha256sum -- "$module")
      if [[ "$actual" != "$expected" ]]; then
        echo "ERROR: manifiesto legacy desactualizado: $rel" >&2
        exit 1
      fi
      verified=$((verified + 1))
    fi
    continue
  fi
  read -r actual _ < <(sha256sum -- "$module")
  if [[ "$actual" != "$expected" ]]; then
    echo "ERROR: manifiesto legacy desactualizado: $rel" >&2
    exit 1
  fi
  verified=$((verified + 1))
  # Fase 2: las entradas bajo menu/ son archivos de runtime (el menú
  # como archivo real). Se verifican contra su hash como el resto, pero
  # NO se concatenan en install-all.sh: el instalador las copia en la
  # caja (cp $NEXORA_TUNNEL_PACKAGE_ROOT/legacy/menu/menu.sh).
  # Fase 4: igual para las entradas bajo lib/ (definiciones compartidas):
  # se verifican, no se concatenan; el paso de expansión tras el bucle
  # inyecta su contenido donde corresponde.
  case "$rel" in
    menu/*) continue ;;
    lib/*) saw_lib=1; continue ;;
  esac
  cat -- "$module" >> "$ASSEMBLED"
  count=$((count + 1))
done < "$MANIFEST"

[[ "$count" -gt 0 ]] || [[ "$saw_installer" == 1 ]] || { echo "ERROR: manifiesto legacy vacío: $MANIFEST" >&2; exit 1; }
[[ "$saw_installer" == 1 ]] || { echo "ERROR: el manifiesto legacy no lista install-all.sh como artefacto ensamblado" >&2; exit 1; }
if [[ "$count" -eq 0 ]]; then
  # Modo Fase 1/2: el manifiesto no lista ningún módulo; el artefacto es
  # su propia fuente (el monolito sin partir). El ensamblado es el propio
  # install-all.sh; en --check su hash ya se verificó arriba.
  cp -- "$LEGACY_DIR/install-all.sh" "$ASSEMBLED"
fi

# Fase 4 — expansión de definiciones compartidas (XRAY_COUNT_AWK).
# El módulo 55-expiry-crons.sh lleva UNA directiva
# `# XRAY-COUNT-AWK-INJECT: legacy/lib/xray-count.awk` entre los
# marcadores `# XRAY-COUNT-AWK-BEGIN/END`; aquí se sustituye por el
# contenido de legacy/lib/xray-count.awk (la definición única). El
# hash de lib/ ya se verificó en el bucle (saw_lib==1), así que la
# expansión usa el contenido aprobado por el manifiesto. Falla cerrado
# si el manifiesto no lista lib/ (árbol anterior a Fase 4: no se
# expande nada, el artefacto es su propia fuente) o si el ensamblado
# no trae exactamente una directiva (módulo sin directiva = instalador
# sin definición; dos o más = duplicado).
if [[ "$saw_lib" == 1 ]]; then
  XRAY_LIB="$LEGACY_DIR/lib/xray-count.awk"
  [[ -r "$XRAY_LIB" ]] || { echo "ERROR: no se puede leer la definición compartida: $XRAY_LIB" >&2; exit 1; }
  EXPANDED="$WORK/install-all-expanded.sh"
  awk -v lib="$XRAY_LIB" '
    /^# XRAY-COUNT-AWK-INJECT: legacy\/lib\/xray-count\.awk$/ {
      inject++
      n = 0
      while ((getline _xl < lib) > 0) { print _xl; n++ }
      if (n == 0) { print "ERROR: definición compartida vacía o ilegible: " lib > "/dev/stderr"; exit 1 }
      close(lib)
      next
    }
    { print }
    END {
      if (inject != 1) { print "ERROR: se esperaba exactamente 1 directiva XRAY-COUNT-AWK-INJECT en el ensamblado, hay " inject+0 > "/dev/stderr"; exit 1 }
    }
  ' "$ASSEMBLED" > "$EXPANDED"
  mv -- "$EXPANDED" "$ASSEMBLED"
fi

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
