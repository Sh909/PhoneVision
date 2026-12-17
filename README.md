# PhoneVision

Usa la cámara del **iPhone** como cámara de alta calidad en la **Mac**: vista previa en vivo por
cable o Wi-Fi, control remoto de la cámara, fotos y grabación, audio y webcam virtual. En la Mac es
además un pequeño **estudio en directo** al estilo de OBS: captura de pantalla, escenas, imágenes,
GIF animados y textos encima, llave de croma, mezclador de audio, modo estudio, repetición
instantánea y emisión RTMP a YouTube o Twitch. Es solo para el ecosistema de Apple: una app
universal con dos papeles.

- **En el iPhone**: captura la cámara (AVFoundation), codifica en H.264/H.265 por hardware
  (VideoToolbox) y espera a la Mac por cable (usbmuxd) o por Wi-Fi (TLS, Bonjour y emparejamiento
  por PIN).
- **En la Mac**: encuentra los iPhone, muestra la vista previa (decodificación por hardware) y
  controla la cámara a distancia. También toma fotos, graba sin recodificar, reproduce el audio,
  transfiere archivos y publica la webcam virtual «PhoneVision Camera» y el micrófono virtual
  «PhoneVision Micrófono». También usa sus propias cámaras y captura la pantalla.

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
| `Phone Vision/Desktop/Client` | App de la Mac, estado: cliente del iPhone, escenas, perfiles, imágenes, captura, audio, atajos, modo estudio, directo, repetición |
| `Phone Vision/Desktop/Media` | Decodificador, compositor (recuadro, lienzo, imágenes), fondo, croma, recorte del presentador, mezclador y filtros de audio, grabador MP4/MOV, captura de pantalla, GIF, textos |
| `Phone Vision/Desktop/Live` | RTMP/RTMPS propio (AMF0, saludo, publicación) y codificación para la emisión |
| `Phone Vision/Desktop/Discovery` | usbmuxd (cable) y Bonjour (Wi-Fi) |
| `Phone Vision/Desktop/UI` | Ventana de la Mac: vista previa, barras de pestañas, tarjetas, tiradores para mover y redimensionar |
| `Phone Vision/Desktop/VirtualCamera` | Instalación de la webcam virtual y envío de fotogramas a su *sink* |
| `Phone Vision/AppIcon.icon` | Icono de la app (Icon Composer, Liquid Glass): «Ojo-lente», variante clara |
| `CameraExtension` | Webcam virtual: extensión de sistema CoreMediaIO («PhoneVision Camera») |
| `AudioDriver` | Micrófono virtual: complemento de Core Audio en C («PhoneVision Micrófono»), se compila con la app |
| `Config` | `Info.plist` (Bonjour), entitlements de la app de Mac y de la extensión |
| `Tests` | Pruebas sin dispositivos: protocolo, filtros de audio, mezclador, micrófono virtual, croma, GIF, emisión (servidor RTMP de prueba), medios y UI |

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
Tests/Protocol/run.sh       # protocolo, emparejamiento y geometría del lienzo → ALL PASSED
Tests/AudioFilters/run.sh   # filtros del micrófono con señales sintéticas
Tests/Mixer/run.sh          # mezclador de audio real con dos tonos
Tests/VirtualMic/run.sh     # carga el micrófono virtual como coreaudiod, sin instalarlo
Tests/Chroma/run.sh         # llave de croma con una imagen sintética
Tests/Background/run.sh     # desenfoque del fondo: al 0 % la imagen sale intacta
Tests/Frames/run.sh         # Mac más lenta que la cámara: sin cortes ni saltos
Tests/Replay/run.sh         # repetición instantánea: video y audio en el MP4
Tests/Gif/run.sh            # GIF y PNG animados de la pestaña Imagen
Tests/Live/run.sh           # servidor RTMP de prueba: hace de YouTube y decodifica lo que recibe
Tests/UI/run.sh             # arrastra los sliders de la app de Mac con el ratón y mide saltos
Tests/Media/run.sh vcprobe|audioprobe|sync|vidcheck|fdiff …   # webcam virtual y archivos grabados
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
   - **Lienzo** (Composición): tamaño fijo de salida (1920×1080, 1080×1920 o 1280×720) para que la
     grabación y la webcam virtual no cambien de tamaño entre escenas; encajar, rellenar o fondo
     desenfocado.
   - **Audio**: el sonido de las grabaciones puede venir del iPhone, de un micrófono de la Mac o de
     ninguno.
   - **Escenas** (barra bajo la imagen): cambia entre iPhone, Mac e imagen en imagen con un clic o
     ⌘1…⌘9, con corte o fundido; «+» guarda la composición actual como escena.
   - **Cámaras de la Mac**: también puedes usar la cámara de la Mac (integrada, USB o de
     Continuidad) con el fondo, las guías, la webcam virtual y la grabación.
   - Si el mismo iPhone está por cable y por Wi-Fi, la Mac prefiere el cable y cambia sola al
     conectarlo o desconectarlo.
