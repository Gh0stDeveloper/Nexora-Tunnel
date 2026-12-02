#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
cd "$ROOT"
maintained=(
  install.sh beta-install.sh bin lib modules templates config
  scripts/build-release.sh scripts/production-readiness.sh scripts/resolve-component-lock.sh
)

reject() {
  local pattern="$1" message="$2"
  if grep -RIE --exclude='*.example' -- "$pattern" "${maintained[@]}"; then
    printf 'security invariant failed: %s\n' "$message" >&2
    exit 1
  fi
}

reject 'chmod[[:space:]]+777' 'world-writable permissions are forbidden'
reject 'ssl[[:space:]]*=[[:space:]]*0' 'Webmin TLS cannot be disabled'
reject 'systemctl[[:space:]]+(disable|mask|stop)[[:space:]]+systemd-resolved' 'the local resolver must be preserved'
reject 'rm[[:space:]]+-f[[:space:]]+/etc/resolv\.conf' 'resolv.conf must not be replaced'
reject '(curl|wget)[^|]*\|[[:space:]]*(ba)?sh' 'pipe-to-shell downloads are forbidden'
reject '-----BEGIN (RSA |EC |OPENSSH )?PRIVATE KEY-----' 'private keys cannot be embedded'
reject 'PermitRootLogin[[:space:]]+yes' 'root password login must require an explicit runtime option'
reject 'openssl[[:space:]]+rand[[:space:]]+[0-9]+[[:space:]]*>[^\n]*reset-seed' 'SlipStream reset seed must be encoded as hexadecimal text'
reject 'QNameSuffixRule\(' 'dnsdist rules must remain compatible with supported LTS packages'
reject 'rm[[:space:]]+-[^\n]*[[:space:]]+/var/(lib/(dpkg|apt)|cache/apt)/[^\n]*lock' 'APT/DPKG lock files must never be deleted'
reject '(kill|pkill|killall)[^\n]*(unattended-upgr|unattended-upgrade|apt|dpkg)' 'system package manager processes must not be terminated'

if grep -RIE --exclude='*.example' 'chmod[[:space:]]+755[^\n]*(\.key|key\.pem|server\.key)' modules lib bin install.sh beta-install.sh; then
  echo 'private key permissions cannot be executable/world-readable' >&2
  exit 1
fi

if grep -q 'codeload.github.com' install.sh; then
  echo 'the production bootstrap must not download the project from GitHub before license authorization' >&2
  exit 1
fi

if grep -RIE 'raw\.githubusercontent\.com/.*/main/' modules config; then
  echo 'mutable raw GitHub main URLs are forbidden in production dependencies' >&2
  exit 1
fi

component_override_pattern='^[[:space:]]*NEXORA_TUNNEL_(UDP_CUSTOM_(REF|BINARY_URL|SHA256)|BADVPN_(REF|SOURCE_URL|SHA256)|SLOWDNS_(REF|BINARY_URL|SHA256)|SINGBOX_(VERSION|BINARY_URL|SHA256)|ZIVPN_(VERSION|BINARY_URL|SHA256|AMD64_(BINARY_URL|SHA256)|ARM64_(BINARY_URL|SHA256)))=""'
if grep -Eq "$component_override_pattern" config/nexora-tunnel.env.example; then
  echo 'empty component overrides must not erase release lock values' >&2
  exit 1
fi

grep -q "webmin_set_config_value ssl 1" modules/webmin.sh
# El users.txt de Hysteria2 se instala 640 root:nexora-tunnel-hysteria2; la
# escritura atómica lo hace con chmod+chown (no con install -m).
grep -q 'chown root:nexora-tunnel-hysteria2' lib/accounts.sh
grep -q 'chmod 640' lib/accounts.sh
grep -q "runuser -u nexora-tunnel-slowdns -- test -r" modules/slowdns.sh
grep -q "apt-get install -y git curl build-essential cmake pkg-config" modules/slipstream.sh
grep -q "local binary=/usr/local/libexec/nexora-tunnel/slipstream-server" modules/slipstream.sh
grep -q "install -m 755 .*slipstream-server.*\$binary" modules/slipstream.sh
grep -q "runuser -u nexora-tunnel-slipstream -- test -x \$binary" modules/slipstream.sh
grep -q "openssl rand -hex 16 > /etc/slipstream/reset-seed" modules/slipstream.sh
grep -q "grep -Eq '\^\[0-9a-f\]{32}\$'" modules/slipstream.sh
grep -q "write_file /etc/dnsdist/dnsdist.conf 644" modules/slipstream.sh
grep -q "SuffixMatchNodeRule(slowdnsSuffixes)" modules/slipstream.sh
grep -q "dnsdist -C /etc/dnsdist/dnsdist.conf --check-config" modules/slipstream.sh
grep -q -- "--dns-listen-host 127.0.0.1 --dns-listen-port 5300" modules/slipstream.sh

