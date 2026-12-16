#!/usr/bin/env bash

NEXORA_TUNNEL_ACCOUNTS_DB="${NEXORA_TUNNEL_ACCOUNTS_DB:-/etc/nexora-tunnel/accounts.tsv}"
NEXORA_TUNNEL_ACCOUNTS_AUDIT="${NEXORA_TUNNEL_ACCOUNTS_AUDIT:-/var/log/nexora-tunnel/accounts-audit.log}"
NEXORA_TUNNEL_CREDENTIALS_DIR="${NEXORA_TUNNEL_CREDENTIALS_DIR:-/etc/nexora-tunnel/credentials}"

accounts_init() {
  ensure_dir 700 /etc/nexora-tunnel
  ensure_dir 700 "$NEXORA_TUNNEL_CREDENTIALS_DIR"
  ensure_dir 750 /var/log/nexora-tunnel
  if [[ ! -f "$NEXORA_TUNNEL_ACCOUNTS_DB" && "${NEXORA_TUNNEL_DRY_RUN:-0}" != 1 ]]; then
    printf '#protocol\tusername\texpires\tstatus\tmax_sessions\tquota_mb\tspeed_kbps\n' > "$NEXORA_TUNNEL_ACCOUNTS_DB"
    chmod 600 "$NEXORA_TUNNEL_ACCOUNTS_DB"
  fi
  if [[ ! -f "$NEXORA_TUNNEL_ACCOUNTS_AUDIT" && "${NEXORA_TUNNEL_DRY_RUN:-0}" != 1 ]]; then
    touch "$NEXORA_TUNNEL_ACCOUNTS_AUDIT"
    chmod 600 "$NEXORA_TUNNEL_ACCOUNTS_AUDIT"
  fi
}

account_validate_username() {
  [[ "$1" =~ ^[A-Za-z][A-Za-z0-9_.-]{2,31}$ ]] || die "Usuario inválido; usa de 3 a 32 caracteres seguros."
}

account_validate_protocol() {
  case "$1" in ssh|vless|vmess|trojan|hysteria|hysteria2|zivpn) ;; *) die "Protocolo de cuenta no soportado: $1" ;; esac
}

account_validate_date() {
  local normalized
  normalized="$(date -d "$1" +%Y-%m-%d 2>/dev/null)" || die "Fecha inválida: $1"
  [[ "$normalized" == "$1" ]] || die "Usa el formato YYYY-MM-DD."
}

# ACC-H7: la columna max_sessions de accounts.tsv solo se aplica a SSH. 0
# significa "sin límite / no aplicado": es el valor que se guarda para todos
# los protocolos no SSH, para no prometer un límite que ningún componente
# aplica en esa columna. El límite por protocolo vive en su propio TSV
# (/etc/nexora-tunnel/<protocolo>-limits.tsv; xray para vless/vmess/trojan),
# con predeterminado 1. El limitador SSH trata 0 como ilimitado (no mata
# sesiones); en los TSV de protocolo, 0 también significa ilimitado.
account_validate_limits() {
  local max_sessions="$1" quota_mb="$2" speed_kbps="$3"
  [[ "$max_sessions" =~ ^[0-9]+$ ]] || die "max_sessions debe ser un entero no negativo (0 = sin límite)."
  [[ "$quota_mb" =~ ^[0-9]+$ && "$speed_kbps" =~ ^[0-9]+$ ]] || die "Cuota y velocidad deben ser números enteros."
  if ((quota_mb > 0 || speed_kbps > 0)); then
    die "Cuotas y velocidad todavía no tienen un contador fiable; usa 0 para no prometer límites que no se aplicarían."
  fi
}

account_audit() {
  local action="$1" protocol="$2" username="$3"
  [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] && return 0
  printf '%s\taction=%s\tprotocol=%s\tuser=%s\tactor=%s\n' \
    "$(date -Is)" "$action" "$protocol" "$username" "${SUDO_USER:-root}" >> "$NEXORA_TUNNEL_ACCOUNTS_AUDIT"
}

account_get_row() {
  local protocol="$1" username="$2"
  awk -F '\t' -v p="$protocol" -v u="$username" '$1==p && $2==u {print; exit}' "$NEXORA_TUNNEL_ACCOUNTS_DB" 2>/dev/null
}

account_exists() {
  [[ -n "$(account_get_row "$1" "$2")" ]]
}

account_db_upsert() {
  local protocol="$1" username="$2" expires="$3" status="$4" max_sessions="$5" quota_mb="$6" speed_kbps="$7" tmp
  accounts_init
  backup_path "$NEXORA_TUNNEL_ACCOUNTS_DB"
  [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] && return 0
  tmp="$(mktemp "$(dirname "$NEXORA_TUNNEL_ACCOUNTS_DB")/.nexora-tunnel-accounts.XXXXXX")"
  awk -F '\t' -v p="$protocol" -v u="$username" 'BEGIN{OFS="\t"} /^#/ || !($1==p && $2==u) {print}' "$NEXORA_TUNNEL_ACCOUNTS_DB" > "$tmp"
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$protocol" "$username" "$expires" "$status" "$max_sessions" "$quota_mb" "$speed_kbps" >> "$tmp"
  chmod 600 "$tmp"
  account_atomic_install "$NEXORA_TUNNEL_ACCOUNTS_DB" "$tmp" account_validate_accounts_tsv
}

account_db_delete() {
  local protocol="$1" username="$2" tmp
  accounts_init
  backup_path "$NEXORA_TUNNEL_ACCOUNTS_DB"
  [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] && return 0
  tmp="$(mktemp "$(dirname "$NEXORA_TUNNEL_ACCOUNTS_DB")/.nexora-tunnel-accounts.XXXXXX")"
  awk -F '\t' -v p="$protocol" -v u="$username" 'BEGIN{OFS="\t"} /^#/ || !($1==p && $2==u) {print}' "$NEXORA_TUNNEL_ACCOUNTS_DB" > "$tmp"
  chmod 600 "$tmp"
  account_atomic_install "$NEXORA_TUNNEL_ACCOUNTS_DB" "$tmp" account_validate_accounts_tsv
}

