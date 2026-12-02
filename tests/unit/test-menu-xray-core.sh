#!/usr/bin/env bash
# tests/unit/test-menu-xray-core.sh — `update_xray_core` del menú
# (Fase 5: alineado al pin v26.3.27 por decisión confirmada de Pedro
# 2026-12-01, con registro de la versión instalada).
#
# Simulación: se extrae la función tal cual del menú real
# (legacy/menu/menu.sh) y se ejecuta con stubs — wget falso (sirve un
# paquete Xray ficticio + su digest), systemctl falso que registra, y
# las dos rutas absolutas que la función usa (/usr/local/bin/xray y
# /etc/nexora-tunnel/versions) redirigidas a temporales. Solo esas dos
# rutas se reescriben; el resto de la función corre intacta.
# Verifica: instala v26.3.27 (y no v26.5.9), verifica el digest,
# respalda el binario anterior, el binario instalado ejecuta y dice
# 26.3.27, y el registro queda con version=v26.3.27 + el sha256 del
# binario instalado + source=menu. No hay red ni servicios reales.
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"

TMPDIR_TEST="$(mktemp -d /tmp/nexora-tunnel-menu-xray-core.XXXXXX)"
FAKE_BIN="$TMPDIR_TEST/fakebin"
FAKE_REG="$TMPDIR_TEST/fakereg"
mkdir -p "$FAKE_BIN" "$FAKE_REG"
SYSTEMCTL_CALLS="$TMPDIR_TEST/systemctl.calls"
: > "$SYSTEMCTL_CALLS"
cleanup() { rm -rf "$TMPDIR_TEST"; }
trap cleanup EXIT

stage() { printf 'TEST: %s\n' "$1"; }

# Extraer la función del menú real y redirigir solo sus rutas absolutas.
awk '/^update_xray_core\(\) \{/,/^}/' "$ROOT/legacy/menu/menu.sh" > "$TMPDIR_TEST/func.sh"
[[ -s "$TMPDIR_TEST/func.sh" ]]
grep -q 'ver="v26.3.27"' "$TMPDIR_TEST/func.sh"
if grep -q 'ver="v26.5.9"' "$TMPDIR_TEST/func.sh"; then
  printf 'update_xray_core aún fija v26.5.9\n' >&2; exit 1
fi
sed -i "s|/usr/local/bin/xray|$FAKE_BIN/xray|g; s|/etc/nexora-tunnel/versions|$FAKE_REG|g" \
  "$TMPDIR_TEST/func.sh"
if grep -q '/usr/local/bin/xray\|/etc/nexora-tunnel/versions' "$TMPDIR_TEST/func.sh"; then
  printf 'quedaron rutas absolutas sin redirigir en la función extraída\n' >&2; exit 1
fi

# Binario "viejo" instalado (v26.5.9) y binario "nuevo" (v26.3.27).
cat > "$FAKE_BIN/xray" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == version ]]; then echo "Xray 26.5.9"; exit 0; fi
echo "fake xray 26.5.9"
EOF
cat > "$TMPDIR_TEST/new-xray.sh" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == version ]]; then echo "Xray 26.3.27 (Xray, Penetrates Everything.)"; exit 0; fi
echo "fake xray 26.3.27"
EOF
chmod +x "$FAKE_BIN/xray" "$TMPDIR_TEST/new-xray.sh"
OLD_SHA="$(sha256sum "$FAKE_BIN/xray" | awk '{print $1}')"

# Paquete ficticio: un zip con el binario nuevo (modo ejecutable).
python3 - "$TMPDIR_TEST/new-xray.sh" "$TMPDIR_TEST/fake-xray.zip" <<'EOF'
import sys, zipfile
z = zipfile.ZipFile(sys.argv[2], 'w')
info = zipfile.ZipInfo('xray')
info.external_attr = 0o755 << 16
z.writestr(info, open(sys.argv[1], 'rb').read())
z.close()
EOF
FAKE_ZIP_SHA="$(sha256sum "$TMPDIR_TEST/fake-xray.zip" | awk '{print $1}')"

stage installs-26-3-27-and-registers
RED='' GREEN='' YELLOW='' BLUE='' NC=''
export FAKE_ZIP="$TMPDIR_TEST/fake-xray.zip" FAKE_ZIP_SHA
export SYSTEMCTL_CALLS
pause_return() { :; }
systemctl() { printf '%s\n' "$*" >> "$SYSTEMCTL_CALLS"; return 0; }
wget() {
  local out="" url=""
  while (($# > 0)); do
    case "$1" in
      -qO) out="$2"; shift 2;;
      -q) shift;;
      *) url="$1"; shift;;
    esac
  done
  case "$url" in
    *.dgst) printf 'SHA2-256 %s\n' "$FAKE_ZIP_SHA" > "$out";;
    *) cp "$FAKE_ZIP" "$out";;
  esac
}
# shellcheck disable=SC1090
source "$TMPDIR_TEST/func.sh"
SIM_STATUS=0
SIM_OUT="$(update_xray_core 2>&1)" || SIM_STATUS=$?
[[ "$SIM_STATUS" == 0 ]] || { printf 'update_xray_core salió %s:\n%s\n' "$SIM_STATUS" "$SIM_OUT" >&2; exit 1; }
[[ "$SIM_OUT" == *'¡Xray actualizado a v26.3.27!'* ]]
[[ "$SIM_OUT" == *'Versión registrada: v26.3.27'* ]]

# El binario instalado es el nuevo y ejecuta.
[[ "$("$FAKE_BIN/xray" version)" == 'Xray 26.3.27 (Xray, Penetrates Everything.)' ]]
NEW_SHA="$(sha256sum "$FAKE_BIN/xray" | awk '{print $1}')"
[[ "$NEW_SHA" != "$OLD_SHA" ]]

# El respaldo guarda el binario anterior.
BACKUP="$(find "$FAKE_BIN" -maxdepth 1 -name 'xray.bak.*' -type f | head -n1)"
[[ -n "$BACKUP" ]] || { printf 'no se creó el respaldo del binario anterior\n' >&2; exit 1; }
[[ "$("$BACKUP" version)" == 'Xray 26.5.9' ]]

# El registro refleja la versión instalada (formato de
# record_installed_version: version/sha256/installed_at/source).
REG="$FAKE_REG/xray"
[[ -f "$REG" ]]
grep -q '^version=v26.3.27$' "$REG"
grep -q "^sha256=$NEW_SHA\$" "$REG"
grep -q '^installed_at=' "$REG"
grep -q '^source=menu$' "$REG"

# Solo se paró/levantó xray; nada más.
grep -qx 'stop xray' "$SYSTEMCTL_CALLS"
grep -qx 'start xray' "$SYSTEMCTL_CALLS"
grep -qx 'is-active --quiet xray' "$SYSTEMCTL_CALLS"
[[ "$(wc -l < "$SYSTEMCTL_CALLS")" == 3 ]]

printf 'menu xray-core tests: ok\n'
