#!/usr/bin/env bash
# tests/unit/test-xray-count-single-definition.sh — XRAY_COUNT_AWK tiene
# UNA sola definición (Fase 4; mismo patrón que ACC-H6 en
# test-account-single-definition.sh).
#
# La definición única vive en legacy/lib/xray-count.awk. Los dos
# consumidores (el módulo 55-expiry-crons.sh del instalador y
# legacy/menu/menu.sh) llevan UNA directiva
# `# XRAY-COUNT-AWK-INJECT: legacy/lib/xray-count.awk` entre los
# marcadores `# XRAY-COUNT-AWK-BEGIN/END`, que expanden el ensamblador
# (instalador) y el saneador (menú). Este test comprueba que:
#   1. `XRAY_COUNT_AWK='` está definido en un solo archivo fuente bajo
#      legacy/ (modules/ + menu/ + lib/): lib/xray-count.awk. El
#      install-all.sh ensamblado es un artefacto generado y se comprueba
#      aparte (punto 2), no como fuente.
#   2. El install-all.sh ensamblado y el menú saneado contienen
#      exactamente 1 programa cada uno, idéntico al de la lib.
#   3. Cada consumidor lleva exactamente 1 directiva INJECT dentro de
#      exactamente 1 par BEGIN/END.
#   4. El saneador falla cerrado (exit 42) si el bloque del menú está
#      incompleto (BEGIN/END sin INJECT) o la directiva está fuera del
#      bloque.
set -Eeuo pipefail
umask 077
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
LEGACY="$ROOT/legacy"
LIB="$LEGACY/lib/xray-count.awk"
INSTALLER="$LEGACY/install-all.sh"
MENU="$LEGACY/menu/menu.sh"
WORK="$(mktemp -d /tmp/nexora-tunnel-xray-single-def-test.XXXXXX)"
trap 'rm -rf "${WORK:-}"' EXIT

# 1. Una sola definición en las fuentes (ACC-H6: grep -rl + conteo == 1
#    + archivo esperado). El artefacto install-all.sh queda fuera: es
#    generado y se verifica en el punto 2.
files="$(grep -rl -- "^XRAY_COUNT_AWK='" "$LEGACY/modules" "$LEGACY/menu" "$LEGACY/lib" || true)"
count="$(printf '%s\n' "$files" | grep -c . || true)"
[[ "$count" == 1 ]] || {
  printf 'single definition violated: XRAY_COUNT_AWK definido en %s archivo(s): %s\n' \
    "$count" "$(printf '%s' "$files" | tr '\n' ' ')" >&2
  exit 1
}
[[ "$files" == *lib/xray-count.awk ]] || {
  printf 'single definition violated: XRAY_COUNT_AWK debe vivir en lib/xray-count.awk, encontrado en %s\n' "$files" >&2
  exit 1
}
grep -Fq 'lib/xray-count.awk' "$LEGACY/manifest.sha256" \
  || { echo "lib/xray-count.awk no está en legacy/manifest.sha256" >&2; exit 1; }

# 2 y 3. Programa único e idéntico en lib, instalador ensamblado y menú
#    saneado; directiva INJECT única por consumidor.
bash "$ROOT/scripts/prepare-legacy-runtime.sh" \
  "$INSTALLER" "$WORK/install-beta.sh" beta \
  "$MENU" "$WORK/menu-beta.sh" >/dev/null
python3 - "$LIB" "$INSTALLER" "$WORK/install-beta.sh" "$WORK/menu-beta.sh" \
  "$LEGACY/modules/55-expiry-crons.sh" "$MENU" <<'PYEOF'
import re, sys
lib, installer, san_installer, san_menu, mod55, menu = sys.argv[1:7]

