
function ip_address(){
  local IP="$( ip addr | egrep -o '[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}' | egrep -v "^192\.168|^172\.1[6-9]\.|^172\.2[0-9]\.|^172\.3[0-2]\.|^10\.|^127\.|^255\.|^0\." | head -n 1 )"
  [ -z "${IP}" ] && IP="$( wget -qO- -t1 -T2 https://ipv4.icanhazip.com )"
  [ -z "${IP}" ] && IP="$( wget -qO- -t1 -T2 https://ipinfo.io/ip )"
  [ ! -z "${IP}" ] && echo "${IP}" || echo
} 
IPADDR="$(ip_address)"

red='\e[1;31m'; green='\e[0;32m'; NC='\e[0m'

echo "  -> Actualizando el sistema (apt upgrade)..."
apt-get update -y && apt-get upgrade -y --with-new-pkgs

systemctl stop systemd-resolved 2>/dev/null
systemctl disable systemd-resolved 2>/dev/null

SSH_SERVICE="ssh"; STUNNEL_SERVICE="stunnel4"; SQUID_SERVICE="squid"; SSLH_SERVICE="sslh"; NGINX_SERVICE="nginx"; SFTP_SUBSYSTEM="internal-sftp"

mkdir -p /etc/stunnel /etc/nginx/conf.d /etc/nexora-tunnel/deekayvpn /var/run/sslh /etc/xray
echo "$DOMAIN" > /etc/nexora-tunnel/deekayvpn/domain.txt
echo "$SlipstreamDomain" > /etc/nexora-tunnel/deekayvpn/slipstream_domain.txt
# INF-M15: persist the SlowDNS nameserver so the beta finalizer can find it
# even if the systemd unit is later replaced.
echo "$Nameserver" > /etc/nexora-tunnel/deekayvpn/slowdns_ns.txt
chmod 600 /etc/nexora-tunnel/deekayvpn/slowdns_ns.txt
ssh-keygen -A >/dev/null 2>&1 || true

command -v ss >/dev/null 2>&1 || apt-get install -y iproute2
command -v netfilter-persistent >/dev/null 2>&1 || apt-get install -y netfilter-persistent iptables-persistent
command -v jq >/dev/null 2>&1 || apt-get install -y jq
command -v curl >/dev/null 2>&1 || apt-get install -y curl

if ! systemctl list-unit-files | grep -q "^${STUNNEL_SERVICE}\.service"; then
  if systemctl list-unit-files | grep -q "^stunnel\.service"; then STUNNEL_SERVICE="stunnel"; fi
fi
if ! systemctl list-unit-files | grep -q "^${SQUID_SERVICE}\.service"; then
  if systemctl list-unit-files | grep -q "^squid3\.service"; then SQUID_SERVICE="squid3"; fi
fi

apt-get update -y

PACKAGE_LIST=(
  neofetch qrencode sslh dnsutils stunnel4 squid nano sudo wget unzip tar zip gzip
  iptables iptables-persistent netfilter-persistent bc cron dos2unix whois screen ruby
  apt-transport-https software-properties-common gnupg2 ca-certificates curl net-tools
  nginx haproxy certbot jq figlet git gcc make build-essential perl expect libdbi-perl vnstat socat
  libnet-ssleay-perl libauthen-pam-perl libio-pty-perl apt-show-versions openssh-server rsyslog lsof procps
  cmake pkg-config libssl-dev dante-server dnsdist
)

AVAILABLE_PACKAGES=()
UNAVAILABLE_PACKAGES=()
for pkg in "${PACKAGE_LIST[@]}"; do
  if apt-cache show "$pkg" >/dev/null 2>&1; then
    AVAILABLE_PACKAGES+=("$pkg")
  else
    UNAVAILABLE_PACKAGES+=("$pkg")
  fi
done

