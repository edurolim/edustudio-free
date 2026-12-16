// `EduStudio --selftest=<folder>`: records a few seconds, edits and exports without
// anybody touching the computer, and saves pictures of each screen. Used by the Windows
// build on GitHub to check the app on a real Windows.

const { BrowserWindow, app, ipcMain } = require('electron');
const fs = require('node:fs/promises');
const path = require('node:path');

const wait = (ms) => new Promise((r) => setTimeout(r, ms));

async function picture(window, file) {
  const image = await window.webContents.capturePage();
  await fs.writeFile(file, image.toPNG());
}

const windowOf = (page) => BrowserWindow.getAllWindows().find((w) => w.webContents.getURL().includes(`/${page}.html`));

async function run({ out, makeWindow, openEditor, showRecorder, showBubble, requestStop, startUiTest, folderOf }) {
  const report = { platform: process.platform, ok: false, log: [] };
  const finish = async (code) => {
    await fs.writeFile(path.join(out, 'report.json'), JSON.stringify(report, null, 2));
    app.exit(code);
  };
  await fs.mkdir(out, { recursive: true });
  setTimeout(() => {
    report.error = 'tempo esgotado';
    finish(2);
  }, 240_000).unref?.();

  try {
    const done = new Promise((resolve) => ipcMain.once('selftest-done', (_e, result) => resolve(result)));
    ipcMain.handle('selftest-write', async (_e, name, bytes, position) => {
      const file = await fs.open(path.join(out, path.basename(name)), position === 0 ? 'w' : 'r+');
      await file.write(bytes, 0, bytes.length, position);
      await file.close();
    });
    ipcMain.handle('selftest-folder', (_e, id) => folderOf(id));

    showBubble('test');
    const page = makeWindow('selftest', { width: 1280, height: 720 });
    page.webContents.on('console-message', (event) => report.log.push(String(event.message)));
    const result = await done;
    Object.assign(report, result);
    showBubble(null);
    // Needs a click, so it is called from here. Computers without sound report an error.
    report.systemAudio = process.platform === 'win32'
      ? await page.webContents.executeJavaScript('probeSystemAudio()', true)
      : 'só no Windows';

    if (result.folder) {
      openEditor(result.folder);
      await wait(4000);
      const editor = BrowserWindow.getAllWindows().find((w) => w.webContents.getURL().includes('/editor.html'));
      editor.webContents.on('console-message', (event) => report.log.push(String(event.message)));
      await picture(editor, path.join(out, 'editor.png'));
      for (const tab of ['Zoom', 'Câmera']) {
        await editor.webContents.executeJavaScript(
          `[...document.querySelectorAll('.rail button')].find(b => b.textContent === ${JSON.stringify(tab)}).click()`,
        );
        await wait(300);
      }
      await editor.webContents.executeJavaScript(`
        [...document.querySelectorAll('.format button')].find(b => b.textContent === '9:16 Reels').click();
        editor.seek(2);
      `);
      await wait(1500);
      await picture(editor, path.join(out, 'editor-reels.png'));
      // Cut, delete and undo, through the same keys a person uses.
      report.editing = await editor.webContents.executeJavaScript(`(async () => {
        const press = (key, extra = {}) => window.dispatchEvent(new KeyboardEvent('keydown', { key, bubbles: true, ...extra }));
        editor.seek(1.5); press('c');
        const clips = editor.project.clips.length;
        press('Delete');
        const afterDelete = editor.project.clips.length;
        press('z', { ctrlKey: true });
        const afterUndo = editor.project.clips.length;
        editor.togglePlay(); await new Promise(r => setTimeout(r, 1200));
        const playedTo = editor.current;
        editor.preview.pause();
        return { clips, afterDelete, afterUndo, playedTo };
      })()`);
      showRecorder();
      await wait(2500);
      const bar = BrowserWindow.getAllWindows().find((w) => w.webContents.getURL().includes('/recorder.html'));
      await picture(bar, path.join(out, 'recorder.png'));

      // The same path a person takes: the Gravar button, then Parar.
      startUiTest();
      windowOf('editor')?.destroy();
      await bar.webContents.executeJavaScript("document.querySelector('.bar .primary').click()", true);
      await wait(9000);
      report.ui = { controls: !!windowOf('stop') };
      requestStop();
      await wait(6000);
      report.ui.editorOpened = !!windowOf('editor');
      report.ui.barClosed = !windowOf('recorder');
      if (report.ui.editorOpened) await picture(windowOf('editor'), path.join(out, 'after-button.png'));
    }
    report.ok = !!result.ok && !!report.ui?.controls && report.ui.editorOpened && report.ui.barClosed &&
      report.editing?.clips === 2 && report.editing.afterDelete === 1 &&
      report.editing.afterUndo === 2 && report.editing.playedTo > 0.5;
    await finish(report.ok ? 0 : 1);
  } catch (error) {
    report.error = String(error?.stack || error);
    await finish(1);
  }
}

module.exports = { run };
