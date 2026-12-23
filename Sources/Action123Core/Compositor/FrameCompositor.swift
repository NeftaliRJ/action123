import CoreImage
import CoreGraphics
import CoreVideo

/// Renders in export pixels so the preview can scale the finished canvas as a unit.
public final class FrameCompositor {
    private static let pointerDensity: CGFloat = 3
    private let pointer = FrameCompositor.makeCursorImage()
    private let webcam = WebcamOverlay()
    private var shortcutLabel: String?
    private var shortcutBadge: CIImage?

    public init() {}

    public func frame(
        rawBuffer: CVPixelBuffer,
        at time: TimeInterval,
        sourceTime: TimeInterval? = nil,
        session: RecordingSession,
        events: [CursorEvent],
        outputSize: CGSize
    ) -> CIImage {
        frame(source: CIImage(cvPixelBuffer: rawBuffer), at: time, sourceTime: sourceTime, session: session, events: events, outputSize: outputSize)
    }

    public func frame(
        source image: CIImage,
        at time: TimeInterval,
        sourceTime: TimeInterval? = nil,
        session: RecordingSession,
        events: [CursorEvent],
        outputSize: CGSize
    ) -> CIImage {
        var source = image
        if session.style.blurSensitiveText != false, let changes = session.sensitiveTextFrames {
            source = SensitiveTextBlur.apply(to: source, at: sourceTime ?? time, changes: changes)
        }
        let srcExtent = source.extent
        let outputRect = CGRect(origin: .zero, size: outputSize)
        let background = backgroundImage(session.style.background, size: outputSize)
        var cropOrigin = CGPoint.zero

        // 1. Auto-Zoom crop & pan
        let cam = MotionEngine.cameraState(
            at: time,
            segments: session.zoomSegments,
            enabled: session.style.autoZoomEnabled,
            events: events
        )

        if cam.scale > 1.001 {
            let cropW = srcExtent.width / cam.scale
            let cropH = srcExtent.height / cam.scale
            // CoreImage y=0 is bottom; normalizedY=0 is top.
            let focusCIX = cam.focusX * srcExtent.width
            let focusCIY = (1.0 - cam.focusY) * srcExtent.height
            let minX = min(max(focusCIX - cropW * 0.5, 0), srcExtent.width - cropW)
            let minY = min(max(focusCIY - cropH * 0.5, 0), srcExtent.height - cropH)

            cropOrigin = CGPoint(x: minX, y: minY)
            let cropped = source.cropped(to: CGRect(x: minX, y: minY, width: cropW, height: cropH))
            let scaleBack = CGAffineTransform(
                translationX: -minX,
                y: -minY
            ).concatenating(CGAffineTransform(scaleX: cam.scale, y: cam.scale))
            source = cropped.transformed(by: scaleBack)
        }

        // Subtle directional motion blur during fast zoom/pan transitions
        if session.style.motionBlurEnabled != false {
            let delta = MotionEngine.cameraMotionDelta(at: time, segments: session.zoomSegments, enabled: session.style.autoZoomEnabled, events: events)
            let speed = hypot(delta.dx, delta.dy) + delta.dScale * 0.5
            if speed > 0.004 {
                let radius = min(speed * 110.0, 7.0)
                let angle = atan2(-delta.dy, delta.dx)
                source = source
                    .clampedToExtent()
                    .applyingFilter("CIMotionBlur", parameters: [
                        kCIInputRadiusKey: radius,
                        kCIInputAngleKey: angle
                    ])
                    .cropped(to: srcExtent)
            }
        }

        // Brief page transition soften/crossfade
        if let transitions = session.pageTransitions {
            for tr in transitions {
                let half = tr.duration * 0.5
                let dist = abs(time - tr.time)
                if dist < half && half > 0.001 {
                    let intensity = 1.0 - (dist / half)
                    let blurRadius = intensity * 14.0
                    source = source
                        .clampedToExtent()
                        .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: blurRadius])
                        .cropped(to: srcExtent)
                    break
                }
            }
        }

        // 2. Fit source into padded canvas
        let designSize = session.style.aspectRatio.exportSize
        let designScale = min(outputSize.width / designSize.width, outputSize.height / designSize.height)
        let padding = max(0, min(session.style.padding * designScale, min(outputSize.width, outputSize.height) * 0.45))
        let targetW = outputSize.width - padding * 2
        let targetH = outputSize.height - padding * 2
        let fitScale = min(targetW / srcExtent.width, targetH / srcExtent.height)
        let drawnW = srcExtent.width * fitScale
        let drawnH = srcExtent.height * fitScale
        let originX = (outputSize.width - drawnW) * 0.5
        let originY = (outputSize.height - drawnH) * 0.5

        var framed = source
            .transformed(by: CGAffineTransform(scaleX: fitScale, y: fitScale))
            .transformed(by: CGAffineTransform(translationX: originX, y: originY))

        // 3. Rounded corners mask
        let frameRect = CGRect(x: originX, y: originY, width: drawnW, height: drawnH)
        if session.style.cornerRadius > 0 {
            let mask = CIFilter(name: "CIRoundedRectangleGenerator", parameters: [
                "inputExtent": CIVector(cgRect: frameRect),
                "inputRadius": session.style.cornerRadius * designScale,
                "inputColor": CIColor.white
            ])?.outputImage

            if let mask {
                framed = framed.applyingFilter("CIBlendWithMask", parameters: [
                    kCIInputBackgroundImageKey: CIImage.empty(),
                    kCIInputMaskImageKey: mask
                ])
            }
        }

        func position(x: Double, y: Double) -> CGPoint {
            CGPoint(
                x: originX + (x * srcExtent.width - cropOrigin.x) * cam.scale * fitScale,
                y: originY + ((1 - y) * srcExtent.height - cropOrigin.y) * cam.scale * fitScale
            )
        }

        // Mask overlays along with the captured content.
        var overlays = CIImage.empty()
        if session.style.clickRippleEnabled,
           let click = MotionEngine.recentClick(at: time, events: events) {
            let center = position(x: click.normalizedX, y: click.normalizedY)
            let progress = (time - click.timestamp) / 0.28
            let radius = (10 + progress * 22) * designScale
            let bounds = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            if let ripple = CIFilter(name: "CIRoundedRectangleGenerator", parameters: [
                "inputExtent": CIVector(cgRect: bounds),
                "inputRadius": radius,
                "inputColor": CIColor(red: 1, green: 1, blue: 1, alpha: (1 - progress) * 0.45)
            ])?.outputImage {
                overlays = ripple
            }
        }

        if session.style.cursorStyle != .hidden,
           let cursor = MotionEngine.smoothedCursor(at: time, events: events, enabled: session.style.cursorSmoothingEnabled) {
            let opacity = MotionEngine.cursorOpacity(at: time, events: events)
            if opacity > 0.01 {
                let center = position(x: cursor.x, y: cursor.y)
                let clickDip = MotionEngine.cursorClickScale(at: time, events: events)
                let cursorScale = (session.style.cursorScale ?? 1) * designScale * clickDip

                var cursorLayer: CIImage?
                if session.style.cursorStyle == .pointer, let pointer {
                    let scale = cursorScale / Self.pointerDensity
                    cursorLayer = pointer
                        .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                        .transformed(by: CGAffineTransform(
                            translationX: center.x - 6 * cursorScale,
                            y: center.y - pointer.extent.height * scale + 6 * cursorScale
                        ))
                } else if session.style.cursorStyle == .circle {
                    cursorLayer = CIFilter(name: "CIRoundedRectangleGenerator", parameters: [
                        "inputExtent": CIVector(cgRect: CGRect(x: center.x - 6 * cursorScale, y: center.y - 6 * cursorScale,
                                                                   width: 12 * cursorScale, height: 12 * cursorScale)),
                        "inputRadius": 6 * cursorScale,
                        "inputColor": CIColor.white
                    ])?.outputImage
                }

                if var cursorLayer {
                    // Subtle cursor motion blur during fast travel
                    if session.style.motionBlurEnabled != false,
                       let prevCursor = MotionEngine.smoothedCursor(at: max(0, time - 1.0 / 60.0), events: events, enabled: session.style.cursorSmoothingEnabled) {
                        let prevPos = position(x: prevCursor.x, y: prevCursor.y)
                        let dx = center.x - prevPos.x
                        let dy = center.y - prevPos.y
                        let dist = hypot(dx, dy)
                        if dist > 4.0 * designScale {
                            let blurR = min(dist * 0.28, 10.0 * designScale)
                            cursorLayer = cursorLayer.applyingFilter("CIMotionBlur", parameters: [
                                kCIInputRadiusKey: blurR,
                                kCIInputAngleKey: atan2(dy, dx)
                            ])
                        }
                    }
                    if opacity < 0.999 {
                        cursorLayer = cursorLayer.applyingFilter("CIColorMatrix", parameters: [
                            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: opacity)
                        ])
                    }
                    overlays = cursorLayer.composited(over: overlays)
                }
            }
        }

        let maskedOverlays = overlays.cropped(to: frameRect).applyingFilter("CIBlendWithAlphaMask", parameters: [
            kCIInputBackgroundImageKey: CIImage.empty(),
            kCIInputMaskImageKey: framed
        ])
        let shadow = framed.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0.45)
        ])
        .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: session.style.shadowRadius * designScale])
        .transformed(by: CGAffineTransform(translationX: 0, y: -12 * designScale))
        let backdrop = session.style.shadowRadius > 0 ? shadow.composited(over: background) : background
        var result = maskedOverlays.composited(over: framed.composited(over: backdrop))
        if let camera = webcam.image(session: session, time: time) {
            let side = min(outputSize.width, outputSize.height) * 0.24
            let inset = min(outputSize.width, outputSize.height) * 0.035
            let scale = side / camera.extent.width
            result = camera.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                .transformed(by: CGAffineTransform(translationX: outputSize.width - inset - side, y: inset))
                .composited(over: result)
        }
        if session.style.showShortcuts != false,
           let label = MotionEngine.recentShortcut(at: time, events: events) {
            if shortcutLabel != label {
                shortcutLabel = label
                shortcutBadge = ShortcutBadge.image(label: label)
            }
            if let shortcutBadge {
                let badge = shortcutBadge.transformed(by: CGAffineTransform(scaleX: designScale, y: designScale))
                let placement = CGAffineTransform(translationX: (outputSize.width - badge.extent.width) / 2,
                                                   y: 24 * designScale)
                result = badge.transformed(by: placement).composited(over: result)
            }
        }

        // Captions overlay (max 6 words, smooth fade + slide, avoids active focus)
        if session.style.showCaptions != false,
           let captions = session.captionSegments,
           let activeCap = captions.first(where: { time >= $0.startTime && time <= $0.endTime }) {
            let fade = 0.25
            let inP = min(max((time - activeCap.startTime) / fade, 0), 1)
            let outP = min(max((activeCap.endTime - time) / fade, 0), 1)
            let env = MotionEngine.easeInOut(min(inP, outP))
            let slide = CGFloat(1.0 - env) * (-12.0 * designScale)
            if let capImg = CaptionOverlay.renderCaption(
                text: activeCap.text,
                alpha: env,
                slideOffset: slide,
                focusY: cam.scale > 1.05 ? cam.focusY : 0.5,
                outputSize: outputSize,
                designScale: designScale
            ) {
                result = capImg.composited(over: result)
            }
        }

        // Optional intro / outro title cards: draw over full-screen wallpaper and dissolve wallpaper + text together over page
        if let cards = session.titleCards,
           let activeCard = cards.first(where: { time >= $0.startTime && time <= $0.endTime }) {
            let fade = 0.35
            let inP = min(max((time - activeCard.startTime) / fade, 0), 1)
            let shouldFadeOut = (activeCard.fadeOut ?? true) && (activeCard.endTime < session.duration - 0.05)
            let outP = shouldFadeOut ? min(max((activeCard.endTime - time) / fade, 0), 1) : 1.0
            let env = MotionEngine.easeInOut(min(inP, outP))
            if env > 0.001,
               let cardOverlay = CaptionOverlay.renderTitleCard(
                    card: activeCard,
                    alpha: 1.0,
                    outputSize: outputSize,
                    designScale: designScale
               ) {
                let cardPreset = activeCard.background ?? session.style.background
                let cardWallpaper = (cardPreset == session.style.background)
                    ? background
                    : backgroundImage(cardPreset, size: outputSize)
                var fullCard = cardOverlay.composited(over: cardWallpaper).cropped(to: outputRect)
                if env < 0.999 {
                    fullCard = fullCard.applyingFilter("CIColorMatrix", parameters: [
                        "inputAVector": CIVector(x: 0, y: 0, z: 0, w: env)
                    ])
                }
                result = fullCard.composited(over: result)
            }
        }

        return result.cropped(to: outputRect)
    }

    private static func makeCursorImage() -> CIImage? {
        let size = CGSize(width: 44, height: 44)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: Int(size.width * pointerDensity),
            height: Int(size.height * pointerDensity),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        // Flip to top-left coordinates for drawing the pointer tip at (6, 6)
        ctx.scaleBy(x: pointerDensity, y: pointerDensity)
        ctx.translateBy(x: 0, y: size.height)
        ctx.scaleBy(x: 1, y: -1)

        let path = CGMutablePath()
        path.move(to: CGPoint(x: 6, y: 6))
        path.addLine(to: CGPoint(x: 6, y: 34))
        path.addLine(to: CGPoint(x: 13.5, y: 27))
        path.addLine(to: CGPoint(x: 19, y: 38))
        path.addLine(to: CGPoint(x: 23, y: 36))
        path.addLine(to: CGPoint(x: 17.5, y: 25))
        path.addLine(to: CGPoint(x: 27, y: 25))
        path.closeSubpath()

        ctx.setShadow(offset: CGSize(width: 0, height: 2), blur: 3, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.45))
        ctx.addPath(path)
        ctx.setFillColor(CGColor(red: 0.08, green: 0.08, blue: 0.1, alpha: 1))
        ctx.fillPath()

        ctx.setShadow(offset: .zero, blur: 0)
        ctx.addPath(path)
        ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.setLineWidth(2.2)
        ctx.setLineJoin(.round)
        ctx.strokePath()

        guard let cgImage = ctx.makeImage() else { return nil }
        return CIImage(cgImage: cgImage)
    }

    private var cachedWallpapers: [String: CIImage] = [:]

    private func backgroundImage(_ preset: CanvasStyle.BackgroundPreset, size: CGSize) -> CIImage {
        let key = "\(preset.rawValue)|\(Int(size.width))x\(Int(size.height))"
        if let cached = cachedWallpapers[key] {
            return cached
        }
        let image = ReliefWallpaper.render(preset, size: size)
        cachedWallpapers[key] = image
        return image
    }
}
