# menu-snippet.sh — Protocolos nicho (MTProto / NaïveProxy / Snell / Brook)
# =====================================================================
# NO es un archivo instalable por sí mismo: es el código EXACTO a
# insertar en legacy/menu/menu.sh, bloque por bloque, en los anclajes
# indicados en cada cabecera de sección. Tras aplicar el snippet hay
# que recalcular el hash de menu/menu.sh en legacy/manifest.sha256 y
# añadir las líneas 66-69 a tests/unit/legacy-module-anchors.tsv.
# Reglas respetadas: contraseñas siempre visibles (regla de Pedro),
# credenciales en modo 600, bloqueos nexora_tunnel_lock_acquire y respaldo
# previo (backup_snapshot_quiet) como el resto de protocolos.
# Este archivo es bash -n válido por sí solo (las funciones referencian
# ayudantes de menu.sh que solo existen en tiempo de ejecución).
#
# SECCIÓN A — Globales. Ancla: justo después de la línea
#   ZIVPN_USER_DB="/etc/zivpn/users.txt"
# =====================================================================
MTPROTO_SECRET_FILE="/etc/mtproto/secret.txt"
MTPROTO_PORT="8444"
NAIVE_USER_DB="/etc/naiveproxy/users.txt"
NAIVE_CONFIG="/etc/naiveproxy/Caddyfile"
NAIVE_PROBE_FILE="/etc/naiveproxy/probe.txt"
NAIVE_PORT="8445"
SNELL_CONFIG="/etc/snell/snell-server.conf"
SNELL_PORT="8446"
BROOK_USER_DB="/etc/brook/users.txt"
BROOK_PORT="9999"
touch "$NAIVE_USER_DB" 2>/dev/null || true
touch "$BROOK_USER_DB" 2>/dev/null || true

# =====================================================================
# SECCIÓN B — Funciones de gestión. Ancla: justo antes de la línea
#   # --- XRAY MANAGEMENT FUNCTIONS ---
# =====================================================================
# --- MTPROTO MANAGEMENT FUNCTIONS ---
# MTProto no tiene cuentas por usuario: un solo secreto compartido.
print_mtproto_link() {
  local secret="$1"
  echo "tg://proxy?server=${DOMAIN}&port=${MTPROTO_PORT}&secret=${secret}"
}

show_mtproto() {
  local secret=""
  clear
  echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}"
  echo -e "                 ${BOLD}ENLACE Y SECRETO MTPROTO${NC}"
  echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}"
  [[ -s "$MTPROTO_SECRET_FILE" ]] || { echo -e "${RED}MTProto no está instalado o no tiene secreto.${NC}"; pause_return; return; }
  secret="$(cat "$MTPROTO_SECRET_FILE")"
  echo -e " Servidor: ${YELLOW}${DOMAIN}:${MTPROTO_PORT}${NC}"
  echo -e " Secreto (visible): ${YELLOW}${secret}${NC}"
  echo
  print_mtproto_link "$secret"
  echo -e "\n${YELLOW}MTProto no tiene cuentas por usuario: quien tenga el enlace puede usar el proxy.${NC}"
  pause_return
}

regenerate_mtproto() {
  local new_secret=""
  clear
  echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}"
  echo -e "                 ${BOLD}REGENERAR SECRETO MTPROTO${NC}"
  echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}"
  echo -e "${YELLOW}El secreto anterior dejará de funcionar de inmediato.${NC}"
  read -rp "¿Regenerar el secreto MTProto? [y/N]: " _ans
  [[ "$_ans" =~ ^[Yy]$ ]] || { echo "Acción cancelada."; pause_return; return; }
  command -v mtg >/dev/null 2>&1 || { echo -e "${RED}El binario mtg no está instalado.${NC}"; pause_return; return; }
  new_secret="$(mtg generate-secret --hex "$DOMAIN" 2>/dev/null)" || { echo -e "${RED}Error: no se pudo generar el secreto.${NC}"; pause_return; return; }
  [[ -n "$new_secret" ]] || { echo -e "${RED}Error: mtg devolvió un secreto vacío.${NC}"; pause_return; return; }
  nexora_tunnel_lock_acquire /run/lock/mtproto-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de MTProto.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  printf '%s\n' "$new_secret" > "$MTPROTO_SECRET_FILE" || { echo -e "${RED}Error: no se pudo guardar el secreto.${NC}"; pause_return; return; }
  chmod 600 "$MTPROTO_SECRET_FILE" 2>/dev/null || true
  systemctl restart mtproto.service 2>/dev/null || echo -e "${YELLOW}Advertencia: no se pudo reiniciar mtproto; el secreto quedó guardado pero el servicio no lo ha cargado.${NC}"
  echo -e "\n${GREEN}✔ Secreto MTProto regenerado.${NC}"
  echo -e " Secreto nuevo (visible): ${YELLOW}${new_secret}${NC}"
  echo
  print_mtproto_link "$new_secret"
  pause_return
}

