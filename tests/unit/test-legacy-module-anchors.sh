#!/usr/bin/env bash
# tests/unit/test-legacy-module-anchors.sh — anclas del saneador por módulo
# (Fase 4; formaliza §(e) del plan. Fase 6: el registro vive en
# scripts/legacy-module-anchors.tsv y el END del saneador lo lee
# directamente; este test sigue verificando por módulo, leyendo los
# archivos, lo que caza el caso que los conteos globales no ven: mover
# un ancla de un módulo a otro con el conteo global intacto.)
#
# El registro scripts/legacy-module-anchors.tsv declara, por módulo,
# sus anclas contadas (nombre:cuenta) y sus reescrituras no contadas.
# Este test comprueba que:
#   1. Todo módulo del manifiesto (modules/* + menu/menu.sh) está en el
#      registro exactamente una vez, y el registro no lista nada fuera
#      del manifiesto: un módulo nuevo sin anclas ni allowlist falla
#      cerrado (no pasa en silencio).
#   2. Cada ancla contada aparece en su módulo declarado con la cuenta
#      declarada, y en NINGÚN otro módulo de su ámbito (cada contador
#      del END vive en exactamente un módulo; el awk del instalador y
#      el del menú tienen ámbitos distintos: ver el comentario sobre
#      COUNTED_INSTALLER/COUNTED_MENU en el Python).
#   3. El conjunto de reescrituras no contadas de cada módulo es el
#      declarado (si una aparece, desaparece o se mueve, el test falla).
#   4. Las 5 reglas muertas siguen muertas (sin ocurrencia en ningún
#      módulo ni en el menú). Fase 6: 4 de ellas ya no existen en el
#      saneador (las cubre el escaneo de prohibidos) y 1
#      (chmod-xray-users) se conserva como defensa con esperado 0; el
#      test sigue afirmando que ninguna aparece en ningún módulo.
# Los patrones son los del awk de scripts/prepare-legacy-runtime.sh
# transcritos (misma semántica); el END del saneador (basado en el
# registro desde Fase 6) sigue siendo la red que exige los contadores
# sobre el ensamblado (lo cubre test-legacy-runtime.sh). Si el saneador
# cambia un patrón, hay que actualizar aquí el patrón Y el registro en
# la misma revisión.
set -Eeuo pipefail
umask 077
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
LEGACY="$ROOT/legacy"
REGISTRY="$ROOT/scripts/legacy-module-anchors.tsv"
[[ -r "$REGISTRY" ]] || { echo "falta scripts/legacy-module-anchors.tsv" >&2; exit 1; }

python3 - "$LEGACY" "$REGISTRY" <<'PYEOF'
import re, sys

legacy, registry_path = sys.argv[1], sys.argv[2]

