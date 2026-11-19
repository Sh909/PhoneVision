# Estado y cómo retomarlo

Última actualización: **19 de noviembre de 2026**. Contexto general: [`README.md`](README.md).

## Resumen

| Parte | Estado |
|---|---|
| Protocolo v1 (los 49 casos de mensajes, PIN J-PAKE) | ✅ Idéntico a Kotlin: `Tests/Interop/run.sh` → `ALL PASSED` |
| iPhone → PC/Mac por Wi-Fi (TLS, PIN, token) | ✅ Probado con el simulador |
| iPhone → Mac por cable (usbmuxd) | ✅ iPhone 15 real: 30 fps, 16–50 ms, rotación correcta |
| Mac: vista previa, controles, fotos, grabación MP4/MOV, audio, transferencias | ✅ Probado con el patrón del simulador |
| Webcam virtual «PhoneVision Camera» | ✅ Instalada y aprobada. 1080p a 30 fps con los colores exactos y «Sin señal». 720p sin confirmar |
| Rotación en vivo (girar el iPhone) | ✅ Programada. Con el iPhone vertical manda 90°. Falta verla con imagen real |
| **Cámara real del iPhone 15** | ❌ **Imagen negra** (ver abajo) |
| Android ↔ Mac por adb | ⏳ Programado, sin probar |

## Problema abierto: la cámara del iPhone 15 sale negra

Síntomas, repetidos tres veces:

1. Después de reiniciar el iPhone, la app Cámara de iOS funciona.
2. PhoneVision abre la cámara y los frames **ya salen negros de iOS**: `CamDiag luma=16`. El ISO
   (~1030) y la exposición (1/40 s) quedan congelados. Permiso concedido, app en primer plano, sin
   interrupción ni presión térmica, sin efectos de video.
3. Desde ese momento **la app Cámara de iOS también queda negra** hasta reiniciar.

Descartado:
- La configuración de captura. Probé con formato manual o preset, sin salida de foto, sin
  controles, con el formato de píxel por omisión y con la lente física en vez de la virtual. En
  todos los casos salió negro.
- Continuity Camera (la Mac no lista el iPhone) y la red (en el iPhone ya está negro).

**Hipótesis principal:** el codificador por hardware (VideoToolbox) con
`kVTVideoEncoderSpecification_EnableLowLatencyRateControl`, abierto a la vez que la cámara, deja
colgado el servicio de medios de iOS. Todas las pruebas lo usaban.

**Siguiente paso.** La build con estos interruptores ya está instalada en el iPhone. Reinicia el
iPhone, comprueba que la app Cámara funcione y haz **una** prueba:

```sh
D=00008120-001A213C0A7BA01E
# A) cámara sin codificador: ¿cambia la luma en el iPhone?
xcrun devicectl device process launch --device $D --console \
  --environment-variables '{"OS_ACTIVITY_DT_MODE":"YES","PV_DIAG_NOENCODER":"1"}' com.angelfernandez.phonevision
#    Necesita que una computadora conecte (abre PhoneVision en la Mac) para que arranque la cámara.
#    Busca las líneas "CamDiag luma=…": si la luma se mueve y el ISO cambia, el culpable es el codificador.
# B) (después de otro reinicio) codificador sin baja latencia:
#    '{"OS_ACTIVITY_DT_MODE":"YES","PV_DIAG_NOLOWLATENCY":"1"}'
```

Si A ya sale negro, el problema no es el codificador. Habría que comparar con otra app de terceros
que use la cámara (FaceTime o WhatsApp en el iPhone) para saber si el teléfono falla solo.

Interruptores de diagnóstico del iPhone (variables de entorno): `PV_DIAG_NOENCODER`,
`PV_DIAG_NOLOWLATENCY`, `PV_DIAG_NOPHOTO`, `PV_DIAG_PRESET`, `PV_DIAG_NOCONTROLS`,
`PV_DIAG_DEFAULTPIXELS` y `PV_FORCE_FORMAT`. En el simulador también existe `-PV_DIAG_ROTATION 90`
(argumento de arranque).

**Cuidado:** cada prueba fallida deja la cámara del iPhone atascada hasta reiniciarlo. Haz una
prueba por reinicio.

## Cambios importantes de hoy

- La lente por defecto es la **«Principal fija»** (física) y los tamaños estándar usan **presets**.
  La cámara virtual multilente y los formatos manuales solo se usan si se piden.
- Se corrigió el selector de lente de la Mac, que se activaba solo al mostrarse y reiniciaba la
  cámara. Si la Mac recuerda una lente que el teléfono no tiene, la olvida.
- Rotación en vivo: el iPhone manda un nuevo `StreamStarted` al girarlo (con 0,6 s de espera).
- Reintentos con espera creciente y sin reconfigurar la cámara si nada cambió.
- Bundle id `com.angelfernandez.phonevision`, equipo `TD8HH27CU5`, Mac registrada como
  dispositivo de desarrollo.

## Para retomar

```sh
cd "/Users/angelf/Documents/Phone Vision"
open "Phone Vision.xcodeproj"            # destino "My Mac" para la Mac, el iPhone para el teléfono
Tests/Interop/run.sh                       # compatibilidad con Kotlin
# Mac con webcam virtual: compilar y copiar a /Applications (macOS solo usa extensiones desde ahí)
```

Con el simulador (sin tocar la cámara real) se prueba todo con el patrón: abre la app en el
«iPhone 17» del simulador y en la Mac conecta a `127.0.0.1:47800`
(`PHONEVISION_CONNECT_TCP=127.0.0.1:47800`).
