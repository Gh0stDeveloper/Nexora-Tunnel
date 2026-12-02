#!/usr/bin/env bash
set -Eeuo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
WORK="$(mktemp -d /tmp/nexora-tunnel-dry-run.XXXXXX)"
trap 'rm -rf "$WORK"' EXIT

export NEXORA_TUNNEL_ROOT="$ROOT"
export NEXORA_TUNNEL_DRY_RUN=1
export NEXORA_TUNNEL_NON_INTERACTIVE=1
export NEXORA_TUNNEL_NO_REBOOT=1
export NEXORA_TUNNEL_CONFIG_FILE="$WORK/nexora-tunnel.env"
export NEXORA_TUNNEL_SECRETS_FILE="$WORK/secrets.env"

# The release gate must be deterministic and must not depend on listeners from
# the machine that builds/publishes the package. Real installations still use
# the system ss binary and enforce the full port-conflict preflight.
mkdir -p "$WORK/mock-bin"
cat > "$WORK/mock-bin/ss" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod 700 "$WORK/mock-bin/ss"
export PATH="$WORK/mock-bin:$PATH"

install -m 600 /dev/null "$NEXORA_TUNNEL_CONFIG_FILE"
install -m 600 /dev/null "$NEXORA_TUNNEL_SECRETS_FILE"
cat > "$NEXORA_TUNNEL_CONFIG_FILE" <<'EOF'
NEXORA_TUNNEL_ALLOW_ROOT_PASSWORD=0
NEXORA_TUNNEL_WEBMIN_PUBLIC=0
EOF
cat > "$NEXORA_TUNNEL_SECRETS_FILE" <<'EOF'
NEXORA_TUNNEL_TELEGRAM_CHAT_ID=""
NEXORA_TUNNEL_TELEGRAM_BOT_TOKEN=""
EOF

bash "$ROOT/install.sh" install --non-interactive --modules=ssh,xray --dry-run --no-reboot
printf 'installer dry-run: ok\n'
