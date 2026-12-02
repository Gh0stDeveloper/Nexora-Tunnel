#!/usr/bin/env bash
# lib/update-run.sh — orquestador del actualizador por componente (Fase 3).
#
# Flujo (PLAN.md §3.4):
#   (a) fase de lectura: respaldo previo obligatorio con nexora-tunnel-backup
#       create, descarga + verificación del manifiesto firmado, comparación
#       con lo instalado; sin cambios -> "todo al día" y salida 0.
#   (b) fase de prefetch: descarga + verificación de TODOS los artefactos
#       necesarios antes de tocar nada; si una descarga falla, se aborta.
#   (c) fase de aplicación, en orden de dependencias, una transacción por
#       componente vía update_component (que ya la gestiona); si un
#       componente falla, su transacción hace rollback solo de él, se
#       registra el fallo y la corrida se detiene (salvo --continue-on-error).
#   (d) framework primero, con re-ejecución del código nuevo.
#   (e) Xray se reinicia EL ÚLTIMO y solo si se actualizó su binario.
#
# Decisiones y desviaciones respecto al plan (ver MANIFEST.md de la entrega):
#   - El orquestador NO abre su propia transacción por componente: la
#     transacción vive dentro de update_component (lib/update.sh). Cada
#     componente se ejecuta en un subproceso hijo; si falla, el hijo ya
#     hizo rollback y el padre registra el fallo y detiene (o continúa).
#   - La validación (module_doctor) corre como comprobación posterior
#     (solo avisa): la validación que cierra la transacción es la de
#     update_component (*_validate + safe_restart_service), antes del
#     commit. Un doctor que falla tras el commit no puede revertir la
#     transacción sin --force, así que no bloquea la corrida.
#   - El reinicio diferido de Xray se hace con NEXORA_TUNNEL_UPDATE_DEFER_
#     XRAY_RESTART=1 (lib/update.sh salta su safe_restart_service y el
#     orquestador reinicia Xray al final, tras avisar si la sesión pasa
#     por el túnel).
#   - El prefetch NO reutiliza artifact_prefetch_* (lib/install-runtime.sh):
#     ese prefetch descarga desde las URLs fijadas de cada upstream, no
#     desde el manifiesto firmado. El orquestador descarga desde el
#     manifiesto con update_download_artifact (misma verificación SHA) y
#     update_component reutiliza la copia vía NEXORA_TUNNEL_UPDATE_PREFETCH_DIR.
#   - Sin cambios, el único efecto es el respaldo previo obligatorio: el
#     plan lo exige antes de comparar. "No tocar nada" se entiende como
#     no instalar, no registrar y no abrir transacciones.
#   - No hay lock de corrida completa: cada componente adquiere el lock
#     de operación en su transacción. Dos `apply` concurrentes: el
#     segundo muere cerrado en el lock de su primer componente.
#   - BadVPN viaja con udp-custom: si el manifiesto lo marca desactualizado,
#     se añade udp-custom a la lista aunque su binario esté al día.
#
# Overrides para tests (nunca en producción):
#   NEXORA_TUNNEL_UPDATE_RUNS_DIR   directorio de corridas (defecto:
#                               $NEXORA_TUNNEL_STATE/update-runs).
#   NEXORA_TUNNEL_UPDATE_SELF       ruta de bin/nexora-tunnel-update (desacoplo
#                               y re-ejecución tras framework).
#   NEXORA_TUNNEL_UPDATE_NO_REEXEC  =1 omite la re-ejecución tras framework.
#   NEXORA_TUNNEL_BACKUP_CMD        comando de respaldo (defecto:
#                               $NEXORA_TUNNEL_ROOT/bin/nexora-tunnel-backup).
#   NEXORA_TUNNEL_UPDATE_PUBLIC_IP  IP pública para el aviso del túnel.
[[ -n "${NEXORA_TUNNEL_UPDATE_RUN_LOADED:-}" ]] && return 0
NEXORA_TUNNEL_UPDATE_RUN_LOADED=1

# Orden de aplicación (dependencias, PLAN.md §3.4). "hysteria" es el nombre
# del módulo para el componente "sing-box" del manifiesto. legacy-runtime
# va justo después de framework: regenera el menú desde el árbol nuevo
# del framework (Fase 5 del split de legacy).
UPDATE_APPLY_ORDER=(framework legacy-runtime ssh xray hysteria hysteria2 zivpn slowdns slipstream udp-custom webmin)

# update_compare_name <nombre de aplicación>: nombre del componente en el
# manifiesto y en el registro de versiones (hysteria -> sing-box).
update_compare_name() {
  case "$1" in
    hysteria) printf 'sing-box' ;;
    *) printf '%s' "$1" ;;
  esac
}

# update_apply_module <componente>: módulo para module_doctor (vacío para
# framework, que no es un módulo, y para legacy-runtime, cuya validación
# vive dentro de update_legacy_runtime_menu; sin esto, module_doctor
# moriría con "Módulo desconocido" tras aplicar legacy-runtime).
update_apply_module() {
  case "$1" in
    framework|legacy-runtime) printf '' ;;
    *) printf '%s' "$1" ;;
  esac
}

update_runs_dir() {
  printf '%s' "${NEXORA_TUNNEL_UPDATE_RUNS_DIR:-${NEXORA_TUNNEL_STATE:-/var/lib/nexora-tunnel}/update-runs}"
}

