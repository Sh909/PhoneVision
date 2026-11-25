# PhoneVision

Usa la cámara del **iPhone** como cámara de alta calidad en la **Mac**: vista previa en vivo por
cable o Wi-Fi, control remoto de la cámara, fotos y grabación, audio y webcam virtual. Es solo para
el ecosistema de Apple: una app universal con dos papeles.

- **En el iPhone**: captura la cámara (AVFoundation), codifica en H.264/H.265 por hardware
  (VideoToolbox) y espera a la Mac por cable (usbmuxd) o por Wi-Fi (TLS, Bonjour y emparejamiento
  por PIN).
- **En la Mac**: encuentra los iPhone, muestra la vista previa (decodificación por hardware) y
  controla la cámara a distancia. También toma fotos, graba sin recodificar, reproduce el audio,
  transfiere archivos y publica la webcam virtual «PhoneVision Camera».

Requisitos: iOS 27.2 y macOS 27.2 o posteriores, en iPhone y Mac con Apple Silicon.

## Estructura

| Ruta | Contenido |
|---|---|
| `Phone Vision/Shared/Protocol` | Protocolo v1: protobuf mínimo, los 29 mensajes, tramas, `VideoPacket`, NAL, ClockSync |
| `Phone Vision/Shared/Pairing` | Emparejamiento por PIN: J-PAKE (RFC 8236, grupo NIST 3072) con enteros grandes propios, channel binding y tokens |
| `Phone Vision/Shared/Transport` | `FramedConnection` sobre `NWConnection` (TCP, TLS o túnel USB), cola que descarta por GOP, handshake |
| `Phone Vision/Shared/Media` | Annex-B ↔ AVCC, codificador de video y codificador AAC |
| `Phone Vision/Shared/Policies.swift` | Bitrate adaptativo, protección térmica, sobrecarga y geometría de tocar para enfocar |
| `Phone Vision/Phone` | App del iPhone: identidad TLS (llave P-256 en el llavero y certificado autofirmado), servidor, sesión, cámara, grabación, fotos, UI |
| `Phone Vision/Desktop` | App de la Mac: usbmuxd, Bonjour, cliente, decodificador, grabador MP4/MOV, audio, UI |
| `Phone Vision/Desktop/VirtualCamera` | Instalación de la webcam virtual y envío de fotogramas a su *sink* |
| `CameraExtension` | Webcam virtual: extensión de sistema CoreMediaIO («PhoneVision Camera») |
| `Config` | `Info.plist` (Bonjour), entitlements de la app de Mac y de la extensión |
| `Tests/Protocol` | Pruebas del protocolo y del emparejamiento (Swift, sin dispositivos) |

## Compilar y ejecutar

Abre `Phone Vision.xcodeproj` en Xcode 27. El target **Phone Vision** compila para iPhone y para Mac:

- **iPhone**: conéctalo, elígelo como destino y ejecuta (⌘R).
- **Mac**: elige **«My Mac»** (no «Designed for iPad») y ejecuta. Para usar la webcam virtual, copia
  la app a /Applications (ver abajo).
- **Simulador de iOS**: no tiene cámara, así que la app transmite un **patrón de prueba** con un tono
  de 440 Hz. Sirve para probarlo todo con la app de Mac en la misma máquina.

Firma: equipo `TD8HH27CU5`, bundle id `com.angelfernandez.phonevision`. La app de Mac no usa sandbox
porque necesita `/var/run/usbmuxd` para la conexión por cable.

```sh
Tests/Protocol/run.sh     # pruebas del protocolo y del emparejamiento → ALL PASSED
Tests/UI/run.sh           # arrastra los sliders de la app de Mac con el ratón y mide saltos y movimiento
```

## Uso

1. En el iPhone abre PhoneVision y acepta los permisos de cámara, micrófono y red local. **Deja la
   app en primer plano**: iOS pausa la cámara en segundo plano.
2. En la Mac abre PhoneVision:
   - **Por cable**: el iPhone aparece en *Por cable*. Con *Conectar automáticamente*, si hay uno
     solo, se conecta solo.
   - **Por Wi-Fi**: aparece en *iPhone en la red* (Bonjour), o escribe su IP en *Conexión manual*. La
     primera vez, el iPhone muestra un PIN de 6 dígitos que escribes en la Mac. Las siguientes veces
     entra sin PIN.
   - Si el mismo iPhone está por cable y por Wi-Fi, la Mac prefiere el cable y cambia sola al
     conectarlo o desconectarlo.
3. Panel derecho:
   - **Video**: presets, resolución, fps, códec, bitrate y audio.
   - **Cámara**: lente, zoom, enfoque, exposición, balance de blancos (automático, presets o
     **manual en Kelvin con tinte**), calidez y matiz, **estabilización** (apagada, estándar,
     cinematográfica, extendida o baja latencia, según la lente), **enfoque suave**, enfoque y
     exposición en caras, **video HDR**, **realce con poca luz**, estado del **desenfoque de fondo** y
     linterna.
   - **Guías** (como un monitor de cámara; solo en la vista previa, no se graban ni salen por la
     webcam): **guía de proporción** (16:9, 4:3, 1:1, 4:5, 9:16, 2.39:1), **cuadrícula** de tercios,
     **nivel** del horizonte (con el giroscopio del iPhone), **asistencia de enfoque** (focus
     peaking, con color y sensibilidad), **cebras** de sobreexposición, **histograma** y **espejo**.
   - **Capturar**: webcam virtual, foto a resolución completa (con temporizador y ráfaga), grabar en
     la Mac o en el iPhone, transferir.
   - **Audio**: escuchar, volumen y salida.