account_lock() {
  ensure_dir 755 /run/lock
  exec 8>/run/lock/nexora-tunnel-accounts.lock
  flock -w 30 8 || die "No se pudo obtener el bloqueo de cuentas."
}

# ACC-H2: instalación atómica de un archivo de configuración o de cuentas.
# Uso: account_atomic_install <destino> <candidato> [validador...]
# El candidato debe existir (idealmente creado con mktemp en el MISMO
# directorio que el destino) y venir ya con el modo y propietario finales.
# El validador se invoca como: validador... <candidato>. Pasos: flock por
# archivo + validar + copiar el destino actual a <destino>.backup + mv
# atómico. Si algo falla, se restaura .backup y se informa; nunca se deja un
# archivo a medio escribir y el llamador NO debe reiniciar ningún servicio
# si esto devuelve distinto de cero. Restaurar a mano:
#   cp <destino>.backup <destino> && systemctl restart <servicio>
account_atomic_install() {
  local target="$1" candidate="$2"
  shift 2
  local lock_dir="${NEXORA_TUNNEL_ACCOUNT_CONFIG_LOCK_DIR:-/run/lock}"
  local lock_file
  [[ -f "$candidate" ]] || die "Candidato inexistente para $target."
  if [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]]; then
    log_dry "instalar $candidate en $target"
    rm -f "$candidate"
    return 0
  fi
  lock_file="$lock_dir/nexora-tunnel-$(printf '%s' "$target" | tr -c 'A-Za-z0-9' '_').lock"
  ensure_dir 755 "$lock_dir"
  exec 9>"$lock_file" || die "No se pudo abrir el bloqueo de $target."
  flock -w 30 9 || { exec 9>&-; die "No se pudo bloquear $target."; }
  if [[ $# -gt 0 ]]; then
    if ! "$@" "$candidate"; then
      rm -f "$candidate"
      exec 9>&-
      die "La validación del candidato para $target falló; se conserva la versión anterior."
    fi
  fi
  if [[ -e "$target" || -L "$target" ]]; then
    cp -p -- "$target" "$target.backup" || { rm -f "$candidate"; exec 9>&-; die "No se pudo guardar el respaldo .backup de $target."; }
  fi
  if ! mv -f -- "$candidate" "$target"; then
    if [[ -e "$target.backup" ]]; then cp -p -- "$target.backup" "$target" 2>/dev/null || true; fi
    rm -f "$candidate"
    exec 9>&-
    die "No se pudo instalar $target; se restauró la versión anterior (.backup)."
  fi
  exec 9>&-
}

# Validador para candidatos TSV de cuentas: cabecera opcional y 7 campos.
account_validate_accounts_tsv() {
  awk -F '\t' '!/^#/ && NF != 7 {exit 1}' "$1"
}

# Validador para candidatos TSV de límites: usuario<TAB>max (entero).
account_validate_limits_tsv() {
  awk -F '\t' 'NF != 2 || $1 == "" || $1 ~ /[[:space:]]/ || $2 !~ /^[0-9]+$/ {exit 1}' "$1"
}

# Validador para DBs de usuarios de 3 campos (usuario, secreto, expiración).
account_validate_userdb() {
  awk 'NF != 3 || $3 !~ /^[0-9]{4}-[0-9]{2}-[0-9]{2}$/ {exit 1}' "$1"
}

# ACC-H7: almacenes canónicos de límites por protocolo, uno por archivo TSV
# en /etc/nexora-tunnel, modo 600, formato usuario<TAB>max. Xray cubre
# vless/vmess/trojan juntos: Trojan vive en la configuración Xray (inbounds
# con tag trojan-ws, secreto en el campo password, DB /etc/xray/trojan.txt),
# así que comparte xray-limits.tsv y el conteo del log de acceso suma sus
# conexiones con las de VLESS/VMess. SSH conserva ssh-limits.tsv.
# Máximo predeterminado 1 para cuentas nuevas; create añade la fila y delete
# la quita. El límite de accounts.tsv sigue siendo solo de SSH (0 = no
# aplicado para el resto); el TSV del protocolo es la fuente del límite.
NEXORA_TUNNEL_LIMITS_DIR="${NEXORA_TUNNEL_LIMITS_DIR:-/etc/nexora-tunnel}"

account_limits_protocol() {
  case "$1" in
    vless|vmess|trojan|xray) printf '%s' xray ;;
    ssh|hysteria|hysteria2|zivpn) printf '%s' "$1" ;;
    *) return 1 ;;
  esac
}

# Nota de aplicación del límite, para mostrarla al operador sin prometer lo
# que no se aplica (ver REPORT.md: tabla de honestidad por protocolo).
account_limit_enforcement_note() {
  case "$1" in
    ssh) printf '%s' 'aplicado cada minuto (se matan con TERM las sesiones sobrantes más antiguas)' ;;
    xray) printf '%s' 'detección: se marca sobre el límite según el log de acceso (últimos 15 min); sin desconexión automática' ;;
    hysteria2) printf '%s' 'detección: se marca sobre el límite según la API de tráfico; la desconexión es manual (kick)' ;;
    hysteria|zivpn) printf '%s' 'sin fuente en vivo: el límite queda registrado pero no se aplica ni se detecta por usuario' ;;
    *) printf '%s' 'sin límite aplicable' ;;
  esac
}

account_limits_file() {
  printf '%s/%s-limits.tsv' "$NEXORA_TUNNEL_LIMITS_DIR" "$1"
}

account_limits_get() {
  local protocol="$1" username="$2" file
  file="$(account_limits_file "$protocol")"
  [[ -f "$file" ]] || return 0
  awk -F '\t' -v u="$username" '$1 == u {print $2; exit}' "$file" 2>/dev/null
}

