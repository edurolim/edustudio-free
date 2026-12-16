import AppKit
import AVFoundation
import ScreenCaptureKit

/// Writes one track to a .mov file, in fragments so a crash does not lose the take.
final class TrackWriter {
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private(set) var firstTime: CMTime?

    init(url: URL, type: AVMediaType, settings: [String: Any]) throws {
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        writer.movieFragmentInterval = CMTime(seconds: 2, preferredTimescale: 600)
        input = AVAssetWriterInput(mediaType: type, outputSettings: settings)
        input.expectsMediaDataInRealTime = true
        writer.add(input)
    }

    func append(_ sample: CMSampleBuffer) {
        let time = CMSampleBufferGetPresentationTimeStamp(sample)
        if firstTime == nil {
            guard writer.startWriting() else { return }
            writer.startSession(atSourceTime: time)
            firstTime = time
        }
        if writer.status == .writing && input.isReadyForMoreMediaData {
            input.append(sample)
        }
    }

    /// Returns false if nothing was recorded.
    func finish() async throws -> Bool {
        guard firstTime != nil else { return false }
        input.markAsFinished()
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? AppError("Falha ao salvar a gravação") }
        return true
    }
}

/// A camera or microphone. The session also feeds the on-screen camera preview.
final class DeviceSource: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    let queue: DispatchQueue
    /// Only touched on `queue`.
    var writer: TrackWriter?

    init(device: AVCaptureDevice, video: Bool) throws {
        queue = DispatchQueue(label: "edustudio.device.\(video ? "camera" : "mic")")
        super.init()
        session.beginConfiguration()
        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else { throw AppError("Não consegui usar \(device.localizedName)") }
        session.addInput(input)
        if video {
            if session.canSetSessionPreset(.hd1920x1080) { session.sessionPreset = .hd1920x1080 }
            let output = AVCaptureVideoDataOutput()
            output.setSampleBufferDelegate(self, queue: queue)
            session.addOutput(output)
        } else {
            let output = AVCaptureAudioDataOutput()
            output.setSampleBufferDelegate(self, queue: queue)
            session.addOutput(output)
        }
        session.commitConfiguration()
        queue.async { self.session.startRunning() }
    }

    func stop() {
        queue.async { self.session.stopRunning() }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let writer = writer else { return }
        // Convert from the session clock to the host clock used by the screen capture.
        var buffer = sample
        if let clock = session.synchronizationClock {
            let host = CMClockGetHostTimeClock()
            var timing = CMSampleTimingInfo()
            CMSampleBufferGetSampleTimingInfo(sample, at: 0, timingInfoOut: &timing)
            timing.presentationTimeStamp = CMSyncConvertTime(timing.presentationTimeStamp, from: clock, to: host)
            timing.decodeTimeStamp = .invalid
            var copy: CMSampleBuffer?
            CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: sample, sampleTimingEntryCount: 1,
                                                  sampleTimingArray: &timing, sampleBufferOut: &copy)
            if let copy = copy { buffer = copy }
        }
        writer.append(buffer)
    }
}

enum CaptureTarget {
    case display(CGDirectDisplayID)
    case window(CGWindowID)
    /// Rectangle in points relative to the display, origin top-left.
    case area(CGDirectDisplayID, CGRect)
}

struct RecordingOptions {
    var target: CaptureTarget
    var systemAudio = false
    var hideDesktopIcons = true
}

/// Samples the mouse 120 times per second. Positions are global, origin top-left.
private final class MouseTracker {
    private var timer: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "edustudio.mouse", qos: .userInteractive)
    private var moves: [(time: Double, point: CGPoint)] = []
    private var clicks: [(down: Double, up: Double, point: CGPoint)] = []
    private var pressed: (time: Double, point: CGPoint)?

    func start() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 1.0 / 120)
        timer.setEventHandler { [weak self] in self?.sample() }
        timer.resume()
        self.timer = timer
    }

    private func sample() {
        guard let point = CGEvent(source: nil)?.location else { return }
        let now = CACurrentMediaTime()
        if moves.last?.point != point { moves.append((now, point)) }
        let down = CGEventSource.buttonState(.combinedSessionState, button: .left)
            || CGEventSource.buttonState(.combinedSessionState, button: .right)
        if down && pressed == nil {
            pressed = (now, point)
        } else if !down, let p = pressed {
            clicks.append((p.time, now, p.point))
            pressed = nil
        }
    }

    func stop(origin: Double, area: CGRect) -> ([MouseSample], [Click]) {
        timer?.cancel()
        return queue.sync {
            func x(_ p: CGPoint) -> Double { Double((p.x - area.minX) / area.width) }
            func y(_ p: CGPoint) -> Double { Double((p.y - area.minY) / area.height) }
            let samples = moves.map { MouseSample(t: $0.time - origin, x: x($0.point), y: y($0.point)) }
            let presses = clicks
                .filter { area.contains($0.point) }
                .map { Click(down: $0.down - origin, up: $0.up - origin, x: x($0.point), y: y($0.point)) }
                .filter { $0.down >= 0 }
            return (samples, presses)
        }
    }
}