3. Panel derecho, en cuatro pestañas (se ordenan por lo que haces, no por dónde está el código):
   - **Fuentes**, con sub-pestañas:
     - **iPhone**: lente, zoom, enfoque, exposición, balance de blancos (automático, presets o
       **manual en Kelvin con tinte**), calidez y matiz, **estabilización** (apagada, estándar,
       cinematográfica, extendida o baja latencia, según la lente), **enfoque suave**, enfoque y
       exposición en caras, **video HDR**, **realce con poca luz** y linterna.
     - **Pantalla**: captura una pantalla, una ventana o una aplicación, con zona y zoom, clics
       resaltados y configuraciones con nombre.
     - **Imagen**: logos, diapositivas, carteles y **GIF animados** (también PNG y WebP animados)
       encima de la imagen, en todas las escenas o solo en algunas. Se mueven y redimensionan en
       la vista previa.
     - **Texto**: títulos, rótulos (nombre y cargo) y carteles con letra, color, caja y sombra.
   - **Composición**: **lienzo**, **imagen en imagen** (recuadro movible —rectángulo, redondeado o
     círculo, borde y sombra— o **presentador recortado**), **fondo** (desenfocar, color liso —verde
     croma para OBS, negro, blanco— o una imagen detrás de ti; la máscara la calcula la Mac
     (Vision), el iPhone, el iPhone con **profundidad** o una **llave de croma** con cuentagotas) y
     **encuadre** (como un monitor de cámara; solo en la vista previa): **guía de proporción**
     (16:9, 4:3, 1:1, 4:5, 9:16, 2.39:1), **cuadrícula**, **nivel** del horizonte, **asistencia de
     enfoque** (focus peaking), **cebras**, **histograma** y **espejo**.
   - **Audio**: **mezclador** (volumen, silencio y medidores), audio de las grabaciones (iPhone,
     Mac o ninguno), **micrófono del iPhone** (enviarlo y escucharlo en la Mac), **audio de la
     pantalla**, **filtros del micrófono** (paso alto, puerta de ruido, compresor y limitador) y
     **micrófono virtual**.
   - **Salidas**: grabar en la Mac o en el iPhone, transferir, **repetición instantánea** (los
     últimos 30 s, 1 min o 2 min, ⌃⌥⌘S), foto a resolución completa (con temporizador y ráfaga),
     **webcam virtual** y **directo** (RTMP o RTMPS a YouTube, Twitch o cualquier servidor; la clave
     se guarda en el llavero).
4. **Ajustes** (engranaje arriba de la barra lateral, ⌘, o el enlace al pie del panel):
   - **General**: idioma de la app (automático o uno de los 15; se aplica al volver a abrirla).
   - **Guía**: cómo usar cada parte, con capturas de la app en su idioma y marcas numeradas
     (también en Ayuda, ⌘?).
   - **Transmisión**: presets, resolución, fps, códec y bitrate de lo que envía el iPhone
     («Aplicar» reinicia la cámara un momento; avisa si hay cambios sin aplicar).
   - **Archivos**: carpetas de fotos y videos.
   - **Atajos**: atajos globales (funcionan con PhoneVision en segundo plano) para escenas,
     grabar, emitir, silenciar el micrófono, webcam virtual, transición y repetición.
