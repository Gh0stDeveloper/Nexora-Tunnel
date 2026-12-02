#!/usr/bin/env bash
# tests/unit/test-migrate.sh — `nexora-tunnel update migrate` (lib/migrate.sh,
# Fase 4, PLAN.md §5).
#
# Cubre, con una raíz ficticia (NEXORA_TUNNEL_MIGRATE_ROOT) y stubs en PATH
# (systemctl, binarios, dpkg-query, chage, nexora-tunnel-backup, nexora-tunnel,
# nexora-tunnel-update); sin servicios reales ni red:
#   - inventario happy-path: los 10 módulos legacy detectados con sus
#     versiones vivas (flags, SHA, dpkg, HEAD de git) y las rutas legacy
#     adoptadas en su sitio (/root/udp, helper hysteria2-auth, unidad
#     hysteria-server),
#   - backfill del registro SSH: exclusiones (ubuntu, root, $SUDO_USER,
#     UID < 1000, sin expiración ni límite), ya-registrados no duplicados,
#     migrated_at en el archivo acompañante,
#   - abortos (PLAN.md §5.2): dos versiones distintas del mismo binario,
#     servicio activo sin binario, config presente sin binario ni servicio;
#     en todos, la migración no escribe nada,
#   - marcadores y registros adoptados (origin=legacy-adopt,
#     adopted_from=legacy, adopted_at + adopted_by en legacy-all),
#     menú sin marcador -> /etc/nexora-tunnel/menu-version con "unknown",
#   - legacy_all_is_adopted / legacy_all_adopt (idempotente, conserva el
#     primer adopted_at) y la supresión del aviso de upgrade en install.sh,
#   - --dry-run no escribe nada,
#   - migrate_run end-to-end: respaldo previo, informe, verificación con
#     doctor + status + check (stubs), re-ejecución idempotente,
#   - el respaldo previo que falla aborta la migración sin escribir nada,
#   - el marcador de versión del menú generado coincide con VERSION y
#     sobrevive al saneador (contadores del sanitizador re-verificados).
#
# Exige root (migrate_run llama a require_root), como test-update-run.sh:
# corre con sudo, NO está en tests.yml (que corre sin sudo).
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
export NEXORA_TUNNEL_ROOT="$ROOT"
export NEXORA_TUNNEL_INSTALL_DIR="$ROOT"
export NEXORA_TUNNEL_DRY_RUN=0

TMPDIR_TEST="$(mktemp -d /tmp/nexora-tunnel-migrate.XXXXXX)"
STUB_BIN="$TMPDIR_TEST/stubbin"
FAKE_ROOT="$TMPDIR_TEST/fakeroot"
VERSIONS_DIR="$TMPDIR_TEST/versions"
ETC_DIR="$TMPDIR_TEST/etc"
STATE_DIR="$TMPDIR_TEST/state"
LOG_DIR="$TMPDIR_TEST/log"
MIGRATION_DIR="$TMPDIR_TEST/migrations"
REGISTRY="$TMPDIR_TEST/ssh_accounts.txt"
LIMITS_DIR="$TMPDIR_TEST/limits"
MENU_FILE="$TMPDIR_TEST/menu"
SYSTEMCTL_ACTIVE="$TMPDIR_TEST/systemctl-active.txt"
SYSTEMCTL_UNITS="$TMPDIR_TEST/systemctl-units.txt"
CHAGE_DATA="$TMPDIR_TEST/chage.txt"
BACKUP_CALLS="$TMPDIR_TEST/backup.calls"
SYSTEMCTL_CALLS="$TMPDIR_TEST/systemctl.calls"
NEXORA_TUNNEL_CALLS="$TMPDIR_TEST/nexora-tunnel.calls"
CHECK_CALLS="$TMPDIR_TEST/check.calls"
mkdir -p "$STUB_BIN" "$FAKE_ROOT" "$VERSIONS_DIR" "$ETC_DIR" "$STATE_DIR" \
  "$LOG_DIR" "$MIGRATION_DIR" "$LIMITS_DIR"
: > "$BACKUP_CALLS"; : > "$NEXORA_TUNNEL_CALLS"; : > "$CHECK_CALLS"; : > "$SYSTEMCTL_CALLS"
trap 'rm -rf "$TMPDIR_TEST"' EXIT

stage() { printf 'TEST: %s\n' "$1"; }

export PATH="$STUB_BIN:$PATH"
export NEXORA_TUNNEL_ETC="$ETC_DIR"
export NEXORA_TUNNEL_STATE="$STATE_DIR"
export NEXORA_TUNNEL_VERSIONS_DIR="$VERSIONS_DIR"
export NEXORA_TUNNEL_MODULE_STATE_DIR="$STATE_DIR/modules"
export NEXORA_TUNNEL_MIGRATE_ROOT="$FAKE_ROOT"
export NEXORA_TUNNEL_MIGRATION_DIR="$MIGRATION_DIR"
export NEXORA_TUNNEL_PANEL_SSH_REGISTRY="$REGISTRY"
export NEXORA_TUNNEL_LIMITS_DIR="$LIMITS_DIR"
export NEXORA_TUNNEL_MENU_FILE="$MENU_FILE"
export NEXORA_TUNNEL_SLIPSTREAM_REPO="$FAKE_ROOT/opt/slipstream-rust"
export NEXORA_TUNNEL_LOG_DIR="$LOG_DIR"
export NEXORA_TUNNEL_SECRETS_FILE="$ETC_DIR/secrets.env"
export NEXORA_TUNNEL_OPERATION_LOCK_FILE="$TMPDIR_TEST/operation.lock"
export NEXORA_TUNNEL_BACKUP_CMD="$STUB_BIN/nexora-tunnel-backup"
export NEXORA_TUNNEL_MIGRATE_NEXORA_TUNNEL_CMD="$STUB_BIN/nexora-tunnel"
export NEXORA_TUNNEL_MIGRATE_CHECK_CMD="$STUB_BIN/nexora-tunnel-update"
export SYSTEMCTL_ACTIVE SYSTEMCTL_UNITS CHAGE_DATA BACKUP_CALLS SYSTEMCTL_CALLS
export NEXORA_TUNNEL_CALLS CHECK_CALLS
export SUDO_USER=dave

# --- Stubs -------------------------------------------------------------------

