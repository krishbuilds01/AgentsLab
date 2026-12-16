import AppKit
import Combine
import Foundation
import Network
import WebKit

struct TabIPStatus: Equatable {
    let ip: String
    let location: String
    let isProxied: Bool
    let isError: Bool

    var displayText: String {
        if isError {
            return ip
        }
        return location.isEmpty ? ip : "\(ip) · \(location)"
    }
}

@MainActor
final class WebTabController: NSObject, ObservableObject {
    let tabID: UUID
    let webView: WKWebView

    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false
    @Published var isLoading: Bool = false
    @Published var estimatedProgress: Double = 0.0
    @Published var currentURL: URL?
    @Published var pageTitle: String = "Muse AI"
    @Published var ipStatus: TabIPStatus?
    @Published var isCheckingIP: Bool = false
    @Published var proxyScanMessage: String?
    @Published var zoomScale: CGFloat = 1.0
    var zoomCenterNormalized = CGPoint(x: 0.5, y: 0.5)

    var onMetadataChange: ((String?, String?) -> Void)?
    var onMetaOTPDetected: ((String) -> Void)?
    var onEmailContinued: (() -> Void)?

    private var observations: [NSKeyValueObservation] = []
    private var popupWindows: [ObjectIdentifier: NSWindow] = [:]
    private var activeDownloads: [ObjectIdentifier: UUID] = [:]
    private var downloadProgressObservations: [ObjectIdentifier: NSKeyValueObservation] = [:]
    private var proxyScanTask: Task<Void, Never>?
    private var gmailPollTimer: Timer?
    private var hasLoadedInitialURL = false
    private var networkRetryCount = 0
    private var wakeObserver: NSObjectProtocol?
    private let initialURLString: String
    private let homeURLString: String
    private var hoverLabel: String?
    private var locationPreset: LocationPreset
    private var proxyConfig: TabProxyConfig?
    private var isProxyEnabled: Bool
    private let fingerprintSeed: UInt32
    private var isFingerprintShieldEnabled: Bool
    private let otpHandlerName = "agentsLabOTPDetected"
    private let actionHandlerName = "agentsLabAction"
    private let userContentController = WKUserContentController()
    private let websiteDataStore: WKWebsiteDataStore
    private static var cachedTrackerRuleList: WKContentRuleList?
    private static var isCompilingTrackerRules = false

    init(
        tabID: UUID,
        initialURLString: String,
        homeURLString: String? = nil,
        hoverLabel: String? = nil,
        locationPreset: LocationPreset = .newYork,
        proxyConfig: TabProxyConfig? = nil,
        isProxyEnabled: Bool = false,
        fingerprintSeed: UInt32 = 0x9E3779B9,
        isFingerprintShieldEnabled: Bool = true
    ) {
        self.tabID = tabID
        self.initialURLString = initialURLString
        self.homeURLString = homeURLString ?? initialURLString
        self.hoverLabel = hoverLabel
        self.locationPreset = locationPreset
        self.proxyConfig = proxyConfig
        self.isProxyEnabled = isProxyEnabled
        self.fingerprintSeed = fingerprintSeed
        self.isFingerprintShieldEnabled = isFingerprintShieldEnabled

        let dataStore = WKWebsiteDataStore(forIdentifier: tabID)
        Self.applyProxy(isProxyEnabled ? proxyConfig : nil, to: dataStore)
        self.websiteDataStore = dataStore

        let config = WKWebViewConfiguration()
        // Dedicated persistent data store per tab UUID:
        // completely isolates cookies, localStorage, IndexedDB, sessionStorage, and cache.
        config.websiteDataStore = dataStore
        config.applicationNameForUserAgent = "Version/18.0 Safari/605.1.15"
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        config.userContentController = userContentController

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsMagnification = true
        self.webView = webView

        super.init()

        installUserScripts()
        attachTrackerContentBlocker()
        let weakHandler = WeakOTPMessageHandler(delegate: self)
        userContentController.add(weakHandler, name: otpHandlerName)
        userContentController.add(weakHandler, name: actionHandlerName)

        webView.navigationDelegate = self
        webView.uiDelegate = self
        setupObservers()
    }

    func updateHoverLabel(_ label: String?) {
        self.hoverLabel = label
        installUserScripts()
        let encoded: String
        if let label, !label.isEmpty,
           let data = try? JSONEncoder().encode(label),
           let str = String(data: data, encoding: .utf8) {
            encoded = str
        } else {
            encoded = "null"
        }
        webView.evaluateJavaScript("window.__agentsLabLabel = \(encoded); window.__agentsLabPrefillLabel && window.__agentsLabPrefillLabel();", completionHandler: nil)
    }

