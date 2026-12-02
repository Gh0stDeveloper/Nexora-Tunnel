#!/usr/bin/env bash

if [[ -r "$NEXORA_TUNNEL_ROOT/lib/install-runtime.sh" ]]; then
  # shellcheck disable=SC1091
  source "$NEXORA_TUNNEL_ROOT/lib/install-runtime.sh"
else
  die "Falta el runtime de instalación: $NEXORA_TUNNEL_ROOT/lib/install-runtime.sh"
fi

if [[ -r "$NEXORA_TUNNEL_ROOT/lib/install-runtime-guards.sh" ]]; then
  # shellcheck disable=SC1091
  source "$NEXORA_TUNNEL_ROOT/lib/install-runtime-guards.sh"
else
  die "Faltan las guardas del runtime: $NEXORA_TUNNEL_ROOT/lib/install-runtime-guards.sh"
fi

if [[ -r "$NEXORA_TUNNEL_ROOT/lib/network-policy.sh" ]]; then
  # shellcheck disable=SC1091
  source "$NEXORA_TUNNEL_ROOT/lib/network-policy.sh"
else
  die "Falta la política de red: $NEXORA_TUNNEL_ROOT/lib/network-policy.sh"
fi

# Fase 1: registro de versiones instaladas (lib/versions.sh). Carga
# defensiva: install_framework solo lo usa si está disponible.
if [[ -r "$NEXORA_TUNNEL_ROOT/lib/versions.sh" ]] && ! declare -F record_installed_version >/dev/null 2>&1; then
  # shellcheck disable=SC1091
  source "$NEXORA_TUNNEL_ROOT/lib/versions.sh"
fi

install_framework() {
  local source_root="$NEXORA_TUNNEL_ROOT"
  ensure_dir 755 /usr/local/bin
  ensure_dir 700 "$NEXORA_TUNNEL_ETC"
  ensure_dir 700 "$NEXORA_TUNNEL_STATE"
  ensure_dir 750 "$NEXORA_TUNNEL_LOG_DIR"
  ensure_dir 700 /var/backups/nexora-tunnel

  if [[ "$source_root" != "$NEXORA_TUNNEL_INSTALL_DIR" ]]; then
    backup_path "$NEXORA_TUNNEL_INSTALL_DIR"
    if [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]]; then
      log_dry "copiar framework a $NEXORA_TUNNEL_INSTALL_DIR"
    else
      rm -rf "$NEXORA_TUNNEL_INSTALL_DIR"
      install -d -m 755 "$NEXORA_TUNNEL_INSTALL_DIR"
      tar -C "$source_root" --exclude=.git --exclude='*.log' --exclude=dist -cf - . | tar -C "$NEXORA_TUNNEL_INSTALL_DIR" -xf -
      find "$NEXORA_TUNNEL_INSTALL_DIR" -type d -exec chmod 755 {} +
      find "$NEXORA_TUNNEL_INSTALL_DIR" -type f -name '*.sh' -exec chmod 644 {} +
      chmod 755 \
        "$NEXORA_TUNNEL_INSTALL_DIR/install.sh" \
        "$NEXORA_TUNNEL_INSTALL_DIR/beta-install.sh" \
        "$NEXORA_TUNNEL_INSTALL_DIR"/bin/* \
        "$NEXORA_TUNNEL_INSTALL_DIR"/scripts/*.sh \
        "$NEXORA_TUNNEL_INSTALL_DIR/legacy/install-all.sh"
    fi
  fi

  local command
  for command in \
    nexora-tunnel nexora-tunnel-doctor nexora-tunnel-account nexora-tunnel-backup nexora-tunnel-update \
    nexora-tunnel-health nexora-tunnel-nat nexora-tunnel-slipstream-compat; do
    [[ -f "$NEXORA_TUNNEL_INSTALL_DIR/bin/$command" || "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] || continue
    backup_path "/usr/local/bin/$command"
    if [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]]; then
      log_dry "enlazar /usr/local/bin/$command"
    else
      ln -sfn "$NEXORA_TUNNEL_INSTALL_DIR/bin/$command" "/usr/local/bin/$command"
    fi
  done

  if [[ ! -f "$NEXORA_TUNNEL_CONFIG_FILE" ]]; then
    if [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]]; then
      log_dry "instalar ejemplo en $NEXORA_TUNNEL_CONFIG_FILE con modo 600"
    elif [[ -f "$NEXORA_TUNNEL_INSTALL_DIR/config/nexora-tunnel.env.example" ]]; then
      install -m 600 "$NEXORA_TUNNEL_INSTALL_DIR/config/nexora-tunnel.env.example" "$NEXORA_TUNNEL_CONFIG_FILE"
    fi
  fi
  if [[ ! -f "$NEXORA_TUNNEL_SECRETS_FILE" ]]; then
    if [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]]; then
      log_dry "instalar ejemplo en $NEXORA_TUNNEL_SECRETS_FILE con modo 600"
    elif [[ -f "$NEXORA_TUNNEL_INSTALL_DIR/config/secrets.env.example" ]]; then
      install -m 600 "$NEXORA_TUNNEL_INSTALL_DIR/config/secrets.env.example" "$NEXORA_TUNNEL_SECRETS_FILE"
    fi
  fi

  write_file "$NEXORA_TUNNEL_ETC/release.env" 600 <<EOF
NEXORA_TUNNEL_VERSION=$(printf '%q' "$NEXORA_TUNNEL_VERSION")
NEXORA_TUNNEL_RELEASE_CHANNEL=$(printf '%q' "$NEXORA_TUNNEL_RELEASE_CHANNEL")
NEXORA_TUNNEL_INSTALLED_AT=$(printf '%q' "$(date -u +%Y-%m-%dT%H:%M:%SZ)")
NEXORA_TUNNEL_SOURCE_SHA=$(printf '%q' "${NEXORA_TUNNEL_BETA_SOURCE_SHA:-${GITHUB_SHA:-unknown}}")
EOF

  write_file /etc/logrotate.d/nexora-tunnel 644 <<'EOF'
/var/log/nexora-tunnel/*.log /var/log/nexora-tunnel/*.txt {
    daily
    rotate 14
    compress
    delaycompress
    missingok
    notifempty
    copytruncate
    su root root
    create 0640 root root
}
EOF

  install_systemd_unit nexora-tunnel-health.service 644 <<'EOF'
[Unit]
Description=Nexora Tunnel health audit
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/bin/nexora-tunnel-health
User=root
NoNewPrivileges=true
PrivateTmp=true
ProtectHome=true
ProtectSystem=full
ProtectKernelTunables=true
ProtectKernelModules=true
ProtectControlGroups=true
RestrictSUIDSGID=true
LockPersonality=true
ReadOnlyPaths=/opt/nexora-tunnel /etc/nexora-tunnel
ReadWritePaths=/var/log/nexora-tunnel /var/lib/nexora-tunnel
EOF
  install_systemd_unit nexora-tunnel-health.timer 644 <<'EOF'
[Unit]
Description=Run Nexora Tunnel health audit periodically

[Timer]
OnBootSec=3min
OnUnitActiveSec=5min
RandomizedDelaySec=30s
Persistent=true

[Install]
WantedBy=timers.target
EOF
  safe_restart_service nexora-tunnel-health.timer

  # Fase 1: registrar la versión del framework instalada. Si no se puede
  # registrar, se avisa y la instalación NO falla por esto.
  if declare -F record_installed_version >/dev/null 2>&1; then
    record_installed_version framework "${NEXORA_TUNNEL_VERSION:-development}" "" "install" \
      || log_warn "No se pudo registrar la versión del framework."
  fi
}
