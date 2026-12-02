#!/usr/bin/env bash
# lib/migrate.sh — `nexora-tunnel update migrate` (Fase 4, PLAN.md §5).
#
# Migración de la caja legacy real al modelo moderno SIN reinstalar:
# solo lectura del sistema vivo + escritura de registros. No reinicia
# ningún servicio, no toca ninguna config, cuenta ni binario.
#
# Pasos (PLAN.md §5.1), en orden:
#   1. Respaldo previo obligatorio con `nexora-tunnel-backup create` (vía
#      update_run_backup, lib/update-run.sh). Si falla, se aborta.
#   2. Inventario en vivo (solo lectura): servicios (systemctl is-active),
#      binarios + versiones, configs presentes, cuentas.
#   3. Backfill de /etc/nexora-tunnel/deekayvpn/ssh_accounts.txt desde los usuarios del
#      sistema (UID >= 1000, con expiración o límite registrado), excluyendo
#      ubuntu, root y $SUDO_USER (misma regla que el monitor corregido).
#   4. Estado moderno (solo registros): marcador
#      /var/lib/nexora-tunnel/modules/<módulo> (installed_at = fecha de
#      migración, version = detectada, origin=legacy-adopt) y registro
#      /etc/nexora-tunnel/versions/<componente> (versión + SHA +
#      adopted_from=legacy). Reutiliza record_installed_version
#      (lib/versions.sh) y legacy_all_adopt (modules/legacy-all.sh).
#   5. Rutas legacy adoptadas en su sitio: se registra la ruta real
#      (binary_path/config_path/unit en el registro del componente); no se
#      mueve nada. La convergencia es por componente, solo cuando ese
#      componente se actualice.
#   6. legacy-all marcado como adoptado (adopted_at + adopted_by). A partir
#      de ahí `install.sh upgrade` ya no muestra el aviso de "reinstala
#      manualmente" para esta caja.
#   7. Verificación sin reiniciar nada: doctor + status + update check (o
#      los comandos exactos, si no se pueden correr). Informe de migración
#      en <migrations>/<id>/report.md.
#   8. El menú se queda como gestor de cuentas. Solo se le añade el
#      marcador de versión en el menú generado (legacy/install-all.sh);
#      si el menú vivo no lo lleva (instalado antes de la Fase 4), migrate
#      escribe /etc/nexora-tunnel/menu-version indicando que la versión del
#      menú es desconocida hasta que el legacy lo regenere.
#
# Fase 10: antes del inventario, `migrate` mueve el estado del framework
# ANTERIOR (nombres hextunnel) a los nombres nuevos (ver
# migrate_legacy_paths_inventory / migrate_move_legacy_framework_paths
# más abajo). Este archivo es el ÚNICO del código que conoce las rutas
# viejas, y solo como origen; ese conocimiento se elimina en la release
# siguiente a la migración (DESIGN.md §2). El inventario legacy (paso 2)
# detecta el sistema vivo por los nombres VIEJOS y los NUEVOS (la caja
# vieja aún corre con los viejos cuando migrate empieza).
#
# Modos de fallo (PLAN.md §5.2): si un protocolo instalado no se detecta
# (servicio activo sin binario, config presente sin binario ni servicio,
# unidad presente sin nada más), o hay dos versiones distintas del mismo
# binario, la migración ABORTA listando lo no detectado y no escribe nada
# (salvo el respaldo previo). Las discrepancias de cuentas (en config pero
# no en .txt, o al revés) solo se REGISTRAN en el informe: no se borra ni
# se añade nada.
#
# Desviaciones respecto al plan §5 (documentadas en MANIFEST.md):
#   - El registro SSH es una línea por usuario (convención existente de
#     account_panel_registry_add); no admite `migrated_at` por línea sin
#     romper el monitor, que lee cada línea como un usuario. El
#     `migrated_at` de cada cuenta backfilleada queda en el informe y en
#     el archivo acompañante <registro>.migrated_at.
#   - `update_xray_core` del menú NO se marca como obsoleto aquí: hacerlo
#     exige tocar la lógica de install-all.sh y la tarea lo deja diferido.
#   - La verificación (doctor/status/check) avisa pero no hace fallar la
#     migración si doctor falla: doctor refleja el estado previo del
#     sistema, no la migración. El fallo queda en el informe.
#
# Dependencias: lib/versions.sh (detección y registro), lib/update-run.sh
# (update_run_backup, update_status), modules/legacy-all.sh
# (legacy_all_adopt). bin/nexora-tunnel-update las carga antes que este archivo.
#
# Overrides para tests (nunca en producción):
#   NEXORA_TUNNEL_MIGRATE_ROOT     raíz ficticia del sistema inventariado
#                              (defecto: vacío, el sistema real).
#   NEXORA_TUNNEL_MIGRATION_DIR    directorio de informes de migración
#                              (defecto: $NEXORA_TUNNEL_STATE/migrations).
#   NEXORA_TUNNEL_MIGRATE_NEXORA_TUNNEL_CMD  comando `nexora-tunnel` para doctor/status
#                              (defecto: $NEXORA_TUNNEL_ROOT/bin/nexora-tunnel).
#   NEXORA_TUNNEL_MIGRATE_CHECK_CMD      comando `nexora-tunnel-update` para check
#                              (defecto: $NEXORA_TUNNEL_ROOT/bin/nexora-tunnel-update).
[[ -n "${NEXORA_TUNNEL_MIGRATE_LOADED:-}" ]] && return 0
NEXORA_TUNNEL_MIGRATE_LOADED=1

# Servicios legacy que solo se inventarían (sin módulo moderno que
# adoptarlos): se registran en el informe, no se adoptan ni abortan.
MIGRATE_LEGACY_ONLY_SERVICES=(stunnel4 squid dnsdist dante ws-proxy haproxy)

# Módulos adoptables, en orden de escritura del estado.
MIGRATE_MODULE_ORDER=(ssh xray hysteria hysteria2 zivpn slowdns slipstream udp-custom webmin)

declare -A MIGRATE_DETECTED_MODULE=()
declare -A MIGRATE_VERSION=()
declare -A MIGRATE_SHA=()
declare -A MIGRATE_ROUTE=()
MIGRATE_ABORT_REASONS=()
MIGRATE_DISCREPANCIES=()
MIGRATE_BACKFILLED=()
MIGRATE_SKIPPED_USERS=()
MIGRATE_REPORT_TMP=""

migrate_warn() {
  if declare -F log_warn >/dev/null 2>&1; then
    log_warn "$@"
  else
    printf 'WARN: %s\n' "$*" >&2
  fi
}

migrate_info() {
  if declare -F log_info >/dev/null 2>&1; then
    log_info "$@"
  else
    printf 'INFO: %s\n' "$*" >&2
  fi
}

migrate_dry() {
  if declare -F log_dry >/dev/null 2>&1; then
    log_dry "$@"
  else
    printf 'DRY-RUN: %s\n' "$*" >&2
  fi
}

# migrate_path <ruta absoluta>: la ruta dentro de la raíz inventariada
# (vacía en producción: el sistema real).
migrate_path() {
  printf '%s%s' "${NEXORA_TUNNEL_MIGRATE_ROOT:-}" "$1"
}

migrate_migrations_dir() {
  printf '%s' "${NEXORA_TUNNEL_MIGRATION_DIR:-${NEXORA_TUNNEL_STATE:-/var/lib/nexora-tunnel}/migrations}"
}

migrate_ssh_registry() {
  printf '%s' "${NEXORA_TUNNEL_PANEL_SSH_REGISTRY:-/etc/nexora-tunnel/deekayvpn/ssh_accounts.txt}"
}

# migrate_report_line <línea>: acumula una línea del informe.
migrate_report_line() {
  [[ -n "$MIGRATE_REPORT_TMP" ]] || return 0
  printf '%s\n' "$1" >> "$MIGRATE_REPORT_TMP"
}

migrate_report_section() {
  migrate_report_line ""
  migrate_report_line "## $1"
}

# --- Sondas del sistema vivo (solo lectura) --------------------------------

migrate_service_active() {
  systemctl is-active --quiet "$1" 2>/dev/null
}

migrate_unit_exists() {
  local unit="$1"
  systemctl list-unit-files "$unit" 2>/dev/null | grep -q "^${unit}[[:space:]]"
}

# migrate_binary_identity <componente> <ruta>: identidad del binario en esa
# ruta (versión con flag, o SHA-256 donde no hay flag). Vacío si no se puede
# determinar. Nunca muere.
migrate_binary_identity() {
  local component="$1" path="$2" output token
  [[ -x "$path" ]] || return 0
  case "$component" in
    xray|hysteria2|sing-box)
      output="$("$path" version 2>&1 || true)"
      if declare -F versions_first_version_token >/dev/null 2>&1; then
        token="$(versions_first_version_token "$output")"
      else
        token="$(grep -Eo '[0-9]+\.[0-9]+\.[0-9]+' <<< "$output" | head -n1)"
      fi
      [[ -n "$token" ]] || return 0
      case "$component" in
        xray|hysteria2) printf 'v%s' "$token" ;;
        *) printf '%s' "$token" ;;
      esac
      ;;
    zivpn)
      output="$("$path" version 2>&1 || true)"
      token="$(grep -Eo '[0-9]+\.[0-9]+\.[0-9]+' <<< "$output" | head -n1 || true)"
      if [[ -z "$token" ]]; then
        output="$("$path" --help 2>&1 || true)"
        token="$(grep -Eo '[0-9]+\.[0-9]+\.[0-9]+' <<< "$output" | head -n1 || true)"
      fi
      [[ -n "$token" ]] || return 0
      printf 'v%s' "$token"
      ;;
    slowdns|udp-custom|badvpn)
      sha256sum "$path" 2>/dev/null | awk '{print tolower($1)}'
      ;;
    *) return 0 ;;
  esac
  return 0
}

# migrate_scan_binaries <componente> <candidato...>: imprime una línea
# "<ruta>\t<identidad>" por cada candidato ejecutable existente.
migrate_scan_binaries() {
  local component="$1" candidate identity
  shift
  for candidate in "$@"; do
    candidate="$(migrate_path "$candidate")"
    [[ -x "$candidate" ]] || continue
    identity="$(migrate_binary_identity "$component" "$candidate")"
    printf '%s\t%s\n' "$candidate" "$identity"
  done
}

# migrate_first_existing <ruta...>: primera ruta existente (bajo la raíz
# inventariada), o vacío.
migrate_first_existing() {
  local candidate
  for candidate in "$@"; do
    candidate="$(migrate_path "$candidate")"
    if [[ -e "$candidate" ]]; then
      printf '%s' "$candidate"
      return 0
    fi
  done
  return 0
}

# migrate_active_unit <unidad...>: primera unidad activa, o vacío.
migrate_active_unit() {
  local unit
  for unit in "$@"; do
    if migrate_service_active "$unit"; then
      printf '%s' "$unit"
      return 0
    fi
  done
  return 0
}

# migrate_any_unit_exists <unidad...>: 0 si alguna unidad existe.
migrate_any_unit_exists() {
  local unit
  for unit in "$@"; do
    migrate_unit_exists "$unit" && return 0
  done
  return 1
}

# --- Inventario ---------------------------------------------------------------

