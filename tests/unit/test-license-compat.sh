#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
WORK="$(mktemp -d /tmp/nexora-tunnel-license-test.XXXXXX)"
trap 'rm -rf "${WORK:-}"' EXIT

# shellcheck source=../../lib/license-compat.sh
source "$ROOT/lib/license-compat.sh"

endpoint='203.0.113.10:8888'
token="$(printf '%040d' 123456789)"
raw="$endpoint/$token"
encoded="$(nexora_tunnel_legacy_key_codec "$raw")"
[[ "$(nexora_tunnel_legacy_key_codec "$encoded")" == "$raw" ]]
key="HexGen/$encoded"

nexora_tunnel_legacy_license_parse "$key"
[[ "$NEXORA_TUNNEL_LEGACY_LICENSE_ENDPOINT" == "$endpoint" ]]
[[ "$NEXORA_TUNNEL_LEGACY_LICENSE_TOKEN" == "$token" ]]
! nexora_tunnel_legacy_license_parse 'invalid-key'
! nexora_tunnel_legacy_license_parse 'HexGen/not-valid'

mkdir -p "$WORK/bin"
cat > "$WORK/bin/curl" <<EOF
#!/usr/bin/env bash
case "\$*" in
  *api.ipify.org*) printf '198.51.100.77' ;;
  *'http://$endpoint/$token/HexGen/198.51.100.77'*) printf 'HexGen' ;;
  *) exit 22 ;;
esac
EOF
chmod 700 "$WORK/bin/curl"

PATH="$WORK/bin:$PATH" \
NEXORA_TUNNEL_REQUIRE_BOT_KEY=1 \
NEXORA_TUNNEL_ALLOW_LEGACY_HTTP_LICENSE=1 \
NEXORA_TUNNEL_LICENSE_KEY="$key" \
NEXORA_TUNNEL_LICENSE_STATE_DIR="$WORK/state" \
nexora_tunnel_validate_telebotgen_key >/dev/null

[[ "${NEXORA_TUNNEL_LICENSE_PREVALIDATED:-0}" == 1 ]]
[[ "${NEXORA_TUNNEL_LICENSE_SUBJECT:-}" == '198.51.100.77' ]]
[[ "$(cat "$WORK/state/license.key")" == "$key" ]]
grep -q '^NEXORA_TUNNEL_LICENSE_PROVIDER=telebotgen-compat$' "$WORK/state/license-state.env"
grep -q '^NEXORA_TUNNEL_LICENSE_SUBJECT=198.51.100.77$' "$WORK/state/license-state.env"
[[ "$(stat -c '%a' "$WORK/state/license.key")" == 600 ]]
[[ "$(stat -c '%a' "$WORK/state/license-state.env")" == 600 ]]

printf 'license compatibility: ok\n'
