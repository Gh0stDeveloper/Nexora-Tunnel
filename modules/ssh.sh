#!/usr/bin/env bash

ssh_ports() {
  cat <<'EOF'
tcp 22
tcp 299
tcp 4443
tcp 25
tcp 2082
tcp 2086
tcp 10080
EOF
}

ssh_dependencies() { :; }

ssh_allow_port_conflict() {
  local protocol="$1" port="$2" owner="$3"
  [[ "$protocol" == tcp && "$port" == 22 && ("$owner" == *sshd* || "$owner" == *systemd*) ]]
}

ssh_install_packages() {
  run_cmd apt-get update
  run_cmd apt-get install -y --no-install-recommends \
    openssh-server stunnel4 sslh nodejs openssl ca-certificates fail2ban python3-systemd
}

ssh_certificate_common_name() {
  local value="${NEXORA_TUNNEL_DOMAIN:-$(hostname -s 2>/dev/null || hostname)}"
  value="${value//[^A-Za-z0-9.-]/-}"
  value="${value:0:64}"
  [[ -n "$value" ]] || value=nexora-tunnel.local
  printf '%s' "$value"
}

ssh_prepare_runtime() {
  ensure_dir 755 /run/sshd
}

ssh_ensure_certificate() {
  ensure_dir 700 /etc/xray
  if [[ -s /etc/xray/xray.crt && -s /etc/xray/xray.key ]]; then
    return 0
  fi
  backup_paths /etc/xray/xray.crt /etc/xray/xray.key
  local common_name subject
  common_name="$(ssh_certificate_common_name)"
  subject="/CN=$common_name/O=Nexora Tunnel"
  run_cmd openssl req -x509 -nodes -days 825 -newkey rsa:3072 \
    -keyout /etc/xray/xray.key -out /etc/xray/xray.crt -subj "$subject"
  [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] || chmod 600 /etc/xray/xray.key
  [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] || chmod 644 /etc/xray/xray.crt
}

