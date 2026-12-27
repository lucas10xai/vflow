import { readFileSync } from 'node:fs';
import { createStorage } from './storage.js';
import { recommend, scoreModel, spokenKey, suggest, termKey } from './scoring.js';
import { listModels } from '../stt/models.js';
import { durationMs, encodeWav, isSilence, parseWav, TARGET_RATE, toTargetRate } from '../stt/audio.js';

/** @type {import('./scoring.js').Sentence[]} */
const SENTENCES = JSON.parse(readFileSync(new URL('../../config/calibration.vi.json', import.meta.url), 'utf8'));
const SEED_TERMS = new Set(JSON.parse(readFileSync(new URL('../../config/dictionary.seed.json', import.meta.url), 'utf8'))
  .entries.map((entry) => termKey(entry.term)));
const MIN_CLIPS = 10;
const MAX_SECONDS = 20;
const ID_RE = /^[cp]\d{2}$/;

const fail = (code, message) => Object.assign(new Error(message), { code });
const idleRun = () => ({ state: 'idle', model: null, done: 0, total: 0, error: null });

/** @param {import('../post/dictionary.js').Entry[]} entries */
function personalSentences(entries) {
  const seen = new Set(SEED_TERMS);
  const personal = [];
  for (const { term, kind } of entries.filter((e) => e.kind !== 'replace').sort((a, b) => b.uses - a.uses)) {
    const key = termKey(term);
    // Thuật ngữ dài hoặc nhiều dòng không phù hợp làm câu đọc ngắn.
    if (seen.has(key) || term.length > 40 || /[\r\n]/u.test(term) || term.split(/\s+/u).length > 6) continue;
    seen.add(key);
    personal.push({ id: `p0${personal.length + 1}`, text: `Tôi cần xem lại mục ${term} vào sáng mai.`, kind: 'personal', terms: [term] });
    if (personal.length === 5) break;
  }
  return personal;
}

/** @typedef {{id:string, kind?:string, installed?:boolean, loaded?:boolean, reason?:string, languages?:string[]}} ModelStatus */
/** @typedef {ModelStatus & {installed:boolean}} Model */
/**
 * @param {{home:string, stt:{status: (opts: {localOnly:boolean}) => Promise<ModelStatus[]>,
 *   ensure: (id:string, opts:{language:string}) => Promise<unknown>, release: (id:string) => unknown,
 *   transcribe: (id:string, input:{pcm:Float32Array, sampleRate:number, language:string}) => Promise<{text:string, stt_ms:number}>},
 *   dictionary:{list: () => {entries:import('../post/dictionary.js').Entry[]}, replaceAll: (entries:unknown[]) => unknown},
 *   evaluatePost: (text:string) => string|Promise<string>, log?: (entry:object) => void}} options
 */
