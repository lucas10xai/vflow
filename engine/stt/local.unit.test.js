/** Test thuần (không cần sherpa-onnx/model thật) cho các hàm hỗ trợ của provider cục bộ. */
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { normalizeModelText, createLocalProvider, threadsFor } from './local.js';
import { createStt } from './index.js';

test('normalizeModelText: engine transducer thô (zipformer) ⇒ đổi về chữ thường', () => {
  assert.equal(normalizeModelText('ANH ĐI DEPLOY', true), 'anh đi deploy');
  assert.equal(normalizeModelText('  nhiều   khoảng   trắng  ', true), 'nhiều khoảng trắng');
});

test('normalizeModelText: Whisper đã tự viết hoa/dấu câu ⇒ GIỮ NGUYÊN, cả với câu tiếng Việt', () => {
  // Bug đã gặp: hàm cũ khoá theo "language" yêu cầu (vi/en/…) thay vì theo loại engine, nên một
  // câu tiếng Việt do Whisper trả về (đã viết hoa, có dấu câu đúng) bị ép về chữ thường mất hết.
  assert.equal(normalizeModelText('Anh đi deploy bản mới nhé.', false), 'Anh đi deploy bản mới nhé.');
  assert.equal(normalizeModelText('Please review the PR.', false), 'Please review the PR.');
  // Vẫn gọn khoảng trắng dù giữ hoa/thường.
  assert.equal(normalizeModelText('  Hello   World.  ', false), 'Hello World.');
});

test('normalizeModelText: mặc định (không truyền cờ) là transducer thô, dùng cho đường streaming', () => {
  assert.equal(normalizeModelText('XIN CHÀO'), 'xin chào');
});

test('từ điển chỉ đưa cho TinyASR, đọc lại mỗi câu; model khác nhận nguyên yêu cầu', async () => {
  const seen = [];
  let words = ['deploy'];
  const stt = createStt({ home: os.tmpdir(), vocabulary: () => words,
    providerFactory: (id) => ({ loaded: true, transcribe: async (input) => { seen.push([id, input.terms]); return { text: '' }; } }) });
  const input = { pcm: new Float32Array(1), sampleRate: 16_000 };
  await stt.transcribe('tinyasr-vi', input);
  words = ['commit'];
  await stt.transcribe('tinyasr-vi', input);
  await stt.transcribe('zipformer-vi-30m', input);
  assert.deepEqual(seen, [['tinyasr-vi', ['deploy']], ['tinyasr-vi', ['commit']], ['zipformer-vi-30m', undefined]]);
});

test('TinyASR: tệp model hỏng ⇒ load_failed, không treo và không coi là đã nạp', async (t) => {
  const home = fs.mkdtempSync(path.join(os.tmpdir(), 'vflow-tinyasr-'));
  t.after(() => fs.rmSync(home, { recursive: true, force: true }));
  const dir = path.join(home, 'models', 'tinyasr-vi');
  fs.mkdirSync(dir, { recursive: true });
  const files = { asr: 'vi.tzf.gz', vad: 'silero_vad.onnx.gz', wasm: 'tinyasr-mt-relaxed.wasm' };
  for (const name of Object.values(files)) fs.writeFileSync(path.join(dir, name), 'x');
  fs.writeFileSync(path.join(dir, 'manifest.json'), JSON.stringify({
    files: Object.fromEntries(Object.entries(files).map(([role, name]) => [role, { path: name }])),
  }));
  const p = createLocalProvider({ home });
  await assert.rejects(p.loadModel('tinyasr-vi'), { code: 'model_unavailable', reason: 'load_failed' });
  assert.equal(p.loaded, false);
});

test('threadsFor: transducer tối đa 2 luồng, model lớn tối đa 4, máy ít nhân vẫn còn ít nhất 1', () => {
  assert.deepEqual(['offline-transducer', 'online-transducer', 'whisper', 'qwen3-asr'].map((e) => threadsFor(e, 10)), [2, 2, 4, 4]);
  assert.equal(threadsFor('whisper', 4), 2);
  assert.equal(threadsFor('offline-transducer', 1), 1);
});

