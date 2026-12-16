import AVFoundation
import AppKit
import Combine
import SwiftUI

/// The part of a project that the user can change, and therefore undo.
private struct Edits: Equatable {
    var zooms: [Zoom]
    var clips: [Clip]
    var style: Style
    var captions: [Caption]?

    init(_ project: Project) {
        zooms = project.zooms
        clips = project.segments
        style = project.style
        captions = project.captions
    }
}

@MainActor
final class EditorModel: ObservableObject {
    let folder: URL
    let player = AVPlayer()
    @Published var project: Project
    @Published var selectedZoom: UUID?
    @Published var selectedClip: Int?
    /// Playhead, in output time (after cuts).
    @Published var current = 0.0
    /// Where the mouse is over the timeline, in output time. The preview shows this frame.
    @Published var hover: Double?
    /// Scissors tool, turned on by its button.
    @Published var cutMode = false
    @Published var optionDown = false
    @Published var isPlaying = false
    /// What the transcription is doing, while it runs.
    @Published var transcription: String?
    @Published var exportProgress: Double?
    @Published var errorMessage: String?
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    weak var window: NSWindow?

    var isCutting: Bool { cutMode || optionDown }

    private var transcriptionTask: Task<Void, Never>?
    private var timeline: Timeline?
    private var observers: Set<AnyCancellable> = []
    private var timeObserver: Any?
    private var keyMonitor: Any?
    private var loadedClips: [Clip] = []
    private var settled: Edits
    private var undoStack: [Edits] = []
    private var redoStack: [Edits] = []

