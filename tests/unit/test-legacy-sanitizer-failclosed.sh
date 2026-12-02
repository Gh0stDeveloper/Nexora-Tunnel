#!/usr/bin/env bash
# Tests fail-closed del saneador legacy (Fase 6, Worker C).
#
# Convierten en tests del repo los casos del harness scratch de Worker B
# (worker-b/verify-failclosed.sh): cada caso manipula UNA cosa y exige el
# rc y el mensaje exactos del saneador. Todos deben FALLAR con el
# saneador viejo (sin END basado en el registro) y PASAR con el nuevo,
# salvo donde se indica lo contrario.
#
# Cobertura por familia (brief de Worker C):
#   (a) Módulo nuevo sin reglas / registro fuera del manifiesto: casos
#       cov-missing, cov-extra, cov-dup (sección Cobertura).
#   (b) Reescrituras antes no contadas: no-permitroot, one-ipv6echo,
#       dup-nameserver, no-chmod-udp-config; más no-webmin como ancla de
#       paridad de una regla contada clásica.
#   (c) Una regresión por familia convertida: dpkg dividida (no-hold),
#       muerta conservada (dead-xrayusers), muerta eliminada
#       (dead-slowdns, dead-rustup), ambas columnas (both-columns),
#       registro ausente (no-registry).
#
# Fixture: se REUTILIZA el fixture os-gate de
# tests/unit/test-legacy-runtime.sh (se extrae entre sus marcadores
# EOF_FIXTURE en tiempo de ejecución; no se duplica el fixture entero
# aquí). Si ese fixture cambia de forma, el caso base (rc=0) es el
# primero en fallar y avisa del desacople. El fixture base es además el
# caso negativo de cada variante: pasa con rc=0.
#
# Límite documentado (cobertura sin manifiesto): el chequeo de cobertura
# del driver solo corre cuando hay un manifest.sha256 junto al SOURCE.
# El fixture base (otro nombre, sin manifiesto al lado) pasa con rc=0
# aunque ningún módulo suyo esté en el registro: la garantía de
# cobertura NO cubre fixtures. El caso no-manifest-install-all muestra
# la otra cara: el monolito sin manifiesto falla con exit 1 porque el
# manifiesto es obligatorio para install-all.sh.
set -Eeuo pipefail
umask 077
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
WORK="$(mktemp -d /tmp/nexora-tunnel-sanitizer-failclosed-test.XXXXXX)"
trap 'rm -rf "${WORK:-}"' EXIT

SAN="$ROOT/scripts/prepare-legacy-runtime.sh"
RC=0
LOG=""

fail() { printf 'sanitizer fail-closed: %s\n' "$*" >&2; exit 1; }

# run_san <nombre> <saneador> <fixture> — corre el saneador en modo beta;
# deja el rc en $RC y el log en $LOG. No aborta aunque el saneador falle.
run_san() {
  local name="$1" san="$2" fixture="$3"
  LOG="$WORK/log-$name.txt"
  if bash "$san" "$fixture" "$WORK/out-$name.sh" beta >"$LOG" 2>&1; then
    RC=0
  else
    RC=$?
  fi
}

# expect_rc <esperado> <nombre>
expect_rc() {
  [[ "$RC" == "$1" ]] || fail "$2: rc=$RC, se esperaba $1 (log: $LOG)"
}

# expect_msg <patrón-literal> <nombre> — el patrón debe aparecer en $LOG.
expect_msg() {
  grep -Fq -- "$1" "$LOG" || fail "$2: el log no contiene: $1 (log: $LOG)"
}

# --- Fixture base: extraído de test-legacy-runtime.sh (no duplicado). ---
BASE_FIXTURE="$WORK/base-fixture.sh"
awk '/^cat > "\$os_gate_fixture" <<.EOF_FIXTURE./{flag=1;next} /^EOF_FIXTURE$/{flag=0} flag' \
  "$ROOT/tests/unit/test-legacy-runtime.sh" > "$BASE_FIXTURE"
[[ -s "$BASE_FIXTURE" ]] || fail "no se pudo extraer el fixture os-gate de test-legacy-runtime.sh"

# Caso negativo del fixture: pasa con rc=0 (sin manifiesto al lado, la
# cobertura se salta — ver el límite documentado en la cabecera).
run_san base "$SAN" "$BASE_FIXTURE"
expect_rc 0 base

# --- (b) Reescrituras antes no contadas (columna 3 del registro). ---
# Quitar el ancla permit-root -> exit 42 nombrando regla y módulo.
grep -v '^PermitRootLogin yes$' "$BASE_FIXTURE" > "$WORK/no-permitroot.sh"
run_san no-permitroot "$SAN" "$WORK/no-permitroot.sh"
expect_rc 42 no-permitroot
expect_msg 'ERROR: regla permit-root (módulo modules/40-base.sh): esperadas 1, vistas 0' no-permitroot

