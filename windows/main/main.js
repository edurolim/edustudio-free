const {
  app,
  BrowserWindow,
  Menu,
  Tray,
  desktopCapturer,
  dialog,
  globalShortcut,
  ipcMain,
  nativeImage,
  nativeTheme,
  protocol,
  screen,
  session,
  shell,
} = require('electron');
const fs = require('node:fs');
const fsp = require('node:fs/promises');
const path = require('node:path');
const { Readable } = require('node:stream');
const capture = require('./capture');
const openai = require('./transcribe');

const ROOT = path.join(__dirname, '..');
const ORIGIN = 'app://edu';
const STOP_SHORTCUT = 'Control+Shift+S';
const selftest = process.argv.find((a) => a.startsWith('--selftest='))?.slice('--selftest='.length);

// Playback is started by keyboard shortcuts too.
app.commandLine.appendSwitch('autoplay-policy', 'no-user-gesture-required');

protocol.registerSchemesAsPrivileged([
  { scheme: 'app', privileges: { standard: true, secure: true, supportFetchAPI: true, stream: true } },
]);

let recorder = null;
let bubble = null;
let stopPill = null;
let tray = null;
let session_ = null; // the recording in progress
const projects = new Map(); // id -> folder
const editors = new Map(); // folder -> window
const exports_ = new Map(); // id -> { file, handle }
let counter = 0;
let uiTest = false; // the self test is going through the real buttons

// MARK: files

const libraryFolder = () => process.env.EDU_LIBRARY || path.join(app.getPath('videos'), 'EduStudio');

const TYPES = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'text/javascript',
  '.mjs': 'text/javascript',
  '.css': 'text/css',
  '.png': 'image/png',
  '.jpg': 'image/jpeg',
  '.jpeg': 'image/jpeg',
  '.webp': 'image/webp',
  '.mp4': 'video/mp4',
  '.m4a': 'audio/mp4',
  '.mov': 'video/quicktime',
  '.webm': 'video/webm',
};

function inside(base, relative) {
  const file = path.resolve(base, relative);
  return file.startsWith(path.resolve(base) + path.sep) ? file : null;
}

function resolveURL(url) {
  const parts = decodeURIComponent(new URL(url).pathname).split('/').filter(Boolean);
  const [area, ...rest] = parts;
  if (area === 'ui') return inside(path.join(ROOT, 'ui'), rest.join('/'));
  if (area === 'modules') return inside(path.join(ROOT, 'node_modules'), rest.join('/'));
  if (area === 'project') {
    const folder = projects.get(rest[0]);
    return folder ? inside(folder, rest.slice(1).join('/')) : null;
  }
  return null;
}

/** Serves the app's own files and project media, with byte ranges so video can seek. */
async function serve(request) {
  const file = resolveURL(request.url);
  let stat = null;
  try {
    if (file) stat = await fsp.stat(file);
  } catch {}
  if (!stat?.isFile()) return new Response('', { status: 404 });
  const headers = {
    'Content-Type': TYPES[path.extname(file).toLowerCase()] || 'application/octet-stream',
    'Accept-Ranges': 'bytes',
    'Cache-Control': 'no-store',
  };
  let start = 0;
  let end = stat.size - 1;
  let status = 200;
  const range = /bytes=(\d*)-(\d*)/.exec(request.headers.get('range') || '');
  if (range && (range[1] || range[2])) {
    if (range[1]) {
      start = Number(range[1]);
      if (range[2]) end = Math.min(end, Number(range[2]));
    } else {
      start = Math.max(0, stat.size - Number(range[2]));
    }
    if (start > end) return new Response('', { status: 416, headers: { 'Content-Range': `bytes */${stat.size}` } });
    status = 206;
    headers['Content-Range'] = `bytes ${start}-${end}/${stat.size}`;
  }
  headers['Content-Length'] = String(Math.max(0, end - start + 1));
  if (stat.size === 0) return new Response('', { headers });
  return new Response(Readable.toWeb(fs.createReadStream(file, { start, end })), { status, headers });
}