def program(path, expect=1):
    s = open(path, encoding="utf-8").read()
    progs = re.findall(r"XRAY_COUNT_AWK='\n(.*?)\n'", s, re.S)
    assert len(progs) == expect, \
        "se esperaban %d programa(s) awk en %s, hay %d" % (expect, path, len(progs))
    return progs[0] if progs else None

def inject_block(path):
    lines = open(path, encoding="utf-8").read().split("\n")
    begins = [i for i, ln in enumerate(lines) if ln == "# XRAY-COUNT-AWK-BEGIN"]
    ends = [i for i, ln in enumerate(lines) if ln == "# XRAY-COUNT-AWK-END"]
    injects = [i for i, ln in enumerate(lines)
               if ln == "# XRAY-COUNT-AWK-INJECT: legacy/lib/xray-count.awk"]
    assert len(begins) == 1, "se esperaba 1 BEGIN en " + path
    assert len(ends) == 1, "se esperaba 1 END en " + path
    assert begins[0] < ends[0], "BEGIN tras END en " + path
    assert len(injects) == 1, "se esperaba 1 INJECT en " + path
    assert begins[0] < injects[0] < ends[0], "INJECT fuera del bloque en " + path

want = program(lib)
assert program(installer) == want, "el instalador ensamblado difiere de la lib"
assert program(san_installer) == want, "el instalador saneado difiere de la lib"
assert program(san_menu) == want, "el menú saneado difiere de la lib"
for consumer in (mod55, menu):
    inject_block(consumer)
    # En las fuentes no queda ninguna asignación: solo la directiva.
    assert "XRAY_COUNT_AWK='" not in open(consumer, encoding="utf-8").read(), \
        "queda una asignación XRAY_COUNT_AWK en la fuente " + consumer
print("definición única XRAY_COUNT_AWK: lib == instalador == instalador saneado == menú saneado")
PYEOF

# 4. Controles negativos: el saneador del menú falla cerrado (exit 42).
menu_no_inject="$WORK/menu-no-inject.sh"
cat > "$menu_no_inject" <<'EOF_MENU_FIXTURE'
#!/usr/bin/env bash
pause_return() { :; }
# XRAY-COUNT-AWK-BEGIN
# XRAY-COUNT-AWK-END
install_slipstream() {
    echo "SlipStream viejo"
}
change_status() {
  : # fin del fixture
}
EOF_MENU_FIXTURE
if bash "$ROOT/scripts/prepare-legacy-runtime.sh" \
    "$INSTALLER" "$WORK/install-no-inject.sh" beta \
    "$menu_no_inject" "$WORK/menu-no-inject-out.sh" \
    >"$WORK/no-inject.log" 2>&1; then
  echo "el saneador aceptó un menú con bloque XRAY sin INJECT" >&2
  exit 1
fi
grep -Fq 'ERROR: bloque XRAY_COUNT_AWK del menú incompleto o duplicado' "$WORK/no-inject.log"

menu_inject_outside="$WORK/menu-inject-outside.sh"
cat > "$menu_inject_outside" <<'EOF_MENU_FIXTURE'
#!/usr/bin/env bash
pause_return() { :; }
# XRAY-COUNT-AWK-INJECT: legacy/lib/xray-count.awk
# XRAY-COUNT-AWK-BEGIN
# XRAY-COUNT-AWK-END
install_slipstream() {
    echo "SlipStream viejo"
}
change_status() {
  : # fin del fixture
}
EOF_MENU_FIXTURE
if bash "$ROOT/scripts/prepare-legacy-runtime.sh" \
    "$INSTALLER" "$WORK/install-outside.sh" beta \
    "$menu_inject_outside" "$WORK/menu-outside-out.sh" \
    >"$WORK/outside.log" 2>&1; then
  echo "el saneador aceptó un menú con INJECT fuera del bloque" >&2
  exit 1
fi
grep -Fq 'ERROR: bloque XRAY_COUNT_AWK del menú incompleto o duplicado' "$WORK/outside.log"

printf 'xray-count single definition: ok\n'
