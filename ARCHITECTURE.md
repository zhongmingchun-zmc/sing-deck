# SingDeck 工程与代码架构

> 更新时间：2026-11-30
>
> 当前版本：`0.1.0 (1)`
>
> 当前 Git 基线：`0d83e8d`（`master`）
>
> 产品范围：`MVP.md`
>
> 开发约束：`AGENTS.md`

## 1. 架构结论

SingDeck 是一个**单 Xcode Target 的原生 macOS SwiftUI 应用**，内部采用 MVVM + Service Layer + Infrastructure Layer 分层。

它不是 Web 应用，也没有传统意义上的“前端服务器 + 后端服务”：

```text
原生 SwiftUI 客户端（单 App 进程）
        │
        ├── Presentation
        ├── ViewModel
        ├── Service Layer
        └── Infrastructure
                │
                │ Foundation.Process + JSON 配置
                ▼
        sing-box 独立内核进程
                │
                │ Clash API HTTP + WebSocket
                ▲
                └── 客户端读取状态、节点、连接和流量
```

更准确的说法是：

- **UI、ViewModel、Service 和 Infrastructure 逻辑分层，但运行在同一个 App 进程内。**
- **GUI 控制面与 sing-box 数据面是分离的。**
- **sing-box 是独立可执行进程，但不是本项目内的 HTTP 后端服务。**

## 2. 技术栈

| 项目 | 当前值 |
|---|---|
| 开发语言 | Swift |
| UI 框架 | SwiftUI |
| 系统能力补充 | AppKit |
| 最低部署版本 | macOS 13.0 |
| Xcode 工程 | 单一 Target：`SingDeck` |
| Bundle ID | `com.zhongmingchun.SingDeck` |
| 架构模式 | MVVM + Service Layer + Infrastructure Layer |
| 并发模型 | Swift Concurrency、`async/await`、`Task`、`actor`、`@MainActor` |
| 状态发布 | Combine、`ObservableObject`、`@Published` |
| 进程管理 | `Foundation.Process`、`Foundation.Pipe` |
| HTTP | `URLSession` |
| WebSocket | `URLSessionWebSocketTask` |
| 脚本 | `JavaScriptCore.JSContext` |
| 系统代理 | `/usr/sbin/networksetup` |
| 本地持久化 | JSON 文件、`UserDefaults` |
| 数据库 | 当前不使用 SQLite |
| 第三方依赖 | 无 Swift Package 或其他第三方库 |
| UI 材质 | macOS 26 原生 Liquid Glass；旧系统 Material 回退 |

## 3. 运行时架构

### 3.1 进程边界

当前只有两个真实的运行时边界：

1. `SingDeck.app` 主进程。
2. `sing-box` 内核子进程。

没有 XPC Service，没有 Network Extension，没有本地 HTTP 后端。

### 3.2 内核运行方式

sing-box 以内置副本形式打包进 `.app`（`Contents/Resources/Core/sing-box`）；首次启动或运行时目录缺少可用内核时，由 `SingBoxManager.refreshBinaryInfo()` 自动安装到运行时目录（不覆盖已有可用内核）。运行时固定读取：

```text
~/Library/Application Support/SingDeck/core/sing-box
```

启动命令由 `SingBoxProcess` 构造：

```text
sing-box run -c <config> -D <cache> --disable-color
```

一次性命令：

```text
sing-box check -c <config>
sing-box version
```

关键文件：

- `SingDeck/Infrastructure/SingBox/SingBoxManager.swift`
- `SingDeck/Infrastructure/SingBox/SingBoxProcess.swift`
- `SingDeck/Infrastructure/SingBox/SingBoxResidualProcessDetector.swift`

### 3.3 进程状态机

```text
Stopped
   │
   ▼
Starting
   │
   ▼
Running
   │
   ▼
Stopping
   │
   ▼
Stopped

额外状态：
Failed
UnexpectedExit
```

约束：

- 同一时间只允许一个受管理 sing-box 实例。
- 启动前执行配置校验。
- 正常停止先 `SIGTERM`，超时后 `SIGKILL`。
- 应用退出使用 `applicationShouldTerminate + .terminateLater`，先同步停止内核并恢复系统代理，再允许退出。
- 启动时清理路径匹配的残留受管进程，不触碰用户自己启动的其他 sing-box 进程。

## 4. 分层架构

### 4.1 入口与组合根

入口：

- `SingDeck/App/SingDeckApp.swift`

组合根：

- `SingDeck/App/AppState.swift`

`AppState` 是当前唯一的集中装配点，负责：

- 创建 `FileStorage`。
- 创建 `SingBoxManager`。
- 创建各个 Service。
- 创建各个 ViewModel。
- 把 Service/ViewModel 注入页面。
- 在应用退出时协调内核和系统代理清理。

