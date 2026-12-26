import { constants } from 'node:fs';
import { chmod, lstat, open, readdir, rename, rm } from 'node:fs/promises';
import { randomUUID } from 'node:crypto';
import { join } from 'node:path';
import { durationMs, isSilence } from '../stt/audio.js';
import { segmentRanges } from '../files/segments.js';
import { openMeetingWave } from '../files/wave-reader.js';
import { createDiarization } from './diarization.js';
import { meetingError, summarizeMeeting } from './summary.js';

export const MEETING_ID_RE = /^[A-Za-z0-9_-]{1,64}$/;
const AUDIO = ['mic.wav', 'system.wav'];
const WINDOW_SECONDS = 45;
const SELF = 'mic';
const OTHER = 'other';
const DEFAULT_SPEAKERS = { [SELF]: 'Tôi', [OTHER]: 'Người khác' };
const missing = () => meetingError('not_found', 'Không có cuộc họp này.');
const busy = () => meetingError('busy', 'Cuộc họp đang được xử lý.');
const noAudio = () => meetingError('audio_missing', 'Cuộc họp không còn tệp âm thanh.');
const interrupted = { code: 'interrupted', message: 'Engine đã dừng khi đang chép lời. Hãy thử xử lý lại.' };

async function inspect(path) {
  try { return await lstat(path); } catch (error) { if (error.code !== 'ENOENT') throw error; }
}

function publicRecord(record) {
  const { segments, speakers, summary, diarization, ...header } = record;
  return { ...header, has_summary: summary !== null };
}

/** Tách thêm ở chỗ đổi người nếu hai bên đủ dài để STT. Âm thanh không được native gán nhãn
 * vẫn được chép. Khi nhiều giọng chồng nhau, một đoạn chỉ gán giọng chiếm nhiều thời gian nhất. */
function* speakerRanges(range, turns, sampleRate) {
  const min = Math.round(0.6 * sampleRate);
  const nearby = turns.filter(({ start, end }) => start < range.end && end > range.start);
  function speaker(start, end) {
    let best = 0;
    let id = OTHER;
    const overlaps = new Map();
    for (const t of nearby) {
      const overlap = Math.max(0, Math.min(t.end, end) - Math.max(t.start, start));
      const total = (overlaps.get(t.speaker) ?? 0) + overlap;
      overlaps.set(t.speaker, total);
      if (total > best) { best = total; id = `system-${t.speaker + 1}`; }
    }
    return id;
  }
  let from = range.start;
  for (const t of nearby) {
    if (t.start - from < min || range.end - t.start < min) continue;
    const first = speaker(from, t.start);
    if (first === speaker(t.start, Math.min(t.end, range.end))) continue;
    yield { start: from, end: t.start, speaker: first };
    from = t.start;
  }
  yield { start: from, end: range.end, speaker: speaker(from, range.end) };
}

/** Kho cuộc họp: tác vụ STT FIFO riêng, mỗi lệnh STT nhỏ dùng hàng đợi ưu tiên của engine.
 * Khoá chỉ giữ trong các thao tác I/O ngắn; đọc danh sách/trạng thái không đợi mô hình. */
