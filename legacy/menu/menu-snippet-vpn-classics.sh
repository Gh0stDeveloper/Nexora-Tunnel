# =====================================================================
# menu-snippet.sh — VPN clásicas (worker C) para legacy/menu/menu.sh
# NO es un script ejecutable: son fragmentos con sus líneas de anclaje
# exactas en menu.sh (base 9a5cfa89). El coordinador los aplica en el
# orden A–G. Cada función sigue el patrón de add_zivpn/del_zivpn/
# extend_zivpn/list_zivpn (bloqueo + respaldo + atómico + reinicio).
# Puertos (los abre el módulo en vivo; el coordinador los añade a
# 40-base.sh): WG UDP 51820, OpenVPN TCP+UDP 1194, IKEv2 UDP 500/4500,
# OpenConnect TCP 8447.
# =====================================================================

# --- A. Variables de BD (ANCLA: tras la línea
#     ZIVPN_USER_DB="/etc/zivpn/users.txt") ---
WG_USER_DB="/etc/wireguard/peers.txt"
WG_CLIENTS_DIR="/etc/wireguard/clients"
WG_KEYS_DIR="/etc/wireguard/keys"
touch "$WG_USER_DB" 2>/dev/null || true
OVPN_USER_DB="/etc/openvpn/users.txt"
OVPN_CLIENTS_DIR="/etc/openvpn/clients"
touch "$OVPN_USER_DB" 2>/dev/null || true
IKEV2_USER_DB="/etc/ipsec.d/users.txt"
touch "$IKEV2_USER_DB" 2>/dev/null || true
OCSERV_USER_DB="/etc/ocserv/users.txt"
touch "$OCSERV_USER_DB" 2>/dev/null || true

# --- B. Límites por protocolo (ANCLA: tras la línea
#     zivpn_limit_del() { proto_limit_del "$ZIVPN_LIMIT_TSV" "$1"; }) ---
WG_LIMIT_TSV="/etc/nexora-tunnel/wireguard-limits.tsv"
OVPN_LIMIT_TSV="/etc/nexora-tunnel/openvpn-limits.tsv"
IKEV2_LIMIT_TSV="/etc/nexora-tunnel/ikev2-limits.tsv"
OCSERV_LIMIT_TSV="/etc/nexora-tunnel/openconnect-limits.tsv"
wireguard_limit_get() { proto_limit_get "$WG_LIMIT_TSV" "$1"; }
wireguard_limit_set() { proto_limit_set "$WG_LIMIT_TSV" "$1" "$2"; }
wireguard_limit_del() { proto_limit_del "$WG_LIMIT_TSV" "$1"; }
openvpn_limit_get() { proto_limit_get "$OVPN_LIMIT_TSV" "$1"; }
openvpn_limit_set() { proto_limit_set "$OVPN_LIMIT_TSV" "$1" "$2"; }
openvpn_limit_del() { proto_limit_del "$OVPN_LIMIT_TSV" "$1"; }
ikev2_limit_get() { proto_limit_get "$IKEV2_LIMIT_TSV" "$1"; }
ikev2_limit_set() { proto_limit_set "$IKEV2_LIMIT_TSV" "$1" "$2"; }
ikev2_limit_del() { proto_limit_del "$IKEV2_LIMIT_TSV" "$1"; }
openconnect_limit_get() { proto_limit_get "$OCSERV_LIMIT_TSV" "$1"; }
openconnect_limit_set() { proto_limit_set "$OCSERV_LIMIT_TSV" "$1" "$2"; }
openconnect_limit_del() { proto_limit_del "$OCSERV_LIMIT_TSV" "$1"; }

# --- C. Funciones de cuentas (ANCLA: tras list_zivpn(), antes de
#     "# --- HYSTERIA MANAGEMENT FUNCTIONS ---") ---

