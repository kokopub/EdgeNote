import AppKit
import Carbon.HIToolbox
import SwiftUI

@main
struct EdgeNoteApp: App {
    @NSApplicationDelegateAdaptor(EdgeNoteController.self) private var controller

    var body: some Scene {
        Settings { SettingsView(controller: controller) }
            .commands {
                CommandGroup(replacing: .newItem) {
                    Button("新建笔记", action: controller.newNote)
                        .keyboardShortcut("n")
                }
                CommandMenu("笔记") {
                    Button("显示／隐藏侧栏", action: controller.toggleSidebar)
                    Button("将侧栏移到主显示器", action: controller.moveSidebarToPrimaryDisplay)
                }
            }
    }
}

enum SidebarEdge: String {
    case left, right
}

enum SidebarDisplay: String {
    case primary, pointer
}

enum SidebarTheme: String, CaseIterable, Identifiable {
    case teal, blue, violet, rose, amber, slate

    var id: Self { self }
    var title: String {
        switch self {
        case .teal: "青绿"
        case .blue: "湖蓝"
        case .violet: "鸢尾紫"
        case .rose: "玫瑰"
        case .amber: "琥珀"
        case .slate: "岩灰"
        }
    }

    var color: Color {
        switch self {
        case .teal: Color(red: 0.03, green: 0.48, blue: 0.46)
        case .blue: Color(red: 0.15, green: 0.36, blue: 0.74)
        case .violet: Color(red: 0.36, green: 0.29, blue: 0.72)
        case .rose: Color(red: 0.68, green: 0.25, blue: 0.41)
        case .amber: Color(red: 0.60, green: 0.35, blue: 0.08)
        case .slate: Color(red: 0.32, green: 0.38, blue: 0.47)
        }
    }
}

enum ShortcutAction: String, CaseIterable, Identifiable {
    case sidebar, newNote

    var id: Self { self }
    var title: String { self == .sidebar ? "显示／隐藏侧栏" : "全局新建笔记" }
    var storageKey: String { self == .sidebar ? "sidebarShortcut" : "newNoteShortcut" }
    var defaultShortcut: SidebarShortcut { self == .sidebar ? .standard : .quickNote }
}