# Límite efectivo de una cuenta: el de su TSV de protocolo, o 1
# (predeterminado) si la fila no existe (cuentas creadas antes de este cambio).
account_protocol_limit_get() {
  local protocol="$1" username="$2" store value
  store="$(account_limits_protocol "$protocol")" || return 1
  value="$(account_limits_get "$store" "$username")"
  [[ -n "$value" ]] || value=1
  printf '%s' "$value"
}

account_limits_upsert() {
  local protocol="$1" username="$2" max="$3" file tmp
  [[ "$max" =~ ^[0-9]+$ ]] || die "El límite debe ser un entero no negativo."
  file="$(account_limits_file "$protocol")"
  backup_path "$file"
  [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] && return 0
  ensure_dir 700 "$(dirname "$file")"
  [[ -f "$file" ]] || install -m 600 /dev/null "$file"
  tmp="$(mktemp "$(dirname "$file")/.nexora-tunnel-limits.XXXXXX")"
  awk -F '\t' -v u="$username" 'BEGIN{OFS="\t"} $1 != u {print}' "$file" > "$tmp"
  printf '%s\t%s\n' "$username" "$max" >> "$tmp"
  chmod 600 "$tmp"
  account_atomic_install "$file" "$tmp" account_validate_limits_tsv
}

# Crea la fila con el máximo predeterminado (1) solo si no existe.
account_limits_ensure() {
  local protocol="$1" username="$2" current
  current="$(account_limits_get "$protocol" "$username")"
  [[ -n "$current" ]] || account_limits_upsert "$protocol" "$username" 1
}

account_limits_remove() {
  local protocol="$1" username="$2" file tmp
  file="$(account_limits_file "$protocol")"
  [[ -f "$file" ]] || return 0
  backup_path "$file"
  [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] && return 0
  tmp="$(mktemp "$(dirname "$file")/.nexora-tunnel-limits.XXXXXX")"
  awk -F '\t' -v u="$username" 'BEGIN{OFS="\t"} $1 != u {print}' "$file" > "$tmp"
  chmod 600 "$tmp"
  account_atomic_install "$file" "$tmp" account_validate_limits_tsv
}