update_run_log_path() {
  local log_dir="${NEXORA_TUNNEL_UPDATE_LOG_DIR:-${NEXORA_TUNNEL_LOG_DIR:-/var/log/nexora-tunnel}}"
  printf '%s/update-%s.log' "$log_dir" "$(date +%Y%m%d-%H%M%S)"
}

update_run_latest_dir() {
  local dir
  dir="$({ find "$(update_runs_dir)" -mindepth 1 -maxdepth 1 -type d 2>/dev/null || true; } | sort | tail -n1)"
  printf '%s' "$dir"
}

# update_run_begin <manifiesto>: crea el registro de corrida y deja
# NEXORA_TUNNEL_UPDATE_RUN_DIR / NEXORA_TUNNEL_UPDATE_RUN_ID exportados.
update_run_begin() {
  local manifest="$1" id dir
  id="$(date +%Y%m%d-%H%M%S)-$$"
  dir="$(update_runs_dir)/$id"
  install -d -m 700 "$(update_runs_dir)"
  install -d -m 700 "$dir"
  install -d -m 700 "$dir/prefetch"
  cp -f "$manifest" "$dir/manifest.json"
  printf 'running\n' > "$dir/status"
  {
    printf 'started_at=%s\n' "$(date -Is)"
    printf 'channel=%s\n' "${NEXORA_TUNNEL_UPDATE_CHANNEL:-stable}"
  } > "$dir/run.env"
  : > "$dir/components.tsv"
  if [[ -n "${NEXORA_TUNNEL_UPDATE_LOG_FILE:-${NEXORA_TUNNEL_LOG_FILE:-}}" ]]; then
    printf '%s\n' "${NEXORA_TUNNEL_UPDATE_LOG_FILE:-${NEXORA_TUNNEL_LOG_FILE:-}}" > "$dir/log"
  fi
  NEXORA_TUNNEL_UPDATE_RUN_DIR="$dir"
  NEXORA_TUNNEL_UPDATE_RUN_ID="$id"
  export NEXORA_TUNNEL_UPDATE_RUN_DIR NEXORA_TUNNEL_UPDATE_RUN_ID
  log_info "Corrida de actualización: $id"
}

# update_run_record_component <dir> <componente> <vieja> <nueva> <resultado> <txid>
# Columnas de components.tsv (sin cabecera): componente, vieja, nueva,
# resultado (done|failed), id de transacción (o vacío).
update_run_record_component() {
  local dir="$1" component="$2" old="$3" new="$4" result="$5" txid="$6" tmp
  [[ -d "$dir" ]] || return 0
  tmp="$(mktemp "$dir/.components.XXXXXX")"
  if [[ -s "$dir/components.tsv" ]]; then
    awk -F'\t' -v c="$component" '$1 != c' "$dir/components.tsv" > "$tmp" || true
  else
    : > "$tmp"
  fi
  printf '%s\t%s\t%s\t%s\t%s\n' "$component" "$old" "$new" "$result" "$txid" >> "$tmp"
  mv -f "$tmp" "$dir/components.tsv"
}

update_run_set_status() {
  local dir="${NEXORA_TUNNEL_UPDATE_RUN_DIR:-}" status="$1"
  [[ -n "$dir" && -d "$dir" ]] || return 0
  printf '%s\n' "$status" > "$dir/status"
}

# update_run_mark_failed [motivo]: marca la corrida como fallida y, si hay
# un componente en curso sin resultado registrado, lo marca failed.
update_run_mark_failed() {
  local dir="${NEXORA_TUNNEL_UPDATE_RUN_DIR:-}" component="${NEXORA_TUNNEL_UPDATE_CURRENT_COMPONENT:-}" reason="${1:-}"
  [[ -n "$dir" && -d "$dir" ]] || return 0
  [[ "$(cat "$dir/status" 2>/dev/null)" == running ]] || return 0
  if [[ -n "$component" ]]; then
    if ! awk -F'\t' -v c="$component" '$1 == c {found=1} END {exit !found}' "$dir/components.tsv" 2>/dev/null; then
      update_run_record_component "$dir" "$component" "" "" "failed" ""
    fi
  fi
  [[ -n "$reason" ]] && printf '%s\n' "$reason" > "$dir/error"
  printf 'failed\n' > "$dir/status"
  NEXORA_TUNNEL_UPDATE_CURRENT_COMPONENT=""
  export NEXORA_TUNNEL_UPDATE_CURRENT_COMPONENT
}

# update_run_on_signal <señal> <código>: trampa HUP/INT/TERM del orquestador.
# Mata al hijo en curso con la misma señal (su propia trampa hace rollback
# de su transacción), marca la corrida como fallida y sale. Con desacoplo
# (setsid) la señal no debería llegar nunca; la trampa es el seguro.
update_run_on_signal() {
  local signal="$1" code="$2"
  if [[ -n "${NEXORA_TUNNEL_UPDATE_CHILD_PID:-}" ]]; then
    kill -"$signal" "$NEXORA_TUNNEL_UPDATE_CHILD_PID" 2>/dev/null || true
  fi
  update_run_mark_failed "interrumpido por $signal"
  log_error "Actualización interrumpida por $signal."
  trap - EXIT HUP INT TERM
  exit "$code"
}

