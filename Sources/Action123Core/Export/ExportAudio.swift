import AVFoundation
import Foundation

enum ExportAudio {
    /// Retime and mix the recorded sources, then mux them without re-encoding video.
    static func mux(
        tracks: [AVAssetTrack],
        videoURL: URL,
        destination: URL,
        fileType: AVFileType,
        playback: EditedPlayback
    ) async throws -> Bool {
        let videoAsset = AVURLAsset(url: videoURL)
        guard let videoTrack = try await videoAsset.loadTracks(withMediaType: .video).first else {
            throw ExportError.noVideoTrack
        }
        let videoRange = try await videoTrack.load(.timeRange)
        let scale: CMTimeScale = 48_000
        let speed = playback.speed
        let mix = AVMutableComposition()
        var parameters: [AVAudioMixInputParameters] = []
        for track in tracks {
            let available = try await track.load(.timeRange)
            let pieces = playback.spans.compactMap { span -> (CMTimeRange, CMTime)? in
                let start = CMTime(seconds: span.start, preferredTimescale: scale)
                let selection = CMTimeRange(start: start, end: CMTime(seconds: span.end, preferredTimescale: scale))
                let source = selection.intersection(available)
                guard source.isValid, source.duration > .zero else { return nil }
                let offset = span.outputStart + (source.start.seconds - span.start) / speed
                return (source, CMTime(seconds: offset, preferredTimescale: scale))
            }
            guard !pieces.isEmpty else { continue }
            guard let layer = mix.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw ExportError.writerFailed("Cannot create an audio mix track.")
            }
            for (source, offset) in pieces {
                try layer.insertTimeRange(source, of: track, at: offset)
                if speed != 1 {
                    layer.scaleTimeRange(CMTimeRange(start: offset, duration: source.duration),
                                         toDuration: CMTimeMultiplyByFloat64(source.duration, multiplier: 1 / speed))
                }
            }
            let inputParameters = AVMutableAudioMixInputParameters(track: layer)
            inputParameters.audioTimePitchAlgorithm = .varispeed
            inputParameters.setVolume(1 / Float(tracks.count), at: .zero)
            parameters.append(inputParameters)

        }
        guard !mix.tracks.isEmpty else { return false }

        let format = try await videoTrack.load(.formatDescriptions).first
        let writer = try AVAssetWriter(outputURL: destination, fileType: fileType)
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: format)
        let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 192_000
        ])
        guard writer.canAdd(videoInput), writer.canAdd(audioInput) else {
            throw ExportError.writerFailed("Cannot configure movie tracks.")
        }
        writer.add(videoInput)
        writer.add(audioInput)

        let videoReader = try AVAssetReader(asset: videoAsset)
        let videoOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: nil)
        videoOutput.alwaysCopiesSampleData = false
        let audioReader = try AVAssetReader(asset: mix)
        let audioOutput = AVAssetReaderAudioMixOutput(audioTracks: mix.tracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false
        ])
        let audioMix = AVMutableAudioMix()
        audioMix.inputParameters = parameters
        audioOutput.audioMix = audioMix
        guard videoReader.canAdd(videoOutput), audioReader.canAdd(audioOutput) else {
            throw ExportError.writerFailed("Cannot read the tracks for the movie.")
        }
        videoReader.add(videoOutput)
        audioReader.add(audioOutput)
        audioReader.timeRange = CMTimeRange(start: .zero, duration: videoRange.duration)
        defer {
            if videoReader.status == .reading { videoReader.cancelReading() }
            if audioReader.status == .reading { audioReader.cancelReading() }
            if writer.status == .writing { writer.cancelWriting() }
        }
        guard videoReader.startReading(), audioReader.startReading(), writer.startWriting() else {
            throw ExportError.writerFailed(
                audioReader.error?.localizedDescription ?? videoReader.error?.localizedDescription ??
                writer.error?.localizedDescription ?? "Cannot start the movie audio mix."
            )
        }
        writer.startSession(atSourceTime: .zero)

        func appendNext(_ output: AVAssetReaderOutput, reader: AVAssetReader, input: AVAssetWriterInput) throws -> Bool {
            guard let sample = output.copyNextSampleBuffer() else {
                if reader.status == .failed {
                    throw ExportError.writerFailed(reader.error?.localizedDescription ?? "Cannot read the next sample.")
                }
                input.markAsFinished()
                return false
            }
            guard input.append(sample) else {
                throw ExportError.writerFailed(writer.error?.localizedDescription ?? "Cannot write the next sample.")
            }
            return true
        }

        var videoRemaining = true
        var audioRemaining = true
        while videoRemaining || audioRemaining {
            try Task.checkCancellation()
            guard writer.status == .writing else {
                throw ExportError.writerFailed(writer.error?.localizedDescription ?? "movie writer stopped.")
            }
            let canWriteVideo = videoRemaining && videoInput.isReadyForMoreMediaData
            let canWriteAudio = audioRemaining && audioInput.isReadyForMoreMediaData
            if canWriteVideo {
                videoRemaining = try appendNext(videoOutput, reader: videoReader, input: videoInput)
            }
            if canWriteAudio {
                audioRemaining = try appendNext(audioOutput, reader: audioReader, input: audioInput)
            }
            if !canWriteVideo && !canWriteAudio {
                try await Task.sleep(for: .milliseconds(2))
            }
        }
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw ExportError.writerFailed(writer.error?.localizedDescription ?? "Cannot finish writing the movie.")
        }
        return true
    }
}
