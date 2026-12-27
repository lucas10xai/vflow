import { applyNumberFormat } from '../post/itn.js';
import { capitalize } from '../post/text.js';

const WORD = '[\\p{L}\\p{M}\\p{N}_]';
const whole = (pattern) => new RegExp(`(?<!${WORD})(?:${pattern})(?!${WORD})`, 'giu');
const DIGITS = 'không|một|hai|ba|bốn|tư|năm|sáu|bảy|bẩy|tám|chín';
const UNIT = `(?:${DIGITS}|mốt|lăm|nhăm)`;
const NUM = `(?:\\d+|(?:${DIGITS})\\s+(?:mươi|chục)(?:\\s+${UNIT})?|mười(?:\\s+${UNIT})?|${DIGITS})`;
const MINUTE = `(?:(?:không|lẻ|linh)\\s+(?:${DIGITS})|${NUM})`;
const PART = 'sáng|trưa|chiều|tối|đêm|khuya';
const DEFAULT_HOUR = { sáng: 8, trưa: 12, chiều: 14, tối: 20, đêm: 22, khuya: 23 };
const WEEKDAY = { hai: 1, ba: 2, tư: 3, bốn: 3, năm: 4, sáu: 5, bảy: 6, bẩy: 6 };
const INTENT = whole('nhắc\\s+(?:cho\\s+)?(?:tôi|anh|em|mình)|nhớ|đặt\\s+(?:lịch|lời\\s+nhắc)|hẹn(?:\\s+giờ)?');
const LEAD = /^(?:(?:vui lòng|làm ơn|lúc|vào|đúng|tới|đến)\s*)*$/iu;
const TIME_LEAD = /(?<![\p{L}\p{M}])(?:vào\s+lúc|lúc|vào|đúng|tới|đến)\s+$/iu;
const UNCLEAR = whole('hôm\\s+qua|hôm\\s+kia|tuần\\s+trước|tháng\\s+trước|năm\\s+ngoái|ngày\\s+nọ|buổi\\s+nào|lúc\\s+nào|khi\\s+nào');
const APPROXIMATE = /(?<![\p{L}\p{M}])(?:khoảng|tầm|trước|sau)\s+$/iu;
const DURATION = `(${NUM}|nửa)\\s+(phút|giờ|tiếng|ngày|tuần)`;
const RELATIVE = whole(`(?:sau\\s+${DURATION}(?:\\s+nữa)?|${DURATION}\\s+nữa)`);
const WEEK = whole(`(?:(?:thứ\\s+(${DIGITS}|[2-7]))|chủ\\s+nhật)(?:\\s+tuần\\s+(sau|tới|này))?`);
const MONTH_DATE = whole(`(?:(?:ngày\\s+)?(?:mùng\\s+|mồng\\s+)?(${NUM})\\s+tháng\\s+(${NUM})(?:\\s+năm\\s+(\\d{4}))?|(?:ngày\\s+)?(\\d{1,2})/(\\d{1,2})(?:/(\\d{4}))?)(?!/)`);
const MONTH_DAY = whole(`(?:ngày|mùng|mồng)\\s+(${NUM})`);
const CLOCK = whole(`(?:(\\d{1,2})(?:\\s*h\\s*(\\d{1,2})?|:(\\d{2}))|(${NUM})\\s+giờ(?:\\s+(rưỡi)|\\s+kém\\s+(${MINUTE})(?:\\s+phút)?|\\s+(${MINUTE})(?:\\s+phút)?)?)(?:\\s+(${PART}))?|(${NUM})\\s+rưỡi\\s+(${PART})`);
const DAY = whole(`(?:(${PART})\\s+)?(ngày\\s+kia|ngày\\s+mốt|ngày\\s+mai|hôm\\s+nay|mai|nay|mốt|tuần\\s+sau)(?:\\s+(${PART}))?`);
const ACTIVITY_PART = /(?<![\p{L}\p{M}])(?:ăn|nghỉ)\s+$/iu;
const DAYPART = whole(`(?:buổi\\s+)?(${PART})`);
const UNPARSED = whole(`tuần\\s+(?:này|tới|sau)|tháng\\s+(?:này|tới|sau)|cuối\\s+(?:tuần|tháng|năm)|${NUM}\\s+(?:giờ|phút)|(?:thứ|kém)\\s+${NUM}`);

