# Estado y cómo retomarlo

**Alcance (25/11): solo ecosistema Apple, iPhone ↔ Mac.** Se quitaron el soporte de Android
(adb), las referencias al PC y las pruebas contra Kotlin; la app de iOS es solo para iPhone.

Última actualización: **10 de diciembre de 2026**. Contexto general: [`README.md`](README.md).

## Resumen

| Parte | Estado |
|---|---|
| Protocolo v1 (los 49 casos de mensajes, PIN J-PAKE) | ✅ `Tests/Protocol/run.sh` → `ALL PASSED` |
| iPhone → Mac por Wi-Fi (TLS, PIN, token) | ✅ Simulador e iPhone 15 real |
| iPhone → Mac por cable (usbmuxd) | ✅ iPhone 15 real: 30 fps, 16–50 ms, rotación correcta |
| Mac: vista previa, controles, fotos, grabación MP4/MOV, audio, transferencias | ✅ Probado con el patrón del simulador |
| Webcam virtual «PhoneVision Camera» | ✅ Instalada y aprobada. 1080p a 30 fps con los colores exactos y «Sin señal». 720p sin confirmar |
| Rotación en vivo (girar el iPhone) | ✅ iPhone 15 real: 90° → 0° al ponerlo horizontal, sin cortar el video, y la imagen derecha |
| **Cámara real del iPhone 15** | ✅ Resuelto el 25/11: 1080p30 por Wi-Fi con ~50 ms (ver abajo) |

## Resuelto: la cámara del iPhone 15 salía negra

**Causa:** el modo de baja latencia del codificador de video
(`kVTVideoEncoderSpecification_EnableLowLatencyRateControl`). Activo a la vez que la cámara, iOS
entrega fotogramas negros (luma 16, ISO congelado) y la cámara queda atascada para todas las apps
hasta reiniciar.

Pruebas del 25/11 (iPhone 15, iOS 27.3, por Wi-Fi), en una sola sesión de cámara:

| Prueba | Imagen en el iPhone (luma) |
|---|---|
| Antes, con baja latencia (3 veces) | 16 (negro) y cámara atascada |
| A: sin codificador (`PV_DIAG_NOENCODER`) | 113 (imagen real) |
| B: codificador sin baja latencia | 135 (imagen real); la Mac la muestra derecha |
| Versión final, sin variables | 135; 1080p30, latencia total ~50 ms (teléfono 45, red 4), 0 descartes |

**Arreglo:** el modo de baja latencia queda apagado siempre (`VideoEncoder.swift`). Se puede
encender para pruebas con `PV_LOWLATENCY=1`. No mejora la latencia: con él y sin él se miden
~45 ms en el teléfono.

Probado con la cámara real el 25/11 (por Wi-Fi): 1080p30 a ~50 ms, foto de 4224×2376,
grabación MP4 en la Mac, webcam virtual a 30 fps y rotación en vivo. Falta: la grabación en el
iPhone, el cable con imagen real, el audio y FaceTime, Zoom u OBS.

Interruptores de diagnóstico del iPhone (variables de entorno): `PV_DIAG_NOENCODER`,
`PV_LOWLATENCY`, `PV_DIAG_NOPHOTO`, `PV_DIAG_PRESET`, `PV_DIAG_NOCONTROLS`,
`PV_DIAG_DEFAULTPIXELS` y `PV_FORCE_FORMAT`. En el simulador también existe `-PV_DIAG_ROTATION 90`.

## Opciones tipo monitor de cámara (25/11)

- Protocolo: `CameraControls` 16–22 (estabilización, Kelvin/tinte manual, enfoque suave, caras,
  HDR, poca luz), `ControlCapabilities` 24–29, `CameraState` 7–10 (Kelvin/tinte actuales y efectos
  del sistema) y el mensaje nuevo `MotionState` (sobre 30, ~10 Hz) para el nivel.
- Mac: `PreviewAssists` (opciones guardadas), `FrameAnalyzer` (peaking, cebras e histograma con
  Core Image, unas 8 veces por segundo y solo si están activos), `Guides.swift` (proporción,
  cuadrícula, nivel e histograma) y la pestaña **Guías**.
- Probado en el iPhone 15 por cable: nivel, Kelvin/tinte, estabilización (modos 0–4: no hay baja
  latencia en ese formato), peaking y cebras. Falta: desenfoque de fondo con la frontal.

## Fondo en la Mac (25/11)

- `Desktop/Media/BackgroundProcessor.swift`: endereza el fotograma, `VNGeneratePersonSegmentationRequest`
  (Rápida/Equilibrada), suaviza la máscara y mezcla con `CIBlendWithMask` sobre un fondo desenfocado
  (a 1/4 de tamaño), de color o con una imagen (relleno centrado). Si Vision falla usa la última máscara.
- `Desktop/Client/BackgroundEffects.swift`: opciones guardadas (`pv.bg.*`); `UI/BackgroundCard.swift`:
  tarjeta «Fondo» en la pestaña Video con el tiempo medido.
- `MediaPipeline.display`: con el efecto activo los fotogramas salen derechos (rotación 0) hacia la
  vista previa, la webcam virtual, el analizador y la grabación. `StreamRecorder` tiene un modo
  `reencode` (H.264, ≥ 8 Mbps) que se elige al empezar a grabar si el efecto está activo.
- Medido: 1080p 3,5 ms (Rápida) / 9 ms (Equilibrada); 4K 8 / 25 ms. En la app (Debug) ~20 ms y 30 fps.
- Probado con el iPhone 15 real por cable: desenfoque, verde croma e imagen recortan bien a la persona
  (manos incluidas). 30 fps; Equilibrada ~19–24 ms y Rápida ~12,5 ms por fotograma; latencia total
  74–76 ms (Equilibrada) y 64 ms (Rápida), frente a ~50 ms sin efecto.
- Arreglado: el selector segmentado del sistema ensanchaba el panel al cambiar de modo; ahora usa
  `EqualSegments` (segmentos fijos, como la barra de pestañas).

## Prueba: repartir el fondo entre el iPhone y la Mac (25/11)

Mensajes nuevos: `AuxFrame` (sobre 31: máscara de persona o disparidad, 8 bits LZFSE, con el
`captureTimeUs` del fotograma) y `AuxRequest` (sobre 32: qué debe calcular el iPhone). En la Mac,
*Video → Fondo → Máscara*: **Mac**, **iPhone** o **iPhone + prof.**, y *Ver*: resultado, máscara o
profundidad. El iPhone solo trabaja mientras el efecto está activo con una fuente del iPhone.

Medido con el iPhone 15 por cable a 1080p30 (compilación Debug):

| Máscara | iPhone | Mac por fotograma | Datos extra | Latencia total |
|---|---|---|---|---|
| Mac (Vision en la Mac) | — | ~20 ms | — | ~81 ms |
| iPhone | máscara 384×512 en 17–25 ms, 30/s | 5–6 ms | ~400–450 KB/s | ~59 ms |
| iPhone + profundidad | + disparidad 320×180 en ~11 ms, 30/s | 10–11 ms | ~750–1070 KB/s | ~66 ms |