    init(project: Project, folder: URL) {
        self.project = project
        self.folder = folder
        self.settled = Edits(project)

        // Re-render the preview (and save) shortly after any edit.
        $project.dropFirst()
            .debounce(for: .milliseconds(120), scheduler: DispatchQueue.main)
            .sink { [weak self] value in self?.apply(value) }
            .store(in: &observers)
        // One undo step per pause in editing, so dragging a slider is a single step.
        $project.dropFirst()
            .debounce(for: .milliseconds(450), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.commit() }
            .store(in: &observers)
        player.publisher(for: \.timeControlStatus)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in self?.isPlaying = status != .paused }
            .store(in: &observers)
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] t in
            Task { @MainActor in
                guard let self = self, self.isPlaying else { return }
                self.current = t.seconds
            }
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self = self else { return event }
            return self.handle(event) ? nil : event
        }
        Task { await reload() }
    }

    // MARK: Preview

    private func previewSize(_ project: Project, _ timeline: Timeline) -> CGSize {
        Renderer.outputSize(style: project.style, source: timeline.sourceSize, height: 900)
    }

    private func reload() async {
        let project = self.project
        do {
            let timeline = try await Timeline.build(project: project, folder: folder)
            self.timeline = timeline
            loadedClips = project.segments
            let item = AVPlayerItem(asset: timeline.composition)
            item.videoComposition = timeline.videoComposition(project: project,
                                                              size: previewSize(project, timeline), fps: 60)
            item.audioMix = timeline.mix(style: project.style)
            player.replaceCurrentItem(with: item)
            seek(current)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func apply(_ project: Project) {
        do { try project.save(to: folder) } catch { errorMessage = error.localizedDescription }
        if project.segments != loadedClips {
            player.pause()
            Task { await reload() }
        } else if let timeline = timeline, let item = player.currentItem {
            item.videoComposition = timeline.videoComposition(project: project,
                                                              size: previewSize(project, timeline), fps: 60)
            item.audioMix = timeline.mix(style: project.style)
        }
    }

    private func show(_ t: Double) {
        player.seek(to: time(t), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func seek(_ t: Double) {
        current = min(max(t, 0), project.outputDuration)
        show(current)
    }

    func hover(at t: Double?) {
        let clamped = t.map { min(max($0, 0), project.outputDuration) }
        hover = clamped
        if !isPlaying { show(clamped ?? current) }
    }

    func togglePlay() {
        if isPlaying {
            player.pause()
        } else {
            if current >= project.outputDuration - 0.05 { current = 0 }
            show(current)
            player.play()
        }
    }

    // MARK: Undo

    private func commit() {
        let now = Edits(project)
        guard now != settled else { return }
        undoStack.append(settled)
        if undoStack.count > 200 { undoStack.removeFirst() }
        redoStack = []
        settled = now
        updateHistoryFlags()
    }

    /// An action that is always its own undo step.
    private func edit(_ change: (inout Project) -> Void) {
        commit()
        var copy = project
        change(&copy)
        project = copy
        commit()
    }

    func undo() {
        commit()
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(settled)
        restore(previous)
    }

    func redo() {
        commit()
        guard let next = redoStack.popLast() else { return }
        undoStack.append(settled)
        restore(next)
    }

    private func restore(_ edits: Edits) {
        settled = edits
        var copy = project
        copy.zooms = edits.zooms
        copy.segments = edits.clips
        copy.style = edits.style
        copy.captions = edits.captions
        project = copy
        selectedClip = nil
        selectedZoom = nil
        current = min(current, copy.outputDuration)
        updateHistoryFlags()
    }

    private func updateHistoryFlags() {
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
    }

    // MARK: Cuts

    /// Splits the clip under the given output time in two.
    func cut(at output: Double) {
        let source = project.sourceTime(output)
        var clips = project.segments
        guard let i = clips.firstIndex(where: { source > $0.start + 0.1 && source < $0.end - 0.1 }) else { return }
        let end = clips[i].end
        clips[i].end = source
        clips.insert(Clip(start: source, end: end), at: i + 1)
        edit { $0.segments = clips }
        selectedZoom = nil
        selectedClip = i + 1
    }

    /// Joins clip `index` with the next one, bringing back anything removed between them.
    func joinCut(after index: Int) {
        var clips = project.segments
        guard index >= 0, index + 1 < clips.count else { return }
        clips[index].end = clips[index + 1].end
        clips.remove(at: index + 1)
        edit { $0.segments = clips }
        selectedClip = nil
    }

    func setClip(_ index: Int, _ clip: Clip) {
        var clips = project.segments
        guard clips.indices.contains(index) else { return }
        clips[index] = clip
        edit { $0.segments = clips }
        current = min(current, project.outputDuration)
    }

    func deleteSelection() {
        if selectedZoom != nil {
            removeSelectedZoom()
        } else if let i = selectedClip {
            var clips = project.segments
            guard clips.count > 1, clips.indices.contains(i) else { return }
            let position = project.outputTime(clips[i].start)
            clips.remove(at: i)
            edit { $0.segments = clips }
            selectedClip = nil
            current = min(position, project.outputDuration)
        }
    }

    // MARK: Zooms

    func addZoom() {
        let start = min(project.sourceTime(current), max(0, project.duration - 0.5))
        let next = project.zooms.map(\.start).filter { $0 > start }.min() ?? project.duration
        guard !project.zooms.contains(where: { start >= $0.start && start < $0.end }), next - start > 0.4 else { return }
        let zoom = Zoom(start: start, end: min(start + 3, next))
        edit { $0.zooms.append(zoom) }
        selectedClip = nil
        selectedZoom = zoom.id
    }

    func removeSelectedZoom() {
        let id = selectedZoom
        edit { $0.zooms.removeAll { $0.id == id } }
        selectedZoom = nil
    }

    func regenerateZooms() {
        edit { $0.zooms = AutoZoom.generate(clicks: $0.clicks, duration: $0.duration) }
        selectedZoom = nil
    }

    // MARK: Captions

    func generateCaptions(keywords: String) {
        guard transcription == nil else { return }
        guard let key = APIKey.load() else {
            errorMessage = "Salve sua chave da OpenAI primeiro."
            return
        }
        transcription = "Preparando o áudio…"
        let project = self.project
        let folder = self.folder
        transcriptionTask = Task {
            do {
                let captions = try await Transcriber.generate(project: project, folder: folder, key: key,
                                                              keywords: keywords) { done, total in
                    Task { @MainActor in
                        if self.transcription != nil { self.transcription = "Transcrevendo \(done) de \(total)…" }
                    }
                }
                try Task.checkCancellation()
                if captions.isEmpty {
                    errorMessage = "Não encontrei fala no microfone."
                } else {
                    edit {
                        $0.captions = captions
                        $0.style.hideCaptions = nil
                    }
                }
            } catch {
                if !Task.isCancelled { errorMessage = error.localizedDescription }
            }
            transcription = nil
        }
    }

    func cancelCaptions() {
        transcriptionTask?.cancel()
        transcription = nil
    }

    func removeCaption(_ id: UUID) {
        edit { $0.captions?.removeAll { $0.id == id } }
    }

    /// Takes the keyboard back from a text field, so C and Space work on the timeline again.
    func blur() {
        if window?.firstResponder is NSTextView { window?.makeFirstResponder(nil) }
    }

    // MARK: Keyboard

    /// Returns true when the key was used.
    private func handle(_ event: NSEvent) -> Bool {
        guard let window = window, event.window === window, window.attachedSheet == nil,
              !(window.firstResponder is NSTextView) else { return false }
        if event.type == .flagsChanged {
            optionDown = event.modifierFlags.contains(.option)
            return false
        }
        let command = event.modifierFlags.contains(.command) || event.modifierFlags.contains(.control)
        let key = event.charactersIgnoringModifiers?.lowercased()
        if command && key == "z" {
            if event.modifierFlags.contains(.shift) { redo() } else { undo() }
        } else if !command && event.keyCode == 49 {
            togglePlay()
        } else if !command && key == "c" {
            cut(at: hover ?? current)
        } else if !command && (event.keyCode == 51 || event.keyCode == 117) {
            deleteSelection()
        } else if event.keyCode == 53 && cutMode {
            cutMode = false
        } else {
            return false
        }
        return true
    }

    // MARK: Export

    func export(_ settings: ExportSettings) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(project.name).\(settings.format.rawValue.lowercased())"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        player.pause()
        exportProgress = 0
        let project = self.project
        let folder = self.folder
        Task.detached {
            do {
                try await Exporter.export(project: project, folder: folder, to: url, settings: settings) { p in
                    Task { @MainActor in if self.exportProgress != nil { self.exportProgress = p } }
                }
                await MainActor.run {
                    self.exportProgress = nil
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            } catch {
                await MainActor.run {
                    self.exportProgress = nil
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    func close() {
        cancelCaptions()
        player.pause()
        if let observer = timeObserver { player.removeTimeObserver(observer) }
        timeObserver = nil
        if let monitor = keyMonitor { NSEvent.removeMonitor(monitor) }
        keyMonitor = nil
        try? project.save(to: folder)
    }
}
