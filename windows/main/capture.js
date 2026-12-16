// Talks to the native screen recorder (native/Capture.cs). One JSON object per line.
// EDU_FAKE_SCREEN=<video file> replaces it with a canned recording, to try the app
// on a computer without the helper.

const { app } = require('electron');
const { execFile, spawn } = require('node:child_process');
const fs = require('node:fs');
const path = require('node:path');
const readline = require('node:readline');

function helperPath() {
  const base = app.isPackaged ? path.join(process.resourcesPath, 'capture') : path.join(__dirname, '..', 'native', 'out');
  return path.join(base, 'edustudio-capture.exe');
}

function list() {
  if (process.env.EDU_FAKE_SCREEN) {
    return Promise.resolve({ windows: [{ id: '1', title: 'Janela de teste' }] });
  }
  return new Promise((resolve, reject) => {
    execFile(helperPath(), ['list'], { encoding: 'utf8', maxBuffer: 4 * 1024 * 1024 }, (error, stdout) => {
      if (error) return reject(new Error('Não consegui listar as janelas.'));
      try {
        resolve(JSON.parse(stdout));
      } catch {
        reject(new Error('Não consegui listar as janelas.'));
      }
    });
  });
}

/**
 * @param args  target arguments, e.g. ['--at', '100,100'] or ['--window', '1234']
 * @returns {Promise<{ t0: number, stop: () => Promise<object>, onFail: (fn) => void }>}
 */
function start(args, out, extra = []) {
  if (process.env.EDU_FAKE_SCREEN) return fakeStart(out);
  return new Promise((resolve, reject) => {
    const child = spawn(helperPath(), ['record', '--out', out, ...args, ...extra], { windowsHide: true });
    const result = { mouse: [], clicks: [] };
    let started = false;
    let failure = null;
    let onFail = null;
    let done;
    const finished = new Promise((r) => (done = r));
    const fail = (message) => {
      failure = failure || new Error(message);
    };

    readline.createInterface({ input: child.stdout }).on('line', (line) => {
      let event;
      try {
        event = JSON.parse(line);
      } catch {
        return;
      }
      if (event.type === 'mouse') result.mouse.push({ t: event.t, x: event.x, y: event.y });
      else if (event.type === 'down') result.clicks.push({ down: event.t, up: event.t, x: event.x, y: event.y });
      else if (event.type === 'up') {
        const last = result.clicks[result.clicks.length - 1];
        if (last) last.up = event.t;
      } else if (event.type === 'started') {
        started = true;
        resolve({
          t0: event.t0,
          onFail: (fn) => (onFail = fn),
          stop: async () => {
            if (child.exitCode === null) child.stdin.write('stop\n');
            await finished;
            if (failure) throw failure;
            return result;
          },
        });
      } else if (event.type === 'stopped') {
        Object.assign(result, {
          duration: event.duration,
          width: event.width,
          height: event.height,
          pointWidth: event.pointWidth,
        });
      } else if (event.type === 'error') {
        fail(event.message);
      }
    });
    let stderr = '';
    child.stderr.on('data', (data) => (stderr = (stderr + data).slice(-2000)));
    child.on('error', (error) => {
      fail(error.message);
      done();
      if (!started) reject(failure);
    });
    child.on('close', () => {
      if (result.duration === undefined) fail(stderr.trim() || 'O gravador parou inesperadamente.');
      done();
      if (!started) reject(failure || new Error('O gravador não iniciou.'));
      else if (failure && onFail) onFail(failure);
    });
  });
}

/** A made-up recording: the mouse draws a slow curve and clicks twice. */
function fakeStart(out) {
  const t0 = Date.now();
  fs.copyFileSync(process.env.EDU_FAKE_SCREEN, out);
  return Promise.resolve({
    t0,
    onFail: () => {},
    stop: async () => {
      const duration = (Date.now() - t0) / 1000;
      const mouse = [];
      for (let t = 0; t < duration; t += 1 / 60) {
        mouse.push({ t, x: 0.5 + 0.35 * Math.sin(t), y: 0.5 + 0.3 * Math.cos(t * 0.7) });
      }
      const clicks = [0.25, 0.6].map((share) => {
        const down = duration * share;
        const at = mouse[Math.floor(down * 60)] || { x: 0.5, y: 0.5 };
        return { down, up: down + 0.1, x: at.x, y: at.y };
      });
      return { mouse, clicks, duration, pointWidth: 1280 };
    },
  });
}

module.exports = { list, start };
