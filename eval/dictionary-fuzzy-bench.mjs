import assert from 'node:assert/strict';
import { readFileSync, writeFileSync, mkdtempSync, rmSync } from 'node:fs';
import { cpus, tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { createDictionary } from '../engine/post/dictionary.js';
import { tokenize } from '../engine/post/text.js';

// Các biến thể tự soạn, phân tập theo thuật ngữ (không phải clip hay đầu ra STT).
const tune = {
  deploy: ['đi lôi', 'đi bờ lôi', 'đê plôi'],
  commit: ['côm mít', 'khơ mít', 'cơm mích'],
  push: ['púc', 'bu sờ'],
  pull: ['pung', 'bù lờ'],
  branch: ['bờ rang chờ', 'bờ ren chờ'],
  merge: ['mơ trờ', 'mô giơ'],
  rebase: ['ri bếch'],
  GitHub: ['ghích hấp', 'gít hấc'],
  clone: ['clôn đờ', 'kờ lôn'],
  spec: ['sờ pếch', 'sờ béc'],
  debug: ['đi búch', 'thi búc'],
  build: ['biy đờ', 'bưu đờ'],
  agent: ['ây rần', 'ây giầng'],
  token: ['tơ kần', 'tô khần'],
};
const holdout = {
  deployment: ['đi plôi mâng', 'đi bờ lôi mần', 'đê ploi mần'],
  'pull request': ['bun ri quýt', 'pun ri quếch', 'pu lờ dê quét'],
  'merge request': ['mơ dơ ri quét', 'mớt ri quếch'],
  worktree: ['guốt chi', 'uốt tri', 'quốc chi'],
  checkout: ['tréc ao', 'chét au'],
  fork: ['phóc kờ', 'phóc cơ', 'phúc cờ'],
  repo: ['ri bô', 'ry pô'],
  hotfix: ['hót phíc', 'hốc phích', 'hoát phít'],
  release: ['ri lích', 'rê lít'],
  rollback: ['rông bách', 'rôn bát', 'rôn pắc'],
  refactor: ['ri phác tờ rơ', 'ri phách tơ'],
  review: ['rê viu', 'ri viêu'],
  issue: ['ít xiêu', 'ích siu'],
  pipeline: ['pai pờ lây', 'pài lai nờ', 'pai nờ lai'],
  'CI/CD': ['si ai xi đi', 'xi ai si đê'],
  subagent: ['sắp ây giâng', 'xắp ây dần'],
  prompt: ['pờ rôm', 'phờ rong'],
  API: ['ây bi ai', 'ây pây ai'],
  'API key': ['ây pi ai ky', 'ây bi ai ki'],
  webhook: ['uếch húc', 'oép hút'],
  Docker: ['tốc cơ', 'đốt cơ'],
  Kubernetes: ['cu bơ nê tít', 'ku bơ nê tích', 'kiu bơ lê tịt'],
  Vercel: ['vơ sen', 'vơ xơ'],
  Nginx: ['en gin ít', 'en ghin ích'],
  Android: ['ang đơ roi', 'en đờ roi'],
  browser: ['bờ rao rơ', 'brao giơ'],
  framework: ['phờ rêm uốt', 'phờ rêm ruốc'],
  ChatGPT: ['trát gi pi ti', 'chát gi bi ti'],
  embedding: ['em bếch đinh', 'em bét tinh'],
  'fine-tune': ['phay tiun', 'phai tung'],
  latency: ['lây tần xê', 'nây tần xi'],
  queue: ['kiêu', 'kyu'],
  SSL: ['ếch ét eo', 'ét ếch eo'],
  OAuth: ['âu óch', 'ô ốt'],
  Discord: ['đích co', 'đít cốc'],
  schema: ['xờ ky ma', 'sờ ki mă'],
  streaming: ['sờ chim minh', 'xờ trim min'],
  websocket: ['uép xóc kịt', 'uép sóc kịch'],
};

const root = new URL('../', import.meta.url);
const read = (path) => readFileSync(new URL(path, root), 'utf8');
const seedPath = fileURLToPath(new URL('config/dictionary.seed.json', root));
const seed = JSON.parse(read('config/dictionary.seed.json')).entries;
const source = read('engine/post/dictionary.js');
const limit = /^const FUZZY_LIMIT = ([\d.]+);$/m;
const selected = Number(source.match(limit)[1]);
const lines = (text) => text.split('\n').filter((line) => line.trim());

/** Giữ văn xuôi và chữ hiển thị của liên kết; bỏ mã khối và địa chỉ đích. */
function prose(text) {
  return lines(text.replace(/```[\s\S]*?```/g, '\n').replace(/\]\([^)]*\)/g, ']').replaceAll(/https?:\/\/[^\s>)]+/g, ' '));
}

