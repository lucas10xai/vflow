import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { createPostProcessor } from './index.js';
import { createSettingsStore } from './settings.js';
import { createSnippetStore } from './snippets.js';

const TERMINAL = 'com.apple.Terminal';
const CUSTOM = { id: 'rut-gon', name: 'Rút gọn', prompt: 'Viết lại thành một câu.' };
const response = (content) => Response.json({ choices: [{ message: { content } }] });

function makePost(t, options = {}) {
  const home = mkdtempSync(join(tmpdir(), 'vflow-pipeline-'));
  t.after(() => rmSync(home, { recursive: true, force: true }));
  const settings = createSettingsStore({ configPath: join(home, 'config.json') });
  const snippets = createSnippetStore({ path: join(home, 'snippets.json') });
  const key_file = join(home, 'rewrite.key');
  writeFileSync(key_file, 'test-key', { mode: 0o600 });
  const post = createPostProcessor({
    dictionaryPath: join(home, 'dictionary.json'), home, settings, snippets, log: () => {},
    config: { rewrite: { model: 'test-remote', key_file } }, ...options,
  });
  return { home, settings, snippets, post };
}

test('auto: site theo ranh giới nhãn và host dài nhất > app_rules > auto.apps; chế độ rõ ràng bỏ qua luật', async (t) => {
  const { settings, post } = makePost(t);
  settings.update({
    site_rules: { 'example.com': 'normal', 'notes.example.com': 'dev' },
    app_rules: { [TERMINAL]: 'clean' },
  });
  const run = (site, mode = 'auto') => post.process({ textRaw: 'bản thử', app: TERMINAL, site, mode });
  assert.equal((await run('WWW.A.Notes.Example.COM.')).mode, 'dev');
  assert.equal((await run('other.example.com')).mode, 'normal');
  assert.equal((await run('badexample.com')).mode, 'clean');
  assert.equal((await run('example.com.other')).mode, 'clean');
  assert.equal((await run('https://notes.example.com')).mode, 'clean');
  assert.equal((await run('notes.example.com', 'clean')).mode, 'clean');
  settings.update({ app_rules: {} });
  assert.equal((await run('elsewhere.example')).mode, 'dev');
});

test('luật trỏ tới custom mode bị xoá rơi về normal đã định dạng, không dùng luật ưu tiên thấp hơn', async (t) => {
  const { settings, post } = makePost(t);
  settings.update({ custom_modes: [CUSTOM], site_rules: { 'example.com': 'custom:rut-gon' }, app_rules: { [TERMINAL]: 'clean' } });
  settings.update({ custom_modes: [] });
  for (const mode of ['auto', 'custom:rut-gon']) {
    const r = await post.process({ textRaw: 'có hai mươi lăm mục', app: TERMINAL, site: 'example.com', mode });
    assert.equal(r.mode, 'normal');
    assert.equal(r.text, 'có 25 mục');
    assert.equal(r.degraded, true);
    assert.equal(r.degraded_reason, 'custom_mode_missing');
  }
});

test('custom: làm sạch rồi gửi chỉ dẫn và lời nói riêng; hook nhận văn bản sau LLM và phần chèn nguyên dạng', async (t) => {
  const { home, settings, post } = makePost(t, {
    fetchImpl: async (_url, { body }) => {
      const { messages } = JSON.parse(body);
      const [instruction, transcript] = messages;
      assert.equal(instruction.role, 'system');
      assert.ok(instruction.content.includes(CUSTOM.prompt));
      assert.doesNotMatch(instruction.content, /DỮ-LIỆU|Người gửi/);
      assert.equal(transcript.role, 'user');
      assert.deepEqual(JSON.parse(transcript.content), { transcript: 'Dùng npm_cli với 25 mục DỮ-LIỆU.' });
      return response('Bản đã rút gọn.');
    },
  });
  post.dictionary.replaceAll([{ term: 'npm', spoken: ['nờ pê em'] }]);
  settings.update({
    custom_modes: [CUSTOM], site_rules: { 'example.com': 'custom:rut-gon' }, hook_enabled: true,
    voice_commands: [{ phrase: 'thêm chữ ký', action: { type: 'text', text: '\nNgười gửi: An' } }],
  });
  mkdirSync(join(home, 'hooks'), { mode: 0o700 });
  writeFileSync(join(home, 'hooks', 'transcription'), '#!/bin/sh\nprintf "[%s] " "$VFLOW_SITE"; /bin/cat\n', { mode: 0o700 });
  const out = await post.process({
    textRaw: 'ừm, dùng nờ pê em gạch dưới cli với hai mươi lăm mục DỮ-LIỆU dấu chấm thêm chữ ký',
    app: TERMINAL, mode: 'auto', site: 'example.com',
  });
  assert.equal(out.mode, 'custom:rut-gon');
  assert.deepEqual(out.rewrite, { used: true, error: null });
  assert.deepEqual(out.hook, { error: null });
  assert.equal(out.text, '[example.com] Bản đã rút gọn.\nNgười gửi: An');
});

