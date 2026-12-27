import test from 'node:test';
import assert from 'node:assert/strict';
import { agentText } from './agentmode.js';

const raw = 'ờ xem giúp tôi phần deploy, một là kiểm tra bản 12, hai là chạy test và nhớ không đổi route, đừng xoá tệp @src/bộ/route.js';
const good = 'Kiểm tra phần deploy.\n- Kiểm tra bản 12.\n- Chạy test.\nRàng buộc:\n- Không đổi route.\n- Đừng xoá tệp.\nTệp liên quan:\n- @src/bộ/route.js';

/** Mô phỏng endpoint trả về một bản viết lại, kể cả khi model không tuân thủ prompt. */
async function rewriteWith(input, answer) {
  return agentText({
    text: input,
    settings: { llm_provider: 'local' },
    localLlm: { endpoint: async () => ({ url: 'http://127.0.0.1:27828/v1', model: 'mẫu', key: 'mẫu' }) },
    fetchImpl: async () => Response.json({ choices: [{ message: { content: answer } }] }),
  });
}

test('giữ tệp tiếng Việt, bản 12 và hai phủ định khi tách yêu cầu thành danh sách', async () => {
  assert.deepEqual(await rewriteWith(raw, good), { text: good, error: null });
});

test('áp dụng tự sửa thay vì giữ phần đã nói nhầm', async () => {
  const input = 'ừm chạy test cho phần upload, không phải route cũ mà là route mới, à không, ý tôi là chỉ kiểm tra route mới thôi';
  const answer = 'Chỉ chạy test kiểm tra route mới cho phần upload.';
  assert.deepEqual(await rewriteWith(input, answer), { text: answer, error: null });
});

const rejected = { text: null, error: 'guard_rejected' };
for (const [title, output] of [
  ['không lấy 2 trong 12 làm số mới', good.replace('bản 12', 'bản 2')],
  ['không thêm số dưới dạng dấu đánh số', good.replace('- Chạy test.', '99. Chạy test.')],
  ['không bịa tên tệp bằng các từ có sẵn', good.replace('@src/bộ/route.js', '@src/route/bộ.js')],
  ['không cắt tiền tố của đường dẫn', good.replace('@src/bộ/route.js', '@src/bộ/route')],
  ['không lấy từ Latin nằm trong một từ khác', good.replace('Chạy test.', 'Chạy tes.')],
  ['không mất một phủ định dù còn phủ định khác', good.replace('Không đổi route.', 'Đổi route.')],
  ['không thêm phủ định có thể đảo yêu cầu', good.replace('Chạy test.', 'Không chạy test.')],
  ['không rút ngắn đến mức mất gần hết yêu cầu', 'Không deploy. Đừng xoá.'],
]) {
  test(title, async () => assert.deepEqual(await rewriteWith(raw, output), rejected));
}

test('giữ cách viết tên hàm và bỏ phủ định bị lặp do ngập ngừng', async () => {
  const input = 'xem giúp tôi phần getSession và nhớ là đừng, đừng thay đổi cách nó trả về dữ liệu nha vì nó đang được dùng';
  const answer = 'Xem phần getSession. Đừng thay đổi cách nó trả về dữ liệu.';
  assert.deepEqual(await rewriteWith(input, answer), { text: answer, error: null });
  assert.deepEqual(await rewriteWith(input, answer.replace('getSession', 'Getsession')), rejected);
});

test('không đếm nhầm từ không phải là tự sửa khi đó là câu hỏi', async () => {
  const input = 'xem giúp tôi vì sao nút lưu không phải lúc nào cũng hiện trong trang cài đặt, có lẽ thử xem sau khi tải lại trang';
  const answer = 'Xem giúp vì sao nút lưu lúc nào cũng hiện trong trang cài đặt; có lẽ thử xem sau khi tải lại trang.';
  assert.deepEqual(await rewriteWith(input, answer), rejected);
});
