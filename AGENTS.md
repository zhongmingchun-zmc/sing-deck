# SingDeck — AGENTS.md

> 本文件是 SingDeck 项目的核心开发规范。所有 AI Agent 在执行任何开发任务前，必须先阅读并遵守本文件。未经用户明确同意，不得擅自改变项目技术路线或扩大开发范围。

# 1. 项目定位

## 1.1 项目介绍

SingDeck 是一款面向 macOS 的原生 sing-box 图形客户端。

通过原生 macOS 用户界面管理 sing-box 代理内核，为用户提供配置管理、代理节点管理、连接监控、流量统计和系统代理控制等功能。

产品目标：

- 提供原生 macOS 使用体验。
- 提供简洁、现代、专业的 UI。
- 实现稳定可靠的 sing-box 内核管理。
- 提供直观的节点、连接和流量管理能力。
- 保持清晰、易维护、可扩展的项目架构。

## 1.2 项目基本信息

| 项目 | 规定 |
|---|---|
| 项目名称 | SingDeck |
| 目标平台 | macOS only |
| 开发语言 | Swift |
| UI 框架 | SwiftUI |
| IDE | Xcode |
| 代理内核 | sing-box |
| 架构模式 | MVVM + Service Layer |
| 版本管理 | Git |

## 1.3 不可变更的技术约束

1. 项目只开发 macOS 版本。
2. 必须使用 Apple 原生 SwiftUI 开发全部主要 UI。
3. 不允许使用 Flutter、React Native、Electron、Tauri 等跨平台 UI 框架。
4. 不允许使用 WebView、HTML、CSS、JavaScript 实现主要界面。
5. sing-box 作为独立进程运行，由应用负责管理。
6. 使用 sing-box 实际支持的 Clash API 获取相关数据。
7. 采用 MVVM + Service Layer 架构。
8. MVP 阶段保持单一 Xcode Target。
9. 优先保证核心功能稳定，不提前开发非必要功能。

AppKit 仅允许用于 SwiftUI 无法合理实现的 macOS 原生系统能力，不得替代 SwiftUI 主界面。

---

# 2. 技术规范

## 2.1 开发技术

- Swift：使用当前稳定版 Xcode 支持的 Swift。
- SwiftUI：主要 UI 框架。
- AppKit：必要时补充 macOS 系统能力。
- Swift Concurrency：使用 async/await、Task、Actor 管理异步任务。
- Foundation：进程、文件、JSON 等基础能力。
- URLSession：HTTP 和 WebSocket 通信。
- UserDefaults：轻量级偏好设置。
- SQLite：仅在确有历史数据持久化需求时引入，MVP 不强制使用。

## 2.2 系统兼容性

- 开发前检查当前 Xcode 版本。
- 确定最低支持的 macOS 版本，并统一设置 Deployment Target。
- 不得使用目标系统不支持的 API。
- 使用系统 API 前，确认对应的权限、签名和 Entitlements 要求。
- 不得擅自假设应用具备管理员权限或 Network Extension 权限。

## 2.3 代码规范

- 遵循 Swift 官方命名习惯。
- 类型、协议、枚举使用 UpperCamelCase。
- 变量、方法使用 lowerCamelCase。
- 避免超大 View、超大 ViewModel 和超大 Service。
- 复杂业务逻辑必须拆分为独立方法或类型。
- 优先使用协议抽象外部依赖。
- 避免不必要的第三方依赖。
- 不允许通过大量注释掩盖糟糕的代码结构。
- 不允许为了通过编译而删除必要功能或绕过错误。

---

# 3. 项目架构

采用：

**MVVM + Service Layer + Infrastructure Layer**

整体调用关系：

```text
SwiftUI Views
      |
      v
ViewModels
      |
      v
Application Services
      |
      v
Infrastructure
      |
      v
macOS APIs / sing-box Core
```

## 3.1 Presentation Layer

负责：

- SwiftUI 页面。
- UI 组件。
- 页面导航。
- 用户交互。
- UI 状态展示。

禁止在 View 中直接管理 Process、编写复杂网络请求或处理复杂业务逻辑。

## 3.2 ViewModel Layer

负责：

- 管理页面状态。
- 接收用户操作。
- 调用 Service。
- 将业务结果转换为 UI 状态。
- 处理加载、错误、空数据等状态。

