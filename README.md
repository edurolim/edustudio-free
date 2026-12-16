# EduStudio

Gravador de tela com edição automática para Mac e Windows. Você grava, ajusta uma coisa aqui e ali e o vídeo está pronto.

> [!IMPORTANT]
> **Somente para uso pessoal. Proibido comercializar.** Você não pode vender, cobrar, redistribuir nem incluir este software em produto ou serviço comercial. Veja a [licença](LICENSE).

- Zoom automático nos cliques, com movimento suave
- Câmera e microfone junto com a tela
- Vídeo vertical (9:16) para Reels, além de 16:9, 1:1, 4:3 e 3:4
- Cortes com atalho ou tesoura, com desfazer
- Legendas automáticas em português (com sua chave da OpenAI)
- Exporta MP4 e GIF

## Baixar

| Seu computador | Baixe |
|---|---|
| **Mac** | **[EduStudio.dmg](../../releases/latest/download/EduStudio.dmg)** |
| **Windows** (beta) | **[EduStudio-Windows-Setup.exe](../../releases/latest/download/EduStudio-Windows-Setup.exe)** |

### No Mac

Precisa de macOS 13 ou mais novo. Feito para Macs com chip Apple e Intel; testado apenas em chip Apple com macOS 27.

1. Abra o `EduStudio.dmg` e arraste o **EduStudio** para **Aplicativos**.
2. Abra o EduStudio. O macOS vai avisar que não conseguiu verificar o app, porque ele não é registrado na Apple.
3. Vá em **Ajustes do Sistema › Privacidade e Segurança**, role até o aviso sobre o EduStudio e clique em **Abrir Mesmo Assim**. Só precisa na primeira vez.

O app abre a tela **Antes de gravar** e pede Gravação de Tela, Câmera e Microfone. Depois de liberar a Gravação de Tela, clique em **Reabrir o app**. Se o macOS mostrar um aviso sobre "ignorar o seletor de janelas", clique em **Permitir**. Para ver essa tela de novo: menu Arquivo › Permissões.

### No Windows

Precisa de Windows 10 (versão 2004 ou mais nova) ou Windows 11, 64 bits.

1. Abra o `EduStudio-Windows-Setup.exe`.
2. Se aparecer **O Windows protegeu o computador**, clique em **Mais informações** e em **Executar assim mesmo**. Acontece porque o app não tem certificado pago.
3. Siga o instalador e abra o **EduStudio**.

Se a câmera ou o microfone não aparecerem, libere em **Configurações › Privacidade e segurança**. Nas edições "N" do Windows é preciso instalar o **Media Feature Pack**.

> A versão Windows é **beta**: é testada automaticamente a cada alteração em um Windows Server no GitHub (grava, edita e exporta), mas ainda não em um PC comum com câmera e microfone de verdade. Se algo falhar, abra uma [issue](../../issues).

## O que tem neste repositório

| Pasta | O que é |
|---|---|
| [`mac/`](mac) | App do Mac (Swift) |
| [`windows/`](windows) | App do Windows (Electron e C#) |

Para só usar o app não precisa baixar o código: use os links de [Baixar](#baixar).

## Uso

1. Escolha Tela, Janela ou Área, câmera, microfone e áudio do sistema.
2. **Gravar**. Para parar: no Mac, clique no cronômetro na barra de menus; no Windows, clique em **Parar** ou use `Ctrl+Shift+S`.
3. O editor abre com os zooms automáticos prontos. Ajuste e **Exportar**.

Projetos ficam em `~/Movies/EduStudio` (Mac) ou `Vídeos\EduStudio` (Windows), uma pasta por gravação. Para reabrir, escolha a pasta no botão de projetos. No Mac ele também importa um `.screenstudio` (cria uma cópia, o original não muda).

### Vídeo vertical

Escolha **9:16 Reels** acima do vídeo. Com câmera, a gravação aparece inteira em cima e a câmera embaixo. Sem câmera, a tela preenche o vídeo e acompanha o mouse. Em **Tela no vídeo** dá para trocar entre `Inteira`, `Maior` e `Cheia`.

### Legendas

Aba **Legendas** do editor. Precisa de uma chave de API da OpenAI e de microfone na gravação. O EduStudio corta o áudio nas pausas e envia frase por frase ao modelo `gpt-transcribe` (cerca de US$ 0,0045 por minuto, cobrado na sua conta). O texto pode ser corrigido antes de exportar.

### Atalhos do editor

| Ação | Atalho |
|---|---|
| Cortar onde está o mouse (ou o marcador laranja) | `C` |
| Cortar clicando | `Option` (Mac) ou `Alt` (Windows) + clique, ou o botão de tesoura |
| Apagar clipe ou zoom selecionado | `Delete` |
| Desfazer / refazer | `⌘Z` / `⇧⌘Z` (Mac), `Ctrl+Z` / `Ctrl+Shift+Z` (Windows) |
| Tocar / pausar | `Espaço` |

A bolinha branca com tesoura desfaz aquele corte. Fechar o editor não apaga nada: tudo é salvo sozinho.

## Privacidade

Gravações ficam no seu computador. A única coisa que sai dele é o áudio do microfone, enviado à OpenAI quando você pede legendas. A chave da OpenAI fica no Chaveiro (Mac) ou protegida pelo próprio Windows.

## Compilar do código

### Mac

Precisa só das Command Line Tools (`xcode-select --install`), sem Xcode.

```bash
cd mac
```

```bash
./build.sh
```

```bash
open ~/Applications/EduStudio.app
```

`./dist.sh` (dentro de `mac/`) gera o instalador em `mac/dist/EduStudio.dmg`.

A assinatura usa o certificado local "EduStudio Local" se ele existir no Chaveiro. Sem ele, a assinatura é ad-hoc e o macOS pede as permissões de novo a cada compilação.

| Arquivo em `mac/Sources/` | Função |
|---|---|
| `Recorder.swift` | Captura tela, câmera, áudio e mouse |
| `Motion.swift` | Auto-zoom e suavização |
| `Renderer.swift` | Desenha cada quadro e as legendas |
| `Composition.swift` | Monta a linha do tempo (prévia e exportação) |
| `Captions.swift`, `CaptionsTab.swift` | Legendas |
| `Exporter.swift` | MP4 e GIF |
| `EditorView.swift`, `TimelineView.swift` | Editor |
| `RecorderBar.swift`, `App.swift` | Barra de gravação e ciclo do app |

### Windows

O instalador é gerado pelo [GitHub Actions](.github/workflows/windows.yml). Para compilar em um Windows, com Node 22 e .NET SDK:

```powershell
cd windows
dotnet build native/edustudio-capture.csproj -c Release -p:Platform=x64 -o native/out
npm ci
npm run dist
```

| Pasta em `windows/` | Função |
|---|---|
| `native/` | Gravador de tela, mouse e cliques (C#) |
| `main/` | Janelas, arquivos e legendas |
| `ui/` | Barra de gravação e editor |
| `ui/lib/` | Auto-zoom, desenho de cada quadro e exportação (mesmas regras do Mac) |

Componentes de terceiros: [THIRD_PARTY.md](windows/THIRD_PARTY.md).

## Licença

[Uso pessoal, não comercial](LICENSE). Vender, usar comercialmente o software ou redistribuí-lo exige autorização por escrito. Os vídeos que você grava são seus.
