import SwiftUI

struct TabsManagerSheet: View {
    @ObservedObject var store: SessionStore
    @Environment(\.dismiss) private var dismiss

    @State private var showNewTab = false
    @State private var showNewCategory = false
    @State private var newTabName = ""
    @State private var newTabURL = TabSession.defaultURLString
    @State private var newTabLabel = ""
    @State private var newTabLocation: LocationPreset = .newYork
    @State private var newTabCategoryID: UUID?
    @State private var newCatName = ""
    @State private var newCatColor: CategoryColor = .blue

    var body: some View {
        NavigationStack {
            List {
                if !store.pinnedTabs.isEmpty {
                    Section("Pinned") {
                        ForEach(store.pinnedTabs) { tab in tabRow(tab) }
                    }
                }

                ForEach(store.categories) { cat in
                    let catTabs = store.tabs(inCategory: cat.id)
                    Section {
                        if !cat.isCollapsed {
                            ForEach(catTabs) { tab in tabRow(tab) }
                        }
                    } header: {
                        HStack {
                            Circle().fill(cat.color.color).frame(width: 8, height: 8)
                            Text(cat.name)
                            Spacer()
                            Text("\(catTabs.count)").foregroundStyle(.secondary)
                            Button {
                                withAnimation { store.toggleCategoryCollapsed(id: cat.id) }
                            } label: {
                                Image(systemName: cat.isCollapsed ? "chevron.right" : "chevron.down")
                                    .font(.caption.weight(.semibold))
                            }
                        }
                    }
                }

                if !store.uncategorizedTabs.isEmpty {
                    Section("Tabs") {
                        ForEach(store.uncategorizedTabs) { tab in tabRow(tab) }
                    }
                }
            }
            .navigationTitle("Tabs (\(store.tabs.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") { dismiss() }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        showNewCategory = true
                    } label: {
                        Image(systemName: "folder.badge.plus")
                    }
                    Button {
                        newTabName = ""
                        newTabURL = TabSession.defaultURLString
                        newTabLabel = ""
                        showNewTab = true
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(isPresented: $showNewTab) {
                NavigationStack {
                    Form {
                        Section("Tab Info") {
                            TextField("Tab Name (e.g. M1)", text: $newTabName)
                            TextField("URL", text: $newTabURL)
                                .keyboardType(.URL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            TextField("Hover Label / Email (optional)", text: $newTabLabel)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                        Section("Location & Category") {
                            Picker("Browser Location", selection: $newTabLocation) {
                                ForEach(LocationPreset.allCases, id: \.self) { preset in
                                    Text(preset.displayName).tag(preset)
                                }
                            }
                            Picker("Category", selection: $newTabCategoryID) {
                                Text("None").tag(Optional<UUID>.none)
                                ForEach(store.categories) { cat in
                                    Text(cat.name).tag(Optional(cat.id))
                                }
                            }
                        }
                    }
                    .navigationTitle("New Isolated Tab")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { showNewTab = false }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Create") {
                                store.createTab(
                                    name: newTabName,
                                    urlString: newTabURL,
                                    hoverLabel: newTabLabel,
                                    categoryID: newTabCategoryID,
                                    locationPreset: newTabLocation
                                )
                                showNewTab = false
                                dismiss()
                            }
                        }
                    }
                }
            }
            .alert("New Category", isPresented: $showNewCategory) {
                TextField("Category name", text: $newCatName)
                Button("Create") {
                    store.createCategory(name: newCatName, color: newCatColor)
                    newCatName = ""
                }
                Button("Cancel", role: .cancel) { newCatName = "" }
            }
        }
    }

    @ViewBuilder
    private func tabRow(_ tab: TabSession) -> some View {
        Button {
            store.selectTab(id: tab.id)
            dismiss()
        } label: {
            HStack(spacing: 10) {
                if tab.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.caption)
                        .foregroundStyle(store.displayColor(for: tab))
                } else {
                    Circle()
                        .fill(store.displayColor(for: tab))
                        .frame(width: 9, height: 9)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(tab.displayName)
                        .font(.subheadline.weight(store.selectedTabID == tab.id ? .semibold : .regular))
                        .foregroundStyle(.primary)
                    Text(tab.hoverLabel ?? tab.urlString)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                if tab.isProxyEnabled {
                    Image(systemName: "network")
                        .font(.caption)
                        .foregroundStyle(.blue)
                }
                if store.selectedTabID == tab.id {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tint)
                }
            }
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                store.deleteTab(id: tab.id)
            } label: {
                Label("Delete", systemImage: "trash")
            }
            Button {
                store.togglePin(tabID: tab.id)
            } label: {
                Label(tab.isPinned ? "Unpin" : "Pin", systemImage: tab.isPinned ? "pin.slash" : "pin")
            }
            .tint(.orange)
        }
    }
}
