import Foundation
import Testing
@testable import VFlowCore

@Suite struct FileConversionTests {
    private func urls(_ names: String...) -> [URL] { names.map { URL(fileURLWithPath: "/tmp/\($0)") } }
    private let bare = ConversionCapabilities()
    private let full = ConversionCapabilities(encoders: ["libmp3lame", "libopus", "libvpx-vp9", "libx264"], writesAVIF: true, writesWebP: true, translates: true)

    @Test func wheelNeverOffersWhatThisMacCannotProduce() {
        #expect(ConvertTarget.available(for: urls("a.HEIC"), capabilities: bare) == [.jpg, .png, .tiff, .gif, .bmp, .pdf])
        #expect(ConvertTarget.available(for: urls("a.heic"), capabilities: full).contains(.webp))
        #expect(!ConvertTarget.available(for: urls("a.mov"), capabilities: bare).contains(.mp3))
        #expect(ConvertTarget.available(for: urls("a.mkv"), capabilities: bare).isEmpty, "không có ffmpeg thì không đọc được MKV")
        #expect(ConvertTarget.available(for: urls("a.mkv"), capabilities: full).contains(.mp4))
        #expect(FileTool.available(for: urls("a.mkv"), capabilities: bare) == [.zip])
    }

    @Test func mixedSelectionOffersOnlyCommonChoices() {
        #expect(ConvertTarget.available(for: urls("a.png", "b.jpg"), capabilities: bare).contains(.jpg), "còn một tệp chưa phải JPG")
        #expect(!ConvertTarget.available(for: urls("a.jpg", "b.JPEG"), capabilities: bare).contains(.jpg))
        #expect(ConvertTarget.available(for: urls("a.png", "b.mp3"), capabilities: full) == [.zip])
        #expect(FileTool.available(for: urls("a.png", "b.mp3"), capabilities: full).contains(.compress))
        #expect(!FileTool.available(for: urls("a.pdf"), capabilities: bare).contains(.mergePDF))
        #expect(FileTool.available(for: urls("a.pdf", "b.pdf"), capabilities: bare).contains(.mergePDF))
        #expect(ConvertTarget.available(for: urls("a.tar.gz"), capabilities: bare) == [.zip])
    }

    @Test func toolsThatNeedOneFileOrATranslatorStayHidden() {
        let video = FileTool.available(for: urls("a.mp4"), capabilities: bare)
        #expect(video.contains(.trim) && video.contains(.subtitle) && !video.contains(.subtitleEnglish), "chưa có bộ dịch")
        #expect(!FileTool.available(for: urls("a.mp4", "b.mp4"), capabilities: full).contains(.trim))
        #expect(!FileTool.available(for: urls("a.png", "b.png"), capabilities: full).contains(.edit))
        #expect(FileTool.available(for: urls("a.srt", "a.mp4"), capabilities: bare) == [.subtitle, .zip])
        #expect(FileTool.available(for: urls("a.mkv", "a.srt"), capabilities: bare) == [.zip])
    }

    @Test func recipeOnlyFitsFilesEveryStepCanHandle() throws {
        let web = FileRecipe(name: "web", steps: [.fit(edge: 1600), .tool(.stripMetadata), .convert(.webp)])
        #expect(web.accepts(urls("a.heic", "b.webp"), capabilities: full))
        #expect(!web.accepts(urls("a.heic"), capabilities: bare), "máy không ghi được WebP")
        #expect(!web.accepts(urls("a.mp4"), capabilities: full))
        #expect(FileRecipe(name: "", steps: [.tool(.snapshot), .convert(.jpg)]).accepts(urls("a.mp4"), capabilities: bare), "bước sau nhận ảnh do bước trước tạo ra")
        #expect(!FileRecipe(name: "", steps: [.convert(.txt), .tool(.compress)]).accepts(urls("a.pdf"), capabilities: full))
        #expect(!FileRecipe(.convert(.jpg)).accepts(urls("a.jpeg"), capabilities: full))
        #expect(!FileRecipe(name: "", steps: []).accepts(urls("a.png"), capabilities: full))
        var preferences = FileConvertPreferences()
        preferences.recipes = [web]
        #expect(try JSONDecoder().decode(FileConvertPreferences.self, from: JSONEncoder().encode(preferences)) == preferences)
    }

    @Test func stepsAreReadFromTextStrictly() {
        for step in [FileOperation.convert(.targz), .tool(.removeBackground), .fit(edge: 1600), .limit(megabytes: 25), .trim(start: 1.5, end: 10)] {
            #expect(FileOperation(spec: step.spec) == step)
        }
        #expect(FileOperation(spec: "to:JPEG") == .convert(.jpg))
        for bad in ["", "to:", "to:exe", "webp", "tool:edit", "tool:fit", "tool:trim", "edge:0", "edge:-5", "mb:x", "trim:10-1", "trim:5", "trim:-1-3", "trim:nan-3"] {
            #expect(FileOperation(spec: bad) == nil, "\(bad)")
        }
    }

