# Protección de cuentas (solo app Nexora Tunnel VPN)

Menú → `07` Configuración → `10` Protección de cuentas.

Una cuenta **protegida** solo se conecta desde una app que envía la firma
del producto. Cualquier otra app (HTTP Injector, v2rayNG, NetMod, etc.) es
rechazada aunque tenga el usuario, la contraseña o el UUID correctos. Las
cuentas no protegidas funcionan como siempre.

## Qué queda abierto y qué queda cerrado

| Cuenta protegida | Conecta por | Bloqueado |
|---|---|---|
| SSH | SSH-WebSocket en 80, 8080, 8880 y 443 (y 25, 2082, 2086), con la firma en la petición | SSH directo, SSL/Stunnel, Squid, SlowDNS y SSH-WS sin firma |
| VLESS | WS `/nx-vless` y HTTPUpgrade `/nx-vless-hup` (443 TLS y 80) | WS/HUP normales, gRPC, XHTTP, TCP-HTTP y Reality |
| VMess | WS `/nx-vmess` y HTTPUpgrade `/nx-vmess-hup` | lo mismo |
| Trojan | WS `/nx-trojan` | Trojan WS normal |

Hysteria 2, TUIC, WireGuard, OpenVPN y los demás protocolos no tienen
dónde llevar la firma, así que la protección no se aplica a ellos.

## Funcionamiento en el servidor

- **SSH.**
  - El `sshd` principal lleva `DenyGroups nexora-protected`, y toda cuenta protegida está en ese grupo.
  - El proxy SSH-WebSocket (`/etc/socksproxy/proxy.js`) envía la conexión a un segundo `sshd`, que solo escucha en `127.0.0.1:10022` y solo admite ese grupo. Solo lo hace si la cabecera `X-Nexora-Auth` es válida.
  - Sin firma, la conexión va al `sshd` principal, que rechaza a la cuenta protegida.
- **Xray.**
  - La cuenta sale de todos los inbounds normales y entra en los `nx-*`.
  - Xray reenvía las rutas `/nx-*` (fallback con PROXY v2) a la compuerta `nexora-gate` (`127.0.0.1:10200`).
  - La compuerta responde `404` a toda petición sin firma válida.
  - Las entradas originales se guardan, y al quitar la protección la cuenta vuelve exactamente a donde estaba.
- **Clave.**
  - Se escribe oculta y dos veces, y se guarda en `/etc/nexora-tunnel/protect/hmac.key` con permisos `0640 root:nexora-gate`.
  - El panel nunca la muestra. Solo enseña una **huella** de 12 caracteres para compararla con la de la app.
  - Se exigen al menos 32 caracteres, sin espacios.

## Firma que debe enviar la app

```
X-Nexora-Auth: v1.<hex( HMAC-SHA256( clave, "nexora-v1:" + credencial ) )>
```

| Cuenta | credencial |
|---|---|
| SSH | nombre de usuario |
| VLESS / VMess | UUID |
| Trojan | contraseña |

La firma es fija para cada cuenta: Xray envía cabeceras estáticas en cada
conexión, así que no puede depender de la hora.

- **SSH-WebSocket:** añadir la línea `X-Nexora-Auth: …` al payload, antes del `[crlf][crlf]` final.
- **Xray:** añadir `"headers": {"X-Nexora-Auth": "…"}` dentro de `wsSettings` o de `httpupgradeSettings`.
- **Cuándo enviarla:** la app sabe que debe firmar cuando la ruta empieza por `/nx-`. Para SSH, enviarla siempre es inofensivo: con una cuenta normal la firma no coincide y la conexión sigue al `sshd` principal.

Ejemplo en Kotlin:

```kotlin
fun nexoraAuth(key: ByteArray, credential: String): String {
    val mac = javax.crypto.Mac.getInstance("HmacSHA256")
    mac.init(javax.crypto.spec.SecretKeySpec(key, "HmacSHA256"))
    val sig = mac.doFinal("nexora-v1:$credential".toByteArray(Charsets.UTF_8))
    return "v1." + sig.joinToString("") { "%02x".format(it) }
}
// Huella para comparar con la del panel:
// sha256("nexora-fp:" + clave) → primeros 12 caracteres hex.
```

## Límites de seguridad

- **La clave puede extraerse.** Cualquier clave incluida en un APK puede sacarse con ingeniería inversa. Ofuscarla (R8, NDK, cifrado en tiempo de ejecución) eleva el costo, pero no lo impide. Si la clave se filtra, cámbiela en el panel (opción `01`) y publique una versión nueva de la app: todas las firmas cambian a la vez.
- **El tráfico por el puerto 80 viaja sin TLS.** En los puertos 80, 8080 y 8880 la cabecera puede verse en la red. Quien la capture solo puede reutilizarla con esa misma cuenta, de la que ya conocería las credenciales. Use 443 siempre que sea posible.
- **Las sesiones abiertas se cierran.** Al proteger una cuenta, sus sesiones actuales terminan y el cliente debe reconectar con la app.
