import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs/promises';
import { syncBuiltinESMExports } from 'node:module';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { createNotes, parseReminder } from './index.js';

const evening = new Date(2026, 11, 31, 23, 40);
const morning = new Date(2026, 11, 31, 7, 30);

const examples = [
  ['Nhắc tôi gọi khách mai lúc 3 giờ chiều nhé.', 'Gọi khách', '2027-01-01T15:00'],
  ['Ngày kia nhắc anh gọi khách.', 'Gọi khách', '2027-01-02T09:00'],
  ['Hôm nay nhắc em gọi khách.', 'Gọi khách', '2026-12-31T09:00', morning],
  ['Nhắc mình mua sữa tối nay', 'Mua sữa', '2026-12-31T20:00', morning],
  ['Nhớ gọi khách sáng mai', 'Gọi khách', '2027-01-01T08:00'],
  ['Hẹn gặp đối tác thứ sáu', 'Gặp đối tác', '2027-01-01T09:00'],
  ['Đặt lịch demo thứ sáu tuần sau', 'Demo', '2027-01-08T09:00'],
  ['Nhắc tôi họp chủ nhật', 'Họp', '2027-01-03T09:00'],
  ['Nhắc tôi họp thứ 4 tuần tới', 'Họp', '2027-01-06T09:00'],
  ['Nhắc tôi họp thứ năm', 'Họp', '2027-01-07T09:00'],
  ['Chủ nhật tuần này, nhắc tôi dọn nhà', 'Dọn nhà', '2027-01-03T09:00'],
  ['Hẹn gặp ngày 5 tháng 1', 'Gặp', '2027-01-05T09:00'],
  ['Hẹn gặp ngày năm tháng một', 'Gặp', '2027-01-05T09:00'],
  ['Hẹn gặp 5/1', 'Gặp', '2027-01-05T09:00'],
  ['Hẹn gặp ngày 05/01/2027 lúc 15h30', 'Gặp', '2027-01-05T15:30'],
  ['Hẹn gặp ngày 29/2', 'Gặp', '2028-02-29T09:00'],
  ['Hẹn gặp ngày 31', 'Gặp', '2027-01-31T09:00'],
  ['Nhắc tôi xem tin lúc 15h30', 'Xem tin', '2027-01-01T15:30'],
  ['Nhắc tôi xem tin lúc 15:30', 'Xem tin', '2027-01-01T15:30'],
  ['Nhắc tôi gửi bản vẽ 8 rưỡi tối', 'Gửi bản vẽ', '2027-01-01T20:30'],
  ['Nhắc tôi gửi bản vẽ tám rưỡi tối', 'Gửi bản vẽ', '2027-01-01T20:30'],
  ['Lúc chín giờ kém mười lăm nhắc tôi gửi thư', 'Gửi thư', '2027-01-01T08:45'],
  ['Nhắc tôi chốt đơn lúc mười lăm giờ ba mươi', 'Chốt đơn', '2027-01-01T15:30'],
  ['Nhắc tôi chạy bộ 8 giờ rưỡi sáng mai', 'Chạy bộ', '2027-01-01T08:30'],
  ['Nhắc tôi gửi thư lúc 12 giờ đêm nay', 'Gửi thư', '2027-01-01T00:00'],
  ['Nhắc tôi gửi thư lúc không giờ', 'Gửi thư', '2027-01-01T00:00'],
  ['Nhắc tôi gửi thư lúc không giờ linh năm', 'Gửi thư', '2027-01-01T00:05'],
  ['Nhắc tôi gửi thư lúc 1 giờ đêm', 'Gửi thư', '2027-01-01T01:00', new Date(2027, 0, 1, 0, 30)],
  ['Nhắc tôi gọi lúc 0 giờ kém 15', 'Gọi', '2026-12-31T23:45'],
  ['Nhắc tôi tắt bếp sau 30 phút', 'Tắt bếp', '2027-01-01T00:10'],
  ['Nhắc tôi tắt bếp sau ba mươi phút', 'Tắt bếp', '2027-01-01T00:10'],
  ['Nhắc tôi gọi lại sau hai mươi mốt phút', 'Gọi lại', '2027-01-01T00:01'],
  ['Nhắc tôi dậy 2 tiếng nữa', 'Dậy', '2027-01-01T01:40'],
  ['Nhắc tôi dậy hai tiếng nữa', 'Dậy', '2027-01-01T01:40'],
  ['Nhắc tôi tắt bếp nửa tiếng nữa', 'Tắt bếp', '2027-01-01T00:10'],
  ['Nhắc tôi đi công tác ba ngày nữa', 'Đi công tác', '2027-01-03T09:00'],
  ['Đặt lịch tiêm lúc 15h sau 1 ngày', 'Tiêm', '2027-01-01T15:00'],
  ['Nhớ dọn nhà vào chiều mai', 'Dọn nhà', '2027-01-01T14:00'],
  ['Nhắc tôi buổi trưa gọi khách', 'Gọi khách', '2027-01-01T12:00'],
  ['Nhắc tôi gọi ba khách vào ngày mai', 'Gọi ba khách', '2027-01-01T09:00'],
  ['Nhắc tôi ăn tối mai lúc 7 giờ tối', 'Ăn tối', '2027-01-01T19:00'],
  ['Nhắc tôi nghỉ trưa mai', 'Nghỉ trưa', '2027-01-01T12:00'],
  ['Hôm qua 3 giờ tôi gọi khách', null],
  ['Nhắc tôi hôm qua gọi khách', null],
  ['Tối nay đi ăn ngoài', null],
  ['Tôi nhớ mai có cuộc hẹn', null],
  ['Nhắc tôi gọi khách', null],
  ['Nhắc tôi ăn tối', null],
  ['Nhắc tôi gọi khách lúc khoảng 3 giờ', null],
  ['Nhắc tôi gọi khách lúc 15h90', null],
  ['Nhắc tôi gọi khách ngày 30/2', null],
  ['Nhắc tôi gọi khách tối nay', null],
  ['Nhắc tôi gọi khách mai hoặc ngày kia', null],
  ['Nhắc tôi gặp hôm nay lúc 7h', null, null, morning],
  ['Nhắc tôi họp 7 giờ hoặc 9 giờ', null],
  ['Nhắc tôi mai', null],
];

