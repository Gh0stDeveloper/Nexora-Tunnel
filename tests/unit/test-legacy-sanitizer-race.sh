#!/usr/bin/env bash
# Test de regresión de la carrera del saneador legacy (Fase 7).
#
# La carrera: el chequeo de cobertura del registro hacía
# `printf '%s\n' "${lista[@]}" | grep -Fxq` bajo `set -o pipefail`.
# `grep -q` cierra el tubo al primer acierto y el `printf` del builtin
# de bash (un write() por elemento) muere con SIGPIPE (141), que
# pipefail propaga como estado del pipeline; el `if !` lo interpretaba
# como «módulo no encontrado» -> exit 42 espurio. Con 12 ejecuciones en
# paralelo sobre la base se veía 10/12 OK, 2/12 con exit 42 espurio.
#
# Reproducción DETERMINISTA (método de worker-a, reproduce-race.sh):
# un árbol «gordo» con 10 000 módulos ficticios reales — archivos con
# una sola línea de comentario, hashes SHA-256 correctos en el
# manifiesto y filas `módulo<TAB>-<TAB>-` en el registro (allowlist «sin
# anclas»). La lista que el `printf` escribía pasa de ~600 bytes a
# ~244 KiB, 4× la capacidad del tubo (64 KiB): el `printf` TIENE que
# bloquearse a mitad de escritura y morir con SIGPIPE en cada intento
# con el saneador viejo (10/10 exit 42 espurio, culpando a
# menu/menu-snippet-vpn-classics.sh, que SÍ está clasificado). Con el
# arreglo (pertenencia por arrays asociativos, sin tuberías) el mismo
# árbol da exit 0 en cada intento.
#
# Este test FALLA contra el saneador viejo y PASA con el nuevo
# (verificado por el worker de implementación; comandos en
# worker-b/TEST_LOG.md): para comprobarlo, cópiese este archivo en una
# copia del árbol base prístino (78ab897f) y ejecútese allí.
#
# Rapidez: los 10 000 módulos ficticios tienen contenido idéntico, así
# que su SHA-256 se calcula UNA vez; la construcción del árbol gordo
# tarda pocos segundos. No deja basura: todo vive en un mktemp -d con
# trap de limpieza.
set -Eeuo pipefail
umask 077
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
WORK="$(mktemp -d /tmp/nexora-tunnel-sanitizer-race-test.XXXXXX)"
trap 'rm -rf "${WORK:-}"' EXIT

SAN="$ROOT/scripts/prepare-legacy-runtime.sh"
N="${NEXORA_TUNNEL_RACE_FAKE_MODULES:-10000}"

fail() { printf 'legacy sanitizer race: %s\n' "$*" >&2; exit 1; }

# --- Árbol gordo: copia del árbol real + N módulos ficticios. ---
FAT="$WORK/fat"
mkdir -p "$FAT/scripts"
cp -r "$ROOT/legacy" "$FAT/"
cp "$SAN" "$FAT/scripts/"
cp "$ROOT/scripts/legacy-module-anchors.tsv" "$FAT/scripts/legacy-module-anchors.tsv"
FAT_SAN="$FAT/scripts/prepare-legacy-runtime.sh"

# Contenido idéntico para los N módulos ficticios: un solo hash.
# Todo el bucle usa solo builtins de bash y dos redirecciones abiertas
# una sola vez (sin fork por archivo): la construcción tarda ~2 s.
FAKE_CONTENT='# módulo ficticio de regresión de la carrera (Fase 7)'
FAKE_SHA="$(printf '%s\n' "$FAKE_CONTENT" | sha256sum | cut -d' ' -f1)"
MAN_ADD="$WORK/manifest-add.txt"
REG_ADD="$WORK/registry-add.txt"
{
  for i in $(seq -w 1 "$N"); do
    mod="modules/zz-fake-$i.sh"
    printf '%s\n' "$FAKE_CONTENT" > "$FAT/legacy/$mod"
    printf '%s  %s\n' "$FAKE_SHA" "$mod"
    printf '%s\t-\t-\n' "$mod" >&3
  done
} 3> "$REG_ADD" > "$MAN_ADD"
# Insertar en el manifiesto justo antes de la línea de install-all.sh.
awk -v add="$MAN_ADD" '$2 == "install-all.sh" && !done { while ((getline l < add) > 0) print l; done=1 } { print }' \
  "$FAT/legacy/manifest.sha256" > "$FAT/legacy/manifest.sha256.new"
mv "$FAT/legacy/manifest.sha256.new" "$FAT/legacy/manifest.sha256"
cat "$REG_ADD" >> "$FAT/scripts/legacy-module-anchors.tsv"

# Autocomprobación de que la condición de la carrera está presente: la
# lista que el patrón viejo imprimía por el tubo debe superar con mucho
# su capacidad (64 KiB). Sin esto, el test podría pasar en vacío si la
# construcción del árbol gordo fallara en silencio.
list_bytes="$(awk '$1 !~ /^#/ && ($2 ~ /^modules\// || $2 ~ /^menu\//) { n += length($2) + 1 } END { print n+0 }' "$FAT/legacy/manifest.sha256")"
[[ "$list_bytes" -gt 65536 ]] \
  || fail "lista de cobertura de solo $list_bytes bytes (se esperaban > 65536); el árbol gordo no se construyó"
printf 'legacy sanitizer race: lista de cobertura de %s bytes (> 64 KiB del tubo), %s módulos ficticios\n' "$list_bytes" "$N"

# --- El saneador nuevo debe pasar con exit 0 sobre el árbol gordo. ---
# Con el saneador viejo esto es exit 42 espurio en cada intento
# (culpando a menu/menu-snippet-vpn-classics.sh, que sí está clasificado).
LOG="$WORK/sanitizer.log"
if bash "$FAT_SAN" "$FAT/legacy/install-all.sh" "$WORK/install-licensed.sh" licensed \
    "$FAT/legacy/menu/menu.sh" "$WORK/menu-licensed.sh" >"$LOG" 2>&1; then
  RC=0
else
  RC=$?
fi
[[ "$RC" == 0 ]] || fail "saneador sobre el árbol gordo: rc=$RC (log: $LOG)"
grep -q 'ERROR' "$LOG" && fail "el log del saneador trae errores pese a rc=0 (log: $LOG)"

# La salida saneada debe ser byte-idéntica a la del árbol real: los
# módulos ficticios solo existen en manifiesto + registro, no en
# install-all.sh, así que no pueden alterar ni un byte de la salida.
# Se compara contra el pin de este árbol (config/versions.env).
PIN="$(grep '^LEGACY_RUNTIME_SHA256=' "$ROOT/config/versions.env" | cut -d= -f2)"
[[ -n "$PIN" ]] || fail "no se pudo leer LEGACY_RUNTIME_SHA256 de config/versions.env"
GOT="$(sha256sum "$WORK/install-licensed.sh" | cut -d' ' -f1)"
[[ "$GOT" == "$PIN" ]] \
  || fail "runtime saneado del árbol gordo: sha256 $GOT, se esperaba el pin $PIN"

printf 'legacy sanitizer race (árbol gordo, %s módulos ficticios): ok\n' "$N"
