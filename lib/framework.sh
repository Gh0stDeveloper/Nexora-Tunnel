#!/usr/bin/env bash

if [[ -r "$HEXTUNNEL_ROOT/lib/install-runtime.sh" ]]; then
  # shellcheck disable=SC1091
  source "$HEXTUNNEL_ROOT/lib/install-runtime.sh"
else
  die "Falta el runtime de instalación: $HEXTUNNEL_ROOT/lib/install-runtime.sh"
fi

if [[ -r "$HEXTUNNEL_ROOT/lib/install-runtime-guards.sh" ]]; then
  # shellcheck disable=SC1091
  source "$HEXTUNNEL_ROOT/lib/install-runtime-guards.sh"
else
  die "Faltan las guardas del runtime: $HEXTUNNEL_ROOT/lib/install-runtime-guards.sh"
fi

if [[ -r "$HEXTUNNEL_ROOT/lib/network-policy.sh" ]]; then
  # shellcheck disable=SC1091
  source "$HEXTUNNEL_ROOT/lib/network-policy.sh"
else
  die "Falta la política de red: $HEXTUNNEL_ROOT/lib/network-policy.sh"
fi

# Fase 1: registro de versiones instaladas (lib/versions.sh). Carga
# defensiva: install_framework solo lo usa si está disponible.
if [[ -r "$HEXTUNNEL_ROOT/lib/versions.sh" ]] && ! declare -F record_installed_version >/dev/null 2>&1; then
  # shellcheck disable=SC1091
  source "$HEXTUNNEL_ROOT/lib/versions.sh"
fi

install_framework() {
  local source_root="$HEXTUNNEL_ROOT"
  ensure_dir 755 /usr/local/bin
  ensure_dir 700 "$HEXTUNNEL_ETC"
  ensure_dir 700 "$HEXTUNNEL_STATE"
  ensure_dir 750 "$HEXTUNNEL_LOG_DIR"
  ensure_dir 700 /var/backups/hextunnel

  if [[ "$source_root" != "$HEXTUNNEL_INSTALL_DIR" ]]; then
    backup_path "$HEXTUNNEL_INSTALL_DIR"
    if [[ "${HEXTUNNEL_DRY_RUN:-0}" == 1 ]]; then
      log_dry "copiar framework a $HEXTUNNEL_INSTALL_DIR"
    else
      rm -rf "$HEXTUNNEL_INSTALL_DIR"
      install -d -m 755 "$HEXTUNNEL_INSTALL_DIR"
      tar -C "$source_root" --exclude=.git --exclude='*.log' --exclude=dist -cf - . | tar -C "$HEXTUNNEL_INSTALL_DIR" -xf -
      find "$HEXTUNNEL_INSTALL_DIR" -type d -exec chmod 755 {} +
      find "$HEXTUNNEL_INSTALL_DIR" -type f -name '*.sh' -exec chmod 644 {} +
      chmod 755 \
        "$HEXTUNNEL_INSTALL_DIR/install.sh" \
        "$HEXTUNNEL_INSTALL_DIR/beta-install.sh" \
        "$HEXTUNNEL_INSTALL_DIR"/bin/* \
        "$HEXTUNNEL_INSTALL_DIR"/scripts/*.sh \
        "$HEXTUNNEL_INSTALL_DIR/legacy/install-all.sh"
    fi
  fi

  local command
  for command in \
    hextunnel hextunnel-doctor hextunnel-account hextunnel-backup hextunnel-update \
    hextunnel-health hextunnel-nat hextunnel-slipstream-compat; do
    [[ -f "$HEXTUNNEL_INSTALL_DIR/bin/$command" || "${HEXTUNNEL_DRY_RUN:-0}" == 1 ]] || continue
    backup_path "/usr/local/bin/$command"
    if [[ "${HEXTUNNEL_DRY_RUN:-0}" == 1 ]]; then
      log_dry "enlazar /usr/local/bin/$command"
    else
      ln -sfn "$HEXTUNNEL_INSTALL_DIR/bin/$command" "/usr/local/bin/$command"
    fi
  done

  if [[ ! -f "$HEXTUNNEL_CONFIG_FILE" ]]; then
    if [[ "${HEXTUNNEL_DRY_RUN:-0}" == 1 ]]; then
      log_dry "instalar ejemplo en $HEXTUNNEL_CONFIG_FILE con modo 600"
    elif [[ -f "$HEXTUNNEL_INSTALL_DIR/config/hextunnel.env.example" ]]; then
      install -m 600 "$HEXTUNNEL_INSTALL_DIR/config/hextunnel.env.example" "$HEXTUNNEL_CONFIG_FILE"
    fi
  fi
  if [[ ! -f "$HEXTUNNEL_SECRETS_FILE" ]]; then
    if [[ "${HEXTUNNEL_DRY_RUN:-0}" == 1 ]]; then
      log_dry "instalar ejemplo en $HEXTUNNEL_SECRETS_FILE con modo 600"
    elif [[ -f "$HEXTUNNEL_INSTALL_DIR/config/secrets.env.example" ]]; then
      install -m 600 "$HEXTUNNEL_INSTALL_DIR/config/secrets.env.example" "$HEXTUNNEL_SECRETS_FILE"
    fi
  fi

  write_file "$HEXTUNNEL_ETC/release.env" 600 <<EOF
HEXTUNNEL_VERSION=$(printf '%q' "$HEXTUNNEL_VERSION")
HEXTUNNEL_RELEASE_CHANNEL=$(printf '%q' "$HEXTUNNEL_RELEASE_CHANNEL")
HEXTUNNEL_INSTALLED_AT=$(printf '%q' "$(date -u +%Y-%m-%dT%H:%M:%SZ)")
HEXTUNNEL_SOURCE_SHA=$(printf '%q' "${HEXTUNNEL_BETA_SOURCE_SHA:-${GITHUB_SHA:-unknown}}")
EOF

  write_file /etc/logrotate.d/hextunnel 644 <<'EOF'
/var/log/hextunnel/*.log /var/log/hextunnel/*.txt {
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

  install_systemd_unit hextunnel-health.service 644 <<'EOF'
[Unit]
Description=Nexora Tunnel health audit
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/bin/hextunnel-health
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
ReadOnlyPaths=/opt/hextunnel /etc/hextunnel
ReadWritePaths=/var/log/hextunnel /var/lib/hextunnel
EOF
  install_systemd_unit hextunnel-health.timer 644 <<'EOF'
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
  safe_restart_service hextunnel-health.timer

  # Fase 1: registrar la versión del framework instalada. Si no se puede
  # registrar, se avisa y la instalación NO falla por esto.
  if declare -F record_installed_version >/dev/null 2>&1; then
    record_installed_version framework "${HEXTUNNEL_VERSION:-development}" "" "install" \
      || log_warn "No se pudo registrar la versión del framework."
  fi
}
