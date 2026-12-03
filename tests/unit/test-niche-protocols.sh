#!/usr/bin/env bash
# Protocolos nicho (MTProto / NaïveProxy / Snell / Brook): módulos
# legacy 66-69, su cableado en legacy/menu/menu.sh y simulaciones con
# binarios y servicios falsos (sin red, sin systemd real, sin instalar
# nada). Sigue el estilo de tests/unit/test-legacy-firewall-ports.sh.
set -u
umask 077
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
MODULES_DIR="$ROOT/legacy/modules"
MENU="$ROOT/legacy/menu/menu.sh"
MANIFEST="$ROOT/legacy/manifest.sha256"
ANCHORS_TSV="$ROOT/scripts/legacy-module-anchors.tsv"
SNIPPET="$ROOT/legacy/menu/menu-snippet.sh"
FAILURES=0
CHECKS=0

ok()   { CHECKS=$((CHECKS + 1)); printf 'ok %s\n' "$1"; }
fail() { CHECKS=$((CHECKS + 1)); FAILURES=$((FAILURES + 1)); printf 'FAIL %s\n' "$1" >&2; }

# --- 1. Sintaxis ---
for m in 6b-mtproto.sh 6c-naiveproxy.sh 6d-snell.sh 6e-brook.sh; do
  if bash -n "$MODULES_DIR/$m" 2>/dev/null; then ok "bash -n $m"; else fail "bash -n $m"; fi
done
if bash -n "$MENU" 2>/dev/null; then ok "bash -n legacy/menu/menu.sh"; else fail "bash -n legacy/menu/menu.sh"; fi
if [[ -f "$SNIPPET" ]]; then
  if bash -n "$SNIPPET" 2>/dev/null; then ok "bash -n menu-snippet.sh (entrega)"; else fail "bash -n menu-snippet.sh (entrega)"; fi
fi
if command -v shellcheck >/dev/null 2>&1; then
  # Los módulos son fragmentos sin shebang: hay que declarar bash con
  # -s; los comentarios llevan UTF-8 (em-dash, tildes), así que la
  # locale debe ser UTF-8 o shellcheck falla al escribir su salida.
  export LC_ALL=C.UTF-8 LANG=C.UTF-8
  for m in 6b-mtproto.sh 6c-naiveproxy.sh 6d-snell.sh 6e-brook.sh; do
    if shellcheck -S warning -s bash "$MODULES_DIR/$m" >/dev/null 2>&1; then ok "shellcheck $m"; else fail "shellcheck $m"; fi
  done
  if shellcheck -S warning -s bash "$SNIPPET" >/dev/null 2>&1; then ok "shellcheck menu-snippet.sh"; else fail "shellcheck menu-snippet.sh"; fi
fi

# --- 2. Puertos propios: constantes, valores y unicidad ---
declare -A NICHE_PORTS=( [6b-mtproto.sh]=8444 [6c-naiveproxy.sh]=8445 [6d-snell.sh]=8446 [6e-brook.sh]=9999 )
for m in "${!NICHE_PORTS[@]}"; do
  port="${NICHE_PORTS[$m]}"
  if grep -Eq "^[A-Z_]+_PORT=\"$port\"$" "$MODULES_DIR/$m"; then ok "$m fija su puerto TCP $port"; else fail "$m fija su puerto TCP $port"; fi
  if grep -Fq "iptables -C INPUT -p tcp --dport" "$MODULES_DIR/$m" && grep -Fq -- "--dport \"\$" "$MODULES_DIR/$m"; then ok "$m abre su puerto TCP con regla idempotente"; else fail "$m abre su puerto TCP con regla idempotente"; fi
done
# Puertos que NO se pueden reutilizar (Xray 443, stunnel 4443, etc.).
TAKEN="22 299 443 4443 8443 53 80 8080 8880 85 3128 8000 10080 25 2082 2086 666 36712 36713 36717 5667 10000"
for port in 8444 8445 8446 9999; do
  case " $TAKEN " in *" $port "*) fail "puerto nicho $port colisiona con un puerto ocupado" ;; *) ok "puerto nicho $port libre de colisiones conocidas" ;; esac