## 3.3 Service Layer

负责：

- 代理控制。
- 配置管理。
- 节点管理。
- 连接数据管理。
- 系统代理控制。

## 3.4 Infrastructure Layer

负责：

- sing-box 进程管理。
- Clash API 请求。
- WebSocket 通信。
- JSON 配置读写。
- 日志读取。
- 文件系统操作。
- macOS 系统接口封装。

---

# 4. 项目目录结构

初期使用一个 Xcode Target，暂不拆分多个 Swift Package。

```text
SingDeck/
│
├── App/
│   ├── SingDeckApp.swift
│   ├── AppState.swift
│   └── AppRouter.swift
│
├── Core/
│   ├── Models/
│   ├── Protocols/
│   ├── Errors/
│   └── Utilities/
│
├── Features/
│   ├── Dashboard/
│   │   ├── Views/
│   │   └── ViewModels/
│   │
│   ├── Profiles/
│   │   ├── Views/
│   │   └── ViewModels/
│   │
│   ├── Proxies/
│   │   ├── Views/
│   │   └── ViewModels/
│   │
│   ├── Connections/
│   │   ├── Views/
│   │   └── ViewModels/
│   │
│   └── Settings/
│       ├── Views/
│       └── ViewModels/
│
├── Services/
│   ├── ProxyService.swift
│   ├── ProfileService.swift
│   ├── ConnectionService.swift
│   └── SystemProxyService.swift
│
├── Infrastructure/
│   ├── SingBox/
│   │   ├── SingBoxManager.swift
│   │   ├── SingBoxProcess.swift
│   │   ├── SingBoxConfig.swift
│   │   └── SingBoxLogReader.swift
│   │
│   ├── API/
│   │   └── SingBoxAPIClient.swift
│   │
│   └── Storage/
│       └── FileStorage.swift
│
├── DesignSystem/
│   ├── Components/
│   ├── Colors/
│   └── Typography/
│
└── Resources/
    ├── sing-box/
    ├── ConfigTemplates/
    └── Assets.xcassets/
```

目录可以根据实际开发需要调整，但必须保持职责清晰。

禁止为了追求目录数量而过度拆分，也禁止将所有业务代码集中在少数几个文件中。

---

# 5. MVP 功能范围

第一版只实现以下五个功能模块及核心基础服务。

## 5.1 Dashboard

展示：

- sing-box 内核运行状态。
- 当前代理状态。
- 当前节点或策略组。
- 实时上传速度。
- 实时下载速度。
- 累计上传流量。
- 累计下载流量。
- 最近活动连接。

要求：

- 数据必须来自真实内核或 API。
- 不允许使用模拟数据冒充真实数据。
- 内核停止时必须显示明确的未连接状态。
- 数据获取失败时必须展示错误状态。

## 5.2 Profiles

实现：

- 导入 JSON 配置。
- 展示配置列表。
- 切换配置。
- 删除配置。
- 展示当前配置。
- 配置备份。

要求：

- 检查 JSON 格式。
- 使用当前 sing-box 内核执行配置校验。
- 校验失败时展示具体错误。
- 不允许未经用户确认覆盖原始配置。
- 切换配置前必须校验。
- 配置变更需要明确处理内核重启。

## 5.3 Proxies

实现：

- 展示代理节点。
- 展示策略组。
- 切换节点。
- 查看节点延迟。
- 展示当前选中节点。

要求：

- 使用当前 sing-box 版本实际支持的 Clash API。
- 节点切换必须反馈真实执行结果。
- 延迟测试失败时展示失败状态。
- 不得伪造节点或延迟数据。
- API 不支持的能力不得假装实现。

## 5.4 Connections

展示：

- 连接 ID。
- 网络协议。
- 来源地址。
- 目标地址。
- 域名。
- 命中规则。
- 出站信息。
- 上传流量。
- 下载流量。

实现：

- 获取活动连接。
- 手动刷新。
- 关闭指定连接（仅在当前内核 API 支持时实现）。

## 5.5 Settings

实现：

- sing-box 内核路径和版本信息。
- 当前配置路径。
- macOS 系统代理开关。
- 日志查看入口。
- 应用基础信息。

