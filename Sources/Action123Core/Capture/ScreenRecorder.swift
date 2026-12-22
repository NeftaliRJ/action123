import Foundation
import ScreenCaptureKit
import AVFoundation
import AppKit

public enum RecorderError: LocalizedError {
    case noDisplayAvailable
    case alreadyRecording
    case notRecording
    case writerSetupFailed
    case microphoneDenied
    case inputMonitoringDenied

    public var errorDescription: String? {
        switch self {
        case .noDisplayAvailable: return "No shareable display was found."
        case .alreadyRecording: return "A recording is already in progress."
        case .notRecording: return "No active recording to stop."
        case .inputMonitoringDenied: return "Allow Input Monitoring in System Settings to record shortcuts."
        case .microphoneDenied: return "Allow microphone access in System Settings to record narration."
        case .writerSetupFailed: return "Failed to initialize AVAssetWriter."
        }
    }
}

/// Captures a macOS display or window at 60 FPS using ScreenCaptureKit and AVAssetWriter.
@MainActor
public final class ScreenRecorder: NSObject {
    private var stream: SCStream?
    private var streamOutput: StreamOutputHandler?
    private var assetWriter: AVAssetWriter?

    public private(set) var webcamWarning: String?
    private var webcam: WebcamCapture?
    private let cursorTracker = CursorTracker()
    private var outputURL: URL?
    private var eventsURL: URL?
    private var captureSize: CGSize = .zero
    private var cursorTrackingStart: TimeInterval = 0

    public private(set) var isRecording = false

    public func fetchShareableContent() async throws -> SCShareableContent {
        try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    }

    public func startRecording(
        display: SCDisplay?,
        window: SCWindow? = nil,
        chosenFilter: SCContentFilter? = nil,
        regionInDisplayPoints: CGRect? = nil,
        showSystemCursor: Bool = false,
        systemAudio: Bool = false,
        microphone: Bool = false,
        captureWebcam: Bool = false,
        keyboardShortcuts: Bool = false
    ) async throws {
        guard !isRecording else { throw RecorderError.alreadyRecording }

        let sessionID = UUID().uuidString
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("Action123", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let videoURL = tempDir.appendingPathComponent("raw-\(sessionID).mov")
        let eventsFileURL = tempDir.appendingPathComponent("events-\(sessionID).json")

        let filter: SCContentFilter
        if let chosenFilter {
            filter = chosenFilter
        } else if let window {
            filter = SCContentFilter(desktopIndependentWindow: window)
        } else if let display {
            filter = SCContentFilter(display: display, excludingWindows: [])
        } else {
            throw RecorderError.noDisplayAvailable
        }

        let matchingScreen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == display?.displayID
        })
        let scaleFactor = CGFloat(filter.pointPixelScale)

        let pointWidth = window?.frame.width ?? regionInDisplayPoints?.width ?? filter.contentRect.width
        let pointHeight = window?.frame.height ?? regionInDisplayPoints?.height ?? filter.contentRect.height
        // H.264 requires even dimensions
        let width = max(2, (Int(pointWidth * scaleFactor) / 2) * 2)
        let height = max(2, (Int(pointHeight * scaleFactor) / 2) * 2)
        self.captureSize = CGSize(width: width, height: height)

