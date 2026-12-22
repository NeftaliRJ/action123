import CoreImage
import CoreText

enum ShortcutBadge {
    static func image(label: String) -> CIImage? {
        let font = CTFontCreateWithName("HelveticaNeue-Medium" as CFString, 28, nil)
        let text = NSAttributedString(string: label, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1)
        ])
        let line = CTLineCreateWithAttributedString(text)
        var descent: CGFloat = 0
        var ascent: CGFloat = 0
        let textWidth = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
        let width = max(64, Int(ceil(textWidth)) + 36)
        let height = 54
        guard let context = CGContext(data: nil, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        context.addPath(CGPath(roundedRect: rect, cornerWidth: 14, cornerHeight: 14, transform: nil))
        context.setFillColor(CGColor(gray: 0.08, alpha: 0.9))
        context.fillPath()
        context.textPosition = CGPoint(x: (CGFloat(width) - textWidth) / 2,
                                       y: (CGFloat(height) - ascent - descent) / 2 + descent)
        CTLineDraw(line, context)
        return context.makeImage().map(CIImage.init(cgImage:))
    }
}
