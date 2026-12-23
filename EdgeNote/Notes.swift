import Foundation
import Observation
import Security

struct EdgeNoteError: LocalizedError {
    let errorDescription: String?

    init(_ description: String) { errorDescription = description }
}

enum NoteEditorMode: String, Codable, CaseIterable, Identifiable {
    case markdown, outline

    var id: Self { self }
    var title: String { self == .markdown ? "Markdown" : "大纲" }
}

struct Note: Codable, Identifiable {
    var id = UUID()
    var text = ""
    var updatedAt = Date()
    var editorMode: NoteEditorMode?

    var title: String {
        text.split(whereSeparator: \.isNewline).first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .map { String($0).trimmingCharacters(in: .whitespaces) } ?? "空白笔记"
    }

    var preview: String {
        let lines = text.split(whereSeparator: \.isNewline).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        return lines.dropFirst().joined(separator: " ")
    }
}

struct LiveInsertion: Equatable {
    var location: Int
    let text: String

    var range: NSRange { NSRange(location: location, length: text.utf16.count) }

    func rendering(in body: String) -> String {
        (body as NSString).replacingCharacters(in: NSRange(location: location, length: 0), with: text)
    }

    func bodyOffset(for offset: Int) -> Int {
        if offset <= location { return offset }
        return max(location, offset - range.length)
    }
}

@MainActor @Observable
final class Notes {
    private(set) var items: [Note] = []
    private(set) var storageError: String?
    private(set) var editable = true
    var inlineID: UUID?
    var defaultEditorMode = NoteEditorMode(rawValue: UserDefaults.standard.string(forKey: "defaultEditorMode") ?? "") ?? .markdown {
        didSet { UserDefaults.standard.set(defaultEditorMode.rawValue, forKey: "defaultEditorMode") }
    }

    private var drafts: Set<UUID> = []
    private var insertion: (id: UUID, offset: Int)?
    private var dirty = false
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    private let file: URL

    init(file: URL = URL.applicationSupportDirectory.appending(path: "EdgeNote/Notes.json")) {
        self.file = file
        do {
            let data = try Data(contentsOf: file)
            items = try JSONDecoder().decode([Note].self, from: data)
        } catch CocoaError.fileReadNoSuchFile {
            items = []
        } catch {
            editable = false
            storageError = "无法读取本机笔记。请检查存储后重新打开 EdgeNote。"
        }
    }

    func note(_ id: UUID) -> Note? { items.first { $0.id == id } }

    func newNote() {
        guard editable else { return }
        let note = Note(editorMode: defaultEditorMode)
        items.insert(note, at: 0)
        drafts.insert(note.id)
        inlineID = note.id
    }

    func discardEmptyDrafts(keeping ids: Set<UUID>) {
        let abandoned = drafts.subtracting(ids).filter { $0 != insertion?.id && $0 != inlineID }
        guard !abandoned.isEmpty else { return }
        items.removeAll { abandoned.contains($0.id) }
        drafts.subtract(abandoned)
    }

    func update(_ id: UUID, text: String) {
        guard editable, let index = items.firstIndex(where: { $0.id == id }), items[index].text != text else { return }
        if let anchor = insertion, anchor.id == id {
            insertion?.offset = Self.rebase(anchor.offset, from: items[index].text, to: text)
        }
        items[index].text = text
        items[index].updatedAt = Date()
        if drafts.contains(id) {
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            drafts.remove(id)
        }
        scheduleSave()
    }

    func setEditorMode(_ mode: NoteEditorMode, for id: UUID) {
        guard editable, let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].editorMode = mode
        if !drafts.contains(id) { scheduleSave() }
    }

    func beginInsertion(in id: UUID, at offset: Int) {
        insertion = (id, offset)
    }

    func liveInsertion(_ text: String, in id: UUID) -> LiveInsertion? {
        guard let anchor = insertion, anchor.id == id, let note = note(id), !text.isEmpty else { return nil }
        let body = note.text as NSString
        let offset = min(max(0, anchor.offset), body.length)
        let boundary = offset < body.length ? body.rangeOfComposedCharacterSequence(at: offset).location : offset
        return LiveInsertion(location: boundary, text: text)
    }

    func finishInsertion(_ text: String, in id: UUID) {
        let live = liveInsertion(text.trimmingCharacters(in: .whitespacesAndNewlines), in: id)
        cancelInsertion(in: id)
        guard let live, let note = note(id) else { return }
        update(id, text: live.rendering(in: note.text))
        flush()
    }

    func cancelInsertion(in id: UUID) {
        if insertion?.id == id { insertion = nil }
    }

    func delete(_ id: UUID) {
        guard editable else { return }
        if inlineID == id { inlineID = nil }
        drafts.remove(id)
        items.removeAll { $0.id == id }
        scheduleSave()
        flush()
    }

    func flush() {
        saveTask?.cancel()
        saveTask = nil
        guard dirty else { return }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(items.filter { !drafts.contains($0.id) })
            try data.write(to: file, options: .atomic)
            dirty = false
            storageError = nil
        } catch {
            storageError = "笔记尚未写入磁盘。请检查空间和权限后重试。"
        }
    }

    var hasUnsavedChanges: Bool { dirty }

    private func scheduleSave() {
        dirty = true
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(280)) }
            catch { return }
            self?.flush()
        }
    }

    // Keep the insertion point attached to the surrounding text during keyboard edits.
    private static func rebase(_ offset: Int, from old: String, to new: String) -> Int {
        let oldUnits = Array(old.utf16)
        let newUnits = Array(new.utf16)
        let commonLength = min(oldUnits.count, newUnits.count)
        let prefix = (0..<commonLength).first { oldUnits[$0] != newUnits[$0] } ?? commonLength
        let matchingEnd = (0..<(commonLength - prefix)).first {
            oldUnits[oldUnits.count - $0 - 1] != newUnits[newUnits.count - $0 - 1]
        } ?? (commonLength - prefix)
        let oldEnd = oldUnits.count - matchingEnd
        let newEnd = newUnits.count - matchingEnd
        if offset <= prefix { return offset }
        if offset >= oldEnd { return offset + newEnd - oldEnd }
        return newEnd
    }
}

enum SecretStore {
    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.kokoship.edgenote.speech",
         kSecAttrAccount as String: account]
    }

    static func read(_ account: String) throws -> String {
        var attributes = query(account)
        attributes[kSecReturnData as String] = true
        attributes[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &result)
        if status == errSecItemNotFound { return "" }
        try check(status)
        guard let data = result as? Data, let value = String(data: data, encoding: .utf8) else {
            throw EdgeNoteError("无法读取钥匙串凭证。")
        }
        return value
    }

    static func write(_ secret: String, account: String) throws {
        var attributes = query(account)
        let data = Data(secret.utf8)
        let status = SecItemUpdate(attributes as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status != errSecItemNotFound {
            try check(status)
            return
        }
        attributes[kSecValueData as String] = data
        try check(SecItemAdd(attributes as CFDictionary, nil))
    }

    private static func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else { throw EdgeNoteError("钥匙串操作失败（\(status)）。") }
    }
}
