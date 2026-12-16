// The editor window. Same tabs, controls and shortcuts as the Mac version.

import { button, choices, h, icon, slider, toggle } from './dom.js';
import {
  aspectRatios,
  autoZooms,
  gradientPresets,
  newZoom,
  outputDuration,
  outputTime,
  segments,
  setSegments,
  sourceTime,
} from './lib/model.js';
import { exportVideo } from './lib/export.js';
import { keptSpans, lines, loadSpeech, phrases, wav } from './lib/captions.js';
import { Preview } from './preview.js';
import { Timeline } from './timeline.js';

const TABS = [
  ['background', 'Fundo', 'background'],
  ['camera', 'Câmera', 'camera'],
  ['cursor', 'Cursor', 'cursor'],
  ['zoom', 'Zoom', 'zoom'],
  ['audio', 'Áudio', 'sound'],
  ['captions', 'Legendas', 'captions'],
];

const clock = (t) => `${Math.floor(Math.max(0, t) / 60)}:${(Math.max(0, t) % 60).toFixed(1).padStart(4, '0')}`;
const cleanError = (error) => error.message.replace(/^Error invoking remote method '[^']+': (Error: )?/, '');

class Editor {
  constructor({ id, project, urls }) {
    this.id = id;
    this.project = project;
    this.urls = urls;
    this.tab = 'background';
    this.selectedZoom = null;
    this.selectedClip = null;
    this.current = 0;
    this.hover = null;
    this.cutMode = false;
    this.altDown = false;
    this.exportProgress = null;
    this.transcription = null;
    this.hasKey = false;
    this.undoStack = [];
    this.redoStack = [];
    this.settled = this.edits();
    document.title = `${project.name} — EduStudio`;
    this.build();
    this.preview = new Preview(this.canvas, urls, () => this.project, (t) => this.tick(t));
    this.render();
    window.edu.keyStatus().then((has) => {
      this.hasKey = has;
      if (this.tab === 'captions') this.renderInspector();
    });
  }

  build() {
    this.header = h('header');
    this.formatBar = h('div', { class: 'format' });
    this.canvas = h('canvas', { width: 1600, height: 900 });
    this.rail = h('nav', { class: 'rail' });
    this.inspector = h('aside', { class: 'inspector' });
    this.transport = h('div', { class: 'transport' });
    const timelineRoot = h('div', { class: 'timeline' });
    this.dialog = h('dialog');
    document.body.replaceChildren(
      h(
        'div',
        { class: 'editor' },
        this.header,
        h(
          'div',
          { class: 'main' },
          h('div', { class: 'stage' }, this.formatBar, h('div', { class: 'preview' }, this.canvas)),
          this.rail,
          this.inspector,
        ),
        this.transport,
        timelineRoot,
      ),
      this.dialog,
    );
    this.timeline = new Timeline(timelineRoot, this);
    window.addEventListener('keydown', (e) => this.key(e));
    window.addEventListener('keyup', (e) => {
      if (e.key === 'Alt') {
        e.preventDefault();
        this.altDown = false;
        this.timeline.pins();
        this.renderTransport();
      }
    });
    window.addEventListener('beforeunload', () => this.save());
  }

  render() {
    this.renderHeader();
    this.renderFormat();
    this.renderRail();
    this.renderInspector();
    this.renderTransport();
    this.timeline.render();
  }

  // MARK: saving and undo

  edits() {
    const { zooms, style, captions } = this.project;
    return JSON.stringify({ zooms, clips: segments(this.project), style, captions: captions ?? null });
  }

  /** Call after any change to the project. `ui: false` keeps the side panel as it is. */
  changed({ ui = true } = {}) {
    clearTimeout(this.applyTimer);
    this.applyTimer = setTimeout(() => {
      this.save();
      this.preview.refresh();
    }, 80);
    // One undo step per pause in editing, so dragging a slider is a single step.
    clearTimeout(this.commitTimer);
    this.commitTimer = setTimeout(() => this.commit(), 450);
    if (ui) this.render();
    else {
      this.renderFormat();
      this.timeline.render();
    }
  }

