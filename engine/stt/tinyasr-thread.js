/** Luồng phụ của `tinyasr.js`: chạy phần việc được chia của từng bước, ngủ hẳn khi không có việc. */
import { writeSync } from 'node:fs';
import { parentPort, workerData } from 'node:worker_threads';
import { STEP, runShare } from './tinyasr.js';

const { module, memory, ctl, stackTop, tls, spin } = workerData;
const x = /** @type {any} */ (new WebAssembly.Instance(module, { env: {
  memory, now: () => performance.now() / 1000, parallel_for: () => { throw new Error('bước song song lồng nhau'); },
} }).exports);
// Mỗi luồng cần ngăn xếp và vùng nhớ luồng riêng trong bộ nhớ dùng chung.
x.__stack_pointer.value = stackTop;
x.__wasm_init_tls(tls);
parentPort?.postMessage('ready');

for (let seen = 0; ;) {
  for (let k = 0; Atomics.load(ctl, STEP.generation) === seen; k++) {
    if (k > spin) Atomics.wait(ctl, STEP.generation, seen);
  }
  seen = Atomics.load(ctl, STEP.generation);
  try {
    runShare(ctl, x.tinyasr_web_task);
  } catch (err) {
    // Luồng chính đang chặn chờ luồng này nên không nhận được sự kiện lỗi: để nó treo thì mọi câu sau cũng treo.
    // Kết thúc cả tiến trình con, `isolated.js` báo `worker_exited` và lượt sau tự nạp lại.
    writeSync(2, `TinyASR: ${err}\n`);
    process.kill(process.pid, 'SIGKILL');
  }
  Atomics.add(ctl, STEP.done, 1);
  Atomics.notify(ctl, STEP.done);
}
