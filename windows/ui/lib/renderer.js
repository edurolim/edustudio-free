// Draws one output frame on a 2D canvas. Same layout rules as mac/Sources/Renderer.swift,
// with the origin at the top-left. Preview and export both use it.

import { gradientPresets } from './model.js';
import { MotionTrack } from './motion.js';

const clamp = (v, low, high) => Math.min(Math.max(v, low), high);
const rect = (x, y, w, h) => ({ x, y, w, h });
const mix = (a, b, t) =>
  rect(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t, a.w + (b.w - a.w) * t, a.h + (b.h - a.h) * t);
const sameRect = (a, b) => a.x === b.x && a.y === b.y && a.w === b.w && a.h === b.h;

// Height of the arrow drawn by makeCursor, in its own pixels.
const CURSOR_PIXELS = 256;

function roundedPath(ctx, r, radius) {
  ctx.beginPath();
  ctx.roundRect(r.x, r.y, r.w, r.h, clamp(radius, 0, Math.min(r.w, r.h) / 2));
}

function makeCursor() {
  const s = CURSOR_PIXELS;
  const canvas = new OffscreenCanvas(s, s);
  const ctx = canvas.getContext('2d');
  // macOS-style arrow, tip at (0.12, 0.06).
  const points = [[0.12, 0.06], [0.12, 0.83], [0.30, 0.66], [0.43, 0.95], [0.58, 0.885], [0.455, 0.60], [0.70, 0.60]];
  const path = new Path2D();
  points.forEach(([x, y], i) => (i ? path.lineTo(x * s, y * s) : path.moveTo(x * s, y * s)));
  path.closePath();
  ctx.shadowColor = 'rgba(0,0,0,0.4)';
  ctx.shadowBlur = 14;
  ctx.shadowOffsetY = 6;
  ctx.fillStyle = '#000';
  ctx.fill(path);
  ctx.shadowColor = 'transparent';
  ctx.strokeStyle = '#fff';
  ctx.lineWidth = s * 0.045;
  ctx.lineJoin = 'round';
  ctx.stroke(path);
  return canvas;
}

function coverDraw(ctx, image, w, h, area) {
  const s = Math.max(area.w / w, area.h / h);
  ctx.drawImage(image, area.x + area.w / 2 - (w * s) / 2, area.y + area.h / 2 - (h * s) / 2, w * s, h * s);
}

export class Renderer {
  /**
   * @param project  the project being drawn
   * @param source   size of the recorded picture after cropping
   * @param size     size of the output frame
   * @param assets   { backgroundImage?: ImageBitmap }
   */
  constructor(project, source, size, assets = {}) {
    this.project = project;
    this.source = source;
    this.size = size;
    this.motion = new MotionTrack(project);
    this.cursor = makeCursor();
    this.captions = new Map();
    this.background = this.makeBackground(assets.backgroundImage);
  }

  makeBackground(image) {
    const { width: W, height: H } = this.size;
    const style = this.project.style;
    const canvas = new OffscreenCanvas(W, H);
    const ctx = canvas.getContext('2d');
    if (style.background === 'color') {
      ctx.fillStyle = style.colorHex;
      ctx.fillRect(0, 0, W, H);
    } else if (style.background === 'image' && image) {
      // Drawn larger than the frame so the blur does not fade the edges.
      const blur = style.backgroundBlur > 0 ? (style.backgroundBlur * H) / 270 : 0;
      const extra = 40 + blur * 2;
      if (blur) ctx.filter = `blur(${blur}px)`;
      coverDraw(ctx, image, image.width, image.height, rect(-extra, -extra, W + extra * 2, H + extra * 2));
    } else {
      const [, from, to] = gradientPresets[clamp(style.gradientIndex, 0, gradientPresets.length - 1)];
      const gradient = ctx.createLinearGradient(0, 0, W, H);
      gradient.addColorStop(0, from);
      gradient.addColorStop(1, to);
      ctx.fillStyle = gradient;
      ctx.fillRect(0, 0, W, H);
    }
    return canvas;
  }

