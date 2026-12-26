// Lệnh thoại do người dùng đặt chỉ khớp cụm từ nguyên vẹn ở cuối câu.
const MODIFIERS = new Set(['cmd', 'ctrl', 'alt', 'shift']);
const CONTROL_KEYS = new Set(['enter', 'tab', 'space', 'escape', 'backspace', 'delete', 'home', 'end', 'pageup', 'pagedown', 'left', 'right', 'up', 'down']);
const TYPING_KEY_RE = /^(?:[a-z0-9]|f(?:[1-9]|1[0-9]|20))$/;

/** @param {unknown} combo */
function validCombo(combo) {
  if (typeof combo !== 'string' || combo.length > 30) return false;
  const parts = combo.split('+');
  const key = parts.pop();
  return (CONTROL_KEYS.has(key) || (parts.length > 0 && TYPING_KEY_RE.test(key)))
    && new Set(parts).size === parts.length && parts.every((part) => MODIFIERS.has(part));
}

/** @param {string} phrase */
const normalizePhrase = (phrase) => phrase.normalize('NFC').trim().replace(/\s+/gu, ' ').toLowerCase();

/** @param {unknown} commands */
export function validateVoiceCommands(commands) {
  if (!Array.isArray(commands) || commands.length > 50) throw new TypeError('voice_commands phải là mảng tối đa 50 mục');
  const phrases = new Set();
  return Array.from(commands, (command, i) => {
    const field = `voice_commands[${i}]`;
    if (!command || typeof command !== 'object' || Array.isArray(command) || Object.keys(command).length !== 2) {
      throw new TypeError(`${field} phải có đúng phrase và action`);
    }
    const { phrase, action } = command;
    if (typeof phrase !== 'string' || phrase.length < 2 || phrase.length > 60 || (phrase.match(/[\p{L}\p{M}\p{N}]+/gu)?.length ?? 0) < 2) {
      throw new TypeError(`${field}.phrase phải có 2–60 ký tự và ít nhất hai từ`);
    }
    const match = normalizePhrase(phrase);
    if (phrases.has(match)) throw new TypeError(`${field}.phrase đã trùng`);
    phrases.add(match);
    if (!action || typeof action !== 'object' || Array.isArray(action) || Object.keys(action).length !== 2) {
      throw new TypeError(`${field}.action không hợp lệ`);
    }
    if (action.type === 'key' && validCombo(action.combo)) {
      return Object.freeze({ phrase, action: Object.freeze({ type: action.type, combo: action.combo }) });
    }
    if (action.type === 'text' && typeof action.text === 'string' && action.text.length > 0 && action.text.length <= 5000) {
      return Object.freeze({ phrase, action: Object.freeze({ type: action.type, text: action.text }) });
    }
    throw new TypeError(`${field}.action phải là phím hợp lệ hoặc văn bản 1–5000 ký tự`);
  });
}

/**
 * Giữ dấu tiếng Việt để không nhận nhầm từ khác nghĩa. Cụm dài nhất thắng nếu nhiều lệnh khớp.
 * @param {string} text NFC
 * @param {ReturnType<typeof validateVoiceCommands>} commands
 */
export function matchVoiceCommand(text, commands) {
  let best = null;
  for (const { phrase, action } of commands) {
    const pattern = normalizePhrase(phrase).replace(/[.*+?^${}()|[\]\\]/g, '\\$&').replace(/ /g, '\\s+');
    const match = new RegExp(`(^|[\\s,;:])(${pattern})[\\s.,!?;:…]*$`, 'iu').exec(text);
    if (!match) continue;
    const at = match.index + match[1].length;
    if (!best || at < best.at) best = { at, action };
  }
  if (!best) return null;
  return { text: text.slice(0, best.at).replace(/[\s,]+$/u, ''), action: best.action };
}
