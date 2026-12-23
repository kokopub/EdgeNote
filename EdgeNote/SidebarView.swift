import SwiftUI

struct EdgeHandle: View {
    static let size = CGSize(width: 23, height: 60)

    let controller: EdgeNoteController

    private var isLeft: Bool { controller.sidebarEdge == .left }
    private var title: String { controller.sidebarVisible ? "收起侧栏" : "展开侧栏" }
    @State private var isHovered = false

    var body: some View {
        Button(action: controller.toggleSidebar) {
            Capsule()
                .fill(.white.opacity(isHovered ? 1 : 0.83))
                .frame(width: 2.5, height: 19)
                .frame(width: Self.size.width, height: Self.size.height)
                .background(controller.sidebarTheme.color, in: UnevenRoundedRectangle(
                    topLeadingRadius: isLeft ? 0 : 8,
                    bottomLeadingRadius: isLeft ? 0 : 8,
                    bottomTrailingRadius: isLeft ? 8 : 0,
                    topTrailingRadius: isLeft ? 8 : 0
                ))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel(title)
        .help(title)
    }
}

struct SidebarView: View {
    let controller: EdgeNoteController
    @Environment(\.colorScheme) private var colorScheme
    @State private var revealedNote: UUID?

    private var notes: Notes { controller.notes }
    private var dictation: Dictation { controller.dictation }
    private var surface: Color { colorScheme == .dark ? Color(white: 0.14) : Color(red: 0.96, green: 0.965, blue: 0.945) }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let error = notes.storageError {
                HStack(alignment: .top, spacing: 8) {
                    Text(error).font(.caption).foregroundStyle(.secondary)
                    if notes.hasUnsavedChanges { Button("重试", action: notes.flush).controlSize(.small) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
            }
            if let feedback = dictation.feedback, !controller.openEditors.contains(feedback.noteID) {
                Text(feedback.text)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
            }
            if notes.items.isEmpty {
                empty
            } else {
                noteList
            }
            if let id = dictation.noteID, notes.inlineID != id {
                recordingFooter
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(surface, in: RoundedRectangle(cornerRadius: 16))
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .tint(controller.sidebarTheme.color)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "note.text")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(controller.sidebarTheme.color)
                .accessibilityHidden(true)
            Text("EdgeNote")
                .font(.system(size: 19, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Button(action: controller.newNote) {
                Label("新建", systemImage: "plus")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!notes.editable)
            .help("新建笔记 ⌘N")
        }
        .padding(.horizontal, 16)
        .frame(height: 64)
    }

    private var empty: some View {
        VStack(spacing: 12) {
            Image(systemName: "square.and.pencil")
                .font(.system(size: 27, weight: .light))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("还没有笔记")
                .font(.system(size: 17, weight: .medium))
            Button("写第一条笔记", action: controller.newNote)
                .buttonStyle(.link)
                .disabled(!notes.editable)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var noteList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(notes.items) { note in
                        Group {
                            if notes.inlineID == note.id {
                                InlineCard(note: note, controller: controller)
                            } else {
                                collapsed(note)
                            }
                        }
                        .id(note.id)
                    }
                }
                .padding(14)
            }
            .onChange(of: notes.inlineID) { _, id in
                revealedNote = nil
                if let id { proxy.scrollTo(id, anchor: .top) }
            }
            .onChange(of: controller.keyboardNoteID) { _, id in
                if let id { proxy.scrollTo(id) }
            }
        }
    }

    private func collapsed(_ note: Note) -> some View {
        SwipeToDeleteCard(
            revealed: Binding(get: { revealedNote == note.id }, set: { revealedNote = $0 ? note.id : nil }),
            delete: { revealedNote = nil; controller.delete(note.id) }
        ) {
            cardContents(note)
        }
    }

