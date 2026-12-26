import { Agent, request } from 'node:http';
import { Readable } from 'node:stream';

// Agent riêng, không dùng global fetch/globalAgent: chúng có thể nhận HTTP_PROXY từ môi trường.
const agent = new Agent({ keepAlive: true, maxFreeSockets: 2 });

/**
 * Phần nhỏ của Fetch API mà llama-server cần. Chỉ nhận IPv4 loopback và không theo redirect.
 * @param {string} url @param {{method?:string,headers?:Record<string,string>,signal?:AbortSignal,body?:string,redirect?:'error'}} opts
 * @returns {Promise<Response>}
 */
export async function fetchLoopback(url, { method, headers, signal, body } = {}) {
  const target = new URL(url);
  if (target.protocol !== 'http:' || target.hostname !== '127.0.0.1' || target.username || target.password) {
    throw new TypeError('Endpoint LLM trong máy phải dùng HTTP trên 127.0.0.1.');
  }
  if (body !== undefined) headers = { ...headers, 'content-length': String(Buffer.byteLength(body)) };
  return new Promise((resolve, reject) => {
    const req = request(target, { agent, method, headers, signal }, (res) => {
      const status = res.statusCode;
      if (status >= 300 && status < 400) {
        res.destroy();
        reject(new TypeError('Endpoint LLM trong máy không được chuyển hướng.'));
        return;
      }
      const hasBody = status !== 204 && status !== 205;
      if (!hasBody) res.resume();
      resolve(new Response(hasBody ? Readable.toWeb(res) : null, { status }));
    });
    req.once('error', reject);
    req.end(body);
  });
}
