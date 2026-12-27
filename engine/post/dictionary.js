// Từ điển cá nhân: kiểm schema, lưu bền (0600), khớp biến thể nói và thay bằng thuật ngữ.
import { readFileSync, writeFileSync, renameSync, mkdirSync, chmodSync, rmSync, statSync, openSync, fstatSync, closeSync } from 'node:fs';
import { dirname } from 'node:path';
import { randomBytes } from 'node:crypto';
import { tokenize, capitalize, startsUpper, startsLower } from './text.js';
import { soundOf, soundDistance, windowDistance } from './phonetic.js';

export const MAX_ENTRIES = 5000;
const MAX_SPOKEN = 20;
const MAX_LEN = 100;
const ENTRY_KEYS = new Set(['term', 'spoken', 'kind', 'case', 'uses', 'last_used']);
/** Khoảng cách được phép giữa các từ của một biến thể nói: chỉ khoảng trắng/gạch nối. */
const JOINER_RE = /^[\s\-‐‑–]+$/u;
const FUZZY_LIMIT = 0.085;
const FUZZY_MARGIN = 0.025;
const FUZZY_BUDGET = FUZZY_LIMIT + FUZZY_MARGIN;
/** Gạch nối trong cụm vẫn là dấu nối từ, nhưng khớp gần không vượt xuống dòng. */
const FUZZY_JOINER_RE = /^(?:[^\S\r\n\u2028\u2029]|[\-‐‑–])+$/u;
/** Những từ mượn thông dụng mà kiểm tra cấu trúc âm tiết bản ngữ không chặn được. */
const COMMON_SINGLE = new Set('app blog chat clip fan fax file font game gas golf pa pan pê pi pin pô pub web wifi'.split(' '));

/**
 * @typedef {{ term: string, spoken: string[], kind: 'term'|'replace', case?: 'exact',
 *             uses: number, last_used: string|null }} Entry
 * @typedef {{ type: string, from: string, to: string }} Applied
 */

export class DictionaryError extends Error {
  /** @param {string} message */
  constructor(message) {
    super(message);
    this.code = 'bad_request';
  }
}

/** @param {unknown} s */
function isNonEmptyString(s) {
  return typeof s === 'string' && s.trim() !== '' && s.length <= MAX_LEN;
}

/**
 * Kiểm schema và chuẩn hoá danh sách mục. Ném DictionaryError (thông báo tiếng Việt) nếu sai.
 * @param {unknown} entries
 * @returns {Entry[]}
 */
export function validateEntries(entries) {
  if (!Array.isArray(entries)) throw new DictionaryError('entries phải là một mảng');
  if (entries.length > MAX_ENTRIES) {
    throw new DictionaryError(`quá nhiều mục: ${entries.length} > ${MAX_ENTRIES}`);
  }
  const seen = new Set();
  return entries.map((e, i) => {
    const at = `entries[${i}]`;
    if (e === null || typeof e !== 'object' || Array.isArray(e)) throw new DictionaryError(`${at} phải là object`);
    for (const k of Object.keys(e)) {
      if (!ENTRY_KEYS.has(k)) throw new DictionaryError(`${at} có khoá lạ "${k}"`);
    }
    if (!isNonEmptyString(e.term)) throw new DictionaryError(`${at}.term phải là chuỗi khác rỗng, tối đa ${MAX_LEN} ký tự`);
    const term = e.term.normalize('NFC').trim();
    if (seen.has(term)) throw new DictionaryError(`${at}.term "${term}" bị trùng`);
    seen.add(term);
    if (!Array.isArray(e.spoken) || e.spoken.length === 0 || e.spoken.length > MAX_SPOKEN) {
      throw new DictionaryError(`${at}.spoken phải là mảng 1–${MAX_SPOKEN} chuỗi`);
    }
    const spoken = e.spoken.map((s, j) => {
      if (!isNonEmptyString(s) || tokenize(s).length === 0) {
        throw new DictionaryError(`${at}.spoken[${j}] phải là chuỗi có chữ, tối đa ${MAX_LEN} ký tự`);
      }
      return s.normalize('NFC').trim();
    });
    const kind = e.kind ?? 'term';
    if (kind !== 'term' && kind !== 'replace') throw new DictionaryError(`${at}.kind phải là "term" hoặc "replace"`);
    if (e.case !== undefined && e.case !== 'exact') throw new DictionaryError(`${at}.case chỉ nhận "exact"`);
    const uses = e.uses ?? 0;
    if (!Number.isInteger(uses) || uses < 0) throw new DictionaryError(`${at}.uses phải là số nguyên ≥ 0`);
    const lastUsed = e.last_used ?? null;
    if (lastUsed !== null && (typeof lastUsed !== 'string' || Number.isNaN(Date.parse(lastUsed)))) {
      throw new DictionaryError(`${at}.last_used phải là thời điểm ISO hoặc null`);
    }
    /** @type {Entry} */
    const out = { term, spoken, kind, uses, last_used: lastUsed };
    if (e.case === 'exact') out.case = 'exact';
    return out;
  });
}

