// Tiến trình riêng giữ IPC với engine: kernel đóng kênh cả khi engine nhận SIGKILL.
// llama-server không thừa kế kênh; watchdog chịu trách nhiệm dừng và dọn gói đã giải nén.
import { spawn } from 'node:child_process';
import { rm } from 'node:fs/promises';

const [, , dir, binary, ...args] = process.argv;
if (!process.channel) process.exit(1);
if (process.connected) {
  const child = spawn(binary, args, { cwd: dir, stdio: 'ignore' });
  let force;
  function stop() {
    if (force || child.exitCode !== null || child.signalCode !== null) return;
    child.kill('SIGTERM');
    force = setTimeout(() => child.kill('SIGKILL'), 1000);
  }
  process.once('disconnect', stop);
  process.once('SIGTERM', stop);
  await new Promise((resolve) => {
    child.once('close', resolve);
    child.once('error', resolve);
  });
  clearTimeout(force);
}
await rm(dir, { recursive: true, force: true });
if (process.connected) process.disconnect();
