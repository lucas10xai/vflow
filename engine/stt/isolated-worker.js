/** Tiến trình con giữ MỘT model nhận dạng. Chỉ nói chuyện với `isolated.js` qua IPC; engine chết ⇒ tự thoát. */
import { createLocalProvider } from './local.js';

const [home, numThreads] = process.argv.slice(2);
const provider = createLocalProvider({ home, ...(numThreads ? { numThreads: Number(numThreads) } : {}) });

const calls = {
  load: ({ id, language }) => provider.loadModel(id, { language }),
  warmLanguage: async ({ language }) => {
    const pending = provider.warmLanguage(language);
    await pending;
    return pending !== null;
  },
  transcribe: (input) => provider.transcribe(input),
};

process.on('disconnect', () => process.exit(0));
process.on('message', async (/** @type {any} */ { seq, call, input }) => {
  let reply;
  try {
    reply = { seq, value: await calls[call](input) };
  } catch (e) {
    const err = /** @type {any} */ (e);
    reply = { seq, error: { code: err.code ?? 'internal', reason: err.reason, message: err.message } };
  }
  if (process.connected) process.send?.(reply);
});
