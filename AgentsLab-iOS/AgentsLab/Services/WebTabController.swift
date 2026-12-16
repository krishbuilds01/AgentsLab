import Combine
import Foundation
import Network
import UIKit
import WebKit

struct TabIPStatus: Equatable {
    let ip: String
    let location: String
    let isProxied: Bool
    let isError: Bool

    var displayText: String {
        if isError { return ip }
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

    var onMetadataChange: ((String?, String?) -> Void)?
    var onMetaOTPDetected: ((String) -> Void)?
    var onEmailContinued: (() -> Void)?

    private var observations: [NSKeyValueObservation] = []
    private var activeDownloads: [ObjectIdentifier: UUID] = [:]
    private var proxyScanTask: Task<Void, Never>?
    private var gmailPollTimer: Timer?
    private var hasLoadedInitialURL = false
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
        config.websiteDataStore = dataStore
        config.allowsInlineMediaPlayback = true
        config.applicationNameForUserAgent = "Version/18.0 Mobile/15E148 Safari/604.1"
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        config.userContentController = userContentController

        let wv = WKWebView(frame: .zero, configuration: config)
        wv.allowsBackForwardNavigationGestures = true
        self.webView = wv

        super.init()

        installUserScripts()
        let weakHandler = WeakMessageHandler(delegate: self)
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

    func autofillOTP(_ otp: String) {
        guard let data = try? JSONEncoder().encode(otp),
              let encoded = String(data: data, encoding: .utf8) else { return }
        webView.evaluateJavaScript("window.__agentsLabFillOTP && window.__agentsLabFillOTP(\(encoded));", completionHandler: nil)
    }

    func startContinuousGmailWatcher() {
        gmailPollTimer?.invalidate()
        gmailPollTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                _ = try? await self.webView.evaluateJavaScript("window.__agentsLabScanNewOTPOnly && window.__agentsLabScanNewOTPOnly();")
            }
        }
    }

    func refreshGmailAndResetOTPWatcher() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = try? await self.webView.evaluateJavaScript("window.__agentsLabRefreshAndScanOTP && window.__agentsLabRefreshAndScanOTP();")
        }
    }

    func stopGmailOTPPolling() {
        gmailPollTimer?.invalidate()
        gmailPollTimer = nil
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
                if (setter) setter.call(target, next);
                else target.value = next;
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
        proxyScanMessage = "Checking 1/\(candidates.count)…"

        proxyScanTask = Task { [weak self] in
            let directOnline = await Self.isDirectInternetOnline()
            var failedCandidates: [TabProxyConfig] = []

            for (index, candidate) in candidates.enumerated() {
                if Task.isCancelled { return }
                await MainActor.run { [weak self] in
                    self?.proxyScanMessage = "Checking \(index + 1)/\(candidates.count)…"
                }

                let kindsToTry: [TabProxyConfig.ProxyKind] = candidate.kind == .http
                    ? [.http, .socks5]
                    : [.socks5, .http]

                var workingConfig: TabProxyConfig?
                var workingStatus: TabIPStatus?

                for kind in kindsToTry {
                    if Task.isCancelled { return }
                    var attempt = candidate
                    attempt.kind = kind
                    let status = await Self.fetchIPStatus(proxyConfig: attempt, isProxied: true, timeout: 2.5)
                    if !status.isError {
                        workingConfig = attempt
                        workingStatus = status
                        break
                    }
                }

                if let working = workingConfig, let status = workingStatus {
                    await MainActor.run { [weak self] in
                        guard let self else { return }
                        self.proxyConfig = working
                        self.isProxyEnabled = true
                        Self.applyProxy(working, to: self.websiteDataStore)
                        self.ipStatus = status
                        self.isCheckingIP = false
                        self.proxyScanMessage = nil
                        self.webView.reloadFromOrigin()
                        onFound(working, status, failedCandidates, directOnline)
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
        Task { [weak self] in
            let status = await Self.fetchIPStatus(proxyConfig: activeProxy, isProxied: isProxied)
            await MainActor.run {
                guard let self else { return }
                self.ipStatus = status
                self.isCheckingIP = false
            }
        }
    }

    private static func fetchIPStatus(
        proxyConfig: TabProxyConfig?,
        isProxied: Bool,
        timeout: TimeInterval = 4.5
    ) async -> TabIPStatus {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeout
        cfg.timeoutIntervalForResource = timeout
        if let proxy = proxyConfig, proxy.isValid, let port = NWEndpoint.Port(rawValue: proxy.port) {
            let endpoint = NWEndpoint.hostPort(
                host: NWEndpoint.Host(proxy.host.trimmingCharacters(in: .whitespacesAndNewlines)),
                port: port
            )
            var proxyCfg: ProxyConfiguration
            switch proxy.kind {
            case .http:
                proxyCfg = ProxyConfiguration(httpCONNECTProxy: endpoint, tlsOptions: nil)
            case .socks5:
                proxyCfg = ProxyConfiguration(socksv5Proxy: endpoint)
            }
            if let user = proxy.username?.trimmingCharacters(in: .whitespacesAndNewlines), !user.isEmpty,
               let pass = proxy.password, !pass.isEmpty {
                proxyCfg.applyCredential(username: user, password: pass)
            }
            cfg.proxyConfigurations = [proxyCfg]
        }

        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }

        do {
            let url = URL(string: "https://ipinfo.io/json")!
            let (data, _) = try await session.data(from: url)
            if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
               let ip = json["ip"] as? String {
                let region = (json["region"] as? String) ?? ""
                let country = (json["country"] as? String) ?? ""
                let loc = [region, country].filter { !$0.isEmpty }.joined(separator: ", ")
                return TabIPStatus(ip: ip, location: loc, isProxied: isProxied, isError: false)
            }
            return TabIPStatus(ip: isProxied ? "Proxy error" : "IP unavailable", location: "", isProxied: isProxied, isError: true)
        } catch {
            return TabIPStatus(ip: isProxied ? "Proxy unreachable" : "Offline", location: "", isProxied: isProxied, isError: true)
        }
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
        userContentController.addUserScript(WKUserScript(
            source: "window.__agentsLabLabel = \(labelJSON);",
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        ))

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
        if webView.isLoading { webView.stopLoading() }
        else { webView.reload() }
    }

    func goBack() {
        if webView.canGoBack { webView.goBack() }
    }

    func goForward() {
        if webView.canGoForward { webView.goForward() }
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

    func teardown() {
        proxyScanTask?.cancel()
        proxyScanTask = nil
        gmailPollTimer?.invalidate()
        gmailPollTimer = nil
        userContentController.removeScriptMessageHandler(forName: otpHandlerName)
        userContentController.removeScriptMessageHandler(forName: actionHandlerName)
        observations.forEach { $0.invalidate() }
        observations.removeAll()
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
    }

    private func setupObservers() {
        observations = [
            webView.observe(\.canGoBack, options: [.initial, .new]) { [weak self] wv, _ in
                Task { @MainActor [weak self] in self?.canGoBack = wv.canGoBack }
            },
            webView.observe(\.canGoForward, options: [.initial, .new]) { [weak self] wv, _ in
                Task { @MainActor [weak self] in self?.canGoForward = wv.canGoForward }
            },
            webView.observe(\.isLoading, options: [.initial, .new]) { [weak self] wv, _ in
                Task { @MainActor [weak self] in self?.isLoading = wv.isLoading }
            },
            webView.observe(\.estimatedProgress, options: [.initial, .new]) { [weak self] wv, _ in
                Task { @MainActor [weak self] in self?.estimatedProgress = wv.estimatedProgress }
            },
            webView.observe(\.title, options: [.initial, .new]) { [weak self] wv, _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let t = wv.title?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let finalTitle = (t?.isEmpty == false) ? t! : "Muse AI"
                    self.pageTitle = finalTitle
                    self.onMetadataChange?(finalTitle, wv.url?.absoluteString)
                }
            },
            webView.observe(\.url, options: [.initial, .new]) { [weak self] wv, _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.currentURL = wv.url
                    self.onMetadataChange?(nil, wv.url?.absoluteString)
                }
            }
        ]
    }
}

extension WebTabController: WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, preferences: WKWebpagePreferences, decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        if navigationAction.shouldPerformDownload {
            decisionHandler(.download, preferences)
            return
        }
        decisionHandler(.allow, preferences)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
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

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
        let dest = DownloadManager.shared.uniqueDestinationURL(for: suggestedFilename)
        let id = DownloadManager.shared.registerDownload(filename: suggestedFilename, destinationURL: dest)
        activeDownloads[ObjectIdentifier(download)] = id
        completionHandler(dest)
    }

    func downloadDidFinish(_ download: WKDownload) {
        if let id = activeDownloads.removeValue(forKey: ObjectIdentifier(download)) {
            DownloadManager.shared.markCompleted(id: id)
        }
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        if let id = activeDownloads.removeValue(forKey: ObjectIdentifier(download)) {
            DownloadManager.shared.markFailed(id: id, error: error.localizedDescription)
        }
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
            webView.load(URLRequest(url: url))
        }
        return nil
    }
}