# Desconexión manual de un usuario Hysteria2 vía su API de tráfico
# (trafficStats). Es el camino manual del límite: el cron solo detecta y
# marca; el operador decide cuándo desconectar. Requiere que el módulo
# hysteria2 esté instalado con trafficStats (listen 127.0.0.1:10294).
account_hysteria2_kick() {
  local username="$1" secret api status
  account_validate_username "$username"
  secret="$(awk -F= '$1 == "NEXORA_TUNNEL_HYSTERIA2_TRAFFIC_SECRET" {gsub(/[\047\042]/, "", $2); print $2; exit}' "${NEXORA_TUNNEL_SECRETS_FILE:-/etc/nexora-tunnel/secrets.env}" 2>/dev/null || true)"
  [[ -n "$secret" ]] || die "La API de tráfico de Hysteria2 no está configurada (falta NEXORA_TUNNEL_HYSTERIA2_TRAFFIC_SECRET). Reinstala el módulo hysteria2."
  api="${NEXORA_TUNNEL_HYSTERIA2_TRAFFIC_API:-http://127.0.0.1:10294}"
  # INF-L2: el secreto nunca va en argv (visible con ps): se entrega a curl
  # por stdin con --config -, como en telegram_notify.
  status="$(printf 'header = "Authorization: %s"\ndata-binary = "[\"%s\"]"\n' "$secret" "$username" \
    | curl -fsS --config - --max-time 10 -o /dev/null -w '%{http_code}' -X POST "$api/kick" 2>/dev/null || true)"
  [[ "$status" == 200 ]] || die "La API de tráfico de Hysteria2 no aceptó el kick de $username (HTTP ${status:-sin respuesta})."
  log_info "Hysteria2: usuario $username desconectado vía API de tráfico."
  printf 'Usuario %s desconectado de Hysteria2.\n' "$username"
}

account_credential_file() {
  local protocol="$1" username="$2"
  printf '%s/%s/%s.env' "$NEXORA_TUNNEL_CREDENTIALS_DIR" "$protocol" "$username"
}

account_store_credential() {
  local protocol="$1" username="$2" secret="$3" expires="$4" path directory tmp
  path="$(account_credential_file "$protocol" "$username")"
  directory="$(dirname "$path")"
  ensure_dir 700 "$directory"
  backup_path "$path"
  [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] && return 0
  tmp="$(mktemp "$directory/.nexora-tunnel-credential.XXXXXX")"
  {
    printf 'ACCOUNT_PROTOCOL=%q\n' "$protocol"
    printf 'ACCOUNT_USERNAME=%q\n' "$username"
    printf 'ACCOUNT_SECRET=%q\n' "$secret"
    printf 'ACCOUNT_EXPIRES=%q\n' "$expires"
  } > "$tmp"
  chmod 600 "$tmp"
  validate_private_env_file "$tmp"
  account_atomic_install "$path" "$tmp"
}

account_load_credential() {
  local protocol="$1" username="$2" path
  path="$(account_credential_file "$protocol" "$username")"
  [[ -f "$path" ]] || die "No existe la credencial privada de $protocol/$username."
  validate_private_env_file "$path"
  unset ACCOUNT_PROTOCOL ACCOUNT_USERNAME ACCOUNT_SECRET ACCOUNT_EXPIRES
  # shellcheck disable=SC1090
  source "$path"
  [[ "$ACCOUNT_PROTOCOL" == "$protocol" && "$ACCOUNT_USERNAME" == "$username" && -n "$ACCOUNT_SECRET" ]] || die "El archivo de credencial no coincide con la cuenta."
}

account_delete_credential() {
  local path
  path="$(account_credential_file "$1" "$2")"
  backup_path "$path"
  [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] || rm -f "$path"
}

# Registro del monitor heredado de conexiones activas: un usuario por línea,
# modo 600. El monitor legado lee este archivo; el panel moderno es la única
# fuente que lo escribe. No se crea en ningún otro sitio.
NEXORA_TUNNEL_PANEL_SSH_REGISTRY="${NEXORA_TUNNEL_PANEL_SSH_REGISTRY:-/etc/nexora-tunnel/deekayvpn/ssh_accounts.txt}"

account_panel_registry_add() {
  local username="$1" tmp
  [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] && return 0
  ensure_dir 700 "$(dirname "$NEXORA_TUNNEL_PANEL_SSH_REGISTRY")"
  backup_path "$NEXORA_TUNNEL_PANEL_SSH_REGISTRY"
  [[ -f "$NEXORA_TUNNEL_PANEL_SSH_REGISTRY" ]] || install -m 600 /dev/null "$NEXORA_TUNNEL_PANEL_SSH_REGISTRY"
  grep -Fxq "$username" "$NEXORA_TUNNEL_PANEL_SSH_REGISTRY" 2>/dev/null && return 0
  tmp="$(mktemp "$(dirname "$NEXORA_TUNNEL_PANEL_SSH_REGISTRY")/.nexora-tunnel-ssh-registry.XXXXXX")"
  cat "$NEXORA_TUNNEL_PANEL_SSH_REGISTRY" > "$tmp"
  printf '%s\n' "$username" >> "$tmp"
  chmod 600 "$tmp"
  account_atomic_install "$NEXORA_TUNNEL_PANEL_SSH_REGISTRY" "$tmp"
}

account_panel_registry_remove() {
  local username="$1" tmp
  [[ -f "$NEXORA_TUNNEL_PANEL_SSH_REGISTRY" && "${NEXORA_TUNNEL_DRY_RUN:-0}" != 1 ]] || return 0
  backup_path "$NEXORA_TUNNEL_PANEL_SSH_REGISTRY"
  tmp="$(mktemp "$(dirname "$NEXORA_TUNNEL_PANEL_SSH_REGISTRY")/.nexora-tunnel-ssh-registry.XXXXXX")"
  grep -Fxv "$username" "$NEXORA_TUNNEL_PANEL_SSH_REGISTRY" > "$tmp" || true
  chmod 600 "$tmp"
  account_atomic_install "$NEXORA_TUNNEL_PANEL_SSH_REGISTRY" "$tmp"
}

# ACC-M6: registra un usuario del panel recién creado en created-users.manifest
# (mismo formato que ensure_system_user: USER|usuario|grupo_creado) para que
# el rollback de la transacción lo elimine si la creación falla después.
account_record_created_panel_user() {
  local username="$1" group_created="$2"
  [[ -n "${NEXORA_TUNNEL_TRANSACTION_DIR:-}" && "${NEXORA_TUNNEL_DRY_RUN:-0}" != 1 ]] || return 0
  printf 'USER|%s|%s\n' "$username" "$group_created" >> "$NEXORA_TUNNEL_TRANSACTION_DIR/created-users.manifest"
}

# ¿Existe el runtime de esta cuenta (usuario del SO, cliente Xray o línea en
# el DB del protocolo)? Lo usa nexora-tunnel-account repair para reconciliar el
# TSV con el estado real después de una creación interrumpida.
account_runtime_exists() {
  local protocol="$1" username="$2"
  case "$protocol" in
    ssh) id "$username" >/dev/null 2>&1 ;;
    vless|vmess|trojan)
      [[ -s /etc/xray/config.json ]] && jq -e --arg user "$username" \
        '.inbounds[]?.settings.clients[]? | select(.email == $user)' \
        /etc/xray/config.json >/dev/null 2>&1
      ;;
    hysteria)
      [[ -f /etc/hysteria1/users.txt ]] \
        && awk -v user="$username" '$1 == user {found=1; exit} END {exit !found}' /etc/hysteria1/users.txt
      ;;
    hysteria2)
      [[ -f /etc/hysteria2/users.txt ]] \
        && awk -v user="$username" '$1 == user {found=1; exit} END {exit !found}' /etc/hysteria2/users.txt
      ;;
    zivpn)
      [[ -f /etc/zivpn/users.txt ]] \
        && awk -v user="$username" '$1 == user {found=1; exit} END {exit !found}' /etc/zivpn/users.txt
      ;;
    *) return 1 ;;
  esac
}

xray_protocol_tags() {
  case "$1" in
    vless) printf '%s' '["vless-tls-dispatcher","vless-reality","vless-xhttp-reality","vless-tcp-http","vless-plain-public","vless-ws","vless-xhttp","vless-httpupgrade","vless-grpc"]' ;;
    vmess) printf '%s' '["vmess-tcp-http","vmess-ws","vmess-xhttp","vmess-httpupgrade","vmess-grpc"]' ;;
    trojan) printf '%s' '["trojan-ws"]' ;;
    *) return 1 ;;
  esac
}

# ACC-H6: account_xray_add y account_xray_remove_runtime viven UNA sola vez,
# en lib/account-runtime-guards.sh (que se carga después y ganaba siempre).
# No volver a definirlas aquí: el test tests/unit/test-account-single-definition.sh
# falla si alguna de ellas aparece en más de un archivo.

