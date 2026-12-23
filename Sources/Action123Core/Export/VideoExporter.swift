import Foundation
import AVFoundation
import CoreImage
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

public enum ExportError: LocalizedError {
    case noVideoTrack
    case writerFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noVideoTrack: return "The recorded file has no video track."
        case .writerFailed(let msg): return "Export failed: \(msg)"
        }
    }
}

public enum VideoExportFormat: String, CaseIterable, Identifiable {
    case h264 = "H.264 MP4"
    case hevc = "HEVC MP4"
    case proRes = "ProRes 422 MOV"
    case gif = "Animated GIF"

    public var id: Self { self }
    public var contentType: UTType {
        switch self {
        case .h264, .hevc: return .mpeg4Movie
        case .proRes: return .quickTimeMovie
        case .gif: return .gif
        }
    }
    public var fileExtension: String { contentType.preferredFilenameExtension ?? "mp4" }
    var fileType: AVFileType { self == .proRes ? .mov : .mp4 }

    var codec: AVVideoCodecType? {
        switch self {
        case .h264: return .h264
        case .hevc: return .hevc
        case .proRes: return .proRes422
        case .gif: return nil
        }
    }
}

/// Composites raw screen capture with gradient background, rounded corners, auto-zoom, and smoothed cursor.
public final class VideoExporter: @unchecked Sendable {
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    public init() {}

    private func detailedError(_ error: Error?, fallback: String) -> String {
        guard let error else { return fallback }
        let ns = error as NSError
        var parts = ["\(ns.localizedDescription) [\(ns.domain) code \(ns.code)]"]
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError {
            parts.append("underlying: \(underlying.localizedDescription) [\(underlying.domain) code \(underlying.code)]")
        }
        if let reason = ns.localizedFailureReason, !reason.isEmpty {
            parts.append("reason: \(reason)")
        }
        return parts.joined(separator: " — ")
    }

    public func export(
        session: RecordingSession,
        events: [CursorEvent],
        destinationURL: URL,
        outputSize: CGSize = CGSize(width: 1920, height: 1080),
        format: VideoExportFormat = .h264,
        progressHandler: @Sendable @escaping (Double) -> Void
    ) async throws {
        let temporaryURL = destinationURL.deletingLastPathComponent()
            .appendingPathComponent(".action123-\(UUID().uuidString).\(format.fileExtension)")
        let files = FileManager.default
        defer { try? files.removeItem(at: temporaryURL) }

        let asset = AVURLAsset(url: session.rawVideoURL)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard let videoTrack = tracks.first else { throw ExportError.noVideoTrack }

        guard let codec = format.codec else {
            try await writeGIF(asset: asset, session: session, events: events, url: temporaryURL,
                               outputSize: outputSize, progressHandler: progressHandler)
            try commit(temporaryURL, to: destinationURL)
            progressHandler(1)
            return
        }

        let reader = try AVAssetReader(asset: asset)
        let readerOutput = AVAssetReaderTrackOutput(
            track: videoTrack,
            outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ]
        )
        // For oversized intermediates (e.g. 5760x3600 HEVC), copying sample data prevents
        // VideoToolbox hardware decoder surface-pool exhaustion ("Cannot Decode").
        readerOutput.alwaysCopiesSampleData = session.captureSize.width > 4096 || session.captureSize.height > 2500
        guard reader.canAdd(readerOutput) else {
            throw ExportError.writerFailed("Cannot read the source video track.")
        }
        reader.add(readerOutput)