cat > "$STUB_BIN/systemctl" <<'EOF'
#!/usr/bin/env bash
# Registra cada invocación en $SYSTEMCTL_CALLS (el move de la Fase 10
# debe hacer stop/disable/daemon-reload/enable sobre las unidades viejas).
printf '%s\n' "$*" >> "$SYSTEMCTL_CALLS"
# is-active --quiet <unit> -> 0 si está en $SYSTEMCTL_ACTIVE.
# list-unit-files <unit> -> "<unit> enabled" si está en $SYSTEMCTL_UNITS.
if [[ "$1" == is-active ]]; then
  unit="${@: -1}"
  if grep -Fxq "$unit" "$SYSTEMCTL_ACTIVE" 2>/dev/null; then exit 0; else exit 1; fi
fi
if [[ "$1" == list-unit-files ]]; then
  unit="${@: -1}"
  if grep -Fxq "$unit" "$SYSTEMCTL_UNITS" 2>/dev/null; then
    printf '%s enabled\n' "$unit"
  fi
  exit 0
fi
exit 1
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
cat > "$STUB_BIN/chage" <<'EOF'
#!/usr/bin/env bash
# chage -l <usuario>: "Account expires : <fecha|never>" desde $CHAGE_DATA.
user="${@: -1}"
exp="$(awk -F: -v u="$user" '$1 == u {print $2; exit}' "$CHAGE_DATA" 2>/dev/null || true)"
printf 'Account expires : %s\n' "${exp:-never}"
EOF
cat > "$STUB_BIN/nexora-tunnel-backup" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$BACKUP_CALLS"
if [[ "${NEXORA_TUNNEL_TEST_BACKUP_FAIL:-0}" == 1 ]]; then
  printf 'respaldo simulado: fallo\n' >&2
  exit 1
fi
exit 0
EOF
cat > "$STUB_BIN/nexora-tunnel" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$NEXORA_TUNNEL_CALLS"
case "$1" in
  doctor)
    printf 'Nexora Tunnel Doctor\nVersión: 1.0.0\n'
    if [[ "${NEXORA_TUNNEL_TEST_DOCTOR_FAIL:-0}" == 1 ]]; then exit 1; fi
    exit 0
    ;;
  status)
    printf 'xray           OK\n'
    exit 0
    ;;
  *) exit 1 ;;
esac
EOF
cat > "$STUB_BIN/nexora-tunnel-update" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$CHECK_CALLS"
if [[ "$1" == check ]]; then
  printf 'component | installed | available | action\nxray | v26.3.27 | v26.3.27 | al día\ntodo al día\n'
  if [[ "${NEXORA_TUNNEL_TEST_CHECK_FAIL:-0}" == 1 ]]; then exit 1; fi
  exit 0
