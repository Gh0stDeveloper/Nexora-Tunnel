# SLOWDNS
# INF-H3: never wipe /etc/slowdns on re-install; the keypair is the clients'
# identity. Only generate a keypair when one is missing.
install -d -m 700 /etc/slowdns
wget -q -O /etc/slowdns/sldns-server "https://raw.githubusercontent.com/fisabiliyusri/SLDNS/main/slowdns/sldns-server"
chmod 755 /etc/slowdns/sldns-server
# El SHA fijado corresponde al sldns-server amd64; en ARM64 el binario se
# compila desde el commit fijado de dnstt y no tiene ese SHA.
if [[ "$(uname -m)" != x86_64 ]]; then
  [[ -x /etc/slowdns/sldns-server ]] || { echo "ERROR: falta el servidor SlowDNS para $(uname -m)." >&2; exit 1; }
elif [[ -n "${NEXORA_TUNNEL_SLOWDNS_SHA256:-}" ]]; then
  printf "%s  %s\n" "$NEXORA_TUNNEL_SLOWDNS_SHA256" /etc/slowdns/sldns-server | sha256sum -c - || exit 1
else
  echo "ADVERTENCIA: SlowDNS heredado se descargó sin checksum configurado."
fi
if [[ ! -s /etc/slowdns/server.key || ! -s /etc/slowdns/server.pub ]]; then
  if /etc/slowdns/sldns-server -gen-key -privkey-file /etc/slowdns/server.key /etc/slowdns/server.pub >/dev/null 2>&1; then
    :
  elif /etc/slowdns/sldns-server --gen-key --privkey-file /etc/slowdns/server.key --pubkey-file /etc/slowdns/server.pub >/dev/null 2>&1; then
    :
  else
    echo "ERROR: SlowDNS no pudo generar un par de claves único." >&2
    exit 1
  fi
fi
chmod 600 /etc/slowdns/server.key
chmod 644 /etc/slowdns/server.pub
iptables -C INPUT -p udp --dport 53 -j ACCEPT 2>/dev/null || iptables -I INPUT -p udp --dport 53 -j ACCEPT

if [ "$InstallSlipstream" = "y" ]; then
  SlowDNS_Listen="127.0.0.1:$SlowDNS_Internal_Port"
else
  SlowDNS_Listen=":53"
fi
cat > /etc/systemd/system/server-sldns.service << END
[Unit]
Description=Server SlowDNS
After=network.target ssh.service
Wants=ssh.service
[Service]
ExecStart=/etc/slowdns/sldns-server -udp $SlowDNS_Listen -privkey-file /etc/slowdns/server.key $Nameserver 127.0.0.1:$SSH_Port2
Restart=on-failure
[Install]
WantedBy=multi-user.target
END
# dnsmasq (si vino como dependencia) también quiere el puerto 53 y
# queda failed contra SlowDNS/dnsdist: el 53 es del panel.
if systemctl list-unit-files dnsmasq.service >/dev/null 2>&1; then
  systemctl disable --now dnsmasq.service 2>/dev/null || true
fi
systemctl daemon-reload
systemctl enable server-sldns || { echo "ERROR: no se pudo habilitar SlowDNS." >&2; exit 1; }
systemctl restart server-sldns || { echo "ERROR: no se pudo reiniciar SlowDNS." >&2; exit 1; }
