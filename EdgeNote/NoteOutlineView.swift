import AppKit
import Carbon.HIToolbox
import SwiftUI

struct NoteOutlineView: View {
    let note: Note
    let insertion: LiveInsertion?
    @Binding var selection: Int?
    let onChange: (String) -> Void

    @State private var collapsed: Set<Int> = []
    @State private var focus: Focus?
    @State private var rowSelection: RowSelection?
    private let rowHeight: CGFloat = 24
    @Environment(\.undoManager) private var undoManager

    private struct Focus: Equatable {
        var row: Int
        var offset: Int
    }

    private struct RowSelection {
        let anchor: Int
        var end: Int

        var range: ClosedRange<Int> { min(anchor, end)...max(anchor, end) }
    }

    var body: some View {
        let outline = NoteOutline(note.text)
        VStack(spacing: 8) {
            GeometryReader { geometry in
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(outline.visibleRows(collapsed: collapsed)) { row in
                                rowView(row, in: outline, width: geometry.size.width)
                                    .id(row.id)
                            }
                        }
                        .padding(.top, 5)
                    }
                    .defaultScrollAnchor(.top)
                    .onAppear {
                        let offset = selection ?? note.text.utf16.count
                        if let row = outline.row(containing: offset) {
                            focus = Focus(row: row.id, offset: max(0, offset - row.textOffset))
                            proxy.scrollTo(row.id)
                        }
                    }
                    .onChange(of: focus) { _, target in
                        if let target { proxy.scrollTo(target.row) }
                    }
                    .onChange(of: rowSelection?.end) { _, target in
                        if let target { proxy.scrollTo(target) }
                    }
                }
            }
            outlineToolbar(outline)
        }
    }

    private func outlineToolbar(_ outline: NoteOutline) -> some View {
        let selected = selectedRows(in: outline)
        let allCompleted = !selected.isEmpty && selected.allSatisfy(\.completed)
        return HStack(spacing: 5) {
            Spacer(minLength: 0)
            Group {
                editorTool(allCompleted ? "arrow.uturn.backward" : "checkmark",
                           title: allCompleted ? "取消完成" : "标记为完成") {
                    toggleCompleted(selected)
                }
                editorTool("decrease.indent", title: "减少缩进") {
                    indentSelected(selected, in: outline, outdent: true)
                }
                editorTool("increase.indent", title: "增加缩进") {
                    indentSelected(selected, in: outline, outdent: false)
                }
            }
            .disabled(selected.isEmpty || insertion != nil)
            if selected.count > 1 {
                Text("已选 \(selected.count) 行").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }

    private func selectedRows(in outline: NoteOutline) -> [NoteOutline.Row] {
        if let rowSelection {
            return outline.visibleRows(collapsed: collapsed).filter {
                rowSelection.range.contains($0.id) && !$0.protected
            }
        }
        return selection.flatMap { outline.row(containing: $0) }
            .map { $0.protected ? [] : [$0] } ?? []
    }

    private func select(_ row: NoteOutline.Row, extending: Bool, in outline: NoteOutline) {
        let current = selection.flatMap { outline.row(containing: $0)?.id } ?? row.id
        let anchor = extending ? (rowSelection?.anchor ?? current) : row.id
        rowSelection = RowSelection(anchor: anchor, end: row.id)
        selection = row.textOffset
        focus = Focus(row: row.id, offset: 0)
    }

    private func rowView(_ row: NoteOutline.Row, in outline: NoteOutline, width: CGFloat) -> some View {
        let depth = min(row.depth, 16)
        let inset = CGFloat(depth) * 7
        let live = insertion.flatMap { value -> LiveInsertion? in
            guard outline.row(containing: value.location)?.id == row.id else { return nil }
            return LiveInsertion(location: min(row.text.utf16.count, max(0, value.location - row.textOffset)), text: value.text)
        }
        let body = live?.rendering(in: row.text) ?? row.text
        let textWidth = max(80, width - inset - 51)
        let font = NSFont.systemFont(ofSize: 15)
        let bounds = ((body.isEmpty ? " " : body) as NSString).boundingRect(
            with: NSSize(width: textWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font])

        return HStack(alignment: .top, spacing: 3) {
            disclosure(row, in: outline)
            marker(row, in: outline)
            NoteTextView(text: row.text, fontSize: 15, verticalInset: 2,
                         focusOffset: focus?.row == row.id ? focus?.offset : nil,
                         tracksFocusChanges: true,
                         markdownCommands: false, completed: row.completed,
                         onEditorKey: { handleKey($0, selection: $1, row: row, outline: outline) },
                         insertion: live,
                         onChange: { text in
                             rowSelection = nil
                             change(NSRange(location: row.textOffset, length: row.text.utf16.count), to: text)
                         }, onSelection: { offset in selection = row.textOffset + offset },
                         onEditorMouseDown: { rowSelection = nil })
                .frame(height: max(rowHeight, ceil(bounds.height) + 5))
        }
        .padding(.leading, inset)
        .padding(.trailing, 4)
        .background {
            if rowSelection?.range.contains(row.id) == true, !row.protected {
                RoundedRectangle(cornerRadius: 4).fill(Color.accentColor.opacity(0.13))
            }
        }
        .contextMenu {
            if !row.protected {
                Button(row.completed ? "取消完成" : "标记为完成") { toggleCompleted([row]) }
                Button("增加缩进") { indent(row, in: outline, outdent: false, caret: 0) }
                Button("减少缩进") { indent(row, in: outline, outdent: true, caret: 0) }
            }
        }
    }

    private func disclosure(_ row: NoteOutline.Row, in outline: NoteOutline) -> some View {
        Group {
            if outline.subtreeEnd(of: row.id) > row.id + 1 {
                Button {
                    if collapsed.contains(row.id) { collapsed.remove(row.id) }
                    else { collapsed.insert(row.id) }
                } label: {
                    Image(systemName: collapsed.contains(row.id) ? "chevron.right" : "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .frame(width: 18, height: rowHeight)
                        .contentShape(Rectangle())
                }
                .foregroundStyle(.secondary)
                .buttonStyle(.plain)
                .accessibilityLabel(collapsed.contains(row.id) ? "展开子项" : "折叠子项")
            } else {
                Color.clear.frame(width: 18, height: rowHeight).accessibilityHidden(true)
            }
        }
    }

    private func marker(_ row: NoteOutline.Row, in outline: NoteOutline) -> some View {
        Group {
            if row.protected {
                Color.clear.accessibilityHidden(true)
            } else {
                Button {
                    select(row, extending: NSEvent.modifierFlags.contains(.shift), in: outline)
                } label: {
                    Circle().fill(.secondary)
                        .frame(width: 5, height: 5)
                        .opacity(row.isList || !row.text.isEmpty ? 1 : 0)
                        .frame(width: 16, height: rowHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("选择大纲行")
                .help("选择此行，按住 Shift 选择连续多行")
            }
        }
        .frame(width: 16, height: rowHeight)
    }

    private func handleKey(_ event: NSEvent, selection: NSRange, row: NoteOutline.Row, outline: NoteOutline) -> Bool {
        guard !row.protected else { return false }
        let flags = event.modifierFlags.intersection([.shift, .command, .option, .control])
        let key = Int(event.keyCode)
        if flags == [.shift], key == kVK_UpArrow || key == kVK_DownArrow {
            let visible = outline.visibleRows(collapsed: collapsed).filter { !$0.protected }
            if let index = visible.firstIndex(where: { $0.id == (rowSelection?.end ?? row.id) }) {
                let next = min(visible.count - 1, max(0, index + (key == kVK_UpArrow ? -1 : 1)))
                select(visible[next], extending: true, in: outline)
            }
            return true
        }
        if flags.isEmpty, key == kVK_Escape, rowSelection != nil {
            rowSelection = nil
            return true
        }
        if flags == [.command, .shift], key == kVK_ANSI_L {
            if !row.isTask { convert(row, to: "- [ ] ") }
            return true
        }
        if flags == [.command], key == kVK_Return, insertion == nil {
            toggleCompleted(rowSelection == nil ? [row] : selectedRows(in: outline))
            return true
        }
        // Structural edits are deferred while this row contains the live voice preview.
        guard insertion == nil else { return false }
        if key == kVK_Tab, flags.isEmpty || flags == [.shift] {
            if rowSelection != nil {
                indentSelected(selectedRows(in: outline), in: outline, outdent: flags == [.shift])
            } else {
                indent(row, in: outline, outdent: flags == [.shift], caret: selection.location)
            }
            return true
        }
        if key == kVK_Delete, flags.isEmpty, selection.length == 0, selection.location == 0, row.id > 0 {
            let previous = outline.rows[row.id - 1]
            if !previous.protected, !collapsed.contains(previous.id) {
                collapsed.removeAll()
                change(NSRange(location: previous.end, length: row.textOffset - previous.end), to: "", undoable: true)
                focus = Focus(row: previous.id, offset: previous.text.utf16.count)
                return true
            }
        }
        if key == kVK_Return, flags.isEmpty {
            if row.isList, row.text.isEmpty {
                convert(row, to: "")
            } else {
                collapsed.removeAll()
                let prefix = row.indent + (row.isTask ? "- [ ] " : row.marker)
                let ending = row.ending.isEmpty ? "\n" : row.ending
                let range = NSRange(location: row.textOffset + selection.location, length: selection.length)
                change(range, to: ending + prefix, undoable: true)
                focus = Focus(row: row.id + 1, offset: 0)
            }
            return true
        }
        return false
    }

    private func toggleCompleted(_ rows: [NoteOutline.Row]) {
        guard insertion == nil else { return }
        let rows = rows.filter { !$0.protected && !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        let markComplete = !rows.allSatisfy(\.completed)
        applyBatch(rows.filter { $0.completed != markComplete }.map { row in
            let range = NSRange(location: row.offset + row.indent.utf16.count, length: row.marker.utf16.count)
            return (range, markComplete ? "- [x] " : "- [ ] ")
        })
    }

    private func indentSelected(_ rows: [NoteOutline.Row], in outline: NoteOutline, outdent: Bool) {
        guard insertion == nil else { return }
        let selectedIDs = Set(rows.map(\.id))
        var coveredEnd = 0
        var edits: [(NSRange, String)] = []
        for row in rows where row.id >= coveredEnd {
            if let edit = indentationEdit(row, in: outline, outdent: outdent, excluding: selectedIDs) {
                edits.append(edit)
                coveredEnd = outline.subtreeEnd(of: row.id)
            }
        }
        applyBatch(edits)
    }

    private func applyBatch(_ edits: [(NSRange, String)]) {
        guard !edits.isEmpty else { return }
        let body = NSMutableString(string: note.text)
        for (range, replacement) in edits.reversed() {
            body.replaceCharacters(in: range, with: replacement)
        }
        let updated = body as String
        registerUndo(replacing: updated, with: note.text)
        onChange(updated)
    }

    private func convert(_ row: NoteOutline.Row, to marker: String) {
        change(NSRange(location: row.offset + row.indent.utf16.count, length: row.marker.utf16.count), to: marker, undoable: true)
    }

    private func indent(_ row: NoteOutline.Row, in outline: NoteOutline, outdent: Bool, caret: Int) {
        guard insertion == nil, let edit = indentationEdit(row, in: outline, outdent: outdent, excluding: []) else { return }
        change(edit.0, to: edit.1, undoable: true)
        focus = Focus(row: row.id, offset: caret)
    }

    private func indentationEdit(_ row: NoteOutline.Row, in outline: NoteOutline, outdent: Bool,
                                 excluding selected: Set<Int>) -> (NSRange, String)? {
        if outdent {
            guard !row.indent.isEmpty else { return nil }
        } else {
            guard row.id > 0, let previous = outline.rows[..<row.id].last(where: { !$0.text.isEmpty && !selected.contains($0.id) }),
                  previous.canParent, previous.depth >= row.depth else { return nil }
        }
        let end = outline.subtreeEnd(of: row.id)
        let affected = outline.rows[row.id..<end]
        let last = affected.last ?? row
        let replacement = affected.map { child in
            let indent = outdent
                ? String(child.indent.dropFirst(child.indent.hasPrefix("\t") ? 1 : min(2, child.indent.count)))
                : "  " + child.indent
            return indent + (child.id == row.id && !outdent && !child.isList ? "- " : child.marker) + child.text + child.ending
        }.joined()
        return (NSRange(location: row.offset, length: last.end + last.ending.utf16.count - row.offset), replacement)
    }

    private func change(_ range: NSRange, to text: String, undoable: Bool = false) {
        let body = note.text as NSString
        guard NSMaxRange(range) <= body.length else { return }
        let updated = body.replacingCharacters(in: range, with: text)
        if undoable { registerUndo(replacing: updated, with: note.text) }
        let removed = body.substring(with: range)
        if removed.filter(\.isNewline).count != text.filter(\.isNewline).count {
            collapsed.removeAll()
            rowSelection = nil
        }
        onChange(updated)
    }

    private func registerUndo(replacing old: String, with new: String) {
        guard let manager = undoManager ?? NSApp.keyWindow?.undoManager else { return }
        manager.registerUndo(withTarget: manager) { _ in
            MainActor.assumeIsolated {
                registerUndo(replacing: new, with: old)
                onChange(new)
            }
        }
    }
}
