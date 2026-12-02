#!/usr/bin/env bash
# tests/unit/test-update-run.sh — orquestador `nexora-tunnel update apply`
# (lib/update-run.sh, Fase 3).
#
# Cubre, con stubs (sin servicios reales ni descargas reales salvo el
# manifiesto firmado por HTTP local):
#   - orden de aplicación por dependencias y --only (en ese orden),
#   - --dry-run no toca nada y "todo al día" sale 0 sin tocar nada
#     (salvo el respaldo previo obligatorio, que se registra aparte),
#   - transacción por componente + registro de versión + registro de corrida,
#   - un componente que falla detiene la corrida (y --continue-on-error sigue),
#   - BadVPN desactualizado arrastra a udp-custom,
#   - Xray se reinicia el último (una sola vez, al final) y avisa si la
#     sesión pasa por el túnel,
#   - framework con re-ejecución omitida en tests (NEXORA_TUNNEL_UPDATE_NO_REEXEC),
#   - desacoplo por defecto (doble fork + setsid, PID + log),
#   - update_status y update_rollback_run --component (incl. rechazo de
#     COMMITTED sin --force y de RUNNING huérfana).
# El manifiesto se sirve por HTTP en 127.0.0.1 con una clave RSA generada
# para el test; los binarios son falsos en PATH.
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
export NEXORA_TUNNEL_ROOT="$ROOT"

TMPDIR_TEST="$(mktemp -d /tmp/nexora-tunnel-update-run.XXXXXX)"
STUB_BIN="$TMPDIR_TEST/stubbin"
VERSIONS_DIR="$TMPDIR_TEST/versions"
ETC_DIR="$TMPDIR_TEST/etc"
STATE_DIR="$TMPDIR_TEST/state"
LOG_DIR="$TMPDIR_TEST/log"
FIXTURE_DIR="$TMPDIR_TEST/fixture"
FORBIDDEN_DIR="$TMPDIR_TEST/forbidden"
SLIPSTREAM_REPO="$TMPDIR_TEST/slipstream"
RUNS_DIR="$STATE_DIR/update-runs"
mkdir -p "$STUB_BIN" "$VERSIONS_DIR" "$ETC_DIR" "$STATE_DIR" "$LOG_DIR" "$FIXTURE_DIR" "$FORBIDDEN_DIR" "$SLIPSTREAM_REPO"
SERVER_PID=""
cleanup() {
  [[ -n "$SERVER_PID" ]] && kill "$SERVER_PID" 2>/dev/null || true
  rm -rf "$TMPDIR_TEST"
}
trap cleanup EXIT

stage() { printf 'TEST: %s\n' "$1"; }

export PATH="$STUB_BIN:$PATH"
export NEXORA_TUNNEL_INSTALL_DIR="$ROOT"
export NEXORA_TUNNEL_ETC="$ETC_DIR"
export NEXORA_TUNNEL_STATE="$STATE_DIR"
export NEXORA_TUNNEL_LOG_DIR="$LOG_DIR"
export NEXORA_TUNNEL_VERSIONS_DIR="$VERSIONS_DIR"
export NEXORA_TUNNEL_UPDATE_RUNS_DIR="$RUNS_DIR"
export NEXORA_TUNNEL_UPDATE_LOG_DIR="$LOG_DIR"
export NEXORA_TUNNEL_SLIPSTREAM_REPO="$SLIPSTREAM_REPO"
export NEXORA_TUNNEL_SECRETS_FILE="$ETC_DIR/secrets.env"
export NEXORA_TUNNEL_OPERATION_LOCK_FILE="$TMPDIR_TEST/operation.lock"
export NEXORA_TUNNEL_DRY_RUN=0
export NEXORA_TUNNEL_UPDATE_CHANNEL=stable
export NEXORA_TUNNEL_UPDATE_ALLOW_HTTP_LOOPBACK=1
export NEXORA_TUNNEL_UPDATE_PUBLIC_KEY="$FIXTURE_DIR/pub.pem"
export NEXORA_TUNNEL_ARCH=amd64
export NEXORA_TUNNEL_UPDATE_NO_REEXEC=1
export UPDATE_COMPONENT_CALLS="$TMPDIR_TEST/calls.txt"
export UPDATE_COMPONENT_FAIL=""
export NEXORA_TUNNEL_BACKUP_CMD="$STUB_BIN/nexora-tunnel-backup"
export FORBIDDEN_DIR

# Respaldo stub: registra la llamada; falla con NEXORA_TUNNEL_TEST_BACKUP_FAIL=1.
cat > "$STUB_BIN/nexora-tunnel-backup" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$NEXORA_TUNNEL_BACKUP_CALLS"
if [[ "${NEXORA_TUNNEL_TEST_BACKUP_FAIL:-0}" == 1 ]]; then
  printf 'respaldo simulado: fallo\n' >&2
  exit 1
fi
exit 0
EOF
export NEXORA_TUNNEL_BACKUP_CALLS="$TMPDIR_TEST/backup.calls"
: > "$NEXORA_TUNNEL_BACKUP_CALLS"