ssh_install_session_limiter() {
  # ACC-M5: el almacén canónico del límite SSH es /etc/nexora-tunnel/ssh-limits.tsv
  # (formato: usuario<TAB>max_sessions; 0 = ilimitado). El temporizador
  # nexora-tunnel-ssh-limit lo lee cada minuto y, si un usuario supera su límite,
  # mata con TERM las sesiones SOBRANTES MÁS ANTIGUAS (mayor tiempo
  # transcurrido, etimes descendente): la sesión más reciente sobrevive. Es
  # la política opuesta a la del comprobador heredado (que mataba la más
  # nueva con KILL); el TSV es la única fuente moderna y el monitor heredado
  # no lo lee.
  ensure_dir 700 /etc/nexora-tunnel
  [[ -f /etc/nexora-tunnel/ssh-limits.tsv || "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] || {
    touch /etc/nexora-tunnel/ssh-limits.tsv
    chmod 600 /etc/nexora-tunnel/ssh-limits.tsv
  }
  write_file /usr/local/sbin/nexora-tunnel-ssh-limit 700 <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail
# Política del limitador SSH (ACC-M5): lee /etc/nexora-tunnel/ssh-limits.tsv
# (usuario<TAB>max_sessions; 0 = ilimitado). Si un usuario supera su límite,
# mata con TERM las sesiones sobrantes MÁS ANTIGUAS (etimes descendente).
limits=/etc/nexora-tunnel/ssh-limits.tsv
[[ -s "$limits" ]] || exit 0
exec 9>/run/lock/nexora-tunnel-ssh-limit.lock
flock -n 9 || exit 0
while IFS=$'\t ' read -r username maximum _; do
  [[ -n "$username" && "$username" != \#* && "$maximum" =~ ^[0-9]+$ && "$maximum" -gt 0 ]] || continue
  id "$username" >/dev/null 2>&1 || continue
  mapfile -t sessions < <(
    ps -o pid=,etimes=,comm= -u "$username" 2>/dev/null \
      | awk '$3 == "sshd" || $3 == "sshd-session" {print $1 " " $2}' \
      | sort -k2,2nr
  )
  count=${#sessions[@]}
  ((count > maximum)) || continue
  excess=$((count - maximum))
  for ((index=0; index<excess; index++)); do
    pid="${sessions[$index]%% *}"
    [[ "$pid" =~ ^[0-9]+$ ]] && kill -TERM "$pid" 2>/dev/null || true
  done
done < "$limits"
EOF
  install_systemd_unit nexora-tunnel-ssh-limit.service 644 <<'EOF'
[Unit]
Description=Enforce Nexora Tunnel SSH per-user session limits
After=ssh.service

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/nexora-tunnel-ssh-limit
User=root
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=full
ProtectHome=true
ReadOnlyPaths=/etc/nexora-tunnel/ssh-limits.tsv
EOF
  install_systemd_unit nexora-tunnel-ssh-limit.timer 644 <<'EOF'
[Unit]
Description=Run Nexora Tunnel SSH session limiter

[Timer]
OnBootSec=1min
OnUnitActiveSec=1min
AccuracySec=10s
Persistent=true

[Install]
WantedBy=timers.target
EOF
  safe_restart_service nexora-tunnel-ssh-limit.timer
}

ssh_install_fail2ban() {
  # INF-H6: la lista de puertos se genera desde ssh_ports() (todos los puntos
  # de entrada SSH: sshd directo, stunnel y los ws-proxy), no a mano. Un baneo
  # debe bloquear cada puerta de entrada; con solo 22,299 un atacante baneado
  # en 22 seguiría por 4443 o 10080.
  local ports
  ports="$(ssh_ports | awk '$1 == "tcp" {print $2}' | paste -sd, -)"
  [[ -n "$ports" ]] || die "No se pudieron determinar los puertos SSH para fail2ban."
  write_file /etc/fail2ban/jail.d/nexora-tunnel-sshd.local 644 <<EOF
[sshd]
enabled = true
backend = systemd
port = $ports
maxretry = ${NEXORA_TUNNEL_SSH_MAX_RETRIES:-5}
findtime = ${NEXORA_TUNNEL_SSH_FIND_TIME:-600}
bantime = ${NEXORA_TUNNEL_SSH_BAN_TIME:-3600}
ignoreip = 127.0.0.1/8 ::1 ${NEXORA_TUNNEL_ADMIN_IP:-}
EOF
  safe_restart_service fail2ban "fail2ban-client -t"
}

ssh_install_sslh() {
  # Distribution-provided sslh.service files load incompatible defaults across
  # releases. Nexora Tunnel uses one explicit libconfig file and a private unit.
  safe_stop_disable_service sslh
  run_cmd systemctl reset-failed sslh || true
  ensure_dir 755 /etc/sslh

  write_file /etc/sslh/nexora-tunnel.cfg 640 <<'EOF'
foreground: true;
inetd: false;
numeric: true;
timeout: 2;
on-timeout: "ssh";
listen:
(
  { host: "127.0.0.1"; port: "666"; }
);
protocols:
(
  { name: "ssh"; host: "127.0.0.1"; port: "22"; },
  { name: "http"; host: "127.0.0.1"; port: "10080"; }
);
EOF
  [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] || chown root:sslh /etc/sslh/nexora-tunnel.cfg

  write_file /usr/local/sbin/nexora-tunnel-sslh 755 <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail
for binary in /usr/sbin/sslh-select /usr/sbin/sslh-fork /usr/sbin/sslh; do
  [[ -x "$binary" ]] || continue
  exec "$binary" -F/etc/sslh/nexora-tunnel.cfg
done
echo "No se encontró un binario SSLH compatible." >&2
exit 127
EOF

  install_systemd_unit nexora-tunnel-sslh.service 644 <<'EOF'
[Unit]
Description=Nexora Tunnel SSH/HTTP protocol multiplexer
After=network-online.target ssh.service
Wants=network-online.target

[Service]
Type=simple
User=sslh
Group=sslh
ExecStart=/usr/local/sbin/nexora-tunnel-sslh
Restart=on-failure
RestartSec=2s
NoNewPrivileges=true
PrivateTmp=true
ProtectHome=true
ProtectSystem=strict
ProtectKernelTunables=true
ProtectKernelModules=true
ProtectControlGroups=true
RestrictAddressFamilies=AF_INET AF_INET6
ReadOnlyPaths=/etc/sslh/nexora-tunnel.cfg
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
AmbientCapabilities=CAP_NET_BIND_SERVICE

[Install]
WantedBy=multi-user.target
EOF

  safe_restart_service nexora-tunnel-sslh \
    "test -s /etc/sslh/nexora-tunnel.cfg && test -x /usr/local/sbin/nexora-tunnel-sslh"
}

ssh_install() {
  ssh_install_packages
  ssh_prepare_runtime
  ssh_ensure_certificate
  backup_paths \
    /etc/ssh/sshd_config.d/90-nexora-tunnel.conf \
    /etc/stunnel/nexora-tunnel.conf \
    /etc/default/stunnel4 \
    /etc/sslh/nexora-tunnel.cfg \
    /usr/local/sbin/nexora-tunnel-sslh \
    /etc/systemd/system/nexora-tunnel-sslh.service \
    /etc/systemd/system/ws-proxy@.service \
    /etc/socksproxy/proxy.js

  local permit_root="prohibit-password"
  [[ "${NEXORA_TUNNEL_ALLOW_ROOT_PASSWORD:-0}" == 1 ]] && permit_root=yes
  write_file /etc/ssh/sshd_config.d/90-nexora-tunnel.conf 600 <<EOF
# Managed by Nexora Tunnel. Local changes belong in another drop-in.
Port 22
Port 299
PermitRootLogin $permit_root
PasswordAuthentication yes
KbdInteractiveAuthentication no
UsePAM yes
X11Forwarding no
AllowTcpForwarding yes
GatewayPorts no
ClientAliveInterval 120
ClientAliveCountMax 2
MaxAuthTries 4
LoginGraceTime 30
EOF

  write_file /etc/stunnel/nexora-tunnel.conf 600 <<'EOF'
pid = /run/stunnel4/nexora-tunnel.pid
cert = /etc/xray/xray.crt
key = /etc/xray/xray.key
client = no
foreground = no
setuid = stunnel4
setgid = stunnel4
socket = l:TCP_NODELAY=1
socket = r:TCP_NODELAY=1
[sslh]
accept = 0.0.0.0:4443
connect = 127.0.0.1:666
EOF

  write_file /etc/default/stunnel4 644 <<'EOF'
ENABLED=1
FILES="/etc/stunnel/*.conf"
OPTIONS=""
PPP_RESTART=0
EOF

  ssh_install_sslh

  ensure_dir 755 /etc/socksproxy
  write_file /etc/socksproxy/proxy.js 644 <<'EOF'
'use strict';
const net = require('net');
const port = Number.parseInt(process.argv[2], 10);
if (!Number.isInteger(port) || port < 1 || port > 65535) process.exit(64);
const server = net.createServer((client) => {
  client.once('data', () => {
    const target = net.connect(22, '127.0.0.1', () => {
      client.write('HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nUpgrade: websocket\r\n\r\n');
      client.pipe(target);
      target.pipe(client);
    });
    target.on('error', () => client.destroy());
  });
  client.on('error', () => {});
});
server.listen(port, '0.0.0.0');
EOF

  install_systemd_unit ws-proxy@.service 644 <<'EOF'
[Unit]
Description=Nexora Tunnel TCP upgrade proxy on port %i
After=network-online.target ssh.service
Wants=network-online.target

[Service]
Type=simple
User=nobody
Group=nogroup
WorkingDirectory=/etc/socksproxy
ExecStart=/usr/bin/node /etc/socksproxy/proxy.js %i
Restart=on-failure
RestartSec=2s
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=strict
ProtectHome=true
ProtectKernelTunables=true
ProtectKernelModules=true
ProtectControlGroups=true
RestrictAddressFamilies=AF_INET AF_INET6
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
AmbientCapabilities=CAP_NET_BIND_SERVICE
LimitNOFILE=65536

[Install]
WantedBy=multi-user.target
EOF

  safe_restart_service ssh "sshd -t"
  safe_restart_service stunnel4 \
    "openssl x509 -in /etc/xray/xray.crt -noout && test -s /etc/stunnel/nexora-tunnel.conf"
  local port
  for port in 25 2082 2086 10080; do
    safe_restart_service "ws-proxy@$port"
  done
  ssh_install_fail2ban
  ssh_install_session_limiter
}

ssh_uninstall() {
  local path port
  for port in 25 2082 2086 10080; do
    safe_stop_disable_service "ws-proxy@$port"
  done
  safe_stop_disable_service nexora-tunnel-ssh-limit.timer
  safe_stop_disable_service fail2ban
  safe_stop_disable_service stunnel4
  safe_stop_disable_service nexora-tunnel-sslh
  for path in \
    /etc/ssh/sshd_config.d/90-nexora-tunnel.conf \
    /etc/stunnel/nexora-tunnel.conf \
    /etc/default/stunnel4 \
    /etc/sslh/nexora-tunnel.cfg \
    /usr/local/sbin/nexora-tunnel-sslh \
    /etc/systemd/system/nexora-tunnel-sslh.service \
    /etc/systemd/system/ws-proxy@.service \
    /etc/socksproxy/proxy.js \
    /etc/fail2ban/jail.d/nexora-tunnel-sshd.local \
    /usr/local/sbin/nexora-tunnel-ssh-limit \
    /etc/systemd/system/nexora-tunnel-ssh-limit.service \
    /etc/systemd/system/nexora-tunnel-ssh-limit.timer; do
    backup_path "$path"
    run_cmd rm -f "$path"
  done
  systemd_reload
  ssh_prepare_runtime
  safe_restart_service ssh "sshd -t"
  for port in 299 4443 25 2082 2086 10080; do
    firewall_close_port tcp "$port"
  done
}

ssh_validate() {
  ssh_prepare_runtime
  command_exists sshd && sshd -t
  [[ ! -f /etc/stunnel/nexora-tunnel.conf ]] || test -s /etc/xray/xray.key
  [[ -s /etc/sslh/nexora-tunnel.cfg && -x /usr/local/sbin/nexora-tunnel-sslh ]]
  runuser -u sslh -- test -r /etc/sslh/nexora-tunnel.cfg
  systemctl is-active --quiet nexora-tunnel-sslh
  [[ ! -f /etc/fail2ban/jail.d/nexora-tunnel-sshd.local ]] || fail2ban-client -t >/dev/null
}

ssh_doctor() {
  local failed=0 port
  printf 'ssh=%s sslh=%s stunnel=%s fail2ban=%s limiter=%s ports=' \
    "$(systemctl is-active ssh 2>/dev/null || true)" \
    "$(systemctl is-active nexora-tunnel-sslh 2>/dev/null || true)" \
    "$(systemctl is-active stunnel4 2>/dev/null || true)" \
    "$(systemctl is-active fail2ban 2>/dev/null || true)" \
    "$(systemctl is-active nexora-tunnel-ssh-limit.timer 2>/dev/null || true)"
  systemctl is-active --quiet ssh || failed=1
  systemctl is-active --quiet nexora-tunnel-sslh || failed=1
  systemctl is-active --quiet stunnel4 || failed=1
  ssh_prepare_runtime
  sshd -t >/dev/null 2>&1 || failed=1
  for port in 22 299 4443 666 25 2082 2086 10080; do
    if port_is_listening tcp "$port"; then
      printf '%s:open ' "$port"
    else
      printf '%s:closed ' "$port"
      failed=1
    fi
  done
  printf '\n'
  return "$failed"
}
