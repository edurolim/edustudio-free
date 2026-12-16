import Foundation

/// Headless mode, handy for testing the engine:
///   EduStudio import <file.screenstudio> <project-folder>
///   EduStudio export <project-folder> <out.mp4|out.gif> [height] [fps]
enum CLI {
    static func run(_ args: [String]) -> Bool {
        guard let command = args.first, command == "import" || command == "export" else { return false }
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            do {
                guard args.count >= 3 else { throw AppError("Faltam argumentos") }
                if command == "import" {
                    let project = try Importer.importScreenStudio(from: URL(fileURLWithPath: args[1]),
                                                                  into: URL(fileURLWithPath: args[2]))
                    print("duração \(project.duration)s, \(project.clicks.count) cliques")
                    for z in project.zooms { print(String(format: "zoom %.3f -> %.3f", z.start, z.end)) }
                } else {
                    let folder = URL(fileURLWithPath: args[1])
                    let out = URL(fileURLWithPath: args[2])
                    var settings = ExportSettings()
                    settings.format = out.pathExtension.lowercased() == "gif" ? .gif : .mp4
                    if args.count > 3, let h = Int(args[3]) { settings.height = h }
                    if args.count > 4, let f = Int(args[4]) { settings.fps = f }
                    try await Exporter.export(project: try Project.load(from: folder), folder: folder,
                                              to: out, settings: settings, progress: { _ in })
                    print("exportado: \(out.path)")
                }
            } catch {
                print("erro: \(error.localizedDescription) \(error)")
                exit(1)
            }
            done.signal()
        }
        done.wait()
        return true
    }
}
