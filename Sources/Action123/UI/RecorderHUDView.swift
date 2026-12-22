import Action123Core
import SwiftUI
import ScreenCaptureKit

public struct RecorderHUDView: View {
    @ObservedObject var state: Action123State

    public init(state: Action123State) {
        self.state = state
    }

    public var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "record.circle.fill")
                    .font(.system(size: 24))
                    .foregroundStyle(state.isRecording ? Color.red : StudioPalette.mint)
                    .symbolEffect(.pulse, isActive: state.isRecording)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Action123")
                        .font(.headline)
                    Text(state.isRecording ? formattedTime(state.elapsedSeconds) : "Screen recorder")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                Spacer()

                if !state.isRecording {
                    if !state.displays.isEmpty {
                        Picker("Display", selection: $state.selectedDisplayID) {
                            ForEach(state.displays, id: \.displayID) { display in
                                Text("Display \(display.displayID) (\(display.width)×\(display.height))")
                                    .tag(Optional(display.displayID))
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 205)
                    } else {
                        Text("Main Display")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(StudioPalette.surface, in: Capsule())
                    }
                }
            }

            // Always show source mode controls when not recording
            if !state.isRecording {
                HStack(spacing: 8) {
                    Button {
                        state.clearZone()
                    } label: {
                        Label("Full Display", systemImage: "display")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(state.selectedRegion == nil && state.selectedWindowID == nil ? .accentColor : .secondary)

                    Menu {
                        if state.windows.isEmpty {
                            Button("Refresh Windows") {
                                Task { await state.refreshDisplays(userInitiated: true) }
                            }
                        } else {
                            ForEach(state.windows, id: \.windowID) { window in
                                Button("\(window.owningApplication?.applicationName ?? "Window") — \(window.title ?? "")") {
                                    state.clearZone()
                                    state.selectedWindowID = window.windowID
                                }
                            }
                        }
                    } label: {
                        Label("Window", systemImage: "macwindow")
                    }
                    .tint(state.selectedWindowID == nil ? .secondary : .accentColor)

                    Button {
                        Task { await state.selectZone() }
                    } label: {
                        Label(
                            state.selectedRegion.map { "Zone \(Int($0.width))×\(Int($0.height))" } ?? "Select Zone",
                            systemImage: "crop"
                        )
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(state.selectedRegion != nil && state.selectedWindowID == nil ? .accentColor : .secondary)
                }
                .controlSize(.regular)
                .disabled(state.isChangingRecording)
                if let window = state.windows.first(where: { $0.windowID == state.selectedWindowID }) {
                    Label(window.title ?? "Selected Window", systemImage: "macwindow")
                        .font(.caption)
                        .lineLimit(1)
                }
            }

            if !state.isRecording {
                HStack {
                    Toggle("Webcam", isOn: $state.capturesWebcam)
                    Toggle("System Audio", isOn: $state.capturesSystemAudio)
                    if #available(macOS 15.0, *) {
                        Toggle("Microphone", isOn: $state.capturesMicrophone)
                    }
                    Toggle("Shortcuts", isOn: $state.capturesShortcuts)
                        .help("Record Command and Control shortcuts for an optional overlay.")
                }
                .toggleStyle(.button)
                .controlSize(.small)
                .padding(9)
                .frame(maxWidth: .infinity)
                .background(StudioPalette.surface, in: RoundedRectangle(cornerRadius: 10))
                .disabled(state.isChangingRecording)
            }

            HStack(spacing: 12) {
                Button {
                    Task { await state.toggleRecording() }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: state.isRecording ? "stop.fill" : "circle.fill")
                            .font(.system(size: 12))
                        Text(state.isRecording ? (state.stopShortcutActive ? "Stop Recording  ⌘⇧2" : "Stop Recording") : "Start Recording")
                            .fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                }
                .buttonStyle(.borderedProminent)
                .tint(state.isRecording ? .red : .accentColor)
                .disabled(state.isChangingRecording)
                .controlSize(.large)

                if !state.isRecording {
                    Button {
                        Task { await state.refreshDisplays() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .help("Refresh Displays")
                }
            }

            if let error = state.errorMessage {
                VStack(alignment: .leading, spacing: 8) {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                    HStack(spacing: 8) {
                        if !state.hasScreenPermission {
                            Button("Open Screen Recording Settings") {
                                state.openScreenRecordingSettings()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        Button("Retry") {
                            Task { await state.refreshDisplays() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(20)
        .frame(width: 450)
        .background(StudioPalette.panel)
        .preferredColorScheme(.dark)
        .tint(StudioPalette.mint)
        .task {
            await state.refreshDisplays(userInitiated: false)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await state.refreshDisplays(userInitiated: false) }
        }
    }

    private func formattedTime(_ seconds: TimeInterval) -> String {
        let mins = Int(seconds) / 60
        let secs = Int(seconds) % 60
        let tenths = Int((seconds * 10).truncatingRemainder(dividingBy: 10))
        return String(format: "%02d:%02d.%01d", mins, secs, tenths)
    }
}
