// Chuẩn hoá số tiếng Việt theo ngữ pháp đọc số; ưu tiên giữ nguyên khi có nhiều cách hiểu.
import { tokenize } from './text.js';

const DIGITS = new Map(['không', 'một', 'hai', 'ba', 'bốn', 'năm', 'sáu', 'bảy', 'tám', 'chín'].map((word, n) => [word, n]));
DIGITS.set('bẩy', 7);
const SCALES = new Map([['nghìn', 1_000n], ['ngàn', 1_000n], ['triệu', 1_000_000n], ['tỷ', 1_000_000_000n], ['tỉ', 1_000_000_000n]]);
const FILLERS = new Set(['linh', 'lẻ']);
const NUMERIC_WORDS = new Set([...DIGITS.keys(), ...SCALES.keys(), ...FILLERS, 'mười', 'mươi', 'chục', 'trăm', 'mốt', 'tư', 'lăm', 'nhăm', 'hăm']);
const TU_COMPOUNDS = new Set(['bản', 'cách', 'chất', 'duy', 'gia', 'hữu', 'lệnh', 'liệu', 'lợi', 'nhân', 'pháp', 'sản', 'thế', 'thục', 'tình', 'trang', 'tưởng', 'vấn']);
const HESITATIONS = new Set(['à', 'ờ', 'ơ', 'ừ', 'ừm']);
const TIME_FOLLOWS = new Set(['sáng', 'trưa', 'chiều', 'tối', 'đêm', 'khuya', 'nhé', 'nha']);
const DATE_LEADS = new Set(['vào', 'từ', 'đến', 'tới', 'cuối', 'đầu', 'giữa', 'sang', 'trong', 'khoảng']);
const HORIZONTAL = /^[\t\p{Zs}]+$/u;
const ATTACHED = /[\p{L}\p{M}\p{N}_@/\\-]/u;

/** @typedef {{ end: number, value: number }} Small */
/** @typedef {{ end: number, value: bigint }} Integer */
/** @typedef {{ start: number, end: number, to: string }} Part */

/** @param {string[]} words @param {number} i */
function digit(words, i) {
  return words[i] === 'tư' && !TU_COMPOUNDS.has(words[i + 1]) ? 4 : DIGITS.get(words[i]);
}

/** @param {string[]} words @param {number} i @returns {Small|null} */
function readTens(words, i) {
  const head = words[i];
  const units = DIGITS.get(head) ?? 0;
  const next = words[i + 1];
  if (units >= 1 && next === 'chục') return { end: i + 2, value: units * 10 };
  const base = head === 'mười' ? 10 : head === 'hăm' ? 20 : units >= 2 && next === 'mươi' ? units * 10 : 0;
  if (base === 0) return null;
  const tail = i + (head === 'mười' || head === 'hăm' ? 1 : 2);
  const word = words[tail];
  // "Hai mươi năm" là 20 năm; số 25 dùng lăm/nhăm. "Tư thế", "tư vấn"... không là số.
  const last = word === 'lăm' || word === 'nhăm' ? 5 : word === 'mốt' && base !== 10 ? 1 : word === 'năm' ? 0 : digit(words, tail) ?? 0;
  if (last > 0) return { end: tail + 1, value: base + last };
  return head === 'hăm' ? null : { end: tail, value: base };
}

/** @param {string[]} words @param {number} i @param {boolean} lowerGroup @returns {Small|null} */
function readGroup(words, i, lowerGroup) {
  const unit = digit(words, i);
  const explicit = DIGITS.has(words[i]) && (unit > 0 || lowerGroup) && words[i + 1] === 'trăm';
  const implied = words[i] === 'trăm';
  if (explicit || implied || (lowerGroup && FILLERS.has(words[i]))) {
    const tail = i + (explicit ? 2 : implied ? 1 : 0);
    const hundreds = explicit ? unit * 100 : implied ? 100 : 0;
    if (FILLERS.has(words[tail])) {
      const last = digit(words, tail + 1) ?? 0;
      if (last > 0) return { end: tail + 2, value: hundreds + last };
    } else {
      const tens = readTens(words, tail);
      if (tens) return { end: tens.end, value: hundreds + tens.value };
    }
    if (explicit) return { end: tail, value: hundreds };
    // "Trăm phần trăm", "trăm năm"... không có đủ ngữ cảnh để đổi.
    return null;
  }
  return readTens(words, i) ?? (unit === undefined ? null : { end: i + 1, value: unit });
}

/** @param {string[]} words @param {number} i */
function scaleAt(words, i) {
  const scale = SCALES.get(words[i]);
  if (!scale) return null;
  const billion = SCALES.get(words[i + 1]);
  return scale < 1_000_000_000n && billion === 1_000_000_000n
    ? { end: i + 2, value: scale * billion }
    : { end: i + 1, value: scale };
}

