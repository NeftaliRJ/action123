<div align="center">

<img src="Assets/AppIcon.png" width="160" alt="Action123 app icon">

# Action123

**Record a walkthrough and turn it into a polished demo on your Mac.**<br>
Follow clicks with smooth camera moves, trim pauses and export a video or looping GIF.

<p>
  <img src="https://img.shields.io/badge/macOS-14%2B-000000?logo=apple&logoColor=white" alt="macOS 14+">
  <img src="https://img.shields.io/badge/Swift-SwiftUI-F05138?logo=swift&logoColor=white" alt="Swift and SwiftUI">
  <img src="https://img.shields.io/badge/status-preview-226569" alt="Preview">
  <img src="https://img.shields.io/badge/license-MIT-blue" alt="MIT license">
</p>

<a href="https://portfolio.neftalirj.com/projects/action123"><b>Project page and demo</b></a> ·
<a href="#why-action123">Why</a> ·
<a href="#features">Features</a> ·
<a href="#install">Install</a> ·
<a href="#keyboard-shortcuts">Shortcuts</a> ·
<a href="#mcp-server-action123mcp">MCP server</a> ·
<a href="#privacy">Privacy</a> ·
<a href="#development">Development</a> ·
<a href="ROADMAP.md">Roadmap</a>

</div>

## Why Action123?

A raw screen recording is hard to follow: the pointer is small, the pauses are long and the important detail is lost in a full-size window. Fixing that usually means a separate video editor.

Action123 does it in one native app. It records your screen, turns clicks into zooms you can edit, and frames the result for sharing. The included MCP server lets an AI agent produce the same kind of demo from a website URL.

## Features

- Record a display, a window or a selected region at up to 60 fps. Add system audio, webcam video and microphone narration (microphone requires macOS 15+).
- Turn clicks into editable zoom segments. Follow the cursor, adjust the framing or split a zoom on the timeline.
- Trim the recording, adjust playback speed and remove detected pauses reversibly.
- Frame the video with rounded corners, padding and built-in backgrounds. Additional wallpapers appear when installed on your Mac.
- Preview camera framing, background removal and text blur before exporting.
- Export H.264, HEVC, ProRes 422 or a looping GIF in landscape, portrait or square formats.

## Install

Build this preview from source on macOS 14 or later with Swift 6 and a macOS 15 or newer SDK. Install the Apple Command Line Tools with `xcode-select --install` if needed. Then run:

```bash
git clone https://github.com/NeftaliRJ/action123.git
cd action123
./scripts/build-app.sh --open
```

The script creates `build/Action123.app`. To install it in Applications, copy the bundle there before granting permissions and launch that copy. Choose a capture source, enable the inputs you want and start recording. Stop from the menu bar or with the shortcut below to open the editor.

### Screen recording access

In **System Settings → Privacy & Security**, allow screen recording for the copy you launch. Quit and reopen it if macOS requests a restart. Local builds use ad hoc signing by default. Rebuilding can make macOS ask again. Set `ACTION123_SIGNING_IDENTITY` to an installed signing identity for consistent signing across builds.

## Keyboard shortcuts

| Keys | Action |
| --- | --- |
| ⇧⌘2 | Stop recording globally when the shortcut is available |
| ⌘S | Save the current project as a new bundle |
| ⌘O | Open a saved project |

## Privacy

Capture and editing run locally. A saved `.action123` project includes original media, mouse events, any enabled shortcut labels and edit settings. Blur and trim edits apply to rendered output. Review the export before sharing it, since automatic text detection can miss sensitive content.

## Development

Run `./scripts/test.sh` for the Swift tests and `./scripts/build-app.sh` for a signed local build. The app uses Apple frameworks and Swift Package Manager.

| Directory | Contents |
| --- | --- |
| `Sources/Action123/App`, `UI` | App state, recorder controls and editor |
| `Capture`, `Tracking`, `Audio` under `Sources/Action123` | ScreenCaptureKit, camera, pointer events and pause detection |
| `Models`, `Compositor`, `Export`, `Projects` under `Sources/Action123` | Timeline, rendering, encoding and project storage |
| `Assets`, `macos`, `scripts` | Icon, bundle metadata and build tools |
| `Tests/Action123Tests` | Editing regression tests |

See [Contributing](CONTRIBUTING.md) for testing and pull request guidelines, and the [roadmap](ROADMAP.md) for planned work.

## MCP Server (`Action123MCP`)

Action123 includes a native Swift MCP server (`Action123MCP`) to inspect websites or dashboards, authenticate via **macOS Keychain secrets** or persisted sessions, generate demo storyboards, and export **4K 60fps** demo videos automatically. See the [MCP guide](MCP_README.md) for setup, `mcp.json`, and ready-to-use prompts.

## Project page and related apps

See the [Action123 project page](https://portfolio.neftalirj.com/projects/action123) for a video demo and an overview. Other open source Mac apps by the same author:

- [Nido](https://github.com/NeftaliRJ/Nido): run Windows 11 ARM64 in a native Mac window
- [SwissKit](https://github.com/NeftaliRJ/SwissKit): private image and document tools for Mac
- [PaceBar](https://github.com/NeftaliRJ/PaceBar): AI coding usage in the Mac menu bar

## License

[MIT](LICENSE)
