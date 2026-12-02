# SingDeck 接口注入与 ViewModel 去 AppKit 优化文档

> 目标版本：当前 `master`（`485d04a`）之后的第一个重构 PR  
> 适用范围：`SingDeck/Services`、`SingDeck/Features/*/ViewModels`、`SingDeck/App/AppState.swift`、`SingDeck/Core/Protocols`、`SingDeck/Infrastructure`  
> 核心原则：**集中装配不变、行为不变、UI 文案不变、持久化格式不变、最小改动**

---

## 1. 背景与目标

当前代码能正常工作，但存在两类“改起来会越来越痛”的耦合：

1. **Service 直接持有具体 Infrastructure 类型**：例如 `FileStorage`、`OverrideExecutionService`、`GeoResourceBinder`、`DNSConfigurationBuilder`、`ClashAPIConfigurationLoader`、`SystemProxyConfigurationLoader`、`GeoResourceManifestStore`、`GeoResourceDownloader`、`SingBox*Inspector`。
2. **部分 ViewModel 直接 `import AppKit`**：`DashboardViewModel` 用 `NSPasteboard`，`ProfilesViewModel`/`OverridesViewModel` 用 `NSOpenPanel`、`NSWorkspace`、`UTType`，`SettingsViewModel` 用 `NSWorkspace`。

本次改造只做两件事：

- **Service 面向协议**：Service 的存储属性和初始化参数改为 `any Protocol`，具体实现仍然由 `AppState` 在运行时创建并注入。
- **ViewModel 去 AppKit**：把剪贴板、文件选择、Finder 操作抽成协议 + AppKit 适配器，ViewModel 只依赖协议。

### 1.1 明确不做的事

- 不改变 `AppState` 作为唯一集中组合根的设计。本轮新增的具体实现仍由 `AppState` 创建并完成装配。
- 不引入 DI 容器、Service Locator、全局单例、属性包装器或第三方库。
- 不改 TUN、菜单栏、自动更新、登录启动等任何新功能。
- 不改 Service → Service 的具体依赖（例如 `RuntimeCatalogLoader` 持有 `ProxyService`、`OverridesService`、`RuntimeConfigurationResolver`）。本轮只处理 **Service → Infrastructure**。
- 不改 ViewModel → Service 的具体依赖。本轮只处理 **ViewModel → AppKit**。
- 不改任何 UI 文案、布局、交互、错误提示。
- 不改任何 JSON 结构、文件目录、`UserDefaults` key、日志格式、命令参数。
- 不做顺手重构、不改名、不格式化的“大扫除”。

### 1.2 验收的硬标准

- 现有测试全部通过。
- `Scripts/build.sh debug` 通过。
- 手动冒烟：启动/停止内核、导入/切换配置、覆写脚本、系统代理、复制 IP/日志、Finder 显示文件全部正常。
- `SingDeck/Features/**/*ViewModel.swift` 中不再出现 `import AppKit`、`NSPasteboard`、`NSOpenPanel`、`NSWorkspace`、`UTType`。
- `SingDeck/Services` 中不再出现 `private let ...: FileStorage` 等具体 Infrastructure 存储属性。
- 本轮涉及的 Service 依赖和 AppKit 适配器，具体实现只由 `AppState` 创建；Service/ViewModel 只接收协议。

---

## 2. 现状盘点

### 2.1 Service 的具体 Infrastructure 依赖

| Service | 当前具体依赖 | 使用位置 | 改造后协议 |
|---|---|---|---|
| `ClashAPIService` | `FileStorage`、`ClashAPIConfigurationLoader`、`SingBoxProxyGroupOrderInspector` | 读取配置、解析 Clash API、读取代理组顺序 | `FileStoring`、`ClashAPIConfigurationLoading`、`ProxyGroupOrderInspecting` |
| `GeoResourceService` | `FileStorage`、`GeoResourceManifestStore`、`GeoResourceDownloader` | Geo 文件、manifest、下载 | `FileStoring`、`GeoManifestStoring`、`GeoResourceDownloading` |
| `OverridesService` | `FileStorage`、`OverrideExecutionService` | 脚本文件、脚本校验 | `FileStoring`、`OverrideExecuting` |
| `ProfileService` | `FileStorage` | 配置档案、备份、索引 | `FileStoring` |
| `RuntimeConfigurationService` | `FileStorage`、`OverrideExecutionService`、`GeoResourceBinder`、`DNSConfigurationBuilder` | 运行时配置生成 | `FileStoring`、`OverrideExecuting`、`GeoBinding`、`DNSBuilding` |
| `RuntimeConfigurationResolver` | `FileStorage` | 解析当前配置与覆写关联 | `FileStoring` |
| `SystemProxyService` | `FileStorage`、`SystemProxyConfigurationLoader` | 系统代理快照、解析入站端点 | `FileStoring`、`SystemProxyConfigurationLoading` |
| `RuntimeCatalogLoader` | `SingBoxRuntimeProxyCatalogInspector` | 解析运行时配置为代理组目录 | `RuntimeProxyCatalogInspecting` |
| `ProxyService` | 已使用 `any SingBoxManaging` | — | 不改 |
| `CoreStatusModel` | 依赖 `ProxyService`、`ClashAPIService` | Service → Service | 本轮不改 |
| `DiagnosticsService` | `URLSession`（Foundation） | HTTP 探测 | 本轮不改 |
| `OverrideExecutionService` | 无 Infrastructure 依赖 | — | 不改实现，只加协议 conformance |

