import AppKit
import Combine
import Foundation

@MainActor
final class TunnelManagerSheetController: NSWindowController {
    private let store: SessionStore
    private let tunnelManager = TunnelManager.shared
    private var cancellables: Set<AnyCancellable> = []

    private let sshStack = NSStackView()
    private let sshEmptyLabel = NSTextField(labelWithString: "No SSH tunnels saved yet. Add a free US/EU VPS (Oracle Cloud, AWS, etc.) to create a private per-tab SOCKS5 proxy.")
    private let tailscaleStack = NSStackView()
    private let tailscaleStatusLabel = NSTextField(labelWithString: "Checking Tailscale…")
    private let tailscaleClearBtn = NSButton(title: "Clear Exit Node", target: nil, action: nil)

    private let labelField = NSTextField()
    private let hostField = NSTextField()
    private let userField = NSTextField()
    private let portField = NSTextField()
    private let keyField = NSTextField()

    init(store: SessionStore) {
        self.store = store

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 580, height: 620),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "SSH & Tailscale Tunnels"
        window.isReleasedWhenClosed = false
        super.init(window: window)

        setupUI()
        bind()
        refreshSSHList()
        Task { await tunnelManager.refreshTailscaleExitNodes() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupUI() {
        guard let root = window?.contentView else { return }

        let main = NSStackView()
        main.orientation = .vertical
        main.alignment = .leading
        main.spacing = 14
        main.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(main)

        NSLayoutConstraint.activate([
            main.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),
            main.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            main.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            main.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -18)
        ])

        // 1. SSH Tunnels List
        let sshTitle = NSTextField(labelWithString: "SSH SOCKS5 Tunnels (Per-Tab Private IP)")
        sshTitle.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        main.addArrangedSubview(sshTitle)

        sshEmptyLabel.font = NSFont.systemFont(ofSize: 11.5)
        sshEmptyLabel.textColor = .secondaryLabelColor
        sshEmptyLabel.maximumNumberOfLines = 2
        sshEmptyLabel.preferredMaxLayoutWidth = 530

        sshStack.orientation = .vertical
        sshStack.alignment = .leading
        sshStack.spacing = 6
        sshStack.translatesAutoresizingMaskIntoConstraints = false