/**
 * Ghi JSON nguyên tử (tệp tạm + rename), quyền 0600. Trên Windows Node không áp được
 * quyền POSIX nên bỏ qua chmod; kết quả báo rõ điều đó.
 * @param {string} path
 * @param {unknown} data
 * @returns {'0600'|'not_applied_windows'}
 */
export function writePrivateJson(path, data) {
  return writeJson(path, data).permissions;
}

/** @param {import('node:fs').Stats} stat */
function signature(stat) {
  return `${stat.ino}:${stat.mtimeMs}:${stat.size}`;
}

/** @param {string} path */
function fileSignature(path) {
  const stat = statSync(path, { throwIfNoEntry: false });
  return stat ? signature(stat) : null;
}

/** @param {string} path @param {unknown} data @param {{ expected?: string|null }} [version] */
function writeJson(path, data, version) {
  mkdirSync(dirname(path), { recursive: true, mode: 0o700 });
  const tmp = `${path}.tmp-${process.pid}-${randomBytes(4).toString('hex')}`;
  const windows = process.platform === 'win32';
  const checkVersion = version?.expected !== undefined;
  try {
    // Cập nhật lượt dùng nằm trên đường đọc chính tả: JSON gọn giảm thời gian ghi từ điển lớn.
    writeFileSync(tmp, JSON.stringify(data, null, checkVersion ? undefined : 2) + '\n', { mode: 0o600 });
    if (!windows) chmodSync(tmp, 0o600);
    const saved = version ? signature(statSync(tmp)) : null;
    // Không ghi đè bản đã đổi trong khi dựng JSON. Mục uses có thể cập nhật ở lần sau.
    if (checkVersion && version.expected !== fileSignature(path)) {
      throw Object.assign(new Error('tệp từ điển vừa thay đổi'), { code: 'dictionary_changed' });
    }
    renameSync(tmp, path);
    return { permissions: windows ? 'not_applied_windows' : '0600', saved };
  } catch (err) {
    rmSync(tmp, { force: true });
    throw err;
  }
}

/**
 * @param {{ path: string, seedPath: string, now: () => Date, log: (e: object) => void, fuzzy?: () => boolean }} opts
 */