### 2.2 ViewModel 的 AppKit 使用

| ViewModel | AppKit 用法 | 改造方式 |
|---|---|---|
| `DashboardViewModel` | `NSPasteboard` 复制 IP、复制日志 | `ClipboardWriting` 协议 + `SystemClipboardWriter` |
| `ProfilesViewModel` | `NSOpenPanel` + `UTType` 选择配置；`NSWorkspace` 显示文件/打开目录 | `ImportFilePicking` + `FileRevealing` |
| `OverridesViewModel` | `NSOpenPanel` + `UTType` 选择脚本；`NSWorkspace` 显示文件/打开目录 | `ImportFilePicking` + `FileRevealing` |
| `SettingsViewModel` | `NSWorkspace` 打开 Geo 目录/显示文件 | `FileRevealing` |
| `ConnectionsViewModel` | 无 | 不改 |
| `ProxiesViewModel` | 无 | 不改 |
| `Dashboard*Model` 子模型 | 无 | 不改 |

### 2.3 为什么保留 AppState 的集中装配

`AppState` 是组合根，知道所有具体类型是它的职责，不是问题。问题在于 **Service 和 ViewModel 也知道具体类型**。改造后：

- `AppState` 继续 `new FileStorage`、`new GeoResourceBinder`、`new AppKitImportFilePicker`。
- Service 只声明“我需要一个 `FileStoring` / `GeoBinding`”。
- ViewModel 只声明“我需要一个 `ClipboardWriting` / `ImportFilePicking`”。
- 本轮新增的具体实现只在 `AppState` 出现，替换、测试、以后加 TUN 都从这一个地方接线。

---

## 3. 协议放置规则

为避免 `Core` 反向依赖 `Infrastructure`，协议分两类放置：

### 3.1 放 `SingDeck/Core/Protocols/`

签名只使用 Core 模型、Foundation 类型或基础类型的协议：

- `FileStoring`
- `OverrideExecuting`
- `ClashAPIConfigurationLoading`
- `SystemProxyConfigurationLoading`
- `ClipboardWriting`
- `ImportFilePicking`
- `FileRevealing`

### 3.2 放实现所在 Infrastructure 目录

签名里引用了 Infrastructure 结果类型（`GeoBindingResult`、`DNSBuildResult`、`GeoResourceFetchResult`、`RuntimeProxyCatalog`）的协议，放在对应 Infrastructure 目录，避免为了协议去搬模型：

- `SingDeck/Infrastructure/Config/GeoBinding.swift`
- `SingDeck/Infrastructure/Config/DNSBuilding.swift`
- `SingDeck/Infrastructure/Geo/GeoManifestStoring.swift`
- `SingDeck/Infrastructure/Geo/GeoResourceDownloading.swift`
- `SingDeck/Infrastructure/SingBox/ProxyGroupOrderInspecting.swift`
- `SingDeck/Infrastructure/SingBox/RuntimeProxyCatalogInspecting.swift`

这不是“Service 依赖具体实现”：Service 的存储属性仍然是 `any Protocol`，只是协议文件放在 Infrastructure 目录。单 Target 工程没有 module 边界，文件位置不影响依赖方向。

---

## 4. 新增协议（完整代码）

### 4.1 `FileStoring`

文件：`SingDeck/Core/Protocols/FileStoring.swift`

