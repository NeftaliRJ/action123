import Foundation
import SwiftUI
import ScreenCaptureKit
import AppKit

@MainActor
public final class Action123State: ObservableObject {
    @Published public var displays: [SCDisplay] = []
    @Published public var windows: [SCWindow] = []
    @Published public var selectedWindowID: CGWindowID?
    @Published public var selectedDisplayID: CGDirectDisplayID? {
        didSet {
            if oldValue != selectedDisplayID { selectedRegion = nil }
        }
    }
    @Published public private(set) var isChangingRecording = false
    @Published public var selectedRegion: CGRect?
    @Published public var capturesSystemAudio = false
    @Published public var capturesWebcam = false
    @Published public var capturesMicrophone = false
    @Published public var capturesShortcuts = false
    @Published public var isRecording = false
    @Published public var elapsedSeconds: TimeInterval = 0
    @Published public var currentSession: RecordingSession?
    @Published var projectError: String?
    @Published private(set) var editorGeneration = UUID()
    @Published private var projectURL: URL?
    var projectTitle: String { projectURL?.deletingPathExtension().lastPathComponent ?? "Untitled Recording" }
    @Published public var loadedEvents: [CursorEvent] = []
    @Published public var isExporting = false
    @Published public var exportProgress: Double = 0
    @Published private(set) var exportError: String?
    @Published public var exportedURL: URL?
    @Published public var errorMessage: String?
    @Published public var hasScreenPermission: Bool = CGPreflightScreenCaptureAccess()

    @Published private(set) var stopShortcutActive = false
    private let stopShortcut = RecordingStopShortcut()
    private let sourcePicker = CaptureSourcePicker()
    private let recorder = ScreenRecorder()
    private let exporter = VideoExporter()
    private let regionOverlay = RegionSelectorOverlay()
    private var timer: Timer?

    public init() {}

    private var refreshingDisplays = false

    public func refreshDisplays(userInitiated: Bool = true) async {
        guard !refreshingDisplays, !isRecording else { return }
        refreshingDisplays = true
        defer { refreshingDisplays = false }
        let preflight = CGPreflightScreenCaptureAccess()
        if !userInitiated {
            if !preflight {
                return
            }
            if hasScreenPermission && !displays.isEmpty { return }
        }
        hasScreenPermission = preflight
        do {
            let content = try await recorder.fetchShareableContent()
            self.displays = content.displays
            self.windows = content.windows.filter {
                $0.windowLayer == 0 && !($0.title ?? "").isEmpty &&
                $0.owningApplication?.processID != ProcessInfo.processInfo.processIdentifier
            }
            if !content.displays.contains(where: { $0.displayID == selectedDisplayID }) {
                selectedDisplayID = content.displays.first?.displayID
            }
            hasScreenPermission = true
            errorMessage = nil
            NSLog("Action123: refreshDisplays OK, displays=%d, preflight=%d", content.displays.count, preflight ? 1 : 0)
        } catch {
            let nsErr = error as NSError
            hasScreenPermission = CGPreflightScreenCaptureAccess()
            NSLog("Action123: refreshDisplays ERROR [%@ %ld] %@ (preflight=%d)", nsErr.domain, nsErr.code, nsErr.localizedDescription, hasScreenPermission ? 1 : 0)
            errorMessage = "[\(nsErr.domain) \(nsErr.code)] \(nsErr.localizedDescription) (preflight: \(hasScreenPermission))"
        }
    }

    public func openScreenRecordingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    public func toggleRecording() async {
        if isRecording {
            await stopRecording()
        } else {
            await startRecording()
        }
    }

    public func selectZone() async {
        guard let display = displays.first(where: { $0.displayID == selectedDisplayID }) ?? displays.first else {
            await refreshDisplays()
            return
        }
        if let region = await regionOverlay.selectRegion(for: display) {
            selectedWindowID = nil
            selectedRegion = region
        }
    }

    public func clearZone() {
        selectedWindowID = nil
        selectedRegion = nil
    }

