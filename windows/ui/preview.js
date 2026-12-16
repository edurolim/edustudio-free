// Plays the recording through the renderer. The screen video is the clock; camera and
// sound follow it. Removed parts are skipped by jumping from one clip to the next.

import { outputDuration, outputSize, outputTime, segments, sourceTime } from './lib/model.js';
import { Renderer } from './lib/renderer.js';
import { croppedSize, loadBackground } from './lib/export.js';

export class Preview {
  constructor(canvas, urls, getProject, onTick) {
    this.canvas = canvas;
    this.ctx = canvas.getContext('2d', { alpha: false });
    this.getProject = getProject;
    this.onTick = onTick;
    this.urls = urls;
    this.playing = false;
    this.renderer = null;
    this.assets = {};
    this.assetsKey = '';
    this.shown = 0;

    const media = (tag, url) => {
      if (!url) return null;
      const node = document.createElement(tag);
      node.preload = 'auto';
      node.src = url;
      return node;
    };
    this.screen = media('video', urls.screen);
    this.camera = media('video', urls.camera);
    this.mic = media('audio', urls.mic);
    this.system = media('audio', urls.system);
    this.screen.muted = true;
    if (this.camera) this.camera.muted = true;
    for (const node of [this.screen, this.camera]) {
      node?.addEventListener('seeked', () => this.draw());
      node?.addEventListener('loadeddata', () => this.refresh());
    }
  }

  get others() {
    const project = this.getProject();
    return [
      [this.camera, project.cameraOffset],
      [this.mic, project.micOffset],
      [this.system, project.systemAudioOffset],
    ].filter(([node]) => node);
  }

  /** Rebuilds the renderer after an edit. */
  async refresh() {
    const project = this.getProject();
    if (!this.screen.videoWidth) return;
    const key = `${project.style.background}|${project.style.imagePath}|${this.urls.background}`;
    if (key !== this.assetsKey) {
      this.assetsKey = key;
      this.assets = await loadBackground(project, this.urls.background);
    }
    const source = croppedSize(project, this.screen.videoWidth, this.screen.videoHeight);
    const size = outputSize(project.style, source, 900);
    if (this.canvas.width !== size.width || this.canvas.height !== size.height) {
      this.canvas.width = size.width;
      this.canvas.height = size.height;
    }
    this.renderer = new Renderer(project, source, size, this.assets);
    if (this.mic) this.mic.muted = !!project.style.muteMicrophone;
    if (this.system) this.system.muted = !!project.style.muteSystemAudio;
    this.draw();
  }

  draw() {
    if (!this.renderer || this.screen.readyState < 2) return;
    const project = this.getProject();
    const t = this.screen.currentTime;
    const camera = this.camera;
    const inRange = camera && camera.readyState >= 2 && t >= project.cameraOffset - 0.05;
    this.renderer.draw(
      this.ctx,
      t,
      { image: this.screen, width: this.screen.videoWidth, height: this.screen.videoHeight },
      inRange ? { image: camera, width: camera.videoWidth, height: camera.videoHeight } : null,
    );
  }

  /** Shows the frame at a source time without playing. */
  show(source) {
    this.shown = source;
    this.screen.currentTime = source;
    for (const [node, offset] of this.others) node.currentTime = Math.max(0, source - offset);
    if (!this.screen.seeking) this.draw();
  }

  follow(source) {
    for (const [node, offset] of this.others) {
      const wanted = source - offset;
      if (wanted < 0 || wanted >= (node.duration || Infinity)) {
        node.pause();
        continue;
      }
      if (Math.abs(node.currentTime - wanted) > 0.15) node.currentTime = wanted;
      if (node.paused) node.play().catch(() => {});
    }
  }

  async play(output) {
    const project = this.getProject();
    const list = segments(project);
    const source = sourceTime(project, output);
    this.clip = Math.max(0, list.findIndex((c) => source >= c.start - 0.001 && source < c.end));
    this.playing = true;
    this.show(source);
    await this.screen.play().catch(() => (this.playing = false));
    this.tick();
  }

  tick = () => {
    if (!this.playing) return;
    const project = this.getProject();
    const list = segments(project);
    let source = this.screen.currentTime;
    const clip = list[this.clip] || list[list.length - 1];
    if (source >= clip.end - 0.015 || this.screen.ended) {
      if (this.clip + 1 < list.length && !this.screen.ended) {
        this.clip += 1;
        source = list[this.clip].start;
        this.screen.currentTime = source;
      } else {
        this.pause();
        this.onTick(outputDuration(project));
        return;
      }
    }
    this.follow(source);
    this.draw();
    this.onTick(outputTime(project, source));
    this.frame = requestAnimationFrame(this.tick);
  };

  pause() {
    this.playing = false;
    cancelAnimationFrame(this.frame);
    this.screen.pause();
    for (const [node] of this.others) node.pause();
    this.onTick(null);
  }
}