  save() {
    window.edu.projectSave(this.id, this.project).catch((e) => this.alert(cleanError(e)));
  }

  commit() {
    clearTimeout(this.commitTimer);
    const now = this.edits();
    if (now === this.settled) return;
    this.undoStack.push(this.settled);
    if (this.undoStack.length > 200) this.undoStack.shift();
    this.redoStack = [];
    this.settled = now;
    this.renderHeader();
  }

  /** An action that is always its own undo step. */
  edit(change) {
    this.commit();
    change(this.project);
    this.changed();
    this.commit();
  }

  undo() {
    this.commit();
    const previous = this.undoStack.pop();
    if (!previous) return;
    this.redoStack.push(this.settled);
    this.restore(previous);
  }

  redo() {
    this.commit();
    const next = this.redoStack.pop();
    if (!next) return;
    this.undoStack.push(this.settled);
    this.restore(next);
  }

  restore(snapshot) {
    this.settled = snapshot;
    const { zooms, clips, style, captions } = JSON.parse(snapshot);
    this.project.zooms = zooms;
    setSegments(this.project, clips);
    this.project.style = style;
    if (captions) this.project.captions = captions;
    else delete this.project.captions;
    this.selectedClip = null;
    this.selectedZoom = null;
    this.current = Math.min(this.current, outputDuration(this.project));
    this.changed();
    clearTimeout(this.commitTimer);
  }

  // MARK: playback

  tick(output) {
    if (output !== null) this.current = output;
    this.timeline.pins();
    if (output === null || this.playingShown !== this.preview.playing) {
      this.playingShown = this.preview.playing;
      this.renderTransport();
    }
    if (this.timeLabel) this.timeLabel.textContent = clock(this.hover ?? this.current);
    if (this.tab === 'captions') this.markCaption();
  }

  seek(t) {
    this.current = Math.min(Math.max(t, 0), outputDuration(this.project));
    if (this.preview.playing) this.preview.pause();
    this.preview.show(sourceTime(this.project, this.current));
    this.tick(this.current);
  }

  hoverAt(t, alt = false) {
    this.hover = t;
    if (alt !== this.altDown) {
      this.altDown = alt;
      this.renderTransport();
    }
    if (!this.preview.playing) this.preview.show(sourceTime(this.project, t ?? this.current));
    this.tick(this.preview.playing ? null : this.current);
  }

  togglePlay() {
    if (this.preview.playing) return this.preview.pause();
    if (this.current >= outputDuration(this.project) - 0.05) this.current = 0;
    this.preview.play(this.current);
    this.renderTransport();
  }

  // MARK: cuts and zooms

  cutting(event) {
    return this.cutMode || event.altKey;
  }

  /** Splits the clip under the given output time in two. */
  cut(output) {
    const source = sourceTime(this.project, output);
    const clips = segments(this.project).map((c) => ({ ...c }));
    const i = clips.findIndex((c) => source > c.start + 0.1 && source < c.end - 0.1);
    if (i < 0) return;
    const end = clips[i].end;
    clips[i].end = source;
    clips.splice(i + 1, 0, { start: source, end });
    this.selectedZoom = null;
    this.selectedClip = i + 1;
    this.edit((p) => setSegments(p, clips));
  }

  undoCut(after) {
    const clips = segments(this.project).map((c) => ({ ...c }));
    if (after < 0) return this.setClip(0, { start: 0, end: clips[0].end });
    if (after === clips.length - 1) return this.setClip(after, { start: clips[after].start, end: this.project.duration });
    clips[after].end = clips[after + 1].end;
    clips.splice(after + 1, 1);
    this.selectedClip = null;
    this.edit((p) => setSegments(p, clips));
  }

  setClip(index, clip) {
    const clips = segments(this.project).map((c) => ({ ...c }));
    clips[index] = clip;
    this.edit((p) => setSegments(p, clips));
    this.current = Math.min(this.current, outputDuration(this.project));
    this.timeline.pins();
  }

  selectClip(index) {
    this.selectedZoom = null;
    this.selectedClip = index;
    this.render();
  }

