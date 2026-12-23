import Foundation

struct NoteOutline {
    struct Row: Identifiable {
        let id: Int
        let offset: Int
        let indent: String
        let marker: String
        let text: String
        let ending: String
        let protected: Bool

        var textOffset: Int { offset + indent.utf16.count + marker.utf16.count }
        var end: Int { textOffset + text.utf16.count }
        var depth: Int { indent.reduce(0) { $0 + ($1 == "\t" ? 2 : 1) } }
        var isList: Bool { !marker.isEmpty }
        var isTask: Bool { marker.hasPrefix("- [") }
        var completed: Bool { marker.lowercased() == "- [x] " }
        var canParent: Bool { !protected && !text.isEmpty }
    }

    let rows: [Row]

    init(_ body: String) {
        var rows: [Row] = []
        var offset = 0
        let source = body as NSString
        var fence: (character: Character, count: Int)?
        for line in body.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let raw = String(line)
            let following = offset + raw.utf16.count
            let ending = following < source.length ? source.substring(with: source.rangeOfComposedCharacterSequence(at: following)) : ""
            let leading = String(raw.prefix { $0 == " " || $0 == "\t" })
            let content = raw.dropFirst(leading.count)
            let delimiter = content.first.flatMap { character -> (Character, Int)? in
                guard character == "`" || character == "~" else { return nil }
                let count = content.prefix { $0 == character }.count
                return count >= 3 ? (character, count) : nil
            }
            let protected = fence != nil || delimiter != nil
            if let delimiter {
                if let open = fence {
                    if open.character == delimiter.0, delimiter.1 >= open.count,
                       content.dropFirst(delimiter.1).allSatisfy(\.isWhitespace) { fence = nil }
                } else {
                    fence = delimiter
                }
            }
            let indent = protected ? "" : leading
            let marker = protected ? "" : ["- [ ] ", "- [x] ", "- [X] ", "- ", "* ", "+ "].first { content.hasPrefix($0) } ?? ""
            rows.append(Row(id: rows.count, offset: offset, indent: indent, marker: marker,
                            text: String(raw.dropFirst(indent.count + marker.count)), ending: ending, protected: protected))
            offset = following + ending.utf16.count
        }
        self.rows = rows
    }

    func subtreeEnd(of index: Int) -> Int {
        let row = rows[index]
        guard row.canParent else { return index + 1 }
        return rows.indices.dropFirst(index + 1).first { child in
            let candidate = rows[child]
            return candidate.protected || candidate.depth <= row.depth
        } ?? rows.count
    }

    func visibleRows(collapsed: Set<Int>) -> [Row] {
        var result: [Row] = []
        var next = 0
        while next < rows.count {
            result.append(rows[next])
            next = collapsed.contains(next) ? subtreeEnd(of: next) : next + 1
        }
        return result
    }

    func row(containing offset: Int) -> Row? {
        rows.last { $0.offset <= offset }
    }
}
