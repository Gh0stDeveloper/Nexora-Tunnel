# Nginx & Squid
if [[ -s /etc/nginx/nginx.conf ]]; then cp -a /etc/nginx/nginx.conf "/etc/nginx/nginx.conf.bak.$(date +%Y%m%d%H%M%S)" 2>/dev/null || true; fi
rm -rf /home/vps/public_html /etc/nginx/sites-* /etc/nginx/nginx.conf; mkdir -p /home/vps/public_html
# Suscripciones y descargas .ovpn (menú): directorios sin listado (711).
install -d -m 711 /home/vps/public_html/sub /home/vps/public_html/dl
: > /home/vps/public_html/sub/index.html; : > /home/vps/public_html/dl/index.html
cat <<'myNginxC' > /etc/nginx/nginx.conf
user www-data; worker_processes auto; pid /var/run/nginx.pid;
events { multi_accept on; worker_connections 8192; }
http { gzip on; gzip_vary on; gzip_comp_level 5; gzip_types text/plain application/x-javascript text/xml text/css; autoindex on; sendfile on; tcp_nopush on; tcp_nodelay on; keepalive_timeout 65; types_hash_max_size 2048; server_tokens off; include /etc/nginx/mime.types; default_type application/octet-stream; access_log /var/log/nginx/access.log; error_log /var/log/nginx/error.log; client_max_body_size 32M; client_header_buffer_size 8m; large_client_header_buffers 8 8m; fastcgi_buffer_size 8m; fastcgi_buffers 8 8m; fastcgi_read_timeout 600; include /etc/nginx/conf.d/*.conf; }
myNginxC
cat <<'myvpsC' > /etc/nginx/conf.d/vps.conf
server { listen Nginx_Port; server_name 127.0.0.1 localhost; root /home/vps/public_html; location / { try_files $uri $uri/ /index.php?$args; } location = /sub { if ($arg_t !~ "^[0-9a-f]{32}$") { return 404; } default_type text/plain; add_header Cache-Control "no-store"; try_files /sub/$arg_t =404; } location = /dl { if ($arg_t !~ "^[0-9a-f]{32}$") { return 404; } default_type application/x-openvpn-profile; add_header Cache-Control "no-store"; add_header Content-Disposition "attachment; filename=nexora-tunnel.ovpn"; try_files /dl/$arg_t.ovpn =404; } location ^~ /sub/ { return 404; } location ^~ /dl/ { return 404; } }
myvpsC
sed -i "s|Nginx_Port|$Nginx_Port|g" /etc/nginx/conf.d/vps.conf
systemctl restart "$NGINX_SERVICE" || { echo "ERROR: no se pudo reiniciar Nginx." >&2; exit 1; }

if [[ -s /etc/squid/squid.conf ]]; then cp -a /etc/squid/squid.conf "/etc/squid/squid.conf.bak.$(date +%Y%m%d%H%M%S)" 2>/dev/null || true; fi
rm -rf /etc/squid/squid.con*
cat <<'mySquid' > /etc/squid/squid.conf
acl server dst IP-ADDRESS/32 localhost
acl ports_ port 14 22 53 21 8081 25 8000 3128 443 80 8080 8880 2082 2086 36712
http_port Squid_Port1
http_port Squid_Port2
http_access allow server
http_access deny all
# Squid: no open access - only serves requests to this server
# itself (localhost / its own IP). An allow-all here would turn it into an
# open proxy for the whole internet.
visible_hostname IP-ADDRESS
mySquid
sed -i "s|IP-ADDRESS|$IPADDR|g" /etc/squid/squid.conf; sed -i "s|Squid_Port1|$Squid_Port1|g" /etc/squid/squid.conf; sed -i "s|Squid_Port2|$Squid_Port2|g" /etc/squid/squid.conf
systemctl restart "$SQUID_SERVICE" || { echo "ERROR: no se pudo reiniciar Squid." >&2; exit 1; }

# Health Checks
mkdir -p /etc/nexora-tunnel/deekayvpn/health
cat <<'ServiceChecker' > /etc/nexora-tunnel/deekayvpn/service_checker.sh
#!/bin/bash
# Telegram credentials come from /etc/nexora-tunnel/secrets.env (mode 600);
# the token is never embedded in this script.
if [[ -r /etc/nexora-tunnel/secrets.env ]]; then
  # shellcheck disable=SC1091
  source /etc/nexora-tunnel/secrets.env
fi
MYID="${NEXORA_TUNNEL_TELEGRAM_CHAT_ID:-}"; KEY="${NEXORA_TUNNEL_TELEGRAM_BOT_TOKEN:-}"
URL="https://api.telegram.org/bot${KEY}/sendMessage"
send_telegram_message() { [[ -n "$KEY" && -n "$MYID" ]] || return 0; curl -s --max-time 10 --retry 5 --retry-delay 2 --retry-max-time 10 -d "chat_id=${MYID}&text=$1&disable_web_page_preview=true&parse_mode=markdown" "${URL}" >/dev/null 2>&1; }
server_ip="IPADDRESS"; datenow=$(date +"%Y-%m-%d %T"); IPCOUNTRY=$(curl -s "https://freeipapi.com/api/json/${server_ip}" | jq -r '.countryName')
STATE_DIR="/etc/nexora-tunnel/deekayvpn/health"
check_port() { ss -lnt | awk '{print $4}' | grep -q ":$1$"; }
mark_fail() { local f="$STATE_DIR/$1.fail"; local n=0; [ -f "$f" ] && n=$(cat "$f"); n=$((n+1)); echo "$n" > "$f"; echo "$n"; }
clear_fail() { rm -f "$STATE_DIR/$1.fail"; }
restart_after_3_fails() {
    local fails=$(mark_fail "$1")
    if [ "$fails" -ge 3 ]; then
        systemctl restart "$2" >/dev/null 2>&1
        send_telegram_message "Service *$2* was offline or missing port(s) *$3* on server *${IPCOUNTRY}* ($server_ip). It has been auto-restarted at *${datenow}*."
        clear_fail "$1"
    fi
}
if check_port SSHPORT1 && check_port SSHPORT2 && systemctl is-active --quiet ssh; then clear_fail ssh; else restart_after_3_fails ssh ssh "SSHPORT1,SSHPORT2"; fi
if check_port STUNNELPORT && systemctl is-active --quiet stunnel4; then clear_fail stunnel4; else restart_after_3_fails stunnel4 stunnel4 "STUNNELPORT"; fi
if check_port SSLHPORT && systemctl is-active --quiet sslh; then clear_fail sslh; else restart_after_3_fails sslh sslh "SSLHPORT"; fi
if check_port SQUIDPORT1 && check_port SQUIDPORT2 && systemctl is-active --quiet squid; then clear_fail squid; else restart_after_3_fails squid squid "SQUIDPORT1,SQUIDPORT2"; fi
if check_port NGINXPORT && systemctl is-active --quiet nginx; then clear_fail nginx; else restart_after_3_fails nginx nginx "NGINXPORT"; fi
for port in 10080 25 2082 2086; do if check_port $port && systemctl is-active --quiet ws-proxy@$port; then clear_fail ws-proxy-$port; else restart_after_3_fails ws-proxy-$port ws-proxy@$port "$port"; fi; done
if check_port 443 && systemctl is-active --quiet xray; then clear_fail xray; else restart_after_3_fails xray xray "443, 80"; fi
if systemctl is-active --quiet hysteria-server; then clear_fail hysteria-server; else restart_after_3_fails hysteria-server hysteria-server "UDP"; fi
ServiceChecker

chmod 700 /etc/nexora-tunnel/deekayvpn/service_checker.sh
sed -i "s|IPADDRESS|$IPADDR|g" /etc/nexora-tunnel/deekayvpn/service_checker.sh
sed -i "s|STUNNELPORT|$Stunnel_Port_Num|g" /etc/nexora-tunnel/deekayvpn/service_checker.sh
sed -i "s|SSLHPORT|$MainPort|g" /etc/nexora-tunnel/deekayvpn/service_checker.sh
sed -i "s|SQUIDPORT1|$Squid_Port1|g" /etc/nexora-tunnel/deekayvpn/service_checker.sh
sed -i "s|SQUIDPORT2|$Squid_Port2|g" /etc/nexora-tunnel/deekayvpn/service_checker.sh
sed -i "s|NGINXPORT|$Nginx_Port|g" /etc/nexora-tunnel/deekayvpn/service_checker.sh
sed -i "s|SSHPORT1|$SSH_Port1|g" /etc/nexora-tunnel/deekayvpn/service_checker.sh
sed -i "s|SSHPORT2|$SSH_Port2|g" /etc/nexora-tunnel/deekayvpn/service_checker.sh

echo "*/3 * * * * root /bin/bash /etc/nexora-tunnel/deekayvpn/service_checker.sh >/dev/null 2>&1" > /etc/cron.d/service-checker

mkdir -p /etc/nexora-tunnel/deekayvpn 2>/dev/null
touch /etc/nexora-tunnel/deekayvpn/ssh_limits.txt
cat <<'SSHLimitChecker' > /etc/nexora-tunnel/deekayvpn/ssh_limit_checker.sh
#!/bin/bash
# Enforce per-user SSH session limits (ACC-M5). Canonical store:
# /etc/nexora-tunnel/ssh-limits.tsv (user<TAB>max_sessions; 0 = unlimited).
# Falls back to the legacy /etc/nexora-tunnel/deekayvpn/ssh_limits.txt (user limit) until
# the TSV exists. Excess OLDEST sessions are killed with TERM; the newest
# session survives. Mirrors the modern limiter in modules/ssh.sh.
DB="/etc/nexora-tunnel/ssh-limits.tsv"
[ -s "$DB" ] || DB="/etc/nexora-tunnel/deekayvpn/ssh_limits.txt"
[ -s "$DB" ] || exit 0
exec 9>/run/lock/nexora-tunnel-ssh-limit.lock 2>/dev/null || exit 0
flock -n 9 || exit 0
while IFS=$'\t ' read -r suser slimit _; do
  [ -n "$suser" ] || continue
  case "$suser" in \#*) continue;; esac
  [[ "$slimit" =~ ^[0-9]+$ ]] || continue
  [ "$slimit" -gt 0 ] || continue
  id "$suser" >/dev/null 2>&1 || continue
  mapfile -t sessions < <(
    # Selección por UID (-u): la columna user= de ps trunca los nombres
    # largos. sshd-session es el proceso por conexión desde OpenSSH 9.8.
    ps -o pid=,etimes=,comm= -u "$suser" 2>/dev/null \
      | awk '$3 == "sshd" || $3 == "sshd-session" {print $1 " " $2}' \
      | sort -k2,2nr
  )
  count=${#sessions[@]}
  [ "$count" -le "$slimit" ] && continue
  excess=$((count - slimit))
  for ((i=0; i<excess; i++)); do
    pid="${sessions[$i]%% *}"
    [[ "$pid" =~ ^[0-9]+$ ]] && kill -TERM "$pid" 2>/dev/null || true
  done
done < "$DB"
SSHLimitChecker
chmod 755 /etc/nexora-tunnel/deekayvpn/ssh_limit_checker.sh
echo "* * * * * root /bin/bash /etc/nexora-tunnel/deekayvpn/ssh_limit_checker.sh >/dev/null 2>&1" > /etc/cron.d/ssh-limit-checker
# INF-M4: keep the distro logrotate config (backed up once) instead of
# deleting it, rotate more history, and drop the every-5-minutes forced run;
# the daily config below is enough.
if [[ -f /etc/logrotate.d/rsyslog && ! -f /etc/logrotate.d/rsyslog.nexora-tunnel-orig ]]; then
  cp -p /etc/logrotate.d/rsyslog /etc/logrotate.d/rsyslog.nexora-tunnel-orig
fi
cat <<'logrotate' > /etc/logrotate.d/rsyslog
/var/log/syslog /var/log/kern.log /var/log/auth.log /var/log/xray/access.log /var/log/xray/error.log { rotate 14; daily; missingok; notifempty; compress; delaycompress; sharedscripts; postrotate; /usr/lib/rsyslog/rsyslog-rotate; endscript; }
logrotate
chown root:root /var/log; chmod 755 /var/log; chown syslog:adm /var/log/syslog; chmod 640 /var/log/syslog
rm -f /etc/cron.d/logrotate
echo "0 3 * * * root sync; echo 3 > /proc/sys/vm/drop_caches" > /etc/cron.d/drop-cache

# ==========================================
# AGGRESSIVE SYSTEM & CONNTRACK TUNING
# ==========================================
# Force load nf_conntrack module
modprobe nf_conntrack 2>/dev/null || true; echo "nf_conntrack" > /etc/modules-load.d/freenet.conf
cat <<'SYSCTL' > /etc/sysctl.d/99-freenet-tuning.conf
# File Descriptors
fs.file-max = 1048576

# Network Core
net.core.somaxconn = 65535
net.core.netdev_max_backlog = 16384

# TCP Settings
net.ipv4.ip_local_port_range = 1024 65000
net.ipv4.tcp_max_syn_backlog = 8192
net.ipv4.tcp_fin_timeout = 15
net.ipv4.tcp_tw_reuse = 1
net.ipv4.tcp_keepalive_time = 600
net.ipv4.tcp_keepalive_intvl = 60
net.ipv4.tcp_keepalive_probes = 10

# SOCKS / WARP Local Loopback Optimization
net.ipv4.tcp_window_scaling = 1
net.ipv4.tcp_mtu_probing = 1

# Connection Tracking Limits (Prevents silent drops)
net.netfilter.nf_conntrack_max = 2097152
net.netfilter.nf_conntrack_tcp_timeout_established = 1200
net.netfilter.nf_conntrack_udp_timeout = 60
SYSCTL
sysctl --system || true
mkdir -p /etc/security/limits.d
cat <<'LIMITS' > /etc/security/limits.d/99-freenet.conf
* soft nofile 1048576
* hard nofile 1048576
root soft nofile 1048576
root hard nofile 1048576
LIMITS

