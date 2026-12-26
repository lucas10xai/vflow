import { SILENCE_DBFS } from '../stt/audio.js';

const MAX_SECONDS = 12;
const FRAME_SECONDS = 0.02;
const PAUSE_SECONDS = 0.3;
const THRESHOLD = 10 ** (SILENCE_DBFS / 10);

/** Khoảng [start, end) theo mẫu. Bỏ im lặng đầu/cuối, cắt ở khoảng lặng từ 300 ms;
 * nếu nói liên tục quá 12 giây thì ưu tiên mốc lặng ngắn trong 3 giây cuối. */
export function* segmentRanges(samples, sampleRate) {
  const frame = Math.max(1, Math.round(sampleRate * FRAME_SECONDS));
  const limit = MAX_SECONDS * sampleRate;
  const pause = PAUSE_SECONDS * sampleRate;
  let start = -1;
  let lastVoice = 0;
  let cutStart = -1;
  let cutEnd = -1;
  for (let i = 0; i < samples.length; i += frame) {
    const end = Math.min(i + frame, samples.length);
    let power = 0;
    for (let j = i; j < end; j++) power += samples[j] ** 2;
    if (power < THRESHOLD * (end - i)) {
      if (start >= 0 && end - lastVoice >= pause) {
        yield { start, end: lastVoice };
        start = -1;
        cutEnd = -1;
      }
      continue;
    }
    if (start === -1) start = i;
    else if (i > lastVoice && lastVoice - start >= limit - 3 * sampleRate) {
      cutEnd = lastVoice;
      cutStart = i;
    }
    if (end - start > limit) {
      const atPause = cutEnd > start;
      yield { start, end: atPause ? cutEnd : i };
      start = atPause ? cutStart : i;
      cutEnd = -1;
    }
    lastVoice = end;
  }
  if (start >= 0) yield { start, end: lastVoice };
}

/** @param {{samples: Float32Array,sampleRate:number}} wave
 * @param {(samples:Float32Array, sampleRate:number) => Promise<string>} recognize
 * @param {number} offsetMs */
export async function transcribeSegments({ samples, sampleRate }, recognize, offsetMs = 0) {
  const segments = [];
  for (const { start, end } of segmentRanges(samples, sampleRate)) {
    const text = (await recognize(samples.subarray(start, end), sampleRate)).trim();
    if (!text) continue;
    segments.push({ start_ms: offsetMs + Math.round(start * 1000 / sampleRate), end_ms: offsetMs + Math.round(end * 1000 / sampleRate), text });
  }
  return segments;
}

function timestamp(ms, separator) {
  const pad = (n, len = 2) => String(n).padStart(len, '0');
  return `${pad(Math.floor(ms / 3600000))}:${pad(Math.floor(ms / 60000) % 60)}:${pad(Math.floor(ms / 1000) % 60)}${separator}${pad(ms % 1000, 3)}`;
}

/** @param {{start_ms:number,end_ms:number,text:string}[]} segments
 * @param {'srt'|'vtt'|'txt'} format */
export function formatSegments(segments, format) {
  if (format === 'txt') return segments.map(({ text }) => text + '\n').join('');
  if (format !== 'srt' && format !== 'vtt') throw new RangeError('Định dạng phụ đề không hợp lệ.');
  const srt = format === 'srt';
  const sep = srt ? ',' : '.';
  return (srt ? '' : 'WEBVTT\n\n') + segments.map(({ start_ms, end_ms, text }, i) => {
    // Phụ đề không cho dòng rỗng giữa một cue. VTT coi <, >, & là markup.
    const line = text.replace(/\r?\n\s*\r?\n/g, '\n').trim();
    const cue = srt ? line : line.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');
    return `${srt ? `${i + 1}\n` : ''}${timestamp(start_ms, sep)} --> ${timestamp(end_ms, sep)}\n${cue}\n\n`;
  }).join('');
}