done
# Cada puerto nicho aparece en un solo módulo.
for port in 8444 8445 8446 9999; do
  n=$(grep -l "\"$port\"" "$MODULES_DIR"/6b-mtproto.sh "$MODULES_DIR"/6c-naiveproxy.sh "$MODULES_DIR"/6d-snell.sh "$MODULES_DIR"/6e-brook.sh 2>/dev/null | wc -l)
  [[ "$n" == 1 ]] && ok "puerto $port en un solo módulo" || fail "puerto $port en un solo módulo (aparece en $n)"
done

# --- 3. Origen del binario y versión fijada ---
grep -Fq 'https://github.com/9seconds/mtg/releases/download/${MTG_VER}' "$MODULES_DIR/6b-mtproto.sh" && grep -Fq 'MTG_VER="v2.3.0"' "$MODULES_DIR/6b-mtproto.sh" && ok "mtg v2.3.0 desde releases de 9seconds/mtg" || fail "mtg v2.3.0 desde releases de 9seconds/mtg"
grep -Fq 'https://github.com/klzgrad/forwardproxy/releases/download/${CADDY_NAIVE_VER}' "$MODULES_DIR/6c-naiveproxy.sh" && grep -Fq 'CADDY_NAIVE_VER="v2.11.7-naive2"' "$MODULES_DIR/6c-naiveproxy.sh" && ok "Caddy forwardproxy-naive v2.11.7-naive2 precompilado" || fail "Caddy forwardproxy-naive v2.11.7-naive2 precompilado"
grep -Fq 'https://dl.nssurge.com/snell/${SNELL_ASSET}' "$MODULES_DIR/6d-snell.sh" && grep -Fq 'SNELL_VER="v4.1.1"' "$MODULES_DIR/6d-snell.sh" && ok "Snell v4.1.1 desde dl.nssurge.com" || fail "Snell v4.1.1 desde dl.nssurge.com"
grep -Fq 'https://github.com/txthinking/brook/releases/download/${BROOK_VER}' "$MODULES_DIR/6e-brook.sh" && grep -Fq 'BROOK_VER="v20270101"' "$MODULES_DIR/6e-brook.sh" && ok "Brook v20270101 desde releases de txthinking/brook" || fail "Brook v20270101 desde releases de txthinking/brook"
# Verificación de integridad donde el autor la publica (mtg); los otros
# tres no publican checksum y lo documentan en su cabecera.
grep -Fq 'mtg-2.3.0-checksums.txt' "$MODULES_DIR/6b-mtproto.sh" && grep -Fq 'SHA-256 verification failed' "$MODULES_DIR/6b-mtproto.sh" && ok "mtg verifica SHA-256 contra checksums publicado" || fail "mtg verifica SHA-256 contra checksums publicado"
for m in 6c-naiveproxy.sh 6d-snell.sh 6e-brook.sh; do
  grep -Fq 'Sin checksum publicado' "$MODULES_DIR/$m" && ok "$m documenta la falta de checksum" || fail "$m documenta la falta de checksum"
done
# Credenciales en modo 600, nunca 644/666/777.
for m in 6b-mtproto.sh 6c-naiveproxy.sh 6d-snell.sh 6e-brook.sh; do
  grep -Eq 'chmod 600 ' "$MODULES_DIR/$m" && ok "$m usa chmod 600 en credenciales/config" || fail "$m usa chmod 600 en credenciales/config"
done

