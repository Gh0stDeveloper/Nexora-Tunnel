#!/usr/bin/env bash
# Pruebas de los cambios de Worker B en legacy/install-all.sh:
# límites por protocolo (ACC-H7), escrituras atómicas (ACC-H2),
# respaldos automáticos (ítem 5), enmascarado del log (INF-L9) y
# entrada visible de secretos (regla de Pedro 2026-12-01).
# Extrae las funciones del instalador y las ejecuta con rutas
# redirigidas a un árbol temporal y comandos peligrosos bloqueados.
# No toca el sistema real: reboot/userdel/pkill/iptables fallan si
# algo los invoca; systemctl/xray/logger son stubs que registran.
set -u
umask 077
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
INSTALLER="$ROOT/legacy/install-all.sh"
MENU="$ROOT/legacy/menu/menu.sh"
WORK="$(mktemp -d /tmp/nexora-tunnel-legacy-limits-test.XXXXXX)"
export WORK
trap 'rm -rf "${WORK:-}"' EXIT
FAILURES=0
CHECKS=0

ok()   { CHECKS=$((CHECKS + 1)); printf 'ok %s\n' "$1"; }
fail() { CHECKS=$((CHECKS + 1)); FAILURES=$((FAILURES + 1)); printf 'FAIL %s\n' "$1" >&2; }
check() { # check <descripción> <comando...>
  local desc="$1"; shift
  if "$@" >/dev/null 2>&1; then ok "$desc"; else fail "$desc"; fi
}
check_not() { # check_not <descripción> <comando...> (debe fallar)
  local desc="$1"; shift
  if "$@" >/dev/null 2>&1; then fail "$desc"; else ok "$desc"; fi
}
expect_eq() { # expect_eq <descripción> <esperado> <obtenido>
  if [[ "$2" == "$3" ]]; then ok "$1"; else fail "$1 (esperado [$2], obtenido [$3])"; fi
}

# §f.1 (Fase 4): el test necesita python3, jq y script; fallar claro si
# falta alguno en vez de romperse a mitad (antes se asumía que existían).
for tool in python3 jq script; do
  command -v "$tool" >/dev/null 2>&1 || { echo "falta la herramienta requerida: $tool" >&2; exit 1; }
done

# ---------- Extracción de funciones y variables ----------
# Fase 4: las funciones se buscan en su módulo declarado según el
# manifiesto (legacy/manifest.sha256). El mapa función -> módulo es
# explícito: si una función se mueve sin actualizar el mapa, el test
# falla con "función no encontrada en su módulo", que es el
# comportamiento deseado (§f.1 del plan). La asignación XRAY_COUNT_AWK
# se toma de su definición única (legacy/lib/xray-count.awk), no del
# instalador ni del menú.
python3 - "$ROOT/legacy/manifest.sha256" "$ROOT/legacy" "$WORK/lib.sh" <<'PYEOF'
import re, sys
manifest_path, legacy_dir, out = sys.argv[1], sys.argv[2], sys.argv[3]
declared = set()
with open(manifest_path, encoding="utf-8") as f:
    for line in f:
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        declared.add(line.split()[1])
files = {}
def load(rel):
    if rel not in declared:
        sys.exit("módulo no listado en el manifiesto: %s" % rel)
    if rel not in files:
        with open(legacy_dir + "/" + rel, encoding="utf-8") as f:
            files[rel] = f.read().split("\n")
    return files[rel]
