// Chỉ sửa văn bản vừa dán khi cả câu là lệnh và tìm được đích; nếu không, giữ lời nói như bình thường.
import { tokenize } from './text.js';
import { syllableDistance, phraseDistance } from './phonetic.js';

const MAX_COMMAND_WORDS = 14;
const FUZZY_MAX = 0.25;
/** Một âm tiết thì gần âm là chuyện thường ("nút"/"nước"), nên chỉ nhận khi gần như trùng. */
const FUZZY_MAX_SINGLE = 0.1;
const verbs = new Set(['đổi', 'sửa', 'thay']);
const removeVerbs = new Set(['bỏ', 'xoá', 'xóa']);
const clauseBreak = /[\r\n;]|[.!?…](?=\s|$)|,(?!\d)|\s(?:và|rồi)\s+(?:đổi|sửa|thay|bỏ|xoá|xóa|viết hoa)(?=\s)/iu;
const sentenceEnd = /[.!?…]+[)\]”’»"']*(?=\s|$)|\r?\n/gu;

/**
 * Tìm từ/cụm từ nguyên vẹn; khoảng trắng trong đích không thể nuốt dấu câu hay một phần định danh.
 * @param {string} previous @param {ReturnType<typeof tokenize>} tokens
 * @param {string} a @param {boolean} fuzzy
 */
function locate(previous, tokens, a, fuzzy) {
  const want = tokenize(a);
  if (!want.length) return null;
  const gaps = want.slice(1).map((word, i) => a.slice(want[i].end, word.start).trim());
  const lower = fuzzy ? want.map((word) => word.lower.normalize('NFC')) : null;
  let best = null;
  for (let i = tokens.length - want.length; i >= 0; i--) {
    const start = tokens[i].start;
    const end = tokens[i + want.length - 1].end;
    if (gaps.some((gap, j) => previous.slice(tokens[i + j].end, tokens[i + j + 1].start).trim() !== gap)) continue;
    if (!fuzzy) {
      if (want.every((word, j) => tokens[i + j].folded === word.folded)) return { start, end, distance: 0 };
    } else {
      if (gaps.some(Boolean) || /[^\p{L}\p{M}\s]/u.test(a) || /[^\p{L}\p{M}\s]/u.test(previous.slice(start, end))) continue;
      const distance = want.length === 1
        ? syllableDistance(lower[0], tokens[i].lower.normalize('NFC'))
        : phraseDistance(lower, tokens.slice(i, i + want.length).map((word) => word.lower.normalize('NFC')));
      if (distance <= (want.length === 1 ? FUZZY_MAX_SINGLE : FUZZY_MAX) && (!best || distance < best.distance)) best = { start, end, distance };
    }
  }
  return best;
}

