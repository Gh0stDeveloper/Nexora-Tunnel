# Protocolos del instalador Hex Tunnel (legacy)

# docs/PROTOCOLS.md — sección nueva (worker A: familia Xray)
# Añadir al final de docs/PROTOCOLS.md (no existe aún un PROTOCOLS.md;
# si el coordinador crea el archivo, esta es su primera sección Xray).
# Texto en español, como el resto de la documentación del repo.

## Familia Xray: VLESS + Reality, Shadowsocks y combinaciones del 443

Servidor únicamente; la app Hex Tunnel se mejora después. Puertos nuevos:
TCP 8443 (Reality), TCP+UDP 8388 (Shadowsocks 2022), TCP+UDP 8389
(Shadowsocks legacy). El coordinador los añade a la lista del firewall
en `legacy/modules/40-base.sh` (`_hextunnel_fw_tcp_ports` /
`_hextunnel_fw_udp_ports`); sin ellos el firewall con política DROP los
tira en silencio, igual que pasó con los puertos NTLS 80/8080/8880.

### VLESS + Reality (puerto 8443)

- Inbound `vless-reality` en `legacy/modules/50-xray.sh`: VLESS sobre
  TCP con `security: reality`, `show: false`, `dest` configurable,
  `serverNames` con el host del destino, `shortIds` con `""` más un id
  generado, y `fingerprint: chrome`.
- El par de claves X25519 se genera en la instalación con
  `xray x25519` y se guarda en `/etc/xray/reality.env` (modo 600) con
  `REALITY_PRIVATE_KEY`, `REALITY_PUBLIC_KEY`, `REALITY_SHORT_ID` y
  `REALITY_DEST`. Si el archivo ya tiene claves, la reinstalación las
  REUTILIZA: regenerarlas rompería todos los enlaces Reality dados.
- Destino/SNI por defecto: `www.microsoft.com:443`. Configurable con la
  variable de entorno `XRAY_REALITY_DEST` (formato `host:puerto`) o en
  la pregunta interactiva de la instalación (con ese predeterminado).
  El SNI del enlace es el host del destino, no el dominio del servidor.
- El puerto 443 NO se reutiliza: lo ocupa el dispatcher VLESS TLS.
- Cuentas en `/etc/xray/reality.txt` (`usuario uuid expiración`,
  modo 600), con límite por cuenta en `xray-limits.tsv` como el resto
  de Xray. Menú: Gestión Xray → opción 8 (crear). Enlace:
  `vless://UUID@DOMINIO:8443?encryption=none&security=reality&pbk=<clave-pública>&sni=<destino>&fp=chrome&type=tcp&flow=xtls-rprx-vision#usuario-Reality`

### Shadowsocks (Xray, no sing-box)

- Inbounds en `legacy/modules/50-xray.sh`: `shadowsocks-2022`
  (puerto 8388, `2022-blake3-aes-256-gcm`) y `shadowsocks-legacy`
  (puerto 8389, `aes-256-gcm`), ambos `network: tcp,udp` y cuentas en
  el array `users` (`password` + `email`).
- Clave 2022: 32 bytes aleatorios en base64 (`openssl rand -base64 32`);
  contraseña legacy: 32 caracteres hex (`openssl rand -hex 16`). Las
  credenciales se muestran VISIBLES al crear (regla de Pedro 2026-12-01).
- Registros `/etc/xray/shadowsocks.txt` y
  `/etc/xray/shadowsocks-legacy.txt` (`usuario clave expiración`,
  modo 600). Menú: Gestión Xray → opción 9 (crear, elige método).
  Enlace: `ss://base64(metodo:clave@DOMINIO:puerto)#usuario-SS2022`
  (o `#usuario-SS` para legacy).

### Enlaces Xray por combinación (sin puertos nuevos)

Las combinaciones ya existían en la plantilla, por el dispatcher TLS
del 443; ahora el menú puede emitirlas de una en una con
`xray_link_combo <usuario> <combo>` (Gestión Xray → opción 10):

