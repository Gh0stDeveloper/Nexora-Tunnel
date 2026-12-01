#!/usr/bin/env bash
HEXTUNNEL_SECRETS_FILE="${HEXTUNNEL_SECRETS_FILE:-/etc/hextunnel/secrets.env}"
load_hextunnel_secrets() { ensure_dir 700 "$HEXTUNNEL_ETC"; if [[ -f "$HEXTUNNEL_SECRETS_FILE" ]]; then local mode; mode="$(stat -c '%a' "$HEXTUNNEL_SECRETS_FILE" 2>/dev/null || printf 000)"; [[ "$mode" == 600 || "$mode" == 400 ]] || die "$HEXTUNNEL_SECRETS_FILE debe tener permisos 600 o 400."; source "$HEXTUNNEL_SECRETS_FILE"; fi; HEXTUNNEL_TELEGRAM_CHAT_ID="${HEXTUNNEL_TELEGRAM_CHAT_ID:-}"; HEXTUNNEL_TELEGRAM_BOT_TOKEN="${HEXTUNNEL_TELEGRAM_BOT_TOKEN:-}"; export HEXTUNNEL_TELEGRAM_CHAT_ID HEXTUNNEL_TELEGRAM_BOT_TOKEN; }
# INF-L3: el archivo de secretos se crea directamente con modo 600
# (install -m 600 /dev/null), sin ventana en la que exista con 644 por el
# umask del llamador. Solo se crea cuando no existe: un archivo existente
# nunca se trunca.
secret_get_or_create() { local name="$1" length="${2:-32}" current; current="${!name:-}"; if [[ -n "$current" ]]; then printf '%s' "$current"; return 0; fi; ensure_dir 700 "$HEXTUNNEL_ETC"; current="$(random_secret "$length")"; if [[ "${HEXTUNNEL_DRY_RUN:-0}" != 1 ]]; then [[ -e "$HEXTUNNEL_SECRETS_FILE" ]] || install -m 600 /dev/null "$HEXTUNNEL_SECRETS_FILE"; printf '%s=%q\n' "$name" "$current" >> "$HEXTUNNEL_SECRETS_FILE"; fi; printf -v "$name" '%s' "$current"; export "$name"; printf '%s' "$current"; }
# INF-L2: el token del bot nunca aparece en argv (visible con ps). La URL con
# el token se entrega a curl por stdin mediante --config -; chat_id y texto no
# son secretos y pueden ir como argumentos normales.
telegram_notify() { local message="$1"; [[ -n "${HEXTUNNEL_TELEGRAM_CHAT_ID:-}" && -n "${HEXTUNNEL_TELEGRAM_BOT_TOKEN:-}" ]] || return 0; printf 'url = "https://api.telegram.org/bot%s/sendMessage"\n' "$HEXTUNNEL_TELEGRAM_BOT_TOKEN" | curl -fsS --config - --max-time 10 --retry 2 --data-urlencode "chat_id=$HEXTUNNEL_TELEGRAM_CHAT_ID" --data-urlencode "text=$message" >/dev/null || log_warn "No se pudo enviar la notificación de Telegram."; }
