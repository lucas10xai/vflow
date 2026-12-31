/**
 * Danh mục model STT mà vflow biết. Nguồn và checksum ghi rõ để `models pull` kiểm được.
 */
import os from 'node:os';
import path from 'node:path';

/**
 * @typedef {{
 *   name: string, url: string, saveAs?: string,
 *   sha256: string|null, sha256Source: string|null, size?: number,
 * }} SourceFile
 * @typedef {{
 *   id: string, kind: 'local', engine: 'offline-transducer'|'online-transducer'|'whisper'|'cohere-transcribe'|'qwen3-asr'|'tinyasr',
 *   title: string, license: string, homepage: string,
 *   source: { type: 'archive', file: SourceFile, root: string } | { type: 'files', files: SourceFile[] },
 *   files: Record<string, RegExp|string>, languages?: string[], autoDetect?: boolean,
 *   keepDirs?: string[], minRuntime?: string,
 * }} LocalModelSpec
 * @typedef {{ id: string, kind: 'remote', title: string, configKey: string, defaultUrl: string }} RemoteModelSpec
 */

const SHERPA_RELEASE = 'https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models';
const HF_STREAMING_REV = 'c122fdc21cea4894fd775e9d3fe66ebbc787e26b';
const HF_STREAMING = `https://huggingface.co/hynt/Zipformer-30M-RNNT-Streaming-6000h/resolve/${HF_STREAMING_REV}`;
const VIETNOTE_REPO = 'https://huggingface.co/Kaisye/VietNote-Zipformer-78M-Streaming';
const VIETNOTE_REV = '250d1d7194f0f19daf9897ee9229a6f0d83f4bad';
const COHERE_NANO = 'sherpa-onnx-cohere-transcribe-2.0-nano-int8';
const TINYASR_HF = 'https://huggingface.co/TelegramMessenger/TinyASR/resolve/0b8ad96c026b90e3d47e20fa2b3d7b0c87a68239';
const TINYASR_GIT = 'https://raw.githubusercontent.com/dkaraush/tinyasr/c2e03f26442ab2e4b9e14c3919a85eede2f86d84';
const QWEN3_ASR = 'sherpa-onnx-qwen3-asr-0.6B-int8-2026-03-25';

// Qwen3 dùng tên ngôn ngữ (ví dụ "Vietnamese") trong prompt, không dùng mã ISO.
export const QWEN3_LANGUAGES = {
  vi: 'Vietnamese', en: 'English', zh: 'Chinese', yue: 'Cantonese', ar: 'Arabic',
  de: 'German', fr: 'French', es: 'Spanish', pt: 'Portuguese', id: 'Indonesian',
  it: 'Italian', ko: 'Korean', ru: 'Russian', th: 'Thai', ja: 'Japanese', tr: 'Turkish',
  hi: 'Hindi', ms: 'Malay', nl: 'Dutch', sv: 'Swedish', da: 'Danish', fi: 'Finnish',
  pl: 'Polish', cs: 'Czech', fil: 'Filipino', fa: 'Persian', el: 'Greek',
  hu: 'Hungarian', mk: 'Macedonian', ro: 'Romanian',
};

/**
 * Dùng đúng bản int8 từng kênh do tác giả xuất. Giữ LICENSE và NOTICE cùng trọng số.
 * @param {boolean} streaming
 * @returns {LocalModelSpec}
 */
