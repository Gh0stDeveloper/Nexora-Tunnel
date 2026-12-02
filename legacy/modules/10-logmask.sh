_nexora_tunnel_mask_literal() {
  # _nexora_tunnel_mask_literal <valor> — reemplaza TODAS las ocurrencias
  # literales de <valor> en stdin por [REDACTED] (sin regex, así que
  # valen caracteres especiales). Si no hay valor, pasa el texto tal cual.
  local _secret="$1"
  [[ -n "$_secret" ]] || { cat; return 0; }
  SECRET_VALUE="$_secret" awk '
    BEGIN { s = ENVIRON["SECRET_VALUE"] }
    {
      line = $0; out = ""
      while ((i = index(line, s)) > 0) {
        out = out substr(line, 1, i - 1) "[REDACTED]"
        line = substr(line, i + length(s))
      }
      print out line
    }
  '
}
_nexora_tunnel_mask_chain() {
  # Aplica el enmascarado literal de cada variable secreta conocida del
  # instalador, en cadena, sobre stdin. Sin valores definidos, no cambia nada.
  local _tmp _next _v
  _tmp=$(mktemp /tmp/nexora-tunnel-mask.XXXXXX) || { cat; return 0; }
  _next=$(mktemp /tmp/nexora-tunnel-mask.XXXXXX) || { rm -f "$_tmp"; cat; return 0; }
  cat > "$_tmp"
  for _v in "${PASSWORD:-}" "${OBFS:-}" "${KEY:-}" "${MYID:-}" "${HYST2_INITIAL_TOKEN:-}" "${_default_password:-}" "${_default_obfs:-}"; do
    [[ -n "$_v" ]] || continue
    _nexora_tunnel_mask_literal "$_v" < "$_tmp" > "$_next" || true
    mv "$_next" "$_tmp" 2>/dev/null || true
  done
  cat "$_tmp"
  rm -f "$_tmp" "$_next"
}
nexora_tunnel_mask_stream() {
  # Lee stdin, enmascara secretos conocidos y escribe a stdout: bloques
  # de clave privada PEM, tokens de Telegram, UUIDs, pares clave=valor
  # (password/token/secret/auth) y Authorization, más los valores
  # literales de las variables secretas del instalador.
  awk '
    /-----BEGIN (RSA |EC |OPENSSH )?PRIVATE KEY-----/ {
      print "[PRIVATE_KEY_REDACTED]"
      _privkey=1
      next
    }
    _privkey && /-----END (RSA |EC |OPENSSH )?PRIVATE KEY-----/ {
      _privkey=0
      next
    }
    _privkey { next }
    { print }
  ' | sed -E \
    -e 's/[0-9]{8,12}:[A-Za-z0-9_-]{20,}/[TELEGRAM_TOKEN]/g' \
    -e 's/[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}/[UUID]/g' \
    -e 's/(password|passwd|token|secret|auth_str|obfs-password)(["=: ]+)[^[:space:],}]*/\1\2[REDACTED]/Ig' \
    -e 's/(Authorization:[[:space:]]*(Bearer|Basic)[[:space:]]+)[^[:space:]]+/\1[REDACTED]/Ig' \
  | _nexora_tunnel_mask_chain
}
mask_install_log() {
  # Enmascara los secretos del log de instalación, in situ y atómicamente
  # (mktemp en el mismo directorio + mv). Idempotente; nunca falla el
  # instalador si el log no existe o no se puede escribir.
  [[ -s "${LOG_FILE:-}" ]] || return 0
  local _tmp
  _tmp=$(mktemp /var/log/nexora-tunnel_install.log.mask.XXXXXX) || return 0
  if nexora_tunnel_mask_stream < "$LOG_FILE" > "$_tmp" 2>/dev/null; then
    mv "$_tmp" "$LOG_FILE" 2>/dev/null || rm -f "$_tmp"
    chmod 600 "$LOG_FILE" 2>/dev/null || true
  else
    rm -f "$_tmp"
  fi
  return 0
}
trap mask_install_log EXIT

SUPPORT_LEVEL="unsupported"
case "$ID:$VERSION_ID" in
  ubuntu:20.04) SUPPORT_LEVEL="legacy" ;;
  ubuntu:22.04) SUPPORT_LEVEL="recommended" ;;
  ubuntu:24.04) SUPPORT_LEVEL="supported" ;;
  ubuntu:26.04) SUPPORT_LEVEL="supported" ;;
  debian:11) SUPPORT_LEVEL="legacy" ;;
  debian:12) SUPPORT_LEVEL="supported" ;;
  *) SUPPORT_LEVEL="unsupported" ;;
esac

if [ "$SUPPORT_LEVEL" = "unsupported" ]; then
  echo "Este instalador solo soporta Ubuntu 20.04/22.04/24.04 y Debian 11/12."
  echo "Detectado: ${ID} ${VERSION_ID}"
  exit 1
fi

# Cosmetic banner tools, installed only after the OS gate passes.
apt-get install figlet -y >> "$LOG_FILE" 2>&1
apt install lolcat -y >> "$LOG_FILE" 2>&1

clear
echo "============================================================"
echo "              Instalador Nexora Tunnel"
echo "        (AutoScript: SSH/Xray/Hysteria/ZiVPN/UDP Custom)"
echo "============================================================"
echo ""
echo "Sistemas Operativos Soportados:"
echo ""
echo "  ✔ Debian 12              (Recomendado)"
echo "  ✔ Debian 11              (Soporte Legado)"
echo "  ✔ Ubuntu 24.04           (Soportado)"
echo "  ✔ Ubuntu 26.04           (Soportado)"
echo "  ✔ Ubuntu 22.04           (Recomendado)"
echo "  ✔ Ubuntu 20.04           (Soporte Legado)"
echo ""
echo "============================================================"
sleep 5

clear

ofus() {
    unset txtofus
    local str="$1" number=$(expr length "$1") c
    for ((i=1; i<=number; i++)); do
        c=$(echo "$str" | cut -b "$i")
        case "$c" in
            ".") c="*";; "*") c=".";;
            "1") c="@";; "@") c="1";;
            "2") c="?";; "?") c="2";;
            "4") c="%";; "%") c="4";;
            "-") c="K";; "K") c="-";;
        esac
        txtofus+="$c"
    done
    echo "$txtofus" | rev
}

