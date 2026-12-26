import { constants } from 'node:fs';
import { open } from 'node:fs/promises';
import { badAudio } from '../stt/errors.js';

const RATE = 16000;
const PCM_GUID = Buffer.from('0100000000001000800000aa00389b71', 'hex');

async function readExactly(fd, buffer, position) {
  for (let done = 0; done < buffer.length;) {
    const { bytesRead } = await fd.read(buffer, done, buffer.length - done, position + done);
    if (!bytesRead) throw badAudio('Tệp WAV bị cắt giữa chừng.');
    done += bytesRead;
  }
}

/** Mở WAV cuộc họp PCM16 mono 16 kHz; chỉ đọc header + khoảng mẫu được yêu cầu. */
export async function openMeetingWave(path) {
  const fd = await open(path, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK);
  try {
    const stat = await fd.stat();
    const invalid = () => badAudio('Tệp cuộc họp phải là WAV PCM 16-bit, mono, 16 kHz hợp lệ.');
    if (!stat.isFile() || stat.size < 12) throw invalid();
    const header = Buffer.alloc(12);
    await readExactly(fd, header, 0);
    if (header.toString('ascii', 0, 4) !== 'RIFF' || header.toString('ascii', 8) !== 'WAVE') throw invalid();
    const end = header.readUInt32LE(4) + 8;
    if (end > stat.size) throw invalid();
    const chunk = Buffer.alloc(8);
    let validFormat = false;
    for (let pos = 12; pos + 8 <= end;) {
      await readExactly(fd, chunk, pos);
      const name = chunk.toString('ascii', 0, 4);
      const size = chunk.readUInt32LE(4);
      const data = pos + 8;
      if (data + size > end) throw invalid();
      if (name === 'fmt ' && size >= 16) {
        const f = Buffer.alloc(Math.min(size, 40));
        await readExactly(fd, f, data);
        const code = f.readUInt16LE(0);
        const pcm = code === 1 || (code === 0xfffe && f.length === 40 && f.subarray(24).equals(PCM_GUID));
        validFormat = pcm && f.readUInt16LE(2) === 1 && f.readUInt32LE(4) === RATE && f.readUInt16LE(12) === 2 && f.readUInt16LE(14) === 16;
      } else if (name === 'data') {
        if (!validFormat || size % 2) throw invalid();
        return {
          sampleRate: RATE,
          length: size / 2,
          read: async (start, count) => {
            if (start < 0 || count < 0 || start + count > size / 2) throw new RangeError('Khoảng mẫu nằm ngoài WAV.');
            const raw = Buffer.allocUnsafe(count * 2);
            await readExactly(fd, raw, data + start * 2);
            const samples = new Float32Array(count);
            for (let i = 0; i < count; i++) samples[i] = raw.readInt16LE(i * 2) / 32768;
            return samples;
          },
          close: () => fd.close(),
        };
      }
      pos = data + size + (size & 1);
    }
    throw invalid();
  } catch (error) {
    await fd.close();
    throw error;
  }
}
