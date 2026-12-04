# Changelog

## Sin publicar

- Certificado: con Let's Encrypt la instalación no copiaba `fullchain.pem`/`privkey.pem` a `/etc/xray/xray.crt|key` (la copia estaba dentro de la rama del autofirmado) y Xray, stunnel, Hysteria, TUIC, OpenConnect y NaïveProxy arrancaban sin certificado; al reinstalar con autofirmado se copiaba desde un `$CERT_PATH` vacío. Ambos casos instalan ahora el certificado correcto; el autofirmado lleva `subjectAltName` y solo se reutiliza si cubre el mismo dominio/IP. Un fallo de certbot ya no aborta la instalación: sigue con autofirmado.
- Nuevo `/usr/local/libexec/nexora-tunnel-cert-sync`: propaga el certificado a stunnel, Hysteria v1, TUIC y OpenConnect y reinicia los servicios activos que lo usan (incluidos Hysteria 2 y NaïveProxy). Lo usan el hook de renovación de Let's Encrypt y el cambio de dominio del menú; antes solo Xray y stunnel recibían el certificado renovado.
- Expiración automática de NaïveProxy (`naiveproxy-exp`, 00:15) y Brook (`brook-exp`, 00:20). Sin cuentas vigentes, el servicio se detiene y deshabilita (NaïveProxy sin `basic_auth` sería un proxy abierto); crear una cuenta lo vuelve a habilitar. Eliminar la cuenta Brook desde el menú también deshabilita el servicio.
- `LEGACY_RUNTIME_SHA256` recalculado con el saneador en modo `licensed`. Pruebas nuevas: `tests/unit/test-cert-sync-niche-expiry.sh`.
- El nameserver de SlowDNS es obligatorio y ya no propone `ns-miami.hexapps.app` (dominio ajeno); se valida que sea un dominio completo distinto del de Xray. Sin terminal se toma de `NEXORA_TUNNEL_SLOWDNS_NS`. SlipStream propone `ss.<nameserver>`.
- Let's Encrypt se registra sin correo (`--register-unsafely-without-email`); `NEXORA_TUNNEL_ACME_EMAIL` permite fijar uno.
- Ubuntu 26.04 aceptado por la validación del framework (antes solo el instalador legacy lo listaba y el preflight lo rechazaba).
- La instalación completa (`legacy-all`) admite ARM64: sing-box y ZiVPN usan sus artefactos ARM64 fijados, SlowDNS se compila desde el commit fijado de dnstt (`DNSTT_COMMIT`) y UDP Custom se omite con aviso (su autor no publica binario ARM64). Prueba nueva: `tests/unit/test-arm64-legacy.sh`.
- Menú rediseñado. La cabecera pasa de 33 a 9 líneas: nombre y versión, servidor, sistema, recursos, una línea de servicios (activos y caídos por nombre, con una sola llamada a `systemctl`) y una de clientes (total, por vencer en 7 días, vencidos). La IP pública se consulta una vez por sesión, no en cada redibujado. El menú principal se agrupa en CLIENTES (01-03) y SERVIDOR (04-10); las cuentas de cada protocolo pasan a «Cuentas por protocolo», con marca de instalado y el mismo orden de opciones en todos (1 Crear, 2 Renovar, 3 Eliminar, 4 Listar, 5 Mostrar). La tabla de puertos se mueve a «Servicios», que muestra solo lo instalado con su estado real.
- Modelo único «Cliente»: un mismo usuario en SSH, Xray (VLESS + VMess + Trojan), Hysteria 2 y TUIC con un solo UUID, una sola expiración y un solo límite. El alta es todo o nada (si un protocolo falla se deshace lo creado); renovar y eliminar actúan sobre todos sus protocolos. La ficha del cliente reúne credenciales SSH, enlaces, QR (`qrencode`, añadido a los paquetes base) y una suscripción estándar en base64 servida por nginx (token de 128 bits, revocable; ver la entrada de enlaces compartibles). Las cuentas creadas desde «Cuentas por protocolo» también aparecen como clientes. Registro: `/etc/nexora-tunnel/clients.db` (600). Prueba nueva: `tests/unit/test-clients.sh`.
- La cuenta SSH mostraba como «Nameserver» el resolvedor de `/etc/resolv.conf`; ahora muestra el nameserver de SlowDNS.
- Altas y bajas de Xray sin reiniciar: el menú usa la API `HandlerService` de Xray (`xray api adu|rmu`, solo en `127.0.0.1:10085`). Antes cada cuenta nueva reiniciaba Xray, lo que cortaba todas las conexiones de Xray y de SSH por el 443, incluida la terminal del administrador si entraba por la VPN; es la causa más probable del «crash» al crear cuentas V2Ray. Solo el grupo `nexora-xray-api` llega al puerto de la API: regla `iptables -m owner` y guardián `nexora-xray-api-guard` como `ExecStartPre` de Xray. La primera vez en un servidor ya instalado se activa la API con un único reinicio avisado. Si la API no carga todas las entradas, se reinicia (nunca queda a medias). Prueba nueva: `tests/unit/test-xray-live.sh`.
- Enlaces compartibles con token en la consulta: `/sub?t=<token>` (suscripción) y `/dl?t=<token>` (perfil OpenVPN). Con Let's Encrypt van por HTTPS en el 443, porque Xray reenvía `/sub` y `/dl` a nginx; con autofirmado se usa `http://<dominio>:85`. nginx solo acepta tokens de 32 hexadecimales y no lista directorios.
- OpenVPN genera un enlace de descarga del `.ovpn` (TCP y UDP) al crear la cuenta y desde la opción 6 de sus cuentas. Usa el dominio de la instalación si resuelve a la IP del servidor; si no, la IP pública. El enlace caduca en 24 h. `ovpn-make-client` usa la misma regla para la línea `remote`. Prueba nueva: `tests/unit/test-share-links.sh`.
- Conexiones SSH activas por cuenta en la ficha del cliente, en la lista de clientes y en la de cuentas protegidas. El conteo y los limitadores (menú, framework y `ssh_limit_checker`) cuentan los procesos `sshd` y `sshd-session` (OpenSSH ≥ 9.8, Ubuntu 26.04) del UID del usuario. Antes se buscaba `usuario@` en el título, que no existe en las sesiones de las apps VPN (solo reenvío de puertos), y `ps user=` truncaba los nombres largos. Se corrige además la doble pausa al listar cuentas SSH. Prueba nueva: `tests/unit/test-ssh-online.sh`.
- Protección de cuentas para la app Nexora Tunnel VPN (Configuración → 10). Las cuentas protegidas (SSH, VLESS, VMess, Trojan) solo conectan con la firma `X-Nexora-Auth` (HMAC-SHA256 con la clave del producto):
  - SSH solo por SSH-WebSocket, hacia un `sshd` local exclusivo; el principal las rechaza con `DenyGroups`.
  - Xray solo por WS y HTTPUpgrade en rutas `/nx-*`, detrás de la compuerta `nexora-gate`.
  - La clave se escribe oculta, se guarda `0640` y nunca se muestra; es la única lectura silenciosa del panel, por pedido expreso.
  - Quitar la protección restaura la cuenta tal como estaba.
  - Contrato para la app: `docs/PROTECCION-CUENTAS.md`. Prueba nueva: `tests/unit/test-protect.sh`, con pruebas de red reales de la compuerta y del proxy.
