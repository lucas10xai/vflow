import Testing
@testable import VFlow

@Suite struct MainTabTests {
    @Test func shortcutDigitsAreUniqueSoNoTabIsShadowed() {
        let digits = MainTab.allCases.map(\.keyboardShortcutDigit)
        #expect(Set(digits).count == digits.count)
    }

    @Test func everyTabIsReachableByItsFlagAndHasASidebarGroup() {
        let flags = ["tongquan", "thongke", "lichsu", "chupmanhinh", "tudien", "snippet", "files", "meetings"]
        #expect(Set(flags.compactMap { MainTab(flag: $0) }) == Set(MainTab.allCases))
        for tab in MainTab.allCases { #expect(MainTab.Group.allCases.contains(tab.group)) }
    }
}