  selectZoom(id) {
    this.selectedClip = null;
    this.selectedZoom = id;
    this.tab = 'zoom';
    this.render();
  }

  changeZoom(id, change) {
    const zoom = this.project.zooms.find((z) => z.id === id);
    if (!zoom) return;
    change(zoom);
    this.changed({ ui: false });
  }

  canDelete() {
    return !!this.selectedZoom || (this.selectedClip !== null && segments(this.project).length > 1);
  }

  deleteSelection() {
    if (this.selectedZoom) return this.removeZoom();
    const clips = segments(this.project).map((c) => ({ ...c }));
    const i = this.selectedClip;
    if (i === null || clips.length < 2 || !clips[i]) return;
    const position = outputTime(this.project, clips[i].start);
    clips.splice(i, 1);
    this.selectedClip = null;
    this.edit((p) => setSegments(p, clips));
    this.seek(position);
  }

  addZoom() {
    const project = this.project;
    const start = Math.min(sourceTime(project, this.current), Math.max(0, project.duration - 0.5));
    const later = project.zooms.map((z) => z.start).filter((s) => s > start);
    const next = later.length ? Math.min(...later) : project.duration;
    if (project.zooms.some((z) => start >= z.start && start < z.end) || !(next - start > 0.4)) return;
    const zoom = newZoom({ start, end: Math.min(start + 3, next) });
    this.selectedClip = null;
    this.selectedZoom = zoom.id;
    this.tab = 'zoom';
    this.edit((p) => p.zooms.push(zoom));
  }

  removeZoom() {
    const id = this.selectedZoom;
    this.selectedZoom = null;
    this.edit((p) => (p.zooms = p.zooms.filter((z) => z.id !== id)));
  }

  regenerateZooms() {
    this.selectedZoom = null;
    this.edit((p) => (p.zooms = autoZooms(p.clicks, p.duration)));
  }

  // MARK: keyboard

  blur() {
    if (document.activeElement?.matches('input, textarea, select')) document.activeElement.blur();
  }

  key(e) {
    if (this.dialog.open) return;
    if (e.key === 'Alt') {
      e.preventDefault();
      this.altDown = true;
      this.timeline.pins();
      this.renderTransport();
      return;
    }
    if (e.target.matches?.('textarea, input[type="text"], input[type="password"]')) return;
    const command = e.ctrlKey || e.metaKey;
    const key = e.key.toLowerCase();
    if (command && key === 'z') e.shiftKey ? this.redo() : this.undo();
    else if (command && key === 'y') this.redo();
    else if (command) return;
    else if (e.code === 'Space') this.togglePlay();
    else if (key === 'c') this.cut(this.hover ?? this.current);
    else if (e.key === 'Delete' || e.key === 'Backspace') this.deleteSelection();
    else if (e.key === 'Escape' && this.cutMode) this.toggleCut();
    else return;
    e.preventDefault();
  }

  toggleCut() {
    this.cutMode = !this.cutMode;
    this.renderTransport();
    this.timeline.pins();
  }

  // MARK: header and toolbars

  renderHeader() {
    const exporting = this.exportProgress !== null;
    this.progressBar = h('progress', { max: 1, value: this.exportProgress || 0 });
    this.progressText = h('span', {}, `${Math.floor((this.exportProgress || 0) * 100)}%`);
    this.header.replaceChildren(
      icon('film', 'dim'),
      h('strong', {}, this.project.name),
      h('span', { class: 'small' }, 'Salvo automaticamente'),
      h('span', { class: 'grow' }),
      button('Nova gravação', 'record', () => window.edu.showRecorder()),
      button('Desfazer', 'undo', () => this.undo(), { title: 'Desfazer (Ctrl+Z)', disabled: !this.undoStack.length }),
      button('Refazer', 'redo', () => this.redo(), { title: 'Refazer (Ctrl+Shift+Z)', disabled: !this.redoStack.length }),
      ...(exporting
        ? [this.progressBar, this.progressText, button('Cancelar', 'close', () => this.abort?.abort())]
        : [button('Exportar', 'export', () => this.askExport(), { kind: 'primary' })]),
    );
  }

