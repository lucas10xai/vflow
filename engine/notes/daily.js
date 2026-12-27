import { isUtf8 } from 'node:buffer';
import { randomUUID } from 'node:crypto';
import { lstat, realpath, stat, mkdir, open, link, rename, unlink, chmod } from 'node:fs/promises';
import { basename, dirname, extname, isAbsolute, join, relative, resolve, sep } from 'node:path';

const WRITES = new Map();
const WEEKDAYS = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday'];
const MONTHS = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
const DAY_MS = 86_400_000;
const pad = (n) => String(n).padStart(2, '0');

/** @param {string} code @param {string} message */
export function noteError(code, message) {
  return Object.assign(new Error(message), { code });
}

/** @param {Date} date @param {string} format */
function momentFormat(date, format) {
  const year = date.getFullYear();
  const weekday = WEEKDAYS[date.getDay()];
  const utcDay = Date.UTC(year, date.getMonth(), date.getDate());
  const weekStart = (y) => {
    const jan1 = new Date(Date.UTC(y, 0, 1));
    return +jan1 - jan1.getUTCDay() * DAY_MS;
  };
  // Moment en: tuần mở đầu Chủ nhật, tuần chứa 1/1 là tuần 1.
  const weekYear = utcDay >= weekStart(year + 1) ? year + 1 : year;
  const hour = date.getHours();
  const month = MONTHS[date.getMonth()];
  const tokens = {
    YYYY: year, YY: pad(year % 100), MMMM: month, MMM: month.slice(0, 3), MM: pad(date.getMonth() + 1), M: date.getMonth() + 1,
    DD: pad(date.getDate()), D: date.getDate(), ddd: weekday.slice(0, 3), dddd: weekday,
    gggg: weekYear, ww: pad(Math.floor((utcDay - weekStart(weekYear)) / (7 * DAY_MS)) + 1),
    HH: pad(hour), H: hour, hh: pad(hour % 12 || 12), h: hour % 12 || 12,
    mm: pad(date.getMinutes()), m: date.getMinutes(), ss: pad(date.getSeconds()), s: date.getSeconds(),
    A: hour < 12 ? 'AM' : 'PM', a: hour < 12 ? 'am' : 'pm',
  };
  return format.replace(/\[[^\]]*\]|(\p{L})\1*|[\p{M}\[\]]/gu, (token) => {
    if (Object.hasOwn(tokens, token)) return String(tokens[token]);
    if (token.startsWith('[') && token.endsWith(']')) return token.slice(1, -1);
    throw noteError('note_write_failed', `Định dạng nhật ký có token chưa hỗ trợ: ${token}. Đặt chữ tự do trong dấu [].`);
  });
}

/** @param {string} root @param {string} path */
function within(root, path) {
  const rel = relative(root, path);
  if (isAbsolute(rel) || rel === '..' || rel.startsWith(`..${sep}`)) {
    throw noteError('bad_request', 'Đường dẫn nhật ký phải nằm trong vault.');
  }
  return path;
}

/** @param {string} root @param {string[]} parts */
function vaultRelative(root, ...parts) {
  for (const part of parts) {
    if (isAbsolute(part) || part.includes('\\') || part.includes('\0') || part.split('/').includes('..')) {
      throw noteError('bad_request', 'Đường dẫn nhật ký phải là đường dẫn tương đối trong vault.');
    }
  }
  return within(root, resolve(root, ...parts));
}

/** @param {string} path */
async function entry(path) {
  try { return await lstat(path); }
  catch (error) { if (error.code !== 'ENOENT') throw error; return null; }
}

/**
 * Kiểm từng thư mục trước khi đi tiếp để không tạo gì bên ngoài vault qua symlink.
 * @param {string} root @param {string} path @param {boolean} create
 */
async function fileInVault(root, path, create = false) {
  const parts = relative(root, within(root, path)).split(sep);
  const name = parts.pop();
  let dir = root;
  for (const part of parts) {
    const next = join(dir, part);
    if (!(await entry(next))) {
      if (!create) return null;
      try { await mkdir(next); }
      catch (error) { if (error.code !== 'EEXIST') throw error; }
    }
    dir = within(root, await realpath(next));
    if (!(await stat(dir)).isDirectory()) throw noteError('note_write_failed', 'Thư mục nhật ký không hợp lệ.');
  }
  const target = join(dir, name);
  if (!(await entry(target))) return create ? target : null;
  const actual = within(root, await realpath(target));
  if (!(await stat(actual)).isFile()) throw noteError('note_write_failed', 'Tệp nhật ký hoặc mẫu không hợp lệ.');
  return actual;
}

