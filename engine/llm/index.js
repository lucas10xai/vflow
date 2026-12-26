import { spawn } from 'node:child_process';
import { randomBytes } from 'node:crypto';
import { mkdir, mkdtemp, readdir, rename, rm } from 'node:fs/promises';
import { createServer } from 'node:net';
import { join } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';
import { downloadAsset, extractRuntime, hasAsset, LocalLlmError, verifyAsset } from './assets.js';
import { fetchLoopback } from './loopback.js';
import { MODELS, RUNTIME } from './registry.js';

const WATCHDOG = fileURLToPath(new URL('./watchdog.js', import.meta.url));
const HOST = '127.0.0.1';
const IDLE_MS = 5 * 60_000;
const STARTUP_MS = 90_000;
const missing = () => new LocalLlmError('local_llm_missing', 'Chưa tải đủ gói LLM trong máy hoặc tệp đã hỏng. Hãy tải lại trong Cài đặt.');
const unsuitable = () => new LocalLlmError('local_llm_unsuitable', 'Model LLM trong máy đang chọn không đủ tốt cho việc này. Hãy chọn Qwen3 4B hoặc máy chủ đã cấu hình.');
const startupFailed = () => new LocalLlmError('local_llm_startup', 'Không khởi động được llama-server.');
const busy = () => new LocalLlmError('local_llm_busy', 'Đang tải hoặc xoá gói LLM trong máy.');

/** @typedef {{id:string,title:string,license:string,size_bytes:number,estimated_ram_bytes:number,installed:boolean}} ModelStatus */
/** @typedef {{models:ModelStatus[],runtime_installed:boolean,running_model:string|null,pulling_model:string|null}} Status */
/** @typedef {{url:string,model:string,key:string}} Endpoint */
/** @typedef {{model:import('./registry.js').Model, controller:AbortController, waiters:number, users:number,
 * ready:boolean, exited:boolean, idle?:ReturnType<typeof setTimeout>, child?:import('node:child_process').ChildProcess,
 * closed?:Promise<void>, start?:Promise<Endpoint>}} Run */

async function reservePort() {
  const listener = createServer();
  await new Promise((resolve, reject) => {
    listener.once('error', reject);
    listener.listen(0, HOST, resolve);
  });
  const { port } = /** @type {import('node:net').AddressInfo} */ (listener.address());
  await new Promise((resolve) => listener.close(resolve));
  return port;
}

/** Chỉ hủy lượt chờ này, không hủy tác vụ đang phục vụ người gọi khác. */
async function waitFor(promise, signal) {
  if (!signal) return promise;
  signal.throwIfAborted();
  let cancel;
  try {
    return await Promise.race([promise, new Promise((_, reject) => {
      cancel = () => reject(signal.reason);
      signal.addEventListener('abort', cancel, { once: true });
    })]);
  } finally {
    signal.removeEventListener('abort', cancel);
  }
}

/**
 * Vòng đời llama-server riêng cho một engine. Chỉ pull() được phép tải Internet.
 * @param {{home:string,log?:(entry:{event:string,error:string})=>void,getModel?:()=>string|null,
 * models?:import('./registry.js').Model[],runtime?:typeof RUNTIME,fetchImpl?:typeof fetch,
 * startupMs?:number,idleMs?:number,platform?:string,arch?:string}} opts
 */
