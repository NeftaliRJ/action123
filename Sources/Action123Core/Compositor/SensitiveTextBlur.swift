import AVFoundation
import CoreImage
import Vision

public struct SensitiveTextFrame: Codable, Sendable {
    public let time: TimeInterval
    public let regions: [CGRect]
}

public enum SensitiveTextBlur {
    // Only persist geometry. OCR strings are used for classification inside this frame.
    private static let sensitive = try! NSRegularExpression(pattern: #"(?i)[A-Z0-9._%+\-]+\s*@\s*[A-Z0-9.-]+\s*\.\s*[A-Z]{2,}|\b(?:sk[-_](?:live[-_]|test[-_]|proj[-_])?|gh[pousr]_|github_pat_|xox[baprs]-|AKIA|AIza)[A-Z0-9_-]{8,}|\b(?:password|passwd|contraseña|api[ _-]?key|access[ _-]?token|client[ _-]?secret|clave de acceso)\b"#)
    private static let label = try! NSRegularExpression(pattern: #"(?i)^\s*(?:password|passwd|contraseña|api[ _-]?key|access[ _-]?token|client[ _-]?secret|clave de acceso)\s*[:=]?\s*$"#)

    public static func detect(_ buffer: CVPixelBuffer) throws -> [CGRect] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["en-US", "es-ES"]
        try VNImageRequestHandler(cvPixelBuffer: buffer).perform([request])
        let lines = request.results ?? []
        var regions: [CGRect] = []
        for line in lines {
            guard let text = line.topCandidates(1).first?.string else { continue }
            let range = NSRange(text.startIndex..., in: text)
            guard sensitive.firstMatch(in: text, range: range) != nil else { continue }
            let box = line.boundingBox
            regions.append(box)
            if label.firstMatch(in: text, range: range) != nil {
                // Cover values recognized as a separate observation beside or below their label.
                for candidate in lines where candidate.boundingBox != box {
                    let other = candidate.boundingBox
                    let beside = abs(other.midY - box.midY) < box.height &&
                        other.minX >= box.midX && other.minX - box.maxX < 0.2
                    let below = other.midY < box.midY && box.minY - other.maxY < 2.5 * box.height &&
                        abs(other.minX - box.minX) < max(box.width, 0.08)
                    if beside || below { regions.append(other) }
                }
            }
        }
        return regions.map { $0.insetBy(dx: -0.004, dy: -0.004).intersection(CGRect(x: 0, y: 0, width: 1, height: 1)) }
            .sorted { ($0.minY, $0.minX) < ($1.minY, $1.minX) }
    }

    // The reader supplies packed BGRA. Compare visible bytes only, excluding row padding.
    private static func samePixels(_ a: CVPixelBuffer, _ b: CVPixelBuffer) -> Bool {
        let width = CVPixelBufferGetWidth(a)
        let height = CVPixelBufferGetHeight(a)
        guard width == CVPixelBufferGetWidth(b), height == CVPixelBufferGetHeight(b),
              CVPixelBufferLockBaseAddress(a, .readOnly) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(a, .readOnly) }
        guard CVPixelBufferLockBaseAddress(b, .readOnly) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
        guard let first = CVPixelBufferGetBaseAddress(a), let second = CVPixelBufferGetBaseAddress(b) else { return false }
        let strideA = CVPixelBufferGetBytesPerRow(a)
        let strideB = CVPixelBufferGetBytesPerRow(b)
        for row in 0..<height {
            if memcmp(first.advanced(by: row * strideA), second.advanced(by: row * strideB), width * 4) != 0 {
                return false
            }
        }
        return true
    }

    public static func scan(_ session: RecordingSession, progress: @Sendable (Double) async -> Void) async throws -> [SensitiveTextFrame] {
        let asset = AVURLAsset(url: session.rawVideoURL)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw ExportError.noVideoTrack }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
        defer { if reader.status == .reading { reader.cancelReading() } }
        var changes: [SensitiveTextFrame] = []
        var percent = -1
        var previousBuffer: CVPixelBuffer?
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let buffer = sample.imageBuffer else { throw CocoaError(.fileReadCorruptFile) }
            let time = sample.presentationTimeStamp.seconds
            if previousBuffer.map({ samePixels($0, buffer) }) != true {
                let regions = try autoreleasepool { try detect(buffer) }
                if regions != (changes.last?.regions ?? []) {
                    changes.append(SensitiveTextFrame(time: time, regions: regions))
                }
                previousBuffer = buffer
            }
            let next = Int(min(99, max(0, time / max(session.duration, 0.01) * 100)))
            if next != percent {
                percent = next
                await progress(Double(next) / 100)
            }
        }
        guard reader.status == .completed, previousBuffer != nil else { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
        return changes
    }

    public static func apply(to image: CIImage, at time: TimeInterval, changes: [SensitiveTextFrame]) -> CIImage {
        var low = 0
        var high = changes.count
        while low < high {
            let mid = low + (high - low) / 2
            if changes[mid].time <= time { low = mid + 1 } else { high = mid }
        }
        guard low > 0 else { return image }
        let extent = image.extent
        var result = image
        for region in changes[low - 1].regions {
            let box = CGRect(x: extent.minX + region.minX * extent.width,
                             y: extent.minY + region.minY * extent.height,
                             width: region.width * extent.width, height: region.height * extent.height)
                .integral.intersection(extent)
            guard !box.isEmpty else { continue }
            let blurred = image.cropped(to: box).clampedToExtent()
                .applyingGaussianBlur(sigma: max(8, box.height * 0.7)).cropped(to: box)
            result = blurred.composited(over: result)
        }
        return result
    }
}