/** @param {string} root @param {string} path */
async function readConfig(root, path) {
  const actual = await fileInVault(root, vaultRelative(root, path));
  if (!actual) return null;
  const handle = await open(actual, 'r');
  try { return JSON.parse(await handle.readFile('utf8')); }
  finally { await handle.close(); }
}

/** @param {string} root @param {string|null} folder @param {Date} now */
export async function dailyTarget(root, folder, now) {
  let config;
  if (folder == null) {
    const periodic = await readConfig(root, '.obsidian/plugins/periodic-notes/data.json');
    config = periodic?.daily?.enabled ? periodic.daily : await readConfig(root, '.obsidian/daily-notes.json');
  }
  const name = momentFormat(now, config?.format || 'YYYY-MM-DD');
  if (!name || name.endsWith('/') || name.split('/').at(-1) === '.') {
    throw noteError('note_write_failed', 'Định dạng nhật ký không tạo được tên tệp.');
  }
  const path = vaultRelative(root, folder ?? config?.folder ?? '', `${name}.md`);
  const template = config?.template
    ? vaultRelative(root, config.template.endsWith('.md') ? config.template : `${config.template}.md`)
    : null;
  return { path, template };
}

/** @param {string} root @param {string} path @param {string|null} template @param {Date} now */
async function initialNote(root, path, template, now) {
  if (!template) return '';
  const source = await fileInVault(root, template);
  if (!source) throw noteError('note_write_failed', 'Không tìm thấy tệp mẫu nhật ký.');
  const snapshot = await readSnapshot(source);
  if (!snapshot) throw noteError('note_write_failed', 'Tệp mẫu nhật ký đã bị di chuyển.');
  return decodeMarkdown(snapshot.bytes).replace(/\{\{\s*(date|time|title)(?::([^}]*))?\s*\}\}/g, (match, key, format) => {
    if (key === 'title') return format == null ? basename(path, extname(path)) : match;
    return momentFormat(now, format?.trim() || (key === 'date' ? 'YYYY-MM-DD' : 'HH:mm'));
  });
}

/** @param {Buffer} bytes */
function decodeMarkdown(bytes) {
  if (!isUtf8(bytes)) throw noteError('note_write_failed', 'Tệp nhật ký hoặc mẫu không dùng UTF-8.');
  return bytes.toString('utf8');
}

/** @param {string} text @param {string} heading @param {string} line */
function insertEntry(text, heading, line) {
  const eol = /\r\n|\n|\r/.exec(text)?.[0] ?? '\n';
  const row = line.replace(/\r\n|\n|\r/g, eol);
  const rows = text.split(/(?<=\n)|(?<=\r)(?!\n)/);
  let start = 0;
  let offset = 0;
  if (/^\uFEFF?---[ \t]*(?:\r\n|\n|\r)$/.test(rows[0])) {
    const end = rows.findIndex((s, i) => i > 0 && /^(?:---|\.\.\.)[ \t]*(?:\r\n|\n|\r)?$/.test(s));
    if (end >= 0) {
      start = end + 1;
      for (let i = 0; i < start; i++) offset += rows[i].length;
    }
  }
  let active = false;
  let last = 0;
  let fence = '';
  for (let i = start; i < rows.length; i++) {
    const raw = rows[i];
    const body = (i === 0 ? raw.replace(/^\uFEFF/, '') : raw).replace(/[\r\n]+$/, '');
    const mark = /^ {0,3}(`{3,}|~{3,})(.*)$/.exec(body);
    if (fence) {
      if (mark?.[1][0] === fence[0] && mark[1].length >= fence.length && !mark[2].trim()) fence = '';
      if (active) last = offset + raw.length;
    } else {
      const atx = /^ {0,3}(#{1,6})(?:[ \t]+|$)(.*)$/.exec(body);
      const setext = !atx && !mark && body.trim() && !/^\s{4}|^\t/.test(body)
        ? /^ {0,3}(=+|-+)[ \t]*(?:\r\n|\n|\r|$)$/.exec(rows[i + 1] ?? '') : null;
      const level = atx?.[1].length ?? (setext ? setext[1][0] === '=' ? 1 : 2 : 0);
      if (active && level && level <= 2) break;
      const label = atx ? atx[2].replace(/(?:^|[ \t])#+[ \t]*$/, '').trim() : body.trim();
      if (level === 2 && label === heading) active = true;
      if (setext) offset += raw.length;
      if (active && body.trim()) last = offset + rows[setext ? ++i : i].length;
      else if (setext) i++;
      if (mark && (mark[1][0] === '~' || !mark[2].includes('`'))) fence = mark[1];
      if (setext) { offset += rows[i].length; continue; }
    }
    offset += raw.length;
  }
  if (active) {
    const before = text.slice(0, last);
    const after = text.slice(last);
    const prefix = /[\r\n]$/.test(before) ? '' : eol;
    return before + prefix + (fence ? fence + eol : '') + row + eol + after;
  }
  const gap = !text || text === '\uFEFF' ? '' : /(?:\r\n|(?<!\r)\n|\r){2}$/.test(text) ? '' : /[\r\n]$/.test(text) ? eol : eol + eol;
  const marker = /(?:^|\s)#+$/.test(heading) ? ' ##' : '';
  return text + gap + (fence ? fence + eol + eol : '') + `## ${heading}${marker}${eol}${row}${eol}`;
}

