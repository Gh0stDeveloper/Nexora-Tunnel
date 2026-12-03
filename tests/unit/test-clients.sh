#!/usr/bin/env bash
# Modelo único "Cliente" del menú heredado (legacy/menu/menu.sh):
#  - alta conjunta SSH + Xray + Hysteria 2 + TUIC con un mismo UUID,
#    una sola expiración y un solo límite;
#  - todo o nada: si un protocolo falla, se deshace lo ya creado;
#  - renovación a una misma fecha en todos los protocolos;
#  - enlaces exportables y suscripción (nginx /sub/ sin listado,
#    contenido base64 estándar, revocación);
#  - baja conjunta y limpieza del registro;
#  - resumen de servicios y de clientes de la cabecera.
# Se ejecuta el menú real con rutas reescritas a un directorio temporal y
# comandos del sistema simulados (useradd, chage, systemctl, nginx...).
set -u
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
FAILURES=0
CHECKS=0
ok()   { CHECKS=$((CHECKS + 1)); printf 'ok %s\n' "$1"; }
fail() { CHECKS=$((CHECKS + 1)); FAILURES=$((FAILURES + 1)); printf 'FAIL %s\n' "$1" >&2; }
check() { local label="$1"; shift; if "$@"; then ok "$label"; else fail "$label"; fi; }
has() { grep -qF -- "$1" "$2" 2>/dev/null; }
hasnt() { ! grep -qF -- "$1" "$2" 2>/dev/null; }

command -v jq >/dev/null 2>&1 || { echo "jq no disponible: se omite test-clients" >&2; exit 0; }

T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/etc/xray" "$T/etc/hysteria2" "$T/etc/tuic" "$T/etc/nexora-tunnel/deekayvpn" \
  "$T/etc/nginx/conf.d" "$T/lock" "$T/libexec" "$T/usr/local/bin" "$T/home/vps/public_html" "$T/log" "$T/root"
LOG="$T/calls.log"; : > "$LOG"
: > "$T/users"

# --- comandos simulados ---
cat > "$T/bin/useradd" <<EOF
#!/bin/bash
echo "useradd \$*" >> "$LOG"; echo "\${!#}" >> "$T/users"
EOF
cat > "$T/bin/userdel" <<EOF
#!/bin/bash
echo "userdel \$*" >> "$LOG"; u="\${!#}"; grep -vxF -- "\$u" "$T/users" > "$T/users.n"; mv "$T/users.n" "$T/users"
EOF
cat > "$T/bin/chpasswd" <<EOF
#!/bin/bash
echo "chpasswd \$(cat)" >> "$LOG"
EOF
cat > "$T/bin/chage" <<EOF
#!/bin/bash
echo "chage \$*" >> "$LOG"
[[ "\$1" == -l ]] && echo "Account expires						: never"
exit 0
EOF
cat > "$T/bin/id" <<EOF
#!/bin/bash
grep -qxF -- "\$1" "$T/users" && exit 0
[[ "\$1" == root ]] && exit 0
exit 1
EOF
cat > "$T/bin/pkill" <<'EOF'
#!/bin/bash
exit 0
EOF
cat > "$T/bin/systemctl" <<EOF
#!/bin/bash
echo "systemctl \$*" >> "$LOG"
if [[ "\$1" == show ]]; then
  for a in "\$@"; do
    case "\$a" in
      xray.service|ssh.service) printf 'LoadState=loaded\nActiveState=active\nUnitFileState=enabled\n\n' ;;
      tuic-server.service) printf 'LoadState=loaded\nActiveState=failed\nUnitFileState=enabled\n\n' ;;
      naiveproxy.service) printf 'LoadState=loaded\nActiveState=inactive\nUnitFileState=disabled\n\n' ;;
      *.service) printf 'LoadState=not-found\nActiveState=inactive\nUnitFileState=\n\n' ;;
    esac
  done
