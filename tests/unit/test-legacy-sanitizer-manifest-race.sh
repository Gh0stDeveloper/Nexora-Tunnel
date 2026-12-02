#!/usr/bin/env bash
# Test de regresión del chequeo del manifiesto del saneador legacy (Fase 8).
#
# La carrera (worker-a, ANALYSIS.md): el chequeo del manifiesto hacía
#   manifest_output="$(cd ... && sha256sum -c -- manifest.sha256 2>&1 || true)"
#   if printf '%s\n' "$manifest_output" | grep -q ': FAILED'; then ...
# `grep -q` cierra el tubo al primer acierto y el `printf` builtin de
# bash (un write() por línea) muere con SIGPIPE (141), que `pipefail`
# propagaba como "sin FAILED" -> el saneador aceptaba un manifiesto
# roto con exit 0. Además el `|| true` tragaba el rc de `sha256sum`
# (binario ausente, manifiesto ilegible) y las líneas con formato
# inválido se saltaban en silencio: el WARNING real de coreutils es
# "1 line is improperly formatted", que no coincide con el patrón
# 'no properly formatted' del código viejo.
#
# El arreglo (Fase 8): el rc de `sha256sum` se comprueba directamente
# y su salida se escanea con `mapfile` + bucle `for`/`case` de bash,
# sin tuberías en el camino de decisión; coincidencia por sufijo de
# línea (`: FAILED` al final), no por subcadena; y el chequeo es
# fail-closed: si pasa, cada entrada del manifiesto produjo exactamente
# una línea de resultado (`OK`).
#
# Este test FALLA contra el saneador viejo y PASA con el nuevo
# (verificado por el worker de implementación; comandos en
# worker-b/TEST_LOG.md): los casos fat-top, fat-middle, format-hole,
# nosha256 y false-positive-filename fallan con el saneador viejo
# (acepta el manifiesto roto, o rechaza el válido por falso positivo);
# los demás casos son de regresión y pasan en ambos.
#
# Árbol gordo (receta de la Fase 7, reducida): el umbral medido por
# worker-a para el fail-open 10/10 es de 3.000 líneas (~87 KiB de
# salida de `sha256sum -c`); aquí se usan 5.000 módulos ficticios
# (~145 KiB) para tener margen sin llegar a los 10.000 de la Fase 7.
# Los módulos ficticios tienen contenido idéntico, así que su SHA-256
# se calcula UNA vez; la construcción tarda pocos segundos.
# No deja basura: todo vive en un mktemp -d con trap de limpieza.
set -Eeuo pipefail
umask 077
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
WORK="$(mktemp -d /tmp/nexora-tunnel-sanitizer-manifest-test.XXXXXX)"
trap 'rm -rf "${WORK:-}"' EXIT

SAN="$ROOT/scripts/prepare-legacy-runtime.sh"
N="${NEXORA_TUNNEL_MANIFEST_RACE_MODULES:-5000}"
# Nombres de los módulos ficticios primero/medio/último. `seq -w`
# rellena al ancho del número mayor (N), así que se derivan de N para
# que el test siga valiendo si N cambia por variable de entorno.
W="${#N}"
FAKE_FIRST="modules/zz-fake-$(printf "%0${W}d" 1).sh"
FAKE_MID="modules/zz-fake-$(printf "%0${W}d" $((N / 2))).sh"
FAKE_LAST="modules/zz-fake-$(printf "%0${W}d" "$N").sh"
ZEROES="0000000000000000000000000000000000000000000000000000000000000000"

fail() { printf 'legacy sanitizer manifest race: %s\n' "$*" >&2; exit 1; }

PIN="$(grep '^LEGACY_RUNTIME_SHA256=' "$ROOT/config/versions.env" | cut -d= -f2 || true)"
[[ -n "$PIN" ]] || fail "no se pudo leer LEGACY_RUNTIME_SHA256 de config/versions.env"

