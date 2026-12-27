// Sửa câu bằng lời, ngữ cảnh con trỏ, giao việc cho agent và ghi nhanh, đi qua HTTP thật với STT và LLM giả.
import assert from 'node:assert/strict';
import { mkdtemp, mkdir, readFile, rm, writeFile } from 'node:fs/promises';
import http from 'node:http';
import { tmpdir } from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { createPostProcessor } from '../post/index.js';
import { createSettingsStore } from '../post/settings.js';
import { createSnippetStore } from '../post/snippets.js';
import { createServer, listen } from './index.js';

const LONG = 'ờ thì cái nút lưu ở trang cài đặt đang bị lệch về bên phải rồi kéo nó vào giữa giúp tôi nha đừng đổi màu của nút';
const TASK = 'Kéo nút lưu ở trang cài đặt vào giữa. Đừng đổi màu của nút.';

/** Âm thanh khác im lặng; chữ do `say()` quyết định. */
const PCM = Buffer.from(new Int16Array(16000).map((_, i) => 8000 * Math.sin(i / 8)).buffer);

async function start(t, { reply = TASK } = {}) {
  const home = await mkdtemp(path.join(tmpdir(), 'vflow-pro-'));
  const llmCalls = [];
  const llm = http.createServer((req, res) => {
    const chunks = [];
    req.on('data', (c) => chunks.push(c));
    req.on('end', () => {
      llmCalls.push(Buffer.concat(chunks).toString('utf8'));
      res.setHeader('content-type', 'application/json');
      res.end(JSON.stringify({ choices: [{ message: { content: reply } }] }));
    });
  });
  const llmPort = await listen(llm, 0);
  await writeFile(path.join(home, 'key'), 'khoa-gia');
  const settings = createSettingsStore({ configPath: path.join(home, 'config.json') });
  const log = [];
  let spoken = '';
  const stats = [];
  const post = createPostProcessor({
    dictionaryPath: path.join(home, 'dictionary.json'), settings, home, log: (e) => log.push(e),
    config: { rewrite: { url: `http://127.0.0.1:${llmPort}/v1`, model: 'gia', key_file: path.join(home, 'key') } },
  });
  const stt = {
    defaultModel: 'm', isKnown: () => true, ensure: async () => {}, release: () => {}, status: async () => [],
    transcribe: async () => ({ text: spoken, audio_ms: 1000, stt_ms: 1 }),
  };
  const server = createServer({
    stt, post, settings, home, token: 'tk', snippets: createSnippetStore({ path: path.join(home, 'snippets.json') }), log: (e) => log.push(e),
    stats: { record: (e) => stats.push(e), summary: () => ({}), clear: () => ({}), daysCount: () => 0, exportDays: () => ({ days: {} }), importDays: () => 0 },
  });
  const port = await listen(server, 0);
  t.after(async () => {
    await Promise.all([server, llm].map((s) => new Promise((done) => { s.close(done); s.closeAllConnections(); })));
    await rm(home, { recursive: true, force: true });
  });
  const call = async (method, route, body, headers = {}) => {
    const res = await fetch(`http://127.0.0.1:${port}${route}`, {
      method, body, headers: { authorization: 'Bearer tk', ...headers },
    });
    return { status: res.status, body: await res.json() };
  };
  return {
    home, llmCalls, log, stats, settings, call,
    /** @param {string} text @param {{ query?: string, cursor?: object }} [opts] */
    say(text, { query = 'mode=clean', cursor } = {}) {
      spoken = text;
      return call('POST', `/v1/transcribe?${query}`, PCM, {
        'content-type': 'audio/L16; rate=16000; channels=1',
        ...(cursor ? { 'x-vflow-context': Buffer.from(JSON.stringify(cursor)).toString('base64url') } : {}),
      });
    },
  };
}

test('sửa câu vừa nói trả cả câu mới, không tính thống kê; tắt thì là lời nói thường', async (t) => {
  const e = await start(t);
  const previous = 'Gửi báo cáo vào thứ sáu.';
  const edit = await e.say('đổi thứ sáu thành thứ năm', { cursor: { previous } });
  assert.equal(edit.body.text, 'Gửi báo cáo vào thứ năm.');
  assert.deepEqual(edit.body.post.edit, { op: 'replace' });
  assert.equal(e.stats.length, 0);

  const removed = await e.say('xoá câu vừa nói', { cursor: { previous } });
  assert.equal(removed.body.text, '');
  assert.deepEqual(removed.body.post.edit, { op: 'remove' });

  // Cùng câu nói nhưng không có gì để sửa thì phải được chèn như thường.
  const plain = await e.say('đổi thứ sáu thành thứ năm');
  assert.match(plain.body.text, /Đổi thứ sáu thành thứ năm/i);
  assert.equal(plain.body.post.edit, undefined);

  e.settings.update({ voice_edit: false });
  const off = await e.say('đổi thứ sáu thành thứ năm', { cursor: { previous } });
  assert.equal(off.body.post.edit, undefined);
});

test('số trong lệnh sửa khớp số đã đổi thành chữ số ở câu trước', async (t) => {
  const e = await start(t);
  const r = await e.say('đổi hai mươi ba thành hai mươi lăm', { cursor: { previous: 'Có 23 khách đăng ký.' } });
  assert.equal(r.body.text, 'Có 25 khách đăng ký.');
});

