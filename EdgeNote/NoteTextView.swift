import AppKit
import SwiftUI

struct NoteTextView: NSViewRepresentable {
    var text: String
    var fontSize: CGFloat
    var verticalInset: CGFloat = 7
    var autoFocus = false
    var focusOffset: Int?
    var tracksFocusChanges = false
    var markdownCommands = true
    var completed = false
    var onEditorKey: ((NSEvent, NSRange) -> Bool)?
    var insertion: LiveInsertion?
    var onChange: (String) -> Void
    var onSelection: ((Int) -> Void)?
    var onEditorMouseDown: (() -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder

        let editor = OutlineTextView(frame: NSRect(origin: .zero, size: scroll.contentSize))
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        scroll.documentView = editor
        editor.drawsBackground = false
        editor.textContainerInset = NSSize(width: 0, height: verticalInset)
        editor.textContainer?.lineFragmentPadding = 0
        editor.isRichText = false
        editor.importsGraphics = false
        editor.allowsUndo = true
        editor.font = .systemFont(ofSize: fontSize)
        editor.textColor = .labelColor
        editor.string = text
        editor.delegate = context.coordinator
        editor.markdownCommands = markdownCommands
        editor.onEditorKey = onEditorKey
        editor.onEditorMouseDown = onEditorMouseDown
        editor.onFocus = { [weak editor, weak coordinator = context.coordinator] in
            if let editor { coordinator?.reportSelection(in: editor) }
        }
        let length = text.utf16.count
        editor.setSelectedRange(NSRange(location: min(focusOffset ?? length, length), length: 0))
        editor.setAccessibilityLabel("笔记正文")
        context.coordinator.synchronize(editor)
        context.coordinator.applyCompletionStyle(to: editor)

        if autoFocus || focusOffset != nil {
            DispatchQueue.main.async { [weak editor] in
                guard let editor else { return }
                editor.window?.makeFirstResponder(editor)
            }
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let previousFocus = context.coordinator.parent.focusOffset
        context.coordinator.parent = self
        if let editor = scroll.documentView as? OutlineTextView {
            editor.onEditorKey = onEditorKey
            editor.onEditorMouseDown = onEditorMouseDown
            context.coordinator.synchronize(editor)
            context.coordinator.applyCompletionStyle(to: editor)
            if tracksFocusChanges, let focusOffset, previousFocus != focusOffset {
                DispatchQueue.main.async { [weak editor] in
                    guard let editor else { return }
                    editor.window?.makeFirstResponder(editor)
                    editor.setSelectedRange(NSRange(location: min(focusOffset, editor.string.utf16.count), length: 0))
                    editor.scrollRangeToVisible(editor.selectedRange())
                }
            }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        private static let insertionAttribute = NSAttributedString.Key("EdgeNoteLiveInsertion")

        var parent: NoteTextView
        private var displayedInsertion: LiveInsertion?
        private var pendingBody: String?
        private var updating = false
        private var lastCommitted: String
        private var lengthBeforeEdit: Int
        private var editBeforeInsertion = false
        private var hadCompletionStyle = false

        init(parent: NoteTextView) {
            self.parent = parent
            lastCommitted = parent.text
            lengthBeforeEdit = parent.text.utf16.count
        }

        func synchronize(_ editor: NSTextView) {
            let body = parent.text
            let next = parent.insertion
            // Let the input method finish composing before changing the display.
            guard !editor.hasMarkedText() else {
                if body != lastCommitted { pendingBody = body }
                return
            }
            if pendingBody != nil {
                DispatchQueue.main.async { [weak self, weak editor] in
                    guard let self, let editor, pendingBody != nil, !editor.hasMarkedText() else { return }
                    captureBody(from: editor)
                }
                return
            }
            let rendered = next?.rendering(in: body) ?? body
            guard editor.string != rendered || displayedInsertion != next else { return }

            let previous = displayedInsertion
            let selection = editor.selectedRange()
            let oldLength = editor.string.utf16.count
            let finalLength = previous == nil ? 0 : max(0, body.utf16.count - lastCommitted.utf16.count)
            func remap(_ offset: Int) -> Int {
                let bodyOffset = previous?.bodyOffset(for: offset) ?? offset
                if let next, bodyOffset >= next.location { return bodyOffset + next.range.length }
                if next == nil, let previous, offset >= previous.location { return bodyOffset + finalLength }
                return bodyOffset
            }

            updating = true
            if editor.string != rendered {
                if let previous, let next, previous.location == next.location, body == lastCommitted {
                    editor.textStorage?.replaceCharacters(in: previous.range, with: next.text)
                } else {
                    editor.string = rendered
                }
            }
            displayedInsertion = next
            lastCommitted = body
            pendingBody = nil
            let length = rendered.utf16.count
            lengthBeforeEdit = length
            let start = min(remap(min(selection.location, oldLength)), length)
            let end = min(remap(min(NSMaxRange(selection), oldLength)), length)
            editor.setSelectedRange(NSRange(location: start, length: max(0, end - start)))
            if let storage = editor.textStorage, storage.length > 0 {
                storage.removeAttribute(Self.insertionAttribute, range: NSRange(location: 0, length: storage.length))
            }
            if let next {
                editor.textStorage?.addAttribute(Self.insertionAttribute, value: true, range: next.range)
                if selection.length == 0, start == NSMaxRange(next.range) {
                    editor.scrollRangeToVisible(NSRange(location: start, length: 0))
                }
            }
            updating = false
            DispatchQueue.main.async { [weak self, weak editor] in
                if let editor { self?.reportSelection(in: editor) }
            }
        }

        func applyCompletionStyle(to editor: NSTextView) {
            guard !parent.markdownCommands, !editor.hasMarkedText(),
                  parent.completed || hadCompletionStyle, let storage = editor.textStorage else { return }
            let key = NSAttributedString.Key.strikethroughStyle
            let range = NSRange(location: 0, length: storage.length)
            let style = NSUnderlineStyle.single.rawValue
            if parent.completed {
                if range.length > 0 {
                    var effectiveRange = NSRange()
                    if storage.attribute(key, at: 0, effectiveRange: &effectiveRange) as? Int != style || effectiveRange != range {
                        storage.addAttribute(key, value: style, range: range)
                    }
                }
                if editor.typingAttributes[key] as? Int != style { editor.typingAttributes[key] = style }
            } else {
                if range.length > 0 { storage.removeAttribute(key, range: range) }
                editor.typingAttributes.removeValue(forKey: key)
            }
            hadCompletionStyle = parent.completed
        }

        func textDidChange(_ notification: Notification) {
            guard !updating, let editor = notification.object as? NSTextView else { return }
            let displayLength = editor.string.utf16.count
            if editBeforeInsertion { displayedInsertion?.location += displayLength - lengthBeforeEdit }
            editBeforeInsertion = false
            lengthBeforeEdit = displayLength
            guard !editor.hasMarkedText() else { return }
            captureBody(from: editor)
        }

        private func captureBody(from editor: NSTextView) {
            var body = editor.string
            if var preview = displayedInsertion {
                let displayed = body as NSString
                if NSMaxRange(preview.range) > displayed.length || displayed.substring(with: preview.range) != preview.text {
                    guard let storage = editor.textStorage else { return }
                    var location: Int?
                    storage.enumerateAttribute(Self.insertionAttribute, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
                        guard value != nil else { return }
                        let match = displayed.range(of: preview.text, options: .literal, range: range)
                        guard match.location != NSNotFound else { return }
                        location = match.location
                        stop.pointee = true
                    }
                    guard let location else { return }
                    preview.location = location
                    displayedInsertion = preview
                }
                body = displayed.replacingCharacters(in: preview.range, with: "")
            }
            if let pendingBody {
                self.pendingBody = nil
                body = Self.merge(edited: body, into: pendingBody, original: lastCommitted)
            }
            lastCommitted = body
            parent.onChange(body)
            reportSelection(in: editor)
        }

        func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
            guard !updating, let displayedInsertion else { return true }
            let start = displayedInsertion.location
            let end = NSMaxRange(displayedInsertion.range)
            let overlaps = range.location < end && NSMaxRange(range) > start
            guard !overlaps else { return false }
            editBeforeInsertion = NSMaxRange(range) <= start
            lengthBeforeEdit = textView.string.utf16.count
            return true
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            if let editor = notification.object as? NSTextView { reportSelection(in: editor) }
        }

        func reportSelection(in editor: NSTextView) {
            guard !updating, !editor.hasMarkedText(),
                  parent.markdownCommands || editor.window?.firstResponder === editor else { return }
            let offset = editor.selectedRange().location
            parent.onSelection?(displayedInsertion?.bodyOffset(for: offset) ?? offset)
        }

        private static func merge(edited: String, into incoming: String, original: String) -> String {
            guard edited != original else { return incoming }
            let base = Array(original.utf16)
            let local = Array(edited.utf16)
            let remote = Array(incoming.utf16)
            let prefix = zip(base, local).prefix { $0.0 == $0.1 }.count
            let suffix = zip(base.dropFirst(prefix).reversed(), local.dropFirst(prefix).reversed())
                .prefix { $0.0 == $0.1 }.count
            let remotePrefix = zip(base, remote).prefix { $0.0 == $0.1 }.count
            let extra = max(0, remote.count - base.count)
            let start = prefix + (remotePrefix <= prefix ? extra : 0)
            let end = base.count - suffix + (remotePrefix < base.count - suffix ? extra : 0)
            let replacement = local[prefix..<(local.count - suffix)]
            if remotePrefix > prefix, remotePrefix < base.count - suffix {
                let inserted = remote[remotePrefix..<(remotePrefix + extra)]
                return String(decoding: remote[..<start] + replacement + inserted + remote[end...], as: UTF16.self)
            }
            return String(decoding: remote[..<start] + replacement + remote[max(start, end)...], as: UTF16.self)
        }
    }
}
