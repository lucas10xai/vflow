// Cài đặt người dùng (GET/PUT /v1/settings, contract/engine-api.md mục Cài đặt người dùng).
// Lưu chung ~/.vflow/config.json (bảo toàn các khoá khác: rewrite.*, auto.apps, …).
import { readFileSync, statSync, writeFileSync, renameSync, mkdirSync, chmodSync, rmSync } from 'node:fs';
import { dirname, isAbsolute } from 'node:path';
import { randomBytes } from 'node:crypto';
import { isRuleMode } from './config.js';
import { validateCustomModes } from './custommodes.js';
import { validateSiteRules } from './siterules.js';
import { validateVoiceCommands } from './voicecommands.js';

// `llm_timeout_ms` mặc định 3500 (trước là 8000 — quá lâu để người dùng chờ, xem contract/engine-api.md
// mục "Thời hạn LLM"); người dùng đã tự đặt giá trị khác thì giữ nguyên (mặc định chỉ áp khi khoá
// vắng mặt trong tệp cấu hình, xem pickSettings()).
export const DEFAULT_SETTINGS = Object.freeze({
  cloud_llm: true,
  llm_model: null,
  llm_timeout_ms: 3500,
  actions_enabled: true,
  stats_enabled: true,
  app_rules: Object.freeze({}),
  voice_punctuation: true,
  // A4: ký hiệu theo ngữ cảnh (chỉ áp dụng trong danh sách app terminal/IDE/AI/chat nhóm mã hoá
  // cứng — xem engine/post/contextsymbols.js), mặc định bật (an toàn: ngoài danh sách app không
  // đổi gì).
  context_symbols: true,
  tone: 'neutral',
  whisper_mode: false,
  learn_from_edits: true,
  live_preview: true,
  silence_stop_seconds: 0,
  // A6: lịch sử âm thanh tuỳ chọn (xem contract/engine-api.md mục "Lịch sử âm thanh (audio_history)").
  // Mặc định TẮT — quyền riêng tư là điều kiện cứng.
  audio_history: false,
  audio_history_mb: 200,
  audio_history_days: 7,
  stt_language: 'vi',
  translate_target: 'en',
  translate_formality: 'neutral',
  number_format: true,
  llm_provider: 'remote',
  local_llm_model: null,
  custom_modes: Object.freeze([]),
  site_rules: Object.freeze({}),
  voice_commands: Object.freeze([]),
  file_tags: true,
  file_tag_roots: Object.freeze([]),
  hook_enabled: false,
  model_idle_minutes: 15,
  dictionary_fuzzy: false,
  voice_edit: true,
  cursor_context: false,
  agent_apps: Object.freeze([]),
  note_vault: null,
  note_folder: null,
  note_heading: 'Ghi nhanh',
});

const SETTINGS_KEYS = Object.keys(DEFAULT_SETTINGS);
const MAX_MODEL_LEN = 200;
const MAX_APP_RULES = 100;
const MAX_AGENT_APPS = 20;
/** Bundle id dạng reverse-DNS (ví dụ "com.apple.Terminal", "com.todesktop.230313mzl4w4u92"). */
export const BUNDLE_ID_RE = /^[A-Za-z][A-Za-z0-9]*(\.[A-Za-z0-9][A-Za-z0-9_-]*)+$/;
export const TONES = ['neutral', 'formal', 'casual'];
export const STT_LANGUAGES = ['vi', 'en', 'auto'];

export class SettingsError extends Error {
  /** @param {string} message */
  constructor(message) {
    super(message);
    this.code = 'bad_request';
  }
}

/** @param {unknown} v */
const isObj = (v) => v !== null && typeof v === 'object' && !Array.isArray(v);

/** @param {unknown} rules */
function validateAppRules(rules) {
  if (!isObj(rules)) throw new SettingsError('app_rules phải là object { bundleId: chế độ }');
  const entries = Object.entries(rules);
  if (entries.length > MAX_APP_RULES) throw new SettingsError(`app_rules tối đa ${MAX_APP_RULES} mục`);
  for (const [id, mode] of entries) {
    if (!BUNDLE_ID_RE.test(id)) throw new SettingsError(`app_rules: bundle id không hợp lệ "${id}"`);
    if (!isRuleMode(mode)) throw new SettingsError(`app_rules["${id}"]: chế độ không hợp lệ`);
  }
  return { ...rules };
}

/**
 * Kiểm kiểu/giá trị các trường cài đặt. Ném SettingsError nếu sai.
 * @param {Record<string, unknown>} v
 */
