import Combine
import Foundation
import SwiftUI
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

    private var controllers: [UUID: WebTabController] = [:]
    private var lastUsedAt: [UUID: Date] = [:]
    private let maxActiveWebViews = 4
    private var nextAccountNumber: Int = 1
    let storageURL: URL
    private var saveWorkItem: DispatchWorkItem?
    private var otpAutoHideWorkItem: DispatchWorkItem?
    private var otpRefreshTimer: Timer?
    private var otpWaitExpiry: DispatchWorkItem?
    private var isWaitingForOTP = false

    init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("AgentsLab", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.storageURL = dir.appendingPathComponent("sessions.json")
        load()
    }

    var selectedTab: TabSession? {
        guard let id = selectedTabID else { return nil }
        return tabs.first(where: { $0.id == id })
    }

    var activeController: WebTabController? {
        guard let id = selectedTabID else { return nil }
        return controller(for: id)
    }

    var pinnedTabs: [TabSession] { tabs.filter { $0.isPinned } }
    var uncategorizedTabs: [TabSession] { tabs.filter { !$0.isPinned && $0.categoryID == nil } }
    func tabs(inCategory categoryID: UUID) -> [TabSession] { tabs.filter { !$0.isPinned && $0.categoryID == categoryID } }

    func displayColor(for tab: TabSession) -> Color {
        if let catID = tab.categoryID, let cat = categories.first(where: { $0.id == catID }) {
            return tab.colorIndex >= 0 ? tab.accentColor : cat.color.color
        }
        return tab.accentColor
    }

    func existingController(for tabID: UUID) -> WebTabController? { controllers[tabID] }

    func controller(for tabID: UUID) -> WebTabController? {
        lastUsedAt[tabID] = Date()
        if let existing = controllers[tabID] {
            existing.loadInitialIfNeeded()
            return existing
        }
        guard let tab = tabs.first(where: { $0.id == tabID }) else { return nil }
        let ctrl = WebTabController(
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
        ctrl.onMetadataChange = { [weak self] title, urlString in
            self?.updateTabMetadata(id: tabID, title: title, urlString: urlString)
        }
        ctrl.onMetaOTPDetected = { [weak self] otp in
            self?.presentMetaOTP(otp)
        }
        ctrl.onEmailContinued = { [weak self] in
            self?.handleOTPScreenVisible(fromTabID: tabID)
        }
        controllers[tabID] = ctrl
        ctrl.loadInitialIfNeeded()
        if isGmailTab(id: tabID) {
            ctrl.startContinuousGmailWatcher()
        }
        evictExcessWebViewsIfNeeded(keeping: tabID)
        return ctrl
    }

    private func evictExcessWebViewsIfNeeded(keeping activeID: UUID) {
        let nonGmail = controllers.keys.filter { $0 != activeID && !isGmailTab(id: $0) }
        if nonGmail.count <= maxActiveWebViews { return }
        let sorted = nonGmail.sorted { (lastUsedAt[$0] ?? .distantPast) < (lastUsedAt[$1] ?? .distantPast) }
        for id in sorted.prefix(nonGmail.count - maxActiveWebViews) {
            controllers.removeValue(forKey: id)?.teardown()
        }
    }

    private func isGmailTab(id: UUID) -> Bool {
        tabs.first(where: { $0.id == id })?.urlString.lowercased().contains("mail.google.com") == true
    }

    func backgroundGmailWebViews(excluding activeID: UUID?) -> [WKWebView] {
        tabs.compactMap { tab in
            guard tab.id != activeID, isGmailTab(id: tab.id) else { return nil }
            return controllers[tab.id]?.webView
        }
    }

    private func handleOTPScreenVisible(fromTabID tabID: UUID) {
        guard let gmailTab = tabs.first(where: { $0.urlString.lowercased().contains("mail.google.com") }),
              gmailTab.id != tabID else { return }
        isWaitingForOTP = true
        otpRefreshTimer?.invalidate()
        otpWaitExpiry?.cancel()
        let expiry = DispatchWorkItem { [weak self] in
            self?.isWaitingForOTP = false
            self?.otpRefreshTimer?.invalidate()
            self?.otpRefreshTimer = nil
        }
        otpWaitExpiry = expiry
        DispatchQueue.main.asyncAfter(deadline: .now() + 90.0, execute: expiry)

        let gmailID = gmailTab.id
        controller(for: gmailID)?.refreshGmailAndResetOTPWatcher()
        otpRefreshTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isWaitingForOTP else { return }
                self.controller(for: gmailID)?.refreshGmailAndResetOTPWatcher()
            }
        }
    }

    private func presentMetaOTP(_ otp: String) {
        otpAutoHideWorkItem?.cancel()
        latestMetaOTP = otp
        isWaitingForOTP = false
        otpRefreshTimer?.invalidate()
        otpRefreshTimer = nil

        let item = DispatchWorkItem { [weak self] in
            self?.latestMetaOTP = nil
        }
        otpAutoHideWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 10.0, execute: item)
    }

    func dismissMetaOTP() {
        otpAutoHideWorkItem?.cancel()
        latestMetaOTP = nil
    }

    @discardableResult
    func createTab(
        name: String? = nil,
        urlString: String? = nil,
        hoverLabel: String? = nil,
        categoryID: UUID? = nil,
        colorIndex: Int? = nil,
        locationPreset: LocationPreset = .newYork
    ) -> TabSession {
        let num = nextAccountNumber
        nextAccountNumber += 1
        let chosenName = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = (chosenName?.isEmpty == false) ? chosenName! : "Muse \(num)"
        let cleanLabel = hoverLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalColor = colorIndex ?? ((num - 1) % CategoryColor.allCases.count)
        let finalURL = Self.normalizedURL(from: urlString)

        let tab = TabSession(
            customName: finalName,
            pageTitle: finalName,
            homeURLString: finalURL,
            urlString: finalURL,
            colorIndex: finalColor,
            categoryID: categoryID,
            hoverLabel: (cleanLabel?.isEmpty == false) ? cleanLabel : nil,
            locationPreset: locationPreset
        )
        tabs.append(tab)
        selectedTabID = tab.id
        _ = controller(for: tab.id)
        saveNow()
        return tab
    }

    static func normalizedURL(from raw: String?) -> String {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty { return TabSession.defaultURLString }
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") { return trimmed }
        return "https://\(trimmed)"
    }

    func selectTab(id: UUID) {
        guard tabs.contains(where: { $0.id == id }) else { return }
        selectedTabID = id
        _ = controller(for: id)
        scheduleSave()
    }

    func togglePin(tabID: UUID) {
        guard let idx = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        tabs[idx].isPinned.toggle()
        saveNow()
    }

    func renameTab(id: UUID, newName: String, hoverLabel: String? = nil) {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        tabs[idx].customName = trimmed.isEmpty ? nil : trimmed
        if let hoverLabel {
            let clean = hoverLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            tabs[idx].hoverLabel = clean.isEmpty ? nil : clean
            controllers[id]?.updateHoverLabel(tabs[idx].hoverLabel)
        }
        saveNow()
    }

    func toggleFingerprintShield(for tabID: UUID) {
        guard let idx = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        tabs[idx].isFingerprintShieldEnabled.toggle()
        controllers[tabID]?.updateFingerprintShield(tabs[idx].isFingerprintShieldEnabled)
        scheduleSave()
    }

    func updateTabNotes(tabID: UUID, notes: String) {
        guard let idx = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        tabs[idx].notes = notes
        scheduleSave()
    }

    func updateTabLocation(id: UUID, preset: LocationPreset) {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs[idx].locationPreset = preset
        controllers[id]?.updateLocationAndProxy(preset: preset, proxy: tabs[idx].proxyConfig, isProxyEnabled: tabs[idx].isProxyEnabled)
        saveNow()
    }

    func deleteTab(id: UUID) {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        controllers.removeValue(forKey: id)?.teardown()
        tabs.remove(at: idx)
        if selectedTabID == id {
            selectedTabID = tabs.first?.id
        }
        let store = WKWebsiteDataStore(forIdentifier: id)
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        store.fetchDataRecords(ofTypes: types) { records in
            store.removeData(ofTypes: types, for: records) {}
        }
        saveNow()
    }

    func createCategory(name: String, color: CategoryColor) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        categories.append(TabCategory(name: trimmed, color: color))
        saveNow()
    }

    func toggleCategoryCollapsed(id: UUID) {
        guard let idx = categories.firstIndex(where: { $0.id == id }) else { return }
        categories[idx].isCollapsed.toggle()
        scheduleSave()
    }

    func deleteCategory(id: UUID, deleteTabs: Bool) {
        if deleteTabs {
            let ids = tabs.filter { $0.categoryID == id && !$0.isPinned }.map(\.id)
            ids.forEach { deleteTab(id: $0) }
        } else {
            for i in tabs.indices where tabs[i].categoryID == id {
                tabs[i].categoryID = nil
            }
        }
        categories.removeAll { $0.id == id }
        saveNow()
    }

    // MARK: - Proxies

    func toggleProxy(for id: UUID) -> Bool {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return false }
        if tabs[idx].isProxyEnabled {
            tabs[idx].isProxyEnabled = false
            controllers[id]?.disableProxy()
            saveNow()
            return true
        }
        let candidates = orderedProxyCandidates(startingAfter: tabs[idx].proxyConfig)
        guard !candidates.isEmpty else { return false }
        let ctrl = controller(for: id)
        ctrl?.enableProxyAndFindWorking(candidates: candidates, onFound: { [weak self] working, status, _, _ in
            guard let self, let tIdx = self.tabs.firstIndex(where: { $0.id == id }) else { return }
            self.tabs[tIdx].proxyConfig = working
            self.tabs[tIdx].isProxyEnabled = true
            self.markProxyWorking(working, info: status.displayText)
            self.saveNow()
        }, onNoneWorking: { [weak self] failed, directOnline in
            guard let self, let tIdx = self.tabs.firstIndex(where: { $0.id == id }) else { return }
            self.tabs[tIdx].isProxyEnabled = false
            if directOnline { self.markProxiesFailed(failed) }
            self.saveNow()
        })
        return true
    }

    func switchToNextProxy(for id: UUID, reverse: Bool = false) -> Bool {
        guard let idx = tabs.firstIndex(where: { $0.id == id }), !savedProxies.isEmpty else { return false }
        let candidates = orderedProxyCandidates(startingAfter: tabs[idx].proxyConfig, reverse: reverse)
        guard !candidates.isEmpty else { return false }
        controller(for: id)?.enableProxyAndFindWorking(candidates: candidates, onFound: { [weak self] working, status, _, _ in
            guard let self, let tIdx = self.tabs.firstIndex(where: { $0.id == id }) else { return }
            self.tabs[tIdx].proxyConfig = working
            self.tabs[tIdx].isProxyEnabled = true
            self.markProxyWorking(working, info: status.displayText)
            self.saveNow()
        }, onNoneWorking: { [weak self] failed, directOnline in
            guard let self, let tIdx = self.tabs.firstIndex(where: { $0.id == id }) else { return }
            self.tabs[tIdx].isProxyEnabled = false
            if directOnline { self.markProxiesFailed(failed) }
            self.saveNow()
        })
        return true
    }

    private func orderedProxyCandidates(startingAfter current: TabProxyConfig?, reverse: Bool = false) -> [TabProxyConfig] {
        let nonFailed = savedProxies.filter { $0.health != .failed }
        let pool = nonFailed.isEmpty ? savedProxies : nonFailed
        let orderedPool = reverse ? Array(pool.reversed()) : pool
        var list = orderedPool.map(\.config)
        if let cur = current,
           let curIdx = list.firstIndex(where: { $0.host.caseInsensitiveCompare(cur.host) == .orderedSame && $0.port == cur.port }) {
            let nextIdx = (curIdx + 1) % list.count
            list = Array(list[nextIdx...]) + Array(list[..<nextIdx])
        }
        return list
    }

    private func markProxyWorking(_ config: TabProxyConfig, info: String) {
        if let idx = savedProxies.firstIndex(where: { $0.config.host.caseInsensitiveCompare(config.host) == .orderedSame && $0.config.port == config.port }) {
            savedProxies[idx].config.kind = config.kind
            savedProxies[idx].health = .working
            savedProxies[idx].lastResolvedInfo = info
        }
    }

    private func markProxiesFailed(_ failed: [TabProxyConfig]) {
        for f in failed {
            if let idx = savedProxies.firstIndex(where: { $0.config.host.caseInsensitiveCompare(f.host) == .orderedSame && $0.config.port == f.port }) {
                savedProxies[idx].health = .failed
            }
        }
    }

    @discardableResult
    func importProxyList(from rawText: String) -> Int {
        var added = 0
        for line in rawText.components(separatedBy: .newlines) {
            guard let cfg = Self.parseProxyLine(line) else { continue }
            let exists = savedProxies.contains {
                $0.config.host.caseInsensitiveCompare(cfg.host) == .orderedSame && $0.config.port == cfg.port
            }
            if !exists {
                savedProxies.append(SavedProxy(config: cfg))
                added += 1
            }
        }
        if added > 0 { saveNow() }
        return added
    }

    static func parseProxyLine(_ rawLine: String) -> TabProxyConfig? {
        var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty, !line.hasPrefix("#") else { return nil }
        var kind: TabProxyConfig.ProxyKind = .http
        let lower = line.lowercased()
        if lower.hasPrefix("socks5://") || lower.hasPrefix("socks://") {
            kind = .socks5
            line = String(line.drop(while: { $0 != "/" }).dropFirst(2))
        } else if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            kind = .http
            line = String(line.drop(while: { $0 != "/" }).dropFirst(2))
        }
        if let slash = line.firstIndex(of: "/") { line = String(line[..<slash]) }
        if line.contains("@") {
            let parts = line.split(separator: "@", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { return nil }
            let auth = parts[0].split(separator: ":", maxSplits: 1).map(String.init)
            let hp = parts[1].split(separator: ":", maxSplits: 1).map(String.init)
            guard hp.count == 2, let port = UInt16(hp[1]) else { return nil }
            return TabProxyConfig(kind: kind, host: hp[0], port: port, username: auth.first, password: auth.count > 1 ? auth[1] : nil)
        }
        let cols = line.split(separator: ":").map(String.init)
        guard cols.count >= 2, let port = UInt16(cols[1]) else { return nil }
        return TabProxyConfig(kind: kind, host: cols[0], port: port, username: cols.count >= 3 ? cols[2] : nil, password: cols.count >= 4 ? cols[3] : nil)
    }

    func clearSavedProxies() {
        savedProxies.removeAll()
        saveNow()
    }

    // MARK: - Prompt Snippets

    func addPromptSnippet(title: String, content: String) {
        let cleanContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanContent.isEmpty else { return }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        promptSnippets.insert(PromptSnippet(title: cleanTitle.isEmpty ? "Untitled Prompt" : cleanTitle, content: cleanContent), at: 0)
        saveNow()
    }

    func removePromptSnippet(id: UUID) {
        promptSnippets.removeAll { $0.id == id }
        saveNow()
    }

    // MARK: - Backup Support

    func teardownAllControllers() {
        for (_, c) in controllers { c.teardown() }
        controllers.removeAll()
    }

    func reloadFromDisk() {
        load()
    }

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
        if changed { scheduleSave() }
    }

    private func load() {
        if let data = try? Data(contentsOf: storageURL),
           let state = try? JSONDecoder().decode(PersistedState.self, from: data) {
            self.tabs = state.tabs
            self.categories = state.categories
            self.savedProxies = state.savedProxies
            self.sshTunnels = state.sshTunnels
            self.promptSnippets = state.promptSnippets
            self.nextAccountNumber = max(state.nextAccountNumber, state.tabs.count + 1)
            self.selectedTabID = state.selectedTabID.flatMap { id in state.tabs.contains(where: { $0.id == id }) ? id : nil } ?? state.tabs.first?.id
            if let sel = self.selectedTabID { _ = controller(for: sel) }
            for tab in self.tabs where isGmailTab(id: tab.id) { _ = controller(for: tab.id) }
            return
        }
        createTab()
    }

    private func scheduleSave() {
        saveWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.saveNow() }
        saveWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: item)
    }

    func saveNow() {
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
        if let data = try? JSONEncoder().encode(state) {
            try? data.write(to: storageURL, options: .atomic)
        }
    }
}
