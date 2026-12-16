import AppKit
import AVFoundation
import ScreenCaptureKit
import SwiftUI

enum CaptureMode { case display, window, area }

struct WindowChoice: Identifiable {
    let id: CGWindowID
    let title: String
}

@MainActor
final class RecorderModel: ObservableObject {
    @Published var mode: CaptureMode = .display
    @Published var displayID = CGMainDisplayID()
    @Published var windows: [WindowChoice] = []
    @Published var window: WindowChoice?
    @Published var area: (display: CGDirectDisplayID, rect: CGRect)?
    @Published var cameraID: String?
    @Published var micID: String?
    @Published var systemAudio = false
    @Published var countdown = 3
    @Published var hideDesktopIcons = true
    @Published var isRecording = false

    var camera: DeviceSource?
    var microphone: DeviceSource?
    private var cameraPanel: NSPanel?

    var cameras: [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .externalUnknown],
                                         mediaType: .video, position: .unspecified).devices
    }
    var microphones: [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInMicrophone, .externalUnknown],
                                         mediaType: .audio, position: .unspecified).devices
    }

    func refreshWindows() {
        Task {
            guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) else { return }
            let ownPID = ProcessInfo.processInfo.processIdentifier
            windows = content.windows.compactMap { w in
                guard let app = w.owningApplication, app.processID != ownPID, w.windowLayer == 0,
                      w.frame.width > 200, w.frame.height > 150 else { return nil }
                let title = w.title ?? ""
                return WindowChoice(id: w.windowID, title: title.isEmpty ? app.applicationName : "\(app.applicationName) — \(title.prefix(40))")
            }
        }
    }

    func selectCamera(_ device: AVCaptureDevice?) {
        camera?.stop()
        camera = nil
        cameraID = nil
        cameraPanel?.close()
        cameraPanel = nil
        guard let device = device else { return }
        Task {
            guard await AVCaptureDevice.requestAccess(for: .video) else {
                showError(AppError("Libere a Câmera em Ajustes do Sistema › Privacidade e Segurança."))
                return
            }
            do {
                let source = try DeviceSource(device: device, video: true)
                camera = source
                cameraID = device.uniqueID
                cameraPanel = makeCameraPreview(source.session)
            } catch { showError(error) }
        }
    }

    func selectMicrophone(_ device: AVCaptureDevice?) {
        microphone?.stop()
        microphone = nil
        micID = nil
        guard let device = device else { return }
        Task {
            guard await AVCaptureDevice.requestAccess(for: .audio) else {
                showError(AppError("Libere o Microfone em Ajustes do Sistema › Privacidade e Segurança."))
                return
            }
            do {
                microphone = try DeviceSource(device: device, video: false)
                micID = device.uniqueID
            } catch { showError(error) }
        }
    }

    /// Turns camera and microphone off when the recorder is not in use.
    func releaseDevices() {
        selectCamera(nil)
        selectMicrophone(nil)
    }

    var options: RecordingOptions? {
        let target: CaptureTarget
        switch mode {
        case .display: target = .display(displayID)
        case .window:
            guard let window = window else { return nil }
            target = .window(window.id)
        case .area:
            guard let area = area else { return nil }
            target = .area(area.display, area.rect)
        }
        return RecordingOptions(target: target, systemAudio: systemAudio, hideDesktopIcons: hideDesktopIcons)
    }

    private func makeCameraPreview(_ session: AVCaptureSession) -> NSPanel {
        let side: CGFloat = 220
        let screen = NSScreen.main?.visibleFrame ?? .zero
        let panel = NSPanel(contentRect: NSRect(x: screen.maxX - side - 24, y: screen.minY + 24, width: side, height: side),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let view = NSView(frame: NSRect(x: 0, y: 0, width: side, height: side))
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        layer.cornerRadius = 36
        layer.masksToBounds = true
        view.layer = layer
        view.wantsLayer = true
        panel.contentView = view
        panel.orderFrontRegardless()
        return panel
    }
}

