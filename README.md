# PhoneVision

Use your **iPhone** as a high-quality camera for your **Mac**: live preview over cable or Wi-Fi,
remote camera control, photos and recording, audio and a virtual webcam. On the Mac it is also a
small OBS-style **live studio**: screen capture, scenes, images, animated GIFs and text overlays,
chroma key, audio mixer, studio mode, instant replay and RTMP streaming to YouTube or Twitch.

It is Apple-only: one universal app with two roles.

- **On the iPhone** it captures the camera (AVFoundation) and encodes H.264/H.265 in hardware
  (VideoToolbox). Then it waits for the Mac over USB (usbmuxd) or Wi-Fi (TLS, Bonjour and PIN
  pairing).
- **On the Mac** it finds iPhones, shows the preview (hardware decoding) and controls the camera
  remotely. It takes photos, records without re-encoding, plays the audio and transfers files.
  It publishes the virtual webcam "PhoneVision Camera" and a virtual microphone. It can also use
  the Mac's own cameras and capture the screen.

Requirements: iOS 27.2 and macOS 27.2 or later, on an iPhone and an Apple silicon Mac.

![The Mac app: sources on the left, preview in the middle, inspector on the right](docs/images/main-window.jpg)

## Screenshots

| Studio mode (preview and program) | The iPhone app |
|---|---|
| ![Studio mode](docs/images/studio-mode.jpg) | ![iPhone app](docs/images/iphone-app.jpg) |

| Composition | Audio | Outputs |
|---|---|---|
| ![Composition panel](docs/images/panel-composition.jpg) | ![Audio panel](docs/images/panel-audio.jpg) | ![Outputs panel](docs/images/panel-outputs.jpg) |

The built-in guide (Settings › Guide) explains every part of the app, with screenshots in each
language:

![The in-app guide](docs/images/guide.jpg)

The screenshots use the iOS Simulator, which streams a test pattern instead of a camera.

## Project layout

| Path | Contents |
|---|---|
| `Phone Vision/Shared/Protocol` | Protocol v1: minimal protobuf, the 29 messages, framing, `VideoPacket`, NAL units, ClockSync |
| `Phone Vision/Shared/Pairing` | PIN pairing: J-PAKE (RFC 8236, NIST 3072-bit group) with its own big integers, channel binding and tokens |
| `Phone Vision/Shared/Transport` | `FramedConnection` over `NWConnection` (TCP, TLS or USB tunnel), GOP-dropping queue, handshake |
| `Phone Vision/Shared/Media` | Annex-B ↔ AVCC, video encoder and AAC encoder |
| `Phone Vision/Shared/Policies.swift` | Adaptive bitrate, thermal protection, overload and tap-to-focus geometry |
| `Phone Vision/Phone` | iPhone app: TLS identity (P-256 key in the keychain, self-signed certificate), server, session, camera, recording, photos, UI |
| `Phone Vision/Desktop/Client` | Mac app state: iPhone client, scenes, profiles, images, capture, audio, hotkeys, studio mode, live, replay |
| `Phone Vision/Desktop/Media` | Decoder, compositor (box, canvas, images), background, chroma, presenter cut-out, audio mixer and filters, MP4/MOV writer, screen capture, GIF, text |
| `Phone Vision/Desktop/Live` | Own RTMP/RTMPS client (AMF0, handshake, publish) and encoding for streaming |
| `Phone Vision/Desktop/Discovery` | usbmuxd (cable) and Bonjour (Wi-Fi) |
| `Phone Vision/Desktop/UI` | Mac window: preview, tab bars, cards, handles to move and resize, settings and guide |
| `Phone Vision/Desktop/VirtualCamera` | Virtual webcam installation and sending frames to its sink |
| `Phone Vision/AppIcon.icon` | App icon (Icon Composer, Liquid Glass) |
| `CameraExtension` | Virtual webcam: CoreMediaIO system extension ("PhoneVision Camera") |
| `AudioDriver` | Virtual microphone: Core Audio plug-in in C, built with the app |
| `Config` | `Info.plist` (Bonjour), entitlements for the Mac app and the extension |
| `Tests` | Tests that need no device: protocol, audio filters, mixer, virtual mic, chroma, GIF, streaming (test RTMP server), media and UI |
| `docs/images` | The screenshots in this README |

## Build and run

Open `Phone Vision.xcodeproj` in Xcode 27. The **Phone Vision** target builds for iPhone and Mac:

- **iPhone**: connect it, pick it as the destination and run (⌘R).
- **Mac**: pick **"My Mac"** (not "Designed for iPad") and run. To use the virtual webcam, copy
  the app to /Applications (see below).