funcs = {
    # helpers de enmascarado (módulo 10-logmask.sh)
    "nexora_tunnel_mask_stream": "modules/10-logmask.sh",
    "_nexora_tunnel_mask_literal": "modules/10-logmask.sh",
    "_nexora_tunnel_mask_chain": "modules/10-logmask.sh",
    "mask_install_log": "modules/10-logmask.sh",
    # menú (límites, atómicas, cuentas Xray, validadores)
    "proto_limit_get": "menu/menu.sh",
    "proto_limit_set": "menu/menu.sh",
    "proto_limit_del": "menu/menu.sh",
    "xray_limit_get": "menu/menu.sh",
    "xray_limit_set": "menu/menu.sh",
    "xray_limit_del": "menu/menu.sh",
    "hysteria_limit_get": "menu/menu.sh",
    "hysteria_limit_set": "menu/menu.sh",
    "hysteria_limit_del": "menu/menu.sh",
    "hysteria2_limit_get": "menu/menu.sh",
    "hysteria2_limit_set": "menu/menu.sh",
    "hysteria2_limit_del": "menu/menu.sh",
    "zivpn_limit_get": "menu/menu.sh",
    "zivpn_limit_set": "menu/menu.sh",
    "zivpn_limit_del": "menu/menu.sh",
    "nexora_tunnel_lock_acquire": "menu/menu.sh",
    "nexora_tunnel_lock_release": "menu/menu.sh",
    "atomic_replace_file": "menu/menu.sh",
    "atomic_install_json": "menu/menu.sh",
    "atomic_install_db": "menu/menu.sh",
    "atomic_append_db": "menu/menu.sh",
    "atomic_remove_db_line": "menu/menu.sh",
    "atomic_remove_db_user": "menu/menu.sh",
    "atomic_update_db_line_expiry": "menu/menu.sh",
    "atomic_update_db_user_expiry": "menu/menu.sh",
    "backup_snapshot_quiet": "menu/menu.sh",
    "xray_recent_counts": "menu/menu.sh",
    "xray_recent_count": "menu/menu.sh",
    "xray_service_restart": "menu/menu.sh",
    "xray_api_guard": "menu/menu.sh",
    "xray_api_call": "menu/menu.sh",
    "xray_api_ready": "menu/menu.sh",
    "xray_api_enable_config": "menu/menu.sh",
    "xray_user_tags": "menu/menu.sh",
    "xray_live_add": "menu/menu.sh",
    "xray_live_remove": "menu/menu.sh",
    "xray_apply_user_change": "menu/menu.sh",
    "protect_db_forget": "menu/menu.sh",
    "prompt_conn_limit": "menu/menu.sh",
    "confirm_secret": "menu/menu.sh",
    "add_xray": "menu/menu.sh",
    "del_xray": "menu/menu.sh",
    "valid_username": "menu/menu.sh",
    "valid_days": "menu/menu.sh",
}
buf = []
for name, where in funcs.items():
    lines = load(where)
    pat = re.compile(r"^" + re.escape(name) + r"\(\) \{")
    for i, ln in enumerate(lines):
        if pat.match(ln):
            if ln.rstrip().endswith("}"):
                buf.append(ln)
            else:
                j = i
                while lines[j] != "}":
                    buf.append(lines[j])
                    j += 1
                buf.append("}")
            break
    else:
        sys.exit("función no encontrada en su módulo (%s): %s" % (where, name))
# Asignación XRAY_COUNT_AWK: definición única en lib/xray-count.awk
# (Fase 4). El instalador ensamblado y el menú saneado la llevan
# expandida; aquí se usa la de la lib, que es la fuente.
lib_lines = load("lib/xray-count.awk")
idxs = [i for i, ln in enumerate(lib_lines) if ln.startswith("XRAY_COUNT_AWK='")]
assert len(idxs) == 1, "se esperaba 1 XRAY_COUNT_AWK en lib/xray-count.awk"
i = idxs[0]
prog = []
while lib_lines[i] != "'":
    prog.append(lib_lines[i])
    i += 1
prog.append("'")
buf.append("\n".join(prog))
# Variables de rutas de los TSV y del bloqueo de límites (viven en el menú).
for ln in load("menu/menu.sh"):
    if re.match(r"^(XRAY_LIMIT_TSV|HYST_LIMIT_TSV|HYST2_LIMIT_TSV|ZIVPN_LIMIT_TSV|NEXORA_TUNNEL_LIMITS_LOCK|XRAY_API_ADDR|XRAY_API_PORT|XRAY_API_GROUP|PROTECT_(DIR|KEY|DB|SAVED|GROUP|GATE_GROUP))=", ln):
        buf.append(ln)
