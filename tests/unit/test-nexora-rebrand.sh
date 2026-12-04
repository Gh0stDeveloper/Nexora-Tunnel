#!/usr/bin/env bash
# tests/unit/test-nexora-rebrand.sh — rebrand Nexora Tunnel (nombre + cabecera + colores).
#
# Comprueba:
#   (a) ninguna cadena visible "Hex Tunnel"/"HEX TUNNEL" fuera de las
#       excepciones documentadas, y "NexoraTunnel" solo en sus 8 ocurrencias
#       documentadas (credencial obfs, comentario que la explica, lista de
#       patrones prohibidos, instalador ensamblado, nombre de cliente
#       Brook); "HexTunnel" queda solo en 1 ocurrencia (el enlace externo
#       HexTunnelWeb del README);
#   (b) legacy/menu/menu.sh no contiene GREEN, CYAN ni MAGENTA;
#   (c) la cabecera compacta (draw_header) lleva el nombre NEXORA TUNNEL
#       y la línea "Desarrollado @Gh0stDeveloper" (el banner de bloque de
#       11 líneas se retiró en el rediseño del menú: ocupaba media
#       pantalla en cada redibujado);
#   (d) no quedan "Hex Auto" ni "Por JotchuaDevz" visibles.
#   (e) el mensaje de status por defecto del ws-proxy y el banner SSH
#       llevan "Nexora Tunnel" (corrección de Pedro 2026-12-01 ~19:57:
#       el código 101 es del protocolo y se queda, pero el texto por
#       defecto cambia; el amarillo se mantiene porque está en la paleta).
#
# Excepciones documentadas (no tocar):
#   - docs/releases/1.0.0-rc.* — historia de versiones pasadas.
#   - README.md -> github.com/Gh0stDeveloper/HexTunnelWeb (repo externo):
#     única ocurrencia que queda de "HexTunnel" en todo el árbol.
#   - legacy/menu/menu.sh: credencial obfs por defecto "NexoraTunnel"
#     (Fase 10: el literal pasó de "HexTunnel" a "NexoraTunnel"; sigue
#     siendo solo un fallback de visualización, no el valor vivo).
#   - legacy/modules/30-prompts.sh: comentario que explica esa credencial.
#   - scripts/prepare-legacy-runtime.sh: la lista de patrones prohibidos
#     busca los literales "NexoraTunnel" (obfs y contraseña por defecto
#     viejos) para rechazarlos; el valor completo de la contraseña no se
#     escribe en este test, solo su prefijo.
#   - legacy/install-all.sh: ensamblado; solo lleva el comentario de
#     30-prompts.sh con "NexoraTunnel".
#   - Identificadores internos (/etc/nexora-tunnel, nexora-tunnel,
#     NEXORA_TUNNEL_*, "# nexora-tunnel-version:") quedan fuera de este
#     test. La constante "HTTP/1.1 101" del código ws-proxy (menu.sh)
#     tampoco es nombre visible y se queda; PERO el mensaje de status
#     por defecto que la acompaña en el instalador (40-base.sh, proxy.js)
#     SÍ es marca visible y debe decir "Nexora Tunnel" — ver (e).
set -Eeuo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
MENU="$ROOT/legacy/menu/menu.sh"
TEST_BASENAME="$(basename -- "${BASH_SOURCE[0]}")"

fail() { printf 'rebrand check failed: %s\n' "$1" >&2; exit 1; }

# Este test y las notas de entrega (CHANGES.md, TEST_LOG.md,
# banner-preview.txt) mencionan el nombre viejo al documentar el cambio.
# test-install-protocols.sh también lo menciona SOLO como cadena de
# prueba: su fase 0 comprueba que el bloque extraído NO contiene el
# nombre viejo. No es una cadena visible de producto.
EXCLUDES=(--exclude-dir=.git --exclude="$TEST_BASENAME"
  --exclude='CHANGES.md' --exclude='TEST_LOG.md' --exclude='banner-preview.txt'
  --exclude='test-install-protocols.sh')

