import Action123Core
import AVFoundation
import SwiftUI
import CoreImage

enum StudioPalette {
    static let base = Color(red: 0.075, green: 0.084, blue: 0.10)
    static let panel = Color(red: 0.111, green: 0.125, blue: 0.145)
    static let surface = Color(red: 0.15, green: 0.17, blue: 0.19)
    static let mint = Color(red: 0.39, green: 0.87, blue: 0.74)
}

struct StudioBackdrop: View {
    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(StudioPalette.base))
            var dots = Path()
            for y in stride(from: 8, to: size.height, by: 16) {
                for x in stride(from: 8, to: size.width, by: 16) {
                    dots.addEllipse(in: CGRect(x: x, y: y, width: 1.5, height: 1.5))
                }
            }
            context.fill(dots, with: .color(.white.opacity(0.10)))
        }
        .accessibilityHidden(true)
    }
}

struct SourceFilmstrip: View {
    let session: RecordingSession
    @State private var images: [CGImage] = []

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 1) {
                ForEach(images.indices, id: \.self) { index in
                    Image(decorative: images[index], scale: 1)
                        .resizable().scaledToFill()
                        .frame(width: max(1, (geo.size.width - CGFloat(images.count - 1)) / CGFloat(images.count)),
                               height: geo.size.height)
                        .clipped()
                }
            }
        }
        .background(StudioPalette.surface)
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.white.opacity(0.15)))
        .task(id: session.rawVideoURL) {
            images = []
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: session.rawVideoURL))
            generator.maximumSize = CGSize(width: 200, height: 112)
            let context = CIContext()
            var frames: [CGImage] = []
            for index in 0..<12 {
                let t = session.duration * (Double(index) + 0.5) / 12
                if let frame = try? await generator.image(at: CMTime(seconds: t, preferredTimescale: 600)) {
                    if session.style.blurSensitiveText != false, let changes = session.sensitiveTextFrames {
                        let source = CIImage(cgImage: frame.image)
                        let masked = SensitiveTextBlur.apply(to: source, at: frame.actualTime.seconds, changes: changes)
                        if let thumbnail = context.createCGImage(masked, from: source.extent) { frames.append(thumbnail) }
                    } else {
                        frames.append(frame.image)
                    }
                }
                if Task.isCancelled { return }
            }
            images = frames
        }
        .accessibilityLabel("Source video thumbnails")
    }
}

struct BackgroundSwatches: View {
    @Binding var selected: CanvasStyle.BackgroundPreset

    private static let previews: [CanvasStyle.BackgroundPreset: CGImage] = {
        let context = CIContext()
        var images: [CanvasStyle.BackgroundPreset: CGImage] = [:]
        for preset in CanvasStyle.BackgroundPreset.available {
            let sample = ReliefWallpaper.render(preset, size: CGSize(width: 128, height: 72))
            images[preset] = context.createCGImage(sample, from: sample.extent)
        }
        return images
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent("Background", value: selected.rawValue)
                .font(.caption)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                ForEach(CanvasStyle.BackgroundPreset.available) { preset in
                    Button { selected = preset } label: {
                        if let image = Self.previews[preset] {
                            Image(decorative: image, scale: 1).resizable()
                                .frame(height: 34)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                                .overlay(RoundedRectangle(cornerRadius: 6)
                                    .strokeBorder(preset == selected ? StudioPalette.mint : .white.opacity(0.18),
                                                  lineWidth: preset == selected ? 2 : 1))
                        }
                    }
                    .buttonStyle(.plain)
                    .help(preset.rawValue)
                    .accessibilityLabel(preset.rawValue)
                    .accessibilityAddTraits(preset == selected ? .isSelected : [])
                }
            }
        }
    }
}