text = "\n".join(buf) + "\n"
# Redirigir rutas del sistema al árbol temporal (la más larga primero).
repl = [
    ("/etc/systemd/system/ws-proxy@.service", "$WORK/etc/systemd/system/ws-proxy@.service"),
    ("/etc/hysteria1", "$WORK/etc/hysteria1"),
    ("/etc/hysteria2", "$WORK/etc/hysteria2"),
    ("/etc/nexora-tunnel", "$WORK/etc/nexora-tunnel"),
    ("/etc/hysteria", "$WORK/etc/hysteria"),
    ("/etc/nexora-tunnel/deekayvpn", "$WORK/etc/nexora-tunnel/deekayvpn"),
    ("/etc/slowdns", "$WORK/etc/slowdns"),
    ("/etc/stunnel", "$WORK/etc/stunnel"),
    ("/etc/squid", "$WORK/etc/squid"),
    ("/etc/ssh", "$WORK/etc/ssh"),
    ("/etc/zivpn", "$WORK/etc/zivpn"),
    ("/etc/xray", "$WORK/etc/xray"),
    ("/run/lock", "$WORK/run/lock"),
    ("/var/log/xray", "$WORK/var/log/xray"),
    ("/usr/local/bin/xray", "$WORK/bin/xray"),
]
for old, new in repl:
    text = text.replace(old, new)
open(out, "w", encoding="utf-8").write(text)
print("extraídas %d funciones + XRAY_COUNT_AWK + vars" % len(funcs))
PYEOF
check "extracción de funciones" test -s "$WORK/lib.sh"
bash -n "$WORK/lib.sh" && ok "bash -n de la librería extraída" || fail "bash -n de la librería extraída"

# ---------- Árbol temporal y stubs ----------
mkdir -p "$WORK/etc/xray" "$WORK/etc/nexora-tunnel" "$WORK/run/lock" \
         "$WORK/var/log/xray" "$WORK/backups" "$WORK/bin"
export PATH="$WORK/bin:$PATH"
export NEXORA_TUNNEL_BACKUP_DIR="$WORK/backups"
export LOG_FILE="$WORK/install.log"
CYAN=""; RED=""; GREEN=""; YELLOW=""; BLUE=""; NC=""; BOLD=""
DOMAIN="example.test"; INSECURE_PARAM=""
PASSWORD=""; OBFS=""; KEY=""; MYID=""; HYST2_INITIAL_TOKEN=""
_default_password=""; _default_obfs=""

# Stubs que registran (nunca tocan el sistema).
cat > "$WORK/bin/systemctl" <<'EOF'
#!/usr/bin/env bash
echo "systemctl $*" >> "${WORK}/systemctl.log"
case "$1" in
  is-active) exit 0 ;;
  restart)   exit "${SYSTEMCTL_RESTART_RC:-0}" ;;
  *)         exit 0 ;;
esac
EOF
cat > "$WORK/bin/xray" <<'EOF'
#!/usr/bin/env bash
echo "xray $*" >> "${WORK}/xray.log"
exit "${XRAY_TEST_RC:-0}"
EOF
cat > "$WORK/bin/logger" <<'EOF'
#!/usr/bin/env bash
echo "logger $*" >> "${WORK}/logger.log"
exit 0
EOF
for bad in reboot userdel useradd pkill iptables; do
  printf '#!/usr/bin/env bash\necho "BLOQUEADO: %s $*" >> "%s/blocked.log"\nexit 1\n' "$bad" "$WORK" > "$WORK/bin/$bad"
done
chmod +x "$WORK/bin/"*

# shellcheck disable=SC1091
source "$WORK/lib.sh"
# Stubs de funciones del menú que no se prueban aquí.
clear() { :; }
pause_return() { :; }
list_xray() { :; }
restarts() { local c; c=$(grep -c '^systemctl restart xray$' "$WORK/systemctl.log" 2>/dev/null || true); printf '%s' "${c:-0}"; }

