import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers

@MainActor
final class SessionsSheetController: NSWindowController {
    private let store: SessionStore
    private let downloadManager = DownloadManager.shared
    private var cancellables: Set<AnyCancellable> = []

    private let summaryLabel = NSTextField(labelWithString: "")
    private let proxyCountLabel = NSTextField(labelWithString: "")
    private let clearProxiesButton = NSButton(title: "Clear", target: nil, action: nil)
    private var proxyManagerController: ProxyManagerSheetController?
    private var tunnelManagerController: TunnelManagerSheetController?
    private let tunnelSummaryLabel = NSTextField(labelWithString: "")
    private let downloadsStack = NSStackView()
    private let downloadLocationLabel = NSTextField(labelWithString: "")
    private let askEachTimeCheckbox = NSButton(checkboxWithTitle: "Ask where to save each download", target: nil, action: nil)
    private let noDownloadsLabel = NSTextField(labelWithString: "No downloads yet in this session.")
    private let resetTabButton = NSButton(title: "Reset Current Tab Session…", target: nil, action: nil)
    private let themePopup = NSPopUpButton()
    private let segmentedTabs = NSSegmentedControl()
    private var paneViews: [NSView] = []

    init(store: SessionStore) {
        self.store = store

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 340),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Preferences"
        window.minSize = NSSize(width: 520, height: 320)
        window.isReleasedWhenClosed = false
        super.init(window: window)