fi
exit 1
EOF
chmod +x "$STUB_BIN"/*

SLOWDNS_SHA="$(sha256sum "$STUB_BIN/sldns-server" | awk '{print tolower($1)}')"
UDPCUSTOM_SHA="$(sha256sum "$STUB_BIN/udp-custom" | awk '{print tolower($1)}')"
BADVPN_SHA="$(sha256sum "$STUB_BIN/nexora-tunnel-badvpn-udpgw" | awk '{print tolower($1)}')"

# --- Raíz ficticia (caja legacy) ----------------------------------------------

build_fake_root() {
  rm -rf "$FAKE_ROOT"
  mkdir -p "$FAKE_ROOT/etc/xray" "$FAKE_ROOT/etc/hysteria1" \
    "$FAKE_ROOT/etc/hysteria2" "$FAKE_ROOT/etc/zivpn" \
    "$FAKE_ROOT/etc/slowdns" "$FAKE_ROOT/etc/default" \
    "$FAKE_ROOT/root/udp" "$FAKE_ROOT/usr/local/bin" "$FAKE_ROOT/usr/bin" \
    "$FAKE_ROOT/usr/local/libexec" "$FAKE_ROOT/opt/slipstream-rust" \
    "$FAKE_ROOT/etc/deekayvpn" "$FAKE_ROOT/etc/ssh" "$FAKE_ROOT/etc/webmin"
  cat > "$FAKE_ROOT/etc/passwd" <<'EOF'
root:x:0:0:root:/root:/bin/bash
daemon:x:1:1:daemon:/usr/sbin:/usr/sbin/nologin
ubuntu:x:1000:1000:Ubuntu:/home/ubuntu:/bin/bash
alice:x:1001:1001::/home/alice:/bin/false
bob:x:1002:1002::/home/bob:/bin/false
carol:x:1003:1003::/home/carol:/bin/false
dave:x:1004:1004::/home/dave:/bin/false
EOF
  cat > "$CHAGE_DATA" <<'EOF'
alice:2027-06-01
bob:never
carol:never
dave:2027-06-01
ubuntu:2027-01-01
EOF
  printf 'bob 2\n' > "$FAKE_ROOT/etc/deekayvpn/ssh_limits.txt"
  printf 'alice\n' > "$REGISTRY"
  cat > "$FAKE_ROOT/etc/xray/config.json" <<'EOF'
{"inbounds": [{"tag": "vless", "settings": {"clients": [{"id": "uuid-1", "email": "alice-xray"}, {"id": "uuid-2", "email": "bob-xray"}, {"id": "uuid-3", "email": "ghost-xray"}]}}]}
EOF
  printf 'alice-xray uuid-1 2027-01-01\nbob-xray uuid-2 2027-01-01\n' > "$FAKE_ROOT/etc/xray/vless.txt"
  : > "$FAKE_ROOT/etc/xray/vmess.txt"
  printf 'carol-xray pass-1 2027-01-01\n' > "$FAKE_ROOT/etc/xray/trojan.txt"
  printf '{"auth": {"mode": "passwords"}}\n' > "$FAKE_ROOT/etc/hysteria1/config.json"
  printf 'user1 pass1 2027-01-01\n' > "$FAKE_ROOT/etc/hysteria1/users.txt"
  printf '{"auth": {"type": "userpass"}}\n' > "$FAKE_ROOT/etc/hysteria2/config.json"
  printf 'user2 pass2 2027-01-01\n' > "$FAKE_ROOT/etc/hysteria2/users.txt"
  printf '{"config": "zivpn"}\n' > "$FAKE_ROOT/etc/zivpn/config.json"
  printf 'sharedpass 2027-01-01\n' > "$FAKE_ROOT/etc/zivpn/users.txt"
  : > "$FAKE_ROOT/etc/default/hextunnel-slowdns"
  printf 'fake-key\n' > "$FAKE_ROOT/etc/slowdns/server.key"
  cp "$STUB_BIN/sldns-server" "$FAKE_ROOT/usr/local/bin/sldns-server"
  cp "$STUB_BIN/udp-custom" "$FAKE_ROOT/root/udp/udp-custom"
  printf '{"listen": "0.0.0.0:36712"}\n' > "$FAKE_ROOT/root/udp/config.json"
  cp "$STUB_BIN/xray" "$FAKE_ROOT/usr/local/bin/xray"
  cp "$STUB_BIN/xray" "$FAKE_ROOT/usr/bin/xray"
  cp "$STUB_BIN/hysteria2" "$FAKE_ROOT/usr/local/bin/hysteria2"
  cp "$STUB_BIN/sing-box" "$FAKE_ROOT/usr/bin/sing-box"
  cp "$STUB_BIN/zivpn" "$FAKE_ROOT/usr/local/bin/zivpn"
  cp "$STUB_BIN/nexora-tunnel-badvpn-udpgw" "$FAKE_ROOT/usr/bin/badvpn-udpgw"
  : > "$FAKE_ROOT/usr/local/libexec/hysteria2-auth"
  chmod +x "$FAKE_ROOT/usr/local/libexec/hysteria2-auth"
  : > "$FAKE_ROOT/etc/ssh/sshd_config"
  git -C "$FAKE_ROOT/opt/slipstream-rust" init -q
  git -C "$FAKE_ROOT/opt/slipstream-rust" -c user.email=test@example.invalid \
    -c user.name=test commit -q --allow-empty -m init
  SLIPSTREAM_HEAD="$(git -C "$FAKE_ROOT/opt/slipstream-rust" rev-parse HEAD)"
  # Menú legacy SIN marcador de versión (instalado antes de la Fase 4).
  printf '#!/bin/bash\n# menú legacy sin marcador\n' > "$MENU_FILE"
  chmod +x "$MENU_FILE"
  cat > "$SYSTEMCTL_ACTIVE" <<'EOF'
xray
sshd
stunnel4
hysteria-server
hysteria2-server
zivpn
server-sldns
slipstream
udp-custom
badvpn
webmin
dnsdist
EOF
  cp "$SYSTEMCTL_ACTIVE" "$SYSTEMCTL_UNITS"
}

reset_migrate_state() {
  MIGRATE_DETECTED_MODULE=()
  MIGRATE_VERSION=()
  MIGRATE_SHA=()
  MIGRATE_ROUTE=()
  MIGRATE_ABORT_REASONS=()
  MIGRATE_DISCREPANCIES=()
  MIGRATE_BACKFILLED=()
  MIGRATE_SKIPPED_USERS=()
  rm -rf "$STATE_DIR/modules" "$VERSIONS_DIR" "$MIGRATION_DIR" "$ETC_DIR/menu-version"
  mkdir -p "$VERSIONS_DIR" "$MIGRATION_DIR"
  [[ -n "$MIGRATE_REPORT_TMP" ]] && rm -f "$MIGRATE_REPORT_TMP"
  MIGRATE_REPORT_TMP="$(mktemp /tmp/nexora-tunnel-migrate-test-report.XXXXXX)"
}

# Librerías reales.
for file in common logging backup rollback systemd firewall secrets validation modules versions update update-run migrate; do
  # shellcheck disable=SC1090
  source "$ROOT/lib/$file.sh"
done
init_logging
load_runtime_config
load_nexora_tunnel_secrets
load_module_registry

build_fake_root

stage inventory-happy-path
reset_migrate_state
migrate_collect_inventory
[[ "${MIGRATE_DETECTED_MODULE[ssh]:-}" == 1 ]]
[[ "${MIGRATE_DETECTED_MODULE[xray]:-}" == 1 ]]
[[ "${MIGRATE_DETECTED_MODULE[hysteria]:-}" == 1 ]]
[[ "${MIGRATE_DETECTED_MODULE[hysteria2]:-}" == 1 ]]
[[ "${MIGRATE_DETECTED_MODULE[zivpn]:-}" == 1 ]]
[[ "${MIGRATE_DETECTED_MODULE[slowdns]:-}" == 1 ]]
[[ "${MIGRATE_DETECTED_MODULE[slipstream]:-}" == 1 ]]
[[ "${MIGRATE_DETECTED_MODULE[udp-custom]:-}" == 1 ]]
[[ "${MIGRATE_DETECTED_MODULE[webmin]:-}" == 1 ]]
[[ "${MIGRATE_DETECTED_MODULE[legacy-all]:-}" == 1 ]]
[[ "${MIGRATE_VERSION[xray]}" == v26.3.27 ]]
[[ "${MIGRATE_VERSION[hysteria2]}" == v2.9.3 ]]
[[ "${MIGRATE_VERSION[sing-box]}" == 1.12.22 ]]
[[ "${MIGRATE_VERSION[zivpn]}" == v1.4.9 ]]
[[ "${MIGRATE_VERSION[slowdns]}" == "$SLOWDNS_SHA" ]]
[[ "${MIGRATE_SHA[slowdns]}" == "$SLOWDNS_SHA" ]]
[[ "${MIGRATE_SHA[udp-custom]}" == "$UDPCUSTOM_SHA" ]]
[[ "${MIGRATE_SHA[badvpn]}" == "$BADVPN_SHA" ]]
[[ "${MIGRATE_VERSION[udp-custom]}" == "$UDPCUSTOM_SHA" ]]
[[ "${MIGRATE_VERSION[badvpn]}" == "$BADVPN_SHA" ]]
[[ "${MIGRATE_VERSION[slipstream]}" == "$SLIPSTREAM_HEAD" ]]
[[ "${MIGRATE_VERSION[ssh]}" == 1:9.2p1-2+deb12u4 ]]
[[ "${MIGRATE_VERSION[webmin]}" == 2.111 ]]
[[ "${MIGRATE_VERSION[framework]}" == 1.2.0 ]]
# Rutas legacy adoptadas en su sitio (no las modernas).
[[ "${MIGRATE_ROUTE[udp-custom]}" == *"binary_path=$FAKE_ROOT/root/udp/udp-custom"* ]]
[[ "${MIGRATE_ROUTE[udp-custom]}" == *"config_path=$FAKE_ROOT/root/udp/config.json"* ]]
[[ "${MIGRATE_ROUTE[hysteria2]}" == *"auth_helper=/usr/local/libexec/hysteria2-auth"* ]]
[[ "${MIGRATE_ROUTE[sing-box]}" == *"unit=hysteria-server.service"* ]]
[[ "${MIGRATE_ROUTE[badvpn]}" == *"binary_path=$FAKE_ROOT/usr/bin/badvpn-udpgw"* ]]
((${#MIGRATE_ABORT_REASONS[@]} == 0))

stage backfill-exclusions
reset_migrate_state
migrate_backfill_ssh
# bob entra por límite (ssh_limits.txt); alice ya estaba; carol no tiene
# expiración ni límite; dave es $SUDO_USER; ubuntu/root/uid<1000 excluidos.
grep -Fxq bob "$REGISTRY"
grep -Fxq alice "$REGISTRY"
[[ "$(grep -c . "$REGISTRY")" == 2 ]]
! grep -Fxq carol "$REGISTRY"
! grep -Fxq dave "$REGISTRY"
! grep -Fxq ubuntu "$REGISTRY"
[[ "${MIGRATE_BACKFILLED[0]}" == bob* ]]
[[ "${MIGRATE_SKIPPED_USERS[0]}" == carol ]]
grep -q '^bob migrated_at=' "$REGISTRY.migrated_at"
# Discrepancia Xray: ghost solo en config, carol solo en .txt.
migrate_check_xray_accounts
[[ "${MIGRATE_DISCREPANCIES[0]}" == *"ghost-xray"* ]]
[[ "${MIGRATE_DISCREPANCIES[1]}" == *"carol-xray"* ]]

stage abort-duplicate-binary
reset_migrate_state
cat > "$FAKE_ROOT/usr/bin/xray" <<'EOF'
#!/usr/bin/env bash
printf 'Xray 26.5.9 (Xray, Penetrates Everything.) 26.5.9 (go1.25.1 linux/amd64)\n'
EOF
chmod +x "$FAKE_ROOT/usr/bin/xray"
if migrate_collect_inventory; then
  printf 'el inventario no abortó con dos versiones de xray\n' >&2; exit 1
fi
[[ "${MIGRATE_ABORT_REASONS[0]}" == *"dos versiones distintas"* ]]
[[ -z "${MIGRATE_DETECTED_MODULE[xray]:-}" ]]
[[ ! -e "$STATE_DIR/modules" ]]
build_fake_root

stage abort-service-without-binary
reset_migrate_state
rm -f "$FAKE_ROOT/usr/local/bin/zivpn"
if migrate_collect_inventory; then
  printf 'el inventario no abortó con zivpn activo sin binario\n' >&2; exit 1
fi
[[ "${MIGRATE_ABORT_REASONS[0]}" == *"zivpn"* && "${MIGRATE_ABORT_REASONS[0]}" == *"binario"* ]]
[[ -z "${MIGRATE_DETECTED_MODULE[zivpn]:-}" ]]
build_fake_root

stage abort-config-without-binary
reset_migrate_state
rm -f "$FAKE_ROOT/root/udp/udp-custom"
grep -v '^udp-custom$' "$SYSTEMCTL_ACTIVE" > "$TMPDIR_TEST/active.tmp" && mv "$TMPDIR_TEST/active.tmp" "$SYSTEMCTL_ACTIVE"
if migrate_collect_inventory; then
  printf 'el inventario no abortó con config de udp-custom sin binario ni servicio\n' >&2; exit 1
fi
found_reason=0
for reason in "${MIGRATE_ABORT_REASONS[@]}"; do
  [[ "$reason" == *"udp-custom"* ]] && found_reason=1
done
((found_reason == 1))
[[ -z "${MIGRATE_DETECTED_MODULE[udp-custom]:-}" ]]
build_fake_root

stage markers-and-registries
reset_migrate_state
migrate_collect_inventory
migrate_backfill_ssh
migrate_write_state
for module in ssh xray hysteria hysteria2 zivpn slowdns slipstream udp-custom webmin legacy-all; do
  [[ -f "$STATE_DIR/modules/$module" ]]
  grep -q '^origin=legacy-adopt$' "$STATE_DIR/modules/$module"
done
grep -q '^version=v26.3.27$' "$STATE_DIR/modules/xray"
grep -q '^version=1.2.0$' "$STATE_DIR/modules/legacy-all"
grep -q '^adopted_at=' "$STATE_DIR/modules/legacy-all"
grep -q '^adopted_by=1.2.0$' "$STATE_DIR/modules/legacy-all"
for component in xray hysteria2 sing-box zivpn slowdns slipstream udp-custom badvpn ssh webmin framework; do
  [[ -f "$VERSIONS_DIR/$component" ]]
  grep -q '^adopted_from=legacy$' "$VERSIONS_DIR/$component"
  grep -q '^source=legacy-adopt$' "$VERSIONS_DIR/$component"
done
grep -q '^version=v26.3.27$' "$VERSIONS_DIR/xray"
grep -q "binary_path=$FAKE_ROOT/root/udp/udp-custom" "$VERSIONS_DIR/udp-custom"
grep -q "config_path=$FAKE_ROOT/root/udp/config.json" "$VERSIONS_DIR/udp-custom"
grep -q 'auth_helper=/usr/local/libexec/hysteria2-auth' "$VERSIONS_DIR/hysteria2"
# Menú sin marcador: sin registro, con nota de versión desconocida.
[[ ! -f "$VERSIONS_DIR/menu" ]]
grep -q '^menu-version: unknown$' "$ETC_DIR/menu-version"
# legacy_all_is_adopted + idempotencia de legacy_all_adopt.
legacy_all_is_adopted
first_adopted_at="$(grep '^adopted_at=' "$STATE_DIR/modules/legacy-all")"
legacy_all_adopt
[[ "$(grep '^adopted_at=' "$STATE_DIR/modules/legacy-all")" == "$first_adopted_at" ]]
[[ "$(grep -c '^adopted_at=' "$STATE_DIR/modules/legacy-all")" == 1 ]]
[[ "$(grep -c '^adopted_by=' "$STATE_DIR/modules/legacy-all")" == 1 ]]

# migrate_write_marker conserva adopted_at/adopted_by al reescribir el
# marcador (la re-ejecución no mueve la primera adopción).
printf 'installed_at=2020-01-01T00:00:00+00:00\nversion=1.0.0\norigin=legacy-adopt\nadopted_at=2020-01-02T00:00:00+00:00\nadopted_by=1.0.0\n' > "$STATE_DIR/modules/legacy-all"
migrate_write_marker legacy-all 1.0.0
grep -q '^adopted_at=2020-01-02T00:00:00+00:00$' "$STATE_DIR/modules/legacy-all"
grep -q '^adopted_by=1.0.0$' "$STATE_DIR/modules/legacy-all"

stage install-sh-warning-suppression
grep -q 'legacy_all_is_adopted' "$ROOT/install.sh"
grep -q 'legacy-all está instalado y NO se actualiza con upgrade' "$ROOT/install.sh"
grep -q 'legacy_all_adopt' "$ROOT/modules/legacy-all.sh"
grep -q 'legacy_all_is_adopted' "$ROOT/modules/legacy-all.sh"

stage menu-marker-matches-version
# Fase 2: el marcador vive en legacy/menu/menu.sh (antes, en el heredoc
# del instalador). Se comprueba en el módulo, y que sobreviva al
# saneador del menú; el instalador saneado ya no lo lleva.
marker_version="$(grep -E -m1 '^# nexora-tunnel-version: ' "$ROOT/legacy/menu/menu.sh" | grep -Eo '[0-9]+\.[0-9]+\.[0-9]+')"
[[ "$marker_version" == "$(tr -d '\r\n' < "$ROOT/VERSION")" ]]
bash "$ROOT/scripts/prepare-legacy-runtime.sh" "$ROOT/legacy/install-all.sh" \
  "$TMPDIR_TEST/install-beta.sh" beta "$ROOT/legacy/menu/menu.sh" \
  "$TMPDIR_TEST/menu-beta.sh" >/dev/null
grep -q "^# nexora-tunnel-version: $(tr -d '\r\n' < "$ROOT/VERSION")\$" "$TMPDIR_TEST/menu-beta.sh"
bash -n "$TMPDIR_TEST/install-beta.sh"
bash -n "$TMPDIR_TEST/menu-beta.sh"

stage legacy-runtime-pin-matches-sanitized-installer
# Fase 5 del split: la versión del componente legacy-runtime es el SHA-256
# del install-all.sh saneado en modo licensed (el modo de producción).
# El pin vive en config/versions.env y debe recalcularse cada vez que el
# legacy cambie; si queda obsoleto, este stage falla.
# shellcheck disable=SC1091
source "$ROOT/config/versions.env"
[[ "$LEGACY_RUNTIME_SHA256" =~ ^[0-9a-f]{64}$ ]]
[[ "$(versions_env_key_for_component legacy-runtime)" == LEGACY_RUNTIME_SHA256 ]]
[[ "$(versions_env_value LEGACY_RUNTIME_SHA256)" == "$LEGACY_RUNTIME_SHA256" ]]
bash "$ROOT/scripts/prepare-legacy-runtime.sh" "$ROOT/legacy/install-all.sh" \
  "$TMPDIR_TEST/install-licensed.sh" licensed "$ROOT/legacy/menu/menu.sh" \
  "$TMPDIR_TEST/menu-licensed.sh" >/dev/null
[[ "$(sha256sum "$TMPDIR_TEST/install-licensed.sh" | awk '{print tolower($1)}')" == "$LEGACY_RUNTIME_SHA256" ]]
bash -n "$TMPDIR_TEST/install-licensed.sh"
bash -n "$TMPDIR_TEST/menu-licensed.sh"

stage dry-run-writes-nothing
reset_migrate_state
printf 'alice\n' > "$REGISTRY"
NEXORA_TUNNEL_DRY_RUN=1
export NEXORA_TUNNEL_DRY_RUN
migrate_run --dry-run > "$TMPDIR_TEST/dryrun.out" 2>&1
grep -q 'Dry-run' "$TMPDIR_TEST/dryrun.out"
[[ ! -e "$STATE_DIR/modules" ]]
[[ ! -e "$VERSIONS_DIR/xray" ]]
[[ "$(grep -c . "$REGISTRY")" == 1 ]]
[[ ! -e "$ETC_DIR/menu-version" ]]
[[ -z "$(ls -A "$MIGRATION_DIR" 2>/dev/null || true)" ]]
NEXORA_TUNNEL_DRY_RUN=0
export NEXORA_TUNNEL_DRY_RUN

stage cli-dispatch
reset_migrate_state
printf 'alice\n' > "$REGISTRY"
bash "$ROOT/bin/nexora-tunnel-update" migrate --dry-run > "$TMPDIR_TEST/cli.out" 2>&1
grep -q 'Dry-run' "$TMPDIR_TEST/cli.out"
[[ ! -e "$STATE_DIR/modules" ]]
if bash "$ROOT/bin/nexora-tunnel-update" bogus 2>/dev/null; then
  printf 'nexora-tunnel-update aceptó un subcomando desconocido\n' >&2; exit 1
fi

stage migrate-run-end-to-end
reset_migrate_state
printf 'alice\n' > "$REGISTRY"
: > "$BACKUP_CALLS"; : > "$NEXORA_TUNNEL_CALLS"; : > "$CHECK_CALLS"; : > "$SYSTEMCTL_CALLS"
migrate_run > "$TMPDIR_TEST/migrate.out" 2>&1
grep -q '^create$' "$BACKUP_CALLS"
grep -q '^doctor$' "$NEXORA_TUNNEL_CALLS"
grep -q '^status$' "$NEXORA_TUNNEL_CALLS"
grep -q '^check$' "$CHECK_CALLS"
report="$(ls "$MIGRATION_DIR"/*/report.md)"
grep -q 'Módulos adoptados' "$TMPDIR_TEST/migrate.out"
grep -q 'ghost-xray' "$report"
grep -q 'carol-xray' "$report"
grep -q 'bob' "$report"
grep -q '^adopted_at=' "$STATE_DIR/modules/legacy-all"
# Re-ejecución idempotente: mismo adopted_at, sin duplicados, y los
# contadores de la segunda corrida son solo suyos (bob ya no se backfillea).
first_adopted_at="$(grep '^adopted_at=' "$STATE_DIR/modules/legacy-all")"
sleep 2
migrate_run > "$TMPDIR_TEST/migrate2.out" 2>&1
grep -q 'Cuentas SSH backfilleadas: 0\.' "$TMPDIR_TEST/migrate2.out"
[[ "$(grep '^adopted_at=' "$STATE_DIR/modules/legacy-all")" == "$first_adopted_at" ]]
[[ "$(grep -c '^adopted_at=' "$STATE_DIR/modules/legacy-all")" == 1 ]]
[[ "$(grep -c '^bob$' "$REGISTRY")" == 1 ]]

