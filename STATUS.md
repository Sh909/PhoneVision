# Status and how to resume

Development log of PhoneVision: what was built, how it was tested and what is left. For an
overview of the app see [`README.md`](README.md).

**Scope (Nov 25, 2026): Apple ecosystem only, iPhone ↔ Mac.** Android (adb) support, PC
references and the tests against the Kotlin version were removed; the iOS app is iPhone-only.

Last update: **December 17, 2026**.

## Summary

| Part | Status |
|---|---|
| Protocol v1 (all 49 message cases, J-PAKE PIN) | ✅ `Tests/Protocol/run.sh` → `ALL PASSED` |
| iPhone → Mac over Wi-Fi (TLS, PIN, token) | ✅ Simulator and a real iPhone 15 |
| iPhone → Mac over cable (usbmuxd) | ✅ Real iPhone 15: 30 fps, 16–50 ms, correct rotation |
| Mac: preview, controls, photos, MP4/MOV recording, audio, transfers | ✅ Tested with the simulator's pattern |
| Virtual webcam "PhoneVision Camera" | ✅ Installed and approved. 1080p at 30 fps with exact colors and the no-signal card. 720p not confirmed |
| Live rotation (turning the iPhone) | ✅ Real iPhone 15: 90° → 0° in landscape, without cutting the video, picture upright |
| **Real iPhone 15 camera** | ✅ Fixed on Nov 25: 1080p30 over Wi-Fi with ~50 ms (see below) |

## Fixed: the iPhone 15 camera came out black

**Cause:** the video encoder's low-latency mode
(`kVTVideoEncoderSpecification_EnableLowLatencyRateControl`). Enabled while the camera runs, iOS
delivers black frames (luma 16, frozen ISO) and the camera stays stuck for every app until a
reboot.

Tests on Nov 25 (iPhone 15, iOS 27.3, over Wi-Fi), in a single camera session:

| Test | Picture on the iPhone (luma) |
|---|---|
| Before, with low latency (3 times) | 16 (black) and a stuck camera |
| A: no encoder (`PV_DIAG_NOENCODER`) | 113 (real picture) |
| B: encoder without low latency | 135 (real picture); the Mac shows it upright |
| Final build, no variables | 135; 1080p30, total latency ~50 ms (phone 45, network 4), 0 drops |

**Fix:** low-latency mode is always off (`VideoEncoder.swift`). It can be turned on for tests with
`PV_LOWLATENCY=1`. It does not improve latency: ~45 ms on the phone with or without it.

iPhone diagnostic switches (environment variables): `PV_DIAG_NOENCODER`, `PV_LOWLATENCY`,
`PV_DIAG_NOPHOTO`, `PV_DIAG_PRESET`, `PV_DIAG_NOCONTROLS`, `PV_DIAG_DEFAULTPIXELS` and
`PV_FORCE_FORMAT`. In the simulator there is also `-PV_DIAG_ROTATION 90`.

## Camera-monitor options (Nov 25)

- Protocol: `CameraControls` 16–22 (stabilization, manual Kelvin/tint, smooth focus, faces, HDR,
  low light), `ControlCapabilities` 24–29, `CameraState` 7–10 (current Kelvin/tint and system
  effects) and the new `MotionState` message (envelope 30, ~10 Hz) for the level.
- Mac: `PreviewAssists` (saved options), `FrameAnalyzer` (peaking, zebras and histogram with Core
  Image, about 8 times per second and only when enabled), `Guides.swift` (aspect, grid, level and
  histogram).
- Tested on the iPhone 15 over cable: level, Kelvin/tint, stabilization (modes 0–4: no low-latency
  mode in that format), peaking and zebras.

## Background on the Mac (Nov 25)

- `Desktop/Media/BackgroundProcessor.swift`: straightens the frame, runs
  `VNGeneratePersonSegmentationRequest` (Fast/Balanced), smooths the mask and blends with
  `CIBlendWithMask` over a blurred background (at 1/4 size), a color or an image (centered fill).
  If Vision fails it uses the last mask.
- `Desktop/Client/BackgroundEffects.swift`: saved options (`pv.bg.*`).
- `MediaPipeline.display`: with the effect on, frames go out upright (rotation 0) to the preview,
  virtual webcam, analyzer and recording. `StreamRecorder` has a `reencode` mode (H.264, ≥ 8 Mbps)
  chosen when recording starts if the effect is on.