# --- Helpers. ---
# make_case_tree <nombre>: copia del árbol real + copia del saneador y
# del registro junto a él (el saneador localiza el registro por su
# propio SCRIPT_DIR), lista para mutar.
make_case_tree() {
  local name="$1"
  local dest="$WORK/$name"
  mkdir -p "$dest/scripts"
  cp -r "$ROOT/legacy" "$dest/"
  cp "$SAN" "$dest/scripts/"
  cp "$ROOT/scripts/legacy-module-anchors.tsv" "$dest/scripts/legacy-module-anchors.tsv"
  printf '%s\n' "$dest"
}

# run_san <árbol> <outdir> [PATH-restringido]: ejecuta el saneador del
# árbol dado; eco: su exit code en stdout.
run_san() {
  local tree="$1" out="$2" path="${3:-}" rc
  mkdir -p "$out"
  if [[ -n "$path" ]]; then
    if PATH="$path" bash "$tree/scripts/prepare-legacy-runtime.sh" \
        "$tree/legacy/install-all.sh" "$out/install-licensed.sh" licensed \
        "$tree/legacy/menu/menu.sh" "$out/menu-licensed.sh" >"$out/sanitizer.log" 2>&1; then
      rc=0
    else
      rc=$?
    fi
  else
    if bash "$tree/scripts/prepare-legacy-runtime.sh" \
        "$tree/legacy/install-all.sh" "$out/install-licensed.sh" licensed \
        "$tree/legacy/menu/menu.sh" "$out/menu-licensed.sh" >"$out/sanitizer.log" 2>&1; then
      rc=0
    else
      rc=$?
    fi
  fi
  printf '%s\n' "$rc"
}

check_rc() { # check_rc <etiqueta> <esperado> <real> <log>
  local label="$1" expected="$2" actual="$3" log="$4"
  [[ "$actual" == "$expected" ]] \
    || fail "$label: rc=$actual (se esperaba $expected); log: $log"
  printf 'manifest race: %s: rc=%s ok\n' "$label" "$actual"
}

check_error() { # check_error <etiqueta> <subcadena> <log>
  grep -Fq "$2" "$3" || fail "$1: el log no contiene [$2]; log: $3"
}

check_pin() { # check_pin <etiqueta> <outdir>
  local got
  got="$(sha256sum "$2/install-licensed.sh" 2>/dev/null | cut -d' ' -f1 || true)"
  [[ "$got" == "$PIN" ]] \
    || fail "$1: runtime saneado sha256 $got, se esperaba el pin $PIN"
}

# corrupt_manifest <manifiesto> <módulo>: pone un hash falso (ceros) en
# la línea del módulo dado.
corrupt_manifest() {
  sed -i "s|^[0-9a-f]\\{64\\}  $2\$|$ZEROES  $2|" "$1"
  grep -Fq "$ZEROES  $2" "$1" \
    || fail "no se pudo corromper la entrada $2 en $1"
}

