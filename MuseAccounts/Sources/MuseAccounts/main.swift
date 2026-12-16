import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var store: SessionStore!
    private var windowController: MainWindowController!
    private var tabsMenu: NSMenu?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)

        store = SessionStore()
        windowController = MainWindowController(store: store)
        setupMenuBar()
        windowController.showWindow(nil)
        windowController.window?.makeKeyAndOrderFront(nil)
        windowController.window?.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        windowController.showWindow(nil)
        windowController.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        store.saveNow(sync: true)
        TunnelManager.shared.stopAllTunnels()
    }

    private func setupMenuBar() {
        let mainMenu = NSMenu()

        // App menu
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Agents Lab", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Agents Lab", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = NSMenuItem(title: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(hideOthers)
        appMenu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Agents Lab", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // File menu
        let fileMenuItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        let newTab = NSMenuItem(title: "New Muse AI Tab", action: #selector(newTabAction), keyEquivalent: "t")
        newTab.target = self
        fileMenu.addItem(newTab)

        let newCategory = NSMenuItem(title: "New Category…", action: #selector(newCategoryAction), keyEquivalent: "N")
        newCategory.keyEquivalentModifierMask = [.command, .shift]
        newCategory.target = self
        fileMenu.addItem(newCategory)

        let sessionsPanel = NSMenuItem(title: "Sessions, Export/Import & Downloads…", action: #selector(openSessionsAction), keyEquivalent: ",")
        sessionsPanel.target = self
        fileMenu.addItem(sessionsPanel)

        fileMenu.addItem(.separator())

        let pinTab = NSMenuItem(title: "Pin / Unpin Tab", action: #selector(pinTabAction), keyEquivalent: "")
        pinTab.target = self
        fileMenu.addItem(pinTab)

        let renameTab = NSMenuItem(title: "Rename Tab…", action: #selector(renameTabAction), keyEquivalent: "")
        renameTab.target = self
        fileMenu.addItem(renameTab)

        let deleteTab = NSMenuItem(title: "Delete Tab…", action: #selector(deleteTabAction), keyEquivalent: "\u{08}")
        deleteTab.keyEquivalentModifierMask = [.command]
        deleteTab.target = self
        fileMenu.addItem(deleteTab)

        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileMenuItem.submenu = fileMenu
        mainMenu.addItem(fileMenuItem)

        // Edit menu (required for Cmd+C/V/X/A/Z inside WKWebView)
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redo)
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        // Navigate menu
        let navMenuItem = NSMenuItem()
        let navMenu = NSMenu(title: "Navigate")
        let back = NSMenuItem(title: "Back", action: #selector(backAction), keyEquivalent: "[")
        back.target = self
        navMenu.addItem(back)

        let forward = NSMenuItem(title: "Forward", action: #selector(forwardAction), keyEquivalent: "]")
        forward.target = self
        navMenu.addItem(forward)

        let reload = NSMenuItem(title: "Reload", action: #selector(reloadAction), keyEquivalent: "r")
        reload.target = self
        navMenu.addItem(reload)

        let home = NSMenuItem(title: "Go to muse.ai", action: #selector(homeAction), keyEquivalent: "")
        home.target = self
        navMenu.addItem(home)

        navMenu.addItem(.separator())

        let toggleSidebar = NSMenuItem(title: "Toggle Sidebar", action: #selector(toggleSidebarAction), keyEquivalent: "\\")
        toggleSidebar.target = self
        navMenu.addItem(toggleSidebar)

        let promptDrawer = NSMenuItem(title: "Prompt & Snippet Drawer", action: #selector(promptDrawerAction), keyEquivalent: "/")
        promptDrawer.keyEquivalentModifierMask = [.option]
        promptDrawer.target = self
        navMenu.addItem(promptDrawer)

        navMenu.addItem(.separator())

        let zoomIn = NSMenuItem(title: "Zoom In", action: #selector(zoomInAction), keyEquivalent: "=")
        zoomIn.target = self
        navMenu.addItem(zoomIn)

        let zoomOut = NSMenuItem(title: "Zoom Out", action: #selector(zoomOutAction), keyEquivalent: "-")
        zoomOut.target = self
        navMenu.addItem(zoomOut)

        let zoomReset = NSMenuItem(title: "Reset Zoom", action: #selector(zoomResetAction), keyEquivalent: "0")
        zoomReset.target = self
        navMenu.addItem(zoomReset)

        navMenuItem.submenu = navMenu
        mainMenu.addItem(navMenuItem)

        // Tabs menu (Cmd+1 .. Cmd+9)
        let tabsMenuItem = NSMenuItem()
        let tMenu = NSMenu(title: "Tabs")
        for i in 1...9 {
            let item = NSMenuItem(title: "Switch to Tab \(i)", action: #selector(selectTabByNumber(_:)), keyEquivalent: "\(i)")
            item.tag = i - 1
            item.target = self
            tMenu.addItem(item)
        }
        self.tabsMenu = tMenu
        tabsMenuItem.submenu = tMenu
        mainMenu.addItem(tabsMenuItem)

        // Window menu
        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
        NSApp.windowsMenu = windowMenu
    }

    @objc private func newTabAction() {
        let catID = store.selectedTab?.isPinned == false ? store.selectedTab?.categoryID : nil
        windowController.promptNewTab(inCategory: catID)
    }

    @objc private func newCategoryAction() {
        windowController.promptNewCategory()
    }

    @objc private func openSessionsAction() {
        windowController.openSessionsPanel()
    }

    @objc private func pinTabAction() {
        if let tab = store.selectedTab {
            store.togglePin(tabID: tab.id)
        }
    }

    @objc private func renameTabAction() {
        windowController.renameCurrentTab()
    }

    @objc private func deleteTabAction() {
        windowController.deleteCurrentTab()
    }

    @objc private func backAction() {
        store.activeController?.goBack()
    }

    @objc private func forwardAction() {
        store.activeController?.goForward()
    }

    @objc private func reloadAction() {
        store.activeController?.reloadOrStop()
    }

    @objc private func homeAction() {
        store.activeController?.navigateHome()
    }

    @objc private func toggleSidebarAction() {
        windowController.toggleSidebar()
    }

    @objc private func promptDrawerAction() {
        windowController.togglePromptDrawer()
    }

    @objc private func zoomInAction() {
        store.activeController?.zoomIn()
    }

    @objc private func zoomOutAction() {
        store.activeController?.zoomOut()
    }

    @objc private func zoomResetAction() {
        store.activeController?.resetZoom()
    }

    @objc private func selectTabByNumber(_ sender: NSMenuItem) {
        store.selectTab(at: sender.tag)
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
