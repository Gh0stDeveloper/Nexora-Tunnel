#!/usr/bin/env bash
# Pruebas de las correcciones del certificado y de la expiración nicho:
#  1. 30-prompts.sh instala el certificado en /etc/xray/xray.crt|key
#     tanto con Let's Encrypt como con autofirmado (antes, con Let's
#     Encrypt no se copiaba nada y al reinstalar con autofirmado se
#     copiaba desde un $CERT_PATH vacío).
#  2. nexora-tunnel-cert-sync propaga el certificado a stunnel, Hysteria,
#     TUIC y OpenConnect, reinicia solo los servicios activos y rechaza
#     un par certificado/clave que no corresponde.
#  3. naiveproxy-exp y brook-exp podan cuentas expiradas; sin cuentas
#     vigentes detienen y deshabilitan el servicio (NaïveProxy sin
#     basic_auth sería un proxy abierto).
#  4. Las copias de naiveproxy-exp / brook-exp del módulo y del menú son
#     idénticas (definición duplicada por diseño: módulo + instalador
#     del menú, como TUIC).
# Todo corre en un directorio temporal con rutas reescritas y stubs de
# systemctl/logger/caddy-naive: sin root, sin systemd, sin red.
set -u
umask 077
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
FAILURES=0
CHECKS=0
ok()   { CHECKS=$((CHECKS + 1)); printf 'ok %s\n' "$1"; }
fail() { CHECKS=$((CHECKS + 1)); FAILURES=$((FAILURES + 1)); printf 'FAIL %s\n' "$1" >&2; }
check() { local label="$1"; shift; if "$@"; then ok "$label"; else fail "$label"; fi; }

command -v openssl >/dev/null 2>&1 || { echo "SKIP: openssl no disponible"; exit 0; }

T="$(mktemp -d /tmp/nexora-cert-exp.XXXXXX)"
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/lock" "$T/libexec"
SYSLOG="$T/systemctl.log"
: > "$SYSLOG"

# --- stubs ---
cat > "$T/bin/systemctl" <<'EOF_STUB'
#!/bin/bash
echo "systemctl $*" >> "$TEST_SYSLOG"
if [[ "$1" == is-active ]]; then
  svc="${*: -1}"
  [[ " ${TEST_ACTIVE_SERVICES:-} " == *" $svc "* ]]
  exit
fi
exit 0
EOF_STUB
cat > "$T/bin/logger" <<'EOF_STUB'
#!/bin/bash
exit 0
EOF_STUB
cat > "$T/bin/caddy-naive" <<'EOF_STUB'
#!/bin/bash
# validate: falla si el archivo no tiene forward_proxy (señal de corrupción).
[[ "$1" == validate ]] || exit 0
grep -q 'forward_proxy' "$3"
EOF_STUB
chmod 755 "$T/bin/"*
export PATH="$T/bin:$PATH" TEST_SYSLOG="$SYSLOG"

# extract <archivo> <etiqueta-heredoc>: cuerpo del heredoc <<'ETIQUETA'.
extract() {
  awk -v tag="$2" '
    index($0, "<<\047" tag "\047") { on = 1; next }
    on && $0 == tag { exit }
    on { print }
  ' "$1"
}
# rewrite: reescribe rutas absolutas del sistema hacia el sandbox.
rewrite() {
  # /tmp/ primero: $T vive bajo /tmp y las rutas ya reescritas no deben
  # volver a reescribirse.
  sed -e "s#/tmp/#$T/#g" \
      -e "s#/usr/local/bin/caddy-naive#$T/bin/caddy-naive#g" \
      -e "s#/usr/local/libexec/#$T/libexec/#g" \
      -e "s#/run/lock/#$T/lock/#g" \
      -e "s#/etc/#$T/etc/#g"
}

