import Foundation
import CoreGraphics
import CoreImage
import AppKit

/// Renders mobile-legible benefit captions (max 6 words) and optional intro/outro title cards.
public enum CaptionOverlay {
    /// Trims any caption to at most `maxWords` words without leaving dangling prepositions/articles/conjunctions.
    public static func sanitize(_ text: String, maxWords: Int = 6) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        var words = trimmed.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let wasTruncated = words.count > maxWords
        if wasTruncated {
            words = Array(words.prefix(maxWords))
            let dangling: Set<String> = [
                "de", "del", "al", "a", "en", "con", "por", "para", "sin", "sobre", "entre", "hacia",
                "y", "e", "o", "u", "ni", "que", "el", "la", "los", "las", "un", "una", "unos", "unas",
                "su", "sus", "tu", "tus", "mi", "mis", "nuestro", "nuestra",
                "of", "to", "for", "with", "in", "on", "at", "by", "from", "and", "or", "the", "a", "an", "your", "our"
            ]
            while words.count > 1 {
                let lastClean = words.last!.trimmingCharacters(in: .punctuationCharacters).lowercased()
                if dangling.contains(lastClean) {
                    words.removeLast()
                } else {
                    break
                }
            }
        }
        return words.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: ",;:—-"))
    }

    /// Renders a sleek caption pill that never obscures the active focus area.
    public static func renderCaption(
        text: String,
        alpha: Double,
        slideOffset: CGFloat,
        focusY: Double,
        outputSize: CGSize,
        designScale: CGFloat
    ) -> CIImage? {
        let clean = sanitize(text)
        guard !clean.isEmpty, alpha > 0.01 else { return nil }

        let fontSize = max(24.0, 28.0 * designScale)
        let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.white
        ]
        let attributed = NSAttributedString(string: clean, attributes: attrs)
        let textBounds = attributed.boundingRect(with: CGSize(width: outputSize.width * 0.82, height: 200), options: [.usesLineFragmentOrigin])

        let padX = 28.0 * designScale
        let padY = 14.0 * designScale
        let pillW = ceil(textBounds.width + padX * 2)
        let pillH = ceil(textBounds.height + padY * 2)
        let margin = 16.0 * designScale
        let canvasW = Int(pillW + margin * 2)
        let canvasH = Int(pillH + margin * 2)

        guard canvasW > 0, canvasH > 0,
              let ctx = CGContext(
                data: nil,
                width: canvasW,
                height: canvasH,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }

        let pillRect = CGRect(x: margin, y: margin, width: pillW, height: pillH)
        let radius = pillH * 0.5
        let path = CGPath(roundedRect: pillRect, cornerWidth: radius, cornerHeight: radius, transform: nil)

        ctx.saveGState()
        ctx.setAlpha(CGFloat(alpha))
        ctx.setShadow(offset: CGSize(width: 0, height: -4 * designScale), blur: 14 * designScale, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.55))
        ctx.addPath(path)
        ctx.setFillColor(CGColor(red: 0.07, green: 0.08, blue: 0.12, alpha: 0.84))
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.setAlpha(CGFloat(alpha))
        ctx.addPath(path)
        ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.22))
        ctx.setLineWidth(1.5 * designScale)
        ctx.strokePath()

        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx
        let drawOrigin = CGPoint(
            x: margin + (pillW - textBounds.width) * 0.5,
            y: margin + (pillH - textBounds.height) * 0.5 - 1 * designScale
        )
        attributed.draw(at: drawOrigin)
        NSGraphicsContext.restoreGraphicsState()
        ctx.restoreGState()

        guard let cg = ctx.makeImage() else { return nil }
        let ci = CIImage(cgImage: cg)

        // CoreImage origin is bottom-left; normalized focusY=0 is top, focusY=1 is bottom.
        // If focus is in the lower part of the screen (focusY > 0.62), place caption at top; else bottom.
        let x = (outputSize.width - CGFloat(canvasW)) * 0.5
        let y: CGFloat
        if focusY > 0.62 {
            y = outputSize.height - CGFloat(canvasH) - 42 * designScale - slideOffset
        } else {
            y = 42 * designScale + slideOffset
        }
        return ci.transformed(by: CGAffineTransform(translationX: x, y: y))
    }

    /// Renders an intro or outro card with title, optional subtitle, optional logo, and optional CTA pill.
    public static func renderTitleCard(
        card: TitleCardData,
        alpha: Double,
        outputSize: CGSize,
        designScale: CGFloat
    ) -> CIImage? {
        guard alpha > 0.01 else { return nil }
        let w = Int(outputSize.width)
        let h = Int(outputSize.height)
        guard w > 0, h > 0,
              let ctx = CGContext(
                data: nil,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }

        // Fully opaque dark studio gradient background so underlying webpage never bleeds through
        ctx.saveGState()
        ctx.setAlpha(CGFloat(alpha))
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bgColors = [
            CGColor(red: 0.05, green: 0.06, blue: 0.12, alpha: 1.0),
            CGColor(red: 0.10, green: 0.08, blue: 0.20, alpha: 1.0)
        ] as CFArray
        if let grad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 1.0]) {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: 0, y: 0),
                end: CGPoint(x: outputSize.width, y: outputSize.height),
                options: []
            )
        } else {
            ctx.setFillColor(CGColor(red: 0.05, green: 0.06, blue: 0.12, alpha: 1.0))
            ctx.fill(CGRect(origin: .zero, size: outputSize))
        }
        ctx.restoreGState()
        ctx.setAlpha(CGFloat(alpha))

        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx

        let centerX = outputSize.width * 0.5
        var cursorY = outputSize.height * 0.56

        // Optional logo
        if let logoPath = card.logoPath,
           let nsImg = NSImage(contentsOfFile: (logoPath as NSString).expandingTildeInPath),
           let logoCG = nsImg.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            let logoSize = 96.0 * designScale
            let logoRect = CGRect(x: centerX - logoSize * 0.5, y: cursorY + 42 * designScale, width: logoSize, height: logoSize)
            ctx.draw(logoCG, in: logoRect)
        }

        // Title
        let titleFont = NSFont.systemFont(ofSize: 64.0 * designScale, weight: .bold)
        let titleStyle = NSMutableParagraphStyle()
        titleStyle.alignment = .center
        let titleAttr = NSAttributedString(string: card.title, attributes: [
            .font: titleFont,
            .foregroundColor: NSColor.white,
            .paragraphStyle: titleStyle
        ])
        let titleBox = titleAttr.boundingRect(with: CGSize(width: outputSize.width * 0.8, height: 220 * designScale), options: [.usesLineFragmentOrigin])
        titleAttr.draw(in: CGRect(x: outputSize.width * 0.1, y: cursorY - titleBox.height * 0.5, width: outputSize.width * 0.8, height: titleBox.height + 10))
        cursorY -= titleBox.height * 0.5 + 24 * designScale

        // Subtitle
        if let sub = card.subtitle, !sub.isEmpty {
            let subFont = NSFont.systemFont(ofSize: 28.0 * designScale, weight: .medium)
            let subAttr = NSAttributedString(string: sub, attributes: [
                .font: subFont,
                .foregroundColor: NSColor.white.withAlphaComponent(0.78),
                .paragraphStyle: titleStyle
            ])
            let subBox = subAttr.boundingRect(with: CGSize(width: outputSize.width * 0.72, height: 140 * designScale), options: [.usesLineFragmentOrigin])
            subAttr.draw(in: CGRect(x: outputSize.width * 0.14, y: cursorY - subBox.height, width: outputSize.width * 0.72, height: subBox.height + 8))
            cursorY -= subBox.height + 34 * designScale
        }

        // CTA Pill
        if let cta = card.cta, !cta.isEmpty {
            let ctaFont = NSFont.systemFont(ofSize: 24.0 * designScale, weight: .semibold)
            let ctaAttr = NSAttributedString(string: cta, attributes: [
                .font: ctaFont,
                .foregroundColor: NSColor(red: 0.05, green: 0.07, blue: 0.10, alpha: 1)
            ])
            let ctaBox = ctaAttr.boundingRect(with: CGSize(width: outputSize.width * 0.6, height: 80 * designScale), options: [.usesLineFragmentOrigin])
            let pillW = ctaBox.width + 52 * designScale
            let pillH = ctaBox.height + 24 * designScale
            let pillRect = CGRect(x: centerX - pillW * 0.5, y: cursorY - pillH, width: pillW, height: pillH)
            let path = CGPath(roundedRect: pillRect, cornerWidth: pillH * 0.5, cornerHeight: pillH * 0.5, transform: nil)
            ctx.addPath(path)
            ctx.setFillColor(CGColor(red: 0.43, green: 0.90, blue: 0.75, alpha: 1))
            ctx.fillPath()
            ctaAttr.draw(at: CGPoint(x: pillRect.minX + 26 * designScale, y: pillRect.minY + 11 * designScale))
        }

        NSGraphicsContext.restoreGraphicsState()
        guard let cg = ctx.makeImage() else { return nil }
        return CIImage(cgImage: cg)
    }
}
