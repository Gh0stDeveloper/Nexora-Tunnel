# Actualización automática del panel

Menú principal → **[11] Actualizar panel**. Sin prompts: al elegirla
empieza sola y muestra el progreso en 5 pasos.

## Qué hace

1. **Respaldo previo** en `/root/backup-pre-update/` (`/etc/xray`,
   `/etc/nexora-tunnel`, `/opt/nexora-tunnel`).
2. **Descarga `main`** de `Gh0stDeveloper/Nexora-Tunnel`: resuelve el
   commit actual de `main` por la API de GitHub, descarga el tarball
   de ese commit exacto y lo instala fijado por commit con su
   SHA-256 (el mismo mecanismo `beta-install.sh` usado en las
   actualizaciones manuales; la integridad descansa en TLS + API de
   GitHub, igual que hasta ahora).
3. **Instala sin preguntar**: dominio y nameserver actuales se leen de
   la configuración existente, SlipStream se omite, el obfs actual se
   conserva. Si WireGuard aborta porque la interfaz ya existe, se
   detiene y se reintenta una vez.
4. **Restaura las cuentas Xray** desde el respaldo (el instalador
   regenera la configuración) y reinicia Xray.
5. **Verifica salud**: Xray activo, configuración válida y menú
   presente. Si algo falla, **revierte automáticamente** al respaldo,
   reinicia los servicios principales y deja el detalle en
   `/root/nexora-self-update.log`.

Se conservan: cuentas/clientes, dominio, nameserver, certificado,
claves Reality y obfs. La contraseña UDP puede regenerarse en la
reinstalación (como en las actualizaciones manuales anteriores); el
valor vigente queda en el menú/log.

## Primera actualización tras fusionar a main

La rama de trabajo está por delante de `main` sin divergencia
(`main` es ancestro), así que la fusión es limpia. Tras fusionar,
la primera vez que se elija [11] el panel descarga ese mismo código
desde `main` y lo reinstala encima: no cambia de versión funcional,
solo queda ya apuntando a `main` para las siguientes.

Las instalaciones beta actuales guardan su estado en
`/etc/nexora-tunnel/beta-state.env` (versión, commit, fecha). La
actualización lo reescribe con el commit de `main` instalado; no se
pierde configuración porque el respaldo y la restauración de cuentas
ocurren igual. El actualizador firmado por manifiesto
(`nexora-tunnel-update`, canales stable/testing) sigue existiendo
para releases; la opción [11] es la vía directa desde `main`.
