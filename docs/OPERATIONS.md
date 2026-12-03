# Operación de Nexora Tunnel

Este documento cubre únicamente el instalador, los módulos VPN, el menú y las herramientas locales. El bot, la API de licencias y el servidor privado se integrarán en una fase posterior.

## Sistemas soportados

- Debian 12.
- Ubuntu 22.04 LTS.
- Ubuntu 24.04 LTS.
- Ubuntu 26.04 LTS.
- Arquitectura amd64/x86_64 y arm64/aarch64 (en ARM64, UDP Custom y NaïveProxy se omiten: no hay binario publicado; SlowDNS se compila desde dnstt).
- systemd obligatorio.

## Requisitos mínimos

- 1 GiB de RAM recomendado; 512 MiB es el mínimo técnico.
- 2 GiB libres recomendados en `/`.
- Acceso root.
- Consola de emergencia del proveedor.
- VPS limpio sin paneles, proxies o VPN preexistentes.

## Antes de instalar

1. Crear un snapshot del VPS.
2. Confirmar acceso por consola web.
3. Mantener abierta la sesión SSH actual.
4. Registrar puertos abiertos por el firewall del proveedor.
5. Ejecutar la verificación no destructiva del paquete beta o release candidate.

## Comandos operativos

```bash
sudo nexora-tunnel version
sudo nexora-tunnel preflight
sudo nexora-tunnel status
sudo nexora-tunnel doctor
sudo nexora-tunnel account --help
sudo nexora-tunnel update check
sudo nexora-tunnel-backup create
```

## Rutina diaria

```bash
sudo systemctl --failed
sudo systemctl status nexora-tunnel-health.timer --no-pager
sudo nexora-tunnel status
```

## Rutina semanal

```bash
sudo nexora-tunnel doctor
sudo nexora-tunnel-backup create
sudo find /var/backups/nexora-tunnel -type f -mtime +30 -delete
```

Los respaldos deben copiarse fuera del VPS. Un respaldo almacenado únicamente en el mismo servidor no protege ante pérdida del VPS.

## Actualizaciones

Las actualizaciones de producción utilizan manifiestos firmados y SHA-256. Hasta que el servidor privado esté disponible, no configure URLs de actualización públicas ficticias.

Flujo recomendado: **check → backup → apply → doctor**.

```bash
# 1. Ver qué hay disponible (solo lectura, no toca nada).
sudo nexora-tunnel update check

# 2. Respaldo manual antes de aplicar.
sudo nexora-tunnel-backup create

# 3. Aplicar (se desacopla por defecto; sigue en segundo plano).
sudo nexora-tunnel update apply

# 4. Seguir la corrida y verificar al final.
sudo nexora-tunnel update status
sudo nexora-tunnel doctor
```

`apply` crea SIEMPRE su propio respaldo antes de comparar nada; si ese
respaldo falla, la corrida se detiene sin tocar nada. El respaldo manual
del paso 2 es la copia extra del operador.

- Si no hay nada que actualizar, `apply` imprime "todo al día" y termina
  sin instalar nada (el único efecto es el respaldo que creó).
- `apply` descarga y verifica TODOS los artefactos antes de tocar nada;
  si una descarga falla, aborta antes de instalar.
- Cada componente se actualiza en su propia transacción, en orden de
  dependencias; si uno falla, se revierte solo ese componente y la
  corrida se detiene (salvo `--continue-on-error`).
- Xray se reinicia al final de la corrida y solo si su binario o su
  unidad cambiaron. Si la sesión SSH viene por el túnel, `apply` avisa
  antes del reinicio pero no se detiene.
- Para aplicar solo algunos componentes: `sudo nexora-tunnel update apply --only xray,zivpn`.
- Para verlo en primer plano: `sudo nexora-tunnel update apply --foreground`.
- Para simular sin tocar nada: `sudo nexora-tunnel update apply --dry-run`.
- Rollback de un componente: `sudo nexora-tunnel update rollback --component xray` (las transacciones confirmadas exigen `--force`).

El detalle completo está en `docs/UPDATER.md`.

### Migración de una caja legacy (sin reinstalar)

Una caja instalada con el instalador legacy completo (`legacy-all`)
muestra casi todo como `not-installed` en `nexora-tunnel status`. Para
adoptarla en el modelo moderno sin reinstalar nada:

```bash
# 1. Simular primero (no escribe nada).
sudo nexora-tunnel update migrate --dry-run

# 2. Migrar: respaldo previo, inventario, backfill SSH, registros
#    adoptados, verificación con doctor + status + check (sin reiniciar
#    nada) e informe en /var/lib/nexora-tunnel/migrations/<fecha>-<id>/.
sudo nexora-tunnel update migrate

# 3. Probar las conexiones reales desde los clientes y revisar el informe.
sudo nexora-tunnel doctor
sudo nexora-tunnel update check
```

Si la migración aborta, lista lo que no se detectó y no escribe nada:
no se inventa estado. Las discrepancias de cuentas quedan registradas
en el informe, no se corrigen solas. Tras la migración, `install.sh
upgrade` ya no avisa de que legacy-all hay que reinstalarlo a mano.

## Reinicio controlado

```bash
sudo systemctl reboot
```

Tras volver a conectar:

```bash
sudo systemctl --failed
sudo ss -lntup
sudo nexora-tunnel status
sudo nexora-tunnel doctor
```

## Incidentes

1. No cerrar la consola del proveedor.
2. Guardar la salida de `sudo nexora-tunnel doctor`.
3. Revisar `/var/log/nexora-tunnel`.
4. Revisar `journalctl -u <servicio> --since -30min`.
5. Usar rollback solo con el ID correcto de la transacción.
6. Restaurar el snapshot si se perdió acceso o el sistema quedó inconsistente.

## Criterio de aceptación de un VPS

El VPS queda aceptado cuando completa:

- instalación sin errores;
- creación y eliminación de cuentas de prueba;
- conexiones reales desde clientes;
- reinicio completo;
- persistencia de servicios, firewall y NAT;
- `systemctl --failed` sin fallos relacionados;
- `nexora-tunnel doctor` sin fallos;
- respaldo verificado.
