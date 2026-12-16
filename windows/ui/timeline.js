// Grey clips with scissor marks at the cuts, orange zoom blocks, the orange playhead
// and a grey "ghost" playhead that follows the mouse.

import { h, icon } from './dom.js';
import { outputDuration, outputTime, segments } from './lib/model.js';

const clamp = (v, low, high) => Math.min(Math.max(v, low), high);

function length(seconds) {
  if (seconds < 10) return `${seconds.toFixed(1)}s`;
  const s = Math.round(seconds);
  return s < 60 ? `${s}s` : `${Math.floor(s / 60)}:${String(s % 60).padStart(2, '0')}`;
}

export class Timeline {
  constructor(root, editor) {
    this.root = root;
    this.editor = editor;
    this.head = h('div', { class: 'pin', style: '--color: var(--accent)' });
    this.ghost = h('div', { class: 'pin', hidden: true });
    this.dragging = false;
    root.addEventListener('pointermove', (e) => {
      if (this.dragging) return;
      this.editor.hoverAt(this.time(e), e.altKey);
    });
    root.addEventListener('pointerleave', () => !this.dragging && this.editor.hoverAt(null));
    new ResizeObserver(() => this.render()).observe(root);
  }

  get total() {
    return Math.max(outputDuration(this.editor.project), 0.1);
  }

  get scale() {
    return this.root.clientWidth / this.total;
  }

  /** Output time under the mouse. */
  time(event) {
    return clamp((event.clientX - this.root.getBoundingClientRect().left) / this.scale, 0, this.total);
  }

  /** Follows the mouse until it is released, keeping the scale of the moment it started. */
  drag(event, move, end) {
    event.preventDefault();
    event.stopPropagation();
    this.editor.blur();
    this.dragging = true;
    const origin = event.clientX;
    const scale = this.scale;
    const onMove = (e) => move((e.clientX - origin) / scale, e);
    const onUp = (e) => {
      window.removeEventListener('pointermove', onMove);
      window.removeEventListener('pointerup', onUp);
      this.dragging = false;
      end?.((e.clientX - origin) / scale, e);
    };
    window.addEventListener('pointermove', onMove);
    window.addEventListener('pointerup', onUp);
  }