/** @param {string[]} words @param {number} start @returns {Integer|null} */
function readInteger(words, start) {
  let value = 0n;
  let previousScale = null;
  let end = start;
  for (;;) {
    const group = readGroup(words, end, previousScale !== null);
    if (!group) break;
    const scale = scaleAt(words, group.end);
    if (!scale) {
      // Không đoán "hai nghìn ba" (2.003 hay 2.300) hoặc "hai triệu năm trăm" (thiếu đơn vị).
      if (previousScale !== null && group.value !== 0 && ((previousScale > 1_000n && words[end] !== 'không') || group.end === end + 1)) break;
      return { end: group.end, value: value + BigInt(group.value) };
    }
    if (group.value === 0 || (previousScale !== null && scale.value >= previousScale)) break;
    value += BigInt(group.value) * scale.value;
    previousScale = scale.value;
    end = scale.end;
  }
  return end === start ? null : { end, value };
}

/** @param {string[]} words @param {number} i */
function readDigitRun(words, i) {
  let end = i;
  let value = '';
  for (let n; (n = digit(words, end)) !== undefined; end++) value += n;
  return { end, value };
}

/** @param {string[]} words @param {number} i */
function isNumericContinuation(words, i) {
  const word = words[i];
  if (!NUMERIC_WORDS.has(word)) return false;
  const next = words[i + 1];
  if (next === 'phẩy' || next === 'rưỡi' || (next === 'phần' && words[i + 2] === 'trăm')) return true;
  // Từ chỉ năm hoặc phủ định có thể theo một số hoàn chỉnh, không phải hàng đơn vị.
  return !((word === 'năm' || word === 'không') && !NUMERIC_WORDS.has(next));
}

/** @param {string[]} words @param {number} i @param {number} max */
function readWithin(words, i, max) {
  const result = readGroup(words, i, false);
  return result && result.value <= max && !SCALES.has(words[result.end]) ? result : null;
}

/** @param {number} start @param {{end:number, value:number|bigint|string}} number @returns {Part} */
function part(start, number) {
  return { start, end: number.end, to: String(number.value) };
}

/** @param {string[]} words @param {number} i @returns {Part|null} */
function readYear(words, i) {
  const number = readInteger(words, i);
  if (number && number.value >= 1000n && number.value <= 9999n && !NUMERIC_WORDS.has(words[number.end])) {
    return part(i, number);
  }
  const digits = readDigitRun(words, i);
  return digits.value.length === 4 && digits.value[0] !== '0' && !isNumericContinuation(words, digits.end)
    ? { start: i, end: digits.end, to: digits.value }
    : null;
}

/** @param {string[]} words @param {number} start @returns {Part[]|null} */
function readDate(words, start) {
  const label = words[start];
  let i = start;
  const parts = [];
  if (label === 'ngày') {
    const marked = words[i + 1] === 'mùng' || words[i + 1] === 'mồng';
    const first = i + (marked ? 2 : 1);
    const day = readWithin(words, first, 31);
    if (!day || !day.value || (!marked && words[day.end] !== 'tháng' && day.end < words.length)) return null;
    if (isNumericContinuation(words, day.end)) return null;
    parts.push(part(first, day));
    i = day.end;
  }
  if (words[i] === 'tháng') {
    const month = readWithin(words, i + 1, 12);
    if (!month || !month.value) return parts.length ? parts : null;
    const year = words[month.end] === 'năm' ? readYear(words, month.end + 1) : null;
    // "Tháng năm" cũng chỉ thời gian nói chung; "hai tháng hai tuần" không phải ngày tháng.
    if (!parts.length && !year && ((month.value === 5 && !DATE_LEADS.has(words[i - 1]))
      || NUMERIC_WORDS.has(words[i - 1]) || /^\d+$/u.test(words[i - 1] ?? '')
      || words[i - 1] === 'mỗi' || isNumericContinuation(words, month.end))) return null;
    parts.push(part(i + 1, month));
    if (year) parts.push(year);
  } else if (label === 'năm') {
    const year = readYear(words, start + 1);
    if (year) parts.push(year);
  }
  return parts.length ? parts : null;
}

/** @param {string[]} words @param {number} start @param {Small|null} hour @returns {Part[]|null} */
function readTime(words, start, hour) {
  if (!hour || words[hour.end] !== 'giờ' || hour.value > 23) return null;
  const i = hour.end + 1;
  const parts = [part(start, hour)];
  if (words[i] === 'rưỡi') {
    parts.push({ start: i, end: i + 1, to: '30' });
  } else {
    // Với phút, "không năm", "lẻ năm" là 05, không phải hai nhóm số rời.
    const unit = (words[i] === 'không' || FILLERS.has(words[i]) ? digit(words, i + 1) : undefined) ?? 0;
    const minute = unit > 0 ? { end: i + 2, value: unit } : readWithin(words, i, 59);
    if (minute && (minute.end === words.length || words[minute.end] === 'phút' || TIME_FOLLOWS.has(words[minute.end]))) {
      parts.push({ ...part(i, minute), to: String(minute.value).padStart(2, '0') });
    }
  }
  if (!hour.value && parts.length === 1 && words[start - 1] !== 'lúc') return null;
  return parts;
}

/** @param {bigint} number */
function grouped(number) {
  return number.toString().replace(/\B(?=(\d{3})+$)/g, '.');
}

