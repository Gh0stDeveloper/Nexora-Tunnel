#!/bin/bash
# GENERATED FILE: edit src/modules/*.sh and run python3 tools/build.py
# Runtime safety controls. These checks fail before the installer modifies the VPS.
NEXORA_TUNNEL_NO_REBOOT="${NEXORA_TUNNEL_NO_REBOOT:-0}"
for _nexora_tunnel_arg in "$@"; do
  case "$_nexora_tunnel_arg" in
    --no-reboot) NEXORA_TUNNEL_NO_REBOOT=1 ;;
  esac
done
unset _nexora_tunnel_arg

if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
  echo "ERROR: Nexora Tunnel debe ejecutarse como root." >&2
  exit 1
fi
if [[ ! -r /etc/os-release ]]; then
  echo "ERROR: No se pudo leer /etc/os-release." >&2
  exit 1
fi
if ! command -v systemctl >/dev/null 2>&1; then
  echo "ERROR: Este instalador requiere systemd/systemctl." >&2
  exit 1
fi

_nexora_tunnel_free_kb="$(df -Pk / 2>/dev/null | awk 'NR==2 {print $4}')"
if [[ "$_nexora_tunnel_free_kb" =~ ^[0-9]+$ ]] && (( _nexora_tunnel_free_kb < 1048576 )); then
  echo "ADVERTENCIA: hay menos de 1 GiB libre en la partición raíz." >&2
fi
unset _nexora_tunnel_free_kb
#
# Copyright (c) 2026 Hex Applications. Todos los derechos reservados.
# Uso permitido según LICENSE. Prohibida la copia, modificación o
# redistribución de este script sin autorización previa y por escrito
# de Hex Applications.
#
set -o pipefail
clear

export DEBIAN_FRONTEND=noninteractive
source /etc/os-release
LOG_FILE="/var/log/nexora-tunnel_install.log"
: > "$LOG_FILE" 2>/dev/null || true
# The install log can contain credentials and tokens; keep it root-only.
chmod 600 "$LOG_FILE" 2>/dev/null || true

# INF-L9: enmascarado del log de instalación. El log puede recoger secretos
# (contraseñas, tokens, UUIDs, claves) de la salida de los comandos del
# instalador; se enmascaran antes de que el instalador termine (llamada
# explícita antes de "# Finishing" y trampa EXIT para salidas por error).
# El log es un archivo, no una pantalla del menú: esto no oculta nada en
# el menú/panel (las contraseñas ahí siempre se muestran, regla de Pedro).
