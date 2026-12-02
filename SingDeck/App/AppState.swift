import Combine
import Foundation

/// 应用级共享状态：组装基础设施、服务层与页面视图模型，并在退出时安全回收内核进程。
@MainActor
final class AppState: ObservableObject {
    /// 侧边栏当前选中的分区。允许为 nil 以兼容 `List` 的选择语义，
    /// 未选中时详情区域回落到仪表盘。
    @Published var selection: AppSection? = .dashboard

    /// 应用自身的基础信息，供设置页展示。
    let appInfo: AppInfo

    let fileStorage: FileStorage
    let singBoxManager: SingBoxManager
    let proxyService: ProxyService
    let profileService: ProfileService
    let overridesService: OverridesService
    let geoResourceService: GeoResourceService
    let dnsSettingsStore: DNSOverrideSettingsStore
    let runtimeConfigurationService: RuntimeConfigurationService
    let runtimeCatalogLoader: RuntimeCatalogLoader
    let clashAPIService: ClashAPIService
    let systemProxyService: SystemProxyService
    let diagnosticsService: DiagnosticsService
    let coreStatusModel: CoreStatusModel
    let dashboardViewModel: DashboardViewModel
    let profilesViewModel: ProfilesViewModel
    let overridesViewModel: OverridesViewModel
    let proxiesViewModel: ProxiesViewModel
    let connectionsViewModel: ConnectionsViewModel
    let settingsViewModel: SettingsViewModel

    init(
        appInfo: AppInfo = .current,
        fileStorage: FileStorage = FileStorage()
    ) {
        self.appInfo = appInfo
        self.fileStorage = fileStorage

        let overrideExecution = OverrideExecutionService()
        let geoBinder = GeoResourceBinder()
        let dnsBuilder = DNSConfigurationBuilder()
        let geoManifestStore = GeoResourceManifestStore(fileStorage: fileStorage)
        let geoDownloader = GeoResourceDownloader()
        let clashConfigurationLoader = ClashAPIConfigurationLoader(fileStorage: fileStorage)
        let proxyGroupOrderInspector = SingBoxProxyGroupOrderInspector()
        let systemProxyConfigurationLoader = SystemProxyConfigurationLoader()
        let runtimeCatalogInspector = SingBoxRuntimeProxyCatalogInspector()

        let clipboard = SystemClipboardWriter()
        let importFilePicker = AppKitImportFilePicker()
        let fileRevealer = WorkspaceFileRevealer()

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
        let dnsSettingsStore = DNSOverrideSettingsStore()
        let dnsSettingsProvider: DNSOverrideSettingsProvider = {
            try dnsSettingsStore.load()
        }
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
        let profileService = ProfileService(
            fileStorage: fileStorage,
            singBoxManager: manager,
            systemProxyCoordinator: systemProxyService
        )
        do {
            try profileService.sanitizeOverrideAssociations(
                validScriptIDs: Set(overridesService.scripts.map(\.id))
            )
        } catch {
            profileService.reportError("清理失效覆写关联失败：\(error.localizedDescription)")
        }
        let runtimeConfigurationResolver = RuntimeConfigurationResolver(
            fileStorage: fileStorage,
            profileService: profileService,
            overridesService: overridesService,
            runtimeConfigurationService: runtimeConfigurationService
        )
        let runtimeCatalogLoader = RuntimeCatalogLoader(
            proxyService: proxyService,
            profileService: profileService,
            overridesService: overridesService,
            runtimeConfigurationResolver: runtimeConfigurationResolver,
            inspector: runtimeCatalogInspector,
            dnsSettingsProvider: dnsSettingsProvider,
            geoManifestURL: fileStorage.geoManifestURL
        )
        let applicationDelayTester = SingBoxApplicationDelayTester(
            fileStorage: fileStorage,
            runtimeConfigurationResolver: runtimeConfigurationResolver
        )
        let proxySelectionStore = ProxySelectionStore(fileStorage: fileStorage)
        let clashAPIService = ClashAPIService(
            manager: manager,
            fileStorage: fileStorage,
            configurationLoader: clashConfigurationLoader,
            proxyGroupOrderInspector: proxyGroupOrderInspector
        )
        let diagnosticsService = DiagnosticsService()
        let coreStatusModel = CoreStatusModel(proxyService: proxyService, clashAPIService: clashAPIService)

        self.singBoxManager = manager
        self.proxyService = proxyService
        self.profileService = profileService
        self.overridesService = overridesService
        self.geoResourceService = geoResourceService
        self.dnsSettingsStore = dnsSettingsStore
        self.runtimeConfigurationService = runtimeConfigurationService
        self.runtimeCatalogLoader = runtimeCatalogLoader
        self.clashAPIService = clashAPIService
        self.systemProxyService = systemProxyService
        self.diagnosticsService = diagnosticsService
        self.coreStatusModel = coreStatusModel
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
        self.proxiesViewModel = ProxiesViewModel(
            clashAPIService: clashAPIService,
            proxyService: proxyService,
            profileService: profileService,
            overridesService: overridesService,
            runtimeCatalogLoader: runtimeCatalogLoader,
            applicationDelayTester: applicationDelayTester,
            proxySelectionStore: proxySelectionStore
        )
        self.connectionsViewModel = ConnectionsViewModel(clashAPIService: clashAPIService)
        self.settingsViewModel = SettingsViewModel(
            fileStorage: fileStorage,
            geoResourceService: geoResourceService,
            dnsSettingsStore: dnsSettingsStore,
            runtimeConfigurationResolver: runtimeConfigurationResolver,
            proxyService: proxyService,
            profileService: profileService,
            fileRevealer: fileRevealer
        )

        manager.setRuntimeConfigurationProvider { [weak runtimeConfigurationResolver] sourceURL in
            guard let runtimeConfigurationResolver else {
                return nil
            }
            return try await runtimeConfigurationResolver
                .prepareRuntimeConfiguration(sourceURL: sourceURL)
        }

        overridesService.onScriptDeleted = { [weak profileService] scriptID in
            do {
                try profileService?.clearOverrideAssociations(scriptID: scriptID)
            } catch {
                profileService?.reportError("清理已删除脚本的配置关联失败：\(error.localizedDescription)")
            }
        }

        Task {
            await manager.cleanUpResidualManagedProcesses()
            await proxyService.refreshCoreInfo()

            guard ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] != "1",
                  manager.binaryInfo.isReady,
                  manager.state.canStart else {
                return
            }

            do {
                try await manager.startBootstrap()
            } catch {
                // state 已置为 failed，UI 会显示。
            }
        }
    }

    private var didPrepareTermination = false

    /// 在 `applicationShouldTerminate` 的 `.terminateLater` 流程中同步执行。
    func prepareForTermination() {
        guard !didPrepareTermination else { return }
        didPrepareTermination = true
        systemProxyService.beginTermination()
        proxyService.terminateCoreSynchronouslyIfNeeded()
        systemProxyService.restoreSynchronouslyIfNeeded()
        singBoxManager.recordTerminationRecovery(
            systemProxyService.errorMessage ?? systemProxyService.lastRecoveryMessage ?? "退出时没有待恢复的系统代理快照。"
        )
    }
}