# --- 4. Patrones prohibidos por el saneador (check_forbidden) ---
# Si alguno aparece, scripts/prepare-legacy-runtime.sh rechaza el
# instalador o el menú ensamblado.
FORBIDDEN=(
  'apt-get upgrade'
  'systemctl disable systemd-resolved'
  'systemctl stop systemd-resolved'
  'rm -f /etc/resolv.conf'
  'chmod 777'
  'chmod 666'
  'ssl=0'
  'raw.githubusercontent.com/.*/main/'
  'dropbox.com/.*/badvpn'
  'chmod 644 /root/udp/config.json'
  'chmod 644 /etc/zivpn/config.json'
  'chmod 644 /etc/hysteria/config.json'
  'chmod 644 /etc/hysteria1/config.json'
  'SlowDNS_Listen=":53"'
  'setLocal("0.0.0.0:53")'
  'http_access allow all'
  'chmod 644 /etc/hysteria/users.txt'
  'chmod 644 /etc/hysteria1/users.txt'
  'chmod 644 /etc/zivpn/users.txt'
  'apt-get purge'
  '>&3'
)
for pat in "${FORBIDDEN[@]}"; do
  hit=0
  for m in 6b-mtproto.sh 6c-naiveproxy.sh 6d-snell.sh 6e-brook.sh; do
    grep -Eq "$pat" "$MODULES_DIR/$m" 2>/dev/null && hit=1
  done
  [[ -f "$SNIPPET" ]] && grep -Eq "$pat" "$SNIPPET" 2>/dev/null && hit=1
  [[ "$hit" == 0 ]] && ok "sin patrón prohibido: $pat" || fail "patrón prohibido presente: $pat"
done
# Disparadores de anclas contadas del saneador: no deben duplicarse.
for pat in 'validar_key_nexora_tunnel' 'sing-box_1.12.22_linux_amd64.deb' 'UDP-Custom/main/bin/udp-custom-linux-amd64' 'udp-zivpn_1.4.9/udp-zivpn-linux-amd64' 'SLDNS/main/slowdns/sldns-server'; do
  hit=0
  for m in 6b-mtproto.sh 6c-naiveproxy.sh 6d-snell.sh 6e-brook.sh; do
    grep -Fq "$pat" "$MODULES_DIR/$m" 2>/dev/null && hit=1
  done
  [[ "$hit" == 0 ]] && ok "sin disparador de ancla: $pat" || fail "disparador de ancla duplicado: $pat"
done

# --- 5. Servicios systemd ---
grep -Fq '/etc/systemd/system/mtproto.service' "$MODULES_DIR/6b-mtproto.sh" && grep -Fq 'systemctl enable mtproto.service' "$MODULES_DIR/6b-mtproto.sh" && ok "mtproto: unidad systemd + enable" || fail "mtproto: unidad systemd + enable"
grep -Fq '/etc/systemd/system/naiveproxy.service' "$MODULES_DIR/6c-naiveproxy.sh" && grep -Fq 'systemctl enable naiveproxy.service' "$MODULES_DIR/6c-naiveproxy.sh" && ok "naiveproxy: unidad systemd + enable" || fail "naiveproxy: unidad systemd + enable"
grep -Fq '/etc/systemd/system/snell-server.service' "$MODULES_DIR/6d-snell.sh" && grep -Fq 'systemctl enable snell-server.service' "$MODULES_DIR/6d-snell.sh" && ok "snell: unidad systemd + enable" || fail "snell: unidad systemd + enable"
grep -Fq '/etc/systemd/system/brook-server.service' "$MODULES_DIR/6e-brook.sh" && grep -Fq 'systemctl enable brook-server.service' "$MODULES_DIR/6e-brook.sh" && ok "brook: unidad systemd + enable" || fail "brook: unidad systemd + enable"

