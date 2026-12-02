#!/usr/bin/env bash

operation_lock_acquire() {
  local label="${1:-operation}" lock_file="$NEXORA_TUNNEL_OPERATION_LOCK_FILE"
  [[ "${NEXORA_TUNNEL_OPERATION_LOCK_HELD:-0}" == 1 ]] && return 0
  command_exists flock || die "flock es obligatorio para operaciones transaccionales."
  install -d -m 755 "$(dirname "$lock_file")"
  exec 8>>"$lock_file"
  flock -n 8 || die "Otra operación de Nexora Tunnel está en curso. Revisa $lock_file."
  NEXORA_TUNNEL_OPERATION_LOCK_HELD=1
  export NEXORA_TUNNEL_OPERATION_LOCK_HELD
  printf 'pid=%s\noperation=%s\nstarted_at=%s\n' "$$" "$label" "$(date -Is)" > "$lock_file"
  chmod 600 "$lock_file"
}

operation_lock_release() {
  [[ "${NEXORA_TUNNEL_OPERATION_LOCK_HELD:-0}" == 1 ]] || return 0
  : > "$NEXORA_TUNNEL_OPERATION_LOCK_FILE" 2>/dev/null || true
  flock -u 8 2>/dev/null || true
  exec 8>&-
  NEXORA_TUNNEL_OPERATION_LOCK_HELD=0
  export NEXORA_TUNNEL_OPERATION_LOCK_HELD
}

transaction_status() {
  local dir="${1:-${NEXORA_TUNNEL_TRANSACTION_DIR:-}}"
  [[ -n "$dir" && -f "$dir/status" ]] || {
    printf UNKNOWN
    return 0
  }
  tr -d '\r\n' < "$dir/status"
}

