import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, mkdir, rm, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { setTimeout } from 'node:timers/promises';
import { createServer, listen } from './index.js';
import { encodeWav } from '../stt/audio.js';

const RATE = 16000;
const wav = (seconds = 1) => encodeWav(new Float32Array(RATE * seconds).fill(0.15), RATE);

async function setup(t, options = () => ({})) {
  const home = await mkdtemp(join(tmpdir(), 'vflow-server-extra-'));
  const seen = { post: [], requests: [], stats: [], writes: [] };
  t.after(() => rm(home, { recursive: true, force: true }));
  const audioFile = join(home, 'saved.wav');
  await writeFile(audioFile, wav());
  const stt = {
    defaultModel: 'test', isKnown: (id) => id === 'test', ensure: async () => {},
    warm: async () => ({ load_ms: 23 }),
    transcribe: async () => ({ text: 'Văn bản thử.', stt_ms: 5 }),
  };
  const options2 = options(stt, home);
  const server = createServer({
    home, stt, token: 'fake-token',
    settings: { get: () => ({ audio_history: true }) },
    post: { async process(input) { seen.post.push(input); return { ...input, text: input.textRaw, hook: { error: null } }; } },
    stats: { record(item) { seen.stats.push(item); } },
    audio: { pathFor: (id) => id === 'saved' ? audioFile : null, write(item) { seen.writes.push(item.id); return true; } },
    log: (item) => seen.requests.push(item), ...options2,
  });
  const port = await listen(server, 0);
  t.after(() => new Promise((resolve) => server.close(resolve)));
  const request = async (path, { method = 'GET', body, auth = true } = {}) => {
    const binary = ArrayBuffer.isView(body);
    const response = await fetch(`http://127.0.0.1:${port}${path}`, {
      method,
      body: binary || body === undefined ? body : JSON.stringify(body),
      headers: { ...(auth ? { authorization: 'Bearer fake-token' } : {}), ...(body ? { 'content-type': binary ? 'audio/wav' : 'application/json' } : {}) },
    });
    return { status: response.status, json: await response.json() };
  };
  return { home, seen, request };
}

test('site, custom mode và hook được chuyển tiếp; nhận dạng lại không ghi thêm âm thanh hay thống kê', async (t) => {
  const { seen, request } = await setup(t);
  const dictation = await request('/v1/transcribe?mode=custom:za&site=example.test', { method: 'POST', body: wav() });
  assert.equal(dictation.status, 200);
  assert.equal(dictation.json.mode, 'custom:za');
  assert.deepEqual(seen.post[0], { mode: 'custom:za', site: 'example.test', textRaw: 'Văn bản thử.' });
  assert.equal(dictation.json.audio_id, dictation.json.id);
  const replay = await request('/v1/audio/saved/transcribe?mode=custom:za', { method: 'POST' });
  assert.equal(replay.status, 200);
  assert.deepEqual(replay.json.post.hook, { error: null });
  assert.equal(replay.json.text, dictation.json.text);
  assert.equal(replay.json.audio_id, undefined);
  assert.equal(seen.writes.length, 1);
  assert.equal(seen.stats.length, 1);
  assert.equal((await request('/v1/audio/%2e%2e%2fsaved/transcribe', { method: 'POST' })).status, 404);
  assert.ok(seen.requests.every((entry) => !JSON.stringify(entry).includes('example.test')));
});

test('phụ đề chép theo khoảng lặng ở mốc offset; chặn người chưa xác thực và offset lẻ', async (t) => {
  const { request } = await setup(t);
  assert.equal((await request('/v1/segments', { method: 'POST', body: wav(), auth: false })).status, 401);
  assert.equal((await request('/v1/segments?offset_ms=1.5', { method: 'POST', body: wav() })).status, 400);
  const samples = new Float32Array(3 * RATE);
  samples.fill(0.2, 0, RATE);
  samples.fill(0.2, 2 * RATE);
  const reply = await request('/v1/segments?offset_ms=750', { method: 'POST', body: encodeWav(samples, RATE) });
  assert.deepEqual(reply.json, { audio_ms: 3000, segments: [
    { start_ms: 750, end_ms: 1750, text: 'Văn bản thử.' },
    { start_ms: 2750, end_ms: 3750, text: 'Văn bản thử.' },
  ] });
});

test('LLM local: tải đồng thời bị chặn; trạng thái có byte thực; đường dẫn xoá sai không tới store', async (t) => {
  const started = Promise.withResolvers();
  const resume = Promise.withResolvers();
  let pulling = null;
  let installed = null;
  const status = async () => ({ pulling_model: pulling, installed });
  const localLlm = {
    status,
    async pull(id, { onProgress }) {
      pulling = id;
      onProgress(128, 256);
      started.resolve();
      await resume.promise;
      pulling = null;
      installed = id;
      return status();
    },
    async remove(id) {
      assert.equal(id, installed);
      installed = null;
      return status();
    },
  };
  const { request } = await setup(t, () => ({ localLlm }));
  const pull = request('/v1/llm/local/pull', { method: 'POST', body: { id: 'fixture' } });
  await started.promise;
  try {
    assert.deepEqual((await request('/v1/llm/local')).json.pull_progress, { done: 128, total: 256 });
    assert.equal((await request('/v1/llm/local/pull', { method: 'POST', body: { id: 'other' } })).status, 409);
  } finally { resume.resolve(); }
  assert.equal((await pull).json.installed, 'fixture');
  assert.equal((await request('/v1/llm/local/some%2fpath', { method: 'DELETE' })).status, 400);
  assert.equal((await request('/v1/llm/local/fixture', { method: 'DELETE' })).json.installed, null);
});

test('yêu cầu tương tác đi trước đoạn họp kế tiếp; xử lý hai lần trả 409', async (t) => {
  const order = [];
  const first = Promise.withResolvers();
  const release = Promise.withResolvers();
  const foreground = Promise.withResolvers();
  const { home, request } = await setup(t, (stt) => {
    stt.isKnown = (id) => { if (id === 'foreground') foreground.resolve(); return true; };
    stt.warm = async () => { order.push('warm'); return { load_ms: 13 }; };
    stt.transcribe = async () => {
      order.push('meeting');
      if (order.length === 1) { first.resolve(); await release.promise; }
      return { text: 'Khảo sát.', stt_ms: 5 };
    };
  });
  const dir = join(home, 'meetings', 'demo');
  await mkdir(dir, { recursive: true });
  await writeFile(join(dir, 'mic.wav'), wav(13));
  assert.equal((await request('/v1/meetings')).json.meetings[0].status, 'recorded');
  const processing = await request('/v1/meetings/demo/process', { method: 'POST' });
  assert.equal(processing.status, 202);
  await first.promise;
  let asked;
  try {
    assert.equal((await request('/v1/meetings/demo/process', { method: 'POST' })).status, 409);
    asked = request('/v1/models/warm?model=foreground', { method: 'POST' });
    await foreground.promise;
  } finally { release.resolve(); }
  assert.deepEqual((await asked).json, { ok: true, load_ms: 13 });
  for (let i = 0; i < 100; i++) {
    const r = await request('/v1/meetings/demo');
    if (r.json.status === 'done') break;
    await setTimeout(5);
  }
  assert.deepEqual(order, ['meeting', 'warm', 'meeting']);
});
