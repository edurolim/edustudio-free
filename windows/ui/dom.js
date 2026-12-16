// Tiny helpers to build the interface: elements, icons and the few custom controls.

export function h(tag, props = {}, ...children) {
  const node = document.createElement(tag);
  for (const [key, value] of Object.entries(props || {})) {
    if (value === undefined || value === null || value === false) continue;
    if (key.startsWith('on')) node.addEventListener(key.slice(2).toLowerCase(), value);
    else if (key === 'class') node.className = value;
    else if (key === 'style') node.style.cssText = value;
    else if (key in node) node[key] = value;
    else node.setAttribute(key, value);
  }
  node.append(...children.flat().filter((c) => c !== null && c !== undefined && c !== false));
  return node;
}

// 24x24 stroke icons drawn for EduStudio.
const ICONS = {
  close: '<path d="M6 6l12 12M18 6L6 18"/>',
  grip: '<path d="M5 8h14M5 12h14M5 16h14"/>',
  display: '<rect x="3" y="4" width="18" height="13" rx="2"/><path d="M8 21h8M12 17v4"/>',
  window: '<rect x="3" y="4" width="18" height="16" rx="2"/><path d="M3 9h18M6 6.5h.01M9 6.5h.01"/>',
  area: '<path d="M4 8V5a1 1 0 011-1h3M16 4h3a1 1 0 011 1v3M20 16v3a1 1 0 01-1 1h-3M8 20H5a1 1 0 01-1-1v-3M11 4h2M11 20h2M4 11v2M20 11v2"/>',
  sound: '<path d="M4 10v4h3l5 4V6l-5 4H4zM16 9a4 4 0 010 6M18.5 6.5a8 8 0 010 11"/>',
  mute: '<path d="M4 10v4h3l5 4V6l-5 4H4zM16 10l5 4M21 10l-5 4"/>',
  folder: '<path d="M3 7a2 2 0 012-2h4l2 2h8a2 2 0 012 2v8a2 2 0 01-2 2H5a2 2 0 01-2-2z"/>',
  timer: '<circle cx="12" cy="13" r="8"/><path d="M12 9v4l3 2M9 2h6"/>',
  record: '<circle cx="12" cy="12" r="9"/><circle class="solid" cx="12" cy="12" r="4"/>',
  stop: '<rect class="solid" x="6" y="6" width="12" height="12" rx="2"/>',
  camera: '<rect x="3" y="6" width="13" height="12" rx="2"/><path d="M16 10l5-3v10l-5-3"/>',
  cameraOff: '<rect x="3" y="6" width="13" height="12" rx="2"/><path d="M16 10l5-3v10l-5-3M3 3l18 18"/>',
  mic: '<rect x="9" y="3" width="6" height="11" rx="3"/><path d="M5 11a7 7 0 0014 0M12 18v3"/>',
  micOff: '<rect x="9" y="3" width="6" height="11" rx="3"/><path d="M5 11a7 7 0 0014 0M12 18v3M3 3l18 18"/>',
  film: '<rect x="3" y="4" width="18" height="16" rx="2"/><path d="M7 4v16M17 4v16M3 9h4M3 15h4M17 9h4M17 15h4"/>',
  undo: '<path d="M9 14L4 9l5-5M4 9h10a6 6 0 010 12h-3"/>',
  redo: '<path d="M15 14l5-5-5-5M20 9H10a6 6 0 000 12h3"/>',
  export: '<path d="M12 15V3M8 7l4-4 4 4M5 12v7a2 2 0 002 2h10a2 2 0 002-2v-7"/>',
  background: '<rect x="3" y="4" width="18" height="16" rx="2"/><circle cx="8.5" cy="9.5" r="1.5"/><path d="M21 16l-5-5-9 9"/>',
  cursor: '<path d="M6 3l12 9-5 1 3 6-3 1.5-3-6-4 4z"/>',
  zoom: '<circle cx="10.5" cy="10.5" r="6.5"/><path d="M15.5 15.5L21 21M8 10.5h5M10.5 8v5"/>',
  captions: '<path d="M4 5h16a1 1 0 011 1v10a1 1 0 01-1 1H9l-5 4V6a1 1 0 011-1zM7 10h4M14 10h3M7 13.5h7"/>',
  sparkles: '<path d="M11 4l2 6 6 2-6 2-2 6-2-6-6-2 6-2zM18 3v4M16 5h4"/>',
  wide: '<rect x="2.5" y="7" width="19" height="10" rx="1.5"/>',
  vertical: '<rect x="7.5" y="2.5" width="9" height="19" rx="1.5"/>',
  square: '<rect x="5" y="5" width="14" height="14" rx="1.5"/>',
  classic: '<rect x="4" y="6" width="16" height="12" rx="1.5"/>',
  tall: '<rect x="6" y="4" width="12" height="16" rx="1.5"/>',
  shrink: '<path d="M4 9h5V4M20 15h-5v5M9 9L3 3M15 15l6 6"/>',
  inset: '<rect x="5" y="3" width="14" height="18" rx="2"/><rect class="solid" x="8" y="8" width="8" height="8" rx="1"/>',
  grow: '<path d="M14 4h6v6M10 20H4v-6M20 4l-7 7M4 20l7-7"/>',
  scissors: '<circle cx="6" cy="6" r="3"/><circle cx="6" cy="18" r="3"/><path d="M8.5 7.8L20 18M8.5 16.2L20 6"/>',
  trash: '<path d="M4 7h16M9 7V4h6v3M6 7l1 13h10l1-13M10 11v5M14 11v5"/>',
  start: '<path class="solid" d="M19 5v14l-10-7zM5 5h3v14H5z"/>',
  end: '<path class="solid" d="M5 5v14l10-7zM16 5h3v14h-3z"/>',
  play: '<circle class="solid" cx="12" cy="12" r="11"/><path d="M10 8l6 4-6 4z" style="fill:#000;stroke:none"/>',
  pause: '<circle class="solid" cx="12" cy="12" r="11"/><path d="M9.5 8v8M14.5 8v8" style="stroke:#000;stroke-width:2.5"/>',
  gradient: '<circle cx="12" cy="12" r="9"/><path class="solid" d="M12 3a9 9 0 010 18z"/>',
  palette: '<path d="M12 3a9 9 0 100 18c2 0 2-1.500 1.500-2.500s0-2.500 2-2.500H18a3 3 0 003-3c0-5.500-4-10-9-10zM7.500 11h.010M10 7.500h.010M15 7.500h.010"/>',
  drop: '<path d="M12 3s6 7 6 11a6 6 0 01-12 0c0-4 6-11 6-11z"/>',
  margin: '<rect x="3" y="3" width="18" height="18" rx="2"/><rect x="8" y="8" width="8" height="8" rx="1"/>',
  corner: '<path d="M4 20V10a6 6 0 016-6h10"/>',
  shadow: '<rect x="3" y="3" width="13" height="13" rx="2"/><path d="M8 20h11a1 1 0 001-1V8"/>',
  overlay: '<rect x="3" y="4" width="18" height="16" rx="2"/><rect class="solid" x="12" y="12" width="7" height="6" rx="1"/>',
  split: '<rect x="3" y="4" width="18" height="16" rx="2"/><path d="M14 4v16"/>',
  hidden: '<path d="M3 3l18 18M10 6a9 9 0 0111 6 11 11 0 01-3 4M6.500 8A11 11 0 003 12c2 4 5 6 9 6a9 9 0 003-.500"/>',
  mirror: '<path d="M12 3v18M8 8l-5 4 5 4zM16 8l5 4-5 4z"/>',
  circle: '<circle cx="12" cy="12" r="9"/>',
  none: '<circle cx="12" cy="12" r="9"/><path d="M6 6l12 12"/>',
  dot: '<circle class="solid" cx="12" cy="12" r="7"/>',
  wave: '<circle class="solid" cx="12" cy="12" r="2.500"/><path d="M7.500 7.500a6.500 6.500 0 000 9M16.500 7.500a6.500 6.500 0 010 9M4.500 4.500a10.500 10.500 0 000 15M19.500 4.500a10.500 10.500 0 010 15"/>',
  speed: '<path d="M4 18a9 9 0 1116 0M12 14l4-4"/>',
  wand: '<path d="M4 20L15 9M17 3v4M15 5h4M20 11v3M18.500 12.500h3M9 3v2M8 4h2"/>',
  follow: '<path d="M11 4l9 7-4 .800 2.500 4.700-2.500 1.200-2.300-4.800L11 16zM3 8h4M3 12h4M3 16h4"/>',
  target: '<circle cx="12" cy="12" r="7"/><path d="M12 2v5M12 17v5M2 12h5M17 12h5"/>',
  bolt: '<path d="M13 2L4 14h7l-1 8 9-12h-7z"/>',
  hand: '<path d="M9 11V5a1.500 1.500 0 013 0v6l5 1a2 2 0 012 2l-1 7h-8l-5-7c-.500-1 1-2 2-1z"/>',
  key: '<circle cx="8" cy="15" r="5"/><path d="M11.500 11.500L20 3M17 6l3 3M14 9l2 2"/>',
  text: '<path d="M3 7V5h12v2M9 5v14M6 19h6M15 12v-1h7v1M18.500 11v8M17 19h3"/>',
  top: '<path d="M4 3h16M12 21V8M7 13l5-5 5 5"/>',
  middle: '<path d="M4 12h16M12 3v5M9 5.500l3 3 3-3M12 21v-5M9 18.500l3-3 3 3"/>',
  bottom: '<path d="M4 21h16M12 3v13M7 11l5 5 5-5"/>',
  horizontal: '<path d="M3 12h18M7 8l-4 4 4 4M17 8l4 4-4 4"/>',
  updown: '<path d="M12 3v18M8 7l4-4 4 4M8 17l4 4 4-4"/>',
};

