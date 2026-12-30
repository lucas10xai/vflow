import { createReadStream } from 'node:fs';
import { readFile } from 'node:fs/promises';
import { isAbsolute, join } from 'node:path';
import { createInterface } from 'node:readline';
import { runConvert } from '../convert.js';
import { MEETING_ID_RE } from '../meeting/index.js';
import { fold } from '../post/text.js';

const MODERN = '2026-07-28';
const LEGACY = ['2025-11-25', '2025-06-18', '2025-03-26', '2024-11-05'];
const VERSIONS = [MODERN, ...LEGACY];
const VERSION_META = 'io.modelcontextprotocol/protocolVersion';
const CLIENT_INFO_META = 'io.modelcontextprotocol/clientInfo';
const CLIENT_CAPS_META = 'io.modelcontextprotocol/clientCapabilities';
const isRecord = (v) => v !== null && typeof v === 'object' && !Array.isArray(v);
const textField = (maxLength) => ({ type: 'string', minLength: 1, maxLength });
const limitField = { type: 'integer', minimum: 1, maximum: 100, default: 20 };
const schema = (properties = {}, required = []) => ({ type: 'object', properties, required, additionalProperties: false });
const tool = (name, description, inputSchema, readOnly = true) => ({
  name, description, inputSchema,
  annotations: { readOnlyHint: readOnly, destructiveHint: false, idempotentHint: readOnly, openWorldHint: false },
});
const filesField = { type: 'array', minItems: 1, maxItems: 100, items: textField(4096), description: 'Đường dẫn tuyệt đối.' };
const tools = [
  tool('search_history', 'Tìm văn bản đọc chính tả trong lịch sử cục bộ; mới nhất trước.', schema({ query: textField(256), limit: limitField }, ['query'])),
  tool('get_recent_dictations', 'Đọc các mục đọc chính tả gần nhất đã lưu trên máy.', schema({ limit: limitField })),
  tool('add_dictionary_term', 'Thêm thuật ngữ và các cách nói vào từ điển, không ghi đè mục đã có.', schema({ term: textField(100), spoken: { type: 'array', minItems: 1, maxItems: 20, items: textField(100) } }, ['term', 'spoken']), false),
  tool('list_dictionary', 'Liệt kê từ điển vflow đang dùng.', schema()),
  tool('list_meetings', 'Liệt kê các cuộc họp cục bộ.', schema()),
  tool('get_meeting', 'Đọc bản chép lời và tóm tắt đã lưu của một cuộc họp.', schema({ id: { type: 'string', pattern: MEETING_ID_RE.source } }, ['id'])),
  tool('list_conversions', 'Liệt kê các bước đổi định dạng và xử lý hợp với các tệp này, dùng cho convert_files.', schema({ paths: filesField }, ['paths'])),
  tool('convert_files', 'Đổi định dạng, nén, cắt, gắn phụ đề, chép lời tệp ngay trên máy (riêng subtitleEnglish, subtitleChinese gửi lời thoại qua bộ dịch đang chọn); kết quả là tệp mới cạnh tệp gốc, không ghi đè. Các bước chạy lần lượt, ví dụ ["edge:1600","tool:stripMetadata","to:webp"].', schema({ paths: filesField, steps: { type: 'array', minItems: 1, maxItems: 20, items: textField(200) } }, ['paths', 'steps']), false),
];
const schemas = new Map(tools.map(({ name, inputSchema }) => [name, inputSchema]));

class RpcError extends Error {
  constructor(code, message, data) { super(message); this.code = code; this.data = data; }
}
const invalidParams = () => new RpcError(-32602, 'Tham số JSON-RPC không hợp lệ.');
const engineUnavailable = () => new Error('Engine vflow không chạy hoặc không kết nối được. Hãy mở vflow hoặc chạy vflow serve.');

function matches(value, spec) {
  if (spec.type === 'string') return typeof value === 'string' && value.trim().length >= (spec.minLength ?? 0) && value.length <= (spec.maxLength ?? Infinity) && (!spec.pattern || new RegExp(spec.pattern).test(value));
  if (spec.type === 'integer') return Number.isInteger(value) && value >= spec.minimum && value <= spec.maximum;
  if (spec.type === 'array') return Array.isArray(value) && value.length >= spec.minItems && value.length <= spec.maxItems && value.every((item) => matches(item, spec.items));
  return false;
}