stage backup-failure-aborts
reset_migrate_state
printf 'alice\n' > "$REGISTRY"
NEXORA_TUNNEL_TEST_BACKUP_FAIL=1
export NEXORA_TUNNEL_TEST_BACKUP_FAIL
if ( migrate_run > "$TMPDIR_TEST/migrate-fail.out" 2>&1 ); then
  printf 'migrate_run no abortó con el respaldo fallido\n' >&2; exit 1
fi
[[ ! -e "$STATE_DIR/modules" ]]
[[ ! -e "$VERSIONS_DIR/xray" ]]
[[ "$(grep -c . "$REGISTRY")" == 1 ]]
NEXORA_TUNNEL_TEST_BACKUP_FAIL=0
export NEXORA_TUNNEL_TEST_BACKUP_FAIL

# --- Fixture: estado del framework anterior (Fase 10) -------------------------
# Caja con el framework viejo instalado (nombres hextunnel) + instalación
# nueva ya presente (directorios y ejemplos sin configurar). El registro
# SSH viejo (/etc/deekayvpn) lo crea build_fake_root; aquí se añaden el
# resto de rutas viejas y los archivos nuevos de ejemplo.
build_fake_legacy_framework() {
  local old_etc="$FAKE_ROOT/etc/hextunnel"
  rm -rf "$FAKE_ROOT/etc/hextunnel" "$FAKE_ROOT/etc/nexora-tunnel" \
    "$FAKE_ROOT/var/lib/hextunnel" "$FAKE_ROOT/var/lib/nexora-tunnel" \
    "$FAKE_ROOT/var/log/hextunnel" "$FAKE_ROOT/var/log/nexora-tunnel" \
    "$FAKE_ROOT/var/backups/hextunnel" "$FAKE_ROOT/var/backups/nexora-tunnel" \
    "$FAKE_ROOT/etc/deekaystartup" "$FAKE_ROOT/etc/nexora-tunnel-startup" \
    "$FAKE_ROOT/etc/systemd/system/hextunnel-"* \
    "$FAKE_ROOT/etc/systemd/system/deekaystartup.service" \
    "$FAKE_ROOT/etc/systemd/system/nexora-tunnel-"* \
    "$FAKE_ROOT/usr/local/bin/hextunnel"* "$FAKE_ROOT/usr/local/bin/sing-box-hextunnel" \
    "$FAKE_ROOT/usr/local/libexec/hextunnel"* "$FAKE_ROOT/etc/default/hextunnel-"* \
    "$FAKE_ROOT/etc/letsencrypt" "$FAKE_ROOT/etc/cron.d/certbot-renew"
  mkdir -p "$old_etc/versions" "$FAKE_ROOT/etc/nexora-tunnel" \
    "$FAKE_ROOT/var/lib/hextunnel/modules" "$FAKE_ROOT/var/lib/hextunnel/migrations" \
    "$FAKE_ROOT/var/lib/nexora-tunnel" \
    "$FAKE_ROOT/var/log/hextunnel" "$FAKE_ROOT/var/log/nexora-tunnel" \
    "$FAKE_ROOT/var/backups/hextunnel" "$FAKE_ROOT/var/backups/nexora-tunnel" \
    "$FAKE_ROOT/etc/systemd/system" "$FAKE_ROOT/usr/local/bin" \
    "$FAKE_ROOT/usr/local/libexec/hextunnel" "$FAKE_ROOT/etc/default" \
    "$FAKE_ROOT/etc/letsencrypt/renewal-hooks/deploy" "$FAKE_ROOT/etc/cron.d"
  printf 'NEXORA_TUNNEL_DOMAIN=old.example.test\n' > "$old_etc/hextunnel.env"
  cat > "$old_etc/secrets.env" <<'EOF'
# secretos del framework anterior (valores vivos ficticios)
HEXTUNNEL_HYSTERIA_PASSWORD=old-pass-1
HEXTUNNEL_HYSTERIA_OBFS=old-obfs-1

HEXTUNNEL_ZIVPN_PASSWORD=old-pass-2
EOF
  chmod 600 "$old_etc/secrets.env"
  printf 'license-key-ficticia\n' > "$old_etc/license.key"
  printf 'status=active\n' > "$old_etc/license-state.env"
  printf 'menu-version: unknown\n' > "$old_etc/menu-version"
  printf 'fake-public-key\n' > "$old_etc/update-public.pem"
  printf 'NEXORA_TUNNEL_VERSION=1.1.0\n' > "$old_etc/release.env"
  printf 'version=1.1.0\n' > "$old_etc/versions/framework"
  printf 'version=v26.3.27\n' > "$old_etc/versions/xray"
  printf 'installed_at=2026-01-01T00:00:00+00:00\nversion=1.1.0\norigin=install\n' > "$FAKE_ROOT/var/lib/hextunnel/modules/legacy-all"
  printf 'log viejo\n' > "$FAKE_ROOT/var/log/hextunnel/nexora-tunnel.log"
  printf 'respaldo viejo\n' > "$FAKE_ROOT/var/backups/hextunnel/backup.tar.gz"
  printf 'alice\n' > "$FAKE_ROOT/etc/deekayvpn/ssh_accounts.txt"
  printf 'old.example.test\n' > "$FAKE_ROOT/etc/deekayvpn/domain.txt"
  printf '#!/bin/sh\necho arranque\n' > "$FAKE_ROOT/etc/deekaystartup"
  cat > "$FAKE_ROOT/etc/systemd/system/deekaystartup.service" <<'EOF'
[Unit]
Description=Custom startup script
ConditionPathExists=/etc/deekaystartup
[Service]
Type=oneshot
ExecStart=/etc/deekaystartup
RemainAfterExit=true
[Install]
WantedBy=multi-user.target
EOF
  printf '[Unit]\nDescription=old health\n' > "$FAKE_ROOT/etc/systemd/system/hextunnel-health.service"
  printf '[Unit]\nDescription=old hysteria\n' > "$FAKE_ROOT/etc/systemd/system/hextunnel-hysteria.service"
  printf '[Unit]\nDescription=new health\n' > "$FAKE_ROOT/etc/systemd/system/nexora-tunnel-health.service"
  printf '#!/bin/bash\necho viejo\n' > "$FAKE_ROOT/usr/local/bin/hextunnel"
  printf 'sing-box viejo\n' > "$FAKE_ROOT/usr/local/bin/sing-box-hextunnel"
  printf 'badvpn viejo\n' > "$FAKE_ROOT/usr/local/libexec/hextunnel-badvpn-udpgw"
  printf 'auth viejo\n' > "$FAKE_ROOT/usr/local/libexec/hextunnel-hysteria2-auth"
  printf 'slipstream viejo\n' > "$FAKE_ROOT/usr/local/libexec/hextunnel/slipstream-server"
  printf 'SLOWDNS_NS=ns-old.example.test\n' > "$FAKE_ROOT/etc/default/hextunnel-slowdns"
  printf '#!/bin/bash\necho hook viejo\n' > "$FAKE_ROOT/etc/letsencrypt/renewal-hooks/deploy/hex-tunnel.sh"
  printf '0 0 * * * root /etc/letsencrypt/renewal-hooks/deploy/hex-tunnel.sh\n' > "$FAKE_ROOT/etc/cron.d/certbot-renew"
  # Instalación nueva ya presente: ejemplos sin configurar + directorios.
  cp "$ROOT/config/nexora-tunnel.env.example" "$FAKE_ROOT/etc/nexora-tunnel/nexora-tunnel.env"
  cp "$ROOT/config/secrets.env.example" "$FAKE_ROOT/etc/nexora-tunnel/secrets.env"
  chmod 600 "$FAKE_ROOT/etc/nexora-tunnel/nexora-tunnel.env" "$FAKE_ROOT/etc/nexora-tunnel/secrets.env"
}