# Binarios falsos en las versiones fijadas por config/versions.env.
cat > "$STUB_BIN/xray" <<'EOF'
#!/usr/bin/env bash
printf 'Xray 26.3.27 (Xray, Penetrates Everything.) 26.3.27 (go1.25.1 linux/amd64)\n'
EOF
cat > "$STUB_BIN/hysteria2" <<'EOF'
#!/usr/bin/env bash
printf 'Hysteria 2 v2.9.3\n'
EOF
cat > "$STUB_BIN/sing-box" <<'EOF'
#!/usr/bin/env bash
printf 'sing-box version 1.12.22\n'
EOF
cat > "$STUB_BIN/zivpn" <<'EOF'
#!/usr/bin/env bash
printf 'udp-zivpn 1.4.9\n'
EOF
printf 'stub-sldns-server\n' > "$STUB_BIN/sldns-server"
printf 'stub-udp-custom\n' > "$STUB_BIN/udp-custom"
printf 'stub-badvpn-udpgw\n' > "$STUB_BIN/nexora-tunnel-badvpn-udpgw"
cat > "$STUB_BIN/dpkg-query" <<'EOF'
#!/usr/bin/env bash
pkg="${@: -1}"
case "$pkg" in
  webmin) printf '2.111' ;;
  openssh-server) printf '1:9.2p1-2+deb12u4' ;;
  *) exit 1 ;;
esac
EOF
# Llamadas prohibidas en el orquestador stubbed: si alguna se ejecuta, el test lo nota.
for forbidden in systemctl service apt-get apt dpkg; do
  cat > "$STUB_BIN/$forbidden" <<EOF