| Combo | Enlace |
| --- | --- |
| `vless-ws-tls` | `vless://UUID@DOMINIO:443?type=ws&security=tls&encryption=none&path=%2Fvless&host=DOMINIO&sni=DOMINIO#usuario-VLESS-WS` |
| `trojan-ws-tls` | `trojan://CLAVE@DOMINIO:443?type=ws&security=tls&path=%2Ftrojan&host=DOMINIO&sni=DOMINIO#usuario` |
| `vless-grpc` | `vless://UUID@DOMINIO:443?type=grpc&security=tls&encryption=none&serviceName=grpc-svc&sni=DOMINIO&alpn=h2#usuario-VLESS-gRPC` |
| `vmess-ws-tls` | `vmess://base64({"v":"2","ps":"usuario-TLS-WS","add":"DOMINIO","port":"443","id":"UUID","aid":"0","net":"ws","type":"none","host":"DOMINIO","path":"/vmess","tls":"tls","sni":"DOMINIO"})` |
| `vless-xhttp` | `vless://UUID@DOMINIO:443?type=xhttp&security=tls&encryption=none&path=%2Fxhttp&host=DOMINIO&sni=DOMINIO&mode=auto&alpn=h2%2Chttp%2F1.1#usuario-VLESS-XHTTP` |

Si el certificado es autofirmado, los enlaces TLS llevan
`&allowInsecure=1` (como los existentes). `show_xray` también muestra
ahora los enlaces Reality y Shadowsocks del usuario.

### Mantenimiento

- Listar, renovar y eliminar cubren los seis registros Xray
  (`vless`, `vmess`, `trojan`, `reality`, `shadowsocks`,
  `shadowsocks-legacy`); `del_xray` quita al usuario tanto de
  `.settings.clients` como de `.settings.users` en `config.json`.
- El monitor (`online_users`) cuenta también a los usuarios Reality y
  Shadowsocks en el total de Xray.
- PENDIENTE para el coordinador (módulo 55, fuera del alcance de este
  trabajo): `/usr/local/bin/exp-check` purga solo `vless vmess trojan`;
  hay que añadir `reality shadowsocks shadowsocks-legacy` a sus dos
  bucles `for proto in ...` o las cuentas Reality/SS expiradas
  quedarán en `config.json`. Su filtro jq ya maneja `.settings.users`,
  así que solo falta la lista de protocolos.
- Tests: `tests/unit/test-xray-family.sh` (61 comprobaciones:
  plantilla JSON, enlaces exactos, creación simulada con stubs,
  filtro de borrado y parches del menú).

# docs/PROTOCOLS.md — sección TUIC (texto para añadir)
#
# NOTA: a fecha del head base (9a5cfa89) NO existe docs/PROTOCOLS.md en
# el repo (docs/ tiene ARCHITECTURE.md, BETA.md, OPERATIONS.md,
# PRIVATE_DISTRIBUTION.md, RECOVERY.md y UPDATER.md). El coordinador
# crea el archivo o cuelga esta sección donde corresponda. El texto
# siguiente es la sección completa, lista para pegar.

## TUIC (sing-box, UDP 443)

TUIC es un proxy sobre QUIC/TLS 1.3 con control de congestión BBR.
Lado servidor lo sirve el mismo binario sing-box 1.12.22 que Hysteria
v1 (módulo `legacy/modules/63-hysteria.sh`); el módulo TUIC
(`legacy/modules/66-tuic.sh`) NO descarga sing-box: exige que exista y
falla cerrado si falta, para no duplicar la descarga (el saneador exige
exactamente una ocurrencia de la URL del .deb en todo el instalador).

### Puertos

- **UDP 443** (`$TUIC_PORT`, definido en `legacy/modules/30-prompts.sh`).
  El **TCP 443 sigue siendo de Xray**: TCP y UDP son espacios distintos
  y no chocan; TUIC es UDP puro por diseño QUIC. El firewall
  (`legacy/modules/40-base.sh`, `_hextunnel_fw_udp_ports`) lleva
  `"$TUIC_PORT"`, y el módulo añade la regla idempotente en la caja
  (mismo patrón que Hysteria 2).

