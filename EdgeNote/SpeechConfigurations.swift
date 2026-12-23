import Foundation
import Observation

struct SpeechConfiguration: Identifiable, Codable {
    static let originalID = UUID(uuidString: "3095C79D-9A0C-4D34-980E-8B3065D21870")!

    let id: UUID
    var name: String
    var resourceID: String

    init(id: UUID = UUID(), name: String = "", resourceID: String = VolcengineSettings.defaultResource) {
        self.id = id
        self.name = name
        self.resourceID = resourceID
    }

    fileprivate var keychainAccount: String {
        id == Self.originalID ? "volcengine.apiKey" : "volcengine.apiKey.\(id.uuidString)"
    }

    func connectionSettings(apiKey: String = "") throws -> VolcengineSettings {
        let replacement = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        return VolcengineSettings(resourceID: resourceID,
                                  secret: replacement.isEmpty ? try SecretStore.read(keychainAccount) : replacement)
    }
}

@MainActor @Observable
final class SpeechConfigurations {
    private struct State: Codable {
        var configurations: [SpeechConfiguration]
        var activeID: UUID
    }

    private static let storageKey = "speechConfigurations"
    private let defaults: UserDefaults
    private var state: State

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.storageKey),
           let saved = try? JSONDecoder().decode(State.self, from: data),
           saved.configurations.contains(where: { $0.id == saved.activeID }) {
            state = saved
        } else {
            let original = SpeechConfiguration(id: SpeechConfiguration.originalID, name: "火山语音",
                resourceID: defaults.string(forKey: "volcengine.resource") ?? VolcengineSettings.defaultResource)
            state = State(configurations: [original], activeID: original.id)
        }
    }

    var items: [SpeechConfiguration] { state.configurations }
    var activeID: UUID { state.activeID }
    var active: SpeechConfiguration { items.first { $0.id == activeID } ?? items[0] }

    func save(_ input: SpeechConfiguration, apiKey: String) throws {
        var config = input
        config.name = config.name.trimmingCharacters(in: .whitespacesAndNewlines)
        config.resourceID = config.resourceID.trimmingCharacters(in: .whitespacesAndNewlines)
        let replacement = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !config.name.isEmpty else { throw EdgeNoteError("请填写配置名称。") }
        guard !config.resourceID.isEmpty, config.resourceID.utf8.allSatisfy({ 33...126 ~= $0 }) else {
            throw EdgeNoteError("请输入有效的 Resource ID。")
        }

        var updated = state
        if let index = updated.configurations.firstIndex(where: { $0.id == config.id }) {
            updated.configurations[index] = config
        } else {
            guard !replacement.isEmpty else { throw EdgeNoteError("新配置需要填写 API Key。") }
            updated.configurations.append(config)
        }
        let data = try JSONEncoder().encode(updated)
        if !replacement.isEmpty {
            _ = try config.connectionSettings(apiKey: replacement).request()
            try SecretStore.write(replacement, account: config.keychainAccount)
        }
        defaults.set(data, forKey: Self.storageKey)
        state = updated
    }

    func activate(_ id: UUID) throws {
        guard id != state.activeID, state.configurations.contains(where: { $0.id == id }) else { return }
        var updated = state
        updated.activeID = id
        defaults.set(try JSONEncoder().encode(updated), forKey: Self.storageKey)
        state = updated
    }
}
