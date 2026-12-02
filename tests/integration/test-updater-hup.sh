#!/usr/bin/env bash
# tests/integration/test-updater-hup.sh — matar el apply con SIGHUP a mitad
# de componente (Fase 3, PLAN.md §3.5).
#
# El orquestador corre en su propio grupo de procesos (setsid). A mitad del
# componente slowdns (transacción real con un archivo víctima respaldado +
# sleep), se mata el GRUPO con HUP — lo que hace la muerte de una sesión
# SSH — y se comprueba:
#   - ese componente queda FAILED y su transacción ROLLED_BACK (rollback),
#   - el archivo víctima vuelve a su contenido original,
#   - el registro de corrida queda failed y muestra el fallo,
#   - el componente anterior (xray) queda done y no se toca.
# Comprobación estática: la trampa HUP existe en el orquestador.
# Todo stubbed: manifiesto firmado por HTTP local, binarios falsos en PATH,
# sin servicios reales.
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
export NEXORA_TUNNEL_ROOT="$ROOT"

TMPDIR_TEST="$(mktemp -d /tmp/nexora-tunnel-updater-hup.XXXXXX)"
STUB_BIN="$TMPDIR_TEST/stubbin"
VERSIONS_DIR="$TMPDIR_TEST/versions"
ETC_DIR="$TMPDIR_TEST/etc"
STATE_DIR="$TMPDIR_TEST/state"
LOG_DIR="$TMPDIR_TEST/log"
FIXTURE_DIR="$TMPDIR_TEST/fixture"
VICTIM="$TMPDIR_TEST/victim.txt"
mkdir -p "$STUB_BIN" "$VERSIONS_DIR" "$ETC_DIR" "$STATE_DIR" "$LOG_DIR" "$FIXTURE_DIR"
SERVER_PID=""
DRIVER_PID=""
cleanup() {
  if [[ -n "$DRIVER_PID" ]]; then
    kill -KILL -"$DRIVER_PID" 2>/dev/null || true
  fi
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
export NEXORA_TUNNEL_UPDATE_RUNS_DIR="$STATE_DIR/update-runs"
export NEXORA_TUNNEL_UPDATE_LOG_DIR="$LOG_DIR"
export NEXORA_TUNNEL_SLIPSTREAM_REPO="$TMPDIR_TEST/slipstream"
export NEXORA_TUNNEL_SECRETS_FILE="$ETC_DIR/secrets.env"
export NEXORA_TUNNEL_OPERATION_LOCK_FILE="$TMPDIR_TEST/operation.lock"
export NEXORA_TUNNEL_DRY_RUN=0
export NEXORA_TUNNEL_UPDATE_CHANNEL=stable
export NEXORA_TUNNEL_UPDATE_ALLOW_HTTP_LOOPBACK=1
export NEXORA_TUNNEL_UPDATE_PUBLIC_KEY="$FIXTURE_DIR/pub.pem"
export NEXORA_TUNNEL_ARCH=amd64
export NEXORA_TUNNEL_UPDATE_NO_REEXEC=1
export NEXORA_TUNNEL_BACKUP_CMD="$STUB_BIN/nexora-tunnel-backup"
export HUP_TEST_VICTIM="$VICTIM"

mkdir -p "$NEXORA_TUNNEL_SLIPSTREAM_REPO"
git -C "$NEXORA_TUNNEL_SLIPSTREAM_REPO" init -q
git -C "$NEXORA_TUNNEL_SLIPSTREAM_REPO" -c user.email=test@example.invalid -c user.name=test \
  commit -q --allow-empty -m init
SLIPSTREAM_HEAD="$(git -C "$NEXORA_TUNNEL_SLIPSTREAM_REPO" rev-parse HEAD)"

cat > "$STUB_BIN/nexora-tunnel-backup" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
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
cat > "$STUB_BIN/systemctl" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "$STUB_BIN"/*

UDPCUSTOM_SHA="$(sha256sum "$STUB_BIN/udp-custom" | awk '{print tolower($1)}')"

# Registro previo de los componentes sin flag (badvpn prefiere el registro;
# sin él, su SHA compilada lo marcaría desactualizado siempre).
printf 'version=1.999.130\nsha256=\ninstalled_at=2026-12-01T00:00:00+00:00\nsource=install\n' > "$VERSIONS_DIR/badvpn"
printf 'version=1.0.0\nsha256=\ninstalled_at=2026-12-01T00:00:00+00:00\nsource=install\n' > "$VERSIONS_DIR/menu"
# ssh registra FRAMEWORK_VERSION (registry-first, corrección Fase 3);
# el manifiesto fija ssh = FRAMEWORK_VERSION.
printf 'version=1.0.0\nsha256=\ninstalled_at=2026-12-01T00:00:00+00:00\nsource=install\n' > "$VERSIONS_DIR/ssh"

# Artefactos falsos servidos por el HTTP local (el prefetch los descarga y
# verifica su SHA de verdad).
cp "$STUB_BIN/sldns-server" "$FIXTURE_DIR/sldns-server"
printf 'stub-sldns-server-v2\n' > "$FIXTURE_DIR/sldns-server-v2"
SL2_SHA="$(sha256sum "$FIXTURE_DIR/sldns-server-v2" | awk '{print tolower($1)}')"
cp "$STUB_BIN/udp-custom" "$FIXTURE_DIR/udp-custom"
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

openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:3072 \
  -out "$FIXTURE_DIR/priv.pem" 2>/dev/null
openssl pkey -in "$FIXTURE_DIR/priv.pem" -pubout -out "$FIXTURE_DIR/pub.pem" 2>/dev/null
chmod 600 "$FIXTURE_DIR/pub.pem"

# Manifiesto provisional ANTES de arrancar el servidor (la comprobación de
# arranque pide manifest.json); el real se escribe con la base correcta
# una vez conocido el puerto.
printf '{"channel":"stable","released_at":"2026-12-01T00:00:00Z","components":{}}' > "$FIXTURE_DIR/manifest.json"
openssl dgst -sha256 -sign "$FIXTURE_DIR/priv.pem" \
  -out "$FIXTURE_DIR/manifest.json.sig" "$FIXTURE_DIR/manifest.json"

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
ARTIFACT_BASE="http://127.0.0.1:$PORT"

# Manifiesto real: xray y slowdns desactualizados; el resto, al día.
# framework/installer siguen la VERSION del repo (la detección lee
# $ROOT/VERSION): con el manifiesto fijo en 1.0.0, el bump a 1.2.0 los
# marcaba "actualizar" y el orquestador aplicaba el framework antes que
# xray, fuera de lo que este test quiere cubrir.
REPO_VERSION="$(tr -d '\r\n' < "$ROOT/VERSION")"
jq -n \
  --arg base "$ARTIFACT_BASE" \
  --arg repo_version "$REPO_VERSION" \
  --arg slowdns_sha "$SL2_SHA" \
  --arg udp_sha "$UDPCUSTOM_SHA" \
  --arg slip "$SLIPSTREAM_HEAD" \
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
      framework: {version: $repo_version, changelog: "", artifacts: {all: {url: ($base + "/framework.tar.gz"), sha256: $fw_sha}}},
      installer: {version: $repo_version, changelog: "", artifacts: {all: {url: ($base + "/install.sh"), sha256: $in_sha}}},
      xray: {version: "v26.3.28", changelog: "", artifacts: {amd64: {url: ($base + "/xray.zip"), sha256: $xr_sha}}},
      hysteria2: {version: "app/v2.9.3", changelog: "", artifacts: {amd64: {url: ($base + "/hysteria2"), sha256: $h2_sha}}},
      "sing-box": {version: "1.12.22", changelog: "", artifacts: {amd64: {url: ($base + "/sing-box.deb"), sha256: $sb_sha}}},
      zivpn: {version: "1.4.9", changelog: "", artifacts: {amd64: {url: ($base + "/zivpn"), sha256: $zv_sha}}},
      # slowdns apunta al artefacto v2 (su SHA difiere del binario instalado).
      slowdns: {version: "b667b0d15be0589cd89cd2f997873296ceb07ce2", changelog: "", artifacts: {amd64: {url: ($base + "/sldns-server-v2"), sha256: $slowdns_sha}}},
      "udp-custom": {version: "d7bb82abb6b36f1320bc349f36c0746b335a9ff9", changelog: "", artifacts: {amd64: {url: ($base + "/udp-custom"), sha256: $udp_sha}}},
      badvpn: {version: "1.999.130", changelog: "", ref: "1.999.130"},
      slipstream: {version: $slip, changelog: "", ref: $slip},
      webmin: {version: "2.111", changelog: ""},
      ssh: {version: "1.0.0", changelog: ""},
      menu: {version: "1.0.0", changelog: ""}
    }
  }' > "$FIXTURE_DIR/manifest.json"
openssl dgst -sha256 -sign "$FIXTURE_DIR/priv.pem" \
  -out "$FIXTURE_DIR/manifest.json.sig" "$FIXTURE_DIR/manifest.json"

# --- Driver: el orquestador con un update_component lento -----------------
# slowdns hace una transacción real (respaldo de la víctima + sleep 30) con
# la misma trampa que el update_component real (ERR INT TERM HUP); el resto
# de componentes se aplican rápido con transacción + registro reales.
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

update_component() {
  local component="$1" version=""
  version="$(update_manifest_version "$NEXORA_TUNNEL_UPDATE_RUN_DIR/manifest.json" "$component")"
  transaction_begin "update-$component-$version"
  trap 'transaction_fail "$?" "$BASH_LINENO" "$BASH_COMMAND"' ERR INT TERM HUP
  if [[ "$component" == slowdns ]]; then
    backup_path "$HUP_TEST_VICTIM"
    printf 'MODIFIED\n' > "$HUP_TEST_VICTIM"
    sleep 30
  fi
  update_record_component_version "$component" "$version" "$NEXORA_TUNNEL_UPDATE_RUN_DIR/manifest.json" \
    || log_warn "No se pudo registrar la versión instalada de $component."
  transaction_commit
  trap - ERR INT TERM HUP
  return 0
}

safe_restart_service() { return 0; }
module_doctor() { return 0; }

[[ "${1:-}" == apply ]] && shift
update_apply_all "$@"
DRIVER
chmod +x "$TMPDIR_TEST/driver.sh"

# Archivo víctima con su contenido original.
printf 'ORIGINAL\n' > "$VICTIM"

stage static-hup-trap
grep -q "trap 'update_run_on_signal HUP 129' HUP" "$ROOT/lib/update-run.sh"
grep -q "trap 'transaction_fail" "$ROOT/lib/update.sh"
grep -q 'ERR INT TERM HUP' "$ROOT/lib/update.sh"

stage hup-mid-component
setsid bash "$TMPDIR_TEST/driver.sh" apply --foreground --all --channel stable \
  >"$TMPDIR_TEST/driver.log" 2>&1 &
DRIVER_PID=$!
# Esperar a que slowdns esté a mitad (víctima modificada + transacción RUNNING).
MID=0
for _ in $(seq 1 30); do
  if [[ "$(cat "$VICTIM")" == MODIFIED ]]; then
    SLOW_TX="$(find "$STATE_DIR/transactions" -mindepth 1 -maxdepth 1 -type d -name '*update-slowdns-*' 2>/dev/null | sort | tail -n1)"
    if [[ -n "$SLOW_TX" && "$(cat "$SLOW_TX/status" 2>/dev/null)" == RUNNING ]]; then
      MID=1
      break
    fi
  fi
  sleep 0.5
done
[[ "$MID" == 1 ]] || { printf 'slowdns no llegó a mitad de componente\n' >&2; cat "$TMPDIR_TEST/driver.log" >&2; exit 1; }
# Matar el GRUPO con HUP, como haría la muerte de la sesión SSH.
kill -HUP -"$DRIVER_PID"
DRIVER_STATUS=0
for _ in $(seq 1 20); do
  if ! kill -0 "$DRIVER_PID" 2>/dev/null; then
    break
  fi
  sleep 0.5
done
if kill -0 "$DRIVER_PID" 2>/dev/null; then
  printf 'el driver sobrevivió a SIGHUP\n' >&2
  kill -KILL -"$DRIVER_PID" 2>/dev/null || true
  exit 1
fi
wait "$DRIVER_PID" 2>/dev/null || DRIVER_STATUS=$?
[[ "$DRIVER_STATUS" == 129 ]] || { printf 'el driver salió con %s, no 129 (HUP)\n' "$DRIVER_STATUS" >&2; cat "$TMPDIR_TEST/driver.log" >&2; exit 1; }
# El rollback del hijo es asíncrono respecto a la salida del padre: el
# padre sale 129 en cuanto su trampa HUP corre, sin esperar a que el hijo
# termine de restaurar. Esperar (acotado) a que la transacción llegue a
# ROLLED_BACK antes de afirmar nada sobre la víctima; sin esta espera el
# test leía la víctima antes de que el rollback terminara y fallaba de
# forma intermitente. Las aserciones de abajo no cambian.
ROLLED_BACK=0
for _ in $(seq 1 300); do
  if [[ "$(cat "$SLOW_TX/status" 2>/dev/null)" == ROLLED_BACK ]]; then
    ROLLED_BACK=1
    break
  fi
  sleep 0.1
done
[[ "$ROLLED_BACK" == 1 ]] || { printf 'la transacción slowdns no llegó a ROLLED_BACK (quedó en %s)\n' "$(cat "$SLOW_TX/status" 2>/dev/null)" >&2; cat "$TMPDIR_TEST/driver.log" >&2; exit 1; }
# La transacción de slowdns hizo rollback: víctima restaurada, ROLLED_BACK.
[[ "$(cat "$VICTIM")" == ORIGINAL ]] || { printf 'la víctima no se restauró: %s\n' "$(cat "$VICTIM")" >&2; exit 1; }
[[ "$(cat "$SLOW_TX/status")" == ROLLED_BACK ]] || { printf 'la transacción slowdns quedó en %s\n' "$(cat "$SLOW_TX/status")" >&2; exit 1; }
[[ -s "$SLOW_TX/error" ]]
# El registro de corrida quedó failed y muestra el fallo en slowdns.
RUN_DIR="$(find "$STATE_DIR/update-runs" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | sort | tail -n1)"
[[ -n "$RUN_DIR" ]]
[[ "$(cat "$RUN_DIR/status")" == failed ]]
grep -q "^xray	.*	done	" "$RUN_DIR/components.tsv"
grep -q "^slowdns	.*	failed	" "$RUN_DIR/components.tsv"
DRIVER_PID=""

printf 'updater hup tests: ok\n'