        let writer = try AVAssetWriter(outputURL: temporaryURL, fileType: format.fileType)
        var settings: [String: Any] = [
            AVVideoCodecKey: codec,
            AVVideoWidthKey: Int(outputSize.width),
            AVVideoHeightKey: Int(outputSize.height)
        ]
        if format != .proRes {
            let pixelRatio = outputSize.width * outputSize.height / (1920 * 1080)
            settings[AVVideoCompressionPropertiesKey] = [
                AVVideoAverageBitRateKey: min(Int(26_000_000 * pixelRatio), 80_000_000),
                AVVideoExpectedSourceFrameRateKey: 60,
                AVVideoMaxKeyFrameIntervalKey: 60
            ]
        }
        let writerInput = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        writerInput.expectsMediaDataInRealTime = false

        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: writerInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: Int(outputSize.width),
                kCVPixelBufferHeightKey as String: Int(outputSize.height)
            ]
        )

        guard writer.canAdd(writerInput) else {
            throw ExportError.writerFailed("Cannot configure the MP4 video track.")
        }
        writer.add(writerInput)
        guard reader.startReading() else {
            throw ExportError.writerFailed(detailedError(reader.error, fallback: "Cannot start reading."))
        }
        guard writer.startWriting() else {
            throw ExportError.writerFailed(detailedError(writer.error, fallback: "Cannot start writing."))
        }
        defer {
            if reader.status == .reading { reader.cancelReading() }
            if writer.status == .writing { writer.cancelWriting() }
        }
        writer.startSession(atSourceTime: .zero)

        let compositor = FrameCompositor()
        let trimStart = max(0, session.trimStart)
        let trimEnd = min(session.duration, session.trimEnd)
        let trimmedDuration = max(trimEnd - trimStart, 0.1)
        let playback = EditedPlayback(session)

        var next: CMSampleBuffer? = autoreleasepool { readerOutput.copyNextSampleBuffer() }
        if next == nil && reader.status == .failed {
            throw ExportError.writerFailed(detailedError(reader.error, fallback: "Cannot decode the source video."))
        }
        guard var current = next, trimEnd > trimStart else { throw ExportError.noVideoTrack }
        next = autoreleasepool { readerOutput.copyNextSampleBuffer() }
        if next == nil && reader.status == .failed {
            throw ExportError.writerFailed(detailedError(reader.error, fallback: "Cannot decode the source video."))
        }
        let duration = playback.duration
        guard duration > 0 else { throw ExportError.writerFailed("The selection contains only removed pauses.") }
        let frameCount = Int(ceil(duration * 60))
        for index in 0..<frameCount {
            let outPTS = CMTime(value: Int64(index), timescale: 60)
            let seconds = playback.sourceTime(at: outPTS.seconds)
            while let sample = next, sample.presentationTimeStamp.seconds <= seconds {
                current = sample
                next = autoreleasepool { readerOutput.copyNextSampleBuffer() }
                if next == nil && reader.status == .failed {
                    throw ExportError.writerFailed(detailedError(reader.error, fallback: "Cannot decode the source video at frame \(index)."))
                }
            }
            guard let pixelBuffer = current.imageBuffer else { throw ExportError.noVideoTrack }

            try Task.checkCancellation()
            while !writerInput.isReadyForMoreMediaData {
                guard writer.status == .writing else {
                    throw ExportError.writerFailed(detailedError(writer.error, fallback: "Writer stopped unexpectedly at frame \(index)."))
                }
                try await Task.sleep(nanoseconds: 2_000_000)
            }

            let sourceTime = current.presentationTimeStamp.seconds
            try autoreleasepool {
                let composited = compositor.frame(
                    rawBuffer: pixelBuffer,
                    at: seconds,
                    sourceTime: sourceTime,
                    session: session,
                    events: events,
                    outputSize: outputSize
                )

                var outBuffer: CVPixelBuffer?
                guard let pool = adaptor.pixelBufferPool,
                      CVPixelBufferPoolCreatePixelBuffer(nil, pool, &outBuffer) == kCVReturnSuccess,
                      let outBuffer else {
                    throw ExportError.writerFailed("Cannot allocate an output frame at frame \(index).")
                }
                ciContext.render(
                    composited,
                    to: outBuffer,
                    bounds: CGRect(origin: .zero, size: outputSize),
                    colorSpace: CGColorSpace(name: CGColorSpace.sRGB)
                )
                guard adaptor.append(outBuffer, withPresentationTime: outPTS) else {
                    throw ExportError.writerFailed(detailedError(writer.error, fallback: "Cannot append output frame \(index)."))
                }
            }

            progressHandler(min((seconds - trimStart) / trimmedDuration, 0.99))
        }

        if reader.status == .failed {
            throw ExportError.writerFailed(detailedError(reader.error, fallback: "Cannot decode the source video."))
        }
        writer.endSession(atSourceTime: CMTime(seconds: duration, preferredTimescale: 60_000))
        writerInput.markAsFinished()
        await writer.finishWriting()
        if writer.status != .completed {
            throw ExportError.writerFailed(detailedError(writer.error, fallback: "Unknown writer error"))
        }
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        let finalURL = destinationURL.deletingLastPathComponent()
            .appendingPathComponent(".action123-mux-\(UUID().uuidString).\(format.fileExtension)")
        defer { try? files.removeItem(at: finalURL) }
        let completedURL: URL
        if !audioTracks.isEmpty, try await ExportAudio.mux(
            tracks: audioTracks,
            videoURL: temporaryURL,
            destination: finalURL,
            fileType: format.fileType,
            playback: playback
        ) {
            completedURL = finalURL
        } else {
            completedURL = temporaryURL
        }

        try commit(completedURL, to: destinationURL)
        progressHandler(1.0)
    }

    private func commit(_ source: URL, to destination: URL) throws {
        let files = FileManager.default
        if files.fileExists(atPath: destination.path) {
            _ = try files.replaceItemAt(destination, withItemAt: source)
        } else {
            try files.moveItem(at: source, to: destination)
        }
    }

    private func writeGIF(
        asset: AVURLAsset,
        session: RecordingSession,
        events: [CursorEvent],
        url: URL,
        outputSize: CGSize,
        progressHandler: @Sendable (Double) -> Void
    ) async throws {
        let playback = EditedPlayback(session)
        let duration = playback.duration
        guard duration > 0 else { throw ExportError.writerFailed("The selected range contains no video.") }

        let count = max(1, Int((duration * 15).rounded()))
        let interval = duration / Double(count)
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, count, nil) else {
            throw ExportError.writerFailed("Cannot create a GIF.")
        }
        CGImageDestinationSetProperties(destination, [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]
        ] as CFDictionary)

        let factor = min(1, 960 / max(outputSize.width, outputSize.height))
        let size = CGSize(width: (outputSize.width * factor).rounded(),
                          height: (outputSize.height * factor).rounded())
        let bounds = CGRect(origin: .zero, size: size)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.maximumSize = size
        generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 30)
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 30)
        let compositor = FrameCompositor()
        for index in 0..<count {
            try Task.checkCancellation()
            let elapsed = Double(index) * interval
            let time = CMTime(seconds: playback.sourceTime(at: elapsed), preferredTimescale: 600)
            let frame = try await generator.image(at: time)
            let image = compositor.frame(source: CIImage(cgImage: frame.image), at: time.seconds, sourceTime: frame.actualTime.seconds,
                                         session: session, events: events, outputSize: size)
            guard let rendered = ciContext.createCGImage(image, from: bounds) else {
                throw ExportError.writerFailed("Cannot render a GIF frame.")
            }
            // GIF stores centiseconds. Round boundaries so per-frame rounding cannot accumulate.
            let endTick = ((elapsed + interval) * 100).rounded()
            let delay = max(0.02, (endTick - (elapsed * 100).rounded()) / 100)
            CGImageDestinationAddImage(destination, rendered, [
                kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFUnclampedDelayTime: delay]
            ] as CFDictionary)
            progressHandler(Double(index) / Double(count))
        }
        guard CGImageDestinationFinalize(destination) else {
            throw ExportError.writerFailed("Cannot finish the GIF.")
        }
    }
}
