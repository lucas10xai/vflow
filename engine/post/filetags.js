// Gắn @đường/dẫn từ cách đọc tên tệp trong IDE, terminal và công cụ AI.
import { spawn } from 'node:child_process';
import { opendir } from 'node:fs/promises';
import { isAbsolute, join, resolve } from 'node:path';
import { setImmediate as nextTurn } from 'node:timers/promises';
import { isAllowedApp } from './contextsymbols.js';
import { tokenize, fold } from './text.js';

const MAX_FILES = 50_000;
const MAX_ENTRIES = 2 * MAX_FILES; // Cũng giới hạn cây chỉ có thư mục hoặc tệp không cần lập chỉ mục.
const REFRESH_MS = 60_000;
const IGNORED = new Set(['.git', 'node_modules']);
const CHAT_APPS = new Set(['com.tinyspeck.slackmacgap', 'com.hnc.Discord', 'com.microsoft.teams2', 'com.microsoft.teams']);
const SPACE = /^[\t\p{Zs}]+$/u;
const NAME_JOIN = /^(?:[\t\p{Zs}]+|[_\-‐‑–])$/u;
const FILE_WORD = /^[\p{L}\p{M}\p{N}]+$/u;
const ATTACHED = /[\p{L}\p{M}\p{N}_/@\\:\-‐‑–]/u;
const EXTENSIONS = new Map([
  ['js', ['j s', 'jay ess', 'giê ét', 'giê sờ', 'giây ét', 'chây ét', 'dây ét', 'dê ét']],
  ['ts', ['t s', 'tee ess', 'tê ét', 'ti ét', 'tê sờ']],
  ['py', ['p y', 'pê y', 'pê i', 'pê i dài', 'pi oai', 'pi why', 'pi wai']],
  ['md', ['m d', 'em đê', 'em đi', 'em dee', 'mờ đê']],
].flatMap(([ext, aliases]) => aliases.map((alias) => [fold(alias), ext])));
const MAX_EXTENSION_WORDS = Math.max(...[...EXTENSIONS.keys()].map((alias) => alias.split(' ').length));

/** @typedef {{ children?: Map<string, Branch>, file?: {root: string, path: string}|null }} Branch */
/** @typedef {{ roots: string[], controller: AbortController, index: Map<string, Branch>|null, refreshAt: number, scanning: boolean }} Cache */

/** @param {string} name */
function camelWords(name) {
  return name.replace(/(\p{Lu})(\p{Lu}\p{Ll})/gu, '$1 $2').replace(/([\p{Ll}\p{N}])(\p{Lu})/gu, '$1 $2').split(' ').map(fold);
}

/** @param {Map<string, Branch>} index @param {string} root @param {string} path */
function addFile(index, root, path) {
  const dirs = path.split('/');
  if (dirs.some((dir) => !dir || dir === '.' || dir === '..' || IGNORED.has(dir)) || /\p{Cc}/u.test(path)) return;
  const name = dirs.at(-1).normalize('NFC');
  const dots = name.split('.');
  const extension = dots.pop();
  if (!FILE_WORD.test(extension) || !dots.length) return;
  const keys = [];
  for (let i = 0; i < dots.length; i++) {
    if (i !== 0) keys.push('.');
    if (i === 0 && !dots[i]) continue; // .env, .config.json
    for (const word of dots[i].split(/[_\-‐‑–\p{Zs}]+/u)) {
      if (!FILE_WORD.test(word)) return;
      keys.push(...camelWords(word));
    }
  }
  let children = index;
  let key = fold(extension);
  for (;;) {
    let branch = children.get(key);
    if (!branch) {
      branch = {};
      children.set(key, branch);
    }
    if (!keys.length) {
      if (branch.file === undefined) branch.file = { root, path };
      else if (branch.file && (branch.file.root !== root || branch.file.path !== path)) branch.file = null;
      return;
    }
    children = branch.children ??= new Map();
    key = keys.pop();
  }
}

/**
 * Đọc luồng NUL của Git, chỉ lấy mục là tệp thường. Không chạy hook fsmonitor của repo.
 * @param {string} root @param {AbortSignal} signal @param {(path:string)=>boolean} visit
 * @returns {Promise<'git'|'no_git'|'incomplete'>}
 */