页面路由：

- `SingDeck/App/AppRouter.swift`

窗口与侧边栏：

- `SingDeck/App/Shell/MainWindowView.swift`
- `SingDeck/App/Shell/SidebarView.swift`

### 4.2 Presentation Layer

目录：

- `SingDeck/Features/*/Views`
- `SingDeck/DesignSystem`

职责：

- SwiftUI 页面和组件。
- 导航和交互。
- 展示加载、空数据、错误和成功状态。
- 不直接管理进程。
- 不直接编写复杂网络请求。

### 4.3 ViewModel Layer

目录：

- `SingDeck/Features/*/ViewModels`

当前 ViewModel：

- `DashboardViewModel`
- `ProfilesViewModel`
- `OverridesViewModel`
- `ProxiesViewModel`
- `ConnectionsViewModel`
- `SettingsViewModel`

职责：

- 管理页面状态。
- 接收用户操作。
- 调用 Service。
- 将业务结果转换为 UI 状态。

当前特征：

- 基本为 `@MainActor final class ...: ObservableObject`。
- 通过 Combine 订阅 Service 的 `@Published` 状态。
- 部分 ViewModel 仍直接依赖 Infrastructure 或 AppKit。

### 4.4 Service Layer

目录：

- `SingDeck/Services`

主要 Service：

| 文件 | 职责 |
|---|---|
| `ProfileService.swift` | 配置导入、远程订阅转换、校验、切换、刷新、删除、排序和备份 |
| `OverridesService.swift` | 覆写脚本生命周期、索引和备份 |
| `OverrideExecutionService.swift` | JavaScriptCore 执行与入口校验 |
| `RuntimeConfigurationService.swift` | 配置 + 覆写 + Geo + DNS 运行时配置生成 |
| `ClashAPIService.swift` | Clash API 生命周期、节点、连接、流量和延迟测试 |
| `ProxyService.swift` | 内核状态和启动/停止的页面服务门面 |
| `SystemProxyService.swift` | 系统代理快照、应用、校验和恢复 |
| `GeoResourceService.swift` | Geo 资源安装、状态和更新 |
| `DiagnosticsService.swift` | Google / GitHub HTTP 连通性探测 |

职责：

- 编排业务动作。
- 组合多个 Infrastructure 能力。
- 维护业务状态。
- 不处理 SwiftUI 布局。

### 4.5 Infrastructure Layer

目录：

- `SingDeck/Infrastructure`

主要职责：

| 目录 | 能力 |
|---|---|
| `Infrastructure/SingBox` | 进程启动、停止、日志、校验、残留进程检测 |
| `Infrastructure/API` | Clash API HTTP 和 WebSocket |
| `Infrastructure/Config` | DNS 生成、Geo 绑定、CIDR 校验、URI 解析 |
| `Infrastructure/Clash` | Clash/mihomo YAML 解析和订阅转换 |
| `Infrastructure/Geo` | Geo manifest 和下载 |
| `Infrastructure/Storage` | 文件路径、原子写入、偏好存储 |
| `Infrastructure/SystemProxy` | `networksetup` 封装 |
| `Infrastructure/Network` | 本机网络接口地址 |
| `Infrastructure/System` | 进程内存读取 |

### 4.6 Core Layer

目录：

- `SingDeck/Core/Models`
- `SingDeck/Core/Errors`
- `SingDeck/Core/Protocols`
- `SingDeck/Core/Utilities`

职责：

- 数据模型。
- 错误类型。
- 跨层协议。
- JSON 格式化等纯工具。

Core 不应依赖 UI、Service 或 macOS 进程实现。

### 4.7 DesignSystem

目录：

- `SingDeck/DesignSystem`

职责：

- 全局颜色。
- 字体和 Dashboard Typography Token。
- 间距、圆角和尺寸。
- Liquid Glass / Material 回退。
- 通用按钮、卡片、页头、状态徽标、JSON 预览和错误横幅。

关键文件：

- `SingDeck/DesignSystem/Components/AppSurface.swift`
- `SingDeck/DesignSystem/Components/WorkspacePage.swift`
- `SingDeck/DesignSystem/Components/PageActionComponents.swift`
- `SingDeck/DesignSystem/Typography/AppTypography.swift`
- `SingDeck/DesignSystem/AppMetrics.swift`

## 5. 实际依赖关系

概念上的主链路：

```text
View
  ↓
ViewModel
  ↓
Service
  ↓
Infrastructure
  ↓
macOS / Clash API / sing-box
```

实际代码中还存在以下依赖：

```text
AppState ──────────────► 所有 Service / ViewModel / Infrastructure
MainWindowView ────────► AppState
SidebarView ───────────► AppState
ViewModel ─────────────► 具体 Service
ViewModel ─────────────► 部分 Infrastructure
ViewModel ─────────────► AppKit
Service ───────────────► 具体 Infrastructure
Service ───────────────► 其他 Service
Infrastructure ────────► Core Models
```

