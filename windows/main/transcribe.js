// OpenAI transcription. The key is encrypted by the system (DPAPI on Windows) and never
// reaches the window or the project files.

const { app, safeStorage } = require('electron');
const fs = require('node:fs');
const path = require('node:path');

const ENDPOINT = 'https://api.openai.com/v1/audio/transcriptions';
const MODEL = 'gpt-transcribe';

const keyFile = () => path.join(app.getPath('userData'), 'openai.key');

const hasKey = () => fs.existsSync(keyFile());

function saveKey(key) {
  if (!safeStorage.isEncryptionAvailable()) throw new Error('Não foi possível proteger a chave neste computador.');
  fs.writeFileSync(keyFile(), safeStorage.encryptString(key.trim()));
}

function deleteKey() {
  fs.rmSync(keyFile(), { force: true });
}

function loadKey() {
  try {
    return safeStorage.decryptString(fs.readFileSync(keyFile()));
  } catch {
    throw new Error('Salve sua chave da OpenAI primeiro.');
  }
}

async function transcribe(audio, keywords, endpoint = ENDPOINT) {
  const key = loadKey();
  const words = String(keywords || '')
    .split(/[,;\n\r]/)
    .map((w) => w.replace(/[<>]/g, '').trim())
    .filter(Boolean);
  for (let attempt = 0; ; attempt++) {
    const form = new FormData();
    form.append('model', MODEL);
    form.append('languages[]', 'pt');
    for (const word of words) form.append('keywords[]', word);
    form.append('file', new Blob([audio], { type: 'audio/wav' }), 'fala.wav');
    const response = await fetch(endpoint, { method: 'POST', headers: { Authorization: `Bearer ${key}` }, body: form });
    const answer = await response.json().catch(() => null);
    if (response.ok) return String(answer?.text ?? '').trim();
    const noCredit = answer?.error?.code === 'insufficient_quota';
    // Busy or too many requests: wait and try again.
    if (((response.status === 429 && !noCredit) || response.status >= 500) && attempt < 3) {
      await new Promise((r) => setTimeout(r, (attempt + 1) ** 2 * 2000));
      continue;
    }
    if (response.status === 401) throw new Error('A OpenAI recusou a chave. Confira em “Trocar”.');
    if (noCredit) throw new Error('Sua conta da OpenAI está sem créditos.');
    throw new Error(`OpenAI respondeu ${response.status}: ${answer?.error?.message ?? 'sem detalhes'}`);
  }
}

module.exports = { hasKey, saveKey, deleteKey, transcribe };
