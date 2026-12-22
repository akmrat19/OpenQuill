import NotebookCore
import SwiftUI

/// The list of notebooks, and everything that acts on whole notebooks.
@MainActor
final class Library: ObservableObject {
    @Published private(set) var notebooks: [Notebook] = []
    @Published var errorMessage: String?
    @Published private(set) var isBusy = false

    let store: NotebookStore

    init(root: URL = URL.documentsDirectory.appending(path: "Notebooks", directoryHint: .isDirectory)) {
        do {
            store = try NotebookStore(root: root)
        } catch {
            fatalError("The notebook folder could not be created: \(error)")
        }
        do {
            let loaded = try store.loadAll()
            notebooks = loaded.notebooks
            if !loaded.unreadable.isEmpty {
                errorMessage = "\(loaded.unreadable.count) notebook(s) could not be read. Their files were left "
                    + "untouched in Files › On My iPad › OpenQuill › Notebooks."
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    static let covers = ["#2F6FDE", "#D9483B", "#2E9E6B", "#E39A26", "#7A52CC", "#3C4454"]

    func create(title: String, template: PageTemplate, cover: String) -> Notebook? {
        let notebook = Notebook(title: title, coverHex: cover, pages: [Page(background: .template(template))])
        return attempt {
            try store.save(notebook)
            notebooks.insert(notebook, at: 0)
            return notebook
        }
    }

    /// Records a change that is already on disk.
    func didSave(_ notebook: Notebook) {
        notebooks.removeAll { $0.id == notebook.id }
        notebooks.append(notebook)
        notebooks.sort { $0.modifiedAt > $1.modifiedAt }
    }

    func rename(_ notebook: Notebook, to title: String) {
        var changed = notebook
        changed.title = title
        changed.modifiedAt = Date()
        attempt {
            try store.save(changed)
            didSave(changed)
        }
    }

    func delete(_ notebook: Notebook) {
        attempt {
            try store.delete(notebook.id)
            notebooks.removeAll { $0.id == notebook.id }
        }
    }

    func importPDF(_ url: URL) async -> Notebook? {
        await run { store in
            var notebook = Notebook(title: url.deletingPathExtension().lastPathComponent, pages: [])
            try store.save(notebook)
            do {
                notebook.pages = try PDFImporter.pages(from: url, into: notebook.id, store: store)
                try store.save(notebook)
            } catch {
                try? store.delete(notebook.id)
                throw error
            }
            return notebook
        } then: { self.notebooks.insert($0, at: 0) }
    }

    func backup(_ selection: [Notebook]) async -> URL? {
        let name = selection.count == 1 ? selection[0].title.fileNameSafe : "OpenQuill Backup"
        let day = Date().formatted(.iso8601.year().month().day())
        return await run { store in
            let url = FileManager.default.temporaryDirectory.appending(path: "\(name) \(day).openquill")
            try store.exportBackup(of: selection.map(\.id), to: url)
            return url
        }
    }

    func restore(_ url: URL) async {
        _ = await run { store in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            return try store.restoreBackup(from: url)
        } then: { self.notebooks.insert(contentsOf: $0, at: 0) }
    }

    /// Runs slow file work off the main thread, reporting any error.
    private func run<T: Sendable>(
        _ work: @escaping @Sendable (NotebookStore) throws -> T, then: (T) -> Void = { _ in }
    ) async -> T? {
        isBusy = true
        defer { isBusy = false }
        let store = store
        do {
            let value = try await Task.detached { try work(store) }.value
            then(value)
            return value
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    @discardableResult
    private func attempt<T>(_ work: () throws -> T) -> T? {
        do {
            return try work()
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }
}

extension String {
    var fileNameSafe: String {
        let cleaned = components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.controlCharacters))
            .joined(separator: "-").trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "Notebook" : String(cleaned.prefix(80))
    }
}