# ---------------------------------------------------------------------
# 4. Definiciones idénticas módulo/menú
# ---------------------------------------------------------------------
MENU="$ROOT/legacy/menu/menu.sh"
NAIVE_MOD="$(extract "$ROOT/legacy/modules/6c-naiveproxy.sh" EOF_NAIVE_EXP)"
NAIVE_MENU="$(extract "$MENU" EOF_NAIVE_EXP)"
BROOK_MOD="$(extract "$ROOT/legacy/modules/6e-brook.sh" EOF_BROOK_EXP)"
BROOK_MENU="$(extract "$MENU" EOF_BROOK_EXP)"
check "naiveproxy-exp: existe en el módulo" test -n "$NAIVE_MOD"
check "naiveproxy-exp: módulo y menú idénticos" test "$NAIVE_MOD" == "$NAIVE_MENU"
check "brook-exp: existe en el módulo" test -n "$BROOK_MOD"
check "brook-exp: módulo y menú idénticos" test "$BROOK_MOD" == "$BROOK_MENU"
for f in "$ROOT/legacy/modules/6c-naiveproxy.sh" "$MENU"; do
  check "cron naiveproxy-expiry en ${f##*/}" grep -q '/etc/cron.d/naiveproxy-expiry' "$f"
done
for f in "$ROOT/legacy/modules/6e-brook.sh" "$MENU"; do
  check "cron brook-expiry en ${f##*/}" grep -q '/etc/cron.d/brook-expiry' "$f"
done

today="$(date +%Y-%m-%d)"
past="$(date -d '-3 days' +%Y-%m-%d)"
future="$(date -d '+30 days' +%Y-%m-%d)"

# ---------------------------------------------------------------------
# 3a. naiveproxy-exp
# ---------------------------------------------------------------------
printf '%s\n' "$NAIVE_MOD" | rewrite > "$T/naiveproxy-exp"
chmod 755 "$T/naiveproxy-exp"
naive_setup() { # naive_setup <línea-usuario>...
  rm -rf "$T/etc/naiveproxy"; mkdir -p "$T/etc/naiveproxy"
  printf '%s\n' "$@" > "$T/etc/naiveproxy/users.txt"
  {
    printf '{\n\tadmin off\n\tauto_https off\n}\n:8445 {\n\ttls x y\n\troute {\n\t\tforward_proxy {\n'
    local line u p
    for line in "$@"; do read -r u p _ <<< "$line"; printf '\t\t\tbasic_auth %s %s\n' "$u" "$p"; done
    printf '\t\t\thide_ip\n\t\t}\n\t}\n}\n'
  } > "$T/etc/naiveproxy/Caddyfile"
  : > "$SYSLOG"
}
naive_setup "alice pa $past" "bob pb $future" "carol pc $today"
"$T/naiveproxy-exp"; rc=$?
check "naive: termina bien con una cuenta expirada" test "$rc" -eq 0
check "naive: alice (expirada) sale de users.txt" bash -c "! grep -q '^alice ' '$T/etc/naiveproxy/users.txt'"
check "naive: bob y carol (vigentes, incluso la que vence hoy) se conservan" \
  bash -c "grep -q '^bob ' '$T/etc/naiveproxy/users.txt' && grep -q '^carol ' '$T/etc/naiveproxy/users.txt'"
check "naive: basic_auth de alice sale del Caddyfile" bash -c "! grep -q 'basic_auth alice ' '$T/etc/naiveproxy/Caddyfile'"
check "naive: basic_auth de bob sigue en el Caddyfile" grep -q 'basic_auth bob pb' "$T/etc/naiveproxy/Caddyfile"
check "naive: reinicia el servicio" grep -q 'restart naiveproxy.service' "$SYSLOG"

naive_setup "alice pa $past" "bob pb $past"
cp "$T/etc/naiveproxy/Caddyfile" "$T/caddy.before"
"$T/naiveproxy-exp"; rc=$?
check "naive: todas expiradas termina bien" test "$rc" -eq 0
check "naive: todas expiradas deshabilita y detiene el servicio" grep -q 'disable --now naiveproxy.service' "$SYSLOG"
check "naive: todas expiradas deja users.txt vacío" test ! -s "$T/etc/naiveproxy/users.txt"
check "naive: todas expiradas NO reinicia (evita proxy abierto)" bash -c "! grep -q 'restart naiveproxy' '$SYSLOG'"

naive_setup "bob pb $future"
cp "$T/etc/naiveproxy/Caddyfile" "$T/caddy.before"
"$T/naiveproxy-exp"; rc=$?
check "naive: sin expiradas no toca nada" bash -c "[[ $rc -eq 0 ]] && cmp -s '$T/caddy.before' '$T/etc/naiveproxy/Caddyfile' && [[ ! -s '$SYSLOG' ]]"

