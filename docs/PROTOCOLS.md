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