  /** Where everything goes in one frame. */
  layout(state, showCamera) {
    const style = this.project.style;
    const { width: W, height: H } = this.size;
    const canvas = rect(0, 0, W, H);
    // 0 while zoomed out, 1 when fully zoomed.
    const raw = clamp((state.zoom - 1) / 0.3, 0, 1);
    const amount = raw * raw * (3 - 2 * raw);

    let screenArea = canvas;
    let camera = this.overlayRect(amount);
    let cameraRadius = Math.min(camera.w, camera.h) * style.cameraRadius;
    let cameraShadow = 0.4;

    if (showCamera && style.cameraLayout === 'split') {
      let main;
      let side;
      if (W >= H) {
        const w = W * style.splitRatio;
        main = rect(0, 0, w, H);
        side = rect(w, 0, W - w, H);
      } else {
        const h = H * style.splitRatio;
        main = rect(0, 0, W, h);
        side = rect(0, h, W, H - h);
      }
      // While zoomed the screen takes the whole frame and the camera floats over it.
      screenArea = mix(main, canvas, amount);
      camera = mix(side, camera, amount);
      cameraRadius *= amount;
      cameraShadow *= amount;
    }

    // Phones are narrow: keep the side margins small in Reels.
    const reels = H > W * 1.5;
    const pad = style.padding * Math.min(screenArea.w, screenArea.h) * (reels ? 0.35 : 0.75);
    const inner = rect(screenArea.x + pad, screenArea.y + pad, screenArea.w - pad * 2, screenArea.h - pad * 2);
    const fit = Math.min(inner.w / this.source.width, inner.h / this.source.height);
    const base = rect(
      inner.x + inner.w / 2 - (this.source.width * fit) / 2,
      inner.y + inner.h / 2 - (this.source.height * fit) / 2,
      this.source.width * fit,
      this.source.height * fit,
    );
    const middle = { x: screenArea.x + screenArea.w / 2, y: screenArea.y + screenArea.h / 2 };
    // Only the recording grows; the background stays put.
    let picture = this.zoomedRect(state, state.zoom, base, inner, middle);
    let view = picture;

    // In square and vertical videos the recording would be tiny, so it is made taller
    // and cropped at the sides, following the mouse.
    // Reels: with a camera below, the whole recording shows; alone, it fills the screen.
    const automatic = reels ? (showCamera ? 0 : 1) : 0.5;
    const fill = H >= W ? (style.verticalFill ?? automatic) : 0;
    const height = base.h + Math.max(0, inner.h - base.h) * fill;
    if (height > base.h + 1) {
      const width = (height * this.source.width) / this.source.height;
      const cardWidth = Math.min(width, inner.w);
      const card = rect(inner.x + inner.w / 2 - cardWidth / 2, inner.y + inner.h / 2 - height / 2, cardWidth, height);
      // A recording cropped to fill Reels is already magnified: zoom in much less,
      // or words get cut at the sides.
      const zoom = reels ? 1 + (state.zoom - 1) * (1 - 0.75 * fill) : state.zoom;
      const grown = this.zoomedRect(state, zoom, card, inner, middle);
      const visible = Math.min(grown.w, screenArea.w);
      view = rect(middle.x - visible / 2, grown.y, visible, grown.h);
      const full = width * zoom;
      const x = Math.min(Math.max(view.x + view.w / 2 - state.panX * full, view.x + view.w - full), view.x);
      picture = rect(x, view.y, full, view.h);
    }
    return { screenArea, picture, view, camera, cameraRadius, cameraShadow };
  }

  overlayRect(zoomAmount) {
    const style = this.project.style;
    const { width: W, height: H } = this.size;
    const shrink = 1 - zoomAmount * (1 - style.cameraZoomScale);
    const short = Math.min(W, H);
    const h = short * style.cameraSize * shrink;
    const w = h * style.cameraAspect;
    const margin = short * 0.035;
    return rect(margin + style.cameraX * (W - w - margin * 2), margin + style.cameraY * (H - h - margin * 2), w, h);
  }

