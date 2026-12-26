import { spawn, execFileSync } from 'node:child_process';
import fs from 'node:fs/promises';
import { createRequire } from 'node:module';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { parseArgs } from 'node:util';
import { parseWav } from '../../engine/stt/audio.js';
import { createStt } from '../../engine/stt/index.js';
import { checkModelRuntime, pullModel } from '../../engine/stt/models.js';
import { findModel, modelDir } from '../../engine/stt/registry.js';
import { buildReport, compareMarkdown, runCompare } from '../compare.js';
import { score } from '../metrics.js';
import corpus from './corpus.json' with { type: 'json' };

const script = fileURLToPath(import.meta.url);
const modelIds = [
  'zipformer-vi-30m', 'vietnote-78m', 'vietnote-78m-streaming', 'cohere-transcribe-2-nano',
  'whisper-tiny-multilingual', 'qwen3-asr-0.6b',
];
const mixedEnglish = {
  'c-01': ['pull', 'request'], 'c-02': ['deploy', 'staging', 'test'],
  'c-03': ['email', 'team', 'marketing'], 'c-04': ['endpoint', 'timeout'],
};
const clips = corpus.filter(({ id }) => /^[abc]-0[1-4]$/.test(id));
const clipIds = clips.map(({ id }) => id);
const require = createRequire(import.meta.url);

function run(bin, args, env, signal) {
  return new Promise((resolve, reject) => {
    const child = spawn(bin, args, { env, signal, stdio: 'inherit' });
    let error;
    child.once('error', (err) => { error = err; });
    child.once('close', (code, sig) => {
      if (error) reject(error);
      else if (code === 0) resolve(undefined);
      else reject(new Error(`${path.basename(bin)} thoát ${sig ?? code}.`));
    });
  });
}

function readPressure() {
  const [level, swap, ram] = execFileSync('sysctl', [
    '-n', 'kern.memorystatus_vm_pressure_level', 'vm.swapusage', 'hw.memsize',
  ], { encoding: 'utf8' }).trim().split('\n');
  const pressure = Number(level);
  if (!Number.isInteger(pressure) || pressure < 1 || !swap || !(Number(ram) > 0)) {
    throw new Error('Không đọc được áp lực bộ nhớ và swap macOS; dừng để tránh nạp model khi thiếu RAM.');
  }
  return { pressure_level: pressure, swap: swap.trim(), physical_memory_bytes: Number(ram) };
}

function pairsIn(work) {
  return clips.map(({ id, text }) => ({
    name: id, ref: text, wav: path.join(work, 'wav', `${id}.wav`),
    english: id.startsWith('b-') ? true : mixedEnglish[id],
  }));
}

async function measure(work, id) {
  const home = path.join(work, 'home');
  const spec = findModel(id);
  const stt = createStt({ home, numThreads: 2, idleMinutes: () => 0 });
  const pairs = pairsIn(work);
  const runs = await runCompare({
    pairs, models: [id], stt, mode: 'raw',
    // Whisper thử chế độ auto, giữ một recognizer. Model chỉ nhận vi vẫn chấm cùng clip tiếng Anh.
    languageFor: (_, clip) => spec.engine === 'whisper' ? 'auto'
      : clip.english === true && spec.languages?.includes('en') ? 'en' : 'vi',
    readWave: async (file) => parseWav(await fs.readFile(file)),
    log: console.error,
  });
  if (!runs[id].load_error) runs[id].peak_rss_kib = process.resourceUsage().maxRSS;
  await fs.writeFile(path.join(work, 'run.json'), JSON.stringify(runs[id]));
}

