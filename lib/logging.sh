#!/usr/bin/env bash

init_logging() {
  ensure_dir 750 "$NEXORA_TUNNEL_LOG_DIR"
  NEXORA_TUNNEL_LOG_FILE="${NEXORA_TUNNEL_LOG_FILE:-$NEXORA_TUNNEL_LOG_DIR/nexora-tunnel-$(date +%Y%m%d).log}"
  if [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" != 1 ]]; then
    touch "$NEXORA_TUNNEL_LOG_FILE"
    chmod 640 "$NEXORA_TUNNEL_LOG_FILE"
  fi
}

ui_colors_init() {
  if [[ -t 2 && "${TERM:-dumb}" != dumb && -z "${NO_COLOR:-}" ]]; then
    UI_RESET=$'\033[0m'
    UI_DIM=$'\033[2m'
    UI_CYAN=$'\033[1;36m'
    UI_GREEN=$'\033[1;32m'
    UI_YELLOW=$'\033[1;33m'
    UI_RED=$'\033[1;31m'
    UI_WHITE=$'\033[1;37m'
  else
    UI_RESET=''
    UI_DIM=''
    UI_CYAN=''
    UI_GREEN=''
    UI_YELLOW=''
    UI_RED=''
    UI_WHITE=''
  fi
}

ui_colors_init

ui_header() {
  local title="${1:-NEXORA TUNNEL}"
  printf '\n%s╭──────────────────────────────────────────────────────────╮%s\n' "$UI_CYAN" "$UI_RESET" >&2
  printf '%s│%s %-56s %s│%s\n' "$UI_CYAN" "$UI_WHITE" "$title" "$UI_CYAN" "$UI_RESET" >&2
  printf '%s╰──────────────────────────────────────────────────────────╯%s\n' "$UI_CYAN" "$UI_RESET" >&2
}

ui_step() {
  printf '%s[•]%s %s\n' "$UI_CYAN" "$UI_RESET" "$*" >&2
}

ui_success() {
  printf '%s[✓]%s %s\n' "$UI_GREEN" "$UI_RESET" "$*" >&2
}

ui_warning() {
  printf '%s[!]%s %s\n' "$UI_YELLOW" "$UI_RESET" "$*" >&2
}

ui_failure() {
  printf '%s[✗]%s %s\n' "$UI_RED" "$UI_RESET" "$*" >&2
}

ui_phase() {
  local current="$1" total="$2"
  shift 2
  printf '%s[•]%s Instalación parte %s[%s/%s]%s — %s\n' \
    "$UI_CYAN" "$UI_RESET" "$UI_WHITE" "$current" "$total" "$UI_RESET" "$*" >&2
}

ui_show_error_file() {
  local path="${1:-}"
  [[ -n "$path" && -s "$path" ]] || return 0
  printf '\n%sDetalles completos del error:%s\n' "$UI_RED" "$UI_RESET" >&2
  printf '%s────────────────────────────────────────────────────────────%s\n' "$UI_RED" "$UI_RESET" >&2
  cat -- "$path" >&2
  printf '%s────────────────────────────────────────────────────────────%s\n' "$UI_RED" "$UI_RESET" >&2
}

# INF-L9: enmascarado central de secretos en los registros. Todo lo que se
# registra pasa por _log, así que el enmascarado vive aquí y cubre el archivo
# de registro y la salida en pantalla. El menú/panel NO se toca: por regla de
# Pedro las contraseñas se muestran en pantalla al crear cuentas y en los
# listados; el log es un archivo, no una pantalla del menú.
# Se enmascaran: valores de variables de secreto conocidas, UUIDs (ids de
# VLESS/VMess), el userinfo de URIs (vless://uuid@, trojan://pass@,
# hysteria2://token@, usuario:contraseña@), pares clave=valor de secretos y
# tokens hexadecimales sueltos de 32 caracteres (random_secret). Los
# checksums SHA-256 (64 hex) NO se enmascaran: son verificaciones de
# artefactos, no secretos. Un MD5 (32 hex) sí quedaría enmascarado; es el
# coste aceptado de no poder distinguirlo de un token por su forma.
NEXORA_TUNNEL_LOG_SECRET_VARS="NEXORA_TUNNEL_TELEGRAM_BOT_TOKEN NEXORA_TUNNEL_HYSTERIA_PASSWORD NEXORA_TUNNEL_HYSTERIA_OBFS NEXORA_TUNNEL_HYSTERIA2_PASSWORD NEXORA_TUNNEL_HYSTERIA2_OBFS NEXORA_TUNNEL_HYSTERIA2_TRAFFIC_SECRET NEXORA_TUNNEL_ZIVPN_PASSWORD NEXORA_TUNNEL_ZIVPN_OBFS NEXORA_TUNNEL_ACCOUNT_SECRET"

log_mask_secrets() {
  local text="$1" name value
  for name in $NEXORA_TUNNEL_LOG_SECRET_VARS; do
    value="${!name:-}"
    [[ -n "$value" && ${#value} -ge 8 ]] || continue
    # La parte citada del patrón se trata literalmente, así que un valor con
    # caracteres glob (*, ?, [) no se expande como patrón.
    text="${text//"$value"/****}"
  done
  text="$(printf '%s' "$text" | sed -E 's/[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}/****/g')"
  text="$(printf '%s' "$text" | sed -E 's#://[^/@[:space:]]+@#://****@#g')"
  text="$(printf '%s' "$text" | sed -E 's/((password|passwd|pwd|token|secret|api[_-]?key|auth|bearer|ACCOUNT_SECRET)["'"'"']?[[:space:]]*[:=][[:space:]]*["'"'"']?)[^"'"'"',[:space:];}]+/\1****/gI')"
  text="$(printf '%s' "$text" | sed -E 's/\b[0-9a-fA-F]{32}\b/****/g')"
  printf '%s' "$text"
}

_log() {
  local level="$1" line message
  shift
  message="$(log_mask_secrets "$*")"
  line="$(date '+%Y-%m-%d %H:%M:%S') [$level] $message"

  [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 || -z "${NEXORA_TUNNEL_LOG_FILE:-}" ]] \
    || printf '%s\n' "$line" >> "$NEXORA_TUNNEL_LOG_FILE"

  if [[ "${NEXORA_TUNNEL_VERBOSE:-0}" == 1 ]]; then
    printf '%s\n' "$line" >&2
    return 0
  fi

  case "$level" in
    INFO) ui_step "$message" ;;
    WARN) ui_warning "$message" ;;
    ERROR) ui_failure "$message" ;;
    OK) ui_success "$message" ;;
    DRY-RUN) printf '%s[~]%s %s\n' "$UI_DIM" "$UI_RESET" "$message" >&2 ;;
    DEBUG) printf '%s[·] %s%s\n' "$UI_DIM" "$message" "$UI_RESET" >&2 ;;
    *) printf '%s\n' "$message" >&2 ;;
  esac
}

