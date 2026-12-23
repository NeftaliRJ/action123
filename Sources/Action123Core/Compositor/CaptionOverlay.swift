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

    /// Renders an intro/outro overlay designed to sit over the full-screen wallpaper:
    /// dark-blue 26% veil + centered 42%->0% radial vignette, vertically centered optional logo,
    /// 132pt bold title (kern -4, white), 38pt regular phrase (white 95%, gap 22),
    /// and 24pt medium domain/CTA (white 78%, gap 46) — no fixed dark gradient and no green pill.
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

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        ctx.saveGState()
        ctx.setAlpha(CGFloat(alpha))

        // 1. Dark-blue veil at 26% opacity over transparent canvas (composited over full-screen wallpaper in FrameCompositor)
        ctx.setFillColor(CGColor(red: 0.04, green: 0.08, blue: 0.18, alpha: 0.26))
        ctx.fill(CGRect(origin: .zero, size: outputSize))

        // 2. Centered radial gradient (42% -> 0%) for crisp text legibility over any wallpaper
        let center = CGPoint(x: outputSize.width * 0.5, y: outputSize.height * 0.5)
        let maxRadius = hypot(outputSize.width, outputSize.height) * 0.45
        let radialColors = [
            CGColor(red: 0.03, green: 0.06, blue: 0.14, alpha: 0.42),
            CGColor(red: 0.03, green: 0.06, blue: 0.14, alpha: 0.0)
        ] as CFArray
        if let radial = CGGradient(colorsSpace: colorSpace, colors: radialColors, locations: [0.0, 1.0]) {
            ctx.drawRadialGradient(
                radial,
                startCenter: center,
                startRadius: 0,
                endCenter: center,
                endRadius: maxRadius,
                options: [.drawsAfterEndLocation]
            )
        }

        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byWordWrapping

        // Optional logo above title
        let logoCG: CGImage?
        if let logoPath = card.logoPath,
           let nsImg = NSImage(contentsOfFile: (logoPath as NSString).expandingTildeInPath) {
            logoCG = nsImg.cgImage(forProposedRect: nil, context: nil, hints: nil)
        } else {
            logoCG = nil
        }
        let logoSize = 96.0 * designScale
        let logoGap = 28.0 * designScale

        // Title: 132pt bold, kern -4, white
        let titleFont = NSFont.systemFont(ofSize: 132.0 * designScale, weight: .bold)
        let titleAttr = NSAttributedString(string: card.title, attributes: [
            .font: titleFont,
            .kern: -4.0 * designScale,
            .foregroundColor: NSColor.white,
            .paragraphStyle: paragraph
        ])
        let titleMaxWidth = outputSize.width * 0.84
        let titleRect = titleAttr.boundingRect(
            with: CGSize(width: titleMaxWidth, height: outputSize.height * 0.45),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        let titleH = ceil(titleRect.height)

        // Phrase (subtitle): 38pt regular, white 95%, gap 22
        let phraseGap = 22.0 * designScale
        let subAttr: NSAttributedString?
        let subH: CGFloat
        let subMaxWidth = outputSize.width * 0.74
        if let sub = card.subtitle?.trimmingCharacters(in: .whitespacesAndNewlines), !sub.isEmpty {
            let subParagraph = NSMutableParagraphStyle()
            subParagraph.alignment = .center
            subParagraph.lineBreakMode = .byWordWrapping
            subParagraph.lineSpacing = 6.0 * designScale
            let attr = NSAttributedString(string: sub, attributes: [
                .font: NSFont.systemFont(ofSize: 38.0 * designScale, weight: .regular),
                .foregroundColor: NSColor.white.withAlphaComponent(0.95),
                .paragraphStyle: subParagraph
            ])
            let box = attr.boundingRect(
                with: CGSize(width: subMaxWidth, height: outputSize.height * 0.30),
                options: [.usesLineFragmentOrigin, .usesFontLeading]
            )
            subAttr = attr
            subH = ceil(box.height)
        } else {
            subAttr = nil
            subH = 0
        }

        // Domain / CTA: 24pt medium, white 78%, gap 46 (clean typography, no green pill)
        let domainGap = 46.0 * designScale
        let ctaAttr: NSAttributedString?
        let ctaH: CGFloat
        let ctaMaxWidth = outputSize.width * 0.72
        if let cta = card.cta?.trimmingCharacters(in: .whitespacesAndNewlines), !cta.isEmpty {
            let attr = NSAttributedString(string: cta, attributes: [
                .font: NSFont.systemFont(ofSize: 24.0 * designScale, weight: .medium),
                .foregroundColor: NSColor.white.withAlphaComponent(0.78),
                .paragraphStyle: paragraph
            ])
            let box = attr.boundingRect(
                with: CGSize(width: ctaMaxWidth, height: 100.0 * designScale),
                options: [.usesLineFragmentOrigin, .usesFontLeading]
            )
            ctaAttr = attr
            ctaH = ceil(box.height)
        } else {
            ctaAttr = nil
            ctaH = 0
        }

        // Compute total block height to center vertically with exact spacing
        var totalHeight = titleH
        if logoCG != nil {
            totalHeight += logoSize + logoGap
        }
        if subAttr != nil {
            totalHeight += phraseGap + subH
        }
        if ctaAttr != nil {
            totalHeight += domainGap + ctaH
        }

        var cursorY = (outputSize.height + totalHeight) * 0.5
        let centerX = outputSize.width * 0.5

        if let logoCG {
            let rect = CGRect(x: centerX - logoSize * 0.5, y: cursorY - logoSize, width: logoSize, height: logoSize)
            ctx.draw(logoCG, in: rect)
            cursorY -= logoSize + logoGap
        }

        titleAttr.draw(in: CGRect(x: (outputSize.width - titleMaxWidth) * 0.5, y: cursorY - titleH, width: titleMaxWidth, height: titleH + 6 * designScale))
        cursorY -= titleH

        if let subAttr {
            cursorY -= phraseGap
            subAttr.draw(in: CGRect(x: (outputSize.width - subMaxWidth) * 0.5, y: cursorY - subH, width: subMaxWidth, height: subH + 6 * designScale))
            cursorY -= subH
        }

        if let ctaAttr {
            cursorY -= domainGap
            ctaAttr.draw(in: CGRect(x: (outputSize.width - ctaMaxWidth) * 0.5, y: cursorY - ctaH, width: ctaMaxWidth, height: ctaH + 4 * designScale))
        }

        NSGraphicsContext.restoreGraphicsState()
        ctx.restoreGState()
        guard let cg = ctx.makeImage() else { return nil }
        return CIImage(cgImage: cg)
    }
}
