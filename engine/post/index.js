// Hậu xử lý văn bản STT: luật ngữ cảnh, định dạng, LLM và hook cục bộ.
import { fileURLToPath } from 'node:url';
import { createDictionary } from './dictionary.js';
import { loadFillerRules, removeFillers, normalizeText } from './clean.js';
import { applyDevspeech } from './devspeech.js';
import { extractEnterAction } from './actions.js';
import { applyVoicePunctuation } from './punctuation.js';
import { applyContextSymbols } from './contextsymbols.js';
import { rewriteEmail } from './rewrite.js';
import { tidyText } from './tidy.js';
import { translateText } from './translate.js';
import { runCommand } from './command.js';
import { suggestCorrections } from './learn.js';
import { customModeId, isPostMode, translateModeTarget, validateConfig, expandHome } from './config.js';
import { DEFAULT_SETTINGS } from './settings.js';
import { applyCustomMode, validateCustomModes } from './custommodes.js';
import { matchSiteRule } from './siterules.js';
import { matchVoiceCommand, validateVoiceCommands } from './voicecommands.js';
import { applyNumberFormat } from './itn.js';
import { createFileTagger } from './filetags.js';
import { runHook } from './hook.js';
import { AGENT_MIN_WORDS, agentText } from './agentmode.js';
import { voiceEdit } from './voiceedit.js';
import { applyCursorContext } from './cursorcontext.js';
import { tokenize } from './text.js';

export { loadConfig, DEFAULT_CONFIG } from './config.js';
export { CommandError } from './command.js';

export const DEFAULT_SEED_PATH = fileURLToPath(new URL('../../config/dictionary.seed.json', import.meta.url));

/** Viết lại lời giao việc dài hơn làm gọn một câu, nên thời gian chờ tối thiểu cao hơn `llm_timeout_ms` mặc định. */
const AGENT_TIMEOUT_MS = 15_000;

export class PostError extends Error {
  /** @param {string} message */
  constructor(message) {
    super(message);
    this.code = 'bad_request';
  }
}

/** Log mặc định: một dòng JSON lên stderr, chỉ chứa sự kiện và mã lỗi (không văn bản, không khoá). */
function defaultLog(/** @type {object} */ event) {
  process.stderr.write(`${JSON.stringify({ src: 'vflow.post', ...event })}\n`);
}

/**
 * @typedef {{ expand: (text: string) => { text: string, applied: {type:string,from:string,to:string}[], matched: boolean } }} SnippetsPort
 * @typedef {{ get: () => Partial<import('./llm.js').LlmSettings & {
 *   actions_enabled: boolean, app_rules: Record<string,string>, site_rules: Record<string,string>,
 *   voice_punctuation: boolean, context_symbols: boolean, tone: string, learn_from_edits: boolean,
 *   translate_target: string, translate_formality: string, number_format: boolean, file_tags: boolean,
 *   file_tag_roots: readonly string[], hook_enabled: boolean, custom_modes: ReturnType<typeof validateCustomModes>,
 *   voice_commands: ReturnType<typeof validateVoiceCommands>
 * }> }} SettingsPort
 */

/**
 * @param {{ dictionaryPath: string, config?: object, fetchImpl?: typeof fetch, now?: () => Date,
 *           seedPath?: string, log?: (event: object) => void,
 *           snippets?: SnippetsPort, settings?: SettingsPort, home?: string,
 *           corrections?: ReturnType<typeof import('./learn.js').createCorrectionsStore>,
 *           localLlm?: ReturnType<typeof import('../llm/index.js').createLocalLlm>,
 *           numberFormatter?: typeof applyNumberFormat, makeFileTagger?: typeof createFileTagger,
 *           hook?: typeof runHook }} opts
 *   config: kết quả loadConfig() (hoặc object thô, sẽ được kiểm lại). seedPath/log là tuỳ chọn mở rộng.
 *   snippets/settings: tuỳ chọn, cung cấp bởi phần snippets/settings (E1b); vắng mặt ⇒ dùng mặc định
 *   (cloud_llm:true, llm_model từ config.rewrite.model, actions_enabled:true, không snippet).
 *   settings.get() được gọi lại ở MỖI yêu cầu (có hiệu lực ngay, không cache).
 *   corrections: tuỳ chọn (item 8); vắng mặt ⇒ dictionary.suggestions() luôn rỗng, learnCorrection
 *   không lưu gì (chỉ gợi ý ngay như trước).
 */