    public func startRecording() async {
        guard !isRecording, !isChangingRecording else { return }
        isChangingRecording = true
        defer { isChangingRecording = false }

        do {
            errorMessage = nil
            var chosenFilter: SCContentFilter?
            if displays.isEmpty {
                guard let selection = try await sourcePicker.select() else {
                    sourcePicker.finish()
                    return
                }
                chosenFilter = selection
            }
            let window: SCWindow?
            if chosenFilter == nil, let selectedWindowID {
                let content = try await recorder.fetchShareableContent()
                guard let selected = content.windows.first(where: { $0.windowID == selectedWindowID }) else {
                    errorMessage = "The selected window is no longer available. Select another source."
                    return
                }
                window = selected
            } else {
                window = nil
            }
            let display = displays.first(where: { $0.displayID == selectedDisplayID }) ?? displays.first
            try await recorder.startRecording(
                display: display,
                window: window,
                chosenFilter: chosenFilter,
                regionInDisplayPoints: chosenFilter == nil ? selectedRegion : nil,
                showSystemCursor: false,
                systemAudio: capturesSystemAudio,
                microphone: capturesMicrophone,
                captureWebcam: capturesWebcam,
                keyboardShortcuts: capturesShortcuts
            )
            exportedURL = nil
            isRecording = true
            stopShortcutActive = stopShortcut.register { [weak self] in
                Task { await self?.stopRecording() }
            }
            elapsedSeconds = 0
            timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.elapsedSeconds += 0.1
                }
            }
        } catch {
            sourcePicker.finish()
            errorMessage = error.localizedDescription
        }
    }

    public func stopRecording() async {
        guard isRecording, !isChangingRecording else { return }
        isChangingRecording = true
        defer { isChangingRecording = false; sourcePicker.finish() }
        stopShortcut.unregister()
        stopShortcutActive = false
        timer?.invalidate()
        timer = nil

        do {
            let session = try await recorder.stopRecording()
            let data = try Data(contentsOf: session.eventsURL)
            let events = try JSONDecoder().decode([CursorEvent].self, from: data)
            self.loadedEvents = events
            self.currentSession = session
            self.projectError = recorder.webcamWarning
            self.projectURL = nil
            self.exportError = nil
            self.editorGeneration = UUID()
            self.isRecording = false
        } catch {
            isRecording = false
            errorMessage = error.localizedDescription
        }
    }

    public func exportCurrentSession(format: VideoExportFormat = .h264, doubleResolution: Bool = false) async {
        guard !isExporting, let session = currentSession else { return }

        let panel = NSSavePanel()
        panel.allowedContentTypes = [format.contentType]
        panel.nameFieldStringValue = "Action123-\(Int(Date().timeIntervalSince1970)).\(format.fileExtension)"

        guard panel.runModal() == .OK, let destination = panel.url else { return }

        isExporting = true
        exportProgress = 0
        exportError = nil

        do {
            let events = loadedEvents
            let base = session.style.aspectRatio.exportSize
            let size = doubleResolution ? CGSize(width: base.width * 2, height: base.height * 2) : base
            try await exporter.export(
                session: session,
                events: events,
                destinationURL: destination,
                outputSize: size,
                format: format
            ) { progress in
                Task { @MainActor [weak self] in
                    self?.exportProgress = progress
                }
            }
            exportedURL = destination
            isExporting = false
        } catch {
            isExporting = false
            exportError = error.localizedDescription
        }
    }

    func saveProject() {
        guard let session = currentSession else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [RecordingProject.contentType]
        panel.nameFieldStringValue = projectURL?.lastPathComponent ?? "Recording.action123"
        if let projectURL { panel.directoryURL = projectURL.deletingLastPathComponent() }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let destination = url.pathExtension == "action123" ? url : url.appendingPathExtension("action123")
        if destination != url, FileManager.default.fileExists(atPath: destination.path) {
            projectError = "A project with that name already exists. Choose its full .action123 filename to replace it."
            return
        }
        do {
            try RecordingProject.save(session, to: destination)
            projectURL = destination
        } catch {
            projectError = error.localizedDescription
        }
    }

    func openProject() {
        guard !isRecording, !isChangingRecording, !isExporting else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [RecordingProject.contentType]
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        openProject(at: url)
    }

    func openProject(at url: URL) {
        guard url.isFileURL, url.pathExtension.lowercased() == "action123",
              !isRecording, !isChangingRecording, !isExporting else { return }
        do {
            let (session, events) = try RecordingProject.open(url)
            loadedEvents = events
            currentSession = session
            projectURL = url
            exportedURL = nil
            exportProgress = 0
            exportError = nil
            editorGeneration = UUID()
        } catch {
            projectError = error.localizedDescription
        }
    }

    public func resetSession() {
        currentSession = nil
        projectURL = nil
        loadedEvents = []
        exportedURL = nil
        exportProgress = 0
        exportError = nil
    }
}
