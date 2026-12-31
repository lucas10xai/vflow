import Foundation
import VFlowCore

/// Phím đang dùng thật, để bài hướng dẫn không nói phím mặc định khi người dùng đã đổi.
struct GuideKeys: Equatable {
    var hold = "⌥ trái"
    var command = "⌥ phải"
    var controlTranslates = true
    var reinsert = "⌥⌘V"
    /// `nil`: phím tắt đang tắt.
    var screenshot: String? = "⌃⌘A"
    var screenshotRepeat: String? = "⌃⌘R"
    var record: String? = "⌃⌘E"
    var draw: String? = "⌃⌘X"
    var read: String? = "⌃⌘S"
    var note: String? = "⌃⌘N"
    /// Thư mục engine trong app, để in lệnh chạy được ngay.
    var engine = "/Applications/VFlow.app/Contents/Resources/engine"
}

extension GuideKeys {
    @MainActor init(_ app: AppController) {
        let config = app.hotkeyConfig
        hold = config.holdKey.title
        command = config.commandKey.title
        controlTranslates = config.controlTranslates
        reinsert = SettingsHotkeys.label(for: app.reinsertChord)
        screenshot = app.screenshotEnabled ? SettingsHotkeys.label(for: app.screenshotChord) : nil
        screenshotRepeat = app.screenshotEnabled ? SettingsHotkeys.label(for: app.screenshotRepeatChord) : nil
        record = app.screenRecordEnabled ? SettingsHotkeys.label(for: app.screenRecordChord) : nil
        draw = app.talkDrawEnabled ? SettingsHotkeys.label(for: app.talkDrawChord) : nil
        read = app.readAloudEnabled ? SettingsHotkeys.label(for: app.readAloudChord) : nil
        note = app.quickNoteEnabled ? SettingsHotkeys.label(for: app.quickNoteChord) : nil
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("engine").path, FileManager.default.fileExists(atPath: bundled) {
            engine = bundled
        }
    }
}

enum GuideDestination: Equatable {
    case tab(MainTab), settings(SettingsCategory), calibration, moduleItem(String)
}

enum GuideContent {
    static let start = "bat-dau"
    static let modulePrefix = "hop:"

    /// Bài của một mục thanh bên; `nil` chỉ với chính mục Hướng dẫn.
    static func topicID(for tab: MainTab) -> String? {
        switch tab {
        case .overview: start
        case .stats: "thong-ke"
        case .history: "lich-su"
        case .screenshot: "chup"
        case .record: "quay"
        case .dictionary: "tu-dien"
        case .snippets: "snippet"
        case .files: "tep-am-thanh"
        case .convert: "doi-tep"
        case .meetings: "hop"
        case .system: "tai-nguyen"
        case .settings: "cai-dat"
        case .guide: nil
        }
    }

    static func destination(for id: String) -> GuideDestination? {
        if id.hasPrefix(modulePrefix) { return .moduleItem(String(id.dropFirst(modulePrefix.count))) }
        if let tab = MainTab.allCases.first(where: { topicID(for: $0) == id }) { return .tab(tab) }
        return switch id {
        case "phim-tat", "noi", "dau-cau", "ra-lenh", "ve-noi", "doc-to": .settings(.voice)
        case "che-do", "ghi-nhanh": .settings(.apps)
        case "dich": .tab(.overview)
        case "giong": .calibration
        case "rieng-tu": .settings(.data)
        case "llm": .settings(.advanced)
        default: nil
        }
    }

    static func topics(_ k: GuideKeys) -> [GuideTopic] { basics(k) + dictation(k) + tools(k) + data() + advanced(k) }

    private static func press(_ key: String?) -> String {
        key.map { "Bấm **\($0)**" } ?? "Bật phím tắt ở **Cài đặt › Giọng nói**"
    }

    // MARK: Bắt đầu