export function createDictionary({ path, seedPath, now, log, fuzzy }) {
  if (typeof path !== 'string' || path === '') throw new TypeError('cần dictionaryPath');

  /** @type {Entry[]} */
  let entries;
  let patterns;
  let fuzzyPatterns;
  /** @type {string|null|undefined} */
  let version;

  /** @param {Entry[]} next @param {string|null} nextVersion */
  function use(next, nextVersion) {
    entries = next;
    patterns = compile(next);
    fuzzyPatterns = fuzzy?.() ? compileFuzzy(next) : undefined;
    version = nextVersion;
  }

  function refresh() {
    if (version === fileSignature(path)) return;
    let fd;
    try {
      fd = openSync(path, 'r');
    } catch (err) {
      if (/** @type {any} */ (err).code !== 'ENOENT') throw err;
      use(validateEntries(JSON.parse(readFileSync(seedPath, 'utf8')).entries), null);
      return;
    }
    try {
      // Lấy chữ ký của đúng inode được đọc, kể cả khi đường dẫn vừa bị rename.
      const opened = signature(fstatSync(fd));
      use(validateEntries(JSON.parse(readFileSync(fd, 'utf8')).entries), opened);
    } catch {
      throw new DictionaryError('tệp từ điển hỏng (JSON hoặc mục từ không hợp lệ)');
    } finally {
      closeSync(fd);
    }
  }
  refresh();

  /** @param {string} text */
  function match(text) {
    refresh();
    const near = fuzzy?.() ? (fuzzyPatterns ??= compileFuzzy(entries)) : undefined;
    return matchAndReplace(text, patterns, entries, near);
  }

  return {
    /** Từ điển đang dùng hạt giống (chưa có tệp riêng). */
    get fromSeed() {
      refresh();
      return version === null;
    },

    list() {
      refresh();
      return { entries: entries.map((e) => ({ ...e, spoken: [...e.spoken] })) };
    },

    /**
     * Thay toàn bộ từ điển. Kiểm schema trước, sai thì không đổi gì.
     * @param {unknown} next
     */
    replaceAll(next) {
      const valid = validateEntries(next);
      const { permissions, saved } = writeJson(path, { entries: valid }, {});
      use(valid, saved);
      return { count: entries.length, permissions };
    },

    /**
     * Thay các biến thể nói trong văn bản bằng thuật ngữ; tăng uses/last_used và lưu bền.
     * @param {string} text NFC
     * @returns {{ text: string, applied: Applied[] }}
     */
    apply(text) {
      const { text: out, applied } = match(text);
      if (applied.length > 0) {
        try {
          const matchedEntries = entries;
          const at = now().toISOString();
          refresh();
          const current = entries === matchedEntries ? null : new Map(entries.map((e) => [e.term, e]));
          let changed = false;
          for (const a of applied) {
            const entry = current ? current.get(a.entry.term) : a.entry;
            if (!entry) continue;
            entry.uses++;
            entry.last_used = at;
            changed = true;
          }
          if (changed) version = writeJson(path, { entries }, { expected: version }).saved;
        } catch (err) {
          // Văn bản vẫn dùng được; chỉ thống kê dùng không lưu được. Log mã lỗi, không log nội dung.
          log({ event: 'dictionary_save_failed', code: /** @type {any} */ (err).code ?? 'unknown' });
        }
      }
      return { text: out, applied: applied.map(({ entry, ...a }) => a) };
    },

    /**
     * Như `apply()` nhưng KHÔNG có hiệu ứng phụ (không tăng `uses`, không ghi tệp) — dùng cho
     * `/v1/partial` (item 9): xem trước nhiều lần/giây không được ghi đĩa liên tục.
     * @param {string} text NFC
     */
    applyPreview(text) {
      const { text: out, applied } = match(text);
      return { text: out, applied: applied.map(({ entry, ...a }) => a) };
    },

    /** Các thuật ngữ cần giữ nguyên hoa/thường (không viết hoa đầu câu). */
    exactTerms() {
      refresh();
      return entries.filter((e) => e.case === 'exact').map((e) => e.term);
    },
  };
}

/** @typedef {{ next?: Map<string, ExactNode>, index?: number }} ExactNode */

/** Cây tiền tố giữ mục xuất hiện đầu tiên ở mỗi đích; khi khớp ưu tiên cụm dài nhất.
 * @param {Entry[]} entries
 */
function compile(entries) {
  /** @type {ExactNode} */
  const root = {};
  entries.forEach((e, index) => {
    for (const s of e.spoken) {
      let node = root;
      for (const { folded } of tokenize(s)) {
        const next = node.next ??= new Map();
        let child = next.get(folded);
        if (!child) next.set(folded, child = {});
        node = child;
      }
      node.index ??= index;
    }
  });
  return root;
}

/** @typedef {ReturnType<typeof soundOf>} Sound */
/** @typedef {{ index: number, sounds: Sound[], ambiguous: boolean }} FuzzyPattern */
/** @typedef {Map<Sound, Map<number, Map<Sound, FuzzyPattern[]>>>} FuzzyBucket */
/** @typedef {{ index: number, length: number }} Hit */
/** @typedef {import('./text.js').Token} Token */

function cacheSounds() {
  /** @type {Map<string, Sound>} */
  const words = new Map();
  /** @param {Token} token */
  return ({ lower }) => {
    let sound = words.get(lower);
    if (!sound) words.set(lower, sound = soundOf(lower.normalize('NFC')));
    return sound;
  };
}

