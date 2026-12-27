import test from 'node:test';
import assert from 'node:assert/strict';
import { syllableDistance, phraseDistance } from './phonetic.js';

test('cặp phụ âm, vần và âm cuối dễ lẫn gần nhau hơn âm khác hẳn', () => {
  for (const [a, b, distant] of [
    ['sáng', 'xáng', 'máng'], ['trên', 'chên', 'bên'], ['da', 'gia', 'pha'], ['ra', 'da', 'tha'],
    ['lan', 'nan', 'gan'], ['bát', 'pát', 'gát'], ['đan', 'tan', 'ban'], ['ca', 'kha', 'ma'],
    ['can', 'cang', 'cam'], ['can', 'canh', 'cam'], ['mát', 'mách', 'máp'], ['mác', 'mách', 'mám'],
    ['kỉ', 'kỷ', 'kẻ'], ['tô', 'tơ', 'tê'], ['mê', 'me', 'mi'], ['căn', 'cân', 'côn'],
  ]) {
    const near = syllableDistance(a, b);
    assert.ok(near > 0 && near < syllableDistance(a, distant), `${a} gần ${b} hơn ${distant}`);
    assert.equal(near, syllableDistance(b, a));
  }
  assert.ok(syllableDistance('má', 'mà') < syllableDistance('má', 'mắ'));
  assert.ok(syllableDistance('loan', 'lan') < syllableDistance('loan', 'luôn'));
});

test('chữ Latin không có cấu trúc âm tiết vẫn so theo ký tự', () => {
  assert.equal(syllableDistance('stt', 'stt'), 0);
  assert.ok(syllableDistance('stt', 'stts') < syllableDistance('stt', 'xml'));
  assert.equal(syllableDistance('stt', 'xml'), 1);
});

test('căn cụm lệch một âm tiết, ưu tiên âm đệm và không coi đảo thứ tự là giống nhau', () => {
  const original = ['đi', 'plôi'];
  const epenthesis = phraseDistance(original, ['đi', 'bờ', 'plôi']);
  assert.ok(epenthesis > 0 && epenthesis < phraseDistance(original, ['đi', 'nhanh', 'plôi']));
  assert.equal(epenthesis, phraseDistance(['đi', 'bờ', 'plôi'], original));
  assert.ok(phraseDistance(original, ['plôi', 'đi']) > epenthesis);
  assert.equal(phraseDistance([], []), 0);
  assert.ok(phraseDistance([], original) > 0);
});