- Measured: 1080p 3.5 ms (Fast) / 9 ms (Balanced); 4K 8 / 25 ms. In the app (Debug) ~20 ms and 30 fps.
- Tested with the real iPhone 15 over cable: blur, chroma green and image cut out the person well
  (hands included). 30 fps; Balanced ~19–24 ms and Fast ~12.5 ms per frame; total latency 74–76 ms
  (Balanced) and 64 ms (Fast), versus ~50 ms without the effect.
- Fixed: the system segmented picker widened the panel when switching modes; it now uses
  `EqualSegments` (fixed segments, like the tab bar).

## Splitting the background work between iPhone and Mac (Nov 25)

New messages: `AuxFrame` (envelope 31: person mask or disparity, 8-bit LZFSE, with the frame's
`captureTimeUs`) and `AuxRequest` (envelope 32: what the iPhone should compute). On the Mac,
the mask source is **Mac**, **iPhone** or **iPhone + depth**, and the view shows the result, the
mask or the depth. The iPhone only works while the effect is on with an iPhone source.

Measured with the iPhone 15 over cable at 1080p30 (Debug build):

| Mask | iPhone | Mac per frame | Extra data | Total latency |
|---|---|---|---|---|
| Mac (Vision on the Mac) | — | ~20 ms | — | ~81 ms |
| iPhone | 384×512 mask in 17–25 ms, 30/s | 5–6 ms | ~400–450 KB/s | ~59 ms |
| iPhone + depth | + 320×180 disparity in ~11 ms, 30/s | 10–11 ms | ~750–1070 KB/s | ~66 ms |

- The iPhone's mask looks as good as the Mac's and lowers latency by ~20 ms (the Mac no longer
  waits for Vision). It usually arrives one frame late (mean offset 33 ms): the previous one is used.
- Depth comes with the **"Main"** lens (dual camera; "Main (fixed)" has none) at 1080p30. Aligned
  with the video but low-resolution with blocky edges: it supports the mask, it cannot replace it.
- The first combination (the person's mean depth) cut the face when an arm came close to the
  camera. Now the **farthest** part of the person is used: the mask stays complete and removes the
  chair back behind the shoulders; blur grows with distance.
- Thermal: from "normal" to "fair" after ~10 min with everything on (charging at 100 %).

### After the test

- **"iPhone" is the default mask.** If no mask arrives from the iPhone (simulator, old version,
  dropout), the Mac computes it and the card says so.
- **Depth optimized:** on the iPhone, vImage/vDSP + Compression instead of loops: **10.9 → 1.6 ms**
  per map; data 0.8–1 MB/s → ~0.67 MB/s. On the Mac the person's distance is measured every 3
  frames and smoothed: ~10 ms per frame.
- Measured afterwards (dual, 1080p): iPhone 59–60 ms total latency; iPhone + depth ~76 ms; Mac
  ~78 ms. Depth adds ~13 ms inside the iPhone's own camera system (phone latency 49 → 62 ms), not
  in our process.
- **Fixed (Nov 25): fps and lens.**
  - With a session preset (1080p and below, up to 30 fps) the iPhone ignored the requested fps and
    streamed at 30 even when 24 or 15 were asked. It now also sets the frame duration.
  - The lens is remembered **per iPhone** (`pv.lensByPhone`, by device id) and is no longer lost
    when another phone or the simulator connects.
  - "Apply" no longer brings back the lens the panel was opened with.
- If the lens has no depth, the iPhone says so and the card shows that depth needs the "Main" lens.

## Mac cameras as a source (Nov 25)

- Sidebar → **Mac cameras**: built-in, USB webcams, Continuity Camera and Desk View
  (`MacCameraDevice`/`MacCameraCapture`, `MacCameras`). The "PhoneVision Camera" virtual webcam is
  excluded to avoid a loop.
- `MediaPipeline.isMacSource`: only the active source reaches the screen, virtual webcam, analyzer
  and recording. The iPhone video keeps decoding (switching back is instant and its camera is not
  reopened).
- Background: with the Mac camera the Mac always computes the mask.
- Recording on the Mac: with the Mac camera it re-encodes to H.264 (without the iPhone's audio,
  which has another clock). Photos and camera controls are still the iPhone's.
- Tested on a MacBook Air: 1920×1080 at 30 fps, ~75–90 ms capture to screen; blur ~21 ms;
  1920×1080 H.264 recording at 30 fps. Not tested: USB webcams.

## Picture in picture (Nov 25)

- The iPhone and a Mac camera at once; one full screen and the other in a box (corner, size
  15–50 %, rounded corners with a light border). "Main" and the ⇄ button swap them. Saved in `pv.pip`.
- `PipCompositor` (Core Image, GPU): the secondary source only keeps its last frame; the main one
  composes, and the output is always upright, the same in preview, virtual webcam, analysis and
  (re-encoded) recording. A box with no new frame in 1 s is not drawn.
- Tested with the simulator's pattern rotated 90° + the MacBook Air camera: swap, corner change and
  1080×1920 H.264 recording with audio.
- **24 fps again:** another PhoneVision window open at the same time (e.g. from Xcode) saved its
  whole configuration on reconnect and overwrote the 30 fps. Now reconnecting only saves the lens;
  the full configuration is saved only with "Apply" or a preset.

## Negative latency (Nov 25)

- With the iPhone app open for hours, the Mac showed negative latency (−16 to −22 ms). Cause,
  measured with `PV_DIAG_CLOCK=1`: the iPhone's camera session clock is not the system clock (with
  a microphone it is usually the audio clock) and drifts ~0.09 ms every 10 s (~34 ms/hour).
