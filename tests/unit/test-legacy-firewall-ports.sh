#!/usr/bin/env bash
# Regresión del firewall legacy (2026-12-01): los puertos NTLS de Xray
# (TCP 80/8080/8880, inbound vless-plain-public) deben estar en la lista
# de puertos TCP permitidos. La reinstalación legacy aplica
# `iptables -P INPUT DROP`; sin estos puertos, las cuentas VMess/VLESS
# sin TLS agotan el tiempo (el firewall tira los paquetes en silencio)
# mientras la SSH por el 443 sigue conectando. Si un cambio futuro los
# quita, este test falla en CI.
# Se comprueba en el módulo fuente (legacy/modules/40-base.sh) Y en el
# instalador ensamblado (legacy/install-all.sh): si el ensamblado queda
# obsoleto, el test también falla.
set -u
umask 077
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
MODULE="$ROOT/legacy/modules/40-base.sh"
INSTALLER="$ROOT/legacy/install-all.sh"
FAILURES=0
CHECKS=0

ok()   { CHECKS=$((CHECKS + 1)); printf 'ok %s\n' "$1"; }
fail() { CHECKS=$((CHECKS + 1)); FAILURES=$((FAILURES + 1)); printf 'FAIL %s\n' "$1" >&2; }

# Extrae la línea _nexora_tunnel_fw_tcp_ports=(...) de un archivo y comprueba
# que contiene el puerto dado como token (no como subcadena: 80 no es 8080).
port_in_tcp_list() { # port_in_tcp_list <puerto> <archivo>
  local port="$1" file="$2" line
  line="$(grep -F '_nexora_tunnel_fw_tcp_ports=(' "$file" | head -n 1)"
  [[ -n "$line" ]] || return 1
  printf '%s' "$line" | grep -Eq "(^|[[:space:]])${port}([[:space:]]|\\))"
}

for port in 80 8080 8880 8443 8388 8389 1194 8447 8444 8445 8446 9999; do
  if port_in_tcp_list "$port" "$MODULE"; then
    ok "TCP $port en la lista del módulo 40-base.sh"
  else
    fail "TCP $port en la lista del módulo 40-base.sh"
  fi
  if port_in_tcp_list "$port" "$INSTALLER"; then
    ok "TCP $port en la lista del instalador ensamblado"
  else
    fail "TCP $port en la lista del instalador ensamblado"
  fi
done

port_in_udp_list() { # port_in_udp_list <puerto> <archivo>
  local port="$1" file="$2" line
  line="$(grep -F '_nexora_tunnel_fw_udp_ports=(' "$file" | head -n 1)"
  [[ -n "$line" ]] || return 1
  printf '%s' "$line" | grep -Eq "(^|[[:space:]])${port}([[:space:]]|\))"
}

for port in 8388 8389 51820 1194 500 4500 9999; do
  if port_in_udp_list "$port" "$MODULE"; then
    ok "UDP $port en la lista del módulo 40-base.sh"
  else
    fail "UDP $port en la lista del módulo 40-base.sh"
  fi
  if port_in_udp_list "$port" "$INSTALLER"; then
    ok "UDP $port en la lista del instalador ensamblado"
  else
    fail "UDP $port en la lista del instalador ensamblado"
  fi
done

# Sanidad: la lista no se vació ni se rompió al añadir los puertos.
if port_in_tcp_list 443 "$MODULE" && port_in_tcp_list 443 "$INSTALLER"; then
  ok "TCP 443 sigue en la lista (módulo y ensamblado)"
else
  fail "TCP 443 sigue en la lista (módulo y ensamblado)"
fi
if grep -q '_nexora_tunnel_fw_add INPUT -p tcp --dport "\$_fw_port" -j ACCEPT' "$MODULE" &&
   grep -q '_nexora_tunnel_fw_add INPUT -p tcp --dport "\$_fw_port" -j ACCEPT' "$INSTALLER"; then
  ok "patrón idempotente _nexora_tunnel_fw_add intacto (módulo y ensamblado)"
else
  fail "patrón idempotente _nexora_tunnel_fw_add intacto (módulo y ensamblado)"
fi
if grep -q 'iptables -P INPUT DROP' "$MODULE" &&
   grep -q 'iptables -P INPUT DROP' "$INSTALLER"; then
  ok "política DROP por defecto intacta (módulo y ensamblado)"
else
  fail "política DROP por defecto intacta (módulo y ensamblado)"
fi
# El comentario que ata los puertos a Xray NTLS debe existir en el módulo.
if grep -q 'Xray NTLS (vless-plain-public)' "$MODULE"; then
  ok "comentario Xray NTLS presente en el módulo"
else
  fail "comentario Xray NTLS presente en el módulo"
fi

printf 'legacy firewall ports: %s/%s checks ok\n' "$((CHECKS - FAILURES))" "$CHECKS"
exit "$FAILURES"