export function createCalibration({ home, stt, dictionary, evaluatePost, log = () => {} }) {
  const storage = createStorage(home);
  let run = idleRun();
  let task = null;
  let cancelled = false;
  let clearing = false;
  let closed = false;

  function readSentences() {
    const saved = storage.readJson('personal');
    const personal = saved ?? personalSentences(dictionary.list().entries);
    return { saved, personal, sentences: [...SENTENCES, ...personal] };
  }

  /** @param {string} id */
  function validateId(id) {
    if (typeof id !== 'string' || !ID_RE.test(id)) throw fail('bad_request', 'Mã câu hiệu chỉnh không hợp lệ.');
    const set = readSentences();
    if (!set.sentences.some((s) => s.id === id)) throw fail('bad_request', 'Không có câu hiệu chỉnh này.');
    return set;
  }

  function ensureIdle() {
    if (closed || clearing || task) throw fail('busy', 'Đang bận hiệu chỉnh giọng nói.');
  }

  async function modelsStatus() {
    const all = (await stt.status({ localOnly: true })).filter((model) => model.kind !== 'remote');
    // STT có thể còn giữ trọng số sau khi tệp model đã bị gỡ, hoặc nhớ lỗi nạp lần trước.
    const loaded = all.some((m) => m.installed === undefined && (m.loaded || m.reason === 'load_failed'))
      ? new Map((await listModels(home)).filter((m) => m.kind === 'local').map((m) => [m.id, m.downloaded])) : null;
    return all.map((m) => ({ ...m, installed: m.reason !== 'runtime_unsupported' &&
      (m.installed ?? loaded?.get(m.id) ?? Boolean(m.loaded || m.reason === 'not_loaded' || m.reason === 'load_failed')) }));
  }

  function snapshot(models) {
    let bytes = 0;
    const sentences = readSentences().sentences.map(({ id, text, kind }) => {
      const size = storage.clipSize(id);
      bytes += size ?? 0;
      return { id, text, kind, recorded: size !== null };
    });
    const result = storage.readJson('result');
    if (result) {
      const installed = new Set(models.filter((m) => m.installed).map((m) => m.id));
      for (const model of result.models) model.installed = installed.has(model.id);
    }
    return { sentences, bytes, models: models.map(({ id, installed }) => ({ id, installed })), run: { ...run }, result };
  }

  /** @param {Model[]} selected @param {import('./scoring.js').Sentence[]} clips */
  async function execute(selected, clips) {
    try {
      const models = [];
      const attemptsByModel = new Map();
      for (const model of selected) {
        if (cancelled) return;
        run.model = model.id;
        const attempts = [];
        let loadError = null;
        try {
          try {
            await stt.ensure(model.id, { language: 'vi' });
          } catch {
            loadError = 'Không nạp được model.';
          }
          for (const sentence of clips) {
            if (cancelled) return;
            let attempt = { sentence };
            if (loadError === null) {
              try {
                const { samples, sampleRate } = parseWav(storage.clip(sentence.id));
                const { text: raw, stt_ms: sttMs } = await stt.transcribe(model.id, { pcm: samples, sampleRate, language: 'vi' });
                if (cancelled) return;
                const text = await evaluatePost(raw);
                if (cancelled) return;
                attempt = { sentence, text, raw, sttMs, rtf: sttMs / (samples.length / sampleRate * 1000) };
              } catch { /* Một đoạn lỗi vẫn chấm tiếp các đoạn còn lại; không log lời nói. */ }
            }
            if (cancelled) return;
            attempts.push(attempt);
            run.done++;
          }
        } finally {
          if (!model.loaded) await stt.release(model.id);
        }
        models.push(scoreModel(model.id, attempts, loadError));
        attemptsByModel.set(model.id, attempts);
      }
      if (cancelled) return;
      const decision = recommend(models);
      const suggestions = decision.recommended === null ? []
        : suggest(attemptsByModel.get(decision.recommended), dictionary.list().entries);
      storage.writeJson('result', { at: new Date().toISOString(), clips: clips.length, ...decision, models, suggestions });
      run.state = 'done';
    } catch {
      if (!cancelled) {
        run.state = 'failed';
        run.error = 'Không hoàn tất được lượt hiệu chỉnh.';
        log({ event: 'calibration_failed' });
      }
    } finally {
      if (cancelled) run.state = 'cancelled';
      run.model = null;
      task = null;
    }
  }

  async function status() {
    return snapshot(await modelsStatus());
  }

  /** @param {unknown[]} suggestions */
  async function apply({ suggestions }) {
    if (!Array.isArray(suggestions)) throw fail('bad_request', 'Gợi ý từ điển phải là một mảng.');
    const { entries } = dictionary.list();
    const terms = new Map(entries.map((e) => [termKey(e.term), e]));
    const used = new Set(entries.flatMap((e) => e.spoken.map(spokenKey)));
    let added = 0;
    for (const item of suggestions) {
      if (typeof item?.term !== 'string' || !item.term.trim() || item.term.length > 100 ||
          !Array.isArray(item.spoken) || !item.spoken.length) throw fail('bad_request', 'Gợi ý từ điển không hợp lệ.');
      const term = item.term.normalize('NFC').trim();
      const key = termKey(term);
      const target = spokenKey(term);
      let entry = terms.get(key);
      for (const value of item.spoken) {
        const spoken = typeof value === 'string' && value.length <= 100 && spokenKey(value);
        if (!spoken) throw fail('bad_request', 'Cách nói trong gợi ý từ điển không hợp lệ.');
        if (used.has(spoken) || spoken === target) continue;
        if (!entry) {
          entry = { term, spoken: [], kind: 'term', uses: 0, last_used: null };
          terms.set(key, entry);
          entries.push(entry);
        }
        entry.spoken.push(value.normalize('NFC').trim());
        used.add(spoken);
        added++;
      }
    }
    if (added) await dictionary.replaceAll(entries);
    return { added };
  }

  return {
    status,
    /** @param {string} id @param {import('../stt/audio.js').Waveform} wave */
    putClip(id, wave) {
      ensureIdle();
      const set = validateId(id);
      if (wave.samples.length > wave.sampleRate * MAX_SECONDS) throw fail('too_long', 'Đoạn hiệu chỉnh dài tối đa 20 giây.');
      if (!wave.samples.length) throw fail('bad_audio', 'Đoạn ghi âm trống.');
      const samples = toTargetRate(wave);
      if (set.saved === null) storage.writeJson('personal', set.personal);
      storage.putClip(id, encodeWav(samples, TARGET_RATE));
      return { ok: true, id, audio_ms: durationMs(wave.samples.length, wave.sampleRate), too_quiet: isSilence(samples, TARGET_RATE) };
    },
    /** @param {string} id */
    clip(id) {
      validateId(id);
      const data = storage.clip(id);
      if (data === null) throw fail('not_found', 'Chưa ghi âm câu này.');
      return data;
    },
    /** @param {string} id */
    removeClip(id) {
      ensureIdle();
      validateId(id);
      storage.removeClip(id);
      return { ok: true };
    },
    async start({ models: ids } = {}) {
      ensureIdle();
      if (ids !== undefined && (!Array.isArray(ids) || !ids.length || ids.some((id) => typeof id !== 'string'))) {
        throw fail('bad_request', 'Danh sách model hiệu chỉnh không hợp lệ.');
      }
      const models = await modelsStatus();
      ensureIdle();
      const clips = readSentences().sentences.filter((s) => storage.clipSize(s.id) !== null);
      if (clips.length < MIN_CLIPS) throw fail('bad_request', `Cần ghi âm ít nhất ${MIN_CLIPS} câu để hiệu chỉnh.`);
      const available = new Map(models.filter((m) => m.installed && (!m.languages || m.languages.includes('vi')))
        .map((m) => [m.id, m]));
      const selected = ids === undefined ? [...available.values()] : [...new Set(ids)].map((id) => available.get(id));
      if (!selected.length || selected.some((m) => m === undefined)) {
        throw fail('bad_request', 'Chỉ hiệu chỉnh được các model tiếng Việt đã cài và đang được hỗ trợ.');
      }
      cancelled = false;
      run = { state: 'running', model: selected[0].id, done: 0, total: selected.length * clips.length, error: null };
      task = Promise.resolve().then(() => execute(selected, clips));
      return snapshot(models);
    },
    async cancel() {
      if (task) cancelled = true;
      await task;
      return status();
    },
    apply,
    async clear() {
      if (clearing) throw fail('busy', 'Đang xoá dữ liệu hiệu chỉnh.');
      clearing = true;
      try {
        if (task) cancelled = true;
        await task;
        storage.clear();
        run = idleRun();
        return { ok: true };
      } finally {
        clearing = false;
      }
    },
    async close() {
      closed = true;
      if (task) cancelled = true;
      await task;
    },
  };
}