    private static func basics(_ k: GuideKeys) -> [GuideTopic] {
        let group = "Bắt đầu"
        return [
            GuideTopic(id: start, group: group, title: "Bắt đầu trong 3 phút", symbol: "flag",
                       summary: "Cấp quyền, nói câu đầu tiên và biết chỗ tìm mọi thứ.", sections: [
                .init("Chuẩn bị một lần", .steps([
                    "Mở **Tổng quan**. Thẻ trên cùng cho biết còn thiếu quyền nào; bấm **Cấp quyền…** rồi bật **vflow** trong Cài đặt hệ thống.",
                    "Cần ba quyền: **Micro** để nghe, **Theo dõi đầu vào** để nhận phím nói, **Trợ năng** để dán chữ vào ô đang gõ.",
                    "Lần đầu mở, vflow xin tải model nhận dạng. Tải xong là dùng được khi không có mạng.",
                ])),
                .init("Nói câu đầu tiên", .steps([
                    "Bấm vào ô muốn gõ, ở bất kỳ ứng dụng nào.",
                    "Giữ **\(k.hold)**, nói, rồi nhả phím.",
                    "Chữ hiện vào đúng ô đó. Nội dung bạn đã sao chép trước đó vẫn còn nguyên.",
                ])),
                .init("Nên làm tiếp", .points([
                    "vflow hay nghe sai một từ: dạy nó ở **Từ điển**.",
                    "Hay gõ lại một đoạn dài: lưu vào **Snippets** rồi gọi bằng một cụm ngắn.",
                    "Muốn vflow tự mở mỗi sáng: **Cài đặt › Chung › Bật khi đăng nhập**.",
                    "Đang ở mục nào mà cần hỏi: bấm nút **?** ở góc trên bên phải, hoặc **⌘/**, để mở đúng bài của mục đó.",
                ])),
                .init(nil, .note("Đóng cửa sổ không tắt vflow, phím nói vẫn hoạt động. Muốn tắt hẳn thì bấm **⌘Q**.")),
            ]),
            GuideTopic(id: "phim-tat", group: group, title: "Bảng phím tắt", symbol: "keyboard",
                       summary: "Các phím đang dùng trên máy này. Đổi ở Cài đặt › Giọng nói.", sections: [
                .init("Khi nói", .pairs([
                    .init("Giữ \(k.hold)", "Nói, nhả phím là chèn chữ"),
                    .init("Đúp \(k.hold)", "Ghi rảnh tay, bấm một lần nữa để xong"),
                    .init("Esc", "Huỷ câu đang nói"),
                    .init("Giữ \(k.hold) + \(k.command)", "Ra lệnh sửa hoặc soạn chữ"),
                    .init("Giữ \(k.hold) + ⇧ trái", "Dịch riêng câu này"),
                ] + (k.controlTranslates ? [.init("Giữ \(k.hold) + ⌃ trái", "Dịch riêng câu này sang tiếng Trung")] : [])
                  + [.init(k.reinsert, "Chèn lại câu vừa rồi")])),
                .init("Công cụ, dùng ở mọi nơi", .pairs([
                    .init(k.screenshot ?? "Đang tắt", "Chụp màn hình"),
                    .init(k.screenshotRepeat ?? "Đang tắt", "Chụp lại vùng vừa chụp"),
                    .init(k.record ?? "Đang tắt", "Quay màn hình"),
                    .init(k.draw ?? "Đang tắt", "Vẽ và nói"),
                    .init(k.read ?? "Đang tắt", "Đọc to đoạn đang chọn"),
                    .init(k.note ?? "Đang tắt", "Ghi nhanh vào Obsidian"),
                    .init("Đang kéo tệp, chạm ⇧", "Mở vòng đổi tệp (khi đã bật)"),
                ])),
                .init("Trong cửa sổ vflow", .pairs(MainTab.allCases.map {
                    .init("⌘\(String($0.shortcutKey).uppercased())", $0.title)
                })),
            ]),
        ]
    }

    // MARK: Nói ra chữ

