#!/usr/bin/env bash
# Fase 1: backup_paths_list (bin/hextunnel-backup) cubre el estado y los
# binarios de los que depende el actualizador: /var/lib/hextunnel,
# /usr/local/bin/sldns-server, /usr/local/bin/udp-custom y
# /usr/local/bin/sing-box-hextunnel (este último faltaba a head 3feab935;
# los otros tres ya estaban, ver FASE0.md §1.4).
# Solo se carga la función backup_paths_list del archivo real (extraída con
# sed); no se ejecuta el resto de hextunnel-backup.
set -Eeuo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
TMP="$(mktemp -d /tmp/hextunnel-backup-paths-test.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

stage() { printf 'TEST: %s\n' "$1"; }

stage extract-function
sed -n '/^backup_paths_list() {/,/^}/p' "$ROOT/bin/hextunnel-backup" > "$TMP/backup_paths_list.sh"
bash -n "$TMP/backup_paths_list.sh"
# shellcheck disable=SC1091
source "$TMP/backup_paths_list.sh"
backup_paths_list > "$TMP/paths.txt"
[[ -s "$TMP/paths.txt" ]]

stage required-paths
required=(
  etc/hextunnel
  etc/deekayvpn
  etc/xray
  etc/hysteria1
  etc/hysteria2
  etc/udp-custom
  etc/zivpn
  etc/slowdns
  etc/slipstream
  root/udp
  var/lib/hextunnel
  opt/hextunnel
  usr/local/bin/menu
  usr/local/bin/xray
  usr/local/bin/hysteria2
  usr/local/bin/zivpn
  usr/local/bin/sldns-server
  usr/local/bin/udp-custom
  usr/local/bin/sing-box-hextunnel
  usr/local/libexec/hextunnel-badvpn-udpgw
)
missing=0
for path in "${required[@]}"; do
  if ! grep -Fqx "$path" "$TMP/paths.txt"; then
    printf 'falta en backup_paths_list: %s\n' "$path" >&2
    missing=1
  fi
done
((missing == 0))

stage no-duplicates-or-unsafe-entries
[[ -z "$(sort "$TMP/paths.txt" | uniq -d)" ]]
while IFS= read -r entry; do
  [[ -n "$entry" ]] || continue
  [[ "$entry" != /* && "$entry" != *..* ]] || {
    printf 'entrada no segura en backup_paths_list: %s\n' "$entry" >&2
    exit 1
  }
done < "$TMP/paths.txt"

stage sing-box-listed-once
[[ "$(grep -c 'usr/local/bin/sing-box-hextunnel' "$ROOT/bin/hextunnel-backup")" == 1 ]]

printf 'backup paths: ok\n'
