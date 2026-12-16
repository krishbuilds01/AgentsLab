import AppKit
import Combine
import Foundation
import WebKit

private struct PersistedState: Codable {
    var tabs: [TabSession]
    var categories: [TabCategory]
    var savedProxies: [SavedProxy]
    var sshTunnels: [SSHTunnelConfig]
    var promptSnippets: [PromptSnippet]
    var selectedTabID: UUID?
    var nextAccountNumber: Int

    enum CodingKeys: String, CodingKey {
        case tabs, categories, savedProxies, sshTunnels, promptSnippets, selectedTabID, nextAccountNumber
    }

    init(
        tabs: [TabSession],
        categories: [TabCategory],
        savedProxies: [SavedProxy],
        sshTunnels: [SSHTunnelConfig],
        promptSnippets: [PromptSnippet],
        selectedTabID: UUID?,
        nextAccountNumber: Int
    ) {
        self.tabs = tabs
        self.categories = categories
        self.savedProxies = savedProxies
        self.sshTunnels = sshTunnels
        self.promptSnippets = promptSnippets
        self.selectedTabID = selectedTabID
        self.nextAccountNumber = nextAccountNumber
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tabs = try c.decodeIfPresent([TabSession].self, forKey: .tabs) ?? []
        categories = try c.decodeIfPresent([TabCategory].self, forKey: .categories) ?? []
        savedProxies = try c.decodeIfPresent([SavedProxy].self, forKey: .savedProxies) ?? []
        sshTunnels = try c.decodeIfPresent([SSHTunnelConfig].self, forKey: .sshTunnels) ?? []
        promptSnippets = try c.decodeIfPresent([PromptSnippet].self, forKey: .promptSnippets) ?? PromptSnippet.defaults
        selectedTabID = try c.decodeIfPresent(UUID.self, forKey: .selectedTabID)
        nextAccountNumber = try c.decodeIfPresent(Int.self, forKey: .nextAccountNumber) ?? (tabs.count + 1)
    }
}

@MainActor
final class SessionStore: ObservableObject {
    @Published var tabs: [TabSession] = []
    @Published var categories: [TabCategory] = []
    @Published var savedProxies: [SavedProxy] = []
    @Published var sshTunnels: [SSHTunnelConfig] = []
    @Published var promptSnippets: [PromptSnippet] = PromptSnippet.defaults
    @Published var selectedTabID: UUID?
    @Published var latestMetaOTP: String?
    @Published var appTheme: AppTheme = {
        if let raw = UserDefaults.standard.string(forKey: "com.agentslab.appTheme"),
           let t = AppTheme(rawValue: raw) {
            return t
        }
        return .pureBlack
    }() {
        didSet {
            UserDefaults.standard.set(appTheme.rawValue, forKey: "com.agentslab.appTheme")
        }
    }

    private var controllers: [UUID: WebTabController] = [:]
    private var lastUsedAt: [UUID: Date] = [:]
    private var hibernationTimer: Timer?
    private let maxActiveWebViews = 5
    private let idleHibernationSeconds: TimeInterval = 600
    private var nextAccountNumber: Int = 1
    let storageURL: URL
    private var saveWorkItem: DispatchWorkItem?
    private let saveQueue = DispatchQueue(label: "com.agentslab.session.save", qos: .utility)
    private var otpAutoHideWorkItem: DispatchWorkItem?
    private var pendingOTPReturnTabID: UUID?
    private var pendingOTPReturnExpiry: DispatchWorkItem?
    private var otpRefreshTimer: Timer?

    init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("MuseAccounts", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.storageURL = dir.appendingPathComponent("sessions.json")

        load()
        startHibernationTimer()
    }

    var selectedTab: TabSession? {
        guard let id = selectedTabID else { return nil }
        return tabs.first(where: { $0.id == id })
    }

    var activeController: WebTabController? {
        guard let id = selectedTabID else { return nil }
        return controller(for: id)
    }

    var pinnedTabs: [TabSession] {
        tabs.filter { $0.isPinned }
    }

    var uncategorizedTabs: [TabSession] {
        tabs.filter { !$0.isPinned && $0.categoryID == nil }
    }

    func tabs(inCategory categoryID: UUID) -> [TabSession] {
        tabs.filter { !$0.isPinned && $0.categoryID == categoryID }
    }

    func displayColor(for tab: TabSession) -> NSColor {
        if let catID = tab.categoryID, let cat = categories.first(where: { $0.id == catID }) {
            return tab.colorIndex >= 0 ? tab.accentNSColor : cat.color.nsColor
        }
        return tab.accentNSColor
    }

