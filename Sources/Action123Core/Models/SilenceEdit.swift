import Foundation

public struct PauseRange: Codable, Sendable {
    public let start: Double
    public let end: Double
    public init(start: Double, end: Double) { self.start = start; self.end = end }
}

public struct PlaybackSpan {
    public let start: Double
    public let end: Double
    public let outputStart: Double
}

public struct EditedPlayback {
    public let spans: [PlaybackSpan]
    public let duration: Double
    public let speed: Double

    public init(_ session: RecordingSession) {
        let start = max(0, session.trimStart)
        let end = min(session.duration, session.trimEnd)
        let speed = max(0.25, session.playbackSpeed)
        var cursor = start
        var elapsed = 0.0
        var spans: [PlaybackSpan] = []
        func keep(until limit: Double) {
            guard limit > cursor else { return }
            spans.append(PlaybackSpan(start: cursor, end: limit, outputStart: elapsed))
            elapsed += (limit - cursor) / speed
        }
        if session.cutSilence == true {
            for pause in session.detectedPauses ?? [] where pause.end > cursor && pause.start < end {
                keep(until: min(end, pause.start))
                cursor = max(cursor, pause.end)
            }
        }
        keep(until: end)
        self.spans = spans
        self.duration = elapsed
        self.speed = speed
    }

    public func sourceTime(at output: Double) -> Double {
        var low = 0
        var high = spans.count
        while low < high {
            let mid = low + (high - low) / 2
            if spans[mid].outputStart <= output { low = mid + 1 } else { high = mid }
        }
        guard low > 0 else { return spans.first?.start ?? 0 }
        let span = spans[low - 1]
        return min(span.end, span.start + (output - span.outputStart) * speed)
    }
}
