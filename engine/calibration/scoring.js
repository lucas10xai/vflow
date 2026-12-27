import { heardAt } from '../../eval/compare.js';
import { containsTerm, editDistance, normalizeText, percentile } from '../../eval/metrics.js';
import { applyNumberFormat } from '../post/itn.js';
import { soundOf } from '../post/phonetic.js';
import { fold } from '../post/text.js';

/** @typedef {{id:string, text:string, kind:'vi'|'mixed'|'number'|'personal', terms:string[]}} Sentence */
/** @typedef {{sentence:Sentence, text:string, raw:string, sttMs:number, rtf:number} | {sentence:Sentence}} Attempt */

const words = (text, tones = true) => {
  const normalized = normalizeText(text, { tones });
  return normalized ? normalized.split(' ') : [];
};
// Cùng một số có thể được nhận dạng bằng chữ, chữ số hoặc cách viết rút gọn.
const numberText = (text) => applyNumberFormat(text).text
  .replace(/\b\d{1,3}(?:\.\d{3})+(?![\d.,])/gu, (n) => n.replaceAll('.', ''))
  .replace(/\b([01]?\d|2[0-3])(?::|\s+giờ\s+)([0-5]\d)(?:\s+phút\b)?/giu,
    (_, hour, minute) => `${Number(hour)} giờ ${minute}`)
  .replace(/(?:ngày\s+)?\b(0?[1-9]|[12]\d|3[01])\/(0?[1-9]|1[0-2])\b(?!\/)/giu,
    (_, day, month) => `ngày ${Number(day)} tháng ${Number(month)}`);

/** @param {string} id @param {Attempt[]} attempts @param {string|null} loadError */
export function scoreModel(id, attempts, loadError) {
  let refWords = 0, errors = 0, noToneErrors = 0, termsExpected = 0, termsHit = 0;
  const times = [], rtfs = [];
  for (const item of attempts) {
    const { sentence } = item;
    termsExpected += sentence.terms.length;
    const number = sentence.kind === 'number';
    const ref = number ? numberText(sentence.text) : sentence.text;
    const expected = words(ref);
    refWords += expected.length;
    if (!('text' in item)) {
      // Tính lời chưa nhận được là bỏ sót, để model lỗi không được lợi vì bỏ qua câu khó.
      errors += expected.length;
      noToneErrors += expected.length;
      continue;
    }
    const hyp = number ? numberText(item.text) : item.text;
    errors += editDistance(expected, words(hyp));
    noToneErrors += editDistance(words(ref, false), words(hyp, false));
    for (const term of sentence.terms) if (containsTerm(item.text, term)) termsHit++;
    times.push(item.sttMs);
    rtfs.push(item.rtf);
  }
  const failed = attempts.length - times.length;
  return {
    id,
    wer: times.length ? errors / refWords : null,
    wer_no_tone: times.length ? noToneErrors / refWords : null,
    terms_hit: termsHit,
    terms_expected: termsExpected,
    stt_ms_median: percentile(times, 0.5),
    rtf: percentile(rtfs, 0.5),
    error: loadError ?? (failed ? `Không chấm được ${failed}/${attempts.length} đoạn ghi âm.` : null),
  };
}

/** @param {ReturnType<typeof scoreModel>[]} models */
export function recommend(models) {
  const eligible = models.filter((m) => m.wer !== null && m.rtf < 0.3 && m.stt_ms_median < 1500);
  if (!eligible.length) {
    const measured = models.some((m) => m.wer !== null);
    return { recommended: null, reason: measured
      ? 'Chưa có model nào nhận dạng trong dưới 1,5 giây và dùng dưới 30% thời lượng đoạn ghi âm.'
      : 'Không có model nào chấm được đoạn ghi âm để đưa ra đề xuất.' };
  }
  if (models.length === 1) {
    return { recommended: models[0].id, reason: 'Chỉ có một model tiếng Việt đã tải nên chưa có gì để so. Tải thêm model rồi chấm lại.' };
  }
  eligible.sort((a, b) => a.wer - b.wer);
  const best = eligible[0];
  let chosen = best;
  for (const m of eligible) {
    if (m.wer - best.wer + Number.EPSILON >= 0.02) break;
    if (m.stt_ms_median < chosen.stt_ms_median ||
        (m.stt_ms_median === chosen.stt_ms_median && m.rtf < chosen.rtf)) chosen = m;
  }
  const reason = chosen === best
    ? 'Model này mắc ít lỗi nhất trong số các model đủ nhanh.'
    : chosen.wer === best.wer
      ? 'Model này nhanh hơn các model có cùng tỉ lệ lỗi thấp nhất.'
      : 'Model này nhận dạng nhanh hơn, trong khi tỉ lệ lỗi chỉ chênh dưới 2 điểm phần trăm so với model ít lỗi nhất.';
  return { recommended: chosen.id, reason };
}

// Từ điển khớp không phân biệt dấu thanh và coi gạch nối như khoảng trắng.
export const spokenKey = (text) => fold(normalizeText(text));
export const termKey = (text) => text.normalize('NFC').trim().toLocaleLowerCase('vi');

