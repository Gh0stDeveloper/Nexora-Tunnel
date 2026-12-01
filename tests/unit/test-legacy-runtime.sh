#!/usr/bin/env bash
set -Eeuo pipefail
umask 077
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
WORK="$(mktemp -d /tmp/hextunnel-legacy-runtime-test.XXXXXX)"
trap 'rm -rf "${WORK:-}"' EXIT

for mode in beta licensed; do
  output="$WORK/install-${mode}.sh"
  bash "$ROOT/scripts/prepare-legacy-runtime.sh" \
    "$ROOT/legacy/install-all.sh" "$output" "$mode" >/dev/null
  bash -n "$output"
  grep -q 'hextunnel-install-locked-component.*slowdns' "$output"
  grep -q 'hextunnel-install-locked-component.*badvpn' "$output"
  grep -q 'hextunnel-install-locked-component.*udp-custom' "$output"
  grep -q 'hextunnel-install-locked-component.*zivpn' "$output"
  grep -q 'hextunnel-install-locked-component.*sing-box' "$output"
  grep -q 'hextunnel-slipstream-compat' "$output"
  grep -q 'PermitRootLogin prohibit-password' "$output"
  grep -q 'X11Forwarding no' "$output"
  grep -q 'LogLevel INFO' "$output"
  grep -q 'systemd-resolved se conserva activo' "$output"
  grep -q 'Se conserva /root/.profile' "$output"
  grep -q '^hextunnel_dns_listen_address()' "$output"
  grep -Fq 'SlowDNS_Listen="$(hextunnel_dns_listen_address):53"' "$output"
  grep -Fq 'setLocal("$(hextunnel_dns_listen_address):53")' "$output"
  grep -Fq 'hextunnel-cloudflare-warp" cleanup' "$output"
  grep -Fq 'hextunnel-cloudflare-warp" install || exit $?' "$output"
  grep -Fq 'Instalando paquetes necesarios (esto tarda unos minutos)' "$output"
  grep -Fq 'if [[ -e /var/log/syslog ]]; then chown syslog:adm /var/log/syslog && chmod 640 /var/log/syslog; fi' "$output"

  if grep -Eq 'apt-get upgrade|chmod 777|ssl=0|raw\.githubusercontent\.com/.*/main/|sh\.rustup\.rs.*\|.*sh|dropbox\.com/.*/badvpn|SlowDNS_Listen=":53"|setLocal\("0\.0\.0\.0:53"\)|pkg\.cloudflareclient\.com/pubkey\.gpg|warp-cli --accept-tos|^chown root:root /var/log; chmod 755 /var/log; chown syslog:adm /var/log/syslog; chmod 640 /var/log/syslog$|>&3' "$output"; then
    echo "runtime $mode conserva un patrón prohibido" >&2
    exit 1
  fi
  # Worker B (mejoras): enmascarado del log de instalación, chequeo de
  # límites Xray y entrada visible de contraseña (nunca silenciosa).
  grep -q 'mask_install_log' "$output"
  grep -q 'hextunnel_mask_stream' "$output"
  grep -q 'xray-limit-check' "$output"
  grep -Fq 'read -rp "  Contraseña: "' "$output"
  if grep -q 'read -rsp' "$output"; then
    echo "runtime $mode conserva lectura silenciosa de contraseña (read -rsp)" >&2
    exit 1
  fi
done

grep -q 'HEXTUNNEL_BETA_MODE' "$WORK/install-beta.sh"
grep -q 'HEXTUNNEL_LICENSE_PREVALIDATED' "$WORK/install-licensed.sh"

# Puerta de SO (fail-open): el saneador debe emitir el `elif` con
# `$SUPPORT_LEVEL`. Sin el `$`, la condición compara el literal
# `SUPPORT_LEVEL` y un SO no soportado no aborta la instalación.
# Fixture mínimo con todas las líneas que el saneador exige (sus
# contadores END salen 42 si falta alguna).
os_gate_fixture="$WORK/os-gate-fixture.sh"
cat > "$os_gate_fixture" <<'EOF_FIXTURE'
#!/usr/bin/env bash
validar_key_hextunnel
echo "  -> Actualizando el sistema (apt upgrade)..."
apt-get update -y && apt-get upgrade -y --with-new-pkgs
systemctl stop systemd-resolved 2>/dev/null
systemctl disable systemd-resolved 2>/dev/null
rm -f /etc/resolv.conf
printf 'nameserver %s\n' "1.1.1.1" > /etc/resolv.conf
wget -q https://github.com/webmin/webmin/releases/download/2.111/webmin_2.111_all.deb
systemctl restart webmin || true
cat > /root/.profile <<'EOF_PROFILE'
EOF_PROFILE
# BadVPN Binary (Provides 127.0.0.1:7300 upstream for UDP Custom)
chmod +x /usr/bin/badvpn-udpgw
install_slipstream() {
change_status() {
  : # fixture body
}
curl -fsSL https://example.invalid/SLDNS/main/slowdns/sldns-server
curl -fsSL https://example.invalid/sing-box_1.12.22_linux_amd64.deb
curl -fsSL https://example.invalid/UDP-Custom/main/bin/udp-custom-linux-amd64
curl -fsSL https://example.invalid/UDP-Custom/main/config/config.json
curl -fsSL https://example.invalid/udp-zivpn/releases/download/udp-zivpn_1.4.9/udp-zivpn-linux-amd64
SlowDNS_Listen=":53"
cat > /tmp/dnsdist.conf <<'EOF_DNSDIST'
setLocal("0.0.0.0:53")
EOF_DNSDIST
# === HYSTERIA v1 + CLOUDFLARE WARP ===
sleep 2
echo "  -> Instalando paquetes necesarios (esto tarda unos minutos)..." >&3
chown root:root /var/log; chmod 755 /var/log; chown syslog:adm /var/log/syslog; chmod 640 /var/log/syslog
if [ "$SUPPORT_LEVEL" = "unsupported" ]; then
  echo "SO no soportado (fixture)"
fi
EOF_FIXTURE
for mode in beta licensed; do
  output="$WORK/install-os-gate-${mode}.sh"
  bash "$ROOT/scripts/prepare-legacy-runtime.sh" \
    "$os_gate_fixture" "$output" "$mode" >/dev/null
  bash -n "$output"
  grep -Fq 'elif [ "$SUPPORT_LEVEL" = "unsupported" ]' "$output"
  if grep -Fq 'elif [ "SUPPORT_LEVEL" = "unsupported" ]' "$output"; then
    echo "runtime $mode emite el elif de la puerta de SO sin \$SUPPORT_LEVEL (fail-open)" >&2
    exit 1
  fi
done
printf 'legacy runtime sanitization, DNS binding, WARP recovery and syslog guard: ok\n'
