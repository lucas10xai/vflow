import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, statSync } from 'node:fs';
import http from 'node:http';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { setImmediate } from 'node:timers/promises';
import { createCalibration } from './index.js';
import { suggest } from './scoring.js';
import { calibrationRoutes } from '../server/calibration-routes.js';
import { decodeAudio, encodeWav } from '../stt/audio.js';

const OPTIONS = { language: 'vi' };
const recorded = ['c01', 'c02', 'c03', 'c04', 'c05', 'c06', 'c07', 'c08', 'c09', 'c10', 'c11', 'c22'];
const wave = (n = 1) => ({ samples: new Float32Array(16000).fill(n / 64), sampleRate: 16000 });
const sampleIndex = (pcm) => Math.round(pcm[0] * 64) - 1;
const entries = [
  { term: 'deploy', spoken: ['đi plôi'], kind: 'term', uses: 2, last_used: null },
  { term: 'Thư Mộc', spoken: ['thơ mộc'], kind: 'term', uses: 1, last_used: null },
];

function fixture(t, opts = {}) {
  const home = mkdtempSync(join(tmpdir(), 'vflow-calibration-test-'));
  let data = structuredClone(entries);
  const writes = [];
  const dictionary = {
    list: () => ({ entries: structuredClone(data) }),
    replaceAll: (next) => { data = next; writes.push(next); },
  };
  const options = { home, dictionary, evaluatePost: (text) => text, ...opts };
  const calibration = createCalibration(options);
  t.after(async () => {
    await calibration.close();
    rmSync(home, { recursive: true, force: true });
  });
  return { calibration, options, dictionary, writes, home };
}

async function capture(calibration, ids = recorded) {
  const { sentences } = await calibration.status();
  const prompts = ids.map((id) => sentences.find((s) => s.id === id).text);
  ids.forEach((id, index) => calibration.putClip(id, wave(index + 1)));
  return prompts;
}

async function finished(calibration) {
  for (let i = 0; i < 40; i++) {
    await setImmediate();
    const status = await calibration.status();
    if (status.run.state !== 'running') return status;
  }
  assert.fail('Lượt hiệu chỉnh không kết thúc.');
}

const installed = (...ids) => ids.map((id) => ({ id, installed: true }));

test('Chấm chữ sau hậu xử lý, chuẩn hoá số hai phía và ưu tiên model nhanh khi chênh ít lỗi', async (t) => {
  let prompts;
  let available = installed('chinh-xac', 'nhanh');
  const order = [];
  const { calibration, options, home, writes, dictionary } = fixture(t, {
    evaluatePost: async (raw) => raw.replace(/^Ờ, /, ''),
    stt: {
      status: async () => available,
      async ensure(id, opts) { assert.deepEqual(opts, OPTIONS); order.push(`nạp ${id}`); },
      async release(id) { order.push(`nhả ${id}`); },
      async transcribe(id, { pcm, language }) {
        assert.equal(language, 'vi');
        const i = sampleIndex(pcm);
        let text = prompts[i];
        if (i === 11) text = 'Cuộc họp bắt đầu lúc 09:30 sáng.';
        if (id === 'nhanh' && i === 0) text = text.replace('Sáng', 'Sang');
        if (id === 'nhanh' && i === 10) text = text.replace('deploy', 'đi');
        return { text: `Ờ, ${text}`, stt_ms: id === 'nhanh' ? 25 : 60 };
      },
    },
  });
  prompts = await capture(calibration);
  assert.equal((await calibration.start()).run.state, 'running');
  const { run, result } = await finished(calibration);
  assert.deepEqual(run, { state: 'done', model: null, done: 24, total: 24, error: null });
  assert.deepEqual(order, ['nạp chinh-xac', 'nhả chinh-xac', 'nạp nhanh', 'nhả nhanh']);
  assert.equal(result.models[0].wer, 0);
  assert.equal(result.models[0].terms_hit, 2);
  assert.equal(result.models[1].wer, 2 / 104);
  assert.equal(result.models[1].wer_no_tone, 1 / 104);
  assert.equal(result.models[1].rtf, 0.025);
  assert.equal(result.models[1].stt_ms_median, 25);
  assert.equal(result.recommended, 'nhanh');
  assert.match(result.reason, /nhanh hơn/);
  assert.deepEqual(result.suggestions, []);

  assert.equal(statSync(join(home, 'calibration')).mode & 0o777, 0o700);
  for (const name of ['c01.wav', 'personal.json', 'result.json']) {
    assert.equal(statSync(join(home, 'calibration', name)).mode & 0o777, 0o600);
  }
  assert.ok(!readFileSync(join(home, 'calibration', 'result.json'), 'utf8').includes(prompts[0]));
  const restarted = createCalibration(options);
  t.after(() => restarted.close());
  available = installed('chinh-xac');
  const next = await restarted.status();
  assert.equal(next.result.at, result.at);
  assert.equal(next.result.models[1].installed, false);
  assert.equal(next.result.recommended, 'nhanh');

  assert.deepEqual(await calibration.apply({ suggestions: [
    { term: 'Deploy', spoken: ['đi', 'đi-plôi'] },
    { term: 'Mục mới', spoken: ['mực mớ', 'đi'] },
  ] }), { added: 2 });
  assert.equal(writes.length, 1);
  assert.deepEqual(dictionary.list().entries.map(({ term, spoken }) => [term, spoken]), [
    ['deploy', ['đi plôi', 'đi']], ['Thư Mộc', ['thơ mộc']], ['Mục mới', ['mực mớ']],
  ]);
  assert.deepEqual(next.sentences.filter((s) => s.kind === 'personal').map((s) => s.text), ['Tôi cần xem lại mục Thư Mộc vào sáng mai.']);
});