  hasCamera() {
    return !!this.project.cameraFile && this.project.style.cameraLayout !== 'hidden';
  }

  /** Shape of the final video, always visible above the preview. */
  renderFormat() {
    const style = this.project.style;
    const icons = { 'Auto': 'sparkles', '16:9': 'wide', '9:16': 'vertical', '1:1': 'square', '4:3': 'classic', '3:4': 'tall' };
    const bar = choices(
      style.aspect,
      Object.keys(aspectRatios).map((a) => [a, a === '9:16' ? '9:16 Reels' : a, icons[a]]),
      (aspect) => {
        // Choosing Reels puts the screen on top and the camera below.
        if (aspect === '9:16' && style.aspect !== '9:16' && this.hasCamera()) style.cameraLayout = 'split';
        style.aspect = aspect;
        this.changed();
      },
    );
    const children = [bar];
    if ((aspectRatios[style.aspect] ?? 2) <= 1) {
      // Matches what the renderer does while nothing was picked.
      const automatic = style.aspect === '9:16' ? (this.hasCamera() ? 0 : 1) : 0.5;
      children.push(
        h(
          'div',
          { class: 'row' },
          h('span', { class: 'small' }, 'Tela no vídeo'),
          choices(
            style.verticalFill ?? automatic,
            [[0, 'Inteira', 'shrink'], [0.5, 'Maior', 'inset'], [1, 'Cheia', 'grow']],
            (value) => {
              style.verticalFill = value;
              this.changed();
            },
          ),
        ),
      );
    }
    this.formatBar.replaceChildren(...children);
  }

  renderRail() {
    this.rail.replaceChildren(
      ...TABS.map(([id, name, iconName]) =>
        h(
          'button',
          {
            class: `tool${this.tab === id ? ' on' : ''}`,
            onClick: () => {
              this.tab = id;
              this.renderRail();
              this.renderInspector();
            },
          },
          icon(iconName),
          name,
        ),
      ),
    );
  }

  renderTransport() {
    const cutting = this.cutMode || this.altDown;
    this.timeLabel = h('span', {}, clock(this.hover ?? this.current));
    this.transport.replaceChildren(
      h(
        'div',
        { class: 'tools' },
        button('Cortar', 'scissors', () => this.toggleCut(), {
          kind: cutting ? 'active' : '',
          title: 'Clique aqui e depois no clipe. Atalhos: C ou Alt + clique',
        }),
        button('Zoom', 'zoom', () => this.addZoom(), { title: 'Adiciona um zoom onde está o marcador' }),
        button('Apagar', 'trash', () => this.deleteSelection(), {
          title: 'Apagar o que está selecionado (Delete)',
          disabled: !this.canDelete(),
        }),
      ),
      h(
        'div',
        { class: 'play' },
        this.timeLabel,
        h('button', { title: 'Voltar ao começo', onClick: () => this.seek(0) }, icon('start')),
        h(
          'button',
          { title: 'Tocar ou pausar (Espaço)', onClick: () => this.togglePlay() },
          icon(this.preview?.playing ? 'pause' : 'play', 'big'),
        ),
        h('button', { title: 'Ir ao fim', onClick: () => this.seek(outputDuration(this.project)) }, icon('end')),
        h('span', { class: 'dim' }, clock(outputDuration(this.project))),
      ),
      h('span', { class: 'small hint' }, 'C corta  ·  Alt + clique corta'),
    );
    // A button that keeps the focus would be pressed again by the space bar.
    this.transport.querySelectorAll('button').forEach((b) => b.addEventListener('mousedown', (e) => e.preventDefault()));
  }

  // MARK: side panel

  renderInspector() {
    const [, name, iconName] = TABS.find(([id]) => id === this.tab);
    const content = this[`${this.tab}Tab`]().filter(Boolean);
    const scroll = this.inspector.scrollTop;
    this.inspector.replaceChildren(h('div', { class: 'title' }, icon(iconName), name), ...content);
    this.inspector.scrollTop = scroll;
  }

