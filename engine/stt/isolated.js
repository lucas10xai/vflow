/**
 * Provider cục bộ chạy trong tiến trình con, cùng giao diện với `createLocalProvider` (trừ phiên streaming).
 * Bỏ tham chiếu recognizer trong tiến trình engine không trả RAM cho máy: handle native chờ GC, mà Node rảnh thì
 * không GC, và malloc giữ lại phần lớn sau đó. Kết thúc tiến trình con thì hệ điều hành thu hồi ngay toàn bộ.
 */
import { fork } from 'node:child_process';
import { SttError, modelUnavailable } from './errors.js';

const WORKER = new URL('./isolated-worker.js', import.meta.url);

/** @param {{ home: string, numThreads?: number, worker?: URL }} opts `worker`: thay tiến trình con trong test. */
export function createIsolatedProvider({ home, numThreads, worker = WORKER }) {
  /** @type {import('node:child_process').ChildProcess|null} */ let child = null;
  /** @type {Map<number, { resolve: (v: any) => void, reject: (e: Error) => void }>} */ let pending = new Map();
  let seq = 0;
  let loaded = false;

  /** @param {import('node:child_process').ChildProcess} proc */
  function release(proc) {
    proc.unref();
    proc.channel?.unref();
  }

  function stop() {
    const old = child;
    child = null;
    loaded = false;
    old?.kill();
  }

  function start() {
    const proc = fork(worker, [home, ...(numThreads ? [String(numThreads)] : [])], {
      execArgv: [], serialization: 'advanced', stdio: ['ignore', 'ignore', 'inherit', 'ipc'],
    });
    const waiting = new Map();
    child = proc;
    pending = waiting;
    const lost = (/** @type {string} */ detail) => {
      if (child === proc) { child = null; loaded = false; }
      for (const { reject } of waiting.values()) reject(modelUnavailable('worker_exited', `Tiến trình nhận dạng dừng đột ngột (${detail}).`));
      waiting.clear();
    };
    proc.on('error', (err) => lost(err.message));
    proc.on('exit', (code, signal) => lost(signal ?? `mã ${code}`));
    proc.on('message', (/** @type {any} */ { seq: id, value, error }) => {
      const call = waiting.get(id);
      waiting.delete(id);
      if (waiting.size === 0) release(proc);
      if (error) call?.reject(new SttError(error.code, error.message, { reason: error.reason }));
      else call?.resolve(value);
    });
    // Chỉ giữ engine sống khi còn lượt đang chờ; engine thoát thì kênh IPC đóng và tiến trình con tự thoát.
    release(proc);
  }

  /** @param {string} call @param {object} input @returns {Promise<any>} */
  function request(call, input) {
    if (!child) return Promise.reject(modelUnavailable('not_loaded', 'Chưa tải model (gọi loadModel trước).'));
    const proc = child;
    const waiting = pending;
    const id = ++seq;
    return new Promise((resolve, reject) => {
      waiting.set(id, { resolve, reject });
      // Giữ cả tiến trình lẫn kênh: con chết thì kênh đóng trước, còn sự kiện 'exit' mới báo lỗi cho lượt đang chờ.
      proc.ref();
      proc.channel?.ref();
      proc.send({ seq: id, call, input }, (err) => {
        if (err && waiting.delete(id)) reject(modelUnavailable('worker_exited', `Không gửi được cho tiến trình nhận dạng: ${err.message}`));
      });
    });
  }

  return {
    kind: 'local',
    get loaded() { return loaded; },
    unload: stop,
    /** @param {string} id @param {{ language?: string }} [opts] */
    async loadModel(id, { language } = {}) {
      if (!child) start();
      const proc = child;
      try {
        const result = await request('load', { id, language });
        loaded = child === proc;
        return result;
      } catch (err) {
        if (child === proc) stop();
        throw err;
      }
    },
    /** @param {string} language @returns {Promise<boolean>} `true` nếu phải nạp lại cho ngôn ngữ này */
    warmLanguage: (language) => request('warmLanguage', { language }),
    /** @param {{ pcm: Int16Array|Float32Array, sampleRate: number, language?: string, terms?: string[] }} input */
    transcribe: ({ pcm, sampleRate, language, terms }) => request('transcribe', { pcm, sampleRate, language, terms }),
  };
}
