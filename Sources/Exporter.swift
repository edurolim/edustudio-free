import AVFoundation
import ImageIO
import UniformTypeIdentifiers

enum ExportFormat: String, CaseIterable { case mp4 = "MP4", gif = "GIF" }

struct ExportSettings {
    var format: ExportFormat = .mp4
    var height = 1080
    var fps = 60
    /// Bits per pixel per frame.
    var quality = 0.1
}

enum Exporter {
    static func export(project: Project, folder: URL, to url: URL, settings: ExportSettings,
                       progress: @escaping (Double) -> Void) async throws {
        let timeline = try await Timeline.build(project: project, folder: folder)
        try? FileManager.default.removeItem(at: url)
        switch settings.format {
        case .mp4:
            try await mp4(timeline: timeline, project: project, to: url, settings: settings, progress: progress)
        case .gif:
            try await gif(timeline: timeline, project: project, to: url, settings: settings, progress: progress)
        }
    }

    private static func mp4(timeline: Timeline, project: Project, to url: URL, settings: ExportSettings,
                            progress: @escaping (Double) -> Void) async throws {
        let size = Renderer.outputSize(style: project.style, source: timeline.sourceSize, height: settings.height)
        let duration = timeline.composition.duration.seconds
        let reader = try AVAssetReader(asset: timeline.composition)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)

        let videoOutput = AVAssetReaderVideoCompositionOutput(
            videoTracks: try await timeline.composition.loadTracks(withMediaType: .video),
            videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        videoOutput.videoComposition = timeline.videoComposition(project: project, size: size, fps: settings.fps)
        reader.add(videoOutput)
        let bitrate = Int(Double(size.width * size.height) * Double(settings.fps) * settings.quality)
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ],
        ])
        videoInput.expectsMediaDataInRealTime = false
        writer.add(videoInput)

        var pipes: [(AVAssetReaderOutput, AVAssetWriterInput, Bool)] = [(videoOutput, videoInput, true)]
        let audioTracks = try await timeline.composition.loadTracks(withMediaType: .audio)
        if !audioTracks.isEmpty {
            let audioOutput = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: nil)
            audioOutput.audioMix = timeline.mix(style: project.style)
            reader.add(audioOutput)
            let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48000,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 192000,
            ])
            audioInput.expectsMediaDataInRealTime = false
            writer.add(audioInput)
            pipes.append((audioOutput, audioInput, false))
        }

        guard reader.startReading() else { throw reader.error ?? AppError("Não consegui ler o projeto") }
        guard writer.startWriting() else { throw writer.error ?? AppError("Não consegui criar o arquivo") }
        writer.startSession(atSourceTime: .zero)

        await withTaskGroup(of: Void.self) { group in
            for (index, pipe) in pipes.enumerated() {
                group.addTask {
                    let (output, input, isVideo) = pipe
                    let queue = DispatchQueue(label: "edustudio.export.\(index)")
                    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                        var finished = false
                        input.requestMediaDataWhenReady(on: queue) {
                            while !finished && input.isReadyForMoreMediaData {
                                if let sample = output.copyNextSampleBuffer(), input.append(sample) {
                                    if isVideo {
                                        progress(min(1, CMSampleBufferGetPresentationTimeStamp(sample).seconds / duration))
                                    }
                                } else {
                                    finished = true
                                    input.markAsFinished()
                                    done.resume()
                                }
                            }
                        }
                    }
                }
            }
        }

        if reader.status == .failed {
            writer.cancelWriting()
            throw reader.error ?? AppError("A exportação falhou na leitura")
        }
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? AppError("A exportação falhou") }
    }

    private static func gif(timeline: Timeline, project: Project, to url: URL, settings: ExportSettings,
                            progress: @escaping (Double) -> Void) async throws {
        let fps = min(settings.fps, 15)
        let size = Renderer.outputSize(style: project.style, source: timeline.sourceSize, height: min(settings.height, 720))
        let generator = AVAssetImageGenerator(asset: timeline.composition)
        generator.videoComposition = timeline.videoComposition(project: project, size: size, fps: fps)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let count = max(1, Int(timeline.composition.duration.seconds * Double(fps)))
        guard let file = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, count, nil) else {
            throw AppError("Não consegui criar o GIF")
        }
        CGImageDestinationSetProperties(file, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        let frame = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 1.0 / Double(fps)]] as CFDictionary
        for i in 0..<count {
            let image = try generator.copyCGImage(at: time(Double(i) / Double(fps)), actualTime: nil)
            CGImageDestinationAddImage(file, image, frame)
            progress(Double(i + 1) / Double(count))
        }
        if !CGImageDestinationFinalize(file) { throw AppError("Não consegui salvar o GIF") }
    }
}
