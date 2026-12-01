#!/usr/bin/env bash
# lib/migrate.sh — `hextunnel update migrate` (Fase 4, PLAN.md §5).
#
# Migración de la caja legacy real al modelo moderno SIN reinstalar:
# solo lectura del sistema vivo + escritura de registros. No reinicia
# ningún servicio, no toca ninguna config, cuenta ni binario.
#
# Pasos (PLAN.md §5.1), en orden:
#   1. Respaldo previo obligatorio con `hextunnel-backup create` (vía
#      update_run_backup, lib/update-run.sh). Si falla, se aborta.
#   2. Inventario en vivo (solo lectura): servicios (systemctl is-active),
#      binarios + versiones, configs presentes, cuentas.
#   3. Backfill de /etc/deekayvpn/ssh_accounts.txt desde los usuarios del
#      sistema (UID >= 1000, con expiración o límite registrado), excluyendo
#      ubuntu, root y $SUDO_USER (misma regla que el monitor corregido).
#   4. Estado moderno (solo registros): marcador
#      /var/lib/hextunnel/modules/<módulo> (installed_at = fecha de
#      migración, version = detectada, origin=legacy-adopt) y registro
#      /etc/hextunnel/versions/<componente> (versión + SHA +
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
#      escribe /etc/hextunnel/menu-version indicando que la versión del
#      menú es desconocida hasta que el legacy lo regenere.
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
# (legacy_all_adopt). bin/hextunnel-update las carga antes que este archivo.
#
# Overrides para tests (nunca en producción):
#   HEXTUNNEL_MIGRATE_ROOT     raíz ficticia del sistema inventariado
#                              (defecto: vacío, el sistema real).
#   HEXTUNNEL_MIGRATION_DIR    directorio de informes de migración
#                              (defecto: $HEXTUNNEL_STATE/migrations).
#   HEXTUNNEL_MIGRATE_HEXTUNNEL_CMD  comando `hextunnel` para doctor/status
#                              (defecto: $HEXTUNNEL_ROOT/bin/hextunnel).
#   HEXTUNNEL_MIGRATE_CHECK_CMD      comando `hextunnel-update` para check
#                              (defecto: $HEXTUNNEL_ROOT/bin/hextunnel-update).
[[ -n "${HEXTUNNEL_MIGRATE_LOADED:-}" ]] && return 0
HEXTUNNEL_MIGRATE_LOADED=1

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
  printf '%s%s' "${HEXTUNNEL_MIGRATE_ROOT:-}" "$1"
}

migrate_migrations_dir() {
  printf '%s' "${HEXTUNNEL_MIGRATION_DIR:-${HEXTUNNEL_STATE:-/var/lib/hextunnel}/migrations}"
}

migrate_ssh_registry() {
  printf '%s' "${HEXTUNNEL_PANEL_SSH_REGISTRY:-/etc/deekayvpn/ssh_accounts.txt}"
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
      done < <(migrate_scan_binaries sing-box /usr/local/bin/sing-box-hextunnel /usr/local/bin/sing-box /usr/bin/sing-box)
      ev_service="$(migrate_active_unit hysteria-server hextunnel-hysteria)"
      ev_config="$(migrate_first_existing /etc/hysteria1/config.json)"
      migrate_any_unit_exists hysteria-server hextunnel-hysteria && ev_unit_exists=1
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
      ev_config="$(migrate_first_existing /etc/default/hextunnel-slowdns /etc/slowdns/server.key)"
      migrate_any_unit_exists server-sldns && ev_unit_exists=1
      ;;
    slipstream)
      # Sin binario con flag: la evidencia es el repo git de build y la
      # unidad. El binario moderno también cuenta si está presente.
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
      done < <(migrate_scan_binaries badvpn /usr/local/libexec/hextunnel-badvpn-udpgw /usr/bin/badvpn-udpgw)
      ev_service="$(migrate_active_unit badvpn hextunnel-badvpn)"
      migrate_any_unit_exists badvpn hextunnel-badvpn && ev_unit_exists=1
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
  local menu_file="${HEXTUNNEL_MENU_FILE:-/usr/local/bin/menu}"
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
      MIGRATE_ABORT_REASONS+=("framework: no se pudo determinar la versión instalada (/opt/hextunnel/VERSION).")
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
  limits="${HEXTUNNEL_LIMITS_DIR:-/etc/hextunnel}/ssh-limits.tsv"
  if [[ -f "$limits" ]]; then
    value="$(awk -F '\t' -v user="$1" '$1 == user {print $2; exit}' "$limits" 2>/dev/null || true)"
  fi
  if [[ -z "$value" ]]; then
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
  if [[ "${HEXTUNNEL_DRY_RUN:-0}" == 1 ]]; then
    migrate_dry "añadir ${#to_add[@]} usuario(s) a $registry"
    return 0
  fi
  local dir tmp
  dir="$(dirname "$registry")"
  install -d -m 700 "$dir" || return 1
  tmp="$(mktemp "$dir/.hextunnel-ssh-registry.XXXXXX")" || return 1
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
  tmp="$(mktemp "$dir/.hextunnel-ssh-migrated.XXXXXX")" || return 1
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
  printf '%s' "${HEXTUNNEL_MODULE_STATE_DIR:-${HEXTUNNEL_STATE:-/var/lib/hextunnel}/modules}"
}