@MainActor @Observable
final class EdgeNoteController: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let notes = Notes()
    let dictation = Dictation()
    let speechConfigurations = SpeechConfigurations()
    static let sidebarHeightRange = 0.45...0.95

    private(set) var sidebarEdge = SidebarEdge(rawValue: UserDefaults.standard.string(forKey: "sidebarEdge") ?? "") ?? .right
    private(set) var sidebarDisplay = SidebarDisplay(rawValue: UserDefaults.standard.string(forKey: "sidebarDisplay") ?? "") ?? .primary
    private(set) var sidebarHeight = clampedSidebarHeight(UserDefaults.standard.object(forKey: "sidebarHeight") as? Double ?? 0.75)
    private(set) var sidebarTheme = SidebarTheme(rawValue: UserDefaults.standard.string(forKey: "sidebarTheme") ?? "") ?? .teal
    private(set) var shortcuts: [ShortcutAction: SidebarShortcut] = [:]
    private(set) var shortcutErrors: [ShortcutAction: String] = [:]
    private(set) var openEditors: Set<UUID> = []
    private(set) var keyboardNoteID: UUID?
    private(set) var opensOnHover = UserDefaults.standard.bool(forKey: "sidebarOpensOnHover")
    var capturingShortcut = false

    @ObservationIgnored private var sidebar: NSPanel?
    @ObservationIgnored private var handle: NSPanel?
    @ObservationIgnored private var sidebarFrame = CGRect.zero
    @ObservationIgnored private var screenFrame = CGRect.zero
    private(set) var sidebarVisible = false
    @ObservationIgnored private var transition = 0
    @ObservationIgnored private var statusItem: NSStatusItem?
    @ObservationIgnored private var editors: [UUID: NSWindow] = [:]
    @ObservationIgnored private var previousApp: NSRunningApplication?
    @ObservationIgnored private var previousWindow: NSWindow?
    @ObservationIgnored private var screenID: NSNumber?
    @ObservationIgnored private var keyMonitor: Any?
    @ObservationIgnored private var hoverTask: Task<Void, Never>?
    @ObservationIgnored private lazy var globals: [ShortcutAction: GlobalShortcut] = [
        .sidebar: GlobalShortcut { [weak self] in
            guard let self, !capturingShortcut else { return }
            toggleSidebar()
        },
        .newNote: GlobalShortcut { [weak self] in
            guard let self, !capturingShortcut else { return }
            newNote()
        }
    ]

    func applicationDidFinishLaunching(_ notification: Notification) {
        dictation.onComplete = { [weak self] id, text in
            self?.notes.finishInsertion(text, in: id)
            self?.discardEmptyDrafts()
        }
        dictation.onCancel = { [weak self] id in
            self?.notes.cancelInsertion(in: id)
            self?.discardEmptyDrafts()
        }

        for action in ShortcutAction.allCases {
            if let data = UserDefaults.standard.data(forKey: action.storageKey),
               let shortcut = try? JSONDecoder().decode(SidebarShortcut.self, from: data) {
                shortcuts[action] = shortcut
            }
            do { try globals[action]?.register(shortcut(for: action)) }
            catch { shortcutErrors[action] = error.localizedDescription }
        }

        makeWindows()
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "note.text", accessibilityDescription: "EdgeNote")
        item.button?.toolTip = "显示／隐藏 EdgeNote"
        item.button?.target = self
        item.button?.action = #selector(statusItemPressed)
        statusItem = item

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, handleSidebarKey(event) else { return event }
            return nil
        }

        showSidebar()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSidebar()
        return true
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        position(on: selectedScreen)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        notes.flush()
        guard !notes.hasUnsavedChanges else {
            let alert = NSAlert()
            alert.messageText = "有笔记尚未保存"
            alert.informativeText = notes.storageError ?? ""
            alert.addButton(withTitle: "继续使用")
            alert.addButton(withTitle: "退出")
            return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
        }
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        dictation.cancel()
        globals.values.forEach { $0.invalidate() }
    }

    func shortcut(for action: ShortcutAction) -> SidebarShortcut {
        shortcuts[action] ?? action.defaultShortcut
    }

    func saveShortcut(_ value: SidebarShortcut, for action: ShortcutAction) throws {
        if value.matches(shortcut(for: action)) && shortcutErrors[action] == nil { return }
        let other = action == .sidebar ? ShortcutAction.newNote : .sidebar
        guard !value.matches(shortcut(for: other)), !value.matches(.appNewNote) else {
            throw EdgeNoteError("这个组合已用于 EdgeNote 的其他操作。")
        }
        guard let global = globals[action] else { return }
        let data = try JSONEncoder().encode(value)
        try global.register(value)
        UserDefaults.standard.set(data, forKey: action.storageKey)
        shortcuts[action] = value
        shortcutErrors[action] = nil
    }

    func setSidebarEdge(_ edge: SidebarEdge) {
        guard sidebarEdge != edge else { return }
        sidebarEdge = edge
        UserDefaults.standard.set(edge.rawValue, forKey: "sidebarEdge")
        position(on: selectedScreen)
    }

    func setSidebarDisplay(_ display: SidebarDisplay) {
        if display != sidebarDisplay {
            sidebarDisplay = display
            UserDefaults.standard.set(display.rawValue, forKey: "sidebarDisplay")
        }
        position(on: screenForOpening)
    }

    func moveSidebarToPrimaryDisplay() {
        setSidebarDisplay(.primary)
        showSidebar()
    }

    func setOpensOnHover(_ enabled: Bool) {
        opensOnHover = enabled
        UserDefaults.standard.set(enabled, forKey: "sidebarOpensOnHover")
    }

    private func handleHoverChanged(_ isInside: Bool) {
        hoverTask?.cancel()
        guard isInside, opensOnHover, !sidebarVisible else { return }
        hoverTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(300)) }
            catch { return }
            guard let self, opensOnHover, !sidebarVisible else { return }
            showSidebar()
        }
    }

    func setSidebarHeight(_ value: Double) {
        let height = Self.clampedSidebarHeight(value)
        guard sidebarHeight != height else { return }
        sidebarHeight = height
        UserDefaults.standard.set(height, forKey: "sidebarHeight")
        position(on: selectedScreen)
    }

    private static func clampedSidebarHeight(_ value: Double) -> Double {
        min(sidebarHeightRange.upperBound, max(sidebarHeightRange.lowerBound, value))
    }

    func setSidebarTheme(_ theme: SidebarTheme) {
        guard sidebarTheme != theme else { return }
        sidebarTheme = theme
        UserDefaults.standard.set(theme.rawValue, forKey: "sidebarTheme")
    }

    func toggleSidebar() {
        if sidebarVisible { hideSidebar() }
        else { showSidebar() }
    }

    func newNote() {
        keyboardNoteID = nil
        showSidebar()
        endInline()
        dictation.clearMessage()
        notes.newNote()
        discardEmptyDrafts()
    }

    func editInline(_ id: UUID) {
        if let window = editors[id] {
            window.makeKeyAndOrderFront(nil)
        } else {
            if notes.inlineID != id { endInline() }
            dictation.clearMessage()
            notes.inlineID = id
            discardEmptyDrafts()
        }
    }

    func openEditor(_ id: UUID) {
        if let window = editors[id] {
            window.makeKeyAndOrderFront(nil)
            return
        }
        guard notes.note(id) != nil else { return }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 660, height: 520),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "编辑笔记"
        window.titlebarAppearsTransparent = true
        window.minSize = NSSize(width: 390, height: 300)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = NSHostingView(rootView: NoteWindow(controller: self, id: id))
        editors[id] = window
        openEditors.insert(id)
        if notes.inlineID == id { endInline() }
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        if let content = window.contentView, let editor = textEditor(in: content) {
            window.makeFirstResponder(editor)
        }
    }

    func performMarkdownCommand(_ command: Selector, noteID: UUID) {
        guard let window = editors[noteID], let content = window.contentView,
              let editor = textEditor(in: content) as? OutlineTextView,
              editor.markdownCommands, !editor.hasMarkedText() else { return }
        window.makeFirstResponder(editor)
        NSApp.sendAction(command, to: editor, from: nil)
    }

    private func textEditor(in view: NSView) -> NSTextView? {
        if let editor = view as? NSTextView { return editor }
        for subview in view.subviews {
            if let editor = textEditor(in: subview) { return editor }
        }
        return nil
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              let id = editors.first(where: { $0.value === window })?.key else { return }
        editors.removeValue(forKey: id)
        openEditors.remove(id)
        dictation.finishOnClosingEditor(id)
        discardEmptyDrafts()
        notes.flush()
    }

    func endInline() {
        let id = notes.inlineID
        notes.inlineID = nil
        if let id { dictation.finishOnClosingEditor(id) }
        discardEmptyDrafts()
        notes.flush()
    }

    private func discardEmptyDrafts() {
        notes.discardEmptyDrafts(keeping: openEditors)
    }

    func delete(_ id: UUID) {
        if keyboardNoteID == id { keyboardNoteID = nil }
        if dictation.noteID == id { dictation.cancel() }
        editors[id]?.close()
        notes.delete(id)
    }

    func toggleDictation(in id: UUID, position: Int) {
        switch dictation.phase {
        case .idle:
            notes.beginInsertion(in: id, at: position)
            dictation.start(in: id, configuration: speechConfigurations.active)
        case .recording where dictation.noteID == id:
            dictation.stop()
        case .connecting where dictation.noteID == id:
            dictation.cancel()
        default:
            break
        }
    }

    private func handleSidebarKey(_ event: NSEvent) -> Bool {
        guard sidebarVisible, event.window === sidebar, !capturingShortcut else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let key = Int(event.keyCode)
        if key == kVK_Escape, modifiers.isEmpty {
            if (sidebar?.firstResponder as? NSTextView)?.hasMarkedText() == true { return false }
            hideSidebar()
            return true
        }
        guard notes.inlineID == nil else { return false }
        switch (key, modifiers) {
        case (kVK_UpArrow, []), (kVK_DownArrow, []):
            let items = notes.items
            guard !items.isEmpty else { return false }
            let direction = key == kVK_UpArrow ? -1 : 1
            let index = keyboardNoteID.flatMap { id in items.firstIndex { $0.id == id } }
            let next = index.map { min(items.count - 1, max(0, $0 + direction)) }
                ?? (direction == 1 ? 0 : items.count - 1)
            keyboardNoteID = items[next].id
        case (kVK_Return, []), (kVK_ANSI_KeypadEnter, []):
            guard let keyboardNoteID else { return false }
            openEditor(keyboardNoteID)
        case (kVK_Delete, .command):
            guard let keyboardNoteID, !event.isARepeat else { return false }
            delete(keyboardNoteID)
        default:
            return false
        }
        return true
    }

    @objc private func statusItemPressed() { toggleSidebar() }

    private func showSidebar() {
        guard let sidebar else { return }
        hoverTask?.cancel()
        if sidebarVisible {
            NSApp.activate()
            sidebar.makeKeyAndOrderFront(nil)
            return
        }
        let frontmost = NSWorkspace.shared.frontmostApplication
        previousApp = frontmost?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : frontmost
        previousWindow = previousApp == nil ? NSApp.keyWindow : nil
        position(on: screenForOpening)
        sidebarVisible = true
        sidebar.setFrame(sidebarFrame.offsetBy(dx: slideOffset, dy: 0), display: true)
        sidebar.alphaValue = 0
        sidebar.ignoresMouseEvents = false
        NSApp.activate()
        sidebar.makeKeyAndOrderFront(nil)
        handle?.orderFrontRegardless()
        animateSidebar(to: sidebarFrame, opacity: 1)
    }

    private func hideSidebar() {
        guard let sidebar, sidebarVisible else { return }
        let restoreFocus = sidebar.isKeyWindow
        sidebarVisible = false
        keyboardNoteID = nil
        endInline()
        sidebar.ignoresMouseEvents = true
        animateSidebar(to: sidebarFrame.offsetBy(dx: slideOffset, dy: 0), opacity: 0)
        if restoreFocus {
            if let previousWindow, previousWindow.isVisible {
                previousWindow.makeKeyAndOrderFront(nil)
            } else {
                if let previousApp, !previousApp.isTerminated {
                    NSApp.yieldActivation(to: previousApp)
                    previousApp.activate()
                }
            }
        }
        previousApp = nil
        previousWindow = nil
    }

    private var slideOffset: CGFloat { sidebarEdge == .left ? -22 : 22 }

    private func animateSidebar(to frame: CGRect, opacity: CGFloat) {
        guard let sidebar else { return }
        transition += 1
        let animationID = transition
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            sidebar.setFrame(frame, display: true)
            handle?.setFrame(handleFrame, display: true)
            sidebar.alphaValue = opacity
            if opacity == 0 { sidebar.orderOut(nil) }
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.17
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            sidebar.animator().setFrame(frame, display: true)
            handle?.animator().setFrame(handleFrame, display: true)
            sidebar.animator().alphaValue = opacity
        } completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, self.transition == animationID, !self.sidebarVisible else { return }
                self.sidebar?.orderOut(nil)
            }
        }
    }

    private var screenForOpening: NSScreen? {
        let screens = NSScreen.screens
        if sidebarDisplay == .pointer {
            let pointer = NSEvent.mouseLocation
            if let screen = screens.first(where: { $0.frame.contains(pointer) }) { return screen }
        }
        return screens.first
    }

    private var selectedScreen: NSScreen? {
        let screens = NSScreen.screens
        if sidebarDisplay == .pointer,
           let screen = screens.first(where: { $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber == screenID }) {
            return screen
        }
        return screens.first
    }

    private func position(on screen: NSScreen?) {
        guard let screen else { return }
        screenID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        let frame = screen.visibleFrame
        screenFrame = frame
        let inset = min(12, frame.width * 0.05, frame.height * 0.05)
        let width = min(368, frame.width - 2 * inset)
        let height = min(max(260, frame.height * sidebarHeight), frame.height - 2 * inset)
        let sidebarX = sidebarEdge == .left ? frame.minX + inset : frame.maxX - width - inset
        sidebarFrame = CGRect(x: sidebarX, y: frame.midY - height / 2, width: width, height: height)
        sidebar?.setFrame(sidebarFrame, display: true)
        handle?.setFrame(handleFrame, display: true)
    }

    private var handleFrame: CGRect {
        let size = EdgeHandle.size
        let edge = sidebarVisible ? sidebarFrame : screenFrame
        let x: CGFloat
        if sidebarEdge == .left {
            x = sidebarVisible ? edge.maxX : edge.minX
        } else {
            x = (sidebarVisible ? edge.minX : edge.maxX) - size.width
        }
        return CGRect(origin: CGPoint(x: x, y: edge.midY - size.height / 2), size: size)
    }

    private func makeWindows() {
        let panel = SidebarPanel(contentRect: CGRect(x: 0, y: 0, width: 368, height: 640),
                                 styleMask: [.borderless], backing: .buffered, defer: false)
        panel.title = "EdgeNote"
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        let host = NSHostingView(rootView: SidebarView(controller: self))
        host.sizingOptions = []
        panel.contentView = host
        sidebar = panel

        let tab = NSPanel(contentRect: CGRect(origin: .zero, size: EdgeHandle.size),
                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        tab.title = "EdgeNote 边缘把手"
        tab.level = .floating
        tab.hidesOnDeactivate = false
        tab.isOpaque = false
        tab.backgroundColor = .clear
        tab.hasShadow = false
        tab.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let handleHost = HandleHostingView(rootView: EdgeHandle(controller: self))
        handleHost.onHoverChanged = { [weak self] in self?.handleHoverChanged($0) }
        tab.contentView = handleHost
        handle = tab
    }
}

private final class HandleHostingView<Content: View>: NSHostingView<Content> {
    var onHoverChanged: ((Bool) -> Void)?
    private var hoverArea: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        if event.trackingArea === hoverArea { onHoverChanged?(true) }
        super.mouseEntered(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        if event.trackingArea === hoverArea { onHoverChanged?(false) }
        super.mouseExited(with: event)
    }
}

private final class SidebarPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}