4. **Clic en la imagen** para enfocar y medir la luz en ese punto. Al girar el iPhone, la imagen se
   endereza sola.
5. **Desenfoque de fondo**: iOS no deja que una app lo active por código. En el iPhone, PhoneVision →
   *Desenfoque de fondo y efectos de video…* (o Centro de control → Efectos de video); la Mac muestra
   si está activo. Depende de la lente y el formato (suele ir con la frontal a 1080p o menos).
6. Atajos: ⌘P foto, ⌘R grabar/parar, ⌘G girar 90°, ⌘K webcam virtual, ⌘D desconectar.

Archivos en la Mac: `~/Pictures/PhoneVision` y `~/Movies/PhoneVision` (se pueden cambiar). En el
iPhone: app Fotos y *Archivos → En mi iPhone → PhoneVision*.

## Webcam virtual

La Mac publica la cámara **«PhoneVision Camera»** para FaceTime, Zoom, Teams, Meet, OBS, etc.

1. Copia la app a **/Applications** (macOS solo instala extensiones desde ahí) y ábrela desde ahí.
2. *Capturar → Webcam virtual → Instalar cámara virtual*.
3. Apruébala en **Ajustes del Sistema → General → Ítems de inicio y extensiones → Extensiones de
   cámara → PhoneVision Camera**. Esto se hace una sola vez.
4. Activa *Enviar el video a «PhoneVision Camera»* (o pulsa ⌘K) y elige «PhoneVision Camera» en la
   otra app.

El video se gira derecho y se ajusta a 1920×1080 en la GPU. Sin iPhone conectado, o con la app
cerrada, muestra «Sin señal». Al recompilar, vuelve a copiar la app a /Applications. Si cambia la
extensión, macOS pide aprobarla otra vez.

## Qué se probó

- **Protocolo y emparejamiento** (`Tests/Protocol`): los 49 casos de mensajes (todos los tipos) se
  codifican y decodifican sin pérdidas. El PIN correcto empareja; un PIN incorrecto o un
  intermediario (certificado distinto) se rechazan.
- **Mac ↔ iPhone (simulador)**: 30 fps decodificados por hardware, PIN escrito en la Mac, audio AAC,
  grabación MP4 con H.264 + AAC sin recodificar, foto transferida, reconexión automática y webcam
  virtual leída desde otra app (1080p, 30 fps, colores exactos y «Sin señal»).
- **Mac ↔ iPhone 15 real**: por cable (usbmuxd), 30 fps con las 4 cámaras y sus controles. Por
  Wi-Fi (25/11):
  - **imagen real a 1080p30 con ~50 ms** de latencia total (iPhone 45 ms, red 4 ms), sin descartes;
  - **foto** de 4224×2376 transferida, con la orientación EXIF correcta;
  - **grabación en la Mac** sin recodificar: MP4 1080p30, 5,0 s, con la indicación de giro;
  - **webcam virtual** a 30 fps con la imagen real;
  - **rotación en vivo**: al poner el iPhone horizontal pasó de 90° a 0° sin cortar el video, y la
    imagen se vio derecha.
  - por **cable** con imagen real: ~43 ms de latencia total (cable 0,9 ms);
  - **nivel, temperatura y tinte manuales, estabilización, asistencia de enfoque y cebras** comprobados
    en la cámara real. El histograma y las guías, con el patrón del simulador.

## Pendiente / limitaciones

- Falta probar con la cámara real: la grabación en el iPhone (con «Transferir»), el audio del
  micrófono, el desenfoque de fondo (con la lente frontal) y la webcam dentro de FaceTime, Zoom u OBS. El formato 720p
  de la webcam no quedó comprobado.
- **El modo de baja latencia del codificador de VideoToolbox está apagado.** En el iPhone 15 con
  iOS 27 dejaba la cámara en negro para todas las apps hasta reiniciar (ver `ESTADO.md`). Sin él, la
  latencia es la misma.
- **Exposición y enfoque manuales**: iOS no los permite en la cámara virtual multilente
  («Principal», con 0.5x/1x). Para ISO, obturación y foco manuales, elige «Principal fija» (la lente
  por defecto).
- OIS no se expone por separado en iOS (solo EIS). Las fotos son JPEG.
- En el simulador el codificador añade ~440 ms (en el iPhone real ~45 ms). No es representativo.

## Diagnóstico

App de Mac (Xcode → Scheme → Run → Environment):

| Variable | Efecto |
|---|---|
| `PHONEVISION_CONNECT=ip[:puerto]` | Conecta por Wi-Fi al arrancar |
| `PHONEVISION_CONNECT_TCP=host:puerto` | TCP sin cifrar (por ejemplo `127.0.0.1:47800`, el simulador) |
| `PHONEVISION_PIN=123456` | Responde el PIN automáticamente |
| `PHONEVISION_AUDIO=1` | Pide audio |
| `PHONEVISION_LENS=Frontal` | Elige la lente por nombre |
| `PHONEVISION_STATS_FILE=/ruta` | Escribe las estadísticas cada segundo (fps, latencias, luminancia media) |
| `PHONEVISION_INSTALL_VCAM=1` / `PHONEVISION_VCAM=1` | Pide instalar la webcam virtual / la activa al arrancar |

App del iPhone: `PV_LOWLATENCY=1`, `PV_DIAG_NOENCODER`, `PV_DIAG_NOPHOTO`, `PV_DIAG_PRESET`,
`PV_DIAG_NOCONTROLS`, `PV_DIAG_DEFAULTPIXELS`, `PV_FORCE_FORMAT`. Los registros `CamDiag` muestran la
luminancia del fotograma crudo y el estado de la cámara. En el simulador también existe
`-PV_DIAG_ROTATION 90`.
