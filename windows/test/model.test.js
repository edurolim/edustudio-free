const test = require('node:test');
const assert = require('node:assert');

const load = () => Promise.all([import('../ui/lib/model.js'), import('../ui/lib/motion.js'), import('../ui/lib/captions.js')]);

test('clicks close together share one zoom; the click that stops is ignored', async () => {
  const [{ autoZooms }] = await load();
  const click = (down) => ({ down, up: down + 0.1, x: 0.2, y: 0.8 });
  const zooms = autoZooms([click(2), click(3), click(12), click(19.8)], 20);
  assert.strictEqual(zooms.length, 2);
  assert.ok(Math.abs(zooms[0].start - 1.7) < 1e-9 && Math.abs(zooms[0].end - 5.6) < 1e-9);
});

test('cuts map source and output time both ways', async () => {
  const [model] = await load();
  const project = { duration: 10, clips: [{ start: 0, end: 2 }, { start: 5, end: 10 }] };
  assert.strictEqual(model.outputDuration(project), 7);
  assert.strictEqual(model.sourceTime(project, 3), 6);
  assert.strictEqual(model.outputTime(project, 6), 3);
  assert.strictEqual(model.outputTime(project, 4), 2);
});

test('output sizes are even and follow the chosen shape', async () => {
  const [{ outputSize }] = await load();
  const source = { width: 2560, height: 1600 };
  assert.deepStrictEqual(outputSize({ aspect: '9:16' }, source, 1080), { width: 1080, height: 1920 });
  assert.deepStrictEqual(outputSize({ aspect: 'Auto' }, source, 1080), { width: 1728, height: 1080 });
});

test('the camera zooms in on a click and never leaves the picture', async () => {
  const [model, { MotionTrack }] = await load();
  const project = model.newProject({ duration: 8, clicks: [{ down: 2, up: 2.1, x: 0.95, y: 0.05 }], mouse: [{ t: 0, x: 0.95, y: 0.05 }] });
  const track = new MotionTrack(project);
  assert.strictEqual(track.state(0).zoom, 1);
  const state = track.state(4);
  assert.ok(state.zoom > 1.55, `zoom ${state.zoom}`);
  const half = 0.5 / state.zoom;
  assert.ok(state.centerX <= 1 - half + 1e-9 && state.centerY >= half - 1e-9);
});

test('long phrases break into short caption lines that keep the whole time', async () => {
  const [, , { lines }] = await load();
  const result = lines('Hoje eu vou mostrar como gravar a tela e editar o vídeo sem complicação nenhuma.', 1, 5);
  assert.ok(result.length > 1 && result.every((c) => c.text.length <= 34));
  assert.strictEqual(result[0].start, 1);
  assert.ok(Math.abs(result.at(-1).end - 5) < 1e-9);
});
