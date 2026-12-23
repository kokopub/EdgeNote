import AppKit
import SwiftUI

struct SettingsView: View {
    let controller: EdgeNoteController

    var body: some View {
        TabView {
            Form {
                Picker("侧栏位置", selection: Binding(get: { controller.sidebarEdge }, set: controller.setSidebarEdge)) {
                    Text("左侧").tag(SidebarEdge.left)
                    Text("右侧").tag(SidebarEdge.right)
                }
                .pickerStyle(.segmented)

                Picker("显示器", selection: Binding(get: { controller.sidebarDisplay }, set: controller.setSidebarDisplay)) {
                    Text("主显示器").tag(SidebarDisplay.primary)
                    Text("跟随鼠标").tag(SidebarDisplay.pointer)
                }
                .pickerStyle(.segmented)

                Toggle("鼠标停在把手上时展开", isOn: Binding(get: { controller.opensOnHover }, set: controller.setOpensOnHover))

                LabeledContent("侧栏高度") {
                    Slider(value: Binding(get: { controller.sidebarHeight }, set: controller.setSidebarHeight),
                           in: EdgeNoteController.sidebarHeightRange, step: 0.05) {
                        Text("侧栏高度")
                    }
                    .labelsHidden()
                    .frame(width: 175)
                    Text(controller.sidebarHeight, format: .percent.precision(.fractionLength(0)))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 38, alignment: .trailing)
                }

                LabeledContent("主题色") {
                    HStack(spacing: 7) {
                        ForEach(SidebarTheme.allCases) { theme in
                            themeButton(theme)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("侧栏", systemImage: "sidebar.right") }

            ShortcutSettings(controller: controller)
                .tabItem { Label("快捷键", systemImage: "keyboard") }

            SpeechSettings(configurations: controller.speechConfigurations)
                .tabItem { Label("语音", systemImage: "mic") }
        }
        .frame(width: 510, height: 315)
        .tint(controller.sidebarTheme.color)
    }

    private func themeButton(_ theme: SidebarTheme) -> some View {
        let selected = controller.sidebarTheme == theme
        return Button { controller.setSidebarTheme(theme) } label: {
            Circle()
                .fill(theme.color)
                .frame(width: 25, height: 25)
                .overlay {
                    if selected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(theme.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(theme.title)
    }
}

private struct ShortcutSettings: View {
    let controller: EdgeNoteController
    @State private var capturing: ShortcutAction?
    @State private var shortcutStatus = ""
    @State private var monitor: Any?

    var body: some View {
        Form {
            Section("全局快捷键") {
                ForEach(ShortcutAction.allCases) { action in
                    LabeledContent(action.title) {
                        Button(capturing == action ? "请按快捷键…" : controller.shortcut(for: action).label) {
                            captureShortcut(for: action)
                        }
                    }
                    if let error = controller.shortcutErrors[action] { Text(error).foregroundStyle(.secondary) }
                }
                if !shortcutStatus.isEmpty { Text(shortcutStatus).foregroundStyle(.secondary) }
            }
            Section("应用内快捷键") {
                LabeledContent("新建笔记", value: "⌘N")
                LabeledContent("选择上一条／下一条笔记", value: "↑／↓")
                LabeledContent("打开选中的笔记", value: "↩")
                LabeledContent("删除选中的笔记", value: "⌘⌫")
            }
        }
        .formStyle(.grouped)
        .onDisappear { endCapture() }
    }

    private func captureShortcut(for action: ShortcutAction) {
        endCapture()
        shortcutStatus = ""
        capturing = action
        controller.capturingShortcut = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 {
                endCapture()
                return nil
            }
            guard let shortcut = SidebarShortcut(event: event) else {
                shortcutStatus = "请使用字母、数字或空格键，并搭配 ⌃、⌥ 或 ⌘。"
                return nil
            }
            do {
                try controller.saveShortcut(shortcut, for: action)
                endCapture()
            } catch { shortcutStatus = error.localizedDescription }
            return nil
        }
    }

    private func endCapture() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        capturing = nil
        controller.capturingShortcut = false
    }
}

private struct SpeechSettings: View {
    let configurations: SpeechConfigurations
    @State private var editing: SpeechConfiguration?
    @State private var status = ""

    var body: some View {
        Form {
            Section("语音配置") {
                ForEach(configurations.items) { configuration in
                    HStack {
                        Button {
                            editing = configuration
                        } label: {
                            HStack {
                                Text(configuration.name)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("编辑\(configuration.name)")

                        if configurations.activeID == configuration.id {
                            Label("使用中", systemImage: "checkmark.circle.fill")
                                .font(.caption)
                        } else {
                            Button("设为使用") { activate(configuration) }
                                .controlSize(.small)
                                .accessibilityLabel("使用\(configuration.name)")
                        }
                    }
                }
                Button {
                    editing = SpeechConfiguration()
                } label: {
                    Label("添加配置", systemImage: "plus")
                }
                if !status.isEmpty { Text(status).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .formStyle(.grouped)
        .sheet(item: $editing) { configuration in
            SpeechConfigurationDetail(configurations: configurations, configuration: configuration)
        }
    }

    private func activate(_ configuration: SpeechConfiguration) {
        do {
            try configurations.activate(configuration.id)
            status = ""
        } catch {
            status = error.localizedDescription
        }
    }
}

private struct SpeechConfigurationDetail: View {
    let configurations: SpeechConfigurations
    @Environment(\.dismiss) private var dismiss
    @State var configuration: SpeechConfiguration
    @State private var key = ""
    @State private var status = ""
    @State private var test: Task<Void, Never>?

    var body: some View {
        Form {
            Section("火山流式语音") {
                TextField("配置名称", text: $configuration.name)
                SecureField("API Key", text: $key, prompt: Text(configurations.items.contains { $0.id == configuration.id }
                                                             ? "留空使用已保存的密钥" : "输入 API Key"))
                    .textContentType(.password)
                TextField("Resource ID", text: $configuration.resourceID)
                Link("豆包语音 API Key 管理", destination: URL(string: "https://console.volcengine.com/speech/new/setting/apikeys?projectName=default")!)
                Text("音频仅在语音输入期间发送到火山语音。笔记和转写文本保存在本机。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack {
                    Button("测试连接", action: testConnection)
                        .disabled(test != nil)
                    if test != nil { ProgressView().controlSize(.small) }
                    Spacer()
                    Button("取消") { dismiss() }
                    Button("保存", action: save).keyboardShortcut(.defaultAction)
                }
                if !status.isEmpty { Text(status).foregroundStyle(.secondary) }
            }
        }
        .formStyle(.grouped)
        .frame(width: 460, height: 330)
        .onDisappear {
            key = ""
            test?.cancel()
        }
    }

    private func save() {
        do {
            try configurations.save(configuration, apiKey: key)
            dismiss()
        } catch {
            status = error.localizedDescription
        }
    }

    private func testConnection() {
        let configuration = configuration
        let apiKey = key
        status = ""
        test = Task {
            defer { test = nil }
            do {
                let session = try VolcengineSession(settings: configuration.connectionSettings(apiKey: apiKey))
                var timedOut = false
                let timer = Task { @MainActor in
                    do { try await Task.sleep(for: .seconds(12)) }
                    catch { return }
                    timedOut = true
                    session.close()
                }
                defer {
                    timer.cancel()
                    session.close()
                }
                do {
                    try await withTaskCancellationHandler {
                        try await session.start()
                        _ = try await session.receive()
                    } onCancel: {
                        Task { @MainActor in session.close() }
                    }
                    if !Task.isCancelled { status = "已收到火山语音服务的响应。" }
                } catch {
                    if !Task.isCancelled {
                        status = timedOut ? "语音连接测试超时。" : error.localizedDescription
                    }
                }
            } catch {
                if !Task.isCancelled { status = error.localizedDescription }
            }
        }
    }
}