# --- NAÏVEPROXY MANAGEMENT FUNCTIONS ---
rebuild_naiveproxy_caddyfile() {
  # Regenera el Caddyfile desde users.txt (un basic_auth por usuario) y
  # lo valida con `caddy validate` antes de instalarlo. Devuelve 1 y
  # conserva el Caddyfile anterior si la validación falla.
  local _tmp="" _probe="" _u="" _p=""
  [[ -s "$NAIVE_USER_DB" ]] || { echo "NaïveProxy necesita al menos un usuario." >&2; return 1; }
  [[ -s "$NAIVE_PROBE_FILE" ]] || { echo "Falta el dominio señuelo de NaïveProxy ($NAIVE_PROBE_FILE)." >&2; return 1; }
  command -v caddy-naive >/dev/null 2>&1 || { echo "El binario caddy-naive no está instalado." >&2; return 1; }
  _tmp=$(mktemp "${NAIVE_CONFIG}.XXXXXX") || return 1
  _probe="$(cat "$NAIVE_PROBE_FILE")"
  {
    printf '{\n\tadmin off\n\tauto_https off\n}\n'
    printf ':%s {\n' "$NAIVE_PORT"
    printf '\ttls /etc/xray/xray.crt /etc/xray/xray.key\n'
    printf '\troute {\n'
    printf '\t\tforward_proxy {\n'
    while read -r _u _p _exp; do
      [[ -n "$_u" && -n "$_p" ]] || continue
      printf '\t\t\tbasic_auth %s %s\n' "$_u" "$_p"
    done < "$NAIVE_USER_DB"
    printf '\t\t\thide_ip\n'
    printf '\t\t\thide_via\n'
    printf '\t\t\tprobe_resistance %s\n' "$_probe"
    printf '\t\t}\n'
    printf '\t\tfile_server {\n'
    printf '\t\t\troot /var/www/naiveproxy\n'
    printf '\t\t}\n'
    printf '\t}\n'
    printf '}\n'
  } > "$_tmp"
  if caddy-naive validate --config "$_tmp" --adapter caddyfile >/dev/null 2>&1; then
    cp -p "$NAIVE_CONFIG" "$NAIVE_CONFIG.backup" 2>/dev/null || true
    if mv -f "$_tmp" "$NAIVE_CONFIG" 2>/dev/null; then
      chmod 600 "$NAIVE_CONFIG" 2>/dev/null || true
      return 0
    fi
    cp -p "$NAIVE_CONFIG.backup" "$NAIVE_CONFIG" 2>/dev/null || true
  else
    rm -f "$_tmp"
    echo "El Caddyfile generado no valida; se conserva el anterior." >&2
  fi
  return 1
}

