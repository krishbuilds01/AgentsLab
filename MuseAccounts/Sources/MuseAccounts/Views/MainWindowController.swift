import AppKit
import Combine
import QuartzCore
import WebKit

private let tabDragPasteboardType = NSPasteboard.PasteboardType("com.krishnapandey.AgentsLab.tabID")
private let categoryDragPasteboardType = NSPasteboard.PasteboardType("com.krishnapandey.AgentsLab.categoryID")

@MainActor
final class MainWindowController: NSWindowController {
    private let store: SessionStore
    private var storeCancellables: Set<AnyCancellable> = []
    private var controllerCancellables: Set<AnyCancellable> = []

    private let headerView = NSVisualEffectView()
    private let sidebarToggleButton = IconActionButton(symbolName: "sidebar.left", toolTip: "Toggle Sidebar (⌘\\)")
    private let backButton = IconActionButton(symbolName: "chevron.left", toolTip: "Back (⌘[)")
    private let forwardButton = IconActionButton(symbolName: "chevron.right", toolTip: "Forward (⌘])")
    private let reloadButton = IconActionButton(symbolName: "arrow.clockwise", toolTip: "Reload (⌘R)")
    private let homeButton = IconActionButton(symbolName: "house", toolTip: "Home (Root URL)")
    private let activeTabHeaderPill = ActiveTabHeaderPill()
    private let zoomButton = IconActionButton(symbolName: "plus.magnifyingglass", toolTip: "Zoom & Pan Controls (⌘+ / ⌘-)")
    private let addButton = IconActionButton(symbolName: "plus", toolTip: "New Isolated Muse AI Tab (⌘T)")
    private let addCategoryButton = IconActionButton(symbolName: "folder.badge.plus", toolTip: "New Category (⌘⇧N)")
    private let drawerButton = IconActionButton(symbolName: "sidebar.right", toolTip: "Prompts & Notes (⌥/)")
    private let downloadsButton = IconActionButton(symbolName: "arrow.down.circle", toolTip: "Downloads History")
    private let sessionsButton = IconActionButton(symbolName: "gearshape", toolTip: "Settings, Sessions & Proxies (⌘,)")

    private var sessionsSheetController: SessionsSheetController?
    private var tunnelManagerController: TunnelManagerSheetController?
    private var downloadsPopover: NSPopover?
    private lazy var promptDrawerView = PromptDrawerView(store: store)
    private var promptDrawerWidthConstraint: NSLayoutConstraint?
    private var isPromptDrawerOpen = false

    private let shellBackdrop = NSView()
    private let sidebarView = NSView()
    private var sidebarWidthConstraint: NSLayoutConstraint?
    private var isSidebarOpen = true
    private let sidebarDivider = NSView()
    private let pinnedGridStack = NSStackView()
    private let tabScrollView = NonMovableScrollView()
    private let tabDocContainer = NSView()
    private let tabHighlightView = NSView()
    private let tabHighlightAccent = NSView()
    private let tabStackView = NSStackView()
    private let newTabFooterBtn = NSButton(title: " New Tab", target: nil, action: nil)
    private let newCatFooterBtn = NSButton(title: "", target: nil, action: nil)
    private let dividerView = NSView()
    private let progressBarView = NSView()
    private let progressLayer = CAGradientLayer()
    private var lastTabRenderSignature: String = ""

    private let backgroundGmailHost = NSView()
    private let contentContainer = NSView()
    private let emptyStateView = EmptyStateView()
    private let pageLoadingPill = PageLoadingPillView()
    private let zoomHUDView = ZoomControlHUDView()
    private let panOverlayView = ZoomPanOverlayView()
    private let statusCapsuleView = UnifiedStatusCapsuleView()
    private let otpBannerView = OTPBannerPillView()
    private weak var currentWebView: WKWebView?

    init(store: SessionStore) {
        self.store = store

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1240, height: 820),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Agents Lab"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.minSize = NSSize(width: 800, height: 540)
        window.isReleasedWhenClosed = false
        window.center()

        super.init(window: window)

        setupUI()
        bindStore()
        refreshAll()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupUI() {
        guard let root = window?.contentView else { return }

        shellBackdrop.wantsLayer = true
        shellBackdrop.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(shellBackdrop)

        headerView.material = .headerView
        headerView.blendingMode = .withinWindow
        headerView.state = .followsWindowActiveState
        headerView.wantsLayer = true
        headerView.layer?.backgroundColor = NSColor.clear.cgColor
        headerView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(headerView)

        sidebarToggleButton.onClick = { [weak self] in self?.toggleSidebar() }
        backButton.onClick = { [weak self] in self?.store.activeController?.goBack() }
        forwardButton.onClick = { [weak self] in self?.store.activeController?.goForward() }
        reloadButton.onClick = { [weak self] in self?.store.activeController?.reloadOrStop() }
        homeButton.onClick = { [weak self] in self?.store.activeController?.navigateHome() }
        activeTabHeaderPill.onToggleShield = { [weak self] in
            if let id = self?.store.selectedTabID {
                self?.store.toggleFingerprintShield(for: id)
            }
        }
        zoomButton.onClick = { [weak self] in
            guard let self, let ctrl = self.store.activeController else { return }
            if ctrl.zoomScale > 1.02 {
                self.zoomHUDView.isHidden.toggle()
            } else {
                ctrl.zoomIn()
            }
        }
        drawerButton.onClick = { [weak self] in self?.togglePromptDrawer() }
        downloadsButton.onClick = { [weak self] in self?.toggleDownloadsPopover() }
        sessionsButton.onClick = { [weak self] in self?.openSessionsPanel() }

        [sidebarToggleButton, backButton, forwardButton, reloadButton, homeButton, activeTabHeaderPill, zoomButton, drawerButton, downloadsButton, sessionsButton].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            headerView.addSubview($0)
        }

        // Seamless Left Sidebar
        sidebarView.wantsLayer = true
        sidebarView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(sidebarView)
        let sbWidth = sidebarView.widthAnchor.constraint(equalToConstant: 224)
        self.sidebarWidthConstraint = sbWidth

        sidebarDivider.isHidden = true
        sidebarDivider.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(sidebarDivider)

        pinnedGridStack.orientation = .vertical
        pinnedGridStack.alignment = .leading
        pinnedGridStack.spacing = 6
        pinnedGridStack.translatesAutoresizingMaskIntoConstraints = false
        sidebarView.addSubview(pinnedGridStack)

        tabStackView.orientation = .vertical
        tabStackView.alignment = .leading
        tabStackView.spacing = 3
        tabStackView.translatesAutoresizingMaskIntoConstraints = false