### Convivencia con Hysteria v1 (sing-box)

TUIC usa **su propia configuración** (`/etc/tuic/config.json`) y **su
propio servicio** (`tuic-server.service`, `sing-box run -c
/etc/tuic/config.json`). NO se fusiona con `/etc/hysteria1/config.json`
porque el cron `hysteria-exp` reescribe `.inbounds[0].users` de
Hysteria (acoplaría las expiraciones), reiniciar un protocolo
reiniciaría el otro, y el patrón del repo es un servicio por protocolo.

### Certificado

Se reutiliza el de Xray (`/etc/xray/xray.crt` + `xray.key`, copiados a
`/etc/tuic/tuic.crt` y `/etc/tuic/tuic.key`, como hace Hysteria v1). Si
es autofirmado, el cliente debe usar `allow_insecure=1`; el menú lo
añade al enlace solo en ese caso (detecta `/etc/xray/cert_type`).
OJO: si el certificado de Xray se renueva, hay que volver a copiarlo a
`/etc/tuic/` y reiniciar `tuic-server` (misma limitación que Hysteria
v1; no hay recarga en vivo).

### Cuentas

- Base: `/etc/tuic/users.txt`, modo 600, 4 campos por línea:
  `usuario uuid contraseña expiración` (la expiración es el ÚLTIMO
  campo, como en el resto de protocolos). La cuenta inicial es
  `default` con UUID nuevo, la contraseña UDP del instalador y 365 días.
- La configuración se regenera SIEMPRE desde `users.txt` con
  `/usr/local/libexec/tuic-sync-config` (única definición del jq): el
  menú lo llama en `add_tuic`/`del_tuic` y el cron de expiración
  también. Valida con `sing-box check` antes de instalar; si falla, no
  toca la configuración activa.
- Límite de conexiones por defecto: 1 (registro
  `/etc/hextunnel/tuic-limits.tsv`, mismo patrón que el resto de
  protocolos; el monitor lo leerá cuando se integre TUIC en él).
- Las contraseñas se muestran siempre visibles en el menú (regla de
  Pedro 2026-12-01): se escriben viendo lo que se teclea y se
  confirman escribiéndolas dos veces.

### Expiración

`/usr/local/bin/tuic-exp` + `/etc/cron.d/tuic-expiry` (diario, 00:10).
Poda por el último campo, regenera la config con `tuic-sync-config` y
reinicia `tuic-server`, con rollback (restaura `users.txt` y
`config.json` desde el respaldo) si algo falla. Vive en `66-tuic.sh`
en vez de en `55-expiry-crons.sh` para que el módulo sea
autocontenido; se puede mover a 55 si se prefiere centralizar.

### Enlace

`tuic://UUID:contraseña@host:443?sni=<dominio>&alpn=h3&congestion_control=bbr#nombre-TUIC`
(más `&allow_insecure=1` solo con certificado autofirmado). El menú
lo genera en `add_tuic` y `show_tuic` (`print_tuic_link`).

### Menú

Opción principal `[12] Gestión de Cuentas TUIC (UDP)`: crear, renovar,
eliminar, listar y mostrar enlace. OJO: `tests/unit/test-menu-parity.sh`
recorre las etiquetas 00..11 con un bucle fijo; al añadir la [12] hay
que ampliarlo a 00..12 (ver MANIFEST.md del trabajo TUIC).

### Actualizador

TUIC NO es un componente nuevo del actualizador: usa el binario del
componente `sing-box` que ya existe (`lib/versions.sh`,
`HEXTUNNEL_UPDATE_COMPONENTS`). Solo se añade `tuic` al mapa
`versions_component_for_module` (→ `sing-box`) para que el actualizador
lo trate como ese componente.