系统代理必须通过 macOS 原生系统能力实现，不能仅修改 UI 状态。

---

# 6. sing-box 内核管理

## 6.1 运行方式

sing-box 作为独立可执行文件运行。

使用 Foundation.Process 管理进程。

基础命令：

```bash
sing-box check -c config.json
sing-box run -c config.json
```

具体参数必须根据实际集成的 sing-box 版本验证。

必须支持：

- 指定配置文件。
- 指定工作目录。
- 捕获标准输出。
- 捕获标准错误。
- 记录进程退出状态。
- 正确终止进程。
- 处理异常退出。

## 6.2 用户数据目录

统一使用：

```text
~/Library/Application Support/SingDeck/
│
├── core/
│   └── sing-box
│
├── configs/
│   ├── active.json
│   └── backup/
│
├── profiles/
├── logs/
└── cache/
```

`.app/Contents/Resources` 仅用于随应用分发的只读资源。

运行期间产生的用户数据、日志和配置不得写入 `.app` 包内部。

## 6.3 进程状态

必须建立明确的状态模型：

```text
Stopped
   |
   v
Starting
   |
   v
Running
   |
   v
Stopping
   |
   v
Stopped
```

额外处理：

- Failed
- UnexpectedExit

要求：

- 不允许同一时间重复启动多个受管理实例。
- 停止操作必须正确回收进程。
- 进程异常退出时更新 UI 状态。
- 不得在主线程执行阻塞操作。
- 进程生命周期由统一的 SingBoxManager 管理。

---

# 7. Clash API 接入

通过 sing-box 配置中的 Clash API 能力获取相关数据。

开发前必须确认：

1. 当前 sing-box 版本。
2. Clash API 是否启用。
3. API 监听地址和端口。
4. API 是否配置认证密钥。
5. 需要使用的接口是否真实存在。
6. 实际响应的数据结构。

重点验证：

- 代理节点列表。
- 策略组。
- 节点选择。
- 延迟测试。
- 活动连接。
- 流量统计。
- WebSocket 实时数据。

要求：

- 根据实际 API 响应建立 Swift Model。
- 使用统一 API Client。
- 处理超时、认证失败、连接断开和数据解析失败。
- 对 WebSocket 断线设计重连机制。
- 不得假定 sing-box 支持 Mihomo 的全部 API。
- 不得使用固定数据冒充真实 API 响应。

---

# 8. SwiftUI UI 设计规范

设计方向：

**简洁、现代、专业，符合 macOS 原生应用的视觉和交互习惯。**

## 8.1 主窗口

使用 NavigationSplitView 实现主导航。

```text
┌──────────────────────────────────────────────┐
│ macOS Window                                 │
├──────────────┬───────────────────────────────┤
│              │                               │
│  Dashboard   │                               │
│              │                               │
│  Profiles    │         Main Content          │
│              │                               │
│  Proxies     │                               │
│              │                               │
│  Connections │                               │
│              │                               │
│  Settings    │                               │
│              │                               │
└──────────────┴───────────────────────────────┘
```

## 8.2 UI 要求

- 使用 SwiftUI 原生组件。
- 使用 SF Symbols 作为主要图标。
- 统一颜色、间距、圆角、字体和组件样式。
- 支持 macOS 浅色和深色模式。
- 适配不同窗口尺寸。
- 保持信息层级清晰。
- 避免过度装饰和无意义动画。
- 重要状态必须清晰可见。
- 统一处理加载、空状态、错误状态。

通用组件统一放入 DesignSystem，禁止在多个页面重复实现相同组件。

---

# 9. 开发阶段

必须按阶段开发。每个阶段完成并通过验收后，才能进入下一阶段。

## Phase 1：项目初始化

任务：

- 检查当前 Xcode 工程。
- 建立基础目录。
- 创建主窗口。
- 实现 NavigationSplitView。
- 创建五个基础页面。
- 建立 DesignSystem。
- 完成基础页面导航。

验收：

- 项目正常编译。
- 应用正常启动。
- 页面可以切换。
- 浅色和深色模式正常。
- 没有明显布局问题。

## Phase 2：内核管理

任务：

- 实现 SingBoxManager。
- 实现 Process 启动和停止。
- 实现配置路径管理。
- 实现配置校验。
- 实现日志捕获。
- 实现进程状态管理。