- Reality: las cuentas creadas por el panel no llevaban `flow` y el enlace pedía `xtls-rprx-vision`, así que Xray las rechazaba (`account … is not able to use the flow`). Las cuentas nuevas lo llevan y las existentes se corrigen al crear la siguiente.
- VLESS + XHTTP + Reality en TCP 2053 (ruta `/xr`, mismas claves y destino que el 8443). Cada cuenta Reality está en ambos inbounds y su ficha muestra los dos enlaces. Los servidores ya instalados lo reciben al crear la siguiente cuenta Reality (un reinicio avisado).
- Hysteria 2 con port hopping: UDP 52000-56000 → 36713 por DNAT (`nexora-hy2-hop.service`). Está activo en instalaciones nuevas y se activa o desactiva en Cuentas Hysteria 2 → 6. El enlace lleva `mport=52000-56000` solo si está activo. El rango no se solapa con ZiVPN (6000-19999), Hysteria 1 (20000-50000) ni WireGuard (51820).
- WireGuard: enlace `wireguard://` (el formato que importa la app) al crear el peer y al mostrarlo.
- El firewall ya no abre TCP 10000 (Webmin no se instala). En servidores ya instalados se cierra con `iptables -D INPUT -p tcp --dport 10000 -j ACCEPT && netfilter-persistent save`. Prueba nueva: `tests/unit/test-pending-protocols.sh`.
- Las cuentas SSH protegidas también conectan por SSL (443). La app envía la firma en un preámbulo HTTP justo después del TLS; sslh lo lleva al proxy WebSocket, que la valida y pasa al `sshd` protegido. Con firma válida, lo que llegue tras la cabecera en el mismo envío se reenvía al `sshd`. Sin firma, el proxy descarta el primer bloque como siempre, así que los payloads de inyectores no cambian.
- El instalador escribe `proxy.js` con el módulo de firma `nexora-auth.js` (sin clave configurada se comporta como antes). Al activar la protección se conserva el mensaje de status personalizado.