test('Lỗi tải model hoặc lỗi một đoạn không chặn kết quả; model chậm không được đề xuất', async (t) => {
  let prompts;
  const released = [];
  const { calibration } = fixture(t, {
    stt: {
      status: async () => [...installed('loi-tai', 'loi-doan'), { id: 'cham', installed: true, loaded: true },
        { id: 'khong-ho-tro', installed: true, reason: 'runtime_unsupported' }, { id: 'chua-cai', loaded: false, reason: 'not_downloaded' }],
      async ensure(id) { if (id === 'loi-tai') throw new Error('Không nên xuất lời nói này'); },
      async release(id) { released.push(id); },
      async transcribe(id, { pcm }) {
        const i = sampleIndex(pcm);
        if (id === 'loi-doan' && i === 0) throw new Error('Không nên xuất lời nói này');
        return { text: prompts[i], stt_ms: id === 'cham' ? 1500 : 300 };
      },
    },
  });
  prompts = await capture(calibration, recorded.slice(0, 10));
  await assert.rejects(calibration.start({ models: ['khong-ho-tro'] }), { code: 'bad_request' });
  await assert.rejects(calibration.start({ models: ['chua-cai'] }), { code: 'bad_request' });
  await calibration.start();
  const { result, run } = await finished(calibration);
  assert.equal(result.recommended, null);
  assert.match(result.reason, /1,5 giây/);
  assert.equal(result.models[0].wer, null);
  assert.match(result.models[0].error, /Không nạp/);
  assert.match(result.models[1].error, /1\/10/);
  assert.ok(result.models[1].wer > 0);
  assert.equal(result.models[2].wer, 0);
  assert.equal(run.done, 30);
  assert.deepEqual(released, ['loi-tai', 'loi-doan']);
});

test('Huỷ giữa lượt không ghi kết quả và không nạp model tiếp theo', async (t) => {
  let transcribe;
  const loaded = [], released = [];
  const { calibration } = fixture(t, {
    stt: {
      status: async () => installed('dau', 'sau'),
      ensure: async (id) => loaded.push(id), release: async (id) => released.push(id),
      transcribe: (id) => { assert.equal(id, 'dau'); return transcribe(); },
    },
  });
  const prompts = await capture(calibration);
  let unblock;
  const entered = new Promise((resolve) => {
    let calls = 0;
    transcribe = () => ++calls === 1
      ? { text: prompts[0], stt_ms: 10 }
      : new Promise((returnResult) => { unblock = returnResult; resolve(); });
  });
  await calibration.start();
  await entered;
  assert.equal((await calibration.status()).run.done, 1);
  await assert.rejects(calibration.start(), { code: 'busy' });
  const cancelled = calibration.cancel();
  unblock({ text: prompts[1], stt_ms: 10 });
  const { result, run } = await cancelled;
  assert.equal(run.state, 'cancelled');
  assert.equal(run.done, 1);
  assert.equal(result, null);
  assert.deepEqual(loaded, ['dau']);
  assert.deepEqual(released, ['dau']);
});

class HttpError extends Error {
  constructor(code, message, status = 400) { super(message); this.code = code; this.status = status; }
}

const sendJson = (res, status, body) => {
  res.writeHead(status, { 'content-type': 'application/json' });
  res.end(JSON.stringify(body));
};
const readBody = async (req) => Buffer.concat(await Array.fromAsync(req));

function request(port, path, method = 'GET', body, type = 'application/json') {
  return new Promise((resolve, reject) => {
    const req = http.request({ hostname: '127.0.0.1', port, path, method, headers: { 'content-type': type } }, async (res) => {
      try {
        const bytes = await readBody(res);
        resolve({ status: res.statusCode, type: res.headers['content-type'], bytes,
          json: res.headers['content-type'] === 'application/json' ? JSON.parse(bytes) : null });
      } catch (e) { reject(e); }
    });
    req.on('error', reject);
    req.end(body);
  });
}

