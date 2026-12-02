#!/usr/bin/env bash
# tests/unit/test-update-check.sh — `nexora-tunnel update check` comparativo.
#
# El check descarga y verifica el manifiesto firmado (firma RSA + esquema,
# ruta existente de lib/update.sh) y compara con lo instalado. Debe:
#   - no escribir fuera de directorios temporales,
#   - no reiniciar ningún servicio ni tocar apt/dpkg,
#   - salir 0 aunque haya componentes desactualizados, y no cero solo si
#     el manifiesto o su firma fallan.
# El manifiesto se sirve por HTTP en 127.0.0.1 con una clave RSA generada
# para el test; los binarios son falsos en PATH.
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
export NEXORA_TUNNEL_ROOT="$ROOT"

TMPDIR_TEST="$(mktemp -d /tmp/nexora-tunnel-update-check.XXXXXX)"
STUB_BIN="$TMPDIR_TEST/stubbin"
VERSIONS_DIR="$TMPDIR_TEST/versions"
ETC_DIR="$TMPDIR_TEST/etc"
STATE_DIR="$TMPDIR_TEST/state"
LOG_DIR="$TMPDIR_TEST/log"
FIXTURE_DIR="$TMPDIR_TEST/fixture"
FORBIDDEN_DIR="$TMPDIR_TEST/forbidden"
SLIPSTREAM_REPO="$TMPDIR_TEST/slipstream"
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
export NEXORA_TUNNEL_SLIPSTREAM_REPO="$SLIPSTREAM_REPO"
export NEXORA_TUNNEL_DRY_RUN=0
export NEXORA_TUNNEL_UPDATE_CHANNEL=stable
export NEXORA_TUNNEL_UPDATE_ALLOW_HTTP_LOOPBACK=1
export NEXORA_TUNNEL_UPDATE_PUBLIC_KEY="$FIXTURE_DIR/pub.pem"
export NEXORA_TUNNEL_ARCH=amd64
export FORBIDDEN_DIR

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
# Llamadas prohibidas en un check: si alguna se ejecuta, el test lo nota.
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

# Repo git real para SlipStream.
git -C "$SLIPSTREAM_REPO" init -q
git -C "$SLIPSTREAM_REPO" -c user.email=test@example.invalid -c user.name=test \
  commit -q --allow-empty -m init
SLIPSTREAM_HEAD="$(git -C "$SLIPSTREAM_REPO" rev-parse HEAD)"

# Clave RSA del test + registro previo de los componentes sin flag.
openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:3072 \
  -out "$FIXTURE_DIR/priv.pem" 2>/dev/null
openssl pkey -in "$FIXTURE_DIR/priv.pem" -pubout -out "$FIXTURE_DIR/pub.pem" 2>/dev/null
chmod 600 "$FIXTURE_DIR/pub.pem"

# lib/versions.sh solo para pre-sembrar el registro del test.
for file in common logging versions; do
  # shellcheck disable=SC1090
  source "$ROOT/lib/$file.sh"
done
record_installed_version badvpn 1.999.130 "" install
record_installed_version menu 1.0.0 "" install

ZERO_SHA=0000000000000000000000000000000000000000000000000000000000000000

sign_manifest() {
  openssl dgst -sha256 -sign "$FIXTURE_DIR/priv.pem" \
    -out "$FIXTURE_DIR/manifest.json.sig" "$FIXTURE_DIR/manifest.json"
}