验收：

- 能启动真实 sing-box。
- 能正确停止进程。
- 配置错误能够展示。
- 异常退出能够被检测。

## Phase 3：配置管理

任务：

- JSON 导入。
- 配置列表。
- 配置切换。
- 配置备份。
- 配置校验。

验收：

- 可以导入真实配置。
- 可以切换配置。
- 错误配置不会启动。
- 不会意外覆盖原始配置。

## Phase 4：API 接入

任务：

- 实现 HTTP Client。
- 实现 WebSocket Client。
- 实现节点 Model。
- 实现连接 Model。
- 实现流量数据获取。
- 实现错误处理和重连。

验收：

- 能获取真实节点。
- 能获取真实连接。
- 能获取真实流量。
- API 断开时能够显示错误状态。

## Phase 5：核心 UI 联调

任务：

- 完成 Dashboard。
- 完成 Profiles。
- 完成 Proxies。
- 完成 Connections。
- 完成 Settings。
- 接入真实业务数据。

验收：

- 页面数据与真实内核一致。
- 节点切换实际生效。
- 流量数据能够刷新。
- 连接信息能够正常展示。
- UI 状态与内核状态一致。

## Phase 6：系统代理

任务：

- 调研 macOS 原生系统代理能力。
- 实现代理状态读取。
- 实现代理开启和关闭。
- 保存原始代理设置。
- 实现异常退出时的恢复机制。

验收：

- 开启系统代理后能够通过代理访问网络。
- 关闭系统代理后能够恢复原始状态。
- 操作失败时不能显示成功。
- 应用退出后不能留下错误的系统代理状态。

TUN 模式不属于本次 MVP 必做范围，后续单独设计和验证。

---

# 10. Agent 开发规则

所有 Agent 必须遵守：

1. 开发前先阅读本文件。
2. 先检查现有项目文件和 Git 状态。
3. 不得覆盖或删除用户已有代码。
4. 修改前先理解相关模块。
5. 一次只处理一个明确的阶段任务。
6. 优先小步实现可编译、可运行的代码。
7. 每完成一个阶段必须执行编译检查。
8. 重要业务逻辑必须包含错误处理。
9. 未经确认不得增加第三方依赖。
10. 未经确认不得修改技术路线。
11. 不得提前实现后续阶段的功能。
12. 遇到 API、版本或权限不确定的问题，先调查和验证。
13. 不允许用模拟数据冒充真实业务。
14. 不允许未经用户确认执行破坏性操作。
15. 不得自动进入下一阶段，必须等待用户确认。

## 每次任务完成后必须报告

- 本次完成的内容。
- 新增和修改的文件。
- 核心实现方式。
- 编译结果。
- 测试结果。
- 当前遗留问题。
- 下一阶段建议。

---

# 11. MVP 禁止开发范围

除非用户明确提出，否则不得主动开发：

- iOS、iPadOS、Windows、Android 版本。
- Flutter 或其他跨平台 UI。
- Rust 后端。
- AI Assistant。
- 自动化工作流。
- 插件系统。
- 多代理内核支持。
- 高级 DNS 分析。
- 复杂规则编辑器。
- TUN 网络接管。
- 其他与 MVP 无关的高级功能。

---

# 12. 最终交付验收

SingDeck MVP 必须达到以下标准：

1. 用户可以正常启动应用。
2. 用户可以导入 sing-box JSON 配置。
3. 应用可以校验配置。
4. 用户可以启动和停止 sing-box。
5. 应用可以正确展示内核运行状态。
6. 用户可以查看代理节点并切换节点。
7. 用户可以查看实时流量。
8. 用户可以查看活动连接。
9. 用户可以控制 macOS 系统代理。
10. 应用退出后能够正确处理进程和系统代理状态。

最终交付要求：

- 原生 SwiftUI 界面。
- 结构清晰的 Swift 代码。
- 真实可用的代理功能。
- 正确的进程生命周期管理。
- 完整的错误处理。
- 无明显资源泄漏。
- 可以正常编译、运行和测试。

**最终原则：先把 SingDeck 做成一个稳定、可靠、真正可用的 macOS sing-box 客户端，再逐步扩展高级功能。**
