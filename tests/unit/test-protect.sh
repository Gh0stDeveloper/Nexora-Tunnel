#!/usr/bin/env bash
# Protección de cuentas con firma HMAC (solo app Nexora Tunnel VPN):
#  - la clave se lee oculta, no aparece en pantalla y queda en 0640;
#  - protect_setup instala compuerta, sshd protegido, DenyGroups en el
#    sshd principal (línea 1) e inbounds/fallbacks nx-* en Xray;
#  - proteger mueve la cuenta Xray a los nx-* (WS y HTTPUpgrade) y la
#    SSH al grupo nexora-protected; quitarla restaura todo como estaba;
#  - con Node: la compuerta solo deja pasar la firma válida (con PROXY v2)
#    y el proxy SSH-WebSocket envía la firma válida al sshd protegido.
set -u
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
# shellcheck source=tests/unit/lib/menu-sandbox.sh
source "$ROOT/tests/unit/lib/menu-sandbox.sh"

KEY='Nx-clave-de-prueba-0123456789abcdefABCDEF'
mkdir -p "$T/etc/ssh" "$T/etc/socksproxy" "$T/etc/systemd/system"
printf 'Port 2299\nPort 2300\nPasswordAuthentication yes\n' > "$T/etc/ssh/sshd_config"
jq '.inbounds = [{"tag":"vless-tls-dispatcher","settings":{"clients":[],"fallbacks":[{"path":"/vless","dest":10003,"xver":2},{"dest":666}]}},
                 {"tag":"vless-plain-public","settings":{"clients":[],"fallbacks":[{"dest":10080}]}}] + .inbounds' \
  "$T/etc/xray/config.json" > "$T/c.json" && mv "$T/c.json" "$T/etc/xray/config.json"

# proxy.js previo con un mensaje de status personalizado por el admin.
printf '%s\n' "const TARGET_PORT = 2299;" "            clientSocket.write('HTTP/1.1 101 <b>Mi VPN</b>\r\n\r\n');" > "$T/etc/socksproxy/proxy.js"

# 1) Clave: oculta, confirmada, nunca impresa.
out="$(run_menu "corta\ncorta\n" 'protect_set_key')"
check "clave: rechaza menos de 32 caracteres" grep -qF 'al menos 32' <<< "$out"
check "clave: no queda guardada si es inválida" bash -c "[[ ! -e '$T/etc/nexora-tunnel/protect/hmac.key' ]]"
out="$(run_menu "$KEY\n$KEY\n" 'protect_set_key')"
check "clave: guardada tal cual" bash -c "[[ \$(cat '$T/etc/nexora-tunnel/protect/hmac.key') == '$KEY' ]]"
check "clave: modo 640" bash -c "[[ \$(stat -c %a '$T/etc/nexora-tunnel/protect/hmac.key') == 640 ]]"
check "clave: nunca se muestra" bash -c "! grep -qF '$KEY' <<< \"\$1\"" _ "$out"
check "clave: muestra solo la huella" grep -q 'Huella: [0-9a-f]\{12\}' <<< "$out"
check "lectura oculta: solo en protect_read_key (2 lecturas)" bash -c "
  [[ \$(grep -c 'read -rsp' '$ROOT/legacy/menu/menu.sh') == 2 && \$(grep -c 'read -rsp.*# hmac-oculta\$' '$ROOT/legacy/menu/menu.sh') == 2 ]]"

# 2) Instalación de la protección.
check "setup: proxy.js con el puerto SSH actual" grep -qF 'const TARGET_PORT = 2299; const PROTECTED_PORT = 10022;' "$T/etc/socksproxy/proxy.js"
check "setup: conserva el mensaje de status personalizado" bash -c "
  [[ \$(grep -c 'HTTP/1.1 101' '$T/etc/socksproxy/proxy.js') == 1 ]] && grep -qF \"clientSocket.write('HTTP/1.1 101 <b>Mi VPN</b>\\\\r\\\\n\\\\r\\\\n');\" '$T/etc/socksproxy/proxy.js'"
check "setup: compuerta y módulo de firma" bash -c "[[ -s '$T/etc/socksproxy/nexora-gate.js' && -s '$T/etc/socksproxy/nexora-auth.js' ]]"
check "setup: DenyGroups en la línea 1 del sshd principal" bash -c "[[ \$(head -n1 '$T/etc/ssh/sshd_config') == 'DenyGroups nexora-protected' ]]"
check "setup: sshd protegido solo en 127.0.0.1:10022 y solo el grupo" bash -c "
  grep -qx 'ListenAddress 127.0.0.1:10022' '$T/etc/ssh/sshd_config_nexora_protected' && grep -qx 'AllowGroups nexora-protected' '$T/etc/ssh/sshd_config_nexora_protected' &&
  grep -qx 'PermitRootLogin no' '$T/etc/ssh/sshd_config_nexora_protected'"