function validateValues(v) {
  if (typeof v.cloud_llm !== 'boolean') throw new SettingsError('cloud_llm phải là boolean');
  if (v.llm_model !== null && (typeof v.llm_model !== 'string' || v.llm_model.length > MAX_MODEL_LEN)) {
    throw new SettingsError(`llm_model phải là chuỗi tối đa ${MAX_MODEL_LEN} ký tự hoặc null`);
  }
  if (!Number.isInteger(v.llm_timeout_ms) || v.llm_timeout_ms < 1000 || v.llm_timeout_ms > 30000) {
    throw new SettingsError('llm_timeout_ms phải là số nguyên 1000–30000');
  }
  if (typeof v.actions_enabled !== 'boolean') throw new SettingsError('actions_enabled phải là boolean');
  if (typeof v.stats_enabled !== 'boolean') throw new SettingsError('stats_enabled phải là boolean');
  v.app_rules = validateAppRules(v.app_rules);
  if (typeof v.voice_punctuation !== 'boolean') throw new SettingsError('voice_punctuation phải là boolean');
  if (typeof v.context_symbols !== 'boolean') throw new SettingsError('context_symbols phải là boolean');
  if (!TONES.includes(v.tone)) throw new SettingsError(`tone phải là một trong: ${TONES.join(', ')}`);
  if (typeof v.whisper_mode !== 'boolean') throw new SettingsError('whisper_mode phải là boolean');
  if (typeof v.learn_from_edits !== 'boolean') throw new SettingsError('learn_from_edits phải là boolean');
  if (typeof v.live_preview !== 'boolean') throw new SettingsError('live_preview phải là boolean');
  if (!Number.isInteger(v.silence_stop_seconds) || v.silence_stop_seconds < 0 || v.silence_stop_seconds > 60) {
    throw new SettingsError('silence_stop_seconds phải là số nguyên 0–60');
  }
  if (typeof v.audio_history !== 'boolean') throw new SettingsError('audio_history phải là boolean');
  if (!Number.isInteger(v.audio_history_mb) || v.audio_history_mb < 50 || v.audio_history_mb > 2000) {
    throw new SettingsError('audio_history_mb phải là số nguyên 50–2000');
  }
  if (!Number.isInteger(v.audio_history_days) || v.audio_history_days < 1 || v.audio_history_days > 90) {
    throw new SettingsError('audio_history_days phải là số nguyên 1–90');
  }
  if (!STT_LANGUAGES.includes(v.stt_language)) throw new SettingsError(`stt_language phải là một trong: ${STT_LANGUAGES.join(', ')}`);
  if (typeof v.translate_target !== 'string' || !/^[a-z]{2,3}$/i.test(v.translate_target)) throw new SettingsError('translate_target phải là mã ISO 2–3 chữ cái');
  if (!TONES.includes(v.translate_formality)) throw new SettingsError(`translate_formality phải là một trong: ${TONES.join(', ')}`);

  if (!Array.isArray(v.agent_apps) || v.agent_apps.length > MAX_AGENT_APPS || v.agent_apps.some((id) => typeof id !== 'string' || !BUNDLE_ID_RE.test(id))) {
    throw new SettingsError(`agent_apps phải là mảng tối đa ${MAX_AGENT_APPS} bundle id`);
  }
  v.agent_apps = Object.freeze([...new Set(v.agent_apps)]);
  if (v.note_vault !== null && (typeof v.note_vault !== 'string' || v.note_vault.includes('\0') || !isAbsolute(v.note_vault))) {
    throw new SettingsError('note_vault phải là đường dẫn tuyệt đối hoặc null');
  }
  if (v.note_folder !== null && (typeof v.note_folder !== 'string' || v.note_folder.length > 500 || v.note_folder.includes('\0')
    || isAbsolute(v.note_folder) || v.note_folder.split('/').includes('..'))) {
    throw new SettingsError('note_folder phải là đường dẫn tương đối trong vault hoặc null');
  }
  if (typeof v.note_heading !== 'string' || !v.note_heading.trim() || v.note_heading.length > 80 || /\p{Cc}/u.test(v.note_heading)) {
    throw new SettingsError('note_heading phải là một dòng 1–80 ký tự');
  }

  for (const k of ['number_format', 'file_tags', 'hook_enabled', 'dictionary_fuzzy', 'voice_edit', 'cursor_context']) {
    if (typeof v[k] !== 'boolean') throw new SettingsError(`${k} phải là boolean`);
  }
  if (v.llm_provider !== 'remote' && v.llm_provider !== 'local') throw new SettingsError('llm_provider phải là remote hoặc local');
  if (v.local_llm_model !== null && (typeof v.local_llm_model !== 'string'
    || !v.local_llm_model.trim() || v.local_llm_model.length > MAX_MODEL_LEN || /\p{Cc}/u.test(v.local_llm_model))) {
    throw new SettingsError(`local_llm_model phải là chuỗi khác rỗng tối đa ${MAX_MODEL_LEN} ký tự hoặc null`);
  }
  if (!Number.isInteger(v.model_idle_minutes) || v.model_idle_minutes < 0 || v.model_idle_minutes > 240) {
    throw new SettingsError('model_idle_minutes phải là số nguyên 0–240');
  }
  if (!Array.isArray(v.file_tag_roots) || v.file_tag_roots.length > 10) {
    throw new SettingsError('file_tag_roots phải là mảng tối đa 10 đường dẫn tuyệt đối');
  }
  for (const path of v.file_tag_roots) {
    if (typeof path !== 'string' || path.includes('\0') || !isAbsolute(path)) throw new SettingsError('file_tag_roots phải chứa đường dẫn tuyệt đối');
  }
  v.file_tag_roots = Object.freeze([...v.file_tag_roots]);
  try {
    v.custom_modes = Object.freeze(validateCustomModes(v.custom_modes));
    v.site_rules = Object.freeze(validateSiteRules(v.site_rules, isRuleMode));
    v.voice_commands = Object.freeze(validateVoiceCommands(v.voice_commands));
  } catch (err) {
    if (!(err instanceof TypeError)) throw err;
    throw new SettingsError(err.message);
  }
  return v;
}

