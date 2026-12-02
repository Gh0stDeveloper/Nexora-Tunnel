#!/usr/bin/env bash
# Copyright (c) 2026 Hex Applications.
# Bootstrap sin licencia y gestor transaccional de Nexora Tunnel (rama instalacion-sin-licencia).
set -Eeuo pipefail

bootstrap_error() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

bootstrap_require_root() {
  [[ "${EUID:-$(id -u)}" -eq 0 ]] || bootstrap_error "Nexora Tunnel debe ejecutarse como root."
}

bootstrap_install_dependencies() {
  local command missing=0
  for command in curl jq openssl tar sha256sum date; do
    command -v "$command" >/dev/null 2>&1 || missing=1
  done
  ((missing == 0)) && return 0
  command -v apt-get >/dev/null 2>&1 || bootstrap_error "Faltan dependencias y apt-get no está disponible."
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -y
  apt-get install -y --no-install-recommends curl jq openssl ca-certificates tar coreutils
}

bootstrap_install_without_license() {
  local branch="instalacion-sin-licencia"
  local repository="Gh0stDeveloper/Nexora-Tunnel"
  local sha beta_installer tmp

  bootstrap_require_root
  bootstrap_install_dependencies

  printf 'Nexora Tunnel — instalación sin licencia (rama %s).\n' "$branch"
  printf 'Resolviendo el commit de la rama...\n'

  sha="$(curl -fsSL --retry 2 --connect-timeout 8 --max-time 20 \
    "https://api.github.com/repos/${repository}/commits/${branch}" \
    | jq -r '.sha // empty')" \
    || bootstrap_error "No se pudo consultar el commit de la rama ${branch}."
  [[ "$sha" =~ ^[0-9a-fA-F]{40}$ ]] \
    || bootstrap_error "La rama ${branch} no devolvió un commit válido."

  tmp="$(mktemp -d /tmp/nexora-tunnel-sin-licencia.XXXXXX)"
  trap 'rm -rf "${tmp:-}"' EXIT
  beta_installer="$tmp/beta-install.sh"
  curl -fsSL --retry 3 --connect-timeout 10 --max-time 60 \
    "https://raw.githubusercontent.com/${repository}/${sha}/beta-install.sh" \
    -o "$beta_installer" \
    || bootstrap_error "No se pudo descargar beta-install.sh."
  [[ -s "$beta_installer" ]] || bootstrap_error "beta-install.sh llegó vacío."
  bash -n "$beta_installer" || bootstrap_error "beta-install.sh no pasó la revisión de sintaxis."
  chmod 700 "$beta_installer"

  printf 'Instalando el script completo (legacy/install-all.sh)...\n'
  # INF-H7: beta-install.sh exige NEXORA_TUNNEL_BETA_ARCHIVE_SHA256 y falla si no
  # está fijado. El valor debe venir de una fuente firmada o publicada fuera
  # de banda (manifiesto firmado del release / CI), nunca calcularse del
  # tarball descargado: si se calcula de lo descargado, la verificación no
  # verifica nada. El bootstrap no inventa el hash; CI debe exportarlo antes
  # de invocar install.sh y llega a beta-install.sh por el entorno.
  export NEXORA_TUNNEL_BETA_ACK="ACEPTO_BETA_PRIVADA"
  export NEXORA_TUNNEL_BETA_REF="${sha,,}"
  bash "$beta_installer" "$@"
  exit $?
}

