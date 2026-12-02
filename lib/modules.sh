#!/usr/bin/env bash

NEXORA_TUNNEL_AVAILABLE_MODULES=(ssh xray hysteria hysteria2 udp-custom slowdns slipstream zivpn webmin legacy-all)
NEXORA_TUNNEL_MODULE_STATE_DIR="${NEXORA_TUNNEL_MODULE_STATE_DIR:-$NEXORA_TUNNEL_STATE/modules}"
declare -A NEXORA_TUNNEL_MODULE_FILES=()
declare -A NEXORA_TUNNEL_MODULE_RESOLVED=()
declare -A NEXORA_TUNNEL_MODULE_RESOLVING=()
NEXORA_TUNNEL_RESOLVED_ORDER=()

if [[ -r "$NEXORA_TUNNEL_ROOT/lib/nat.sh" ]] && ! declare -F nat_is_present >/dev/null 2>&1; then
  # shellcheck disable=SC1091
  source "$NEXORA_TUNNEL_ROOT/lib/nat.sh"
fi

if [[ -r "$NEXORA_TUNNEL_ROOT/lib/ssh-mode.sh" ]]; then
  # shellcheck disable=SC1091
  source "$NEXORA_TUNNEL_ROOT/lib/ssh-mode.sh"
fi

# Fase 1: registro de versiones instaladas (lib/versions.sh). Carga
# defensiva: module_mark_installed solo lo usa si está disponible.
if [[ -r "$NEXORA_TUNNEL_ROOT/lib/versions.sh" ]] && ! declare -F record_installed_version >/dev/null 2>&1; then
  # shellcheck disable=SC1091
  source "$NEXORA_TUNNEL_ROOT/lib/versions.sh"
fi

load_module_registry() {
  local module file
  for module in "${NEXORA_TUNNEL_AVAILABLE_MODULES[@]}"; do
    file="$NEXORA_TUNNEL_ROOT/modules/$module.sh"
    [[ -r "$file" ]] || die "Falta el módulo: $file"
    # shellcheck disable=SC1090
    source "$file"
    NEXORA_TUNNEL_MODULE_FILES["$module"]="$file"
  done
  if [[ -r "$NEXORA_TUNNEL_ROOT/lib/architecture.sh" ]]; then
    # Loaded after modules so architecture contracts can override or extend them.
    # shellcheck disable=SC1091
    source "$NEXORA_TUNNEL_ROOT/lib/architecture.sh"
  fi
}

module_exists() {
  [[ -n "${NEXORA_TUNNEL_MODULE_FILES[$1]:-}" ]]
}

module_function() {
  printf '%s_%s' "${1//-/_}" "$2"
}

module_call() {
  local module="$1" action="$2" function
  shift 2
  module_exists "$module" || die "Módulo desconocido: $module"
  function="$(module_function "$module" "$action")"
  declare -F "$function" >/dev/null 2>&1 || return 0
  "$function" "$@"
}

module_resolve_visit() {
  local module="$1" dependency
  module_exists "$module" || die "Módulo desconocido: $module"
  [[ "${NEXORA_TUNNEL_MODULE_RESOLVED[$module]:-0}" == 1 ]] && return 0
  [[ "${NEXORA_TUNNEL_MODULE_RESOLVING[$module]:-0}" != 1 ]] || die "Dependencia circular detectada en $module"
  NEXORA_TUNNEL_MODULE_RESOLVING["$module"]=1
  while IFS= read -r dependency; do
    [[ -n "$dependency" ]] || continue
    module_resolve_visit "$dependency"
  done < <(module_call "$module" dependencies || true)
  unset 'NEXORA_TUNNEL_MODULE_RESOLVING[$module]'
  NEXORA_TUNNEL_MODULE_RESOLVED["$module"]=1
  NEXORA_TUNNEL_RESOLVED_ORDER+=("$module")
}

resolve_module_dependencies() {
  local -n requested_ref="$1"
  local module
  NEXORA_TUNNEL_MODULE_RESOLVED=()
  NEXORA_TUNNEL_MODULE_RESOLVING=()
  NEXORA_TUNNEL_RESOLVED_ORDER=()
  for module in "${requested_ref[@]}"; do
    module_resolve_visit "$module"
  done
  requested_ref=("${NEXORA_TUNNEL_RESOLVED_ORDER[@]}")
}

module_mark_installed() {
  local module marker
  module="$1"
  marker="$NEXORA_TUNNEL_MODULE_STATE_DIR/$module"
  ensure_dir 700 "$NEXORA_TUNNEL_MODULE_STATE_DIR"
  backup_path "$marker"
  [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] && return 0
  cat > "$marker" <<EOF
installed_at=$(date -Is)
version=${NEXORA_TUNNEL_VERSION:-development}
EOF
  chmod 600 "$marker"
  # Fase 1: además del marcador, registrar la versión del componente en
  # /etc/nexora-tunnel/versions/ (mejor esfuerzo: si no se puede determinar
  # la versión, se avisa y la instalación NO falla por esto).
  if declare -F versions_record_module_install >/dev/null 2>&1; then
    versions_record_module_install "$module" \
      || log_warn "No se pudo registrar la versión instalada de $module."
  fi
}

module_mark_uninstalled() {
  local module marker
  module="$1"
  marker="$NEXORA_TUNNEL_MODULE_STATE_DIR/$module"
  backup_path "$marker"
  [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] || rm -f "$marker"
}

module_is_installed() {
  [[ -f "$NEXORA_TUNNEL_MODULE_STATE_DIR/$1" ]]
}

# module_installed_version <módulo>: versión instalada del componente que
# corresponde al módulo (hysteria -> sing-box, legacy-all -> menu), o
# cadena vacía si no se puede detectar o lib/versions.sh no está cargado.
module_installed_version() {
  local module="$1" component
  declare -F installed_version >/dev/null 2>&1 || return 0
  component="$(versions_component_for_module "$module")"
  installed_version "$component"
}

module_install() {
  local module="$1"

  if declare -F install_progress_begin_module >/dev/null 2>&1; then
    install_progress_begin_module "$module"
  fi
  log_info "Instalando módulo: $module"

  if declare -F prepare_module_architecture_environment >/dev/null 2>&1; then
    prepare_module_architecture_environment "$module"
  fi

  if [[ "$module" == ssh ]]; then
    ssh_capture_socket_mode
  fi

  firewall_apply_module_ports "$module"
  module_call "$module" install

  if [[ "$module" == ssh ]]; then
    ssh_switch_to_service_mode
  fi

  module_validate "$module"
  module_mark_installed "$module"
  log_success "Módulo instalado: $module"
  if declare -F install_progress_end_module >/dev/null 2>&1; then
    install_progress_end_module "$module"
  fi
}

module_uninstall() {
  local module="$1"
  log_warn "Desinstalando módulo: $module"
  module_call "$module" uninstall

  if [[ "$module" == ssh ]]; then
    ssh_restore_socket_mode
  fi

  module_mark_uninstalled "$module"
  log_success "Módulo desinstalado: $module"
}

module_validate() {
  local module="$1"
  if [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]]; then
    log_dry "validar módulo $module"
    return 0
  fi
  module_call "$module" validate
}

module_doctor() {
  module_call "$1" doctor
}
