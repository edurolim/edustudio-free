import AVFoundation
import CoreImage

final class Instruction: NSObject, AVVideoCompositionInstructionProtocol {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    let renderer: Renderer
    let screenTrack: CMPersistentTrackID
    let cameraTrack: CMPersistentTrackID?

    init(timeRange: CMTimeRange, renderer: Renderer, screenTrack: CMPersistentTrackID,
         cameraTrack: CMPersistentTrackID?) {
        self.timeRange = timeRange
        self.renderer = renderer
        self.screenTrack = screenTrack
        self.cameraTrack = cameraTrack
        var ids = [NSNumber(value: screenTrack)]
        if let cameraTrack = cameraTrack { ids.append(NSNumber(value: cameraTrack)) }
        self.requiredSourceTrackIDs = ids
    }
}

/// Used by both the preview player and the exporter, so what you see is what you get.
final class Compositor: NSObject, AVVideoCompositing {
    private static let context = CIContext(options: [.cacheIntermediates: false])
    private let queue = DispatchQueue(label: "edustudio.compositor", qos: .userInteractive)

    var sourcePixelBufferAttributes: [String: Any]? {
        [kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_32BGRA]]
    }
    var requiredPixelBufferAttributesForRenderContext: [String: Any] {
        [kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_32BGRA]]
    }

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        queue.async {
            guard let instruction = request.videoCompositionInstruction as? Instruction,
                  let output = request.renderContext.newPixelBuffer() else {
                request.finish(with: AppError("Falha ao renderizar o quadro"))
                return
            }
            autoreleasepool {
                let t = instruction.renderer.project.sourceTime(request.compositionTime.seconds)
                let screen = request.sourceFrame(byTrackID: instruction.screenTrack).map { CIImage(cvPixelBuffer: $0) }
                let camera = instruction.cameraTrack
                    .flatMap { request.sourceFrame(byTrackID: $0) }
                    .map { CIImage(cvPixelBuffer: $0) }
                let renderer = instruction.renderer
                let blank = CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: renderer.sourceSize))
                let image = renderer.frame(at: t, screen: screen ?? blank, camera: camera)
                Compositor.context.render(image, to: output)
                request.finish(withComposedVideoFrame: output)
            }
        }
    }
}

/// The cut timeline of a project, ready to play or export.
struct Timeline {
    let composition: AVMutableComposition
    let audioMix: AVMutableAudioMix
    let sourceSize: CGSize
    private let screenTrack: CMPersistentTrackID
    private let cameraTrack: CMPersistentTrackID?
    private let micTrack: AVMutableCompositionTrack?
    private let systemTrack: AVMutableCompositionTrack?

    static func build(project: Project, folder: URL) async throws -> Timeline {
        let composition = AVMutableComposition()
        let clips = project.segments

        // Places the parts of a file that fall inside the clips. `offset` is when the file starts.
        func add(_ file: String?, _ type: AVMediaType, offset: Double) async throws -> (AVMutableCompositionTrack, CGSize)? {
            guard let file = file else { return nil }
            let asset = AVURLAsset(url: folder.appendingPathComponent(file),
                                   options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            guard let source = try await asset.loadTracks(withMediaType: type).first else { return nil }
            let range = try await source.load(.timeRange)
            let fileStart = time(offset)
            let fileEnd = fileStart + range.duration
            var track: AVMutableCompositionTrack?
            var cursor = CMTime.zero
            for clip in clips {
                let clipStart = time(clip.start)
                let clipEnd = time(clip.end)
                let from = CMTimeMaximum(clipStart, fileStart)
                let to = CMTimeMinimum(clipEnd, fileEnd)
                if (to - from).seconds > 0.02 {
                    if track == nil {
                        track = composition.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid)
                    }
                    try track?.insertTimeRange(CMTimeRange(start: range.start + (from - fileStart), duration: to - from),
                                               of: source, at: cursor + (from - clipStart))
                }
                cursor = cursor + (clipEnd - clipStart)
            }
            guard let result = track else { return nil }
            let size = type == .video ? try await source.load(.naturalSize) : .zero
            return (result, size)
        }

        guard let screen = try await add(project.screenFile, .video, offset: 0) else {
            throw AppError("Não consegui abrir o vídeo da tela")
        }
        let camera = try await add(project.cameraFile, .video, offset: project.cameraOffset)
        let mic = try await add(project.micFile, .audio, offset: project.micOffset)
        let system = try await add(project.systemAudioFile, .audio, offset: project.systemAudioOffset)

        var sourceSize = screen.1
        if let crop = project.crop, crop.count == 4 {
            sourceSize = CGSize(width: sourceSize.width * crop[2], height: sourceSize.height * crop[3])
        }

        return Timeline(composition: composition, audioMix: AVMutableAudioMix(), sourceSize: sourceSize,
                        screenTrack: screen.0.trackID, cameraTrack: camera?.0.trackID,
                        micTrack: mic?.0, systemTrack: system?.0)
    }

    func videoComposition(project: Project, size: CGSize, fps: Int) -> AVMutableVideoComposition {
        let video = AVMutableVideoComposition()
        video.customVideoCompositorClass = Compositor.self
        video.renderSize = size
        video.frameDuration = CMTime(value: 1, timescale: CMTimeScale(fps))
        let renderer = Renderer(project: project, sourceSize: sourceSize, size: size)
        video.instructions = [Instruction(timeRange: CMTimeRange(start: .zero, duration: composition.duration),
                                          renderer: renderer, screenTrack: screenTrack,
                                          cameraTrack: cameraTrack)]
        return video
    }

    func mix(style: Style) -> AVAudioMix {
        var parameters: [AVMutableAudioMixInputParameters] = []
        for (track, muted) in [(micTrack, style.muteMicrophone), (systemTrack, style.muteSystemAudio)] {
            guard let track = track else { continue }
            let p = AVMutableAudioMixInputParameters(track: track)
            p.setVolume(muted ? 0 : 1, at: .zero)
            parameters.append(p)
        }
        let mix = AVMutableAudioMix()
        mix.inputParameters = parameters
        return mix
    }
}

func time(_ seconds: Double) -> CMTime {
    CMTime(seconds: seconds, preferredTimescale: 60000)
}