    private static func dictation(_ k: GuideKeys) -> [GuideTopic] {
        let group = "Nói ra chữ"
        return [
            GuideTopic(id: "noi", group: group, title: "Nói để gõ", symbol: "mic",
                       summary: "Giữ phím để nói, ghi rảnh tay, huỷ, lấy lại câu đã huỷ.", sections: [
                .init("Hai cách nói", .points([
                    "**Giữ phím:** giữ \(k.hold), nói, nhả. Hợp với câu ngắn.",
                    "**Rảnh tay:** đúp \(k.hold) rồi bỏ tay ra. Nói xong bấm \(k.hold) một lần. Hợp với đoạn dài.",
                    "Muốn tự dừng khi ngừng nói lúc rảnh tay: đặt số giây ở **Cài đặt › Giọng nói › Tự dừng khi im lặng**.",
                ])),
                .init("Lỡ tay", .points([
                    "**Esc** huỷ câu đang nói. Bấm phím khác hoặc bấm chuột lúc đang giữ phím nói cũng huỷ.",
                    "Huỷ nhầm: chạm nhanh \(k.hold) trong 8 giây để lấy lại.",
                    "Chèn nhầm chỗ: bấm vào đúng ô rồi bấm **\(k.reinsert)** để chèn lại câu vừa rồi.",
                    "Báo lỗi giữa chừng: biểu tượng thanh menu › **Thử lại lần cuối**, không cần nói lại.",
                ])),
                .init("Mẹo", .points([
                    "Nói **“nhấn enter”** ở cuối câu để vflow gửi luôn phím Return.",
                    "Chữ mờ chạy lúc đang nói chỉ để xem trước, câu cuối cùng mới là chữ được chèn.",
                    "Ở chỗ cần yên tĩnh, bật **Chế độ nói nhỏ** trong Cài đặt › Giọng nói.",
                    "Ứng dụng nào không nhận chữ dán thì thêm vào **Cài đặt › Chung › Chèn văn bản** để vflow gõ trực tiếp.",
                ])),
            ]),
            GuideTopic(id: "che-do", group: group, title: "Chế độ viết", symbol: "slider.horizontal.3",
                       summary: "Cùng một câu nói, chọn kiểu chữ chèn ra cho hợp từng ứng dụng.", sections: [
                .init("Chọn chế độ", .points([
                    "Chọn ở **Tổng quan** hoặc menu trên thanh menu. Mặc định là **Tự động**, vflow chọn theo ứng dụng đang gõ.",
                ])),
                .init("Các chế độ", .pairs([
                    .init("Thường", "Đúng lời nói, cộng từ điển của bạn"),
                    .init("Làm sạch", "Bỏ “ừm, à”, sửa dấu câu cơ bản"),
                    .init("Lập trình", "Hiểu “gạch dưới”, “camel case”, tên tệp, ký hiệu"),
                    .init("Gọn", "Viết gọn lại, thêm dấu câu. Cần LLM"),
                    .init("Thư", "Viết thành thư chỉn chu. Cần LLM"),
                    .init("Giao việc cho agent", "Biến lời nói lan man thành yêu cầu rõ ràng. Cần LLM"),
                    .init("Dịch", "Nói tiếng Việt, chèn ra ngôn ngữ khác. Cần LLM"),
                ])),
                .init("Đặt riêng cho từng nơi", .points([
                    "**Cài đặt › Ứng dụng › Luật theo ứng dụng:** ứng dụng nào luôn dùng chế độ nào.",
                    "**Luật theo website:** đặt theo tên miền, ưu tiên hơn luật ứng dụng.",
                    "**Chế độ tự tạo:** viết chỉ dẫn của riêng bạn, ví dụ “viết như tin nhắn cho khách, xưng em”.",
                    "Các luật chỉ có tác dụng khi đang chọn **Tự động**.",
                ])),
            ]),
            GuideTopic(id: "dau-cau", group: group, title: "Nói dấu câu, số và ký hiệu", symbol: "textformat.123",
                       summary: "Những cụm từ vflow đổi thành dấu, xuống dòng và chữ số.", sections: [
                .init("Dùng ở mọi ứng dụng", .pairs([
                    .init("“xuống dòng”", "Xuống dòng"),
                    .init("“đoạn mới”", "Cách một dòng trống"),
                    .init("“dấu chấm”, “dấu phẩy”", ". và ,"),
                    .init("“chấm hỏi”, “chấm than”", "? và !"),
                    .init("“dấu hai chấm”, “ba chấm”", ": và …"),
                    .init("“mở ngoặc”, “đóng ngoặc”", "( và )"),
                    .init("“hai trăm năm mươi nghìn”", "250.000"),
                ])),
                .init("Chỉ trong Terminal, trình soạn mã, công cụ AI, Slack, Discord, Teams", .pairs([
                    .init("“gạch dưới”", "_"),
                    .init("“gạch chéo”", "/"),
                    .init("“gạch nối gạch nối help”", "--help"),
                    .init("“a còng”", "@"),
                    .init("“hai chấm hai gạch chéo”", "://"),
                    .init("“dấu thăng”, “dấu sao”", "# và *"),
                ])),
                .init(nil, .points([
                    "Tắt riêng từng nhóm ở **Cài đặt › Giọng nói**.",
                    "Đọc tên tệp để ra `@đường/dẫn`: bật **Gắn thẻ tệp khi nói** ở Cài đặt › Ứng dụng và chọn thư mục dự án.",
                ])),
            ]),
            GuideTopic(id: "dich", group: group, title: "Nói tiếng Việt, ra tiếng khác", symbol: "character.bubble",
                       summary: "Dịch một câu, dịch mọi câu, hoặc dịch theo ứng dụng.", sections: [
                .init(nil, .note("Phần dịch cần LLM. Chưa có thì xem bài **Bật các tính năng cần LLM**.")),
                .init("Ba cách", .points([
                    "**Dịch một câu:** giữ \(k.hold), chạm ⇧ trái ngay lúc đầu rồi nói. Ra ngôn ngữ đích đang chọn, mặc định là tiếng Anh."
                        + (k.controlTranslates ? " Chạm ⌃ trái thì ra tiếng Trung." : ""),
                    "**Dịch mọi câu:** chọn chế độ **Dịch** ở Tổng quan, rồi chọn ngôn ngữ đích và mức trang trọng.",
                    "**Theo nơi gõ:** đặt luật cho một ứng dụng hoặc website luôn ra tiếng Anh hay tiếng Trung.",
                ])),
                .init("Dịch chữ có sẵn", .points([
                    "Câu cũ: **Lịch sử**, bấm chuột phải › **Dịch câu này…**",
                    "Chữ trong ảnh: chụp màn hình rồi bấm nút dịch đè lên ảnh.",
                ])),
            ]),
            GuideTopic(id: "ra-lenh", group: group, title: "Ra lệnh và sửa bằng lời", symbol: "wand.and.stars",
                       summary: "Sửa câu vừa nói, sửa đoạn đang chọn, soạn mới, bấm phím bằng giọng.", sections: [
                .init("Sửa câu vừa nói, không cần LLM", .pairs([
                    .init("“đổi thứ sáu thành thứ năm”", "Thay chữ trong câu vừa chèn"),
                    .init("“bỏ câu cuối”", "Xoá câu cuối"),
                    .init("“viết hoa …”", "Viết hoa từ đó"),
                    .init("“xoá câu vừa nói”", "Xoá cả câu"),
                ])),
                .init(nil, .note("Chỉ có tác dụng trong 30 giây sau khi chèn, và khi bạn chưa bấm phím hay chuột nào.")),
                .init("Sửa đoạn đang chọn hoặc soạn mới, cần LLM", .steps([
                    "Bôi đen đoạn cần sửa. Không bôi đen gì thì vflow soạn đoạn mới.",
                    "Giữ **\(k.hold)** rồi bấm thêm **\(k.command)** ngay lúc đầu, giữ cả hai.",
                    "Nói yêu cầu, ví dụ “viết lại lịch sự hơn” hoặc “soạn thư cảm ơn khách”, rồi nhả phím.",
                ])),
                .init("Bấm phím bằng giọng", .points([
                    "**Cài đặt › Giọng nói › Lệnh thoại tự tạo:** gán một cụm từ cho một tổ hợp phím hoặc một đoạn chữ.",
                    "Nói cụm đó ở cuối câu để chạy.",
                ])),
            ]),
            GuideTopic(id: "tu-dien", group: group, title: "Từ điển", symbol: "book.closed",
                       summary: "Dạy vflow viết đúng tên riêng và thuật ngữ bạn hay dùng.", sections: [
                .init("Thêm một từ", .steps([
                    "Mở **Từ điển**, bấm **Thêm**.",
                    "**Thuật ngữ** là chữ muốn ra, ví dụ `deploy`.",
                    "**Cách nói** là những gì vflow hay nghe thành, mỗi dòng một cách, ví dụ “đi plôi”.",
                ])),
                .init("Không biết vflow nghe ra gì?", .steps([
                    "Bấm **Dạy từ bằng giọng…** và gõ từ đúng.",
                    "Ghi 3 đến 5 lần, mỗi lần nói hơi khác nhau.",
                    "Giữ lại các cách nghe đúng ý rồi bấm **Lưu vào từ điển**.",
                ])),
                .init("Để vflow tự gợi ý", .points([
                    "Sửa câu sai trong **Lịch sử**. Sửa cùng một chỗ vài lần thì Từ điển hiện gợi ý để bạn bấm thêm.",
                    "Đang dùng Wispr Flow, Superwhisper hoặc có tệp CSV: nhập ở **Cài đặt › Dữ liệu & Riêng tư**.",
                ])),
            ]),
            GuideTopic(id: "snippet", group: group, title: "Snippets", symbol: "text.badge.plus",
                       summary: "Nói một cụm ngắn, chèn nguyên một đoạn dài.", sections: [
                .init(nil, .steps([
                    "Mở **Snippets**, bấm **Thêm**.",
                    "**Trigger** là cụm bạn sẽ nói, ví dụ “link lịch hẹn”. **Nội dung** là đoạn sẽ chèn, có thể nhiều dòng.",
                    "Nói đúng cụm đó để chèn cả đoạn. Muốn chèn giữa câu thì nói **“chèn link lịch hẹn”**.",
                ])),
                .init("Hay dùng cho", .points(["Địa chỉ, số tài khoản, chữ ký thư.", "Câu trả lời khách hay hỏi.", "Lời nhắc dài cho công cụ AI."])),
                .init(nil, .note("Chọn trigger mà bạn không nói trong câu thường ngày, để tránh chèn nhầm.")),
            ]),
            GuideTopic(id: "giong", group: group, title: "Nhận đúng giọng bạn hơn", symbol: "waveform.badge.magnifyingglass",
                       summary: "Chọn micro, chọn model, hiệu chỉnh theo giọng.", sections: [
                .init("Theo thứ tự nên thử", .steps([
                    "Chọn đúng micro ở **Cài đặt › Chung › Micro**, để gần miệng.",
                    "Thêm các từ hay sai vào **Từ điển**.",
                    "**Cài đặt › Giọng nói › Hiệu chỉnh theo giọng…**: đọc khoảng 30 câu, vflow chấm các model đã tải trên chính giọng bạn rồi đề xuất.",
                    "Bấm **Dùng model này**, và thêm các gợi ý từ điển đi kèm.",
                ])),
                .init("Đổi model", .points([
                    "**Cài đặt › Giọng nói** có danh sách model, dung lượng và giấy phép. Model lớn thường đúng hơn nhưng chậm và tốn bộ nhớ hơn.",
                    "Nói xen nhiều tiếng Anh, hoặc nói ngôn ngữ khác: chọn model đa ngôn ngữ rồi đổi **Ngôn ngữ khi nói**.",
                    "Model mặc định chỉ cho dùng phi thương mại. Cần dùng cho việc kinh doanh thì chọn **TinyASR tiếng Việt**: tự viết hoa, ưu tiên từ trong Từ điển, đổi lại chậm hơn một chút.",
                ])),
            ]),
        ]
    }

