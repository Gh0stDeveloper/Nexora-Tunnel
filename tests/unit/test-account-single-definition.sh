#!/usr/bin/env bash
set -Eeuo pipefail

# ACC-H6: account_create, account_xray_add y account_xray_remove_runtime deben
# estar definidos en un solo archivo bajo lib/ (la copia de
# lib/account-runtime-guards.sh). Si alguna vuelve a definirse en
# lib/accounts.sh (o en otro archivo), las dos copias divergen en silencio y
# la que se ejecuta depende del orden de los source.
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"

for fn in account_create account_xray_add account_xray_remove_runtime; do
  files="$(grep -rl -- "^${fn}() {" "$ROOT/lib" || true)"
  count="$(printf '%s\n' "$files" | grep -c . || true)"
  [[ "$count" == 1 ]] || {
    printf 'single definition violated: %s defined in %s file(s): %s\n' \
      "$fn" "$count" "$(printf '%s' "$files" | tr '\n' ' ')" >&2
    exit 1
  }
  [[ "$files" == *lib/account-runtime-guards.sh ]] || {
    printf 'single definition violated: %s must live in lib/account-runtime-guards.sh, found in %s\n' \
      "$fn" "$files" >&2
    exit 1
  }
done

printf 'account functions have a single definition: ok\n'

# Fase 2: las funciones de cuentas del menú heredado (create_user,
# delete_user, select_user y el resto del bloque SSH) viven en
# legacy/menu/menu.sh; cada una debe tener una sola definición en todo
# legacy/ (la extracción del heredoc no debe duplicarlas ni perderlas).
for fn in create_user delete_user select_user extend_user list_ssh_users list_real_users; do
  files="$(grep -rl -- "^${fn}() {" "$ROOT/legacy" || true)"
  count="$(printf '%s\n' "$files" | grep -c . || true)"
  [[ "$count" == 1 ]] || {
    printf 'single definition violated (legacy): %s defined in %s file(s): %s\n' \
      "$fn" "$count" "$(printf '%s' "$files" | tr '\n' ' ')" >&2
    exit 1
  }
  [[ "$files" == *legacy/menu/menu.sh ]] || {
    printf 'single definition violated (legacy): %s must live in legacy/menu/menu.sh, found in %s\n' \
      "$fn" "$files" >&2
    exit 1
  }
done

printf 'legacy account functions have a single definition (menu.sh): ok\n'