#!/usr/bin/env bash
touch "\$FORBIDDEN_DIR/$forbidden"
exit 1
EOF
done
chmod +x "$STUB_BIN"/*

SLOWDNS_SHA="$(sha256sum "$STUB_BIN/sldns-server" | awk '{print tolower($1)}')"
UDPCUSTOM_SHA="$(sha256sum "$STUB_BIN/udp-custom" | awk '{print tolower($1)}')"

# Artefactos falsos servidos por el HTTP local (el prefetch los descarga y
# verifica su SHA de verdad). slowdns/udp-custom tienen dos versiones: la
# actual (mismo contenido que el binario falso instalado) y la v2 (para
# los casos "desactualizado": el SHA instalado difiere del del manifiesto).
cp "$STUB_BIN/sldns-server" "$FIXTURE_DIR/sldns-server"
printf 'stub-sldns-server-v2\n' > "$FIXTURE_DIR/sldns-server-v2"
SL2_SHA="$(sha256sum "$FIXTURE_DIR/sldns-server-v2" | awk '{print tolower($1)}')"
cp "$STUB_BIN/udp-custom" "$FIXTURE_DIR/udp-custom"
printf 'stub-udp-custom-v2\n' > "$FIXTURE_DIR/udp-custom-v2"
UC2_SHA="$(sha256sum "$FIXTURE_DIR/udp-custom-v2" | awk '{print tolower($1)}')"
printf 'fake-framework-tarball\n' > "$FIXTURE_DIR/framework.tar.gz"
printf 'fake-installer\n' > "$FIXTURE_DIR/install.sh"
printf 'fake-xray-zip\n' > "$FIXTURE_DIR/xray.zip"
printf 'fake-hysteria2\n' > "$FIXTURE_DIR/hysteria2"
printf 'fake-sing-box-deb\n' > "$FIXTURE_DIR/sing-box.deb"
printf 'fake-zivpn\n' > "$FIXTURE_DIR/zivpn"
FW_SHA="$(sha256sum "$FIXTURE_DIR/framework.tar.gz" | awk '{print tolower($1)}')"
IN_SHA="$(sha256sum "$FIXTURE_DIR/install.sh" | awk '{print tolower($1)}')"
XR_SHA="$(sha256sum "$FIXTURE_DIR/xray.zip" | awk '{print tolower($1)}')"
H2_SHA="$(sha256sum "$FIXTURE_DIR/hysteria2" | awk '{print tolower($1)}')"
SB_SHA="$(sha256sum "$FIXTURE_DIR/sing-box.deb" | awk '{print tolower($1)}')"
ZV_SHA="$(sha256sum "$FIXTURE_DIR/zivpn" | awk '{print tolower($1)}')"
ARTIFACT_BASE="http://127.0.0.1:18099"

# Repo git real para SlipStream, con dos commits (HEAD y su padre).
git -C "$SLIPSTREAM_REPO" init -q
git -C "$SLIPSTREAM_REPO" -c user.email=test@example.invalid -c user.name=test \
  commit -q --allow-empty -m init
SLIPSTREAM_PARENT="$(git -C "$SLIPSTREAM_REPO" rev-parse HEAD)"
git -C "$SLIPSTREAM_REPO" -c user.email=test@example.invalid -c user.name=test \
  commit -q --allow-empty -m second
SLIPSTREAM_HEAD="$(git -C "$SLIPSTREAM_REPO" rev-parse HEAD)"

# Clave RSA del test + registro previo de los componentes sin flag.
openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:3072 \
  -out "$FIXTURE_DIR/priv.pem" 2>/dev/null
openssl pkey -in "$FIXTURE_DIR/priv.pem" -pubout -out "$FIXTURE_DIR/pub.pem" 2>/dev/null
chmod 600 "$FIXTURE_DIR/pub.pem"

# Librerías reales (salvo los stubs que se redefinen después).
for file in common logging backup rollback systemd firewall secrets validation modules versions update update-run; do
  # shellcheck disable=SC1090
  source "$ROOT/lib/$file.sh"
done
init_logging
load_runtime_config
load_nexora_tunnel_secrets
load_module_registry
record_installed_version badvpn 1.999.130 "" install
record_installed_version menu 1.0.0 "" install
# ssh registra FRAMEWORK_VERSION (registry-first, corrección Fase 3):
# el manifiesto fija ssh = FRAMEWORK_VERSION y webmin = pin.
record_installed_version ssh 1.0.0 "" install

FF_SHA=ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff

# Versiones del manifiesto por defecto (todo al día). Cada etapa las ajusta.
# framework/installer siguen la VERSION del repo (la detección lee
# $ROOT/VERSION vía NEXORA_TUNNEL_INSTALL_DIR): con el manifiesto fijo en
# 1.0.0, el bump a 1.2.0 los marcaba "actualizar" y el orquestador
# aplicaba el framework en etapas que no lo esperaban (ordering-subset).
# Las etapas que suben el framework a 1.0.2/1.0.3 para probar su
# actualización no cambian: siguen por encima de lo instalado.
REPO_VERSION="$(tr -d '\r\n' < "$ROOT/VERSION")"
M_FRAMEWORK="$REPO_VERSION"
M_XRAY=v26.3.27
M_HYSTERIA2="app/v2.9.3"
M_SINGBOX=1.12.22
M_ZIVPN=1.4.9
M_SLOWDNS_REF="b667b0d15be0589cd89cd2f997873296ceb07ce2"
M_SLOWDNS_SHA="$SLOWDNS_SHA"
M_UDP_SHA="$UDPCUSTOM_SHA"
M_BADVPN=1.999.130
M_SLIPSTREAM="$SLIPSTREAM_HEAD"
M_WEBMIN=2.111
M_SSH=1.0.0

sign_manifest() {
  openssl dgst -sha256 -sign "$FIXTURE_DIR/priv.pem" \
    -out "$FIXTURE_DIR/manifest.json.sig" "$FIXTURE_DIR/manifest.json"
}

write_manifest() {
  local slowdns_url slowdns_sha_actual udp_url udp_sha_actual
  if [[ "$M_SLOWDNS_SHA" == "$SLOWDNS_SHA" ]]; then
    slowdns_url="$ARTIFACT_BASE/sldns-server"
    slowdns_sha_actual="$SLOWDNS_SHA"
  else
    slowdns_url="$ARTIFACT_BASE/sldns-server-v2"
    slowdns_sha_actual="$SL2_SHA"
  fi
  if [[ "$M_UDP_SHA" == "$UDPCUSTOM_SHA" ]]; then
    udp_url="$ARTIFACT_BASE/udp-custom"
    udp_sha_actual="$UDPCUSTOM_SHA"
  else
    udp_url="$ARTIFACT_BASE/udp-custom-v2"
    udp_sha_actual="$UC2_SHA"
  fi
  jq -n \
    --arg base "$ARTIFACT_BASE" \
    --arg framework "$M_FRAMEWORK" \
    --arg xray "$M_XRAY" \
    --arg hysteria2 "$M_HYSTERIA2" \
    --arg singbox "$M_SINGBOX" \
    --arg zivpn "$M_ZIVPN" \
    --arg slowdns_ref "$M_SLOWDNS_REF" \
    --arg slowdns_url "$slowdns_url" \
    --arg slowdns_sha "$slowdns_sha_actual" \
    --arg udp_url "$udp_url" \
    --arg udp_sha "$udp_sha_actual" \
    --arg badvpn "$M_BADVPN" \
    --arg slip "$M_SLIPSTREAM" \
    --arg webmin "$M_WEBMIN" \
    --arg ssh "$M_SSH" \
    --arg fw_sha "$FW_SHA" \
    --arg in_sha "$IN_SHA" \
    --arg xr_sha "$XR_SHA" \
    --arg h2_sha "$H2_SHA" \
    --arg sb_sha "$SB_SHA" \
    --arg zv_sha "$ZV_SHA" \
    '{
      channel: "stable",
      released_at: "2026-12-01T00:00:00Z",
      components: {
        framework: {version: $framework, changelog: "", artifacts: {all: {url: ($base + "/framework.tar.gz"), sha256: $fw_sha}}},
        installer: {version: $framework, changelog: "", artifacts: {all: {url: ($base + "/install.sh"), sha256: $in_sha}}},
        xray: {version: $xray, changelog: "", artifacts: {amd64: {url: ($base + "/xray.zip"), sha256: $xr_sha}}},
        hysteria2: {version: $hysteria2, changelog: "", artifacts: {amd64: {url: ($base + "/hysteria2"), sha256: $h2_sha}}},
        "sing-box": {version: $singbox, changelog: "", artifacts: {amd64: {url: ($base + "/sing-box.deb"), sha256: $sb_sha}}},
        zivpn: {version: $zivpn, changelog: "", artifacts: {amd64: {url: ($base + "/zivpn"), sha256: $zv_sha}}},
        slowdns: {version: $slowdns_ref, changelog: "", artifacts: {amd64: {url: $slowdns_url, sha256: $slowdns_sha}}},
        "udp-custom": {version: "d7bb82abb6b36f1320bc349f36c0746b335a9ff9", changelog: "", artifacts: {amd64: {url: $udp_url, sha256: $udp_sha}}},
        badvpn: {version: $badvpn, changelog: "", ref: $badvpn},
        slipstream: {version: $slip, changelog: "", ref: $slip},
        webmin: {version: $webmin, changelog: ""},
        ssh: {version: $ssh, changelog: ""},
        menu: {version: "1.0.0", changelog: ""}
      }
    }' > "$FIXTURE_DIR/manifest.json"
  sign_manifest
}

# Manifiesto provisional (todo al día) ANTES de arrancar el servidor: la
# comprobación de arranque pide manifest.json y debe existir ya. Se
# reescribe con la base correcta una vez conocido el puerto.
printf '{"channel":"stable","released_at":"2026-12-01T00:00:00Z","components":{}}' > "$FIXTURE_DIR/manifest.json"
sign_manifest

# Servidor HTTP local para el manifiesto firmado.
for port in 18099 18100 18101 18102; do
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
ARTIFACT_BASE="http://127.0.0.1:$PORT"
write_manifest

# --- Stubs (redefinen lo real tras cargar las librerías) -------------------
# Se guardan también en un archivo para que el driver desacoplado (otro
# proceso) use exactamente los mismos.
cat > "$TMPDIR_TEST/stubs.sh" <<'STUBS'
# Stub de update_component: simula la actualización real con una
# transacción verdadera (transaction_begin/commit) + registro de versión
# por la ruta real (update_record_component_version, con backup_path del
# registro). Si el componente está en UPDATE_COMPONENT_FAIL, muere con
# die dentro de la transacción: transaction_fail hace rollback y el estado
# queda ROLLED_BACK, igual que en el código real.
update_component() {
  local component="$1" version=""
  version="$(update_manifest_version "$NEXORA_TUNNEL_UPDATE_RUN_DIR/manifest.json" "$component")"
  printf '%s defer=%s\n' "$component" "${NEXORA_TUNNEL_UPDATE_DEFER_XRAY_RESTART:-0}" >> "$UPDATE_COMPONENT_CALLS"
  transaction_begin "update-$component-$version"
  if [[ " $UPDATE_COMPONENT_FAIL " == *" $component "* ]]; then
    die "fallo simulado en $component"
  fi
  update_record_component_version "$component" "$version" "$NEXORA_TUNNEL_UPDATE_RUN_DIR/manifest.json" \
    || log_warn "No se pudo registrar la versión instalada de $component."
  transaction_commit
  return 0
}

# safe_restart_service y module_doctor stubbed: solo registran la llamada.
safe_restart_service() {
  printf 'restart %s\n' "$1" >> "$UPDATE_COMPONENT_CALLS"
  return 0
}

module_doctor() {
  printf 'doctor %s\n' "$1" >> "$UPDATE_COMPONENT_CALLS"
  return 0
}
STUBS
export NEXORA_TUNNEL_TEST_STUBS="$TMPDIR_TEST/stubs.sh"
# shellcheck disable=SC1090
source "$NEXORA_TUNNEL_TEST_STUBS"

# Driver para el proceso desacoplado: replica el bootstrap de
# bin/nexora-tunnel-update con los mismos stubs y llama al orquestador.
cat > "$TMPDIR_TEST/driver.sh" <<'DRIVER'
#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$NEXORA_TUNNEL_ROOT"
for file in common logging backup rollback systemd firewall secrets validation modules versions update update-run; do
  # shellcheck disable=SC1090
  source "$ROOT/lib/$file.sh"
done
init_logging
load_runtime_config
load_nexora_tunnel_secrets
load_module_registry
# shellcheck disable=SC1090
source "$NEXORA_TUNNEL_TEST_STUBS"
[[ "${1:-}" == apply ]] && shift
update_apply_all "$@"
DRIVER
chmod +x "$TMPDIR_TEST/driver.sh"

snapshot_dir() {
  (cd "$1" && find . -type f -exec sha256sum {} + 2>/dev/null | sort) > "$2" 2>/dev/null || : > "$2"
}

# run_apply: ejecuta el orquestador en un subproceso de sustitución de
# comandos (las trampas que pone update_apply_all quedan contenidas ahí y
# no pisan la trampa de limpieza del test). Deja APPLY_OUT/APPLY_STATUS.
run_apply() {
  APPLY_STATUS=0
  APPLY_OUT="$(update_apply_all "$@" 2>&1)" || APPLY_STATUS=$?
  trap cleanup EXIT
}

latest_run_dir() {
  find "$RUNS_DIR" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | sort | tail -n1
}

run_count() {
  find "$RUNS_DIR" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | wc -l
}

registry_version() {
  grep -E '^version=' "$VERSIONS_DIR/$1" 2>/dev/null | tail -n1 | cut -d= -f2-
}

tx_status_of() {
  local dir
  dir="$(find "$STATE_DIR/transactions" -mindepth 1 -maxdepth 1 -type d -name "*update-$1-*" 2>/dev/null | sort | tail -n1)"
  [[ -n "$dir" ]] && cat "$dir/status" || printf 'sin-transaccion'
}

stage ordering-subset
M_XRAY=v26.3.28
M_ZIVPN=1.4.10
M_SLOWDNS_SHA="$FF_SHA"
write_manifest
: > "$UPDATE_COMPONENT_CALLS"
run_apply --all --foreground
[[ "$APPLY_STATUS" == 0 ]] || { printf 'apply salió %s:\n%s\n' "$APPLY_STATUS" "$APPLY_OUT" >&2; exit 1; }
[[ "$(cat "$UPDATE_COMPONENT_CALLS" | grep -v '^doctor' | grep -v '^restart' | tr '\n' ' ')" == "xray defer=1 zivpn defer=1 slowdns defer=1 " ]] \
  || { printf 'orden incorrecto:\n%s\n' "$(cat "$UPDATE_COMPONENT_CALLS")" >&2; exit 1; }
RUN_DIR="$(latest_run_dir)"
[[ "$(cat "$RUN_DIR/status")" == "done" ]]
grep -q "^xray	.*	v26.3.28	done	" "$RUN_DIR/components.tsv"
grep -q "^zivpn	.*	1.4.10	done	" "$RUN_DIR/components.tsv"
grep -q "^slowdns	.*	b667b0d15be0589cd89cd2f997873296ceb07ce2	done	" "$RUN_DIR/components.tsv"
[[ "$(registry_version xray)" == v26.3.28 ]]
[[ "$(registry_version zivpn)" == 1.4.10 ]]
[[ "$(registry_version slowdns)" == b667b0d15be0589cd89cd2f997873296ceb07ce2 ]]
[[ "$(tx_status_of xray)" == COMMITTED ]]
[[ "$(tx_status_of zivpn)" == COMMITTED ]]
[[ "$(tx_status_of slowdns)" == COMMITTED ]]
# Xray se reinició una sola vez, al final (no durante su componente).
[[ "$(grep -c '^restart xray$' "$UPDATE_COMPONENT_CALLS")" == 1 ]]

stage ordering-full
M_FRAMEWORK=1.0.2
M_XRAY=v26.3.30
M_HYSTERIA2="app/v2.9.4"
M_SINGBOX=1.12.23
M_ZIVPN=1.4.12
M_SLOWDNS_REF="c000000000000000000000000000000000000000"
M_SLOWDNS_SHA="$FF_SHA"
M_UDP_SHA="$FF_SHA"
M_SLIPSTREAM="$SLIPSTREAM_PARENT"
M_WEBMIN=2.112
M_SSH=1.0.2
write_manifest
: > "$UPDATE_COMPONENT_CALLS"
run_apply --all --foreground
[[ "$APPLY_STATUS" == 0 ]] || { printf 'apply full salió %s:\n%s\n' "$APPLY_STATUS" "$APPLY_OUT" >&2; exit 1; }
[[ "$(grep -v '^doctor' "$UPDATE_COMPONENT_CALLS" | grep -v '^restart' | awk '{print $1}' | tr '\n' ' ')" == "framework ssh xray hysteria hysteria2 zivpn slowdns slipstream udp-custom webmin " ]] \
  || { printf 'orden completo incorrecto:\n%s\n' "$(cat "$UPDATE_COMPONENT_CALLS")" >&2; exit 1; }
# El componente del manifiesto es sing-box; el registro queda como sing-box.
[[ "$(registry_version sing-box)" == 1.12.23 ]]
[[ "$(registry_version framework)" == 1.0.2 ]]
# ssh/webmin (apt): se registra la versión del MANIFIESTO (ssh =
# FRAMEWORK_VERSION, webmin = pin), no la detectada por dpkg.
[[ "$(registry_version ssh)" == 1.0.2 ]]
[[ "$(registry_version webmin)" == 2.112 ]]
RUN_DIR="$(latest_run_dir)"
[[ "$(cat "$RUN_DIR/status")" == "done" ]]
[[ "$(wc -l < "$RUN_DIR/components.tsv")" == 10 ]]
# El registro de slowdns queda con el ref c000...; se quita para que las
# etapas siguientes detecten slowdns por el SHA del binario (sin registro,
# la rama de identidad por SHA compara artefacto contra binario).
rm -f "$VERSIONS_DIR/slowdns"
M_SLOWDNS_REF="b667b0d15be0589cd89cd2f997873296ceb07ce2"
# ssh/webmin quedaron registrados con las versiones del manifiesto de
# esta etapa (1.0.2 / 2.112); se devuelven a los valores por defecto para
# que las etapas siguientes los vean "al día".
record_installed_version ssh 1.0.0 "" install
record_installed_version webmin 2.111 "" install
M_SSH=1.0.0
M_WEBMIN=2.111

stage only-respects-dependency-order
M_XRAY=v26.3.31
M_ZIVPN=1.4.13
M_SLOWDNS_SHA="$SLOWDNS_SHA"
M_UDP_SHA="$UDPCUSTOM_SHA"
M_FRAMEWORK="$REPO_VERSION"
M_HYSTERIA2="app/v2.9.3"
M_SINGBOX=1.12.22
M_SLIPSTREAM="$SLIPSTREAM_HEAD"
M_WEBMIN=2.111
M_SSH=1.0.0
write_manifest
: > "$UPDATE_COMPONENT_CALLS"
run_apply --only zivpn,xray --foreground
[[ "$APPLY_STATUS" == 0 ]] || { printf 'apply --only salió %s:\n%s\n' "$APPLY_STATUS" "$APPLY_OUT" >&2; exit 1; }
[[ "$(grep -v '^doctor' "$UPDATE_COMPONENT_CALLS" | grep -v '^restart' | awk '{print $1}' | tr '\n' ' ')" == "xray zivpn " ]] \
  || { printf '--only no respetó el orden:\n%s\n' "$(cat "$UPDATE_COMPONENT_CALLS")" >&2; exit 1; }

stage only-unknown-component
run_apply --only xray,inexistente --foreground
[[ "$APPLY_STATUS" != 0 ]] || { printf '--only con componente desconocido fue aceptado\n' >&2; exit 1; }
[[ "$APPLY_OUT" == *'Componente desconocido en --only: inexistente'* ]]

stage dry-run-touches-nothing
M_XRAY=v26.3.32
write_manifest
snapshot_dir "$ETC_DIR" "$TMPDIR_TEST/before-etc.txt"
snapshot_dir "$STATE_DIR" "$TMPDIR_TEST/before-state.txt"
snapshot_dir "$VERSIONS_DIR" "$TMPDIR_TEST/before-versions.txt"
RUNS_BEFORE="$(run_count)"
: > "$UPDATE_COMPONENT_CALLS"
run_apply --all --foreground --dry-run
[[ "$APPLY_STATUS" == 0 ]] || { printf 'dry-run salió %s:\n%s\n' "$APPLY_STATUS" "$APPLY_OUT" >&2; exit 1; }
[[ "$APPLY_OUT" == *'dry-run: xray'* ]]
[[ -z "$(cat "$UPDATE_COMPONENT_CALLS")" ]]
[[ "$(run_count)" == "$RUNS_BEFORE" ]]
snapshot_dir "$ETC_DIR" "$TMPDIR_TEST/after-etc.txt"
snapshot_dir "$STATE_DIR" "$TMPDIR_TEST/after-state.txt"
snapshot_dir "$VERSIONS_DIR" "$TMPDIR_TEST/after-versions.txt"
diff -u "$TMPDIR_TEST/before-etc.txt" "$TMPDIR_TEST/after-etc.txt" > /dev/null \
  || { printf 'dry-run escribió en %s\n' "$ETC_DIR" >&2; exit 1; }
diff -u "$TMPDIR_TEST/before-state.txt" "$TMPDIR_TEST/after-state.txt" > /dev/null \
  || { printf 'dry-run escribió en %s\n' "$STATE_DIR" >&2; exit 1; }
diff -u "$TMPDIR_TEST/before-versions.txt" "$TMPDIR_TEST/after-versions.txt" > /dev/null \
  || { printf 'dry-run escribió en el registro de versiones\n' >&2; exit 1; }
[[ -z "$(ls -A "$FORBIDDEN_DIR")" ]] \
  || { printf 'dry-run llamó a: %s\n' "$(ls "$FORBIDDEN_DIR" | tr '\n' ' ')" >&2; exit 1; }

stage no-changes-exits-zero
M_XRAY=v26.3.27
M_ZIVPN=1.4.9
write_manifest
snapshot_dir "$STATE_DIR" "$TMPDIR_TEST/before-state.txt"
snapshot_dir "$VERSIONS_DIR" "$TMPDIR_TEST/before-versions.txt"
RUNS_BEFORE="$(run_count)"
BACKUP_BEFORE="$(wc -l < "$NEXORA_TUNNEL_BACKUP_CALLS")"
: > "$UPDATE_COMPONENT_CALLS"
run_apply --all --foreground
[[ "$APPLY_STATUS" == 0 ]] || { printf 'sin cambios salió %s:\n%s\n' "$APPLY_STATUS" "$APPLY_OUT" >&2; exit 1; }
[[ "$APPLY_OUT" == *'todo al día'* ]]
[[ -z "$(cat "$UPDATE_COMPONENT_CALLS")" ]]
[[ "$(run_count)" == "$RUNS_BEFORE" ]]
# El único efecto permitido es el respaldo previo obligatorio.
[[ "$(wc -l < "$NEXORA_TUNNEL_BACKUP_CALLS")" == $((BACKUP_BEFORE + 1)) ]]
snapshot_dir "$STATE_DIR" "$TMPDIR_TEST/after-state.txt"
snapshot_dir "$VERSIONS_DIR" "$TMPDIR_TEST/after-versions.txt"
diff -u "$TMPDIR_TEST/before-state.txt" "$TMPDIR_TEST/after-state.txt" > /dev/null \
  || { printf 'sin cambios escribió en %s\n' "$STATE_DIR" >&2; exit 1; }
diff -u "$TMPDIR_TEST/before-versions.txt" "$TMPDIR_TEST/after-versions.txt" > /dev/null \
  || { printf 'sin cambios escribió en el registro de versiones\n' >&2; exit 1; }
[[ -z "$(ls -A "$FORBIDDEN_DIR")" ]] \
  || { printf 'sin cambios llamó a: %s\n' "$(ls "$FORBIDDEN_DIR" | tr '\n' ' ')" >&2; exit 1; }

stage backup-failure-stops
M_XRAY=v26.3.33
write_manifest
RUNS_BEFORE="$(run_count)"
NEXORA_TUNNEL_TEST_BACKUP_FAIL=1
export NEXORA_TUNNEL_TEST_BACKUP_FAIL
run_apply --all --foreground
export NEXORA_TUNNEL_TEST_BACKUP_FAIL=0
[[ "$APPLY_STATUS" != 0 ]] || { printf 'con respaldo fallido el apply salió 0\n' >&2; exit 1; }
[[ "$APPLY_OUT" == *'respaldo previo falló'* ]]
[[ "$(run_count)" == "$RUNS_BEFORE" ]]

stage failure-stops-run
M_XRAY=v26.3.34
M_ZIVPN=1.4.14
M_SLOWDNS_SHA="$FF_SHA"
write_manifest
export UPDATE_COMPONENT_FAIL="zivpn"
: > "$UPDATE_COMPONENT_CALLS"
run_apply --all --foreground
export UPDATE_COMPONENT_FAIL=""
[[ "$APPLY_STATUS" != 0 ]] || { printf 'con zivpn fallido el apply salió 0\n' >&2; exit 1; }
[[ "$(grep -v '^doctor' "$UPDATE_COMPONENT_CALLS" | grep -v '^restart' | awk '{print $1}' | tr '\n' ' ')" == "xray zivpn " ]] \
  || { printf 'tras el fallo se siguió o faltó algo:\n%s\n' "$(cat "$UPDATE_COMPONENT_CALLS")" >&2; exit 1; }
RUN_DIR="$(latest_run_dir)"
[[ "$(cat "$RUN_DIR/status")" == failed ]]
grep -q "^xray	.*	done	" "$RUN_DIR/components.tsv"
grep -q "^zivpn	.*	failed	" "$RUN_DIR/components.tsv"
[[ "$(tx_status_of zivpn)" == ROLLED_BACK ]]
[[ "$(tx_status_of xray)" == COMMITTED ]]

stage continue-on-error
M_XRAY=v26.3.35
M_ZIVPN=1.4.15
M_SLOWDNS_SHA="$FF_SHA"
write_manifest
export UPDATE_COMPONENT_FAIL="zivpn"
: > "$UPDATE_COMPONENT_CALLS"
run_apply --all --foreground --continue-on-error
export UPDATE_COMPONENT_FAIL=""
[[ "$APPLY_STATUS" != 0 ]] || { printf 'con --continue-on-error y un fallo el apply salió 0\n' >&2; exit 1; }
[[ "$(grep -v '^doctor' "$UPDATE_COMPONENT_CALLS" | grep -v '^restart' | awk '{print $1}' | tr '\n' ' ')" == "xray zivpn slowdns " ]] \
  || { printf '--continue-on-error no siguió:\n%s\n' "$(cat "$UPDATE_COMPONENT_CALLS")" >&2; exit 1; }
RUN_DIR="$(latest_run_dir)"
[[ "$(cat "$RUN_DIR/status")" == failed ]]
grep -q "^zivpn	.*	failed	" "$RUN_DIR/components.tsv"
grep -q "^slowdns	.*	done	" "$RUN_DIR/components.tsv"

stage badvpn-rides-with-udp-custom
M_XRAY=v26.3.27
M_ZIVPN=1.4.9
M_SLOWDNS_SHA="$SLOWDNS_SHA"
M_UDP_SHA="$UDPCUSTOM_SHA"
M_BADVPN=1.999.131
write_manifest
: > "$UPDATE_COMPONENT_CALLS"
run_apply --all --foreground
[[ "$APPLY_STATUS" == 0 ]] || { printf 'badvpn apply salió %s:\n%s\n' "$APPLY_STATUS" "$APPLY_OUT" >&2; exit 1; }
[[ "$(grep -v '^doctor' "$UPDATE_COMPONENT_CALLS" | grep -v '^restart' | awk '{print $1}' | tr '\n' ' ')" == "udp-custom " ]] \
  || { printf 'badvpn no arrastró a udp-custom:\n%s\n' "$(cat "$UPDATE_COMPONENT_CALLS")" >&2; exit 1; }
[[ "$(registry_version badvpn)" == 1.999.131 ]]
M_BADVPN=1.999.131

stage xray-restart-last-and-tunnel-warning
M_XRAY=v26.3.36
write_manifest
: > "$UPDATE_COMPONENT_CALLS"
export SSH_CONNECTION="203.0.113.7 1234 22"
export NEXORA_TUNNEL_UPDATE_PUBLIC_IP=203.0.113.7
run_apply --only xray --foreground
unset SSH_CONNECTION NEXORA_TUNNEL_UPDATE_PUBLIC_IP
[[ "$APPLY_STATUS" == 0 ]] || { printf 'xray apply salió %s:\n%s\n' "$APPLY_STATUS" "$APPLY_OUT" >&2; exit 1; }
[[ "$APPLY_OUT" == *'pasa por el túnel Xray'* ]] \
  || { printf 'falta el aviso del túnel:\n%s\n' "$APPLY_OUT" >&2; exit 1; }
[[ "$(grep -c '^restart xray$' "$UPDATE_COMPONENT_CALLS")" == 1 ]]
[[ "$(grep '^xray' "$UPDATE_COMPONENT_CALLS")" == "xray defer=1" ]]

stage framework-no-reexec-in-tests
M_XRAY=v26.3.27
M_FRAMEWORK=1.0.3
# El manifiesto fija ssh = FRAMEWORK_VERSION: al subir el framework,
# ssh también sale "actualizar" y apply lo re-ejecuta.
M_SSH=1.0.3
write_manifest
: > "$UPDATE_COMPONENT_CALLS"
run_apply --all --foreground
[[ "$APPLY_STATUS" == 0 ]] || { printf 'framework apply salió %s:\n%s\n' "$APPLY_STATUS" "$APPLY_OUT" >&2; exit 1; }
[[ "$APPLY_OUT" == *'Re-ejecución tras framework omitida'* ]]
[[ "$(grep -v '^doctor' "$UPDATE_COMPONENT_CALLS" | grep -v '^restart' | awk '{print $1}' | tr '\n' ' ')" == "framework ssh " ]]
[[ "$(registry_version framework)" == 1.0.3 ]]
[[ "$(registry_version ssh)" == 1.0.3 ]]
RUN_DIR="$(latest_run_dir)"
[[ "$(cat "$RUN_DIR/status")" == "done" ]]
M_FRAMEWORK="$REPO_VERSION"
M_SSH=1.0.0
record_installed_version ssh 1.0.0 "" install

stage detach-by-default
M_XRAY=v26.3.37
M_ZIVPN=1.4.9
M_SLOWDNS_SHA="$SLOWDNS_SHA"
M_UDP_SHA="$UDPCUSTOM_SHA"
M_FRAMEWORK="$REPO_VERSION"
write_manifest
export NEXORA_TUNNEL_UPDATE_SELF="$TMPDIR_TEST/driver.sh"
: > "$UPDATE_COMPONENT_CALLS"
RUNS_BEFORE="$(run_count)"
run_apply --all
[[ "$APPLY_STATUS" == 0 ]] || { printf 'detach padre salió %s:\n%s\n' "$APPLY_STATUS" "$APPLY_OUT" >&2; exit 1; }
# Estas dos aserciones eran silenciosas (muerte por `set -e` sin
# mensaje): en CI el detach falló sin decir por qué. Ahora imprimen
# APPLY_OUT para diagnosticar.
[[ "$APPLY_OUT" == *'Actualización desacoplada: PID '* ]] || { printf 'el padre no desacopló:\n%s\n' "$APPLY_OUT" >&2; exit 1; }
DETACHED_LOG="$(printf '%s\n' "$APPLY_OUT" | grep '^Log: ' | cut -d' ' -f2- || true)"
[[ -n "$DETACHED_LOG" ]] || { printf 'el padre no imprimió el log:\n%s\n' "$APPLY_OUT" >&2; exit 1; }
# El hijo desacoplado crea la corrida y la termina; esperar como mucho 60 s.
# La corrida del hijo se identifica por DIFERENCIA (directorios nuevos
# frente a los de antes del detach), no por `latest_run_dir`: en CI las
# etapas corren tan rápido que varias corridas caen en el mismo segundo
# y el orden lexicográfico (`TIMESTAMP-PID`) no coincide con el orden de
# creación —en el run 46718899264 el bucle leyó la corrida de
# framework-no-reexec (20261201-184836-3932) en vez de la del hijo—.
RUNS_BEFORE_LIST_FILE="$TMPDIR_TEST/runs-before.txt"
find "$RUNS_DIR" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | sort > "$RUNS_BEFORE_LIST_FILE"
DETACHED_DONE=0
DETACHED_RUN_DIR=""
for _ in $(seq 1 120); do
  DETACHED_RUN_DIR="$(comm -13 "$RUNS_BEFORE_LIST_FILE" <(find "$RUNS_DIR" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | sort) | tail -n1)"
  if [[ -n "$DETACHED_RUN_DIR" && -f "$DETACHED_RUN_DIR/status" && "$(cat "$DETACHED_RUN_DIR/status")" == "done" ]]; then
    DETACHED_DONE=1
    RUN_DIR="$DETACHED_RUN_DIR"
    break
  fi
  sleep 0.5
done
[[ "$DETACHED_DONE" == 1 ]] || { printf 'el hijo desacoplado no terminó la corrida (corridas=%s, nueva=%s):\n%s\n--- corridas ---\n%s\n' "$(run_count)" "${DETACHED_RUN_DIR:-<ninguna>}" "$(tail -20 "$DETACHED_LOG" 2>/dev/null)" "$(for d in "$RUNS_DIR"/*/; do printf '%s status=%s\n' "$(basename "$d")" "$(cat "$d/status" 2>/dev/null)"; done)" >&2; exit 1; }
[[ -s "$DETACHED_LOG" ]] || { printf 'el log desacoplado está vacío: %s\n' "$DETACHED_LOG" >&2; exit 1; }
grep -q '^xray	.*	v26.3.37	done	' "$RUN_DIR/components.tsv" \
  || { printf 'xray no quedó done en %s:\n%s\n' "$RUN_DIR/components.tsv" "$(cat "$RUN_DIR/components.tsv" 2>/dev/null)" >&2; exit 1; }