/** @param {string[]} words @param {number} start @param {Integer} integer @param {(i:number,j:number)=>string} between @returns {Part|null} */
function readQuantity(words, start, integer, between) {
  let end = integer.end;
  let value;
  if (words[end] === 'phẩy') {
    const fraction = readDigitRun(words, end + 1);
    const compound = readGroup(words, end + 1, false);
    if (compound && compound.end > fraction.end) {
      fraction.end = compound.end;
      fraction.value = String(compound.value);
    }
    if (!fraction.value) return null;
    const scale = scaleAt(words, fraction.end);
    end = scale?.end ?? fraction.end;
    value = `${grouped(integer.value)},${fraction.value}${scale ? between(fraction.end, scale.end) : ''}`;
  } else if (words[end] === 'rưỡi') {
    if (SCALES.has(words[end - 1])) {
      const unit = readGroup(words, start, false);
      const scale = unit && scaleAt(words, unit.end);
      if (!scale || scale.end !== end) return null;
      value = `${unit.value},5${between(unit.end, end)}`;
    } else if (words[end + 1] === 'phần' && words[end + 2] === 'trăm') {
      value = `${grouped(integer.value)},5`;
    } else {
      return null;
    }
    end++;
  }
  if (isNumericContinuation(words, end) || words[end] === 'phẩy' || words[end] === 'rưỡi') return null;
  const percent = words[end] === 'phần' && words[end + 1] === 'trăm';
  if (percent && words[end + 2] === 'rưỡi') {
    return value === undefined ? { start, end: end + 3, to: `${grouped(integer.value)},5%` } : null;
  }
  if (value === undefined && !percent && integer.value < 10n) return null;
  const isPort = (words[start - 1] === 'cổng' || words[start - 1] === 'port') && integer.value <= 65535n;
  value ??= isPort ? String(integer.value) : grouped(integer.value);
  return { start, end: end + (percent ? 2 : 0), to: percent ? `${value}%` : value };
}

/** @param {string[]} words @param {number} start @param {number} end */
function bordersMixedNumber(words, start, end) {
  return /^\d+$/u.test(words[start - 1] ?? '') || /^\d+$/u.test(words[end] ?? '')
    || (HESITATIONS.has(words[start - 1]) && NUMERIC_WORDS.has(words[start - 2]))
    || (HESITATIONS.has(words[end]) && NUMERIC_WORDS.has(words[end + 1]));
}

/** @param {string} text @param {number} start @param {number} end */
function freeBoundary(text, start, end) {
  return !ATTACHED.test(text[start - 1] ?? '') && !ATTACHED.test(text[end] ?? '')
    && !(text[start - 1] === '.' && ATTACHED.test(text[start - 2] ?? ''))
    && !(text[end] === '.' && ATTACHED.test(text[end + 1] ?? ''));
}

/**
 * @param {string} text
 * @returns {{ text: string, applied: {type:'number', from:string, to:string}[] }}
 */
export function applyNumberFormat(text) {
  text = text.normalize('NFC');
  const tokens = tokenize(text);
  const applied = [];
  let cursor = 0;
  let output = '';
  for (let base = 0; base < tokens.length;) {
    const words = [tokens[base].lower];
    let limit = base + 1;
    while (limit < tokens.length && HORIZONTAL.test(text.slice(tokens[limit - 1].end, tokens[limit].start))) {
      words.push(tokens[limit++].lower);
    }
    const startAt = (i) => tokens[base + i].start;
    const endAt = (i) => tokens[base + i - 1].end;
    for (let i = 0; i < words.length;) {
      let parts = readDate(words, i);
      if (!parts && NUMERIC_WORDS.has(words[i])) {
        const phone = readDigitRun(words, i);
        if (phone.value.length >= 8 && !isNumericContinuation(words, phone.end)) {
          parts = [part(i, phone)];
        } else {
          const integer = readInteger(words, i);
          if (integer) {
            const hour = integer.value <= 23n ? { end: integer.end, value: Number(integer.value) } : null;
            parts = readTime(words, i, hour);
            if (!parts) {
              const quantity = readQuantity(words, i, integer, (from, to) => text.slice(endAt(from), endAt(to)));
              if (quantity) parts = [quantity];
            }
          }
        }
      }
      if (parts) {
        const end = parts.at(-1).end;
        const first = startAt(i);
        const last = endAt(end);
        if (!bordersMixedNumber(words, i, end) && freeBoundary(text, first, last)) {
          let to = '';
          let offset = first;
          for (const edit of parts) {
            to += text.slice(offset, startAt(edit.start)) + edit.to;
            offset = endAt(edit.end);
          }
          applied.push({ type: 'number', from: text.slice(first, last), to });
          output += text.slice(cursor, first) + to;
          cursor = last;
        }
        i = end;
      } else if (NUMERIC_WORDS.has(words[i])) {
        // Không đổi phần đuôi của một cụm số lỗi/nhập nhằng sau khi đã từ chối cụm đầy đủ.
        do { i++; } while (NUMERIC_WORDS.has(words[i]));
      } else {
        i++;
      }
    }
    base = limit;
  }
  return { text: cursor ? output + text.slice(cursor) : text, applied };
}
