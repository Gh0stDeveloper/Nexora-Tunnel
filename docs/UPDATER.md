# Manual del actualizador de Nexora Tunnel

Actualizaciones por componente con manifiesto firmado, una transacción por
componente y registro de corridas. Comandos: `nexora-tunnel update`.

## Comandos

```bash
# Ver qué hay disponible (solo lectura: descarga y verifica el manifiesto
# firmado, compara con lo instalado; no toca nada).
sudo nexora-tunnel update check

# Aplicar todas las actualizaciones pendientes.
sudo nexora-tunnel update apply

# Aplicar solo algunos componentes (en orden de dependencias).
sudo nexora-tunnel update apply --only xray,zivpn

# Simular sin tocar nada (ni instala, ni registra, ni reinicia).
sudo nexora-tunnel update apply --dry-run

# Aplicar en primer plano (por defecto apply se desacopla).
sudo nexora-tunnel update apply --foreground

# Seguir aplicando aunque un componente falle (por defecto se detiene).
sudo nexora-tunnel update apply --continue-on-error

# Usar el canal testing en lugar de stable.
sudo nexora-tunnel update apply --channel testing

# Ver el estado de la corrida más reciente.
sudo nexora-tunnel update status

# Revertir un componente a su estado anterior.
sudo nexora-tunnel update rollback --component xray

# Revertir una corrida completa (en orden inverso).
sudo nexora-tunnel update rollback --run 20261201-073000-1234

# Las transacciones confirmadas exigen --force (decisión consciente).
sudo nexora-tunnel update rollback --component xray --force

# Migrar una caja legacy al modelo moderno, SIN reinstalar (Fase 4).
sudo nexora-tunnel update migrate

# Simular la migración sin escribir nada.
sudo nexora-tunnel update migrate --dry-run
```

`nexora-tunnel update apply <componente>` (un solo componente, sin banderas)
sigue funcionando como antes: aplica ese componente en primer plano.

## Qué hace `apply`, paso a paso

1. **Respaldo obligatorio.** `nexora-tunnel-backup create` corre primero; si
   falla, la corrida se detiene sin tocar nada.
2. **Manifiesto.** Descarga el manifiesto firmado del canal, verifica la
   firma RSA y el esquema, y compara con lo instalado
   (`versions_check_compare`). Si no hay nada que actualizar, imprime
   "todo al día" y termina: el único efecto es el respaldo del paso 1.
3. **Prefetch.** Descarga y verifica por SHA-256 TODOS los artefactos
   necesarios antes de tocar nada. Si una descarga falla, aborta antes de
   instalar.
4. **Aplicación, en orden de dependencias.**
   `framework → ssh → xray → hysteria (sing-box) → hysteria2 → zivpn → slowdns → slipstream → udp-custom → webmin`.
   `badvpn` se actualiza junto a `udp-custom` (se compila en la caja);
   `installer` no entra en el bucle (lo gestiona su propio caso).
   Cada componente corre en su propia transacción: instala el binario
   nuevo, lo valida con el binario nuevo antes de sustituirlo, registra
   la versión y confirma. Si un componente falla, su transacción se
   revierte solo a él y la corrida se detiene (salvo
   `--continue-on-error`).
5. **Framework primero, con re-ejecución.** Tras actualizar el
   framework, el orquestador re-ejecuta el código nuevo y retoma la
   corrida desde los componentes ya aplicados.
6. **Xray al final.** El reinicio de Xray se difiere al final de la
   corrida y solo ocurre si su binario o su unidad cambiaron.

## Qué reinicia y cuándo

| Componente | Al aplicar |
|---|---|
| framework | Re-ejecuta el código nuevo (sin reiniciar servicios). |
| ssh | Re-aplica la configuración (drop-ins + validación). No reinicia `sshd`. |
| xray | Reinicia `xray` **al final de la corrida**, solo si su binario o su unidad cambiaron. |
| hysteria (sing-box) | Reinicia `nexora-tunnel-hysteria` tras validar la configuración con el binario nuevo. |
| hysteria2 | Reinicia `hysteria2` tras validar. |
| zivpn | Reinicia `zivpn` tras validar la configuración. |
| slowdns | Reinicia `server-sldns` tras validar. |
| slipstream | Reconstruye desde git y re-aplica la configuración. |
| udp-custom | Reinicia `udp-custom` tras validar la configuración; `badvpn` reinicia `nexora-tunnel-badvpn` si se recompiló. |
| webmin | Reinicia `webmin` tras validar. |

