# Protocolos del instalador Nexora Tunnel (legacy)

# docs/PROTOCOLS.md — sección nueva (worker A: familia Xray)
# Añadir al final de docs/PROTOCOLS.md (no existe aún un PROTOCOLS.md;
# si el coordinador crea el archivo, esta es su primera sección Xray).
# Texto en español, como el resto de la documentación del repo.

## Familia Xray: VLESS + Reality, Shadowsocks y combinaciones del 443

Servidor únicamente; la app Nexora Tunnel se mejora después. Puertos nuevos:
TCP 8443 (Reality), TCP+UDP 8388 (Shadowsocks 2022), TCP+UDP 8389
(Shadowsocks legacy). El coordinador los añade a la lista del firewall
en `legacy/modules/40-base.sh` (`_nexora_tunnel_fw_tcp_ports` /
`_nexora_tunnel_fw_udp_ports`); sin ellos el firewall con política DROP los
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
  de Xray. Menú: Cuentas por protocolo → Xray → opción 6 (crear). Enlace:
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
  modo 600). Menú: Cuentas por protocolo → Xray → opción 7 (crear, elige método).
  Enlace: `ss://base64(metodo:clave@DOMINIO:puerto)#usuario-SS2022`
  (o `#usuario-SS` para legacy).

### Enlaces Xray por combinación (sin puertos nuevos)

Las combinaciones ya existían en la plantilla, por el dispatcher TLS
del 443; ahora el menú puede emitirlas de una en una con
`xray_link_combo <usuario> <combo>` (Cuentas por protocolo → Xray → opción 8):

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
- `/usr/local/bin/exp-check` purga los seis registros (`vless vmess
  trojan reality shadowsocks shadowsocks-legacy`).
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
  (`legacy/modules/40-base.sh`, `_nexora_tunnel_fw_udp_ports`) lleva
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
La renovación es automática: el hook de Let's Encrypt y el cambio de
dominio del menú llaman a `/usr/local/libexec/nexora-tunnel-cert-sync`,
que copia el certificado a `/etc/tuic/` (y a Hysteria v1, OpenConnect
y stunnel) y reinicia los servicios activos que lo usan. Ver
"Certificado del servidor" al final de este documento.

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
  `/etc/nexora-tunnel/tuic-limits.tsv`, mismo patrón que el resto de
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

Cuentas por protocolo → `[06] TUIC`: crear, renovar, eliminar, listar y
mostrar enlace. TUIC también forma parte del alta conjunta de
«Nuevo cliente» (menú principal, opción 01).
`tests/unit/test-menu-parity.sh` comprueba la paridad etiqueta/brazo del
menú principal (00..10) y de «Cuentas por protocolo» (00..11).

### Actualizador

TUIC NO es un componente nuevo del actualizador: usa el binario del
componente `sing-box` que ya existe (`lib/versions.sh`,
`NEXORA_TUNNEL_UPDATE_COMPONENTS`). Solo se añade `tuic` al mapa
`versions_component_for_module` (→ `sing-box`) para que el actualizador
lo trate como ese componente.

# docs/PROTOCOLS.md — sección VPN clásicas (worker C)
# Texto para insertar en docs/PROTOCOLS.md (si el archivo aún no
# existe, esta sección es su primer contenido). Solo lado servidor;
# la app Nexora Tunnel se mejorará después para hablar estos protocolos.

## VPN clásicas (solo servidor)

Cuatro protocolos clásicos, instalados por los módulos
`legacy/modules/67-wireguard.sh`, `68-openvpn.sh`, `69-ikev2.sh` y
`6a-openconnect.sh`, con cuentas en el menú (`[12]`–`[15]`). Todos
siguen el patrón de Hysteria/ZiVPN: BD canónica de 3 campos
(`usuario secreto expiración`, modo 600), bloqueo por archivo,
respaldo antes de mutar, cron diario de expiración a las 00:05 y
límite de conexiones por defecto 1 (registrado; sin expulsión
automática, igual que Xray ACC-H7: solo detección/registro).