account_hysteria_add() {
  local username="$1" token="$2" expires="$3" tmp
  local users="${NEXORA_TUNNEL_HYSTERIA1_USERS:-/etc/hysteria1/users.txt}"
  local config="${NEXORA_TUNNEL_HYSTERIA1_CONFIG:-/etc/hysteria1/config.json}"
  [[ -s "$config" ]] || die "Hysteria v1 no está instalado."
  backup_paths "$users" "$config"
  [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] || {
    touch "$users"
    tmp="$(mktemp "$(dirname "$users")/.nexora-tunnel-users.XXXXXX")"
    awk -v user="$username" '$1 != user' "$users" > "$tmp"
    printf '%s %s %s\n' "$username" "$token" "$expires" >> "$tmp"
    chmod 600 "$tmp"
    account_atomic_install "$users" "$tmp" account_validate_userdb
    hysteria_rebuild_users "$config" "$users"
  }
  safe_restart_service nexora-tunnel-hysteria "/usr/local/bin/sing-box-nexora-tunnel check -c $config" \
    || { log_warn "Hysteria v1 no se reinició tras añadir $username; la configuración quedó instalada y validada. Revisa 'systemctl status nexora-tunnel-hysteria'."; return 1; }
}

account_hysteria_remove_runtime() {
  local username="$1" tmp
  local users="${NEXORA_TUNNEL_HYSTERIA1_USERS:-/etc/hysteria1/users.txt}"
  local config="${NEXORA_TUNNEL_HYSTERIA1_CONFIG:-/etc/hysteria1/config.json}"
  [[ -f "$users" ]] || return 0
  backup_paths "$users" "$config"
  [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] && return 0
  tmp="$(mktemp "$(dirname "$users")/.nexora-tunnel-users.XXXXXX")"
  awk -v user="$username" '$1 != user' "$users" > "$tmp"
  chmod 600 "$tmp"
  account_atomic_install "$users" "$tmp" account_validate_userdb
  hysteria_rebuild_users "$config" "$users"
  safe_restart_service nexora-tunnel-hysteria "/usr/local/bin/sing-box-nexora-tunnel check -c $config" \
    || { log_warn "Hysteria v1 no se reinició tras eliminar $username; la configuración quedó instalada y validada. Revisa 'systemctl status nexora-tunnel-hysteria'."; return 1; }
}

account_hysteria2_add() {
  local username="$1" token="$2" expires="$3" tmp
  local users="${NEXORA_TUNNEL_HYSTERIA2_USERS:-/etc/hysteria2/users.txt}"
  [[ -s "$users" ]] || die "Hysteria 2 no está instalado."
  backup_path "$users"
  [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] || {
    tmp="$(mktemp "$(dirname "$users")/.nexora-tunnel-users.XXXXXX")"
    awk -v user="$username" '$1 != user' "$users" > "$tmp"
    printf '%s %s %s\n' "$username" "$token" "$expires" >> "$tmp"
    chmod 640 "$tmp"
    chown root:nexora-tunnel-hysteria2 "$tmp" 2>/dev/null || true
    account_atomic_install "$users" "$tmp" account_validate_userdb
  }
}

account_hysteria2_remove_runtime() {
  local username="$1" tmp
  local users="${NEXORA_TUNNEL_HYSTERIA2_USERS:-/etc/hysteria2/users.txt}"
  [[ -f "$users" ]] || return 0
  backup_path "$users"
  [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] && return 0
  tmp="$(mktemp "$(dirname "$users")/.nexora-tunnel-users.XXXXXX")"
  awk -v user="$username" '$1 != user' "$users" > "$tmp"
  chmod 640 "$tmp"
  chown root:nexora-tunnel-hysteria2 "$tmp" 2>/dev/null || true
  account_atomic_install "$users" "$tmp" account_validate_userdb
}

account_zivpn_rebuild_config() {
  local config="${NEXORA_TUNNEL_ZIVPN_CONFIG:-/etc/zivpn/config.json}"
  local users="${NEXORA_TUNNEL_ZIVPN_USERS:-/etc/zivpn/users.txt}"
  [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] && return 0
  zivpn_rebuild_config_passwords "$config" "$users"
  safe_restart_service zivpn "jq empty $config" \
    || { log_warn "ZiVPN no se reinició tras actualizar la configuración; la configuración quedó instalada y validada. Revisa 'systemctl status zivpn'."; return 1; }
}

account_zivpn_add() {
  local username="$1" password="$2" expires="$3" tmp
  local users="${NEXORA_TUNNEL_ZIVPN_USERS:-/etc/zivpn/users.txt}"
  local config="${NEXORA_TUNNEL_ZIVPN_CONFIG:-/etc/zivpn/config.json}"
  [[ -s "$config" ]] || die "ZiVPN no está instalado."
  backup_paths "$users" "$config"
  [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] || {
    touch "$users"
    tmp="$(mktemp "$(dirname "$users")/.nexora-tunnel-users.XXXXXX")"
    awk -v user="$username" '$1 != user' "$users" > "$tmp"
    printf '%s %s %s\n' "$username" "$password" "$expires" >> "$tmp"
    chmod 600 "$tmp"
    account_atomic_install "$users" "$tmp" account_validate_userdb
  }
  account_zivpn_rebuild_config
}

account_zivpn_remove_runtime() {
  local username="$1" tmp
  local users="${NEXORA_TUNNEL_ZIVPN_USERS:-/etc/zivpn/users.txt}"
  local config="${NEXORA_TUNNEL_ZIVPN_CONFIG:-/etc/zivpn/config.json}"
  [[ -f "$users" ]] || return 0
  backup_paths "$users" "$config"
  [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] && return 0
  tmp="$(mktemp "$(dirname "$users")/.nexora-tunnel-users.XXXXXX")"
  awk -v user="$username" '$1 != user' "$users" > "$tmp"
  chmod 600 "$tmp"
  account_atomic_install "$users" "$tmp" account_validate_userdb
  account_zivpn_rebuild_config
}

