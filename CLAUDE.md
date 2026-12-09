# Second Screen – project instructions for Claude Code

## What this project is
Use an Android phone as a **second display for a Mac** (like Apple's Sidecar, but for Android).
The Mac captures a display, encodes it as H.264 and streams it over the local network (or USB)
to the phone, which decodes and shows it. Later the phone sends touch events back.

Owner: Diego (Brazilian developer, learning English at a basic level).

## How to talk to Diego
- Explain plans, changes and errors **in Portuguese (pt-BR)**, in simple words.
- Before big changes, say what you will change and why. After, explain how the new code works.
- When there is more than one possible approach, say which one you recommend and why.

## Code style (mandatory)
- ALL code in **English**: variables, functions, types, constants, comments, commit messages, log messages, UI strings.
- Use full descriptive names. No abbreviations: `videoDecoder`, not `dec`; `button_1`, not `btn1`;
  `sequenceParameterSet`, not `sps` (except inside short local math).
- Small, focused files. Comments explain *why*, not *what*.

## Repository layout
```
second-screen/
├── CLAUDE.md                ← this file
├── README.md                ← step-by-step guide (Portuguese)
├── starter-code/            ← original files of step 1 (reference only)
├── mac/SecondScreenMac/     ← Xcode project (Swift + SwiftUI, macOS app)
└── android/SecondScreenAndroid/ ← Android Studio project (Kotlin)
```

### Mac app (Swift) – pipeline
`VirtualDisplayManager` (private `CGVirtualDisplay`, Retina mode, declared in `VirtualDisplayPrivateAPI.h`)
→ `ScreenCapturer` (ScreenCaptureKit, captures the virtual display scaled to the phone size) → `VideoEncoder` (VideoToolbox, H.264 low latency)
→ `NetworkServer` (Network.framework, TCP, port 50505) → phone.
`StreamController` wires them and feeds the SwiftUI `ContentView`.

### Android app (Kotlin) – pipeline
`ScreenStreamClient` (TCP socket → MediaCodec async decoder → SurfaceView). `MainActivity` builds the UI in code.

## Wire protocol (both directions, same TCP socket) – keep both sides in sync!
Every message: `[1 byte type][4 bytes payload length, big-endian][payload]`

| Type | Name | Payload |
|------|------|---------|
| 1 | videoSize | width UInt32 BE + height UInt32 BE |
| 2 | sequenceParameterSet | H.264 SPS NAL unit, no start code |
| 3 | pictureParameterSet | H.264 PPS NAL unit, no start code |
| 4 | videoDeltaFrame | Annex-B frame |
| 5 | videoKeyFrame | Annex-B frame (SPS/PPS are sent right before it) |

Phone → Mac (numbers start at 20):

| Type | Name | Payload |
|------|------|---------|
| 20 | touchEvent | action UInt8 (0 down, 1 move, 2 up) + x Float32 BE + y Float32 BE (0…1 of the video) |

If you change the protocol, update `MessageProtocol.swift`, `ScreenStreamClient.kt` and this table together.
On the Mac, `TouchInputInjector` turns touch events into `CGEvent` mouse events (needs Accessibility permission).

## Build and run commands
- Mac (build only): `xcodebuild -project mac/SecondScreenMac/SecondScreenMac.xcodeproj -scheme SecondScreenMac -configuration Debug build`
  Running and permissions (Screen Recording) must be done by Diego in Xcode (⌘R).
- Android: `cd android/SecondScreenAndroid && ./gradlew assembleDebug`
  Install on the connected phone: `./gradlew installDebug` (needs USB debugging on).
- USB mode (later): `adb reverse tcp:50505 tcp:50505`, then connect the phone to `127.0.0.1`.

## Important technical decisions
- Xcode build settings: **Default Actor Isolation = nonisolated**, **Swift Language Version = 5**.
  The capture/encoder/network classes run on background queues; only `StreamController` is `@MainActor`.
- H.264 Constrained Baseline, no B-frames, hardware encode/decode, ~30 fps, ~8 Mbit/s.
- When the network is behind, the Mac drops delta frames and asks for a new key frame (no growing delay).
- App Sandbox is **OFF** (empty entitlements): `CGVirtualDisplay` and `CGEvent` injection do not work inside it.
  The app can never ship on the Mac App Store (private API anyway).
- Phone size is hard-coded in `StreamController` (1600x720, Galaxy A06) until the phone sends it.

## Roadmap
1. ✅ Mirror main display Mac → Android over TCP (starter code).
2. Measure and reduce latency (encoder settings, Android `KEY_LOW_LATENCY`, frame pacing).
3. ✅ Virtual display with `CGVirtualDisplay` (private API; see the open-source project DeskPad) and capture it instead of the main display → real second screen.
4. Automatic discovery with Bonjour (`NWListener.service` on Mac, `NsdManager` on Android).
5. ✅ (single finger: click, drag, double click) Touch input: phone sends touch events → Mac injects mouse events with `CGEvent` (needs Accessibility permission).
6. USB mode with `adb reverse`; later HEVC and Retina resolution.
