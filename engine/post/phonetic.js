// Mỗi thành phần được so riêng; chữ không có cấu trúc âm tiết dùng khoảng cách ký tự.
const TONE = /[̣̀́̃̉]/u;
const PARTS = /^([bcdđfghjklmnpqrstvwxyz]*)([aăâeêioôơuưy]{1,3})([bcdđfghjklmnpqrstvwxyz]*)$/u;
const ONSET_PAIR = /^(?:ngh|ng|nh|ch|tr|th|ph|kh|gh|gi|qu|.)/u;
const ONSET_GROUPS = groups('sx s x', 'trch tr ch', 'dgr d gi r', 'ln l n', 'bp b p', 'dt đ t', 'kk c k qu kh', 'gg g gh', 'nn ng ngh');
const VOWELS = groups('a a ă â', 'e e ê', 'i i y', 'o o ô ơ', 'u u ư');
const CODAS = groups('n n ng nh', 't t c ch');
const WEAK_GAP = 0.11;

/** @param {...string} families */
function groups(...families) {
  const map = new Map();
  for (const family of families) {
    const [key, ...members] = family.split(' ');
    for (const member of members) map.set(member, key);
  }
  return map;
}

/** @param {string} word Viết thường, NFC. */
export function soundOf(word) {
  const nfd = word.normalize('NFD');
  const tone = nfd.match(TONE)?.[0] ?? '';
  const plain = tone ? nfd.replace(TONE, '').normalize('NFC') : word;
  const parts = PARTS.exec(plain);
  if (!parts) return { plain, tone, vowels: '', onset: [], medial: '', coda: '', key: `?${plain}`, native: false, weak: false };

  let [, prefix, vowels, coda] = parts;
  if (vowels.length > 1 && (prefix.endsWith('q') && vowels[0] === 'u' ||
      prefix.endsWith('g') && vowels[0] === 'i')) {
    prefix += vowels[0];
    vowels = vowels.slice(1);
  }
  /** @type {string[]} */
  const onset = [];
  while (prefix) {
    const unit = ONSET_PAIR.exec(prefix)[0];
    onset.push(unit);
    prefix = prefix.slice(unit.length);
  }
  // Không coi u/i trong uô/iê là âm đệm: chúng thuộc nguyên âm đôi.
  let medial = '';
  if (/^(?:o[ae]|u[aăâeêơy])/u.test(vowels)) {
    medial = vowels[0];
    vowels = vowels.slice(1);
  }
  const last = onset.at(-1) ?? '';
  const key = `${ONSET_GROUPS.get(last) ?? last}/${Array.from(vowels, (v) => VOWELS.get(v)).join('')}/${CODAS.get(coda) ?? coda}`;
  // Chặn bảo thủ cho khớp một âm: kể cả từ hiếm có cấu trúc tiếng Việt vẫn giữ nguyên.
  const native = onset.length <= 1 && !/^[fjpqwz]$/u.test(last) && /^(?:[cmnpt]|ch|ng|nh)?$/u.test(coda);
  const weak = vowels === 'ơ' && !medial && !coda && onset.length === 1 && /^[bpcfgklrsx]$/u.test(last);
  return { plain, tone, vowels, onset, medial, coda, key, native, weak };
}

/** @typedef {ReturnType<typeof soundOf>} Sound */

/**
 * Levenshtein có trọng số, dùng một hàng; âm tiết/cụm giống nhau không cần cấp phát hàng.
 * @param {ArrayLike<string>} a @param {ArrayLike<string>} b
 * @param {number} gap @param {(a: string, b: string) => number} change
 */
function edits(a, b, gap, change) {
  if (!a.length || !b.length) return gap * Math.max(a.length, b.length);
  if (a.length === 1 && b.length === 1) return change(a[0], b[0]);
  const row = Array.from({ length: b.length + 1 }, (_, j) => j * gap);
  for (let i = 1; i <= a.length; i++) {
    let prev = row[0];
    row[0] += gap;
    for (let j = 1; j <= b.length; j++) {
      const next = row[j];
      row[j] = Math.min(row[j] + gap, row[j - 1] + gap, prev + change(a[i - 1], b[j - 1]));
      prev = next;
    }
  }
  return row[b.length];
}

/** @param {string} a @param {string} b */
function onsetChange(a, b) {
  if (a === b) return 0;
  const group = ONSET_GROUPS.get(a);
  return group && group === ONSET_GROUPS.get(b) ? 0.17 : 1;
}

/** @param {string} a @param {string} b */
function vowelChange(a, b) {
  if (a === b) return 0;
  return VOWELS.get(a) === VOWELS.get(b) ? 0.19 : 1;
}

/** @param {string} a @param {string} b */
function characterChange(a, b) {
  if (a === b) return 0;
  const vowel = VOWELS.get(a);
  return vowel && vowel === VOWELS.get(b) ? 0.25 : 1;
}

