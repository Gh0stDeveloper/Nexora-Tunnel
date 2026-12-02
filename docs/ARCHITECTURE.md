# Arquitectura manual de Nexora Tunnel

```text
Nexora-Tunnel/
├── install.sh
├── bin/
│   ├── nexora-tunnel
│   ├── nexora-tunnel-account
│   ├── nexora-tunnel-doctor
│   ├── nexora-tunnel-health
│   └── nexora-tunnel-update
├── lib/
│   ├── accounts.sh
│   ├── backup.sh
│   ├── common.sh
│   ├── firewall.sh
│   ├── framework.sh
│   ├── logging.sh
│   ├── modules.sh
│   ├── rollback.sh
│   ├── secrets.sh
│   ├── systemd.sh
│   ├── update.sh
│   ├── update-run.sh
│   ├── validation.sh
│   └── versions.sh
├── config/
│   └── versions.env
├── modules/
│   ├── ssh.sh
│   ├── xray.sh
│   ├── hysteria2.sh
│   ├── slowdns.sh
│   ├── slipstream.sh
│   ├── zivpn.sh
│   ├── webmin.sh
│   └── legacy-all.sh
├── templates/
│   └── xray/config.json
├── legacy/install-all.sh
└── tests/
```

## Contrato de módulos

Cada módulo define `ports`, `dependencies`, `install`, `uninstall`, `validate` y `doctor`. Las dependencias se resuelven recursivamente. Un módulo se registra como instalado solo después de completar validación y firewall.

## Transacciones

Antes de cambiar un archivo se invoca `backup_path`. Antes de reiniciar un servicio se registra su estado y se ejecuta un validador. Los cambios de firewall se capturan antes de abrir puertos. Cualquier error restaura archivos, reglas y servicios.

## Actualizaciones por componente

El actualizador trabaja por componente, no por monolito (`lib/update-run.sh`, `lib/update.sh`, `lib/versions.sh`).

- **Manifiesto firmado.** Cada release publica un `manifest.json` con la versión por componente, firmado con RSA; la firma y el esquema se verifican antes de descargar ningún artefacto, y cada artefacto se verifica por SHA-256. Si algo no verifica, la corrida se detiene sin tocar nada.
- **Registro de versiones.** `/etc/nexora-tunnel/versions/<componente>` guarda la versión instalada (`version=`, `sha256=`, `installed_at=`, `source=`). `installed_version` detecta la versión viva por componente (flag de versión, SHA-256 del binario o dpkg según el caso); `ssh` y `webmin` prefieren el registro porque el manifiesto fija ssh = FRAMEWORK_VERSION y webmin = pin, valores que la detección dpkg nunca iguala. `config/versions.env` es la única fuente de verdad de los pins.
- **Orden de aplicación.** `framework → ssh → xray → hysteria (sing-box) → hysteria2 → zivpn → slowdns → slipstream → udp-custom → webmin`. `badvpn` se actualiza junto a `udp-custom` (se compila en local); `installer` lo gestiona el caso propio de `update_component`, fuera del bucle.
- **Una transacción por componente.** `update_component` abre su propia transacción, instala el binario nuevo, lo valida con el binario nuevo antes de sustituirlo, registra la versión y confirma. Si el componente falla, su transacción se revierte solo a él y la corrida se detiene (salvo `--continue-on-error`).
- **Framework primero, con re-ejecución.** Tras actualizar el framework, el orquestador re-ejecuta el código nuevo y retoma la corrida desde el registro de componentes ya aplicados.
- **Xray al final.** El reinicio de Xray se difiere al final de la corrida y solo ocurre si su binario o su unidad cambiaron. Antes de reiniciarlo, el orquestador avisa si la sesión que lanza la actualización viene por el túnel.
- **Registro de corridas.** `/var/lib/nexora-tunnel/update-runs/<fecha>-<id>/` guarda el manifiesto usado, la versión anterior y nueva por componente, el resultado y el id de transacción.
- **Canal.** `stable` por defecto; `testing` con `--channel testing`.

## Compatibilidad

`legacy/install-all.sh` conserva el flujo monolítico sanitizado para funciones aún no migradas. No es la fuente de los módulos nuevos y no requiere ejecutar herramientas Python.

**`legacy/install-all.sh` está CONGELADO (Fase 4 lo adoptará al modelo por componente):** no se le añaden funciones, no se le quitan, y ningún cambio del actualizador lo toca. El saneador compara líneas exactas contra su contenido congelado.
