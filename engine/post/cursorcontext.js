// Chỉ dùng chữ quanh con trỏ để sửa cách viết và nối văn bản, không đưa thêm từ vào kết quả.
import { capitalize } from './text.js';

// Giữ nguyên cấu trúc từ ghép của định danh; dấu chấm kết câu không thuộc định danh.
const WORD = /[\p{L}\p{M}\p{N}_]+(?:[.-][\p{L}\p{M}\p{N}_]+)*/gu;
const titleCase = (word) => /^\p{Lu}\p{Ll}[\p{Ll}\p{M}]*$/u.test(word);
const identifier = (word) => /^[a-z0-9_.-]+$/i.test(word) && /[_.\d-]|.[A-Z]/.test(word);
const nameKey = (word) => word.normalize('NFD').replace(/\p{M}/gu, '').toLowerCase().replace(/đ/g, 'd');
const isAdjacent = (text, a, b) => /^[ \t]+$/.test(text.slice(a.index + a[0].length, b.index));

/**
 * Chỉ hai hay nhiều từ viết hoa liền nhau hoặc định danh mới là bằng chứng đủ mạnh.
 * @param {string} context
 * @param {Map<string, string[]>} names
 * @param {Set<string>} titles Các cách viết hoa có sẵn giữa câu, chỉ dùng để không hạ chữ hoa.
 */
function collectNames(context, names, titles) {
  const words = [...context.matchAll(WORD)];
  for (let i = 0; i < words.length; i++) {
    const first = words[i][0];
    if (identifier(first)) names.set(nameKey(first), [first]);
    if (!titleCase(first)) continue;
    if (!SENTENCE_START.test(context.slice(0, words[i].index))) titles.add(first);
    const parts = [first];
    for (let j = i + 1; j < words.length && titleCase(words[j][0]) && isAdjacent(context, words[j - 1], words[j]); j++) {
      parts.push(words[j][0]);
    }
    if (parts.length >= 2) names.set(parts.map(nameKey).join(' '), parts);
    i += parts.length - 1;
  }
}

const OPEN_END = /[(\[\{“‘«‹]$/u;
const SENTENCE_START = /(?:^|[.!?…\r\n][)\]”’»"']*)[ \t]*[(\[\{“‘«‹"']*[ \t]*$/u;
const NEEDS_SPACE = /[\p{L}\p{M}\p{N},.;:!?…%)\]}”’»›"']$/u;

/** Có phải dấu nháy thẳng ở cuối là dấu mở (không phải dấu đóng hoặc dấu nháy trong từ)? */
function opensQuote(before) {
  const last = before.at(-1);
  return (last === '"' || last === "'") && (before.length === 1 || /[\s([{=:]/u.test(before.at(-2)));
}

/**
 * @param {string} text
 * @param {{ before?: string, after?: string }} context
 * @returns {{ text: string, applied: {type: 'cursor_context', from: string, to: string}[] }}
 */
export function applyCursorContext(text, { before = '', after = '' }) {
  if (!text.trim()) return { text, applied: [] };
  before = before.slice(-1000);
  after = after.slice(0, 300);
  const names = new Map();
  const titles = new Set();
  collectNames(after, names, titles);
  collectNames(before, names, titles);
  let maxParts = 0;
  for (const parts of names.values()) maxParts = Math.max(maxParts, parts.length);

  const words = [...text.matchAll(WORD)];
  let out = '';
  let pos = 0;
  for (let i = 0; i < words.length;) {
    const first = words[i];
    let key = nameKey(first[0]);
    let parts = names.get(key);
    for (let j = i + 1; j < Math.min(words.length, i + maxParts) && isAdjacent(text, words[j - 1], words[j]); j++) {
      key += ` ${nameKey(words[j][0])}`;
      parts = names.get(key) ?? parts;
    }
    if (parts) {
      for (const part of parts) {
        const word = words[i++];
        out += text.slice(pos, word.index) + part;
        pos = word.index + word[0].length;
      }
    } else {
      let word = first[0];
      if (i === 0 && /^\s*[(\[\{“‘«‹"']*\s*$/u.test(text.slice(0, first.index)) && !identifier(word)) {
        const properName = titles.has(word)
          || (titleCase(word) && words.length > 1 && titleCase(words[1][0]) && isAdjacent(text, first, words[1]));
        if (SENTENCE_START.test(before) || /^\s*[\r\n]\s*/u.test(text)) word = capitalize(word);
        else if (!properName) word = word.replace(/^\p{Lu}/u, (c) => c.toLowerCase());
      }
      out += text.slice(pos, first.index) + word;
      pos = first.index + first[0].length;
      i++;
    }
  }
  out += text.slice(pos);
  if (NEEDS_SPACE.test(before) && !opensQuote(before) && /^[\p{L}\p{M}\p{N}([{“‘«‹"']/u.test(out)) out = ` ${out}`;
  if (/^[\p{L}\p{N}]/u.test(after) && !/\s$/u.test(out) && !OPEN_END.test(out) && !opensQuote(out)) out += ' ';
  return { text: out, applied: out === text ? [] : [{ type: 'cursor_context', from: text, to: out }] };
}
