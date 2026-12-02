#!/usr/bin/env bash
# tests/unit/test-versions.sh — lib/versions.sh: pins, registro y detección.
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
export NEXORA_TUNNEL_ROOT="$ROOT"
export NEXORA_TUNNEL_DRY_RUN=0

STUB_BIN="$(mktemp -d /tmp/nexora-tunnel-versions-stubbin.XXXXXX)"
VERSIONS_DIR="$(mktemp -d /tmp/nexora-tunnel-versions-registry.XXXXXX)"
INSTALL_DIR="$(mktemp -d /tmp/nexora-tunnel-versions-install.XXXXXX)"
STATE_DIR="$(mktemp -d /tmp/nexora-tunnel-versions-state.XXXXXX)"
SLIPSTREAM_REPO="$(mktemp -d /tmp/nexora-tunnel-versions-slipstream.XXXXXX)"
MENU_FILE="$(mktemp /tmp/nexora-tunnel-versions-menu.XXXXXX)"
export PATH="$STUB_BIN:$PATH"
export NEXORA_TUNNEL_VERSIONS_DIR="$VERSIONS_DIR"
export NEXORA_TUNNEL_INSTALL_DIR="$INSTALL_DIR"
export NEXORA_TUNNEL_STATE="$STATE_DIR"
export NEXORA_TUNNEL_MODULE_STATE_DIR="$STATE_DIR/modules"
export NEXORA_TUNNEL_SLIPSTREAM_REPO="$SLIPSTREAM_REPO"
export NEXORA_TUNNEL_MENU_FILE="$MENU_FILE"
export NEXORA_TUNNEL_VERSION=1.0.0
trap 'rm -rf "$STUB_BIN" "$VERSIONS_DIR" "$INSTALL_DIR" "$STATE_DIR" "$SLIPSTREAM_REPO" "$MENU_FILE"' EXIT

stage() { printf 'TEST: %s\n' "$1"; }

for file in common logging backup versions; do
  # shellcheck disable=SC1090
  source "$ROOT/lib/$file.sh"
done
# shellcheck disable=SC1090
source "$ROOT/lib/modules.sh"

printf '1.0.0\n' > "$INSTALL_DIR/VERSION"

