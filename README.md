# PhoneVision para iPhone y Mac

Versión para Apple de [PhoneVision](../../Programacion/PhoneVision). Es **una sola app universal**:

- **En el iPhone/iPad** hace de *teléfono*: cámara (AVFoundation), codificación H.264/H.265 por
  hardware (VideoToolbox) y servidores USB y Wi-Fi/TLS, con Bonjour y emparejamiento por PIN.
- **En la Mac** hace de *computadora*: descubre teléfonos, muestra la vista previa (decodificación
  por hardware) y controla la cámara a distancia. También toma fotos, graba sin recodificar, reproduce
  el audio y transfiere archivos.

Usa **el mismo protocolo v1** que la versión Android/Windows/Linux, byte por byte. Por eso las
cuatro combinaciones funcionan:

| Teléfono → Computadora | Mac | PC Windows/Linux |
|---|---|---|
| **iPhone** | USB (usbmuxd) y Wi-Fi | Wi-Fi (por USB no: el PC solo usa adb) |
| **Android** | USB (adb) y Wi-Fi | ya existía |

## Estructura

| Ruta | Contenido |
|---|---|
| `Phone Vision/Shared/Protocol` | Protobuf mínimo compatible con kotlinx.serialization, los 29 mensajes, tramas, `VideoPacket`, NAL, ClockSync |
| `Phone Vision/Shared/Pairing` | Enteros grandes (Montgomery), **J-PAKE idéntico al de BouncyCastle** (grupo NIST 3072), channel binding y tokens |
| `Phone Vision/Shared/Transport` | `FramedConnection` sobre `NWConnection` (TCP, TLS o túnel USB), cola GOP-aware, handshake |
| `Phone Vision/Shared/Media` | Annex-B ↔ AVCC, codificador de video de baja latencia, codificador AAC |
| `Phone Vision/Shared/Policies.swift` | Bitrate adaptativo (AIMD), política térmica, sobrecarga y geometría de tocar para enfocar (portados de Android) |
| `Phone Vision/Phone` | App del iPhone: identidad TLS (llave P-256 en el llavero + certificado X.509 autofirmado), servidor, sesión, cámara, grabación, fotos, UI |
| `Phone Vision/Desktop` | App de la Mac: usbmuxd, adb, Bonjour, cliente, decodificador, grabador MP4/MOV, audio, UI |
| `Config/Info.plist` | `NSBonjourServices` (se combina con las claves que genera Xcode) |
| `CameraExtension` | Webcam virtual: extensión de sistema CoreMediaIO («PhoneVision Camera»), target `CameraExtension` |
| `Phone Vision/Desktop/VirtualCamera` | Instalación de la extensión y envío de frames a su *sink* |
| `Tests/Interop` | Pruebas contra la implementación Kotlin real (jar del PC) |

## Compilar y ejecutar

Abre `Phone Vision.xcodeproj` en Xcode 27. El target **Phone Vision** es multiplataforma:

- **Mac**: elige *My Mac* y ejecuta (⌘R).
- **iPhone**: conéctalo, elígelo como destino y ejecuta. La firma usa el equipo `TD8HH27CU5` y el
  bundle id `com.angelfernandez.phonevision`.
- En el **simulador de iOS** no hay cámara: la app transmite un **patrón de prueba** con un tono de
  440 Hz. Sirve para probar todo con la app de Mac en la misma máquina.

La app de Mac no usa sandbox, porque necesita `/var/run/usbmuxd` y el servidor de adb.

## Webcam virtual (Mac)

La Mac publica la cámara **«PhoneVision Camera»** para Zoom, Teams, Meet, FaceTime, OBS, etc.

1. Copia la app a **/Applications** (macOS solo instala extensiones desde ahí) y ábrela desde ahí.
2. *Capturar → Webcam virtual → Instalar cámara virtual*.
3. Apruébala en **Ajustes del Sistema → General → Ítems de inicio y extensiones → Extensiones de
   cámara → PhoneVision Camera**. Esto se hace una sola vez.
4. Activa *Enviar el video a «PhoneVision Camera»* (o pulsa ⌘K). Elige «PhoneVision Camera» en la
   otra app.

El video se gira derecho y se ajusta a 1920×1080 en la GPU. Si no hay teléfono conectado, o la app
está cerrada, la cámara muestra «Sin señal» en lugar de colgarse. Al recompilar en Xcode, vuelve a
copiar la app a /Applications. Si cambia la extensión, se pide aprobarla otra vez.

## Uso

1. En el iPhone abre PhoneVision y acepta los permisos de cámara, micrófono y red local. **Deja la
   app en primer plano**: iOS pausa la cámara en segundo plano.
2. En la Mac abre PhoneVision:
   - **Por cable**: el iPhone (o un Android con la depuración USB activada) aparece en *Por cable
     USB*. Con *Conectar automáticamente*, si hay uno solo, se conecta solo.
   - **Por Wi-Fi**: aparece en *Teléfonos en la red* (Bonjour) o escribe su IP en *Conexión manual*.
     La primera vez, el teléfono muestra un PIN de 6 dígitos que escribes en la Mac.