```swift
import Foundation

/// 文件与目录能力的抽象。实现方负责真实的文件系统读写。
protocol FileStoring: Sendable {
    var rootDirectoryURL: URL { get }

    var coreDirectoryURL: URL { get }
    var singBoxExecutableURL: URL { get }

    var configsDirectoryURL: URL { get }
    var defaultActiveConfigURL: URL { get }
    var configsBackupDirectoryURL: URL { get }

    var profilesDirectoryURL: URL { get }
    var profilesIndexURL: URL { get }

    var overridesDirectoryURL: URL { get }
    var overridesIndexURL: URL { get }
    var overridesBackupDirectoryURL: URL { get }

    var runtimeConfigDirectoryURL: URL { get }
    var runtimeActiveConfigURL: URL { get }

    var geoDirectoryURL: URL { get }
    var geoManifestURL: URL { get }
    var geoDownloadsDirectoryURL: URL { get }

    var logsDirectoryURL: URL { get }
    var singBoxLogFileURL: URL { get }

    var cacheDirectoryURL: URL { get }
    var systemProxySnapshotURL: URL { get }

    func profileFileURL(fileName: String) -> URL
    func overrideFileURL(fileName: String) -> URL
    func geoResourceURL(fileName: String) -> URL

    func ensureDirectoriesExist() throws

    func fileExists(at url: URL) -> Bool
    func isExecutable(at url: URL) -> Bool

    func readData(at url: URL) throws -> Data
    func writeDataAtomically(_ data: Data, to url: URL) throws

    func fileSize(at url: URL) -> Int64
    func modificationDate(at url: URL) -> Date

    func removeItemIfExists(at url: URL) throws

    func listJSONFiles(in directoryURL: URL) -> [URL]
    func listJavaScriptFiles(in directoryURL: URL) -> [URL]
    func listFiles(in directoryURL: URL, extensions: Set<String>) -> [URL]
}
```

`FileStorage` 只需要声明 conformance，不需要改方法体：

```swift
final class FileStorage: FileStoring {
    // 现有内容不变
}
```

### 4.2 `OverrideExecuting`

文件：`SingDeck/Core/Protocols/OverrideExecuting.swift`

```swift
import Foundation

protocol OverrideExecuting: Sendable {
    func validate(scriptData: Data, scriptName: String) throws
    func transform(configData: Data, scriptData: Data, scriptName: String) throws -> Data
}
```

```swift
struct OverrideExecutionService: OverrideExecuting {
    // 现有内容不变
}
```

### 4.3 `ClashAPIConfigurationLoading`

文件：`SingDeck/Core/Protocols/ClashAPIConfigurationLoading.swift`

```swift
import Foundation

protocol ClashAPIConfigurationLoading: Sendable {
    func load(from configURL: URL) throws -> ClashAPIConfiguration
}
```

```swift
struct ClashAPIConfigurationLoader: ClashAPIConfigurationLoading {
    // fileStorage 类型改为 any FileStoring
}
```

### 4.4 `SystemProxyConfigurationLoading`

文件：`SingDeck/Core/Protocols/SystemProxyConfigurationLoading.swift`

```swift
import Foundation

protocol SystemProxyConfigurationLoading: Sendable {
    func load(from configURL: URL) throws -> SystemProxyEndpoint
}
```

```swift
struct SystemProxyConfigurationLoader: SystemProxyConfigurationLoading {
    // 现有内容不变
}
```

### 4.5 `ClipboardWriting`

文件：`SingDeck/Core/Protocols/ClipboardWriting.swift`

```swift
import Foundation

@MainActor
protocol ClipboardWriting {
    func writeString(_ text: String)
}
```

### 4.6 `ImportFilePicking`

文件：`SingDeck/Core/Protocols/ImportFilePicking.swift`

```swift
import Foundation

enum ImportFileKind: Sendable {
    case profile
    case overrideScript
}

@MainActor
protocol ImportFilePicking {
    func pickFile(kind: ImportFileKind) -> URL?
}
```

### 4.7 `FileRevealing`

文件：`SingDeck/Core/Protocols/FileRevealing.swift`

```swift
import Foundation

@MainActor
protocol FileRevealing {
    func revealInFinder(_ url: URL)
    func open(_ url: URL)
}
```

### 4.8 `GeoBinding`

文件：`SingDeck/Infrastructure/Config/GeoBinding.swift`

```swift
protocol GeoBinding: Sendable {
    func bind(
        config: [String: Any],
        resources: [GeoResourceSnapshot],
        requiredTags: Set<String>
    ) throws -> GeoBindingResult
}
```

```swift
struct GeoResourceBinder: GeoBinding {
    // 现有内容不变
}
```

### 4.9 `DNSBuilding`

文件：`SingDeck/Infrastructure/Config/DNSBuilding.swift`

```swift
protocol DNSBuilding: Sendable {
    func build(
        config: [String: Any],
        settings: DNSOverrideSettings,
        boundRuleSetTags: Set<String>
    ) throws -> DNSBuildResult
}
```

```swift
struct DNSConfigurationBuilder: DNSBuilding {
    // 现有内容不变
}
```

### 4.10 `GeoManifestStoring`

文件：`SingDeck/Infrastructure/Geo/GeoManifestStoring.swift`