async function compare(out, ids) {
  if (process.platform !== 'darwin') throw new Error('Bộ đo này cần macOS để dùng giọng Linh/Samantha và sysctl áp lực RAM.');
  const suite = { runtime: require('sherpa-onnx-node/package.json').version, threads: 2, checks: [], stopped: null };
  const work = await fs.mkdtemp(path.join(os.tmpdir(), 'vflow-local-stt-'));
  const home = path.join(work, 'home');
  const env = { ...process.env, VFLOW_HOME: home };
  const controller = new AbortController();
  const abort = () => controller.abort();
  process.once('SIGINT', abort);
  process.once('SIGTERM', abort);
  const child = (bin, args) => run(bin, args, env, controller.signal);
  const runs = {};
  const failed = (err) => {
    const error = { code: err.code ?? 'internal', reason: err.reason ?? null, message: err.message };
    return { load_error: error, load_ms: null, items: pairsIn(work).map(({ wav, ...p }) => ({ ...p, error })) };
  };
  const guard = (model, stage) => {
    controller.signal.throwIfAborted();
    const check = { model, stage, ...readPressure() };
    suite.checks.push(check);
    console.error(`[${model}] ${stage}: pressure=${check.pressure_level}; swap ${check.swap}`);
    if (check.pressure_level > 1) {
      throw Object.assign(new Error(`Dừng trước ${model} (${stage}): áp lực RAM mức ${check.pressure_level}.`), { reason: 'memory_pressure' });
    }
  };
  try {
    guard(ids[0], 'trước khi tạo WAV');
    await child(process.execPath, [fileURLToPath(new URL('./make-synthetic-set.mjs', import.meta.url)),
      '--out', path.join(work, 'wav'), '--clips', clipIds.join(',')]);
    for (const id of ids) {
      guard(id, 'trước khi tải');
      try {
        checkModelRuntime(findModel(id));
        await child(process.execPath, [script, '--child-pull', id, work]);
        guard(id, 'trước khi nạp');
        await child(process.execPath, [script, '--child-measure', id, work]);
        runs[id] = JSON.parse(await fs.readFile(path.join(work, 'run.json'), 'utf8'));
      } catch (err) {
        if (err.reason === 'memory_pressure' || controller.signal.aborted) throw err;
        runs[id] = failed(err);
        console.error(`[${id}] ${err.message}`);
      } finally {
        await fs.rm(modelDir(home, id), { recursive: true, force: true });
        await fs.rm(path.join(work, 'run.json'), { force: true });
      }
    }
  } catch (err) {
    suite.stopped = { reason: err.reason ?? err.code ?? 'internal', message: err.message };
    console.error(err.message);
  } finally {
    try {
      await fs.rm(work, { recursive: true, force: true });
    } finally {
      process.removeListener('SIGINT', abort);
      process.removeListener('SIGTERM', abort);
    }
  }
  const report = buildReport({
    set: 'Linh + Samantha · 4 vi, 4 en, 4 vi–en', meta: { synthetic: true, voice: 'Linh + Samantha' },
    count: clips.length, missing_ref: [], mode: 'raw', dictionary: 'không dùng', terms: null, runs,
    host: `${process.platform}-${process.arch} · ${os.cpus()[0]?.model ?? 'CPU không rõ'} · ${process.version}`,
  });
  const pending = ids.filter((id) => !(id in runs));
  // Đủ clip không chứng minh STT đã nghe được gì: yêu cầu ít nhất một câu vi có WER ≤ 50%.
  const viSmoke = Object.fromEntries(Object.entries(runs).map(([id, run]) => {
    const hit = run.items.find((it) => it.name.startsWith('a-') && !it.error && score(it.ref, it.raw).wer.rate <= 0.5);
    return [id, hit?.name ?? null];
  }));
  const notes = [
    `Runtime sherpa-onnx-node ${suite.runtime}; CPU ${suite.threads} luồng/model.`,
    'WER/CER thô, chỉ clip thành công; RTF = stt_ms / audio_ms. RSS đỉnh do HĐH ghi cho tiến trình nạp + nhận dạng; không gồm tải/giải nén. Thời gian nạp từ lúc gọi engine đến khi recognizer sẵn sàng.',
    `Kiểm tiếng Việt (ít nhất một clip thuần Việt có WER ≤ 50%): ${Object.entries(viSmoke).map(([id, clip]) => `${id}: ${clip ?? 'chưa đạt hoặc không chạy được'}`).join('; ') || 'chưa đo'}.`,
    suite.stopped ? `Dừng: ${suite.stopped.message}` : null,
    pending.length ? `Chưa đo: ${pending.map((id) => `\`${id}\``).join(', ')}.` : null,
    'Không đổi DEFAULT_MODEL.',
  ].filter(Boolean);
  await fs.mkdir(path.dirname(out), { recursive: true });
  await fs.writeFile(`${out}.json`, JSON.stringify({ ...report, suite: { ...suite, pending, vi_smoke: viSmoke } }, null, 2) + '\n');
  await fs.writeFile(`${out}.md`, `${notes.join('\n\n')}\n\n${Object.keys(runs).length ? compareMarkdown(report) : '**Chưa đo — không có số liệu.**\n'}`);
  if (suite.stopped || ids.some((id) => report.models[id]?.ok !== clips.length || !viSmoke[id])) process.exitCode = 1;
}

try {
  const [action, id, work] = process.argv.slice(2);
  if (action === '--child-pull' || action === '--child-measure') {
    const temp = await fs.realpath(os.tmpdir());
    const dir = await fs.realpath(work);
    if (path.dirname(dir) !== temp || !path.basename(dir).startsWith('vflow-local-stt-') || !modelIds.includes(id)) {
      throw new Error('Tiến trình con chỉ nhận model trong danh sách và thư mục đo tạm.');
    }
    if (action === '--child-pull') await pullModel(path.join(dir, 'home'), id, { log: console.error });
    else await measure(dir, id);
  } else {
    const { values } = parseArgs({ options: { out: { type: 'string' }, models: { type: 'string' } } });
    const ids = values.models ? [...new Set(values.models.split(','))] : modelIds;
    if (!values.out || ids.some((id) => !modelIds.includes(id))) throw new Error('Dùng --out <tiền-tố> [--models id1,id2,…].');
    await compare(path.resolve(values.out), ids);
  }
} catch (err) {
  console.error(err.message);
  process.exitCode = 1;
}