Antes de reiniciar Xray, `apply` avisa si la sesión que lanzó la
actualización viene por el túnel (la IP remota de `$SSH_CONNECTION`
coincide con la IP pública de la caja). Es solo un aviso: no detiene la
corrida. Si la IP pública no se puede determinar, también avisa y sigue.

## Seguir una actualización desacoplada

`apply` se desacopla por defecto (doble fork + setsid). Al lanzarlo, el
padre imprime el PID y la ruta del log, y sale:

```text
Actualización desacoplada: PID 1234, log /var/log/nexora-tunnel/update-20261201-073000.log
```

Para seguirla:

```bash
# Ver el log en vivo.
sudo tail -f /var/log/nexora-tunnel/update-20261201-073000.log

# Estado resumido (running / done / failed, y qué componente va).
sudo nexora-tunnel update status
```

Cada corrida deja su registro en
`/var/lib/nexora-tunnel/update-runs/<fecha>-<id>/`: el manifiesto usado
(`manifest.json`), el resultado por componente (`components.tsv`:
componente, versión anterior, versión nueva, resultado, id de
transacción) y el estado (`status`).

Si la corrida muere de forma inesperada (p. ej. SIGHUP al cerrarse la
sesión), el componente en curso se revierte, la corrida queda marcada
`failed` y `status` lo muestra.

## Migración de una caja legacy (`migrate`)

Una caja instalada con el instalador legacy completo (`legacy-all`) no
tiene marcadores por componente: `status` la muestra como
`not-installed` salvo `webmin` y `legacy-all`. `nexora-tunnel update migrate`
la adopta en el modelo moderno **sin reinstalar nada, sin reiniciar
ningún servicio y sin tocar ninguna config, cuenta ni binario**. Solo
lee el sistema vivo y escribe registros.

Pasos, en orden:

1. **Respaldo obligatorio.** `nexora-tunnel-backup create` corre primero; si
   falla, no se migra nada.
2. **Inventario en vivo (solo lectura).** Servicios activos
   (`systemctl is-active`), binarios + versiones (`xray version`,
   `hysteria2 version`, `sing-box version`, `zivpn version`, SHA-256
   de `sldns-server`/`udp-custom`/`badvpn`, `git rev-parse HEAD` de
   SlipStream, `dpkg -l` de webmin/openssh), configs presentes y cuentas
   (usuarios SSH del sistema, clientes Xray en `config.json` + `.txt`,
   `users.txt` por protocolo, `/etc/nexora-tunnel/deekayvpn/ssh_accounts.txt`).
3. **Backfill del registro SSH.** Las cuentas SSH creadas antes de la
   corrección del monitor no están en `ssh_accounts.txt`: se reconstruye
   desde los usuarios del sistema con UID ≥ 1000 que tengan expiración o
   límite registrado, excluyendo `ubuntu`, `root` y `$SUDO_USER`. Cada
   cuenta backfilleada queda con su `migrated_at` en el informe y en
   `ssh_accounts.txt.migrated_at` (el registro es una línea por usuario
   y el monitor lee cada línea como un usuario, así que el marcador no
   cabe dentro).
4. **Estado moderno (solo registros).** Por cada protocolo detectado: el
   marcador `/var/lib/nexora-tunnel/modules/<módulo>` (`installed_at` =
   fecha de migración, `version` = detectada, `origin=legacy-adopt`) y
   el registro `/etc/nexora-tunnel/versions/<componente>` (versión + SHA +
   `adopted_from=legacy`).
5. **Rutas legacy adoptadas en su sitio.** Donde legacy y moderno
   difieren se registra la ruta real y **no se mueve nada**: UDP Custom
   (`/root/udp/`), el helper de Hysteria 2
   (`/usr/local/libexec/hysteria2-auth`), BadVPN
   (`/usr/bin/badvpn-udpgw`), las unidades `hysteria-server.service` /
   `hysteria2-server.service`. La convergencia es por componente, solo
   cuando ese componente se actualice.