# MEN-H7: actualización autónoma para el instalador descargado solo (sin
# lib/ al lado). Verifica el manifiesto firmado con la clave pública fijada
# ANTES de descargar o ejecutar nada, descarga el artefacto "framework" del
# manifiesto, comprueba su SHA-256 y las rutas del tar, y ejecuta el
# install.sh del paquete verificado con "upgrade". No hay ninguna vía sin
# firmar: sin manifiesto, firma, clave o framework válidos, se niega.
bootstrap_validate_url() {
  local url="$1"
  [[ "$url" == https://* ]] && return 0
  if [[ "${NEXORA_TUNNEL_UPDATE_ALLOW_HTTP_LOOPBACK:-0}" == 1 \
    && "$url" =~ ^http://(127\.0\.0\.1|localhost)(:[0-9]+)?/ ]]; then
    return 0
  fi
  return 1
}

bootstrap_upgrade_from_manifest() {
  local manifest_url="${NEXORA_TUNNEL_UPGRADE_MANIFEST_URL:-${NEXORA_TUNNEL_STABLE_MANIFEST_URL:-https://github.com/Gh0stDeveloper/Nexora-Tunnel/releases/latest/download/manifest.json}}"
  local pubkey="${NEXORA_TUNNEL_UPDATE_PUBLIC_KEY:-/etc/nexora-tunnel/update-public.pem}"
  local channel="${NEXORA_TUNNEL_UPDATE_CHANNEL:-stable}"
  local tmp manifest manifest_channel framework_url framework_sha version archive root
  shift # quita "upgrade"; el resto son opciones que se pasan al install.sh verificado
  bootstrap_require_root
  bootstrap_install_dependencies
  bootstrap_validate_url "$manifest_url" \
    || bootstrap_error "La URL del manifiesto debe ser https (o http loopback con NEXORA_TUNNEL_UPDATE_ALLOW_HTTP_LOOPBACK=1)."
  [[ -s "$pubkey" ]] \
    || bootstrap_error "Falta la clave pública de actualización: $pubkey. Instálala (modo 600) o reinstala desde un paquete que la incluya en config/update-public.pem."
  openssl pkey -pubin -in "$pubkey" -noout >/dev/null 2>&1 \
    || bootstrap_error "La clave pública de actualización no es válida."
  tmp="$(mktemp -d /tmp/nexora-tunnel-upgrade-manifest.XXXXXX)"
  trap 'rm -rf "${tmp:-}"' EXIT
  manifest="$tmp/manifest.json"
  curl -fsSL --retry 3 --connect-timeout 10 --max-time 60 \
    -o "$manifest" "$manifest_url" \
    || bootstrap_error "No se pudo descargar el manifiesto de actualización."
  curl -fsSL --retry 3 --connect-timeout 10 --max-time 60 \
    -o "$manifest.sig" "${manifest_url}.sig" \
    || bootstrap_error "No se pudo descargar la firma del manifiesto."
  [[ -s "$manifest" && -s "$manifest.sig" ]] \
    || bootstrap_error "El manifiesto o su firma llegaron vacíos."
  openssl dgst -sha256 -verify "$pubkey" \
    -signature "$manifest.sig" "$manifest" >/dev/null \
    || bootstrap_error "La firma del manifiesto de actualización no es válida."
  jq -e '(.channel | type == "string") and (.components | type == "object")' "$manifest" >/dev/null \
    || bootstrap_error "El manifiesto de actualización no tiene el formato esperado."
  manifest_channel="$(jq -r '.channel' "$manifest")"
  [[ "$manifest_channel" == "$channel" ]] \
    || bootstrap_error "El manifiesto pertenece al canal $manifest_channel, no a $channel."
  framework_url="$(jq -r '.components.framework.artifacts.all.url // empty' "$manifest")"
  framework_sha="$(jq -r '.components.framework.artifacts.all.sha256 // empty' "$manifest")"
  version="$(jq -r '.components.framework.version // empty' "$manifest")"
  [[ -n "$framework_url" && "$framework_sha" =~ ^[0-9a-fA-F]{64}$ && -n "$version" ]] \
    || bootstrap_error "El manifiesto firmado no incluye el artefacto del framework."
  bootstrap_validate_url "$framework_url" \
    || bootstrap_error "La URL del framework debe ser https (o http loopback con NEXORA_TUNNEL_UPDATE_ALLOW_HTTP_LOOPBACK=1)."
  archive="$tmp/framework.tar.gz"
  curl -fsSL --retry 3 --connect-timeout 10 --max-time 300 \
    -o "$archive" "$framework_url" \
    || bootstrap_error "No se pudo descargar el framework firmado."
  printf '%s  %s\n' "${framework_sha,,}" "$archive" | sha256sum -c - >/dev/null \
    || bootstrap_error "El SHA-256 del framework no coincide con el manifiesto firmado."
  if tar -tzf "$archive" | grep -Eq '(^/|(^|/)\.\.(/|$))'; then
    bootstrap_error "El paquete del framework contiene rutas no seguras."
  fi
  mkdir -p "$tmp/package"
  tar -xzf "$archive" -C "$tmp/package" \
    || bootstrap_error "No se pudo extraer el paquete del framework."
  root="$(find "$tmp/package" -mindepth 1 -maxdepth 1 -type d | head -n1)"
  [[ -n "$root" && -f "$root/install.sh" && -f "$root/lib/common.sh" ]] \
    || bootstrap_error "El paquete firmado del framework es inválido."
  bash -n "$root/install.sh" \
    || bootstrap_error "install.sh del framework no pasó la revisión de sintaxis."
  export NEXORA_TUNNEL_UPGRADE_EXPECTED_VERSION="$version"
  export NEXORA_TUNNEL_UPGRADE_MANIFEST_URL="$manifest_url"
  # El directorio temporal queda bajo /tmp hasta la limpieza del sistema: el
  # install.sh verificado vive dentro y no puede borrarse antes del exec.
  trap - EXIT
  exec bash "$root/install.sh" upgrade "$@"
}

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" 2>/dev/null && pwd -P || true)"
if [[ -z "$SCRIPT_DIR" || ! -f "$SCRIPT_DIR/lib/common.sh" ]]; then
  # MEN-H7: el instalador descargado solo (artefacto "installer" del manifiesto
  # firmado) no tiene lib/ al lado. Con "upgrade" nunca cae al bootstrap sin
  # licencia: descarga y verifica el manifiesto firmado y el framework, y
  # ejecuta el install.sh del paquete verificado. Sin manifiesto, firma,
  # clave o artefacto válidos, falla cerrado sin instalar nada.
  if [[ "${1:-}" == upgrade ]]; then
    bootstrap_upgrade_from_manifest "$@"
  fi
  bootstrap_install_without_license "$@"
fi

source "$SCRIPT_DIR/lib/common.sh"
source "$SCRIPT_DIR/lib/logging.sh"
source "$SCRIPT_DIR/lib/backup.sh"
source "$SCRIPT_DIR/lib/rollback.sh"
source "$SCRIPT_DIR/lib/systemd.sh"
source "$SCRIPT_DIR/lib/firewall.sh"
source "$SCRIPT_DIR/lib/nat.sh"
source "$SCRIPT_DIR/lib/secrets.sh"
source "$SCRIPT_DIR/lib/validation.sh"
source "$SCRIPT_DIR/lib/modules.sh"
source "$SCRIPT_DIR/lib/framework.sh"
# Fase 3: el actualizador por componente (orquestador + registro de
# versiones). Se cargan aquí para que `install.sh upgrade` pueda llamar a
# update_apply_all; update.sh no tiene guarda de carga, pero redefinir sus
# funciones es inocuo (solo asigna variables en el nivel superior).
source "$SCRIPT_DIR/lib/versions.sh"
source "$SCRIPT_DIR/lib/update.sh"
source "$SCRIPT_DIR/lib/update-run.sh"

usage() {
  cat <<'EOF'
Uso:
  ./install.sh install [modulo ...] [opciones]
  ./install.sh upgrade [opciones]
  ./install.sh uninstall <modulo|--all>
  ./install.sh doctor
  ./install.sh rollback [id]
  ./install.sh legacy

Módulos:
  ssh xray hysteria hysteria2 udp-custom slowdns slipstream zivpn webmin legacy-all

Opciones:
  --dry-run          Mostrar acciones sin modificar el VPS.
  --non-interactive  No solicitar datos; requiere --modules o nombres explícitos.
  --no-reboot        No reiniciar el VPS al finalizar.
  --force            Permitir reemplazar instalaciones existentes.
  --help             Mostrar esta ayuda.
EOF
}

parse_arguments() {
  NEXORA_TUNNEL_COMMAND="install"
  NEXORA_TUNNEL_DRY_RUN="${NEXORA_TUNNEL_DRY_RUN:-0}"
  NEXORA_TUNNEL_NON_INTERACTIVE="${NEXORA_TUNNEL_NON_INTERACTIVE:-0}"
  NEXORA_TUNNEL_NO_REBOOT="${NEXORA_TUNNEL_NO_REBOOT:-0}"
  NEXORA_TUNNEL_FORCE="${NEXORA_TUNNEL_FORCE:-0}"
  NEXORA_TUNNEL_REQUESTED_MODULES=()
  if (($# > 0)) && [[ "$1" != --* ]]; then NEXORA_TUNNEL_COMMAND="$1"; shift; fi
  while (($# > 0)); do
    case "$1" in
      --dry-run) NEXORA_TUNNEL_DRY_RUN=1 ;;
      --non-interactive) NEXORA_TUNNEL_NON_INTERACTIVE=1 ;;
      --no-reboot) NEXORA_TUNNEL_NO_REBOOT=1 ;;
      --force) NEXORA_TUNNEL_FORCE=1 ;;
      --all) NEXORA_TUNNEL_REQUESTED_MODULES=(--all) ;;
      --help|-h) usage; exit 0 ;;
      --modules=*) IFS=',' read -r -a NEXORA_TUNNEL_REQUESTED_MODULES <<< "${1#*=}" ;;
      *) NEXORA_TUNNEL_REQUESTED_MODULES+=("$1") ;;
    esac
    shift
  done
  # MEN-L4: --modules= con elementos vacíos (p. ej. ssh,,xray) se rechaza
  # aquí, no más tarde con un "Módulo desconocido: " vacío.
  local requested
  for requested in "${NEXORA_TUNNEL_REQUESTED_MODULES[@]}"; do
    [[ -n "$requested" ]] || die "Elemento vacío en --modules=: revisa las comas."
  done
  export NEXORA_TUNNEL_COMMAND NEXORA_TUNNEL_DRY_RUN NEXORA_TUNNEL_NON_INTERACTIVE NEXORA_TUNNEL_NO_REBOOT NEXORA_TUNNEL_FORCE
}

