import assert from 'node:assert/strict';
import { execFile, spawn } from 'node:child_process';
import { once } from 'node:events';
import { mkdir, mkdtemp, rename, rm, symlink, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { promisify } from 'node:util';
import { test } from 'node:test';
import { createFileTagger } from './filetags.js';

const git = promisify(execFile);
const IDE = { app: 'com.microsoft.VSCode' };
const SAMPLE = 'Mở app controller chấm swift.';
const SAMPLE_TAGGED = 'Mở @client/Sources/VFlow/AppController.swift.';
const READY = 'ready chấm js';
const READY_TAG = '@ready.js';

async function temp(t) {
  const path = await mkdtemp(join(tmpdir(), 'vflow-filetags-'));
  t.after(() => rm(path, { recursive: true, force: true }));
  return path;
}

async function fixture(root, ...paths) {
  for (const path of paths) {
    const full = join(root, path);
    await mkdir(dirname(full), { recursive: true });
    await writeFile(full, '');
  }
}

async function indexed(tagger, input = READY, expected = READY_TAG) {
  const until = performance.now() + 2500;
  let actual;
  do {
    actual = tagger.apply(input, IDE).text;
    if (actual === expected) return;
    await delay(10);
  } while (performance.now() < until);
  assert.equal(actual, expected);
}

test('danh sách Git: cache lạnh không thay chữ; tên camelCase, snake_case, kebab và đuôi đánh vần', async (t) => {
  const root = await temp(t);
  const files = ['ready.js', 'client/Sources/VFlow/AppController.swift', 'lib/HTTPClient.ts',
    'tools/my_parser.py', 'docs/quick-start.md', 'src/index.test.js', 'src/index.test', '.env', '.config.json',
    'src/bộ_lọc.js', 'tools/SameName.js', 'src/same-name.js', 'other/Case.js', 'src/case.js'];
  await fixture(root, ...files, 'untracked.js', 'node_modules/vendor.js', 'ambiguous.md');
  await git('git', ['init', '-q'], { cwd: root });
  await git('git', ['add', '--', ...files, 'node_modules/vendor.js'], { cwd: root });
  const tagger = createFileTagger({ roots: () => [root], enabled: () => true });
  assert.deepEqual(tagger.apply(SAMPLE, IDE), { text: SAMPLE, applied: [] });
  await indexed(tagger);

  const positives = [
    [SAMPLE, SAMPLE_TAGGED],
    ['APP CONTROLLER CHẤM SWIFT', '@client/Sources/VFlow/AppController.swift'],
    ['AppController chấm swift', '@client/Sources/VFlow/AppController.swift'],
    ['HTTP client chấm tê ét', '@lib/HTTPClient.ts'],
    ['http client chấm t s', '@lib/HTTPClient.ts'],
    ['my_parser chấm pê i dài', '@tools/my_parser.py'],
    ['mở my parser chấm p y', 'mở @tools/my_parser.py'],
    ['quick-start chấm em đê', '@docs/quick-start.md'],
    ['quick start chấm mờ đê', '@docs/quick-start.md'],
    ['index chấm test chấm giê ét', '@src/index.test.js'],
    ['index chấm test', '@src/index.test'],
    ['chấm env', '@.env'],
    ['chấm config chấm json', '@.config.json'],
    ['bộ lọc chấm js', '@src/bộ_lọc.js'],
    ['Mở app controller chấm swift,\n  rồi quick start chấm em đi!',
      'Mở @client/Sources/VFlow/AppController.swift,\n  rồi @docs/quick-start.md!'],
  ];
  for (const [from, to] of positives) assert.equal(tagger.apply(from, IDE).text, to, from);
  assert.deepEqual(tagger.apply(SAMPLE, IDE).applied, [
    { type: 'file_tag', from: 'app controller chấm swift', to: '@client/Sources/VFlow/AppController.swift' },
  ]);

  for (const text of ['same name chấm js', 'case chấm js', 'untracked chấm js', 'vendor chấm js',
    'sửa tệp không biết chấm js', 'app controller chăm swift', 'AppController.swift', '@AppController.swift',
    '@client/AppController chấm swift', 'a.AppController chấm swift', 'app controller chấm swift/abc',
    'app controller\nchấm swift', 'app controller chấm\nswift', 'app controller, chấm swift',
    'unknown chấm index chấm test chấm js', 'index chấm test chấm xml', 'http client chấm t, s',
    'app/controller chấm swift', 'my parser chấm pê']) {
    assert.deepEqual(tagger.apply(text, IDE), { text, applied: [] });
  }

  for (const app of ['com.apple.Terminal', 'com.jetbrains.intellij', 'com.openai.chat']) {
    assert.equal(tagger.apply(SAMPLE, { app }).text, SAMPLE_TAGGED);
  }
  for (const app of ['com.apple.Notes', 'com.tinyspeck.slackmacgap', 'com.hnc.Discord', undefined]) {
    assert.deepEqual(tagger.apply(SAMPLE, { app }), { text: SAMPLE, applied: [] });
  }
});

test('quét cây không Git qua nhiều gốc, bỏ thư mục ẩn của Git, node_modules và liên kết', async (t) => {
  const tempRoot = await temp(t);
  const root = join(tempRoot, 'one');
  const other = join(tempRoot, 'two');
  await fixture(root, 'ready.js', 'nested/local.py', 'src/duplicate.js', '.git/secret.js', 'nested/node_modules/vendor.js');
  await fixture(other, 'duplicate.js', 'sub/second.md');
  const outside = join(tempRoot, 'outside');
  await fixture(outside, 'hidden.js');
  await symlink(outside, join(root, 'linked'), 'dir');
  await symlink(join(outside, 'hidden.js'), join(root, 'alias.js'));
  const tagger = createFileTagger({ roots: () => [root, other], enabled: () => true });
  await indexed(tagger);
  assert.equal(tagger.apply('local chấm pê y', IDE).text, '@nested/local.py');
  assert.equal(tagger.apply('second chấm md', IDE).text, '@sub/second.md');
  for (const text of ['duplicate chấm js', 'secret chấm js', 'vendor chấm js', 'hidden chấm js', 'alias chấm js']) {
    assert.deepEqual(tagger.apply(text, IDE), { text, applied: [] });
  }
});

test('vẫn lập chỉ mục khi không tìm thấy chương trình Git', async (t) => {
  const root = await temp(t);
  await fixture(root, 'ready.js');
  const path = process.env.PATH;
  process.env.PATH = root;
  t.after(() => {
    if (path === undefined) delete process.env.PATH;
    else process.env.PATH = path;
  });
  const tagger = createFileTagger({ roots: () => [root], enabled: () => true });
  await indexed(tagger);
});

test('Git trong thư mục con vẫn trả đường dẫn tính từ gốc cấu hình, không tìm ở thư mục anh em', async (t) => {
  const repo = await temp(t);
  await fixture(repo, 'src/ready.js', 'src/sub/nested.js', 'outside/other.js');
  await git('git', ['init', '-q'], { cwd: repo });
  await git('git', ['add', '.'], { cwd: repo });
  const tagger = createFileTagger({ roots: () => [join(repo, 'src')], enabled: () => true });
  await indexed(tagger);
  assert.equal(tagger.apply('nested chấm js', IDE).text, '@sub/nested.js');
  assert.equal(tagger.apply('other chấm js', IDE).text, 'other chấm js');
});

test('cache làm mới nền, đổi gốc hoặc tắt công tắc thì không dùng kết quả cũ', async (t) => {
  const work = await temp(t);
  const first = join(work, 'one');
  const second = join(work, 'two');
  await fixture(first, 'ready.js', 'before.js');
  await fixture(second, 'other.js');
  let tick = Date.now();
  let enabled = true;
  let roots = [first];
  t.mock.method(Date, 'now', () => tick);
  const tagger = createFileTagger({ roots: () => roots, enabled: () => enabled });
  await indexed(tagger);
  await rename(join(first, 'before.js'), join(first, 'after.js'));
  assert.equal(tagger.apply('before chấm js', IDE).text, '@before.js');
  assert.equal(tagger.apply('after chấm js', IDE).text, 'after chấm js');
  tick += 61_000;
  assert.equal(tagger.apply('before chấm js', IDE).text, '@before.js');
  await indexed(tagger, 'after chấm js', '@after.js');
  assert.equal(tagger.apply('before chấm js', IDE).text, 'before chấm js');

  roots = [second];
  assert.equal(tagger.apply(READY, IDE).text, READY);
  await indexed(tagger, 'other chấm js', '@other.js');
  assert.equal(tagger.apply(READY, IDE).text, READY);
  enabled = false;
  assert.equal(tagger.apply('other chấm js', IDE).text, 'other chấm js');
});

test('trần 50.000 tệp: khi vượt trần không dùng chỉ mục thiếu để quyết định tên duy nhất', async (t) => {
  const root = await temp(t);
  await fixture(root, 'ready.js');
  await git('git', ['init', '-q'], { cwd: root });
  await git('git', ['add', 'ready.js'], { cwd: root });
  const { stdout } = await git('git', ['hash-object', 'ready.js'], { cwd: root });
  const hash = stdout.trim();
  const inject = spawn('git', ['update-index', '--index-info'], { cwd: root, stdio: ['pipe', 'ignore', 'pipe'] });
  const closed = once(inject, 'close');
  let errors = '';
  inject.stderr.setEncoding('utf8').on('data', (chunk) => { errors += chunk; });
  // Tạo mục Git thật, không tạo 50.000 tệp vật lý. Tệp không có đuôi cũng tính vào trần.
  inject.stdin.end(Array.from({ length: 49_999 }, (_, i) => `100644 ${hash}\tdata/${i}\n`).join(''));
  assert.deepEqual(await closed, [0, null], errors);
  let tick = Date.now();
  t.mock.method(Date, 'now', () => tick);
  const tagger = createFileTagger({ roots: () => [root], enabled: () => true });
  await indexed(tagger);
  await fixture(root, 'extra/unrelated.js');
  await git('git', ['add', 'extra/unrelated.js'], { cwd: root });
  tick += 61_000;
  assert.equal(tagger.apply(READY, IDE).text, READY_TAG);
  await indexed(tagger, READY, READY);
});