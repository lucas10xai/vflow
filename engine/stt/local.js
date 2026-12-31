/**
 * Provider STT cục bộ dùng `sherpa-onnx-node` (CPU), riêng TinyASR chạy bằng WebAssembly (`tinyasr.js`).
 *   const p = createLocalProvider({ home });
 *   await p.loadModel('zipformer-vi-30m');
 *   const { text, audio_ms, stt_ms } = await p.transcribe({ pcm, sampleRate });
 * Bản streaming (`zipformer-vi-30m-streaming`) có thêm `createSession({ onPartial })`.
 */
import os from 'node:os';
import path from 'node:path';
import { createRequire } from 'node:module';
import { performance } from 'node:perf_hooks';
import { LOCAL_MODELS, QWEN3_LANGUAGES } from './registry.js';
import { checkModelRuntime, resolveModelFiles } from './models.js';
import { SttError, modelUnavailable } from './errors.js';
import { TARGET_RATE, durationMs, resample, toFloat32 } from './audio.js';
import { loadTinyAsr } from './tinyasr.js';
import { transcribeChunked, DEFAULT_CHUNK_SECONDS, DEFAULT_OVERLAP_SECONDS } from './chunked.js';

/** Audio dài hơn ngần này mới xử lý theo đoạn (contract/engine-api.md mục "Ghi âm dài") — dictation
 * ngắn bình thường (đa số < 30s) đi thẳng qua đường một lần như trước, không thêm chi phí/độ trễ. */
const CHUNK_THRESHOLD_SECONDS = 35;

const require = createRequire(import.meta.url);

/** Nạp addon gốc; lỗi (thiếu gói/thiếu bản cho nền tảng) ⇒ `model_unavailable`. */
export function loadSherpa() {
  try {
    return require('sherpa-onnx-node');
  } catch (err) {
    throw modelUnavailable(
      'runtime_missing',
      `Không nạp được sherpa-onnx-node trên ${process.platform}-${process.arch}: ${String(/** @type {Error} */ (err).message).split('\n')[0]}`,
      err,
    );
  }
}

/**
 * Model transducer (zipformer) xuất token chữ HOA (bảng token không phân biệt hoa/thường) ⇒ đổi về
 * chữ thường để dùng được khi đọc chính tả. Whisper, Cohere, Qwen3 và TinyASR tự trả hoa/thường và dấu câu;
 * giữ nguyên cả khi ngôn ngữ yêu cầu là tiếng Việt.
 * @param {string} text
 * @param {boolean} rawTransducer `true` khi văn bản đến từ engine transducer thô (zipformer).
 */
export function normalizeModelText(text, rawTransducer = true) {
  const t = String(text ?? '').replace(/\s+/g, ' ').trim();
  return rawTransducer ? t.toLocaleLowerCase('vi') : t;
}

/**
 * Transducer nhỏ gần như không nhanh hơn khi thêm luồng: câu 10 giây trên máy 8 nhân lớn mất 87 ms và 0,37 s CPU với 4
 * luồng, 108 ms và 0,22 s CPU với 2 luồng. Model lớn (Whisper…) thì 4 luồng rút thời gian chờ rõ rệt.
 * @param {string} engine
 */
export const threadsFor = (engine, cores = os.availableParallelism()) => (
  Math.max(1, Math.min(engine.endsWith('transducer') ? 2 : 4, Math.floor(cores / 2)))
);

/** @param {Float32Array|Int16Array} pcm @param {number} sampleRate */
function prepare(pcm, sampleRate) {
  if (!Number.isInteger(sampleRate) || sampleRate <= 0) {
    throw new SttError('bad_audio', `sampleRate không hợp lệ: ${sampleRate}`);
  }
  const f = toFloat32(pcm);
  return sampleRate === TARGET_RATE ? f : resample(f, sampleRate, TARGET_RATE);
}

/**
 * @param {{ home: string, numThreads?: number, sherpa?: () => any }} opts
 */
