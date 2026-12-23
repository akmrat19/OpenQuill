import NotebookCore
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let openQuillBackup = UTType(exportedAs: "org.openquill.backup")
}

struct SharedFile: Identifiable {
    let url: URL
    var id: URL { url }
}

struct LibraryView: View {
    private enum Importing { case pdf, backup }

    @EnvironmentObject private var library: Library
    @State private var open: Notebook?
    @State private var created: Notebook?
    @State private var search = ""
    @State private var isCreating = false
    @State private var importing = Importing.pdf
    @State private var isImporting = false
    @State private var shared: SharedFile?
    @State private var renaming: Notebook?
    @State private var newTitle = ""
    @State private var deleting: Notebook?

    private var visible: [Notebook] {
        search.isEmpty ? library.notebooks
            : library.notebooks.filter { $0.title.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 160, maximum: 200), spacing: 28)], spacing: 32) {
                    ForEach(visible) { notebook in
                        Button { open = notebook } label: { NotebookCover(notebook: notebook) }
                            .buttonStyle(.plain)
                            .contextMenu { actions(for: notebook) }
                    }
                }
                .padding(28)
            }
            .overlay { emptyState }
            .navigationTitle("Notebooks")
            .searchable(text: $search, prompt: "Search titles")
            .toolbar { toolbar }
        }
        .overlay {
            if library.isBusy {
                ProgressView().controlSize(.large).padding(32)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .disabled(library.isBusy)
        // A cover rather than a push: swipe-back gestures would fight with writing and page turns.
        .fullScreenCover(item: $open) { EditorView(notebook: $0, library: library) }
        // Opened only once the sheet has gone; any earlier and the editor is squeezed into the sheet's size.
        .sheet(isPresented: $isCreating, onDismiss: { open = created; created = nil }) {
            NewNotebookView { created = $0 }
        }
        .sheet(item: $shared) { ShareSheet(url: $0.url) }
        .fileImporter(isPresented: $isImporting,
                      allowedContentTypes: importing == .pdf ? [.pdf] : [.openQuillBackup, .zip]) { result in
            handleImport(result)
        }
        .alert("Rename Notebook", isPresented: isPresent($renaming), presenting: renaming) { notebook in
            TextField("Title", text: $newTitle)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                let title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                if !title.isEmpty { library.rename(notebook, to: title) }
            }
        }
        .alert("Delete Notebook?", isPresented: isPresent($deleting), presenting: deleting) { notebook in
            Button("Delete", role: .destructive) { library.delete(notebook) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("“\($0.title)” will be permanently deleted from this iPad.") }
        .alert("Something Went Wrong", isPresented: isPresent($library.errorMessage)) {
            Button("OK") {}
        } message: { Text(library.errorMessage ?? "") }
    }

    @ViewBuilder private var emptyState: some View {
        if library.notebooks.isEmpty {
            ContentUnavailableView("No Notebooks Yet", systemImage: "book.closed",
                                   description: Text("Tap + to create a notebook or import a PDF."))
        } else if visible.isEmpty {
            ContentUnavailableView.search(text: search)
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu("Backup", systemImage: "externaldrive") {
                Button("Back Up All Notebooks", systemImage: "square.and.arrow.up") {
                    Task { await share(library.notebooks) }
                }
                .disabled(library.notebooks.isEmpty)
                Button("Restore Backup", systemImage: "arrow.counterclockwise") {
                    importing = .backup
                    isImporting = true
                }
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu("Add", systemImage: "plus") {
                Button("New Notebook", systemImage: "book.closed") { isCreating = true }
                Button("Import PDF", systemImage: "doc.richtext") {
                    importing = .pdf
                    isImporting = true
                }
            }
        }
    }

    @ViewBuilder private func actions(for notebook: Notebook) -> some View {
        Button("Rename", systemImage: "pencil") {
            newTitle = notebook.title
            renaming = notebook
        }
        Button("Back Up", systemImage: "square.and.arrow.up") { Task { await share([notebook]) } }
        Button("Delete", systemImage: "trash", role: .destructive) { deleting = notebook }
    }

    private func share(_ notebooks: [Notebook]) async {
        if let url = await library.backup(notebooks) { shared = SharedFile(url: url) }
    }

    private func handleImport(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url):
            let kind = importing
            Task {
                switch kind {
                case .pdf: open = await library.importPDF(url)
                case .backup: await library.restore(url)
                }
            }
        case .failure(let error):
            library.errorMessage = error.localizedDescription
        }
    }
}

/// A Boolean binding that is true while an optional has a value.
func isPresent<T>(_ value: Binding<T?>) -> Binding<Bool> {
    Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
}

private struct NotebookCover: View {
    let notebook: Notebook

    var body: some View {
        VStack(spacing: 10) {
            UnevenRoundedRectangle(topLeadingRadius: 5, bottomLeadingRadius: 5,
                                   bottomTrailingRadius: 14, topTrailingRadius: 14)
                .fill(Color(uiColor: UIColor(hex: notebook.coverHex)))
                .overlay(alignment: .leading) {
                    Rectangle().fill(.black.opacity(0.16)).frame(width: 12)
                }
                .overlay {
                    Text(notebook.title).font(.headline).foregroundStyle(.white)
                        .multilineTextAlignment(.center).lineLimit(4).padding(.horizontal, 22)
                }
                .aspectRatio(0.74, contentMode: .fit)
                .shadow(color: .black.opacity(0.18), radius: 6, y: 3)
            VStack(spacing: 2) {
                Text(notebook.title).font(.subheadline.weight(.medium)).lineLimit(1)
                Text("\(notebook.pages.count) \(notebook.pages.count == 1 ? "page" : "pages") · \(notebook.modifiedAt.formatted(date: .abbreviated, time: .omitted))")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

private struct NewNotebookView: View {
    let onCreate: (Notebook) -> Void

    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var template = PageTemplate.lined
    @State private var cover = Library.covers[0]

    var body: some View {
        NavigationStack {
            Form {
                TextField("Title", text: $title)
                Picker("Paper", selection: $template) {
                    ForEach(PageTemplate.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                }
                .pickerStyle(.segmented)
                HStack(spacing: 18) {
                    ForEach(Library.covers, id: \.self) { hex in
                        Button { cover = hex } label: {
                            Circle().fill(Color(uiColor: UIColor(hex: hex))).frame(width: 36, height: 36)
                                .overlay {
                                    if hex == cover { Image(systemName: "checkmark").foregroundStyle(.white) }
                                }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Cover color \((Library.covers.firstIndex(of: hex) ?? 0) + 1)")
                        .accessibilityAddTraits(hex == cover ? .isSelected : [])
                    }
                }
            }
            .navigationTitle("New Notebook")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
                        let notebook = library.create(title: name.isEmpty ? "Untitled" : name,
                                                      template: template, cover: cover)
                        if let notebook { onCreate(notebook) }
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