# --- WIREGUARD MANAGEMENT FUNCTIONS ---
# BD canónica de 3 campos (usuario ip expiración); las claves del peer
# viven en keys/<usuario>.keys (pública, psk) y su .conf guardado en
# clients/<usuario>.conf (modo 600). Sin QR: solo texto para copiar.
add_wireguard() {
  local new_user days exp_date _limit _snap _ip _last _priv _pub _psk _srv_pub
  echo -e "\n${YELLOW}AGREGAR PEER WIREGUARD${NC}"
  read -rp " Nombre de usuario: " new_user
  if ! valid_username "$new_user"; then echo -e "${RED}Error: usuario inválido (letra inicial, 3-32 caracteres, letras/números/_ . -).${NC}"; pause_return; return; fi
  if awk -v u="$new_user" '$1 == u {found=1} END {exit !found}' "$WG_USER_DB" 2>/dev/null; then
    echo -e "\n${RED}Error: El usuario ya existe!${NC}"
    pause_return; return
  fi
  read -rp " Validez (Dias): " days
  if ! valid_days "$days"; then echo -e "${RED}Error: Días inválidos (número mayor que 0).${NC}"; pause_return; return; fi
  if ! prompt_conn_limit "Límite de conexiones" 1; then echo -e "${RED}Error: Límite inválido.${NC}"; pause_return; return; fi
  _limit="$PROMPT_CONN_LIMIT"
  exp_date=$(date -d "+${days} days" +"%Y-%m-%d") || { echo -e "${RED}Error: no se pudo calcular la expiración.${NC}"; pause_return; return; }
  command -v wg >/dev/null 2>&1 || { echo -e "${RED}Error: WireGuard no está instalado (wg no encontrado).${NC}"; pause_return; return; }
  [[ -s /etc/wireguard/server.pub ]] || { echo -e "${RED}Error: falta la clave pública del servidor (/etc/wireguard/server.pub).${NC}"; pause_return; return; }
  _srv_pub=$(cat /etc/wireguard/server.pub)
  _last=$(awk '{split($2,a,"."); if (a[4]+0 > m) m=a[4]+0} END {print m+0}' "$WG_USER_DB" 2>/dev/null || echo 0)
  _ip="10.8.0.$((_last + 2))"
  if (( _last + 2 > 254 )); then echo -e "${RED}Error: pool de WireGuard agotado (10.8.0.0/24).${NC}"; pause_return; return; fi
  nexora_tunnel_lock_acquire /run/lock/wireguard-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de WireGuard.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  _priv=$(wg genkey) || { echo -e "${RED}Error: no se pudo generar la clave del peer.${NC}"; pause_return; return; }
  _pub=$(printf '%s' "$_priv" | wg pubkey) || { echo -e "${RED}Error: no se pudo derivar la clave pública.${NC}"; pause_return; return; }
  _psk=$(wg genpsk) || { echo -e "${RED}Error: no se pudo generar la clave precompartida.${NC}"; pause_return; return; }
  if atomic_append_db "$WG_USER_DB" "$new_user $_ip $exp_date"; then
    mkdir -p "$WG_KEYS_DIR" "$WG_CLIENTS_DIR" 2>/dev/null || true
    printf '%s\n%s\n' "$_pub" "$_psk" > "$WG_KEYS_DIR/$new_user.keys" && chmod 600 "$WG_KEYS_DIR/$new_user.keys"
    cat > "$WG_CLIENTS_DIR/$new_user.conf" <<EOF_WG_CLIENT
[Interface]
PrivateKey = $_priv
Address = $_ip/32
DNS = 1.1.1.1, 8.8.8.8

[Peer]
PublicKey = $_srv_pub
PresharedKey = $_psk
Endpoint = $DOMAIN:51820
AllowedIPs = 0.0.0.0/0
PersistentKeepalive = 25
EOF_WG_CLIENT
    chmod 600 "$WG_CLIENTS_DIR/$new_user.conf"
    wireguard_limit_set "$new_user" "$_limit"
    if /usr/local/bin/wg-rebuild 2>/dev/null; then
      echo -e "\n${GREEN}✔ Peer WireGuard agregado. Expira: $exp_date${NC}"
      echo -e "${YELLOW}--- Configuración del cliente (copiar tal cual) ---${NC}"
      cat "$WG_CLIENTS_DIR/$new_user.conf"
    else
      echo -e "${YELLOW}Advertencia: no se pudo aplicar wg-rebuild; el peer quedó guardado pero WireGuard no lo ha cargado.${NC}"
    fi
  else
    echo -e "${RED}Error: no se pudo actualizar la base de peers de WireGuard.${NC}"
  fi
  pause_return
}