  styleSlider(title, iconName, key, min, max, target = this.project.style) {
    return slider(title, iconName, target[key], min, max, (value) => {
      target[key] = value;
      this.changed({ ui: false });
    });
  }

  pick(key, options, extra) {
    return choices(
      this.project.style[key],
      options,
      (value) => {
        this.project.style[key] = value;
        this.changed();
      },
      extra,
    );
  }

  empty(iconName, text) {
    return h('div', { class: 'empty' }, icon(iconName), h('span', {}, text));
  }

  labeled(title, content) {
    return h('div', { class: 'group' }, h('span', { class: 'small' }, title), content);
  }

  backgroundTab() {
    const style = this.project.style;
    const content = [
      this.pick('background', [['gradient', 'Gradiente', 'gradient'], ['color', 'Cor', 'palette'], ['image', 'Imagem', 'background']], { tall: true }),
    ];
    if (style.background === 'gradient') {
      content.push(
        h(
          'div',
          { class: 'swatches' },
          gradientPresets.map(([title, from, to], i) =>
            h('button', {
              title,
              class: style.gradientIndex === i ? 'on' : '',
              style: `background:linear-gradient(135deg, ${from}, ${to})`,
              onClick: () => {
                style.gradientIndex = i;
                this.changed();
              },
            }),
          ),
        ),
      );
    } else if (style.background === 'color') {
      const input = h('input', {
        type: 'color',
        onInput: (e) => {
          style.colorHex = e.target.value.toUpperCase();
          this.changed({ ui: false });
        },
      });
      input.value = style.colorHex.toLowerCase();
      content.push(h('div', { class: 'row' }, h('span', {}, 'Cor'), input));
    } else {
      content.push(
        button('Escolher imagem…', 'folder', async () => {
          try {
            const image = await window.edu.projectImage(this.id);
            if (!image) return;
            style.imagePath = image.imagePath;
            this.urls.background = image.url;
            this.changed();
          } catch (error) {
            this.alert(cleanError(error));
          }
        }),
        this.styleSlider('Desfoque do fundo', 'drop', 'backgroundBlur', 0, 20),
      );
    }
    content.push(
      this.styleSlider('Margem', 'margin', 'padding', 0, 0.4),
      this.styleSlider('Cantos arredondados', 'corner', 'cornerRadius', 0, 40),
      this.styleSlider('Sombra', 'shadow', 'shadow', 0, 1),
    );
    return content;
  }

  cameraTab() {
    if (!this.project.cameraFile) return [this.empty('cameraOff', 'Essa gravação não tem câmera.')];
    const style = this.project.style;
    const content = [
      this.pick('cameraLayout', [['overlay', 'Sobreposta', 'overlay'], ['split', 'Dividida', 'split'], ['hidden', 'Escondida', 'hidden']], { tall: true }),
    ];
    if (style.cameraLayout === 'overlay') {
      const positions = [];
      for (const y of [0, 0.5, 1]) {
        for (const x of [0, 0.5, 1]) {
          positions.push(
            h('button', {
              class: style.cameraX === x && style.cameraY === y ? 'on' : '',
              title: 'Posição',
              onClick: () => {
                style.cameraX = x;
                style.cameraY = y;
                this.changed();
              },
            }),
          );
        }
      }
      content.push(
        this.labeled('Posição', h('div', { class: 'positions' }, positions)),
        this.labeled(
          'Formato da câmera',
          this.pick('cameraAspect', [[16 / 9, '16:9'], [4 / 3, '4:3'], [1, '1:1'], [0.75, '3:4'], [9 / 16, '9:16']]),
        ),
        this.styleSlider('Tamanho', 'grow', 'cameraSize', 0.15, 0.7),
        this.styleSlider('Arredondar (máximo = círculo)', 'circle', 'cameraRadius', 0, 0.5),
        this.styleSlider('Tamanho durante o zoom', 'zoom', 'cameraZoomScale', 0.4, 1),
      );
    }
    if (style.cameraLayout === 'split') content.push(this.styleSlider('Espaço da tela', 'split', 'splitRatio', 0.5, 0.8));
    content.push(this.styleToggle('Espelhar', 'mirror', 'cameraMirror'));
    return content;
  }