log_info() { _log INFO "$@"; }
log_warn() { _log WARN "$@"; }
log_error() { _log ERROR "$@"; }
log_success() { _log OK "$@"; }
log_debug() { [[ "${NEXORA_TUNNEL_DEBUG:-0}" == 1 ]] && _log DEBUG "$@" || true; }
log_dry() { _log DRY-RUN "$@"; }

die() {
  local message="$*" status=UNKNOWN line="${BASH_LINENO[0]:-0}"
  log_error "$message"
  if declare -F transaction_status >/dev/null 2>&1 \
    && declare -F transaction_fail >/dev/null 2>&1 \
    && [[ -n "${NEXORA_TUNNEL_TRANSACTION_DIR:-}" \
      && "${NEXORA_TUNNEL_DRY_RUN:-0}" != 1 \
      && "${NEXORA_TUNNEL_TRANSACTION_FAILING:-0}" != 1 ]]; then
    status="$(transaction_status "$NEXORA_TUNNEL_TRANSACTION_DIR")"
    if [[ "$status" == RUNNING ]]; then
      transaction_fail 1 "$line" "fatal: $message"
    fi
  fi
  if [[ -n "${NEXORA_TUNNEL_LAST_ERROR_FILE:-}" ]]; then
    ui_show_error_file "$NEXORA_TUNNEL_LAST_ERROR_FILE"
  fi
  [[ -z "${NEXORA_TUNNEL_LOG_FILE:-}" ]] \
    || printf '%s[log]%s %s\n' "$UI_DIM" "$UI_RESET" "$NEXORA_TUNNEL_LOG_FILE" >&2
  exit 1
}