# --- (a) "Hex Tunnel" / "HEX TUNNEL": solo historia en docs/releases/ ---
leftover="$(grep -rn -e 'Hex Tunnel' -e 'HEX TUNNEL' "${EXCLUDES[@]}" "$ROOT" \
  | grep -v '/docs/releases/' || true)"
[[ -z "$leftover" ]] || fail "quedan 'Hex Tunnel'/'HEX TUNNEL' fuera de docs/releases/: $leftover"

# --- (a2) "NexoraTunnel": solo las 8 ocurrencias documentadas ---
matches="$(grep -rn 'NexoraTunnel' "${EXCLUDES[@]}" "$ROOT" || true)"
[[ -n "$matches" ]] || fail "no se encontró ninguna ocurrencia 'NexoraTunnel' (se esperaban las 8 documentadas)"
while IFS= read -r line; do
  case "$line" in
    *'echo "NexoraTunnel"'*) ;;
    *'"NexoraTunnel" credential'*) ;;
    *"_default_obfs='NexoraTunnel'"*) ;;
    *"_default_password='NexoraTunnel"*) ;;
    *"'NexoraTunnel-Brook'"*) ;;
    *) fail "ocurrencia 'NexoraTunnel' no documentada: $line" ;;
  esac
done <<< "$matches"
count="$(printf '%s\n' "$matches" | grep -c .)"
[[ "$count" == 8 ]] || fail "ocurrencias 'NexoraTunnel': $count (se esperaban 8: menu.sh, 30-prompts.sh, install-all.sh, prepare-legacy-runtime.sh x2, Brook x3)"

# --- (a2b) "HexTunnel": solo el enlace externo HexTunnelWeb del README ---
hex_matches="$(grep -rn 'HexTunnel' "${EXCLUDES[@]}" "$ROOT" || true)"
hex_count="$(printf '%s\n' "$hex_matches" | grep -c .)"
[[ "$hex_count" == 1 ]] || fail "ocurrencias 'HexTunnel': $hex_count (se esperaba 1: README.md HexTunnelWeb)"
case "$hex_matches" in
  *'github.com/Gh0stDeveloper/HexTunnelWeb'*) ;;
  *) fail "ocurrencia 'HexTunnel' no documentada: $hex_matches" ;;
esac

# --- (b) menu.sh sin GREEN / CYAN / MAGENTA ---
if grep -q -e 'GREEN' -e 'CYAN' -e 'MAGENTA' "$MENU"; then
  fail "menu.sh aún contiene GREEN, CYAN o MAGENTA"
fi
grep -Fq "BLUE='" "$MENU" || fail "menu.sh perdió la definición BLUE"
grep -Fq "YELLOW='" "$MENU" || fail "menu.sh perdió la definición YELLOW"
grep -Fq "RED='" "$MENU" || fail "menu.sh perdió la definición RED"

# --- (c) banner de bloque + crédito en menu.sh ---
grep -Fq 'Desarrollado @Gh0stDeveloper' "$MENU" \
  || fail "menu.sh no tiene la línea 'Desarrollado @Gh0stDeveloper'"
header="$(awk '/^draw_header\(\) \{/,/^}/' "$MENU")"
[[ -n "$header" ]] || fail "draw_header() no encontrado en menu.sh"
grep -Fq 'NEXORA TUNNEL' <<< "$header" || fail "draw_header no muestra el nombre NEXORA TUNNEL"
grep -Fq 'Desarrollado @Gh0stDeveloper' <<< "$header" || fail "draw_header no muestra el crédito"
# La opción 00 (Salir) sigue en rojo y la 01 ya es azul.
grep -Fq '[${RED}00${NC}]' "$MENU" || fail "la opción 00 del menú principal ya no es RED"
grep -Fq '[${BLUE}01${NC}]' "$MENU" || fail "la opción 01 del menú principal no es BLUE"

