import SwiftUI

/// The "Legendas" side panel: key, generation, look and the text of each line.
struct CaptionsTab: View {
    @ObservedObject var model: EditorModel
    @State private var hasKey = APIKey.exists
    @State private var typedKey = ""
    @AppStorage("captionKeywords") private var keywords = ""

    private var captions: [Caption] { model.project.captions ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if model.project.micFile == nil {
                note("mic.slash", "Essa gravação não tem microfone. Ligue o microfone na barra antes de gravar.")
            } else {
                key
                if hasKey { generate }
            }
            if !captions.isEmpty {
                Theme.line.frame(height: 1)
                look
                Theme.line.frame(height: 1)
                list
            }
        }
    }

    @ViewBuilder private var key: some View {
        if hasKey {
            HStack(spacing: 8) {
                Image(systemName: "key")
                Text("Chave da OpenAI salva").foregroundColor(Theme.dim)
                Spacer()
                Button("Trocar") {
                    APIKey.delete()
                    hasKey = false
                }
                .buttonStyle(EduButtonStyle())
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Label("Sua chave da OpenAI", systemImage: "key")
                SecureField("sk-…", text: $typedKey).textFieldStyle(.roundedBorder)
                HStack {
                    Button("Salvar chave") {
                        do {
                            try APIKey.save(typedKey.trimmingCharacters(in: .whitespacesAndNewlines))
                            typedKey = ""
                            hasKey = true
                            model.blur()
                        } catch {
                            model.errorMessage = error.localizedDescription
                        }
                    }
                    .buttonStyle(EduButtonStyle())
                    .disabled(typedKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Spacer()
                    Link("Criar chave", destination: URL(string: "https://platform.openai.com/api-keys")!)
                        .foregroundColor(Theme.accent)
                }
                small("Fica guardada no Chaveiro do Mac. A OpenAI cobra cerca de US$ 0,0045 por minuto de áudio.")
            }
        }
    }

    @ViewBuilder private var generate: some View {
        VStack(alignment: .leading, spacing: 8) {
            small("Nomes e marcas que aparecem na fala (separados por vírgula)")
            TextField("Vercel, Supabase…", text: $keywords).textFieldStyle(.roundedBorder)
            if let status = model.transcription {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(status).monospacedDigit()
                    Spacer()
                    Button("Cancelar") { model.cancelCaptions() }.buttonStyle(EduButtonStyle())
                }
            } else {
                Button { model.generateCaptions(keywords: keywords) } label: {
                    Label(captions.isEmpty ? "Gerar legendas" : "Gerar de novo", systemImage: "captions.bubble")
                }
                .buttonStyle(EduButtonStyle(kind: captions.isEmpty ? .primary : .normal))
            }
            small("O áudio do microfone é enviado para a OpenAI.")
        }
    }

    @ViewBuilder private var look: some View {
        EduSwitch(title: "Mostrar legendas", icon: "captions.bubble",
                  isOn: Binding(get: { model.project.style.hideCaptions != true },
                                set: { model.project.style.hideCaptions = $0 ? nil : true }))
        VStack(alignment: .leading, spacing: 6) {
            Label("Tamanho do texto", systemImage: "textformat.size")
            EduSlider(value: Binding(get: { model.project.style.captionSize ?? 0.048 },
                                     set: { model.project.style.captionSize = $0 }),
                      range: 0.03...0.08)
        }
        Choices(selection: Binding(get: { model.project.style.captionY ?? 1 },
                                   set: { model.project.style.captionY = $0 == 1 ? nil : $0 }),
                options: [
                    Choice(0.12, "Em cima", "arrow.up.to.line"),
                    Choice(0.5, "Meio", "arrow.up.and.down"),
                    Choice(1.0, "Embaixo", "arrow.down.to.line"),
                ], tall: true)
    }

    private var list: some View {
        let now = model.project.sourceTime(model.hover ?? model.current)
        // Lines inside removed parts never show, so they are not listed.
        let visible = captions.filter {
            model.project.outputTime($0.end) - model.project.outputTime($0.start) > 0.05
        }
        return LazyVStack(alignment: .leading, spacing: 6) {
            small("Clique no tempo para ir até a frase. Edite o texto à vontade.")
            ForEach(visible) { caption in
                let playing = now >= caption.start && now < caption.end
                HStack(alignment: .top, spacing: 6) {
                    Button {
                        model.blur()
                        model.seek(model.project.outputTime(caption.start) + 0.02)
                    } label: {
                        Text(clock(model.project.outputTime(caption.start)))
                            .font(.caption.monospacedDigit())
                            .foregroundColor(playing ? Theme.accent : Theme.dim)
                            .frame(width: 34, alignment: .leading)
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    TextField("", text: text(caption.id), axis: .vertical)
                        .textFieldStyle(.plain)
                        .lineLimit(1...3)
                        .padding(6)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Theme.raised))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(playing ? Theme.accent : Color.clear, lineWidth: 1))
                    Button { model.removeCaption(caption.id) } label: {
                        Image(systemName: "xmark").font(.caption).foregroundColor(Theme.dim)
                            .padding(.vertical, 7)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Apagar esta legenda")
                }
            }
        }
    }

    private func text(_ id: UUID) -> Binding<String> {
        Binding(get: { model.project.captions?.first { $0.id == id }?.text ?? "" },
                set: { value in
                    guard let i = model.project.captions?.firstIndex(where: { $0.id == id }),
                          model.project.captions?[i].text != value else { return }
                    model.project.captions?[i].text = value
                })
    }

    private func small(_ text: String) -> some View {
        Text(text).font(.caption).foregroundColor(Theme.dim).fixedSize(horizontal: false, vertical: true)
    }

    private func note(_ icon: String, _ text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.title3)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundColor(Theme.dim)
    }

    private func clock(_ t: Double) -> String {
        String(format: "%d:%02d", Int(t) / 60, Int(t) % 60)
    }
}
