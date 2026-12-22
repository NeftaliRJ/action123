import AVFoundation

public enum SilenceDetector {
    public enum ScanError: LocalizedError {
        case noAudio, decode
        public var errorDescription: String? {
            switch self {
            case .noAudio: return "This recording has no audio track to analyze."
            case .decode: return "The audio track could not be decoded."
            }
        }
    }

    // A bin is active if any recorded source exceeds -42 dBFS RMS.
    public static func scan(_ session: RecordingSession) async throws -> [PauseRange] {
        let asset = AVURLAsset(url: session.rawVideoURL)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else { throw ScanError.noAudio }
        let rate = 16_000
        let binDuration = 0.05
        let binSize = 800
        var active = Array(repeating: false, count: Int(ceil(session.duration / binDuration)))
        for track in tracks {
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate,
                AVLinearPCMIsFloatKey: true, AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false
            ])
            reader.add(output)
            guard reader.startReading() else { throw reader.error ?? ScanError.decode }
            defer { if reader.status == .reading { reader.cancelReading() } }
            var energy = Array(repeating: 0.0, count: active.count)
            var counts = Array(repeating: 0, count: active.count)
            while let sample = output.copyNextSampleBuffer() {
                try Task.checkCancellation()
                guard let block = sample.dataBuffer, let format = sample.formatDescription,
                      let description = CMAudioFormatDescriptionGetStreamBasicDescription(format) else { throw ScanError.decode }
                let channels = Int(description.pointee.mChannelsPerFrame)
                guard channels > 0 else { throw ScanError.decode }
                let length = CMBlockBufferGetDataLength(block)
                var pcm = [Float](repeating: 0, count: length / 4)
                guard length > 0, length % (4 * channels) == 0,
                      pcm.withUnsafeMutableBytes({ CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!) }) == noErr else { throw ScanError.decode }
                let first = Int((sample.presentationTimeStamp.seconds * Double(rate)).rounded())
                for frame in 0..<(pcm.count / channels) {
                    let index = (first + frame) / binSize
                    guard active.indices.contains(index) else { continue }
                    for channel in 0..<channels {
                        let value = Double(pcm[frame * channels + channel])
                        energy[index] += value * value
                    }
                    counts[index] += channels
                }
            }
            guard reader.status == .completed else { throw reader.error ?? ScanError.decode }
            for i in active.indices where counts[i] > 0 {
                if energy[i] / Double(counts[i]) >= 0.0000631 { active[i] = true }
            }
        }
        var pauses: [PauseRange] = []
        var i = 0
        while i < active.count {
            if active[i] { i += 1; continue }
            let start = Double(i) * binDuration
            while i < active.count && !active[i] { i += 1 }
            let end = min(session.duration, Double(i) * binDuration)
            if end - start >= 1 {
                pauses.append(PauseRange(start: start + 0.15, end: end - 0.15))
            }
        }
        return pauses
    }
}