        tabHighlightView.wantsLayer = true
        tabHighlightView.layer?.cornerRadius = 8
        tabHighlightView.layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.92).cgColor
        tabHighlightView.layer?.borderWidth = 0.5
        tabHighlightView.layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.10).cgColor
        tabHighlightView.layer?.shadowColor = NSColor.black.cgColor
        tabHighlightView.layer?.shadowOpacity = 0.12
        tabHighlightView.layer?.shadowRadius = 4
        tabHighlightView.layer?.shadowOffset = CGSize(width: 0, height: -1)
        tabHighlightView.isHidden = true

        tabHighlightAccent.wantsLayer = true
        tabHighlightAccent.layer?.cornerRadius = 1.5
        tabHighlightAccent.frame = NSRect(x: 3, y: 7, width: 2.5, height: 16)
        tabHighlightAccent.autoresizingMask = [.height]
        tabHighlightView.addSubview(tabHighlightAccent)

        tabDocContainer.translatesAutoresizingMaskIntoConstraints = false
        tabDocContainer.addSubview(tabHighlightView)
        tabDocContainer.addSubview(tabStackView)

        let clipView = NSClipView()
        clipView.drawsBackground = false
        clipView.postsBoundsChangedNotifications = true
        clipView.documentView = tabDocContainer

        tabScrollView.contentView = clipView
        tabScrollView.drawsBackground = false
        tabScrollView.hasHorizontalScroller = false
        tabScrollView.hasVerticalScroller = false
        tabScrollView.borderType = .noBorder
        tabScrollView.translatesAutoresizingMaskIntoConstraints = false
        sidebarView.addSubview(tabScrollView)

        let sidebarFooterSep = NSView()
        sidebarFooterSep.wantsLayer = true
        sidebarFooterSep.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.45).cgColor
        sidebarFooterSep.translatesAutoresizingMaskIntoConstraints = false
        sidebarView.addSubview(sidebarFooterSep)

        newTabFooterBtn.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "New Tab")
        newTabFooterBtn.imagePosition = .imageLeading
        newTabFooterBtn.isBordered = false
        newTabFooterBtn.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        newTabFooterBtn.contentTintColor = .secondaryLabelColor
        newTabFooterBtn.target = self
        newTabFooterBtn.action = #selector(footerNewTabTapped)

        newCatFooterBtn.image = NSImage(systemSymbolName: "folder.badge.plus", accessibilityDescription: "New Category")
        newCatFooterBtn.isBordered = false
        newCatFooterBtn.contentTintColor = .secondaryLabelColor
        newCatFooterBtn.toolTip = "New Category (⌘⇧N)"
        newCatFooterBtn.target = self
        newCatFooterBtn.action = #selector(footerNewCategoryTapped)

        let sidebarFooter = NSStackView(views: [newTabFooterBtn, NSView(), newCatFooterBtn])
        sidebarFooter.orientation = .horizontal
        sidebarFooter.alignment = .centerY
        sidebarFooter.translatesAutoresizingMaskIntoConstraints = false
        sidebarView.addSubview(sidebarFooter)

        dividerView.wantsLayer = true
        dividerView.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.55).cgColor
        dividerView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(dividerView)

        progressBarView.wantsLayer = true
        progressBarView.isHidden = true
        progressBarView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(progressBarView)

        let accent = NSColor.controlAccentColor
        progressLayer.colors = [
            accent.withAlphaComponent(0.65).cgColor,
            accent.cgColor,
            NSColor.white.withAlphaComponent(0.95).cgColor
        ]
        progressLayer.locations = [0.0, 0.85, 1.0]
        progressLayer.startPoint = CGPoint(x: 0, y: 0.5)
        progressLayer.endPoint = CGPoint(x: 1, y: 0.5)
        progressLayer.shadowColor = accent.cgColor
        progressLayer.shadowOpacity = 0.75
        progressLayer.shadowRadius = 4
        progressLayer.shadowOffset = .zero
        progressLayer.anchorPoint = CGPoint(x: 0, y: 0)
        progressLayer.frame = CGRect(x: 0, y: 0, width: 0, height: 2.5)
        progressBarView.layer?.addSublayer(progressLayer)

        backgroundGmailHost.wantsLayer = true
        backgroundGmailHost.alphaValue = 0.001
        backgroundGmailHost.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(backgroundGmailHost)

        contentContainer.wantsLayer = true
        contentContainer.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        contentContainer.layer?.cornerRadius = 10
        contentContainer.layer?.masksToBounds = true
        contentContainer.layer?.borderWidth = 0.5
        contentContainer.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.45).cgColor
        contentContainer.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(contentContainer)

        promptDrawerView.onClose = { [weak self] in
            self?.setPromptDrawer(open: false)
        }
        promptDrawerView.isHidden = true
        promptDrawerView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(promptDrawerView)
        let drawerWidth = promptDrawerView.widthAnchor.constraint(equalToConstant: 0)
        self.promptDrawerWidthConstraint = drawerWidth

        emptyStateView.onCreateTab = { [weak self] in
            _ = self?.store.createTab()
        }
        emptyStateView.translatesAutoresizingMaskIntoConstraints = false

        statusCapsuleView.onRefreshIP = { [weak self] in
            self?.store.activeController?.refreshIPStatus()
        }
        statusCapsuleView.onToggleProxy = { [weak self] in
            self?.handleToggleProxyCurrent()
        }
        statusCapsuleView.onPreviousProxy = { [weak self] in
            self?.handlePreviousProxyCurrent()
        }
        statusCapsuleView.onNextProxy = { [weak self] in
            self?.handleNextProxyCurrent()
        }
        statusCapsuleView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(statusCapsuleView)

        otpBannerView.onPaste = { [weak self] otp in
            self?.store.activeController?.autofillOTP(otp)
        }
        otpBannerView.onDismiss = { [weak self] in
            self?.store.dismissMetaOTP()
        }
        otpBannerView.isHidden = true
        otpBannerView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(otpBannerView)

        pageLoadingPill.isHidden = true
        pageLoadingPill.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(pageLoadingPill)

        panOverlayView.isHidden = true
        panOverlayView.onDragDelta = { [weak self] dx, dy in
            self?.store.activeController?.shiftZoom(dx: dx, dy: dy)
        }
        panOverlayView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(panOverlayView)

        zoomHUDView.isHidden = true
        zoomHUDView.onZoomIn = { [weak self] in self?.store.activeController?.zoomIn() }
        zoomHUDView.onZoomOut = { [weak self] in self?.store.activeController?.zoomOut() }
        zoomHUDView.onReset = { [weak self] in
            self?.panOverlayView.isHidden = true
            self?.zoomHUDView.setPanMode(false)
            self?.store.activeController?.resetZoom()
        }
        zoomHUDView.onShift = { [weak self] dx, dy in
            self?.store.activeController?.shiftZoom(dx: dx, dy: dy)
        }
        zoomHUDView.onTogglePanDrag = { [weak self] enabled in
            self?.panOverlayView.isHidden = !enabled
        }
        zoomHUDView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(zoomHUDView)

        applyTheme(store.appTheme)

        NSLayoutConstraint.activate([
            shellBackdrop.topAnchor.constraint(equalTo: root.topAnchor),
            shellBackdrop.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            shellBackdrop.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            shellBackdrop.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            sidebarView.topAnchor.constraint(equalTo: root.topAnchor),
            sidebarView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            sidebarView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            sbWidth,

            headerView.topAnchor.constraint(equalTo: root.topAnchor),
            headerView.leadingAnchor.constraint(equalTo: sidebarView.trailingAnchor),
            headerView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            headerView.heightAnchor.constraint(equalToConstant: 40),

            sidebarToggleButton.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: 8),
            sidebarToggleButton.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            backButton.leadingAnchor.constraint(equalTo: sidebarToggleButton.trailingAnchor, constant: 4),
            backButton.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            forwardButton.leadingAnchor.constraint(equalTo: backButton.trailingAnchor, constant: 2),
            forwardButton.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            reloadButton.leadingAnchor.constraint(equalTo: forwardButton.trailingAnchor, constant: 2),
            reloadButton.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            homeButton.leadingAnchor.constraint(equalTo: reloadButton.trailingAnchor, constant: 2),
            homeButton.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            activeTabHeaderPill.centerXAnchor.constraint(equalTo: headerView.centerXAnchor),
            activeTabHeaderPill.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            activeTabHeaderPill.leadingAnchor.constraint(greaterThanOrEqualTo: homeButton.trailingAnchor, constant: 12),
            activeTabHeaderPill.trailingAnchor.constraint(lessThanOrEqualTo: zoomButton.leadingAnchor, constant: -12),

            zoomButton.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            drawerButton.leadingAnchor.constraint(equalTo: zoomButton.trailingAnchor, constant: 2),
            drawerButton.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            downloadsButton.leadingAnchor.constraint(equalTo: drawerButton.trailingAnchor, constant: 2),
            downloadsButton.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            sessionsButton.leadingAnchor.constraint(equalTo: downloadsButton.trailingAnchor, constant: 2),
            sessionsButton.trailingAnchor.constraint(equalTo: headerView.trailingAnchor, constant: -10),
            sessionsButton.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            pinnedGridStack.topAnchor.constraint(equalTo: sidebarView.topAnchor, constant: 38),
            pinnedGridStack.leadingAnchor.constraint(equalTo: sidebarView.leadingAnchor, constant: 10),
            pinnedGridStack.trailingAnchor.constraint(equalTo: sidebarView.trailingAnchor, constant: -10),

            tabScrollView.topAnchor.constraint(equalTo: pinnedGridStack.bottomAnchor, constant: 6),
            tabScrollView.leadingAnchor.constraint(equalTo: sidebarView.leadingAnchor, constant: 8),
            tabScrollView.trailingAnchor.constraint(equalTo: sidebarView.trailingAnchor, constant: -8),
            tabScrollView.bottomAnchor.constraint(equalTo: sidebarFooterSep.topAnchor, constant: -6),

            sidebarFooterSep.leadingAnchor.constraint(equalTo: sidebarView.leadingAnchor),
            sidebarFooterSep.trailingAnchor.constraint(equalTo: sidebarView.trailingAnchor),
            sidebarFooterSep.bottomAnchor.constraint(equalTo: sidebarFooter.topAnchor, constant: -6),
            sidebarFooterSep.heightAnchor.constraint(equalToConstant: 1),

            sidebarFooter.leadingAnchor.constraint(equalTo: sidebarView.leadingAnchor, constant: 10),
            sidebarFooter.trailingAnchor.constraint(equalTo: sidebarView.trailingAnchor, constant: -10),
            sidebarFooter.bottomAnchor.constraint(equalTo: sidebarView.bottomAnchor, constant: -10),

            tabDocContainer.topAnchor.constraint(equalTo: clipView.topAnchor),
            tabDocContainer.leadingAnchor.constraint(equalTo: clipView.leadingAnchor),
            tabDocContainer.trailingAnchor.constraint(equalTo: clipView.trailingAnchor),
            tabDocContainer.widthAnchor.constraint(equalTo: tabScrollView.widthAnchor),

            tabStackView.topAnchor.constraint(equalTo: tabDocContainer.topAnchor),
            tabStackView.bottomAnchor.constraint(equalTo: tabDocContainer.bottomAnchor),
            tabStackView.leadingAnchor.constraint(equalTo: tabDocContainer.leadingAnchor),
            tabStackView.trailingAnchor.constraint(equalTo: tabDocContainer.trailingAnchor),

            sidebarDivider.topAnchor.constraint(equalTo: root.topAnchor),
            sidebarDivider.leadingAnchor.constraint(equalTo: sidebarView.trailingAnchor),
            sidebarDivider.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            sidebarDivider.widthAnchor.constraint(equalToConstant: 0),

            dividerView.topAnchor.constraint(equalTo: headerView.bottomAnchor),
            dividerView.leadingAnchor.constraint(equalTo: sidebarView.trailingAnchor),
            dividerView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            dividerView.heightAnchor.constraint(equalToConstant: 0),

            progressBarView.topAnchor.constraint(equalTo: headerView.bottomAnchor),
            progressBarView.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
            progressBarView.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
            progressBarView.heightAnchor.constraint(equalToConstant: 2.5),

            backgroundGmailHost.topAnchor.constraint(equalTo: headerView.bottomAnchor, constant: 2),
            backgroundGmailHost.leadingAnchor.constraint(equalTo: sidebarView.trailingAnchor, constant: 4),
            backgroundGmailHost.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -6),
            backgroundGmailHost.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -6),

            contentContainer.topAnchor.constraint(equalTo: headerView.bottomAnchor, constant: 2),
            contentContainer.leadingAnchor.constraint(equalTo: sidebarView.trailingAnchor, constant: 4),
            contentContainer.trailingAnchor.constraint(equalTo: promptDrawerView.leadingAnchor, constant: -6),
            contentContainer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -6),

            promptDrawerView.topAnchor.constraint(equalTo: headerView.bottomAnchor, constant: 2),
            promptDrawerView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            promptDrawerView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            drawerWidth,

            statusCapsuleView.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor, constant: -12),
            statusCapsuleView.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor, constant: -10),

            otpBannerView.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor, constant: -12),
            otpBannerView.bottomAnchor.constraint(equalTo: statusCapsuleView.topAnchor, constant: -6),

            pageLoadingPill.centerXAnchor.constraint(equalTo: contentContainer.centerXAnchor),
            pageLoadingPill.topAnchor.constraint(equalTo: contentContainer.topAnchor, constant: 12),

            panOverlayView.topAnchor.constraint(equalTo: contentContainer.topAnchor),
            panOverlayView.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),
            panOverlayView.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
            panOverlayView.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),

            zoomHUDView.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor, constant: 12),
            zoomHUDView.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor, constant: -10)
        ])
    }

    private func bindStore() {
        store.$tabs
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.rebuildTabPills()
            }
            .store(in: &storeCancellables)

        DownloadManager.shared.$activeDownloadProgress
            .receive(on: DispatchQueue.main)
            .sink { [weak self] progress in
                self?.downloadsButton.setCircularProgress(progress)
            }
            .store(in: &storeCancellables)

        store.$categories
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.rebuildTabPills(animated: true)
            }
            .store(in: &storeCancellables)

        store.$selectedTabID
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.refreshAll()
            }
            .store(in: &storeCancellables)

        store.$latestMetaOTP
            .receive(on: DispatchQueue.main)
            .sink { [weak self] otp in
                self?.otpBannerView.update(otp: otp)
            }
            .store(in: &storeCancellables)

        store.$appTheme
            .receive(on: DispatchQueue.main)
            .sink { [weak self] theme in
                self?.applyTheme(theme)
            }
            .store(in: &storeCancellables)

        NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: tabScrollView.contentView,
            queue: .main
        ) { _ in
            Task { @MainActor in
                TabPillView.hideSharedHoverPreview()
            }
        }
        NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: window,
            queue: .main
        ) { _ in
            Task { @MainActor in
                TabPillView.hideSharedHoverPreview()
            }
        }
    }

    private func refreshAll() {
        rebuildTabPills()
        updateActiveWebView()
        bindActiveController()
    }

    private var selectedTabPillView: TabPillView?
    private var pillViewsByID: [UUID: TabPillView] = [:]

    private func currentTabRenderSignature() -> String {
        let tabParts = store.tabs.map {
            "\($0.id.uuidString)|\($0.displayName)|\($0.colorIndex)|\($0.isPinned)|\($0.categoryID?.uuidString ?? "")|\($0.hoverLabel ?? "")|\($0.locationPreset.rawValue)|\($0.isProxyEnabled)|\($0.isFingerprintShieldEnabled)"
        }.joined(separator: ";")
        let catParts = store.categories.map {
            "\($0.id.uuidString)|\($0.name)|\($0.color.rawValue)|\($0.isCollapsed)"
        }.joined(separator: ";")
        return "\(tabParts)#\(catParts)#\(isSidebarOpen)"
    }

    private func updateActiveTabHeaderPill() {
        if let tab = store.selectedTab {
            activeTabHeaderPill.isHidden = false
            activeTabHeaderPill.update(
                tab: tab,
                dotColor: store.displayColor(for: tab),
                host: store.activeController?.currentURL?.host
            )
        } else {
            activeTabHeaderPill.isHidden = true
        }
    }

    private func rebuildTabPills(animated: Bool = false, force: Bool = false) {
        let proxyOn = store.selectedTab?.isProxyEnabled ?? false
        let scanning = store.activeController?.proxyScanMessage != nil
        statusCapsuleView.update(
            status: store.activeController?.ipStatus,
            isChecking: store.activeController?.isCheckingIP ?? false,
            scanMessage: store.activeController?.proxyScanMessage,
            isProxyEnabled: proxyOn,
            isScanning: scanning
        )
        updateActiveTabHeaderPill()

        let sig = currentTabRenderSignature()
        if !force && sig == lastTabRenderSignature {
            updateTabSelectionInPlace()
            return
        }
        lastTabRenderSignature = sig

        TabPillView.hideSharedHoverPreview()
        selectedTabPillView = nil
        pillViewsByID.removeAll()

        if animated {
            let transition = CATransition()
            transition.type = .fade
            transition.duration = 0.16
            transition.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            tabStackView.wantsLayer = true
            tabStackView.layer?.add(transition, forKey: "tabBarFade")
        }

        pinnedGridStack.arrangedSubviews.forEach {
            pinnedGridStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        tabStackView.arrangedSubviews.forEach {
            tabStackView.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }

        if !isSidebarOpen {
            // Collapsed 58pt Icon Rail: show all tabs as scrollable circular logos
            pinnedGridStack.isHidden = true
            tabStackView.alignment = .centerX
            tabStackView.spacing = 8
            for tab in store.pinnedTabs {
                tabStackView.addArrangedSubview(makeTabPill(for: tab, isCompactPinned: false, isCircleRail: true))
            }
            if !store.pinnedTabs.isEmpty && (!store.categories.isEmpty || !store.uncategorizedTabs.isEmpty) {
                let sep = NSBox()
                sep.boxType = .separator
                sep.translatesAutoresizingMaskIntoConstraints = false
                tabStackView.addArrangedSubview(sep)
                sep.widthAnchor.constraint(equalToConstant: 26).isActive = true
            }
            for cat in store.categories {
                for tab in store.tabs(inCategory: cat.id) {
                    tabStackView.addArrangedSubview(makeTabPill(for: tab, isCompactPinned: false, isCircleRail: true))
                }
            }
            for tab in store.uncategorizedTabs {
                tabStackView.addArrangedSubview(makeTabPill(for: tab, isCompactPinned: false, isCircleRail: true))
            }
            scrollSelectedTabIntoView()
            updateTabHighlightFrame(animated: false)
            return
        }

        tabStackView.alignment = .leading
        tabStackView.spacing = 4

        // 1. Pinned Favorites 2-Column Grid
        let pinned = store.pinnedTabs
        pinnedGridStack.isHidden = pinned.isEmpty
        if !pinned.isEmpty {
            var idx = 0
            while idx < pinned.count {
                let row = NSStackView()
                row.orientation = .horizontal
                row.distribution = .fillEqually
                row.spacing = 6
                row.translatesAutoresizingMaskIntoConstraints = false
                row.addArrangedSubview(makeTabPill(for: pinned[idx], isCompactPinned: true))
                if idx + 1 < pinned.count {
                    row.addArrangedSubview(makeTabPill(for: pinned[idx + 1], isCompactPinned: true))
                } else {
                    let spacer = NSView()
                    row.addArrangedSubview(spacer)
                }
                pinnedGridStack.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: pinnedGridStack.widthAnchor).isActive = true
                idx += 2
            }
            let sep = NSBox()
            sep.boxType = .separator
            sep.translatesAutoresizingMaskIntoConstraints = false
            pinnedGridStack.addArrangedSubview(sep)
            sep.widthAnchor.constraint(equalTo: pinnedGridStack.widthAnchor).isActive = true
        }

        // 2. Categories (vertical collapsible tinted groups)
        for category in store.categories {
            let catTabs = store.tabs(inCategory: category.id)

            let groupContainer = CategoryGroupContainer(color: category.color.nsColor, isCollapsed: category.isCollapsed)
            let groupStack = groupContainer.stackView

            let catPill = CategoryPillView(
                category: category,
                tabCount: catTabs.count,
                onToggleCollapse: { [weak self] in
                    self?.store.toggleCategoryCollapsed(id: category.id)
                },
                onNewTabInCategory: { [weak self] in
                    self?.promptNewTab(inCategory: category.id)
                },
                onRename: { [weak self] in
                    self?.promptRenameCategory(category: category)
                },
                onChangeColor: { [weak self] newColor in
                    self?.store.setCategoryColor(id: category.id, color: newColor)
                },
                onDelete: { [weak self] in
                    self?.promptDeleteCategory(category: category, tabCount: catTabs.count)
                },
                onDropTab: { [weak self] draggedID in
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                    self?.store.dropTab(draggedID: draggedID, ontoCategory: category.id)
                },
                onDropReorderCategory: { [weak self] draggedCatID, insertAfter in
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                    self?.store.reorderCategory(draggedID: draggedCatID, targetID: category.id, insertAfter: insertAfter)
                }
            )
            groupStack.addArrangedSubview(catPill)
            catPill.widthAnchor.constraint(equalTo: groupStack.widthAnchor).isActive = true

            if !category.isCollapsed {
                for tab in catTabs {
                    let pill = makeTabPill(for: tab, isCompactPinned: false)
                    groupStack.addArrangedSubview(pill)
                    pill.widthAnchor.constraint(equalTo: groupStack.widthAnchor).isActive = true
                }
            }

            tabStackView.addArrangedSubview(groupContainer)
            groupContainer.widthAnchor.constraint(equalTo: tabStackView.widthAnchor).isActive = true
        }

        // 3. Uncategorized Tabs
        let uncategorized = store.uncategorizedTabs
        if !uncategorized.isEmpty && !store.categories.isEmpty {
            let header = NSTextField(labelWithString: "TABS")
            header.font = NSFont.systemFont(ofSize: 10, weight: .semibold)
            header.textColor = .tertiaryLabelColor
            tabStackView.addArrangedSubview(header)
        }
        for tab in uncategorized {
            let pill = makeTabPill(for: tab, isCompactPinned: false)
            tabStackView.addArrangedSubview(pill)
            pill.widthAnchor.constraint(equalTo: tabStackView.widthAnchor).isActive = true
        }

        scrollSelectedTabIntoView()
        updateTabHighlightFrame(animated: false)
    }

    private func updateTabHighlightFrame(animated: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            guard let pill = self.selectedTabPillView, !pill.isCompactPinned, !pill.isCircleRail, pill.superview != nil else {
                self.tabHighlightView.isHidden = true
                return
            }
            self.tabDocContainer.layoutSubtreeIfNeeded()
            let target = self.tabDocContainer.convert(pill.bounds, from: pill)
            guard target.width > 0, target.height > 0 else { return }
            if let tab = self.store.selectedTab {
                let c = self.store.displayColor(for: tab)
                self.tabHighlightAccent.layer?.backgroundColor = c.cgColor
                self.tabHighlightView.layer?.backgroundColor = c.withAlphaComponent(0.11).cgColor
                self.tabHighlightView.layer?.borderColor = c.withAlphaComponent(0.28).cgColor
            }
            if self.tabHighlightView.isHidden || !animated {
                self.tabHighlightView.isHidden = false
                self.tabHighlightView.frame = target
            } else {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.22
                    ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                    ctx.allowsImplicitAnimation = true
                    self.tabHighlightView.animator().frame = target
                }
            }
        }
    }

    private func scrollSelectedTabIntoView() {
        guard let pill = selectedTabPillView, !pill.isCompactPinned else { return }
        DispatchQueue.main.async { [weak self, weak pill] in
            guard let self, let pill, pill.superview != nil else { return }
            let rectInDoc = self.tabStackView.convert(pill.bounds, from: pill)
            let padded = rectInDoc.insetBy(dx: 0, dy: -16)
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                self.tabScrollView.contentView.animator().scrollToVisible(padded)
            }
        }
    }

    private func makeThinSeparator() -> NSView {
        let v = NSView()
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.6).cgColor
        v.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            v.widthAnchor.constraint(equalToConstant: 1),
            v.heightAnchor.constraint(equalToConstant: 16)
        ])
        return v
    }

    private func makeTabPill(for tab: TabSession, isCompactPinned: Bool = false, isCircleRail: Bool = false) -> TabPillView {
        let isSelected = (tab.id == store.selectedTabID)
        let warmCtrl = store.existingController(for: tab.id)
        let pill = TabPillView(
            tab: tab,
            dotColor: store.displayColor(for: tab),
            categories: store.categories,
            isSelected: isSelected,
            isCompactPinned: isCompactPinned,
            isCircleRail: isCircleRail,
            isHibernated: warmCtrl == nil,
            isLoading: warmCtrl?.isLoading ?? false,
            onSelect: { [weak self] in
                self?.store.selectTab(id: tab.id)
            },
            onTogglePin: { [weak self] in
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                self?.store.togglePin(tabID: tab.id)
            },
            onMoveToCategory: { [weak self] categoryID in
                self?.store.moveTab(tabID: tab.id, toCategory: categoryID)
            },
            onQuickRename: { [weak self] newName in
                self?.store.renameTab(id: tab.id, newName: newName, hoverLabel: tab.hoverLabel)
            },
            onEditLabel: { [weak self] in
                self?.promptEditLabel(tab: tab)
            },
            onRename: { [weak self] in
                self?.promptRename(tab: tab)
            },
            onEditLocation: { [weak self] in
                self?.promptEditLocation(tab: tab)
            },
            onToggleProxy: { [weak self] in
                self?.handleToggleProxy(tabID: tab.id)
            },
            onToggleFingerprintShield: { [weak self] in
                self?.store.toggleFingerprintShield(for: tab.id)
            },
            onReload: { [weak self] in
                self?.store.controller(for: tab.id)?.reloadOrStop()
            },
            onGoHome: { [weak self] in
                self?.store.controller(for: tab.id)?.navigateHome()
            },
            onDelete: { [weak self] in
                self?.promptDelete(tab: tab)
            },
            onDropReorder: { [weak self] draggedID, insertAfter in
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                self?.store.reorderTab(draggedID: draggedID, targetID: tab.id, insertAfter: insertAfter)
            }
        )
        if isSelected {
            selectedTabPillView = pill
        }
        pillViewsByID[tab.id] = pill
        return pill
    }

    private func updateTabSelectionInPlace() {
        selectedTabPillView = nil
        for (id, pill) in pillViewsByID {
            let selected = (id == store.selectedTabID)
            pill.setSelected(selected)
            if selected {
                selectedTabPillView = pill
            }
        }
        scrollSelectedTabIntoView()
        updateTabHighlightFrame(animated: true)
    }

    private func updateActiveWebView() {
        guard let ctrl = store.activeController else {
            contentContainer.subviews.forEach { $0.isHidden = true }
            currentWebView = nil
            if emptyStateView.superview !== contentContainer {
                contentContainer.addSubview(emptyStateView)
                NSLayoutConstraint.activate([
                    emptyStateView.topAnchor.constraint(equalTo: contentContainer.topAnchor),
                    emptyStateView.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),
                    emptyStateView.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
                    emptyStateView.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor)
                ])
            }
            emptyStateView.isHidden = false
            syncBackgroundGmailViews(activeID: nil)
            return
        }

        emptyStateView.isHidden = true
        let webView = ctrl.webView

        // Keep warm WKWebViews mounted and toggle isHidden for 0ms flicker-free switching
        if webView.superview !== contentContainer {
            webView.removeFromSuperview()
            webView.translatesAutoresizingMaskIntoConstraints = false
            contentContainer.addSubview(webView)
            NSLayoutConstraint.activate([
                webView.topAnchor.constraint(equalTo: contentContainer.topAnchor),
                webView.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),
                webView.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
                webView.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor)
            ])
        }

        for subview in contentContainer.subviews where subview !== emptyStateView {
            subview.isHidden = (subview !== webView)
        }

        if currentWebView !== webView {
            if currentWebView != nil {
                let fade = CATransition()
                fade.type = .fade
                fade.duration = 0.13
                fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
                contentContainer.layer?.add(fade, forKey: "tabSwitchFade")
            }
            currentWebView = webView
            window?.makeFirstResponder(webView)
        }

        // Prune hibernated WebViews that are no longer in SessionStore
        let activeWarmViews = Set(store.tabs.compactMap { store.existingController(for: $0.id)?.webView })
        for subview in contentContainer.subviews {
            if let wv = subview as? WKWebView, !activeWarmViews.contains(wv) {
                wv.removeFromSuperview()
            }
        }

        syncBackgroundGmailViews(activeID: ctrl.tabID)
    }

    private func syncBackgroundGmailViews(activeID: UUID?) {
        let gmailViews = store.backgroundGmailWebViews(excluding: activeID)
        for view in backgroundGmailHost.subviews where !gmailViews.contains(where: { $0 === view }) {
            view.removeFromSuperview()
        }
        for wv in gmailViews {
            wv.isHidden = false
            if wv.superview !== backgroundGmailHost {
                wv.removeFromSuperview()
                wv.translatesAutoresizingMaskIntoConstraints = false
                backgroundGmailHost.addSubview(wv)
                NSLayoutConstraint.activate([
                    wv.topAnchor.constraint(equalTo: backgroundGmailHost.topAnchor),
                    wv.bottomAnchor.constraint(equalTo: backgroundGmailHost.bottomAnchor),
                    wv.leadingAnchor.constraint(equalTo: backgroundGmailHost.leadingAnchor),
                    wv.trailingAnchor.constraint(equalTo: backgroundGmailHost.trailingAnchor)
                ])
            }
        }
    }

    private func bindActiveController() {
        controllerCancellables.removeAll()

        guard let ctrl = store.activeController else {
            backButton.isEnabled = false
            forwardButton.isEnabled = false
            reloadButton.isEnabled = false
            homeButton.isEnabled = false
            progressBarView.isHidden = true
            statusCapsuleView.isHidden = true
            return
        }

        let proxyOn = store.selectedTab?.isProxyEnabled ?? false
        let scanning = ctrl.proxyScanMessage != nil
        reloadButton.isEnabled = true
        homeButton.isEnabled = true
        statusCapsuleView.isHidden = false
        statusCapsuleView.update(
            status: ctrl.ipStatus,
            isChecking: ctrl.isCheckingIP,
            scanMessage: ctrl.proxyScanMessage,
            isProxyEnabled: proxyOn,
            isScanning: scanning
        )

        ctrl.$ipStatus
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                let on = self?.store.selectedTab?.isProxyEnabled ?? false
                self?.statusCapsuleView.update(
                    status: status,
                    isChecking: ctrl.isCheckingIP,
                    scanMessage: ctrl.proxyScanMessage,
                    isProxyEnabled: on,
                    isScanning: ctrl.proxyScanMessage != nil
                )
            }
            .store(in: &controllerCancellables)

        ctrl.$isCheckingIP
            .receive(on: DispatchQueue.main)
            .sink { [weak self] checking in
                let on = self?.store.selectedTab?.isProxyEnabled ?? false
                self?.statusCapsuleView.update(
                    status: ctrl.ipStatus,
                    isChecking: checking,
                    scanMessage: ctrl.proxyScanMessage,
                    isProxyEnabled: on,
                    isScanning: ctrl.proxyScanMessage != nil
                )
            }
            .store(in: &controllerCancellables)

        ctrl.$proxyScanMessage
            .receive(on: DispatchQueue.main)
            .sink { [weak self] msg in
                let on = self?.store.selectedTab?.isProxyEnabled ?? false
                self?.statusCapsuleView.update(
                    status: ctrl.ipStatus,
                    isChecking: ctrl.isCheckingIP,
                    scanMessage: msg,
                    isProxyEnabled: on,
                    isScanning: msg != nil
                )
            }
            .store(in: &controllerCancellables)

        ctrl.$canGoBack
            .receive(on: DispatchQueue.main)
            .sink { [weak self] canBack in
                self?.backButton.isEnabled = canBack
            }
            .store(in: &controllerCancellables)

        ctrl.$canGoForward
            .receive(on: DispatchQueue.main)
            .sink { [weak self] canFwd in
                self?.forwardButton.isEnabled = canFwd
            }
            .store(in: &controllerCancellables)

        ctrl.$isLoading
            .receive(on: DispatchQueue.main)
            .sink { [weak self] loading in
                guard let self else { return }
                self.reloadButton.setSymbol(loading ? "xmark" : "arrow.clockwise")
                self.reloadButton.toolTip = loading ? "Stop" : "Reload (⌘R)"
                self.updateProgress(isLoading: loading, progress: ctrl.estimatedProgress)
                self.pageLoadingPill.update(isLoading: loading, progress: ctrl.estimatedProgress, host: ctrl.currentURL?.host)
                self.selectedTabPillView?.setLoading(loading)
            }
            .store(in: &controllerCancellables)

        ctrl.$estimatedProgress
            .receive(on: DispatchQueue.main)
            .sink { [weak self] progress in
                self?.updateProgress(isLoading: ctrl.isLoading, progress: progress)
                self?.pageLoadingPill.update(isLoading: ctrl.isLoading, progress: progress, host: ctrl.currentURL?.host)
            }
            .store(in: &controllerCancellables)

        ctrl.$currentURL
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.updateActiveTabHeaderPill()
            }
            .store(in: &controllerCancellables)

        ctrl.$zoomScale
            .receive(on: DispatchQueue.main)
            .sink { [weak self] scale in
                guard let self else { return }
                self.zoomHUDView.update(scale: scale)
                if scale <= 1.02 {
                    self.panOverlayView.isHidden = true
                    self.zoomHUDView.setPanMode(false)
                }
            }
            .store(in: &controllerCancellables)
    }

    private func updateProgress(isLoading: Bool, progress: Double) {
        guard let rootWidth = window?.contentView?.bounds.width else { return }
        if isLoading && progress < 1.0 {
            if progressBarView.isHidden {
                progressBarView.isHidden = false
                progressBarView.alphaValue = 1.0
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                progressLayer.frame = CGRect(x: 0, y: 0, width: 12, height: 2)
                CATransaction.commit()
            }
            let targetWidth = max(16, rootWidth * CGFloat(progress))
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.18)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
            progressLayer.frame = CGRect(x: 0, y: 0, width: targetWidth, height: 2)
            CATransaction.commit()
        } else if !progressBarView.isHidden {
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.14)
            progressLayer.frame = CGRect(x: 0, y: 0, width: rootWidth, height: 2)
            CATransaction.commit()

            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.25
                progressBarView.animator().alphaValue = 0.0
            }, completionHandler: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if self.progressBarView.alphaValue == 0.0 {
                        self.progressBarView.isHidden = true
                        CATransaction.begin()
                        CATransaction.setDisableActions(true)
                        self.progressLayer.frame = CGRect(x: 0, y: 0, width: 0, height: 2)
                        CATransaction.commit()
                        self.progressBarView.alphaValue = 1.0
                    }
                }
            })
        }
    }

    private func handleToggleProxyCurrent() {
        guard let tab = store.selectedTab else { return }
        handleToggleProxy(tabID: tab.id)
    }

    private func handlePreviousProxyCurrent() {
        guard let tab = store.selectedTab else { return }
        if !store.switchToPreviousProxy(for: tab.id) {
            handleToggleProxy(tabID: tab.id)
        }
    }

    private func handleNextProxyCurrent() {
        guard let tab = store.selectedTab else { return }
        if !store.switchToNextProxy(for: tab.id) {
            handleToggleProxy(tabID: tab.id)
        }
    }

    private func handleToggleProxy(tabID: UUID) {
        if !store.toggleProxy(for: tabID) {
            guard let window else { return }
            let alert = NSAlert()
            alert.messageText = "No Proxies Imported"
            alert.informativeText = "Import or paste a proxy list in Sessions & Downloads first, then click Proxy: Off to auto-connect to the first working proxy."
            alert.addButton(withTitle: "Import Proxies…")
            alert.addButton(withTitle: "Cancel")
            alert.beginSheetModal(for: window) { [weak self] response in
                if response == .alertFirstButtonReturn {
                    self?.openSessionsPanel()
                }
            }
        }
    }

    func openSessionsPanel() {
        if sessionsSheetController == nil {
            sessionsSheetController = SessionsSheetController(store: store)
        }
        guard let sheetWindow = sessionsSheetController?.window, let parentWindow = window else { return }
        if sheetWindow.isVisible { return }
        parentWindow.beginSheet(sheetWindow)
    }

    func openTunnelManager() {
        if tunnelManagerController == nil {
            tunnelManagerController = TunnelManagerSheetController(store: store)
        }
        guard let sheetWindow = tunnelManagerController?.window, let parentWindow = window else { return }
        if sheetWindow.isVisible { return }
        parentWindow.beginSheet(sheetWindow)
    }

    func togglePromptDrawer() {
        setPromptDrawer(open: !isPromptDrawerOpen)
    }

    func toggleSidebar() {
        TabPillView.hideSharedHoverPreview()
        isSidebarOpen.toggle()
        let open = isSidebarOpen
        newTabFooterBtn.title = open ? " New Tab" : ""
        newCatFooterBtn.isHidden = !open
        rebuildTabPills(animated: true, force: true)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.24
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
            ctx.allowsImplicitAnimation = true
            sidebarWidthConstraint?.animator().constant = open ? 224 : 56
            window?.contentView?.layoutSubtreeIfNeeded()
        }
    }

    private func applyTheme(_ theme: AppTheme) {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.25
            ctx.allowsImplicitAnimation = true
            shellBackdrop.layer?.backgroundColor = theme.shellBackground.cgColor
            sidebarView.layer?.backgroundColor = theme.sidebarBackground.cgColor
            contentContainer.layer?.borderColor = theme.cardBorderColor.cgColor
            progressLayer.colors = [
                theme.accentColor.withAlphaComponent(0.65).cgColor,
                theme.accentColor.cgColor,
                NSColor.white.withAlphaComponent(0.95).cgColor
            ]
            progressLayer.shadowColor = theme.accentColor.cgColor
        }
    }

    @objc private func footerNewTabTapped() {
        let catID = store.selectedTab?.isPinned == false ? store.selectedTab?.categoryID : nil
        promptNewTab(inCategory: catID)
    }

    @objc private func footerNewCategoryTapped() {
        promptNewCategory()
    }

    func toggleDownloadsPopover() {
        if let popover = downloadsPopover, popover.isShown {
            popover.performClose(nil)
            return
        }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.contentViewController = DownloadsPopoverController()
        self.downloadsPopover = popover
        popover.show(relativeTo: downloadsButton.bounds, of: downloadsButton, preferredEdge: .minY)
    }

    private func setPromptDrawer(open: Bool) {
        guard isPromptDrawerOpen != open else { return }
        isPromptDrawerOpen = open
        if open {
            promptDrawerView.isHidden = false
            promptDrawerView.alphaValue = 0.0
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.24
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
            ctx.allowsImplicitAnimation = true
            promptDrawerWidthConstraint?.animator().constant = open ? 290 : 0
            promptDrawerView.animator().alphaValue = open ? 1.0 : 0.0
            window?.contentView?.layoutSubtreeIfNeeded()
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if !self.isPromptDrawerOpen {
                    self.promptDrawerView.isHidden = true
                }
            }
        })
    }

    func triggerToggleProxyForCurrentTab() {
        handleToggleProxyCurrent()
    }

    func triggerNextProxyForCurrentTab() {
        handleNextProxyCurrent()
    }

    func renameCurrentTab() {
        guard let tab = store.selectedTab else { return }
        promptRename(tab: tab)
    }

    func promptNewTab(inCategory categoryID: UUID? = nil) {
        let alert = NSAlert()
        alert.messageText = "New Tab"
        alert.informativeText = "Name your tab, pick a color, and set the starting URL and browser location."

        let defaultColorIndex = store.tabs.count % CategoryColor.allCases.count
        let editor = LocationEditorView(
            showNameColorAndURL: true,
            initialColorIndex: defaultColorIndex,
            initialURLString: TabSession.defaultURLString,
            initialPreset: .newYork
        )
        alert.accessoryView = editor
        alert.addButton(withTitle: "Create Tab")
        alert.addButton(withTitle: "Cancel")

        if let window {
            alert.beginSheetModal(for: window) { [weak self] response in
                if response == .alertFirstButtonReturn {
                    _ = self?.store.createTab(
                        inCategory: categoryID,
                        customName: editor.enteredName,
                        colorIndex: editor.selectedColorIndex,
                        urlString: editor.enteredURL,
                        locationPreset: editor.selectedPreset
                    )
                }
            }
            window.makeFirstResponder(editor.nameField)
        }
    }

    func promptEditLocation(tab: TabSession) {
        let alert = NSAlert()
        alert.messageText = "Browser Location for \"\(tab.displayName)\""
        alert.informativeText = "Choose Browser Location & Timezone for this tab. Use Proxy: Off/On at the bottom-right to toggle proxy."

        let editor = LocationEditorView(
            showNameColorAndURL: false,
            initialColorIndex: tab.colorIndex,
            initialURLString: tab.urlString,
            initialPreset: tab.locationPreset
        )
        alert.accessoryView = editor
        alert.addButton(withTitle: "Apply & Reload")
        alert.addButton(withTitle: "Cancel")

        if let window {
            alert.beginSheetModal(for: window) { [weak self] response in
                if response == .alertFirstButtonReturn {
                    self?.store.updateTabLocation(
                        id: tab.id,
                        preset: editor.selectedPreset,
                        proxy: tab.proxyConfig
                    )
                }
            }
        }
    }

    func deleteCurrentTab() {
        guard let tab = store.selectedTab else { return }
        promptDelete(tab: tab)
    }

    func promptNewCategory() {
        let alert = NSAlert()
        alert.messageText = "New Category"
        alert.informativeText = "Organize your Muse AI accounts into a collapsible color-coded category."

        let accessory = CategoryEditorView(initialName: "", initialColor: CategoryColor.color(forIndex: store.categories.count))
        alert.accessoryView = accessory
        alert.addButton(withTitle: "Create")
        alert.addButton(withTitle: "Cancel")

        if let window {
            alert.beginSheetModal(for: window) { [weak self] response in
                if response == .alertFirstButtonReturn {
                    self?.store.createCategory(name: accessory.nameText, color: accessory.selectedColor)
                }
            }
            window.makeFirstResponder(accessory.nameField)
        }
    }

    func promptRenameCategory(category: TabCategory) {
        let alert = NSAlert()
        alert.messageText = "Rename Category"
        alert.informativeText = "Update category name and color."

        let accessory = CategoryEditorView(initialName: category.name, initialColor: category.color)
        alert.accessoryView = accessory
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")

        if let window {
            alert.beginSheetModal(for: window) { [weak self] response in
                if response == .alertFirstButtonReturn {
                    self?.store.renameCategory(id: category.id, newName: accessory.nameText)
                    self?.store.setCategoryColor(id: category.id, color: accessory.selectedColor)
                }
            }
            window.makeFirstResponder(accessory.nameField)
        }
    }

    func promptDeleteCategory(category: TabCategory, tabCount: Int) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Delete Category \"\(category.name)\"?"
        if tabCount > 0 {
            alert.informativeText = "This category contains \(tabCount) tab(s). You can keep the tabs (moving them out of the category) or delete them along with their browser sessions."
            alert.addButton(withTitle: "Delete Category Only")
            alert.addButton(withTitle: "Delete Category & Tabs")
            alert.addButton(withTitle: "Cancel")
            if alert.buttons.count > 1 {
                alert.buttons[1].hasDestructiveAction = true
            }
        } else {
            alert.informativeText = "This empty category will be removed."
            alert.addButton(withTitle: "Delete")
            alert.addButton(withTitle: "Cancel")
            alert.buttons.first?.hasDestructiveAction = true
        }

        if let window {
            alert.beginSheetModal(for: window) { [weak self] response in
                if tabCount > 0 {
                    if response == .alertFirstButtonReturn {
                        self?.store.deleteCategory(id: category.id, deleteTabs: false)
                    } else if response == .alertSecondButtonReturn {
                        self?.store.deleteCategory(id: category.id, deleteTabs: true)
                    }
                } else if response == .alertFirstButtonReturn {
                    self?.store.deleteCategory(id: category.id, deleteTabs: false)
                }
            }
        }
    }

    func promptEditLabel(tab: TabSession) {
        let alert = NSAlert()
        alert.messageText = "Edit Hover Label"
        alert.informativeText = "Set the label shown when hovering over \"\(tab.displayName)\"."

        let labelInput = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        labelInput.placeholderString = "Hover label (e.g. email, note)"
        labelInput.stringValue = tab.hoverLabel ?? ""

        alert.accessoryView = labelInput
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")

        if let window {
            alert.beginSheetModal(for: window) { [weak self] response in
                if response == .alertFirstButtonReturn {
                    self?.store.renameTab(
                        id: tab.id,
                        newName: tab.customName ?? tab.displayName,
                        hoverLabel: labelInput.stringValue
                    )
                }
            }
            window.makeFirstResponder(labelInput)
        }
    }

    func promptRename(tab: TabSession) {
        let alert = NSAlert()
        alert.messageText = "Edit Tab & Hover Label"
        alert.informativeText = "Set a tab name and an optional label shown when hovering over the tab."

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 58))
        let nameInput = NSTextField(frame: NSRect(x: 0, y: 34, width: 280, height: 24))
        nameInput.placeholderString = "Tab name (e.g. Work, Personal)"
        nameInput.stringValue = tab.customName ?? tab.displayName

        let labelInput = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        labelInput.placeholderString = "Hover label (e.g. email, note)"
        labelInput.stringValue = tab.hoverLabel ?? ""

        container.addSubview(nameInput)
        container.addSubview(labelInput)
        alert.accessoryView = container
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")

        if let window {
            alert.beginSheetModal(for: window) { [weak self] response in
                if response == .alertFirstButtonReturn {
                    self?.store.renameTab(
                        id: tab.id,
                        newName: nameInput.stringValue,
                        hoverLabel: labelInput.stringValue
                    )
                }
            }
            window.makeFirstResponder(nameInput)
        }
    }

    func promptDelete(tab: TabSession) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Delete \"\(tab.displayName)\"?"
        alert.informativeText = "This will permanently remove this tab and erase its isolated browser session, cookies, and login data."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        if let deleteBtn = alert.buttons.first {
            deleteBtn.hasDestructiveAction = true
        }

        if let window {
            alert.beginSheetModal(for: window) { [weak self] response in
                if response == .alertFirstButtonReturn {
                    self?.store.deleteTab(id: tab.id)
                }
            }
        }
    }
}