del_wireguard() {
  local del_id del_user total _snap
  [[ -s "$WG_USER_DB" ]] || { echo -e "${RED}No hay peers WireGuard.${NC}"; pause_return; return; }
  awk '{print " [" NR "] Usuario: " $1 " | IP: " $2 " | Exp: " $3}' "$WG_USER_DB"
  read -rp " ID a eliminar: " del_id
  [[ "$del_id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  total=$(wc -l < "$WG_USER_DB")
  (( del_id >= 1 && del_id <= total )) || { echo -e "${RED}ID fuera de rango.${NC}"; pause_return; return; }
  del_user=$(awk -v id="$del_id" 'NR==id{print $1}' "$WG_USER_DB")
  nexora_tunnel_lock_acquire /run/lock/wireguard-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de WireGuard.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  if atomic_remove_db_line "$WG_USER_DB" "$del_id"; then
    rm -f "$WG_KEYS_DIR/$del_user.keys" "$WG_CLIENTS_DIR/$del_user.conf" 2>/dev/null || true
    wireguard_limit_del "$del_user"
    /usr/local/bin/wg-rebuild 2>/dev/null || echo -e "${YELLOW}Advertencia: no se pudo aplicar wg-rebuild; el peer quedó eliminado pero WireGuard no lo ha aplicado.${NC}"
    echo -e "${GREEN}✔ Peer WireGuard eliminado.${NC}"
  else
    echo -e "${RED}Error: no se pudo eliminar el peer de WireGuard.${NC}"
  fi
  pause_return
}

extend_wireguard() {
  local ext_id ext_days current_exp base new_exp total _snap
  [[ -s "$WG_USER_DB" ]] || { echo -e "${RED}No hay peers WireGuard.${NC}"; pause_return; return; }
  awk '{print " [" NR "] Usuario: " $1 " | IP: " $2 " | Exp: " $3}' "$WG_USER_DB"
  read -rp " ID a extender: " ext_id
  [[ "$ext_id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  total=$(wc -l < "$WG_USER_DB")
  (( ext_id >= 1 && ext_id <= total )) || { echo -e "${RED}ID fuera de rango.${NC}"; pause_return; return; }
  current_exp=$(awk -v id="$ext_id" 'NR==id{print $3}' "$WG_USER_DB")
  read -rp " Días a Agregar: " ext_days
  if ! valid_days "$ext_days"; then echo -e "${RED}Error: Días inválidos (número mayor que 0).${NC}"; pause_return; return; fi
  base="$(date +%Y-%m-%d)"
  if [[ -n "$current_exp" && "$current_exp" > "$base" ]]; then base="$current_exp"; fi
  new_exp=$(date -d "$base +$ext_days days" +%Y-%m-%d) || { echo -e "${RED}Error: no se pudo calcular la nueva expiración.${NC}"; pause_return; return; }
  nexora_tunnel_lock_acquire /run/lock/wireguard-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de WireGuard.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  if atomic_update_db_line_expiry "$WG_USER_DB" "$ext_id" "$new_exp"; then
    echo -e "${GREEN}✔ Extendido Exitosamente.${NC}\nNueva Expiración: $new_exp"
  else
    echo -e "${RED}Error: no se pudo extender el peer.${NC}"
  fi
  pause_return
}

list_wireguard() {
  local today total_active total
  today="$(date +%Y-%m-%d)"
  echo -e "\n${YELLOW}PEERS WIREGUARD${NC}"
  if [[ ! -s "$WG_USER_DB" ]]; then echo "  (sin peers)"; pause_return; return; fi
  awk '{print " [" NR "] Usuario: " $1 " | IP: " $2 " | Exp: " $3}' "$WG_USER_DB"
  total_active=$(awk -v d="$today" '$3 >= d {c++} END {print c+0}' "$WG_USER_DB" 2>/dev/null || echo 0)
  total=$(wc -l < "$WG_USER_DB")
  echo -e " Total Peers Activos: ${YELLOW}${total_active}${NC} de ${total}"
  pause_return
}

show_wireguard() {
  local show_id show_user total
  [[ -s "$WG_USER_DB" ]] || { echo -e "${RED}No hay peers WireGuard.${NC}"; pause_return; return; }
  awk '{print " [" NR "] Usuario: " $1 " | IP: " $2 " | Exp: " $3}' "$WG_USER_DB"
  read -rp " ID a mostrar: " show_id
  [[ "$show_id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  total=$(wc -l < "$WG_USER_DB")
  (( show_id >= 1 && show_id <= total )) || { echo -e "${RED}ID fuera de rango.${NC}"; pause_return; return; }
  show_user=$(awk -v id="$show_id" 'NR==id{print $1}' "$WG_USER_DB")
  if [[ -s "$WG_CLIENTS_DIR/$show_user.conf" ]]; then
    echo -e "${YELLOW}--- Configuración WireGuard de $show_user (copiar tal cual, sin QR) ---${NC}"
    cat "$WG_CLIENTS_DIR/$show_user.conf"
  else
    echo -e "${RED}Error: no se encontró la configuración guardada de $show_user.${NC}"
  fi
  pause_return
}

# --- OPENVPN MANAGEMENT FUNCTIONS ---
# BD canónica de 3 campos (usuario certificado expiración; el
# certificado se llama igual que el usuario). Los .ovpn viven en
# clients/<usuario>-tcp.ovpn y clients/<usuario>-udp.ovpn (modo 600).
add_openvpn() {
  local new_user days exp_date _limit _snap
  echo -e "\n${YELLOW}AGREGAR CUENTA OPENVPN${NC}"
  read -rp " Nombre de usuario: " new_user
  if ! valid_username "$new_user"; then echo -e "${RED}Error: usuario inválido (letra inicial, 3-32 caracteres, letras/números/_ . -).${NC}"; pause_return; return; fi
  if awk -v u="$new_user" '$1 == u {found=1} END {exit !found}' "$OVPN_USER_DB" 2>/dev/null; then
    echo -e "\n${RED}Error: El usuario ya existe!${NC}"
    pause_return; return
  fi
  read -rp " Validez (Dias): " days
  if ! valid_days "$days"; then echo -e "${RED}Error: Días inválidos (número mayor que 0).${NC}"; pause_return; return; fi
  if ! prompt_conn_limit "Límite de conexiones" 1; then echo -e "${RED}Error: Límite inválido.${NC}"; pause_return; return; fi
  _limit="$PROMPT_CONN_LIMIT"
  exp_date=$(date -d "+${days} days" +"%Y-%m-%d") || { echo -e "${RED}Error: no se pudo calcular la expiración.${NC}"; pause_return; return; }
  [[ -x /usr/local/bin/ovpn-make-client ]] || { echo -e "${RED}Error: OpenVPN no está instalado (falta ovpn-make-client).${NC}"; pause_return; return; }
  nexora_tunnel_lock_acquire /run/lock/openvpn-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de OpenVPN.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  if /usr/local/bin/ovpn-make-client "$new_user" 2>/dev/null; then
    if atomic_append_db "$OVPN_USER_DB" "$new_user $new_user $exp_date"; then
      openvpn_limit_set "$new_user" "$_limit"
      echo -e "\n${GREEN}✔ Cuenta OpenVPN agregada. Expira: $exp_date${NC}"
      echo -e "${YELLOW}Archivos del cliente: $OVPN_CLIENTS_DIR/$new_user-tcp.ovpn y $new_user-udp.ovpn${NC}"
      echo -e "Ver el contenido con: Mostrar archivo .ovpn"
    else
      /usr/local/bin/ovpn-revoke-client "$new_user" 2>/dev/null || true
      echo -e "${RED}Error: no se pudo actualizar la base de usuarios de OpenVPN; certificado revocado.${NC}"
    fi
  else
    echo -e "${RED}Error: no se pudo crear el certificado del cliente OpenVPN.${NC}"
  fi
  pause_return
}

del_openvpn() {
  local del_id del_user total _snap
  [[ -s "$OVPN_USER_DB" ]] || { echo -e "${RED}No hay cuentas OpenVPN.${NC}"; pause_return; return; }
  awk '{print " [" NR "] Usuario: " $1 " | Exp: " $3}' "$OVPN_USER_DB"
  read -rp " ID a eliminar: " del_id
  [[ "$del_id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  total=$(wc -l < "$OVPN_USER_DB")
  (( del_id >= 1 && del_id <= total )) || { echo -e "${RED}ID fuera de rango.${NC}"; pause_return; return; }
  del_user=$(awk -v id="$del_id" 'NR==id{print $1}' "$OVPN_USER_DB")
  nexora_tunnel_lock_acquire /run/lock/openvpn-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de OpenVPN.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  if atomic_remove_db_line "$OVPN_USER_DB" "$del_id"; then
    openvpn_limit_del "$del_user"
    /usr/local/bin/ovpn-revoke-client "$del_user" 2>/dev/null || echo -e "${YELLOW}Advertencia: no se pudo revocar el certificado de $del_user; el usuario quedó eliminado de la base.${NC}"
    echo -e "${GREEN}✔ Cuenta OpenVPN eliminada (certificado revocado).${NC}"
  else
    echo -e "${RED}Error: no se pudo eliminar la cuenta OpenVPN.${NC}"
  fi
  pause_return
}

extend_openvpn() {
  local ext_id ext_days current_exp base new_exp total _snap
  [[ -s "$OVPN_USER_DB" ]] || { echo -e "${RED}No hay cuentas OpenVPN.${NC}"; pause_return; return; }
  awk '{print " [" NR "] Usuario: " $1 " | Exp: " $3}' "$OVPN_USER_DB"
  read -rp " ID a extender: " ext_id
  [[ "$ext_id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  total=$(wc -l < "$OVPN_USER_DB")
  (( ext_id >= 1 && ext_id <= total )) || { echo -e "${RED}ID fuera de rango.${NC}"; pause_return; return; }
  current_exp=$(awk -v id="$ext_id" 'NR==id{print $3}' "$OVPN_USER_DB")
  read -rp " Días a Agregar: " ext_days
  if ! valid_days "$ext_days"; then echo -e "${RED}Error: Días inválidos (número mayor que 0).${NC}"; pause_return; return; fi
  base="$(date +%Y-%m-%d)"
  if [[ -n "$current_exp" && "$current_exp" > "$base" ]]; then base="$current_exp"; fi
  new_exp=$(date -d "$base +$ext_days days" +%Y-%m-%d) || { echo -e "${RED}Error: no se pudo calcular la nueva expiración.${NC}"; pause_return; return; }
  nexora_tunnel_lock_acquire /run/lock/openvpn-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de OpenVPN.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  if atomic_update_db_line_expiry "$OVPN_USER_DB" "$ext_id" "$new_exp"; then
    echo -e "${GREEN}✔ Extendido Exitosamente.${NC}\nNueva Expiración: $new_exp"
  else
    echo -e "${RED}Error: no se pudo extender la cuenta.${NC}"
  fi
  pause_return
}

list_openvpn() {
  local today total_active total
  today="$(date +%Y-%m-%d)"
  echo -e "\n${YELLOW}CUENTAS OPENVPN${NC}"
  if [[ ! -s "$OVPN_USER_DB" ]]; then echo "  (sin cuentas)"; pause_return; return; fi
  awk '{print " [" NR "] Usuario: " $1 " | Exp: " $3}' "$OVPN_USER_DB"
  total_active=$(awk -v d="$today" '$3 >= d {c++} END {print c+0}' "$OVPN_USER_DB" 2>/dev/null || echo 0)
  total=$(wc -l < "$OVPN_USER_DB")
  echo -e " Total Cuentas Activas: ${YELLOW}${total_active}${NC} de ${total}"
  pause_return
}

show_openvpn() {
  local show_id show_user total
  [[ -s "$OVPN_USER_DB" ]] || { echo -e "${RED}No hay cuentas OpenVPN.${NC}"; pause_return; return; }
  awk '{print " [" NR "] Usuario: " $1 " | Exp: " $3}' "$OVPN_USER_DB"
  read -rp " ID a mostrar: " show_id
  [[ "$show_id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  total=$(wc -l < "$OVPN_USER_DB")
  (( show_id >= 1 && show_id <= total )) || { echo -e "${RED}ID fuera de rango.${NC}"; pause_return; return; }
  show_user=$(awk -v id="$show_id" 'NR==id{print $1}' "$OVPN_USER_DB")
  if [[ -s "$OVPN_CLIENTS_DIR/$show_user-tcp.ovpn" ]]; then
    echo -e "${YELLOW}--- Archivo .ovpn TCP de $show_user (copiar tal cual) ---${NC}"
    cat "$OVPN_CLIENTS_DIR/$show_user-tcp.ovpn"
  else
    echo -e "${RED}Error: no se encontró el .ovpn TCP de $show_user.${NC}"
  fi
  if [[ -s "$OVPN_CLIENTS_DIR/$show_user-udp.ovpn" ]]; then
    echo -e "${YELLOW}--- Archivo .ovpn UDP de $show_user (copiar tal cual) ---${NC}"
    cat "$OVPN_CLIENTS_DIR/$show_user-udp.ovpn"
  fi
  pause_return
}

# --- IKEV2 MANAGEMENT FUNCTIONS ---
# BD canónica de 3 campos (usuario contraseña expiración). Contraseña
# VISIBLE por la regla de Pedro. El cliente es la VPN nativa del
# teléfono: sin app, sin archivo que copiar.
add_ikev2() {
  local new_user new_pass days exp_date _limit _snap
  echo -e "\n${YELLOW}AGREGAR CUENTA IKEv2${NC}"
  read -rp " Nombre de usuario: " new_user
  if ! valid_username "$new_user"; then echo -e "${RED}Error: usuario inválido (letra inicial, 3-32 caracteres, letras/números/_ . -).${NC}"; pause_return; return; fi
  if awk -v u="$new_user" '$1 == u {found=1} END {exit !found}' "$IKEV2_USER_DB" 2>/dev/null; then
    echo -e "\n${RED}Error: El usuario ya existe!${NC}"
    pause_return; return
  fi
  read -rp " Ingresa Contraseña: " new_pass
  if [[ -z "$new_pass" ]]; then echo -e "${RED}Error: La contraseña no puede estar vacía.${NC}"; pause_return; return; fi
  if (( ${#new_pass} < 4 || ${#new_pass} > 64 )); then echo -e "${RED}Error: La contraseña debe tener entre 4 y 64 caracteres.${NC}"; pause_return; return; fi
  if [[ "$new_pass" =~ [[:space:]] ]]; then echo -e "${RED}Error: La contraseña no puede contener espacios.${NC}"; pause_return; return; fi
  if ! confirm_secret "$new_pass" "la contraseña"; then pause_return; return; fi
  read -rp " Validez (Dias): " days
  if ! valid_days "$days"; then echo -e "${RED}Error: Días inválidos (número mayor que 0).${NC}"; pause_return; return; fi
  if ! prompt_conn_limit "Límite de conexiones" 1; then echo -e "${RED}Error: Límite inválido.${NC}"; pause_return; return; fi
  _limit="$PROMPT_CONN_LIMIT"
  exp_date=$(date -d "+${days} days" +"%Y-%m-%d") || { echo -e "${RED}Error: no se pudo calcular la expiración.${NC}"; pause_return; return; }
  nexora_tunnel_lock_acquire /run/lock/ikev2-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de IKEv2.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  if atomic_append_db "$IKEV2_USER_DB" "$new_user $new_pass $exp_date"; then
    ikev2_limit_set "$new_user" "$_limit"
    /usr/local/bin/ikev2-sync 2>/dev/null || echo -e "${YELLOW}Advertencia: no se pudo aplicar ikev2-sync; la cuenta quedó guardada pero strongSwan no la ha cargado.${NC}"
    echo -e "\n${GREEN}✔ Cuenta IKEv2 agregada. Expira: $exp_date${NC}"
    echo -e "${YELLOW}--- Configuración en el teléfono (VPN nativa, sin app) ---${NC}"
    echo -e " Tipo: IKEv2\n Servidor: $DOMAIN\n Usuario: $new_user\n Contraseña: $new_pass"
  else
    echo -e "${RED}Error: no se pudo actualizar la base de usuarios de IKEv2.${NC}"
  fi
  pause_return
}

del_ikev2() {
  local del_id del_user total _snap
  [[ -s "$IKEV2_USER_DB" ]] || { echo -e "${RED}No hay cuentas IKEv2.${NC}"; pause_return; return; }
  awk '{print " [" NR "] Usuario: " $1 " | Exp: " $3}' "$IKEV2_USER_DB"
  read -rp " ID a eliminar: " del_id
  [[ "$del_id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  total=$(wc -l < "$IKEV2_USER_DB")
  (( del_id >= 1 && del_id <= total )) || { echo -e "${RED}ID fuera de rango.${NC}"; pause_return; return; }
  del_user=$(awk -v id="$del_id" 'NR==id{print $1}' "$IKEV2_USER_DB")
  nexora_tunnel_lock_acquire /run/lock/ikev2-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de IKEv2.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  if atomic_remove_db_line "$IKEV2_USER_DB" "$del_id"; then
    ikev2_limit_del "$del_user"
    /usr/local/bin/ikev2-sync 2>/dev/null || echo -e "${YELLOW}Advertencia: no se pudo aplicar ikev2-sync; el usuario quedó eliminado pero strongSwan no lo ha aplicado.${NC}"
    echo -e "${GREEN}✔ Cuenta IKEv2 eliminada.${NC}"
  else
    echo -e "${RED}Error: no se pudo eliminar la cuenta IKEv2.${NC}"
  fi
  pause_return
}

extend_ikev2() {
  local ext_id ext_days current_exp base new_exp total _snap
  [[ -s "$IKEV2_USER_DB" ]] || { echo -e "${RED}No hay cuentas IKEv2.${NC}"; pause_return; return; }
  awk '{print " [" NR "] Usuario: " $1 " | Exp: " $3}' "$IKEV2_USER_DB"
  read -rp " ID a extender: " ext_id
  [[ "$ext_id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  total=$(wc -l < "$IKEV2_USER_DB")
  (( ext_id >= 1 && ext_id <= total )) || { echo -e "${RED}ID fuera de rango.${NC}"; pause_return; return; }
  current_exp=$(awk -v id="$ext_id" 'NR==id{print $3}' "$IKEV2_USER_DB")
  read -rp " Días a Agregar: " ext_days
  if ! valid_days "$ext_days"; then echo -e "${RED}Error: Días inválidos (número mayor que 0).${NC}"; pause_return; return; fi
  base="$(date +%Y-%m-%d)"
  if [[ -n "$current_exp" && "$current_exp" > "$base" ]]; then base="$current_exp"; fi
  new_exp=$(date -d "$base +$ext_days days" +%Y-%m-%d) || { echo -e "${RED}Error: no se pudo calcular la nueva expiración.${NC}"; pause_return; return; }
  nexora_tunnel_lock_acquire /run/lock/ikev2-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de IKEv2.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  if atomic_update_db_line_expiry "$IKEV2_USER_DB" "$ext_id" "$new_exp"; then
    echo -e "${GREEN}✔ Extendido Exitosamente.${NC}\nNueva Expiración: $new_exp"
  else
    echo -e "${RED}Error: no se pudo extender la cuenta.${NC}"
  fi
  pause_return
}

list_ikev2() {
  local today total_active total
  today="$(date +%Y-%m-%d)"
  echo -e "\n${YELLOW}CUENTAS IKEv2${NC}"
  if [[ ! -s "$IKEV2_USER_DB" ]]; then echo "  (sin cuentas)"; pause_return; return; fi
  awk '{print " [" NR "] Usuario: " $1 " | Exp: " $3}' "$IKEV2_USER_DB"
  total_active=$(awk -v d="$today" '$3 >= d {c++} END {print c+0}' "$IKEV2_USER_DB" 2>/dev/null || echo 0)
  total=$(wc -l < "$IKEV2_USER_DB")
  echo -e " Total Cuentas Activas: ${YELLOW}${total_active}${NC} de ${total}"
  pause_return
}

show_ikev2() {
  local show_id show_user show_pass total
  [[ -s "$IKEV2_USER_DB" ]] || { echo -e "${RED}No hay cuentas IKEv2.${NC}"; pause_return; return; }
  awk '{print " [" NR "] Usuario: " $1 " | Exp: " $3}' "$IKEV2_USER_DB"
  read -rp " ID a mostrar: " show_id
  [[ "$show_id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  total=$(wc -l < "$IKEV2_USER_DB")
  (( show_id >= 1 && show_id <= total )) || { echo -e "${RED}ID fuera de rango.${NC}"; pause_return; return; }
  show_user=$(awk -v id="$show_id" 'NR==id{print $1}' "$IKEV2_USER_DB")
  show_pass=$(awk -v id="$show_id" 'NR==id{print $2}' "$IKEV2_USER_DB")
  echo -e "${YELLOW}--- Configuración IKEv2 de $show_user (VPN nativa del teléfono) ---${NC}"
  echo -e " Tipo: IKEv2\n Servidor: $DOMAIN\n Usuario: $show_user\n Contraseña: $show_pass"
  echo -e " Android: Ajustes → Red e Internet → VPN → + → IKEv2/IPSec MSCHAPv2"
  echo -e " iPhone: Ajustes → General → VPN → Añadir configuración → IKEv2"
  pause_return
}

# --- OPENCONNECT MANAGEMENT FUNCTIONS ---
# BD canónica de 3 campos (usuario contraseña expiración). Contraseña
# VISIBLE por la regla de Pedro. Cliente: OpenConnect / AnyConnect.
add_openconnect() {
  local new_user new_pass days exp_date _limit _snap
  echo -e "\n${YELLOW}AGREGAR CUENTA OPENCONNECT${NC}"
  read -rp " Nombre de usuario: " new_user
  if ! valid_username "$new_user"; then echo -e "${RED}Error: usuario inválido (letra inicial, 3-32 caracteres, letras/números/_ . -).${NC}"; pause_return; return; fi
  if awk -v u="$new_user" '$1 == u {found=1} END {exit !found}' "$OCSERV_USER_DB" 2>/dev/null; then
    echo -e "\n${RED}Error: El usuario ya existe!${NC}"
    pause_return; return
  fi
  read -rp " Ingresa Contraseña: " new_pass
  if [[ -z "$new_pass" ]]; then echo -e "${RED}Error: La contraseña no puede estar vacía.${NC}"; pause_return; return; fi
  if (( ${#new_pass} < 4 || ${#new_pass} > 64 )); then echo -e "${RED}Error: La contraseña debe tener entre 4 y 64 caracteres.${NC}"; pause_return; return; fi
  if [[ "$new_pass" =~ [[:space:]] ]]; then echo -e "${RED}Error: La contraseña no puede contener espacios.${NC}"; pause_return; return; fi
  if ! confirm_secret "$new_pass" "la contraseña"; then pause_return; return; fi
  read -rp " Validez (Dias): " days
  if ! valid_days "$days"; then echo -e "${RED}Error: Días inválidos (número mayor que 0).${NC}"; pause_return; return; fi
  if ! prompt_conn_limit "Límite de conexiones" 1; then echo -e "${RED}Error: Límite inválido.${NC}"; pause_return; return; fi
  _limit="$PROMPT_CONN_LIMIT"
  exp_date=$(date -d "+${days} days" +"%Y-%m-%d") || { echo -e "${RED}Error: no se pudo calcular la expiración.${NC}"; pause_return; return; }
  nexora_tunnel_lock_acquire /run/lock/openconnect-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de OpenConnect.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  if atomic_append_db "$OCSERV_USER_DB" "$new_user $new_pass $exp_date"; then
    openconnect_limit_set "$new_user" "$_limit"
    /usr/local/bin/ocserv-sync 2>/dev/null || echo -e "${YELLOW}Advertencia: no se pudo aplicar ocserv-sync; la cuenta quedó guardada pero ocserv no la ha cargado.${NC}"
    echo -e "\n${GREEN}✔ Cuenta OpenConnect agregada. Expira: $exp_date${NC}"
    echo -e "${YELLOW}--- Configuración del cliente (OpenConnect / AnyConnect) ---${NC}"
    echo -e " Servidor: $DOMAIN:8447\n Usuario: $new_user\n Contraseña: $new_pass"
  else
    echo -e "${RED}Error: no se pudo actualizar la base de usuarios de OpenConnect.${NC}"
  fi
  pause_return
}

del_openconnect() {
  local del_id del_user total _snap
  [[ -s "$OCSERV_USER_DB" ]] || { echo -e "${RED}No hay cuentas OpenConnect.${NC}"; pause_return; return; }
  awk '{print " [" NR "] Usuario: " $1 " | Exp: " $3}' "$OCSERV_USER_DB"
  read -rp " ID a eliminar: " del_id
  [[ "$del_id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  total=$(wc -l < "$OCSERV_USER_DB")
  (( del_id >= 1 && del_id <= total )) || { echo -e "${RED}ID fuera de rango.${NC}"; pause_return; return; }
  del_user=$(awk -v id="$del_id" 'NR==id{print $1}' "$OCSERV_USER_DB")
  nexora_tunnel_lock_acquire /run/lock/openconnect-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de OpenConnect.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  if atomic_remove_db_line "$OCSERV_USER_DB" "$del_id"; then
    openconnect_limit_del "$del_user"
    /usr/local/bin/ocserv-sync 2>/dev/null || echo -e "${YELLOW}Advertencia: no se pudo aplicar ocserv-sync; el usuario quedó eliminado pero ocserv no lo ha aplicado.${NC}"
    echo -e "${GREEN}✔ Cuenta OpenConnect eliminada.${NC}"
  else
    echo -e "${RED}Error: no se pudo eliminar la cuenta OpenConnect.${NC}"
  fi
  pause_return
}

extend_openconnect() {
  local ext_id ext_days current_exp base new_exp total _snap
  [[ -s "$OCSERV_USER_DB" ]] || { echo -e "${RED}No hay cuentas OpenConnect.${NC}"; pause_return; return; }
  awk '{print " [" NR "] Usuario: " $1 " | Exp: " $3}' "$OCSERV_USER_DB"
  read -rp " ID a extender: " ext_id
  [[ "$ext_id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  total=$(wc -l < "$OCSERV_USER_DB")
  (( ext_id >= 1 && ext_id <= total )) || { echo -e "${RED}ID fuera de rango.${NC}"; pause_return; return; }
  current_exp=$(awk -v id="$ext_id" 'NR==id{print $3}' "$OCSERV_USER_DB")
  read -rp " Días a Agregar: " ext_days
  if ! valid_days "$ext_days"; then echo -e "${RED}Error: Días inválidos (número mayor que 0).${NC}"; pause_return; return; fi
  base="$(date +%Y-%m-%d)"
  if [[ -n "$current_exp" && "$current_exp" > "$base" ]]; then base="$current_exp"; fi
  new_exp=$(date -d "$base +$ext_days days" +%Y-%m-%d) || { echo -e "${RED}Error: no se pudo calcular la nueva expiración.${NC}"; pause_return; return; }
  nexora_tunnel_lock_acquire /run/lock/openconnect-config.lock || { echo -e "${RED}Error: no se pudo bloquear la configuración de OpenConnect.${NC}"; pause_return; return; }
  trap 'nexora_tunnel_lock_release' RETURN
  _snap=$(backup_snapshot_quiet) || { echo -e "${RED}Error: no se pudo crear el respaldo previo; no se modifica nada.${NC}"; pause_return; return; }
  echo -e "Respaldo previo: ${_snap} (restaurar: tar -xzf ${_snap} -C /)"
  if atomic_update_db_line_expiry "$OCSERV_USER_DB" "$ext_id" "$new_exp"; then
    echo -e "${GREEN}✔ Extendido Exitosamente.${NC}\nNueva Expiración: $new_exp"
  else
    echo -e "${RED}Error: no se pudo extender la cuenta.${NC}"
  fi
  pause_return
}

list_openconnect() {
  local today total_active total
  today="$(date +%Y-%m-%d)"
  echo -e "\n${YELLOW}CUENTAS OPENCONNECT${NC}"
  if [[ ! -s "$OCSERV_USER_DB" ]]; then echo "  (sin cuentas)"; pause_return; return; fi
  awk '{print " [" NR "] Usuario: " $1 " | Exp: " $3}' "$OCSERV_USER_DB"
  total_active=$(awk -v d="$today" '$3 >= d {c++} END {print c+0}' "$OCSERV_USER_DB" 2>/dev/null || echo 0)
  total=$(wc -l < "$OCSERV_USER_DB")
  echo -e " Total Cuentas Activas: ${YELLOW}${total_active}${NC} de ${total}"
  pause_return
}

show_openconnect() {
  local show_id show_user show_pass total
  [[ -s "$OCSERV_USER_DB" ]] || { echo -e "${RED}No hay cuentas OpenConnect.${NC}"; pause_return; return; }
  awk '{print " [" NR "] Usuario: " $1 " | Exp: " $3}' "$OCSERV_USER_DB"
  read -rp " ID a mostrar: " show_id
  [[ "$show_id" =~ ^[0-9]+$ ]] || { echo -e "${RED}ID inválido.${NC}"; pause_return; return; }
  total=$(wc -l < "$OCSERV_USER_DB")
  (( show_id >= 1 && show_id <= total )) || { echo -e "${RED}ID fuera de rango.${NC}"; pause_return; return; }
  show_user=$(awk -v id="$show_id" 'NR==id{print $1}' "$OCSERV_USER_DB")
  show_pass=$(awk -v id="$show_id" 'NR==id{print $2}' "$OCSERV_USER_DB")
  echo -e "${YELLOW}--- Configuración OpenConnect de $show_user (cliente OpenConnect / AnyConnect) ---${NC}"
  echo -e " Servidor: $DOMAIN:8447\n Usuario: $show_user\n Contraseña: $show_pass"
  pause_return
}

# --- D. Menú principal (ANCLA: tras la línea
#     echo -e "  [${YELLOW}11${NC}] Reiniciar Servidor") ---
#   echo -e "  [${YELLOW}12${NC}] Gestión de Peers WireGuard (UDP)"
#   echo -e "  [${YELLOW}13${NC}] Gestión de Cuentas OpenVPN"
#   echo -e "  [${YELLOW}14${NC}] Gestión de Cuentas IKEv2 (VPN nativa)"
#   echo -e "  [${YELLOW}15${NC}] Gestión de Cuentas OpenConnect"
# ANCLA case: tras el brazo "11) clear; read -rp ..." y antes de
# "0|00) clear; exit 0 ;;" — insertar estos brazos:
#    12)
#      while true; do
#        clear; echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}\n                   ${BOLD}GESTIÓN DE PEERS WIREGUARD${NC}\n${CYAN}══════════════════════════════════════════════════════════════${NC}"
#        echo -e "  [${YELLOW}1${NC}] Agregar Peer WireGuard\n  [${YELLOW}2${NC}] Renovar Peer WireGuard\n  [${YELLOW}3${NC}] Eliminar Peer WireGuard\n  [${YELLOW}4${NC}] Listar Todos Los Peers\n  [${YELLOW}5${NC}] Mostrar Configuración del Cliente\n  [${YELLOW}0${NC}] Atrás\n"
#        read -rp "  ► Opción: " sub; case "$sub" in 1) add_wireguard;; 2) extend_wireguard;; 3) del_wireguard;; 4) list_wireguard;; 5) show_wireguard;; 0) break;; *) echo -e "${RED}Opción inválida.${NC}"; sleep 1;; esac
#      done ;;
#    13)
#      while true; do
#        clear; echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}\n                   ${BOLD}GESTIÓN DE CUENTAS OPENVPN${NC}\n${CYAN}══════════════════════════════════════════════════════════════${NC}"
#        echo -e "  [${YELLOW}1${NC}] Agregar Cuenta OpenVPN\n  [${YELLOW}2${NC}] Renovar Cuenta OpenVPN\n  [${YELLOW}3${NC}] Eliminar Cuenta OpenVPN\n  [${YELLOW}4${NC}] Listar Todas Las Cuentas\n  [${YELLOW}5${NC}] Mostrar Archivo .ovpn\n  [${YELLOW}0${NC}] Atrás\n"
#        read -rp "  ► Opción: " sub; case "$sub" in 1) add_openvpn;; 2) extend_openvpn;; 3) del_openvpn;; 4) list_openvpn;; 5) show_openvpn;; 0) break;; *) echo -e "${RED}Opción inválida.${NC}"; sleep 1;; esac
#      done ;;
#    14)
#      while true; do
#        clear; echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}\n                   ${BOLD}GESTIÓN DE CUENTAS IKEv2${NC}\n${CYAN}══════════════════════════════════════════════════════════════${NC}"
#        echo -e "  [${YELLOW}1${NC}] Agregar Cuenta IKEv2\n  [${YELLOW}2${NC}] Renovar Cuenta IKEv2\n  [${YELLOW}3${NC}] Eliminar Cuenta IKEv2\n  [${YELLOW}4${NC}] Listar Todas Las Cuentas\n  [${YELLOW}5${NC}] Mostrar Datos de Conexión\n  [${YELLOW}0${NC}] Atrás\n"
#        read -rp "  ► Opción: " sub; case "$sub" in 1) add_ikev2;; 2) extend_ikev2;; 3) del_ikev2;; 4) list_ikev2;; 5) show_ikev2;; 0) break;; *) echo -e "${RED}Opción inválida.${NC}"; sleep 1;; esac
#      done ;;
#    15)
#      while true; do
#        clear; echo -e "${CYAN}══════════════════════════════════════════════════════════════${NC}\n                   ${BOLD}GESTIÓN DE CUENTAS OPENCONNECT${NC}\n${CYAN}══════════════════════════════════════════════════════════════${NC}"
#        echo -e "  [${YELLOW}1${NC}] Agregar Cuenta OpenConnect\n  [${YELLOW}2${NC}] Renovar Cuenta OpenConnect\n  [${YELLOW}3${NC}] Eliminar Cuenta OpenConnect\n  [${YELLOW}4${NC}] Listar Todas Las Cuentas\n  [${YELLOW}5${NC}] Mostrar Datos de Conexión\n  [${YELLOW}0${NC}] Atrás\n"
#        read -rp "  ► Opción: " sub; case "$sub" in 1) add_openconnect;; 2) extend_openconnect;; 3) del_openconnect;; 4) list_openconnect;; 5) show_openconnect;; 0) break;; *) echo -e "${RED}Opción inválida.${NC}"; sleep 1;; esac
#      done ;;
# NOTA: test-menu-parity.sh hoy solo comprueba las etiquetas 00–11 del
# menú heredado; el coordinador debe extenderlo a 12–15 (etiqueta única
# + brazo de case) con el mismo patrón del chequeo 05-duplicado.

# --- E. Puertos en draw_header (ANCLA: tras la línea
#     printf "  ${WHITE}• %-12s${NC} ${GREEN}%-22s${NC} ${WHITE}• %-13s${NC} ${GREEN}%s${NC}\n" "ZiVPN:" "6000-19999") ---
#   printf "  ${WHITE}• %-12s${NC} ${GREEN}%-22s${NC} ${WHITE}• %-13s${NC} ${GREEN}%s${NC}\n" "WireGuard:" "51820/UDP" "OpenVPN:" "1194/TCP+UDP"
#   printf "  ${WHITE}• %-12s${NC} ${GREEN}%-22s${NC} ${WHITE}• %-13s${NC} ${GREEN}%s${NC}\n" "IKEv2:" "500,4500/UDP" "OpenConnect:" "8447/TCP"

# --- F. Control de servicios (ANCLA: en service_control_menu, tras la
#     línea [07] Reiniciar Multiplexor; y en el case, tras el brazo 7|07) ---
#   echo -e "  [${YELLOW}08${NC}] Reiniciar VPN Clásicas (WireGuard / OpenVPN / IKEv2 / OpenConnect)"
#   8|08) restart_service "wg-quick@wg0 openvpn-server@server-tcp openvpn-server@server-udp strongswan-starter ocserv" "VPN Clásicas"; pause_return ;;
# Y en el brazo "1|01) Reiniciar Todos Los Servicios": añadir a la
# lista de servicios: wg-quick@wg0 openvpn-server@server-tcp
# openvpn-server@server-udp strongswan-starter ocserv
# (además de los servicios NAT oneshot, que no se reinician: son
# Type=oneshot y solo se ejecutan al arrancar o con systemctl start).

# --- G. Respaldos (ANCLA: en backup_snapshot_quiet, la línea
#     for d in /etc/ssh /etc/stunnel ... /etc/xray; do) ---
# Añadir a la lista de directorios: /etc/wireguard /etc/openvpn
# /etc/ipsec.d /etc/ocserv /etc/nexora-tunnel