const sameRevision = (left, right) => left.ino === right.ino && left.dev === right.dev
  && left.size === right.size && left.mtimeNs === right.mtimeNs && left.ctimeNs === right.ctimeNs;

/** @param {string} path */
async function revision(path) {
  try { return await stat(path, { bigint: true }); }
  catch (error) { if (error.code !== 'ENOENT') throw error; return null; }
}

/** @param {string} path */
async function readSnapshot(path) {
  let handle;
  try { handle = await open(path, 'r'); }
  catch (error) { if (error.code !== 'ENOENT') throw error; return null; }
  try {
    const before = await handle.stat({ bigint: true });
    const bytes = await handle.readFile();
    const info = await handle.stat({ bigint: true });
    return { bytes, info, stable: sameRevision(before, info) };
  } finally { await handle.close(); }
}

/** @param {string} root @param {{path:string, template:string|null}} target @param {Date} now @param {string} heading @param {string} line */
export async function writeDaily(root, target, now, heading, line) {
  const path = await fileInVault(root, target.path, true);
  const previous = WRITES.get(path);
  const write = (async () => {
    if (previous) await previous.catch(() => {});
    for (let attempt = 0; attempt < 6; attempt++) {
      if (await fileInVault(root, target.path, true) !== path) break;
      const snapshot = await readSnapshot(path);
      if (snapshot && !snapshot.stable) continue;
      const markdown = snapshot ? decodeMarkdown(snapshot.bytes) : await initialNote(root, target.path, target.template, now);
      const next = insertEntry(markdown, heading, line);
      const temporary = join(dirname(path), `.vflow-${randomUUID()}.tmp`);
      const handle = await open(temporary, 'wx', 0o600);
      try {
        try { await handle.writeFile(next, 'utf8'); }
        finally { await handle.close(); }
        if (snapshot) await chmod(temporary, Number(snapshot.info.mode & 0o777n));
        if (await fileInVault(root, target.path, true) !== path) break;
        if (!snapshot) {
          // Xuất bản tệp mới mà không ghi đè tệp Obsidian vừa tạo.
          try { await link(temporary, path); }
          catch (error) { if (error.code !== 'EEXIST') throw error; continue; }
        } else {
          // So lại ngay trước rename; bỏ bản nháp nếu Obsidian/iCloud đã thay tệp.
          const current = await revision(path);
          if (!current || !sameRevision(snapshot.info, current)) continue;
          await rename(temporary, path);
        }
        return { path, relative_path: relative(root, target.path) };
      } finally {
        await unlink(temporary).catch((error) => { if (error.code !== 'ENOENT') throw error; });
      }
    }
    throw noteError('note_write_failed', 'Tệp nhật ký đang thay đổi, hãy thử lại.');
  })();
  WRITES.set(path, write);
  try { return await write; }
  finally { if (WRITES.get(path) === write) WRITES.delete(path); }
}