- La máscara del iPhone se ve igual de buena que la de la Mac y baja la latencia ~20 ms (la Mac ya
  no espera a Vision). Suele llegar un fotograma tarde (desfase medio 33 ms): se usa la anterior.
- La profundidad sale con la lente **«Principal»** (cámara doble; la «Principal fija» no tiene) a
  1080p30. Alineada con el video, pero de baja resolución y con bordes en bloques: sirve para
  apoyar a la máscara, no para sustituirla.
- Primera combinación (media de la persona) cortaba la cara cuando un brazo se acercaba a la cámara.
  Ahora se usa la parte **más lejana** de la persona: la máscara queda completa y quita el respaldo
  de la silla detrás de los hombros; el desenfoque crece con la distancia (pared muy borrosa,
  silla pegada a la persona poco).
- Temperatura: de «normal» a «tibio» tras ~10 min con todo activo (cargando al 100 %).
- Sin probar: qué formatos de 4K admiten profundidad; Wi-Fi con ~0,7 MB/s extra.

### Después de la prueba

- **«iPhone» es la máscara por defecto.** Si no llega máscara del iPhone (simulador, versión
  antigua, corte) la Mac la calcula sola y la tarjeta lo dice («Sin máscara del iPhone: la calcula
  la Mac»). Probado con el patrón del simulador.
- **Profundidad optimizada:** en el iPhone, vImage/vDSP + Compression en vez de bucles: **10,9 → 1,6 ms**
  por mapa; datos 0,8–1 MB/s → ~0,67 MB/s. En la Mac la distancia de la persona se mide cada 3
  fotogramas y se suaviza (menos esperas a la GPU y el corte no parpadea): ~10 ms por fotograma.
- Medido después (dual, 1080p): iPhone 59–60 ms de latencia total; iPhone + prof. ~76 ms; Mac ~78 ms.
  La profundidad añade ~13 ms dentro del propio sistema de cámara del iPhone (latencia del
  teléfono 49 → 62 ms), no en nuestro proceso.
- **Arreglado (25/11): fps y lente.**
  - Con preset de sesión (1080p y menos, hasta 30 fps) el iPhone no aplicaba los fps pedidos y
    transmitía a 30 aunque se pidieran 24 o 15. Ahora fija también la duración del fotograma.
    Probado: 24 fps reales con «Principal fija» y con «Principal», y vuelta a 30.
  - La lente se recuerda **por iPhone** (`pv.lensByPhone`, por id del dispositivo) y ya no se borra al
    conectar otro teléfono o el simulador. Probado: iPhone «Principal» → simulador → iPhone sigue en
    «Principal».
  - «Aplicar» en la pestaña Video ya no devuelve la lente con la que se abrió el panel.
- Si la lente no tiene profundidad, el iPhone avisa y la tarjeta muestra «La profundidad necesita la
  lente «Principal» (cámara doble)».

## Cámaras de la Mac como fuente (25/11)

- Barra lateral → **Cámaras de la Mac**: la integrada, webcams USB, Cámara de Continuidad y Vista de
  escritorio (`MacCameraDevice`/`MacCameraCapture`, `MacCameras`). La webcam virtual «PhoneVision
  Camera» se excluye para no hacer un bucle. «Volver al iPhone» regresa a la imagen del iPhone.
- `MediaPipeline.isMacSource`: solo la fuente activa llega a la pantalla, la webcam virtual, el
  analizador y la grabación. El video del iPhone se sigue decodificando (volver es inmediato y su
  cámara no se reabre).
- Fondo: con la cámara de la Mac la máscara siempre la calcula la Mac y no se pide nada al iPhone.
- Grabación en la Mac: con la cámara de la Mac se recodifica en H.264 (sin el audio del iPhone, que
  tiene otro reloj). Las fotos y los controles de cámara siguen siendo del iPhone.
- Probado en el MacBook Air: 1920×1080 a 30 fps, ~75–90 ms de captura a pantalla; desenfoque ~21 ms;
  grabación 1920×1080 H.264 a 30 fps; vuelta al iPhone. Sin probar: la webcam virtual con esta fuente
  y webcams USB.

## Imagen en imagen (25/11)

- *Video → Imagen en imagen*: el iPhone y una cámara de la Mac a la vez; una a pantalla completa y la
  otra en una ventana (esquina, tamaño 15–50 %, esquinas redondeadas con borde claro). «Principal»
  y el botón ⇄ intercambian las dos. Ajustes guardados en `pv.pip`.
- `PipCompositor` (Core Image, GPU): la fuente secundaria solo guarda su último fotograma; la
  principal compone y la salida es siempre derecha, igual en vista previa, webcam virtual, análisis y
  grabación (recodificada). Una ventana sin fotograma nuevo en 1 s no se dibuja.
- La barra lateral abre/cierra la cámara de la Mac («Usar» / «Cerrar la cámara de la Mac»).
- Probado con el patrón del simulador girado 90° + la cámara del MacBook Air: Mac principal con el
  iPhone vertical en la ventana, intercambio, cambio de esquina y grabación 1080×1920 H.264 con audio.
- **24 fps otra vez:** otra ventana de PhoneVision abierta a la vez (p. ej. desde Xcode) guardaba su
  configuración completa al reconectar y pisaba los 30 fps. Ahora al reconectar solo se guarda la
  lente; la configuración completa solo con «Aplicar» o un preset. Restaurado a 30 fps.

## Latencia negativa (25/11)

- Con la app del iPhone abierta durante horas, la Mac mostraba latencia negativa (-16 a -22 ms).
  Causa medida con `PV_DIAG_CLOCK=1`: el reloj de la sesión de cámara del iPhone no es el del
  sistema (con micrófono suele ser el del audio) y deriva ~0,09 ms cada 10 s (~34 ms/hora).
- Arreglo: `CameraStreamer.hostTime` convierte con `CMSyncConvertTime` al reloj del sistema el tiempo
  de captura del video, el audio y la profundidad que se envían a la Mac. La grabación del iPhone
  sigue con el reloj de la sesión (video y audio juntos). Probado: iPhone 52 ms, total 58 ms.
- Imagen en imagen probada con el iPhone 15 real: Mac principal + iPhone en ventana y al revés,
  30 fps; grabación 1080×1920 H.264 con audio.

## Escenas (25/11)

- Barra **Escenas** bajo la vista previa (`Scenes`, `SceneBar`): cada escena guarda la fuente
  principal y la imagen en imagen. De serie: «iPhone», «Mac», «iPhone + Mac», «Mac + iPhone».
  Clic o ⌘1…⌘9; «+» guarda lo que se ve; menú contextual: actualizar o eliminar. Transición
  **Corte** o **Fundido** (400 ms, `CIDissolveTransition`). Guardadas en `pv.scenes`.
- Una escena que necesita la cámara de la Mac la abre sola (la última usada, si no la integrada) y
  se aplica cuando llega su primer fotograma; el fundido espera a ese fotograma.