function vietNote(streaming) {
  const folder = streaming ? 'streaming' : 'offline';
  const base = `${VIETNOTE_REPO}/resolve/${VIETNOTE_REV}`;
  const onnx = (name, size, sha256) => ({
    name, size, sha256, url: `${base}/${folder}/int8/${name}`, sha256Source: 'huggingface-lfs-oid',
  });
  // Ba tệp Git thường không có LFS oid; vflow tự băm byte của revision trên.
  const gitFile = (name, size, sha256) => ({
    name, size, sha256, url: `${base}/${name}`, sha256Source: 'vflow-pinned (tệp Git không có LFS oid)',
  });
  return {
    id: streaming ? 'vietnote-78m-streaming' : 'vietnote-78m',
    kind: 'local', engine: streaming ? 'online-transducer' : 'offline-transducer',
    title: `VietNote Zipformer 78M (int8, ${folder})`,
    license: 'CC BY-NC-SA 4.0 — không được sử dụng thương mại (trọng số VietNote ASR)',
    homepage: VIETNOTE_REPO,
    languages: ['vi', 'en'],
    source: {
      type: 'files',
      files: [
        streaming
          ? onnx('encoder.int8.onnx', 71186627, '7fdfba7c964ee4d0c2acbe9bc83c0aafdcb7632ad7df41f51f0810b21b26c746')
          : onnx('encoder.int8.onnx', 76639756, 'bc440fb01c57a5ed74c8aab81bcdc6eb85b328c8a3eb275c231c7d103e809101'),
        onnx('decoder.int8.onnx', 12869829, '0fd78fc6dc39f1df63431e25c4f0ac2bdedce816e6ea5de6009f369be399221a'),
        onnx('joiner.int8.onnx', 3202453, '5ab3c31a61a5d12f2820f2b966a25cc90a1189e150992beaed2b89a09c7b99c5'),
        gitFile('tokens.txt', 77730, 'ddcb57e85bea2adaf7ffddaf3398ac3046eff16a44ca5b5f3d291f1558638e80'),
        gitFile('LICENSE', 21606, '2a332d5ceab0ce5ebb2016f85977e1f167b1e3e569e342088be426a1aaf490e4'),
        gitFile('NOTICE', 1018, '7d525748341c101e390e0c3c8772d5eb93996c1ca59e53e3bbcc4b2385f2ca14'),
      ],
    },
    files: { encoder: 'encoder.int8.onnx', decoder: 'decoder.int8.onnx', joiner: 'joiner.int8.onnx', tokens: 'tokens.txt' },
  };
}

