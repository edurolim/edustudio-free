# EduStudio

Gravador de tela com edição automática para Mac. Você grava, ajusta uma coisa aqui e ali e o vídeo está pronto.

> [!IMPORTANT]
> **Somente para uso pessoal. Proibido comercializar.** Você não pode vender, cobrar, redistribuir nem incluir este software em produto ou serviço comercial. Veja a [licença](LICENSE).

- Zoom automático nos cliques, com movimento suave
- Câmera e microfone junto com a tela
- Vídeo vertical (9:16) para Reels, além de 16:9, 1:1, 4:3 e 3:4
- Cortes com atalho ou tesoura, com desfazer
- Legendas automáticas em português (com sua chave da OpenAI)
- Exporta MP4 e GIF

## Baixar

**[Baixar o EduStudio.dmg](../../releases/latest/download/EduStudio.dmg)**

Precisa de macOS 13 ou mais novo. Feito para Macs com chip Apple e Intel; testado apenas em chip Apple com macOS 27. **Não há versão para Windows.**

### Instalar

1. Abra o `EduStudio.dmg` e arraste o **EduStudio** para **Aplicativos**.
2. Abra o EduStudio. O macOS vai avisar que não conseguiu verificar o app, porque ele não é registrado na Apple.
3. Vá em **Ajustes do Sistema › Privacidade e Segurança**, role até o aviso sobre o EduStudio e clique em **Abrir Mesmo Assim**. Só precisa na primeira vez.

### Permissões

O app abre a tela **Antes de gravar** e pede Gravação de Tela, Câmera e Microfone. Depois de liberar a Gravação de Tela, clique em **Reabrir o app**. Se o macOS mostrar um aviso sobre "ignorar o seletor de janelas", clique em **Permitir**.

Para ver essa tela de novo: menu Arquivo › Permissões.

## Uso

1. Escolha Tela, Janela ou Área, câmera, microfone e áudio do sistema.
2. **Gravar**. Para parar, clique no cronômetro na barra de menus.
3. O editor abre com os zooms automáticos prontos. Ajuste e **Exportar**.

Projetos ficam em `~/Movies/EduStudio`, uma pasta por gravação. Para reabrir, escolha a pasta no botão de projetos. Ele também importa um `.screenstudio` (cria uma cópia, o original não muda).

### Vídeo vertical

Escolha **9:16 Reels** acima do vídeo. Com câmera, a gravação aparece inteira em cima e a câmera embaixo. Sem câmera, a tela preenche o vídeo e acompanha o mouse. Em **Tela no vídeo** dá para trocar entre `Inteira`, `Maior` e `Cheia`.

### Legendas

Aba **Legendas** do editor. Precisa de uma chave de API da OpenAI e de microfone na gravação. O EduStudio corta o áudio nas pausas e envia frase por frase ao modelo `gpt-transcribe` (cerca de US$ 0,0045 por minuto, cobrado na sua conta). O texto pode ser corrigido antes de exportar.

### Atalhos do editor

| Ação | Atalho |
|---|---|
| Cortar onde está o mouse (ou o marcador laranja) | `C` |
| Cortar clicando | `Option` + clique, ou o botão de tesoura |
| Apagar clipe ou zoom selecionado | `Delete` |
| Desfazer / refazer | `⌘Z` ou `Ctrl+Z` / `⇧⌘Z` |
| Tocar / pausar | `Espaço` |

A bolinha branca com tesoura desfaz aquele corte. Fechar o editor não apaga nada: tudo é salvo sozinho.

## Privacidade

Gravações ficam no seu Mac. A única coisa que sai dele é o áudio do microfone, enviado à OpenAI quando você pede legendas. A chave da OpenAI fica no Chaveiro do Mac.

## Compilar do código

Precisa só das Command Line Tools (`xcode-select --install`), sem Xcode.

```bash
./build.sh
```

```bash
open ~/Applications/EduStudio.app
```

`./dist.sh` gera o instalador em `dist/EduStudio.dmg`.

A assinatura usa o certificado local "EduStudio Local" se ele existir no Chaveiro. Sem ele, a assinatura é ad-hoc e o macOS pede as permissões de novo a cada compilação.

| Arquivo em `Sources/` | Função |
|---|---|
| `Recorder.swift` | Captura tela, câmera, áudio e mouse |
| `Motion.swift` | Auto-zoom e suavização |
| `Renderer.swift` | Desenha cada quadro e as legendas |
| `Composition.swift` | Monta a linha do tempo (prévia e exportação) |
| `Captions.swift`, `CaptionsTab.swift` | Legendas |
| `Exporter.swift` | MP4 e GIF |
| `EditorView.swift`, `TimelineView.swift` | Editor |
| `RecorderBar.swift`, `App.swift` | Barra de gravação e ciclo do app |

## Licença

[Uso pessoal, não comercial](LICENSE). Vender, usar comercialmente o software ou redistribuí-lo exige autorização por escrito. Os vídeos que você grava são seus.