    // MARK: Công cụ

    private static func tools(_ k: GuideKeys) -> [GuideTopic] {
        let group = "Công cụ"
        return [
            GuideTopic(id: "chup", group: group, title: "Chụp màn hình", symbol: "camera.viewfinder",
                       summary: "Chụp vùng, cửa sổ hoặc trang dài, rồi chú thích, che, đọc chữ.", sections: [
                .init("Chụp", .steps([
                    "\(press(k.screenshot)).",
                    "Kéo để chọn vùng, hoặc bấm một lần để lấy cả cửa sổ.",
                    "Vẽ chú thích nếu cần, rồi bấm **Enter** để sao chép hoặc **⌘S** để lưu.",
                ])),
                .init("Làm được gì với ảnh", .points([
                    "**Chú thích:** khung, mũi tên, bút, chữ, số bước, làm sáng một vùng. Giữ ⇧ để vẽ thẳng, vuông, tròn.",
                    "**Che:** che kín hoặc mosaic. **Gợi ý che** tự tìm email, số điện thoại, số thẻ, mật khẩu; vẫn nên tự xem lại.",
                    "**Đọc:** chép chữ, bảng, mã QR trong ảnh.",
                    "**Dịch đè** chữ ngay trên ảnh. Cần LLM.",
                    "**Nền đẹp:** thêm lề, bo góc, bóng để đăng bài.",
                    "**Ghim** ảnh nổi trên màn hình, nhấp đúp để đóng.",
                    "**Chụp cuộn** để ghép trang dài thành một ảnh. Cần quyền Trợ năng.",
                    "Lúc chọn vùng, bấm **C** để chép mã màu dưới con trỏ.",
                ])),
                .init("Khi cần chụp menu hoặc chụp lại", .points([
                    "**Hẹn giờ** trong mục Chụp màn hình cho bạn kịp mở menu.",
                    "\(press(k.screenshotRepeat)) để chụp lại đúng vùng vừa rồi.",
                    "Bật **Lưu ảnh chụp vào thư mục riêng** để sau này mở lại và sửa tiếp chú thích.",
                ])),
                .init(nil, .note("Cần quyền **Ghi màn hình**. Cấp xong phải thoát hẳn vflow rồi mở lại.")),
            ]),
            GuideTopic(id: "quay", group: group, title: "Quay màn hình rồi dựng", symbol: "record.circle",
                       summary: "Quay, tự zoom theo cú bấm, thêm nền, webcam, phụ đề, rồi xuất phim.", sections: [
                .init("Quay", .steps([
                    "\(press(k.record)), hoặc mở mục **Quay màn hình** rồi bấm **Quay màn hình…**",
                    "Chọn **Quay rồi dựng**, chọn cả màn hình, một vùng hoặc một cửa sổ.",
                    "Bật webcam, micro, tiếng máy, hiện phím tắt nếu cần rồi bắt đầu.",
                    "Bấm **Dừng và dựng**. Trình dựng tự mở. **Làm lại từ đầu** bỏ bản đang quay vào Thùng rác và quay lại.",
                ])),
                .init("Dựng", .points([
                    "**Zoom** đã được đặt sẵn ở những chỗ bạn bấm chuột. Kéo để dời, kéo hai mép để đổi độ dài, bấm vào để đổi độ phóng.",
                    "**Cắt:** đưa đầu phát tới chỗ cần, bấm **Cắt đôi**, chọn đoạn thừa, bấm **Xoá**. Bấm vào một đoạn để đổi tốc độ.",
                    "**Vùng che** để làm mờ mật khẩu, số tài khoản. **Chữ** để thêm tiêu đề.",
                    "**Khung:** đổi nền, lề, bo góc, và tỉ lệ dọc 9:16 cho video ngắn.",
                    "**Phụ đề:** tạo từ lời nói, sửa tại chỗ, bỏ luôn đoạn phim của một câu.",
                    "Mọi thao tác hoàn tác được. Bản quay gốc không bị sửa.",
                ])),
                .init("Xuất", .points([
                    "Bấm **Xuất…**, chọn MP4 (720p, 1080p, 4K) hoặc GIF.",
                    "Dự án nằm ở `~/Movies/vflow`, mở lại từ mục Quay màn hình để dựng tiếp.",
                    "**Mở video…** để dựng một video có sẵn.",
                ])),
                .init(nil, .note("Chỉ cần tệp ngay thì chọn kiểu quay thẳng ra MP4 hoặc GIF. Hiện phím tắt không bao giờ ghi chữ bạn gõ thường.")),
            ]),
            GuideTopic(id: "ve-noi", group: group, title: "Vẽ và nói", symbol: "pencil.line",
                       summary: "Vừa khoanh lên màn hình vừa nói, ra ảnh đánh số kèm lời nhắc cho AI.", sections: [
                .init(nil, .steps([
                    "\(press(k.draw)).",
                    "Chọn **Bút**, **Khung** hoặc **Mũi tên** và vẽ vào chỗ muốn nói tới.",
                    "Giữ **\(k.hold)** và nói trong lúc vẽ. Mỗi nét có một số, lời nhắc nhắc đúng số đó.",
                    "Bấm **Xem lại…**, sửa lời nhắc nếu cần, rồi dán vào ứng dụng trước đó hoặc **Sao chép ảnh + chữ**.",
                ])),
                .init(nil, .note("vflow không tự bấm Enter, bạn xem lại rồi mới gửi. Cần quyền **Ghi màn hình**.")),
            ]),
            GuideTopic(id: "doi-tep", group: group, title: "Đổi tệp bằng cách kéo", symbol: "arrow.triangle.2.circlepath",
                       summary: "Đổi định dạng, nén, cắt, ghép, gắn phụ đề mà không mở ứng dụng nào.", sections: [
                .init("Cách nhanh", .steps([
                    "Bật **Vòng chọn khi kéo tệp** ở mục **Đổi tệp**. Chỉ làm một lần.",
                    "Kéo một hay nhiều tệp trong Finder, hoặc kéo ảnh từ trình duyệt. Đang kéo thì chạm **⇧**.",
                    "Vòng chọn hiện quanh con trỏ. Thả vào định dạng muốn đổi.",
                    "Tệp mới nằm cạnh tệp gốc, tệp gốc giữ nguyên. Ảnh kéo từ ứng dụng khác thì ra **Downloads**.",
                ])),
                .init("Khi vòng đang mở", .pairs([
                    .init("Chạm ⌘", "Công cụ: nén, thu nhỏ, xoá nền, ghép PDF, cắt đoạn, khung dọc, gắn phụ đề…"),
                    .init("Chạm ⌃", "Thao tác: AirDrop, để tạm, chép đường dẫn, chuyển thư mục…"),
                ])),
                .init("Mẹo", .points([
                    "Không quen kéo: bấm **Chọn tệp…** trong mục Đổi tệp.",
                    "Hay làm cùng một chuỗi việc: tạo **Công thức**, ví dụ “cạnh 1600 px, xoá vị trí chụp, ra WebP”.",
                    "Kéo video cùng một tệp SRT vào **Gắn phụ đề** để dùng đúng phụ đề đó.",
                    "Cài `ffmpeg` để có thêm MP3, WebM, MKV; cài `webp` để ghi WebP: `brew install ffmpeg webp`.",
                ])),
            ]),
            GuideTopic(id: "tep-am-thanh", group: group, title: "Chép lời tệp âm thanh, video", symbol: "waveform",
                       summary: "Thả tệp vào, nhận chữ hoặc phụ đề.", sections: [
                .init(nil, .steps([
                    "Mở **Tệp âm thanh**, kéo tệp vào hoặc bấm **Chọn tệp…** Nhiều tệp thì xếp hàng lần lượt.",
                    "Xong thì sửa chữ ngay trên từng dòng.",
                    "Bấm **Xuất** để lưu thành chữ hoặc phụ đề SRT, VTT.",
                ])),
                .init(nil, .points(["Chạy trên máy, tệp gốc không bị sửa.", "Muốn phụ đề nằm luôn trên hình: dùng **Gắn phụ đề** ở mục Đổi tệp."])),
            ]),
            GuideTopic(id: "hop", group: group, title: "Ghi cuộc họp", symbol: "person.2",
                       summary: "Ghi micro và tiếng máy, chép lời, tách người nói, tóm tắt.", sections: [
                .init(nil, .note("Hãy báo cho người tham gia trước khi ghi.")),
                .init(nil, .steps([
                    "Mở **Cuộc họp**, bấm **Bắt đầu ghi**. Bên kia nói qua Zoom, Meet hay Zalo đều thu được qua tiếng máy.",
                    "Họp xong bấm **Dừng ghi**. vflow chép lời trên máy.",
                    "Đổi tên người nói cho dễ đọc, bấm vào một dòng để nghe lại.",
                    "Bấm **Tóm tắt…** nếu cần. Phần này cần LLM.",
                    "Xuất ra Markdown hoặc SRT.",
                ])),
                .init(nil, .points([
                    "Muốn tách từng người trong tiếng máy: bấm **Tải model tách người nói…** Nhãn là gần đúng, nhất là khi nói chồng nhau.",
                    "Xong việc có thể xoá riêng âm thanh mà vẫn giữ lời chép.",
                ])),
            ]),
            GuideTopic(id: "ghi-nhanh", group: group, title: "Ghi nhanh vào Obsidian", symbol: "square.and.pencil",
                       summary: "Nói một câu, vflow ghi vào nhật ký hôm nay và tạo lời nhắc.", sections: [
                .init(nil, .steps([
                    "Chọn thư mục vault một lần ở **Cài đặt › Ứng dụng › Ghi nhanh vào Obsidian**.",
                    "\(press(k.note)) rồi nói, không cần mở Obsidian.",
                    "Bấm **\(k.hold)** để xong. Câu vào nhật ký ngày kèm giờ.",
                ])),
                .init(nil, .points(["Câu có hẹn giờ, ví dụ “nhắc tôi 3 giờ chiều mai gọi khách”, thì vflow tạo thêm **Lời nhắc** của macOS."])),
            ]),
            GuideTopic(id: "doc-to", group: group, title: "Đọc to", symbol: "speaker.wave.2",
                       summary: "Nghe đoạn đang chọn thay vì đọc bằng mắt.", sections: [
                .init(nil, .steps(["Bôi đen đoạn cần nghe.", "\(press(k.read)). Bấm lần nữa để dừng."])),
                .init(nil, .points(["Chưa có giọng tiếng Việt: tải ở **Cài đặt hệ thống › Trợ năng › Nội dung được đọc › Giọng nói hệ thống › Quản lý giọng nói**."])),
            ]),
            GuideTopic(id: "tai-nguyen", group: group, title: "Tài nguyên máy", symbol: "waveform.path.ecg",
                       summary: "Xem CPU, bộ nhớ, mạng, ổ đĩa, pin; nuôi một chú dê trên thanh menu.", sections: [
                .init(nil, .points([
                    "Mục **Tài nguyên máy** cập nhật mỗi 2 giây, có đồ thị 2 phút gần nhất.",
                    "Bật **Dê chạy trên thanh menu**: máy càng bận, dê chạy càng nhanh. Bấm vào dê để xem số liệu.",
                    "Muốn hiện % CPU hoặc bộ nhớ cạnh dê: chọn ở **Số bên cạnh dê**.",
                ])),
            ]),
        ]
    }