/** @param {string} value */
function number(value) {
  if (/^\d+$/.test(value)) return Number(value);
  const normalized = value.toLowerCase().replace(/\s+/g, ' ').replace(/^(?:không|lẻ|linh) /u, '');
  if (normalized === 'tư') return 4;
  return Number(applyNumberFormat(`lúc ${normalized} giờ chiều`).text.split(' ')[1]);
}

/** @param {number} n */
export const pad = (n) => String(n).padStart(2, '0');

/** @param {Date} now @param {number} offset @param {number} hour @param {number} minute */
function dayAt(now, offset, hour, minute) {
  return new Date(now.getFullYear(), now.getMonth(), now.getDate() + offset, hour, minute);
}

/** @param {number} hour @param {string} [part] */
function partHour(hour, part) {
  if (hour > 23) return NaN;
  if (!part) return hour;
  if (part === 'sáng') return hour < 12 ? hour : NaN;
  if (part === 'đêm' || part === 'khuya') return hour === 12 ? 0 : hour < 6 || hour >= 18 ? hour : hour + 12;
  if (hour === 0) return NaN;
  return hour < 12 ? hour + 12 : hour;
}

/**
 * Tìm hạn rõ ràng trong một lời nhắc, không thay đổi nội dung ghi vào nhật ký.
 * @param {string} text @param {Date} now
 * @returns {{title:string, due:string}|null}
 */
