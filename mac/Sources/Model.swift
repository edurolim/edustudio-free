import Foundation
import CoreGraphics

/// A mouse position sample. Coordinates are 0...1 inside the recorded area, origin top-left.
struct MouseSample: Codable {
    var t: Double
    var x: Double
    var y: Double
}

struct Click: Codable {
    var down: Double
    var up: Double
    var x: Double
    var y: Double
}

enum ZoomMode: String, Codable { case auto, manual }

struct Zoom: Codable, Identifiable, Equatable {
    var id = UUID()
    var start: Double
    var end: Double
    var level: Double = 1.6
    var mode: ZoomMode = .auto
    var targetX: Double = 0.5
    var targetY: Double = 0.5
    var instant = false
}

/// A kept piece of the recording, in source seconds.
struct Clip: Codable, Equatable {
    var start: Double
    var end: Double
    var length: Double { end - start }
}

/// A line of subtitle, in source seconds like zooms and clips.
struct Caption: Codable, Identifiable, Equatable {
    var id = UUID()
    var start: Double
    var end: Double
    var text: String
}

enum CameraLayout: String, Codable, CaseIterable { case overlay, split, hidden }
enum BackgroundKind: String, Codable, CaseIterable { case gradient, color, image }
enum ClickEffect: String, Codable, CaseIterable { case none, circle, ripple }

enum AspectChoice: String, Codable, CaseIterable {
    case auto = "Auto", wide = "16:9", vertical = "9:16", square = "1:1", classic = "4:3", tall = "3:4"
    var ratio: Double? {
        switch self {
        case .auto: return nil
        case .wide: return 16.0 / 9
        case .vertical: return 9.0 / 16
        case .square: return 1
        case .classic: return 4.0 / 3
        case .tall: return 3.0 / 4
        }
    }
}

struct Style: Codable, Equatable {
    var aspect: AspectChoice = .auto
    var background: BackgroundKind = .gradient
    var gradientIndex = 0
    var colorHex = "#4776E6"
    var imagePath: String?
    var backgroundBlur = 3.5
    var padding = 0.113
    var cornerRadius = 12.0
    var shadow = 0.35

    var cursorSize = 48.0
    var hideCursor = false
    var clickEffect: ClickEffect = .ripple

    var cameraLayout: CameraLayout = .overlay
    var cameraX = 1.0
    var cameraY = 1.0
    var cameraSize = 0.32
    var cameraRadius = 0.15
    var cameraAspect = 1.0
    var cameraMirror = false
    var cameraZoomScale = 0.8
    var splitRatio = 2.0 / 3.0

    var muteMicrophone = false
    var muteSystemAudio = false

    var springStiffness = 125.0

    /// How much the recording is cropped to look bigger in square and vertical videos:
    /// 0 shows it whole, 1 fills the height. Optional so older projects still load.
    var verticalFill: Double?

    var hideCaptions: Bool?
    /// Text height as a share of the short side of the video.
    var captionSize: Double?
    /// Vertical position, 0 top to 1 bottom. Empty picks one that suits the shape of the video.
    var captionY: Double?
}

/// Everything saved in project.json. Media files live next to it.
struct Project: Codable {
    var name: String
    var duration: Double
    var screenFile: String
    var cameraFile: String?
    var micFile: String?
    var systemAudioFile: String?
    /// Seconds each track started after the screen track.
    var cameraOffset: Double = 0
    var micOffset: Double = 0
    var systemAudioOffset: Double = 0
    /// Width of the recorded area in screen points, used to scale the cursor.
    var pointWidth: Double
    var mouse: [MouseSample] = []
    var clicks: [Click] = []
    var zooms: [Zoom] = []
    var trimStart: Double = 0
    var trimEnd: Double
    var style = Style()
    /// Missing in projects that were never cut.
    var clips: [Clip]?
    var captions: [Caption]?
    /// Part of the screen video that holds the picture: x, y, width, height from the top-left,
    /// 0...1. Empty means all of it. Mouse positions are relative to this part.
    var crop: [Double]?

    static let fileName = "project.json"

    static var libraryFolder: URL {
        let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0]
        return movies.appendingPathComponent("EduStudio", isDirectory: true)
    }

    static func load(from folder: URL) throws -> Project {
        let data = try Data(contentsOf: folder.appendingPathComponent(fileName))
        var project = try JSONDecoder().decode(Project.self, from: data)
        ContentCrop.repair(&project, folder: folder)
        return project
    }

    func save(to folder: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: folder.appendingPathComponent(Project.fileName), options: .atomic)
    }
}

/// "Source" time is the raw recording; "output" time is the video after cuts.
extension Project {
    var segments: [Clip] {
        get {
            if let clips = clips, !clips.isEmpty { return clips }
            return [Clip(start: trimStart, end: trimEnd)]
        }
        set {
            clips = newValue
            trimStart = newValue.first?.start ?? 0
            trimEnd = newValue.last?.end ?? duration
        }
    }

    var outputDuration: Double { segments.reduce(0) { $0 + $1.length } }

    func sourceTime(_ output: Double) -> Double {
        var left = max(0, output)
        let list = segments
        for clip in list {
            if left < clip.length { return clip.start + left }
            left -= clip.length
        }
        return list.last?.end ?? 0
    }

    /// Times inside a removed part land on the cut.
    func outputTime(_ source: Double) -> Double {
        var passed = 0.0
        for clip in segments {
            if source < clip.end { return passed + max(0, source - clip.start) }
            passed += clip.length
        }
        return passed
    }
}

struct AppError: LocalizedError {
    var message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
