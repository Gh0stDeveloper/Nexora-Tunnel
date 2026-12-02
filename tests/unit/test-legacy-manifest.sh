#!/usr/bin/env bash
# tests/unit/test-legacy-manifest.sh — manifiesto legacy (Fase 3; Fase 4:
# la entrada lib/xray-count.awk se verifica como el resto, no se
# concatena, y el saneador falla cerrado si cambia sin actualizar el
# manifiesto).
#
# Comprueba que:
#   1. legacy/manifest.sha256 existe y `sha256sum -c` lo verifica
#      (hashes == módulos).
#   2. scripts/build-legacy.sh --check reproduce legacy/install-all.sh
#      byte a byte (orden == manifiesto).
#   3. Ningún módulo fuera del manifiesto: si existe legacy/modules/,
#      cada *.sh debe estar listado en el manifiesto; lo mismo para
#      legacy/menu/ (el menú como archivo real, Fase 2) y legacy/lib/
#      (definiciones compartidas, Fase 4).
#   4. El saneador falla cerrado si el monolito cambia sin actualizar el
#      manifiesto, y si falta el manifiesto junto al monolito.
#   5. El saneador falla cerrado si el menú cambia sin actualizar el
#      manifiesto (la misma red cubre menu/menu.sh).
#   6. El saneador falla cerrado si un módulo cambia sin actualizar el
#      manifiesto (la misma red cubre modules/*.sh; Fase 3).
#   8. El saneador falla cerrado si lib/xray-count.awk cambia sin
#      actualizar el manifiesto (misma red, sobre lib/; Fase 4).
set -Eeuo pipefail
umask 077
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
LEGACY="$ROOT/legacy"
MANIFEST="$LEGACY/manifest.sha256"
WORK="$(mktemp -d /tmp/nexora-tunnel-legacy-manifest-test.XXXXXX)"
trap 'rm -rf "${WORK:-}"' EXIT

[[ -r "$MANIFEST" ]] || { echo "falta legacy/manifest.sha256" >&2; exit 1; }

# 1. hashes == módulos (formato sha256sum, rutas relativas a legacy/).
(cd -- "$LEGACY" && sha256sum -c -- "$MANIFEST" >/dev/null) \
  || { echo "hashes del manifiesto legacy no verifican" >&2; exit 1; }

# 2. orden == manifiesto: el ensamblado reproduce install-all.sh.
bash "$ROOT/scripts/build-legacy.sh" --check >/dev/null

# 3. ningún módulo fuera del manifiesto.
if [[ -d "$LEGACY/modules" ]]; then
  while IFS= read -r -d '' module; do
    rel="modules/$(basename -- "$module")"
    awk -v want="$rel" '$1 ~ /^#/ {next} $2 == want {found=1} END {exit !found}' "$MANIFEST" \
      || { echo "módulo fuera del manifiesto: $rel" >&2; exit 1; }
  done < <(find "$LEGACY/modules" -maxdepth 1 -name '*.sh' -type f -print0 | sort -z)
fi
if [[ -d "$LEGACY/menu" ]]; then
  while IFS= read -r -d '' module; do
    rel="menu/$(basename -- "$module")"
    awk -v want="$rel" '$1 ~ /^#/ {next} $2 == want {found=1} END {exit !found}' "$MANIFEST" \
      || { echo "módulo fuera del manifiesto: $rel" >&2; exit 1; }
  done < <(find "$LEGACY/menu" -maxdepth 1 -name '*.sh' -type f -print0 | sort -z)
fi
if [[ -d "$LEGACY/lib" ]]; then
  while IFS= read -r -d '' module; do
    rel="lib/$(basename -- "$module")"
    awk -v want="$rel" '$1 ~ /^#/ {next} $2 == want {found=1} END {exit !found}' "$MANIFEST" \
      || { echo "definición compartida fuera del manifiesto: $rel" >&2; exit 1; }
  done < <(find "$LEGACY/lib" -maxdepth 1 -type f -print0 | sort -z)
fi

# 4. el saneador falla cerrado con el monolito cambiado sin actualizar
#    el manifiesto (mensaje distinto, exit 1, antes del awk).
#    Fase 3: se copia el directorio legacy/ entero (el manifiesto lista
#    también los módulos; copiar solo install-all.sh + manifiesto haría
#    fallar el chequeo por los módulos ausentes, no por el monolito).
mkdir -p "$WORK/legacy-full"
cp -r -- "$LEGACY" "$WORK/legacy-full/"
printf '# cambio sin actualizar el manifiesto\n' >> "$WORK/legacy-full/legacy/install-all.sh"
if bash "$ROOT/scripts/prepare-legacy-runtime.sh" \
    "$WORK/legacy-full/legacy/install-all.sh" "$WORK/out-tampered.sh" beta \
    >"$WORK/tampered.log" 2>&1; then
  echo "el saneador aceptó un monolito con hash distinto al manifiesto" >&2
  exit 1