/** @type {LocalModelSpec[]} */
export const LOCAL_MODELS = [
  {
    id: 'zipformer-vi-30m',
    kind: 'local',
    engine: 'offline-transducer',
    title: 'Zipformer-30M-RNNT-6000h (sherpa-onnx, int8)',
    license: 'CC-BY-NC-ND-4.0 (theo model gốc hynt/Zipformer-30M-RNNT-6000h trên Hugging Face)',
    homepage: 'https://k2-fsa.github.io/sherpa/onnx/pretrained_models/offline-transducer/zipformer-transducer-models.html',
    source: {
      type: 'archive',
      root: 'sherpa-onnx-zipformer-vi-30M-int8-2026-02-09',
      file: {
        name: 'sherpa-onnx-zipformer-vi-30M-int8-2026-02-09.tar.bz2',
        url: `${SHERPA_RELEASE}/sherpa-onnx-zipformer-vi-30M-int8-2026-02-09.tar.bz2`,
        size: 26442384,
        // Digest do GitHub công bố cho asset của release `asr-models` (API releases, trường `digest`).
        sha256: 'da8b637947091829d7ee9eda23da2a4ec7caa399233a3f4e34eb719fb2ea6b9b',
        sha256Source: 'github-release-asset-digest',
      },
    },
    files: { encoder: /^encoder.*\.onnx$/, decoder: /^decoder.*\.onnx$/, joiner: /^joiner.*\.onnx$/, tokens: /^tokens\.txt$/ },
    keepDirs: ['test_wavs'],
  },
  {
    id: 'zipformer-vi-30m-streaming',
    kind: 'local',
    engine: 'online-transducer',
    title: 'Zipformer-30M-RNNT-Streaming-6000h chunk-32 (ONNX fp16 do tác giả xuất, không phải gói sherpa-onnx)',
    license: 'CC-BY-NC-ND-4.0 (hynt/Zipformer-30M-RNNT-Streaming-6000h)',
    homepage: 'https://huggingface.co/hynt/Zipformer-30M-RNNT-Streaming-6000h',
    source: {
      type: 'files',
      files: [
        {
          name: 'encoder-epoch-31-avg-11-chunk-32-left-128.fp16.onnx',
          url: `${HF_STREAMING}/encoder-epoch-31-avg-11-chunk-32-left-128.fp16.onnx`,
          size: 46172538,
          sha256: '49577079b22ace4ade7a994743279ce9128c92803dd04b5e7ead809a30107358',
          sha256Source: 'huggingface-lfs-oid',
        },
        {
          name: 'decoder-epoch-31-avg-11-chunk-32-left-128.fp16.onnx',
          url: `${HF_STREAMING}/decoder-epoch-31-avg-11-chunk-32-left-128.fp16.onnx`,
          size: 2584449,
          sha256: '12274189a3ef638905e0d966a4f1ab090c96447f165190c4aa6b8053ac49b014',
          sha256Source: 'huggingface-lfs-oid',
        },
        {
          name: 'joiner-epoch-31-avg-11-chunk-32-left-128.fp16.onnx',
          url: `${HF_STREAMING}/joiner-epoch-31-avg-11-chunk-32-left-128.fp16.onnx`,
          size: 2052891,
          sha256: '54f469ec6841deca336e33808514640be9bc1cb222dedfda312cdb2155ae37df',
          sha256Source: 'huggingface-lfs-oid',
        },
        {
          // Trên repo gốc, bảng token (định dạng tokens.txt) mang tên config.json và không phải tệp LFS,
          // nên upstream không công bố sha256: hash dưới đây do vflow tự tính ở revision cố định.
          name: 'config.json',
          saveAs: 'tokens.txt',
          url: `${HF_STREAMING}/config.json`,
          size: 23238,
          sha256: 'ca8171f8bbd516c050b627582f2125c8f5f1f6ed967ab41b0fa9aae2cf61b492',
          sha256Source: 'vflow-pinned (không có checksum gốc)',
        },
      ],
    },
    files: { encoder: /^encoder.*\.onnx$/, decoder: /^decoder.*\.onnx$/, joiner: /^joiner.*\.onnx$/, tokens: /^tokens\.txt$/ },
  },
  {
    id: 'tinyasr-vi', kind: 'local', engine: 'tinyasr',
    title: 'TinyASR tiếng Việt (int4, tải 38 MiB)', license: 'Apache-2.0 (TinyASR, Telegram)',
    homepage: 'https://huggingface.co/TelegramMessenger/TinyASR',
    source: {
      type: 'files',
      files: [
        {
          name: 'vi.tzf.gz', url: `${TINYASR_HF}/models/vi.tzf.gz`, size: 36794068,
          sha256: '57435cb0ccc03aabd571b15fe550dcb5474f7abc75d4e7f541aaa7d5cf6d25fe', sha256Source: 'huggingface-lfs-oid',
        },
        {
          name: 'silero_vad.onnx.gz', url: `${TINYASR_HF}/models/silero_vad.onnx.gz`, size: 1936861,
          sha256: '4f4fd094f7d05a852d037c5c190c91fd2c0b87047f4f788da63ad7322e7fbc13', sha256Source: 'huggingface-lfs-oid',
        },
        {
          // Bản nhiều luồng do tác giả dựng, lấy ở đúng commit đã đổi giấy phép sang Apache-2.0.
          name: 'tinyasr-mt-relaxed.wasm', url: `${TINYASR_GIT}/web/tinyasr-mt-relaxed.wasm`, size: 935138,
          sha256: 'a129bb4e1eb5beabd3bdf544fc0491c7d3231d2f01aad5d1273eeb960dc4923f', sha256Source: 'vflow-pinned (tệp Git không có LFS oid)',
        },
        {
          name: 'LICENSE', url: `${TINYASR_HF}/LICENSE`, size: 11357,
          sha256: '58d1e17ffe5109a7ae296caafcadfdbe6a7d176f0bc4ab01e12a689b0499d8bd', sha256Source: 'vflow-pinned (tệp Git không có LFS oid)',
        },
      ],
    },
    files: { asr: 'vi.tzf.gz', vad: 'silero_vad.onnx.gz', wasm: 'tinyasr-mt-relaxed.wasm' },
  },
  vietNote(false),
  vietNote(true),
  {
    id: 'cohere-transcribe-2-nano', kind: 'local', engine: 'cohere-transcribe',
    title: 'Cohere Transcribe 2 Nano (int8, tải 492 MiB)', license: 'Apache-2.0 (Cohere Labs)',
    homepage: 'https://k2-fsa.github.io/sherpa/onnx/cohere_transcribe/index.html',
    languages: ['en', 'fr', 'de', 'it', 'es', 'pt', 'el', 'nl', 'pl', 'zh', 'ja', 'ko', 'vi', 'ar'], autoDetect: true,
    // 6c0b71b (hỗ trợ Nano) được ghép sau tag 2.0.4; 2.0.5 là giả định cho bản ổn định kế tiếp.
    minRuntime: '2.0.5',
    source: { type: 'archive', root: COHERE_NANO, file: {
      name: `${COHERE_NANO}.tar.bz2`, url: `${SHERPA_RELEASE}/${COHERE_NANO}.tar.bz2`, size: 515904224,
      sha256: '9ebcb7a6e2717f685111d515e39e872bc54e9c2bd45c2b16a52e8b619b9cafb3',
      sha256Source: 'github-release-asset-digest',
    } },
    files: { encoder: 'cohere-encoder.int8.onnx', decoder: 'cohere-decoder.int8.onnx', tokens: 'tokens.txt' },
    keepDirs: ['test_wavs'],
  },
  {
    id: 'qwen3-asr-0.6b', kind: 'local', engine: 'qwen3-asr',
    title: 'Qwen3-ASR 0.6B (int8, tải 838 MiB)', license: 'Apache-2.0 (Qwen3-ASR)',
    homepage: 'https://huggingface.co/Qwen/Qwen3-ASR-0.6B',
    languages: Object.keys(QWEN3_LANGUAGES), autoDetect: true, minRuntime: '2.0.4',
    source: { type: 'archive', root: QWEN3_ASR, file: {
      name: `${QWEN3_ASR}.tar.bz2`, url: `${SHERPA_RELEASE}/${QWEN3_ASR}.tar.bz2`, size: 878702423,
      sha256: '393f8a14e2f5fb96746aaab342997a40641001fbd5bf9592a080a8329178ee96',
      sha256Source: 'github-release-asset-digest',
    } },
    files: {
      convFrontend: 'conv_frontend.onnx', encoder: 'encoder.int8.onnx', decoder: 'decoder.int8.onnx',
      vocab: 'tokenizer/vocab.json', merges: 'tokenizer/merges.txt', tokenizerConfig: 'tokenizer/tokenizer_config.json',
    },
  },
  {
    id: 'whisper-tiny-multilingual', kind: 'local', engine: 'whisper',
    title: 'Whisper tiny đa ngôn ngữ (sherpa-onnx, CPU)', license: 'MIT (OpenAI Whisper)',
    homepage: 'https://k2-fsa.github.io/sherpa/onnx/pretrained_models/whisper/tiny.html',
    languages: ['vi', 'en', 'ja', 'ko', 'zh', 'fr', 'de', 'es', 'th'], autoDetect: true,
    source: { type: 'archive', root: 'sherpa-onnx-whisper-tiny', file: {
      name: 'sherpa-onnx-whisper-tiny.tar.bz2', url: `${SHERPA_RELEASE}/sherpa-onnx-whisper-tiny.tar.bz2`, size: 116204861,
      // GitHub không công bố digest cho asset này (đã kiểm qua API releases, trường `digest` = null).
      // vflow tự tải và băm ở revision ghim trên (xem báo cáo E5); không có checksum gốc để đối chiếu.
      sha256: 'c46116994e539aa165266d96b325252728429c12535eb9d8b6a2b10f129e66b1',
      sha256Source: 'vflow-pinned (không có checksum gốc)',
    } },
    files: { encoder: /encoder.*\.onnx$/, decoder: /decoder.*\.onnx$/, tokens: /tokens\.txt$/ },
    keepDirs: ['test_wavs'],
  },
  {
    id: 'whisper-base-multilingual', kind: 'local', engine: 'whisper',
    title: 'Whisper base đa ngôn ngữ (sherpa-onnx, CPU)', license: 'MIT (OpenAI Whisper)',
    homepage: 'https://k2-fsa.github.io/sherpa/onnx/pretrained_models/whisper/base.html',
    languages: ['vi', 'en', 'ja', 'ko', 'zh', 'fr', 'de', 'es', 'th'], autoDetect: true,
    source: { type: 'archive', root: 'sherpa-onnx-whisper-base', file: {
      name: 'sherpa-onnx-whisper-base.tar.bz2', url: `${SHERPA_RELEASE}/sherpa-onnx-whisper-base.tar.bz2`, size: 207557382,
      // GitHub không công bố digest cho asset này. sha256 đo bởi phiên đo đa ngôn ngữ trước (xem
      // eval/reports/2026-10-30-multilingual.md, mục "Bảng số đo đầy đủ") — tự tải từ đúng URL trên
      // và tự băm trong phiên đó, KHÔNG phải checksum do upstream công bố. Phiên này KHÔNG tự tải
      // lại để băm lần hai (swap ~10,9/12 GB lúc kiểm, vượt ngưỡng dừng 8 GB) — dùng lại số đã đo.
      sha256: '911b2083efd7c0dca2ac3b358b75222660dc09fb716d64fbfc417ba6c99ff3de',
      sha256Source: 'vflow-pinned (đo lại từ eval/reports/2026-10-30-multilingual.md, chưa tự tải lại trong phiên 2026-10-31)',
    } },
    files: { encoder: /encoder.*\.onnx$/, decoder: /decoder.*\.onnx$/, tokens: /tokens\.txt$/ },
    keepDirs: ['test_wavs'],
  },
  {
    id: 'whisper-small-multilingual', kind: 'local', engine: 'whisper',
    title: 'Whisper small đa ngôn ngữ (sherpa-onnx, CPU)', license: 'MIT (OpenAI Whisper)',
    homepage: 'https://k2-fsa.github.io/sherpa/onnx/pretrained_models/whisper/small.html',
    languages: ['vi', 'en', 'ja', 'ko', 'zh', 'fr', 'de', 'es', 'th'], autoDetect: true,
    source: { type: 'archive', root: 'sherpa-onnx-whisper-small', file: {
      name: 'sherpa-onnx-whisper-small.tar.bz2', url: `${SHERPA_RELEASE}/sherpa-onnx-whisper-small.tar.bz2`, size: 639387718,
      // Như whisper-base ở trên: sha256 đo bởi eval/reports/2026-10-30-multilingual.md (tự tải +
      // băm từ đúng URL trên trong phiên đo đó), không phải checksum upstream công bố, và KHÔNG
      // được tự tải lại để băm lần hai trong phiên này (cùng lý do RAM/swap).
      sha256: '486a46afbb7ba798507190ffe02fea2dd726049af212e774537efac6afb210a6',
      sha256Source: 'vflow-pinned (đo lại từ eval/reports/2026-10-30-multilingual.md, chưa tự tải lại trong phiên 2026-10-31)',
    } },
    files: { encoder: /encoder.*\.onnx$/, decoder: /decoder.*\.onnx$/, tokens: /tokens\.txt$/ },
    keepDirs: ['test_wavs'],
  },
];

