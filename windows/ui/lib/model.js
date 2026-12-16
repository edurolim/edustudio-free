// Project model. The JSON is the same one the Mac app writes (mac/Sources/Model.swift),
// so a project folder opens on both.

export const gradientPresets = [
  ['Violeta', '#4776E6', '#8E54E9'],
  ['Pôr do sol', '#FF7E5F', '#FEB47B'],
  ['Oceano', '#0F2027', '#2C5364'],
  ['Menta', '#11998E', '#38EF7D'],
  ['Rosa', '#EE0979', '#FF6A00'],
  ['Noite', '#141E30', '#243B55'],
  ['Céu', '#56CCF2', '#2F80ED'],
  ['Grafite', '#232526', '#414345'],
];

export const aspectRatios = {
  'Auto': null,
  '16:9': 16 / 9,
  '9:16': 9 / 16,
  '1:1': 1,
  '4:3': 4 / 3,
  '3:4': 3 / 4,
};

export function defaultStyle() {
  return {
    aspect: 'Auto',
    background: 'gradient',
    gradientIndex: 0,
    colorHex: '#4776E6',
    backgroundBlur: 3.5,
    padding: 0.113,
    cornerRadius: 12,
    shadow: 0.35,
    cursorSize: 48,
    hideCursor: false,
    clickEffect: 'ripple',
    cameraLayout: 'overlay',
    cameraX: 1,
    cameraY: 1,
    cameraSize: 0.32,
    cameraRadius: 0.15,
    cameraAspect: 1,
    cameraMirror: false,
    cameraZoomScale: 0.8,
    splitRatio: 2 / 3,
    muteMicrophone: false,
    muteSystemAudio: false,
    springStiffness: 125,
  };
}

export function newZoom(values) {
  return {
    id: crypto.randomUUID().toUpperCase(),
    start: 0,
    end: 0,
    level: 1.6,
    mode: 'auto',
    targetX: 0.5,
    targetY: 0.5,
    instant: false,
    ...values,
  };
}

/** The kept pieces of the recording, in source seconds. */
export function segments(project) {
  if (project.clips && project.clips.length) return project.clips;
  return [{ start: project.trimStart, end: project.trimEnd }];
}

export function setSegments(project, clips) {
  project.clips = clips;
  project.trimStart = clips.length ? clips[0].start : 0;
  project.trimEnd = clips.length ? clips[clips.length - 1].end : project.duration;
}

export function outputDuration(project) {
  return segments(project).reduce((sum, c) => sum + c.end - c.start, 0);
}

export function sourceTime(project, output) {
  let left = Math.max(0, output);
  const list = segments(project);
  for (const clip of list) {
    if (left < clip.end - clip.start) return clip.start + left;
    left -= clip.end - clip.start;
  }
  return list.length ? list[list.length - 1].end : 0;
}

/** Times inside a removed part land on the cut. */
export function outputTime(project, source) {
  let passed = 0;
  for (const clip of segments(project)) {
    if (source < clip.end) return passed + Math.max(0, source - clip.start);
    passed += clip.end - clip.start;
  }
  return passed;
}

export const AutoZoom = {
  leadIn: 0.3,
  holdAfter: 2.5,
  mergeGap: 1.0,
  // A click this close to the end is the one that stopped the recording.
  ignoreTail: 0.6,
};

export function autoZooms(clicks, duration) {
  const zooms = [];
  const sorted = [...clicks].sort((a, b) => a.down - b.down);
  for (const click of sorted) {
    if (!(click.down < duration - AutoZoom.ignoreTail)) continue;
    const start = Math.max(0, click.down - AutoZoom.leadIn);
    const end = Math.min(duration, Math.max(click.up, click.down) + AutoZoom.holdAfter);
    const last = zooms[zooms.length - 1];
    if (last && start - last.end < AutoZoom.mergeGap) last.end = Math.max(last.end, end);
    else zooms.push(newZoom({ start, end, targetX: click.x, targetY: click.y }));
  }
  return zooms;
}

export function newProject(values) {
  const project = {
    name: '',
    duration: 0,
    screenFile: 'screen.mp4',
    cameraOffset: 0,
    micOffset: 0,
    systemAudioOffset: 0,
    pointWidth: 1920,
    mouse: [],
    clicks: [],
    zooms: [],
    trimStart: 0,
    trimEnd: 0,
    style: defaultStyle(),
    ...values,
  };
  project.trimEnd = project.duration;
  project.zooms = autoZooms(project.clicks, project.duration);
  return project;
}

/** Size of the final video. "height" means the short side, so 1080p vertical is 1080x1920. */
export function outputSize(style, source, height) {
  const ratio = aspectRatios[style.aspect] ?? source.width / source.height;
  const w = ratio >= 1 ? height * ratio : height;
  const h = ratio >= 1 ? height : height / ratio;
  return { width: Math.floor(Math.floor(w) / 2) * 2, height: Math.floor(Math.floor(h) / 2) * 2 };
}