# --- Árbol gordo base: copia del árbol real + N módulos ficticios. ---
# El bloque ficticio se inserta justo antes de la línea install-all.sh
# (receta de la Fase 7); el caso fat-top usa un segundo árbol con el
# bloque al principio del manifiesto (tras los comentarios).
build_fat() { # build_fat <destino> <top|before-install>
  local dest="$1" place="$2"
  make_case_tree "$(basename -- "$dest")" >/dev/null
  local fat="$dest"
  local fake_content='# módulo ficticio de regresión del manifiesto (Fase 8)'
  local fake_sha
  fake_sha="$(printf '%s\n' "$fake_content" | sha256sum | cut -d' ' -f1 || true)"
  [[ -n "$fake_sha" ]] || fail "no se pudo calcular el SHA-256 del módulo ficticio"
  local man_add="$WORK/manifest-add-$(basename -- "$dest").txt"
  local reg_add="$WORK/registry-add-$(basename -- "$dest").txt"
  {
    for i in $(seq -w 1 "$N"); do
      mod="modules/zz-fake-$i.sh"
      printf '%s\n' "$fake_content" > "$fat/legacy/$mod"
      printf '%s  %s\n' "$fake_sha" "$mod"
      printf '%s\t-\t-\n' "$mod" >&3
    done
  } 3> "$reg_add" > "$man_add"
  if [[ "$place" == top ]]; then
    awk -v add="$man_add" 'NR==1{while ((getline l < add) > 0) print l} {print}' \
      <(grep -v '^#' "$fat/legacy/manifest.sha256") > "$fat/legacy/manifest.body"
    { grep '^#' "$fat/legacy/manifest.sha256"; cat "$fat/legacy/manifest.body"; } \
      > "$fat/legacy/manifest.sha256.new"
  else
    awk -v add="$man_add" '$2 == "install-all.sh" && !done { while ((getline l < add) > 0) print l; done=1 } { print }' \
      "$fat/legacy/manifest.sha256" > "$fat/legacy/manifest.sha256.new"
  fi
  mv "$fat/legacy/manifest.sha256.new" "$fat/legacy/manifest.sha256"
  rm -f "$fat/legacy/manifest.body"
  cat "$reg_add" >> "$fat/scripts/legacy-module-anchors.tsv"
  # Autocomprobación: la salida de `sha256sum -c` debe superar con
  # mucho la capacidad del tubo (64 KiB); sin esto, el test podría
  # pasar en vacío si la construcción del árbol gordo fallara.
  local out_bytes
  out_bytes="$( (cd "$fat/legacy" && sha256sum -c manifest.sha256 2>&1) | wc -c)"
  [[ "$out_bytes" -gt 65536 ]] \
    || fail "salida de sha256sum -c de solo $out_bytes bytes (se esperaban > 65536); el árbol gordo no se construyó"
  printf 'manifest race: árbol gordo (%s módulos ficticios, %s): sha256sum -c emite %s bytes\n' "$N" "$place" "$out_bytes"
}

# Autocomprobación de un árbol gordo corrupto: exactamente 1 FAILED
# según `sha256sum -c` independiente del saneador.
check_one_failed() { # check_one_failed <etiqueta> <árbol>
  local n
  n="$( (cd "$2/legacy" && sha256sum -c manifest.sha256 2>&1) | grep -c ': FAILED' || true)"
  [[ "$n" == 1 ]] || fail "$1: sha256sum -c independiente ve $n líneas FAILED (se esperaba 1)"
}

# --- Casos con árbol gordo. ---
build_fat "$WORK/fat-before" before-install
build_fat "$WORK/fat-top-tree" top

# fat-ok (control positivo): árbol gordo íntegro -> exit 0 + pin.
rc="$(run_san "$WORK/fat-before" "$WORK/fat-ok-out")"
check_rc "fat-ok (árbol gordo íntegro)" 0 "$rc" "$WORK/fat-ok-out/sanitizer.log"
check_pin "fat-ok" "$WORK/fat-ok-out"

# fat-top: FAILED en la primera línea de la salida (~145 KiB por
# detrás). El saneador viejo lo acepta 10/10 (fail-open).
cp -r "$WORK/fat-top-tree" "$WORK/case-fat-top"
corrupt_manifest "$WORK/case-fat-top/legacy/manifest.sha256" "$FAKE_FIRST"
check_one_failed "fat-top" "$WORK/case-fat-top"
rc="$(run_san "$WORK/case-fat-top" "$WORK/fat-top-out")"
check_rc "fat-top (FAILED en línea 1)" 1 "$rc" "$WORK/fat-top-out/sanitizer.log"
check_error "fat-top" "ERROR: manifiesto legacy desactualizado: $FAKE_FIRST" "$WORK/fat-top-out/sanitizer.log"

# fat-middle: FAILED a mitad de la salida (~72 KiB por detrás).
cp -r "$WORK/fat-before" "$WORK/case-fat-middle"
corrupt_manifest "$WORK/case-fat-middle/legacy/manifest.sha256" "$FAKE_MID"
check_one_failed "fat-middle" "$WORK/case-fat-middle"
rc="$(run_san "$WORK/case-fat-middle" "$WORK/fat-middle-out")"
check_rc "fat-middle (FAILED a mitad)" 1 "$rc" "$WORK/fat-middle-out/sanitizer.log"
check_error "fat-middle" "ERROR: manifiesto legacy desactualizado: $FAKE_MID" "$WORK/fat-middle-out/sanitizer.log"