    func startContinuousGmailWatcher() {
        gmailPollTimer?.invalidate()
        gmailPollTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let res = try? await self.webView.evaluateJavaScript("window.__agentsLabScanNewOTPOnly && window.__agentsLabScanNewOTPOnly();")
                if let info = res as? String, !info.isEmpty {
                    Self.appendOTPLog("poll: \(info)")
                }
            }
        }
    }

    func refreshGmailAndResetOTPWatcher() {
        Self.appendOTPLog("refreshGmailAndResetOTPWatcher called")
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = try? await self.webView.evaluateJavaScript("window.__agentsLabRefreshAndScanOTP && window.__agentsLabRefreshAndScanOTP();")
        }
    }

    static func appendOTPLog(_ line: String) {
        let path = "/tmp/agentslab_otp.log"
        let ts = ISO8601DateFormatter().string(from: Date())
        let entry = "[\(ts)] \(line)\n"
        if let data = entry.data(using: .utf8) {
            if FileManager.default.fileExists(atPath: path),
               let fh = FileHandle(forWritingAtPath: path) {
                fh.seekToEndOfFile()
                fh.write(data)
                fh.closeFile()
            } else {
                try? data.write(to: URL(fileURLWithPath: path))
            }
        }
    }

    func stopGmailOTPPolling() {
        gmailPollTimer?.invalidate()
        gmailPollTimer = nil
    }

    func autofillOTP(_ otp: String) {
        guard let data = try? JSONEncoder().encode(otp),
              let encoded = String(data: data, encoding: .utf8) else { return }
        webView.evaluateJavaScript("window.__agentsLabFillOTP && window.__agentsLabFillOTP(\(encoded));", completionHandler: nil)
    }

    func updateLocationAndProxy(preset: LocationPreset, proxy: TabProxyConfig?, isProxyEnabled: Bool? = nil) {
        self.locationPreset = preset
        self.proxyConfig = proxy
        if let isProxyEnabled {
            self.isProxyEnabled = isProxyEnabled
        } else {
            self.isProxyEnabled = (proxy?.isValid == true)
        }
        Self.applyProxy(self.isProxyEnabled ? proxy : nil, to: websiteDataStore)
        installUserScripts()
        webView.reloadFromOrigin()
        refreshIPStatus()
    }

    func updateFingerprintShield(_ enabled: Bool) {
        self.isFingerprintShieldEnabled = enabled
        installUserScripts()
        webView.reloadFromOrigin()
    }

    func insertPromptText(_ text: String) {
        guard let data = try? JSONEncoder().encode(text),
              let encoded = String(data: data, encoding: .utf8) else { return }
        let js = """
        (function(txt) {
            const isEditable = (el) => {
                if (!el) return false;
                if (el.tagName === 'TEXTAREA') return !el.disabled && !el.readOnly;
                if (el.tagName === 'INPUT') {
                    const t = (el.type || 'text').toLowerCase();
                    return ['text', 'search', 'email', 'url', ''].includes(t) && !el.disabled && !el.readOnly;
                }
                return el.isContentEditable;
            };
            let target = isEditable(document.activeElement) ? document.activeElement : null;
            if (!target) {
                const candidates = document.querySelectorAll('textarea, [contenteditable="true"], input[type="text"], input:not([type])');
                for (const c of candidates) {
                    const rect = c.getBoundingClientRect();
                    if (rect.width > 40 && rect.height > 16 && isEditable(c)) {
                        target = c;
                        break;
                    }
                }
            }
            if (!target) return false;
            target.focus();
            if (target.isContentEditable) {
                document.execCommand('insertText', false, txt);
            } else {
                const proto = target.tagName === 'TEXTAREA' ? window.HTMLTextAreaElement.prototype : window.HTMLInputElement.prototype;
                const setter = Object.getOwnPropertyDescriptor(proto, 'value')?.set;
                const start = target.selectionStart ?? target.value.length;
                const end = target.selectionEnd ?? target.value.length;
                const next = target.value.slice(0, start) + txt + target.value.slice(end);
                if (setter) {
                    setter.call(target, next);
                } else {
                    target.value = next;
                }
                const caret = start + txt.length;
                try { target.setSelectionRange(caret, caret); } catch (_) {}
                target.dispatchEvent(new Event('input', { bubbles: true }));
                target.dispatchEvent(new Event('change', { bubbles: true }));
            }
            return true;
        })(\(encoded));
        """
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    func enableProxyAndFindWorking(
        candidates: [TabProxyConfig],
        onFound: @escaping @MainActor (TabProxyConfig, TabIPStatus, [TabProxyConfig], Bool) -> Void,
        onNoneWorking: @escaping @MainActor ([TabProxyConfig], Bool) -> Void
    ) {
        proxyScanTask?.cancel()
        guard !candidates.isEmpty else {
            onNoneWorking([], false)
            return
        }

        isCheckingIP = true
        proxyScanMessage = "Checking network…"

        proxyScanTask = Task { [weak self] in
            let directOnline = await Self.isDirectInternetOnline()
            if Task.isCancelled { return }

            if !directOnline {
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.isProxyEnabled = false
                    Self.applyProxy(nil, to: self.websiteDataStore)
                    self.isCheckingIP = false
                    self.proxyScanMessage = nil
                    self.ipStatus = TabIPStatus(ip: "No internet (kept proxies)", location: "", isProxied: false, isError: true)
                    onNoneWorking([], false)
                }
                return
            }

            var failedCandidates: [TabProxyConfig] = []

            for candidate in candidates {
                if Task.isCancelled { return }
                await MainActor.run { [weak self] in
                    self?.proxyScanMessage = "Trying \(candidate.host)…"
                }

                let status = await Self.fetchIPStatus(proxyConfig: candidate, isProxied: true, timeout: 2.2)
                if Task.isCancelled { return }

                if !status.isError {
                    await MainActor.run { [weak self] in
                        guard let self else { return }
                        self.proxyConfig = candidate
                        self.isProxyEnabled = true
                        Self.applyProxy(candidate, to: self.websiteDataStore)
                        self.ipStatus = status
                        self.isCheckingIP = false
                        self.proxyScanMessage = nil
                        self.webView.reloadFromOrigin()
                        onFound(candidate, status, failedCandidates, directOnline)
                    }
                    return
                } else {
                    failedCandidates.append(candidate)
                }
            }

            if Task.isCancelled { return }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isProxyEnabled = false
                Self.applyProxy(nil, to: self.websiteDataStore)
                self.isCheckingIP = false
                self.proxyScanMessage = nil
                self.ipStatus = TabIPStatus(ip: "No working proxy", location: "", isProxied: false, isError: true)
                onNoneWorking(failedCandidates, directOnline)
            }
        }
    }

    func disableProxy() {
        proxyScanTask?.cancel()
        proxyScanTask = nil
        proxyScanMessage = nil
        isProxyEnabled = false
        Self.applyProxy(nil, to: websiteDataStore)
        webView.reloadFromOrigin()
        refreshIPStatus()
    }

    static func isDirectInternetOnline() async -> Bool {
        let status = await fetchIPStatus(proxyConfig: nil, isProxied: false, timeout: 3.0)
        return !status.isError
    }

    static func testProxy(_ config: TabProxyConfig) async -> TabIPStatus {
        await fetchIPStatus(proxyConfig: config, isProxied: true, timeout: 2.5)
    }

    func refreshIPStatus() {
        isCheckingIP = true
        let activeProxy = self.isProxyEnabled ? self.proxyConfig : nil
        let isProxied = (activeProxy?.isValid == true)

        Task.detached(priority: .utility) {
            let status = await Self.fetchIPStatus(proxyConfig: activeProxy, isProxied: isProxied, timeout: 6.0)
            await MainActor.run { [weak self] in
                self?.ipStatus = status
                self?.isCheckingIP = false
            }
        }
    }

    private nonisolated static func fetchIPStatus(proxyConfig: TabProxyConfig?, isProxied: Bool, timeout: TimeInterval = 6.0) async -> TabIPStatus {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout + 1.0

        var authDelegate: ProxyAuthDelegate?
        if let cfg = proxyConfig, cfg.isValid {
            let host = cfg.host.trimmingCharacters(in: .whitespacesAndNewlines)
            let port = Int(cfg.port)
            switch cfg.kind {
            case .http:
                config.connectionProxyDictionary = [
                    "HTTPEnable": 1,
                    "HTTPProxy": host,
                    "HTTPPort": port,
                    "HTTPSEnable": 1,
                    "HTTPSProxy": host,
                    "HTTPSPort": port
                ]
            case .socks5:
                config.connectionProxyDictionary = [
                    "SOCKSEnable": 1,
                    "SOCKSProxy": host,
                    "SOCKSPort": port
                ]
            }
            if let user = cfg.username?.trimmingCharacters(in: .whitespacesAndNewlines), !user.isEmpty,
               let pass = cfg.password {
                authDelegate = ProxyAuthDelegate(username: user, password: pass)
            }
        }

        let session = URLSession(configuration: config, delegate: authDelegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        guard let url = URL(string: "https://ipwho.is/") else {
            return TabIPStatus(ip: "Unavailable", location: "", isProxied: isProxied, isError: true)
        }

        do {
            let (data, _) = try await session.data(from: url)
            if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
               let ip = json["ip"] as? String, !ip.isEmpty {
                let region = (json["region_code"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let country = (json["country_code"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let loc: String
                if !region.isEmpty && !country.isEmpty {
                    loc = "\(region), \(country)"
                } else if !country.isEmpty {
                    loc = country
                } else {
                    loc = ""
                }
                return TabIPStatus(ip: ip, location: loc, isProxied: isProxied, isError: false)
            }
        } catch {}

        // Fallback to ipify.org if ipwho.is rate-limits or times out
        if let fallbackURL = URL(string: "https://api.ipify.org?format=json") {
            do {
                let (data, _) = try await session.data(from: fallbackURL)
                if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let ip = json["ip"] as? String, !ip.isEmpty {
                    return TabIPStatus(ip: ip, location: "", isProxied: isProxied, isError: false)
                }
            } catch {}
        }

        return TabIPStatus(ip: isProxied ? "Proxy unreachable" : "Offline", location: "", isProxied: isProxied, isError: true)
    }

    private static func applyProxy(_ proxyConfig: TabProxyConfig?, to dataStore: WKWebsiteDataStore) {
        guard let cfg = proxyConfig, cfg.isValid,
              let port = NWEndpoint.Port(rawValue: cfg.port) else {
            dataStore.proxyConfigurations = []
            return
        }
        let endpoint = NWEndpoint.hostPort(
            host: NWEndpoint.Host(cfg.host.trimmingCharacters(in: .whitespacesAndNewlines)),
            port: port
        )
        var proxy: ProxyConfiguration
        switch cfg.kind {
        case .http:
            proxy = ProxyConfiguration(httpCONNECTProxy: endpoint, tlsOptions: nil)
        case .socks5:
            proxy = ProxyConfiguration(socksv5Proxy: endpoint)
        }
        if let user = cfg.username?.trimmingCharacters(in: .whitespacesAndNewlines), !user.isEmpty,
           let pass = cfg.password, !pass.isEmpty {
            proxy.applyCredential(username: user, password: pass)
        }
        dataStore.proxyConfigurations = [proxy]
    }

    private func attachTrackerContentBlocker() {
        if let list = Self.cachedTrackerRuleList {
            userContentController.add(list)
            return
        }
        guard !Self.isCompilingTrackerRules else { return }
        Self.isCompilingTrackerRules = true
        let rulesJSON = """
        [
            {"trigger":{"url-filter":".*\\\\.(doubleclick\\\\.net|googlesyndication\\\\.com|google-analytics\\\\.com|googletagmanager\\\\.com|hotjar\\\\.com|segment\\\\.io|mixpanel\\\\.com|amplitude\\\\.com|clarity\\\\.ms)/.*","load-type":["third-party"]},"action":{"type":"block"}},
            {"trigger":{"url-filter":"^https?://connect\\\\.facebook\\\\.net/.*","load-type":["third-party"]},"action":{"type":"block"}}
        ]
        """
        WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "AgentsLabTrackerBlockerV1",
            encodedContentRuleList: rulesJSON
        ) { [weak self] list, _ in
            Task { @MainActor [weak self] in
                Self.isCompilingTrackerRules = false
                guard let list else { return }
                Self.cachedTrackerRuleList = list
                self?.userContentController.add(list)
            }
        }
    }

    private func installUserScripts() {
        userContentController.removeAllUserScripts()

        let labelJSON: String
        if let label = hoverLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty,
           let data = try? JSONEncoder().encode(label),
           let encoded = String(data: data, encoding: .utf8) {
            labelJSON = encoded
        } else {
            labelJSON = "null"
        }

        let labelConfigScript = WKUserScript(
            source: "window.__agentsLabLabel = \(labelJSON);",
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        )
        userContentController.addUserScript(labelConfigScript)

        if let coords = locationPreset.coordinates, let tz = locationPreset.timeZoneID {
            let locScript = WKUserScript(
                source: Self.locationSpoofScript(latitude: coords.latitude, longitude: coords.longitude, timeZoneID: tz),
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            )
            userContentController.addUserScript(locScript)
        }

        if isFingerprintShieldEnabled {
            let fpScript = WKUserScript(
                source: Self.fingerprintShieldScript(seed: fingerprintSeed),
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            )
            userContentController.addUserScript(fpScript)
        }

        let autofillScript = WKUserScript(
            source: Self.loginAndOTPAutofillScript,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: false
        )
        userContentController.addUserScript(autofillScript)

        let otpScript = WKUserScript(
            source: Self.gmailOTPWatcherScript,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: false
        )
        userContentController.addUserScript(otpScript)
    }

    func loadInitialIfNeeded() {
        guard !hasLoadedInitialURL else { return }
        hasLoadedInitialURL = true
        let target = URL(string: initialURLString) ?? URL(string: TabSession.defaultURLString)!
        webView.load(URLRequest(url: target))
        refreshIPStatus()
    }

    func reloadOrStop() {
        if webView.isLoading {
            webView.stopLoading()
        } else {
            webView.reload()
        }
    }

    func goBack() {
        if webView.canGoBack {
            webView.goBack()
        }
    }

    func goForward() {
        if webView.canGoForward {
            webView.goForward()
        }
    }

    func navigateHome() {
        let lower = homeURLString.lowercased()
        if lower.contains("muse.ai") || lower.contains("auth.meta.com") || lower.contains("accountscenter.meta.com") {
            if let url = URL(string: TabSession.defaultURLString) {
                webView.load(URLRequest(url: url))
            }
            return
        }
        let target = URL(string: homeURLString) ?? URL(string: TabSession.defaultURLString)!
        webView.load(URLRequest(url: target))
    }

    // MARK: - Fixed Zoom & Shiftable Viewport

    func zoomIn() {
        let next = min(4.0, (zoomScale < 1.05 ? 1.5 : zoomScale + 0.35))
        applyZoom(scale: next, normalizedCenter: zoomCenterNormalized)
    }

    func zoomOut() {
        let next = max(1.0, zoomScale - 0.35)
        if next <= 1.04 {
            resetZoom()
        } else {
            applyZoom(scale: next, normalizedCenter: zoomCenterNormalized)
        }
    }

    func resetZoom() {
        zoomCenterNormalized = CGPoint(x: 0.5, y: 0.5)
        zoomScale = 1.0
        webView.setMagnification(1.0, centeredAt: CGPoint(x: webView.bounds.midX, y: webView.bounds.midY))
    }

    func shiftZoom(dx: CGFloat, dy: CGFloat) {
        guard zoomScale > 1.02 else { return }
        let nextX = min(max(0.0, zoomCenterNormalized.x + dx), 1.0)
        let nextY = min(max(0.0, zoomCenterNormalized.y + dy), 1.0)
        applyZoom(scale: zoomScale, normalizedCenter: CGPoint(x: nextX, y: nextY))
    }

    func applyZoom(scale: CGFloat, normalizedCenter: CGPoint) {
        let clampedScale = min(max(1.0, scale), 4.0)
        zoomScale = clampedScale
        zoomCenterNormalized = CGPoint(
            x: min(max(0.0, normalizedCenter.x), 1.0),
            y: min(max(0.0, normalizedCenter.y), 1.0)
        )
        let b = webView.bounds
        guard b.width > 0, b.height > 0 else { return }
        let pt = CGPoint(
            x: b.width * zoomCenterNormalized.x,
            y: b.height * zoomCenterNormalized.y
        )
        webView.setMagnification(clampedScale, centeredAt: pt)
    }

    func teardown() {
        proxyScanTask?.cancel()
        proxyScanTask = nil
        gmailPollTimer?.invalidate()
        gmailPollTimer = nil
        userContentController.removeScriptMessageHandler(forName: otpHandlerName)
        userContentController.removeScriptMessageHandler(forName: actionHandlerName)
        downloadProgressObservations.values.forEach { $0.invalidate() }
        downloadProgressObservations.removeAll()
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
        observations.forEach { $0.invalidate() }
        observations.removeAll()
        for (_, window) in popupWindows {
            window.close()
        }
        popupWindows.removeAll()
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
    }

    private func setupObservers() {
        observations = [
            webView.observe(\.canGoBack, options: [.initial, .new]) { [weak self] wv, _ in
                Task { @MainActor [weak self] in
                    self?.canGoBack = wv.canGoBack
                }
            },
            webView.observe(\.canGoForward, options: [.initial, .new]) { [weak self] wv, _ in
                Task { @MainActor [weak self] in
                    self?.canGoForward = wv.canGoForward
                }
            },
            webView.observe(\.isLoading, options: [.initial, .new]) { [weak self] wv, _ in
                Task { @MainActor [weak self] in
                    self?.isLoading = wv.isLoading
                }
            },
            webView.observe(\.estimatedProgress, options: [.initial, .new]) { [weak self] wv, _ in
                Task { @MainActor [weak self] in
                    self?.estimatedProgress = wv.estimatedProgress
                }
            },
            webView.observe(\.magnification, options: [.new]) { [weak self] wv, _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if abs(self.zoomScale - wv.magnification) > 0.02 {
                        self.zoomScale = wv.magnification
                    }
                }
            },
            webView.observe(\.url, options: [.initial, .new]) { [weak self] wv, _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.currentURL = wv.url
                    self.onMetadataChange?(wv.title, wv.url?.absoluteString)
                }
            },
            webView.observe(\.title, options: [.initial, .new]) { [weak self] wv, _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if let title = wv.title, !title.isEmpty {
                        self.pageTitle = title
                    }
                    self.onMetadataChange?(wv.title, wv.url?.absoluteString)
                }
            }
        ]

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.networkRetryCount = 0
                self.refreshIPStatus()
            }
        }
    }
}