## 1.2.0 — 2026-12-02

- Migración de identificadores internos `hextunnel` → `nexora-tunnel` en todo el árbol: variables y claves `HEXTUNNEL_*` → `NEXORA_TUNNEL_*`, binarios `bin/hextunnel*` → `bin/nexora-tunnel*`, rutas `/etc/hextunnel`, `/var/lib/hextunnel`, `/var/log/hextunnel` y `/var/backups/hextunnel` → `/etc/nexora-tunnel`, `/var/lib/nexora-tunnel`, `/var/log/nexora-tunnel` y `/var/backups/nexora-tunnel`, unidades `hextunnel-*` → `nexora-tunnel-*`, usuarios de sistema `hextunnel-*` → `nexora-tunnel-*`, hook y cron `hex-tunnel.sh` → `nexora-tunnel.sh`, y tablas nft `inet hextunnel` / `inet hextunnel_nat` → `inet nexora_tunnel` / `inet nexora_tunnel_nat`.
- El registro de cuentas SSH `/etc/deekayvpn` pasa a `/etc/nexora-tunnel/deekayvpn/` (subdirectorio, mismos archivos) y el arranque legacy `/etc/deekaystartup` a `/etc/nexora-tunnel-startup`, con su unidad reescrita como `nexora-tunnel-startup.service`.
- Cambio limpio, sin alias: sin symlinks, sin variables viejas como fallback y sin `Alias=` en las unidades. El nuevo `nexora-tunnel update migrate` (con `--dry-run`) mueve el estado de la caja anterior: respaldo previo obligatorio, inventario que aborta sin escribir si algo no se reconoce, secretos renombrados con valores intactos y conteo verificado, unidades viejas con stop + disable + eliminación, e informe en `/var/lib/nexora-tunnel/migrations/<fecha>-<id>/report.md`.
- El valor de protocolo de la licencia se queda en `hextunnel` (`LICENSE_PRODUCT_PROTOCOL`, una sola constante documentada): el servidor de licencias es externo y no está confirmado que acepte otro valor. El nombre del archivo de clave pública `hextunnel-license-public.pem` también se conserva.
- El pin del runtime legacy `LEGACY_RUNTIME_SHA256` se recalcula con el saneador en modo `licensed` sobre el instalador saneado nuevo.
- Las rutas de protocolo sin marca (`/etc/hysteria*`, `/etc/xray`, `/etc/zivpn`, `/etc/slowdns`, `/etc/udp-custom`, `/root/udp`, `/etc/letsencrypt/live/*`) no se mueven ni se renombran; el enlace externo del README.md al repositorio web queda para otra fase.

## 1.0.0-rc.18 — 2026-08-05