check "setup: ws-proxy lee la clave por grupo" grep -qx 'SupplementaryGroups=nexora-gate' "$T/etc/systemd/system/ws-proxy@.service.d/nexora-protect.conf"
check "setup: cinco inbounds nx-* locales con PROXY" bash -c "
  [[ \$(jq '[.inbounds[] | select(.tag|startswith(\"nx-\")) | select(.listen==\"127.0.0.1\" and .streamSettings.sockopt.acceptProxyProtocol)] | length' '$T/etc/xray/config.json') == 5 ]]"
check "setup: fallbacks /nx-* hacia la compuerta en 443 y 80" bash -c "
  [[ \$(jq '[.inbounds[] | select(.tag==\"vless-tls-dispatcher\" or .tag==\"vless-plain-public\") | .settings.fallbacks[] | select(.dest==10200 and .xver==2)] | length' '$T/etc/xray/config.json') == 10 ]]"
check "setup: avisa del corte de WS y de Xray" bash -c "grep -qF 'sesiones SSH por WebSocket se cortan' <<< \"\$1\" && grep -qF 'Xray se reinicia una vez' <<< \"\$1\"" _ "$out"
: > "$LOG"
run_menu '' 'CLIENT_ERR=; protect_setup && echo SETUP-OK' > "$T/o2"
check "setup idempotente: sin reinicios ni duplicados" bash -c "
  grep -q SETUP-OK '$T/o2' && ! grep -q '^systemctl restart xray' '$LOG' && ! grep -q 'restart ws-proxy' '$LOG' &&
  [[ \$(grep -c '^DenyGroups' '$T/etc/ssh/sshd_config') == 1 ]] &&
  [[ \$(jq '[.inbounds[] | select(.tag|startswith(\"nx-\"))] | length' '$T/etc/xray/config.json') == 5 ]]"

# 3) Proteger un cliente completo (SSH + VLESS + VMess + Trojan).
run_menu 'eva\n30\n2\n\nclave123\ns\n0\n' 'client_create' >/dev/null
uuid="$(awk '$1=="eva"{print $2}' "$T/etc/xray/vless.txt")"
tpass="$(awk '$1=="eva"{print $2}' "$T/etc/xray/trojan.txt")"
before="$(jq -S '[.inbounds[] | select(.tag|startswith("nx-")|not) | {tag, c: [(.settings.clients // [])[] | select(.email=="eva")]}]' "$T/etc/xray/config.json")"
: > "$LOG"
out="$(run_menu '' 'CLIENT_ERR=; protect_account_apply eva && echo PROT-OK || echo "ERR $CLIENT_ERR"')"
check "proteger: termina bien" grep -q PROT-OK <<< "$out"
check "proteger: SSH al grupo nexora-protected" grep -q '^usermod -aG nexora-protected eva$' "$LOG"
check "proteger: fuera de todos los inbounds normales" bash -c "
  [[ \$(jq '[.inbounds[] | select(.tag|startswith(\"nx-\")|not) | (.settings.clients // [])[] | select(.email==\"eva\")] | length' '$T/etc/xray/config.json') == 0 ]]"
check "proteger: en los cinco nx-* (VLESS x2, VMess x2, Trojan)" bash -c "
  [[ \$(jq '[.inbounds[] | select(.tag|startswith(\"nx-\")) | .settings.clients[] | select(.email==\"eva\")] | length' '$T/etc/xray/config.json') == 5 ]]"
check "proteger: registro con usuario, UUID y contraseña Trojan" bash -c "
  grep -qx \$'ssh\teva\teva' '$T/etc/nexora-tunnel/protect/accounts.tsv' && grep -qx \$'vless\teva\t$uuid' '$T/etc/nexora-tunnel/protect/accounts.tsv' &&
  grep -qx \$'trojan\teva\t$tpass' '$T/etc/nexora-tunnel/protect/accounts.tsv'"