```swift
import Foundation

protocol GeoManifestStoring: Sendable {
    func loadBundledManifest() throws -> GeoResourceManifest
    func loadInstalledManifest() throws -> GeoResourceManifest?
    func save(_ manifest: GeoResourceManifest) throws
    func copyBundledResource(fileName: String) throws
    func bundledResourceURL(fileName: String) -> URL?
}
```

`GeoResourceManifestStore` 的 `fileStorage` 改为 `any FileStoring`，并声明 conformance。

### 4.11 `GeoResourceDownloading`

文件：`SingDeck/Infrastructure/Geo/GeoResourceDownloading.swift`

```swift
protocol GeoResourceDownloading: Sendable {
    func fetch(_ resource: GeoResource) async throws -> GeoResourceFetchResult
}
```

```swift
final class GeoResourceDownloader: GeoResourceDownloading, @unchecked Sendable {
    // 现有内容不变
}
```

### 4.12 `ProxyGroupOrderInspecting`

文件：`SingDeck/Infrastructure/SingBox/ProxyGroupOrderInspecting.swift`

```swift
import Foundation

protocol ProxyGroupOrderInspecting: Sendable {
    func groupTags(configURL: URL) -> [String]
}
```

```swift
struct SingBoxProxyGroupOrderInspector: ProxyGroupOrderInspecting {
    // 现有内容不变
}
```

### 4.13 `RuntimeProxyCatalogInspecting`

文件：`SingDeck/Infrastructure/SingBox/RuntimeProxyCatalogInspecting.swift`

```swift
import Foundation

protocol RuntimeProxyCatalogInspecting: Sendable {
    func catalog(data: Data) throws -> RuntimeProxyCatalog
}
```

```swift
struct SingBoxRuntimeProxyCatalogInspector: RuntimeProxyCatalogInspecting {
    // 现有内容不变
}
```

---

## 5. Service 改造清单

> 原则：**存储属性用 `any Protocol`；初始化参数用 `any Protocol`；为了不破坏测试和现有调用，保留原来的默认参数值。**  
> `AppState` 会显式传入具体实现，所以生产装配仍然是集中、可见的。

### 5.1 `ClashAPIService`

```swift
private let fileStorage: any FileStoring
private let configurationLoader: any ClashAPIConfigurationLoading
private let proxyGroupOrderInspector: any ProxyGroupOrderInspecting

init(
    manager: any SingBoxManaging,
    fileStorage: any FileStoring,
    clientFactory: @escaping ClashAPIClientFactory = { configuration in
        SingBoxAPIClient(configuration: configuration)
    },
    configurationLoader: (any ClashAPIConfigurationLoading)? = nil,
    proxyGroupOrderInspector: any ProxyGroupOrderInspecting = SingBoxProxyGroupOrderInspector()
) {
    self.manager = manager
    self.fileStorage = fileStorage
    self.clientFactory = clientFactory
    self.configurationLoader = configurationLoader
        ?? ClashAPIConfigurationLoader(fileStorage: fileStorage)
    self.proxyGroupOrderInspector = proxyGroupOrderInspector
    // 其余不变
}
```

说明：`configurationLoader` 用 optional 是因为它的默认值依赖 `fileStorage`，Swift 默认参数不能引用另一个参数。`AppState` 会显式传入。

另外，`ClashAPIService` 里还有一个私有静态方法 `loadRouteFinalOutboundName(from:fileStorage:)`，它的 `fileStorage` 参数也要从 `FileStorage` 改成 `any FileStoring`，否则第 284 行调用会编译失败。

### 5.2 `GeoResourceService`

```swift
private let fileStorage: any FileStoring
private let manifestStore: any GeoManifestStoring
private let downloader: any GeoResourceDownloading

init(
    fileStorage: any FileStoring,
    bundle: Bundle = .main,
    manifestStore: (any GeoManifestStoring)? = nil,
    downloader: any GeoResourceDownloading = GeoResourceDownloader()
) {
    self.fileStorage = fileStorage
    self.manifestStore = manifestStore
        ?? GeoResourceManifestStore(fileStorage: fileStorage, bundle: bundle)
    self.downloader = downloader
}
```

### 5.3 `OverridesService`

```swift
private let fileStorage: any FileStoring
private let executionService: any OverrideExecuting

init(
    fileStorage: any FileStoring,
    executionService: any OverrideExecuting = OverrideExecutionService()
) {
    self.fileStorage = fileStorage
    self.executionService = executionService
    reload()
}
```

### 5.4 `ProfileService`

```swift
private let fileStorage: any FileStoring

init(
    fileStorage: any FileStoring,
    singBoxManager: any SingBoxManaging,
    systemProxyCoordinator: (any SystemProxyCoordinating)? = nil
) {
    // 现有内容不变
}
```