// MARK: - Category Group & Pills

private final class CategoryGroupContainer: NSView {
    override var mouseDownCanMoveWindow: Bool { false }
    let stackView = NSStackView()

    init(color: NSColor, isCollapsed: Bool) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.borderWidth = 0

        stackView.orientation = .vertical
        stackView.alignment = .leading
        stackView.spacing = 3
        stackView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stackView)

        let pad: CGFloat = isCollapsed ? 0 : 4
        NSLayoutConstraint.activate([
            stackView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
            stackView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad),
            stackView.topAnchor.constraint(equalTo: topAnchor, constant: pad),
            stackView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -pad)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

private final class CategoryPillView: NSView, NSDraggingSource {
    override var mouseDownCanMoveWindow: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return (!isHidden && bounds.contains(local)) ? self : nil
    }
    private let category: TabCategory
    private let tabCount: Int
    private let onToggleCollapse: () -> Void
    private let onNewTabInCategory: () -> Void
    private let onRename: () -> Void
    private let onChangeColor: (CategoryColor) -> Void
    private let onDelete: () -> Void
    private let onDropTab: (UUID) -> Void
    private let onDropReorderCategory: (UUID, Bool) -> Void

    private let dotView = NSView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let chevronView = NSImageView()
    private let countLabel = NSTextField(labelWithString: "")
    private let dropIndicator = NSView()
    private var isHovered = false
    private var isDropTarget = false
    private var trackingArea: NSTrackingArea?
    private var mouseDownPoint: NSPoint?
    private var didStartDrag = false

    init(
        category: TabCategory,
        tabCount: Int,
        onToggleCollapse: @escaping () -> Void,
        onNewTabInCategory: @escaping () -> Void,
        onRename: @escaping () -> Void,
        onChangeColor: @escaping (CategoryColor) -> Void,
        onDelete: @escaping () -> Void,
        onDropTab: @escaping (UUID) -> Void,
        onDropReorderCategory: @escaping (UUID, Bool) -> Void
    ) {
        self.category = category
        self.tabCount = tabCount
        self.onToggleCollapse = onToggleCollapse
        self.onNewTabInCategory = onNewTabInCategory
        self.onRename = onRename
        self.onChangeColor = onChangeColor
        self.onDelete = onDelete
        self.onDropTab = onDropTab
        self.onDropReorderCategory = onDropReorderCategory

        super.init(frame: .zero)
        self.toolTip = "\(category.name) — Click to \(category.isCollapsed ? "expand" : "collapse"), drag to reorder"
        wantsLayer = true
        layer?.cornerRadius = 7
        registerForDraggedTypes([tabDragPasteboardType, categoryDragPasteboardType])

        dotView.wantsLayer = true
        dotView.layer?.cornerRadius = 4
        dotView.layer?.backgroundColor = category.color.nsColor.cgColor
        dotView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.stringValue = category.name
        titleLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        titleLabel.textColor = category.color.nsColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        let chevronName = category.isCollapsed ? "chevron.right" : "chevron.down"
        chevronView.image = NSImage(systemSymbolName: chevronName, accessibilityDescription: nil)
        chevronView.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 9.5, weight: .semibold)
        chevronView.contentTintColor = category.color.nsColor.withAlphaComponent(0.8)
        chevronView.translatesAutoresizingMaskIntoConstraints = false

        countLabel.stringValue = "\(tabCount)"
        countLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
        countLabel.textColor = category.color.nsColor.withAlphaComponent(0.85)
        countLabel.isHidden = !category.isCollapsed || tabCount == 0
        countLabel.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [dotView, titleLabel, NSView(), countLabel, chevronView])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        dropIndicator.wantsLayer = true
        dropIndicator.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        dropIndicator.layer?.cornerRadius = 1
        dropIndicator.isHidden = true
        addSubview(dropIndicator)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 28),
            dotView.widthAnchor.constraint(equalToConstant: 8),
            dotView.heightAnchor.constraint(equalToConstant: 8),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateAppearance()
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        didStartDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard !didStartDrag, let start = mouseDownPoint else { return }
        let current = convert(event.locationInWindow, from: nil)
        if hypot(current.x - start.x, current.y - start.y) < 4 { return }

        didStartDrag = true
        let pbItem = NSPasteboardItem()
        pbItem.setString(category.id.uuidString, forType: categoryDragPasteboardType)
        let draggingItem = NSDraggingItem(pasteboardWriter: pbItem)

        if let bitmap = bitmapImageRepForCachingDisplay(in: bounds) {
            cacheDisplay(in: bounds, to: bitmap)
            let img = NSImage(size: bounds.size)
            img.addRepresentation(bitmap)
            draggingItem.setDraggingFrame(bounds, contents: img)
        } else {
            draggingItem.setDraggingFrame(bounds, contents: nil)
        }

        beginDraggingSession(with: [draggingItem], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        let loc = convert(event.locationInWindow, from: nil)
        if !didStartDrag && bounds.contains(loc) {
            onToggleCollapse()
        }
        mouseDownPoint = nil
        didStartDrag = false
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()

        let newTabItem = NSMenuItem(title: "New Tab in \"\(category.name)\"", action: #selector(handleNewTab), keyEquivalent: "")
        newTabItem.target = self
        menu.addItem(newTabItem)

        let renameItem = NSMenuItem(title: "Rename Category…", action: #selector(handleRename), keyEquivalent: "")
        renameItem.target = self
        menu.addItem(renameItem)

        let colorMenu = NSMenu()
        for color in CategoryColor.allCases {
            let item = NSMenuItem(title: color.displayName, action: #selector(handleColorPick(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = color.rawValue
            item.state = (color == category.color) ? .on : .off
            item.image = swatchImage(color: color.nsColor)
            colorMenu.addItem(item)
        }
        let colorItem = NSMenuItem(title: "Color", action: nil, keyEquivalent: "")
        colorItem.submenu = colorMenu
        menu.addItem(colorItem)

        menu.addItem(.separator())

        let deleteItem = NSMenuItem(title: "Delete Category…", action: #selector(handleDelete), keyEquivalent: "")
        deleteItem.target = self
        menu.addItem(deleteItem)

        return menu
    }

    private func swatchImage(color: NSColor) -> NSImage {
        let size = NSSize(width: 10, height: 10)
        let img = NSImage(size: size)
        img.lockFocus()
        color.setFill()
        NSBezierPath(ovalIn: NSRect(origin: .zero, size: size)).fill()
        img.unlockFocus()
        return img
    }

    @objc private func handleNewTab() { onNewTabInCategory() }
    @objc private func handleRename() { onRename() }
    @objc private func handleDelete() { onDelete() }
    @objc private func handleColorPick(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let c = CategoryColor(rawValue: raw) {
            onChangeColor(c)
        }
    }

    // MARK: Drag Destination (drop tab onto category or reorder category)
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        updateCategoryDragState(for: sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        updateCategoryDragState(for: sender)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        isDropTarget = false
        dropIndicator.isHidden = true
        updateAppearance()
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isDropTarget = false
        dropIndicator.isHidden = true
        updateAppearance()
        if let str = sender.draggingPasteboard.string(forType: categoryDragPasteboardType),
           let draggedCatID = UUID(uuidString: str),
           draggedCatID != category.id {
            let loc = convert(sender.draggingLocation, from: nil)
            onDropReorderCategory(draggedCatID, loc.y < bounds.midY)
            return true
        }
        guard let str = sender.draggingPasteboard.string(forType: tabDragPasteboardType),
              let uuid = UUID(uuidString: str) else { return false }
        onDropTab(uuid)
        return true
    }

    private func updateCategoryDragState(for sender: NSDraggingInfo) -> NSDragOperation {
        if let str = sender.draggingPasteboard.string(forType: categoryDragPasteboardType),
           let draggedCatID = UUID(uuidString: str),
           draggedCatID != category.id {
            let loc = convert(sender.draggingLocation, from: nil)
            let insertAfter = loc.y < bounds.midY
            let y: CGFloat = insertAfter ? 0.5 : bounds.height - 2.5
            dropIndicator.frame = NSRect(x: 4, y: y, width: bounds.width - 8, height: 2)
            dropIndicator.isHidden = false
            return .move
        }
        if sender.draggingPasteboard.string(forType: tabDragPasteboardType) != nil {
            isDropTarget = true
            updateAppearance()
            return .move
        }
        return []
    }

    private func updateAppearance() {
        let baseAlpha: CGFloat = isDropTarget ? 0.28 : (category.isCollapsed ? 0.14 : (isHovered ? 0.16 : 0.08))
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.15
            ctx.allowsImplicitAnimation = true
            layer?.backgroundColor = category.color.nsColor.withAlphaComponent(baseAlpha).cgColor
            layer?.borderWidth = isDropTarget ? 1.5 : (category.isCollapsed ? 0.5 : 0)
            layer?.borderColor = category.color.nsColor.withAlphaComponent(isDropTarget ? 0.9 : 0.3).cgColor
        }
    }
}

// MARK: - Tab Pill with Pin & Drag-and-Drop Reordering

private final class TabPillView: NSView, NSDraggingSource, NSTextFieldDelegate {
    override var mouseDownCanMoveWindow: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return (!isHidden && bounds.contains(local)) ? self : nil
    }
    private let tab: TabSession
    private let dotColor: NSColor
    private let categories: [TabCategory]
    private var isSelected: Bool
    let isCompactPinned: Bool
    let isCircleRail: Bool
    private var isHibernated: Bool
    private var isLoadingState: Bool
    private let onSelect: () -> Void
    private let onTogglePin: () -> Void
    private let onMoveToCategory: (UUID?) -> Void
    private let onQuickRename: (String) -> Void
    private let onEditLabel: () -> Void
    private let onRename: () -> Void
    private let onEditLocation: () -> Void
    private let onToggleProxy: () -> Void
    private let onToggleFingerprintShield: () -> Void
    private let onReload: () -> Void
    private let onGoHome: () -> Void
    private let onDelete: () -> Void
    private let onDropReorder: (UUID, Bool) -> Void

    private let dotView = NSView()
    private let pinImageView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let proxyBadgeView = NSImageView()
    private let closeButton = NSButton(title: "", target: nil, action: nil)
    private let dropIndicator = NSView()

    private var isHovered = false
    private var trackingArea: NSTrackingArea?
    private var mouseDownPoint: NSPoint?
    private var didStartDrag = false
    private var hoverWorkItem: DispatchWorkItem?
    private var doubleClickWorkItem: DispatchWorkItem?
    private var holdDeleteHintWorkItem: DispatchWorkItem?
    private var holdDeleteWorkItem: DispatchWorkItem?
    private var didTriggerHoldDelete = false
    private var isInlineEditing = false

    private static var sharedHoverWindow: NSWindow?
    private static weak var sharedHoverOwner: TabPillView?

    init(
        tab: TabSession,
        dotColor: NSColor,
        categories: [TabCategory],
        isSelected: Bool,
        isCompactPinned: Bool,
        isCircleRail: Bool,
        isHibernated: Bool,
        isLoading: Bool,
        onSelect: @escaping () -> Void,
        onTogglePin: @escaping () -> Void,
        onMoveToCategory: @escaping (UUID?) -> Void,
        onQuickRename: @escaping (String) -> Void,
        onEditLabel: @escaping () -> Void,
        onRename: @escaping () -> Void,
        onEditLocation: @escaping () -> Void,
        onToggleProxy: @escaping () -> Void,
        onToggleFingerprintShield: @escaping () -> Void,
        onReload: @escaping () -> Void,
        onGoHome: @escaping () -> Void,
        onDelete: @escaping () -> Void,
        onDropReorder: @escaping (UUID, Bool) -> Void
    ) {
        self.tab = tab
        self.dotColor = dotColor
        self.categories = categories
        self.isSelected = isSelected
        self.isCompactPinned = isCompactPinned
        self.isCircleRail = isCircleRail
        self.isHibernated = isHibernated
        self.isLoadingState = isLoading
        self.onSelect = onSelect
        self.onTogglePin = onTogglePin
        self.onMoveToCategory = onMoveToCategory
        self.onQuickRename = onQuickRename
        self.onEditLabel = onEditLabel
        self.onRename = onRename
        self.onEditLocation = onEditLocation
        self.onToggleProxy = onToggleProxy
        self.onToggleFingerprintShield = onToggleFingerprintShield
        self.onReload = onReload
        self.onGoHome = onGoHome
        self.onDelete = onDelete
        self.onDropReorder = onDropReorder

        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = isCircleRail ? 18 : (isCompactPinned ? 9 : 8)
        registerForDraggedTypes([tabDragPasteboardType])

        if isCircleRail {
            let isGmail = tab.urlString.lowercased().contains("mail.google.com")
            if isGmail {
                let mailIcon = NSImageView()
                mailIcon.image = NSImage(systemSymbolName: "envelope.fill", accessibilityDescription: "Gmail")
                mailIcon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .semibold)
                mailIcon.contentTintColor = dotColor
                mailIcon.translatesAutoresizingMaskIntoConstraints = false
                addSubview(mailIcon)
                NSLayoutConstraint.activate([
                    mailIcon.centerXAnchor.constraint(equalTo: centerXAnchor),
                    mailIcon.centerYAnchor.constraint(equalTo: centerYAnchor)
                ])
            } else {
                let words = tab.displayName.split(separator: " ")
                let mono: String
                if words.count >= 2, let a = words[0].first, let b = words[1].first {
                    mono = "\(a)\(b)".uppercased()
                } else {
                    mono = String(tab.displayName.prefix(2)).uppercased()
                }
                let monoLabel = NSTextField(labelWithString: mono)
                monoLabel.font = NSFont.systemFont(ofSize: 12, weight: .bold)
                monoLabel.textColor = dotColor
                monoLabel.alignment = .center
                monoLabel.translatesAutoresizingMaskIntoConstraints = false
                addSubview(monoLabel)
                NSLayoutConstraint.activate([
                    monoLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
                    monoLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
                ])
            }

            if tab.isProxyEnabled {
                let pDot = NSView()
                pDot.wantsLayer = true
                pDot.layer?.cornerRadius = 4
                pDot.layer?.backgroundColor = NSColor.systemBlue.cgColor
                pDot.layer?.borderWidth = 1.5
                pDot.layer?.borderColor = NSColor.windowBackgroundColor.cgColor
                pDot.translatesAutoresizingMaskIntoConstraints = false
                addSubview(pDot)
                NSLayoutConstraint.activate([
                    pDot.widthAnchor.constraint(equalToConstant: 8),
                    pDot.heightAnchor.constraint(equalToConstant: 8),
                    pDot.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -1),
                    pDot.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1)
                ])
            }

            dropIndicator.wantsLayer = true
            dropIndicator.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
            dropIndicator.layer?.cornerRadius = 1
            dropIndicator.isHidden = true
            addSubview(dropIndicator)

            NSLayoutConstraint.activate([
                widthAnchor.constraint(equalToConstant: 36),
                heightAnchor.constraint(equalToConstant: 36)
            ])

            updateAppearance()
            setLoading(isLoadingState)
            return
        }

        dotView.wantsLayer = true
        dotView.layer?.cornerRadius = 3.5
        dotView.layer?.backgroundColor = dotColor.cgColor
        dotView.isHidden = tab.isPinned
        dotView.translatesAutoresizingMaskIntoConstraints = false

        pinImageView.image = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: "Pinned")
        pinImageView.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 9.5, weight: .semibold)
        pinImageView.contentTintColor = dotColor
        pinImageView.isHidden = !tab.isPinned
        pinImageView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.stringValue = tab.displayName
        titleLabel.font = NSFont.systemFont(ofSize: 12, weight: isSelected ? .semibold : .regular)
        titleLabel.textColor = isSelected ? .labelColor : .secondaryLabelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        let hasSubtitle = !isCompactPinned && (tab.hoverLabel?.isEmpty == false)
        subtitleLabel.stringValue = tab.hoverLabel ?? ""
        subtitleLabel.font = NSFont.systemFont(ofSize: 10)
        subtitleLabel.textColor = .tertiaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.maximumNumberOfLines = 1
        subtitleLabel.isHidden = !hasSubtitle

        let textStack = NSStackView(views: hasSubtitle ? [titleLabel, subtitleLabel] : [titleLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 1

        proxyBadgeView.image = NSImage(systemSymbolName: "network", accessibilityDescription: "Proxy Active")
        proxyBadgeView.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 9.5, weight: .semibold)
        proxyBadgeView.contentTintColor = .systemBlue
        proxyBadgeView.isHidden = !tab.isProxyEnabled

        closeButton.bezelStyle = .inline
        closeButton.isBordered = false
        closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Delete Tab")
        closeButton.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
        closeButton.contentTintColor = .tertiaryLabelColor
        closeButton.target = self
        closeButton.action = #selector(handleDelete)
        closeButton.isHidden = true

        let stack = NSStackView(views: isCompactPinned ? [pinImageView, dotView, textStack, proxyBadgeView] : [pinImageView, dotView, textStack, NSView(), proxyBadgeView, closeButton])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        dropIndicator.wantsLayer = true
        dropIndicator.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        dropIndicator.layer?.cornerRadius = 1
        dropIndicator.isHidden = true
        addSubview(dropIndicator)

        let rowHeight: CGFloat = isCompactPinned ? 34 : (hasSubtitle ? 38 : 30)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: rowHeight),
            dotView.widthAnchor.constraint(equalToConstant: 7),
            dotView.heightAnchor.constraint(equalToConstant: 7),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        updateAppearance()
        setLoading(isLoadingState)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateAppearance()
        scheduleHoverPreview()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        cancelHoldToDelete()
        updateAppearance()
        hideHoverPreview()
    }

    override func mouseDown(with event: NSEvent) {
        hideHoverPreview()
        cancelHoldToDelete()
        didTriggerHoldDelete = false
        if isInlineEditing {
            super.mouseDown(with: event)
            return
        }
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        didStartDrag = false
        if event.clickCount == 1 {
            let hintItem = DispatchWorkItem { [weak self] in
                guard let self, !self.didStartDrag, !self.isInlineEditing else { return }
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.2
                    ctx.allowsImplicitAnimation = true
                    self.layer?.borderWidth = 1.0
                    self.layer?.borderColor = NSColor.systemRed.withAlphaComponent(0.75).cgColor
                }
            }
            let delItem = DispatchWorkItem { [weak self] in
                guard let self, !self.didStartDrag, !self.isInlineEditing else { return }
                self.didTriggerHoldDelete = true
                self.cancelHoldToDelete()
                NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
                self.onDelete()
            }
            holdDeleteHintWorkItem = hintItem
            holdDeleteWorkItem = delItem
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: hintItem)
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: delItem)
        } else if event.clickCount == 2 {
            doubleClickWorkItem?.cancel()
            let item = DispatchWorkItem { [weak self] in
                self?.beginInlineRename()
            }
            doubleClickWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.20, execute: item)
        } else if event.clickCount >= 3 {
            doubleClickWorkItem?.cancel()
            doubleClickWorkItem = nil
            onEditLabel()
        }
    }

    private func cancelHoldToDelete() {
        holdDeleteHintWorkItem?.cancel()
        holdDeleteHintWorkItem = nil
        holdDeleteWorkItem?.cancel()
        holdDeleteWorkItem = nil
        updateAppearance()
    }

    private func beginInlineRename() {
        guard !isInlineEditing else { return }
        isInlineEditing = true
        titleLabel.delegate = self
        titleLabel.isEditable = true
        titleLabel.isSelectable = true
        titleLabel.focusRingType = .none
        titleLabel.drawsBackground = true
        titleLabel.backgroundColor = NSColor.textBackgroundColor.withAlphaComponent(0.45)
        titleLabel.stringValue = tab.customName ?? tab.displayName
        window?.makeFirstResponder(titleLabel)
        titleLabel.currentEditor()?.selectAll(nil)
    }

    private func finishInlineRename(commit: Bool) {
        guard isInlineEditing else { return }
        isInlineEditing = false
        let newText = titleLabel.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        titleLabel.isEditable = false
        titleLabel.isSelectable = false
        titleLabel.drawsBackground = false
        titleLabel.delegate = nil
        if commit && !newText.isEmpty && newText != tab.displayName {
            titleLabel.stringValue = newText
            onQuickRename(newText)
        } else {
            titleLabel.stringValue = tab.displayName
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            finishInlineRename(commit: true)
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            finishInlineRename(commit: false)
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        finishInlineRename(commit: true)
    }

    private func scheduleHoverPreview() {
        hoverWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.showHoverPreview()
        }
        hoverWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: item)
    }

    private func showHoverPreview() {
        guard isHovered, let parentWindow = self.window, parentWindow.isKeyWindow else { return }
        let mouseInWin = parentWindow.mouseLocationOutsideOfEventStream
        let mouseLocal = convert(mouseInWin, from: nil)
        guard bounds.contains(mouseLocal) else { return }
        // In expanded sidebar, only show popover if a label exists or in circle rail
        if !isCircleRail && tab.hoverLabel == nil && tab.locationPreset == .local && !tab.isProxyEnabled {
            return
        }
        Self.hideSharedHoverPreview()

        let titlePrefix = isCircleRail ? "\(tab.displayName) · " : ""
        let labelText = tab.hoverLabel ?? (isCircleRail ? "Isolated Tab" : "No label set")
        let hasLabel = tab.hoverLabel != nil
        let locText = tab.locationPreset.shortBadge.map { " · \($0)" } ?? ""
        let proxyText = (tab.proxyConfig?.isValid == true) ? " (Proxy)" : ""

        let effect = NSVisualEffectView()
        effect.material = .popover
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 8
        effect.layer?.borderWidth = 0.5
        effect.layer?.borderColor = NSColor.separatorColor.cgColor

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: hasLabel ? "tag.fill" : "tag", accessibilityDescription: nil)
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
        icon.contentTintColor = hasLabel ? dotColor : .secondaryLabelColor

        let label = NSTextField(labelWithString: "\(titlePrefix)\(labelText)\(locText)\(proxyText)")
        label.font = NSFont.systemFont(ofSize: 11.5, weight: (hasLabel || isCircleRail) ? .medium : .regular)
        label.textColor = (hasLabel || isCircleRail) ? .labelColor : .secondaryLabelColor

        let stack = NSStackView(views: [icon, label])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -10),
            stack.topAnchor.constraint(equalTo: effect.topAnchor, constant: 5),
            stack.bottomAnchor.constraint(equalTo: effect.bottomAnchor, constant: -5)
        ])

        effect.layoutSubtreeIfNeeded()
        let fittingSize = effect.fittingSize

        let localEdge = NSPoint(x: bounds.width, y: bounds.midY)
        let windowPoint = convert(localEdge, to: nil)
        let screenPoint = parentWindow.convertPoint(toScreen: windowPoint)

        let panelRect = NSRect(
            x: screenPoint.x + 8,
            y: screenPoint.y - fittingSize.height / 2,
            width: fittingSize.width,
            height: fittingSize.height
        )

        let panel = NSPanel(
            contentRect: panelRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.ignoresMouseEvents = true
        panel.alphaValue = 0.0
        panel.contentView = effect
        panel.orderFront(nil)
        Self.sharedHoverWindow = panel
        Self.sharedHoverOwner = self

        effect.layer?.anchorPoint = CGPoint(x: 0.0, y: 0.5)
        effect.layer?.position = CGPoint(x: 0, y: fittingSize.height / 2)
        effect.layer?.transform = CATransform3DMakeScale(0.95, 0.95, 1.0)

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            ctx.allowsImplicitAnimation = true
            panel.animator().alphaValue = 1.0
            effect.layer?.transform = CATransform3DIdentity
        }
    }

    private func hideHoverPreview() {
        hoverWorkItem?.cancel()
        hoverWorkItem = nil
        if Self.sharedHoverOwner === self {
            Self.hideSharedHoverPreview()
        }
    }

    static func hideSharedHoverPreview() {
        sharedHoverWindow?.orderOut(nil)
        sharedHoverWindow = nil
        sharedHoverOwner = nil
    }

    override func removeFromSuperview() {
        hideHoverPreview()
        super.removeFromSuperview()
    }

    override func mouseDragged(with event: NSEvent) {
        guard !didStartDrag, let start = mouseDownPoint else { return }
        let current = convert(event.locationInWindow, from: nil)
        if hypot(current.x - start.x, current.y - start.y) < 4 { return }

        didStartDrag = true
        cancelHoldToDelete()

        let pbItem = NSPasteboardItem()
        pbItem.setString(tab.id.uuidString, forType: tabDragPasteboardType)
        let draggingItem = NSDraggingItem(pasteboardWriter: pbItem)

        if let bitmap = bitmapImageRepForCachingDisplay(in: bounds) {
            cacheDisplay(in: bounds, to: bitmap)
            let img = NSImage(size: bounds.size)
            img.addRepresentation(bitmap)
            draggingItem.setDraggingFrame(bounds, contents: img)
        } else {
            draggingItem.setDraggingFrame(bounds, contents: nil)
        }

        beginDraggingSession(with: [draggingItem], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        cancelHoldToDelete()
        if !didStartDrag && !didTriggerHoldDelete && event.clickCount == 1 {
            onSelect()
        }
        didTriggerHoldDelete = false
        mouseDownPoint = nil
        didStartDrag = false
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }

    // MARK: Drag Destination (reorder tabs)
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        updateDropIndicator(for: sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        updateDropIndicator(for: sender)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        dropIndicator.isHidden = true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        dropIndicator.isHidden = true
        guard let str = sender.draggingPasteboard.string(forType: tabDragPasteboardType),
              let draggedID = UUID(uuidString: str),
              draggedID != tab.id else { return false }

        let loc = convert(sender.draggingLocation, from: nil)
        let insertAfter = isCompactPinned ? (loc.x > bounds.midX) : (loc.y < bounds.midY)
        onDropReorder(draggedID, insertAfter)
        return true
    }

    private func updateDropIndicator(for sender: NSDraggingInfo) -> NSDragOperation {
        guard let str = sender.draggingPasteboard.string(forType: tabDragPasteboardType),
              let draggedID = UUID(uuidString: str),
              draggedID != tab.id else {
            dropIndicator.isHidden = true
            return []
        }
        let loc = convert(sender.draggingLocation, from: nil)
        if isCompactPinned {
            let insertAfter = loc.x > bounds.midX
            let x: CGFloat = insertAfter ? bounds.width - 2.5 : 0.5
            dropIndicator.frame = NSRect(x: x, y: 3, width: 2, height: bounds.height - 6)
        } else {
            let insertAfter = loc.y < bounds.midY
            let y: CGFloat = insertAfter ? 0.5 : bounds.height - 2.5
            dropIndicator.frame = NSRect(x: 4, y: y, width: bounds.width - 8, height: 2)
        }
        dropIndicator.isHidden = false
        return .move
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()

        let pinItem = NSMenuItem(
            title: tab.isPinned ? "Unpin Tab" : "Pin Tab",
            action: #selector(handleTogglePin),
            keyEquivalent: ""
        )
        pinItem.target = self
        menu.addItem(pinItem)

        let moveMenu = NSMenu()
        let uncatItem = NSMenuItem(title: "None (Uncategorized)", action: #selector(handleMoveCategory(_:)), keyEquivalent: "")
        uncatItem.target = self
        uncatItem.representedObject = nil
        uncatItem.state = (tab.categoryID == nil && !tab.isPinned) ? .on : .off
        moveMenu.addItem(uncatItem)

        if !categories.isEmpty {
            moveMenu.addItem(.separator())
            for cat in categories {
                let item = NSMenuItem(title: cat.name, action: #selector(handleMoveCategory(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = cat.id.uuidString
                item.state = (tab.categoryID == cat.id) ? .on : .off
                moveMenu.addItem(item)
            }
        }

        let moveItem = NSMenuItem(title: "Move to Category", action: nil, keyEquivalent: "")
        moveItem.submenu = moveMenu
        menu.addItem(moveItem)

        menu.addItem(.separator())

        let renameItem = NSMenuItem(title: "Rename Tab…", action: #selector(handleRename), keyEquivalent: "")
        renameItem.target = self
        menu.addItem(renameItem)

        let locationItem = NSMenuItem(title: "Browser Location…", action: #selector(handleEditLocation), keyEquivalent: "")
        locationItem.target = self
        menu.addItem(locationItem)

        let proxyItem = NSMenuItem(
            title: tab.isProxyEnabled ? "Disable Proxy" : "Enable Proxy (Auto-Connect)",
            action: #selector(handleToggleProxyMenu),
            keyEquivalent: ""
        )
        proxyItem.target = self
        menu.addItem(proxyItem)

        let fpItem = NSMenuItem(
            title: tab.isFingerprintShieldEnabled ? "Fingerprint Shield: On" : "Fingerprint Shield: Off",
            action: #selector(handleToggleFingerprintShieldMenu),
            keyEquivalent: ""
        )
        fpItem.target = self
        menu.addItem(fpItem)

        let reloadItem = NSMenuItem(title: "Reload", action: #selector(handleReload), keyEquivalent: "")
        reloadItem.target = self
        menu.addItem(reloadItem)

        let homeItem = NSMenuItem(title: "Go to muse.ai", action: #selector(handleHome), keyEquivalent: "")
        homeItem.target = self
        menu.addItem(homeItem)

        menu.addItem(.separator())

        let deleteItem = NSMenuItem(title: "Delete Tab…", action: #selector(handleDelete), keyEquivalent: "")
        deleteItem.target = self
        menu.addItem(deleteItem)

        return menu
    }

    @objc private func handleTogglePin() { onTogglePin() }
    @objc private func handleMoveCategory(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let id = UUID(uuidString: raw) {
            onMoveToCategory(id)
        } else {
            onMoveToCategory(nil)
        }
    }
    @objc private func handleRename() { onRename() }
    @objc private func handleEditLocation() { onEditLocation() }
    @objc private func handleToggleProxyMenu() { onToggleProxy() }
    @objc private func handleToggleFingerprintShieldMenu() { onToggleFingerprintShield() }
    @objc private func handleReload() { onReload() }
    @objc private func handleHome() { onGoHome() }
    @objc private func handleDelete() { onDelete() }

    func setSelected(_ selected: Bool) {
        guard isSelected != selected else { return }
        isSelected = selected
        if selected { isHibernated = false }
        titleLabel.font = NSFont.systemFont(ofSize: 12, weight: selected ? .medium : .regular)
        titleLabel.textColor = selected ? .labelColor : .secondaryLabelColor
        updateAppearance()
    }

    func setLoading(_ loading: Bool) {
        isLoadingState = loading
        let indicatorLayer = tab.isPinned ? pinImageView.layer : dotView.layer
        indicatorLayer?.removeAnimation(forKey: "loadingPulse")
        if loading {
            let anim = CABasicAnimation(keyPath: "opacity")
            anim.fromValue = 1.0
            anim.toValue = 0.25
            anim.duration = 0.55
            anim.autoreverses = true
            anim.repeatCount = .infinity
            indicatorLayer?.add(anim, forKey: "loadingPulse")
        }
    }

    private func updateAppearance() {
        closeButton.isHidden = isCompactPinned || isCircleRail || !isHovered
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.15
            ctx.allowsImplicitAnimation = true
            animator().alphaValue = (isHibernated && !isSelected) ? 0.65 : 1.0
            if isCircleRail {
                if isSelected {
                    layer?.backgroundColor = dotColor.withAlphaComponent(0.22).cgColor
                    layer?.borderWidth = 1.5
                    layer?.borderColor = dotColor.withAlphaComponent(0.9).cgColor
                } else if isHovered {
                    layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.10).cgColor
                    layer?.borderWidth = 0.75
                    layer?.borderColor = dotColor.withAlphaComponent(0.45).cgColor
                } else {
                    layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.05).cgColor
                    layer?.borderWidth = 0.5
                    layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.10).cgColor
                }
                return
            }
            if isSelected {
                if isCompactPinned {
                    layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.95).cgColor
                    layer?.borderWidth = 1.0
                    layer?.borderColor = dotColor.withAlphaComponent(0.55).cgColor
                } else {
                    layer?.backgroundColor = NSColor.clear.cgColor
                    layer?.borderWidth = 0
                }
            } else if isHovered {
                layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor
                layer?.borderWidth = 0
            } else {
                layer?.backgroundColor = isCompactPinned
                    ? NSColor.labelColor.withAlphaComponent(0.04).cgColor
                    : NSColor.clear.cgColor
                layer?.borderWidth = 0
            }
        }
    }
}

// MARK: - Location & Proxy Editor View

private final class LocationEditorView: NSView {
    let nameField = NSTextField()
    private let urlField = NSTextField()
    private let presetPopup = NSPopUpButton()
    private var colorButtons: [(Int, NSButton)] = []
    private(set) var selectedColorIndex: Int

    var enteredName: String {
        nameField.stringValue
    }

    var enteredURL: String {
        urlField.stringValue
    }

    var selectedPreset: LocationPreset {
        let idx = presetPopup.indexOfSelectedItem
        let all = LocationPreset.allCases
        return (idx >= 0 && idx < all.count) ? all[idx] : .newYork
    }

    init(
        showNameColorAndURL: Bool,
        initialColorIndex: Int,
        initialURLString: String,
        initialPreset: LocationPreset
    ) {
        self.selectedColorIndex = initialColorIndex

        let height: CGFloat = showNameColorAndURL ? 196 : 54
        super.init(frame: NSRect(x: 0, y: 0, width: 340, height: height))

        var arranged: [NSView] = []

        if showNameColorAndURL {
            let nameLabel = NSTextField(labelWithString: "Tab Name & Color:")
            nameLabel.font = NSFont.systemFont(ofSize: 12, weight: .medium)
            nameField.placeholderString = "Account name (e.g. Work, Personal)"

            let colorRow = NSStackView()
            colorRow.orientation = .horizontal
            colorRow.spacing = 6
            for (idx, color) in CategoryColor.allCases.enumerated() {
                let btn = NSButton(frame: NSRect(x: 0, y: 0, width: 20, height: 20))
                btn.bezelStyle = .regularSquare
                btn.isBordered = false
                btn.title = ""
                btn.wantsLayer = true
                btn.layer?.cornerRadius = 10
                btn.layer?.backgroundColor = color.nsColor.cgColor
                btn.target = self
                btn.action = #selector(colorTapped(_:))
                btn.tag = idx
                btn.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([
                    btn.widthAnchor.constraint(equalToConstant: 20),
                    btn.heightAnchor.constraint(equalToConstant: 20)
                ])
                colorRow.addArrangedSubview(btn)
                colorButtons.append((idx, btn))
            }

            let urlLabel = NSTextField(labelWithString: "URL:")
            urlLabel.font = NSFont.systemFont(ofSize: 12, weight: .medium)
            urlField.placeholderString = "https://muse.ai"
            urlField.stringValue = initialURLString

            arranged.append(contentsOf: [nameLabel, nameField, colorRow, urlLabel, urlField])
        }

        let locLabel = NSTextField(labelWithString: "Browser Location & Timezone:")
        locLabel.font = NSFont.systemFont(ofSize: 12, weight: .medium)

        for preset in LocationPreset.allCases {
            presetPopup.addItem(withTitle: preset.displayName)
        }
        if let idx = LocationPreset.allCases.firstIndex(of: initialPreset) {
            presetPopup.selectItem(at: idx)
        }

        arranged.append(contentsOf: [locLabel, presetPopup])

        let stack = NSStackView(views: arranged)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        if showNameColorAndURL {
            stack.setCustomSpacing(10, after: urlField)
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            presetPopup.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        if showNameColorAndURL {
            nameField.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            urlField.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            refreshColorSelection()
        }
    }

    @objc private func colorTapped(_ sender: NSButton) {
        selectedColorIndex = sender.tag
        refreshColorSelection()
    }

    private func refreshColorSelection() {
        for (idx, btn) in colorButtons {
            if idx == selectedColorIndex {
                btn.layer?.borderWidth = 2.5
                btn.layer?.borderColor = NSColor.labelColor.cgColor
            } else {
                btn.layer?.borderWidth = 0
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

// MARK: - Category Editor Accessory View (Name + Color Picker)

private final class CategoryEditorView: NSView {
    let nameField = NSTextField()
    var selectedColor: CategoryColor
    private var colorButtons: [(CategoryColor, NSButton)] = []

    var nameText: String {
        nameField.stringValue
    }

    init(initialName: String, initialColor: CategoryColor) {
        self.selectedColor = initialColor
        super.init(frame: NSRect(x: 0, y: 0, width: 280, height: 64))

        nameField.placeholderString = "Category name (e.g. Work, Clients)"
        nameField.stringValue = initialName
        nameField.translatesAutoresizingMaskIntoConstraints = false
        addSubview(nameField)

        let colorRow = NSStackView()
        colorRow.orientation = .horizontal
        colorRow.spacing = 6
        colorRow.translatesAutoresizingMaskIntoConstraints = false
        addSubview(colorRow)

        for color in CategoryColor.allCases {
            let btn = NSButton(frame: NSRect(x: 0, y: 0, width: 20, height: 20))
            btn.bezelStyle = .regularSquare
            btn.isBordered = false
            btn.title = ""
            btn.wantsLayer = true
            btn.layer?.cornerRadius = 10
            btn.layer?.backgroundColor = color.nsColor.cgColor
            btn.target = self
            btn.action = #selector(colorTapped(_:))
            btn.tag = CategoryColor.allCases.firstIndex(of: color) ?? 0
            btn.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                btn.widthAnchor.constraint(equalToConstant: 20),
                btn.heightAnchor.constraint(equalToConstant: 20)
            ])
            colorRow.addArrangedSubview(btn)
            colorButtons.append((color, btn))
        }

        NSLayoutConstraint.activate([
            nameField.topAnchor.constraint(equalTo: topAnchor),
            nameField.leadingAnchor.constraint(equalTo: leadingAnchor),
            nameField.trailingAnchor.constraint(equalTo: trailingAnchor),
            nameField.heightAnchor.constraint(equalToConstant: 24),

            colorRow.topAnchor.constraint(equalTo: nameField.bottomAnchor, constant: 12),
            colorRow.leadingAnchor.constraint(equalTo: leadingAnchor),
            colorRow.heightAnchor.constraint(equalToConstant: 22)
        ])

        refreshColorSelection()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func colorTapped(_ sender: NSButton) {
        let all = CategoryColor.allCases
        if sender.tag >= 0 && sender.tag < all.count {
            selectedColor = all[sender.tag]
            refreshColorSelection()
        }
    }

    private func refreshColorSelection() {
        for (color, btn) in colorButtons {
            if color == selectedColor {
                btn.layer?.borderWidth = 2.5
                btn.layer?.borderColor = NSColor.labelColor.cgColor
            } else {
                btn.layer?.borderWidth = 0
            }
        }
    }
}

// MARK: - Toolbar Icon Button & Empty State

private final class NonMovableScrollView: NSScrollView {
    override var mouseDownCanMoveWindow: Bool { false }
}

private final class ActiveTabHeaderPill: NSVisualEffectView {
    var onToggleShield: (() -> Void)?

    private let dotView = NSView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let hostLabel = NSTextField(labelWithString: "")
    private let shieldBtn = NSButton(title: "", target: nil, action: nil)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        material = .headerView
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.6).cgColor
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.04).cgColor

        dotView.wantsLayer = true
        dotView.layer?.cornerRadius = 3.5
        dotView.translatesAutoresizingMaskIntoConstraints = false

        nameLabel.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        nameLabel.textColor = .labelColor
        nameLabel.lineBreakMode = .byTruncatingTail

        hostLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
        hostLabel.textColor = .secondaryLabelColor
        hostLabel.lineBreakMode = .byTruncatingTail

        shieldBtn.bezelStyle = .inline
        shieldBtn.isBordered = false
        shieldBtn.image = NSImage(systemSymbolName: "shield.lefthalf.filled", accessibilityDescription: "Fingerprint Shield")
        shieldBtn.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
        shieldBtn.target = self
        shieldBtn.action = #selector(shieldTapped)

        let stack = NSStackView(views: [dotView, nameLabel, hostLabel, shieldBtn])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 26),
            widthAnchor.constraint(lessThanOrEqualToConstant: 360),
            dotView.widthAnchor.constraint(equalToConstant: 7),
            dotView.heightAnchor.constraint(equalToConstant: 7),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(tab: TabSession, dotColor: NSColor, host: String?) {
        dotView.layer?.backgroundColor = dotColor.cgColor
        nameLabel.stringValue = tab.displayName
        let cleanHost = host?.replacingOccurrences(of: "www.", with: "") ?? ""
        hostLabel.stringValue = cleanHost.isEmpty ? "" : "· \(cleanHost)"
        hostLabel.isHidden = cleanHost.isEmpty
        shieldBtn.contentTintColor = tab.isFingerprintShieldEnabled ? .systemGreen : .tertiaryLabelColor
        shieldBtn.toolTip = tab.isFingerprintShieldEnabled
            ? "Fingerprint Shield: On (click to toggle)"
            : "Fingerprint Shield: Off (click to toggle)"
    }

    @objc private func shieldTapped() {
        onToggleShield?()
    }
}

private final class IconActionButton: NSView {
    override var mouseDownCanMoveWindow: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return (!isHidden && bounds.contains(local)) ? self : nil
    }
    var onClick: (() -> Void)?
    var isEnabled: Bool = true {
        didSet { updateAppearance() }
    }

    private let imageView = NSImageView()
    private let progressTrackLayer = CAShapeLayer()
    private let progressRingLayer = CAShapeLayer()
    private var hasActiveProgress = false
    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    init(symbolName: String, toolTip: String) {
        super.init(frame: NSRect(x: 0, y: 0, width: 26, height: 26))
        self.toolTip = toolTip
        wantsLayer = true
        layer?.cornerRadius = 6

        let ringRect = CGRect(x: 2, y: 2, width: 22, height: 22)
        let center = CGPoint(x: ringRect.midX, y: ringRect.midY)
        let ringPath = CGMutablePath()
        ringPath.addArc(center: center, radius: 11, startAngle: .pi / 2, endAngle: .pi / 2 - .pi * 2, clockwise: true)

        progressTrackLayer.path = ringPath
        progressTrackLayer.fillColor = NSColor.clear.cgColor
        progressTrackLayer.strokeColor = NSColor.separatorColor.withAlphaComponent(0.55).cgColor
        progressTrackLayer.lineWidth = 2.0
        progressTrackLayer.isHidden = true
        layer?.addSublayer(progressTrackLayer)

        progressRingLayer.path = ringPath
        progressRingLayer.fillColor = NSColor.clear.cgColor
        progressRingLayer.strokeColor = NSColor.controlAccentColor.cgColor
        progressRingLayer.lineWidth = 2.0
        progressRingLayer.lineCap = .round
        progressRingLayer.strokeEnd = 0
        progressRingLayer.isHidden = true
        layer?.addSublayer(progressRingLayer)

        imageView.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: toolTip)
        imageView.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 12.5, weight: .medium)
        imageView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(imageView)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 26),
            heightAnchor.constraint(equalToConstant: 26),
            imageView.centerXAnchor.constraint(equalTo: centerXAnchor),
            imageView.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setSymbol(_ name: String) {
        imageView.image = NSImage(systemSymbolName: name, accessibilityDescription: toolTip)
    }

    func setCircularProgress(_ progress: Double?) {
        if let progress {
            hasActiveProgress = true
            progressTrackLayer.isHidden = false
            progressRingLayer.isHidden = false
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.15)
            progressRingLayer.strokeEnd = CGFloat(max(0.06, min(1.0, progress)))
            CATransaction.commit()
            imageView.contentTintColor = NSColor.controlAccentColor
        } else {
            hasActiveProgress = false
            progressTrackLayer.isHidden = true
            progressRingLayer.isHidden = true
            progressRingLayer.strokeEnd = 0
            updateAppearance()
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateAppearance()
    }

    override func mouseUp(with event: NSEvent) {
        guard isEnabled else { return }
        let loc = convert(event.locationInWindow, from: nil)
        if bounds.contains(loc) {
            onClick?()
        }
    }

    private func updateAppearance() {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.15
            ctx.allowsImplicitAnimation = true
            if !isEnabled {
                imageView.contentTintColor = NSColor.secondaryLabelColor.withAlphaComponent(0.35)
                layer?.backgroundColor = NSColor.clear.cgColor
            } else {
                imageView.contentTintColor = hasActiveProgress
                    ? NSColor.controlAccentColor
                    : NSColor.labelColor.withAlphaComponent(0.85)
                layer?.backgroundColor = isHovered
                    ? NSColor.labelColor.withAlphaComponent(0.07).cgColor
                    : NSColor.clear.cgColor
            }
        }
    }
}

