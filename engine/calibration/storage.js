import { chmodSync, mkdirSync, readFileSync, readdirSync, renameSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { randomUUID } from 'node:crypto';
import { join } from 'node:path';

/** @template T @param {() => T} read */
function optional(read) {
  try { return read(); } catch (error) {
    if (error.code === 'ENOENT') return null;
    throw error;
  }
}

/** @param {string} home */
export function createStorage(home) {
  const dir = join(home, 'calibration');
  const wav = (id) => join(dir, `${id}.wav`);

  function write(file, data) {
    mkdirSync(dir, { recursive: true, mode: 0o700 });
    if (process.platform !== 'win32') chmodSync(dir, 0o700);
    const tmp = join(dir, `.tmp-${randomUUID()}`);
    try {
      writeFileSync(tmp, data, { mode: 0o600, flag: 'wx' });
      renameSync(tmp, file);
    } catch (error) {
      rmSync(tmp, { force: true });
      throw error;
    }
  }
  function readJson(name) {
    return optional(() => JSON.parse(readFileSync(join(dir, `${name}.json`), 'utf8')));
  }
  function writeJson(name, value) {
    write(join(dir, `${name}.json`), JSON.stringify(value) + '\n');
  }

  return {
    readJson,
    writeJson,
    clip: (id) => optional(() => readFileSync(wav(id))),
    clipSize: (id) => optional(() => statSync(wav(id)).size),
    putClip: (id, bytes) => write(wav(id), bytes),
    removeClip: (id) => rmSync(wav(id), { force: true }),
    clear() {
      // Chỉ xoá dữ liệu tính năng này, không đụng các tệp khác trong thư mục.
      for (const name of optional(() => readdirSync(dir)) ?? []) {
        if (/^[cp]\d{2}\.wav$/.test(name) || name === 'result.json' || name === 'personal.json') {
          rmSync(join(dir, name), { force: true });
        }
      }
    },
  };
}