async function scanGit(root, signal, visit) {
  const env = Object.fromEntries(Object.entries(process.env).filter(([name]) => !name.startsWith('GIT_')));
  const child = spawn('git', ['-C', root, '-c', 'core.fsmonitor=false', 'ls-files', '--stage', '-z', '--', '.',
    ':(exclude,glob)**/.git/**', ':(exclude,glob)**/node_modules/**'], {
    stdio: ['ignore', 'pipe', 'pipe'], env: { ...env, LC_ALL: 'C' }, signal,
  });
  const timer = setTimeout(() => child.kill(), 5000).unref();
  let missing = false;
  let stderr = '';
  child.on('error', (error) => { missing = error.code === 'ENOENT'; });
  child.stderr.setEncoding('utf8').on('data', (chunk) => { if (stderr.length < 1024) stderr += chunk.slice(0, 1024 - stderr.length); });
  const closed = new Promise((done) => child.once('close', done));
  let pending = '';
  let count = 0;
  try {
    child.stdout.setEncoding('utf8');
    for await (const chunk of child.stdout) {
      const data = pending + chunk;
      let start = 0;
      for (let end; (end = data.indexOf('\0', start)) >= 0; start = end + 1) {
        signal.throwIfAborted();
        const tab = data.indexOf('\t', start);
        if (tab > start && tab < end && data.startsWith('100', start)) {
          count++;
          if (!visit(data.slice(tab + 1, end))) return 'incomplete';
          if (count % 256 === 0) await nextTurn();
        }
      }
      pending = data.slice(start);
    }
    const status = await closed;
    if (status === 0) return 'git';
    return !count && (missing || stderr.includes('not a git repository')) ? 'no_git' : 'incomplete';
  } finally {
    clearTimeout(timer);
    if (child.exitCode === null && child.signalCode === null) child.kill();
    await closed;
  }
}

/** @param {string} root @param {AbortSignal} signal @param {(path:string)=>boolean} visit @param {{entries:number}} budget */
async function scanDirectory(root, signal, visit, budget) {
  const queue = [''];
  while (queue.length) {
    signal.throwIfAborted();
    const dir = queue.pop();
    const handle = await opendir(join(root, dir));
    for await (const entry of handle) {
      signal.throwIfAborted();
      if (++budget.entries > MAX_ENTRIES) return false;
      if (IGNORED.has(entry.name)) continue;
      const path = dir ? `${dir}/${entry.name}` : entry.name;
      if (entry.isDirectory()) queue.push(path);
      else if (entry.isFile() && !visit(path)) return false;
    }
  }
  return true;
}

/** @param {Cache} cache */
async function buildIndex(cache) {
  const { signal } = cache.controller;
  /** @type {Map<string, Branch>} */
  const index = new Map();
  const budget = { entries: 0 };
  let files = 0;
  await nextTurn(); // apply không làm I/O; chia lượt dựng chỉ mục Git để tránh giữ vòng lặp lâu.
  for (const root of cache.roots) {
    signal.throwIfAborted();
    const visit = (path) => {
      if (++files > MAX_FILES) return false;
      addFile(index, root, path);
      return true;
    };
    const result = await scanGit(root, signal, visit);
    if (result === 'incomplete' || (result === 'no_git' && !await scanDirectory(root, signal, visit, budget))) {
      // Chỉ mục thiếu không thể chứng minh tên duy nhất: không dùng phần đã quét.
      return null;
    }
  }
  return index;
}

/** @param {import('./text.js').Token[]} tokens @param {number} dot @param {string} text */
function readExtension(tokens, dot, text) {
  let phrase = '';
  let match = null;
  for (let end = dot + 1; end < tokens.length && end <= dot + MAX_EXTENSION_WORDS; end++) {
    if (!SPACE.test(text.slice(tokens[end - 1].end, tokens[end].start))) break;
    phrase = phrase ? `${phrase} ${tokens[end].folded}` : tokens[end].folded;
    const ext = EXTENSIONS.get(phrase);
    if (ext || end === dot + 1) match = { key: ext ?? phrase, end };
  }
  return match;
}

