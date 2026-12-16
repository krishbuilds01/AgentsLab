import AppKit
import Combine
import Foundation

@MainActor
final class PromptDrawerView: NSVisualEffectView, NSSearchFieldDelegate, NSTextFieldDelegate, NSTextViewDelegate {
    private let store: SessionStore
    private var cancellables: Set<AnyCancellable> = []

    var onClose: (() -> Void)?

    private let searchField = NSSearchField()
    private let addContainer = NSView()
    private var isAddingSnippet = false
    private let newTitleField = NSTextField()
    private let newContentView = NSTextView()
    private let notesTitleLabel = NSTextField(labelWithString: "Tab Notes")
    private let notesTextView = NSTextView()
    private var isUpdatingNotesFromStore = false
    private let snippetsStack = NSStackView()

    init(store: SessionStore) {
        self.store = store
        super.init(frame: .zero)
        material = .sidebar
        state = .active
        blendingMode = .withinWindow
        wantsLayer = true

        setupUI()
        bind()
        refreshNotes()
        refreshSnippets()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupUI() {
        let leftBorder = NSView()
        leftBorder.wantsLayer = true
        leftBorder.layer?.backgroundColor = NSColor.separatorColor.cgColor
        leftBorder.translatesAutoresizingMaskIntoConstraints = false
        addSubview(leftBorder)

        // Header
        let headerTitle = NSTextField(labelWithString: "Prompts & Notes")
        headerTitle.font = NSFont.systemFont(ofSize: 13, weight: .semibold)

        let addBtn = NSButton(image: NSImage(systemSymbolName: "plus", accessibilityDescription: "New Prompt")!, target: self, action: #selector(toggleAddTapped))
        addBtn.isBordered = false
        addBtn.contentTintColor = .labelColor
        addBtn.toolTip = "New Prompt Snippet"

        let closeBtn = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close")!, target: self, action: #selector(closeTapped))
        closeBtn.isBordered = false
        closeBtn.contentTintColor = .secondaryLabelColor
        closeBtn.toolTip = "Close Drawer (⌥/)"

        let headerRow = NSStackView(views: [headerTitle, NSView(), addBtn, closeBtn])
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 6
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        addSubview(headerRow)

        // Tab Scratchpad Notes
        notesTitleLabel.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        notesTitleLabel.textColor = .secondaryLabelColor
        notesTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(notesTitleLabel)

        notesTextView.isRichText = false
        notesTextView.font = NSFont.systemFont(ofSize: 11.5)
        notesTextView.drawsBackground = false
        notesTextView.textContainerInset = NSSize(width: 6, height: 6)
        notesTextView.delegate = self

        let notesScroll = NSScrollView()
        notesScroll.hasVerticalScroller = true
        notesScroll.borderType = .noBorder
        notesScroll.drawsBackground = true
        notesScroll.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.55)
        notesScroll.wantsLayer = true
        notesScroll.layer?.cornerRadius = 8
        notesScroll.layer?.borderWidth = 0.5
        notesScroll.layer?.borderColor = NSColor.separatorColor.cgColor
        notesScroll.documentView = notesTextView
        notesScroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(notesScroll)

        // Search
        searchField.placeholderString = "Search prompts…"
        searchField.controlSize = .small
        searchField.delegate = self
        searchField.translatesAutoresizingMaskIntoConstraints = false
        addSubview(searchField)

        // Inline Add Snippet Box (hidden initially)
        addContainer.wantsLayer = true
        addContainer.layer?.cornerRadius = 8
        addContainer.layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.65).cgColor
        addContainer.layer?.borderWidth = 0.5
        addContainer.layer?.borderColor = NSColor.separatorColor.cgColor
        addContainer.isHidden = true
        addContainer.translatesAutoresizingMaskIntoConstraints = false

        newTitleField.placeholderString = "Prompt title…"
        newTitleField.controlSize = .small
        newTitleField.translatesAutoresizingMaskIntoConstraints = false

        newContentView.isRichText = false
        newContentView.font = NSFont.systemFont(ofSize: 11.5)
        newContentView.drawsBackground = false
        newContentView.textContainerInset = NSSize(width: 4, height: 4)

        let newContentScroll = NSScrollView()
        newContentScroll.hasVerticalScroller = true
        newContentScroll.drawsBackground = true
        newContentScroll.backgroundColor = NSColor.textBackgroundColor.withAlphaComponent(0.6)
        newContentScroll.wantsLayer = true
        newContentScroll.layer?.cornerRadius = 6
        newContentScroll.documentView = newContentView
        newContentScroll.translatesAutoresizingMaskIntoConstraints = false

        let cancelAddBtn = NSButton(title: "Cancel", target: self, action: #selector(toggleAddTapped))
        cancelAddBtn.bezelStyle = .rounded
        cancelAddBtn.controlSize = .small
        let saveAddBtn = NSButton(title: "Save", target: self, action: #selector(saveNewSnippetTapped))
        saveAddBtn.bezelStyle = .rounded
        saveAddBtn.controlSize = .small
        saveAddBtn.keyEquivalent = "\r"

        let addActions = NSStackView(views: [NSView(), cancelAddBtn, saveAddBtn])
        addActions.orientation = .horizontal
        addActions.spacing = 6

        let addStack = NSStackView(views: [newTitleField, newContentScroll, addActions])
        addStack.orientation = .vertical
        addStack.alignment = .leading
        addStack.spacing = 6
        addStack.translatesAutoresizingMaskIntoConstraints = false
        addContainer.addSubview(addStack)

        NSLayoutConstraint.activate([
            addStack.topAnchor.constraint(equalTo: addContainer.topAnchor, constant: 8),
            addStack.leadingAnchor.constraint(equalTo: addContainer.leadingAnchor, constant: 8),
            addStack.trailingAnchor.constraint(equalTo: addContainer.trailingAnchor, constant: -8),
            addStack.bottomAnchor.constraint(equalTo: addContainer.bottomAnchor, constant: -8),
            newTitleField.widthAnchor.constraint(equalTo: addStack.widthAnchor),
            newContentScroll.widthAnchor.constraint(equalTo: addStack.widthAnchor),
            newContentScroll.heightAnchor.constraint(equalToConstant: 68),
            addActions.widthAnchor.constraint(equalTo: addStack.widthAnchor)
        ])

        // Snippets Scroll
        snippetsStack.orientation = .vertical
        snippetsStack.alignment = .leading
        snippetsStack.spacing = 8
        snippetsStack.translatesAutoresizingMaskIntoConstraints = false

        let snippetsScroll = NSScrollView()
        snippetsScroll.hasVerticalScroller = true
        snippetsScroll.drawsBackground = false
        snippetsScroll.borderType = .noBorder
        snippetsScroll.translatesAutoresizingMaskIntoConstraints = false

        let docView = NSView()
        docView.translatesAutoresizingMaskIntoConstraints = false
        docView.addSubview(addContainer)
        docView.addSubview(snippetsStack)
        snippetsScroll.documentView = docView
        addSubview(snippetsScroll)

        let bodyStack = NSStackView(views: [addContainer, snippetsStack])
        bodyStack.orientation = .vertical
        bodyStack.alignment = .leading
        bodyStack.spacing = 10
        bodyStack.translatesAutoresizingMaskIntoConstraints = false
        docView.addSubview(bodyStack)

        NSLayoutConstraint.activate([
            leftBorder.leadingAnchor.constraint(equalTo: leadingAnchor),
            leftBorder.topAnchor.constraint(equalTo: topAnchor),
            leftBorder.bottomAnchor.constraint(equalTo: bottomAnchor),
            leftBorder.widthAnchor.constraint(equalToConstant: 0.75),

            headerRow.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            headerRow.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            headerRow.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),

            notesTitleLabel.topAnchor.constraint(equalTo: headerRow.bottomAnchor, constant: 12),
            notesTitleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            notesTitleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),

            notesScroll.topAnchor.constraint(equalTo: notesTitleLabel.bottomAnchor, constant: 5),
            notesScroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            notesScroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            notesScroll.heightAnchor.constraint(equalToConstant: 78),

            searchField.topAnchor.constraint(equalTo: notesScroll.bottomAnchor, constant: 12),
            searchField.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            searchField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),

            snippetsScroll.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 10),
            snippetsScroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            snippetsScroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            snippetsScroll.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),