| Protocolo | Puerto | Subred de clientes | Auth | Cliente |
|---|---|---|---|---|
| WireGuard | UDP 51820 | 10.8.0.0/24 | claves por peer (`wg genkey`) | app WireGuard (conf de texto, sin QR) |
| OpenVPN | TCP 1194 + UDP 1194 | TCP 10.9.0.0/24, UDP 10.9.1.0/24 | certificado por cliente (easy-rsa) | app OpenConnect/OpenVPN (`.ovpn`) |
| IKEv2 (strongSwan) | UDP 500 + UDP 4500 | 10.10.0.0/24 | EAP-MSCHAPv2 (usuario + contraseña) | VPN nativa del teléfono, sin app |
| OpenConnect (ocserv) | TCP 8447 | 10.11.0.0/24 | usuario + contraseña (`ocpasswd`) | OpenConnect / AnyConnect |

Notas:

- **Puertos ocupados que NO se reutilizan:** TCP 443 es de Xray y
  TCP 4443 es de stunnel; por eso OpenConnect usa TCP 8447.
- **Subredes:** ninguna colisiona con otra del instalador (ningún
  módulo usa 10.x, 172.16/12 ni 192.168.x). OpenVPN usa dos
  subredes porque TCP y UDP son dos instancias separadas
  (`openvpn-server@server-tcp` y `@server-udp`) y compartir un pool
  daría IPs duplicadas.
- **WireGuard — backend:** módulo del kernel si está disponible; si
  no, userspace con `wireguard-go` (el módulo lo detecta con
  `modprobe wireguard` y deja el resultado en
  `/etc/wireguard/backend.txt`). En Ubuntu 26.04 el módulo viene en
  el kernel genérico, pero un VPS con kernel propio puede no
  traerlo: no se asume. Sin verificar en caja real.
- **WireGuard — cuentas:** cada peer tiene IP fija (10.8.0.2 en
  adelante), clave pública + PSK en `keys/<usuario>.keys` y su
  `.conf` guardado en `clients/<usuario>.conf` (modo 600) para
  volver a mostrarlo. Sin QR: solo texto para copiar.
- **OpenVPN — cuentas:** certificado por cliente emitido con
  easy-rsa (`/etc/openvpn/easy-rsa`); eliminar/revocar regenera la
  CRL y reinicia ambas instancias (la CRL solo se relee al
  arrancar). Cada cliente tiene dos `.ovpn` (TCP y UDP) con
  CA/cert/clave/`ta.key` incrustados.
- **IKEv2 — cuentas:** usuario + contraseña en
  `/etc/ipsec.d/users.txt`, visibles por la regla de Pedro. El
  secreto de strongSwan (`/etc/ipsec.secrets`, modo 600) se
  reconstruye con `ikev2-sync` sin tocar la línea RSA del servidor.
- **IKEv2 — EAP-TLS (opcional, no instalado):** para autenticar por
  certificado de cliente en vez de contraseña, emitir un
  certificado por usuario con `pki --issue` en `/etc/ipsec.d/certs/`
  y añadir una conexión con `rightauth=eap-tls`. La CA ya existe en
  `/etc/ipsec.d/cacerts/`.
- **OpenConnect — cuentas:** usuario + contraseña en
  `/etc/ocserv/users.txt` (visible); el hash vive solo en
  `/etc/ocserv/ocpasswd` (modo 600), reconstruido con
  `ocserv-sync`. El certificado del servidor es el de Xray
  (copia, como Hysteria).
- **Firewall:** los módulos abren sus puertos en vivo con iptables
  + `netfilter-persistent save` (patrón de 64-hysteria2.sh); el
  coordinador añade los puertos a la lista de `40-base.sh` para que
  sobrevivan a una reinstalación. Puertos: UDP 51820, TCP+UDP 1194,
  UDP 500, UDP 4500, TCP 8447.

### IKEv2: configuración en el teléfono (VPN nativa, sin app)

El menú muestra estos datos al crear la cuenta (también con
`Mostrar Datos de Conexión`):

- **Tipo:** IKEv2
- **Servidor:** el dominio del VPS (o su IP)
- **Usuario:** el usuario creado en el menú
- **Contraseña:** la contraseña creada en el menú (visible)

