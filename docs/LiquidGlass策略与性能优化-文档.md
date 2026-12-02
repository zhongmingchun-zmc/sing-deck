# SingDeck Liquid Glass 策略与性能优化文档

> 核心目标：**默认关闭 Liquid Glass，只给 View 中真正可操作的小控件开启**（开关、操作按钮、Tab、Page 右上角按钮）。  
> 硬约束：**不影响现有功能、不改变布局/文案/交互、最小改动、可回滚**。  
> 本轮只改“玻璃策略”，不改 ViewModel、日志、WebSocket、连接列表等性能逻辑；那些放到后续独立 PR。

---

## 1. 为什么要做这件事

当前 Liquid Glass 不是“只用在按钮上”，而是被大量用在了**大块动态卡片**上：

- Dashboard 一屏 12 张卡，每张都走 `DashboardCard → LiquidGlassSurface → .glassEffect`。
- 配置、覆写、代理、Geo 的卡片几乎都走 `ManagedResourceCard → appGlassSurface(isInteractive: true)`。
- 侧边栏底部状态卡、连接页概览/筛选栏/表格、设置分区卡也都包了玻璃。
- 这些卡片里的数字、连接数、代理组、日志状态每秒都在变，玻璃层就跟着反复重绘。

所以这次不是“把玻璃换个颜色”，而是把策略改成：

> **大块内容 → 普通材质/纯色；  
> 小控件 → 保留 Liquid Glass。**

这样能明显减少独立 `glassEffect` 的数量，同时保留用户能点到的地方的质感。

---

## 2. 当前实现与改动点

核心实现都在 `SingDeck/DesignSystem/Components/AppSurface.swift`：

- `LiquidGlassSurface`：Dashboard 卡片外壳。
- `LiquidGlassGroup`：把相邻玻璃控件放进 `GlassEffectContainer`。
- `appGlassSurface(...)`：所有玻璃表面的统一入口。
- `LiquidGlassSurfaceModifier`：macOS 26 用 `.glassEffect`，旧系统用 `.regularMaterial`。

改造思路只有一个：

1. 给 `appGlassSurface` / `LiquidGlassSurface` / `LiquidGlassSurfaceModifier` 增加 `usesGlass: Bool = false`。
2. 只有 `usesGlass == true` 时才走 `.glassEffect`。
3. 其他所有调用点默认 `false`，自动回退到现有的 `.regularMaterial + 描边 + clipShape` 分支。
4. 只给明确批准的小控件调用点补 `usesGlass: true`。

这样：
- 不需要删除几十个调用点；
- 不会改变按钮的点击、布局、文案；
- 只需要在一个地方控制“开/关”，并且可以在调用点逐个开启。

---

## 3. `AppSurface.swift` 精确改动

### 3.1 `LiquidGlassSurface`

```swift
struct LiquidGlassSurface<Content: View>: View {
    let cornerRadius: CGFloat
    let tint: Color?
    let isInteractive: Bool
    let usesGlass: Bool
    private let content: Content

    init(
        cornerRadius: CGFloat = AppRadius.card,
        tint: Color? = nil,
        isInteractive: Bool = false,
        usesGlass: Bool = false,
        @ViewBuilder content: () -> Content
    ) {
        self.cornerRadius = cornerRadius
        self.tint = tint
        self.isInteractive = isInteractive
        self.usesGlass = usesGlass
        self.content = content()
    }

    var body: some View {
        content.appGlassSurface(
            cornerRadius: cornerRadius,
            tint: tint,
            isInteractive: isInteractive,
            usesGlass: usesGlass
        )
    }
}
```

### 3.2 `LiquidGlassGroup`

```swift
struct LiquidGlassGroup<Content: View>: View {
    let spacing: CGFloat
    let usesGlass: Bool
    private let content: Content

    init(
        spacing: CGFloat = 10,
        usesGlass: Bool = false,
        @ViewBuilder content: () -> Content
    ) {
        self.spacing = spacing
        self.usesGlass = usesGlass
        self.content = content()
    }

    @ViewBuilder
    var body: some View {
        if #available(macOS 26.0, *), usesGlass {
            GlassEffectContainer(spacing: spacing) {
                content
            }
        } else {
            content
        }
    }
}
```

### 3.3 `appGlassSurface` 扩展

```swift
extension View {
    func appGlassSurface(
        cornerRadius: CGFloat = AppRadius.card,
        tint: Color? = nil,
        isInteractive: Bool = false,
        usesGlass: Bool = false
    ) -> some View {
        modifier(
            LiquidGlassSurfaceModifier(
                cornerRadius: cornerRadius,
                tint: tint,
                isInteractive: isInteractive,
                usesGlass: usesGlass
            )
        )
    }
}
```

