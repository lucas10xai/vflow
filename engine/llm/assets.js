import { execFile } from 'node:child_process';
import { createHash } from 'node:crypto';
import { constants, createReadStream, createWriteStream } from 'node:fs';
import { lstat, readdir, realpath } from 'node:fs/promises';
import { join, sep } from 'node:path';
import { Readable, Transform } from 'node:stream';
import { pipeline } from 'node:stream/promises';
import { promisify } from 'node:util';

const exec = promisify(execFile);
const PROGRESS_STEP = 4 * 1024 ** 2;

export class LocalLlmError extends Error {
  /** @param {string} code @param {string} message */
  constructor(code, message) {
    super(message);
    this.code = code;
  }
}

/** @param {string} file @param {number} size */
export async function hasAsset(file, size) {
  const stat = await lstat(file).catch((err) => {
    if (err.code !== 'ENOENT') throw err;
  });
  return stat?.isFile() === true && stat.size === size;
}

/** @param {string} file @param {import('./registry.js').Asset} asset @param {AbortSignal} signal */
export async function verifyAsset(file, asset, signal) {
  signal.throwIfAborted();
  if (!await hasAsset(file, asset.size_bytes)) return false;
  const hash = createHash('sha256');
  await pipeline(createReadStream(file, { flags: constants.O_RDONLY | constants.O_NOFOLLOW }), hash, { signal });
  return hash.digest('hex') === asset.sha256;
}

/**
 * Giới hạn theo số byte upstream đã ghim; không giữ gói hay GGUF trong RAM.
 * @param {string} file @param {import('./registry.js').Asset} asset
 * @param {{fetchImpl:typeof fetch,signal:AbortSignal,report:(done:number)=>void}} opts
 */
export async function downloadAsset(file, asset, { fetchImpl, signal, report }) {
  const hash = createHash('sha256');
  let bytes = 0, reported = 0;
  try {
    signal.throwIfAborted();
    const res = await fetchImpl(asset.url, { signal, redirect: 'follow' });
    if (!res.ok || !res.body) {
      await res.body?.cancel();
      throw new LocalLlmError('local_llm_download', `Không tải được gói LLM (HTTP ${res.status}).`);
    }
    const meter = new Transform({
      transform(chunk, _encoding, cb) {
        bytes += chunk.length;
        if (bytes > asset.size_bytes) return cb(new LocalLlmError('local_llm_integrity', 'Gói LLM vượt kích thước đã ghim.'));
        hash.update(chunk);
        if (bytes - reported >= PROGRESS_STEP && bytes < asset.size_bytes) {
          reported = bytes;
          try {
            report(bytes);
          } catch (err) {
            return cb(err);
          }
        }
        cb(null, chunk);
      },
    });
    await pipeline(Readable.fromWeb(res.body), meter, createWriteStream(file, { flags: 'wx', mode: 0o600 }), { signal });
    if (bytes !== asset.size_bytes || hash.digest('hex') !== asset.sha256) {
      throw new LocalLlmError('local_llm_integrity', 'Sai kích thước hoặc SHA-256 của gói LLM; đã huỷ cài đặt.');
    }
    report(bytes);
  } catch (err) {
    signal.throwIfAborted();
    if (err instanceof LocalLlmError) throw err;
    throw new LocalLlmError('local_llm_download', 'Không ghi được gói LLM. Kiểm tra mạng và dung lượng đĩa rồi thử lại.');
  }
}

/**
 * Chỉ gọi sau khi xác minh digest archive. Không dùng -P: tar hệ thống không cho
 * ghi xuyên symlink/đường dẫn cha. Kiểm thêm tên trước và đích symlink sau giải nén.
 * @param {string} archive @param {string} dir @param {AbortSignal} signal
 */
export async function extractRuntime(archive, dir, signal) {
  const opts = { signal, env: { LC_ALL: 'C' } };
  const { stdout } = await exec('/usr/bin/tar', ['-tf', archive], opts);
  for (const name of stdout.trimEnd().split('\n')) {
    if (name.startsWith('/') || name.includes('\\') || name.split('/').includes('..')) {
      throw new LocalLlmError('local_llm_integrity', 'Gói llama.cpp chứa đường dẫn không an toàn.');
    }
  }
  await exec('/usr/bin/tar', ['--no-same-owner', '--no-same-permissions', '--no-acls', '--no-xattrs', '-xf', archive, '-C', dir], opts);
  const root = await realpath(dir);
  let server;
  async function walk(folder) {
    signal.throwIfAborted();
    for (const ent of await readdir(folder, { withFileTypes: true })) {
      const file = join(folder, ent.name);
      if (ent.isDirectory()) await walk(file);
      else if (ent.isSymbolicLink()) {
        const dest = await realpath(file);
        if (!dest.startsWith(root + sep)) throw new LocalLlmError('local_llm_integrity', 'Liên kết trong gói llama.cpp trỏ ra ngoài thư mục cài đặt.');
      } else if (!ent.isFile()) {
        throw new LocalLlmError('local_llm_integrity', 'Gói llama.cpp chứa kiểu tệp không được hỗ trợ.');
      } else if (ent.name === 'llama-server') {
        if (server) throw new LocalLlmError('local_llm_integrity', 'Gói llama.cpp có nhiều hơn một llama-server.');
        server = file;
      }
    }
  }
  await walk(root);
  if (!server) throw new LocalLlmError('local_llm_integrity', 'Gói llama.cpp thiếu llama-server.');
  return server;
}