for (const [text, title, due, now = evening] of examples) {
  test(`Hiểu thời điểm: ${text}`, () => {
    assert.deepEqual(parseReminder(text, now), title ? { title, due } : null);
  });
}

async function fixture(t) {
  const base = await fs.mkdtemp(join(tmpdir(), 'vflow-notes-'));
  t.after(() => fs.rm(base, { recursive: true, force: true }));
  const root = join(await fs.realpath(base), 'vault');
  await fs.mkdir(root);
  const settings = { note_vault: root, note_folder: 'Nhật ký', note_heading: 'Ghi nhanh' };
  const registry = join(base, 'obsidian.json');
  const notes = createNotes({ settings: () => settings, now: () => evening, vaultRegistry: registry });
  const write = async (path, content) => {
    const full = join(root, path);
    await fs.mkdir(dirname(full), { recursive: true });
    await fs.writeFile(full, content);
    return full;
  };
  const read = (path) => fs.readFile(join(root, path), 'utf8');
  return { root, base, settings, registry, notes, write, read };
}

const daily = 'Nhật ký/2026-12-31.md';

test('Liệt kê vault từ đăng ký Obsidian, không động đến vault thật', async (t) => {
  const { root, base, registry, notes } = await fixture(t);
  assert.deepEqual(await notes.vaults(), []);
  const closed = join(base, 'vault khác');
  await fs.writeFile(registry, JSON.stringify({ vaults: {
    a: { path: root, open: true, ts: 42 }, b: { path: closed }, c: { path: 'tương đối' },
  } }));
  assert.deepEqual(await notes.vaults(), [
    { name: 'vault', path: root, open: true }, { name: 'vault khác', path: closed, open: false },
  ]);
});

test('Tạo nhật ký và trả lời nhắc nhưng giữ nguyên nội dung đã nói', async (t) => {
  const { notes, root, read, write } = await fixture(t);
  await write('.obsidian/daily-notes.json', JSON.stringify({ folder: 'Bỏ qua', format: 'X' }));
  const result = await notes.add({ text: 'Nhắc tôi gọi khách\nmai 15h30' });
  const line = '- 23:40 Nhắc tôi gọi khách\n  mai 15h30';
  assert.deepEqual(result, { path: join(root, daily), relative_path: daily, line, reminder: { title: 'Gọi khách', due: '2027-01-01T15:30' } });
  assert.equal(await read(daily), `## Ghi nhanh\n${line}\n`);
});