stage framework-paths-move
build_fake_root
build_fake_legacy_framework
reset_migrate_state
: > "$SYSTEMCTL_CALLS"
migrate_legacy_paths_inventory
((${#MIGRATE_ABORT_REASONS[@]} == 0)) || { printf 'inventario Fase 10 abortó sin motivo: %s\n' "${MIGRATE_ABORT_REASONS[*]}" >&2; exit 1; }
[[ "${MIGRATE_LEGACY_SECRETS_KEYS}" == 3 ]]
grep -q 'hextunnel.env: el destino nuevo es el ejemplo sin configurar; se sustituye por el anterior' "$MIGRATE_REPORT_TMP"
grep -q 'deekayvpn -> /etc/nexora-tunnel/deekayvpn/' "$MIGRATE_REPORT_TMP"
grep -q 'unidad hextunnel-hysteria.service' "$MIGRATE_REPORT_TMP"
grep -q 'aviso: la unidad nueva nexora-tunnel-hysteria.service' "$MIGRATE_REPORT_TMP"
migrate_move_legacy_framework_paths
# Directorios y archivos movidos; los viejos ya no existen.
[[ ! -e "$FAKE_ROOT/etc/hextunnel" ]]
[[ -f "$FAKE_ROOT/etc/nexora-tunnel/nexora-tunnel.env" ]]
grep -q 'NEXORA_TUNNEL_DOMAIN=old.example.test' "$FAKE_ROOT/etc/nexora-tunnel/nexora-tunnel.env"
[[ -f "$FAKE_ROOT/etc/nexora-tunnel/license.key" ]]
[[ -f "$FAKE_ROOT/etc/nexora-tunnel/versions/xray" ]]
[[ ! -e "$FAKE_ROOT/etc/hextunnel/release.env" ]]
[[ ! -e "$FAKE_ROOT/etc/nexora-tunnel/release.env" ]]
[[ -f "$FAKE_ROOT/var/lib/nexora-tunnel/modules/legacy-all" ]]
[[ ! -e "$FAKE_ROOT/var/lib/hextunnel" ]]
[[ -f "$FAKE_ROOT/var/log/nexora-tunnel/nexora-tunnel.log" ]]
[[ -f "$FAKE_ROOT/var/backups/nexora-tunnel/backup.tar.gz" ]]
[[ -f "$FAKE_ROOT/etc/nexora-tunnel/deekayvpn/ssh_accounts.txt" ]]
[[ -f "$FAKE_ROOT/etc/nexora-tunnel/deekayvpn/ssh_limits.txt" ]]
[[ ! -e "$FAKE_ROOT/etc/deekayvpn" ]]
[[ -f "$FAKE_ROOT/etc/nexora-tunnel-startup" ]]
[[ ! -e "$FAKE_ROOT/etc/deekaystartup" ]]
# Secretos: claves renombradas, valores intactos, conteo verificado.
grep -q '^NEXORA_TUNNEL_HYSTERIA_PASSWORD=old-pass-1$' "$FAKE_ROOT/etc/nexora-tunnel/secrets.env"
grep -q '^NEXORA_TUNNEL_HYSTERIA_OBFS=old-obfs-1$' "$FAKE_ROOT/etc/nexora-tunnel/secrets.env"
grep -q '^NEXORA_TUNNEL_ZIVPN_PASSWORD=old-pass-2$' "$FAKE_ROOT/etc/nexora-tunnel/secrets.env"
! grep -q '^HEXTUNNEL_' "$FAKE_ROOT/etc/nexora-tunnel/secrets.env"
[[ "$(grep -c '^NEXORA_TUNNEL_[A-Z0-9_]*=' "$FAKE_ROOT/etc/nexora-tunnel/secrets.env")" == 3 ]]
grep -q 'secretos: 3 clave(s) renombradas' "$MIGRATE_REPORT_TMP"
# Unidades viejas eliminadas; la nueva de health ya existía; la de
# arranque se reescribió con rutas nuevas + enable.
[[ ! -e "$FAKE_ROOT/etc/systemd/system/hextunnel-hysteria.service" ]]
[[ ! -e "$FAKE_ROOT/etc/systemd/system/hextunnel-health.service" ]]
[[ -f "$FAKE_ROOT/etc/systemd/system/nexora-tunnel-health.service" ]]
[[ -f "$FAKE_ROOT/etc/systemd/system/nexora-tunnel-startup.service" ]]
grep -q '^ConditionPathExists=/etc/nexora-tunnel-startup$' "$FAKE_ROOT/etc/systemd/system/nexora-tunnel-startup.service"
grep -q '^ExecStart=/etc/nexora-tunnel-startup$' "$FAKE_ROOT/etc/systemd/system/nexora-tunnel-startup.service"
! grep -q 'deekaystartup' "$FAKE_ROOT/etc/systemd/system/nexora-tunnel-startup.service"
[[ ! -e "$FAKE_ROOT/etc/systemd/system/deekaystartup.service" ]]
grep -q '^stop hextunnel-hysteria.service$' "$SYSTEMCTL_CALLS"
grep -q '^disable hextunnel-hysteria.service$' "$SYSTEMCTL_CALLS"
grep -q '^daemon-reload$' "$SYSTEMCTL_CALLS"
grep -q '^enable nexora-tunnel-startup$' "$SYSTEMCTL_CALLS"
# Binarios, helpers y defaults viejos eliminados; hook viejo eliminado y
# cron actualizado.
[[ ! -e "$FAKE_ROOT/usr/local/bin/hextunnel" ]]
[[ ! -e "$FAKE_ROOT/usr/local/bin/sing-box-hextunnel" ]]
[[ ! -e "$FAKE_ROOT/usr/local/libexec/hextunnel-badvpn-udpgw" ]]
[[ ! -e "$FAKE_ROOT/usr/local/libexec/hextunnel" ]]
[[ ! -e "$FAKE_ROOT/etc/default/hextunnel-slowdns" ]]
[[ ! -e "$FAKE_ROOT/etc/letsencrypt/renewal-hooks/deploy/hex-tunnel.sh" ]]
grep -q 'nexora-tunnel.sh' "$FAKE_ROOT/etc/cron.d/certbot-renew"
! grep -q 'hex-tunnel.sh' "$FAKE_ROOT/etc/cron.d/certbot-renew"
grep -q 'nexora-tunnel update apply' "$MIGRATE_REPORT_TMP"
# Re-ejecución idempotente: sin estado viejo, el inventario no mueve nada.
reset_migrate_state
migrate_legacy_paths_inventory
((${#MIGRATE_ABORT_REASONS[@]} == 0))
((${#MIGRATE_LEGACY_ACTIONS[@]} == 0))
migrate_move_legacy_framework_paths

stage framework-paths-dry-run
build_fake_root
build_fake_legacy_framework
reset_migrate_state
NEXORA_TUNNEL_DRY_RUN=1
export NEXORA_TUNNEL_DRY_RUN
migrate_legacy_paths_inventory
((${#MIGRATE_ABORT_REASONS[@]} == 0))
migrate_move_legacy_framework_paths
# Nada escrito: todo sigue en su sitio viejo.
[[ -f "$FAKE_ROOT/etc/hextunnel/secrets.env" ]]
[[ -f "$FAKE_ROOT/etc/deekayvpn/ssh_accounts.txt" ]]
[[ -f "$FAKE_ROOT/etc/systemd/system/hextunnel-hysteria.service" ]]
[[ -f "$FAKE_ROOT/usr/local/bin/hextunnel" ]]
[[ -f "$FAKE_ROOT/etc/letsencrypt/renewal-hooks/deploy/hex-tunnel.sh" ]]
grep -q '^HEXTUNNEL_HYSTERIA_PASSWORD=old-pass-1$' "$FAKE_ROOT/etc/hextunnel/secrets.env"
NEXORA_TUNNEL_DRY_RUN=0
export NEXORA_TUNNEL_DRY_RUN

stage framework-paths-unknown-aborts
# Entrada desconocida en /etc/hextunnel: aborta sin escribir nada.
build_fake_root
build_fake_legacy_framework
printf 'desconocido\n' > "$FAKE_ROOT/etc/hextunnel/archivo-raro.txt"
reset_migrate_state
migrate_legacy_paths_inventory
((${#MIGRATE_ABORT_REASONS[@]} > 0))
[[ "${MIGRATE_ABORT_REASONS[0]}" == *"archivo-raro.txt"* ]]
[[ -f "$FAKE_ROOT/etc/hextunnel/secrets.env" ]]
# Clave no HEXTUNNEL_* en secrets.env: aborta sin escribir nada.
build_fake_legacy_framework
printf 'OTRA_CLAVE=1\n' >> "$FAKE_ROOT/etc/hextunnel/secrets.env"
reset_migrate_state
migrate_legacy_paths_inventory
found_reason=0
for reason in "${MIGRATE_ABORT_REASONS[@]}"; do
  [[ "$reason" == *"OTRA_CLAVE"* ]] && found_reason=1
done
((found_reason == 1))
[[ -f "$FAKE_ROOT/etc/hextunnel/secrets.env" ]]
# Unidad vieja desconocida: aborta sin escribir nada.
build_fake_legacy_framework
printf '[Unit]\n' > "$FAKE_ROOT/etc/systemd/system/hextunnel-inventado.service"
reset_migrate_state
migrate_legacy_paths_inventory
found_reason=0
for reason in "${MIGRATE_ABORT_REASONS[@]}"; do
  [[ "$reason" == *"hextunnel-inventado.service"* ]] && found_reason=1
done
((found_reason == 1))
# migrate_run completo aborta sin escribir nada con el inventario sucio.
reset_migrate_state
printf 'alice\n' > "$REGISTRY"
if ( migrate_run > "$TMPDIR_TEST/migrate-abort.out" 2>&1 ); then
  printf 'migrate_run no abortó con el inventario Fase 10 sucio\n' >&2; exit 1
fi
[[ ! -e "$STATE_DIR/modules" ]]
[[ -f "$FAKE_ROOT/etc/hextunnel/secrets.env" ]]
[[ -f "$FAKE_ROOT/etc/deekayvpn/ssh_accounts.txt" ]]

stage framework-paths-collision-aborts
# El secrets.env nuevo ya configurado por el operador: no se sobrescribe.
build_fake_root
build_fake_legacy_framework
printf 'NEXORA_TUNNEL_HYSTERIA_PASSWORD=valor-del-operador\n' >> "$FAKE_ROOT/etc/nexora-tunnel/secrets.env"
reset_migrate_state
migrate_legacy_paths_inventory
found_reason=0
for reason in "${MIGRATE_ABORT_REASONS[@]}"; do
  [[ "$reason" == *"no es el ejemplo sin configurar"* ]] && found_reason=1
done
((found_reason == 1))
[[ -f "$FAKE_ROOT/etc/hextunnel/secrets.env" ]]

stage framework-paths-migrate-run
# migrate_run end-to-end con estado viejo: mueve el estado y luego adopta
# el legacy; el backfill usa el registro ya movido (bob por límite).
build_fake_root
build_fake_legacy_framework
reset_migrate_state
printf 'alice\n' > "$REGISTRY"
: > "$BACKUP_CALLS"; : > "$NEXORA_TUNNEL_CALLS"; : > "$CHECK_CALLS"
migrate_run > "$TMPDIR_TEST/migrate-f10.out" 2>&1
grep -q '^create$' "$BACKUP_CALLS"
grep -q '^doctor$' "$NEXORA_TUNNEL_CALLS"
[[ -f "$FAKE_ROOT/etc/nexora-tunnel/deekayvpn/ssh_accounts.txt" ]]
grep -Fxq bob "$REGISTRY"
grep -q 'Migración de identificadores (Fase 10)' "$(ls "$MIGRATION_DIR"/*/report.md)"
grep -q 'secretos: 3 clave(s) renombradas' "$(ls "$MIGRATION_DIR"/*/report.md)"


printf 'migrate tests: ok\n'