        setupUI()
        bind()
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupUI() {
        guard let root = window?.contentView else { return }

        let segments: [(String, String)] = [
            ("General", "gearshape"),
            ("Proxies", "network"),
            ("Tunnels", "lock.shield"),
            ("Downloads", "arrow.down.circle"),
            ("Backup", "externaldrive")
        ]
        segmentedTabs.segmentCount = segments.count
        segmentedTabs.trackingMode = .selectOne
        segmentedTabs.segmentStyle = .texturedRounded
        segmentedTabs.target = self
        segmentedTabs.action = #selector(segmentChanged)
        for (idx, item) in segments.enumerated() {
            segmentedTabs.setLabel(item.0, forSegment: idx)
            segmentedTabs.setImage(NSImage(systemSymbolName: item.1, accessibilityDescription: item.0), forSegment: idx)
            segmentedTabs.setImageScaling(.scaleProportionallyDown, forSegment: idx)
        }
        segmentedTabs.selectedSegment = 0
        segmentedTabs.translatesAutoresizingMaskIntoConstraints = false

        let topBar = NSView()
        topBar.translatesAutoresizingMaskIntoConstraints = false
        topBar.addSubview(segmentedTabs)

        let topSep = NSBox()
        topSep.boxType = .separator
        topSep.translatesAutoresizingMaskIntoConstraints = false

        let paneHost = NSView()
        paneHost.wantsLayer = true
        paneHost.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(topBar)
        root.addSubview(topSep)
        root.addSubview(paneHost)

        // Pane 0: General
        let overviewCard = makeCard()
        let overviewTitle = makeSectionTitle("Sessions Overview")
        summaryLabel.font = NSFont.systemFont(ofSize: 12.5)
        summaryLabel.textColor = .secondaryLabelColor
        summaryLabel.lineBreakMode = .byWordWrapping

        resetTabButton.bezelStyle = .rounded
        resetTabButton.target = self
        resetTabButton.action = #selector(resetCurrentTabTapped)

        let clearCacheButton = NSButton(title: "Clear Web Cache (Keep Logins)", target: self, action: #selector(clearCacheTapped))
        clearCacheButton.bezelStyle = .rounded

        let hibernateBgButton = NSButton(title: "Hibernate Background Tabs", target: self, action: #selector(hibernateBackgroundTapped))
        hibernateBgButton.bezelStyle = .rounded

        let overviewActions = NSStackView(views: [resetTabButton, clearCacheButton])
        overviewActions.orientation = .horizontal
        overviewActions.spacing = 8

        let themeLabel = NSTextField(labelWithString: "Window Theme:")
        themeLabel.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        themePopup.removeAllItems()
        AppTheme.allCases.forEach { themePopup.addItem(withTitle: $0.displayName) }
        if let idx = AppTheme.allCases.firstIndex(of: store.appTheme) {
            themePopup.selectItem(at: idx)
        }
        themePopup.target = self
        themePopup.action = #selector(themeChanged)

        let themeRow = NSStackView(views: [themeLabel, themePopup, NSView(), hibernateBgButton])
        themeRow.orientation = .horizontal
        themeRow.alignment = .centerY
        themeRow.spacing = 8

        let overviewStack = NSStackView(views: [overviewTitle, summaryLabel, overviewActions, themeRow])
        overviewStack.orientation = .vertical
        overviewStack.alignment = .leading
        overviewStack.spacing = 10
        embed(overviewStack, in: overviewCard)

        // Pane 1: Proxies
        let proxyCard = makeCard()
        let proxyTitle = makeSectionTitle("Proxy List")
        proxyCountLabel.font = NSFont.systemFont(ofSize: 12)
        proxyCountLabel.textColor = .secondaryLabelColor
        proxyCountLabel.preferredMaxLayoutWidth = 440

        let manageProxyBtn = NSButton(title: "Manage & Add Proxies…", target: self, action: #selector(manageProxiesTapped))
        manageProxyBtn.bezelStyle = .rounded

        let importFileBtn = NSButton(title: "Import File…", target: self, action: #selector(importProxyFileTapped))
        importFileBtn.bezelStyle = .rounded

        clearProxiesButton.bezelStyle = .rounded
        clearProxiesButton.target = self
        clearProxiesButton.action = #selector(clearProxiesTapped)

        let proxyBtnRow = NSStackView(views: [manageProxyBtn, importFileBtn, clearProxiesButton])
        proxyBtnRow.orientation = .horizontal
        proxyBtnRow.spacing = 8

        let proxyStack = NSStackView(views: [proxyTitle, proxyCountLabel, proxyBtnRow])
        proxyStack.orientation = .vertical
        proxyStack.alignment = .leading
        proxyStack.spacing = 10
        embed(proxyStack, in: proxyCard)

        // Pane 2: Tunnels
        let tunnelCard = makeCard()
        let tunnelTitle = makeSectionTitle("SSH & Tailscale Tunnels")
        tunnelSummaryLabel.font = NSFont.systemFont(ofSize: 12)
        tunnelSummaryLabel.textColor = .secondaryLabelColor
        tunnelSummaryLabel.preferredMaxLayoutWidth = 440

        let tunnelsBtn = NSButton(title: "Open SSH & Tailscale Manager…", target: self, action: #selector(manageTunnelsTapped))
        tunnelsBtn.bezelStyle = .rounded

        let tunnelStack = NSStackView(views: [tunnelTitle, tunnelSummaryLabel, tunnelsBtn])
        tunnelStack.orientation = .vertical
        tunnelStack.alignment = .leading
        tunnelStack.spacing = 10
        embed(tunnelStack, in: tunnelCard)

        // Pane 3: Downloads
        let downloadsCard = makeCard()
        let dlHeaderRow = NSStackView()
        dlHeaderRow.orientation = .horizontal
        dlHeaderRow.alignment = .centerY

        let dlTitle = makeSectionTitle("Downloads")
        let spacer = NSView()
        let chooseFolderBtn = NSButton(title: "Choose Folder…", target: self, action: #selector(chooseDownloadFolderTapped))
        chooseFolderBtn.bezelStyle = .rounded
        chooseFolderBtn.controlSize = .small
        let openFolderBtn = NSButton(title: "Open Folder", target: self, action: #selector(openDownloadsFolderTapped))
        openFolderBtn.bezelStyle = .rounded
        openFolderBtn.controlSize = .small

        dlHeaderRow.addArrangedSubview(dlTitle)
        dlHeaderRow.addArrangedSubview(spacer)
        dlHeaderRow.addArrangedSubview(chooseFolderBtn)
        dlHeaderRow.addArrangedSubview(openFolderBtn)

        downloadLocationLabel.font = NSFont.systemFont(ofSize: 11)
        downloadLocationLabel.textColor = .secondaryLabelColor
        downloadLocationLabel.lineBreakMode = .byTruncatingMiddle

        askEachTimeCheckbox.controlSize = .small
        askEachTimeCheckbox.font = NSFont.systemFont(ofSize: 11.5)
        askEachTimeCheckbox.state = downloadManager.askWhereToSave ? .on : .off
        askEachTimeCheckbox.target = self
        askEachTimeCheckbox.action = #selector(askEachTimeToggled)

        noDownloadsLabel.font = NSFont.systemFont(ofSize: 12)
        noDownloadsLabel.textColor = .secondaryLabelColor
        noDownloadsLabel.maximumNumberOfLines = 2
        noDownloadsLabel.preferredMaxLayoutWidth = 440

        downloadsStack.orientation = .vertical
        downloadsStack.alignment = .leading
        downloadsStack.spacing = 6

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        scroll.documentView = downloadsStack
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.heightAnchor.constraint(equalToConstant: 105).isActive = true

        let dlContainerStack = NSStackView(views: [dlHeaderRow, downloadLocationLabel, askEachTimeCheckbox, noDownloadsLabel, scroll])
        dlContainerStack.orientation = .vertical
        dlContainerStack.alignment = .leading
        dlContainerStack.spacing = 8
        embed(dlContainerStack, in: downloadsCard)
        dlHeaderRow.widthAnchor.constraint(equalTo: dlContainerStack.widthAnchor).isActive = true
        scroll.widthAnchor.constraint(equalTo: dlContainerStack.widthAnchor).isActive = true
        downloadsStack.widthAnchor.constraint(equalTo: scroll.widthAnchor).isActive = true

        // Pane 4: Backup
        let backupCard = makeCard()
        let backupTitle = makeSectionTitle("Export & Import Sessions")
        let backupDesc = NSTextField(wrappingLabelWithString: "Back up all tabs, categories, pins, prompts, and logged-in browser sessions to a .zip file, or restore them on another Mac.")
        backupDesc.font = NSFont.systemFont(ofSize: 12)
        backupDesc.textColor = .secondaryLabelColor
        backupDesc.preferredMaxLayoutWidth = 440

        let exportBtn = NSButton(title: "Export Backup…", target: self, action: #selector(exportTapped))
        exportBtn.bezelStyle = .rounded

        let importBtn = NSButton(title: "Import Backup…", target: self, action: #selector(importTapped))
        importBtn.bezelStyle = .rounded

        let btnRow = NSStackView(views: [exportBtn, importBtn])
        btnRow.orientation = .horizontal
        btnRow.spacing = 8

        let backupStack = NSStackView(views: [backupTitle, backupDesc, btnRow])
        backupStack.orientation = .vertical
        backupStack.alignment = .leading
        backupStack.spacing = 10
        embed(backupStack, in: backupCard)

        paneViews = [overviewCard, proxyCard, tunnelCard, downloadsCard, backupCard]
        for (idx, pane) in paneViews.enumerated() {
            pane.translatesAutoresizingMaskIntoConstraints = false
            pane.isHidden = (idx != 0)
            paneHost.addSubview(pane)
            NSLayoutConstraint.activate([
                pane.topAnchor.constraint(equalTo: paneHost.topAnchor),
                pane.leadingAnchor.constraint(equalTo: paneHost.leadingAnchor),
                pane.trailingAnchor.constraint(equalTo: paneHost.trailingAnchor),
                pane.bottomAnchor.constraint(lessThanOrEqualTo: paneHost.bottomAnchor)
            ])
        }

        let closeBtn = NSButton(title: "Done", target: self, action: #selector(closeTapped))
        closeBtn.bezelStyle = .rounded
        closeBtn.keyEquivalent = "\r"

        let footer = NSStackView(views: [NSView(), closeBtn])
        footer.orientation = .horizontal
        footer.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(footer)

        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            topBar.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            topBar.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            topBar.heightAnchor.constraint(equalToConstant: 32),

            segmentedTabs.centerXAnchor.constraint(equalTo: topBar.centerXAnchor),
            segmentedTabs.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            segmentedTabs.leadingAnchor.constraint(greaterThanOrEqualTo: topBar.leadingAnchor),
            segmentedTabs.trailingAnchor.constraint(lessThanOrEqualTo: topBar.trailingAnchor),

            topSep.topAnchor.constraint(equalTo: topBar.bottomAnchor, constant: 10),
            topSep.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            topSep.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            paneHost.topAnchor.constraint(equalTo: topSep.bottomAnchor, constant: 16),
            paneHost.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            paneHost.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            paneHost.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -14),
            paneHost.widthAnchor.constraint(greaterThanOrEqualToConstant: 500),
            paneHost.heightAnchor.constraint(greaterThanOrEqualToConstant: 210),

            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16)
        ])
    }

    @objc private func segmentChanged() {
        let idx = segmentedTabs.selectedSegment
        guard idx >= 0 && idx < paneViews.count else { return }
        for (i, pane) in paneViews.enumerated() {
            if i == idx {
                pane.alphaValue = 0.0
                pane.isHidden = false
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.14
                    pane.animator().alphaValue = 1.0
                }
            } else {
                pane.isHidden = true
            }
        }
    }

    @objc private func hibernateBackgroundTapped() {
        _ = store.hibernateAllBackgroundTabs()
    }

    @objc private func themeChanged() {
        let idx = themePopup.indexOfSelectedItem
        let all = AppTheme.allCases
        if idx >= 0 && idx < all.count {
            store.appTheme = all[idx]
        }
    }

    private func bind() {
        store.$tabs
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)

        store.$categories
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)

        store.$selectedTabID
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)

        store.$savedProxies
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)

        downloadManager.$downloads
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshDownloads() }
            .store(in: &cancellables)

        downloadManager.$currentDownloadDirectory
            .receive(on: DispatchQueue.main)
            .sink { [weak self] url in
                self?.downloadLocationLabel.stringValue = "Save location: \(url.path)"
            }
            .store(in: &cancellables)
    }

