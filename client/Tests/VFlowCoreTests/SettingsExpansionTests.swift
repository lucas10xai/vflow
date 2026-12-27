import Foundation
import Testing
@testable import VFlowCore

@Suite struct SettingsExpansionTests {
    @Test func readsAllNewFieldsWithoutDroppingCustomRules() throws {
        let data = Data(#"""
        {"cloud_llm":false,"llm_timeout_ms":18000,"actions_enabled":true,
         "number_format":false,"llm_provider":"local","local_llm_model":"model-mau",
         "custom_modes":[{"id":"note","name":"Ghi chú","prompt":"Giữ nguyên ý"}],
         "app_rules":{"com.example.Editor":"custom:note"},"site_rules":{"example.org":"custom:note"},
         "voice_commands":[{"phrase":"kết thúc","action":{"type":"key","combo":"cmd+shift+k"}},
                           {"phrase":"ghi chú","action":{"type":"text","text":"Xin chào"}}],
         "file_tags":false,"file_tag_roots":["/tmp/du-an-mau"],"hook_enabled":true,"model_idle_minutes":0}
        """#.utf8)
        let value = try EngineAPI.parseSettings(status: 200, data: data).get()
        #expect(!value.numberFormat)
        #expect(value.llmProvider == .local && value.localLlmModel == "model-mau")
        #expect(value.customModes == [CustomMode(id: "note", name: "Ghi chú", prompt: "Giữ nguyên ý")])
        #expect(value.appRules.first?.mode.rawValue == "custom:note")
        #expect(value.siteRules == ["example.org": "custom:note"])
        #expect(value.voiceCommands == [VoiceCommand(phrase: "kết thúc", action: .key(combo: "cmd+shift+k")),
                                       VoiceCommand(phrase: "ghi chú", action: .text("Xin chào"))])
        #expect(!value.fileTags && value.fileTagRoots == ["/tmp/du-an-mau"])
        #expect(value.hookEnabled && value.modelIdleMinutes == 0)
    }

    @Test func olderEngineHasSafeDefaults() throws {
        let old = Data(#"{"cloud_llm":false,"llm_timeout_ms":8000,"actions_enabled":true}"#.utf8)
        let value = try EngineAPI.parseSettings(status: 200, data: old).get()
        #expect(value.numberFormat)
        #expect(value.fileTags && value.fileTagRoots.isEmpty)
        #expect(value.llmProvider == .remote && value.localLlmModel == nil)
        #expect(value.customModes.isEmpty && value.siteRules.isEmpty && value.voiceCommands.isEmpty)
        #expect(!value.hookEnabled && value.modelIdleMinutes == 15)
    }

    @Test func patchEncodesNullDistinctFromOmissionAndPreservesWireShape() throws {
        let custom = try #require(AppRuleMode(rawValue: "custom:note"))
        let patch = SettingsPatch(appRules: [.init(bundleId: "com.example.Editor", mode: custom)],
                                  numberFormat: false, llmProvider: .local, localLlmModel: .some(nil),
                                  customModes: [.init(id: "note", name: "Tin", prompt: "Giữ ý")],
                                  siteRules: ["example.org": "custom:note"],
                                  voiceCommands: [.init(phrase: "gửi thư", action: .key(combo: "cmd+enter")),
                                                  .init(phrase: "lời chào", action: .text("Chào"))],
                                  fileTags: false, fileTagRoots: ["/tmp/mau"], hookEnabled: false, modelIdleMinutes: 240)
        let request = EngineAPI.settingsPutRequest(port: 27851, token: "token-mau", patch: patch)
        let body = try #require(request.httpBody)
        let actual = try #require(try JSONSerialization.jsonObject(with: body) as? NSDictionary)
        let fixture = Data(#"""
        {"app_rules":{"com.example.Editor":"custom:note"},"number_format":false,"llm_provider":"local","local_llm_model":null,
         "custom_modes":[{"id":"note","name":"Tin","prompt":"Giữ ý"}],"site_rules":{"example.org":"custom:note"},
         "voice_commands":[{"phrase":"gửi thư","action":{"type":"key","combo":"cmd+enter"}},
                           {"phrase":"lời chào","action":{"type":"text","text":"Chào"}}],
         "file_tags":false,"file_tag_roots":["/tmp/mau"],"hook_enabled":false,"model_idle_minutes":240}
        """#.utf8)
        #expect(actual == (try JSONSerialization.jsonObject(with: fixture) as? NSDictionary))
        #expect(SettingsPatch(numberFormat: false).jsonObject["local_llm_model"] == nil)
        #expect(SettingsPatch(localLlmModel: .some("gguf-mau")).jsonObject["local_llm_model"] as? String == "gguf-mau")
    }

    @Test func retranscriptionSendsNoFileBodyAndRetainsHookErrorForPreview() throws {
        let request = EngineAPI.audioRetranscribeRequest(port: 27851, token: "token-mau", id: "au_example",
                                                         model: "model dong thoi", mode: "custom:note", lang: .english)
        let url = try #require(request.url)
        let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(request.httpMethod == "POST" && url.path == "/v1/audio/au_example/transcribe")
        #expect(request.httpBody == nil)
        #expect(query.contains(URLQueryItem(name: "model", value: "model dong thoi")))
        #expect(query.contains(URLQueryItem(name: "mode", value: "custom:note")))
        #expect(query.contains(URLQueryItem(name: "lang", value: "en")))
        let result = try EngineAPI.parseTranscribe(status: 200, data: Data(#"{"text":"câu mẫu","post":{"hook":{"error":"timeout"}}}"#.utf8)).get()
        #expect(result.hookError == "timeout")
    }

    @Test func localLlmProgressAndModelWarmCannotBeInventedFromIncompleteData() throws {
        let bytes = Data(#"""
        {"models":[{"id":"gguf-mau","title":"Model mẫu","license":"Apache-2.0","size_bytes":123,"estimated_ram_bytes":321,"installed":false}],
         "runtime_installed":true,"running_model":null,"pulling_model":"gguf-mau","pull_progress":{"done":55,"total":123}}
        """#.utf8)
        let status = try EngineAPI.parseLocalLlm(status: 200, data: bytes).get()
        #expect(status.runtimeInstalled && status.runningModel == nil && status.pullingModel == "gguf-mau")
        #expect(status.models.first?.estimatedRamBytes == 321 && status.models.first?.installed == false)
        #expect(status.pullProgress?.done == 55 && status.pullProgress?.total == 123)
        guard case .failure(.badResponse) = EngineAPI.parseModelWarm(status: 200, data: Data(#"{"ok":true}"#.utf8)) else {
            Issue.record("Không được coi phản hồi thiếu load_ms là đã nạp"); return
        }
        let warmed = try EngineAPI.parseModelWarm(status: 200, data: Data(#"{"ok":true,"load_ms":73}"#.utf8)).get()
        #expect(warmed.loadMs == 73)
    }

    @Test func duplicateChordsReportAllParticipantsInEachEnabledGroup() {
        let draw = HotkeyChord.talkDrawDefault, record = HotkeyChord.screenRecordDefault
        let shiftedDraw = HotkeyChord(command: true, control: true, shift: true, keyCode: draw.keyCode)
        let conflicts = SettingsHotkeys.conflicts([("Vẽ", draw), ("Ghi", record), ("Tắt", nil),
                                                   ("Đọc", draw), ("Chụp", record), ("Lặp", draw), ("Shift", shiftedDraw)])
        #expect(conflicts == [["Vẽ", "Đọc", "Lặp"], ["Ghi", "Chụp"]])
    }
}

@Suite struct UrlAndUpdateTests {
    @Test(arguments: ["start", "stop", "toggle", "cancel", "screenshot", "draw", "record", "meeting", "read", "note"])
    func canonicalCommandResolves(_ command: String) throws {
        let url = try #require(URL(string: "vflow://\(command)"))
        #expect(UrlCommand(url: url)?.rawValue == command)
    }

    @Test(arguments: ["https://start", "vflow://unknown", "vflow://start/", "vflow://start?text=x", "vflow://start#x",
                      "vflow://user@start", "vflow://start:10", "vflow://%73tart", "vflow:///start", "vflow://read/start"])
    func unexpectedAddressCannotStartACommand(_ address: String) throws {
        let url = try #require(URL(string: address))
        #expect(UrlCommand(url: url) == nil)
    }

    @Test func semverSortsNumericIdentifiersAndIgnoresBuildMetadata() throws {
        let pre2 = try #require(UpdateVersion("v1.10.0-beta.2"))
        let pre11 = try #require(UpdateVersion("1.10.0-beta.11"))
        let final = try #require(UpdateVersion("1.10.0+abc"))
        let otherBuild = try #require(UpdateVersion("1.10.0+def.000"))
        let older = try #require(UpdateVersion("1.9.99"))
        #expect(older < pre2 && pre2 < pre11 && pre11 < final)
        #expect(final == otherBuild && !(final < otherBuild))
    }

    @Test(arguments: ["1.2", "1.02.3", "1.0.0-01", "1.0.0+", "1.0.0-", "1.0.0-x..y", "1.０.0", "1.0.0\n"])
    func invalidTagDoesNotCompareAsARelease(_ tag: String) {
        #expect(UpdateVersion(tag) == nil)
    }

    @Test func checksumIsBoundToExactFileName() {
        let digest = String(repeating: "a", count: 64)
        let filename = "vflow-1.0.0-macos-arm64.zip"
        #expect(UpdateChecksum.parse(Data("\(digest)  \(filename)\n".utf8), filename: filename) == digest)
        #expect(UpdateChecksum.parse(Data("\(digest)  other.zip\n".utf8), filename: filename) == nil)
        #expect(UpdateChecksum.parse(Data("\(digest)  \(filename)\n\(digest)  other.zip\n".utf8), filename: filename) == nil)
    }
}

@Suite struct LibraryImportTests {
    @Test func wisprCSVGroupsVariationsAndDoesNotOverwriteExistingTerm() throws {
        let csv = Data("\u{feff}Mẫu\r\nMẪU\r\ncách gõ,\"Đích, chữ\"\r\n\"cách \"\"đọc\"\"\",\"Đích, chữ\"\r\nDữ liệu,đã có\r\n,,\r\n\"dòng hỏng".utf8)
        let incoming = try LibraryImport.parse(csv, fileExtension: "CSV", source: .wisprFlow)
        let preview = incoming.additions(dictionary: [.init(term: "Đã có", spoken: ["từ cũ"])], snippets: [])
        #expect(preview.dictionary == [.init(term: "Mẫu", spoken: ["Mẫu"]),
                                       .init(term: "Đích, chữ", spoken: ["cách gõ", "cách \"đọc\""], kind: "replace")])
        #expect(preview.skippedDuplicates == 2 && preview.skippedInvalid == 2)
    }

    @Test func snippetPreviewUsesEngineNormalizationAndDoesNotImportSettings() throws {
        let data = Data(#"""
        {"snippets":[{"trigger":"Lời chào","text":"Không ghi đè"},{"trigger":"Tạm biệt","text":"Hẹn gặp lại"},
                     {"trigger":"tam biêt","text":"Thứ hai"}],"settings":{"hook_enabled":true},"history":["bỏ"]}
        """#.utf8)
        let preview = try LibraryImport.parse(data, fileExtension: "json", source: .generic)
            .additions(dictionary: [], snippets: [.init(trigger: "lơi chao", text: "Cũ")])
        #expect(preview.snippets == [.init(trigger: "Tạm biệt", text: "Hẹn gặp lại")])
        #expect(preview.skippedDuplicates == 2)
        let packet = try #require(try JSONSerialization.jsonObject(with: preview.mergePackage()) as? [String: Any])
        #expect(Set(packet.keys) == ["format", "version", "snippets"])
    }

    @Test func vendorFormatsDoNotGuessOtherSchemas() throws {
        let wispr = Data(#"[{"name":"chữ ký","text":"Trân trọng"},{"name":"Thiếu nội dung"}]"#.utf8)
        let w = try LibraryImport.parse(wispr, fileExtension: "json", source: .wisprFlow)
        #expect(w.snippets == [.init(trigger: "chữ ký", text: "Trân trọng")] && w.skippedInvalid == 1)
        let superwhisper = Data(#"{"vocabulary":["Từ mẫu"],"replacements":[{"original":"đọc nhầm","with":"Đọc đúng"}]}"#.utf8)
        let s = try LibraryImport.parse(superwhisper, fileExtension: "json", source: .superwhisper)
        #expect(s.dictionary.map(\.spoken) == [["Từ mẫu"], ["đọc nhầm"]])
        let csv = Data("word,replacement,pronunciation\nCụm mẫu,,\"mẫu một, mẫu hai\"\ntrước,sau,".utf8)
        let fromCSV = try LibraryImport.parse(csv, fileExtension: "csv", source: .superwhisper)
        #expect(fromCSV.dictionary.map(\.spoken) == [["mẫu một", "mẫu hai"], ["trước"]])
        #expect(throws: LibraryImport.ParseError.self) {
            try LibraryImport.parse(wispr, fileExtension: "json", source: .superwhisper)
        }
    }
}
