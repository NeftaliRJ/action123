import Foundation
import UniformTypeIdentifiers

public enum RecordingProject {
    public static let contentType = UTType(exportedAs: "com.action123.recording-project", conformingTo: .package)

    private struct Manifest: Codable {
        let version: Int
        let session: RecordingSession
    }

    public static func save(_ session: RecordingSession, to destination: URL) throws {
        let files = FileManager.default
        let staging = destination.deletingLastPathComponent()
            .appendingPathComponent(".action123-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: staging) }

        try files.copyItem(at: session.rawVideoURL, to: video(in: staging))
        try files.copyItem(at: session.eventsURL, to: events(in: staging))
        if session.webcamFrames != nil {
            try files.copyItem(at: session.webcamURL, to: staging.appendingPathComponent("recording.webcam"))
        }
        let metadata = session.withMedia(video: URL(string: "action123:recording.mov")!,
                                         events: URL(string: "action123:cursor.json")!)
        let manifest = Manifest(version: 1, session: metadata)
        try JSONEncoder().encode(manifest).write(to: staging.appendingPathComponent("project.json"))
        if files.fileExists(atPath: destination.path) {
            _ = try files.replaceItemAt(destination, withItemAt: staging)
        } else {
            try files.moveItem(at: staging, to: destination)
        }
    }

    public static func open(_ directory: URL) throws -> (RecordingSession, [CursorEvent]) {
        let data = try Data(contentsOf: directory.appendingPathComponent("project.json"))
        let manifest = try JSONDecoder().decode(Manifest.self, from: data)
        let media = video(in: directory)
        let telemetry = events(in: directory)
        guard manifest.version == 1, FileManager.default.isReadableFile(atPath: media.path) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        if manifest.session.webcamFrames != nil,
           !FileManager.default.isReadableFile(atPath: directory.appendingPathComponent("recording.webcam").path) {
            throw CocoaError(.fileReadCorruptFile)
        }
        let decodedEvents = try JSONDecoder().decode([CursorEvent].self, from: Data(contentsOf: telemetry))
        return (manifest.session.withMedia(video: media, events: telemetry),
                decodedEvents.sorted { $0.timestamp < $1.timestamp })
    }

    private static func video(in directory: URL) -> URL {
        directory.appendingPathComponent("recording.mov")
    }

    private static func events(in directory: URL) -> URL {
        directory.appendingPathComponent("cursor.json")
    }
}

private extension RecordingSession {
    func withMedia(video: URL, events: URL) -> RecordingSession {
        var copy = RecordingSession(id: id, createdAt: createdAt, rawVideoURL: video, eventsURL: events,
                         duration: duration, captureSize: captureSize, zoomSegments: zoomSegments,
                         style: style, trimStart: trimStart, trimEnd: trimEnd, playbackSpeed: playbackSpeed)
        copy.detectedPauses = detectedPauses
        copy.cutSilence = cutSilence
        copy.sensitiveTextFrames = sensitiveTextFrames
        copy.webcamFrames = webcamFrames
        return copy
    }
}
