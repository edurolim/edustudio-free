import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let recorderModel = RecorderModel()
    private var bar: NSPanel?
    private let permissions = PermissionsModel()
    private var permissionsWindow: NSWindow?
    private var countdownPanel: NSPanel?
    private var areaPanel: NSPanel?
    private var recorder: Recorder?
    private var statusItem: NSStatusItem?
    private var clockTimer: Timer?
    private var editors: [NSWindow: EditorModel] = [:]

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = makeMenu()
        if permissions.needsSetup {
            showPermissions()
        } else {
            showRecorder()
            Task { await PermissionsModel.probeCapture() }
        }
        // `open EduStudio.app --args edit <folder>` goes straight to the editor.
        let args = Array(CommandLine.arguments.dropFirst())
        if args.count >= 2 && args[0] == "edit" {
            open(URL(fileURLWithPath: args[1]))
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if recorder == nil && !flag { showRecorder() }
        return true
    }

    // MARK: Recorder bar

    @objc func showRecorder() {
        guard CGPreflightScreenCaptureAccess() else {
            showPermissions()
            return
        }
        if bar == nil {
            let view = RecorderBar(model: recorderModel,
                                   close: { [weak self] in self?.hideRecorder() },
                                   record: { [weak self] in self?.beginRecording() },
                                   selectArea: { [weak self] in self?.selectArea() },
                                   openProject: { [weak self] in self?.openProjectPanel() })
            let host = NSHostingView(rootView: view)
            let panel = DraggablePanel(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                                 styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.contentView = host
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.level = .floating
            panel.isReleasedWhenClosed = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.delegate = self
            bar = panel
        }
        positionBar()
        bar?.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
    }

    private static let barPositionKey = "recorderBarPosition"

    /// Puts the bar where the user last left it, or bottom center.
    private func positionBar() {
        guard let bar = bar, let host = bar.contentView, let screen = NSScreen.main?.visibleFrame else { return }
        let size = host.fittingSize
        var frame = NSRect(x: screen.midX - size.width / 2, y: screen.minY + 90, width: size.width, height: size.height)
        if let saved = UserDefaults.standard.string(forKey: Self.barPositionKey) {
            // Saved as bottom center, because the bar changes width.
            let point = NSPointFromString(saved)
            let moved = NSRect(x: point.x - size.width / 2, y: point.y, width: size.width, height: size.height)
            // Ignore a position on a monitor that is no longer connected.
            if NSScreen.screens.contains(where: { $0.visibleFrame.contains(NSPoint(x: moved.midX, y: moved.midY)) }) {
                frame = moved
            }
        }
        bar.setFrame(frame, display: true)
    }

    func windowDidMove(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === bar else { return }
        let point = NSPoint(x: window.frame.midX, y: window.frame.minY)
        UserDefaults.standard.set(NSStringFromPoint(point), forKey: Self.barPositionKey)
    }

    // MARK: Permissions

    @objc func showPermissions() {
        bar?.orderOut(nil)
        permissions.refresh()
        if permissionsWindow == nil {
            let view = PermissionsView(model: permissions) { [weak self] in self?.finishPermissions() }
            let host = NSHostingView(rootView: view)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "Permissões"
            style(window)
            window.contentView = host
            window.isReleasedWhenClosed = false
            window.center()
            permissionsWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        permissionsWindow?.makeKeyAndOrderFront(nil)
    }

    private func finishPermissions() {
        permissionsWindow?.orderOut(nil)
        showRecorder()
        // Shows the last macOS prompt now, before any recording.
        Task { await PermissionsModel.probeCapture() }
    }

    private func hideRecorder() {
        bar?.orderOut(nil)
        recorderModel.releaseDevices()
    }

    private func selectArea() {
        guard let screen = NSScreen.main else { return }
        let panel = KeyPanel(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        panel.level = .screenSaver
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.isReleasedWhenClosed = false
        let view = AreaSelectionView(frame: NSRect(origin: .zero, size: screen.frame.size))
        view.finished = { [weak self] rect in
            guard let self = self else { return }
            self.areaPanel?.orderOut(nil)
            self.areaPanel = nil
            if let rect = rect {
                self.recorderModel.area = (screen.displayID, rect)
            }
            self.positionBar()
        }
        panel.contentView = view
        areaPanel = panel
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(view)
    }

    // MARK: Recording

    private func beginRecording() {
        guard recorder == nil, let options = recorderModel.options else { return }
        if !CGPreflightScreenCaptureAccess() {
            showPermissions()
            return
        }
        let recorder = Recorder()
        self.recorder = recorder
        recorderModel.isRecording = true
        bar?.orderOut(nil)
        editors.keys.forEach { $0.orderOut(nil) }
        Task {
            for second in stride(from: recorderModel.countdown, to: 0, by: -1) {
                showCountdown(second)
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            countdownPanel?.orderOut(nil)
            countdownPanel = nil
            do {
                try await recorder.start(options: options, camera: recorderModel.camera,
                                         microphone: recorderModel.microphone)
                recorder.onFailure = { [weak self] error in
                    Task { @MainActor in
                        self?.stopRecording()
                        showError(error)
                    }
                }
                showStopButton()
            } catch {
                self.recorder = nil
                recorderModel.isRecording = false
                editors.keys.forEach { $0.orderBack(nil) }
                showRecorder()
                showError(error)
            }
        }
    }

    private func showCountdown(_ second: Int) {
        countdownPanel?.orderOut(nil)
        let view = Text("\(second)")
            .font(.system(size: 90, weight: .bold))
            .foregroundColor(.white)
            .frame(width: 160, height: 160)
            .background(Circle().fill(Color.black.opacity(0.65)))
        let screen = NSScreen.main?.frame ?? .zero
        let panel = NSPanel(contentRect: NSRect(x: screen.midX - 80, y: screen.midY - 80, width: 160, height: 160),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = NSHostingView(rootView: view)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .screenSaver
        panel.isReleasedWhenClosed = false
        panel.orderFrontRegardless()
        countdownPanel = panel
    }

    private func showStopButton() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "stop.circle.fill", accessibilityDescription: "Parar")
        item.button?.imagePosition = .imageLeading
        item.button?.title = " 0:00"
        item.button?.target = self
        item.button?.action = #selector(stopRecording)
        statusItem = item
        let started = Date()
        clockTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            let s = Int(Date().timeIntervalSince(started))
            Task { @MainActor in item.button?.title = String(format: " %d:%02d", s / 60, s % 60) }
        }
    }

    @objc func stopRecording() {
        guard let recorder = recorder, let item = statusItem else { return }
        statusItem = nil
        NSStatusBar.system.removeStatusItem(item)
        clockTimer?.invalidate()
        Task {
            do {
                let (project, folder) = try await recorder.stop()
                recorderModel.releaseDevices()
                showEditor(project, folder)
            } catch {
                showRecorder()
                showError(error)
            }
            self.recorder = nil
            recorderModel.isRecording = false
            // Bring back editors that were hidden while recording.
            editors.keys.filter { !$0.isVisible }.forEach { $0.orderBack(nil) }
        }
    }

    // MARK: Editor

    /// Black title bar that blends into the content.
    private func style(_ window: NSWindow) {
        window.appearance = NSAppearance(named: .darkAqua)
        window.titlebarAppearsTransparent = true
        window.backgroundColor = Theme.nsBackground
    }

    private func showEditor(_ project: Project, _ folder: URL) {
        bar?.orderOut(nil)
        let model = EditorModel(project: project, folder: folder)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "EduStudio"
        style(window)
        window.contentView = NSHostingView(rootView: EditorView(model: model))
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        model.window = window
        editors[window] = model
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, let model = editors.removeValue(forKey: window) else { return }
        model.close()
        if editors.isEmpty { showRecorder() }
    }

    @objc func openProjectPanel() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.treatsFilePackagesAsDirectories = false
        panel.directoryURL = Project.libraryFolder
        panel.message = "Escolha um projeto do EduStudio ou um .screenstudio"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        open(url)
    }

    private func open(_ url: URL) {
        do {
            if url.pathExtension == "screenstudio" {
                let name = url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: ":", with: ".")
                let folder = Project.libraryFolder.appendingPathComponent("Importado \(name)")
                // An earlier import keeps its edits.
                let project = try (try? Project.load(from: folder)) ?? Importer.importScreenStudio(from: url, into: folder)
                showEditor(project, folder)
            } else {
                showEditor(try Project.load(from: url), url)
            }
        } catch {
            showError(error)
        }
    }

    private func makeMenu() -> NSMenu {
        let main = NSMenu()
        func submenu(_ title: String, _ items: [NSMenuItem]) {
            let item = NSMenuItem()
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            item.submenu = menu
            main.addItem(item)
        }
        func entry(_ title: String, _ action: Selector, _ key: String) -> NSMenuItem {
            NSMenuItem(title: title, action: action, keyEquivalent: key)
        }
        submenu("EduStudio", [entry("Sair do EduStudio", #selector(NSApplication.terminate(_:)), "q")])
        submenu("Arquivo", [
            entry("Nova gravação", #selector(showRecorder), "n"),
            entry("Abrir projeto…", #selector(openProjectPanel), "o"),
            entry("Permissões…", #selector(showPermissions), ""),
            entry("Fechar janela", #selector(NSWindow.performClose(_:)), "w"),
        ])
        // Without this menu, ⌘V and friends do nothing in text fields.
        submenu("Editar", [
            entry("Desfazer", Selector(("undo:")), "z"),
            entry("Refazer", Selector(("redo:")), "Z"),
            entry("Recortar", #selector(NSText.cut(_:)), "x"),
            entry("Copiar", #selector(NSText.copy(_:)), "c"),
            entry("Colar", #selector(NSText.paste(_:)), "v"),
            entry("Selecionar tudo", #selector(NSText.selectAll(_:)), "a"),
        ])
        return main
    }
}