# ---------- 1. TSV de límites: ida y vuelta ----------
proto_limit_set "$XRAY_LIMIT_TSV" alice 3
expect_eq "límite Xray alice=3" "3" "$(proto_limit_get "$XRAY_LIMIT_TSV" alice)"
expect_eq "modo 600 del TSV" "600" "$(stat -c %a "$XRAY_LIMIT_TSV")"
check "formato TSV usuario<TAB>máximo" awk -F'\t' 'NF!=2{exit 1}' "$XRAY_LIMIT_TSV"
proto_limit_set "$XRAY_LIMIT_TSV" alice 1
expect_eq "límite Xray alice=1 tras reescribir" "1" "$(proto_limit_get "$XRAY_LIMIT_TSV" alice)"
proto_limit_set "$HYST_LIMIT_TSV" bob 2
proto_limit_set "$HYST2_LIMIT_TSV" carol 5
proto_limit_set "$ZIVPN_LIMIT_TSV" dave 1
expect_eq "límite Hysteria bob=2" "2" "$(proto_limit_get "$HYST_LIMIT_TSV" bob)"
expect_eq "límite Hysteria2 carol=5" "5" "$(proto_limit_get "$HYST2_LIMIT_TSV" carol)"
expect_eq "límite ZiVPN dave=1" "1" "$(proto_limit_get "$ZIVPN_LIMIT_TSV" dave)"
proto_limit_set "$XRAY_LIMIT_TSV" alice 0
expect_eq "límite 0 elimina la fila" "" "$(proto_limit_get "$XRAY_LIMIT_TSV" alice)"
proto_limit_set "$XRAY_LIMIT_TSV" alice abc
expect_eq "límite inválido elimina la fila" "" "$(proto_limit_get "$XRAY_LIMIT_TSV" alice)"
proto_limit_del "$HYST_LIMIT_TSV" bob
expect_eq "borrar límite Hysteria bob" "" "$(proto_limit_get "$HYST_LIMIT_TSV" bob)"

# ---------- 2. Escrituras atómicas ----------
CFG="$WORK/etc/xray/config.json"
printf '{"inbounds": []}' > "$CFG"
TMPJ=$(mktemp "$WORK/cfg.XXXXXX.json")
printf '{"inbounds": [{"tag": "vless-ws", "settings": {"clients": []}}]}' > "$TMPJ"
atomic_install_json "$TMPJ" "$CFG" 1
check "atomic_install_json válido instala" grep -q 'vless-ws' "$CFG"
check "atomic_install_json deja .backup con lo anterior" grep -q '"inbounds": \[\]' "$CFG.backup"
expect_eq "atomic_install_json válido no reinicia" "0" "$(restarts)"
TMPJ2=$(mktemp "$WORK/cfg.XXXXXX.json")
printf '{json roto' > "$TMPJ2"
check_not "atomic_install_json inválido falla" atomic_install_json "$TMPJ2" "$CFG" 1
check "config intacta tras JSON inválido" grep -q 'vless-ws' "$CFG"
check "sin .tmp huérfano tras fallo" test ! -e "$TMPJ2"
TMPJ3=$(mktemp "$WORK/cfg.XXXXXX.json")
printf '{"inbounds": []}' > "$TMPJ3"
export XRAY_TEST_RC=1
check_not "atomic_install_json con xray -test fallido falla" atomic_install_json "$TMPJ3" "$CFG" 1
export XRAY_TEST_RC=0
check "config intacta tras xray -test fallido" grep -q 'vless-ws' "$CFG"
DB="$WORK/etc/xray/vless.txt"
: > "$DB"
atomic_append_db "$DB" "alice uuid-1 2030-01-01"
check "atomic_append_db agrega fila de 3 campos" grep -q '^alice uuid-1 2030-01-01$' "$DB"
check_not "atomic_append_db rechaza línea de 4 campos" atomic_append_db "$DB" "bob uuid-2 2030-01-01 extra"
check "DB intacta tras append inválido" test "$(wc -l < "$DB")" -eq 1

