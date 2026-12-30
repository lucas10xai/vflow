import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createInterface } from 'node:readline';
import { fileURLToPath } from 'node:url';
import { createServer, listen } from '../server/index.js';
import { ensureToken } from '../server/token.js';
import { createDictionary } from '../post/dictionary.js';

const cli = fileURLToPath(new URL('../../bin/vflow.js', import.meta.url));
const init = (version) => ({ protocolVersion: version, clientInfo: { name: 'fixture', version: '1' }, capabilities: {} });
const modern = (version = '2026-07-28') => ({ _meta: { 'io.modelcontextprotocol/protocolVersion': version, 'io.modelcontextprotocol/clientCapabilities': {} } });

async function stdio(t, home, port) {
  const child = spawn(process.execPath, [cli, 'mcp'], {
    cwd: home, stdio: ['pipe', 'pipe', 'pipe'], env: { ...process.env, VFLOW_HOME: home, VFLOW_PORT: String(port) },
  });
  const closed = once(child, 'close');
  t.after(async () => { if (child.exitCode === null) child.kill(); await closed; });
  const lines = createInterface({ input: child.stdout });
  let stderr = '';
  child.stderr.setEncoding('utf8').on('data', (chunk) => { stderr += chunk; });
  const responses = lines[Symbol.asyncIterator]();
  let id = 0;
  async function request(method, params = {}) {
    const expected = ++id;
    child.stdin.write(JSON.stringify({ jsonrpc: '2.0', id: expected, method, params }) + '\n');
    const { value } = await responses.next();
    assert.ok(value, `thiếu phản hồi: ${stderr}`);
    const message = JSON.parse(value);
    assert.equal(message.jsonrpc, '2.0');
    assert.equal(message.id, expected);
    return message;
  }
  return {
    request,
    async invalidJson() {
      child.stdin.write('{\n');
      const { value } = await responses.next();
      return JSON.parse(value);
    },
    async exit() {
      child.stdin.end();
      assert.deepEqual(await closed, [0, null]);
      assert.equal(stderr, '');
    },
  };
}

async function tempHome(t) {
  const home = await mkdtemp(join(tmpdir(), 'vflow-mcp-'));
  t.after(() => rm(home, { recursive: true, force: true }));
  return home;
}

test('MCP stdio hiện đại không cần engine; dò sai bản rồi dùng handshake cũ trong một tiến trình', { timeout: 6000 }, async (t) => {
  const client = await stdio(t, await tempHome(t), 27881);
  const unknown = await client.request('server/discover', modern('2000-01-01'));
  assert.equal(unknown.error.code, -32022);
  assert.ok(unknown.error.data.supported.includes('2026-07-28'));
  assert.equal((await client.request('tools/list')).error.code, -32602);
  const discovery = (await client.request('server/discover', modern())).result;
  assert.equal(discovery.resultType, 'complete');
  assert.equal(discovery.cacheScope, 'private');
  assert.ok(Number.isInteger(discovery.ttlMs));
  assert.equal(discovery._meta['io.modelcontextprotocol/serverInfo'].name, 'vflow');
  assert.deepEqual(discovery.capabilities.tools, {});
  assert.equal((await client.request('tools/list', modern())).result.tools.length, 8);
  const legacy = (await client.request('initialize', init('2024-11-05'))).result;
  assert.equal(legacy.protocolVersion, '2024-11-05');
  assert.equal(legacy.serverInfo.name, 'vflow');
  assert.equal((await client.request('tools/list')).result.resultType, undefined);
  const missing = (await client.request('tools/call', { name: 'list_meetings' })).result;
  assert.equal(missing.isError, true);
  assert.match(missing.content[0].text, /Engine vflow không chạy/);
  assert.equal((await client.request('unknown')).error.code, -32601);
  assert.equal((await client.invalidJson()).error.code, -32700);
  await client.exit();
});

test('MCP stdio đọc lịch sử và chỉ thêm từ chưa có qua HTTP engine', { timeout: 6000 }, async (t) => {
  const home = await tempHome(t);
  const { token } = await ensureToken(join(home, 'token'));
  const dictionaryPath = join(home, 'dictionary.json');
  await writeFile(dictionaryPath, '{"entries":[]}\n', { mode: 0o600 });
  const dictionary = createDictionary({ path: dictionaryPath });
  const server = createServer({ home, token, stt: {}, post: { dictionary } });
  const port = await listen(server, 0);
  t.after(() => new Promise((resolve) => server.close(resolve)));
  const client = await stdio(t, home, port);
  const invoke = async (name, args = {}) => (await client.request('tools/call', { ...modern(), name, arguments: args })).result;
  const empty = await invoke('get_recent_dictations');
  assert.deepEqual(empty.structuredContent, { entries: [] });
  const items = [
    { at: '2026-02-02T00:00:00Z', id: 'two', text: 'Cuộc họp nội bộ' },
    { at: '2026-02-01T00:00:00Z', id: 'one', text: 'Bản cũ', text_raw: 'Cuộc họp nhóm' },
  ];
  await writeFile(join(home, 'history.jsonl'), `${items.map((item) => JSON.stringify(item)).join('\n')}\ndòng lỗi\n`, { mode: 0o600 });
  assert.deepEqual((await invoke('search_history', { query: 'cuôc hop', limit: 2 })).structuredContent.entries, items);
  assert.deepEqual((await invoke('get_recent_dictations', { limit: 1 })).structuredContent.entries, [items[0]]);
  const term = 'MẫuVFlowMCP';
  const added = await invoke('add_dictionary_term', { term, spoken: ['mẫu vờ lâu'] });
  assert.equal(added.structuredContent.term, term);
  assert.equal((await invoke('add_dictionary_term', { term, spoken: ['ghi đè'] })).isError, true);
  const listed = (await invoke('list_dictionary')).structuredContent.entries.find((x) => x.term === term);
  assert.deepEqual(listed.spoken, ['mẫu vờ lâu']);
  assert.equal((await client.request('tools/call', { ...modern(), name: 'get_meeting', arguments: { id: '..' } })).error.code, -32602);
  await client.exit();
});
