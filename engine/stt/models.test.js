import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { listModels, pullModel, resolveModelFiles } from './models.js';
import { createStt } from './index.js';
import { createLocalProvider } from './local.js';
import { LOCAL_MODELS } from './registry.js';

const tmpHome = () => fs.mkdtempSync(path.join(os.tmpdir(), 'vflow-models-test-'));

test('resolveModelFiles: lý do rõ cho từng tình trạng hỏng', async (t) => {
  const home = tmpHome();
  t.after(() => fs.rmSync(home, { recursive: true, force: true }));
  await assert.rejects(resolveModelFiles(home, 'zipformer-vi-30m'), { code: 'model_unavailable', reason: 'not_downloaded' });
  await assert.rejects(resolveModelFiles(home, 'khong-co'), { code: 'model_unavailable', reason: 'unknown_model' });
  const dir = path.join(home, 'models', 'zipformer-vi-30m');
  fs.mkdirSync(dir, { recursive: true });
  fs.writeFileSync(path.join(dir, 'manifest.json'), '{hỏng');
  await assert.rejects(resolveModelFiles(home, 'zipformer-vi-30m'), { reason: 'manifest_corrupt' });
  const files = { encoder: { path: 'e.onnx' }, decoder: { path: 'd.onnx' }, joiner: { path: 'j.onnx' }, tokens: { path: 'tokens.txt' } };
  fs.writeFileSync(path.join(dir, 'manifest.json'), JSON.stringify({ files }));
  for (const f of ['e.onnx', 'd.onnx', 'tokens.txt']) fs.writeFileSync(path.join(dir, f), 'x');
  await assert.rejects(resolveModelFiles(home, 'zipformer-vi-30m'), { reason: 'files_missing', message: /j\.onnx/ });
  fs.writeFileSync(path.join(dir, 'j.onnx'), '');
  await assert.rejects(resolveModelFiles(home, 'zipformer-vi-30m'), { reason: 'files_missing' }, 'tệp rỗng coi như thiếu');
  fs.writeFileSync(path.join(dir, 'j.onnx'), 'x');
  const ok = await resolveModelFiles(home, 'zipformer-vi-30m');
  assert.equal(ok.files.joiner, path.join(dir, 'j.onnx'));
  // Manifest trỏ ra ngoài thư mục model bị từ chối.
  fs.writeFileSync(path.join(dir, 'manifest.json'), JSON.stringify({ files: { ...files, tokens: { path: '../../../etc/passwd' } } }));
  await assert.rejects(resolveModelFiles(home, 'zipformer-vi-30m'), { reason: 'manifest_corrupt' });
});

test('model mặc định: cấu hình thắng; máy chỉ có Zipformer dùng tiếp, tải xong model mặc định mới thì đổi sang', async (t) => {
  const home = fs.mkdtempSync(path.join(os.tmpdir(), 'vflow-default-'));
  t.after(() => fs.rmSync(home, { recursive: true, force: true }));
  const install = (id, files) => {
    const dir = path.join(home, 'models', id);
    fs.mkdirSync(dir, { recursive: true });
    for (const name of Object.values(files)) fs.writeFileSync(path.join(dir, name), 'x');
    fs.writeFileSync(path.join(dir, 'manifest.json'), JSON.stringify({
      files: Object.fromEntries(Object.entries(files).map(([role, name]) => [role, { path: name }])),
    }));
    return dir;
  };
  const stt = createStt({ home });
  assert.equal(stt.defaultModel, 'tinyasr-vi', 'máy trống');
  install('zipformer-vi-30m', { encoder: 'e.onnx', decoder: 'd.onnx', joiner: 'j.onnx', tokens: 'tokens.txt' });
  assert.equal(stt.defaultModel, 'zipformer-vi-30m', 'máy nâng cấp từ 0.7');
  const dir = install('tinyasr-vi', { asr: 'vi.tzf.gz', vad: 'silero_vad.onnx.gz', wasm: 'tinyasr-mt-relaxed.wasm' });
  assert.equal(stt.defaultModel, 'tinyasr-vi');
  fs.writeFileSync(path.join(dir, 'vi.tzf.gz'), '');
  assert.equal(stt.defaultModel, 'zipformer-vi-30m', 'bản tải hỏng không được chọn');
  assert.equal(createStt({ home, config: { default_model: 'whisper-tiny-multilingual' } }).defaultModel, 'whisper-tiny-multilingual');
});