account_ssh_add() {
  local username="$1" password="$2" expires="$3" max_sessions="$4" shell="${NEXORA_TUNNEL_SSH_ACCOUNT_SHELL:-/bin/false}"
  local group_created=0
  if id "$username" >/dev/null 2>&1; then
    # ACC-C2: un usuario del sistema que no es cuenta del panel nunca se toca:
    # ni usermod -U, ni chpasswd, ni expiración. La única excepción es una
    # cuenta que ya está en el TSV (p. ej. reanudar una cuenta suspendida cuyo
    # usuario del SO sigue existiendo): ahí sí se desbloquea y se fija la
    # expiración. Crear "ssh ubuntu" muere aquí.
    account_exists ssh "$username" || die "El usuario del sistema $username ya existe y no es una cuenta del panel."
    run_cmd usermod -U -e "$expires" "$username"
  else
    getent group "$username" >/dev/null 2>&1 || group_created=1
    run_cmd useradd --create-home --shell "$shell" --expiredate "$expires" "$username"
    # ACC-M6: el usuario del panel queda registrado para que el rollback de la
    # transacción lo elimine si la creación falla después de este punto.
    account_record_created_panel_user "$username" "$group_created"
  fi
  [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] || printf '%s:%s\n' "$username" "$password" | chpasswd
  account_limits_upsert ssh "$username" "$max_sessions"
  # Registro del monitor heredado (un usuario por línea, modo 600).
  account_panel_registry_add "$username"
}

account_runtime_add() {
  local protocol="$1" username="$2" secret="$3" expires="$4" max_sessions="$5"
  case "$protocol" in
    vless|vmess|trojan) account_xray_add "$protocol" "$username" "$secret" "$expires" ;;
    hysteria) account_hysteria_add "$username" "$secret" "$expires" ;;
    hysteria2) account_hysteria2_add "$username" "$secret" "$expires" ;;
    zivpn) account_zivpn_add "$username" "$secret" "$expires" ;;
    ssh) account_ssh_add "$username" "$secret" "$expires" "$max_sessions" ;;
  esac
}

account_runtime_remove() {
  local protocol="$1" username="$2"
  case "$protocol" in
    vless|vmess|trojan) account_xray_remove_runtime "$protocol" "$username" ;;
    hysteria) account_hysteria_remove_runtime "$username" ;;
    hysteria2) account_hysteria2_remove_runtime "$username" ;;
    zivpn) account_zivpn_remove_runtime "$username" ;;
    ssh)
      # ACC-H8: matar las sesiones existentes ANTES de bloquear. usermod -L
      # solo impide nuevos inicios con contraseña: no corta las sesiones ya
      # establecidas y no afecta al inicio con clave pública.
      if [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" != 1 ]]; then
        pkill -u "$username" 2>/dev/null || true
      fi
      run_cmd usermod -L "$username"
      ;;
  esac
}

# ACC-H6: account_create vive UNA sola vez, en lib/account-runtime-guards.sh
# (flujo interactivo de contraseña SSH + apertura de puertos de ingreso).
# No volver a definirla aquí: el test tests/unit/test-account-single-definition.sh
# falla si aparece en más de un archivo.

account_suspend() {
  local protocol="$1" username="$2" row expires status max_sessions quota speed
  require_root
  accounts_init
  account_validate_protocol "$protocol"
  account_lock
  row="$(account_get_row "$protocol" "$username")"
  [[ -n "$row" ]] || die "Cuenta no registrada."
  IFS=$'\t' read -r _ _ expires status max_sessions quota speed <<< "$row"
  [[ "$status" != suspended ]] || return 0
  account_load_credential "$protocol" "$username"
  account_runtime_remove "$protocol" "$username"
  account_db_upsert "$protocol" "$username" "$expires" suspended "$max_sessions" "$quota" "$speed"
  account_audit suspend "$protocol" "$username"
}

account_resume() {
  local protocol="$1" username="$2" row expires status max_sessions quota speed
  require_root
  accounts_init
  account_validate_protocol "$protocol"
  account_lock
  row="$(account_get_row "$protocol" "$username")"
  [[ -n "$row" ]] || die "Cuenta no registrada."
  IFS=$'\t' read -r _ _ expires status max_sessions quota speed <<< "$row"
  [[ "$status" == suspended ]] || die "La cuenta no está suspendida."
  [[ "$expires" > "$(date +%Y-%m-%d)" || "$expires" == "$(date +%Y-%m-%d)" ]] || die "La cuenta está expirada; renuévala antes de reanudar."
  account_load_credential "$protocol" "$username"
  account_runtime_add "$protocol" "$username" "$ACCOUNT_SECRET" "$expires" "$max_sessions"
  account_limits_ensure "$(account_limits_protocol "$protocol")" "$username"
  account_db_upsert "$protocol" "$username" "$expires" active "$max_sessions" "$quota" "$speed"
  account_audit resume "$protocol" "$username"
}