check "proteger: aplicado en vivo (rmu de las viejas + adu)" bash -c "grep -q '^xray api rmu .* -tag=vless-ws eva' '$LOG' && grep -q '^xray api adu' '$LOG' && ! grep -q '^systemctl restart xray' '$LOG'"
links="$(run_menu '' 'client_links eva')"
check "enlaces: solo rutas /nx-*" bash -c "grep -q 'path=%2Fnx-vless&' <<< \"\$1\" && grep -q 'path=%2Fnx-trojan&' <<< \"\$1\" && ! grep -q 'path=%2Fvless&' <<< \"\$1\" && ! grep -q 'gRPC' <<< \"\$1\"" _ "$links"
check "enlaces: VMess protegido con /nx-vmess" bash -c "grep '^VMess' <<< \"\$1\" | cut -f2 | sed 's#vmess://##' | base64 -d | grep -q '\"path\":\"/nx-vmess\"'" _ "$links"
out="$(run_menu '' 'CLIENT_ERR=; protect_account_apply root || echo "ERR $CLIENT_ERR"')"
check "proteger: root nunca se protege" bash -c "grep -q \"ERR 'root' no tiene cuenta\" <<< \"\$1\" && ! grep -q 'usermod.* root' '$LOG'" _ "$out"

# 4) Pruebas reales con Node: compuerta y proxy SSH-WebSocket.
if command -v node >/dev/null 2>&1; then
  cat > "$T/net.js" <<'EOF2'
const net = require('net'); const crypto = require('crypto');
const [mode, key, cred] = process.argv.slice(2);
const tok = (c) => 'v1.' + crypto.createHmac('sha256', key).update('nexora-v1:' + c).digest('hex');
const seen = {};
const listen = (port, banner) => net.createServer((s) => {
  if (banner) s.write('BANNER-' + port);
  s.on('data', (d) => { seen[port] = (seen[port] || '') + d.toString('latin1'); s.end('OK'); });
}).listen(port, '127.0.0.1');
const send = (port, payload) => new Promise((res) => {
  const c = net.connect(port, '127.0.0.1', () => c.write(payload)); let out = '';
  c.on('data', (d) => { out += d.toString('latin1'); }); c.on('close', () => res(out)); c.on('error', () => res('ERR'));
  setTimeout(() => c.destroy(), 1500);
});
const proxyV2 = Buffer.concat([Buffer.from([0x0d,0x0a,0x0d,0x0a,0x00,0x0d,0x0a,0x51,0x55,0x49,0x54,0x0a,0x21,0x11,0x00,0x0c]), Buffer.from([203,0,113,9, 127,0,0,1, 0x30,0x39, 0x27,0x10])]);
const req = (path, t) => `GET ${path}?ed=2048 HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\n${t ? 'X-Nexora-Auth: ' + t + '\r\n' : ''}\r\n`;
(async () => {
  await new Promise((r) => setTimeout(r, 400));
  const r = {};
  if (mode === 'gate') {
    listen(10201);
    await new Promise((x) => setTimeout(x, 100));
    r.noauth = await send(10200, Buffer.concat([proxyV2, Buffer.from(req('/nx-vless'))]));
    r.badauth = await send(10200, Buffer.concat([proxyV2, Buffer.from(req('/nx-vless', tok('otra-cuenta')))]));
    r.badpath = await send(10200, Buffer.concat([proxyV2, Buffer.from(req('/vless', tok(cred)))]));
    r.ok = await send(10200, Buffer.concat([proxyV2, Buffer.from(req('/nx-vless', tok(cred)))]));
    r.backend = seen[10201] || '';
  } else {
    listen(2299, true); listen(10022, true);
    await new Promise((x) => setTimeout(x, 100));
    r.plain = await send(18080, req('/', ''));
    r.signed = await send(18080, req('/', tok(cred)));
    r.p2299 = seen[2299] || ''; r.p10022 = seen[10022] || '';
    // Modo SSL de la app: firma y arranque SSH en el mismo bloque.
    r.ssl = await send(18080, req('/', tok(cred)) + 'SSH-2.0-NexoraApp-SSL\r\n');
    // Sin firma, lo que siga a la cabecera se descarta como siempre.
    r.legacy = await send(18080, req('/', '') + 'SSH-2.0-Inyector\r\n');
    r.after10022 = seen[10022] || ''; r.after2299 = seen[2299] || '';
  }
  console.log(JSON.stringify(r)); process.exit(0);
})();
EOF2
  ( cd "$T/etc/socksproxy" && exec node nexora-gate.js ) & gpid=$!
  res="$(node "$T/net.js" gate "$KEY" "$uuid")"
  kill "$gpid" 2>/dev/null; wait "$gpid" 2>/dev/null
  check "compuerta: sin firma -> 404" bash -c "jq -e '.noauth | startswith(\"HTTP/1.1 404\")' <<< \"\$1\" >/dev/null" _ "$res"
  check "compuerta: firma de otra credencial -> 404" bash -c "jq -e '.badauth | startswith(\"HTTP/1.1 404\")' <<< \"\$1\" >/dev/null" _ "$res"
  check "compuerta: ruta no protegida -> 404" bash -c "jq -e '.badpath | startswith(\"HTTP/1.1 404\")' <<< \"\$1\" >/dev/null" _ "$res"
  check "compuerta: firma válida pasa al inbound nx" bash -c "jq -e '.ok == \"OK\"' <<< \"\$1\" >/dev/null" _ "$res"
  check "compuerta: reenvía PROXY v2 y la petición completa" bash -c "jq -e '.backend | startswith(\"\r\n\r\n\u0000\r\nQUIT\n\") and contains(\"GET /nx-vless?ed=2048\")' <<< \"\$1\" >/dev/null" _ "$res"
  ( cd "$T/etc/socksproxy" && exec node proxy.js 18080 ) & ppid=$!
  res="$(node "$T/net.js" ws "$KEY" eva)"
  kill "$ppid" 2>/dev/null; wait "$ppid" 2>/dev/null
  check "ssh-ws: sin firma va al sshd principal" bash -c "jq -e '.plain | startswith(\"HTTP/1.1 101 <b>Mi VPN</b>\") and endswith(\"BANNER-2299\")' <<< \"\$1\" >/dev/null" _ "$res"
  check "ssh-ws: con firma de eva va al sshd protegido" bash -c "jq -e '.signed | startswith(\"HTTP/1.1 101\") and endswith(\"BANNER-10022\")' <<< \"\$1\" >/dev/null" _ "$res"
  check "ssh-ws: la petición HTTP no llega al sshd" bash -c "jq -e '(.p2299 + .p10022) | contains(\"GET\") | not' <<< \"\$1\" >/dev/null" _ "$res"
  check "ssl: firma + SSH en un bloque -> el SSH llega al sshd protegido" bash -c "jq -e '(.ssl | contains(\"BANNER-10022\")) and (.after10022 | contains(\"SSH-2.0-NexoraApp-SSL\")) and (.after10022 | contains(\"GET\") | not)' <<< \"\$1\" >/dev/null" _ "$res"
  check "ssl: sin firma el primer bloque se descarta igual que antes" bash -c "jq -e '(.legacy | endswith(\"BANNER-2299\")) and (.after2299 | contains(\"Inyector\") | not)' <<< \"\$1\" >/dev/null" _ "$res"
