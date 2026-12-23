import Foundation
import CoreGraphics

/// Pure, deterministic timing & zoom-segment planner for phased demo choreography.
public struct StepChoreographyPlan: Sendable {
    public let startTime: TimeInterval
    public let moveDuration: TimeInterval
    public let delayDuration: TimeInterval
    public let zoomInDuration: TimeInterval
    public let holdDuration: TimeInterval
    public let zoomOutDuration: TimeInterval
    public let totalDuration: TimeInterval
    public let actionTime: TimeInterval
    public let zoomSegment: ZoomSegment?

    public init(
        startTime: TimeInterval,
        moveDuration: TimeInterval,
        delayDuration: TimeInterval,
        zoomInDuration: TimeInterval,
        holdDuration: TimeInterval,
        zoomOutDuration: TimeInterval,
        totalDuration: TimeInterval,
        actionTime: TimeInterval,
        zoomSegment: ZoomSegment?
    ) {
        self.startTime = startTime
        self.moveDuration = moveDuration
        self.delayDuration = delayDuration
        self.zoomInDuration = zoomInDuration
        self.holdDuration = holdDuration
        self.zoomOutDuration = zoomOutDuration
        self.totalDuration = totalDuration
        self.actionTime = actionTime
        self.zoomSegment = zoomSegment
    }
}

public enum DemoChoreographer {
    public static func planSelectorStep(
        startTime: TimeInterval,
        requestedDuration: TimeInterval,
        targetPoint: CGPoint,
        zoomScale: Double?,
        moveDuration: Double,
        zoomDelay: Double,
        zoomInDuration: Double,
        zoomOutDuration: Double,
        holdDuration: Double,
        continuingSameSelector: Bool,
        holdingForNextSameSelector: Bool,
        clickAtEndForNavigation: Bool
    ) -> StepChoreographyPlan {
        let moveDur = continuingSameSelector ? 0.0 : max(moveDuration, 0.0)
        let delayDur = continuingSameSelector ? 0.0 : max(zoomDelay, 0.0)
        let hasZoom = (zoomScale ?? 1.0) > 1.001
        let inDur = (hasZoom && !continuingSameSelector) ? max(zoomInDuration, 0.0) : 0.0
        let outDur = (hasZoom && !holdingForNextSameSelector) ? max(zoomOutDuration, 0.0) : 0.0
        let minHold = max(holdDuration, 0.0)

        let minTotal = moveDur + delayDur + inDur + minHold + outDur
        let total = max(requestedDuration, minTotal)
        let actualHold = total - (moveDur + delayDur + inDur + outDur)

        let actionTime: TimeInterval
        if clickAtEndForNavigation {
            actionTime = startTime + total
        } else {
            actionTime = startTime + moveDur + delayDur + inDur
        }

        let segment: ZoomSegment?
        if hasZoom, let scale = zoomScale, !continuingSameSelector {
            segment = ZoomSegment(
                startTime: startTime + moveDur + delayDur,
                endTime: startTime + total,
                focusX: Double(targetPoint.x),
                focusY: Double(targetPoint.y),
                followsCursor: false,
                zoomScale: scale,
                zoomInDuration: inDur,
                zoomOutDuration: outDur
            )
        } else {
            segment = nil
        }

        return StepChoreographyPlan(
            startTime: startTime,
            moveDuration: moveDur,
            delayDuration: delayDur,
            zoomInDuration: inDur,
            holdDuration: actualHold,
            zoomOutDuration: outDur,
            totalDuration: total,
            actionTime: actionTime,
            zoomSegment: segment
        )
    }
}

/// Builds injected CSS for hiding distracting overlays/modals during web demo capture.
/// Scopes Bootstrap backdrop hiding strictly to `.a123-hidden-backdrop` so other modals opened later keep their dark backdrop.
public enum HideSelectorsCSS {
    public static func build(selectors: [String], hasBootstrapModal: Bool = false) -> String {
        let cleaned = selectors
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return "" }

        var rules = cleaned.map { "\($0) { display: none !important; }" }
        let mentionsModal = hasBootstrapModal || cleaned.contains {
            $0.lowercased().contains("modal")
        }
        if mentionsModal {
            rules.append(".a123-hidden-backdrop { display: none !important; }")
            rules.append("body.a123-restore-scroll { overflow: auto !important; padding-right: 0 !important; }")
        }
        return rules.joined(separator: "\n")
    }
}