- Fix: `CameraStreamer.hostTime` converts the capture time of the video, audio and depth sent to
  the Mac to the system clock with `CMSyncConvertTime`. The iPhone's own recording keeps the session
  clock (video and audio together). Tested: iPhone 52 ms, total 58 ms.

## Scenes (Nov 25)

- **Scenes** bar under the preview (`Scenes`, `SceneBar`): each scene stores the main source and
  the picture in picture. Built in: "iPhone", "Mac", "iPhone + Mac", "Mac + iPhone". Click or
  ⌘1…⌘9; "+" saves what is shown; context menu: update or delete. **Cut** or **Fade** transition
  (400 ms, `CIDissolveTransition`). Saved in `pv.scenes`.
- A scene that needs the Mac camera opens it (the last one used, else the built-in) and is applied
  when its first frame arrives; the fade waits for that frame.
- The picture always leaves the pipeline upright (`PipCompositor.upright`, GPU): the preview no
  longer rotates the layer. With the real iPhone 15 in portrait: 30 fps, 53.7 ms total.
- Recording across scenes: if re-encoding and the size does not change, it continues; if the
  picture goes from portrait to landscape (or the iPhone stream was being copied) it closes with a
  notice.

## Fixed-size canvas (Nov 25)

- Automatic (follows the source), 1920×1080, 1080×1920 or 1280×720; the main source is **fit**
  (black bars), **filled** (cropped) or put on a **blurred copy** of itself. The picture-in-picture
  box sits on the canvas. Saved in `pv.canvas`.
- `PipCompositor.compose(... canvas:)` / `CanvasSettings.mainRect`; the guides frame the canvas and
  click-to-focus finds the iPhone picture inside it.
- **Fixed with the real iPhone:** recording across scenes produced a file lasting ~3 days (iPhone
  frames carried the iPhone clock and Mac frames the Mac clock; the simulator shares the clock so it
  did not show). Re-encoded recording now always uses the Mac clock (iPhone video and audio
  converted with the clock sync). Tested with the iPhone 15: 27 s at 1920×1080, 29.3 fps, with
  audio, across four scenes.
- **Virtual webcam with canvas (real iPhone 15):** a test client opening "PhoneVision Camera" like
  Zoom does received 1920×1080 at a steady 30 fps for 32 s while switching scenes (max gap 39 ms);
  FaceTime shows it fine. Not tested in Zoom.

## Mac microphone (Nov 25)

- Recording audio: **iPhone**, **Mac** (with microphone picker and level meter) or **None**
  (`AudioSources`, `MacMicCapture`). Independent of scenes.
- The Mac microphone is encoded to AAC 48 kHz mono with the same `AudioEncoder` as the iPhone, timed
  on the system clock. With the iPhone's direct copy it moves to the iPhone clock
  (`ClockSync.localToRemote`); with re-encoded recording it stays on the Mac's.
- Core Audio's private aggregate devices ("CADefaultDeviceAggregate…", created by our own playback
  engine) are hidden; the system default microphone comes first.
- Tested: iPhone (direct copy) + Mac mic → audio 9.42 s / video 9.43 s from 0; Mac camera + Mac mic
  → 9.51 / 9.54 s; "None" → no audio track. Not tested: lip sync with a clap; USB microphones.

## OBS test and bug sweep (Nov 25)

- **OBS 33** with its own test collection and profile: the "PhoneVision Camera" source shows the
  PhoneVision scenes at 1920×1080; a 185 s recording analyzed. Note: when copying OBS 33 scene
  items, keep `bounds_rel`/`pos_rel` (otherwise the source ends up zero-sized).
