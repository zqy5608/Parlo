# Parlo

[English](README.md)

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
![Platform](https://img.shields.io/badge/platform-iOS%2026%2B-black)
![Swift](https://img.shields.io/badge/Swift-6-F05138.svg)
![Version](https://img.shields.io/badge/version-0.1.0-lightgrey)

Parlo 是一个原生 iOS 大模型客户端。它实现 OpenAI Chat Completions、OpenAI Responses、Anthropic Messages 和 Google Gemini，也可以在不需要 API Key 的情况下使用 Apple 端侧模型。回复以流式写入 SwiftUI 聊天界面，并渲染 Markdown、代码、表格和公式。

名字来自意大利语 *parlo*（“我说”）。

这是一个早期个人项目（版本 0.1.0）。[路线图](docs/ROADMAP.md)里到第七阶段的功能已经在当前代码里。仓库里还没有 App Store 上架信息、持续集成，也没有应用截图。

功能和交互参考 [Kelivo](https://github.com/Chevey339/kelivo)。Parlo 是独立的 SwiftUI 实现，不包含 Kelivo 的源代码。见[第三方代码](#第三方代码)。

## 截图

<!-- TODO: 截图。仓库里还没有应用界面图片。在真机或模拟器上截取下面这些画面，放到 docs/screenshots/。不要提交露出真实 API Key 的画面。 -->

待补：

1. iPhone 上的对话列表，包含一条置顶对话。
2. 正在回复的聊天：流式 Markdown、代码块，以及可折叠的推理过程。
3. 服务商设置。密钥框里只填占位符，例如 `test-key`。
4. iPad 或宽窗口上的同一聊天，能看到分栏。
5. 可选：工具调用审批、主屏幕小组件、分享面板。

## 状态

| 方面 | 当前代码里已有 | 实际限制 |
| --- | --- | --- |
| 聊天 | 流式回复、停止、重新生成、复制；用 [Textual](https://github.com/gonzalezreal/textual) 渲染 Markdown；推理过程可折叠；自动生成标题 | 尚未发布的界面，仓库里没有截图。 |
| 布局 | iPhone 导航栈、iPad 分栏、可调大小的窗口。草稿保存在对话上。 | 布局只看视图拿到的尺寸。 |
| 服务商 | OpenAI Chat Completions、OpenAI Responses、Anthropic、Gemini、Apple Foundation Models。常见云端服务有预设，也包含 Ollama 和 LM Studio。一个服务商可以有多把 Key，也可以自定义请求头和请求体。 | Key 由使用者自己提供，应用不代转发。 |
| Responses 后台模式 | 连接断开后服务器可以自己把回复写完，应用从最后一个事件接着取。 | 其他服务商只能靠下面的系统后台任务保住连接。 |
| 助手 | 系统提示词、模型、采样、上下文长度、快捷短语、分支、搜索、置顶、移动对话、上下文压缩 | — |
| 工具 | 网页搜索、MCP（Streamable HTTP 和 SSE）、向用户提问、日历、提醒事项、定位、天气、健康、剪贴板、生图、记忆、Skills | iOS 不能拉起子进程，所以没有 MCP stdio。天气用 Open-Meteo。 |
| 工作区 | 沙盒内文件、JavaScriptCore、可选的 SSH（连到使用者自己的电脑） | SSH 支持 Ed25519 和 ECDSA P-256。RSA 和带口令的私钥会被拒绝。 |
| 语音和文件 | 图片、PDF、文档、端侧 OCR、语音输入和朗读、端侧或模型翻译 | — |
| 记忆 | 对话后提取、编辑和合并，世界书，指令注入，`SKILL.md` | — |
| 备份 | 通过“文件”应用把备份放进 iCloud Drive，以及 WebDAV 和 S3（自己实现 SigV4，不引入 AWS SDK） | 这是文件备份，不是 CloudKit 同步。 |
| 系统集成 | 分享扩展、App Intents（提问、新建聊天、打开聊天）、小组件、控制中心、用量统计 | 离开应用后继续生成用的是 `BGContinuedProcessingTask` 和系统自带的进度界面。模拟器提交这个任务会失败，应用会退回到 `beginBackgroundTask`。 |

详细清单（中文）在 [docs/ROADMAP.md](docs/ROADMAP.md)。

## 架构

```
Parlo/            SwiftUI 应用
  App/            入口、根视图、每个窗口的导航状态
  Core/Models/    SwiftData 模型（每个都有稳定的 UUID）
  Core/Services/  ChatEngine、Keychain、备份、语音
  Core/Tools/     工具目录和设备工具
  Features/       聊天、对话列表、设置、App Intents
  Shared/         通用 SwiftUI 组件和预览数据
ParloKit/         Swift 包：协议、流式解析、存储、SSH
ParloWidgets/     小组件和“新建聊天”控制
ParloShare/       分享扩展
Shared/           App Group、收件箱、小组件快照、链接
```

所有服务商都转成同一套流式事件（`StreamEvent`：文本、推理、工具调用、图片、用量）。整个应用共用一个 `ChatEngine`，负责发送、写入流、停止和生成标题。`URLSession` 的字节流交给 ParloKit 里的 SSE 解析器。对话存在 SwiftData 里；关系数组是无序的，需要顺序时会显式排序。密钥只进 Keychain。

小组件和分享扩展是单独的 target，通过 App Group `group.com.bo0lean.parlo` 交换数据：小组件读 `widget-snapshot.json`，分享扩展把内容写进 `Inbox/`。`parlo://new`、`parlo://chat/<id>` 和 `parlo://inbox` 用来打开应用。

ParloKit 不依赖 SwiftUI 和 SwiftData，可以在 Mac 上用 `swift test` 测试。网络和流式解析放在 `nonisolated` 代码或单独的 actor 里。应用使用 Swift 6，默认 actor 隔离是 `MainActor`，状态用 Observation（`@Observable`）。

## 环境要求

- Xcode 27.2 或更高（Swift 6.4）
- iOS 26.0 或更高
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)：`brew install xcodegen`

`Parlo.xcodeproj` 由工程描述生成，不提交到 git。

## 构建

```bash
cp Config/Signing.local.xcconfig.example Config/Signing.local.xcconfig
# 真机构建：在这个文件里填 DEVELOPMENT_TEAM。模拟器可以不填。

xcodegen generate
open Parlo.xcodeproj
```

命令行：

```bash
xcodebuild -scheme Parlo -destination 'generic/platform=iOS Simulator' build
xcodebuild -scheme Parlo -destination 'platform=iOS Simulator,name=模拟器名' test
```

模拟器名称用 `xcrun simctl list devices` 查看。改了 `project.yml`，或增删了源文件之后，要重新运行 `xcodegen generate`。构建设置只改 `project.yml`；只在 Xcode 里改的设置，下次生成会丢失。

Bundle ID 前缀 `com.bo0lean` 是作者自己的。换一个开发者账号在真机上运行时，要一起改 `project.yml`、`Shared/AppGroup.swift`，以及所有引用 `com.bo0lean.parlo` 的地方（entitlements、`Info.plist`、Keychain service、后台任务标识）。

在 exFAT 上构建会在文件旁边生成 `._*`，导致代码签名失败。请在普通磁盘上生成工程并构建。`project.yml` 已经把这些文件排除在 target 之外。

## 配置和密钥

API Key 在应用的服务商设置里填写。`KeychainStore` 把它们存成 Keychain 里的通用密码。仓库、`.env` 和 xcconfig 都不读取 Key。

不想用真实 Key 时：

```bash
python3 tools/mock_server.py
```

添加服务商：Base URL 填 `http://localhost:8765/v1`，API Key 填 `test-key`，然后拉取模型。

- 模型 `mock-reasoner` 会先返回推理过程。
- 消息里带 `slow` 会慢速返回，方便试停止。
- 消息里带 `fail` 会返回 HTTP 500。
- 这个假服务接受 OpenAI Responses 的 `background: true`。其他协议（Anthropic、Gemini、图片、语音）写在 `tools/mock_server.py` 开头的说明里。

本地备份假服务（账号写在文件开头，只监听本机）：

```bash
python3 tools/mock_storage_server.py
```

WebDAV 是 `http://127.0.0.1:8767/backups/`。S3 是 `http://127.0.0.1:8768`。

Apple Intelligence 不需要 Key。系统模型可用时，它会作为一个端侧服务商出现。

## 测试

ParloKit（不需要模拟器）：

```bash
swift test --package-path ParloKit --scratch-path "$TMPDIR/parlokit-build"
```

这个包里是协议、流式解析、备份、MCP、搜索、工作区和 SSH 的测试（Swift Testing）。`ParloTests` 覆盖模型选择、存储和系统集成，用上面的 Xcode 测试命令运行。

连同假服务测试 Responses 后台模式：

```bash
python3 tools/mock_server.py
TEST_RUNNER_PARLO_MOCK_TEST=1 xcodebuild -scheme Parlo \
  -destination 'platform=iOS Simulator,name=模拟器名' test \
  -only-testing:ParloTests/BackgroundReplyTests
```

备份集成测试需要假存储服务：

```bash
python3 tools/mock_storage_server.py
PARLO_STORAGE_TEST=1 swift test --package-path ParloKit --scratch-path "$TMPDIR/parlokit-build"
```

命令行构建不会自动更新字符串表。加了界面字符串之后，用 `python3 tools/sync_strings.py <DerivedData>` 对照。

Siri、快捷指令和分享扩展需要真机。模拟器里没有“快捷指令”。`BGContinuedProcessingTask` 在模拟器上提交失败是正常现象。

## 第三方代码

Parlo 自己的代码使用 [MIT 许可证](LICENSE)。依赖由 Swift Package Manager 拉取，没有复制进这个仓库：

| 包 | 用途 | 许可证 |
| --- | --- | --- |
| [Textual](https://github.com/gonzalezreal/textual) 0.5.x | Markdown 渲染 | MIT |
| [swift-nio](https://github.com/apple/swift-nio) | SSH 用的网络层 | Apache-2.0 |
| [swift-nio-ssh](https://github.com/apple/swift-nio-ssh) | SSH | Apache-2.0 |
| [swift-crypto](https://github.com/apple/swift-crypto) | SSH 密钥 | Apache-2.0 |

MIT 项目依赖这些包与它们的许可证兼容。版权声明留在 SwiftPM 检出的包里。

[Kelivo](https://github.com/Chevey339/kelivo) 使用 AGPL-3.0。这里只参考它的功能和交互。不要把 Kelivo 的源代码复制、翻译或改写进本仓库。界面遵循 iOS 人机界面指南和 Liquid Glass，不照搬 Kelivo 的 Material 3 外观。

## 作者

Qingyi Zhao（Daniel）— [github.com/zqy5608](https://github.com/zqy5608)

## 许可证

[MIT](LICENSE) © 2026 Qingyi Zhao