fi
grep -Fq 'ERROR: manifiesto legacy desactualizado: install-all.sh' "$WORK/tampered.log"

# 5. el saneador falla cerrado si falta el manifiesto junto al monolito
#    (los fixtures de test-legacy-runtime.sh, con otro nombre, no están
#    cubiertos por el manifiesto y siguen exentos).
mkdir -p "$WORK/solo"
cp -- "$LEGACY/install-all.sh" "$WORK/solo/"
if bash "$ROOT/scripts/prepare-legacy-runtime.sh" \
    "$WORK/solo/install-all.sh" "$WORK/out-solo.sh" beta \
    >"$WORK/missing.log" 2>&1; then
  echo "el saneador aceptó un monolito sin manifiesto" >&2
  exit 1
fi
grep -Fq 'ERROR: manifiesto legacy no encontrado' "$WORK/missing.log"

# 6. el saneador falla cerrado si el menú cambia sin actualizar el
#    manifiesto (misma red que el instalador, sobre menu/menu.sh).
mkdir -p "$WORK/legacy-menu"
cp -r -- "$LEGACY" "$WORK/legacy-menu/"
printf '# cambio sin actualizar el manifiesto\n' >> "$WORK/legacy-menu/legacy/menu/menu.sh"
if bash "$ROOT/scripts/prepare-legacy-runtime.sh" \
    "$WORK/legacy-menu/legacy/install-all.sh" "$WORK/out-menu-tampered.sh" beta \
    "$WORK/legacy-menu/legacy/menu/menu.sh" "$WORK/out-menu-tampered-menu.sh" \
    >"$WORK/menu-tampered.log" 2>&1; then
  echo "el saneador aceptó un menú con hash distinto al manifiesto" >&2
  exit 1
fi
grep -Fq 'ERROR: manifiesto legacy desactualizado: menu/menu.sh' "$WORK/menu-tampered.log"

# 7. el saneador falla cerrado si un módulo cambia sin actualizar el
#    manifiesto (misma red que el instalador, sobre modules/*.sh).
mkdir -p "$WORK/legacy-module"
cp -r -- "$LEGACY" "$WORK/legacy-module/"
printf '# cambio sin actualizar el manifiesto\n' >> "$WORK/legacy-module/legacy/modules/80-finishing.sh"
if bash "$ROOT/scripts/prepare-legacy-runtime.sh" \
    "$WORK/legacy-module/legacy/install-all.sh" "$WORK/out-module-tampered.sh" beta \
    "$WORK/legacy-module/legacy/menu/menu.sh" "$WORK/out-module-tampered-menu.sh" \
    >"$WORK/module-tampered.log" 2>&1; then
  echo "el saneador aceptó un módulo con hash distinto al manifiesto" >&2
  exit 1
fi
grep -Fq 'ERROR: manifiesto legacy desactualizado: modules/80-finishing.sh' "$WORK/module-tampered.log"

# 8. el saneador falla cerrado si la definición compartida cambia sin
#    actualizar el manifiesto (misma red, sobre lib/xray-count.awk;
#    Fase 4). El chequeo es el `sha256sum -c` previo al awk: da igual
#    que la lib solo se expanda en el ensamblador y en el paso del menú.
mkdir -p "$WORK/legacy-lib"
cp -r -- "$LEGACY" "$WORK/legacy-lib/"
printf '# cambio sin actualizar el manifiesto\n' >> "$WORK/legacy-lib/legacy/lib/xray-count.awk"
if bash "$ROOT/scripts/prepare-legacy-runtime.sh" \
    "$WORK/legacy-lib/legacy/install-all.sh" "$WORK/out-lib-tampered.sh" beta \
    "$WORK/legacy-lib/legacy/menu/menu.sh" "$WORK/out-lib-tampered-menu.sh" \
    >"$WORK/lib-tampered.log" 2>&1; then
  echo "el saneador aceptó una lib con hash distinto al manifiesto" >&2
  exit 1
fi
grep -Fq 'ERROR: manifiesto legacy desactualizado: lib/xray-count.awk' "$WORK/lib-tampered.log"

printf 'legacy manifest: ok\n'
