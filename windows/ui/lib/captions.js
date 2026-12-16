// Finds the phrases in the microphone track and turns transcriptions into caption lines.
// Same rules as mac/Sources/Captions.swift. The network call is in the main process.

import { segments } from './model.js';

const RATE = 16000;
// Longest phrase sent at once. Shorter means better timing.
const LONGEST = 5.0;

/** The whole track as 16 kHz mono 16-bit samples. */
export async function loadSpeech(url) {
  const data = await (await fetch(url)).arrayBuffer();
  const context = new OfflineAudioContext(1, 1, RATE);
  const buffer = await context.decodeAudioData(data);
  const mono = new Float32Array(buffer.length);
  for (let c = 0; c < buffer.numberOfChannels; c++) {
    const channel = buffer.getChannelData(c);
    for (let i = 0; i < mono.length; i++) mono[i] += channel[i] / buffer.numberOfChannels;
  }
  return Int16Array.from(mono, (v) => Math.max(-1, Math.min(1, v)) * 32767);
}

/** Where somebody is speaking, in seconds from the start of the audio. */
export function phrases(samples) {
  const size = Math.floor(RATE * 0.03);
  if (samples.length < size) return [];
  const seconds = size / RATE;
  const loudness = [];
  for (let start = 0; start <= samples.length - size; start += size) {
    let sum = 0;
    for (let i = start; i < start + size; i++) sum += samples[i] * samples[i];
    loudness.push(Math.sqrt(sum / size));
  }
  const sorted = [...loudness].sort((a, b) => a - b);
  const noise = sorted[Math.floor(sorted.length / 10)];
  const peak = sorted[Math.floor((sorted.length * 99) / 100)];
  if (!(peak > 100)) return [];
  const threshold = Math.min(Math.max(noise * 3, peak * 0.08, 80), peak * 0.4);

  // Runs of loud frames, ignoring pauses too short to split a sentence.
  let runs = [];
  loudness.forEach((value, i) => {
    if (value < threshold) return;
    const last = runs[runs.length - 1];
    if (last && (i - last.to) * seconds < 0.3) last.to = i + 1;
    else runs.push({ from: i, to: i + 1 });
  });
  runs = runs.filter((r) => (r.to - r.from) * seconds >= 0.2);

  // Long stretches are split at their quietest moment.
  const split = [];
  const limit = Math.floor(LONGEST / seconds);
  for (const run of runs) {
    let from = run.from;
    while (run.to - from > limit) {
      let cut = from + Math.floor((limit * 2) / 5);
      for (let i = cut; i < from + limit; i++) if (loudness[i] < loudness[cut]) cut = i;
      split.push({ from, to: cut });
      from = cut;
    }
    split.push({ from, to: run.to });
  }

  // Very short neighbours go together: the model hears them better with context.
  const spans = [];
  for (const run of split) {
    const span = { start: run.from * seconds, end: run.to * seconds };
    const last = spans[spans.length - 1];
    if (last && span.start - last.end < 0.5 && span.end - last.start <= LONGEST) last.end = span.end;
    else spans.push(span);
  }

  // A little air around each one, without overlapping.
  const total = samples.length / RATE;
  const padded = spans.map((s) => ({ ...s }));
  for (let i = 0; i < spans.length; i++) {
    const floor = i > 0 ? padded[i - 1].end : 0;
    const ceiling = i + 1 < spans.length ? spans[i + 1].start : total;
    padded[i].start = Math.max(floor, spans[i].start - 0.15);
    padded[i].end = Math.min(ceiling, spans[i].end + 0.2);
  }
  return padded;
}

/** Only what is still in the video, so removed parts are neither paid for nor shown. */
export function keptSpans(project, spans) {
  const offset = project.micOffset;
  const kept = [];
  for (const phrase of spans) {
    for (const clip of segments(project)) {
      const start = Math.max(phrase.start, clip.start - offset);
      const end = Math.min(phrase.end, clip.end - offset);
      if (end - start >= 0.25) kept.push({ start, end });
    }
  }
  return kept;
}

export function wav(samples, span) {
  const from = Math.max(0, Math.floor(span.start * RATE));
  const to = Math.min(samples.length, Math.floor(span.end * RATE));
  const part = samples.subarray(from, Math.max(from, to));
  const bytes = new ArrayBuffer(44 + part.length * 2);
  const view = new DataView(bytes);
  const text = (at, value) => [...value].forEach((c, i) => view.setUint8(at + i, c.charCodeAt(0)));
  text(0, 'RIFF');
  view.setUint32(4, 36 + part.length * 2, true);
  text(8, 'WAVE');
  text(12, 'fmt ');
  view.setUint32(16, 16, true);
  view.setUint16(20, 1, true);
  view.setUint16(22, 1, true);
  view.setUint32(24, RATE, true);
  view.setUint32(28, RATE * 2, true);
  view.setUint16(32, 2, true);
  view.setUint16(34, 16, true);
  text(36, 'data');
  view.setUint32(40, part.length * 2, true);
  new Int16Array(bytes, 44).set(part);
  return new Uint8Array(bytes);
}

/** Breaks a phrase into short captions. Each gets time in proportion to its length. */
export function lines(text, start, end) {
  const pieces = [];
  let current = '';
  for (const word of text.split(/\s+/).filter(Boolean)) {
    if (current && current.length + word.length + 1 > 34) {
      pieces.push(current);
      current = '';
    }
    current += current ? ` ${word}` : word;
    if ('.?!'.includes(word[word.length - 1]) && current.length > 12) {
      pieces.push(current);
      current = '';
    }
  }
  if (current) pieces.push(current);

  const total = Math.max(1, pieces.reduce((sum, p) => sum + p.length, 0));
  let time = start;
  return pieces.map((piece) => {
    const length = ((end - start) * piece.length) / total;
    const caption = { id: crypto.randomUUID().toUpperCase(), start: time, end: time + length, text: piece };
    time += length;
    return caption;
  });
}