# update_run_exit_trap: si el proceso muere con la corrida en "running"
# (die, error no atrapado), la marca failed. No hace nada si ya está
# done/failed, y no se dispara en un exec (re-ejecución tras framework).
update_run_exit_trap() {
  local dir="${NEXORA_TUNNEL_UPDATE_RUN_DIR:-}"
  [[ -n "$dir" && -f "$dir/status" ]] || return 0
  [[ "$(cat "$dir/status" 2>/dev/null)" == running ]] || return 0
  update_run_mark_failed "proceso terminado inesperadamente"
}

# update_run_backup: respaldo previo obligatorio (PLAN.md §3.4a). En dry-run
# no se ejecuta (el dry-run no toca nada). Si falla, die y no se sigue.
update_run_backup() {
  local backup_cmd="${NEXORA_TUNNEL_BACKUP_CMD:-${NEXORA_TUNNEL_ROOT:-/opt/nexora-tunnel}/bin/nexora-tunnel-backup}"
  if [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]]; then
    log_dry "nexora-tunnel-backup create"
    return 0
  fi
  command -v "$backup_cmd" >/dev/null 2>&1 || [[ -x "$backup_cmd" ]] \
    || die "No se encontró el comando de respaldo: $backup_cmd"
  log_info "Respaldo previo obligatorio antes de actualizar."
  "$backup_cmd" create || die "El respaldo previo falló; no se actualiza nada."
}

