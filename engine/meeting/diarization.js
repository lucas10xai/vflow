import { createHash } from 'node:crypto';
import { createReadStream, createWriteStream } from 'node:fs';
import { lstat, mkdir, mkdtemp, rename, rm, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { execFile } from 'node:child_process';
import { promisify } from 'node:util';
import { Readable, Transform } from 'node:stream';
import { pipeline } from 'node:stream/promises';
import { Worker } from 'node:worker_threads';

const release = 'https://github.com/k2-fsa/sherpa-onnx/releases/download/';
const archiveRoot = 'sherpa-onnx-pyannote-segmentation-3-0';
const SPECS = [
  {
    name: 'Pyannote segmentation 3.0 (int8)', file: 'segmentation.onnx', license: 'MIT',
    source: 'https://huggingface.co/pyannote/segmentation-3.0',
    url: `${release}speaker-segmentation-models/${archiveRoot}.tar.bz2`, maxBytes: 6958444,
    archiveSha: '24615ee884c897d9d2ba09bb4d30da6bb1b15e685065962db5b02e76e4996488',
    sha256: 'd582f4b4c6b48205de7e0643c57df0df5615a3c176189be3fc461e9d18827b5d',
  },
  {
    name: '3D-Speaker ERes2Net base', file: 'embedding.onnx', license: 'Apache-2.0',
    source: 'https://modelscope.cn/models/iic/speech_eres2net_base_sv_zh-cn_3dspeaker_16k',
    url: `${release}speaker-recongition-models/3dspeaker_speech_eres2net_base_sv_zh-cn_3dspeaker_16k.onnx`, maxBytes: 39593762,
    sha256: 'f1ee61be04000b50392a63442e5dd9feaea7e81dddd494d3647cf1c3d88a1498',
  },
];
const MODELS = SPECS.map(({ name, license, source, sha256 }) => ({ name, license, source, sha256 }));
const tar = promisify(execFile);
const licenseSha = '14d7016ad68e7394d6e6b78d96cc2ae431c905287b89674cfdf021e79e62b8ba';
const embeddingLicense = {
  url: 'https://www.apache.org/licenses/LICENSE-2.0.txt', maxBytes: 12000,
  sha256: 'cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30',
};

function modelError(code, message) { return Object.assign(new Error(message), { code }); }
const integrityError = () => modelError('model_unavailable', 'Tệp model tách người nói không khớp SHA-256.');

async function checked(path, expected) {
  const hash = createHash('sha256');
  for await (const chunk of createReadStream(path)) hash.update(chunk);
  return hash.digest('hex') === expected;
}

async function download(fetchImpl, spec, file, signal) {
  const response = await fetchImpl(spec.url, { signal });
  if (!response.ok || !response.body) {
    await response.body?.cancel();
    throw modelError('model_unavailable', `Không tải được model hoặc giấy phép (HTTP ${response.status}).`);
  }
  const hash = createHash('sha256');
  let bytes = 0;
  const verify = new Transform({
    transform(chunk, _encoding, cb) {
      bytes += chunk.length;
      if (bytes > spec.maxBytes) return cb(integrityError());
      hash.update(chunk);
      cb(null, chunk);
    },
  });
  await pipeline(Readable.fromWeb(response.body), verify, createWriteStream(file, { flags: 'wx', mode: 0o600 }), { signal });
  if (hash.digest('hex') !== (spec.archiveSha ?? spec.sha256)) throw integrityError();
}

export function createDiarization({ home, fetchImpl = fetch }) {
  const parent = join(home, 'models');
  const dir = join(parent, 'diarization');
  let pullInProgress;

  async function paths() {
    const files = SPECS.map(({ file }) => join(dir, file));
    for (const file of files) {
      const stat = await lstat(file).catch((error) => { if (error.code !== 'ENOENT') throw error; });
      if (!stat?.isFile()) return null;
    }
    return files;
  }

  async function status() {
    return { installed: Boolean(await paths()), pulling: Boolean(pullInProgress), models: MODELS };
  }

  async function install(signal) {
    const existing = await paths();
    if (existing) {
      const expected = [...SPECS.map(({ sha256 }) => sha256), licenseSha, embeddingLicense.sha256];
      const files = [...existing, join(dir, 'LICENSE-pyannote.txt'), join(dir, 'LICENSE-3D-Speaker.txt')];
      const valid = await Promise.all(files.map((file, i) => checked(file, expected[i]).catch((error) => {
        if (error.code === 'ENOENT') return false;
        throw error;
      })));
      if (valid.every(Boolean)) return;
    }
    await mkdir(parent, { recursive: true, mode: 0o700 });
    const stage = await mkdtemp(join(parent, '.diarization-'));
    try {
      const archive = join(stage, 'archive.tar.bz2');
      await download(fetchImpl, SPECS[0], archive, signal);
      for (const [member, name, sha] of [['model.int8.onnx', SPECS[0].file, SPECS[0].sha256], ['LICENSE', 'LICENSE-pyannote.txt', licenseSha]]) {
        // Chỉ lấy hai thành viên đã biết từ kho đã kiểm băm; không giải nén đường dẫn từ tar.
        const { stdout } = await tar('tar', ['-xOjf', archive, `${archiveRoot}/${member}`], { encoding: 'buffer', maxBuffer: 2 * 1024 * 1024, signal });
        if (createHash('sha256').update(stdout).digest('hex') !== sha) throw integrityError();
        await writeFile(join(stage, name), stdout, { mode: 0o600, flag: 'wx' });
      }
      await rm(archive);
      await download(fetchImpl, SPECS[1], join(stage, SPECS[1].file), signal);
      await download(fetchImpl, embeddingLicense, join(stage, 'LICENSE-3D-Speaker.txt'), signal);
      await writeFile(join(stage, 'manifest.json'), JSON.stringify({ models: MODELS }, null, 2) + '\n', { mode: 0o600, flag: 'wx' });
      signal.throwIfAborted();
      await rm(dir, { recursive: true, force: true });
      await rename(stage, dir);
    } finally {
      await rm(stage, { recursive: true, force: true });
    }
  }

  return {
    status,
    async pull(signal) {
      if (pullInProgress) throw modelError('busy', 'Đang tải model tách người nói.');
      const deadline = AbortSignal.timeout(600_000);
      pullInProgress = install(signal ? AbortSignal.any([signal, deadline]) : deadline);
      try { await pullInProgress; }
      catch (error) {
        if (deadline.aborted) throw modelError('timeout', 'Tải model tách người nói quá thời gian.');
        if (error.code || signal?.aborted) throw error;
        throw modelError('model_unavailable', 'Không tải được model tách người nói.');
      } finally { pullInProgress = undefined; }
      return status();
    },
    async open() {
      const files = await paths();
      if (!files) return null;
      for (const [i, file] of files.entries()) if (!await checked(file, SPECS[i].sha256)) throw integrityError();
      const worker = new Worker(new URL('./diarization-worker.js', import.meta.url), { workerData: files });
      let pending;
      let failure;
      const fail = () => {
        failure = modelError('model_unavailable', 'Bộ tách người nói không chạy được.');
        pending?.reject(failure);
        pending = undefined;
      };
      worker.on('error', fail);
      worker.on('exit', fail);
      worker.on('message', (value) => {
        pending?.resolve(value);
        pending = undefined;
      });
      return {
        process(samples) {
          if (failure) return Promise.reject(failure);
          // Worker chạy native đồng bộ; không chặn HTTP/dictation. Chuyển quyền sở hữu bản sao nhỏ.
          const copy = samples.slice();
          return new Promise((resolve, reject) => {
            pending = { resolve, reject };
            worker.postMessage(copy, [copy.buffer]);
          });
        },
        close: () => worker.terminate(),
      };
    },
  };
}