extension WebTabController: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        networkRetryCount = 0
        onMetadataChange?(webView.title, webView.url?.absoluteString)
        if zoomScale > 1.02 {
            applyZoom(scale: zoomScale, normalizedCenter: zoomCenterNormalized)
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        webView.reload()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        retryTransientNetworkErrorIfNeeded(error, webView: webView)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        retryTransientNetworkErrorIfNeeded(error, webView: webView)
    }

    private func retryTransientNetworkErrorIfNeeded(_ error: Error, webView: WKWebView) {
        let nsErr = error as NSError
        guard nsErr.domain == NSURLErrorDomain, nsErr.code != NSURLErrorCancelled else { return }
        let transientCodes: Set<Int> = [
            NSURLErrorTimedOut,
            NSURLErrorCannotConnectToHost,
            NSURLErrorNetworkConnectionLost,
            NSURLErrorNotConnectedToInternet,
            NSURLErrorDNSLookupFailed
        ]
        guard !isProxyEnabled, transientCodes.contains(nsErr.code), networkRetryCount < 2 else { return }
        networkRetryCount += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak webView] in
            guard let webView else { return }
            if webView.url != nil {
                webView.reload()
            } else {
                let target = URL(string: self.initialURLString) ?? URL(string: TabSession.defaultURLString)!
                webView.load(URLRequest(url: target))
            }
        }
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        if navigationAction.shouldPerformDownload {
            decisionHandler(.download)
            return
        }
        decisionHandler(.allow)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
    ) {
        if !navigationResponse.canShowMIMEType {
            decisionHandler(.download)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }
}