if [[ ${#UNAVAILABLE_PACKAGES[@]} -gt 0 ]]; then
  echo "⚠️  Paquetes no disponibles en este repo (no se instalaran): ${UNAVAILABLE_PACKAGES[*]}"
fi

SSH_CLIENT_IP="$(echo "${SSH_CONNECTION:-}" | awk '{print $1}')"
# INF-M3: record the pre-install IPv6 state so uninstall can restore it.
mkdir -p /etc/nexora-tunnel/deekayvpn
{
  printf 'all=%s\n' "$(cat /proc/sys/net/ipv6/conf/all/disable_ipv6 2>/dev/null || echo 0)"
  printf 'default=%s\n' "$(cat /proc/sys/net/ipv6/conf/default/disable_ipv6 2>/dev/null || echo 0)"
} > /etc/nexora-tunnel/deekayvpn/ipv6-state.env
chmod 600 /etc/nexora-tunnel/deekayvpn/ipv6-state.env
if [[ "$SSH_CLIENT_IP" == *:* ]]; then
    echo "Tu sesion SSH actual usa IPv6 ($SSH_CLIENT_IP) - se omite deshabilitar IPv6 para no cortar la conexion."
else
    echo 1 > /proc/sys/net/ipv6/conf/all/disable_ipv6
    sysctl -w net.ipv6.conf.all.disable_ipv6=1 && sysctl -w net.ipv6.conf.default.disable_ipv6=1
fi
rm -f /etc/resolv.conf
printf 'nameserver %s\nnameserver %s\n' "$Dns_1" "$Dns_2" > /etc/resolv.conf
ln -fs /usr/share/zoneinfo/$MyVPS_Time /etc/localtime

cat > /root/.profile <<'EOF_PROFILE'
clear
echo "Nexora Tunnel — Desarrollado @Gh0stDeveloper"
echo "Escribe 'menu' Para Ver Los Comandos"
EOF_PROFILE

echo iptables-persistent iptables-persistent/autosave_v4 boolean true | debconf-set-selections
echo iptables-persistent iptables-persistent/autosave_v6 boolean true | debconf-set-selections

echo "  -> Instalando paquetes necesarios (esto tarda unos minutos)..." >&3
DEBIAN_FRONTEND=noninteractive apt-get install -y "${AVAILABLE_PACKAGES[@]}"

# INF-H2: default-deny firewall. Accepts are added before the DROP policy so
# the current SSH session is never cut, and only if every accept succeeds.
# Ports come from this installer's own variables; the rules are added
# idempotently (iptables -C first) so re-runs do not duplicate them.
_nexora_tunnel_fw_ok=1
_nexora_tunnel_fw_add() { iptables -C "$@" 2>/dev/null || iptables -A "$@" || _nexora_tunnel_fw_ok=0; }
# 80/8080/8880: Xray NTLS (vless-plain-public) — sin ellos las cuentas
# VMess/VLESS sin TLS agotan el tiempo tras el DROP por defecto.
_nexora_tunnel_fw_tcp_ports=("$SSH_Port1" "$SSH_Port2" 443 "$Stunnel_Port_Num" "$Squid_Port1" "$Squid_Port2" "${WsPorts[@]}" "$MainPort" "$HYST2_PORT" "$Nginx_Port" 53 80 8080 8880 8443 2053 8388 8389 1194 8447 8444 8445 8446 9999)
_nexora_tunnel_fw_udp_ports=(36712 "$HYST2_PORT" "$UDP_CUSTOM_PORT" "$ZIVPN_PORT" "$TUIC_PORT" 53 8388 8389 51820 1194 500 4500 9999)
_nexora_tunnel_fw_add INPUT -i lo -j ACCEPT
_nexora_tunnel_fw_add INPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
for _fw_port in "${_nexora_tunnel_fw_tcp_ports[@]}"; do
  _nexora_tunnel_fw_add INPUT -p tcp --dport "$_fw_port" -j ACCEPT
done
for _fw_port in "${_nexora_tunnel_fw_udp_ports[@]}"; do
  _nexora_tunnel_fw_add INPUT -p udp --dport "$_fw_port" -j ACCEPT
done
unset _fw_port
if [[ "$_nexora_tunnel_fw_ok" == 1 ]]; then
  iptables -P INPUT DROP || true
  netfilter-persistent save >/dev/null 2>&1 || iptables-save > /etc/iptables/rules.v4 2>/dev/null || true
  echo "Firewall con política por defecto DENY aplicado y persistido."
else
  echo "ADVERTENCIA: no se pudieron aplicar todas las reglas de firewall; se conserva la política anterior." >&2
fi
unset _nexora_tunnel_fw_ok _nexora_tunnel_fw_tcp_ports _nexora_tunnel_fw_udp_ports
unset -f _nexora_tunnel_fw_add

systemctl enable "$SSH_SERVICE" || { echo "ERROR: no se pudo habilitar SSH." >&2; exit 1; }
systemctl enable rsyslog || echo "ADVERTENCIA: no se pudo habilitar rsyslog." >&2
systemctl restart rsyslog || echo "ADVERTENCIA: no se pudo reiniciar rsyslog." >&2
# INF-H2: do not purge ufw/firewalld; removing the firewall package does not
# disable it and can destroy the operator's rules. Only apache2 (which
# conflicts with nginx) is removed.
apt -y --purge remove apache2
systemctl stop nginx

wget -q https://github.com/webmin/webmin/releases/download/2.111/webmin_2.111_all.deb
dpkg --install webmin_2.111_all.deb || apt-get install -f -y
rm -rf webmin_2.111_all.deb
# INF-H9: the ssl=0 downgrade was removed; Webmin keeps TLS enabled.
systemctl restart webmin || true

cat <<'nexora77' > /etc/nexora-tunnel-banner
<br><font color="#C12267">NEXORA TUNNEL | VPN | SERVICE<br></font><br>
<font color="#b3b300"> x No DDOS<br></font>
<font color="#00cc00"> x No Torrent<br></font>
<font color="#ff1aff"> x No Spamming<br></font>
<font color="blue"> x No Phishing<br></font>
<font color="#A810FF"> x No Hacking<br></font><br>
<font color="red">• BROUGHT TO YOU BY <br></font><font color="#00cccc">https://t.me/RequestLab_X_Canal !<br></font>
nexora77


# OpenSSH
if [[ -s /etc/ssh/sshd_config ]]; then cp -a /etc/ssh/sshd_config "/etc/ssh/sshd_config.bak.$(date +%Y%m%d%H%M%S)" 2>/dev/null || true; fi
rm -f /etc/ssh/sshd_config
cat <<'MySSHConfig' > /etc/ssh/sshd_config
Port myPORT1
Port myPORT2
AddressFamily inet
ListenAddress 0.0.0.0
HostKey /etc/ssh/ssh_host_rsa_key
HostKey /etc/ssh/ssh_host_ecdsa_key
HostKey /etc/ssh/ssh_host_ed25519_key
PermitRootLogin yes
MaxSessions 10
MaxStartups 10:30:60
LoginGraceTime 30
PubkeyAuthentication yes
PasswordAuthentication yes
PermitEmptyPasswords no
UsePAM yes
X11Forwarding yes
PrintMotd no
ClientAliveInterval 120
ClientAliveCountMax 3
UseDNS no
Banner /etc/nexora-tunnel-banner
LogLevel QUIET
AcceptEnv LANG LC_*
Subsystem sftp SFTP_SUBSYSTEM
MySSHConfig

sed -i "s|myPORT1|$SSH_Port1|g" /etc/ssh/sshd_config
sed -i "s|myPORT2|$SSH_Port2|g" /etc/ssh/sshd_config
sed -i "s|SFTP_SUBSYSTEM|$SFTP_SUBSYSTEM|g" /etc/ssh/sshd_config
# INF-M8: the distro PAM stack is left alone (no cracklib/pwquality or
# use_authtok removal). Ensure the nologin shells exist, idempotently.
grep -qx '/bin/false' /etc/shells || echo '/bin/false' >> /etc/shells
grep -qx '/usr/sbin/nologin' /etc/shells || echo '/usr/sbin/nologin' >> /etc/shells
systemctl restart "$SSH_SERVICE" || { echo "ERROR: no se pudo reiniciar SSH." >&2; exit 1; }

# SSLH
cd /etc/default/
cat << sslh > /etc/default/sslh
RUN=yes
DAEMON=/usr/sbin/sslh
DAEMON_OPTS="--user sslh --listen 127.0.0.1:$MainPort --ssh 127.0.0.1:$SSH_Port1 --http 127.0.0.1:$WsPort --pidfile /var/run/sslh/sslh.pid"
sslh
mkdir -p /var/run/sslh; install -d -m 755 /var/run/sslh; install -o sslh -g sslh -m 640 /dev/null /var/run/sslh/sslh.pid
systemctl daemon-reload
systemctl enable "$SSLH_SERVICE" || { echo "ERROR: no se pudo habilitar SSLH." >&2; exit 1; }
systemctl restart "$SSLH_SERVICE" || { echo "ERROR: no se pudo reiniciar SSLH." >&2; exit 1; }
cd

StunnelDir=$(ls /etc/default | grep stunnel | head -n1)
cat <<'MyStunnelD' > /etc/default/$StunnelDir
ENABLED=1
FILES="/etc/stunnel/*.conf"
OPTIONS=""
BANNER="/etc/nexora-tunnel-banner"
PPP_RESTART=0
RLIMITS=""
MyStunnelD

cat <<'MyStunnelC' > /etc/stunnel/stunnel.conf
pid = /var/run/stunnel.pid
cert = /etc/stunnel/stunnel.pem
client = no
syslog = no
debug = 0
output = /dev/null
socket = l:TCP_NODELAY=1
socket = r:TCP_NODELAY=1
TIMEOUTclose = 0
[sslh]
accept = Stunnel_Port
connect = 127.0.0.1:MainPort
MyStunnelC

sed -i "s|Stunnel_Port|$Stunnel_Port|g" /etc/stunnel/stunnel.conf
sed -i "s|MainPort|$MainPort|g" /etc/stunnel/stunnel.conf
systemctl enable "$STUNNEL_SERVICE" || { echo "ERROR: no se pudo habilitar Stunnel." >&2; exit 1; }
systemctl restart "$STUNNEL_SERVICE" || { echo "ERROR: no se pudo reiniciar Stunnel." >&2; exit 1; }

loc=/etc/socksproxy; mkdir -p $loc; apt-get install -y nodejs

# proxy.js y nexora-auth.js: mismos textos que el menú (protect_setup).
# Sin clave HMAC configurada, todo va al sshd principal como siempre.
cat <<'EOF_NEXORA_AUTH' > $loc/nexora-auth.js
'use strict';
// Firma de la app Nexora Tunnel VPN (cabecera X-Nexora-Auth).
const fs = require('fs');
const crypto = require('crypto');
const KEY = '/etc/nexora-tunnel/protect/hmac.key';
const DB = '/etc/nexora-tunnel/protect/accounts.tsv';
let stamp = null;
let tokens = new Set();
function load() {
  let s = '';
  try {
    const a = fs.statSync(KEY), b = fs.statSync(DB);
    s = [a.mtimeMs, a.size, b.mtimeMs, b.size].join(':');
  } catch (e) { stamp = null; tokens = new Set(); return tokens; }
  if (s === stamp) return tokens;
  const t = new Set();
  try {
    const key = fs.readFileSync(KEY, 'utf8').trim();
    if (key.length >= 32) {
      for (const line of fs.readFileSync(DB, 'utf8').split('\n')) {
        const f = line.split('\t');
        if (f.length >= 3 && f[2].trim() !== '') {
          t.add('v1.' + crypto.createHmac('sha256', key).update('nexora-v1:' + f[2].trim()).digest('hex'));
        }
      }
    }
  } catch (e) { /* sin clave legible: nada pasa como protegido */ }
  stamp = s; tokens = t;
  return t;
}
function headerToken(head) {
  const m = /\r?\nx-nexora-auth:[ \t]*([^\r\n]*)/i.exec(head);
  return m ? m[1].trim() : '';
}
function valid(head) {
  const tok = headerToken(head);
  return tok !== '' && load().has(tok);
}
module.exports = { valid, headerToken, load };
EOF_NEXORA_AUTH
cat <<'EOF_WS_PROXY' > $loc/proxy.js
const net = require('net');
const auth = require('./nexora-auth.js');
process.on('uncaughtException', (err) => { console.error('Unhandled Exception:', err); });
const TARGET_HOST = '127.0.0.1'; const TARGET_PORT = __SSH_PORT__; const PROTECTED_PORT = 10022;
const LISTEN_PORT = parseInt(process.argv[2]);
if (!LISTEN_PORT) { process.exit(1); }
const handleConnection = (clientSocket) => {
    clientSocket.once('data', (data) => {
        // Con firma válida de la app se entra al sshd de cuentas protegidas.
        // En ese caso (y solo en ese) lo que venga tras la cabecera en el
        // mismo bloque es SSH y se reenvía: así funciona también el modo SSL
        // (firma justo después del TLS). Sin firma, el primer bloque se
        // descarta entero, como siempre (payloads de inyectores).
        let port = TARGET_PORT; let rest = null;
        try {
            if (auth.valid(data.toString('latin1'))) {
                port = PROTECTED_PORT;
                const end = data.indexOf('\r\n\r\n');
                if (end >= 0 && end + 4 < data.length) rest = data.subarray(end + 4);
            }
        } catch (e) { port = TARGET_PORT; rest = null; }
        const targetSocket = net.connect(port, TARGET_HOST, () => {
            clientSocket.write('HTTP/1.1 101 <font color="yellow">Nexora Tunnel</font>\r\n\r\n');
            if (rest) targetSocket.write(rest);
            clientSocket.pipe(targetSocket); targetSocket.pipe(clientSocket);
        });
        targetSocket.on('error', () => clientSocket.destroy());
        targetSocket.on('close', () => clientSocket.destroy());
    });
    clientSocket.on('error', () => {}); clientSocket.on('close', () => {});
};
const server = net.createServer(handleConnection);
server.listen(LISTEN_PORT, '0.0.0.0', () => { console.log(`WS Proxy active on isolated port ${LISTEN_PORT}`); });
EOF_WS_PROXY
sed -i "s/__SSH_PORT__/$SSH_Port1/" $loc/proxy.js
chmod 644 $loc/proxy.js $loc/nexora-auth.js

cat <<'service' > /etc/systemd/system/ws-proxy@.service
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
SyslogIdentifier=ws-proxy-%i

[Install]
WantedBy=multi-user.target
service

systemctl daemon-reload
for port in "${WsPorts[@]}"; do
  systemctl enable ws-proxy@$port || { echo "ERROR: no se pudo habilitar ws-proxy@$port." >&2; exit 1; }
  systemctl restart ws-proxy@$port || { echo "ERROR: no se pudo reiniciar ws-proxy@$port." >&2; exit 1; }
done

clear

