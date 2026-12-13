#!/usr/bin/env bash
set -Eeuo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
MENU="$ROOT/bin/nexora-tunnel-arm64-menu"
ACCOUNT="$ROOT/bin/nexora-tunnel-account"

bash -n "$MENU"
bash -n "$ACCOUNT"
bash -n "$ROOT/lib/account-display.sh"
bash -n "$ROOT/lib/account-runtime-guards.sh"

for text in \
  'MENÚ PRINCIPAL' \
  'Cuentas SSH' \
  'Cuentas Xray' \
  'Cuentas Hysteria' \
  'Cuentas Hysteria 2' \
  'Cuentas ZiVPN' \
  'Conexiones activas' \
  'Control de servicios' \
  'Backup y restaurar' \
  'Configuración avanzada' \
  'Mostrar credencial o enlaces'; do
  grep -Fq "$text" "$MENU" || {
    printf 'missing optimized menu function: %s\n' "$text" >&2
    exit 1
  }
done

grep -Fq 'nexora-tunnel-account show <protocolo> <usuario>' "$ACCOUNT"
grep -Fq 'source "$ROOT/lib/account-runtime-guards.sh"' "$ACCOUNT"
grep -Fq 'source "$ROOT/lib/account-display.sh"' "$ACCOUNT"

grep -Fq 'Contraseña SSH (visible):' "$ROOT/lib/account-runtime-guards.sh"
grep -Fq 'NEXORA_TUNNEL_ACCOUNT_SECRET' "$ROOT/lib/account-runtime-guards.sh"
grep -Fq 'account_ensure_ssh_ingress' "$ROOT/lib/account-runtime-guards.sh"
grep -Fq 'firewall_open_port tcp "$port" 0.0.0.0/0' "$ROOT/lib/account-runtime-guards.sh"
grep -Fq "account_display_compact 'SSH'" "$ROOT/lib/account-display.sh"
grep -Fq 'NEXORA_TUNNEL_PUBLIC_IPV4' "$ROOT/lib/account-display.sh"
grep -Fq 'NEXORA_TUNNEL_LICENSE_SUBJECT' "$ROOT/lib/account-display.sh"
grep -Fq 'Security List o NSG' "$ROOT/lib/account-display.sh"

# shellcheck disable=SC1091
source "$ROOT/lib/account-runtime-guards.sh"
tmp="$(account_xray_temp_file)"
[[ "$tmp" == *.json ]]
rm -f "$tmp"

secret="$(NEXORA_TUNNEL_ACCOUNT_SECRET='abc123' account_read_ssh_password)"
[[ "$secret" == 'abc123' ]]

# shellcheck disable=SC1091
source "$ROOT/lib/account-display.sh"
account_is_public_ipv4 149.130.209.224
! account_is_public_ipv4 10.0.0.121
! account_is_public_ipv4 172.16.0.10
! account_is_public_ipv4 192.168.1.20
[[ "$(NEXORA_TUNNEL_PUBLIC_IPV4=149.130.209.224 account_public_ipv4)" == 149.130.209.224 ]]

printf 'optimized administration menu, public IPv4 and SSH credential delivery: ok\n'

# --- Paridad etiqueta <-> brazo de case (BONUS) ---
# Cada opción mostrada por un menú debe tener su brazo en el case, y cada
# brazo debe corresponder a una opción mostrada. Sin esta comprobación, un
# cambio de etiqueta (p. ej. el [05] duplicado del menú heredado: [05] ZiVPN
# y [05] Monitorear a la vez) desplaza todas las opciones siguientes sin que
# ningún test lo note.

menu_section() {
  awk -v start="$1() {" 'index($0, start) == 1 {f=1} f {print} /^}/{if (f) exit}' "$MENU"
}

for fn in account_menu xray_menu connections_menu services_menu backup_menu utilities_menu advanced_menu main_menu; do
  section="$(menu_section "$fn")"
  [[ -n "$section" ]] || { printf 'missing menu function: %s\n' "$fn" >&2; exit 1; }
  # `pair` lleva DOS números por línea (pair 01 '...' 02 '...'): hay que
  # extraer ambos, no solo el primero.
  items="$({ grep -oE 'item [0-9]+' <<< "$section" | awk '{print $2 + 0}'; grep -E '^[[:space:]]*pair ' <<< "$section" | grep -oE '[0-9]{2}' | awk '{print $1 + 0}'; } | sort -un | tr '\n' ' ' || true)"
  # Los brazos solo cuentan al inicio de línea o tras `;;`: sin ese anclaje,
  # un grep interno como ':(22|299)' del menú de conexiones parecería un
  # brazo 22|299.
  arms="$(grep -oE '(^[[:space:]]*|;;[[:space:]]*)[0-9]+(\|[0-9]+)?\)' <<< "$section" | sed -E 's/^[^0-9]*//; s/\)//' | awk -F'|' '{for (i=1; i<=NF; i++) print $i + 0}' | sort -un | tr '\n' ' ' || true)"
  [[ "$items" == "$arms" ]] || {
    printf 'menu parity mismatch in %s: labels [%s] case arms [%s]\n' "$fn" "$items" "$arms" >&2
    exit 1
  }
  # MEN-M8: cada menú debe rechazar la opción inválida con feedback.
  grep -Fq '*) invalid_option "$op";' <<< "$section" || {
    printf 'missing *) invalid-option arm in %s\n' "$fn" >&2
    exit 1
  }