export function createMeetingStore({ home, ensure, recognize, callLlm, diarization = createDiarization({ home }), log = () => {} }) {
  const root = join(home, 'meetings');
  let pending = Promise.resolve();
  const queue = [];
  const active = new Set();
  const summaries = new Set();
  let running = false;
  let closed = false;
  const shutdown = new AbortController();

  function lock(fn) {
    const run = pending.then(fn);
    pending = run.catch(() => {});
    return run;
  }

  async function hasRoot() {
    const stat = await inspect(root);
    if (!stat) return false;
    if (!stat.isDirectory()) throw meetingError('internal', 'Thư mục cuộc họp không hợp lệ.');
    return true;
  }

  async function room(id) {
    if (!MEETING_ID_RE.test(id) || !await hasRoot()) throw missing();
    const path = join(root, id);
    const stat = await inspect(path);
    if (!stat?.isDirectory()) throw missing();
    return { path, date: new Date(stat.birthtimeMs || stat.mtimeMs).toISOString() };
  }

  async function audioPaths(path) {
    const paths = new Map();
    for (const name of AUDIO) {
      const file = join(path, name);
      if ((await inspect(file))?.isFile()) paths.set(name, file);
    }
    return paths;
  }

  async function save(dir, data) {
    await chmod(root, 0o700);
    await chmod(dir, 0o700);
    const temporary = join(dir, `.meeting-${randomUUID()}.tmp`);
    try {
      const fd = await open(temporary, 'wx', 0o600);
      try {
        await fd.writeFile(JSON.stringify(data) + '\n');
        await fd.sync();
      } finally { await fd.close(); }
      await rename(temporary, join(dir, 'meeting.json'));
    } finally { await rm(temporary, { force: true }); }
  }

  async function read(id, { path, date }, paths, measure = false) {
    let data;
    let fd;
    try {
      fd = await open(join(path, 'meeting.json'), constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK);
      if (!(await fd.stat()).isFile()) throw meetingError('internal', 'Tệp trạng thái cuộc họp không hợp lệ.');
      data = JSON.parse(await fd.readFile('utf8'));
      if (!data || !['recorded', 'processing', 'done', 'failed'].includes(data.status)) throw meetingError('internal', 'Tệp trạng thái cuộc họp không hợp lệ.');
    } catch (error) {
      if (error.code !== 'ENOENT') throw error;
      if (paths.size === 0) throw missing();
      data = { title: null, created_at: date, duration_ms: null, status: 'recorded', progress: 0, segments: [], speakers: [], summary: null, diarization: null, error: null };
    } finally { await fd?.close(); }
    if (measure && data.duration_ms === null && data.status === 'recorded') {
      for (const file of paths.values()) {
        let wave;
        try {
          wave = await openMeetingWave(file);
          data.duration_ms = Math.max(data.duration_ms ?? 0, durationMs(wave.length, wave.sampleRate));
        } catch (error) { if (!['bad_audio', 'ENOENT'].includes(error.code)) throw error; }
        finally { await wave?.close(); }
      }
    }
    return { ...data, id, has_audio: paths.size > 0 };
  }

  async function get(id, measure = true) {
    const dir = await room(id);
    const paths = await audioPaths(dir.path);
    return { dir, paths, record: await read(id, dir, paths, measure) };
  }

  async function eachRoom(fn) {
    if (!await hasRoot()) return;
    for (const item of await readdir(root, { withFileTypes: true })) {
      if (!item.isDirectory() || !MEETING_ID_RE.test(item.name)) continue;
      try { await fn(item.name); }
      catch (error) {
        if (error.code !== 'not_found') log({ route: '/v1/meetings/:id', code: 'meeting_read_failed' });
      }
    }
  }

  // Khôi phục trạng thái trước mọi thao tác. Không lặp lại STT khi người dùng chưa chọn thử lại.
  const ready = lock(() => eachRoom(async (id) => {
    const { dir, record } = await get(id, false);
    if (record.status === 'processing') await save(dir.path, { ...record, status: 'failed', error: interrupted });
  }));
  ready.catch(() => log({ route: '/v1/meetings', code: 'meeting_recovery_failed' }));

  async function run({ id, options }) {
    const sources = [];
    let speakerModel;
    const abort = () => shutdown.signal.throwIfAborted();
    try {
      abort();
      const { paths } = await lock(() => get(id, false));
      if (!paths.size) throw noAudio();
      for (const [name, path] of paths) sources.push({ name, wave: await openMeetingWave(path) });
      const size = sources.reduce((total, { wave }) => total + wave.length, 0);
      if (!size) throw meetingError('bad_audio', 'Các tệp âm thanh cuộc họp đều rỗng.');
      const duration = Math.max(...sources.map(({ wave }) => durationMs(wave.length, wave.sampleRate)));
      await ensure(options);
      let diarizationState = null;
      if (paths.has('system.wav')) {
        try {
          speakerModel = await diarization.open();
          diarizationState = speakerModel ? 'ok' : 'missing_model';
        } catch { diarizationState = 'failed'; }
      }
      const segments = [];
      let done = 0;
      let lastProgress = 0;
      for (const { name, wave } of sources) {
        const sampleRate = wave.sampleRate;
        const step = WINDOW_SECONDS * sampleRate;
        for (let offset = 0; offset < wave.length;) {
          abort();
          const samples = await wave.read(offset, Math.min(step, wave.length - offset));
          let turns = [];
          if (name === 'system.wav' && speakerModel && !isSilence(samples, sampleRate)) {
            try {
              turns = (await speakerModel.process(samples)).map(({ start, end, speaker }) => ({ start: Math.round(start * sampleRate), end: Math.round(end * sampleRate), speaker })).sort((a, b) => a.start - b.start);
            } catch {
              diarizationState = 'failed';
              await speakerModel.close();
              speakerModel = null;
            }
          }
          for (const range of segmentRanges(samples, sampleRate)) {
            const slices = name === 'mic.wav' ? [{ ...range, speaker: SELF }] : speakerRanges(range, turns, sampleRate);
            for (const { start, end, speaker } of slices) {
              abort();
              const text = (await recognize(options, samples.subarray(start, end), sampleRate)).trim();
              if (text) segments.push({ start_ms: durationMs(offset + start, sampleRate), end_ms: durationMs(offset + end, sampleRate), speaker, text });
            }
          }
          offset += samples.length;
          done += samples.length;
          // Stamps theo % thay vì ghi lại metadata mỗi câu.
          const progress = Math.floor(100 * done / size) / 100;
          if (progress > lastProgress && progress < 1) {
            lastProgress = progress;
            await patch(id, { progress, duration_ms: duration, diarization: diarizationState });
          }
        }
      }
      abort();
      if (diarizationState === 'failed') for (const s of segments) if (s.speaker !== SELF) s.speaker = OTHER;
      segments.sort((a, b) => a.start_ms - b.start_ms || a.end_ms - b.end_ms);
      const speakers = [...new Set(segments.map((s) => s.speaker))].map((id) => ({ id, name: DEFAULT_SPEAKERS[id] ?? `Người ${id.slice('system-'.length)}` }));
      await patch(id, { status: 'done', progress: 1, duration_ms: duration, segments, speakers, diarization: diarizationState });
    } catch (error) {
      const known = ['bad_audio', 'audio_missing', 'model_unavailable', 'timeout', 'bad_request'].includes(error.code);
      const details = closed ? interrupted : known ? { code: error.code, message: error.message } : { code: 'internal', message: 'Không chép lời được cuộc họp.' };
      await patch(id, { status: 'failed', error: details }).catch(() => log({ route: '/v1/meetings/:id', code: 'meeting_write_failed' }));
    } finally {
      await Promise.allSettled([...sources.map(({ wave }) => wave.close()), speakerModel?.close()]);
    }
  }

  async function patch(id, changes) {
    return lock(async () => {
      const { dir, record } = await get(id, false);
      const next = { ...record, ...changes };
      await save(dir.path, next);
      return next;
    });
  }

  async function pump() {
    running = true;
    try {
      while (!closed && queue.length) {
        const job = queue.shift();
        try { await run(job); } finally { active.delete(job.id); }
      }
    } finally { running = false; }
  }

  const full = (record) => ({ ...record, has_summary: record.summary !== null });
  return {
    ready,
    close() { closed = true; shutdown.abort(); },
    diarization,
    list: () => lock(async () => {
      const meetings = [];
      await eachRoom(async (id) => meetings.push(publicRecord((await get(id)).record)));
      return { meetings: meetings.sort((a, b) => b.created_at.localeCompare(a.created_at) || b.id.localeCompare(a.id)) };
    }),
    get: (id) => lock(async () => full((await get(id)).record)),
    process: (id, options) => lock(async () => {
      const { dir, record, paths } = await get(id, false);
      if (closed || active.has(id) || summaries.has(id) || record.status === 'processing') throw busy();
      if (paths.size === 0) throw noAudio();
      const next = { ...record, status: 'processing', progress: 0, segments: [], speakers: [], summary: null, diarization: null, error: null };
      await save(dir.path, next);
      active.add(id);
      queue.push({ id, options });
      if (!running) void pump();
      return full(next);
    }),
    update: (id, body) => lock(async () => {
      const { dir, record } = await get(id, false);
      if (!body || typeof body !== 'object' || Array.isArray(body) || Object.keys(body).some((key) => !['title', 'speakers'].includes(key))) throw meetingError('bad_request', 'Cần JSON {title?,speakers?}.');
      const { title, speakers } = body;
      if (title !== undefined && title !== null && (typeof title !== 'string' || title.length > 200)) throw meetingError('bad_request', 'Tiêu đề phải là chuỗi tối đa 200 ký tự hoặc null.');
      if (title !== undefined) record.title = title?.trim() || null;
      if (speakers !== undefined) {
        if (active.has(id) || summaries.has(id)) throw busy();
        const names = new Map();
        const ids = new Set(record.speakers.map((s) => s.id));
        if (!Array.isArray(speakers) || speakers.some((s) => {
          if (!s || !ids.has(s.id) || names.has(s.id) || typeof s.name !== 'string' || !s.name.trim() || s.name.length > 80) return true;
          names.set(s.id, s.name.trim());
          return false;
        })) throw meetingError('bad_request', 'Tên người nói phải dài 1–80 ký tự với id đang có, không trùng lặp.');
        record.speakers = record.speakers.map((s) => names.has(s.id) ? { id: s.id, name: names.get(s.id) } : s);
      }
      await save(dir.path, record);
      return full(record);
    }),
    remove: (id) => lock(async () => {
      if (active.has(id) || summaries.has(id)) throw busy();
      const { dir } = await get(id, false);
      await rm(dir.path, { recursive: true });
      return { ok: true, deleted: 1 };
    }),
    removeAudio: (id) => lock(async () => {
      if (active.has(id)) throw busy();
      const { dir, paths, record } = await get(id);
      // Phiên recorded chưa có metadata: lưu trạng thái trước khi xóa nguồn duy nhất.
      if (record.status === 'recorded' && paths.size) await save(dir.path, record);
      for (const file of paths.values()) await rm(file);
      return { ok: true, deleted: paths.size };
    }),
    async summary(id) {
      const record = await lock(async () => {
        const { record } = await get(id, false);
        if (active.has(id) || summaries.has(id)) throw busy();
        if (record.status !== 'done' || !record.segments.length) throw meetingError('bad_request', 'Cuộc họp chưa có bản chép lời để tóm tắt.');
        if (!callLlm) throw meetingError('rewrite_unavailable', 'Chưa cấu hình LLM cho tóm tắt cuộc họp.');
        summaries.add(id);
        return record;
      });
      try {
        const signal = AbortSignal.any([AbortSignal.timeout(295_000), shutdown.signal]);
        let summary;
        try { summary = await summarizeMeeting(record, callLlm(), signal); }
        catch (error) {
          if (signal.aborted) throw meetingError('timeout', 'Tóm tắt cuộc họp đã dừng hoặc quá thời gian.');
          throw error;
        }
        return full(await patch(id, { summary }));
      } finally { summaries.delete(id); }
    },
  };
}