# write_manifest <xray_version> <slowdns_artifact_sha> [componente-a-omitir]
# framework/installer siguen la VERSION del repo (la detección lee
# $ROOT/VERSION vía NEXORA_TUNNEL_INSTALL_DIR): con el manifiesto fijo en
# 1.0.0, el bump a 1.2.0 los marcaba "actualizar" y check-all-current
# fallaba aunque todo estuviera al día.
REPO_VERSION="$(tr -d '\r\n' < "$ROOT/VERSION")"
write_manifest() {
  local xray_version="$1" slowdns_sha="$2" omit="${3:-}"
  jq -n \
    --arg xray "$xray_version" \
    --arg repo_version "$REPO_VERSION" \
    --arg slowdns_sha "$slowdns_sha" \
    --arg udp_sha "$UDPCUSTOM_SHA" \
    --arg slip "$SLIPSTREAM_HEAD" \
    --arg zero "$ZERO_SHA" \
    '{
      channel: "stable",
      released_at: "2026-12-01T00:00:00Z",
      components: {
        framework: {version: $repo_version, changelog: "", artifacts: {all: {url: "https://example.invalid/framework.tar.gz", sha256: $zero}}},
        installer: {version: $repo_version, changelog: "", artifacts: {all: {url: "https://example.invalid/install.sh", sha256: $zero}}},
        xray: {version: $xray, changelog: "", artifacts: {amd64: {url: "https://example.invalid/xray.zip", sha256: $zero}}},
        hysteria2: {version: "app/v2.9.3", changelog: "", artifacts: {amd64: {url: "https://example.invalid/hysteria2", sha256: $zero}}},
        "sing-box": {version: "1.12.22", changelog: "", artifacts: {amd64: {url: "https://example.invalid/sing-box.deb", sha256: $zero}}},
        zivpn: {version: "1.4.9", changelog: "", artifacts: {amd64: {url: "https://example.invalid/zivpn", sha256: $zero}}},
        slowdns: {version: "b667b0d15be0589cd89cd2f997873296ceb07ce2", changelog: "", artifacts: {amd64: {url: "https://example.invalid/sldns-server", sha256: $slowdns_sha}}},
        "udp-custom": {version: "d7bb82abb6b36f1320bc349f36c0746b335a9ff9", changelog: "", artifacts: {amd64: {url: "https://example.invalid/udp-custom", sha256: $udp_sha}}},
        badvpn: {version: "1.999.130", changelog: "", artifacts: {}},
        slipstream: {version: $slip, changelog: "", artifacts: {}},
        webmin: {version: "2.111", changelog: "", artifacts: {}},
        ssh: {version: "1:9.2p1-2+deb12u4", changelog: "", artifacts: {}},
        menu: {version: "1.0.0", changelog: "", artifacts: {}}
      }
    }' > "$FIXTURE_DIR/manifest.json"
  if [[ -n "$omit" ]]; then
    jq --arg component "$omit" 'del(.components[$component])' \
      "$FIXTURE_DIR/manifest.json" > "$FIXTURE_DIR/manifest.tmp"
    mv "$FIXTURE_DIR/manifest.tmp" "$FIXTURE_DIR/manifest.json"
  fi
  sign_manifest
}

# Manifiesto inicial (todo al día) ANTES de arrancar el servidor: la
# comprobación de arranque pide manifest.json y debe existir ya.
write_manifest v26.3.27 "$SLOWDNS_SHA"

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

snapshot_dir() {
  (cd "$1" && find . -type f -exec sha256sum {} + 2>/dev/null | sort) > "$2" 2>/dev/null || : > "$2"
}

assert_no_side_effects() {
  local label="$1"
  snapshot_dir "$ETC_DIR" "$TMPDIR_TEST/after-etc.txt"
  snapshot_dir "$STATE_DIR" "$TMPDIR_TEST/after-state.txt"
  snapshot_dir "$VERSIONS_DIR" "$TMPDIR_TEST/after-versions.txt"
  diff -u "$TMPDIR_TEST/before-etc.txt" "$TMPDIR_TEST/after-etc.txt" > /dev/null \
    || { printf 'check %s escribió en %s\n' "$label" "$ETC_DIR" >&2; exit 1; }
  diff -u "$TMPDIR_TEST/before-state.txt" "$TMPDIR_TEST/after-state.txt" > /dev/null \
    || { printf 'check %s escribió en %s\n' "$label" "$STATE_DIR" >&2; exit 1; }
  diff -u "$TMPDIR_TEST/before-versions.txt" "$TMPDIR_TEST/after-versions.txt" > /dev/null \
    || { printf 'check %s escribió en el registro de versiones\n' "$label" >&2; exit 1; }
  [[ -z "$(ls -A "$FORBIDDEN_DIR")" ]] \
    || { printf 'check %s llamó a: %s\n' "$label" "$(ls "$FORBIDDEN_DIR" | tr '\n' ' ')" >&2; exit 1; }
}

run_check() {
  snapshot_dir "$ETC_DIR" "$TMPDIR_TEST/before-etc.txt"
  snapshot_dir "$STATE_DIR" "$TMPDIR_TEST/before-state.txt"
  snapshot_dir "$VERSIONS_DIR" "$TMPDIR_TEST/before-versions.txt"
  CHECK_STATUS=0
  CHECK_OUT="$(bash "$ROOT/bin/nexora-tunnel-update" check 2>"$TMPDIR_TEST/check-stderr.txt")" \
    || CHECK_STATUS=$?
}

stage check-all-current
write_manifest v26.3.27 "$SLOWDNS_SHA"
run_check
[[ "$CHECK_STATUS" == 0 ]] || { printf 'check salió %s\n' "$CHECK_STATUS" >&2; cat "$TMPDIR_TEST/check-stderr.txt" >&2; exit 1; }
[[ "$CHECK_OUT" == *'component | installed | available | action'* ]]
for component in framework installer xray hysteria2 sing-box zivpn slowdns udp-custom badvpn slipstream webmin ssh menu; do
  grep -q "^$component | .* | al día$" <<< "$CHECK_OUT" \
    || { printf 'el componente %s no salió "al día":\n%s\n' "$component" "$CHECK_OUT" >&2; exit 1; }
done
[[ "$CHECK_OUT" == *'todo al día'* ]]
assert_no_side_effects "todo al día"

