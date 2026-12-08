# Parlo

一个原生 iOS 大模型客户端。功能和交互参考开源项目 [Kelivo](https://github.com/Chevey339/kelivo)，代码完全自己编写，用 SwiftUI + SwiftData 实现。

> 名字来自意大利语 *parlo*（"我说"）。

## 当前状态

Phase 1：最小可用聊天。可以接入任何兼容 OpenAI Chat Completions 的服务（包括 Ollama、LM Studio 等本地服务），流式显示回复，渲染 Markdown、代码和公式，显示推理过程，自动生成对话标题。支持 iPhone、iPad 和 iPhone Duo。

完整计划见 [docs/ROADMAP.md](docs/ROADMAP.md)。

## 环境要求

- Xcode 27.2 或更高（Swift 6.4）
- iOS 26.0 或更高
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)：`brew install xcodegen`

## 构建

`Parlo.xcodeproj` 由 `project.yml` 生成，不提交到 git。第一次拉取代码、或改了 `project.yml`、或增删了文件之后，都要重新生成：

```bash
xcodegen generate
open Parlo.xcodeproj
```

命令行构建和测试：

```bash
xcodebuild -scheme Parlo -destination 'generic/platform=iOS Simulator' build
xcodebuild -scheme Parlo -destination 'platform=iOS Simulator,name=<模拟器名>' test   # 用 xcrun simctl list devices 查看可用名称
```

与界面无关的逻辑（流式协议解析、请求构造、标题清理）在本地包 `ParloKit` 里，可以不开模拟器直接测试。项目放在 exFAT 硬盘上时，构建目录要放到内置磁盘，否则测试包签名会失败：

```bash
swift test --package-path ParloKit --scratch-path "$TMPDIR/parlokit-build"
```

`project.yml` 里的 `DEVELOPMENT_TEAM` 和 Bundle ID 前缀 `com.bo0lean` 是作者自己的。用别的开发者账号在真机上运行时，把这两项换成自己的，App Group（`Shared/AppGroup.swift` 和 `project.yml`）也要一起改。

## 不用真实 API Key 试用

`tools/mock_server.py` 是一个本地的假服务，会流式返回一段带标题、表格、代码和公式的回复：

```bash
python3 tools/mock_server.py
```

在应用里添加服务商：Base URL 填 `http://localhost:8765/v1`，API Key 填 `test-key`，然后点「Fetch Models」。模型选 `mock-reasoner` 会先返回推理过程；消息里带 `slow` 会慢速返回，方便测试停止；带 `fail` 会返回 500 错误。

## 目录结构

```
Parlo/
  App/            应用入口、根视图、每个窗口的导航状态
  Core/Models/    SwiftData 数据模型
  Core/Services/  聊天引擎、Keychain、模型选择
  Features/       按功能划分的界面（Chat、Conversations、Settings）
  Shared/         通用组件和预览数据
  Resources/      应用图标（AppIcon.icon）、颜色资源、字符串目录、Info.plist
ParloKit/         本地 Swift 包：与界面无关的协议和解析逻辑
ParloTests/       应用的单元测试（Swift Testing）
tools/            开发用的本地假服务
docs/             路线图等文档
project.yml       XcodeGen 工程配置
```

开发约定见 [AGENTS.md](AGENTS.md)。
