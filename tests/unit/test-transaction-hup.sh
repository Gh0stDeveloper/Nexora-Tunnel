#!/usr/bin/env bash
# Fase 1: una muerte por SIGHUP a mitad de transacción marca el fallo y hace
# rollback, igual que ERR/INT/TERM (PLAN.md §3.5: las transacciones 095936 y
# 100547 del VPS quedaron RUNNING huérfanas porque HUP no estaba atrapado).
# La prueba estática verifica las trampas en install.sh y lib/update.sh; la
# dinámica mata con HUP un proceso real a mitad de transacción (stubbed: sin
# systemd, sin sistema de archivos real, solo $TMP).
set -Eeuo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
TMP="$(mktemp -d /tmp/nexora-tunnel-transaction-hup-test.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

stage() { printf 'TEST: %s\n' "$1"; }

# --- Comprobación estática: HUP en cada trampa y en cada cierre ------------
stage static-traps
# install.sh: 2 trampas de transacción (install/uninstall) + 2 cierres.
# upgrade ya no abre transacción propia (Fase 3): delega en el orquestador
# (lib/update-run.sh), que corre cada componente en un hijo con su propia
# transacción dentro de update_component (ver abajo, con HUP); el manejo de
# señales del orquestador lo cubre tests/integration/test-updater-hup.sh.
[[ "$(grep -cF "trap 'transaction_fail" "$ROOT/install.sh")" == 2 ]]
[[ "$(grep -cF 'ERR INT TERM HUP' "$ROOT/install.sh")" == 4 ]]
# lib/update.sh: 1 trampa (update_component) + 1 cierre
[[ "$(grep -cF "trap 'transaction_fail" "$ROOT/lib/update.sh")" == 1 ]]
[[ "$(grep -cF 'ERR INT TERM HUP' "$ROOT/lib/update.sh")" == 2 ]]
# Ninguna trampa de transacción sin HUP, ningún cierre sin HUP
if grep -Eq "trap 'transaction_fail.*ERR INT TERM'$" "$ROOT/install.sh" \
  || grep -Eq "trap 'transaction_fail.*ERR INT TERM'$" "$ROOT/lib/update.sh"; then
  printf 'queda una trampa de transacción sin HUP\n' >&2
  exit 1
fi
if grep -Eq 'trap - ERR INT TERM$' "$ROOT/install.sh" \
  || grep -Eq 'trap - ERR INT TERM$' "$ROOT/lib/update.sh"; then
  printf 'queda un cierre de trampa sin HUP\n' >&2
  exit 1
fi

# --- Proceso hijo: transacción real (lib/rollback.sh + lib/backup.sh) -------
# Se escribe a un archivo para ejecutarlo como proceso independiente y poder
# matarlo con HUP. MODE=new usa la trampa con HUP; MODE=old, la trampa
# anterior sin HUP (control negativo: debe morir sin rollback).
write_child() {
  cat > "$TMP/hup-child.sh" <<'CHILD'
#!/usr/bin/env bash
set -u
ROOT="$HUP_TEST_ROOT"
WORK="$HUP_TEST_WORK"
MODE="$HUP_TEST_MODE"
require_root() { :; }
command_exists() { command -v "$1" >/dev/null 2>&1; }
die() { printf 'child failure: %s\n' "$*" >&2; exit 1; }
log_info() { :; }
log_warn() { :; }
log_error() { :; }
log_success() { :; }
log_dry() { :; }
ensure_dir() { mkdir -p "$2"; }
firewall_restore() { :; }
export NEXORA_TUNNEL_STATE="$WORK/state"
export NEXORA_TUNNEL_OPERATION_LOCK_FILE="$WORK/operation.lock"
export NEXORA_TUNNEL_OPERATION_LOCK_HELD=0
export NEXORA_TUNNEL_DRY_RUN=0
export NEXORA_TUNNEL_FORCE=0
# shellcheck disable=SC1091
source "$ROOT/lib/rollback.sh"
# shellcheck disable=SC1091
source "$ROOT/lib/backup.sh"
victim="$WORK/victim.txt"
printf 'ORIGINAL\n' > "$victim"
transaction_begin "hup-test-$MODE"
backup_path "$victim"
if [[ "$MODE" == new ]]; then
  trap 'transaction_fail "$?" "$BASH_LINENO" "$BASH_COMMAND"' ERR INT TERM HUP
else
  trap 'transaction_fail "$?" "$BASH_LINENO" "$BASH_COMMAND"' ERR INT TERM
fi
printf 'MODIFIED\n' > "$victim"
kill -HUP $$
sleep 2
printf 'ERROR: el proceso sobrevivió a SIGHUP\n' >&2
exit 1
CHILD
}

run_child() {
  local mode="$1" work="$2" rc=0
  mkdir -p "$work"
  HUP_TEST_ROOT="$ROOT" HUP_TEST_WORK="$work" HUP_TEST_MODE="$mode" \
    bash "$TMP/hup-child.sh" || rc=$?
  printf '%s' "$rc" > "$work/exit-code"
}

# --- Caso A: trampa con HUP -> rollback, estado ROLLED_BACK -----------------
# Nota: transaction_fail escribe FAILED y a continuación rollback_transaction
# deja el estado final en ROLLED_BACK; FAILED es el marcador transitorio y el
# archivo `error` conserva el registro del fallo.
stage hup-rolls-back
write_child
run_child new "$TMP/new"
[[ "$(cat "$TMP/new/exit-code")" == 0 ]]
[[ "$(cat "$TMP/new/victim.txt")" == ORIGINAL ]]
tx_dir="$(find "$TMP/new/state/transactions" -mindepth 1 -maxdepth 1 -type d | head -n1)"
[[ -n "$tx_dir" ]]
[[ "$(cat "$tx_dir/status")" == ROLLED_BACK ]]
[[ -s "$tx_dir/error" ]]

# --- Caso B (control negativo): trampa sin HUP -> muerte sin rollback -------
stage old-trap-dies-without-rollback
run_child old "$TMP/old"
old_rc="$(cat "$TMP/old/exit-code")"
((old_rc >= 128))
[[ "$(cat "$TMP/old/victim.txt")" == MODIFIED ]]
old_tx_dir="$(find "$TMP/old/state/transactions" -mindepth 1 -maxdepth 1 -type d | head -n1)"
[[ -n "$old_tx_dir" ]]
[[ "$(cat "$old_tx_dir/status")" == RUNNING ]]
[[ ! -e "$old_tx_dir/error" ]]

printf 'transaction hup: ok\n'