# fat-last: FAILED en la última línea ficticia (5 líneas reales por
# detrás). El saneador viejo también lo detecta: caso de regresión.
cp -r "$WORK/fat-before" "$WORK/case-fat-last"
corrupt_manifest "$WORK/case-fat-last/legacy/manifest.sha256" "$FAKE_LAST"
check_one_failed "fat-last" "$WORK/case-fat-last"
rc="$(run_san "$WORK/case-fat-last" "$WORK/fat-last-out")"
check_rc "fat-last (FAILED al final)" 1 "$rc" "$WORK/fat-last-out/sanitizer.log"
check_error "fat-last" "ERROR: manifiesto legacy desactualizado: $FAKE_LAST" "$WORK/fat-last-out/sanitizer.log"

# --- Casos con manifiesto pequeño (copias de la base). ---
# small-multi: dos módulos corruptos -> exit 1 nombrando el primero.
TREE="$(make_case_tree case-small-multi)"
printf '# CORRUPTO\n' >> "$TREE/legacy/modules/00-header.sh"
printf '# CORRUPTO\n' >> "$TREE/legacy/modules/10-logmask.sh"
rc="$(run_san "$TREE" "$WORK/small-multi-out")"
check_rc "small-multi (dos FAILED)" 1 "$rc" "$WORK/small-multi-out/sanitizer.log"
check_error "small-multi" "ERROR: manifiesto legacy desactualizado: modules/00-header.sh" "$WORK/small-multi-out/sanitizer.log"

# missing-file: fichero listado ausente -> `: FAILED open or read`.
TREE="$(make_case_tree case-missing-file)"
rm "$TREE/legacy/modules/10-logmask.sh"
rc="$(run_san "$TREE" "$WORK/missing-file-out")"
check_rc "missing-file (FAILED open or read)" 1 "$rc" "$WORK/missing-file-out/sanitizer.log"
check_error "missing-file" "ERROR: manifiesto legacy desactualizado: modules/10-logmask.sh" "$WORK/missing-file-out/sanitizer.log"

# format-hole: línea basura en el manifiesto + fichero corrupto. La
# línea basura se salta con un WARNING y el fichero ya no se verifica;
# el saneador viejo lo acepta con exit 0.
TREE="$(make_case_tree case-format-hole)"
sed -i '/lib\/xray-count.awk/d' "$TREE/legacy/manifest.sha256"
printf 'esto no es una linea de hash\n' >> "$TREE/legacy/manifest.sha256"
printf '# CORRUPTO\n' >> "$TREE/legacy/lib/xray-count.awk"
rc="$(run_san "$TREE" "$WORK/format-hole-out")"
check_rc "format-hole (línea basura + fichero corrupto)" 1 "$rc" "$WORK/format-hole-out/sanitizer.log"
check_error "format-hole" "formato inválido" "$WORK/format-hole-out/sanitizer.log"

# empty-manifest: manifiesto vacío -> exit 1 (antes pasaba por accidente,
# por el texto del mensaje de coreutils; ahora por diseño).
TREE="$(make_case_tree case-empty-manifest)"
: > "$TREE/legacy/manifest.sha256"
rc="$(run_san "$TREE" "$WORK/empty-manifest-out")"
check_rc "empty-manifest" 1 "$rc" "$WORK/empty-manifest-out/sanitizer.log"
check_error "empty-manifest" "formato inválido" "$WORK/empty-manifest-out/sanitizer.log"

# garbage-manifest: manifiesto con solo basura -> exit 1.
TREE="$(make_case_tree case-garbage-manifest)"
printf 'esto no es una linea de hash\notra linea de basura\n' > "$TREE/legacy/manifest.sha256"
rc="$(run_san "$TREE" "$WORK/garbage-manifest-out")"
check_rc "garbage-manifest" 1 "$rc" "$WORK/garbage-manifest-out/sanitizer.log"
check_error "garbage-manifest" "formato inválido" "$WORK/garbage-manifest-out/sanitizer.log"