// Gồm các âm tiết thường đứng riêng hoặc xuất hiện trong những cụm nói hàng ngày.
const COMMON = 'ai anh áo ăn bà bàn bạn bán bao bây bé bên bị biết bọn bố bộ bởi buổi cả cá cái cách các cần càng cao cậu cha cháu chào chắc chẳng chậm chân chật chị chiều chính chỉ cho chó chỗ chơi chờ chưa chú chuyện có con còn công cô cốc cơ cơm củ của cùng cũng cuốn cứ cứu dài dần dân dầu dâu dễ dịu do dù dùng dưới dư dừa đa đã đang đâu đầy đây đấy để đến đều đi đĩa điên điện điều định đó đồ đôi đồng đóng được đường em gà gạo gặp gần gì gia giá giả giờ giữ gió gọi gói gọn gửi giúp hai hay hả hẳn hết hiểu hôm hơn học họ hoa hoặc hỏi i ít kẹo kê kéo khác khách khéo khi khó khỏi không kia kì kỳ kĩ kỹ là lại làm lan làng lạnh lắm lặng lấy lần lâu lên lí lý liền lìa loại lo lô lò lôi lỗi lối lúc luôn lùi lụt mai may máy mà mang mau màu mắt mất mát mặt mã mãi mẹ mê mấy mét mía mình mỗi mồi mong món mới một mở mỏi mùa muộn muốn mưa ná nay này nằm năm nắm nắng nằm nặng nấu nè nên nếu ngang ngày ngay nghe nghỉ nghĩ nghĩa ngồi ngọt ngon ngoài ngoái ngõ người ngừa nha nhà nhá nhả nhạc nhanh nhắc nhận nháy nhé nhẹ nhiều nhìn nhóm nhờ nhớ như những nói nối nóng non nổi nợ nơi nữa nữ nước ô ở ơi ông qua quà quá quả quần quân quạt quay quanh quen quên quét rồi rõ ra răng rằng rảnh rau rẻ rẽ rỗng rộng ruột rượu rửa sữa sao sáng sau sắp sẵn sẽ sẻ sạch sớm sống sông số sợ sổ sợi sơn sửa sâu sang ta tài tay tại tan tán tàu tắt tặng tắm tâm tầm tập tên tệ thế thể thẻ thêm theo thèm thật tháng thấy thay thầy thăm thẳng thắng thông thôi thổi thời thợ thư thứ thừa thử thường thương thưa tiếng tiền tiến tiện tiệc tiếc tin tìm tính tím tĩnh tí tịt tít tôi tối tới tốt toàn toán trăm trắng trẻ trên trải trà trả trái tranh trai trang trách tránh tròn trong trông trưa trừ trước trời trở trọ truyện truyền tuần tuổi tuỳ tùy từng tưởng tư tại từ tự tươi túi u uống ủng ưa ừ và vài vải vai vào vang vàng vắng ván vây vậy vẫy về vẫn vẽ vé vì việc viên vui vừa vườn vội với xa xả xách xem xe xé xanh xay xin xinh xong xong xúc xưa xuống yêu'.split(' ');
const COMMON_WORDS = new Set(COMMON.map(fold));

const ONSETS = new Map(['ckq', 'bp', 'dđt', 'sx', 'vw', 'aeiouy'].flatMap((group) => [...group].map((c) => [c, group])));
const onsetOf = (key) => ONSETS.get(key[0]) ?? key[0];
const letters = (text) => text.replaceAll(' ', '').length;

/**
 * Cách nghe này có đủ giống thuật ngữ để đưa vào từ điển không. Từ điển sửa mọi câu về sau, nên
 * thà bỏ sót: một âm tiết tiếng Việt đứng riêng ("ngắn", "hay") luôn là lời nói thường.
 * @param {string} heard @param {string} key @param {string} term @param {string} target
 */
function plausible(heard, key, term, target) {
  if (letters(key) < letters(target) * 0.6 || letters(key) >= letters(target) * 3) return false;
  if (!key.includes(' ') && soundOf(heard.normalize('NFC').toLowerCase()).native) return false;
  // Chữ viết tắt được đánh vần ("ét kiu eo") nên âm đầu không theo mặt chữ.
  return /^\p{Lu}+$/u.test(term) || onsetOf(key) === onsetOf(target);
}

/** @param {Attempt[]} attempts @param {import('../post/dictionary.js').Entry[]} entries */
export function suggest(attempts, entries) {
  const used = new Set(entries.flatMap((entry) => entry.spoken.map(spokenKey)));
  /** @type {Map<string, {count: number, heard: Map<string, {text: string, risky: boolean}>}>} */
  const groups = new Map();
  for (const item of attempts) {
    if (!('text' in item)) continue;
    for (const term of item.sentence.terms) {
      if (containsTerm(item.text, term)) continue;
      const heard = heardAt(item.sentence.text, item.raw, term);
      if (!heard || heard.length > 100) continue;
      const key = spokenKey(heard);
      const target = spokenKey(term);
      if (!key || key === target || used.has(key) || !plausible(heard, key, term, target)) continue;
      let group = groups.get(term);
      if (!group) groups.set(term, group = { count: 0, heard: new Map() });
      group.count++;
      if (!group.heard.has(key)) group.heard.set(key, { text: heard, risky: key.split(' ').every((word) => COMMON_WORDS.has(word)) });
    }
  }
  return [...groups].map(([term, { count, heard }]) => {
    const all = [...heard.values()];
    const safe = all.filter((h) => !h.risky);
    return { term, spoken: (safe.length ? safe : all).map((h) => h.text), count, risky: !safe.length };
  }).sort((a, b) => b.count - a.count);
}