# ---------- 3. add_xray con protocolo inválido: sin reinicio ni cambios ----------
cat > "$CFG" <<'EOF'
{"inbounds": [
  {"tag": "vless-ws", "protocol": "vless", "settings": {"clients": []}},
  {"tag": "vmess-ws", "protocol": "vmess", "settings": {"clients": []}},
  {"tag": "trojan-ws", "protocol": "trojan", "settings": {"clients": []}}
]}
EOF
: > "$WORK/etc/xray/vless.txt"; : > "$WORK/etc/xray/vmess.txt"; : > "$WORK/etc/xray/trojan.txt"
: > "$WORK/systemctl.log"
CFG_BEFORE=$(sha256sum "$CFG" | awk '{print $1}')
printf '9\ntestuser\n30\nn\n' | add_xray >/dev/null 2>&1
expect_eq "add_xray protocolo inválido no reinicia" "0" "$(restarts)"
expect_eq "add_xray protocolo inválido no toca config" "$CFG_BEFORE" "$(sha256sum "$CFG" | awk '{print $1}')"
check_not "add_xray protocolo inválido no crea fila en vless.txt" grep -q testuser "$WORK/etc/xray/vless.txt"
check_not "add_xray protocolo inválido no crea límite" test -s "$XRAY_LIMIT_TSV"

# ---------- 4. add_xray VLESS correcto: config + DB + límite + 1 reinicio ----------
printf '1\nalice\n30\nn\n\n' | add_xray >/dev/null 2>&1
expect_eq "add_xray VLESS reinicia exactamente 1 vez" "1" "$(restarts)"
check "add_xray VLESS deja usuario en config" grep -q '"email": "alice"' "$CFG"
check "add_xray VLESS deja fila en vless.txt" grep -q '^alice [0-9a-f-]* 20' "$WORK/etc/xray/vless.txt"
expect_eq "add_xray VLESS límite por defecto 1" "1" "$(xray_limit_get alice)"
check "add_xray VLESS deja .backup" test -f "$CFG.backup"
check "add_xray VLESS deja respaldo previo" ls "$WORK/backups"/nexora-tunnel_backup_*.tar.gz >/dev/null 2>&1

# ---------- 5. del_xray ----------
printf 'bob secret-1 2030-01-01\n' > "$WORK/etc/xray/vless.txt"
xray_limit_set bob 2
: > "$WORK/systemctl.log"
printf 'bob\n' | del_xray >/dev/null 2>&1
check_not "del_xray usuario solo-txt no reinicia (config sin cambios)" grep -q '^systemctl restart xray$' "$WORK/systemctl.log"
check_not "del_xray quita la fila de vless.txt" grep -q '^bob ' "$WORK/etc/xray/vless.txt"
expect_eq "del_xray quita el límite" "" "$(xray_limit_get bob)"
# Usuario presente en config: sí debe reiniciar.
TMPJ4=$(mktemp "$WORK/cfg.XXXXXX.json")
jq --arg u carol '.inbounds[0].settings.clients += [{"id": "uuid-carol", "email": $u}]' "$CFG" > "$TMPJ4"
mv "$TMPJ4" "$CFG"
printf 'carol uuid-carol 2030-01-01\n' >> "$WORK/etc/xray/vless.txt"
xray_limit_set carol 1
: > "$WORK/systemctl.log"
printf 'carol\n' | del_xray >/dev/null 2>&1
expect_eq "del_xray con cambio en config reinicia 1 vez" "1" "$(restarts)"
check_not "del_xray quita a carol de config" grep -q '"email": "carol"' "$CFG"

# ---------- 6. Conteo Xray: definición única y ventana de 15 min ----------
# Fase 4: XRAY_COUNT_AWK tiene una sola definición (lib/xray-count.awk);
# el instalador ensamblado la lleva expandida por el ensamblador y el
# menú saneado por el saneador. La comprobación completa (incluido el
# menú saneado) vive en test-xray-count-single-definition.sh; aquí se
# comprueba que la lib coincide con el instalador ensamblado y que
# ningún módulo ni el menú llevan ya una asignación propia.
if python3 - "$ROOT/legacy/lib/xray-count.awk" "$INSTALLER" "$MENU" "$ROOT/legacy/modules" <<'PYEOF'
import os, re, sys
lib_path, installer, menu, modules_dir = sys.argv[1:5]
def prog(path):
    s = open(path, encoding="utf-8").read()
    progs = re.findall(r"XRAY_COUNT_AWK='\n(.*?)\n'", s, re.S)
    assert len(progs) == 1, "se esperaba 1 programa awk en " + path
    return progs[0]
