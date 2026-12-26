import assert from 'node:assert/strict';
import { test } from 'node:test';
import { applyNumberFormat } from './itn.js';

const positives = [
  ['hai trăm năm mươi nghìn', '250.000'],
  ['Một phẩy năm tỷ', '1,5 tỷ'],
  ['bốn triệu rưỡi', '4,5 triệu'],
  ['Còn BỐN\tTRIỆU rưỡi!', 'Còn 4,5\tTRIỆU!'],
  ['hai triệu năm trăm ngàn', '2.500.000'],
  ['ba tỷ hai triệu năm nghìn đồng', '3.002.005.000 đồng'],
  ['một nghìn tỷ', '1.000.000.000.000'],
  ['chín trăm chín mươi chín triệu tỷ', '999.000.000.000.000.000'],
  ['một trăm linh một', '101'],
  ['bốn trăm lẻ tư', '404'],
  ['mười một, mười nhăm, hai mươi mốt', '11, 15, 21'],
  ['hăm tư và hăm nhăm', '24 và 25'],
  ['bảy mươi lăm bản, bẩy mươi tư con', '75 bản, 74 con'],
  ['em làm việc hai mươi năm rồi', 'em làm việc 20 năm rồi'],
  ['giảm hai mươi phần trăm', 'giảm 20%'],
  ['một trăm phần trăm', '100%'],
  ['tăng năm phần trăm', 'tăng 5%'],
  ['tăng ba phần trăm rưỡi', 'tăng 3,5%'],
  ['giảm bốn rưỡi phần trăm', 'giảm 4,5%'],
  ['không phẩy không năm phần trăm', '0,05%'],
  ['ba phẩy hai mươi lăm', '3,25'],
  ['một phẩy hai ba', '1,23'],
  ['Ngày mùng năm THÁNG tư năm hai nghìn không trăm hai mươi tư.', 'Ngày mùng 5 THÁNG 4 năm 2024.'],
  ['ngày mồng một đi trực', 'ngày mồng 1 đi trực'],
  ['ngày hai tháng ba', 'ngày 2 tháng 3'],
  ['vào tháng năm', 'vào tháng 5'],
  ['tháng mười hai năm hai ngàn mười lăm', 'tháng 12 năm 2015'],
  ['năm hai không hai bốn', 'năm 2024'],
  ['Năm hai nghìn hai mươi sáu, tôi đi học.', 'Năm 2026, tôi đi học.'],
  ['Lúc bảy giờ ba mươi nhé', 'Lúc 7 giờ 30 nhé'],
  ['bảy giờ rưỡi', '7 giờ 30'],
  ['bảy giờ lẻ năm', '7 giờ 05'],
  ['Bảy Giờ\tKhông Năm Phút.', '7 Giờ\t05 Phút.'],
  ['Chín giờ tối', '9 giờ tối'],
  ['hai mươi ba giờ năm phút', '23 giờ 05 phút'],
  ['lúc không giờ', 'lúc 0 giờ'],
  ['Không chín một hai ba bốn năm sáu bảy tám.', '0912345678.'],
  ['gọi một hai ba tư năm sáu bảy tám!', 'gọi 12345678!'],
  ['mở cổng ba nghìn không trăm', 'mở cổng 3000'],
  ['hai mươi!\r\n  BA MƯƠI?\nĐã có 25.000, thêm hai nghìn.', '20!\r\n  30?\nĐã có 25.000, thêm 2.000.'],
];

const unchanged = [
  'một người, hai đứa, ba tôi và năm nay',
  'Đừng! Không ai muốn quả chín.',
  'Không phải tôi. Ba tôi đi rồi.',
  'tư vấn, tư duy, thứ tư',
  'năm mười và một chín một mười',
  'trăm phần trăm; trăm năm hạnh phúc',
  'bây giờ không giờ nào rảnh',
  'cô ấy không ăn; chín cây ngoài vườn',
  'ngày hai đứa mình gặp nhau',
  'mỗi ngày một lần, mỗi tháng hai lần',
  'đi qua những tháng năm',
  'hai tháng hai tuần',
  'Đó là tháng năm.',
  'ba à không bốn',
  'ba à không chín một hai ba bốn năm sáu bảy tám',
  'không chín một hai ba bốn năm',
  'không chín một hai\nba bốn năm sáu',
  'hai nghìn ba',
  'hai triệu năm trăm',
  'một trăm hai',
  'một tỷ hai tỷ',
  'một phẩy',
  'hai mươi năm phần trăm',
  'bẩy mươi tư bản in',
  'hai\ntrăm; năm, mươi',
  'Thuật ngữ `foo.hai mươi` và @hai mươi.js',
  'số 12 hai mươi',
  'Phiên bản v2.14.0 và ngày 01/02/2024 lúc 7 giờ 30.',
  'Giá 250.000, còn 1,5 tỷ, giảm 15%, gọi 0912345678.',
  'chín, một, hai, tư, mốt, nhăm, hăm',
];

for (const [input, expected] of positives) {
  test(`đổi số: ${JSON.stringify(input)}`, () => {
    const result = applyNumberFormat(input);
    assert.equal(result.text, expected);
    const replay = result.applied.reduce((text, change) => text.replace(change.from, () => change.to), input);
    assert.equal(replay, expected);
    assert.deepEqual(applyNumberFormat(expected), { text: expected, applied: [] });
  });
}

for (const text of unchanged) {
  test(`giữ nguyên: ${JSON.stringify(text)}`, () => assert.deepEqual(applyNumberFormat(text), { text, applied: [] }));
}

test('chuẩn NFC và đo đúng phần gốc cần thay, không nuốt dấu câu hay sửa hoa/thường xung quanh', () => {
  assert.deepEqual(applyNumberFormat('Số: HAI trăm LẺ TƯ, rồi Hăm Lăm!'.normalize('NFD')), {
    text: 'Số: 204, rồi 25!',
    applied: [
      { type: 'number', from: 'HAI trăm LẺ TƯ', to: '204' },
      { type: 'number', from: 'Hăm Lăm', to: '25' },
    ],
  });
});