- **Fixed:** the effect, composition and output of the main source now run one at a time
  (`renderLock`): when switching sources, two threads could use Vision, the compositor and their
  pools at once. Test: 48 scene switches in a row without failures.
- **Fixed:** a scene waiting for a Mac camera that never opened no longer applies by surprise much
  later (it expires after 10 s).
- **Fixed:** if the iPhone disconnects while the Mac camera is main, the preview no longer goes
  empty (only the iPhone box is removed).
- Click-to-focus on the canvas: `FrameGeometry.viewToCanvasFrame` with 6 tests in `Tests/Protocol`.

## Other changes (Nov 25)

- The default lens is **"Main (fixed)"** (physical) and standard sizes use **presets**. The
  multi-lens virtual camera and manual formats are only used on request.
- Fixed the Mac's lens picker, which fired on appearing and restarted the camera. If the Mac
  remembers a lens the phone does not have, it forgets it.
- Live rotation: the iPhone sends a new `StreamStarted` when rotated (after 0.6 s).
- Retries with growing backoff, without reconfiguring the camera if nothing changed.

## Fixed: Wi-Fi dropped with "error 54" (Nov 27)

Symptom: the Mac connected over Wi-Fi and a second later showed "Network.NWError error 54 -
Connection reset by peer"; then it stayed in "Reconnecting…" forever. Two bugs:

1. **The iPhone app crashed when the stream started.** With the ultra-wide lens (fixed focus on the
   iPhone 15), `automaticallyAdjustsFaceDrivenAutoFocusEnabled` throws. Face-driven focus and
   exposure are now only touched if the lens supports them (`CameraStreamer.swift`).
2. **`withTimeout` never fired** if the operation ignored cancellation (an `NWConnection` stuck in
   `.preparing` with the iPhone gone): the task group waited for it. It now returns when the time
   is up and cancels the operation without waiting (`FramedConnection.swift`). Two new cases in
   `Tests/Protocol`.

How it was diagnosed (useful again): `/usr/bin/log show --info --predicate 'subsystem == "PhoneVision"'`
on the Mac (in zsh, plain `log` is a builtin) and the iPhone crash reports with
`xcrun devicectl device info files --device <UDID> --domain-type systemCrashLogs` and
`xcrun devicectl device copy from … --source "<file>.ips"`.

## Mac camera without an iPhone and macOS effects (Nov 27)

- The empty screen ("Connect your iPhone") has a **"Use the Mac camera"** button.
- The MacBook camera's "smoothing" is the camera's own processing; macOS does not let apps remove
  it. With a Mac camera open, the sidebar warns in orange if macOS applies an effect, and **"macOS
  video effects…"** opens the system panel (`AVCaptureDevice.showSystemUserInterface(.videoEffects)`);
  apps can only read those effects, not change them.

## OBS-style screen capture (Nov 30)

- **Generalized sources:** `SourceKind` (iPhone, Mac, Screen). `PhoneClient.mainSource` and
  `overlaySource` (what goes in the box). `MediaPipeline.display(_:source:)` gets each frame with
  its source.
- **Capture** (`ScreenCapture` with ScreenCaptureKit, `ScreenSource`, `ScreenPanel`): display,
  window or app; list with icons; live switching; PhoneVision itself is never captured; notice and
  fallback to the camera if the window or app closes; permission guide. ScreenCaptureKit only sends
  frames when something changes, so the last one is re-sent at the chosen fps (otherwise the camera
  box would freeze over a still screen). Up to 2560×1600.
- **Scenes** "Screen", "Screen + iPhone", "Screen + Mac".
- **Camera box**: drag to move in the preview and resize from the corners (`PipHandles`, snaps to
  center and edges), quick corners and sizes, shape (rectangle, rounded, circle), colored border,
  shadow.
- **Presenter cut-out** (`PersonCutout`, Vision on the Mac): only the person, no background, resting
  on the bottom edge; 30 fps.
- **Screen audio** (`AudioMixer`): the app or the system, mixed with the Mac microphone or the
  iPhone's (decoded with `AACDecoder` and moved to the Mac clock).
- **Area and zoom** (`ScreenCropEditor`, `sourceRect`): only that area at full resolution, zoom 1–4×.
- **Highlighted clicks** (`showMouseClicks`) and **named setups** (`pv.screen.presets`).
- Settings types decode tolerantly (a new field does not erase what was saved).
- Tested: iPhone 15 over cable (1080p60) in the box with "Screen + iPhone"; virtual webcam with
  screen + iPhone at a steady 30 fps (`vcprobe`); app mode; click rings.

