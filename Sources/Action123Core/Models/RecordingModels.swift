import Foundation
import CoreGraphics

/// Represents a single mouse or click event captured during recording.
public struct CursorEvent: Codable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case move
        case leftClick
        case rightClick
        case shortcut
    }

    public let timestamp: TimeInterval
    /// Coordinates normalized to the captured bounds. Pointer movement can extend outside them.
    public let normalizedX: Double
    public let normalizedY: Double
    public let kind: Kind
    public let shortcutLabel: String?

    public init(timestamp: TimeInterval, normalizedX: Double, normalizedY: Double, kind: Kind, shortcutLabel: String? = nil) {
        self.timestamp = timestamp
        self.normalizedX = normalizedX
        self.normalizedY = normalizedY
        self.kind = kind
        self.shortcutLabel = shortcutLabel
    }
}

/// Represents an auto-generated or user-edited zoom segment on the timeline.
public struct ZoomSegment: Codable, Identifiable, Sendable {
    public let id: UUID
    public var startTime: TimeInterval
    public var endTime: TimeInterval
    /// Normalized focus point [0, 1] in capture space.
    public var focusX: Double
    public var focusY: Double
    public var followsCursor: Bool?
    public var zoomScale: Double
    public var zoomInDuration: TimeInterval?
    public var zoomOutDuration: TimeInterval?

    public init(
        id: UUID = UUID(),
        startTime: TimeInterval,
        endTime: TimeInterval,
        focusX: Double,
        focusY: Double,
        followsCursor: Bool? = true,
        zoomScale: Double = 1.65,
        zoomInDuration: TimeInterval? = nil,
        zoomOutDuration: TimeInterval? = nil
    ) {
        self.id = id
        self.startTime = startTime
        self.endTime = endTime
        self.focusX = focusX
        self.focusY = focusY
        self.followsCursor = followsCursor
        self.zoomScale = zoomScale
        self.zoomInDuration = zoomInDuration
        self.zoomOutDuration = zoomOutDuration
    }
}

/// Visual styling preset for the exported composition.
public struct CanvasStyle: Codable, Sendable {
    public enum BackgroundPreset: String, CaseIterable, Identifiable, Codable, Sendable {
        case sonoma = "Sonoma"
        case macPurple = "Mac Purple"
        case iMacOrange = "iMac Orange"
        case radialSkyBlue = "Radial Sky Blue"
        case midnightAurora = "Midnight Aurora"
        case sunsetPeach = "Sunset Peach"
        case obsidianMinimal = "Obsidian Minimal"
        case oceanBreeze = "Ocean Breeze"

        var systemImageURL: URL? {
            switch self {
            case .sonoma, .macPurple, .iMacOrange, .radialSkyBlue:
                return URL(fileURLWithPath: "/System/Library/Desktop Pictures", isDirectory: true)
                    .appendingPathComponent(rawValue).appendingPathExtension("heic")
            default:
                return nil
            }
        }

        public static let available: [Self] = allCases.filter { preset in
            preset.systemImageURL.map { FileManager.default.isReadableFile(atPath: $0.path) } ?? true
        }
        public var id: String { rawValue }
    }

    public enum AspectRatioPreset: String, CaseIterable, Identifiable, Codable, Sendable {
        case landscape16x9 = "16:9 Landscape"
        case vertical9x16 = "9:16 Vertical"
        case square1x1 = "1:1 Square"
        case portrait4x5 = "4:5 Portrait"

        public var id: String { rawValue }

        public var ratio: Double {
            switch self {
            case .landscape16x9: return 16.0 / 9.0
            case .vertical9x16: return 9.0 / 16.0
            case .square1x1: return 1.0
            case .portrait4x5: return 4.0 / 5.0
            }
        }

        public var exportSize: CGSize {
            switch self {
            case .landscape16x9: return CGSize(width: 1920, height: 1080)
            case .vertical9x16: return CGSize(width: 1080, height: 1920)
            case .square1x1: return CGSize(width: 1080, height: 1080)
            case .portrait4x5: return CGSize(width: 1080, height: 1350)
            }
        }
    }

    public enum CursorStyle: String, CaseIterable, Identifiable, Codable, Sendable {
        case pointer = "Pointer"
        case circle = "Minimal Dot"
        case hidden = "Hidden"

        public var id: String { rawValue }
    }

    public enum ResolutionPreset: String, CaseIterable, Identifiable, Codable, Sendable {
        case hd1080p = "1080p · 60 fps"
        case uhd4K = "4K · 60 fps"

        public var id: String { rawValue }

        public var scale: CGFloat {
            switch self {
            case .hd1080p: return 1
            case .uhd4K: return 2
            }
        }
    }

