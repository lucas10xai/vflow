import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { pathToFileURL } from 'node:url';
import { createIsolatedProvider } from './isolated.js';

const alive = (pid) => { try { process.kill(pid, 0); return true; } catch { return false; } };

async function untilGone(pid) {
  for (let i = 0; i < 200 && alive(pid); i++) await new Promise((r) => setTimeout(r, 25));
  return !alive(pid);
}

/** Tiến trình con giả: trả pid qua `text`, tự chết hoặc treo theo `sampleRate`. */
function fakeWorker(t) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'vflow-isolated-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const file = path.join(dir, 'worker.mjs');
  fs.writeFileSync(file, `
    process.on('disconnect', () => process.exit(0));
    process.on('message', ({ seq, call, input }) => {
      if (call === 'load' && input.id === 'hong') return process.send({ seq, error: { code: 'model_unavailable', reason: 'not_downloaded', message: 'chưa tải' } });
      if (input.sampleRate === 1) return process.exit(7);
      if (input.sampleRate === 2) return;
      process.send({ seq, value: call === 'transcribe' ? { text: String(process.pid), n: input.pcm.length } : { load_ms: 1 } });
    });`);
  return pathToFileURL(file);
}

test('model tách tiến trình: nhả là tiến trình con kết thúc, gọi lại thì nạp tiến trình mới', async (t) => {
  const p = createIsolatedProvider({ home: '/khong', worker: fakeWorker(t) });
  await p.loadModel('m');
  const first = await p.transcribe({ pcm: new Int16Array(3), sampleRate: 16000 });
  assert.deepEqual([p.loaded, first.n], [true, 3]);
  p.unload();
  assert.equal(p.loaded, false);
  assert.ok(await untilGone(Number(first.text)), 'RAM chỉ được trả khi tiến trình con thật sự thoát');
  await assert.rejects(p.transcribe({ pcm: new Int16Array(1), sampleRate: 16000 }), { reason: 'not_loaded' });
  await p.loadModel('m');
  assert.notEqual((await p.transcribe({ pcm: new Int16Array(1), sampleRate: 16000 })).text, first.text);
  p.unload();
});

test('model tách tiến trình: con chết giữa chừng ⇒ mọi lượt đang chờ báo lỗi rồi nạp lại được', async (t) => {
  const p = createIsolatedProvider({ home: '/khong', worker: fakeWorker(t) });
  await p.loadModel('m');
  const waiting = p.transcribe({ pcm: new Int16Array(1), sampleRate: 2 });
  const crashed = p.transcribe({ pcm: new Int16Array(1), sampleRate: 1 });
  await assert.rejects(waiting, { code: 'model_unavailable', reason: 'worker_exited' });
  await assert.rejects(crashed, { code: 'model_unavailable', reason: 'worker_exited' });
  assert.equal(p.loaded, false);
  await p.loadModel('m');
  assert.equal(p.loaded, true);
  p.unload();
});

test('model tách tiến trình: nạp hỏng giữ nguyên mã lỗi và không để lại tiến trình con', async (t) => {
  const p = createIsolatedProvider({ home: '/khong', worker: fakeWorker(t) });
  await assert.rejects(p.loadModel('hong'), { code: 'model_unavailable', reason: 'not_downloaded' });
  assert.equal(p.loaded, false);
  await assert.rejects(p.transcribe({ pcm: new Int16Array(1), sampleRate: 16000 }), { reason: 'not_loaded' });
});