### 5.5 `RuntimeConfigurationService`

```swift
private let fileStorage: any FileStoring
private let executionService: any OverrideExecuting
private let geoBinder: any GeoBinding
private let dnsBuilder: any DNSBuilding

init(
    fileStorage: any FileStoring,
    executionService: any OverrideExecuting = OverrideExecutionService(),
    geoResourceProvider: (any GeoResourceProviding)? = nil,
    dnsSettingsProvider: @escaping DNSOverrideSettingsProvider = {
        try DNSOverrideSettingsStore().load()
    },
    geoBinder: any GeoBinding = GeoResourceBinder(),
    dnsBuilder: any DNSBuilding = DNSConfigurationBuilder()
) {
    // 现有内容不变
}
```

静态调用保持不变：

```swift
let requiredRuleSetTags = DNSConfigurationBuilder.requiredRuleSetTags
let referencedTags = GeoResourceBinder.referencedManagedTags(in: root)
```

这两个是纯静态函数/常量，不持有状态，不需要注入；本轮保留，避免额外搬模型。

### 5.6 `RuntimeConfigurationResolver`

```swift
private let fileStorage: any FileStoring
```

初始化参数的 `fileStorage` 同步改为 `any FileStoring`；其余参数不变（`profileService` 已经是 `any ProfileManaging`）。

### 5.7 `SystemProxyService`

```swift
private let fileStorage: any FileStoring
private let configurationLoader: any SystemProxyConfigurationLoading

init(
    manager: any SingBoxManaging,
    fileStorage: any FileStoring,
    client: any SystemProxyClientProtocol = NetworksetupSystemProxyClient(),
    configurationLoader: any SystemProxyConfigurationLoading = SystemProxyConfigurationLoader(),
    userDefaults: UserDefaults = .standard,
    automaticallyBootstrap: Bool = true
) {
    // 现有内容不变
}
```

`SystemProxyClientProtocol` 已经在 `NetworksetupSystemProxyClient.swift` 中声明，本轮不搬文件。

### 5.8 `RuntimeCatalogLoader`

```swift
private let inspector: any RuntimeProxyCatalogInspecting

init(
    proxyService: ProxyService,
    profileService: any ProfileManaging,
    overridesService: OverridesService,
    runtimeConfigurationResolver: RuntimeConfigurationResolver,
    inspector: any RuntimeProxyCatalogInspecting = SingBoxRuntimeProxyCatalogInspector(),
    dnsSettingsProvider: @escaping DNSOverrideSettingsProvider,
    geoManifestURL: URL
) {
    // 现有内容不变
}
```

`proxyService`、`overridesService`、`runtimeConfigurationResolver` 是 Service → Service 依赖，本轮保持具体类型，避免扩大改动面。

---

## 6. ViewModel 去 AppKit

### 6.1 新增 AppKit 适配器

#### `SystemClipboardWriter`

文件：`SingDeck/Infrastructure/System/SystemClipboardWriter.swift`

```swift
import AppKit

@MainActor
struct SystemClipboardWriter: ClipboardWriting {
    func writeString(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
```

#### `AppKitImportFilePicker`

文件：`SingDeck/Infrastructure/System/AppKitImportFilePicker.swift`

```swift
import AppKit
import UniformTypeIdentifiers

@MainActor
struct AppKitImportFilePicker: ImportFilePicking {
    func pickFile(kind: ImportFileKind) -> URL? {
        let panel = NSOpenPanel()

        switch kind {
        case .profile:
            panel.title = "导入 sing-box 配置"
            panel.message = "导入时会校验 JSON 格式与 sing-box 配置有效性，不会修改原文件。"

            var allowedTypes: [UTType] = [.json, .plainText]
            if let yaml = UTType(filenameExtension: "yaml") {
                allowedTypes.append(yaml)
            }
            if let yml = UTType(filenameExtension: "yml") {
                allowedTypes.append(yml)
            }
            panel.allowedContentTypes = allowedTypes

        case .overrideScript:
            panel.title = "导入覆写脚本"
            panel.message = "脚本需定义 main(config) 或导出函数，原始配置会作为参数传入。"

            var allowedTypes: [UTType] = [.plainText]
            if let javascript = UTType(filenameExtension: "js") {
                allowedTypes.append(javascript)
            }
            if let javascript = UTType(filenameExtension: "javascript") {
                allowedTypes.append(javascript)
            }
            panel.allowedContentTypes = allowedTypes
        }

        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true

        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }
}
```

#### `WorkspaceFileRevealer`

文件：`SingDeck/Infrastructure/System/WorkspaceFileRevealer.swift`