- La instalación AMD64 retira y respalda configuraciones incompletas del repositorio de Cloudflare WARP antes de cualquier operación de APT.
- La clave OpenPGP oficial se descarga por HTTPS, se valida por fingerprint y se instala en un keyring dedicado utilizado mediante `signed-by`.
- Si el repositorio de Cloudflare no supera `apt-get update`, se elimina automáticamente y se comprueba que APT vuelva a funcionar sin dejar bloqueada la fase final de Webmin.
- `cloudflare-warp` y `warp-cli` se validan antes de configurar MASQUE, modo proxy y el listener local TCP 40000.
- El runtime comercial deja de continuar después de una instalación WARP fallida y elimina las llamadas a `warp-cli` cuando el binario no existe.
- Se elimina la escritura de progreso al descriptor cerrado `3`, corrigiendo el error `Bad file descriptor` del instalador visual.
- El preflight detecta una instalación heredada interrumpida mediante varios marcadores administrados y detiene únicamente sus servicios residuales antes de volver a comprobar puertos.
- La recuperación parcial excluye expresamente SSH y `systemd-resolved`; una instalación ya finalizada no detiene servicios.
- Se añaden pruebas funcionales de recuperación APT/WARP, validación criptográfica, proxy local y recuperación conservadora de servicios parciales.

## 1.0.0-rc.17 — 2026-08-05

- El preflight AMD64 reconoce como compatible UDP 53 ocupado por `systemd-resolved` únicamente cuando todos sus listeners están limitados a `127.0.0.53` o `127.0.0.54`.
- La validación de conflictos analiza todas las líneas devueltas por `ss`; un listener wildcard, público, mixto o perteneciente a otro proceso continúa bloqueando la instalación.
- SlowDNS deja de enlazarse a `0.0.0.0:53` y utiliza la IPv4 asignada a la interfaz de salida del VPS.
- La configuración heredada de dnsdist adopta el mismo enlace por interfaz, permitiendo convivir con los stubs locales de Ubuntu.
- `systemd-resolved` permanece activo y `/etc/resolv.conf` continúa administrado por el sistema.
- La dirección DNS puede fijarse mediante `NEXORA_TUNNEL_DNS_LISTEN_ADDRESS`, pero debe ser una IPv4 no-loopback asignada localmente.
- Se amplían las pruebas para cubrir listeners DNS válidos, wildcard, propietarios incorrectos y combinaciones mixtas, además del runtime saneado resultante.

## 1.0.0-rc.16 — 2026-08-04

- El preflight AMD64 reconoce como válidos los listeners TCP 22 y 299 administrados por `sshd` o `systemd`, conservando el acceso SSH durante la instalación.
- Los procesos ajenos a OpenSSH continúan bloqueando la instalación y el error muestra la línea completa del listener responsable.
- El instalador comercial adopta una interfaz decorativa con colores, estados `[•]`, `[✓]`, `[!]` y `[✗]`, y fases numeradas.
- La revisión muestra cada puerto requerido como disponible, conservado o en conflicto.
- La salida extensa de APT, DPKG, servicios y componentes se guarda en `/var/log/nexora-tunnel_install.log` para mantener limpia la terminal.
- APT, systemd, Git y las reglas de firewall muestran avances resumidos, incluyendo `Abriendo puerto <puerto>`.
- Cuando una fase falla, el instalador imprime el error completo y el contenido íntegro del registro técnico.
- Se añade una prueba de regresión para listeners OpenSSH en TCP 22/299 y rechazos por propietario, puerto o protocolo incorrectos.
- Se elimina un falso positivo de Gitleaks en una credencial ficticia utilizada únicamente por las pruebas.

## 1.0.0-rc.15 — 2026-08-04

- Las credenciales dejan de usar la IPv4 privada de la VPC como host público.
- La detección prioriza `NEXORA_TUNNEL_PUBLIC_IPV4`, la IP pública firmada en la licencia y servicios externos IPv4; se rechazan rangos privados, loopback, link-local, CGNAT y documentación.
- Al crear una cuenta SSH desde el menú, el administrador introduce y confirma una contraseña visible en lugar de recibir una contraseña aleatoria obligatoria.
- Las contraseñas SSH interactivas se validan antes de modificar usuarios y no se pasan como argumentos del proceso.
- La entrega de credenciales adopta un bloque más legible con IPv4 pública, puertos, estado y conexiones compactas `HOST:PUERTO@USUARIO:CONTRASEÑA`.
- La creación SSH comprueba y abre las reglas locales administradas para SSH, TLS y WebSocket dentro de la transacción.
- Las operaciones transaccionales de cuentas incluyen snapshot del firewall para restaurarlo si la creación falla.
- El plan de prueba documenta que las Security Lists o NSG del proveedor deben permitir los puertos además del firewall local.

