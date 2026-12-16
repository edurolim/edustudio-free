// Runs the real recording and export code with a made-up camera and microphone,
// then looks inside the exported files.

import { startRecording } from './lib/recording.js';
import { exportVideo } from './lib/export.js';
import { openVideo } from './lib/media.js';

const wait = (ms) => new Promise((r) => setTimeout(r, ms));

function fakeCamera() {
  const canvas = document.createElement('canvas');
  canvas.width = 640;
  canvas.height = 480;
  const ctx = canvas.getContext('2d');
  let n = 0;
  setInterval(() => {
    ctx.fillStyle = '#2f80ed';
    ctx.fillRect(0, 0, 640, 480);
    ctx.fillStyle = '#fff';
    ctx.fillRect((n += 8) % 640, 200, 80, 80);
  }, 33);
  return canvas.captureStream(30);
}

function fakeMicrophone() {
  const context = new AudioContext();
  const tone = context.createOscillator();
  const output = context.createMediaStreamDestination();
  tone.frequency.value = 440;
  tone.connect(output);
  tone.start();
  context.resume();
  return output.stream;
}

/** Looks at one decoded frame: what color share it has and how bright it is. */
function inspect(ctx, width, height) {
  const { data } = ctx.getImageData(0, 0, width, height);
  let magenta = 0;
  let accent = 0;
  let light = 0;
  for (let i = 0; i < data.length; i += 4) {
    const [r, g, b] = [data[i], data[i + 1], data[i + 2]];
    if (r > 220 && g < 40 && b > 220) magenta++;
    if (Math.abs(r - 217) < 12 && Math.abs(g - 119) < 12 && Math.abs(b - 87) < 12) accent++;
    light += (r + g + b) / 3;
  }
  return { magenta, accent, brightness: Math.round(light / (data.length / 4)) };
}

async function middleFrame(url, name) {
  const video = await openVideo(url);
  const frame = await video.sink.getSample(video.duration / 2);
  const still = new OffscreenCanvas(video.width, video.height);
  const ctx = still.getContext('2d', { willReadFrequently: true });
  frame.draw(ctx, 0, 0);
  frame.close();
  await window.edu.selftestWrite(name, new Uint8Array(await (await still.convertToBlob()).arrayBuffer()), 0);
  video.input.dispose();
  return { size: [video.width, video.height], duration: video.duration, ...inspect(ctx, video.width, video.height) };
}

/** Records a window or a region for a moment, to check those two ways of capturing. */
async function short(target, name) {
  try {
    const recording = await startRecording(target, {});
    await wait(3000);
    const { project, id } = await recording.stop();
    const { urls } = await window.edu.projectLoad(id);
    return { mouse: project.mouse.length, clicks: project.clicks.length, ...(await middleFrame(urls.screen, name)) };
  } catch (error) {
    return { error: String(error?.message || error) };
  }
}

window.probeSystemAudio = async () => {
  try {
    const stream = await navigator.mediaDevices.getDisplayMedia({ video: true, audio: true });
    const count = stream.getAudioTracks().length;
    stream.getTracks().forEach((t) => t.stop());
    return count ? 'ok' : 'sem faixa de áudio';
  } catch (error) {
    return String(error.message || error);
  }
};

async function main() {
  const result = { ok: false };
  try {
    const { displays, windows } = await window.edu.targets();
    result.displays = displays.length;
    result.windows = windows.length;

    const recording = await startRecording(
      { mode: 'display', displayId: displays.find((d) => d.primary)?.id },
      { camera: fakeCamera(), mic: fakeMicrophone() },
    );
    await wait(6000);
    const { project, id, problems } = await recording.stop();
    result.problems = problems;
    result.recording = {
      duration: project.duration,
      mouse: project.mouse.length,
      clicks: project.clicks.length,
      zooms: project.zooms.length,
      pointWidth: project.pointWidth,
      cameraOffset: project.cameraOffset,
      micOffset: project.micOffset,
    };

    const { urls } = await window.edu.projectLoad(id);
    result.screen = await middleFrame(urls.screen, 'screen.png');
    // Neither the camera window nor the stop button may be in the picture.
    result.controlsInVideo = result.screen.magenta > 500 || result.screen.accent > 500;

    for (const settings of [
      { format: 'mp4', height: 720, fps: 30, quality: 0.1 },
      { format: 'gif', height: 360, fps: 10, quality: 0.1 },
    ]) {
      const name = `export.${settings.format}`;
      const started = Date.now();
      await exportVideo(project, urls, settings, (bytes, position) => window.edu.selftestWrite(name, bytes, position), () => {});
      result[settings.format] = { seconds: (Date.now() - started) / 1000 };
    }
    const display = displays.find((d) => d.primary)?.id;
    const [first] = windows;
    if (first) result.windowCapture = await short({ mode: 'window', window: first.id }, 'window.png');
    result.areaCapture = await short(
      { mode: 'area', displayId: display, area: { x: 100, y: 80, width: 801, height: 601 } },
      'area.png',
    );
    result.folder = await window.edu.selftestFolder(id);
    result.ok = project.duration > 3 && project.mouse.length > 30 && project.clicks.length >= 1 &&
      project.zooms.length >= 1 && !problems.length && !result.controlsInVideo &&
      result.windowCapture?.brightness > 5 && result.areaCapture?.size?.[0] > 300;
  } catch (error) {
    result.error = String(error?.stack || error);
    console.error(result.error);
  }
  window.edu.selftestDone(result);
}

main();