# Anclas contadas: nombre -> regex del disparador (transcrito del awk del
# saneador; el contador del END exige == 1 sobre el ensamblado).
# OJO: hay DOS awk con ámbitos distintos: el del instalador (23 anclas,
# entrada = install-all.sh ensamblado, es decir, modules/*) y el del menú
# (1 ancla, menu_slip; entrada = menu/menu.sh). Las anclas del instalador
# se cuentan SOLO en modules/: en el menú puede haber texto inerte que
# casa con un patrón del instalador sin ser un ancla — el caso conocido
# es el 2.º setLocal("0.0.0.0:53") dentro de install_slipstream del menú
# (§(e) del plan): el awk del menú no tiene regla dnsdist y el rango
# slipstream lo traga antes que ninguna regla pudiera verlo.
COUNTED_INSTALLER = {
    "license": re.compile(r"^[ \t]*validar_key_nexora_tunnel[ \t]*$"),
    "upgrade": re.compile(r"^apt-get update -y && apt-get upgrade -y --with-new-pkgs$"),
    "resolved_stop": re.compile(r"^systemctl stop systemd-resolved 2>/dev/null$"),
    "resolved_disable": re.compile(r"^systemctl disable systemd-resolved 2>/dev/null$"),
    "resolv_rm": re.compile(r"^rm -f /etc/resolv\.conf$"),
    "resolv_write": re.compile(r"^printf .nameserver %s.*> /etc/resolv\.conf$"),
    "webmin": re.compile(r"^wget -q https://github\.com/webmin/webmin/releases/download/2\.111/webmin_2\.111_all\.deb$"),
    "profile": re.compile(r"^cat > /root/\.profile <<'EOF_PROFILE'$"),
    "badvpn": re.compile(r"^# BadVPN Binary \(Provides 127\.0\.0\.1:7300 upstream for UDP Custom\)$"),
    "slowdns": re.compile(r"SLDNS/main/slowdns/sldns-server"),
    "singbox": re.compile(r"sing-box_1\.12\.22_linux_amd64\.deb"),
    # Fase 6: las 3 líneas dpkg de sing-box son contadores (antes
    # reescrituras no contadas en UNCOUNTED).
    "dpkg-singbox": re.compile(r"^dpkg -i /tmp/sing-box\.deb$"),
    "hold-singbox": re.compile(r"^apt-mark hold sing-box$"),
    "rm-singbox-deb": re.compile(r"^rm -f /tmp/sing-box\.deb$"),
    "udp_binary": re.compile(r"UDP-Custom/main/bin/udp-custom-linux-amd64"),
    "udp_config": re.compile(r"UDP-Custom/main/config/config\.json"),
    "zivpn": re.compile(r"udp-zivpn/releases/download/udp-zivpn_1\.4\.9/udp-zivpn-linux-amd64"),
    "dns_bind": re.compile(r"^[ \t]*SlowDNS_Listen=\":53\"[ \t]*$"),
    "dnsdist_bind": re.compile(r"^[ \t]*setLocal\(\"0\.0\.0\.0:53\"\)[ \t]*$"),
    "warp": re.compile(r"^# === HYSTERIA v1 .*CLOUDFLARE WARP ===$"),
    "fd3": re.compile(r"^echo \"  -> Instalando paquetes necesarios \(esto tarda unos minutos\)\.\.\.\" >&3$"),
    "syslog_guard": re.compile(r"^chown root:root /var/log; chmod 755 /var/log; chown syslog:adm /var/log/syslog; chmod 640 /var/log/syslog$"),
    "os_gate": re.compile(r"^if \[ \"\$SUPPORT_LEVEL\" = \"unsupported\" \]; then$"),
}
COUNTED_MENU = {
    "menu_slip": re.compile(r"^install_slipstream\(\) \{$"),
}
# Reescrituras no contadas: nombre -> regex del disparador.
UNCOUNTED = {
    "apt-upgrade-echo": re.compile(r"^echo \"  -> Actualizando el sistema \(apt upgrade\)\.\.\.\"$"),
    "myvps-time": re.compile(r"^MyVPS_Time='Africa/Accra'$"),
    "permit-root": re.compile(r"^PermitRootLogin yes$"),
    "x11": re.compile(r"^X11Forwarding yes$"),
    "loglevel": re.compile(r"^LogLevel QUIET$"),
    "slowdns-chmod666": re.compile(r"^chmod 666 /etc/slowdns/server\.pub$"),
    "chmod-udp-config": re.compile(r"^[ \t]*chmod (644|666) /root/udp/config\.json([ \t]|$)"),
    "chmod-zivpn-config": re.compile(r"^[ \t]*chmod (644|666) /etc/zivpn/config\.json([ \t]|$)"),
    "chmod-hyst1-config": re.compile(r"^chmod 644 /etc/hysteria1/config\.json$"),
    "chmod-xray-users": re.compile(r"^chmod 644 /etc/xray/tcp_user\.txt /etc/xray/tls_user\.txt /etc/xray/ws_user\.txt /etc/xray/xhttp_user\.txt /etc/xray/httpupgrade_user\.txt$"),
    "ipv6-echo": re.compile(r"echo 1 > /proc/sys/net/ipv6/conf/all/disable_ipv6"),
    "ipv6-sysctl": re.compile(r"sysctl -w net\.ipv6\.conf\.all\.disable_ipv6=1"),
    "nameserver-dns1": re.compile(r"echo \"nameserver DNS1\" > /etc/resolv\.conf"),
    "sslh-pid": re.compile(r"chmod 777 /var/run/sslh/sslh\.pid"),
    "slipstream-y": re.compile(r"^    InstallSlipstream=\"y\"$"),
    "rustup": re.compile(r"https://sh\.rustup\.rs[ \t]*\|[ \t]*sh"),
    # Fase 6: dpkg-singbox, hold-singbox y rm-singbox-deb pasaron a
    # COUNTED_INSTALLER (contadores con esperado 1 cada uno).
}
# Reglas muertas: sin ocurrencia en ningún módulo ni en el menú (§(e)).
DEAD = ["slowdns-chmod666", "sslh-pid", "chmod-hyst1-config",
        "chmod-xray-users", "rustup"]