5. Barra superior:
   - **Perfil**: guarda y cambia toda la configuración del estudio (escenas, fondo, imágenes,
     audio, directo…).
   - **Modo estudio**: «Vista previa» para preparar la siguiente escena sin que se vea y «Programa»
     con lo que está al aire; «Transición» (⌘↩) la pasa al aire con corte o fundido.
6. **Clic en la imagen** para enfocar y medir la luz en ese punto. Al girar el iPhone, la imagen se
   endereza sola.
7. Atajos en la app: ⌘P foto, ⌘R grabar/parar, ⌘G girar 90°, ⌘K webcam virtual, ⌘D desconectar,
   ⌘1…⌘9 escenas. Globales (por defecto): ⌃⌥⌘1…9 escenas, ⌃⌥⌘R grabar, ⌃⌥⌘L emitir, ⌃⌥⌘M
   silenciar el micrófono, ⌃⌥⌘W webcam virtual, ⌃⌥⌘T transición, ⌃⌥⌘S repetición.

Archivos en la Mac: `~/Pictures/PhoneVision` y `~/Movies/PhoneVision` (se pueden cambiar). En el
iPhone: app Fotos y *Archivos → En mi iPhone → PhoneVision*.

## Webcam virtual

La Mac publica la cámara **«PhoneVision Camera»** para FaceTime, Zoom, Teams, Meet, OBS, etc.

1. Copia la app a **/Applications** (macOS solo instala extensiones desde ahí) y ábrela desde ahí.
2. *Salidas → Webcam virtual → Instalar cámara virtual*.
3. Apruébala en **Ajustes del Sistema → General → Ítems de inicio y extensiones → Extensiones de
   cámara → PhoneVision Camera**. Esto se hace una sola vez.
4. Activa *Enviar el video a «PhoneVision Camera»* (o pulsa ⌘K) y elige «PhoneVision Camera» en la
   otra app.

El video se gira derecho y se ajusta a 1920×1080 en la GPU. Sin iPhone conectado, o con la app
cerrada, muestra «Sin señal». Al recompilar, vuelve a copiar la app a /Applications. Si cambia la
extensión, macOS pide aprobarla otra vez.

## Idiomas

La Mac y el iPhone están en **15 idiomas** (los mismos que Studiario): español (base), inglés,
portugués (europeo), italiano, francés, alemán, griego, neerlandés, danés, noruego (bokmål), polaco,
checo, rumano, japonés y coreano. Usan el idioma del sistema (si no está, el primero de la lista de
idiomas que lo esté). En la Mac se puede fijar en Ajustes ›
General; en el iPhone, en Ajustes del iPhone › Apps › PhoneVision › Idioma.

- Los textos están en `Phone Vision/Localizable.xcstrings` (español = idioma base) y los permisos
  en `InfoPlist.xcstrings`. Los textos en `Text`, `Button`… y `String(localized:)` los encuentra
  el compilador; los que se eligen al ejecutar (nombres de enums, escenas y perfiles guardados en
  español) se traducen con `.loc` (`Shared/L10n.swift`) y su clave se añade a mano al catálogo.
- Los nombres guardados (escenas y perfil predeterminados, tipo de cámara) se guardan siempre en
  español y se traducen al mostrarlos, para que cambiar de idioma no rompa nada.
- Trato como en Studiario: de/it/nl/da/nb/ro/pl de tú; fr/pt/cs/el de usted; ja/ko cortés.
- La barra lateral calcula su ancho mínimo según lo que miden «Ajustes» y «Ocultar» en el idioma
  (250 en español, 302 en alemán), para que los dos botones quepan.