add_naiveproxy() {
  local new_user new_pass days exp_date _snap
  echo -e "\n${YELLOW}AGREGAR CUENTA NAÏVEPROXY${NC}"
  read -rp " Usuario: " new_user
  if ! valid_username "$new_user"; then echo -e "${RED}Error: usuario inválido (3-32 caracteres, letra inicial, letras/números/_/./-).${NC}"; pause_return; return; fi
  if awk -v u="$new_user" '$1 == u {found=1} END {exit !found}' "$NAIVE_USER_DB" 2>/dev/null; then
    echo -e "\n${RED}Error: El usuario ya existe.${NC}"
    pause_return; return
  fi
  read -rp " Ingresa Contraseña: " new_pass
  if [[ -z "$new_pass" ]]; then echo -e "${RED}Error: La contraseña no puede estar vacía.${NC}"; pause_return; return; fi
  if (( ${#new_pass} < 4 || ${#new_pass} > 64 )); then echo -e "${RED}Error: La contraseña debe tener entre 4 y 64 caracteres.${NC}"; pause_return; return; fi
  if [[ "$new_pass" =~ [[:space:]] ]]; then echo -e "${RED}Error: La contraseña no puede contener espacios.${NC}"; pause_return; return; fi
  if ! confirm_secret "$new_pass" "la contraseña"; then pause_return; return; fi
  read -rp " Validez (Días): " days
  if ! valid_days "$days"; then echo -e "${RED}Error: Días inválidos (número mayor que 0).${NC}"; pause_return; return; fi
  exp_date=$(date -d "+${days} days" +"%Y-%m-%d") || { echo -e "${RED}Error: no se pudo calcular la expiración.${NC}"; pause_return; return; }
  nexora_tunnel_lock_acquire /run/lock/naiveproxy-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de NaïveProxy.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  if atomic_append_db "$NAIVE_USER_DB" "$new_user $new_pass $exp_date" && rebuild_naiveproxy_caddyfile; then
    systemctl restart naiveproxy.service 2>/dev/null || echo -e "${YELLOW}Advertencia: no se pudo reiniciar naiveproxy; la cuenta quedó guardada pero el servicio no la ha cargado.${NC}"
    echo -e "\n${GREEN}✔ Cuenta NaïveProxy agregada. Expira: $exp_date${NC}"
    echo -e " Usuario: ${YELLOW}${new_user}${NC}\n Contraseña (visible): ${YELLOW}${new_pass}${NC}"
    echo " URL de proxy: https://${new_user}:${new_pass}@${DOMAIN}:${NAIVE_PORT}"
  else
    echo -e "${RED}Error: no se pudo actualizar NaïveProxy (se conserva la configuración anterior).${NC}"
  fi
  pause_return
}

del_naiveproxy() {
  local del_id del_user total _snap
  [[ -s "$NAIVE_USER_DB" ]] || { echo -e "${RED}No hay cuentas NaïveProxy.${NC}"; pause_return; return; }
  total=$(wc -l < "$NAIVE_USER_DB")
  if (( total <= 1 )); then
    echo -e "${RED}NaïveProxy necesita al menos un usuario: no se puede eliminar el último.${NC}"
    echo -e "Para cambiar la contraseña, agrega un usuario nuevo y luego elimina el anterior."
    pause_return; return
  fi
  awk '{print " [" NR "] Usuario: " $1 " | Exp: " $3}' "$NAIVE_USER_DB"
  read -rp " ID a eliminar: " del_id
  [[ "$del_id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  (( del_id >= 1 && del_id <= total )) || { echo -e "${RED}ID fuera de rango.${NC}"; pause_return; return; }
  del_user=$(awk -v id="$del_id" 'NR==id{print $1}' "$NAIVE_USER_DB")
  nexora_tunnel_lock_acquire /run/lock/naiveproxy-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de NaïveProxy.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  if atomic_remove_db_line "$NAIVE_USER_DB" "$del_id" && rebuild_naiveproxy_caddyfile; then
    systemctl restart naiveproxy.service 2>/dev/null || echo -e "${YELLOW}Advertencia: no se pudo reiniciar naiveproxy; el usuario quedó eliminado pero el servicio no lo ha aplicado.${NC}"
    echo -e "${GREEN}✔ Cuenta NaïveProxy '$del_user' eliminada.${NC}"
  else
    echo -e "${RED}Error: no se pudo actualizar NaïveProxy (se conserva la configuración anterior).${NC}"
  fi
  pause_return
}

extend_naiveproxy() {
  local ext_id ext_days current_exp base new_exp total _snap
  [[ -s "$NAIVE_USER_DB" ]] || { echo -e "${RED}No hay cuentas NaïveProxy.${NC}"; pause_return; return; }
  awk '{print " [" NR "] Usuario: " $1 " | Exp: " $3}' "$NAIVE_USER_DB"
  read -rp " ID a extender: " ext_id
  [[ "$ext_id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  total=$(wc -l < "$NAIVE_USER_DB")
  (( ext_id >= 1 && ext_id <= total )) || { echo -e "${RED}ID fuera de rango.${NC}"; pause_return; return; }
  current_exp=$(awk -v id="$ext_id" 'NR==id{print $3}' "$NAIVE_USER_DB")
  read -rp " Días a Agregar: " ext_days
  if ! valid_days "$ext_days"; then echo -e "${RED}Error: Días inválidos (número mayor que 0).${NC}"; pause_return; return; fi
  base="$(date +%Y-%m-%d)"
  if [[ -n "$current_exp" && "$current_exp" > "$base" ]]; then base="$current_exp"; fi
  new_exp=$(date -d "$base +$ext_days days" +%Y-%m-%d) || { echo -e "${RED}Error: no se pudo calcular la nueva expiración.${NC}"; pause_return; return; }
  nexora_tunnel_lock_acquire /run/lock/naiveproxy-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de NaïveProxy.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  if atomic_update_db_line_expiry "$NAIVE_USER_DB" "$ext_id" "$new_exp"; then
    echo -e "${GREEN}✔ Extendido Exitosamente.${NC}\nNueva Expiración: $new_exp"
  else
    echo -e "${RED}Error: no se pudo extender la cuenta.${NC}"
  fi
  pause_return
}

list_naiveproxy() {
  local today total_active total
  today="$(date +%Y-%m-%d)"
  echo -e "\n${YELLOW}CUENTAS NAÏVEPROXY${NC}"
  if [[ ! -s "$NAIVE_USER_DB" ]]; then echo "  (sin cuentas)"; pause_return; return; fi
  awk '{print " [" NR "] Usuario: " $1 " | Contraseña: " $2 " | Exp: " $3}' "$NAIVE_USER_DB"
  total_active=$(awk -v d="$today" '$3 >= d {c++} END {print c+0}' "$NAIVE_USER_DB" 2>/dev/null || echo 0)
  total=$(wc -l < "$NAIVE_USER_DB")
  echo -e " Total Cuentas Activas: ${YELLOW}${total_active}${NC} de ${total}"
  pause_return
}

show_naiveproxy() {
  local id user pass
  [[ -s "$NAIVE_USER_DB" ]] || { echo -e "${RED}No hay cuentas NaïveProxy.${NC}"; pause_return; return; }
  awk '{print " [" NR "] Usuario: " $1 " | Exp: " $3}' "$NAIVE_USER_DB"
  read -rp " ID de cuenta: " id
  [[ "$id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  user=$(awk -v i="$id" 'NR==i{print $1}' "$NAIVE_USER_DB")
  pass=$(awk -v i="$id" 'NR==i{print $2}' "$NAIVE_USER_DB")
  [[ -n "$user" ]] || { echo -e "${RED}ID no encontrado.${NC}"; pause_return; return; }
  echo -e "\n Servidor: ${YELLOW}${DOMAIN}:${NAIVE_PORT}${NC}"
  echo -e " Usuario: ${YELLOW}${user}${NC}"
  echo -e " Contraseña (visible): ${YELLOW}${pass}${NC}"
  echo " URL de proxy: https://${user}:${pass}@${DOMAIN}:${NAIVE_PORT}"
  echo -e " Clientes: NekoBox, v2rayNG y el cliente naive (proxy https con usuario y contraseña)."
  echo -e " Si el certificado es autofirmado, el cliente debe permitir certificados no confiables."
  pause_return
}

# --- SNELL MANAGEMENT FUNCTIONS ---
# Snell no tiene cuentas por usuario: una sola PSK compartida.
snell_psk_get() {
  awk -F'=' '/^[[:space:]]*psk[[:space:]]*=/{gsub(/[[:space:]]/, "", $2); print $2; exit}' "$SNELL_CONFIG" 2>/dev/null
}

print_snell_line() {
  local psk="$1"
  echo "Nexora Tunnel = snell, ${DOMAIN}, ${SNELL_PORT}, psk=${psk}, version=4, tfo=true"
}

show_snell() {
  local psk="" ver=""
  clear
  echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}"
  echo -e "                 ${BOLD}PSK Y LÍNEA SNELL${NC}"
  echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}"
  [[ -s "$SNELL_CONFIG" ]] || { echo -e "${RED}Snell no está instalado.${NC}"; pause_return; return; }
  psk="$(snell_psk_get)"
  [[ -n "$psk" ]] || { echo -e "${RED}No se pudo leer la PSK de Snell.${NC}"; pause_return; return; }
  ver="$(cat /etc/snell/version.txt 2>/dev/null || echo "v4")"
  echo -e " Servidor: ${YELLOW}${DOMAIN}:${SNELL_PORT}${NC}  (Snell ${ver}, version=4)"
  echo -e " PSK (visible): ${YELLOW}${psk}${NC}"
  echo
  print_snell_line "$psk"
  echo -e "\n${YELLOW}Snell no tiene cuentas por usuario: quien tenga la PSK puede usar el servidor.${NC}"
  echo -e " Clientes: Surge, Streisand, NekoBox y apps de su clase (version=4)."
  pause_return
}

regenerate_snell() {
  local new_psk=""
  clear
  echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}"
  echo -e "                 ${BOLD}REGENERAR PSK DE SNELL${NC}"
  echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}"
  echo -e "${YELLOW}La PSK anterior dejará de funcionar de inmediato.${NC}"
  read -rp "¿Regenerar la PSK de Snell? [y/N]: " _ans
  [[ "$_ans" =~ ^[Yy]$ ]] || { echo "Acción cancelada."; pause_return; return; }
  if command -v openssl >/dev/null 2>&1; then
    new_psk="$(openssl rand -hex 16)"
  else
    new_psk="sn-$RANDOM$RANDOM$RANDOM$RANDOM"
  fi
  nexora_tunnel_lock_acquire /run/lock/snell-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de Snell.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  _stmp=$(mktemp "${SNELL_CONFIG}.XXXXXX") || { echo -e "${RED}Error: no se pudo crear el archivo temporal.${NC}"; pause_return; return; }
  {
    printf '[snell-server]\n'
    printf 'listen = 0.0.0.0:%s\n' "$SNELL_PORT"
    printf 'psk = %s\n' "$new_psk"
    printf 'ipv6 = false\n'
  } > "$_stmp"
  if atomic_replace_file "$_stmp" "$SNELL_CONFIG"; then
    systemctl restart snell-server.service 2>/dev/null || echo -e "${YELLOW}Advertencia: no se pudo reiniciar snell-server; la PSK quedó guardada pero el servicio no la ha cargado.${NC}"
    echo -e "\n${GREEN}✔ PSK de Snell regenerada.${NC}"
    echo -e " PSK nueva (visible): ${YELLOW}${new_psk}${NC}"
    echo
    print_snell_line "$new_psk"
  else
    rm -f "$_stmp"
    echo -e "${RED}Error: no se pudo actualizar la configuración de Snell (se conserva la anterior).${NC}"
  fi
  pause_return
}

# --- BROOK MANAGEMENT FUNCTIONS ---
# Brook tiene UNA sola contraseña compartida por puerto: el menú aplica
# ese modelo (una sola cuenta). Varias cuentas requerirían un servidor
# por puerto; es una opción futura, no instalada.
print_brook_link() {
  local user="$1" pass="$2"
  if command -v brook >/dev/null 2>&1; then
    brook link --server "${DOMAIN}:${BROOK_PORT}" --password "$pass" --name "${user}-Brook" 2>/dev/null || echo "brook://${DOMAIN}:${BROOK_PORT}?password=${pass}#${user}-Brook"
  else
    echo "brook://${DOMAIN}:${BROOK_PORT}?password=${pass}#${user}-Brook"
  fi
}

add_brook() {
  local new_user new_pass days exp_date _snap
  echo -e "\n${YELLOW}AGREGAR CUENTA BROOK${NC}"
  if [[ -s "$BROOK_USER_DB" ]]; then
    echo -e "${RED}Brook ya tiene una cuenta: el servidor usa una sola contraseña compartida.${NC}"
    echo -e "Usa Regenerar contraseña para cambiarla, o Eliminar cuenta para quitarla."
    pause_return; return
  fi
  read -rp " Usuario: " new_user
  if ! valid_username "$new_user"; then echo -e "${RED}Error: usuario inválido (3-32 caracteres, letra inicial, letras/números/_/./-).${NC}"; pause_return; return; fi
  read -rp " Ingresa Contraseña: " new_pass
  if [[ -z "$new_pass" ]]; then echo -e "${RED}Error: La contraseña no puede estar vacía.${NC}"; pause_return; return; fi
  if (( ${#new_pass} < 4 || ${#new_pass} > 64 )); then echo -e "${RED}Error: La contraseña debe tener entre 4 y 64 caracteres.${NC}"; pause_return; return; fi
  if [[ "$new_pass" =~ [[:space:]] ]]; then echo -e "${RED}Error: La contraseña no puede contener espacios.${NC}"; pause_return; return; fi
  if ! confirm_secret "$new_pass" "la contraseña"; then pause_return; return; fi
  read -rp " Validez (Días): " days
  if ! valid_days "$days"; then echo -e "${RED}Error: Días inválidos (número mayor que 0).${NC}"; pause_return; return; fi
  exp_date=$(date -d "+${days} days" +"%Y-%m-%d") || { echo -e "${RED}Error: no se pudo calcular la expiración.${NC}"; pause_return; return; }
  nexora_tunnel_lock_acquire /run/lock/brook-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de Brook.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  if atomic_append_db "$BROOK_USER_DB" "$new_user $new_pass $exp_date"; then
    systemctl restart brook-server.service 2>/dev/null || echo -e "${YELLOW}Advertencia: no se pudo reiniciar brook-server; la cuenta quedó guardada pero el servicio no la ha cargado.${NC}"
    echo -e "\n${GREEN}✔ Cuenta Brook agregada. Expira: $exp_date${NC}"
    echo -e " Usuario: ${YELLOW}${new_user}${NC}\n Contraseña (visible): ${YELLOW}${new_pass}${NC}"
    echo
    print_brook_link "$new_user" "$new_pass"
  else
    echo -e "${RED}Error: no se pudo guardar la cuenta Brook.${NC}"
  fi
  pause_return
}

del_brook() {
  local del_id del_user _snap
  [[ -s "$BROOK_USER_DB" ]] || { echo -e "${RED}No hay cuentas Brook.${NC}"; pause_return; return; }
  awk '{print " [" NR "] Usuario: " $1 " | Exp: " $3}' "$BROOK_USER_DB"
  read -rp " ID a eliminar: " del_id
  [[ "$del_id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  del_user=$(awk -v id="$del_id" 'NR==id{print $1}' "$BROOK_USER_DB")
  [[ -n "$del_user" ]] || { echo -e "${RED}ID no encontrado.${NC}"; pause_return; return; }
  nexora_tunnel_lock_acquire /run/lock/brook-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de Brook.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  if atomic_remove_db_line "$BROOK_USER_DB" "$del_id"; then
    if [[ -s "$BROOK_USER_DB" ]]; then
      systemctl restart brook-server.service 2>/dev/null || echo -e "${YELLOW}Advertencia: no se pudo reiniciar brook-server.${NC}"
    else
      systemctl stop brook-server.service 2>/dev/null || true
      echo -e "${YELLOW}Sin cuentas Brook: el servicio brook-server quedó detenido.${NC}"
    fi
    echo -e "${GREEN}✔ Cuenta Brook '$del_user' eliminada.${NC}"
  else
    echo -e "${RED}Error: no se pudo eliminar la cuenta Brook.${NC}"
  fi
  pause_return
}

extend_brook() {
  local ext_id ext_days current_exp base new_exp total _snap
  [[ -s "$BROOK_USER_DB" ]] || { echo -e "${RED}No hay cuentas Brook.${NC}"; pause_return; return; }
  awk '{print " [" NR "] Usuario: " $1 " | Exp: " $3}' "$BROOK_USER_DB"
  read -rp " ID a extender: " ext_id
  [[ "$ext_id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  total=$(wc -l < "$BROOK_USER_DB")
  (( ext_id >= 1 && ext_id <= total )) || { echo -e "${RED}ID fuera de rango.${NC}"; pause_return; return; }
  current_exp=$(awk -v id="$ext_id" 'NR==id{print $3}' "$BROOK_USER_DB")
  read -rp " Días a Agregar: " ext_days
  if ! valid_days "$ext_days"; then echo -e "${RED}Error: Días inválidos (número mayor que 0).${NC}"; pause_return; return; fi
  base="$(date +%Y-%m-%d)"
  if [[ -n "$current_exp" && "$current_exp" > "$base" ]]; then base="$current_exp"; fi
  new_exp=$(date -d "$base +$ext_days days" +%Y-%m-%d) || { echo -e "${RED}Error: no se pudo calcular la nueva expiración.${NC}"; pause_return; return; }
  nexora_tunnel_lock_acquire /run/lock/brook-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de Brook.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  if atomic_update_db_line_expiry "$BROOK_USER_DB" "$ext_id" "$new_exp"; then
    echo -e "${GREEN}✔ Extendido Exitosamente.${NC}\nNueva Expiración: $new_exp"
  else
    echo -e "${RED}Error: no se pudo extender la cuenta.${NC}"
  fi
  pause_return
}

list_brook() {
  local today total_active total
  today="$(date +%Y-%m-%d)"
  echo -e "\n${YELLOW}CUENTAS BROOK${NC}"
  if [[ ! -s "$BROOK_USER_DB" ]]; then echo "  (sin cuentas)"; pause_return; return; fi
  awk '{print " [" NR "] Usuario: " $1 " | Contraseña: " $2 " | Exp: " $3}' "$BROOK_USER_DB"
  total_active=$(awk -v d="$today" '$3 >= d {c++} END {print c+0}' "$BROOK_USER_DB" 2>/dev/null || echo 0)
  total=$(wc -l < "$BROOK_USER_DB")
  echo -e " Total Cuentas Activas: ${YELLOW}${total_active}${NC} de ${total}"
  pause_return
}

show_brook() {
  local id user pass
  [[ -s "$BROOK_USER_DB" ]] || { echo -e "${RED}No hay cuentas Brook.${NC}"; pause_return; return; }
  awk '{print " [" NR "] Usuario: " $1 " | Exp: " $3}' "$BROOK_USER_DB"
  read -rp " ID de cuenta: " id
  [[ "$id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  user=$(awk -v i="$id" 'NR==i{print $1}' "$BROOK_USER_DB")
  pass=$(awk -v i="$id" 'NR==i{print $2}' "$BROOK_USER_DB")
  [[ -n "$user" ]] || { echo -e "${RED}ID no encontrado.${NC}"; pause_return; return; }
  echo -e "\n Servidor: ${YELLOW}${DOMAIN}:${BROOK_PORT}${NC}"
  echo -e " Usuario: ${YELLOW}${user}${NC}"
  echo -e " Contraseña (visible): ${YELLOW}${pass}${NC}"
  echo
  print_brook_link "$user" "$pass"
  pause_return
}

regenerate_brook() {
  local user exp_date new_pass _snap
  [[ -s "$BROOK_USER_DB" ]] || { echo -e "${RED}No hay cuentas Brook.${NC}"; pause_return; return; }
  user=$(awk 'NR==1{print $1}' "$BROOK_USER_DB")
  exp_date=$(awk 'NR==1{print $3}' "$BROOK_USER_DB")
  echo -e "${YELLOW}La contraseña anterior dejará de funcionar de inmediato.${NC}"
  read -rp "¿Regenerar la contraseña de Brook? [y/N]: " _ans
  [[ "$_ans" =~ ^[Yy]$ ]] || { echo "Acción cancelada."; pause_return; return; }
  if command -v openssl >/dev/null 2>&1; then
    new_pass="$(openssl rand -hex 16)"
  else
    new_pass="bk-$RANDOM$RANDOM$RANDOM"
  fi
  nexora_tunnel_lock_acquire /run/lock/brook-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de Brook.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  _btmp=$(mktemp "${BROOK_USER_DB}.XXXXXX") || { echo -e "${RED}Error: no se pudo crear el archivo temporal.${NC}"; pause_return; return; }
  printf '%s %s %s\n' "$user" "$new_pass" "$exp_date" > "$_btmp"
  if atomic_replace_file "$_btmp" "$BROOK_USER_DB"; then
    systemctl restart brook-server.service 2>/dev/null || echo -e "${YELLOW}Advertencia: no se pudo reiniciar brook-server; la contraseña quedó guardada pero el servicio no la ha cargado.${NC}"
    echo -e "\n${GREEN}✔ Contraseña Brook regenerada.${NC}"
    echo -e " Contraseña nueva (visible): ${YELLOW}${new_pass}${NC}"
    echo
    print_brook_link "$user" "$new_pass"
  else
    rm -f "$_btmp"
    echo -e "${RED}Error: no se pudo actualizar la cuenta Brook (se conserva la anterior).${NC}"
  fi
  pause_return
}

# --- NICHE PROTOCOLS SUBMENU ---
niche_menu() {
  while true; do
    clear
    echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}"
    echo -e "                   ${BOLD}PROTOCOLOS NICHO${NC}"
    echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}"
    echo -e "  MTProto (Telegram, secreto único, TCP 8444):"
    echo -e "  [${YELLOW}1${NC}] Mostrar enlace y secreto MTProto"
    echo -e "  [${YELLOW}2${NC}] Regenerar secreto MTProto"
    echo -e "  NaïveProxy (usuario/contraseña, TCP 8445):"
    echo -e "  [${YELLOW}3${NC}] Agregar cuenta NaïveProxy"
    echo -e "  [${YELLOW}4${NC}] Eliminar cuenta NaïveProxy"
    echo -e "  [${YELLOW}5${NC}] Renovar cuenta NaïveProxy"
    echo -e "  [${YELLOW}6${NC}] Listar cuentas NaïveProxy"
    echo -e "  [${YELLOW}7${NC}] Mostrar datos de cuenta NaïveProxy"
    echo -e "  Snell v4 (PSK única, TCP 8446):"
    echo -e "  [${YELLOW}8${NC}] Mostrar PSK y línea Snell"
    echo -e "  [${YELLOW}9${NC}] Regenerar PSK de Snell"
    echo -e "  Brook (una contraseña compartida, TCP 9999):"
    echo -e "  [${YELLOW}10${NC}] Agregar cuenta Brook"
    echo -e "  [${YELLOW}11${NC}] Eliminar cuenta Brook"
    echo -e "  [${YELLOW}12${NC}] Renovar cuenta Brook"
    echo -e "  [${YELLOW}13${NC}] Listar cuentas Brook"
    echo -e "  [${YELLOW}14${NC}] Mostrar enlace Brook"
    echo -e "  [${YELLOW}15${NC}] Regenerar contraseña Brook"
    echo -e "  [${YELLOW}0${NC}] Atrás\n"
    read -rp "  ► Opción: " sub
    case "$sub" in
      1) show_mtproto ;;
      2) regenerate_mtproto ;;
      3) add_naiveproxy ;;
      4) del_naiveproxy ;;
      5) extend_naiveproxy ;;
      6) list_naiveproxy ;;
      7) show_naiveproxy ;;
      8) show_snell ;;
      9) regenerate_snell ;;
      10) add_brook ;;
      11) del_brook ;;
      12) extend_brook ;;
      13) list_brook ;;
      14) show_brook ;;
      15) regenerate_brook ;;
      0) break ;;
      *) echo -e "${RED}Opción inválida.${NC}"; sleep 1 ;;
    esac
  done
}