需要特别说明：

- `ProxyService` 直接依赖具体的 `SingBoxManager`。
- `ClashAPIService` 直接依赖具体的 `SingBoxManager`。
- `ProfileService` 直接依赖具体的 `SingBoxManager`。
- `SystemProxyService` 默认依赖 `NetworksetupSystemProxyClient`。
- `DashboardViewModel` 直接依赖 `FileStorage`、`LocalIPProvider`、`ProcessMemoryReader` 等 Infrastructure。
- `ProfilesViewModel`、`OverridesViewModel`、`SettingsViewModel`、`DashboardViewModel` 直接 import AppKit。

因此当前架构更准确地说是：

> **主链路分层的单体应用，已经具备部分协议抽象，但还不是严格的 Clean Architecture 依赖倒置。**

## 6. 代码目录

```text
SingDeck/
├── App/
│   ├── SingDeckApp.swift
│   ├── AppState.swift
│   ├── AppRouter.swift
│   ├── AppSection.swift
│   └── Shell/
│       ├── MainWindowView.swift
│       └── SidebarView.swift
│
├── Core/
│   ├── Models/
│   ├── Errors/
│   ├── Protocols/
│   └── Utilities/
│
├── Features/
│   ├── Dashboard/
│   ├── Profiles/
│   ├── Overrides/
│   ├── Proxies/
│   ├── Connections/
│   └── Settings/
│
├── Services/
├── Infrastructure/
├── DesignSystem/
└── Resources/
    ├── Assets.xcassets/
    └── Geo/
```

## 7. 关键运行时链路

### 7.1 配置到内核启动

```text
active.json
    ↓
可选覆写脚本
    ↓
Geo 资源绑定
    ↓
可选 DNS 覆写
    ↓
configs/runtime/active-runtime.json
    ↓
sing-box check
    ↓
sing-box run
```

关键约束：

- 预览与实际启动必须使用同一个生成函数。
- 生成运行时配置后再校验最终 JSON，而不是只校验原始配置。
- 原始配置、配置档案、覆写脚本和系统代理快照不被修改。

### 7.2 Clash API

配置中需要：

```json
{
  "experimental": {
    "clash_api": {
      "external_controller": "127.0.0.1:9090",
      "secret": ""
    }
  }
}
```

客户端使用：

```text
GET    /version
GET    /configs
PATCH  /configs
GET    /proxies
PUT    /proxies/{group}
GET    /proxies/{name}/delay
GET    /connections
DELETE /connections/{id}
DELETE /connections
```

WebSocket 订阅：

- `/traffic`
- `/connections`

断线重连退避：

```text
0.5s → 1s → 2s → 4s → 5s 上限
```

### 7.3 系统代理

系统代理不经过 sing-box API，而是：

```text
SystemProxyService
    ↓
SystemProxyClientProtocol
    ↓
NetworksetupSystemProxyClient
    ↓
/usr/sbin/networksetup
```

快照文件：

```text
~/Library/Application Support/SingDeck/cache/system-proxy-snapshot.json
```

### 7.4 配置导入与 Clash 订阅转换

```text
远程 URL
    ↓
User-Agent
    ↓
下载
    ↓
JSON？直接进入 sing-box 校验
    ↓
Clash/mihomo YAML？读取 proxies 并转换
    ↓
写入配置档案
    ↓
sing-box check
```

关键文件：

- `SingDeck/Services/ProfileService.swift`
- `SingDeck/Infrastructure/Clash/ClashYAML.swift`
- `SingDeck/Infrastructure/Clash/ClashSubscriptionConverter.swift`

### 7.5 覆写脚本

```text
原始配置 JSON
    ↓
JavaScriptCore JSContext
    ↓
main(config) / module.exports
    ↓
返回 JSON Object
    ↓
运行时配置生成链路
```

脚本不暴露文件、网络或 App 对象；入口必须同步返回。

## 8. UI 架构

- 主窗口使用 `NavigationSplitView`。
- 窗口内容固定 `1130 × 800`，不可缩放、不可最大化。
- 侧边栏和工作区共用连续背景。
- 页面统一使用 `WorkspacePage` 骨架。
- 页面标题、边距和内容区对齐由 DesignSystem 统一管理。
- Dashboard 使用固定单屏网格，避免纵向滚动。
- 配置、覆写、代理和设置复用共享卡片与操作按钮。
- macOS 26 使用原生 Liquid Glass；旧系统使用 Material 回退。
- 支持 Light / Dark Mode。

## 9. 并发与状态