## Images on top of the picture (Nov 30)

- `ImageSources` (list in `pv.images`; files copied to
  `~/Library/Application Support/PhoneVision/Images`), `ImagePanel`, `ImageHandles` (click to
  select, drag to move with snapping, corner to resize without distortion).
- Each image is decoded once (max 2560 px, EXIF orientation) into an IOSurface buffer.
  `PipCompositor.compose(images:)` draws them last, above everything.
- Options: size, opacity, 9 quick positions and full screen, show/hide, lock (ignores clicks), order
  and remove. Per scene: each image has `scenes` (nil = all).
- With visible images the Mac recording re-encodes (`PhoneClient.imagesActive`).
- **Animated GIFs (Dec 1):** GIF, PNG and WebP animations loop (`PictureLoader`: all frames decoded
  once, max 1280 px, 384 MB and 1000 frames in total; `ImageLayer.image(atUs:)` picks the frame by
  the app clock). Delays < 0.011 s become 0.1 s. `Tests/Gif/run.sh`: 11 checks.

## Text on top of the picture (Nov 30)

A text is an `ImageOverlay` with `text: TextStyle` that `TextRenderer` draws into a transparent
image (140 pt, sharp when scaled); editing redraws it. It shares everything else with images.

- Templates: **Title** (centered at the top), **Lower third** (name + role in a blue box, bottom
  left), **Banner** (center, dark box).
- Style: text and subtitle, any installed font, bold, italic, color, alignment, box (color and
  opacity) and shadow.

## Live streaming (Nov 30)

Own RTMP/RTMPS (no libraries): `Desktop/Live/RTMPCore.swift` (AMF0, chunks), `RTMPClient.swift`
(handshake, connect → releaseStream/FCPublish → createStream → publish, acks and pings,
`deleteStream` at the end), `LiveStreamer.swift` (program output fitted to 1080p/720p, hardware
H.264, keyframe every 2 s, AAC; if the network falls >1.5 s behind it drops until the next
keyframe), `LiveController.swift` (settings in `pv.live`, key in the keychain, reconnection 2→15 s
up to 10 times) and `LivePanel.swift`.

- Test server: `Tests/Live/run.sh [port] [key] [output] [seconds]` acts as YouTube, decodes
  everything it receives and saves the last frame as PNG.
- Tested against the test server: 30.0 fps, keyframe every 2.0 s, 429/429 video frames and 668/668
  audio frames decoded, clean close, clear message for a bad key. **Not tested** against real
  YouTube/Twitch or real RTMPS.

## Virtual microphone (Nov 30)

Own device "PhoneVision Micrófono" (Core Audio plug-in in C, `AudioDriver/`): 48 kHz stereo
loopback; each frame in the ring keeps its sample time, so a reader hears silence if nothing was
written (no echoes) and several apps can read at once.

- Built and signed in the "Build Virtual Microphone" phase and shipped in
  `Contents/Resources/PhoneVisionMic.driver`.
- App: `VirtualMicrophone` (install/uninstall with the administrator password and a coreaudiod
  restart) and `VirtualMicOutput` (the `AudioMixer` mix → the device).
- `Tests/VirtualMic/run.sh` loads the plug-in like coreaudiod without installing it: 18 checks.
- **Not installed or tested with Zoom/FaceTime yet.**

## Microphone filters (Nov 30)

`AudioFilterChain` (`Desktop/Media/AudioFilters.swift`) in the `AudioMixer`, on the microphone
input before mixing: gain → 80 Hz high-pass → noise gate (threshold, 6 dB hysteresis, 150 ms hold,
no clicks) → 4:1 compressor → −1 dBFS limiter. Settings in `pv.audio.filters` (off by default).
Card with meter and access to macOS voice isolation (`showSystemUserInterface(.microphoneModes)`).

- `Tests/AudioFilters/run.sh`: 10 checks with synthetic signals.
- Tested with a real microphone: with a room at ~−47 dB and the gate at −37 dB, pauses are fully
  silent and the voice passes intact.

## Global hotkeys (Nov 30)

