
# === SLIPSTREAM (segundo túnel DNS) + DANTE SOCKS + DNSDIST (multiplexor en :53) — OPCIONAL ===
if [ "$InstallSlipstream" = "y" ]; then

# Dante SOCKS: backend genérico al que Slipstream reenvía el tráfico ya desencriptado
command -v danted >/dev/null 2>&1 || apt-get install -y dante-server
EXT_IP="$(ip -4 addr show scope global 2>/dev/null | awk '/inet/{print $2}' | cut -d/ -f1 | head -1)"
[ -z "$EXT_IP" ] && EXT_IP="$(curl -s --max-time 5 https://ifconfig.me 2>/dev/null)"
cat > /etc/danted.conf <<DANTE_EOF
logoutput: syslog

internal: 127.0.0.1 port = ${SlipstreamSocksPort}
external: ${EXT_IP}

socksmethod: none
clientmethod: none

client pass {
    from: 127.0.0.1/32 to: 0.0.0.0/0
    log: connect disconnect error
}

socks pass {
    from: 127.0.0.1/32 to: 0.0.0.0/0
    protocol: tcp udp
    log: connect disconnect error
}
DANTE_EOF
systemctl restart danted || { echo "ERROR: no se pudo reiniciar Dante." >&2; exit 1; }
systemctl enable danted >/dev/null 2>&1 || { echo "ERROR: no se pudo habilitar Dante." >&2; exit 1; }

# Rust (necesario para compilar slipstream-server). No se instala Rust
# automáticamente: el instalador Rust heredado ejecutaba código remoto
# mutable. Instala Rust con el módulo mantenido o con rustup oficial y
# vuelve a ejecutar este instalador.
if ! command -v cargo &>/dev/null; then
  echo "ERROR: cargo no está instalado. Instala Rust (rustup oficial o el módulo mantenido) y vuelve a intentarlo." >&2
  exit 1
fi
source "$HOME/.cargo/env" 2>/dev/null || true

# Clonar y compilar slipstream-server (commit fijado)
if [ -d "$SlipstreamInstallDir/.git" ]; then
  cd "$SlipstreamInstallDir" || exit 1
else
  rm -rf "$SlipstreamInstallDir"
  git clone --quiet https://github.com/Mygod/slipstream-rust.git "$SlipstreamInstallDir" || { echo "ERROR: no se pudo clonar slipstream-rust." >&2; exit 1; }
  cd "$SlipstreamInstallDir" || exit 1
fi
git fetch --quiet origin || { echo "ERROR: no se pudo actualizar slipstream-rust." >&2; exit 1; }
git checkout --quiet "$SlipstreamPinnedCommit" || { echo "ERROR: no se pudo fijar slipstream-rust en $SlipstreamPinnedCommit." >&2; exit 1; }
if [[ "$(git rev-parse HEAD)" != "$SlipstreamPinnedCommit" ]]; then
  echo "ERROR: slipstream-rust no quedó en el commit fijado $SlipstreamPinnedCommit." >&2
  exit 1
fi
git submodule update --init --recursive --quiet || { echo "ERROR: no se pudieron actualizar los submódulos de slipstream-rust." >&2; exit 1; }
cargo build --release -p slipstream-server --quiet 2>&1 || { echo "ERROR: falló la compilación de slipstream-server." >&2; exit 1; }
cd /root

# Servicio systemd de Slipstream, reenviando a Dante SOCKS en vez de SSH directo
cat > /etc/systemd/system/slipstream.service <<SLIPSTREAM_EOF
[Unit]
Description=Slipstream DNS Tunnel Server
After=network.target danted.service
Wants=danted.service

[Service]
Type=simple
ExecStart=${SlipstreamInstallDir}/target/release/slipstream-server \\
    --dns-listen-port ${Slipstream_Internal_Port} \\
    --target-address 127.0.0.1:${SlipstreamSocksPort} \\
    --domain ${SlipstreamDomain} \\
    --cert ${SlipstreamInstallDir}/cert.pem \\
    --key ${SlipstreamInstallDir}/key.pem \\
    --reset-seed ${SlipstreamInstallDir}/reset-seed
WorkingDirectory=${SlipstreamInstallDir}
Restart=always
RestartSec=5
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
SLIPSTREAM_EOF
systemctl daemon-reload
systemctl enable slipstream >/dev/null 2>&1 || { echo "ERROR: no se pudo habilitar SlipStream." >&2; exit 1; }
systemctl restart slipstream || { echo "ERROR: no se pudo reiniciar SlipStream." >&2; exit 1; }

# dnsdist: multiplexor público en :53, reenvía por dominio hacia SlowDNS y Slipstream
command -v dnsdist >/dev/null 2>&1 || apt-get install -y dnsdist
mkdir -p "$(dirname "$DnsdistConf")"
cat > "$DnsdistConf" <<DNSDIST_EOF
setLocal("0.0.0.0:53")

newServer({address="127.0.0.1:${SlowDNS_Internal_Port}", name="slowdns"})
newServer({address="127.0.0.1:${Slipstream_Internal_Port}", name="slipstream"})

addAction(SuffixMatchNodeRule("${Nameserver}."), PoolAction("slowdns_pool"))
setPoolServers("slowdns_pool", {getServer(0)})

addAction(SuffixMatchNodeRule("${SlipstreamDomain}."), PoolAction("slipstream_pool"))
setPoolServers("slipstream_pool", {getServer(1)})

addAction(AllRule(), DropAction())
DNSDIST_EOF
systemctl daemon-reload
systemctl enable dnsdist >/dev/null 2>&1 || { echo "ERROR: no se pudo habilitar dnsdist." >&2; exit 1; }
systemctl restart dnsdist || { echo "ERROR: no se pudo reiniciar dnsdist." >&2; exit 1; }

fi
# === FIN BLOQUE SLIPSTREAM OPCIONAL ===