# Quitar UNA de las 2 ocurrencias de ipv6-echo -> exit 42 (2 esperadas).
awk '$0 == "echo 1 > /proc/sys/net/ipv6/conf/all/disable_ipv6" && !n++ {next} {print}' \
  "$BASE_FIXTURE" > "$WORK/one-ipv6echo.sh"
run_san one-ipv6echo "$SAN" "$WORK/one-ipv6echo.sh"
expect_rc 42 one-ipv6echo
expect_msg 'ERROR: regla ipv6-echo (módulo modules/40-base.sh,modules/65-udp-zivpn.sh): esperadas 2, vistas 1' one-ipv6echo

# Duplicar nameserver-dns1 -> exit 42 (vistas 2).
cp "$BASE_FIXTURE" "$WORK/dup-nameserver.sh"
printf '%s\n' 'echo "nameserver DNS1" > /etc/resolv.conf' >> "$WORK/dup-nameserver.sh"
run_san dup-nameserver "$SAN" "$WORK/dup-nameserver.sh"
expect_rc 42 dup-nameserver
expect_msg 'ERROR: regla nameserver-dns1 (módulo modules/65-udp-zivpn.sh): esperadas 1, vistas 2' dup-nameserver

# Quitar el ancla chmod-udp-config (otra no contada) -> exit 42.
grep -v '^chmod 644 /root/udp/config.json$' "$BASE_FIXTURE" > "$WORK/no-chmod-udp-config.sh"
run_san no-chmod-udp-config "$SAN" "$WORK/no-chmod-udp-config.sh"
expect_rc 42 no-chmod-udp-config
expect_msg 'ERROR: regla chmod-udp-config (módulo modules/65-udp-zivpn.sh): esperadas 1, vistas 0' no-chmod-udp-config

# Paridad con una regla contada clásica: falta webmin -> exit 42.
grep -v 'wget -q https://github.com/webmin/webmin/releases/download/2.111/webmin_2.111_all.deb' \
  "$BASE_FIXTURE" > "$WORK/no-webmin.sh"
run_san no-webmin "$SAN" "$WORK/no-webmin.sh"
expect_rc 42 no-webmin
expect_msg 'ERROR: regla webmin (módulo modules/40-base.sh): esperadas 1, vistas 0' no-webmin

# --- (c) dpkg dividida en 3 contadores: falta hold-singbox -> exit 42. ---
grep -v '^apt-mark hold sing-box$' "$BASE_FIXTURE" > "$WORK/no-hold.sh"
run_san no-hold "$SAN" "$WORK/no-hold.sh"
expect_rc 42 no-hold
expect_msg 'ERROR: regla hold-singbox (módulo modules/63-hysteria.sh): esperadas 1, vistas 0' no-hold

# --- (c) Muerta conservada: el ancla reaparece -> exit 42, pero la
# reescritura a 600 se hace antes del fallo (la defensa sigue viva). ---
cp "$BASE_FIXTURE" "$WORK/dead-xrayusers.sh"
printf '%s\n' 'chmod 644 /etc/xray/tcp_user.txt /etc/xray/tls_user.txt /etc/xray/ws_user.txt /etc/xray/xhttp_user.txt /etc/xray/httpupgrade_user.txt' >> "$WORK/dead-xrayusers.sh"
run_san dead-xrayusers "$SAN" "$WORK/dead-xrayusers.sh"
expect_rc 42 dead-xrayusers
expect_msg 'ERROR: regla muerta chmod-xray-users revivida: esperadas 0, vistas 1' dead-xrayusers
grep -Fq 'chmod 600 /etc/xray/tcp_user.txt' "$WORK/out-dead-xrayusers.sh" \
  || fail "dead-xrayusers: la salida no trae la reescritura a 600"

# --- (c) Muertas eliminadas: su reaparición falla en el ESCANEO DE
# PROHIBIDOS (exit 1), no en el awk. Con el saneador viejo estas 4
# reglas tampoco existían en el awk, así que el viejo también daría
# exit 1 aquí: el escaneo de prohibidos no cambió en la Fase 6 y estos
# casos lo anclan como red de seguridad (no son regresiones del END). ---
cp "$BASE_FIXTURE" "$WORK/dead-slowdns.sh"
printf '%s\n' 'chmod 666 /etc/slowdns/server.pub' >> "$WORK/dead-slowdns.sh"
run_san dead-slowdns "$SAN" "$WORK/dead-slowdns.sh"
expect_rc 1 dead-slowdns
expect_msg 'conserva un patrón prohibido: chmod 666' dead-slowdns