test('pullModel: sai sha256 ⇒ huỷ, không để lại thư mục model hay tệp tạm', async (t) => {
  const home = tmpHome();
  t.after(() => fs.rmSync(home, { recursive: true, force: true }));
  const fakeFetch = async () => new Response(new Uint8Array([1, 2, 3, 4]), { status: 200 });
  await assert.rejects(
    pullModel(home, 'zipformer-vi-30m-streaming', { fetchImpl: /** @type {any} */ (fakeFetch) }),
    { message: /Sai sha256/ },
  );
  assert.deepEqual(fs.readdirSync(path.join(home, 'models')), []);
  // Có sẵn bản cũ: tải hỏng không được phá bản cũ.
  const old = path.join(home, 'models', 'zipformer-vi-30m');
  fs.mkdirSync(old, { recursive: true });
  fs.writeFileSync(path.join(old, 'marker'), 'cũ');
  await assert.rejects(pullModel(home, 'zipformer-vi-30m', { fetchImpl: /** @type {any} */ (fakeFetch) }), { message: /Sai sha256/ });
  assert.deepEqual(fs.readdirSync(path.join(home, 'models')), ['zipformer-vi-30m']);
  assert.equal(fs.readFileSync(path.join(old, 'marker'), 'utf8'), 'cũ');
});

test('registry: whisper-base/small-multilingual có checksum (đo lại từ eval/reports/2026-10-30-multilingual.md, chưa tự tải lại lần hai); pullModel từ chối nếu byte tải về không khớp hash đã ghim', async (t) => {
  for (const id of ['whisper-base-multilingual', 'whisper-small-multilingual']) {
    const m = LOCAL_MODELS.find((x) => x.id === id);
    assert.match(m.source.file.sha256, /^[0-9a-f]{64}$/, `${id}: phải có sha256 thật`);
    assert.match(m.source.file.sha256Source, /2026-10-30-multilingual/, `${id}: phải ghi rõ nguồn hash là báo cáo đo, không phải upstream`);
    assert.equal(m.license, 'MIT (OpenAI Whisper)');
  }
  const home = tmpHome();
  t.after(() => fs.rmSync(home, { recursive: true, force: true }));
  // Giả lập: nguồn thật đổi nội dung (hoặc tải hỏng) ⇒ byte tải về KHÔNG khớp hash đã ghim từ báo
  // cáo 2026-10-30 ⇒ models pull phải từ chối ngay, không được "nới lỏng" để cho qua.
  const fakeFetch = async () => new Response(new Uint8Array([9, 9, 9, 9]), { status: 200 });
  await assert.rejects(
    pullModel(home, 'whisper-small-multilingual', { fetchImpl: /** @type {any} */ (fakeFetch) }),
    { message: /Sai sha256/ },
    'hash không khớp ⇒ huỷ, KHÔNG được coi là tín hiệu để sửa lại hash cho khớp',
  );
  assert.deepEqual(fs.readdirSync(path.join(home, 'models')), [], 'không để lại thư mục model nào khi bị từ chối');
});

test('pullModel: HTTP lỗi ⇒ báo lỗi; id lạ hoặc model từ xa ⇒ bad_request', async (t) => {
  const home = tmpHome();
  t.after(() => fs.rmSync(home, { recursive: true, force: true }));
  const notFound = async () => new Response('x', { status: 404 });
  await assert.rejects(pullModel(home, 'zipformer-vi-30m', { fetchImpl: /** @type {any} */ (notFound) }), { message: /HTTP 404/ });
  await assert.rejects(pullModel(home, 'khong-co'), { code: 'bad_request' });
  await assert.rejects(pullModel(home, 'phowhisper-large'), { code: 'bad_request' });
});

test('listModels: chưa tải ⇒ downloaded:false kèm reason', async (t) => {
  const home = tmpHome();
  t.after(() => fs.rmSync(home, { recursive: true, force: true }));
  const l = await listModels(home);
  const z = l.find((m) => m.id === 'zipformer-vi-30m');
  assert.equal(z.downloaded, false);
  assert.equal(z.reason, 'not_downloaded');
  assert.ok(l.some((m) => m.id === 'phowhisper-large' && m.kind === 'remote'));
});