## 1.0.0-rc.14 — 2026-08-04

- La actualización privada distingue entre un archivo ausente y un archivo presente sin bit ejecutable.
- `nexora-tunnel-private-install` exige que el actualizador sea un archivo regular legible, restaura su modo `0700` y lo ejecuta mediante Bash.
- Se añade una prueba funcional que reproduce un actualizador empaquetado como `0600` y confirma su ejecución y reparación a `0700`.
- El publicador de GhostDeveloperLicenseServer normaliza los modos del staging comercial y verifica los permisos ejecutables dentro del TAR.GZ antes de registrar la release.
- `rc.13` permanece funcional para instalaciones nuevas, pero su paquete comercial no puede actualizar instalaciones existentes debido al modo perdido de `bin/nexora-tunnel-private-upgrade`.

## 1.0.0-rc.13 — 2026-08-04

- El menú ARM64 adopta la estructura visual y funcional de `hex-auto-optimizado.sh`.
- Se añaden submenús para SSH, VLESS, VMESS, Trojan, Hysteria v1, Hysteria 2 y ZiVPN.
- Las cuentas pueden crearse, renovarse, eliminarse, listarse, suspenderse, reactivarse y consultarse sin abandonar el panel.
- El panel incluye conexiones activas, control de servicios, respaldos, utilidades, configuración avanzada, licencia y actualización.
- `nexora-tunnel-account show` muestra credenciales y genera enlaces de cliente para los protocolos compatibles.
- Las operaciones de cuentas Xray validan archivos temporales con sufijo `.json`, evitando el error de detección de formato de Xray.
- El gate de producción comprueba la presencia del menú, sus submenús, el comando `show` y las guardas de cuentas Xray.

## 1.0.0-rc.12 — 2026-08-04

- La política IPv4-only valida Xray usando un archivo temporal con sufijo `.json`, permitiendo que Xray detecte correctamente el formato.
- Hysteria v1 y ZiVPN también generan temporales JSON con extensión explícita para conservar el formato durante validaciones y reemplazos atómicos.
- Las rutas de configuración y binarios de la política de red pueden sobrescribirse en pruebas sin alterar los valores de producción.
- Se añade una prueba funcional con un Xray simulado que devuelve código `23` cuando el archivo temporal no termina en `.json`.
- El rollback de `rc.11` se conserva y continúa deteniendo servicios antes de restaurar sus unidades.

## 1.0.0-rc.11 — 2026-08-04

- El rollback detiene primero los servicios creados durante la transacción antes de restaurar o eliminar sus unidades systemd.
- Los servicios se apagan en orden inverso de registro para terminar dependientes antes que servicios auxiliares.
- Si una unidad queda `LoadState=not-found` pero mantiene procesos activos, el rollback intenta `stop`, `TERM` y finalmente `KILL` de forma limitada a esa unidad administrada.
- Antes del preflight, una nueva instalación limpia servicios residuales registrados en la última transacción `ROLLED_BACK`.
- Se añade una prueba de regresión que impide detener servicios preexistentes activos como SSH y valida el orden `quiesce -> archivos -> IPv6 -> firewall -> servicios -> usuarios`.

## 1.0.0-rc.10 — 2026-08-04

- La espera de APT/DPKG ahora consulta los locks reales mediante `fuser` o `lslocks`.
- El daemon permanente `unattended-upgrade-shutdown --wait-for-signal` deja de bloquear falsamente la instalación.
- El diagnóstico muestra únicamente procesos que poseen un lock del gestor de paquetes; ya no incluye el propio proceso `awk` usado para construir el mensaje.
- La caché verificada deja de aplicar permisos `0700` sobre directorios compartidos existentes como `/tmp`.
- Antes de ejecutar APT o DPKG se comprueba y, si es necesario, se restaura `/tmp` como `root:root` con modo `1777`.
- Se añaden pruebas de regresión para el vigilante sin lock, la descarga de ZiVPN a un archivo directo en un directorio compartido y la reparación de permisos temporales.
- Los timeouts internos de APT permanecen como protección contra carreras entre la comprobación y la ejecución.