# --- 6. Manifiesto: orden 65 < 66 < 67 < 68 < 69 < 6a < 6b < 6c < 6d < 6e < 70 y hashes ---
if [[ -f "$MANIFEST" ]]; then
  seq=$(grep -oE 'modules/[0-9a-z]+-' "$MANIFEST" | sed -E 's/^modules\/([0-9a-z]+)-$/\1/' | tr '\n' ' ')
  case "$seq" in
    *"65 66 67 68 69 6a 6b 6c 6d 6e 70 "*) ok "manifiesto: módulos 6b-6e entre 6a y 70 en orden" ;;
    *) fail "manifiesto: módulos 6b-6e entre 6a y 70 en orden (secuencia: $seq)" ;;
  esac
  tmp_manifest=$(mktemp /tmp/niche-manifest.XXXXXX)
  grep -E 'modules/(6b-mtproto|6c-naiveproxy|6d-snell|6e-brook)\.sh' "$MANIFEST" > "$tmp_manifest" || true
  if [[ -s "$tmp_manifest" ]] && (cd "$ROOT/legacy" && sha256sum -c -- "$tmp_manifest" >/dev/null 2>&1); then
    ok "manifiesto: hashes de 6b-6e coinciden con los archivos"
  else
    fail "manifiesto: hashes de 6b-6e coinciden con los archivos"
  fi
  rm -f "$tmp_manifest"
fi

# --- 7. Registro de anclas del saneador: 6b-6e sin anclas ---
if [[ -f "$ANCHORS_TSV" ]]; then
  for m in 6b-mtproto 6c-naiveproxy 6d-snell 6e-brook; do
    if awk -F'\t' -v mod="modules/$m.sh" '$1 == mod && $2 == "-" && $3 == "-" {found=1} END {exit !found}' "$ANCHORS_TSV" 2>/dev/null; then
      ok "anchors.tsv registra modules/$m.sh sin anclas"
    else
      fail "anchors.tsv registra modules/$m.sh sin anclas"
    fi
  done
fi

# --- 8. Menú: funciones, entrada 12 y cableado ---
for fn in show_mtproto regenerate_mtproto rebuild_naiveproxy_caddyfile add_naiveproxy del_naiveproxy extend_naiveproxy list_naiveproxy show_naiveproxy show_snell regenerate_snell print_brook_link add_brook del_brook extend_brook list_brook show_brook regenerate_brook niche_menu; do
  if grep -Fq "$fn() {" "$MENU"; then ok "menú define $fn"; else fail "menú define $fn"; fi
done
if [[ $(grep -cF '[${BLUE}11${NC}]   MTProto · NaïveProxy · Snell · Brook' "$MENU") == 1 ]]; then ok "cuentas por protocolo: etiqueta [11] nicho una vez"; else fail "cuentas por protocolo: etiqueta [11] nicho una vez"; fi
grep -Fq '11) niche_menu ;;' "$MENU" && ok "cuentas por protocolo: brazo 11) niche_menu" || fail "cuentas por protocolo: brazo 11) niche_menu"
grep -Fq '"MTProto|mtproto|8444 TCP"' "$MENU" && grep -Fq '"NaïveProxy|naiveproxy|8445 TCP"' "$MENU" && grep -Fq '"Snell|snell-server|8446 TCP"' "$MENU" && grep -Fq '"Brook|brook-server|9999 TCP"' "$MENU" && ok "catálogo de servicios incluye los puertos nicho" || fail "catálogo de servicios incluye los puertos nicho"
grep -Fq 'MTProto: ${_mtproto_state}' "$MENU" && ok "online_users muestra el estado de los servicios nicho" || fail "online_users muestra el estado de los servicios nicho"
grep -Fq 'mtproto naiveproxy snell-server brook-server' "$MENU" && ok "control de servicios incluye los cuatro servicios nicho" || fail "control de servicios incluye los cuatro servicios nicho"
grep -Fq '[${BLUE}09${NC}] Reiniciar Protocolos Nicho' "$MENU" && ok "control de servicios: opción 09 Protocolos Nicho" || fail "control de servicios: opción 09 Protocolos Nicho"
grep -Fq '/etc/mtproto' "$MENU" && grep -Fq '/etc/naiveproxy' "$MENU" && grep -Fq '/etc/snell' "$MENU" && grep -Fq '/etc/brook' "$MENU" && ok "remove_script cubre los directorios nicho" || fail "remove_script cubre los directorios nicho"

printf 'niche protocols: %s/%s checks ok\n' "$((CHECKS - FAILURES))" "$CHECKS"
exit "$FAILURES"
