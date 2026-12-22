import AVFoundation
import CoreImage
import Foundation

enum WebcamError: LocalizedError {
    case permission, unavailable, noFrames
    var errorDescription: String? {
        switch self {
        case .permission: return "Allow Camera access in System Settings to record your webcam."
        case .unavailable: return "The webcam could not start. Check the camera connection or turn off Webcam."
        case .noFrames: return "The webcam did not deliver any frames."
        }
    }
}

/// Independently decodable JPEG frames allow random access when scrubbing.
final class WebcamCapture: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let camera = AVCaptureSession()
    private let queue = DispatchQueue(label: "action123.webcam")
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private var frames: [WebcamFrame] = []
    private var file: FileHandle?
    private var failure: Error?
    private var offset: UInt64 = 0

    func start(at url: URL) async throws {
        guard await AVCaptureDevice.requestAccess(for: .video) else { throw WebcamError.permission }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                do {
                    guard let device = AVCaptureDevice.default(for: .video) else { throw WebcamError.unavailable }
                    let input = try AVCaptureDeviceInput(device: device)
                    let output = AVCaptureVideoDataOutput()
                    output.alwaysDiscardsLateVideoFrames = true
                    output.setSampleBufferDelegate(self, queue: self.queue)
                    guard self.camera.canAddInput(input) else { throw WebcamError.unavailable }
                    self.camera.addInput(input)
                    if self.camera.canSetSessionPreset(.vga640x480) { self.camera.sessionPreset = .vga640x480 }
                    guard self.camera.canAddOutput(output) else { throw WebcamError.unavailable }
                    self.camera.addOutput(output)
                    guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
                    self.file = try FileHandle(forWritingTo: url)
                    self.camera.startRunning()
                    guard self.camera.isRunning else { throw WebcamError.unavailable }
                    continuation.resume()
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard failure == nil, let buffer = sample.imageBuffer, let file else { return }
        let clock = camera.synchronizationClock ?? CMClockGetHostTimeClock()
        let time = CMSyncConvertTime(sample.presentationTimeStamp, from: clock, to: CMClockGetHostTimeClock()).seconds
        guard time.isFinite, time - (frames.last?.time ?? -.infinity) >= 1.0 / 16 else { return }
        let image = CIImage(cvPixelBuffer: buffer)
        guard let bytes = context.jpegRepresentation(of: image, colorSpace: colorSpace, options: [:]) else { return }
        do {
            try file.write(contentsOf: bytes)
            frames.append(WebcamFrame(time: time, offset: offset, length: bytes.count))
            offset += UInt64(bytes.count)
        } catch { failure = error }
    }

    func stop() async throws -> [WebcamFrame] {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                self.camera.stopRunning()
                do {
                    try self.file?.close()
                    self.file = nil
                    if let failure = self.failure { throw failure }
                    guard !self.frames.isEmpty else { throw WebcamError.noFrames }
                    continuation.resume(returning: self.frames)
                } catch { continuation.resume(throwing: error) }
            }
        }
    }
}
