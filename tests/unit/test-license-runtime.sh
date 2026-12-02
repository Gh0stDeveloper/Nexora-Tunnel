#!/usr/bin/env bash
set -Eeuo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

privileged() {
  if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then "$@"; else sudo "$@"; fi
}

key_expires_at="$(date -u -d '-2 days' +%Y-%m-%dT%H:%M:%SZ)"
activated_at="$(date -u -d '-3 days' +%Y-%m-%dT%H:%M:%SZ)"
lease_at="$(date -u -d '+6 hours' +%Y-%m-%dT%H:%M:%SZ)"
cat > "$TMP/license-state.env" <<EOF
NEXORA_TUNNEL_KEY_EXPIRES_AT='$key_expires_at'
NEXORA_TUNNEL_ACTIVATED_AT='$activated_at'
NEXORA_TUNNEL_INSTALLATION_PERMANENT=1
NEXORA_TUNNEL_RESELLER='Reseller Norte'
NEXORA_TUNNEL_LEASE_EXPIRES_AT='$lease_at'
NEXORA_TUNNEL_LICENSE_SUBJECT='203.0.113.10'
NEXORA_TUNNEL_INSTALLED_VERSION='1.0.0-rc.4'
NEXORA_TUNNEL_LAST_OPERATION='install'
EOF
printf 'test-activation-token\n' > "$TMP/activation.token"
chmod 600 "$TMP/license-state.env" "$TMP/activation.token"

status_output="$(NEXORA_TUNNEL_LICENSE_STATE_DIR="$TMP" bash "$ROOT/bin/nexora-tunnel-license" status)"
grep -Fq '1.0.0-rc.4' <<< "$status_output"
grep -Fq '203.0.113.10' <<< "$status_output"
grep -Fq 'Estado: permanente' <<< "$status_output"
grep -Fq 'Reseller: Reseller Norte' <<< "$status_output"
grep -Fq "$key_expires_at" <<< "$status_output"
grep -Fq 'solo termina por revocación' <<< "$status_output"

# MEN-L5: con un lease registrado, `remaining` mide la cuenta atrás del
# lease (aquí ~6 h), no "permanente"; "permanente" solo sale sin lease.
remaining_output="$(NEXORA_TUNNEL_LICENSE_STATE_DIR="$TMP" bash "$ROOT/bin/nexora-tunnel-license" remaining)"
[[ "$remaining_output" =~ ^0d\ 0[56]h\ [0-9]{2}m$ ]]
mkdir -p "$TMP/no-lease"
cp "$TMP/activation.token" "$TMP/no-lease/activation.token"
grep -v '^NEXORA_TUNNEL_LEASE_EXPIRES_AT=' "$TMP/license-state.env" > "$TMP/no-lease/license-state.env"
chmod 600 "$TMP/no-lease/license-state.env" "$TMP/no-lease/activation.token"
[[ "$(NEXORA_TUNNEL_LICENSE_STATE_DIR="$TMP/no-lease" bash "$ROOT/bin/nexora-tunnel-license" remaining)" == permanente ]]
[[ "$(NEXORA_TUNNEL_LICENSE_STATE_DIR="$TMP" bash "$ROOT/bin/nexora-tunnel-license" reseller)" == 'Reseller Norte' ]]

for file in \
  "$ROOT/bin/nexora-tunnel-license" \
  "$ROOT/bin/nexora-tunnel-install-license-runtime" \
  "$ROOT/bin/nexora-tunnel-private-install" \
  "$ROOT/bin/nexora-tunnel-private-upgrade"; do
  bash -n "$file"
done

# Reproduce el fallo de rc.13: el actualizador está presente y legible, pero el
# tarball comercial lo entregó sin bit ejecutable. El entrypoint debe restaurar
# 0700 y ejecutarlo mediante bash, no informar que el archivo está ausente.
private_package="$TMP/private-package"
mkdir -p "$private_package/bin"
cp "$ROOT/bin/nexora-tunnel-private-install" "$private_package/bin/nexora-tunnel-private-install"
cat > "$private_package/bin/nexora-tunnel-private-upgrade" <<'UPGRADE'
#!/usr/bin/env bash
set -Eeuo pipefail
printf 'private-upgrade-executed\n'
UPGRADE
chmod 0600 "$private_package/bin/nexora-tunnel-private-upgrade"
if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then
  private_upgrade_output="$(
    env \
      NEXORA_TUNNEL_LICENSE_PREVALIDATED=1 \
      NEXORA_TUNNEL_OPERATION=upgrade \
      NEXORA_TUNNEL_PRIVATE_PACKAGE_ROOT="$private_package" \
      bash "$private_package/bin/nexora-tunnel-private-install"
  )"