- Las capturas de la guía están en `Phone Vision/Desktop/Guide/guide-<tema>-<idioma>.jpg`; si no
  hay del idioma se usa la inglesa (y si no, la española). Hay de los 15 idiomas. Se hacen con
  `Tests/GuideShots/guideshots.sh <idioma>` (copia aislada de la app + simulador). Después,
  `Tests/GuideShots/gentabs.sh` mide en las imágenes dónde están las pestañas de Ajustes y los
  títulos de «connect» y regenera `Desktop/UI/GuideMarks.swift`, para que las marcas caigan en su
  sitio en cada idioma.

## Micrófono virtual

La Mac puede publicar el micrófono **«PhoneVision Micrófono»**: la mezcla del mezclador (micrófono
con sus filtros y audio de la pantalla) para Zoom, FaceTime, Meet, etc. Se instala desde la pestaña
**Audio** (pide la contraseña de administrador y reinicia el audio del sistema una vez) y se puede
desinstalar desde el mismo sitio.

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

- **Estudio en la Mac** (30/11–1/12): captura de pantalla, ventana y aplicación a 30 fps con el
  iPhone 15 en el recuadro; imágenes, GIF animados y textos por escena; emisión contra el servidor
  RTMP de prueba (30 fps, todos los fotogramas y el audio decodificados); filtros del micrófono con
  la voz real; atajos globales desde otra app; perfiles; modo estudio; repetición instantánea;
  croma contra una pared blanca; mezclador. Detalles en `ESTADO.md`.

## Pendiente / limitaciones

- **Sin probar todavía:** emitir a YouTube o Twitch reales (y RTMPS real), el micrófono virtual
  instalado y la webcam y el micrófono virtuales dentro de Zoom.

- Probado con la cámara real (25/11): sliders sin saltos con las respuestas reales, grabación 4K
  H.265 en el iPhone a 30 fps (39 Mbps) con audio y «Transferir a la Mac», grabación en la Mac con el
  micrófono real y la cámara frontal. La webcam virtual funciona en FaceTime y OBS 33; falta Zoom.
- El Retrato de iOS solo existe en la cámara frontal, así que se quitó. En su lugar está el **fondo
  de la Mac** (segmentación de personas de Vision + Core Image): medido aparte, 1080p tarda ~3,5 ms
  en Rápida y ~9 ms en Equilibrada; 4K, ~8 y ~25 ms. Probado con el iPhone 15 por cable con una persona:
  desenfoque, verde croma e imagen recortan bien (incluidas las manos), 30 fps, 12–24 ms por
  fotograma y ~65–76 ms de latencia total (+~25 ms). Grabación con fondo: 1080×1920 H.264 + AAC.
  La máscara la calcula por defecto el **iPhone** sobre la imagen sin comprimir (~20 ms menos de
  latencia; si no llega, la Mac la calcula). Con la lente «Principal» (cámara doble) la opción
  «iPhone + prof.» añade la profundidad: quita lo que está detrás de la persona y desenfoca más lo
  más lejano. Detalles y medidas en `ESTADO.md`.
  El formato 720p de la webcam no quedó comprobado.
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
| `PHONEVISION_NO_AUTOCONNECT=1` | No se conecta al iPhone (segunda copia para pruebas) |
| `PHONEVISION_SCREEN=1` | Empieza la captura de pantalla guardada |
| `PHONEVISION_ADD_IMAGE=/ruta1:/ruta2` | Añade esas imágenes al abrir |
| `PHONEVISION_LIVE_URL` + `PHONEVISION_LIVE_KEY` | Emite a ese servidor a los 3 s, sin guardar nada |

App del iPhone: `PV_LOWLATENCY=1`, `PV_DIAG_NOENCODER`, `PV_DIAG_NOPHOTO`, `PV_DIAG_PRESET`,
`PV_DIAG_NOCONTROLS`, `PV_DIAG_DEFAULTPIXELS`, `PV_FORCE_FORMAT`, `PV_DIAG_CLOCK` (desfase del reloj de la cámara). Los registros `CamDiag` muestran la
luminancia del fotograma crudo y el estado de la cámara. En el simulador también existe
`-PV_DIAG_ROTATION 90`.

## Licencia

MIT. Ver [LICENSE](LICENSE).