- La imagen sale siempre derecha del proceso (`PipCompositor.upright`, GPU): la vista previa ya no
  gira la capa. Con el iPhone 15 real en vertical: 30 fps, 53,7 ms en total (iPhone 47,5 ms).
- Grabación entre escenas: si se está recodificando y el tamaño no cambia, sigue; si la imagen pasa
  de vertical a horizontal (o se grababa copiando el stream del iPhone) se cierra con aviso.
- Con el lienzo en «Automático», iPhone vertical ↔ Mac horizontal cambia el tamaño de la salida.

## Lienzo de tamaño fijo (25/11)

- *Video → Lienzo*: Automático (sigue a la fuente), 1920×1080, 1080×1920 o 1280×720; la fuente
  principal se **encaja** (bandas negras), **rellena** (recorta) o va sobre un **fondo desenfocado**
  de sí misma. La ventana de imagen en imagen se coloca sobre el lienzo. Guardado en `pv.canvas`.
- `PipCompositor.compose(... canvas:)` / `CanvasSettings.mainRect`; las guías enmarcan el lienzo y el
  clic para enfocar busca la imagen del iPhone dentro de él.
- Probado (patrón del simulador vertical + cámara del MacBook Air, lienzo 1920×1080 desenfocado): una
  sola grabación de 23 s a 1920×1080 con audio cruzando las escenas iPhone → Mac → Mac + iPhone →
  iPhone, sin cortes.
- **Arreglado con el iPhone real:** al grabar cruzando escenas, el archivo salía con una duración de
  ~3 días (los fotogramas del iPhone llevaban el reloj del iPhone y los de la Mac el de la Mac; con
  el simulador no se notaba porque comparten reloj). Ahora la grabación recodificada usa siempre el
  reloj de la Mac (video y audio del iPhone convertidos con la sincronización de reloj).
  Probado con el iPhone 15: 27 s a 1920×1080, 29,3 fps, con audio, iPhone → Mac + iPhone → Mac →
  iPhone; con lienzo 1920×1080 desenfocado: 30 fps y 55 ms (1 ms más que sin lienzo).
- **Webcam virtual con lienzo (iPhone 15 real):** un cliente de prueba que abre «PhoneVision Camera»
  como lo hace Zoom recibió 1920×1080 a 30 fps constantes durante 32 s cambiando iPhone → Mac +
  iPhone → Mac → iPhone (hueco máximo 39 ms), con cada escena correcta; FaceTime la muestra bien.
  Zoom no está instalado en esta Mac: sin probar en Zoom.

## Micrófono de la Mac (25/11)

- *Audio → Audio de las grabaciones*: **iPhone**, **Mac** (con selector de micrófono y medidor de
  nivel) o **Ninguno** (`AudioSources`, `MacMicCapture`). Independiente de las escenas.
- El micrófono de la Mac se codifica a AAC 48 kHz mono con el mismo `AudioEncoder` del iPhone y con
  el tiempo en el reloj del sistema. Con la copia directa del iPhone se pasa al reloj del iPhone
  (`ClockSync.localToRemote`); con la grabación recodificada queda en el de la Mac.
- Con otra fuente elegida, el audio del iPhone no se graba ni se reproduce.
- Se ocultan los dispositivos agregados privados de Core Audio («CADefaultDeviceAggregate…», los crea
  nuestro propio motor de reproducción); el micrófono predeterminado del sistema va primero.
- Probado: iPhone (copia directa) + micrófono de la Mac → audio 9,42 s / video 9,43 s desde 0;
  cámara de la Mac + micrófono de la Mac → 9,51 / 9,54 s; «Ninguno» → sin pista de audio.
  No probado: sincronía labial con una palmada; micrófonos USB.

## Prueba con OBS y repaso de fallos (25/11)

- **OBS 33** con una colección y un perfil de prueba propios (la del usuario no se tocó y se restauró
  después): la fuente «PhoneVision Camera» muestra las escenas de PhoneVision a 1920×1080; grabación
  de 185 s analizada. Un tramo «Sin señal» al final fue porque la app pasó a segundo plano en el
  iPhone (comportamiento esperado). Nota: al copiar elementos de escena de OBS 33 hay que respetar
  `bounds_rel`/`pos_rel` (si no, la fuente queda de tamaño cero).
- **Arreglado:** el efecto, la composición y la salida de la fuente principal ahora van de uno en uno
  (`renderLock`): al cambiar de fuente, dos hilos podían usar a la vez Vision, el compositor y sus
  pools. Prueba: 48 cambios de escena seguidos sin fallos.
- **Arreglado:** una escena que esperaba la cámara de la Mac y no se abrió ya no se aplica por
  sorpresa al abrir una cámara mucho después (caduca a los 10 s).
- **Arreglado:** si el iPhone se desconecta con la cámara de la Mac de principal, la vista previa ya
  no se vacía (solo se quita la ventana del iPhone). Probado: sigue a 30 fps.
- Clic para enfocar sobre el lienzo: `FrameGeometry.viewToCanvasFrame` con 6 pruebas en
  `Tests/Protocol` (encajar, rellenar, bandas laterales, fuera del lienzo).
- UI: los sliders de la pestaña Video (tamaño de la ventana, intensidad, bordes) sin saltos ni textos
  que se muevan.

## Cambios importantes de hoy

- La lente por defecto es la **«Principal fija»** (física) y los tamaños estándar usan **presets**.
  La cámara virtual multilente y los formatos manuales solo se usan si se piden.
- Se corrigió el selector de lente de la Mac, que se activaba solo al mostrarse y reiniciaba la
  cámara. Si la Mac recuerda una lente que el teléfono no tiene, la olvida.
- Rotación en vivo: el iPhone manda un nuevo `StreamStarted` al girarlo (con 0,6 s de espera).
- Reintentos con espera creciente y sin reconfigurar la cámara si nada cambió.
- Bundle id `com.angelfernandez.phonevision`, equipo `TD8HH27CU5`, Mac registrada como
  dispositivo de desarrollo.

## Arreglado: el Wi-Fi se cortaba con «error 54» (27/11)

Síntoma: la Mac conectaba por Wi-Fi y al segundo mostraba «Network.NWError error 54 - Connection
reset by peer»; después se quedaba para siempre en «Reconectando…». Eran dos fallos:

1. **La app del iPhone se cerraba al empezar el stream** (informe `Phone Vision-2026-11-27-095747.ips`
   del iPhone). Con la lente ultra gran angular (`built-in_video:5`, enfoque fijo en el iPhone 15),
   `automaticallyAdjustsFaceDrivenAutoFocusEnabled` lanza una excepción. Ahora el enfoque y la
   exposición por caras solo se tocan si la lente los admite, y `faceDriven` en las capacidades
   refleja eso (`CameraStreamer.swift`). Por cable fallaba igual: dependía de la lente, no del Wi-Fi.