## 1.0.0-rc.9 — 2026-08-03

- IPv6 se deshabilita por defecto al completar la instalación, después de fijar los listeners públicos administrados a IPv4.
- La política IPv4-only se omite si la sesión SSH actual usa IPv6, evitando cortar el acceso administrativo.
- El rollback restaura el archivo `sysctl`, el estado runtime previo de IPv6 y las configuraciones de listeners.
- Xray, Sing-box, Hysteria 2 y ZiVPN se descargan anticipadamente en paralelo mientras se instalan los primeros módulos.
- La caché persistente solo reutiliza artefactos que vuelven a superar el SHA-256 oficial o fijado por el `component-lock`.
- Las descargas paralelas se cancelan limpiamente cuando una transacción falla o finaliza.
- Se añade una prueba de regresión para la detección de sesiones SSH IPv6, caché verificada, materialización por URL y rechazo de artefactos corruptos.
- La implementación toma como referencia funcional `hex-auto-optimizado.sh`, manteniendo la arquitectura Bash modular y transaccional.

## 1.0.0-rc.8 — 2026-08-03

- La espera de APT/DPKG muestra cada 15 segundos el proceso detectado, PID, estado, tiempo transcurrido y límite restante.
- La instalación muestra fase, porcentaje y duración para cada módulo resuelto.
- El runtime visible se mantiene separado del núcleo común para no alterar servicios que cargan configuración en modo de solo lectura.
- Se amplía la prueba de regresión del gestor de paquetes para cubrir el diagnóstico del proceso y la salida de progreso.
- La mejora toma como referencia la interfaz del fuente `hex-auto-optimizado.sh`.

## 1.0.0-rc.7 — 2026-08-03

- Todas las operaciones `apt`, `apt-get` y `dpkg` del framework esperan de forma acotada a que finalicen `unattended-upgrades` u otras operaciones del gestor de paquetes.
- APT recibe `DPkg::Lock::Timeout` y `APT::Update::Lock::Timeout` como segunda protección contra carreras entre la comprobación y la ejecución.
- El instalador no elimina archivos lock ni termina procesos del sistema para forzar el acceso al gestor de paquetes.
- Se añade una prueba de regresión con APT, DPKG y `unattended-upgr` simulados.
- Las comprobaciones de release dejan de estar acopladas a un número `rc` escrito manualmente.

## 1.0.0-rc.6 — 2026-08-03

- `load_runtime_config` ya no intenta recrear ni cambiar permisos de `/etc/nexora-tunnel` cuando el directorio existe.
- Los servicios systemd con `ProtectSystem=full` o `ProtectSystem=strict` pueden cargar configuración sin fallar por filesystem de solo lectura.
- Se añade una prueba de regresión específica para carga de configuración en runtime confinado.
- El rollback omite unidades eliminadas, limpia estados `failed/not-found` y evita advertencias falsas de restauración.

## 1.0.0-rc.5 — 2026-08-03

- La publicación fija por separado las URLs y los SHA-256 de ZiVPN para AMD64 y ARM64.
- El instalador ARM64 usa el checksum incluido en la release y ya no depende de que GitHub publique el campo `digest`.
- El gate de producción exige artefactos ZiVPN verificables para ambas arquitecturas.
- Se añade una prueba de regresión para impedir que el checksum AMD64 se elimine sin sustituirse por el checksum ARM64.

## 1.0.0-rc.4 — 2026-08-03

- La expiración de la key se considera únicamente el límite para realizar la primera activación.
- Una instalación activada continúa operativa y renovando leases después del vencimiento de la key, hasta una revocación administrativa.
- Las actualizaciones utilizan `activation.token`; la key original ya no se conserva ni se reutiliza.
- El estado local registra activación permanente, fecha de activación y reseller firmado.
- Los menús AMD64 y ARM64 muestran `Activación: permanente` y el reseller correspondiente.
- `nexora-tunnel-license status` distingue el vencimiento informativo de la key del estado permanente de la instalación.
- Las pruebas ejercitan una renovación real después de vencer artificialmente la key.

