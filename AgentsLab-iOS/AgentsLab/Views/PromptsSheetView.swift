import SwiftUI
import UIKit

struct PromptsSheetView: View {
    @ObservedObject var store: SessionStore
    @Environment(\.dismiss) private var dismiss

    @State private var searchText = ""
    @State private var showAdd = false
    @State private var newTitle = ""
    @State private var newContent = ""
    @State private var copiedID: UUID?

    private var filteredSnippets: [PromptSnippet] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return store.promptSnippets }
        return store.promptSnippets.filter {
            $0.title.lowercased().contains(q) || $0.content.lowercased().contains(q)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if let tab = store.selectedTab {
                    Section("Notes · \(tab.displayName)") {
                        TextEditor(text: Binding(
                            get: { store.selectedTab?.notes ?? "" },
                            set: { store.updateTabNotes(tabID: tab.id, notes: $0) }
                        ))
                        .frame(minHeight: 80)
                    }
                }

                Section("Prompt Snippets") {
                    ForEach(filteredSnippets) { snippet in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(snippet.title)
                                .font(.subheadline.weight(.semibold))
                            Text(snippet.content)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(3)
                            HStack(spacing: 12) {
                                Button("Insert into Tab") {
                                    store.activeController?.insertPromptText(snippet.content)
                                    dismiss()
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)

                                Button(copiedID == snippet.id ? "Copied" : "Copy") {
                                    UIPasteboard.general.string = snippet.content
                                    copiedID = snippet.id
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                                        if copiedID == snippet.id { copiedID = nil }
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            .padding(.top, 2)
                        }
                        .padding(.vertical, 4)
                    }
                    .onDelete { offsets in
                        for idx in offsets {
                            store.removePromptSnippet(id: filteredSnippets[idx].id)
                        }
                    }
                }
            }
            .searchable(text: $searchText, prompt: "Search prompts…")
            .navigationTitle("Prompts & Notes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showAdd = true } label: { Image(systemName: "plus") }
                }
            }
            .sheet(isPresented: $showAdd) {
                NavigationStack {
                    Form {
                        TextField("Title", text: $newTitle)
                        TextEditor(text: $newContent)
                            .frame(minHeight: 140)
                    }
                    .navigationTitle("New Prompt")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { showAdd = false }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Save") {
                                store.addPromptSnippet(title: newTitle, content: newContent)
                                newTitle = ""
                                newContent = ""
                                showAdd = false
                            }
                        }
                    }
                }
            }
        }
    }
}