# ---------------------------------------------------------------------
# 3b. brook-exp
# ---------------------------------------------------------------------
printf '%s\n' "$BROOK_MOD" | rewrite > "$T/brook-exp"
chmod 755 "$T/brook-exp"
mkdir -p "$T/etc/brook"
printf 'default secret %s\n' "$past" > "$T/etc/brook/users.txt"; : > "$SYSLOG"
"$T/brook-exp"; rc=$?
check "brook: cuenta expirada termina bien" test "$rc" -eq 0
check "brook: cuenta expirada se elimina" test ! -s "$T/etc/brook/users.txt"
check "brook: cuenta expirada deshabilita y detiene el servicio" grep -q 'disable --now brook-server.service' "$SYSLOG"
printf 'default secret %s\n' "$future" > "$T/etc/brook/users.txt"; : > "$SYSLOG"
"$T/brook-exp"; rc=$?
check "brook: cuenta vigente no se toca" bash -c "[[ $rc -eq 0 ]] && grep -q '^default secret ' '$T/etc/brook/users.txt' && [[ ! -s '$SYSLOG' ]]"

# ---------------------------------------------------------------------
# 2. nexora-tunnel-cert-sync
# ---------------------------------------------------------------------
extract "$ROOT/legacy/modules/80-finishing.sh" EOF_CERT_SYNC | rewrite > "$T/cert-sync"
chmod 755 "$T/cert-sync"
mkdir -p "$T/etc/xray" "$T/etc/stunnel" "$T/etc/hysteria1" "$T/etc/tuic" "$T/etc/ocserv" "$T/live" "$T/live-bad"
mkcert() { # mkcert <dir> <cn>
  openssl req -x509 -nodes -days 2 -newkey rsa:2048 -keyout "$1/privkey.pem" -out "$1/fullchain.pem" \
    -subj "/CN=$2" >/dev/null 2>&1
}
mkcert "$T/live" new.example
printf 'OLD-CRT\n' > "$T/etc/xray/xray.crt"; printf 'OLD-KEY\n' > "$T/etc/xray/xray.key"
: > "$SYSLOG"
TEST_ACTIVE_SERVICES="xray tuic-server naiveproxy" "$T/cert-sync" "$T/live"; rc=$?
check "cert-sync: termina bien" test "$rc" -eq 0
check "cert-sync: instala el certificado nuevo en xray" cmp -s "$T/live/fullchain.pem" "$T/etc/xray/xray.crt"
check "cert-sync: instala la clave nueva en xray" cmp -s "$T/live/privkey.pem" "$T/etc/xray/xray.key"
check "cert-sync: copia a Hysteria v1" cmp -s "$T/live/fullchain.pem" "$T/etc/hysteria1/hysteria.crt"
check "cert-sync: copia a TUIC" cmp -s "$T/live/privkey.pem" "$T/etc/tuic/tuic.key"
check "cert-sync: copia a OpenConnect" cmp -s "$T/live/fullchain.pem" "$T/etc/ocserv/server.crt"
check "cert-sync: regenera stunnel.pem (clave + certificado)" \
  cmp -s <(cat "$T/live/privkey.pem" "$T/live/fullchain.pem") "$T/etc/stunnel/stunnel.pem"
check "cert-sync: reinicia los servicios activos" \
  bash -c "grep -q 'restart xray' '$SYSLOG' && grep -q 'restart tuic-server' '$SYSLOG' && grep -q 'restart naiveproxy' '$SYSLOG'"
check "cert-sync: no arranca servicios inactivos" bash -c "! grep -q 'restart hysteria-server' '$SYSLOG'"
check "cert-sync: clave de TUIC en modo 600" test "$(stat -c %a "$T/etc/tuic/tuic.key")" = 600