2. **`withTimeout` no vencía nunca** si la operación ignoraba la cancelación (un `NWConnection`
   atascado en `.preparing` con el iPhone caído): el grupo de tareas esperaba a la operación. Ahora
   responde al vencer el plazo y cancela la operación sin esperarla (`FramedConnection.swift`).
   Afectaba a conexión, saludo, emparejamiento y usbmuxd. Dos casos nuevos en `Tests/Protocol`.

Además, el error 54 se muestra como «El iPhone cortó la conexión…». Probado en el iPhone 15 por
Wi-Fi con la ultra gran angular: reconexión automática, 1080p30, ~50 ms, 0 descartes, sin informes
de fallo nuevos.

Cómo se diagnosticó (útil otra vez): `/usr/bin/log show --info --predicate 'subsystem == "PhoneVision"'`
en la Mac (en zsh, `log` a secas es otro comando) y los informes de fallo del iPhone con
`xcrun devicectl device info files --device <UDID> --domain-type systemCrashLogs` y
`xcrun devicectl device copy from … --source "<archivo>.ips"`.

## Cámara de la Mac sin iPhone y efectos de macOS (27/11)

- La Mac ya podía usar su cámara sin iPhone (barra lateral → «Cámaras de la Mac» → «Usar»); la copia
  de /Applications era del 25/11 a las 13:27, anterior a esa función. Ahora la pantalla vacía
  («Conecta tu iPhone») también tiene el botón **«Usar la cámara de la Mac»** (abre la última usada o
  la integrada). Probado sin iPhone: 1920×1080 a 30 fps y escena «Mac».
- «Filtro de suavizado» con la cámara del MacBook Air: los efectos de macOS (luz de estudio, retrato,
  fondo, encuadre centrado) estaban apagados, y el desenfoque de fondo de PhoneVision no toca la cara
  (con él apagado se ve igual). Es el procesado propio de la cámara; macOS no deja a las apps
  quitarlo, así que no hay opción para eso. Lo que sí se añadió: con una cámara de la Mac abierta, la
  barra lateral avisa en naranja si macOS aplica algún efecto y el botón **«Efectos de video de
  macOS…»** abre el panel del sistema (`AVCaptureDevice.showSystemUserInterface(.videoEffects)`);
  las apps solo pueden leer esos efectos, no cambiarlos.
- Idea pendiente si hace falta: un control opcional de nitidez para la cámara de la Mac.

## Captura de pantalla tipo OBS (30/11)

Segunda barra de pestañas en el panel derecho (debajo de Video…Audio, mismas casillas; de momento
solo **Pantalla**, luego vendrán «Imagen», etc.). Todo probado en la Mac salvo lo indicado.

- **Fuentes generalizadas:** `SourceKind` (iPhone, Mac, Pantalla). `PhoneClient.mainSource` y
  `overlaySource` (qué va en el recuadro; `PipSettings.source`, nil = la otra cámara).
  `MediaPipeline.display(_:source:)` recibe cada fotograma con su fuente.
- **Captura** (`ScreenCapture` con ScreenCaptureKit, `ScreenSource`, `ScreenPanel`): pantalla,
  ventana o aplicación; lista con iconos; cambio en vivo sin cortar; PhoneVision (cualquier
  instancia) nunca se captura; aviso y vuelta a la cámara si se cierra la ventana o la app; guía
  del permiso. ScreenCaptureKit solo manda fotogramas cuando algo cambia: se reenvía el último a los
  fps elegidos (si no, el recuadro de cámara se congelaría con la pantalla quieta). Hasta 2560×1600.
- **Escenas** «Pantalla», «Pantalla + iPhone», «Pantalla + Mac» (se añaden una vez a las guardadas,
  `pv.scenes.screenAdded`); una escena abre lo que necesita (cámara de la Mac, captura) y se aplica
  cuando está todo.
- **Recuadro de cámara** (tarjeta en Video y en Pantalla): mover arrastrando en la vista previa y
  cambiar el tamaño desde las esquinas (`PipHandles`, se imanta al centro y bordes; `PipSettings.x/y`),
  esquinas y tamaños rápidos, forma (rectángulo, redondeado, círculo), borde con color, sombra.
- **Presentador recortado** (`PersonCutout`, Vision en la Mac): solo la persona, sin fondo, apoyada
  en el borde inferior; 30 fps.
- **Audio de la pantalla** (`AudioMixer`): la app o el sistema, mezclado con el micrófono de la Mac
  (que ahora entrega PCM al mezclador), con el del iPhone (se decodifica con `AACDecoder` y pasa al
  reloj de la Mac; sin audio de pantalla el del iPhone se graba tal cual, como antes) o solo con
  la fuente «Ninguno». Probado: voz de `say` + pitido del simulador (2 de 3 grabaciones bien; la
  primera, justo al arrancar el simulador, solo tenía el iPhone y no se repitió).
- **Zona y zoom** (`ScreenCropEditor`, `sourceRect`): solo esa zona a resolución real, zoom 1–4×;
  región, fps y cursor se reconfiguran sin volver a listar ventanas.
- **Resaltar clics** (`showMouseClicks`) y **configuraciones con nombre** (`pv.screen.presets`).
- `PipSettings`, `ScreenCaptureSettings` y `ScreenPreset` se decodifican con tolerancia (un campo
  nuevo no borra lo guardado).
- Diagnóstico: `PHONEVISION_SCREEN=1` empieza la captura guardada; `PHONEVISION_NO_AUTOCONNECT=1`
  deja el iPhone en paz (segunda instancia para pruebas).
- **Probado el 30/11 por la tarde:** iPhone 15 por cable (1080p60) en el recuadro con la escena
  «Pantalla + iPhone»; webcam virtual (desde /Applications) con pantalla + iPhone a 30 fps estables
  (`vcprobe`); modo «Aplicación» (VS Code; si la app no tiene ventanas, avisa en vez de mostrar
  negro); anillo de los clics resaltados.

## Imágenes encima de la imagen (30/11)

Pestaña **Imagen** en la segunda barra (junto a Pantalla). Logos, diapositivas o carteles encima de
cualquier escena (vista previa, grabación y webcam virtual).

- `ImageSources` (lista guardada en `pv.images`; los archivos se copian a
  `~/Library/Application Support/PhoneVision/Images`), `ImagePanel`, `ImageHandles` (clic para
  elegir, arrastrar para mover con imán, esquina para el tamaño sin deformar).
- Cada imagen se decodifica una vez (máx. 2560 px, orientación EXIF) a un búfer IOSurface: no se
  decodifica ni se sube en cada fotograma. `PipCompositor.compose(images:)` las dibuja al final,
  por encima de todo (también del presentador recortado); el `compose` ya no sale antes en el
  recorte.
- Opciones: tamaño, opacidad, 9 posiciones rápidas y pantalla completa, mostrar/ocultar, bloquear
  (no toma clics: el recuadro y el toque para enfocar siguen funcionando), orden y quitar.
