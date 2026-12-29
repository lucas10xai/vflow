import assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import { createHash } from 'node:crypto';
import { once } from 'node:events';
import { mkdir, mkdtemp, readFile, readdir, rm, symlink, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import test from 'node:test';
import { callLlm } from '../post/llm.js';
import { runCommand } from '../post/command.js';
import { rewriteEmail } from '../post/rewrite.js';
import { tidyText } from '../post/tidy.js';
import { translateText } from '../post/translate.js';
import { createLocalLlm } from './index.js';

const LOCAL = { llm_provider: 'local', cloud_llm: false, llm_model: 'model-cloud' };
const REMOTE = { url: 'https://cloud.invalid/v1', key_file: '/khong-ton-tai', model: 'remote', timeout_ms: 2000 };
const MODEL = 'qwen-fixture';
const GUARD = { min_token_overlap: 0.7, min_length_ratio: 0.4, max_length_ratio: 2 };
const MODEL_BYTES = Buffer.from('gguf-fixture');
const request = (content) => [{ role: 'user', content }];
const pin = (url, bytes) => ({ url, size_bytes: bytes.length, sha256: createHash('sha256').update(bytes).digest('hex') });

async function fixture(t, { hub, escapingSymlink = false, unhealthy = false, ...overrides } = {}) {
  const home = await mkdtemp(join(tmpdir(), 'vflow-llm-test-'));
  let localLlm;
  t.after(async () => {
    await localLlm?.stop();
    await rm(home, { force: true, recursive: true });
  });
  const src = join(home, 'fixture');
  await mkdir(src);
  await writeFile(join(src, 'llama-server'), `#!${process.execPath}
const http = require('node:http');
const arg = (name) => process.argv[process.argv.indexOf(name) + 1];
const model = arg('--alias');
const apiKey = process.env.LLAMA_API_KEY;
if (!apiKey) process.exit(12);
const server = http.createServer(async (req, res) => {
  function json(value, status = 200) {
    res.writeHead(status, { 'content-type': 'application/json' });
    res.end(JSON.stringify(value));
  }
  if (req.url === '/health') return ${unhealthy} ? json({ status: 'loading' }, 503) : json({ status: 'ok' });
  if (req.headers.authorization !== 'Bearer ' + apiKey) return json({ error: 'unauthorized' }, 401);
  if (req.url === '/v1/models') return json({ data: [{ id: model }] });
  if (req.url === '/hold') { res.write('ready'); return; }
  if (req.url !== '/v1/chat/completions') return json({}, 404);
  let input = '';
  for await (const chunk of req) input += chunk;
  const body = JSON.parse(input);
  if (body.model !== model) return json({}, 400);
  const msg = body.messages.at(-1).content;
  if (msg === 'mất tiến trình') { res.destroy(); process.exit(65); }
  let content = msg;
  if (msg === 'chốt mười việc') content = 'Chốt 99 việc.';
  if (msg === '<text>\\nxin chào mọi người\\n</text>') content = 'Hello, everyone.';
  if (msg === 'Lệnh: viết câu ngắn') content = 'Câu ngắn.';
  json({ choices: [{ message: { content } }] });
});
server.listen(Number(arg('--port')), arg('--host'));
`, { mode: 0o700 });
  if (escapingSymlink) await symlink(home, join(src, 'outside.dylib'));
  const runtimeFile = join(home, 'fixture.tar.gz');
  execFileSync('/usr/bin/tar', ['-czf', runtimeFile, '-C', src, '.']);
  const archiveBytes = await readFile(runtimeFile);
  const runtime = { tag: 'llama-fixture', ...pin('https://runtime.invalid/llama.tar.gz', archiveBytes) };
  const model = {
    id: MODEL, title: 'Model thử', license: 'Apache-2.0', estimated_ram_bytes: 100,
    ...pin('https://models.invalid/model.gguf', MODEL_BYTES),
  };
  const downloads = [];
  const fetchImpl = async (url, opts) => {
    if (new URL(url).hostname === '127.0.0.1') return fetch(url, opts);
    downloads.push(url);
    const bytes = url === runtime.url ? archiveBytes : url === model.url ? MODEL_BYTES : null;
    assert.ok(bytes, 'Phải từ chối URL ngoài danh mục (không thử gọi mạng thật).');
    return hub ? hub(url, opts, bytes) : new Response(bytes);
  };
  const options = { home, runtime, models: [model], platform: 'darwin', arch: 'arm64', startupMs: 4000, ...overrides };
  localLlm = createLocalLlm({ ...options, fetchImpl });
  return { localLlm, fetchImpl, downloads, home, runtime, model, options };
}

async function until(fn) {
  const signal = AbortSignal.timeout(3000);
  while (!await fn()) await delay(20, undefined, { signal });
}

async function noWorkFiles(home) {
  const files = await readdir(join(home, 'llm'));
  assert.equal(files.some((name) => name.startsWith('.pull-') || name.startsWith('.run-')), false);
}

test('chưa tải không tạo kết nối; Command Mode giữ mã local_llm_missing', async (t) => {
  const f = await fixture(t);
  assert.equal((await f.localLlm.status()).models[0].installed, false);
  assert.deepEqual(await callLlm({ messages: request('văn bản mẫu'), settings: LOCAL, rewrite: REMOTE, ...f }), {
    text: null, error: 'local_llm_missing',
  });
  await assert.rejects(runCommand({ instruction: 'viết câu ngắn', settings: LOCAL, ...f }), { code: 'local_llm_missing' });
  assert.deepEqual(f.downloads, []);
});

test('model bị đánh dấu không hợp với dịch: từ chối trước khi nạp, việc khác vẫn chạy', async (t) => {
  const f = await fixture(t);
  await f.localLlm.pull(MODEL);
  const limited = createLocalLlm({ ...f.options, models: [{ ...f.model, unsuitable: ['translate'] }], fetchImpl: f.fetchImpl });
  t.after(() => limited.stop());
  const args = { settings: LOCAL, rewrite: REMOTE, localLlm: limited, fetchImpl: f.fetchImpl };
  assert.deepEqual(await translateText({ text: 'xin chào mọi người', target: 'en', formality: 'neutral', ...args }), {
    text: null, error: 'local_llm_unsuitable',
  });
  assert.equal((await limited.status()).running_model, null);
  assert.equal((await callLlm({ messages: request('văn bản mẫu'), ...args })).text, 'văn bản mẫu');
});

test('sai SHA-256 dù đúng số byte không xuất bản model hay gói chạy', async (t) => {
  const f = await fixture(t, { hub: (_url, _opts, bytes) => {
    if (bytes !== MODEL_BYTES) return new Response(bytes);
    const altered = Buffer.from(bytes);
    altered[0] ^= 1;
    return new Response(altered);
  } });
  await assert.rejects(f.localLlm.pull(MODEL), { code: 'local_llm_integrity' });
  const status = await f.localLlm.status();
  assert.equal(status.models[0].installed, false);
  assert.equal(status.runtime_installed, false);
  await noWorkFiles(f.home);
});

test('huỷ tải GGUF đang truyền: bỏ staging và tải lại được', async (t) => {
  let notify;
  const streaming = new Promise((resolve) => { notify = resolve; });
  let cancelled = false, first = true;
  const f = await fixture(t, { hub: (_url, _opts, bytes) => {
    if (bytes !== MODEL_BYTES || !first) return new Response(bytes);
    first = false;
    return new Response(new ReadableStream({
      start(controller) { controller.enqueue(bytes.subarray(0, 2)); },
      pull() { notify(); },
      cancel() { cancelled = true; },
    }));
  } });
  const ctrl = new AbortController();
  const pull = f.localLlm.pull(MODEL, { signal: ctrl.signal });
  await streaming;
  assert.equal((await f.localLlm.status()).pulling_model, MODEL);
  ctrl.abort();
  await assert.rejects(pull, { name: 'AbortError' });
  assert.equal(cancelled, true);
  await noWorkFiles(f.home);
  const progress = [];
  const installed = await f.localLlm.pull(MODEL, { onProgress: (done, total) => progress.push([done, total]) });
  assert.equal(installed.models[0].installed, true);
  assert.equal(installed.pulling_model, null);
  const total = f.runtime.size_bytes + f.model.size_bytes;
  assert.deepEqual(progress.at(-1), [total, total]);
});

test('khởi động đồng thời dùng chung đúng một phiên và chịu được một lượt chờ bị huỷ', async (t) => {
  const controller = new AbortController();
  const f = await fixture(t);
  await f.localLlm.pull(MODEL);
  const localLlm = createLocalLlm({ ...f.options, fetchImpl: async (url, opts) => {
    const res = await f.fetchImpl(url, opts);
    if (url.endsWith('/health') && res.ok) controller.abort();
    return res;
  } });
  t.after(() => localLlm.stop());
  const aborted = assert.rejects(localLlm.endpoint({ signal: controller.signal }), { name: 'AbortError' });
  const [a, b] = await Promise.all([localLlm.endpoint(), localLlm.endpoint()]);
  await aborted;
  assert.deepEqual(a, b);
  assert.equal(new URL(a.url).hostname, '127.0.0.1');
  assert.equal((await fetch(`${a.url}/models`)).status, 401);
  assert.equal((await localLlm.status()).running_model, MODEL);
  assert.deepEqual(f.downloads, [f.runtime.url, f.model.url]);
});

test('cloud_llm=false vẫn xử lý bốn chế độ local; guard vẫn chặn thêm số', async (t) => {
  const f = await fixture(t);
  await f.localLlm.pull(MODEL);
  const opts = { ...f, settings: LOCAL, rewrite: REMOTE };
  assert.deepEqual(await rewriteEmail({ ...opts, text: 'Bản ghi mẫu.' }), { text: 'Bản ghi mẫu.', error: null });
  assert.deepEqual(await tidyText({ ...opts, text: 'chốt mười việc', guard: GUARD }), { text: null, error: 'guard_rejected' });
  assert.deepEqual(await translateText({ ...opts, text: 'xin chào mọi người', target: 'en', formality: 'neutral' }), {
    text: 'Hello, everyone.', error: null,
  });
  assert.equal((await runCommand({ ...opts, instruction: 'viết câu ngắn' })).text, 'Câu ngắn.');
  assert.deepEqual(await callLlm({ localLlm: f.localLlm, settings: LOCAL, messages: request('Qua HTTP trực tiếp.') }), {
    text: 'Qua HTTP trực tiếp.', error: null,
  });
  assert.deepEqual(f.downloads, [f.runtime.url, f.model.url]);
});

test('LLM chết khi sinh chữ không rơi ra ngoài, lần sau dùng tiến trình và khoá mới', async (t) => {
  const f = await fixture(t);
  await f.localLlm.pull(MODEL);
  const previous = await f.localLlm.endpoint();
  const opts = { ...f, settings: LOCAL, rewrite: REMOTE };
  assert.deepEqual(await callLlm({ ...opts, messages: request('mất tiến trình') }), { text: null, error: 'network' });
  await until(async () => (await f.localLlm.status()).running_model === null);
  const restarted = await f.localLlm.endpoint();
  assert.notEqual(restarted.key, previous.key);
  assert.deepEqual(await callLlm({ ...opts, messages: request('Lời mới.') }), { text: 'Lời mới.', error: null });
  assert.deepEqual(f.downloads, [f.runtime.url, f.model.url]);
  const status = await f.localLlm.remove(MODEL);
  assert.equal(status.models[0].installed, false);
  assert.equal(status.running_model, null);
  await assert.rejects(f.localLlm.endpoint(), { code: 'local_llm_missing' });
  await noWorkFiles(f.home);
});

test('hạn sinh chữ chỉ bắt đầu sau khi đã nạp; huỷ ngoài chặn cả lượt nạp', async () => {
  const opts = {
    settings: { ...LOCAL, llm_timeout_ms: 10 },
    messages: request('Mẫu.'),
    localLlm: { endpoint: async ({ signal }) => {
      await delay(50, undefined, { signal });
      return { url: 'http://127.0.0.1:1/v1', model: MODEL, key: 'khoa-gia' };
    } },
    fetchImpl: async (_url, { signal }) => {
      signal.throwIfAborted();
      return Response.json({ choices: [{ message: { content: 'Mẫu.' } }] });
    },
  };
  assert.deepEqual(await callLlm(opts), { text: 'Mẫu.', error: null });
  const signal = AbortSignal.timeout(10);
  assert.deepEqual(await callLlm({ ...opts, signal }), { text: null, error: 'timeout' });
});

test('hạn nạp lạnh độc lập với hạn sinh chữ và dọn tiến trình chưa sẵn sàng', async (t) => {
  const f = await fixture(t, { unhealthy: true, startupMs: 250 });
  await f.localLlm.pull(MODEL);
  assert.deepEqual(await callLlm({ ...f, settings: { ...LOCAL, llm_timeout_ms: 5 }, messages: request('Mẫu.') }), { text: null, error: 'timeout' });
  assert.equal((await f.localLlm.status()).running_model, null);
  await f.localLlm.stop();
  await noWorkFiles(f.home);
});

test('chỉ đếm thời gian rảnh sau khi phía gọi nhả lượt xử lý', async (t) => {
  const f = await fixture(t, { idleMs: 60 });
  await f.localLlm.pull(MODEL);
  const controller = new AbortController();
  await f.localLlm.endpoint({ signal: controller.signal, keepAlive: true });
  await delay(120);
  assert.equal((await f.localLlm.status()).running_model, MODEL);
  controller.abort();
  await until(async () => (await f.localLlm.status()).running_model === null);
  await f.localLlm.stop();
  await noWorkFiles(f.home);
});

test('không dùng GGUF bị sửa sau khi tải dù kích thước giữ nguyên', async (t) => {
  const f = await fixture(t);
  await f.localLlm.pull(MODEL);
  await writeFile(join(f.home, 'llm', `${MODEL}.gguf`), Buffer.alloc(MODEL_BYTES.length));
  await assert.rejects(f.localLlm.endpoint(), { code: 'local_llm_missing' });
  assert.equal((await f.localLlm.status()).models[0].installed, false);
  await noWorkFiles(f.home);
});
 
test('không chạy gói chứa symlink trỏ ra ngoài thư mục giải nén', async (t) => {
  const f = await fixture(t, { escapingSymlink: true });
  await f.localLlm.pull(MODEL);
  await assert.rejects(f.localLlm.endpoint(), { code: 'local_llm_integrity' });
  await noWorkFiles(f.home);
});

test('watchdog dừng llama-server giả khi engine bị SIGKILL', { timeout: 6000 }, async (t) => {
  const f = await fixture(t);
  await f.localLlm.pull(MODEL);
  const child = spawn(process.execPath, ['--input-type=module', '-e', `
    import { createLocalLlm } from ${JSON.stringify(new URL('./index.js', import.meta.url).href)};
    const manager = createLocalLlm(${JSON.stringify(f.options)});
    process.on('disconnect', () => {});
    process.send(await manager.endpoint());
  `], {
    stdio: ['ignore', 'ignore', 'ignore', 'ipc'],
    env: { ...process.env, NODE_USE_ENV_PROXY: '1', NO_PROXY: '', HTTP_PROXY: 'http://127.0.0.1:2' },
  });
  t.after(() => { child.kill(); });
  const [{ url, key }] = await once(child, 'message');
  const signal = AbortSignal.timeout(5000);
  const response = await fetch(new URL('/hold', url), { headers: { authorization: `Bearer ${key}` }, signal });
  const reader = response.body.getReader();
  assert.equal(Buffer.from((await reader.read()).value).toString(), 'ready');
  const death = once(child, 'exit');
  child.kill('SIGKILL');
  assert.deepEqual(await death, [null, 'SIGKILL']);
  await assert.rejects(reader.read(), { name: 'TypeError' });
  await until(async () => !(await readdir(join(f.home, 'llm'))).some((name) => name.startsWith('.run-')));
});