function projectID(folder) {
  for (const [id, f] of projects) if (f === folder) return id;
  const id = `p${++counter}`;
  projects.set(id, folder);
  return id;
}

function describeProject(folder) {
  const project = JSON.parse(fs.readFileSync(path.join(folder, 'project.json'), 'utf8'));
  const id = projectID(folder);
  const url = (name) => (name ? `${ORIGIN}/project/${id}/${encodeURIComponent(name)}` : null);
  // The background picture is copied into the project; find it there even if the folder moved.
  const image = project.style?.imagePath;
  const imageName = image && fs.existsSync(path.join(folder, path.basename(image))) ? path.basename(image) : null;
  return {
    id,
    project,
    urls: {
      screen: url(project.screenFile),
      camera: url(project.cameraFile),
      mic: url(project.micFile),
      system: url(project.systemAudioFile),
      background: url(imageName),
    },
  };
}

async function saveProject(folder, project) {
  const file = path.join(folder, 'project.json');
  await fsp.writeFile(`${file}.tmp`, JSON.stringify(project, null, 2));
  await fsp.rename(`${file}.tmp`, file);
}

// MARK: windows

function makeWindow(page, options, query) {
  const window = new BrowserWindow({
    backgroundColor: '#07090B',
    show: false,
    ...options,
    webPreferences: {
      preload: path.join(__dirname, 'preload.js'),
      backgroundThrottling: false,
      ...options.webPreferences,
    },
  });
  window.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
  window.webContents.on('will-navigate', (event) => event.preventDefault());
  window.loadURL(`${ORIGIN}/ui/${page}.html${query ? `?${new URLSearchParams(query)}` : ''}`);
  return window;
}

/**
 * Small floating windows that never show up in the recording. The ones on screen while
 * recording must be opaque: Windows does not hide transparent windows from the capture.
 */
function makeFloating(page, options, query) {
  const window = makeWindow(
    page,
    {
      frame: false,
      transparent: true,
      backgroundColor: '#00000000',
      resizable: false,
      maximizable: false,
      fullscreenable: false,
      alwaysOnTop: true,
      hasShadow: false,
      ...options,
    },
    query,
  );
  window.setContentProtection(true);
  window.on('show', () => window.setContentProtection(true));
  window.setAlwaysOnTop(true, 'screen-saver');
  return window;
}

const BAR = { width: 900, height: 92 };

function showRecorder() {
  if (session_) return;
  if (recorder) {
    recorder.show();
    recorder.webContents.send('recorder-shown');
    return;
  }
  const area = screen.getPrimaryDisplay().workArea;
  recorder = makeFloating('recorder', {
    ...BAR,
    x: Math.round(area.x + (area.width - BAR.width) / 2),
    y: area.y + area.height - BAR.height - 40,
    title: 'EduStudio',
    skipTaskbar: false,
    icon: path.join(ROOT, 'ui', 'icon.png'),
  });
  recorder.once('ready-to-show', () => recorder.show());
  recorder.on('closed', () => {
    recorder = null;
    closeBubble();
    if (!editors.size) app.quit();
  });
}

function closeBubble() {
  bubble?.destroy();
  bubble = null;
}

function showBubble(deviceId) {
  closeBubble();
  if (!deviceId) return;
  const area = screen.getPrimaryDisplay().workArea;
  const side = 220;
  bubble = makeFloating(
    'camera',
    {
      width: side,
      height: side,
      x: area.x + area.width - side - 24,
      y: area.y + area.height - side - 24,
      transparent: false,
      backgroundColor: '#07090B',
      skipTaskbar: true,
      focusable: false,
    },
    { device: deviceId },
  );
  bubble.once('ready-to-show', () => bubble?.showInactive());
}

function openEditor(folder) {
  const existing = editors.get(folder);
  if (existing) return existing.focus();
  const window = makeWindow(
    'editor',
    { width: 1320, height: 860, minWidth: 1100, minHeight: 700, title: 'EduStudio', icon: path.join(ROOT, 'ui', 'icon.png') },
    { id: projectID(folder) },
  );
  editors.set(folder, window);
  window.once('ready-to-show', () => window.show());
  window.on('closed', () => {
    editors.delete(folder);
    if (!editors.size && !recorder) app.quit();
  });
}