[[ "$(grep -v '^doctor' "$UPDATE_COMPONENT_CALLS" | grep -v '^restart' | awk '{print $1}' | tr '\n' ' ')" == "xray " ]] \
  || { printf 'componentes del detach incorrectos:\n%s\n' "$(cat "$UPDATE_COMPONENT_CALLS")" >&2; exit 1; }
DETACHED_RUN_DIR="$RUN_DIR"

stage status-shows-run
STATUS_OUT="$(update_status 2>&1)"
[[ "$STATUS_OUT" == *'Estado: terminada'* ]]
[[ "$STATUS_OUT" == *'xray v26.3.27 -> v26.3.37 done'* ]]
[[ "$STATUS_OUT" == *"Log: $DETACHED_LOG"* ]]
STATUS_OUT="$(update_status --run "$(basename "$DETACHED_RUN_DIR")" 2>&1)"
[[ "$STATUS_OUT" == *'Estado: terminada'* ]]
if update_status --run no-existe >"$TMPDIR_TEST/status-bad.out" 2>&1; then
  printf 'status de corrida inexistente salió 0\n' >&2
  exit 1
fi

stage rollback-rejects-committed-without-force
RB_STATUS=0
( update_rollback_run --component xray ) >"$TMPDIR_TEST/rb-noforce.out" 2>&1 || RB_STATUS=$?
[[ "$RB_STATUS" != 0 ]] || { printf 'rollback de COMMITTED sin --force fue aceptado\n' >&2; exit 1; }
grep -q 'usa --force' "$TMPDIR_TEST/rb-noforce.out"
[[ "$(tx_status_of xray)" == COMMITTED ]]