function toolArgs(name, args) {
  const definition = schemas.get(name);
  if (!definition) throw new RpcError(-32602, 'Không có công cụ MCP này.');
  if (!isRecord(args) || definition.required.some((key) => !Object.hasOwn(args, key)) || Object.entries(args).some(([key, val]) => !Object.hasOwn(definition.properties, key) || !matches(val, definition.properties[key]))) throw invalidParams();
  return args;
}

/** Tiến trình MCP không biết thư mục làm việc của người gọi, nên đường dẫn tương đối là mơ hồ. */
function absolute(paths) {
  const relative = paths.find((path) => !isAbsolute(path));
  if (relative !== undefined) throw new Error(`Cần đường dẫn tuyệt đối: ${relative}`);
  return paths;
}

async function history(home, { query, limit = limitField.default }, signal) {
  const needle = query ? fold(query.trim()) : null;
  const file = createReadStream(join(home, 'history.jsonl'), { signal });
  const lines = createInterface({ input: file, crlfDelay: Infinity });
  const matches = [];
  try {
    for await (const line of lines) {
      let item;
      try { item = JSON.parse(line); } catch { continue; }
      if (typeof item?.text !== 'string' || typeof item?.id !== 'string') continue;
      const time = Date.parse(item.at);
      if (!Number.isFinite(time) || (matches.length === limit && time < matches.at(-1).time)) continue;
      if (needle && !fold(item.text).includes(needle) && !(typeof item.text_raw === 'string' && fold(item.text_raw).includes(needle))) continue;
      let lo = 0;
      let hi = matches.length;
      while (lo < hi) {
        const mid = (lo + hi) >>> 1;
        if (matches[mid].time > time) lo = mid + 1;
        else hi = mid;
      }
      matches.splice(lo, 0, { time, item });
      if (matches.length > limit) matches.pop();
    }
  } catch (error) {
    if (error.code !== 'ENOENT') throw new Error('Không đọc được tệp lịch sử vflow.');
  } finally {
    lines.close();
    file.destroy();
  }
  return { entries: matches.map(({ item }) => item) };
}

function engineRequest(home, port) {
  return async function request(path, signal, body) {
    let token;
    try { token = (await readFile(join(home, 'token'), 'utf8')).trim(); }
    catch (error) {
      if (error.code === 'ENOENT') throw engineUnavailable();
      throw new Error('Không đọc được token engine vflow.');
    }
    if (!/^[0-9a-f]{64}$/.test(token)) throw new Error('Token engine vflow không đúng định dạng.');
    let response;
    try {
      response = await fetch(`http://127.0.0.1:${port}${path}`, {
        headers: { authorization: `Bearer ${token}`, ...(body ? { 'content-type': 'application/json' } : {}) },
        ...(body ? { method: 'POST', body: JSON.stringify(body) } : {}),
        redirect: 'error', signal: AbortSignal.any([signal, AbortSignal.timeout(4000)]),
      });
    } catch { throw engineUnavailable(); }
    const reply = await response.json().catch(() => null);
    if (!response.ok || !reply) {
      if (response.status === 401) throw new Error('Engine vflow từ chối token. Hãy kiểm tra VFLOW_HOME và VFLOW_PORT.');
      throw new Error(reply?.error?.message ?? `Engine vflow trả lỗi HTTP ${response.status}.`);
    }
    return reply;
  };
}

