import Foundation
import Testing
import VFlowCore
@testable import VFlow

@Suite struct GuideTests {
    private let topics = GuideContent.topics(GuideKeys())

    private func text(_ topic: GuideTopic) -> String { String(describing: topic) }

    @Test func everySidebarItemHasItsOwnTopicSoTheHelpButtonNeverLandsOnNothing() {
        let ids = topics.map(\.id)
        #expect(Set(ids).count == ids.count)
        for tab in MainTab.allCases where tab != .guide {
            #expect(GuideContent.topicID(for: tab).map(ids.contains) == true, "\(tab.title) chưa có bài hướng dẫn")
        }
    }

    @Test func topicsFollowChangedAndDisabledShortcuts() throws {
        var keys = GuideKeys()
        keys.hold = "⌃ phải"
        keys.record = nil
        keys.controlTranslates = false
        let changed = GuideContent.topics(keys)
        #expect(!changed.contains { text($0).contains("⌥ trái") }, "đã đổi phím nói mà bài vẫn nói phím cũ")
        let record = try #require(changed.first { $0.id == "quay" })
        #expect(!text(record).contains("⌃⌘E"))
        #expect(text(record).contains("Bật phím tắt"))
        #expect(!text(try #require(changed.first { $0.id == "phim-tat" })).contains("⌃ trái"))
    }

    @Test func searchIgnoresAccentsAndPutsTitleMatchesFirst() {
        #expect(GuideSearch.hits("tu dien", in: topics).first?.topic.id == "tu-dien")
        #expect(GuideSearch.hits("QUAY MÀN HÌNH", in: topics).first?.topic.id == "quay")
        #expect(GuideSearch.hits("đoi tep", in: topics).first?.topic.id == "doi-tep")
        #expect(GuideSearch.hits("ffmpeg", in: topics).first?.excerpt.contains("ffmpeg") == true)
        #expect(GuideSearch.hits("   ", in: topics).isEmpty)
        #expect(GuideSearch.hits("phím tắt khôngcóđâu", in: topics).isEmpty)
    }

    @Test func everyLineIsValidInlineMarkdown() throws {
        for topic in topics {
            for section in topic.sections {
                let lines: [String] = switch section.body {
                case .steps(let lines), .points(let lines): lines
                case .note(let text): [text]
                case .pairs, .code: []
                }
                for line in lines {
                    let shown = String(try AttributedString(markdown: line, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)).characters)
                    #expect(!shown.contains("**") && !shown.contains("`"), "còn dấu markdown trong bài \(topic.id): \(line)")
                }
            }
        }
    }
}