    // MARK: Dữ liệu của bạn

    private static func data() -> [GuideTopic] {
        let group = "Dữ liệu của bạn"
        return [
            GuideTopic(id: "lich-su", group: group, title: "Lịch sử", symbol: "clock.arrow.circlepath",
                       summary: "Tìm, chép lại, sửa và dịch những câu đã nói.", sections: [
                .init(nil, .points([
                    "Gõ vào ô tìm kiếm để lọc theo nội dung. Chọn một câu rồi bấm **⌘C** để chép.",
                    "Bấm chuột phải để sửa, dịch, thêm vào từ điển hoặc xoá.",
                    "Sửa câu sai ở đây còn giúp vflow gợi ý từ điển.",
                    "Muốn nghe lại giọng mình hoặc nhận dạng lại bằng model khác: bật **Lưu âm thanh để nghe lại** ở Cài đặt › Dữ liệu & Riêng tư. Mặc định tắt.",
                ])),
            ]),
            GuideTopic(id: "thong-ke", group: group, title: "Thống kê", symbol: "chart.bar.xaxis",
                       summary: "Số từ đã nói, chuỗi ngày, tốc độ và ứng dụng hay dùng.", sections: [
                .init(nil, .points([
                    "Chỉ là bộ đếm trên máy, không chứa nội dung câu nói.",
                    "Tắt hoặc xoá ở **Cài đặt › Dữ liệu & Riêng tư**. Xoá thống kê không xoá lịch sử.",
                ])),
            ]),
            GuideTopic(id: "rieng-tu", group: group, title: "Riêng tư và sao lưu", symbol: "lock",
                       summary: "Cái gì ở lại trên máy, cái gì có thể gửi đi, và cách chuyển máy.", sections: [
                .init("Ở lại trên máy", .points([
                    "Giọng nói, ảnh chụp, bản quay và lời chép xử lý trên máy. Âm thanh đọc chính tả không được lưu, trừ khi bạn bật.",
                    "Dữ liệu nằm trong thư mục `~/.vflow`; bản quay dựng ở `~/Movies/vflow`.",
                ])),
                .init("Có thể gửi đi", .points([
                    "Chỉ **chữ**, và chỉ khi bạn dùng tính năng cần LLM với một máy chủ ở xa: Gọn, Thư, Dịch, ra lệnh, tóm tắt họp, dịch phụ đề.",
                    "Không muốn gửi gì: chọn LLM **Trong máy**, hoặc tắt **Cho phép gửi chữ** ở Cài đặt › Nâng cao.",
                ])),
                .init("Sao lưu, chuyển máy", .steps([
                    "**Cài đặt › Dữ liệu & Riêng tư › Xuất dữ liệu…** lưu từ điển, snippets, cài đặt, thống kê. Lịch sử là tuỳ chọn.",
                    "Trên máy mới, bấm **Nhập dữ liệu…** để gộp vào dữ liệu đang có.",
                ])),
            ]),
        ]
    }

