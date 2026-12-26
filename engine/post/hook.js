// Hook cục bộ được người dùng bật rõ ràng. Không shell, không kế thừa biến môi trường chứa khoá.
import { execFile, spawn } from 'node:child_process';
import { lstat, realpath } from 'node:fs/promises';
import { dirname, join } from 'node:path';
import { promisify } from 'node:util';

const LIMIT_MS = 3000;
const MAX_OUTPUT_BYTES = 1024 * 1024;
const exec = promisify(execFile);
const ACL_WRITE = /^\s+\d+:.*\ballow\s+[^\n]*\b(?:write\w*|append|delete\w*|add_file|add_subdirectory|chown)\b/m;

/** @param {string} home @param {number} uid @param {number} deadline */
async function executablePath(home, uid, deadline) {
  const canonicalHome = await realpath(home);
  const hookDir = join(canonicalHome, 'hooks');
  const executable = join(hookDir, 'transcription');
  const file = await lstat(executable);
  if (!file.isFile() || file.uid !== uid || !(file.mode & 0o100) || (file.mode & 0o6022)) return null;

  // Thư mục ghi được bởi người khác cũng cho phép thay thế tệp sau khi đã kiểm tệp.
  const directories = [];
  for (let path = hookDir; ; path = dirname(path)) {
    const stat = await lstat(path);
    if (!stat.isDirectory() || (stat.uid !== uid && stat.uid !== 0)) return null;
    const writable = stat.mode & 0o022;
    // Thư mục tổ tiên dùng chung có sticky bit (ví dụ /tmp) bảo vệ mục của UID khác.
    if (writable && (path === hookDir || path === canonicalHome || !(stat.mode & 0o1000))) return null;
    directories.push(path);
    if (dirname(path) === path) break;
  }

  if (process.platform === 'darwin') {
    // ACL kiểu macOS có thể cấp quyền ghi dù mode bits không biểu hiện điều đó.
    const { stdout } = await exec('/bin/ls', ['-blde', executable, ...directories], {
      env: { LC_ALL: 'C' }, timeout: Math.max(1, Math.ceil(deadline - performance.now())), maxBuffer: 64 * 1024,
    });
    if (ACL_WRITE.test(stdout)) return null;
  }
  return executable;
}

/** @param {unknown} value */
const envString = (value) => typeof value === 'string' && !value.includes('\0') ? value : '';

/**
 * @param {{home: string, text: string, app?: string, site?: string}} args
 * @returns {Promise<{text: string, error: string|null}>}
 */
export async function runHook({ home, text, app, site }) {
  const fail = (error) => ({ text, error });
  const deadline = performance.now() + LIMIT_MS;
  const uid = process.geteuid?.();
  if (uid === undefined) return fail('hook_unsupported');
  let executable;
  try {
    executable = await executablePath(home, uid, deadline);
  } catch (err) {
    if (performance.now() >= deadline) return fail('hook_timeout');
    return fail(err.code === 'ENOENT' ? 'hook_missing' : 'hook_permissions');
  }
  if (!executable) return fail('hook_permissions');
  if (performance.now() >= deadline) return fail('hook_timeout');

  let child;
  try {
    child = spawn(executable, [], {
      detached: true,
      stdio: ['pipe', 'pipe', 'ignore'],
      env: { PATH: process.env.PATH, HOME: process.env.HOME, VFLOW_HOME: home, VFLOW_APP: envString(app), VFLOW_SITE: envString(site) },
    });
  } catch {
    return fail('hook_spawn');
  }

  return new Promise((resolve) => {
    /** @type {Buffer[]} */
    const chunks = [];
    let bytes = 0;
    let done = false;
    const timer = setTimeout(() => finish('hook_timeout'), Math.max(0, deadline - performance.now()));

    function finish(error) {
      if (done) return;
      done = true;
      clearTimeout(timer);
      if (error !== null) {
        if (child.pid !== undefined) {
          try { process.kill(-child.pid, 'SIGKILL'); } catch { /* Nhóm đã thoát. */ }
        }
        child.stdin.destroy();
        child.stdout.destroy();
        resolve(fail(error));
        return;
      }
      try {
        const output = chunks.length === 1 ? chunks[0] : Buffer.concat(chunks, bytes);
        const decoded = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(output);
        // `echo`/`sed`… luôn thêm một xuống dòng cuối: dán nguyên vào terminal/ô chat sẽ tự chạy lệnh
        // hoặc tự gửi. Chỉ giữ khi chính lời nói đã kết thúc bằng xuống dòng.
        resolve({ text: text.endsWith('\n') ? decoded : decoded.replace(/\r?\n$/, ''), error: null });
      } catch {
        resolve(fail('hook_encoding'));
      }
    }

    child.once('error', () => finish('hook_spawn'));
    child.once('close', (code) => finish(code === 0 ? null : 'hook_exit'));
    child.stdout.on('error', () => finish('hook_io'));
    child.stdout.on('data', (chunk) => {
      bytes += chunk.length;
      if (bytes > MAX_OUTPUT_BYTES) finish('hook_output_limit');
      else chunks.push(chunk);
    });
    child.stdin.on('error', (err) => { if (err.code !== 'EPIPE') finish('hook_io'); });
    child.stdin.end(text);
  });
}