test('local provider: runtime thiếu ⇒ model_unavailable/runtime_missing; addon ném lỗi ⇒ load_failed', async (t) => {
  const home = tmpHome();
  t.after(() => fs.rmSync(home, { recursive: true, force: true }));
  const dir = path.join(home, 'models', 'zipformer-vi-30m');
  fs.mkdirSync(dir, { recursive: true });
  const files = {};
  for (const [role, n] of [['encoder', 'e.onnx'], ['decoder', 'd.onnx'], ['joiner', 'j.onnx'], ['tokens', 'tokens.txt']]) {
    fs.writeFileSync(path.join(dir, n), 'x');
    files[role] = { path: n };
  }
  fs.writeFileSync(path.join(dir, 'manifest.json'), JSON.stringify({ files }));
  const missing = () => { throw Object.assign(new Error('không nạp được'), { code: 'model_unavailable', reason: 'runtime_missing' }); };
  await assert.rejects(createLocalProvider({ home, sherpa: missing }).loadModel('zipformer-vi-30m'), { reason: 'runtime_missing' });
  const throwing = () => ({ OfflineRecognizer: { createAsync: async () => { throw new Error('Invalid model'); } } });
  const p = createLocalProvider({ home, sherpa: throwing });
  await assert.rejects(p.loadModel('zipformer-vi-30m'), { code: 'model_unavailable', reason: 'load_failed' });
  assert.equal(p.loaded, false);
  await assert.rejects(p.transcribe({ pcm: new Float32Array(10), sampleRate: 16000 }), { reason: 'not_loaded' });
});

test('bộ quản lý STT: model được yêu cầu hỏng ⇒ lỗi, KHÔNG dùng model khác đã tải; healthz ghi lý do', async () => {
  const used = [];
  const factory = (id) => {
    if (id === 'zipformer-vi-30m-streaming') {
      return { loaded: false, loadModel: async () => { throw Object.assign(new Error('hỏng'), { code: 'model_unavailable', reason: 'load_failed' }); } };
    }
    const p = { loaded: false, async loadModel() { p.loaded = true; }, async transcribe() { used.push(id); return { text: 'ok', audio_ms: 1, stt_ms: 1 }; } };
    return p;
  };
  const stt = createStt({ home: os.tmpdir(), providerFactory: factory });
  await stt.transcribe('zipformer-vi-30m', { pcm: new Float32Array(16), sampleRate: 16000 });
  await assert.rejects(stt.transcribe('zipformer-vi-30m-streaming', { pcm: new Float32Array(16), sampleRate: 16000 }), { code: 'model_unavailable' });
  assert.deepEqual(used, ['zipformer-vi-30m']);
  const st = await stt.status();
  assert.deepEqual(st.find((m) => m.id === 'zipformer-vi-30m'), { id: 'zipformer-vi-30m', kind: 'local', loaded: true, languages: ['vi'], auto_detect: false });
  assert.deepEqual(st.find((m) => m.id === 'zipformer-vi-30m-streaming'), { id: 'zipformer-vi-30m-streaming', kind: 'local', loaded: false, reason: 'load_failed', languages: ['vi'], auto_detect: false });
});

test('registry: whisper tiny có checksum thật (vflow tự tải và băm)', async () => {
  const whisper = LOCAL_MODELS.find((m) => m.id === 'whisper-tiny-multilingual');
  assert.deepEqual(whisper.languages.slice(0, 2), ['vi', 'en']);
  assert.equal(whisper.autoDetect, true);
  assert.match(whisper.source.file.sha256, /^[0-9a-f]{64}$/, 'phải là sha256 thật, không phải ngụy tạo');
  assert.match(whisper.source.file.sha256Source, /vflow-pinned/);
});

test('addon ổn định chưa hỗ trợ Cohere Nano: danh mục và healthz nói rõ, không tải và không chạm addon', async (t) => {
  const home = tmpHome();
  t.after(() => fs.rmSync(home, { recursive: true, force: true }));
  const id = 'cohere-transcribe-2-nano';
  const noAddon = () => assert.fail('Không được nạp addon thiếu hỗ trợ Nano');
  const fetchImpl = async () => assert.fail('Không được tải model trước khi kiểm runtime');
  const manager = createStt({ home, sherpa: noAddon });
  const expected = { code: 'model_unavailable', reason: 'runtime_unsupported', message: /2\.0\.5/ };
  assert.equal((await listModels(home)).find((m) => m.id === id).reason, expected.reason);
  assert.equal((await manager.status()).find((m) => m.id === id).reason, expected.reason);
  await assert.rejects(pullModel(home, id, { fetchImpl }), expected);
  await assert.rejects(manager.warm(id, { language: 'auto' }), expected);
  assert.deepEqual(fs.readdirSync(home), []);
});