/** Thư mục model whisper giả (tệp rỗng, không cần sherpa-onnx thật) để test tham số nạp model. */
function fakeWhisperHome() {
  const home = fs.mkdtempSync(path.join(os.tmpdir(), 'vflow-local-whisper-'));
  const dir = path.join(home, 'models', 'whisper-tiny-multilingual');
  fs.mkdirSync(dir, { recursive: true });
  for (const n of ['encoder.onnx', 'decoder.onnx', 'tokens.txt']) fs.writeFileSync(path.join(dir, n), 'x');
  fs.writeFileSync(path.join(dir, 'manifest.json'), JSON.stringify({
    files: {
      encoder: { path: 'encoder.onnx' }, decoder: { path: 'decoder.onnx' }, tokens: { path: 'tokens.txt' },
    },
  }));
  return home;
}

/** Recognizer giả: ghi lại `modelConfig.whisper.language` mỗi lần được tạo (mỗi lần NẠP/nạp lại). */
function fakeWhisperSherpa(loadedLanguages) {
  return () => ({
    OfflineRecognizer: {
      createAsync: async (config) => {
        loadedLanguages.push(config.modelConfig.whisper.language);
        return {
          createStream: () => ({ acceptWaveform() {} }),
          decodeAsync: async () => ({ text: 'stub' }),
        };
      },
    },
  });
}

test('createLocalProvider (whisper): stt_language=vi|en dẫn tới đúng tham số nạp model; "auto" chỉ truyền chuỗi rỗng, KHÔNG BAO GIỜ chữ "auto"; không nạp lại khi ngôn ngữ không đổi', async (t) => {
  // Bug đã gặp (eval/reports/2026-10-30-multilingual.md mục "Phát hiện ở tầng engine hiện tại"):
  // local.js LUÔN nạp Whisper với language:'' bất kể stt_language ⇒ tham số vi/en/auto không có
  // tác dụng gì qua API thật. Test này phải THẤY các giá trị language KHÁC NHAU được nạp tuỳ
  // stt_language; trước khi sửa, mảng `loadedLanguages` toàn là '' nên assertion dưới sẽ đỏ.
  const home = fakeWhisperHome();
  t.after(() => fs.rmSync(home, { recursive: true, force: true }));
  const loadedLanguages = [];
  const p = createLocalProvider({ home, sherpa: fakeWhisperSherpa(loadedLanguages) });

  await p.loadModel('whisper-tiny-multilingual');
  assert.deepEqual(loadedLanguages, [''], 'nạp lần đầu (chưa biết stt_language) dùng chuỗi rỗng an toàn làm mặc định');

  const input = (language) => ({ pcm: new Float32Array(16), sampleRate: 16000, language });

  await p.transcribe(input('vi'));
  assert.deepEqual(loadedLanguages, ['', 'vi'], 'stt_language=vi ⇒ nạp lại với language sherpa-onnx = "vi"');

  await p.transcribe(input('vi'));
  assert.deepEqual(loadedLanguages, ['', 'vi'], 'vẫn stt_language=vi ⇒ KHÔNG nạp lại (không nạp lại mỗi câu)');

  await p.transcribe(input('en'));
  assert.deepEqual(loadedLanguages, ['', 'vi', 'en'], 'stt_language=en ⇒ nạp lại với language = "en"');

  await p.transcribe(input('auto'));
  assert.deepEqual(loadedLanguages, ['', 'vi', 'en', ''], 'stt_language=auto ⇒ nạp lại với language = "" (map sang chuỗi rỗng)');
  assert.ok(!loadedLanguages.includes('auto'), 'BẪY ĐÃ BIẾT: literal "auto" khiến addon thật gọi SHERPA_ONNX_EXIT và tắt tiến trình Node — không bao giờ được truyền xuống sherpa-onnx');

  await p.transcribe(input('vi'));
  assert.deepEqual(loadedLanguages, ['', 'vi', 'en', '', 'vi'], 'đổi lại vi sau auto ⇒ nạp lại một lần nữa');
});

test('createLocalProvider (whisper): loadModel(id, {language}) nạp ĐÚNG ngôn ngữ ngay từ đầu ⇒ câu đầu không phải dựng lại model', async (t) => {
  const home = fakeWhisperHome();
  t.after(() => fs.rmSync(home, { recursive: true, force: true }));
  const loadedLanguages = [];
  const p = createLocalProvider({ home, sherpa: fakeWhisperSherpa(loadedLanguages) });
  const input = (language) => ({ pcm: new Float32Array(16), sampleRate: 16000, language });

  await p.loadModel('whisper-tiny-multilingual', { language: 'vi' });
  await p.transcribe(input('vi'));
  assert.deepEqual(loadedLanguages, ['vi'], 'stt_language=vi ⇒ một lần dựng duy nhất, không còn lần dựng rỗng rồi dựng lại');
});

