import { execFile } from 'node:child_process';
import { access, constants } from 'node:fs/promises';
import { resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

export class ConvertUsageError extends Error {}

/** App chứa engine này, rồi tới app đã cài. `VFLOW_APP_BIN` để trỏ tới bản dựng khác. */
async function appBinary() {
  const candidates = process.env.VFLOW_APP_BIN ? [process.env.VFLOW_APP_BIN] : [
    fileURLToPath(new URL('../../../MacOS/VFlow', import.meta.url)),
    '/Applications/vflow.app/Contents/MacOS/VFlow',
  ];
  for (const path of candidates) {
    try { await access(path, constants.X_OK); return path; } catch { /* thử chỗ kế tiếp */ }
  }
  throw new Error('Đổi tệp cần app vflow trên macOS. Hãy cài vflow vào /Applications.');
}

/**
 * Chạy phần đổi tệp của app macOS mà không mở giao diện.
 * @param {{ paths: string[], steps?: string[], list?: boolean, signal?: AbortSignal }} options
 * @returns {Promise<{ report: any, failed: boolean }>}
 */
export async function runConvert({ paths, steps = [], list = false, signal }) {
  const binary = await appBinary();
  const args = ['--convert', ...(list ? ['--list'] : steps.flatMap((step) => ['--do', step])), '--', ...paths.map((path) => resolve(path))];
  return new Promise((done, reject) => {
    execFile(binary, args, { signal, maxBuffer: 16 * 1024 * 1024 }, (error, stdout, stderr) => {
      if (error && error.code !== 1) {
        const reason = stderr.trim().split('\n').at(-1);
        return reject(error.code === 2 ? new ConvertUsageError(reason) : new Error(reason || 'App vflow dừng giữa chừng.'));
      }
      try { done({ report: JSON.parse(stdout), failed: Boolean(error) }); }
      catch { reject(new Error('App vflow không trả kết quả. Bản đang cài có thể chưa hỗ trợ đổi tệp từ dòng lệnh.')); }
    });
  });
}