# update_compare_changed <manifiesto>: componentes con cambio, uno por línea,
# en orden de aplicación. Lee la tabla de versions_check_compare (misma
# lógica de comparación instalada-vs-disponible, incl. identidad por SHA).
update_compare_changed() {
  local manifest="$1" compare_output component compare_name line changed=()
  compare_output="$(versions_check_compare "$manifest")" || return 1
  for component in "${UPDATE_APPLY_ORDER[@]}"; do
    compare_name="$(update_compare_name "$component")"
    while IFS= read -r line; do
      case "$line" in
        "$compare_name | "*"| actualizar") changed+=("$component") ;;
      esac
    done <<< "$compare_output"
  done
  # BadVPN viaja con udp-custom: si solo BadVPN está desactualizado, la
  # actualización pasa por udp-custom igualmente.
  while IFS= read -r line; do
    case "$line" in
      "badvpn | "*"| actualizar")
        local found=0 c
        for c in "${changed[@]}"; do [[ "$c" == udp-custom ]] && found=1; done
        ((found == 0)) && changed+=(udp-custom)
        ;;
    esac
  done <<< "$compare_output"
  if ((${#changed[@]} > 0)); then
    printf '%s\n' "${changed[@]}"
  fi
}

update_manifest_version() {
  local manifest="$1" component="$2"
  jq -r --arg component "$(update_compare_name "$component")" \
    '.components[$component].version // empty' "$manifest" 2>/dev/null || true
}

# update_run_prefetch <manifiesto> <dir> <componente...>: descarga y verifica
# TODOS los artefactos antes de tocar nada. Componentes sin artefacto
# (ssh, webmin, slipstream, badvpn) no tienen nada que pre-descargar.
# Die si una descarga falla: se aborta antes de tocar nada.
update_run_prefetch() {
  local manifest="$1" prefetch_dir="$2"
  shift 2
  local component fields url expected
  for component in "$@"; do
    fields="$(update_manifest_artifact_fields "$manifest" "$component" 2>/dev/null || true)"
    [[ -n "$fields" ]] || continue
    IFS=$'\t' read -r url expected <<< "$fields"
    [[ -n "$url" && -n "$expected" ]] || continue
    log_info "Prefetch: $component"
    update_download_artifact "$manifest" "$component" "$prefetch_dir/$component" \
      || die "Prefetch falló para $component; no se tocó nada."
  done
}

# update_run_find_transaction <componente> <versión>: id de la transacción
# más reciente de update_component para ese componente y versión (el
# hijo la crea; el padre no puede leer su NEXORA_TUNNEL_TRANSACTION_DIR).
update_run_find_transaction() {
  local component="$1" version="$2" safe_version dir
  safe_version="${version//[^A-Za-z0-9_.-]/_}"
  dir="$({ find "${NEXORA_TUNNEL_STATE:-/var/lib/nexora-tunnel}/transactions" \
    -mindepth 1 -maxdepth 1 -type d \
    -name "*update-${component}-${safe_version}*" 2>/dev/null || true; } | sort | tail -n1)"
  [[ -n "$dir" ]] && basename "$dir" || true
}

# update_run_apply_component <componente> <versión>: un componente en un
# subproceso hijo (su transacción y su rollback viven ahí). Devuelve 0 si
# se aplicó (y se registró), 1 si falló (ya con rollback, registrado).
update_run_apply_component() {
  local component="$1" manifest_version="$2"
  local compare_name old_version tx_id="" rc=0 child_pid="" module=""
  compare_name="$(update_compare_name "$component")"
  old_version="$(installed_version "$compare_name" 2>/dev/null || true)"
  NEXORA_TUNNEL_UPDATE_CURRENT_COMPONENT="$component"
  export NEXORA_TUNNEL_UPDATE_CURRENT_COMPONENT
  log_info "Actualizando $component (${old_version:-?} -> $manifest_version)"
  # El hijo limpia las trampas del padre (incl. la EXIT de corrida) y deja
  # que update_component ponga las suyas; NEXORA_TUNNEL_UPDATE_DEFER_XRAY_
  # RESTART=1 difiere el reinicio de Xray al final de la corrida.
  ( trap - EXIT HUP INT TERM; NEXORA_TUNNEL_UPDATE_DEFER_XRAY_RESTART=1 update_component "$component" ) &
  child_pid=$!
  NEXORA_TUNNEL_UPDATE_CHILD_PID="$child_pid"
  export NEXORA_TUNNEL_UPDATE_CHILD_PID
  # NOTA (corrección de un bug propio, 2026-12-01): `if ! wait ...; then
  # rc=$?; fi` NO sirve: $? es el estado del pipeline negado (siempre 0),
  # así que un hijo que muere con error se leía como éxito y la corrida
  # seguía. `wait ... || rc=$?` sí captura el estado real del hijo.
  rc=0
  wait "$child_pid" || rc=$?
  NEXORA_TUNNEL_UPDATE_CHILD_PID=""
  export NEXORA_TUNNEL_UPDATE_CHILD_PID
  tx_id="$(update_run_find_transaction "$component" "$manifest_version")"
  if ((rc == 0)); then
    update_run_record_component "$NEXORA_TUNNEL_UPDATE_RUN_DIR" "$component" \
      "$old_version" "$manifest_version" "done" "$tx_id"
    # Comprobación posterior (solo avisa): la validación que cierra la
    # transacción ya la hizo update_component antes del commit.
    module="$(update_apply_module "$component")"
    if [[ -n "$module" ]] && declare -F module_doctor >/dev/null 2>&1; then
      module_doctor "$module" \
        || log_warn "doctor de $module avisó tras actualizar $component; revisa con: nexora-tunnel doctor"
    fi
    NEXORA_TUNNEL_UPDATE_CURRENT_COMPONENT=""
    export NEXORA_TUNNEL_UPDATE_CURRENT_COMPONENT
    log_success "$component actualizado a $manifest_version"
    return 0
  fi
  update_run_record_component "$NEXORA_TUNNEL_UPDATE_RUN_DIR" "$component" \
    "$old_version" "$manifest_version" "failed" "$tx_id"
  NEXORA_TUNNEL_UPDATE_CURRENT_COMPONENT=""
  export NEXORA_TUNNEL_UPDATE_CURRENT_COMPONENT
  log_error "$component falló (transacción ${tx_id:-?}); se detiene la corrida."
  return 1
}

# update_warn_tunnel_session: avisa (log + pantalla) si la sesión que lanzó
# la actualización pasa por el túnel Xray del propio VPS: en ese caso el
# reinicio de Xray cortará la sesión. Nunca detiene la actualización.
update_warn_tunnel_session() {
  local remote="" public=""
  [[ -n "${SSH_CONNECTION:-}" ]] || return 0
  remote="${SSH_CONNECTION%% *}"
  [[ -n "$remote" ]] || return 0
  if [[ -n "${NEXORA_TUNNEL_UPDATE_PUBLIC_IP:-}" ]]; then
    public="$NEXORA_TUNNEL_UPDATE_PUBLIC_IP"
  elif command -v curl >/dev/null 2>&1; then
    public="$(curl -fsS --max-time 5 https://api.ipify.org 2>/dev/null || true)"
  fi
  if [[ -z "$public" ]]; then
    log_warn "No se pudo determinar la IP pública; no se puede comprobar si la sesión pasa por el túnel."
    return 0
  fi
  if [[ "$remote" == "$public" ]]; then
    log_warn "Tu sesión pasa por el túnel Xray (IP remota $remote); al reiniciar Xray se cortará. La actualización sigue en segundo plano; reconecta directo al puerto 22."
    printf 'AVISO: tu sesión pasa por el túnel Xray; al reiniciar Xray se cortará. La actualización sigue; reconecta directo al puerto 22.\n' >&2
  fi
  return 0
}

# update_restart_xray_last: Xray se reinicia EL ÚLTIMO y solo si su binario
# se actualizó en esta corrida. Devuelve 1 si el reinicio falla.
update_restart_xray_last() {
  update_warn_tunnel_session
  log_info "Reinicio final de Xray (último paso de la corrida)."
  safe_restart_service xray "/usr/local/bin/xray run -test -config /etc/xray/config.json"
}

# update_reexec_after_framework <run-id> <args...>: tras actualizar el
# framework, el proceso re-ejecuta el código nuevo para continuar con los
# componentes restantes (patrón de bootstrap_upgrade_from_manifest). La
# corrida reanudada lee su registro y salta lo ya aplicado. Solo vuelve
# si la re-ejecución está omitida (tests) o no hay ruta del comando.
update_reexec_after_framework() {
  local run_id="$1"
  shift
  if [[ "${NEXORA_TUNNEL_UPDATE_NO_REEXEC:-0}" == 1 ]]; then
    log_info "Re-ejecución tras framework omitida (NEXORA_TUNNEL_UPDATE_NO_REEXEC=1); se continúa con el código actual."
    return 0
  fi
  if [[ -z "${NEXORA_TUNNEL_UPDATE_SELF:-}" ]]; then
    log_warn "No se puede re-ejecutar el código nuevo del framework (sin NEXORA_TUNNEL_UPDATE_SELF); se continúa con el código actual."
    return 0
  fi
  log_info "Framework actualizado; re-ejecutando el actualizador nuevo para continuar."
  exec env NEXORA_TUNNEL_UPDATE_RESUME_RUN="$run_id" NEXORA_TUNNEL_UPDATE_DETACHED=1 \
    "$NEXORA_TUNNEL_UPDATE_SELF" "$@"
}

# update_apply_detach <log> <args...>: doble fork + setsid; el padre
# imprime PID + log y sale. El hijo re-invoca el comando en primer plano.
update_apply_detach() {
  local log_file="$1"
  shift
  local pidfile pid="" waited=0
  pidfile="$(mktemp /tmp/nexora-tunnel-update-detach.XXXXXX)"
  (
    ( setsid env NEXORA_TUNNEL_UPDATE_DETACHED=1 NEXORA_TUNNEL_UPDATE_LOG_FILE="$log_file" \
      "$NEXORA_TUNNEL_UPDATE_SELF" "$@" >>"$log_file" 2>&1 < /dev/null & echo $! > "$pidfile" ) &
  )
  while [[ ! -s "$pidfile" && "$waited" -lt 50 ]]; do
    sleep 0.1
    waited=$((waited + 1))
  done
  pid="$(cat "$pidfile" 2>/dev/null || true)"
  rm -f "$pidfile"
  if [[ -z "$pid" ]]; then
    log_error "No se pudo desacoplar la actualización."
    return 1
  fi
  printf 'Actualización desacoplada: PID %s\nLog: %s\n' "$pid" "$log_file"
  log_info "Actualización desacoplada: PID $pid, log $log_file"
  return 0
}

# update_apply_all [--all | --only <lista>] [--dry-run] [--detach]
#   [--foreground] [--continue-on-error] [--channel stable|testing]
#
# Orquestador completo. Desacoplado por defecto (decisión de Pedro, PLAN.md
# §7 Fase 3): sin --foreground, el padre desacopla el trabajo y sale
# imprimiendo PID + log. --dry-run nunca desacopla ni toca nada.
update_apply_all() {
  local only_list="" continue_on_error=0 dry_run=0 detach=1
  local channel="" rc=0 work="" manifest="" run_id=""
  local -a changed=() wanted=() ordered=() child_args=()
  local component version
  while (($# > 0)); do
    case "$1" in
      --all) only_list="" ;;
      --only) shift; only_list="${1:-}"; [[ -n "$only_list" ]] || die "--only exige una lista de componentes." ;;
      --only=*) only_list="${1#*=}" ;;
      --dry-run) dry_run=1 ;;
      --detach) detach=1 ;;
      --foreground) detach=0 ;;
      --continue-on-error) continue_on_error=1 ;;
      --channel) shift; channel="${1:-}" ;;
      --channel=*) channel="${1#*=}" ;;
      *) die "Opción desconocida para update apply: $1" ;;
    esac
    shift
  done
  if [[ -n "$channel" ]]; then
    [[ "$channel" == stable || "$channel" == testing ]] \
      || die "Canal de actualización inválido: $channel"
    NEXORA_TUNNEL_UPDATE_CHANNEL="$channel"
    export NEXORA_TUNNEL_UPDATE_CHANNEL
  fi
  [[ "${NEXORA_TUNNEL_UPDATE_CHANNEL:-stable}" == stable || "${NEXORA_TUNNEL_UPDATE_CHANNEL:-stable}" == testing ]] \
    || die "Canal de actualización inválido: ${NEXORA_TUNNEL_UPDATE_CHANNEL:-stable}"
  if ((dry_run == 1)); then
    NEXORA_TUNNEL_DRY_RUN=1
    export NEXORA_TUNNEL_DRY_RUN
  fi

  require_root
  trap 'update_run_on_signal HUP 129' HUP
  trap 'update_run_on_signal INT 130' INT
  trap 'update_run_on_signal TERM 143' TERM
  trap 'update_run_exit_trap' EXIT

  # Desacoplo por defecto (salvo dry-run, foreground o hijo ya desacoplado).
  if ((detach == 1 && dry_run == 0)) && [[ "${NEXORA_TUNNEL_UPDATE_DETACHED:-0}" != 1 ]]; then
    if [[ -n "${NEXORA_TUNNEL_UPDATE_SELF:-}" ]]; then
      local log_file
      log_file="$(update_run_log_path)"
      install -d -m 750 "$(dirname "$log_file")"
      touch "$log_file" && chmod 640 "$log_file"
      child_args=(apply --foreground)
      if [[ -n "$only_list" ]]; then
        child_args+=(--only "$only_list")
      else
        child_args+=(--all)
      fi
      ((continue_on_error == 1)) && child_args+=(--continue-on-error)
      child_args+=(--channel "${NEXORA_TUNNEL_UPDATE_CHANNEL:-stable}")
      if update_apply_detach "$log_file" "${child_args[@]}"; then
        trap - EXIT HUP INT TERM
        return 0
      fi
      trap - EXIT HUP INT TERM
      return 1
    fi
    log_warn "apply --detach sin ruta del comando (NEXORA_TUNNEL_UPDATE_SELF); se continúa en primer plano."
  fi

  # --- Fase de lectura (sin cambios, salvo el respaldo obligatorio) -------
  if [[ -n "${NEXORA_TUNNEL_UPDATE_RESUME_RUN:-}" ]]; then
    # Reanudación tras framework: el manifiesto ya se verificó en la
    # corrida original y vive en el registro; no se respalda ni se
    # descarga de nuevo.
    run_id="$NEXORA_TUNNEL_UPDATE_RESUME_RUN"
    NEXORA_TUNNEL_UPDATE_RUN_DIR="$(update_runs_dir)/$run_id"
    NEXORA_TUNNEL_UPDATE_RUN_ID="$run_id"
    export NEXORA_TUNNEL_UPDATE_RUN_DIR NEXORA_TUNNEL_UPDATE_RUN_ID
    [[ -d "$NEXORA_TUNNEL_UPDATE_RUN_DIR" ]] \
      || die "No se encontró la corrida a reanudar: $run_id"
    [[ -s "$NEXORA_TUNNEL_UPDATE_RUN_DIR/manifest.json" ]] \
      || die "La corrida $run_id no tiene manifiesto guardado."
    manifest="$NEXORA_TUNNEL_UPDATE_RUN_DIR/manifest.json"
    log_info "Reanudando corrida $run_id con el código nuevo del framework."
  else
    update_run_backup
    work="$(mktemp -d /tmp/nexora-tunnel-update-apply.XXXXXX)"
    # La descarga del manifiesto se verifica SIEMPRE (firma + esquema),
    # también en dry-run: update_fetch_verified_manifest omite la firma
    # en dry-run, así que aquí se descarga con NEXORA_TUNNEL_DRY_RUN=0.
    local saved_dry_run="${NEXORA_TUNNEL_DRY_RUN:-0}"
    NEXORA_TUNNEL_DRY_RUN=0
    export NEXORA_TUNNEL_DRY_RUN
    update_fetch_verified_manifest "$work"
    NEXORA_TUNNEL_DRY_RUN="$saved_dry_run"
    export NEXORA_TUNNEL_DRY_RUN
    manifest="$work/manifest.json"
  fi

  # Componentes con cambio, en orden de dependencias.
  mapfile -t changed < <(update_compare_changed "$manifest") || {
    [[ -n "$work" ]] && rm -rf "$work"
    trap - EXIT HUP INT TERM
    return 1
  }

  # --only: solo los pedidos (se acepta "sing-box" como alias de hysteria),
  # en orden de dependencias, no en el orden en que se escribieron.
  if [[ -n "$only_list" ]]; then
    local -a only_norm=()
    local item
    IFS=',' read -r -a only_norm <<< "$only_list"
    for item in "${only_norm[@]}"; do
      [[ "$item" == sing-box ]] && item="hysteria"
      local known=0 c
      for c in "${UPDATE_APPLY_ORDER[@]}"; do [[ "$c" == "$item" ]] && known=1; done
      ((known == 1)) || die "Componente desconocido en --only: $item"
    done
    for component in "${UPDATE_APPLY_ORDER[@]}"; do
      local sel=0
      for item in "${only_norm[@]}"; do [[ "$item" == "$component" ]] && sel=1; done
      if ((sel == 1)); then
        for item in "${changed[@]}"; do [[ "$item" == "$component" ]] && wanted+=("$component"); done
      fi
    done
    changed=("${wanted[@]}")
  fi
  ordered=("${changed[@]}")

  if ((${#ordered[@]} == 0)); then
    printf 'todo al día\n'
    log_info "todo al día"
    [[ -n "$work" ]] && rm -rf "$work"
    trap - EXIT HUP INT TERM
    return 0
  fi

  if ((dry_run == 1)); then
    for component in "${ordered[@]}"; do
      version="$(update_manifest_version "$manifest" "$component")"
      local old
      old="$(installed_version "$(update_compare_name "$component")" 2>/dev/null || true)"
      log_dry "actualizar $component (${old:-?} -> $version)"
      printf 'dry-run: %s %s -> %s\n' "$component" "${old:-?}" "$version"
    done
    [[ -n "$work" ]] && rm -rf "$work"
    trap - EXIT HUP INT TERM
    return 0
  fi

  # --- Registro de corrida + prefetch (sin tocar nada instalado) -----------
  if [[ -z "${NEXORA_TUNNEL_UPDATE_RESUME_RUN:-}" ]]; then
    update_run_begin "$manifest"
    run_id="$NEXORA_TUNNEL_UPDATE_RUN_ID"
  fi
  export NEXORA_TUNNEL_UPDATE_PREFETCH_DIR="$NEXORA_TUNNEL_UPDATE_RUN_DIR/prefetch"
  if ! update_run_prefetch "$manifest" "$NEXORA_TUNNEL_UPDATE_PREFETCH_DIR" "${ordered[@]}"; then
    update_run_mark_failed "prefetch falló"
    [[ -n "$work" ]] && rm -rf "$work"
    trap - EXIT HUP INT TERM
    return 1
  fi
  [[ -n "$work" ]] && rm -rf "$work"
  work=""
  # A partir de aquí el manifiesto es la copia guardada en la corrida
  # (el temporal ya se borró); la reanudación tras framework ya lo usa.
  manifest="$NEXORA_TUNNEL_UPDATE_RUN_DIR/manifest.json"

  # Componentes ya aplicados (solo en reanudación tras framework).
  local -a done_set=()
  if [[ -n "${NEXORA_TUNNEL_UPDATE_RESUME_RUN:-}" && -s "$NEXORA_TUNNEL_UPDATE_RUN_DIR/components.tsv" ]]; then
    while IFS=$'\t' read -r comp _old _new result _tx; do
      [[ "$result" == "done" ]] && done_set+=("$comp")
    done < "$NEXORA_TUNNEL_UPDATE_RUN_DIR/components.tsv"
  fi

  # --- Fase de aplicación --------------------------------------------------
  local -a applied=()
  local failed_component=""
  for component in "${ordered[@]}"; do
    local skip=0 d
    for d in "${done_set[@]}"; do [[ "$d" == "$component" ]] && skip=1; done
    ((skip == 1)) && continue
    version="$(update_manifest_version "$manifest" "$component")"
    if update_run_apply_component "$component" "$version"; then
      applied+=("$component")
      if [[ "$component" == framework ]]; then
        child_args=(apply --foreground)
        if [[ -n "$only_list" ]]; then
          child_args+=(--only "$only_list")
        else
          child_args+=(--all)
        fi
        ((continue_on_error == 1)) && child_args+=(--continue-on-error)
        child_args+=(--channel "${NEXORA_TUNNEL_UPDATE_CHANNEL:-stable}")
        # Re-ejecuta el código nuevo (o vuelve si está omitido). Tras el
        # exec este proceso ya no existe; la reanudación continúa la
        # corrida con el mismo run id.
        update_reexec_after_framework "$run_id" "${child_args[@]}"
      fi
    else
      failed_component="$component"
      if ((continue_on_error == 1)); then
        log_warn "$component falló; se continúa con los demás (--continue-on-error)."
        continue
      fi
      break
    fi
  done

  if [[ -n "$failed_component" && "$continue_on_error" != 1 ]]; then
    update_run_set_status "failed"
    log_error "Corrida $run_id fallida en $failed_component."
    trap - EXIT HUP INT TERM
    return 1
  fi

  # Xray se reinicia EL ÚLTIMO y solo si su binario se actualizó.
  local xray_applied=0 a
  for a in "${applied[@]}"; do [[ "$a" == xray ]] && xray_applied=1; done
  if ((xray_applied == 1)); then
    if ! update_restart_xray_last; then
      update_run_set_status "failed"
      log_error "Corrida $run_id: Xray no quedó activo tras el reinicio final. Revisa el estado y, si hace falta, revierte su transacción: nexora-tunnel-update rollback --component xray"
      trap - EXIT HUP INT TERM
      return 1
    fi
  fi

  if [[ -n "$failed_component" ]]; then
    update_run_set_status "failed"
    log_error "Corrida $run_id terminada con fallos (componente $failed_component)."
    trap - EXIT HUP INT TERM
    return 1
  fi
  update_run_set_status "done"
  log_success "Corrida $run_id completada: $(join_by ', ' "${applied[@]}")"
  printf 'Actualización completada (corrida %s).\n' "$run_id"
  printf 'Comprueba el sistema con: sudo nexora-tunnel doctor\n'
  trap - EXIT HUP INT TERM
  return 0
}

# update_status [--run <id>]: lee update-runs/ + log y muestra en curso /
# terminado / falló (y en qué componente). Sale 0 si hay corrida, 1 si no.
update_status() {
  local run_id="" dir status started_at channel log_path line
  while (($# > 0)); do
    case "$1" in
      --run) shift; run_id="${1:-}"; [[ -n "$run_id" ]] || die "--run exige un id." ;;
      --run=*) run_id="${1#*=}" ;;
      *) die "Opción desconocida para update status: $1" ;;
    esac
    shift
  done
  if [[ -n "$run_id" ]]; then
    [[ "$run_id" =~ ^[A-Za-z0-9._-]+$ ]] || die "Id de corrida inválido: $run_id"
    dir="$(update_runs_dir)/$run_id"
    [[ -d "$dir" ]] || { log_error "No se encontró la corrida: $run_id"; return 1; }
  else
    dir="$(update_run_latest_dir)"
    [[ -n "$dir" ]] || { log_info "No hay corridas de actualización registradas."; return 1; }
  fi
  run_id="$(basename "$dir")"
  status="$(tr -d '\r\n' < "$dir/status" 2>/dev/null || printf '?')"
  started_at="$(awk -F= '$1=="started_at"{print $2}' "$dir/run.env" 2>/dev/null || true)"
  channel="$(awk -F= '$1=="channel"{print $2}' "$dir/run.env" 2>/dev/null || true)"
  log_path="$(cat "$dir/log" 2>/dev/null || true)"
  printf 'Corrida: %s\n' "$run_id"
  case "$status" in
    running) printf 'Estado: en curso\n' ;;
    done) printf 'Estado: terminada\n' ;;
    failed) printf 'Estado: falló\n' ;;
    *) printf 'Estado: %s\n' "$status" ;;
  esac
  [[ -n "$started_at" ]] && printf 'Iniciada: %s\n' "$started_at"
  [[ -n "$channel" ]] && printf 'Canal: %s\n' "$channel"
  [[ -n "$log_path" ]] && printf 'Log: %s\n' "$log_path"
  if [[ -s "$dir/error" ]]; then
    printf 'Error: %s\n' "$(cat "$dir/error")"
  fi
  printf 'Componentes:\n'
  if [[ -s "$dir/components.tsv" ]]; then
    while IFS=$'\t' read -r comp old new result tx; do
      printf '  %s %s -> %s %s' "$comp" "${old:-?}" "${new:-?}" "$result"
      [[ -n "$tx" ]] && printf ' (transacción %s)' "$tx"
      printf '\n'
    done < "$dir/components.tsv"
  else
    printf '  (ninguno)\n'
  fi
  return 0
}