struct RecorderBar: View {
    @ObservedObject var model: RecorderModel
    var close: () -> Void
    var record: () -> Void
    var selectArea: () -> Void
    var openProject: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Group {
                Image(systemName: "line.3.horizontal")
                    .foregroundColor(Theme.dim)
                    .frame(width: 18, height: 44)
                    .help("Arraste para mover")
                barButton("Fechar", "xmark", action: close)
                separator
                barButton("Tela", "display", selected: model.mode == .display) { model.mode = .display }
                barButton("Janela", "macwindow", selected: model.mode == .window) {
                    model.mode = .window
                    model.refreshWindows()
                }
                barButton("Área", "rectangle.dashed", selected: model.mode == .area) {
                    model.mode = .area
                    selectArea()
                }
                separator
            }
            Group {
                targetPicker
                cameraMenu
                micMenu
                barButton("Som do Mac", model.systemAudio ? "speaker.wave.2.fill" : "speaker.slash",
                          selected: model.systemAudio, width: 76) { model.systemAudio.toggle() }
                    .help("Gravar também o som do computador")
                separator
            }
            Group {
                barButton("Projetos", "folder", action: openProject)
                    .help("Abrir uma gravação")
                settingsMenu
                Button(action: record) { Label("Gravar", systemImage: "record.circle") }
                    .buttonStyle(EduButtonStyle(kind: .primary))
                    .disabled(model.options == nil)
                    .padding(.leading, 4)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .foregroundColor(.white)
        .background(Theme.background)
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.white.opacity(0.14), lineWidth: 1))
        .fixedSize()
        .environment(\.colorScheme, .dark)
    }

    private var separator: some View {
        Color.white.opacity(0.12).frame(width: 1, height: 30)
    }

    /// Icon above its name. Orange marks what is chosen.
    private func barButton(_ title: String, _ icon: String, selected: Bool = false, width: CGFloat = 54,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 17)).frame(height: 20)
                Text(title).font(.system(size: 10, weight: .medium)).lineLimit(1)
            }
            .frame(width: width, height: 44)
            .foregroundColor(selected ? Theme.accent : .white)
            .background(RoundedRectangle(cornerRadius: 9).fill(selected ? Theme.raised : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func field<Content: View>(width: CGFloat, @ViewBuilder content: () -> Content) -> some View {
        content()
            .menuStyle(.borderlessButton)
            .padding(.horizontal, 8)
            .frame(width: width, height: 34)
            .background(RoundedRectangle(cornerRadius: 9).fill(Theme.raised))
    }

    @ViewBuilder private var targetPicker: some View {
        switch model.mode {
        case .display:
            if NSScreen.screens.count > 1 {
                field(width: 150) {
                    Menu(screenName(model.displayID)) {
                        ForEach(NSScreen.screens, id: \.displayID) { screen in
                            Button(screen.localizedName) { model.displayID = screen.displayID }
                        }
                    }
                }
            }
        case .window:
            field(width: 190) {
                Menu(model.window?.title ?? "Escolha a janela") {
                    ForEach(model.windows) { w in Button(w.title) { model.window = w } }
                }
            }
        case .area:
            if let area = model.area {
                Button("\(Int(area.rect.width))×\(Int(area.rect.height))", action: selectArea)
                    .buttonStyle(EduButtonStyle())
            }
        }
    }

    private var cameraMenu: some View {
        field(width: 160) {
            Menu {
                ForEach(model.cameras, id: \.uniqueID) { device in
                    Button(device.localizedName) { model.selectCamera(device) }
                }
                Divider()
                Button("Não gravar câmera") { model.selectCamera(nil) }
            } label: {
                Label(name(model.cameraID, model.cameras) ?? "Sem câmera",
                      systemImage: model.cameraID == nil ? "video.slash" : "video.fill")
            }
        }
    }

    private var micMenu: some View {
        field(width: 170) {
            Menu {
                ForEach(model.microphones, id: \.uniqueID) { device in
                    Button(device.localizedName) { model.selectMicrophone(device) }
                }
                Divider()
                Button("Não gravar microfone") { model.selectMicrophone(nil) }
            } label: {
                Label(name(model.micID, model.microphones) ?? "Sem microfone",
                      systemImage: model.micID == nil ? "mic.slash" : "mic.fill")
            }
        }
    }

    private var settingsMenu: some View {
        Menu {
            Picker("Contagem regressiva", selection: $model.countdown) {
                Text("Desligada").tag(0)
                Text("3s").tag(3)
                Text("5s").tag(5)
                Text("10s").tag(10)
            }
            Toggle("Esconder ícones da mesa", isOn: $model.hideDesktopIcons)
        } label: {
            Image(systemName: "gearshape")
        }
        .menuStyle(.borderlessButton)
        .frame(width: 40)
        .help("Ajustes de gravação")
    }

    private func name(_ id: String?, _ devices: [AVCaptureDevice]) -> String? {
        devices.first { $0.uniqueID == id }?.localizedName
    }

    private func screenName(_ id: CGDirectDisplayID) -> String {
        NSScreen.screens.first { $0.displayID == id }?.localizedName ?? "Tela"
    }
}

/// A panel that can be dragged from anywhere, buttons included. SwiftUI swallows the
/// clicks AppKit would use to move a borderless window, so the drag is handled here.
final class DraggablePanel: NSPanel {
    private var anchor: (mouse: CGPoint, origin: NSPoint)?
    private var dragging = false

    override var canBecomeKey: Bool { true }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            anchor = event.cgEvent.map { ($0.location, frame.origin) }
            dragging = false
        case .leftMouseDragged:
            if let anchor = anchor, let mouse = event.cgEvent?.location {
                let dx = mouse.x - anchor.mouse.x
                let dy = mouse.y - anchor.mouse.y
                // A few points of slack so a shaky click is still a click.
                if dragging || hypot(dx, dy) > 4 {
                    dragging = true
                    // Event coordinates grow downwards, window coordinates upwards.
                    setFrameOrigin(NSPoint(x: anchor.origin.x + dx, y: anchor.origin.y - dy))
                    return
                }
            }
        case .leftMouseUp:
            anchor = nil
            if dragging {
                dragging = false
                // Release far outside, so the button under the pointer is not triggered.
                if let away = NSEvent.mouseEvent(with: .leftMouseUp, location: NSPoint(x: -10000, y: -10000),
                                                 modifierFlags: event.modifierFlags, timestamp: event.timestamp,
                                                 windowNumber: windowNumber, context: nil,
                                                 eventNumber: event.eventNumber, clickCount: 1, pressure: 0) {
                    super.sendEvent(away)
                    return
                }
            }
        default:
            break
        }
        super.sendEvent(event)
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
    }
}