else
  echo "node no disponible: se omiten las pruebas de red" >&2
fi

# 5) Quitar la protección restaura exactamente lo anterior.
: > "$LOG"
out="$(run_menu '' 'CLIENT_ERR=; protect_account_remove eva && echo UNPROT-OK || echo "ERR $CLIENT_ERR"')"
after="$(jq -S '[.inbounds[] | select(.tag|startswith("nx-")|not) | {tag, c: [(.settings.clients // [])[] | select(.email=="eva")]}]' "$T/etc/xray/config.json")"
check "quitar: termina bien" grep -q UNPROT-OK <<< "$out"
check "quitar: Xray vuelve a los inbounds originales" bash -c "[[ \"\$1\" == \"\$2\" ]]" _ "$before" "$after"
check "quitar: nada queda en nx-*" bash -c "[[ \$(jq '[.inbounds[] | select(.tag|startswith(\"nx-\")) | .settings.clients[] | select(.email==\"eva\")] | length' '$T/etc/xray/config.json') == 0 ]]"
check "quitar: sale del grupo y del registro" bash -c "grep -q '^gpasswd -d eva nexora-protected' '$LOG' && ! grep -q 'eva' '$T/etc/nexora-tunnel/protect/accounts.tsv'"

# 6) Borrar una cuenta protegida limpia el registro.
run_menu '' 'protect_account_apply eva' >/dev/null
run_menu 'eva\n\n' 'del_xray' >/dev/null
check "baja Xray: olvida vless/vmess/trojan, conserva ssh" bash -c "
  ! grep -qP '^(vless|vmess|trojan)\teva' '$T/etc/nexora-tunnel/protect/accounts.tsv' && grep -qx \$'ssh\teva\teva' '$T/etc/nexora-tunnel/protect/accounts.tsv'"

printf 'protect: %d/%d checks ok\n' "$((CHECKS - FAILURES))" "$CHECKS"
[[ "$FAILURES" -eq 0 ]]
