import AVFoundation
import CoreImage
import MetalKit
import SwiftUI

struct CompositedPreview: NSViewRepresentable {
    let item: AVPlayerItem
    let session: RecordingSession
    let events: [CursorEvent]

    func makeCoordinator() -> Renderer { Renderer() }

    func makeNSView(context: Context) -> MTKView {
        let device = MTLCreateSystemDefaultDevice()
        let view = MTKView(frame: .zero, device: device)
        view.framebufferOnly = false
        view.preferredFramesPerSecond = 60
        view.delegate = context.coordinator
        context.coordinator.configure(device: device)
        return view
    }

    func updateNSView(_ view: MTKView, context: Context) {
        context.coordinator.update(item: item, session: session, events: events)
    }

    static func dismantleNSView(_ view: MTKView, coordinator: Renderer) {
        view.isPaused = true
        view.delegate = nil
        coordinator.detach()
    }

    final class Renderer: NSObject, MTKViewDelegate {
        private weak var item: AVPlayerItem?
        private let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey as String: true
        ])
        private let compositor = FrameCompositor()
        private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        private var context: CIContext?
        private var queue: MTLCommandQueue?
        private var session: RecordingSession?
        private var events: [CursorEvent] = []
        private var buffer: CVPixelBuffer?
        private var sourceTime: TimeInterval = 0
        private var frameTime: TimeInterval = 0
        private var needsRedraw = true

        func configure(device: MTLDevice?) {
            guard let device else { return }
            queue = device.makeCommandQueue()
            context = CIContext(mtlDevice: device, options: [.cacheIntermediates: false])
        }

        func update(item: AVPlayerItem, session: RecordingSession, events: [CursorEvent]) {
            if self.item !== item {
                detach()
                item.add(output)
                self.item = item
            }
            self.session = session
            self.events = events
            needsRedraw = true
        }

        func detach() {
            item?.remove(output)
            item = nil
            buffer = nil
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
            needsRedraw = true
        }

        func draw(in view: MTKView) {
            let time = output.itemTime(forHostTime: CACurrentMediaTime())
            if time.isNumeric, output.hasNewPixelBuffer(forItemTime: time) {
                var presentationTime = CMTime.invalid
                if let freshBuffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: &presentationTime) {
                    buffer = freshBuffer
                    frameTime = presentationTime.isNumeric ? presentationTime.seconds : time.seconds
                    sourceTime = frameTime
                    needsRedraw = true
                }
            }

            if time.isNumeric, let item, item.timebase.map({ CMTimebaseGetRate($0) != 0 }) == true {
                frameTime = time.seconds
                needsRedraw = true
            }
            guard needsRedraw, let session, let buffer, let context,
                  let drawable = view.currentDrawable,
                  let command = queue?.makeCommandBuffer() else { return }
            let size = session.style.aspectRatio.exportSize
            let frame = compositor.frame(rawBuffer: buffer, at: frameTime, sourceTime: sourceTime, session: session, events: events, outputSize: size)
            let bounds = CGRect(x: 0, y: 0, width: drawable.texture.width, height: drawable.texture.height)
            let scaled = frame.transformed(by: CGAffineTransform(scaleX: bounds.width / size.width, y: bounds.height / size.height))
            context.render(scaled, to: drawable.texture, commandBuffer: command, bounds: bounds, colorSpace: colorSpace)
            command.present(drawable)
            command.commit()
            needsRedraw = false
        }
    }
}
