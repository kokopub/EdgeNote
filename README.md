# EdgeNote

EdgeNote 是 macOS 的贴边笔记工具。点击屏幕边缘把手、菜单栏图标，或按全局快捷键 `⌃⌥ Space`，即可显示或收起侧栏。侧栏获得焦点时也可以按 Esc 收起。

- 在应用内按 `⌘N`，或从任意应用按默认全局快捷键 `⌃⌥N` 新建笔记。卡片内容自动保存，点带对号的「完成」收起卡片。
- 点卡片打开可缩放的编辑窗口。右键选「在卡片中编辑」可直接修改卡片。
- 大编辑窗口右下角可切换「Markdown」和「大纲」。大纲中可展开、折叠和勾选任务。每条笔记记住自己的模式，也可以从菜单设置新笔记默认模式。
- 在正文里用 `⌘⇧L` 将当前行设为任务，点击 `[ ]` 或 `[x]` 切换完成状态，也可以用 `⌘↩`。右键菜单可将当前行设为普通列表项。列表中按 `Tab` / `⇧Tab` 调整层级，按回车继续列表。
- 在侧栏用 `↑`／`↓` 选择笔记，按 `↩` 打开，按 `⌘⌫` 删除所选笔记。
- 卡片内和大编辑窗口底部都可以开始或结束语音输入。转写会在正文光标处实时显示，结束后自动保存，取消会撤掉本次转写。录音最多持续 60 秒。关闭正在编辑的卡片或大窗口、收起侧栏里的卡片时，会立即结束对应录音并保存已收到的文字。
- 在顶部菜单的「EdgeNote → 设置…」按「侧栏」「快捷键」「语音」分项配置。「侧栏」分项可选择主显示器或跟随鼠标、开启悬停展开，并设置主题色和高度。通过「笔记 → 将侧栏移到主显示器」可立即移动。鼠标按住卡片向左拖，或用触控板向左滑，露出「删除」后点击即可删除。

## 安装

从 [GitHub Releases](https://github.com/kokopub/EdgeNote/releases) 下载 `.dmg`，打开磁盘映像后把 `EdgeNote.app` 拖到「应用程序」。需要 macOS 14 或更新版本。

## 从源码运行

用 Xcode 16 或更高版本打开 `EdgeNote.xcodeproj`。

```sh
xcodebuild -scheme EdgeNote -destination 'platform=macOS,arch=arm64' -derivedDataPath DerivedData build
open DerivedData/Build/Products/Debug/EdgeNote.app
```

## 配置语音

在豆包语音控制台为已开通的流式语音识别服务申请 API Key。打开「EdgeNote → 设置… → 语音」，点「添加配置」填写名称、API Key 和 Resource ID，也可点已有配置的名称修改。用「设为使用」切换录音所用的配置，每次只启用一套。原先的语音设置会显示为「火山语音」。默认 Resource ID 为 `volc.seedasr.sauc.duration`。首次录音需要允许麦克风访问。

密钥保存在 EdgeNote 的 macOS 钥匙串条目。麦克风音频通过 WebSocket 发送给火山语音进行实时识别，本机笔记存放在 `~/Library/Application Support/EdgeNote/Notes.json`。

[豆包语音 API Key 管理](https://console.volcengine.com/speech/new/setting/apikeys?projectName=default) · [火山流式语音识别文档](https://www.volcengine.com/docs/6561/1354869?lang=zh)