    func existingController(for tabID: UUID) -> WebTabController? {
        controllers[tabID]
    }

    func controller(for tabID: UUID) -> WebTabController? {
        lastUsedAt[tabID] = Date()
        if let existing = controllers[tabID] {
            existing.loadInitialIfNeeded()
            return existing
        }
        guard let tab = tabs.first(where: { $0.id == tabID }) else { return nil }
        let controller = WebTabController(
            tabID: tab.id,
            initialURLString: tab.urlString,
            homeURLString: tab.homeURLString,
            hoverLabel: tab.hoverLabel,
            locationPreset: tab.locationPreset,
            proxyConfig: tab.proxyConfig,
            isProxyEnabled: tab.isProxyEnabled,
            fingerprintSeed: tab.fingerprintSeed,
            isFingerprintShieldEnabled: tab.isFingerprintShieldEnabled
        )
        controller.onMetadataChange = { [weak self] title, urlString in
            self?.updateTabMetadata(id: tabID, title: title, urlString: urlString)
        }
        controller.onMetaOTPDetected = { [weak self] otp in
            self?.presentMetaOTP(otp)
        }
        controller.onEmailContinued = { [weak self] in
            self?.handleEmailContinued(fromTabID: tabID)
        }
        controllers[tabID] = controller
        controller.loadInitialIfNeeded()
        if isGmailTab(id: tabID) {
            controller.startContinuousGmailWatcher()
        }
        evictExcessWebViewsIfNeeded(keeping: tabID)
        return controller
    }