stage check-compare-direct
DIRECT_OUT="$(versions_check_compare "$FIXTURE_DIR/manifest.json")"
[[ "$DIRECT_OUT" == *'todo al día'* ]]
[[ "$DIRECT_OUT" == *'xray | v26.3.27 | v26.3.27 | al día'* ]]

stage check-xray-outdated
write_manifest v26.3.28 "$SLOWDNS_SHA"
run_check
[[ "$CHECK_STATUS" == 0 ]]
[[ "$CHECK_OUT" == *'xray | v26.3.27 | v26.3.28 | actualizar'* ]]
[[ "$CHECK_OUT" != *'todo al día'* ]]
[[ "$CHECK_OUT" == *'1 componente(s) con actualización disponible.'* ]]
assert_no_side_effects "xray desactualizado"

stage check-slowdns-sha-outdated
FF_SHA=ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff
write_manifest v26.3.27 "$FF_SHA"
run_check
[[ "$CHECK_STATUS" == 0 ]]
[[ "$CHECK_OUT" == *"slowdns | $SLOWDNS_SHA | b667b0d15be0589cd89cd2f997873296ceb07ce2 | actualizar"* ]]
[[ "$CHECK_OUT" != *'todo al día'* ]]
assert_no_side_effects "slowdns desactualizado"

stage check-not-installed-and-no-manifest-entry
write_manifest v26.3.27 "$SLOWDNS_SHA" menu
mv "$STUB_BIN/zivpn" "$STUB_BIN/zivpn.bak"
rm -f "$VERSIONS_DIR/zivpn"
run_check
[[ "$CHECK_STATUS" == 0 ]]
[[ "$CHECK_OUT" == *'zivpn | - | 1.4.9 | no instalado'* ]]
[[ "$CHECK_OUT" == *'menu | 1.0.0 | - | sin manifiesto'* ]]
# "no instalado" y "sin manifiesto" no son "desactualizado".
[[ "$CHECK_OUT" == *'todo al día'* ]]
assert_no_side_effects "no instalado"
mv "$STUB_BIN/zivpn.bak" "$STUB_BIN/zivpn"

stage check-json
# `check --json` por el binario real: la misma comparación en JSON.
# xray desactualizado (v26.3.27 -> v26.3.28); framework al día en la
# versión del repo; zivpn sin manifiesto queda con version null.
write_manifest v26.3.28 "$SLOWDNS_SHA" zivpn
CHECK_STATUS=0
CHECK_JSON="$(bash "$ROOT/bin/nexora-tunnel-update" check --json 2>"$TMPDIR_TEST/check-json-stderr.txt")" \
  || CHECK_STATUS=$?
[[ "$CHECK_STATUS" == 0 ]] || { printf 'check --json salió %s\n' "$CHECK_STATUS" >&2; cat "$TMPDIR_TEST/check-json-stderr.txt" >&2; exit 1; }
[[ "$(jq -r '.channel' <<< "$CHECK_JSON")" == stable ]]
[[ "$(jq -r '.components.xray.version' <<< "$CHECK_JSON")" == v26.3.28 ]]
[[ "$(jq -r '.components.xray.installed' <<< "$CHECK_JSON")" == v26.3.27 ]]
[[ "$(jq -r '.components.xray.action' <<< "$CHECK_JSON")" == actualizar ]]
[[ "$(jq -r '.components.framework.version' <<< "$CHECK_JSON")" == "$REPO_VERSION" ]]
[[ "$(jq -r '.components.framework.action' <<< "$CHECK_JSON")" == "al día" ]]
[[ "$(jq -r '.components.zivpn.version' <<< "$CHECK_JSON")" == null ]]
[[ "$(jq -r '.components.zivpn.action' <<< "$CHECK_JSON")" == "sin manifiesto" ]]
[[ "$(jq -r '.outdated' <<< "$CHECK_JSON")" == 1 ]]
assert_no_side_effects "check --json"
write_manifest v26.3.27 "$SLOWDNS_SHA"

stage check-bad-signature
write_manifest v26.3.27 "$SLOWDNS_SHA"
# Truncar la firma: `openssl dgst -verify` lee solo los primeros bytes
# (tamaño de clave) e IGNORA bytes añadidos al final, así que añadir
# basura no la invalida; truncarla sí.
head -c 100 "$FIXTURE_DIR/manifest.json.sig" > "$FIXTURE_DIR/manifest.sig.tmp"
mv "$FIXTURE_DIR/manifest.sig.tmp" "$FIXTURE_DIR/manifest.json.sig"
if bash "$ROOT/bin/nexora-tunnel-update" check >"$TMPDIR_TEST/bad-sig-out.txt" 2>&1; then
  printf 'check con firma inválida fue aceptado\n' >&2
  exit 1
fi
grep -q 'firma del manifiesto' "$TMPDIR_TEST/bad-sig-out.txt" \
  || grep -q 'signature' "$TMPDIR_TEST/bad-sig-out.txt"

printf 'update check tests: ok\n'