- Con imágenes visibles la grabación de la Mac se recodifica (`PhoneClient.imagesActive`).
- Diagnóstico: `PHONEVISION_ADD_IMAGE=/ruta1.png:/ruta2.png` las añade al abrir.
- Probado: logo PNG transparente y diapositiva sobre la captura de pantalla a 30 fps.
- **Por escena:** cada imagen tiene `scenes` (nil = todas). `Scenes.activeID` es la última escena
  aplicada y `currentSceneID()` la que manda (la activa si sigue en pantalla, si no la que coincida).
  Probado: logo solo en «Pantalla», desaparece en «Pantalla + Mac» y vuelve.

- **GIF animados (1/12):** GIF, PNG y WebP animados se reproducen en bucle (`PictureLoader`:
  todos los fotogramas decodificados una vez, máx. 1280 px y 384 MB en total, 1000 fotogramas;
  `ImageLayer.image(atUs:)` elige el fotograma según el reloj de la app). Retardos < 0,011 s = 0,1 s.
  Siempre en bucle (se ignora el número de repeticiones). En la lista pone «animada».
  `Tests/Gif/run.sh`: 11 comprobaciones (GIF con fotogramas parciales escrito a mano, tamaño, APNG).
  Probado en la app sobre la captura de pantalla a 30 fps.

## Textos encima de la imagen (30/11)

Pestaña **Texto** (segunda barra: Pantalla · Imagen · Texto). Un texto es un `ImageOverlay` con
`text: TextStyle` que `TextRenderer` dibuja en una imagen transparente (140 pt, nítida al
ampliarla); al editarlo se vuelve a dibujar. Comparte con las imágenes todo lo demás
(`OverlayControls`, `OverlayRow`: tamaño, opacidad, posición, bloquear, escenas, orden).

- Plantillas: **Título** (centrado arriba), **Rótulo inferior** (nombre + cargo en caja azul,
  abajo a la izquierda), **Cartel** (centro, caja oscura).
- Estilo: texto y subtítulo, cualquier letra instalada, negrita, cursiva, color, alineación,
  caja detrás (color y opacidad) y sombra.
- Probado: rótulo con tildes y ñ, y título sobre la captura de pantalla.

## Emitir en directo (30/11)

Pestaña **Directo** y botón de antena en la barra. RTMP/RTMPS propio (sin librerías):
`Desktop/Live/RTMPCore.swift` (AMF0, trozos), `RTMPClient.swift` (saludo, connect →
releaseStream/FCPublish → createStream → publish, acks y pings, `deleteStream` al terminar),
`LiveStreamer.swift` (la salida del programa ajustada a 1080p/720p con franjas, H.264 por hardware
con `VideoEncoder`, clave cada 2 s, AAC; si la red se atrasa >1,5 s descarta hasta la siguiente
clave), `LiveController.swift` (ajustes `pv.live`, clave en el llavero por servicio, reconexión
2→15 s hasta 10 veces) y `LivePanel.swift`.

- Se emite lo mismo que la vista previa y el audio de las grabaciones (mezcla de la Mac o AAC del
  iPhone), desde `MediaPipeline.live`.
- Servidor de prueba: `Tests/Live/run.sh [puerto] [clave] [salida] [segundos]` hace de YouTube,
  decodifica todo lo recibido y guarda el último fotograma como PNG.
- Diagnóstico: `PHONEVISION_LIVE_URL` + `PHONEVISION_LIVE_KEY` emiten a los 3 s sin guardar nada.
- Probado contra el servidor de prueba: 30,0 fps, clave cada 2,0 s, 429/429 fotogramas y 668/668
  de audio decodificados, cierre limpio, clave mala con mensaje claro. **Sin probar** contra
  YouTube/Twitch reales (hace falta la clave del usuario) ni RTMPS real.

## Micrófono virtual (30/11)

Dispositivo propio «PhoneVision Micrófono» (complemento de Core Audio en C, `AudioDriver/`):
loopback 48 kHz estéreo; cada fotograma del anillo guarda su tiempo de muestra, así que quien
lee oye silencio si no se escribió nada (sin ecos) y pueden leer varias apps a la vez. Solo se
ofrece como entrada predeterminada.

- Se compila y firma con el equipo en la fase «Build Virtual Microphone» (sin salida declarada:
  en iOS Xcode creaba una carpeta `Resources` vacía que rompía la firma) y va en
  `Contents/Resources/PhoneVisionMic.driver`.
- App: `VirtualMicrophone` (instalar/desinstalar con contraseña de administrador vía
  `do shell script … with administrator privileges` + reinicio de coreaudiod) y
  `VirtualMicOutput` (la mezcla del `AudioMixer` → el dispositivo). Con el micrófono virtual
  activo, el del iPhone también pasa por el mezclador. Tarjeta en la pestaña Audio.
- `Tests/VirtualMic/run.sh` carga el complemento como coreaudiod sin instalarlo: 18 comprobaciones.
- **Sin instalar ni probar con Zoom/FaceTime**: el usuario lo instalará desde la pestaña Audio.

## Filtros del micrófono (30/11)

`AudioFilterChain` (`Desktop/Media/AudioFilters.swift`) en el `AudioMixer`, sobre la entrada de
micrófono (Mac o iPhone) antes de mezclar: ganancia → paso alto 80 Hz → puerta de ruido (umbral,
histéresis 6 dB, mantener 150 ms, sin chasquidos) → compresor 4:1 (umbral) → limitador −1 dBFS.
Ajustes `pv.audio.filters` (desactivados por defecto). Con filtros, el micrófono del iPhone pasa
por el mezclador. Tarjeta en Audio con medidor (salida y reducción) y acceso al aislamiento de
voz de macOS (`showSystemUserInterface(.microphoneModes)`).

- `Tests/AudioFilters/run.sh`: 10 comprobaciones con señales sintéticas.
- Probado con el micrófono real: la sala del usuario está a ~−47 dB; con la puerta a −37 dB las
  pausas quedan en silencio total y la voz pasa entera.

## Atajos de teclado globales (30/11)

`Hotkeys` (Carbon `RegisterEventHotKey`: funcionan con PhoneVision en segundo plano y sin permiso
de accesibilidad). Escenas 1–9 (⌃⌥⌘1…9), grabar (⌃⌥⌘R), emitir (⌃⌥⌘L), silenciar micrófono
(⌃⌥⌘M, nuevo: `AudioSources.micMuted`, silencia grabación, emisión y micrófono virtual; botón
rojo en la barra) y webcam virtual (⌃⌥⌘W). Pestaña **Atajos** para cambiarlos (se pausan
mientras se graba una combinación; avisa si otra app la usa). `HotkeyHUD`: aviso flotante de 1 s.

- Probado desde Finder: escena, grabar/detener, silenciar (grabación en silencio total) y cambiar
  un atajo. Con dos PhoneVision abiertos solo el primero recibe los atajos.

## Perfiles completos del estudio (30/11)

