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

        let defaultTransition: TimeInterval = 0.45
        let sorted = segments.sorted { $0.startTime < $1.startTime }

        // Identify consecutive zoom segments eligible for direct pan without returning to 1.0x
        var bridgedOut = Set<UUID>()
        var bridgedIn = Set<UUID>()
        if sorted.count >= 2 {
            for i in 0..<(sorted.count - 1) {
                let a = sorted[i]
                let b = sorted[i + 1]
                let gap = b.startTime - a.endTime
                let dist = hypot(b.focusX - a.focusX, b.focusY - a.focusY)
                if gap >= 0 && gap <= 0.45 && dist <= 0.55 {
                    bridgedOut.insert(a.id)
                    bridgedIn.insert(b.id)

                    // Direct pan starts strictly at/after a.endTime and never before the cursor starts moving.
                    let panEnd = max(b.startTime, a.endTime + 0.001)
                    let panStart = firstCursorMoveTime(from: a.endTime, to: panEnd, events: events)
                    if time >= a.endTime && time <= panEnd {
                        let aIn = max(a.zoomInDuration ?? defaultTransition, 0.001)
                        let aEnv = bridgedIn.contains(a.id) ? 1.0 : easeInOut(min(max((a.endTime - a.startTime) / aIn, 0.0), 1.0))
                        let startScale = 1.0 + (a.zoomScale - 1.0) * aEnv

                        if time <= panStart {
                            return CameraState(scale: startScale, focusX: a.focusX, focusY: a.focusY)
                        }
                        let span = max(panEnd - panStart, 0.001)
                        let p = easeInOut((time - panStart) / span)
                        let scale = startScale + (b.zoomScale - startScale) * p
                        let fx = a.focusX + (b.focusX - a.focusX) * p
                        let fy = a.focusY + (b.focusY - a.focusY) * p
                        return CameraState(scale: scale, focusX: fx, focusY: fy)
                    }
                }
            }
        }

        var bestScale = 1.0
        var weightedFX = 0.0
        var weightedFY = 0.0
        var totalWeight = 0.0

        for seg in sorted {
            guard time >= seg.startTime && time <= seg.endTime else { continue }
            let inDuration = max(seg.zoomInDuration ?? defaultTransition, 0.001)
            let outDuration = max(seg.zoomOutDuration ?? defaultTransition, 0.001)
            let inProgress = bridgedIn.contains(seg.id) ? 1.0 : min(max((time - seg.startTime) / inDuration, 0.0), 1.0)
            let outProgress = bridgedOut.contains(seg.id) ? 1.0 : min(max((seg.endTime - time) / outDuration, 0.0), 1.0)
            // Product of easeInOut envelopes guarantees C1-smooth transitions even on short segments.
            let envelope = easeInOut(inProgress) * easeInOut(outProgress)
            let segScale = 1.0 + (seg.zoomScale - 1.0) * envelope
            bestScale = max(bestScale, segScale)

            let target = seg.followsCursor == true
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

    /// Returns cursor opacity: hides cursor smoothly after `idleThreshold` (1.5s) without movement or clicks.
    public static func cursorOpacity(
        at time: TimeInterval,
        events: [CursorEvent],
        idleThreshold: TimeInterval = 1.5
    ) -> Double {
        guard !events.isEmpty else { return 0 }
        let upper = firstEvent(atOrAfter: time, in: events)
        let endIdx = min(upper, events.count)
        guard endIdx > 0 else { return 1.0 }

        var refEvent: CursorEvent?
        var lastActivityTime = events[0].timestamp
        for i in stride(from: endIdx - 1, through: 0, by: -1) {
            let e = events[i]
            if e.kind == .shortcut { continue }
            if e.kind == .leftClick || e.kind == .rightClick {
                lastActivityTime = max(lastActivityTime, e.timestamp)
                break
            }
            if let ref = refEvent {
                if hypot(e.normalizedX - ref.normalizedX, e.normalizedY - ref.normalizedY) > 0.0025 {
                    lastActivityTime = ref.timestamp
                    break
                }
            } else {
                refEvent = e
            }
            if time - e.timestamp > idleThreshold + 0.4 {
                lastActivityTime = e.timestamp
                break
            }
        }
        let idle = max(0, time - lastActivityTime)
        if idle <= idleThreshold { return 1.0 }
        let fade = 0.25
        if idle >= idleThreshold + fade { return 0.0 }
        return 1.0 - easeInOut((idle - idleThreshold) / fade)
    }

    /// Briefly shrinks the cursor (~0.82x) during a click for tactile feedback.
    public static func cursorClickScale(at time: TimeInterval, events: [CursorEvent]) -> Double {
        guard let click = recentClick(at: time, events: events) else { return 1.0 }
        let dt = time - click.timestamp
        let pulseDuration = 0.18
        guard dt >= 0 && dt <= pulseDuration else { return 1.0 }
        return 1.0 - 0.18 * sin(.pi * dt / pulseDuration)
    }

    /// Computes instantaneous camera motion vector (dx, dy, dScale) for subtle directional motion blur.
    public static func cameraMotionDelta(
        at time: TimeInterval,
        segments: [ZoomSegment],
        enabled: Bool,
        events: [CursorEvent] = []
    ) -> (dx: Double, dy: Double, dScale: Double) {
        let dt = 1.0 / 60.0
        let prev = cameraState(at: max(0, time - dt), segments: segments, enabled: enabled, events: events)
        let curr = cameraState(at: time, segments: segments, enabled: enabled, events: events)
        return (curr.focusX - prev.focusX, curr.focusY - prev.focusY, abs(curr.scale - prev.scale))
    }

    /// Returns the earliest timestamp in `[start, end)` where the cursor moves away from its position at `start`.
    /// Falls back to `start` if no cursor events are provided or the cursor is already moving at `start`.
    private static func firstCursorMoveTime(
        from start: TimeInterval,
        to end: TimeInterval,
        events: [CursorEvent]
    ) -> TimeInterval {
        guard !events.isEmpty, end - start > 0.05 else { return start }
        let idx = firstEvent(atOrAfter: start, in: events)
        let refEvent = idx > 0 ? events[idx - 1] : (idx < events.count ? events[idx] : nil)
        guard let ref = refEvent else { return start }
        let maxStart = end - 0.05
        for e in events[idx...] {
            if e.timestamp > maxStart { break }
            if e.kind == .shortcut { continue }
            if hypot(e.normalizedX - ref.normalizedX, e.normalizedY - ref.normalizedY) > 0.004 {
                return max(start, e.timestamp)
            }
        }
        return start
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