async function chooseProject(parent) {
  const result = await dialog.showOpenDialog(parent, {
    title: 'Abrir uma gravação (escolha a pasta)',
    defaultPath: libraryFolder(),
    properties: ['openDirectory'],
  });
  if (result.canceled) return false;
  const folder = result.filePaths[0];
  if (!fs.existsSync(path.join(folder, 'project.json'))) {
    dialog.showErrorBox('EduStudio', 'Essa pasta não é uma gravação do EduStudio (falta o project.json).');
    return false;
  }
  openEditor(folder);
  return true;
}

/** Lets the user drag a rectangle over any screen. Resolves to null on Esc. */
function selectArea() {
  return new Promise((resolve) => {
    const overlays = [];
    let finished = false;
    const finish = (value) => {
      if (finished) return;
      finished = true;
      ipcMain.removeListener('area-done', done);
      overlays.forEach((w) => !w.isDestroyed() && w.destroy());
      resolve(value);
    };
    const done = (event, rect) => {
      const entry = overlays.find((w) => !w.isDestroyed() && w.webContents === event.sender);
      finish(rect && entry ? { displayId: entry.displayId, ...rect } : null);
    };
    ipcMain.on('area-done', done);
    for (const display of screen.getAllDisplays()) {
      const window = makeFloating('area', { ...display.bounds, skipTaskbar: true, enableLargerThanScreen: true });
      window.setBounds(display.bounds);
      window.displayId = display.id;
      window.once('ready-to-show', () => window.show());
      window.on('closed', () => finish(null));
      overlays.push(window);
    }
  });
}

function countdown(seconds, displayId) {
  if (!seconds) return Promise.resolve();
  const display = screen.getAllDisplays().find((d) => d.id === displayId) || screen.getPrimaryDisplay();
  const side = 180;
  const window = makeFloating(
    'countdown',
    {
      width: side,
      height: side,
      x: Math.round(display.bounds.x + (display.bounds.width - side) / 2),
      y: Math.round(display.bounds.y + (display.bounds.height - side) / 2),
      skipTaskbar: true,
      focusable: false,
    },
    { seconds },
  );
  window.once('ready-to-show', () => window.showInactive());
  return new Promise((resolve) =>
    setTimeout(() => {
      window.destroy();
      resolve();
    }, seconds * 1000),
  );
}

// MARK: recording

/** Arguments that tell the helper what to record. */
function targetArgs(target) {
  if (target.mode === 'window') return ['--window', String(target.window)];
  const display = screen.getAllDisplays().find((d) => d.id === target.displayId) || screen.getPrimaryDisplay();
  const toPixels = (point) => (process.platform === 'win32' ? screen.dipToScreenPoint(point) : point);
  const center = toPixels({
    x: Math.round(display.bounds.x + display.bounds.width / 2),
    y: Math.round(display.bounds.y + display.bounds.height / 2),
  });
  const args = ['--at', `${Math.round(center.x)},${Math.round(center.y)}`];
  if (target.mode === 'area' && target.area) {
    const s = display.scaleFactor;
    const { x, y, width, height } = target.area;
    args.push('--region', [x, y, width, height].map((v) => Math.round(v * s)).join(','));
  }
  return args;
}

function recordingFolder() {
  const now = new Date();
  const two = (n) => String(n).padStart(2, '0');
  const name = `Gravação ${now.getFullYear()}-${two(now.getMonth() + 1)}-${two(now.getDate())} ${two(now.getHours())}.${two(now.getMinutes())}.${two(now.getSeconds())}`;
  return { name, folder: path.join(libraryFolder(), name) };
}

function requestStop() {
  if (!session_ || session_.stopping) return;
  session_.stopping = true;
  recorder?.webContents.send('stop-requested');
}