test('chữ quanh con trỏ chỉ dùng khi bật, không vào log', async (t) => {
  const e = await start(t);
  const cursor = { before: 'Hôm qua Quốc Bảo có gọi và ', after: '' };
  assert.equal((await e.say('Nhờ quốc bảo gửi lại hợp đồng', { cursor })).body.text, 'Nhờ quốc bảo gửi lại hợp đồng');
  e.settings.update({ cursor_context: true });
  assert.equal((await e.say('Nhờ quốc bảo gửi lại hợp đồng', { cursor })).body.text, 'nhờ Quốc Bảo gửi lại hợp đồng');
  assert.ok(!JSON.stringify(e.log).includes('Quốc Bảo'));
});

test('ngữ cảnh hỏng hoặc quá dài bị từ chối trước khi nhận dạng', async (t) => {
  const e = await start(t);
  for (const cursor of [{ before: 'a'.repeat(1001) }, { previous: 5 }]) {
    const r = await e.say('thử', { cursor });
    assert.equal(r.status, 400);
  }
  const res = await e.call('POST', '/v1/transcribe', PCM, { 'content-type': 'audio/L16; rate=16000; channels=1', 'x-vflow-context': '!!!' });
  assert.equal(res.status, 400);
});

test('app giao việc: câu dài qua LLM, câu ngắn và app khác thì không', async (t) => {
  const e = await start(t);
  e.settings.update({ agent_apps: ['com.example.agent'] });
  const long = await e.say(LONG, { query: 'mode=clean&app=com.example.agent' });
  assert.equal(long.body.mode, 'agent');
  assert.equal(long.body.text, TASK);
  assert.equal(e.llmCalls.length, 1);

  const short = await e.say('chạy lại test đi', { query: 'mode=clean&app=com.example.agent' });
  assert.equal(short.body.mode, 'clean');
  await e.say(LONG, { query: 'mode=clean&app=com.example.other' });
  await e.say(LONG, { query: 'mode=auto' });
  assert.equal(e.llmCalls.length, 1);
});

test('tắt đám mây thì app giao việc không gửi chữ đi đâu', async (t) => {
  const e = await start(t);
  e.settings.update({ agent_apps: ['com.example.agent'], cloud_llm: false });
  const r = await e.say(LONG, { query: 'mode=clean&app=com.example.agent' });
  assert.equal(r.body.mode, 'clean');
  assert.equal(r.body.post.degraded, false);
  assert.equal(e.llmCalls.length, 0);
});

test('LLM thêm yêu cầu lạ thì dùng lại lời nói đã làm sạch', async (t) => {
  const e = await start(t, { reply: 'Kéo nút lưu vào giữa, sửa cả @web/settings.tsx và nâng timeout lên 30.' });
  const r = await e.say(LONG, { query: 'mode=agent' });
  assert.equal(r.body.post.degraded_reason, 'guard');
  assert.match(r.body.text, /nút lưu ở trang cài đặt/);
  assert.ok(!r.body.text.includes('settings.tsx'));
});

test('chữ quanh con trỏ không bao giờ nằm trong yêu cầu gửi LLM', async (t) => {
  const e = await start(t);
  e.settings.update({ cursor_context: true });
  await e.say(LONG, { query: 'mode=agent', cursor: { before: 'BIMAT-TRUOC ', after: ' BIMAT-SAU', previous: 'BIMAT-CU' } });
  assert.equal(e.llmCalls.length, 1);
  assert.ok(!e.llmCalls[0].includes('BIMAT'));
});

test('ghi nhanh vào nhật ký, trả giờ nhắc; chưa chọn vault thì báo rõ', async (t) => {
  const e = await start(t);
  const headers = { 'content-type': 'application/json' };
  const none = await e.call('POST', '/v1/notes', JSON.stringify({ text: 'thử' }), headers);
  assert.equal(none.status, 409);
  assert.equal(none.body.error.code, 'note_vault_missing');

  const vault = path.join(e.home, 'vault');
  await mkdir(vault);
  const put = await e.call('PUT', '/v1/settings', JSON.stringify({ note_vault: vault, note_folder: 'nk' }), headers);
  assert.equal(put.status, 200);
  const saved = await e.call('POST', '/v1/notes', JSON.stringify({ text: 'Nhắc tôi 3 giờ chiều mai gọi khách.' }), headers);
  assert.equal(saved.status, 200);
  assert.match(saved.body.reminder.due, /T15:00$/);
  assert.match(await readFile(path.join(vault, saved.body.relative_path), 'utf8'), /## Ghi nhanh\n[\s\S]*Nhắc tôi 3 giờ chiều mai gọi khách\./);
  assert.ok(!JSON.stringify(e.log).includes('gọi khách'));
});

test('cài đặt mới từ chối giá trị sai và gói nhập không tự bật đọc quanh con trỏ', async (t) => {
  const e = await start(t);
  const headers = { 'content-type': 'application/json' };
  for (const patch of [{ note_folder: '../ngoai' }, { note_folder: '/tuyet/doi' }, { note_vault: 'tuong/doi' }, { note_heading: 'a\nb' }, { agent_apps: ['khong hop le'] }]) {
    assert.equal((await e.call('PUT', '/v1/settings', JSON.stringify(patch), headers)).status, 400, JSON.stringify(patch));
  }
  const exported = (await e.call('GET', '/v1/export')).body;
  exported.settings.cursor_context = true;
  const imported = await e.call('POST', '/v1/import', JSON.stringify(exported), headers);
  assert.equal(imported.status, 200, JSON.stringify(imported.body));
  assert.deepEqual(imported.body.ignored, ['cursor_context']);
  assert.equal(e.settings.get().cursor_context, false);
});