# =====================================================================
# SECCIÓN C — Entrada en el menú principal. Anclas:
#   C1 etiqueta: justo después de la línea
#     echo -e "  [${YELLOW}11${NC}] Reiniciar Servidor"
#   C2 brazo: justo después de la línea
#     11) clear; read -rp "¿Reiniciar el servidor ahora? [y/N]: " ans; [[ "$ans" =~ ^[Yy]$ ]] && reboot ;;
# ---------------------------------------------------------------------
# C1:
#   echo -e "  [${YELLOW}12${NC}] Protocolos Nicho (MTProto / NaïveProxy / Snell / Brook)"
# C2:
#     12) niche_menu ;;
#
# SECCIÓN D — Puertos en draw_header. Ancla: justo después de la línea
#     printf "  ${WHITE}• %-12s${NC} ${GREEN}%-22s${NC} ${WHITE}• %-13s${NC} ${GREEN}%s${NC}\n" "ZiVPN:" "6000-19999"
# ---------------------------------------------------------------------
#   printf "  ${WHITE}• %-12s${NC} ${GREEN}%-22s${NC} ${WHITE}• %-13s${NC} ${GREEN}%s${NC}\n" "MTProto:" "8444/TCP" "NaïveProxy:" "8445/TCP"
#   printf "  ${WHITE}• %-12s${NC} ${GREEN}%-22s${NC} ${WHITE}• %-13s${NC} ${GREEN}%s${NC}\n" "Snell:" "8446/TCP" "Brook:" "9999/TCP"
#
# SECCIÓN E — Estado en online_users. Ancla: justo después de la línea
#     echo "    SlowDNS: ${_slowdns_state} | UDP Custom: ${_udp_state} | SlipStream: ${_slip_state}"
# ---------------------------------------------------------------------
#   if systemctl is-active --quiet mtproto 2>/dev/null; then _mtproto_state="activo"; else _mtproto_state="inactivo"; fi
#   if systemctl is-active --quiet naiveproxy 2>/dev/null; then _naive_state="activo"; else _naive_state="inactivo"; fi
#   if systemctl is-active --quiet snell-server 2>/dev/null; then _snell_state="activo"; else _snell_state="inactivo"; fi
#   if systemctl is-active --quiet brook-server 2>/dev/null; then _brook_state="activo"; else _brook_state="inactivo"; fi
#   echo "    MTProto: ${_mtproto_state} | NaïveProxy: ${_naive_state} | Snell: ${_snell_state} | Brook: ${_brook_state}"
#
# SECCIÓN F — Control de servicios. Anclas:
#   F1: en el brazo 1|01 de service_control_menu, añadir los cuatro
#       servicios a la lista de restart_service:
#       "ssh stunnel4 sslh squid nginx server-sldns hysteria-server hysteria2-server badvpn ws-proxy@10080 ws-proxy@25 ws-proxy@2082 ws-proxy@2086 xray slipstream danted dnsdist mtproto naiveproxy snell-server brook-server"
#   F2: nueva opción 08 en el listado de service_control_menu, después
#       de la línea de la opción 07:
#     echo -e "  [${YELLOW}08${NC}] Reiniciar Protocolos Nicho (MTProto / NaïveProxy / Snell / Brook)"
#   F3: nuevo brazo en el case de service_control_menu, después del
#       brazo 7|07:
#       8|08) restart_service "mtproto naiveproxy snell-server brook-server" "Protocolos Nicho"; pause_return ;;
#
# SECCIÓN G — Logs en advanced_menu. Anclas:
#   G1: REEMPLAZAR la cola de la línea del echo de selección de log:
#       antes: ... [10] Hysteria 2\n"
#       después: ... [10] Hysteria 2  [11] MTProto  [12] NaïveProxy  [13] Snell  [14] Brook\n"
#       (reemplazo, no inserción: la cola incluye el \n" de cierre).
#   G2: nuevos brazos en el case de selección de log, después del
#       brazo 10):
#         11) journalctl -u mtproto -n 50 --no-pager ;;
#         12) journalctl -u naiveproxy -n 50 --no-pager ;;
#         13) journalctl -u snell-server -n 50 --no-pager ;;
#         14) journalctl -u brook-server -n 50 --no-pager ;;
#
# SECCIÓN H — Desinstalación en remove_script. Anclas:
#   H1: en la línea `systemctl stop "ws-proxy@*" ...` añadir al final
#       de la lista: mtproto naiveproxy snell-server brook-server
#   H2: en la línea `systemctl disable "ws-proxy@*" ...` añadir al
#       final de la lista: mtproto naiveproxy snell-server brook-server
#   H3: en la línea `rm -rf /etc/nexora-tunnel/deekayvpn ...` añadir al final:
#       /etc/mtproto /etc/naiveproxy /etc/snell /etc/brook
#       /usr/local/bin/mtg /usr/local/bin/caddy-naive
#       /usr/local/bin/snell-server /usr/local/bin/brook
#       /usr/local/libexec/mtproto-start /usr/local/libexec/brook-start
#       /var/lib/caddy-naive /var/www/naiveproxy
#
# SECCIÓN I — Restaurar respaldo en restore_snapshot. Ancla: en la
#   línea `systemctl daemon-reload; systemctl restart ssh ...` añadir
#   al final de la lista de servicios:
#   mtproto naiveproxy snell-server brook-server