cp "$BASE_FIXTURE" "$WORK/dead-rustup.sh"
printf '%s\n' 'curl -fsSL https://sh.rustup.rs | sh' >> "$WORK/dead-rustup.sh"
run_san dead-rustup "$SAN" "$WORK/dead-rustup.sh"
expect_rc 1 dead-rustup
expect_msg 'conserva un patrón prohibido: sh\.rustup\.rs' dead-rustup

# --- (c) Registro con una regla en ambas columnas -> exit 1, una sola
# línea de error (el guarda _begin_failed del awk impide que el END
# tape el 1 con un 42 y con errores de conteo espurios). ---
mkdir -p "$WORK/bothcol/scripts"
cp "$SAN" "$WORK/bothcol/scripts/"
cp "$ROOT/scripts/legacy-module-anchors.tsv" "$WORK/bothcol/scripts/legacy-module-anchors.tsv"
sed -i 's/^\(modules\/40-base\.sh\tupgrade:1\)/\1,permit-root:1/' \
  "$WORK/bothcol/scripts/legacy-module-anchors.tsv"
run_san both-columns "$WORK/bothcol/scripts/prepare-legacy-runtime.sh" "$BASE_FIXTURE"
expect_rc 1 both-columns
expect_msg 'ERROR: regla en ambas columnas del registro de anclas: permit-root' both-columns
[[ "$(grep -c '^ERROR:' "$LOG" || true)" == 1 ]] \
  || fail "both-columns: se esperaba exactamente 1 línea de error (log: $LOG)"

# --- (c) Registro ausente junto al script -> exit 1. ---
mkdir -p "$WORK/noreg"
cp "$SAN" "$WORK/noreg/"
run_san no-registry "$WORK/noreg/prepare-legacy-runtime.sh" "$BASE_FIXTURE"
expect_rc 1 no-registry
expect_msg 'ERROR: registro de anclas del saneador no encontrado' no-registry

# --- (a) Cobertura del registro (driver, con manifiesto al lado). ---
# Copia scratch del árbol real: el manifiesto verifica los hashes (no
# se toca legacy/) y la cobertura verifica el registro contra él.
COV="$WORK/cov"
mkdir -p "$COV/scripts"
cp -r "$ROOT/legacy" "$COV/"
cp "$SAN" "$COV/scripts/"
cp "$ROOT/scripts/legacy-module-anchors.tsv" "$COV/scripts/legacy-module-anchors.tsv"
COV_SAN="$COV/scripts/prepare-legacy-runtime.sh"

# Caso negativo de cobertura: el árbol real pasa con rc=0.
run_san cov-base "$COV_SAN" "$COV/legacy/install-all.sh"
expect_rc 0 cov-base

# Módulo del manifiesto sin clasificar en el registro -> exit 42.
grep -v '^modules/80-finishing.sh' "$ROOT/scripts/legacy-module-anchors.tsv" \
  > "$COV/scripts/legacy-module-anchors.tsv"
run_san cov-missing "$COV_SAN" "$COV/legacy/install-all.sh"
expect_rc 42 cov-missing
expect_msg 'ERROR: módulo del manifiesto sin clasificar en el registro de anclas: modules/80-finishing.sh' cov-missing

# Módulo del registro fuera del manifiesto -> exit 42.
cp "$ROOT/scripts/legacy-module-anchors.tsv" "$COV/scripts/legacy-module-anchors.tsv"
printf 'modules/99-fantasma.sh\t-\t-\n' >> "$COV/scripts/legacy-module-anchors.tsv"
run_san cov-extra "$COV_SAN" "$COV/legacy/install-all.sh"
expect_rc 42 cov-extra
expect_msg 'ERROR: módulo del registro fuera del manifiesto: modules/99-fantasma.sh' cov-extra

# Módulo duplicado en el registro -> exit 42.
cp "$ROOT/scripts/legacy-module-anchors.tsv" "$COV/scripts/legacy-module-anchors.tsv"
printf 'modules/80-finishing.sh\t-\t-\n' >> "$COV/scripts/legacy-module-anchors.tsv"
run_san cov-dup "$COV_SAN" "$COV/legacy/install-all.sh"
expect_rc 42 cov-dup
expect_msg 'ERROR: módulo duplicado en el registro de anclas: modules/80-finishing.sh' cov-dup

# Límite documentado (otra cara): el monolito sin manifiesto no se
# salta nada, falla con exit 1 porque el manifiesto es obligatorio
# para install-all.sh.
mkdir -p "$WORK/nomanifest"
cp "$BASE_FIXTURE" "$WORK/nomanifest/install-all.sh"
run_san no-manifest-install-all "$SAN" "$WORK/nomanifest/install-all.sh"
expect_rc 1 no-manifest-install-all
expect_msg 'ERROR: manifiesto legacy no encontrado' no-manifest-install-all

printf 'legacy sanitizer fail-closed (coverage, counted rules, dead rules, registry errors): ok\n'
