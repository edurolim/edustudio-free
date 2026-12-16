// Renders the edited video to MP4 or GIF.

import {
  AudioBufferSource,
  CanvasSource,
  Mp4OutputFormat,
  Output,
  StreamTarget,
} from '/modules/mediabunny/dist/bundles/mediabunny.mjs';
import { GIFEncoder, applyPalette, quantize } from '/modules/gifenc/dist/gifenc.esm.js';
import { outputDuration, outputSize, segments, sourceTime } from './model.js';
import { Renderer } from './renderer.js';
import { openVideo } from './media.js';

export function croppedSize(project, width, height) {
  const crop = project.crop && project.crop.length === 4 ? project.crop : [0, 0, 1, 1];
  return { width: width * crop[2], height: height * crop[3] };
}

export async function loadBackground(project, url) {
  if (project.style.background !== 'image' || !url) return {};
  try {
    const blob = await (await fetch(url)).blob();
    return { backgroundImage: await createImageBitmap(blob) };
  } catch {
    return {};
  }
}

/** Mixes microphone and computer sound following the cuts. Returns null when silent. */
async function mixAudio(project, urls) {
  const tracks = [
    [project.micFile, project.micOffset, project.style.muteMicrophone, urls.mic],
    [project.systemAudioFile, project.systemAudioOffset, project.style.muteSystemAudio, urls.system],
  ].filter(([file, , muted]) => file && !muted);
  if (!tracks.length) return null;
  const rate = 48000;
  const context = new OfflineAudioContext(2, Math.ceil(outputDuration(project) * rate), rate);
  for (const [, offset, , url] of tracks) {
    const data = await (await fetch(url)).arrayBuffer();
    const buffer = await context.decodeAudioData(data);
    let passed = 0;
    for (const clip of segments(project)) {
      const from = Math.max(clip.start, offset);
      const to = Math.min(clip.end, offset + buffer.duration);
      if (to - from > 0.02) {
        const node = context.createBufferSource();
        node.buffer = buffer;
        node.connect(context.destination);
        node.start(passed + (from - clip.start), from - offset, to - from);
      }
      passed += clip.end - clip.start;
    }
  }
  return context.startRendering();
}

/**
 * @param urls      { screen, camera?, mic?, system?, background? }
 * @param settings  { format: 'mp4'|'gif', height, fps, quality }
 * @param write     async (bytes, position) => {}
 */
export async function exportVideo(project, urls, settings, write, progress, signal) {
  const gif = settings.format === 'gif';
  const fps = gif ? Math.min(settings.fps, 15) : settings.fps;
  const screen = await openVideo(urls.screen);
  const camera = project.cameraFile && urls.camera ? await openVideo(urls.camera) : null;
  const source = croppedSize(project, screen.width, screen.height);
  const size = outputSize(project.style, source, gif ? Math.min(settings.height, 720) : settings.height);
  const renderer = new Renderer(project, source, size, await loadBackground(project, urls.background));

  const canvas = new OffscreenCanvas(size.width, size.height);
  const ctx = canvas.getContext('2d', { alpha: false, willReadFrequently: gif });
  const count = Math.max(1, Math.floor(outputDuration(project) * fps));
  const times = Array.from({ length: count }, (_, i) => sourceTime(project, i / fps));

  const screenFrames = screen.sink.samplesAtTimestamps(times.map((t) => screen.first + t));
  const cameraFrames = camera
    ? camera.sink.samplesAtTimestamps(times.map((t) => camera.first + t - project.cameraOffset))
    : null;

  let output = null;
  let video = null;
  let audio = null;
  let audioBuffer = null;
  let encoder = null;
  if (gif) {
    encoder = GIFEncoder();
  } else {
    const writable = new WritableStream({ write: (chunk) => write(chunk.data, chunk.position) });
    output = new Output({
      format: new Mp4OutputFormat(),
      target: new StreamTarget(writable, { chunked: true }),
    });
    video = new CanvasSource(canvas, {
      codec: 'avc',
      bitrate: Math.round(size.width * size.height * fps * settings.quality),
      keyFrameInterval: 2,
    });
    output.addVideoTrack(video, { frameRate: fps });
    audioBuffer = await mixAudio(project, urls);
    if (audioBuffer) {
      audio = new AudioBufferSource({ codec: 'aac', bitrate: 192000 });
      output.addAudioTrack(audio);
    }
    await output.start();
  }

  // The last frame read before a camera starts or a file ends stays on screen.
  let lastScreen = null;
  let lastCamera = null;
  try {
    // Sound goes in first so the file interleaves without holding the video in memory.
    const audioDone = audio ? audio.add(audioBuffer) : Promise.resolve();
    audioDone.catch(() => {});
    for (let i = 0; i < count; i++) {
      if (signal?.aborted) throw new Error('cancelado');
      const nextScreen = (await screenFrames.next()).value;
      if (nextScreen) {
        lastScreen?.close();
        lastScreen = nextScreen;
      }
      if (cameraFrames) {
        const next = (await cameraFrames.next()).value;
        lastCamera?.close();
        lastCamera = next || null;
      }
      if (!lastScreen) continue;
      const frame = (sample) =>
        sample && { image: sample.toCanvasImageSource(), width: sample.displayWidth, height: sample.displayHeight };
      renderer.draw(ctx, times[i], frame(lastScreen), frame(lastCamera));
      if (gif) {
        const { data } = ctx.getImageData(0, 0, size.width, size.height);
        const palette = quantize(data, 256);
        encoder.writeFrame(applyPalette(data, palette), size.width, size.height, { palette, delay: 1000 / fps });
      } else {
        await video.add(i / fps, 1 / fps);
      }
      progress((i + 1) / count);
    }
    if (gif) {
      encoder.finish();
      await write(encoder.bytes(), 0);
    } else {
      await audioDone;
      await output.finalize();
    }
  } catch (error) {
    if (output && output.state !== 'finalized') await output.cancel().catch(() => {});
    throw error;
  } finally {
    lastScreen?.close();
    lastCamera?.close();
    await screenFrames.return?.();
    await cameraFrames?.return?.();
    screen.input.dispose();
    camera?.input.dispose();
  }
  return size;
}
