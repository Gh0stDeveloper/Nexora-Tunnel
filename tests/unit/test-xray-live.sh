#!/usr/bin/env bash
# Altas y bajas Xray sin reinicio (API HandlerService del menú heredado):
#  - primera alta sin API: se agrega el bloque "api" a config.json, se
#    instala el guardián de firewall y se reinicia una vez con aviso;
#  - con API: alta y baja en vivo (xray api adu|rmu), sin reiniciar;
#  - la API se llama con el grupo nexora-xray-api (setpriv) y el
#    guardián deja ese grupo por encima de un REJECT en el puerto 10085;
#  - si la API no carga todas las entradas, se reinicia (nunca a medias);
#  - el guardián del instalador (50-xray.sh) es idéntico al del menú.
set -u
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
# shellcheck source=tests/unit/lib/menu-sandbox.sh
source "$ROOT/tests/unit/lib/menu-sandbox.sh"

restarts() { grep -c '^systemctl restart xray' "$LOG" || true; }

# 1) Primera alta, sin API en config.json: activa la API y reinicia.
out="$(run_menu '4\nzed\n30\nn\n1\n\n' 'add_xray')"
check "sin API: se agrega el bloque api a config.json" \
  bash -c "[[ \$(jq -r '.api.listen' '$T/etc/xray/config.json') == 127.0.0.1:10085 ]]"
check "sin API: solo HandlerService" \
  bash -c "[[ \$(jq -c '.api.services' '$T/etc/xray/config.json') == '[\"HandlerService\"]' ]]"
check "sin API: guardián instalado" bash -c "[[ -x '$T/libexec/nexora-xray-api-guard' ]]"
check "sin API: ExecStartPre del guardián en xray.service" \
  grep -qx "ExecStartPre=$T/libexec/nexora-xray-api-guard" "$T/etc/systemd/system/xray.service.d/nexora-api-guard.conf"
check "sin API: grupo creado" grep -q '^groupadd -r nexora-xray-api' "$LOG"
check "sin API: REJECT y luego ACCEPT del grupo, ambos arriba" bash -c "
  grep -n '^iptables -I OUTPUT 1' '$LOG' | head -2 | tr '\n' ' ' | grep -q 'dport 10085 -j REJECT.*gid-owner 999 -j ACCEPT'"
check "sin API: un reinicio con aviso" bash -c "[[ \$(grep -c '^systemctl restart xray' '$LOG') == 1 ]]"
check "sin API: el aviso menciona el corte" grep -qF 'se cortan unos segundos' <<< "$out"

# 2) Con API: alta en vivo, sin reinicio.
: > "$LOG"
out="$(run_menu '4\nyan\n30\nn\n1\n\n' 'add_xray')"
check "en vivo: xray api adu llamado" grep -q '^xray api adu --server=127.0.0.1:10085 ' "$LOG"
check "en vivo: con el grupo de la API (setpriv)" grep -q '^setpriv --reuid=0 --regid=999 --clear-groups' "$LOG"
check "en vivo: sin reinicio" bash -c "! grep -q '^systemctl restart xray' '$LOG'"
check "en vivo: mensaje sin desconexión" grep -qF 'nadie fue desconectado' <<< "$out"
check "en vivo: el usuario quedó en config.json" \
  bash -c "[[ \$(jq '[.inbounds[].settings.clients[] | select(.email==\"yan\")] | length' '$T/etc/xray/config.json') == 4 ]]"

# 3) La API no carga todo: se reinicia (config.json ya tiene el usuario).
: > "$LOG"; touch "$T/xray-adu-fail"
out="$(run_menu '1\nwil\n30\nn\n1\n\n' 'add_xray')"
rm -f "$T/xray-adu-fail"
check "fallo parcial: reinicio de respaldo" grep -q '^systemctl restart xray' "$LOG"

# 4) Baja en vivo con las etiquetas donde estaba el usuario.
: > "$LOG"
out="$(run_menu 'yan\n\n' 'del_xray')"
for tag in vless-ws vless-grpc vmess-ws trojan-ws; do
  check "baja en vivo: rmu en $tag" grep -q "^xray api rmu --server=127.0.0.1:10085 -tag=$tag yan$" "$LOG"
done
check "baja en vivo: sin reinicio" bash -c "! grep -q '^systemctl restart xray' '$LOG'"
check "baja en vivo: fuera de config.json" bash -c "! grep -q '\"yan\"' '$T/etc/xray/config.json'"

# 5) Cliente unificado: también en vivo.
: > "$LOG"
run_menu 'eva\n30\n1\n2\ns\n0\n' 'client_create' >/dev/null
check "cliente: alta Xray en vivo" bash -c "grep -q '^xray api adu' '$LOG' && ! grep -q '^systemctl restart xray' '$LOG'"

# 6) El guardián del instalador es el mismo que el del menú.
check "guardián idéntico en 50-xray.sh y menu.sh" \
  bash -c "[[ -n \"\$(awk \"/cat <<'EOF_XRAY_API_GUARD'/{f=1; next} /^EOF_XRAY_API_GUARD\\\$/{f=0} f\" '$ROOT/legacy/modules/50-xray.sh')\" ]] && diff <(awk \"/cat <<'EOF_XRAY_API_GUARD'/{f=1; next} /^EOF_XRAY_API_GUARD\\\$/{f=0} f\" '$ROOT/legacy/modules/50-xray.sh') <(awk \"/cat <<'EOF_XRAY_API_GUARD'/{f=1; next} /^EOF_XRAY_API_GUARD\\\$/{f=0} f\" '$ROOT/legacy/menu/menu.sh') >/dev/null"
check "instalador: config.json con el bloque api" grep -qF '"api": { "tag": "api", "listen": "127.0.0.1:10085", "services": ["HandlerService"] },' "$ROOT/legacy/modules/50-xray.sh"
check "instalador: drop-in ExecStartPre" grep -qF 'ExecStartPre=/usr/local/libexec/nexora-xray-api-guard' "$ROOT/legacy/modules/50-xray.sh"

printf 'xray live: %d/%d checks ok\n' "$((CHECKS - FAILURES))" "$CHECKS"
[[ "$FAILURES" -eq 0 ]]