final class Recorder: NSObject, SCStreamOutput, SCStreamDelegate {
    private var stream: SCStream?
    private let screenQueue = DispatchQueue(label: "edustudio.screen", qos: .userInteractive)
    private let audioQueue = DispatchQueue(label: "edustudio.systemaudio")
    private var screenWriter: TrackWriter?
    private var systemWriter: TrackWriter?
    private var lastFrame: CMSampleBuffer?
    private let tracker = MouseTracker()
    private var camera: DeviceSource?
    private var microphone: DeviceSource?
    private var cameraWriter: TrackWriter?
    private var micWriter: TrackWriter?
    private var area = CGRect.zero
    /// Window recordings only: where the picture is inside the video frame, in pixels.
    private var content: CGRect?
    private var measuredAt = 0.0
    private var measureContent = false
    private var frameSize = CGSize.zero
    private var pixelScale: CGFloat = 2
    private(set) var folder = URL(fileURLWithPath: "/")
    var onFailure: ((Error) -> Void)?

    func start(options: RecordingOptions, camera: DeviceSource?, microphone: DeviceSource?) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let hidden = content.windows.filter { window in
            if window.owningApplication?.processID == ownPID { return true }
            // Finder windows below the normal level are the desktop icons.
            return options.hideDesktopIcons && window.owningApplication?.bundleIdentifier == "com.apple.finder"
                && window.windowLayer < 0
        }

        func display(_ id: CGDirectDisplayID) throws -> SCDisplay {
            guard let d = content.displays.first(where: { $0.displayID == id }) else { throw AppError("Tela não encontrada") }
            return d
        }

        let config = SCStreamConfiguration()
        let filter: SCContentFilter
        var scale: CGFloat = 2
        switch options.target {
        case .display(let id):
            filter = SCContentFilter(display: try display(id), excludingWindows: hidden)
            area = CGDisplayBounds(id)
            scale = Recorder.scale(of: id)
        case .window(let id):
            guard let window = content.windows.first(where: { $0.windowID == id }) else {
                throw AppError("Janela não encontrada")
            }
            filter = SCContentFilter(desktopIndependentWindow: window)
            area = window.frame
            // The window may be on another monitor, with another scale.
            let home = content.displays.max { a, b in
                Recorder.overlap(a.displayID, window.frame) < Recorder.overlap(b.displayID, window.frame)
            }?.displayID ?? CGMainDisplayID()
            scale = Recorder.scale(of: home)
            // Toolbars attached to the window are captured too, so leave room for them.
            let room = CGDisplayBounds(home).size
            frameSize = CGSize(width: max(room.width, window.frame.width) * scale,
                               height: max(room.height, window.frame.height) * scale)
            measureContent = true
        case .area(let id, let rect):
            filter = SCContentFilter(display: try display(id), excludingWindows: hidden)
            config.sourceRect = rect
            area = rect.offsetBy(dx: CGDisplayBounds(id).minX, dy: CGDisplayBounds(id).minY)
            scale = Recorder.scale(of: id)
        }

        if !measureContent { frameSize = CGSize(width: area.width * scale, height: area.height * scale) }
        pixelScale = scale
        let width = (Int(frameSize.width) / 2) * 2
        let height = (Int(frameSize.height) / 2) * 2
        frameSize = CGSize(width: width, height: height)
        config.width = width
        config.height = height
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.showsCursor = false // the editor draws its own, smoothed
        config.queueDepth = 6
        if options.systemAudio {
            config.capturesAudio = true
            config.excludesCurrentProcessAudio = true
            config.sampleRate = 48000
            config.channelCount = 2
        }