done

LEGACY="$ROOT/legacy/menu/menu.sh"
# Fase 2: el menú heredado vive como archivo real en legacy/menu/menu.sh
# (antes era un heredoc dentro de legacy/install-all.sh). El contenido
# es byte a byte el mismo, así que las anclas no cambian.
bash -n "$LEGACY"
# Bloque de etiquetas del menú principal heredado: desde draw_header hasta
# la lectura de la opción. Cada etiqueta 00..10 debe aparecer exactamente
# una vez (00..11, con [11] Actualizar panel): el duplicado [05] (ZiVPN y Monitorear con el mismo número) es la
# regresión que este test caza. Rediseño: el menú principal agrupa
# CLIENTES (01-03) y SERVIDOR (04-10); las cuentas de cada protocolo
# están en accounts_menu (Cuentas por protocolo), comprobado más abajo.
legacy_display="$(awk '/clear; draw_header; echo/{f=1} f{print} /Selecciona una opción/{if (f) exit}' "$LEGACY")"
[[ -n "$legacy_display" ]] || { printf 'legacy main menu display block not found\n' >&2; exit 1; }
# El case principal heredado (indentado con dos espacios; los case de los
# submenús van con cuatro) hasta su esac.
legacy_case="$(awk '/^  case "\$opt" in/{f=1} f{print} /^  esac$/{if (f) exit}' "$LEGACY")"
[[ -n "$legacy_case" ]] || { printf 'legacy main menu case not found\n' >&2; exit 1; }
for n in 00 01 02 03 04 05 06 07 08 09 10 11; do
  if [[ "$n" == 00 ]]; then
    label="[\${RED}${n}\${NC}]"
  else
    label="[\${BLUE}${n}\${NC}]"
  fi
  count="$(grep -oF "$label" <<< "$legacy_display" | wc -l || true)"
  [[ "$count" == 1 ]] || {
    printf 'legacy menu label %s appears %s times (expected exactly 1)\n' "$n" "$count" >&2
    exit 1
  }
  n10=$((10#$n))
  if ((n10 < 10)); then
    arm="${n10}|${n})"
  else
    arm="${n})"
  fi
  grep -Fq "$arm" <<< "$legacy_case" || {
    printf 'legacy menu label %s has no case arm %s\n' "$n" "$arm" >&2
    exit 1
  }
done

# Ninguna etiqueta de más en el menú principal (p. ej. un [12] olvidado).
# [11] Actualizar panel: actualización automática desde main.
extra="$(grep -oE '\[\$\{(BLUE|RED)\}[0-9]+\$\{NC\}\]' <<< "$legacy_display" | grep -vE '\{(BLUE|RED)\}(0[0-9]|1[01])\$' || true)"
[[ -z "$extra" ]] || { printf 'legacy main menu has unexpected labels: %s\n' "$extra" >&2; exit 1; }

# Cuentas por protocolo: etiquetas 01..11 (proto_menu_item o echo) con su
# brazo en el case, sin duplicados, y 00 para volver.
acc="$(awk 'index($0, "accounts_menu() {") == 1 {f=1} f {print} f && /^}/ {exit}' "$LEGACY")"
[[ -n "$acc" ]] || { printf 'legacy accounts_menu not found\n' >&2; exit 1; }
acc_items="$({ grep -oE 'proto_menu_item [0-9]+' <<< "$acc" | awk '{print $2 + 0}'; grep -oE '\[\$\{BLUE\}[0-9]+\$\{NC\}\]' <<< "$acc" | grep -oE '[0-9]+' | awk '{print $1 + 0}'; } | sort -n | tr '\n' ' ')"
[[ "$acc_items" == "0 1 2 3 4 5 6 7 8 9 10 11 " ]] || { printf 'accounts_menu labels: [%s]\n' "$acc_items" >&2; exit 1; }
acc_arms="$(grep -oE '^[[:space:]]*[0-9]+(\|[0-9]+)?\)' <<< "$acc" | sed -E 's/[[:space:]]//g; s/\)//' | awk -F'|' '{print $1 + 0}' | sort -un | tr '\n' ' ')"
[[ "$acc_arms" == "0 1 2 3 4 5 6 7 8 9 10 11 " ]] || { printf 'accounts_menu case arms: [%s]\n' "$acc_arms" >&2; exit 1; }

printf 'menu label/case parity (arm64 + legacy main + cuentas por protocolo, incl. 05-duplicate check): ok\n'
