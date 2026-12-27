import test from 'node:test';
import assert from 'node:assert/strict';
import { applyCursorContext } from './cursorcontext.js';

const apply = (text, before = '', after = '') => applyCursorContext(text, { before, after }).text;

test('viết thường giữa câu, viết hoa đầu ô, đầu dòng và sau dấu kết câu', () => {
  assert.equal(apply('Gửi báo cáo', 'Tôi sẽ'), ' gửi báo cáo');
  assert.equal(apply('gửi báo cáo'), 'Gửi báo cáo');
  assert.equal(apply('gửi báo cáo', 'Cần làm:\n  '), 'Gửi báo cáo');
  assert.equal(apply('gửi báo cáo', '“Xong rồi!”'), ' Gửi báo cáo');
  assert.equal(apply('gửi báo cáo', 'Xong rồi. '), 'Gửi báo cáo');
});

test('nối hai phía vừa đủ, không thêm cách ở đầu ô, sau dấu mở hoặc trước dấu phẩy', () => {
  assert.equal(apply('Gửi', 'Tôi sẽ', 'báo cáo'), ' gửi ');
  assert.equal(apply('Gửi ', 'Tôi sẽ ', 'báo cáo'), 'gửi ');
  assert.equal(apply('Tạm thời', 'Cài đặt (', ')'), 'tạm thời');
  assert.equal(apply('Ví dụ', 'Tôi ghi "', '"'), 'ví dụ');
  assert.equal(apply('mở ra', 'ghi “', '”'), 'mở ra');
  assert.equal(apply('Hôm nay', 'Tôi đến,', ','), ' hôm nay');
  assert.equal(apply(',', 'Tôi đến', ' rồi'), ',');
});

test('chép đúng chữ hoa và dấu của tên nhiều từ, cả hai phía con trỏ', () => {
  assert.equal(apply('Gặp nguyen van an', 'Hẹn với Nguyễn Văn An.'), ' Gặp Nguyễn Văn An');
  assert.equal(apply('Theo dõi da nang', '', 'thông tin Đà Nẵng'), 'Theo dõi Đà Nẵng ');
  assert.equal(apply('Gặp nguyen, van an', 'Hẹn với Nguyễn Văn An.'), ' Gặp nguyen, van an');
});

test('giữ chữ hoa của tên có sẵn và cách viết đúng của định danh, không suy diễn tên đơn', () => {
  assert.equal(apply('Hà Nội hôm nay', 'Tôi đến'), ' Hà Nội hôm nay');
  assert.equal(apply('API mới', 'Dùng'), ' API mới');
  assert.equal(apply('getsession và user_id', 'Mở getSession rồi xem USER_ID.'), ' getSession và USER_ID');
  assert.equal(apply('Dùng lan và hải', 'Đã gặp Lan, Hải.'), ' Dùng lan và hải');
  assert.equal(apply('Lan trước', 'Nhắn với Lan và Hải. Tôi sẽ gặp'), ' Lan trước');
});

test('không xét tên bên ngoài cửa sổ ngữ cảnh và không tạo sửa đổi giả', () => {
  const text = 'Xem ha noi và getuser';
  assert.deepEqual(applyCursorContext(text, { before: `Hà Nội ${' '.repeat(1000)}. `, after: `${' '.repeat(300)}getUser` }), { text, applied: [] });
  assert.deepEqual(applyCursorContext('Báo cáo', { before: 'Gửi' }), {
    text: ' báo cáo', applied: [{ type: 'cursor_context', from: 'Báo cáo', to: ' báo cáo' }],
  });
});