const corpora = {
  'đời thường tự soạn': lines(read('eval/dictionary-fuzzy-everyday.txt')),
  'eval/prompts': lines(read('eval/prompts/vi-en-40.txt')).map((line) => line.replace(/^\d+\.\s*/, '')),
  'eval/multilingual': JSON.parse(read('eval/multilingual/corpus.json'))
    // D là nhóm phiên âm thuật ngữ chủ đích, không phải mẫu âm tính. Các nhóm còn lại giữ như văn bản tham chiếu.
    .filter(({ id, text }) => !id.startsWith('d-') && /[ăâđêôơưà-ỹ]/iu.test(text)).map(({ text }) => text),
  'tài liệu': ['README.md', 'CONTRIBUTING.md', 'docs/manual-test-checklist.md', 'contract/engine-api.md'].flatMap((path) => prose(read(path))),
};
const normalize = (s) => tokenize(s).map((t) => t.folded).join(' ');
const terms = new Set(seed.map((entry) => entry.term));
const exact = new Set(seed.flatMap((entry) => entry.spoken.map(normalize)));
const seen = new Set();
function cases(data) {
  return Object.entries(data).flatMap(([term, variants]) => variants.map((voice) => {
    const key = normalize(voice);
    assert.ok(terms.has(term), `Không có thuật ngữ hạt giống: ${term}`);
    assert.ok(!exact.has(key), `Biến thể đã có trong hạt giống: ${voice}`);
    assert.ok(!seen.has(key), `Biến thể bị trùng: ${voice}`);
    seen.add(key);
    return { term, voice };
  }));
}
const tuneCases = cases(tune);
assert.ok(Object.keys(holdout).every((term) => !(term in tune)), 'Thuật ngữ phải tách giữa hai tập');
assert.ok(tokenize(corpora['đời thường tự soạn'].join(' ')).length >= 3000);

/** Chỉ đếm thay sai mới do gần âm; khớp đúng cũ không bị tính lẫn. */
function negatives(dict, show = false, unpunctuated = false) {
  return Object.fromEntries(Object.entries(corpora).map(([name, texts]) => {
    let words = 0, falseEdits = 0, exactEdits = 0;
    const examples = new Map();
    for (let text of texts) {
      const tokens = tokenize(text);
      words += tokens.length;
      if (unpunctuated) text = tokens.map((token) => token.lower).join(' ');
      for (const { type, from, to } of dict.applyPreview(text).applied) {
        if (from === to) continue;
        if (type === 'dictionary_fuzzy') {
          falseEdits++;
          if (show) examples.set(`${from} → ${to}`, (examples.get(`${from} → ${to}`) ?? 0) + 1);
        } else exactEdits++;
      }
    }
    return [name, { words, falseEdits, exactEdits, ...(show && { examples: [...examples] }) }];
  }));
}

/** @param {ReturnType<typeof createDictionary>} dict */
function positives(dict, inputs) {
  let correct = 0, wrongFuzzy = 0, wrongExactOnly = 0;
  for (const { term, voice } of inputs) {
    const r = dict.applyPreview(voice);
    const fuzzy = r.applied.some(({ type }) => type === 'dictionary_fuzzy');
    if (r.text === term && fuzzy) correct++;
    else if (r.text !== voice) {
      if (fuzzy) wrongFuzzy++;
      else wrongExactOnly++;
    }
  }
  return { correct, wrongFuzzy, wrongExactOnly, untouched: inputs.length - correct - wrongFuzzy - wrongExactOnly, total: inputs.length };
}

