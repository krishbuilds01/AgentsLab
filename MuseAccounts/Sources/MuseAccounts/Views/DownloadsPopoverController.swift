import AppKit
import Combine
import Foundation

@MainActor
final class DownloadsPopoverController: NSViewController {
    private let downloadManager = DownloadManager.shared
    private var cancellables: Set<AnyCancellable> = []

    private let listStack = NSStackView()
    private let emptyLabel = NSTextField(labelWithString: "No downloads yet.\nFiles save to your selected folder.")
    private let clearButton = NSButton(title: "Clear", target: nil, action: nil)
    private let saveLocationLabel = NSTextField(labelWithString: "")
    private let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        return f
    }()

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 300))
        self.view = root

        let title = NSTextField(labelWithString: "Downloads")
        title.font = NSFont.systemFont(ofSize: 13, weight: .semibold)

        clearButton.bezelStyle = .rounded
        clearButton.controlSize = .small
        clearButton.target = self
        clearButton.action = #selector(clearTapped)

        let openFolderBtn = NSButton(
            image: NSImage(systemSymbolName: "folder", accessibilityDescription: "Open Downloads Folder")!,
            target: self,
            action: #selector(openDownloadsFolderTapped)
        )
        openFolderBtn.isBordered = false
        openFolderBtn.contentTintColor = .secondaryLabelColor
        openFolderBtn.toolTip = "Open Downloads folder in Finder"

        let header = NSStackView(views: [title, NSView(), clearButton, openFolderBtn])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 8
        header.translatesAutoresizingMaskIntoConstraints = false

        let sep = NSBox()
        sep.boxType = .separator
        sep.translatesAutoresizingMaskIntoConstraints = false

        emptyLabel.font = NSFont.systemFont(ofSize: 12)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.maximumNumberOfLines = 2
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false

        listStack.orientation = .vertical
        listStack.alignment = .leading
        listStack.spacing = 6
        listStack.translatesAutoresizingMaskIntoConstraints = false

        let docView = NSView()
        docView.translatesAutoresizingMaskIntoConstraints = false
        docView.addSubview(listStack)

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        scroll.documentView = docView
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let footerSep = NSBox()
        footerSep.boxType = .separator
        footerSep.translatesAutoresizingMaskIntoConstraints = false

        saveLocationLabel.font = NSFont.systemFont(ofSize: 11)
        saveLocationLabel.textColor = .secondaryLabelColor
        saveLocationLabel.lineBreakMode = .byTruncatingMiddle

        let changeFolderBtn = NSButton(title: "Change Folder…", target: self, action: #selector(changeFolderTapped))
        changeFolderBtn.bezelStyle = .rounded
        changeFolderBtn.controlSize = .small

        let footer = NSStackView(views: [saveLocationLabel, NSView(), changeFolderBtn])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = 8
        footer.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(header)
        root.addSubview(sep)
        root.addSubview(scroll)
        root.addSubview(emptyLabel)
        root.addSubview(footerSep)
        root.addSubview(footer)

        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: 340),
            root.heightAnchor.constraint(equalToConstant: 332),

            header.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),

            sep.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 8),
            sep.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            sep.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            scroll.topAnchor.constraint(equalTo: sep.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            scroll.bottomAnchor.constraint(equalTo: footerSep.topAnchor, constant: -8),

            footerSep.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            footerSep.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            footerSep.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -8),

            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -10),

            listStack.topAnchor.constraint(equalTo: docView.topAnchor),
            listStack.leadingAnchor.constraint(equalTo: docView.leadingAnchor),
            listStack.trailingAnchor.constraint(equalTo: docView.trailingAnchor),
            listStack.bottomAnchor.constraint(equalTo: docView.bottomAnchor),
            docView.widthAnchor.constraint(equalTo: scroll.widthAnchor),
            listStack.widthAnchor.constraint(equalTo: docView.widthAnchor),

            emptyLabel.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scroll.centerYAnchor)
        ])
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        downloadManager.$downloads
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)
        downloadManager.$currentDownloadDirectory
            .receive(on: DispatchQueue.main)
            .sink { [weak self] url in
                self?.saveLocationLabel.stringValue = "Save to: \(url.lastPathComponent)"
                self?.saveLocationLabel.toolTip = url.path
            }
            .store(in: &cancellables)
        refresh()
    }

    private func refresh() {
        listStack.arrangedSubviews.forEach {
            listStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }

        let items = downloadManager.downloads
        emptyLabel.isHidden = !items.isEmpty
        clearButton.isHidden = items.isEmpty

        for record in items {
            let row = NSView()
            row.wantsLayer = true
            row.layer?.cornerRadius = 7
            row.layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.5).cgColor
            row.translatesAutoresizingMaskIntoConstraints = false

            let fileIcon = NSImageView()
            let iconImg = NSWorkspace.shared.icon(forFile: record.destinationURL.path)
            iconImg.size = NSSize(width: 24, height: 24)
            fileIcon.image = iconImg
            fileIcon.translatesAutoresizingMaskIntoConstraints = false

            let nameLabel = NSTextField(labelWithString: record.filename)
            nameLabel.font = NSFont.systemFont(ofSize: 12, weight: .medium)
            nameLabel.lineBreakMode = .byTruncatingMiddle

            let subText: String
            let subColor: NSColor
            switch record.status {
            case .downloading:
                let pct = Int((record.progress * 100).rounded())
                if record.totalBytes > 0 {
                    let doneStr = ByteCountFormatter.string(fromByteCount: record.completedBytes, countStyle: .file)
                    let totalStr = ByteCountFormatter.string(fromByteCount: record.totalBytes, countStyle: .file)
                    subText = "Downloading \(pct)% · \(doneStr) / \(totalStr)"
                } else {
                    subText = pct > 0 ? "Downloading \(pct)%…" : "Downloading…"
                }
                subColor = .systemBlue
            case .completed:
                subText = "Completed · \(dateFormatter.string(from: record.startedAt))"
                subColor = .secondaryLabelColor
            case .failed(let msg):
                subText = "Failed · \(msg)"
                subColor = .systemRed
            }

            let subLabel = NSTextField(labelWithString: subText)
            subLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
            subLabel.textColor = subColor
            subLabel.lineBreakMode = .byTruncatingTail

            let textStack = NSStackView(views: [nameLabel, subLabel])
            textStack.orientation = .vertical
            textStack.alignment = .leading
            textStack.spacing = 2

            if record.status == .downloading {
                let bar = NSProgressIndicator()
                bar.style = .bar
                bar.isIndeterminate = (record.totalBytes <= 0 && record.progress <= 0.01)
                bar.minValue = 0
                bar.maxValue = 1
                bar.doubleValue = record.progress
                bar.controlSize = .small
                bar.translatesAutoresizingMaskIntoConstraints = false
                textStack.addArrangedSubview(bar)
                bar.widthAnchor.constraint(equalToConstant: 195).isActive = true
            }

            let folderBtn = NSButton(
                image: NSImage(systemSymbolName: "folder.fill", accessibilityDescription: "Show in Finder")!,
                target: self,
                action: #selector(revealFileTapped(_:))
            )
            folderBtn.isBordered = false
            folderBtn.contentTintColor = .secondaryLabelColor
            folderBtn.toolTip = "Show in Finder"
            folderBtn.isEnabled = (record.status == .completed)
            folderBtn.identifier = NSUserInterfaceItemIdentifier(record.id.uuidString)
            folderBtn.translatesAutoresizingMaskIntoConstraints = false

            let hStack = NSStackView(views: [fileIcon, textStack, NSView(), folderBtn])
            hStack.orientation = .horizontal
            hStack.alignment = .centerY
            hStack.spacing = 8
            hStack.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(hStack)

            NSLayoutConstraint.activate([
                fileIcon.widthAnchor.constraint(equalToConstant: 24),
                fileIcon.heightAnchor.constraint(equalToConstant: 24),
                folderBtn.widthAnchor.constraint(equalToConstant: 22),
                folderBtn.heightAnchor.constraint(equalToConstant: 22),
                hStack.topAnchor.constraint(equalTo: row.topAnchor, constant: 6),
                hStack.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -6),
                hStack.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 8),
                hStack.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -8)
            ])

            listStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true
        }
    }

    @objc private func revealFileTapped(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue,
              let id = UUID(uuidString: raw),
              let record = downloadManager.downloads.first(where: { $0.id == id }) else { return }
        downloadManager.revealInFinder(url: record.destinationURL)
    }

    @objc private func openDownloadsFolderTapped() {
        downloadManager.openDownloadsFolder()
    }

    @objc private func clearTapped() {
        downloadManager.clearHistory()
    }

    @objc private func changeFolderTapped() {
        downloadManager.chooseDownloadDirectory(relativeTo: view.window?.parent ?? view.window)
    }
}