### 3.4 `LiquidGlassSurfaceModifier`

```swift
private struct LiquidGlassSurfaceModifier: ViewModifier {
    let cornerRadius: CGFloat
    let tint: Color?
    let isInteractive: Bool
    let usesGlass: Bool

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *), usesGlass {
            content.glassEffect(resolvedGlass, in: surfaceShape)
        } else {
            content
                .background(surfaceShape.fill(.regularMaterial))
                .overlay(
                    surfaceShape.strokeBorder(
                        Color.appSeparator.opacity(0.8),
                        lineWidth: 1
                    )
                )
                .clipShape(surfaceShape)
        }
    }

    @available(macOS 26.0, *)
    private var resolvedGlass: Glass {
        var glass = tint.map { Glass.regular.tint($0) } ?? .regular
        if isInteractive {
            glass = glass.interactive()
        }
        return glass
    }

    private var surfaceShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }
}
```

说明：

- `usesGlass` 默认 `false`，所以所有现有调用点会自动变成 `.regularMaterial` 分支，不需要逐个删除。
- `isInteractive` 仍然只控制 `.interactive()`，不影响按钮点击。
- 非玻璃分支沿用现有 macOS < 26 的材质回退，视觉变化可控。
- 如果后续发现 `.regularMaterial` 仍然有性能压力，只需要把这里的 `.regularMaterial` 换成 `Color.appSurface`，一处生效。

---

## 4. 保留 Liquid Glass 的调用点（必须加 `usesGlass: true`）

只给以下“小控件”开启玻璃。其余调用点保持默认 `false`。

| 文件:行 | 控件 | 处理 |
|---|---|---|
| `SingDeck/DesignSystem/Components/PageActionComponents.swift:58` | `PageGlassIconButton`，Page 右上角操作按钮 | `appGlassSurface(...)` 末尾加 `usesGlass: true` |
| `SingDeck/DesignSystem/Components/AppControls.swift:218` | `AppGlassTabBar` 的单个 Tab | 加 `usesGlass: true` |
| `SingDeck/DesignSystem/Components/SettingsComponents.swift:97` | 设置分区展开/收起的小箭头按钮 | 加 `usesGlass: true` |
| `SingDeck/Features/Connections/Views/ConnectionsView.swift:344` | “重置”筛选按钮 | 加 `usesGlass: true` |
| `SingDeck/Features/Connections/Views/ConnectionsView.swift:397` | 排序菜单按钮 | 加 `usesGlass: true` |
| `SingDeck/Features/Connections/Views/ConnectionsView.swift:691` | 空状态里的操作按钮 | 加 `usesGlass: true` |
| `SingDeck/Features/Proxies/Views/ProxiesComponents.swift:353` | 代理组展开/收起箭头按钮 | 加 `usesGlass: true` |
| `SingDeck/Features/Proxies/Views/ProxiesComponents.swift:388` | 代理组测速按钮 | 加 `usesGlass: true` |
| `SingDeck/Features/Proxies/Views/ProxiesComponents.swift:412` | 代理节点控制按钮 | 加 `usesGlass: true` |

示例：

```swift
.appGlassSurface(
    cornerRadius: size / 2,
    tint: isActive ? Color.appAccent.opacity(0.13) : nil,
    isInteractive: true,
    usesGlass: true
)
```

注意：**只加 `usesGlass: true`，不要改 `isInteractive`、不要改按钮 action、不要改 frame/padding。**

---

## 5. 保留 `LiquidGlassGroup` 的分组（必须加 `usesGlass: true`）

这些分组里装的是上面的小控件，分组本身保留 `GlassEffectContainer`：

| 文件:行 | 用途 | 处理 |
|---|---|---|
| `SingDeck/Features/Profiles/Views/ProfilesView.swift:157` | 配置页右上角按钮组 | `LiquidGlassGroup(spacing: 6, usesGlass: true)` |
| `SingDeck/Features/Overrides/Views/OverridesView.swift:105` | 覆写页右上角按钮组 | 同上 |
| `SingDeck/Features/Proxies/Views/ProxiesView.swift:50` | 代理页右上角按钮组 | 同上 |
| `SingDeck/Features/Settings/Views/Components/GeoResourceSettingsSection.swift:15` | Geo 资源操作按钮组 | 同上 |
| `SingDeck/DesignSystem/Components/AppControls.swift:176` | `AppGlassTabBar` 的 Tab 容器 | 同上 |

