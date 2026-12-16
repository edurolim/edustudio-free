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
    const screen = await openVideo(urls.screen);
    result.recording.size = [screen.width, screen.height];
    result.recording.videoDuration = screen.duration;
    const frame = await screen.sink.getSample(screen.duration / 2);
    const still = new OffscreenCanvas(screen.width, screen.height);
    frame.draw(still.getContext('2d'), 0, 0);
    frame.close();
    await window.edu.selftestWrite('screen.png', new Uint8Array(await (await still.convertToBlob()).arrayBuffer()), 0);

    for (const settings of [
      { format: 'mp4', height: 720, fps: 30, quality: 0.1 },
      { format: 'gif', height: 360, fps: 10, quality: 0.1 },
    ]) {
      const name = `export.${settings.format}`;
      const started = Date.now();
      await exportVideo(project, urls, settings, (bytes, position) => window.edu.selftestWrite(name, bytes, position), () => {});
      result[settings.format] = { seconds: (Date.now() - started) / 1000 };
    }
    result.folder = await window.edu.selftestFolder(id);
    result.ok = project.duration > 3 && project.mouse.length > 30 && project.clicks.length >= 1 &&
      project.zooms.length >= 1 && !problems.length;
  } catch (error) {
    result.error = String(error?.stack || error);
    console.error(result.error);
  }
  window.edu.selftestDone(result);
}

main();
