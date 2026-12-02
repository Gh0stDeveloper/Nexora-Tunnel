#!/usr/bin/env bash
[[ -n "${NEXORA_TUNNEL_ACCOUNT_RUNTIME_GUARDS_LOADED:-}" ]] && return 0
NEXORA_TUNNEL_ACCOUNT_RUNTIME_GUARDS_LOADED=1

account_xray_temp_file() {
  # ACC-H2: el candidato vive en el MISMO directorio que el destino para
  # que el mv final sea atómico (mismo sistema de archivos). Si ese
  # directorio no existe (p. ej. Xray aún no instalado), se usa /tmp: el
  # llamador muere antes de usar el archivo si no hay config que modificar.
  local dir="${TMPDIR:-/tmp}"
  [[ -d "$(dirname "${1:-/etc/xray/config.json}")" ]] \
    && dir="$(dirname "${1:-/etc/xray/config.json}")"
  mktemp "$dir/.nexora-tunnel-xray-account.XXXXXX.json"
}

account_validate_ssh_password() {
  local password="$1" length=${#1}
  ((length >= 4 && length <= 64)) \
    || die "La contraseña SSH debe contener entre 4 y 64 caracteres."
  [[ "$password" != *:* && "$password" != *@* ]] \
    || die "La contraseña SSH no puede contener ':' ni '@' porque se entrega también en formato HOST:PUERTO@USUARIO:CONTRASEÑA."
  [[ ! "$password" =~ [[:space:]] ]] \
    || die "La contraseña SSH no puede contener espacios, tabulaciones ni saltos de línea."
  [[ "$password" =~ ^[[:graph:]]+$ ]] \
    || die "La contraseña SSH contiene caracteres de control no permitidos."
}

account_read_ssh_password() {
  local password="${NEXORA_TUNNEL_ACCOUNT_SECRET:-}" confirmation=''

  if [[ -n "$password" ]]; then
    account_validate_ssh_password "$password"
    printf '%s' "$password"
    return 0
  fi

  [[ -r /dev/tty && -w /dev/tty ]] \
    || die "No existe una terminal interactiva para introducir la contraseña SSH. Define NEXORA_TUNNEL_ACCOUNT_SECRET para uso automatizado."

  while true; do
    printf 'Contraseña SSH (visible): ' > /dev/tty
    IFS= read -r password < /dev/tty \
      || die "No se pudo leer la contraseña SSH desde la terminal."

    if (( ${#password} < 4 || ${#password} > 64 )) \
      || [[ "$password" == *:* || "$password" == *@* || "$password" =~ [[:space:]] || ! "$password" =~ ^[[:graph:]]+$ ]]; then
      printf 'Contraseña inválida. Usa entre 4 y 64 caracteres visibles, sin espacios, dos puntos ni @.\n' > /dev/tty
      password=''
      continue
    fi

    printf 'Confirmar contraseña: ' > /dev/tty
    IFS= read -r confirmation < /dev/tty \
      || die "No se pudo confirmar la contraseña SSH."

    if [[ "$password" != "$confirmation" ]]; then
      printf 'Las contraseñas no coinciden. Intenta nuevamente.\n' > /dev/tty
      password=''
      confirmation=''
      continue
    fi

    printf 'Contraseña confirmada correctamente.\n' > /dev/tty
    printf '%s' "$password"
    return 0
  done
}

account_ensure_ssh_ingress() {
  local port
  for port in 22 299 443 4443 25 80 2082 2086 8080 8880 10080; do
    firewall_open_port tcp "$port" 0.0.0.0/0
  done
}

account_create() {
  local protocol="$1" username="$2" expires="$3"
  local max_sessions="${4:-1}" quota_mb="${5:-0}" speed_kbps="${6:-0}" secret

  require_root
  accounts_init
  account_validate_protocol "$protocol"
  account_validate_username "$username"
  account_validate_date "$expires"
  # ACC-H7: la columna max_sessions de accounts.tsv solo se aplica a SSH.
  # Para cualquier otro protocolo se guarda 0 (sin límite / no aplicado),
  # aunque el operador pase otro valor: ningún componente lo aplica y no debe
  # prometerse. El límite por protocolo vive en su propio TSV
  # (/etc/nexora-tunnel/<protocolo>-limits.tsv, xray para vless/vmess/trojan):
  # el valor pedido por el operador (predeterminado 1) se guarda ahí y es lo
  # que el monitor y los detectores consultan.
  local requested_max="$max_sessions"
  if [[ "$protocol" != ssh ]]; then
    max_sessions=0
  fi
  account_validate_limits "$max_sessions" "$quota_mb" "$speed_kbps"
  account_lock
  account_exists "$protocol" "$username" && die "La cuenta ya existe."

  case "$protocol" in
    ssh)
      secret="$(account_read_ssh_password)"
      ;;
    vless|vmess)
      secret="$(cat /proc/sys/kernel/random/uuid)"
      ;;
    *)
      secret="$(random_secret 32)"
      ;;
  esac

  # ACC-M6: la fila TSV se escribe PRIMERO con estado "creating" y solo se
  # cambia a "active" cuando credencial y runtime ya existen. Si el proceso
  # muere en medio, no quedan huérfanos invisibles: `nexora-tunnel-account repair`
  # reconcilia las filas "creating" y las credenciales sin fila. El usuario
  # SSH del panel queda además en created-users.manifest (account_ssh_add)
  # para que el rollback de la transacción lo elimine.
  account_db_upsert "$protocol" "$username" "$expires" creating "$max_sessions" "$quota_mb" "$speed_kbps"
  account_store_credential "$protocol" "$username" "$secret" "$expires"
  account_runtime_add "$protocol" "$username" "$secret" "$expires" "$max_sessions"
  # Fila de límite del protocolo (predeterminado 1; en SSH ya la escribió
  # account_ssh_add con el mismo valor, así que aquí solo se asegura).
  if [[ "$protocol" == ssh ]]; then
    account_limits_ensure ssh "$username"
  else
    account_limits_upsert "$(account_limits_protocol "$protocol")" "$username" "${requested_max:-1}"
  fi
  if [[ "$protocol" == ssh ]]; then
    account_ensure_ssh_ingress
  fi
  account_db_upsert "$protocol" "$username" "$expires" active "$max_sessions" "$quota_mb" "$speed_kbps"
  account_audit create "$protocol" "$username"
  printf 'Cuenta %s/%s creada correctamente. Expira: %s.\n' "$protocol" "$username" "$expires"
  # ACC-L3: la credencial generada (no SSH) se muestra UNA sola vez aquí, en
  # la creación, porque el operador la necesita para entregarla. Nunca aparece
  # en el listado (account_list solo muestra protocolo, usuario, expiración y
  # estado); para consultarla después existe `nexora-tunnel-account show`.
  if [[ "$protocol" != ssh ]]; then
    printf 'Credencial (se muestra una sola vez; guárdala ahora): %s\n' "$secret"
  fi
}

account_xray_add() {
  local protocol="$1" username="$2" secret="$3" expires="$4" config="${NEXORA_TUNNEL_XRAY_CONFIG:-/etc/xray/config.json}" tags tmp
  local xray_bin="${NEXORA_TUNNEL_XRAY_BIN:-/usr/local/bin/xray}"
  [[ -s "$config" && -x "$xray_bin" ]] || die "Xray no está instalado."
  tags="$(xray_protocol_tags "$protocol")" || die "Protocolo Xray inválido."
  local db_dir
  db_dir="$(dirname "$config")"
  backup_paths "$config" "$db_dir/${protocol}.txt"
  tmp="$(account_xray_temp_file "$config")"
  if [[ "$protocol" == trojan ]]; then
    jq --arg secret "$secret" --arg user "$username" --argjson tags "$tags" '
      (.inbounds[] | select(.tag as $tag | $tags | index($tag)) | .settings.clients) |=
        ([.[] | select(.email != $user)] + [{"password":$secret,"email":$user}])
    ' "$config" > "$tmp"
  elif [[ "$protocol" == vmess ]]; then
    jq --arg secret "$secret" --arg user "$username" --argjson tags "$tags" '
      (.inbounds[] | select(.tag as $tag | $tags | index($tag)) | .settings.clients) |=
        ([.[] | select(.email != $user)] + [{"id":$secret,"alterId":0,"email":$user}])
    ' "$config" > "$tmp"
  else
    jq --arg secret "$secret" --arg user "$username" --argjson tags "$tags" '
      (.inbounds[] | select(.tag as $tag | $tags | index($tag)) | .settings.clients) |=
        ([.[] | select(.email != $user)] + [{"id":$secret,"email":$user}])
    ' "$config" > "$tmp"
  fi
  # ACC-H2: el candidato se valida (xray run -test) y se instala de forma
  # atómica con .backup; si la validación falla, la configuración anterior
  # queda intacta y no se reinicia nada. ACC-L4: Xray-core v26.3.27 (versión
  # fijada en modules/xray.sh) NO soporta recarga de configuración: su
  # main/run.go solo atiende SIGINT y SIGTERM, sin manejador de SIGHUP, y la
  # unidad xray.service no tiene ExecReload; por eso se sigue reiniciando
  # (con aviso si el reinicio falla), nunca recargando.
  chmod 600 "$tmp"
  account_atomic_install "$config" "$tmp" "$xray_bin" run -test -config
  account_userdb_upsert "$db_dir/${protocol}.txt" "$username" "$secret" "$expires"
  safe_restart_service xray "$xray_bin run -test -config $config" \
    || { log_warn "Xray no se reinició tras añadir $protocol/$username; la configuración quedó instalada y validada. Revisa 'systemctl status xray'."; return 1; }
}

account_xray_remove_runtime() {
  local protocol="$1" username="$2" config="${NEXORA_TUNNEL_XRAY_CONFIG:-/etc/xray/config.json}" tags tmp
  local xray_bin="${NEXORA_TUNNEL_XRAY_BIN:-/usr/local/bin/xray}"
  [[ -s "$config" ]] || return 0
  tags="$(xray_protocol_tags "$protocol")" || die "Protocolo Xray inválido."
  local db_dir
  db_dir="$(dirname "$config")"
  backup_paths "$config" "$db_dir/${protocol}.txt"
  tmp="$(account_xray_temp_file "$config")"
  jq --arg user "$username" --argjson tags "$tags" '
    (.inbounds[] | select(.tag as $tag | $tags | index($tag)) | .settings.clients) |= map(select(.email != $user))
  ' "$config" > "$tmp"
  # ACC-H2/ACC-L4: como en account_xray_add (validar + atómico + .backup;
  # reinicio porque Xray no soporta recarga; aviso si el reinicio falla).
  chmod 600 "$tmp"
  account_atomic_install "$config" "$tmp" "$xray_bin" run -test -config
  account_userdb_remove "$db_dir/${protocol}.txt" "$username"
  safe_restart_service xray "$xray_bin run -test -config $config" \
    || { log_warn "Xray no se reinició tras eliminar $protocol/$username; la configuración quedó instalada y validada. Revisa 'systemctl status xray'."; return 1; }
}
