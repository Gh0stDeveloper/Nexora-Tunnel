#!/usr/bin/env bash
# tests/unit/lib/menu-sandbox.sh — entorno aislado para ejecutar funciones
# del menú heredado (legacy/menu/menu.sh) con rutas reescritas a un
# directorio temporal ($T) y comandos del sistema simulados. Lo cargan
# test-clients.sh y test-xray-live.sh con `source`; requiere ROOT.
# shellcheck disable=SC2034
FAILURES=0
CHECKS=0
ok()   { CHECKS=$((CHECKS + 1)); printf 'ok %s\n' "$1"; }
fail() { CHECKS=$((CHECKS + 1)); FAILURES=$((FAILURES + 1)); printf 'FAIL %s\n' "$1" >&2; }
check() { local label="$1"; shift; if "$@"; then ok "$label"; else fail "$label"; fi; }
has() { grep -qF -- "$1" "$2" 2>/dev/null; }
hasnt() { ! grep -qF -- "$1" "$2" 2>/dev/null; }

command -v jq >/dev/null 2>&1 || { echo "jq no disponible: se omite ${0##*/}" >&2; exit 0; }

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
cat > "$T/usr/local/bin/xray" <<EOF
#!/bin/bash
echo "xray \$*" >> "$LOG"
if [[ "\$1" == api && "\$2" == adu ]]; then
  [[ -f "$T/xray-adu-fail" ]] && { echo "Added 0 user(s) in total."; exit 0; }
  n=\$(jq '[.inbounds[] | ((.settings.clients // []) + (.settings.users // []))[]] | length' "\${!#}")
  echo "Added \$n user(s) in total."
elif [[ "\$1" == api && "\$2" == rmu ]]; then
  echo "Removed 1 user(s) in total."
fi
exit 0
EOF
cat > "$T/bin/setpriv" <<EOF
#!/bin/bash
echo "setpriv \$*" >> "$LOG"
while [[ "\$1" == --* ]]; do shift; done
exec "\$@"
EOF
cat > "$T/bin/iptables" <<EOF
#!/bin/bash
echo "iptables \$*" >> "$LOG"
[[ "\$1" == -D ]] && exit 1
# Con \$T/ipt-absent, -C responde "la regla no existe".
if [[ -f "$T/ipt-absent" ]]; then for a in "\$@"; do [[ "\$a" == -C ]] && exit 1; done; fi
exit 0
EOF
cat > "$T/bin/getent" <<EOF
#!/bin/bash
if [[ "\$1 \$2" == "group nexora-xray-api" ]]; then
  [[ -f "$T/group-api" ]] && { echo "nexora-xray-api:x:999:"; exit 0; }
  exit 2
fi
if [[ "\$1" == ahostsv4 && -f "$T/resolve-\$2" ]]; then echo "\$(cat "$T/resolve-\$2") STREAM \$2"; exit 0; fi
[[ "\$1" == ahostsv4 ]] && exit 2
exec /usr/bin/getent "\$@"
EOF
cat > "$T/bin/groupadd" <<EOF
#!/bin/bash
echo "groupadd \$*" >> "$LOG"; touch "$T/group-api"
EOF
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

# ps simulado para el conteo de sesiones SSH: lee $T/ps-<usuario>
# (una línea "pid etimes comm" por proceso del usuario).
cat > "$T/bin/ps" <<EOF2
#!/bin/bash
u=""; prev=""
for a in "\$@"; do [[ "\$prev" == -u ]] && u="\$a"; prev="\$a"; done
if [[ -n "\$u" ]]; then
  [[ -f "$T/ps-\$u" ]] || exit 1
  if [[ "\$*" == *"-o comm="* ]]; then awk '{print \$3}' "$T/ps-\$u"; else cat "$T/ps-\$u"; fi
  exit 0
fi
exec /bin/ps "\$@"
EOF2
chmod 755 "$T/bin/ps"

# Protección de cuentas: grupos y sshd simulados.
cat > "$T/bin/usermod" <<EOF2
#!/bin/bash
echo "usermod \$*" >> "$LOG"
EOF2
cat > "$T/bin/gpasswd" <<EOF2
#!/bin/bash
echo "gpasswd \$*" >> "$LOG"
EOF2
cat > "$T/bin/sshd" <<EOF2
#!/bin/bash
echo "sshd \$*" >> "$LOG"; exit "\${SSHD_RC:-0}"
EOF2
# getent passwd: los usuarios creados por useradd simulado tienen /bin/false.
mv "$T/bin/getent" "$T/bin/getent.base"
cat > "$T/bin/getent" <<EOF2
#!/bin/bash
if [[ "\$1" == passwd ]]; then
  grep -qxF -- "\$2" "$T/users" && { echo "\$2:x:1001:1001::/home/\$2:/bin/false"; exit 0; }
  [[ "\$2" == root ]] && { echo "root:x:0:0:root:/root:/bin/bash"; exit 0; }
  exit 2
fi
exec "$T/bin/getent.base" "\$@"
EOF2
chmod 755 "$T/bin/usermod" "$T/bin/gpasswd" "$T/bin/sshd" "$T/bin/getent"
# ip simulado (interfaz por defecto eth0) para nexora-hy2-hop.
cat > "$T/bin/ip" <<'EOF2'
#!/bin/bash
echo "default via 192.0.2.1 dev eth0 proto dhcp"
EOF2
chmod 755 "$T/bin/ip"