# migrate_collect_protocol <proto>: detecta un protocolo y rellena
# MIGRATE_DETECTED_MODULE / MIGRATE_VERSION / MIGRATE_SHA / MIGRATE_ROUTE,
# o añade motivos a MIGRATE_ABORT_REASONS. Las variables EV_* son locales
# a cada llamada (se redeclaran).
migrate_collect_protocol() {
  local proto="$1" module component
  local -a ev_binaries=() ev_identities=()
  local ev_binary="" ev_service="" ev_config="" ev_version="" ev_sha=""
  local ev_unit_exists=0 ev_detected=0
  local idx path identity distinct_identities="" entry
  local abort_before=${#MIGRATE_ABORT_REASONS[@]}

  case "$proto" in
    xray) module=xray; component=xray ;;
    hysteria) module=hysteria; component=sing-box ;;
    hysteria2) module=hysteria2; component=hysteria2 ;;
    zivpn) module=zivpn; component=zivpn ;;
    slowdns) module=slowdns; component=slowdns ;;
    slipstream) module=slipstream; component=slipstream ;;
    udp-custom) module=udp-custom; component=udp-custom ;;
    badvpn) module=""; component=badvpn ;;
    ssh) module=ssh; component=ssh ;;
    webmin) module=webmin; component=webmin ;;
    *) return 0 ;;
  esac

  # Binarios candidatos (rutas legacy y modernas).
  case "$proto" in
    xray)
      while IFS=$'\t' read -r path identity; do
        ev_binaries+=("$path"); ev_identities+=("$identity")
      done < <(migrate_scan_binaries xray /usr/local/bin/xray /usr/bin/xray)
      ev_service="$(migrate_active_unit xray)"
      ev_config="$(migrate_first_existing /etc/xray/config.json)"
      migrate_any_unit_exists xray && ev_unit_exists=1
      ;;
    hysteria)
      while IFS=$'\t' read -r path identity; do
        ev_binaries+=("$path"); ev_identities+=("$identity")
      done < <(migrate_scan_binaries sing-box /usr/local/bin/sing-box-nexora-tunnel /usr/local/bin/sing-box-hextunnel /usr/local/bin/sing-box /usr/bin/sing-box)
      ev_service="$(migrate_active_unit hysteria-server nexora-tunnel-hysteria hextunnel-hysteria)"
      ev_config="$(migrate_first_existing /etc/hysteria1/config.json)"
      migrate_any_unit_exists hysteria-server nexora-tunnel-hysteria hextunnel-hysteria && ev_unit_exists=1
      ;;
    hysteria2)
      while IFS=$'\t' read -r path identity; do
        ev_binaries+=("$path"); ev_identities+=("$identity")
      done < <(migrate_scan_binaries hysteria2 /usr/local/bin/hysteria2)
      ev_service="$(migrate_active_unit hysteria2-server hysteria2)"
      ev_config="$(migrate_first_existing /etc/hysteria2/config.json)"
      migrate_any_unit_exists hysteria2-server hysteria2 && ev_unit_exists=1
      ;;
    zivpn)
      while IFS=$'\t' read -r path identity; do
        ev_binaries+=("$path"); ev_identities+=("$identity")
      done < <(migrate_scan_binaries zivpn /usr/local/bin/zivpn)
      ev_service="$(migrate_active_unit zivpn)"
      ev_config="$(migrate_first_existing /etc/zivpn/config.json)"
      migrate_any_unit_exists zivpn && ev_unit_exists=1
      ;;
    slowdns)
      while IFS=$'\t' read -r path identity; do
        ev_binaries+=("$path"); ev_identities+=("$identity")
      done < <(migrate_scan_binaries slowdns /usr/local/bin/sldns-server /etc/slowdns/sldns-server)
      ev_service="$(migrate_active_unit server-sldns)"
      ev_config="$(migrate_first_existing /etc/default/nexora-tunnel-slowdns /etc/default/hextunnel-slowdns /etc/slowdns/server.key)"
      migrate_any_unit_exists server-sldns && ev_unit_exists=1
      ;;
    slipstream)
      # Sin binario con flag: la evidencia es el repo git de build y la
      # unidad. El binario moderno también cuenta si está presente.
      if [[ -x "$(migrate_path /usr/local/libexec/nexora-tunnel/slipstream-server)" ]]; then
        ev_binaries+=("$(migrate_path /usr/local/libexec/nexora-tunnel/slipstream-server)")
        ev_identities+=("")
      fi
      if [[ -x "$(migrate_path /usr/local/libexec/hextunnel/slipstream-server)" ]]; then
        ev_binaries+=("$(migrate_path /usr/local/libexec/hextunnel/slipstream-server)")
        ev_identities+=("")
      fi
      ev_service="$(migrate_active_unit slipstream)"
      ev_config="$(migrate_first_existing /opt/slipstream-rust)"
      migrate_any_unit_exists slipstream && ev_unit_exists=1
      ;;
    udp-custom)
      while IFS=$'\t' read -r path identity; do
        ev_binaries+=("$path"); ev_identities+=("$identity")
      done < <(migrate_scan_binaries udp-custom /usr/local/bin/udp-custom /root/udp/udp-custom)
      ev_service="$(migrate_active_unit udp-custom)"
      ev_config="$(migrate_first_existing /etc/udp-custom/config.json /root/udp/config.json)"
      migrate_any_unit_exists udp-custom && ev_unit_exists=1
      ;;
    badvpn)
      while IFS=$'\t' read -r path identity; do
        ev_binaries+=("$path"); ev_identities+=("$identity")
      done < <(migrate_scan_binaries badvpn /usr/local/libexec/nexora-tunnel-badvpn-udpgw /usr/local/libexec/hextunnel-badvpn-udpgw /usr/bin/badvpn-udpgw)
      ev_service="$(migrate_active_unit badvpn nexora-tunnel-badvpn hextunnel-badvpn)"
      migrate_any_unit_exists badvpn nexora-tunnel-badvpn hextunnel-badvpn && ev_unit_exists=1
      ;;
    ssh)
      if [[ -x "$(migrate_path /usr/sbin/sshd)" ]]; then
        ev_binaries+=("$(migrate_path /usr/sbin/sshd)"); ev_identities+=("")
      elif [[ -x "$(migrate_path /usr/bin/sshd)" ]]; then
        ev_binaries+=("$(migrate_path /usr/bin/sshd)"); ev_identities+=("")
      fi
      ev_service="$(migrate_active_unit sshd)"
      ev_config="$(migrate_first_existing /etc/ssh/sshd_config)"
      migrate_any_unit_exists sshd && ev_unit_exists=1
      ;;
    webmin)
      ev_service="$(migrate_active_unit webmin)"
      ev_config="$(migrate_first_existing /etc/webmin)"
      migrate_any_unit_exists webmin && ev_unit_exists=1
      ;;
  esac

  # Dos versiones distintas del mismo binario: abortar (PLAN.md §5.2).
  for identity in "${ev_identities[@]}"; do
    [[ -n "$identity" ]] || continue
    case " $distinct_identities " in
      *" $identity "*) ;;
      *) distinct_identities+="$identity " ;;
    esac
  done
  if [[ "$(printf '%s' "$distinct_identities" | wc -w)" -gt 1 ]]; then
    entry="$proto: dos versiones distintas del mismo binario:"
    for idx in "${!ev_binaries[@]}"; do
      entry+=" ${ev_binaries[$idx]}=${ev_identities[$idx]:-?};"
    done
    MIGRATE_ABORT_REASONS+=("$entry")
    return 0
  fi
  [[ ${#ev_binaries[@]} -gt 0 ]] && ev_binary="${ev_binaries[0]}"

  # Detección: binario, servicio activo, config, o evidencia propia del
  # protocolo (repo git de SlipStream, dpkg de ssh/webmin).
  ev_detected=0
  [[ -n "$ev_binary" || -n "$ev_service" || -n "$ev_config" ]] && ev_detected=1
  if [[ "$proto" == slipstream ]]; then
    [[ -d "$(migrate_path /opt/slipstream-rust)/.git" ]] && ev_detected=1
  fi
  if [[ "$proto" == ssh || "$proto" == webmin ]]; then
    if declare -F installed_version >/dev/null 2>&1; then
      [[ -n "$(installed_version "$component" 2>/dev/null || true)" ]] && ev_detected=1
    fi
  fi

  # Modos de fallo (PLAN.md §5.2): instalado pero no detectado.
  if [[ -n "$ev_service" && -z "$ev_binary" ]]; then
    case "$proto" in
      slipstream)
        [[ -d "$(migrate_path /opt/slipstream-rust)/.git" ]] || MIGRATE_ABORT_REASONS+=("$proto: servicio $ev_service activo pero no se detectó el repo de build (/opt/slipstream-rust) ni el binario.")
        ;;
      ssh|webmin)
        if declare -F installed_version >/dev/null 2>&1; then
          [[ -n "$(installed_version "$component" 2>/dev/null || true)" ]] || MIGRATE_ABORT_REASONS+=("$proto: servicio $ev_service activo pero no se detectó el paquete ni el binario.")
        fi
        ;;
      *)
        MIGRATE_ABORT_REASONS+=("$proto: servicio $ev_service activo pero no se encontró su binario.")
        ;;
    esac
  fi
  if [[ -n "$ev_config" && -z "$ev_binary" && -z "$ev_service" ]]; then
    case "$proto" in
      slipstream)
        [[ -d "$(migrate_path /opt/slipstream-rust)/.git" ]] || MIGRATE_ABORT_REASONS+=("$proto: hay config/repo en $ev_config pero no se detectó binario ni servicio.")
        ;;
      ssh|webmin)
        if declare -F installed_version >/dev/null 2>&1; then
          [[ -n "$(installed_version "$component" 2>/dev/null || true)" ]] || MIGRATE_ABORT_REASONS+=("$proto: hay config en $ev_config pero no se detectó el paquete ni el servicio.")
        fi
        ;;
      *)
        MIGRATE_ABORT_REASONS+=("$proto: hay config en $ev_config pero no se detectó binario ni servicio.")
        ;;
    esac
  fi
  if ((ev_unit_exists == 1)) && [[ -z "$ev_binary" && -z "$ev_service" && -z "$ev_config" ]]; then
    MIGRATE_ABORT_REASONS+=("$proto: existe una unidad systemd pero no se detectó binario, config ni servicio activo.")
  fi

  # Si este protocolo aportó un motivo de aborto, no se marca como
  # detectado: la migración aborta sin inventar estado para él.
  ((${#MIGRATE_ABORT_REASONS[@]} > abort_before)) && return 0

  ((ev_detected == 0)) && return 0

  # Versión detectada (viva): reutiliza installed_version de lib/versions.sh
  # (flag, SHA del binario, dpkg o registro). Si no se puede determinar, no
  # se inventa estado: abortar.
  if declare -F installed_version >/dev/null 2>&1; then
    ev_version="$(installed_version "$component" 2>/dev/null || true)"
  fi
  if [[ -z "$ev_version" ]]; then
    # Respaldo: la identidad escaneada del binario (o el HEAD del repo).
    if [[ -n "${ev_identities[0]:-}" ]]; then
      ev_version="${ev_identities[0]}"
    elif [[ "$proto" == slipstream ]]; then
      ev_version="$(git -C "$(migrate_path /opt/slipstream-rust)" rev-parse HEAD 2>/dev/null || true)"
    fi
  fi
  if [[ -z "$ev_version" ]]; then
    MIGRATE_ABORT_REASONS+=("$proto: detectado pero no se pudo determinar su versión (binario sin flag ni SHA, repo sin HEAD, paquete sin dpkg).")
    return 0
  fi
  if [[ "$ev_version" =~ ^[0-9a-f]{64}$ ]]; then
    ev_sha="$ev_version"
  elif [[ "$component" == slowdns || "$component" == udp-custom || "$component" == badvpn ]]; then
    if declare -F versions_installed_binary_sha >/dev/null 2>&1; then
      ev_sha="$(versions_installed_binary_sha "$component" 2>/dev/null || true)"
    fi
  fi

  MIGRATE_VERSION["$component"]="$ev_version"
  MIGRATE_SHA["$component"]="$ev_sha"
  [[ -n "$module" ]] && MIGRATE_DETECTED_MODULE["$module"]=1
  # Rutas reales adoptadas (se guardan en el registro del componente).
  local route=""
  [[ -n "$ev_binary" ]] && route+="binary_path=$ev_binary"$'\n'
  [[ -n "$ev_config" ]] && route+="config_path=$ev_config"$'\n'
  [[ -n "$ev_service" ]] && route+="unit=${ev_service}.service"$'\n'
  # Hysteria 2: el helper de autenticación legacy vs moderno.
  if [[ "$proto" == hysteria2 ]]; then
    if [[ -x "$(migrate_path /usr/local/libexec/hysteria2-auth)" ]]; then
      route+="auth_helper=/usr/local/libexec/hysteria2-auth"$'\n'
    elif [[ -x "$(migrate_path /usr/local/libexec/nexora-tunnel-hysteria2-auth)" ]]; then
      route+="auth_helper=/usr/local/libexec/nexora-tunnel-hysteria2-auth"$'\n'
    elif [[ -x "$(migrate_path /usr/local/libexec/hextunnel-hysteria2-auth)" ]]; then
      route+="auth_helper=/usr/local/libexec/hextunnel-hysteria2-auth"$'\n'
    fi
  fi
  MIGRATE_ROUTE["$component"]="$route"
  migrate_report_line "- $proto: detectado (versión ${ev_version}, binario ${ev_binary:-—}, servicio ${ev_service:-—}, config ${ev_config:-—})"
}

# migrate_collect_inventory: inventario completo + servicios legacy-only +
# menú + framework. Devuelve 1 si hay motivos de aborto.
migrate_collect_inventory() {
  local proto unit state menu_version fw_version
  migrate_report_section "Inventario"
  for proto in xray hysteria hysteria2 zivpn slowdns slipstream udp-custom badvpn ssh webmin; do
    migrate_collect_protocol "$proto"
  done
  # Servicios legacy sin módulo moderno: solo se inventarían.
  for unit in "${MIGRATE_LEGACY_ONLY_SERVICES[@]}"; do
    if migrate_service_active "$unit"; then
      state=active
    else
      state=inactive
    fi
    migrate_report_line "- servicio legacy $unit: $state (sin módulo moderno; no se adopta)"
  done
  # Menú legacy (módulo legacy-all).
  local menu_file="${NEXORA_TUNNEL_MENU_FILE:-/usr/local/bin/menu}"
  if [[ -x "$menu_file" ]]; then
    MIGRATE_DETECTED_MODULE[legacy-all]=1
    migrate_report_line "- menu legacy: presente en $menu_file"
    if declare -F installed_version >/dev/null 2>&1; then
      menu_version="$(installed_version menu 2>/dev/null || true)"
      [[ -n "$menu_version" ]] && migrate_report_line "  versión del menú detectada: $menu_version"
    fi
  else
    migrate_report_line "- menu legacy: ausente en $menu_file"
  fi
  # Framework: el actualizador corre desde él; siempre detectado.
  if declare -F installed_version >/dev/null 2>&1; then
    fw_version="$(installed_version framework 2>/dev/null || true)"
    if [[ -n "$fw_version" ]]; then
      MIGRATE_VERSION[framework]="$fw_version"
      MIGRATE_SHA[framework]=""
      migrate_report_line "- framework: $fw_version"
    else
      MIGRATE_ABORT_REASONS+=("framework: no se pudo determinar la versión instalada (/opt/nexora-tunnel/VERSION).")
    fi
  fi
  if ((${#MIGRATE_DETECTED_MODULE[@]} == 0)); then
    MIGRATE_ABORT_REASONS+=("no se detectó ninguna instalación legacy (ningún módulo, servicio ni menú).")
  fi
  ((${#MIGRATE_ABORT_REASONS[@]} > 0)) && return 1
  return 0
}

# --- Backfill SSH ---------------------------------------------------------------

# migrate_ssh_expiry <usuario>: fecha de expiración de chage, o vacío
# ("never" o sin chage cuentan como vacío). Mismo parseo que el menú legacy.
migrate_ssh_expiry() {
  local expiry=""
  command -v chage >/dev/null 2>&1 || return 0
  expiry="$(chage -l "$1" 2>/dev/null | awk -F": " '/Account expires/ {print $2}' || true)"
  [[ "$expiry" == never || "$expiry" == "never" ]] && expiry=""
  printf '%s' "$expiry"
}

# migrate_ssh_limit <usuario>: límite de ssh-limits.tsv o ssh_limits.txt.
migrate_ssh_limit() {
  local limits value=""
  limits="${NEXORA_TUNNEL_LIMITS_DIR:-/etc/nexora-tunnel}/ssh-limits.tsv"
  if [[ -f "$limits" ]]; then
    value="$(awk -F '\t' -v user="$1" '$1 == user {print $2; exit}' "$limits" 2>/dev/null || true)"
  fi
  if [[ -z "$value" ]]; then
    limits="$(migrate_path /etc/nexora-tunnel/deekayvpn/ssh_limits.txt)"
    if [[ -f "$limits" ]]; then
      value="$(awk -v user="$1" '$1 == user {print $2; exit}' "$limits" 2>/dev/null || true)"
    fi
  fi
  if [[ -z "$value" ]]; then
    # Origen legacy (Fase 10): el registro viejo aún no movido.
    limits="$(migrate_path /etc/deekayvpn/ssh_limits.txt)"
    if [[ -f "$limits" ]]; then
      value="$(awk -v user="$1" '$1 == user {print $2; exit}' "$limits" 2>/dev/null || true)"
    fi
  fi
  printf '%s' "$value"
}

# migrate_backfill_ssh: reconstruye el registro SSH desde /etc/passwd.
# En dry-run solo informa. Devuelve 0 siempre (el backfill incompleto por
# falta de /etc/passwd se registra como discrepancia, no aborta).
migrate_backfill_ssh() {
  local registry passwd_file user uid expiry limit now found e
  local -a existing=() to_add=()
  registry="$(migrate_ssh_registry)"
  passwd_file="$(migrate_path /etc/passwd)"
  if [[ ! -f "$passwd_file" ]]; then
    MIGRATE_DISCREPANCIES+=("ssh: no se encontró /etc/passwd; no se pudo hacer el backfill del registro SSH.")
    return 0
  fi
  if [[ -f "$registry" ]]; then
    while IFS= read -r user; do
      [[ -n "$user" ]] || continue
      existing+=("$user")
    done < "$registry"
  fi
  now="$(date -Is)"
  while IFS=: read -r user _ uid _ _ _ _; do
    [[ "$uid" =~ ^[0-9]+$ ]] || continue
    ((uid >= 1000)) || continue
    case "$user" in
      ubuntu|root) continue ;;
    esac
    if [[ -n "${SUDO_USER:-}" && "$user" == "$SUDO_USER" ]]; then
      continue
    fi
    expiry="$(migrate_ssh_expiry "$user")"
    limit="$(migrate_ssh_limit "$user")"
    if [[ -z "$expiry" && -z "$limit" ]]; then
      MIGRATE_SKIPPED_USERS+=("$user")
      continue
    fi
    local found2=0
    for e in "${existing[@]}"; do [[ "$e" == "$user" ]] && found2=1; done
    if ((found2 == 0)); then
      to_add+=("$user")
      MIGRATE_BACKFILLED+=("$user (expiración ${expiry:-—}, límite ${limit:-—}, migrated_at $now)")
    fi
  done < "$passwd_file"
  # Usuarios en el registro que ya no existen en el sistema: discrepancia.
  for e in "${existing[@]}"; do
    found=0
    while IFS=: read -r user _ uid _ _ _ _; do
      [[ "$user" == "$e" ]] && found=1
    done < "$passwd_file"
    ((found == 0)) && MIGRATE_DISCREPANCIES+=("ssh: $e está en el registro pero no existe como usuario del sistema.")
  done

  migrate_report_section "Backfill SSH"
  migrate_report_line "- registro: $registry"
  migrate_report_line "- cuentas ya en el registro: ${#existing[@]}"
  migrate_report_line "- cuentas backfilleadas: ${#to_add[@]}"
  for user in "${MIGRATE_BACKFILLED[@]}"; do
    migrate_report_line "  - $user"
  done
  migrate_report_line "- usuarios UID >= 1000 sin expiración ni límite (no incluidos): ${#MIGRATE_SKIPPED_USERS[@]}"
  for user in "${MIGRATE_SKIPPED_USERS[@]}"; do
    migrate_report_line "  - $user"
  done

  if ((${#to_add[@]} == 0)); then
    return 0
  fi
  if [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]]; then
    migrate_dry "añadir ${#to_add[@]} usuario(s) a $registry"
    return 0
  fi
  local dir tmp
  dir="$(dirname "$registry")"
  install -d -m 700 "$dir" || return 1
  tmp="$(mktemp "$dir/.nexora-tunnel-ssh-registry.XXXXXX")" || return 1
  if [[ -f "$registry" ]]; then
    cat "$registry" > "$tmp"
  fi
  printf '%s\n' "${to_add[@]}" >> "$tmp"
  chmod 600 "$tmp"
  mv -f "$tmp" "$registry"
  # migrated_at por cuenta: el registro es una línea por usuario y el
  # monitor lee cada línea como usuario, así que no admite el marcador
  # dentro; queda en el archivo acompañante y en el informe.
  local migrated_file="${registry}.migrated_at"
  tmp="$(mktemp "$dir/.nexora-tunnel-ssh-migrated.XXXXXX")" || return 1
  if [[ -f "$migrated_file" ]]; then
    cat "$migrated_file" > "$tmp"
  fi
  for user in "${to_add[@]}"; do
    printf '%s migrated_at=%s\n' "$user" "$now" >> "$tmp"
  done
  chmod 600 "$tmp"
  mv -f "$tmp" "$migrated_file"
  return 0
}

# --- Discrepancias de cuentas (solo se registran) -----------------------------

# migrate_check_xray_accounts: clientes en config.json vs .txt (vless,
# vmess, trojan). Solo registra discrepancias; no añade ni borra nada.
migrate_check_xray_accounts() {
  local config config_users txt_users txt
  local -a missing_in_txt=() missing_in_config=()
  config="$(migrate_path /etc/xray/config.json)"
  [[ -f "$config" ]] || return 0
  if ! command -v jq >/dev/null 2>&1; then
    MIGRATE_DISCREPANCIES+=("xray: no se pudo comparar config con .txt (falta jq).")
    return 0
  fi
  config_users="$(jq -r '.inbounds[]?.settings.clients[]? | .email // empty' "$config" 2>/dev/null | sort -u || true)"
  txt_users="$({
    for f in vless vmess trojan; do
      txt="$(migrate_path "/etc/xray/$f.txt")"
      [[ -f "$txt" ]] && awk '{print $1}' "$txt" 2>/dev/null
    done
  } | sort -u || true)"
  local u found=0
  while IFS= read -r u; do
    [[ -n "$u" ]] || continue
    found=0
    while IFS= read -r t; do [[ "$t" == "$u" ]] && found=1; done <<< "$txt_users"
    ((found == 0)) && missing_in_txt+=("$u")
  done <<< "$config_users"
  while IFS= read -r u; do
    [[ -n "$u" ]] || continue
    found=0
    while IFS= read -r t; do [[ "$t" == "$u" ]] && found=1; done <<< "$config_users"
    ((found == 0)) && missing_in_config+=("$u")
  done <<< "$txt_users"
  ((${#missing_in_txt[@]} > 0)) && MIGRATE_DISCREPANCIES+=("xray: en config.json pero no en .txt: $(join_by ', ' "${missing_in_txt[@]}")")
  ((${#missing_in_config[@]} > 0)) && MIGRATE_DISCREPANCIES+=("xray: en .txt pero no en config.json: $(join_by ', ' "${missing_in_config[@]}")")
  return 0
}

# migrate_check_user_lists: cuentas por users.txt (hysteria1, hysteria2,
# zivpn). No hay segunda fuente con la que compararlas: solo se cuentan.
migrate_check_user_lists() {
  local file count
  for file in /etc/hysteria1/users.txt /etc/hysteria2/users.txt /etc/zivpn/users.txt; do
    local path
    path="$(migrate_path "$file")"
    [[ -f "$path" ]] || continue
    count="$(grep -c -v '^[[:space:]]*$' "$path" 2>/dev/null || true)"
    migrate_report_line "- cuentas en $file: ${count:-0} (sin segunda fuente con la que comparar; solo se registra)"
  done
}

# --- Escritura del estado moderno (solo registros) -----------------------------

migrate_module_state_dir() {
  printf '%s' "${NEXORA_TUNNEL_MODULE_STATE_DIR:-${NEXORA_TUNNEL_STATE:-/var/lib/nexora-tunnel}/modules}"
}

# migrate_write_marker <módulo> <versión>: marcador con origin=legacy-adopt.
# Si el marcador ya existe y lleva líneas adopted_at/adopted_by (una
# adopción anterior), se conservan: re-ejecutar la migración no debe
# mover la fecha de la primera adopción.
migrate_write_marker() {
  local module="$1" version="$2" dir marker tmp adopted_lines=""
  dir="$(migrate_module_state_dir)"
  marker="$dir/$module"
  if [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]]; then
    migrate_dry "escribir marcador $marker (version=$version, origin=legacy-adopt)"
    return 0
  fi
  install -d -m 700 "$dir" || return 1
  if [[ -f "$marker" ]]; then
    adopted_lines="$(grep -E '^adopted_(at|by)=' "$marker" 2>/dev/null || true)"
  fi
  tmp="$(mktemp "$dir/.${module}.tmp.XXXXXX")" || return 1
  {
    printf 'installed_at=%s\n' "$(date -Is)"
    printf 'version=%s\n' "$version"
    printf 'origin=legacy-adopt\n'
    [[ -n "$adopted_lines" ]] && printf '%s\n' "$adopted_lines"
  } > "$tmp"
  chmod 600 "$tmp"
  mv -f "$tmp" "$marker"
}

# migrate_registry_append <componente> <clave> <valor>: añade una línea al
# registro del componente (tras record_installed_version).
migrate_registry_append() {
  local component="$1" key="$2" value="$3" file
  if [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]]; then
    migrate_dry "registro $component: $key=$value"
    return 0
  fi
  file="$(versions_dir)/$component"
  [[ -f "$file" ]] || return 1
  printf '%s=%s\n' "$key" "$value" >> "$file"
}

# migrate_write_component_state <componente>: registro de versión con
# adopted_from=legacy + rutas adoptadas.
migrate_write_component_state() {
  local component="$1" version sha route line
  version="${MIGRATE_VERSION[$component]:-}"
  sha="${MIGRATE_SHA[$component]:-}"
  [[ -n "$version" ]] || return 1
  if [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]]; then
    migrate_dry "registrar $component=$version (sha=${sha:-—}, adopted_from=legacy)"
    return 0
  fi
  record_installed_version "$component" "$version" "$sha" "legacy-adopt" || return 1
  migrate_registry_append "$component" "adopted_from" "legacy" || return 1
  route="${MIGRATE_ROUTE[$component]:-}"
  if [[ -n "$route" ]]; then
    while IFS= read -r line; do
      [[ -n "$line" ]] || continue
      migrate_registry_append "$component" "${line%%=*}" "${line#*=}" || return 1
    done <<< "$route"
  fi
  return 0
}

# migrate_write_state: marcadores + registros de todo lo detectado.
migrate_write_state() {
  local module component version menu_version menu_note fw
  migrate_report_section "Estado adoptado"
  for module in "${MIGRATE_MODULE_ORDER[@]}"; do
    [[ -n "${MIGRATE_DETECTED_MODULE[$module]:-}" ]] || continue
    component="$(versions_component_for_module "$module" 2>/dev/null || printf '%s' "$module")"
    version="${MIGRATE_VERSION[$component]:-}"
    migrate_write_marker "$module" "$version" || return 1
    migrate_write_component_state "$component" || return 1
    migrate_report_line "- módulo $module (componente $component): versión $version"
  done
  # BadVPN: componente sin módulo (viaja con udp-custom).
  if [[ -n "${MIGRATE_VERSION[badvpn]:-}" ]]; then
    migrate_write_component_state badvpn || return 1
    migrate_report_line "- componente badvpn (sin módulo): versión ${MIGRATE_VERSION[badvpn]}"
  fi
  # Framework: registro, sin marcador de módulo.
  if [[ -n "${MIGRATE_VERSION[framework]:-}" ]]; then
    migrate_write_component_state framework || return 1
    migrate_report_line "- componente framework: versión ${MIGRATE_VERSION[framework]}"
  fi
  # legacy-all: marcador + adopción (adopted_at + adopted_by).
  if [[ -n "${MIGRATE_DETECTED_MODULE[legacy-all]:-}" ]]; then
    fw="${MIGRATE_VERSION[framework]:-${NEXORA_TUNNEL_VERSION:-development}}"
    migrate_write_marker legacy-all "$fw" || return 1
    if declare -F legacy_all_adopt >/dev/null 2>&1; then
      legacy_all_adopt || return 1
    fi
    migrate_report_line "- módulo legacy-all: adoptado (adopted_by=${NEXORA_TUNNEL_VERSION:-development})"
  fi
  # Menú: si lleva marcador de versión, se registra; si no, la versión es
  # desconocida hasta que el legacy lo regenere (informe + nota en disco).
  if declare -F installed_version >/dev/null 2>&1; then
    menu_version="$(installed_version menu 2>/dev/null || true)"
  fi
  if [[ -n "${menu_version:-}" ]]; then
    MIGRATE_VERSION[menu]="$menu_version"
    migrate_write_component_state menu || return 1
    migrate_report_line "- menú: versión $menu_version (marcador en el menú generado)"
  else
    menu_note="${NEXORA_TUNNEL_ETC:-/etc/nexora-tunnel}/menu-version"
    migrate_report_line "- menú: versión desconocida (el menú instalado no lleva marcador; se conocerá cuando el instalador legacy lo regenere)"
    if [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]]; then
      migrate_dry "escribir $menu_note (versión desconocida)"
    else
      install -d -m 700 "$(dirname "$menu_note")" || return 1
      {
        printf 'menu-version: unknown\n'
        printf 'migrated_at=%s\n' "$(date -Is)"
        printf 'note=el menú instalado no lleva el marcador # nexora-tunnel-version; su versión se conocerá cuando el instalador legacy lo regenere.\n'
      } > "$menu_note"
      chmod 600 "$menu_note"
    fi
  fi
  return 0
}

# --- Verificación (sin reiniciar nada) -------------------------------------------

# migrate_run_verification <dir informe>: doctor + status + update check.
# Captura la salida en el informe; si algo falla, avisa (no hace fallar la
# migración: doctor refleja el estado previo del sistema).
migrate_run_verification() {
  local nexora_tunnel_cmd check_cmd output rc
  nexora_tunnel_cmd="${NEXORA_TUNNEL_MIGRATE_NEXORA_TUNNEL_CMD:-${NEXORA_TUNNEL_ROOT:-/opt/nexora-tunnel}/bin/nexora-tunnel}"
  check_cmd="${NEXORA_TUNNEL_MIGRATE_CHECK_CMD:-${NEXORA_TUNNEL_ROOT:-/opt/nexora-tunnel}/bin/nexora-tunnel-update}"
  migrate_report_section "Verificación (sin reiniciar nada)"

  if [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]]; then
    migrate_report_line "- (dry-run) se ejecutaría: $nexora_tunnel_cmd doctor"
    migrate_report_line "- (dry-run) se ejecutaría: $nexora_tunnel_cmd status"
    migrate_report_line "- (dry-run) se ejecutaría: $check_cmd check"
    migrate_dry "$nexora_tunnel_cmd doctor; $nexora_tunnel_cmd status; $check_cmd check"
    return 0
  fi

  output=""
  if output="$("$nexora_tunnel_cmd" doctor 2>&1)"; then
    rc=0
  else
    rc=$?
  fi
  migrate_report_line "- doctor (salida $rc):"
  while IFS= read -r line; do migrate_report_line "  $line"; done <<< "$output"
  ((rc != 0)) && migrate_warn "doctor devolvió $rc tras la migración; revisa el informe."

  output=""
  if output="$("$nexora_tunnel_cmd" status 2>&1)"; then
    rc=0
  else
    rc=$?
  fi
  migrate_report_line "- status (salida $rc):"
  while IFS= read -r line; do migrate_report_line "  $line"; done <<< "$output"
  ((rc != 0)) && migrate_warn "status devolvió $rc tras la migración (puede ser normal si aún no hay corridas de actualización)."

  output=""
  if output="$("$check_cmd" check 2>&1)"; then
    rc=0
  else
    rc=$?
  fi
  migrate_report_line "- update check (salida $rc):"
  while IFS= read -r line; do migrate_report_line "  $line"; done <<< "$output"
  if ((rc != 0)); then
    migrate_warn "update check no se pudo correr (red o manifiesto); reintenta con: sudo nexora-tunnel update check"
    migrate_report_line "  (reintenta con: sudo nexora-tunnel update check)"
  fi
  return 0
}

# --- Migración de identificadores del framework anterior (Fase 10) --------
#
# El framework anterior usaba los nombres `hextunnel` / `HEXTUNNEL_*` y el
# registro SSH vivía en /etc/deekayvpn. ESTE ARCHIVO es el único lugar del
# código que conoce esas rutas viejas, y solo como ORIGEN de la migración
# (DESIGN.md §2): en la release siguiente a la migración este conocimiento
# se elimina. Nada fuera de aquí (ni los tests, salvo los fixtures de
# caja legacy de tests/unit/test-migrate.sh) menciona las rutas viejas.
#
# Qué mueve (DESIGN.md §4.1), en orden dentro de migrate_run (después del
# respaldo y de los dos inventarios, antes del backfill):
#   - /etc/hextunnel -> /etc/nexora-tunnel (fusión: la instalación nueva ya
#     crea el directorio con nexora-tunnel.env y secrets.env de ejemplo;
#     solo se sobrescriben si siguen idénticos al ejemplo; si el operador
#     ya configuró el nuevo, se aborta),
#   - /var/lib/hextunnel, /var/log/hextunnel, /var/backups/hextunnel ->
#     sus homólogos nuevos (fusión por entrada),
#   - /etc/deekayvpn -> /etc/nexora-tunnel/deekayvpn/ (subdirectorio),
#   - /etc/deekaystartup -> /etc/nexora-tunnel-startup (y su unidad
#     deekaystartup.service se reescribe como nexora-tunnel-startup.service
#     con las rutas nuevas + enable),
#   - secrets.env: claves HEXTUNNEL_* -> NEXORA_TUNNEL_* con los VALORES
#     intactos (conteo antes/después verificado, valores comparados),
#   - unidades hextunnel-* : stop + disable + rm + daemon-reload (las
#     nuevas las instala la convergencia por componente; ver la nota de
#     abajo),
#   - binarios viejos /usr/local/bin/hextunnel* (+ sing-box-hextunnel),
#     helpers /usr/local/libexec/hextunnel* y /etc/default/hextunnel-*:
#     se eliminan (los nuevos los instala la convergencia por componente),
#   - hook viejo hex-tunnel.sh: se elimina; la referencia en
#     /etc/cron.d/certbot-renew se actualiza al nombre nuevo,
#   - usuarios de sistema hextunnel-hysteria/hysteria2/udp -> sus
#     homólogos nuevos (useradd + chown de sus rutas + userdel viejo).
#
# NOTA (alcance honesto): migrate NO genera las unidades nuevas ni
# reinstala los módulos: la instalación del framework nuevo solo crea la
# unidad de health, y las unidades de cada componente las instala su
# módulo al converger. Entre migrate y esa convergencia los servicios
# quedan parados: el runbook debe ejecutar `nexora-tunnel update apply`
# (o la instalación de los módulos) inmediatamente después de migrate y
# antes de verificar clientes. Lo mismo vale para las tablas nft viejas
# (inet hextunnel / hextunnel_nat): nft no tiene renombrado de tabla; las
# recrea el módulo de firewall/nat en la convergencia, y aquí solo se
# dejan apuntadas en el informe. /opt/hextunnel NO se borra aquí: se
# borra en la limpieza posterior a la verificación (DESIGN.md §4.2 paso 5).
#
# Fail-closed: el inventario (migrate_legacy_paths_inventory) es solo
# lectura y cualquier cosa que no reconoce (entrada desconocida en los
# directorios viejos, clave no HEXTUNNEL_* en secrets.env, unidad o
# binario viejo desconocido, destino ya ocupado por algo que no es el
# ejemplo, usuario nuevo ya existente) añade un motivo a
# MIGRATE_ABORT_REASONS y migrate_run aborta SIN escribir nada. En
# dry-run solo se imprime el plan (migrate_dry + informe).

# Rutas del framework anterior (origen; se eliminan tras la migración).
MIGRATE_LEGACY_ETC=/etc/hextunnel
MIGRATE_LEGACY_STATE=/var/lib/hextunnel
MIGRATE_LEGACY_LOG_DIR=/var/log/hextunnel
MIGRATE_LEGACY_BACKUP_DIR=/var/backups/hextunnel
MIGRATE_LEGACY_REGISTRY_DIR=/etc/deekayvpn
MIGRATE_LEGACY_STARTUP_FILE=/etc/deekaystartup
MIGRATE_LEGACY_HOOK_FILE=/etc/letsencrypt/renewal-hooks/deploy/hex-tunnel.sh
MIGRATE_LEGACY_CRON_FILE=/etc/cron.d/certbot-renew

# Unidades del framework anterior (17; INVENTORY-BY-CLASS.md §5).
MIGRATE_LEGACY_UNITS=(hextunnel-badvpn.service hextunnel-haproxy.service hextunnel-health.service hextunnel-health.timer hextunnel-hysteria.service hextunnel-hysteria-nat.service hextunnel-hysteria2-limit.service hextunnel-hysteria2-limit.timer hextunnel-license-renew.service hextunnel-license-renew.timer hextunnel-ssh-limit.service hextunnel-ssh-limit.timer hextunnel-sslh.service hextunnel-xray-grpc.service hextunnel-xray-limit.service hextunnel-xray-limit.timer hextunnel-zivpn-nat.service)

# Binarios del framework anterior en /usr/local/bin (21 del CLI + el
# binario de componente sing-box-hextunnel).
MIGRATE_LEGACY_BINARIES=(hextunnel hextunnel-account hextunnel-arm64-menu hextunnel-backup hextunnel-beta-install hextunnel-bot-install hextunnel-cloudflare-warp hextunnel-doctor hextunnel-finalize-install hextunnel-health hextunnel-install-license-runtime hextunnel-install-locked-component hextunnel-legacy-preflight hextunnel-license hextunnel-nat hextunnel-package-manager hextunnel-private-install hextunnel-private-upgrade hextunnel-recover-legacy-partial hextunnel-slipstream-compat hextunnel-update sing-box-hextunnel)

# Helpers del framework anterior en /usr/local/libexec.
MIGRATE_LEGACY_LIBEXEC=(hextunnel-badvpn-udpgw hextunnel-hysteria2-auth hextunnel)

# Defaults del framework anterior en /etc/default.
MIGRATE_LEGACY_DEFAULTS=(hextunnel-slowdns)

# Usuarios de sistema del framework anterior.
MIGRATE_LEGACY_USERS=(hextunnel-hysteria hextunnel-hysteria2 hextunnel-udp)

# Entradas conocidas en los directorios viejos (todo lo demás aborta).
MIGRATE_LEGACY_ETC_ENTRIES=(hextunnel.env secrets.env license.key license-state.env menu-version update-public.pem release.env versions)
MIGRATE_LEGACY_STATE_ENTRIES=(modules migrations system-users transactions update-runs runs components.tsv rollback.log ipv6-state.env last-successful nat ssh-socket.state)
MIGRATE_LEGACY_REGISTRY_ENTRIES=(ssh_accounts.txt ssh_accounts.txt.migrated_at domain.txt slipstream_domain.txt ssh_limits.txt slowdns_ns.txt ipv6-state.env health service_checker.sh)

MIGRATE_LEGACY_ACTIONS=()
MIGRATE_LEGACY_SECRETS_KEYS=0
MIGRATE_LEGACY_WARNINGS=()

# migrate_legacy_in <lista...>: 0 si el elemento está en la lista.
migrate_legacy_in() {
  local needle="$1" item
  shift
  for item in "$@"; do [[ "$item" == "$needle" ]] && return 0; done
  return 1
}

# migrate_legacy_new_unit <unidad vieja>: nombre de la unidad nueva.
migrate_legacy_new_unit() {
  printf '%s' "${1/hextunnel-/nexora-tunnel-}"
}

# migrate_legacy_new_user <usuario viejo>: nombre del usuario nuevo.
migrate_legacy_new_user() {
  printf '%s' "${1/hextunnel-/nexora-tunnel-}"
}

# migrate_legacy_user_paths <usuario viejo>: rutas cuyo grupo se transfiere
# al usuario nuevo (las mismas que chown root:<usuario> en los módulos).
migrate_legacy_user_paths() {
  case "$1" in
    hextunnel-hysteria) printf '%s\n' /etc/hysteria1 ;;
    hextunnel-hysteria2) printf '%s\n' /etc/hysteria2 /usr/local/libexec/nexora-tunnel-hysteria2-auth ;;
    hextunnel-udp) printf '%s\n' /etc/udp-custom ;;
  esac
}

# migrate_legacy_unit_file <unidad>: ruta del archivo de unidad bajo la
# raíz inventariada, o vacío.
migrate_legacy_unit_file() {
  local unit="$1" dir
  for dir in /etc/systemd/system /usr/lib/systemd/system; do
    if [[ -e "$(migrate_path "$dir/$unit")" ]]; then
      printf '%s' "$(migrate_path "$dir/$unit")"
      return 0
    fi
  done
  return 0
}

# migrate_legacy_example_file <nuevo>: ruta del ejemplo del repo para un
# archivo nuevo (nexora-tunnel.env / secrets.env), o vacío.
migrate_legacy_example_file() {
  case "$1" in
    /etc/nexora-tunnel/nexora-tunnel.env) printf '%s' "${NEXORA_TUNNEL_ROOT:-/opt/nexora-tunnel}/config/nexora-tunnel.env.example" ;;
    /etc/nexora-tunnel/secrets.env) printf '%s' "${NEXORA_TUNNEL_ROOT:-/opt/nexora-tunnel}/config/secrets.env.example" ;;
  esac
}

# migrate_legacy_check_unknown <dir> <conocidas...>: cada entrada del
# directorio viejo que no esté en la lista conocida es un motivo de aborto.
migrate_legacy_check_unknown() {
  local dir="$1" real entry base
  shift
  real="$(migrate_path "$dir")"
  [[ -d "$real" ]] || return 0
  shopt -s nullglob dotglob
  for entry in "$real"/*; do
    base="$(basename -- "$entry")"
    migrate_legacy_in "$base" "$@" || MIGRATE_ABORT_REASONS+=("ruta anterior $dir: entrada no reconocida: $base (no se migra nada hasta clasificarla).")
  done
  shopt -u nullglob dotglob
}

# migrate_legacy_check_secrets: valida el secrets.env viejo (todas las
# claves deben ser HEXTUNNEL_*) y cuenta sus claves. El destino nuevo, si
# existe, debe ser idéntico al ejemplo (si no, aborta: sobrescribirlo
# perdería valores del operador).
migrate_legacy_check_secrets() {
  local old new example line key count=0
  old="$(migrate_path "$MIGRATE_LEGACY_ETC/secrets.env")"
  new="$(migrate_path /etc/nexora-tunnel/secrets.env)"
  [[ -f "$old" ]] || return 0
  while IFS= read -r line || [[ -n "$line" ]]; do
    case "$line" in
      ''|'#'*) continue ;;
      HEXTUNNEL_[A-Z0-9_]*=*) count=$((count + 1)) ;;
      *) MIGRATE_ABORT_REASONS+=("secrets anterior: clave no reconocida (no es HEXTUNNEL_*): ${line%%=*}.") ;;
    esac
  done < "$old"
  MIGRATE_LEGACY_SECRETS_KEYS="$count"
  if [[ -f "$new" ]]; then
    example="$(migrate_legacy_example_file /etc/nexora-tunnel/secrets.env)"
    if [[ -n "$example" && -f "$example" ]] && cmp -s "$new" "$example"; then
      MIGRATE_LEGACY_ACTIONS+=("- secrets.env: el destino nuevo es el ejemplo sin configurar; se sustituye por el anterior renombrado ($count clave(s))")
    else
      MIGRATE_ABORT_REASONS+=("secrets nuevo (/etc/nexora-tunnel/secrets.env) ya existe y no es el ejemplo sin configurar; no se sobrescribe.")
    fi
  else
    MIGRATE_LEGACY_ACTIONS+=("- secrets.env: se mueve y se renombran sus $count clave(s) HEXTUNNEL_* -> NEXORA_TUNNEL_* (valores intactos)")
  fi
}

# migrate_legacy_check_env: lo mismo para hextunnel.env -> nexora-tunnel.env.
migrate_legacy_check_env() {
  local old new example
  old="$(migrate_path "$MIGRATE_LEGACY_ETC/hextunnel.env")"
  new="$(migrate_path /etc/nexora-tunnel/nexora-tunnel.env)"
  [[ -f "$old" ]] || return 0
  if [[ -f "$new" ]]; then
    example="$(migrate_legacy_example_file /etc/nexora-tunnel/nexora-tunnel.env)"
    if [[ -n "$example" && -f "$example" ]] && cmp -s "$new" "$example"; then
      MIGRATE_LEGACY_ACTIONS+=("- hextunnel.env: el destino nuevo es el ejemplo sin configurar; se sustituye por el anterior")
    else
      MIGRATE_ABORT_REASONS+=("env nuevo (/etc/nexora-tunnel/nexora-tunnel.env) ya existe y no es el ejemplo sin configurar; no se sobrescribe.")
    fi
  else
    MIGRATE_LEGACY_ACTIONS+=("- hextunnel.env -> /etc/nexora-tunnel/nexora-tunnel.env")
  fi
}

# migrate_legacy_check_file_entries <dir viejo> <dir nuevo>: plan de fusión
# por entrada (el destino no debe existir para ninguna entrada; si no
# existe el directorio nuevo, se mueve entero).
migrate_legacy_check_file_entries() {
  local old_dir="$1" new_dir="$2" real entry base
  real="$(migrate_path "$old_dir")"
  [[ -d "$real" ]] || return 0
  if [[ ! -d "$(migrate_path "$new_dir")" ]]; then
    MIGRATE_LEGACY_ACTIONS+=("- $old_dir -> $new_dir (directorio completo)")
    return 0
  fi
  shopt -s nullglob dotglob
  for entry in "$real"/*; do
    base="$(basename -- "$entry")"
    if [[ -e "$(migrate_path "$new_dir/$base")" ]]; then
      MIGRATE_ABORT_REASONS+=("destino nuevo ya ocupado: $new_dir/$base (colisión con $old_dir/$base).")
    else
      MIGRATE_LEGACY_ACTIONS+=("- $old_dir/$base -> $new_dir/$base")
    fi
  done
  shopt -u nullglob dotglob
}

# migrate_legacy_paths_inventory: inventario (solo lectura) del estado del
# framework anterior. Rellena MIGRATE_LEGACY_ACTIONS (plan) y, si algo no
# se reconoce, MIGRATE_ABORT_REASONS. No escribe nada.
migrate_legacy_paths_inventory() {
  local unit new_unit entry base real found
  MIGRATE_LEGACY_ACTIONS=()
  MIGRATE_LEGACY_SECRETS_KEYS=0
  MIGRATE_LEGACY_WARNINGS=()
  migrate_report_section "Migración de identificadores (Fase 10)"

  # Directorios viejos: tipo + entradas conocidas.
  for dir in "$MIGRATE_LEGACY_ETC" "$MIGRATE_LEGACY_STATE" "$MIGRATE_LEGACY_LOG_DIR" "$MIGRATE_LEGACY_BACKUP_DIR"; do
    real="$(migrate_path "$dir")"
    if [[ -e "$real" && ! -d "$real" ]]; then
      MIGRATE_ABORT_REASONS+=("ruta anterior $dir: existe pero no es un directorio.")
    fi
  done
  migrate_legacy_check_unknown "$MIGRATE_LEGACY_ETC" "${MIGRATE_LEGACY_ETC_ENTRIES[@]}"
  migrate_legacy_check_unknown "$MIGRATE_LEGACY_STATE" "${MIGRATE_LEGACY_STATE_ENTRIES[@]}"
  migrate_legacy_check_unknown "$MIGRATE_LEGACY_REGISTRY_DIR" "${MIGRATE_LEGACY_REGISTRY_ENTRIES[@]}"
  # Logs y respaldos: solo archivos regulares (nombres libres).
  for dir in "$MIGRATE_LEGACY_LOG_DIR" "$MIGRATE_LEGACY_BACKUP_DIR"; do
    real="$(migrate_path "$dir")"
    [[ -d "$real" ]] || continue
    shopt -s nullglob dotglob
    for entry in "$real"/*; do
      [[ -f "$entry" ]] || MIGRATE_ABORT_REASONS+=("ruta anterior $dir: entrada no reconocida (no es un archivo regular): $(basename -- "$entry").")
    done
    shopt -u nullglob dotglob
  done
  # Archivo de arranque viejo.
  real="$(migrate_path "$MIGRATE_LEGACY_STARTUP_FILE")"
  if [[ -e "$real" && ! -f "$real" ]]; then
    MIGRATE_ABORT_REASONS+=("ruta anterior $MIGRATE_LEGACY_STARTUP_FILE: existe pero no es un archivo regular.")
  fi

  # Plan de fusión de directorios.
  migrate_legacy_check_env
  migrate_legacy_check_secrets
  migrate_legacy_check_file_entries "$MIGRATE_LEGACY_STATE" /var/lib/nexora-tunnel
  migrate_legacy_check_file_entries "$MIGRATE_LEGACY_LOG_DIR" /var/log/nexora-tunnel
  migrate_legacy_check_file_entries "$MIGRATE_LEGACY_BACKUP_DIR" /var/backups/nexora-tunnel
  if [[ -d "$(migrate_path "$MIGRATE_LEGACY_REGISTRY_DIR")" ]]; then
    if [[ -e "$(migrate_path /etc/nexora-tunnel/deekayvpn)" ]]; then
      MIGRATE_ABORT_REASONS+=("destino nuevo ya ocupado: /etc/nexora-tunnel/deekayvpn (colisión con $MIGRATE_LEGACY_REGISTRY_DIR).")
    else
      MIGRATE_LEGACY_ACTIONS+=("- $MIGRATE_LEGACY_REGISTRY_DIR -> /etc/nexora-tunnel/deekayvpn/ (subdirectorio, mismos archivos)")
    fi
  fi
  if [[ -f "$(migrate_path "$MIGRATE_LEGACY_STARTUP_FILE")" ]]; then
    if [[ -e "$(migrate_path /etc/nexora-tunnel-startup)" ]]; then
      MIGRATE_ABORT_REASONS+=("destino nuevo ya ocupado: /etc/nexora-tunnel-startup (colisión con $MIGRATE_LEGACY_STARTUP_FILE).")
    else
      MIGRATE_LEGACY_ACTIONS+=("- $MIGRATE_LEGACY_STARTUP_FILE -> /etc/nexora-tunnel-startup")
    fi
  fi
  # Resto de /etc/hextunnel (licencia, menu-version, update-public.pem,
  # versions/): se mueven con sus nombres; el destino no debe existir.
  # release.env viejo NO se mueve: describe la versión vieja y la
  # instalación nueva ya escribió el suyo (se elimina en el move).
  if [[ -d "$(migrate_path "$MIGRATE_LEGACY_ETC")" ]]; then
    for base in license.key license-state.env menu-version update-public.pem versions; do
      if [[ -e "$(migrate_path "$MIGRATE_LEGACY_ETC/$base")" ]]; then
        if [[ -e "$(migrate_path "/etc/nexora-tunnel/$base")" ]]; then
          MIGRATE_ABORT_REASONS+=("destino nuevo ya ocupado: /etc/nexora-tunnel/$base (colisión con $MIGRATE_LEGACY_ETC/$base).")
        else
          MIGRATE_LEGACY_ACTIONS+=("- $MIGRATE_LEGACY_ETC/$base -> /etc/nexora-tunnel/$base")
        fi
      fi
    done
    if [[ -e "$(migrate_path "$MIGRATE_LEGACY_ETC/release.env")" ]]; then
      MIGRATE_LEGACY_ACTIONS+=("- $MIGRATE_LEGACY_ETC/release.env: se elimina (obsoleto; la instalación nueva ya escribió el suyo)")
    fi
  fi

  # Unidades viejas: archivos en disco con nombre no reconocido abortan.
  for dir in /etc/systemd/system /usr/lib/systemd/system; do
    real="$(migrate_path "$dir")"
    [[ -d "$real" ]] || continue
    shopt -s nullglob
    for entry in "$real"/hextunnel-*; do
      base="$(basename -- "$entry")"
      migrate_legacy_in "$base" "${MIGRATE_LEGACY_UNITS[@]}" || MIGRATE_ABORT_REASONS+=("unidad anterior no reconocida: $dir/$base.")
    done
    shopt -u nullglob
  done
  for unit in "${MIGRATE_LEGACY_UNITS[@]}"; do
    found=0
    [[ -n "$(migrate_legacy_unit_file "$unit")" ]] && found=1
    migrate_unit_exists "$unit" && found=1
    ((found == 0)) && continue
    new_unit="$(migrate_legacy_new_unit "$unit")"
    MIGRATE_LEGACY_ACTIONS+=("- unidad $unit: stop + disable + eliminar (la nueva $new_unit la instala la convergencia por componente)")
    if [[ -z "$(migrate_legacy_unit_file "$new_unit")" ]]; then
      MIGRATE_LEGACY_WARNINGS+=("la unidad nueva $new_unit aún no existe en disco; la instalará la convergencia por componente tras migrate.")
    fi
  done

  # Binarios, helpers y defaults viejos: nombre no reconocido aborta.
  real="$(migrate_path /usr/local/bin)"
  if [[ -d "$real" ]]; then
    shopt -s nullglob
    for entry in "$real"/hextunnel* "$real"/sing-box-hextunnel; do
      [[ -e "$entry" ]] || continue
      base="$(basename -- "$entry")"
      if migrate_legacy_in "$base" "${MIGRATE_LEGACY_BINARIES[@]}"; then
        MIGRATE_LEGACY_ACTIONS+=("- binario viejo /usr/local/bin/$base: eliminar")
      else
        MIGRATE_ABORT_REASONS+=("binario anterior no reconocido: /usr/local/bin/$base.")
      fi
    done
    shopt -u nullglob
  fi
  real="$(migrate_path /usr/local/libexec)"
  if [[ -d "$real" ]]; then
    shopt -s nullglob
    for entry in "$real"/hextunnel*; do
      [[ -e "$entry" ]] || continue
      base="$(basename -- "$entry")"
      if migrate_legacy_in "$base" "${MIGRATE_LEGACY_LIBEXEC[@]}"; then
        MIGRATE_LEGACY_ACTIONS+=("- helper viejo /usr/local/libexec/$base: eliminar")
      else
        MIGRATE_ABORT_REASONS+=("helper anterior no reconocido: /usr/local/libexec/$base.")
      fi
    done
    shopt -u nullglob
  fi
  real="$(migrate_path /etc/default)"
  if [[ -d "$real" ]]; then
    shopt -s nullglob
    for entry in "$real"/hextunnel-*; do
      [[ -e "$entry" ]] || continue
      base="$(basename -- "$entry")"
      if migrate_legacy_in "$base" "${MIGRATE_LEGACY_DEFAULTS[@]}"; then
        MIGRATE_LEGACY_ACTIONS+=("- default viejo /etc/default/$base: eliminar")
      else
        MIGRATE_ABORT_REASONS+=("default anterior no reconocido: /etc/default/$base.")
      fi
    done
    shopt -u nullglob
  fi

  # Hook certbot viejo + cron.
  if [[ -e "$(migrate_path "$MIGRATE_LEGACY_HOOK_FILE")" ]]; then
    MIGRATE_LEGACY_ACTIONS+=("- hook viejo $MIGRATE_LEGACY_HOOK_FILE: eliminar (el nuevo lo escribe el instalador/menú)")
  fi
  if [[ -f "$(migrate_path "$MIGRATE_LEGACY_CRON_FILE")" ]] && grep -q 'hex-tunnel\.sh' "$(migrate_path "$MIGRATE_LEGACY_CRON_FILE")" 2>/dev/null; then
    MIGRATE_LEGACY_ACTIONS+=("- $MIGRATE_LEGACY_CRON_FILE: actualizar la referencia hex-tunnel.sh -> nexora-tunnel.sh")
  fi

  # Unidad de arranque legacy: se reescribe con las rutas nuevas.
  if [[ -e "$(migrate_path /etc/systemd/system/deekaystartup.service)" ]]; then
    if [[ -e "$(migrate_path /etc/systemd/system/nexora-tunnel-startup.service)" ]]; then
      MIGRATE_ABORT_REASONS+=("destino nuevo ya ocupado: /etc/systemd/system/nexora-tunnel-startup.service (colisión con deekaystartup.service).")
    else
      MIGRATE_LEGACY_ACTIONS+=("- unidad deekaystartup.service: reescribir como nexora-tunnel-startup.service (rutas nuevas) + enable")
    fi
  fi

  # Usuarios de sistema viejos.
  for user in "${MIGRATE_LEGACY_USERS[@]}"; do
    if id -u "$user" >/dev/null 2>&1; then
      new_user="$(migrate_legacy_new_user "$user")"
      if id -u "$new_user" >/dev/null 2>&1; then
        MIGRATE_ABORT_REASONS+=("el usuario nuevo $new_user ya existe y también el viejo $user; no se sabe cuál conservar.")
      else
        MIGRATE_LEGACY_ACTIONS+=("- usuario $user -> $new_user (crear nuevo, transferir grupo, eliminar viejo)")
      fi
    fi
  done

  # Tablas nft viejas: no se renombran en caliente (nft no tiene rename
  # de tabla); las recrea el módulo de firewall/nat en la convergencia.
  # Solo se anota cuando hay estado anterior que migrar: sin estado, el
  # informe debe decir "nada que mover" (y la re-ejecución es idempotente).
  if ((${#MIGRATE_LEGACY_ACTIONS[@]} > 0)); then
    MIGRATE_LEGACY_ACTIONS+=("- tablas nft inet hextunnel / hextunnel_nat: pendientes (las recrea firewall/nat como inet nexora_tunnel / nexora_tunnel_nat en la convergencia)")
  fi

  if ((${#MIGRATE_LEGACY_ACTIONS[@]} == 0)); then
    migrate_report_line "- sin estado del framework anterior: nada que mover"
  else
    for line in "${MIGRATE_LEGACY_ACTIONS[@]}"; do
      migrate_report_line "$line"
    done
  fi
  if ((${#MIGRATE_LEGACY_WARNINGS[@]} > 0)); then
    for line in "${MIGRATE_LEGACY_WARNINGS[@]}"; do
      migrate_report_line "- aviso: $line"
    done
  fi
  return 0
}

# migrate_legacy_merge_dir <viejo> <nuevo>: mueve un directorio viejo al
# nuevo (entero si el nuevo no existe; por entrada si existe). En dry-run
# solo informa. Devuelve 1 si una entrada colisiona.
migrate_legacy_merge_dir() {
  local old_dir="$1" new_dir="$2" real entry base
  real="$(migrate_path "$old_dir")"
  [[ -d "$real" ]] || return 0
  if [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]]; then
    migrate_dry "mover $old_dir -> $new_dir"
    return 0
  fi
  if [[ ! -d "$(migrate_path "$new_dir")" ]]; then
    if [[ ! -d "$(dirname "$(migrate_path "$new_dir")")" ]]; then
      install -d -m 755 "$(dirname "$(migrate_path "$new_dir")")" || return 1
    fi
    mv -f "$real" "$(migrate_path "$new_dir")" || return 1
    return 0
  fi
  shopt -s nullglob dotglob
  for entry in "$real"/*; do
    base="$(basename -- "$entry")"
    [[ -e "$(migrate_path "$new_dir/$base")" ]] && return 1
    mv -f "$entry" "$(migrate_path "$new_dir/$base")" || return 1
  done
  shopt -u nullglob dotglob
  rmdir "$real" 2>/dev/null || true
  return 0
}

# migrate_legacy_move_file <viejo> <nuevo>: mueve un archivo (con el
# padre creado). En dry-run solo informa.
migrate_legacy_move_file() {
  local src="$1" dst="$2"
  if [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]]; then
    migrate_dry "mover $src -> $dst"
    return 0
  fi
  [[ -e "$(migrate_path "$src")" ]] || return 0
  if [[ ! -d "$(dirname "$(migrate_path "$dst")")" ]]; then
    install -d -m 755 "$(dirname "$(migrate_path "$dst")")" || return 1
  fi
  mv -f "$(migrate_path "$src")" "$(migrate_path "$dst")" || return 1
  return 0
}

# migrate_legacy_rename_secrets <archivo>: renombra las claves HEXTUNNEL_*
# a NEXORA_TUNNEL_* conservando los valores byte a byte. Verifica el
# conteo antes/después y que la lista ordenada de valores no cambia, y
# que no queda ninguna clave vieja. Devuelve 1 si algo no cuadra.
migrate_legacy_rename_secrets() {
  local file="$1" tmp before after old_values new_values
  before="$(grep -c '^HEXTUNNEL_[A-Z0-9_]*=' "$file" 2>/dev/null || true)"
  [[ "$before" == "$MIGRATE_LEGACY_SECRETS_KEYS" ]] || return 1
  old_values="$(grep '^HEXTUNNEL_[A-Z0-9_]*=' "$file" | sed 's/^[^=]*=//' | sort || true)"
  if [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]]; then
    migrate_dry "renombrar $before clave(s) HEXTUNNEL_* -> NEXORA_TUNNEL_* en $file (valores intactos)"
    return 0
  fi
  tmp="$(mktemp "$(dirname "$file")/.nexora-tunnel-secrets.XXXXXX")" || return 1
  sed 's/^HEXTUNNEL_/NEXORA_TUNNEL_/' "$file" > "$tmp" || { rm -f "$tmp"; return 1; }
  after="$(grep -c '^NEXORA_TUNNEL_[A-Z0-9_]*=' "$tmp" 2>/dev/null || true)"
  new_values="$(grep '^NEXORA_TUNNEL_[A-Z0-9_]*=' "$tmp" | sed 's/^[^=]*=//' | sort || true)"
  if [[ "$after" != "$before" ]] || [[ "$old_values" != "$new_values" ]]; then
    rm -f "$tmp"
    return 1
  fi
  if grep -q '^HEXTUNNEL_' "$tmp"; then
    rm -f "$tmp"
    return 1
  fi
  chmod 600 "$tmp"
  mv -f "$tmp" "$file"
  return 0
}

# migrate_legacy_move_user <usuario viejo>: crea el usuario nuevo con los
# mismos atributos, transfiere el grupo de sus rutas y elimina el viejo
# (con su grupo si era propio). En dry-run solo informa.
migrate_legacy_move_user() {
  local old="$1" new="$2" path marker
  new="$(migrate_legacy_new_user "$old")"
  if [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]]; then
    migrate_dry "crear usuario de sistema $new, transferir grupo de $old y eliminar $old"
    return 0
  fi
  if ! getent group "$new" >/dev/null 2>&1; then
    groupadd --system "$new" || return 1
  fi
  useradd --system --gid "$new" --home-dir /nonexistent --shell /usr/sbin/nologin "$new" || return 1
  while IFS= read -r path; do
    [[ -n "$path" ]] || continue
    path="$(migrate_path "$path")"
    [[ -e "$path" ]] || continue
    chgrp -R "$new" "$path" || return 1
  done < <(migrate_legacy_user_paths "$old")
  userdel "$old" >/dev/null 2>&1 || true
  if getent group "$old" >/dev/null 2>&1; then
    groupdel "$old" >/dev/null 2>&1 || true
  fi
  marker="$(migrate_path "$NEXORA_TUNNEL_STATE/system-users/$old")"
  if [[ -f "$marker" ]]; then
    mv -f "$marker" "$(migrate_path "$NEXORA_TUNNEL_STATE/system-users/$new")" || return 1
  fi
  return 0
}

# migrate_move_legacy_framework_paths: ejecuta el plan del inventario
# (mover, renombrar secretos, unidades, binarios, hook, usuarios).
# En dry-run no escribe nada. Devuelve 1 si algo falla a mitad (el
# rollback es restaurar el respaldo previo + snapshot; ver DESIGN.md §4.2).
migrate_move_legacy_framework_paths() {
  local unit new_unit entry base real user new_user found
  if ((${#MIGRATE_LEGACY_ACTIONS[@]} == 0)); then
    return 0
  fi
  # 1. /etc/hextunnel -> /etc/nexora-tunnel (fusión por archivo).
  if [[ -d "$(migrate_path "$MIGRATE_LEGACY_ETC")" ]]; then
    if [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]]; then
      migrate_dry "fusionar $MIGRATE_LEGACY_ETC -> /etc/nexora-tunnel"
    elif [[ ! -d "$(migrate_path /etc/nexora-tunnel)" ]]; then
      install -d -m 700 "$(migrate_path /etc/nexora-tunnel)" || return 1
    fi
    # hextunnel.env y secrets.env: solo se sobrescriben si el destino es
    # el ejemplo (ya verificado en el inventario); el resto se mueve.
    if [[ -f "$(migrate_path "$MIGRATE_LEGACY_ETC/hextunnel.env")" ]]; then
      migrate_legacy_move_file "$MIGRATE_LEGACY_ETC/hextunnel.env" /etc/nexora-tunnel/nexora-tunnel.env || return 1
    fi
    if [[ -f "$(migrate_path "$MIGRATE_LEGACY_ETC/secrets.env")" ]]; then
      migrate_legacy_move_file "$MIGRATE_LEGACY_ETC/secrets.env" /etc/nexora-tunnel/secrets.env || return 1
    fi
    for base in license.key license-state.env menu-version update-public.pem; do
      migrate_legacy_move_file "$MIGRATE_LEGACY_ETC/$base" "/etc/nexora-tunnel/$base" || return 1
    done
    # release.env viejo: obsoleto (describe la versión vieja); la
    # instalación nueva ya escribió el suyo. Se elimina, no se mueve.
    if [[ -f "$(migrate_path "$MIGRATE_LEGACY_ETC/release.env")" ]]; then
      if [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]]; then
        migrate_dry "eliminar $MIGRATE_LEGACY_ETC/release.env (obsoleto; la instalación nueva ya escribió el suyo)"
      else
        rm -f "$(migrate_path "$MIGRATE_LEGACY_ETC/release.env")" || return 1
      fi
    fi
    if [[ -d "$(migrate_path "$MIGRATE_LEGACY_ETC/versions")" ]]; then
      migrate_legacy_merge_dir "$MIGRATE_LEGACY_ETC/versions" /etc/nexora-tunnel/versions || return 1
    fi
    if [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" != 1 ]]; then
      rmdir "$(migrate_path "$MIGRATE_LEGACY_ETC")" 2>/dev/null || true
    fi
  fi
  # 2. Secretos: renombrar claves con valores intactos (verificado).
  # En dry-run el secrets.env viejo no se ha movido (el destino nuevo
  # sigue siendo el ejemplo sin configurar, sin claves HEXTUNNEL_*), así
  # que el renombre no puede verificarse contra el destino: solo se
  # anuncia lo que se haría, sin escribir nada ni informar como hecho.
  if [[ -f "$(migrate_path /etc/nexora-tunnel/secrets.env)" && "$MIGRATE_LEGACY_SECRETS_KEYS" -gt 0 ]]; then
    if [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]]; then
      migrate_dry "renombrar $MIGRATE_LEGACY_SECRETS_KEYS clave(s) HEXTUNNEL_* -> NEXORA_TUNNEL_* en /etc/nexora-tunnel/secrets.env (valores intactos)"
    else
      migrate_legacy_rename_secrets "$(migrate_path /etc/nexora-tunnel/secrets.env)" || return 1
      migrate_report_line "- secretos: $MIGRATE_LEGACY_SECRETS_KEYS clave(s) renombradas HEXTUNNEL_* -> NEXORA_TUNNEL_* (valores intactos, conteo verificado)"
    fi
  fi
  # 3. Estado, logs y respaldos (fusión por entrada).
  migrate_legacy_merge_dir "$MIGRATE_LEGACY_STATE" /var/lib/nexora-tunnel || return 1
  migrate_legacy_merge_dir "$MIGRATE_LEGACY_LOG_DIR" /var/log/nexora-tunnel || return 1
  migrate_legacy_merge_dir "$MIGRATE_LEGACY_BACKUP_DIR" /var/backups/nexora-tunnel || return 1
  # 4. Registro SSH y arranque legacy.
  if [[ -d "$(migrate_path "$MIGRATE_LEGACY_REGISTRY_DIR")" && ! -d "$(migrate_path /etc/nexora-tunnel)" ]]; then
    if [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]]; then
      migrate_dry "crear /etc/nexora-tunnel (modo 700)"
    else
      install -d -m 700 "$(migrate_path /etc/nexora-tunnel)" || return 1
    fi
  fi
  migrate_legacy_move_file "$MIGRATE_LEGACY_REGISTRY_DIR" /etc/nexora-tunnel/deekayvpn || return 1
  migrate_legacy_move_file "$MIGRATE_LEGACY_STARTUP_FILE" /etc/nexora-tunnel-startup || return 1
  # 5. Unidades viejas: stop + disable + rm + daemon-reload.
  local removed=0
  for unit in "${MIGRATE_LEGACY_UNITS[@]}"; do
    found=0
    [[ -n "$(migrate_legacy_unit_file "$unit")" ]] && found=1
    migrate_unit_exists "$unit" && found=1
    ((found == 0)) && continue
    if [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]]; then
      migrate_dry "deshabilitar y eliminar la unidad anterior $unit"
      continue
    fi
    systemctl stop "$unit" >/dev/null 2>&1 || true
    systemctl disable "$unit" >/dev/null 2>&1 || true
    real="$(migrate_legacy_unit_file "$unit")"
    [[ -n "$real" ]] && rm -f "$real"
    removed=1
  done
  if ((removed == 1)); then
    systemctl daemon-reload >/dev/null 2>&1 || true
    migrate_report_line "- unidades viejas: stop + disable + eliminadas; daemon-reload ejecutado"
  fi
  # 5b. Unidad de arranque legacy: reescribir con rutas nuevas + enable.
  if [[ -f "$(migrate_path /etc/systemd/system/deekaystartup.service)" ]]; then
    if [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]]; then
      migrate_dry "reescribir deekaystartup.service como nexora-tunnel-startup.service + enable"
    else
      local old_unit new_unit tmp_unit
      old_unit="$(migrate_path /etc/systemd/system/deekaystartup.service)"
      new_unit="$(migrate_path /etc/systemd/system/nexora-tunnel-startup.service)"
      tmp_unit="$(mktemp "$(dirname "$new_unit")/.nexora-tunnel-startup.XXXXXX")" || return 1
      sed 's|/etc/deekaystartup|/etc/nexora-tunnel-startup|g' "$old_unit" > "$tmp_unit" || { rm -f "$tmp_unit"; return 1; }
      if grep -q 'deekaystartup' "$tmp_unit"; then
        rm -f "$tmp_unit"
        return 1
      fi
      chmod 644 "$tmp_unit"
      mv -f "$tmp_unit" "$new_unit" || return 1
      systemctl stop deekaystartup >/dev/null 2>&1 || true
      systemctl disable deekaystartup >/dev/null 2>&1 || true
      rm -f "$old_unit" || return 1
      systemctl daemon-reload >/dev/null 2>&1 || true
      systemctl enable nexora-tunnel-startup >/dev/null 2>&1 || true
      migrate_report_line "- unidad deekaystartup.service -> nexora-tunnel-startup.service (reescrita + enable)"
    fi
  fi
  # 6. Binarios, helpers y defaults viejos.
  for base in "${MIGRATE_LEGACY_BINARIES[@]}"; do
    real="$(migrate_path "/usr/local/bin/$base")"
    [[ -e "$real" ]] || continue
    if [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]]; then
      migrate_dry "eliminar /usr/local/bin/$base"
    else
      rm -f "$real" || return 1
    fi
  done
  for base in "${MIGRATE_LEGACY_LIBEXEC[@]}"; do
    real="$(migrate_path "/usr/local/libexec/$base")"
    [[ -e "$real" ]] || continue
    if [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]]; then
      migrate_dry "eliminar /usr/local/libexec/$base"
    else
      rm -rf "$real" || return 1
    fi
  done
  for base in "${MIGRATE_LEGACY_DEFAULTS[@]}"; do
    real="$(migrate_path "/etc/default/$base")"
    [[ -e "$real" ]] || continue
    if [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]]; then
      migrate_dry "eliminar /etc/default/$base"
    else
      rm -f "$real" || return 1
    fi
  done
  # 7. Hook viejo + referencia en cron.
  if [[ -e "$(migrate_path "$MIGRATE_LEGACY_HOOK_FILE")" ]]; then
    if [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]]; then
      migrate_dry "eliminar $MIGRATE_LEGACY_HOOK_FILE"
    else
      rm -f "$(migrate_path "$MIGRATE_LEGACY_HOOK_FILE")" || return 1
    fi
  fi
  if [[ -f "$(migrate_path "$MIGRATE_LEGACY_CRON_FILE")" ]] && grep -q 'hex-tunnel\.sh' "$(migrate_path "$MIGRATE_LEGACY_CRON_FILE")" 2>/dev/null; then
    if [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]]; then
      migrate_dry "actualizar la referencia hex-tunnel.sh -> nexora-tunnel.sh en $MIGRATE_LEGACY_CRON_FILE"
    else
      sed -i 's|hex-tunnel\.sh|nexora-tunnel.sh|g' "$(migrate_path "$MIGRATE_LEGACY_CRON_FILE")" || return 1
    fi
  fi
  # 8. Usuarios de sistema viejos.
  for user in "${MIGRATE_LEGACY_USERS[@]}"; do
    if id -u "$user" >/dev/null 2>&1; then
      new_user="$(migrate_legacy_new_user "$user")"
      migrate_legacy_move_user "$user" || return 1
      migrate_report_line "- usuario $user -> $new_user"
    fi
  done
  migrate_report_line "- tras migrate, ejecuta \`nexora-tunnel update apply\` para instalar las unidades nuevas y converger los módulos; los servicios quedan parados hasta entonces."
  return 0
}

# --- Comando principal -----------------------------------------------------------

# migrate_run [--dry-run] [--report <ruta>]: orquesta la migración.
migrate_run() {
  local dry_run=0 report_override="" id dir report_file reason d
  while (($# > 0)); do
    case "$1" in
      --dry-run) dry_run=1 ;;
      --report) shift; report_override="${1:-}"; [[ -n "$report_override" ]] || die "--report exige una ruta." ;;
      --report=*) report_override="${1#*=}" ;;
      *) die "Opción desconocida para update migrate: $1" ;;
    esac
    shift
  done
  if ((dry_run == 1)); then
    NEXORA_TUNNEL_DRY_RUN=1
    export NEXORA_TUNNEL_DRY_RUN
  fi

  # Contadores por corrida (no acumulativos: re-ejecutar la migración en
  # el mismo proceso debe informar solo lo de esta corrida).
  MIGRATE_DETECTED_MODULE=()
  MIGRATE_VERSION=()
  MIGRATE_SHA=()
  MIGRATE_ROUTE=()
  MIGRATE_ABORT_REASONS=()
  MIGRATE_DISCREPANCIES=()
  MIGRATE_BACKFILLED=()
  MIGRATE_SKIPPED_USERS=()

  require_root
  id="$(date +%Y%m%d-%H%M%S)-$$"
  MIGRATE_REPORT_TMP="$(mktemp /tmp/nexora-tunnel-migrate-report.XXXXXX)"
  migrate_report_line "# Migración legacy (nexora-tunnel update migrate)"
  migrate_report_line ""
  migrate_report_line "- fecha: $(date -Is)"
  migrate_report_line "- migración: $id"
  migrate_report_line "- actualizador: ${NEXORA_TUNNEL_VERSION:-development}"

  # 1. Respaldo previo obligatorio (en dry-run solo se registra).
  if declare -F update_run_backup >/dev/null 2>&1; then
    update_run_backup || die "El respaldo previo falló; no se migra nada."
  else
    die "update_run_backup no está cargado; no se puede migrar sin respaldo previo."
  fi

  # 1b. Inventario de rutas del framework anterior (Fase 10, solo lectura).
  migrate_legacy_paths_inventory
  # 2. Inventario en vivo (solo lectura). Cualquier motivo de aborto detiene
  # la migración ANTES de escribir nada (los dos inventarios son de solo
  # lectura; el move va después de este chequeo).
  migrate_collect_inventory || true
  if ((${#MIGRATE_ABORT_REASONS[@]} > 0)); then
    printf 'La migración ABORTA sin escribir nada. Motivos:\n' >&2
    for reason in "${MIGRATE_ABORT_REASONS[@]}"; do
      printf '  - %s\n' "$reason" >&2
    done
    rm -f "$MIGRATE_REPORT_TMP"
    return 1
  fi
  # 2b. Mover el estado del framework anterior a los nombres nuevos
  # (Fase 10). En dry-run solo se registra el plan, sin escribir nada.
  migrate_move_legacy_framework_paths || die "No se pudo migrar el estado del framework anterior."

  # 3. Backfill del registro SSH.
  migrate_backfill_ssh || die "El backfill del registro SSH falló."

  # Discrepancias de cuentas (solo se registran).
  migrate_report_section "Discrepancias de cuentas (solo se registran; no se añade ni se borra nada)"
  migrate_check_xray_accounts
  migrate_check_user_lists
  if ((${#MIGRATE_DISCREPANCIES[@]} == 0)); then
    migrate_report_line "- ninguna"
  else
    for d in "${MIGRATE_DISCREPANCIES[@]}"; do
      migrate_report_line "- $d"
    done
  fi

  # 4-6. Estado moderno + adopción de rutas + legacy-all adoptado.
  migrate_write_state || die "No se pudo escribir el estado adoptado."

  # 7. Verificación sin reiniciar nada.
  migrate_run_verification

  migrate_report_section "Notas"
  migrate_report_line "- El menú (/usr/local/bin/menu) sigue siendo el gestor de cuentas."
  migrate_report_line "- update_xray_core del menú sigue funcionando (su retirada queda para una fase posterior; no se tocó install-all.sh para marcarlo obsoleto)."
  migrate_report_line "- Las rutas legacy adoptadas se convergen por componente, solo cuando ese componente se actualice."

  if ((dry_run == 1)); then
    printf '%s\n' '--- informe de migración (dry-run, no se escribió nada) ---'
    cat "$MIGRATE_REPORT_TMP"
    rm -f "$MIGRATE_REPORT_TMP"
    printf 'Dry-run: no se escribió ningún marcador, registro ni backfill.\n'
    return 0
  fi

  dir="$(migrate_migrations_dir)/$id"
  install -d -m 700 "$(migrate_migrations_dir)" || return 1
  install -d -m 700 "$dir" || return 1
  report_file="${report_override:-$dir/report.md}"
  if [[ -n "$report_override" ]]; then
    install -d -m 700 "$(dirname "$report_override")" || return 1
  fi
  cp -f "$MIGRATE_REPORT_TMP" "$report_file"
  chmod 600 "$report_file"
  rm -f "$MIGRATE_REPORT_TMP"
  printf 'Migración completada (id %s).\n' "$id"
  printf 'Módulos adoptados: %s\n' "$(join_by ', ' "${!MIGRATE_DETECTED_MODULE[@]}" 2>/dev/null || true)"
  printf 'Cuentas SSH backfilleadas: %s. Discrepancias registradas: %s.\n' "${#MIGRATE_BACKFILLED[@]}" "${#MIGRATE_DISCREPANCIES[@]}"
  printf 'Informe: %s\n' "$report_file"
  printf 'Comprueba las conexiones reales desde los clientes antes de dar por terminada la migración.\n'
  return 0
}