```swift
import AppKit

@MainActor
struct WorkspaceFileRevealer: FileRevealing {
    func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func open(_ url: URL) {
        NSWorkspace.shared.open(url)
    }
}
```

### 6.2 `DashboardViewModel`

- 删除 `import AppKit`。
- 新增：

```swift
private let clipboard: any ClipboardWriting
```

- 初始化参数新增 `clipboard: any ClipboardWriting`（放在 `fileStorage` 之后、默认参数之前）。
- 替换：

```swift
func copyLocalIP() {
    guard let address = localNetworkInfo.ipv4Address else { return }
    clipboard.writeString(address)
}

func copyLogsToPasteboard() {
    let formatter = Self.logTimeFormatter
    let content = logs
        .map { "[\(formatter.string(from: $0.timestamp))] [\($0.level.tag)] \($0.message)" }
        .joined(separator: "\n")
    clipboard.writeString(content)
}
```

### 6.3 `ProfilesViewModel`

- 删除 `import AppKit`、`import UniformTypeIdentifiers`。
- 新增：

```swift
private let filePicker: any ImportFilePicking
private let fileRevealer: any FileRevealing
```

- 初始化参数新增 `filePicker`、`fileRevealer`。
- `presentImportPanel()` 改为：

```swift
func presentImportPanel() {
    guard !isBusy else { return }
    guard let selectedURL = filePicker.pickFile(kind: .profile) else { return }
    importProfile(
        from: .file(selectedURL),
        conflictResolution: .askConfirmation
    )
}
```

- Finder 相关改为：

```swift
func revealProfileInFinder(_ profile: ConfigProfile) {
    let url = profileService.profileFileURL(for: profile)
    if FileManager.default.fileExists(atPath: url.path) {
        fileRevealer.revealInFinder(url)
    } else {
        fileRevealer.open(profileService.profilesDirectoryURL)
    }
}

func openBackupsDirectory() {
    fileRevealer.open(profileService.backupsDirectoryURL)
}
```

### 6.4 `OverridesViewModel`

- 删除 `import AppKit`、`import UniformTypeIdentifiers`。
- 新增 `filePicker`、`fileRevealer` 两个协议依赖，初始化参数同步新增。
- `presentImportPanel()` 改为：

```swift
func presentImportPanel() {
    guard !isBusy else { return }
    guard let selectedURL = filePicker.pickFile(kind: .overrideScript) else { return }
    importLocalScript(from: selectedURL)
}
```

- Finder 相关改为：

```swift
func revealScriptInFinder(_ script: OverrideScript) {
    let url = overridesService.scriptFileURL(for: script)
    if FileManager.default.fileExists(atPath: url.path) {
        fileRevealer.revealInFinder(url)
    } else {
        fileRevealer.open(overridesService.overridesDirectoryURL)
    }
}

func openBackupsDirectory() {
    fileRevealer.open(overridesService.backupsDirectoryURL)
}
```

### 6.5 `SettingsViewModel`

- 删除 `import AppKit`。
- 新增 `private let fileRevealer: any FileRevealing`，初始化参数同步新增。
- 替换：

```swift
func openGeoDirectory() {
    let directory = fileStorage.geoDirectoryURL
    do {
        try fileStorage.ensureDirectoriesExist()
        fileRevealer.open(directory)
    } catch {
        errorMessage = error.localizedDescription
    }
}

func revealGeoResource(_ snapshot: GeoResourceSnapshot) {
    fileRevealer.revealInFinder(snapshot.fileURL)
}
```

`fileStorage` 仍然是 `FileStorage`，因为这是 ViewModel → Infrastructure 的现有依赖，本轮只处理 AppKit。若后续想彻底解耦，再单独开 PR。

---

## 7. AppState 装配

`AppState` 仍然是唯一组合根。保持现有初始化顺序，只把具体实现显式创建出来并注入。