`Profiles` + menú «Perfil» en la barra (subtítulo de la ventana con el perfil). Un perfil es una
copia de las claves del estudio (`Profiles.keys` y los prefijos `pv.bg.`/`pv.assist.`) en
`~/Library/Application Support/PhoneVision/Profiles/<id>.plist`; la lista en `pv.profiles`.

- Se guarda solo al cambiar de perfil; al aplicar, las claves que falten se borran (vuelven a
  su valor por defecto) y `DesktopModel.reloadStudio()` llama a `reload()` de escenas, cliente
  (recuadro, lienzo, ajustes del iPhone: la cámara solo se reinicia si cambian), captura,
  imágenes, audio, fondo, guías y directo. Bloqueado mientras se graba o se emite.
- No van en el perfil: iPhones emparejados, conexión, carpetas, atajos, micrófono virtual,
  claves (llavero). Una imagen quitada en un perfil no borra su archivo si otro la usa.
- Probado: perfil vacío, título solo en «Prueba», ida y vuelta. Ajustes del usuario restaurados
  idénticos a la copia (ojo: `defaults import` mezcla, no reemplaza).

## Modo estudio (30/11)

Botón «Modo estudio» en la barra (`pv.studioMode`). `StudioArea`: «Vista previa» (solo el
operador) y «Programa · AL AIRE», con el botón «Transición» (⌘↩; global ⌃⌥⌘T, acción
`HotkeyAction.transition`). En modo estudio la barra de escenas y ⌘1…9 llevan a la vista previa
(al aire en rojo, vista previa en azul); los atajos globales de escena siguen yendo al aire.

- `MediaPipeline.latestFrame(of:)` guarda el último fotograma de cada fuente;
  `StudioPreviewRenderer` compone la escena de la vista previa (~20 fps, compositor propio,
  imágenes de esa escena vía `ImageSources.layers(forScene:)`) en su propia capa. `StudioMode`
  abre la cámara de la Mac o la pantalla si la vista previa las necesita, sin tocar el programa.
- Limitaciones: la vista previa no lleva el efecto de fondo; el recuadro y las imágenes se
  ajustan en el lado Programa.
- Probado: vista previa sin tocar el aire, transición con botón y con ⌃⌥⌘T desde Finder.

## Repetición instantánea (30/11)

Tarjeta en Capturar y atajo ⌃⌥⌘S (`HotkeyAction.replay`). `ReplayBuffer` codifica la salida del
programa (1080p30, 8 Mbps, clave cada 1 s) y guarda en memoria los últimos 30/60/120 s de
paquetes H.264 + AAC (recorta GOP completos); `save` escribe un MP4 copiando (cada pista se
alimenta con `requestMediaDataWhenReady`, así el escritor intercala solo). `ReplayController`
(`pv.replay.enabled`, `pv.replay.seconds`) guarda en la carpeta de vídeos `PV_REPETICION_…`.
`OutputFitter` (ajustar al tamaño de salida) lo comparten la emisión y la repetición.

- Probado: clip de 30,4 s guardado con ⌃⌥⌘S desde Finder, 30 fps estables, voz en su sitio.
- Sin explicar: en una prueba `pv.hotkeys` apareció escrito con los atajos predeterminados sin
  editarlos; no se pudo reproducir (abrir, ⌃⌥⌘S, cerrar). Inofensivo; vigilar.

## Llave de croma (30/11–1/12)

Nueva fuente de máscara **«Croma»** (`MaskSource.chroma`) en la tarjeta Fondo: el fondo
(desenfocar, color, imagen) y el presentador recortado sobre la pantalla se recortan por el color
del fondo. `ChromaKeyer` (`Desktop/Media/ChromaKey.swift`): dos cubos de color en la GPU
(`CIColorCubeWithColorSpace`, 48³), rehechos solo al cambiar los ajustes: máscara por distancia
en Cb/Cr (las sombras del croma también se van) y quitar reflejo limitando el canal dominante del
color clave a la media de los otros dos. Con un color clave neutro (pared blanca) también cuenta
el brillo. Ajustes en `pv.bg.chroma` (van en los perfiles). Cuentagotas con `NSColorSampler`.

- `Tests/Chroma/run.sh`: 14 comprobaciones con una imagen sintética.
- Probado con la cámara de la Mac contra la pared blanca del usuario (no tiene croma): se van
  pared y techo, se quedan silla, cortinas y muebles; ~7 ms por fotograma.

## Mezclador de audio (1/12)

Tarjeta **Mezclador** arriba en la pestaña Audio (`MixerCard`, `PeakMeter`): tira del micrófono
(volumen 0–150 % `pv.audio.micVolume`, va en los perfiles; silencio `micMuted`), tira del audio
de la pantalla (`screenVolume`, silencio `screenMuted`, no se guarda) y la salida con aviso de
saturación. `AudioMixer.meters` da RMS y pico tras el volumen de cada tira y de la salida.

- **Cambio:** el micrófono del iPhone pasa siempre por el mezclador (antes solo si hacía falta);
  su AAC se decodifica y se vuelve a codificar a 128 kbps.
- `Tests/Mixer/run.sh`: 7 comprobaciones con el mezclador real y dos tonos.
- Probado en la app con el audio de la pantalla y el micrófono de la Mac.

## Icono de la app (1/12)

`Phone Vision/AppIcon.icon` (Icon Composer, Liquid Glass), `ASSETCATALOG_COMPILER_APPICON_NAME =
AppIcon`. Diseño elegido: **«Ojo-lente», variante clara** (opción 1 de los bocetos): fondo blanco a
gris perla, lente oscura con anillo gris azulado, iris azul y pupila roja de «grabando», dos brillos.
Capas SVG en `Assets/` (`lente`, `iris`, `pupila`, `brillo`); se edita con Icon Composer o a mano.
Se probaron también el «Visor» (esquinas + punto rojo), la «V» de luz y el monograma «PV».

## Arreglado: la imagen del iPhone se cortaba y daba saltos (8/12)

Síntoma (iPhone 15 por cable, 1080p60 a 50 Mbps, desenfoque «Equilibrada» en la Mac): 60 fps
recibidos, 32 mostrados, 3372 descartados, 201 ms. **Causa:** el decodificador esperaba a los efectos
de cada fotograma (más de los 16,7 ms disponibles); al llenarse la cola (15 paquetes) se vaciaba
entera y se esperaba a la siguiente clave.

**Arreglo:** `LatestFrame` (`Desktop/Media`) separa decodificar de dibujar: se decodifica todo y los
efectos, en la cola `pv-render`, toman siempre el fotograma más reciente.

- `Tests/Frames/run.sh`: 8 comprobaciones. Con el simulador a 1080p60 y el mismo desenfoque, ~40 s:
  1344 descartados y ~380 ms antes; 0 y ~290 ms ahora (con otra PhoneVision abierta a la vez).
- **Falta probarlo con el iPhone real.** El desenfoque «Equilibrada» sigue sin llegar a 60 fps.
- Sin explicar: un «Heartbeat timeout» el 8/12 a las 18:24 (una sola vez), y un cierre de la app de
  la Mac el 2/12 dentro de SwiftUI (`OutlineListCoordinator`, hilo principal).