    private func refresh() {
        let total = store.tabs.count
        let cats = store.categories.count
        let pinned = store.pinnedTabs.count
        summaryLabel.stringValue = "\(total) isolated tab(s) · \(cats) category(s) · \(pinned) pinned"

        let proxyCount = store.savedProxies.count
        proxyCountLabel.stringValue = proxyCount == 0
            ? "No saved proxies. Supports host:port, host:port:user:pass, or socks5://user:pass@host:port."
            : "\(proxyCount) saved proxy(s) available in New Tab / Location & Proxy."
        clearProxiesButton.isEnabled = proxyCount > 0

        let tunnelCount = store.sshTunnels.count
        tunnelSummaryLabel.stringValue = tunnelCount == 0
            ? "Create private per-tab SOCKS5 tunnels over SSH (free Oracle/AWS VPS) or switch Tailscale exit nodes."
            : "\(tunnelCount) saved SSH tunnel(s). Open manager to connect or switch Tailscale exit nodes."

        if let current = store.selectedTab {
            resetTabButton.title = "Reset \"\(current.displayName)\" Session…"
            resetTabButton.isEnabled = true
        } else {
            resetTabButton.title = "Reset Current Tab Session…"
            resetTabButton.isEnabled = false
        }

        refreshDownloads()
    }

