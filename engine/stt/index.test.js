import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createStt } from './index.js';

/** Provider giả: không tải sherpa thật, chỉ ghi lại được gọi hay không. */
function fakeFactory(calls) {
  return (id) => ({
    loaded: false,
    async loadModel() { this.loaded = true; calls.push({ id, event: 'load' }); },
    async transcribe(input) { calls.push({ id, event: 'transcribe', language: input.language }); return { text: 'ok', audio_ms: 1, stt_ms: 1 }; },
  });
}

test('createStt.transcribe: kiểm năng lực ngôn ngữ theo registry TRƯỚC khi tải model, áp cho mọi provider', async () => {
  const calls = [];
  const stt = createStt({ home: '/khong-dung-toi', providerFactory: fakeFactory(calls) });
  const input = (language) => ({ pcm: new Float32Array(1), sampleRate: 16000, language });

  // zipformer-vi-30m: đơn ngữ, không autoDetect ⇒ chỉ "vi" được nhận.
  await assert.rejects(stt.transcribe('zipformer-vi-30m', input('en')), { code: 'bad_request' });
  await assert.rejects(stt.transcribe('zipformer-vi-30m', input('auto')), { code: 'bad_request' });
  assert.deepEqual(calls, [], 'ngôn ngữ sai ⇒ không được tải model hay gọi provider (fail fast)');
  await stt.transcribe('zipformer-vi-30m', input('vi'));
  assert.deepEqual(calls.map((c) => c.event), ['load', 'transcribe']);

  // whisper-tiny-multilingual: nhiều ngôn ngữ + autoDetect ⇒ auto và các mã đã khai được nhận.
  calls.length = 0;
  await stt.transcribe('whisper-tiny-multilingual', input('en'));
  await stt.transcribe('whisper-tiny-multilingual', input('auto'));
  await assert.rejects(stt.transcribe('whisper-tiny-multilingual', input('th-TH')), { code: 'bad_request' }, 'mã ngôn ngữ không có trong danh sách phải bị chặn');

  // Model không có trong registry (vd provider tuỳ ý trong test khác) ⇒ coi như chỉ nói "vi".
  await assert.rejects(stt.transcribe('tuy-y-khong-co-trong-registry', input('en')), { code: 'bad_request' });
  await stt.transcribe('tuy-y-khong-co-trong-registry', input('vi'));
  await stt.transcribe('tuy-y-khong-co-trong-registry', input(undefined));
});

function fakeClock() {
  let now = 0;
  const timers = new Map();
  return {
    now: () => now,
    unrefCalls: 0,
    setTimeout(fn, delay) {
      const token = { unref: () => { this.unrefCalls++; } };
      timers.set(token, { fn, at: now + delay });
      return token;
    },
    clearTimeout(token) { timers.delete(token); },
    advance(ms) {
      now += ms;
      for (const [token, timer] of timers) {
        if (timer.at <= now) {
          timers.delete(token);
          timer.fn();
        }
      }
    },
  };
}

test('warm + transcribe: giữ model cho tới khi yêu cầu cuối xong, sau khi nhả tự nạp lại', async () => {
  const clock = fakeClock();
  const id = 'whisper-tiny-multilingual';
  const calls = [];
  const firstLoad = Promise.withResolvers();
  const slow = Promise.withResolvers();
  const entered = Promise.withResolvers();
  const stt = createStt({
    home: '/khong-dung-toi', clock, idleMinutes: () => 1,
    providerFactory: () => ({
      loaded: false,
      async loadModel(_, { language }) {
        calls.push(language);
        if (calls.length === 1) await firstLoad.promise;
        this.loaded = true;
      },
      async transcribe({ sampleRate }) {
        if (sampleRate === 8000) {
          entered.resolve();
          await slow.promise;
        }
        return { text: 'xin chào', stt_ms: 10, audio_ms: 100 };
      },
      unload() { this.loaded = false; calls.push('unload'); },
    }),
  });
  const request = (sampleRate) => stt.transcribe(id, { pcm: new Float32Array(4), sampleRate, language: 'en' });
  await assert.rejects(stt.warm(id, { language: 'xx' }), { code: 'bad_request' });
  const warm = stt.warm(id, { language: 'en' });
  const inFlight = request(8000);
  clock.advance(90_000);
  firstLoad.resolve();
  assert.deepEqual(await warm, { load_ms: 90_000 });
  await entered.promise;
  assert.deepEqual(calls, ['en']);
  assert.equal((await request(16000)).text, 'xin chào');
  clock.advance(90_000);
  assert.deepEqual(calls, ['en'], 'yêu cầu nhanh kết thúc không được đếm rảnh nếu yêu cầu kia đang chạy');
  slow.resolve();
  await inFlight;
  clock.advance(59_999);
  assert.deepEqual(calls, ['en']);
  assert.equal(clock.unrefCalls, 1);
  clock.advance(1);
  assert.equal((await stt.status()).find((m) => m.id === id).loaded, false);
  assert.deepEqual(calls, ['en', 'unload']);
  assert.equal((await request(16000)).text, 'xin chào');
  assert.deepEqual(calls, ['en', 'unload', 'en']);
});

test('chỉnh thời gian rảnh có hiệu lực trên model đã nạp; 0 tắt nhả và không làm mất mốc rảnh', async () => {
  const clock = fakeClock();
  let minutes = 1;
  const id = 'zipformer-vi-30m';
  const calls = [];
  const stt = createStt({
    home: '/khong-dung-toi', clock, idleMinutes: () => minutes, providerFactory: fakeFactory(calls),
  });
  await stt.warm(id);
  clock.advance(10_000);
  minutes = 0;
  stt.refreshIdleTimers();
  clock.advance(90_000);
  assert.equal((await stt.status()).find((m) => m.id === id).loaded, true);
  minutes = 1;
  stt.refreshIdleTimers();
  assert.equal((await stt.status()).find((m) => m.id === id).loaded, false);
  await stt.warm(id);
  assert.deepEqual(calls.filter((call) => call.id === id).map(({ event }) => event), ['load', 'load']);
});