    private func cardContents(_ note: Note) -> some View {
        Button {
            revealedNote = nil
            controller.openEditor(note.id)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Text(note.title).font(.system(size: 14, weight: .semibold)).lineLimit(2)
                if !note.preview.isEmpty {
                    Text(note.preview).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
                }
                Text(note.updatedAt, format: .dateTime.month().day().hour().minute())
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(13)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("打开大编辑窗口")
        .accessibilityAddTraits(controller.keyboardNoteID == note.id ? .isSelected : [])
        .modifier(CardSurface(highlight: controller.keyboardNoteID == note.id ? controller.sidebarTheme.color : nil))
        .contextMenu {
            Button("打开编辑窗口") { controller.openEditor(note.id) }
            Button("在卡片中编辑") { controller.editInline(note.id) }
            Divider()
            Button("删除笔记", role: .destructive) { controller.delete(note.id) }
        }
    }

    private var recordingFooter: some View {
        VStack(spacing: 0) {
            Divider()
            if let id = dictation.noteID {
                VoiceControls(controller: controller, noteID: id)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
        }
    }
}

private struct InlineCard: View {
    var note: Note
    let controller: EdgeNoteController
    @State private var selection: Int?

    private var dictation: Dictation { controller.dictation }
    private var liveInsertion: LiveInsertion? {
        controller.notes.liveInsertion(dictation.partial, in: note.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topLeading) {
                if note.text.isEmpty && liveInsertion == nil {
                    Text("写点什么…")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                        .padding(.top, 7)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                NoteTextView(text: note.text, fontSize: 14, autoFocus: true, insertion: liveInsertion,
                             onChange: { controller.notes.update(note.id, text: $0) },
                             onSelection: { selection = $0 })
                    .frame(height: 118)
            }
            Divider()
            HStack(spacing: 6) {
                VoiceControls(controller: controller, noteID: note.id,
                              position: selection ?? (note.text as NSString).length)
                Spacer()
                icon("arrow.up.left.and.arrow.down.right", name: "打开大编辑窗口") { controller.openEditor(note.id) }
                Button(action: controller.endInline) {
                    Label("完成", systemImage: "checkmark")
                }
                .buttonStyle(.borderless)
                .font(.system(size: 12, weight: .semibold))
                .help("保存并关闭卡片")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .modifier(CardSurface(highlight: controller.sidebarTheme.color))
    }
}

private struct VoiceControls: View {
    let controller: EdgeNoteController
    let noteID: UUID
    var position = 0
    var showsTitle = false

    private var dictation: Dictation { controller.dictation }
    private var isCurrentNote: Bool { dictation.noteID == noteID }
    var body: some View {
        HStack(spacing: 9) {
            switch isCurrentNote ? dictation.phase : .idle {
            case .idle:
                startButton
            case .connecting:
                Text("正在连接语音服务…").foregroundStyle(.secondary)
                cancelButton
            case .recording:
                if let startedAt = dictation.recordingStartedAt {
                    RecordingTimer(startedAt: startedAt)
                }
                Button(action: dictation.stop) {
                    Label("停止并保留", systemImage: "stop.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(controller.sidebarTheme.color)
                cancelButton
            case .finishing:
                Text("正在接收最后一段文字…").foregroundStyle(.secondary)
                cancelButton
            }
        }
        .font(.system(size: 12, weight: .medium))
        .controlSize(.small)
        .lineLimit(1)
        .frame(height: 30)
    }

    private var startButton: some View {
        Button {
            controller.toggleDictation(in: noteID, position: position)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "mic").frame(minWidth: showsTitle ? 14 : 26)
                if showsTitle { Text("语音输入") }
            }
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .tint(controller.sidebarTheme.color)
        .accessibilityLabel("语音输入")
        .help(dictation.phase != .idle ? "另一条笔记正在使用语音输入" : "语音输入")
        .disabled(dictation.phase != .idle)
    }

    private var cancelButton: some View {
        Button("取消", action: dictation.cancel)
            .buttonStyle(.borderless)
            .accessibilityLabel("取消录音")
    }
}

private struct RecordingTimer: View {
    let startedAt: Date

    var body: some View {
        TimelineView(.periodic(from: startedAt, by: 1)) { context in
            let seconds = max(0, Int(context.date.timeIntervalSince(startedAt)))
            let elapsed = String(format: "%02d:%02d", seconds / 60, seconds % 60)
            HStack(spacing: 5) {
                Circle().fill(.red).frame(width: 7, height: 7).accessibilityHidden(true)
                Text(elapsed)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("正在录音，\(elapsed)")
            }
            .fixedSize()
        }
    }
}

private struct CardSurface: ViewModifier {
    var highlight: Color?

    func body(content: Content) -> some View {
        content
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(highlight?.opacity(0.7) ?? Color.primary.opacity(0.10), lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }
}

private func icon(_ symbol: String, name: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
        Image(systemName: symbol)
            .font(.system(size: 12, weight: .medium))
            .frame(width: 26, height: 28)
            .contentShape(Rectangle())
    }
    .buttonStyle(.borderless)
    .accessibilityLabel(name)
    .help(name)
}

func editorTool(_ symbol: String, title: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
        Image(systemName: symbol)
            .font(.system(size: 12, weight: .medium))
            .frame(width: 27, height: 24)
            .contentShape(Rectangle())
    }
    .buttonStyle(.borderless)
    .accessibilityLabel(title)
    .help(title)
}

struct NoteWindow: View {
    let controller: EdgeNoteController
    let id: UUID
    @State private var selection: Int?

    private var notes: Notes { controller.notes }
    private var dictation: Dictation { controller.dictation }

    var body: some View {
        if let note = notes.note(id) {
            let mode = note.editorMode ?? .markdown
            let live = notes.liveInsertion(dictation.partial, in: id)
            VStack(alignment: .leading, spacing: 8) {
                if mode == .outline {
                    NoteOutlineView(note: note, insertion: live,
                                    selection: $selection, onChange: { notes.update(id, text: $0) })
                } else {
                    NoteTextView(text: note.text, fontSize: 17, autoFocus: true, focusOffset: selection,
                                 insertion: live, onChange: { notes.update(id, text: $0) },
                                 onSelection: { selection = $0 })
                    markdownToolbar
                }
                Divider()
                if let feedback = dictation.feedback, feedback.noteID == id {
                    Text(feedback.text).font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    VoiceControls(controller: controller, noteID: id,
                                  position: selection ?? (note.text as NSString).length, showsTitle: true)
                    if let error = notes.storageError {
                        Text(error)
                        Button("重试", action: notes.flush).controlSize(.small)
                    }
                    Spacer()
                    modeMenu(mode)
                    Text("\(note.text.count) 字").monospacedDigit()
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 25)
            .padding(.top, 33)
            .padding(.bottom, 15)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .textBackgroundColor))
            .tint(controller.sidebarTheme.color)
        }
    }

    private var markdownToolbar: some View {
        HStack(spacing: 5) {
            Spacer(minLength: 0)
            editorTool("textformat.size", title: "切换二级标题") {
                controller.performMarkdownCommand(#selector(OutlineTextView.makeHeading(_:)), noteID: id)
            }
            editorTool("list.bullet", title: "设为列表项") {
                controller.performMarkdownCommand(#selector(OutlineTextView.makeBullet(_:)), noteID: id)
            }
            editorTool("checklist", title: "设为任务") {
                controller.performMarkdownCommand(#selector(OutlineTextView.makeTask(_:)), noteID: id)
            }
            Spacer(minLength: 0)
        }
        .disabled(dictation.noteID == id)
    }

    private func modeMenu(_ mode: NoteEditorMode) -> some View {
        Menu {
            ForEach(NoteEditorMode.allCases) { option in
                Button { notes.setEditorMode(option, for: id) } label: {
                    if option == mode {
                        Label(option.title, systemImage: "checkmark")
                    } else {
                        Text(option.title)
                    }
                }
            }
            Divider()
            Button("设为新笔记默认模式") { notes.defaultEditorMode = mode }
                .disabled(notes.defaultEditorMode == mode)
        } label: {
            Text(mode.title)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityLabel("编辑模式")
        .accessibilityValue(mode.title)
        .disabled(dictation.noteID == id)
    }
}
