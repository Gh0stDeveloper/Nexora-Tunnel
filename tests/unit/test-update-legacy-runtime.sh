#!/usr/bin/env bash
# tests/unit/test-update-legacy-runtime.sh — componente `legacy-runtime`
# (Fase 5 del split de legacy, PLAN.md §d).
#
# Cubre, con el árbol real del repo (NEXORA_TUNNEL_ROOT=$ROOT: menú, saneador
# e instalador de verdad) y una caja ficticia (menús, registro, estado y
# centinelas de cuentas/configs en temporales), con el manifiesto firmado
# servido por HTTP en 127.0.0.1 con una clave RSA generada para el test:
#   - el check muestra `legacy-runtime | <sha-viejo> | <sha-nuevo> |
#     actualizar` (y "al día" tras aplicar, por el registro);
#   - legacy-runtime va justo después de framework en UPDATE_APPLY_ORDER
#     y no tiene módulo para module_doctor (vacío, como framework);
#   - update_component legacy-runtime en dry-run no toca nada (ni menú,
#     ni registro, ni transacciones, ni servicios);
#   - el apply regenera SOLO el menú (los tres menús instalados quedan
#     byte-idénticos al menú saneado del árbol, con marcador y funciones
#     de cuentas; sin reiniciar servicios ni tocar cuentas/configs);
#   - el rollback restaura el menú anterior byte a byte y quita el
#     registro que el apply creó;
#   - con una versión publicada que no coincide con el instalador
#     saneado del framework, el apply muere ANTES de tocar el menú.
# No hay servicios reales ni red salvo el manifiesto local.
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
export NEXORA_TUNNEL_ROOT="$ROOT"
export NEXORA_TUNNEL_INSTALL_DIR="$ROOT"

TMPDIR_TEST="$(mktemp -d /tmp/nexora-tunnel-update-legacy-runtime.XXXXXX)"
STUB_BIN="$TMPDIR_TEST/stubbin"
MENU_DIR="$TMPDIR_TEST/menu"
VERSIONS_DIR="$TMPDIR_TEST/versions"
ETC_DIR="$TMPDIR_TEST/etc"
STATE_DIR="$TMPDIR_TEST/state"
LOG_DIR="$TMPDIR_TEST/log"
FIXTURE_DIR="$TMPDIR_TEST/fixture"
FORBIDDEN_DIR="$TMPDIR_TEST/forbidden"
FAKE_ETC="$TMPDIR_TEST/fake-etc"
SYSTEMCTL_CALLS="$TMPDIR_TEST/systemctl.calls"
mkdir -p "$STUB_BIN" "$MENU_DIR/usr/local/bin" "$MENU_DIR/usr/bin" \
  "$VERSIONS_DIR" "$ETC_DIR" "$STATE_DIR/transactions" "$LOG_DIR" "$FIXTURE_DIR" \
  "$FORBIDDEN_DIR" "$FAKE_ETC/deekayvpn" "$FAKE_ETC/xray"
: > "$SYSTEMCTL_CALLS"
SERVER_PID=""
cleanup() {
  [[ -n "$SERVER_PID" ]] && kill "$SERVER_PID" 2>/dev/null || true
  rm -rf "$TMPDIR_TEST"
}
trap cleanup EXIT

stage() { printf 'TEST: %s\n' "$1"; }

export PATH="$STUB_BIN:$PATH"
export NEXORA_TUNNEL_ETC="$ETC_DIR"
export NEXORA_TUNNEL_STATE="$STATE_DIR"
export NEXORA_TUNNEL_LOG_DIR="$LOG_DIR"
export NEXORA_TUNNEL_VERSIONS_DIR="$VERSIONS_DIR"
export NEXORA_TUNNEL_MENU_FILE="$MENU_DIR/usr/local/bin/menu"
export NEXORA_TUNNEL_MENU_FILE_ALT="$MENU_DIR/usr/bin/menu"
export NEXORA_TUNNEL_MENU_FILE_ALT_CAP="$MENU_DIR/usr/bin/Menu"
export NEXORA_TUNNEL_DOMAIN_FILE="$FAKE_ETC/deekayvpn/domain.txt"
export NEXORA_TUNNEL_OPERATION_LOCK_FILE="$TMPDIR_TEST/operation.lock"
export NEXORA_TUNNEL_DRY_RUN=0
export NEXORA_TUNNEL_UPDATE_CHANNEL=stable
export NEXORA_TUNNEL_UPDATE_ALLOW_HTTP_LOOPBACK=1
export NEXORA_TUNNEL_UPDATE_PUBLIC_KEY="$FIXTURE_DIR/pub.pem"
export NEXORA_TUNNEL_ARCH=amd64