/** Máy chủ MCP stdio dual-era, không khởi động engine và không sinh token. */
export async function serveMcp({ home, port, version, input = process.stdin, output = process.stdout }) {
  const request = engineRequest(home, port);
  const info = { name: 'vflow', version };
  const capabilities = { tools: {} };
  const pending = new Map();
  let legacy;
  const send = (message) => new Promise((resolve, reject) => output.write(JSON.stringify({ jsonrpc: '2.0', ...message }) + '\n', (err) => err ? reject(err) : resolve()));
  const fail = (id, code, message, data) => send({ id, error: { code, message, ...(data === undefined ? {} : { data }) } });

  async function call(name, args, signal) {
    switch (name) {
      case 'search_history':
      case 'get_recent_dictations':
        // Lịch sử do client lưu; vẫn xác nhận đang nối đúng engine trước khi đọc.
        await request('/v1/settings', signal);
        return history(home, args, signal);
      case 'add_dictionary_term': return request('/v1/dictionary', signal, args);
      case 'list_dictionary': return request('/v1/dictionary', signal);
      case 'list_meetings': return request('/v1/meetings', signal);
      case 'get_meeting': return request(`/v1/meetings/${args.id}`, signal);
      case 'list_conversions': return (await runConvert({ paths: absolute(args.paths), list: true, signal })).report;
      case 'convert_files': return (await runConvert({ paths: absolute(args.paths), steps: args.steps, signal })).report;
    }
  }

  async function dispatch(msg, signal) {
    const { method, params = {} } = msg;
    if (!isRecord(params)) throw invalidParams();
    if (method === 'initialize') {
      if (legacy || typeof params.protocolVersion !== 'string' || !isRecord(params.clientInfo) || !isRecord(params.capabilities)) {
        throw new RpcError(-32602, 'Không thương lượng được phiên MCP legacy.', { supported: LEGACY });
      }
      // Khách legacy không biết metadata theo từng yêu cầu; chỉ thương lượng các bản có handshake.
      legacy = LEGACY.includes(params.protocolVersion) ? params.protocolVersion : LEGACY[0];
      return { protocolVersion: legacy, serverInfo: info, capabilities };
    }
    const meta = params._meta;
    const requested = meta?.[VERSION_META];
    const modern = requested !== undefined || (!legacy && method === 'server/discover');
    if (modern) {
      if (typeof requested !== 'string') throw invalidParams();
      if (requested !== MODERN) throw new RpcError(-32022, 'Phiên bản MCP không được hỗ trợ cho yêu cầu này.', { supported: VERSIONS, requested });
      if ((meta[CLIENT_INFO_META] !== undefined && !isRecord(meta[CLIENT_INFO_META])) || !isRecord(meta[CLIENT_CAPS_META])) throw invalidParams();
    } else if (!legacy) {
      throw new RpcError(-32602, 'Cần initialize hoặc metadata MCP trước khi gọi công cụ.');
    }
    const complete = modern ? { resultType: 'complete', _meta: { 'io.modelcontextprotocol/serverInfo': info } } : {};
    const cache = modern ? { ttlMs: 300_000, cacheScope: 'private' } : {};
    if (method === 'server/discover' && modern) return { ...complete, ...cache, supportedVersions: VERSIONS, capabilities };
    if (method === 'ping') return complete;
    if (method === 'tools/list') {
      if (params.cursor !== undefined) throw invalidParams();
      return { ...complete, ...cache, tools };
    }
    if (method !== 'tools/call') throw new RpcError(-32601, 'Không có phương thức MCP này.');
    const { name, arguments: raw = {} } = params;
    if (typeof name !== 'string') throw invalidParams();
    const args = toolArgs(name, raw);
    try {
      const result = await call(name, args, signal);
      return { ...complete, content: [{ type: 'text', text: JSON.stringify(result) }], ...(modern || legacy >= '2025-06-18' ? { structuredContent: result } : {}), isError: false };
    } catch (error) {
      return { ...complete, content: [{ type: 'text', text: error.message }], isError: true };
    }
  }

  const lines = createInterface({ input, crlfDelay: Infinity });
  const jobs = new Set();
  let outputError;
  for await (const line of lines) {
    if (outputError) break;
    let msg;
    try { msg = JSON.parse(line); }
    catch { await fail(null, -32700, 'Không đọc được JSON.'); continue; }
    const id = msg?.id;
    if (!isRecord(msg) || msg.jsonrpc !== '2.0' || typeof msg.method !== 'string' || (id !== undefined && typeof id !== 'string' && !Number.isInteger(id))) {
      await fail(null, -32600, 'Yêu cầu JSON-RPC không hợp lệ.');
      continue;
    }
    if (id === undefined) {
      if (msg.method === 'notifications/cancelled') pending.get(msg.params?.requestId)?.abort();
      continue;
    }
    if (pending.has(id)) { await fail(id, -32600, 'Id yêu cầu JSON-RPC đang được sử dụng.'); continue; }
    const controller = new AbortController();
    pending.set(id, controller);
    const job = dispatch(msg, controller.signal).then(
      (result) => { if (!controller.signal.aborted) return send({ id, result }); },
      (error) => { if (!controller.signal.aborted) return error instanceof RpcError ? fail(id, error.code, error.message, error.data) : fail(id, -32603, 'Lỗi nội bộ MCP.'); },
    ).catch((err) => { outputError = err; lines.close(); }).finally(() => { pending.delete(id); jobs.delete(job); });
    jobs.add(job);
  }
  await Promise.all(jobs);
  if (outputError && outputError.code !== 'EPIPE') throw outputError;
}
