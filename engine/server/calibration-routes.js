const ROOT = '/v1/calibration';
const CLIPS = `${ROOT}/clips/`;
const ERROR_STATUS = { bad_request: 400, bad_audio: 400, not_found: 404, busy: 409, too_long: 413 };

export function calibrationRoutes({ calibration, HttpError, sendJson, readBody, readJson, decodeAudio, maxAudioBytes }) {
  const methodError = () => new HttpError('bad_request', 'Phương thức không hỗ trợ tại đường dẫn hiệu chỉnh này.', 405);

  return async (req, res, url, entry) => {
    const { pathname } = url;
    const { method } = req;
    let result;
    let status = 200;
    // URL đã chuẩn hoá các đoạn ".."; kiểm đường dẫn gốc trước để không nhận nhầm yêu cầu xoá tất cả.
    const rawPath = req.url.split('?', 1)[0];
    try {
      if (rawPath.startsWith(CLIPS) || pathname.startsWith(CLIPS)) {
        const id = rawPath.startsWith(CLIPS) ? rawPath.slice(CLIPS.length) : '';
        if (!/^[cp]\d{2}$/.test(id)) throw new HttpError('bad_request', 'Mã câu hiệu chỉnh không hợp lệ.');
        if (method === 'GET') {
          const wav = await calibration.clip(id);
          res.writeHead(200, {
            'content-type': 'audio/wav',
            'content-length': wav.length,
            'cache-control': 'no-store',
            'x-content-type-options': 'nosniff',
          });
          res.end(wav);
          entry.status = 200;
          return;
        }
        if (method === 'PUT') result = await calibration.putClip(id,
          decodeAudio(await readBody(req, maxAudioBytes), req.headers['content-type']));
        else if (method === 'DELETE') result = await calibration.removeClip(id);
        else throw methodError();
      } else if (pathname === ROOT) {
        if (method === 'GET') result = await calibration.status();
        else if (method === 'DELETE') result = await calibration.clear();
        else throw methodError();
      } else if (pathname === `${ROOT}/run` || pathname === `${ROOT}/apply`) {
        if (method !== 'POST') throw methodError();
        const body = await readJson(req);
        if (!body || typeof body !== 'object' || Array.isArray(body)) throw new HttpError('bad_request', 'Thân yêu cầu phải là một đối tượng JSON.');
        if (pathname === `${ROOT}/run`) {
          result = await calibration.start(body);
          status = 202;
        } else result = await calibration.apply(body);
      } else if (pathname === `${ROOT}/cancel`) {
        if (method !== 'POST') throw methodError();
        result = await calibration.cancel();
      } else throw new HttpError('not_found', 'Không có đường dẫn hiệu chỉnh này.', 404);
    } catch (error) {
      if (!(error instanceof HttpError) && Object.hasOwn(ERROR_STATUS, error.code)) {
        // Lỗi của từ điển có thể chứa thuật ngữ; không chuyển thông báo sang nhật ký HTTP.
        const message = pathname === `${ROOT}/apply` ? 'Không áp dụng được gợi ý từ điển.' : error.message;
        throw new HttpError(error.code, message, ERROR_STATUS[error.code]);
      }
      throw error;
    }
    sendJson(res, status, result);
    entry.status = status;
  };
}