  styleToggle(title, iconName, key) {
    return toggle(title, iconName, this.project.style[key], (on) => {
      this.project.style[key] = on;
      this.changed();
    });
  }

  cursorTab() {
    return [
      this.styleToggle('Esconder cursor', 'hidden', 'hideCursor'),
      this.styleSlider('Tamanho do cursor', 'cursor', 'cursorSize', 20, 120),
      this.labeled('Efeito de clique', this.pick('clickEffect', [['none', 'Nenhum', 'none'], ['circle', 'Círculo', 'dot'], ['ripple', 'Onda', 'wave']], { tall: true })),
      this.styleSlider('Rapidez das animações', 'speed', 'springStiffness', 50, 350),
    ];
  }

  zoomTab() {
    const content = [
      h(
        'div',
        { class: 'row' },
        button('Adicionar', 'zoom', () => this.addZoom(), { title: 'Adiciona um zoom onde está o marcador' }),
        button('Automático', 'wand', () => this.regenerateZooms(), { title: 'Recria os zooms a partir dos seus cliques' }),
      ),
    ];
    const zoom = this.project.zooms.find((z) => z.id === this.selectedZoom);
    if (!zoom) return [...content, this.empty('hand', 'Clique num bloco laranja da linha do tempo para editar.')];
    const title = (level) => `Nível do zoom (${level.toFixed(1)}×)`;
    content.push(
      h('div', { class: 'rule' }),
      slider(title(zoom.level), 'zoom', zoom.level, 1.1, 4, (value) => {
        zoom.level = value;
        this.changed({ ui: false });
        return title(value);
      }),
      choices(
        zoom.mode,
        [['auto', 'Segue o mouse', 'follow'], ['manual', 'Ponto fixo', 'target']],
        (mode) => {
          zoom.mode = mode;
          this.changed();
        },
        { tall: true },
      ),
    );
    if (zoom.mode === 'manual') {
      content.push(
        this.styleSlider('Horizontal', 'horizontal', 'targetX', 0, 1, zoom),
        this.styleSlider('Vertical', 'updown', 'targetY', 0, 1, zoom),
      );
    }
    content.push(
      toggle('Sem animação (corte seco)', 'bolt', zoom.instant, (on) => {
        zoom.instant = on;
        this.changed();
      }),
      button('Remover zoom', 'trash', () => this.removeZoom()),
    );
    return content;
  }

  audioTab() {
    const { micFile, systemAudioFile } = this.project;
    return [
      !micFile && !systemAudioFile && this.empty('mute', 'Essa gravação não tem áudio.'),
      micFile && this.styleToggle('Silenciar microfone', 'micOff', 'muteMicrophone'),
      systemAudioFile && this.styleToggle('Silenciar som do computador', 'mute', 'muteSystemAudio'),
    ];
  }

  // MARK: captions