function showRecordingControls() {
  const area = screen.getPrimaryDisplay().workArea;
  const size = { width: 250, height: 56 };
  stopPill = makeFloating('stop', {
    ...size,
    x: Math.round(area.x + (area.width - size.width) / 2),
    y: area.y + area.height - size.height - 16,
    transparent: false,
    backgroundColor: '#07090B',
    skipTaskbar: true,
    focusable: false,
  });
  stopPill.once('ready-to-show', () => stopPill?.showInactive());
  tray = new Tray(nativeImage.createFromPath(path.join(ROOT, 'ui', 'tray.png')));
  tray.setToolTip('Parar gravação (Ctrl+Shift+S)');
  tray.on('click', requestStop);
  tray.setContextMenu(Menu.buildFromTemplate([{ label: 'Parar gravação', click: requestStop }]));
  globalShortcut.register(STOP_SHORTCUT, requestStop);
}

function hideRecordingControls() {
  stopPill?.destroy();
  stopPill = null;
  tray?.destroy();
  tray = null;
  globalShortcut.unregister(STOP_SHORTCUT);
}

async function startCapture(target) {
  if (session_) throw new Error('Já existe uma gravação em andamento.');
  const { name, folder } = recordingFolder();
  await fsp.mkdir(folder, { recursive: true });
  session_ = { name, folder, stopping: true };
  recorder?.hide();
  try {
    // The self test moves the mouse and clicks by itself.
    const extra = selftest ? ['--demo'] : [];
    session_.capture = await capture.start(targetArgs(target), path.join(folder, 'screen.mp4'), extra);
  } catch (error) {
    await fsp.rm(folder, { recursive: true, force: true });
    session_ = null;
    recorder?.show();
    throw error;
  }
  session_.stopping = false;
  session_.capture.onFail(requestStop);
  showRecordingControls();
  return { t0: session_.capture.t0, id: projectID(folder), name };
}

async function stopCapture() {
  if (!session_?.capture) throw new Error('Nenhuma gravação em andamento.');
  hideRecordingControls();
  const current = session_;
  try {
    return await current.capture.stop();
  } catch (error) {
    session_ = null;
    recorder?.show();
    throw error;
  }
}

// MARK: IPC