grep -q 'bootstrap_install_without_license' install.sh
! grep -q 'bootstrap_authorize_and_download' install.sh
! grep -q 'NEXORA_TUNNEL_DISTRIBUTION_ENDPOINT' install.sh
! grep -q 'package_sha256' install.sh
# MEN-H7: install.sh verifica la firma del manifiesto firmado antes de
# descargar nada en el bootstrap de upgrade (la prohibición anterior era
# del bootstrap con licencia, ya eliminado). La verificación no debe
# poder quitarse en silencio.
grep -q 'openssl dgst -sha256 -verify' install.sh
! grep -q 'bootstrap_read_license_key' install.sh
! grep -q 'NEXORA_TUNNEL_LICENSE_PREVALIDATED=1' install.sh
grep -q '"entrypoint": "bin/nexora-tunnel-private-install"' docs/PRIVATE_DISTRIBUTION.md
grep -q 'bash "$PREFLIGHT"' bin/nexora-tunnel-private-install
grep -q 'bash "$PREPARER".*licensed' bin/nexora-tunnel-private-install
grep -q 'bash "$FINALIZER"' bin/nexora-tunnel-private-install
grep -q 'exec /usr/local/bin/menu' bin/nexora-tunnel-private-install
grep -q 'NEXORA_TUNNEL_OPERATION:-install' bin/nexora-tunnel-private-install
grep -q 'Arquitectura ARM64 detectada' bin/nexora-tunnel-private-install
grep -q -- '--modules=ssh,xray,hysteria,hysteria2,zivpn,webmin' bin/nexora-tunnel-private-install
grep -q 'nexora-tunnel-arm64-menu' bin/nexora-tunnel-private-install
grep -q 'install_framework' bin/nexora-tunnel-private-upgrade
grep -q 'nexora-tunnel-license-renew.timer' bin/nexora-tunnel-install-license-runtime
# MEN-H7 (96-fix): el actualizador ya no descarga install.sh sin firmar
# desde duckdns; la fuente autorizada es el manifiesto firmado del release.
grep -q 'releases/latest/download/manifest.json' bin/nexora-tunnel-install-license-runtime
# La variable del runtime es $work (no $tmp); la comprobación de sintaxis
# del instalador descargado sigue existiendo antes de ejecutarlo.
grep -q 'bash -n "$work/install.sh"' bin/nexora-tunnel-install-license-runtime
grep -q 'nexora-tunnel-arm64-menu' bin/nexora-tunnel-install-license-runtime
grep -q '/usr/local/bin/menu.new' bin/nexora-tunnel-install-license-runtime
grep -q 'Activación: permanente' bin/nexora-tunnel-install-license-runtime
grep -q 'nexora-tunnel-license reseller' bin/nexora-tunnel-install-license-runtime
grep -q 'openssl dgst -sha256 -verify' bin/nexora-tunnel-license
grep -q 'NEXORA_TUNNEL_INSTALLATION_PERMANENT' bin/nexora-tunnel-license
grep -q 'show_reseller' bin/nexora-tunnel-license
grep -q '@Gh0stDeveloper' bin/nexora-tunnel-install-license-runtime
grep -q '@Jotchua_DevzZ' bin/nexora-tunnel-install-license-runtime

grep -q 'NEXORA_TUNNEL_BETA_ACK' beta-install.sh
grep -q 'ACEPTO_BETA_PRIVADA' beta-install.sh
grep -q 'NEXORA_TUNNEL_BETA_REF' beta-install.sh
grep -q '\^\[0-9a-fA-F\]{40}\$' beta-install.sh
grep -q 'Gh0stDeveloper/Nexora-Tunnel' beta-install.sh
grep -q NEXORA_TUNNEL_BETA_MODE=1 beta-install.sh
grep -q NEXORA_TUNNEL_BETA_MODE bin/nexora-tunnel-beta-install
grep -q NEXORA_TUNNEL_BETA_SOURCE_SHA bin/nexora-tunnel-beta-install
grep -q 'bash "$PREFLIGHT"' bin/nexora-tunnel-beta-install
grep -q 'bash "$PREPARER".*beta' bin/nexora-tunnel-beta-install
grep -q 'bash "$FINALIZER"' bin/nexora-tunnel-beta-install
grep -q 'exec /usr/local/bin/menu' bin/nexora-tunnel-beta-install
# INF-L1 (96-fix): solo los archivos con shebang reciben permiso de
# ejecución, no todo bin/*.
grep -Fq "== '#!'* ]] && chmod 700" beta-install.sh
grep -q 'resolve-component-lock.sh' bin/nexora-tunnel-beta-install

current_version="$(tr -d '\r\n' < VERSION)"
[[ "$current_version" =~ ^1\.0\.0-rc\.[0-9]+$ ]]
grep -Fq "Nexora Tunnel $current_version" docs/BETA.md

