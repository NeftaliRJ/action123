#!/usr/bin/env swift
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let args = CommandLine.arguments
let outPath = args.count > 1 ? args[1] : "Assets/AppIcon.png"

let size = 1024
let cgSize = CGSize(width: size, height: size)
let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

guard let ctx = CGContext(
    data: nil,
    width: size,
    height: size,
    bitsPerComponent: 8,
    bytesPerRow: 0,
    space: colorSpace,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else {
    fatalError("Failed to create CGContext")
}

func rounded(_ rect: CGRect, radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func gradient(_ path: CGPath, from: CGColor, to: CGColor) {
    let bounds = path.boundingBox
    let fill = CGGradient(colorsSpace: colorSpace, colors: [from, to] as CFArray, locations: nil)!
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    ctx.drawLinearGradient(fill, start: CGPoint(x: bounds.minX, y: bounds.maxY),
                           end: CGPoint(x: bounds.maxX, y: bounds.minY), options: [])
    ctx.restoreGState()
}

let tile = rounded(CGRect(x: 86, y: 86, width: 852, height: 852), radius: 202)
gradient(tile, from: CGColor(red: 0.18, green: 0.45, blue: 0.50, alpha: 1),
         to: CGColor(red: 0.05, green: 0.11, blue: 0.23, alpha: 1))

// Offset frames echo the stacked layers in the other apps.
ctx.translateBy(x: 512, y: 512)
let frame = rounded(CGRect(x: -232, y: -182, width: 464, height: 364), radius: 68)
func card(x: CGFloat, y: CGFloat, angle: CGFloat, color: CGColor) {
    ctx.saveGState()
    ctx.translateBy(x: x, y: y)
    ctx.rotate(by: angle)
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 24,
                  color: CGColor(gray: 0, alpha: 0.25))
    ctx.setFillColor(color)
    ctx.addPath(frame)
    ctx.fillPath()
    ctx.restoreGState()
}

card(x: -45, y: 30, angle: 0.24, color: CGColor(red: 0.45, green: 0.73, blue: 0.70, alpha: 1))
card(x: 0, y: 4, angle: 0.06, color: CGColor(red: 0.66, green: 0.88, blue: 0.83, alpha: 1))
card(x: 47, y: -24, angle: -0.10, color: CGColor(red: 0.91, green: 1, blue: 0.97, alpha: 1))
ctx.translateBy(x: 47, y: -24)
ctx.rotate(by: -0.10)
gradient(rounded(CGRect(x: -202, y: -152, width: 404, height: 304), radius: 42),
         from: CGColor(red: 0.22, green: 0.30, blue: 0.55, alpha: 1),
         to: CGColor(red: 0.12, green: 0.13, blue: 0.29, alpha: 1))
gradient(CGPath(ellipseIn: CGRect(x: -93, y: -93, width: 186, height: 186), transform: nil),
         from: CGColor(red: 1, green: 0.82, blue: 0.46, alpha: 1),
         to: CGColor(red: 1, green: 0.34, blue: 0.29, alpha: 1))

guard let image = ctx.makeImage() else {
    fatalError("Failed to create CGImage")
}

let outURL = URL(fileURLWithPath: outPath)
try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
guard let dest = CGImageDestinationCreateWithURL(outURL as CFURL, UTType.png.identifier as CFString, 1, nil) else {
    fatalError("Failed to create image destination")
}
CGImageDestinationAddImage(dest, image, nil)
CGImageDestinationFinalize(dest)
print("Generated icon at \(outPath)")
