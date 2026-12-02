#!/usr/bin/env bash
# tests/unit/test-migrate.sh — `hextunnel update migrate` (lib/migrate.sh,
# Fase 4, PLAN.md §5).
#
# Cubre, con una raíz ficticia (HEXTUNNEL_MIGRATE_ROOT) y stubs en PATH
# (systemctl, binarios, dpkg-query, chage, hextunnel-backup, hextunnel,
# hextunnel-update); sin servicios reales ni red:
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
#     menú sin marcador -> /etc/hextunnel/menu-version con "unknown",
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
export HEXTUNNEL_ROOT="$ROOT"
export HEXTUNNEL_INSTALL_DIR="$ROOT"
export HEXTUNNEL_DRY_RUN=0

TMPDIR_TEST="$(mktemp -d /tmp/hextunnel-migrate.XXXXXX)"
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
HEXTUNNEL_CALLS="$TMPDIR_TEST/hextunnel.calls"
CHECK_CALLS="$TMPDIR_TEST/check.calls"
mkdir -p "$STUB_BIN" "$FAKE_ROOT" "$VERSIONS_DIR" "$ETC_DIR" "$STATE_DIR" \
  "$LOG_DIR" "$MIGRATION_DIR" "$LIMITS_DIR"
: > "$BACKUP_CALLS"; : > "$HEXTUNNEL_CALLS"; : > "$CHECK_CALLS"
trap 'rm -rf "$TMPDIR_TEST"' EXIT

stage() { printf 'TEST: %s\n' "$1"; }

export PATH="$STUB_BIN:$PATH"
export HEXTUNNEL_ETC="$ETC_DIR"
export HEXTUNNEL_STATE="$STATE_DIR"
export HEXTUNNEL_VERSIONS_DIR="$VERSIONS_DIR"
export HEXTUNNEL_MODULE_STATE_DIR="$STATE_DIR/modules"
export HEXTUNNEL_MIGRATE_ROOT="$FAKE_ROOT"
export HEXTUNNEL_MIGRATION_DIR="$MIGRATION_DIR"
export HEXTUNNEL_PANEL_SSH_REGISTRY="$REGISTRY"
export HEXTUNNEL_LIMITS_DIR="$LIMITS_DIR"
export HEXTUNNEL_MENU_FILE="$MENU_FILE"
export HEXTUNNEL_SLIPSTREAM_REPO="$FAKE_ROOT/opt/slipstream-rust"
export HEXTUNNEL_LOG_DIR="$LOG_DIR"
export HEXTUNNEL_SECRETS_FILE="$ETC_DIR/secrets.env"
export HEXTUNNEL_OPERATION_LOCK_FILE="$TMPDIR_TEST/operation.lock"
export HEXTUNNEL_BACKUP_CMD="$STUB_BIN/hextunnel-backup"
export HEXTUNNEL_MIGRATE_HEXTUNNEL_CMD="$STUB_BIN/hextunnel"
export HEXTUNNEL_MIGRATE_CHECK_CMD="$STUB_BIN/hextunnel-update"
export SYSTEMCTL_ACTIVE SYSTEMCTL_UNITS CHAGE_DATA BACKUP_CALLS
export HEXTUNNEL_CALLS CHECK_CALLS
export SUDO_USER=dave

# --- Stubs -------------------------------------------------------------------

cat > "$STUB_BIN/systemctl" <<'EOF'
#!/usr/bin/env bash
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
printf 'stub-badvpn-udpgw\n' > "$STUB_BIN/hextunnel-badvpn-udpgw"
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
cat > "$STUB_BIN/hextunnel-backup" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$BACKUP_CALLS"
if [[ "${HEXTUNNEL_TEST_BACKUP_FAIL:-0}" == 1 ]]; then
  printf 'respaldo simulado: fallo\n' >&2
  exit 1
fi
exit 0
EOF
cat > "$STUB_BIN/hextunnel" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$HEXTUNNEL_CALLS"
case "$1" in
  doctor)
    printf 'Nexora Tunnel Doctor\nVersión: 1.0.0\n'
    if [[ "${HEXTUNNEL_TEST_DOCTOR_FAIL:-0}" == 1 ]]; then exit 1; fi
    exit 0
    ;;
  status)
    printf 'xray           OK\n'
    exit 0
    ;;
  *) exit 1 ;;
esac
EOF
cat > "$STUB_BIN/hextunnel-update" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$CHECK_CALLS"
if [[ "$1" == check ]]; then
  printf 'component | installed | available | action\nxray | v26.3.27 | v26.3.27 | al día\ntodo al día\n'
  if [[ "${HEXTUNNEL_TEST_CHECK_FAIL:-0}" == 1 ]]; then exit 1; fi
  exit 0
