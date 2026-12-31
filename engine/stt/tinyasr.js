/**
 * TinyASR (Telegram, Apache-2.0) chạy bằng bản WebAssembly do tác giả dựng, gọi qua C API của nó (`include/tinyasr.h`).
 * sherpa-onnx đang dùng chưa đọc được model này. WASM là một tệp tải kèm model và kiểm sha256 như trọng số, nên gói app
 * không phải mang thêm nhị phân. Mọi lời gọi là ĐỒNG BỘ: chỉ dùng trong tiến trình con của `isolated.js`.
 */
import fsp from 'node:fs/promises';
import { gunzipSync } from 'node:zlib';
import { TARGET_RATE } from './audio.js';
import { once } from 'node:events';
import { Worker } from 'node:worker_threads';

const ERR_BYTES = 512;

/**
 * Khoảng lặng chèn trước câu. Người dùng nhấn phím là nói ngay; thiếu khoảng lặng này TinyASR bỏ mất vài từ mở câu
 * (7/40 câu chen tiếng Anh khi không đệm, 2/40 với 0,5 s, 0/40 với 0,8 s).
 */
const LEAD_SECONDS = 0.8;
/** Điểm cộng cho từ trong từ điển. Từ 3 trở lên model bắt đầu chèn từ không ai nói. */
const TERM_SCORE = 2;
/** Đưa âm thanh vào từng khúc: thư viện chỉ giữ cửa sổ vài giây, nên tệp dài không làm phình bộ nhớ. */
const PUSH_SAMPLES = 10 * TARGET_RATE;

/** Vị trí các ô trong khối điều khiển dùng chung giữa luồng chính và các luồng phụ. */
export const STEP = { generation: 0, count: 1, next: 2, done: 3, task: 4, context: 5 };
const STACK_BYTES = 1 << 20;
/** Số vòng quay chờ trước khi ngủ: các bước nối nhau rất sát, ngủ rồi gọi dậy từng bước thì chậm hơn. */
const SPIN = 2000;

/** Nhận lần lượt từng phần việc của bước hiện tại cho tới khi hết. @param {Int32Array} ctl @param {Function} runTask */
export function runShare(ctl, runTask) {
  const count = ctl[STEP.count];
  for (let i = Atomics.add(ctl, STEP.next, 1); i < count; i = Atomics.add(ctl, STEP.next, 1)) {
    runTask(ctl[STEP.task], ctl[STEP.context], i);
  }
}

/**
 * @param {{ asr: string, vad: string, wasm: string }} files `asr`, `vad` là tệp gzip.
 * @param {{ threads: number }} opts
 */