/** @param {Entry[]} entries */
function compileFuzzy(entries) {
  const sound = cacheSounds();
  const forms = new Map();
  const counts = new Map();
  entries.forEach((entry, index) => {
    for (const phrase of entry.spoken) {
      const toks = tokenize(phrase);
      // Cụm có dấu câu vẫn giữ nguyên luật khớp đúng cũ, không dùng cho khớp gần.
      if (toks.some((token, i) => i && !FUZZY_JOINER_RE.test(phrase.slice(toks[i - 1].end, token.start)))) continue;
      const sounds = toks.map(sound);
      if (sounds.length === 1 && !uncommon(sounds[0])) continue;
      const form = sounds.map((sound) => `${sound.plain}${sound.tone}`).join(' ');
      const seen = forms.get(form);
      if (seen) {
        if (seen.index !== index) seen.ambiguous = true;
        continue;
      }
      forms.set(form, { index, sounds, ambiguous: false });
      for (const { key } of sounds) counts.set(key, (counts.get(key) ?? 0) + 1);
    }
  });

  /** @type {Map<string, FuzzyBucket>} */
  const buckets = new Map();
  let maxLength = 0;
  for (const pattern of forms.values()) {
    // Chọn âm neo ít gặp nhất. Khoá nhóm cả âm đầu, vần và âm cuối để bỏ sớm phần lớn mẫu.
    const anchor = pattern.sounds.reduce((best, s) => counts.get(s.key) < counts.get(best.key) ? s : best);
    // Cụm có cùng hai âm biên và cùng độ dài chỉ tính điểm hai biên một lần.
    const byFirst = bucketFor(buckets, anchor.key);
    const byLength = bucketFor(byFirst, pattern.sounds[0]);
    const byLast = bucketFor(byLength, pattern.sounds.length);
    const last = pattern.sounds.at(-1);
    const bin = byLast.get(last);
    if (bin) bin.push(pattern);
    else byLast.set(last, [pattern]);
    maxLength = Math.max(maxLength, pattern.sounds.length);
  }
  return { buckets, maxLength };
}

/** @template K, V @param {Map<K, Map<any, V>>} map @param {K} key */
function bucketFor(map, key) {
  let bucket = map.get(key);
  if (!bucket) map.set(key, bucket = new Map());
  return bucket;
}

/** @param {ReturnType<typeof soundOf>} sound */
function uncommon(sound) {
  return !sound.native && /^[a-zăâêôơưđ]+$/u.test(sound.plain) && !COMMON_SINGLE.has(sound.plain);
}

/** @param {Token[]} toks @param {number} i @param {number} end @param {string} text
 * @param {ReturnType<typeof soundOf>[]} sounds @param {ReturnType<typeof compileFuzzy>} near
 * @returns {Hit|null}
 */
function fuzzyAt(toks, i, end, text, sounds, near) {
  let size = 1;
  while (size <= near.maxLength && i + size < end &&
    FUZZY_JOINER_RE.test(text.slice(toks[i + size - 1].end, toks[i + size].start))) size++;
  let best;
  let other = Infinity;
  const seen = new Set();
  const allowed = [];
  for (let length = 1; length <= size; length++) {
    if (length === 1 && !uncommon(sounds[i])) continue;
    if (boundaryOk(text, toks[i].start, toks[i + length - 1].end)) allowed.push(length);
  }
  for (let pos = 0; pos < size; pos++) {
    const key = sounds[i + pos].key;
    if (seen.has(key)) continue;
    seen.add(key);
    const bucket = near.buckets.get(key);
    if (!bucket) continue;
    for (const [first, byLength] of bucket) {
      const firstScore = soundDistance(sounds[i], first);
      if (firstScore > (size + 1) * FUZZY_BUDGET) continue;
      for (const length of allowed) {
        if (length <= pos) continue;
        for (let n = Math.max(1, length - 1); n <= length + 1; n++) {
          if (n !== length && Math.min(length, n) < 2) continue;
          const budget = Math.max(length, n) * FUZZY_BUDGET;
          if (firstScore > budget) continue;
          const byLast = byLength.get(n);
          if (!byLast) continue;
          for (const [last, candidates] of byLast) {
            const lastScore = length === 1 ? 0 : soundDistance(sounds[i + length - 1], last);
            if (firstScore + lastScore > budget) continue;
            for (const pattern of candidates) {
              const score = windowDistance(pattern.sounds, sounds, i, length, FUZZY_BUDGET, firstScore, lastScore);
              if (score > FUZZY_BUDGET) continue;
              if (best && (score > best.score || score === best.score && length <= best.length)) {
                if (pattern.index !== best.index || pattern.ambiguous) other = Math.min(other, score);
                continue;
              }
              if (best && best.index !== pattern.index) other = Math.min(other, best.score);
              if (pattern.ambiguous) other = Math.min(other, score);
              best = { index: pattern.index, length, score };
              if (score <= FUZZY_MARGIN && other <= FUZZY_MARGIN) return null;
            }
          }
        }
      }
    }
  }
  return best && best.score <= FUZZY_LIMIT && other - best.score > FUZZY_MARGIN ? best : null;
}