extension WebTabController: WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.name == otpHandlerName, let otp = message.body as? String, otp.count == 6 {
            onMetaOTPDetected?(otp)
            return
        }
        if message.name == actionHandlerName, let action = message.body as? String,
           (action == "emailContinued" || action == "otpScreenVisible") {
            onEmailContinued?()
        }
    }

    private static func locationSpoofScript(latitude: Double, longitude: Double, timeZoneID: String) -> String {
        """
        (function() {
            const targetLat = \(latitude);
            const targetLng = \(longitude);
            const targetTZ = "\(timeZoneID)";
            try {
                const fakePosition = () => ({
                    coords: { latitude: targetLat, longitude: targetLng, accuracy: 25, altitude: null, altitudeAccuracy: null, heading: null, speed: null },
                    timestamp: Date.now()
                });
                if (navigator.geolocation) {
                    navigator.geolocation.getCurrentPosition = (s) => { if (typeof s === 'function') setTimeout(() => s(fakePosition()), 10); };
                    navigator.geolocation.watchPosition = (s) => { if (typeof s === 'function') setTimeout(() => s(fakePosition()), 10); return 1; };
                }
            } catch (_) {}
            try {
                Object.defineProperty(navigator, 'language', { get: () => 'en-US' });
                Object.defineProperty(navigator, 'languages', { get: () => ['en-US', 'en'] });
            } catch (_) {}
            try {
                const OriginalDTF = Intl.DateTimeFormat;
                function PatchedDateTimeFormat(locales, options) {
                    const opts = Object.assign({}, options || {});
                    if (!opts.timeZone) opts.timeZone = targetTZ;
                    return new OriginalDTF(locales || 'en-US', opts);
                }
                PatchedDateTimeFormat.prototype = OriginalDTF.prototype;
                PatchedDateTimeFormat.supportedLocalesOf = OriginalDTF.supportedLocalesOf.bind(OriginalDTF);
                Intl.DateTimeFormat = PatchedDateTimeFormat;
                Date.prototype.getTimezoneOffset = function() {
                    try {
                        const parts = new OriginalDTF('en-US', { timeZone: targetTZ, timeZoneName: 'shortOffset' }).formatToParts(this);
                        const tzPart = parts.find(p => p.type === 'timeZoneName')?.value || 'GMT';
                        const m = tzPart.match(/GMT([+-])(\\d{1,2})(?::(\\d{2}))?/);
                        if (!m) return 0;
                        const sign = m[1] === '+' ? -1 : 1;
                        return sign * (parseInt(m[2], 10) * 60 + parseInt(m[3] || '0', 10));
                    } catch (_) { return 300; }
                };
            } catch (_) {}
        })();
        """
    }

    private static func fingerprintShieldScript(seed: UInt32) -> String {
        """
        (function() {
            let state = \(seed) >>> 0;
            const nextRand = () => {
                state = (state + 0x6D2B79F5) >>> 0;
                let t = Math.imul(state ^ (state >>> 15), 1 | state);
                t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
                return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
            };
            const r1 = nextRand(), r2 = nextRand(), r3 = nextRand();
            try {
                for (const prop of ['RTCPeerConnection', 'webkitRTCPeerConnection', 'mozRTCPeerConnection', 'RTCSessionDescription', 'RTCIceCandidate']) {
                    if (prop in window) Object.defineProperty(window, prop, { get: () => undefined, configurable: true });
                }
            } catch (_) {}
            try {
                const origGetImageData = CanvasRenderingContext2D.prototype.getImageData;
                const nr = Math.floor(r1 * 3) - 1, ng = Math.floor(r2 * 3) - 1, nb = Math.floor(r3 * 3) - 1;
                CanvasRenderingContext2D.prototype.getImageData = function() {
                    const img = origGetImageData.apply(this, arguments);
                    const d = img.data, step = Math.max(4, Math.floor(d.length / 64));
                    for (let i = 0; i < d.length; i += step) {
                        if (i + 2 < d.length) {
                            d[i] = Math.min(255, Math.max(0, d[i] + nr));
                            d[i + 1] = Math.min(255, Math.max(0, d[i + 1] + ng));
                            d[i + 2] = Math.min(255, Math.max(0, d[i + 2] + nb));
                        }
                    }
                    return img;
                };
            } catch (_) {}
        })();
        """
    }

    private static let loginAndOTPAutofillScript: String = """
    (function() {
        if (window.__agentsLabAutofillInstalled) return;
        window.__agentsLabAutofillInstalled = true;

        function setReactValue(input, value) {
            const setter = Object.getOwnPropertyDescriptor(window.HTMLInputElement.prototype, 'value')?.set;
            if (setter) setter.call(input, value);
            else input.value = value;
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
                const r = el.getBoundingClientRect();
                const opts = { view: window, bubbles: true, cancelable: true, clientX: r.left + r.width / 2, clientY: r.top + r.height / 2 };
                el.dispatchEvent(new MouseEvent('mousedown', opts));
                el.dispatchEvent(new MouseEvent('mouseup', opts));
                el.dispatchEvent(new MouseEvent('click', opts));
                if (typeof el.click === 'function') el.click();
            } catch (_) { try { el.click(); } catch (_) {} }
        }

        function clickPrimaryButton(keywords) {
            const candidates = Array.from(document.querySelectorAll('button, [role="button"], input[type="submit"], div[tabindex], span[tabindex]'));
            for (const exact of [true, false]) {
                for (const btn of candidates) {
                    if (!isVisible(btn) || btn.getAttribute('aria-disabled') === 'true') continue;
                    const txt = (btn.innerText || btn.textContent || btn.value || btn.getAttribute('aria-label') || '').trim().toLowerCase();
                    if (!txt || txt.length > 40) continue;
                    if (exact ? keywords.some(k => txt === k) : keywords.some(k => txt.includes(k))) {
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
            if (clicked) {
                window.__agentsLabAutoContinuedEmail = true;
                try { window.webkit.messageHandlers.agentsLabAction.postMessage('emailContinued'); } catch (_) {}
            } else if (attempt < 5) {
                setTimeout(() => tryAutoContinueEmail(input, attempt + 1), 350);
            }
        }

        window.__agentsLabPrefillLabel = function() {
            const label = window.__agentsLabLabel;
            if (!label || typeof label !== 'string' || !label.trim()) return;
            const selectors = [
                'input[type="email"]', 'input[name*="email" i]', 'input[id*="email" i]',
                'input[placeholder*="email" i]', 'input[aria-label*="email" i]',
                'input[autocomplete="email"]', 'input[autocomplete="username"]'
            ];
            for (const sel of selectors) {
                for (const input of document.querySelectorAll(sel)) {
                    if (!isVisible(input) || input.dataset.agentsLabUserEdited === '1') continue;
                    if (!input.value || input.value.trim().length === 0) {
                        setReactValue(input, label.trim());
                    }
                    if (!window.__agentsLabAutoContinuedEmail && !window.__agentsLabContinueScheduled && input.value && input.value.trim() === label.trim()) {
                        window.__agentsLabContinueScheduled = true;
                        setTimeout(() => tryAutoContinueEmail(input, 0), 1500);
                    }
                    return;
                }
            }
        };

        window.__agentsLabFillOTP = function(code) {
            if (!code || typeof code !== 'string' || !/^\\d{6}$/.test(code)) return false;
            const singleBoxes = Array.from(document.querySelectorAll('input')).filter(el => {
                if (!isVisible(el)) return false;
                const t = (el.type || '').toLowerCase();
                if (t === 'hidden' || t === 'checkbox' || t === 'radio' || t === 'submit') return false;
                return el.maxLength === 1 || (el.getAttribute('aria-label') || '').toLowerCase().includes('digit');
            });
            if (singleBoxes.length >= 6) {
                for (let i = 0; i < 6; i++) setReactValue(singleBoxes[i], code[i]);
                return true;
            }
            const otpSelectors = [
                'input[autocomplete="one-time-code"]', 'input[name*="code" i]', 'input[name*="otp" i]',
                'input[id*="code" i]', 'input[id*="otp" i]', 'input[placeholder*="code" i]',
                'input[aria-label*="code" i]', 'input[inputmode="numeric"]'
            ];
            for (const sel of otpSelectors) {
                for (const input of document.querySelectorAll(sel)) {
                    if (!isVisible(input)) continue;
                    setReactValue(input, code);
                    return true;
                }
            }
            return false;
        };

        document.addEventListener('input', function(e) {
            if (e.isTrusted && e.target && e.target.tagName === 'INPUT') e.target.dataset.agentsLabUserEdited = '1';
        }, true);

        function notifyIfOTPScreenVisible() {
            if (window.__agentsLabOTPScreenNotified) return;
            const boxes = Array.from(document.querySelectorAll('input')).filter(el => {
                if (!isVisible(el)) return false;
                return el.maxLength === 1 || el.autocomplete === 'one-time-code' || el.inputMode === 'numeric';
            });
            const bodyLower = (document.body?.innerText || document.body?.textContent || '').toLowerCase();
            if (bodyLower.includes('enter your code to log in') && boxes.length >= 1) {
                window.__agentsLabOTPScreenNotified = true;
                try { window.webkit.messageHandlers.agentsLabAction.postMessage('otpScreenVisible'); } catch (_) {}
            }
        }

        if (document.documentElement) {
            new MutationObserver(() => {
                window.__agentsLabPrefillLabel();
                notifyIfOTPScreenVisible();
            }).observe(document.documentElement, { childList: true, subtree: true });
        }
        window.__agentsLabPrefillLabel();
        notifyIfOTPScreenVisible();
        setTimeout(window.__agentsLabPrefillLabel, 500);
        setTimeout(notifyIfOTPScreenVisible, 700);
    })();
    """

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
            if (contextual && contextual[1]) return contextual[1].replace(/[\\s-]/g, '');
            const direct = clean.match(/(?:^|\\D)(\\d{6})(?!\\d)/);
            if (direct && direct[1]) return direct[1];
            const split = clean.match(/(?:^|\\D)(\\d{3})[\\s-](\\d{3})(?!\\d)/);
            if (split && split[1] && split[2]) return split[1] + split[2];
            return null;
        }

        function rowTextOf(row) { return (row.textContent || '').replace(/\\s+/g, ' ').trim(); }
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
        function bodyKeyOf(el) { return (el.textContent || '').replace(/\\s+/g, ' ').trim().slice(0, 240); }

        function postOTP(code, signature) {
            if (!code || signature === lastPostedSignature) return;
            lastPostedSignature = signature;
            try { window.webkit.messageHandlers.agentsLabOTPDetected.postMessage(code); } catch (_) {}
        }

        function clickGmailControl(el) {
            if (!el) return false;
            try {
                const r = el.getBoundingClientRect();
                const opts = { view: window, bubbles: true, cancelable: true, clientX: r.left + r.width / 2, clientY: r.top + r.height / 2 };
                el.dispatchEvent(new MouseEvent('mousedown', opts));
                el.dispatchEvent(new MouseEvent('mouseup', opts));
                el.dispatchEvent(new MouseEvent('click', opts));
                if (typeof el.click === 'function') el.click();
                return true;
            } catch (_) { return false; }
        }

        function goBackToInbox() { return clickGmailControl(document.querySelector('[aria-label*="Back to" i], [data-tooltip*="Back to" i]')); }

        function establishBaselineIfNeeded() {
            if (window.__agentsLabBaselineReady) return true;
            const rows = Array.from(document.querySelectorAll('tr.zA'));
            const bodies = Array.from(document.querySelectorAll('div[role="main"] .a3s'));
            if (rows.length === 0 && bodies.length === 0) return false;
            for (const r of rows.slice(0, 30)) { const k = rowKeyOf(r); if (k) seenRowKeys.add(k); }
            for (const b of bodies) { const bk = bodyKeyOf(b); if (bk) seenBodyKeys.add(bk); }
            window.__agentsLabBaselineReady = true;
            return true;
        }

        function scanNewOTPOnly() {
            if (!establishBaselineIfNeeded()) return;
            const bodies = Array.from(document.querySelectorAll('div[role="main"] .a3s'));
            if (bodies.length > 0) {
                const last = bodies[bodies.length - 1];
                const bk = bodyKeyOf(last);
                if (bk && !seenBodyKeys.has(bk)) {
                    seenBodyKeys.add(bk);
                    const text = (last.textContent || '').replace(/\\s+/g, ' ').trim();
                    if (looksLikeMetaMessage(text)) {
                        const code = extract6DigitOTP(text);
                        if (code) {
                            const wasAuto = pendingThreadOpen;
                            pendingThreadOpen = false;
                            if (pendingThreadTimer) { clearTimeout(pendingThreadTimer); pendingThreadTimer = null; }
                            postOTP(code, code + '@' + Date.now());
                            if (wasAuto) setTimeout(goBackToInbox, 250);
                            return;
                        }
                    }
                }
                if (pendingThreadOpen) return;
            }
            for (const row of Array.from(document.querySelectorAll('tr.zA')).slice(0, 6)) {
                const key = rowKeyOf(row);
                if (!key || seenRowKeys.has(key)) continue;
                seenRowKeys.add(key);
                const text = rowTextOf(row);
                if (!looksLikeMetaMessage(text)) continue;
                const code = extract6DigitOTP(text);
                if (code) { postOTP(code, code + '@' + key.slice(0, 80)); return; }
                pendingThreadOpen = true;
                if (pendingThreadTimer) clearTimeout(pendingThreadTimer);
                pendingThreadTimer = setTimeout(() => { pendingThreadOpen = false; pendingThreadTimer = null; goBackToInbox(); }, 6000);
                clickGmailControl(row.querySelector('.bog, .y6, span[id]') || row);
                return;
            }
        }

        window.__agentsLabScanNewOTPOnly = scanNewOTPOnly;
        window.__agentsLabRefreshAndScanOTP = function() {
            pendingThreadOpen = false;
            if (pendingThreadTimer) { clearTimeout(pendingThreadTimer); pendingThreadTimer = null; }
            const didBack = goBackToInbox();
            const doRefresh = () => clickGmailControl(document.querySelector('div[gh="mtb"] [role="button"][aria-label*="Refresh" i], [aria-label="Refresh"], [data-tooltip="Refresh"]'));
            if (didBack) { setTimeout(doRefresh, 450); setTimeout(scanNewOTPOnly, 1200); }
            else { doRefresh(); setTimeout(scanNewOTPOnly, 600); setTimeout(scanNewOTPOnly, 1500); }
        };
        if (document.body) {
            new MutationObserver(() => {
                if (scanDebounce) clearTimeout(scanDebounce);
                scanDebounce = setTimeout(scanNewOTPOnly, 120);
            }).observe(document.body, { childList: true, subtree: true, characterData: true });
        }
        setTimeout(establishBaselineIfNeeded, 1500);
    })();
    """
}

private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var delegate: WKScriptMessageHandler?
    init(delegate: WKScriptMessageHandler) { self.delegate = delegate }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        delegate?.userContentController(userContentController, didReceive: message)
    }
}