```swift
// fileStorage 使用 AppState.init 的参数，不要在这里重新创建

// Infrastructure 具体实现
let overrideExecution = OverrideExecutionService()
let geoBinder = GeoResourceBinder()
let dnsBuilder = DNSConfigurationBuilder()
let geoManifestStore = GeoResourceManifestStore(fileStorage: fileStorage)
let geoDownloader = GeoResourceDownloader()
let clashConfigurationLoader = ClashAPIConfigurationLoader(fileStorage: fileStorage)
let proxyGroupOrderInspector = SingBoxProxyGroupOrderInspector()
let systemProxyConfigurationLoader = SystemProxyConfigurationLoader()
let runtimeCatalogInspector = SingBoxRuntimeProxyCatalogInspector()

// AppKit 适配器
let clipboard = SystemClipboardWriter()
let importFilePicker = AppKitImportFilePicker()
let fileRevealer = WorkspaceFileRevealer()

// 现有 Services，按原顺序创建
let manager = SingBoxManager(fileStorage: fileStorage)
let proxyService = ProxyService(manager: manager)

let overridesService = OverridesService(
    fileStorage: fileStorage,
    executionService: overrideExecution
)

let geoResourceService = GeoResourceService(
    fileStorage: fileStorage,
    manifestStore: geoManifestStore,
    downloader: geoDownloader
)

// ... dnsSettingsStore / runtimeConfigurationService 保持原顺序
let runtimeConfigurationService = RuntimeConfigurationService(
    fileStorage: fileStorage,
    executionService: overrideExecution,
    geoResourceProvider: geoResourceService,
    dnsSettingsProvider: dnsSettingsProvider,
    geoBinder: geoBinder,
    dnsBuilder: dnsBuilder
)

let systemProxyService = SystemProxyService(
    manager: manager,
    fileStorage: fileStorage,
    client: NetworksetupSystemProxyClient(),
    configurationLoader: systemProxyConfigurationLoader
)

// ProfileService / RuntimeConfigurationResolver / RuntimeCatalogLoader 保持原顺序
let clashAPIService = ClashAPIService(
    manager: manager,
    fileStorage: fileStorage,
    configurationLoader: clashConfigurationLoader,
    proxyGroupOrderInspector: proxyGroupOrderInspector
)
```

ViewModel 注入：

```swift
self.dashboardViewModel = DashboardViewModel(
    proxyService: proxyService,
    clashAPIService: clashAPIService,
    profileService: profileService,
    overridesService: overridesService,
    runtimeCatalogLoader: runtimeCatalogLoader,
    systemProxyService: systemProxyService,
    diagnosticsService: diagnosticsService,
    fileStorage: fileStorage,
    clipboard: clipboard,
    coreStatusModel: coreStatusModel
)

self.profilesViewModel = ProfilesViewModel(
    profileService: profileService,
    proxyService: proxyService,
    overridesService: overridesService,
    runtimeConfigurationService: runtimeConfigurationService,
    filePicker: importFilePicker,
    fileRevealer: fileRevealer
)

self.overridesViewModel = OverridesViewModel(
    overridesService: overridesService,
    profileService: profileService,
    runtimeConfigurationService: runtimeConfigurationService,
    filePicker: importFilePicker,
    fileRevealer: fileRevealer
)

self.settingsViewModel = SettingsViewModel(
    fileStorage: fileStorage,
    geoResourceService: geoResourceService,
    dnsSettingsStore: dnsSettingsStore,
    runtimeConfigurationResolver: runtimeConfigurationResolver,
    proxyService: proxyService,
    profileService: profileService,
    fileRevealer: fileRevealer
)
```

注意：`DashboardViewModel` 的 `clipboard` 参数要放在 `coreStatusModel` 之前、所有默认参数之后？Swift 规则是：有默认值的参数后面不能再跟无默认值的参数。当前 `localIPProvider` 到 `coreStatusModel` 都有默认值，所以 `clipboard` 必须放在 `fileStorage` 之后、`localIPProvider` 之前。上面的调用顺序符合这一点。

---

## 8. 行为不变的保证点

改造只改类型和调用路径，不改以下逻辑：

- `FileStorage` 的目录拼接、原子写入、错误文案完全不变。
- `OverrideExecutionService` 的 JavaScriptCore 执行、入口校验、大小限制完全不变。
- `GeoResourceBinder` / `DNSConfigurationBuilder` 的配置变换顺序完全不变。
- `ClashAPIService` 的配置解析、WebSocket、延迟测试完全不变。
- `SystemProxyService` 的快照、应用、恢复顺序完全不变。
- `AppKitImportFilePicker` 的标题、说明、允许类型与现有 `NSOpenPanel` 配置逐字一致。
- `SystemClipboardWriter` 的 `clearContents` + `setString` 顺序与现有代码一致。
- `WorkspaceFileRevealer` 的 `activateFileViewerSelecting` / `open` 与现有代码一致。
- 不修改任何 `@Published`、Combine 订阅、Task 生命周期、错误处理分支。

---

## 9. 验证清单

### 9.1 自动检查

```bash
# 1. 构建
Scripts/build.sh debug

# 2. 测试
xcodebuild test \
  -project SingDeck.xcodeproj \
  -scheme SingDeck \
  -destination 'platform=macOS' \
  -derivedDataPath /tmp/SingDeckTest
```

### 9.2 架构守卫

