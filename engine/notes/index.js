import { readFile, realpath, stat } from 'node:fs/promises';
import { homedir } from 'node:os';
import { basename, isAbsolute, join } from 'node:path';
import { dailyTarget, noteError, writeDaily } from './daily.js';
import { pad, parseReminder } from './when.js';

export { parseReminder } from './when.js';

/**
 * @param {{settings:()=>{note_vault: string|null, note_folder: string|null, note_heading: string}, now?:()=>Date, vaultRegistry?:string}} options
 */
export function createNotes({ settings, now = () => new Date(), vaultRegistry = join(homedir(), 'Library', 'Application Support', 'obsidian', 'obsidian.json') }) {
  return {
    async vaults() {
      let registry;
      try { registry = JSON.parse(await readFile(vaultRegistry, 'utf8')); }
      catch (error) {
        if (error.code === 'ENOENT') return [];
        throw noteError('note_write_failed', 'Không đọc được danh sách vault Obsidian.');
      }
      return Object.values(registry?.vaults ?? {}).flatMap((vault) => {
        if (typeof vault?.path !== 'string' || !isAbsolute(vault.path)) return [];
        return [{ name: basename(vault.path), path: vault.path, open: vault.open === true }];
      });
    },

    /** @param {{text:string}} request */
    async add({ text }) {
      if (typeof text !== 'string' || !text.trim()) throw noteError('bad_request', 'Nội dung ghi nhanh không được để trống.');
      const { note_vault: vault, note_folder: folder, note_heading = 'Ghi nhanh' } = settings();
      const heading = typeof note_heading === 'string' ? note_heading.trim() : '';
      if (!heading || heading.length > 80 || /[\r\n]/.test(heading) || (folder != null && typeof folder !== 'string')) {
        throw noteError('bad_request', 'Cấu hình thư mục hoặc tiêu đề ghi nhanh không hợp lệ.');
      }
      if (typeof vault !== 'string' || !isAbsolute(vault)) {
        throw noteError('note_vault_missing', 'Hãy chọn vault Obsidian có sẵn.');
      }
      let root;
      try {
        root = await realpath(vault);
        if (!(await stat(root)).isDirectory()) throw noteError('note_vault_missing', 'Vault Obsidian không tồn tại hoặc không phải thư mục.');
      } catch (error) {
        if (error.code === 'ENOENT' || error.code === 'ENOTDIR') {
          throw noteError('note_vault_missing', 'Vault Obsidian không tồn tại hoặc không phải thư mục.');
        }
        if (error.code === 'note_vault_missing') throw error;
        throw noteError('note_write_failed', 'Không truy cập được vault Obsidian.');
      }
      const date = now();
      const line = `- ${pad(date.getHours())}:${pad(date.getMinutes())} ${text.replace(/\r\n|\r|\n/g, '\n  ')}`;
      try {
        const target = await dailyTarget(root, folder, date);
        const location = await writeDaily(root, target, date, heading, line);
        return { ...location, line, reminder: parseReminder(text, date) };
      } catch (error) {
        if (error.code === 'bad_request' || error.code === 'note_write_failed') throw error;
        throw noteError('note_write_failed', 'Không đọc hoặc ghi được tệp nhật ký.');
      }
    },
  };
}
