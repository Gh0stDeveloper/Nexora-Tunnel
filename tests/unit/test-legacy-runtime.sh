#!/usr/bin/env bash
set -Eeuo pipefail
umask 077
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
WORK="$(mktemp -d /tmp/nexora-tunnel-legacy-runtime-test.XXXXXX)"
trap 'rm -rf "${WORK:-}"' EXIT

for mode in beta licensed; do
  output="$WORK/install-${mode}.sh"
  menu_output="$WORK/menu-${mode}.sh"
  bash "$ROOT/scripts/prepare-legacy-runtime.sh" \
    "$ROOT/legacy/install-all.sh" "$output" "$mode" \
    "$ROOT/legacy/menu/menu.sh" "$menu_output" >/dev/null
  bash -n "$output"
  bash -n "$menu_output"
  grep -q 'nexora-tunnel-install-locked-component.*slowdns' "$output"
  grep -q 'nexora-tunnel-install-locked-component.*badvpn' "$output"
  grep -q 'nexora-tunnel-install-locked-component.*udp-custom' "$output"
  grep -q 'nexora-tunnel-install-locked-component.*zivpn' "$output"
  grep -q 'nexora-tunnel-install-locked-component.*sing-box' "$output"
  grep -q 'PermitRootLogin prohibit-password' "$output"
  grep -q 'X11Forwarding no' "$output"
  grep -q 'LogLevel INFO' "$output"
  grep -q 'systemd-resolved se conserva activo' "$output"
  grep -q 'Se conserva /root/.profile' "$output"
  grep -q '^nexora_tunnel_dns_listen_address()' "$output"
  grep -Fq 'SlowDNS_Listen="$(nexora_tunnel_dns_listen_address):53"' "$output"
  grep -Fq 'setLocal("$(nexora_tunnel_dns_listen_address):53")' "$output"
  grep -Fq 'nexora-tunnel-cloudflare-warp" cleanup' "$output"
  grep -Fq 'nexora-tunnel-cloudflare-warp" install || exit $?' "$output"
  grep -Fq 'Instalando paquetes necesarios (esto tarda unos minutos)' "$output"
  grep -Fq 'if [[ -e /var/log/syslog ]]; then chown syslog:adm /var/log/syslog && chmod 640 /var/log/syslog; fi' "$output"

  if grep -Eq 'apt-get upgrade|chmod 777|ssl=0|raw\.githubusercontent\.com/.*/main/|sh\.rustup\.rs.*\|.*sh|dropbox\.com/.*/badvpn|SlowDNS_Listen=":53"|setLocal\("0\.0\.0\.0:53"\)|pkg\.cloudflareclient\.com/pubkey\.gpg|warp-cli --accept-tos|^chown root:root /var/log; chmod 755 /var/log; chown syslog:adm /var/log/syslog; chmod 640 /var/log/syslog$|>&3' "$output" "$menu_output"; then
    echo "runtime $mode conserva un patrón prohibido" >&2
    exit 1
  fi
  # Fase 2: el menú se sanea como segundo input; sus aserciones van
  # sobre la salida del menú, no sobre la del instalador.
  grep -q 'nexora-tunnel-slipstream-compat' "$menu_output"
  grep -Fq 'read -rp "  Contraseña: "' "$menu_output"
  grep -Fq "# nexora-tunnel-version: $(tr -d '\r\n' < "$ROOT/VERSION")" "$menu_output"
  if grep -q 'slipstream-rust.git' "$menu_output"; then
    echo "runtime $mode conserva el clon de SlipStream en el menú" >&2
    exit 1
  fi
  if grep -Fq 'setLocal("0.0.0.0:53")' "$menu_output"; then
    echo "runtime $mode conserva setLocal 0.0.0.0:53 en el menú" >&2
    exit 1
  fi
  # Worker B (mejoras): enmascarado del log de instalación, chequeo de
  # límites Xray y entrada visible de contraseña (nunca silenciosa).
  grep -q 'mask_install_log' "$output"
  grep -q 'nexora_tunnel_mask_stream' "$output"
  grep -q 'xray-limit-check' "$output"
  # Única excepción: la clave HMAC del producto (protect_read_key), que
  # por pedido del dueño nunca se muestra; va marcada con "# hmac-oculta".
  if grep 'read -rsp' "$output" | grep -vq '# hmac-oculta$' || grep 'read -rsp' "$menu_output" | grep -vq '# hmac-oculta$'; then
    echo "runtime $mode conserva lectura silenciosa de contraseña (read -rsp)" >&2
    exit 1
  fi
done

grep -q 'NEXORA_TUNNEL_BETA_MODE' "$WORK/install-beta.sh"
grep -q 'NEXORA_TUNNEL_LICENSE_PREVALIDATED' "$WORK/install-licensed.sh"

