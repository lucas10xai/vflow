import { test } from 'node:test';
import assert from 'node:assert/strict';
import { formatSegments, segmentRanges, transcribeSegments } from './segments.js';

const sampleRate = 16000;

test('cắt khoảng lặng và giữ offset thực; cả giây im lặng không gửi tới STT', async () => {
  const samples = new Float32Array(4 * sampleRate);
  samples.fill(0.15, sampleRate / 2, 3 * sampleRate / 2);
  samples.fill(0.20, 2 * sampleRate, 3 * sampleRate);
  const seen = [];
  const segments = await transcribeSegments({ samples, sampleRate }, async (chunk) => {
    assert.ok(chunk.every((s) => s >= 0.14));
    seen.push(chunk.length);
    return seen.length === 1 ? ' Câu một ' : 'Câu hai';
  }, 7500);
  assert.deepEqual(seen, [16000, 16000]);
  assert.deepEqual(segments, [
    { start_ms: 8000, end_ms: 9000, text: 'Câu một' },
    { start_ms: 9500, end_ms: 10500, text: 'Câu hai' },
  ]);
});

test('đoạn nói dài cắt không chồng và không vượt 12 giây, ưu tiên khoảng lặng ngắn', () => {
  const samples = new Float32Array(sampleRate * 26).fill(0.15);
  samples.fill(0, sampleRate * 11, sampleRate * 11.1);
  const chunks = [...segmentRanges(samples, sampleRate)];
  assert.deepEqual(chunks, [
    { start: 0, end: 11 * sampleRate },
    { start: 11.1 * sampleRate, end: 23.1 * sampleRate },
    { start: 23.1 * sampleRate, end: 26 * sampleRate },
  ]);
});

test('xuất phụ đề với giờ, mili giây và văn bản hiển thị đúng, kể cả khi không có cue', () => {
  const segments = [{ start_ms: 3661234, end_ms: 3662001, text: 'Một < Hai & Ba\n\nBốn' }];
  assert.equal(formatSegments(segments, 'srt'), '1\n01:01:01,234 --> 01:01:02,001\nMột < Hai & Ba\nBốn\n\n');
  assert.equal(formatSegments(segments, 'vtt'), 'WEBVTT\n\n01:01:01.234 --> 01:01:02.001\nMột &lt; Hai &amp; Ba\nBốn\n\n');
  assert.equal(formatSegments(segments, 'txt'), 'Một < Hai & Ba\n\nBốn\n');
  assert.equal(formatSegments([], 'vtt'), 'WEBVTT\n\n');
});
