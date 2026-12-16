// The little floating windows: area selection, countdown, camera bubble and stop button.

import { h, icon } from './dom.js';

const query = new URLSearchParams(location.search);
const pages = { area, countdown, camera, stop };
pages[document.body.dataset.page]();

function area() {
  const label = h('div', { class: 'label' }, 'Arraste para escolher a área · Esc cancela');
  const box = h('div', { class: 'selection', hidden: true });
  const root = h('div', { class: 'area' }, label, box);
  document.body.append(root);
  let start = null;
  let rect = null;
  root.addEventListener('pointerdown', (e) => {
    start = { x: e.clientX, y: e.clientY };
    root.setPointerCapture(e.pointerId);
    root.classList.add('dragging');
    box.hidden = false;
  });
  root.addEventListener('pointermove', (e) => {
    if (!start) return;
    rect = {
      x: Math.min(start.x, e.clientX),
      y: Math.min(start.y, e.clientY),
      width: Math.abs(e.clientX - start.x),
      height: Math.abs(e.clientY - start.y),
    };
    Object.assign(box.style, { left: `${rect.x}px`, top: `${rect.y}px`, width: `${rect.width}px`, height: `${rect.height}px` });
    label.textContent = `${Math.round(rect.width)} × ${Math.round(rect.height)}`;
  });
  root.addEventListener('pointerup', () => {
    const valid = rect && rect.width > 40 && rect.height > 40;
    window.edu.areaDone(valid ? rect : null);
  });
  window.addEventListener('keydown', (e) => e.key === 'Escape' && window.edu.areaDone(null));
}

function countdown() {
  let left = Number(query.get('seconds')) || 3;
  const number = h('div', { class: 'number' }, String(left));
  document.body.append(number);
  setInterval(() => (number.textContent = String(Math.max(1, --left))), 1000);
}

async function camera() {
  // Self test: a flat magenta window that must not appear in the recorded video.
  if (query.get('device') === 'test') {
    document.body.append(h('div', { class: 'bubble', style: 'background:#ff00ff' }));
    return;
  }
  const video = h('video', { class: 'bubble', autoplay: true, muted: true, playsInline: true });
  document.body.append(video);
  try {
    video.srcObject = await navigator.mediaDevices.getUserMedia({
      video: { deviceId: { exact: query.get('device') }, width: { ideal: 640 } },
    });
  } catch {
    window.edu.closeWindow();
  }
}

function stop() {
  const time = h('span', { class: 'time' }, '0:00');
  const start = Date.now();
  setInterval(() => {
    const s = Math.floor((Date.now() - start) / 1000);
    time.textContent = `${Math.floor(s / 60)}:${String(s % 60).padStart(2, '0')}`;
  }, 250);
  document.body.append(
    h(
      'div',
      { class: 'pill' },
      h('span', { class: 'dot' }),
      time,
      h('button', { class: 'button primary', title: 'Ctrl+Shift+S', onClick: () => window.edu.stop() }, icon('stop'), 'Parar'),
    ),
  );
}
