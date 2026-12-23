import AppKit
import Carbon.HIToolbox

final class OutlineTextView: NSTextView {
    var onEditorKey: ((NSEvent, NSRange) -> Bool)?
    var markdownCommands = true
    var onFocus: (() -> Void)?
    var onEditorMouseDown: (() -> Void)?

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window?.firstResponder === self else { return }
                self.onFocus?()
            }
        }
        return accepted
    }

    private struct Line {
        let range: NSRange
        let indentation: String
        let marker: String
        let title: String

        var markerStart: Int { range.location + indentation.utf16.count }
        var isTask: Bool { marker.hasPrefix("- [") }
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.shift, .command, .option, .control])
        if !hasMarkedText(), onEditorKey?(event, selectedRange()) == true { return }
        if markdownCommands, !hasMarkedText() {
            if modifiers == [.command, .shift], event.charactersIgnoringModifiers?.lowercased() == "l" {
                makeTask(nil)
                return
            }
            let key = Int(event.keyCode)
            if modifiers == [.command], (key == kVK_Return || key == kVK_ANSI_KeypadEnter),
               toggleTask(at: selectedRange().location) {
                return
            }
            if modifiers == [] || modifiers == [.shift] {
                let selection = selectedRange()
                let currentLine = line(at: selection.location)
                if key == kVK_Tab, selection.length == 0, let currentLine, !currentLine.marker.isEmpty {
                    changeIndentation(outdent: modifiers == [.shift])
                    return
                }
                if (key == kVK_Return || key == kVK_ANSI_KeypadEnter), modifiers.isEmpty,
                   selection.length == 0, let currentLine, !currentLine.marker.isEmpty,
                   selection.location >= currentLine.markerStart + currentLine.marker.utf16.count {
                    continueList(currentLine, selection: selection)
                    return
                }
            }
        }
        super.keyDown(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        onEditorMouseDown?()
        if markdownCommands, event.clickCount == 1, !hasMarkedText(), let layoutManager, let textContainer {
            let point = convert(event.locationInWindow, from: nil)
            let origin = textContainerOrigin
            let location = NSPoint(x: point.x - origin.x, y: point.y - origin.y)
            let index = layoutManager.characterIndex(for: location, in: textContainer, fractionOfDistanceBetweenInsertionPoints: nil)
            if let currentLine = line(at: index), currentLine.isTask {
                let boxRange = NSRange(location: currentLine.markerStart + 2, length: 3)
                let glyphs = layoutManager.glyphRange(forCharacterRange: boxRange, actualCharacterRange: nil)
                if layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer).insetBy(dx: -2, dy: -2).contains(location),
                   toggleTask(at: index) {
                    window?.makeFirstResponder(self)
                    return
                }
            }
        }
        super.mouseDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard markdownCommands else { return super.menu(for: event) }
        let menu = super.menu(for: event) ?? NSMenu()
        menu.addItem(.separator())
        let task = menu.addItem(withTitle: "将当前行设为任务", action: #selector(makeTask(_:)), keyEquivalent: "L")
        task.keyEquivalentModifierMask = [.command, .shift]
        task.target = self
        let toggle = menu.addItem(withTitle: "切换任务完成状态", action: #selector(toggleSelectedTask(_:)), keyEquivalent: "\r")
        toggle.target = self
        let bullet = menu.addItem(withTitle: "将当前行设为列表项", action: #selector(makeBullet(_:)), keyEquivalent: "")
        bullet.target = self
        return menu
    }

    @objc func makeTask(_ sender: Any?) { setMarker("- [ ] ") }
    @objc func makeBullet(_ sender: Any?) { setMarker("- ") }
    @objc func toggleSelectedTask(_ sender: Any?) { _ = toggleTask(at: selectedRange().location) }

    @objc func makeHeading(_ sender: Any?) {
        let selection = selectedRange()
        guard let line = line(at: selection.location), !hasMarkedText() else { return }
        let prefix = line.title.hasPrefix("## ") ? "" : "## "
        let length = prefix.isEmpty ? 3 : 0
        let start = line.markerStart + line.marker.utf16.count
        replace(NSRange(location: start, length: length), with: prefix,
                caret: max(start, selection.location + prefix.count - length))
    }

    private func setMarker(_ marker: String) {
        let selection = selectedRange()
        guard let line = line(at: selection.location), !hasMarkedText() else { return }
        if line.marker == marker || (marker == "- [ ] " && line.isTask) { return }
        let range = NSRange(location: line.markerStart, length: line.marker.utf16.count)
        let remainder = max(0, selection.location - NSMaxRange(range))
        replace(range, with: marker, caret: range.location + marker.utf16.count + remainder)
    }

    private func toggleTask(at index: Int) -> Bool {
        guard let line = line(at: index), line.isTask else { return false }
        let completed = line.marker.lowercased().hasPrefix("- [x]")
        replace(NSRange(location: line.markerStart + 3, length: 1), with: completed ? " " : "x", caret: selectedRange().location)
        return true
    }

    private func changeIndentation(outdent: Bool) {
        let selection = selectedRange()
        guard selection.length == 0,
              let line = line(at: selection.location), !line.marker.isEmpty else { return }
        let count = outdent ? (line.indentation.hasPrefix("\t") ? 1 : line.indentation.prefix(2).count) : 0
        let delta = outdent ? -count : 2
        guard delta != 0 else { return }
        replace(NSRange(location: line.range.location, length: count), with: outdent ? "" : "  ",
                caret: max(line.range.location, selection.location + delta))
    }

    private func continueList(_ line: Line, selection: NSRange) {
        if line.title.trimmingCharacters(in: .whitespaces).isEmpty {
            replace(line.range, with: "", caret: line.range.location)
        } else {
            let prefix = "\n" + line.indentation + (line.isTask ? "- [ ] " : line.marker)
            replace(selection, with: prefix, caret: selection.location + prefix.utf16.count)
        }
    }

    private func replace(_ range: NSRange, with value: String, caret: Int) {
        guard shouldChangeText(in: range, replacementString: value) else { return }
        replaceCharacters(in: range, with: value)
        setSelectedRange(NSRange(location: caret, length: 0))
        didChangeText()
    }

    private func line(at offset: Int) -> Line? {
        let body = string as NSString
        guard offset <= body.length else { return nil }
        var start = 0
        var end = 0
        body.getLineStart(&start, end: nil, contentsEnd: &end, for: NSRange(location: offset, length: 0))
        let range = NSRange(location: start, length: end - start)
        let text = body.substring(with: range)
        let indentation = String(text.prefix { $0 == " " || $0 == "\t" })
        let trimmed = text.dropFirst(indentation.count)
        let marker = ["- [ ] ", "- [x] ", "- [X] ", "- ", "* ", "+ "].first { trimmed.hasPrefix($0) } ?? ""
        return Line(range: range, indentation: indentation, marker: marker, title: String(trimmed.dropFirst(marker.count)))
    }
}