else
  private_upgrade_output="$(
    sudo -E env \
      NEXORA_TUNNEL_LICENSE_PREVALIDATED=1 \
      NEXORA_TUNNEL_OPERATION=upgrade \
      NEXORA_TUNNEL_PRIVATE_PACKAGE_ROOT="$private_package" \
      bash "$private_package/bin/nexora-tunnel-private-install"
  )"
fi
[[ "$private_upgrade_output" == private-upgrade-executed ]]
[[ "$(privileged stat -c '%a' "$private_package/bin/nexora-tunnel-private-upgrade")" == 700 ]]

grep -Fq '[[ -f "$private_updater" && -r "$private_updater" ]]' "$ROOT/bin/nexora-tunnel-private-install"
grep -Fq 'chmod 0700 "$private_updater"' "$ROOT/bin/nexora-tunnel-private-install"

license_runtime="$ROOT/bin/nexora-tunnel-license"
grep -Fq 'flock -w 30 9' "$license_runtime"
grep -Fq 'atomic_update_lease' "$license_runtime"
grep -Fq 'PUBLIC_KEY_FILE=' "$license_runtime"
grep -Fq 'verify_public_key "$PUBLIC_KEY_FILE"' "$license_runtime"
grep -Fq -- '--data-binary "@$request_file"' "$license_runtime"
grep -Fq 'NEXORA_TUNNEL_INSTALLATION_PERMANENT' "$license_runtime"
! grep -Fq 'expires_at <= current_time' "$license_runtime"

# Ejercita una renovación firmada cuando la key informativa ya venció.
openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$TMP/private.pem" >/dev/null 2>&1
openssl pkey -in "$TMP/private.pem" -pubout -out "$TMP/license-public.pem" >/dev/null 2>&1
public_sha="$(sha256sum "$TMP/license-public.pem" | awk '{print $1}')"
new_lease="$(date -u -d '+12 hours' +%Y-%m-%dT%H:%M:%SZ)"
activation_id='11111111-2222-3333-4444-555555555555'
cat > "$TMP/lease.payload" <<EOF
status=active
lease_expires_at=$new_lease
subject=203.0.113.10
product=nexora-tunnel
activation_id=$activation_id
EOF
openssl dgst -sha256 -sign "$TMP/private.pem" -out "$TMP/lease.sig" "$TMP/lease.payload"
signature="$(base64 -w0 "$TMP/lease.sig")"
jq -n --arg lease "$new_lease" --arg activation_id "$activation_id" --arg signature "$signature" \
  '{status:"active",lease_expires_at:$lease,subject:"203.0.113.10",product:"nexora-tunnel",activation_id:$activation_id,signature:$signature}' \
  > "$TMP/lease-response.json"