`Hotkeys` (Carbon `RegisterEventHotKey`: works with PhoneVision in the background and without
accessibility permission). Scenes 1–9 (⌃⌥⌘1…9), record (⌃⌥⌘R), go live (⌃⌥⌘L), mute mic
(⌃⌥⌘M: `AudioSources.micMuted` mutes recording, streaming and the virtual mic) and virtual webcam
(⌃⌥⌘W). They can be changed in Settings › Shortcuts. `HotkeyHUD`: a 1 s floating notice. With two
PhoneVision instances open, only the first gets the hotkeys.

## Studio profiles (Nov 30)

`Profiles` + a "Profile" menu in the toolbar. A profile is a copy of the studio keys
(`Profiles.keys` and the `pv.bg.`/`pv.assist.` prefixes) in
`~/Library/Application Support/PhoneVision/Profiles/<id>.plist`; the list is in `pv.profiles`.

- Saved only when switching profiles; when applying, missing keys are removed (back to defaults)
  and `DesktopModel.reloadStudio()` reloads scenes, client, capture, images, audio, background,
  guides and live. Locked while recording or streaming.
- Not in profiles: paired iPhones, connection, folders, hotkeys, virtual mic, keys (keychain).

## Studio mode (Nov 30)

"Studio mode" toolbar button (`pv.studioMode`). `StudioArea`: "Preview" (operator only) and
"Program · ON AIR", with the "Transition" button (⌘↩; global ⌃⌥⌘T). In studio mode the scene bar
and ⌘1…9 go to the preview; global scene hotkeys still go on air.

- `MediaPipeline.latestFrame(of:)` keeps the last frame of each source; `StudioPreviewRenderer`
  composes the preview scene (~20 fps) in its own layer.
- Limitations: the preview has no background effect; the box and images are adjusted on the
  Program side.

## Instant replay (Nov 30)

Hotkey ⌃⌥⌘S. `ReplayBuffer` encodes the program output (1080p30, 8 Mbps, keyframe every 1 s) and
keeps the last 30/60/120 s of H.264 + AAC packets in memory (trimming whole GOPs); `save` writes an
MP4 by copying. `ReplayController` saves into the videos folder. `OutputFitter` is shared by
streaming and replay.

- Tested: a 30.4 s clip saved with ⌃⌥⌘S from Finder, steady 30 fps, voice in sync.

## Chroma key (Nov 30 – Dec 1)

New mask source **"Chroma"** (`MaskSource.chroma`). `ChromaKeyer` (`Desktop/Media/ChromaKey.swift`):
two color cubes on the GPU (`CIColorCubeWithColorSpace`, 48³), rebuilt only when settings change:
mask by Cb/Cr distance (chroma shadows go too) and spill removal by limiting the key color's
dominant channel to the mean of the other two. With a neutral key color (white wall) brightness
counts too. Eyedropper with `NSColorSampler`.

- `Tests/Chroma/run.sh`: 14 checks with a synthetic picture.
- Tested with the Mac camera against a white wall: wall and ceiling go, furniture stays; ~7 ms per
  frame.

## Audio mixer (Dec 1)

**Mixer** card at the top of the Audio tab (`MixerCard`, `PeakMeter`): microphone strip (volume
0–150 %, mute), screen audio strip and the output with a clipping warning. `AudioMixer.meters`
gives RMS and peak after each strip's volume.

- The iPhone microphone always goes through the mixer; its AAC is decoded and re-encoded at 128 kbps.
- `Tests/Mixer/run.sh`: 7 checks with the real mixer and two tones.

## App icon (Dec 1)

`Phone Vision/AppIcon.icon` (Icon Composer, Liquid Glass). Design: **"Eye-lens", light variant**:
white to pearl-gray background, dark lens with a blue-gray ring, blue iris and a red "recording"
pupil, two highlights. SVG layers in `Assets/`.

## Fixed: the iPhone picture stuttered and jumped (Dec 8)

Symptom (iPhone 15 over cable, 1080p60 at 50 Mbps, "Balanced" blur on the Mac): 60 fps received,
32 shown, 3372 dropped, 201 ms. **Cause:** the decoder waited for each frame's effects (more than
the 16.7 ms available); when the queue (15 packets) filled up it was flushed and it waited for the
next keyframe.

**Fix:** `LatestFrame` (`Desktop/Media`) separates decoding from drawing: everything is decoded and
the effects, on the `pv-render` queue, always take the newest frame. Checked on the real iPhone on
Dec 10: 60/60 fps, 74 ms.

- `Tests/Frames/run.sh`: 8 checks.
- To compare builds without touching settings: copy the app, change `CFBundleIdentifier`, sign with
  `codesign -f -s -` and import the settings into that domain (with `pv.vcam.enabled` off).

