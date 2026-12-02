#!/usr/bin/env bash

nat_primary_interface() {
  ip -4 route show default 2>/dev/null | awk 'NR==1 {print $5}'
}

nat_profile_values() {
  local profile="$1"
  case "$profile" in
    zivpn)
      printf '%s %s %s %s\n' \
        "${NEXORA_TUNNEL_ZIVPN_NAT_START:-6000}" \
        "${NEXORA_TUNNEL_ZIVPN_NAT_END:-19999}" \
        "${NEXORA_TUNNEL_ZIVPN_PORT:-5667}" \
        "${NEXORA_TUNNEL_ZIVPN_NAT_EXEMPT:-}"
      ;;
    hysteria1)
      printf '%s %s %s %s\n' \
        "${NEXORA_TUNNEL_HYSTERIA1_NAT_START:-20000}" \
        "${NEXORA_TUNNEL_HYSTERIA1_NAT_END:-50000}" \
        "${NEXORA_TUNNEL_HYSTERIA1_PORT:-36712}" \
        "${NEXORA_TUNNEL_HYSTERIA1_NAT_EXEMPT:-36713,36717}"
      ;;
    *) die "Perfil NAT desconocido: $profile" ;;
  esac
}

nat_exemption_ports() {
  local values="${1:-}" port
  [[ -n "$values" ]] || return 0
  IFS=',' read -r -a ports <<< "$values"
  for port in "${ports[@]}"; do
    [[ -n "$port" ]] && printf '%s\n' "$port"
  done
}

nat_validate_values() {
  local start="$1" end="$2" target="$3" exemptions="${4:-}" exempt
  [[ "$start" =~ ^[0-9]+$ && "$end" =~ ^[0-9]+$ && "$target" =~ ^[0-9]+$ ]] || die "El perfil NAT contiene puertos no numéricos."
  ((start >= 1 && start <= 65535 && end >= start && end <= 65535 && target >= 1 && target <= 65535)) \
    || die "El rango o destino NAT está fuera de límites."
  while read -r exempt; do
    [[ "$exempt" =~ ^[0-9]+$ ]] || die "El puerto exento NAT no es numérico: $exempt"
    ((exempt >= 1 && exempt <= 65535)) || die "El puerto exento NAT está fuera de límites: $exempt"
  done < <(nat_exemption_ports "$exemptions")
}

nat_rule_tag() {
  printf 'nexora-tunnel-nat:%s' "$1"
}

# INF-L6: la interfaz usada al instalar se guarda en el archivo de estado del
# módulo (/var/lib/nexora-tunnel/nat/<perfil>.interface). nat_remove ya no depende
# de la ruta por defecto actual: borra por etiqueta de comentario (iptables)
# o por handle (nft), sin importar la interfaz con la que se creó la regla.
nat_state_dir() {
  printf '%s' "${NEXORA_TUNNEL_NAT_STATE_DIR:-$NEXORA_TUNNEL_STATE/nat}"
}

nat_state_file() {
  printf '%s/%s.interface' "$(nat_state_dir)" "$1"
}

nat_record_interface() {
  local profile="$1" interface="$2"
  [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] && return 0
  install -d -m 700 "$(nat_state_dir)"
  printf '%s\n' "$interface" > "$(nat_state_file "$profile")"
  chmod 600 "$(nat_state_file "$profile")"
}

nat_stored_interface() {
  local profile="$1" interface=""
  [[ -r "$(nat_state_file "$profile")" ]] || return 1
  interface="$(tr -d '\r\n' < "$(nat_state_file "$profile")")"
  [[ "$interface" =~ ^[A-Za-z0-9_.-]+$ ]] || return 1
  printf '%s' "$interface"
}

# Borra todas las reglas PREROUTING cuyo comentario contiene la etiqueta, sin
# importar la interfaz. El listado viene de iptables, así que la división en
# palabras es intencionada (la especificación de la regla se reconstruye).
nat_delete_tagged_iptables_rules() {
  local tag="$1" rule spec
  local -a args
  while IFS= read -r rule; do
    [[ "$rule" == *"$tag"* ]] || continue
    spec="${rule#-A PREROUTING }"
    [[ "$spec" != "$rule" ]] || continue
    read -r -a args <<< "$spec"
    iptables -t nat -D PREROUTING "${args[@]}" >/dev/null 2>&1 || true
  done < <(iptables -t nat -S PREROUTING 2>/dev/null || true)
}

nat_delete_tagged_nft_rules() {
  local tag="$1" handle
  while read -r handle; do
    [[ "$handle" =~ ^[0-9]+$ ]] || continue
    nft delete rule inet nexora_tunnel_nat prerouting handle "$handle" >/dev/null 2>&1 || true
  done < <({ nat_nft_chain | grep -F "$tag" | sed -n 's/.* handle \([0-9][0-9]*\)$/\1/p'; } || true)
}

