import Foundation
import Testing
@testable import VFlowCore

@Suite struct FileConversionTests {
    private func urls(_ names: String...) -> [URL] { names.map { URL(fileURLWithPath: "/tmp/\($0)") } }
    private let bare = ConversionCapabilities()
    private let full = ConversionCapabilities(encoders: ["libmp3lame", "libopus", "libvpx-vp9", "libwebp", "libx264"], writesAVIF: true)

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