fi
exit 0
EOF
cat > "$T/bin/nginx" <<EOF
#!/bin/bash
echo "nginx \$*" >> "$LOG"; exit "\${NGINX_RC:-0}"
EOF
cat > "$T/bin/curl" <<'EOF'
#!/bin/bash
echo 203.0.113.7
EOF
printf '#!/bin/bash\nexit 0\n' > "$T/usr/local/bin/xray"
cat > "$T/libexec/tuic-sync-config" <<EOF
#!/bin/bash
echo "tuic-sync" >> "$LOG"
[[ -f "$T/tuic-sync-fail" ]] && exit 1
echo '{}' > "$T/etc/tuic/config.json"
EOF
chmod 755 "$T"/bin/* "$T/usr/local/bin/xray" "$T/libexec/tuic-sync-config"

# --- estado inicial del servidor ---
echo 'vpn.example.com' > "$T/etc/nexora-tunnel/deekayvpn/domain.txt"
echo 'ns.example.com' > "$T/etc/nexora-tunnel/deekayvpn/slowdns_ns.txt"
cat > "$T/etc/xray/config.json" <<'EOF'
{"inbounds":[
 {"tag":"vless-ws","settings":{"clients":[]}},
 {"tag":"vless-grpc","settings":{"clients":[]}},
 {"tag":"vmess-ws","settings":{"clients":[]}},
 {"tag":"trojan-ws","settings":{"clients":[]}}
]}
EOF
echo '{"obfs":{"salamander":{"password":"obfs-pass"}}}' > "$T/etc/hysteria2/config.json"
: > "$T/etc/hysteria2/users.txt"; : > "$T/etc/tuic/users.txt"; echo '{}' > "$T/etc/tuic/config.json"
echo 'server { listen 85; server_name 127.0.0.1 localhost; root /home/vps/public_html; location / { try_files $uri $uri/ /index.php?$args; } }' \
  > "$T/etc/nginx/conf.d/vps.conf"

# --- menú con rutas reescritas, sin el bucle principal ---
MENU="$T/menu.sh"
awk '/^NEXORA_PUBLIC_IP="\$\(server_ip\)"$/ { exit } { print }' "$ROOT/legacy/menu/menu.sh" \
  | sed -e "s#/run/lock/#$T/lock/#g" -e "s#/usr/local/libexec/#$T/libexec/#g" \
        -e "s#/usr/local/bin/#$T/usr/local/bin/#g" -e "s#/home/vps/#$T/home/vps/#g" \
        -e "s#/var/log/#$T/log/#g" -e "s#/root/#$T/root/#g" -e "s#/etc/#$T/etc/#g" > "$MENU"
grep -q '^client_create() {' "$MENU" || { echo "menú recortado sin client_create" >&2; exit 1; }

run_menu() { # run_menu <entrada> <código bash>
  printf '%b' "$1" | PATH="$T/bin:$PATH" bash -c "
    source '$MENU' >/dev/null 2>&1
    clear() { :; }; sleep() { :; }
    proto_is_installed() { return 0; }
    backup_snapshot_quiet() { printf '%s' '$T/backup.tgz'; }
    $2
  " 2>&1
}

TODAY="$(date +%Y-%m-%d)"
EXP30="$(date -d '+30 days' +%Y-%m-%d)"

# 1) Alta conjunta: nombre, días, límite, protocolos (Enter = todos),
#    contraseña SSH, confirmación y salida de la ficha.
out="$(run_menu 'ana\n30\n2\n\nclave123\ns\n0\n' 'client_create')"
check "alta: SSH creado con expiración" grep -q "^useradd -s /bin/false -M -e $EXP30 ana$" "$LOG"
check "alta: contraseña SSH asignada" has 'chpasswd ana:clave123' "$LOG"
uuid="$(awk '$1=="ana"{print $2}' "$T/etc/xray/vless.txt" 2>/dev/null)"
check "alta: UUID VLESS registrado" bash -c "[[ '$uuid' =~ ^[0-9a-f-]{36}\$ ]]"
check "alta: VMess con el mismo UUID" has "ana $uuid $EXP30" "$T/etc/xray/vmess.txt"
check "alta: Trojan registrado" grep -q "^ana [0-9a-f]\{24\} $EXP30$" "$T/etc/xray/trojan.txt"
check "alta: Xray config con 4 entradas de ana" \
  bash -c "[[ \$(jq '[.inbounds[].settings.clients[] | select(.email==\"ana\")] | length' '$T/etc/xray/config.json') == 4 ]]"
check "alta: Hysteria 2 con el mismo UUID como token" has "ana $uuid $EXP30" "$T/etc/hysteria2/users.txt"
check "alta: TUIC con el mismo UUID" grep -q "^ana $uuid [0-9a-f]\{24\} $EXP30$" "$T/etc/tuic/users.txt"
check "alta: límites de 2 en los cuatro protocolos" bash -c "
  grep -qx \$'ana\t2' '$T/etc/nexora-tunnel/ssh-limits.tsv' && grep -qx \$'ana\t2' '$T/etc/nexora-tunnel/xray-limits.tsv' &&
  grep -qx \$'ana\t2' '$T/etc/nexora-tunnel/hysteria2-limits.tsv' && grep -qx \$'ana\t2' '$T/etc/nexora-tunnel/tuic-limits.tsv'"
check "alta: registro del cliente (contraseña, sin suscripción)" grep -qx 'ana clave123 -' "$T/etc/nexora-tunnel/clients.db"
check "alta: registro en modo 600" bash -c "[[ \$(stat -c %a '$T/etc/nexora-tunnel/clients.db') == 600 ]]"
check "alta: la ficha muestra la contraseña SSH" grep -qF 'clave123' <<< "$out"
check "alta: la ficha muestra el NS de SlowDNS" grep -qF 'ns.example.com' <<< "$out"

# 2) Nombre repetido: se rechaza y se vuelve a pedir.
out="$(run_menu 'ana\n00\n' 'client_create')"
check "alta: nombre existente rechazado" grep -qF "'ana' ya existe" <<< "$out"

# 3) Todo o nada: TUIC falla y se deshacen SSH, Xray y Hysteria 2.
touch "$T/tuic-sync-fail"
out="$(run_menu 'beto\n10\n1\n\n\ns\n' 'client_create')"
rm -f "$T/tuic-sync-fail"
check "reversión: informa el fallo de TUIC" grep -qF '✘ TUIC' <<< "$out"
check "reversión: SSH deshecho" grep -q '^userdel .*beto$' "$LOG"
check "reversión: Xray deshecho" hasnt 'beto' "$T/etc/xray/vless.txt"
check "reversión: Xray config sin beto" bash -c "! grep -q '\"beto\"' '$T/etc/xray/config.json'"
check "reversión: Hysteria 2 deshecho" hasnt 'beto' "$T/etc/hysteria2/users.txt"
check "reversión: TUIC sin beto" hasnt 'beto' "$T/etc/tuic/users.txt"
check "reversión: sin registro de beto" hasnt 'beto' "$T/etc/nexora-tunnel/clients.db"

# 4) Selección parcial de protocolos (solo Xray y Hysteria 2).
run_menu 'carla\n5\n0\n2 3\ns\n0\n' 'client_create' >/dev/null
check "selección: carla solo en Xray" bash -c "grep -q '^carla ' '$T/etc/xray/vless.txt' && ! grep -q '^carla' '$T/users'"
check "selección: carla en Hysteria 2 y no en TUIC" bash -c "grep -q '^carla ' '$T/etc/hysteria2/users.txt' && ! grep -q '^carla ' '$T/etc/tuic/users.txt'"
check "selección: límite 0 no deja entrada" hasnt 'carla' "$T/etc/nexora-tunnel/xray-limits.tsv"

# 5) Enlaces exportables.
links="$(run_menu '' 'client_links ana')"
check "enlaces: VLESS WS TLS" grep -qF "vless://$uuid@vpn.example.com:443?type=ws" <<< "$links"
check "enlaces: VLESS sin TLS en 80" grep -qF "vless://$uuid@vpn.example.com:80?type=ws&security=none" <<< "$links"
check "enlaces: VMess" grep -q $'^VMess WS TLS (443)\tvmess://' <<< "$links"
check "enlaces: Trojan" grep -q $'^Trojan WS TLS (443)\ttrojan://' <<< "$links"
check "enlaces: Hysteria 2 con obfs" grep -qF "hysteria2://$uuid@vpn.example.com:36713?" <<< "$links"
check "enlaces: TUIC" grep -qF "tuic://$uuid:" <<< "$links"
check "enlaces: ninguno vacío" bash -c "! awk -F'\t' '\$2==\"\"' <<< '$links' | grep -q ."

# 6) Suscripción.
run_menu 'n\n' 'client_sub_publish ana' >/dev/null
tok="$(awk '$1=="ana"{print $3}' "$T/etc/nexora-tunnel/clients.db")"
check "suscripción: token de 32 hex" bash -c "[[ '$tok' =~ ^[0-9a-f]{32}\$ ]]"
check "suscripción: nginx con /sub/ sin listado" has 'location ^~ /sub/ { autoindex off;' "$T/etc/nginx/conf.d/vps.conf"
check "suscripción: nginx validado" has 'nginx -t' "$LOG"
check "suscripción: directorio 711" bash -c "[[ \$(stat -c %a '$T/home/vps/public_html/sub') == 711 ]]"
check "suscripción: contenido base64 con los enlaces" bash -c "base64 -d '$T/home/vps/public_html/sub/$tok' | grep -q '^tuic://'"
check "suscripción: SSH fuera de la suscripción" bash -c "! base64 -d '$T/home/vps/public_html/sub/$tok' | grep -q clave123"
check "suscripción: contraseña SSH conservada" grep -qx "ana clave123 $tok" "$T/etc/nexora-tunnel/clients.db"
before="$(cat "$T/etc/nginx/conf.d/vps.conf")"
run_menu 'n\n' 'client_sub_publish ana' >/dev/null
check "suscripción: republicar no duplica la ubicación ni cambia el token" bash -c "
  [[ \"\$(cat '$T/etc/nginx/conf.d/vps.conf')\" == '$before' ]] && grep -qx 'ana clave123 $tok' '$T/etc/nexora-tunnel/clients.db'"
run_menu '' 'client_sub_revoke ana' >/dev/null
check "suscripción: revocar borra el archivo" bash -c "[[ ! -e '$T/home/vps/public_html/sub/$tok' ]]"
check "suscripción: revocar limpia el token" grep -qx 'ana clave123 -' "$T/etc/nexora-tunnel/clients.db"
# nginx rechaza la configuración: se restaura la copia.
cp "$T/etc/nginx/conf.d/vps.conf.bak-sub" "$T/etc/nginx/conf.d/vps.conf"
out="$(NGINX_RC=1 run_menu 'n\n' 'client_sub_publish ana')"
check "suscripción: nginx -t falla -> error visible" grep -qF 'nginx rechazó' <<< "$out"
check "suscripción: nginx -t falla -> configuración restaurada" hasnt '/sub/' "$T/etc/nginx/conf.d/vps.conf"

# 7) Renovación conjunta a una misma fecha.
NEW="$(date -d "$EXP30 +10 days" +%Y-%m-%d)"
run_menu '10\n\n' 'client_renew ana' >/dev/null
check "renovar: SSH con chage -E" grep -q "^chage -E $NEW ana$" "$LOG"
check "renovar: VLESS/VMess/Trojan" bash -c "grep -q ' $NEW$' '$T/etc/xray/vless.txt' && grep -q ' $NEW$' '$T/etc/xray/vmess.txt' && grep -q ' $NEW$' '$T/etc/xray/trojan.txt'"
check "renovar: Hysteria 2" has "ana $uuid $NEW" "$T/etc/hysteria2/users.txt"
check "renovar: TUIC (columna 4)" grep -q "^ana $uuid [0-9a-f]\{24\} $NEW$" "$T/etc/tuic/users.txt"

# 8) Cabecera: resumen de clientes y de servicios.
summary="$(run_menu '' 'client_header_summary')"
check "cabecera: 2 clientes (ana, carla), carla vence en 7 días" bash -c "[[ '$summary' == '2 1 0' ]]"
svc="$(run_menu '' 'service_summary_line')"
check "cabecera: servicios activos contados" grep -qF '2 activos' <<< "$svc"
check "cabecera: TUIC caído nombrado" grep -qF 'TUIC' <<< "$svc"
check "cabecera: NaïveProxy deshabilitado no cuenta como caído" bash -c "! grep -qF 'NaïveProxy' <<< '$svc'"
table="$(run_menu '' 'services_status_table')"
check "servicios: tabla omite lo no instalado" bash -c "! grep -q '^  Snell' <<< '$table'"
check "servicios: tabla muestra puertos" grep -qF '443, 80, 8080, 8880, 8443, 8388, 8389 TCP' <<< "$table"

# 9) Baja conjunta.
run_menu 'n\n' 'client_sub_publish ana' >/dev/null
tok="$(awk '$1=="ana"{print $3}' "$T/etc/nexora-tunnel/clients.db")"
out="$(run_menu 'otro\n' 'client_delete ana')"
check "baja: confirmación incorrecta cancela" bash -c "grep -q '^ana ' '$T/etc/xray/vless.txt'"
run_menu 'ana\n\n' 'client_delete ana' >/dev/null
check "baja: SSH eliminado" grep -q '^userdel -r -f ana$' "$LOG"
check "baja: Xray eliminado" bash -c "! grep -q '^ana ' '$T/etc/xray/vless.txt' && ! grep -q '\"ana\"' '$T/etc/xray/config.json'"
check "baja: Hysteria 2 y TUIC eliminados" bash -c "! grep -q '^ana ' '$T/etc/hysteria2/users.txt' && ! grep -q '^ana ' '$T/etc/tuic/users.txt'"
check "baja: suscripción retirada" bash -c "[[ ! -e '$T/home/vps/public_html/sub/$tok' ]]"
check "baja: registro limpio" hasnt 'ana' "$T/etc/nexora-tunnel/clients.db"
check "baja: carla intacta" grep -q '^carla ' "$T/etc/xray/vless.txt"

printf 'clients: %d/%d checks ok\n' "$((CHECKS - FAILURES))" "$CHECKS"
[[ "$FAILURES" -eq 0 ]]