    private func startHibernationTimer() {
        hibernationTimer?.invalidate()
        hibernationTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.hibernateIdleTabs()
            }
        }
    }

    private func evictExcessWebViewsIfNeeded(keeping activeID: UUID) {
        guard controllers.count > maxActiveWebViews else { return }
        let candidates = controllers.keys
            .filter { $0 != activeID && !isGmailTab(id: $0) }
            .sorted { (lastUsedAt[$0] ?? .distantPast) < (lastUsedAt[$1] ?? .distantPast) }

        let activeNonGmailCount = controllers.keys.filter { !isGmailTab(id: $0) }.count
        let toEvict = max(0, activeNonGmailCount - maxActiveWebViews)
        for id in candidates.prefix(toEvict) {
            hibernateTab(id: id)
        }
    }

    private func hibernateIdleTabs() {
        let now = Date()
        for id in Array(controllers.keys) {
            guard id != selectedTabID, !isGmailTab(id: id) else { continue }
            // Keep pinned tabs slightly longer? Still hibernate if idle > 10 min; normal tabs > 5 min.
            let isPinned = tabs.first(where: { $0.id == id })?.isPinned ?? false
            let threshold = isPinned ? idleHibernationSeconds * 2 : idleHibernationSeconds
            if let last = lastUsedAt[id], now.timeIntervalSince(last) >= threshold {
                hibernateTab(id: id)
            }
        }
    }

    private func isGmailTab(id: UUID) -> Bool {
        guard let tab = tabs.first(where: { $0.id == id }) else { return false }
        return tab.urlString.lowercased().contains("mail.google.com")
    }

    func backgroundGmailWebViews(excluding activeID: UUID?) -> [WKWebView] {
        tabs.compactMap { tab in
            guard tab.id != activeID, isGmailTab(id: tab.id) else { return nil }
            return controllers[tab.id]?.webView
        }
    }

    private func handleEmailContinued(fromTabID tabID: UUID) {
        guard let gmailTab = tabs.first(where: { $0.urlString.lowercased().contains("mail.google.com") }),
              gmailTab.id != tabID else { return }

        pendingOTPReturnTabID = tabID
        pendingOTPReturnExpiry?.cancel()
        otpRefreshTimer?.invalidate()

        let expiry = DispatchWorkItem { [weak self] in
            self?.pendingOTPReturnTabID = nil
            self?.pendingOTPReturnExpiry = nil
            self?.otpRefreshTimer?.invalidate()
            self?.otpRefreshTimer = nil
        }
        pendingOTPReturnExpiry = expiry
        DispatchQueue.main.asyncAfter(deadline: .now() + 90.0, execute: expiry)

        // Immediately refresh Gmail, then keep refreshing every 3.0s until the new OTP arrives (or 90s timeout)
        let gmailID = gmailTab.id
        controller(for: gmailID)?.refreshGmailAndResetOTPWatcher()
        otpRefreshTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.pendingOTPReturnTabID != nil else { return }
                self.controller(for: gmailID)?.refreshGmailAndResetOTPWatcher()
            }
        }
    }

    private func presentMetaOTP(_ otp: String) {
        otpAutoHideWorkItem?.cancel()
        latestMetaOTP = otp

        pendingOTPReturnTabID = nil
        pendingOTPReturnExpiry?.cancel()
        pendingOTPReturnExpiry = nil
        otpRefreshTimer?.invalidate()
        otpRefreshTimer = nil

        let item = DispatchWorkItem { [weak self] in
            self?.latestMetaOTP = nil
            self?.otpAutoHideWorkItem = nil
        }
        otpAutoHideWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 10.0, execute: item)
    }

    func dismissMetaOTP() {
        otpAutoHideWorkItem?.cancel()
        otpAutoHideWorkItem = nil
        latestMetaOTP = nil
    }

    private func hibernateTab(id: UUID) {
        guard let ctrl = controllers.removeValue(forKey: id) else { return }
        // Don't hibernate while a download is actively running or loading
        if ctrl.isLoading {
            controllers[id] = ctrl
            return
        }
        ctrl.teardown()
    }

    func clearWebCachesKeepingLogins(completion: @escaping @MainActor () -> Void) {
        let cacheTypes: Set<String> = [
            WKWebsiteDataTypeDiskCache,
            WKWebsiteDataTypeMemoryCache,
            WKWebsiteDataTypeOfflineWebApplicationCache
        ]
        let allIDs = tabs.map(\.id)
        let group = DispatchGroup()
        for id in allIDs {
            group.enter()
            let store = WKWebsiteDataStore(forIdentifier: id)
            store.removeData(ofTypes: cacheTypes, modifiedSince: .distantPast) {
                group.leave()
            }
        }
        group.notify(queue: .main) {
            completion()
        }
    }

    @discardableResult
    func createTab(
        inCategory categoryID: UUID? = nil,
        customName: String? = nil,
        colorIndex: Int? = nil,
        urlString: String? = nil,
        locationPreset: LocationPreset = .newYork,
        proxyConfig: TabProxyConfig? = nil
    ) -> TabSession {
        let number = nextAccountNumber
        nextAccountNumber += 1
        let trimmedName = customName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = (trimmedName?.isEmpty == false) ? trimmedName : "Account \(number)"
        let resolvedColor = colorIndex ?? ((number - 1) % CategoryColor.allCases.count)
        let resolvedURL = Self.normalizedURLString(urlString)
        let tab = TabSession(
            id: UUID(),
            customName: finalName,
            pageTitle: "Muse AI",
            homeURLString: resolvedURL,
            urlString: resolvedURL,
            createdAt: Date(),
            colorIndex: resolvedColor,
            categoryID: categoryID,
            isPinned: false,
            hoverLabel: nil,
            locationPreset: locationPreset,
            proxyConfig: proxyConfig,
            isProxyEnabled: (proxyConfig?.isValid == true)
        )
        tabs.append(tab)
        if let categoryID, let cIdx = categories.firstIndex(where: { $0.id == categoryID }) {
            categories[cIdx].isCollapsed = false
        }
        selectedTabID = tab.id
        _ = controller(for: tab.id)
        saveNow()
        return tab
    }

    func selectTab(id: UUID) {
        guard tabs.contains(where: { $0.id == id }) else { return }
        selectedTabID = id
        _ = controller(for: id)
        scheduleSave()
    }

    func selectTab(at index: Int) {
        var visible: [TabSession] = pinnedTabs + uncategorizedTabs
        for cat in categories where !cat.isCollapsed {
            visible.append(contentsOf: tabs(inCategory: cat.id))
        }
        guard index >= 0 && index < visible.count else { return }
        selectTab(id: visible[index].id)
    }

    func renameTab(id: UUID, newName: String, hoverLabel: String? = nil) {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        tabs[idx].customName = trimmed.isEmpty ? nil : trimmed
        if let hoverLabel {
            let trimmedLabel = hoverLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            tabs[idx].hoverLabel = trimmedLabel.isEmpty ? nil : trimmedLabel
            controllers[id]?.updateHoverLabel(tabs[idx].hoverLabel)
        }
        saveNow()
    }

    func updateTabLocation(id: UUID, preset: LocationPreset, proxy: TabProxyConfig?) {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs[idx].locationPreset = preset
        tabs[idx].proxyConfig = proxy
        tabs[idx].isProxyEnabled = (proxy?.isValid == true)
        saveNow()
        controllers[id]?.updateLocationAndProxy(preset: preset, proxy: proxy, isProxyEnabled: tabs[idx].isProxyEnabled)
    }

    @discardableResult
    func toggleProxy(for id: UUID) -> Bool {
        guard let idx = tabs.firstIndex(where: { $0.id == id }),
              let ctrl = controller(for: id) else { return false }

        if tabs[idx].isProxyEnabled || ctrl.proxyScanMessage != nil {
            tabs[idx].isProxyEnabled = false
            saveNow()
            ctrl.disableProxy()
            return true
        }

        let candidates = buildProxyCandidates(startingAfter: nil, existing: tabs[idx].proxyConfig)
        guard !candidates.isEmpty else {
            return false
        }

        runProxyScan(for: id, ctrl: ctrl, candidates: candidates)
        return true
    }

    @discardableResult
    func switchToNextProxy(for id: UUID) -> Bool {
        guard let idx = tabs.firstIndex(where: { $0.id == id }),
              let ctrl = controller(for: id) else { return false }

        let candidates = buildProxyCandidates(startingAfter: tabs[idx].proxyConfig, existing: nil, reverse: false)
        guard !candidates.isEmpty else {
            return false
        }

        runProxyScan(for: id, ctrl: ctrl, candidates: candidates)
        return true
    }

    @discardableResult
    func switchToPreviousProxy(for id: UUID) -> Bool {
        guard let idx = tabs.firstIndex(where: { $0.id == id }),
              let ctrl = controller(for: id) else { return false }

        let candidates = buildProxyCandidates(startingAfter: tabs[idx].proxyConfig, existing: nil, reverse: true)
        guard !candidates.isEmpty else {
            return false
        }

        runProxyScan(for: id, ctrl: ctrl, candidates: candidates)
        return true
    }

    private func buildProxyCandidates(startingAfter current: TabProxyConfig?, existing: TabProxyConfig?, reverse: Bool = false) -> [TabProxyConfig] {
        let nonFailed = savedProxies.filter { $0.health != .failed }
        let pool = nonFailed.isEmpty ? savedProxies : nonFailed

        var orderedSaved = pool
        if let current,
           let curIdx = pool.firstIndex(where: {
               $0.config.host.caseInsensitiveCompare(current.host) == .orderedSame && $0.config.port == current.port
           }) {
            if reverse {
                let before = Array(pool.prefix(curIdx).reversed())
                let after = Array(pool.dropFirst(curIdx + 1).reversed())
                orderedSaved = before + after
            } else {
                let after = Array(pool.dropFirst(curIdx + 1))
                let before = Array(pool.prefix(curIdx))
                orderedSaved = after + before
            }
        } else if reverse {
            orderedSaved = Array(pool.reversed())
        }

        var candidates: [TabProxyConfig] = []
        if let existing, existing.isValid {
            candidates.append(existing)
        }
        for sp in orderedSaved {
            let cfg = sp.config
            if cfg.isValid && !candidates.contains(where: {
                $0.kind == cfg.kind && $0.host.caseInsensitiveCompare(cfg.host) == .orderedSame && $0.port == cfg.port
            }) {
                candidates.append(cfg)
            }
            let altKind: TabProxyConfig.ProxyKind = (cfg.kind == .http) ? .socks5 : .http
            let altCfg = TabProxyConfig(kind: altKind, host: cfg.host, port: cfg.port, username: cfg.username, password: cfg.password)
            if altCfg.isValid && !candidates.contains(where: {
                $0.kind == altCfg.kind && $0.host.caseInsensitiveCompare(altCfg.host) == .orderedSame && $0.port == altCfg.port
            }) {
                candidates.append(altCfg)
            }
        }
        return candidates
    }

    private func runProxyScan(for id: UUID, ctrl: WebTabController, candidates: [TabProxyConfig]) {
        ctrl.enableProxyAndFindWorking(
            candidates: candidates,
            onFound: { [weak self] working, status, failedCandidates, directOnline in
                guard let self, let i = self.tabs.firstIndex(where: { $0.id == id }) else { return }
                self.tabs[i].proxyConfig = working
                self.tabs[i].isProxyEnabled = true

                if let spIdx = self.savedProxies.firstIndex(where: {
                    $0.config.host.caseInsensitiveCompare(working.host) == .orderedSame && $0.config.port == working.port
                }) {
                    self.savedProxies[spIdx].config.kind = working.kind
                    self.savedProxies[spIdx].label = working.displaySummary
                    self.savedProxies[spIdx].health = .working
                    self.savedProxies[spIdx].lastResolvedInfo = status.displayText
                }

                if directOnline {
                    self.markFailedProxies(failedCandidates, keepingHost: working.host, keepingPort: working.port)
                }
                self.saveNow()
            },
            onNoneWorking: { [weak self] failedCandidates, directOnline in
                guard let self, let i = self.tabs.firstIndex(where: { $0.id == id }) else { return }
                self.tabs[i].isProxyEnabled = false
                if directOnline {
                    self.markFailedProxies(failedCandidates, keepingHost: nil, keepingPort: nil)
                }
                self.saveNow()
            }
        )
    }

    private func markFailedProxies(_ failed: [TabProxyConfig], keepingHost: String?, keepingPort: UInt16?) {
        guard !failed.isEmpty else { return }
        for idx in savedProxies.indices {
            let sp = savedProxies[idx]
            if let keepingHost, let keepingPort,
               sp.config.host.caseInsensitiveCompare(keepingHost) == .orderedSame && sp.config.port == keepingPort {
                continue
            }
            if failed.contains(where: { $0.host.caseInsensitiveCompare(sp.config.host) == .orderedSame && $0.port == sp.config.port }) {
                savedProxies[idx].health = .failed
            }
        }
    }

    func togglePin(tabID: UUID) {
        guard let idx = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        tabs[idx].isPinned.toggle()
        saveNow()
    }

    func moveTab(tabID: UUID, toCategory categoryID: UUID?) {
        guard let idx = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        tabs[idx].categoryID = categoryID
        if categoryID != nil {
            tabs[idx].isPinned = false
        }
        if let categoryID, let cIdx = categories.firstIndex(where: { $0.id == categoryID }) {
            categories[cIdx].isCollapsed = false
        }
        saveNow()
    }

    func reorderTab(draggedID: UUID, targetID: UUID, insertAfter: Bool) {
        guard draggedID != targetID,
              let fromIdx = tabs.firstIndex(where: { $0.id == draggedID }),
              let targetTab = tabs.first(where: { $0.id == targetID }) else { return }

        var moving = tabs.remove(at: fromIdx)
        moving.isPinned = targetTab.isPinned
        if !targetTab.isPinned {
            moving.categoryID = targetTab.categoryID
        }

        guard let toIdx = tabs.firstIndex(where: { $0.id == targetID }) else {
            tabs.append(moving)
            saveNow()
            return
        }

        let insertionIndex = insertAfter ? toIdx + 1 : toIdx
        tabs.insert(moving, at: min(insertionIndex, tabs.count))
        saveNow()
    }

    func reorderCategory(draggedID: UUID, targetID: UUID, insertAfter: Bool) {
        guard draggedID != targetID,
              let fromIdx = categories.firstIndex(where: { $0.id == draggedID }) else { return }
        let moving = categories.remove(at: fromIdx)
        guard let toIdx = categories.firstIndex(where: { $0.id == targetID }) else {
            categories.append(moving)
            saveNow()
            return
        }
        let insertionIndex = insertAfter ? toIdx + 1 : toIdx
        categories.insert(moving, at: min(insertionIndex, categories.count))
        saveNow()
    }

    func dropTab(draggedID: UUID, ontoCategory categoryID: UUID) {
        guard let fromIdx = tabs.firstIndex(where: { $0.id == draggedID }) else { return }
        var moving = tabs.remove(at: fromIdx)
        moving.isPinned = false
        moving.categoryID = categoryID
        tabs.append(moving)

        if let cIdx = categories.firstIndex(where: { $0.id == categoryID }) {
            categories[cIdx].isCollapsed = false
        }
        saveNow()
    }

    func deleteTab(id: UUID) {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return }

        if let ctrl = controllers.removeValue(forKey: id) {
            ctrl.teardown()
        }

        tabs.remove(at: idx)

        if selectedTabID == id {
            if tabs.isEmpty {
                selectedTabID = nil
            } else {
                let nextIdx = min(idx, tabs.count - 1)
                selectedTabID = tabs[nextIdx].id
                _ = controller(for: tabs[nextIdx].id)
            }
        }

        saveNow()

        // Permanently delete the isolated WebKit data store for this tab UUID.
        WKWebsiteDataStore.remove(forIdentifier: id) { _ in }
    }

    func resetTabSession(id: UUID) {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        if let ctrl = controllers.removeValue(forKey: id) {
            ctrl.teardown()
        }
        tabs[idx].urlString = TabSession.defaultURLString
        tabs[idx].pageTitle = "Muse AI"
        saveNow()

        WKWebsiteDataStore.remove(forIdentifier: id) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.selectedTabID == id {
                    _ = self.controller(for: id)
                    self.objectWillChange.send()
                }
            }
        }
    }

    func teardownAllControllers() {
        for (_, ctrl) in controllers {
            ctrl.teardown()
        }
        controllers.removeAll()
    }

    func reloadFromDisk() {
        teardownAllControllers()
        load()
        startHibernationTimer()
    }

    // MARK: - Categories

    @discardableResult
    func createCategory(name: String, color: CategoryColor) -> TabCategory {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmed.isEmpty ? "Category \(categories.count + 1)" : trimmed
        let category = TabCategory(name: finalName, color: color, isCollapsed: false)
        categories.append(category)
        saveNow()
        return category
    }

    func renameCategory(id: UUID, newName: String) {
        guard let idx = categories.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            categories[idx].name = trimmed
            saveNow()
        }
    }

    func setCategoryColor(id: UUID, color: CategoryColor) {
        guard let idx = categories.firstIndex(where: { $0.id == id }) else { return }
        categories[idx].color = color
        saveNow()
    }

    func toggleCategoryCollapsed(id: UUID) {
        guard let idx = categories.firstIndex(where: { $0.id == id }) else { return }
        categories[idx].isCollapsed.toggle()
        saveNow()
    }

    func deleteCategory(id: UUID, deleteTabs: Bool) {
        guard let cIdx = categories.firstIndex(where: { $0.id == id }) else { return }
        categories.remove(at: cIdx)

        if deleteTabs {
            let tabIDs = tabs.filter { $0.categoryID == id }.map(\.id)
            for tid in tabIDs {
                deleteTab(id: tid)
            }
        } else {
            for idx in tabs.indices where tabs[idx].categoryID == id {
                tabs[idx].categoryID = nil
            }
            saveNow()
        }
    }

    // MARK: - Saved Proxies

    @discardableResult
    func importProxyList(from rawText: String) -> Int {
        let lines = rawText.components(separatedBy: .newlines)
        var added = 0

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard let config = Self.parseProxyLine(line) else { continue }

            let alreadyExists = savedProxies.contains {
                $0.config.kind == config.kind &&
                $0.config.host.caseInsensitiveCompare(config.host) == .orderedSame &&
                $0.config.port == config.port
            }
            if !alreadyExists {
                savedProxies.append(SavedProxy(config: config))
                added += 1
            }
        }

        if added > 0 {
            saveNow()
        }
        return added
    }

    private static func normalizedURLString(_ raw: String?) -> String {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else { return TabSession.defaultURLString }
        if trimmed.contains("://") {
            return trimmed
        }
        return "https://\(trimmed)"
    }

    func removeSavedProxy(id: UUID) {
        let removed = savedProxies.first(where: { $0.id == id })?.config
        savedProxies.removeAll { $0.id == id }
        if let removed {
            disableAndReloadTabsUsing(proxy: removed)
        }
        saveNow()
    }

    func removeFailedProxies() {
        let removed = savedProxies.filter { $0.health == .failed }.map(\.config)
        savedProxies.removeAll { $0.health == .failed }
        for cfg in removed {
            disableAndReloadTabsUsing(proxy: cfg)
        }
        saveNow()
    }

    private func disableAndReloadTabsUsing(proxy: TabProxyConfig) {
        for idx in tabs.indices where tabs[idx].isProxyEnabled {
            if let active = tabs[idx].proxyConfig,
               active.host.caseInsensitiveCompare(proxy.host) == .orderedSame && active.port == proxy.port {
                tabs[idx].isProxyEnabled = false
                tabs[idx].proxyConfig = nil
                controllers[tabs[idx].id]?.disableProxy()
            }
        }
    }

    func checkAllSavedProxies(completion: @escaping @MainActor (Bool) -> Void) {
        let snapshot = savedProxies
        Task { @MainActor [weak self] in
            let online = await WebTabController.isDirectInternetOnline()
            guard online else {
                completion(false)
                return
            }

            let results: [(UUID, ProxyHealth, TabProxyConfig.ProxyKind?, String?)] = await withTaskGroup(
                of: (UUID, ProxyHealth, TabProxyConfig.ProxyKind?, String?).self
            ) { group in
                for sp in snapshot {
                    group.addTask {
                        let primary = await WebTabController.testProxy(sp.config)
                        if !primary.isError {
                            return (sp.id, .working, sp.config.kind, primary.displayText)
                        }
                        let altKind: TabProxyConfig.ProxyKind = (sp.config.kind == .http) ? .socks5 : .http
                        let altCfg = TabProxyConfig(
                            kind: altKind,
                            host: sp.config.host,
                            port: sp.config.port,
                            username: sp.config.username,
                            password: sp.config.password
                        )
                        let alt = await WebTabController.testProxy(altCfg)
                        if !alt.isError {
                            return (sp.id, .working, altKind, alt.displayText)
                        }
                        return (sp.id, .failed, nil, nil)
                    }
                }
                var out: [(UUID, ProxyHealth, TabProxyConfig.ProxyKind?, String?)] = []
                for await item in group {
                    out.append(item)
                }
                return out
            }

            guard let self else { return }
            for (id, health, workingKind, info) in results {
                if let idx = self.savedProxies.firstIndex(where: { $0.id == id }) {
                    self.savedProxies[idx].health = health
                    self.savedProxies[idx].lastResolvedInfo = info
                    if let workingKind {
                        self.savedProxies[idx].config.kind = workingKind
                        self.savedProxies[idx].label = self.savedProxies[idx].config.displaySummary
                    }
                }
            }
            self.saveNow()
            completion(true)
        }
    }

    func clearSavedProxies() {
        let all = savedProxies.map(\.config)
        savedProxies.removeAll()
        for cfg in all {
            disableAndReloadTabsUsing(proxy: cfg)
        }
        saveNow()
    }

    private static func parseProxyLine(_ line: String) -> TabProxyConfig? {
        var working = line
        var kind: TabProxyConfig.ProxyKind = .http

        if working.lowercased().hasPrefix("socks5://") {
            kind = .socks5
            working = String(working.dropFirst("socks5://".count))
        } else if working.lowercased().hasPrefix("socks://") {
            kind = .socks5
            working = String(working.dropFirst("socks://".count))
        } else if working.lowercased().hasPrefix("https://") {
            kind = .http
            working = String(working.dropFirst("https://".count))
        } else if working.lowercased().hasPrefix("http://") {
            kind = .http
            working = String(working.dropFirst("http://".count))
        }

        // Format: user:pass@host:port
        if let atIdx = working.lastIndex(of: "@") {
            let authPart = String(working[..<atIdx])
            let hostPart = String(working[working.index(after: atIdx)...])
            let hostComps = hostPart.split(separator: ":", maxSplits: 1).map(String.init)
            guard hostComps.count == 2, let port = UInt16(hostComps[1]), port > 0 else { return nil }
            let authComps = authPart.split(separator: ":", maxSplits: 1).map(String.init)
            let user = authComps.first
            let pass = authComps.count > 1 ? authComps[1] : nil
            return TabProxyConfig(kind: kind, host: hostComps[0], port: port, username: user, password: pass)
        }

        // Format: host:port:user:pass or host:port
        let parts = working.split(separator: ":").map(String.init)
        if parts.count == 2, let port = UInt16(parts[1]), port > 0 {
            let inferredKind: TabProxyConfig.ProxyKind = (!line.contains("://") && (port == 1080 || port == 1081)) ? .socks5 : kind
            return TabProxyConfig(kind: inferredKind, host: parts[0], port: port, username: nil, password: nil)
        }
        if parts.count >= 4, let port = UInt16(parts[1]), port > 0 {
            let inferredKind: TabProxyConfig.ProxyKind = (!line.contains("://") && (port == 1080 || port == 1081)) ? .socks5 : kind
            return TabProxyConfig(kind: inferredKind, host: parts[0], port: port, username: parts[2], password: parts[3])
        }
        return nil
    }

    // MARK: - Persistence

    private func updateTabMetadata(id: UUID, title: String?, urlString: String?) {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        var changed = false
        if let title, !title.isEmpty, tabs[idx].pageTitle != title {
            tabs[idx].pageTitle = title
            changed = true
        }
        if let urlString, !urlString.isEmpty, tabs[idx].urlString != urlString {
            tabs[idx].urlString = urlString
            changed = true
            if urlString.lowercased().contains("mail.google.com") {
                controllers[id]?.startContinuousGmailWatcher()
            }
        }
        if changed {
            scheduleSave()
        }
    }

    private func load() {
        if let data = try? Data(contentsOf: storageURL),
           let state = try? JSONDecoder().decode(PersistedState.self, from: data) {
            self.tabs = state.tabs.map { tab in
                var t = tab
                let lowerHome = t.homeURLString.lowercased()
                if lowerHome.contains("muse.ai") || lowerHome.contains("auth.meta.com") || lowerHome.contains("accountscenter.meta.com") {
                    t.homeURLString = TabSession.defaultURLString
                }
                return t
            }
            self.categories = state.categories
            self.savedProxies = state.savedProxies
            self.sshTunnels = state.sshTunnels
            self.promptSnippets = state.promptSnippets
            self.nextAccountNumber = max(state.nextAccountNumber, state.tabs.count + 1)
            if let sel = state.selectedTabID, state.tabs.contains(where: { $0.id == sel }) {
                self.selectedTabID = sel
            } else {
                self.selectedTabID = state.tabs.first?.id
            }
            if let sel = self.selectedTabID {
                _ = controller(for: sel)
            }
            // Preload any Gmail tabs + up to 2 pinned tabs so switching is 0ms
            for tab in self.tabs where isGmailTab(id: tab.id) {
                _ = controller(for: tab.id)
            }
            for tab in self.tabs.filter({ $0.isPinned && !isGmailTab(id: $0.id) }).prefix(2) {
                _ = controller(for: tab.id)
            }
            return
        }

        // First launch: create one initial tab
        createTab()
    }

    private func scheduleSave() {
        saveWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.saveNow()
        }
        saveWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: item)
    }

    func saveNow(sync: Bool = false) {
        saveWorkItem?.cancel()
        saveWorkItem = nil
        let state = PersistedState(
            tabs: tabs,
            categories: categories,
            savedProxies: savedProxies,
            sshTunnels: sshTunnels,
            promptSnippets: promptSnippets,
            selectedTabID: selectedTabID,
            nextAccountNumber: nextAccountNumber
        )
        guard let data = try? JSONEncoder().encode(state) else { return }
        let url = storageURL
        if sync {
            saveQueue.sync {
                try? data.write(to: url, options: .atomic)
            }
        } else {
            saveQueue.async {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    // MARK: - Fingerprint Shield & Tab Notes

    func toggleFingerprintShield(for tabID: UUID) {
        guard let idx = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        tabs[idx].isFingerprintShieldEnabled.toggle()
        let enabled = tabs[idx].isFingerprintShieldEnabled
        controllers[tabID]?.updateFingerprintShield(enabled)
        scheduleSave()
    }

    func updateTabNotes(tabID: UUID, notes: String) {
        guard let idx = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        tabs[idx].notes = notes
        scheduleSave()
    }

    @discardableResult
    func hibernateAllBackgroundTabs() -> Int {
        var count = 0
        for id in Array(controllers.keys) {
            if id == selectedTabID || isGmailTab(id: id) { continue }
            controllers.removeValue(forKey: id)
            count += 1
        }
        return count
    }

    // MARK: - SSH Tunnels

    func nextAvailableSocksPort() -> UInt16 {
        let used = Set(sshTunnels.map(\.localSocksPort))
        var port: UInt16 = 10810
        while used.contains(port) && port < 11000 {
            port += 1
        }
        return port
    }

    func addSSHTunnel(_ config: SSHTunnelConfig) {
        sshTunnels.append(config)
        scheduleSave()
    }

    func removeSSHTunnel(id: UUID) {
        TunnelManager.shared.stopTunnel(id: id)
        sshTunnels.removeAll { $0.id == id }
        scheduleSave()
    }

    func applySSHTunnel(_ tunnel: SSHTunnelConfig, to tabID: UUID) async -> Bool {
        let ok = await TunnelManager.shared.startTunnel(tunnel)
        guard ok else { return false }
        guard let idx = tabs.firstIndex(where: { $0.id == tabID }) else { return false }
        let proxy = tunnel.proxyConfig
        tabs[idx].proxyConfig = proxy
        tabs[idx].isProxyEnabled = true
        controllers[tabID]?.updateLocationAndProxy(preset: tabs[idx].locationPreset, proxy: proxy, isProxyEnabled: true)
        scheduleSave()
        return true
    }

    // MARK: - Prompt Snippets

    func addPromptSnippet(title: String, content: String) {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanContent.isEmpty else { return }
        let item = PromptSnippet(
            title: cleanTitle.isEmpty ? "Untitled Prompt" : cleanTitle,
            content: cleanContent
        )
        promptSnippets.insert(item, at: 0)
        scheduleSave()
    }

    func updatePromptSnippet(id: UUID, title: String, content: String) {
        guard let idx = promptSnippets.firstIndex(where: { $0.id == id }) else { return }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanContent.isEmpty else { return }
        promptSnippets[idx].title = cleanTitle.isEmpty ? "Untitled Prompt" : cleanTitle
        promptSnippets[idx].content = cleanContent
        scheduleSave()
    }

    func removePromptSnippet(id: UUID) {
        promptSnippets.removeAll { $0.id == id }
        scheduleSave()
    }
}
