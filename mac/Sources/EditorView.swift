import AVFoundation
import AppKit
import SwiftUI

private final class PlayerLayerView: NSView {
    init(player: AVPlayer) {
        super.init(frame: .zero)
        let playerLayer = AVPlayerLayer(player: player)
        playerLayer.videoGravity = .resizeAspect
        layer = playerLayer
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError() }
}

private struct PlayerView: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> NSView { PlayerLayerView(player: player) }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

private enum Tab: String, CaseIterable {
    case background = "Fundo", camera = "Câmera", cursor = "Cursor", zoom = "Zoom", audio = "Áudio"
    case captions = "Legendas"

    var icon: String {
        switch self {
        case .background: return "photo"
        case .camera: return "video"
        case .cursor: return "cursorarrow"
        case .zoom: return "plus.magnifyingglass"
        case .audio: return "speaker.wave.2"
        case .captions: return "captions.bubble"
        }
    }
}

struct EditorView: View {
    @ObservedObject var model: EditorModel
    @State private var tab = Tab.background
    @State private var showExport = false
    @State private var export = ExportSettings()

    var body: some View {
        VStack(spacing: 0) {
            header
            Theme.line.frame(height: 1)
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    formatBar
                    PlayerView(player: model.player)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding([.horizontal, .bottom], 16)
                }
                Theme.line.frame(width: 1)
                rail
                Theme.line.frame(width: 1)
                inspector.frame(width: 300).background(Theme.panel)
            }
            Theme.line.frame(height: 1)
            transport
            TimelineView(model: model)
                .frame(height: 132)
                .padding([.horizontal, .bottom], 10)
        }
        .frame(minWidth: 1040, minHeight: 660)
        .background(Theme.background)
        .foregroundColor(.white)
        .preferredColorScheme(.dark)
        .onChange(of: model.selectedZoom) { id in if id != nil { tab = .zoom } }
        .sheet(isPresented: $showExport) { exportSheet }
        .alert("EduStudio", isPresented: Binding(get: { model.errorMessage != nil },
                                                  set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK") {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "film").foregroundColor(Theme.dim)
            Text(model.project.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            Text("Salvo automaticamente").font(.caption).foregroundColor(Theme.dim).lineLimit(1)
            Spacer()
            Button { model.undo() } label: { Label("Desfazer", systemImage: "arrow.uturn.backward") }
                .buttonStyle(EduButtonStyle())
                .disabled(!model.canUndo)
                .help("Desfazer (⌘Z)")
            Button { model.redo() } label: { Label("Refazer", systemImage: "arrow.uturn.forward") }
                .buttonStyle(EduButtonStyle())
                .disabled(!model.canRedo)
                .help("Refazer (⇧⌘Z)")
            if let progress = model.exportProgress {
                ProgressView(value: progress).frame(width: 140).accentColor(Theme.accent)
                Text("\(Int(progress * 100))%").monospacedDigit()
            } else {
                Button { showExport = true } label: { Label("Exportar", systemImage: "square.and.arrow.up") }
                    .buttonStyle(EduButtonStyle(kind: .primary))
                    .padding(.leading, 8)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 52)
    }

    private var hasCamera: Bool {
        model.project.cameraFile != nil && model.project.style.cameraLayout != .hidden
    }

    /// Matches what the renderer does while nothing was picked.
    private var automaticFill: Double {
        model.project.style.aspect == .vertical ? (hasCamera ? 0 : 1) : 0.5
    }

    /// Choosing Reels puts the screen on top and the camera below.
    private var aspectChoice: Binding<AspectChoice> {
        Binding(get: { model.project.style.aspect }, set: { choice in
            var style = model.project.style
            if choice == .vertical && style.aspect != .vertical && hasCamera { style.cameraLayout = .split }
            style.aspect = choice
            model.project.style = style
        })
    }

    /// Shape of the final video, always visible above the preview.
    private var formatBar: some View {
        VStack(spacing: 6) {
            Choices(selection: aspectChoice, options: [
                Choice(.auto, "Auto", "sparkles"),
                Choice(.wide, "16:9", "rectangle.ratio.16.to.9"),
                Choice(.vertical, "9:16 Reels", "rectangle.ratio.9.to.16"),
                Choice(.square, "1:1", "square"),
                Choice(.classic, "4:3", "rectangle.ratio.4.to.3"),
                Choice(.tall, "3:4", "rectangle.ratio.3.to.4"),
            ])
            .frame(maxWidth: 540)
            if (model.project.style.aspect.ratio ?? 2) <= 1 {
                HStack(spacing: 8) {
                    Text("Tela no vídeo").font(.caption).foregroundColor(Theme.dim)
                    Choices(selection: Binding(get: { model.project.style.verticalFill ?? automaticFill },
                                               set: { model.project.style.verticalFill = $0 }),
                            options: [
                                Choice(0.0, "Inteira", "arrow.down.right.and.arrow.up.left"),
                                Choice(0.5, "Maior", "rectangle.portrait.center.inset.filled"),
                                Choice(1.0, "Cheia", "arrow.up.left.and.arrow.down.right"),
                            ])
                    .frame(width: 270)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var exportSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Exportar").font(.title2.bold())
            labeled("Formato") {
                Choices(selection: $export.format, options: [
                    Choice(.mp4, "Vídeo MP4", "film"), Choice(.gif, "GIF", "photo.on.rectangle"),
                ])
            }
            labeled("Resolução") {
                Choices(selection: $export.height, options: [
                    Choice(720, "720p"), Choice(1080, "1080p"), Choice(2160, "4K"),
                ])
            }
            if export.format == .mp4 {
                labeled("Quadros por segundo") {
                    Choices(selection: $export.fps, options: [Choice(24, "24"), Choice(30, "30"), Choice(60, "60")])
                }
                labeled("Qualidade") {
                    Choices(selection: $export.quality, options: [
                        Choice(0.05, "Leve"), Choice(0.1, "Boa"), Choice(0.2, "Máxima"),
                    ])
                }
            } else {
                Text("GIF sai em até 720p e 15 fps. Use em vídeos curtos.").font(.caption).foregroundColor(Theme.dim)
            }
            HStack {
                Spacer()
                Button("Cancelar") { showExport = false }
                    .buttonStyle(EduButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button {
                    showExport = false
                    let settings = export
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { model.export(settings) }
                } label: { Label("Exportar", systemImage: "square.and.arrow.up") }
                    .buttonStyle(EduButtonStyle(kind: .primary))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 400)
        .background(Theme.panel)
        .foregroundColor(.white)
    }

    /// Big icons that pick what the side panel edits.
    private var rail: some View {
        VStack(spacing: 6) {
            ForEach(Tab.allCases, id: \.self) { item in
                Button { tab = item } label: {
                    VStack(spacing: 5) {
                        Image(systemName: item.icon).font(.system(size: 18))
                        Text(item.rawValue).font(.system(size: 10, weight: .medium))
                    }
                    .frame(width: 60, height: 54)
                    .foregroundColor(tab == item ? Theme.accent : Theme.dim)
                    .background(RoundedRectangle(cornerRadius: 10).fill(tab == item ? Theme.raised : Color.clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(8)
        .background(Theme.panel)
    }

    private var inspector: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Label(tab.rawValue, systemImage: tab.icon).font(.system(size: 15, weight: .semibold))
                switch tab {
                case .background: backgroundTab
                case .camera: cameraTab
                case .cursor: cursorTab
                case .zoom: zoomTab
                case .audio: audioTab
                case .captions: CaptionsTab(model: model)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
    }

    @ViewBuilder private var backgroundTab: some View {
        Choices(selection: $model.project.style.background, options: [
            Choice(.gradient, "Gradiente", "circle.lefthalf.filled"),
            Choice(.color, "Cor", "paintpalette"),
            Choice(.image, "Imagem", "photo"),
        ], tall: true)
        switch model.project.style.background {
        case .gradient:
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 8) {
                ForEach(gradientPresets.indices, id: \.self) { i in
                    let preset = gradientPresets[i]
                    Button { model.project.style.gradientIndex = i } label: {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(LinearGradient(colors: [color(preset.from), color(preset.to)],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(height: 40)
                            .overlay(RoundedRectangle(cornerRadius: 8)
                                .stroke(Color.white, lineWidth: model.project.style.gradientIndex == i ? 2 : 0))
                    }
                    .buttonStyle(.plain)
                    .help(preset.name)
                }
            }
        case .color:
            ColorPicker("Cor", selection: Binding(
                get: { color(model.project.style.colorHex) },
                set: { model.project.style.colorHex = hex($0) }), supportsOpacity: false)
        case .image:
            Button(action: chooseImage) { Label("Escolher imagem…", systemImage: "folder") }
                .buttonStyle(EduButtonStyle())
            slider("Desfoque do fundo", "drop", $model.project.style.backgroundBlur, 0...20)
        }
        slider("Margem", "arrow.up.left.and.arrow.down.right", $model.project.style.padding, 0...0.4)
        slider("Cantos arredondados", "app", $model.project.style.cornerRadius, 0...40)
        slider("Sombra", "square.on.square", $model.project.style.shadow, 0...1)
    }

    @ViewBuilder private var cameraTab: some View {
        if model.project.cameraFile == nil {
            empty("video.slash", "Essa gravação não tem câmera.")
        } else {
            Choices(selection: $model.project.style.cameraLayout, options: [
                Choice(.overlay, "Sobreposta", "pip"),
                Choice(.split, "Dividida", "rectangle.split.2x1"),
                Choice(.hidden, "Escondida", "eye.slash"),
            ], tall: true)
            if model.project.style.cameraLayout == .overlay {
                labeled("Posição") {
                    VStack(spacing: 6) {
                        ForEach([0.0, 0.5, 1.0], id: \.self) { y in
                            HStack(spacing: 6) {
                                ForEach([0.0, 0.5, 1.0], id: \.self) { x in positionButton(x, y) }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                labeled("Formato da câmera") {
                    Choices(selection: $model.project.style.cameraAspect, options: [
                        Choice(16.0 / 9, "16:9"), Choice(4.0 / 3, "4:3"), Choice(1.0, "1:1"),
                        Choice(0.75, "3:4"), Choice(9.0 / 16, "9:16"),
                    ])
                }
                slider("Tamanho", "arrow.up.left.and.arrow.down.right", $model.project.style.cameraSize, 0.15...0.7)
                slider("Arredondar (máximo = círculo)", "circle", $model.project.style.cameraRadius, 0...0.5)
                slider("Tamanho durante o zoom", "plus.magnifyingglass", $model.project.style.cameraZoomScale, 0.4...1)
            }
            if model.project.style.cameraLayout == .split {
                slider("Espaço da tela", "rectangle.split.2x1", $model.project.style.splitRatio, 0.5...0.8)
            }
            EduSwitch(title: "Espelhar", icon: "arrow.left.and.right", isOn: $model.project.style.cameraMirror)
        }
    }

    @ViewBuilder private var cursorTab: some View {
        EduSwitch(title: "Esconder cursor", icon: "eye.slash", isOn: $model.project.style.hideCursor)
        slider("Tamanho do cursor", "cursorarrow", $model.project.style.cursorSize, 20...120)
        labeled("Efeito de clique") {
            Choices(selection: $model.project.style.clickEffect, options: [
                Choice(ClickEffect.none, "Nenhum", "nosign"),
                Choice(.circle, "Círculo", "circle.fill"),
                Choice(.ripple, "Onda", "dot.radiowaves.left.and.right"),
            ], tall: true)
        }
        slider("Rapidez das animações", "speedometer", $model.project.style.springStiffness, 50...350)
    }

    @ViewBuilder private var zoomTab: some View {
        HStack {
            Button { model.addZoom() } label: { Label("Adicionar", systemImage: "plus.magnifyingglass") }
                .buttonStyle(EduButtonStyle())
                .help("Adiciona um zoom onde está o marcador")
            Button { model.regenerateZooms() } label: { Label("Automático", systemImage: "wand.and.stars") }
                .buttonStyle(EduButtonStyle())
                .help("Recria os zooms a partir dos seus cliques")
        }
        if let index = model.project.zooms.firstIndex(where: { $0.id == model.selectedZoom }) {
            let zoom = Binding<Zoom>(
                get: { model.project.zooms.indices.contains(index) ? model.project.zooms[index] : Zoom(start: 0, end: 0) },
                set: { if model.project.zooms.indices.contains(index) { model.project.zooms[index] = $0 } })
            Theme.line.frame(height: 1)
            slider("Nível do zoom (\(String(format: "%.1f", zoom.wrappedValue.level))×)", "plus.magnifyingglass",
                   zoom.level, 1.1...4)
            Choices(selection: zoom.mode, options: [
                Choice(.auto, "Segue o mouse", "cursorarrow.motionlines"),
                Choice(.manual, "Ponto fixo", "scope"),
            ], tall: true)
            if zoom.wrappedValue.mode == .manual {
                slider("Horizontal", "arrow.left.and.right", zoom.targetX, 0...1)
                slider("Vertical", "arrow.up.and.down", zoom.targetY, 0...1)
            }
            EduSwitch(title: "Sem animação (corte seco)", icon: "bolt", isOn: zoom.instant)
            Button { model.removeSelectedZoom() } label: { Label("Remover zoom", systemImage: "trash") }
                .buttonStyle(EduButtonStyle())
        } else {
            empty("hand.point.up.left", "Clique num bloco laranja da linha do tempo para editar.")
        }
    }

    @ViewBuilder private var audioTab: some View {
        if model.project.micFile == nil && model.project.systemAudioFile == nil {
            empty("speaker.slash", "Essa gravação não tem áudio.")
        }
        if model.project.micFile != nil {
            EduSwitch(title: "Silenciar microfone", icon: "mic.slash", isOn: $model.project.style.muteMicrophone)
        }
        if model.project.systemAudioFile != nil {
            EduSwitch(title: "Silenciar som do computador", icon: "speaker.slash",
                      isOn: $model.project.style.muteSystemAudio)
        }
    }

    private var transport: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Button { model.cutMode.toggle() } label: { Label("Cortar", systemImage: "scissors") }
                    .buttonStyle(EduButtonStyle(kind: model.isCutting ? .active : .normal))
                    .help("Clique aqui e depois no clipe. Atalhos: C ou Option + clique")
                Button { model.addZoom() } label: { Label("Zoom", systemImage: "plus.magnifyingglass") }
                    .buttonStyle(EduButtonStyle())
                    .help("Adiciona um zoom onde está o marcador")
                Button { model.deleteSelection() } label: { Label("Apagar", systemImage: "trash") }
                    .buttonStyle(EduButtonStyle())
                    .disabled(model.selectedZoom == nil && (model.selectedClip == nil || model.project.segments.count < 2))
                    .help("Apagar o que está selecionado (Delete)")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 16) {
                Text(clock(model.hover ?? model.current)).monospacedDigit().frame(width: 56, alignment: .trailing)
                Button { model.seek(0) } label: { Image(systemName: "backward.end.fill") }
                    .buttonStyle(.plain)
                    .help("Voltar ao começo")
                Button { model.togglePlay() } label: {
                    Image(systemName: model.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 30))
                }
                .buttonStyle(.plain)
                .help("Tocar ou pausar (Espaço)")
                Button { model.seek(model.project.outputDuration) } label: { Image(systemName: "forward.end.fill") }
                    .buttonStyle(.plain)
                    .help("Ir ao fim")
                Text(clock(model.project.outputDuration)).monospacedDigit().foregroundColor(Theme.dim)
                    .frame(width: 56, alignment: .leading)
            }
            Text("C corta  ·  ⌥ + clique corta")
                .font(.caption)
                .foregroundColor(Theme.dim)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private func positionButton(_ x: Double, _ y: Double) -> some View {
        let selected = model.project.style.cameraX == x && model.project.style.cameraY == y
        return Button {
            model.project.style.cameraX = x
            model.project.style.cameraY = y
        } label: {
            Circle().fill(selected ? Theme.accent : Color.white.opacity(0.25))
                .frame(width: 12, height: 12)
                .frame(width: 70, height: 20)
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func slider(_ title: String, _ icon: String, _ value: Binding<Double>,
                        _ range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 11)).foregroundColor(Theme.dim).frame(width: 16)
                Text(title)
            }
            EduSlider(value: value, range: range)
        }
    }

    private func labeled<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundColor(Theme.dim)
            content()
        }
    }

    private func empty(_ icon: String, _ text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.title3)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundColor(Theme.dim)
    }

    private func chooseImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.directoryURL = URL(fileURLWithPath: "/System/Library/Desktop Pictures")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // Keep a copy inside the project so it stays self-contained.
        let name = "background-\(url.lastPathComponent)"
        let copy = model.folder.appendingPathComponent(name)
        do {
            if !FileManager.default.fileExists(atPath: copy.path) {
                try FileManager.default.copyItem(at: url, to: copy)
            }
            model.project.style.imagePath = copy.path
        } catch {
            model.errorMessage = error.localizedDescription
        }
    }

    private func color(_ hex: String) -> Color {
        let c = ciColor(hex)
        return Color(red: Double(c.red), green: Double(c.green), blue: Double(c.blue))
    }

    private func hex(_ color: Color) -> String {
        let c = NSColor(color).usingColorSpace(.sRGB) ?? .black
        return String(format: "#%02X%02X%02X", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
    }

    private func clock(_ t: Double) -> String {
        let s = max(0, t)
        return String(format: "%d:%04.1f", Int(s) / 60, s.truncatingRemainder(dividingBy: 60))
    }
}