/** Khớp đúng toàn câu trước; khớp gần chỉ được dùng khoảng trống giữa các kết quả đúng.
 * @param {string} text NFC @param {ReturnType<typeof compile>} patterns @param {Entry[]} entries
 * @param {ReturnType<typeof compileFuzzy>} [near]
 */
function matchAndReplace(text, patterns, entries, near) {
  const toks = tokenize(text);
  /** @type {(Applied & { entry: Entry })[]} */
  const applied = [];
  let out = '';
  let cursor = 0;
  /** @param {number} i @param {Hit} hit @param {string} type */
  function replace(i, hit, type) {
    const entry = entries[hit.index];
    const start = toks[i].start;
    const end = toks[i + hit.length - 1].end;
    const from = text.slice(start, end);
    let to = entry.term;
    if (entry.case !== 'exact' && startsUpper(from) && startsLower(to)) to = capitalize(to);
    out += text.slice(cursor, start) + to;
    cursor = end;
    applied.push({ type, from, to, entry });
  }

  let pending = 0;
  let sounds;
  /** @param {number} end */
  function fill(end) {
    if (!near?.maxLength || pending >= end) return;
    sounds ??= toks.map(cacheSounds());
    for (let i = pending; i < end; ) {
      const hit = fuzzyAt(toks, i, end, text, sounds, near);
      if (hit) replace(i, hit, 'dictionary_fuzzy');
      i += hit?.length ?? 1;
    }
  }
  for (let i = 0; i < toks.length; ) {
    const hit = matchAt(toks, i, text, patterns);
    if (!hit) {
      i++;
      continue;
    }
    fill(i);
    replace(i, hit, 'dictionary');
    i += hit.length;
    pending = i;
  }
  fill(toks.length);
  out += text.slice(cursor);
  return { text: out, applied };
}

/**
 * @param {Token[]} toks @param {number} i @param {string} text @param {ExactNode} patterns
 */
function matchAt(toks, i, text, patterns) {
  let node = patterns.next?.get(toks[i].folded);
  let best = null;
  for (let j = i; node; j++) {
    if (node.index !== undefined && boundaryOk(text, toks[i].start, toks[j].end)) {
      best = { index: node.index, length: j - i + 1 };
    }
    if (j + 1 === toks.length) break;
    node = node.next?.get(toks[j + 1].folded);
    if (!node || !JOINER_RE.test(text.slice(toks[j].end, toks[j + 1].start))) break;
  }
  return best;
}

/** Gạch nối ở biên ngoài cụm khớp: coi như dính vào định danh ghép, giống "kubernetes-cli". */
const BOUNDARY_HYPHENS = '-‐‑–';

/**
 * Không thay khi cụm dính vào định danh/đường dẫn/URL: x_pút, a.pút, /pút, pút_x, pút.js, pút@…,
 * kubernetes-cli (gạch nối ở biên — khác gạch nối NẰM GIỮA các từ của chính cụm khớp, cho phép
 * ở `JOINER_RE`/`matchAt`).
 * @param {string} text
 * @param {number} start
 * @param {number} end
 */
function boundaryOk(text, start, end) {
  const before = text[start - 1] ?? '';
  const after = text[end] ?? '';
  if (/[_@/\\.]/.test(before) || (before !== '' && BOUNDARY_HYPHENS.includes(before))) return false;
  if (/[_@/\\]/.test(after) || (after !== '' && BOUNDARY_HYPHENS.includes(after))) return false;
  if (after === '.' && /[\p{L}\p{N}]/u.test(text[end + 1] ?? '')) return false;
  return true;
}