account_delete() {
  local protocol="$1" username="$2" row status
  require_root
  accounts_init
  account_validate_protocol "$protocol"
  account_lock
  row="$(account_get_row "$protocol" "$username")"
  [[ -n "$row" ]] || die "Cuenta no registrada."
  status="$(awk -F '\t' '{print $4}' <<< "$row")"
  if [[ "$protocol" == ssh ]]; then
    # ACC-C2: solo se toca un usuario del sistema que es cuenta del panel (la
    # fila TSV existe, verificada arriba). ACC-H8: matar sus sesiones antes
    # de borrarlo y comprobar el resultado de userdel en lugar de ignorarlo
    # con `|| true`: si el usuario del SO sigue existiendo, no se informa
    # éxito ni se borran credencial y fila.
    if id "$username" >/dev/null 2>&1; then
      if [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" != 1 ]]; then
        pkill -u "$username" 2>/dev/null || true
      fi
      if ! run_cmd userdel -r "$username"; then
        die "No se pudo eliminar el usuario del sistema $username; la cuenta del panel se conserva."
      fi
      if [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" != 1 ]] && id "$username" >/dev/null 2>&1; then
        die "El usuario del sistema $username sigue existiendo después de userdel; la cuenta del panel se conserva."
      fi
    fi
    account_panel_registry_remove "$username"
  else
    [[ "$status" == suspended ]] || account_runtime_remove "$protocol" "$username"
  fi
  account_limits_remove "$(account_limits_protocol "$protocol")" "$username"
  account_delete_credential "$protocol" "$username"
  account_db_delete "$protocol" "$username"
  account_audit delete "$protocol" "$username"
}

# Añade o reemplaza la línea de un usuario en una DB de 3 campos
# (usuario, secreto, expiración), con respaldo + escritura atómica.
account_userdb_upsert() {
  local file="$1" username="$2" secret="$3" expires="$4" tmp
  [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] && return 0
  backup_path "$file"
  touch "$file"
  tmp="$(mktemp "$(dirname "$file")/.nexora-tunnel-userdb.XXXXXX")"
  awk -v user="$username" '$1 != user' "$file" > "$tmp"
  printf '%s %s %s\n' "$username" "$secret" "$expires" >> "$tmp"
  chmod "$(stat -c '%a' "$file")" "$tmp"
  chown "$(stat -c '%U:%G' "$file")" "$tmp" 2>/dev/null || true
  account_atomic_install "$file" "$tmp" account_validate_userdb
}

# Elimina la línea de un usuario de una DB de 3 campos, atómicamente.
account_userdb_remove() {
  local file="$1" username="$2" tmp
  [[ -f "$file" && "${NEXORA_TUNNEL_DRY_RUN:-0}" != 1 ]] || return 0
  backup_path "$file"
  tmp="$(mktemp "$(dirname "$file")/.nexora-tunnel-userdb.XXXXXX")"
  awk -v user="$username" '$1 != user' "$file" > "$tmp"
  chmod "$(stat -c '%a' "$file")" "$tmp"
  chown "$(stat -c '%U:%G' "$file")" "$tmp" 2>/dev/null || true
  account_atomic_install "$file" "$tmp" account_validate_userdb
}

# Actualiza la expiración en la DB de 3 campos del protocolo, con respaldo
# de transacción + escritura atómica (antes era sed -i sin respaldo).
account_userdb_set_expiry() {
  local file="$1" username="$2" expires="$3" tmp
  [[ -f "$file" && "${NEXORA_TUNNEL_DRY_RUN:-0}" != 1 ]] || return 0
  backup_path "$file"
  tmp="$(mktemp "$(dirname "$file")/.nexora-tunnel-expiry.XXXXXX")"
  awk -v user="$username" -v expiry="$expires" '$1 == user {$3 = expiry} {print}' "$file" > "$tmp"
  chmod "$(stat -c '%a' "$file")" "$tmp"
  # El candidato hereda el propietario:grupo del archivo vivo (p. ej.
  # hysteria2 users.txt es root:nexora-tunnel-hysteria2 640; un root:root 640
  # dejaría al servicio sin lectura).
  chown "$(stat -c '%U:%G' "$file")" "$tmp" 2>/dev/null || true
  account_atomic_install "$file" "$tmp" account_validate_userdb
}

account_update_runtime_expiry() {
  local protocol="$1" username="$2" expires="$3"
  case "$protocol" in
    ssh) run_cmd chage -E "$expires" "$username" ;;
    vless|vmess|trojan)
      account_userdb_set_expiry "$(dirname "${NEXORA_TUNNEL_XRAY_CONFIG:-/etc/xray/config.json}")/${protocol}.txt" "$username" "$expires"
      ;;
    hysteria)
      account_userdb_set_expiry "${NEXORA_TUNNEL_HYSTERIA1_USERS:-/etc/hysteria1/users.txt}" "$username" "$expires"
      ;;
    hysteria2)
      account_userdb_set_expiry "${NEXORA_TUNNEL_HYSTERIA2_USERS:-/etc/hysteria2/users.txt}" "$username" "$expires"
      ;;
    zivpn)
      account_userdb_set_expiry "${NEXORA_TUNNEL_ZIVPN_USERS:-/etc/zivpn/users.txt}" "$username" "$expires"
      ;;
  esac
}

account_renew() {
  local protocol="$1" username="$2" expires="$3" row status max_sessions quota speed current_expires today
  require_root
  accounts_init
  account_validate_protocol "$protocol"
  account_validate_date "$expires"
  account_lock
  row="$(account_get_row "$protocol" "$username")"
  [[ -n "$row" ]] || die "Cuenta no registrada."
  IFS=$'\t' read -r _ _ current_expires status max_sessions quota speed <<< "$row"
  # ACC-M8: una renovación debe dejar la cuenta vigente. La fecha nueva tiene
  # que ser estrictamente posterior a hoy y posterior a la expiración actual:
  # renovar a una fecha pasada (o anterior) acortaría o expiraría la cuenta de
  # inmediato y se auditaría como renovación.
  today="$(date +%Y-%m-%d)"
  [[ "$expires" > "$today" ]] || die "La nueva expiración debe ser posterior a hoy ($today)."
  [[ "$expires" > "$current_expires" ]] || die "La nueva expiración debe ser posterior a la actual ($current_expires)."
  account_load_credential "$protocol" "$username"
  account_store_credential "$protocol" "$username" "$ACCOUNT_SECRET" "$expires"
  account_db_upsert "$protocol" "$username" "$expires" "$status" "$max_sessions" "$quota" "$speed"
  # En una cuenta suspendida solo se actualizan TSV y credencial; el runtime
  # no se toca porque no tiene runtime activo. account_resume vuelve a añadir
  # el runtime desde la expiración guardada, así que la renovación no se pierde.
  [[ "$status" == active ]] && account_update_runtime_expiry "$protocol" "$username" "$expires"
  account_audit renew "$protocol" "$username"
}