如果某个 `LiquidGlassGroup` 里面没有任何 `usesGlass: true` 的子控件，就不要给它加 `true`；否则会创建空容器。

---

## 6. 明确关闭 Liquid Glass 的调用点（不需要补 `usesGlass`）

这些调用点保持默认 `false`，会自动变成材质背景。**不要给它们加 `usesGlass: true`。**

| 文件:行 | 角色 | 原因 |
|---|---|---|
| `SingDeck/DesignSystem/Components/PageActionComponents.swift:197` | `ManagedResourceCard` 整卡 | 大块内容卡，不是小控件 |
| `SingDeck/DesignSystem/Components/PageActionComponents.swift:576` | `PageAddMenuPanel` 弹出面板 | 浮层菜单，不是按钮/Tab |
| `SingDeck/DesignSystem/Components/AppControls.swift:65` | `AppSearchField` 搜索框 | 输入区域，先降级为材质 |
| `SingDeck/DesignSystem/Components/ErrorBanner.swift:13` | 错误横幅 | 状态提示，不是操作控件 |
| `SingDeck/DesignSystem/Components/SettingsComponents.swift:115` | 设置分区卡外壳 | 大块容器 |
| `SingDeck/DesignSystem/Components/SettingsComponents.swift:97` 之外的设置内容 | 分区内容 | 大块内容 |
| `SingDeck/Features/Dashboard/Views/Components/DashboardOverviewCards.swift:32` | `DashboardCard` 所有 Dashboard 卡片 | 大块内容卡 |
| `SingDeck/Features/Connections/Views/ConnectionsView.swift:162` | 连接页概览条 | 大块容器 |
| `SingDeck/Features/Connections/Views/ConnectionsView.swift:367` | 连接页筛选栏外壳 | 容器；里面的 Tab 单独保留玻璃 |
| `SingDeck/Features/Connections/Views/ConnectionsView.swift:430` | 连接表格外壳 | 大块内容 |
| `SingDeck/Features/Connections/Views/ConnectionsView.swift:704` | 空状态容器 | 大块提示 |
| `SingDeck/Features/Proxies/Views/ProxiesComponents.swift:211` | 代理组卡片 | 大块可点击卡，但不是小控件 |
| `SingDeck/Features/Proxies/Views/ProxiesComponents.swift:297` | 代理组图标块 | 装饰性图标 |
| `SingDeck/Features/Proxies/Views/ProxiesComponents.swift:598` | 代理节点图标块 | 装饰性图标 |
| `SingDeck/Features/Proxies/Views/ProxiesComponents.swift:637` | 代理节点卡片 | 大块可点击卡 |
| `SingDeck/Features/Proxies/Views/ProxiesComponents.swift:689` | 代理空状态 | 大块提示 |
| `SingDeck/App/Shell/SidebarView.swift:256` | 侧边栏底部内核状态卡 | 大块内容卡 |

注意：

- `ManagedResourceCard` 虽然整卡可点击，但它属于“卡片”而不是“小控件”。按本次策略，它关闭玻璃；卡片的点击行为不变。
- `DashboardCard` 关闭玻璃后，Dashboard 一屏 12 个独立 `glassEffect` 直接消失，这是本轮最大的性能收益。
- 原生 `Toggle(...).toggleStyle(.switch)`、`DashboardModeSegmentedControl` 不是 `appGlassSurface`，本轮不动。它们本来就是系统控件/自定义渐变，不涉及 Liquid Glass。

---

## 7. 行为不变的保证点

本轮只改“表面渲染”，不改任何业务逻辑：

- 所有 `Button` 的 `action`、`disabled`、`help`、`accessibilityLabel` 不变。
- 所有 `Toggle` 的绑定、开关状态、禁用条件不变。
- 所有 Tab 的 `selection`、动画、计数不变。
- 所有卡片的布局、padding、frame、文案不变。
- `usesGlass: true` 只影响 `.glassEffect` 是否执行，不影响点击命中。
- 非玻璃分支沿用现有 `.regularMaterial + 描边 + clipShape`，不会出现“没有背景”的透明卡片。
- `LiquidGlassGroup` 只有在 `usesGlass: true` 时才创建 `GlassEffectContainer`；没有玻璃子控件的分组会直接返回内容。

---

## 8. 验证清单

### 8.1 构建与测试

```bash
Scripts/build.sh debug
```