select_modules_interactively() {
  local choice item
  cat <<'EOF'

Componentes disponibles:
   1) SSH + TLS
   2) Xray
   3) Hysteria v1
   4) Hysteria 2
   5) UDP Custom
   6) SlowDNS
   7) SlipStream
   8) ZiVPN
   9) Webmin
  10) Instalar todos los módulos nuevos
  11) Instalador original completo (compatibilidad)
EOF
  read -r -p "Selecciona números separados por espacios: " choice
  NEXORA_TUNNEL_REQUESTED_MODULES=()
  # MEN-L4: read -r -a divide por espacios sin expansión de glob (un "*" ya no
  # se expande a nombres de archivo). Cada elemento se valida en el case.
  # El `|| true` cubre la entrada vacía: read falla con EOF sin datos y, sin
  # él, `set -e` abortaría antes del "No seleccionaste ningún módulo".
  local -a choices=()
  read -r -a choices <<< "$choice" || true
  local item
  for item in "${choices[@]}"; do
    case "$item" in
      1) NEXORA_TUNNEL_REQUESTED_MODULES+=(ssh) ;;
      2) NEXORA_TUNNEL_REQUESTED_MODULES+=(xray) ;;
      3) NEXORA_TUNNEL_REQUESTED_MODULES+=(hysteria) ;;
      4) NEXORA_TUNNEL_REQUESTED_MODULES+=(hysteria2) ;;
      5) NEXORA_TUNNEL_REQUESTED_MODULES+=(udp-custom) ;;
      6) NEXORA_TUNNEL_REQUESTED_MODULES+=(slowdns) ;;
      7) NEXORA_TUNNEL_REQUESTED_MODULES+=(slipstream) ;;
      8) NEXORA_TUNNEL_REQUESTED_MODULES+=(zivpn) ;;
      9) NEXORA_TUNNEL_REQUESTED_MODULES+=(webmin) ;;
      # La opción 10 REEMPLAZA la lista completa: no se acumula con otras
      # selecciones; si se elige 10 junto a otros números, solo quedan los
      # nueve módulos nuevos.
      10) NEXORA_TUNNEL_REQUESTED_MODULES=(ssh xray hysteria hysteria2 udp-custom slowdns slipstream zivpn webmin) ;;
      11) NEXORA_TUNNEL_REQUESTED_MODULES=(legacy-all) ;;
      *) die "Selección desconocida: $item" ;;
    esac
  done
}