export function parseReminder(text, now) {
  const source = text.normalize('NFC');
  if (!Number.isFinite(+now) || !source.matchAll(UNCLEAR).next().done) return null;
  let rest = source;
  let unclear = false;
  const take = (pattern, accept = () => true, keepPrefix = () => 0) => {
    const matches = [...rest.matchAll(pattern)].filter(accept);
    if (matches.length > 1) unclear = true;
    const m = matches[0];
    if (m) {
      const index = m.index + keepPrefix(m);
      const before = rest.slice(0, index);
      if (APPROXIMATE.test(before)) unclear = true;
      const start = before.search(TIME_LEAD);
      const at = start < 0 ? index : start;
      const end = m.index + m[0].length;
      rest = rest.slice(0, at) + '\u0001'.repeat(end - at) + rest.slice(end);
    }
    return m;
  };

  const relative = take(RELATIVE);
  const week = take(WEEK);
  const month = take(MONTH_DATE);
  const monthDay = take(MONTH_DAY);
  const clock = take(CLOCK);
  const day = take(DAY, undefined, (m) => {
    // Trong «ăn tối mai» hoặc «nghỉ trưa mai», giữ nguyên tên hoạt động.
    return m[1] && ACTIVITY_PART.test(rest.slice(0, m.index)) ? m[1].length : 0;
  });
  const intent = [...rest.matchAll(INTENT)].find((m) => LEAD.test(rest.slice(0, m.index).replace(/[\u0001\p{P}\s]+/gu, ' ').trim()));
  if (!intent || unclear) return null;

  // «Ăn tối»/«nghỉ trưa» là nội dung, không phải buổi hẹn. Buổi đứng
  // riêng phải đứng sát lệnh, có «buổi», hoặc có giới từ chỉ thời gian.
  const endIntent = intent.index + intent[0].length;
  const separatePart = take(DAYPART, (m) => {
    if (/^buổi\s/iu.test(m[0]) || TIME_LEAD.test(rest.slice(0, m.index))) return true;
    return m.index >= endIntent && /^[\s\u0001,:]*$/.test(rest.slice(endIntent, m.index));
  });
  if (unclear || !rest.matchAll(UNPARSED).next().done) return null;
  const parts = new Set([clock?.[8], clock?.[10], day?.[1], day?.[3], separatePart?.[1]].filter(Boolean).map((s) => s.toLowerCase()));
  if (parts.size > 1 || [relative, week, month, monthDay, day].filter(Boolean).length > 1) return null;
  const part = parts.values().next().value;
  if (!relative && !week && !month && !monthDay && !clock && !day && !part) return null;

  let hour = part ? DEFAULT_HOUR[part] : 9;
  let minute = 0;
  if (clock) {
    hour = partHour(number(clock[1] ?? clock[4] ?? clock[9]), part);
    minute = clock[5] || clock[9] ? 30 : number(clock[2] ?? clock[3] ?? clock[6] ?? clock[7] ?? '0');
    if (!Number.isFinite(hour) || !Number.isFinite(minute) || minute > 59 || (clock[6] && minute === 0)) return null;
    if (clock[6]) {
      hour -= 1;
      minute = 60 - minute;
    }
  }

  let due;
  if (relative) {
    const quantity = (relative[1] ?? relative[3]).toLowerCase();
    const unit = (relative[2] ?? relative[4]).toLowerCase();
    const amount = quantity === 'nửa' ? 0.5 : number(quantity);
    if (!Number.isFinite(amount) || amount <= 0) return null;
    if (unit === 'ngày' || unit === 'tuần') {
      const days = amount * (unit === 'tuần' ? 7 : 1);
      if (!Number.isInteger(days)) return null;
      due = dayAt(now, days, hour, minute);
    } else {
      if (clock || part) return null;
      due = new Date(+now + amount * (unit === 'phút' ? 60_000 : 3_600_000));
    }
  } else if (week) {
    const name = week[1]?.toLowerCase();
    const weekday = name ? WEEKDAY[name] ?? Number(name) - 1 : 0;
    const qualifier = week[2]?.toLowerCase();
    if (!Number.isFinite(weekday)) return null;
    if (!qualifier) {
      const offset = (weekday - now.getDay() + 7) % 7;
      due = dayAt(now, offset, hour, minute);
      if (due <= now) due = dayAt(now, offset + 7, hour, minute);
    } else {
      const monday = -((now.getDay() + 6) % 7);
      due = dayAt(now, monday + ((weekday + 6) % 7) + (qualifier === 'này' ? 0 : 7), hour, minute);
    }
  } else if (month || monthDay) {
    const date = number(month?.[1] ?? month?.[4] ?? monthDay[1]);
    const mon = month ? number(month[2] ?? month[5]) - 1 : now.getMonth();
    const year = month?.[3] ?? month?.[6];
    if (!(date >= 1 && date <= 31 && mon >= 0 && mon <= 11) || (year && Number(year) < 100)) return null;
    // Ngày/tháng không nêu năm lặp theo năm (kể cả 29/2); ngày lẻ lặp theo tháng.
    const base = new Date(year ? Number(year) : now.getFullYear(), mon, 1);
    for (let i = 0; i <= (year ? 0 : month ? 8 : 2); i++) {
      const anchor = new Date(base.getFullYear() + (month ? i : 0), base.getMonth() + (month ? 0 : i), 1);
      const candidate = dayAt(anchor, date - 1, hour, minute);
      if (dayAt(anchor, date - 1, 12, 0).getMonth() === anchor.getMonth() && candidate > now) {
        due = candidate;
        break;
      }
    }
  } else {
    const phrase = day?.[2].toLowerCase().replace(/\s+/g, ' ');
    let offset = phrase === 'tuần sau' ? 7 : phrase?.endsWith('mai') ? 1 : /kia|mốt/.test(phrase ?? '') ? 2 : 0;
    if (day && (part === 'đêm' || part === 'khuya') && hour < 6) offset++;
    due = dayAt(now, offset, hour, minute);
    if (!day && due <= now) due = dayAt(now, offset + 1, hour, minute);
  }
  if (!due || !Number.isFinite(+due) || due <= now || due.getFullYear() > 9999) return null;

  const title = rest.slice(endIntent).replace(/\u0001+/g, ' ')
    .replace(/^[\s,;:–—-]*(?:(?:là|rằng|phải)\s+)?/iu, '')
    .replace(/(?:\s+(?:nhé|nha|nhá|với|giúp mình))?[\s,;:.!?–—-]*$/iu, '')
    .replace(/\s+([,;:!?])/g, '$1').replace(/\s+/g, ' ').trim();
  if (!title) return null;
  return {
    title: capitalize(title),
    due: `${due.getFullYear()}-${pad(due.getMonth() + 1)}-${pad(due.getDate())}T${pad(due.getHours())}:${pad(due.getMinutes())}`,
  };
}