/** @param {unknown} patch */
function patchKeys(patch) {
  if (!isObj(patch)) throw new SettingsError('patch phải là object JSON');
  const keys = Object.keys(patch);
  for (const k of keys) if (!SETTINGS_KEYS.includes(k)) throw new SettingsError(`khoá lạ "${k}"`);
  return keys;
}

/** Kiểm phần cài đặt của gói nhập trước khi bất kỳ dữ liệu nào được áp dụng. @param {unknown} patch */
export function validateSettingsPatch(patch) {
  const keys = patchKeys(patch);
  const values = validateValues({ ...DEFAULT_SETTINGS, .../** @type {object} */ (patch) });
  return Object.fromEntries(keys.map((k) => [k, values[k]]));
}

/**
 * Ghi JSON nguyên tử (tệp tạm + rename), quyền 0600 (bỏ qua chmod trên Windows).
 * @param {string} path @param {unknown} data
 */
function writePrivateJson(path, data) {
  mkdirSync(dirname(path), { recursive: true, mode: 0o700 });
  const tmp = `${path}.tmp-${process.pid}-${randomBytes(4).toString('hex')}`;
  try {
    writeFileSync(tmp, JSON.stringify(data, null, 2) + '\n', { mode: 0o600 });
    renameSync(tmp, path);
  } catch (err) {
    rmSync(tmp, { force: true });
    throw err;
  }
  if (process.platform !== 'win32') chmodSync(path, 0o600);
}

/** @param {string} path @returns {number|null} mtimeMs, hoặc null nếu chưa có tệp */
function statMtime(path) {
  try {
    return statSync(path).mtimeMs;
  } catch (err) {
    if (/** @type {any} */ (err).code === 'ENOENT') return null;
    throw new SettingsError(`không đọc được tệp cấu hình (${/** @type {any} */ (err).code ?? 'lỗi'})`);
  }
}

/**
 * Đọc toàn bộ tệp cấu hình thô, giữ nguyên những khoá không thuộc cài đặt người dùng.
 * Không có tệp ⇒ object rỗng.
 * @param {string} path
 */
function readRaw(path) {
  let text;
  try {
    text = readFileSync(path, 'utf8');
  } catch (err) {
    if (/** @type {any} */ (err).code === 'ENOENT') return {};
    throw new SettingsError(`không đọc được tệp cấu hình (${/** @type {any} */ (err).code ?? 'lỗi'})`);
  }
  let json;
  try {
    json = JSON.parse(text);
  } catch {
    throw new SettingsError('tệp cấu hình không phải JSON hợp lệ');
  }
  if (!isObj(json)) throw new SettingsError('tệp cấu hình phải là object JSON');
  return json;
}

/** @param {Record<string, unknown>} raw */
function pickSettings(raw) {
  const out = { ...DEFAULT_SETTINGS };
  for (const k of SETTINGS_KEYS) if (Object.hasOwn(raw, k)) out[k] = raw[k];
  return validateValues(out);
}

/**
 * @param {{ configPath: string }} opts
 */
export function createSettingsStore({ configPath }) {
  if (typeof configPath !== 'string' || configPath === '') throw new TypeError('cần configPath');

  /** @type {{ mtimeMs: number|null, raw: Record<string, unknown>, settings: Record<string, unknown> } | null} */
  let cache = null;

  function load() {
    const raw = readRaw(configPath);
    const settings = pickSettings(raw);
    cache = { mtimeMs: statMtime(configPath), raw, settings };
    return cache;
  }

  /** Đọc lại từ tệp nếu mtime đổi (PUT của chính mình, hoặc tệp bị sửa tay). */
  function current() {
    const mtimeMs = statMtime(configPath);
    if (!cache || cache.mtimeMs !== mtimeMs) return load();
    return cache;
  }

  return {
    /** @returns {{ cloud_llm: boolean, llm_model: string|null, llm_timeout_ms: number, actions_enabled: boolean }} */
    get() {
      return { ...current().settings };
    },

    /**
     * Nhận tập con các trường, kiểm kiểu/giá trị, ghi đè vào tệp cấu hình (bảo toàn khoá khác).
     * @param {unknown} patch
     */
    update(patch) {
      patchKeys(patch);
      const { raw, settings } = current();
      const merged = validateValues({ ...settings, .../** @type {object} */ (patch) });
      const nextRaw = { ...raw, ...merged };
      writePrivateJson(configPath, nextRaw);
      cache = { mtimeMs: statMtime(configPath), raw: nextRaw, settings: merged };
      return { ...merged };
    },
  };
}