```bash
xcodebuild test \
  -project SingDeck.xcodeproj \
  -scheme SingDeck \
  -destination 'platform=macOS' \
  -derivedDataPath /tmp/SingDeckTest
```

### 8.2 玻璃开关审计

```bash
# 应该只出现在批准的小控件/分组上
grep -R "usesGlass: true" SingDeck
```

对照第 4、5 节的表逐项检查。**不要出现**在 `ManagedResourceCard`、`DashboardCard`、`ConnectionsView` 的概览/表格/筛选栏外壳、`SidebarCoreStatusView`、`PageAddMenuPanel` 等大块区域。

```bash
# 确认大块卡片没有残留 glass 调用
grep -n "appGlassSurface" SingDeck/DesignSystem/Components/PageActionComponents.swift SingDeck/Features/Dashboard/Views/Components/DashboardOverviewCards.swift SingDeck/App/Shell/SidebarView.swift
```

### 8.3 手动视觉与交互检查

1. Dashboard：12 张卡应是材质背景；右上角校验按钮仍有玻璃；系统代理/TUN 开关正常工作。
2. 配置页：卡片是材质；右上角刷新/添加按钮、添加菜单中的按钮可点击；卡片选中/切换正常。
3. 覆写页：卡片是材质；右上角按钮、脚本测试/预览正常。
4. 代理页：代理组/节点卡是材质；Tab、右上角按钮、组测速/展开按钮保留玻璃且可点击。
5. 连接页：概览、筛选栏、表格是材质；Tab、重置、排序、空状态操作按钮保留玻璃。
6. 设置页：分区卡是材质；展开箭头、Geo 操作按钮保留玻璃。
7. 侧边栏：底部状态卡是材质，点击仍能跳到 Dashboard。
8. 浅色/深色模式、窗口尺寸、所有文案不变。

### 8.4 性能对比

- 进入 Dashboard、Connections、Profiles、Proxies 各切换 10 次，记录是否有明显掉帧。
- 鼠标扫过配置/代理卡片，确认 hover/点击不再明显发黏。
- 用 Activity Monitor 或 Instruments 对比改造前后的 CPU/GPU 占用；重点看 `glassEffect`、`Core Animation`、`Metal`。
- 如果仍卡，说明玻璃只是放大器，下一步再做失效粒度/日志/连接优化（见第 10 节）。

---

## 9. 风险与回滚

| 风险 | 处理 |
|---|---|
| 大块卡片从玻璃变成材质，视觉上变“实” | 预期行为；先保证性能，后续再统一调材质透明度 |
| 忘记给某个小控件加 `usesGlass: true` | 只是该控件变成材质，不影响功能；按第 4 节表补齐 |
| `LiquidGlassGroup` 加了 `true` 但子控件没加 | 分组会创建空容器，视觉无玻璃；检查子控件 |
| `.regularMaterial` 仍有性能压力 | 在 `AppSurface.swift` 把非玻璃分支的 `.regularMaterial` 改成 `Color.appSurface`，一处生效 |
| 误改按钮 action/布局 | 本轮只允许加 `usesGlass` 参数，不允许改其他代码 |
| 需要回滚 | 回滚 `AppSurface.swift` 和所有 `usesGlass: true` 调用点即可；不涉及数据/状态迁移 |

---

## 10. 后续性能优化（不在本轮，另开 PR）

本轮只解决“玻璃太多、太大”的问题。如果改完还有卡顿，按以下顺序继续：

1. **日志不再全页失效**：`SingBoxManager` 每行日志都 `logs = 完整数组`，`CoreStatusModel`/`DashboardViewModel` 又转发 `objectWillChange`。建议日志单独 Store，节流发布，只让日志面板观察。
2. **拆 Dashboard 失效粒度**：`DashboardViewModel.bindServiceInvalidations` 聚合了 10 个 Service；建议按卡片拆子模型，或传不可变快照 + `Equatable`。
3. **Connections 去重**：`/connections` 解码移出 MainActor，去掉每行 `TimelineView`，降低整表刷新频率。
4. **hover 节流**：`ManagedResourceCard.onContinuousHover` 每次鼠标移动都更新 `hoverLocation`；只在标题截断时更新。
5. **系统代理状态缓存**：`refreshStatus()` 每次进 Dashboard 都批量起 `networksetup`，建议短时间缓存/合并。
6. **RuntimeCatalog 的 SHA/文件读取移出 MainActor**。

这些改动会触及 ViewModel/日志/连接逻辑，风险高于本轮，必须独立提交、独立验证。