    private func refreshDownloads() {
        downloadsStack.arrangedSubviews.forEach {
            downloadsStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }

        let items = downloadManager.downloads
        noDownloadsLabel.isHidden = !items.isEmpty

        for record in items {
            let row = NSStackView()
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 8

            let nameLabel = NSTextField(labelWithString: record.filename)
            nameLabel.font = NSFont.systemFont(ofSize: 12, weight: .medium)
            nameLabel.lineBreakMode = .byTruncatingMiddle
            nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

            let statusText: String
            let statusColor: NSColor
            switch record.status {
            case .downloading:
                statusText = "Downloading…"
                statusColor = .secondaryLabelColor
            case .completed:
                statusText = "Saved"
                statusColor = .systemGreen
            case .failed(let msg):
                statusText = "Failed: \(msg)"
                statusColor = .systemRed
            }

            let statusLabel = NSTextField(labelWithString: statusText)
            statusLabel.font = NSFont.systemFont(ofSize: 11)
            statusLabel.textColor = statusColor

            row.addArrangedSubview(nameLabel)
            row.addArrangedSubview(NSView())
            row.addArrangedSubview(statusLabel)

            if case .completed = record.status {
                let revealBtn = NSButton(title: "Show in Finder", target: self, action: #selector(revealTapped(_:)))
                revealBtn.bezelStyle = .rounded
                revealBtn.controlSize = .mini
                revealBtn.identifier = NSUserInterfaceItemIdentifier(record.destinationURL.path)
                row.addArrangedSubview(revealBtn)
            }

            downloadsStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: downloadsStack.widthAnchor).isActive = true
        }
    }