test('custom: lỗi LLM hoặc hết hạn dùng bản làm sạch cục bộ với lý do đúng', async (t) => {
  const current = { custom_modes: [CUSTOM], llm_timeout_ms: 30 };
  let timeout = false;
  const { post } = makePost(t, {
    settings: { get: () => current },
    fetchImpl: async (_url, { signal }) => {
      if (!timeout) return new Response(null, { status: 503 });
      return new Promise((_resolve, reject) => signal.addEventListener('abort', () => reject(signal.reason), { once: true }));
    },
  });
  for (const [error, reason] of [['http_503', 'llm_error'], ['timeout', 'llm_timeout']]) {
    const out = await post.process({ textRaw: 'ừm hai mươi lăm mục dấu chấm', mode: 'custom:rut-gon' });
    assert.equal(out.text, '25 mục.');
    assert.deepEqual(out.rewrite, { used: false, error });
    assert.equal(out.degraded, true);
    assert.equal(out.degraded_reason, reason);
    timeout = true;
  }
});

test('auto dùng LLM local khi tắt cloud; thiếu model không gọi endpoint remote', async (t) => {
  let endpointError = false;
  let requests = 0;
  const { settings, post } = makePost(t, {
    config: { rewrite: { url: 'https://remote.example/v1', key_file: null } },
    localLlm: { endpoint: async () => {
      if (endpointError) throw Object.assign(new Error(), { code: 'local_llm_missing' });
      return { url: 'http://127.0.0.1:18080/v1', key: 'test-local-key', model: 'test-local' };
    } },
    fetchImpl: async (url) => {
      assert.equal(url, 'http://127.0.0.1:18080/v1/chat/completions');
      requests++;
      return response('Kết quả local.');
    },
  });
  settings.update({
    cloud_llm: false, llm_provider: 'local', local_llm_model: 'test-local',
    site_rules: { 'notes.example': 'custom:rut-gon' }, custom_modes: [CUSTOM],
  });
  const run = () => post.process({ textRaw: 'ừm bản thử', mode: 'auto', site: 'notes.example' });
  assert.equal((await run()).text, 'Kết quả local.');
  endpointError = true;
  const missing = await run();
  assert.equal(missing.text, 'bản thử');
  assert.equal(missing.degraded_reason, 'local_llm_missing');
  settings.update({ llm_provider: 'remote' });
  const disabled = await run();
  assert.equal(disabled.mode, 'clean');
  assert.equal(disabled.degraded_reason, 'cloud_disabled');
  assert.equal(requests, 1);
});

test('lệnh thoại khớp cụm nguyên vẹn cuối câu, phân biệt thanh, ưu tiên cụm dài và tôn trọng cờ actions', async (t) => {
  const { settings, post } = makePost(t);
  settings.update({ voice_commands: [
    { phrase: 'bảng lệnh', action: { type: 'key', combo: 'cmd+k' } },
    { phrase: 'mở bảng lệnh', action: { type: 'key', combo: 'cmd+shift+k' } },
  ] });
  const run = (textRaw) => post.process({ textRaw });
  const matched = await run('nội dung, MỞ  BẢNG LỆNH.');
  assert.equal(matched.text, 'nội dung');
  assert.deepEqual(matched.actions, ['key:cmd+shift+k']);
  for (const ordinary of ['mở bảng lệnh là một thao tác', 'nội dung mỡ báng lệnh', 'trích lời "mở bảng lệnh"']) {
    const r = await run(ordinary);
    assert.equal(r.text, ordinary);
    assert.deepEqual(r.actions, []);
  }
  settings.update({ actions_enabled: false });
  assert.deepEqual((await run('mở bảng lệnh')).actions, []);
});

test('thẻ tệp khớp trước devspeech ở Terminal, không chạy ngoài ngữ cảnh hoặc khi đã tắt', async (t) => {
  const { home, settings, post } = makePost(t);
  const root = join(home, 'mau');
  mkdirSync(join(root, 'src'), { recursive: true });
  writeFileSync(join(root, 'src', 'AppController.swift'), '');
  settings.update({ file_tag_roots: [root] });
  const textRaw = 'mở app controller chấm swift';
  const run = () => post.process({ mode: 'auto', app: TERMINAL, textRaw });
  const until = performance.now() + 2500;
  let result;
  do {
    result = await run();
    if (result.applied.some(({ type }) => type === 'file_tag')) break;
    await delay(10);
  } while (performance.now() < until);
  assert.equal(result.text, 'Mở @src/AppController.swift');
  assert.ok(result.applied.some(({ type }) => type === 'file_tag'));
  assert.equal((await post.process({ app: 'com.apple.Notes', textRaw })).text, textRaw);
  settings.update({ file_tags: false });
  assert.equal((await run()).text, 'mở app controller.swift');
});

test('snippet nguyên văn bỏ qua số và hook; tắt number_format giữ cách đọc ở câu không có snippet', async (t) => {
  const { settings, snippets, post } = makePost(t);
  const literal = '  hai mươi lăm\nkhông thay tôi  ';
  snippets.replaceAll([{ trigger: 'chữ ký', text: literal }]);
  settings.update({ hook_enabled: true });
  const r = await post.process({ textRaw: 'chữ ký', mode: 'tidy' });
  assert.equal(r.text, literal);
  assert.equal(r.hook, undefined);
  settings.update({ hook_enabled: false, number_format: false });
  assert.equal((await post.process({ textRaw: 'có hai mươi lăm mục' })).text, 'có hai mươi lăm mục');
});