export function createPostProcessor({
  dictionaryPath,
  config = {},
  fetchImpl = fetch,
  now = () => new Date(),
  seedPath = DEFAULT_SEED_PATH,
  log = defaultLog,
  snippets,
  settings,
  corrections,
  localLlm,
  home,
  numberFormatter = applyNumberFormat,
  makeFileTagger = createFileTagger,
  hook = runHook,
}) {
  const cfg = validateConfig(config);
  const readSettings = () => settings?.get() ?? {};
  const dict = createDictionary({
    path: typeof dictionaryPath === 'string' ? expandHome(dictionaryPath) : dictionaryPath, seedPath, now, log,
    fuzzy: () => readSettings().dictionary_fuzzy ?? DEFAULT_SETTINGS.dictionary_fuzzy,
  });
  const fillerRules = loadFillerRules();
  /** @type {readonly string[]} */
  let fileTagRoots = DEFAULT_SETTINGS.file_tag_roots;
  /** @type {boolean} */
  let fileTagsEnabled = DEFAULT_SETTINGS.file_tags;
  const tagger = makeFileTagger({ roots: () => fileTagRoots, enabled: () => fileTagsEnabled });

  /**
   * App trong `agent_apps` dùng `agent` cho câu đủ dài, trừ khi đang chọn Thư, chế độ tự tạo, hoặc Dịch (kể cả do luật).
   * @param {string} mode @param {unknown} app @param {unknown} site @param {ReturnType<typeof currentSettings>} s @param {string} text
   */
  function resolveMode(mode, app, site, s, text) {
    const found = lookupMode(mode, app, site, s);
    const target = found.mode === 'translate' ? s.translate_target : translateModeTarget(found.mode);
    if (target) return { ...found, mode: 'translate', target };
    const delegates = ['auto', 'normal', 'clean', 'dev', 'tidy'].includes(mode) && s.agent_apps.includes(app)
      && (s.cloud_llm || s.llm_provider === 'local') && tokenize(text).length >= AGENT_MIN_WORDS;
    return delegates ? { mode: 'agent', degradedReason: null, custom: null } : found;
  }

  /** Chỉ `auto` tra luật: site cụ thể nhất > app_rules > auto.apps. */
  function lookupMode(mode, app, site, s) {
    let target = mode;
    if (mode === 'auto') {
      const bySite = matchSiteRule(site, s.site_rules);
      const byApp = typeof app === 'string' && Object.hasOwn(s.app_rules, app) ? s.app_rules[app] : null;
      const byDefault = typeof app === 'string' && Object.hasOwn(cfg.auto.apps, app) ? cfg.auto.apps[app] : null;
      target = bySite ?? byApp ?? byDefault ?? 'normal';
    }
    const id = customModeId(target);
    const custom = id === null ? null : s.custom_modes.find((entry) => entry.id === id);
    if (id !== null && !custom) return { mode: 'normal', degradedReason: 'custom_mode_missing', custom: null };
    if (mode === 'auto' && (target === 'tidy' || target === 'email' || target === 'agent' || custom) && !s.cloud_llm && s.llm_provider !== 'local') {
      return { mode: 'clean', degradedReason: 'cloud_disabled', custom: null };
    }
    return { mode: target, degradedReason: null, custom };
  }

  /** llm.error -> degraded_reason công khai (contract/engine-api.md mục "Thời hạn LLM"). */
  function mapDegradedReason(llmError) {
    if (['cloud_disabled', 'local_llm_missing', 'local_llm_unsuitable'].includes(llmError)) return llmError;
    if (llmError === 'timeout') return 'llm_timeout';
    if (llmError === 'guard_rejected') return 'guard';
    return 'llm_error';
  }

  /** Cài đặt hiệu lực hiện tại; gọi lại mỗi yêu cầu, không cache. */
  function currentSettings() {
    const s = readSettings();
    return {
      ...DEFAULT_SETTINGS,
      ...s,
      llm_model: s.llm_model ?? cfg.rewrite.model,
      llm_timeout_ms: s.llm_timeout_ms ?? cfg.rewrite.timeout_ms,
    };
  }

  /** Bỏ từ đệm + chuẩn hoá khoảng trắng/dấu câu/viết hoa. Thuần quy tắc. */
  function cleanRules(text) {
    const f = removeFillers(text, fillerRules);
    const normalized = normalizeText(f.text, { exactTerms: dict.exactTerms() });
    return { text: normalized, applied: f.applied };
  }

  return {
    /**
     * @param {{ textRaw: string, mode?: string, app?: string, site?: string,
     *           cursor?: { before?: string, after?: string, previous?: string } }} args
     *   cursor: chữ quanh con trỏ và câu vflow vừa chèn; chỉ dùng trong máy, không vào LLM, log hay hook.
     * @returns {Promise<{ text: string, mode: string, applied: {type:string,from:string,to:string}[],
     *                     rewrite: { used: boolean, error: string|null }, actions: string[],
     *                     degraded: boolean, degraded_reason: string|null, hook?: {error: string|null}, edit?: {op: string} }>}
     *   edit: câu này là lệnh sửa; `text` là TOÀN BỘ câu trước sau khi sửa, thay cho `cursor.previous`.
     *   mode: chế độ thực sự đã áp (auto đã được phân giải).
     *   degraded/degraded_reason (item 7, contract/engine-api.md mục "Thời hạn LLM"): true khi kết
     *   quả là bản dự phòng cục bộ thay cho đám mây đã định (quá giờ/lỗi/guard từ chối, hoặc luật
     *   app_rules chọn đám mây nhưng cloud_llm đang tắt).
     */
    async process({ textRaw, mode = 'normal', app, site, cursor }) {
      if (typeof textRaw !== 'string') throw new PostError('textRaw phải là chuỗi');
      if (!isPostMode(mode)) throw new PostError(`chế độ không hợp lệ: ${String(mode).slice(0, 20)}`);
      const s = currentSettings();
      const { mode: effective, custom, degradedReason, target } = resolveMode(mode, app, site, s, textRaw);
      const out = {
        text: '', mode: effective, applied: [], rewrite: { used: false, error: null }, actions: [],
        degraded: degradedReason !== null, degraded_reason: degradedReason,
      };
      const raw = textRaw.normalize('NFC');
      if (raw.trim() === '') return out;

      // Snippet là văn bản nguyên văn, không qua định dạng số, LLM hay hook.
      const sn = snippets?.expand(raw);
      if (sn?.matched) {
        return { ...out, text: sn.text, applied: sn.applied ?? [], degraded: degradedReason === 'custom_mode_missing',
          degraded_reason: degradedReason === 'custom_mode_missing' ? degradedReason : null };
      }

      if (s.voice_edit && cursor?.previous) {
        // Câu trước đã qua từ điển và định dạng số, nên lệnh sửa cũng phải qua để tìm đúng chỗ.
        const spoken = dict.applyPreview(raw).text;
        const edit = voiceEdit(s.number_format ? numberFormatter(spoken).text : spoken, cursor.previous);
        if (edit) return { ...out, text: edit.text, edit: { op: edit.op }, degraded: false, degraded_reason: null };
      }

      const voiceCommand = s.actions_enabled ? matchVoiceCommand(raw, s.voice_commands) : null;
      const act = voiceCommand
        ? { text: voiceCommand.text, actions: voiceCommand.action.type === 'key' ? [`key:${voiceCommand.action.combo}`] : [] }
        : extractEnterAction(raw, { actionsEnabled: s.actions_enabled });
      out.actions = act.actions;

      const d = dict.apply(act.text);
      out.text = d.text;
      out.applied = d.applied;
      const updateText = (next) => {
        out.text = next.text;
        for (const applied of next.applied) out.applied.push(applied);
      };

      // Tên tệp đọc thành lời chứa “chấm”, “gạch” cần được khớp trước khi biến thành ký hiệu.
      fileTagRoots = s.file_tag_roots;
      fileTagsEnabled = s.file_tags;
      updateText(tagger.apply(out.text, { app }));
      if (s.number_format) updateText(numberFormatter(out.text));
      if (s.context_symbols) updateText(applyContextSymbols(out.text, { app }));

      // `tidy`/`agent` giữ thứ tự devspeech trước dấu câu; `dev` chạy devspeech sau làm sạch.
      if (effective === 'tidy' || effective === 'agent') updateText(applyDevspeech(out.text));
      if (effective !== 'dev' && s.voice_punctuation) updateText(applyVoicePunctuation(out.text));
      if (effective !== 'normal' && effective !== 'email') updateText(cleanRules(out.text));
      if (effective === 'dev') updateText(applyDevspeech(out.text));

      const delegates = effective === 'agent' && tokenize(out.text).length >= AGENT_MIN_WORDS;
      if (out.text && (custom || delegates || effective === 'tidy' || effective === 'email' || effective === 'translate')) {
        const args = { text: out.text, rewrite: cfg.rewrite, settings: s, localLlm, fetchImpl };
        const r = custom ? await applyCustomMode({ ...args, prompt: custom.prompt })
          : delegates ? await agentText({ ...args, settings: { ...s, llm_timeout_ms: Math.max(s.llm_timeout_ms, AGENT_TIMEOUT_MS) } })
          : effective === 'tidy' ? await tidyText({ ...args, guard: cfg.tidy.guard })
          : effective === 'email' ? await rewriteEmail(args)
          : await translateText({ ...args, target, formality: s.translate_formality });
        if (r.error !== null) {
          log({ event: custom ? 'custom_mode_failed' : effective === 'email' ? 'rewrite_failed' : `${effective}_failed`, code: r.error });
          out.rewrite.error = r.error;
          out.degraded = true;
          out.degraded_reason = r.error === 'translate_guard' ? r.error : mapDegradedReason(r.error);
          if (effective === 'translate') return { ...out, text: '' };
        } else {
          out.text = r.text;
          out.rewrite.used = true;
        }
      }

      // Ô không đọc được (terminal) hoặc chế độ Lập trình thì không đoán hoa/thường đầu câu.
      if (s.cursor_context && (cursor?.before || cursor?.after) && effective !== 'dev' && out.text) {
        updateText(applyCursorContext(out.text, { before: cursor.before ?? '', after: cursor.after ?? '' }));
      }

      // Văn bản của lệnh được chèn nguyên dạng sau LLM, không bị gửi như lời nói.
      if (voiceCommand?.action.type === 'text') {
        const insertion = voiceCommand.action.text;
        out.text += out.text && !/^\s/u.test(insertion) && !/\s$/u.test(out.text) ? ` ${insertion}` : insertion;
      }
      if (s.hook_enabled && out.text) {
        const result = await hook({ home, text: out.text, app, site });
        out.text = result.text;
        return { ...out, hook: { error: result.error } };
      }
      return out;
    },

    /** Chữ sau từ điển, số và làm sạch, không ghi `uses`; dùng để chấm model trên bản ghi mẫu. @param {string} textRaw */
    preview(textRaw) {
      const { text } = dict.applyPreview(textRaw.normalize('NFC'));
      return cleanRules(currentSettings().number_format ? numberFormatter(text).text : text).text;
    },

    /**
     * Command Mode (contract/engine-api.md): sửa (có selection) hoặc soạn mới (không có) theo lệnh.
     * Lỗi ném CommandError (.code, .message tiếng Việt); KHÔNG BAO GIỜ trả văn bản giả.
     * @param {{ instruction: string, selection?: string, context?: string, app?: string }} args
     * @returns {Promise<{ text: string, kind: 'edit'|'draft', timings_ms: { llm: number } }>}
     */
    async command({ instruction, selection = '', context = '' }) {
      const s = currentSettings();
      return runCommand({ instruction, selection, context, rewrite: cfg.rewrite, settings: s, localLlm, fetchImpl });
    },

    /** Dịch lại một câu lịch sử; không có fallback nguyên văn để tránh chèn bản dịch sai. */
    async translate({ text, target, formality }) {
      if (typeof text !== 'string' || text.trim() === '') throw new PostError('text phải là chuỗi không rỗng');
      const s = currentSettings();
      const r = await translateText({ text: text.normalize('NFC'), target: target ?? s.translate_target, formality: formality ?? s.translate_formality, rewrite: cfg.rewrite, settings: s, localLlm, fetchImpl });
      if (r.error !== null) return { text: null, error: r.error };
      return r;
    },

    dictionary: {
      list: () => dict.list(),
      /** @param {unknown} entries */
      replaceAll: (entries) => dict.replaceAll(entries),
      /**
       * Gợi ý ngay (như trước) VÀ, nếu có kho `corrections` và `learn_from_edits` đang bật, lưu
       * sự sửa lại để tổng hợp `GET /v1/dictionary/suggestions` (item 8).
       * @param {{ before: unknown, after: unknown }} input
       */
      learnCorrection: (input) => {
        const result = suggestCorrections(input ?? {}, dict.list().entries);
        if (corrections && currentSettings().learn_from_edits !== false) {
          corrections.record(input?.before, input?.after);
        }
        return result;
      },
      /** `GET /v1/dictionary/suggestions` (item 8): chỉ gồm cặp xuất hiện ≥ 2 lần, chưa có trong từ điển. */
      suggestions: () => (corrections ? corrections.suggestions(dict.list().entries) : { suggestions: [] }),
      /** `POST /v1/dictionary/suggestions/dismiss` (item 8). @param {string} term */
      dismissSuggestion: (term) => (corrections ? corrections.dismiss(term) : { ok: true }),
      /** `POST /v1/partial` (item 9): CHỈ từ điển, không hiệu ứng phụ (không tăng uses/ghi tệp). */
      applyPreview: (text) => dict.applyPreview(text),
    },
  };
}