    @objc private func revealTapped(_ sender: NSButton) {
        if let path = sender.identifier?.rawValue {
            downloadManager.revealInFinder(url: URL(fileURLWithPath: path))
        }
    }

    @objc private func openDownloadsFolderTapped() {
        downloadManager.openDownloadsFolder()
    }

    @objc private func chooseDownloadFolderTapped() {
        downloadManager.chooseDownloadDirectory(relativeTo: window)
    }

    @objc private func askEachTimeToggled() {
        downloadManager.askWhereToSave = (askEachTimeCheckbox.state == .on)
    }

    @objc private func resetCurrentTabTapped() {
        guard let current = store.selectedTab, let window else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Reset \"\(current.displayName)\"?"
        alert.informativeText = "This will sign out and clear cookies/cache for this tab while keeping the tab in your list."
        alert.addButton(withTitle: "Reset Session")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true

        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertFirstButtonReturn {
                self?.store.resetTabSession(id: current.id)
            }
        }
    }

    @objc private func clearCacheTapped() {
        store.clearWebCachesKeepingLogins { [weak self] in
            guard let window = self?.window else { return }
            let alert = NSAlert()
            alert.messageText = "Web Cache Cleared"
            alert.informativeText = "Cached images and temporary web files have been removed. All your logins, cookies, and tabs remain intact."
            alert.addButton(withTitle: "OK")
            alert.beginSheetModal(for: window)
        }
    }

    @objc private func exportTapped() {
        guard let window else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.zip]
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        panel.nameFieldStringValue = "AgentsLab-Backup-\(formatter.string(from: Date())).zip"

        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            do {
                try BackupService.exportBackup(store: self.store, to: url)
                let done = NSAlert()
                done.messageText = "Backup Exported"
                done.informativeText = "Saved your tabs, categories, and sessions to \(url.lastPathComponent)."
                done.addButton(withTitle: "OK")
                done.beginSheetModal(for: window)
            } catch {
                self.presentErrorAlert(error)
            }
        }
    }

    @objc private func importTapped() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.zip]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false

        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            let confirm = NSAlert()
            confirm.alertStyle = .warning
            confirm.messageText = "Import Backup?"
            confirm.informativeText = "This will replace your current tabs, categories, and browser sessions with the contents of \(url.lastPathComponent)."
            confirm.addButton(withTitle: "Import & Restore")
            confirm.addButton(withTitle: "Cancel")

            confirm.beginSheetModal(for: window) { [weak self] confirmResp in
                guard confirmResp == .alertFirstButtonReturn, let self else { return }
                do {
                    try BackupService.importBackup(from: url, into: self.store)
                    let done = NSAlert()
                    done.messageText = "Backup Restored"
                    done.informativeText = "Your tabs, categories, and isolated sessions have been restored."
                    done.addButton(withTitle: "OK")
                    done.beginSheetModal(for: window)
                } catch {
                    self.presentErrorAlert(error)
                }
            }
        }
    }

    private func presentErrorAlert(_ error: Error) {
        guard let window else { return }
        let alert = NSAlert(error: error)
        alert.beginSheetModal(for: window)
    }

    @objc private func importProxyFileTapped() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText, .commaSeparatedText]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false

        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            do {
                let text = try String(contentsOf: url, encoding: .utf8)
                let count = self.store.importProxyList(from: text)
                self.showProxyImportResult(count: count)
            } catch {
                self.presentErrorAlert(error)
            }
        }
    }

    @objc private func manageProxiesTapped() {
        guard let window else { return }
        if proxyManagerController == nil {
            proxyManagerController = ProxyManagerSheetController(store: store)
        }
        guard let sheetWin = proxyManagerController?.window, !sheetWin.isVisible else { return }
        window.beginSheet(sheetWin)
    }

    @objc private func manageTunnelsTapped() {
        guard let window else { return }
        if tunnelManagerController == nil {
            tunnelManagerController = TunnelManagerSheetController(store: store)
        }
        guard let sheetWin = tunnelManagerController?.window, !sheetWin.isVisible else { return }
        window.beginSheet(sheetWin)
    }

    @objc private func clearProxiesTapped() {
        store.clearSavedProxies()
    }

    private func showProxyImportResult(count: Int) {
        guard count == 0, let window else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "No New Proxies Imported"
        alert.informativeText = "No valid new proxy lines were found (or they were already saved)."
        alert.addButton(withTitle: "OK")
        alert.beginSheetModal(for: window)
    }

    @objc private func closeTapped() {
        if let parent = window?.sheetParent {
            parent.endSheet(window!)
        } else {
            window?.close()
        }
    }

    private func makeCard() -> NSView {
        let v = NSView()
        v.wantsLayer = true
        v.layer?.cornerRadius = 10
        v.layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.6).cgColor
        v.layer?.borderWidth = 0.5
        v.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.5).cgColor
        v.translatesAutoresizingMaskIntoConstraints = false
        return v
    }

    private func makeSectionTitle(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        label.textColor = .labelColor
        return label
    }

    private func embed(_ child: NSView, in container: NSView) {
        child.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(child)
        NSLayoutConstraint.activate([
            child.topAnchor.constraint(equalTo: container.topAnchor, constant: 12),
            child.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -12),
            child.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
            child.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14)
        ])
    }
}

