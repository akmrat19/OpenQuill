import ImageIO
import NotebookCore
import PencilKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class EditorModel: ObservableObject, PageViewControllerDelegate {
    @Published private(set) var notebook: Notebook
    @Published private(set) var pageID: UUID
    @Published private(set) var selectedItem: UUID?
    @Published private(set) var isBusy = false
    @Published var editsItems = false
    @Published var snapsShapes = false
    @Published var errorMessage: String?

    let audio = AudioController()
    let store: NotebookStore
    private let library: Library
    private let toolPicker = PKToolPicker()
    private weak var controller: PageViewController?
    private var timeline: AudioTimeline?
    private var followedPage: UUID?
    /// Ink is saved by itself; the notebook's date is only updated later, so that no notebook write or
    /// interface update happens while someone is still writing.
    private var inkChanged = false

    init(notebook: Notebook, library: Library) {
        self.library = library
        store = library.store
        var notebook = notebook
        if notebook.pages.isEmpty { notebook.pages = [Page()] }
        self.notebook = notebook
        pageID = notebook.pages.first { $0.id == notebook.lastPageID }?.id ?? notebook.pages[0].id
        toolPicker.colorUserInterfaceStyle = .light
        toolPicker.stateAutosaveName = "OpenQuill.editor"
        store.removeUnusedAssets(of: notebook)

        audio.onError = { [weak self] in self?.errorMessage = $0 }
        audio.onRecorded = { [weak self] in self?.addRecording($0, startedAt: $1, duration: $2) }
        audio.onTick = { [weak self] in self?.followAudio(at: $0) }
    }

    var pageIndex: Int { notebook.pages.firstIndex { $0.id == pageID } ?? 0 }
    var currentPage: Page { notebook.pages[pageIndex] }
    var renderer: PageRenderer { PageRenderer(store: store, notebook: notebook.id) }

    var selectedText: TextContent? {
        guard let item = currentPage.items.first(where: { $0.id == selectedItem }),
              case .text(let text) = item.content else { return nil }
        return text
    }

    func makeController() -> PageViewController {
        let new = PageViewController(page: currentPage, notebook: notebook.id, store: store, toolPicker: toolPicker)
        new.delegate = self
        controller = new
        return new
    }

    // MARK: Saving

    private func save(touch: Bool = true) {
        if touch || inkChanged { notebook.modifiedAt = Date() }
        inkChanged = false
        do {
            try store.save(notebook)
            library.didSave(notebook)
        } catch {
            errorMessage = "The notebook could not be saved. \(error.localizedDescription)"
        }
    }

    /// Makes sure everything is on disk. The system may end the app at any time once it is hidden.
    func saveEverything() {
        controller?.flush()
        if inkChanged { save() }
        store.waitForWrites()
    }

    func close() {
        audio.stopRecording()
        audio.closePlayer()
        controller?.close()
        notebook.lastPageID = pageID
        save(touch: false)
        store.waitForWrites()
    }

    // MARK: Pages

    func go(to id: UUID) {
        guard id != pageID, notebook.pages.contains(where: { $0.id == id }) else { return }
        controller?.close()
        selectedItem = nil
        pageID = id
    }

    func turnPage(forward: Bool) {
        let target = pageIndex + (forward ? 1 : -1)
        if notebook.pages.indices.contains(target) {
            go(to: notebook.pages[target].id)
        } else if forward {
            addPage()
        }
    }

    /// Adds a page after the current one, on matching paper.
    func addPage(_ template: PageTemplate? = nil) {
        var background = PageBackground.template(template ?? .lined)
        if template == nil {
            // After a PDF page, reuse the last paper that was chosen in this notebook.
            for page in notebook.pages[...pageIndex].reversed() {
                if case .template = page.background {
                    background = page.background
                    break
                }
            }
        }
        insert([Page(background: background)])
    }

    private func insert(_ pages: [Page]) {
        guard let first = pages.first else { return }
        notebook.pages.insert(contentsOf: pages, at: pageIndex + 1)
        save()
        go(to: first.id)
    }

    func duplicate(_ id: UUID) {
        guard let index = notebook.pages.firstIndex(where: { $0.id == id }) else { return }
        controller?.flush()
        var copy = notebook.pages[index]
        copy.id = UUID()
        for i in copy.items.indices { copy.items[i].id = UUID() }
        do {
            try store.copyDrawing(from: id, to: copy.id, in: notebook.id)
            notebook.pages.insert(copy, at: index + 1)
            save()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func move(_ id: UUID, by offset: Int) {
        guard let index = notebook.pages.firstIndex(where: { $0.id == id }),
              notebook.pages.indices.contains(index + offset) else { return }
        notebook.pages.swapAt(index, index + offset)
        save()
    }

    func delete(_ id: UUID) {
        guard notebook.pages.count > 1, let index = notebook.pages.firstIndex(where: { $0.id == id }) else { return }
        if id == pageID { go(to: notebook.pages[index == 0 ? 1 : index - 1].id) }
        notebook.pages.removeAll { $0.id == id }
        save()
        store.deleteDrawing(id, in: notebook.id)
    }

    func insertPDF(_ url: URL) async {
        let store = store, id = notebook.id
        if let pages = await run({ try PDFImporter.pages(from: url, into: id, store: store) }) { insert(pages) }
    }

    func exportPDF() async -> URL? {
        controller?.view.endEditing(true)
        controller?.flush()
        let renderer = renderer, pages = notebook.pages, name = notebook.title.fileNameSafe
        return await run {
            let url = FileManager.default.temporaryDirectory.appending(path: "\(name).pdf")
            try renderer.exportPDF(pages, to: url)
            return url
        }
    }

    private func run<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async -> T? {
        isBusy = true
        defer { isBusy = false }
        do {
            return try await Task.detached(operation: work).value
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    // MARK: Text and images

    func addText() {
        editsItems = true
        controller?.configure(allowsFinger: false, snapsShapes: snapsShapes, editsItems: true)
        controller?.addText()
    }

    func addImage(_ data: Data) async {
        let store = store, id = notebook.id
        let target = pageID
        let added = await run { () throws -> (String, CGSize) in
            // Shrink large photos, applying their rotation, so pages stay quick to draw.
            let options = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2048,
            ] as [CFString: Any] as CFDictionary
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let isOpaque = ([.none, .noneSkipFirst, .noneSkipLast] as [CGImageAlphaInfo]).contains(image.alphaInfo)
            let picture = UIImage(cgImage: image)
            guard let encoded = isOpaque ? picture.jpegData(compressionQuality: 0.88) : picture.pngData() else {
                throw CocoaError(.fileWriteUnknown)
            }
            let asset = try store.addAsset(encoded, fileExtension: isOpaque ? "jpg" : "png", to: id)
            return (asset, CGSize(width: image.width, height: image.height))
        }
        guard let (asset, size) = added, pageID == target else { return }
        editsItems = true
        controller?.configure(allowsFinger: false, snapsShapes: snapsShapes, editsItems: true)
        controller?.addImage(asset: asset, pixelSize: size)
    }

    func editText(_ change: (inout TextContent) -> Void) { controller?.editText(change) }
    func removeSelectedItem() { controller?.removeSelectedItem() }
    func undo() { controller?.undoManager?.undo() }
    func redo() { controller?.undoManager?.redo() }

    // MARK: Audio

    private func addRecording(_ file: URL, startedAt: Date, duration: TimeInterval) {
        do {
            let asset = try store.addAsset(copying: file, to: notebook.id)
            notebook.recordings.append(Recording(asset: asset, startedAt: startedAt, duration: duration))
            save()
            try? FileManager.default.removeItem(at: file)
        } catch {
            errorMessage = "The recording could not be saved. \(error.localizedDescription)"
        }
    }

    func play(_ recording: Recording) {
        controller?.flush()
        timeline = nil
        followedPage = nil
        audio.open(recording, at: store.assetURL(recording.asset, in: notebook.id))
        let store = store, id = notebook.id, pages = notebook.pages.map(\.id)
        Task {
            let result = await Task.detached { () -> AudioTimeline in
                var strokes: [(page: UUID, date: Date, duration: TimeInterval, bounds: CGRect)] = []
                for page in pages {
                    guard let data = try? store.drawing(page, in: id),
                          let drawing = try? PKDrawing(data: data) else { continue }
                    for stroke in drawing.strokes {
                        strokes.append((page, stroke.path.creationDate, stroke.path.last?.timeOffset ?? 0,
                                        stroke.renderBounds))
                    }
                }
                return AudioTimeline(recording: recording, strokes: strokes)
            }.value
            if audio.playing?.id == recording.id { timeline = result }
        }
    }

    func closePlayer() {
        audio.closePlayer()
        timeline = nil
        controller?.showHighlight([])
    }

    func deleteRecording(_ recording: Recording) {
        if audio.playing?.id == recording.id { closePlayer() }
        // The file itself is removed the next time the notebook is opened.
        notebook.recordings.removeAll { $0.id == recording.id }
        save()
    }

    /// Turns to the page being written on at this moment, but only when that page changes, so the
    /// reader is free to look elsewhere in between.
    private func followAudio(at time: TimeInterval) {
        guard let timeline else { return }
        if let target = timeline.page(at: time), target != followedPage {
            followedPage = target
            go(to: target)
        }
        controller?.showHighlight(timeline.active(at: time).filter { $0.page == pageID }.map(\.bounds))
    }

    // MARK: PageViewControllerDelegate

    func pageDidSwipe(forward: Bool) { turnPage(forward: forward) }
    func pageDidSelectItem(_ id: UUID?) { selectedItem = id }
    func pageDidFail(_ message: String) { errorMessage = message }
    func pageDidChangeInk() { inkChanged = true }

    func page(_ page: UUID, didChange items: [PageItem]) {
        guard let index = notebook.pages.firstIndex(where: { $0.id == page }) else { return }
        notebook.pages[index].items = items
        save()
    }

    func page(_ page: UUID, didTapAt point: CGPoint) {
        if let time = timeline?.time(at: point, on: page) { audio.seek(to: time) }
    }
}
