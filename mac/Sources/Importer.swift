import Foundation

/// Turns a .screenstudio project into an EduStudio project. The original is only read.
enum Importer {
    static func importScreenStudio(from source: URL, into folder: URL) throws -> Project {
        let recording = source.appendingPathComponent("recording")
        let fm = FileManager.default

        func json(_ name: String) throws -> Any {
            try JSONSerialization.jsonObject(with: Data(contentsOf: recording.appendingPathComponent(name)))
        }
        guard let meta = try json("metadata.json") as? [String: Any],
              let recorders = meta["recorders"] as? [[String: Any]] else {
            throw AppError("Projeto não reconhecido")
        }
        func session(_ type: String) -> [String: Any]? {
            (recorders.first { $0["type"] as? String == type }?["sessions"] as? [[String: Any]])?.first
        }
        guard let display = session("display") ?? session("window"),
              let bounds = display["bounds"] as? [String: Any],
              let width = bounds["width"] as? Double, let height = bounds["height"] as? Double,
              let durationMs = display["durationMs"] as? Double,
              let startMs = display["processTimeStartMs"] as? Double else {
            throw AppError("Gravação de tela não encontrada no projeto")
        }
        let originX = bounds["x"] as? Double ?? 0
        let originY = bounds["y"] as? Double ?? 0

        try fm.createDirectory(at: folder, withIntermediateDirectories: true)

        // Joins the HLS init segment and fragments into one playable fragmented MP4.
        func join(_ session: [String: Any]?, as name: String) throws -> String? {
            guard let playlist = session?["outputFilename"] as? String else { return nil }
            let list = (playlist as NSString).deletingPathExtension + ".m3u8"
            let text = try String(contentsOf: recording.appendingPathComponent(list), encoding: .utf8)
            var parts: [String] = []
            for line in text.split(separator: "\n").map(String.init) {
                if line.hasPrefix("#EXT-X-MAP:URI=") {
                    parts.append(line.components(separatedBy: "\"")[1])
                } else if !line.hasPrefix("#") && !line.isEmpty {
                    parts.append(line)
                }
            }
            var data = Data()
            for part in parts { data.append(try Data(contentsOf: recording.appendingPathComponent(part))) }
            try data.write(to: folder.appendingPathComponent(name))
            return name
        }

        let duration = durationMs / 1000
        guard let screen = try join(display, as: "screen.mp4") else { throw AppError("Vídeo da tela ausente") }
        var project = Project(name: source.deletingPathExtension().lastPathComponent, duration: duration,
                              screenFile: screen, pointWidth: width, trimEnd: duration)
        project.cameraFile = try join(session("webcam"), as: "camera.mp4")
        project.micFile = try join(session("microphone"), as: "mic.m4a")

        func events(_ name: String) -> [(type: String, t: Double, x: Double, y: Double)] {
            let list = (try? json(name)) as? [[String: Any]] ?? []
            return list.compactMap { e in
                guard let type = e["type"] as? String, let ms = e["processTimeMs"] as? Double,
                      let x = e["x"] as? Double, let y = e["y"] as? Double else { return nil }
                return (type, (ms - startMs) / 1000, (x - originX) / width, (y - originY) / height)
            }
        }
        project.mouse = events("mousemoves-0.json").map { MouseSample(t: $0.t, x: $0.x, y: $0.y) }
        var pressed: (t: Double, x: Double, y: Double)?
        for e in events("mouseclicks-0.json") {
            if e.type == "mouseDown" {
                pressed = (e.t, e.x, e.y)
            } else if let p = pressed {
                project.clicks.append(Click(down: p.t, up: e.t, x: p.x, y: p.y))
                pressed = nil
            }
        }
        project.zooms = AutoZoom.generate(clicks: project.clicks, duration: duration)
        try project.save(to: folder)
        return project
    }
}
