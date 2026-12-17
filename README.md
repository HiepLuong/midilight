# Midilight

A lightweight, fast-loading, native macOS piano MIDI player with studio acoustic environments, modular file-based presets, and a dual-signal Metal visualizer engine.

Built with pure Apple frameworks (**Swift, SwiftUI, AVFoundation, AudioToolbox, Accelerate, Metal**) — zero Electron, zero third-party dependencies, Universal Binary (`arm64` + `x86_64`, macOS 14.0+ Sonoma).

## Features

- **Real-Time Piano & Hybrid GM Audio Engine**
  - Sample-accurate `AudioToolbox` MIDI parser & high-priority lookahead scheduler with `0.5x–1.5x` pitch-preserving tempo scaling and CC64 sustain reconstruction on seek.
  - **Solo Piano** & **Full GM** modes — piano channels (Programs `0–7`) always play through your chosen Piano SoundFont, with a musical velocity lift curve for soft *pp/p* dynamics.
  - **6-Band Mastering EQ** + **Acoustic Environments** (*Studio Warm Chamber*, *Dry Close-Mic Booth*, *Wood Recital Room*, *Symphonic Concert Hall*, *Cathedral Nave*) with automatic loudness compensation across rooms.
  - **Curated Classical Piano Catalog:** Built-in *Concert Grand (System DLS)* & CC0 *Upright Piano KW*, plus one-click in-app download & uninstall for *Nice-Steinway v3.8*, *Bösendorfer 280 VC*, *Bösendorfer 290 Imperial*, *Yamaha YDP*, *Yamaha C5 (Salamander v3)*, and *Kawai Upright KW*.

- **Dual-Signal Metal Visualizer Engine (7 Built-In Engines + Custom `.metal` Shaders)**
  1. **Piano Cascade** — Bottom 88-key keyboard with studio shadows, thin neon falling light strips, reactive LED light bar, and rising sparkle bursts.
  2. **Spiral Dot Vortex** — 48,400-point 3D golden-emerald Archimedean spiral.
  3. **Emerald Wave Points** — 48,400-point 3D sweeping mint ocean waves.
  4. **Pastel Bokeh Dance** — Dreamy out-of-focus pastel camera bokeh swarm.
  5. **Pastel Fur Sphere** — 280,800-vertex connected 3D feathered pastel wave sphere.
  6. **Studio Oscilloscope** — Trigger-locked warm amber beam with subtle phosphor fade-out.
  7. **Radial Segmented Spectrum** — 53 concentric cyan-to-pink segmented LED bars on pure black.

- **Modular Preset Studio & Playlist Library**
  - Portable file-based presets (`.piano.json`, `.env.json`, `.fx.json`, `.viz.json`, and runtime-compiled custom `.metal` shaders) with live audio/visual preview, import, and export.
  - Collapsible bottom playlist drawer with security-scoped bookmarks, drag-and-drop folders/files, drag-to-reorder, search, shuffle, repeat, and fullscreen auto-hiding controls.

## Keyboard Shortcuts

| Shortcut | Action |
|---|---|
| `Space` | Play / Pause |
| `←` / `→` | Seek ±5s |
| `⌘←` / `⌘→` | Previous / Next Track |
| `1` – `7` | Switch Visualizer Preset |
| `⌘E` | Open Preset Studio & Importer |
| `⌘F` | Toggle Pure-Visualizer Fullscreen |
| `⌘L` | Toggle Playlist Drawer |
| `⌘⇧V` | Hide / Show Visualizer |
| `⌘O` | Open MIDI Files / Folders |

## Building from Source

Requires macOS 14.0+, Xcode, and [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```bash
xcodegen generate
open Midilight.xcodeproj
```

To build the Universal Binary `.app`, `.dmg`, and macOS `.pkg` installer locally:

```bash
LOCAL_ADHOC=1 ./scripts/release.sh
```

Outputs are written to `build/release/`:
- `Midilight.app`
- `Midilight-1.0.0-Universal.dmg`
- `Midilight-1.0.0-Universal.pkg`

## Licenses & Credits

Bundled and catalog SoundFonts use permissive licenses (CC0, CC-BY 3.0, Free Art License 1.3), credited in-app under **Midilight → About Midilight & Licenses**.