        let stamp = DateFormatter()
        stamp.dateFormat = "yyyy-MM-dd HH.mm.ss"
        folder = Project.libraryFolder.appendingPathComponent("Gravação \(stamp.string(from: Date()))", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        // H.264 tops out around 4096 pixels wide.
        let codec: AVVideoCodecType = max(width, height) > 4096 ? .hevc : .h264
        screenWriter = try TrackWriter(url: folder.appendingPathComponent("screen.mov"), type: .video, settings: [
            AVVideoCodecKey: codec,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: Int(Double(width * height) * 60 * 0.12),
                AVVideoMaxKeyFrameIntervalKey: 120,
                AVVideoExpectedSourceFrameRateKey: 60,
            ] as [String: Any],
        ])
        if options.systemAudio {
            systemWriter = try TrackWriter(url: folder.appendingPathComponent("system.mov"), type: .audio,
                                           settings: Recorder.aac(channels: 2))
        }

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: screenQueue)
        if options.systemAudio {
            try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)
        }

        self.camera = camera
        self.microphone = microphone
        if let camera = camera {
            let dimensions = camera.session.inputs.compactMap { ($0 as? AVCaptureDeviceInput)?.device }.first
                .map { CMVideoFormatDescriptionGetDimensions($0.activeFormat.formatDescription) }
            let writer = try TrackWriter(url: folder.appendingPathComponent("camera.mov"), type: .video, settings: [
                AVVideoCodecKey: AVVideoCodecType.hevc,
                AVVideoWidthKey: Int(dimensions?.width ?? 1920),
                AVVideoHeightKey: Int(dimensions?.height ?? 1080),
                AVVideoScalingModeKey: AVVideoScalingModeResizeAspectFill,
            ])
            cameraWriter = writer
            camera.queue.sync { camera.writer = writer }
        }
        if let microphone = microphone {
            let writer = try TrackWriter(url: folder.appendingPathComponent("mic.mov"), type: .audio,
                                         settings: Recorder.aac(channels: 1))
            micWriter = writer
            microphone.queue.sync { microphone.writer = writer }
        }

        tracker.start()
        try await stream.startCapture()
        self.stream = stream
    }

    func stop() async throws -> (Project, URL) {
        let endTime = CMClockGetTime(CMClockGetHostTimeClock())
        try? await stream?.stopCapture()
        stream = nil
        if let camera = camera { camera.queue.sync { camera.writer = nil } }
        if let microphone = microphone { microphone.queue.sync { microphone.writer = nil } }

        // The screen only sends frames when something changes: repeat the last one so
        // the video lasts until the moment recording stopped.
        screenQueue.sync {
            guard let last = lastFrame, let writer = screenWriter else { return }
            var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 60),
                                            presentationTimeStamp: endTime, decodeTimeStamp: .invalid)
            var copy: CMSampleBuffer?
            CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: last, sampleTimingEntryCount: 1,
                                                  sampleTimingArray: &timing, sampleBufferOut: &copy)
            if let copy = copy { writer.append(copy) }
        }

        guard let screen = screenWriter, let origin = screen.firstTime else {
            _ = tracker.stop(origin: 0, area: area)
            throw AppError("Nenhum quadro foi capturado. Confira a permissão de Gravação de Tela.")
        }
        var crop: [Double]?
        if measureContent {
            screenQueue.sync { if let last = lastFrame { measure(last) } }
            if let box = content {
                crop = [Double(box.minX / frameSize.width), Double(box.minY / frameSize.height),
                        Double(box.width / frameSize.width), Double(box.height / frameSize.height)]
                // What is taller than the window is taken to be a toolbar above it.
                let size = CGSize(width: box.width / pixelScale, height: box.height / pixelScale)
                area = CGRect(x: area.minX, y: area.minY - max(0, size.height - area.height),
                              width: size.width, height: size.height)
            }
        }
        let (mouse, clicks) = tracker.stop(origin: origin.seconds, area: area)
        _ = try await screen.finish()

        let duration = (endTime - origin).seconds
        var project = Project(name: folder.lastPathComponent, duration: duration, screenFile: "screen.mov",
                              pointWidth: Double(area.width), trimEnd: duration)
        project.crop = crop ?? [0, 0, 1, 1]
        project.mouse = mouse
        project.clicks = clicks
        project.zooms = AutoZoom.generate(clicks: clicks, duration: duration)
        if let writer = cameraWriter, try await writer.finish() {
            project.cameraFile = "camera.mov"
            project.cameraOffset = (writer.firstTime! - origin).seconds
        }
        if let writer = micWriter, try await writer.finish() {
            project.micFile = "mic.mov"
            project.micOffset = (writer.firstTime! - origin).seconds
        }
        if let writer = systemWriter, try await writer.finish() {
            project.systemAudioFile = "system.mov"
            project.systemAudioOffset = (writer.firstTime! - origin).seconds
        }
        try project.save(to: folder)
        return (project, folder)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sample.isValid else { return }
        if type == .screen {
            guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                    as? [[SCStreamFrameInfo: Any]],
                  let raw = attachments.first?[.status] as? Int,
                  SCFrameStatus(rawValue: raw) == .complete else { return }
            lastFrame = sample
            screenWriter?.append(sample)
            if measureContent && CACurrentMediaTime() - measuredAt > 1 { measure(sample) }
        } else if type == .audio {
            systemWriter?.append(sample)
        }
    }

    /// Only called on `screenQueue`.
    private func measure(_ sample: CMSampleBuffer) {
        measuredAt = CACurrentMediaTime()
        guard let buffer = CMSampleBufferGetImageBuffer(sample), let box = ContentCrop.bounds(of: buffer) else { return }
        content = content.map { $0.union(box) } ?? box
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onFailure?(error)
    }

    private static func overlap(_ display: CGDirectDisplayID, _ rect: CGRect) -> CGFloat {
        let common = CGDisplayBounds(display).intersection(rect)
        return common.isNull ? 0 : common.width * common.height
    }

    private static func scale(of display: CGDirectDisplayID) -> CGFloat {
        guard let mode = CGDisplayCopyDisplayMode(display), mode.width > 0 else { return 2 }
        return CGFloat(mode.pixelWidth) / CGFloat(mode.width)
    }

    private static func aac(channels: Int) -> [String: Any] {
        [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000,
         AVNumberOfChannelsKey: channels, AVEncoderBitRateKey: 96000 * channels]
    }
}
