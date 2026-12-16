import AppKit
import AVFoundation
import ScreenCaptureKit
import SwiftUI

/// Asks for everything macOS requires before the first take, so no system popup
/// shows up in the middle of a recording.
@MainActor
final class PermissionsModel: ObservableObject {
    @Published var screen = CGPreflightScreenCaptureAccess()
    @Published var camera = AVCaptureDevice.authorizationStatus(for: .video)
    @Published var microphone = AVCaptureDevice.authorizationStatus(for: .audio)
    @Published var askedScreen = false

    /// True when something was never asked, or screen recording is still missing.
    var needsSetup: Bool {
        refresh()
        return !screen || camera == .notDetermined || microphone == .notDetermined
    }

    func refresh() {
        let screen = CGPreflightScreenCaptureAccess()
        let camera = AVCaptureDevice.authorizationStatus(for: .video)
        let microphone = AVCaptureDevice.authorizationStatus(for: .audio)
        if screen != self.screen { self.screen = screen }
        if camera != self.camera { self.camera = camera }
        if microphone != self.microphone { self.microphone = microphone }
    }

    func request(_ media: AVMediaType) async {
        if AVCaptureDevice.authorizationStatus(for: media) == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: media)
        } else {
            openSettings(media == .video ? "Privacy_Camera" : "Privacy_Microphone")
        }
        refresh()
    }

    func requestScreen() {
        // The first call shows the system dialog; after that only Settings can change it.
        if !CGRequestScreenCaptureAccess() && askedScreen {
            openSettings("Privacy_ScreenCapture")
        }
        askedScreen = true
        refresh()
    }

    func requestAll() async {
        if camera == .notDetermined { await request(.video) }
        if microphone == .notDetermined { await request(.audio) }
        if !screen { requestScreen() }
    }

    private func openSettings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Newer macOS versions also ask to "bypass the private window picker", and only
    /// when a capture actually starts. A tiny throwaway capture triggers that now.
    static func probeCapture() async {
        guard CGPreflightScreenCaptureAccess(),
              let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
              let display = content.displays.first else { return }
        let config = SCStreamConfiguration()
        config.width = 64
        config.height = 64
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        let stream = SCStream(filter: SCContentFilter(display: display, excludingWindows: []),
                              configuration: config, delegate: nil)
        do {
            try await stream.startCapture()
            try await Task.sleep(nanoseconds: 500_000_000)
            try await stream.stopCapture()
        } catch {
            NSLog("EduStudio: teste de captura falhou: \(error.localizedDescription)")
        }
    }

    /// macOS only applies a new screen recording permission to a fresh process.
    func relaunch() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}

struct PermissionsView: View {
    @ObservedObject var model: PermissionsModel
    var done: () -> Void
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Antes de gravar").font(.title2.bold())
            Text("Libere tudo agora para nenhum aviso do macOS aparecer no meio do seu vídeo.")
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            row("rectangle.inset.filled.badge.record", "Gravação de tela e áudio", "Obrigatória",
                granted: model.screen, button: model.askedScreen ? "Abrir Ajustes" : "Permitir") {
                model.requestScreen()
            }
            row("video", "Câmera", "Para gravar você junto com a tela",
                granted: model.camera == .authorized,
                button: model.camera == .notDetermined ? "Permitir" : "Abrir Ajustes") {
                Task { await model.request(.video) }
            }
            row("mic", "Microfone", "Para gravar sua voz",
                granted: model.microphone == .authorized,
                button: model.microphone == .notDetermined ? "Permitir" : "Abrir Ajustes") {
                Task { await model.request(.audio) }
            }

            if !model.screen && model.askedScreen {
                Text("Ligou o EduStudio em Ajustes? O macOS só aplica depois de reabrir o app. Se ele já aparece ligado e nada muda, remova da lista com o botão “–” e adicione de novo.")
                    .font(.caption)
                    .foregroundColor(Theme.accent)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                if !model.screen && model.askedScreen {
                    Button("Reabrir o app") { model.relaunch() }.buttonStyle(EduButtonStyle())
                }
                Spacer()
                if !model.screen || model.camera == .notDetermined || model.microphone == .notDetermined {
                    Button("Permitir tudo") { Task { await model.requestAll() } }.buttonStyle(EduButtonStyle())
                }
                Button("Continuar", action: done)
                    .buttonStyle(EduButtonStyle(kind: .primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.screen)
            }
        }
        .padding(24)
        .frame(width: 480)
        .foregroundColor(.white)
        .background(Theme.background)
        .environment(\.colorScheme, .dark)
        .onReceive(tick) { _ in model.refresh() }
    }

    private func row(_ icon: String, _ title: String, _ detail: String, granted: Bool,
                     button: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.title2).frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.caption).foregroundColor(.secondary)
            }
            Spacer()
            if granted {
                Label("Liberado", systemImage: "checkmark.circle.fill").foregroundColor(Theme.dim)
            } else {
                Button(button, action: action).buttonStyle(EduButtonStyle())
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.panel))
    }
}