- **iOS Simulator**: it has no camera, so the app streams a **test pattern** with a 440 Hz tone.
  You can test everything with the Mac app on the same machine.

Signing: set your own team in the project (it is set to the author's team,
bundle id `com.angelfernandez.phonevision`). The Mac app is not sandboxed because it needs
`/var/run/usbmuxd` for the cable connection.

```sh
Tests/Protocol/run.sh       # protocol, pairing and canvas geometry → ALL PASSED
Tests/AudioFilters/run.sh   # microphone filters with synthetic signals
Tests/Mixer/run.sh          # the real audio mixer with two tones
Tests/VirtualMic/run.sh     # loads the virtual mic like coreaudiod does, without installing it
Tests/Chroma/run.sh         # chroma key on a synthetic picture
Tests/Background/run.sh     # background blur: at 0 % the picture is untouched
Tests/Frames/run.sh         # a Mac slower than the camera: no stutter or jumps
Tests/Replay/run.sh         # instant replay: video and audio in the MP4
Tests/Gif/run.sh            # animated GIF and PNG in the Image tab
Tests/Live/run.sh           # test RTMP server: acts as YouTube and decodes what it receives
Tests/UI/run.sh             # drags the Mac app's sliders with the mouse and measures jumps
Tests/Media/run.sh vcprobe|audioprobe|sync|vidcheck|fdiff …   # virtual webcam and recorded files
```

## Usage

1. On the iPhone, open PhoneVision and allow camera, microphone and local network access. **Keep
   the app in the foreground**: iOS pauses the camera in the background.
2. On the Mac, open PhoneVision:
   - **Cable**: the iPhone shows up under *Cable*. With *Connect automatically* on, a single
     iPhone connects by itself.
   - **Wi-Fi**: it shows up under *iPhone on the network* (Bonjour), or type its IP under *Manual
     connection*. The first time, the iPhone shows a 6-digit PIN that you type on the Mac. After
     that it connects without a PIN.
   - If the same iPhone is on cable and Wi-Fi, the Mac prefers the cable and switches by itself
     when you plug it in or out.
   - **Mac cameras**: you can also use the Mac's own camera (built-in, USB or Continuity) with the
     background, guides, virtual webcam and recording.
   - **Scenes** (bar under the picture): switch between iPhone, Mac and picture in picture with a
     click or ⌘1…⌘9, with a cut or a fade; "+" saves the current composition as a scene.
3. The right panel has four tabs, ordered by task:
   - **Sources**, with sub-tabs:
     - **iPhone**: lens, zoom, focus, exposure, white balance (automatic, presets or **manual in
       Kelvin with tint**), warmth and tint, **stabilization** (off, standard, cinematic, extended
       or low latency, depending on the lens), **smooth autofocus**, face-driven focus and
       exposure, **HDR video**, **low-light boost** and torch.
     - **Screen**: capture a display, a window or an app, with area and zoom, highlighted clicks
       and named setups.
     - **Image**: logos, slides, banners and **animated GIFs** (also animated PNG and WebP) on top
       of the picture, in every scene or only some. Move and resize them in the preview.
     - **Text**: titles, lower thirds (name and role) and banners with font, color, box and shadow.
   - **Composition**: **canvas** (fixed output size 1920×1080, 1080×1920 or 1280×720, so the
     recording and the virtual webcam keep their size between scenes; fit, fill or blurred
     background), **picture in picture** (a movable box — rectangle, rounded or circle, with border
     and shadow — or a **presenter cut-out**), **background** (blur, a solid color — chroma green
     for OBS, black, white — or an image behind you; the mask is computed by the Mac (Vision), the
     iPhone, the iPhone with **depth**, or a **chroma key** with an eyedropper) and **framing**
     tools like a camera monitor (preview only): **aspect guide** (16:9, 4:3, 1:1, 4:5, 9:16,
     2.39:1), **grid**, **horizon level**, **focus peaking**, **zebras**, **histogram** and
     **mirror**.
   - **Audio**: **mixer** (volume, mute and meters), recording audio (iPhone, Mac or none),
     **iPhone microphone** (send it and monitor it on the Mac), **screen audio**, **microphone
     filters** (high-pass, noise gate, compressor and limiter) and the **virtual microphone**.
   - **Outputs**: record on the Mac or on the iPhone, transfer, **instant replay** (the last 30 s,
     1 min or 2 min, ⌃⌥⌘S), full-resolution photo (with timer and burst), **virtual webcam** and
     **live** (RTMP or RTMPS to YouTube, Twitch or any server; the stream key is kept in the
     keychain).