extension WebTabController: WKDownloadDelegate {
    func download(
        _ download: WKDownload,
        decideDestinationUsing response: URLResponse,
        suggestedFilename: String,
        completionHandler: @escaping (URL?) -> Void
    ) {
        let registerAndStart: (URL) -> Void = { [weak self] destURL in
            guard let self else {
                completionHandler(nil)
                return
            }
            let recordID = DownloadManager.shared.registerDownload(filename: suggestedFilename, destinationURL: destURL)
            let key = ObjectIdentifier(download)
            self.activeDownloads[key] = recordID
            self.downloadProgressObservations[key] = download.progress.observe(\.fractionCompleted, options: [.initial, .new]) { progress, _ in
                let frac = progress.fractionCompleted
                let done = progress.completedUnitCount
                let total = progress.totalUnitCount
                Task { @MainActor in
                    DownloadManager.shared.updateProgress(
                        id: recordID,
                        fractionCompleted: frac,
                        completedBytes: done,
                        totalBytes: total
                    )
                }
            }
            completionHandler(destURL)
        }

        if DownloadManager.shared.askWhereToSave {
            let panel = NSSavePanel()
            panel.title = "Save Download"
            panel.nameFieldStringValue = suggestedFilename.isEmpty ? "MuseDownload" : suggestedFilename
            panel.directoryURL = DownloadManager.shared.currentDownloadDirectory
            panel.canCreateDirectories = true
            let handle: (NSApplication.ModalResponse) -> Void = { resp in
                guard resp == .OK, let chosenURL = panel.url else {
                    completionHandler(nil)
                    return
                }
                DownloadManager.shared.setDownloadDirectory(chosenURL.deletingLastPathComponent())
                if FileManager.default.fileExists(atPath: chosenURL.path) {
                    try? FileManager.default.removeItem(at: chosenURL)
                }
                registerAndStart(chosenURL)
            }
            if let win = webView.window {
                panel.beginSheetModal(for: win, completionHandler: handle)
            } else {
                handle(panel.runModal())
            }
            return
        }

        let destURL = DownloadManager.shared.uniqueDestinationURL(for: suggestedFilename)
        registerAndStart(destURL)
    }

    func downloadDidFinish(_ download: WKDownload) {
        let key = ObjectIdentifier(download)
        downloadProgressObservations.removeValue(forKey: key)?.invalidate()
        if let recordID = activeDownloads.removeValue(forKey: key) {
            DownloadManager.shared.markCompleted(id: recordID)
        }
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        let key = ObjectIdentifier(download)
        downloadProgressObservations.removeValue(forKey: key)?.invalidate()
        if let recordID = activeDownloads.removeValue(forKey: key) {
            DownloadManager.shared.markFailed(id: recordID, error: error.localizedDescription)
        }
    }
}

extension WebTabController: WKUIDelegate {
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        // Handle OAuth / SSO popups and target="_blank" links using the passed configuration
        // so they share this tab's isolated WKWebsiteDataStore and window.opener.
        let width = windowFeatures.width?.doubleValue ?? 540
        let height = windowFeatures.height?.doubleValue ?? 700
        let popupWebView = WKWebView(
            frame: NSRect(x: 0, y: 0, width: max(width, 420), height: max(height, 520)),
            configuration: configuration
        )
        popupWebView.uiDelegate = self
        popupWebView.navigationDelegate = self

