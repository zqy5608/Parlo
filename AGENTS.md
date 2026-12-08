# AGENTS.md

## 项目概况

Parlo 是一个原生 iOS 大模型客户端，用 SwiftUI + SwiftData 编写，最低支持 iOS 26。功能和交互参考 [Kelivo](https://github.com/Chevey339/kelivo)（Flutter 写的跨平台客户端），路线图在 `docs/ROADMAP.md`。

## 与 Kelivo 的关系

- Kelivo 使用 **AGPL-3.0** 许可证。**不要复制、翻译或改写 Kelivo 的源代码**，只参考它的功能、交互行为和产品设计。
- 视觉上遵循 iOS 人机界面指南和 Liquid Glass，不照搬 Kelivo 的 Material 3 外观。

## 工程

- 工程由 XcodeGen 从 `project.yml` 生成，`Parlo.xcodeproj` 不提交。构建设置只在 `project.yml` 里改，改完运行 `xcodegen generate`；在 Xcode 界面里改的设置下次生成时会丢失。
- 增删源文件后也要重新运行 `xcodegen generate`。
- 项目放在 exFAT 硬盘上，macOS 会在每个文件旁边生成 `._*` 文件。`project.yml` 和 `.gitignore` 已经排除了它们，新增的 target 也要加上同样的 `excludes`。
- 应用图标是 Icon Composer 文件 `Parlo/Resources/AppIcon.icon`，图形在 `Assets/glyph.svg`。用 Xcode 自带的 Icon Composer 打开修改；要预览浅色、深色、着色、透明各个外观，用 Icon Composer 里的 `ictool` 导出 PNG（`ictool AppIcon.icon --export-image --platform iOS --rendition Dark ...`）。
- 同样因为 exFAT：构建产物（`swift test` 的 `.build`、xcodebuild 的 DerivedData）要放在内置磁盘上，否则 `._*` 文件会混进产物，导致代码签名失败。

## 常用命令

```bash
xcodegen generate
xcodebuild -scheme Parlo -destination 'generic/platform=iOS Simulator' build
xcodebuild -scheme Parlo -destination 'platform=iOS Simulator,name=<模拟器名>' test   # 用 xcrun simctl list devices 查看可用名称
swift test --package-path ParloKit --scratch-path "$TMPDIR/parlokit-build"
python3 tools/mock_server.py   # 本地假服务：http://localhost:8765/v1，Key 是 test-key
```

## 架构

- **目录**：`Parlo/App`（入口）、`Parlo/Core`（模型和服务，与界面无关）、`Parlo/Features/<功能>`（界面）、`Parlo/Shared`（通用组件）。
- **ParloKit**：本地 Swift 包，放不依赖 SwiftUI 和 SwiftData 的纯逻辑：协议适配器、SSE 解析、请求构造、文本清理。包内默认非隔离，可以在 macOS 上直接 `swift test`。能放进 ParloKit 的逻辑就放进去，测试也写在那里。
- **状态**：SwiftUI + Observation（`@Observable`），不用 `ObservableObject`。
- **持久化**：SwiftData。关系数组是无序的，需要顺序时显式排序。每个模型都有一个稳定的 `id: UUID`，供备份和导出使用。
- **并发**：Swift 6 语言模式，默认 actor 隔离为 `MainActor`。网络请求、流式解析等耗时工作放在 `nonisolated` 代码或独立的 actor 里，不要阻塞主线程。
- **密钥**：API Key 只存 Keychain，不放 SwiftData 或 UserDefaults。
- **模型接入**：所有服务商把各自的协议转换成同一套流式事件（`StreamEvent`：文本、推理、用量，以后加工具调用），上层只处理这套事件。新增服务商只需要在 ParloKit 里加一个适配器。目前只有 OpenAI Chat Completions。
- **聊天引擎**：`ChatEngine` 每个应用一份，负责发送、流式写入、停止和生成标题，按对话记录哪些在生成中。界面导航状态（`AppNavigation`）每个窗口一份。
- **Markdown**：用 Textual（`StructuredText`）渲染。它还没到 1.0，`project.yml` 里只允许补丁版本升级，升级小版本时要检查 API 变化。
- **可调大小的窗口**：应用要能在 iPhone Duo 折叠和展开、iPad 分屏、多窗口下正常工作。布局只根据视图自己拿到的尺寸和 size class 决定，不读 `UIScreen.main`、设备方向或设备类型。正文宽度用 `ChatView.readableWidth` 限制。会随窗口变化丢失的界面状态（比如输入框草稿）要存在模型里。

## 代码约定

- 选择能完整满足当前需求的最简单实现，不做预留式的抽象和配置。
- 一层一层往上加：每个阶段结束时应用都能正常使用，不拿可用的产品换半成品。
- 优先用 Apple 自带框架。只有在明显降低复杂度时才引入第三方包，并且优先选维护活跃的库。
- 图标用 SF Symbols；优先使用系统组件。
- 界面字符串用英文写在代码里，由 `Localizable.xcstrings` 管理，再补充简体中文翻译。
- 纯逻辑用 Swift Testing 写单元测试，覆盖改动到的行为。