/** @param {Sound} a @param {Sound} b */
export function soundDistance(a, b) {
  const tone = a.tone === b.tone ? 0 : 0.012;
  if (a.plain === b.plain) return tone;
  if (!a.vowels || !b.vowels) {
    return Math.min(1, tone + edits(a.plain, b.plain, 1, characterChange) / Math.max(a.plain.length, b.plain.length));
  }
  const onset = a.onset.length && b.onset.length
    ? Math.min(1, edits(a.onset, b.onset, 0.40, onsetChange))
    : Number(a.onset.length !== b.onset.length);
  const group = CODAS.get(a.coda);
  const coda = a.coda === b.coda ? 0 : group && group === CODAS.get(b.coda) ? 0.21 : 1;
  return onset * 0.34 + Number(a.medial !== b.medial) * 0.06 +
    Math.min(1, edits(a.vowels, b.vowels, 0.67, vowelChange)) * 0.39 + coda * 0.198 + tone;
}

/** Khoảng cách 0..1 giữa hai âm tiết đã viết thường NFC. @param {string} a @param {string} b */
export function syllableDistance(a, b) {
  return a === b ? 0 : soundDistance(soundOf(a), soundOf(b));
}

/** @param {Sound} sound */
function gap(sound) {
  // Các âm đệm thêm khi đọc cụm phụ âm (pờ, bờ, sờ…) nhẹ hơn một âm chính.
  return sound.weak ? WEAK_GAP : 0.64;
}

/** @param {Sound[]} a @param {Sound[]} b */
function align(a, b) {
  const length = b.length;
  const count = Math.max(a.length, length);
  if (!count) return 0;
  // Với cùng độ dài không cần căn lại nếu ghép thẳng đã rẻ hơn hai lần thêm/bớt.
  if (a.length === length) {
    let sum = 0;
    for (let i = 0; i < length; i++) sum += soundDistance(a[i], b[i]);
    if (sum <= 2 * WEAK_GAP) return sum / count;
  }
  const row = [0];
  for (let j = 0; j < length; j++) row.push(row[j] + gap(b[j]));
  for (const left of a) {
    const drop = gap(left);
    let prev = row[0];
    row[0] += drop;
    for (let j = 1; j <= length; j++) {
      const right = b[j - 1];
      const next = row[j];
      row[j] = Math.min(row[j] + drop, row[j - 1] + gap(right), prev + soundDistance(left, right));
      prev = next;
    }
  }
  return row[length] / count;
}

/** Khoảng cách 0..1 giữa hai dãy âm tiết. @param {string[]} a @param {string[]} b */
export function phraseDistance(a, b) {
  return align(a.map(soundOf), b.map(soundOf));
}

/** Đo cửa sổ từ điển: ghép thẳng hoặc chênh một âm đệm ở giữa, không nuốt chữ hai bên.
 * @param {Sound[]} pattern @param {Sound[]} input @param {number} start @param {number} length @param {number} limit
 * @param {number} firstScore @param {number} lastScore
 */
export function windowDistance(pattern, input, start, length, limit, firstScore, lastScore) {
  const budget = length * limit;
  if (pattern.length === length) {
    if (length === 1) return firstScore;
    let sum = firstScore + lastScore;
    for (let i = 1; i < length - 1; i++) {
      sum += soundDistance(pattern[i], input[start + i]);
      if (sum > budget) return Infinity;
    }
    return sum / length;
  }

  const extra = pattern.length < length ? input : pattern;
  const base = pattern.length < length ? pattern : input;
  const extraStart = extra === input ? start : 0;
  const baseStart = base === input ? start : 0;
  const count = Math.min(pattern.length, length);
  // Hai âm biên đã được kiểm trước; chỉ cho bỏ âm đệm ở giữa cụm.
  let prefix = firstScore;
  let suffix = lastScore;
  if (prefix + suffix + WEAK_GAP > Math.max(length, pattern.length) * limit) return Infinity;
  let first = 1;
  while (first < count && !extra[extraStart + first].weak) {
    prefix += soundDistance(extra[extraStart + first], base[baseStart + first]);
    first++;
  }
  if (first === count) return Infinity;
  for (let i = first; i < count - 1; i++) suffix += soundDistance(extra[extraStart + i + 1], base[baseStart + i]);

  let best = Infinity;
  for (let i = first; i < count; i++) {
    if (extra[extraStart + i].weak) best = Math.min(best, prefix + suffix + WEAK_GAP);
    if (i < count - 1) {
      prefix += soundDistance(extra[extraStart + i], base[baseStart + i]);
      suffix -= soundDistance(extra[extraStart + i + 1], base[baseStart + i]);
    }
  }
  return best / (count + 1);
}
