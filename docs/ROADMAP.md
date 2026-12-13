# 路线图

English status of this list: [README](../README.md#status). The checklist below is in Chinese.

按阶段推进，每个阶段结束时应用都能正常使用。功能清单参考 Kelivo，实现方式换成 iOS 原生框架。

## Phase 0：项目骨架 ✅

- XcodeGen 工程、Swift 6、iOS 26
- SwiftData 模型：`Conversation`、`Message`
- 对话列表（新建、删除），聊天页（发送消息、本地保存）
- iPhone 上是导航栈，iPad 上是分栏

## Phase 1：最小可用聊天 ✅

目标：接上一个 OpenAI 兼容服务，能正常对话。

- 服务商设置：名称、Base URL、API Key（存 Keychain）、拉取模型列表
- 统一的流式事件类型，用 `URLSession.bytes` 解析 SSE（在本地包 `ParloKit` 里，带单元测试）
- 流式显示回复，支持停止、重新生成、复制
- Markdown 渲染（代码高亮、表格、LaTeX 公式）：用 [Textual](https://github.com/gonzalezreal/textual)
- 用模型自动生成对话标题
- 错误提示和重试
- 提前做了：显示 `reasoning_content` / `reasoning` 字段里的推理过程（可折叠）
- 适配 iPhone Duo 和可调大小的窗口：合上时是导航栈，展开时是分栏；正文限制在易读宽度内；草稿存在对话里，折叠、旋转时不会丢

## Phase 2：多服务商 ✅

- 原生协议：Anthropic Messages、Google Gemini、OpenAI Responses
- 可调推理强度
- 预设服务商列表、自定义请求头和请求体、一个服务商配多个 Key
- **Apple 端侧模型**（Foundation Models 框架）作为内置服务商：不用 Key，离线可用。这是原生应用独有的优势。

## Phase 3：助手与对话管理 ✅

- 助手：各自的系统提示词、模型、采样参数、上下文条数
- 快捷短语
- 回复的多个版本、对话分支
- 全部对话搜索、置顶、在助手之间移动对话
- 上下文压缩

## Phase 4：工具调用 ✅

- 通用的工具调用框架和审批界面
- 网页搜索：先接 2–3 个服务，显示引用来源
- MCP：Streamable HTTP 和 SSE（可用官方 Swift SDK）。iOS 不能启动子进程，所以**不支持 STDIO**。
- 向用户提问（选择题和开放问题）
- 设备工具：日历和提醒事项（EventKit）、定位（CoreLocation）、健康（HealthKit）、天气、剪贴板
- 实际做法：天气用 Open-Meteo（免 Key），没有用 WeatherKit，因为 WeatherKit 需要付费开发者账号的权限配置；MCP 用自己写的客户端，没引入官方 SDK

## Phase 5：多模态与语音 ✅

- 图片、PDF（PDFKit）、文档和代码文件作为输入；用 Vision 做 OCR
- 生图
- 语音合成：系统语音（AVSpeechSynthesizer）加云端服务
- 语音识别：SpeechAnalyzer（端侧）加云端服务
- 翻译：Translation 框架（端侧）或用模型翻译

## Phase 6：记忆与工作区 ✅

- 长期记忆：对话后自动提取、去重、合并，可浏览和编辑
- 世界书、指令注入
- Skills（`SKILL.md`）
- **工作区**：Kelivo 在 iOS 上用 iSH 跑了一个完整的 Linux 沙箱，原生应用很难照做。计划分三步：
  1. 先只做文件工具（读、写、编辑、列目录、glob、grep），限定在应用沙盒里的工作区文件夹内，完全原生。
  2. 用 JavaScriptCore 执行代码。
  3. 可选：通过 SSH 在用户自己的电脑或服务器上执行命令。
- 实际做法：SSH 基于 Apple 的 swift-nio-ssh，首次连接记住服务器密钥（TOFU）。支持密码、Ed25519 和 ECDSA P-256 密钥，不支持 RSA（swift-nio-ssh 没有实现）和带口令的私钥。没有用 Citadel，因为它依赖一个未经验证的 swift-nio-ssh 分叉。

## Phase 7：数据与系统集成 ✅

- 备份与恢复：iCloud、WebDAV、S3
- 分享扩展：从其他应用把文字和文件发给 Parlo
- App Intents / 快捷指令、小组件
- 后台继续生成（BGContinuedProcessingTask）和实时活动（Live Activities）
- 用量统计
- 实际做法：
  - iCloud 备份是把备份文件存到“文件”应用里的 iCloud Drive，没有接 CloudKit 同步。WebDAV 和 S3 自己实现（S3 用 SigV4 签名），不引入 SDK。
  - 实时活动用的是 BGContinuedProcessingTask 自带的系统进度界面，没有另外写 ActivityKit 的活动。系统只接受前台应用提交的任务，所以在回复开始时提交，而不是等离开应用时。这个任务只能在真机上提交；模拟器上会退回到 `beginBackgroundTask`，回复在后台通常还能再生成几十秒。
  - OpenAI Responses 服务商可以打开后台模式（`background: true`）：服务器自己把回复写完，连接断了从最后一个事件的序号接着取，应用关掉后下次打开也能接着取；点停止会让服务器也停下。其他服务商的接口没有这个功能，只能靠上面的后台任务保持连接。
  - App Intents：问 Parlo（直接返回回复，Siri 可以朗读）、新建聊天、打开聊天，加上对应的 Siri 和聚焦短语。小组件有主屏幕的三种尺寸和锁屏的三种样式，还有一个控制中心按钮。
  - 分享扩展把内容写进 App Group 里的收件箱文件夹，应用下次打开时把它变成一个新聊天，草稿里带着文字和附件。

## 设计方向

- 遵循 iOS 人机界面指南，使用 Liquid Glass 和系统组件。
- 借鉴 Kelivo 的信息密度和交互：输入栏里的模型选择器和功能开关、侧边对话列表、消息操作菜单。
- 不照搬 Kelivo 的 Material 3 外观。