        let sshScroll = NSScrollView()
        sshScroll.hasVerticalScroller = true
        sshScroll.borderType = .bezelBorder
        sshScroll.drawsBackground = true
        sshScroll.translatesAutoresizingMaskIntoConstraints = false
        let sshDoc = NSView()
        sshDoc.translatesAutoresizingMaskIntoConstraints = false
        sshDoc.addSubview(sshStack)
        sshDoc.addSubview(sshEmptyLabel)
        sshEmptyLabel.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            sshStack.topAnchor.constraint(equalTo: sshDoc.topAnchor, constant: 8),
            sshStack.leadingAnchor.constraint(equalTo: sshDoc.leadingAnchor, constant: 8),
            sshStack.trailingAnchor.constraint(equalTo: sshDoc.trailingAnchor, constant: -8),
            sshStack.bottomAnchor.constraint(equalTo: sshDoc.bottomAnchor, constant: -8),
            sshEmptyLabel.centerYAnchor.constraint(equalTo: sshDoc.centerYAnchor),
            sshEmptyLabel.leadingAnchor.constraint(equalTo: sshDoc.leadingAnchor, constant: 12),
            sshEmptyLabel.trailingAnchor.constraint(equalTo: sshDoc.trailingAnchor, constant: -12),
            sshDoc.widthAnchor.constraint(equalToConstant: 540)
        ])
        sshScroll.documentView = sshDoc
        main.addArrangedSubview(sshScroll)
        NSLayoutConstraint.activate([
            sshScroll.widthAnchor.constraint(equalTo: main.widthAnchor),
            sshScroll.heightAnchor.constraint(equalToConstant: 140)
        ])

        // Add SSH Tunnel form
        let formBox = NSBox()
        formBox.boxType = .custom
        formBox.cornerRadius = 8
        formBox.borderWidth = 0.5
        formBox.borderColor = .separatorColor
        formBox.fillColor = NSColor.controlBackgroundColor.withAlphaComponent(0.55)
        formBox.contentViewMargins = NSSize(width: 10, height: 10)
        formBox.translatesAutoresizingMaskIntoConstraints = false

        labelField.placeholderString = "Label (e.g. US Oracle)"
        hostField.placeholderString = "Host / IP (e.g. 129.146.x.x)"
        userField.placeholderString = "Username (e.g. ubuntu)"
        portField.placeholderString = "22"
        portField.stringValue = "22"
        keyField.placeholderString = "SSH Key path (optional, e.g. ~/.ssh/id_ed25519)"

        let row1 = NSStackView(views: [labelField, hostField])
        row1.orientation = .horizontal
        row1.distribution = .fillEqually
        row1.spacing = 8

        let row2 = NSStackView(views: [userField, portField])
        row2.orientation = .horizontal
        row2.spacing = 8
        portField.widthAnchor.constraint(equalToConstant: 70).isActive = true

        let browseBtn = NSButton(title: "Key…", target: self, action: #selector(browseKeyTapped))
        browseBtn.bezelStyle = .rounded
        browseBtn.controlSize = .small
        let addBtn = NSButton(title: "Add Tunnel", target: self, action: #selector(addTunnelTapped))
        addBtn.bezelStyle = .rounded
        addBtn.keyEquivalent = "\r"

        let row3 = NSStackView(views: [keyField, browseBtn, addBtn])
        row3.orientation = .horizontal
        row3.spacing = 8

        let formStack = NSStackView(views: [row1, row2, row3])
        formStack.orientation = .vertical
        formStack.alignment = .leading
        formStack.spacing = 7
        formStack.translatesAutoresizingMaskIntoConstraints = false
        formBox.contentView?.addSubview(formStack)
        if let cv = formBox.contentView {
            NSLayoutConstraint.activate([
                formStack.topAnchor.constraint(equalTo: cv.topAnchor, constant: 10),
                formStack.leadingAnchor.constraint(equalTo: cv.leadingAnchor, constant: 10),
                formStack.trailingAnchor.constraint(equalTo: cv.trailingAnchor, constant: -10),
                formStack.bottomAnchor.constraint(equalTo: cv.bottomAnchor, constant: -10),
                row1.widthAnchor.constraint(equalTo: formStack.widthAnchor),
                row2.widthAnchor.constraint(equalTo: formStack.widthAnchor),
                row3.widthAnchor.constraint(equalTo: formStack.widthAnchor)
            ])
        }
        main.addArrangedSubview(formBox)
        formBox.widthAnchor.constraint(equalTo: main.widthAnchor).isActive = true

        // 2. Tailscale Exit Nodes
        let tsHeader = NSStackView()
        tsHeader.orientation = .horizontal
        tsHeader.alignment = .centerY
        tsHeader.spacing = 8

        let tsTitle = NSTextField(labelWithString: "Tailscale Exit Nodes (System-Wide)")
        tsTitle.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        let tsRefreshBtn = NSButton(title: "Refresh", target: self, action: #selector(refreshTailscaleTapped))
        tsRefreshBtn.bezelStyle = .rounded
        tsRefreshBtn.controlSize = .small
        tailscaleClearBtn.bezelStyle = .rounded
        tailscaleClearBtn.controlSize = .small
        tailscaleClearBtn.target = self
        tailscaleClearBtn.action = #selector(clearTailscaleExitTapped)

        tsHeader.addArrangedSubview(tsTitle)
        tsHeader.addArrangedSubview(NSView())
        tsHeader.addArrangedSubview(tailscaleClearBtn)
        tsHeader.addArrangedSubview(tsRefreshBtn)
        main.addArrangedSubview(tsHeader)
        tsHeader.widthAnchor.constraint(equalTo: main.widthAnchor).isActive = true

        tailscaleStatusLabel.font = NSFont.systemFont(ofSize: 11.5)
        tailscaleStatusLabel.textColor = .secondaryLabelColor
        main.addArrangedSubview(tailscaleStatusLabel)

        tailscaleStack.orientation = .vertical
        tailscaleStack.alignment = .leading
        tailscaleStack.spacing = 6
        tailscaleStack.translatesAutoresizingMaskIntoConstraints = false

        let tsScroll = NSScrollView()
        tsScroll.hasVerticalScroller = true
        tsScroll.borderType = .bezelBorder
        tsScroll.drawsBackground = true
        tsScroll.translatesAutoresizingMaskIntoConstraints = false
        let tsDoc = NSView()
        tsDoc.translatesAutoresizingMaskIntoConstraints = false
        tsDoc.addSubview(tailscaleStack)
        NSLayoutConstraint.activate([
            tailscaleStack.topAnchor.constraint(equalTo: tsDoc.topAnchor, constant: 8),
            tailscaleStack.leadingAnchor.constraint(equalTo: tsDoc.leadingAnchor, constant: 8),
            tailscaleStack.trailingAnchor.constraint(equalTo: tsDoc.trailingAnchor, constant: -8),
            tailscaleStack.bottomAnchor.constraint(equalTo: tsDoc.bottomAnchor, constant: -8),
            tsDoc.widthAnchor.constraint(equalToConstant: 540)
        ])
        tsScroll.documentView = tsDoc
        main.addArrangedSubview(tsScroll)
        NSLayoutConstraint.activate([
            tsScroll.widthAnchor.constraint(equalTo: main.widthAnchor),
            tsScroll.heightAnchor.constraint(equalToConstant: 120)
        ])

        // Footer
        let footer = NSStackView()
        footer.orientation = .horizontal
        let doneBtn = NSButton(title: "Done", target: self, action: #selector(doneTapped))
        doneBtn.bezelStyle = .rounded
        footer.addArrangedSubview(NSView())
        footer.addArrangedSubview(doneBtn)
        main.addArrangedSubview(footer)
        footer.widthAnchor.constraint(equalTo: main.widthAnchor).isActive = true
    }

    private func bind() {
        store.$sshTunnels
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshSSHList() }
            .store(in: &cancellables)

        tunnelManager.$tunnelStates
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshSSHList() }
            .store(in: &cancellables)

        tunnelManager.$tailscaleExitNodes
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshTailscaleList() }
            .store(in: &cancellables)

        tunnelManager.$tailscaleStatusMessage
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshTailscaleList() }
            .store(in: &cancellables)
    }

    private func refreshSSHList() {
        sshStack.arrangedSubviews.forEach {
            sshStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        let tunnels = store.sshTunnels
        sshEmptyLabel.isHidden = !tunnels.isEmpty

        for tunnel in tunnels {
            let state = tunnelManager.state(for: tunnel.id)
            let row = NSStackView()
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 8

            let dot = NSView()
            dot.wantsLayer = true
            dot.layer?.cornerRadius = 4
            switch state {
            case .connected: dot.layer?.backgroundColor = NSColor.systemGreen.cgColor
            case .connecting: dot.layer?.backgroundColor = NSColor.systemOrange.cgColor
            case .error: dot.layer?.backgroundColor = NSColor.systemRed.cgColor
            case .stopped: dot.layer?.backgroundColor = NSColor.tertiaryLabelColor.cgColor
            }
            dot.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                dot.widthAnchor.constraint(equalToConstant: 8),
                dot.heightAnchor.constraint(equalToConstant: 8)
            ])

            let title = NSTextField(labelWithString: "\(tunnel.label)  (\(tunnel.username)@\(tunnel.host):\(tunnel.sshPort) → :\(tunnel.localSocksPort))")
            title.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
            title.lineBreakMode = .byTruncatingMiddle

            let status = NSTextField(labelWithString: state.statusText)
            status.font = NSFont.systemFont(ofSize: 11)
            status.textColor = state.isConnected ? .systemGreen : .secondaryLabelColor

            let applyBtn = NSButton(
                title: state.isConnected ? "Apply to Tab" : (state.isConnecting ? "Connecting…" : "Connect & Apply"),
                target: self,
                action: #selector(connectAndApplyTapped(_:))
            )
            applyBtn.bezelStyle = .rounded
            applyBtn.controlSize = .small
            applyBtn.isEnabled = !state.isConnecting && store.selectedTabID != nil
            applyBtn.identifier = NSUserInterfaceItemIdentifier(tunnel.id.uuidString)

            let stopBtn = NSButton(title: "Stop", target: self, action: #selector(stopTunnelTapped(_:)))
            stopBtn.bezelStyle = .rounded
            stopBtn.controlSize = .small
            stopBtn.isHidden = !(state.isConnected || state.isConnecting)
            stopBtn.identifier = NSUserInterfaceItemIdentifier(tunnel.id.uuidString)

            let delBtn = NSButton(title: "Delete", target: self, action: #selector(deleteTunnelTapped(_:)))
            delBtn.bezelStyle = .rounded
            delBtn.controlSize = .small
            delBtn.identifier = NSUserInterfaceItemIdentifier(tunnel.id.uuidString)

            row.addArrangedSubview(dot)
            row.addArrangedSubview(title)
            row.addArrangedSubview(NSView())
            row.addArrangedSubview(status)
            row.addArrangedSubview(applyBtn)
            row.addArrangedSubview(stopBtn)
            row.addArrangedSubview(delBtn)

            sshStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: sshStack.widthAnchor).isActive = true
        }
    }

    private func refreshTailscaleList() {
        tailscaleStack.arrangedSubviews.forEach {
            tailscaleStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }

        let nodes = tunnelManager.tailscaleExitNodes
        let hasActive = nodes.contains(where: \.isActive)
        tailscaleClearBtn.isEnabled = hasActive
        tailscaleStatusLabel.stringValue = tunnelManager.tailscaleStatusMessage
            ?? (hasActive ? "Tailscale exit node active." : "\(nodes.count) exit node(s) available.")

        for node in nodes {
            let row = NSStackView()
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 8

            let dot = NSView()
            dot.wantsLayer = true
            dot.layer?.cornerRadius = 4
            dot.layer?.backgroundColor = (node.isActive ? NSColor.systemBlue : (node.isOnline ? NSColor.systemGreen : NSColor.tertiaryLabelColor)).cgColor
            dot.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                dot.widthAnchor.constraint(equalToConstant: 8),
                dot.heightAnchor.constraint(equalToConstant: 8)
            ])

            let loc = node.locationLabel.isEmpty ? node.ip : "\(node.locationLabel) · \(node.ip)"
            let label = NSTextField(labelWithString: "\(node.hostName)  (\(loc))")
            label.font = NSFont.systemFont(ofSize: 11.5, weight: node.isActive ? .semibold : .regular)

            let useBtn = NSButton(
                title: node.isActive ? "Active" : "Use Exit Node",
                target: self,
                action: #selector(useTailscaleNodeTapped(_:))
            )
            useBtn.bezelStyle = .rounded
            useBtn.controlSize = .small
            useBtn.isEnabled = !node.isActive && node.isOnline && !node.ip.isEmpty
            useBtn.identifier = NSUserInterfaceItemIdentifier(node.ip)

            row.addArrangedSubview(dot)
            row.addArrangedSubview(label)
            row.addArrangedSubview(NSView())
            row.addArrangedSubview(useBtn)

            tailscaleStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: tailscaleStack.widthAnchor).isActive = true
        }
    }

    @objc private func browseKeyTapped() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".ssh")
        panel.beginSheetModal(for: window) { [weak self] resp in
            guard resp == .OK, let url = panel.url else { return }
            self?.keyField.stringValue = url.path
        }
    }

    @objc private func addTunnelTapped() {
        let host = hostField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let user = userField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, !user.isEmpty else { return }
        let labelRaw = labelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = labelRaw.isEmpty ? host : labelRaw
        let port = UInt16(portField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 22
        let keyRaw = keyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let tunnel = SSHTunnelConfig(
            label: label,
            host: host,
            sshPort: port,
            username: user,
            identityFilePath: keyRaw.isEmpty ? nil : keyRaw,
            localSocksPort: store.nextAvailableSocksPort()
        )
        store.addSSHTunnel(tunnel)
        labelField.stringValue = ""
        hostField.stringValue = ""
        userField.stringValue = ""
        keyField.stringValue = ""
    }

    @objc private func connectAndApplyTapped(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue,
              let id = UUID(uuidString: raw),
              let tunnel = store.sshTunnels.first(where: { $0.id == id }),
              let tabID = store.selectedTabID else { return }
        Task {
            let ok = await store.applySSHTunnel(tunnel, to: tabID)
            if ok {
                store.existingController(for: tabID)?.refreshIPStatus()
            }
        }
    }

    @objc private func stopTunnelTapped(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue, let id = UUID(uuidString: raw) else { return }
        tunnelManager.stopTunnel(id: id)
    }

    @objc private func deleteTunnelTapped(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue, let id = UUID(uuidString: raw) else { return }
        store.removeSSHTunnel(id: id)
    }

    @objc private func refreshTailscaleTapped() {
        Task { await tunnelManager.refreshTailscaleExitNodes() }
    }

    @objc private func clearTailscaleExitTapped() {
        Task {
            _ = await tunnelManager.setTailscaleExitNode("")
            store.activeController?.refreshIPStatus()
        }
    }

    @objc private func useTailscaleNodeTapped(_ sender: NSButton) {
        guard let ip = sender.identifier?.rawValue, !ip.isEmpty else { return }
        Task {
            _ = await tunnelManager.setTailscaleExitNode(ip)
            store.activeController?.refreshIPStatus()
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