# Binarios falsos con flags de versión.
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
cat > "$STUB_BIN/sshd" <<'EOF'
#!/usr/bin/env bash
printf 'OpenSSH_9.2p1, OpenSSL 3.0.13 30 Jan 2024\n' >&2
exit 1
EOF
chmod +x "$STUB_BIN"/*

# Repo git real para SlipStream.
git -C "$SLIPSTREAM_REPO" init -q
git -C "$SLIPSTREAM_REPO" -c user.email=test@example.invalid -c user.name=test \
  commit -q --allow-empty -m init
SLIPSTREAM_HEAD="$(git -C "$SLIPSTREAM_REPO" rev-parse HEAD)"

stage load-versions-env
# Los pins de versions.env; FRAMEWORK_VERSION debe ser igual al archivo
# VERSION del repo (ver abajo, línea con $ROOT/VERSION).
[[ "$(versions_env_value XRAY_VERSION)" == v26.3.27 ]]
[[ "$(versions_env_value HYSTERIA2_VERSION)" == app/v2.9.3 ]]
[[ "$(versions_env_value SINGBOX_VERSION)" == 1.12.22 ]]
[[ "$(versions_env_value ZIVPN_VERSION)" == 1.4.9 ]]
[[ "$(versions_env_value SLOWDNS_REF)" == b667b0d15be0589cd89cd2f997873296ceb07ce2 ]]
[[ "$(versions_env_value UDPCUSTOM_REF)" == d7bb82abb6b36f1320bc349f36c0746b335a9ff9 ]]
[[ "$(versions_env_value BADVPN_TAG)" == 1.999.130 ]]
[[ "$(versions_env_value SLIPSTREAM_REF)" == bc772dd07d9a136dbd7553b0da575526de207847 ]]
[[ "$(versions_env_value WEBMIN_VERSION)" == 2.111 ]]
# FRAMEWORK_VERSION debe ser igual al archivo VERSION del repo.
[[ "$(versions_env_value FRAMEWORK_VERSION)" == "$(tr -d '\r\n' < "$ROOT/VERSION")" ]]
if versions_env_value NO_SUCH_KEY >/dev/null 2>&1; then
  printf 'una clave inexistente devolvió un valor\n' >&2
  exit 1
fi

stage record-round-trip
FAKE_SHA=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
record_installed_version xray v26.3.27 "$FAKE_SHA" install
[[ -f "$VERSIONS_DIR/xray" ]]
[[ "$(stat -c '%a' "$VERSIONS_DIR")" == 700 ]]
[[ "$(stat -c '%a' "$VERSIONS_DIR/xray")" == 600 ]]
[[ "$(versions_registry_value xray version)" == v26.3.27 ]]
[[ "$(versions_registry_value xray sha256)" == "$FAKE_SHA" ]]
[[ "$(versions_registry_value xray source)" == install ]]
[[ -n "$(versions_registry_value xray installed_at)" ]]
# Re-registrar actualiza el archivo sin duplicar líneas.
record_installed_version xray v26.3.28 "" update
[[ "$(versions_registry_value xray version)" == v26.3.28 ]]
[[ "$(versions_registry_value xray source)" == update ]]
[[ "$(grep -c '^version=' "$VERSIONS_DIR/xray")" == 1 ]]
[[ "$(grep -c '^sha256=' "$VERSIONS_DIR/xray")" == 1 ]]

stage record-validation
if record_installed_version xray "" 2>/dev/null; then
  printf 'record sin versión fue aceptado\n' >&2
  exit 1
fi
if record_installed_version "" v26.3.27 2>/dev/null; then
  printf 'record sin componente fue aceptado\n' >&2
  exit 1
fi
if record_installed_version '../xray' v26.3.27 2>/dev/null; then
  printf 'record con componente inválido fue aceptado\n' >&2
  exit 1
fi
[[ ! -f "$VERSIONS_DIR/../xray" ]]

stage record-dry-run
(
  NEXORA_TUNNEL_DRY_RUN=1
  record_installed_version webmin 2.111
)
[[ ! -f "$VERSIONS_DIR/webmin" ]]

stage detection-version-flags
[[ "$(installed_version xray)" == v26.3.27 ]]
[[ "$(installed_version hysteria2)" == v2.9.3 ]]
[[ "$(installed_version sing-box)" == 1.12.22 ]]
[[ "$(installed_version zivpn)" == v1.4.9 ]]
[[ "$(installed_version framework)" == 1.0.0 ]]
[[ "$(installed_version installer)" == 1.0.0 ]]

stage detection-zivpn-help-and-sha
# Sin flag `version`: --help que menciona la versión.
cat > "$STUB_BIN/zivpn" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == version ]]; then exit 1; fi
printf 'udp-zivpn version 1.4.9\nUsage: zivpn server -c config.json\n'
EOF
chmod +x "$STUB_BIN/zivpn"
rm -f "$VERSIONS_DIR/zivpn"
[[ "$(installed_version zivpn)" == v1.4.9 ]]
# Sin ninguna versión expuesta: cae al SHA-256 del binario.
cat > "$STUB_BIN/zivpn" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
chmod +x "$STUB_BIN/zivpn"
ZIVPN_SHA="$(sha256sum "$STUB_BIN/zivpn" | awk '{print tolower($1)}')"
[[ "$(installed_version zivpn)" == "$ZIVPN_SHA" ]]
# Con registro, el registro manda sobre el SHA.
record_installed_version zivpn 1.4.9 "$ZIVPN_SHA" install
[[ "$(installed_version zivpn)" == 1.4.9 ]]

stage detection-sha-components
SLOWDNS_SHA="$(sha256sum "$STUB_BIN/sldns-server" | awk '{print tolower($1)}')"
[[ "$(installed_version slowdns)" == "$SLOWDNS_SHA" ]]
UDPCUSTOM_SHA="$(sha256sum "$STUB_BIN/udp-custom" | awk '{print tolower($1)}')"
[[ "$(installed_version udp-custom)" == "$UDPCUSTOM_SHA" ]]
# badvpn: el registro (tag) manda; sin registro, el SHA del binario.
record_installed_version badvpn 1.999.130 "" install
[[ "$(installed_version badvpn)" == 1.999.130 ]]
rm -f "$VERSIONS_DIR/badvpn"
BADVPN_SHA="$(sha256sum "$STUB_BIN/nexora-tunnel-badvpn-udpgw" | awk '{print tolower($1)}')"
[[ "$(installed_version badvpn)" == "$BADVPN_SHA" ]]
# slowdns sin binario: cae al registro.
mv "$STUB_BIN/sldns-server" "$STUB_BIN/sldns-server.bak"
record_installed_version slowdns b667b0d15be0589cd89cd2f997873296ceb07ce2 "$SLOWDNS_SHA" install
[[ "$(installed_version slowdns)" == b667b0d15be0589cd89cd2f997873296ceb07ce2 ]]
mv "$STUB_BIN/sldns-server.bak" "$STUB_BIN/sldns-server"

stage detection-dpkg-and-sshd
[[ "$(installed_version webmin)" == 2.111 ]]
[[ "$(installed_version ssh)" == 1:9.2p1-2+deb12u4 ]]
# Sin dpkg para openssh-server: cae a `sshd -V`.
cat > "$STUB_BIN/dpkg-query" <<'EOF'
#!/usr/bin/env bash
pkg="${@: -1}"
case "$pkg" in
  webmin) printf '2.111' ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$STUB_BIN/dpkg-query"
rm -f "$VERSIONS_DIR/ssh"
[[ "$(installed_version ssh)" == 9.2p1 ]]

stage detection-slipstream
[[ "$(installed_version slipstream)" == "$SLIPSTREAM_HEAD" ]]
NEXORA_TUNNEL_SLIPSTREAM_REPO=/nonexistent
rm -f "$VERSIONS_DIR/slipstream"
[[ -z "$(installed_version slipstream)" ]]
export NEXORA_TUNNEL_SLIPSTREAM_REPO="$SLIPSTREAM_REPO"

stage detection-framework-registry-fallback
rm -f "$INSTALL_DIR/VERSION"
record_installed_version framework 9.9.9 "" install
[[ "$(installed_version framework)" == 9.9.9 ]]
printf '1.0.0\n' > "$INSTALL_DIR/VERSION"
[[ "$(installed_version framework)" == 1.0.0 ]]

stage detection-menu
record_installed_version menu 1.0.0 "" install
[[ "$(installed_version menu)" == 1.0.0 ]]
rm -f "$VERSIONS_DIR/menu"
[[ -z "$(installed_version menu)" ]]
printf '#!/usr/bin/env bash\n# nexora-tunnel-version: 1.0.0\n' > "$MENU_FILE"
[[ "$(installed_version menu)" == 1.0.0 ]]

stage detection-unknown-component
[[ -z "$(installed_version no-such-component)" ]]

stage module-mapping
[[ "$(versions_component_for_module hysteria)" == sing-box ]]
[[ "$(versions_component_for_module legacy-all)" == menu ]]
[[ "$(versions_component_for_module xray)" == xray ]]
[[ "$(versions_env_key_for_component xray)" == XRAY_VERSION ]]
[[ "$(versions_env_key_for_component sing-box)" == SINGBOX_VERSION ]]
[[ "$(versions_env_key_for_component menu)" == FRAMEWORK_VERSION ]]
[[ "$(versions_env_key_for_component badvpn)" == BADVPN_TAG ]]
[[ -z "$(versions_env_key_for_component ssh)" ]]

stage record-module-install
rm -f "$VERSIONS_DIR/xray" "$VERSIONS_DIR/sing-box" "$VERSIONS_DIR/slowdns" \
  "$VERSIONS_DIR/ssh" "$VERSIONS_DIR/menu"
cat > "$STUB_BIN/dpkg-query" <<'EOF'
#!/usr/bin/env bash
pkg="${@: -1}"
case "$pkg" in
  webmin) printf '2.111' ;;
  openssh-server) printf '1:9.2p1-2+deb12u4' ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$STUB_BIN/dpkg-query"
versions_record_module_install xray
[[ "$(versions_registry_value xray version)" == v26.3.27 ]]
[[ "$(versions_registry_value xray source)" == install ]]
versions_record_module_install hysteria
[[ "$(versions_registry_value sing-box version)" == 1.12.22 ]]
versions_record_module_install slowdns
[[ "$(versions_registry_value slowdns version)" == b667b0d15be0589cd89cd2f997873296ceb07ce2 ]]
[[ "$(versions_registry_value slowdns sha256)" == "$SLOWDNS_SHA" ]]
versions_record_module_install ssh
# ssh registra FRAMEWORK_VERSION, no la versión dpkg detectada
# (corrección Fase 3: el manifiesto fija ssh = FRAMEWORK_VERSION).
[[ "$(versions_registry_value ssh version)" == "$(versions_env_value FRAMEWORK_VERSION)" ]]
versions_record_module_install legacy-all
[[ "$(versions_registry_value menu version)" == "$(versions_env_value FRAMEWORK_VERSION)" ]]

stage module-mark-installed-records-version
rm -f "$VERSIONS_DIR/xray" "$STATE_DIR/modules/xray"
module_mark_installed xray
[[ -f "$STATE_DIR/modules/xray" ]]
[[ "$(versions_registry_value xray version)" == v26.3.27 ]]
[[ "$(module_installed_version xray)" == v26.3.27 ]]
[[ "$(module_installed_version hysteria)" == 1.12.22 ]]
[[ "$(module_installed_version legacy-all)" == "$(versions_env_value FRAMEWORK_VERSION)" ]]

stage detection-registry-first-ssh-webmin
# Con registro, el registro manda aunque dpkg diga otra cosa (corrección
# Fase 3: el manifiesto fija ssh = FRAMEWORK_VERSION y webmin = pin, y la
# detección dpkg nunca los iguala).
record_installed_version ssh 1.0.0 "" install
record_installed_version webmin 2.111 "" install
[[ "$(installed_version ssh)" == 1.0.0 ]]
[[ "$(installed_version webmin)" == 2.111 ]]
# Cambiar el registro cambia lo detectado (dpkg sigue en 1:9.2p1-2+deb12u4 / 2.111).
record_installed_version ssh 9.9.9 "" update
record_installed_version webmin 9.9.9 "" update
[[ "$(installed_version ssh)" == 9.9.9 ]]
[[ "$(installed_version webmin)" == 9.9.9 ]]
# Sin registro, vuelve la detección dpkg.
rm -f "$VERSIONS_DIR/ssh" "$VERSIONS_DIR/webmin"
[[ "$(installed_version ssh)" == 1:9.2p1-2+deb12u4 ]]
[[ "$(installed_version webmin)" == 2.111 ]]
record_installed_version ssh 1.0.0 "" install
record_installed_version webmin 2.111 "" install

stage check-al-dia-ssh-webmin
# Registro == manifiesto para ssh y webmin: el check los marca "al día".
# Sin registro, dpkg 1:9.2p1-2+deb12u4 nunca igualaría FRAMEWORK_VERSION.
CHECK_MANIFEST="$(mktemp /tmp/nexora-tunnel-versions-check.XXXXXX.json)"
jq -n '{
  channel: "stable",
  released_at: "2026-12-01T00:00:00Z",
  components: {
    framework: {version: "1.0.0", changelog: ""},
    ssh: {version: "1.0.0", changelog: ""},
    webmin: {version: "2.111", changelog: ""}
  }
}' > "$CHECK_MANIFEST"
CHECK_OUT="$(versions_check_compare "$CHECK_MANIFEST")"
printf '%s\n' "$CHECK_OUT" | grep -q '^ssh | 1.0.0 | 1.0.0 | al día$'
printf '%s\n' "$CHECK_OUT" | grep -q '^webmin | 2.111 | 2.111 | al día$'
# Al subir el framework, ssh (registro 1.0.0) sale "actualizar" y apply
# lo re-ejecuta (drop-ins + validación).
jq '.components.ssh.version = "1.0.1" | .components.framework.version = "1.0.1"' \
  "$CHECK_MANIFEST" > "$CHECK_MANIFEST.2"
CHECK_OUT="$(versions_check_compare "$CHECK_MANIFEST.2")"
printf '%s\n' "$CHECK_OUT" | grep -q '^ssh | 1.0.0 | 1.0.1 | actualizar$'
rm -f "$CHECK_MANIFEST" "$CHECK_MANIFEST.2"

stage check-json
# La misma comparación en JSON (check --json): version es la disponible,
# installed la instalada (null si no se detecta), action la misma de la
# tabla; outdated cuenta los "actualizar". El manifiesto de esta etapa
# deja ssh y framework desactualizados (1.0.0 -> 1.0.1) y webmin al día.
jq -n '{
  channel: "stable",
  released_at: "2026-12-01T00:00:00Z",
  components: {
    framework: {version: "1.0.1", changelog: ""},
    ssh: {version: "1.0.1", changelog: ""},
    webmin: {version: "2.111", changelog: ""}
  }
}' > "$CHECK_MANIFEST"
CHECK_JSON="$(versions_check_compare_json "$CHECK_MANIFEST")"
[[ "$(jq -r '.channel' <<< "$CHECK_JSON")" == stable ]]
[[ "$(jq -r '.components.framework.version' <<< "$CHECK_JSON")" == 1.0.1 ]]
[[ "$(jq -r '.components.framework.installed' <<< "$CHECK_JSON")" == 1.0.0 ]]
[[ "$(jq -r '.components.framework.action' <<< "$CHECK_JSON")" == actualizar ]]
[[ "$(jq -r '.components.ssh.version' <<< "$CHECK_JSON")" == 1.0.1 ]]
[[ "$(jq -r '.components.ssh.action' <<< "$CHECK_JSON")" == actualizar ]]
[[ "$(jq -r '.components.webmin.action' <<< "$CHECK_JSON")" == "al día" ]]
[[ "$(jq -r '.components.xray.installed' <<< "$CHECK_JSON")" == v26.3.27 ]]
[[ "$(jq -r '.components.xray.version' <<< "$CHECK_JSON")" == null ]]
[[ "$(jq -r '.components.xray.action' <<< "$CHECK_JSON")" == "sin manifiesto" ]]
[[ "$(jq -r '.outdated' <<< "$CHECK_JSON")" == 2 ]]
# La tabla y el JSON coinciden componente a componente.
CHECK_OUT="$(versions_check_compare "$CHECK_MANIFEST")"
printf '%s\n' "$CHECK_OUT" | grep -q '^framework | 1.0.0 | 1.0.1 | actualizar$'
printf '%s\n' "$CHECK_OUT" | grep -q '^ssh | 1.0.0 | 1.0.1 | actualizar$'
printf '%s\n' "$CHECK_OUT" | grep -q '^webmin | 2.111 | 2.111 | al día$'
printf '%s\n' "$CHECK_OUT" | grep -q '2 componente(s) con actualización disponible.'
rm -f "$CHECK_MANIFEST"

stage version-normalize
[[ "$(versions_normalize app/v2.9.3)" == 2.9.3 ]]
[[ "$(versions_normalize v26.3.27)" == 26.3.27 ]]
[[ "$(versions_normalize 1.12.22)" == 1.12.22 ]]
[[ "$(versions_normalize 1:9.2p1-2+deb12u4)" == 1:9.2p1-2+deb12u4 ]]

printf 'versions tests: ok\n'
