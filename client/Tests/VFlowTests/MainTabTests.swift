import Testing
@testable import VFlow

@Suite struct MainTabTests {
    @Test func shortcutKeysAreUniqueSoNoTabIsShadowed() {
        let keys = MainTab.allCases.map(\.shortcutKey)
        #expect(Set(keys).count == keys.count)
    }

    @Test func everyTabIsReachableByItsFlagAndFromTheSidebar() {
        let flags = ["tongquan", "thongke", "lichsu", "chupmanhinh", "tudien", "snippet", "files", "meetings", "tainguyen", "doitep", "caidat"]
        #expect(Set(flags.compactMap { MainTab(flag: $0) }) == Set(MainTab.allCases))
        #expect(MainTab.allCases.filter { $0.group == nil } == [.settings], "chỉ Cài đặt nằm ngoài nhóm, ở chân thanh bên")
    }
}