grep -q 'debian:12|ubuntu:22.04|ubuntu:24.04' lib/validation.sh
grep -q 'amd64|arm64' lib/validation.sh
grep -q 'aarch64|arm64' lib/validation.sh
grep -q 'udp_custom_supported_architectures.*amd64' lib/architecture.sh
grep -q 'slowdns_supported_architectures.*amd64' lib/architecture.sh
grep -q 'legacy_all_supported_architectures.*amd64' lib/architecture.sh
grep -q 'unset NEXORA_TUNNEL_SINGBOX_SHA256' lib/architecture.sh
grep -q 'NEXORA_TUNNEL_ZIVPN_ARM64_SHA256' lib/architecture.sh
grep -q 'NEXORA_TUNNEL_ZIVPN_ARM64_BINARY_URL' lib/architecture.sh
grep -q 'NEXORA_TUNNEL_ZIVPN_SHA256="${NEXORA_TUNNEL_ZIVPN_ARM64_SHA256,,}"' lib/architecture.sh
grep -q 'NEXORA_TUNNEL_ZIVPN_AMD64_SHA256' scripts/resolve-component-lock.sh
grep -q 'NEXORA_TUNNEL_ZIVPN_ARM64_SHA256' scripts/resolve-component-lock.sh
grep -Fq '[[ -d "$NEXORA_TUNNEL_ETC" ]] || ensure_dir 700 "$NEXORA_TUNNEL_ETC"' lib/common.sh
grep -q 'test-runtime-config-readonly.sh' scripts/production-readiness.sh
grep -q 'package_manager_wait' lib/common.sh
grep -q 'DPkg::Lock::Timeout' lib/common.sh
grep -q 'APT::Update::Lock::Timeout' lib/common.sh
grep -q 'test-package-manager-lock.sh' scripts/production-readiness.sh
grep -q 'systemctl reset-failed' lib/rollback.sh
grep -q 'operation_lock_acquire' lib/rollback.sh
grep -q NEXORA_TUNNEL_OPERATION_LOCK_FILE lib/common.sh
grep -q /run/lock/nexora-tunnel-operation.lock lib/common.sh
grep -q 'flock -n 8' lib/rollback.sh
grep -q 'nexora-tunnel-backup restore' bin/nexora-tunnel-backup
grep -q -- '--confirm-host' bin/nexora-tunnel-backup
grep -q 'pre-restore-' bin/nexora-tunnel-backup
grep -q '^etc/nexora-tunnel/deekayvpn$' bin/nexora-tunnel-backup
grep -q '^home/vps/public_html$' bin/nexora-tunnel-backup
grep -q '^usr/local/bin/menu$' bin/nexora-tunnel-backup
grep -q 'module_validate legacy-all' bin/nexora-tunnel-finalize-install
grep -q 'module_install webmin' bin/nexora-tunnel-finalize-install
grep -q 'module_install slipstream' bin/nexora-tunnel-finalize-install
grep -q 'install_framework' bin/nexora-tunnel-finalize-install
grep -q 'preflight_all legacy-all' bin/nexora-tunnel-legacy-preflight
grep -q 'prepare-legacy-runtime.sh' scripts/production-readiness.sh
grep -q 'Runtime heredado saneado' scripts/prepare-legacy-runtime.sh
grep -q 'nexora-tunnel-install-locked-component' scripts/prepare-legacy-runtime.sh
grep -q 'NEXORA_TUNNEL_ALLOW_UNTESTED_PLATFORM' scripts/prepare-legacy-runtime.sh
grep -q 'nexora-tunnel-slipstream-compat' scripts/prepare-legacy-runtime.sh
grep -q 'locked_download' bin/nexora-tunnel-install-locked-component
grep -q 'module_install slipstream' bin/nexora-tunnel-slipstream-compat
grep -q RELEASE-MANIFEST.sha256 scripts/build-release.sh
grep -q resolve-component-lock.sh .github/workflows/release-candidate.yml
grep -q NEXORA_TUNNEL_COMPONENT_LOCK_FILE lib/common.sh
grep -q NEXORA_TUNNEL_COMPONENT_LOCK_VERSION scripts/resolve-component-lock.sh
grep -q d7bb82abb6b36f1320bc349f36c0746b335a9ff9 modules/udp-custom.sh
grep -q b667b0d15be0589cd89cd2f997873296ceb07ce2 modules/slowdns.sh
grep -q 'Production readiness: OK' scripts/production-readiness.sh
grep -q nexora-tunnel-backup lib/framework.sh
grep -q nexora-tunnel-slipstream-compat lib/framework.sh
grep -q /etc/logrotate.d/nexora-tunnel lib/framework.sh
printf 'hardening invariants: ok\n'