# MEN-H7: instala la clave pública del manifiesto firmado cuando el paquete
# la trae (config/update-public.pem). Solo se instala si todavía no existe
# una en el destino: una clave instalada nunca se sustituye en silencio (la
# rotación es manual). Si el paquete trae una clave inválida, se niega.
install_update_public_key_if_shipped() {
  local shipped="$SCRIPT_DIR/config/update-public.pem"
  local target="${NEXORA_TUNNEL_UPDATE_PUBLIC_KEY:-/etc/nexora-tunnel/update-public.pem}"
  [[ -f "$shipped" ]] || {
    log_debug "El paquete no incluye config/update-public.pem; se conserva la clave instalada."
    return 0
  }
  openssl pkey -pubin -in "$shipped" -noout >/dev/null 2>&1 \
    || die "config/update-public.pem no es una clave pública válida."
  if [[ -f "$target" ]]; then
    if cmp -s "$shipped" "$target"; then
      log_debug "La clave pública de actualización ya está instalada."
    else
      log_warn "La clave pública de actualización instalada difiere de la del paquete; se conserva la instalada (rotación manual)."
    fi
    return 0
  fi
  install -d -m 700 "$(dirname "$target")"
  install -m 600 "$shipped" "$target"
  log_success "Clave pública de actualización instalada en $target."
}