mkcert "$T/live-bad" bad.example
mkcert "$T/live" other.example
cp "$T/live-bad/privkey.pem" "$T/live/privkey.pem"   # par que no corresponde
cp "$T/etc/xray/xray.crt" "$T/xray.before"
"$T/cert-sync" "$T/live" 2>/dev/null; rc=$?
check "cert-sync: par que no corresponde falla" test "$rc" -ne 0
check "cert-sync: par que no corresponde no cambia nada" cmp -s "$T/xray.before" "$T/etc/xray/xray.crt"

# El hook de renovación debe delegar en el ayudante (módulo y menú).
for f in "$ROOT/legacy/modules/80-finishing.sh" "$MENU"; do
  check "hook de renovación delega en cert-sync (${f##*/})" \
    bash -c "awk '/<<.EOF_RENEW./{on=1;next} on&&/^EOF_RENEW\$/{exit} on' '$f' | grep -q 'exec /usr/local/libexec/nexora-tunnel-cert-sync'"
done
check "cambio de dominio del menú llama a cert-sync" grep -q '^        /usr/local/libexec/nexora-tunnel-cert-sync' "$MENU"

# ---------------------------------------------------------------------
# 1. Instalación del certificado en 30-prompts.sh
# ---------------------------------------------------------------------
PROMPTS="$ROOT/legacy/modules/30-prompts.sh"
awk '/^# Instala el certificado en \/etc\/xray\/xray.crt\|key/{on=1} on{print} on && /^fi$/{exit}' "$PROMPTS" \
  | rewrite > "$T/cert-block.sh"
check "30-prompts: bloque de instalación del certificado presente" grep -q 'USE_LETSENCRYPT' "$T/cert-block.sh"
run_block() { # run_block <USE_LETSENCRYPT> <DOMAIN> [CERT_PATH KEY_PATH]
  # shellcheck disable=SC2034  # las variables las lee el bloque cargado con source
  ( USE_LETSENCRYPT="$1" DOMAIN="$2" CERT_PATH="${3:-}" KEY_PATH="${4:-}" LOG_FILE="$T/install.log"
    # shellcheck disable=SC1090
    source "$T/cert-block.sh" ) >/dev/null 2>&1
}
rm -rf "$T/etc/xray"; mkdir -p "$T/etc/xray"
mkcert "$T/live" le.example
run_block true le.example "$T/live/fullchain.pem" "$T/live/privkey.pem"; rc=$?
check "LE: termina bien" test "$rc" -eq 0
check "LE: copia fullchain a xray.crt" cmp -s "$T/live/fullchain.pem" "$T/etc/xray/xray.crt"
check "LE: copia privkey a xray.key" cmp -s "$T/live/privkey.pem" "$T/etc/xray/xray.key"
check "LE: registra cert_type=letsencrypt" grep -qx letsencrypt "$T/etc/xray/cert_type"

run_block false vpn.example; rc=$?
check "autofirmado tras LE: termina bien" test "$rc" -eq 0
check "autofirmado tras LE: regenera (no reutiliza la copia LE)" bash -c "! cmp -s '$T/live/fullchain.pem' '$T/etc/xray/xray.crt'"
check "autofirmado: cubre el dominio (SAN)" \
  bash -c "openssl x509 -in '$T/etc/xray/xray.crt' -noout -checkhost vpn.example | grep -q ' does match '"
check "autofirmado: registra cert_type=selfsigned" grep -qx selfsigned "$T/etc/xray/cert_type"
cp "$T/etc/xray/xray.crt" "$T/self.before"
run_block false vpn.example; rc=$?
check "reinstalación autofirmada: termina bien (antes copiaba desde \$CERT_PATH vacío)" test "$rc" -eq 0
check "reinstalación autofirmada: reutiliza el certificado" cmp -s "$T/self.before" "$T/etc/xray/xray.crt"
run_block false 203.0.113.7; rc=$?
check "autofirmado por IP: termina bien" test "$rc" -eq 0
check "autofirmado por IP: SAN de IP" \
  bash -c "openssl x509 -in '$T/etc/xray/xray.crt' -noout -checkip 203.0.113.7 | grep -q ' does match '"
check "clave privada en modo 600" test "$(stat -c %a "$T/etc/xray/xray.key")" = 600

printf 'cert-sync / niche expiry: %d/%d checks ok\n' "$((CHECKS - FAILURES))" "$CHECKS"
[[ "$FAILURES" -eq 0 ]]