test('Dùng Periodic Notes trước Daily Notes, đổ mẫu và tạo thư mục theo tuần', async (t) => {
  const { settings, notes, write, read } = await fixture(t);
  settings.note_folder = null;
  await write('.obsidian/daily-notes.json', JSON.stringify({ folder: 'Không dùng', format: 'X' }));
  await write('.obsidian/plugins/periodic-notes/data.json', JSON.stringify({ daily: { enabled: true, folder: 'Theo ngày', format: 'gggg/[Tuần] ww/YY-M-D ddd', template: 'Mẫu/ngày' } }));
  await write('Mẫu/ngày.md', '# {{title}}\r\n{{date}} · {{date:YYYY/MM/DD dddd}} · {{time}} · {{time:h:mm A}}\r\n');
  const result = await notes.add({ text: 'Chốt đơn' });
  assert.equal(result.relative_path, 'Theo ngày/2027/Tuần 01/26-12-31 Thu.md');
  assert.equal(await read(result.relative_path), '# 26-12-31 Thu\r\n2026-12-31 · 2026/12/31 Thursday · 23:40 · 11:40 PM\r\n\r\n## Ghi nhanh\r\n- 23:40 Chốt đơn\r\n');
});

test('Periodic Notes tắt: dùng Daily Notes và báo lỗi token lạ', async (t) => {
  const { settings, notes, write, read } = await fixture(t);
  settings.note_folder = null;
  await write('.obsidian/plugins/periodic-notes/data.json', JSON.stringify({ daily: { enabled: false, folder: 'Bỏ qua' } }));
  await write('.obsidian/daily-notes.json', JSON.stringify({ folder: 'Ngày', format: 'YYYY/[ngày] MM-DD', template: 'Mẫu.md' }));
  await write('Mẫu.md', '## Ghi nhanh\n- Mẫu\n');
  const result = await notes.add({ text: 'Chốt đơn' });
  assert.equal(result.relative_path, 'Ngày/2026/ngày 12-31.md');
  assert.equal(await read(result.relative_path), '## Ghi nhanh\n- Mẫu\n- 23:40 Chốt đơn\n');
  await write('.obsidian/daily-notes.json', JSON.stringify({ folder: 'Sai', format: 'YYYY-Q' }));
  await assert.rejects(notes.add({ text: 'Chốt đơn' }), { code: 'note_write_failed', message: /token/ });
});

test('Chèn đúng cuối mục, giữ nguyên BOM, CRLF, YAML và heading trong mã', async (t) => {
  const { notes, write, read } = await fixture(t);
  const before = '\uFEFF---\r\nđề: |\r\n  ## Ghi nhanh\r\n---\r\n```md\r\n## Ghi nhanh\r\n```\r\n## Ghi nhanh ##\r\n- mục cũ\r\n~~~\r\n## Không thoát mục\r\n~~~\r\n### Mục con\r\n- mục con cũ\r\n';
  const after = '\r\n## Mục khác\r\nKhông thay đổi';
  await write(daily, before + after);
  await notes.add({ text: 'Dòng đầu\nDòng sau' });
  assert.equal(await read(daily), before + '- 23:40 Dòng đầu\r\n  Dòng sau\r\n' + after);
});

test('Chèn trước tiêu đề Setext và không cần dòng trống ở cuối tệp', async (t) => {
  const { notes, write, read } = await fixture(t);
  await write(daily, 'Ghi nhanh\n---------\nMục cũ\n\nMục khác\n=========\nKhông đổi');
  await notes.add({ text: 'Mục mới' });
  assert.equal(await read(daily), 'Ghi nhanh\n---------\nMục cũ\n- 23:40 Mục mới\n\nMục khác\n=========\nKhông đổi');
});

test('Hai lượt ghi đồng thời giữ cả hai dòng', async (t) => {
  const { notes, settings, read } = await fixture(t);
  const otherEngine = createNotes({ settings: () => settings, now: () => evening });
  await Promise.all([notes.add({ text: 'Nội dung một' }), otherEngine.add({ text: 'Nội dung hai' })]);
  const lines = (await read(daily)).trimEnd().split('\n');
  assert.equal(lines[0], '## Ghi nhanh');
  assert.deepEqual(lines.slice(1).sort(), ['- 23:40 Nội dung hai', '- 23:40 Nội dung một']);
});