# MEN-H7: verifica que la versión instalada coincide con la esperada del
# manifiesto firmado (cuando el llamador la fijó en
# NEXORA_TUNNEL_UPGRADE_EXPECTED_VERSION). Se ejecuta ANTES del commit de la
# transacción para que un desajuste haga rollback.
upgrade_verify_installed_version() {
  local expected="${NEXORA_TUNNEL_UPGRADE_EXPECTED_VERSION:-}" installed="" reported=""
  if [[ -z "$expected" ]]; then
    log_debug "Sin versión esperada; no se compara la versión instalada."
  else
    [[ -s "$NEXORA_TUNNEL_INSTALL_DIR/VERSION" ]] \
      || die "No se encontró $NEXORA_TUNNEL_INSTALL_DIR/VERSION tras la actualización."
    installed="$(tr -d '\r\n' < "$NEXORA_TUNNEL_INSTALL_DIR/VERSION")"
    [[ "$installed" == "$expected" ]] \
      || die "La versión instalada ($installed) no coincide con la esperada ($expected)."
  fi
  reported="$("$NEXORA_TUNNEL_INSTALL_DIR/bin/nexora-tunnel" version 2>/dev/null)" \
    || die "nexora-tunnel version falló tras la actualización."
  if [[ -n "$expected" ]]; then
    [[ "$reported" == *"$expected"* ]] \
      || die "nexora-tunnel version no muestra la versión esperada ($expected): $reported"
  fi
  log_success "Versión instalada verificada: ${installed:-$reported}"
}

