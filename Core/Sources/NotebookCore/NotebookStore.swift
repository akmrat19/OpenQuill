import Foundation

/// Keeps each notebook in its own folder:
///
///     <root>/<notebook id>/notebook.json
///     <root>/<notebook id>/pages/<page id>.drawing
///     <root>/<notebook id>/assets/<file>
///
/// All file access goes through one serial queue, so a read always sees earlier writes.
public final class NotebookStore: @unchecked Sendable {
    public enum Failure: LocalizedError {
        case newerFormat(String), emptyBackup

        public var errorDescription: String? {
            switch self {
            case .newerFormat(let title): return "“\(title)” was made by a newer version of OpenQuill."
            case .emptyBackup: return "No notebooks were found in this backup."
            }
        }
    }

    public let root: URL
    private let queue = DispatchQueue(label: "org.openquill.store", qos: .userInitiated)
    private let files = FileManager.default

    public init(root: URL) throws {
        self.root = root
        try files.createDirectory(at: root, withIntermediateDirectories: true)
    }

    // MARK: Locations

    public func folder(_ notebook: UUID) -> URL {
        root.appendingPathComponent(notebook.uuidString, isDirectory: true)
    }

    public func assetURL(_ name: String, in notebook: UUID) -> URL {
        folder(notebook).appendingPathComponent("assets", isDirectory: true).appendingPathComponent(name)
    }

    private func drawingURL(_ page: UUID, in notebook: UUID) -> URL {
        folder(notebook).appendingPathComponent("pages", isDirectory: true)
            .appendingPathComponent("\(page.uuidString).drawing")
    }

    private static func manifest(in folder: URL) -> URL { folder.appendingPathComponent("notebook.json") }

    // MARK: Notebooks

    /// Loads every notebook. Folders that cannot be read are reported and left untouched.
    public func loadAll() throws -> (notebooks: [Notebook], unreadable: [String]) {
        try queue.sync {
            var notebooks: [Notebook] = []
            var unreadable: [String] = []
            for folder in try files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            where UUID(uuidString: folder.lastPathComponent) != nil {
                do {
                    notebooks.append(try Self.read(folder))
                } catch {
                    unreadable.append(folder.lastPathComponent)
                }
            }
            return (notebooks.sorted { $0.modifiedAt > $1.modifiedAt }, unreadable)
        }
    }

    private static func read(_ folder: URL) throws -> Notebook {
        let notebook = try JSONDecoder().decode(Notebook.self, from: Data(contentsOf: manifest(in: folder)))
        guard notebook.formatVersion <= Notebook.currentFormat else { throw Failure.newerFormat(notebook.title) }
        return notebook
    }

    public func save(_ notebook: Notebook) throws {
        try queue.sync { try write(notebook) }
    }

    private func write(_ notebook: Notebook) throws {
        let folder = folder(notebook.id)
        for name in ["pages", "assets"] {
            try files.createDirectory(
                at: folder.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(notebook).write(to: Self.manifest(in: folder), options: .atomic)
    }

    public func delete(_ notebook: UUID) throws {
        try queue.sync { try files.removeItem(at: folder(notebook)) }
    }

    /// Deletes asset files the notebook no longer uses. Call when opening a notebook, before
    /// there is any undo history that could bring an asset back.
    public func removeUnusedAssets(of notebook: Notebook) {
        queue.async { [self] in
            let used = notebook.referencedAssets
            let folder = self.folder(notebook.id).appendingPathComponent("assets")
            let names = (try? files.contentsOfDirectory(atPath: folder.path)) ?? []
            for name in names where !used.contains(name) {
                try? files.removeItem(at: folder.appendingPathComponent(name))
            }
        }
    }

    // MARK: Drawings and assets

    /// Returns nil for a page that has never been drawn on.
    public func drawing(_ page: UUID, in notebook: UUID) throws -> Data? {
        try queue.sync {
            let url = drawingURL(page, in: notebook)
            return files.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil
        }
    }

    /// Encodes and writes a drawing off the calling thread, so saving never delays the pencil.
    public func saveDrawing(
        _ page: UUID, in notebook: UUID,
        encode: @escaping () -> Data, completion: @escaping (Error?) -> Void
    ) {
        queue.async { [self] in
            do {
                try encode().write(to: drawingURL(page, in: notebook), options: .atomic)
                completion(nil)
            } catch {
                completion(error)
            }
        }
    }

    /// Blocks until every queued write has finished.
    public func waitForWrites() { queue.sync {} }

    public func deleteDrawing(_ page: UUID, in notebook: UUID) {
        queue.async { [self] in try? files.removeItem(at: drawingURL(page, in: notebook)) }
    }

    public func copyDrawing(from page: UUID, to copy: UUID, in notebook: UUID) throws {
        try queue.sync {
            let source = drawingURL(page, in: notebook)
            guard files.fileExists(atPath: source.path) else { return }
            try files.copyItem(at: source, to: drawingURL(copy, in: notebook))
        }
    }

    public func addAsset(_ data: Data, fileExtension: String, to notebook: UUID) throws -> String {
        try queue.sync {
            let name = "\(UUID().uuidString).\(fileExtension)"
            try data.write(to: assetURL(name, in: notebook), options: .atomic)
            return name
        }
    }

    public func addAsset(copying url: URL, to notebook: UUID) throws -> String {
        try queue.sync {
            let name = "\(UUID().uuidString).\(url.pathExtension.lowercased())"
            try files.copyItem(at: url, to: assetURL(name, in: notebook))
            return name
        }
    }

    // MARK: Backup

    public func exportBackup(of notebooks: [UUID], to destination: URL) throws {
        try queue.sync {
            var sources: [ZipArchive.Source] = []
            for id in notebooks {
                let base = folder(id)
                sources.append(.init(path: "\(id.uuidString)/notebook.json", url: Self.manifest(in: base)))
                for sub in ["pages", "assets"] {
                    let directory = base.appendingPathComponent(sub)
                    for name in try files.contentsOfDirectory(atPath: directory.path).sorted() {
                        sources.append(.init(path: "\(id.uuidString)/\(sub)/\(name)",
                                             url: directory.appendingPathComponent(name)))
                    }
                }
            }
            try ZipArchive.write(sources, to: destination)
        }
    }

    /// Adds the notebooks in a backup to the library. A notebook that already exists is added
    /// as a second copy, so restoring never overwrites current notes.
    public func restoreBackup(from archive: URL) throws -> [Notebook] {
        try queue.sync {
            let staging = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            defer { try? files.removeItem(at: staging) }
            try files.createDirectory(at: staging, withIntermediateDirectories: true)
            try ZipArchive.extract(archive, to: staging)

            // Read everything first so that a bad backup changes nothing.
            var found: [(folder: URL, notebook: Notebook)] = []
            for folder in try files.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil)
            where files.fileExists(atPath: Self.manifest(in: folder).path) {
                found.append((folder, try Self.read(folder)))
            }
            guard !found.isEmpty else { throw Failure.emptyBackup }

            return try found.map { entry in
                var notebook = entry.notebook
                if files.fileExists(atPath: folder(notebook.id).path) {
                    notebook.id = UUID()
                    notebook.title += " (restored)"
                }
                try files.moveItem(at: entry.folder, to: folder(notebook.id))
                try write(notebook)
                return notebook
            }
        }
    }
}
