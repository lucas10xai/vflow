import Foundation
import Testing
@testable import VFlowCore

@Suite struct CalibrationTests {
    private static let result = """
        {
          "at":"2026-12-27T10:00:00.000Z", "clips":14, "recommended":"model-a", "reason":"Ít lỗi hơn",
          "models":[{"id":"model-a","wer":0.12,"wer_no_tone":0.08,"terms_hit":9,"terms_expected":14,
                     "stt_ms_median":120.5,"rtf":0.03,"error":null},
                    {"id":"model-b","wer":null,"wer_no_tone":null,"terms_hit":0,"terms_expected":0,
                     "stt_ms_median":null,"rtf":null,"error":"Không nạp được model."}],
          "suggestions":[{"term":"deploy","spoken":["đi lôi"],"count":2,"risky":false},
                         {"term":"remote","spoken":["một"],"count":3,"risky":true}]
        }
        """

    private static func status(_ state: String, result: String? = "null", http: Int = 200) throws -> CalibrationStatus {
        let resultField = result.map { ", \"result\": \($0)" } ?? ""
        let payload = Data("""
            {
              "sentences":[{"id":"c01","text":"Một câu mẫu","kind":"vi","recorded":false},
                           {"id":"c02","text":"Hai câu mẫu","kind":"vi","recorded":true},
                           {"id":"c03","text":"Ba câu mẫu","kind":"vi","recorded":false}],
              "bytes":123,
              "models":[{"id":"model-a","installed":true}],
              "run":{"state":"\(state)","model":\(state == "running" ? "\"model-a\"" : "null"),
                     "done":\(state == "running" ? 3 : 0),"total":30,"error":null}
              \(resultField)
            }
            """.utf8)
        return try EngineAPI.parseCalibrationStatus(status: http, data: payload).get()
    }

    @Test("Hiểu trạng thái chờ, đang chấm và tiến độ trả về từ yêu cầu bắt đầu")
    func idleAndRunningStatus() throws {
        let idle = try Self.status("idle")
        #expect(idle.run.state == .idle)
        #expect(idle.result == nil)
        #expect(idle.recordedCount == 1)
        #expect(idle.models.first?.installed == true)
        let running = try Self.status("running", http: 202)
        #expect(running.run.state == .running)
        #expect(running.run.model == "model-a")
        #expect(running.run.done == 3)
        #expect(running.run.total == 30)
    }

    @Test("Giữ số đo lẻ, thông tin thiếu và model được đề xuất khi chấm xong")
    func completedStatus() throws {
        let done = try Self.status("done", result: Self.result)
        let result = try #require(done.result)
        #expect(done.run.state == .done)
        #expect(result.recommended == "model-a")
        #expect(result.models[0].wer == 0.12)
        #expect(result.models[0].werNoTone == 0.08)
        #expect(result.models[0].sttMsMedian == 120.5)
        #expect(result.models[0].termsHit == 9)
        #expect(result.models[1].wer == nil)
        #expect(result.models[1].sttMsMedian == nil)
        #expect(result.models[1].error == "Không nạp được model.")
    }

    @Test("Vẫn hiện được trạng thái đã chấm nếu phản hồi chưa có trường kết quả")
    func missingResult() throws {
        let done = try Self.status("done", result: nil)
        #expect(done.run.state == .done)
        #expect(done.result == nil)
    }

    @Test("Tiếp tục ở câu chưa đọc và quay lại câu đã bỏ qua, không kẹt ở cùng câu")
    func nextSentence() throws {
        let status = try Self.status("idle")
        #expect(status.nextUnread()?.id == "c01")
        #expect(status.nextUnread(after: "c01")?.id == "c03")
        #expect(status.nextUnread(after: "c03")?.id == "c01")
        #expect(status.nextUnread(after: "c-cu")?.id == "c01")
        let onlyOne = try EngineAPI.parseCalibrationStatus(status: 200, data: Data("""
            {"sentences":[{"id":"c01","text":"Câu mẫu","kind":"vi","recorded":false}],
             "bytes":0,"models":[],"run":{"state":"idle","done":0,"total":0}}
            """.utf8)).get()
        #expect(onlyOne.nextUnread(after: "c01") == nil)
    }