export async function loadTinyAsr({ asr, vad, wasm }, { threads }) {
  const [asrGz, vadGz, code] = await Promise.all([asr, vad, wasm].map((f) => fsp.readFile(f)));
  const module = await WebAssembly.compile(code);
  // Giới hạn phải khớp với bản dựng: 64 MiB lúc đầu, tối đa 1 GiB.
  const memory = new WebAssembly.Memory({ initial: 1024, maximum: 16_384, shared: true });
  const ctl = new Int32Array(new SharedArrayBuffer(Int32Array.BYTES_PER_ELEMENT * Object.keys(STEP).length));
  const helpers = threads - 1;
  const x = /** @type {any} */ ((await WebAssembly.instantiate(module, { env: {
    memory, now: () => performance.now() / 1000,
    /** Trả về khi MỌI luồng phụ đã báo xong, nên không luồng nào còn đọc `context` của bước cũ. */
    parallel_for(/** @type {number} */ count, /** @type {number} */ task, /** @type {number} */ context) {
      ctl[STEP.count] = count;
      ctl[STEP.task] = task;
      ctl[STEP.context] = context;
      Atomics.store(ctl, STEP.next, 0);
      Atomics.store(ctl, STEP.done, 0);
      Atomics.add(ctl, STEP.generation, 1);
      Atomics.notify(ctl, STEP.generation);
      runShare(ctl, x.tinyasr_web_task);
      for (let k = 0, done; (done = Atomics.load(ctl, STEP.done)) < helpers; k++) {
        if (k > SPIN) Atomics.wait(ctl, STEP.done, done, 1);
      }
    },
  } })).exports);

  /** Chép byte vào bộ nhớ WASM. Lấy lại `memory.buffer` mỗi lần: cấp phát có thể làm bộ nhớ nở và bỏ buffer cũ. */
  function put(/** @type {Uint8Array} */ bytes) {
    const ptr = x.tinyasr_alloc(bytes.length);
    if (!ptr) throw new Error('hết bộ nhớ WASM');
    new Uint8Array(memory.buffer, ptr, bytes.length).set(bytes);
    return { ptr, free: () => x.tinyasr_dealloc(ptr, bytes.length) };
  }
  const cString = (/** @type {string} */ s) => put(Buffer.from(`${s}\0`, 'utf8'));
  function readString(/** @type {number} */ ptr) {
    const heap = new Uint8Array(memory.buffer);
    return Buffer.from(heap.subarray(ptr, heap.indexOf(0, ptr))).toString('utf8');
  }
  /** Gọi hàm trả con trỏ kèm vùng ghi lỗi; con trỏ rỗng ⇒ ném lỗi của thư viện. */
  function create(/** @type {(err: number) => number} */ call) {
    const err = put(new Uint8Array(ERR_BYTES));
    try {
      const ptr = call(err.ptr);
      if (!ptr) throw new Error(readString(err.ptr) || 'TinyASR từ chối dữ liệu');
      return ptr;
    } finally { err.free(); }
  }

  const asrBytes = gunzipSync(asrGz);
  const vadBytes = gunzipSync(vadGz);
  const a = put(asrBytes);
  const v = put(vadBytes);
  let models;
  try {
    models = create((err) => x.tinyasr_load(a.ptr, asrBytes.length, v.ptr, vadBytes.length, err, ERR_BYTES));
  } finally { a.free(); v.free(); }

  if (helpers > 0) {
    // Đợi đủ luồng rồi mới chia việc: luồng chính đứng chờ từng luồng phụ, thiếu một luồng là treo.
    await Promise.all(Array.from({ length: helpers }, async () => {
      const worker = new Worker(new URL('./tinyasr-thread.js', import.meta.url), { workerData: {
        module, memory, ctl, spin: SPIN,
        stackTop: x.tinyasr_alloc(STACK_BYTES) + STACK_BYTES, tls: x.tinyasr_alloc(x.__tls_size.value),
      } });
      await once(worker, 'message');
      worker.unref();
    }));
    x.tinyasr_set_parallel_for(models, x.tinyasr_web_parallel_for(), 0, threads);
  }

  return {
    /**
     * @param {Float32Array} samples 16 kHz mono
     * @param {{ language: string, terms?: string[] }} opts `terms`: từ nên nghe ra khi âm thanh gần giống.
     */
    transcribe(samples, { language, terms = [] }) {
      const lang = cString(language);
      let file;
      try { file = create((err) => x.tinyasr_file_new(models, lang.ptr, 0, err, ERR_BYTES)); } finally { lang.free(); }
      try {
        if (terms.length > 0) {
          const text = cString(terms.join('\n'));
          x.tinyasr_file_set_context(file, 0, text.ptr, 0, TERM_SCORE);
          text.free();
        }
        let out = '';
        const push = (/** @type {Float32Array} */ chunk) => {
          const pcm = put(new Uint8Array(chunk.buffer, chunk.byteOffset, chunk.byteLength));
          x.tinyasr_file_push(file, pcm.ptr, chunk.length);
          pcm.free();
        };
        const drain = () => {
          for (let p = x.tinyasr_file_next(file); p; p = x.tinyasr_file_next(file)) {
            for (const { text, join } of JSON.parse(readString(p))) out += (join ? '' : ' ') + text;
          }
        };
        push(new Float32Array(LEAD_SECONDS * TARGET_RATE));
        for (let i = 0; i < samples.length; i += PUSH_SAMPLES) {
          push(samples.subarray(i, i + PUSH_SAMPLES));
          drain();
        }
        x.tinyasr_file_finish(file);
        drain();
        return out.trim();
      } finally { x.tinyasr_file_free(file); }
    },
  };
}
