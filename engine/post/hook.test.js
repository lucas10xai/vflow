import test from 'node:test';
import assert from 'node:assert/strict';
import { chmodSync, mkdirSync, mkdtempSync, readFileSync, renameSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { spawnSync } from 'node:child_process';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { runHook } from './hook.js';

function setup(t) {
  const home = mkdtempSync(join(tmpdir(), 'vflow-hook-'));
  t.after(() => rmSync(home, { recursive: true, force: true }));
  const dir = join(home, 'hooks');
  const path = join(dir, 'transcription');
  mkdirSync(dir, { mode: 0o700 });
  return {
    home, dir, path,
    script: (body) => writeFileSync(path, `#!/bin/sh\n${body}\n`, { mode: 0o700 }),
    run: () => runHook({ home, text: 'Bản thử', app: 'com.example.Notes', site: 'notes.example' }),
  };
}

const POSIX = { skip: process.platform === 'win32' };

test('hook nhận stdin và ngữ cảnh, bảo toàn khoảng trắng đầu và chấp nhận chuỗi rỗng', POSIX, async (t) => {
  const f = setup(t);
  f.script('printf "  %s %s: " "$VFLOW_APP" "$VFLOW_SITE"; /bin/cat; printf "\\n"');
  assert.deepEqual(await f.run(), { text: '  com.example.Notes notes.example: Bản thử', error: null });
  f.script('exit 0');
  assert.deepEqual(await f.run(), { text: '', error: null });
});

test('hook bỏ đúng một xuống dòng cuối do echo thêm, trừ khi lời nói kết thúc bằng xuống dòng', POSIX, async (t) => {
  const f = setup(t);
  f.script('echo "$(/bin/cat)"');
  assert.equal((await f.run()).text, 'Bản thử');
  assert.equal((await runHook({ home: f.home, text: 'dòng một\n' })).text, 'dòng một\n');
  f.script('printf "a\\nb\\n\\n"');
  assert.equal((await f.run()).text, 'a\nb\n');
});

test('hook giữ nguyên chữ khi bị lỗi, không trả stdout/stderr một phần', POSIX, async (t) => {
  const f = setup(t);
  f.script('printf "không được trả"; printf "không được lộ" >&2; exit 3');
  assert.deepEqual(await f.run(), { text: 'Bản thử', error: 'hook_exit' });
  f.script('/usr/bin/head -c 1048577 /dev/zero');
  assert.deepEqual(await f.run(), { text: 'Bản thử', error: 'hook_output_limit' });
});

test('hook từ chối tệp/symlink không an toàn hoặc thư mục chứa ghi được bởi người khác', POSIX, async (t) => {
  const f = setup(t);
  assert.deepEqual(await f.run(), { text: 'Bản thử', error: 'hook_missing' });
  f.script('printf "không được chạy"');
  for (const mode of [0o600, 0o720, 0o702]) {
    chmodSync(f.path, mode);
    assert.deepEqual(await f.run(), { text: 'Bản thử', error: 'hook_permissions' });
  }
  chmodSync(f.path, 0o700);
  chmodSync(f.dir, 0o722);
  assert.deepEqual(await f.run(), { text: 'Bản thử', error: 'hook_permissions' });
  chmodSync(f.dir, 0o700);
  const target = join(f.dir, 'target');
  renameSync(f.path, target);
  symlinkSync(target, f.path);
  assert.deepEqual(await f.run(), { text: 'Bản thử', error: 'hook_permissions' });
});

test('hook hết hạn giết tiến trình con kể cả khi tiến trình cha đã thoát', POSIX, async (t) => {
  const f = setup(t);
  f.script('/bin/sleep 30 &\nprintf "%s" "$!" > "$VFLOW_HOME/pid"\nexit 0');
  const result = await f.run();
  const pid = readFileSync(join(f.home, 'pid'), 'utf8');
  const ps = spawnSync('/bin/ps', ['-p', pid, '-o', 'stat='], { encoding: 'utf8' });
  const gone = ps.status === 1 || (ps.status === 0 && ps.stdout.trim().startsWith('Z'));
  if (!gone && /^\d+$/.test(pid)) {
    try { process.kill(Number(pid), 'SIGKILL'); } catch { /* Đã thoát. */ }
  }
  assert.deepEqual(result, { text: 'Bản thử', error: 'hook_timeout' });
  assert.ok(gone, `tiến trình con còn sống: ${ps.stdout.trim()}`);
});