private final class EmptyStateView: NSView {
    var onCreateTab: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "square.stack.3d.up", accessibilityDescription: nil)
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 36, weight: .light)
        icon.contentTintColor = .secondaryLabelColor

        let title = NSTextField(labelWithString: "No Muse AI Accounts Open")
        title.font = NSFont.systemFont(ofSize: 16, weight: .medium)
        title.textColor = .labelColor

        let subtitle = NSTextField(labelWithString: "Each tab runs in its own completely isolated browser session.")
        subtitle.font = NSFont.systemFont(ofSize: 13)
        subtitle.textColor = .secondaryLabelColor

        let button = NSButton(title: "New Muse AI Tab", target: self, action: #selector(createTapped))
        button.bezelStyle = .rounded
        button.keyEquivalent = "\r"

        let stack = NSStackView(views: [icon, title, subtitle, button])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 10
        stack.setCustomSpacing(16, after: subtitle)
        stack.translatesAutoresizingMaskIntoConstraints = false

        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func createTapped() {
        onCreateTab?()
    }
}

private final class UnifiedStatusCapsuleView: NSVisualEffectView {
    var onRefreshIP: (() -> Void)?
    var onToggleProxy: (() -> Void)?
    var onPreviousProxy: (() -> Void)?
    var onNextProxy: (() -> Void)?