@MainActor
final class ProxyManagerSheetController: NSWindowController {
    private let store: SessionStore
    private var cancellables: Set<AnyCancellable> = []

    private let listStack = NSStackView()
    private let emptyLabel = NSTextField(labelWithString: "No proxies saved yet. Paste proxies below to add them.")
    private let statusLabel = NSTextField(labelWithString: "")
    private let checkAllButton = NSButton(title: "Check All", target: nil, action: nil)
    private let removeDeadButton = NSButton(title: "Remove Dead", target: nil, action: nil)
    private let textView = NSTextView()

    init(store: SessionStore) {
        self.store = store

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 500),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Proxy List"
        window.minSize = NSSize(width: 520, height: 480)
        window.isReleasedWhenClosed = false
        super.init(window: window)

        setupUI()
        bind()
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupUI() {
        guard let root = window?.contentView else { return }

        let mainStack = NSStackView()
        mainStack.orientation = .vertical
        mainStack.alignment = .leading
        mainStack.spacing = 12
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(mainStack)

        NSLayoutConstraint.activate([
            mainStack.widthAnchor.constraint(equalToConstant: 480),
            mainStack.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),
            mainStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            mainStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            mainStack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -18)
        ])

        // Header + actions
        let headerRow = NSStackView()
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 8

        let title = NSTextField(labelWithString: "Saved Proxies")
        title.font = NSFont.systemFont(ofSize: 13.5, weight: .semibold)

        checkAllButton.bezelStyle = .rounded
        checkAllButton.controlSize = .small
        checkAllButton.target = self
        checkAllButton.action = #selector(checkAllTapped)

        removeDeadButton.bezelStyle = .rounded
        removeDeadButton.controlSize = .small
        removeDeadButton.target = self
        removeDeadButton.action = #selector(removeDeadTapped)

        headerRow.addArrangedSubview(title)
        headerRow.addArrangedSubview(NSView())
        headerRow.addArrangedSubview(checkAllButton)
        headerRow.addArrangedSubview(removeDeadButton)
        mainStack.addArrangedSubview(headerRow)
        headerRow.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true

        statusLabel.font = NSFont.systemFont(ofSize: 11.5)
        statusLabel.textColor = .secondaryLabelColor
        mainStack.addArrangedSubview(statusLabel)

        // Proxy list scroll box
        let listBox = NSView()
        listBox.wantsLayer = true
        listBox.layer?.cornerRadius = 8
        listBox.layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.6).cgColor
        listBox.layer?.borderWidth = 0.5
        listBox.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.6).cgColor
        listBox.translatesAutoresizingMaskIntoConstraints = false

        listStack.orientation = .vertical
        listStack.alignment = .leading
        listStack.spacing = 6
        listStack.translatesAutoresizingMaskIntoConstraints = false

        let listScroll = NSScrollView()
        listScroll.drawsBackground = false
        listScroll.hasVerticalScroller = true
        listScroll.borderType = .noBorder
        listScroll.documentView = listStack
        listScroll.translatesAutoresizingMaskIntoConstraints = false
        listBox.addSubview(listScroll)

        emptyLabel.font = NSFont.systemFont(ofSize: 12)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        listBox.addSubview(emptyLabel)

        NSLayoutConstraint.activate([
            listBox.heightAnchor.constraint(equalToConstant: 200),
            listScroll.topAnchor.constraint(equalTo: listBox.topAnchor, constant: 8),
            listScroll.bottomAnchor.constraint(equalTo: listBox.bottomAnchor, constant: -8),
            listScroll.leadingAnchor.constraint(equalTo: listBox.leadingAnchor, constant: 10),
            listScroll.trailingAnchor.constraint(equalTo: listBox.trailingAnchor, constant: -10),
            listStack.widthAnchor.constraint(equalTo: listScroll.widthAnchor),
            emptyLabel.centerXAnchor.constraint(equalTo: listBox.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: listBox.centerYAnchor)
        ])

        mainStack.addArrangedSubview(listBox)
        listBox.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true

        // Add Proxies section
        let addTitle = NSTextField(labelWithString: "Add Proxies (one per line)")
        addTitle.font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        mainStack.addArrangedSubview(addTitle)

        let pasteScroll = NSScrollView()
        pasteScroll.hasVerticalScroller = true
        pasteScroll.borderType = .bezelBorder
        pasteScroll.translatesAutoresizingMaskIntoConstraints = false
        pasteScroll.heightAnchor.constraint(equalToConstant: 96).isActive = true

        textView.font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        textView.isRichText = false
        pasteScroll.documentView = textView

        mainStack.addArrangedSubview(pasteScroll)
        pasteScroll.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true

        // Bottom buttons
        let addBtn = NSButton(title: "Add Proxies", target: self, action: #selector(addTapped))
        addBtn.bezelStyle = .rounded

        let importBtn = NSButton(title: "Import File…", target: self, action: #selector(importFileTapped))
        importBtn.bezelStyle = .rounded

        let doneBtn = NSButton(title: "Done", target: self, action: #selector(doneTapped))
        doneBtn.bezelStyle = .rounded
        doneBtn.keyEquivalent = "\r"

        let footer = NSStackView(views: [addBtn, importBtn, NSView(), doneBtn])
        footer.orientation = .horizontal
        footer.spacing = 8
        mainStack.addArrangedSubview(footer)
        footer.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true
    }

    private func bind() {
        store.$savedProxies
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)
    }

    private func refresh() {
        listStack.arrangedSubviews.forEach {
            listStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }

        let items = store.savedProxies
        emptyLabel.isHidden = !items.isEmpty
        checkAllButton.isEnabled = !items.isEmpty

        let workingCount = items.filter { $0.health == .working }.count
        let failedCount = items.filter { $0.health == .failed }.count
        removeDeadButton.isEnabled = failedCount > 0

        if items.isEmpty {
            statusLabel.stringValue = "Supports host:port, host:port:user:pass, or socks5://user:pass@host:port"
        } else {
            statusLabel.stringValue = "\(items.count) total · \(workingCount) working (green) · \(failedCount) not working (red)"
        }

        for sp in items {
            let row = NSStackView()
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 8

            let dot = NSView()
            dot.wantsLayer = true
            dot.layer?.cornerRadius = 4
            switch sp.health {
            case .working:
                dot.layer?.backgroundColor = NSColor.systemGreen.cgColor
            case .failed:
                dot.layer?.backgroundColor = NSColor.systemRed.cgColor
            case .unknown:
                dot.layer?.backgroundColor = NSColor.tertiaryLabelColor.cgColor
            }
            dot.translatesAutoresizingMaskIntoConstraints = false
            dot.widthAnchor.constraint(equalToConstant: 8).isActive = true
            dot.heightAnchor.constraint(equalToConstant: 8).isActive = true

            let label = NSTextField(labelWithString: sp.label)
            label.font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .medium)
            label.textColor = .labelColor

            let infoText: String
            let infoColor: NSColor
            switch sp.health {
            case .working:
                infoText = sp.lastResolvedInfo ?? "Working"
                infoColor = .systemGreen
            case .failed:
                infoText = "Not working"
                infoColor = .systemRed
            case .unknown:
                infoText = "Unchecked"
                infoColor = .secondaryLabelColor
            }

            let infoLabel = NSTextField(labelWithString: infoText)
            infoLabel.font = NSFont.systemFont(ofSize: 11)
            infoLabel.textColor = infoColor
            infoLabel.lineBreakMode = .byTruncatingTail

            let delBtn = NSButton(title: "", target: self, action: #selector(deleteRowTapped(_:)))
            delBtn.bezelStyle = .inline
            delBtn.isBordered = false
            delBtn.image = NSImage(systemSymbolName: "trash", accessibilityDescription: "Delete")
            delBtn.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .regular)
            delBtn.contentTintColor = .secondaryLabelColor
            delBtn.identifier = NSUserInterfaceItemIdentifier(sp.id.uuidString)

            row.addArrangedSubview(dot)
            row.addArrangedSubview(label)
            row.addArrangedSubview(NSView())
            row.addArrangedSubview(infoLabel)
            row.addArrangedSubview(delBtn)

            listStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true
        }
    }

    @objc private func checkAllTapped() {
        checkAllButton.isEnabled = false
        checkAllButton.title = "Checking…"
        store.checkAllSavedProxies { [weak self] online in
            guard let self else { return }
            self.checkAllButton.title = "Check All"
            self.checkAllButton.isEnabled = !self.store.savedProxies.isEmpty
            if !online, let window = self.window {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = "No Internet Connection"
                alert.informativeText = "Your direct connection appears offline, so proxies were not modified."
                alert.addButton(withTitle: "OK")
                alert.beginSheetModal(for: window)
            }
        }
    }

    @objc private func removeDeadTapped() {
        store.removeFailedProxies()
    }

    @objc private func deleteRowTapped(_ sender: NSButton) {
        if let raw = sender.identifier?.rawValue, let id = UUID(uuidString: raw) {
            store.removeSavedProxy(id: id)
        }
    }

    @objc private func addTapped() {
        let text = textView.string
        let count = store.importProxyList(from: text)
        if count > 0 {
            textView.string = ""
        } else if let window {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "No New Proxies Added"
            alert.informativeText = "No valid new proxy lines were found (or they are already in the list)."
            alert.addButton(withTitle: "OK")
            alert.beginSheetModal(for: window)
        }
    }

    @objc private func importFileTapped() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText, .commaSeparatedText]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false

        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            if let text = try? String(contentsOf: url, encoding: .utf8) {
                let count = self.store.importProxyList(from: text)
                if count == 0 {
                    let alert = NSAlert()
                    alert.alertStyle = .warning
                    alert.messageText = "No New Proxies Imported"
                    alert.informativeText = "No valid new proxy lines were found in that file."
                    alert.addButton(withTitle: "OK")
                    alert.beginSheetModal(for: window)
                }
            }
        }
    }

    @objc private func doneTapped() {
        if let parent = window?.sheetParent, let window {
            parent.endSheet(window)
        } else {
            window?.close()
        }
    }
}
