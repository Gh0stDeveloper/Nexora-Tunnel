#!/usr/bin/env bash

NEXORA_TUNNEL_UPDATE_CHANNEL="${NEXORA_TUNNEL_UPDATE_CHANNEL:-stable}"
NEXORA_TUNNEL_UPDATE_PUBLIC_KEY="${NEXORA_TUNNEL_UPDATE_PUBLIC_KEY:-/etc/nexora-tunnel/update-public.pem}"
# MEN-H7: URL estable del manifiesto firmado. Apunta al manifest.json del
# último release NO preliminar en GitHub (releases/latest/download). Es el
# mismo literal que en config/nexora-tunnel.env.example, en el actualizador que
# genera bin/nexora-tunnel-install-license-runtime y en
# scripts/build-update-manifest.sh: si cambia, cambia en los cuatro sitios.
# Sin un release publicado, la URL responde 404 y la actualización falla
# cerrada; publica primero con .github/workflows/publish-update-manifest.yml.
NEXORA_TUNNEL_STABLE_MANIFEST_URL="${NEXORA_TUNNEL_STABLE_MANIFEST_URL:-https://github.com/Gh0stDeveloper/Nexora-Tunnel/releases/latest/download/manifest.json}"
NEXORA_TUNNEL_TESTING_MANIFEST_URL="${NEXORA_TUNNEL_TESTING_MANIFEST_URL:-}"
UPDATE_ARTIFACT_SHA256=""

update_manifest_url() {
  case "$NEXORA_TUNNEL_UPDATE_CHANNEL" in
    stable) printf '%s' "$NEXORA_TUNNEL_STABLE_MANIFEST_URL" ;;
    testing) printf '%s' "$NEXORA_TUNNEL_TESTING_MANIFEST_URL" ;;
    *) die "Canal de actualización inválido: $NEXORA_TUNNEL_UPDATE_CHANNEL" ;;
  esac
}

