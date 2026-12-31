/**
 * Bộ quản lý STT: chọn provider theo id model, tải lười, báo trạng thái cho /healthz.
 * Model yêu cầu không dùng được ⇒ `model_unavailable` có lý do; KHÔNG tự chuyển sang model khác.
 */
import { performance } from 'node:perf_hooks';
import { LOCAL_MODELS, REMOTE_MODELS, findModel, hasVerifiedChecksum } from './registry.js';
import { createLocalProvider, loadSherpa } from './local.js';
import { createIsolatedProvider } from './isolated.js';
import { createRemoteProvider } from './remote.js';
import { checkModelRuntime, defaultModelFor, resolveModelFiles } from './models.js';
import { SttError } from './errors.js';

export { SttError } from './errors.js';
export { ALL_MODEL_IDS, vflowHome } from './registry.js';

const realClock = { now: () => performance.now(), setTimeout, clearTimeout };

/** @param {string} id @param {string} language */
function checkLanguage(id, language) {
  const spec = findModel(id);
  if (language === 'auto') {
    if (!spec?.autoDetect) throw new SttError('bad_request', `Model "${id}" không hỗ trợ tự nhận ngôn ngữ (auto). Hãy chọn ngôn ngữ cụ thể hoặc đổi model.`);
  } else if (!(spec?.languages ?? ['vi']).includes(language)) {
    throw new SttError('bad_request', `Model "${id}" không hỗ trợ ngôn ngữ "${language}". Hãy đổi model.`);
  }
}

/**
 * @param {{ home: string, config?: any, env?: NodeJS.ProcessEnv, fetchImpl?: typeof fetch,
 *           sherpa?: () => any, numThreads?: number,
 *           providerFactory?: (id: string) => any, idleMinutes?: () => number, isolate?: boolean,
 *           vocabulary?: () => string[], clock?: typeof realClock }} opts
 *   `providerFactory` thay provider thật (dùng trong test server).
 *   `vocabulary`: từ trong từ điển người dùng, đưa cho model biết ưu tiên từ (TinyASR).
 *   `isolate`: mỗi model cục bộ chạy trong một tiến trình con, nên nhả model là trả hết RAM cho máy.
 */
