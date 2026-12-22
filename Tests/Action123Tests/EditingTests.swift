import Foundation
import Testing
@testable import Action123Core

@Test func cameraFollowsPointerInsideZoom() {
    var segment = ZoomSegment(startTime: 0, endTime: 4, focusX: 0.5, focusY: 0.5)
    segment.followsCursor = true
    let events = [
        CursorEvent(timestamp: 1, normalizedX: 0.2, normalizedY: 0.3, kind: .move),
        CursorEvent(timestamp: 3, normalizedX: 0.8, normalizedY: 0.7, kind: .move)
    ]
    func camera(_ time: Double) -> MotionEngine.CameraState {
        MotionEngine.cameraState(at: time, segments: [segment], enabled: true, events: events)
    }
    #expect(camera(1).focusX < 0.3)
    #expect(camera(3).focusX > 0.7)
    #expect(camera(4).scale == 1)
    segment.followsCursor = nil
    #expect(camera(3).focusX == 0.5)
}

@Test func silenceCutsRespectTrimAndSpeed() {
    var session = RecordingSession(
        rawVideoURL: URL(fileURLWithPath: "capture.mov"),
        eventsURL: URL(fileURLWithPath: "events.json"),
        duration: 10, captureSize: CGSize(width: 1920, height: 1080),
        zoomSegments: [], trimStart: 1, trimEnd: 9, playbackSpeed: 2
    )
    session.detectedPauses = [PauseRange(start: 3, end: 5)]
    session.cutSilence = true
    let playback = EditedPlayback(session)
    #expect(playback.duration == 3)
    #expect(playback.sourceTime(at: 1) == 5)
    #expect(playback.sourceTime(at: 3) == 9)
    session.cutSilence = false
    #expect(EditedPlayback(session).duration == 4)
}