**Android:** Ajustes → Red e Internet → VPN → `+` → tipo
IKEv2/IPSec MSCHAPv2 → servidor, usuario y contraseña. No hace
falta instalar ninguna app; la primera conexión pedirá aceptar el
certificado del servidor (es autofirmado de la CA propia del VPS).

**iPhone:** Ajustes → General → VPN y gestión de dispositivos →
Añadir configuración VPN → tipo IKEv2 → servidor, usuario y
contraseña. Igual: aceptar el certificado la primera vez.

**Windows:** Configuración → Red e Internet → VPN → Agregar VPN →
proveedor integrado de Windows, tipo IKEv2, servidor, usuario y
contraseña.

### Lo que NO se pudo verificar sin caja real

- Qué backend usa WireGuard en el VPS (kernel o wireguard-go).
- Que `strongswan` + `libcharon-extra-plugins` (o
  `libstrongswan-extra-plugins`) de Ubuntu 26.04 carguen
  EAP-MSCHAPv2 y arranquen con este `ipsec.conf`.
- Que la `ocserv.conf` exacta arranque con el ocserv de Ubuntu
  26.04, y el comportamiento de `ocpasswd` con la contraseña por
  stdin.
- Que `easy-rsa` emita y revoque como se espera en Ubuntu 26.04
  (rutas `/usr/share/easy-rsa`, unidades
  `openvpn-server@server-tcp/udp`).
- Ninguna conexión real de cliente (WireGuard/OpenVPN/IKEv2/
  OpenConnect) se ha probado contra un servidor con estos módulos:
  solo sintaxis (`bash -n`, `shellcheck`) y simulaciones con stubs.

# Protocolos nicho — sección para docs/PROTOCOLS.md

> Texto de la sección de MTProto, NaïveProxy, Snell y Brook para
> `docs/PROTOCOLS.md` (el archivo aún no existe en el repo: esta
> sección es su primer contenido nicho; el coordinador la integra
> junto con las secciones de los demás trabajadores). Módulos
> `legacy/modules/66-mtproto.sh`, `67-naiveproxy.sh`, `68-snell.sh` y
> `69-brook.sh`; menú `legacy/menu/menu.sh`: Cuentas por protocolo → opción 11.

## MTProto (Telegram) — TCP 8444

