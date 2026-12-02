#!/usr/bin/env bash
[[ -n "${NEXORA_TUNNEL_COMMON_LOADED:-}" ]] && return 0
NEXORA_TUNNEL_COMMON_LOADED=1

NEXORA_TUNNEL_ROOT="${NEXORA_TUNNEL_ROOT:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)}"
NEXORA_TUNNEL_ETC="${NEXORA_TUNNEL_ETC:-/etc/nexora-tunnel}"
NEXORA_TUNNEL_STATE="${NEXORA_TUNNEL_STATE:-/var/lib/nexora-tunnel}"
NEXORA_TUNNEL_LOG_DIR="${NEXORA_TUNNEL_LOG_DIR:-/var/log/nexora-tunnel}"
NEXORA_TUNNEL_INSTALL_DIR="${NEXORA_TUNNEL_INSTALL_DIR:-/opt/nexora-tunnel}"
NEXORA_TUNNEL_CONFIG_FILE="${NEXORA_TUNNEL_CONFIG_FILE:-$NEXORA_TUNNEL_ETC/nexora-tunnel.env}"
NEXORA_TUNNEL_COMPONENT_LOCK_FILE="${NEXORA_TUNNEL_COMPONENT_LOCK_FILE:-$NEXORA_TUNNEL_ROOT/config/component-lock.env}"
NEXORA_TUNNEL_OPERATION_LOCK_FILE="${NEXORA_TUNNEL_OPERATION_LOCK_FILE:-/run/lock/nexora-tunnel-operation.lock}"
NEXORA_TUNNEL_VERSION_FILE="${NEXORA_TUNNEL_VERSION_FILE:-$NEXORA_TUNNEL_ROOT/VERSION}"
if [[ -s "$NEXORA_TUNNEL_VERSION_FILE" ]]; then
  NEXORA_TUNNEL_VERSION="${NEXORA_TUNNEL_VERSION:-$(tr -d '\r\n' < "$NEXORA_TUNNEL_VERSION_FILE")}"
else
  NEXORA_TUNNEL_VERSION="${NEXORA_TUNNEL_VERSION:-development}"
fi
case "$NEXORA_TUNNEL_VERSION" in
  *-rc.*|*-beta.*|*-alpha.*) NEXORA_TUNNEL_RELEASE_CHANNEL="candidate" ;;
  development) NEXORA_TUNNEL_RELEASE_CHANNEL="development" ;;
  *) NEXORA_TUNNEL_RELEASE_CHANNEL="stable" ;;
esac
export NEXORA_TUNNEL_VERSION NEXORA_TUNNEL_RELEASE_CHANNEL NEXORA_TUNNEL_OPERATION_LOCK_FILE

command_exists() {
  command -v "$1" >/dev/null 2>&1
}

join_by() {
  local separator="$1" first=1 item
  shift
  for item in "$@"; do
    ((first)) || printf '%s' "$separator"
    printf '%s' "$item"
    first=0
  done
}

require_root() {
  [[ "${EUID:-$(id -u)}" -eq 0 ]] || die "Nexora Tunnel debe ejecutarse como root."
}

ensure_dir() {
  local mode="$1" path="$2"
  [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] && { log_dry "install -d -m $mode $path"; return 0; }
  install -d -m "$mode" "$path"
}

package_manager_busy() {
  local process
  command_exists pgrep || return 1
  for process in apt apt-get dpkg unattended-upgr unattended-upgrade; do
    pgrep -x "$process" >/dev/null 2>&1 && return 0
  done
  pgrep -f '(^|/)(apt\.systemd\.daily|unattended-upgrade)([[:space:]]|$)' \
    >/dev/null 2>&1
}

package_manager_wait() {
  local timeout="${NEXORA_TUNNEL_APT_LOCK_TIMEOUT:-1200}"
  local interval="${NEXORA_TUNNEL_APT_LOCK_POLL_INTERVAL:-5}"
  local deadline announced=0

  [[ "$timeout" =~ ^[0-9]+$ && "$timeout" -ge 1 ]] \
    || die "NEXORA_TUNNEL_APT_LOCK_TIMEOUT debe ser un entero positivo."
  [[ "$interval" =~ ^[0-9]+$ && "$interval" -ge 1 ]] \
    || die "NEXORA_TUNNEL_APT_LOCK_POLL_INTERVAL debe ser un entero positivo."

  deadline=$((SECONDS + timeout))
  while package_manager_busy; do
    if ((SECONDS >= deadline)); then
      die "APT/DPKG continúa ocupado después de ${timeout}s. Espera a que termine unattended-upgrades y vuelve a intentarlo."
    fi
    if ((announced == 0)); then
      log_info "APT/DPKG está ocupado por otra actualización; esperando sin interrumpirla..."
      announced=1
    fi
    sleep "$interval"
  done
  ((announced == 0)) || log_info "APT/DPKG quedó disponible; continuando la instalación."
}

run_cmd() {
  local command_name="${1:-}" apt_timeout="${NEXORA_TUNNEL_APT_LOCK_TIMEOUT:-1200}"
  if [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]]; then
    log_dry "$(printf '%q ' "$@")"
    return 0
  fi
  log_debug "Ejecutando: $(printf '%q ' "$@")"
  case "$command_name" in
    apt-get|apt)
      shift
      package_manager_wait
      env DEBIAN_FRONTEND="${DEBIAN_FRONTEND:-noninteractive}" \
        "$command_name" \
        -o "DPkg::Lock::Timeout=$apt_timeout" \
        -o "APT::Update::Lock::Timeout=$apt_timeout" \
        "$@"
      ;;
    dpkg)
      shift
      package_manager_wait
      command dpkg "$@"
      ;;
    *)
      "$@"
      ;;
  esac
}