update_validate_url() {
  local url="$1"
  if [[ "$url" == https://* ]]; then
    return 0
  fi
  if [[ "${NEXORA_TUNNEL_UPDATE_ALLOW_HTTP_LOOPBACK:-0}" == 1 \
    && "$url" =~ ^http://(127\.0\.0\.1|localhost)(:[0-9]+)?/ ]]; then
    return 0
  fi
  die "La actualización exige HTTPS; solo CI puede habilitar HTTP loopback."
}

update_validate_public_key() {
  [[ -s "$NEXORA_TUNNEL_UPDATE_PUBLIC_KEY" ]] || die "Falta la clave pública de actualización: $NEXORA_TUNNEL_UPDATE_PUBLIC_KEY"
  validate_private_env_file "$NEXORA_TUNNEL_UPDATE_PUBLIC_KEY"
  openssl pkey -pubin -in "$NEXORA_TUNNEL_UPDATE_PUBLIC_KEY" -noout >/dev/null 2>&1 \
    || die "La clave pública de actualización no es válida."
}

update_validate_manifest_schema() {
  local manifest="$1" channel
  # Fase 2: los artefactos son OPCIONALES por componente (ssh, webmin y
  # menú no tienen artefacto; badvpn y slipstream llevan `ref` en su
  # lugar). Antes se exigía `.artifacts` como objeto en TODOS los
  # componentes, así que un manifiesto por componente válido era
  # rechazado. El cambio es solo ese: cuando no hay artefactos no hay
  # nada que validar; cuando los hay, cada uno sigue exigiendo URL no
  # vacía y SHA-256. `ref`, cuando existe, debe ser una cadena.
  # (Fase 3: la relajación del validador es la misma; se conserva la
  # versión de la Fase 2, que además exige `ref` cadena.)
  jq -e '
    type == "object"
    and (.channel | type == "string")
    and (.released_at | type == "string")
    and (.components | type == "object")
    and all(.components[];
      (.version | type == "string" and length > 0)
      and ((.artifacts // {}) | type == "object")
      and all((.artifacts // [])[];
        (.url | type == "string" and length > 0)
        and (.sha256 | type == "string" and test("^[A-Fa-f0-9]{64}$"))
      )
      and ((.ref // "") | type == "string")
    )
  ' "$manifest" >/dev/null || die "El manifiesto firmado no cumple el esquema requerido."
  channel="$(jq -r '.channel' "$manifest")"
  [[ "$channel" == "$NEXORA_TUNNEL_UPDATE_CHANNEL" ]] \
    || die "El manifiesto pertenece al canal $channel, no a $NEXORA_TUNNEL_UPDATE_CHANNEL."
}

update_fetch_verified_manifest() {
  local directory="$1" url saved_dry_run
  url="$(update_manifest_url)"
  [[ -n "$url" ]] || die "Configura la URL del manifiesto para el canal $NEXORA_TUNNEL_UPDATE_CHANNEL."
  update_validate_url "$url"
  update_validate_public_key
  # La descarga del manifiesto es solo lectura (directorio temporal) y
  # debe ocurrir TAMBIÉN en dry-run: sin ella, update_component no puede
  # leer la versión y muere con "Componente desconocido" (la ruta
  # individual `apply <componente> --dry-run` y `check --dry-run`
  # estaban rotas para todos los componentes; el orquestador ya
  # descargaba así, con NEXORA_TUNNEL_DRY_RUN=0 temporal). La firma se
  # sigue omitiendo en dry-run (return de más abajo).
  saved_dry_run="${NEXORA_TUNNEL_DRY_RUN:-0}"
  NEXORA_TUNNEL_DRY_RUN=0
  export NEXORA_TUNNEL_DRY_RUN
  run_cmd curl -fL --retry 3 --connect-timeout 10 -o "$directory/manifest.json" "$url"
  run_cmd curl -fL --retry 3 --connect-timeout 10 -o "$directory/manifest.sig" "${url}.sig"
  NEXORA_TUNNEL_DRY_RUN="$saved_dry_run"
  export NEXORA_TUNNEL_DRY_RUN
  [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] && return 0
  # MEN-H7: la firma se verifica ANTES de descargar o ejecutar ningún
  # artefacto. Un manifiesto o una firma vacíos (descarga truncada) también
  # se rechazan aquí, nunca se aceptan como "sin firma".
  [[ -s "$directory/manifest.json" && -s "$directory/manifest.sig" ]] \
    || die "El manifiesto o su firma llegaron vacíos."
  openssl dgst -sha256 -verify "$NEXORA_TUNNEL_UPDATE_PUBLIC_KEY" \
    -signature "$directory/manifest.sig" "$directory/manifest.json" >/dev/null \
    || die "La firma del manifiesto de actualización no es válida."
  jq empty "$directory/manifest.json" >/dev/null || die "El manifiesto no es JSON válido."
  update_validate_manifest_schema "$directory/manifest.json"
}

update_manifest_component_name() {
  case "$1" in
    hysteria) printf 'sing-box' ;;
    *) printf '%s' "$1" ;;
  esac
}

update_manifest_artifact_fields() {
  local manifest="$1" component="$2" arch
  arch="${NEXORA_TUNNEL_ARCH:-$(normalize_architecture)}"
  jq -r --arg component "$(update_manifest_component_name "$component")" --arg arch "$arch" '
    (.components[$component].artifacts[$arch] // .components[$component].artifacts.all // empty)
    | [.url, .sha256] | @tsv
  ' "$manifest"
}

update_download_artifact() {
  local manifest="$1" component="$2" destination="$3" fields url expected actual
  fields="$(update_manifest_artifact_fields "$manifest" "$component")"
  IFS=$'\t' read -r url expected <<< "$fields"
  [[ -n "$url" && "$expected" =~ ^[A-Fa-f0-9]{64}$ ]] \
    || die "El manifiesto no contiene $component para ${NEXORA_TUNNEL_ARCH:-$(normalize_architecture)}."
  # Fase 3: si el orquestador ya descargó y verificó este artefacto en la
  # fase de prefetch, se reutiliza la copia (se re-verifica su SHA aquí).
  if [[ -n "${NEXORA_TUNNEL_UPDATE_PREFETCH_DIR:-}" && -s "$NEXORA_TUNNEL_UPDATE_PREFETCH_DIR/$component" ]]; then
    actual="$(sha256sum "$NEXORA_TUNNEL_UPDATE_PREFETCH_DIR/$component" | awk '{print tolower($1)}')"
    if [[ "$actual" == "${expected,,}" ]]; then
      UPDATE_ARTIFACT_SHA256="${expected,,}"
      install -d -m 700 "$(dirname "$destination")"
      cp -f "$NEXORA_TUNNEL_UPDATE_PREFETCH_DIR/$component" "$destination"
      log_debug "Artefacto reutilizado desde el prefetch verificado: $component"
      return 0
    fi
    log_warn "El prefetch de $component no coincide con el manifiesto; se descarga de nuevo."
  fi
  update_validate_url "$url"
  run_cmd curl -fL --retry 3 --connect-timeout 10 -o "$destination" "$url"
  UPDATE_ARTIFACT_SHA256="${expected,,}"
  [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] && return 0
  actual="$(sha256sum "$destination" | awk '{print tolower($1)}')"
  [[ "$actual" == "$UPDATE_ARTIFACT_SHA256" ]] \
    || die "El SHA-256 del componente $component no coincide."
}

update_validate_archive_paths() {
  local archive="$1" entry
  while IFS= read -r entry; do
    [[ -n "$entry" ]] || continue
    [[ "$entry" != /* && "$entry" != ../* && "$entry" != */../* && "$entry" != *'/..' ]] \
      || die "El archivo de actualización contiene una ruta insegura: $entry"
  done < <(tar -tzf "$archive")
}

# INF-M7: equivalente de update_validate_archive_paths para archivos .zip
# (el Xray se distribuye como zip). Se ejecuta antes de cualquier unzip.
update_validate_zip_paths() {
  local archive="$1" entry listing
  command_exists zipinfo || die "zipinfo es obligatorio para validar el archivo de actualización."
  listing="$(zipinfo -1 "$archive")" || die "No se pudo listar el archivo de actualización."
  while IFS= read -r entry; do
    [[ -n "$entry" ]] || continue
    [[ "$entry" != /* && "$entry" != ../* && "$entry" != */../* && "$entry" != *'/..' ]] \
      || die "El archivo de actualización contiene una ruta insegura: $entry"
  done <<< "$listing"
}

update_install_xray_archive() {
  local archive="$1" expected="$2" work actual
  work="$(mktemp -d /tmp/nexora-tunnel-update-xray.XXXXXX)"
  actual="$(sha256sum "$archive" | awk '{print tolower($1)}')"
  [[ "$actual" == "${expected,,}" ]] || { rm -rf "$work"; die "El archivo Xray cambió después de verificarse."; }
  # INF-M7: validar las rutas del zip antes de extraerlo (zip-slip).
  update_validate_zip_paths "$archive"
  unzip -q "$archive" -d "$work"
  [[ -x "$work/xray" || -f "$work/xray" ]] || { rm -rf "$work"; die "El artefacto firmado de Xray no contiene el binario."; }
  backup_paths /usr/local/bin/xray /usr/local/share/xray/geoip.dat /usr/local/share/xray/geosite.dat
  install -d -m 755 /usr/local/share/xray
  install -m 755 "$work/xray" /usr/local/bin/xray.new
  [[ -f "$work/geoip.dat" ]] && install -m 644 "$work/geoip.dat" /usr/local/share/xray/geoip.dat
  [[ -f "$work/geosite.dat" ]] && install -m 644 "$work/geosite.dat" /usr/local/share/xray/geosite.dat
  if [[ -s /etc/xray/config.json ]]; then
    /usr/local/bin/xray.new run -test -config /etc/xray/config.json \
      || { rm -f /usr/local/bin/xray.new; rm -rf "$work"; die "El Xray firmado rechazó la configuración actual."; }
  fi
  mv -f /usr/local/bin/xray.new /usr/local/bin/xray
  rm -rf "$work"
}

update_install_hysteria2_binary() {
  local artifact="$1" expected="$2" actual
  actual="$(sha256sum "$artifact" | awk '{print tolower($1)}')"
  [[ "$actual" == "${expected,,}" ]] || die "El binario Hysteria 2 cambió después de verificarse."
  backup_path /usr/local/bin/hysteria2
  install -m 755 "$artifact" /usr/local/bin/hysteria2.new
  /usr/local/bin/hysteria2.new version >/dev/null 2>&1 \
    || { rm -f /usr/local/bin/hysteria2.new; die "El artefacto firmado de Hysteria 2 no es ejecutable."; }
  mv -f /usr/local/bin/hysteria2.new /usr/local/bin/hysteria2
}

update_install_zivpn_binary() {
  local artifact="$1" expected="$2" actual
  actual="$(sha256sum "$artifact" | awk '{print tolower($1)}')"
  [[ "$actual" == "${expected,,}" ]] || die "El binario ZiVPN cambió después de verificarse."
  backup_path /usr/local/bin/zivpn
  install -m 755 "$artifact" /usr/local/bin/zivpn.new
  /usr/local/bin/zivpn.new --help >/dev/null 2>&1 \
    || /usr/local/bin/zivpn.new version >/dev/null 2>&1 \
    || { rm -f /usr/local/bin/zivpn.new; die "El artefacto firmado de ZiVPN no es ejecutable."; }
  mv -f /usr/local/bin/zivpn.new /usr/local/bin/zivpn
}

# INF-M5: instaladores de actualización para los módulos que no tenían ruta.
# Todos reutilizan el patrón manifiesto firmado + SHA-256 (el artefacto ya se
# verificó al descargarlo con update_download_artifact; aquí se re-comprueba
# antes de instalar y se valida la configuración actual con el binario nuevo
# antes de sustituir el viejo, como hacen los handlers de Xray/Hysteria 2).

update_install_hysteria_singbox() {
  local artifact="$1" expected="$2" actual work root binary
  actual="$(sha256sum "$artifact" | awk '{print tolower($1)}')"
  [[ "$actual" == "${expected,,}" ]] || die "El paquete Sing-box cambió después de verificarse."
  work="$(mktemp -d /tmp/nexora-tunnel-update-singbox.XXXXXX)"
  dpkg-deb -x "$artifact" "$work/root"
  binary="$(find "$work/root" -type f -path '*/bin/sing-box' | head -n1)"
  [[ -n "$binary" && -f "$binary" ]] || { rm -rf "$work"; die "El paquete firmado de Sing-box no contiene el binario."; }
  backup_path /usr/local/bin/sing-box-nexora-tunnel
  install -m 755 "$binary" /usr/local/bin/sing-box-nexora-tunnel.new
  if [[ -s /etc/hysteria1/config.json ]]; then
    /usr/local/bin/sing-box-nexora-tunnel.new check -c /etc/hysteria1/config.json \
      || { rm -f /usr/local/bin/sing-box-nexora-tunnel.new; rm -rf "$work"; die "La versión Sing-box rechazó la configuración Hysteria v1."; }
  fi
  mv -f /usr/local/bin/sing-box-nexora-tunnel.new /usr/local/bin/sing-box-nexora-tunnel
  rm -rf "$work"
}

update_install_slowdns_binary() {
  local artifact="$1" expected="$2" actual
  actual="$(sha256sum "$artifact" | awk '{print tolower($1)}')"
  [[ "$actual" == "${expected,,}" ]] || die "El binario SlowDNS cambió después de verificarse."
  backup_path /usr/local/bin/sldns-server
  install -m 755 "$artifact" /usr/local/bin/sldns-server.new
  [[ -x /usr/local/bin/sldns-server.new ]] \
    || { rm -f /usr/local/bin/sldns-server.new; die "El artefacto firmado de SlowDNS no es ejecutable."; }
  mv -f /usr/local/bin/sldns-server.new /usr/local/bin/sldns-server
}

update_install_udp_custom_binary() {
  local artifact="$1" expected="$2" actual
  actual="$(sha256sum "$artifact" | awk '{print tolower($1)}')"
  [[ "$actual" == "${expected,,}" ]] || die "El binario UDP Custom cambió después de verificarse."
  backup_path /usr/local/bin/udp-custom
  install -m 755 "$artifact" /usr/local/bin/udp-custom.new
  [[ -x /usr/local/bin/udp-custom.new ]] \
    || { rm -f /usr/local/bin/udp-custom.new; die "El artefacto firmado de UDP Custom no es ejecutable."; }
  mv -f /usr/local/bin/udp-custom.new /usr/local/bin/udp-custom
}

# INF-M5: SSH se actualiza con una re-ejecución que preserva la configuración
# y las cuentas: reinstala paquetes, reescribe los mismos drop-ins y unidades
# y reinicia los servicios. No toca cuentas ni claves.
update_ssh_config_preserving() {
  ssh_install
  ssh_validate
}

# INF-M5: Webmin se actualiza por APT desde su repositorio firmado. La
# actualización del paquete conserva /etc/webmin; después se verifica que
# TLS siga habilitado y que el servicio responda.
update_webmin_via_apt() {
  run_cmd apt-get update
  run_cmd apt-get install -y --only-upgrade webmin
  safe_restart_service webmin "perl -c /usr/share/webmin/miniserv.pl >/dev/null && grep -q '^ssl=1$' /etc/webmin/miniserv.conf"
  webmin_validate
}

# INF-M5: SlipStream se actualiza re-ejecutando su instalador con el dominio
# y el nameserver que ya están instalados (leídos de dnsdist y del entorno de
# SlowDNS). Es una reconstrucción completa desde el commit fijado — lenta pero
# preserva certificados, claves y reset-seed — y no requiere artefactos
# precompilados en el manifiesto. Si no se pueden recuperar dominio y NS, la
# actualización se niega y el módulo queda como reinstall-only.
update_slipstream_config_preserving() {
  local domain slowdns_ns
  domain="$(grep -Eo "slipstreamSuffixes:add\(newDNSName\('[^']+'\)\)" /etc/dnsdist/dnsdist.conf 2>/dev/null \
    | sed -E "s/.*newDNSName\('([^']+)'\).*/\1/" | head -n1)"
  slowdns_ns="$(awk -F= '$1=="SLOWDNS_NS" {print $2; exit}' /etc/default/nexora-tunnel-slowdns 2>/dev/null)"
  [[ -n "$domain" && -n "$slowdns_ns" ]] \
    || die "No se pudo recuperar el dominio SlipStream y el NS SlowDNS instalados; actualiza SlipStream reinstalando el módulo."
  NEXORA_TUNNEL_SLIPSTREAM_DOMAIN="$domain" NEXORA_TUNNEL_SLOWDNS_NS="$slowdns_ns" \
    NEXORA_TUNNEL_NON_INTERACTIVE=1 slipstream_install
  slipstream_validate
}

update_framework_from_manifest() {
  local manifest="$1" work archive root
  work="$(mktemp -d /tmp/nexora-tunnel-update-framework.XXXXXX)"
  archive="$work/framework.tar.gz"
  update_download_artifact "$manifest" framework "$archive"
  if [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]]; then
    rm -rf "$work"
    return 0
  fi
  update_validate_archive_paths "$archive"
  mkdir -p "$work/unpacked"
  tar -xzf "$archive" -C "$work/unpacked"
  root="$(find "$work/unpacked" -mindepth 1 -maxdepth 1 -type d | head -n1)"
  [[ -n "$root" && -f "$root/install.sh" && -f "$root/lib/common.sh" ]] \
    || { rm -rf "$work"; die "El paquete firmado del framework es inválido."; }
  bash -n "$root/install.sh"
  while IFS= read -r -d '' file; do bash -n "$file"; done < <(find "$root" -type f -name '*.sh' -print0)
  backup_path "$NEXORA_TUNNEL_INSTALL_DIR"
  rm -rf "$NEXORA_TUNNEL_INSTALL_DIR"
  install -d -m 755 "$NEXORA_TUNNEL_INSTALL_DIR"
  tar -C "$root" --exclude=.git -cf - . | tar -C "$NEXORA_TUNNEL_INSTALL_DIR" -xf -
  chmod 755 "$NEXORA_TUNNEL_INSTALL_DIR/install.sh" "$NEXORA_TUNNEL_INSTALL_DIR"/bin/*
  rm -rf "$work"
}

# MEN-H7: verifica que la versión instalada tras ejecutar el instalador
# firmado coincide con la del manifiesto. Si /opt/nexora-tunnel/VERSION no
# existe (instalación antigua sin ese archivo), se avisa y no se bloquea;
# si existe y difiere, la actualización se niega.
update_verify_installed_version() {
  local expected="$1" installed=""
  [[ -n "$expected" ]] || die "El manifiesto firmado no indica la versión esperada."
  if [[ ! -s "${NEXORA_TUNNEL_INSTALL_DIR:-/opt/nexora-tunnel}/VERSION" ]]; then
    log_warn "No se encontró ${NEXORA_TUNNEL_INSTALL_DIR:-/opt/nexora-tunnel}/VERSION; no se pudo verificar la versión instalada."
    return 0
  fi
  installed="$(tr -d '\r\n' < "${NEXORA_TUNNEL_INSTALL_DIR:-/opt/nexora-tunnel}/VERSION")"
  [[ "$installed" == "$expected" ]] \
    || die "La versión instalada ($installed) no coincide con la del manifiesto firmado ($expected)."
  log_success "Versión instalada verificada: $installed"
}

# Fase 3: BadVPN viaja con udp-custom (no tiene artefacto: se compila en la
# caja). Si el manifiesto trae un ref distinto del registrado, se recompila
# con udp_custom_install_badvpn. La recompilación exige el SHA-256 bloqueado
# del fuente (config/component-lock.env) o NEXORA_TUNNEL_ALLOW_UNVERIFIED_
# DOWNLOADS=1; sin él, se avisa y BadVPN queda pendiente (el check lo
# seguirá mostrando como desactualizado) en lugar de compilar sin verificar.
update_badvpn_from_manifest() {
  local manifest="$1" ref installed_ref=""
  ref="$(jq -r '.components.badvpn.ref // .components.badvpn.version // empty' "$manifest" 2>/dev/null || true)"
  [[ -n "$ref" ]] || { log_debug "El manifiesto no publica badvpn; se conserva el instalado."; return 0; }
  if declare -F versions_registry_value >/dev/null 2>&1; then
    installed_ref="$(versions_registry_value badvpn version 2>/dev/null || true)"
  fi
  if [[ "$installed_ref" == "$ref" ]]; then
    log_debug "BadVPN ya está en $ref."
    return 0
  fi
  if ! declare -F udp_custom_install_badvpn >/dev/null 2>&1; then
    log_warn "No se pudo recompilar BadVPN (falta udp_custom_install_badvpn); queda en ${installed_ref:-desconocido}."
    return 0
  fi
  if [[ -z "${NEXORA_TUNNEL_BADVPN_SHA256:-}" && "${NEXORA_TUNNEL_ALLOW_UNVERIFIED_DOWNLOADS:-0}" != 1 ]]; then
    log_warn "BadVPN $ref no se recompila: falta el SHA-256 bloqueado del fuente (config/component-lock.env)."
    return 0
  fi
  log_info "Recompilando BadVPN $ref (ref registrado: ${installed_ref:-ninguno})."
  NEXORA_TUNNEL_BADVPN_REF="$ref" udp_custom_install_badvpn
  safe_restart_service nexora-tunnel-badvpn "test -x /usr/local/libexec/nexora-tunnel-badvpn-udpgw"
}

# Fase 3: registra la versión instalada tras una actualización correcta.
# El nombre de registro es el del componente del manifiesto
# (hysteria -> sing-box). Para ssh/webmin se registra la versión del
# MANIFIESTO (ver el case de abajo), para que el check converja.
# BadVPN se registra con el ref del manifiesto cuando viaja con
# udp-custom. El archivo del registro
# se respalda primero (backup_path) para que un rollback de la transacción
# restaure también la versión registrada anterior. Mejor esfuerzo: devuelve
# 1 si no se pudo registrar (el llamador avisa, la actualización no falla).
update_record_component_version() {
  local component="$1" version="$2" manifest="$3"
  local record_component record_version record_sha badvpn_ref=""
  if declare -F versions_component_for_module >/dev/null 2>&1; then
    record_component="$(versions_component_for_module "$component")"
  else
    record_component="$component"
  fi
  record_version="$version"
  record_sha="${UPDATE_ARTIFACT_SHA256:-}"
  case "$record_component" in
    ssh|webmin)
      # Se registra la versión del MANIFIESTO, no la detectada: para ssh
      # el manifiesto fija FRAMEWORK_VERSION y para webmin el pin; con
      # installed_version registry-first, la detección devolvería el
      # registro VIEJO (p. ej. ssh 1.0.0 tras subir el framework a 1.0.1)
      # y el check nunca convergería. El registro es la autoridad y lo
      # escribe el actualizador con la versión que acaba de aplicar.
      record_sha=""
      ;;
    slipstream)
      record_sha=""
      ;;
  esac
  if declare -F versions_registry_file >/dev/null 2>&1 \
    && declare -F record_installed_version >/dev/null 2>&1; then
    backup_path "$(versions_registry_file "$record_component")" 2>/dev/null || true
    record_installed_version "$record_component" "$record_version" "$record_sha" "update" || return 1
  else
    log_warn "lib/versions.sh no está cargado; no se registra la versión de $component."
    return 1
  fi
  if [[ "$component" == udp-custom ]]; then
    badvpn_ref="$(jq -r '.components.badvpn.ref // .components.badvpn.version // empty' "$manifest" 2>/dev/null || true)"
    if [[ -n "$badvpn_ref" ]]; then
      backup_path "$(versions_registry_file badvpn)" 2>/dev/null || true
      record_installed_version badvpn "$badvpn_ref" "" "update" || return 1
    fi
  fi
  return 0
}

# Fase 5 (split de legacy): regenera el menú instalado desde
# legacy/menu/menu.sh del framework, sin re-ejecutar el instalador
# completo ni reiniciar ningún servicio.
#
# Pasos (PLAN.md §d.3):
#   1. Reproduce el instalador saneado (modo licensed, el de producción)
#      desde el árbol del framework y verifica su SHA-256 contra la
#      versión del manifiesto (LEGACY_RUNTIME_SHA256) ANTES de tocar el
#      menú vivo: si el árbol del framework no corresponde al manifiesto
#      (p. ej. framework sin actualizar), se muere cerrado.
#   2. bash -n del instalador saneado y del menú saneado generado.
#   3. El menú generado debe llevar `# nexora-tunnel-version:
#      <FRAMEWORK_VERSION>`; si no, se aborta sin sustituir.
#   4. backup_path de los tres menús instalados ANTES de tocarlos (el
#      rollback restaura el menú anterior).
#   5. Regenera copiando el menú saneado + sed DOMAIN_PLACEHOLDER +
#      chmod +x + copias a /usr/bin/menu y /usr/bin/Menu (el mismo flujo
#      que legacy/modules/70-menu.sh). El menú actual no lleva el
#      placeholder (lee el dominio en runtime de
#      /etc/nexora-tunnel/deekayvpn/domain.txt), así que el sed es hoy un no-op que se
#      conserva por paridad con el instalador.
#   6. Valida que las funciones de cuentas estén presentes en el menú
#      generado (create_user, delete_user, add_xray, del_xray, list_xray,
#      online_users, add_zivpn, add_hysteria2).
#   7. El registro de versión lo escribe update_component después del
#      éxito (update_record_component_version); en dry-run no se registra.
#   8. Reinicio: ninguno. No se toca Xray ni ningún binario, ni cuentas,
#      límites, DBs ni /etc/nexora-tunnel/deekayvpn/*.
#
# En dry-run las verificaciones (1-3, 6) se ejecutan —solo leen el árbol
# del framework y escriben en un temporal— y la sustitución solo se
# registra con log_dry; no se toca nada instalado.
#
# Overrides para tests (nunca en producción):
#   NEXORA_TUNNEL_MENU_FILE_ALT      ruta de /usr/bin/menu.
#   NEXORA_TUNNEL_MENU_FILE_ALT_CAP  ruta de /usr/bin/Menu.
#   NEXORA_TUNNEL_DOMAIN_FILE        ruta de /etc/nexora-tunnel/deekayvpn/domain.txt.
update_legacy_runtime_menu() {
  local version="$1"
  local root framework_version menu_source installer_source preparer
  local work sane_installer sane_menu generated_menu marker domain
  local primary alt alt_cap actual fn
  root="${NEXORA_TUNNEL_ROOT:-/opt/nexora-tunnel}"
  framework_version="$(versions_env_value FRAMEWORK_VERSION 2>/dev/null || true)"
  [[ -n "$framework_version" ]] || die "No se pudo leer FRAMEWORK_VERSION de versions.env."
  menu_source="$root/legacy/menu/menu.sh"
  installer_source="$root/legacy/install-all.sh"
  preparer="$root/scripts/prepare-legacy-runtime.sh"
  primary="${NEXORA_TUNNEL_MENU_FILE:-/usr/local/bin/menu}"
  alt="${NEXORA_TUNNEL_MENU_FILE_ALT:-/usr/bin/menu}"
  alt_cap="${NEXORA_TUNNEL_MENU_FILE_ALT_CAP:-/usr/bin/Menu}"
  [[ -r "$menu_source" ]] || die "No se encontró el menú del framework: $menu_source"
  [[ -r "$installer_source" ]] || die "No se encontró el instalador legacy: $installer_source"
  [[ -r "$preparer" ]] || die "No se encontró el saneador legacy: $preparer"
  work="$(mktemp -d /tmp/nexora-tunnel-update-legacy-runtime.XXXXXX)"
  sane_installer="$work/install-all.sh"
  sane_menu="$work/menu.sh"
  generated_menu="$work/menu.generated"
  # 1. Reproducir el instalador saneado y verificar su SHA contra la
  # versión publicada ANTES de tocar el menú vivo.
  if ! bash "$preparer" "$installer_source" "$sane_installer" licensed \
    "$menu_source" "$sane_menu" > "$work/sanitizer.log" 2>&1; then
    cat "$work/sanitizer.log" >&2 || true
    rm -rf "$work"
    die "El saneador legacy falló; no se regenera el menú."
  fi
  actual="$(sha256sum "$sane_installer" | awk '{print tolower($1)}')"
  if [[ "$actual" != "${version,,}" ]]; then
    rm -rf "$work"
    die "El instalador saneado del framework ($actual) no coincide con la versión publicada de legacy-runtime ($version); actualiza el framework antes de regenerar el menú."
  fi
  # 2. Sintaxis del instalador saneado y del menú generado.
  bash -n "$sane_installer" || { rm -rf "$work"; die "El instalador saneado no pasó la revisión de sintaxis."; }
  bash -n "$sane_menu" || { rm -rf "$work"; die "El menú generado no pasó la revisión de sintaxis."; }
  # 3. El menú generado debe llevar el marcador de la versión del framework.
  marker="# nexora-tunnel-version: $framework_version"
  grep -Fq "$marker" "$sane_menu" || { rm -rf "$work"; die "El menú generado no lleva el marcador $marker; se aborta sin sustituir."; }
  # 6. Funciones de cuentas presentes en el menú generado.
  for fn in create_user delete_user add_xray del_xray list_xray online_users add_zivpn add_hysteria2; do
    grep -Eq "^${fn}\(\) \{" "$sane_menu" || { rm -rf "$work"; die "El menú generado no trae la función de cuentas $fn; se aborta sin sustituir."; }
  done
  # 4. Respaldo transaccional de los menús instalados ANTES de tocarlos.
  backup_path "$primary"
  backup_path "$alt"
  backup_path "$alt_cap"
  # 5. Regenerar desde el menú saneado (el mismo flujo que 70-menu.sh).
  cp -f "$sane_menu" "$generated_menu"
  domain="$(cat "${NEXORA_TUNNEL_DOMAIN_FILE:-/etc/nexora-tunnel/deekayvpn/domain.txt}" 2>/dev/null || true)"
  if [[ "$domain" =~ ^[A-Za-z0-9.-]+$ ]]; then
    sed -i "s|DOMAIN_PLACEHOLDER|$domain|g" "$generated_menu"
  elif [[ -n "$domain" ]]; then
    log_warn "Dominio instalado con caracteres inesperados; se conserva el menú sin sustituir el placeholder: $domain"
  fi
  chmod +x "$generated_menu"
  bash -n "$generated_menu" || { rm -rf "$work"; die "El menú regenerado no pasó la revisión de sintaxis."; }
  if [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]]; then
    log_dry "regenerar $primary desde $menu_source (menú saneado verificado, $marker)"
    log_dry "copiar $primary a $alt y $alt_cap"
    rm -rf "$work"
    return 0
  fi
  install -d -m 755 "$(dirname "$primary")"
  install -m 755 "$generated_menu" "$primary"
  install -d -m 755 "$(dirname "$alt")"
  install -m 755 "$primary" "$alt"
  install -m 755 "$primary" "$alt_cap"
  # Verificación posterior: el menú instalado pasa bash -n y lleva el marcador.
  bash -n "$primary" || { rm -rf "$work"; die "El menú instalado no pasó la revisión de sintaxis."; }
  grep -Fq "$marker" "$primary" || { rm -rf "$work"; die "El menú instalado no lleva el marcador $marker."; }
  rm -rf "$work"
  log_success "Menú regenerado desde legacy-runtime $version ($marker)"
}

update_component() {
  local component="$1" work manifest version changelog artifact=""
  work="$(mktemp -d /tmp/nexora-tunnel-update.XXXXXX)"
  update_fetch_verified_manifest "$work"
  manifest="$work/manifest.json"
  version="$(jq -r --arg component "$(update_manifest_component_name "$component")" '.components[$component].version // empty' "$manifest")"
  changelog="$(jq -r --arg component "$(update_manifest_component_name "$component")" '.components[$component].changelog // empty' "$manifest")"
  [[ -n "$version" ]] || { rm -rf "$work"; die "Componente desconocido en el manifiesto: $component"; }
  log_info "Actualizando $component a $version"
  [[ -z "$changelog" ]] || log_info "Cambios: $changelog"
  transaction_begin "update-$component-$version"
  trap 'transaction_fail "$?" "$BASH_LINENO" "$BASH_COMMAND"' ERR INT TERM HUP
  case "$component" in
    framework)
      update_framework_from_manifest "$manifest"
      ;;
    legacy-runtime)
      update_legacy_runtime_menu "$version"
      ;;
    xray)
      artifact="$work/xray.zip"
      update_download_artifact "$manifest" xray "$artifact"
      [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] || update_install_xray_archive "$artifact" "$UPDATE_ARTIFACT_SHA256"
      xray_validate
      # Fase 3: con NEXORA_TUNNEL_UPDATE_DEFER_XRAY_RESTART=1 el orquestador
      # difiere el reinicio al final de la corrida (Xray se reinicia el
      # último); sin él, el comportamiento es el de siempre.
      if [[ "${NEXORA_TUNNEL_UPDATE_DEFER_XRAY_RESTART:-0}" == 1 ]]; then
        log_info "Reinicio de Xray diferido al final de la corrida."
      else
        safe_restart_service xray "/usr/local/bin/xray run -test -config /etc/xray/config.json"
      fi
      ;;
    hysteria2)
      artifact="$work/hysteria2"
      update_download_artifact "$manifest" hysteria2 "$artifact"
      [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] || update_install_hysteria2_binary "$artifact" "$UPDATE_ARTIFACT_SHA256"
      hysteria2_validate
      safe_restart_service hysteria2
      ;;
    zivpn)
      artifact="$work/zivpn"
      update_download_artifact "$manifest" zivpn "$artifact"
      [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] || update_install_zivpn_binary "$artifact" "$UPDATE_ARTIFACT_SHA256"
      zivpn_validate
      safe_restart_service zivpn "jq empty /etc/zivpn/config.json"
      ;;
    ssh)
      [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] || update_ssh_config_preserving
      ;;
    hysteria)
      artifact="$work/sing-box.deb"
      update_download_artifact "$manifest" hysteria "$artifact"
      [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] || update_install_hysteria_singbox "$artifact" "$UPDATE_ARTIFACT_SHA256"
      hysteria_validate
      safe_restart_service nexora-tunnel-hysteria "/usr/local/bin/sing-box-nexora-tunnel check -c /etc/hysteria1/config.json"
      ;;
    slowdns)
      artifact="$work/sldns-server"
      update_download_artifact "$manifest" slowdns "$artifact"
      [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] || update_install_slowdns_binary "$artifact" "$UPDATE_ARTIFACT_SHA256"
      slowdns_validate
      safe_restart_service server-sldns "test -s /etc/default/nexora-tunnel-slowdns"
      ;;
    slipstream)
      update_slipstream_config_preserving
      ;;
    udp-custom)
      artifact="$work/udp-custom"
      update_download_artifact "$manifest" udp-custom "$artifact"
      [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] || update_install_udp_custom_binary "$artifact" "$UPDATE_ARTIFACT_SHA256"
      # Fase 3: BadVPN viaja con udp-custom (se compila en la caja; ver
      # update_badvpn_from_manifest). Sin SHA bloqueado no se recompila.
      [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] || update_badvpn_from_manifest "$manifest"
      udp_custom_validate
      safe_restart_service udp-custom "jq empty /etc/udp-custom/config.json"
      ;;
    webmin)
      [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]] || update_webmin_via_apt
      ;;
    # MEN-H7: el artefacto "installer" es el install.sh del release. Ya se
    # descargó con el manifiesto firmado verificado y su SHA-256 comprobado
    # por update_download_artifact; aquí se revisa la sintaxis y se ejecuta
    # como proceso hijo (nunca exec: la transacción debe cerrarse después).
    # El instalador recibe la URL del manifiesto y la versión esperada para
    # que su propia verificación final pueda compararlas. En dry-run no se
    # descarga ni se ejecuta nada.
    installer)
      artifact="$work/installer.sh"
      update_download_artifact "$manifest" installer "$artifact"
      if [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" == 1 ]]; then
        log_info "Dry-run: el instalador firmado no se ejecuta."
      else
        bash -n "$artifact" || die "El instalador firmado no pasó la revisión de sintaxis."
        chmod 700 "$artifact"
        NEXORA_TUNNEL_UPGRADE_MANIFEST_URL="$(update_manifest_url)" \
        NEXORA_TUNNEL_UPGRADE_EXPECTED_VERSION="$version" \
          bash "$artifact" upgrade \
          || die "El instalador firmado terminó con error."
        update_verify_installed_version "$version"
      fi
      ;;
    *)
      die "La actualización individual de $component no está implementada."
      ;;
  esac
  # Fase 3: registrar la versión instalada tras el éxito, antes del commit
  # (el registro queda cubierto por el backup transaccional). Mejor
  # esfuerzo: si no se puede registrar, se avisa y no falla la actualización.
  if [[ "${NEXORA_TUNNEL_DRY_RUN:-0}" != 1 ]]; then
    update_record_component_version "$component" "$version" "$manifest" \
      || log_warn "No se pudo registrar la versión instalada de $component."
  fi
  transaction_commit
  trap - ERR INT TERM HUP
  rm -rf "$work"
  log_success "$component actualizado a $version"
}

update_show_manifest() {
  local work status=0
  work="$(mktemp -d /tmp/nexora-tunnel-update.XXXXXX)"
  if update_fetch_verified_manifest "$work"; then
    jq '{channel, released_at, components: (.components | with_entries(.value |= {version, changelog}))}' "$work/manifest.json"
  else
    status=$?
  fi
  rm -rf "$work"
  return "$status"
}