    private let ipSegment = NSView()
    private let dotView = NSView()
    private let ipLabel = NSTextField(labelWithString: "Checking IP…")

    private let proxySegment = NSView()
    private let proxyIconView = NSImageView()
    private let proxyLabel = NSTextField(labelWithString: "Proxy: Off")

    private let cycleDivider = NSView()
    private let cycleStack = NSStackView()
    private let prevBtn = NSButton(title: "", target: nil, action: nil)
    private let nextBtn = NSButton(title: "", target: nil, action: nil)

    private var isHovered = false
    private var isScanningState = false
    private var trackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        material = .hudWindow
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.75).cgColor
        alphaValue = 0.58

        dotView.wantsLayer = true
        dotView.layer?.cornerRadius = 3.5
        dotView.layer?.backgroundColor = NSColor.systemRed.cgColor
        dotView.translatesAutoresizingMaskIntoConstraints = false

        ipLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        ipLabel.textColor = .labelColor
        ipLabel.lineBreakMode = .byTruncatingTail
        ipLabel.translatesAutoresizingMaskIntoConstraints = false

        let ipStack = NSStackView(views: [dotView, ipLabel])
        ipStack.orientation = .horizontal
        ipStack.alignment = .centerY
        ipStack.spacing = 6
        ipStack.translatesAutoresizingMaskIntoConstraints = false
        ipSegment.addSubview(ipStack)
        ipSegment.toolTip = "Click to refresh current tab IP"
        NSLayoutConstraint.activate([
            dotView.widthAnchor.constraint(equalToConstant: 7),
            dotView.heightAnchor.constraint(equalToConstant: 7),
            ipStack.leadingAnchor.constraint(equalTo: ipSegment.leadingAnchor, constant: 9),
            ipStack.trailingAnchor.constraint(equalTo: ipSegment.trailingAnchor, constant: -8),
            ipStack.topAnchor.constraint(equalTo: ipSegment.topAnchor, constant: 4),
            ipStack.bottomAnchor.constraint(equalTo: ipSegment.bottomAnchor, constant: -4)
        ])

        let mainDivider = makeHairlineDivider()

        proxyIconView.image = NSImage(systemSymbolName: "network", accessibilityDescription: "Proxy")
        proxyIconView.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold)
        proxyIconView.translatesAutoresizingMaskIntoConstraints = false

        proxyLabel.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        proxyLabel.translatesAutoresizingMaskIntoConstraints = false

        let proxyStack = NSStackView(views: [proxyIconView, proxyLabel])
        proxyStack.orientation = .horizontal
        proxyStack.alignment = .centerY
        proxyStack.spacing = 5
        proxyStack.translatesAutoresizingMaskIntoConstraints = false
        proxySegment.addSubview(proxyStack)
        proxySegment.toolTip = "Click to enable/disable proxy for this tab"
        NSLayoutConstraint.activate([
            proxyStack.leadingAnchor.constraint(equalTo: proxySegment.leadingAnchor, constant: 8),
            proxyStack.trailingAnchor.constraint(equalTo: proxySegment.trailingAnchor, constant: -8),
            proxyStack.topAnchor.constraint(equalTo: proxySegment.topAnchor, constant: 4),
            proxyStack.bottomAnchor.constraint(equalTo: proxySegment.bottomAnchor, constant: -4)
        ])

        cycleDivider.wantsLayer = true
        cycleDivider.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.6).cgColor
        cycleDivider.translatesAutoresizingMaskIntoConstraints = false
        cycleDivider.widthAnchor.constraint(equalToConstant: 1).isActive = true
        cycleDivider.heightAnchor.constraint(equalToConstant: 12).isActive = true

        prevBtn.bezelStyle = .inline
        prevBtn.isBordered = false
        prevBtn.image = NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Previous Proxy")
        prevBtn.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
        prevBtn.contentTintColor = .systemBlue
        prevBtn.toolTip = "Previous working proxy"
        prevBtn.target = self
        prevBtn.action = #selector(prevTapped)

        nextBtn.bezelStyle = .inline
        nextBtn.isBordered = false
        nextBtn.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: "Next Proxy")
        nextBtn.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
        nextBtn.contentTintColor = .systemBlue
        nextBtn.toolTip = "Next working proxy"
        nextBtn.target = self
        nextBtn.action = #selector(nextTapped)

        let cycleInnerDivider = makeHairlineDivider()
        cycleStack.orientation = .horizontal
        cycleStack.alignment = .centerY
        cycleStack.spacing = 5
        cycleStack.edgeInsets = NSEdgeInsets(top: 0, left: 6, bottom: 0, right: 8)
        cycleStack.addArrangedSubview(prevBtn)
        cycleStack.addArrangedSubview(cycleInnerDivider)
        cycleStack.addArrangedSubview(nextBtn)

        let rootStack = NSStackView(views: [ipSegment, mainDivider, proxySegment, cycleDivider, cycleStack])
        rootStack.orientation = .horizontal
        rootStack.alignment = .centerY
        rootStack.spacing = 0
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rootStack)

        NSLayoutConstraint.activate([
            rootStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            rootStack.trailingAnchor.constraint(equalTo: trailingAnchor),
            rootStack.topAnchor.constraint(equalTo: topAnchor),
            rootStack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        cycleDivider.isHidden = true
        cycleStack.isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func makeHairlineDivider() -> NSView {
        let v = NSView()
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.6).cgColor
        v.translatesAutoresizingMaskIntoConstraints = false
        v.widthAnchor.constraint(equalToConstant: 1).isActive = true
        v.heightAnchor.constraint(equalToConstant: 12).isActive = true
        return v
    }

    func update(status: TabIPStatus?, isChecking: Bool, scanMessage: String?, isProxyEnabled: Bool, isScanning: Bool) {
        isScanningState = isScanning
        if let scanMessage {
            dotView.layer?.backgroundColor = NSColor.systemBlue.cgColor
            ipLabel.stringValue = scanMessage
        } else if isChecking && status == nil {
            dotView.layer?.backgroundColor = NSColor.secondaryLabelColor.cgColor
            ipLabel.stringValue = "Checking IP…"
        } else if let status {
            if status.isError {
                dotView.layer?.backgroundColor = NSColor.systemOrange.cgColor
            } else {
                dotView.layer?.backgroundColor = (status.isProxied ? NSColor.systemBlue : NSColor.systemRed).cgColor
            }
            ipLabel.stringValue = status.displayText
        } else {
            dotView.layer?.backgroundColor = NSColor.secondaryLabelColor.cgColor
            ipLabel.stringValue = "Checking IP…"
        }

        if isScanning {
            proxyLabel.stringValue = "Cancel"
            proxyLabel.textColor = .systemOrange
            proxyIconView.image = NSImage(systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: "Scanning")
            proxyIconView.contentTintColor = .systemOrange
            startSpinner()
        } else if isProxyEnabled {
            stopSpinner()
            proxyIconView.image = NSImage(systemSymbolName: "network", accessibilityDescription: "Proxy")
            proxyLabel.stringValue = "Proxy: On"
            proxyLabel.textColor = .systemBlue
            proxyIconView.contentTintColor = .systemBlue
        } else {
            stopSpinner()
            proxyIconView.image = NSImage(systemSymbolName: "network", accessibilityDescription: "Proxy")
            proxyLabel.stringValue = "Proxy: Off"
            proxyLabel.textColor = .secondaryLabelColor
            proxyIconView.contentTintColor = .secondaryLabelColor
        }

        let showCycle = isProxyEnabled && !isScanning
        cycleDivider.isHidden = !showCycle
        cycleStack.isHidden = !showCycle
        updateIdleAlpha()
    }

    private func updateIdleAlpha() {
        let target: CGFloat = (isHovered || isScanningState) ? 1.0 : 0.58
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            ctx.allowsImplicitAnimation = true
            self.animator().alphaValue = target
        }
    }

    private func startSpinner() {
        proxyIconView.wantsLayer = true
        guard proxyIconView.layer?.animation(forKey: "spin") == nil else { return }
        let b = proxyIconView.bounds
        proxyIconView.layer?.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        proxyIconView.layer?.position = CGPoint(x: b.midX, y: b.midY)
        let anim = CABasicAnimation(keyPath: "transform.rotation.z")
        anim.fromValue = 0
        anim.toValue = -Double.pi * 2.0
        anim.duration = 0.9
        anim.repeatCount = .infinity
        proxyIconView.layer?.add(anim, forKey: "spin")
    }

    private func stopSpinner() {
        proxyIconView.layer?.removeAnimation(forKey: "spin")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.25).cgColor
        updateIdleAlpha()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.75).cgColor
        updateIdleAlpha()
    }

    override func mouseUp(with event: NSEvent) {
        let loc = convert(event.locationInWindow, from: nil)
        guard bounds.contains(loc) else { return }
        let ipFrame = ipSegment.convert(ipSegment.bounds, to: self)
        if ipFrame.contains(loc) {
            onRefreshIP?()
            return
        }
        let proxyFrame = proxySegment.convert(proxySegment.bounds, to: self)
        if proxyFrame.contains(loc) {
            onToggleProxy?()
        }
    }

    @objc private func prevTapped() { onPreviousProxy?() }
    @objc private func nextTapped() { onNextProxy?() }
}