/// Full-screen overlay where the user drags the rectangle to record.
final class AreaSelectionView: NSView {
    var finished: ((CGRect?) -> Void)?
    private var start: NSPoint?
    private var selection = NSRect.zero

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.35).setFill()
        bounds.fill()
        if selection.width > 0 {
            NSColor.clear.setFill()
            selection.fill(using: .copy)
            Theme.nsAccent.setStroke()
            let path = NSBezierPath(rect: selection)
            path.lineWidth = 2
            path.stroke()
        }
        let text = selection.width > 0 ? "\(Int(selection.width)) × \(Int(selection.height))"
                                       : "Arraste para escolher a área · Esc cancela"
        text.draw(at: NSPoint(x: bounds.midX - 120, y: 90), withAttributes: [
            .foregroundColor: NSColor.white, .font: NSFont.boldSystemFont(ofSize: 18),
        ])
    }

    override func mouseDown(with event: NSEvent) {
        start = convert(event.locationInWindow, from: nil)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = start else { return }
        let p = convert(event.locationInWindow, from: nil)
        selection = NSRect(x: min(start.x, p.x), y: min(start.y, p.y),
                           width: abs(p.x - start.x), height: abs(p.y - start.y)).intersection(bounds)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        finished?(selection.width > 40 && selection.height > 40 ? selection.integral : nil)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { finished?(nil) }
    }
}

final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor
func showError(_ error: Error) {
    NSApp.activate(ignoringOtherApps: true)
    let alert = NSAlert()
    alert.messageText = "EduStudio"
    alert.informativeText = error.localizedDescription
    alert.runModal()
}