test('warm nạp trước ngôn ngữ mới của Whisper đang nạp: câu sau không phải đợi dựng lại model', async (t) => {
  const home = fakeWhisperHome();
  t.after(() => fs.rmSync(home, { recursive: true, force: true }));
  const loadedLanguages = [];
  const stt = createStt({ home, sherpa: fakeWhisperSherpa(loadedLanguages), idleMinutes: () => 0 });
  const id = 'whisper-tiny-multilingual';
  await stt.warm(id, { language: 'vi' });
  await stt.warm(id, { language: 'en' });
  assert.deepEqual(loadedLanguages, ['vi', 'en']);
  await stt.transcribe(id, { pcm: new Float32Array(16), sampleRate: 16000, language: 'en' });
  assert.deepEqual(loadedLanguages, ['vi', 'en']);
});

test('createLocalProvider (whisper): language lạ/"auto" khi nạp ⇒ chuỗi rỗng, KHÔNG BAO GIỜ truyền "auto" hay mã model không hỗ trợ', async (t) => {
  const home = fakeWhisperHome();
  t.after(() => fs.rmSync(home, { recursive: true, force: true }));
  for (const language of ['auto', 'xx', undefined]) {
    const loadedLanguages = [];
    const p = createLocalProvider({ home, sherpa: fakeWhisperSherpa(loadedLanguages) });
    await p.loadModel('whisper-tiny-multilingual', { language });
    assert.deepEqual(loadedLanguages, [''], `language=${language}`);
  }
});

test('Qwen3: yêu cầu tokenizer đầy đủ trước khi nạp; ngôn ngữ từng clip không làm mất chữ hoa và dấu câu', async (t) => {
  const home = fs.mkdtempSync(path.join(os.tmpdir(), 'vflow-local-qwen-'));
  t.after(() => fs.rmSync(home, { recursive: true, force: true }));
  const id = 'qwen3-asr-0.6b';
  const dir = path.join(home, 'models', id);
  const paths = {
    convFrontend: 'conv_frontend.onnx', encoder: 'encoder.int8.onnx', decoder: 'decoder.int8.onnx',
    vocab: 'tokenizer/vocab.json', tokenizerConfig: 'tokenizer/tokenizer_config.json', merges: 'tokenizer/merges.txt',
  };
  fs.mkdirSync(path.join(dir, 'tokenizer'), { recursive: true });
  for (const p of Object.values(paths).slice(0, -1)) fs.writeFileSync(path.join(dir, p), 'x');
  fs.writeFileSync(path.join(dir, 'manifest.json'), JSON.stringify({
    files: Object.fromEntries(Object.entries(paths).map(([role, p]) => [role, { path: p }])),
  }));
  const seen = [];
  const p = createLocalProvider({
    home, sherpa: () => ({
      OfflineRecognizer: {
        createAsync: async ({ modelConfig }) => {
          assert.equal(modelConfig.qwen3Asr.tokenizer, path.join(dir, 'tokenizer'));
          return {
            createStream: () => {
              const options = {};
              seen.push(options);
              return { setOption(name, value) { options[name] = value; }, acceptWaveform() {} };
            },
            decodeAsync: async () => ({ text: 'Chào bạn, chúng ta bắt đầu nhé!' }),
          };
        },
      },
    }),
  });
  await assert.rejects(p.loadModel(id), { reason: 'files_missing', message: /merges\.txt/ });
  fs.writeFileSync(path.join(dir, paths.merges), 'x');
  await p.loadModel(id);
  const input = { pcm: new Float32Array(1600), sampleRate: 16000 };
  for (const language of ['vi', 'en', 'auto']) {
    assert.equal((await p.transcribe({ ...input, language })).text, 'Chào bạn, chúng ta bắt đầu nhé!');
  }
  await assert.rejects(p.transcribe({ ...input, language: 'xx' }), { code: 'bad_request' });
  assert.deepEqual(seen, [{ language: 'Vietnamese' }, { language: 'English' }, {}]);
});