# systemctl falso: registra la llamada y sale 0 (el rollback hace
# daemon-reload; un reinicio/parada real sería un fallo del test).
cat > "$STUB_BIN/systemctl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$SYSTEMCTL_CALLS"
exit 0
EOF
# Llamadas prohibidas: si alguna se ejecuta, el test lo nota.
for forbidden in service apt-get apt dpkg; do
  cat > "$STUB_BIN/$forbidden" <<EOF
#!/usr/bin/env bash
touch "\$FORBIDDEN_DIR/$forbidden"
exit 1
EOF
done
chmod +x "$STUB_BIN"/*

# Menú previamente instalado: el menu.sh crudo del árbol (el instalado
# real es el saneado; basta que difiera en bytes para probar la
# sustitución y el rollback).
cp "$ROOT/legacy/menu/menu.sh" "$MENU_DIR/usr/local/bin/menu"
cp "$MENU_DIR/usr/local/bin/menu" "$MENU_DIR/usr/bin/menu"
cp "$MENU_DIR/usr/local/bin/menu" "$MENU_DIR/usr/bin/Menu"
chmod 755 "$MENU_DIR/usr/local/bin/menu" "$MENU_DIR/usr/bin/menu" "$MENU_DIR/usr/bin/Menu"
cp "$MENU_DIR/usr/local/bin/menu" "$TMPDIR_TEST/old-menu.sh"
OLD_MENU_SHA="$(sha256sum "$TMPDIR_TEST/old-menu.sh" | awk '{print tolower($1)}')"

# Centinelas de cuentas/configs: el apply no debe tocarlos.
printf 'ejemplo.test\n' > "$FAKE_ETC/deekayvpn/domain.txt"
printf 'alice 2\nbob 1\n' > "$FAKE_ETC/deekayvpn/ssh_limits.txt"
printf 'alice-xray uuid-1 2027-01-01\n' > "$FAKE_ETC/xray/vless.txt"
printf '{"inbounds": []}\n' > "$FAKE_ETC/xray/config.json"

# Clave RSA del test.
openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 \
  -out "$FIXTURE_DIR/priv.pem" 2>/dev/null
openssl pkey -in "$FIXTURE_DIR/priv.pem" -pubout -out "$FIXTURE_DIR/pub.pem" 2>/dev/null
chmod 600 "$FIXTURE_DIR/pub.pem" "$FIXTURE_DIR/priv.pem"

# Librerías reales.
for file in common logging backup rollback systemd firewall secrets validation modules versions update update-run; do
  # shellcheck disable=SC1090
  source "$ROOT/lib/$file.sh"
done
init_logging
load_runtime_config
load_nexora_tunnel_secrets
load_module_registry

# shellcheck disable=SC1091
source "$ROOT/config/versions.env"
PIN="$LEGACY_RUNTIME_SHA256"
REPO_VERSION="$(tr -d '\r\n' < "$ROOT/VERSION")"
[[ "$PIN" =~ ^[0-9a-f]{64}$ ]]

# Menú esperado: el saneado del árbol en modo licensed (lo que el
# instalador instalaría); debe diferir del menú viejo.
bash "$ROOT/scripts/prepare-legacy-runtime.sh" "$ROOT/legacy/install-all.sh" \
  "$TMPDIR_TEST/expected-installer.sh" licensed "$ROOT/legacy/menu/menu.sh" \
  "$TMPDIR_TEST/expected-menu.sh" >/dev/null
[[ "$(sha256sum "$TMPDIR_TEST/expected-installer.sh" | awk '{print tolower($1)}')" == "$PIN" ]]
EXPECTED_MENU_SHA="$(sha256sum "$TMPDIR_TEST/expected-menu.sh" | awk '{print tolower($1)}')"
[[ "$EXPECTED_MENU_SHA" != "$OLD_MENU_SHA" ]]

sign_manifest() {
  openssl dgst -sha256 -sign "$FIXTURE_DIR/priv.pem" \
    -out "$FIXTURE_DIR/manifest.json.sig" "$FIXTURE_DIR/manifest.json"
}

# write_manifest <versión legacy-runtime>: manifiesto mínimo (framework
# y menú en la versión del repo, para que solo legacy-runtime salga
# desactualizado).
write_manifest() {
  local legacy_version="$1"
  jq -n \
    --arg repo_version "$REPO_VERSION" \
    --arg legacy "$legacy_version" \
    '{
      channel: "stable",
      released_at: "2026-12-01T00:00:00Z",
      components: {
        framework: {version: $repo_version, changelog: ""},
        menu: {version: $repo_version, changelog: ""},
        "legacy-runtime": {version: $legacy, changelog: "Legacy runtime test"}
      }
    }' > "$FIXTURE_DIR/manifest.json"
  sign_manifest
}

write_manifest "$PIN"

# Servidor HTTP local para el manifiesto firmado.
for port in 18110 18111 18112 18113; do
  python3 -m http.server "$port" --bind 127.0.0.1 --directory "$FIXTURE_DIR" \
    >"$TMPDIR_TEST/http.log" 2>&1 &
  SERVER_PID=$!
  if (sleep 0.1; for _ in 1 2 3 4 5 6 7 8 9 10; do
        curl -fsS "http://127.0.0.1:$port/manifest.json" -o /dev/null 2>/dev/null && exit 0
        sleep 0.5
      done; exit 1); then
    PORT="$port"
    break
  fi
  kill "$SERVER_PID" 2>/dev/null || true
  SERVER_PID=""
done
[[ -n "${PORT:-}" ]] || { printf 'no se pudo iniciar el servidor HTTP local\n' >&2; exit 1; }
export NEXORA_TUNNEL_STABLE_MANIFEST_URL="http://127.0.0.1:$PORT/manifest.json"

snapshot_dir() {
  (cd "$1" && find . -type f -exec sha256sum {} + 2>/dev/null | sort) > "$2" 2>/dev/null || : > "$2"
}

tx_latest() {
  find "$STATE_DIR/transactions" -mindepth 1 -maxdepth 1 -type d \
    -name "*update-legacy-runtime-*" 2>/dev/null | sort | tail -n1
}

tx_status() {
  local dir
  dir="$(tx_latest)"
  [[ -n "$dir" ]] && cat "$dir/status" || printf 'sin-transaccion'
}

registry_version() {
  grep -E '^version=' "$VERSIONS_DIR/legacy-runtime" 2>/dev/null | tail -n1 | cut -d= -f2-
}

assert_no_forbidden_calls() {
  local label="$1"
  [[ -z "$(ls -A "$FORBIDDEN_DIR")" ]] \
    || { printf '%s llamó a: %s\n' "$label" "$(ls "$FORBIDDEN_DIR" | tr '\n' ' ')" >&2; exit 1; }
  if grep -Eq 'restart|stop|start|enable|disable' "$SYSTEMCTL_CALLS" 2>/dev/null; then
    printf '%s tocó servicios (systemctl):\n%s\n' "$label" "$(cat "$SYSTEMCTL_CALLS")" >&2
    exit 1
  fi
}

stage order-and-module
[[ "${UPDATE_APPLY_ORDER[0]}" == framework ]]
[[ "${UPDATE_APPLY_ORDER[1]}" == legacy-runtime ]]
[[ "$(update_apply_module legacy-runtime)" == "" ]]
[[ "$(versions_env_key_for_component legacy-runtime)" == LEGACY_RUNTIME_SHA256 ]]

stage check-outdated
CHECK_OUT="$(versions_check_compare "$FIXTURE_DIR/manifest.json")"
[[ "$CHECK_OUT" == *"legacy-runtime | $OLD_MENU_SHA | $PIN | actualizar"* ]]
[[ "$CHECK_OUT" == *'1 componente(s) con actualización disponible.'* ]]
CLI_OUT="$(bash "$ROOT/bin/nexora-tunnel-update" check 2>"$TMPDIR_TEST/check-stderr.txt")"
[[ "$CLI_OUT" == *"legacy-runtime | $OLD_MENU_SHA | $PIN | actualizar"* ]]
assert_no_forbidden_calls "check"

stage dry-run-touches-nothing
snapshot_dir "$MENU_DIR" "$TMPDIR_TEST/before-menu.txt"
snapshot_dir "$VERSIONS_DIR" "$TMPDIR_TEST/before-versions.txt"
snapshot_dir "$STATE_DIR" "$TMPDIR_TEST/before-state.txt"
snapshot_dir "$FAKE_ETC" "$TMPDIR_TEST/before-etc.txt"
TX_BEFORE="$(find "$STATE_DIR/transactions" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | wc -l)"
: > "$SYSTEMCTL_CALLS"
NEXORA_TUNNEL_DRY_RUN=1
export NEXORA_TUNNEL_DRY_RUN
DRY_STATUS=0
DRY_OUT="$(update_component legacy-runtime 2>&1)" || DRY_STATUS=$?
NEXORA_TUNNEL_DRY_RUN=0
export NEXORA_TUNNEL_DRY_RUN
[[ "$DRY_STATUS" == 0 ]] || { printf 'dry-run salió %s:\n%s\n' "$DRY_STATUS" "$DRY_OUT" >&2; exit 1; }
[[ "$DRY_OUT" == *'regenerar '* ]] || { printf 'dry-run no anunció la regeneración:\n%s\n' "$DRY_OUT" >&2; exit 1; }
snapshot_dir "$MENU_DIR" "$TMPDIR_TEST/after-menu.txt"
snapshot_dir "$VERSIONS_DIR" "$TMPDIR_TEST/after-versions.txt"
snapshot_dir "$STATE_DIR" "$TMPDIR_TEST/after-state.txt"
snapshot_dir "$FAKE_ETC" "$TMPDIR_TEST/after-etc.txt"
diff -u "$TMPDIR_TEST/before-menu.txt" "$TMPDIR_TEST/after-menu.txt" > /dev/null \
  || { printf 'dry-run tocó el menú\n' >&2; exit 1; }
diff -u "$TMPDIR_TEST/before-versions.txt" "$TMPDIR_TEST/after-versions.txt" > /dev/null \
  || { printf 'dry-run escribió en el registro de versiones\n' >&2; exit 1; }
diff -u "$TMPDIR_TEST/before-state.txt" "$TMPDIR_TEST/after-state.txt" > /dev/null \
  || { printf 'dry-run escribió en %s\n' "$STATE_DIR" >&2; exit 1; }
diff -u "$TMPDIR_TEST/before-etc.txt" "$TMPDIR_TEST/after-etc.txt" > /dev/null \
  || { printf 'dry-run tocó cuentas/configs\n' >&2; exit 1; }
[[ "$(find "$STATE_DIR/transactions" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | wc -l)" == "$TX_BEFORE" ]]
[[ ! -f "$VERSIONS_DIR/legacy-runtime" ]]
assert_no_forbidden_calls "dry-run"

stage apply-regenerates-menu-only
snapshot_dir "$FAKE_ETC" "$TMPDIR_TEST/before-apply-etc.txt"
: > "$SYSTEMCTL_CALLS"
APPLY_STATUS=0
APPLY_OUT="$(update_component legacy-runtime 2>&1)" || APPLY_STATUS=$?
[[ "$APPLY_STATUS" == 0 ]] || { printf 'apply salió %s:\n%s\n' "$APPLY_STATUS" "$APPLY_OUT" >&2; exit 1; }
# Los tres menús quedan byte-idénticos al menú saneado del árbol.
for target in "$MENU_DIR/usr/local/bin/menu" "$MENU_DIR/usr/bin/menu" "$MENU_DIR/usr/bin/Menu"; do
  cmp -s "$target" "$TMPDIR_TEST/expected-menu.sh" \
    || { printf 'el menú instalado %s difiere del saneado esperado\n' "$target" >&2; exit 1; }
  [[ -x "$target" ]] || { printf 'el menú instalado %s no es ejecutable\n' "$target" >&2; exit 1; }
  bash -n "$target"
done
grep -q "^# nexora-tunnel-version: $REPO_VERSION\$" "$MENU_DIR/usr/local/bin/menu"
for fn in create_user delete_user add_xray del_xray list_xray online_users add_zivpn add_hysteria2; do
  grep -Eq "^${fn}\(\) \{" "$MENU_DIR/usr/local/bin/menu" \
    || { printf 'el menú instalado no trae %s\n' "$fn" >&2; exit 1; }
done
# El menú nuevo lleva update_xray_core alineado (Fase 5).
grep -q 'ver="v26.3.27"' "$MENU_DIR/usr/local/bin/menu"
if grep -q 'ver="v26.5.9"' "$MENU_DIR/usr/local/bin/menu"; then
  printf 'el menú instalado aún fija v26.5.9\n' >&2; exit 1
fi
# Registro de versión + transacción confirmada.
[[ "$(registry_version)" == "$PIN" ]]
grep -q '^source=update$' "$VERSIONS_DIR/legacy-runtime"
[[ "$(tx_status)" == COMMITTED ]]
# Cuentas/configs intactos; ningún servicio tocado.
snapshot_dir "$FAKE_ETC" "$TMPDIR_TEST/after-apply-etc.txt"
diff -u "$TMPDIR_TEST/before-apply-etc.txt" "$TMPDIR_TEST/after-apply-etc.txt" > /dev/null \
  || { printf 'apply tocó cuentas/configs\n' >&2; exit 1; }
[[ ! -s "$SYSTEMCTL_CALLS" ]] \
  || { printf 'apply llamó a systemctl:\n%s\n' "$(cat "$SYSTEMCTL_CALLS")" >&2; exit 1; }
assert_no_forbidden_calls "apply"
# El check ya lo ve al día (por el registro).
CHECK_OUT="$(versions_check_compare "$FIXTURE_DIR/manifest.json")"
[[ "$CHECK_OUT" == *"legacy-runtime | $PIN | $PIN | al día"* ]]
[[ "$CHECK_OUT" == *'todo al día'* ]]

stage rollback-restores-menu
TX_DIR="$(tx_latest)"
[[ -n "$TX_DIR" ]]
: > "$SYSTEMCTL_CALLS"
NEXORA_TUNNEL_FORCE=1 rollback_transaction "$TX_DIR" >"$TMPDIR_TEST/rollback.out" 2>&1
[[ "$(tx_status)" == ROLLED_BACK ]]
for target in "$MENU_DIR/usr/local/bin/menu" "$MENU_DIR/usr/bin/menu" "$MENU_DIR/usr/bin/Menu"; do
  cmp -s "$target" "$TMPDIR_TEST/old-menu.sh" \
    || { printf 'el rollback no restauró %s\n' "$target" >&2; exit 1; }
done
# El registro no existía antes del apply: el rollback lo quita.
[[ ! -f "$VERSIONS_DIR/legacy-runtime" ]]
assert_no_forbidden_calls "rollback"
# El check vuelve a pedir la actualización (menú viejo sin registro).
CHECK_OUT="$(versions_check_compare "$FIXTURE_DIR/manifest.json")"
[[ "$CHECK_OUT" == *"legacy-runtime | $OLD_MENU_SHA | $PIN | actualizar"* ]]

stage wrong-manifest-version-dies-before-touching
ZERO_SHA=0000000000000000000000000000000000000000000000000000000000000000
write_manifest "$ZERO_SHA"
snapshot_dir "$MENU_DIR" "$TMPDIR_TEST/before-wrong-menu.txt"
TX_BEFORE="$(find "$STATE_DIR/transactions" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | wc -l)"
WRONG_STATUS=0
WRONG_OUT="$(update_component legacy-runtime 2>&1)" || WRONG_STATUS=$?
[[ "$WRONG_STATUS" != 0 ]] || { printf 'apply con versión incorrecta salió 0\n' >&2; exit 1; }
[[ "$WRONG_OUT" == *'no coincide con la versión publicada de legacy-runtime'* ]] \
  || { printf 'el fallo no fue por el SHA:\n%s\n' "$WRONG_OUT" >&2; exit 1; }
snapshot_dir "$MENU_DIR" "$TMPDIR_TEST/after-wrong-menu.txt"
diff -u "$TMPDIR_TEST/before-wrong-menu.txt" "$TMPDIR_TEST/after-wrong-menu.txt" > /dev/null \
  || { printf 'el apply fallido tocó el menú\n' >&2; exit 1; }
[[ ! -f "$VERSIONS_DIR/legacy-runtime" ]]
# La transacción fallida queda ROLLED_BACK (sin tocar el menú).
[[ "$(tx_status)" == ROLLED_BACK ]]
[[ "$(find "$STATE_DIR/transactions" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | wc -l)" == $((TX_BEFORE + 1)) ]]
assert_no_forbidden_calls "apply-fallido"
write_manifest "$PIN"

printf 'update legacy-runtime tests: ok\n'
