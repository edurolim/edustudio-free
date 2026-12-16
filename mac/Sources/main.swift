import AppKit

if !CLI.run(Array(CommandLine.arguments.dropFirst())) {
    MainActor.assumeIsolatedCompat {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }
}

extension MainActor {
    /// Top-level code already runs on the main thread; Swift 5.8 has no `assumeIsolated`.
    static func assumeIsolatedCompat(_ body: @MainActor () -> Void) {
        typealias Plain = () -> Void
        withoutActuallyEscaping(body) { escaping in
            unsafeBitCast(escaping, to: Plain.self)()
        }
    }
}
