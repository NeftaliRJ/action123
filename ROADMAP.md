# Action123 Roadmap

An open-source roadmap toward a full-featured, minimalist macOS motion screen studio.

---

## Phase 1 — Core MVP (`v0.1.0`) ✅
- [x] Native `ScreenCaptureKit` 60fps display capture (`AVAssetWriter` H.264)
- [x] 60Hz global cursor & left/right click telemetry (`CursorEvent` JSON)
- [x] Heuristic `AutoZoomPlanner` for click-driven zoom segments
- [x] `MotionEngine` with cubic ease-in-out camera & Gaussian cursor smoothing
- [x] GPU-accelerated `CoreImage` compositor (gradient backgrounds, padding, rounded corners, MP4 export)
- [x] Minimalist SwiftUI HUD + Studio Editor + Menu Bar Extra

---

## Phase 2 — Precision Capture, Scrubbing & Audio (`v0.2.0`)
- [x] **Window & Region Picker** (window menu, area selection overlay, and window bounds tracking)
- [x] **Frame-Based Scrubbing** (`AVPlayerItemVideoOutput` pixel buffers rendered through Core Image and Metal)
- [x] **System Audio + Microphone Capture** (separate ScreenCaptureKit tracks, with microphone capture on macOS 15+)
- [x] **Click Ripple & Shortcut HUD** (optional Command and Control shortcut overlays)
- [x] **High-DPI Cursor Rendering** (scalable vector pointer, dot, and hidden modes)
- [x] **Real-Time Preview Compositor** (shared frame rendering for preview and export)

---

## Phase 3 — Timeline, Webcam AI & Privacy (`v0.3.0`)
- [x] **Interactive Visual Timeline** (drag, resize, split, and delete zoom segments)
- [x] **Webcam PiP, Face Framing & Person Matting** (optional camera track, editable face-centered crop and on-device Vision background removal)
- [x] **OCR & Sensitive Data Auto-Blur** (`Vision` `VNRecognizeTextRequest` to detect & blur API keys, emails, or passwords on screen)
- [x] **Silence & Dead-Air Detection** (per-track RMS analysis, timeline markers and reversible pause cuts for playback and export)
- [ ] **Motion Blur Shader** (custom Metal compute/fragment shader for cinematic pan & cursor blur)

---

## Phase 4 — Social Formats, AI Audio & Pro Export (`v0.4.0`)
- [x] **Aspect Ratio Reformatting** (16:9, 9:16, 1:1, and 4:5 with shared framing)
- [ ] **On-Device Whisper Captions & Apple Speech** (`whisper.cpp` / `SFSpeechRecognizer` word-by-word animated subtitles + text-based trimming)
- [ ] **Offline Audio Enhancement Chain** (`AVAudioUnit` / Apple Silicon MLX noise suppression & loudness normalization)
- [x] **ProRes 422, HEVC & Native GIF Export** (double-resolution video option and looping GIFs up to 960 px)

---

## Phase 5 — Distribution & Ecosystem (`v1.0.0`)
- [ ] Signed & notarized `.app` / `.dmg` GitHub Releases + Homebrew Cask (`brew install --cask action123`)
- [x] `.action123` project bundles (portable media, cursor events, and non-destructive edits)
- [ ] Global hotkeys (`Cmd + Shift + 2` to start/stop, `Cmd + Shift + P` to pause)
- [ ] Plugin/preset sharing format for community backgrounds & cursor packs