function handlers() {
  const handle = (name, fn) =>
    ipcMain.handle(name, async (event, ...args) => {
      if (!event.senderFrame?.url.startsWith(`${ORIGIN}/`)) throw new Error('origem desconhecida');
      return fn(event, ...args);
    });
  const owner = (event) => BrowserWindow.fromWebContents(event.sender);

  handle('targets', async () => {
    const { windows } = await capture.list();
    return {
      windows: windows.filter((w) => !/^EduStudio/.test(w.title)),
      displays: screen.getAllDisplays().map((d, i) => ({
        id: d.id,
        name: d.label || `Tela ${i + 1}`,
        primary: d.id === screen.getPrimaryDisplay().id,
      })),
    };
  });
  handle('select-area', () => selectArea());
  handle('countdown', (_e, seconds, displayId) => countdown(seconds, displayId));
  handle('capture-start', (_e, target) => startCapture(target));
  handle('capture-stop', () => stopCapture());
  handle('recording-file', async (_e, name, bytes) => {
    if (!['camera.mp4', 'mic.m4a', 'system.m4a'].includes(name)) throw new Error('arquivo inesperado');
    await fsp.writeFile(path.join(session_.folder, name), Buffer.from(bytes));
  });
  handle('recording-finish', async (_e, project) => {
    const { folder } = session_;
    await saveProject(folder, project);
    session_ = null;
    closeBubble();
    if (selftest && !uiTest) return;
    openEditor(folder);
    recorder?.destroy();
  });
  handle('recording-abort', () => {
    hideRecordingControls();
    session_ = null;
    recorder?.show();
  });
  handle('camera-bubble', (_e, deviceId) => showBubble(deviceId));
  handle('open-project', async (event) => {
    const opened = await chooseProject(owner(event));
    if (opened && recorder) {
      closeBubble();
      recorder.destroy();
    }
  });
  handle('show-recorder', () => showRecorder());
  handle('close-window', (event) => owner(event)?.close());
  handle('stop', () => requestStop());

  handle('project-load', (_e, id) => {
    const folder = projects.get(id);
    if (!folder) throw new Error('Gravação não encontrada.');
    return describeProject(folder);
  });
  handle('project-save', (_e, id, project) => saveProject(projects.get(id), project));
  handle('project-image', async (event, id) => {
    const folder = projects.get(id);
    const result = await dialog.showOpenDialog(owner(event), {
      properties: ['openFile'],
      filters: [{ name: 'Imagens', extensions: ['jpg', 'jpeg', 'png', 'webp'] }],
    });
    if (result.canceled) return null;
    // Keep a copy inside the project so it stays self-contained.
    const name = `background-${path.basename(result.filePaths[0])}`;
    const copy = path.join(folder, name);
    if (!fs.existsSync(copy)) await fsp.copyFile(result.filePaths[0], copy);
    return { imagePath: copy, url: `${ORIGIN}/project/${id}/${encodeURIComponent(name)}` };
  });

  handle('export-choose', async (event, name, format) => {
    const result = await dialog.showSaveDialog(owner(event), {
      defaultPath: path.join(app.getPath('videos'), `${name}.${format}`),
      filters: [{ name: format.toUpperCase(), extensions: [format] }],
    });
    if (result.canceled) return null;
    const id = `e${++counter}`;
    // Written next to the destination and renamed at the end, so a failed export leaves no half file.
    const part = `${result.filePath}.parcial`;
    exports_.set(id, { file: result.filePath, part, handle: await fsp.open(part, 'w') });
    return id;
  });
  handle('export-write', async (_e, id, bytes, position) => {
    await exports_.get(id).handle.write(bytes, 0, bytes.length, position);
  });
  handle('export-close', async (_e, id, ok) => {
    const item = exports_.get(id);
    if (!item) return;
    exports_.delete(id);
    await item.handle.close();
    if (ok) {
      await fsp.rm(item.file, { force: true });
      await fsp.rename(item.part, item.file);
      shell.showItemInFolder(item.file);
    } else {
      await fsp.rm(item.part, { force: true });
    }
  });

  handle('key-status', () => openai.hasKey());
  handle('key-save', (_e, key) => openai.saveKey(key));
  handle('key-delete', () => openai.deleteKey());
  handle('transcribe', (_e, audio, keywords) => openai.transcribe(audio, keywords));
  handle('open-key-page', () => shell.openExternal('https://platform.openai.com/api-keys'));
}

// MARK: start

if (!selftest && !app.requestSingleInstanceLock()) {
  app.quit();
} else {
  app.on('second-instance', () => (editors.size ? [...editors.values()][0].focus() : showRecorder()));
  app.on('window-all-closed', () => {
    if (!session_) app.quit();
  });
  app.on('will-quit', () => globalShortcut.unregisterAll());

  app.whenReady().then(() => {
    nativeTheme.themeSource = 'dark';
    Menu.setApplicationMenu(null);
    protocol.handle('app', serve);
    const ours = (url) => url?.startsWith(`${ORIGIN}/`);
    session.defaultSession.setPermissionRequestHandler((contents, permission, callback) =>
      callback(ours(contents.getURL()) && ['media', 'display-capture'].includes(permission)),
    );
    session.defaultSession.setPermissionCheckHandler((_contents, permission, origin) =>
      origin?.startsWith(ORIGIN) && ['media', 'display-capture'].includes(permission),
    );
    // Computer sound: Windows can capture what the speakers play ("loopback").
    session.defaultSession.setDisplayMediaRequestHandler((_request, callback) => {
      desktopCapturer
        .getSources({ types: ['screen'] })
        .then(([source]) => callback({ video: source, audio: 'loopback' }))
        .catch(() => callback({}));
    });
    handlers();
    if (selftest) require('./selftest').run({
      out: selftest,
      makeWindow,
      openEditor,
      showRecorder,
      showBubble,
      requestStop,
      startUiTest: () => (uiTest = true),
      folderOf: (id) => projects.get(id),
    });
    else showRecorder();
  });
}