test('Đọc lại thay đổi từ Obsidian trước khi thay thế tệp', async (t) => {
  const { notes, write, read } = await fixture(t);
  const path = await write(daily, '## Ghi nhanh\n- Cũ\n');
  const chmod = fs.chmod;
  let externalWrite = false;
  t.mock.method(fs, 'chmod', async (...args) => {
    if (!externalWrite) {
      externalWrite = true;
      await fs.writeFile(path, '## Ghi nhanh\n- Cũ\n- Obsidian vừa lưu\n');
    }
    return chmod(...args);
  });
  syncBuiltinESMExports();
  try { await notes.add({ text: 'Ghi nhanh bằng giọng nói' }); }
  finally { t.mock.restoreAll(); syncBuiltinESMExports(); }
  assert.equal(await read(daily), '## Ghi nhanh\n- Cũ\n- Obsidian vừa lưu\n- 23:40 Ghi nhanh bằng giọng nói\n');
});

test('Không ghi đè tệp Obsidian tạo trong lúc ghi nhanh', async (t) => {
  const { notes, root, read } = await fixture(t);
  const link = fs.link;
  t.mock.method(fs, 'link', async (...args) => {
    await fs.writeFile(join(root, daily), '## Ghi nhanh\n- Obsidian vừa tạo\n', { flag: 'wx' });
    return link(...args);
  });
  syncBuiltinESMExports();
  try { await notes.add({ text: 'Ghi nhanh bằng giọng nói' }); }
  finally { t.mock.restoreAll(); syncBuiltinESMExports(); }
  assert.equal(await read(daily), '## Ghi nhanh\n- Obsidian vừa tạo\n- 23:40 Ghi nhanh bằng giọng nói\n');
});

test('Tiêu đề kết thúc bằng dấu thăng vẫn dùng đúng mục trong lần ghi sau', async (t) => {
  const { notes, settings, read } = await fixture(t);
  settings.note_heading = 'Việc #';
  await notes.add({ text: 'Mục một' });
  await notes.add({ text: 'Mục hai' });
  assert.equal(await read(daily), '## Việc # ##\n- 23:40 Mục một\n- 23:40 Mục hai\n');
});

test('Không tạo vault thiếu hoặc ghi vào một đường dẫn không phải vault', async (t) => {
  const { notes, base, settings, write } = await fixture(t);
  settings.note_vault = join(base, 'không tồn tại');
  await assert.rejects(notes.add({ text: 'Mục mới' }), { code: 'note_vault_missing' });
  await assert.rejects(fs.stat(settings.note_vault), { code: 'ENOENT' });
  settings.note_vault = await write('không là thư mục.txt', 'Không được đổi');
  await assert.rejects(notes.add({ text: 'Mục mới' }), { code: 'note_vault_missing' });
  assert.equal(await fs.readFile(settings.note_vault, 'utf8'), 'Không được đổi');
});

test('Chặn traversal, đường dẫn tuyệt đối và symlink thoát vault', async (t) => {
  const { notes, root, base, settings, write } = await fixture(t);
  const outside = join(base, 'ngoài vault');
  await fs.mkdir(outside);
  await fs.symlink(outside, join(root, 'liên kết'));
  for (const folder of ['../ngoài vault', outside, 'liên kết/thư mục con']) {
    settings.note_folder = folder;
    await assert.rejects(notes.add({ text: 'Mục mới' }), { code: 'bad_request' });
  }
  settings.note_folder = null;
  await write('.obsidian/daily-notes.json', JSON.stringify({ format: '[../]YYYY-MM-DD' }));
  await assert.rejects(notes.add({ text: 'Mục mới' }), { code: 'bad_request' });
  settings.note_folder = 'Nhật ký';
  await fs.mkdir(join(root, 'Nhật ký'));
  const victim = join(outside, 'đích.md');
  await fs.writeFile(victim, 'Không được đổi');
  await fs.symlink(victim, join(root, daily));
  await assert.rejects(notes.add({ text: 'Mục mới' }), { code: 'bad_request' });
  assert.deepEqual(await fs.readdir(outside), ['đích.md']);
  assert.equal(await fs.readFile(victim, 'utf8'), 'Không được đổi');
});

test('Symlink trong vault: ghi đích nguyên tử và giữ liên kết', async (t) => {
  const { notes, root, write, read } = await fixture(t);
  const path = await write('Tệp đích.md', '## Ghi nhanh\n');
  await fs.mkdir(join(root, 'Nhật ký'));
  const alias = join(root, daily);
  await fs.symlink(path, alias);
  const result = await notes.add({ text: 'Mục mới' });
  assert.equal(result.relative_path, daily);
  assert.equal(await read('Tệp đích.md'), '## Ghi nhanh\n- 23:40 Mục mới\n');
  assert.equal(await fs.readlink(alias), path);
});