# Fase 3: `upgrade` ya no reejecuta el instalador completo de cada módulo:
# llama al orquestador (lib/update-run.sh), que actualiza solo lo cambiado
# por componente, con respaldo previo, manifiesto firmado, prefetch,
# transacciones por componente y registro de corrida. Tampoco exporta ya
# NEXORA_TUNNEL_FORCE=1 global: FORCE nunca debe borrar cuentas (el arreglo de
# modules/xray.sh:290 de la Fase 1 lo hace seguro, pero el orquestador no
# depende de él). legacy-all sigue sin actualizarse aquí: reejecutar el
# instalador heredado completo dentro de una actualización es destructivo;
# se avisa y queda para reinstalación manual del módulo, SALVO que la caja
# haya sido adoptada por `nexora-tunnel update migrate` (Fase 4): en ese caso
# el aviso se suprime y sus componentes se actualizan por el nuevo flujo.
upgrade_installed_modules() {
  local module installed_modules=()
  require_root
  NEXORA_TUNNEL_NON_INTERACTIVE=1
  NEXORA_TUNNEL_NO_REBOOT=1
  export NEXORA_TUNNEL_NON_INTERACTIVE NEXORA_TUNNEL_NO_REBOOT
  for module in "${NEXORA_TUNNEL_AVAILABLE_MODULES[@]}"; do
    [[ "$module" == legacy-all ]] && continue
    module_is_installed "$module" && installed_modules+=("$module")
  done
  if module_is_installed legacy-all; then
    # Fase 4: una caja adoptada por `nexora-tunnel update migrate` ya no
    # muestra este aviso: sus componentes se actualizan por el nuevo flujo.
    if legacy_all_is_adopted; then
      log_info "legacy-all adoptado por el actualizador; sus componentes se actualizan por el nuevo flujo."
    else
      log_warn "legacy-all está instalado y NO se actualiza con upgrade; reinstala el módulo legacy manualmente."
    fi
  fi
  if ((${#installed_modules[@]} == 0)) && ! module_is_installed legacy-all; then
    die "No hay módulos instalados que actualizar."
  fi
  if ((${#installed_modules[@]} > 0)); then
    log_info "Actualizando módulos instalados: $(join_by ', ' "${installed_modules[@]}")"
  else
    log_info "Solo legacy-all instalado: se actualiza el framework y los componentes con registro; legacy-all queda para reinstalación manual."
  fi
  install_update_public_key_if_shipped
  # El orquestador gestiona respaldo, manifiesto, transacciones por
  # componente y registro de corrida. Se corre en primer plano: este
  # install.sh upgrade ya es el proceso verificado del bootstrap y debe
  # terminar antes de devolver el control; y sin re-ejecución, porque
  # este install.sh YA es el código nuevo del framework.
  export NEXORA_TUNNEL_UPDATE_NO_REEXEC=1
  update_apply_all --all --foreground \
    --channel "${NEXORA_TUNNEL_UPDATE_CHANNEL:-stable}"
  upgrade_verify_installed_version
  log_success "Actualización completada."
  log_info "Comprueba el sistema con: sudo nexora-tunnel doctor"
}

install_selected_modules() {
  local module answer
  if ((${#NEXORA_TUNNEL_REQUESTED_MODULES[@]} == 0)); then
    if [[ "$NEXORA_TUNNEL_NON_INTERACTIVE" == 1 ]]; then
      die "En modo no interactivo indica módulos, por ejemplo: --modules=ssh,xray,hysteria2"
    fi
    select_modules_interactively
  fi
  ((${#NEXORA_TUNNEL_REQUESTED_MODULES[@]} > 0)) || die "No seleccionaste ningún módulo."
  resolve_module_dependencies NEXORA_TUNNEL_REQUESTED_MODULES
  preflight_all "${NEXORA_TUNNEL_REQUESTED_MODULES[@]}"
  load_nexora_tunnel_secrets
  firewall_prepare_backend
  transaction_begin "install-$(join_by - "${NEXORA_TUNNEL_REQUESTED_MODULES[@]}")"
  trap 'transaction_fail "$?" "$BASH_LINENO" "$BASH_COMMAND"' ERR INT TERM HUP
  firewall_snapshot
  install_framework
  install_update_public_key_if_shipped
  for module in "${NEXORA_TUNNEL_REQUESTED_MODULES[@]}"; do module_install "$module"; done
  validate_selected_modules "${NEXORA_TUNNEL_REQUESTED_MODULES[@]}"
  transaction_commit
  trap - ERR INT TERM HUP
  log_success "Instalación completada: $(join_by ', ' "${NEXORA_TUNNEL_REQUESTED_MODULES[@]}")"
  if [[ "$NEXORA_TUNNEL_NO_REBOOT" != 1 ]]; then
    if [[ "$NEXORA_TUNNEL_NON_INTERACTIVE" == 1 ]]; then
      log_warn "Reinicio automático omitido en modo no interactivo."
    else
      read -r -p "¿Reiniciar el VPS ahora? [s/N]: " answer
      [[ "$answer" =~ ^[SsYy]$ ]] && run_cmd reboot
    fi
  fi
}

uninstall_selected_modules() {
  require_root
  ((${#NEXORA_TUNNEL_REQUESTED_MODULES[@]} > 0)) || die "Indica un módulo o --all."
  local full_uninstall=0
  if [[ "${NEXORA_TUNNEL_REQUESTED_MODULES[0]}" == --all ]]; then
    full_uninstall=1
    NEXORA_TUNNEL_REQUESTED_MODULES=(webmin zivpn slipstream slowdns udp-custom hysteria2 hysteria xray ssh)
  fi
  firewall_prepare_backend
  transaction_begin "uninstall-$(join_by - "${NEXORA_TUNNEL_REQUESTED_MODULES[@]}")"
  trap 'transaction_fail "$?" "$BASH_LINENO" "$BASH_COMMAND"' ERR INT TERM HUP
  # INF-M13: snapshot del firewall igual que en la instalación, para que el
  # rollback tras una desinstalación fallida pueda restaurar su estado.
  firewall_snapshot
  local module
  for module in "${NEXORA_TUNNEL_REQUESTED_MODULES[@]}"; do module_uninstall "$module"; done
  # INF-M3: en la desinstalación completa se quita el drop-in IPv6 y se
  # restauran los valores previos registrados al instalar.
  if ((full_uninstall == 1)) && declare -F network_restore_ipv6_policy >/dev/null 2>&1; then
    network_restore_ipv6_policy
  fi
  transaction_commit
  trap - ERR INT TERM HUP
}

main() {
  umask 077
  parse_arguments "$@"
  init_logging
  load_runtime_config
  load_module_registry
  case "$NEXORA_TUNNEL_COMMAND" in
    install) install_selected_modules ;;
    # MEN-H7: actualiza framework + módulos instalados desde un paquete ya
    # verificado (manifiesto firmado). No pregunta ni reinicia.
    upgrade) upgrade_installed_modules ;;
    uninstall) uninstall_selected_modules ;;
    doctor) exec "$SCRIPT_DIR/bin/nexora-tunnel" doctor ;;
    # MEN-L5: rollback acepta como mucho un id; un segundo argumento antes se
    # ignoraba en silencio (rollback a b borraba solo a).
    rollback)
      ((${#NEXORA_TUNNEL_REQUESTED_MODULES[@]} <= 1)) || { usage; exit 64; }
      rollback_transaction "${NEXORA_TUNNEL_REQUESTED_MODULES[0]:-}"
      ;;
    legacy) module_install legacy-all ;;
    help) usage ;;
    *) die "Comando desconocido: $NEXORA_TUNNEL_COMMAND" ;;
  esac
}

main "$@"