  captionsTab() {
    const project = this.project;
    const style = project.style;
    const captions = project.captions || [];
    const content = [];
    if (!project.micFile) {
      content.push(this.empty('micOff', 'Essa gravação não tem microfone. Ligue o microfone na barra antes de gravar.'));
    } else if (!this.hasKey) {
      const input = h('input', { type: 'password', placeholder: 'sk-…' });
      content.push(
        h(
          'div',
          { class: 'group' },
          h('div', { class: 'name' }, icon('key'), 'Sua chave da OpenAI'),
          input,
          h(
            'div',
            { class: 'row' },
            button('Salvar chave', null, async () => {
              if (!input.value.trim()) return;
              try {
                await window.edu.keySave(input.value);
                this.hasKey = true;
                this.renderInspector();
              } catch (error) {
                this.alert(cleanError(error));
              }
            }),
            button('Criar chave', null, () => window.edu.openKeyPage()),
          ),
          h('span', { class: 'small' }, 'Fica guardada protegida pelo Windows, só neste computador. A OpenAI cobra cerca de US$ 0,0045 por minuto de áudio.'),
        ),
      );
    } else {
      const keywords = h('input', {
        type: 'text',
        placeholder: 'Vercel, Supabase…',
        onInput: (e) => localStorage.setItem('captionKeywords', e.target.value),
      });
      keywords.value = localStorage.getItem('captionKeywords') || '';
      content.push(
        h(
          'div',
          { class: 'row' },
          icon('key'),
          h('span', { class: 'dim', style: 'flex:1' }, 'Chave da OpenAI salva'),
          button('Trocar', null, async () => {
            await window.edu.keyDelete();
            this.hasKey = false;
            this.renderInspector();
          }),
        ),
        h(
          'div',
          { class: 'group' },
          h('span', { class: 'small' }, 'Nomes e marcas que aparecem na fala (separados por vírgula)'),
          keywords,
          this.transcription
            ? h('div', { class: 'row' }, h('span', { style: 'flex:1' }, this.transcription), button('Cancelar', null, () => this.cancelCaptions()))
            : button(captions.length ? 'Gerar de novo' : 'Gerar legendas', 'captions', () => this.generateCaptions(keywords.value), {
                kind: captions.length ? '' : 'primary',
              }),
          h('span', { class: 'small' }, 'O áudio do microfone é enviado para a OpenAI.'),
        ),
      );
    }
    if (!captions.length) return content;

    content.push(
      h('div', { class: 'rule' }),
      toggle('Mostrar legendas', 'captions', style.hideCaptions !== true, (on) => {
        if (on) delete style.hideCaptions;
        else style.hideCaptions = true;
        this.changed();
      }),
      slider('Tamanho do texto', 'text', style.captionSize ?? 0.048, 0.03, 0.08, (value) => {
        style.captionSize = value;
        this.changed({ ui: false });
      }),
      choices(
        style.captionY ?? 1,
        [[0.12, 'Em cima', 'top'], [0.5, 'Meio', 'middle'], [1, 'Embaixo', 'bottom']],
        (value) => {
          if (value === 1) delete style.captionY;
          else style.captionY = value;
          this.changed();
        },
        { tall: true },
      ),
      h('div', { class: 'rule' }),
      h('span', { class: 'small' }, 'Clique no tempo para ir até a frase. Edite o texto à vontade.'),
    );
    this.captionLines = [];
    for (const caption of captions) {
      // Lines inside removed parts never show, so they are not listed.
      if (!(outputTime(project, caption.end) - outputTime(project, caption.start) > 0.05)) continue;
      const at = outputTime(project, caption.start);
      const text = h('textarea', {
        rows: 1,
        onInput: (e) => {
          caption.text = e.target.value;
          this.changed({ ui: false });
        },
      });
      text.value = caption.text;
      const line = h(
        'div',
        { class: 'line' },
        h('button', { class: 'time', onClick: () => this.seek(at + 0.02) }, `${Math.floor(at / 60)}:${String(Math.floor(at % 60)).padStart(2, '0')}`),
        text,
        h(
          'button',
          {
            class: 'remove',
            title: 'Apagar esta legenda',
            onClick: () => this.edit((p) => (p.captions = p.captions.filter((c) => c.id !== caption.id))),
          },
          icon('close'),
        ),
      );
      this.captionLines.push([caption, line]);
      content.push(line);
    }
    queueMicrotask(() => this.markCaption());
    return content;
  }

  markCaption() {
    const now = sourceTime(this.project, this.hover ?? this.current);
    for (const [caption, line] of this.captionLines || []) {
      line.classList.toggle('playing', now >= caption.start && now < caption.end);
    }
  }

