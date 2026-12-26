import { decodeAudio, durationMs } from '../stt/audio.js';
import { transcribeSegments } from '../files/segments.js';
import { MEETING_ID_RE } from '../meeting/index.js';

const MAX_SEGMENT_AUDIO_SECONDS = 600;

export function extraRoutes({ HttpError, sendJson, readBody, readJson, maxAudioBytes, maxJsonBytes, requestTimeoutMs, speechOptions, enqueue, stt, recognizeSegment, meetings, localLlm }) {
  let llmPullProgress;

  async function segments(req, res, url, entry) {
    const { model, lang } = speechOptions(url);
    const offset = url.searchParams.get('offset_ms') ?? '0';
    const offsetMs = Number(offset);
    if (!/^\d+$/.test(offset) || !Number.isSafeInteger(offsetMs + MAX_SEGMENT_AUDIO_SECONDS * 1000)) {
      throw new HttpError('bad_request', 'offset_ms phải là số nguyên mili giây không âm.');
    }
    const wave = decodeAudio(await readBody(req, maxAudioBytes), req.headers['content-type']);
    const audioMs = durationMs(wave.samples.length, wave.sampleRate);
    entry.model = model;
    entry.audio_ms = audioMs;
    if (wave.samples.length > MAX_SEGMENT_AUDIO_SECONDS * wave.sampleRate) throw new HttpError('too_long', 'Âm thanh làm phụ đề tối đa 10 phút.');
    const controller = new AbortController();
    const deadline = AbortSignal.timeout(Math.max(300_000, requestTimeoutMs));
    res.once('close', () => controller.abort());
    const signal = AbortSignal.any([controller.signal, deadline]);
    try {
      await enqueue(() => { signal.throwIfAborted(); return stt.ensure(model, { language: lang }); }, true);
      const out = await transcribeSegments(wave, (pcm, rate) => recognizeSegment(model, lang, pcm, rate, signal), offsetMs);
      signal.throwIfAborted();
      sendJson(res, 200, { segments: out, audio_ms: audioMs });
      entry.status = 200;
    } catch (error) {
      if (deadline.aborted) throw new HttpError('timeout', 'Tạo phụ đề quá thời gian.');
      throw error;
    }
  }

  async function meeting(req, res, url, entry) {
    if (!meetings) throw new HttpError('internal', 'Chưa cấu hình thư mục cuộc họp.');
    const pathname = url.pathname;
    let result;
    let status = 200;
    if (pathname === '/v1/meetings') {
      if (req.method !== 'GET') throw new HttpError('bad_request', 'Chỉ hỗ trợ GET.', 405);
      result = await meetings.list();
    } else if (pathname === '/v1/meetings/diarization') {
      if (req.method !== 'GET') throw new HttpError('bad_request', 'Chỉ hỗ trợ GET.', 405);
      result = await meetings.diarization.status();
    } else if (pathname === '/v1/meetings/diarization/pull') {
      if (req.method !== 'POST') throw new HttpError('bad_request', 'Chỉ hỗ trợ POST.', 405);
      const controller = new AbortController();
      res.once('close', () => controller.abort());
      result = await meetings.diarization.pull(controller.signal);
    } else {
      const [id, action, ...rest] = pathname.slice('/v1/meetings/'.length).split('/');
      if (!MEETING_ID_RE.test(id) || rest.length) throw new HttpError('not_found', 'Không có đường dẫn cuộc họp này.');
      try {
        if (action === 'process' || action === 'summary') {
          if (req.method !== 'POST') throw new HttpError('bad_request', 'Chỉ hỗ trợ POST.', 405);
          if (action === 'process') {
            result = await meetings.process(id, speechOptions(url));
            status = 202;
          } else result = await meetings.summary(id);
        } else if (action === 'audio') {
          if (req.method !== 'DELETE') throw new HttpError('bad_request', 'Chỉ hỗ trợ DELETE.', 405);
          result = await meetings.removeAudio(id);
        } else if (action !== undefined) {
          throw new HttpError('not_found', 'Không có đường dẫn cuộc họp này.');
        } else if (req.method === 'GET') result = await meetings.get(id);
        else if (req.method === 'PUT') result = await meetings.update(id, await readJson(req, maxJsonBytes));
        else if (req.method === 'DELETE') result = await meetings.remove(id);
        else throw new HttpError('bad_request', 'Chỉ hỗ trợ GET, PUT hoặc DELETE.', 405);
      } catch (error) {
        if (error.code === 'busy') throw new HttpError('busy', error.message, 409);
        throw error;
      }
    }
    sendJson(res, status, result);
    entry.status = status;
  }

  async function llm(req, res, url, entry) {
    if (!localLlm) throw new HttpError('local_llm_missing', 'Chưa cấu hình LLM chạy trong máy.');
    const suffix = url.pathname.slice('/v1/llm/local'.length);
    let result;
    if (!suffix) {
      if (req.method !== 'GET') throw new HttpError('bad_request', 'Chỉ hỗ trợ GET.', 405);
      result = await localLlm.status();
      if (llmPullProgress?.total > 0 && result.pulling_model) result = { ...result, pull_progress: llmPullProgress };
    } else if (suffix === '/pull') {
      if (req.method !== 'POST') throw new HttpError('bad_request', 'Chỉ hỗ trợ POST.', 405);
      const body = await readJson(req, maxJsonBytes);
      if (!body || typeof body.id !== 'string') throw new HttpError('bad_request', 'Cần JSON dạng {"id":"…"} để tải model.');
      if (llmPullProgress) throw new HttpError('local_llm_busy', 'Đang tải một model LLM khác.');
      const controller = new AbortController();
      res.once('close', () => controller.abort());
      llmPullProgress = { done: 0, total: 0 };
      try {
        result = await localLlm.pull(body.id, { signal: controller.signal, onProgress(done, total) { llmPullProgress = { done, total }; } });
      } finally { llmPullProgress = undefined; }
    } else {
      if (req.method !== 'DELETE') throw new HttpError('bad_request', 'Chỉ hỗ trợ DELETE.', 405);
      const id = suffix.slice(1);
      if (!/^[a-zA-Z0-9_-]{1,80}$/.test(id)) throw new HttpError('bad_request', 'Id model LLM không hợp lệ.');
      result = await localLlm.remove(id);
    }
    sendJson(res, 200, result);
    entry.status = 200;
  }

  return { segments, meeting, llm };
}
