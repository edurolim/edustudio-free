// The floating bar where a recording is set up.

import { h, icon } from './dom.js';
import { startRecording } from './lib/recording.js';

const saved = JSON.parse(localStorage.getItem('recorder') || '{}');
const state = {
  mode: 'display',
  displayId: saved.displayId ?? null,
  window: null,
  area: null,
  cameraId: saved.cameraId || '',
  micId: saved.micId || '',
  systemAudio: saved.systemAudio ?? false,
  countdown: saved.countdown ?? 3,
};
let targets = { windows: [], displays: [] };
let cameras = [];
let microphones = [];
let recording = null;
let busy = false;
let message = '';

function remember() {
  const { displayId, cameraId, micId, systemAudio, countdown } = state;
  localStorage.setItem('recorder', JSON.stringify({ displayId, cameraId, micId, systemAudio, countdown }));
}

function say(text) {
  message = text;
  render();
}

async function refresh() {
  try {
    targets = await window.edu.targets();
  } catch (error) {
    say(error.message);
  }
  const devices = await navigator.mediaDevices.enumerateDevices();
  cameras = devices.filter((d) => d.kind === 'videoinput');
  microphones = devices.filter((d) => d.kind === 'audioinput' && d.deviceId !== 'communications');
  if (!cameras.some((d) => d.deviceId === state.cameraId)) state.cameraId = '';
  if (!microphones.some((d) => d.deviceId === state.micId)) state.micId = '';
  if (!targets.displays.some((d) => d.id === state.displayId)) {
    state.displayId = (targets.displays.find((d) => d.primary) || targets.displays[0])?.id ?? null;
  }
  if (!targets.windows.some((w) => w.id === state.window)) state.window = targets.windows[0]?.id ?? null;
  render();
}

const ready = () =>
  !busy && (state.mode === 'display' || (state.mode === 'window' && state.window) || (state.mode === 'area' && state.area));

async function chooseArea() {
  const area = await window.edu.selectArea();
  if (area) {
    state.area = { x: area.x, y: area.y, width: area.width, height: area.height };
    state.displayId = area.displayId;
  }
  render();
}

