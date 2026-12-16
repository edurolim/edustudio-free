// One recording from start to saved project. The screen, mouse and clicks come from the
// native helper; camera, microphone and computer sound are recorded here.

import { newProject } from './model.js';
import { toMp4 } from './media.js';

const VIDEO_TYPES = ['video/mp4;codecs=avc1.42E01F', 'video/webm;codecs=h264', 'video/webm;codecs=vp8'];
const AUDIO_TYPES = ['audio/mp4;codecs=mp4a.40.2', 'audio/webm;codecs=opus'];

function mediaRecorder(stream, types) {
  const mimeType = types.find((t) => MediaRecorder.isTypeSupported(t));
  const recorder = new MediaRecorder(stream, { mimeType, videoBitsPerSecond: 10_000_000, audioBitsPerSecond: 192_000 });
  const chunks = [];
  const item = { startedAt: 0 };
  recorder.ondataavailable = (e) => e.data.size && chunks.push(e.data);
  const started = new Promise((resolve) => {
    recorder.onstart = () => {
      item.startedAt = Date.now();
      resolve();
    };
  });
  item.start = () => {
    recorder.start(1000);
    return started;
  };
  item.stop = () =>
    new Promise((resolve) => {
      const done = () => resolve(new Blob(chunks, { type: mimeType }));
      if (recorder.state === 'inactive') return done();
      recorder.onstop = done;
      recorder.stop();
    });
  return item;
}

/**
 * Starts recording. The caller owns the streams until this returns; afterwards `stop`
 * releases them.
 * @param streams  { camera?, mic?, system? }
 * @returns { stop(): Promise<{ problems: string[] }> }
 */
export async function startRecording(target, streams) {
  const files = { camera: 'camera.mp4', mic: 'mic.m4a', system: 'system.m4a' };
  const tracks = Object.entries(files)
    .filter(([key]) => streams[key])
    .map(([key, file]) => ({ key, file, recorder: mediaRecorder(streams[key], key === 'camera' ? VIDEO_TYPES : AUDIO_TYPES) }));
  const release = () => Object.values(streams).forEach((s) => s?.getTracks().forEach((t) => t.stop()));

  let capture;
  try {
    // Started first, so nothing is missing at the beginning; the offsets end up negative.
    await Promise.all(tracks.map((t) => t.recorder.start()));
    capture = await window.edu.captureStart(target);
  } catch (error) {
    await Promise.all(tracks.map((t) => t.recorder.stop()));
    release();
    throw error;
  }

  return {
    async stop() {
      const problems = [];
      let result;
      try {
        result = await window.edu.captureStop();
      } catch (error) {
        await Promise.all(tracks.map((t) => t.recorder.stop()));
        release();
        await window.edu.recordingAbort();
        throw error;
      }
      const saved = {};
      for (const track of tracks) {
        try {
          const bytes = await toMp4(await track.recorder.stop());
          await window.edu.recordingFile(track.file, bytes);
          saved[`${track.key === 'system' ? 'systemAudio' : track.key}File`] = track.file;
          saved[`${track.key === 'system' ? 'systemAudio' : track.key}Offset`] =
            (track.recorder.startedAt - capture.t0) / 1000;
        } catch (error) {
          console.error(track.key, error);
          problems.push(track.key);
        }
      }
      release();
      const project = newProject({
        name: capture.name,
        duration: result.duration,
        screenFile: 'screen.mp4',
        pointWidth: result.pointWidth || result.width || 1920,
        mouse: result.mouse,
        clicks: result.clicks,
        crop: [0, 0, 1, 1],
        ...saved,
      });
      // Offered as a starting point: with a camera, show it over the screen.
      if (!project.cameraFile) project.style.cameraLayout = 'overlay';
      await window.edu.recordingFinish(project);
      return { problems, project, id: capture.id };
    },
  };
}