```bash
# ViewModel 不应再 import AppKit
find SingDeck/Features -name '*ViewModel.swift' -print0 \
  | xargs -0 grep -n "import AppKit\|NSPasteboard\|NSOpenPanel\|NSWorkspace\|UTType"
# 期望：无输出

# Service 不应再持有具体 Infrastructure 存储属性
grep -R "private let .*: FileStorage\|private let .*: OverrideExecutionService\|private let .*: GeoResourceBinder\|private let .*: DNSConfigurationBuilder\|private let .*: ClashAPIConfigurationLoader\|private let .*: SystemProxyConfigurationLoader\|private let .*: GeoResourceManifestStore\|private let .*: GeoResourceDownloader\|private let .*: SingBox.*Inspector" SingDeck/Services
# 期望：无输出
```

### 9.3 手动冒烟

1. 启动 App，Dashboard 正常显示内核状态、流量、节点、连接。
2. 导入本地 JSON 配置；导入远程订阅；切换配置；启动内核；停止内核。
3. 导入覆写脚本；测试脚本；查看 JSON 预览。
4. 打开/关闭系统代理；确认快照恢复；内核运行时退出 App；重新启动确认残留清理。
5. 点击“复制本机 IP”“复制日志”，确认剪贴板内容正确。
6. 配置页“在 Finder 中显示”、打开备份目录；覆写页同样操作；设置页打开 Geo 目录、显示 Geo 文件。
7. 连接页、代理页、设置页的 DNS 预览/保存/重置正常。
8. 浅色/深色模式、窗口布局、所有文案与改造前一致。

### 9.4 验收标准

- 自动检查和手动冒烟全部通过。
- `git diff` 中不出现 UI 文案变化、JSON key 变化、`UserDefaults` key 变化、日志格式变化。
- 本轮新增的 Service 依赖和 AppKit 适配器，具体实现仍只由 `AppState` 创建。
- Service/ViewModel 的公开行为不变。

---

## 10. 建议提交顺序

1. **Commit 1：只加协议和 conformance。** 不改任何调用点，构建应通过。
2. **Commit 2：Service 改为协议依赖，AppState 显式注入。** 构建 + 测试。
3. **Commit 3：新增 AppKit 适配器，ViewModel 去 AppKit，AppState 注入适配器。** 构建 + 测试 + 手动冒烟。
4. **Commit 4：加架构守卫脚本/检查（可选）。** 不改变产品代码。

每个 commit 都可以独立回滚。如果 Commit 2 出现编译问题，先保持默认参数，只改存储属性类型，逐步推进。

---

## 11. 风险与处理

| 风险 | 处理 |
|---|---|
| `FileStoring` 协议太大 | 本轮先完整镜像 `FileStorage` 公开表面，机械改造；后续再按读写/目录拆分。不要在本轮拆。 |
| Swift 并发 `Sendable` 警告 | 项目是 Swift 5 模式；协议按文档加 `Sendable`，AppKit 适配器加 `@MainActor`。若 `GeoResourceManifestStore` 的 `Bundle` 或 `GeoResourceDownloader` 的 `URLSession` 触发 `Sendable` 检查，可把对应协议的 `Sendable` 继承去掉，或给实现加 `@unchecked Sendable` 并注明“只持有不可变/线程安全依赖”；不要改业务逻辑。 |
| 默认参数仍引用具体类型 | 这是为了兼容现有测试和调用点的折中；生产装配由 `AppState` 显式注入。若追求“Service 文件零具体类型”，另开 PR 移除默认参数并更新测试。 |
| `NSOpenPanel` 行为变化 | 适配器中的标题、说明、允许类型必须逐字复制现有代码；手动测试导入 JSON/YAML/JS。 |
| 测试直接构造 ViewModel | 当前测试没有直接构造 ViewModel；如果出现，补传适配器即可。 |
| 误改 TUN/其他功能 | 本文字段和文件范围之外一律不改；Codex 提示词里再次强调。 |

---

## 12. 明确不在本轮范围

以下项目看起来相关，但本轮不做，避免扩大 diff：

- 把 `ProxyService`、`ClashAPIService`、`OverridesService`、`RuntimeConfigurationResolver` 抽成 Service 协议。
- 把 `LocalIPProvider`、`ProcessMemoryReader`、`SingBoxConfigurationInspector`、`DNSOverrideSettingsStore` 抽成协议。
- 把 `FileStorage` 从 `SettingsViewModel` / `DashboardViewModel` 中移除。
- 移动 `SystemProxyClientProtocol`、`GeoResourceProviding`、`ProfileManaging` 等已有协议文件。
- 引入 DI 容器、Service Locator、属性包装器。
- TUN、Network Extension、菜单栏、登录启动、自动更新。
- 任何 UI/文案/布局调整。

这些可以放到后续独立 PR，逐项评估。
