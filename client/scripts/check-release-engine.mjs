// Kiểm CLI/MCP và addon trong app đã giải nén. Không mở app, chạy engine HTTP hay tải model.
import assert from 'node:assert/strict';
import { spawn, execFileSync } from 'node:child_process';
import { once } from 'node:events';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { createInterface } from 'node:readline';

assert(process.argv[2], 'Dùng: node client/scripts/check-release-engine.mjs <VFlow.app>');
const engine = resolve(process.argv[2], 'Contents/Resources/engine');
const cli = join(engine, 'bin/vflow');
const node = join(engine, 'node/bin/node');
const home = mkdtempSync(join(tmpdir(), 'vflow-release-check-'));
const env = { ...process.env, HOME: home, VFLOW_HOME: home, VFLOW_PORT: '53611' };
async function checkMcp(check) {
  const child = spawn(cli, ['mcp'], { cwd: home, env, stdio: ['pipe', 'pipe', 'inherit'], signal: AbortSignal.timeout(5000) });
  const lines = createInterface({ input: child.stdout, crlfDelay: Infinity });
  const replies = lines[Symbol.asyncIterator]();
  const exited = once(child, 'close');
  function send(method, { id, params } = {}) {
    child.stdin.write(JSON.stringify({ jsonrpc: '2.0', id, method, params }) + '\n');
  }
  async function response(id) {
    const next = await replies.next();
    assert(!next.done, `MCP đóng stdout trước phản hồi ${id}`);
    const reply = JSON.parse(next.value);
    assert.equal(reply.jsonrpc, '2.0');
    assert.equal(reply.id, id);
    assert(!('error' in reply), `MCP báo lỗi cho yêu cầu ${id}`);
    assert(reply.result, `MCP không có result cho yêu cầu ${id}`);
    return reply.result;
  }
  try {
    const [, [code, signal]] = await Promise.all([(async () => {
      await check({ send, response });
      child.stdin.end();
      assert((await replies.next()).done, 'MCP ghi thêm dữ liệu không mong đợi vào stdout');
    })(), exited]);
    assert.equal(signal, null);
    assert.equal(code, 0);
  } finally {
    lines.close();
    child.kill();
    await exited.catch(() => {});
  }
}

try {
  // require nạp addon và dylib thật, để phát hiện lỗi Library Validation mà codesign không thấy.
  execFileSync(node, ['-e', "require('sherpa-onnx-node')"], { cwd: engine, env, timeout: 5000 });
  execFileSync(cli, ['--help'], { cwd: home, env, timeout: 5000 });

  const clientInfo = { name: 'vflow-ci', version: '1.0.0' };
  await checkMcp(async ({ send, response }) => {
    const protocolVersion = '2024-11-05';
    send('initialize', { id: 1, params: { protocolVersion, capabilities: {}, clientInfo } });
    const initialized = await response(1);
    assert.equal(initialized.protocolVersion, protocolVersion);
    assert.equal(initialized.serverInfo?.name, 'vflow');
    send('notifications/initialized');
    send('tools/list', { id: 2 });
    const { tools } = await response(2);
    assert(Array.isArray(tools) && tools.length > 0, 'MCP không liệt kê công cụ');
  });

  await checkMcp(async ({ send, response }) => {
    const protocolVersion = '2026-07-28';
    const id = 'discover-1';
    send('server/discover', { id, params: { _meta: {
      'io.modelcontextprotocol/protocolVersion': protocolVersion,
      'io.modelcontextprotocol/clientInfo': clientInfo,
      'io.modelcontextprotocol/clientCapabilities': {},
    } } });
    const discovered = await response(id);
    assert.equal(discovered.resultType, 'complete');
    const { supportedVersions, capabilities, ttlMs, cacheScope } = discovered;
    assert(Array.isArray(supportedVersions) && supportedVersions.every((version) => typeof version === 'string')
      && supportedVersions.includes(protocolVersion), 'MCP không công bố hỗ trợ 2026-07-28');
    assert(capabilities?.tools && typeof capabilities.tools === 'object' && !Array.isArray(capabilities.tools));
    const serverInfo = discovered._meta?.['io.modelcontextprotocol/serverInfo'];
    assert.equal(serverInfo?.name, 'vflow');
    assert(typeof serverInfo.version === 'string' && serverInfo.version.length > 0);
    assert(Number.isInteger(ttlMs) && ttlMs >= 0);
    assert.equal(cacheScope, 'private');
  });
} finally {
  rmSync(home, { recursive: true, force: true });
}
console.log('CLI đóng gói, addon sherpa và MCP stdio: OK');