# update_rollback_one_transaction <txid> <force 0|1>: revierte una
# transacción. Nunca revierte a ciegas una RUNNING; una COMMITTED exige
# --force (comportamiento actual de rollback_transaction).
update_rollback_one_transaction() {
  local txid="$1" force="$2"
  local dir status
  dir="${NEXORA_TUNNEL_STATE:-/var/lib/nexora-tunnel}/transactions/$txid"
  [[ -d "$dir" ]] || die "No se encontró la transacción: $txid"
  status="$(transaction_status "$dir")"
  if [[ "$status" == RUNNING ]]; then
    die "La transacción $txid está RUNNING (huérfana o en curso); no se revierte a ciegas. Márcala FAILED a mano o déjala como historial."
  fi
  if [[ "$status" == COMMITTED && "$force" != 1 ]]; then
    die "La transacción $txid está confirmada; usa --force para restaurarla conscientemente."
  fi
  if [[ "$status" == ROLLED_BACK ]]; then
    log_info "La transacción $txid ya fue restaurada."
    return 0
  fi
  NEXORA_TUNNEL_FORCE="$force" rollback_transaction "$txid"
}

# update_run_latest_transaction <componente>: txid del componente aplicado
# en la corrida más reciente (o vacío si no hay ninguna).
update_run_latest_transaction() {
  local component="$1" dir tx
  for dir in $({ find "$(update_runs_dir)" -mindepth 1 -maxdepth 1 -type d 2>/dev/null || true; } | sort -r); do
    [[ -s "$dir/components.tsv" ]] || continue
    tx="$(awk -F'\t' -v c="$component" '$1 == c && $4 == "done" {print $5}' "$dir/components.tsv" | tail -n1)"
    if [[ -n "$tx" ]]; then
      printf '%s\t%s\n' "$tx" "$dir"
      return 0
    fi
  done
  return 1
}