## Colored toolbar icons (Dec 10)

`StatusIcon` (`DesktopRootView.swift`): gray when off, colored when on. Record: blinking red; live:
blinking red on air, orange while connecting; virtual webcam green; studio mode blue; muted mic red.

## Blur at 0 % = untouched picture (Dec 10)

`BlurPlan` (`BackgroundProcessor.swift`): 0 % (< 0.5 %) means no effect (no mask, no re-encoding);
strength up to 80 px at 1080p, proportional to the picture size; a reduced copy only for strong
blur. `Tests/Background/run.sh`: 8 checks.

## Xcode warnings, iPhone audio and an iPhone code review (Dec 10)

- **33 warnings → 0** (macOS and iOS). The "Build Virtual Microphone" phase declares an output
  (`PhoneVisionMic.stamp`): it no longer runs on every incremental build and **no longer breaks the
  app's signature**.
- **Replay:** each track is fed from its own task; from a single loop the writer waited on one track
  and hung after ~2 s. `Tests/Replay/run.sh`.
- **Fixed (bug since Dec 1):** with the iPhone mic and no screen audio, the mix produced nothing:
  recordings, live and replay were **silent**. `AudioSources.updateMixer` now counts the iPhone.
- **iPhone app line-by-line review:** locking in `CameraStreamer`, `AnnexB.accessUnit` no longer
  reads past the buffer with non-contiguous blocks, `VideoEncoder` races fixed, and more.

## UI reorganized: 4 tabs and a Settings window (Dec 10)

- **Right panel in 4 task tabs:** **Sources** (sub-tabs iPhone, Screen, Image, Text),
  **Composition**, **Audio** and **Outputs**. `Desktop/UI/Inspector.swift`; the tab is remembered
  (`pv.ui.tab`, `pv.ui.sourceTab`).
- **Settings window** (⌘,): Streaming (presets, quality; "Unapplied changes" + Discard), Files and
  Shortcuts.
- Toolbar with icon and text; stats as a compact chip with a health dot; "In use" in green in the
  sidebar; collapsible manual connection.
- iPhone: "Microphone" row, "Black screen (saves battery)" button, USB "In use".

## Languages, Settings button and illustrated guide (Dec 10)

- **Settings button** (gear) next to the sidebar button. The system sidebar toggle was replaced by
  our own "Hide" button (in Spanish the long label pushed the gear into the overflow menu). Removing
  the system button made the column open at 144 px the first time: fixed with a minimum width on
  its content.
- The app follows the system language (`CFBundleLocalizations` is needed: without it, iOS with no
  `es.lproj` could pick English). Settings › General sets the Mac's language (`AppleLanguages` in
  the app's domain) and offers "Relaunch now". On the iPhone, a "Language" row opens its Settings.
- **Guide** (Settings › Guide, Help ⌘?): 8 topics with real screenshots in each language and
  numbered marks matching the steps. Screenshots made with the isolated copy and the simulator
  (`PHONEVISION_DESKTOP_NAME=Mac` hides the Mac's real name).

## 15 languages (Dec 16–17)

- Mac and iPhone in **es, en, pt, it, fr, de, el, nl, da, nb, pl, cs, ro, ja, ko** (841 strings +
  4 permission texts per language). Informal address in de/it/nl/da/nb/ro/pl; formal in
  fr/pt/cs/el; polite in ja/ko. `AppLanguage` has them all, with `matching()` (no/nn → nb).
- The sidebar's minimum width depends on the language (`DesktopRootView.sidebarMinWidth`): in
  German "Einstellungen" pushed "Ausblenden" out of view. The guide's "window" marks move when the
  sidebar is wider (`GuideImages.windowMark`).
- Guide: picture in the current language → English → Spanish. **Screenshots in all 15 languages**
  (`Tests/GuideShots/guideshots.sh`). The "settings" and "connect" marks are placed per language
  from what `Tests/GuideShots/gentabs.sh` measures in the pictures (`Desktop/UI/GuideMarks.swift`).
- Tested: builds with no warnings (Mac and iOS); Protocol, Frames, Mixer and Replay → ALL PASSED;
  the guide checked in the app in German and English. Installed on Dec 17 on the Mac and the
  iPhone 15 (Release). Real-camera check over Wi-Fi: 1080p24, 83 ms, 0 drops, audio.

## Resume here

State on Dec 17: everything is committed (`main`) and published at
https://github.com/Sh909/PhoneVision (public, MIT; commits use the GitHub noreply address). The
15-language build with the guide is installed on the Mac (/Applications, Release) and the
iPhone 15 (Release).

The app is also on the author's website, https://sh909.github.io/phonevision/ (16 languages,
generated by `tools/build.py` in the `Sh909/Sh909.github.io` repository: texts in
`tools/content.py` and `tools/app_texts.py`), and on the GitHub profile README (`Sh909/Sh909`).
If the app's features change, update those texts too. All three repositories had their history
rewritten on Dec 17 so every commit uses the GitHub noreply address; set it in the local git config
before committing.

