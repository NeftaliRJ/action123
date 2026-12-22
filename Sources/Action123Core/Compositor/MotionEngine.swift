import Foundation
import CoreGraphics

/// Computes smooth camera zoom/pan and damped cursor trajectories for any timestamp.
public enum MotionEngine {
    public struct CameraState: Sendable {
        public let scale: Double
        public let focusX: Double
        public let focusY: Double
    }

    /// Cubic ease-in-out for cinematic camera transitions.
    public static func easeInOut(_ t: Double) -> Double {
        let clamped = min(max(t, 0.0), 1.0)
        if clamped < 0.5 {
            return 4.0 * clamped * clamped * clamped
        } else {
            return 1.0 - pow(-2.0 * clamped + 2.0, 3.0) / 2.0
        }
    }

    /// Evaluates camera zoom scale and normalized focus point at `time`.
    public static func cameraState(
        at time: TimeInterval,
        segments: [ZoomSegment],
        enabled: Bool,
        events: [CursorEvent] = []
    ) -> CameraState {
        guard enabled else {
            return CameraState(scale: 1.0, focusX: 0.5, focusY: 0.5)
        }

        let transition: TimeInterval = 0.45

        var bestScale = 1.0
        var weightedFX = 0.0
        var weightedFY = 0.0
        var totalWeight = 0.0

        for seg in segments {
            guard time >= seg.startTime && time <= seg.endTime else { continue }
            let inProgress = min(max((time - seg.startTime) / transition, 0.0), 1.0)
            let outProgress = min(max((seg.endTime - time) / transition, 0.0), 1.0)
            // Product of easeInOut envelopes guarantees C1-smooth transitions even on short segments.
            let envelope = easeInOut(inProgress) * easeInOut(outProgress)
            let segScale = 1.0 + (seg.zoomScale - 1.0) * envelope
            bestScale = max(bestScale, segScale)

            let target = seg.followsCursor != false
                ? smoothedCursor(at: time, events: events, enabled: true, sigma: 0.28)
                : nil
            let focusX = min(max(target.map { Double($0.x) } ?? seg.focusX, 0), 1)
            let focusY = min(max(target.map { Double($0.y) } ?? seg.focusY, 0), 1)

            weightedFX += focusX * envelope
            weightedFY += focusY * envelope
            totalWeight += envelope
        }

        guard totalWeight > 0 else {
            return CameraState(scale: 1.0, focusX: 0.5, focusY: 0.5)
        }

        let avgFocusX = weightedFX / totalWeight
        let avgFocusY = weightedFY / totalWeight
        let blend = min(totalWeight, 1.0)
        let fx = 0.5 + (avgFocusX - 0.5) * blend
        let fy = 0.5 + (avgFocusY - 0.5) * blend
        return CameraState(scale: bestScale, focusX: fx, focusY: fy)
    }

    // Capture events are recorded in timestamp order.
    private static func firstEvent(atOrAfter time: TimeInterval, in events: [CursorEvent]) -> Int {
        var lower = 0
        var upper = events.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if events[middle].timestamp < time {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        return lower
    }

    static func recentClick(at time: TimeInterval, events: [CursorEvent]) -> CursorEvent? {
        let start = firstEvent(atOrAfter: time - 0.28, in: events)
        return events[start...].prefix(while: { $0.timestamp <= time })
            .last(where: { $0.kind == .leftClick || $0.kind == .rightClick })
    }

    static func recentShortcut(at time: TimeInterval, events: [CursorEvent]) -> String? {
        let start = firstEvent(atOrAfter: time - 1.2, in: events)
        return events[start...].prefix(while: { $0.timestamp <= time })
            .last(where: { $0.kind == .shortcut })?.shortcutLabel
    }

    /// Returns a smoothed normalized cursor position at `time` using a Gaussian-weighted window.
    public static func smoothedCursor(
        at time: TimeInterval,
        events: [CursorEvent],
        enabled: Bool,
        sigma: TimeInterval = 0.055
    ) -> CGPoint? {
        guard !events.isEmpty else { return nil }

        func nearestPosition() -> CGPoint? {
            let upper = firstEvent(atOrAfter: time, in: events)
            let before = events[..<upper].last { $0.kind != .shortcut }
            let after = events[upper...].first { $0.kind != .shortcut }
            let nearest = [before, after].compactMap { $0 }.min { abs($0.timestamp - time) < abs($1.timestamp - time) }
            return nearest.map { CGPoint(x: $0.normalizedX, y: $0.normalizedY) }
        }

        guard enabled else { return nearestPosition() }
        let window = 3 * sigma
        var weightedX = 0.0
        var weightedY = 0.0
        var totalWeight = 0.0

        let start = firstEvent(atOrAfter: time - window, in: events)
        for event in events[start...] {
            let dt = event.timestamp - time
            if dt > window { break }
            if event.kind == .shortcut { continue }
            let weight = exp(-(dt * dt) / (2.0 * sigma * sigma))
            weightedX += event.normalizedX * weight
            weightedY += event.normalizedY * weight
            totalWeight += weight
        }

        guard totalWeight > 0 else { return nearestPosition() }

        return CGPoint(x: weightedX / totalWeight, y: weightedY / totalWeight)
    }
}