# Listado: protocolo, usuario, expiración y estado. No muestra credenciales
# porque es un resumen (no es ocultación: la credencial se consulta con
# `nexora-tunnel-account show`, que la muestra en claro, y al crearla se muestra
# una sola vez). ACC-L3 (ocultar contraseñas en listados) fue CANCELADO por
# Pedro 2026-12-01: en el menú/panel nunca se oculta nada; las contraseñas se
# escriben visibles y se muestran en los listados que las incluyen.
account_list() {
  accounts_init
  [[ -s "$NEXORA_TUNNEL_ACCOUNTS_DB" ]] || return 0
  printf '%-10s %-32s %-12s %s\n' PROTOCOLO USUARIO EXPIRA ESTADO
  awk -F '\t' '!/^#/ && NF >= 4 {printf "%-10s %-32s %-12s %s\n", $1, $2, $3, $4}' "$NEXORA_TUNNEL_ACCOUNTS_DB"
}

# ACC-M6: reconcilia el TSV con el runtime. Cubre los huérfanos que deja una
# creación interrumpida entre la fila "creating" y el cambio a "active", y las
# credenciales del panel sin fila TSV:
#   - fila "creating" con runtime vivo -> se marca activa;
#   - fila "creating" sin runtime -> se borran credencial y fila (y el usuario
#     del SO si lo creó el panel, verificado por su credencial);
#   - credencial del panel sin fila TSV -> se quita su runtime huérfano y la
#     credencial;
#   - límite sin fila TSV -> se elimina de su TSV de protocolo;
#   - cuenta activa sin fila de límite -> se crea con el máximo
#     predeterminado (1) en su TSV de protocolo.
account_repair() {
  require_root
  accounts_init
  account_lock
  local row protocol username expires status max_sessions quota speed
  local rows=() cred_file cred_protocol cred_username limit_rows=() limit_user
  local repaired=0
  mapfile -t rows < <(awk -F '\t' '!/^#/ && NF >= 7 {print}' "$NEXORA_TUNNEL_ACCOUNTS_DB" 2>/dev/null)
  for row in "${rows[@]}"; do
    IFS=$'\t' read -r protocol username expires status max_sessions quota speed <<< "$row"
    [[ "$status" == creating ]] || continue
    if account_runtime_exists "$protocol" "$username" \
      && [[ -f "$(account_credential_file "$protocol" "$username")" ]]; then
      account_db_upsert "$protocol" "$username" "$expires" active "$max_sessions" "$quota" "$speed"
      log_info "repair: $protocol/$username tenía runtime vivo; marcada activa."
    else
      if account_runtime_exists "$protocol" "$username"; then
        account_runtime_remove "$protocol" "$username" \
          || log_warn "repair: no se pudo quitar el runtime de $protocol/$username."
      fi
      if [[ "$protocol" == ssh ]] && id "$username" >/dev/null 2>&1 \
        && [[ -f "$(account_credential_file ssh "$username")" ]]; then
        pkill -u "$username" 2>/dev/null || true
        userdel -r "$username" 2>/dev/null || log_warn "repair: no se pudo eliminar el usuario $username."
        account_panel_registry_remove "$username"
      fi
      account_delete_credential "$protocol" "$username"
      account_db_delete "$protocol" "$username"
      log_info "repair: $protocol/$username no tenía runtime completo; eliminada la fila 'creating'."
    fi
    repaired=$((repaired + 1))
  done
  while IFS= read -r -d '' cred_file; do
    cred_protocol="$(basename "$(dirname "$cred_file")")"
    cred_username="$(basename "$cred_file" .env)"
    account_exists "$cred_protocol" "$cred_username" && continue
    if account_runtime_exists "$cred_protocol" "$cred_username"; then
      account_runtime_remove "$cred_protocol" "$cred_username" \
        || log_warn "repair: no se pudo quitar el runtime de $cred_protocol/$cred_username."
    fi
    if [[ "$cred_protocol" == ssh ]] && id "$cred_username" >/dev/null 2>&1; then
      pkill -u "$cred_username" 2>/dev/null || true
      userdel -r "$cred_username" 2>/dev/null || log_warn "repair: no se pudo eliminar el usuario $cred_username."
      account_panel_registry_remove "$cred_username"
    fi
    account_delete_credential "$cred_protocol" "$cred_username"
    log_info "repair: credencial huérfana $cred_protocol/$cred_username eliminada."
    repaired=$((repaired + 1))
  done < <(find "$NEXORA_TUNNEL_CREDENTIALS_DIR" -mindepth 2 -maxdepth 2 -type f -name '*.env' -print0 2>/dev/null)
  # Límites huérfanos (sin fila TSV) en cualquier protocolo -> se eliminan.
  # Filas de límite que faltan para cuentas activas (creadas antes de los
  # TSV por protocolo) -> se crean con el máximo predeterminado (1).
  for store in ssh xray hysteria hysteria2 zivpn; do
    local limits_file
    limits_file="$(account_limits_file "$store")"
    if [[ -f "$limits_file" ]]; then
      mapfile -t limit_rows < "$limits_file"
      for row in "${limit_rows[@]}"; do
        IFS=$'\t ' read -r limit_user _ <<< "$row"
        [[ -n "$limit_user" && "$limit_user" != \#* ]] || continue
        case "$store" in
          ssh) account_exists ssh "$limit_user" && continue ;;
          xray) (account_exists vless "$limit_user" || account_exists vmess "$limit_user" || account_exists trojan "$limit_user") && continue ;;
          *) account_exists "$store" "$limit_user" && continue ;;
        esac
        account_limits_remove "$store" "$limit_user"
        log_info "repair: límite $store huérfano de $limit_user eliminado."
        repaired=$((repaired + 1))
      done
    fi
  done
  for row in "${rows[@]}"; do
    IFS=$'\t' read -r protocol username expires status max_sessions quota speed <<< "$row"
    [[ "$status" == active ]] || continue
    account_limits_ensure "$(account_limits_protocol "$protocol")" "$username"
  done
  account_audit repair all "-"
  printf 'Reparación completada: %s acciones.\n' "$repaired"
}