private final class OTPBannerPillView: NSVisualEffectView {
    var onPaste: ((String) -> Void)?
    var onDismiss: (() -> Void)?

    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "Meta OTP")
    private let codeLabel = NSTextField(labelWithString: "")
    private let pasteButton = NSButton(title: "Paste", target: nil, action: nil)
    private let closeButton = NSButton(title: "", target: nil, action: nil)
    private var currentOTP: String = ""

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        material = .hudWindow
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor.systemGreen.withAlphaComponent(0.55).cgColor

        iconView.image = NSImage(systemSymbolName: "key.fill", accessibilityDescription: "OTP")
        iconView.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        iconView.contentTintColor = .systemGreen

        titleLabel.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        titleLabel.textColor = .secondaryLabelColor

        codeLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .bold)
        codeLabel.textColor = .labelColor
        codeLabel.isSelectable = true

        pasteButton.bezelStyle = .rounded
        pasteButton.controlSize = .mini
        pasteButton.image = NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: "Paste")
        pasteButton.imagePosition = .imageLeading
        pasteButton.target = self
        pasteButton.action = #selector(pasteTapped)

        closeButton.bezelStyle = .inline
        closeButton.isBordered = false
        closeButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Dismiss")
        closeButton.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
        closeButton.contentTintColor = .tertiaryLabelColor
        closeButton.target = self
        closeButton.action = #selector(closeTapped)

        let stack = NSStackView(views: [iconView, titleLabel, codeLabel, pasteButton, closeButton])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(otp: String?) {
        guard let otp, !otp.isEmpty else {
            currentOTP = ""
            guard !isHidden else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.18
                ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
                self.animator().alphaValue = 0.0
            }, completionHandler: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.currentOTP.isEmpty else { return }
                    self.isHidden = true
                    self.alphaValue = 1.0
                }
            })
            return
        }

        let wasHidden = isHidden
        currentOTP = otp
        codeLabel.stringValue = otp
        pasteButton.title = "Paste"
        pasteButton.image = NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: "Paste")

        if wasHidden {
            alphaValue = 0.0
            isHidden = false
            if let layer {
                let spring = CASpringAnimation(keyPath: "transform.translation.y")
                spring.fromValue = -14.0
                spring.toValue = 0.0
                spring.damping = 15
                spring.stiffness = 280
                spring.mass = 0.85
                spring.duration = spring.settlingDuration
                layer.add(spring, forKey: "otpSpring")
            }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                self.animator().alphaValue = 1.0
            }
        }
    }

    @objc private func pasteTapped() {
        guard !currentOTP.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(currentOTP, forType: .string)
        onPaste?(currentOTP)
        pasteButton.title = "Pasted"
        pasteButton.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: "Pasted")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            self?.onDismiss?()
        }
    }

    @objc private func closeTapped() {
        onDismiss?()
    }
}