            bodyStack.topAnchor.constraint(equalTo: docView.topAnchor),
            bodyStack.leadingAnchor.constraint(equalTo: docView.leadingAnchor),
            bodyStack.trailingAnchor.constraint(equalTo: docView.trailingAnchor),
            bodyStack.bottomAnchor.constraint(equalTo: docView.bottomAnchor),
            bodyStack.widthAnchor.constraint(equalTo: snippetsScroll.widthAnchor),
            addContainer.widthAnchor.constraint(equalTo: bodyStack.widthAnchor),
            snippetsStack.widthAnchor.constraint(equalTo: bodyStack.widthAnchor)
        ])
    }

    private func bind() {
        store.$selectedTabID
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshNotes() }
            .store(in: &cancellables)

        store.$promptSnippets
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshSnippets() }
            .store(in: &cancellables)
    }

    private func refreshNotes() {
        isUpdatingNotesFromStore = true
        if let tab = store.selectedTab {
            notesTitleLabel.stringValue = "Notes · \(tab.displayName)"
            if notesTextView.string != tab.notes {
                notesTextView.string = tab.notes
            }
            notesTextView.isEditable = true
        } else {
            notesTitleLabel.stringValue = "Tab Notes"
            notesTextView.string = ""
            notesTextView.isEditable = false
        }
        isUpdatingNotesFromStore = false
    }

    func textDidChange(_ notification: Notification) {
        guard (notification.object as? NSTextView) === notesTextView,
              !isUpdatingNotesFromStore,
              let tabID = store.selectedTabID else { return }
        store.updateTabNotes(tabID: tabID, notes: notesTextView.string)
    }

    func controlTextDidChange(_ obj: Notification) {
        if (obj.object as? NSSearchField) === searchField {
            refreshSnippets()
        }
    }

    private func refreshSnippets() {
        snippetsStack.arrangedSubviews.forEach {
            snippetsStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }

        let q = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let items = store.promptSnippets.filter {
            q.isEmpty || $0.title.lowercased().contains(q) || $0.content.lowercased().contains(q)
        }

        if items.isEmpty {
            let empty = NSTextField(labelWithString: q.isEmpty ? "No prompts yet. Click + to add one." : "No matching prompts.")
            empty.font = NSFont.systemFont(ofSize: 11.5)
            empty.textColor = .secondaryLabelColor
            snippetsStack.addArrangedSubview(empty)
            return
        }

        for snippet in items {
            let card = NSView()
            card.wantsLayer = true
            card.layer?.cornerRadius = 8
            card.layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.55).cgColor
            card.layer?.borderWidth = 0.5
            card.layer?.borderColor = NSColor.separatorColor.cgColor
            card.translatesAutoresizingMaskIntoConstraints = false

            let title = NSTextField(labelWithString: snippet.title)
            title.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
            title.lineBreakMode = .byTruncatingTail

            let body = NSTextField(wrappingLabelWithString: snippet.content)
            body.font = NSFont.systemFont(ofSize: 11)
            body.textColor = .secondaryLabelColor
            body.maximumNumberOfLines = 3
            body.lineBreakMode = .byTruncatingTail

            let insertBtn = NSButton(title: "Insert", target: self, action: #selector(insertSnippetTapped(_:)))
            insertBtn.bezelStyle = .rounded
            insertBtn.controlSize = .mini
            insertBtn.identifier = NSUserInterfaceItemIdentifier(snippet.id.uuidString)

            let copyBtn = NSButton(title: "Copy", target: self, action: #selector(copySnippetTapped(_:)))
            copyBtn.bezelStyle = .rounded
            copyBtn.controlSize = .mini
            copyBtn.identifier = NSUserInterfaceItemIdentifier(snippet.id.uuidString)

            let delBtn = NSButton(image: NSImage(systemSymbolName: "trash", accessibilityDescription: "Delete")!, target: self, action: #selector(deleteSnippetTapped(_:)))
            delBtn.isBordered = false
            delBtn.contentTintColor = .tertiaryLabelColor
            delBtn.identifier = NSUserInterfaceItemIdentifier(snippet.id.uuidString)

            let btnRow = NSStackView(views: [insertBtn, copyBtn, NSView(), delBtn])
            btnRow.orientation = .horizontal
            btnRow.alignment = .centerY
            btnRow.spacing = 6

            let v = NSStackView(views: [title, body, btnRow])
            v.orientation = .vertical
            v.alignment = .leading
            v.spacing = 5
            v.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(v)

            NSLayoutConstraint.activate([
                v.topAnchor.constraint(equalTo: card.topAnchor, constant: 8),
                v.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 9),
                v.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -9),
                v.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -8),
                btnRow.widthAnchor.constraint(equalTo: v.widthAnchor)
            ])

            snippetsStack.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: snippetsStack.widthAnchor).isActive = true
        }
    }

    @objc private func toggleAddTapped() {
        isAddingSnippet.toggle()
        addContainer.isHidden = !isAddingSnippet
        if isAddingSnippet {
            newTitleField.stringValue = ""
            newContentView.string = ""
            window?.makeFirstResponder(newTitleField)
        }
    }

    @objc private func saveNewSnippetTapped() {
        let title = newTitleField.stringValue
        let content = newContentView.string
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        store.addPromptSnippet(title: title, content: content)
        isAddingSnippet = false
        addContainer.isHidden = true
    }

    @objc private func insertSnippetTapped(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue,
              let id = UUID(uuidString: raw),
              let snippet = store.promptSnippets.first(where: { $0.id == id }) else { return }
        store.activeController?.insertPromptText(snippet.content)
    }

    @objc private func copySnippetTapped(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue,
              let id = UUID(uuidString: raw),
              let snippet = store.promptSnippets.first(where: { $0.id == id }) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(snippet.content, forType: .string)
        let prev = sender.title
        sender.title = "Copied"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            sender.title = prev
        }
    }

    @objc private func deleteSnippetTapped(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue,
              let id = UUID(uuidString: raw) else { return }
        store.removePromptSnippet(id: id)
    }

    @objc private func closeTapped() {
        onClose?()
    }
}
