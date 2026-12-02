# MENU CREATION - FULL AND UNCOMPRESSED
# El menú generado lleva el marcador de versión "# nexora-tunnel-version:
# X.Y.Z" (leído por lib/versions.sh para detectar la versión del menú
# instalado). Al subir VERSION, actualiza el marcador en la misma
# revisión: el saneador (scripts/prepare-legacy-runtime.sh) no casa esta
# línea, pero CI verifica que coincida con VERSION (tests/unit/test-migrate.sh).
mkdir -p /usr/local/bin
cp "$NEXORA_TUNNEL_PACKAGE_ROOT/legacy/menu/menu.sh" /usr/local/bin/menu

sed -i "s|DOMAIN_PLACEHOLDER|$DOMAIN|g" /usr/local/bin/menu
chmod +x /usr/local/bin/menu
cp /usr/local/bin/menu /usr/bin/menu
cp /usr/local/bin/menu /usr/bin/Menu