# --- (c2) renombres puntuales fuera de menu.sh ---
grep -Fq 'Nexora Tunnel' "$ROOT/README.md" || fail "README.md sin 'Nexora Tunnel'"
grep -Fq 'NEXORA TUNNEL' "$ROOT/legacy/modules/20-license.sh" || fail "20-license.sh sin figlet NEXORA TUNNEL"
grep -Fq 'NEXORA TUNNEL' "$ROOT/legacy/modules/80-finishing.sh" || fail "80-finishing.sh sin figlet NEXORA TUNNEL"
grep -Fq 'Desarrollado @Gh0stDeveloper' "$ROOT/legacy/modules/80-finishing.sh" || fail "80-finishing.sh sin crédito"
grep -Fq 'Instalador Nexora Tunnel' "$ROOT/legacy/modules/10-logmask.sh" || fail "10-logmask.sh sin 'Instalador Nexora Tunnel'"
grep -Fq 'O=Nexora Tunnel' "$ROOT/legacy/modules/30-prompts.sh" || fail "30-prompts.sh sin O=Nexora Tunnel"
grep -Fq 'Nexora Tunnel = snell' "$ROOT/legacy/modules/6d-snell.sh" || fail "6d-snell.sh sin 'Nexora Tunnel = snell'"
grep -Fq 'NexoraTunnel-Brook' "$ROOT/legacy/modules/6e-brook.sh" || fail "6e-brook.sh sin 'NexoraTunnel-Brook'"
grep -Fq 'Nexora Tunnel' "$ROOT/legacy/install-all.sh" || fail "install-all.sh no regenerado con 'Nexora Tunnel'"

# --- (c3) lo que NO debía cambiar sigue intacto ---
# 5: change_status (2) + protect_setup (plantilla de proxy.js y las 2
# líneas que conservan el mensaje de status personalizado).
[[ "$(grep -c 'HTTP/1.1 101' "$MENU")" == 5 ]] \
  || fail "la constante de protocolo 'HTTP/1.1 101' cambió en menu.sh (se esperaban 5)"
grep -Fq 'echo "NexoraTunnel"' "$MENU" \
  || fail "la credencial obfs por defecto 'NexoraTunnel' cambió en menu.sh"
grep -Fq '# nexora-tunnel-version:' "$MENU" \
  || fail "el marcador '# nexora-tunnel-version:' cambió en menu.sh"

# --- (d) no quedan "Hex Auto" ni "Por JotchuaDevz" visibles ---
leftover2="$(grep -rn -e 'Hex Auto' -e 'Por JotchuaDevz' "${EXCLUDES[@]}" "$ROOT" || true)"
[[ -z "$leftover2" ]] || fail "quedan 'Hex Auto'/'Por JotchuaDevz': $leftover2"

# --- (e) mensaje de status por defecto del ws-proxy + banner SSH ---
# El instalador escribe /etc/socksproxy/proxy.js con la línea 101 y el
# banner SSH /etc/nexora-tunnel-banner; ambos textos por defecto son marca visible.
for f in "$ROOT/legacy/modules/40-base.sh" "$ROOT/legacy/install-all.sh"; do
  grep -Fq "clientSocket.write('HTTP/1.1 101 <font color=\"yellow\">Nexora Tunnel</font>" "$f" \
    || fail "mensaje de status por defecto sin 'Nexora Tunnel' en $f"
  if grep -F "clientSocket.write('HTTP/1.1 101" "$f" | grep -Fq 'Hex Tunnel'; then
    fail "mensaje de status por defecto aún dice 'Hex Tunnel' en $f"
  fi
  grep -Fq 'NEXORA TUNNEL | VPN | SERVICE' "$f" \
    || fail "banner SSH /etc/nexora-tunnel-banner sin 'NEXORA TUNNEL | VPN | SERVICE' en $f"
done

printf 'nexora rebrand: ok\n'