export function createStt({ home, config = {}, env = process.env, fetchImpl, sherpa = loadSherpa,
  numThreads, providerFactory, idleMinutes = () => 5, isolate = false, vocabulary, clock = realClock }) {
  /** @type {Map<string, any>} */
  const providers = new Map();
  /** @type {Map<string, Promise<any>>} */
  const loading = new Map();
  /** @type {Map<string, {reason:string, message:string}>} */
  const lastError = new Map();
  /** @type {Map<string, {active: number, since: number, timer: NodeJS.Timeout|null}>} */
  const activity = new Map();

  /** @param {string} id */
  function providerFor(id) {
    let p = providers.get(id);
    if (p) return p;
    if (providerFactory) {
      p = providerFactory(id);
    } else {
      const spec = findModel(id);
      if (!spec) return null;
      if (spec.kind === 'local') {
        p = isolate ? createIsolatedProvider({ home, numThreads })
          : createLocalProvider({ home, sherpa, ...(numThreads ? { numThreads } : {}) });
      } else {
        const url = config?.remote?.[spec.configKey]?.url ?? spec.defaultUrl;
        p = createRemoteProvider({ id, url, token: env.VFLOW_REMOTE_TOKEN || null, fetchImpl });
      }
    }
    if (p) providers.set(id, p);
    return p;
  }

  /**
   * @param {string} id
   * @param {{ language?: string }} [opts] ngôn ngữ dự kiến cho câu đầu — chỉ dùng khi PHẢI nạp model lúc này.
   */
  async function ensureLoaded(id, opts) {
    const p = providerFor(id);
    if (!p) throw new SttError('bad_request', `Không có model "${id}".`);
    if (p.loaded) return p;
    let pending = loading.get(id);
    if (!pending) {
      pending = Promise.resolve().then(() => p.loadModel(id, opts)).then(
        () => { lastError.delete(id); return p; },
        (err) => {
          lastError.set(id, { reason: err?.reason ?? 'load_failed', message: err?.message ?? String(err) });
          throw err;
        },
      ).finally(() => loading.delete(id));
      loading.set(id, pending);
    }
    return pending;
  }

  /** @param {string} id @param {NonNullable<ReturnType<typeof activity.get>>} state */
  function scheduleIdle(id, state) {
    if (state.timer !== null) clock.clearTimeout(state.timer);
    state.timer = null;
    if (state.active > 0) return;
    const p = providers.get(id);
    if (!p?.loaded) { activity.delete(id); return; }
    const minutes = idleMinutes();
    if (!(minutes > 0)) return;
    const remaining = minutes * 60_000 - (clock.now() - state.since);
    if (remaining <= 0) {
      p.unload?.();
      providers.delete(id);
      activity.delete(id);
      return;
    }
    state.timer = clock.setTimeout(() => {
      state.timer = null;
      scheduleIdle(id, state);
    }, Math.min(2_147_483_647, Math.ceil(remaining)));
    state.timer.unref?.();
  }

  /** @template T @param {string} id @param {() => Promise<T>} run */
  async function whileActive(id, run) {
    // Model từ xa không giữ trọng số trong tiến trình này.
    if (findModel(id)?.kind === 'remote') return run();
    let state = activity.get(id);
    if (!state) {
      state = { active: 0, since: 0, timer: null };
      activity.set(id, state);
    }
    if (state.timer !== null) clock.clearTimeout(state.timer);
    state.timer = null;
    state.active++;
    try {
      return await run();
    } finally {
      if (--state.active === 0) {
        state.since = clock.now();
        scheduleIdle(id, state);
      }
    }
  }

  return {
    /** Tính lại mỗi lần đọc: người dùng có thể vừa tải model mặc định. */
    get defaultModel() { return defaultModelFor(home, config); },
    /** @param {string} id */
    isKnown: (id) => providerFor(id) !== null,
    /** @param {string} id @param {{ language?: string }} [opts] */
    ensure(id, opts) {
      return whileActive(id, () => ensureLoaded(id, opts));
    },

    /** Nhả model ngay, không chờ hết thời gian rảnh. Đang có lượt chạy thì để nguyên. @param {string} id */
    release(id) {
      const state = activity.get(id);
      if (state && state.active > 0) return;
      if (state?.timer) clock.clearTimeout(state.timer);
      activity.delete(id);
      providers.get(id)?.unload?.();
      providers.delete(id);
    },

    // Gọi khi cài đặt đổi; không đặt lại mốc rảnh nếu chỉ chỉnh ngưỡng.
    refreshIdleTimers() {
      for (const [id, state] of activity) scheduleIdle(id, state);
    },

    /** @param {string} id @param {{ language?: string }} [opts] */
    async warm(id, { language = 'vi' } = {}) {
      checkLanguage(id, language);
      return whileActive(id, async () => {
        const current = providers.get(id);
        const start = clock.now();
        if (!current?.loaded) await ensureLoaded(id, { language });
        else if (!await current.warmLanguage?.(language)) return { load_ms: 0 };
        return { load_ms: Math.round(clock.now() - start) };
      });
    },

    /**
     * @param {string} id
     * @param {{ pcm: Int16Array|Float32Array, sampleRate: number, language?: string }} input
     */
    async transcribe(id, input) {
      const language = input.language ?? 'vi';
      checkLanguage(id, language);
      return whileActive(id, async () => {
        const p = await ensureLoaded(id, { language });
        return p.transcribe(vocabulary && findModel(id)?.engine === 'tinyasr' ? { ...input, terms: vocabulary() } : input);
      });
    },

    /** Trạng thái từng model; `loaded:false` luôn kèm `reason`. `localOnly` bỏ qua lượt dò model từ xa. */
    async status({ localOnly = false } = {}) {
      const out = [];
      for (const spec of LOCAL_MODELS) {
        const capabilities = { languages: spec.languages ?? ['vi'], auto_detect: spec.autoDetect === true };
        const p = providers.get(spec.id);
        if (p?.loaded) { out.push({ id: spec.id, kind: 'local', loaded: true, ...capabilities }); continue; }
        const err = lastError.get(spec.id);
        if (err) { out.push({ id: spec.id, kind: 'local', loaded: false, reason: err.reason, ...capabilities }); continue; }
        try {
          checkModelRuntime(spec);
          await resolveModelFiles(home, spec.id);
          out.push({ id: spec.id, kind: 'local', loaded: false, reason: 'not_loaded', ...capabilities });
        } catch (e) {
          // 'not_downloaded' thường gợi ý chạy `models pull`; nếu model còn thiếu checksum đã xác
          // minh thì pull sẽ bị chặn ngay, nên báo đúng lý do đó để khỏi gây hiểu lầm.
          const reason = /** @type {any} */ (e).reason === 'not_downloaded' && !hasVerifiedChecksum(spec)
            ? 'checksum_unverified' : (/** @type {any} */ (e).reason ?? 'internal');
          out.push({ id: spec.id, kind: 'local', loaded: false, reason, ...capabilities });
        }
      }
      for (const spec of localOnly ? [] : REMOTE_MODELS) {
        if (!env.VFLOW_REMOTE_TOKEN && !providerFactory) {
          out.push({ id: spec.id, kind: 'remote', loaded: false, reason: 'missing_token' });
          continue;
        }
        // Thăm dò /healthz từ xa (timeout ngắn) để báo đúng tình trạng tunnel.
        try {
          await providerFor(spec.id).loadModel(spec.id);
          out.push({ id: spec.id, kind: 'remote', loaded: true });
        } catch (e) {
          out.push({ id: spec.id, kind: 'remote', loaded: false, reason: /** @type {any} */ (e)?.reason ?? 'internal' });
        }
      }
      return out;
    },
  };
}