3. Panel derecho: **Transmisión** (presets, resolución, fps, códec, bitrate, audio), **Cámara** (lente,
   zoom, enfoque, exposición, balance de blancos, calidez/matiz, linterna, EIS), **Capturar** (foto a
   resolución completa con temporizador/ráfaga, grabar en la Mac o en el teléfono, transferir) y
   **Audio** (escuchar, volumen, dispositivo de salida).
4. **Clic en la imagen** para enfocar y medir la luz en ese punto. Atajos: ⌘P foto, ⌘R grabar/parar,
   ⌘G girar 90°, ⌘K webcam virtual, ⌘D desconectar.

Archivos en la Mac: `~/Pictures/PhoneVision` y `~/Movies/PhoneVision` (se pueden cambiar). En el
iPhone: app Fotos y *Archivos → En mi iPhone → PhoneVision*.

## Qué se probó

- **Protocolo**: los 49 casos de mensajes (todos los tipos) producen los mismos bytes que Kotlin, y Kotlin los decodifica
  (`Tests/Interop/run.sh`).
- **Emparejamiento J-PAKE** Swift ↔ Kotlin en los dos sentidos. Un PIN incorrecto y un intermediario
  (huella distinta) se rechazan.
- **iPhone (simulador) ↔ PC (código Kotlin real)**: USB y Wi-Fi/TLS, emparejamiento con PIN, reconexión
  con token sin PIN, H.264 y H.265, Ping/Pong, DeviceStatus, foto + transferencia y audio AAC (47 paquetes/s).
- **Mac ↔ iPhone (simulador)**: video a 30 fps decodificado por hardware, PIN escrito en la Mac, audio,
  grabación MP4 con pistas H.264 + AAC sin recodificar (se verificó que se reproduce) y foto transferida.
  También la reconexión automática a un teléfono emparejado y el paso a Wi-Fi cuando el dispositivo
  USB no responde.
- **Mac ↔ iPhone 15 real por cable (usbmuxd)**: conexión, 30 fps, latencia de 16–50 ms, las 4
  cámaras con sus controles y la rotación (vertical = 90°). **Pero la imagen de la cámara llega
  negra**, ya desde iOS: luma 16 e ISO y exposición congelados. Al mismo tiempo, la app Cámara de
  iOS también quedó negra o congelada. El sistema de cámara del iPhone se atasca hasta reiniciarlo
  (ver *Pendiente*).

## Pendiente / limitaciones

- **Cámara del iPhone 15 en negro**: falta confirmar si el teléfono falla solo o si algo de cómo
  abría la cámara dispara el fallo en iOS. Después de reiniciar, la app Cámara de iOS funcionó;
  al abrirla PhoneVision por primera vez, todas las apps quedaron en negro. Por eso ahora la app
  usa por defecto la lente física principal y presets estándar (como la app de ejemplo de Apple),
  y solo usa la cámara virtual multilente o formatos manuales cuando se piden. Falta probarlo
  después de reiniciar. Diagnóstico en el iPhone: los registros `CamDiag` (luma del frame crudo,
  ISO, permisos e interrupciones) y las variables `PV_DIAG_NOPHOTO`, `PV_DIAG_PRESET`,
  `PV_DIAG_NOCONTROLS`, `PV_DIAG_DEFAULTPIXELS` y `PV_FORCE_FORMAT`.
- **Webcam virtual**: probada con el patrón del simulador, leyéndola desde otra app con
  AVFoundation: 1080p a 29,9 fps con los colores exactos y «Sin señal» al cerrar la app. El formato
  720p no quedó comprobado: el lector de prueba siguió recibiendo 1080p. En FaceTime se vio
  imagen, pero era el patrón de prueba (la Mac pedía esa lente por un error del selector, ya
  corregido), no la cámara real. Falta probarla en Zoom y OBS.
- **Exposición y enfoque manuales**: iOS no los permite en las cámaras virtuales (la «Principal» con
  0.5x/1x). Para tener ISO, obturación y foco manuales, elige la lente «Principal fija».
- OIS no se expone por separado en iOS (solo EIS). Las fotos son JPEG.
- En el simulador, el codificador H.264 añade ~440 ms (en la Mac nativa son 3 ms y en el iPhone real
  ~45 ms). No es representativo.
- Android ↔ Mac por adb está programado, pero no se probó (no había un Android conectado).

## Diagnóstico

Variables de entorno de la app de Mac (Xcode → Scheme → Run → Environment):

| Variable | Efecto |
|---|---|
| `PHONEVISION_CONNECT=ip[:puerto]` | Conecta por Wi-Fi al arrancar |
| `PHONEVISION_CONNECT_TCP=host:puerto` | TCP sin cifrar (por ejemplo `127.0.0.1:47800` del simulador o un `adb forward`) |
| `PHONEVISION_PIN=123456` | Responde el PIN automáticamente |
| `PHONEVISION_AUDIO=1` | Pide audio |
| `PHONEVISION_LENS=Frontal` | Elige la lente por nombre |
| `PHONEVISION_STATS_FILE=/ruta` | Escribe las estadísticas cada segundo (fps, latencias, luminancia media) |
| `PHONEVISION_INSTALL_VCAM=1` / `PHONEVISION_VCAM=1` | Pide instalar la webcam virtual / la activa al arrancar |
| `PHONEVISION_ADB=/ruta/adb` | adb concreto (si no, se busca en el SDK de Android y en Homebrew) |