fi
exit 1
EOF
chmod +x "$STUB_BIN"/*

SLOWDNS_SHA="$(sha256sum "$STUB_BIN/sldns-server" | awk '{print tolower($1)}')"
UDPCUSTOM_SHA="$(sha256sum "$STUB_BIN/udp-custom" | awk '{print tolower($1)}')"
BADVPN_SHA="$(sha256sum "$STUB_BIN/hextunnel-badvpn-udpgw" | awk '{print tolower($1)}')"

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
  cp "$STUB_BIN/hextunnel-badvpn-udpgw" "$FAKE_ROOT/usr/bin/badvpn-udpgw"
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
  MIGRATE_REPORT_TMP="$(mktemp /tmp/hextunnel-migrate-test-report.XXXXXX)"
}

# Librerías reales.
for file in common logging backup rollback systemd firewall secrets validation modules versions update update-run migrate; do
  # shellcheck disable=SC1090
  source "$ROOT/lib/$file.sh"
done
init_logging
load_runtime_config
load_hextunnel_secrets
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
[[ "${MIGRATE_VERSION[framework]}" == 1.1.0 ]]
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
grep -q '^version=1.1.0$' "$STATE_DIR/modules/legacy-all"
grep -q '^adopted_at=' "$STATE_DIR/modules/legacy-all"
grep -q '^adopted_by=1.1.0$' "$STATE_DIR/modules/legacy-all"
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
marker_version="$(grep -E -m1 '^# hextunnel-version: ' "$ROOT/legacy/menu/menu.sh" | grep -Eo '[0-9]+\.[0-9]+\.[0-9]+')"
[[ "$marker_version" == "$(tr -d '\r\n' < "$ROOT/VERSION")" ]]
bash "$ROOT/scripts/prepare-legacy-runtime.sh" "$ROOT/legacy/install-all.sh" \
  "$TMPDIR_TEST/install-beta.sh" beta "$ROOT/legacy/menu/menu.sh" \
  "$TMPDIR_TEST/menu-beta.sh" >/dev/null
grep -q "^# hextunnel-version: $(tr -d '\r\n' < "$ROOT/VERSION")\$" "$TMPDIR_TEST/menu-beta.sh"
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
HEXTUNNEL_DRY_RUN=1
export HEXTUNNEL_DRY_RUN
migrate_run --dry-run > "$TMPDIR_TEST/dryrun.out" 2>&1
grep -q 'Dry-run' "$TMPDIR_TEST/dryrun.out"
[[ ! -e "$STATE_DIR/modules" ]]
[[ ! -e "$VERSIONS_DIR/xray" ]]
[[ "$(grep -c . "$REGISTRY")" == 1 ]]
[[ ! -e "$ETC_DIR/menu-version" ]]
[[ -z "$(ls -A "$MIGRATION_DIR" 2>/dev/null || true)" ]]
HEXTUNNEL_DRY_RUN=0
export HEXTUNNEL_DRY_RUN

stage cli-dispatch
reset_migrate_state
printf 'alice\n' > "$REGISTRY"
bash "$ROOT/bin/hextunnel-update" migrate --dry-run > "$TMPDIR_TEST/cli.out" 2>&1
grep -q 'Dry-run' "$TMPDIR_TEST/cli.out"
[[ ! -e "$STATE_DIR/modules" ]]
if bash "$ROOT/bin/hextunnel-update" bogus 2>/dev/null; then
  printf 'hextunnel-update aceptó un subcomando desconocido\n' >&2; exit 1
fi

stage migrate-run-end-to-end
reset_migrate_state
printf 'alice\n' > "$REGISTRY"
: > "$BACKUP_CALLS"; : > "$HEXTUNNEL_CALLS"; : > "$CHECK_CALLS"
migrate_run > "$TMPDIR_TEST/migrate.out" 2>&1
grep -q '^create$' "$BACKUP_CALLS"
grep -q '^doctor$' "$HEXTUNNEL_CALLS"
grep -q '^status$' "$HEXTUNNEL_CALLS"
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
HEXTUNNEL_TEST_BACKUP_FAIL=1
export HEXTUNNEL_TEST_BACKUP_FAIL
if ( migrate_run > "$TMPDIR_TEST/migrate-fail.out" 2>&1 ); then
  printf 'migrate_run no abortó con el respaldo fallido\n' >&2; exit 1
fi
[[ ! -e "$STATE_DIR/modules" ]]
[[ ! -e "$VERSIONS_DIR/xray" ]]
[[ "$(grep -c . "$REGISTRY")" == 1 ]]
HEXTUNNEL_TEST_BACKUP_FAIL=0
export HEXTUNNEL_TEST_BACKUP_FAIL

printf 'migrate tests: ok\n'