Servidor [mtg v2](https://github.com/9seconds/mtg) (`v2.3.0`), binario
precompilado con checksum SHA-256 publicado
(`mtg-2.3.0-checksums.txt`), instalado en `/usr/local/bin/mtg`,
servicio `mtproto.service`.

- **Modelo de cuentas: no hay.** Un solo secreto compartido para todo
  el servidor; quien tenga el enlace puede usar el proxy. El menú
  (Cuentas por protocolo → 11 → 1/2) muestra el enlace y el secreto y permite
  regenerarlo; regenerar invalida el enlace anterior.
- **Secreto fake-TLS** (empieza por `ee`): mtg v2 solo acepta secretos
  `ee`. Se genera en la instalación con
  `mtg generate-secret --hex "$DOMAIN"` (el SNI del handshake es el
  dominio del servidor). Guardado en `/etc/mtproto/secret.txt`
  (modo 600). Arranque con `mtg simple-run 0.0.0.0:8444 <secreto>`
  mediante el ayudante `/usr/local/libexec/mtproto-start`.
- **Enlace:** `tg://proxy?server=<dominio>&port=8444&secret=<secreto>`
- **Puertos:** TCP 8444. El 443 NO se usa (es de Xray).
- **Domain-fronting (opción futura, no instalada):** el modo simple no
  sirve una web de portada. El modo config de mtg admite
  `[domain-fronting]` con una web real en la caja; no se instala aquí.
- **Límite honesto:** sin cuentas por usuario no hay expiración ni
  límite de conexiones por cuenta; el secreto es la única credencial.

## NaïveProxy — TCP 8445

Servidor **Caddy + forwardproxy con padding Naïve** (el servidor NO es
el binario cliente `naive`): Caddy compilado con el fork de
forwardproxy de klzgrad, release `v2.11.7-naive2`
(`caddy-forwardproxy-naive.tar.xz`), instalado en
`/usr/local/bin/caddy-naive`, servicio `naiveproxy.service`.

- **Autenticación usuario/contraseña** (Basic Auth del forwardproxy).
  Cuentas en `/etc/naiveproxy/users.txt` (formato canónico
  `usuario contraseña expiración`, modo 600). El menú (Cuentas por protocolo → 11 →
  3–7) agrega, elimina, renueva, lista y muestra cuentas; cada cambio
  regenera el Caddyfile y lo valida con `caddy validate` antes de
  instalarlo (si no valida, se conserva el anterior). No se puede
  eliminar el último usuario.
- **TLS** con el certificado del servidor (`/etc/xray/xray.crt|key`,
  el mismo que Hysteria): sin ACME y sin tocar el 443. Quien no se
  autentica ve la web señuelo de `/var/www/naiveproxy`
  (`probe_resistance` con dominio aleatorio en
  `/etc/naiveproxy/probe.txt`).
- **URL de proxy (cliente naive):**
  `https://<usuario>:<contraseña>@<dominio>:8445`. Si el certificado
  es autofirmado, el cliente debe permitir certificados no confiables.
- **Clientes:** NekoBox, v2rayNG y el cliente `naive` (proxy https con
  usuario y contraseña). No hay un esquema de enlace URI estándar y
  único para NaïveProxy: el menú muestra los datos y la URL de proxy,
  no un enlace inventado.
- **Puertos:** TCP 8445.
- **ARM64:** el release de forwardproxy publica un solo artefacto sin
  arquitectura declarada (amd64 en la práctica); en ARM64 el módulo
  omite la instalación con advertencia. Alternativa documentada:
  compilar con xcaddy —
  `xcaddy build --with github.com/caddyserver/forwardproxy@caddy2=github.com/klzgrad/forwardproxy@naive`
  (necesita Go en la caja).
- **Límite honesto:** el autor no publica checksum del artefacto; se
  verifica ejecutando `caddy version` y `caddy validate`.
- **Expiración:** `/usr/local/bin/naiveproxy-exp` +
  `/etc/cron.d/naiveproxy-expiry` (diario, 00:15). Quita del Caddyfile
  el `basic_auth` de las cuentas expiradas, valida con `caddy validate`
  y reinicia, con rollback. Si expiran TODAS las cuentas, detiene y
  deshabilita `naiveproxy.service` (un `forward_proxy` sin `basic_auth`
  sería un proxy abierto); crear una cuenta en el menú lo vuelve a
  habilitar.

## Snell v4 — TCP 8446

Servidor oficial de Surge, `v4.1.1`, binario único precompilado desde
el CDN oficial (`https://dl.nssurge.com/snell/snell-server-v4.1.1-linux-<arch>.zip`),
instalado en `/usr/local/bin/snell-server`, servicio
`snell-server.service`. Configuración en
`/etc/snell/snell-server.conf` (modo 600); versión instalada en
`/etc/snell/version.txt`.

- **Modelo de cuentas: no hay.** Una sola PSK compartida para todo el
  servidor. El menú (Cuentas por protocolo → 11 → 8/9) muestra la PSK y la línea de
  cliente y permite regenerarla; regenerar invalida a todos los
  clientes con la PSK anterior.
- **Línea de cliente (Surge):**
  `nombre = snell, <dominio>, 8446, psk=<PSK>, version=4, tfo=true`
- **Clientes:** Surge, Streisand, NekoBox y apps de su clase
  (`version=4`).
- **Puertos:** TCP 8446.
- **Versión:** se fija la v4.1.1 (última v4). Existen v5.0.1 y v6, pero
  la v6 NO es compatible con clientes v4/v5 y la v4 es la que soportan
  más clientes.
- **Límite honesto:** Surge no publica checksum del zip; se verifica
  descomprimiendo y comprobando que el servicio queda activo tras el
  arranque.

## Brook — TCP 9999

Servidor [Brook](https://github.com/txthinking/brook) (`v20270101`),
binario directo precompilado (`brook_linux_amd64` / `brook_linux_arm64`
/ …), instalado en `/usr/local/bin/brook`, servicio
`brook-server.service` (arranque mediante
`/usr/local/libexec/brook-start`, que lee la contraseña de
`/etc/brook/users.txt`).

- **Modelo de cuentas: una sola contraseña compartida por puerto.**
  El servidor Brook no admite varias cuentas en un puerto; el menú lo
  aplica con honestidad: una sola cuenta en `/etc/brook/users.txt`
  (formato canónico `usuario contraseña expiración`, modo 600).
  Crear con una cuenta ya existente se rechaza; hay que regenerar o
  eliminar primero. El menú (Cuentas por protocolo → 11 → 10–15) agrega, elimina,
  renueva, lista, muestra y regenera. Al eliminar la única cuenta, el
  servicio se detiene.
- **Enlace:** generado por el propio binario —
  `brook link --server <dominio>:9999 --password <contraseña> --name '<usuario>-Brook'`
  (esquema `brook://…`).
- **Puertos:** TCP 9999. El servidor escucha TCP y UDP en el mismo
  puerto; el firewall abre TCP 9999. UDP 9999 es opcional y solo hace
  falta para el relay UDP completo.
- **Límite honesto:** el autor no publica checksum del binario; se
  verifica con `brook --version`. Varias cuentas requerirían un
  servidor por puerto (opción futura, no instalada).
- **Expiración:** `/usr/local/bin/brook-exp` +
  `/etc/cron.d/brook-expiry` (diario, 00:20). Si la cuenta expira, se
  elimina y `brook-server.service` se detiene y deshabilita hasta crear
  otra (eliminarla desde el menú hace lo mismo).

## Puertos nicho (resumen)

| Protocolo  | Puerto | Transporte | Credencial        |
|------------|--------|------------|-------------------|
| MTProto    | 8444   | TCP        | secreto único     |
| NaïveProxy | 8445   | TCP        | usuario/contraseña|
| Snell v4   | 8446   | TCP        | PSK única         |
| Brook      | 9999   | TCP (+UDP) | contraseña única  |

El coordinador añade estos cuatro puertos a la lista TCP del
firewall en `legacy/modules/40-base.sh` (los módulos además abren su
puerto con regla idempotente, como hace Hysteria 2).

## Pendiente (fuera del alcance nicho)

- **Límites de conexión:** los TSV de límites por protocolo
  (`/etc/nexora-tunnel/*-limits.tsv`) no tienen entradas nicho; el monitor
  muestra los cuatro servicios como una línea de estado
  (activo/inactivo), como SlowDNS/UDP Custom/SlipStream.
- **NaïveProxy en ARM64:** sin artefacto precompilado verificado
  (ver sección NaïveProxy).

## Certificado del servidor

`/etc/xray/xray.crt` + `/etc/xray/xray.key` es la única fuente del
certificado TLS. La instalación (`legacy/modules/30-prompts.sh`) lo
deja ahí en los dos casos:

- **Let's Encrypt** (dominio que resuelve a la IP del VPS): copia
  `fullchain.pem`/`privkey.pem` y registra `letsencrypt` en
  `/etc/xray/cert_type`. Si certbot falla, la instalación ya no se
  aborta: sigue con un autofirmado, como con un dominio detrás de CDN.
- **Autofirmado** (IP, dominio detrás de CDN o fallo de certbot):
  genera un certificado con `subjectAltName` (DNS o IP) y registra
  `selfsigned`. Al reinstalar se reutiliza el autofirmado existente
  solo si cubre el mismo dominio/IP.

Stunnel, Hysteria v1, TUIC y OpenConnect usan COPIAS del certificado;
Hysteria 2 y NaïveProxy leen el original pero solo al arrancar.
`/usr/local/libexec/nexora-tunnel-cert-sync [DIR_LIVE]` (definido en
`legacy/modules/80-finishing.sh`) instala opcionalmente un certificado
nuevo desde un directorio `live/` de Let's Encrypt (verificando que
certificado y clave correspondan), regenera las copias y reinicia solo
los servicios activos que lo usan. Lo llaman el hook de renovación
(`/etc/letsencrypt/renewal-hooks/deploy/nexora-tunnel.sh`) y el cambio
de dominio del menú. Pruebas: `tests/unit/test-cert-sync-niche-expiry.sh`.
