import CoreGraphics
import CoreImage
import ImageIO

/// Opaque Bézier sheets with a shared light direction. All geometry is in canvas coordinates.
public enum ReliefWallpaper {
    private struct Palette {
        let sky: [UInt32]
        let folds: [[UInt32]]
        let tilt: CGFloat
        let crest: CGFloat
        let mirrored: Bool
    }

    private static func palette(_ preset: CanvasStyle.BackgroundPreset) -> Palette {
        switch preset {
        case .macPurple, .midnightAurora:
            return Palette(sky: [0x24145b, 0x8658dc, 0xffa5ce],
                           folds: [[0x5631ae, 0xbc76ee, 0xffc3e6], [0x22267c, 0x6a49d6, 0xc8a7ff],
                                   [0x111c50, 0x3944a1, 0x9299ff]], tilt: 0.15, crest: 0.17, mirrored: false)
        case .iMacOrange, .sunsetPeach:
            return Palette(sky: [0xaf395c, 0xff946f, 0xffdeb2],
                           folds: [[0xad426f, 0xf38086, 0xffcfaa], [0x8c305e, 0xe65c76, 0xffaf87],
                                   [0x582959, 0xae476a, 0xf18c78]], tilt: 0.24, crest: 0.22, mirrored: true)
        case .obsidianMinimal:
            return Palette(sky: [0x222733, 0x545c69, 0x92989e],
                           folds: [[0x282d38, 0x565e6b, 0xa5adb5], [0x181f29, 0x3b4552, 0x808b99],
                                   [0x10151d, 0x28323e, 0x606c7a]], tilt: 0.34, crest: 0.09, mirrored: false)
        case .sonoma, .radialSkyBlue, .oceanBreeze:
            return Palette(sky: [0x096989, 0x49c9c5, 0xcdf6ce],
                           folds: [[0x127898, 0x45ceb9, 0xc2f6cd], [0x104c82, 0x269ca4, 0x8fe8d2],
                                   [0x17345b, 0x116d88, 0x57c4ba]], tilt: 0.20, crest: 0.30, mirrored: true)
        }
    }

    public static func render(_ preset: CanvasStyle.BackgroundPreset, size: CGSize) -> CIImage {
        let bounds = CGRect(origin: .zero, size: size)
        if let url = preset.systemImageURL,
           let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = properties[kCGImagePropertyPixelWidth] as? CGFloat,
           let height = properties[kCGImagePropertyPixelHeight] as? CGFloat,
           width > 0, height > 0 {
            let scale = min(1, max(size.width / width, size.height / height))
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: Int(ceil(max(width, height) * scale))
            ]
            if let bitmap = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                let image = CIImage(cgImage: bitmap)
                let fit = max(size.width / image.extent.width, size.height / image.extent.height)
                let scaled = image.transformed(by: CGAffineTransform(scaleX: fit, y: fit))
                return scaled.transformed(by: CGAffineTransform(translationX: bounds.midX - scaled.extent.midX,
                                                                 y: bounds.midY - scaled.extent.midY))
                    .cropped(to: bounds)
            }
        }
        let colors = palette(preset)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: max(1, Int(size.width.rounded())),
                                  height: max(1, Int(size.height.rounded())), bitsPerComponent: 8,
                                  bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return CIImage(color: .black).cropped(to: bounds) }

        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: (colors.mirrored ? 1 - x : x) * size.width, y: y * size.height)
        }
        func shade(_ stops: [UInt32], from: CGPoint, to: CGPoint) {
            let values = stops.map { rgb in
                CGColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                        blue: CGFloat(rgb & 255) / 255, alpha: 1)
            }
            let gradient = CGGradient(colorsSpace: space, colors: values as CFArray, locations: [0, 0.64, 1])!
            ctx.drawLinearGradient(gradient, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }

        shade(colors.sky, from: point(0.05, 0.15), to: point(0.91, 1))
        for (index, stops) in colors.folds.enumerated() {
            let depth = CGFloat(index)
            let y = 0.94 - 0.28 * depth
            let tilt = colors.tilt + depth * 0.09
            let path = CGMutablePath()
            path.move(to: point(-0.08, y - tilt))
            path.addCurve(to: point(0.48, y - 0.12), control1: point(0.12, y - tilt + colors.crest),
                          control2: point(0.27, y + 0.13 - depth * 0.03))
            path.addCurve(to: point(1.08, y - tilt + depth * 0.14), control1: point(0.68, y - 0.40),
                          control2: point(0.86, y - tilt - 0.18 + depth * 0.08))
            path.addLine(to: point(1.08, -0.2))
            path.addLine(to: point(-0.08, -0.2))
            path.closeSubpath()

            let unit = min(size.width, size.height)
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: unit * 0.009), blur: unit * 0.030,
                          color: CGColor(gray: 0.05, alpha: 0.35))
            ctx.setFillColor(CGColor(gray: 0.2, alpha: 1))
            ctx.addPath(path)
            ctx.fillPath()
            ctx.restoreGState()

            ctx.saveGState()
            ctx.addPath(path)
            ctx.clip()
            shade(stops, from: point(0.68, y - 0.67), to: point(0.30, y + 0.03))
            ctx.addPath(path)
            ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.22))
            ctx.setLineWidth(max(1, unit * 0.002))
            ctx.strokePath()
            ctx.restoreGState()
        }
        guard let bitmap = ctx.makeImage() else { return CIImage(color: .black).cropped(to: bounds) }
        return CIImage(cgImage: bitmap)
    }
}