assert prog(lib_path) == prog(installer), "la lib difiere del instalador ensamblado"
for path in [menu] + [os.path.join(modules_dir, f) for f in sorted(os.listdir(modules_dir))]:
    assert "XRAY_COUNT_AWK='" not in open(path, encoding="utf-8").read(), \
        "queda una asignación XRAY_COUNT_AWK en " + path
print("definición única del awk (lib == instalador ensamblado)")
PYEOF
then ok "definición única del awk (lib == instalador ensamblado)"; else fail "definición única del awk (lib == instalador ensamblado)"; fi
NOW=$(date '+%Y-%m-%dT%H:%M:%S')
OLD=$(date -d '1 hour ago' '+%Y-%m-%dT%H:%M:%S')
ACCLOG="$WORK/var/log/xray/access.log"
{
  printf '%s tcp:1.1.1.1:1111 accepted tcp:a.com:443 [alice]\n' "$NOW"
  printf '%s tcp:1.1.1.1:1112 accepted tcp:b.com:443 [alice]\n' "$NOW"
  printf '%s tcp:1.1.1.1:1113 accepted tcp:c.com:443 [alice]\n' "$NOW"
  printf '%s tcp:2.2.2.2:2222 accepted tcp:d.com:443 [bob]\n' "$NOW"
  printf '%s tcp:1.1.1.1:1114 accepted tcp:e.com:443 [alice]\n' "$OLD"
  printf '%s tcp:2.2.2.2:2223 rejected tcp:f.com:443 [bob]\n' "$NOW"
} > "$ACCLOG"
expect_eq "conteo alice (3 recientes, 1 vieja fuera)" "3" "$(xray_recent_count alice "$ACCLOG")"
expect_eq "conteo bob (1 accepted, 1 rejected fuera)" "1" "$(xray_recent_count bob "$ACCLOG")"
expect_eq "conteo usuario sin líneas" "0" "$(xray_recent_count nadie "$ACCLOG")"
xray_limit_set alice 2
ALICE_N=$(xray_recent_count alice "$ACCLOG")
if (( ALICE_N > 2 )); then ok "alice sobre el límite (3 > 2) se detecta"; else fail "alice sobre el límite (3 > 2) se detecta"; fi

# ---------- 7. Enmascarado del log de instalación ----------
PASSWORD="SecretoDelPanel123"; OBFS="ObfsSecreto456"; KEY_ID="123456789"; KEY_SECRET="AAEtokenTelegramSecreto0123456789"; KEY="$KEY_ID:$KEY_SECRET"
MYID="987654321"; HYST2_INITIAL_TOKEN="TokenHyst2Secreto789"
_default_password="ClavePorDefectoSecreta"; _default_obfs="ObfsPorDefectoSecreto"
UUID_SECRETO="11111111-2222-3333-4444-555555555555"
# El encabezado PEM se construye por partes: el literal completo lo
# rechaza tests/security/test-current-tree.sh (parece una clave real).
PEM_BEGIN="-----BEGIN PRIVATE KEY""-----"
cat > "$LOG_FILE" <<EOF
Instalando paquetes...
password=$PASSWORD
obfs-password: $OBFS
Telegram token: $KEY id $MYID
token=$HYST2_INITIAL_TOKEN
uuid $UUID_SECRETO
$PEM_BEGIN
MIIEvgIBADANBgkqhkiG9w0BAQEFAASC
-----END PRIVATE KEY-----
_default_password=$_default_password
Línea benigna sin secretos: el servicio arranca en el puerto 443.
EOF
chmod 600 "$LOG_FILE"
mask_install_log
for s in "$PASSWORD" "$OBFS" "$KEY" "$MYID" "$HYST2_INITIAL_TOKEN" "$UUID_SECRETO" "MIIEvgIBADANBgkqhkiG9w0BAQEFAASC" "$_default_password" "$_default_obfs"; do
  check_not "log enmascarado no muestra [$s]" grep -Fq "$s" "$LOG_FILE"
