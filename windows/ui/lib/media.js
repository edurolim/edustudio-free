// Reading and converting media with mediabunny.

import {
  ALL_FORMATS,
  BlobSource,
  BufferTarget,
  Conversion,
  Input,
  Mp4OutputFormat,
  Output,
  UrlSource,
  VideoSampleSink,
} from '/modules/mediabunny/dist/bundles/mediabunny.mjs';

export async function openVideo(url) {
  const input = new Input({ source: new UrlSource(url), formats: ALL_FORMATS });
  const track = await input.getPrimaryVideoTrack();
  if (!track) throw new Error('Não encontrei vídeo no arquivo.');
  return {
    input,
    sink: new VideoSampleSink(track),
    first: await track.getFirstTimestamp(),
    width: await track.getDisplayWidth(),
    height: await track.getDisplayHeight(),
    duration: await input.computeDuration([track]),
  };
}

/**
 * MediaRecorder writes files without an index, which cannot be seeked well. This rewrites
 * them as a regular MP4 (H.264 / AAC), copying the data when the codec already fits.
 */
export async function toMp4(blob) {
  const input = new Input({ source: new BlobSource(blob), formats: ALL_FORMATS });
  const output = new Output({ format: new Mp4OutputFormat({ fastStart: 'in-memory' }), target: new BufferTarget() });
  const conversion = await Conversion.init({ input, output, video: { codec: 'avc' }, audio: { codec: 'aac' } });
  if (!conversion.isValid || conversion.discardedTracks.length) throw new Error('Não consegui converter a gravação.');
  await conversion.execute();
  return output.target.buffer;
}