- Para comparar versiones sin tocar los ajustes: copiar la app, cambiar `CFBundleIdentifier`, firmar
  con `codesign -f -s -` e importar los ajustes en ese dominio (con `pv.vcam.enabled` apagado).

## Iconos de la barra con color (10/12)

`StatusIcon` (`DesktopRootView.swift`): gris apagado, color activo. Grabar: rojo y parpadeando
(también con la grabación del iPhone, que entonces detiene); directo: rojo y parpadeando en el
aire, naranja al conectar o reconectar; webcam virtual verde; modo estudio azul; micrófono
silenciado rojo. Antes `.tint` no coloreaba los iconos de la barra en macOS 27.
Probado en una copia con la pantalla y el servidor RTMP de prueba (`Tests/Live/run.sh`).

## Desenfoque al 0 % = imagen intacta (10/12)

Antes el desenfoque era `2 + intensidad × 18` sobre una copia a 1/4: al 0 % seguía reduciendo y
difuminando el fondo (y los bordes suaves ablandaban a la persona). Ahora `BlurPlan`
(`BackgroundProcessor.swift`): 0 % (< 0,5 %) = sin efecto (`isActive` falso: ni máscara ni
recodificación de la grabación); fuerza hasta 80 px a 1080p, proporcional al tamaño de la imagen;
copia reducida solo si el desenfoque es fuerte (escala `8/fuerza`, entre 1/4 y 1). Al 100 %, igual
que antes. `Tests/Background/run.sh`: 8 comprobaciones (croma sintético con rayas). Sin probar con la
cámara real.

## Avisos de Xcode, audio del iPhone y repaso de la app del iPhone (10/12)

- **33 avisos → 0** (macOS e iOS, compilación limpia). APIs nuevas de macOS 27: `NSLock.withLock`,
  `AVAssetWriter.inputReceiver` + `start()` (repetición), `AVSampleBufferVideoRenderer.Receiver`
  (vista del modo estudio), `connectNode`/`playAudio` (micrófono virtual, sin probar: no instalado).
  La fase «Build Virtual Microphone» declara una salida (`PhoneVisionMic.stamp`): ya no se
  ejecuta en cada compilación incremental y **no rompe la firma** de la app.
- **Repetición:** cada pista (video, audio) se alimenta en su propia tarea; desde un solo bucle
  el escritor se quedaba esperando una pista y se colgaba a los ~2 s. `Tests/Replay/run.sh`.
- **Arreglado (fallo desde el 1/12):** con el micrófono del iPhone y sin audio de pantalla, la
  mezcla no salía (`macAudioOn` falso): grabaciones, directo y repetición **sin sonido**.
  `AudioSources.updateMixer` ahora cuenta el iPhone. Comprobado con la repetición (31 s con audio).
- **App del iPhone, repaso línea a línea:** `device`/`active` de `CameraStreamer` con cerrojo
  (se leían desde otras colas mientras cambiaban); rotación pendiente cancelada en su cola;
  `AnnexB.accessUnit` ya no lee fuera del búfer si el bloque codificado viene en varios trozos;
  `VideoEncoder` sin carrera al cambiar la tasa ni al cerrarse mientras escala; diagnóstico de la
  cámara sin UIKit fuera del hilo principal y cada ~10 s; profundidad sin copiar el búfer entero
  en cada mapa; el puerto USB fallido se cierra antes de reintentar. Probado con el patrón del
  simulador (1080p30, audio, foto); **sin probar aún en el iPhone 15**.

## Interfaz reorganizada: 4 pestañas y ventana de Ajustes (10/12)

Tras un análisis de la interfaz (maqueta aprobada por el usuario):
- **Panel derecho en 4 pestañas** por tarea: **Fuentes** (sub-pestañas iPhone, Pantalla, Imagen,
  Texto), **Composición** (lienzo, imagen en imagen, fondo y máscara, encuadre), **Audio**
  (mezclador, audio de las grabaciones, micrófono del iPhone, audio de la pantalla, filtros,
  micrófono virtual) y **Salidas** (grabar en Mac/iPhone, transferencias, repetición, foto, webcam
  virtual, directo). `Desktop/UI/Inspector.swift`; la pestaña se recuerda (`pv.ui.tab`,
  `pv.ui.sourceTab`).
- **Ventana de Ajustes** (⌘,): Transmisión (presets, calidad; «Cambios sin aplicar» + Descartar,
  «Aplicar» solo con cambios), Archivos (carpetas) y Atajos.
- El micrófono del iPhone se enciende en Audio («Enviar el audio del iPhone»,
  `PhoneClient.setPhoneAudio`), no detrás de «Aplicar».
- Barra con icono y texto (cabe en 1280 px); estadísticas como chip compacto con punto de salud
  (clic para ampliar); «En uso» en verde en la barra lateral; conexión manual plegable; escenas con
  «+» siempre visible; textos más claros («Profundidad», «Rótulo», «Máscara (quién recorta…)»).
- iPhone: fila «Micrófono: Enviando a la Mac/Apagado», botón «Pantalla negra (ahorra batería)»,
  USB «En uso», sin direcciones 169.254.
- Probado con una copia aislada y el patrón del simulador (todas las pestañas y Ajustes); 0 avisos
  en Mac e iOS; Protocol, Frames, Mixer y Replay → ALL PASSED. Instalada también en el iPhone 15 (Release).

## Idiomas, botón de Ajustes y guía con imágenes (10/12)

- **Botón «Ajustes»** (engranaje) a la izquierda del de la barra lateral. El botón del sistema
  («Ocultar barra lateral») se cambió por uno propio, «Ocultar»: en español la etiqueta larga
  empujaba el engranaje al menú «»». Con la barra oculta, «Barra lateral» y «Ajustes» pasan a la
  barra principal. Quitar el botón del sistema hacía que la columna abriera a 144 px la primera
  vez: se arregla con `.frame(minWidth: 250)` en su contenido.
- **Idiomas: español (base) e inglés**, en Mac e iPhone; siguen el idioma del sistema
  (`CFBundleLocalizations` = es, en: sin él, iOS sin `es.lproj` podía elegir inglés). Ajustes ›
  General fija el de la Mac (`AppleLanguages` del dominio de la app) y ofrece «Reiniciar ahora».
  En el iPhone, fila «Idioma» que abre sus Ajustes. ~890 textos; catálogo generado a partir de
  los `.stringsdata` del compilador más los literales que se buscan con `.loc`.
- **Guía** (Ajustes › Guía, Ayuda ⌘?): 8 temas con capturas reales en cada idioma y marcas
  numeradas que coinciden con los pasos. Capturas hechas con la copia aislada y el simulador
  (`PHONEVISION_DESKTOP_NAME=Mac` para no mostrar el nombre real de la Mac).
- Probado en los dos idiomas (copia aislada + simulador); 0 avisos en Mac e iOS; Protocol,
  Frames, Mixer y Replay → ALL PASSED.