/** @param {string} text @param {number} start @param {number} end */
function freeBoundary(text, start, end) {
  return !ATTACHED.test(text[start - 1] ?? '') && text[start - 1] !== '.'
    && !ATTACHED.test(text[end] ?? '') && !(text[end] === '.' && ATTACHED.test(text[end + 1] ?? ''));
}

/** @param {Branch} branch @param {import('./text.js').Token[]} tokens @param {number} dot @param {string} text */
function findName(branch, tokens, dot, text) {
  let match = branch.file === undefined ? null : { start: dot, file: branch.file };
  for (let i = dot - 1; i >= 0 && branch.children; i--) {
    const gap = text.slice(tokens[i].end, tokens[i + 1].start);
    if (!(i === dot - 1 ? SPACE : NAME_JOIN).test(gap)) break;
    const keys = tokens[i].lower === 'chấm' ? ['.'] : camelWords(tokens[i].word);
    for (let k = keys.length - 1; k >= 0 && branch; k--) branch = branch.children?.get(keys[k]);
    if (!branch) break;
    if (branch.file !== undefined) match = { start: i, file: branch.file };
  }
  // Không gắn riêng đuôi của tên nhiều dấu chấm nếu không nhận ra cả tên.
  const prior = match && tokens[match.start - 1];
  if (prior?.lower === 'chấm' && SPACE.test(text.slice(prior.end, tokens[match.start].start))) return null;
  return match;
}

/** @param {string} text @param {Map<string, Branch>} index */
function applyIndex(text, index) {
  /** @type {{type:'file_tag',from:string,to:string}[]} */
  const applied = [];
  let out = '';
  let cursor = 0;
  const tokens = tokenize(text);
  for (let dot = 0; dot < tokens.length; dot++) {
    if (tokens[dot].lower !== 'chấm' || tokens[dot].start < cursor) continue;
    const ext = readExtension(tokens, dot, text);
    const branch = ext && index.get(ext.key);
    if (!branch) continue;
    const match = findName(branch, tokens, dot, text);
    if (!match?.file) continue;
    const start = tokens[match.start].start;
    const end = tokens[ext.end].end;
    if (start < cursor || !freeBoundary(text, start, end)) continue;
    // Nếu còn "chấm <đuôi>" ngay sau, đây có thể chỉ là phần đầu của một tên tệp dài hơn.
    const next = tokens[ext.end + 1];
    if (next?.lower === 'chấm' && SPACE.test(text.slice(end, next.start)) && readExtension(tokens, ext.end + 1, text)) continue;
    const to = `@${match.file.path}`;
    applied.push({ type: 'file_tag', from: text.slice(start, end), to });
    out += text.slice(cursor, start) + to;
    cursor = end;
    dot = ext.end;
  }
  return { text: cursor ? out + text.slice(cursor) : text, applied };
}

/** @param {{ roots: () => readonly string[], enabled: () => boolean }} opts */
export function createFileTagger({ roots, enabled }) {
  /** @type {Cache|null} */
  let cache = null;
  return {
    /** @param {string} text @param {{app?: string}} [opts] */
    apply(text, { app } = {}) {
      if (!enabled()) {
        cache?.controller.abort();
        cache = null;
        return { text, applied: [] };
      }
      if (!isAllowedApp(app) || CHAT_APPS.has(app)) return { text, applied: [] };
      const dirs = [...new Set(roots().filter(isAbsolute).map((dir) => resolve(dir)))];
      if (!cache || dirs.length !== cache.roots.length || dirs.some((dir, i) => dir !== cache.roots[i])) {
        cache?.controller.abort();
        cache = { roots: dirs, controller: new AbortController(), index: null, refreshAt: 0, scanning: false };
      }
      if (!dirs.length) return { text, applied: [] };
      if (!cache.scanning && Date.now() >= cache.refreshAt) {
        const current = cache;
        current.scanning = true;
        buildIndex(current).then((index) => { current.index = index; }, () => { current.index = null; }).finally(() => {
          current.refreshAt = Date.now() + REFRESH_MS;
          current.scanning = false;
        });
      }
      return cache.index?.size && /chấm/iu.test(text) ? applyIndex(text, cache.index) : { text, applied: [] };
    },
  };
}