        let writer = try AVAssetWriter(outputURL: videoURL, fileType: .mov)
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: min(180_000_000, max(18_000_000, width * height * 12)),
                AVVideoExpectedSourceFrameRateKey: 60
            ]
        ]

        let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        input.expectsMediaDataInRealTime = true

        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height
            ]
        )

        guard writer.canAdd(input) else { throw RecorderError.writerSetupFailed }
        writer.add(input)

        func addAudioInput(channels: Int) throws -> AVAssetWriterInput {
            let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: channels,
                AVEncoderBitRateKey: channels == 1 ? 96_000 : 192_000
            ])
            audio.expectsMediaDataInRealTime = true
            guard writer.canAdd(audio) else { throw RecorderError.writerSetupFailed }
            writer.add(audio)
            return audio
        }

        let systemInput = systemAudio ? try addAudioInput(channels: 2) : nil
        let microphoneInput: AVAssetWriterInput?
        if #available(macOS 15.0, *), microphone {
            guard await AVCaptureDevice.requestAccess(for: .audio) else {
                throw RecorderError.microphoneDenied
            }
            microphoneInput = try addAudioInput(channels: 1)
        } else {
            microphoneInput = nil
        }

        let config = SCStreamConfiguration()
        config.captureResolution = .best
        config.ignoreShadowsSingleWindow = true
        config.width = width
        config.height = height
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.showsCursor = showSystemCursor
        config.queueDepth = 6
        config.capturesAudio = systemAudio
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48_000
        config.channelCount = 2
        if #available(macOS 15.0, *) {
            config.captureMicrophone = microphoneInput != nil
        }
        if window == nil, let region = regionInDisplayPoints {
            // SCStreamConfiguration.sourceRect uses top-left origin in display points.
            config.sourceRect = region
        }

        let handler = StreamOutputHandler(writer: writer, input: input, adaptor: adaptor, systemAudio: systemInput, microphone: microphoneInput)
        let scStream = SCStream(filter: filter, configuration: config, delegate: nil)
        try scStream.addStreamOutput(handler, type: .screen, sampleHandlerQueue: handler.queue)

        if systemInput != nil {
            try scStream.addStreamOutput(handler, type: .audio, sampleHandlerQueue: handler.queue)
        }
        if #available(macOS 15.0, *), microphoneInput != nil {
            try scStream.addStreamOutput(handler, type: .microphone, sampleHandlerQueue: handler.queue)
        }

        guard writer.startWriting() else {
            throw writer.error ?? RecorderError.writerSetupFailed
        }
        let bounds = filter.contentRect
        let pickerRect = CGRect(x: bounds.minX, y: (NSScreen.screens.first?.frame.maxY ?? 0) - bounds.maxY,
                                width: bounds.width, height: bounds.height)
        let screenRect = matchingScreen?.frame ?? pickerRect
        let trackingRect: CGRect
        if window == nil, let region = regionInDisplayPoints {
            // Convert top-left display-point region to AppKit bottom-left screen coordinates.
            trackingRect = CGRect(
                x: screenRect.minX + region.minX,
                y: screenRect.maxY - region.maxY,
                width: region.width,
                height: region.height
            )
        } else {
            trackingRect = screenRect
        }

        var trackedWindowID = window?.windowID
        if #available(macOS 15.2, *), chosenFilter?.style == .window {
            trackedWindowID = chosenFilter?.includedWindows.first?.windowID
        }
        cursorTrackingStart = cursorTracker.start(captureRect: trackingRect, windowID: trackedWindowID)
        if keyboardShortcuts, !cursorTracker.startShortcutMonitoring() {
            cursorTracker.stop()
            writer.cancelWriting()
            throw RecorderError.inputMonitoringDenied
        }
        webcamWarning = nil
        let camera = captureWebcam ? WebcamCapture() : nil
        let cameraURL = videoURL.deletingPathExtension().appendingPathExtension("webcam")
        do {
            try await camera?.start(at: cameraURL)
            try await scStream.startCapture()
            webcam = camera
        } catch {
            _ = try? await camera?.stop()
            try? FileManager.default.removeItem(at: cameraURL)
            cursorTracker.stop()
            writer.cancelWriting()
            throw error
        }

        self.stream = scStream
        self.streamOutput = handler
        self.assetWriter = writer
        self.outputURL = videoURL
        self.eventsURL = eventsFileURL
        self.isRecording = true
    }

    public func stopRecording() async throws -> RecordingSession {
        guard isRecording,
              let stream,
              let writer = assetWriter,
              let handler = streamOutput,
              let videoURL = outputURL,
              let eventsFileURL = eventsURL else {
            throw RecorderError.notRecording
        }

        isRecording = false
        let capturedEvents = cursorTracker.stop()
        let camera = webcam
        webcam = nil
        async let cameraFrames = camera?.stop()
        defer {
            self.stream = nil
            self.streamOutput = nil
            self.assetWriter = nil
            self.outputURL = nil
            self.eventsURL = nil
        }
        do {
            try await stream.stopCapture()
        } catch {
            writer.cancelWriting()
            throw error
        }
        guard let firstPTS = handler.finishInputs() else {
            writer.cancelWriting()
            throw RecorderError.writerSetupFailed
        }
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw writer.error ?? RecorderError.writerSetupFailed
        }

        let asset = AVURLAsset(url: videoURL)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw RecorderError.writerSetupFailed
        }
        let duration = try await track.load(.timeRange).duration.seconds
        let offset = firstPTS.seconds - cursorTrackingStart
        let events = capturedEvents.compactMap { event -> CursorEvent? in
            let time = event.timestamp - offset
            guard time >= 0, time <= duration else { return nil }
            return CursorEvent(timestamp: time, normalizedX: event.normalizedX,
                               normalizedY: event.normalizedY, kind: event.kind, shortcutLabel: event.shortcutLabel)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        let eventData = try encoder.encode(events)
        try eventData.write(to: eventsFileURL)

        let zoomSegments = AutoZoomPlanner.generateSegments(from: events, duration: duration)

        var session = RecordingSession(
            rawVideoURL: videoURL,
            eventsURL: eventsFileURL,
            duration: duration,
            captureSize: captureSize,
            zoomSegments: zoomSegments
        )
        do {
            session.webcamFrames = try await cameraFrames?.map {
                WebcamFrame(time: $0.time - firstPTS.seconds, offset: $0.offset, length: $0.length)
            }
        } catch {
            webcamWarning = "Screen recording saved. " + error.localizedDescription
            try? FileManager.default.removeItem(at: session.webcamURL)
        }
        return session
    }
}