# update_rollback_run [--component X | --run <id>] [--force]
update_rollback_run() {
  local component="" run_id="" force=0
  while (($# > 0)); do
    case "$1" in
      --component) shift; component="${1:-}"; [[ -n "$component" ]] || die "--component exige un nombre." ;;
      --component=*) component="${1#*=}" ;;
      --run) shift; run_id="${1:-}"; [[ -n "$run_id" ]] || die "--run exige un id." ;;
      --run=*) run_id="${1#*=}" ;;
      --force) force=1 ;;
      *) die "Opción desconocida para update rollback: $1" ;;
    esac
    shift
  done
  [[ -n "$component" && -n "$run_id" ]] && die "Indica --component o --run, no ambos."
  [[ -z "$component" && -z "$run_id" ]] && die "update rollback exige --component <componente> o --run <id>."
  require_root

  if [[ -n "$component" ]]; then
    local found tx dir
    found="$(update_run_latest_transaction "$component")" \
      || die "No hay ninguna corrida con $component aplicado."
    tx="${found%%$'\t'*}"
    dir="${found#*$'\t'}"
    update_rollback_one_transaction "$tx" "$force"
    printf 'rollback component=%s transaction=%s force=%s at=%s\n' \
      "$component" "$tx" "$force" "$(date -Is)" >> "$dir/rollback.log"
    log_success "Rollback de $component completado (transacción $tx)."
    return 0
  fi

  # Global: revierte las transacciones de la corrida en orden inverso.
  # Primero se validan TODAS (ninguna RUNNING, COMMITTED solo con --force)
  # y después se ejecutan, para no dejar la corrida a medias.
  [[ "$run_id" =~ ^[A-Za-z0-9._-]+$ ]] || die "Id de corrida inválido: $run_id"
  local dir
  dir="$(update_runs_dir)/$run_id"
  [[ -d "$dir" ]] || die "No se encontró la corrida: $run_id"
  [[ -s "$dir/components.tsv" ]] || die "La corrida $run_id no tiene componentes registrados."
  local -a ordered_tx=()
  local comp old new result tx
  local c
  for c in $(printf '%s\n' "${UPDATE_APPLY_ORDER[@]}" | tac); do
    while IFS=$'\t' read -r comp old new result tx; do
      if [[ "$comp" == "$c" && "$result" == "done" && -n "$tx" ]]; then
        ordered_tx+=("$comp|$tx")
      fi
    done < "$dir/components.tsv"
  done
  ((${#ordered_tx[@]} > 0)) || die "La corrida $run_id no tiene transacciones que revertir."
  local entry tx_dir tx_status
  for entry in "${ordered_tx[@]}"; do
    tx="${entry#*|}"
    tx_dir="${NEXORA_TUNNEL_STATE:-/var/lib/nexora-tunnel}/transactions/$tx"
    [[ -d "$tx_dir" ]] || die "No se encontró la transacción: $tx"
    tx_status="$(transaction_status "$tx_dir")"
    if [[ "$tx_status" == RUNNING ]]; then
      die "La transacción $tx está RUNNING; no se revierte la corrida a ciegas."
    fi
    if [[ "$tx_status" == COMMITTED && "$force" != 1 ]]; then
      die "La transacción $tx está confirmada; usa --force para revertir la corrida."
    fi
  done
  for entry in "${ordered_tx[@]}"; do
    comp="${entry%%|*}"
    tx="${entry#*|}"
    log_info "Revirtiendo $comp (transacción $tx)."
    update_rollback_one_transaction "$tx" "$force"
  done
  printf 'rollback run=%s force=%s at=%s\n' "$run_id" "$force" "$(date -Is)" >> "$dir/rollback.log"
  log_success "Rollback de la corrida $run_id completado."
  return 0
}