private final class PageLoadingPillView: NSVisualEffectView {
    private let ringLayer = CAShapeLayer()
    private let ringHost = NSView()
    private let label = NSTextField(labelWithString: "Loading…")
    private var isShowing = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        material = .hudWindow
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 13
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.75).cgColor

        ringHost.wantsLayer = true
        ringHost.translatesAutoresizingMaskIntoConstraints = false

        let path = NSBezierPath(ovalIn: NSRect(x: 1.5, y: 1.5, width: 11, height: 11))
        ringLayer.path = path.cgPath
        ringLayer.fillColor = NSColor.clear.cgColor
        ringLayer.strokeColor = NSColor.controlAccentColor.cgColor
        ringLayer.lineWidth = 1.8
        ringLayer.lineCap = .round
        ringLayer.strokeStart = 0.0
        ringLayer.strokeEnd = 0.72
        ringLayer.frame = CGRect(x: 0, y: 0, width: 14, height: 14)
        ringHost.layer?.addSublayer(ringLayer)

        label.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        label.textColor = .secondaryLabelColor

        let stack = NSStackView(views: [ringHost, label])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            ringHost.widthAnchor.constraint(equalToConstant: 14),
            ringHost.heightAnchor.constraint(equalToConstant: 14),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -11),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(isLoading: Bool, progress: Double, host: String?) {
        let shouldShow = isLoading && progress < 0.75
        if shouldShow {
            let cleanHost = host?.replacingOccurrences(of: "www.", with: "")
            label.stringValue = (cleanHost?.isEmpty == false) ? "Loading \(cleanHost!)…" : "Loading…"
            guard !isShowing else { return }
            isShowing = true
            isHidden = false
            alphaValue = 0.0
            startSpin()
            if let layer {
                let spring = CASpringAnimation(keyPath: "transform.translation.y")
                spring.fromValue = 10.0
                spring.toValue = 0.0
                spring.damping = 16
                spring.stiffness = 280
                spring.mass = 0.85
                spring.duration = spring.settlingDuration
                layer.add(spring, forKey: "loadingSpring")
            }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                self.animator().alphaValue = 1.0
            }
        } else if isShowing {
            isShowing = false
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.20
                ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
                self.animator().alphaValue = 0.0
            }, completionHandler: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, !self.isShowing else { return }
                    self.isHidden = true
                    self.alphaValue = 1.0
                    self.ringLayer.removeAnimation(forKey: "spin")
                }
            })
        }
    }

    private func startSpin() {
        guard ringLayer.animation(forKey: "spin") == nil else { return }
        let anim = CABasicAnimation(keyPath: "transform.rotation.z")
        anim.fromValue = 0
        anim.toValue = -Double.pi * 2.0
        anim.duration = 0.85
        anim.repeatCount = .infinity
        ringLayer.add(anim, forKey: "spin")
    }
}