# Puerta de SO (fail-open): el saneador debe emitir el `elif` con
# `$SUPPORT_LEVEL`. Sin el `$`, la condición compara el literal
# `SUPPORT_LEVEL` y un SO no soportado no aborta la instalación.
# Fixture mínimo con todas las líneas que el saneador exige (sus
# contadores END salen 42 si falta alguna).
os_gate_fixture="$WORK/os-gate-fixture.sh"
cat > "$os_gate_fixture" <<'EOF_FIXTURE'
#!/usr/bin/env bash
validar_key_nexora_tunnel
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
# Fase 2: install_slipstream() ya no vive en el instalador (está en
# legacy/menu/menu.sh y su regla del rango se fue con él); el fixture
# del instalador ya no necesita esa línea.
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
# Fase 6: resto de anclas del registro (las 3 dpkg contadas + las
# reescrituras no contadas). Las 5 muertas NO van en el fixture: 4
# retiradas del saneador y chmod-xray-users con esperado 0 (si su ancla
# estuviera, el END fallaría con exit 42).
dpkg -i /tmp/sing-box.deb
apt-mark hold sing-box
rm -f /tmp/sing-box.deb
MyVPS_Time='Africa/Accra'
PermitRootLogin yes
X11Forwarding yes
LogLevel QUIET
echo 1 > /proc/sys/net/ipv6/conf/all/disable_ipv6
echo 1 > /proc/sys/net/ipv6/conf/all/disable_ipv6
sysctl -w net.ipv6.conf.all.disable_ipv6=1
chmod 644 /root/udp/config.json
chmod 644 /etc/zivpn/config.json
echo "nameserver DNS1" > /etc/resolv.conf
    InstallSlipstream="y"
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
  # Fase 6: el resto de anclas del registro se reescriben (o se
  # descartan, las 3 dpkg) y el END basado en el registro pasa.
  grep -Fq 'PermitRootLogin prohibit-password' "$output"
  grep -Fq 'X11Forwarding no' "$output"
  grep -Fq 'LogLevel INFO' "$output"
  grep -Fq 'MyVPS_Time="$(timedatectl' "$output"
  grep -Fq 'InstallSlipstream="deferred"' "$output"
  grep -Fq 'chmod 600 /root/udp/config.json' "$output"
  grep -Fq 'chmod 600 /etc/zivpn/config.json' "$output"
  grep -Fq 'Actualizando índices de paquetes' "$output"
  [[ "$(grep -c 'IPv6 se conserva' "$output" || true)" == 2 ]] || { echo "runtime $mode: se esperaban 2 reescrituras ipv6-echo" >&2; exit 1; }
  grep -Fq ': # IPv6 preservado' "$output"
  if grep -Eq 'dpkg -i /tmp/sing-box.deb|apt-mark hold sing-box|rm -f /tmp/sing-box.deb' "$output"; then
    echo "runtime $mode conserva una línea dpkg de sing-box (debería descartarse)" >&2
    exit 1
  fi
  if grep -Fq 'echo "nameserver DNS1"' "$output"; then
    echo "runtime $mode conserva echo nameserver DNS1 (debería reescribirse)" >&2
    exit 1
  fi
done
printf 'legacy runtime sanitization, DNS binding, WARP recovery, syslog guard and menu slipstream: ok\n'

# Paso del menú (Fase 2): el saneador reescribe install_slipstream del
# menú con la llamada a nexora-tunnel-slipstream-compat y falla cerrado
# (exit 42) si la función no está.
menu_fixture="$WORK/menu-fixture.sh"
cat > "$menu_fixture" <<'EOF_MENU_FIXTURE'
#!/usr/bin/env bash
pause_return() { :; }
install_slipstream() {
    echo "SlipStream viejo (clon + build)"
    setLocal("0.0.0.0:53")
}
change_status() {
  : # fin del fixture
}
EOF_MENU_FIXTURE
for mode in beta licensed; do
  menu_out="$WORK/menu-fixture-${mode}.sh"
  bash "$ROOT/scripts/prepare-legacy-runtime.sh" \
    "$ROOT/legacy/install-all.sh" "$WORK/install-menu-fixture-${mode}.sh" "$mode" \
    "$menu_fixture" "$menu_out" >/dev/null
  bash -n "$menu_out"
  grep -q 'nexora-tunnel-slipstream-compat' "$menu_out"
  if grep -q 'setLocal("0.0.0.0:53")' "$menu_out"; then
    echo "menú $mode conserva setLocal 0.0.0.0:53 tras el saneador" >&2
    exit 1
  fi
  if grep -q 'slipstream-rust.git' "$menu_out"; then
    echo "menú $mode conserva el clon de SlipStream tras el saneador" >&2
    exit 1
  fi
done
# Control negativo: menú sin install_slipstream -> exit 42.
menu_fixture_no_slip="$WORK/menu-fixture-no-slip.sh"
cat > "$menu_fixture_no_slip" <<'EOF_MENU_FIXTURE_NO_SLIP'
#!/usr/bin/env bash
pause_return() { :; }
change_status() {
  : # fin del fixture
}
EOF_MENU_FIXTURE_NO_SLIP
if bash "$ROOT/scripts/prepare-legacy-runtime.sh" \
    "$ROOT/legacy/install-all.sh" "$WORK/install-menu-no-slip.sh" beta \
    "$menu_fixture_no_slip" "$WORK/menu-no-slip-out.sh" \
    >"$WORK/menu-no-slip.log" 2>&1; then
  echo "el saneador aceptó un menú sin install_slipstream" >&2
  exit 1
fi
grep -Fq 'ERROR: install_slipstream del menú no identificado' "$WORK/menu-no-slip.log"
printf 'legacy menu sanitization (slipstream range + fail-closed counter): ok\n'