    public var blurSensitiveText: Bool?
    public var showWebcam: Bool?
    public var frameFace: Bool?
    public var removeCameraBackground: Bool?

    public var background: BackgroundPreset = BackgroundPreset.available.first ?? .midnightAurora
    public var aspectRatio: AspectRatioPreset = .landscape16x9
    public var resolution: ResolutionPreset?
    public var cursorStyle: CursorStyle = .pointer
    public var cursorScale: Double?
    public var clickRippleEnabled: Bool = true
    public var showShortcuts: Bool?
    public var padding: Double = 48.0
    public var cornerRadius: Double = 18.0
    public var shadowRadius: Double = 28.0
    public var autoZoomEnabled: Bool = true
    public var cursorSmoothingEnabled: Bool = true
    public var zoomScale: Double = 1.65
    public var showCaptions: Bool?
    public var motionBlurEnabled: Bool?

    public var activeResolution: ResolutionPreset {
        get { resolution ?? .uhd4K }
        set { resolution = newValue }
    }

    public var outputSize: CGSize {
        let base = aspectRatio.exportSize
        let s = activeResolution.scale
        return CGSize(width: base.width * s, height: base.height * s)
    }

    public init() {}
}

public struct WebcamFrame: Codable, Sendable {
    var time: TimeInterval
    let offset: UInt64
    let length: Int
}

public struct CaptionSegment: Codable, Sendable {
    public let startTime: TimeInterval
    public let endTime: TimeInterval
    public let text: String

    public init(startTime: TimeInterval, endTime: TimeInterval, text: String) {
        self.startTime = startTime
        self.endTime = endTime
        self.text = text
    }
}

public struct TitleCardData: Codable, Sendable {
    public let startTime: TimeInterval
    public let endTime: TimeInterval
    public let title: String
    public let subtitle: String?
    public let cta: String?
    public let logoPath: String?
    public let fadeOut: Bool?
    public let background: CanvasStyle.BackgroundPreset?

    public init(
        startTime: TimeInterval,
        endTime: TimeInterval,
        title: String,
        subtitle: String? = nil,
        cta: String? = nil,
        logoPath: String? = nil,
        fadeOut: Bool? = true,
        background: CanvasStyle.BackgroundPreset? = nil
    ) {
        self.startTime = startTime
        self.endTime = endTime
        self.title = title
        self.subtitle = subtitle
        self.cta = cta
        self.logoPath = logoPath
        self.fadeOut = fadeOut
        self.background = background
    }
}

public struct PageTransition: Codable, Sendable {
    public let time: TimeInterval
    public let duration: TimeInterval

    public init(time: TimeInterval, duration: TimeInterval = 0.30) {
        self.time = time
        self.duration = duration
    }
}

/// Metadata bundle for a completed raw recording session.
public struct RecordingSession: Codable, Identifiable, Sendable {
    public let id: UUID
    public let createdAt: Date
    public let rawVideoURL: URL
    public var detectedPauses: [PauseRange]?
    public var cutSilence: Bool?
    public var sensitiveTextFrames: [SensitiveTextFrame]?
    public var webcamFrames: [WebcamFrame]?
    var webcamURL: URL { rawVideoURL.deletingPathExtension().appendingPathExtension("webcam") }
    public let eventsURL: URL
    public let duration: TimeInterval
    public let captureSize: CGSize
    public var zoomSegments: [ZoomSegment]
    public var style: CanvasStyle
    public var trimStart: TimeInterval
    public var trimEnd: TimeInterval
    public var playbackSpeed: Double
    public var captionSegments: [CaptionSegment]?
    public var titleCards: [TitleCardData]?
    public var pageTransitions: [PageTransition]?

    public init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        rawVideoURL: URL,
        eventsURL: URL,
        duration: TimeInterval,
        captureSize: CGSize,
        zoomSegments: [ZoomSegment],
        style: CanvasStyle = CanvasStyle(),
        trimStart: TimeInterval = 0,
        trimEnd: TimeInterval? = nil,
        playbackSpeed: Double = 1.0,
        captionSegments: [CaptionSegment]? = nil,
        titleCards: [TitleCardData]? = nil,
        pageTransitions: [PageTransition]? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.rawVideoURL = rawVideoURL
        self.eventsURL = eventsURL
        self.duration = duration
        self.captureSize = captureSize
        self.zoomSegments = zoomSegments
        self.style = style
        self.trimStart = trimStart
        self.trimEnd = trimEnd ?? duration
        self.playbackSpeed = playbackSpeed
        self.captionSegments = captionSegments
        self.titleCards = titleCards
        self.pageTransitions = pageTransitions
    }
}