done
check "log enmascarado conserva la línea benigna" grep -q 'Línea benigna sin secretos' "$LOG_FILE"
check "log enmascarado marca [REDACTED]" grep -q 'REDACTED' "$LOG_FILE"
check "fuente fija LOG_FILE en modo 0600" grep -Fq 'chmod 600 "$LOG_FILE"' "$INSTALLER"

# ---------- 8. Entrada visible de contraseña (PTY) ----------
cat > "$WORK/pty-match.sh" <<EOF
#!/usr/bin/env bash
source "$WORK/lib.sh"
RED=""; GREEN=""; YELLOW=""; BLUE=""; NC=""
confirm_secret "Secreto123" "la contraseña"
EOF
cat > "$WORK/pty-mismatch.sh" <<EOF
#!/usr/bin/env bash
source "$WORK/lib.sh"
RED=""; GREEN=""; YELLOW=""; BLUE=""; NC=""
confirm_secret "Secreto123" "la contraseña"
EOF
chmod +x "$WORK/pty-match.sh" "$WORK/pty-mismatch.sh"
printf 'Secreto123\n' | script -qec "bash $WORK/pty-match.sh" "$WORK/typescript-match" >/dev/null 2>&1
PTY_MATCH_RC=$?
expect_eq "confirm_secret coincide (código 0)" "0" "$PTY_MATCH_RC"
check "la contraseña SE VE al teclear (PTY)" grep -q 'Secreto123' "$WORK/typescript-match"
printf 'OtraCosa\n' | script -qec "bash $WORK/pty-mismatch.sh" "$WORK/typescript-mismatch" >/dev/null 2>&1
PTY_MISMATCH_RC=$?
expect_eq "confirm_secret rechaza si no coincide (código 1)" "1" "$PTY_MISMATCH_RC"
# Única excepción: la clave HMAC del producto (marcada "# hmac-oculta").
check_not "el instalador no tiene read -rsp (nada silencioso)" bash -c "grep -h 'read -rsp' '$INSTALLER' '$MENU' | grep -vq '# hmac-oculta\$'"
check "create_user usa read -rp visible para la contraseña" grep -Fq 'read -rp "  Contraseña: "' "$MENU"

# ---------- 9. Conclusión ACC-L4: Xray no admite recarga ----------
# (la nota ACC-L4 menciona SIGHUP para explicar que MATARÍA el proceso;
# lo que no debe existir es su USO como señal: kill -HUP / trap HUP).
# Fase 2: la ausencia debe comprobarse en AMBOS archivos (el menú ya no
# vive dentro del instalador).
check_not "sin kill -HUP en el instalador ni en el menú" grep -q 'kill -HUP' "$INSTALLER" "$MENU"
check_not "sin trap HUP en el instalador ni en el menú" grep -Eq 'trap[^#]*HUP' "$INSTALLER" "$MENU"
check "la nota ACC-L4 explica que SIGHUP mataría el proceso" grep -q 'SIGHUP MATARÍA' "$MENU"
check "restart de Xray se conserva (no hay recarga)" grep -q 'systemctl restart xray' "$INSTALLER" "$MENU"

# ---------- 10. Respaldo automático ----------
mkdir -p "$WORK/etc/xray"
printf '{"inbounds": []}' > "$WORK/etc/xray/config.json"
BK=$(backup_snapshot_quiet)
check "backup_snapshot_quiet crea el tarball" test -f "$BK"
check "backup_snapshot_quiet verifica el tarball" tar -tzf "$BK" >/dev/null 2>&1
check "el respaldo incluye la config Xray" tar -tzf "$BK" 2>/dev/null | grep -q 'etc/xray/config.json$'
check "el respaldo respeta NEXORA_TUNNEL_BACKUP_DIR" test "${BK#$WORK/backups/}" != "$BK"
check "restore_snapshot documenta tar -xzf" grep -q 'tar -xzf' "$MENU"

# ---------- Resumen ----------
printf 'legacy limits/atomic/backup/mask/visible: %s/%s checks ok\n' "$((CHECKS - FAILURES))" "$CHECKS"
exit "$FAILURES"