6. **`legacy-all` adoptado.** El marcador gana `adopted_at` +
   `adopted_by=<versión del actualizador>`. A partir de ahí
   `install.sh upgrade` ya no muestra el aviso de "reinstala
   manualmente" para esta caja: los componentes adoptados se actualizan
   por el nuevo flujo.
7. **Verificación sin reiniciar nada.** Al final corre `nexora-tunnel
   doctor` + `nexora-tunnel status` + `nexora-tunnel update check` (o imprime
   los comandos exactos si no se pueden correr) y escribe el informe en
   `/var/lib/nexora-tunnel/migrations/<fecha>-<id>/report.md` (inventario,
   discrepancias, verificación). Prueba las conexiones reales desde los
   clientes antes de dar por terminada la migración.
8. **El menú se queda.** `/usr/local/bin/menu` sigue siendo el gestor de
   cuentas. El menú generado lleva el marcador `# nexora-tunnel-version:
   X.Y.Z` (leído por el `check`); si el menú vivo no lo lleva
   (instalado antes de la Fase 4), `migrate` escribe
   `/etc/nexora-tunnel/menu-version` indicando que la versión es desconocida
   hasta que el instalador legacy lo regenere.

**Aborto (sin escribir nada).** Si un protocolo instalado no se detecta
(servicio activo sin binario, config presente sin binario ni servicio,
unidad presente sin nada más) o hay dos versiones distintas del mismo
binario, la migración aborta y lista lo no detectado; no se inventa
ningún estado. Las discrepancias de cuentas (en config pero no en
`.txt`, o al revés) solo se **registran** en el informe: no se borra ni
se añade nada. Si `doctor` falla tras la migración, se avisa y queda en
el informe: doctor refleja el estado previo del sistema, no la
migración.

La migración es idempotente: re-ejecutarla refresca los registros y
conserva el primer `adopted_at`.

## Rollback

```bash
# Revertir el último estado aplicado de un componente.
sudo nexora-tunnel update rollback --component xray

# Revertir una corrida completa, en orden inverso.
sudo nexora-tunnel update rollback --run 20261201-073000-1234

# Las transacciones confirmadas exigen --force.
sudo nexora-tunnel update rollback --component xray --force
```

- Una transacción RUNNING (huérfana o en curso) **nunca** se revierte a
  ciegas: el comando se niega y hay que marcarla FAILED a mano o dejarla
  como historial.
- Una transacción ya revertida (ROLLED_BACK) se informa y no hace nada.
- El rollback de una corrida valida TODAS sus transacciones antes de
  revertir ninguna, para no dejar la corrida a medias.
- El registro de versiones se restaura con la transacción: tras un
  rollback, el `check` vuelve a mostrar el componente como pendiente si
  el manifiesto sigue publicando la versión nueva.

## Canales

- `stable` (por defecto): el manifiesto de producción.
- `testing`: `sudo nexora-tunnel update apply --channel testing`.

## Notas y límites de la v1

- `ssh` no tiene pin: el manifiesto fija su versión a FRAMEWORK_VERSION
  y el registro guarda la versión del framework que lo aplicó por última
  vez. Al subir el framework, ssh sale "actualizar" y `apply` re-ejecuta
  su instalación (drop-ins + validación).
- `webmin` se compara contra su pin: si alguien actualiza webmin por
  `apt` fuera del actualizador, el registro sigue mandando y el `check`
  lo verá "al día". Es una limitación documentada de la v1.
- `badvpn` se recompila solo cuando el manifiesto trae un SHA bloqueado
  para su fuente (o con `NEXORA_TUNNEL_ALLOW_UNVERIFIED_DOWNLOADS=1`); si
  no, se avisa y queda pendiente.
- `legacy/install-all.sh` está CONGELADO: el actualizador no lo toca.
  `apply` no actualiza módulos legacy-all; la adopción de una caja
  legacy es `nexora-tunnel update migrate` (Fase 4), que no reinstala nada.
- `install.sh` (upgrade) ya usa el orquestador: `upgrade_installed_modules`
  llama a `update_apply_all` en lugar de reinstalar módulo por módulo.
  Si la caja fue adoptada por `migrate`, el aviso de "reinstala
  manualmente" de legacy-all ya no aparece.