## 15 idiomas (como Studiario) (16/12)

- Mac e iPhone en **es, en, pt, it, fr, de, el, nl, da, nb, pl, cs, ro, ja, ko** (841 textos +
  4 permisos por idioma, con el mismo trato que Studiario). `AppLanguage` con todos y
  `matching()` (no/nn → nb). `CFBundleLocalizations` y el proyecto con los 15.
- Ancho mínimo de la barra lateral según el idioma (`DesktopRootView.sidebarMinWidth`): en alemán
  «Einstellungen» sacaba «Ausblenden» de la vista. Las marcas de la imagen «window» de la guía se
  recolocan si la barra es más ancha (`GuideImages.windowMark`).
- Guía: imagen del idioma → inglesa → española. Hechas las 8 capturas en alemán
  (`Tests/GuideShots/guideshots.sh de`). Faltan las de los otros 11 idiomas (usan las inglesas).
- Probado: compila sin avisos (Mac e iOS); Protocol, Frames, Mixer y Replay → ALL PASSED; alemán y
  japonés vistos en la copia aislada. **Sin instalar** todavía en /Applications ni en el iPhone.

## Para retomar

Estado al cerrar el 16/12: todo guardado en git (`main`, sin remoto). Los 15 idiomas están
guardados pero **no instalados**: en /Applications y en el iPhone 15 sigue la versión del 10/12
(español e inglés). Se paró a mitad de las capturas de la guía por idioma.

**Siguiente paso (capturas de la guía):**
1. Arrancar el simulador iPhone 17 (`xcrun simctl boot 494195A5-…`) con PhoneVision instalado y
   compilar la Mac en Debug en `$TMPDIR/pv-guideshots/dd` (el script dice el comando).
2. `Tests/GuideShots/guideshots.sh <idioma>` para fr, it, pt, nl, da, nb, pl, cs, ro, el, ja, ko
   (y repetir en, porque su barra ahora mide 252). Revisar cada imagen: sin nombre de la Mac ni IP.
3. Revisar las marcas de «settings»: las pestañas de Ajustes cambian de sitio según el idioma
   (en alemán «Übertragung» y «Kurzbefehle» son más anchas que en español); quizá marcas por idioma.
4. Ver la guía en la app en 2–3 idiomas, compilar (0 avisos), tests, limpiar
   (`defaults delete local.pvtest.ui`, apagar el simulador) e instalar en la Mac y el iPhone.

Lo que ya hace la app (un pequeño estudio en directo para
iPhone + Mac):

- **Fuentes de video:** cámara del iPhone (USB o Wi-Fi), cámaras de la Mac (integrada, USB,
  Continuidad, Vista de escritorio) y captura de pantalla, ventana o aplicación; imágenes, GIF
  animados y textos encima, en todas las escenas o solo en algunas.
- **Composición:** imagen en imagen (recuadro movible o presentador recortado), **escenas**
  (⌘1…⌘9, corte o fundido), **lienzo fijo** (1920×1080, 1080×1920, 1280×720; encajar, rellenar o
  fondo desenfocado), **modo estudio** (vista previa y programa).
- **Fondo:** desenfocar, color o imagen. La máscara la calcula el iPhone (por defecto), la Mac,
  el iPhone con profundidad (lente «Principal») o una **llave de croma**.
- **Audio:** micrófono del iPhone, de la Mac o ninguno, más el audio de la pantalla; **mezclador**
  con volumen, silencio y medidores; **filtros** del micrófono.
- **Salidas:** vista previa, webcam virtual «PhoneVision Camera» (probada en FaceTime y OBS 33),
  micrófono virtual «PhoneVision Micrófono» (sin instalar aún), grabación en la Mac (copia directa
  o recodificada), grabación en el iPhone, emisión en directo (RTMP/RTMPS) y repetición
  instantánea.
- **Manejo:** atajos globales, perfiles completos del estudio, icono propio.

### Pendiente (por orden sugerido)

1. Probar con el usuario: emisión a YouTube/Twitch reales (y RTMPS) e instalar el micrófono
   virtual. La versión con el icono nuevo y los GIF animados ya está en /Applications (Release, 1/12).
2. **Sincronía labial** con el micrófono de la Mac: grabar 15 s con 3 palmadas fuertes cerca del
   MacBook y analizar con `Tests/Media/run.sh sync <archivo>`.
3. Probar en **Zoom** (no está instalado) y la webcam virtual a 720p.
4. Ideas tipo OBS siguientes: más transiciones (deslizar, barrido, stinger).
5. Menores: probar micrófonos y webcams USB; profundidad en 4K; Wi-Fi con la máscara del iPhone.

### Cómo probar

```sh
cd "/Users/angelf/Documents/Phone Vision"
open "Phone Vision.xcodeproj"              # destino "My Mac" para la Mac, el iPhone para el teléfono
Tests/Protocol/run.sh                       # protocolo, emparejamiento y geometría del lienzo
Tests/AudioFilters/run.sh                   # filtros del micrófono
Tests/Mixer/run.sh                          # mezclador de audio
Tests/VirtualMic/run.sh                     # micrófono virtual sin instalarlo
Tests/Chroma/run.sh                         # llave de croma
Tests/Background/run.sh                     # desenfoque del fondo (0 % intacto)
Tests/Frames/run.sh                         # Mac más lenta que la cámara: sin cortes
Tests/Replay/run.sh                         # repetición instantánea: 4 s con video y audio
Tests/Gif/run.sh                            # GIF animados de la pestaña Imagen
Tests/Live/run.sh [puerto] [clave] [salida] [segundos]   # servidor RTMP de prueba
Tests/UI/run.sh                             # arrastra los sliders de la pestaña visible (PVUI_PID=<pid>)
Tests/Media/run.sh vcprobe 30 /tmp/vc       # lee «PhoneVision Camera» como Zoom/OBS
Tests/Media/run.sh audioprobe|sync|vidcheck|fdiff <archivo.mp4>
# Mac con webcam virtual: compilar y copiar a /Applications (macOS solo usa extensiones desde ahí)
```

- **Antes de instalar en /Applications:** compilar Release en una carpeta nueva (`-derivedDataPath`) y
  comprobar `codesign --verify --deep --strict`. Al recompilar sin cambios, la fase del micrófono
  virtual lo rehace y Xcode no vuelve a firmar la app: la firma queda rota (pasó el 8/12).

- **Simulador** (sin tocar la cámara real): abre la app en el «iPhone 17» del simulador y en la Mac
  `PHONEVISION_CONNECT_TCP=127.0.0.1:47800`; `-PV_DIAG_ROTATION 90` simula el iPhone en vertical.
  Ojo: el simulador comparte reloj con la Mac, así que no sirve para probar relojes (usa el iPhone).
- **Antes de probar en la Mac:** cierra otras ventanas de PhoneVision (por ejemplo la de Xcode);
  comparten ajustes y la sesión con el iPhone.
- **iPhone 15:** no abrir y cerrar su cámara en bucle (falla); una sesión por prueba.
