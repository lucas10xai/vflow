// Chỉ đổi các pin khi đã xác minh digest upstream, giấy phép và URL ở đúng revision.
const GIB = 1024 ** 3;

/** @typedef {{url:string, sha256:string, size_bytes:number}} Asset */
/** @typedef {Asset & {id:string,title:string,license:string,estimated_ram_bytes:number,unsuitable?:readonly string[]}} Model */

// digest và dung lượng: https://api.github.com/repos/ggml-org/llama.cpp/releases/tags/b13718
/** @type {Asset & {tag:string}} */
export const RUNTIME = {
  tag: 'b13718',
  url: 'https://github.com/ggml-org/llama.cpp/releases/download/b13718/llama-b13718-bin-macos-arm64.tar.gz',
  sha256: '51e7cdb802fd2cf885bee0ef85ae0af97c4d39527b25d0cc19825ac86fbfd852',
  size_bytes: 17_924_462,
};

/**
 * Giấy phép từ README.md nguyên bản của Qwen ở cùng revision; Qwen2.5 liệt kê
 * tiếng Việt trong README, Qwen3 liệt kê tại https://qwenlm.github.io/blog/qwen3/.
 * SHA-256 và dung lượng lấy từ trường LFS trong API Hugging Face (?blobs=true).
 * RAM chỉ là ước tính riêng cho llama-server với ngữ cảnh 8192, không tính macOS/vflow.
 * @type {Model[]}
 */
export const MODELS = [
  {
    id: 'qwen25-1-5b',
    title: 'Qwen2.5 1.5B · nhẹ, làm gọn và tóm tắt; không dùng để dịch',
    license: 'Apache-2.0',
    url: 'https://huggingface.co/Qwen/Qwen2.5-1.5B-Instruct-GGUF/resolve/91cad51170dc346986eccefdc2dd33a9da36ead9/qwen2.5-1.5b-instruct-q4_k_m.gguf',
    sha256: '6a1a2eb6d15622bf3c96857206351ba97e1af16c30d7a74ee38970e434e9407e',
    size_bytes: 1_117_320_736,
    estimated_ram_bytes: 3 * GIB,
    // Chạy thử 2026-12-26: dịch Việt→Anh trôi chảy nhưng sai nghĩa ("Anh gửi giúp em…" ⇒ "He sent me…").
    unsuitable: ['translate'],
  },
  {
    id: 'qwen3-4b',
    title: 'Qwen3 4B · tốt hơn, dịch được; cần nhiều RAM',
    license: 'Apache-2.0',
    url: 'https://huggingface.co/Qwen/Qwen3-4B-GGUF/resolve/bc640142c66e1fdd12af0bd68f40445458f3869b/Qwen3-4B-Q4_K_M.gguf',
    sha256: '7485fe6f11af29433bc51cab58009521f205840f5b4ae3a32fa7f92e8534fdf5',
    size_bytes: 2_497_280_256,
    estimated_ram_bytes: 5 * GIB,
  },
];