4. **Settings** (gear above the sidebar, ⌘, or the link at the bottom of the panel):
   - **General**: app language (automatic or one of 15; applied when the app reopens).
   - **Guide**: how to use each part, with screenshots in your language and numbered marks (also
     in Help, ⌘?).
   - **Streaming**: presets, resolution, fps, codec and bitrate of what the iPhone sends ("Apply"
     restarts the camera for a moment; it warns about unapplied changes).
   - **Files**: photo and video folders.
   - **Shortcuts**: global hotkeys (they work with PhoneVision in the background) for scenes,
     recording, streaming, muting the mic, virtual webcam, transition and replay.
5. Toolbar:
   - **Profile**: saves and switches the whole studio setup (scenes, background, images, audio,
     live…).
   - **Studio mode**: "Preview" to prepare the next scene off air and "Program" with what is on
     air; "Transition" (⌘↩) puts it on air with a cut or a fade.
6. **Click the picture** to focus and meter the light at that point. When you rotate the iPhone,
   the picture straightens itself.
7. In-app shortcuts: ⌘P photo, ⌘R record/stop, ⌘G rotate 90°, ⌘K virtual webcam, ⌘D disconnect,
   ⌘1…⌘9 scenes. Global (default): ⌃⌥⌘1…9 scenes, ⌃⌥⌘R record, ⌃⌥⌘L go live, ⌃⌥⌘M mute the
   mic, ⌃⌥⌘W virtual webcam, ⌃⌥⌘T transition, ⌃⌥⌘S replay.

Files on the Mac: `~/Pictures/PhoneVision` and `~/Movies/PhoneVision` (configurable). On the
iPhone: the Photos app and *Files → On My iPhone → PhoneVision*.

## Virtual webcam

The Mac publishes the camera **"PhoneVision Camera"** for FaceTime, Zoom, Teams, Meet, OBS, etc.

1. Copy the app to **/Applications** (macOS only installs extensions from there) and open it from
   there.
2. *Outputs → Virtual webcam → Install virtual camera*.
3. Approve it in **System Settings → General → Login Items & Extensions → Camera Extensions →
   PhoneVision Camera**. You only do this once.
4. Turn on *Send the video to "PhoneVision Camera"* (or press ⌘K) and pick "PhoneVision Camera"
   in the other app.

The video is turned upright and scaled to 1920×1080 on the GPU. With no iPhone connected, or with
the app closed, it shows a "Sin señal" (no signal) card. After rebuilding, copy the app to /Applications again. If
the extension changes, macOS asks for approval again.

## Virtual microphone

The Mac can publish a virtual microphone with the mixer's output (the microphone with its filters
plus the screen audio) for Zoom, FaceTime, Meet, etc. Install it from the **Audio** tab (it asks
for the administrator password and restarts the system audio once); uninstall it from the same
place.

## Languages

The Mac and iPhone apps are in **15 languages**: Spanish (base), English, Portuguese (European),
Italian, French, German, Greek, Dutch, Danish, Norwegian (Bokmål), Polish, Czech, Romanian,
Japanese and Korean. They follow the system language (or the first language in your list that
the app has). On the Mac you can pick one in Settings › General; on the iPhone, in iPhone
Settings › Apps › PhoneVision › Language.

- Strings live in `Phone Vision/Localizable.xcstrings` (Spanish is the source language) and the
  permission texts in `InfoPlist.xcstrings`. The compiler finds the strings in `Text`, `Button`…
  and `String(localized:)`; strings chosen at run time (enum names, saved scene and profile
  names) are translated with `.loc` (`Shared/L10n.swift`) and their keys are added to the
  catalog by hand.
- Saved names (default scenes and profile, camera type) are always stored in Spanish and
  translated when shown, so switching languages breaks nothing.
- The sidebar's minimum width depends on how wide "Settings" and "Hide" are in the current
  language (250 pt in Spanish, 302 in German), so both buttons fit.
- The guide screenshots are `Phone Vision/Desktop/Guide/guide-<topic>-<lang>.jpg`; a language
  without its own falls back to English, then Spanish. They are made with
  `Tests/GuideShots/guideshots.sh <lang>` (an isolated copy of the app plus the simulator). Then
  `Tests/GuideShots/gentabs.sh` measures where the Settings tabs and the "connect" section titles
  are in each picture and regenerates `Desktop/UI/GuideMarks.swift`, so the marks land in the
  right place in every language.

## What was tested

- **Protocol and pairing** (`Tests/Protocol`): all 49 message cases (every type) encode and decode
  losslessly. The right PIN pairs; a wrong PIN or a man in the middle (different certificate) is
  rejected.