  /**
   * Where the recording sits for a given zoom. It scales around the focus point, but never
   * pulls its edge further in than the margin it has when zoomed out.
   */
  zoomedRect(state, zoom, base, inner, center) {
    const w = base.w * zoom;
    const h = base.h * zoom;
    const place = (wanted, length, low, high) => {
      // Smaller than the space: stay centered.
      if (!(length > high - low)) return (low + high - length) / 2;
      return Math.min(Math.max(wanted, high - length), low);
    };
    return rect(
      place(center.x - state.centerX * w, w, inner.x, inner.x + inner.w),
      place(center.y - state.centerY * h, h, inner.y, inner.y + inner.h),
      w,
      h,
    );
  }

  /**
   * @param screen  { image, width, height } full screen video frame
   * @param camera  { image, width, height } or null
   */
  draw(ctx, t, screen, camera) {
    const project = this.project;
    const style = project.style;
    const { width: W, height: H } = this.size;
    const unit = H / 1080;
    const state = this.motion.state(t);
    const showCamera = !!camera && style.cameraLayout !== 'hidden';
    const now = this.layout(state, showCamera);
    const { picture, view, screenArea } = now;
    const radius = style.cornerRadius * unit * state.zoom;
    const crop = project.crop && project.crop.length === 4 ? project.crop : [0, 0, 1, 1];
    const sx = crop[0] * screen.width;
    const sy = crop[1] * screen.height;
    const sw = crop[2] * screen.width;
    const sh = crop[3] * screen.height;

    ctx.save();
    ctx.imageSmoothingEnabled = true;
    ctx.imageSmoothingQuality = 'high';
    ctx.drawImage(this.background, 0, 0);

    ctx.save();
    ctx.beginPath();
    ctx.rect(screenArea.x, screenArea.y, screenArea.w, screenArea.h);
    ctx.clip();

    if (style.shadow > 0 && style.padding > 0) this.shadow(ctx, view, radius, style.shadow);

    ctx.save();
    roundedPath(ctx, view, radius);
    ctx.clip();
    ctx.drawImage(screen.image, sx, sy, sw, sh, picture.x, picture.y, picture.w, picture.h);
    // Motion blur while the recording moves fast: average the positions it passes
    // through during half a frame.
    const before = this.layout(this.motion.state(t - 1 / 60), showCamera).picture;
    const distance =
      Math.hypot(picture.x + picture.w / 2 - before.x - before.w / 2, picture.y + picture.h / 2 - before.y - before.h / 2) +
      Math.abs(picture.w - before.w) / 4;
    if (distance > 3 * unit) {
      const samples = 8;
      for (let i = 1; i < samples; i++) {
        const step = mix(picture, before, (i / samples) * 0.5);
        ctx.globalAlpha = 1 / (i + 1);
        ctx.drawImage(screen.image, sx, sy, sw, sh, step.x, step.y, step.w, step.h);
      }
      ctx.globalAlpha = 1;
    }
    ctx.restore();

    if (!style.hideCursor && project.mouse.length) {
      ctx.save();
      // In a cropped video the cursor must not spill onto the background.
      if (!sameRect(view, picture)) {
        ctx.beginPath();
        ctx.rect(view.x, view.y, view.w, view.h);
        ctx.clip();
      }
      // Size in screen points, so it grows together with the zoom.
      const pointScale = picture.w / Math.max(project.pointWidth, 1);
      this.clickMarks(ctx, t, picture, pointScale);
      const side = style.cursorSize * pointScale;
      const tipX = picture.x + state.cursorX * picture.w;
      const tipY = picture.y + state.cursorY * picture.h;
      ctx.drawImage(this.cursor, tipX - side * 0.12, tipY - side * 0.06, side, side);
      ctx.restore();
    }
    ctx.restore();

    if (showCamera) {
      const box = now.camera;
      if (now.cameraShadow > 0.01) this.shadow(ctx, box, now.cameraRadius, now.cameraShadow);
      ctx.save();
      roundedPath(ctx, box, now.cameraRadius);
      ctx.clip();
      if (style.cameraMirror) {
        ctx.translate(box.x * 2 + box.w, 0);
        ctx.scale(-1, 1);
      }
      coverDraw(ctx, camera.image, camera.width, camera.height, box);
      ctx.restore();
    }

    if (style.hideCaptions !== true) {
      const caption = (project.captions || []).find((c) => t >= c.start && t < c.end);
      if (caption && caption.text) this.caption(ctx, caption.text);
    }
    ctx.restore();
  }