stage rollback-component-with-force
RB_STATUS=0
( update_rollback_run --component xray --force ) >"$TMPDIR_TEST/rb-force.out" 2>&1 || RB_STATUS=$?
[[ "$RB_STATUS" == 0 ]] || { printf 'rollback --force salió %s:\n%s\n' "$RB_STATUS" "$(cat "$TMPDIR_TEST/rb-force.out")" >&2; exit 1; }
[[ "$(tx_status_of xray)" == ROLLED_BACK ]]
# El registro vuelve a la versión anterior (respaldada en la transacción).
[[ "$(registry_version xray)" == v26.3.36 ]]
[[ -s "$DETACHED_RUN_DIR/rollback.log" ]]
grep -q 'component=xray' "$DETACHED_RUN_DIR/rollback.log"

stage rollback-rejects-running-transaction
FAKE_RUN_DIR="$RUNS_DIR/99999999-999999-1"
mkdir -p "$FAKE_RUN_DIR" "$STATE_DIR/transactions/fake-running-tx"
printf 'RUNNING\n' > "$STATE_DIR/transactions/fake-running-tx/status"
printf 'done\n' > "$FAKE_RUN_DIR/status"
printf 'xray\tv26.3.27\tv26.3.99\tdone\tfake-running-tx\n' > "$FAKE_RUN_DIR/components.tsv"
RB_STATUS=0
( update_rollback_run --component xray ) >"$TMPDIR_TEST/rb-running.out" 2>&1 || RB_STATUS=$?
[[ "$RB_STATUS" != 0 ]] || { printf 'rollback de RUNNING fue aceptado\n' >&2; exit 1; }
grep -q 'RUNNING' "$TMPDIR_TEST/rb-running.out"
[[ "$(cat "$STATE_DIR/transactions/fake-running-tx/status")" == RUNNING ]]
rm -rf "$FAKE_RUN_DIR" "$STATE_DIR/transactions/fake-running-tx"

printf 'update run tests: ok\n'