def load_lines(rel):
    with open(legacy + "/" + rel, encoding="utf-8") as f:
        return f.read().split("\n")

# Módulos del manifiesto (modules/* + menu/*; el artefacto install-all.sh
# y lib/ no son módulos que el saneador procese como archivos).
manifest_mods = set()
with open(legacy + "/manifest.sha256", encoding="utf-8") as f:
    for line in f:
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        rel = line.split()[1]
        if rel.startswith("modules/") or rel.startswith("menu/"):
            manifest_mods.add(rel)

registry = {}
with open(registry_path, encoding="utf-8") as f:
    for line in f:
        line = line.rstrip("\n")
        if not line or line.startswith("#"):
            continue
        parts = line.split("\t")
        assert len(parts) == 3, "fila inválida en el registro: " + line
        mod, counted, uncounted = parts
        assert mod not in registry, "módulo duplicado en el registro: " + mod
        registry[mod] = (counted, uncounted)

errors = []
# 1. Cobertura exacta: manifiesto == registro (ni un módulo fuera, ni
#    uno sin clasificar).
if set(registry) != manifest_mods:
    missing = sorted(manifest_mods - set(registry))
    extra = sorted(set(registry) - manifest_mods)
    if missing:
        errors.append("módulos del manifiesto sin clasificar en el registro: " + ", ".join(missing))
    if extra:
        errors.append("módulos del registro fuera del manifiesto: " + ", ".join(extra))

contents = {mod: load_lines(mod) for mod in manifest_mods}
# 2 y 3. Cuentas y conjuntos por módulo. El ámbito de cada awk es el
# suyo: anclas del instalador solo en modules/, menu_slip solo en el menú.
for mod in sorted(registry):
    if mod not in contents:
        continue
    lines = contents[mod]
    counted_s, uncounted_s = registry[mod]
    want_counted = {}
    if counted_s != "-":
        for item in counted_s.split(","):
            name, n = item.split(":")
            want_counted[name] = int(n)
    counted = COUNTED_MENU if mod.startswith("menu/") else COUNTED_INSTALLER
    got_counted = {name: sum(1 for ln in lines if rx.search(ln))
                   for name, rx in counted.items()}
    got_counted = {k: v for k, v in got_counted.items() if v}
    if got_counted != want_counted:
        errors.append("%s: anclas contadas %s, registro dice %s" % (mod, got_counted, want_counted))
    want_uncounted = set() if uncounted_s == "-" else set(uncounted_s.split(","))
    got_uncounted = {name for name, rx in UNCOUNTED.items()
                     if any(rx.search(ln) for ln in lines)}
    if got_uncounted != want_uncounted:
        errors.append("%s: reescrituras no contadas %s, registro dice %s"
                      % (mod, sorted(got_uncounted), sorted(want_uncounted)))

# 2b. Unicidad global por ámbito: cada ancla del instalador vive en
# exactamente un módulo; menu_slip, en el menú.
for name, rx in COUNTED_INSTALLER.items():
    where = [mod for mod in sorted(contents) if mod.startswith("modules/")
             and any(rx.search(ln) for ln in contents[mod])]
    if len(where) != 1:
        errors.append("ancla %s en %d módulo(s): %s (se esperaba 1)"
                      % (name, len(where), where))
for name, rx in COUNTED_MENU.items():
    where = [mod for mod in sorted(contents) if mod.startswith("menu/")
             and any(rx.search(ln) for ln in contents[mod])]
    if len(where) != 1:
        errors.append("ancla %s en %d archivo(s) del menú: %s (se esperaba 1)"
                      % (name, len(where), where))

# 4. Reglas muertas siguen muertas.
for name in DEAD:
    rx = UNCOUNTED[name]
    where = [(mod, i + 1) for mod in sorted(contents)
             for i, ln in enumerate(contents[mod]) if rx.search(ln)]
    if where:
        errors.append("regla muerta %s revivida en %s (actualizar el registro)" % (name, where))

if errors:
    for e in errors:
        print("FAIL " + e, file=sys.stderr)
    sys.exit(1)
print("anclas del saneador por módulo: %d módulos clasificados "
      "(%d con anclas, %d en allowlist sin anclas)"
      % (len(registry),
         sum(1 for c, _ in registry.values() if c != "-"),
         sum(1 for c, _ in registry.values() if c == "-")))
PYEOF
printf 'legacy module anchors: ok\n'
