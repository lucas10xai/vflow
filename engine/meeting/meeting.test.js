import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, mkdir, readdir, readFile, rm, stat, symlink, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { setTimeout } from 'node:timers/promises';
import { createMeetingStore } from './index.js';
import { createDiarization } from './diarization.js';
import { summarizeMeeting } from './summary.js';
import { encodeWav } from '../stt/audio.js';

const RATE = 16000;
const wave = encodeWav(new Float32Array(RATE).fill(0.1), RATE);
const text = 'Một câu thử.';

async function fixture(t) {
  const home = await mkdtemp(join(tmpdir(), 'vflow-meeting-'));
  t.after(() => rm(home, { recursive: true, force: true }));
  async function recording(id, name = 'mic.wav') {
    const dir = join(home, 'meetings', id);
    await mkdir(dir, { recursive: true, mode: 0o700 });
    if (name) await writeFile(join(dir, name), wave, { mode: 0o600 });
    return dir;
  }
  const store = (opts = {}) => createMeetingStore({ home, ensure: async () => {}, recognize: async () => text, ...opts });
  return { home, recording, store };
}

async function done(store, id) {
  for (let i = 0; i < 150; i++) {
    const record = await store.get(id);
    if (record.status !== 'processing') return record;
    await setTimeout(5);
  }
  assert.fail('Cuộc họp vẫn đang processing.');
}

test('model thay đổi byte không được cài và không để lại tệp tải dở', async (t) => {
  const { home } = await fixture(t);
  const diarization = createDiarization({ home, fetchImpl: async () => new Response('Không phải release đã ghim') });
  assert.equal((await diarization.status()).installed, false);
  await assert.rejects(() => diarization.pull(), { code: 'model_unavailable', message: /SHA-256/ });
  assert.deepEqual(await readdir(join(home, 'models')), []);
  assert.equal(await diarization.open(), null);
});

test('khôi phục processing cũ, không theo symlink, giữ WAV để người dùng thử lại', async (t) => {
  const { home, recording, store } = await fixture(t);
  const dir = await recording('interrupted');
  const file = join(dir, 'meeting.json');
  const old = { status: 'processing', progress: 0.4, segments: [], speakers: [], title: 'Bản thử', summary: null };
  await writeFile(file, JSON.stringify(old), { mode: 0o644 });
  await recording('unsubmitted');
  await symlink(dir, join(home, 'meetings', 'alias'));
  const repo = store();
  await repo.ready;
  const restored = await repo.get('interrupted');
  assert.equal(restored.status, 'failed');
  assert.equal(restored.error.code, 'interrupted');
  assert.equal(restored.progress, 0.4);
  assert.equal((await stat(file)).mode & 0o777, 0o600);
  assert.equal((await stat(dir)).mode & 0o777, 0o700);
  assert.equal(JSON.parse(await readFile(file, 'utf8')).status, 'failed');
  await assert.rejects(() => repo.get('alias'), { code: 'not_found' });
  await assert.rejects(() => repo.remove('../interrupted'), { code: 'not_found' });
  assert.equal((await repo.get('unsubmitted')).status, 'recorded');
  assert.equal((await repo.process('interrupted', {})).status, 'processing');
  assert.equal((await done(repo, 'interrupted')).status, 'done');
});

test('họp chạy tuần tự; model thiếu vẫn chép hệ thống; xoá WAV không xoá chữ', async (t) => {
  const { recording, store } = await fixture(t);
  await recording('first', 'system.wav');
  await recording('second');
  const order = [];
  const entered = Promise.withResolvers();
  const resume = Promise.withResolvers();
  const repo = store({ recognize: async ({ id }) => {
    order.push(id);
    if (id === 'first') { entered.resolve(); await resume.promise; }
    return text;
  } });
  await repo.process('first', { id: 'first' });
  await entered.promise;
  try {
    await repo.process('second', { id: 'second' });
    await assert.rejects(() => repo.process('first', {}), { code: 'busy' });
    await assert.rejects(() => repo.removeAudio('first'), { code: 'busy' });
    assert.deepEqual(order, ['first']);
  } finally { resume.resolve(); }
  const a = await done(repo, 'first');
  const b = await done(repo, 'second');
  assert.deepEqual(order, ['first', 'second']);
  assert.equal(a.diarization, 'missing_model');
  assert.equal(a.progress, 1);
  assert.deepEqual(a.speakers, [{ id: 'other', name: 'Người khác' }]);
  assert.deepEqual(b.segments, [{ start_ms: 0, end_ms: 1000, speaker: 'mic', text }]);
  assert.deepEqual(await repo.removeAudio('first'), { ok: true, deleted: 1 });
  const record = await repo.update('first', { title: 'Tên mới', speakers: [{ id: 'other', name: 'Bình' }] });
  assert.equal(record.status, 'done');
  assert.equal(record.has_audio, false);
  assert.equal(record.speakers[0].name, 'Bình');
  assert.deepEqual(record.segments, a.segments);
  await assert.rejects(() => repo.process('first', {}), { code: 'audio_missing' });
});

test('đổi người giữa một mạch tiếng, không mất đoạn hệ thống chưa gán nhãn', async (t) => {
  const { recording, store } = await fixture(t);
  const dir = await recording('two-voices');
  await writeFile(join(dir, 'system.wav'), encodeWav(new Float32Array(4 * RATE).fill(0.3), RATE));
  const diarization = { open: async () => ({ process: async () => [{ start: 0.2, end: 1.5, speaker: 0 }, { start: 1.5, end: 3, speaker: 1 }], close: async () => {} }) };
  const repo = store({ diarization });
  await repo.process('two-voices', {});
  const record = await done(repo, 'two-voices');
  assert.equal(record.diarization, 'ok');
  assert.deepEqual(record.segments.filter((s) => s.speaker !== 'mic'), [
    { start_ms: 0, end_ms: 1500, speaker: 'system-1', text },
    { start_ms: 1500, end_ms: 4000, speaker: 'system-2', text },
  ]);
});

test('tóm tắt chia và gộp đủ dữ liệu, lỗi schema giữ bản cũ', async (t) => {
  const result = { overview: 'Bàn việc thử', decisions: ['Duyệt'], actions: [] };
  const parts = [];
  const segments = [0, 1, 2].map((i) => ({ start_ms: i * 4000, speaker: 'mic', text: String(i).repeat(3990) }));
  assert.deepEqual(await summarizeMeeting({ segments, speakers: [] }, async ({ messages }) => {
    parts.push(messages[1].content);
    return { text: JSON.stringify(result), error: null };
  }), result);
  const fenced = async () => ({ text: '```json\n' + JSON.stringify(result, null, 2) + '\n```', error: null });
  assert.deepEqual(await summarizeMeeting({ segments: segments.slice(0, 1), speakers: [] }, fenced), result, 'model hay bọc JSON trong khối mã');
  assert.ok(parts.some((s) => s.includes('2'.repeat(100))), 'không được bỏ phần cuối');
  assert.ok(parts.every((s) => s.length <= 4000));
  const { recording, store } = await fixture(t);
  await recording('summary');
  let response = result;
  const repo = store({ callLlm: () => async () => ({ text: JSON.stringify(response), error: null }) });
  await repo.process('summary', {});
  await done(repo, 'summary');
  assert.deepEqual((await repo.summary('summary')).summary, result);
  response = { ...result, actions: [{ task: 'sai schema' }] };
  await assert.rejects(() => repo.summary('summary'), { code: 'rewrite_unavailable' });
  assert.deepEqual((await repo.get('summary')).summary, result);
});