    @Test("Gợi ý dễ nhầm không được chọn sẵn")
    func defaultSuggestions() throws {
        let status = try Self.status("done", result: Self.result)
        let result = try #require(status.result)
        #expect(result.defaultSelectedTerms == ["deploy"])
        #expect(result.suggestions.first(where: \.risky)?.spoken == ["một"])
    }

    @Test("Mọi thao tác hiệu chỉnh dùng đúng phương thức, đường dẫn và token cục bộ")
    func requestEndpoints() {
        let port = 27842
        let token = "token-thu"
        let pcm = Data([0x01, 0x02, 0x03, 0x04])
        let endpoints = [
            (EngineAPI.calibrationStatusRequest(port: port, token: token), "GET", ""),
            (EngineAPI.calibrationUploadRequest(port: port, token: token, id: "c02", pcm: pcm), "PUT", "/clips/c02"),
            (EngineAPI.calibrationClipRequest(port: port, token: token, id: "c02"), "GET", "/clips/c02"),
            (EngineAPI.calibrationDeleteClipRequest(port: port, token: token, id: "c02"), "DELETE", "/clips/c02"),
            (EngineAPI.calibrationRunRequest(port: port, token: token), "POST", "/run"),
            (EngineAPI.calibrationCancelRequest(port: port, token: token), "POST", "/cancel"),
            (EngineAPI.calibrationApplyRequest(port: port, token: token, suggestions: []), "POST", "/apply"),
            (EngineAPI.calibrationClearRequest(port: port, token: token), "DELETE", ""),
        ]
        for (request, method, suffix) in endpoints {
            #expect(request.httpMethod == method)
            #expect(request.url?.absoluteString == "http://127.0.0.1:27842/v1/calibration" + suffix)
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer token-thu")
        }
    }

    @Test("Gửi PCM nguyên vẹn và chỉ gửi các trường cần thiết trong yêu cầu chấm và thêm từ")
    func requestBodies() throws {
        let port = 27842
        let token = "token-thu"
        let pcm = Data([0xff, 0x00, 0xff, 0x00])
        let upload = EngineAPI.calibrationUploadRequest(port: port, token: token, id: "c01", pcm: pcm)
        #expect(upload.value(forHTTPHeaderField: "Content-Type") == "audio/L16; rate=16000; channels=1")
        #expect(upload.httpBody == pcm)

        let defaultRun = EngineAPI.calibrationRunRequest(port: port, token: token)
        let defaultBody = try #require(defaultRun.httpBody)
        #expect(try JSONSerialization.jsonObject(with: defaultBody) as? [String: [String]] == [:])
        let run = EngineAPI.calibrationRunRequest(port: port, token: token, models: ["model-a"])
        let runBody = try #require(run.httpBody)
        #expect(run.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(try JSONSerialization.jsonObject(with: runBody) as? [String: [String]] == ["models": ["model-a"]])

        let result = try #require(try Self.status("done", result: Self.result).result)
        let selected = result.suggestions.filter { result.defaultSelectedTerms.contains($0.term) }
        let apply = EngineAPI.calibrationApplyRequest(port: port, token: token, suggestions: selected)
        let applyBody = try #require(apply.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: applyBody) as? [String: Any])
        let suggestions = try #require(json["suggestions"] as? [[String: Any]])
        #expect(suggestions.count == 1)
        let suggestion = try #require(suggestions.first)
        #expect(Set(suggestion.keys) == ["term", "spoken"])
        #expect(suggestion["term"] as? String == "deploy")
        #expect(suggestion["spoken"] as? [String] == ["đi lôi"])
    }

    @Test("Nhận ra đoạn ghi quá nhỏ và lỗi khi bộ nhận dạng đang bận")
    func uploadAndBusyReplies() throws {
        let clip = try EngineAPI.parseCalibrationUpload(status: 200, data: Data("""
            {"ok":true,"id":"c02","audio_ms":1500,"too_quiet":true}
            """.utf8)).get()
        #expect(clip.tooQuiet)
        #expect(clip.audioMs == 1500)
        let error = EngineAPI.parseCalibrationStatus(status: 409, data: Data("""
            {"error":{"code":"busy","message":"Đang chấm"}}
            """.utf8))
        #expect(error == .failure(.engine(status: 409, code: "busy", message: "Đang chấm")))
    }
}