async function record() {
  if (!ready()) return;
  busy = true;
  message = '';
  render();
  const streams = {};
  try {
    // Asked first: it needs to run right after the click.
    if (state.systemAudio) {
      const all = await navigator.mediaDevices.getDisplayMedia({ video: { frameRate: 1, width: 320 }, audio: true });
      if (all.getAudioTracks().length) streams.system = new MediaStream(all.getAudioTracks());
      all.getVideoTracks().forEach((t) => t.stop());
    }
    if (state.cameraId) {
      streams.camera = await navigator.mediaDevices.getUserMedia({
        video: { deviceId: { exact: state.cameraId }, width: { ideal: 1920 }, height: { ideal: 1080 }, frameRate: { ideal: 30 } },
      });
    }
    if (state.micId) {
      streams.mic = await navigator.mediaDevices.getUserMedia({ audio: { deviceId: { exact: state.micId } } });
    }
    await window.edu.countdown(state.countdown, state.displayId);
    recording = await startRecording(
      { mode: state.mode, displayId: state.displayId, window: state.window, area: state.area },
      streams,
    );
  } catch (error) {
    Object.values(streams).forEach((s) => s.getTracks().forEach((t) => t.stop()));
    busy = false;
    say(error.message.replace(/^Error invoking remote method '[^']+': (Error: )?/, ''));
  }
}

window.edu.onStopRequested(async () => {
  if (!recording) return;
  const current = recording;
  recording = null;
  try {
    await current.stop();
  } catch (error) {
    busy = false;
    say(error.message.replace(/^Error invoking remote method '[^']+': (Error: )?/, ''));
  }
});

function tool(label, iconName, on, onClick, title) {
  return h('button', { class: `tool${on ? ' on' : ''}`, title: title || label, onClick }, icon(iconName), label);
}

function select(value, options, onPick, title) {
  const node = h(
    'select',
    { title, onChange: (e) => onPick(e.target.value) },
    options.map(([id, name]) => h('option', { value: id }, name)),
  );
  node.value = value ?? '';
  return node;
}

function targetPicker() {
  if (state.mode === 'window') {
    if (!targets.windows.length) return h('span', { class: 'small' }, 'Nenhuma janela');
    return select(state.window, targets.windows.map((w) => [w.id, w.title]), (id) => (state.window = id), 'Janela');
  }
  if (state.mode === 'area') {
    const label = state.area ? `${Math.round(state.area.width)}×${Math.round(state.area.height)}` : 'Escolher área';
    return h('button', { class: 'button', onClick: chooseArea }, label);
  }
  if (targets.displays.length < 2) return null;
  return select(
    state.displayId,
    targets.displays.map((d) => [d.id, d.name]),
    (id) => {
      state.displayId = Number(id);
      remember();
    },
    'Tela',
  );
}

function deviceName(device, index, kind) {
  return device.label || `${kind} ${index + 1}`;
}

function render() {
  document.body.replaceChildren(
    h(
      'div',
      { class: 'bar' },
      h('div', { class: 'grip', title: 'Arraste para mover' }, icon('grip')),
      tool('Fechar', 'close', false, () => window.edu.closeWindow()),
      h('div', { class: 'sep' }),
      tool('Tela', 'display', state.mode === 'display', () => {
        state.mode = 'display';
        render();
      }),
      tool('Janela', 'window', state.mode === 'window', () => {
        state.mode = 'window';
        refresh();
      }),
      tool('Área', 'area', state.mode === 'area', () => {
        state.mode = 'area';
        render();
        chooseArea();
      }),
      h('div', { class: 'sep' }),
      targetPicker(),
      h(
        'div',
        { class: 'field' },
        icon(state.cameraId ? 'camera' : 'cameraOff', state.cameraId ? '' : 'dim'),
        select(
          state.cameraId,
          [['', 'Sem câmera'], ...cameras.map((d, i) => [d.deviceId, deviceName(d, i, 'Câmera')])],
          (id) => {
            state.cameraId = id;
            remember();
            window.edu.cameraBubble(id);
            render();
          },
          'Câmera',
        ),
      ),
      h(
        'div',
        { class: 'field' },
        icon(state.micId ? 'mic' : 'micOff', state.micId ? '' : 'dim'),
        select(
          state.micId,
          [['', 'Sem microfone'], ...microphones.map((d, i) => [d.deviceId, deviceName(d, i, 'Microfone')])],
          (id) => {
            state.micId = id;
            remember();
            render();
          },
          'Microfone',
        ),
      ),
      tool('Som do PC', state.systemAudio ? 'sound' : 'mute', state.systemAudio, () => {
        state.systemAudio = !state.systemAudio;
        remember();
        render();
      }, 'Gravar também o som do computador'),
      h('div', { class: 'sep' }),
      tool('Projetos', 'folder', false, () => window.edu.openProject(), 'Abrir uma gravação'),
      tool(state.countdown ? `${state.countdown}s` : 'Sem', 'timer', false, () => {
        const steps = [0, 3, 5, 10];
        state.countdown = steps[(steps.indexOf(state.countdown) + 1) % steps.length];
        remember();
        render();
      }, 'Contagem regressiva'),
      h('button', { class: 'button primary', disabled: !ready(), onClick: record }, icon('record'), 'Gravar'),
    ),
    message ? h('div', { class: 'message', title: message }, message) : '',
  );
}

window.edu.onRecorderShown(() => {
  busy = false;
  refresh();
});
navigator.mediaDevices.addEventListener('devicechange', refresh);
render();
refresh().then(() => state.cameraId && window.edu.cameraBubble(state.cameraId));