  async generateCaptions(keywords) {
    if (this.transcription) return;
    const run = { cancelled: false };
    this.run = run;
    const status = (text) => {
      if (run.cancelled) return;
      this.transcription = text;
      if (this.tab === 'captions') this.renderInspector();
    };
    status('Preparando o áudio…');
    try {
      const project = this.project;
      const samples = await loadSpeech(this.urls.mic);
      const spans = keptSpans(project, phrases(samples));
      const texts = new Array(spans.length).fill('');
      let next = 0;
      let done = 0;
      // A few at a time, to stay under the rate limits.
      const worker = async () => {
        while (next < spans.length && !run.cancelled) {
          const index = next++;
          texts[index] = await window.edu.transcribe(wav(samples, spans[index]), keywords);
          status(`Transcrevendo ${++done} de ${spans.length}…`);
        }
      };
      await Promise.all([worker(), worker(), worker(), worker()]);
      if (run.cancelled) return;
      const captions = spans.flatMap((s, i) => lines(texts[i], s.start + project.micOffset, s.end + project.micOffset));
      this.transcription = null;
      if (!captions.length) this.alert('Não encontrei fala no microfone.');
      else {
        this.edit((p) => {
          p.captions = captions;
          delete p.style.hideCaptions;
        });
      }
    } catch (error) {
      if (!run.cancelled) this.alert(cleanError(error));
      run.cancelled = true;
    }
    if (this.run === run) {
      this.transcription = null;
      this.renderInspector();
    }
  }

  cancelCaptions() {
    if (this.run) this.run.cancelled = true;
    this.transcription = null;
    this.renderInspector();
  }

  // MARK: dialogs and export

  alert(message) {
    this.dialog.replaceChildren(
      h(
        'div',
        { class: 'body' },
        h('h2', {}, 'EduStudio'),
        h('p', {}, message),
        h('div', { class: 'actions' }, button('OK', null, () => this.dialog.close(), { kind: 'primary' })),
      ),
    );
    if (!this.dialog.open) this.dialog.showModal();
  }

  askExport() {
    const settings = (this.exportSettings ||= { format: 'mp4', height: 1080, fps: 60, quality: 0.1 });
    const pick = (key, options) =>
      choices(settings[key], options, (value) => {
        settings[key] = value;
        this.askExport();
      });
    this.dialog.replaceChildren(
      h(
        'div',
        { class: 'body' },
        h('h2', {}, 'Exportar'),
        this.labeled('Formato', pick('format', [['mp4', 'Vídeo MP4', 'film'], ['gif', 'GIF', 'background']])),
        this.labeled('Resolução', pick('height', [[720, '720p'], [1080, '1080p'], [2160, '4K']])),
        ...(settings.format === 'mp4'
          ? [
              this.labeled('Quadros por segundo', pick('fps', [[24, '24'], [30, '30'], [60, '60']])),
              this.labeled('Qualidade', pick('quality', [[0.05, 'Leve'], [0.1, 'Boa'], [0.2, 'Máxima']])),
            ]
          : [h('span', { class: 'small' }, 'GIF sai em até 720p e 15 fps. Use em vídeos curtos.')]),
        h(
          'div',
          { class: 'actions' },
          button('Cancelar', null, () => this.dialog.close()),
          button('Exportar', 'export', () => this.export({ ...settings }), { kind: 'primary' }),
        ),
      ),
    );
    if (!this.dialog.open) this.dialog.showModal();
  }

  async export(settings) {
    this.dialog.close();
    const handle = await window.edu.exportChoose(this.project.name, settings.format);
    if (!handle) return;
    this.preview.pause();
    this.abort = new AbortController();
    this.exportProgress = 0;
    this.renderHeader();
    const project = structuredClone(this.project);
    try {
      await exportVideo(
        project,
        this.urls,
        settings,
        (bytes, position) => window.edu.exportWrite(handle, bytes, position),
        (p) => {
          this.exportProgress = p;
          this.progressBar.value = p;
          this.progressText.textContent = `${Math.floor(p * 100)}%`;
        },
        this.abort.signal,
      );
      await window.edu.exportClose(handle, true);
    } catch (error) {
      await window.edu.exportClose(handle, false);
      if (error.message !== 'cancelado') this.alert(`A exportação falhou: ${cleanError(error)}`);
    }
    this.exportProgress = null;
    this.renderHeader();
  }
}

const id = new URLSearchParams(location.search).get('id');
window.edu
  .projectLoad(id)
  .then((loaded) => (window.editor = new Editor(loaded)))
  .catch((error) => (document.body.textContent = cleanError(error)));
