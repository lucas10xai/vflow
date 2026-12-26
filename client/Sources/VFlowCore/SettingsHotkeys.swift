import Foundation

public enum SettingsHotkeys {
    /// Một nhóm có từ hai hành động cùng tổ hợp; công tắc đang tắt không chiếm phím.
    public static func conflicts(_ actions: [(String, HotkeyChord?)]) -> [[String]] {
        var groups: [(HotkeyChord, [String])] = []
        for (name, chord) in actions {
            guard let chord else { continue }
            if let index = groups.firstIndex(where: { $0.0 == chord }) { groups[index].1.append(name) }
            else { groups.append((chord, [name])) }
        }
        return groups.compactMap { $0.1.count > 1 ? $0.1 : nil }
    }

    // Mã phím vật lý macOS; các tên dùng bố cục ANSI để mô tả vị trí phím.
    public static let keys: [(label: String, code: Int64)] = [
        ("A",0), ("B",11), ("C",8), ("D",2), ("E",14), ("F",3), ("G",5), ("H",4), ("I",34), ("J",38),
        ("K",40), ("L",37), ("M",46), ("N",45), ("O",31), ("P",35), ("Q",12), ("R",15), ("S",1),
        ("T",17), ("U",32), ("V",9), ("W",13), ("X",7), ("Y",16), ("Z",6),
        ("0",29), ("1",18), ("2",19), ("3",20), ("4",21), ("5",23), ("6",22), ("7",26), ("8",28), ("9",25)
    ]

    public static func label(for chord: HotkeyChord) -> String {
        (chord.control ? "⌃" : "") + (chord.option ? "⌥" : "") + (chord.shift ? "⇧" : "") + (chord.command ? "⌘" : "")
            + (keys.first { $0.code == chord.keyCode }?.label ?? "Phím \(chord.keyCode)")
    }
}