- **Mac ↔ iPhone (simulator)**: 30 fps hardware-decoded, PIN typed on the Mac, AAC audio, MP4
  recording with H.264 + AAC without re-encoding, photo transfer, automatic reconnection and the
  virtual webcam read from another app (1080p, 30 fps, exact colors and the no-signal card).
- **Mac ↔ real iPhone 15**: over cable (usbmuxd), 30 fps with the 4 cameras and their controls.
  Over Wi-Fi:
  - **real picture at 1080p30 with ~50 ms** total latency (iPhone 45 ms, network 4 ms), no drops;
  - a 4224×2376 **photo** transferred, with the right EXIF orientation;
  - **recording on the Mac** without re-encoding: MP4 1080p30 with the rotation flag;
  - **virtual webcam** at 30 fps with the real picture;
  - **live rotation**: turning the iPhone landscape went from 90° to 0° without cutting the video;
  - over **cable** with the real picture: ~43 ms total latency (cable 0.9 ms);
  - manual **level, temperature and tint, stabilization, focus peaking and zebras** checked on the
    real camera; histogram and guides with the simulator's pattern.
- **Studio on the Mac**: screen, window and app capture at 30 fps with the iPhone 15 in the box;
  images, animated GIFs and text per scene; streaming to the test RTMP server (30 fps, every frame
  and the audio decoded); microphone filters with a real voice; global hotkeys from another app;
  profiles; studio mode; instant replay; chroma against a white wall; mixer. Details in
  `STATUS.md`.

## Known limitations

- **Not tested yet:** streaming to real YouTube or Twitch (and real RTMPS), the installed virtual
  microphone, and the virtual webcam and microphone inside Zoom. The webcam's 720p format was not
  checked.
- iOS Portrait mode only exists on the front camera, so it is not used. Instead the **background
  is cut out** with Vision person segmentation + Core Image: 1080p takes ~3.5 ms (Fast) or ~9 ms
  (Balanced); 4K ~8 and ~25 ms. By default the **iPhone** computes the mask on the uncompressed
  picture (~20 ms less latency; if it does not arrive, the Mac computes it). With the "Main" lens
  (dual camera), "iPhone + depth" adds depth: it removes what is behind the person and blurs
  farther things more.
- **VideoToolbox's low-latency encoder mode is off.** On the iPhone 15 with iOS 27 it left the
  camera black for every app until a reboot (see `STATUS.md`). Without it the latency is the same.
- **Manual exposure and focus**: iOS does not allow them on the multi-lens virtual camera ("Main",
  with 0.5x/1x). For manual ISO, shutter and focus, pick "Main (fixed)" (the default lens).
- OIS is not exposed separately on iOS (only EIS). Photos are JPEG.
- In the simulator the encoder adds ~440 ms (~45 ms on a real iPhone), so it is not
  representative.

## Diagnostics

Mac app (Xcode → Scheme → Run → Environment):

| Variable | Effect |
|---|---|
| `PHONEVISION_CONNECT=ip[:port]` | Connects over Wi-Fi at launch |
| `PHONEVISION_CONNECT_TCP=host:port` | Unencrypted TCP (for example `127.0.0.1:47800`, the simulator) |
| `PHONEVISION_PIN=123456` | Answers the PIN automatically |
| `PHONEVISION_AUDIO=1` | Asks for audio |
| `PHONEVISION_LENS=<name>` | Picks the lens by name |
| `PHONEVISION_STATS_FILE=/path` | Writes the stats every second (fps, latencies, mean luma) |
| `PHONEVISION_INSTALL_VCAM=1` / `PHONEVISION_VCAM=1` | Asks to install the virtual webcam / turns it on at launch |
| `PHONEVISION_NO_AUTOCONNECT=1` | Does not connect to the iPhone (second copy for tests) |
| `PHONEVISION_DESKTOP_NAME=<name>` | Name the Mac shows to the iPhone (hides the real one in screenshots) |
| `PHONEVISION_SCREEN=1` | Starts the saved screen capture |
| `PHONEVISION_ADD_IMAGE=/path1:/path2` | Adds those images at launch |
| `PHONEVISION_LIVE_URL` + `PHONEVISION_LIVE_KEY` | Streams to that server after 3 s, without saving anything |

iPhone app: `PV_LOWLATENCY=1`, `PV_DIAG_NOENCODER`, `PV_DIAG_NOPHOTO`, `PV_DIAG_PRESET`,
`PV_DIAG_NOCONTROLS`, `PV_DIAG_DEFAULTPIXELS`, `PV_FORCE_FORMAT`, `PV_DIAG_CLOCK` (camera clock
offset). The `CamDiag` logs show the raw frame's luma and the camera state. In the simulator there
is also `-PV_DIAG_ROTATION 90`.

## License

MIT. See [LICENSE](LICENSE).