- UI 和大部分 Service 标注 `@MainActor`。
- `SingBoxManager` 在 MainActor 上发布进程和日志状态。
- `SingBoxAPIClient` 和 `GeoResourceService` 使用 `actor` 隔离并发访问。
- 模型和快照尽量使用 `Sendable`。
- 异步任务使用 `async/await`、`Task` 和 Combine 订阅。
- WebSocket 使用独立 Task 管理重连。

## 10. 用户数据与持久化

```text
~/Library/Application Support/SingDeck/
├── core/
│   └── sing-box
├── configs/
│   ├── active.json
│   ├── backup/
│   └── runtime/
│       └── active-runtime.json
├── profiles/
├── overrides/
├── logs/
├── geo/
└── cache/
    ├── system-proxy-snapshot.json
    └── geo-downloads/
```

当前生效配置路径保存在 `UserDefaults.standard`：

```text
SingDeck.activeConfigPath
```

其他 Dashboard 偏好包括：

- `SingDeck.Dashboard.LastOutboundMode`
- `SingDeck.Dashboard.LastOutboundModeList`

## 11. 构建、运行与测试

### 11.1 Xcode

```bash
open SingDeck.xcodeproj
```

选择：

- Scheme：`SingDeck`
- Destination：`My Mac`
- Configuration：`Debug`

### 11.2 命令行构建

```bash
Scripts/build.sh debug
```

默认产物：

```text
/tmp/SingDeckBuild/Build/Products/Debug/SingDeck.app
```

### 11.3 运行前置条件

内核：

```text
~/Library/Application Support/SingDeck/core/sing-box
```

该文件缺失或不可执行时，应用会在启动时从 App Bundle 内置副本自动安装，无需手动放置。

当前验证版本：

```text
sing-box 1.14.5
darwin/arm64
with_clash_api
```

配置：

```text
~/Library/Application Support/SingDeck/configs/active.json
```

配置必须是合法 sing-box JSON，并建议开启：

```json
{
  "experimental": {
    "clash_api": {
      "external_controller": "127.0.0.1:9090",
      "secret": ""
    }
  }
}
```

### 11.4 现有测试脚本

覆写脚本 smoke test：

```bash
Scripts/macos/override-tests/main.swift
```

DNS / Geo smoke test：

```bash
Scripts/macos/dns-geo-tests/run.sh
```

Linux 只读检查：

```bash
Scripts/sandbox/verify.sh
```

当前没有 XCTest / Swift Testing Target。

## 12. 当前架构与技术债

### 12.1 主要技术债

- `AppState` 是集中组合根，但依赖大量具体类型。
- Service 层大量直接依赖 Infrastructure 具体实现。
- ViewModel 存在跨层依赖 Infrastructure 和 AppKit 的情况。
- `SingBoxManager` 同时承担基础设施和状态发布职责。
- 窗口固定尺寸，限制未来自适应布局。
- 没有自动化测试 Target。
- Geo 自动更新尚未实现。
- 签名、Hardened Runtime、Entitlements 和公证未建立。
- 仓库包含大体积内核、压缩包和疑似真实配置，交付前需要清理。

### 12.2 跨平台扩展边界

当前架构适合作为 macOS MVP，但不能通过“只重写 MVVM”直接适配 iOS/iPadOS：

- iOS 不允许应用通过 `Foundation.Process` 启动外部 sing-box 可执行文件。
- iOS 不允许应用直接修改全局系统代理。
- iOS 需要 Network Extension + `NEPacketTunnelProvider`。
- sing-box 需要以内嵌库或 XCFramework 形式运行在扩展中。
- 系统代理、进程管理、AppKit 窗口和文件选择器都需要平台适配。

可复用的部分主要是：

- Core Models。
- 配置解析和运行时配置生成。
- Clash API HTTP/WebSocket 客户端。
- JavaScriptCore 覆写。
- Geo 和 DNS 生成逻辑。

需要平台化的部分主要是：

- 内核生命周期管理。
- 系统代理/VPN 控制。
- App 入口和窗口。
- DesignSystem 和页面布局。
- 文件选择、剪贴板和 Finder 相关能力。

## 13. 关键不变量

修改代码前必须保持：

- 不伪造节点、延迟、连接、流量或内存。
- 代理页结构数据来自运行时配置，Clash API 只提供实时状态和延迟。
- 代理组顺序优先遵循配置/覆写中的 `outbounds` 顺序。
- 运行时配置预览和实际启动必须共用同一条生成链路。
- 覆写入口必须同步返回 JSON Object。
- 系统代理开启前保存原始状态，停止内核、关闭代理和退出应用时恢复。
- 当前代理已被其他程序修改时，不自动覆盖。
- 不修改用户真实配置、脚本、备份和系统代理快照。
- 不执行 `git commit`、`git push`、`git reset` 或历史重写，除非用户明确要求。