        let window = NSWindow(
            contentRect: popupWebView.frame,
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Sign In"
        window.isReleasedWhenClosed = false
        window.contentView = popupWebView
        window.center()
        window.makeKeyAndOrderFront(nil)

        let key = ObjectIdentifier(popupWebView)
        popupWindows[key] = window

        NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.popupWindows.removeValue(forKey: key)
            }
        }

        return popupWebView
    }

    func webViewDidClose(_ webView: WKWebView) {
        let key = ObjectIdentifier(webView)
        if let window = popupWindows.removeValue(forKey: key) {
            window.close()
        }
    }

    func webView(
        _ webView: WKWebView,
        runOpenPanelWith parameters: WKOpenPanelParameters,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping ([URL]?) -> Void
    ) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.canChooseFiles = !parameters.allowsDirectories
        panel.begin { response in
            if response == .OK {
                completionHandler(panel.urls)
            } else {
                completionHandler(nil)
            }
        }
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping () -> Void
    ) {
        let alert = NSAlert()
        alert.messageText = frame.request.url?.host ?? "Muse AI"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
        completionHandler()
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (Bool) -> Void
    ) {
        let alert = NSAlert()
        alert.messageText = frame.request.url?.host ?? "Muse AI"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        let response = alert.runModal()
        completionHandler(response == .alertFirstButtonReturn)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (String?) -> Void
    ) {
        let alert = NSAlert()
        alert.messageText = frame.request.url?.host ?? "Muse AI"
        alert.informativeText = prompt
        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        input.stringValue = defaultText ?? ""
        alert.accessoryView = input
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        let response = alert.runModal()
        completionHandler(response == .alertFirstButtonReturn ? input.stringValue : nil)
    }

    private static func locationSpoofScript(latitude: Double, longitude: Double, timeZoneID: String) -> String {
        return """
        (function() {
            const targetLat = \(latitude);
            const targetLng = \(longitude);
            const targetTZ = "\(timeZoneID)";

            // 1. Geolocation override
            try {
                const fakePosition = () => ({
                    coords: {
                        latitude: targetLat,
                        longitude: targetLng,
                        accuracy: 25,
                        altitude: null,
                        altitudeAccuracy: null,
                        heading: null,
                        speed: null
                    },
                    timestamp: Date.now()
                });
                if (navigator.geolocation) {
                    navigator.geolocation.getCurrentPosition = function(success) {
                        if (typeof success === 'function') {
                            setTimeout(() => success(fakePosition()), 10);
                        }
                    };
                    navigator.geolocation.watchPosition = function(success) {
                        if (typeof success === 'function') {
                            setTimeout(() => success(fakePosition()), 10);
                        }
                        return 1;
                    };
                }
            } catch (_) {}

            // 2. Language override (US English)
            try {
                Object.defineProperty(navigator, 'language', { get: () => 'en-US' });
                Object.defineProperty(navigator, 'languages', { get: () => ['en-US', 'en'] });
            } catch (_) {}

            // 3. Timezone & Intl.DateTimeFormat override
            try {
                const OriginalDTF = Intl.DateTimeFormat;
                function PatchedDateTimeFormat(locales, options) {
                    const opts = Object.assign({}, options || {});
                    if (!opts.timeZone) {
                        opts.timeZone = targetTZ;
                    }
                    return new OriginalDTF(locales || 'en-US', opts);
                }
                PatchedDateTimeFormat.prototype = OriginalDTF.prototype;
                PatchedDateTimeFormat.supportedLocalesOf = OriginalDTF.supportedLocalesOf.bind(OriginalDTF);
                Intl.DateTimeFormat = PatchedDateTimeFormat;

                Date.prototype.getTimezoneOffset = function() {
                    try {
                        const parts = new OriginalDTF('en-US', {
                            timeZone: targetTZ,
                            timeZoneName: 'shortOffset'
                        }).formatToParts(this);
                        const tzPart = parts.find(p => p.type === 'timeZoneName')?.value || 'GMT';
                        const m = tzPart.match(/GMT([+-])(\\d{1,2})(?::(\\d{2}))?/);
                        if (!m) return 0;
                        const sign = m[1] === '+' ? -1 : 1;
                        const hrs = parseInt(m[2], 10);
                        const mins = parseInt(m[3] || '0', 10);
                        return sign * (hrs * 60 + mins);
                    } catch (_) {
                        return 300;
                    }
                };

                const origToLocaleString = Date.prototype.toLocaleString;
                const origToLocaleTimeString = Date.prototype.toLocaleTimeString;
                const origToLocaleDateString = Date.prototype.toLocaleDateString;
                const patchOpts = (options) => {
                    const o = Object.assign({}, options || {});
                    if (!o.timeZone) o.timeZone = targetTZ;
                    return o;
                };
                Date.prototype.toLocaleString = function(locales, options) {
                    return origToLocaleString.call(this, locales || 'en-US', patchOpts(options));
                };
                Date.prototype.toLocaleTimeString = function(locales, options) {
                    return origToLocaleTimeString.call(this, locales || 'en-US', patchOpts(options));
                };
                Date.prototype.toLocaleDateString = function(locales, options) {
                    return origToLocaleDateString.call(this, locales || 'en-US', patchOpts(options));
                };
                Date.prototype.toTimeString = function() {
                    try {
                        const t = new OriginalDTF('en-US', {
                            timeZone: targetTZ, hour12: false, hour: '2-digit', minute: '2-digit', second: '2-digit'
                        }).format(this);
                        const tzLong = new OriginalDTF('en-US', {
                            timeZone: targetTZ, timeZoneName: 'long'
                        }).formatToParts(this).find(p => p.type === 'timeZoneName')?.value || targetTZ;
                        const off = -this.getTimezoneOffset();
                        const s = off >= 0 ? '+' : '-';
                        const hh = String(Math.floor(Math.abs(off) / 60)).padStart(2, '0');
                        const mm = String(Math.abs(off) % 60).padStart(2, '0');
                        return `${t} GMT${s}${hh}${mm} (${tzLong})`;
                    } catch (_) { return ''; }
                };
                Date.prototype.toDateString = function() {
                    try {
                        const parts = new OriginalDTF('en-US', {
                            timeZone: targetTZ, weekday: 'short', month: 'short', day: '2-digit', year: 'numeric'
                        }).formatToParts(this);
                        const get = (k) => parts.find(p => p.type === k)?.value || '';
                        return `${get('weekday')} ${get('month')} ${get('day')} ${get('year')}`;
                    } catch (_) { return ''; }
                };
                Date.prototype.toString = function() {
                    return `${this.toDateString()} ${this.toTimeString()}`;
                };
            } catch (_) {}
        })();
        """
    }

    private static func fingerprintShieldScript(seed: UInt32) -> String {
        return """
        (function() {
            let state = \(seed) >>> 0;
            const nextRand = () => {
                state = (state + 0x6D2B79F5) >>> 0;
                let t = Math.imul(state ^ (state >>> 15), 1 | state);
                t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
                return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
            };
            const r1 = nextRand();
            const r2 = nextRand();
            const r3 = nextRand();

            // 1. Block WebRTC STUN / local IP leaks
            try {
                const blockProps = ['RTCPeerConnection', 'webkitRTCPeerConnection', 'mozRTCPeerConnection', 'RTCSessionDescription', 'RTCIceCandidate'];
                for (const prop of blockProps) {
                    if (prop in window) {
                        Object.defineProperty(window, prop, {
                            get: () => undefined,
                            configurable: true
                        });
                    }
                }
            } catch (_) {}

            // 2. Deterministic hardware concurrency & memory per tab
            try {
                const cores = [8, 10, 12][Math.floor(r1 * 3)];
                const mem = [8, 16][Math.floor(r2 * 2)];
                Object.defineProperty(navigator, 'hardwareConcurrency', { get: () => cores, configurable: true });
                Object.defineProperty(navigator, 'deviceMemory', { get: () => mem, configurable: true });
            } catch (_) {}

            // 3. Deterministic WebGL vendor/renderer per tab
            try {
                const gpus = [
                    ['Apple Inc.', 'Apple M1'],
                    ['Apple Inc.', 'Apple M2'],
                    ['Apple Inc.', 'Apple M3'],
                    ['Apple Inc.', 'Apple M1 Pro'],
                    ['Apple Inc.', 'Apple M2 Pro'],
                    ['Apple Inc.', 'Apple M3 Pro']
                ];
                const chosenGPU = gpus[Math.floor(r3 * gpus.length)];
                const patchWebGL = (proto) => {
                    if (!proto || !proto.getParameter) return;
                    const orig = proto.getParameter;
                    proto.getParameter = function(param) {
                        if (param === 0x9245) return chosenGPU[0];
                        if (param === 0x9246) return chosenGPU[1];
                        return orig.apply(this, arguments);
                    };
                };
                if (window.WebGLRenderingContext) patchWebGL(WebGLRenderingContext.prototype);
                if (window.WebGL2RenderingContext) patchWebGL(WebGL2RenderingContext.prototype);
            } catch (_) {}

            // 4. Deterministic subtle Canvas noise per tab
            try {
                const noiseR = Math.floor(r1 * 3) - 1;
                const noiseG = Math.floor(r2 * 3) - 1;
                const noiseB = Math.floor(r3 * 3) - 1;
                const origGetImageData = CanvasRenderingContext2D.prototype.getImageData;
                CanvasRenderingContext2D.prototype.getImageData = function(sx, sy, sw, sh) {
                    const img = origGetImageData.apply(this, arguments);
                    const d = img.data;
                    const step = Math.max(4, Math.floor(d.length / 64));
                    for (let i = 0; i < d.length; i += step) {
                        if (i + 2 < d.length) {
                            d[i] = Math.min(255, Math.max(0, d[i] + noiseR));
                            d[i + 1] = Math.min(255, Math.max(0, d[i + 1] + noiseG));
                            d[i + 2] = Math.min(255, Math.max(0, d[i + 2] + noiseB));
                        }
                    }
                    return img;
                };
                const origToDataURL = HTMLCanvasElement.prototype.toDataURL;
                HTMLCanvasElement.prototype.toDataURL = function() {
                    try {
                        const ctx = this.getContext && this.getContext('2d');
                        if (ctx && this.width > 0 && this.height > 0 && this.width <= 512 && this.height <= 512) {
                            const px = origGetImageData.call(ctx, 0, 0, 1, 1);
                            px.data[0] = Math.min(255, Math.max(0, px.data[0] + noiseR));
                            ctx.putImageData(px, 0, 0);
                        }
                    } catch (_) {}
                    return origToDataURL.apply(this, arguments);
                };
            } catch (_) {}

            // 5. Deterministic subtle AudioContext noise per tab
            try {
                if (window.AudioBuffer && AudioBuffer.prototype.getChannelData) {
                    const origGetChannelData = AudioBuffer.prototype.getChannelData;
                    const audioDelta = (r1 - 0.5) * 1e-7;
                    AudioBuffer.prototype.getChannelData = function(channel) {
                        const data = origGetChannelData.apply(this, arguments);
                        if (data && data.length > 0) {
                            data[0] = data[0] + audioDelta;
                        }
                        return data;
                    };
                }
            } catch (_) {}
        })();
        """
    }
}