What the app does today (a small live studio for iPhone + Mac):

- **Video sources:** iPhone camera (USB or Wi-Fi), Mac cameras (built-in, USB, Continuity, Desk
  View) and display, window or app capture; images, animated GIFs and text on top, in all scenes
  or only some.
- **Composition:** picture in picture (movable box or presenter cut-out), **scenes** (⌘1…⌘9, cut or
  fade), **fixed canvas** (1920×1080, 1080×1920, 1280×720; fit, fill or blurred background),
  **studio mode** (preview and program).
- **Background:** blur, color or image. The mask is computed by the iPhone (default), the Mac, the
  iPhone with depth ("Main" lens) or a **chroma key**.
- **Audio:** iPhone mic, Mac mic or none, plus screen audio; **mixer** with volume, mute and meters;
  microphone **filters**.
- **Outputs:** preview, virtual webcam "PhoneVision Camera" (tested in FaceTime and OBS 33), virtual
  microphone (not installed yet), recording on the Mac (direct copy or re-encoded), recording on the
  iPhone, live streaming (RTMP/RTMPS) and instant replay.
- **Control:** global hotkeys, full studio profiles, 15 languages, in-app guide.

### To do (suggested order)

1. With the user: stream to real YouTube/Twitch (and RTMPS) and install the virtual microphone.
2. **Lip sync** with the Mac microphone: record 15 s with 3 loud claps near the MacBook and analyze
   with `Tests/Media/run.sh sync <file>`.
3. Test in **Zoom** (not installed) and the virtual webcam at 720p.
4. Next OBS-style ideas: more transitions (slide, wipe, stinger).
5. Minor: USB microphones and webcams; depth in 4K; Wi-Fi with the iPhone mask.
6. Website: on Dec 17 https://sh909.github.io/phonevision/ did not show up in web search yet (published
   that day). The user can request indexing in Google Search Console (URL inspection) and resubmit
   `sitemap.xml`; check again in a few days.

### How to test

```sh
open "Phone Vision.xcodeproj"              # "My Mac" destination for the Mac, the iPhone for the phone
Tests/Protocol/run.sh                       # protocol, pairing and canvas geometry
Tests/AudioFilters/run.sh                   # microphone filters
Tests/Mixer/run.sh                          # audio mixer
Tests/VirtualMic/run.sh                     # virtual microphone without installing it
Tests/Chroma/run.sh                         # chroma key
Tests/Background/run.sh                     # background blur (0 % untouched)
Tests/Frames/run.sh                         # a Mac slower than the camera: no stutter
Tests/Replay/run.sh                         # instant replay: 4 s with video and audio
Tests/Gif/run.sh                            # animated GIFs in the Image tab
Tests/Live/run.sh [port] [key] [output] [seconds]   # test RTMP server
Tests/UI/run.sh                             # drags the visible tab's sliders (PVUI_PID=<pid>)
Tests/Media/run.sh vcprobe 30 /tmp/vc       # reads "PhoneVision Camera" like Zoom/OBS do
Tests/Media/run.sh audioprobe|sync|vidcheck|fdiff <file.mp4>
Tests/GuideShots/guideshots.sh <lang>       # guide screenshots (isolated copy + simulator)
Tests/GuideShots/gentabs.sh                 # re-measures the guide marks
```

- **Before installing in /Applications:** build Release into a fresh folder (`-derivedDataPath`)
  and check `codesign --verify --deep --strict`.
- **Simulator** (without touching the real camera): open the app in the "iPhone 17" simulator and
  on the Mac set `PHONEVISION_CONNECT_TCP=127.0.0.1:47800`; `-PV_DIAG_ROTATION 90` simulates a
  portrait iPhone. The simulator shares the Mac's clock, so it cannot test clocks (use the iPhone).
- **Before testing on the Mac:** close other PhoneVision windows (e.g. the one from Xcode); they
  share settings and the iPhone session.
- **Real iPhone:** do not open and close its camera in a loop (it fails); one session per test.