    // MARK: Nâng cao và trục trặc

    private static func advanced(_ k: GuideKeys) -> [GuideTopic] {
        let group = "Nâng cao"
        return [
            GuideTopic(id: "cai-dat", group: group, title: "Cài đặt có gì", symbol: "gearshape",
                       summary: "Năm nhóm cài đặt và thứ hay cần tìm trong từng nhóm.", sections: [
                .init(nil, .pairs([
                    .init("Chung", "Mở cùng máy, giao diện sáng tối, thanh ghi âm, micro, âm báo, cách chèn chữ"),
                    .init("Giọng nói", "Model, ngôn ngữ, dấu câu, lệnh thoại, mọi phím tắt, chụp màn hình"),
                    .init("Ứng dụng", "Luật theo ứng dụng và website, chế độ tự tạo, Obsidian, thư mục dự án"),
                    .init("Dữ liệu & Riêng tư", "Lịch sử, lưu âm thanh, thống kê, xuất và nhập, chẩn đoán"),
                    .init("Nâng cao", "LLM, bộ nhớ, script sửa chữ, cập nhật, thông tin kỹ thuật"),
                ])),
            ]),
            GuideTopic(id: "llm", group: group, title: "Bật các tính năng cần LLM", symbol: "cpu",
                       summary: "Gọn, Thư, Dịch, ra lệnh và tóm tắt họp cần một mô hình ngôn ngữ.", sections: [
                .init("Cách 1: chạy trong máy", .steps([
                    "Mở **Cài đặt › Nâng cao › Xử lý văn bản bằng LLM**, chọn **Trong máy**.",
                    "Tải một model trong danh sách, khoảng 1 đến 2,5 GB.",
                    "Chữ không rời máy. Model nhỏ dịch kém hơn, nên đọc lại trước khi gửi.",
                ])),
                .init("Cách 2: máy chủ của bạn", .steps([
                    "Chọn **Máy chủ đã cấu hình**. vflow nói chuyện với máy chủ tương thích OpenAI.",
                    "Đặt khoá trong tệp `~/.vflow/rewrite.key`, điền tên model, rồi bật **Cho phép gửi chữ**.",
                ])),
                .init(nil, .note("Khi LLM lỗi, vflow vẫn chèn bản xử lý trong máy và báo rõ, không làm mất câu bạn vừa nói.")),
            ]),
            GuideTopic(id: "tu-dong", group: group, title: "Điều khiển từ Phím tắt, Terminal, agent", symbol: "terminal",
                       summary: "Gọi vflow từ ứng dụng Phím tắt, đường link, dòng lệnh và công cụ AI.", sections: [
                .init("Phím tắt và đường link", .points([
                    "Trong ứng dụng **Phím tắt** của macOS, tìm “vflow” để có sẵn các hành động nói, chụp, quay, ghi họp, đọc to.",
                    "Mở `vflow://toggle`, `vflow://screenshot`, `vflow://record`, `vflow://note` để chạy ngay lệnh đó.",
                ])),
                .init("Dòng lệnh", .code("\"\(k.engine)/node/bin/node\" \"\(k.engine)/bin/vflow.js\" --help")),
                .init("Cho Claude Code dùng vflow (MCP)", .code("claude mcp add vflow -- \"\(k.engine)/node/bin/node\" \"\(k.engine)/bin/vflow.js\" mcp")),
                .init(nil, .points(["Agent đọc được lịch sử, từ điển, cuộc họp và đổi được tệp. Codex, Cursor dùng cùng lệnh chạy đó trong phần cấu hình MCP."])),
            ]),
            GuideTopic(id: "truc-trac", group: "Khi gặp trục trặc", title: "Sửa lỗi thường gặp", symbol: "wrench.and.screwdriver",
                       summary: "Không nghe phím, không dán chữ, nghe sai, không thấy biểu tượng.", sections: [
                .init("Giữ phím mà không có gì xảy ra", .points([
                    "Xem **Tổng quan** có báo thiếu quyền không. Đã bật mà vẫn báo thiếu: tắt rồi bật lại vflow trong **Theo dõi đầu vào** và **Trợ năng**, sau đó mở lại vflow.",
                    "Vừa cập nhật vflow: macOS có thể đòi cấp lại quyền.",
                    "Đang mở một ứng dụng đọc chính tả khác: thoát một trong hai.",
                ])),
                .init("Nhận dạng xong nhưng chữ không vào ô", .points([
                    "Chữ đã nằm trong bộ nhớ tạm, bấm **⌘V**. Hoặc bấm vào ô rồi bấm **\(k.reinsert)**.",
                    "Hay bị ở cùng một ứng dụng: thêm nó vào danh sách gõ trực tiếp ở **Cài đặt › Chung**.",
                ])),
                .init("“Không nghe thấy gì” hoặc nghe sai nhiều", .points([
                    "Kiểm tra micro đang chọn ở **Cài đặt › Chung**. Tai nghe Bluetooth thường thu kém hơn micro máy.",
                    "Xem bài **Nhận đúng giọng bạn hơn**.",
                ])),
                .init("Chụp hoặc quay ra màn hình đen, hay báo thiếu quyền", .points([
                    "Bật vflow ở **Quyền riêng tư & Bảo mật › Ghi màn hình**, thoát hẳn bằng **⌘Q** rồi mở lại.",
                ])),
                .init("Không thấy biểu tượng trên thanh menu", .points([
                    "Thanh menu chật hoặc bị notch che. Mở vflow từ Dock, chuột phải biểu tượng Dock cũng có đủ menu.",
                ])),
                .init("Báo engine lỗi", .points([
                    "Bấm **Khởi động lại engine** ở Tổng quan hoặc menu thanh menu.",
                    "Vẫn lỗi: **Cài đặt › Dữ liệu & Riêng tư › Sao chép chẩn đoán** rồi gửi kèm khi báo lỗi. Bản này không chứa khoá hay âm thanh.",
                ])),
            ]),
        ]
    }
}

extension GuideContent {
    /// Bài có sẵn cộng bài của module cuộc họp; có module thì bài "Ghi cuộc họp" nhường chỗ.
    @MainActor static func topics(for app: AppController) -> [GuideTopic] {
        let base = topics(GuideKeys(app))
        guard let module = app.meetingModule else { return base }
        let guides = Dictionary(module.guide.map { ($0.item, $0) }) { first, _ in first }
        let extra = module.items.compactMap { item -> GuideTopic? in
            guard let guide = guides[item.id] else { return nil }
            return GuideTopic(id: modulePrefix + item.id, group: item.group, title: item.title, symbol: item.symbol, summary: guide.summary,
                              sections: (guide.steps.isEmpty ? [] : [.init(nil, .steps(guide.steps))])
                                  + (guide.points.isEmpty ? [] : [.init(nil, .points(guide.points))]))
        }
        guard !extra.isEmpty, let slot = base.firstIndex(where: { $0.id == "hop" }) else { return base }
        let afterTools = base.lastIndex { $0.group == base[slot].group }.map { $0 + 1 } ?? base.endIndex
        return base[..<afterTools].filter { $0.id != "hop" } + extra + base[afterTools...]
    }
}