/** @type {RemoteModelSpec[]} */
export const REMOTE_MODELS = [
  {
    id: 'phowhisper-large',
    kind: 'remote',
    title: 'PhoWhisper-large trên gpu-host (qua SSH tunnel)',
    configKey: 'phowhisper',
    defaultUrl: 'http://127.0.0.1:7612',
  },
];

export const DEFAULT_MODEL = 'tinyasr-vi';
/** Mặc định tới bản 0.7: máy đã có model này mà chưa có model mặc định mới thì dùng tiếp, không bắt tải lại. */
export const PREVIOUS_DEFAULT_MODEL = 'zipformer-vi-30m';

/** @param {string} id */
export function findModel(id) {
  return LOCAL_MODELS.find((m) => m.id === id) ?? REMOTE_MODELS.find((m) => m.id === id) ?? null;
}

/**
 * Model cục bộ chỉ được `models pull` khi MỌI tệp nguồn có sha256 đã biết (gốc upstream hoặc
 * vflow tự băm và ghim). Thiếu checksum ⇒ không tải, để không bỏ qua kiểm toàn vẹn.
 * @param {LocalModelSpec} spec
 */
export function hasVerifiedChecksum(spec) {
  const files = spec.source.type === 'archive' ? [spec.source.file] : spec.source.files;
  return files.every((f) => typeof f.sha256 === 'string' && f.sha256.length > 0);
}

export const ALL_MODEL_IDS = [...LOCAL_MODELS, ...REMOTE_MODELS].map((m) => m.id);

/** @param {NodeJS.ProcessEnv} [env] */
export function vflowHome(env = process.env) {
  return env.VFLOW_HOME ? path.resolve(env.VFLOW_HOME) : path.join(os.homedir(), '.vflow');
}

/** @param {string} home @param {string} id */
export const modelDir = (home, id) => path.join(home, 'models', id);
