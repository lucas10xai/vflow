import test from 'node:test';
import assert from 'node:assert/strict';
import { voiceEdit } from './voiceedit.js';

test('khớp nguyên từ, gấp dấu thanh và chỉ thay chỗ cuối', () => {
  assert.deepEqual(voiceEdit('đổi mau thành GitHub', 'Màu xanh, màu đỏ và màu sắc.'), {
    text: 'Màu xanh, màu đỏ và GitHub sắc.', op: 'replace',
  });
  assert.equal(voiceEdit('đổi cam thành xanh', 'Camera đang bật.'), null);
});

test('giữ nguyên cách viết thuật ngữ ở cả đầu và giữa câu', () => {
  assert.deepEqual(voiceEdit('sửa điện thoại bằng iPhone', 'Điện thoại màu trắng.'), { text: 'iPhone màu trắng.', op: 'replace' });
  assert.deepEqual(voiceEdit('đổi màu cam thành màu đỏ', 'Màu cam rất đẹp.'), { text: 'Màu đỏ rất đẹp.', op: 'replace' });
});

test('tìm điểm tách khi bên trái hoặc bên phải có thành hoặc bằng', () => {
  assert.deepEqual(voiceEdit('thay hoàn thành bằng thành công', 'Đã hoàn thành.'), { text: 'Đã thành công.', op: 'replace' });
  assert.deepEqual(voiceEdit('đổi báo thành báo thành công', 'Gửi báo.'), { text: 'Gửi báo thành công.', op: 'replace' });
  assert.deepEqual(voiceEdit('thay cân bằng màu bằng trắng', 'Chỉnh cân bằng màu đi.'), { text: 'Chỉnh trắng đi.', op: 'replace' });
});

test('không sửa khi thiếu đích, khi chỉ là câu kể, hay khi vượt ngưỡng 14 từ', () => {
  assert.equal(voiceEdit('đổi nút thành màu xanh', 'Màu nền hiện tại là đỏ.'), null);
  assert.equal(voiceEdit('tôi muốn đổi nút thành màu xanh', 'Nút này dùng để lưu.'), null);
  assert.equal(voiceEdit('đổi nút thành màu xanh rồi sau đó làm tiếp tất cả những việc tôi đã nói trước buổi họp', 'Nút này dùng để lưu.'), null);
  assert.equal(voiceEdit('đổi nút thành màu xanh. Thêm chữ đi.', 'Nút này dùng để lưu.'), null);
  assert.equal(voiceEdit('đổi nút thành xanh rồi xoá nút lưu', 'Nút này dùng để lưu.'), null);
});

test('xoá đầu câu, xoá giữa hai dấu phẩy và xoá từ cuối không để lại khoảng trắng thừa', () => {
  assert.deepEqual(voiceEdit('bỏ hôm nay', 'Hôm nay, tôi đi làm.'), { text: 'Tôi đi làm.', op: 'remove' });
  assert.deepEqual(voiceEdit('xoá hôm nay', 'Em sẽ gửi, hôm nay, cho anh.'), { text: 'Em sẽ gửi, cho anh.', op: 'remove' });
  assert.deepEqual(voiceEdit('bỏ từ cuối', 'Nút lưu mới!'), { text: 'Nút lưu!', op: 'remove' });
  assert.deepEqual(voiceEdit('bỏ chữ cuối', 'Tôi đi. Xong.'), { text: 'Tôi đi.', op: 'remove' });
});

test('xoá câu cuối có dấu ngoặc kép hoặc tên tệp, xoá câu vừa nói thì xoá hết', () => {
  assert.deepEqual(voiceEdit('bỏ câu cuối', 'Câu đầu! “Mở settings.json.”'), { text: 'Câu đầu!', op: 'remove' });
  assert.deepEqual(voiceEdit('bỏ câu cuối', '“Không.” Đây là câu cuối'), { text: '“Không.”', op: 'remove' });
  assert.deepEqual(voiceEdit('xoá câu vừa rồi', 'Một câu. Và một câu nữa.'), { text: '', op: 'remove' });
  assert.deepEqual(voiceEdit('xóa câu vừa nói', 'Một câu. Và một câu nữa.'), { text: '', op: 'remove' });
});

test('viết hoa từng từ tại chỗ xuất hiện cuối', () => {
  assert.deepEqual(voiceEdit('viết hoa ha nội', 'Tôi đi hà nội rồi rời hà nội.'), { text: 'Tôi đi hà nội rồi rời Hà Nội.', op: 'capitalize' });
});

test('chỉ tìm gần âm khi không có chỗ khớp đúng', () => {
  assert.deepEqual(voiceEdit('đổi châu thành An', 'Chào trâu.'), { text: 'Chào An.', op: 'replace' });
  assert.deepEqual(voiceEdit('đổi châu thành An', 'Chào Châu, chào trâu.'), { text: 'Chào An, chào trâu.', op: 'replace' });
});
