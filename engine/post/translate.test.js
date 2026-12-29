import test from 'node:test';
import assert from 'node:assert/strict';
import { checkTranslateGuard, chinesePunctuation } from './translate.js';

test('guard dịch chặn lời dẫn, nguyên văn tiếng Việt và câu trả lời rỗng', () => {
  assert.equal(checkTranslateGuard('xin chào bạn hôm nay', 'Here is the translation: Hello', 'en'), false);
  assert.equal(checkTranslateGuard('xin chào bạn hôm nay', 'Xin chào bạn hôm nay', 'en'), false);
  assert.equal(checkTranslateGuard('xin chào bạn hôm nay', '', 'en'), false);
});

test('guard dịch nhận bản dịch hợp lý, gồm cả ngôn ngữ CJK ngắn hơn', () => {
  assert.equal(checkTranslateGuard('xin chào bạn hôm nay', 'Hello my friend today', 'en'), true);
  assert.equal(checkTranslateGuard('xin chào bạn hôm nay', '你好朋友', 'zh'), true);
});

test('guard dịch chặn sai ngôn ngữ đích nhưng cho giữ nguyên lệnh', () => {
  assert.equal(checkTranslateGuard('cảm ơn chị nhé', 'Thank you so much', 'zh'), false);
  assert.equal(checkTranslateGuard('cảm ơn chị nhé', '谢谢姐', 'en'), false);
  assert.equal(checkTranslateGuard('npm run build', 'npm run build', 'zh'), true);
});

test('guard dịch cho giữ tên người có dấu trong câu ngắn, vẫn chặn khi trả nguyên tiếng Việt', () => {
  assert.equal(checkTranslateGuard('gửi báo cáo cho Tuấn', '把报告发给Tuấn', 'zh'), true);
  assert.equal(checkTranslateGuard('gửi nó cho Tuấn', 'Send it to Tuấn', 'en'), true);
  assert.equal(checkTranslateGuard('gửi báo cáo cho tuấn', '把报告发给tuấn', 'zh'), true);
  assert.equal(checkTranslateGuard('gửi nó cho tuấn', 'send it to tuấn', 'en'), true);
  assert.equal(checkTranslateGuard('chào Tuấn', 'Chào Tuấn', 'en'), false);
  assert.equal(checkTranslateGuard('nhờ Tuấn gửi lại', 'Nhờ Tuấn gửi lại nhé', 'en'), false);
});

test('dấu câu tiếng Trung đổi sang toàn khổ, giữ nguyên lệnh, số và tên tệp', () => {
  assert.equal(chinesePunctuation('谢谢姐,我收到货了.'), '谢谢姐，我收到货了。');
  assert.equal(chinesePunctuation('你是谁?你用什么模型?'), '你是谁？你用什么模型？');
  assert.equal(chinesePunctuation('先跑 npm test, 然后改设置.json, 端口 3:30, 价格1,000'), '先跑 npm test，然后改设置.json， 端口 3:30， 价格1,000'.replaceAll('， ', '，'));
  assert.equal(chinesePunctuation('运行 a.js, b.js'), '运行 a.js, b.js');
  assert.equal(chinesePunctuation('能优惠5%?'), '能优惠5%？');
  assert.equal(chinesePunctuation('npm test?'), 'npm test?');
});