/** Dùng chính matcher đang chạy; chỉ đổi hằng ngưỡng trong bản module tạm của phép đo. */
async function atThreshold(value, temp, path) {
  let create = createDictionary;
  if (value !== selected) {
    const file = join(temp, `threshold-${value}.mjs`);
    writeFileSync(file, source.replace(limit, `const FUZZY_LIMIT = ${value};`).replace(
      /from '\.\/(text|phonetic)\.js'/g, (_, mod) => `from '${new URL(`engine/post/${mod}.js`, root).href}'`,
    ));
    ({ createDictionary: create } = await import(pathToFileURL(file).href));
  }
  return create({ path, seedPath, fuzzy: () => true });
}

function bench(temp) {
  // Mục giả có âm đầu chung, nhiều biến thể; dùng chính từ điển hạt giống cho 149 mục đầu.
  const onsets = 'b ch đ g h k l m n ng nh ph qu r s t th tr v x'.split(' ');
  const rhymes = 'an anh ap at ay em en ên eo i ia iên im in o oa oach om on ôn u ua uy ư ươn'.split(' ');
  const everyday = tokenize(corpora['đời thường tự soạn'].join(' ')).map((t) => t.lower);
  const texts = Array.from({ length: 12 }, (_, i) => everyday.slice(i * 210, i * 210 + 197).concat('đi', 'bờ', 'lôi').join(' '));
  for (const count of [4, 20]) {
    const synthetic = Array.from({ length: 5000 - seed.length }, (_, i) => {
      const lead = onsets[Math.floor(i / (onsets.length * rhymes.length))] + 'i';
      const middle = onsets[Math.floor(i / rhymes.length) % onsets.length] + rhymes[i % rhymes.length];
      return { term: `thuật_ngữ_${i}`, spoken: onsets.slice(0, count).map((end) => `tri ${lead} ${middle} ${end}ên`) };
    });
    const path = join(temp, `big-${count}.json`);
    writeFileSync(path, JSON.stringify({ entries: [...seed, ...synthetic] }));
    let start = performance.now();
    const dict = createDictionary({ path, seedPath, fuzzy: () => true, now: () => new Date(), log: () => {} });
    const openMs = performance.now() - start;
    start = performance.now();
    dict.applyPreview(texts[0]);
    const firstPreviewMs = performance.now() - start;
    for (let i = 0; i < 36; i++) dict.applyPreview(texts[i % texts.length]);
    const timings = Array.from({ length: 240 }, (_, i) => {
      const start = performance.now();
      dict.applyPreview(texts[i % texts.length]);
      return performance.now() - start;
    }).sort((a, b) => a - b);
    const applyTimings = texts.map((text) => {
      const start = performance.now();
      const result = dict.apply(text);
      const elapsed = performance.now() - start;
      assert.ok(result.applied.length, 'Phép đo apply phải có ghi lượt dùng');
      return elapsed;
    }).sort((a, b) => a - b);
    console.log(JSON.stringify({ entries: 5000, variants: synthetic.length * count + seed.reduce((sum, x) => sum + x.spoken.length, 0),
      wordsPerInput: 200, iterations: timings.length, openMs, firstPreviewMs,
      preview: { p50: timings[119], p95: timings[227], max: timings.at(-1) },
      apply: { p50: (applyTimings[5] + applyTimings[6]) / 2, max: applyTimings.at(-1) } }));
  }
}

const temp = mkdtempSync(join(tmpdir(), 'vflow-dictionary-fuzzy-'));
try {
  const path = join(temp, 'dictionary.json');
  console.log(JSON.stringify({ node: process.version, cpu: cpus()[0]?.model, selected }));
  for (const threshold of [0.025, 0.04, 0.055, 0.07, 0.085, 0.10, 0.12]) {
    const dict = await atThreshold(threshold, temp, path);
    const scores = negatives(dict, threshold === selected);
    console.log(JSON.stringify({ threshold, scores, tuning: positives(dict, tuneCases) }));
  }
  if (!process.argv.includes('--tune-only')) {
    const holdoutCases = cases(holdout);
    assert.ok(holdoutCases.length >= 60);
    const dict = await atThreshold(selected, temp, path);
    console.log(JSON.stringify({ holdout: positives(dict, holdoutCases), unpunctuated: negatives(dict, false, true) }));
    bench(temp);
  }
} finally {
  rmSync(temp, { recursive: true, force: true });
}
