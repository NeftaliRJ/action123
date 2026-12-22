import Foundation
import AppKit
import CoreMedia
import CoreGraphics

/// Captures cursor movement and click events normalized to the target capture frame.
@MainActor
public final class CursorTracker {
    private var events: [CursorEvent] = []
    private var startTime: TimeInterval?
    private var windowID: CGWindowID?
    private var lastBoundsUpdate: TimeInterval = -.infinity
    private var captureRect: CGRect = .zero
    private var globalMonitor: Any?
    private var sampleTimer: Timer?
    private var keyboardTap: CFMachPort?
    private var keyboardSource: CFRunLoopSource?

    public init() {}

    /// Starts tracking cursor coordinates and clicks within `captureRect` (AppKit screen coordinates, origin bottom-left).
    @discardableResult
    public func start(captureRect: CGRect, windowID: CGWindowID? = nil) -> TimeInterval {
        stop()
        self.events = []
        self.captureRect = captureRect
        self.windowID = windowID
        self.lastBoundsUpdate = -.infinity
        let start = CMClockGetTime(CMClockGetHostTimeClock()).seconds
        self.startTime = start

        // High-frequency position sampling (60 Hz) for smooth cursor interpolation.
        sampleTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.recordCurrentPosition(kind: .move)
            }
        }

        // Global click monitor to detect intentional user focus points for auto-zoom.
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            let kind: CursorEvent.Kind = event.type == .rightMouseDown ? .rightClick : .leftClick
            Task { @MainActor [weak self] in
                self?.recordCurrentPosition(kind: kind)
            }
        }
        return start
    }

    func startShortcutMonitoring() -> Bool {
        guard CGPreflightListenEventAccess() || CGRequestListenEventAccess() else { return false }
        let mask = CGEventMask(1) << CGEventType.keyDown.rawValue
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly, eventsOfInterest: mask,
            callback: { _, type, event, context in
                if let context {
                    let tracker = Unmanaged<CursorTracker>.fromOpaque(context).takeUnretainedValue()
                    MainActor.assumeIsolated {
                        if type == .keyDown {
                            tracker.recordShortcut(event)
                        } else if let tap = tracker.keyboardTap {
                            CGEvent.tapEnable(tap: tap, enable: true)
                        }
                    }
                }
                return Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()
        ), let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else { return false }
        keyboardTap = tap
        keyboardSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    private func recordShortcut(_ event: CGEvent) {
        let flags = event.flags
        guard let startTime, flags.contains(.maskCommand) || flags.contains(.maskControl),
              event.getIntegerValueField(.keyboardEventAutorepeat) == 0 else { return }
        let keycode = event.getIntegerValueField(.keyboardEventKeycode)
        let specialKeys: [Int64: String] = [
            36: "Return", 48: "Tab", 49: "Space", 51: "Delete", 53: "Esc", 117: "Forward Delete",
            123: "←", 124: "→", 125: "↓", 126: "↑"
        ]
        let label: String
        if let special = specialKeys[keycode] {
            label = special
        } else if let key = NSEvent(cgEvent: event)?.charactersIgnoringModifiers,
                  key.count == 1, key.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) {
            label = key.uppercased()
        } else {
            return
        }
        var parts: [String] = []
        if flags.contains(.maskControl) { parts.append("⌃") }
        if flags.contains(.maskAlternate) { parts.append("⌥") }
        if flags.contains(.maskShift) { parts.append("⇧") }
        if flags.contains(.maskCommand) { parts.append("⌘") }
        parts.append(label)
        let time = CMClockGetTime(CMClockGetHostTimeClock()).seconds - startTime
        events.append(CursorEvent(timestamp: time, normalizedX: 0, normalizedY: 0, kind: .shortcut,
                                  shortcutLabel: parts.joined(separator: " ")))
    }

    /// Stops tracking and returns the recorded events.
    @discardableResult
    public func stop() -> [CursorEvent] {
        sampleTimer?.invalidate()
        sampleTimer = nil

        if let monitor = globalMonitor {
            NSEvent.removeMonitor(monitor)
            globalMonitor = nil
        }

        if let source = keyboardSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            keyboardSource = nil
        }
        if let tap = keyboardTap {
            CFMachPortInvalidate(tap)
            keyboardTap = nil
        }

        let captured = events
        startTime = nil
        return captured
    }

    private func recordCurrentPosition(kind: CursorEvent.Kind) {
        guard let startTime else { return }
        let now = CMClockGetTime(CMClockGetHostTimeClock()).seconds
        if let windowID, now - lastBoundsUpdate >= 0.1 || kind != .move {
            lastBoundsUpdate = now
            let descriptions = CGWindowListCopyWindowInfo(.optionIncludingWindow, windowID) as? [[String: Any]]
            if let bounds = descriptions?.first?[kCGWindowBounds as String] as? [String: Any],
               let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary),
               let primaryScreen = NSScreen.screens.first {
                captureRect = CGRect(x: rect.minX, y: primaryScreen.frame.maxY - rect.maxY,
                                     width: rect.width, height: rect.height)
            } else {
                captureRect = .zero
            }
        }
        guard captureRect.width > 0, captureRect.height > 0 else { return }

        let mouse = NSEvent.mouseLocation
        let elapsed = now - startTime
        if kind != .move, !captureRect.contains(mouse) { return }

        // Convert AppKit bottom-left origin to top-left normalized [0, 1] space.
        let normX = (mouse.x - captureRect.minX) / captureRect.width
        let normY = 1.0 - ((mouse.y - captureRect.minY) / captureRect.height)

        events.append(
            CursorEvent(
                timestamp: elapsed,
                normalizedX: normX,
                normalizedY: normY,
                kind: kind
            )
        )
    }
}

/// Converts raw click events into smooth, non-jittery auto-zoom segments.
public enum AutoZoomPlanner {
    public static func generateSegments(
        from events: [CursorEvent],
        duration: TimeInterval,
        zoomScale: Double = 1.65
    ) -> [ZoomSegment] {
        let clicks = events.filter { $0.kind == .leftClick }
        guard !clicks.isEmpty, duration > 0.5 else { return [] }

        var segments: [ZoomSegment] = []
        let leadIn: TimeInterval = 0.25
        let holdDuration: TimeInterval = 1.6
        let mergeThreshold: TimeInterval = 1.4

        for click in clicks {
            let start = max(0, click.timestamp - leadIn)
            let end = min(duration, click.timestamp + holdDuration)

            if let lastIndex = segments.indices.last,
               start - segments[lastIndex].endTime < mergeThreshold {
                // Extend existing zoom segment and smoothly shift focus toward the new click.
                segments[lastIndex].endTime = max(segments[lastIndex].endTime, end)
                segments[lastIndex].focusX = (segments[lastIndex].focusX + click.normalizedX) * 0.5
                segments[lastIndex].focusY = (segments[lastIndex].focusY + click.normalizedY) * 0.5
            } else {
                var segment = ZoomSegment(
                        startTime: start,
                        endTime: end,
                        focusX: click.normalizedX,
                        focusY: click.normalizedY,
                        zoomScale: zoomScale
                    )
                segment.followsCursor = true
                segments.append(segment)
            }
        }

        return segments
    }
}