export function createLocalProvider({ home, numThreads, sherpa = loadSherpa }) {
  /** @type {any} */ let recognizer = null;
  /** @type {import('./registry.js').LocalModelSpec|null} */ let spec = null;
  /** @type {number|null} */ let loadMs = null;
  // sherpa-onnx nạp `language` của Whisper vào CẤU HÌNH RECOGNIZER (không phải tham số decode đổi
  // được mỗi câu) ⇒ đổi stt_language giữa chừng phải TẠO LẠI recognizer. `whisperFiles`/`sherpaLib`
  // giữ lại để nạp lại không cần đọc tệp từ đĩa lần nữa; chỉ nạp lại khi ngôn ngữ THỰC SỰ đổi so với
  // `whisperLang` hiện tại (không nạp lại mỗi câu khi người dùng vẫn dùng cùng một ngôn ngữ).
  /** @type {Record<string,string>|null} */ let whisperFiles = null;
  /** @type {string|null} */ let whisperLang = null;
  /** @type {any} */ let sherpaLib = null;
  /** @type {Map<string, Promise<any>>|undefined} */ let whisperReloads;

  /**
   * Tạo recognizer Whisper với `language` sherpa-onnx đã được MAP SẴN ('' cho tự nhận biết, mã ISO
   * cho vi/en/…) — KHÔNG BAO GIỜ gọi với chuỗi "auto" (xem bẫy ở nhánh whisper trong loadModel).
   * @param {string} language
   */
  async function buildWhisperRecognizer(language) {
    const modelConfig = {
      tokens: whisperFiles.tokens, numThreads: numThreads ?? threadsFor('whisper'), provider: 'cpu', debug: 0,
      whisper: { encoder: whisperFiles.encoder, decoder: whisperFiles.decoder, language, task: 'transcribe' },
    };
    const featConfig = { sampleRate: TARGET_RATE, featureDim: 80 };
    return sherpaLib.OfflineRecognizer.createAsync({ featConfig, modelConfig, decodingMethod: 'greedy_search' });
  }

  /** @param {string} language */
  function checkProviderLanguage(language) {
    if (language === 'auto') {
      if (!spec.autoDetect) throw new SttError('bad_request', `Model "${spec.id}" không hỗ trợ tự nhận ngôn ngữ (auto). Hãy chọn ngôn ngữ cụ thể hoặc đổi model.`);
    } else if (!(spec.languages ?? ['vi']).includes(language)) {
      throw new SttError('bad_request', `Model "${spec.id}" không hỗ trợ ngôn ngữ "${language}". Hãy đổi model.`);
    }
  }

  /** @param {string} language */
  function reloadWhisperLanguage(language) {
    const sherpaLang = language === 'auto' ? '' : language;
    if (sherpaLang === whisperLang) return null;
    const reloads = whisperReloads ??= new Map();
    let pending = reloads.get(sherpaLang);
    if (!pending) {
      pending = buildWhisperRecognizer(sherpaLang).then((next) => {
        recognizer = next;
        whisperLang = sherpaLang;
        return next;
      }, (err) => {
        throw modelUnavailable('load_failed', `Không nạp lại được model "${spec.id}" cho ngôn ngữ "${language}": ${/** @type {Error} */ (err).message}`, err);
      }).finally(() => reloads.delete(sherpaLang));
      reloads.set(sherpaLang, pending);
    }
    return pending;
  }

  const provider = {
    kind: 'local',
    get id() { return spec?.id ?? null; },
    get loaded() { return recognizer !== null; },
    get loadMs() { return loadMs; },
    unload() {
      // Addon không có API hủy tường minh. Bỏ tham chiếu để GC có thể giải phóng handle native.
      recognizer = null;
      spec = null;
      whisperFiles = null;
      whisperLang = null;
      sherpaLib = null;
      whisperReloads = undefined;
      loadMs = null;
    },

    /** @param {string} language */
    warmLanguage(language) {
      if (spec?.engine !== 'whisper') return null;
      checkProviderLanguage(language);
      return reloadWhisperLanguage(language);
    },

    /**
     * @param {string} id
     * @param {{ language?: string }} [opts] ngôn ngữ sẽ dùng cho câu đầu tiên (stt_language). Whisper nạp `language`
     *   vào cấu hình recognizer, nên nạp ĐÚNG ngôn ngữ ngay từ đầu để câu đầu không phải dựng lại cả model ~1 GB lần nữa
     *   (đo trên máy thật: dựng lại tốn ~1 s và giữ hai bản model trong RAM cho tới khi GC dọn).
     */
    async loadModel(id, { language } = {}) {
      const s = LOCAL_MODELS.find((m) => m.id === id);
      if (!s) throw modelUnavailable('unknown_model', `Không có model cục bộ "${id}".`);
      checkModelRuntime(s);
      const { files } = await resolveModelFiles(home, id);
      if (s.engine === 'tinyasr') {
        const t0 = performance.now();
        try {
          recognizer = await loadTinyAsr(/** @type {any} */ (files), { threads: numThreads ?? threadsFor(s.engine) });
        } catch (err) {
          throw modelUnavailable('load_failed', `Không tải được model "${id}": ${/** @type {Error} */ (err).message}`, err);
        }
        spec = s;
        loadMs = Math.round(performance.now() - t0);
        return { id, load_ms: loadMs };
      }
      const lib = sherpa();
      const t0 = performance.now();
      /** @type {any} */
      const modelConfig = { tokens: files.tokens, numThreads: numThreads ?? threadsFor(s.engine), provider: 'cpu', debug: 0 };
      // sherpa-onnx (OfflineWhisperGreedySearchDecoder) coi "auto" là MỘT MÃ NGÔN NGỮ không hợp lệ
      // (chỉ nhận chuỗi rỗng để tự nhận ngôn ngữ, hoặc một mã ISO có trong lang2id của model) ⇒ nếu
      // truyền "auto" addon gọi SHERPA_ONNX_EXIT và TẮT LUÔN tiến trình Node, không ném lỗi JS bắt
      // được. Vì vậy chỉ truyền mã model thật sự hỗ trợ; mọi giá trị khác (thiếu, "auto", lạ) ⇒ chuỗi rỗng
      // (tự nhận biết, an toàn). transcribe() vẫn nạp lại nếu câu sau đòi ngôn ngữ khác — xem buildWhisperRecognizer.
      const initialLanguage = language && language !== 'auto' && (s.languages ?? []).includes(language) ? language : '';
      if (s.engine === 'offline-transducer' || s.engine === 'online-transducer') {
        modelConfig.transducer = { encoder: files.encoder, decoder: files.decoder, joiner: files.joiner };
      } else if (s.engine === 'whisper') {
        modelConfig.whisper = { encoder: files.encoder, decoder: files.decoder, language: initialLanguage, task: 'transcribe' };
      } else if (s.engine === 'cohere-transcribe') {
        modelConfig.cohereTranscribe = { encoder: files.encoder, decoder: files.decoder };
      } else if (s.engine === 'qwen3-asr') {
        modelConfig.tokens = '';
        modelConfig.qwen3Asr = {
          convFrontend: files.convFrontend, encoder: files.encoder, decoder: files.decoder,
          tokenizer: path.dirname(files.vocab),
          temperature: 0,
        };
      }
      const featConfig = { sampleRate: TARGET_RATE, featureDim: 80 };
      try {
        recognizer = s.engine === 'online-transducer'
          ? new lib.OnlineRecognizer({ featConfig, modelConfig, decodingMethod: 'greedy_search', enableEndpoint: 0 })
          : await lib.OfflineRecognizer.createAsync({ featConfig, modelConfig, decodingMethod: 'greedy_search' });
      } catch (err) {
        recognizer = null;
        throw modelUnavailable('load_failed', `Không tải được model "${id}": ${/** @type {Error} */ (err).message}`, err);
      }
      if (!recognizer) throw modelUnavailable('load_failed', `Không tải được model "${id}".`);
      spec = s;
      if (s.engine === 'whisper') {
        whisperFiles = files;
        whisperLang = initialLanguage;
        sherpaLib = lib;
      }
      loadMs = Math.round(performance.now() - t0);
      return { id, load_ms: loadMs };
    },

    /**
     * @param {{ pcm: Int16Array|Float32Array, sampleRate: number, language?: string, terms?: string[] }} input
     *   `terms`: từ trong từ điển, chỉ TinyASR dùng.
     * @returns {Promise<{ text: string, audio_ms: number, stt_ms: number }>}
     */
    async transcribe({ pcm, sampleRate, language = 'vi', terms }) {
      if (!recognizer || !spec) throw modelUnavailable('not_loaded', 'Chưa tải model (gọi loadModel trước).');
      // Chốt chặn thứ hai (createStt() đã kiểm năng lực ngôn ngữ trước khi gọi tới đây); giữ ở đây
      // để provider vẫn an toàn nếu được gọi trực tiếp, không qua stt.transcribe().
      checkProviderLanguage(language);
      const engine = spec.engine;
      let rec = recognizer;
      if (engine === 'whisper') {
        const pending = reloadWhisperLanguage(language);
        if (pending) rec = await pending;
      }
      if (engine === 'online-transducer') {
        const s = provider.createSession();
        s.accept(pcm, sampleRate);
        return s.finish();
      }
      const t0 = performance.now();
      const samples = prepare(pcm, sampleRate);
      if (engine === 'tinyasr') {
        // Thư viện tự cắt câu và giữ cửa sổ trượt, nên ghi âm dài không cần chia đoạn ở đây.
        return {
          text: normalizeModelText(rec.transcribe(samples, { language, terms }), false),
          audio_ms: durationMs(samples.length, TARGET_RATE),
          stt_ms: Math.round(performance.now() - t0),
        };
      }
      const decodeOnce = async (chunk) => {
        const stream = rec.createStream();
        // Nano nhận mã ISO hoặc literal "auto" trên TỪNG stream (khác Whisper). Mã lạ
        // đã bị chặn phía trên trước khi chạm native. Với clip < 4 s nên truyền mã nếu biết.
        if (engine === 'cohere-transcribe') stream.setOption('language', language);
        if (engine === 'qwen3-asr' && language !== 'auto') {
          stream.setOption('language', QWEN3_LANGUAGES[language]);
        }
        stream.acceptWaveform({ samples: chunk, sampleRate: TARGET_RATE });
        const result = await rec.decodeAsync(stream);
        return normalizeModelText(result?.text, engine === 'offline-transducer');
      };
      const text = samples.length > CHUNK_THRESHOLD_SECONDS * TARGET_RATE
        ? await transcribeChunked(samples, TARGET_RATE, decodeOnce, { chunkSeconds: DEFAULT_CHUNK_SECONDS, overlapSeconds: DEFAULT_OVERLAP_SECONDS })
        : await decodeOnce(samples);
      return {
        text,
        audio_ms: durationMs(samples.length, TARGET_RATE),
        stt_ms: Math.round(performance.now() - t0),
      };
    },

    /**
     * Phiên streaming: đẩy âm thanh từng đoạn, nhận chữ tạm qua `onPartial`.
     * @param {{ onPartial?: (ev: { text: string, audio_ms: number }) => void }} [opts]
     */
    createSession({ onPartial } = {}) {
      if (!recognizer || !spec) throw modelUnavailable('not_loaded', 'Chưa tải model (gọi loadModel trước).');
      if (spec.engine !== 'online-transducer') {
        throw new SttError('bad_request', `Model "${spec.id}" không hỗ trợ streaming.`);
      }
      const rec = recognizer;
      const stream = rec.createStream();
      let total = 0;
      let busyMs = 0;
      let last = '';
      let done = false;
      const pump = () => {
        while (rec.isReady(stream)) rec.decode(stream);
        const text = normalizeModelText(rec.getResult(stream).text);
        if (text !== last) {
          last = text;
          onPartial?.({ text, audio_ms: durationMs(total, TARGET_RATE) });
        }
      };
      return {
        /** @param {Int16Array|Float32Array} pcm @param {number} sampleRate */
        accept(pcm, sampleRate) {
          if (done) throw new SttError('bad_request', 'Phiên streaming đã kết thúc.');
          const t0 = performance.now();
          const samples = prepare(pcm, sampleRate);
          total += samples.length;
          stream.acceptWaveform({ samples, sampleRate: TARGET_RATE });
          pump();
          busyMs += performance.now() - t0;
        },
        /** @returns {{ text: string, audio_ms: number, stt_ms: number }} */
        finish() {
          if (done) throw new SttError('bad_request', 'Phiên streaming đã kết thúc.');
          done = true;
          const t0 = performance.now();
          // Đệm 0,8 s im lặng để encoder xả nốt khúc cuối: phải dài hơn một khúc (vietnote: 640 ms);
          // 0,5 s như ví dụ của sherpa-onnx làm mất chữ cuối câu.
          stream.acceptWaveform({ samples: new Float32Array(TARGET_RATE * 0.8), sampleRate: TARGET_RATE });
          stream.inputFinished();
          pump();
          busyMs += performance.now() - t0;
          return { text: last, audio_ms: durationMs(total, TARGET_RATE), stt_ms: Math.round(busyMs) };
        },
      };
    },
  };
  return provider;
}