## 1.0.0-rc.3 — 2026-08-01

- El runtime de actualización renueva el panel ARM64 desde el paquete instalado.
- El wrapper del menú AMD64 se reconstruye de forma segura sin sobrescribir el menú original.
- El bootstrap de actualización valida sintaxis Bash antes de ejecutarse.
- Las pruebas de licencia exigen que la actualización conserve y refresque el menú correspondiente a la arquitectura.
- La publicación comercial ejecuta el gate completo de producción antes de registrar el paquete.

## 1.0.0-rc.2 — 2026-08-01

- Distribución comercial protegida mediante key, autorización por IP, nonce y timestamp.
- Descarga privada temporal, de un solo uso y verificada mediante firma RSA y SHA-256.
- Runtime de licencia con `status`, `renew`, `remaining` y renovación periódica mediante systemd.
- Actualización privada transaccional mediante `nexora-tunnel-upgrade`.
- Soporte de producción para `arm64/aarch64` en Debian 12 y Ubuntu 22.04/24.04.
- Instalación ARM64 mediante perfil modular nativo en lugar del instalador heredado AMD64.
- Perfil ARM64 con SSH/TLS, Xray, Hysteria v1, Hysteria 2, ZiVPN y Webmin.
- Sing-box y ZiVPN seleccionan el artefacto ARM64 y verifican el digest SHA-256 publicado por GitHub.
- Panel `menu` específico para ARM64 con estado, diagnóstico, cuentas, licencia y actualización.
- Validación de compatibilidad de cada módulo antes de modificar el VPS.
- UDP Custom, SlowDNS heredado, SlipStream dependiente de SlowDNS y `legacy-all` permanecen bloqueados en ARM64 hasta disponer de artefactos oficiales, reproducibles y verificables.

## 1.0.0-rc.1 — 2026-07-26

- Arquitectura Bash manual y modular; sin generadores Python.
- Instalador transaccional con respaldo, validación y rollback.
- Bloqueo global con `flock` para impedir instalaciones, desinstalaciones, actualizaciones o rollbacks simultáneos.
- Preflight de root, plataforma, arquitectura, systemd, reloj, RAM, disco, red y puertos.
- Soporte de producción delimitado a Debian 12, Ubuntu 22.04 LTS y Ubuntu 24.04 LTS sobre amd64.
- Firewall reversible compatible con UFW, nftables e iptables.
- Módulos SSH/TLS, Xray, Hysteria v1, Hysteria 2, UDP Custom, SlowDNS, SlipStream, ZiVPN y Webmin.
- SSLH aislado de los defaults incompatibles de Debian/Ubuntu mediante una unidad y configuración propias.
- Compatibilidad con SSLH 1.20 usando la forma estricta `-F/ruta` y con SSLH 1.22 en Ubuntu 24.04.
- Generación TLS compatible con hostnames largos y validación OpenSSH portable.
- HAProxy gRPC con PID dentro de su `RuntimeDirectory` de systemd.
- Hysteria 2 con usuario dedicado, TLS privado, validación temporal controlada y permisos de cuenta conservados.
- Centro `nexora-tunnel doctor`, `nexora-tunnel preflight`, versionado central y monitor periódico sanitizado.
- Gestión centralizada de cuentas, expiración, suspensión, reanudación y auditoría.
- Respaldo verificable, cifrado opcional con age, listado y restauración protegida por hostname.
- Respaldo preventivo automático antes de restaurar.
- Actualizador por canales con manifiesto firmado y SHA-256.
- Empaquetado reproducible con manifiesto SHA-256 interno, inventario y checksum externo.
- Runbooks de operación, recuperación y distribución privada.
- Canal beta privado fijado a commits inmutables para pruebas de VPS.
- Instalador heredado sanitizado como modo de compatibilidad.

## Unreleased

- Ampliación formal de la matriz a Debian 11/Ubuntu 20.04 y arquitecturas ARM32/i386 pendiente de pruebas reales.
- Validación integral pendiente en VPS AMD64 y ARM64 limpias antes de declarar la release estable.