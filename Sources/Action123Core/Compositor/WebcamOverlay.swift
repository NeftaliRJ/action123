import CoreImage
import Vision

final class WebcamOverlay {
    private var url: URL?
    private var file: FileHandle?
    private var lastOffset: UInt64?
    private var lastFraming = false
    private var lastMatting = false
    private var cached: CIImage?
    private let segmentation = VNGeneratePersonSegmentationRequest()

    func image(session: RecordingSession, time: TimeInterval) -> CIImage? {
        guard session.style.showWebcam != false, let frames = session.webcamFrames else { return nil }
        var low = 0
        var high = frames.count
        while low < high {
            let mid = low + (high - low) / 2
            if frames[mid].time <= time { low = mid + 1 } else { high = mid }
        }
        guard low > 0 else { return nil }
        let frame = frames[low - 1]
        guard time - frame.time < 0.75 else { return nil }
        if session.webcamURL != url {
            file = try? FileHandle(forReadingFrom: session.webcamURL)
            url = session.webcamURL
            lastOffset = nil
        }
        let framing = session.style.frameFace != false
        let matting = session.style.removeCameraBackground == true
        if lastOffset == frame.offset, framing == lastFraming, matting == lastMatting { return cached }
        guard let file, frame.length > 0, frame.length <= 16_000_000 else { return nil }
        do {
            try file.seek(toOffset: frame.offset)
            guard let bytes = try file.read(upToCount: frame.length),
                  let source = CIImage(data: bytes) else { return nil }
            cached = render(source, frameFace: framing, matte: matting)
            lastOffset = frame.offset
            lastFraming = framing
            lastMatting = matting
            return cached
        } catch { return nil }
    }

    private func render(_ source: CIImage, frameFace: Bool, matte: Bool) -> CIImage? {
        let bounds = source.extent
        let faces = VNDetectFaceRectanglesRequest()
        var requests = [VNRequest]()
        if frameFace { requests.append(faces) }
        if matte {
            segmentation.qualityLevel = .balanced
            segmentation.outputPixelFormat = kCVPixelFormatType_OneComponent8
            requests.append(segmentation)
        }
        if !requests.isEmpty {
            do { try VNImageRequestHandler(ciImage: source).perform(requests) }
            catch { if matte { return nil } }
        }

        var image = source
        if matte {
            guard let observation = segmentation.results?.first else { return nil }
            let mask = CIImage(cvPixelBuffer: observation.pixelBuffer)
            let scaled = mask.transformed(by: CGAffineTransform(scaleX: bounds.width / mask.extent.width,
                                                                 y: bounds.height / mask.extent.height))
            image = source.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputMaskImageKey: scaled, kCIInputBackgroundImageKey: CIImage.empty()
            ])
        }
        var side = min(bounds.width, bounds.height)
        var center = CGPoint(x: bounds.midX, y: bounds.midY)
        if frameFace, let face = faces.results?.max(by: { $0.boundingBox.width < $1.boundingBox.width }) {
            let box = VNImageRectForNormalizedRect(face.boundingBox, Int(bounds.width), Int(bounds.height))
            side = min(side, max(side * 0.55, box.height * 2.4))
            center = CGPoint(x: box.midX, y: box.midY - box.height * 0.2)
        }
        let x = min(max(center.x - side / 2, 0), bounds.width - side)
        let y = min(max(center.y - side / 2, 0), bounds.height - side)
        let rect = CGRect(x: x, y: y, width: side, height: side)
        let cropped = image.cropped(to: rect).transformed(by: CGAffineTransform(translationX: -x, y: -y))
        guard !matte else { return cropped }
        let mask = CIFilter(name: "CIRoundedRectangleGenerator", parameters: [
            "inputExtent": CIVector(cgRect: cropped.extent), "inputRadius": side * 0.14, "inputColor": CIColor.white
        ])!.outputImage!
        return cropped.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputMaskImageKey: mask, kCIInputBackgroundImageKey: CIImage.empty()
        ]).cropped(to: cropped.extent)
    }
}