# nosha256: `sha256sum` ausente del PATH -> exit 1 (el viejo lo tragaba
# con `|| true` y sacaba el runtime con el pin intacto).
TREE="$(make_case_tree case-nosha256)"
BIN_NOSHA="$WORK/bin-nosha256"
mkdir -p "$BIN_NOSHA"
for d in /usr/bin /bin; do
  for f in "$d"/*; do
    b="$(basename -- "$f")"
    [[ "$b" == sha256sum ]] && continue
    [[ -x "$f" ]] || continue
    ln -s "$f" "$BIN_NOSHA/$b" 2>/dev/null || true
  done
done
[[ -x "$BIN_NOSHA/awk" && -x "$BIN_NOSHA/sort" && ! -e "$BIN_NOSHA/sha256sum" ]] \
  || fail "nosha256: el PATH restringido no se construyó (falta awk/sort o sigue sha256sum)"
rc="$(run_san "$TREE" "$WORK/nosha256-out" "$BIN_NOSHA")"
check_rc "nosha256 (sha256sum ausente del PATH)" 1 "$rc" "$WORK/nosha256-out/sanitizer.log"
check_error "nosha256" "manifiesto legacy no verificado" "$WORK/nosha256-out/sanitizer.log"

# no-newline-ok: manifiesto sin newline final, íntegro -> exit 0 + pin.
TREE="$(make_case_tree case-no-newline-ok)"
printf '%s' "$(cat "$TREE/legacy/manifest.sha256")" > "$TREE/legacy/manifest.sha256"
rc="$(run_san "$TREE" "$WORK/no-newline-ok-out")"
check_rc "no-newline-ok (sin newline final, íntegro)" 0 "$rc" "$WORK/no-newline-ok-out/sanitizer.log"
check_pin "no-newline-ok" "$WORK/no-newline-ok-out"

# no-newline-bad: manifiesto sin newline final y última entrada corrupta
# -> exit 1 nombrándola (la última línea sin `\n` también se escanea).
TREE="$(make_case_tree case-no-newline-bad)"
printf '# CORRUPTO\n' >> "$TREE/legacy/lib/xray-count.awk"
printf '%s' "$(cat "$TREE/legacy/manifest.sha256")" > "$TREE/legacy/manifest.sha256"
rc="$(run_san "$TREE" "$WORK/no-newline-bad-out")"
check_rc "no-newline-bad (sin newline final, última entrada corrupta)" 1 "$rc" "$WORK/no-newline-bad-out/sanitizer.log"
check_error "no-newline-bad" "ERROR: manifiesto legacy desactualizado: lib/xray-count.awk" "$WORK/no-newline-bad-out/sanitizer.log"

# false-positive-filename: módulo llamado `a: FAILED.sh` que verifica
# OK. El patrón viejo (subcadena `: FAILED`) lo rechaza con exit 1;
# el nuevo (sufijo de línea) lo acepta. El registro lleva la fila
# `modules/a:` porque el awk de cobertura extrae `$2` (hasta el primer
# espacio) de la línea del manifiesto.
TREE="$(make_case_tree case-false-positive)"
printf '# módulo con : FAILED en el nombre\n' > "$TREE/legacy/modules/a: FAILED.sh"
fp_sha="$(sha256sum "$TREE/legacy/modules/a: FAILED.sh" | cut -d' ' -f1 || true)"
[[ -n "$fp_sha" ]] || fail "no se pudo calcular el SHA-256 del módulo 'a: FAILED.sh'"
printf '%s  %s\n' "$fp_sha" "modules/a: FAILED.sh" >> "$TREE/legacy/manifest.sha256"
printf '%s\t-\t-\n' "modules/a:" >> "$TREE/scripts/legacy-module-anchors.tsv"
rc="$(run_san "$TREE" "$WORK/false-positive-out")"
check_rc "false-positive-filename (módulo 'a: FAILED.sh' OK)" 0 "$rc" "$WORK/false-positive-out/sanitizer.log"
check_pin "false-positive-filename" "$WORK/false-positive-out"

printf 'legacy sanitizer manifest race (%s módulos ficticios): ok\n' "$N"