test('HTTP lưu và phát WAV, từ chối thoát thư mục, kiểm giới hạn thời lượng và số đoạn', async (t) => {
  const { calibration } = fixture(t, {
    stt: { status: async () => installed('nhe'), ensure: async () => {}, release: async () => {},
      transcribe: async () => ({ text: 'Kết quả thử', stt_ms: 25 }) },
  });
  const runRoute = calibrationRoutes({ calibration, HttpError, sendJson, readBody,
    readJson: async (req) => JSON.parse(await readBody(req)), decodeAudio, maxAudioBytes: 2 ** 20 });
  const server = http.createServer(async (req, res) => {
    try { await runRoute(req, res, new URL(req.url, 'http://127.0.0.1'), {}); }
    catch (error) { sendJson(res, error.status ?? 500, { code: error.code, message: error.message }); }
  });
  await new Promise((done) => server.listen(0, '127.0.0.1', done));
  t.after(() => new Promise((done, reject) => server.close((error) => error ? reject(error) : done())));
  const port = server.address().port;
  const root = '/v1/calibration';
  const { samples, sampleRate } = wave();
  const wav = encodeWav(samples, sampleRate);
  assert.throws(() => calibration.putClip('../c01', wave()), { code: 'bad_request' });
  assert.equal((await request(port, `${root}/clips/c01`, 'PUT', wav, 'audio/wav')).json.audio_ms, 1000);
  for (const tail of ['../..', '../../calibration', '%2e%2e/%2f', '..%2fc01', 'c01/extra']) {
    assert.equal((await request(port, `${root}/clips/${tail}`, 'DELETE')).status, 400);
  }
  const playback = await request(port, `${root}/clips/c01`);
  assert.equal(playback.type, 'audio/wav');
  assert.deepEqual(playback.bytes, Buffer.from(wav));
  const long = encodeWav(new Float32Array(21 * sampleRate), sampleRate);
  assert.equal((await request(port, `${root}/clips/c02`, 'PUT', long, 'audio/wav')).status, 413);
  const silent = encodeWav(new Float32Array(sampleRate), sampleRate);
  assert.equal((await request(port, `${root}/clips/c02`, 'PUT', silent, 'audio/wav')).json.too_quiet, true);
  const runBody = JSON.stringify({ models: ['nhe'] });
  assert.equal((await request(port, `${root}/run`, 'POST', runBody)).status, 400);
  await capture(calibration, recorded.slice(0, 10));
  const started = await request(port, `${root}/run`, 'POST', runBody);
  assert.equal(started.status, 202);
  assert.equal(started.json.run.total, 10);
  const done = await finished(calibration);
  assert.equal(done.result.clips, 10);
  assert.equal((await request(port, `${root}/clips/c01`, 'DELETE')).status, 200);
  assert.equal((await request(port, `${root}/clips/c01`)).status, 404);
  assert.equal((await request(port, root, 'DELETE')).status, 200);
  const cleared = (await request(port, root)).json;
  assert.equal(cleared.bytes, 0);
  assert.equal(cleared.result, null);
});

test('Gợi ý từ điển bỏ cách nghe trùng lời nói thường hoặc khác hẳn âm', () => {
  const heard = (id, before, term, after, raw) => ({
    sentence: { id, kind: 'mixed', terms: [term], text: `${before} ${term} ${after}` }, text: `${before} ${raw} ${after}`, raw: `${before} ${raw} ${after}`, sttMs: 1, rtf: 0.01,
  });
  const spoken = (term, ...raws) => suggest(raws.map((raw, i) => heard(`c${i}`, 'chiều nay mình', term, 'lại một lần nữa', raw)), []);
  assert.deepEqual(spoken('branch', 'ngắn', 'gắn'), []);
  assert.deepEqual(spoken('deploy', 'hay', 'đi'), []);
  assert.deepEqual(spoken('pipeline', 'tay lại'), []);
  // Cụm toàn từ thường gặp chỉ được đưa ra khi không có cách nào an toàn hơn, và phải đánh dấu.
  assert.deepEqual(spoken('deploy', 'đi thôi'), [{ term: 'deploy', spoken: ['đi thôi'], count: 1, risky: true }]);
  assert.deepEqual(spoken('deploy', 'đi thôi', 'đì ploi'), [{ term: 'deploy', spoken: ['đì ploi'], count: 2, risky: false }]);
  assert.deepEqual(spoken('SQL', 'ét kiu eo')[0]?.spoken, ['ét kiu eo']);
});