export function createLocalLlm({
  home, log = () => {}, getModel = () => null, models = MODELS, runtime = RUNTIME,
  fetchImpl, startupMs = STARTUP_MS, idleMs = IDLE_MS, platform = process.platform, arch = process.arch,
}) {
  const fetchLocal = fetchImpl ?? fetchLoopback;
  const root = join(home, 'llm');
  const archive = join(root, `${runtime.tag}.tar.gz`);
  const modelFile = (id) => join(root, `${id}.gguf`);
  const findModel = (id) => models.find((item) => item.id === id);
  const invalidFiles = new Set();
  const isInstalled = (file, bytes) => !invalidFiles.has(file) && hasAsset(file, bytes);
  async function verifyInstalled(file, asset, signal) {
    const valid = await verifyAsset(file, asset, signal);
    if (valid) invalidFiles.delete(file);
    else invalidFiles.add(file);
    return valid;
  }
  const checkPlatform = () => {
    if (platform !== 'darwin' || arch !== 'arm64') {
      throw new LocalLlmError('unsupported_platform', 'LLM trong máy cần macOS trên Apple Silicon.');
    }
  };
  /** @type {Run|null} */
  let active = null;
  /** @type {Promise<void>|null} */
  let disposing = null;
  /** @type {{id:string,controller:AbortController,job?:Promise<void>}|null} */
  let pulling = null;
  let removing = null;

  /** @returns {Promise<Status>} */
  async function status() {
    const [runtime_installed, catalog] = await Promise.all([
      isInstalled(archive, runtime.size_bytes),
      Promise.all(models.map(async ({ id, title, license, size_bytes, estimated_ram_bytes }) => ({
        id, title, license, size_bytes, estimated_ram_bytes, installed: await isInstalled(modelFile(id), size_bytes),
      }))),
    ]);
    return {
      models: catalog, runtime_installed,
      running_model: active?.ready && !active.exited ? active.model.id : null,
      pulling_model: pulling?.id ?? null,
    };
  }

  /** Chỉ dọn thư mục giao dịch từ lần engine chết đột ngột, không đụng phiên đang chạy. */
  async function cleanAbandonedWork() {
    for (const name of await readdir(root)) {
      const match = /^\.(?:pull|run)-(\d+)-[A-Za-z0-9]+$/.exec(name);
      if (!match) continue;
      try {
        process.kill(Number(match[1]), 0);
      } catch (err) {
        if (err.code === 'ESRCH') await rm(join(root, name), { force: true, recursive: true });
      }
    }
  }

  /** @param {string} id @param {{onProgress?:(done:number,total:number)=>void,signal?:AbortSignal}} opts */
  async function pull(id, { onProgress, signal } = {}) {
    const model = findModel(id);
    if (!model) throw new LocalLlmError('bad_request', 'Không có model LLM này.');
    checkPlatform();
    if (pulling || removing) throw busy();
    signal?.throwIfAborted();
    const controller = new AbortController();
    const combined = signal ? AbortSignal.any([signal, controller.signal]) : controller.signal;
    const job = install(model, combined, onProgress);
    pulling = { id, controller, job };
    try {
      await job;
    } finally {
      pulling = null;
    }
    return status();
  }

  async function install(model, signal, onProgress) {
    let work;
    try {
      await mkdir(root, { mode: 0o700, recursive: true });
      await cleanAbandonedWork();
      /** @type {[string, import('./registry.js').Asset][]} */
      const files = [[archive, runtime], [modelFile(model.id), model]];
      const pending = [];
      for (const [file, asset] of files) {
        if (!await verifyInstalled(file, asset, signal)) pending.push([file, asset]);
      }
      const total = pending.reduce((sum, [, asset]) => sum + asset.size_bytes, 0);
      onProgress?.(0, total);
      signal.throwIfAborted();
      if (pending.length === 0) return;
      work = await mkdtemp(join(root, `.pull-${process.pid}-`));
      let completed = 0;
      for (const [idx, [, asset]] of pending.entries()) {
        const report = (done) => onProgress?.(completed + done, total);
        await downloadAsset(join(work, String(idx)), asset, { fetchImpl: fetchImpl ?? fetch, signal, report });
        completed += asset.size_bytes;
      }
      signal.throwIfAborted();
      for (const [idx, [file]] of pending.entries()) {
        await rename(join(work, String(idx)), file);
        invalidFiles.delete(file);
      }
    } catch (err) {
      signal.throwIfAborted();
      if (err instanceof LocalLlmError) throw err;
      throw new LocalLlmError('local_llm_download', 'Không cài được gói LLM. Kiểm tra quyền ghi và dung lượng đĩa rồi thử lại.');
    } finally {
      if (work) await rm(work, { force: true, recursive: true });
    }
  }

  /** @param {Run} run */
  function terminate(run) {
    if (run.child && !run.exited) {
      // Chờ watchdog dọn xong ngay cả khi máy chủ HTTP của engine đã đóng.
      run.child.ref();
      if (run.child.connected) run.child.disconnect();
    }
    return run.closed;
  }

  /** @param {Run} run */
  function retire(run) {
    active = null;
    clearTimeout(run.idle);
    run.controller.abort(startupFailed());
    disposing = (async () => {
      await run.start.catch(() => {});
      await terminate(run);
    })().finally(() => { disposing = null; });
    return disposing;
  }

  /** @param {Run} run @param {string} stage @param {string} binary @param {string[]} args @param {string} key */
  function launch(run, stage, binary, args, key) {
    // Không thừa kế LLAMA_ARG_*, proxy, cấu hình từ shell hay khoá đám mây.
    const child = spawn(process.execPath, [WATCHDOG, stage, binary, ...args], {
      env: { PATH: '/usr/bin:/bin', HOME: stage, TMPDIR: stage, LLAMA_API_KEY: key },
      stdio: ['ignore', 'ignore', 'ignore', 'ipc'],
    });
    run.child = child;
    run.closed = new Promise((resolve) => {
      const onExit = () => {
        run.exited = true;
        if (active === run && run.ready) void retire(run);
        resolve();
      };
      child.once('exit', onExit);
      child.on('error', () => { if (!child.pid) onExit(); });
    });
    child.unref();
    child.channel?.unref();
  }

  /** Chỉ tin cổng sẵn sàng nếu đúng model trả lời bằng khoá mới tạo cho phiên này. */
  async function waitUntilReady(run, url, key, signal) {
    while (!run.exited) {
      signal.throwIfAborted();
      const options = {
        signal: AbortSignal.any([signal, AbortSignal.timeout(1000)]), redirect: /** @type {const} */ ('error'),
      };
      try {
        const health = await fetchLocal(`${url}/health`, options);
        if (health.ok && (await health.json()).status === 'ok') {
          const unauthorized = await fetchLocal(`${url}/v1/models`, options);
          await unauthorized.body?.cancel();
          if (unauthorized.status === 401) {
            const list = await fetchLocal(`${url}/v1/models`, { ...options, headers: { authorization: `Bearer ${key}` } });
            if (list.ok && (await list.json()).data?.some((item) => item.id === run.model.id) && !run.exited) return;
            await list.body?.cancel().catch(() => {});
          }
        } else {
          await health.body?.cancel().catch(() => {});
        }
      } catch {
        // Chưa mở cổng, đang nạp model, hoặc phản hồi không đúng. Giới hạn bởi signal.
      }
      await delay(100, undefined, { signal });
    }
    throw startupFailed();
  }

  /** @param {Run} run @returns {Promise<Endpoint>} */
  async function start(run) {
    const deadline = AbortSignal.timeout(startupMs);
    const signal = AbortSignal.any([run.controller.signal, deadline]);
    let stage;
    try {
      checkPlatform();
      const file = modelFile(run.model.id);
      // Gói nhỏ được lưu nguyên trạng: băm và giải nén lại mỗi lần chạy, không tin dylib đã bung từ phiên cũ.
      if (!await verifyInstalled(archive, runtime, signal) || !await verifyInstalled(file, run.model, signal)) throw missing();
      stage = await mkdtemp(join(root, `.run-${process.pid}-`));
      const binary = await extractRuntime(archive, stage, signal);
      const url = `http://${HOST}:${await reservePort()}`;
      const key = randomBytes(32).toString('hex');
      signal.throwIfAborted();
      launch(run, stage, binary, [
        '--host', HOST, '--port', new URL(url).port, '--alias', run.model.id, '--model', file,
        '--ctx-size', '8192', '--parallel', '1', '--reasoning', 'off', '--chat-template-kwargs', '{"enable_thinking":false}',
        '--no-webui', '--log-disable',
      ], key);
      await waitUntilReady(run, url, key, signal);
      signal.throwIfAborted();
      run.ready = true;
      armIdle(run);
      return { url: `${url}/v1`, model: run.model.id, key };
    } catch (err) {
      await terminate(run);
      if (stage) await rm(stage, { force: true, recursive: true });
      if (deadline.aborted) throw new LocalLlmError('timeout', 'Nạp LLM trong máy quá thời gian.');
      run.controller.signal.throwIfAborted();
      if (err instanceof LocalLlmError) throw err;
      log({ event: 'local_llm_startup_failed', error: 'local_llm_startup' });
      throw startupFailed();
    }
  }

  /** @param {Run} run */
  function armIdle(run) {
    if (active !== run || run.users > 0) return;
    run.idle = setTimeout(() => { if (active === run) void retire(run); }, idleMs);
    run.idle.unref();
  }

  /**
   * keepAlive dành cho client LLM: client hủy signal sau khi đọc xong phản hồi
   * để thời gian rảnh bắt đầu từ lúc xử lý xong, không phải từ lúc lấy endpoint.
   * task: việc cần làm; model được đánh dấu `unsuitable` cho việc đó bị từ chối TRƯỚC khi nạp.
   * @param {{signal?:AbortSignal,keepAlive?:boolean,task?:string}} opts @returns {Promise<Endpoint>}
   */
  async function endpoint({ signal, keepAlive = false, task } = {}) {
    signal?.throwIfAborted();
    const unfit = (/** @type {Model|undefined} */ item) => task !== undefined && item?.unsuitable?.includes(task) === true;
    const id = getModel();
    let model = id == null ? active?.model : findModel(id);
    if (id == null && (!model || unfit(model))) {
      for (const item of models) {
        if (unfit(item) || !await isInstalled(modelFile(item.id), item.size_bytes)) continue;
        model = item;
        break;
      }
    }
    if (!model) {
      const installed = task !== undefined && id == null
        && (await Promise.all(models.map((item) => isInstalled(modelFile(item.id), item.size_bytes)))).some(Boolean);
      throw installed ? unsuitable() : missing();
    }
    if (unfit(model)) throw unsuitable();
    for (;;) {
      signal?.throwIfAborted();
      if (removing === model.id) throw missing();
      if (disposing) {
        await waitFor(disposing, signal);
      } else if (active && (active.model.id !== model.id || active.exited)) {
        await waitFor(retire(active), signal);
      } else {
        break;
      }
    }
    if (!active) {
      active = { model, controller: new AbortController(), waiters: 0, users: 0, ready: false, exited: false };
      active.start = start(active);
    }
    const run = active;
    run.waiters++;
    try {
      const target = await waitFor(run.start, signal);
      if (active !== run || run.exited) throw startupFailed();
      clearTimeout(run.idle);
      if (keepAlive && signal && !signal.aborted) {
        run.users++;
        signal.addEventListener('abort', () => {
          if (--run.users === 0) armIdle(run);
        }, { once: true });
      }
      armIdle(run);
      return target;
    } finally {
      if (--run.waiters === 0 && active === run && !run.ready) void retire(run);
    }
  }

  /** @param {string} id */
  async function remove(id) {
    if (!findModel(id)) throw new LocalLlmError('bad_request', 'Không có model LLM này.');
    if (pulling || removing) throw busy();
    removing = id;
    try {
      if (active?.model.id === id) await retire(active);
      else if (disposing) await disposing;
      await rm(modelFile(id), { force: true });
    } finally {
      removing = null;
    }
    return status();
  }

  async function stop() {
    const pull = pulling;
    pull?.controller.abort();
    await Promise.all([active ? retire(active) : disposing, pull?.job.catch(() => {})]);
  }

  return { status, pull, remove, endpoint, stop };
}