write_file() {
  local path="$1" mode="${2:-600}" content tmp
  content="$(cat)"
  if [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]]; then
    log_dry "escribir $path modo $mode"
    return 0
  fi
  backup_path "$path"
  install -d -m 755 "$(dirname "$path")"
  tmp="$(mktemp "${path}.tmp.XXXXXX")"
  printf '%s\n' "$content" > "$tmp"
  chmod "$mode" "$tmp"
  chown root:root "$tmp"
  mv -f "$tmp" "$path"
}

random_secret() {
  local length="${1:-32}" bytes value
  [[ "$length" =~ ^[0-9]+$ && "$length" -ge 16 ]] || die "La longitud mínima de un secreto es 16."
  bytes=$(((length + 1) / 2))
  if command_exists openssl; then
    value="$(openssl rand -hex "$bytes")"
  else
    value="$(od -An -N "$bytes" -tx1 /dev/urandom | tr -d '[:space:]')"
  fi
  printf '%.*s' "$length" "$value"
}

validate_private_env_file() {
  local path="$1" owner mode numeric_mode
  owner="$(stat -c '%U' "$path" 2>/dev/null || printf unknown)"
  mode="$(stat -c '%a' "$path" 2>/dev/null || printf 000)"
  [[ "$owner" == root || "${EUID:-$(id -u)}" -ne 0 ]] || die "$path debe pertenecer a root."
  numeric_mode=$((8#$mode))
  (( (numeric_mode & 022) == 0 )) || die "$path no puede ser escribible por grupo u otros."
}

load_runtime_config() {
  # Runtime services may run with ProtectSystem=full/strict. If the configuration
  # directory already exists, loading configuration must remain a read-only
  # operation and must not call install(1), chmod(2), or otherwise mutate /etc.
  [[ -d "$NEXORA_TUNNEL_ETC" ]] || ensure_dir 700 "$NEXORA_TUNNEL_ETC"
  if [[ -f "$NEXORA_TUNNEL_COMPONENT_LOCK_FILE" ]]; then
    validate_private_env_file "$NEXORA_TUNNEL_COMPONENT_LOCK_FILE"
    # shellcheck disable=SC1090
    source "$NEXORA_TUNNEL_COMPONENT_LOCK_FILE"
    [[ "${NEXORA_TUNNEL_COMPONENT_LOCK_VERSION:-}" == 1 ]] || die "El lockfile de componentes es incompatible."
  fi
  if [[ -f "$NEXORA_TUNNEL_CONFIG_FILE" ]]; then
    validate_private_env_file "$NEXORA_TUNNEL_CONFIG_FILE"
    # shellcheck disable=SC1090
    source "$NEXORA_TUNNEL_CONFIG_FILE"
  fi
}

ensure_system_user() {
  local username="$1" group_created=0 marker_dir marker
  id -u "$username" >/dev/null 2>&1 && return 0
  if [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]]; then
    log_dry "crear usuario de sistema $username"
    return 0
  fi
  if ! getent group "$username" >/dev/null 2>&1; then
    groupadd --system "$username"
    group_created=1
  fi
  useradd --system --gid "$username" --home-dir /nonexistent --shell /usr/sbin/nologin "$username"
  if [[ -n "${NEXORA_TUNNEL_TRANSACTION_DIR:-}" ]]; then
    printf 'USER|%s|%s\n' "$username" "$group_created" >> "$NEXORA_TUNNEL_TRANSACTION_DIR/created-users.manifest"
  fi
  marker_dir="$NEXORA_TUNNEL_STATE/system-users"
  marker="$marker_dir/$username"
  ensure_dir 700 "$marker_dir"
  backup_path "$marker"
  printf 'created_at=%s\ngroup_created=%s\n' "$(date -Is)" "$group_created" > "$marker"
  chmod 600 "$marker"
}

remove_managed_system_user() {
  local username marker group_created=0
  username="$1"
  marker="$NEXORA_TUNNEL_STATE/system-users/$username"
  [[ -f "$marker" ]] || return 0
  # shellcheck disable=SC1090
  source "$marker"
  backup_path "$marker"
  if [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]]; then
    log_dry "eliminar usuario administrado $username"
    return 0
  fi
  userdel "$username" >/dev/null 2>&1 || true
  [[ "${group_created:-0}" == 1 ]] && groupdel "$username" >/dev/null 2>&1 || true
  rm -f "$marker"
}

confirm_action() {
  local prompt="$1" answer
  [[ "${NEXORA_TUNNEL_FORCE:-0}" == 1 ]] && return 0
  [[ "${NEXORA_TUNNEL_NON_INTERACTIVE:-0}" == 1 ]] && return 1
  read -r -p "$prompt [s/N]: " answer
  [[ "$answer" =~ ^[SsYy]$ ]]
}

sanitize_text() {
  awk '
    /-----BEGIN (RSA |EC |OPENSSH )?PRIVATE KEY-----/ {
      print "[PRIVATE_KEY_REDACTED]"
      private_key=1
      next
    }
    private_key && /-----END (RSA |EC |OPENSSH )?PRIVATE KEY-----/ {
      private_key=0
      next
    }
    private_key { next }
    { print }
  ' | sed -E \
    -e 's/[0-9]{8,12}:[A-Za-z0-9_-]{20,}/[TELEGRAM_TOKEN]/g' \
    -e 's/(password|token|secret|auth)(["=: ]+)[^ ,"}]*/\1\2[REDACTED]/Ig'
}