private final class StreamOutputHandler: NSObject, SCStreamOutput, @unchecked Sendable {
    let queue = DispatchQueue(label: "com.action123.capture.video", qos: .userInteractive)
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let systemAudio: AVAssetWriterInput?
    private let microphone: AVAssetWriterInput?
    private var firstVideoPTS: CMTime?
    private var finished = false

    init(
        writer: AVAssetWriter,
        input: AVAssetWriterInput,
        adaptor: AVAssetWriterInputPixelBufferAdaptor,
        systemAudio: AVAssetWriterInput?,
        microphone: AVAssetWriterInput?
    ) {
        self.writer = writer
        self.input = input
        self.adaptor = adaptor
        self.systemAudio = systemAudio
        self.microphone = microphone
    }

    func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        guard !finished, sampleBuffer.isValid else { return }
        let pts = sampleBuffer.presentationTimeStamp
        if type == .screen {
            guard let imageBuffer = sampleBuffer.imageBuffer else { return }
            if firstVideoPTS == nil {
                writer.startSession(atSourceTime: pts)
                firstVideoPTS = pts
            }
            if input.isReadyForMoreMediaData {
                adaptor.append(imageBuffer, withPresentationTime: pts)
            }
            return
        }

        guard let firstVideoPTS, pts >= firstVideoPTS else { return }
        let audio: AVAssetWriterInput?
        if type == .audio {
            audio = systemAudio
        } else if #available(macOS 15.0, *), type == .microphone {
            audio = microphone
        } else {
            return
        }
        if let audio, audio.isReadyForMoreMediaData {
            audio.append(sampleBuffer)
        }
    }

    func finishInputs() -> CMTime? {
        queue.sync {
            finished = true
            guard let firstVideoPTS, writer.status == .writing else { return nil }
            input.markAsFinished()
            systemAudio?.markAsFinished()
            microphone?.markAsFinished()
            return firstVideoPTS
        }
    }
}