# migrate_write_marker <módulo> <versión>: marcador con origin=legacy-adopt.
# Si el marcador ya existe y lleva líneas adopted_at/adopted_by (una
# adopción anterior), se conservan: re-ejecutar la migración no debe
# mover la fecha de la primera adopción.
migrate_write_marker() {
  local module="$1" version="$2" dir marker tmp adopted_lines=""
  dir="$(migrate_module_state_dir)"
  marker="$dir/$module"
  if [[ "${HEXTUNNEL_DRY_RUN:-0}" == 1 ]]; then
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
  if [[ "${HEXTUNNEL_DRY_RUN:-0}" == 1 ]]; then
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
  if [[ "${HEXTUNNEL_DRY_RUN:-0}" == 1 ]]; then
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
    fw="${MIGRATE_VERSION[framework]:-${HEXTUNNEL_VERSION:-development}}"
    migrate_write_marker legacy-all "$fw" || return 1
    if declare -F legacy_all_adopt >/dev/null 2>&1; then
      legacy_all_adopt || return 1
    fi
    migrate_report_line "- módulo legacy-all: adoptado (adopted_by=${HEXTUNNEL_VERSION:-development})"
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
    menu_note="${HEXTUNNEL_ETC:-/etc/hextunnel}/menu-version"
    migrate_report_line "- menú: versión desconocida (el menú instalado no lleva marcador; se conocerá cuando el instalador legacy lo regenere)"
    if [[ "${HEXTUNNEL_DRY_RUN:-0}" == 1 ]]; then
      migrate_dry "escribir $menu_note (versión desconocida)"
    else
      install -d -m 700 "$(dirname "$menu_note")" || return 1
      {
        printf 'menu-version: unknown\n'
        printf 'migrated_at=%s\n' "$(date -Is)"
        printf 'note=el menú instalado no lleva el marcador # hextunnel-version; su versión se conocerá cuando el instalador legacy lo regenere.\n'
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
  local hextunnel_cmd check_cmd output rc
  hextunnel_cmd="${HEXTUNNEL_MIGRATE_HEXTUNNEL_CMD:-${HEXTUNNEL_ROOT:-/opt/hextunnel}/bin/hextunnel}"
  check_cmd="${HEXTUNNEL_MIGRATE_CHECK_CMD:-${HEXTUNNEL_ROOT:-/opt/hextunnel}/bin/hextunnel-update}"
  migrate_report_section "Verificación (sin reiniciar nada)"

  if [[ "${HEXTUNNEL_DRY_RUN:-0}" == 1 ]]; then
    migrate_report_line "- (dry-run) se ejecutaría: $hextunnel_cmd doctor"
    migrate_report_line "- (dry-run) se ejecutaría: $hextunnel_cmd status"
    migrate_report_line "- (dry-run) se ejecutaría: $check_cmd check"
    migrate_dry "$hextunnel_cmd doctor; $hextunnel_cmd status; $check_cmd check"
    return 0
  fi

  output=""
  if output="$("$hextunnel_cmd" doctor 2>&1)"; then
    rc=0
  else
    rc=$?
  fi
  migrate_report_line "- doctor (salida $rc):"
  while IFS= read -r line; do migrate_report_line "  $line"; done <<< "$output"
  ((rc != 0)) && migrate_warn "doctor devolvió $rc tras la migración; revisa el informe."

  output=""
  if output="$("$hextunnel_cmd" status 2>&1)"; then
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
    migrate_warn "update check no se pudo correr (red o manifiesto); reintenta con: sudo hextunnel update check"
    migrate_report_line "  (reintenta con: sudo hextunnel update check)"
  fi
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
    HEXTUNNEL_DRY_RUN=1
    export HEXTUNNEL_DRY_RUN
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
  MIGRATE_REPORT_TMP="$(mktemp /tmp/hextunnel-migrate-report.XXXXXX)"
  migrate_report_line "# Migración legacy (hextunnel update migrate)"
  migrate_report_line ""
  migrate_report_line "- fecha: $(date -Is)"
  migrate_report_line "- migración: $id"
  migrate_report_line "- actualizador: ${HEXTUNNEL_VERSION:-development}"

  # 1. Respaldo previo obligatorio (en dry-run solo se registra).
  if declare -F update_run_backup >/dev/null 2>&1; then
    update_run_backup || die "El respaldo previo falló; no se migra nada."
  else
    die "update_run_backup no está cargado; no se puede migrar sin respaldo previo."
  fi

  # 2. Inventario en vivo (solo lectura). Cualquier motivo de aborto detiene
  # la migración ANTES de escribir nada.
  if ! migrate_collect_inventory; then
    printf 'La migración ABORTA sin escribir nada. Motivos:\n' >&2
    for reason in "${MIGRATE_ABORT_REASONS[@]}"; do
      printf '  - %s\n' "$reason" >&2
    done
    rm -f "$MIGRATE_REPORT_TMP"
    return 1
  fi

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