nat_nft_chain() {
  nft -a list chain inet nexora_tunnel_nat prerouting 2>/dev/null || true
}

nat_apply() {
  local profile="$1" start end target exemptions interface backend tag quoted_tag output exempt exempt_tag quoted_exempt
  read -r start end target exemptions < <(nat_profile_values "$profile")
  nat_validate_values "$start" "$end" "$target" "$exemptions"
  interface="$(nat_primary_interface)"
  [[ -n "$interface" ]] || die "No se pudo determinar la interfaz pública para NAT."
  backend="$(firewall_backend)" || die "No existe un backend de firewall preparado."
  tag="$(nat_rule_tag "$profile")"
  quoted_tag="\"$tag\""
  log_info "NAT $profile: UDP $start-$end -> $target mediante $backend"
  [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] && return 0
  # Antes de añadir, borrar cualquier regla con la etiqueta (p. ej. de una
  # instalación anterior con otra interfaz): así no quedan duplicados que
  # hagan sombra a la regla nueva ni reglas huérfanas apuntando a la interfaz
  # vieja.
  case "$backend" in
    nft)
      nft list table inet nexora_tunnel_nat >/dev/null 2>&1 || nft add table inet nexora_tunnel_nat
      nft list chain inet nexora_tunnel_nat prerouting >/dev/null 2>&1 \
        || nft 'add chain inet nexora_tunnel_nat prerouting { type nat hook prerouting priority dstnat; policy accept; }'
      nat_delete_tagged_nft_rules "$tag"
      output="$(nat_nft_chain)"
      while read -r exempt; do
        exempt_tag="${tag}:exempt:${exempt}"
        quoted_exempt="\"$exempt_tag\""
        if ! grep -Fq "comment \"$exempt_tag\"" <<< "$output"; then
          nft add rule inet nexora_tunnel_nat prerouting iifname "$interface" udp dport "$exempt" return comment "$quoted_exempt"
          output="$(nat_nft_chain)"
        fi
      done < <(nat_exemption_ports "$exemptions")
      if ! grep -Fq "comment \"$tag\"" <<< "$output"; then
        nft add rule inet nexora_tunnel_nat prerouting iifname "$interface" udp dport "$start-$end" dnat to ":$target" comment "$quoted_tag"
      fi
      ;;
    ufw|iptables)
      nat_delete_tagged_iptables_rules "$tag"
      while read -r exempt; do
        exempt_tag="${tag}:exempt:${exempt}"
        if ! iptables -t nat -C PREROUTING -i "$interface" -p udp --dport "$exempt" -m comment --comment "$exempt_tag" -j RETURN 2>/dev/null; then
          iptables -t nat -I PREROUTING 1 -i "$interface" -p udp --dport "$exempt" -m comment --comment "$exempt_tag" -j RETURN
        fi
      done < <(nat_exemption_ports "$exemptions")
      if ! iptables -t nat -C PREROUTING -i "$interface" -p udp --dport "$start:$end" -m comment --comment "$tag" -j DNAT --to-destination ":$target" 2>/dev/null; then
        iptables -t nat -A PREROUTING -i "$interface" -p udp --dport "$start:$end" -m comment --comment "$tag" -j DNAT --to-destination ":$target"
      fi
      ;;
  esac
  nat_record_interface "$profile" "$interface"
}

nat_remove() {
  local profile="$1" start end target exemptions backend tag stored_interface
  read -r start end target exemptions < <(nat_profile_values "$profile")
  nat_validate_values "$start" "$end" "$target" "$exemptions"
  # INF-L6: la interfaz guardada al instalar es informativa; el borrado es
  # por etiqueta y no depende de ella (si la interfaz por defecto cambió, las
  # reglas viejas se borran igualmente).
  stored_interface="$(nat_stored_interface "$profile" 2>/dev/null || true)"
  backend="$(firewall_backend)" || return 0
  tag="$(nat_rule_tag "$profile")"
  [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] && { log_dry "eliminar NAT $profile"; return 0; }
  log_info "NAT $profile: eliminando reglas etiquetadas $tag (interfaz registrada: ${stored_interface:-desconocida})"
  case "$backend" in
    nft)
      nat_delete_tagged_nft_rules "$tag"
      ;;
    ufw|iptables)
      nat_delete_tagged_iptables_rules "$tag"
      ;;
  esac
  rm -f "$(nat_state_file "$profile")"
}

nat_is_present() {
  local profile="$1" tag backend output
  tag="$(nat_rule_tag "$profile")"
  backend="$(firewall_backend 2>/dev/null)" || return 1
  case "$backend" in
    nft)
      output="$(nat_nft_chain)"
      grep -Fq "comment \"$tag\"" <<< "$output"
      ;;
    ufw|iptables)
      output="$(iptables-save -t nat 2>/dev/null || true)"
      grep -Eq -- "--comment (\"${tag}\"|${tag})([[:space:]]|$)" <<< "$output"
      ;;
  esac
}
