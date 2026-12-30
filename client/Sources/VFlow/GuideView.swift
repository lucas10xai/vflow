import AppKit
import SwiftUI
import VFlowCore

/// Mục "Hướng dẫn": trang đầu có ô tìm và danh sách bài theo nhóm; bấm một bài thì bài thay chỗ danh sách.
struct GuideView: View {
    let topics: [GuideTopic]
    @Binding var selection: String?
    let open: (GuideDestination) -> Void
    @State private var query = ""
    @FocusState private var searching: Bool

    var body: some View {
        if let index = topics.firstIndex(where: { $0.id == selection }) {
            GuideArticle(topic: topics[index], previous: index > 0 ? topics[index - 1] : nil,
                         next: index + 1 < topics.count ? topics[index + 1] : nil,
                         show: { selection = $0 }, open: open)
                .id(topics[index].id) // bài mới bắt đầu từ đầu trang
        } else {
            index
        }
    }

    private var index: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.lg) {
                PageHeader(title: "Hướng dẫn", subtitle: "Mọi tính năng của vflow, theo đúng phím tắt bạn đang dùng")
                search
                if query.trimmingCharacters(in: .whitespaces).isEmpty { groups } else { results }
            }
            .padding(.bottom, Theme.Spacing.xl)
            .padding(.trailing, Theme.Spacing.sm) // thanh cuộn luôn hiện không chạm mép thẻ
        }
        .defaultScrollAnchor(.top)
    }

    private var search: some View {
        HStack(spacing: Theme.Spacing.sm) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("Tìm trong hướng dẫn, ví dụ: phụ đề, webp, micro", text: $query)
                .textFieldStyle(.plain)
                .focused($searching)
                .onSubmit { if let first = GuideSearch.hits(query, in: topics).first { selection = first.topic.id } }
            if !query.isEmpty {
                Button { query = ""; searching = true } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Xoá ô tìm")
            }
        }
        .padding(.horizontal, Theme.Spacing.md)
        .frame(height: 34)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color(nsColor: .separatorColor)))
    }

    private var groups: some View {
        let names = topics.reduce(into: [String]()) { if !$0.contains($1.group) { $0.append($1.group) } }
        return ForEach(names, id: \.self) { name in
            VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                SectionTitle(text: name)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: Theme.Spacing.sm, alignment: .top)],
                          spacing: Theme.Spacing.sm) {
                    ForEach(topics.filter { $0.group == name }) { topic in
                        GuideRow(topic: topic, text: topic.summary) { selection = topic.id }
                    }
                }
            }
        }
    }

    @ViewBuilder private var results: some View {
        let hits = GuideSearch.hits(query, in: topics)
        if hits.isEmpty {
            ContentUnavailableView("Không có bài nào khớp", systemImage: "magnifyingglass",
                                   description: Text("Thử từ ngắn hơn, có dấu hay không dấu đều được."))
                .frame(maxWidth: .infinity)
        } else {
            VStack(spacing: Theme.Spacing.sm) {
                ForEach(hits, id: \.topic.id) { hit in GuideRow(topic: hit.topic, text: hit.excerpt) { selection = hit.topic.id } }
            }
        }
    }
}

private struct GuideRow: View {
    let topic: GuideTopic
    let text: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: Theme.Spacing.md) {
                Image(systemName: topic.symbol).font(.system(size: 15)).foregroundStyle(Theme.accentText).frame(width: 22, height: 20)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(topic.title).font(.callout.weight(.semibold))
                    Text(text).font(.footnote).foregroundStyle(.secondary).lineLimit(2, reservesSpace: true)
                }
                Spacer(minLength: 0)
            }
            .padding(Theme.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(hovering ? Theme.selection : Theme.surface, in: shape)
            .overlay(shape.strokeBorder(Color(nsColor: .separatorColor).opacity(0.6)))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 10, style: .continuous) }
}

private struct GuideArticle: View {
    let topic: GuideTopic
    let previous: GuideTopic?
    let next: GuideTopic?
    let show: (String?) -> Void
    let open: (GuideDestination) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            Button { show(nil) } label: { Label("Hướng dẫn", systemImage: "chevron.left") }
                .keyboardShortcut("[", modifiers: .command)
                .help("Quay lại danh sách bài (⌘[)")
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Spacing.lg) {
                    PageHeader(title: topic.title, subtitle: topic.summary) {
                        if let destination = GuideContent.destination(for: topic.id) {
                            Button(destination.actionTitle) { open(destination) }.buttonStyle(.borderedProminent)
                        }
                    }
                    ForEach(topic.sections.indices, id: \.self) { GuideSection(section: topic.sections[$0]) }
                    HStack {
                        if let previous { Button { show(previous.id) } label: { Label(previous.title, systemImage: "arrow.left") } }
                        Spacer()
                        if let next {
                            Button { show(next.id) } label: {
                                HStack(spacing: 6) {
                                    Text(next.title)
                                    Image(systemName: "arrow.right").accessibilityHidden(true)
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: 720, alignment: .leading)
                .padding(.bottom, Theme.Spacing.xl)
                .padding(.trailing, Theme.Spacing.sm)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .defaultScrollAnchor(.top)
        }
    }
}

private extension GuideDestination {
    var actionTitle: String {
        switch self {
        case .tab(let tab): "Mở \(tab.title)"
        case .settings(let pane): "Cài đặt › \(pane.title)"
        case .calibration: "Hiệu chỉnh theo giọng"
        case .moduleItem: "Mở mục này"
        }
    }
}

private struct GuideSection: View {
    let section: GuideTopic.Section

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            if let title = section.title { Text(title).font(.headline).accessibilityAddTraits(.isHeader) }
            switch section.body {
            case .steps(let lines): rows(lines) { Text("\($0 + 1)").font(.callout.weight(.semibold).monospacedDigit()).foregroundStyle(Theme.accentText) }
            case .points(let lines): rows(lines) { _ in Text("•").foregroundStyle(.secondary) }
            case .pairs(let pairs): GuidePairs(pairs: pairs)
            case .note(let text):
                Label { Self.markdown(text).fixedSize(horizontal: false, vertical: true) } icon: {
                    Image(systemName: "info.circle").foregroundStyle(.secondary)
                }
                .cardBackground()
            case .code(let command): GuideCommand(command: command)
            }
        }
        .textSelection(.enabled)
    }

    private func rows(_ lines: [String], @ViewBuilder marker: @escaping (Int) -> some View) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            ForEach(lines.indices, id: \.self) { index in
                HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.sm) {
                    marker(index).frame(width: 18, alignment: .trailing)
                    Self.markdown(lines[index]).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    static func markdown(_ text: String) -> Text {
        Text((try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text))
    }
}

private struct GuidePairs: View {
    let pairs: [GuideTopic.Pair]

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: Theme.Spacing.lg, verticalSpacing: Theme.Spacing.sm) {
            ForEach(pairs.indices, id: \.self) { index in
                if index > 0 { Divider() }
                GridRow {
                    Text(pairs[index].label).fontWeight(.medium).frame(maxWidth: 260, alignment: .leading)
                    Text(pairs[index].text).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .cardBackground()
    }
}

private struct GuideCommand: View {
    let command: String
    @State private var copied = false

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Spacing.md) {
            Text(command).font(.callout.monospaced()).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(copied ? "Đã chép" : "Chép") {
                NSPasteboard.general.clearContents()
                copied = NSPasteboard.general.setString(command, forType: .string)
            }
        }
        .cardBackground()
    }
}