  render() {
    const editor = this.editor;
    const project = editor.project;
    const scale = this.scale;
    const total = this.total;
    const clips = segments(project);
    const nodes = [];

    const step = [1, 2, 5, 10, 30, 60, 120, 300].find((s) => total / s <= 12) || 600;
    const ruler = h('div', {
      class: 'ruler',
      onPointerdown: (e) => {
        editor.seek(this.time(e));
        this.drag(e, (_, move) => editor.seek(this.time(move)));
      },
    });
    for (let t = 0; t < total; t += step) {
      ruler.append(h('span', { style: `left:${t * scale}px` }, `${Math.floor(t / 60)}:${String(t % 60).padStart(2, '0')}`));
    }
    nodes.push(ruler);

    clips.forEach((clip, index) => {
      const selected = editor.selectedClip === index;
      const x = outputTime(project, clip.start) * scale;
      const width = Math.max(4, (clip.end - clip.start) * scale - 2);
      const label = h('span', {}, length(clip.end - clip.start));
      const node = h(
        'div',
        {
          class: `clip${selected ? ' selected' : ''}`,
          style: `left:${x}px;width:${width}px`,
          onPointerdown: (e) => {
            if (editor.cutting(e)) {
              editor.cut(this.time(e));
              return;
            }
            editor.selectClip(index);
            editor.seek(this.time(e));
            this.drag(e, (_, move) => editor.seek(this.time(move)));
          },
        },
        width > 52 && icon('film'),
        width > 52 && label,
      );
      // Trimming: the change is applied when the mouse is released.
      const handle = (side) =>
        h('div', {
          class: `handle ${side}`,
          onPointerdown: (e) => {
            const floor = index > 0 ? clips[index - 1].end : 0;
            const ceiling = index + 1 < clips.length ? clips[index + 1].start : project.duration;
            const changed = (delta) =>
              side === 'left'
                ? { start: Math.min(Math.max(floor, clip.start + delta), clip.end - 0.2), end: clip.end }
                : { start: clip.start, end: Math.max(Math.min(ceiling, clip.end + delta), clip.start + 0.2) };
            this.drag(
              e,
              (delta) => {
                const c = changed(delta);
                node.style.left = `${x + (c.start - clip.start) * scale}px`;
                node.style.width = `${Math.max(4, (c.end - c.start) * scale - 2)}px`;
                label.textContent = length(c.end - c.start);
              },
              (delta) => Math.abs(delta) > 0.01 && editor.setClip(index, changed(delta)),
            );
          },
        });
      if (selected || index === 0) node.append(handle('left'));
      if (selected || index === clips.length - 1) node.append(handle('right'));
      nodes.push(node);
    });

    for (const zoom of project.zooms) {
      const from = outputTime(project, zoom.start);
      const to = outputTime(project, zoom.end);
      // A zoom inside a removed part has no length left.
      if (!(to - from > 0.05)) continue;
      const width = Math.max(18, (to - from) * scale);
      const selected = editor.selectedZoom === zoom.id;
      const start = (part) => (e) => {
        editor.selectZoom(zoom.id);
        // The block was rebuilt by the selection, but the drag only needs these numbers.
        const initial = { start: zoom.start, end: zoom.end };
        // Blocks cannot overlap their neighbours.
        const others = project.zooms.filter((z) => z.id !== zoom.id);
        const floor = Math.max(0, ...others.filter((z) => z.end <= initial.start + 0.001).map((z) => z.end));
        const ceiling = Math.min(project.duration, ...others.filter((z) => z.start >= initial.end - 0.001).map((z) => z.start));
        this.drag(e, (delta) => {
          if (Math.abs(delta) * scale <= 2) return;
          editor.changeZoom(zoom.id, (z) => {
            if (part === 'body') {
              const size = initial.end - initial.start;
              z.start = Math.min(Math.max(initial.start + delta, floor), ceiling - size);
              z.end = z.start + size;
            } else if (part === 'left') {
              z.start = Math.min(Math.max(initial.start + delta, floor), initial.end - 0.4);
            } else {
              z.end = Math.max(Math.min(initial.end + delta, ceiling), initial.start + 0.4);
            }
          });
        });
      };
      nodes.push(
        h(
          'div',
          {
            class: `zoom${selected ? ' selected' : ''}`,
            style: `left:${from * scale}px;width:${width}px`,
            onPointerdown: start('body'),
          },
          width > 52 && icon('zoom'),
          width > 52 && h('span', {}, `${zoom.level.toFixed(1)}×`),
          width > 110 && icon(zoom.mode === 'auto' ? 'follow' : 'target'),
          h('div', { class: 'handle left', onPointerdown: start('left') }),
          h('div', { class: 'handle right', onPointerdown: start('right') }),
        ),
      );
    }

    nodes.push(this.ghost, this.head);

    // Scissor marks: click one to undo that cut.
    let passed = 0;
    const marks = [];
    if (clips[0].start > 0.05) marks.push({ at: 0, after: -1 });
    clips.forEach((clip, i) => {
      passed += clip.end - clip.start;
      if (i < clips.length - 1 || project.duration - clip.end > 0.05) marks.push({ at: passed, after: i });
    });
    for (const mark of marks) {
      nodes.push(
        h(
          'button',
          {
            class: 'cut',
            title: 'Desfazer este corte',
            style: `left:${mark.at * scale}px`,
            onClick: () => editor.undoCut(mark.after),
          },
          icon('scissors'),
        ),
      );
    }
    this.root.replaceChildren(...nodes);
    this.pins();
  }

  /** Moves the two playheads without rebuilding the blocks. */
  pins() {
    const editor = this.editor;
    const cutting = editor.cutMode || editor.altDown;
    this.head.style.left = `${editor.current * this.scale}px`;
    this.ghost.hidden = editor.hover === null;
    if (editor.hover !== null) {
      this.ghost.style.left = `${editor.hover * this.scale}px`;
      this.ghost.style.setProperty('--color', cutting ? '#fff' : '#6b6b6b');
      this.ghost.replaceChildren(...(cutting ? [icon('scissors')] : []));
    }
    this.root.classList.toggle('cutting', cutting);
  }
}