const startsSentence = (left) => /(?:^|[\r\n]|[.!?…][)\]”’»"']*\s+)[ \t]*[([{“‘«"']*\s*$/u.test(left);
const capSentence = (str) => str.replace(/^(\s*[([{“‘«"']*\s*)(\p{L}[\p{L}\p{M}\d_.-]*)/u, (whole, opening, word) => (
  // Không đổi các tên kỹ thuật có kiểu viết sẵn, kể cả khi đứng đầu câu.
  /^[a-z\d_.-]+$/i.test(word) && /[_.\d-].|.[A-Z]/.test(word) ? whole : opening + word[0].toUpperCase() + word.slice(1)
));

/** Bỏ đúng phần khớp, chỉ dọn dấu câu và khoảng trắng quanh vết cắt. */
function cut(previous, start, end) {
  const left = previous.slice(0, start);
  let right = previous.slice(end);
  if (startsSentence(left)) {
    const ending = /^[ \t]*[,;:]*[ \t]*[.!?…]+[)\]”’»"']*/u.exec(right);
    if (ending) {
      const prefix = left.replace(/[([{“‘«"']+$/u, '').trimEnd();
      right = right.slice(ending[0].length);
      return prefix ? (right.trim() ? prefix + right : prefix) : right.trimStart();
    }
    right = capSentence(right.replace(/^[ \t]*[,;:]?[ \t]*/u, ''));
    return left + right;
  }
  const prefix = left.replace(/[ \t]+$/u, '');
  right = right.replace(/^[ \t]+/u, '');
  if (!right || /^[,.;:!?…\r\n)\]”’»]/u.test(right)) return prefix.replace(/[,;:]$/u, '') + right;
  return prefix + (/[([{“‘«\r\n]$/u.test(prefix) ? '' : ' ') + right;
}

/** Giữ phần trước câu cuối, kể cả câu có dấu kết đi kèm dấu ngoặc kép. */
function withoutLastSentence(previous) {
  const trimmed = previous.trimEnd();
  let end = 0;
  for (const match of trimmed.matchAll(sentenceEnd)) {
    const next = match.index + match[0].length;
    if (next < trimmed.length) end = next;
  }
  return trimmed.slice(0, end).trimEnd();
}

/**
 * @param {string} text Câu vừa nói.
 * @param {string} previous Văn bản vừa dán.
 * @returns {{ text: string, op: 'replace'|'remove'|'capitalize' } | null}
 */
export function voiceEdit(text, previous) {
  if (!previous.trim()) return null;
  const command = text.normalize('NFC').trim().replace(/[.!…]+$/u, '').trimEnd();
  if (clauseBreak.test(command) || tokenize(command).length > MAX_COMMAND_WORDS) return null;
  const head = /^(\p{L}+)\s+(.+)$/u.exec(command);
  if (!head) return null;
  const verb = head[1].toLowerCase();
  const rest = head[2];
  const writing = verb === 'viết' && /^hoa\s+/iu.test(rest);
  if (!verbs.has(verb) && !removeVerbs.has(verb) && !writing) return null;
  const tokens = tokenize(previous);

  if (verbs.has(verb)) {
    const splits = [...rest.matchAll(/\s+(?:thành|bằng)(?=\s)/giu)].reverse();
    for (const fuzzy of [false, true]) {
      let best = null;
      for (const split of splits) {
        const a = rest.slice(0, split.index).trimEnd();
        const b = rest.slice(split.index + split[0].length).trimStart();
        const hit = locate(previous, tokens, a, fuzzy);
        if (hit && (!best || hit.distance < best.distance)) best = { ...hit, b };
        if (best && !fuzzy) break; // A dài nhất khớp đúng.
      }
      if (best) {
        const left = previous.slice(0, best.start);
        const replacement = startsSentence(left) ? capSentence(best.b) : best.b;
        return { text: left + replacement + previous.slice(best.end), op: 'replace' };
      }
    }
    return null;
  }

  if (removeVerbs.has(verb)) {
    const target = rest.toLowerCase().replace(/\s+/gu, ' ');
    if (/^câu vừa (?:rồi|nói)$/.test(target)) return { text: '', op: 'remove' };
    if (/^câu cuối(?: cùng)?$/.test(target)) return { text: withoutLastSentence(previous), op: 'remove' };
    if (/^(?:từ|chữ) cuối(?: cùng)?$/.test(target)) {
      const last = tokens.at(-1);
      return last ? { text: cut(previous, last.start, last.end), op: 'remove' } : null;
    }
    const hit = locate(previous, tokens, rest, false) ?? locate(previous, tokens, rest, true);
    return hit ? { text: cut(previous, hit.start, hit.end), op: 'remove' } : null;
  }

  const a = rest.replace(/^hoa\s+/iu, '');
  const hit = locate(previous, tokens, a, false) ?? locate(previous, tokens, a, true);
  if (!hit) return null;
  const span = previous.slice(hit.start, hit.end).replace(/(^|\s)(\p{L})/gu, (_, space, letter) => space + letter.toUpperCase());
  return { text: previous.slice(0, hit.start) + span + previous.slice(hit.end), op: 'capitalize' };
}