extension WebTabController: WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.name == otpHandlerName,
           let otp = message.body as? String,
           otp.count == 6 {
            Self.appendOTPLog("OTP detected & posted to UI: \(otp)")
            onMetaOTPDetected?(otp)
            return
        }
        if message.name == actionHandlerName,
           let action = message.body as? String,
           (action == "emailContinued" || action == "otpScreenVisible") {
            Self.appendOTPLog("Action from tab \(tabID.uuidString.prefix(6)): \(action)")
            onEmailContinued?()
        }
    }

    private static let gmailOTPWatcherScript: String = """
    (function() {
        if (!location.hostname.includes('mail.google.com')) return;
        if (window.__agentsLabOTPInstalled) return;
        window.__agentsLabOTPInstalled = true;

        const seenRowKeys = new Set();
        const seenBodyKeys = new Set();
        let lastPostedSignature = null;
        let pendingThreadOpen = false;
        let pendingThreadTimer = null;
        let scanDebounce = null;

        const metaKeywords = ['meta', 'facebook', 'instagram', 'muse', 'verification', 'confirmation', 'security code', 'login code', 'one-time', 'otp', 'code'];

        function looksLikeMetaMessage(text) {
            const lower = (text || '').toLowerCase();
            return metaKeywords.some(k => lower.includes(k));
        }

        function extract6DigitOTP(text) {
            if (!text) return null;
            const clean = text.replace(/\\u00A0/g, ' ');
            const contextual = clean.match(/(?:code\\s*(?:is|:)?|enter\\s*(?:the)?\\s*code|verification\\s*code|security\\s*code|login\\s*code)\\D{0,24}(\\d{6}|\\d{3}[\\s-]\\d{3})(?!\\d)/i);
            if (contextual && contextual[1]) {
                return contextual[1].replace(/[\\s-]/g, '');
            }
            const direct = clean.match(/(?:^|\\D)(\\d{6})(?!\\d)/);
            if (direct && direct[1]) return direct[1];
            const split = clean.match(/(?:^|\\D)(\\d{3})[\\s-](\\d{3})(?!\\d)/);
            if (split && split[1] && split[2]) return split[1] + split[2];
            return null;
        }

        function rowTextOf(row) {
            return (row.textContent || '').replace(/\\s+/g, ' ').trim();
        }

        function rowKeyOf(row) {
            const threadEl = row.querySelector('[data-legacy-thread-id], [data-thread-id]');
            const threadId = threadEl ? (threadEl.getAttribute('data-legacy-thread-id') || threadEl.getAttribute('data-thread-id') || '') : '';
            const timeEl = row.querySelector('td.xW span[title]');
            const exactTitle = timeEl ? (timeEl.getAttribute('title') || '') : '';
            const text = rowTextOf(row);
            const code = extract6DigitOTP(text) || '';
            if (threadId) {
                return threadId + '::' + (code || exactTitle || text.slice(0, 100));
            }
            return text.slice(0, 120) + '||' + exactTitle;
        }

        function bodyKeyOf(el) {
            return (el.textContent || '').replace(/\\s+/g, ' ').trim().slice(0, 240);
        }

        function postOTP(code, signature) {
            if (!code) return;
            const sig = signature || code;
            if (sig === lastPostedSignature) return;
            lastPostedSignature = sig;
            try {
                window.webkit.messageHandlers.agentsLabOTPDetected.postMessage(code);
            } catch (_) {}
        }

        function clickGmailControl(el) {
            if (!el) return false;
            try {
                const rect = el.getBoundingClientRect();
                const cx = rect.left + rect.width / 2;
                const cy = rect.top + rect.height / 2;
                const opts = { view: window, bubbles: true, cancelable: true, clientX: cx, clientY: cy };
                el.dispatchEvent(new MouseEvent('mousedown', opts));
                el.dispatchEvent(new MouseEvent('mouseup', opts));
                el.dispatchEvent(new MouseEvent('click', opts));
                if (typeof el.click === 'function') el.click();
                return true;
            } catch (_) {
                try { el.click(); return true; } catch (_) { return false; }
            }
        }

        function goBackToInbox() {
            const backBtn = document.querySelector('[aria-label*="Back to" i], [data-tooltip*="Back to" i]');
            return clickGmailControl(backBtn);
        }

        function openRow(row) {
            const target = row.querySelector('.bog, .y6, span[id]') || row;
            if (!clickGmailControl(target)) {
                clickGmailControl(row);
            }
        }

        function establishBaselineIfNeeded() {
            if (window.__agentsLabBaselineReady) return true;
            const rows = Array.from(document.querySelectorAll('tr.zA'));
            const msgBodies = Array.from(document.querySelectorAll('div[role="main"] .a3s'));
            if (rows.length === 0 && msgBodies.length === 0) return false;

            for (const row of rows.slice(0, 30)) {
                const k = rowKeyOf(row);
                if (k) seenRowKeys.add(k);
            }
            for (const body of msgBodies) {
                const bk = bodyKeyOf(body);
                if (bk) seenBodyKeys.add(bk);
            }
            window.__agentsLabBaselineReady = true;
            return true;
        }

        function scanNewOTPOnly() {
            if (!establishBaselineIfNeeded()) return 'waiting_baseline';

            // 1. Check any newly rendered message body in div[role="main"]
            const msgBodies = Array.from(document.querySelectorAll('div[role="main"] .a3s'));
            if (msgBodies.length > 0) {
                const lastBody = msgBodies[msgBodies.length - 1];
                const bKey = bodyKeyOf(lastBody);
                if (bKey && !seenBodyKeys.has(bKey)) {
                    seenBodyKeys.add(bKey);
                    const text = (lastBody.textContent || '').replace(/\\s+/g, ' ').trim();
                    if (looksLikeMetaMessage(text)) {
                        const code = extract6DigitOTP(text);
                        if (code) {
                            const wasAutoOpened = pendingThreadOpen;
                            pendingThreadOpen = false;
                            if (pendingThreadTimer) { clearTimeout(pendingThreadTimer); pendingThreadTimer = null; }
                            postOTP(code, code + '@' + Date.now());
                            if (wasAutoOpened) {
                                setTimeout(goBackToInbox, 250);
                            }
                            return 'posted_body:' + code;
                        }
                    }
                }
                if (pendingThreadOpen) return 'pending_thread_open';
            }

            // 2. Scan top inbox rows for any brand-new row we didn't see at baseline
            const rows = Array.from(document.querySelectorAll('tr.zA')).slice(0, 6);
            for (const row of rows) {
                const key = rowKeyOf(row);
                if (!key || seenRowKeys.has(key)) continue;
                seenRowKeys.add(key);

                const text = rowTextOf(row);
                if (!looksLikeMetaMessage(text)) continue;

                const code = extract6DigitOTP(text);
                if (code) {
                    postOTP(code, code + '@' + key.slice(0, 80));
                    return 'posted_row:' + code;
                }

                // Snippet didn't include the 6-digit code; open the email briefly to read its body
                pendingThreadOpen = true;
                if (pendingThreadTimer) clearTimeout(pendingThreadTimer);
                pendingThreadTimer = setTimeout(() => {
                    pendingThreadOpen = false;
                    pendingThreadTimer = null;
                    goBackToInbox();
                }, 6000);
                openRow(row);
                return 'opened_row';
            }
            return '';
        }

        function scheduleScan() {
            if (scanDebounce) clearTimeout(scanDebounce);
            scanDebounce = setTimeout(scanNewOTPOnly, 120);
        }

        window.__agentsLabScanNewOTPOnly = scanNewOTPOnly;

        window.__agentsLabRefreshAndScanOTP = function() {
            pendingThreadOpen = false;
            if (pendingThreadTimer) { clearTimeout(pendingThreadTimer); pendingThreadTimer = null; }
            const didGoBack = goBackToInbox();
            const triggerRefresh = () => {
                const refreshBtn = document.querySelector('div[gh="mtb"] [role="button"][aria-label*="Refresh" i], div[gh="mtb"] [role="button"][data-tooltip*="Refresh" i], [aria-label="Refresh"], [data-tooltip="Refresh"]');
                clickGmailControl(refreshBtn);
            };
            if (didGoBack) {
                setTimeout(triggerRefresh, 450);
                setTimeout(scanNewOTPOnly, 1100);
                setTimeout(scanNewOTPOnly, 2000);
            } else {
                triggerRefresh();
                setTimeout(scanNewOTPOnly, 600);
                setTimeout(scanNewOTPOnly, 1500);
            }
        };

        if (document.body) {
            const obs = new MutationObserver(scheduleScan);
            obs.observe(document.body, { childList: true, subtree: true, characterData: true });
        }

        setTimeout(establishBaselineIfNeeded, 1500);
    })();
    """

    private static let loginAndOTPAutofillScript: String = """
    (function() {
        if (window.__agentsLabAutofillInstalled) return;
        window.__agentsLabAutofillInstalled = true;

        function setReactValue(input, value) {
            const setter = Object.getOwnPropertyDescriptor(window.HTMLInputElement.prototype, 'value')?.set;
            if (setter) {
                setter.call(input, value);
            } else {
                input.value = value;
            }
            input.dispatchEvent(new Event('input', { bubbles: true }));
            input.dispatchEvent(new Event('change', { bubbles: true }));
        }

        function isVisible(el) {
            if (!el || el.disabled || el.readOnly) return false;
            const r = el.getBoundingClientRect();
            return r.width > 0 && r.height > 0;
        }

        function clickElementRobust(el) {
            try {
                el.focus();
                const rect = el.getBoundingClientRect();
                const cx = rect.left + rect.width / 2;
                const cy = rect.top + rect.height / 2;
                const opts = { view: window, bubbles: true, cancelable: true, clientX: cx, clientY: cy };
                el.dispatchEvent(new PointerEvent('pointerdown', Object.assign({ pointerId: 1, isPrimary: true }, opts)));
                el.dispatchEvent(new MouseEvent('mousedown', opts));
                el.dispatchEvent(new PointerEvent('pointerup', Object.assign({ pointerId: 1, isPrimary: true }, opts)));
                el.dispatchEvent(new MouseEvent('mouseup', opts));
                el.dispatchEvent(new MouseEvent('click', opts));
                if (typeof el.click === 'function') el.click();
            } catch (_) {
                try { el.click(); } catch (_) {}
            }
        }

        function submitActiveInput(input) {
            if (!input) return false;
            try {
                if (input.form && typeof input.form.requestSubmit === 'function') {
                    input.form.requestSubmit();
                    return true;
                }
            } catch (_) {}
            try {
                input.focus();
                const kOpts = { key: 'Enter', code: 'Enter', keyCode: 13, which: 13, bubbles: true, cancelable: true };
                input.dispatchEvent(new KeyboardEvent('keydown', kOpts));
                input.dispatchEvent(new KeyboardEvent('keypress', kOpts));
                input.dispatchEvent(new KeyboardEvent('keyup', kOpts));
            } catch (_) {}
            return false;
        }

        function clickPrimaryButton(keywords) {
            const selectors = 'button, [role="button"], input[type="submit"], div[tabindex], span[tabindex]';
            const candidates = Array.from(document.querySelectorAll(selectors));

            // Prefer exact text match first, then partial match
            for (const exact of [true, false]) {
                for (const btn of candidates) {
                    if (!isVisible(btn)) continue;
                    if (btn.getAttribute('aria-disabled') === 'true') continue;
                    const txt = (btn.innerText || btn.textContent || btn.value || btn.getAttribute('aria-label') || '').trim().toLowerCase();
                    if (!txt || txt.length > 40) continue;
                    const matched = exact
                        ? keywords.some(k => txt === k)
                        : keywords.some(k => txt.includes(k));
                    if (matched) {
                        clickElementRobust(btn);
                        return true;
                    }
                }
            }
            return false;
        }

        function tryAutoContinueEmail(input, attempt) {
            if (window.__agentsLabAutoContinuedEmail) return;
            const clicked = clickPrimaryButton(['continue', 'next', 'log in', 'sign in']);
            submitActiveInput(input);
            if (clicked) {
                window.__agentsLabAutoContinuedEmail = true;
                try {
                    window.webkit.messageHandlers.agentsLabAction.postMessage('emailContinued');
                } catch (_) {}
            } else if (attempt < 5) {
                setTimeout(() => tryAutoContinueEmail(input, attempt + 1), 350);
            }
        }

        function tryAutoConfirmOTP(code, attempt) {
            if (window.__agentsLabAutoConfirmedOTP === code) return;
            const clicked = clickPrimaryButton(['confirm', 'continue', 'verify', 'submit', 'next']);
            const otpInput = document.querySelector('input[autocomplete="one-time-code"], input[inputmode="numeric"], input[maxlength="1"]');
            submitActiveInput(otpInput);
            if (clicked) {
                window.__agentsLabAutoConfirmedOTP = code;
            } else if (attempt < 5) {
                setTimeout(() => tryAutoConfirmOTP(code, attempt + 1), 350);
            }
        }

        window.__agentsLabPrefillLabel = function() {
            const label = window.__agentsLabLabel;
            if (!label || typeof label !== 'string' || !label.trim()) return;
            const selectors = [
                'input[type="email"]',
                'input[name*="email" i]',
                'input[id*="email" i]',
                'input[placeholder*="email" i]',
                'input[aria-label*="email" i]',
                'input[autocomplete="email"]',
                'input[autocomplete="username"]'
            ];
            for (const sel of selectors) {
                const inputs = document.querySelectorAll(sel);
                for (const input of inputs) {
                    if (!isVisible(input)) continue;
                    if (input.dataset.agentsLabUserEdited === '1') continue;
                    if (!input.value || input.value.trim().length === 0) {
                        setReactValue(input, label.trim());
                    }
                    if (!window.__agentsLabAutoContinuedEmail && !window.__agentsLabContinueScheduled && input.value && input.value.trim() === label.trim()) {
                        window.__agentsLabContinueScheduled = true;
                        setTimeout(() => tryAutoContinueEmail(input, 0), 2000);
                    }
                    return;
                }
            }
        };

        window.__agentsLabFillOTP = function(code) {
            if (!code || typeof code !== 'string' || !/^\\d{6}$/.test(code)) return false;
            window.__agentsLabPendingOTP = code;

            let filled = false;

            // 1. Check for 6 separate 1-char OTP boxes
            const singleBoxes = Array.from(document.querySelectorAll('input')).filter(el => {
                if (!isVisible(el)) return false;
                const t = (el.type || '').toLowerCase();
                if (t === 'hidden' || t === 'checkbox' || t === 'radio' || t === 'submit') return false;
                return el.maxLength === 1 || (el.getAttribute('aria-label') || '').toLowerCase().includes('digit');
            });
            if (singleBoxes.length >= 6) {
                for (let i = 0; i < 6; i++) {
                    setReactValue(singleBoxes[i], code[i]);
                }
                filled = true;
            } else {
                // 2. Check for single OTP / verification code input
                const otpSelectors = [
                    'input[autocomplete="one-time-code"]',
                    'input[name*="code" i]',
                    'input[name*="otp" i]',
                    'input[id*="code" i]',
                    'input[id*="otp" i]',
                    'input[placeholder*="code" i]',
                    'input[aria-label*="code" i]',
                    'input[inputmode="numeric"]'
                ];
                for (const sel of otpSelectors) {
                    const inputs = document.querySelectorAll(sel);
                    for (const input of inputs) {
                        if (!isVisible(input)) continue;
                        setReactValue(input, code);
                        filled = true;
                        break;
                    }
                    if (filled) break;
                }
            }

            if (filled && window.__agentsLabAutoConfirmedOTP !== code) {
                window.__agentsLabPendingOTP = null;
                setTimeout(() => tryAutoConfirmOTP(code, 0), 300);
            }
            return filled;
        };

        document.addEventListener('input', function(e) {
            if (e.isTrusted && e.target && e.target.tagName === 'INPUT') {
                e.target.dataset.agentsLabUserEdited = '1';
            }
        }, true);

        function notifyIfOTPScreenVisible() {
            if (window.__agentsLabOTPScreenNotified) return;
            const boxes = Array.from(document.querySelectorAll('input')).filter(el => {
                if (!isVisible(el)) return false;
                const al = (el.getAttribute('aria-label') || '').toLowerCase();
                return el.maxLength === 1 || el.autocomplete === 'one-time-code' || el.inputMode === 'numeric' || al.includes('digit');
            });
            const bodyLower = (document.body?.innerText || document.body?.textContent || '').toLowerCase();
            if (bodyLower.includes('enter your code to log in') && boxes.length >= 1) {
                window.__agentsLabOTPScreenNotified = true;
                try {
                    window.webkit.messageHandlers.agentsLabAction.postMessage('otpScreenVisible');
                } catch (_) {}
            }
        }

        const observer = new MutationObserver(function() {
            window.__agentsLabPrefillLabel();
            if (window.__agentsLabPendingOTP) {
                window.__agentsLabFillOTP(window.__agentsLabPendingOTP);
            }
            notifyIfOTPScreenVisible();
        });
        if (document.documentElement) {
            observer.observe(document.documentElement, { childList: true, subtree: true });
        }

        window.__agentsLabPrefillLabel();
        notifyIfOTPScreenVisible();
        setTimeout(window.__agentsLabPrefillLabel, 500);
        setTimeout(notifyIfOTPScreenVisible, 700);
    })();
    """
}

private final class WeakOTPMessageHandler: NSObject, WKScriptMessageHandler {
    weak var delegate: WKScriptMessageHandler?

    init(delegate: WKScriptMessageHandler) {
        self.delegate = delegate
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        delegate?.userContentController(userContentController, didReceive: message)
    }
}

private final class ProxyAuthDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    let username: String
    let password: String

    init(username: String, password: String) {
        self.username = username
        self.password = password
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        if challenge.protectionSpace.isProxy() {
            let credential = URLCredential(user: username, password: password, persistence: .forSession)
            completionHandler(.useCredential, credential)
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }
}
