import Action123Core
import SwiftUI
import AVFoundation
import AppKit

public struct StudioEditorView: View {
    @ObservedObject var state: Action123State
    @State private var player: AVPlayer?
    @State private var timeObserver: Any?
    @State private var currentTime: TimeInterval = 0
    @State private var isPlaying: Bool = false
    @State private var selectedZoomID: UUID?
    @State private var zoomDragOrigin: ZoomSegment?
    @State private var exportFormat: VideoExportFormat = .h264
    @State private var scanningSensitiveText = false

    private enum InspectorPanel: String, CaseIterable {
        case edit = "Edit", appearance = "Appearance", export = "Export"
    }
    @State private var panel: InspectorPanel = .edit
    @State private var scanningPauses = false
    @State private var pauseError: String?
    @State private var skippingPause = false

    private enum ZoomDragMode {
        case move, start, end
    }

    public init(state: Action123State) {
        self.state = state
    }

    public var body: some View {
        if let session = state.currentSession {
            VStack(spacing: 0) {
                workspaceHeader
                Divider()
                HStack(spacing: 0) {
                    ZStack {
                        StudioBackdrop()
                        livePreviewCanvas(session: session)
                            .shadow(color: .black.opacity(0.5), radius: 14, y: 5)
                            .padding(28)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    Divider()
                    VStack(spacing: 0) {
                        HStack(spacing: 5) {
                            inspectorButton(.edit, icon: "slider.horizontal.3")
                            inspectorButton(.appearance, icon: "paintpalette")
                            inspectorButton(.export, icon: "square.and.arrow.up")
                        }
                        .padding(12)
                        .disabled(scanningSensitiveText)
                        Divider()
                        ScrollView {
                            VStack(alignment: .leading, spacing: 16) {
                                switch panel {
                                case .edit:
                                    if let selectedZoomID, let index = session.zoomSegments.firstIndex(where: { $0.id == selectedZoomID }) {
                                        zoomInspector(session: session, index: index)
                                        Divider()
                                    }
                                    trimAndSpeedInspector(session: session)
                                    Divider()
                                    pauseInspector(session)
                                    Divider()
                                    PrivacyInspector(state: state, session: session, scanning: $scanningSensitiveText)
                                case .appearance:
                                    styleInspector(session: session)
                                case .export:
                                    LabeledContent("Edited duration", value: formatTime(EditedPlayback(session).duration))
                                        .monospacedDigit()
                                    Divider()
                                    exportSection.disabled(scanningSensitiveText || scanningPauses)
                                }
                            }
                            .padding(16)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .frame(width: 282)
                    .background(StudioPalette.panel)
                }
                Divider()
                VStack(spacing: 8) {
                    transportBar(session: session)
                    timelineRuler(session)
                    SourceFilmstrip(session: session)
                        .id(session.style.blurSensitiveText != false && session.sensitiveTextFrames != nil)
                        .frame(height: 32)
                        .overlay {
                            GeometryReader { geo in
                                Rectangle().fill(.white)
                                    .frame(width: 2)
                                    .offset(x: min(max(currentTime / max(session.duration, 0.01), 0), 1) * geo.size.width - 1)
                            }
                        }
                        .overlay {
                            GeometryReader { geo in
                                Color.clear.contentShape(Rectangle())
                                    .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                                        seek(to: session.duration * min(max(drag.location.x / max(geo.size.width, 1), 0), 1))
                                    })
                            }
                        }
                    interactiveTimeline(session: session)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .background(StudioPalette.panel)
            }
            .frame(minWidth: 860, minHeight: 600)
            .background(StudioPalette.base)
            .preferredColorScheme(.dark)
            .tint(StudioPalette.mint)
            .onChange(of: selectedZoomID) { _, selected in
                if selected != nil && !scanningSensitiveText { panel = .edit }
            }
            .task(id: scanningPauses) {
                guard scanningPauses else { return }
                do {
                    let pauses = try await SilenceDetector.scan(session)
                    try Task.checkCancellation()
                    guard state.currentSession?.id == session.id else { return }
                    state.currentSession?.detectedPauses = pauses
                } catch {
                    if Task.isCancelled { return }
                    pauseError = error.localizedDescription
                }
                scanningPauses = false
            }
            .onAppear {
                setupPlayer(for: session)
            }
            .onDisappear {
                teardownPlayer()
            }
        }
    }

    private var workspaceHeader: some View {
        HStack(spacing: 12) {
            Image(systemName: "rectangle.inset.filled.and.person.filled")
                .foregroundStyle(StudioPalette.mint)
            Text(state.projectTitle)
                .font(.system(size: 14, weight: .semibold))
                .lineLimit(1)
            Spacer()
            Button { state.saveProject() } label: {
                Label("Save Project", systemImage: "square.and.arrow.down")
            }
            .buttonStyle(.borderless)
            Button { panel = .export } label: {
                Label("Export", systemImage: "arrow.up.right")
                    .fontWeight(.semibold)
                    .foregroundStyle(StudioPalette.base)
                    .padding(.horizontal, 13).padding(.vertical, 6)
                    .background(StudioPalette.mint, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(scanningSensitiveText)
        }
        .padding(.horizontal, 18).frame(height: 45)
        .background(StudioPalette.panel)
    }

    private func inspectorButton(_ choice: InspectorPanel, icon: String) -> some View {
        Button { panel = choice } label: {
            Label(choice.rawValue, systemImage: icon)
                .font(.system(size: 12, weight: .semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7)
                .foregroundStyle(panel == choice ? StudioPalette.mint : Color.secondary)
                .background(panel == choice ? StudioPalette.surface : .clear, in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(panel == choice ? .isSelected : [])
    }

    private func timelineRuler(_ session: RecordingSession) -> some View {
        GeometryReader { geo in
            Canvas { context, size in
                for i in 0...32 {
                    let x = size.width * CGFloat(i) / 32
                    let major = i.isMultiple(of: 4)
                    var tick = Path()
                    tick.move(to: CGPoint(x: x, y: size.height))
                    tick.addLine(to: CGPoint(x: x, y: size.height - (major ? 6 : 3)))
                    context.stroke(tick, with: .color(.secondary), lineWidth: 1)
                    if major {
                        let text = Text(formatTime(session.duration * Double(i) / 32))
                            .font(.system(size: 9, design: .monospaced)).foregroundColor(.secondary)
                        context.draw(text, at: CGPoint(x: x, y: 0), anchor: i == 0 ? .topLeading : (i == 32 ? .topTrailing : .top))
                    }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { point in seek(to: session.duration * min(max(point.x / max(geo.size.width, 1), 0), 1)) }
        }
        .frame(height: 18)
    }

    @ViewBuilder
    private func pauseInspector(_ session: RecordingSession) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Audio Pauses", systemImage: "waveform").font(.headline)
            if scanningPauses {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Analyzing audio…")
                    Spacer()
                    Button("Cancel") { scanningPauses = false }
                }
            } else if let pauses = session.detectedPauses {
                if pauses.isEmpty {
                    Text("No pauses of one second or longer.").foregroundStyle(.secondary)
                } else {
                    let seconds = pauses.reduce(0) { $0 + $1.end - $1.start }
                    Label(String(format: "%d %@ · %.1f s", pauses.count, pauses.count == 1 ? "pause" : "pauses", seconds), systemImage: "minus.rectangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Toggle("Skip pauses in playback and export", isOn: Binding(
                        get: { session.cutSilence == true },
                        set: { state.currentSession?.cutSilence = $0 }
                    ))
                }
            } else {
                Button("Detect Pauses") {
                    pauseError = nil
                    scanningPauses = true
                }
                .disabled(state.isExporting)
                Text("Find quiet intervals of at least one second across the recorded audio tracks.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let pauseError { Text(pauseError).font(.caption).foregroundStyle(.red) }
        }
    }

    // MARK: - Live Preview Canvas with Real-Time Auto-Zoom

    @ViewBuilder
    private func livePreviewCanvas(session: RecordingSession) -> some View {
        Group {
            if let player, let item = player.currentItem {
                CompositedPreview(item: item, session: session, events: state.loadedEvents)
            } else {
                ProgressView()
            }
        }
        .aspectRatio(session.style.aspectRatio.ratio, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onTapGesture {
            togglePlayback(session: session)
        }
    }

    // MARK: - Transport Bar

    @ViewBuilder
    private func transportBar(session: RecordingSession) -> some View {
        HStack(spacing: 12) {
            Button {
                togglePlayback(session: session)
            } label: {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .frame(width: 20)
            }
            .buttonStyle(.bordered)

            Text("\(formatTime(currentTime)) / \(formatTime(session.duration))")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)

            Spacer()

            Picker("Quality", selection: binding(\.style.activeResolution)) {
                ForEach(CanvasStyle.ResolutionPreset.allCases) { preset in
                    Text(preset.rawValue).tag(preset)
                }
            }
            .labelsHidden()
            .frame(width: 130)
            .help("Preview & export resolution")

            Button {
                addZoomAtPlayhead(session: session)
            } label: {
                Label("Add Zoom", systemImage: "plus.magnifyingglass")
                    .font(.caption)
            }
            .buttonStyle(.bordered)
            .help("Add a zoom segment at the current playhead")
        }
    }

    // MARK: - Interactive Timeline (Scrubber + Trim + Zoom Blocks)

    @ViewBuilder
    private func interactiveTimeline(session: RecordingSession) -> some View {
        let total = max(session.duration, 0.1)

        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geo in
                let width = max(geo.size.width, 1)

                ZStack(alignment: .leading) {
                    // Base track
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.primary.opacity(0.08))

                    // Active (non-trimmed) region highlight
                    let trimStartX = (session.trimStart / total) * width
                    let trimEndX = (session.trimEnd / total) * width
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.accentColor.opacity(0.14))
                        .frame(width: max(trimEndX - trimStartX, 2))
                        .offset(x: trimStartX)

                    ForEach(session.zoomSegments) { segment in
                        let startX = (segment.startTime / total) * width
                        let segmentWidth = max(((segment.endTime - segment.startTime) / total) * width, 14)
                        let isSelected = segment.id == selectedZoomID

                        HStack(spacing: 0) {
                            if isSelected { zoomHandle(segment, mode: .start, duration: total, width: width) }
                            Text(String(format: "%.1f×", segment.zoomScale))
                                .font(.system(size: 9, weight: .bold))
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    selectedZoomID = segment.id
                                    seek(to: segment.startTime)
                                }
                                .gesture(zoomDrag(segment, mode: .move, duration: total, width: width))
                                .help("Drag to move the zoom")
                            if isSelected { zoomHandle(segment, mode: .end, duration: total, width: width) }
                        }
                        .foregroundStyle(.white)
                        .frame(width: segmentWidth, height: 22)
                        .background(isSelected ? Color.teal : Color(red: 0.20, green: 0.38, blue: 0.40),
                                    in: RoundedRectangle(cornerRadius: 5))
                        .offset(x: startX)
                    }

                    ForEach(session.detectedPauses ?? [], id: \.start) { pause in
                        Capsule().fill(.orange)
                            .frame(width: max(2, (pause.end - pause.start) / total * width), height: 3)
                            .offset(x: pause.start / total * width, y: 15)
                            .allowsHitTesting(false)
                    }

                    // Playhead
                    let playheadX = min(max((currentTime / total) * width, 0), width)
                    Rectangle()
                        .fill(Color.white)
                        .frame(width: 2, height: 34)
                        .shadow(color: .black.opacity(0.5), radius: 2)
                        .offset(x: playheadX - 1)
                        .allowsHitTesting(false)
                }
                .coordinateSpace(name: "zoomTimeline")
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let ratio = min(max(value.location.x / width, 0), 1)
                            seek(to: ratio * total)
                        }
                )
            }
            .frame(height: 36)

            HStack {
                Text("Drag zooms to move them · Drag the selected edges to resize")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(session.zoomSegments.count) zoom segments")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func zoomHandle(_ segment: ZoomSegment, mode: ZoomDragMode, duration: TimeInterval, width: CGFloat) -> some View {
        Capsule()
            .fill(.white.opacity(0.8))
            .frame(width: 2, height: 12)
            .frame(width: 7, height: 22)
            .contentShape(Rectangle())
            .gesture(zoomDrag(segment, mode: mode, duration: duration, width: width))
            .help(mode == .start ? "Resize start" : "Resize end")
    }

    private func zoomDrag(_ segment: ZoomSegment, mode: ZoomDragMode, duration: TimeInterval, width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .named("zoomTimeline"))
            .onChanged { value in
                guard let index = state.currentSession?.zoomSegments.firstIndex(where: { $0.id == segment.id }),
                      let limit = state.currentSession?.duration else { return }
                if zoomDragOrigin == nil {
                    zoomDragOrigin = segment
                    selectedZoomID = segment.id
                }
                guard var original = zoomDragOrigin else { return }
                let delta = value.translation.width / width * duration
                let length = original.endTime - original.startTime
                let minimum = min(0.3, length)
                switch mode {
                case .move:
                    original.startTime = min(max(original.startTime + delta, 0), max(0, limit - length))
                    original.endTime = original.startTime + length
                case .start:
                    original.startTime = min(max(original.startTime + delta, 0), original.endTime - minimum)
                case .end:
                    original.endTime = max(min(original.endTime + delta, limit), original.startTime + minimum)
                }
                state.currentSession?.zoomSegments[index] = original
            }
            .onEnded { _ in
                zoomDragOrigin = nil
                state.currentSession?.zoomSegments.sort { $0.startTime < $1.startTime }
            }
    }

    private func splitZoom(_ segment: ZoomSegment) {
        guard let index = state.currentSession?.zoomSegments.firstIndex(where: { $0.id == segment.id }),
              currentTime - segment.startTime >= 0.3, segment.endTime - currentTime >= 0.3 else { return }

        var right = ZoomSegment(startTime: currentTime, endTime: segment.endTime,
                                focusX: segment.focusX, focusY: segment.focusY, zoomScale: segment.zoomScale)
        right.followsCursor = segment.followsCursor
        state.currentSession?.zoomSegments[index].endTime = currentTime
        state.currentSession?.zoomSegments.append(right)
        state.currentSession?.zoomSegments.sort { $0.startTime < $1.startTime }
        selectedZoomID = right.id
    }

    // MARK: - Inspector Sections

    @ViewBuilder
    private func zoomInspector(session: RecordingSession, index: Int) -> some View {
        let seg = session.zoomSegments[index]
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Selected Zoom", systemImage: "plus.magnifyingglass")
                    .font(.headline)
                Spacer()
                Button {
                    splitZoom(seg)
                } label: {
                    Image(systemName: "scissors")
                }
                .buttonStyle(.plain)
                .help("Split at the playhead")
                .disabled(currentTime - seg.startTime < 0.3 || seg.endTime - currentTime < 0.3)

                Button(role: .destructive) {
                    state.currentSession?.zoomSegments.remove(at: index)
                    selectedZoomID = nil
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.red)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(String(format: "Scale: %.2f×", seg.zoomScale))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Slider(
                    value: Binding(
                        get: { state.currentSession?.zoomSegments[index].zoomScale ?? 1.65 },
                        set: { state.currentSession?.zoomSegments[index].zoomScale = $0 }
                    ),
                    in: 1.15...2.8,
                    step: 0.05
                )
            }

            Toggle("Follow Cursor", isOn: Binding(
                get: { seg.followsCursor != false },
                set: { state.currentSession?.zoomSegments[index].followsCursor = $0 }
            ))
            VStack(alignment: .leading, spacing: 2) {
                Text(String(format: "Focus X: %.0f%% · Y: %.0f%%", seg.focusX * 100, seg.focusY * 100))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack {
                    Slider(
                        value: Binding(
                            get: { state.currentSession?.zoomSegments[index].focusX ?? 0.5 },
                            set: { state.currentSession?.zoomSegments[index].focusX = $0 }
                        ),
                        in: 0...1
                    )
                    Slider(
                        value: Binding(
                            get: { state.currentSession?.zoomSegments[index].focusY ?? 0.5 },
                            set: { state.currentSession?.zoomSegments[index].focusY = $0 }
                        ),
                        in: 0...1
                    )
                }
            }
            .disabled(seg.followsCursor != false)

            VStack(alignment: .leading, spacing: 2) {
                Text(String(format: "Range: %.1fs – %.1fs", seg.startTime, seg.endTime))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack {
                    Slider(
                        value: Binding(
                            get: { state.currentSession?.zoomSegments[index].startTime ?? 0 },
                            set: { newVal in
                                let end = state.currentSession?.zoomSegments[index].endTime ?? session.duration
                                state.currentSession?.zoomSegments[index].startTime = min(newVal, max(0, end - 0.3))
                            }
                        ),
                        in: 0...max(session.duration, 0.5)
                    )
                    Slider(
                        value: Binding(
                            get: { state.currentSession?.zoomSegments[index].endTime ?? session.duration },
                            set: { newVal in
                                let start = state.currentSession?.zoomSegments[index].startTime ?? 0
                                state.currentSession?.zoomSegments[index].endTime = max(newVal, min(session.duration, start + 0.3))
                            }
                        ),
                        in: 0...max(session.duration, 0.5)
                    )
                }
            }
        }
    }

    @ViewBuilder
    private func trimAndSpeedInspector(session: RecordingSession) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Trim & Speed")
                .font(.headline)

            VStack(alignment: .leading, spacing: 2) {
                Text(String(format: "Trim: %.1fs – %.1fs", session.trimStart, session.trimEnd))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Slider(
                    value: Binding(
                        get: { state.currentSession?.trimStart ?? 0 },
                        set: { newVal in
                            let end = state.currentSession?.trimEnd ?? session.duration
                            state.currentSession?.trimStart = min(newVal, max(0, end - 0.3))
                        }
                    ),
                    in: 0...max(session.duration, 0.5)
                )
                Slider(
                    value: Binding(
                        get: { state.currentSession?.trimEnd ?? session.duration },
                        set: { newVal in
                            let start = state.currentSession?.trimStart ?? 0
                            state.currentSession?.trimEnd = max(newVal, min(session.duration, start + 0.3))
                        }
                    ),
                    in: 0...max(session.duration, 0.5)
                )
            }

            Picker("Speed", selection: binding(\.playbackSpeed)) {
                Text("0.75×").tag(0.75)
                Text("1.0×").tag(1.0)
                Text("1.25×").tag(1.25)
                Text("1.5×").tag(1.5)
                Text("2.0×").tag(2.0)
            }
            .onChange(of: session.playbackSpeed) { _, newSpeed in
                if isPlaying {
                    player?.rate = Float(newSpeed)
                }
            }
        }
    }

    @ViewBuilder
    private func styleInspector(session: RecordingSession) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Studio Style")
                .font(.headline)

            if session.webcamFrames != nil {
                Toggle("Show Webcam", isOn: Binding(
                    get: { session.style.showWebcam != false },
                    set: { state.currentSession?.style.showWebcam = $0 }
                ))
                if session.style.showWebcam != false {
                    Toggle("Frame Face", isOn: Binding(
                        get: { session.style.frameFace != false },
                        set: { state.currentSession?.style.frameFace = $0 }
                    ))
                    Toggle("Remove Webcam Background", isOn: Binding(
                        get: { session.style.removeCameraBackground == true },
                        set: { state.currentSession?.style.removeCameraBackground = $0 }
                    ))
                }
            }

            BackgroundSwatches(selected: binding(\.style.background))

            Picker("Aspect Ratio", selection: binding(\.style.aspectRatio)) {
                ForEach(CanvasStyle.AspectRatioPreset.allCases) { preset in
                    Text(preset.rawValue).tag(preset)
                }
            }

            Picker("Cursor", selection: binding(\.style.cursorStyle)) {
                ForEach(CanvasStyle.CursorStyle.allCases) { style in
                    Text(style.rawValue).tag(style)
                }
            }

            if session.style.cursorStyle != .hidden {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Cursor Size: \(Int((session.style.cursorScale ?? 1) * 100))%")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Slider(value: Binding(
                        get: { state.currentSession?.style.cursorScale ?? 1 },
                        set: { state.currentSession?.style.cursorScale = $0 }
                    ), in: 0.5...3, step: 0.1)
                }
            }

            Toggle("Click Ripple", isOn: binding(\.style.clickRippleEnabled))
            if state.loadedEvents.contains(where: { $0.kind == .shortcut }) {
                Toggle("Show Shortcuts", isOn: Binding(
                    get: { state.currentSession?.style.showShortcuts ?? true },
                    set: { state.currentSession?.style.showShortcuts = $0 }
                ))
            }
            Toggle("Auto-Zoom on Clicks", isOn: binding(\.style.autoZoomEnabled))
            Toggle("Smooth Cursor", isOn: binding(\.style.cursorSmoothingEnabled))

            VStack(alignment: .leading, spacing: 2) {
                Text("Padding: \(Int(session.style.padding)) px")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Slider(value: binding(\.style.padding), in: 0...96, step: 4)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("Corner Radius: \(Int(session.style.cornerRadius)) px")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Slider(value: binding(\.style.cornerRadius), in: 0...32, step: 2)
            }
        }
    }

    @ViewBuilder
    private var exportSection: some View {
        VStack(spacing: 10) {
            if state.isExporting {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: state.exportProgress)
                    Text("Rendering Video… \(Int(state.exportProgress * 100))%")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Picker("Format", selection: $exportFormat) {
                    ForEach(VideoExportFormat.allCases) { format in
                        Text(format.rawValue).tag(format)
                    }
                }
                if exportFormat == .gif {
                    Text("15 fps · 960 px max · No audio")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Picker("Resolution", selection: binding(\.style.activeResolution)) {
                        ForEach(CanvasStyle.ResolutionPreset.allCases) { preset in
                            Text(preset.rawValue).tag(preset)
                        }
                    }
                    if let size = state.currentSession?.style.outputSize {
                        Text("\(Int(size.width)) × \(Int(size.height)) px · 60 fps")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Button {
                    Task { await state.exportCurrentSession(format: exportFormat) }
                } label: {
                    Label("Export Video", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }

            if let error = state.exportError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            if let exportedURL = state.exportedURL {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([exportedURL])
                } label: {
                    Label("Reveal in Finder", systemImage: "folder")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }

            Button("New Recording", role: .cancel) {
                teardownPlayer()
                state.resetSession()
            }
            .buttonStyle(.plain)
            .disabled(state.isExporting)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: - Helpers

    private func setupPlayer(for session: RecordingSession) {
        let avPlayer = AVPlayer(url: session.rawVideoURL)
        self.player = avPlayer
        let interval = CMTime(value: 1, timescale: 60)
        self.timeObserver = avPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { time in
            Task { @MainActor in
                let sec = CMTimeGetSeconds(time)
                self.currentTime = sec
                guard let active = state.currentSession, isPlaying, !skippingPause else { return }
                if active.cutSilence == true,
                   let pause = active.detectedPauses?.first(where: { $0.start <= sec && sec < $0.end }),
                   pause.end < active.trimEnd {
                    skippingPause = true
                    avPlayer.seek(to: CMTime(seconds: pause.end, preferredTimescale: 60_000),
                                  toleranceBefore: .zero, toleranceAfter: .zero) { _ in
                        Task { @MainActor in skippingPause = false }
                    }
                } else if sec >= active.trimEnd || (active.cutSilence == true &&
                    active.detectedPauses?.contains(where: { $0.start <= sec && sec < $0.end && $0.end >= active.trimEnd }) == true) {
                    avPlayer.pause()
                    isPlaying = false
                    seek(to: active.trimEnd)
                }
            }
        }
    }

    private func teardownPlayer() {
        player?.pause()
        if let obs = timeObserver {
            player?.removeTimeObserver(obs)
            timeObserver = nil
        }
        player = nil
        isPlaying = false
    }

    private func togglePlayback(session: RecordingSession) {
        guard let player else { return }
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            if currentTime < session.trimStart || currentTime >= session.trimEnd {
                seek(to: session.trimStart)
            }
            player.rate = Float(session.playbackSpeed)
            isPlaying = true
        }
    }

    private func seek(to seconds: TimeInterval) {
        currentTime = seconds
        player?.seek(
            to: CMTime(seconds: seconds, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        )
    }

    private func addZoomAtPlayhead(session: RecordingSession) {
        guard session.duration > 0 else { return }
        let start = min(max(0, currentTime), max(0, session.duration - 0.3))
        let end = min(session.duration, start + 1.6)
        var newSeg = ZoomSegment(startTime: start, endTime: end, focusX: 0.5, focusY: 0.5, zoomScale: 1.65)
        newSeg.followsCursor = true
        state.currentSession?.zoomSegments.append(newSeg)
        state.currentSession?.zoomSegments.sort { $0.startTime < $1.startTime }
        selectedZoomID = newSeg.id
    }

    private func formatTime(_ seconds: TimeInterval) -> String {
        let mins = Int(seconds) / 60
        let secs = Int(seconds) % 60
        let tenths = Int((seconds * 10).truncatingRemainder(dividingBy: 10))
        return String(format: "%02d:%02d.%01d", mins, secs, tenths)
    }

    private func binding<T>(_ keyPath: WritableKeyPath<RecordingSession, T>) -> Binding<T> {
        Binding(
            get: { state.currentSession![keyPath: keyPath] },
            set: { state.currentSession?[keyPath: keyPath] = $0 }
        )
    }
}