export function icon(name, extra = '') {
  const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
  svg.setAttribute('viewBox', '0 0 24 24');
  if (extra) svg.setAttribute('class', extra);
  svg.innerHTML = ICONS[name] || '';
  return svg;
}

export function button(label, iconName, onClick, { kind = '', title, disabled } = {}) {
  return h('button', { class: `button ${kind}`, title, disabled, onClick }, iconName && icon(iconName), label);
}

/** A row of options: [value, title, icon]. With `tall` the icon sits above the name. */
export function choices(value, options, onPick, { tall = false } = {}) {
  return h(
    'div',
    { class: `choices${tall ? ' tall' : ''}` },
    options.map(([option, title, iconName]) =>
      h('button', { class: option === value ? 'on' : '', title, onClick: () => onPick(option) }, iconName && icon(iconName), h('span', {}, title)),
    ),
  );
}

export function slider(title, iconName, value, min, max, onInput) {
  const input = h('input', { type: 'range', min, max, step: (max - min) / 400, 'aria-label': title });
  input.value = value;
  const paint = () => input.style.setProperty('--share', `${((input.value - min) / (max - min)) * 100}%`);
  paint();
  const name = h('span', {}, title);
  input.addEventListener('input', () => {
    paint();
    const label = onInput(Number(input.value));
    if (label) name.textContent = label;
  });
  return h('div', { class: 'group' }, h('div', { class: 'name' }, icon(iconName, 'dim'), name), input);
}

export function toggle(title, iconName, on, onChange) {
  return h(
    'button',
    { class: `switch${on ? ' on' : ''}`, 'aria-pressed': String(!!on), onClick: () => onChange(!on) },
    icon(iconName),
    h('span', {}, title),
    h('i'),
  );
}
