import Action123Core
import AppKit
import ScreenCaptureKit

/// Presents a full-screen translucent overlay on the selected display so the user can drag-select a recording zone.
@MainActor
public final class RegionSelectorOverlay {
    private var window: NSWindow?
    private var keyMonitor: Any?

    public init() {}

    /// Returns a `CGRect` in top-left display-point coordinates suitable for `SCStreamConfiguration.sourceRect`, or `nil` if cancelled.
    public func selectRegion(for display: SCDisplay) async -> CGRect? {
        let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == display.displayID
        }) ?? NSScreen.main

        guard let screen else { return nil }

        return await withCheckedContinuation { continuation in
            let overlayWindow = NSWindow(
                contentRect: screen.frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            overlayWindow.level = .screenSaver
            overlayWindow.isOpaque = false
            overlayWindow.backgroundColor = .clear
            overlayWindow.hasShadow = false
            overlayWindow.ignoresMouseEvents = false
            overlayWindow.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

            var resumed = false
            @MainActor
            func finish(_ rect: CGRect?) {
                guard !resumed else { return }
                resumed = true
                if let monitor = self.keyMonitor {
                    NSEvent.removeMonitor(monitor)
                    self.keyMonitor = nil
                }
                self.window?.orderOut(nil)
                self.window = nil
                NSCursor.arrow.set()
                continuation.resume(returning: rect)
            }

            let view = RegionSelectionView(frame: CGRect(origin: .zero, size: screen.frame.size)) { selectedBottomLeftRect in
                Task { @MainActor in
                    guard let rect = selectedBottomLeftRect, rect.width >= 32, rect.height >= 32 else {
                        finish(nil)
                        return
                    }
                    // Convert bottom-left view coordinates to top-left display-point coordinates
                    let topLeftRect = CGRect(
                        x: rect.minX,
                        y: screen.frame.height - rect.maxY,
                        width: rect.width,
                        height: rect.height
                    ).integral
                    finish(topLeftRect)
                }
            }

            overlayWindow.contentView = view
            self.window = overlayWindow

            self.keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                if event.keyCode == 53 { // Escape
                    Task { @MainActor in
                        finish(nil)
                    }
                    return nil
                }
                return event
            }

            NSCursor.crosshair.set()
            overlayWindow.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

private final class RegionSelectionView: NSView {
    private var startPoint: CGPoint?
    private var currentRect: CGRect?
    private let onComplete: (CGRect?) -> Void

    init(frame: CGRect, onComplete: @escaping (CGRect?) -> Void) {
        self.onComplete = onComplete
        super.init(frame: frame)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func mouseDown(with event: NSEvent) {
        startPoint = convert(event.locationInWindow, from: nil)
        currentRect = nil
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = startPoint else { return }
        let cur = convert(event.locationInWindow, from: nil)
        currentRect = CGRect(
            x: min(start.x, cur.x),
            y: min(start.y, cur.y),
            width: abs(cur.x - start.x),
            height: abs(cur.y - start.y)
        )
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        onComplete(currentRect)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.38).setFill()
        bounds.fill()

        if let rect = currentRect, rect.width > 2, rect.height > 2 {
            NSColor.clear.setFill()
            rect.fill(using: .copy)

            let border = NSBezierPath(rect: rect)
            border.lineWidth = 2.0
            NSColor.white.setStroke()
            border.stroke()

            let label = "\(Int(rect.width)) × \(Int(rect.height))"
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
                .foregroundColor: NSColor.white
            ]
            let textSize = label.size(withAttributes: attrs)
            let badgeRect = CGRect(
                x: rect.minX + 6,
                y: max(6, rect.minY - textSize.height - 10),
                width: textSize.width + 14,
                height: textSize.height + 6
            )
            NSColor.black.withAlphaComponent(0.75).setFill()
            NSBezierPath(roundedRect: badgeRect, xRadius: 6, yRadius: 6).fill()
            label.draw(at: CGPoint(x: badgeRect.minX + 7, y: badgeRect.minY + 3), withAttributes: attrs)
        } else {
            let hint = "Drag to select recording zone · Esc to cancel"
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 14, weight: .medium),
                .foregroundColor: NSColor.white
            ]
            let size = hint.size(withAttributes: attrs)
            let pill = CGRect(
                x: (bounds.width - size.width - 28) * 0.5,
                y: bounds.height - 90,
                width: size.width + 28,
                height: size.height + 14
            )
            NSColor.black.withAlphaComponent(0.75).setFill()
            NSBezierPath(roundedRect: pill, xRadius: 12, yRadius: 12).fill()
            hint.draw(at: CGPoint(x: pill.minX + 14, y: pill.minY + 7), withAttributes: attrs)
        }
    }
}