  shadow(ctx, r, radius, strength) {
    const unit = this.size.height / 1080;
    ctx.save();
    ctx.filter = `blur(${20 * unit}px)`;
    ctx.fillStyle = `rgba(0,0,0,${strength})`;
    roundedPath(ctx, rect(r.x + 12 * unit, r.y + 18 * unit, r.w, r.h), radius);
    ctx.fill();
    ctx.restore();
  }

  clickMarks(ctx, t, picture, pointScale) {
    const effect = this.project.style.clickEffect;
    if (effect === 'none') return;
    const length = 0.45;
    for (const click of this.project.clicks) {
      if (!(t >= click.down && t < click.down + length)) continue;
      const p = (t - click.down) / length;
      const r = (8 + 28 * p) * pointScale;
      const x = picture.x + click.x * picture.w;
      const y = picture.y + click.y * picture.h;
      ctx.fillStyle = `rgba(255,255,255,${0.55 * (1 - p)})`;
      ctx.beginPath();
      ctx.arc(x, y, r, 0, Math.PI * 2);
      if (effect === 'ripple') ctx.arc(x, y, r * 0.6, 0, Math.PI * 2, true);
      ctx.fill();
    }
  }

  /** White bold text on a dark box. */
  caption(ctx, text) {
    const { width: W, height: H } = this.size;
    const style = this.project.style;
    let image = this.captions.get(text);
    if (!image) {
      const fontSize = Math.min(W, H) * (style.captionSize ?? 0.048);
      const font = `700 ${fontSize}px "Segoe UI", system-ui, sans-serif`;
      const measure = new OffscreenCanvas(1, 1).getContext('2d');
      measure.font = font;
      // Break into lines that fit the frame.
      const maxWidth = W * (W > H ? 0.7 : 0.82);
      const lines = [];
      let line = '';
      for (const word of text.split(/\s+/).filter(Boolean)) {
        const next = line ? `${line} ${word}` : word;
        if (line && measure.measureText(next).width > maxWidth) {
          lines.push(line);
          line = word;
        } else {
          line = next;
        }
      }
      if (line) lines.push(line);
      if (!lines.length) return;

      const lineHeight = fontSize * 1.25;
      const pad = fontSize * 0.5;
      const bw = Math.ceil(Math.max(...lines.map((l) => measure.measureText(l).width)) + pad * 2);
      const bh = Math.ceil(lineHeight * lines.length + pad * 0.6);
      image = new OffscreenCanvas(bw, bh);
      const c = image.getContext('2d');
      c.fillStyle = 'rgba(0,0,0,0.74)';
      roundedPath(c, rect(0, 0, bw, bh), fontSize * 0.32);
      c.fill();
      c.font = font;
      c.fillStyle = '#fff';
      c.textAlign = 'center';
      c.textBaseline = 'middle';
      lines.forEach((l, i) => c.fillText(l, bw / 2, pad * 0.3 + lineHeight * (i + 0.5)));
      this.captions.set(text, image);
    }
    // Above the phone buttons on vertical videos, near the bottom edge otherwise.
    const position = style.captionY ?? (H > W ? 0.76 : 0.9);
    const y = Math.min(Math.max(H * position - image.height / 2, 8), H - image.height - 8);
    ctx.drawImage(image, Math.round((W - image.width) / 2), Math.round(y));
  }
}