    @Test func longSubtitlesSplitWithoutLosingWordsOrTime() {
        let text = (1...40).map { "từ\($0)" }.joined(separator: " ")
        let parts = SubtitleText.split([TranscriptCue(startMs: 1_000, endMs: 9_000, text: text)], maxCharacters: 44)
        #expect(parts.allSatisfy { $0.text.count <= 44 && $0.startMs < $0.endMs })
        #expect(parts.map(\.text).joined(separator: " ") == text)
        #expect(parts.first?.startMs == 1_000 && parts.last?.endMs == 9_000)
        #expect(zip(parts, parts.dropFirst()).allSatisfy { $0.endMs == $1.startMs })
        let chinese = String(repeating: "你好世界", count: 30)
        let cut = SubtitleText.split([TranscriptCue(startMs: 0, endMs: 5_000, text: chinese)], maxCharacters: 44)
        #expect(cut.map(\.text).joined() == chinese && cut.allSatisfy { $0.text.count <= 44 })
        let sentence = "Hôm nay tôi thử gắn phụ đề, còn phần này là câu thứ hai cho đủ dài."
        #expect(SubtitleText.split([TranscriptCue(startMs: 0, endMs: 5_000, text: sentence)], maxCharacters: 44).first?.text == "Hôm nay tôi thử gắn phụ đề,")
        #expect(SubtitleText.split([TranscriptCue(startMs: 0, endMs: 1, text: " \n ")], maxCharacters: 44).isEmpty)
    }

    @Test func wheelPicksTheSliceUnderThePointer() {
        let wheel = WheelGeometry(count: 4)
        #expect(wheel.index(dx: 0, dy: 100) == 0)
        #expect(wheel.index(dx: 100, dy: 0) == 1)
        #expect(wheel.index(dx: 0, dy: -100) == 2)
        #expect(wheel.index(dx: -100, dy: 0) == 3)
        #expect(wheel.index(dx: -20, dy: 100) == 0, "ô trên cùng nằm cả hai phía của trục đứng")
        #expect(wheel.index(dx: 5, dy: 5) == nil, "lõi giữa là huỷ")
        #expect(wheel.index(dx: 0, dy: 400) == nil)
        #expect(WheelGeometry(count: 0).index(dx: 0, dy: 100) == nil)
        #expect(WheelGeometry(count: 1).index(dx: 0, dy: -100) == 0)
    }

    @Test func outputNeverOverwritesAnExistingFile() {
        let directory = URL(fileURLWithPath: "/tmp/x")
        let taken: Set<String> = ["a.png", "a 2.png"]
        #expect(OutputName.available(in: directory, base: "a", ext: "png") { taken.contains($0.lastPathComponent) }.lastPathComponent == "a 3.png")
        #expect(OutputName.available(in: directory, base: "thư mục", ext: "") { _ in false }.lastPathComponent == "thư mục")
        #expect(OutputName.base(of: URL(fileURLWithPath: "/tmp/gói.tar.gz")) == "gói")
        #expect(OutputName.base(of: URL(fileURLWithPath: "/tmp/v1.2.png")) == "v1.2")
    }

    @Test func subtitlesSurviveBothFormats() {
        let srt = "1\r\n00:00:01,500 --> 00:00:03,000\r\n<i>Xin chào</i>\r\nmọi người\r\n\r\n2\r\n01:00:00,000 --> 01:00:01,000\r\nHết\r\n"
        let cues = SubtitleText.cues(srt)
        #expect(cues.map(\.startMs) == [1_500, 3_600_000])
        #expect(cues.first?.text == "Xin chào\nmọi người")
        #expect(SubtitleText.cues(TranscriptFormat.vtt.render(cues)) == cues)
        #expect(SubtitleText.cues("WEBVTT\n\n00:01.000 --> 00:02.000 align:start\nHi").first?.endMs == 2_000)
    }

    @Test func markdownKeepsStructureAndEscapesHTML() {
        let html = MarkdownHTML.render("# Tiêu đề\n\n- **một** `a*b*`\n- [hai](https://x.vn)\n\n1. ba\n\n| A | B |\n|---|---|\n| 1 | <2> |\n\n```\n<x> **y**\n```")
        #expect(html.contains("<h1>Tiêu đề</h1>"))
        #expect(html.contains("<ul>\n<li><b>một</b> <code>a*b*</code></li>\n<li><a href=\"https://x.vn\">hai</a></li>\n</ul>"))
        #expect(html.contains("<ol>\n<li>ba</li>\n</ol>"))
        #expect(html.contains("<tr><th>A</th><th>B</th></tr><tr><td>1</td><td>&lt;2&gt;</td></tr>"))
        #expect(html.contains("<pre>&lt;x&gt; **y**</pre>"))
    }

    @Test func encoderListIgnoresTheLegend() {
        let output = "Encoders:\n V..... = Video\n ------\n V....D libx264              libx264 H.264\n A....D libmp3lame           MP3\n"
        #expect(ConversionCapabilities.parseEncoders(output) == ["libx264", "libmp3lame"])
    }
}