transaction_begin() {
  require_root
  local label="${1:-change}" id
  operation_lock_acquire "$label"
  ensure_dir 700 "$NEXORA_TUNNEL_STATE"
  ensure_dir 700 "$NEXORA_TUNNEL_STATE/transactions"
  id="$(date +%Y%m%d-%H%M%S)-$$-${label//[^A-Za-z0-9_.-]/_}"
  NEXORA_TUNNEL_TRANSACTION_DIR="$NEXORA_TUNNEL_STATE/transactions/$id"
  NEXORA_TUNNEL_TRANSACTION_FAILING=0
  export NEXORA_TUNNEL_TRANSACTION_DIR NEXORA_TUNNEL_TRANSACTION_FAILING
  if [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" != 1 ]]; then
    mkdir -p "$NEXORA_TUNNEL_TRANSACTION_DIR/files"
    : > "$NEXORA_TUNNEL_TRANSACTION_DIR/files.manifest"
    : > "$NEXORA_TUNNEL_TRANSACTION_DIR/services.manifest"
    : > "$NEXORA_TUNNEL_TRANSACTION_DIR/created-users.manifest"
    printf '%s\n' RUNNING > "$NEXORA_TUNNEL_TRANSACTION_DIR/status"
  fi
  log_info "Transacción iniciada: $id"
}

record_service_state() {
  local service="$1" enabled=disabled active=inactive
  [[ -n "${NEXORA_TUNNEL_TRANSACTION_DIR:-}" && "${NEXORA_TUNNEL_DRY_RUN:-0}" != 1 ]] || return 0
  grep -Fq "|$service|" "$NEXORA_TUNNEL_TRANSACTION_DIR/services.manifest" 2>/dev/null && return 0
  systemctl is-enabled --quiet "$service" 2>/dev/null && enabled=enabled
  systemctl is-active --quiet "$service" 2>/dev/null && active=active
  printf 'SERVICE|%s|%s|%s\n' "$service" "$enabled" "$active" >> "$NEXORA_TUNNEL_TRANSACTION_DIR/services.manifest"
}

restore_transaction_files() {
  local dir="$1" status path key backup
  [[ -f "$dir/files.manifest" ]] || return 0
  while IFS='|' read -r status path key; do
    [[ -n "$path" ]] || continue
    if [[ "$status" == EXISTS ]]; then
      backup="$dir/files/$key"
      # INF-H8: nunca borrar la ruta viva si su respaldo no existe (respaldo
      # fallido o parcial). Se conserva el archivo actual y se avisa.
      if [[ ! -e "$backup" && ! -L "$backup" ]]; then
        log_warn "Respaldo ausente para $path; se conserva la ruta viva sin restaurar."
        continue
      fi
      rm -rf -- "$path"
      mkdir -p "$(dirname "$path")"
      cp -a -- "$backup" "$path"
    else
      rm -rf -- "$path"
    fi
  done < <(tac "$dir/files.manifest" 2>/dev/null || true)
}

quiesce_transaction_services() {
  local dir="$1" marker service enabled active
  [[ -f "$dir/services.manifest" ]] || return 0

  # Stop in reverse registration order so dependants are terminated before
  # their supporting services. A unit may already have LoadState=not-found
  # while its process is still alive, therefore stop/kill is attempted without
  # filtering by LoadState.
  while IFS='|' read -r marker service enabled active; do
    [[ "$marker" == SERVICE && -n "$service" ]] || continue
    [[ "$active" == inactive ]] || continue

    if systemctl is-active --quiet "$service" 2>/dev/null; then
      log_warn "Deteniendo servicio creado durante la transacción: $service"
    fi
    systemctl stop "$service" >/dev/null 2>&1 || true
    if systemctl is-active --quiet "$service" 2>/dev/null; then
      systemctl kill --kill-who=all --signal=TERM "$service" >/dev/null 2>&1 || true
      sleep 1
      systemctl stop "$service" >/dev/null 2>&1 || true
    fi
    if systemctl is-active --quiet "$service" 2>/dev/null; then
      systemctl kill --kill-who=all --signal=KILL "$service" >/dev/null 2>&1 || true
      systemctl stop "$service" >/dev/null 2>&1 || true
    fi
    systemctl reset-failed "$service" >/dev/null 2>&1 || true
  done < <(tac "$dir/services.manifest" 2>/dev/null || true)
}

# INF-M6: la limpieza actúa sobre la transacción pedida ($dir), nunca sobre la
# más reciente. La variante sin argumento solo existe para el preflight, que no
# tiene una transacción concreta que limpiar.
cleanup_rolled_back_services() {
  local dir="$1" status
  [[ -n "$dir" && -d "$dir" ]] || return 0
  status="$(transaction_status "$dir")"
  [[ "$status" == ROLLED_BACK ]] || return 0
  quiesce_transaction_services "$dir"
  systemctl daemon-reload >/dev/null 2>&1 || true
}

cleanup_latest_rolled_back_services() {
  local dir
  dir="$({ find "$NEXORA_TUNNEL_STATE/transactions" -mindepth 1 -maxdepth 1 -type d 2>/dev/null || true; } | sort | tail -n1)"
  [[ -n "$dir" && -d "$dir" ]] || return 0
  cleanup_rolled_back_services "$dir"
}

restore_transaction_services() {
  local dir="$1" marker service enabled active load_state
  [[ -f "$dir/services.manifest" ]] || return 0
  systemctl daemon-reload >/dev/null 2>&1 || true
  while IFS='|' read -r marker service enabled active; do
    [[ "$marker" == SERVICE ]] || continue
    load_state="$(systemctl show -p LoadState --value "$service" 2>/dev/null || true)"
    if [[ -z "$load_state" || "$load_state" == not-found ]]; then
      systemctl reset-failed "$service" >/dev/null 2>&1 || true
      continue
    fi
    if [[ "$enabled" == enabled ]]; then
      systemctl enable "$service" >/dev/null 2>&1 || log_warn "No se pudo restaurar enable de $service"
    else
      systemctl disable "$service" >/dev/null 2>&1 || true
    fi
    if [[ "$active" == active ]]; then
      systemctl restart "$service" >/dev/null 2>&1 || log_warn "No se pudo restaurar el estado activo de $service"
    else
      systemctl stop "$service" >/dev/null 2>&1 || true
    fi
    systemctl reset-failed "$service" >/dev/null 2>&1 || true
  done < "$dir/services.manifest"
}

restore_created_users() {
  local dir="$1" marker username group_created
  [[ -f "$dir/created-users.manifest" ]] || return 0
  while IFS='|' read -r marker username group_created; do
    [[ "$marker" == USER && -n "$username" ]] || continue
    userdel "$username" >/dev/null 2>&1 || true
    if [[ "$group_created" == 1 ]]; then
      groupdel "$username" >/dev/null 2>&1 || true
    fi
  done < <(tac "$dir/created-users.manifest" 2>/dev/null || true)
}

rollback_transaction() {
  require_root
  local id="${1:-}" dir status acquired_here=0
  if [[ "${NEXORA_TUNNEL_OPERATION_LOCK_HELD:-0}" != 1 ]]; then
    operation_lock_acquire rollback
    acquired_here=1
  fi
  if [[ -z "$id" ]]; then
    dir="$({ find "$NEXORA_TUNNEL_STATE/transactions" -mindepth 1 -maxdepth 1 -type d 2>/dev/null || true; } | sort | tail -n1)"
  elif [[ "$id" == /* ]]; then
    dir="$id"
  else
    dir="$NEXORA_TUNNEL_STATE/transactions/$id"
  fi
  [[ -n "$dir" && -d "$dir" ]] || {
    ((acquired_here == 0)) || operation_lock_release
    die "No se encontró la transacción solicitada."
  }

  status="$(transaction_status "$dir")"
  if [[ "$status" == ROLLED_BACK ]]; then
    # INF-M6: limpiar los servicios de ESTA transacción, no los de la última.
    cleanup_rolled_back_services "$dir"
    log_info "La transacción ya fue restaurada: $(basename "$dir")"
    ((acquired_here == 0)) || operation_lock_release
    return 0
  fi
  if [[ "$status" == COMMITTED && "${NEXORA_TUNNEL_FORCE:-0}" != 1 ]]; then
    ((acquired_here == 0)) || operation_lock_release
    die "La transacción está confirmada; usa --force para restaurarla conscientemente."
  fi

  log_warn "Restaurando transacción: $(basename "$dir")"
  quiesce_transaction_services "$dir"
  restore_transaction_files "$dir"
  if declare -F restore_ipv6_runtime_state >/dev/null 2>&1; then
    restore_ipv6_runtime_state "$dir"
  fi
  firewall_restore "$dir"
  restore_transaction_services "$dir"
  restore_created_users "$dir"
  printf '%s\n' ROLLED_BACK > "$dir/status"
  log_success "Rollback completado."
  ((acquired_here == 0)) || operation_lock_release
}

transaction_fail() {
  local code="$1" line="$2" command="$3"
  # Las señales asíncronas se IGNORAN durante el rollback, no se
  # restablecen a su acción por defecto: un segundo HUP/INT/TERM
  # (p. ej. el que el orquestador reenvía al hijo con kill, que ya
  # recibió el HUP del grupo) llegaba mientras el rollback esperaba a
  # un comando externo —log_error horquilla varios sed— y re-entraba
  # aquí; el guard NEXORA_TUNNEL_TRANSACTION_FAILING salía entonces con el
  # código del momento (a veces 0) y el rollback quedaba a medias: la
  # transacción seguía RUNNING y los archivos sin restaurar
  # (test-updater-hup.sh, hup-mid-component, ~1 de cada 2). Con las
  # señales ignoradas, el segundo HUP se descarta y el rollback
  # termina (FAILED -> ROLLED_BACK) antes de salir con el código
  # original. La trampa ERR se quita como antes (sin ella no hay
  # re-entrada por un fallo dentro del rollback).
  trap '' HUP INT TERM
  trap - ERR

  if [[ "${NEXORA_TUNNEL_TRANSACTION_FAILING:-0}" == 1 ]]; then
    operation_lock_release
    exit "$code"
  fi
  NEXORA_TUNNEL_TRANSACTION_FAILING=1
  export NEXORA_TUNNEL_TRANSACTION_FAILING

  if declare -F artifact_prefetch_cancel_all >/dev/null 2>&1; then
    artifact_prefetch_cancel_all
  fi
  log_error "Falló la transacción en línea $line: $command (código $code)"
  if [[ -n "${NEXORA_TUNNEL_TRANSACTION_DIR:-}" && "${NEXORA_TUNNEL_DRY_RUN:-0}" != 1 ]]; then
    printf '%s\n' FAILED > "$NEXORA_TUNNEL_TRANSACTION_DIR/status"
    printf 'line=%s command=%s code=%s\n' "$line" "$command" "$code" > "$NEXORA_TUNNEL_TRANSACTION_DIR/error"
    rollback_transaction "$NEXORA_TUNNEL_TRANSACTION_DIR" || true
  fi
  operation_lock_release
  exit "$code"
}

transaction_commit() {
  [[ -n "${NEXORA_TUNNEL_TRANSACTION_DIR:-}" ]] || return 0
  if declare -F artifact_prefetch_cancel_all >/dev/null 2>&1; then
    artifact_prefetch_cancel_all
  fi
  if [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" != 1 ]]; then
    local status
    status="$(transaction_status "$NEXORA_TUNNEL_TRANSACTION_DIR")"
    [[ "$status" == RUNNING ]] || die "No se puede confirmar una transacción en estado $status."
    printf '%s\n' COMMITTED > "$NEXORA_TUNNEL_TRANSACTION_DIR/status"
    ln -sfn "$NEXORA_TUNNEL_TRANSACTION_DIR" "$NEXORA_TUNNEL_STATE/last-successful"
  fi
  log_success "Transacción confirmada: $(basename "$NEXORA_TUNNEL_TRANSACTION_DIR")"
  operation_lock_release
}
