import { parentPort, workerData } from 'node:worker_threads';
import { loadSherpa } from '../stt/local.js';

const [segmentation, embedding] = workerData;
const sherpa = loadSherpa();
const embedConfig = { model: embedding, numThreads: 1, provider: 'cpu' };
const model = new sherpa.OfflineSpeakerDiarization({
  segmentation: { pyannote: { model: segmentation }, numThreads: 1, provider: 'cpu' },
  embedding: embedConfig,
  clustering: { numClusters: -1, threshold: 0.65 },
  minDurationOn: 0.25,
  minDurationOff: 0.4,
});
const extractor = new sherpa.SpeakerEmbeddingExtractor(embedConfig);
const RATE = 16000;
if (model.sampleRate !== RATE) throw new Error('Tần số model diarization không hợp lệ.');

// Nhãn native chỉ có nghĩa trong mỗi cửa sổ. Đối chiếu vector giọng với các cửa sổ trước
// để không gán nhãn theo thứ tự xuất hiện, cũng không giữ lại audio từ cửa sổ cũ.
const profiles = [];
function embeddingFor(samples, { start, end }) {
  const first = Math.max(0, Math.round(start * RATE));
  const last = Math.min(samples.length, Math.round(end * RATE), first + 8 * RATE);
  if (last - first < RATE) return null;
  const stream = extractor.createStream();
  stream.acceptWaveform({ samples: samples.subarray(first, last), sampleRate: RATE });
  stream.inputFinished();
  if (!extractor.isReady(stream)) return null;
  const vector = extractor.compute(stream, false);
  let power = 0;
  for (const v of vector) power += v * v;
  if (!Number.isFinite(power) || power <= 0) return null;
  const norm = Math.sqrt(power);
  for (let i = 0; i < vector.length; i++) vector[i] /= norm;
  return vector;
}

parentPort.on('message', (samples) => {
  const turns = model.process(samples);
  const representative = new Map();
  for (const turn of turns) {
    const prev = representative.get(turn.speaker);
    if (!prev || turn.end - turn.start > prev.end - prev.start) representative.set(turn.speaker, turn);
  }
  const mapping = new Map();
  const used = new Set();
  for (const turn of [...representative.values()].sort((a, b) => (b.end - b.start) - (a.end - a.start))) {
    const vector = embeddingFor(samples, turn);
    let best = -1;
    let similarity = 0.62;
    if (vector) {
      for (let i = 0; i < profiles.length; i++) {
        const profile = profiles[i];
        if (!profile || used.has(i)) continue;
        let score = 0;
        for (let j = 0; j < vector.length; j++) score += vector[j] * profile[j];
        if (score > similarity) { best = i; similarity = score; }
      }
    }
    if (best < 0) best = profiles.push(vector) - 1;
    used.add(best);
    mapping.set(turn.speaker, best);
  }
  parentPort.postMessage(turns.map(({ start, end, speaker }) => ({ start, end, speaker: mapping.get(speaker) })));
});