private final class ZoomControlHUDView: NSVisualEffectView {
    var onZoomIn: (() -> Void)?
    var onZoomOut: (() -> Void)?
    var onReset: (() -> Void)?
    var onShift: ((CGFloat, CGFloat) -> Void)?
    var onTogglePanDrag: ((Bool) -> Void)?

    private let scaleLabel = NSTextField(labelWithString: "100%")
    private let panBtn = NSButton(title: "", target: nil, action: nil)
    private var isPanActive = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        material = .hudWindow
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.75).cgColor

        let outBtn = makeIconBtn("minus.magnifyingglass", tip: "Zoom Out (⌘-)", action: #selector(zoomOutTapped))
        let inBtn = makeIconBtn("plus.magnifyingglass", tip: "Zoom In (⌘+)", action: #selector(zoomInTapped))

        scaleLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        scaleLabel.textColor = .labelColor

        let leftBtn = makeIconBtn("chevron.left", tip: "Shift Left", action: #selector(shiftLeft))
        let upBtn = makeIconBtn("chevron.up", tip: "Shift Up", action: #selector(shiftUp))
        let downBtn = makeIconBtn("chevron.down", tip: "Shift Down", action: #selector(shiftDown))
        let rightBtn = makeIconBtn("chevron.right", tip: "Shift Right", action: #selector(shiftRight))

        panBtn.bezelStyle = .inline
        panBtn.isBordered = false
        panBtn.image = NSImage(systemSymbolName: "hand.raised", accessibilityDescription: "Drag to Shift")
        panBtn.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        panBtn.contentTintColor = .secondaryLabelColor
        panBtn.toolTip = "Drag anywhere on page to shift zoomed area"
        panBtn.target = self
        panBtn.action = #selector(panToggled)

        let resetBtn = NSButton(title: "Reset", target: self, action: #selector(resetTapped))
        resetBtn.bezelStyle = .rounded
        resetBtn.controlSize = .mini

        let div1 = makeDivider()
        let div2 = makeDivider()

        let stack = NSStackView(views: [outBtn, scaleLabel, inBtn, div1, leftBtn, upBtn, downBtn, rightBtn, panBtn, div2, resetBtn])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(scale: CGFloat) {
        let pct = Int((scale * 100).rounded())
        scaleLabel.stringValue = "\(pct)%"
        let shouldShow = scale > 1.02
        if shouldShow && isHidden {
            alphaValue = 0
            isHidden = false
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                self.animator().alphaValue = 1
            }
        } else if !shouldShow && !isHidden {
            isHidden = true
        }
    }

    func setPanMode(_ enabled: Bool) {
        isPanActive = enabled
        panBtn.contentTintColor = enabled ? .controlAccentColor : .secondaryLabelColor
    }

    private func makeIconBtn(_ symbol: String, tip: String, action: Selector) -> NSButton {
        let b = NSButton(title: "", target: self, action: action)
        b.bezelStyle = .inline
        b.isBordered = false
        b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)
        b.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold)
        b.contentTintColor = .secondaryLabelColor
        b.toolTip = tip
        return b
    }

    private func makeDivider() -> NSView {
        let v = NSView()
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.6).cgColor
        v.translatesAutoresizingMaskIntoConstraints = false
        v.widthAnchor.constraint(equalToConstant: 1).isActive = true
        v.heightAnchor.constraint(equalToConstant: 12).isActive = true
        return v
    }

    @objc private func zoomInTapped() { onZoomIn?() }
    @objc private func zoomOutTapped() { onZoomOut?() }
    @objc private func resetTapped() { onReset?() }
    @objc private func shiftLeft() { onShift?(-0.12, 0) }
    @objc private func shiftRight() { onShift?(0.12, 0) }
    @objc private func shiftUp() { onShift?(0, 0.12) }
    @objc private func shiftDown() { onShift?(0, -0.12) }
    @objc private func panToggled() {
        setPanMode(!isPanActive)
        onTogglePanDrag?(isPanActive)
    }
}

private final class ZoomPanOverlayView: NSView {
    var onDragDelta: ((CGFloat, CGFloat) -> Void)?
    private var lastPoint: NSPoint?

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func mouseDown(with event: NSEvent) {
        lastPoint = convert(event.locationInWindow, from: nil)
        NSCursor.closedHand.push()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let prev = lastPoint, bounds.width > 0, bounds.height > 0 else { return }
        let cur = convert(event.locationInWindow, from: nil)
        let dx = -(cur.x - prev.x) / bounds.width
        let dy = -(cur.y - prev.y) / bounds.height
        lastPoint = cur
        onDragDelta?(dx, dy)
    }

    override func mouseUp(with event: NSEvent) {
        lastPoint = nil
        NSCursor.pop()
    }
}