mkdir -p "$TMP/mock-bin"
cat > "$TMP/mock-bin/curl" <<'MOCK'
#!/usr/bin/env bash
set -Eeuo pipefail
printf '%q ' "$@" >> "$MOCK_CURL_LOG"
printf '\n' >> "$MOCK_CURL_LOG"
url="${!#}"
if [[ "$url" == https://api.ipify.org ]]; then
  printf '203.0.113.10'
  exit 0
fi
if [[ "$url" == https://license.test/lease ]]; then
  output=""
  previous=""
  for argument in "$@"; do
    [[ "$previous" == -o ]] && output="$argument"
    previous="$argument"
  done
  [[ -n "$output" ]]
  cp "$MOCK_LEASE_RESPONSE" "$output"
  printf '200'
  exit 0
fi
echo "unexpected curl URL: $url" >&2
exit 70
MOCK
chmod 700 "$TMP/mock-bin/curl"
: > "$TMP/curl.log"

renew_env=(
  PATH="$TMP/mock-bin:$PATH"
  MOCK_CURL_LOG="$TMP/curl.log"
  MOCK_LEASE_RESPONSE="$TMP/lease-response.json"
  NEXORA_TUNNEL_LICENSE_STATE_DIR="$TMP"
  NEXORA_TUNNEL_LICENSE_PUBLIC_KEY_FILE="$TMP/license-public.pem"
  NEXORA_TUNNEL_LICENSE_PUBLIC_KEY_SHA256="$public_sha"
  NEXORA_TUNNEL_LICENSE_LOCK_FILE="$TMP/license.lock"
  NEXORA_TUNNEL_LEASE_ENDPOINT=https://license.test/lease
  NEXORA_TUNNEL_LICENSE_PUBLIC_KEY_URL=https://keys.test/public.pem
)
if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then
  env "${renew_env[@]}" bash "$license_runtime" renew --quiet
else
  sudo -E env "${renew_env[@]}" bash "$license_runtime" renew --quiet
fi

privileged grep -Fq "NEXORA_TUNNEL_LEASE_EXPIRES_AT=$new_lease" "$TMP/license-state.env"
[[ "$(privileged grep -c '^NEXORA_TUNNEL_LEASE_EXPIRES_AT=' "$TMP/license-state.env")" == 1 ]]
privileged grep -Fq "NEXORA_TUNNEL_KEY_EXPIRES_AT='$key_expires_at'" "$TMP/license-state.env"
privileged grep -Fq "NEXORA_TUNNEL_RESELLER='Reseller Norte'" "$TMP/license-state.env"
[[ "$(privileged stat -c '%a' "$TMP/license-state.env")" == 600 ]]
grep -Fq 'https://license.test/lease' "$TMP/curl.log"
! grep -Fq 'https://keys.test/public.pem' "$TMP/curl.log"

runtime_installer="$ROOT/bin/nexora-tunnel-install-license-runtime"
grep -Fq 'nexora-tunnel-license-renew.timer' "$runtime_installer"
# MEN-H7: el actualizador ya no descarga install.sh sin firmar; usa el
# manifiesto firmado (URL + clave pública + firma .sig + artefacto installer).
! grep -Fq 'duckdns.org/install.sh' "$runtime_installer"
grep -Fq 'NEXORA_TUNNEL_STABLE_MANIFEST_URL' "$runtime_installer"
grep -Fq 'releases/latest/download/manifest.json' "$runtime_installer"
grep -Fq 'manifest.json.sig' "$runtime_installer"
grep -Fq 'openssl dgst -sha256 -verify' "$runtime_installer"
grep -Fq -- '--arg component installer' "$runtime_installer"
grep -Fq 'NEXORA_TUNNEL_UPGRADE_EXPECTED_VERSION' "$runtime_installer"
grep -Fq 'update-public.pem' "$runtime_installer"
grep -Fq 'install.sh" upgrade' "$runtime_installer"
grep -Fq 'NEXORA_TUNNEL_BRANDED_MENU=1' "$runtime_installer"
grep -Fq 'nexora-tunnel-arm64-menu' "$runtime_installer"
grep -Fq 'Activación: permanente' "$runtime_installer"
grep -Fq 'nexora-tunnel-license reseller' "$runtime_installer"
grep -Fq '@Gh0stDeveloper' "$runtime_installer"
grep -Fq '@Jotchua_DevzZ' "$runtime_installer"

optimized_menu="$ROOT/bin/nexora-tunnel-arm64-menu"
# El panel optimizado inserta códigos de color entre la etiqueta y el valor.
# Validamos los elementos semánticos y la consulta dinámica al runtime, no una
# cadena literal acoplada al formato visual del menú anterior.
grep -Fq 'ACTIVACIÓN:' "$optimized_menu"
grep -Fq 'permanente' "$optimized_menu"
grep -Fq 'nexora-tunnel-license reseller' "$optimized_menu"
grep -Fq 'Estado de licencia' "$optimized_menu"

upgrade="$ROOT/bin/nexora-tunnel-private-upgrade"
grep -Fq 'transaction_begin licensed-framework-upgrade' "$upgrade"
grep -Fq 'backup_paths' "$upgrade"
grep -Fq 'install_framework' "$upgrade"
grep -Fq 'nexora-tunnel-install-license-runtime' "$upgrade"
grep -Fq 'module_validate "$module"' "$upgrade"
grep -Fq 'nexora-tunnel-license status' "$upgrade"
grep -Fq 'systemctl is-active --quiet nexora-tunnel-license-renew.timer' "$upgrade"
commit_line="$(grep -nF 'transaction_commit' "$upgrade" | cut -d: -f1)"
validation_line="$(grep -nF 'module_validate "$module"' "$upgrade" | cut -d: -f1)"
runtime_line="$(grep -nF 'nexora-tunnel-install-license-runtime' "$upgrade" | tail -n1 | cut -d: -f1)"
[[ "$commit_line" -gt "$validation_line" && "$commit_line" -gt "$runtime_line" ]]

commit_line="$(grep -nF 'transaction_commit' "$upgrade" | cut -d: -f1)"
validation_line="$(grep -nF 'module_validate "$module"' "$upgrade" | cut -d: -f1)"
runtime_line="$(grep -nF 'nexora-tunnel-install-license-runtime' "$upgrade" | tail -n1 | cut -d: -f1)"
[[ "$commit_line" -gt "$validation_line" && "$commit_line" -gt "$runtime_line" ]]
# MEN-H7: la actualización privada verifica la versión instalada contra la
# del paquete antes de confirmar.
grep -Fq 'expected_version' "$upgrade"
grep -Fq 'no coincide con la del paquete' "$upgrade"

# MEN-H7: cableado del manifiesto firmado (URL por defecto, caso installer,
# comando upgrade, clave pública). La URL estable es el mismo literal en
# lib/update.sh, config/nexora-tunnel.env.example y el actualizador generado.
update_lib="$ROOT/lib/update.sh"
grep -Fq 'releases/latest/download/manifest.json' "$update_lib"
grep -Fq 'installer)' "$update_lib"
grep -Fq 'update_verify_installed_version' "$update_lib"
grep -Fq 'NEXORA_TUNNEL_UPGRADE_EXPECTED_VERSION' "$update_lib"
grep -Fq 'NEXORA_TUNNEL_UPGRADE_MANIFEST_URL' "$update_lib"
grep -Fq 'El manifiesto o su firma llegaron vacíos' "$update_lib"
installer_sh="$ROOT/install.sh"
grep -Fq 'upgrade)' "$installer_sh"
grep -Fq 'bootstrap_upgrade_from_manifest' "$installer_sh"
grep -Fq 'bootstrap_validate_url' "$installer_sh"
grep -Fq 'upgrade_verify_installed_version' "$installer_sh"
grep -Fq 'install_update_public_key_if_shipped' "$installer_sh"
grep -Fq 'upgrade_installed_modules' "$installer_sh"
grep -Fq 'releases/latest/download/manifest.json' "$ROOT/config/nexora-tunnel.env.example"
grep -Fq 'releases/latest/download/manifest.json' "$runtime_installer"
for file in \
  "$ROOT/lib/update.sh" \
  "$ROOT/install.sh" \
  "$ROOT/bin/nexora-tunnel-update" \
  "$ROOT/bin/nexora-tunnel-install-license-runtime" \
  "$ROOT/bin/nexora-tunnel-private-upgrade" \
  "$ROOT/scripts/build-update-manifest.sh"; do
  bash -n "$file"
done
if command -v python3 >/dev/null 2>&1 && python3 -c 'import yaml' 2>/dev/null; then
  python3 -c 'import sys, yaml; yaml.safe_load(open(sys.argv[1])); yaml.safe_load(open(sys.argv[2]))' \
    "$ROOT/.github/workflows/publish-update-manifest.yml" \
    "$ROOT/.github/workflows/signed-update-integration.yml"
fi
# El publicador de releases exige la clave privada como secreto y la pública
# en el repo; el constructor del manifiesto exige que sean pareja.
grep -Fq 'NEXORA_TUNNEL_UPDATE_SIGNING_KEY' "$ROOT/.github/workflows/publish-update-manifest.yml"
grep -Fq 'config/update-public.pem' "$ROOT/.github/workflows/publish-update-manifest.yml"
grep -Fq 'manifest.json.sig' "$ROOT/.github/workflows/publish-update-manifest.yml"
grep -Fq 'build-update-manifest.sh' "$ROOT/.github/workflows/publish-update-manifest.yml"
grep -Fq 'components:' "$ROOT/scripts/build-update-manifest.sh"
grep -Fq 'installer:' "$ROOT/scripts/build-update-manifest.sh"
grep -Fq 'framework:' "$ROOT/scripts/build-update-manifest.sh"

# MEN-H7: flujo funcional del manifiesto firmado con stubs. Se sirve un
# manifiesto firmado por HTTP loopback y se ejercita lib/update.sh (caso
# installer) sin tocar /opt, sin systemctl y sin root: el instalador stub
# solo registra la invocación y deja VERSION con la versión esperada.
if command -v python3 >/dev/null 2>&1; then
  manifest_port=$((18000 + $$ % 1000))
  manifest_dir="$TMP/update-server"
  mkdir -p "$manifest_dir" "$TMP/fake-install"
  openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$TMP/update-private.pem" >/dev/null 2>&1
  openssl pkey -in "$TMP/update-private.pem" -pubout -out "$TMP/update-public.pem" >/dev/null 2>&1
  cat > "$manifest_dir/install.sh" <<'STUB'
#!/usr/bin/env bash
set -Eeuo pipefail
marker="${NEXORA_TUNNEL_INSTALLER_MARKER:-/tmp/nexora-tunnel-installer-marker}"
printf 'args:%s\n' "$*" >> "$marker"
printf 'expected:%s\n' "${NEXORA_TUNNEL_UPGRADE_EXPECTED_VERSION:-}" >> "$marker"
install_dir="${NEXORA_TUNNEL_INSTALL_DIR:-/opt/nexora-tunnel}"
mkdir -p "$install_dir"
printf '%s\n' "${NEXORA_TUNNEL_UPGRADE_EXPECTED_VERSION:-}" > "$install_dir/VERSION"
STUB
  chmod 700 "$manifest_dir/install.sh"
  printf 'framework-dummy\n' > "$manifest_dir/framework.tar.gz"
  build_manifest() {
    local installer_sha framework_sha include_installer="$1"
    installer_sha="$(sha256sum "$manifest_dir/install.sh" | awk '{print tolower($1)}')"
    framework_sha="$(sha256sum "$manifest_dir/framework.tar.gz" | awk '{print tolower($1)}')"
    if [[ "$include_installer" == 1 ]]; then
      jq -n --arg installer_sha "$installer_sha" --arg framework_sha "$framework_sha" --arg port "$manifest_port" '{
        channel: "stable",
        released_at: "2026-07-26T00:00:00Z",
        components: {
          installer: {
            version: "9.9.9-test",
            changelog: "test",
            artifacts: { all: { url: ("http://127.0.0.1:" + $port + "/install.sh"), sha256: $installer_sha } }
          },
          framework: {
            version: "9.9.9-test",
            changelog: "test",
            artifacts: { all: { url: ("http://127.0.0.1:" + $port + "/framework.tar.gz"), sha256: $framework_sha } }
          }
        }
      }' > "$manifest_dir/manifest.json"
    else
      jq -n --arg framework_sha "$framework_sha" --arg port "$manifest_port" '{
        channel: "stable",
        released_at: "2026-07-26T00:00:00Z",
        components: {
          framework: {
            version: "9.9.9-test",
            changelog: "test",
            artifacts: { all: { url: ("http://127.0.0.1:" + $port + "/framework.tar.gz"), sha256: $framework_sha } }
          }
        }
      }' > "$manifest_dir/manifest.json"
    fi
    openssl dgst -sha256 -sign "$TMP/update-private.pem" \
      -out "$manifest_dir/manifest.json.sig" "$manifest_dir/manifest.json"
  }
  build_manifest 1
  (cd "$manifest_dir" && exec python3 -m http.server "$manifest_port" --bind 127.0.0.1 >/dev/null 2>&1) &
  server_pid=$!
  trap 'kill "$server_pid" 2>/dev/null || true; rm -rf "$TMP"' EXIT
  for _ in $(seq 1 30); do
    curl -fsS "http://127.0.0.1:$manifest_port/manifest.json" >/dev/null 2>&1 && break
    sleep 1
  done
  # Stubs de las dependencias de lib/update.sh para este bloque.
  update_test_env() {
    die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
    log_info() { printf 'INFO: %s\n' "$*" >&2; }
    log_success() { printf 'OK: %s\n' "$*" >&2; }
    log_warn() { printf 'WARN: %s\n' "$*" >&2; }
    log_debug() { :; }
    log_dry() { :; }
    run_cmd() { "$@"; }
    validate_private_env_file() { [[ -r "$1" ]] || die "Falta: $1"; }
    normalize_architecture() { printf 'amd64'; }
    transaction_begin() { :; }
    transaction_commit() { :; }
    transaction_fail() { :; }
    backup_path() { :; }
    backup_paths() { :; }
    export NEXORA_TUNNEL_UPDATE_CHANNEL="${NEXORA_TUNNEL_UPDATE_CHANNEL:-stable}"
    export NEXORA_TUNNEL_ARCH=amd64
    export NEXORA_TUNNEL_STABLE_MANIFEST_URL="${NEXORA_TUNNEL_STABLE_MANIFEST_URL:-http://127.0.0.1:$manifest_port/manifest.json}"
    export NEXORA_TUNNEL_TESTING_MANIFEST_URL=""
    export NEXORA_TUNNEL_UPDATE_PUBLIC_KEY="${NEXORA_TUNNEL_UPDATE_PUBLIC_KEY:-$TMP/update-public.pem}"
    export NEXORA_TUNNEL_UPDATE_ALLOW_HTTP_LOOPBACK=1
    export NEXORA_TUNNEL_DRY_RUN=0
    export NEXORA_TUNNEL_INSTALL_DIR="$TMP/fake-install"
    export NEXORA_TUNNEL_INSTALLER_MARKER="$TMP/installer.marker"
    # shellcheck disable=SC1091
    source "$ROOT/lib/update.sh"
  }
  # Caso válido: manifiesto + firma + clave -> el instalador se ejecuta y la
  # versión instalada queda verificada contra el manifiesto.
  rm -f "$TMP/installer.marker"
  ( update_test_env; update_component installer )
  grep -Fq 'args:upgrade' "$TMP/installer.marker"
  grep -Fq 'expected:9.9.9-test' "$TMP/installer.marker"
  [[ "$(cat "$TMP/fake-install/VERSION")" == 9.9.9-test ]]
  # Manifiesto manipulado (firma ya no válida) -> falla cerrado, nada ejecutado.
  rm -f "$TMP/installer.marker"
  jq '.released_at="tampered"' "$manifest_dir/manifest.json" > "$manifest_dir/manifest.tampered"
  mv "$manifest_dir/manifest.tampered" "$manifest_dir/manifest.json"
  if ( update_test_env; update_component installer ); then
    echo 'MEN-H7: manifiesto manipulado aceptado' >&2
    exit 1
  fi
  [[ ! -e "$TMP/installer.marker" ]]
  build_manifest 1
  # Sin firma -> falla cerrado.
  rm -f "$TMP/installer.marker"
  mkdir -p "$TMP/w-missing-sig" "$TMP/w-missing-key" "$TMP/w-bad-channel"
  mv "$manifest_dir/manifest.json.sig" "$manifest_dir/manifest.json.sig.bak"
  if ( update_test_env; update_fetch_verified_manifest "$TMP/w-missing-sig" ); then
    echo 'MEN-H7: manifiesto sin firma aceptado' >&2
    exit 1
  fi
  mv "$manifest_dir/manifest.json.sig.bak" "$manifest_dir/manifest.json.sig"
  [[ ! -e "$TMP/installer.marker" ]]
  # Sin clave pública -> falla cerrado antes de descargar nada.
  if ( NEXORA_TUNNEL_UPDATE_PUBLIC_KEY="$TMP/no-such-key.pem" update_test_env; update_fetch_verified_manifest "$TMP/w-missing-key" ); then
    echo 'MEN-H7: manifiesto aceptado sin clave pública' >&2
    exit 1
  fi
  # Canal inválido -> falla cerrado.
  if ( NEXORA_TUNNEL_UPDATE_CHANNEL=bogus update_test_env; update_fetch_verified_manifest "$TMP/w-bad-channel" ); then
    echo 'MEN-H7: canal inválido aceptado' >&2
    exit 1
  fi
  # Manifiesto sin artefacto installer -> falla cerrado, nada ejecutado.
  rm -f "$TMP/installer.marker"
  build_manifest 0
  if ( update_test_env; update_component installer ); then
    echo 'MEN-H7: manifiesto sin installer aceptado' >&2
    exit 1
  fi
  [[ ! -e "$TMP/installer.marker" ]]
  build_manifest 1
  # SHA-256 del instalador incorrecto (manifiesto re-firmado) -> falla cerrado.
  rm -f "$TMP/installer.marker"
  jq '.components.installer.artifacts.all.sha256=("0" * 64)' "$manifest_dir/manifest.json" > "$manifest_dir/manifest.bad"
  mv "$manifest_dir/manifest.bad" "$manifest_dir/manifest.json"
  openssl dgst -sha256 -sign "$TMP/update-private.pem" \
    -out "$manifest_dir/manifest.json.sig" "$manifest_dir/manifest.json"
  if ( update_test_env; update_component installer ); then
    echo 'MEN-H7: instalador con SHA incorrecto aceptado' >&2
    exit 1
  fi
  [[ ! -e "$TMP/installer.marker" ]]
  build_manifest 1
  # install.sh autónomo con manifiesto sin framework -> falla cerrado sin
  # instalar nada (se corre con sudo si no se es root, como el resto del test).
  mkdir -p "$TMP/standalone"
  cp "$ROOT/install.sh" "$TMP/standalone/install.sh"
  jq 'del(.components.framework)' "$manifest_dir/manifest.json" > "$manifest_dir/manifest.no-framework"
  mv "$manifest_dir/manifest.no-framework" "$manifest_dir/manifest.json"
  openssl dgst -sha256 -sign "$TMP/update-private.pem" \
    -out "$manifest_dir/manifest.json.sig" "$manifest_dir/manifest.json"
  if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then
    standalone_cmd=(env NEXORA_TUNNEL_STABLE_MANIFEST_URL="http://127.0.0.1:$manifest_port/manifest.json" NEXORA_TUNNEL_UPDATE_PUBLIC_KEY="$TMP/update-public.pem" NEXORA_TUNNEL_UPDATE_ALLOW_HTTP_LOOPBACK=1 bash "$TMP/standalone/install.sh" upgrade)
  else
    standalone_cmd=(sudo -E env NEXORA_TUNNEL_STABLE_MANIFEST_URL="http://127.0.0.1:$manifest_port/manifest.json" NEXORA_TUNNEL_UPDATE_PUBLIC_KEY="$TMP/update-public.pem" NEXORA_TUNNEL_UPDATE_ALLOW_HTTP_LOOPBACK=1 bash "$TMP/standalone/install.sh" upgrade)
  fi
  if (cd "$TMP/standalone" && "${standalone_cmd[@]}" > "$TMP/standalone.out" 2>&1); then
    echo 'MEN-H7: install.sh autónomo aceptó un manifiesto sin framework' >&2
    exit 1
  fi
  grep -Fq 'no incluye el artefacto del framework' "$TMP/standalone.out"
  build_manifest 1
  kill "$server_pid" 2>/dev/null || true
  trap 'rm -rf "$TMP"' EXIT
  echo 'signed manifest upgrade flow: ok'
else
  echo 'MEN-H7: sin python3, se omiten las pruebas funcionales del manifiesto' >&2
fi

# El estado simulado anterior permanece en rc.4 para comprobar compatibilidad.
# La fuente actual debe conservar un número de versión válido (release o
# release candidate) sin acoplar este test a cada incremento de versión:
# el framework ya está en 1.2.0, así que 1.0.0-rc.N dejó de ser la forma.
current_version="$(tr -d '\r\n' < "$ROOT/VERSION")"
[[ "$current_version" =~ ^1\.[0-9]+\.[0-9]+(-rc\.[0-9]+)?$ ]]
echo 'permanent activation runtime: ok'
